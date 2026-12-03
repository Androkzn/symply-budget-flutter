import json
from datetime import datetime, timezone
from pathlib import Path
import tempfile
import unittest

from token_usage import interval, snapshot


class TokenUsageTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.root = Path(self.folder.name)

    def session(self, name, counters, parent=None):
        source = {"subagent": {"thread_spawn": {"parent_thread_id": parent}}} if parent else "test"
        rows = [{"type": "session_meta", "payload": {"id": name, "source": source}}]
        for total in counters:
            rows.append({"type": "event_msg", "timestamp": datetime.now(timezone.utc).isoformat(), "payload": {"type": "token_count", "info": {
                "total_token_usage": {
                    "input_tokens": total - 10, "cached_input_tokens": total - 20,
                    "output_tokens": 10, "reasoning_output_tokens": 5, "total_tokens": total,
                }, "last_usage_includes_reasoning": True,
            }}})
        path = self.root / (name + ".jsonl")
        path.write_text("\n".join(json.dumps(row) for row in rows) + "\n")
        return path

    def test_latest_cumulative_counter_and_descendants_only(self):
        self.session("root", [100, 200])
        self.session("child", [50], "root")
        self.session("grandchild", [30], "child")
        self.session("unrelated", [10000])
        result = snapshot(self.root, "root", "test")
        self.assertEqual(result["session_count"], 3)
        self.assertEqual(result["totals"]["total_tokens"], 280)
        self.assertEqual(result["totals"]["uncached_input_tokens"], 30)
        self.assertEqual(result["totals"]["output_tokens"], 30)

    def test_counter_reset_preserves_finished_segment(self):
        self.session("root", [100, 200, 50, 80])
        result = snapshot(self.root, "root", "test")
        self.assertEqual(result["totals"]["total_tokens"], 280)
        self.assertEqual(result["sessions"][0]["counter_resets"], 1)

    def test_incomplete_tail_and_missing_child_usage_remain_visible(self):
        path = self.session("root", [100])
        with path.open("a") as stream:
            stream.write('{"type":')
        self.session("child", [], "root")
        result = snapshot(self.root, "root", "test")
        self.assertEqual(result["session_count"], 2)
        self.assertEqual(result["measured_session_count"], 1)
        self.assertEqual(result["totals"]["total_tokens"], 100)

    def test_interval_counts_new_children_and_only_incremental_usage(self):
        self.session("root", [100])
        baseline = snapshot(self.root, "root", "baseline")
        self.session("root", [100, 200])
        self.session("child", [50], "root")
        current = snapshot(self.root, "root", "next")
        delta = interval(current, baseline)
        self.assertEqual(delta["totals"]["total_tokens"], 150)
        self.assertEqual(delta["unavailable_sessions"], [])

    def test_interval_surfaces_a_missing_session(self):
        self.session("root", [100])
        self.session("child", [50], "root")
        baseline = snapshot(self.root, "root", "baseline")
        (self.root / 'child.jsonl').unlink()
        current = snapshot(self.root, "root", "next")
        self.assertEqual(interval(current, baseline)["unavailable_sessions"], ["child"])

    def test_flutter_activity_excludes_skill_and_mixed_parent(self):
        self.session("root", [1000])
        self.session("flutter", [100], "root")
        self.session("worker", [50], "flutter")
        self.session("skill", [200], "root")
        labels = {"root": "mixed", "flutter": "flutter", "skill": "skill"}
        result = snapshot(self.root, "root", "test", labels, "flutter")
        self.assertEqual(result["tree_session_count"], 4)
        self.assertEqual(result["session_count"], 2)
        self.assertEqual(result["totals"]["total_tokens"], 150)
        self.assertTrue(all(row["activity"] == "flutter" for row in result["sessions"]))

    def test_late_attribution_does_not_charge_old_usage_to_new_interval(self):
        self.session("root", [1000])
        self.session("existing-worker", [100], "root")
        baseline = snapshot(self.root, "root", "baseline", {"root": "mixed"}, "flutter")
        current = snapshot(self.root, "root", "next", {"root": "mixed", "existing-worker": "flutter"}, "flutter")
        delta = interval(current, baseline)
        self.assertEqual(delta["totals"]["total_tokens"], 0)
        self.assertEqual(delta["unavailable_sessions"], ["existing-worker"])

    def test_historical_cutoff_excludes_later_unrelated_usage(self):
        self.session("root", [100])
        cutoff = datetime.now(timezone.utc)
        p = self.root / "root.jsonl"
        with p.open("a") as stream:
            stream.write(json.dumps({"type": "event_msg", "timestamp": "2099-01-01T00:00:00Z", "payload": {"type": "token_count", "info": {"total_token_usage": {"input_tokens": 990, "output_tokens": 10, "total_tokens": 1000}}}}) + "\n")
        result = snapshot(self.root, "root", "historical", as_of=cutoff)
        self.assertEqual(result["totals"]["total_tokens"], 100)
        self.assertEqual(result["recorded_at"], cutoff.isoformat())


if __name__ == "__main__":
    unittest.main()
