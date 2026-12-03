# Flutter delivery economics

Measure the work of the Flutter delivery coordinator and its explicitly assigned workers. Skill maintenance and skill evaluations run in separate contexts. Shared conversation overhead and unclassified historical work retain their own attribution.

The prospective baseline is the private `economics/flutter-baseline-1.3.0.json` snapshot, recorded on 2026-12-03 alongside the skill revision and its instruction hashes. Its cumulative values establish the starting point for subsequent per-session differences. They cover the explicitly tagged worker sessions. Earlier mixed conversation totals have broader coverage.

## Gate measurements

Keep the following information with each verified delivery interval.

- Requirement and gate IDs, implementation fingerprint, execution layer, result and evidence.
- Cumulative usage per session and the difference from the baseline or preceding gate.
- Input, cached input, uncached input, output, reasoning inclusion and missing counters.
- Model and reasoning effort reported by the host.
- Elapsed time, failed attempts, rework and required user interventions. Record external setup or waiting separately.

Required acceptance checks remain fixed. Include failed attempts in the measured cost and elapsed time. Compare equivalent tasks where possible and qualify differences in feature complexity. A lower token count accompanied by a failed gate does not establish an improvement. A single checkpoint establishes the measurement boundary. Repeated comparable results are needed to assess efficiency changes.

Assignments already running at the baseline have partial measurement coverage. Their next checkpoint measures the remaining interval. Whole-feature comparisons require recorded start and end checkpoints for the entire assignment.

## Codex collection

`scripts/token_usage.py` reads numeric usage and execution metadata from local Codex session logs. It exports counters and attribution metadata. Configure the private activity map with the delivery root and explicitly assigned sessions. Descendants inherit their nearest declared activity. The collector defaults unclassified sessions to `unknown`.

```sh
python3 scripts/token_usage.py \
  --thread '<delivery-root-thread>' \
  --activity-map '<private-journal>/activity-map.json' \
  --activity flutter \
  --baseline '<private-journal>/economics/flutter-baseline-1.3.0.json' \
  --journal '<private-journal>/flutter-token-usage.jsonl' \
  --label '<gate-id>'
```

Retain detailed counters in the private journal. Published evidence may use sanitized summaries. Other hosts can supply equivalent task-attributed telemetry through their own adapter.

Cached input is included in input totals. Reasoning may already be included in output. Cumulative snapshots overlap and must be compared by per-session differences. Missing usage and newly classified historical sessions are surfaced as accounting gaps. An active inference can appear after a snapshot. Monetary costs require applicable account billing data.
