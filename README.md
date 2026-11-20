# ToDoTracker

ToDoTracker is a World of Warcraft addon that plans tasks from the character's
current state, enabled task sources, goals, and constraints. The FakeWoW
simulators and offline tests run the production planner with local QuestieDB
and MapWise data.

## Domain language

Use these terms consistently when discussing the simulator and route planner:

| Term | Meaning |
|---|---|
| **Human user** | The person using the web simulator, CLI, or addon. |
| **Character** | The player's WoW avatar. The character is distinct from the human user. |
| **Player state** | The facts describing a character at a moment: quests, items, skills, XP, location, and other relevant progress. |
| **Runner** | The environment that supplies the initial player state. The online runner reads the WoW client; offline runners load a saved FakeWoW state. |
| **Simulated state** | An isolated copy of player state that the simulator or planner changes while exploring actions. It does not change the live character. |
| **Action** | A simulated state transition, such as accepting a quest, training a skill, moving, or turning in a quest. |
| **Candidate** | A task branch currently eligible to be selected from a simulated state. Different selectors may choose among candidates. |
| **Task / stop** | A piece of routeable work, such as a quest objective or skill upgrade. The route planner orders tasks as stops; a stop can correspond to one or more simulated actions. |
| **Goal plan** | The configured desired outcomes (**goals**) and route rules (**constraints**) used by the route planner. |
| **Route** | The ordered task stops produced by route planning. The addon presents this route as the in-game task list and tracks progress against it. |
| **Route planner** | The search algorithm that explores task sequences by simulating actions from a copied player state and selecting a route that satisfies the goal plan. |
| **Planner service** | The stateless offline Lua service that runs production code for web and test requests. Every request carries a state export and returns the resulting export; the server keeps no session or history. It is an integration layer, not the route-planning algorithm. |

Use **goal plan** for the user's configured goals and constraints, and **route**
for the generated ordered tasks. “Plan” alone can mean either, so prefer the
specific term.

## State simulation architecture

The online addon and offline tools use different state adapters around the
shared Lua library in `core/`. `WoW/` holds the live and fake client adapters.
The game's windows and event bindings live in `game/`. The web runner skips
those modules and the Task Explorer; it still uses the shared build entry
point in `game/FlowUpPlanner.lua`. The browser is the current offline front end.

Task collection combines cached master definitions with fresh character state.
`core/MasterDataCatalog.lua` retains quest plans; `core/QuestieSources.lua`
retains static item-drop identities and mapped locations. Item-drop definitions
are private, returned as copies, and discarded when the QuestieDB provider or
world-coordinate converter changes. Incomplete reads/conversions are retried.
Inventory, profession/recipe knowledge, auction eligibility, and character
position are not part of that cache. Eligibility, progress, future-stage
prerequisites, and source options are evaluated for the supplied character state.
`core/QuestObjectiveRules.lua` provides client-independent point preparation
and item-source selection shared by both runners.

Planning consumes already-resolved world points (`c`, `x`, `y`), not UI-map
coordinates or client map APIs. `WoW/WorldContext.lua` owns map-to-world
conversion, current-character location reads, and movement capability capture.
Both clients use that adapter; offline supplies its emulated client map API.
`core/WorldGeometry.lua` only calculates distances and movement costs from
explicit inputs. `WorldContext.CaptureTravel` combines cached transport definitions
with fresh character inputs for either client. `TravelTimeModel.Build` requires
`mapWiseData`, `movement`, `playerFaction`, and `flightPathProfile` snapshots;
missing inputs are errors, not requests to read the current client or saved data.
It does not access client ports, the master catalog, saved flight profiles, or UI
state. Inputs are treated as read-only; the optional network cache is explicitly
owned by its caller. Progress, logging, and timing are optional callbacks.
Straight-line distance is only meaningful within one coordinate space; the
travel model handles inter-continent transport instead of walking between
unrelated spaces.

Source preparation resolves Questie/book/map-marker locations before planning.
XP-grind action construction also receives resolved enemy locations, separately
from the nearby-enemy source lookup, and does not read the client or convert
coordinates. The existing game build coordinator still orchestrates these
adapters for both clients; this is not yet a fully stateless coordinator.

The in-game Target Goals view renders a prepared planner-input snapshot,
including conditional future tasks. Building from that view passes the same
snapshot into route search rather than collecting task sources again. Relevant
input, setting, or player-position changes invalidate the snapshot and require
Target Goals to be reloaded before it can be used.
The view follows an options → Load tasks → inspect tasks → Build route flow.
During a build, the control pauses and resumes the same search; pausing keeps
the current best route visible. Changing Target Goals options marks the loaded
snapshot dirty and requires another load before a new build.

### System boundaries

```mermaid
flowchart LR
    Human["Human user"]

    subgraph Online["In-game addon (game/)"]
        direction TB
        Character["WoW character"]
        LiveAdapter["Live WoW API adapter<br/>WoW/WoWClient.lua"]
        AddonUI["Addon windows<br/>game/PlannerWindows.lua"]
        Character -->|gameplay changes real character state| LiveAdapter
    end

    subgraph Offline["Offline tools (offline/)"]
        direction TB
        BrowserUI["Browser scenario explorer<br/>tasks, actions, and async plan jobs<br/>offline/fakewow_web.html"]
        BrowserAPI["Stateless local HTTP API<br/>offline/fakewow_web.lua + fakewow_web_api.lua"]
        PlannerService["Stateless planner service<br/>master-data runtime cache<br/>offline/planner_service.lua"]
        LuaHarness["Offline Lua runtime<br/>seeds FakeWoW state per request<br/>offline/planner_harness.lua"]
        StateCodec["TTFW state decoder<br/>core/FakeWoWState.lua"]
        FakeClient["Fake WoW API client<br/>WoW/FakeWoWClient.lua"]
        SavedStates["Saved state exports<br/>offline/states.json"]

        subgraph Validation["Offline development and validation"]
            direction TB
            TestRunner["Test runner<br/>tests/run_lua.lua"]
            TestSuites["Lua core, real-data, and service tests<br/>tests/run.lua<br/>tests/offline_service_spec.lua"]
            TestRunner --> TestSuites
        end

        BrowserUI --> BrowserAPI
        BrowserAPI --> PlannerService
        SavedStates --> PlannerService
        PlannerService --> LuaHarness
        LuaHarness --> StateCodec
        StateCodec --> FakeClient
    end

    subgraph Shared["Shared Lua library (core/) and integration ports"]
        direction TB
        Ports["WoW and data ports<br/>core/IntegrationPorts.lua"]
        StateProvider["Capture and normalize player state<br/>WoW/CharacterSnapshot.lua<br/>core/PlayerStateProvider.lua"]
        Catalog["Cached master data<br/>core/MasterDataCatalog.lua"]
        SharedLogic["core/TaskDiscovery.lua<br/>core/QuestStopCollector.lua<br/>core/RouteInputs.lua<br/>core/RouteOptimizer.lua<br/>core/GoalQuestDiscovery.lua<br/>core/GoalActionModel.lua<br/>core/GoalActionProvider.lua<br/>core/GoalActionCost.lua<br/>core/GoalSearchOrder.lua<br/>core/GoalPlanner.lua<br/>core/ActionState.lua"]
        DataSources["Questie / LibQuestieDB<br/>MapWise / OneForAll class-skill data"]

        DataSources --> Ports
        Ports --> StateProvider
        Ports --> Catalog
        StateProvider --> SharedLogic
        Catalog --> SharedLogic
    end

    Human --> BrowserUI
    Human --> AddonUI
    LiveAdapter --> Ports
    FakeClient --> Ports
    AddonUI --> SharedLogic
    SharedLogic --> AddonUI
    LuaHarness --> SharedLogic
    TestSuites -->|exercise shared production Lua| SharedLogic
    TestSuites -->|exercise the stateless service| PlannerService
```

`FakeWoWState` defines the encoded-export format; it is not the in-memory
simulation record. `PlayerStateProvider` maps the active runner's captured
facts into the shared shape created by `ActionState.Create`, which
supplies state defaults and validation. The live runner reads the WoW client;
the offline runner decodes a saved export and exposes it through FakeWoW APIs.

The browser scenario explorer previews and applies state-specific planner
actions, builds a full plan as an async job with live progress, and switches
to any plan step's captured state to inspect it. Goal discovery/catalog
browsing remains separate from state-specific action generation. The
`get(state)` and `getPlanFrom(state, ...)` notations below describe
responsibilities, not exact current function signatures.

### Two outputs from one scenario state

An **action provider** answers what can be done from one state and returns
available actions with their metadata. The **planner** answers what sequence
of tasks satisfies the plan target and constraints. It may query available
actions while searching, but its selected plan is a full-search result, not
simply the top item in the potential-actions list.

```mermaid
flowchart LR
    Scenario["Scenario state<br/>loaded, edited, or replayed"]
    RouteStops["Collected route stops<br/>game/FlowUpPlanner.lua + task sources"]
    ActionProvider["State-specific action provider<br/>core/GoalActionProvider.lua<br/>getApplicableAction(state, stop)"]
    Potential["Potential actions + metadata<br/>distance and other task details"]
    Cost["Action cost estimate<br/>core/GoalActionCost.lua<br/>task time + travel-leg time"]
    Travel["Travel leg estimator<br/>core/TravelTimeModel.lua<br/>walk / flight / ship / tram"]
    SearchOrder["Search-order heuristic<br/>core/GoalSearchOrder.lua<br/>reorders; never filters"]
    Target["Plan target<br/>core/PlanTarget.lua"]
    Constraints["Route constraints<br/>core/RouteConstraints.lua"]
    RuntimePlan["Normalized plan configuration<br/>core/GoalModel.lua"]
    Planner["Full plan search<br/>GoalPlanner.SearchRoute<br/>plan = getPlanFrom(state, target, constraints)"]
    TaskSources["Task providers and catalogs<br/>Questie / LibQuestieDB<br/>MapWise / OneForAll class-skill data"]
    Transition["Simulate state changes<br/>core/GoalActionModel.lua / core/ActionState.lua"]
    Plan["Plan result<br/>ordered task steps + metadata"]

    Scenario --> ActionProvider
    ActionProvider --> Potential
    RouteStops --> ActionProvider
    Scenario --> Planner
    Target --> RuntimePlan
    Constraints --> RuntimePlan
    RuntimePlan --> Planner
    TaskSources --> RouteStops
    Planner -->|query applicable actions in each state| ActionProvider
    Potential --> Cost
    Travel --> Cost
    Cost --> Planner
    SearchOrder --> Planner
    Planner -->|simulate selected branch through shared transitions| Transition
    Transition -->|next branch state| Planner
    Planner -->|after full search| Plan
```

`GoalActionProvider` owns state-dependent action applicability and asks
`GoalActionModel` to simulate the task effect. `GoalActionCost` estimates task
duration separately from the travel leg; `TravelTimeModel` accounts for the
fastest modeled transport within that leg. Missing travel or duration
estimates do not invalidate an action, but the optimizer cannot use an
uncosted transition to prove a route optimal. `GoalSearchOrder` explores actions
in ascending estimated travel-plus-task time, using goal match, XP, and original
route order to break ties. It changes branch exploration order; it does not
remove candidates or select the final route.

`GoalPlanner.SearchRoute` searches from a copy of the supplied state, so
exploration does not mutate its source scenario. Full planning can take time;
the result is an ordered plan with metadata. The action-provider query is a
separate observation that can be run on any scenario state.

### Inspecting a state from a plan

The state viewer can start from a user-loaded or edited scenario, or from a
state reconstructed at a selected plan step. Reconstruct the latter by
replaying the plan prefix through the shared action/state transitions; then
query the action provider for potential actions at that state. A user can also
apply an alternative action and inspect the resulting branch.

```mermaid
flowchart LR
    Scenario["User-loaded or edited scenario"]
    Plan["Plan result<br/>ordered task steps"]
    SelectStep["Select a plan state/step"]
    Replay["Replay plan prefix"]
    Transition["Shared action/state transition<br/>core/ActionState.lua and action adapters"]
    StateViewer["State viewer"]
    ActionProvider["Action provider<br/>potentialActions = get(state)"]
    Potential["Potential actions + metadata"]
    ChooseAlternative["Choose an alternative action"]
    NewBranch["New simulated branch state"]

    Scenario --> StateViewer
    Scenario --> Replay
    Plan --> SelectStep
    SelectStep -->|identify prefix to replay| Replay
    Replay --> Transition
    Transition -->|state at selected step| StateViewer
    StateViewer --> ActionProvider
    ActionProvider --> Potential
    Potential --> ChooseAlternative
    ChooseAlternative --> Transition
    Transition --> NewBranch
    NewBranch --> StateViewer
```

### Tests use the same scenario machinery

Tests should drive the same scenario, action-provider, planner, and transition
interfaces as exploration. A test can act as the user/player, replay a sequence
of actions, and assert the state and available actions after every step; plan
assertions can inspect the planner result where relevant.

```mermaid
flowchart LR
    Fixture["Scenario fixture<br/>saved or constructed state"]
    Steps["Scripted user/player actions"]
    Runner["Shared scenario/session machinery"]
    State["State after each step"]
    ActionProvider["Action provider"]
    Potential["Potential actions"]
    Planner["Planner<br/>when the test covers planning"]
    Plan["Plan result"]
    Assertions["Assertions after each step<br/>state, actions, and plan as relevant"]

    Fixture --> Runner
    Steps --> Runner
    Runner --> State
    State --> ActionProvider
    ActionProvider --> Potential
    Runner --> Planner
    Planner --> Plan
    State --> Assertions
    Potential --> Assertions
    Plan --> Assertions
    Assertions -->|continue with next scripted action| Steps
```

### Live event reconciliation

WoW events are signals to re-read the client APIs, not authoritative state
updates. Matching planned work is reconciled in place; unexpected or
contradictory changes mark the route stale and wait for an explicit rebuild.

```mermaid
flowchart TB
    Gameplay["Player gameplay"]
    Events["WoW event notification"]
    Handler["HandleAddonEvent<br/>game/FlowUpPlanner.lua"]
    ClientRead["Re-read relevant WoW APIs<br/>WoW/WoWClient.lua / core/IntegrationPorts.lua"]
    Confirmed["API-confirmed state change"]
    Reconcile["Route action reconciliation<br/>game/RouteEventPolicy.lua<br/>RouteActionIntegration<br/>game/RouteActionConfirmation.lua"]
    Installed["Installed route"]
    Stale["Mark route stale with a reason<br/>preserve route; no insertion or automatic replan"]
    User["Human user"]
    Rebuild["Explicit Rebuild action"]
    Capture["Capture current player state"]
    Planner["Build a new route<br/>GoalPlanner"]

    Gameplay --> Events
    Events -->|trigger only| Handler
    Handler --> ClientRead
    ClientRead --> Confirmed
    Confirmed --> Reconcile
    Reconcile -->|matches planned work| Installed
    Reconcile -->|unexpected or contradicted task/input| Stale
    Stale -->|show reason and rebuild action| User
    User -->|explicitly rebuild| Rebuild
    Rebuild --> Capture
    Capture --> Planner
    Planner -->|replace route after successful build| Installed
```

`WoW/WoWClient.lua` proxies live client APIs through the `wow` port in
`core/IntegrationPorts.lua`. `WoW/CharacterSnapshot.lua` captures the character
through explicit readers. The planner passes that capture into
`core/PlayerStateProvider.lua` for normalization; `core/FakeWoWState.lua` only
encodes and decodes exports. Character reads include quest-log snapshots through
`C_QuestLog`, inventory through `C_Container`, level/class/XP and known-spell
or profession APIs, position through `C_Map`, taxi data through `C_TaxiMap`,
and the bind location through `GetBindLocation`. Other ports expose Questie
and LibQuestieDB for quest data, MapWise for route data, and OneForAll for
class-trainer and reagent data. Bookgiver quests are ordinary Questie quests.
The Quests filters can include or exclude quests started by NPC 211022 or
211033 without querying a separate book catalog.

`RouteEventPolicy.ShouldRefresh` currently returns false for event-driven
evaluations. A changed taxi capture, an enabled open-on-login build, catalog
initialization with no route, and explicit user builds are separate build
paths. Until a rebuild occurs, the displayed route is retained but may not be
optimal or complete.

See [offline/README.md](offline/README.md) for simulator commands and
[tests/README.md](tests/README.md) for regression coverage.
