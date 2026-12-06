#!/usr/bin/env python3
"""Android Budget-A lock + offline journeys (AC-OFFLINE-01, AC-LOCK-01).

Governing: specification/PRODUCT_BASELINE.md SB-LOCK-1, SB-LOCK-2; policy from
the RN reference e112797 (see lib/lock/biometric_lock.dart).

Reuses scripts/e2e/two_device_household.py for the device registry
(scripts/e2e/devices.json, brand "budget", device_a; override with
E2E_DEVICE_A / E2E_ANDROID_AVD), AVD creation, the size guard (-wipe-data over
the cap, never delete), the visible emulator window, the suite guard, the
offline switch (airplane + wifi/data off + adb reverse removed) and the
per-command logs.

The app is driven by integration_test/android_lock_offline_test.dart, one
`flutter test` process per phase (each phase is a fresh app process). The OS
biometric prompt is answered here: the test prints
  SYMPLY_E2E_AWAIT <run> <phase> <n> <action>
and the host waits for the system prompt (uiautomator), then sends an
emulator fingerprint touch (finger 1 enrolled, finger 2 not), BACK, or the
device PIN. The device PIN is the OS screen lock set with `locksettings`,
not an app PIN. UI dumps and screenshots of every prompt are kept.

Usage:
  scripts/e2e/lock_offline_journey.py run [--only offline|lock] [--keep-running]
  scripts/e2e/lock_offline_journey.py shutdown
"""

from __future__ import annotations

import argparse
import base64
import datetime as dt
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import threading
import time
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import two_device_household as td  # noqa: E402

ROOT = td.ROOT
PACKAGE = td.PACKAGE
TEST_FILE = "integration_test/android_lock_offline_test.dart"
DEVICE_PIN = "1234"  # OS screen lock of the disposable emulator.
GOOD_FINGER = "1"
WRONG_FINGER = "2"
AWAIT = re.compile(r"SYMPLY_E2E_AWAIT (\S+) (\S+) (\d+) (\S+)")


class Device:
    """Host-side answers to the OS prompt, with UI evidence."""

    def __init__(self, rec: td.Recorder, serial: str, run_dir: Path):
        self.rec = rec
        self.serial = serial
        self.ui_dir = run_dir / "ui"
        self.ui_dir.mkdir(exist_ok=True)
        self.shots = 0
        self.keyguard_notes: list[dict] = []

    def adb(self, *args: str, label: str, check: bool = True) -> subprocess.CompletedProcess:
        return self.rec.run(td.adb(self.serial, *args), label=label, check=check)

    def quiet(self, *args: str) -> str:
        return subprocess.run(
            td.adb(self.serial, *args), capture_output=True, text=True, errors="replace"
        ).stdout

    def screenshot(self, tag: str) -> str:
        self.shots += 1
        name = f"{self.shots:03d}-{tag}.png"
        png = subprocess.run(
            td.adb(self.serial, "exec-out", "screencap", "-p"), capture_output=True
        ).stdout
        (self.ui_dir / name).write_bytes(png)
        return f"ui/{name}"

    def dump(self, tag: str) -> list[dict]:
        self.shots += 1
        stem = f"{self.shots:03d}-{tag}"
        self.quiet("shell", "uiautomator", "dump", "/sdcard/symply-ui.xml")
        raw = self.quiet("exec-out", "cat", "/sdcard/symply-ui.xml")
        (self.ui_dir / f"{stem}.xml").write_text(raw)
        png = subprocess.run(
            td.adb(self.serial, "exec-out", "screencap", "-p"), capture_output=True
        ).stdout
        (self.ui_dir / f"{stem}.png").write_bytes(png)
        nodes = []
        try:
            root = ET.fromstring(raw)
        except ET.ParseError:
            return nodes
        for node in root.iter("node"):
            nodes.append(
                {
                    "text": node.get("text") or "",
                    "desc": node.get("content-desc") or "",
                    "id": node.get("resource-id") or "",
                    "pkg": node.get("package") or "",
                    "bounds": node.get("bounds") or "",
                }
            )
        return nodes

    @staticmethod
    def texts(nodes: list[dict]) -> list[str]:
        return [n["text"] or n["desc"] for n in nodes if n["text"] or n["desc"]]

    @staticmethod
    def prompt_up(nodes: list[dict]) -> bool:
        return any(
            n["pkg"] == "com.android.systemui"
            and ("biometric" in n["id"] or n["text"] in ("Use PIN", "Authentication required"))
            for n in nodes
        )

    @staticmethod
    def pin_pad(nodes: list[dict]) -> bool:
        """PIN entry of the prompt's credential view or the keyguard bouncer."""
        return any(
            n["pkg"] == "com.android.systemui"
            and (n["id"].endswith(("lockPassword", "pinEntry", "password_entry")) or n["desc"] == "PIN area")
            for n in nodes
        )

    def keyguard_showing(self) -> bool:
        return "isKeyguardShowing=true" in self.quiet("shell", "dumpsys", "window")

    def unlock_keyguard(self, tag: str) -> bool:
        """Unlock the OS lock screen with the device PIN, if it is showing."""
        if not self.keyguard_showing():
            return False
        self.adb("shell", "input", "keyevent", "224", label=f"{tag}-wake")
        self.adb("shell", "wm", "dismiss-keyguard", label=f"{tag}-dismiss-keyguard")
        time.sleep(1.5)
        if self.keyguard_showing():
            self.enter_pin(f"{tag}-keyguard")
        if self._await_keyguard_gone(20):
            return True
        # Record why the keyguard stayed up (power, wakefulness, focus).
        nodes = self.dump(f"{tag}-keyguard-after-pin")
        self.keyguard_notes.append({"tag": tag, "afterPin": Device.texts(nodes), "state": self.keyguard_state()})
        raise td.JourneyError(f"Keyguard still showing after PIN ({tag}): {self.keyguard_notes[-1]}")

    def keyguard_state(self) -> dict:
        window = self.quiet("shell", "dumpsys", "window")
        power = self.quiet("shell", "dumpsys", "power")
        return {
            "window": sorted({m for m in re.findall(r"(?:isKeyguard\w*|mKeyguard\w*|isDreaming|keyguardGoingAway)=\w+", window)}),
            "wakefulness": (re.findall(r"mWakefulness=\w+", power) or ["?"])[0],
            "focus": (re.findall(r"mCurrentFocus=\S+ \S+ \S+", window) or ["?"])[0],
            "power": sorted(set(re.findall(r"(?:mStayOn|mIsPowered|mPlugType|mScreenOffTimeoutSetting|mUserActivityTimeoutOverrideFromWindowManager|mLastSleepReason|mLastWakeReason)=\S+", power))),
        }

    def _await_keyguard_gone(self, timeout: float) -> bool:
        deadline = time.time() + timeout
        while time.time() < deadline and self.keyguard_showing():
            time.sleep(1)
        return not self.keyguard_showing()

    def wait_prompt(self, tag: str, timeout: float = 60) -> list[dict]:
        deadline = time.time() + timeout
        while time.time() < deadline:
            nodes = self.dump(f"{tag}-wait")
            if self.prompt_up(nodes):
                time.sleep(1.0)
                return self.dump(f"{tag}-prompt")
            time.sleep(1.0)
        raise td.JourneyError(f"OS biometric prompt did not appear ({tag}).")

    def tap_text(self, nodes: list[dict], text: str) -> bool:
        for node in nodes:
            if node["text"].lower() == text.lower() or node["desc"].lower() == text.lower():
                x1, y1, x2, y2 = map(int, re.findall(r"\d+", node["bounds"]))
                self.adb("shell", "input", "tap", str((x1 + x2) // 2), str((y1 + y2) // 2), label=f"tap-{text}")
                return True
        return False

    def finger(self, finger: str, tag: str) -> None:
        self.rec.run([td.ADB, "-s", self.serial, "emu", "finger", "touch", finger], label=f"{tag}-finger-{finger}-touch")
        time.sleep(0.7)
        self.rec.run([td.ADB, "-s", self.serial, "emu", "finger", "remove", finger], label=f"{tag}-finger-{finger}-remove")
        time.sleep(1.5)

    def enter_pin(self, tag: str) -> None:
        deadline = time.time() + 30
        while time.time() < deadline:
            nodes = self.dump(f"{tag}-pin")
            if self.pin_pad(nodes):
                break
            time.sleep(1)
        else:
            raise td.JourneyError(f"PIN entry did not appear ({tag}).")
        self.adb("shell", "input", "text", DEVICE_PIN, label=f"{tag}-pin-text")
        self.adb("shell", "input", "keyevent", "66", label=f"{tag}-pin-enter")

    def fingerprint_state(self, tag: str) -> dict:
        raw = self.adb("shell", "dumpsys", "fingerprint", label=f"{tag}-dumpsys-fingerprint").stdout
        match = re.search(r"\{\"service\".*\}", raw)
        return json.loads(match.group(0)) if match else {"raw": raw[:400]}


def answer(device: Device, action: str, tag: str) -> dict:
    """Perform one host action for the OS prompt; return observations."""
    seen: dict = {"action": action}
    nodes = device.wait_prompt(tag)
    seen["openedOnPinPad"] = Device.pin_pad(nodes)
    seen["promptTexts"] = Device.texts(nodes)
    if action == "finger-ok":
        device.finger(GOOD_FINGER, tag)
    elif action == "cancel":
        device.adb("shell", "input", "keyevent", "4", label=f"{tag}-back")
    elif action == "wrong-then-cancel":
        device.finger(WRONG_FINGER, tag)
        seen["afterWrong"] = Device.texts(device.dump(f"{tag}-after-wrong"))
        device.adb("shell", "input", "keyevent", "4", label=f"{tag}-back")
    elif action == "wrong-until-lockout":
        # Wrong finger until the OS stops accepting biometrics: the prompt
        # switches to the PIN, or the OS locks the whole device.
        attempts = []
        for attempt in range(1, 11):
            device.finger(WRONG_FINGER, f"{tag}-{attempt}")
            after = device.dump(f"{tag}-after-wrong-{attempt}")
            keyguard = device.keyguard_showing()
            attempts.append({"attempt": attempt, "texts": Device.texts(after), "pinPad": Device.pin_pad(after), "keyguardShowing": keyguard})
            if keyguard or Device.pin_pad(after) or not Device.prompt_up(after):
                break
        seen["wrongAttempts"] = attempts
        seen["fingerprintAfterLockout"] = device.fingerprint_state(f"{tag}-lockout")
        if device.keyguard_showing():
            seen["osLockedDevice"] = True
            seen["keyguardUnlockedWithDevicePin"] = device.unlock_keyguard(tag)
            seen["keyguardNotes"] = device.keyguard_notes
        else:
            nodes = device.dump(f"{tag}-before-pin")
            if not Device.pin_pad(nodes):
                device.tap_text(nodes, "Use PIN")
            device.enter_pin(tag)
            seen["promptPinEntered"] = True
    elif action == "use-pin":
        if not Device.pin_pad(nodes) and not device.tap_text(nodes, "Use PIN"):
            raise td.JourneyError("The OS prompt offered no 'Use PIN' fallback.")
        device.enter_pin(tag)
    else:
        raise td.JourneyError(f"Unknown host action {action}.")
    time.sleep(2)
    # Screenshot only: a uiautomator dump turns platform accessibility on,
    # and the app may be finishing its phase now (the test binding then
    # reports an outstanding SemanticsHandle).
    seen["afterScreenshot"] = device.screenshot(f"{tag}-after")
    return seen


class LockJourney(td.Journey):
    def __init__(self, run_id: str, run_dir: Path, devices: dict, rec: td.Recorder):
        super().__init__(run_id, run_dir, devices, rec)
        self.summary["acceptance"] = ["AC-OFFLINE-01", "AC-LOCK-01"]
        self.summary["hostActions"] = []
        self.device: Device | None = None

    def phase(self, step: int, role: str, phase: str, inputs: dict | None = None) -> dict:
        serial = self.serial[role]
        inputs = inputs or {}
        encoded = base64.urlsafe_b64encode(json.dumps(inputs, sort_keys=True).encode()).decode()
        stem = f"{step:02d}-{phase}"
        (self.run_dir / f"{stem}.input.json").write_text(json.dumps(inputs, indent=2, sort_keys=True) + "\n")
        print(f"[{stem}] on {self.devices[role]} ({serial})")
        if self.device is not None and self.device.unlock_keyguard(f"{stem}-pre"):
            self.summary.setdefault("keyguardUnlockedBeforePhase", []).append(stem)
        started = time.time()
        argv = [
            "flutter", "test", TEST_FILE, "-d", serial, "--no-pub", "--no-uninstall",
            f"--dart-define=SYMPLY_AUTH_API_BASE_URL={td.ENDPOINT}",
            f"--dart-define=SYMPLY_E2E_RUN_ID={self.run_id}",
            f"--dart-define=SYMPLY_E2E_PHASE={phase}",
            f"--dart-define=SYMPLY_E2E_DEVICE={self.devices[role]}",
            f"--dart-define=SYMPLY_E2E_INPUT={encoded}",
        ]
        code = self.stream(argv, stem, redact={encoded: f"<{stem}.input.json>"})
        pulled = subprocess.run(
            td.adb(serial, "exec-out", "run-as", PACKAGE, "cat", f"files/symply-e2e/{self.run_id}-{phase}.json"),
            capture_output=True, text=True,
        )
        try:
            result = json.loads(pulled.stdout)
        except json.JSONDecodeError:
            result = {"verdict": "MISSING", "raw": pulled.stdout[-400:]}
        result["host"] = {"flutterExit": code, "durationSec": round(time.time() - started, 1), "serial": serial, "avd": self.devices[role]}
        (self.run_dir / f"{stem}.result.json").write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
        passed = code == 0 and result.get("verdict") == "PASS"
        self.summary["phases"].append({
            "step": step, "phase": phase, "device": self.devices[role], "pid": result.get("pid"),
            "stage": result.get("stage"), "verdict": "PASS" if passed else "FAIL", "flutterExit": code,
            "durationSec": result["host"]["durationSec"], "result": f"{stem}.result.json",
        })
        self.save_summary()
        print(f"[{stem}] {'PASS' if passed else 'FAIL'} (stage {result.get('stage')})")
        if not passed:
            raise td.JourneyError(f"Phase {stem} failed at stage {result.get('stage')}; see {self.run_dir / (stem + '.result.json')}")
        self.results[phase] = result
        return result

    def stream(self, argv: list[str], stem: str, redact: dict[str, str]) -> int:
        """flutter test with host actions on AWAIT markers; logged like Recorder."""
        rec = self.rec
        rec.count += 1
        started = time.time()
        lines: list[str] = []
        errors: list[str] = []
        workers: list[threading.Thread] = []
        process = subprocess.Popen(argv, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        assert process.stdout is not None

        def act(n: str, action: str) -> None:
            tag = f"{stem}-a{n}-{action}"
            try:
                seen = answer(self.device, action, tag)
                seen.update({"phase": stem, "n": int(n)})
                self.summary["hostActions"].append(seen)
                (self.run_dir / f"{tag}.host.json").write_text(json.dumps(seen, indent=2) + "\n")
            except Exception as error:  # recorded; the phase then times out
                errors.append(f"{tag}: {error}")
                self.summary["hostActions"].append({"phase": stem, "n": int(n), "action": action, "error": str(error)})

        for line in process.stdout:
            lines.append(line)
            match = AWAIT.search(line)
            if match and match.group(1) == self.run_id:
                worker = threading.Thread(target=act, args=(match.group(3), match.group(4)), daemon=True)
                worker.start()
                workers.append(worker)
            if time.time() - started > 900:
                process.kill()
                lines.append("[orchestrator] killed after 900s\n")
                break
        code = process.wait(timeout=60)
        for worker in workers:
            worker.join(timeout=120)
        shown = [part for part in argv]
        for secret, replacement in redact.items():
            shown = [part.replace(secret, replacement) for part in shown]
        name = f"{rec.count:03d}-{stem}-flutter-test"
        (self.run_dir / "commands" / f"{name}.log").write_text("".join(lines))
        with (self.run_dir / "commands.jsonl").open("a") as handle:
            handle.write(json.dumps({
                "n": rec.count, "label": f"{stem}-flutter-test", "argv": shown, "exit": code,
                "durationSec": round(time.time() - started, 3),
                "startedAt": dt.datetime.fromtimestamp(started, dt.timezone.utc).isoformat(),
                "output": f"commands/{name}.log", "hostActionErrors": errors,
            }) + "\n")
        return code

    def offline(self, online: bool, label: str) -> None:
        observed = td.set_online(self.rec, self.serial["owner"], online)
        observed.update({"at": label})
        self.summary["network"].append(observed)
        self.save_summary()

    def clear_app(self, label: str) -> None:
        serial = self.serial["owner"]
        installed = self.rec.run(td.adb(serial, "shell", "pm", "path", PACKAGE), label=f"{label}-app-installed", check=False)
        if installed.returncode == 0 and "package:" in installed.stdout:
            self.rec.run(td.adb(serial, "shell", "pm", "clear", PACKAGE), label=f"{label}-app-clear")

    def journey_offline(self, step: int) -> int:
        self.clear_app("a")
        a1 = self.phase(step, "owner", "a-setup")
        self.offline(False, "a-before-offline-restart")
        self.stop_app("owner", f"{step:02d}")
        a2 = self.phase(step + 1, "owner", "a-offline-unlock", {"before": a1["out"]["before"]})
        self.stop_app("owner", f"{step + 1:02d}")
        self.phase(step + 2, "owner", "a-offline-restart", {"after": a2["out"]["after"], "transactionId": a2["out"]["transactionId"]})
        self.stop_app("owner", f"{step + 2:02d}")
        self.offline(True, "a-after")
        return step + 3

    def journey_lock(self, step: int) -> int:
        self.clear_app("b")
        self.phase(step, "owner", "b-setup")
        for phase in ("b-fail-retry", "b-passcode", "b-biometric-off", "b-off-restart"):
            self.stop_app("owner", f"{step:02d}")
            step += 1
            self.phase(step, "owner", phase)
        self.stop_app("owner", f"{step:02d}")
        return step + 1


def prepare_security(rec: td.Recorder, serial: str, run_dir: Path) -> dict:
    """OS screen-lock PIN + one enrolled emulator fingerprint (finger 1)."""
    device = Device(rec, serial, run_dir)
    # Keep the screen on for the whole run so the OS lock screen only appears
    # when the OS itself locks the device.
    # stayon only holds while the device is powered; a booted emulator can
    # report its battery unplugged (mIsPowered=false), and then the keyguard's
    # 10 s user-activity timeout puts it to sleep under the PIN bouncer.
    rec.run([td.ADB, "-s", serial, "emu", "power", "ac", "on"], label="power-ac-on")
    rec.run(td.adb(serial, "shell", "dumpsys", "battery", "set", "ac", "1"), label="battery-ac")
    rec.run(td.adb(serial, "shell", "svc", "power", "stayon", "true"), label="stay-on")
    rec.run(td.adb(serial, "shell", "input", "keyevent", "224"), label="wake")
    device.unlock_keyguard("prepare-start")
    verify = rec.run(td.adb(serial, "shell", "locksettings", "verify", "--old", DEVICE_PIN), label="pin-verify", check=False)
    pin_set = "verified" in verify.stdout.lower() and verify.returncode == 0
    if not pin_set:
        rec.run(td.adb(serial, "shell", "locksettings", "set-pin", DEVICE_PIN), label="pin-set")
    state = device.fingerprint_state("enroll-before")
    count = (state.get("prints") or [{}])[0].get("count", 0)
    if count == 0:
        rec.run(td.adb(serial, "shell", "am", "start", "-a", "android.settings.FINGERPRINT_ENROLL"), label="enroll-open")
        deadline = time.time() + 180
        touches = 0
        while time.time() < deadline:
            time.sleep(1.5)
            nodes = device.dump("enroll")
            texts = [t.lower() for t in Device.texts(nodes)]
            if any("fingerprint added" in t for t in texts):
                device.tap_text(nodes, "Done")
                break
            if any(t.startswith("re-enter your pin") or t.startswith("enter your pin") or t.startswith("confirm your pin") for t in texts):
                rec.run(td.adb(serial, "shell", "input", "text", DEVICE_PIN), label="enroll-pin")
                rec.run(td.adb(serial, "shell", "input", "keyevent", "66"), label="enroll-pin-enter")
                continue
            if device.tap_text(nodes, "I agree") or device.tap_text(nodes, "More"):
                continue
            if any("touch the sensor" in t or "lift" in t or "keep lifting" in t or "touch & hold" in t or "move your finger" in t for t in texts) or touches:
                for _ in range(4):
                    device.finger(GOOD_FINGER, "enroll")
                    touches += 1
        else:
            raise td.JourneyError("Fingerprint enrollment did not complete.")
        rec.run(td.adb(serial, "shell", "input", "keyevent", "3"), label="enroll-home")
    device.unlock_keyguard("prepare")
    after = device.fingerprint_state("enroll-after")
    enrolled = (after.get("prints") or [{}])[0].get("count", 0)
    if enrolled < 1:
        raise td.JourneyError("No fingerprint enrolled on the emulator.")
    return {"devicePinSetByRun": not pin_set, "fingerprintsEnrolled": enrolled, "enrolledByRun": count == 0, "power": device.keyguard_state()["power"]}


def new_run_id() -> str:
    return f"lo{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    devices = td.load_devices()
    td.refuse_if_suite_running()
    if shutil.which("flutter") is None:
        raise td.JourneyError("flutter is not on PATH.")
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-lock-offline-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = LockJourney(run_id, run_dir, {"owner": devices["owner"]}, rec)
    journey.summary.update({
        "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
        "git": subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip(),
        "gitDirty": bool(subprocess.run(["git", "status", "--porcelain"], cwd=ROOT, capture_output=True, text=True).stdout.strip()),
        "journeys": args.only or "offline+lock",
        "limits": [
            "Android emulator (Budget-A), not a physical device; the fingerprint is the emulator's virtual sensor (adb emu finger touch).",
            "Face ID / iPhone biometrics are not automated here.",
            "The device PIN is the emulator's OS screen lock (locksettings), used only as the OS passcode fallback.",
            "Offline = airplane mode + wifi/data disabled + adb reverse removed.",
        ],
    })
    journey.save_summary()
    print(f"run {run_id}\nevidence {run_dir}")
    exit_code = 1
    try:
        info = td.boot(rec, devices["owner"], devices, run_dir)
        journey.serial["owner"] = info["serial"]
        journey.summary["devices"]["owner"] = info
        journey.save_summary()
        td.set_online(rec, info["serial"], True)
        journey.summary["security"] = prepare_security(rec, info["serial"], run_dir)
        journey.device = Device(rec, info["serial"], run_dir)
        journey.save_summary()
        step = 1
        if args.only in (None, "offline"):
            step = journey.journey_offline(step)
        if args.only in (None, "lock"):
            step = journey.journey_lock(step)
        journey.summary["verdict"] = "PASS"
        exit_code = 0
    except (td.JourneyError, subprocess.SubprocessError, OSError, KeyError) as error:
        journey.summary["verdict"] = "FAIL"
        journey.summary["failure"] = str(error)
        print(f"FAIL: {error}", file=sys.stderr)
    finally:
        serial = journey.serial.get("owner")
        if serial:
            try:
                td.set_online(rec, serial, True)
            except td.JourneyError:
                pass
        if not args.keep_running:
            journey.summary["avdSizeMbAfterShutdown"] = td.shutdown([devices["owner"]])
        journey.summary["finishedAt"] = dt.datetime.now(dt.timezone.utc).isoformat()
        journey.save_summary()
        print(f"verdict {journey.summary['verdict']} -> {run_dir / 'summary.json'}")
    return exit_code


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--only", choices=["offline", "lock"])
    run.add_argument("--keep-running", action="store_true")
    sub.add_parser("shutdown")
    args = parser.parse_args()
    try:
        if args.command == "run":
            return command_run(args)
        print(json.dumps(td.shutdown([td.load_devices()["owner"]])))
        return 0
    except td.JourneyError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
