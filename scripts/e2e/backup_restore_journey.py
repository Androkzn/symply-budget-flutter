#!/usr/bin/env python3
"""Android encrypted backup + restore journey (AC-BACKUP-01).

Governing: specification/PRODUCT_BASELINE.md SB-BACKUP-1/2. Every device action
happens in the NORMAL app UI via integration_test/android_backup_restore_test.dart,
one `flutter test` process per phase (each phase is a fresh app process):

  1 backup    online   register (API fixture), sign in, create budget data,
                       Backup & Restore -> Back up now, read + confirm phrase
  host                 pull the sealed file, derive damaged variants
                       (truncated / damaged header / unsupported version),
                       `pm clear` (wipe ALL app data), push the files back into
                       the app's backup folder
  2 restore   online   sign in again, fresh budget; four failures (truncated,
                       damaged header, unsupported version, wrong phrase) and an
                       invalid phrase each fail cleanly with local data
                       byte-identical; then the intact file restores and the
                       canonical ledger digest equals phase 1's
  3 restart   offline  cold start: restored ledger is durable

Reuses scripts/e2e/two_device_household.py for the device registry
(scripts/e2e/devices.json, brand "budget"), AVD auto-create, the size guard
(> cap -> boot with -wipe-data, never delete), visible emulator window,
per-command logs and the network switch; and offline_budget_journey.py for the
one-suite-at-a-time wait (extended here to every runner of this app). The device is the registry's device_b ("Budget-B"),
overridable with E2E_DEVICE.

Usage:
  scripts/e2e/backup_restore_journey.py run [--keep-running] [--no-wait]
  scripts/e2e/backup_restore_journey.py shutdown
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
import shlex
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True  # keep scripts/e2e free of __pycache__
sys.path.insert(0, str(Path(__file__).resolve().parent))
import offline_budget_journey as obj  # noqa: E402
import two_device_household as td  # noqa: E402

TEST_FILE = "integration_test/android_backup_restore_test.dart"
BACKUP_DIR = "app_flutter/budget-backups"
INTACT = "symply-budget-backup.json"
VARIANTS = {
    "truncated": "truncated-symply-budget-backup.json",
    "corruptHeader": "damaged-header-symply-budget-backup.json",
    "unsupportedVersion": "future-version-symply-budget-backup.json",
}


WAIT_POLL_SEC = 60
WAIT_LIMIT_SEC = 90 * 60
# Any other suite of this app (Budget-A/B are shared): the flutter/maestro/
# xcodebuild test processes plus a Python host runner (`scripts/e2e/*.py run`).
# Only real processes count: shell wrappers or monitors whose command TEXT
# mentions a runner are not suites.
_RUNNER = re.compile(r"^\S*[Pp]ython\S*(\s+-\S+)*\s+\S*scripts/e2e/\S+\.py\s+run\b")


def _ancestors() -> set[int]:
    chain, pid = set(), os.getpid()
    while pid > 1 and pid not in chain:
        chain.add(pid)
        out = subprocess.run(["ps", "-o", "ppid=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        pid = int(out) if out.isdigit() else 0
    return chain


def busy_suites() -> list[str]:
    listing = subprocess.run(["ps", "-axo", "pid=,args="], capture_output=True, text=True, check=True).stdout
    own = _ancestors()
    busy = []
    for line in listing.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2 or int(parts[0]) in own:
            continue
        args = parts[1]
        if args.startswith(("Cursor Helper", "/Applications/Cursor.app")) or "ps -axo" in args:
            continue
        if args.startswith(("/bin/zsh", "/bin/bash", "/bin/sh", "zsh", "bash", "sh ")):
            continue
        if td._SUITE.search(args) or _RUNNER.search(args):
            busy.append(f"{parts[0]} {args[:160]}")
    return busy


def wait_for_quiet_devices(no_wait: bool) -> dict:
    started, polls = time.time(), 0
    while True:
        busy = busy_suites()
        if not busy:
            return {"waitedSec": round(time.time() - started), "polls": polls}
        if no_wait:
            raise td.JourneyError("Another suite is running:\n  " + "\n  ".join(busy))
        if time.time() - started > WAIT_LIMIT_SEC:
            raise td.JourneyError("Another suite still running after 90 min:\n  " + "\n  ".join(busy))
        polls += 1
        print(f"  another suite is running; waiting ({polls}):\n    " + "\n    ".join(busy), flush=True)
        time.sleep(WAIT_POLL_SEC)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


class BackupJourney(obj.BudgetJourney):
    def __init__(self, run_id: str, run_dir: Path, avd: str, rec: td.Recorder):
        super().__init__(run_id, run_dir, avd, rec)
        self.summary["acceptance"] = ["AC-BACKUP-01"]
        self.summary["files"] = {}

    def phase(self, step: int, phase: str, inputs: dict | None = None) -> dict:
        # Same per-phase runner, pointed at the backup test file.
        previous = obj.TEST_FILE
        obj.TEST_FILE = TEST_FILE
        try:
            return super().phase(step, phase, inputs)
        finally:
            obj.TEST_FILE = previous

    def pull_backup(self) -> bytes:
        proc = subprocess.run(
            td.adb(self.serial, "exec-out", "run-as", td.PACKAGE, "cat", f"{BACKUP_DIR}/{INTACT}"),
            capture_output=True,
        )
        self.log("pull-backup-file", proc.args, proc.returncode, f"{len(proc.stdout)} bytes\n{proc.stderr.decode(errors='replace')}")
        if proc.returncode != 0 or not proc.stdout:
            raise td.JourneyError("Could not pull the backup file from the app sandbox.")
        return proc.stdout

    def push_file(self, name: str, data: bytes) -> None:
        # `adb exec-in` does not pass a quoted script through run-as reliably;
        # send the bytes as base64 inside one device-shell command instead.
        encoded = base64.b64encode(data).decode()
        script = shlex.quote(f"echo {encoded} | base64 -d > {BACKUP_DIR}/{name}")
        argv = td.adb(self.serial, "shell", f"run-as {td.PACKAGE} sh -c {script}")
        proc = subprocess.run(argv, capture_output=True)
        shown = [part.replace(encoded, f"<base64 of {name}>") for part in argv]
        self.log(f"push-{name}", shown, proc.returncode, proc.stdout.decode(errors="replace") + proc.stderr.decode(errors="replace"))
        if proc.returncode != 0:
            raise td.JourneyError(f"Could not push {name}.")

    def log(self, label: str, argv: list[str], code: int, output: str) -> None:
        self.rec.count += 1
        name = f"{self.rec.count:03d}-{label.lower().replace('.', '-')}"
        (self.run_dir / "commands" / f"{name}.log").write_text(output)
        with (self.run_dir / "commands.jsonl").open("a") as handle:
            handle.write(
                json.dumps(
                    {
                        "n": self.rec.count,
                        "label": label,
                        "argv": argv,
                        "exit": code,
                        "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
                        "output": f"commands/{name}.log",
                    }
                )
                + "\n"
            )

    def make_variants(self, intact: bytes) -> dict[str, bytes]:
        document = json.loads(intact)
        header = dict(document, saltB64="AAAA")  # 3-byte salt: corrupt header
        future = dict(document, version=4)  # well-formed, unknown version
        return {
            INTACT: intact,
            VARIANTS["truncated"]: intact[: len(intact) // 2],
            VARIANTS["corruptHeader"]: json.dumps(header).encode(),
            VARIANTS["unsupportedVersion"]: json.dumps(future).encode(),
        }

    def run(self) -> None:
        backup = self.phase(1, "backup")
        out = backup["out"]
        self.force_stop("01")

        # ---- host: pull, derive variants, wipe app data, push files back.
        intact = self.pull_backup()
        if sha256(intact) != out["fileSha256"]:
            raise td.JourneyError("Pulled file differs from the file the app wrote.")
        files = self.make_variants(intact)
        evidence = self.run_dir / "backup-files"
        evidence.mkdir()
        for name, data in files.items():
            (evidence / name).write_bytes(data)
            self.summary["files"][name] = {"sha256": sha256(data), "bytes": len(data)}
        self.save_summary()
        self.rec.run(td.adb(self.serial, "shell", "pm", "clear", td.PACKAGE), label="pm-clear")
        listing = self.rec.run(
            td.adb(self.serial, "shell", "run-as", td.PACKAGE, "ls", "-a", "app_flutter", "files"),
            label="after-clear-listing",
            check=False,
        )
        self.summary["appDataAfterClear"] = listing.stdout.strip()[-400:]
        if "encrypted-vaults" in listing.stdout or INTACT in listing.stdout:
            raise td.JourneyError("pm clear left app data behind.")
        self.rec.run(
            td.adb(self.serial, "shell", "run-as", td.PACKAGE, "mkdir", "-p", BACKUP_DIR),
            label="mkdir-backup-dir",
        )
        for name, data in files.items():
            self.push_file(name, data)
        sums = self.rec.run(
            td.adb(self.serial, "shell", "run-as", td.PACKAGE, "sh", "-c", shlex.quote(f"sha256sum {BACKUP_DIR}/*")),
            label="pushed-sha256",
        ).stdout
        for name, data in files.items():
            if f"{sha256(data)}  {BACKUP_DIR}/{name}" not in sums:
                raise td.JourneyError(f"Pushed {name} does not match.")

        restore = self.phase(
            2,
            "restore",
            {
                key: out[key]
                for key in ("phrase", "ledgerDigests", "opIds", "counts", "balances", "deviceId")
            },
        )
        self.force_stop("02")
        self.network(False, "before-restart")
        restart = self.phase(
            3,
            "restart",
            {"ledgerDigests": restore["out"]["ledgerDigests"], "balances": restore["out"]["balances"]},
        )
        self.force_stop("03")
        self.network(True, "after-restart")
        if len({backup["pid"], restore["pid"], restart["pid"]}) != 3:
            raise td.JourneyError("A phase reused an app process.")
        sealed = out["ledgerDigests"]
        values = {
            "ledgerDigests": {
                "sealed": sealed,
                "afterRestore": restore["out"]["ledgerDigests"],
                "afterColdStart": restart["out"]["ledgerDigests"],
                "identical": sealed == restore["out"]["ledgerDigests"] == restart["out"]["ledgerDigests"],
            },
            "counts": {"sealed": out["counts"], "restored": restore["out"]["counts"]},
            "balances": {"sealed": out["balances"], "restored": restore["out"]["balances"]},
            "failures": restore["out"]["failures"],
            "deviceIdChanged": restore["notes"].get("deviceIdChanged"),
            "pids": {"backup": backup["pid"], "restore": restore["pid"], "restart": restart["pid"]},
        }
        if not values["ledgerDigests"]["identical"]:
            raise td.JourneyError("Ledger digests differ across backup/restore/restart.")
        (self.run_dir / "values.json").write_text(json.dumps(values, indent=2, sort_keys=True) + "\n")
        self.summary.update({"values": values})


def new_run_id() -> str:
    return f"bk{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    avd, devices = obj.load_device()
    waited = wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-backup-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = BackupJourney(run_id, run_dir, avd, rec)
    git = lambda *a: subprocess.run(["git", *a], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()  # noqa: E731
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": git("rev-parse", "HEAD"),
            "gitDirty": bool(git("status", "--porcelain")),
            "suiteWait": waited,
            "limits": [
                "Android emulator, not a physical device.",
                "Budget data is created through the app's BudgetController/WishActions write paths (the same ones the forms call), not by tapping every form; backup, phrase, failures and restore are driven in the Backup & Restore UI.",
                "The Backup & Restore page is opened with backup_composition.openBackupPage over the running app's own VaultAccessController/HouseholdRuntime; the menu entry itself is wired by the integrator.",
                "No file picker package is installed: the files reach the app's backup folder by adb (run-as) after `pm clear`, standing in for the member bringing the file back.",
                "Single personal ledger on device; multi-household bundles are covered by test/backup/backup_service_test.dart.",
                "The synthetic recovery phrase of the synthetic account is recorded in the phase-1 result and phase-2 input.",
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
        journey.network(True, "before-backup")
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
