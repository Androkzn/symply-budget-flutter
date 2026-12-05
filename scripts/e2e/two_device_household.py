#!/usr/bin/env python3
"""Android Budget-A/B two-device household + convergence journey.

Evidence for AC-HH-01 (invite -> approval -> full history on the second
device) and AC-SYNC-01 (two offline devices converge after reconnect).
Governing: specification/PRODUCT_BASELINE.md SB-HH-2/3, SB-SYNC-1/3.

The host orchestrates; every device action happens in the NORMAL app UI via
integration_test/android_two_device_household_test.dart, one `flutter test`
process per phase per device (each phase is a fresh app process). Values that
cross devices (invite code, op ids, digests) travel only through host-side
files in the run directory and the `SYMPLY_E2E_INPUT` dart-define; the server
sees nothing beyond the real API.

Devices come from scripts/e2e/devices.json (brand "budget": device_a /
device_b), overridable with E2E_DEVICE_A / E2E_DEVICE_B (E2E_ANDROID_AVD also
overrides device A). Missing AVDs are created. An AVD over the size cap is
booted with -wipe-data (never deleted). Emulators run with a visible window.

Backend: an isolated stand on host 127.0.0.1:<port> (default 18080), reached
from each emulator through `adb reverse` (the app's debug-loopback opt-in only
accepts 127.0.0.1/localhost). Offline = airplane mode + wifi/data disabled +
the adb reverse removed, so the backend is unreachable from the app.

Usage:
  scripts/e2e/two_device_household.py run [--skip-offline] [--keep-running]
  scripts/e2e/two_device_household.py devices   # create/boot only
  scripts/e2e/two_device_household.py shutdown  # stop Budget-A/B emulators
"""

from __future__ import annotations

import argparse
import base64
import datetime as dt
import hashlib
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REGISTRY = ROOT / "scripts" / "e2e" / "devices.json"
BRAND = "budget"
PACKAGE = "com.andreitekhtelev.symply_budget_flutter"
TEST_FILE = "integration_test/android_two_device_household_test.dart"
SDK = Path(
    os.environ.get("ANDROID_HOME")
    or os.environ.get("ANDROID_SDK_ROOT")
    or Path.home() / "Library" / "Android" / "sdk"
)
ADB = str(SDK / "platform-tools" / "adb")
EMULATOR = str(SDK / "emulator" / "emulator")
AVDMANAGER = str(SDK / "cmdline-tools" / "latest" / "bin" / "avdmanager")
AVD_HOME = Path(os.environ.get("ANDROID_AVD_HOME") or Path.home() / ".android" / "avd")
EVIDENCE_ROOT = (
    Path.home()
    / ".codex"
    / "project-journals"
    / "symply-budget-flutter"
    / ".sdd"
    / "evidence"
)
BACKEND_PORT = int(os.environ.get("E2E_BACKEND_PORT", "18080"))
ENDPOINT = f"http://127.0.0.1:{BACKEND_PORT}/v1"
# Host side of `adb reverse`; zk_scan.py points it at a recording relay.
HOST_PORT = BACKEND_PORT


class JourneyError(RuntimeError):
    pass


# --------------------------------------------------------------- registry --


def load_devices() -> dict:
    registry = json.loads(REGISTRY.read_text())[BRAND]
    device_a = (
        os.environ.get("E2E_DEVICE_A")
        or os.environ.get("E2E_ANDROID_AVD")
        or registry["device_a"]
    )
    device_b = os.environ.get("E2E_DEVICE_B") or registry["device_b"]
    if device_a == device_b:
        raise JourneyError("Device A and device B must be different AVDs.")
    return {
        "owner": device_a,
        "invitee": device_b,
        "image": registry["android_system_image"],
        "profile": registry["android_device_profile"],
        "cap_mb": int(registry.get("avd_size_cap_mb", 800)),
    }


# ---------------------------------------------------------------- logging --


class Recorder:
    """Per-command argv/exit/duration logs, kept under the run directory."""

    def __init__(self, run_dir: Path | None):
        self.run_dir = run_dir
        self.count = 0
        if run_dir is not None:
            (run_dir / "commands").mkdir(parents=True, exist_ok=True)

    def run(
        self,
        argv: list[str],
        *,
        label: str,
        check: bool = True,
        timeout: float | None = None,
        redact: dict[str, str] | None = None,
        echo: bool = False,
    ) -> subprocess.CompletedProcess:
        self.count += 1
        started = time.time()
        stdout_lines: list[str] = []
        process = subprocess.Popen(
            argv,
            cwd=ROOT,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
        try:
            assert process.stdout is not None
            for line in process.stdout:
                stdout_lines.append(line)
                if echo:
                    sys.stdout.write(f"    {line}")
                    sys.stdout.flush()
                if timeout is not None and time.time() - started > timeout:
                    process.kill()
                    stdout_lines.append(f"[orchestrator] killed after {timeout}s\n")
                    break
            code = process.wait(timeout=30)
        except BaseException:
            process.kill()
            raise
        duration = round(time.time() - started, 3)
        output = "".join(stdout_lines)
        shown = list(argv)
        for secret, replacement in (redact or {}).items():
            shown = [part.replace(secret, replacement) for part in shown]
        if self.run_dir is not None:
            name = f"{self.count:03d}-{re.sub(r'[^a-z0-9-]+', '-', label.lower())}"
            (self.run_dir / "commands" / f"{name}.log").write_text(output)
            with (self.run_dir / "commands.jsonl").open("a") as handle:
                handle.write(
                    json.dumps(
                        {
                            "n": self.count,
                            "label": label,
                            "argv": shown,
                            "exit": code,
                            "durationSec": duration,
                            "startedAt": dt.datetime.fromtimestamp(
                                started, dt.timezone.utc
                            ).isoformat(),
                            "output": f"commands/{name}.log",
                        }
                    )
                    + "\n"
                )
        result = subprocess.CompletedProcess(argv, code, output, "")
        if check and code != 0:
            raise JourneyError(f"{label} failed with exit {code}")
        return result


# ------------------------------------------------------------------ guard --

_SUITE = re.compile(
    r"(flutter_tools\.snapshot\s+(test|drive)\b.*integration_test"
    r"|\bmaestro\b.*\btest\b"
    r"|\bxcodebuild\b.*\btest)"
)


def refuse_if_suite_running() -> None:
    """Only one suite for this app at a time (Budget-A/B are shared)."""
    listing = subprocess.run(
        ["ps", "-axo", "pid=,args="], capture_output=True, text=True, check=True
    ).stdout
    own = {os.getpid(), os.getppid()}
    busy = []
    for line in listing.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2 or int(parts[0]) in own:
            continue
        args = parts[1]
        # IDE helper processes embed environment text such as ".maestro/bin".
        if args.startswith(("Cursor Helper", "/Applications/Cursor.app")):
            continue
        if _SUITE.search(args):
            busy.append(f"{parts[0]} {args[:160]}")
    if busy:
        raise JourneyError(
            "Another flutter/maestro/xcodebuild suite is running; refusing to "
            "start:\n  " + "\n  ".join(busy)
        )


# ---------------------------------------------------------------- devices --


def adb(serial: str, *args: str) -> list[str]:
    return [ADB, "-s", serial, *args]


def running_emulators() -> dict[str, str]:
    """AVD name -> serial for running emulators."""
    out = subprocess.run([ADB, "devices"], capture_output=True, text=True).stdout
    found = {}
    for line in out.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 2 and parts[0].startswith("emulator-"):
            name = subprocess.run(
                [ADB, "-s", parts[0], "emu", "avd", "name"],
                capture_output=True,
                text=True,
            ).stdout.splitlines()
            if name:
                found[name[0].strip()] = parts[0]
    return found


def avd_size_mb(name: str) -> int:
    path = AVD_HOME / f"{name}.avd"
    if not path.exists():
        return 0
    out = subprocess.run(["du", "-sk", str(path)], capture_output=True, text=True)
    return int(out.stdout.split()[0]) // 1024


def ensure_avd(rec: Recorder, name: str, devices: dict) -> bool:
    listed = subprocess.run(
        [EMULATOR, "-list-avds"], capture_output=True, text=True
    ).stdout.split()
    if name in listed:
        return False
    package = devices["image"]
    image_dir = SDK / Path(*package.split(";"))
    if not image_dir.exists():
        raise JourneyError(f"System image {package} is not installed.")
    print(f"  creating missing AVD {name} from {package}")
    proc = subprocess.run(
        [
            AVDMANAGER,
            "create",
            "avd",
            "-n",
            name,
            "-k",
            package,
            "-d",
            devices["profile"],
        ],
        input="no\n",
        capture_output=True,
        text=True,
    )
    if rec.run_dir is not None:
        with (rec.run_dir / "commands.jsonl").open("a") as handle:
            handle.write(
                json.dumps(
                    {
                        "label": f"create-avd-{name}",
                        "argv": proc.args,
                        "exit": proc.returncode,
                    }
                )
                + "\n"
            )
    if proc.returncode != 0:
        raise JourneyError(f"avdmanager failed: {proc.stderr[-400:]}")
    return True


def free_port(taken: set[str]) -> int:
    for port in range(5600, 5680, 2):
        if f"emulator-{port}" not in taken:
            return port
    raise JourneyError("No free emulator console port.")


def boot(rec: Recorder, name: str, devices: dict, log_dir: Path) -> dict:
    created = ensure_avd(rec, name, devices)
    running = running_emulators()
    if name in running:
        # Never wipe a booted device: another session may be mid-run.
        serial = running[name]
        info = {"avd": name, "serial": serial, "reused": True, "created": created}
    else:
        size = avd_size_mb(name)
        wipe = size > devices["cap_mb"]
        port = free_port(set(running.values()))
        serial = f"emulator-{port}"
        argv = [
            EMULATOR,
            "-avd",
            name,
            "-port",
            str(port),
            "-no-snapshot",
            "-no-boot-anim",
            "-netdelay",
            "none",
            "-netspeed",
            "full",
        ]
        if wipe:
            argv.append("-wipe-data")
        print(f"  booting {name} on {serial} (size {size} MB, wipe={wipe})")
        log = (log_dir / f"emulator-{name}.log").open("a")
        subprocess.Popen(
            argv, stdout=log, stderr=subprocess.STDOUT, start_new_session=True
        )
        if rec.run_dir is not None:
            with (rec.run_dir / "commands.jsonl").open("a") as handle:
                handle.write(
                    json.dumps({"label": f"boot-{name}", "argv": argv, "exit": None})
                    + "\n"
                )
        info = {
            "avd": name,
            "serial": serial,
            "reused": False,
            "created": created,
            "sizeBeforeBootMb": size,
            "wiped": wipe,
        }
    deadline = time.time() + 420
    while time.time() < deadline:
        state = subprocess.run(
            adb(serial, "shell", "getprop", "sys.boot_completed"),
            capture_output=True,
            text=True,
        ).stdout.strip()
        if state == "1":
            break
        time.sleep(3)
    else:
        raise JourneyError(f"{name} did not finish booting.")
    subprocess.run(adb(serial, "shell", "input", "keyevent", "82"), capture_output=True)
    info["sdk"] = subprocess.run(
        adb(serial, "shell", "getprop", "ro.build.version.sdk"),
        capture_output=True,
        text=True,
    ).stdout.strip()
    return info


def shutdown(names: list[str]) -> dict[str, int]:
    running = running_emulators()
    for name in names:
        serial = running.get(name)
        if serial:
            subprocess.run([ADB, "-s", serial, "emu", "kill"], capture_output=True)
    deadline = time.time() + 60
    while time.time() < deadline and any(n in running_emulators() for n in names):
        time.sleep(2)
    return {name: avd_size_mb(name) for name in names}


# ---------------------------------------------------------------- network --


def set_online(rec: Recorder, serial: str, online: bool) -> dict:
    tag = "online" if online else "offline"
    if online:
        rec.run(adb(serial, "shell", "cmd", "connectivity", "airplane-mode", "disable"), label=f"{serial}-airplane-off")
        rec.run(adb(serial, "shell", "svc", "wifi", "enable"), label=f"{serial}-wifi-on")
        rec.run(adb(serial, "shell", "svc", "data", "enable"), label=f"{serial}-data-on")
        rec.run(adb(serial, "reverse", f"tcp:{BACKEND_PORT}", f"tcp:{HOST_PORT}"), label=f"{serial}-reverse-add")
    else:
        rec.run(adb(serial, "reverse", "--remove", f"tcp:{BACKEND_PORT}"), label=f"{serial}-reverse-remove", check=False)
        rec.run(adb(serial, "shell", "svc", "wifi", "disable"), label=f"{serial}-wifi-off")
        rec.run(adb(serial, "shell", "svc", "data", "disable"), label=f"{serial}-data-off")
        rec.run(adb(serial, "shell", "cmd", "connectivity", "airplane-mode", "enable"), label=f"{serial}-airplane-on")
    time.sleep(2)
    airplane = rec.run(
        adb(serial, "shell", "settings", "get", "global", "airplane_mode_on"),
        label=f"{serial}-observe-airplane-{tag}",
    ).stdout.strip()
    reverse = rec.run(adb(serial, "reverse", "--list"), label=f"{serial}-observe-reverse-{tag}").stdout
    ping = rec.run(
        adb(serial, "shell", "ping", "-c", "1", "-W", "2", "10.0.2.2"),
        label=f"{serial}-observe-ping-{tag}",
        check=False,
    )
    observed = {
        "requested": tag,
        "airplaneModeOn": airplane == "1",
        "backendReverse": f"tcp:{BACKEND_PORT}" in reverse,
        "hostPingExit": ping.returncode,
    }
    if online and (observed["airplaneModeOn"] or not observed["backendReverse"]):
        raise JourneyError(f"{serial} did not come back online: {observed}")
    if not online and (not observed["airplaneModeOn"] or observed["backendReverse"]):
        raise JourneyError(f"{serial} did not go offline: {observed}")
    return observed


# ----------------------------------------------------------------- phases --


class Journey:
    def __init__(self, run_id: str, run_dir: Path, devices: dict, rec: Recorder):
        self.run_id = run_id
        self.run_dir = run_dir
        self.devices = devices
        self.rec = rec
        self.serial: dict[str, str] = {}
        self.results: dict[str, dict] = {}
        # Merged into every phase input (zk_scan.py: {"canary": {...}}).
        self.extra_inputs: dict = {}
        self.summary: dict = {
            "runId": run_id,
            "acceptance": ["AC-HH-01", "AC-SYNC-01"],
            "endpoint": ENDPOINT,
            "devices": {},
            "phases": [],
            "network": [],
            "verdict": "RUNNING",
        }

    def save_summary(self) -> None:
        (self.run_dir / "summary.json").write_text(
            json.dumps(self.summary, indent=2, sort_keys=True) + "\n"
        )

    def phase(self, step: int, role: str, phase: str, inputs: dict | None = None) -> dict:
        serial = self.serial[role]
        inputs = {**self.extra_inputs, **(inputs or {})}
        encoded = base64.urlsafe_b64encode(
            json.dumps(inputs, sort_keys=True).encode()
        ).decode()
        stem = f"{step:02d}-{phase}"
        (self.run_dir / f"{stem}.input.json").write_text(
            json.dumps(inputs, indent=2, sort_keys=True) + "\n"
        )
        print(f"[{stem}] {role} on {self.devices[role]} ({serial})")
        started = time.time()
        argv = [
            "flutter",
            "test",
            TEST_FILE,
            "-d",
            serial,
            "--no-pub",
            "--no-uninstall",
            f"--dart-define=SYMPLY_AUTH_API_BASE_URL={ENDPOINT}",
            f"--dart-define=SYMPLY_E2E_RUN_ID={self.run_id}",
            f"--dart-define=SYMPLY_E2E_PHASE={phase}",
            f"--dart-define=SYMPLY_E2E_ROLE={role}",
            f"--dart-define=SYMPLY_E2E_DEVICE={self.devices[role]}",
            f"--dart-define=SYMPLY_E2E_INPUT={encoded}",
        ]
        proc = self.rec.run(
            argv,
            label=f"{stem}-flutter-test",
            check=False,
            timeout=900,
            redact={encoded: f"<{stem}.input.json>"},
        )
        pulled = subprocess.run(
            adb(
                serial,
                "exec-out",
                "run-as",
                PACKAGE,
                "cat",
                f"files/symply-e2e/{self.run_id}-{phase}.json",
            ),
            capture_output=True,
            text=True,
        )
        try:
            result = json.loads(pulled.stdout)
        except json.JSONDecodeError:
            result = {"verdict": "MISSING", "raw": pulled.stdout[-400:]}
        result["host"] = {
            "flutterExit": proc.returncode,
            "durationSec": round(time.time() - started, 1),
            "serial": serial,
            "avd": self.devices[role],
        }
        (self.run_dir / f"{stem}.result.json").write_text(
            json.dumps(result, indent=2, sort_keys=True) + "\n"
        )
        passed = proc.returncode == 0 and result.get("verdict") == "PASS"
        self.summary["phases"].append(
            {
                "step": step,
                "phase": phase,
                "role": role,
                "device": self.devices[role],
                "pid": result.get("pid"),
                "stage": result.get("stage"),
                "verdict": "PASS" if passed else "FAIL",
                "flutterExit": proc.returncode,
                "durationSec": result["host"]["durationSec"],
                "result": f"{stem}.result.json",
            }
        )
        self.save_summary()
        print(f"[{stem}] {'PASS' if passed else 'FAIL'} (stage {result.get('stage')})")
        if not passed:
            raise JourneyError(
                f"Phase {stem} failed at stage {result.get('stage')}; "
                f"see {self.run_dir / (stem + '.result.json')}"
            )
        self.results[phase] = result
        return result

    def stop_app(self, role: str, label: str) -> None:
        self.rec.run(
            adb(self.serial[role], "shell", "am", "force-stop", PACKAGE),
            label=f"{label}-force-stop-{role}",
        )

    def network(self, online: bool, label: str) -> None:
        for role in ("owner", "invitee"):
            observed = set_online(self.rec, self.serial[role], online)
            observed.update({"role": role, "at": label})
            self.summary["network"].append(observed)
        self.save_summary()

    def run(self, offline: bool) -> None:
        r = self.results
        a1 = self.phase(1, "owner", "owner-setup")
        b1 = self.phase(2, "invitee", "invitee-join", {"inviteCode": a1["out"]["inviteCode"], "householdId": a1["out"]["householdId"]})
        self.phase(3, "owner", "owner-approve", {"inviteeName": b1["out"]["displayName"]})
        history = {
            "householdId": a1["out"]["householdId"],
            "ownerOpIds": a1["out"]["opIds"],
            "ownerLedgerSha256": a1["out"]["ledgerSha256"],
            "ownerProjectionSha256": a1["out"]["projectionSha256"],
        }
        self.phase(4, "invitee", "invitee-complete", history)
        b2 = r["invitee-complete"]
        if b2["out"]["ledgerSha256"] != a1["out"]["ledgerSha256"]:
            raise JourneyError("Full-history digest mismatch after join.")
        if not offline:
            self.finish(None)
            return
        contested = {"contestedPayee": a1["out"]["contestedPayee"], "contestedId": a1["out"]["contestedId"]}
        self.network(False, "before-offline-edits")
        a3 = self.phase(5, "owner", "owner-offline-edit", contested)
        self.stop_app("owner", "05")
        b3 = self.phase(6, "invitee", "invitee-offline-edit", contested)
        self.stop_app("invitee", "06")
        self.phase(7, "owner", "owner-offline-restart", {"expectLedgerSha256": a3["out"]["ledgerSha256"], "expectOpIds": a3["out"]["newOpIds"]})
        self.stop_app("owner", "07")
        self.phase(8, "invitee", "invitee-offline-restart", {"expectLedgerSha256": b3["out"]["ledgerSha256"], "expectOpIds": b3["out"]["newOpIds"]})
        self.stop_app("invitee", "08")
        self.network(True, "after-offline-restarts")
        everything = sorted(set(a1["out"]["opIds"]) | set(a3["out"]["newOpIds"]) | set(b3["out"]["newOpIds"]))
        self.phase(9, "owner", "owner-sync-1", {"ownNewOpIds": a3["out"]["newOpIds"]})
        self.phase(10, "invitee", "invitee-sync-1", {"ownNewOpIds": b3["out"]["newOpIds"], "peerNewOpIds": a3["out"]["newOpIds"]})
        a6 = self.phase(11, "owner", "owner-sync-2", {"allOpIds": everything, "contestedId": a1["out"]["contestedId"]})
        b6 = self.phase(12, "invitee", "invitee-sync-2", {"allOpIds": everything, "contestedId": a1["out"]["contestedId"], "peerLedgerSha256": a6["out"]["ledgerSha256"], "peerProjectionSha256": a6["out"]["projectionSha256"]})
        self.finish({"owner": a6, "invitee": b6, "allOpIds": everything})

    def finish(self, converged: dict | None) -> None:
        r = self.results
        if converged is not None:
            a6, b6 = converged["owner"], converged["invitee"]
            a_bytes = a6["out"]["projectionJson"].encode()
            b_bytes = b6["out"]["projectionJson"].encode()
            comparison = {
                "projectionBytesEqual": a_bytes == b_bytes,
                "projectionSha256Host": {
                    "owner": hashlib.sha256(a_bytes).hexdigest(),
                    "invitee": hashlib.sha256(b_bytes).hexdigest(),
                },
                "ledgerSha256Equal": a6["out"]["ledgerSha256"] == b6["out"]["ledgerSha256"],
                "opCount": {"owner": a6["out"]["opCount"], "invitee": b6["out"]["opCount"], "expected": len(converged["allOpIds"])},
                "totals": {"owner": a6["out"]["totals"], "invitee": b6["out"]["totals"]},
            }
            (self.run_dir / "convergence.json").write_text(json.dumps(comparison, indent=2, sort_keys=True) + "\n")
            self.summary["convergence"] = comparison
            if not (comparison["projectionBytesEqual"] and comparison["ledgerSha256Equal"]):
                raise JourneyError("Devices did not converge.")
            final_ledger = a6["out"]["ledgerSha256"]
        else:
            final_ledger = r["invitee-complete"]["out"]["ledgerSha256"]
        step = len(self.summary["phases"]) + 1
        self.phase(step, "owner", "owner-signout", {"expectLedgerSha256": final_ledger})
        self.phase(step + 1, "invitee", "invitee-signout", {"expectLedgerSha256": final_ledger})


def new_run_id() -> str:
    stamp = dt.datetime.now().strftime("%m%d%H%M")
    return f"td{stamp}-{secrets.token_hex(2)}"


def backend_alive() -> int:
    try:
        urllib.request.urlopen(f"{ENDPOINT}/me", timeout=5)
        return 200
    except urllib.error.HTTPError as error:
        return error.code
    except OSError:
        return 0


def command_run(args: argparse.Namespace) -> int:
    devices = load_devices()
    refuse_if_suite_running()
    if shutil.which("flutter") is None:
        raise JourneyError("flutter is not on PATH.")
    status = backend_alive()
    if status != 401:
        raise JourneyError(f"Isolated backend {ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = EVIDENCE_ROOT / f"flutter-two-device-{run_id}"
    if run_dir.exists():
        raise JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = Recorder(run_dir)
    journey = Journey(run_id, run_dir, {"owner": devices["owner"], "invitee": devices["invitee"]}, rec)
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": subprocess.run(["git", "rev-parse", "HEAD"], cwd=ROOT, capture_output=True, text=True).stdout.strip(),
            "gitDirty": bool(subprocess.run(["git", "status", "--porcelain"], cwd=ROOT, capture_output=True, text=True).stdout.strip()),
            "offlinePhase": not args.skip_offline,
            "limits": [
                "Android emulators, not physical devices.",
                "Offline = airplane mode + wifi/data disabled + adb reverse to the backend removed; the app reaches the isolated backend only via adb reverse to 127.0.0.1.",
                "A second sync round inside a phase is triggered by a simulated app-lifecycle resume platform message; cold restarts are real process restarts.",
            ],
        }
    )
    journey.save_summary()
    print(f"run {run_id}\nevidence {run_dir}")
    exit_code = 1
    try:
        for role in ("owner", "invitee"):
            info = boot(rec, devices[role], devices, run_dir)
            journey.serial[role] = info["serial"]
            journey.summary["devices"][role] = info
        journey.save_summary()
        for role in ("owner", "invitee"):
            set_online(rec, journey.serial[role], True)
            # Each run starts from a fresh app sandbox (synthetic data of an
            # earlier run, e.g. an unfinished attempt, must not leak in).
            installed = rec.run(adb(journey.serial[role], "shell", "pm", "path", PACKAGE), label=f"{role}-app-installed", check=False)
            if installed.returncode == 0 and "package:" in installed.stdout:
                rec.run(adb(journey.serial[role], "shell", "pm", "clear", PACKAGE), label=f"{role}-app-clear")
                journey.summary["devices"][role]["appDataCleared"] = True
        journey.run(offline=not args.skip_offline)
        journey.summary["verdict"] = "PASS"
        exit_code = 0
    except (JourneyError, subprocess.SubprocessError, OSError, KeyError) as error:
        journey.summary["verdict"] = "FAIL"
        journey.summary["failure"] = str(error)
        print(f"FAIL: {error}", file=sys.stderr)
    finally:
        for role, serial in journey.serial.items():
            # Leave both devices online for the next run, whatever happened.
            try:
                set_online(rec, serial, True)
            except JourneyError:
                pass
        if not args.keep_running:
            journey.summary["avdSizeMbAfterShutdown"] = shutdown([devices["owner"], devices["invitee"]])
        journey.summary["finishedAt"] = dt.datetime.now(dt.timezone.utc).isoformat()
        journey.save_summary()
        print(f"verdict {journey.summary['verdict']} -> {run_dir / 'summary.json'}")
    return exit_code


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--skip-offline", action="store_true", help="Stop after the join + full-history phases.")
    run.add_argument("--keep-running", action="store_true", help="Leave the emulators booted afterwards.")
    sub.add_parser("devices")
    sub.add_parser("shutdown")
    args = parser.parse_args()
    try:
        if args.command == "run":
            return command_run(args)
        devices = load_devices()
        if args.command == "devices":
            refuse_if_suite_running()
            rec = Recorder(None)
            for role in ("owner", "invitee"):
                print(json.dumps(boot(rec, devices[role], devices, Path(os.environ.get("TMPDIR", "/tmp")))))
            return 0
        print(json.dumps(shutdown([devices["owner"], devices["invitee"]])))
        return 0
    except JourneyError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
