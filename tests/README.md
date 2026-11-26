# ToDoTracker automated tests

## Run

From the `ToDoTracker` repository root, run the standard FakeWoW/Lua suite
directly with the installed Lua 5.1 interpreter:

```powershell
lua tests\run_lua.lua
```

To run one Lua test by its exact registered name:

```powershell
lua tests\run_lua.lua "action provider exposes one fake quest action at each stage"
```

Each `PASS`/`FAIL` line ends with its elapsed time when a test takes at least
one second, so slow tests are easy to spot.

Route tests that only need a valid route, its dependencies, or its first greedy
branch pass `firstSolutionOnly = true` to `build_plan`. The search stops at its
first verified route and reports `summary.goalSearch.firstSolutionOnly`. Only
`Lua plan job builds a level-two plan with progress updates` runs a full
branch-and-bound search. It checks streamed incumbents and exact completion,
which give the timing between the first and optimal solutions. Dead-path checks
such as missing keys and dependency cycles use the static
`GoalQuestDiscovery.ReachableRouteKeys` check and do not need a search.

The `running search reconciles expected progress and compares character signals`
test covers live route replay during quest progress, inventory increases and
decreases, both bank-transfer event orders, spell and movement changes, world
entry, and deferred flight-master snapshots during search. The loaded-quest
acceptance test checks that search continues without recollecting sources.
The early simulated-prefix test checks that search publishes a usable first
action before reaching the configured partial-route interval, then continues.
`abandon suggestions are not assumed; a confirmed abandon updates Target Goals`
covers planning with held quests, then the abandon-and-reaccept workflow.
`task edges preserve location-free actions and report missing locations` checks
that restored routes can display location-free tasks without calling the travel
model with missing points; genuinely missing locations remain unavailable.
Quest-event tests cover changes coalesced into a general log update. Planner
tests cover pickup and spell-dependent availability, and conservative item
consumption at hand-in. Shared item requirements are counted separately even
when collected before either quest is accepted; a route is partial if already
complete quests share too few items and no collection task remains.

Fully precollectable quests that start and end at the same giver wait until
their objectives are met, then pickup and hand-in form one search choice.
Both steps remain in the playable route, with their own costs and normal
quest-log capacity checks. This applies with task grouping off as well as on;
different-giver, mixed-objective and unmapped quests retain separate stages.
True hand-in-only quests (repeatable same-giver quests and library books)
omit pickup; route input assembly drops the pickups they replace. The
same-giver planner regression covers adjacency, replay, inventory, capacity,
depth and candidate previews; the real Pearl Diving (705) case checks
database-backed pairing.

**Fast quest-task regressions.**
`tests\quest_task_spec.lua` seeds a saved state and runs the build's own
quest pickup, future-stage and route-input collection for only the listed
quest IDs, then asserts on the resulting tasks. The full suite gives these cases
and the offline-service specs one shared planner runtime, so QuestieDB/MapWise
load once. QuestieDB decodes only the records a case reads, and MapWise's
whole-database catalogue is built only if something reads it (see
`offline\mapwise_catalogue.lua`), so a `--quest-tasks` run takes about 2
seconds of loading plus a few seconds per case. Add a case there when a quest resolves to the wrong tasks. Run all
cases, or only those covering given quest IDs:

```powershell
lua tests\run_lua.lua --quest-tasks
lua tests\run_lua.lua --quest-tasks 78127 705
```

Current cases: library book 78127 (no pickup; book looted, hand-in replayed
through the simulator), 79951/79953 in their saved state, every book hand-in
quest in `lvl1human`, same-giver pairing for 705, objective-less library
milestone quests (78150, 79536, 82208, 97286) that get no pickup or hand-in,
and quest 249, which has the
book data shape without book evidence and so is not a book hand-in. Ira's
Dagger (96137) checks that a dropped start item takes precedence over the
extra NPC starter listed beside it. Book quest 79096 checks that an object
place takes the level of the strongest hostile NPC within the danger radius
(Karos Razok, 55), for its planning horizon and time cost. The
default full run includes them.

For fast planner checks, these focused tests use synthetic starting states and
fake quest/task candidates without loading QuestieDB:

```powershell
lua tests\run_lua.lua "bounded goal search finds the cheapest feasible quest sequence"
lua tests\run_lua.lua "all-task search batches town quests around unlocked chain stages"
lua tests\run_lua.lua "goal-directed search reranks actions from the current point"
lua tests\run_lua.lua "goal search handles more than 96 candidate tasks exactly"
lua tests\run_lua.lua "all-task search adds a safe remaining-travel lower bound"
lua tests\run_lua.lua "all-task travel bounds yield during large location comparisons"
lua tests\run_lua.lua "level-goal search prunes branches by remaining-XP lower bound"
lua tests\run_lua.lua "goal search ranks candidates once per shared travel context"
lua tests\run_lua.lua "shared route optimizer orders quest prerequisites without a client"
lua tests\run_lua.lua "shared route inputs keep enabled tasks and report missing source data"
lua tests\run_lua.lua "shared quest collector links future objectives and hand-in without a client"
lua tests\run_lua.lua "projected quest discovery keeps a fixed planning window and fresh build state"
lua tests\run_lua.lua "world geometry and candidate points need no client context"
lua tests\run_lua.lua "travel models isolate explicit character snapshots without client globals"
lua tests\run_lua.lua "all-task nearest-action ordering improves the early incumbent"
```

The search-order comparison contrasts input ordering with nearest-action
ordering for the same all-task quest scenario. It reports first-route quality,
exact route cost, expansions, and runs 100 warm timing trials. Timing
collection is opt-in through `searchTimingClock`; normal planner runs do not
invoke the clock.

Kill and collect task durations use the midpoint of the selected target's
level range. The current estimate doubles for each mob level above the
simulated player level, halves for each level below, and bottoms out at one
quarter for much lower-level mobs.
Collection estimates use the selected mob's QuestieDB drop rate when known,
and otherwise retain the one-activity-per-item fallback. The selected-source
goal-search test and real Goretusk objective candidate test cover this behavior.
The planner re-estimates task time at each simulated level; travel cost remains
separate. This multiplier is a provisional planning assumption, not a
live-measured duration curve. Quest-level and Elite-level differences do not
block simulated actions; actual `requiredPlayerLevel` requirements remain
enforced.

The town-chain scenario models two follow-up quests unlocked by hand-ins plus
two town quests whose objectives share those chain locations. All stages are
required tasks; follow-up pickups and their tasks are present but availability-
gated until the prerequisite hand-in. The test checks the known-optimal travel
path and records the first and first-optimal solutions. Candidate ordering is a
search heuristic; quest-chain availability remains an exact state transition,
and the travel-time function remains solely responsible for route cost. The
in-game and offline planners can compare nearest/input ordering, greedy
seeding, and a configurable delay penalty for ready quests left unhanded by a
candidate; these change ranking only, not estimated route time. A nonzero
minimum-improvement threshold is approximate and is not reported as an
optimality proof. A separate small goal-directed test protects current-point
candidate ranking for reach-level searches.

The hotspot benchmark tests an opt-in ranking heuristic that precomputes
same-continent task-point neighbors within 200 yards. It adds a configurable
seconds-per-neighbor penalty, so isolated actions are ranked before dense
clusters; the intended effect is to finish outliers first and then clear a
nearby cluster in one visit. It does not change route cost or task eligibility:

```powershell
lua tests\benchmark_search_heuristics.lua hotspot
lua tests\benchmark_search_heuristics.lua hotspot 1 "" 10000 0,15,30,60
```

The hotspot count uses straight-line world yards, not a walking-network route,
and does not merge multiple actions into one action. It is an experiment only;
nearest-first remains the default.

The objective-cluster benchmark compares the nearest-first baseline with
`taskGrouping = "objectives"` at the same fixed expansion budget:

```powershell
lua tests\benchmark_search_heuristics.lua objectives 2 "" 10000
lua tests\benchmark_search_heuristics.lua objectives 2 "" 20000
lua tests\benchmark_search_heuristics.lua objectives 2 "" 30000
```

It measures the best complete route found within the budget for each grouping
mode. Objective-only ranking estimates the full entry-plus-cluster cost, using
the shortest internal order for groups of up to ten objectives; execution still
uses the atomic grouped branch. It excludes objectives more than five quest
levels above the simulated player level, so nearby high-level chain objectives
do not delay the current-level cluster.

The `travel` benchmark mode repeats the off/objectives comparison with every
task duration forced to zero in the benchmark cost model. This changes neither
live route timing nor action eligibility; it isolates whether the grouping
heuristic is useful when route selection considers travel only.

The earlier heuristic modes can use the same diagnostic cost model by adding
`travel` as the final argument. For example:

```powershell
lua tests\benchmark_search_heuristics.lua penalty 6 "" 10000 "0,5,10,15,20,25" travel
lua tests\benchmark_search_heuristics.lua ttc 2 "" 10000 travel
lua tests\benchmark_search_heuristics.lua lookahead 2 "" 10000 travel
lua tests\benchmark_search_heuristics.lua hotspot 4 "" 10000 "0,15,30,60" travel
```

These runs retain the normal quest-level restrictions and all other action
eligibility rules; only estimated task duration is replaced with zero.

The memo-cap benchmark compares 10,000, 50,000, and 100,000 memoized-state
limits on the level-one fixture with mob-drop and PvP quests off and class
skills on, using the same expansion budget. It records memo resets, memo and
lower-bound prunes, bound gaps, route cost, and elapsed time:

```powershell
lua tests\benchmark_search_heuristics.lua memo
```

`tests/route_search_comparison.lua` captures incumbent paths and applicable
action-order events, then prints a reusable side-by-side path and split report
for these synthetic search scenarios.

`automatic optimization pauses once and resumes the retained goal search`
uses the real planner inside the live build coroutine. It checks first-complete
route publication, no pause for partial routes, retained search state, resumed
improvement and proof, live checkbox changes, and exclusion of paused time from
the search budget. The Target Goals UI test checks the Route-tab checkbox and
changes without source reload or cancellation, including the task-source tabs.
A real offline build
checks that the in-game scheduling preference does not stall headless planning.

The geometry boundary test loads a separate namespace without client ports or
map APIs. XP-grind action tests likewise provide resolved enemy points without
a source/client adapter. Source tests separately verify map conversion and
preservation of cached enemy definitions. Travel-model tests reject ambient
client/catalog/UI reads, require explicit input snapshots, and check that
characters with different factions or discovered flights cannot contaminate
each other through a shared cache. Adapter tests check that capture reads the
cached transport catalog rather than rescanning MapWise and respects an
explicit projected flight profile. Cross-continent transport coverage remains.
World-context tests also cover a clearly marked approximate dungeon-entrance
route origin when the client cannot provide an in-instance player position.
Travel preflight tests cover disconnected and missing walking data, transport,
alternate locations, Hearthstone, projected flight discovery, and tasks added
during search. The real-data Zephras test checks the observed world coordinates, a quest's
estimated approach to the recorded road network, and a bounded route build.
The mainland preflight test covers the reported Loch Modan and Arathi quest
locations connected via reviewed-road bridges with estimated approaches.
The real quest 2398 test checks that a hand-in whose finisher is inside a
dungeon gets an "Enter <dungeon>" step that the hand-in requires. Dungeon
traversal is charged on an explicit exit, not the entry. OneForAll's quest
mapping is preferred; otherwise the step uses QuestieDB's entrance under a
`questie:<dungeonID>` key. Pickups work the same way when
the starter, or the mob dropping the starter item, is inside a dungeon (for
example The Unsent Letter, 373, from VanCleef): the pickup requires the
dungeon's entry step, so it is planned during the dungeon visit.
Quest 704 also exercises acceptance with both objective and hand-in sources
enabled: it must produce one hand-in at Prospector Ironband, without a
duplicate unmapped hand-in, both before and after the objectives are complete.

The default Lua run includes the unit, FakeQuestie, real QuestieDB, and offline
service integration tests. Use `--unit-only` to skip tests that load the
installed QuestieDB and MapWise data:

```powershell
lua tests\run_lua.lua --unit-only
```

For the browser's coordinate presentation checks, use Node.js (no npm packages):

```powershell
node tests\offline_web_ui_spec.js
node tests\world_map_spec.js
node tests\optimizer_visualizer_spec.js
```

The world-map tests cover state-independent quest pickup, turn-in, item-source
and event locations and their provenance, level and per-location pickup-source
filtering, API validation, zone and marker hover, map marker selection,
walking-network projection, line hover and overlay interaction, completion-time
colors and walking/activity breakdowns, selected mob drop rates, unknown-rate
fallbacks and vendor purchases, grouped NPC/enemy/object details, associated
item and quest ordering, duplicate markers and container provenance,
hovered quest and linked-chain arrows, including out-of-range branches, cycles,
excluded and unmapped stages, shared chain colors, static hidden/repeatable/PvP
exclusions, and real QuestieDB quests against the installed MapWise geometry.

The offline web UI test also checks that reach-level mode hides manual task
filters, sends every source as enabled, and automatically scopes quest data
through its target level, while returning to all-tasks mode restores the
saved filter selections.

This executes the actual page script with a small DOM fake and checks state
summaries, candidate destinations, action tooltips, and manual/optimized route
locations. It distinguishes normalized UI-map percentages from raw world
coordinates and covers missing locations. It also exercises source-filter
initialization, clearing stale actions, and the actual discovery, candidate,
action-application, and optimization request paths. Source choices must reach
planner settings, including the addon's top-level dungeon flag. It does not
start a server or replace live-browser validation.
The optimizer visualizer test exercises live event playback, time-scaled edges
and unknown-time traces, branch rendering, trace export, fitting deep graphs,
zooming while following or using a manual view, and optimizer map projection,
retained candidate locations, route colors, incomplete locations, Hearthstone,
task-type colors, overlapping marker details, multiple continent panels and
schematic connections, hover, and trace replay, without
starting a server. Service and mocked-server
tests also cover map snapshots and the map endpoint during planning.
Manual candidate stepping replays the original search state plus its selected
route-key/travel prefix, preserving the optimizer's branch order. A real-data
regression walks the first all-task branch to completion without backtracking.

For the uncapped first-solution versus proven-optimum benchmark:

```powershell
lua tests\benchmark_optimal.lua baseline
lua tests\benchmark_optimal.lua change-description
```

This uses the fixed `tests\benchmark_lvl1human.txt` level-1 human warrior
snapshot, all selected quest tasks, a level-2 quest-level ceiling (one above
the starting level), mob-drop and PvP quests off, class skills on, and dungeon,
book, and flight tasks off. Task grouping is off. It uses depth-first search
with no expansion or depth limit. The `planned` record reports the loaded task
stops, distinct quest IDs, and class-skill count. The benchmark rejects
discovered quests above the ceiling rather than silently including out-of-window
prerequisites. An exact result is still conditional on the planner's modeled
tasks, travel and estimates.

Each run appends JSON lines to `tests\benchmark_history.jsonl` by default;
an optional second argument selects another history file. A `started` record
identifies the label, Git revision, source and fixture checksums, settings,
and QuestieDB/MapWise TOC checksums. Every improving solution is flushed as it
is found, with expanded states, estimated route seconds, and search elapsed
seconds (`os.clock` on the supported Windows Lua build), plus route keys for
that incumbent so the solution progression can be inspected.
The `finished` record identifies the first solution, best solution, first
optimal solution and proof point. The latter two appear only if optimality
was actually proved. An `interrupted` record marks an invalid or stopped run;
a run without `finished` is still running or was interrupted, not proved.
Compare only runs with the same fixture, settings and
external data; TOC checksums do not fingerprint all external database content.
Elapsed timings vary with hardware and load, so compare expanded states and route
quality as well. This search can take a very long time.

To capture and stop at the first partial path reaching a chosen depth, pass a
third argument after the history path:

```powershell
lua tests\benchmark_optimal.lua depth24-sample tests\depth24-sample.jsonl 24
```

This diagnostic records the path prefix and next candidate task as
`depth_sample`; it cancels at the first candidate after that prefix and does
not search for or prove an optimal route. It shows the first branch reaching
that depth, not a reconstruction of a later branch from an earlier long-running
search.

To compare search heuristics on the same level-1 Human Warrior state:

```powershell
lua tests\benchmark_search_heuristics.lua first
lua tests\benchmark_search_heuristics.lua budget
```

Each run compares nearest versus input ordering, depth-first/A*/Dijkstra,
greedy seeding where applicable, ready-quest delay penalty off/on, and
minimum-improvement thresholds of 0 or 60 seconds. `first` stops at the first
complete route. `budget` allows 10,000 expanded states per configuration and
records both the first route and the best route found within that budget; the
budget includes greedy-seed work. If the search exhausts before the cap, its
optimality status is reported separately. An optional run limit and history
path let you smoke-test or retain separate comparisons. The expansion budget
can also be overridden as the fourth argument.

To isolate the minimum-improvement pruning threshold, use `prune`:

```powershell
lua tests\benchmark_search_heuristics.lua prune
```

This holds depth-first nearest-first ordering, grouping off, and greedy seeding
off while comparing 0, 60, 300, and 600 seconds of minimum improvement at the
same expansion budget. The threshold is an allowed route-quality gap against
the current incumbent, not a wall-clock limit; nonzero results are not proofs
of optimality. This fixed level-one fixture is a smoke comparison, not a
representative measure of the larger searches that revisit local areas.

To compare only hand-in penalty percentages with the current best configuration
(depth-first, nearest-first, no greedy seed, and no improvement threshold), use
`penalty`. The default sweep is 0%, 5%, 10%, 15%, 20%, and 25%; pass a
comma-separated percentage list as the fifth argument to customize it:

```powershell
lua tests\benchmark_search_heuristics.lua penalty
lua tests\benchmark_search_heuristics.lua penalty 6 tests\penalty_history.jsonl 10000 0,5,10,15,20,25
```

Penalty mode measures only the best complete route found within the expansion
budget (`bestWithinBudget`); it does not rank configurations by first-route
time or first-route quality.

To compare the current nearest-action ordering with the opt-in quest TTC
ordering, use `ttc`. The TTC mode estimates pickup, all pending objectives,
and hand-in as one quest-completion tail, then compares only the best route
found within 10,000 expansions:

```powershell
lua tests\benchmark_search_heuristics.lua ttc
```

To compare nearest-first with the global remaining-location lookahead
ordering, use `lookahead`:

```powershell
lua tests\benchmark_search_heuristics.lua lookahead
```

For the longer real-data level-one-to-three split investigation, run the
first-solution pass and then the unbounded proof pass:

```powershell
lua tests\benchmark_level3.lua level3-first first
lua tests\benchmark_level3.lua level3-optimal optimal
```

This uses the same real `lvl1human` Human Warrior export, but permits quest
levels through 3. It records route keys for each improving solution and the
first divergence between the first and proven-optimal routes. The search is
ungrouped and has no expansion or depth limit; the optimal pass may take a
long time.

For a repeatable planner benchmark with installed QuestieDB and MapWise:

```powershell
lua tests\benchmark_goal_search.lua 10000 3
lua tests\run_lua.lua "all-task search proves a route without repeatedly spending the hearthstone"
```

The benchmark runs the `lvl1human` level-two and all-selected-tasks targets
with a one-level planning window. Its arguments are the expansion cap and
the number of warm-runtime trials. An optional third argument selects
`depthFirst`, `aStar`, or `dijkstra` ordering for the all-task search; an
optional fourth argument caps its queued states; an optional fifth selects
task grouping (`replace`, `objectives`, or `off`; `objectives` is the planner
default). Reach-level searches remain
depth-first. Compare search time, queue size, expansion count, best route cost,
and status together: a capped `bestFound` run is not an optimality proof. The
focused Lua test checks that best-first modes prove the same exact small-case
route and report queue-limit interruptions. These modes are diagnostic only;
the measured `lvl1human` case currently favors depth-first search, so it remains
the production default.

The Deadmines benchmark compares route quality for `lvl1human` at a fixed
search-node budget:

```powershell
lua tests\benchmark_deadmines.lua [expansions=2000] [cpuBudgetSeconds=120]
```

It runs two goals, each stopped after the same number of expanded nodes,
and reports nodes and CPU time (which is noisy) for the first and best
routes:
- **level**: reach level 23 with a one-level horizon. Skipping The Deadmines
  is fine; the score is the best route's estimated seconds.
- **all**: every task within a 22-level horizon. The best route must turn in
  all seven Deadmines quests; the score is its estimated seconds.

Deadmines entries are reported for both. It passes (exit code 0) when both
searches find a route and the all-tasks route completes The Deadmines. Setup
(about 25 seconds) is not counted. With 200 yd area sweeps and 2000 nodes the
best costs were 103,796 (level, about 34 s) and 210,736 (all, about 10 s),
against 113,246 and 226,321 for the previous per-kind 300 yd bundles.

Travel-time route ordering also runs a dependency-aware exact
stop-order search for routes of at most 12 located stops, capped at 100,000
search states. It minimizes travel time over the current stop locations; XP
objectives, unlocated stops, larger routes, and state-cap exhaustion retain
the existing greedy plus dependency-safe 2-opt path. The exact-order regression
checks a nontrivial Euclidean route and groups dungeon objectives after their
entry without revisiting that location.

For a single reach-level goal, the search reuses goal evaluations at the
same projected level. XP and quest state still drive simulation, and the
evaluation cache does not change how search states are memoized.

To run one test by its exact registered name, pass the name directly or use
`--lua-test`:

```powershell
lua tests\run_lua.lua "action provider exposes one fake quest action at each stage"
lua tests\run_lua.lua --lua-test "Lua service exposes quest objective after accepting its quest"
```

A name filter skips registering the real-data suite unless the name starts
with `Real quest data: ` or `Real flight data: ` (quest-task cases excepted),
since that suite builds its environment while registering. A filtered offline
or quest-task test then pays only the planner runtime's load (about 2 seconds).

The `lvl1human` offline-service regressions use the saved game-shaped state
and installed QuestieDB data. The live-coordinate regression verifies the
user-confirmed Forever map-1429 point for Deputy Willem (north/west world
ordering), that his quest ranks nearest, and that quest 179 remains at least
15 minutes away without changing the exported character position. The stepping
regression accepts quest 33 and checks that its mapped
objective becomes an available candidate. The integration suite also checks
the mapping preflight and a level-2 planner search starting just below level 2;
it does not run the prohibitively broad all-tasks search.

```powershell
lua tests\run_lua.lua --lua-test "Lua service exposes quest objective after accepting its quest"
```

Tests initialize their own state with the shared Lua fixtures:

```lua
local fixture = testStates.load_default_human_paladin_state()
local namedFixture = testStates.load_state("wont_finish_build_issue")
```

Named exports are read from `offline/states.json`; each loader call returns
a fresh FakeWoW client and hydrated planner state. To make an additional
in-game FakeWoW state export available to its focused test, save the copied
`TTFW2:` string to a text file and pass its path. Older `TTFW1:` exports remain
readable; their captured world coordinates are migrated to the explicit
`worldPosition` field:

```powershell
lua tests\run_lua.lua --fakewow-state tests\fixtures\character_state.txt
```

The goal tests also print a level-1-to-level-3 planning witness. It starts with
a fresh Human Paladin state, XP and an Elwynn position, then uses a small
synthetic quest set to verify that the planner selects the first quest, unlocks
another after leveling to 2, and reaches level 3. This exercises goal search
and XP simulation; it is not a test of real Questie quest coverage or task
mapping.

When QuestieDB XP data or an individual quest XP record is unavailable, route
projection assumes 0 XP and labels that assumption in task details. Malformed
XP records remain errors. Quests with no objective entries are marked ready to
turn in after acceptance; no placeholder objective task is created.

The supplied-export test verifies the export and exposes its fake client as
`ToDo.FakeWoWState.OfflineTestClient`. In-game state exports contain character
state and current XP, not planner settings, so the same starting state can be
tested with different planner configurations. WoW map coordinates and
MapWise route-world coordinates remain separate; character name, realm, and
GUID are excluded. The codec continues to accept older or explicitly supplied
FakeWoW states that include `plannerSettings`.

The real-data harness uses the fake WoW client with the installed QuestieDB and
MapWise addon files and data from sibling addon folders; it does not mock either
data provider. Quest state and map markers come from WoW APIs, while the shared
QuestieDB task catalog supplies quest objectives, indexed hidden-objective
locations, and NPC/item candidates. MapWise is not used to resolve quest
definitions or locations; it remains available for transport and walking-route
assistance. When Polestar and Polestar_QuestDB are installed beside ToDoTracker,
the harness loads them through `offline/polestar_questdb.lua` as the
quest-data fallback; otherwise the Polestar real-data test is reported as
skipped. That coverage checks quest 714's Gyrochronatom, whose only located
source is Polestar's Compact Harvest Reaper. The quest 2459 (Tallonkai's
Jewel) unresolved-objective test disables Polestar so the missing location
stays visible instead of borrowing another objective's location. The harness covers quest 1382's QuestieDB mob fallback, quest 96771's
native WoW quest-map marker fallback when no applicable QuestieDB coordinates exist,
and quest 92066's clearly labeled hand-in-location fallback when its Totem of Ursoc
objective has no coordinates. It also covers
quest 2398's QuestieDB finisher fallback to Uldaman's known entrances, and
quest 1022's objective-to-turn-in transition on confirmed completion. The
Quest 705 regression uses this same runtime and real data to verify that its
pre-acceptance Blue Pearl objective is simulated as bag acquisition and seeds
objective progress when the quest is accepted. Quest 338 also verifies that
chapter items rewarded by child quests expand to their actual page objectives
instead of appearing as unmapped item drops.
Quest 348 verifies that its repeatable child quest 349 is discovered from
QuestieDB parent/child metadata and that the child's mapped hand-in precedes the
parent's objectives.
Quest 1175 verifies that mob XP uses its 10/10/6 required kill counts from
QuestieDB objective text rather than the icon slots in the raw objective tuples.
Quest 94316 verifies that accepting a previously unplanned, item-started quest
resolves its mapped item objective without requesting plans for unrelated quests,
and that item-source preferences persist while the nearest permitted source is
the only one shown.
The level-goal regression starts a Human Paladin at level 1, creates a level-4
goal, and discovers eligible real QuestieDB quests as the simulated character
levels up. It replays each acceptance, objective, and turn-in action using real
Quest XP and finisher data, then verifies that the character reaches level 4
with no remaining plan steps.

The separate FakeQuestie harness uses the same FakeWoW client and production
Questie ports with an in-memory Questie/LibQuestieDB provider. Define quest,
NPC, item, object, support, or runtime-module records in
`tests/fake_questie_test_suite.lua`; the fake loader exposes them through the
same `ImportModule`, `Quest.GetAllIds`/`GetAll`, and NPC/support APIs consumed by
production code. Its regression verifies prerequisite-gated quest discovery,
Questie objective data, and routing every configured alternative mob spawn.
This harness does not load or query the real QuestieDB data, so synthetic cases
remain isolated from the installed addon dataset.

## Offline tools

The browser, Lua runtime, and usage instructions live in
[offline/](../offline/), outside the tests directory.

## Current regression coverage

- Candidate stepping preserves the next quest objective, reuses previews
  without exposing mutable cached transitions, and supports settings changes
  and undo by explicit export. The quest-33 sequence covers acceptance,
  objective completion, hand-in, level-2 unlocks, and undo back to level 1.
  Static item-drop definitions are reused without retaining caller mutations
  or selected source options; provider/converter changes invalidate them and
  unavailable coordinates are retried. Existing item-source tests verify
  dynamic binding/profession decisions across repeated reads.
  Transport-matrix reuse preserves travel costs
  and invalidates when movement speeds or transit costs change.
- Shared task discovery uses supplied quest, skill, and flight-path readers
  without loading the Task Explorer UI. It derives objectives from a single
  character snapshot and keeps completed quests out of the available actions.
- The WoW client boundary: live frame-based event registration, live aggregate
  bag snapshots (including reagent bags), fake-client event delivery, timer
  scheduling, combat state, and clock reads.
- Quest source modes, PvP classification, dungeon filtering, and level-gap
  boundaries, including exact threshold behavior.
- FakeWoW route planning for an available quest with an ordinary item objective:
  the missing item is routed before quest acceptance, bag snapshots satisfy the
  objective, and Quest-class items remain gated until the quest is accepted.
- Event-refresh policy for quest-log state changes (ignoring UI-only log
  updates), bag/objective changes, levels, flight-path knowledge,
  location, and hearthstone state; source-specific invalidation and cached
  route-source reuse when unrelated events arrive. Event-triggered route
  rebuilds respect the persisted Auto preference; manual builds remain available.
  See [EVENT_REFRESH.md](../EVENT_REFRESH.md) for the event-to-state-to-task map.
- A separate on-demand logger that captures bounded payloads for QuestieTrace
  events and all ToDoTracker route-refresh events, including bag, trainer, taxi,
  hearthstone, and spell-cast signals, in the ToDoTracker Events chat tab with
  `/todotracker events`; clear its in-memory buffer with
  `/todotracker events clear`. The addon does not automatically open or select
  either diagnostics tab or subscribe to raw event logging on startup. Logging
  starts only when explicitly opened; an existing Events tab alone does not
  enable it.
- Compact `/todotracker log` event traces with inferred quest/inventory actions,
  refresh sources, actual route-change results, per-source timings, and
  end-to-end build timings. Failed route-build entries include the final
  tracker status and detailed goal-search error; bag events coalesce before
  checking item-count snapshots, and no-op updates skip route hashing and UI
  refresh.
- Taxi-map interaction diagnostics go to the ToDoTracker Log (not the raw
  Events tab): the `TAXIMAP_OPENED` system argument and deferred capture
  scheduling/result. The event handler does not perform a separate node scan;
  the capture retries only when its first read finds no current master.
  When taxi map APIs need the shared vector mixin, diagnostics also record the
  `Blizzard_SharedXML` load outcome and whether `Vector2DMixin` is installed
  directly in the API caller's environment.
- The Target Goals view loads one location-resolved planner-input snapshot only
  when requested. It shows both immediately available tasks and conditional
  future tasks, with the unlocking quest identified. Changing a source filter
  reloads the snapshot; changing tabs or searching only filters its rendered
  rows. The Route tab's Build route action consumes that same snapshot instead
  of recollecting task
  sources. A changed route input, player position, or planner setting makes the
  snapshot stale; reload Target Goals before building from it. Status,
  location, progress, level, requirements, and notes have separate columns.
  The live Route tab displays the offline-tested planner configuration rather
  than exposing heuristic controls; configurable variants remain covered by
  the offline benchmark scripts.
  The Location column uses planner-usable route points, and tasks without one
  appear first so missing locations are immediately visible.
- The master catalog snapshots route-transport data without traversing the
  world-map hierarchy or querying global taxi-node maps.
- Quest availability consumers share a session-cached provider over the
  `core/QuestieData.lua` adapter; its quest ID list and individual master
  records are read once and reused. Adapter `ObjectiveData` (LibQuestieDB
  objectives in quest-log order, honoring `ObjectiveFirst`) and the QuestieDB
  task plan are cached once per quest
  and shared with Task Explorer and route collection. Quest objectives retain
  their indexed candidates, including trigger-end and hidden-objective locations;
  extra-objective mob references, NPC spawn records, and area mappings are also
  captured on first catalog request. Subsequent route collection consumes that
  snapshot without re-querying QuestieDB or using MapWise quest targets.
- Opening a flight master persists its `GetAllTaxiNodes` states and node
  metadata per character. The Flight tab shows Kalimdor and Eastern Kingdoms
  panels, with captured nodes placed on their continent and check, exclamation,
  or question-mark status icons; an unobserved continent shows a large question
  mark. Routing includes only captured unreachable nodes.
  Tests ensure MapWise/global taxi candidates cannot add rows or tasks and that
  saved positions are reused without map-wide taxi queries. A real MapWise
  network regression captures both continents from an initially empty profile,
  distinguishes new node data from status-only discovery, then runs the planner
  from an arbitrary nearby world coordinate and verifies the newly learned
  flight connection lowers the next travel leg.
- Task Explorer's map API probes are manual diagnostics only; their results do
  not feed flight-path state, candidates, or locations.
- Taxi-map capture records the current flight master itself as discovered,
  even when no destination node is reachable from it, and refreshes an open
  Task Explorer after the taxi-map state is saved.
- `GetTaxiNodesForMap.isUndiscovered` and explored-area flags are not used as
  flight-path evidence. For the tested WoW Forever client, saved
  `GetAllTaxiNodes` `Current`/`Reachable` rows mean discovered and `Unreachable`
  means undiscovered. Unknown captured rows stay visible but are not tasks.
- FakeWoW keeps the active flight-master snapshot (`taxiMasterNodes`) separate
  from map-specific `GetTaxiNodesForMap` rows (`taxiMaps`). Its
  `GetAllTaxiNodes` result is the same snapshot regardless of query map ID, and
  the fake's legacy taxi-node count/type APIs use that same snapshot. Tests
  cover changing the active master and the captured-query integration path.
  Native route-segment APIs (`GetNumRoutes`, `TaxiGetSrc/DestX/Y`, and
  `TaxiNodePosition`) use taxi-map coordinates, separate from UI-map node
  positions. Redridge fixtures cover a direct link and a five-segment route,
  including duplicate node positions and small coordinate-rounding differences.
- Projected available-quest changes after accepting/turning in a prerequisite
  quest and after leveling up; category and blacklist filters. Questie's
  runtime available-quest cache and user settings do not change the tasks.
  All mapped
  starter locations are passed to route ordering, independently of player or
  main-route location, so the optimizer can select the route's best location.
- Shared pure player-action transitions used by both the fake WoW client and
  projected route state. Tests exercise fake actions through the same reducer
  that drives optimizer projections; fake events still reach the production
  addon listener path.
- A projected-state simulator with accept/turn-in, item loot/consumption,
  level-up, movement, profession/class training, and flight-path learning
  actions. Each action emits WoW-shaped events after the projected state
  changes, then recollects tasks and reorders a route.
- Persisted all/any goal plans for reaching a level, completing a quest, or
  handing in a book count. The planner hydrates an `ActionState` from the live
  character snapshot, including quest objectives, bags, bank, flight paths,
  book counts, and XP where needed. It simulates quest acceptance/objectives/
  turn-ins, book pickup/hand-in, and level transitions in a depth-first
  branch-and-bound shortest-estimated-time search over the collected candidate
  stops, including an available Hearthstone as an optional single-use travel
  leg. Production search has no fixed depth limit; tests and other callers can
  still set the goal planner's `maxDepth` option explicitly. With
  `taskGrouping = "replace"`
  area sweeps are mandatory: from an anchor pickup, objective or hand-in, a
  sweep keeps doing the nearest eligible one of those within `areaSweepYards`
  (default 200) of the previous member and four times that of the anchor,
  standing in for the single actions it covers at one depth level.
  `taskGrouping = "objectives"` instead makes an objective anchor consume every
  eligible objective within `areaSweepYards` of that anchor, without including
  pickups or hand-ins. The result is reported as not proven optimal.
  `"off"` disables grouping. The planner and addon's Task grouping setting
  defaults to `"objectives"`. Search states are memoized by quest content,
  so transposed hand-ins reaching the same state merge. Production search publishes
  simulated partial prefixes at 50-decision intervals while continuing toward
  a complete solution. An explicit depth limit can also publish a partial.
  A dead end (no remaining task has a modelled action) fails the search with
  status `"deadEnd"`. `info.deadEnd.blockedTasks` lists each remaining task's
  reason (`GoalActionProvider.GetApplicableAction` reason codes), root causes
  first. Partial routes
  remain labeled incomplete. Complete their steps and rebuild to plan the
  remaining work. Captured completed quest objectives are normalized before
  simulation so completing the remaining objective can unlock its hand-in.
  Route replay simulates a located-elsewhere (`noLocation`) objective with its
  own targets before borrowing the previous stop's point for display, so mob
  XP matches the search. The task-to-task travel bounds behind the remaining-
  travel lower bound are built lazily, a row per task on first use, so the
  first dive does not wait on the quadratic table. Location comparisons and
  spanning-tree scans cooperate with the search work callback.
  Blocked prerequisite checks reuse unchanged per-quest snapshots, while
  completion bits and newly discovered prerequisites
  invalidate the relevant checks. `incrementalEligibility = false` disables
  this optimization for comparison; ranking still uses the current position.
  It memoizes up to 50,000 states before
  clearing the cache, which affects pruning efficiency but not completeness.
  The offline route runner uses a 10,000-expansion diagnostic
  limit and reports any incumbent as unproven rather than substituting a route.
  When available-quest tasks
  are enabled, the planner reevaluates Questie eligibility after simulated
  quest hand-ins and level-ups, adding newly eligible starters and their future
  objectives/hand-ins. Other search bounds retain a partial or complete
  incumbent when available, rather than substituting an ordered route.
  Questie `preQuestSingle` alternatives
  are searched as OR choices,
  while every `preQuestGroup` entry remains required; group prerequisites may
  also be satisfied by Questie's declared exclusive alternatives. Level goals use
  projected XP and level transitions to minimize time to the target; the
  XP-per-estimated-time objective informs the ordered route when no goal plan
  is active. Discovery is limited to newly eligible Questie quests with
  routeable starters.
- Quest availability evaluated from Questie master records, including
  alternative and grouped prerequisites, parent/next/exclusive chains,
  available-start/until gates, required level/max level, faction/race/class,
  spell, profession skill, and reputation fields. `FromPorts()` reads the
  replaceable Questie and QuestieDB ports; `Compare()` reports differences
  against a supplied live available-ID set.
- Quest 78124's Questie item-starter coordinates survive task-plan collection,
  and the book-quest filter affects only quests started by NPC 211022 or 211033.
- Quest objective completion and inventory-backed item progress; each objective's
  candidate locations are grouped within a 100-yard anchor radius.
- QuestieDB extra-objective mob references and Questie NPC spawn records supply
  target names and route points when an active objective has no routeable
  objective or tracker points; the real-data quest 1382 test disables
  `mapwise.QuestTargets` during production collection and verifies Questie's
  spawn data produces a routeable stop rather than an unmapped task. Quest 96771
  verifies that the WoW client's quest-map marker is used as the final fallback
  when no applicable database source has a location;
  quest 2398 verifies the real QuestieDB Baelog finisher spawn is routed to
  Questie's known Uldaman entrances when MapWise has no turn-in points. Quest
  338 verifies parent chapter rewards are resolved through child quest page
  drops and that an already-active chapter is not added twice. Quest 1022
  verifies an unaccepted objective plan shares stable route keys with its live
  tasks after acceptance.
- Quest-objective, quest-acceptance, quest-turn-in, item, book, skill, recipe,
  and already-planned flight-path events update existing route tasks in place;
  completed tasks are hidden and the optimizer's original ordering is
  preserved. Quest acceptance activates only its preplanned objective and
  hand-in stages, and quest completion activates an already-planned hand-in.
  FakeWoW action sequences verify acceptance, numbered objective progress,
  completion, and turn-in events reconcile only the affected quest without a
  full quest-log scan or route rebuild.
  Newly available non-flight tasks are not appended: they produce an
  actionable warning naming the unplanned task. Newly captured taxi-node IDs
  add candidate tasks and travel hubs, so they trigger a route refresh;
  status-only flight-path discovery is reconciled without a catalog rebuild.
  The no-goal route ignores the quest-log limit and warns at the first step
  that would exceed it; goal search counts every held quest and defers
  pickups until a slot is free. A future hand-in
  with unresolved prerequisites stays visible as blocked instead of becoming
  navigable.
- Quest-related task buttons resolve quest IDs for objective, available-quest,
  book-pickup, and grouped book-turn-in tasks, using the modern quest-details
  API with a quest-log selection fallback.
- Secure route targeting keeps current-task names first and includes eligible
  nearby mob and quest-NPC spawn identities from the next 10 tasks. Tests cover
  the 400-yard boundary, alternate spawns, unavailable or blocked tasks,
  object and dungeon-entrance exclusions, the macro limit, and combat deferral.
- Local world-point conversion, player location, distance, and walking-time
  estimates use WoW APIs and ToDo's route model; MapWise coordinate conversion
  is not used. MapWise route data remains available for transport edges.
- Core route optimization uses cached MapWise transport data and persisted
  flight-master knowledge; it does not call MapWise `RoutePlanner.Data()` or
  `RoutePlanner.Character()` while building the travel model. ToDo supplies
  player position and local distance/movement estimates. Greedy ordering
  cooperatively yields between bounded work slices when running in a
  route-build coroutine.
- Walking estimates in the real-data suite use the precomputed walking network:
  a Menethil Harbor to Ironforge walk costs far more than the straight line,
  uncovered or disconnected pairs have no estimate, no estimate is shorter
  than the straight line, and points on different continents have no walking
  estimate. Zephras uses estimated uncapped closest-road approaches, with
  recorded roads still required to connect. Unit specs that do not load `WalkNetwork.lua` keep
  straight-line walking.
- Quest-only drops (QuestieDB MULTI_DROP items and dropped weapons/armor without
  vendors, such as quest 719's Ryedol's Lucky Pick and Shadow Hunter Knife)
  have no Auction House option and are not precollectable; vendor-sold
  MULTI_DROP items and crafted objective gear stay precollectable.
- Localized unique-item tooltips suppress vendor, Auction House and crafting
  alternatives without blocking farming or precollection. A saved-state
  candidate sweep checks library books 79951 and 79953: neither offers a
  pickup, the book already in bags can be handed in at once, and the other
  book is collected at its catalogued location before its hand-in-only turn-in
  at the librarian. A copy of the saved state with book 215820 removed
  verifies that its Scrolls location is a future objective, including the
  route label and tooltip, and that the hand-in follows collection.
- Buying a collect objective from the Auction House costs no activity time, and
  the goal action cost picks an Auction House candidate over the travel-closest
  farm when its travel beats the farm's travel plus farming time.
- QuestieDB dungeon entrances adopt the OneForAll key when the dungeon names
  match (ignoring a leading "The"), so a quest mapped only by QuestieDB and one
  mapped by OneForAll share a single `dungeon-entry:<key>` step. Wing-split
  instances such as Scarlet Monastery keep separate QuestieDB keys.
- Dungeon work uses travel regions rather than selectable entry/exit actions.
  Entering costs 40 minutes, leaving adds no traversal cost, and a later
  re-entry costs another 40 minutes. Tests cover interior pickups, starting
  and finishing inside, repeat visits, dynamic discovery, hearthstone, replay,
  and displayed entry/exit travel guidance.
- Quest items sold only by vendors (Dry Times, 116) get vendor-category
  objective stops with no activity time, not the quest hand-in fallback.
- A travel model built inside the route-build coroutine skips work-slice yields
  when it is later reused from a quest event handler outside a coroutine.
- Flight, boat, zeppelin, and tram travel rows are reconstructed from ToDo's
  local transit graph and current player position, without consuming
  `MapWise.RouteUI:Itinerary()`; completed flight legs disappear after arrival.
- The displayed route is a typed sequence of transit and task nodes, with
  transit legs interleaved before their destination task; task rows and gap
  estimates do not display MapWise itinerary details.
- Profession cap eligibility after level changes using fake WoW and QuestieDB
  data; switching master-data endpoints invalidates source caches.
- Final route ordering changes when travel-time costs change, book turn-ins
  have no dependency on future pickups, and route refresh events arriving
  during an in-progress build survive the handoff.
- Questie player-level XP scaling and rounding, projected level-ups that reduce
  later turn-in rewards, including a nearby kill objective that would level the
  player before an already-completed level-25 quest: XP-per-time routing
  protects the higher turn-in reward, while shortest-travel mode remains
  distance-based. Mob XP from required kill objectives and mob-sourced item
  objectives uses the midpoint of Questie NPC level
  ranges and the solo normal-mob Azeroth base formula; item farming is
  projected only when the selected mob has a known Questie drop rate. That rate
  also scales its expected farming-time estimate. These estimates omit rested
  XP and server-rate modifiers. Activity-time estimates for
  dungeon/enemy/item tasks, approximate
  count fallbacks, and the optional XP-per-estimated-time route objective are
  also covered; shortest estimated travel time remains the default.
- Minimum quest XP filtering uses Questie's XP-record level when available and
  falls back to the quest's display level when the XP record is unavailable.
- Quest XP projection retains the observed 50% minimum scaling floor on WoW
  Forever while preserving the normal 60% and 80% penalties.
- The task Nav handoff selects and pins MapWise's walking route instead of
  allowing its automatic recommendation to switch to eco, flight, or mixed.

`WoW/FakeWoWClient.lua` is the single fake WoW client used by tests. Tests
simulate player actions on it; it updates fake game state and
publishes the resulting events through the same client event interface used by
the live adapter. Its API, event handling, and deterministic timer are injected
together as the `wow` client.

## Integration ports

`ToDo.Ports.Get("wow")` resolves one live WoW client unless overridden with
`ToDo.Ports.Set("wow", fakeClient)`. `ToDo.Ports.Reset()` removes overrides.
The live client wraps WoW globals and owns event subscriptions and timer
scheduling; the fake client exposes the same boundary plus simulated user
actions. The fake taxi-map APIs return copied node rows with vectorized
positions and record each call in `taxiMapApiCalls`. Lua 5.1 addon chunks use
a client-backed global environment, so bare
WoW APIs and addon globals such as `C_Map`, `C_Timer`, `MapWiseAPI`,
`QuestieLoader`, and `OneForAll` resolve through injected endpoints. The fake
client is strict: missing WoW APIs do not fall through to real client globals.

| Port | Contract exercised by tests |
|---|---|
| `wow` | WoW API functions and tables, `On`/`Off` event subscriptions, `After` timers, player state, and UI APIs |
| `questie` | `ImportModule(name)` for static policy (QuestieQuestBlacklist, QuestieDB tag corrections, DropDB) and TrackerData/Phasing/QuestXP, plus the `API` readiness surface |
| `questieDB` | LibQuestieDB quest/NPC/object/item master data, ZoneDB support data, and contract support |
| `mapwise` | Transport data; experimental refinement uses MapWise movement and walk-plan results |
| `oneForAll` | Book ownership and trainer/profession master data |

## Player actions and projected route API

- `ToDo.ActionState.Create(seed)` creates an isolated player snapshot.
- `ToDo.ActionState.Reduce(state, action)` returns a new snapshot plus
  ordered WoW-shaped event records. Supported action types are `acceptQuest`,
  `turnInQuest`, `handInBook`, `lootItem`, `consumeItem`, `setBagCount`,
  `moveToBank`, `levelUp`, `move`, `setCombat`, `train`, and `learnFlightPath`.
  The planner also uses `reserveQuestItem` internally for projected inventory.
  The fake WoW client applies these same transitions before publishing
  events.
- `ToDo.QuestAvailability.FromPorts(options)` reads master data through the
  shared `core/QuestieData.lua` adapter (the `questieDB` port plus Questie's
  static policy modules). `Evaluate(state)` returns the
  sorted eligible quest IDs, records, and exclusion reasons.
- `ToDo.GoalActionModel` simulates task effects; `ToDo.GoalActionProvider`
  evaluates state-dependent action eligibility. `ToDo.GoalActionCost` keeps
  task duration and travel-leg estimates separate, while
  `ToDo.GoalSearchOrder` orders branches without filtering them.
  `ToDo.GoalPlanner` orchestrates those components and searches
  dependency-respecting sequences; tests cover candidate eligibility, separate
  cost estimates, cooperative travel callbacks, route optimality, and candidate
  previews.
- Quest candidates use a fixed planning window through the real player's build-time
  level plus four levels by default. Newly discovered Questie quests use that same
  ceiling even after simulated level-ups. A quest above the window is kept when
  an in-window quest's chain depends on it. Quest difficulty affects estimated task
  duration rather than action eligibility; a real level-up rebuilds the plan with
  a new window.
- `ToDo.RouteSimulation.Run(initialState, actions, availabilityProvider,
  dependencies)` evaluates the initial route and then recollects/reoptimizes
  after each action by default. Incremental update callbacks can handle other
  actions, but each simulated quest hand-in always reevaluates availability,
  recollects tasks, and optimizes again so newly unlocked chain quests enter
  the route. Supply `collectTasks(state, availability)` and
  `optimize(stops, state, availability)` callbacks; the production available
  quest and book collectors accept projected-state input. The loop never
  writes to live player state or calls MapWise's visible route UI.

The test suite includes an end-to-end simulation through the production
available-quest collector, book collector, and route optimizer, plus a
projected profession trainer task and a flight-path-dependent ordering case.
It also uses the actual MapWise flight graph to exercise first-continent capture,
walking to a newly catalogued flight master, and state-dependent taxi routing.

These are component and integration-contract tests, not a full WoW UI runtime.
In-game waypoint display, secure-frame behavior, live Questie refresh timing,
and server-specific quest state still need later live verification. The local
availability evaluator does not yet mirror every dynamic Questie rule (for
example achievement checks, daily/reset policy, content-phase rules,
rank/specialization gates, and holiday availability). Questie's static
quest blacklist and its inactive invasion/AQ War Effort event lists are
applied; its user-hidden quests and display settings are
ignored by design so in-game and offline planning match. Simulation inputs must explicitly seed faction/race/class,
reputation, professions, known spells, inventory, and other relevant state.
Use `Compare()` against the live set to surface parity gaps before treating
projected availability as authoritative for those cases.
