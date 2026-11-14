# ToDoTracker Lua tests

## Run

From the `ToDoTracker` repository root:

```powershell
python -m pip install -r requirements-test.txt
python tests/run_tests.py
```

No standalone Lua executable is needed. The Python launcher embeds Lupa's Lua
5.1 runtime, matching the addon's Lua language target; all assertions and
fixtures are written in Lua.

Run the real-data quest regressions separately:

```powershell
python tests/run_real_quest_1382.py
```

To load an in-game FakeWoW state export into the Lua test run, save the copied
`TTFW2:` string to a text file and pass its path. Older `TTFW1:` exports remain
readable; their captured world coordinates are migrated to the explicit
`worldPosition` field:

```powershell
python tests/run_tests.py --fakewow-state tests\fixtures\character_state.txt
```

The loader verifies the export and exposes the resulting fake client as
`ToDo.FakeWoWState.OfflineTestClient` to later test cases. Exports keep the
WoW map coordinates and MapWise route-world coordinates separate. They contain
only the FakeWoW state fields and omit character name, realm, and GUID.

This runner uses the fake WoW client with the installed QuestieDB and MapWise
addon files and data from sibling addon folders; it does not mock either data
provider. It covers quest 1382's QuestieDB mob fallback, quest 95534's native
WoW quest-map marker fallback when objective databases have no coordinates,
quest 2398's QuestieDB finisher fallback to Uldaman's known entrances, and
quest 1022's objective-to-turn-in transition on confirmed completion. Quest 338
also verifies that chapter items rewarded by child quests expand to their
actual page objectives instead of appearing as unmapped item drops.

## Current regression coverage

- The WoW client boundary: live frame-based event registration, live aggregate
  bag snapshots (including reagent bags), fake-client event delivery, timer
  scheduling, combat state, and clock reads.
- Quest source modes, PvP classification, dungeon filtering, and level-gap
  boundaries, including exact threshold behavior.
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
  including Taxi Node IDs, the MapWise master-list source, saved flight-path
  status, quest-objective progress, and native Blizzard map waypoint actions.
- Taxi-map capture records the current flight master itself as discovered,
  even when no destination node is reachable from it, and refreshes an open
  Task Explorer after the taxi-map state is saved.
- Native taxi-map rows marked `isUndiscovered = false` reconcile a stale
  undiscovered status as discovered; a Booty Bay regression verifies the
  Alliance node (ID 19) is not confused with the separate Horde node (ID 18).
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
- QuestieDB extra-objective mob references supply MapWise spawn points and
  target names when an active objective has no routeable MapWise or tracker
  points; the real-data quest 1382 test exercises MapWise's `no_coordinates`
  state and asserts the production collector returns a routeable stop rather
  than an unmapped task. Quest 95534 verifies that the WoW client's quest-map
  marker is used as the final fallback when database sources have no location;
  quest 2398 verifies the real QuestieDB Baelog finisher spawn is routed to
  Questie's known Uldaman entrances when MapWise has no turn-in points. Quest
  338 verifies parent chapter rewards are resolved through child quest page
  drops and that an already-active chapter is not added twice.
- Matching quest-objective, quest-acceptance, quest-turn-in, and flight-path
  events reconcile the active route step and insert newly available turn-in or
  follow-up tasks without recollecting unrelated sources. Confirmed actions
  reorder the remaining route from the updated player and transport state;
  mismatches retain the conservative refresh path. The regression test drives a
  fake quest-objective event through snapshot comparison, confirmation, route
  mutation, and route ordering.
- Quest-related task buttons resolve quest IDs for objective, available-quest,
  book-pickup, and grouped book-turn-in tasks, using the modern quest-details
  API with a quest-log selection fallback.
- Secure target macros try all Questie-known mob-drop names that fit the macro
  limit, in route-target-first order.
- Local world-point conversion, player location, distance, and walking-time
  estimates use WoW APIs and ToDo's route model; MapWise conversion is a
  fallback, while MapWise route data remains available for transport edges.
- The default route optimizer works with only MapWise data and character
  knowledge methods, without MapWise player, distance, movement, or walk-time
  methods.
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
actions. Lua 5.1 addon chunks use a client-backed global environment, so bare
WoW APIs and addon globals such as `C_Map`, `C_Timer`, `MapWiseAPI`,
`QuestieLoader`, and `OneForAll` resolve through injected endpoints. The fake
client is strict: missing WoW APIs do not fall through to real client globals.

| Port | Contract exercised by tests |
|---|---|
| `wow` | WoW API functions and tables, `On`/`Off` event subscriptions, `After` timers, player state, and UI APIs |
| `questie` | `ImportModule(name)` plus the Questie `API` readiness surface |
| `questieDB` | Quest/NPC/object/item master data and contract support |
| `mapwise` | Quest-target and transport data; local geometry has `World`/`Player` fallback methods, and experimental refinement uses MapWise movement and walk-plan results |
| `oneForAll` | Book ownership and trainer/profession master data |

## Player actions and projected route API

- `ToDo.ActionState.Create(seed)` creates an isolated player snapshot.
- `ToDo.ActionState.Reduce(state, action)` returns a new snapshot plus
  ordered WoW-shaped event records. Supported action types are `acceptQuest`,
  `turnInQuest`, `lootItem`, `consumeItem`, `setBagCount`, `moveToBank`,
  `levelUp`, `move`, `setCombat`, `train`, and `learnFlightPath`. The fake WoW
  client applies these same transitions before publishing events. The
  `ToDo.SimulationState` name remains an alias for compatibility.
- `ToDo.QuestAvailability.FromPorts(options)` reads QuestieDB master data
  through the `questie` and `questieDB` ports. `Evaluate(state)` returns the
  sorted eligible quest IDs, records, and exclusion reasons.
- `ToDo.RouteSimulation.Run(initialState, actions, availabilityProvider,
  dependencies)` evaluates the initial route and then recollects/reoptimizes
  after each action. Supply `collectTasks(state, availability)` and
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
