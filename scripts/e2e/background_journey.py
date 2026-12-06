#!/usr/bin/env python3
"""Android background sync journey (AC-BG-01, SB-NATIVE-3).

Phases (setup/post-check) are `flutter test` runs of
integration_test/android_background_test.dart. Between them the host forces the
WorkManager periodic job (registered by app.main, 15 min, RN
backgroundTasks.ts:89) in a COLD app process:

  1 setup        online: register, sign in, create budget, share as household
  2 wake-online  `am kill`, `cmd jobscheduler run -f` -> exactly ONE new line
                 in files/background-sync.jsonl: status synced, rounds 1
  3 wake-offline airplane mode + no adb reverse, `am kill`, force the job ->
                 exactly one more line: skipped/offline, rounds 0
  4 post-check   online again: still signed in, household unchanged

Reuses offline_budget_journey.py / two_device_household.py (device registry,
AVD auto-create, size guard, visible emulator window, per-command logs).

Usage: scripts/e2e/background_journey.py run [--keep-running] [--no-wait]
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import offline_budget_journey as ob  # noqa: E402
import two_device_household as td  # noqa: E402

ob.TEST_FILE = "integration_test/android_background_test.dart"
LOG = "files/background-sync.jsonl"
WAKE_TIMEOUT_SEC = 120


class BackgroundJourney(ob.BudgetJourney):
    used_jobs: set = set()

    def read_log(self) -> list[dict]:
        out = subprocess.run(
            td.adb(self.serial, "exec-out", "run-as", td.PACKAGE, "cat", LOG),
            capture_output=True, text=True,
        ).stdout
        return [json.loads(line) for line in out.splitlines() if line.strip()]

    def job_id(self) -> str:
        return self.job_ids()[-1]

    def job_ids(self) -> list[str]:
        dump = subprocess.run(
            td.adb(self.serial, "shell", "dumpsys", "jobscheduler"),
            capture_output=True, text=True,
        ).stdout
        ids = re.findall(
            r"JOB \S*:u\d+a\d+/(\d+): \S+ @\S*@" + re.escape(td.PACKAGE) + r"/\S*SystemJobService", dump
        )
        if not ids:
            raise td.JourneyError("No WorkManager job registered for the app.")
        return sorted(set(ids), key=int)

    def rearm(self, label: str) -> None:
        """`flutter test` force-stops the app when a phase ends, which drops the
        JobScheduler entry. WorkManager reschedules on the next process start
        (WM-ForceStopRunnable), so start the app once, as an OS launch would."""
        self.rec.run(
            td.adb(self.serial, "shell", "am", "start", "-n", f"{td.PACKAGE}/.MainActivity"),
            label=f"{label}-launch",
        )
        for _ in range(10):
            time.sleep(3)
            try:
                self.job_id()
                time.sleep(20)  # let the rescheduled periodic run settle
                return
            except td.JourneyError:
                pass
        raise td.JourneyError("WorkManager did not reschedule the periodic job after launch.")

    def kill_background(self, label: str) -> None:
        self.rec.run(td.adb(self.serial, "shell", "input", "keyevent", "KEYCODE_HOME"), label=f"{label}-home", check=False)
        time.sleep(2)
        self.rec.run(td.adb(self.serial, "shell", "am", "kill", td.PACKAGE), label=f"{label}-am-kill", check=False)
        time.sleep(2)
        pid = self.rec.run(td.adb(self.serial, "shell", "pidof", td.PACKAGE), label=f"{label}-pidof", check=False).stdout.strip()
        if pid:
            raise td.JourneyError(f"App process {pid} survived am kill; the wake would not be cold.")

    def wake(self, label: str) -> dict:
        # WorkManager runs a new periodic task once right away (before sign-in:
        # a logged noSession skip), so the baseline is whatever is logged now.
        before = len(self.read_log())
        expect_total = before + 1
        tried: list[str] = []
        self.kill_background(label)
        # A cold process start makes WorkManager reschedule everything (new job
        # ids, cancelling the forced one), so keep that process and force the
        # NEW ids: still an OS-started background process, not the UI.
        for _ in range(8):
            ids = [i for i in self.job_ids() if i not in self.used_jobs]
            if not ids:
                break
            job = ids[0]
            self.used_jobs.add(job)
            tried.append(job)
            self.rec.run(
                td.adb(self.serial, "shell", "cmd", "jobscheduler", "run", "-f", "-n", "androidx.work.systemjobscheduler", td.PACKAGE, job),
                label=f"{label}-run-job-{job}",
            )
            # The periodic job is a no-op when forced (WorkManager: not due);
            # only a one-off job logs a wake.
            deadline = time.time() + 30
            while time.time() < deadline:
                lines = self.read_log()
                if len(lines) >= expect_total:
                    time.sleep(15)  # a duplicate round would show up as a second line
                    lines = self.read_log()
                    if len(lines) != expect_total:
                        raise td.JourneyError(f"{label}: {len(lines)} wakes logged, expected exactly {expect_total}.")
                    return lines[-1]
                time.sleep(3)
        tried_ids = tried
        raise td.JourneyError(f"{label}: no background log line within {WAKE_TIMEOUT_SEC}s (jobs tried {tried_ids}).")

    def run(self) -> None:
        setup = self.phase(1, "setup")
        setup_pid = setup["pid"]
        household = setup["out"]["householdId"]
        self.rearm("01")
        self.kill_background("01")
        online = self.wake("wake-online")
        self.summary["wakeOnline"] = online
        if (online["status"], online["rounds"]) != ("synced", 1) or online["pid"] == setup_pid:
            raise td.JourneyError(f"Online wake not one synced round in a cold process: {online}")
        self.network(False, "before-wake-offline")
        self.kill_background("02")
        offline = self.wake("wake-offline")
        self.summary["wakeOffline"] = offline
        if (offline["status"], offline["skip"], offline["rounds"]) != ("skipped", "offline", 0):
            raise td.JourneyError(f"Offline wake did not skip as offline: {offline}")
        self.network(True, "before-post-check")
        self.phase(2, "post-check", {"householdId": household})
        self.summary["wakeLog"] = self.read_log()


def command_run(args: argparse.Namespace) -> int:
    avd, devices = ob.load_device()
    waited = ob.wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = ob.new_run_id().replace("bj", "bg", 1)
    run_dir = td.EVIDENCE_ROOT / f"flutter-background-journey-{run_id}"
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = BackgroundJourney(run_id, run_dir, avd, rec)
    journey.summary.update({
        "acceptance": ["AC-BG-01"],
        "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
        "git": subprocess.run(["git", "rev-parse", "HEAD"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip(),
        "gitDirty": bool(subprocess.run(["git", "status", "--porcelain"], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()),
        "suiteWait": waited,
        "limits": ["Android emulator; wakes forced with `cmd jobscheduler run -f`, not the OS 15 min timer.",
                   "iOS is not wired."],
    })
    journey.save_summary()
    print(f"run {run_id}\nevidence {run_dir}")
    code = 1
    try:
        info = td.boot(rec, avd, devices, run_dir)
        journey.serial = info["serial"]
        journey.summary["device"] = info
        journey.network(True, "before-setup")
        installed = rec.run(td.adb(journey.serial, "shell", "pm", "path", td.PACKAGE), label="app-installed", check=False)
        if installed.returncode == 0 and "package:" in installed.stdout:
            rec.run(td.adb(journey.serial, "shell", "pm", "clear", td.PACKAGE), label="app-clear")
        journey.run()
        journey.summary["verdict"] = "PASS"
        code = 0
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
    return code


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--keep-running", action="store_true")
    run.add_argument("--no-wait", action="store_true")
    args = parser.parse_args()
    try:
        return command_run(args)
    except td.JourneyError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
