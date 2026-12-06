#!/usr/bin/env python3
"""Android UI quality journey (AC-UI-01).

Governing: specification/PRODUCT_BASELINE.md SB-QUALITY-1. Every device
action happens in the NORMAL app UI via integration_test/android_ui_quality_test.dart,
one `flutter test` process per phase (each phase is a fresh app process):

  1 setup       online   light, font 1.0: register (API fixture), sign in,
                         create the budget, seed account/category/expense;
                         sign-in, welcome and vault-create screens inspected
  2 tour-light  offline  light, font 2.0: dashboard, spending, add/edit
                         transaction, spending list, planning (home tab and
                         tools), wishes, savings, pension, households + join
                         (offline error), backup & restore, data & privacy
  3 tour-dark   offline  dark, font 2.0: the same tour, then sign out and an
                         offline sign-in attempt (error message)

Every screen: no overflow/render errors, Flutter's Android/iOS tap target,
labeled tap target and text contrast guidelines, a label on every interactive
semantics node (`tester.ensureSemantics`, TalkBack-style), the expected
theme and font scale, and a PNG of the frame (pulled to screens/).

The host switches the system font scale (`settings put system font_scale`)
and dark mode (`cmd uimode night`) between phases and restores both after.

Reuses scripts/e2e/offline_budget_journey.py (per-phase runner, network switch,
force-stop) and backup_restore_journey.py (one-suite-at-a-time wait), which
reuse two_device_household.py for the device registry (scripts/e2e/devices.json,
brand "budget"), AVD auto-create, the size guard, the visible emulator window
and per-command logs. The device is the registry's device_b ("Budget-B"),
overridable with E2E_DEVICE.

Usage:
  scripts/e2e/ui_quality_journey.py run [--keep-running] [--no-wait]
  scripts/e2e/ui_quality_journey.py shutdown
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import secrets
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True  # keep scripts/e2e free of __pycache__
sys.path.insert(0, str(Path(__file__).resolve().parent))
import backup_restore_journey as brj  # noqa: E402
import offline_budget_journey as obj  # noqa: E402
import two_device_household as td  # noqa: E402

TEST_FILE = "integration_test/android_ui_quality_test.dart"
LARGE_FONT = 2.0


class UiQualityJourney(obj.BudgetJourney):
    def __init__(self, run_id: str, run_dir: Path, avd: str, rec: td.Recorder):
        super().__init__(run_id, run_dir, avd, rec)
        self.summary["acceptance"] = ["AC-UI-01"]
        self.summary["display"] = []

    def phase(self, step: int, phase: str, inputs: dict | None = None) -> dict:
        previous = obj.TEST_FILE
        obj.TEST_FILE = TEST_FILE
        try:
            return super().phase(step, phase, inputs)
        finally:
            obj.TEST_FILE = previous
            self.pull_screens(phase)

    def display(self, font_scale: float, dark: bool, label: str) -> dict:
        """Sets and reads back the system font scale and dark mode."""
        self.rec.run(
            td.adb(self.serial, "shell", "settings", "put", "system", "font_scale", str(font_scale)),
            label=f"{label}-font-scale",
        )
        self.rec.run(
            td.adb(self.serial, "shell", "cmd", "uimode", "night", "yes" if dark else "no"),
            label=f"{label}-night",
        )
        scale = self.rec.run(
            td.adb(self.serial, "shell", "settings", "get", "system", "font_scale"),
            label=f"{label}-font-scale-read",
        ).stdout.strip()
        night = self.rec.run(
            td.adb(self.serial, "shell", "cmd", "uimode", "night"),
            label=f"{label}-night-read",
        ).stdout.strip()
        observed = {"at": label, "fontScale": scale, "night": night}
        if abs(float(scale) - font_scale) > 0.01 or night != f"Night mode: {'yes' if dark else 'no'}":
            raise td.JourneyError(f"Display settings did not apply: {observed}")
        self.summary["display"].append(observed)
        self.save_summary()
        return observed

    def pull_screens(self, phase: str) -> None:
        listing = subprocess.run(
            td.adb(self.serial, "exec-out", "run-as", td.PACKAGE, "ls", "files/symply-e2e"),
            capture_output=True,
            text=True,
        ).stdout.split()
        prefix = f"{self.run_id}-{phase}-"
        out = self.run_dir / "screens"
        out.mkdir(exist_ok=True)
        for name in sorted(n for n in listing if n.startswith(prefix) and n.endswith(".png")):
            data = subprocess.run(
                td.adb(self.serial, "exec-out", "run-as", td.PACKAGE, "cat", f"files/symply-e2e/{name}"),
                capture_output=True,
            ).stdout
            (out / name[len(self.run_id) + 1 :]).write_bytes(data)

    def run(self) -> None:
        self.display(1.0, False, "before-setup")
        self.phase(1, "setup", {"textScale": 1.0, "brightness": "light"})
        self.force_stop("01")
        self.network(False, "before-tours")
        self.display(LARGE_FONT, False, "before-tour-light")
        light = self.phase(2, "tour-light", {"textScale": LARGE_FONT, "brightness": "light"})
        self.force_stop("02")
        self.display(LARGE_FONT, True, "before-tour-dark")
        dark = self.phase(3, "tour-dark", {"textScale": LARGE_FONT, "brightness": "dark"})
        self.force_stop("03")
        screens = {}
        for phase in ("setup", "tour-light", "tour-dark"):
            for name, screen in self.results[phase]["out"]["screens"].items():
                screens[f"{phase}/{name}"] = {
                    "findings": screen["findings"],
                    "brightness": screen["brightness"],
                    "textScale": screen["textScale"],
                    "semanticNodes": screen["semanticNodes"],
                    "screenshot": f"screens/{phase}-{name}.png",
                }
        missing = [s["screenshot"] for s in screens.values() if not (self.run_dir / s["screenshot"]).is_file()]
        if missing:
            raise td.JourneyError(f"Screenshots not pulled: {missing}")
        self.summary.update(
            {
                "screens": screens,
                "screenCount": len(screens),
                "findingCount": sum(len(s["findings"]) for s in screens.values()),
                "offlineMessages": {
                    "join": light["out"].get("joinOfflineMessage"),
                    "joinDark": dark["out"].get("joinOfflineMessage"),
                    "signIn": dark["out"].get("signInOfflineMessage"),
                },
                "platform": {p: self.results[p]["out"]["platform"] for p in self.results},
            }
        )
        self.save_summary()


def new_run_id() -> str:
    return f"uq{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    avd, devices = obj.load_device()
    if avd == devices["owner"] and not os.environ.get("E2E_DEVICE"):
        raise td.JourneyError("Registry device_b must differ from device_a.")
    waited = brj.wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-ui-quality-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = UiQualityJourney(run_id, run_dir, avd, rec)
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": subprocess.run(["git", "rev-parse", "HEAD"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip(),
            "gitDirty": bool(subprocess.run(["git", "status", "--porcelain"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()),
            "suiteWait": waited,
            "limits": [
                "Android emulator, not a physical device; one phone form factor (the registry device).",
                "TalkBack itself is not driven: the Flutter semantics tree the accessibility bridge exports is checked.",
                "Screenshots are the Flutter frame (render layer), not the system compositor.",
                "Tours run offline; online screens (sign in, welcome, vault create) are inspected at font 1.0 light only.",
                "Hardware-keyboard traversal is covered by the host widget tests (test/ui_quality), not on the emulator.",
            ],
        }
    )
    journey.save_summary()
    print(f"run {run_id}\nevidence {run_dir}")
    exit_code = 1
    try:
        info = td.boot(rec, avd, devices, run_dir)
        journey.serial = info["serial"]
        journey.summary["device"] = info
        journey.save_summary()
        journey.network(True, "before-setup")
        installed = rec.run(td.adb(journey.serial, "shell", "pm", "path", td.PACKAGE), label="app-installed", check=False)
        if installed.returncode == 0 and "package:" in installed.stdout:
            rec.run(td.adb(journey.serial, "shell", "pm", "clear", td.PACKAGE), label="app-clear")
            journey.summary["device"]["appDataCleared"] = True
        journey.run()
        journey.summary["verdict"] = "PASS"
        exit_code = 0
    except (td.JourneyError, subprocess.SubprocessError, OSError, KeyError, ValueError) as error:
        journey.summary["verdict"] = "FAIL"
        journey.summary["failure"] = str(error)
        print(f"FAIL: {error}", file=sys.stderr)
    finally:
        if journey.serial:
            for restore in (
                lambda: td.set_online(rec, journey.serial, True),
                lambda: journey.display(1.0, False, "restore"),
            ):
                try:
                    restore()
                except (td.JourneyError, subprocess.SubprocessError, ValueError):
                    pass
        if not args.keep_running:
            journey.summary["avdSizeMbAfterShutdown"] = td.shutdown([avd])
        journey.summary["finishedAt"] = dt.datetime.now(dt.timezone.utc).isoformat()
        journey.save_summary()
        print(f"verdict {journey.summary['verdict']} -> {run_dir / 'summary.json'}")
    return exit_code


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--keep-running", action="store_true", help="Leave the emulator booted afterwards.")
    run.add_argument("--no-wait", action="store_true", help="Refuse instead of waiting when another suite runs.")
    sub.add_parser("shutdown")
    args = parser.parse_args()
    try:
        if args.command == "run":
            return command_run(args)
        avd, _ = obj.load_device()
        print(json.dumps(td.shutdown([avd])))
        return 0
    except td.JourneyError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
