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

## Diagnostic: near-term island route and cooperative finish

On 2026-11-30 at 03:26 JST, revision `fa8f277` with a dirty worktree,
the named `island` export was run through `planner_service.NewRuntime()` using
`begin_plan`/`Step`, `planTarget = allTasks`, `nearTermFocusHours = 0.25`,
and `maxExpansions = 1000`. The existing exported settings and default search
order and cost model were otherwise retained. This is a diagnostic of a new
focused workload, not the fixed `lvl1human` benchmark; no matched baseline or
timing comparison is available.

Raw search output:

```text
GOAL_SEARCH_RESULT status=partial elapsed_seconds=0.706 expanded=28 visited=27 active=0 peak_active=28 queued=0 peak_queued=0 algorithm=depthFirst memoized=27 memo_resets=0 best_seconds=936 lua_heap_kb=411313 error=
GOAL_SEARCH_PROFILE expanded=500 candidates=973 elapsed=2.4s visited=228 active=24 peak_active=28 queued=0 peak_queued=0 memoized=228 memo_resets=0 best_seconds=932 lua_heap_kb=482952 apply=0.2s/747 eligibility=0.2s/1613 cost=0.1s/741 discovery=0.5s/154 eval=0.0s/57 travel=0.0s/2215 other=1.7s
GOAL_SEARCH_RESULT status=bestFound elapsed_seconds=4.199 expanded=972 visited=337 active=0 peak_active=28 queued=0 peak_queued=0 algorithm=depthFirst memoized=337 memo_resets=0 best_seconds=868 lua_heap_kb=537071 error=Goal search reached its 972-expansion diagnostic limit.
ISLAND_DIAGNOSTIC elapsed=24.850 expansions=1000 baseline_plus_optimization total=1000 termination=maxExpansions route_steps=27 cost_seconds=868.269 incumbents=4 peak_observed_heap_kb=548454 budget=1000 partial=true prefix_exact=false
```

The route replayed successfully; the 27 selected actions improved from about
936.3 to 868.3 estimated seconds. The heap is sampled at job yields, not the
process's peak memory. This budget-limited sample neither proves optimality nor
establishes memory safety for unlimited optimization. A separate stop-after-
incumbent run returned the 27-action route with `searchWorkStopped`.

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

## Experiment: same-map-first candidate ordering

**Run:** 2026-11-30 JST; completed by approximately 12:43. Base `HEAD` was
`fa8f277`; the worktree was dirty. The benchmark prototype adds a ranking-only
preference for candidates whose selected `point.zone` matches the current
point. It does not suppress cross-map candidates or change route costs. Since
these fields are source map IDs rather than validated parent-zone identities,
this is only a coarse proxy for the proposed zone batching.

The fixed `lvl1human` all-task fixture used a one-level planning window,
`taskAndTravel`, depth-first/nearest search, no greedy seed, no DFS frame reuse,
no dungeon tasks, and a 200,000-expansion limit. The benchmark now explicitly
sets `nearTermFocusHours = 0`; otherwise the current two-hour default invokes
the focused-prefix workflow and is not comparable to one fixed-budget search.
An initial run before pinning this setting entered that focused workflow and
could not be recorded as a benchmark result.

Commands; each runs nearest / same-map / same-map / nearest (A-B-B-A):

```powershell
lua tests\benchmark_search_heuristics.lua same-map 4 "" 200000 300
lua tests\benchmark_search_heuristics.lua same-map 4 "" 200000 1800
```

The harness appended all eight raw rows to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).
Each arm hit the 200,000-expansion budget and returned `bestFound`
(`exact=false`), with no memoization resets. Every run found the same 44-stop,
8,704.211-second route at expansion 69,743, with 37 incumbent improvements.
The best route appeared between 28.35-36.36 search seconds in the nearest arms
and 28.57-29.61 seconds in the same-map arms.
All route keys and the compressed source-map sequence were identical:
`1429, 1453, 1455, 1426, 1429, 1438, 2521` (six source-map transitions).
These IDs are not necessarily the game's canonical zones or evidence of
adjacency.

| Preference | Nearest mean search/build | Same-map mean search/build | Search difference | Best route |
| ---: | ---: | ---: | ---: | --- |
| 300 s | 86.022 / 86.166 s | 86.167 / 86.304 s | +0.17% | Identical |
| 1,800 s | 81.379 / 81.510 s | 80.691 / 80.826 s | -0.85% | Identical |

The small, inconsistent timing differences are within run-to-run drift and do
not establish a throughput gain. The source-map grouping did not improve the
best route within this budget. This does not reject zone batching: the fixed
fixture may already rank its local tasks first, and map IDs are a crude grouping
unit. Keep the candidate order experimental; next compare a validated
parent-zone grouping and a workload with meaningful inter-zone quest chains.

## Experiment: quest-level range 0–10

**Run:** 2026-11-30 JST, completed by 13:25. Base `HEAD` was `fa8f277`; the
worktree was dirty. The benchmark-only `quest-range` mode accepts an inclusive
`min,max` quest-level range. For the level-1 fixture it raises the planning
ceiling to the requested maximum, filters quest actions by the range, disables
class-skill tasks, and retains the other configured task filters.

The first two invocations were invalid measurements: the horizon override had
been placed in the best-route artifact helper instead of the benchmark settings.
Their raw rows remain in the append-only history, but only the corrected run
below is evidence for the 0–10 range.

```powershell
lua tests\benchmark_search_heuristics.lua quest-range 1 "" 200000 0,10
```

The `lvl1human` fixture used `taskAndTravel`, all-task planning, depth-first /
nearest ordering, no greedy seed, no DFS frame reuse, no dungeon or class-skill
tasks, and `nearTermFocusHours = 0`. This is a wider, separate workload, not a
comparable sample of the standard one-level all-task benchmark.

The corrected run captured 253 unique quest IDs with known levels in the range,
with no out-of-range or unknown-level quest IDs:

| Quest level | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Quest IDs | 2 | 7 | 15 | 11 | 17 | 24 | 35 | 30 | 26 | 28 | 58 |

The planner returned `bestFound` with a 507-action route containing 195 unique
quest IDs from that candidate set. The result is complete according to the
planner's search status; the 253-ID count includes conditional/discovered
candidates and should not be read as a claim that every candidate appears in
the route. The best route cost was 52,592.944 estimated seconds, found at
expansion 176,843 after 186.232 search seconds. Search ended at the 200,000
expansion cap (`exact=false`), taking 211.019 seconds of search and 213.285
seconds including build, with 27 incumbent improvements and no memoization
resets. This establishes that the 0–10 workload can produce a route within
this budget, not that the route is optimal.

The harness appended raw results to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).

## Experiment: static map-batch hierarchy

**Run:** 2026-11-30 JST, completed by 13:46. Base `HEAD` was `fa8f277`; the
worktree was dirty. The benchmark-only `mapBatchFirst` ordering groups the
0–10 workload's initial and potential stops by source `point.zone`, then adds
a soft penalty to actions in smaller groups:
`preference * ln((largestGroup + 1) / (group + 1))`. Nearest travel/task cost
still ranks actions within and across groups, and no cross-region candidate is
removed. This is a static group-size proxy, not a nested zone subplanner or a
canonical zone model.

The fixed `lvl1human` 0–10 workload used the same `taskAndTravel` settings,
depth-first/nearest search, 200,000-expansion limit, and zero near-term focus as
the preceding range run. Each pair alternated nearest and map-batch ordering:

```powershell
lua tests\benchmark_search_heuristics.lua map-batch 4 "" 200000 300
```

Both arms had two samples. The range snapshot contained 15 source-map groups;
the largest accounted for 216 unique route actions. All four searches hit the
budget and found a `bestFound` route at nearly the same expansion count.

| Ordering | Mean search/build | Best cost | Route actions | Expansion of best |
| --- | ---: | ---: | ---: | ---: |
| Nearest | 205.104 / 207.129 s | 52,592.944 s | 507 | 176,843 |
| Map-batch | 203.591 / 205.415 s | 57,560.101 s | 509 | 176,845 |

Map-batch's best route was about 9.44% more expensive; both map-batch samples
found the same route, different from the nearest route. The roughly 0.7% lower
mean elapsed times are too small to distinguish from run-to-run drift. This
first hierarchy proxy therefore did not improve best-within-budget quality;
do not promote it. The result also does not reject a real zone-level
decomposition, since source map IDs and static action counts are crude proxies.

The harness appended all four raw rows to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).

## Experiment: solved-state suffix reuse

**Run:** 2026-11-30 15:01 JST (results captured), base `HEAD` `fa8f277`; the
worktree was dirty. The latest route-version guard was enabled in the code,
while the benchmark alternated `reuseSolvedStateSuffixes` off/on/on/off:

```powershell
lua tests\benchmark_search_heuristics.lua suffix-cache 4 "" 200000
```

This used the fixed `lvl1human` one-level all-task fixture, `taskAndTravel`,
depth-first/nearest ordering, no greedy seed, no DFS frame reuse, and the same
200,000-expansion limit in all four runs. Each search reached the expansion
limit (`bestFound`, `exact=false`).

| Run | Cache | Search / build | Best cost | Stops | Expansion / search time of best | Candidate suffixes / improvements | Exact hits / avoided expansions / resets |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Off | 80.839 / 80.980 s | 8,704.211 s | 44 | 69,743 / 29.444 s | 0 / 0 | 0 / 0 / 0 |
| 2 | On | 79.848 / 79.981 s | 8,704.211 s | 44 | 69,693 / 28.389 s | 69 / 25 | 0 / 0 / 6 |
| 3 | On | 79.613 / 79.743 s | 8,704.211 s | 44 | 69,693 / 28.189 s | 69 / 25 | 0 / 0 / 6 |
| 4 | Off | 81.477 / 81.607 s | 8,704.211 s | 44 | 69,743 / 28.770 s | 0 / 0 | 0 / 0 / 0 |

Both arms returned the same 44-stop route and cost. The enabled arm generated
known-suffix candidate completions, 25 of which improved the incumbent during
search, but it recorded no fully solved state, exact suffix hit, or avoided
expansion. Its mean search time was 79.731 s versus 81.158 s with the cache
off (about 1.8% faster); this small difference is not conclusive in a four-run
A-B-B-A sample and may reflect run-order variation. The candidate completions
also did not change the final best-within-budget result. Dynamic route growth
reset the suffix cache six times in each enabled run.

The route-version guard and focused converging-state regression pass, but this
fixed workload still provides no evidence of search-throughput improvement.
Keep suffix reuse opt-in; consider a larger, more convergent workload before
promoting it. The benchmark history contains the raw four rows. The fast
suite completed with 595 passing tests, 3 unrelated route-order/task-list
failures, and 2 catalog-integration tests blocked because QuestieDB/MapWise
were not loaded.

## Interrupted experiment: 1M-node lvl1 suffix-cache pair

**Run:** 2026-11-30, started about 15:16 JST; base `HEAD` `fa8f277`; the
worktree was dirty. The requested 1M-node command was stopped after its first
off/on pair to switch to the level-50 quest-log workload; runs 3 and 4 were
not completed:

```powershell
lua tests\benchmark_search_heuristics.lua suffix-cache 4 "" 1000000
```

Both searches reached the 1,000,000-expansion limit with `bestFound`
(`exact=false`). The baseline searched for 467.580 s (467.735 s including
build) and found its best route at expansion 867,383 after 396.984 s. The
cache-on run searched for 483.630 s (483.764 s including build) and found its
best route at expansion 867,338 after 413.298 s. Both reported a best cost of
8,303.475 s. The cache-on run recorded 122 known-suffix candidates and 45
candidate improvements, but no exact suffix hits or avoided expansions.

These are only one baseline and one cache-on sample, not the planned A-B-B-A
comparison. Their raw rows remain in
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl);
do not infer a timing or quality effect from this interrupted pair.

## Experiment: lvl50 quest-log-only suffix cache

**Run:** 2026-11-30 15:35–16:03 JST; base `HEAD` `fa8f277`; the worktree was
dirty. The saved `lvl50` state contains 37 active quest-log entries, 9 marked
complete. Available-quest discovery and class-skill tasks were disabled;
quest, turn-in, PvP, Bookgiver, and dungeon log entries were retained. The
initial planner snapshot contained 80 route stops across 36 quest IDs (45
objectives and 35 turn-ins); these route quest IDs were all in the character's
quest log.

The command used a 1,000,000-expansion cap and fixed depth-first/nearest
all-task search, `taskAndTravel`, no greedy seed, and no DFS frame reuse:

```powershell
lua tests\benchmark_search_heuristics.lua suffix-cache-lvl50-log 4 "tests\benchmark_lvl50_suffix_cache_history.jsonl" 1000000
```

The user requested finishing one baseline/cache-on pair and stopping before
the repeated B-A runs. Each run found 10 incumbents and reached the expansion
limit (`bestFound`, `exact=false`). The first and subsequent incumbent costs
matched at each rank; the suffix-cache run found them at slightly fewer
expanded states:

| Incumbent | Cache off: expansion / cost (s) | Cache on: expansion / cost (s) |
| ---: | ---: | ---: |
| 1 (first) | 72 / 80,029.995 | 72 / 80,029.995 |
| 2 | 163 / 79,131.524 | 163 / 79,131.524 |
| 3 | 214 / 76,679.462 | 214 / 76,679.462 |
| 4 | 4,036 / 76,381.770 | 4,034 / 76,381.770 |
| 5 | 6,106 / 75,654.743 | 6,105 / 75,654.743 |
| 6 | 11,143 / 75,643.510 | 11,139 / 75,643.510 |
| 7 | 51,453 / 75,637.171 | 51,449 / 75,637.171 |
| 8 | 61,354 / 75,625.938 | 61,349 / 75,625.938 |
| 9 | 86,120 / 75,598.416 | 86,115 / 75,598.416 |
| 10 (best) | 86,127 / 75,584.866 | 86,120 / 75,584.866 |

| Cache | Search / build time | Exact suffix hits / avoided expansions | Known-suffix candidates / improvements | Memoized-state prunes |
| --- | ---: | ---: | ---: | ---: |
| Off | 760.540 / 761.772 s | 0 / 0 | 0 / 0 | 509,817 |
| On | 787.364 / 787.717 s | 18 / 7 | 24 / 5 | 509,811 |

The cache produced real exact suffix hits on this static log workload, unlike
the fixed lvl1 benchmark, but only 7 avoided expansions. Both runs returned
the same 71-stop route across 35 quest IDs at 75,584.866 estimated seconds.
The best was reached around expansion 86k; the remaining search did not prove
optimality before the 1M cap. The single cache-on sample was about 3.5% slower,
so these measurements show cache activity, not a throughput benefit. The
comparison is incomplete and too small to draw a reliable timing conclusion.

The raw two-row pair is appended to
[`benchmark_lvl50_suffix_cache_history.jsonl`](./benchmark_lvl50_suffix_cache_history.jsonl).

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
- Validate source map-ID semantics and compare canonical parent-zone grouping
  before using point `zone` values as planner regions or adding travel
  transitions.
- Record the timestamp and timezone, base revision, dirty-worktree status,
  exact command and parameters, search/build times, expansion count, route
  cost/length, when the best route was found, and whether search was exact.
- Keep profiler prefixes, one-level fixed-budget benchmarks, and wider-level
  planner experiments as separate result groups.
- Append JSONL via the benchmark script and add a dated summary here. Do not
  overwrite existing measurements or claim optimality when the budget is hit.

## 2026-11-30 staged quest-pickup gate A-B-B-A (fixed thresholds)

This records the earlier fixed-threshold rule (6→1, 7→4, 8+→level−5), not
the requested rolling pickup window. It is retained as historical data and is
not evidence for the rolling-window implementation.

Ran locally from 17:29 to 17:46 JST on base revision `fa8f277`. The worktree
was dirty before and during the run; both settings used the same working tree,
including the staged-gate implementation. The benchmark mode alternated
`questPickupLevelGates` off/on/on/off:

```powershell
lua tests\benchmark_search_heuristics.lua pickup-gates "" "tests\benchmark_search_heuristics_history.jsonl" 200000
```

This is the `lvl1human` fixture with quest levels 0–10 and planning horizon
9, not the standard one-level workload. The fixture contributed 253 eligible
quest IDs, including 35 level-6, 30 level-7, 28 level-9, and 58 level-10
quests. All other measured settings were held fixed: depth-first, nearest
ordering, no greedy seed, no DFS-frame or solved-suffix reuse, task-and-travel
costs, and a 200,000-expansion budget. Each run ended `bestFound` at the
budget; none proved an optimum.

| Pickup gates | Best route cost (seconds) | Route stops | Expansions at best | Best elapsed (seconds) | Total search elapsed (seconds) | Build elapsed (seconds) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Off, runs 1 and 4 | 52,592.94 | 507 | 176,843 | 231.42 / 299.22 (avg 265.32) | 260.66 / 330.82 (avg 295.74) | 263.72 / 333.47 (avg 298.60) |
| On, runs 2 and 3 | 48,974.73 | 476 | 152,564 | 160.82 / 197.82 (avg 179.32) | 225.66 / 276.88 (avg 251.27) | 228.13 / 279.52 (avg 253.82) |

The first complete route was found at 526 expansions (5.86 / 4.89 seconds)
with gates off, and 505 expansions (3.48 / 3.86 seconds) with gates on.

Both gate-on runs found the same best cost and expansion count, as did both
gate-off runs. In this workload the gate-on incumbent was about 6.9% cheaper,
was found about 32.4% sooner on average, and required about 13.7% fewer
expansions to reach that incumbent. Average total search elapsed time was
about 15.0% lower with gates on. This is encouraging for this widened
diagnostic only: it is a small sample, the gate changes eligible action order,
and budget-limited incumbent quality is not a general guarantee.

The four raw JSONL records were appended to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).

## 2026-12-18 Zone-plan BnB pickup-first action ordering A-B-B-A

Ran approximately 02:43–02:56 JST on base revision
`b3da71e2a692d0671419cc1d1d5906b2cdd5ce95`; the worktree was dirty (65
changed/untracked paths). The experiment freezes one catalog export and
compares the old travel-first BnB candidate ordering with the new
pickup/objective/turn-in priority, plus CP-SAT and RoutingModel. The changed
worktree is not a committed revision.

The shared catalog was exported once with:

```powershell
$catalogPath = Join-Path $env:TEMP "tdt-pickup-phase-catalog-20261218.json"
lua offline\dump_route_data.lua $catalogPath 1 60 true false true
```

It contained 13,145 tasks, three maps, and 3,676 travel paths. The selected
areas were Blasted Lands (`map:1419`, 123 actions: 25 pickups, 71 objectives,
27 turn-ins) and Searing Gorge (`map:1427`, 140 actions: 32 pickups, 82
objectives, 26 turn-ins). All runs used the same exported input, selected
locations, prerequisite model, free-start/open-end walking objective, 30
seconds per solver, one zone at a time, and no saved checkpoint or prior
profile. The direct Python harness called
`build_zone_profiles(data, seconds_per_zone=30.0, parallel_zones=1,
only_area=area, solver_mode=solver)` to avoid writing the live progress file
or in-game profile bundle.

For the repeated BnB comparison, each area ran baseline, prioritized,
prioritized, baseline. The baseline adapter omitted `action_kinds`, exactly
preserving the pre-change travel-first ordering; prioritized runs supplied the
action kinds from the frozen zone actions. The baseline repeated the initial
pre-change sample. Raw reports were temporarily saved to
`%TEMP%\tdt-pickup-phase-baseline-20261218.json` and
`%TEMP%\tdt-pickup-phase-abba-20261218.json`; the shared input is
`%TEMP%\tdt-pickup-phase-catalog-20261218.json`. These temporary files were
removed after this summary was recorded.

| Zone | Actions | BnB travel-first (both A runs) | BnB phase-priority (both B runs) | Change | RoutingModel | CP-SAT |
|---|---:|---:|---:|---:|---:|---:|
| Blasted Lands | 123 | 2,126.202 s; `FEASIBLE`; bound 264.001 s | 2,200.545 s; `FEASIBLE`; 0 improvements | +74.343 s (+3.5%) | 1,710.082 s; `ROUTING_SUCCESS` | `UNKNOWN`; no feasible incumbent |
| Searing Gorge | 140 | 3,756.870 s; `FEASIBLE`; bound 408.771 s | 4,046.720 s; `FEASIBLE`; 0 improvements | +289.851 s (+7.7%) | 3,252.272 s; `ROUTING_SUCCESS` | `UNKNOWN`; no feasible incumbent |

Every BnB run hit its 30-second budget without proving optimality. Each
travel-first run found seven improvements in Blasted Lands and 38 in Searing
Gorge; neither phase-priority run improved the greedy seed. The two
travel-first repetitions returned the same costs in both zones. RoutingModel
was 416.120 s below travel-first BnB in Blasted Lands and 504.598 s below it
in Searing Gorge. RoutingModel has no comparable optimality bound here. The
CP-SAT implementation used one worker with random seed 1; `UNKNOWN` means it
found no feasible solver incumbent before the limit, so its reported fallback
cost is the greedy seed, not a CP-SAT solution.

The results do not support strict phase-first candidate ordering as a useful
30-second BnB heuristic on these zones. With 25 and 32 pickup actions, the
depth-first search spends early branches permuting ready pickups before it
considers objectives, and the measured incumbent quality regressed in both
zones. This is only a bounded-search result: BnB remains complete and can still
prove the same optimum if allowed to finish, but these runs provide no evidence
that strict phase priority speeds that proof. A pickup-first seed or a weaker
phase bias would be a different experiment, not evidence from this A-B-B-A.

## 2026-12-18 to 2026-12-19 all-zone RoutingModel run (complete)

Launched around 03:05 JST on base revision
`b3da71e2a692d0671419cc1d1d5906b2cdd5ce95`; the worktree remained dirty.
Progress recorded the run from 03:13 JST on Dec 18 to 15:15 JST on Dec 19
(about 36 hours). The goal was to refresh all 52 outdoor-map and 35 dungeon
profiles with RoutingModel, starting from the existing checkpoint's best
saved routes.

The first attempt stopped during preflight: the installed QuestieDB export
listed quest 8254 as its own `nextQuestInChain` predecessor, creating cycles in
Stormwind City and Ironforge. `offline/world_catalog.lua` now omits that
self-edge. The focused world-catalog regression passed, and a fresh export
preflighted all 87 areas without errors. The source fixture and live export
both confirmed that a quest cannot be its own predecessor.

The active command is:

```powershell
& .\offline\build_zone_plans.ps1 -Solver routing -ParallelZones 10 -SecondsPerZone 21600
```

Each zone has a six-hour search limit; ten independent zones run concurrently
on the machine's 12 logical processors, leaving two logical processors
unallocated. If every zone uses its full limit, one pass is bounded at roughly
52 hours, excluding catalog setup and short jobs that finish early. The
builder reuses `offline\zone_plan_incumbents.json` and publishes updated
incumbents to `game\ZonePlanProfiles.lua` and `offline\zone_plan_progress.json`.

The run finished with all 87 profiles populated: 52 maps, 35 dungeons, and
15,470 route steps. All profiles report `OR-Tools RoutingModel` and
`BEST_FOUND`; none proves optimality. RoutingModel recorded 12,046 incumbent
improvements across 51 profiles. The sum of per-profile estimated walking
costs improved by 94,912.3 seconds (about 26.4 hours) from the starting saved
routes; this is an aggregate objective delta, not actual player travel time.
The run used about 1,144,575 solver-seconds (318 solver-hours) over roughly
36 hours wall time. The generated Lua bundle was loaded and checked: all
87 profiles and their action-rank mappings were valid.

## 2026-12-02 Deadmines first-solution baseline

Ran during the 11:31–11:42 JST session on base revision
`e066abf88a84e8ffe4d435934ce8a200fadbef99`; the worktree was already dirty.
This is a real QuestieDB/MapWise route diagnostic, not a comparable performance
benchmark. The reproducible harness is
[`audit_deadmines_first_solution.lua`](./audit_deadmines_first_solution.lua).

The harness starts from the `lvl1human` Alliance/Human Warrior fixture, sets
level 60, moves to the resolved Deadmines entrance, and clears active and
completed quest progress. It retains the fixture's other travel and inventory
state. The default pool is the seven Deadmines-related quests
166, 167, 168, 214, 373, 2040, and 92753, plus their Questie-declared
`preQuestSingle`/`preQuestGroup` closure; other Questie quest pickups are
blacklisted. Search is depth-first/nearest, no greedy seed, zero ready-quest
delay penalty, first-solution-only, with a 50,000-expansion cap.

Default command:

```powershell
lua tests\audit_deadmines_first_solution.lua
```

The filtered input contained 11 initial and 15 conditional stops. Search
expanded 9 states in 0.015 seconds but found no complete route. Its deepest
partial had 8 actions, estimated at 8,601.7 seconds, and entered the
`dungeon:deadmines` region once. The dead end left three actions for
`Underground Assault` (2040); its acceptance was unavailable after the route
turned in quest 373. This is a task-pool/availability issue to resolve before
using this full set to compare route heuristics.

**Correction:** the original restricted pool was incomplete, so the no-route
result above is invalid. The closure included explicit `preQuestSingle` and
`preQuestGroup` fields but omitted reverse `nextQuestInChain` predecessors.
Quest 2041 (“Speak with Shoni”) points to 2040 in `nextQuestInChain`; strict
all-task availability therefore correctly blocks 2040 until 2041 is turned in.
The issue was the audit's candidate pool, not production quest availability.
The harness now includes chain predecessors recursively and evaluates its
initial availability with the same strict chain-order policy.

With the corrected pool, the default 50,000-expansion audit found a complete
60-action route after 60 expansions (0.078 seconds): accept and turn in 2041
before accepting 2040, complete all seven requested Deadmines-related quests,
and enter the Deadmines region once. The estimated route cost was 14,235.1
seconds. This confirms feasibility and chain ordering; it is still only the
first nearest-first solution, not an optimality result.

### First-route versus optimal-route attempt

The depth-first nearest search was run without an expansion cap or greedy seed
to try to prove the minimum-cost route. After 1,693.3 seconds and 5,062,500
expansions (243,250 visited states; 41 active search frames), the best
incumbent was 12,882 seconds, 1,353.1 seconds below the first route's
14,235.1-second cost. The search had not proved optimality and was stopped;
the live incumbent route was not persisted, so its action order is unavailable.
This is best-so-far evidence only, not the actual optimum.

An A* attempt was also stopped by the planner service's 50,000-state queue
limit after 36,179 expansions. Greedy seeding produced the same 14,235.1-second
complete route as the nearest-first pass, but did not prove it optimal. The
candidate set is 37 initial plus 25 conditional stops, not merely seven
independent quests, which explains why this restricted real-data search is
still expensive.

Feasible-subset command:

```powershell
lua tests\audit_deadmines_first_solution.lua 50000 167 168 373
```

This found its first complete route at expansion 9 (0.012 seconds): accept
167/168, do both objectives, turn them in, then accept quest 373 in the
Deadmines region and turn it in. The route has 8 actions, an estimated cost of
8,601.7 seconds, and one Deadmines-region entry. It is a first solution, not
an optimality proof. Quest 373 has no separate objective stop in this route,
so the result should not be read as evidence that the dungeon's interior
objective work is complete.

These runs establish a route-order baseline only; they do not compare a new
heuristic against nearest-first or provide matched timing samples.

### CP-SAT Deadmines exact-model attempt

Ran on 2026-12-02 around 15:14–15:27 JST, base revision
`e066abf88a84e8ffe4d435934ce8a200fadbef99`; the worktree was dirty. The new
`offline/deadmines_cp_sat.py` encodes a single route with all selected actions,
the exported directed travel costs, exported precedence/alternative
prerequisites, and quest-log capacity. Costs are rounded to microseconds for
CP-SAT's integer objective. This is exact only for that static model and does
not simulate inventory or all game-state availability.

The full 61-action export was solved with a 120-second limit. CP-SAT returned
`FEASIBLE`, not `OPTIMAL`: its route's exported travel cost was 9,279.640 s
(estimated total 11,012.113 s), versus the RoutingModel candidate's
9,375.271 s travel (11,107.744 s total). The best bound was 5,695.180 s, so
the 95.631-second incumbent improvement is not an optimality proof.

The separate temporary `tdt_deadmines_ortools_baseline.json` contains 59 route
keys; it is not the logged 60-action first-route result, and its provenance is
not pinned to the same export/run. It must not be presented as a matched
comparison to that logged Lua route. Re-costing this separate 59-key order
against the current export gives 10,751.573 s travel plus 1,132.473 s task
activity, or 11,884.046 s total. CP-SAT on those same 59 keys returned a
feasible route at 8,974.076 s travel (10,106.550 s total) after 120 s; an
independent 300-second run found 9,455.008 s with a 5,769.240 s bound. Across
the two runs, the best feasible route is 1,777.497 s below that saved order
under the *exported model*, but the strongest bound still leaves a
3,204.837-second gap. Neither run proved optimality, and the route has not
been replayed through Lua task/state transitions.

The saved order's 11,884.046-second re-cost does not reproduce the Lua audit's
14,235.1-second estimate. The export and Lua travel-cost models are therefore
not matched (the previously noted dungeon-entry cost discrepancy remains
unresolved); do not compare those absolute totals as if they were the same
objective. Reports were written to
`%TEMP%\tdt_deadmines_cp_sat_full.json`,
`%TEMP%\tdt_deadmines_cp_sat_baseline_set.json`, and
`%TEMP%\tdt_deadmines_cp_sat_baseline_set_300s.json`.

### Matched 61-action CP-SAT time-limit reruns

Ran sequentially on 2026-12-02 around 16:45–16:48 JST, base revision
`e066abf88a84e8ffe4d435934ce8a200fadbef99`; the worktree was dirty (54
modified/untracked paths at 16:48 JST). Both runs used the same
`%TEMP%\deadmines_frozen_benchmark.json` export (`TDT-DEADMINES-ORTOOLS-V2`,
61 actions, created at 16:37 JST), all actions required, fixed locations and
travel matrix, and exported precedence constraints. This is the updated static
model: quest-log capacity is not constrained, inventory is not simulated,
travel is rounded to microseconds for CP-SAT's integer objective, and the
solver uses eight workers with random seed 1.

Commands:

```powershell
python offline\deadmines_cp_sat.py $input (Join-Path $env:TEMP "deadmines_frozen_cp_sat_60s.json") --time-limit 60
python offline\deadmines_cp_sat.py $input (Join-Path $env:TEMP "deadmines_frozen_cp_sat_120s.json") --time-limit 120
```

| Limit | Status | Travel incumbent | Best bound | Gap | Actual elapsed |
|---:|---|---:|---:|---:|---:|
| 60 s | `FEASIBLE` | 9,012.720 s | 5,697.513 s | 3,315.207 s | 60.139 s |
| 120 s | `FEASIBLE` | 9,249.727 s | 5,734.514 s | 3,515.213 s | 120.177 s |

Each route contains the same 61 unique action keys, but the order differs.
The independent 120-second run's incumbent is 237.007 s worse, while its bound
is 37.001 s higher (stronger). Neither run proves optimality. These are
independent parallel-search runs, not a continuation: eight-worker CP-SAT can
produce different incumbents despite the same seed, so the longer run's worse
incumbent is not evidence that added search worsened a single search trajectory.
Reports are `%TEMP%\deadmines_frozen_cp_sat_60s.json` and
`%TEMP%\deadmines_frozen_cp_sat_120s.json`.

### Equal-time Lua GoalPlanner BnB comparison

Ran sequentially on 2026-12-02 around 16:56–17:00 JST, base revision
`e066abf88a84e8ffe4d435934ce8a200fadbef99`; the worktree was dirty (54
modified/untracked paths at 17:01 JST). Each Lua run freshly exported the
QuestieDB inputs, and the action nodes, origin, travel matrix, and precedence
data were verified equal to the CP-SAT export. Both solvers required all 61
actions. Lua's `--lua-bnb-seconds` cancels GoalPlanner using `os.clock`
(process CPU time); CP-SAT's `--time-limit` is wall time and uses eight
workers, so equal seconds do not mean equal CPU resources.

| Budget | Solver | Status | Travel incumbent | Bound | Expansions | Search elapsed |
|---:|---|---|---:|---:|---:|---:|
| 60 s | CP-SAT | `FEASIBLE` | 9,012.720 s | 5,697.513 s | 30,138 | 60.139 s |
| 60 s | Lua BnB | `bestFound` | 11,187.299 s | — | 174,240 | 60.000 s |
| 120 s | CP-SAT | `FEASIBLE` | 9,249.727 s | 5,734.514 s | 27,039 | 120.177 s |
| 120 s | Lua BnB | `bestFound` | 10,865.869 s | — | 355,397 | 120.000 s |

Both searches stopped without proving optimality. CP-SAT's incumbent was
2,174.578 s cheaper than Lua BnB at 60 s and 1,616.142 s cheaper at 120 s.
Lua improved its own incumbent by 321.429 s when given the longer budget.
The CP-SAT runs were independent, so its 120-second incumbent remained
237.007 s worse than its 60-second incumbent despite the slightly stronger
bound. Route jobs and matching exports are in `%TEMP%\deadmines_frozen_*`.

### Five-minute Lua GoalPlanner BnB and CP-SAT comparison

Ran sequentially on 2026-12-02 around 17:03–17:13 JST, base revision
`e066abf88a84e8ffe4d435934ce8a200fadbef99`; the worktree was dirty (54
modified/untracked paths at 17:14 JST). CP-SAT ran first on
`%TEMP%\deadmines_frozen_benchmark.json`; Lua BnB then freshly exported its
input to `%TEMP%\deadmines_frozen_bnb_300s.json`. The action nodes, origin,
travel matrix, and precedence data were verified equal. Both routes contained
the same 61 required actions.

Commands:

```powershell
$cpInput = Join-Path $env:TEMP "deadmines_frozen_benchmark.json"
$bnbInput = Join-Path $env:TEMP "deadmines_frozen_bnb_300s.json"
python offline\deadmines_cp_sat.py $cpInput (Join-Path $env:TEMP "deadmines_frozen_cp_sat_300s.json") --time-limit 300
lua tests\audit_deadmines_first_solution.lua "--export-ortools=$bnbInput" --run-lua-bnb --lua-bnb-seconds=300
```

| Solver | Status | Travel incumbent | Best bound | Gap | Expansions | Search elapsed |
|---|---|---:|---:|---:|---:|---:|
| CP-SAT, 8 workers | `FEASIBLE` | 8,855.702 s | 5,751.783 s | 3,103.919 s | 26,624 | 300.176 s wall |
| Lua GoalPlanner BnB | `bestFound` | 10,127.137 s | — | — | 862,681 | 300.000 s CPU |

Neither solver proved optimality. CP-SAT's incumbent was 1,271.435 s cheaper
than BnB's at five minutes. Against the independent 120-second runs, CP-SAT
improved by 394.025 s and BnB improved by 738.732 s. The time limits measure
different resources: CP-SAT is wall time with eight workers, while Lua's
`--lua-bnb-seconds` measures process CPU time in its single-threaded search.
Reports are `%TEMP%\deadmines_frozen_cp_sat_300s.json` and
`%TEMP%\deadmines_frozen_bnb_300s.json.lua-bnb.json`.

### Five-minute OR-Tools RoutingModel vs CP-SAT

Ran sequentially around 17:47–17:52 JST on 2026-12-02, base revision
`e066abf88a84e8ffe4d435934ce8a200fadbef99`; the worktree was dirty. The run
used the same frozen 61-action input and five-minute CP-SAT result above. The
RoutingModel objective scale was raised from tenths of a second to microseconds
to match CP-SAT. Its quest-log capacity dimension remains in the model, but
cannot bind for this fixture: its 23 pickup actions are fewer than the capacity
of 40. Both resulting routes contained all 61 unique actions and passed the
exported prerequisite checks.

```powershell
$input = Join-Path $env:TEMP "deadmines_frozen_benchmark.json"
$job = Join-Path $env:TEMP "deadmines_routing_model_300s.json"
python offline\deadmines_ortools.py $input $job --time-limit 300
```

| Solver | Status | Travel incumbent | Best bound | Gap | Actions | Search elapsed |
|---|---|---:|---:|---:|---:|---:|
| RoutingModel, Guided Local Search | `success` | 8,732.315 s | — | — | 61 | 300.000 s wall |
| CP-SAT, 8 workers | `FEASIBLE` | 8,855.702 s | 5,751.783 s | 3,103.919 s | 61 | 300.176 s wall |

RoutingModel found an incumbent 123.387 s (1.393%) shorter than CP-SAT's
incumbent. Neither proved optimality; RoutingModel does not provide a
comparable lower bound here. Both optimize the same frozen travel-time model,
not task durations or live character-state effects. The equal wall-time limits
do not imply equal CPU resources: CP-SAT used eight workers, while the
RoutingModel used the single-vehicle search without a configured worker pool.
The route job is
`%TEMP%\deadmines_routing_model_300s.json`.

## 2026-12-01 cumulative quest-level window A/B attempt

Ran from approximately 12:07 to 12:24 JST on base revision
`e066abf88a84e8ffe4d435934ce8a200fadbef99`; the worktree was dirty. The
requested fixed dataset was quest levels 1–10, source horizon 9, zero
near-term focus, `taskAndTravel`, depth-first/nearest ordering, no greedy seed,
no DFS-frame reuse, and a 200,000-expansion budget per search. The command was:

```powershell
lua tests\benchmark_search_heuristics.lua incremental-window 4 "" 200000
```

The A-B-B-A experiment did not finish. Its first single-search arm reached the
budget after 434.297 s of search (438 s wall), with a 534-stop route costing
62,122.890 s; it was `bestFound`, not exact. The first staged window (levels
1–5) reached its budget after 119.022 s of search (120 s wall), with a
158-stop route costing 22,152.537 s; it was also `bestFound`, not exact. It
was therefore **not eligible** to be surfaced as an optimal partial route.

The next staged window (levels 1–6) dead-ended after 252 expansions in 1.847 s:
at simulated level 9, after turn-in 93552, quest 33 (`Wolves Across the
Border`) was unavailable and its objective and turn-in remained blocked. The
original harness aborted at this point, so there are no matched second staged
or final single samples and no completed A/B conclusion.

As a diagnostic control, an unseeded quest-range 1–6 search on the same fixture
and 200,000-expansion budget reached `bestFound` after 352.547 s, with a
202-stop route costing 25,033.155 s that included quest 33. It was not exact.
This shows the expanded task set can produce a route within budget without the
prior-window seed, but does not by itself establish why the seeded stage
dead-ended or prove that cumulative windowing is faster or better.

After this attempt, the benchmark harness was changed to record a stage-level
search failure and continue later windows without an incumbent, rather than
aborting the whole experiment. Syntax validation and a 5-expansion smoke run
confirmed the A-B-B-A record shape and exactness gate; the smoke run did not
exercise the dead-end recovery branch. A complete rerun is still needed before
drawing an A/B conclusion. The raw first-arm and failed-stage records remain
append-only in
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).

## 2026-12-01 quest-start objective-location A-B-B-A

Ran from 11:13:43 to 11:18:09 JST on base revision
`e066abf88a84e8ffe4d435934ce8a200fadbef99`; the worktree was dirty. The
quest-start implementation was uncommitted on that base; there is no separate
changed commit to identify.
benchmark alternated dynamic objective-point selection with fixed selection
from each quest's own start locations. Both used the same `lvl1human` fixture,
one-level all-task window, zero near-term focus, `taskAndTravel`, depth-first
and nearest-first ordering, no greedy seed, no DFS-frame reuse, and 200,000
expansions. Quest-start positions were present in both arms; only the
objective-location policy differed.

```powershell
lua tests\benchmark_search_heuristics.lua objective-location 4 "" 200000
```

| Run | Policy | Search / build | Best cost | Stops | Best expansion | Improvements | Result |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | --- |
| 1 | Dynamic | 67.837 / 68.030 s | 9,289.081 s | 44 | 197,807 | 43 | `bestFound`, not exact |
| 2 | Quest start | 70.706 / 70.882 s | 9,584.092 s | 44 | 44,375 | 14 | `bestFound`, not exact |
| 3 | Quest start | 71.230 / 71.389 s | 9,584.092 s | 44 | 44,375 | 14 | `bestFound`, not exact |
| 4 | Dynamic | 67.314 / 67.470 s | 9,289.081 s | 44 | 197,807 | 43 | `bestFound`, not exact |

Mean search time was 67.576 s dynamic versus 70.968 s quest-start, about 5.0%
slower; mean build time was 67.750 s versus 71.136 s, also about 5.0% slower.
The best quest-start route cost 295.011 s (3.2%) more than the dynamic route;
both contained 44 stops, but the selected objective points and route ordering
differed. This is a route-quality tradeoff as well as a timing comparison, not
a like-for-like speed-only result. All runs used the full 200,000-expansion
budget and remain non-exact; neither result proves optimality.

The raw records were appended to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).

## 2026-11-30 rolling quest-pickup window A-B-B-A

Ran from 18:15 to 18:46 JST on base revision `fa8f277`; the worktree was dirty.
The tested implementation uses a two-level pickup window and advances based on
the lowest quest level with incomplete quests that are currently available or
active. Unavailable lower-level quests do not hold the window closed; if one
becomes available later, it can become the frontier. This behavior was chosen
after a stricter exploratory version dead-ended after 55 expansions. That
failed attempt's baseline result and error record remain in the append-only
history file.

The successful run used the `lvl1human` fixture, quest levels 1–10, source
horizon 9, zero near-term focus, `taskAndTravel`, depth-first/nearest ordering,
no greedy seed, no DFS frame reuse, and a 200,000-expansion limit:

```powershell
lua tests\benchmark_search_heuristics.lua pickup-window "" "tests\benchmark_search_heuristics_history.jsonl" 200000 2
```

| Run | Gate | Search / build | First route cost; expansion / time | Best cost | Stops | Best expansion / time | Improvements |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Off | 238.883 / 241.400 s | 54,111.135; 526 / 5.195 s | 52,592.944 s | 507 | 176,843 / 210.897 s | 27 |
| 2 | On | 262.049 / 264.527 s | 115,055.628; 488 / 2.398 s | 111,729.804 s | 454 | 168,980 / 220.122 s | 117 |
| 3 | On | 268.776 / 271.236 s | 115,055.628; 488 / 4.166 s | 111,729.804 s | 454 | 168,980 / 228.173 s | 117 |
| 4 | Off | 231.610 / 233.772 s | 54,111.135; 526 / 3.896 s | 52,592.944 s | 507 | 176,843 / 204.402 s | 27 |

All four searches reached the expansion limit (`bestFound`, `exact=false`).
Mean search time was 235.247 s with the gate off and 265.413 s with it on,
about 12.8% slower; mean build time was 237.586 s off and 267.882 s on. The
gate-on first route appeared at fewer expansions and in less elapsed time, but
its cost and task set differ from the gate-off first route.

The source filter contained the same 251 eligible quest IDs in both modes, but
dynamic discovery and the resulting route coverage differed: the off routes
had 507 stops and the on routes 454, with 355 route keys in common, 152 only
off, and 99 only on. The gate-on route's 111,729.804-second cost therefore
cannot be treated as a like-for-like quality comparison against the
52,592.944-second gate-off route. Each arm repeated its own best route exactly,
but this benchmark provides no evidence that the pickup gate improves
throughput or best-route quality. Keep it opt-in and do not infer optimality
from these budget-limited results.

The successful A-B-B-A rows were appended to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).

## 2026-11-30 rolling quest-pickup window A-B-B-A, levels 1–20

Ran from 18:50 to 19:26 JST on base revision `fa8f277`; the worktree was dirty.
This repeats the prior rolling-window experiment with a five-level pickup
window and quest candidates from level 1 through 20. The planning horizon was
raised to 19. Other settings remained matched: `lvl1human`, zero near-term
focus, `taskAndTravel`, depth-first/nearest ordering, no greedy seed, no
DFS-frame reuse, and 200,000 expansions per run.

```powershell
lua tests\benchmark_search_heuristics.lua pickup-window "" "tests\benchmark_search_heuristics_history.jsonl" 200000 5 1,20
```

| Run | Gate | Search / build | First route cost; expansion / time | Best cost | Stops | Best expansion / time | Improvements |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Off | 326.331 / 333.212 s | 16,492,674,670,136; 1,371 / 18.398 s | 16,492,674,633,873 s | 1,373 | 165,524 / 277.598 s | 10 |
| 2 | On | 695.956 / 703.659 s | 263,882,790,895,750; 1,351 / 12.241 s | 263,882,790,887,980 s | 1,353 | 110,973 / 355.902 s | 16 |
| 3 | On | 739.104 / 746.421 s | 263,882,790,895,750; 1,351 / 20.284 s | 263,882,790,887,980 s | 1,353 | 110,973 / 406.404 s | 16 |
| 4 | Off | 346.514 / 353.865 s | 16,492,674,670,136; 1,371 / 17.904 s | 16,492,674,633,873 s | 1,373 | 165,524 / 289.087 s | 10 |

All four searches reached the expansion limit (`bestFound`, `exact=false`).
Mean search time was 336.423 s gate-off versus 717.530 s gate-on, a 113.3%
increase; mean build time was 343.538 s off versus 725.040 s on. The off runs
found their best route at 165,524 expansions and the on runs at 110,973, but
the on runs took longer in wall time. Each setting reproduced its own route
keys across both samples.

The source filter contained the same 554 eligible quest IDs in both settings.
Dynamic discovery yielded 1,238 stops off and 1,235 on; the best routes had
1,345 route keys in common, with 28 only off and 8 only on. A 1,400-expansion
first-route audit then traced the huge costs to task-time estimates, not travel:
the off route totaled about 197,880 travel seconds but 1.649e13 task seconds;
the on route totaled about 179,981 travel seconds but 2.639e14 task seconds.

The largest contributor was quest 98067, “Eyes of the Sentinels.” Its kill
objectives require one mob each and resolve to NPCs 270419–270421 at levels
60–60. The planner simulated those objectives at player level 24 with the gate
off and level 20 with the gate on. Under the default `normal` combat-difficulty
mode in [`RouteSettings.lua`](../core/RouteSettings.lua),
`MOB_LEVEL_TIME_DOUBLING_INTERVAL` is 1 in
[`QuestXPProjection.lua`](../core/QuestXPProjection.lua). The task estimator
therefore applies `60 seconds * 2^(mobLevel - playerLevel)` per kill:
4,123,168,604,160 seconds at player level 24, and 65,970,697,666,560 seconds
at level 20. Four such objectives account for nearly the entire route cost.
The four-level difference between the simulated player levels multiplies each
task estimate by 16.

This identifies the cause: the normal combat-time curve doubles for every
level a mob is above the player, with no upper cap. That extrapolation becomes
astronomical for level-60 targets even though their quest is in this 1–20
candidate workload. The benchmark's route costs are therefore not realistic
quality measures, and the gate-on/off cost comparison is not useful. The
separate search-time result still shows the gate-on runs slower on this
workload, but these runs do not establish that the gate itself caused the
difference independently of the cost model. The five-level gate showed no
throughput benefit.

The four raw JSONL results were appended to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).

### Correction: quest-credit objective records are not combat targets

The level-60 IDs above were not verified hostile creatures. The installed
QuestieDB catalog gives quest 98067 the objective text “Place Sentinel Owls…”
and four `Type=monster` rows, IDs 270418–270421. Each NPC record is named
“Credit” and has factionID 0; their stored coordinates correspond to the quest's
placement locations. The previous audit mistook these location/credit records
for mobs to fight, so its combat-time breakdown and the route-cost comparison
are invalid as route-quality evidence. Search elapsed times remain observations
of those runs, but they do not establish planner performance under a valid cost
model.

`QuestieSources.MobExperienceInfo` now excludes generic “Credit” records from
combat estimates and requires a hostile-to-player faction record for kill
objectives. Item-drop lookup remains unchanged. If all objective IDs are
placeholders or non-hostile, the planner receives no mob target and does not
apply the player-vs-mob-level multiplier. This is based on the installed
QuestieDB catalog; it is not a claim about a live client's current NPC
behavior. A direct post-fix projection for one of these objectives at player
level 24 now estimates the one required action at the 60-second baseline rather
than 4,123,168,604,160 seconds.

## 2026-11-30 five-level pickup window vs all levels 1–10

Ran from 19:58:10 to 20:16:55 JST on base revision `fa8f277`; the worktree was
dirty. This A-B-B-A run used the corrected hostile-target cost model. Both
settings used the `lvl1human` fixture, quest levels 1–10, source horizon 9,
zero near-term focus, `taskAndTravel`, depth-first/nearest ordering, no greedy
seed, no DFS-frame reuse, and 200,000 expansions per run. Gate off makes the
level 1–10 pickups available together; gate on uses a five-level rolling
pickup window.

```powershell
lua tests\benchmark_search_heuristics.lua pickup-window "" "tests\benchmark_search_heuristics_history.jsonl" 200000 5 1,10
```

| Run | Gate | Search / build | First route cost; expansion / time | Best cost | Stops | Best expansion / time | Improvements |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | Off | 374.934 / 377.574 s | 68,344.070; 584 / 6.073 s | 63,205.311 s | 534 | 190,563 / 358.371 s | 57 |
| 2 | On | 174.717 / 177.125 s | 62,949.165; 573 / 3.786 s | 61,203.268 s | 545 | 152,632 / 126.290 s | 65 |
| 3 | On | 177.174 / 179.626 s | 62,949.165; 573 / 3.656 s | 61,203.268 s | 545 | 152,632 / 122.829 s | 65 |
| 4 | Off | 338.995 / 342.103 s | 68,344.070; 584 / 4.422 s | 63,205.311 s | 534 | 190,563 / 315.330 s | 57 |

All four searches reached the expansion limit (`bestFound`, `exact=false`).
Mean search time was 356.965 s gate-off versus 175.946 s gate-on, about 50.7%
lower; mean build time was 359.839 s off versus 178.376 s on, about 50.4%
lower. Each arm reproduced its route keys across both samples. The best
gate-on route used 545 stops versus 534 off; 471 route keys were shared, with
63 off-only and 74 on-only. The best costs and task coverage therefore are not
like-for-like route-quality measures, and neither incumbent proves optimality.
By quest turn-in, the all-at-once routes completed 190 quests and the windowed
routes 194. They shared 165 completed quest IDs; 25 were all-at-once-only and
29 were window-only. Each route also accepted quests it had not turned in when
the expansion budget ended (13 off, 7 on). The benchmark found 251 eligible
quests in both settings.

The four raw JSONL records were appended to
[`benchmark_search_heuristics_history.jsonl`](./benchmark_search_heuristics_history.jsonl).
