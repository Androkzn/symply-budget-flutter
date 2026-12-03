#!/usr/bin/env python3
"""Read numeric Codex usage for one session tree without exporting transcripts."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path


FIELDS = (
    "input_tokens", "cached_input_tokens", "cache_write_input_tokens",
    "output_tokens", "reasoning_output_tokens", "total_tokens",
)


def metadata(path):
    try:
        with path.open() as stream:
            item = json.loads(stream.readline())
        return item.get("payload", {}) if item.get("type") == "session_meta" else {}
    except (OSError, ValueError):
        return {}


def parent_id(meta):
    source = meta.get("source")
    if not isinstance(source, dict):
        return None
    return source.get("subagent", {}).get("thread_spawn", {}).get("parent_thread_id")


def usage(path, session_id, as_of=None):
    latest = None
    completed_segments = dict.fromkeys(FIELDS, 0)
    models = set()
    efforts = set()
    timestamp = None
    first_timestamp = None
    reasoning_in_output = None
    resets = 0
    responses = 0
    with path.open() as stream:
        for line in stream:
            try:
                event = json.loads(line)
            except ValueError:
                # A writer may be appending the last line during a snapshot.
                continue
            stamp = event.get("timestamp")
            if as_of and stamp and datetime.fromisoformat(stamp.replace("Z", "+00:00")) > as_of:
                continue
            payload = event.get("payload", {})
            if event.get("type") == "turn_context" and payload.get("model"):
                models.add(payload["model"])
                effort = payload.get("effort") or payload.get("reasoning_effort")
                if effort:
                    efforts.add(effort)
            if event.get("type") != "event_msg" or payload.get("type") != "token_count":
                continue
            info = payload.get("info") or {}
            raw = info.get("total_token_usage")
            if not isinstance(raw, dict):
                continue
            current = {key: raw.get(key, 0) for key in FIELDS}
            if any(type(value) is not int or value < 0 for value in current.values()):
                raise ValueError("Invalid numeric token counter")
            if latest and current["total_tokens"] < latest["total_tokens"]:
                completed_segments = {key: completed_segments[key] + latest[key] for key in FIELDS}
                resets += 1
            if latest is None or current["total_tokens"] != latest["total_tokens"]:
                responses += 1
            latest = current
            timestamp = event.get("timestamp")
            if first_timestamp is None:
                first_timestamp = timestamp
            reasoning_in_output = info.get("last_usage_includes_reasoning")
    if latest is None:
        return {"session_id": session_id, "usage_available": False}
    totals = {key: completed_segments[key] + latest[key] for key in FIELDS}
    return {
        "session_id": session_id,
        "usage_available": True,
        "last_usage_at": timestamp,
        "first_usage_at": first_timestamp,
        "models": sorted(models),
        "reasoning_efforts": sorted(efforts),
        "counter_resets": resets,
        "reported_response_count": responses,
        "last_usage_includes_reasoning": reasoning_in_output,
        **totals,
        "uncached_input_tokens": totals["input_tokens"] - totals["cached_input_tokens"],
    }


def snapshot(session_root, thread_id, label, activities=None, activity=None, as_of=None):
    sessions = {}
    for path in session_root.rglob("*.jsonl"):
        meta = metadata(path)
        if as_of and meta.get("timestamp") and datetime.fromisoformat(meta["timestamp"].replace("Z", "+00:00")) > as_of:
            continue
        if meta.get("id"):
            sessions[meta["id"]] = (path, meta)
    if thread_id not in sessions:
        raise ValueError("Root session was not found")
    selected = {thread_id}
    while True:
        descendants = {
            session_id for session_id, (_, meta) in sessions.items()
            if parent_id(meta) in selected
        }
        expanded = selected | descendants
        if expanded == selected:
            break
        selected = expanded
    def attribution(session_id):
        seen = set()
        while session_id and session_id not in seen:
            seen.add(session_id)
            if session_id in (activities or {}):
                return activities[session_id]
            session_id = parent_id(sessions.get(session_id, (None, {}))[1])
        return "unknown"

    tree_count = len(selected)
    if activity:
        selected = {key for key in selected if attribution(key) == activity}
    rows = [usage(sessions[key][0], key, as_of) for key in sorted(selected)]
    for row in rows:
        row["activity"] = attribution(row["session_id"])
    measured = [row for row in rows if row["usage_available"]]
    totals = {key: sum(row[key] for row in measured) for key in FIELDS}
    return {
        "schema_version": 1,
        "recorded_at": (as_of or datetime.now(timezone.utc)).isoformat(),
        "collected_at": datetime.now(timezone.utc).isoformat(),
        "root_thread_id": thread_id,
        "scope": f"explicitly tagged {activity} activity" if activity else "whole session tree, including Flutter, skill work, and evaluation",
        "activity": activity or "all",
        "tree_session_count": tree_count,
        "label": label,
        "session_count": len(rows),
        "measured_session_count": len(measured),
        "totals": {**totals, "uncached_input_tokens": totals["input_tokens"] - totals["cached_input_tokens"]},
        "sessions": rows,
        "notes": [
            "Cumulative snapshots must be compared by per-session deltas, never summed.",
            "Cached input is included in input_tokens. Reasoning is reported separately and must not be added again when already included in output_tokens.",
            "The active inference may not yet appear. This snapshot covers reported usage only.",
            "Shared session history prevents exact retrospective separation of application and skill work.",
            "No account billing or monetary cost is inferred from these counters.",
        ],
    }


def interval(current, baseline):
    previous = {row["session_id"]: row for row in baseline["sessions"]}
    deltas = []
    unavailable = []
    for row in current["sessions"]:
        earlier = previous.pop(row["session_id"], None)
        if not row["usage_available"] or (earlier and not earlier["usage_available"]):
            unavailable.append(row["session_id"])
            continue
        if earlier is None:
            first = row.get("first_usage_at")
            if not first or datetime.fromisoformat(first.replace("Z", "+00:00")) < datetime.fromisoformat(baseline["recorded_at"]):
                # A newly classified old session is not new work in this interval.
                unavailable.append(row["session_id"])
                continue
        difference = {key: row[key] - (earlier[key] if earlier else 0) for key in FIELDS}
        if any(value < 0 for value in difference.values()):
            unavailable.append(row["session_id"])
            continue
        deltas.append(difference)
    unavailable.extend(previous)
    totals = {key: sum(row[key] for row in deltas) for key in FIELDS}
    return {
        "baseline_recorded_at": baseline["recorded_at"],
        "through_recorded_at": current["recorded_at"],
        "measured_sessions": len(deltas),
        "unavailable_sessions": sorted(unavailable),
        "totals": {**totals, "uncached_input_tokens": totals["input_tokens"] - totals["cached_input_tokens"]},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sessions", type=Path, default=Path.home() / ".codex/sessions")
    parser.add_argument("--thread", default=os.environ.get("CODEX_THREAD_ID"))
    parser.add_argument("--label", default="manual-checkpoint")
    parser.add_argument("--journal", type=Path)
    parser.add_argument("--baseline", type=Path, help="A saved snapshot JSON for per-session interval deltas")
    parser.add_argument("--activity-map", type=Path, help="Private JSON mapping session IDs to activity labels")
    parser.add_argument("--activity", help="Include only this explicitly attributed activity")
    parser.add_argument("--as-of", help="Include counters reported through this timezone-qualified ISO timestamp")
    args = parser.parse_args()
    if not args.thread:
        parser.error("Pass --thread or provide CODEX_THREAD_ID")
    activities = json.loads(args.activity_map.read_text())["sessions"] if args.activity_map else {}
    if args.activity and not activities:
        parser.error("--activity requires --activity-map with explicit attribution")
    as_of = datetime.fromisoformat(args.as_of.replace("Z", "+00:00")) if args.as_of else None
    if as_of and as_of.tzinfo is None:
        parser.error("--as-of must include a timezone")
    result = snapshot(args.sessions, args.thread, args.label, activities, args.activity, as_of)
    if args.baseline:
        baseline = json.loads(args.baseline.read_text())
        if baseline["root_thread_id"] != result["root_thread_id"]:
            parser.error("The baseline must cover the same session tree")
        if baseline.get("activity", "all") != result["activity"]:
            parser.error("The baseline must cover the same activity")
        result["interval"] = interval(result, baseline)
    if args.journal:
        args.journal.parent.mkdir(parents=True, exist_ok=True)
        with args.journal.open("a") as output:
            output.write(json.dumps(result, separators=(",", ":")) + "\n")
    print(json.dumps({key: value for key, value in result.items() if key != "sessions"}, indent=2))


if __name__ == "__main__":
    main()
