# Planner search performance research

## Research goal

Improve all-task route-search throughput without weakening route correctness or
the quality of the best route found within a fixed search budget. Treat search
runtime and route quality as separate measurements.

The primary representative workload is the fixed `lvl1human` all-task
benchmark with a one-level planning window. Keep its task sources, cost model,
search order, algorithm, frame-reuse setting, and expansion budget fixed when
comparing timings. The standard budget was raised from 50,000 to 200,000
expansions on 2026-11-27; the 50k measurements below remain historical
comparisons.

## Experiment: remove dynamic in-search grouping

**Change date:** 2026-11-27 (JST). The edited planner files have last-write
times around 11:52-11:55 JST; an exact source-edit time or commit was not
recorded.

The planner no longer creates runtime area-sweep or objective-grouping search
branches (`replace` and `objectives`). Each task stop is searched as an
individual action. Pre-search source-point clustering remains; it reduces
redundant location candidates without combining planner actions.

### Diagnostic evidence

Before removing the dynamic grouping paths, a diagnostic prefix of the
112-task `lvl1human` search with a 22-level window measured:

| Search mode | 150-expansion prefix | Candidate-order time | Cost estimates | Candidate-point checks |
| --- | ---: | ---: | ---: | ---: |
| Ungrouped (`off`) | 0.816 s | 0.699 s | 762 | about 91,788 |
| Objective grouping | 12.320 s | 12.175 s | 52,966 | about 6.7 million |

Literal sorting itself was negligible in both runs. This is evidence that
dynamic objective grouping was expensive, not a full-route-quality comparison.
Do not compare these prefix timings directly with the fixed-budget results
below; the workloads and measurement lengths differ.

### Fixed-budget results

Benchmark command for the persisted repeat:

```powershell
lua tests\benchmark_search_heuristics.lua frames 1 "" 50000
```

Both post-removal samples used the `lvl1human` all-task fixture, one-level
planning window, `taskAndTravel` cost model, depth-first search, nearest-first
ordering, no greedy seed, no DFS frame reuse, and a 50,000-expansion budget.
The first sample was run at 12:30 JST and its temporary raw output was not
retained. The repeat started at 12:42:33 JST and was appended by the harness to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).
The JSONL `run` index restarts for each harness invocation; use these timestamps
to identify separate batches.

| Code state | Search time | Build time | Best cost | Stops | Best found |
| --- | ---: | ---: | ---: | ---: | --- |
| Earlier code, grouping set to `off`, two no-frame-reuse runs | 28.504 / 26.772 s (mean 27.638 s) | mean 27.842 s | 7,911.524 s | 30 | expansion 3,399 |
| After removal, first sample | 22.838 s | 23.036 s | 7,911.524 s | 30 | expansion 3,399, at 1.366 s |
| After removal, persisted repeat | 22.892 s | 23.064 s | 7,911.524 s | 30 | expansion 3,399, at 1.364 s |

The two post-removal search times average **22.865 s**, about **17.3% below**
the earlier no-frame-reuse mean. The route keys and estimated cost match the
earlier 50k results and the saved 250k result. Each current run still reached
the 50k limit (`bestFound`, `exact=false`), so the route is an incumbent, not a
proof of optimality.

Interpret this speed difference as preliminary, not causal proof: the earlier
50k baseline had grouping disabled but retained the old code paths, the first
post-removal sample was temporary, and the worktree was dirty rather than
pinned to a clean commit. Repeat matched runs before attributing the entire
change to code removal. Preserve the same route-quality checks when pursuing
further speedups.

The persisted repeat used base `HEAD`
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the dirty worktree means that hash
alone does not identify the tested planner source.

### 200k follow-up

The standard budget was increased to 200,000 expansions. This repeat started at
12:47:10 and completed at 12:48:56 JST; the harness appended its JSON result to
the same history file.

| Budget | Search time | Build time | Best cost | Stops | Best found | Result |
| ---: | ---: | ---: | ---: | ---: | --- | --- |
| 200,000 | 100.345 s | 100.519 s | 7,911.524 s | 30 | expansion 3,399, at 1.342 s | `bestFound`, not exact |

The route keys and cost are unchanged from the 50k runs and the prior 250k
result. The search made 16 improvements, the same count as the 50k result, and
did not improve the incumbent during the additional 150,000 expansions. This
is a single 200k timing sample, not proof of optimality or a stable speed
comparison. Use 200k for subsequent fixed-budget experiments unless the log is
updated again.

## Diagnostic: action-candidate frequency

**Run:** 2026-11-27, completed around 13:09 JST. Base `HEAD` was
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty. The
diagnostic added aggregate callback counting only; it did not change search
ordering or planner behavior.

Command:

```powershell
lua tests\benchmark_search_heuristics.lua actions 1 "" 200000
```

This used the same `lvl1human` all-task fixture, one-level horizon,
`taskAndTravel` cost model, depth-first/nearest-first search, no greedy seed,
no DFS frame reuse, and 200,000-expansion limit. The record was appended to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).

The run completed 200,000 expansions in 209.596 seconds (209.8 seconds
including build). It found the same 30-stop, 7,911.524-second incumbent at
expansion 3,399, made 16 incumbent updates, and remained `bestFound` rather
than exact.

`onActionCandidate` reported **646,200 eligible candidate considerations**
across 41 distinct route keys. This callback fires after candidate cost
estimation; the count is not successful branch entries, and it does not measure
CPU time per action. The first solution was at expansion 37. Only 36 candidate
events preceded it; 646,164 followed it. The last incumbent update was at
expansion 3,399, after which the search considered another 637,642 candidates
(98.7% of the total) without improving the route.

| Action | Kind | Total considerations | Since last incumbent |
| --- | --- | ---: | ---: |
| The Anchors of Zephras — accept | `availableQuest` | 56,533 | 55,685 |
| Dwarven Outfitters — accept | `availableQuest` | 56,348 | 56,347 |
| The Anchors of Zephras — objective | `objective` | 55,354 | 54,484 |
| The Woodland Protector — accept | `availableQuest` | 47,163 | 45,971 |
| The Balance of Nature — accept | `availableQuest` | 36,761 | 35,607 |

By kind, the callback counted 286,247 quest acceptances (44.3%), 182,211
turn-ins (28.2%), and 177,742 objectives (27.5%). This shows where candidate
enumeration repeatedly revisits the search space, especially after the best
route is already known; it does not establish that any one quest action is
individually expensive.

The existing profile line reported 39.9 seconds in stop application across
819,515 calls, 39.9 seconds in eligibility checks across 1,693,044 calls,
11.4 seconds in cost estimation across 646,325 calls, 3.0 seconds in discovery
across 79,153 calls, and 0.7 seconds in state-aware travel across 646,392
calls. Its `other=155.2s` value is a residual after subtracting only apply,
discovery, evaluation, and cost time; it already includes the separately
printed eligibility and travel times. The profiler therefore still leaves a
large amount of time unattributed to named operations.

Treat the 209.6-second elapsed time as instrumented diagnostic data, not a
timing comparison: the prior uninstrumented 200k sample took 100.345 seconds.
The callback payload also builds a route-prefix snapshot for every candidate
in [`GoalPlanner.lua`](../core/GoalPlanner.lua), even though this counter
ignores it, so callback overhead may be substantial. A future CPU-by-action
profile would need lighter instrumentation around candidate processing; these
counts alone are not a per-action time profile.

## Diagnostic: expanded action branches and source regions

**Run:** 2026-11-27, completed around 14:47 JST. Base `HEAD` was
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty (47
modified or untracked paths). The diagnostic counts action states that entered
`explore`, rather than candidates considered or children merely generated.
Its callback records the action route key, predecessor route key, depth,
expansion number, and the previous/current point `zone` values. Those `zone`
values are source map IDs carried by points; this is not a travel-network
adjacency model.

Command:

```powershell
lua tests\benchmark_search_heuristics.lua branches 1 "" 200000
```

The fixture, one-level horizon, cost model, depth-first/nearest ordering,
no-greedy-seed setting, and 200,000-expansion budget match the fixed benchmark.
The run entered **199,999 action branches** (the root has no preceding action)
across 40 route keys. It took 140.305 seconds of search / 140.641 seconds
including build, found the 30-stop, 7,911.524-second incumbent at expansion
3,399, made 16 improvements, and ended `bestFound` (`exact=false`). Callback
and search-tree instrumentation make this diagnostic timing incomparable to
the ordinary 100.345-second benchmark.

Dwarven Outfitters illustrates the cross-region entry pattern:

| Action | Expanded entries | Previous point map IDs | Action point map IDs |
| --- | ---: | --- | --- |
| Accept (`quest-accept:179`) | 2,695 | 1429: 1,327; 2521: 1,138; 1438: 230 | 1426: 2,695 |
| Objective (`quest-objective:179:goal:1:1`) | 1,840 | 1426: 862; 1429: 443; 1438: 320; 2521: 215 | 1426: 862; 1429: 978 |
| Turn-in (`quest-turnin:179`) | 2,895 | 1429: 1,339; 1438: 818; 1426: 738 | 1426: 2,895 |

This confirms many search entries reach these actions after other map
contexts; it does not show that the character visits the quest repeatedly.

## Prototype: stay within the current point region

**Run:** 2026-11-27, completed around 14:52 JST, on the same dirty worktree and
base revision. This benchmark-only prototype uses the point `zone` value as a
coarse region: while any eligible unfinished task has a point in the current
region, candidates in other regions are suppressed. Once no eligible local
task remains, the search can select any region. Tasks with unknown location
context are not suppressed. This rule does not add explicit travel actions or
use a region-adjacency graph.

Command:

```powershell
lua tests\benchmark_search_heuristics.lua region 1 "" 200000
```

The same expansion callback was enabled. The run suppressed 288,321 eligible
candidate checks across the search, entered the 200,000-state budget, and
ended `bestFound` (`exact=false`; the gate deliberately makes no optimality
claim). Search took 110.731 seconds / build took 110.972 seconds. Its best
route had 34 stops, cost 8,160.731 seconds, was found at expansion 187,231,
and improved 18 times. It retained every stop in the ordinary run's 30-stop
incumbent and added the four stages for quest 170.

For Dwarven Outfitters, expanded entries fell from 2,695 to 765 for acceptance
(71.6% fewer), from 1,840 to 379 for the objective (79.4% fewer), and from
2,895 to 379 for turn-in (86.9% fewer). The route cost is higher, but the
gated route also covers four additional stops, so these route costs are not a
like-for-like quality comparison. The lower diagnostic elapsed time is also
not a clean performance result; instrumentation and route order differ from
the ordinary benchmark.

Treat this as evidence that local-region gating can reduce repeated
cross-region action entries, not as evidence to enable the gate in production.
Before building explicit travel transitions, validate the meaning and
granularity of the source map IDs and define the region graph from trustworthy
travel data. The prototype currently forces local completion and may defer
useful cross-region actions.

## Persisted best-route template smoke run

**Run:** 2026-11-27, completed around 15:11 JST. Base `HEAD` was
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty. This
5,000-expansion smoke run verified that improving incumbents are flushed to
the route-history JSONL and that the versioned addon Lua/JSON artifacts are
written and loadable. The benchmark result was saved to
`tests\best_route_writer_smoke.jsonl`; it is a writer smoke test, not a clean
performance sample.

Command:

```powershell
lua tests\benchmark_search_heuristics.lua long 1 "tests\best_route_writer_smoke.jsonl" 5000
```

The fixture, one-level horizon, `taskAndTravel` cost model, depth-first /
nearest-first search, no greedy seed, and no DFS frame reuse match the fixed
`lvl1human` workload. The run persisted **16 incumbent updates**; the same
30-stop, 7,911.524-second route was found at expansion 3,399, and the run ended
at its 5,000-state limit (`bestFound`, `exact=false`). Search took 4.251 seconds
and build took 4.601 seconds. The first solution was available by expansion
37, consistent with the earlier fixed-workload result. This smoke run confirms
the early-output path but its file I/O and short budget make its timing
incomparable to the ordinary benchmark.

The package template stores the best cost seen across runs and is only replaced
by a lower-cost incumbent. The in-game all-task planner reconciles its route
keys to current tasks and passes the candidate through current-state validation;
nearest-order search may use its ordering only as a tie-break. Incumbents are
durable, but this does not checkpoint the DFS frontier or memo table. An
interrupted search must be restarted from the beginning.

## Persisted best-route 1,000,000-expansion run

**Run:** 2026-11-27, started around 15:11:54 and completed at 15:24:47 JST.
Base `HEAD` was `0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was
dirty. The run used the same `lvl1human` fixture and search settings as the
5,000-expansion writer smoke run, with a larger budget. Its result is recorded
in `tests\best_route_long_history.jsonl`; 16 incumbent events from this run
were appended to `tests\best_route_incumbents.jsonl`.

Command:

```powershell
lua tests\benchmark_search_heuristics.lua long 1 "tests\best_route_long_history.jsonl" 1000000
```

| Metric | Result |
| --- | ---: |
| Planning horizon / cost model | 1 level / `taskAndTravel` |
| Search | depth-first, nearest-first, no greedy seed, no DFS frame reuse |
| Expansion budget / expanded states | 1,000,000 / 1,000,000 |
| Visited states / memoized states | 236,976 / 36,976 |
| Search elapsed / build elapsed | 772.633 s / 772.985 s |
| Best route | 7,911.524 seconds, 30 stops |
| Best route found | expansion 3,399, at 2.364 s |
| Incumbent improvements | 16 |
| Result | `bestFound`, `exact=false` (budget limit reached) |

The route exactly matches the smoke run's best cost and 30 route keys. It did
not beat the packaged route, so the writer correctly published zero new route
artifacts; the existing Lua and JSON package files were checked against this
run's route keys and cost. This is not an optimality proof. Treat the smoke and
long-run timings as separate diagnostic samples (one per run), not a
performance comparison: the smoke includes writer I/O and uses a different
expansion budget. The result only shows that the longer search retained the
same best route it found at expansion 3,399.

## Lower-bound cache cap A-B-B-A

**Run:** 2026-11-27 23:53 to 2026-11-28 00:08 JST. Base `HEAD` was
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty. The
diagnostic profile of the longer all-task input-order search showed that
retained lower-bound data, not per-depth action-state snapshots, was the main
measured growth at 500 expansions: `pointToTaskBounds` held 500 rows of 425
task bounds (212,500 entries), `requiredSubsetCache` held about 171,000 task
indices across 500 subsets, and `pairwiseTravelBounds` held a 425-by-425
matrix (180,625 entries). Active node state maps held about 37,225 entries.

The change caps retained `pointToTaskBounds` and `requiredSubsetCache` entries
at `min(256, maxMemoizedStates)`. Bounds are still computed when needed; the
cap only limits reuse. The fixed benchmark used the same `lvl1human` fixture,
one-level horizon, `taskAndTravel` cost model, depth-first nearest-first
search, no greedy seed, no DFS frame reuse, and 200,000-expansion budget for
all four samples. The exact command was:

```powershell
lua tests\benchmark_search_heuristics.lua frames 1 "" 200000
```

| Order | Cache policy | Search seconds | Build seconds |
| --- | --- | ---: | ---: |
| A1 | uncapped | 143.706 | 143.907 |
| B1 | 256-entry cap | 112.645 | 112.916 |
| B2 | 256-entry cap | 131.950 | 132.145 |
| A2 | uncapped | 129.465 | 129.761 |

Both variants returned the same 31-stop route at 7,598.844 seconds, found at
expansion 24,539, with 20 incumbent improvements. Each reached the 200,000
expansion limit (`bestFound`, `exact=false`), so the route is not proven
optimal. The two-run means were 136.586 seconds search / 136.834 seconds build
for A, versus 122.298 / 122.531 seconds for B (about 10.5% lower elapsed time
in this small, noisy sample). Reported Lua heap at search end averaged about
242,686 KB for A and 228,004 KB for B (about 6% lower). Route quality did not
change; timing and heap differences are suggestive, not conclusive.

Validation after the cache change: `luac -p core\GoalPlanner.lua` and
`luac -p offline\planner_harness.lua` passed. `lua tests\run_lua.lua` completed
with 583 passing and 4 failing tests in the current dirty worktree:

- `task list category groups duplicate whole quests and rerender without reload`
- `travel preflight projects reachable flight discoveries and hearthstone`
- `task discovery reconciles only current filtered simulation quests`
- `master catalog reconciles flight levels without scanning taxi maps`

These failures concern display grouping, travel preflight, task filtering, and
master-catalog reconciliation; they do not exercise the lower-bound caches.
They remain unresolved and are not attributed to this cache change. The
original saved route job was not modified.

## Exact Northshire nearest-order memory diagnostic

**Run:** 2026-11-28 JST. The diagnostic loaded the saved job's `stateExport`
and settings into a fresh planner runtime, with the job's normal depth-first,
nearest-first, no-greedy options. It used `maxExpansions=2500`,
`captureSearchTree=false`, and did not persist job updates. The planner service
and harness now allow this expansion cap without requiring search-tree capture;
the focused service test passes.

The uncapped-by-GC diagnostic reached expansion 2,500 at branch depth 2,499 in
52.666 seconds. Lua heap was 1,880,211 KB at the expansion limit. Search
returned a budget-limited partial result, then route-state replay failed at
route step 905 with `not enough memory`. This reproduces memory exhaustion in
the current nearest-order job path, during snapshot replay after the bounded
search reached its limit.

A second run forced a full Lua collection at each 500-expansion progress
checkpoint. Search took 69.469 seconds. At expansion 2,500, heap fell from
1,597,678 KB before collection to 1,143,096 KB after collection; the build
then completed its partial snapshot at 580,412 KB. The partial result had
2,515 route stops, 543,943.9 estimated seconds, and `exact=false`. Its route
prefix contained zero duplicate route keys. Periodic collection is diagnostic
evidence, not a proposed production fix: it slowed the run and the post-GC
heap still grew from 623,992 KB at depth 499 to 1,143,096 KB at depth 2,499.

This shifts the primary target away from the lower-bound caches: the capped
nearest-order run still retained substantial memory in its active deep DFS
branch, while additional short-lived allocations pushed the uncollected run
over the limit during replay. The prior input-order dead end at expansion 617
is a separate result and does not describe this nearest-order run.

## 64-bit Northshire follow-up: strict-tier dead end

**Run:** 2026-11-28 around 07:13 JST, on base `HEAD`
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty. The
saved job's `stateExport` and settings were loaded in embedded 64-bit Lua 5.1
via Lupa. The run used its normal depth-first, nearest-first settings, no
greedy seed, no search-tree capture, no forced collections, and a
`maxExpansions=5000` cap. The saved job file's SHA-256 was unchanged.

The search ended before the cap, after **2,535 expansions**, with a
`deadEnd` at player level 39, following `quest-turnin:6626`. Search took
71.264 seconds. It reported 736 remaining tasks: 734 blocked by strict
quest-level tiers, one unavailable quest, and one incomplete dependency. A
structured follow-up captured the dead-end details: the active quest tier was
35, and both non-tier-blocked entries were quest 1301, “James Hyal”.
`quest-accept:1301` was unavailable; `quest-turnin:1301` was waiting on that
acceptance. These are two tasks for the same quest, not two different quests.
No complete route or best-route cost was returned, so this is not a full-plan
result and does not establish whether another ordering could avoid the
dead-end.

At 2,000 expansions, sampled Lua heap was 2,022 MiB and process RSS was
2,276 MiB; the run completed without an allocation failure. At completion,
Lua heap was about 1,836 MiB and process RSS about 2,198 MiB. This confirms
the 64-bit runtime can complete this bounded diagnostic, while the
non-Large-Address-Aware 32-bit Lua executable previously failed near its
address-space ceiling. The 64-bit run does not suggest that the machine's
physical RAM was exhausted.

The run reported 2,535 expanded, visited, and memoized states, no memoization
resets, and a peak active depth of 2,535. There was no reported exact-state
memoization reuse along this explored branch. This aligns with the earlier
2,500-expansion partial prefix having zero duplicate route keys; it is
evidence against a repeated-action loop in that prefix, not a proof about
every possible route or ordering.

## Strict tiers use currently actionable tasks

**Change:** 2026-11-28 JST, on base `HEAD`
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty. Strict
quest-tier selection now takes the lowest quest level among unfinished,
required tasks that pass current action eligibility gates. It reuses the
nearest-first eligibility memo where available and checks eligibility for
input-order searches. An unavailable lower-level quest no longer blocks
higher-level tasks the simulated character can currently do.

The focused regression test, `strict quest tiers skip unavailable lower-level
tasks`, passed for both input and nearest ordering. The existing offline
profile tier test and dynamic scaling-tier test also passed; Lua syntax checks
passed for the planner and goal spec.

A repeat of the saved Northshire job under embedded 64-bit Lua 5.1 with the
same nearest-first settings, no greedy seed, no forced collections, and a
5,000-expansion cap passed the former level-39 dead end and reached the cap at
depth 4,999. It returned a budget-limited partial route of 5,073 stops at
1,247,397.85 estimated seconds (`exact=false`), not a complete plan. Sampled
peak process RSS was 4,392.8 MiB; after snapshot replay it was 2,705.2 MiB.
The original saved job file remained unchanged. This verifies the tier-gate
fix on the real job prefix; it does not establish that the full route completes
or is optimal.

## Minimum-improvement buffer sweep

**Run:** 2026-11-29, approximately 13:06-13:22 JST, on base `HEAD`
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty. The
command was:

```powershell
lua tests\benchmark_search_heuristics.lua prune 8 "" 200000
```

All eight runs used the `lvl1human` all-task fixture, one-level planning
window, `taskAndTravel` cost model, depth-first nearest-first search, no greedy
seed, no DFS frame reuse, and a 200,000-expansion budget. There was one sample
per threshold. All runs hit the expansion budget and returned `bestFound`
with `exact=false`.

| Minimum improvement | Search time | Best cost | Difference vs 0 | Stops | Incumbent improvements |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 0 min | 125.234 s | 8,684.815 s | 0.000 min | 44 | 29 |
| 1 min | 125.853 s | 8,686.783 s | +0.033 min | 44 | 3 |
| 2 min | 120.747 s | 8,699.685 s | +0.248 min | 45 | 2 |
| 3 min | 111.782 s | 8,820.822 s | +2.267 min | 47 | 1 |
| 4 min | 120.673 s | 8,820.822 s | +2.267 min | 47 | 1 |
| 5 min | 121.556 s | 8,820.822 s | +2.267 min | 47 | 1 |
| 10 min | 124.261 s | 8,820.822 s | +2.267 min | 47 | 1 |
| 20 min | 131.768 s | 8,820.822 s | +2.267 min | 47 | 1 |

The one- and two-minute settings barely changed route cost and did not improve
elapsed time in this run. Three minutes was the fastest single sample (about
10.7% under the zero-buffer run), but four through twenty minutes were not
faster consistently; twenty minutes was slower. At three minutes and above,
the incumbent was the same early 8,820.822-second route, first found by
expansion 48. The search nevertheless consumed all 200,000 expansions, so
the threshold reduced incumbent churn but did not make this fixed-budget run
terminate early. These single samples do not establish a performance win;
repeat zero and three-minute runs in alternating order before choosing a
setting. The measured costs are budget-limited results, not optimality proofs.

The current benchmark JSONL had no earlier nonzero-threshold runs. The
previous in-game one-minute option/diagnostic was not a persisted matched
fixed-budget benchmark, so it cannot serve as the performance baseline.

### 1M-expansion follow-up

**Run:** 2026-11-29, approximately 13:29-15:01 JST, on base `HEAD`
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty. The
same eight-buffer sweep used:

```powershell
lua tests\benchmark_search_heuristics.lua prune 8 "" 1000000
```

| Minimum improvement | Search time | Time vs 0 | Best cost | Difference vs 0 | Stops | Incumbent improvements |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 min | 702.941 s | baseline | 8,284.080 s | 0.000 min | 41 | 55 |
| 1 min | 672.855 s | -4.3% | 8,280.448 s | -0.061 min | 40 | 6 |
| 2 min | 695.092 s | -1.1% | 8,280.448 s | -0.061 min | 40 | 4 |
| 3 min | 667.915 s | -5.0% | 8,404.025 s | +1.999 min | 44 | 2 |
| 4 min | 685.395 s | -2.5% | 8,404.025 s | +1.999 min | 44 | 2 |
| 5 min | 712.315 s | +1.3% | 8,404.025 s | +1.999 min | 44 | 2 |
| 10 min | 687.431 s | -2.2% | 8,820.822 s | +8.946 min | 47 | 1 |
| 20 min | 656.544 s | -6.6% | 8,820.822 s | +8.946 min | 47 | 1 |

Every run again hit the expansion cap and returned `bestFound` with
`exact=false`. The zero-buffer route improved by about 6.68 minutes over the
current 200k control, but is still not an optimality proof. One- and two-minute
buffers retained a route about 3.63 seconds cheaper than the zero-buffer
result while reducing incumbent updates substantially; their runtimes were
4.3% and 1.1% lower in this single sample. Three through five minutes returned
the same route about two minutes worse, and ten/twenty minutes returned the
early route about 8.95 minutes worse. The 20-minute run was fastest, but still
used all one million expansions. These timings are one sample per setting and
do not establish a stable speedup. The one-to-two-minute range is the most
promising tradeoff for an alternating repeat; the larger buffers suppress
more improvements without making the fixed-budget search finish early.

## Nearby player-leg Task List profile

**Run:** 2026-11-29 JST on base `HEAD`
`0c801e5d128814d2fd715f6c4d774cf027dd0928`; the worktree was dirty. The
exploratory command was
`lua tests\run_lua.lua --profile-task-list-state freezing_walking`. It is a
Task List ordering profile, not the fixed-budget all-task planner benchmark.

Before the nearby-player straight-line estimate, two runs ordered tasks in
418 ms and 406 ms (mean 412 ms), with travel-time totals of 52 ms and 43 ms
(mean 47.5 ms). On the changed worktree, the two available runs ordered tasks
in 439 ms and 485 ms, with travel-time totals of 60 ms and 63 ms. The latter
profile completed in 497 ms overall; candidate scoring took 387 ms. These
samples do not demonstrate a speedup and are not matched A/B/A measurements;
their noisy wall times are insufficient to establish a regression either.
Keep the 400-yard behavior only as a travel-estimate/sorting change, not as a
performance optimization claim.

## Next experiments

- Diagnose the four current full-suite failures separately from this planner
  cache experiment.
- Continue bounded validation of the actionable-tier correction on the saved
  job; the 5,000-expansion result is partial and does not prove a full plan.
- Attribute retained memory across the active DFS depth and transient
  progress/candidate allocations before replacing state snapshots with undo
  deltas. Do not treat periodic full collections as the fix.
- Preserve the current finding that the bounded route prefix had no repeated
  route keys; this is evidence against a repeated-action loop, not proof that
  the planner cannot revisit an equivalent state.
- If action-level CPU attribution is needed, add a lightweight diagnostic
  around candidate processing that avoids materializing unused route prefixes.
- Validate the source map-ID semantics and compare coarser grouping levels
  before using point `zone` values as planner regions or adding travel
  transitions.
- Record the timestamp and timezone, base revision, dirty-worktree status,
  exact command and parameters, search/build times, expansion count, route
  cost/length, when the best route was found, and whether search was exact.
- Keep profiler prefixes, one-level fixed-budget benchmarks, and wider-level
  planner experiments as separate result groups.
- Append JSONL via the benchmark script and add a dated summary here. Do not
  overwrite existing measurements or claim optimality when the budget is hit.
