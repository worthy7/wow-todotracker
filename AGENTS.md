# ToDoTracker project instructions

## Project layout

- `core/` is the shared, runner-agnostic Lua library: state transitions
  (ActionState), goal/action components, the goal planner, quest/book/skill
  task sources, the master-data catalog, travel-time model, and the
  integration ports.
- `game/` is in-game-only code: addon UI and route orchestration
  (FlowUpPlanner, TaskExplorer), live event policy/diagnostics/reconciliation,
  and macro/log helpers.
- `WoW/` holds the live WoW client adapter and its FakeWoW counterpart.
- `offline/` holds the stateless planner service, local web API/server, and
  the offline runtime harness. Requests carry TTFW state exports and return
  the resulting export; full-plan builds run as async jobs.
- `tests/` holds the Lua specs and runners; see
  [tests/README.md](tests/README.md).

## Verifying live WoW API behavior

- When a WoW API result is undocumented, ambiguous, or depends on live client
  state, do not infer its behavior from its name or from a single code path.
  Ask the user to run a short, read-only in-game `/run` probe and report the
  output before making a confident claim or implementing behavior that relies
  on it.
- Make probes targeted: state the required context (for example, whether a
  flight master must be open), the exact API fields to print, and what the
  result will distinguish. Keep commands suitable for the WoW chat command
  length limit.
- Separate documented API contracts, observations from this user's live
  client/build, and hypotheses. Note when behavior may vary by WoW flavor or
  build.
- Prefer WoW API data for questions about what the client exposes, but do not
  assume an API row proves a record is current or usable. Cross-check
  map-position results and current-flight-master state where relevant.

## Taxi and flight-path work

- Read [Taxi/README.md](Taxi/README.md) before changing taxi or flight-path
  behavior. Follow the scoped guidance in [Taxi/AGENTS.md](Taxi/AGENTS.md) for
  work in that folder.
- Keep `uiMapID`, taxi `nodeID`, map-query context, coordinate context,
  character discovery, and current-flight-master reachability as distinct
  concepts. A map-to-node result is not a taxi edge.
- Keep saved node positions tied to the UI map that produced them; validate
  coordinate use against map APIs. A coordinate merely falling in the 0..1
  range is not sufficient.
- Do not enumerate `GetTaxiNodesForMap` across the world-map hierarchy to build
  flight-path candidates, character state, or locations. It is not the source
  of the character's flight-path knowledge.
- Persist `GetAllTaxiNodes` rows and their simple metadata when a flight master
  is opened. Only node IDs in those saved per-character snapshots belong in
  the Flight state list; captured but unclassified states remain visible as
  unknown and are not route tasks.
- For the tested WoW Forever client, captured `Current`/`Reachable` states mean
  discovered and `Unreachable` means undiscovered. Keep the master and raw
  state with each snapshot because this interpretation is based on live
  evidence and must be revalidated for other clients/builds.
- Build discovery tasks only from captured nodes confirmed unreachable.
  Captured positions are preferred; MapWise may enrich identity or provide a
  location fallback for a captured node, but MapWise nodes must not introduce
  flight-path candidates.
- Record new reusable live-client findings in `Taxi/README.md`, marking what
  was observed versus what remains unverified.

## Master data and character state

- Keep static/master catalogs separate from character-specific state. Catalogs
  describe available definitions; discovery, quest progress, inventory, and
  current travel knowledge belong to the character snapshot.
- Initialize and cache master catalogs when the required client APIs/data are
  available. Route rebuilds should consume those snapshots rather than rescan
  static catalogs; refresh a catalog only through an explicit invalidation or
  startup/readiness path.
- Make data ownership visible in diagnostic and Task Explorer output. Do not
  merge master definitions and character observations into one ambiguous
  status.
- Keep provenance separate when comparing WoW APIs with MapWise or other addon
  data. Neither source should be described as confirming the other without a
  direct comparison.

## Events and route decisions

- Events are signals to evaluate state, not direct commands to rebuild the
  route. Collect/debounce them, refresh only the affected task sources, then
  compare resulting tasks and planning inputs. Reorder or rebuild only when
  that comparison finds a meaningful routing change.
- A UI event alone (for example, opening a quest log) must not cause a route
  rebuild when the relevant source snapshots and route inputs are unchanged.
- For quest accept, removal, and turn-in events, confirm the corresponding
  quest-log/state delta before treating the action as successful.
- Keep event-to-source behavior documented in
  [EVENT_REFRESH.md](EVENT_REFRESH.md), and distinguish an evaluation from an
  actual route reorder/rebuild in diagnostics.

## Investigating provided planner states

- Start with `lua offline\inspect_state.lua <named-state-or-export-file>` to
  report the character snapshot, travel-ranked tasks, tasks added by widening
  the planning horizon, and tasks added at higher simulated player levels.
- The default report avoids the expensive exact planner search. Add `--preview`
  only when exact candidate order is needed; task travel-time order is not
  necessarily the planner's full candidate order.
- When a nearby quest is missing, distinguish its minimum player level,
  Questie quest level versus the configured planning horizon, unmet
  prerequisites, identity restrictions, and source filters before changing
  planner ranking.
- Reuse one `planner_service` Runtime for related probes so QuestieDB and
  MapWise initialization is not repeated. Avoid full-plan builds unless the
  candidate and task snapshots do not explain the behavior.

## Tests and existing project workflow

- Before changing test behavior or fixtures, read [tests/README.md](tests/README.md).
  Lua 5.1 is installed in the development environment. Prefer running focused
  Lua tests and syntax checks directly with `lua`/`luac` where practical.
  `lua tests\run_lua.lua` runs the integrated QuestieDB/CBOR and offline
  planner-service coverage. Prefer the existing FakeWoW client and focused Lua
  specs; do not introduce a separate test framework.
- Keep changes surgical and preserve the addon’s established source, cache,
  and client-port boundaries. When moving flight code into `Taxi/`, update
  addon load order and the corresponding tests/fakes along with the code.

## Local web servers

- Never launch a server in detached/background mode. Start one only when the
  user explicitly asks; otherwise leave server startup to the user.
- Before starting a server, inspect existing listeners and reuse an existing
  instance when appropriate. Do not start duplicates or switch ports without
  the user's approval.
- Keep any server started by this session attached and tracked by its shell
  session. Stop only that known session or its verified process ID.

## Architecture clarification

- Ask the user clarifying questions at any point when requirements or
  architecture choices could materially change the implementation. Confirm
  alignment before making consequential assumptions; do not treat asking as a
  blocker or wait until implementation is complete.

## Simplification and acceptance criteria

- Actively simplify the implementation: remove dead code, duplicate logic,
  obsolete compatibility paths, and unnecessary layers when they are within
  the task's scope. Apply DRY principles; do not preserve architecture merely
  because it already exists. A substantial redesign is acceptable when it
  makes the behavior simpler and more reliable.
- The primary measure of success is that focused tests for the important user
  requirements and real in-game use cases work as intended. Prefer
  representative real-client observations or captured game-shaped fixtures
  over tests that only mirror internal implementation details.
- Test the actual outcome users rely on (for example, the right task and
  location being provided), not just an intermediate API call or a
  success-shaped return value. Keep the tests focused, and run the existing
  relevant test suite after behavior changes.
