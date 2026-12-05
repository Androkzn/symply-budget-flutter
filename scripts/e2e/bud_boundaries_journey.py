#!/usr/bin/env python3
"""Android offline spending-boundaries journey (AC-BUD-04).

Governing: specification/PRODUCT_BASELINE.md SB-BUD-2, SB-BUD-4, SB-SPEND-1
(and SB-LOCK-1 for the one initial authentication). Every device action
happens in the app UI via integration_test/android_bud_boundaries_test.dart,
one `flutter test` process per phase (each phase is a fresh app process):

  1 setup            online   register (API fixture), sign in, create budget
  2 offline-detail   offline  tags + discount + 13 % tax expense; invalid
                              tax/tag/date input refused without a write; pet
                              claim with reimbursement (net in totals);
                              partial return (tax scaled); spending list:
                              claim-word search, bulk tag add, bulk delete
  3 offline-restart  offline  after `am force-stop`: identical values, ledger
                              digest, op ids and detail fields

Reuses scripts/e2e/offline_budget_journey.py (and through it
two_device_household.py) for the device registry (scripts/e2e/devices.json,
brand "budget"), AVD auto-create, the size guard, the visible emulator window,
per-command logs, the network switch and the wait for other suites. The device
is the registry's device_b ("Budget-B"), overridable with E2E_DEVICE.

Usage:
  scripts/e2e/bud_boundaries_journey.py run [--keep-running] [--no-wait]
  scripts/e2e/bud_boundaries_journey.py shutdown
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
import offline_budget_journey as ob  # noqa: E402

td = ob.td
ob.TEST_FILE = "integration_test/android_bud_boundaries_test.dart"
ob._OTHER_SUITES = (*ob._OTHER_SUITES, "offline_budget_journey", "backup_restore_journey")


class BoundariesJourney(ob.BudgetJourney):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.summary["acceptance"] = ["AC-BUD-04"]

    def run(self) -> None:
        setup = self.phase(1, "setup")
        self.force_stop("01")
        self.network(False, "before-offline-detail")
        detail = self.phase(2, "offline-detail", {"setupOpIds": setup["out"]["setupOpIds"]})
        self.force_stop("02")
        out = detail["out"]
        restart = self.phase(
            3,
            "offline-restart",
            {
                key: out[key]
                for key in (
                    "chequingId",
                    "hardwareId",
                    "vetId",
                    "paintId",
                    "finalValues",
                    "ledgerSha256",
                    "opIds",
                    "detail",
                )
            },
        )
        self.force_stop("03")
        if detail["pid"] == restart["pid"]:
            raise td.JourneyError("Restart phase reused the app process.")
        evidence = {
            "finalValues": out["finalValues"],
            "detail": out["detail"],
            "ledgerSha256": {"detail": out["ledgerSha256"], "restart": restart["out"]["ledgerSha256"]},
            "opCount": {"detail": out["opCount"], "restart": restart["out"]["opCount"]},
            "pids": {"setup": setup["pid"], "detail": detail["pid"], "restart": restart["pid"]},
        }
        (self.run_dir / "values.json").write_text(json.dumps(evidence, indent=2, sort_keys=True) + "\n")
        self.summary.update(evidence)


def new_run_id() -> str:
    return f"bb{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    avd, devices = ob.load_device()
    if avd == devices["owner"] and not os.environ.get("E2E_DEVICE"):
        raise td.JourneyError("Registry device_b must differ from device_a.")
    waited = ob.wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-bud-boundaries-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = BoundariesJourney(run_id, run_dir, avd, rec)
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": subprocess.run(["git", "rev-parse", "HEAD"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip(),
            "gitDirty": bool(subprocess.run(["git", "status", "--porcelain"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()),
            "suiteWait": waited,
            "limits": [
                "Android emulator, not a physical device.",
                "One initial online sign-in + budget creation (SB-LOCK-1); all spending actions happen offline.",
                "The spending list is pushed on the budget home navigator by the test until the home wires its own entry point.",
                "Return-candidate search, tag rename/detail screens and regional tax defaults are domain-only or not built (see W10 report).",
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
        avd, _ = ob.load_device()
        print(json.dumps(td.shutdown([avd])))
        return 0
    except td.JourneyError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
