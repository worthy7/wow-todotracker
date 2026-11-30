---
name: planner-search-research
description: Use when profiling, benchmarking, or changing all-task planner search performance or its benchmark harness.
---

# Planner search research

Use this workflow to improve all-task planner throughput while preserving
route correctness and best-within-budget quality.

## Read first

- [Project instructions](../../../AGENTS.md)
- [Ongoing research log](../../../tests/PLANNER_SEARCH_RESEARCH.md)
- [Test and benchmark guide](../../../tests/README.md)

## Preserve comparable measurements

- The primary workload is the fixed `lvl1human` all-task fixture with its
  one-level planning window and a 200,000-expansion budget. Do not compare it
  as if it were the separate 112-task, 22-level diagnostic prefix or a
  wider-level planner run.
- The fixed benchmark measures one all-task search over the complete loaded
  pool. The former near-term-focus option has been removed.
- Keep task sources, cost model, search algorithm/order, greedy seed,
  frame-reuse setting, and expansion budget identical between timing samples.
- For a code change, record both the baseline and changed revision. Prefer
  repeated, alternating runs on the same machine; do not infer causality from
  one sample.
- The `frames 1` configuration is the ordinary DFS-frame baseline with frame
  reuse disabled. The `frames 4` mode uses A-B-B-A ordering to compare ordinary
  and pooled frames; do not mistake that comparison for a code-revision A/B.
- The opt-in `actions` mode streams counts from `onActionCandidate`, grouped by
  stable route key and action kind. These are eligible candidate considerations
  after cost estimation, not successful branch entries or per-action CPU time.
  Treat its elapsed time as instrumented diagnostic data, not a comparable
  timing sample.
- The `branches` mode counts action states that actually enter expansion and
  groups them by action, predecessor, and point `zone` value. These values are
  source map IDs, not travel-network nodes or proof of adjacency. Its elapsed
  time is also diagnostic.
- The `region` mode is an approximate benchmark-only gate: it suppresses
  cross-region candidates while eligible local tasks remain. It can change
  route order and task coverage, so it must never be treated as an exact
  search or enabled in production based on branch-count reduction alone.

## Run and record

Run the harness from the repository root. This appends its JSON result to the
default history file:

```powershell
lua tests\benchmark_search_heuristics.lua frames 1 "" 200000
```

For an aggregate action-candidate trace at the same budget, run:

```powershell
lua tests\benchmark_search_heuristics.lua actions 1 "" 200000
```

For expanded-action traces or the experimental region gate, run:

```powershell
lua tests\benchmark_search_heuristics.lua branches 1 "" 200000
lua tests\benchmark_search_heuristics.lua region 1 "" 200000
```

For a long all-task run that durably publishes improving route templates, use:

```powershell
lua tests\benchmark_search_heuristics.lua long 1 "tests\best_route_long_history.jsonl" 1000000
```

This appends each incumbent to `tests\best_route_incumbents.jsonl` and updates
`game\BestRouteData.lua` only when the route beats the previously saved cost.
The addon treats that route as a candidate, reconciles it to current tasks, and
validates it against current character state. These files preserve incumbents,
not the DFS frontier; restarting the command starts a new search and must not
be described as resuming the interrupted search. The fresh benchmark search
does not import the saved route as a planner bound; the prior template remains
available to the addon until a cheaper route is found.

For every experiment, record in
[the research log](../../../tests/PLANNER_SEARCH_RESEARCH.md):

- Local date/time and timezone, base revision, and whether the worktree was
  dirty.
- Exact benchmark command, fixture/window, cost model, search options, and
  expansion budget.
- Search and build elapsed time, expanded states, best route cost and stop
  count, expansion/time of the best route, improvements, and exact/budget-hit
  status.
- The matched baseline and the size of the sample set. Keep raw JSONL
  append-only; do not replace older runs. The JSONL run index restarts for
  each invocation, so include timestamps in the narrative log.

## Interpret results carefully

- Route quality and runtime are separate: report whether the best route changed
  as well as elapsed time.
- A budget-limited `bestFound` result is not proof of optimality, even when
  longer runs find the same route.
- Diagnostic prefix profiles identify hotspots but are not comparable to
  complete fixed-budget runs.
- The 2026-11-27 grouping-removal result is preliminary: prior code ran with
  grouping disabled, and the measured worktree was not pinned to a clean
  revision. Use the log's caveats when drawing conclusions.
