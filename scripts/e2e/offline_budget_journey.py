#!/usr/bin/env python3
"""Android offline budget CRUD + transfer journey (AC-BUD-01, AC-BUD-02).

Governing: specification/PRODUCT_BASELINE.md SB-BUD-1/2/3, SB-DASH-1 (and
SB-LOCK-1 for the one initial authentication). Every device action happens in
the NORMAL app UI via integration_test/android_offline_budget_test.dart, one
`flutter test` process per phase (each phase is a fresh app process):

  1 setup            online   register (API fixture), sign in, create budget
  2 offline-crud     offline  accounts, category, expense/income create, edit,
                              delete, 100.00 transfer; UI vs persisted fold
  3 offline-restart  offline  after `am force-stop`: identical values, ledger
                              digest, op ids and create/edit/delete inventory

Reuses scripts/e2e/two_device_household.py for the device registry
(scripts/e2e/devices.json, brand "budget"), AVD auto-create, the size guard
(> cap -> boot with -wipe-data, never delete), visible emulator window,
per-command logs and the network switch. The device is the registry's
device_b ("Budget-B"), overridable with E2E_DEVICE.

Only one suite for this app may run at a time (Budget-A/B are shared): before
touching an emulator the runner waits, polling every 60 s for up to 90 min,
until no other flutter integration/maestro/xcodebuild suite is running.

Usage:
  scripts/e2e/offline_budget_journey.py run [--keep-running] [--no-wait]
  scripts/e2e/offline_budget_journey.py shutdown
"""

from __future__ import annotations

import argparse
import base64
import datetime as dt
import json
import os
import secrets
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True  # keep scripts/e2e free of __pycache__
sys.path.insert(0, str(Path(__file__).resolve().parent))
import two_device_household as td  # noqa: E402

TEST_FILE = "integration_test/android_offline_budget_test.dart"
WAIT_POLL_SEC = 60
WAIT_LIMIT_SEC = 90 * 60
_OTHER_SUITES = ("two_device_household", "lock_offline")


def load_device() -> tuple[str, dict]:
    devices = td.load_devices()
    name = os.environ.get("E2E_DEVICE") or devices["invitee"]
    return name, devices


def busy_suites() -> list[str]:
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
        if args.startswith(("Cursor Helper", "/Applications/Cursor.app")):
            continue
        if td._SUITE.search(args) or (
            "python" in args and any(name in args for name in _OTHER_SUITES)
        ):
            busy.append(f"{parts[0]} {args[:160]}")
    return busy


def wait_for_quiet_devices(no_wait: bool) -> dict:
    started = time.time()
    polls = 0
    while True:
        busy = busy_suites()
        if not busy:
            return {"waitedSec": round(time.time() - started), "polls": polls}
        if no_wait:
            raise td.JourneyError("Another suite is running:\n  " + "\n  ".join(busy))
        if time.time() - started > WAIT_LIMIT_SEC:
            print("  waited 90 min; proceeding as instructed", file=sys.stderr)
            return {"waitedSec": round(time.time() - started), "polls": polls, "proceededBusy": busy}
        polls += 1
        print(f"  another suite is running; waiting ({polls}):\n    " + "\n    ".join(busy))
        time.sleep(WAIT_POLL_SEC)


class BudgetJourney:
    def __init__(self, run_id: str, run_dir: Path, avd: str, rec: td.Recorder):
        self.run_id = run_id
        self.run_dir = run_dir
        self.avd = avd
        self.rec = rec
        self.serial = ""
        self.results: dict[str, dict] = {}
        self.summary: dict = {
            "runId": run_id,
            "acceptance": ["AC-BUD-01", "AC-BUD-02"],
            "endpoint": td.ENDPOINT,
            "device": {},
            "phases": [],
            "network": [],
            "verdict": "RUNNING",
        }

    def save_summary(self) -> None:
        (self.run_dir / "summary.json").write_text(
            json.dumps(self.summary, indent=2, sort_keys=True) + "\n"
        )

    def phase(self, step: int, phase: str, inputs: dict | None = None) -> dict:
        inputs = inputs or {}
        encoded = base64.urlsafe_b64encode(
            json.dumps(inputs, sort_keys=True).encode()
        ).decode()
        stem = f"{step:02d}-{phase}"
        (self.run_dir / f"{stem}.input.json").write_text(
            json.dumps(inputs, indent=2, sort_keys=True) + "\n"
        )
        print(f"[{stem}] on {self.avd} ({self.serial})")
        started = time.time()
        argv = [
            "flutter",
            "test",
            TEST_FILE,
            "-d",
            self.serial,
            "--no-pub",
            "--no-uninstall",
            f"--dart-define=SYMPLY_AUTH_API_BASE_URL={td.ENDPOINT}",
            f"--dart-define=SYMPLY_E2E_RUN_ID={self.run_id}",
            f"--dart-define=SYMPLY_E2E_PHASE={phase}",
            f"--dart-define=SYMPLY_E2E_DEVICE={self.avd}",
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
            td.adb(
                self.serial,
                "exec-out",
                "run-as",
                td.PACKAGE,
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
            "serial": self.serial,
            "avd": self.avd,
        }
        (self.run_dir / f"{stem}.result.json").write_text(
            json.dumps(result, indent=2, sort_keys=True) + "\n"
        )
        passed = proc.returncode == 0 and result.get("verdict") == "PASS"
        self.summary["phases"].append(
            {
                "step": step,
                "phase": phase,
                "device": self.avd,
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
            raise td.JourneyError(
                f"Phase {stem} failed at stage {result.get('stage')}; "
                f"see {self.run_dir / (stem + '.result.json')}"
            )
        self.results[phase] = result
        return result

    def network(self, online: bool, label: str) -> None:
        observed = td.set_online(self.rec, self.serial, online)
        observed["at"] = label
        self.summary["network"].append(observed)
        self.save_summary()

    def force_stop(self, label: str) -> None:
        self.rec.run(
            td.adb(self.serial, "shell", "am", "force-stop", td.PACKAGE),
            label=f"{label}-force-stop",
        )
        running = self.rec.run(
            td.adb(self.serial, "shell", "pidof", td.PACKAGE),
            label=f"{label}-pidof-after-stop",
            check=False,
        )
        if running.stdout.strip():
            raise td.JourneyError("App process survived force-stop.")

    def run(self) -> None:
        setup = self.phase(1, "setup")
        self.force_stop("01")
        self.network(False, "before-offline-crud")
        crud = self.phase(2, "offline-crud", {"setupOpIds": setup["out"]["setupOpIds"]})
        self.force_stop("02")
        out = crud["out"]
        restart = self.phase(
            3,
            "offline-restart",
            {
                key: out[key]
                for key in (
                    "chequingId",
                    "savingsId",
                    "expenseId",
                    "incomeId",
                    "transferId",
                    "finalValues",
                    "ledgerSha256",
                    "opIds",
                )
            },
        )
        self.force_stop("03")
        if crud["pid"] == restart["pid"]:
            raise td.JourneyError("Restart phase reused the app process.")
        steps = out["steps"]
        values = {
            step: {
                source: {
                    k: steps[step][source].get(k)
                    for k in ("spent", "income", "budgeted", "remaining", "category", "chequing", "savings", "transactions")
                }
                for source in ("ui", "persisted")
            }
            for step in steps
        }
        values["restart"] = {
            source: {
                k: restart["out"]["steps"]["restart"][source].get(k)
                for k in ("spent", "income", "budgeted", "remaining", "category", "chequing", "savings", "transactions")
            }
            for source in ("ui", "persisted")
        }
        before, after = steps["step2"], steps["step3"]
        transfer = {
            source: {
                "chequingDeltaMinor": after[source]["chequingMinor"] - before[source]["chequingMinor"],
                "savingsDeltaMinor": after[source]["savingsMinor"] - before[source]["savingsMinor"],
                "spentUnchanged": after[source]["spentMinor"] == before[source]["spentMinor"],
                "incomeUnchanged": after[source]["incomeMinor"] == before[source]["incomeMinor"],
            }
            # The UI shows RN whole units (U3); minors come from the persisted
            # fold, and the device phase requires UI == formatMoney(persisted).
            for source in ("persisted",)
        }
        persistence = {
            "ledgerSha256": {"crud": out["ledgerSha256"], "restart": restart["out"]["ledgerSha256"]},
            "opCount": {"crud": out["opCount"], "restart": restart["out"]["opCount"]},
            "opInventory": restart["out"]["opInventory"],
            "pids": {"setup": setup["pid"], "crud": crud["pid"], "restart": restart["pid"]},
        }
        (self.run_dir / "values.json").write_text(
            json.dumps({"steps": values, "transfer": transfer, "persistence": persistence}, indent=2, sort_keys=True) + "\n"
        )
        self.summary.update({"values": values, "transfer": transfer, "persistence": persistence})


def new_run_id() -> str:
    stamp = dt.datetime.now().strftime("%m%d%H%M")
    return f"bj{stamp}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    avd, devices = load_device()
    if avd == devices["owner"] and not os.environ.get("E2E_DEVICE"):
        raise td.JourneyError("Registry device_b must differ from device_a.")
    waited = wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-budget-journey-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = BudgetJourney(run_id, run_dir, avd, rec)
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": subprocess.run(["git", "rev-parse", "HEAD"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip(),
            "gitDirty": bool(subprocess.run(["git", "status", "--porcelain"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()),
            "suiteWait": waited,
            "limits": [
                "Android emulator, not a physical device.",
                "One initial online sign-in + budget creation (SB-LOCK-1: local data is available offline after initial authentication); all budgeting happens offline.",
                "Offline = airplane mode + wifi/data disabled + adb reverse to the backend removed; the app reaches the isolated backend only via adb reverse to 127.0.0.1.",
                "Income is 0.00 when the transfer is made (the journey deletes it in step 2); non-zero income across a transfer is covered by the domain tests.",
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
        avd, _ = load_device()
        print(json.dumps(td.shutdown([avd])))
        return 0
    except td.JourneyError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
