# ToDoTracker Lua tests

## Run

From the `ToDoTracker` repository root:

```powershell
python -m pip install -r requirements-test.txt
python tests/run_tests.py
```

No standalone Lua executable is needed. The Python launcher embeds Lupa's Lua
5.1 runtime, matching the addon's Lua language target. It runs the unit and
real-data and FakeQuestie integration tests in one Lua test run.
It also runs the `v2_obres_issue` named export through the production offline
route CLI and checks that an incomplete available-quest discovery is reported
clearly instead of surfacing a raw search-bound error.

Tests initialize their own state with the shared Lua fixtures:

```lua
local fixture = testStates.load_default_human_paladin_state()
local namedFixture = testStates.load_state("wont_finish_build_issue")
```

Named exports are read from `tests/test_states.json`; each loader call returns
a fresh FakeWoW client and hydrated planner state. To make an additional
in-game FakeWoW state export available to its focused test, save the copied
`TTFW2:` string to a text file and pass its path. Older `TTFW1:` exports remain
readable; their captured world coordinates are migrated to the explicit
`worldPosition` field:

```powershell
python tests/run_tests.py --fakewow-state tests\fixtures\character_state.txt
```

The goal tests also print a level-1-to-level-3 planning witness. It starts with
a fresh Human Paladin state, XP and an Elwynn position, then uses a small
synthetic quest set to verify that the planner selects the first quest, unlocks
another after leveling to 2, and reaches level 3. This exercises goal search
and XP simulation; it is not a test of real Questie quest coverage or task
mapping.

The supplied-export test verifies the export and exposes its fake client as
`ToDo.FakeWoWState.OfflineTestClient`. Exports keep WoW map coordinates and
MapWise route-world coordinates separate. They contain current XP when
available and route-relevant goal/source settings; character name, realm, and
GUID are excluded.

The real-data harness uses the fake WoW client with the installed QuestieDB and
MapWise addon files and data from sibling addon folders; it does not mock either
data provider. Quest state and map markers come from WoW APIs, while the shared
QuestieDB task catalog supplies quest objectives, indexed hidden-objective
locations, and NPC/item candidates. MapWise is not used to resolve quest
definitions or locations; it remains available for transport and walking-route
assistance. The harness covers quest 1382's QuestieDB mob fallback, quest 95534's
native WoW quest-map marker fallback when no applicable QuestieDB coordinates exist,
quest 2398's QuestieDB finisher fallback to Uldaman's known entrances, and
quest 1022's objective-to-turn-in transition on confirmed completion. The
Quest 705 regression uses this same runtime and real data to verify that its
pre-acceptance Blue Pearl objective is simulated as bag acquisition and seeds
objective progress when the quest is accepted. Quest 338 also verifies that
chapter items rewarded by child quests expand to their actual page objectives
instead of appearing as unmapped item drops.
Quest 1175 verifies that mob XP uses its 10/10/6 required kill counts from
QuestieDB objective text rather than the icon slots in the raw objective tuples.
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

## Offline route CLI

Build the production task list and optimized route from a copied `TTFW1:` or
`TTFW2:` state export:

```powershell
python tests\route_cli.py --state-file saved-state.txt
python tests\route_cli.py --state "TTFW2:..." --output route.json
python tests\route_cli.py --state-file character_state.txt --settings-file route-settings.json
python tests\route_cli.py --test-state wont_finish_build_issue
```

The CLI uses the real QuestieDB and MapWise data in sibling addon folders and
the production route collector and optimizer. By default, route sources follow
ToDoTracker's defaults; an optional settings JSON object can override any
`FlowUpPlannerDB` fields, such as `sources`, `routeObjective`, or quest filters.
An explicit `--settings-file` overrides settings embedded in a newer state
export. `--test-state` selects a named export from `tests/test_states.json`.
Older exports do not contain planner settings, so they use defaults unless
`--settings-file` is supplied.
The offline runtime loads QuestieDB and MapWise; sources that require the
separate Questie or OneForAll runtime are not initialized. A route-build failure
includes its status message in the JSON summary and returns a nonzero exit code.
The output includes the decoded input state, a summary, one ordered task per
entry in `tasks`, grouped and flattened unmapped-task details, and the effective
settings. JSON is written to stdout unless `--output` is supplied.

## Current regression coverage

- The WoW client boundary: live frame-based event registration, live aggregate
  bag snapshots (including reagent bags), fake-client event delivery, timer
  scheduling, combat state, and clock reads.
- Quest source modes, PvP classification, dungeon filtering, and level-gap
  boundaries, including exact threshold behavior.
- FakeWoW route planning for an available quest with an ordinary item objective:
  the missing item is routed before quest acceptance, bag snapshots satisfy the
  objective, and Quest-class items remain gated until the quest is accepted.
- Event-refresh policy for quest-log state changes (ignoring UI-only log
  updates), bag/objective changes, books, levels, flight-path knowledge,
  location, and hearthstone state; source-specific invalidation and cached
  route-source reuse when unrelated events arrive. Event-triggered route
  rebuilds respect the persisted Auto preference; manual builds remain available.
  See [EVENT_REFRESH.md](../EVENT_REFRESH.md) for the event-to-state-to-task map.
- A separate on-demand logger that captures bounded payloads for QuestieTrace
  events and all ToDoTracker route-refresh events, including bag, trainer, taxi,
  hearthstone, and spell-cast signals, in the ToDoTracker Events chat tab with
  `/todotracker events`; clear its in-memory buffer with
  `/todotracker events clear`. The addon does not automatically open or select
  either diagnostics tab on startup.
- Compact `/todotracker log` event traces with inferred quest/inventory actions,
  refresh sources, actual route-change results, per-source timings, and
  end-to-end build timings; bag updates compare item-count snapshots before
  scheduling source refreshes.
- Taxi-map interaction diagnostics go to the ToDoTracker Log (not the raw
  Events tab): the `TAXIMAP_OPENED` system argument, capture scheduling/result,
  current taxi-master ID, and each destination ID/name/state read from WoW.
  When taxi map APIs need the shared vector mixin, diagnostics also record the
  `Blizzard_SharedXML` load outcome and whether `Vector2DMixin` is installed
  directly in the API caller's environment.
- The Task Explorer's read-only Flight, Quests, Books, and Skills snapshots,
  with separate master-data and character-state columns. Its Quests catalog
  combines active quest-log progress with future Questie quests, excludes
  completed and known faction/race/class-incompatible quests, and retains
  quests gated by future level or prerequisites. Expanding a quest lazily shows
  pickup sources, each objective, and turn-in locations with map navigation
  where coordinates are available.
- The master catalog snapshots route-transport and OneForAll definitions without
  traversing the world-map hierarchy or querying global taxi-node maps.
  Book-stop collection reads the captured OneForAll definitions while book
  ownership remains character state.
- Quest availability consumers share a session-cached Questie provider; its
  quest ID list and individual master records are read once and reused.
  Questie's `ObjectiveData` and QuestieDB task plan are cached once per quest
  and shared with Task Explorer and route collection. Quest objectives retain
  their indexed candidates, including trigger-end and hidden-objective locations;
  extra-objective mob references, NPC spawn records, and area mappings are also
  captured on first catalog request. Subsequent route collection consumes that
  snapshot without re-querying QuestieDB or using MapWise quest targets.
- Opening a flight master persists its `GetAllTaxiNodes` states and node
  metadata per character. The Flight state tab shows only captured nodes,
  including unknown states; routing includes only captured unreachable nodes.
  Tests ensure MapWise/global taxi candidates cannot add rows or tasks and that
  saved positions are reused without map-wide taxi queries.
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
- Questie available-quest changes after accepting/turning in a prerequisite
  quest and after leveling up; category, blacklist, and proximity filters.
- Optional available-quest proximity uses an exact per-map nearest-anchor
  search; a synthetic 3,322-starter/468-anchor case checks both the selected
  nearest result and a bounded number of distance evaluations.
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
  turn-ins, book pickup/hand-in, and level transitions in a bounded
  shortest-estimated-time search over up to 96 candidate stops and 3,000
  expanded states, including an available Hearthstone as an optional single-use
  travel leg. When available-quest tasks are enabled, the planner reevaluates
  Questie eligibility after simulated quest hand-ins and level-ups, adding
  newly eligible starters and their future objectives/hand-ins. If a bound is
  reached, the ordered route is used only after it independently verifies the
  goals. Questie `preQuestSingle` alternatives are searched as OR choices,
  while every `preQuestGroup` entry remains required; group prerequisites may
  also be satisfied by Questie's declared exclusive alternatives. Level goals use
  projected XP and level transitions to minimize time to the target; the
  XP-per-estimated-time objective informs the ordered fallback. Discovery is
  limited to newly eligible Questie quests with routeable starters.
- Quest availability evaluated from Questie master records, including
  alternative and grouped prerequisites, parent/next/exclusive chains,
  available-start/until gates, required level/max level, faction/race/class,
  spell, profession skill, and reputation fields. `FromPorts()` reads the
  replaceable Questie and QuestieDB ports; `Compare()` reports differences
  against Questie's live available-ID set.
- Book ownership through missing → bag → turn-in → done, banked/ambiguous
  exclusions, grouped held-book turn-ins, and faction-specific librarian
  routing when OneForAll does not expose a librarian-location API; optional
  pickup filtering by OneForAll zone minimum level, with unknown ranges excluded.
- Book pickup and turn-in tasks are independent in the current route: turn-ins
  contain only books already in bags, and inventory events add the turn-in on
  the next rebuild.
- Quest objective completion and inventory-backed item progress; each objective's
  candidate locations are grouped within a 100-yard anchor radius.
- QuestieDB extra-objective mob references and Questie NPC spawn records supply
  target names and route points when an active objective has no routeable
  objective or tracker points; the real-data quest 1382 test disables
  `mapwise.QuestTargets` during production collection and verifies Questie's
  spawn data produces a routeable stop rather than an unmapped task. Quest 95534
  verifies that the WoW client's quest-map marker is used as the final fallback
  when no applicable database source has a location;
  quest 2398 verifies the real QuestieDB Baelog finisher spawn is routed to
  Questie's known Uldaman entrances when MapWise has no turn-in points. Quest
  338 verifies parent chapter rewards are resolved through child quest page
  drops and that an already-active chapter is not added twice. Quest 1022
  verifies an unaccepted objective plan shares stable route keys with its live
  tasks after acceptance.
- Matching quest-objective, quest-acceptance, quest-turn-in, and flight-path
  events reconcile the active route step and insert newly available turn-in or
  follow-up tasks without recollecting unrelated sources. Incomplete progress
  updates the matching objective task in place, even when it is not the first
  route task, without rebuilding or reordering the list. Completing the first
  objective step advances the existing list without rebuilding; later
  objective completions and other confirmed actions retain the conservative
  refresh/reorder behavior. Active quests add a visibly gated future hand-in
  after all routeable objectives and required child-quest hand-ins; completing
  a quest upgrades that stop rather than duplicating it. Available-quest
  pickups carry gated future objective and hand-in stages; confirmed acceptance
  activates matching tasks in place without reordering. Capacity-deferred
  pickups defer their planned stages too. A future hand-in with
  unresolved prerequisites stays visible as blocked instead of becoming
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
  player position and local distance/movement estimates. Optional walking
  refinement may still use MapWise movement and walk-plan APIs. Greedy ordering
  and refinement phases cooperatively yield between bounded work slices when
  running in a route-build coroutine.
- Flight, boat, zeppelin, and tram travel rows are reconstructed from ToDo's
  local transit graph and current player position, without consuming
  `MapWise.RouteUI:Itinerary()`; completed flight legs disappear after arrival.
- The displayed route is a typed sequence of transit and task nodes, with
  transit legs interleaved before their destination task; task rows and gap
  estimates do not display MapWise itinerary details.
- Profession cap eligibility after level changes using fake WoW and QuestieDB
  data; switching master-data endpoints invalidates source caches.
- MapWise walking-cost refinement of all eligible edges, cache reuse, and new
  origin edges after simulated movement, without touching MapWise's visible route;
  final route ordering changes when travel-time costs change, book turn-ins
  have no dependency on future pickups, background refinement pauses/resumes or
  cancels without affecting a newer route, and route refresh events arriving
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
| `questie` | `ImportModule(name)` plus the Questie `API` readiness surface |
| `questieDB` | Quest/NPC/object/item master data and contract support |
| `mapwise` | Transport data; experimental refinement uses MapWise movement and walk-plan results |
| `oneForAll` | Book ownership and trainer/profession master data |

## Player actions and projected route API

- `ToDo.ActionState.Create(seed)` creates an isolated player snapshot.
- `ToDo.ActionState.Reduce(state, action)` returns a new snapshot plus
  ordered WoW-shaped event records. Supported action types are `acceptQuest`,
  `turnInQuest`, `handInBook`, `lootItem`, `consumeItem`, `setBagCount`,
  `moveToBank`, `levelUp`, `move`, `setCombat`, `train`, and `learnFlightPath`.
  The fake WoW client applies these same transitions before publishing
  events. The `ToDo.SimulationState` name remains an alias for compatibility.
- `ToDo.QuestAvailability.FromPorts(options)` reads QuestieDB master data
  through the `questie` and `questieDB` ports. `Evaluate(state)` returns the
  sorted eligible quest IDs, records, and exclusion reasons.
- `ToDo.GoalModel` normalizes saved goal plans, supports all/any completion,
  and evaluates level, quest, and book hand-in progress. `ToDo.GoalPlanner`
  hydrates the live snapshot into the action-state model, filters current route
  candidates, and searches feasible dependency-respecting task sequences. The
  search is bounded and returns its explored-state count and fallback status.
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

These are component and integration-contract tests, not a full WoW UI runtime.
In-game waypoint display, secure-frame behavior, live Questie refresh timing,
and server-specific quest state still need later live verification. The local
availability evaluator does not yet mirror every dynamic Questie rule (for
example achievement checks, daily/reset policy, content-phase rules, manual
hidden/auto-blacklist state, rank/specialization gates, and event-specific
availability). Simulation inputs must explicitly seed faction/race/class,
reputation, professions, known spells, inventory, and other relevant state.
Use `Compare()` against the live set to surface parity gaps before treating
projected availability as authoritative for those cases.
