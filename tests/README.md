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

For fast planner checks, these focused tests use synthetic starting states and
fake quest/task candidates without loading QuestieDB:

```powershell
lua tests\run_lua.lua "bounded goal search finds the cheapest feasible quest sequence"
lua tests\run_lua.lua "all-task search batches town quests around unlocked chain stages"
lua tests\run_lua.lua "goal-directed search reranks actions from the current point"
lua tests\run_lua.lua "goal search handles more than 96 candidate tasks exactly"
lua tests\run_lua.lua "all-task search adds a safe remaining-travel lower bound"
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
level range. The current estimate doubles per five mob levels above the
simulated player level and bottoms out at one quarter for lower-level mobs.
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
and the travel-time function remains solely responsible for route cost. A separate small goal-directed test protects current-point
candidate ranking for reach-level searches.
`tests/route_search_comparison.lua` captures incumbent paths and applicable
action-order events, then prints a reusable side-by-side path and split report
for these synthetic search scenarios.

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
The real quest 2398 test checks that a hand-in whose finisher is inside a
dungeon gets an "Enter <dungeon>" step that the hand-in requires. Dungeon
traversal is charged on an explicit exit, not the entry. OneForAll's quest
mapping is preferred; otherwise the step uses QuestieDB's entrance under a
`questie:<dungeonID>` key. Pickups work the same way when
the starter, or the mob dropping the starter item, is inside a dungeon (for
example The Unsent Letter, 373, from VanCleef): the pickup requires the
dungeon's entry step, so it is planned during the dungeon visit.

The default Lua run includes the unit, FakeQuestie, real QuestieDB, and offline
service integration tests. Use `--unit-only` to skip tests that load the
installed QuestieDB and MapWise data:

```powershell
lua tests\run_lua.lua --unit-only
```

For the browser's coordinate presentation checks, use Node.js (no npm packages):

```powershell
node tests\offline_web_ui_spec.js
node tests\optimizer_visualizer_spec.js
```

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
The optimizer visualizer test exercises live event playback, branch rendering,
and trace export without starting a server.
Manual candidate stepping replays the original search state plus its selected
route-key/travel prefix, preserving the optimizer's branch order. A real-data
regression walks the first all-task branch to completion without backtracking.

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
task grouping (`replace`, the default, or `off`). Reach-level searches remain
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

The `lvl1human` offline-service regressions use the saved game-shaped state
and installed QuestieDB data. The live-coordinate regression verifies the
user-confirmed Forever map-1429 point for Deputy Willem (north/west world
ordering) and that his quest ranks nearest, ahead of quest 179, without
changing the exported character position. The stepping regression accepts
quest 33 and checks that its mapped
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
Jewel) sibling-objective test disables Polestar so the approximate-location
fallback stays covered. The harness covers quest 1382's QuestieDB mob fallback, quest 96771's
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
  rows. Build route consumes that same snapshot instead of recollecting task
  sources. A changed route input, player position, or planner setting makes the
  snapshot stale; reload Target Goals before building from it. Status,
  location, progress, level, requirements, and notes have separate columns.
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
  metadata per character. The Flight state tab shows only captured nodes,
  including unknown states; routing includes only captured unreachable nodes.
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
  leg. Production search defaults to a 1000-action depth limit, configurable
  with the goal planner's `maxDepth` option. A level 1 to 23 route needs about
  600 depth levels even with grouping (it reaches The Deadmines near action
  680), so a 50-action limit cannot see that far. With `taskGrouping = "replace"`
  area sweeps are mandatory: from an anchor pickup, objective or hand-in, a
  sweep keeps doing the nearest eligible one of those within `areaSweepYards`
  (default 200) of the previous member and four times that of the anchor,
  standing in for the single actions it covers at one depth level. The result
  is reported as not proven optimal. `"off"` (the planner default) disables
  grouping. The addon's Task grouping setting defaults to
  `"replace"`. Search states are memoized by quest content, so transposed
  hand-ins reaching the same state merge. At the limit it publishes a
  replay-verified partial route and continues searching other branches for a
  deeper (then faster) partial route or a complete solution. A dead end, where
  no remaining task can be done before the limit, is published the same way
  and labeled "no further task can be done". Partial routes remain labeled
  incomplete. Complete their steps and rebuild to plan the remaining work.
  Route replay simulates a located-elsewhere (`noLocation`) objective with its
  own targets before borrowing the previous stop's point for display, so mob
  XP matches the search. The task-to-task travel bounds behind the remaining-
  travel lower bound are built lazily, a row per task on first use, so the
  first dive does not wait on the quadratic table.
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
- Secure target macros try all Questie-known mob-drop names that fit the macro
  limit, in route-target-first order.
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
  uncovered pairs use the 1.6x detour factor, no estimate is shorter than
  the straight line, and points on different continents have no walking
  estimate. Unit specs that do not load `WalkNetwork.lua` keep
  straight-line walking.
- Quest-only drops (QuestieDB MULTI_DROP items and dropped weapons/armor without
  vendors, such as quest 719's Ryedol's Lucky Pick and Shadow Hunter Knife)
  have no Auction House option and are not precollectable; vendor-sold
  MULTI_DROP items and crafted objective gear stay precollectable.
- Localized unique-item tooltips suppress vendor, Auction House and crafting
  alternatives without blocking farming or precollection. A saved-state
  candidate sweep checks library books 79951 and 79953: the librarian starts
  the quests, the latter book is collected at its catalogued location before
  acceptance, and the precollected book enables its hand-in. A copy of the
  saved state with book 215820 removed verifies that its Scrolls location is
  a future objective, including the route label and tooltip, not a quest pickup.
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
