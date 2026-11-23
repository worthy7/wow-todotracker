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

Items that QuestieDB flags MULTI_DROP (cmangos `0x800`, party loot), and
weapons/armor that drop from NPCs or objects, are treated as quest-only drops
when no vendor sells them, for example quest 719's Ryedol's Lucky Pick and
Shadow Hunter Knife. They get no Auction House option and are never collected
before the quest is accepted. Crafted objective gear has no drop source and
stays eligible. Quest-class items and items the client reports as
bind-on-pickup or quest-bound are also excluded from the Auction House.
Items looted only from world objects (no vendor, NPC, or container source) are
quest-only too unless they are trade goods/reagents (item class 5 or 7), since
QuestieDB often mislabels such quest loot as consumables (for example quest
2438's Emerald Dreamcatcher). Object-only books (class 15/1) are BoP: no Auction
House option, but they can still be picked up in advance. The WoW Forever client
has no global `GetItemInfo`, so live bind and class checks use
`C_Item.GetItemInfo` (observed bind type 4 = quest-bound for 8048, 13703, 22434).
Items identified as unique by the localized client tooltip are not offered
as Auction House, vendor, or crafting sources, but may still be collected
before a quest when the other item rules permit it. The tested Forever client
reports item 215824 as `Unique` in its tooltip while
`C_Item.GetItemUniquenessByID` returns the same values as ordinary linen.
Uniqueness can be unknown while item data is unavailable. The planner excludes
purchase and crafting alternatives until uniqueness is known, so some ordinary
items may also lose those options. Rebuild the route after item data loads to
recheck them. Offline state exports do not include item
tooltips, so their uniqueness is generally unknown. OneForAll's book location
supplies missing library-book objective coordinates. The librarian, not the
book container, is the quest starter.

Buying a collect objective from the Auction House costs travel only, with no
per-item activity time. Because candidate locations are chosen by travel, the
planner also checks each Auction House candidate against the closest farm's
travel plus farming time and buys when that is faster.

Items verified as non-unique that QuestieDB lists as sold by friendly vendors are offered as a
vendor source, whatever item-source setting is selected, and buying them also
costs travel only. For example, the Dry Times (116) drinks route to their
barkeeps instead of the quest's hand-in NPC. Vendor-sold quest-class items
remain unavailable before the quest is accepted.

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

Walking legs use terrain-aware yards rather than straight lines.
`core/WalkNetworkData.lua` is a precomputed walking network for the Eastern
Kingdoms and Kalimdor: one node per 250 yd cell of QuestieDB quest
giver/turn-in/objective points, each linked to its nearest neighbours with the
measured length of a MapWise walking route (roads plus terrain grid).
`core/WalkNetwork.lua` snaps both endpoints to their nearest node (within
400 yd) and scales the straight-line distance by the network path's detour
ratio. The builder precomputes every node pair's shortest-path detour ratio
(quantized to 4% steps), so runtime lookups need no graph search. Pairs the
network does not cover use a 1.6x detour factor (the median
measured MapWise/straight-line ratio). Estimates are never shorter than the
straight line, so the planner's straight-line lower bound stays admissible.
Level-goal searches also prune with an optimistic remaining-XP bound: the
cheapest activity time (objectives valued by mob XP plus a share of their
turn-in XP, topped up by XP grinding when offered) that could earn the XP
still needed. It ignores travel, so it is loose when travel dominates.
Candidates are tried nearest-first from the current point, ranked by travel
plus activity time; finished tasks sort last, and ranking only steers the
search, so route costs remain exact. Published search routes reuse each
transition's projected XP and travel costs rather than replaying the route;
explicit prefix replay remains available for offline state inspection.
Blocked prerequisites are rechecked when their quest snapshot or completed
action bits change; travel ranking still uses the current position.
Dungeons are travel regions, not selectable entry and exit tasks. Traveling
from outside to work inside adds a fixed 40 minutes; subsequent tasks in the
same dungeon add no traversal time. Leaving uses the outside entrance as the
starting point with no additional exit traversal cost. A later visit incurs
the entry cost again, while hearthstone travel uses the normal bind-point
rules. The first mapped entrance represents the approximate interior location
for a dungeon; the entrance does not locate objectives or the exit inside it.
Travel rows show entry and exit guidance, but exit navigation is manual.
Timed-quest priority can reorder tasks and hence change travel between regions.
The model encourages grouping dungeon work but does not guarantee one visit.
When the client reports an instance, starting a route uses its matched recorded
entrance as the approximate origin; this requires a matching dungeon and usable
entrance coordinates. Automatic recognition and advancement need further live
client verification. To check a client build, run both commands inside
an instance and just outside the same instance and compare the results:

```text
/run local b,t=IsInInstance();local n,_,_,_,_,_,_,id=GetInstanceInfo();print("TTF",b,t,n,id)
/run local m=C_Map.GetBestMapForUnit("player");local p=m and C_Map.GetPlayerMapPosition(m,"player");local ok,c,w=pcall(C_Map.GetWorldPosFromMapPos,m,p);print("TTF",m,p and p.x,p and p.y,ok,c,w and w.x,w and w.y)
```

Behavior across instances and client builds remains unverified. Instance
identity and the availability and coordinate context of the map/world
position determine whether starting-inside detection and exit reconciliation
can safely use these APIs.
On the user's WoW Forever client, The Hall of Thanes reported `party`, instance
ID 3065 and no player map position inside; just outside, it reported `none`
and an Ironforge map position. OneForAll names the dungeon "Hall of Thanes",
without the leading "The". This is an observation for that instance and
build, not confirmation of behavior in other dungeons or builds.
Quests whose objectives OneForAll notes as
outside the instance (The Deadmines' 167 and 168) are routed in the open
world, because QuestieDB places inside and outside mobs on the same zone map.
Rebuild the data after QuestieDB or MapWise updates with
`lua offline\build_walk_network.lua` (about 40 minutes of MapWise
measurement; `--continent`, `--cell`, `--radius`, `--neighbors`, and `--out`
adjust the build). `--reuse` recomputes only the detour ratios from the
measured edges already in the output file (about 20 seconds).

Until the first goal-complete solution is published, the route list shows the
build stages as rows: collecting tasks, the travel-time model, the initial
nearest-first order, and (when goals are enabled) the goal search. Each row
shows its percentage (live goal, depth, state, and prune counts for the
search), then a check and the time it took. A nearest-first draft list
may be shown below them, and the header and outcome label mark it as a draft
whose goals are not checked yet. Travel-model lookups made after the hub
matrix pass no status text, so they do not overwrite the current phase status.

The TomTom arrow, Blizzard waypoint, and optional MapWise route all target
the place to walk to now: the boarding flight master, boat or zeppelin dock,
or tram station when the planned travel to the task starts with transport
(the first leg of `RouteOrdering.TravelPath`), otherwise the task location
(or a dungeon entrance). No display follows a precomputed path. MapWise's
path checkpoints are turned off, so while its route is active its waypoint
marks the same destination. The target is re-evaluated on
`PLAYER_CONTROL_GAINED` (landing), `ZONE_CHANGED_NEW_AREA`, and
`PLAYER_ENTERING_WORLD`, and every display is retargeted when it changes.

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

The search explores routes up to 1000 actions deep, enough for long leveling
routes such as level 1 to 23 with one Deadmines visit. When it finds a partial
route, it shows it while continuing to look for a faster one or a complete
route, until the search finishes or reaches the **Route search time limit**
in Settings (default 10 minutes; 0 means no limit; a change applies to a
running search). If the limit is reached before any route is verified, the
ordering preview stays in the list, marked unverified.
Complete its steps and rebuild to plan the remaining work.

The **Task grouping** button in Target Goals controls area sweeps:
- **Clustered** (default): from any pickup, objective or hand-in, the route
  keeps doing the nearest eligible one within the **Area sweep size** (in
  Settings; default 200 yards) of the previous, up to four times that from
  where the sweep started. It picks up every nearby quest, does nearby
  objectives (for example, all Deadmines objectives at once) and hands in
  completed quests together. The order inside an area is a short walk the
  search does not branch on; it only decides which area to visit next, which
  makes it much faster. Optimality is not proven. Completed quests can be held
  safely because reward XP is fixed at turn-in by the level difference, not by
  when the objectives finished.
- **Off**: every task is planned individually.

Planning enforces the 40-quest log: a pickup waits until hand-ins free a slot.
Held quests that the route never works on do not take planner slots. If they
would overflow the real log, the build status names the first step where you
need room and lists those quests easiest to take again first: started by an
item in your bags, then by a quest giver the route visits, then quests without
objective progress.

When a quest objective has no known location, the planner can use locations
from its other objectives as an approximate search area. This is an assumption,
not a confirmed location; the route and Target Goals identify it as approximate.

Right-click a quest task in the route or Target Goals and select **Blacklist
quest** to exclude all its stages, including objectives and turn-ins for
accepted quests. This does not abandon the quest. Its steps, plus any steps
that depend on them, are removed from the current route immediately. Only the
location choices next to the gap are updated; the route is not rebuilt. If a
build is running, it keeps the stripped route visible and its search restarts
without the quest, so the result never depends on it. Abandoned
quests and other out-of-order changes are removed from the route the same way.
Use **View blacklist** on the Quests tab to remove an entry.

Timed quests (escorts, timed deliveries) are pinned to the top of the route
while their timer runs, with a `TIMED ~M:SS left` prefix. If the timer runs
out, the failed quest leaves the route and appears in Recommended Abandons so
it can be abandoned and picked up again.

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

The route window shows that metadata at the right of the "Quest log:" line:
what the displayed list is (optimal route, best found, partial route,
unverified preview, outdated, or still searching) and why the search stopped
(time limit, depth limit, search/queue limit, stopped by you, no further task
doable, or task clustering preventing a proof). Hover it for candidate and
state counts.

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
`C_QuestLog`, inventory through `C_Container` (bank containers are scanned only
while the bank is open and saved per character as the last seen bank contents;
bag items needed by the loaded Target Goals get a "Do not sell" tooltip section
and a chat warning if sold to a merchant, see `game/QuestItemKeep.lua`),
level/class/XP and known-spell
or profession APIs, position through `C_Map`, taxi data through `C_TaxiMap`,
and the bind location through `GetBindLocation`. Other ports expose Questie
and LibQuestieDB for quest data, MapWise for route data, OneForAll for
class-trainer and reagent data, and (optionally) Auctionator for the Auction
House and recorded vendor prices shown on item tasks' source option cards (each card is clickable to navigate to that source).

Quest master data comes from `core/QuestieData.lua`, one adapter shared by the
addon and the offline runner. It reads LibQuestieDB records plus Questie's
static policy tables (quest blacklist, quest-tag corrections, and DropDB drop
rates). Like `QuestieDB.IsDoable`, it also hides the Scourge Invasion and AQ
War Effort event quests when Questie's content-phase flags mark those events
inactive for the client flavor (both are inactive on Forever). Quest availability is ToDoTracker's own projection of the character
snapshot (`ToDo.AvailableQuest.CaptureProjection`), not Questie's runtime
available-quest cache, so Questie user settings (for example hiding low-level
or repeatable quests) and manually hidden quests do not change planning. The
remaining live-only inputs are the client's `C_QuestLog.GetQuestTagInfo`
(dungeon classification for quests without a Questie tag correction) and
Questie's TrackerData, Phasing, and QuestXP modules. Polestar is optional: ToDoTracker never loads
or requires the Polestar addon. Only when Polestar is already loaded (its
Polestar_QuestDB data loads on demand through Polestar's own loader) does it
act as a fallback; otherwise those objectives stay on the sibling-objective
approximation or remain unmapped. Polestar
fills an objective's locations, target names, or start/hand-in records only
where QuestieDB has none. It adds a missing objective only when every
QuestieDB objective for that quest
matched a Polestar objective. Polestar never overrides QuestieDB data, only
live-frame Polestar spawns are used, and its points and details are labelled
"Polestar" in Task Explorer. Bookgiver quests are ordinary Questie quests.
The Quests filters can include or exclude quests started by NPC 211022 or
211033 without querying a separate book catalog.

`RouteEventPolicy.ShouldRefresh` currently returns false for event-driven
evaluations. A changed taxi capture, an enabled open-on-login build, catalog
initialization with no route, and explicit user builds are separate build
paths. Until a rebuild occurs, the displayed route is retained but may not be
optimal or complete.

See [offline/README.md](offline/README.md) for simulator commands and
[tests/README.md](tests/README.md) for regression coverage.
