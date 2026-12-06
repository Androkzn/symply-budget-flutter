#!/usr/bin/env python3
"""Android Budget-A/B two-device wish journey (AC-WISH-01).

Governing: specification/PRODUCT_BASELINE.md SB-WISH-1 (with SB-SYNC-1 for the
offline merge). Every wish action happens in the normal Wishes tab, form and
detail feed via the `wish-*` phases of
integration_test/android_two_device_household_test.dart, one `flutter test`
process per phase per device (each phase is a fresh app process).

  1-4  owner-setup / invitee-join / owner-approve / invitee-complete
       (the AC-HH-01 phases: shared household, invitee approved)
  5    owner    online   create 3 wishes (notes, estimate, date), edit +
                         estimate, reorder twice, link + note, complete one
  6    invitee  online   sees all of it; creates, re-estimates, notes, links,
                         reorders, deletes an owner note and a wish
  7    owner    online   sees all of it; deletes a wish with the invitee's
                         link (cascade), completes another
  8    invitee  online   receives; ledger + wish projection equal the owner's
  --   both offline
  9/10 owner/invitee offline: same wish, same field (title) and different
       fields (estimate vs notes) edited concurrently, a new wish each, feed
       entries, status change and a reorder each
 11/12 cold restart offline: ledger and wish projection unchanged
  --   both online
 13-15 sync rounds; merged state asserted on device
 16/17 cold restart of each device: state stable and identical

The host compares the canonical wish projection bytes and ledger digests of
both devices after phase 8, phase 15 and the final cold restarts.

Reuses scripts/e2e/two_device_household.py for the device registry
(scripts/e2e/devices.json, brand "budget": device_a / device_b, overridable
with E2E_DEVICE_A / E2E_DEVICE_B), AVD auto-create, the size guard, visible
emulator windows, the network switch and the per-phase runner; and
backup_restore_journey.py for the one-suite-at-a-time wait.

Usage:
  scripts/e2e/wish_two_device_journey.py run [--keep-running] [--no-wait]
  scripts/e2e/wish_two_device_journey.py shutdown
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import re
import secrets
import subprocess
import sys
from pathlib import Path

sys.dont_write_bytecode = True  # keep scripts/e2e free of __pycache__
sys.path.insert(0, str(Path(__file__).resolve().parent))
import backup_restore_journey as brj  # noqa: E402
import two_device_household as td  # noqa: E402


class WishJourney(td.Journey):
    def __init__(self, run_id: str, run_dir: Path, devices: dict, rec: td.Recorder):
        super().__init__(run_id, run_dir, devices, rec)
        self.summary["acceptance"] = ["AC-WISH-01"]
        self.summary["comparisons"] = {}
        self.ids: dict[str, str] = {}
        self.step = 0

    def wish(self, role: str, phase: str, inputs: dict | None = None) -> dict:
        self.step += 1
        result = self.phase(self.step, role, phase, {"ids": dict(self.ids), **(inputs or {})})
        self.ids.update(result["out"].get("ids") or {})
        return result

    def compare(self, label: str, owner: dict, invitee: dict) -> None:
        a = owner["out"]["wishProjectionJson"].encode()
        b = invitee["out"]["wishProjectionJson"].encode()
        comparison = {
            "wishProjectionBytesEqual": a == b,
            "wishProjectionSha256Host": {
                "owner": hashlib.sha256(a).hexdigest(),
                "invitee": hashlib.sha256(b).hexdigest(),
            },
            "wishProjectionBytes": len(a),
            "ledgerSha256": {"owner": owner["out"]["ledgerSha256"], "invitee": invitee["out"]["ledgerSha256"]},
            "ledgerSha256Equal": owner["out"]["ledgerSha256"] == invitee["out"]["ledgerSha256"],
            "fullProjectionBytesEqual": owner["out"]["projectionJson"].encode() == invitee["out"]["projectionJson"].encode(),
            "opCount": {"owner": owner["out"]["opCount"], "invitee": invitee["out"]["opCount"]},
            "wishes": {"owner": owner["out"]["wishes"], "invitee": invitee["out"]["wishes"]},
        }
        self.summary["comparisons"][label] = comparison
        (self.run_dir / f"convergence-{label}.json").write_text(json.dumps(comparison, indent=2, sort_keys=True) + "\n")
        self.save_summary()
        if not (comparison["wishProjectionBytesEqual"] and comparison["ledgerSha256Equal"] and comparison["fullProjectionBytesEqual"]):
            raise td.JourneyError(f"Devices did not converge ({label}).")

    def run(self, offline: bool = True) -> None:  # noqa: ARG002 - fixed plan
        a1 = self.wish("owner", "owner-setup")
        b1 = self.wish("invitee", "invitee-join", {"inviteCode": a1["out"]["inviteCode"], "householdId": a1["out"]["householdId"]})
        self.wish("owner", "owner-approve", {"inviteeName": b1["out"]["displayName"]})
        b2 = self.wish(
            "invitee",
            "invitee-complete",
            {
                "householdId": a1["out"]["householdId"],
                "ownerOpIds": a1["out"]["opIds"],
                "ownerLedgerSha256": a1["out"]["ledgerSha256"],
                "ownerProjectionSha256": a1["out"]["projectionSha256"],
            },
        )
        if b2["out"]["ledgerSha256"] != a1["out"]["ledgerSha256"]:
            raise td.JourneyError("Full-history digest mismatch after join.")

        a5 = self.wish("owner", "wish-owner-online")
        b6 = self.wish("invitee", "wish-invitee-online", {"peerOpIds": a5["out"]["opIds"]})
        a7 = self.wish("owner", "wish-owner-receive", {"peerOpIds": b6["out"]["opIds"]})
        b8 = self.wish(
            "invitee",
            "wish-invitee-receive",
            {
                "peerOpIds": a7["out"]["opIds"],
                "peerLedgerSha256": a7["out"]["ledgerSha256"],
                "peerWishProjectionSha256": a7["out"]["wishProjectionSha256"],
            },
        )
        self.compare("online", a7, b8)

        self.network(False, "before-offline-edits")
        a9 = self.wish("owner", "wish-owner-offline")
        self.stop_app("owner", f"{self.step:02d}")
        b10 = self.wish("invitee", "wish-invitee-offline")
        self.stop_app("invitee", f"{self.step:02d}")
        for role, result in (("owner", a9), ("invitee", b10)):
            self.wish(
                role,
                f"wish-{role}-offline-restart",
                {
                    "expectOpIds": result["out"]["newOpIds"],
                    "expectLedgerSha256": result["out"]["ledgerSha256"],
                    "expectWishProjectionSha256": result["out"]["wishProjectionSha256"],
                    "expectActive": result["out"]["activeIds"],
                },
            )
            self.stop_app(role, f"{self.step:02d}")
        self.network(True, "after-offline-restarts")

        everything = sorted(set(b8["out"]["opIds"]) | set(a9["out"]["opIds"]) | set(b10["out"]["opIds"]))
        self.summary["expectedOpCount"] = len(everything)
        self.wish("owner", "wish-owner-sync-1", {"ownNewOpIds": a9["out"]["newOpIds"]})
        b14 = self.wish("invitee", "wish-invitee-sync-1", {"ownNewOpIds": b10["out"]["newOpIds"], "allOpIds": everything})
        a15 = self.wish(
            "owner",
            "wish-owner-sync-2",
            {
                "allOpIds": everything,
                "peerLedgerSha256": b14["out"]["ledgerSha256"],
                "peerWishProjectionSha256": b14["out"]["wishProjectionSha256"],
            },
        )
        self.compare("after-reconnect", a15, b14)
        self.stop_app("owner", f"{self.step:02d}")
        self.stop_app("invitee", f"{self.step:02d}")

        a16 = self.wish(
            "owner",
            "wish-owner-final",
            {
                "allOpIds": everything,
                "expectLedgerSha256": a15["out"]["ledgerSha256"],
                "expectWishProjectionSha256": a15["out"]["wishProjectionSha256"],
            },
        )
        b17 = self.wish(
            "invitee",
            "wish-invitee-final",
            {
                "allOpIds": everything,
                "expectLedgerSha256": b14["out"]["ledgerSha256"],
                "expectWishProjectionSha256": b14["out"]["wishProjectionSha256"],
                "peerLedgerSha256": a16["out"]["ledgerSha256"],
                "peerWishProjectionSha256": a16["out"]["wishProjectionSha256"],
            },
        )
        self.compare("after-cold-restart", a16, b17)
        if len(everything) != a16["out"]["opCount"] or len(everything) != b17["out"]["opCount"]:
            raise td.JourneyError("Op inventory differs from the union of both devices' ops.")
        self.summary["contestedTitleWinner"] = a16["out"].get("contestedTitleWinner")


def new_run_id() -> str:
    return f"wd{dt.datetime.now().strftime('%m%d%H%M')}-{secrets.token_hex(2)}"


def command_run(args: argparse.Namespace) -> int:
    devices = td.load_devices()
    waited = brj.wait_for_quiet_devices(args.no_wait)
    status = td.backend_alive()
    if status != 401:
        raise td.JourneyError(f"Isolated backend {td.ENDPOINT} not ready (GET /me -> {status}).")
    run_id = new_run_id()
    run_dir = td.EVIDENCE_ROOT / f"flutter-wish-two-device-{run_id}"
    if run_dir.exists():
        raise td.JourneyError(f"Run id {run_id} already used.")
    run_dir.mkdir(parents=True)
    rec = td.Recorder(run_dir)
    roles = {"owner": devices["owner"], "invitee": devices["invitee"]}
    journey = WishJourney(run_id, run_dir, roles, rec)
    git = lambda *a: subprocess.run(["git", *a], cwd=td.ROOT, capture_output=True, text=True).stdout.strip()  # noqa: E731
    journey.summary.update(
        {
            "startedAt": dt.datetime.now(dt.timezone.utc).isoformat(),
            "git": git("rev-parse", "HEAD"),
            "gitDirty": bool(git("status", "--porcelain")),
            "suiteWait": waited,
            "rnReference": "e112797",
            "limits": [
                "Android emulators, not physical devices.",
                "Offline = airplane mode + wifi/data disabled + adb reverse to the backend removed.",
                "A second sync round inside a phase is triggered by a simulated app-lifecycle resume platform message; cold restarts are real process restarts.",
                "Delete-versus-concurrent-edit is not exercised on devices: Flutter follows SPRING_TRD TR-OP-1 (a later upsert outlives the tombstone), RN e112797 packages/local-first/src/projection/projection.ts:28-32 makes the tombstone absorbing.",
                "Drag reorder, photos, replies and archive have no Flutter UI; ordering uses the move up/down buttons.",
            ],
        }
    )
    journey.save_summary()
    print(f"run {run_id}\nevidence {run_dir}")
    exit_code = 1
    try:
        for role in ("owner", "invitee"):
            info = td.boot(rec, devices[role], devices, run_dir)
            journey.serial[role] = info["serial"]
            journey.summary["devices"][role] = info
            power = rec.run(td.adb(info["serial"], "shell", "dumpsys", "power"), label=f"{role}-power", check=False).stdout
            info["power"] = sorted(set(re.findall(r"(?:mStayOn|mIsPowered|mPlugType|mWakefulness|mScreenOffTimeoutSetting)=\S+", power)))
        journey.save_summary()
        for role in ("owner", "invitee"):
            td.set_online(rec, journey.serial[role], True)
            installed = rec.run(td.adb(journey.serial[role], "shell", "pm", "path", td.PACKAGE), label=f"{role}-app-installed", check=False)
            if installed.returncode == 0 and "package:" in installed.stdout:
                rec.run(td.adb(journey.serial[role], "shell", "pm", "clear", td.PACKAGE), label=f"{role}-app-clear")
                journey.summary["devices"][role]["appDataCleared"] = True
        journey.run()
        journey.summary["verdict"] = "PASS"
        exit_code = 0
    except (td.JourneyError, subprocess.SubprocessError, OSError, KeyError, ValueError) as error:
        journey.summary["verdict"] = "FAIL"
        journey.summary["failure"] = str(error)
        print(f"FAIL: {error}", file=sys.stderr)
    finally:
        for serial in journey.serial.values():
            try:
                td.set_online(rec, serial, True)
            except td.JourneyError:
                pass
        if not args.keep_running:
            journey.summary["avdSizeMbAfterShutdown"] = td.shutdown([devices["owner"], devices["invitee"]])
        journey.summary["finishedAt"] = dt.datetime.now(dt.timezone.utc).isoformat()
        journey.save_summary()
        print(f"verdict {journey.summary['verdict']} -> {run_dir / 'summary.json'}")
    return exit_code


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run")
    run.add_argument("--keep-running", action="store_true", help="Leave the emulators booted afterwards.")
    run.add_argument("--no-wait", action="store_true", help="Refuse instead of waiting when another suite runs.")
    sub.add_parser("shutdown")
    args = parser.parse_args()
    try:
        if args.command == "run":
            return command_run(args)
        devices = td.load_devices()
        print(json.dumps(td.shutdown([devices["owner"], devices["invitee"]])))
        return 0
    except td.JourneyError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
