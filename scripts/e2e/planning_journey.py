#!/usr/bin/env python3
"""Android planning journey (AC-PLAN-01).

Governing: specification/PRODUCT_BASELINE.md SB-PLAN-1, SB-BUD-1, SB-DASH-1
(and SB-LOCK-1 for the one initial authentication). Every device action
happens in the NORMAL app UI via integration_test/android_planning_test.dart,
one `flutter test` process per phase (each phase is a fresh app process):

  1 setup            online   register (API fixture), sign in, create budget
  2 offline-plan     offline  account, category, 40.00 expense; Planning tools:
                              500.00 cap for this month + "Same for rest of
                              year", 10% Groceries sub-budget, 120.00 planned
                              spending this month; planning view == dashboard
                              == persisted fold after every step
  3 offline-restart  offline  after `am force-stop`: identical planning and
                              dashboard values, ledger digest, op inventory

Requires the integrator's entry point: BudgetHome app bar button with tooltip
'Planning tools' that pushes PlanningPage(controller: ...).

Reuses scripts/e2e/offline_budget_journey.py (per-phase runner, network switch,
force-stop) and backup_restore_journey.py (one-suite-at-a-time wait across
every runner of this app), which reuse two_device_household.py for the device
registry (scripts/e2e/devices.json, brand "budget"), AVD auto-create, the size
guard (> cap -> boot with -wipe-data, never delete), the visible emulator
window and per-command logs. The device is the registry's device_b
("Budget-B"), overridable with E2E_DEVICE.

Usage:
  scripts/e2e/planning_journey.py run [--keep-running] [--no-wait]
  scripts/e2e/planning_journey.py shutdown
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

TEST_FILE = "integration_test/android_planning_test.dart"
VALUE_KEYS = ("Cap", "Spent", "Remaining", "Budgeted", "Committed", "Income", "SubBudgets")


class PlanningJourney(obj.BudgetJourney):
    def __init__(self, run_id: str, run_dir: Path, avd: str, rec: td.Recorder):
        super().__init__(run_id, run_dir, avd, rec)
        self.summary["acceptance"] = ["AC-PLAN-01"]

    def phase(self, step: int, phase: str, inputs: dict | None = None) -> dict:
        previous = obj.TEST_FILE
        obj.TEST_FILE = TEST_FILE
        try:
            return super().phase(step, phase, inputs)
        finally:
            obj.TEST_FILE = previous

    def run(self) -> None:
        setup = self.phase(1, "setup")
        self.force_stop("01")
        self.network(False, "before-offline-plan")
        plan = self.phase(2, "offline-plan", {"setupOpIds": setup["out"]["setupOpIds"]})
        self.force_stop("02")
        out = plan["out"]
        restart = self.phase(
            3,
            "offline-restart",
            {key: out[key] for key in ("month", "finalValues", "ledgerSha256", "opInventory")},
        )
        self.force_stop("03")
        if plan["pid"] == restart["pid"]:
            raise td.JourneyError("Restart phase reused the app process.")
        steps = {**out["steps"], **restart["out"]["steps"]}
        values = {
            step: {
                source: {k: steps[step][source].get(k) for k in VALUE_KEYS if k in steps[step][source]}
                for source in ("ui", "dashboard", "persisted")
            }
            for step in steps
        }
        persistence = {
            "ledgerSha256": {"plan": out["ledgerSha256"], "restart": restart["out"].get("ledgerSha256", out["ledgerSha256"])},
            "opCount": {"plan": out["opCount"], "restart": restart["out"]["opCount"]},
            "opInventory": restart["out"]["opInventory"],
            "yearSummary": out["yearSummary"],
            "month": out["month"],
            "pids": {"setup": setup["pid"], "plan": plan["pid"], "restart": restart["pid"]},
        }
        (self.run_dir / "values.json").write_text(
            json.dumps({"steps": values, "persistence": persistence}, indent=2, sort_keys=True) + "\n"
        )
        self.summary.update({"values": values, "persistence": persistence})


def new_run_id() -> str:
    return f"pj{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    avd, devices = obj.load_device()
    if avd == devices["owner"] and not os.environ.get("E2E_DEVICE"):
        raise td.JourneyError("Registry device_b must differ from device_a.")
    waited = brj.wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-planning-journey-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = PlanningJourney(run_id, run_dir, avd, rec)
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": subprocess.run(["git", "rev-parse", "HEAD"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip(),
            "gitDirty": bool(subprocess.run(["git", "status", "--porcelain"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()),
            "suiteWait": waited,
            "limits": [
                "Android emulator, not a physical device.",
                "One initial online sign-in + budget creation (SB-LOCK-1); all planning happens offline.",
                "Offline = airplane mode + wifi/data disabled + adb reverse to the backend removed.",
                "Values are for the emulator's current month; the cap is applied to the rest of that calendar year.",
                "Concurrent multi-device planning edits are covered by the domain tests, not this one-device journey.",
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
    except (td.JourneyError, subprocess.SubprocessError, OSError, KeyError) as error:
        journey.summary["verdict"] = "FAIL"
        journey.summary["failure"] = str(error)
        print(f"FAIL: {error}", file=sys.stderr)
    finally:
        if journey.serial:
            try:
                td.set_online(rec, journey.serial, True)
            except td.JourneyError:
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
