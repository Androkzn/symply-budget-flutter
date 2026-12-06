#!/usr/bin/env python3
"""Android export + local wipe + account deletion journey (AC-DATA-01).

Governing: specification/PRODUCT_BASELINE.md SB-DATA-1 ("CSV/XLSX export, local
wipe, and account deletion are explicit, complete, and auditable"). Every device
action happens in the NORMAL app UI via integration_test/android_data_test.dart,
one `flutter test` process per phase (each phase is a fresh app process):

  1 export     register (API fixture), sign in, budget data of several kinds,
               Export budget -> Excel -> Share export. A host watcher sees the
               Android share sheet take focus, screenshots it and presses Back.
  host         pull the staged .xlsx (run-as), check its sha256 against the app's
               record and read it with an independent reader (zipfile + XML).
  2 erase      cold start into the budget; Data & privacy -> Erase -> confirm;
               local inventory non-empty before, empty after; lands on Sign in.
  host         app files: no *.vault, no device-key commit markers, no staged
               exports in cache.
  3 delete     sign in again, new budget; Data & privacy -> Delete account ->
               confirm; inventory empty after; lands on Sign in.
  host         same file check.
  4 coldstart  fresh process: Sign in screen, nothing owned on the device, the
               old credentials are refused ("Invalid email or password.").

Reuses scripts/e2e/two_device_household.py (device registry
scripts/e2e/devices.json, AVD auto-create, size guard, visible emulator window,
per-command logs) and offline_budget_journey.py / backup_restore_journey.py
(per-phase runner, one-suite-at-a-time wait). The device is the registry's
device_b ("Budget-B"), overridable with E2E_DEVICE.

Usage:
  scripts/e2e/data_journey.py run [--keep-running] [--no-wait]
  scripts/e2e/data_journey.py shutdown
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import io
import json
import re
import secrets
import subprocess
import sys
import threading
import time
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

sys.dont_write_bytecode = True  # keep scripts/e2e free of __pycache__
sys.path.insert(0, str(Path(__file__).resolve().parent))
import backup_restore_journey as brj  # noqa: E402
import offline_budget_journey as obj  # noqa: E402
import two_device_household as td  # noqa: E402

TEST_FILE = "integration_test/android_data_test.dart"
MAIN_NS = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
REL_NS = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
PKG_REL_NS = "{http://schemas.openxmlformats.org/package/2006/relationships}"
REQUIRED_SHEETS = ["Summary", "Accounts", "Income", "Month Goals", "Savings Goals", "Wishes"]
# The Android share sheet: the system chooser or the intent resolver package.
_CHOOSER = re.compile(r"mCurrentFocus=.*(ChooserActivity|ResolverActivity|intentresolver)", re.I)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def read_xlsx(data: bytes) -> dict[str, list[list[str]]]:
    """Independent of the app's Dart code: stdlib zip + XML only."""
    book = zipfile.ZipFile(io.BytesIO(data))
    bad = book.testzip()
    if bad is not None:
        raise td.JourneyError(f"XLSX entry {bad} fails its CRC.")
    names = set(book.namelist())
    for part in ("[Content_Types].xml", "_rels/.rels", "xl/workbook.xml", "xl/_rels/workbook.xml.rels"):
        if part not in names:
            raise td.JourneyError(f"XLSX is missing {part}.")
    rels = {
        r.get("Id"): r.get("Target")
        for r in ET.fromstring(book.read("xl/_rels/workbook.xml.rels")).iter(f"{PKG_REL_NS}Relationship")
    }
    out: dict[str, list[list[str]]] = {}
    for sheet in ET.fromstring(book.read("xl/workbook.xml")).iter(f"{MAIN_NS}sheet"):
        target = rels[sheet.get(f"{REL_NS}id")]
        root = ET.fromstring(book.read(f"xl/{target}"))
        rows = []
        for row in root.iter(f"{MAIN_NS}row"):
            cells = []
            for cell in row.iter(f"{MAIN_NS}c"):
                value = cell.find(f"{MAIN_NS}v")
                text = cell.find(f"{MAIN_NS}is/{MAIN_NS}t")
                cells.append(value.text if value is not None else (text.text if text is not None else ""))
            rows.append(cells)
        out[sheet.get("name")] = rows
    return out


class ShareSheetWatcher(threading.Thread):
    """Polls window focus while the export phase runs; on the share sheet it
    records the focus line, screenshots it and presses Back once."""

    def __init__(self, serial: str, run_dir: Path):
        super().__init__(daemon=True)
        self.serial = serial
        self.run_dir = run_dir
        self.stop = threading.Event()
        self.seen: dict | None = None

    def run(self) -> None:
        while not self.stop.is_set() and self.seen is None:
            focus = subprocess.run(
                td.adb(self.serial, "shell", "dumpsys", "window"), capture_output=True, text=True
            ).stdout
            line = next((l.strip() for l in focus.splitlines() if _CHOOSER.search(l)), None)
            if line:
                shot = subprocess.run(td.adb(self.serial, "exec-out", "screencap", "-p"), capture_output=True)
                (self.run_dir / "share-sheet.png").write_bytes(shot.stdout)
                time.sleep(1.5)
                subprocess.run(td.adb(self.serial, "shell", "input", "keyevent", "4"), capture_output=True)
                self.seen = {
                    "focus": line[:240],
                    "at": dt.datetime.now(dt.timezone.utc).isoformat(),
                    "screenshot": "share-sheet.png",
                }
                return
            time.sleep(1)


class DataJourney(obj.BudgetJourney):
    def __init__(self, run_id: str, run_dir: Path, avd: str, rec: td.Recorder):
        super().__init__(run_id, run_dir, avd, rec)
        self.summary["acceptance"] = ["AC-DATA-01"]
        self.summary["requirements"] = ["SB-DATA-1"]
        self.summary["host"] = {}

    def phase(self, step: int, phase: str, inputs: dict | None = None) -> dict:
        previous = obj.TEST_FILE
        obj.TEST_FILE = TEST_FILE
        try:
            return super().phase(step, phase, inputs)
        finally:
            obj.TEST_FILE = previous

    def run_as(self, label: str, *command: str, binary: bool = False):
        proc = subprocess.run(
            td.adb(self.serial, "exec-out", "run-as", td.PACKAGE, *command), capture_output=True
        )
        (self.run_dir / f"host-{label}.txt").write_bytes(proc.stdout[:20000] if not binary else b"")
        return proc.stdout if binary else proc.stdout.decode(errors="replace")

    def app_files(self, label: str) -> dict:
        listing = self.run_as(label, "sh", "-c", "find files cache no_backup -type f 2>/dev/null")
        files = [l for l in listing.splitlines() if l.strip()]
        found = {
            "vaults": [f for f in files if f.endswith(".vault")],
            "deviceKeyMarkers": [f for f in files if "device_identity" in f and f.endswith(".committed")],
            "stagedExports": [f for f in files if "symply-budget-" in f and f.startswith("cache/")],
            "fileCount": len(files),
        }
        self.summary["host"][label] = found
        self.save_summary()
        return found

    def require_clean(self, label: str) -> None:
        found = self.app_files(label)
        leftovers = found["vaults"] + found["deviceKeyMarkers"] + found["stagedExports"]
        if leftovers:
            raise td.JourneyError(f"{label}: owned data left on the device: {leftovers}")

    def run(self) -> None:
        watcher = ShareSheetWatcher(self.serial, self.run_dir)
        watcher.start()
        try:
            export = self.phase(1, "export")
        finally:
            watcher.stop.set()
            watcher.join(timeout=5)
        self.summary["host"]["shareSheet"] = watcher.seen
        self.save_summary()
        if watcher.seen is None:
            raise td.JourneyError("The Android share sheet never took focus.")
        self.force_stop("01")

        # ---- host: the staged file opens in an independent reader.
        record = export["out"]["export"]
        data = self.run_as("pull-export", "cat", record["relativePath"], binary=True)
        (self.run_dir / record["name"]).write_bytes(data)
        if sha256(data) != record["sha256"]:
            raise td.JourneyError("Pulled export differs from the file the app staged.")
        sheets = read_xlsx(data)
        missing = [s for s in REQUIRED_SHEETS if s not in sheets]
        if missing or list(sheets) != record["sheets"]:
            raise td.JourneyError(f"XLSX sheets wrong: missing {missing}, got {list(sheets)}")
        if any(not rows or not rows[0] for rows in sheets.values()):
            raise td.JourneyError("An XLSX sheet has no header row.")
        self.summary["host"]["xlsx"] = {
            "file": record["name"],
            "sha256": record["sha256"],
            "sheets": {name: len(rows) - 1 for name, rows in sheets.items()},
            "reader": "python zipfile + xml.etree (independent of the app)",
        }
        self.save_summary()

        erase = self.phase(2, "erase")
        self.force_stop("02")
        self.require_clean("after-erase")

        delete = self.phase(3, "delete")
        self.force_stop("03")
        self.require_clean("after-delete")

        cold = self.phase(4, "coldstart")
        self.force_stop("04")
        self.app_files("after-coldstart")
        pids = {p: r["pid"] for p, r in (("export", export), ("erase", erase), ("delete", delete), ("coldstart", cold))}
        if len(set(pids.values())) != 4:
            raise td.JourneyError("A phase reused an app process.")
        values = {
            "export": self.summary["host"]["xlsx"],
            "shareSheet": watcher.seen,
            "erase": {"before": erase["out"]["before"], "after": erase["out"]["after"], "summary": erase["out"].get("summary")},
            "delete": {"before": delete["out"]["before"], "after": delete["out"]["after"]},
            "coldStart": cold["out"]["inventory"],
            "pids": pids,
        }
        (self.run_dir / "values.json").write_text(json.dumps(values, indent=2, sort_keys=True) + "\n")
        self.summary["values"] = values


def new_run_id() -> str:
    return f"dt{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    avd, devices = obj.load_device()
    waited = brj.wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-data-journey-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    journey = DataJourney(run_id, run_dir, avd, rec)
    git = lambda *a: subprocess.run(["git", *a], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()  # noqa: E731
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": git("rev-parse", "HEAD"),
            "gitDirty": bool(git("status", "--porcelain")),
            "suiteWait": waited,
            "limits": [
                "Android emulator, not a physical device.",
                "Budget data is created through BudgetController write paths (the ones the forms call); export, erase and delete are driven in the app UI.",
                "The share sheet is dismissed by the host (Back); no receiving app opens the file on the device. The staged file is read back on the host with an independent XLSX reader.",
                "Saved backups are kept by the erase, as RN keeps them (localDataReset.ts:53-60); this journey makes none.",
                "Sole-member household and mailbox deletion is not observable from a client (non-members get 404).",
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
        journey.network(True, "before-export")
        installed = rec.run(td.adb(journey.serial, "shell", "pm", "path", td.PACKAGE), label="app-installed", check=False)
        if installed.returncode == 0 and "package:" in installed.stdout:
            rec.run(td.adb(journey.serial, "shell", "pm", "clear", td.PACKAGE), label="app-clear")
            journey.summary["device"]["appDataCleared"] = True
        journey.run()
        journey.summary["verdict"] = "PASS"
        exit_code = 0
    except (td.JourneyError, subprocess.SubprocessError, OSError, KeyError, ValueError, zipfile.BadZipFile, ET.ParseError) as error:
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
