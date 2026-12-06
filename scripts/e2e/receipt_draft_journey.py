#!/usr/bin/env python3
"""Android receipt-draft journey (AC-AI-02).

Governing: specification/PRODUCT_BASELINE.md SB-AI-2 (SB-LOCK-1 for the one
initial authentication). integration_test/android_receipt_draft_test.dart, one
`flutter test` process per phase (each phase is a fresh app process). The
extractor and image picker are the deterministic fakes injected by the test;
no AI provider and no camera plugin are involved:

  1 setup     online   register (API fixture), sign in, create budget, one
                       account and a Groceries category
  2 receipt   offline  gate denial (no extraction), scan + edit + CANCEL
                       (digest and op ids unchanged), scan + edit + BACK
                       (unchanged), scan + edit + CONFIRM with a double tap
                       (exactly two expense ops, no duplicates), then a draft
                       left open in review when the process is killed
  3 restart   offline  after `am force-stop`: confirmed rows, ledger digest and
                       op ids identical; the open draft left nothing behind

Reuses scripts/e2e/two_device_household.py for the device registry
(scripts/e2e/devices.json, brand "budget"), AVD auto-create, the size guard
(> cap -> boot with -wipe-data, never delete), visible emulator window,
per-command logs and the network switch; offline_budget_journey.py for the
per-phase runner; and backup_restore_journey.py for the one-suite-at-a-time
wait over every runner of this app. The device is the registry's device_b
("Budget-B"), overridable with E2E_DEVICE.

Usage:
  scripts/e2e/receipt_draft_journey.py run [--keep-running] [--no-wait]
  scripts/e2e/receipt_draft_journey.py shutdown
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import secrets
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True  # keep scripts/e2e free of __pycache__
sys.path.insert(0, str(Path(__file__).resolve().parent))
import backup_restore_journey as brj  # noqa: E402
import offline_budget_journey as obj  # noqa: E402
import two_device_household as td  # noqa: E402

TEST_FILE = "integration_test/android_receipt_draft_test.dart"


class ReceiptJourney(obj.BudgetJourney):
    def __init__(self, run_id: str, run_dir: Path, avd: str, rec: td.Recorder):
        super().__init__(run_id, run_dir, avd, rec)
        self.summary["acceptance"] = ["AC-AI-02"]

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
        self.network(False, "before-receipt")
        receipt = self.phase(2, "receipt", {"month": setup["out"]["month"]})
        self.force_stop("02")
        out = receipt["out"]
        restart = self.phase(
            3,
            "restart",
            {key: out[key] for key in ("ledgerSha256", "opIds")},
        )
        self.force_stop("03")
        self.network(True, "after-restart")
        if len({setup["pid"], receipt["pid"], restart["pid"]}) != 3:
            raise td.JourneyError("A phase reused an app process.")
        values = {
            "month": setup["out"]["month"],
            "opsAdded": out["opsAdded"],
            "ledgerSha256": {"receipt": out["ledgerSha256"], "restart": restart["out"]["ledgerSha256"]},
            "identical": out["ledgerSha256"] == restart["out"]["ledgerSha256"],
            "pids": {"setup": setup["pid"], "receipt": receipt["pid"], "restart": restart["pid"]},
        }
        if out["opsAdded"] != 2:
            raise td.JourneyError("Confirm did not write exactly two expenses.")
        if not values["identical"]:
            raise td.JourneyError("The ledger changed across the cold restart.")
        (self.run_dir / "values.json").write_text(json.dumps(values, indent=2, sort_keys=True) + "\n")
        self.summary.update({"values": values})


def new_run_id() -> str:
    return f"rd{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    avd, devices = obj.load_device()
    waited = brj.wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-receipt-draft-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = ReceiptJourney(run_id, run_dir, avd, rec)
    git = lambda *a: subprocess.run(["git", *a], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()  # noqa: E731
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": git("rev-parse", "HEAD"),
            "gitDirty": bool(git("status", "--porcelain")),
            "suiteWait": waited,
            "limits": [
                "Android emulator, not a physical device.",
                "Android emulator, not a physical device.",
                "One initial online sign-in + budget creation (SB-LOCK-1); every receipt action happens offline.",
                "The extractor and picker are deterministic fakes injected by the test; no AI provider is called and no camera/gallery plugin exists.",
                "ReceiptDraftPage is pushed over BudgetHome by the test; its production entry is wired by the integrator.",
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
