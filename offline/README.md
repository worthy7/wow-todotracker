# Offline planner tools

The browser scenario explorer and the service-level tests run production Lua
code through a **stateless planner service** ([planner_service.lua](planner_service.lua)).

Core ideas:

- **Requests carry state.** Every operation takes a TTFW1/TTFW2 state export
  and returns results that include the resulting state export. The server
  keeps no session, task history, or undo stack — the browser (or test) owns
  its own history and "undoes" by resending an earlier export.
- **A Runtime is a performance cache, not a session.** One long-lived runtime
  per server process loads QuestieDB and MapWise master data once (cold startup
  takes tens of seconds with the installed dataset), then re-seeds the FakeWoW player state from a request's export
  whenever it differs from the previously seeded one. Identical consecutive
  exports skip re-seeding. The runtime shares route settings and planning
  logic with the addon without loading its windows or event bindings.
- **Full-plan builds are async jobs.** `POST /api/plan` returns a job ID
  immediately; the server advances the build coroutine between requests, so
  `GET /api/plan/job` polls stay responsive and report live progress. One job
  runs at a time; state operations during a job return 409. A job can be
  paused and resumed with `POST /api/plan/pause` and
  `POST /api/plan/resume`; cancellation remains available to API clients.
  Optional lightweight search events can be read from `/api/plan/events` using
  a sequence cursor; the server retains a bounded 20,000-event ring per job.
  Submission queues the job without loading the character. The first run may
  briefly block on cold master-data initialization; subsequent planning work
  yields cooperatively.

## Web API

| Endpoint | Method | Purpose |
|---|---|---|
| `/api/states` | GET | Named state exports from [states.json](states.json) |
| `/api/state` | POST | Seed a state (optionally replay raw simulation actions); returns the snapshot |
| `/api/goals` | POST | Goal candidates for the supplied state |
| `/api/objectives` | POST | Goal breakdowns for selected goal IDs |
| `/api/tasks` | POST | Available tasks ranked by transport-aware travel time |
| `/api/task/apply` | POST | Simulate one task; returns the new state plus refreshed snapshots |
| `/api/candidates` | POST | Planner candidate preview at the supplied state |
| `/api/candidate/apply` | POST | Apply one planner candidate; returns the new state |
| `/api/plan` | POST | Start the async full-plan build job |
| `/api/plan/job` | GET | Poll job status, progress, and the finished plan |
| `/api/plan/events?after=N` | GET | Read bounded optimizer playback events after sequence N |
| `/api/plan/pause` | POST | Pause the active plan job without discarding its search |
| `/api/plan/resume` | POST | Resume the paused plan job |
| `/api/plan/cancel` | POST | Cancel the running job |

Plan submissions may set `captureSearchEvents` to include lightweight progress
and incumbent-route events. Every POST body includes `state` (the TTFW export)
and may include `settings` (planner settings override, including
`constraints`). The finished plan
snapshot includes a state export for every route step, so inspecting the
state at a plan step is just another request with that export.

## Browser scenario explorer

Start the local server with:

```powershell
lua offline\fakewow_web.lua
```

After changing Lua code, stop and restart the existing server, then refresh the
browser. Lua modules and the master-data runtime remain loaded for the life of
the server process; refreshing the page alone does not load updated planner or
coordinate-conversion code. Do not start a second server on another port.

Install the LuaRocks dependencies if they are not already available:

```powershell
luarocks install luasocket
luarocks install lua-json
```

The offline tools require Lua 5.1, LuaSocket, LuaJSON, and the sibling
QuestieDB, Questie, and MapWise addons. Questie's existing LibDeflate library
provides pure-Lua zlib decompression; no native zlib build is needed. The web
server binds only to `127.0.0.1`.

Open the printed localhost URL and choose a starting state, or paste a
TTFW1/TTFW2 state export. The built-in `level1` Human Paladin uses the same
Elwynn world position as the saved `lvl1human` export, rather than the map
center; its class and other template settings remain independent.
Refreshing the same tab keeps the pasted export, target selection,
planning-horizon input, task-source choices, search text, and search
diagnostics. It does not reload a character or restore route history.
**Complete all tasks** makes every task from the selected sources required;
the planning horizon caps quest levels from the starting player level, and the
cap does not grow during search. A quest above the cap is kept when an
in-window quest's chain depends on it. Known out-of-range quests are filtered before
starter classification and location lookup. **Reach level** considers every
task source, makes eligible tasks optional, and stops at the selected level;
quest data loads automatically through that level, without manual source
filters or a planning-horizon setting. Goal discovery identifies possible
targets; the manual candidate view then uses `GoalActionProvider` to show
actions applicable at the current simulated state. The preview uses
`TravelTimeModel` to resolve a stop among its candidate points from the current
simulated position, then `GoalActionCost` to show task and transport-time
estimates separately. Manual candidate traversal sends its original search
state and the selected route-key/travel prefix back to the planner, so each
preview follows the same branch and action order as optimizer search. The
displayed branch order is not a recommendation of a globally optimal next
action.
For an incomplete reach-level goal, the web planner also offers a `Get XP`
grind action when no other action is currently applicable; optimization uses
the same fallback. The live game planner is not changed by this web-first
behavior.
Non-blocking warnings for available actions, goal discovery, and goal
breakdowns are under **Diagnostics** beside each result. Errors stay visible.
**Unmapped planner items** lists actual mapping failures. For quest starters,
it shows the quest ID, sources checked, and lookup reasons when recorded.
Pickups without a recorded acquisition location are skipped rather than listed
as mapping failures. Questie's automatic blacklist also excludes new pickups
independently of the PvP filter. Quests already in the log can still contribute
their objectives and turn-ins when those can be planned.
Before optimization, the planner prepares quest locations and stages for
potential unlocks within the planning horizon. Records with both level fields
set to zero and explicitly empty finisher and objective lists are skipped as
new pickups, without hiding quests already in the log. Search still checks eligibility
against each simulated state. Unknown quest levels are excluded and reported
once with their quest IDs under **Diagnostics**.

In **Complete all tasks** mode, the task-source checkboxes control goal
discovery, available actions, action application, and optimization using the
addon's planner settings. Unless changed in the current tab, selections
reflect the state's settings. Changing a source clears stale candidate
actions; refresh candidates or optimize again. Route history is kept. In
**Reach level** mode, saved source selections remain untouched but are ignored
while all sources are considered.
Disabling Mob-drop quests excludes item-started quests whose starter drops from NPCs,
including quest 91741 (Nibbled-On Book, starter item 247834). This does not disable
progress on an already accepted quest; active quests have their own source filter.

Points are already resolved to world coordinates before reaching the planner.
The shared `WoW/WorldContext.lua` adapter performs client location/movement
capture; offline provides its map API implementation. Pure distance and movement
cost calculations live in `core/WorldGeometry.lua`. `WorldContext.CaptureTravel`
supplies cached transport definitions, movement, faction, and flight knowledge
explicitly to the travel model. The library never falls back to the currently
seeded character, saved profile, or master catalog; incomplete inputs are errors.
An unavailable travel estimate is reported without relabeling the task action
as invalid. Flight paths become usable only after a simulated discovery
action; its approach uses the previously known network, while later legs can
use the newly learned path.

Applying an action simulates travel to its destination and completion, advances
the browser's local route history, and sends the
new export with later requests; Undo steps back through that local history.
The Selected state panel stays in view while scrolling through the route and
available actions. On narrow screens it pins above the route. Expand and
scroll the panel itself to inspect long quest logs or other state details.
The Quest log shows the selected step's active quests, used log slots, and
turn-in status. Names and objective descriptions can come from QuestieDB;
progress counts come from the simulated character, not the catalog. Display
data is returned alongside the state export and does not change it.
The quest log opens by default and shows quest IDs alongside titles. Switching
route states updates the entries without changing whether the log is expanded.
Expand **Completed quests** below the quest log to see the selected state's
completed quest history, with titles when available and quest IDs.
Both lists and quest pickup, objective, and hand-in route rows show the minimum
required player level and the quest's own level from QuestieDB. Missing levels
are shown as unknown.
Inventory and Bank show item names from the local QuestieDB catalog alongside
item IDs and the selected step's stack counts. Unknown items still show their IDs.
State summaries and action destinations (including route history and tooltips)
show their supplied coordinates alongside location names. UI-map coordinates
are labeled with their map ID and displayed as percentages; world coordinates
are labeled with their continent ID and kept in world units. Both are shown
when supplied. Missing coordinates are explicit; the browser does not infer a
map position from world coordinates. Valid world coordinates are enough for
route planning even when the export has no UI-map position.
Between states, manual and optimized route actions have icons next to their
titles, including `!` for quest pickups and `?` for turn-ins.
Each action shows the planner's estimated travel time and the straight-line
distance between the two states when both have world coordinates on the same
continent. The distance is not the length of the route traveled.

The offline `C_Map.GetWorldPosFromMapPos` adapter converts MapWise terrain
bounds (west/north) into the client's vector ordering (north/west). Character
exports and MapWise route/transport points stay in that client ordering; they
must not be swapped to compensate for an adapter error. On 2026-11-20 the user
confirmed that UI map 1429 at `(0.4817, 0.4294)` returns continent `0` and
approximately `(-8933.465, -136.484)` in their live Forever client. The
service regression checks that point and that Deputy Willem is the nearest
available action from `lvl1human`. This observation verifies that map point,
not every map/instance transform or every other client build.

The runtime caches the latest candidate preview by its full state export
(including settings), so applying an already displayed action does not rebuild
that preview. Responses are copied; caller edits cannot change cached actions.
The transport hub matrix is reused only while its network and movement inputs
match; per-build callbacks and point-access caches remain independent.
Candidate previews skip pairwise travel lower bounds used only by full search.
Cold startup still loads the installed game data, and changed states still
require quest eligibility evaluation and task collection.
Shared item-source collection caches static QuestieDB drop locations, not
character decisions: bag counts, professions/recipes, auction eligibility, and
current position remain fresh. Candidate location/source preparation is shared
with the addon, not a browser-only shortcut. Collection still assembles future
quest stages on changed states; this is not yet a fully incremental collector.
During route search, projected quest discovery reuses a shortlist per player
level. Quests whose minimum acceptance level is above the player's level are
not rechecked until the player reaches that level. Same-level prerequisite
changes still trigger eligibility checks for the shortlist.
The Target Goals flow puts the target mode and applicable path options before
**Load tasks**, shows the loaded goals and task requirements, and enables
**Build route** only while that loaded snapshot still matches the selected
state and options. While a plan job is running, **Build route** becomes
**Pause**; pausing preserves the current route and search, and the same
control resumes that job. State selection and route navigation remain
available during a build. Those requests use a separate runtime so they
cannot change the state being searched. Planning settings remain editable;
changing them stops the current search and prevents using its result. If
target-task inputs changed, load tasks again before building a replacement
route. Selecting a planned step switches to that step's captured state export
and refreshes the candidates.
Build route can also capture a bounded search tree (up to 1,000 trace entries).
Expand its branches to inspect costs, lower bounds, duplicate state prunes,
incumbent improvements, and branches cut by the current best, or open the
captured trace as JSON in a new tab. The export includes the run's stop reason,
expansion counts, active branch and remaining candidate/travel choices at the cutoff,
run-wide counts for memoized-state, lower-bound, and incumbent-branch prunes,
and the best route found, even when the tree itself is truncated. Tree capture
is diagnostic and can be disabled when timing the planner. Capturing a tree
also applies the configured expansion limit; if reached, any returned route
is explicitly marked as unproven. Uncheck capture to run an unlimited search.

The separate **Open optimizer visualizer** tab polls the running job's
lightweight event stream. Open it before or during a build; playback follows
the explored branch and brightly highlights the complete latest best route.
Pause, step, scrub,
zoom, or pan the visualization without pausing the optimizer. **Fit graph**
zooms out to show all currently explored branches; the mouse wheel can zoom out
further when needed. **Save trace**
exports the events as JSON; the visualizer can replay that file later with
**Replay trace**. Event capture is enabled by default and emits progress
snapshots every ten expanded states plus incumbent and lifecycle events. The
server keeps only the newest 20,000 events per job; a viewer that falls behind
is told when its live trace has a gap. This event capture does not calculate
additional planner bounds.

## Service API for tests and scripts

Service-level tests exercise the same stateless operations. Focused Lua tests
may still load core modules directly to isolate a behavior.

```lua
local service = dofile("offline\\planner_service.lua")
local states = service.LoadNamedStates()

-- Cheap, fully stateless action preview (no QuestieDB/MapWise load):
local preview = service.PreviewActions(states.lvl1human, {
  { type = "setCombat", inCombat = true },
})

-- Master-data runtime; operations take and return state exports:
local runtime = service.NewRuntime()
local goals = runtime:get_goals(states.lvl1human)
local applied = runtime:apply_task(states.lvl1human, "quest:33:accept")
local tasks = runtime:get_tasks(applied.stateExport)
local plan = runtime:build_plan(applied.stateExport, { settings = ... })
```

## Inspecting a provided state

Use the state inspector instead of assembling ad hoc service calls when a
Questie task is missing or unexpectedly ranked:

```powershell
lua offline\inspect_state.lua nearby_quest_not_available
lua offline\inspect_state.lua tests\character_state.txt --top 15
```

It reports the state position and available tasks ranked by travel time, lists
quest tasks that enter as the planning horizon is widened, and probes the next
few player levels with a wide horizon to expose level-gated tasks. Use
`--horizons N` and `--levels N` to control how far the diagnostic probes go.
The default report
uses the task snapshot's travel-time order; add `--preview` for the more
expensive exact planner candidate order at the current and first widened horizon.

The online addon's WoW client is the authority for live state. It reads
snapshots and observes events through the live WoW adapter; it does not use
FakeWoW or apply simulated actions to the real character. Offline and online
runners share the Lua state and planning logic in [core/](../core) while
supplying different state sources.
