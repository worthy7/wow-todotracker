# Offline planner tools

The browser scenario explorer and the service-level tests run production Lua
code through a **stateless planner service** ([planner_service.lua](planner_service.lua)).

Core ideas:

- **Scenario requests carry state.** Each scenario operation takes a TTFW1/TTFW2 state export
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
| `/api/world` | POST | Quest locations and MapWise outlines for a quest-level range; optionally projects quest eligibility for a character state |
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
| `/api/plan/map` | GET | Read retained candidate locations, map geometry and latest best route for the current job |
| `/api/plan/pause` | POST | Pause the active plan job without discarding its search |
| `/api/plan/resume` | POST | Resume the paused plan job |
| `/api/plan/finish` | POST | Stop optimization and return the best route found |
| `/api/plan/cancel` | POST | Cancel the running job |

Plan submissions may set `captureSearchEvents` to include lightweight progress
and incumbent-route events. Scenario POST bodies include `state` (the TTFW export)
and may include `settings` (planner settings override, including
`constraints`). The finished plan
snapshot includes the character state after every route step, so inspecting
the state at a plan step is just another request with that state's export.
Because routes can run to thousands of steps, step snapshots are
delta-encoded ([route_state_deltas.lua](route_state_deltas.lua)): the first is
sent in full, and each later one is `{ deltaFrom, delta, questLog?, itemNames? }`
where `deltaFrom` is the 0-based index of its base snapshot and
`delta = { set, unset, entryChanges }` lists changed top-level fields and,
for ID-keyed maps (quests, bags, flight paths, ...), only the changed entries.
`questLog`/`itemNames` are omitted when unchanged, and no per-step export
string is sent; the browser rebuilds each state and encodes it on demand.
Step snapshots also omit the master recipe catalog (the runtime keeps the
catalog it was last seeded with, and a state without one keeps that cache) and
the titled completed-quest list (`state.completedQuests` still lists the IDs;
the browser takes titles from earlier quest-log entries). The finished plan
response is streamed.

In-game route searches optimize until the user stops them and retain the best
verified route found. The Task Planner also supports pausing and resuming a
search; offline jobs remain unlimited unless a diagnostic expansion limit is
explicitly supplied.

## Zone Guide hub data

The Zone Guide uses baked quest-level statistics to identify hub zones. To
regenerate the data after updating QuestieDB or MapWise, run this from the
repository root:

```powershell
lua offline\generate_zone_quest_level_data.lua
```

The generator reads Questie pickup tasks, deduplicates each quest per UI map
ID, and records the median known quest level and population standard deviation.
Unknown quest levels are counted but excluded from those calculations.
QuestieDB supplies the quest locations and zone-to-map projection; MapWise is
used only to label maps. Maps without a MapWise name are excluded rather than
treated as zones. The current catalog has 49 named maps from 4,746 pickup
quests; 24 starts projected to unnamed UI map 1415 and are retained in the
generated exclusion counts.

A map is considered a hub when its median quest level is at least 25 and its
population standard deviation is at least 15. In the current data, this
classifies the six capital maps (1453-1458) and none of the other 43 named
maps. The median gate matters: a standard-deviation-only rule would also
classify Tirisfal Glades, Dun Morogh, Moonglade, and Mulgore. Among maps with a
median of at least 25, the lowest capital standard deviation is 16.83 and the
highest non-capital value is 12.83. Reassess the thresholds if regenerated
catalog data materially changes these distributions.

## Resumable Northshire quest route

The separate CLI profile builds an all-quest route for a fresh level-1 Human
Hunter using the Elwynn position from the `lvl1human` seed. It searches
Questie-effective quest levels in ascending tiers. Questie `questLevel = -1`
records scale with the simulated player level, bounded by `requiredLevel`;
genuinely missing levels are deferred until known tiers are complete. Nearby
hostile-NPC levels are not substituted as quest levels.
It treats `nextQuestInChain` as a predecessor gate
for this all-task route so a successor cannot make its predecessor unavailable.
It ignores Questie's `requiredMaxLevel` metadata as a hard availability gate;
minimum player levels, prerequisites, and strict quest-level tiers still apply.
The active tier is chosen from required tasks currently actionable under the
simulated quest-availability and prerequisite gates, so an unavailable
lower-level task does not block an actionable higher-level task.
It excludes class-skill and flight-path tasks, and
optimizes travel only (activity-time estimates remain visible but have zero
search weight). For planning only, every baked taxi hub is treated as usable;
the character's saved flight-path state is not changed, so the real character
still needs to unlock those paths. This is an optimistic model, not an
in-game-ready route without that initial unlock detour.

Run the job from the repository root:

```powershell
lua offline\quest_route.lua run
lua offline\quest_route.lua status
lua offline\quest_route.lua stop
lua offline\quest_route.lua resume
lua offline\quest_route.lua reset
```

`run` (also the default command) loads the saved state and best route when
present, otherwise it creates the fresh seed. `stop` writes a cooperative
signal for the running process; issue it from another terminal. `resume`
restarts search from the saved incumbent rather than serializing the DFS
frontier. `reset` removes the saved job so the next run starts fresh. The
default route viewer at `/quest_route.html` reads `quest_route_job.json`.
While the local web server is running, the Human starter route is available at
`/quest_route.html?profile=human-starter-1-5`; it reads
`human_starter_1_5_job.json`. Both viewers are linked from the scenario
explorer. A budget-limited or stopped route is explicitly labeled as best
found, not proven optimal. Transient Windows file-sharing locks while the
viewer reads the job are retried briefly; persistent write errors still fail
explicitly.

The route viewer's **Choose JSON from offline folder...** button opens a local
file picker. Select any saved quest-route job JSON to inspect it; the browser
reads the file locally and does not upload it. The selected file must use the
saved route-job format.

The profile uses Hunter for class-specific quest eligibility and disables
class-skill tasks. Class restrictions are applied when the Questie-backed
planner data exposes them.

## Human starter levels 1-5 baked order

This separate profile builds a route from the same `lvl1human` Northshire
position, targets level 5, and uses a generic class identity: all
class-gated quests and class-skill tasks are excluded. It starts with no
professions or learned recipes and excludes crafting. When an item has a
vendor or Auction House source, farming sources estimated at 50 or more
expected kills are removed; farming remains available if there is no such
alternative. Search still optimizes travel time, and assumes all baked taxi
hubs are usable. The resulting order is a generic starting profile, not a
character-specific route or a proven optimum.

It uses its own job and stop files, so it does not overwrite the existing
Human Hunter route:

```powershell
lua offline\quest_route.lua run human-starter-1-5
lua offline\quest_route.lua status human-starter-1-5
lua offline\quest_route.lua stop human-starter-1-5
lua offline\quest_route.lua resume human-starter-1-5
lua offline\quest_route.lua export human-starter-1-5
lua offline\quest_route.lua reset human-starter-1-5
```

`export` requires a saved best route with an XP trace reaching level 5. It
writes the data-only `TDT-ORDER-V1` profile to
`human_starter_1_5_order.txt`. In WoW, open the Task List's
**Options > Import baked order...**, paste that file, then choose the
new **Baked: Human starter (levels 1-5)** sort. The baked route supplies only
task IDs and their order; only matching tasks from the current live Task List
are shown, with live progress and locations unchanged.

Plan jobs also accept `searchAlgorithm` (`depthFirst`, `aStar`, or `dijkstra`),
`searchOrder` (`nearest` or `input`), `seedWithGreedy`,
`readyQuestDelayPenaltyWeight` (0 through 1), and
`minimumImprovementSeconds`. A bounded service-level diagnostic can set
`maxExpansions` without enabling `captureSearchTree`; capturing the tree is
optional and can add memory overhead. The ready-quest delay penalty affects candidate
ranking only; it never changes route-time estimates. A nonzero minimum
improvement can prune a slightly better route and therefore does not prove
optimality.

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

Route search optimizes the complete selected task pool. Search controls change
the route search without reloading task sources.

The Scenario Explorer also contains a read-only **Zone Guide prototype**.
Choose a saved state (the latest state is selected by default when present)
and load the guide; its first zone is the saved player map when available. The
zone selector then allows browsing elsewhere. It separates tasks available in
that character snapshot from all-level Questie location hints, including quest
starters linked to objectives in another zone. Catalog hints are filtered by
the shared quest-availability evaluator for the selected character, while
retaining quests outside the character's current level range. Character-scoped
location hints come from the cached `MasterDataCatalog` quest-task plans and
the shared `QuestieSources` resolver used by live quest-stop collection. Direct
NPC quest givers that are friendly only to the opposing faction are also
excluded.
Catalog associations do not prove a required quest chain or that a quest is
currently actionable. If the state has no player map position, choose a zone
manually after loading.
The zone dropdown marks a zone **Not ready** when its “Pick up before
arriving” section has any catalog hints, and **Ready** when it has none.
Ready zones sort by average known quest level (easiest first, shown with the
strongest green); not-ready zones follow, and zones with no guide entries are
shown as complete at the bottom. This is a strict guide-hint status, not proof
that a suggested quest is currently available or required.
Item source points (NPC drops, object drops, and vendors) are not treated as
zone-exclusive preparation hints when QuestieDB maps the required item to
more than one zone. A source found only in one catalogued zone remains a
location hint.
QuestieDB objectives inside a dungeon are grouped under that dungeon rather
than the parent outdoor map. Any displayed map point is the known dungeon
entrance; it does not claim to be an interior objective coordinate.
Profession skill levels come from the state; vendor recipes, trainers, and
skill-up locations are not yet exposed by this offline guide.

The **offline world quest map** link opens a separate map without requiring a
character export. It defaults to quest levels 1–62 and uses QuestieDB's quest
levels for the inclusive range filter; unknown or dynamic levels can be
included separately. Click a marker
for its quest, source, UI-map coordinates, quest level and minimum player
level. Hover and selection show how each location was derived: QuestieDB's
NPC or object, item and its NPC drop, object drop, vendor or container chain,
or event/extra-objective coordinates. These are
catalog sources, not confirmation that the source is currently available.
The **Pickup sources** checkboxes filter individual pickup locations: NPC quest
givers, mob-drop items, object quest givers, object-drop items, vendor items,
and other/unknown sources. Items obtained via containers are
classified by the container's mob, object or vendor source. The main Pickup
checkbox still hides all pickups; turn-ins and objectives are unaffected.
NPC quest-giver markers are not checked for friendliness to the character.
Markers can be colored by task type or by a fixed level 1–62 gradient,
independent of the loaded range; level 62 and higher share the top color, and
unknown and dynamic levels are gray. The fixed 0–30+ minute **Quest completion
time** gradient adds estimated kill and collection activity to travel from a
pickup through mapped objectives to a turn-in at the baked network's reference
walking speed. It assumes no progress and uses quest level as player level
(capped at 60); an unknown quest level omits the mob-level adjustment. Known
objective counts and the selected direct mob source's QuestieDB drop rate feed
the same activity estimator as the planner. Unknown counts use one activity,
and unknown drop rates use one activity per item; the tooltip flags these
fallbacks and shows walking and activity separately. Direct vendor purchases
have no activity time. Container drops do not use the container's mob drop rate
as the rate for its contents. It greedily picks locations by walking distance,
so it is not an optimal route; transport, other activity types, restrictions,
shared quest objectives and character state are not included. Missing or
unsupported objectives and quests without a single-continent walking itinerary
are gray (unknown). Mouse wheel zooms up to 100× and
dragging pans. Local MapWise zone boundaries are
approximate outlines, not terrain imagery; hovering shows the zone under the
cursor and markers whose centers fall inside the displayed square. The first request initializes the
local master catalogs and can take time; broad ranges can produce large
responses.
World-map JSON is sent in chunks to avoid holding the entire large response
in the server's memory at once.

## Quest route boundary analysis

The offline world map's **Outside → inside route steps** panel computes
outside-to-inside transitions from the selected per-quest itineraries. Switch
to **Cursor: center** to preview the radius circle under the pointer, then click
the map to set or reposition its center. The center cursor stays active until
switched back to **Cursor: map**; Escape also exits it. Dragging still pans.
Adjust the radius with the slider; zoom in to see small radii clearly at
world scale. Results show the quest ID and level, the
immediately preceding outside pickup/objective, and the inside objective or
hand-in. A quest must start outside the circle; every later outside-to-inside
stage transition gets a row. This is based on the currently loaded quest-level
range and selected catalog itinerary, not all possible objective-source
alternatives or character-specific availability. The map draws an arrowed line
from each outside step to the adjacent step that enters the circle, when both
locations are on the currently displayed world map. Arrow colors use five-level
bins relative to the lowest quest level in the current result set; unknown
levels use gray.

The same calculation is available from the command line. The center uses the
world-map normalized coordinates (`x` and `y`, each from 0 to 1) displayed by
the map panel after choosing a center. The map and CLI list both entries into
and exits from the circle, with arrows showing the quest-step direction;
routes that stay inside or outside are omitted:

```powershell
node offline\route_crossings_cli.js offline\route_data.json Azeroth 0.458000 0.699000 100
```

Replace the example world, coordinates, radius, and catalog path with the
desired values. The CLI prints a Markdown table of all boundary crossings.
Use `-` instead of a catalog path to read catalog JSON from standard input.
The calculation is shared by the browser and CLI in
[route_crossings.js](route_crossings.js).

The world map also builds a directed zone-transition graph and a quest list
from the currently loaded level range. Each adjacent zone change in a mapped
quest itinerary is an arrow labeled by quest on hover; edge color is a quest
level gradient. The accompanying list is sorted by quest level and can be
downloaded as CSV. Elwynn Forest is marked as the Northshire level-1 Human
start from the `lvl1human` seed used by [quest_route.lua](quest_route.lua).
This is a catalog relationship view: it does not apply prerequisites, faction
or character eligibility, and it does not prove a route is playable. Quests
without mapped itineraries cannot contribute edges; map names use the loaded
MapWise locale where available.

To export character-independent data for an external route solver, run:

```powershell
lua offline\dump_route_data.lua offline\route_data.json 1 60 false false
```

The arguments are the output path, minimum quest level, maximum quest level,
whether to include unknown-level quests, and whether to include PvP quests.
The dump uses the installed QuestieDB and MapWise catalogs through the shared
Lua runtime; it does not use character availability or planner state. The
versioned JSON contains mapped quest tasks and levels, projected points,
precalculated per-quest travel paths, source metadata, quest-chain metadata,
zone names, MapWise map geometry, and QuestieDB/MapWise TOC fingerprints. It
can be cached by those fingerprints and used as input to an offline solver.

## Independent static Zone plans

Build the bundled in-game Zone plan profiles with:

```powershell
powershell -ExecutionPolicy Bypass -File offline\build_zone_plans.ps1
```

This exports quests from levels 1 through 60, includes unknown-level quests,
and excludes PvP quests, then writes `game\ZonePlanProfiles.lua`. The export
uses the shared `MasterDataCatalog` quest-task plans that the live addon uses
for matching objective identities. It does not read `offline\states.json` or
any character snapshot. QuestieDB and MapWise must be installed beside this
addon; Python and OR-Tools are also required. Install the optional solver with
`python -m pip install ortools`. By default, two independent zones are searched
concurrently with CP-SAT. Set `-Solver cp-sat|bnb|routing|race` to choose a
backend; `cp-sat` is the default. `race` runs CP-SAT, exact branch-and-bound,
and OR-Tools RoutingModel concurrently on the same route objective and
constraints for each selected zone. The searches cooperate through a shared
best feasible route: RoutingModel publishes improvements as it finds them,
branch-and-bound adopts them while searching, and CP-SAT can stop once its
lower bound proves a shared route optimal. Use
`-ParallelZones 1` for a single-zone-at-a-time run or `-SecondsPerZone 30` to
cap each backend's search. Without a time limit, CP-SAT and branch-and-bound
run until they prove optimal; RoutingModel has a 300-second limit by default
and does not prove optimality. For example, use
`-OnlyArea map:1444 -ParallelZones 1 -Solver race` to compare all three on
Feralas. Use `-PriorityArea map:1446` to schedule Tanaris before other pending
areas (repeat the option to prioritize more than one area). This only changes
queue order; the saved route is replaced only when a strictly better one is
found. `-OnlyArea` initializes and searches only the requested area, preserving
existing profiles for other areas unchanged; areas without a saved profile
remain unbaked until a later run.
Branch-and-bound explores ready actions by phase—pickup, objective, then
turn-in—and uses its travel heuristic to order actions within a phase. This
changes search priority only; it does not forbid routes that interleave phases.

Each map and dungeon gets its own walking route. Actions with a location in
that area are included; outdoor zones and dungeons are kept separate. Local
quest pickups precede their objectives, and local objectives precede hand-ins.
Minimum-player-level gates are ignored for quests in the level 1-60 catalog
range; quest prerequisites are retained. For each local pickup, mapped
prerequisite quest completions in the same area must come first, including
`nextQuestInChain` and Questie's single/group prerequisites. Alternative
prerequisite branches remain alternatives. A prerequisite's local hand-in, or
all its mapped local actions when no hand-in is mapped, must finish first.
Self-referential Questie `nextQuestInChain` rows are excluded because a quest
cannot be its own predecessor.
Prerequisite alternatives with no mapped actions in the area are assumed
satisfied, as are incoming pickups. Quest-log capacity is not modeled, so
these profiles are action orders, not quest-acquisition schedules. The
optimizer keeps one selected location per task fixed. A synthetic reference
point is used only to choose each action's location; it contributes no route
cost. The route has a free start and no return leg: cost is walking time only
between consecutive actions. CP-SAT and branch-and-bound minimize that cost
rounded to microseconds and can prove optimality; RoutingModel is a heuristic
and cannot. CP-SAT cannot accept new hints mid-search, so it checks the shared
feasible route against its lower bound instead. A race reports optimal only
when an exact backend proves the same cost as the best feasible route.
Questie dungeon coordinates are entrance
proxies, so within-dungeon travel is not measured.

The builder atomically publishes a complete `ZonePlanProfiles.lua` bundle
whenever a zone finds a strictly better route, then publishes its proof status
when that zone finishes. `offline\zone_plan_incumbents.json` is the restart
checkpoint: completed zones with unchanged inputs are skipped, and unfinished
zones restart from their saved best route (solver search frontiers themselves
cannot be resumed). CP-SAT and branch-and-bound publish their own improving
routes as they find them; RoutingModel streams its improving routes to the
shared incumbent during search. Branch-and-bound refreshes that incumbent
every 256 expanded states.
Ctrl+C stops active searches and retains their incumbents.
The builder also atomically writes `offline\zone_plan_progress.json`, including
per-area status, elapsed search time, best cost, bound, optimality gap, and
improvement events. It refreshes a heartbeat every two seconds, even while a
search has not found a new incumbent. The local web server exposes that feed
at `/api/zone-plan-progress`; `/zone_plan_progress.html` shows recent
improvements, time between better routes, and whether a quiet feed has gone
stale. This view is local-only and separate from the static route results.
The builder's console logs include the same improvement timing and cost
deltas. Run `python -m unittest offline.test_zone_plan_ortools` for the focused
solver regressions.

The addon reads the Lua bundle at startup; use `/reload` to adopt a newly
published route. Then choose **Zone plan** from the Task List's
**Options > Sort** menu. The current map (or dungeon name) selects the profile,
and changing areas reorders the current live task rows automatically. The sort
never creates or accepts tasks: matching live tasks follow the plan, while
unmatched live tasks remain visible afterward. Live task prerequisites still
take precedence over profile rank. If the current area has no profile, the
selection reports that and leaves the prior ordering active.
Generated profiles also include the ordered action locations. In Zone plan
mode, the MAP switch on each zone heading independently adds or removes that
zone's complete static plan, including actions unavailable to, filtered from, or
already completed in the current character's Task List. Markers use optimizer
step numbers, and arrows connect consecutive visible steps; they show order,
not walking paths.

The local web app's **Best-found zone plan routes** link opens `/zone_plans.html`.
The page presents the static site data and retains its index, task breakdowns,
and map display. Its single combined area list sorts zones by the precomputed
median Questie quest level; areas without that zone statistic, including
dungeons, follow. Capital hubs get a separate **Hub** badge alongside their
**Zone** badge. It does not read character state, solver progress, or job files.

Build or refresh the static site after generating zone-plan profiles:

```powershell
powershell -ExecutionPolicy Bypass -File offline\build_zone_plan_site.ps1
```

This command does not run the optimizer. It reads the published
`game\ZonePlanProfiles.lua` bundle, exports the reduced plan data and
character-independent world geometry, and writes `docs\index.html`,
`docs\zone_plans.html`, `docs\route_map.js`, and `docs\data\*.json`. Geometry
export uses the locally installed QuestieDB and MapWise catalogs; the resulting
site contains only plan results, map geometry, and viewer assets—not saved
states, solver progress, or route-job files. Commit the generated `docs`
directory and configure GitHub Pages to publish from the `main` branch's
`/docs` folder. This branch-based publishing requires no repository deployment
workflow and does not need QuestieDB, MapWise, Lua, or an optimizer run on
GitHub.

Open `/zone_plan_progress.html` from the local web app to watch a running
builder. Its progress feed is intentionally not included in the static site.
Each published area profile records whether its route is still best-found or
has been proven optimal.

The offline route-template builder exports logical quest actions and produces
the requested route chunk:

```powershell
lua offline\dump_route_data.lua offline\route_template_data.json 1 60 false false
python offline\rolling_route_solver.py offline\route_template_data.json offline\rolling_route_chunk_001.json 0 100
```

For a one-command rebuild of both files, run:

```powershell
powershell -ExecutionPolicy Bypass -File offline\build_rolling_route.ps1
```

Optional level bounds can be supplied, for example:

```powershell
powershell -ExecutionPolicy Bypass -File offline\build_rolling_route.ps1 -MaximumLevel 3
```

The build script writes `route_template_data.json` and a numbered chunk file,
leaving the earlier `route_data.json` and `rolling_route_trace.json` outputs
untouched. Use `-ChunkIndex 1 -ChunkSize 100` for the second 100-stop chunk.
The solver computes only the prefix through that chunk plus one lookahead stop,
then emits the selected slice starting at the previous stop's location.
Earlier chunks are deterministically recomputed and optimized the same way, so
their files can be concatenated later. The trace's `map.bestPath` and
incumbent event contain only the selected chunk. Use the visualizer's **Replay
trace...** control to inspect the numbered chunk file.

It allows quest levels `N` and `N+1` during rolling level `N`, then advances
the window after no level-`N` tasks remain. It ignores character state and
enforces logical-action ordering and exported quest-chain prerequisites.
Alternative pickup and turn-in source rows become one action with several
candidate locations; objective rows use stable QuestieDB objective keys.
Quest-log capacity is exported from the live model and enforced for the
empty-log template. When capacity is tight, ready turn-ins are preferred; if
no routeable turn-in can free a slot, the trace records a deferred-pickup
recommendation and never inserts an automatic abandonment.

The solver considers every candidate location for each logical action and uses
baked walking ratios and exported flight, ship, and tram edges for network
travel estimates. Walking data uses ratio-table graphs
where available and the exported road-projection graph on Zephras Isle.
Exported boat and zeppelin stops are modeled as transport hubs, including the
Zephras Isle connections. If a baked walking component cannot reach a
transport hub, straight-line walking is used only for that local last-mile
access; the transport ride still uses its recorded route and timing.
Unresolved legs use a straight-line fallback and are counted in
`networkFallbackCount`; `networkFallbackReasons` breaks that count down by
cause. The count is a candidate-cost evaluation count, not a route-leg count.
The route starts at approximately 42,66 in Elwynn Forest, resolved through the
nearest exported map point so the start uses the same world projection and
walking network as the tasks. The local route order uses nearest network travel
time, then a dependency- and capacity-safe 2-opt pass on the selected chunk.
Activity estimates are counted once per quest in the reported completion-time
score; because they are fixed across orderings, route ordering optimizes travel
time. The route remains a heuristic rather than a proven optimum. The trace
reports both full-route and chunk travel/activity totals and uses the same
`events` and `map` shape accepted by the optimizer visualizer's **Replay
trace...** control. Its distances are offline network estimates, not live
planner travel times.

`plannedActionCount` is the full logical-action catalog size; `routeCount` is
the computed prefix size (including its lookahead stop),
`remainingActionCount` counts actions not emitted in the chunk (including the
lookahead), and `computedPrefixRemainingActionCount` counts actions not yet
visited by the computed prefix.
`routeComplete` stays false until the final chunk reaches the end. The
`chunkRouteCount` and `chunkStartStop`/`chunkEndStop` fields describe the
selected slice. Chunks are deterministic prefix builds, not a new plan seeded
from live character state; completion-time totals describe only the computed
prefix or selected chunk, not unbuilt future stops.
The grouping, capacity, chunk-boundary and completion-time accounting cases
can be run with `python -m unittest offline.test_rolling_route_solver`.

## All-task OR-Tools rolling route

The optional RoutingModel runner builds a complete character-independent seed
from the catalog export, then repeatedly optimizes contiguous segments without
crossing their assigned rolling-level stages. The default stage window is five
levels. Lower-level actions deferred behind a higher-level prerequisite are
carried forward and become eligible when their prerequisite completes. Task
activity estimates are displayed but do not contribute to the travel objective.
Each segment search has a short time limit; the runner writes the current best
route to a saved route-job JSON and continues until stopped.

```powershell
$catalog = Join-Path $env:TEMP "tdt_rolling_catalog_1_60.json"
$output = "offline\ortools_rolling_route_job.json"
python offline\rolling_route_ortools.py $catalog $output --window-levels 5 --segment-size 100 --segment-seconds 2
# Resume a saved job after it has stopped:
python offline\rolling_route_ortools.py $catalog $output --resume --window-levels 5 --segment-size 100 --segment-seconds 2
```

Open `/quest_route.html?profile=ortools-rolling` to select this job directly.
Restart the local web server after changing its Lua route-profile handler; then
refreshing that page reloads the same saved job.

The saved output lives at `offline\ortools_rolling_route_job.json` (ignored by
Git because it is a generated incumbent). The route viewer has an **All-task
OR-Tools route** link that reads this same file, so browser refreshes reload the
latest published incumbent without opening the file picker. While the seed is
being constructed, the file is atomically
updated with its current valid route prefix; after seed completion it contains
the full feasible route, then only strictly better segment incumbents replace
it. The route is a catalog-based candidate, not an in-game-ready plan: it is
not reconciled against a character snapshot, and each action keeps the single
location selected by the seed builder. Optimality is not proven.
The viewer prefers the exported quest title, shows the selected point's target
name and uses its source metadata when a target name is unavailable. It resolves
locations to named zones from the available map geometry and uses local map
coordinates when the route has them; the geometry does not identify smaller
places such as Northshire Abbey.
The viewer also has a quest-level range filter. It selects quests by quest
level and keeps every route action for each matching quest together, including
pickup and hand-in; if the player-level window is also narrowed, that window
selects matching quests without clipping their action chains. Use **Focus
filtered area** to center the map on the most common continent among the
filtered locations. The map can also be zoomed with the mouse wheel or buttons
and panned by dragging.
If the process exits, restart with the same input, output, and window options
plus `--resume`; the runner verifies the saved complete route matches the
catalog action keys before continuing from its incumbent. Existing output jobs
are not overwritten unless `--resume` is provided.

The default keeps cycling through all segments indefinitely. To run one full
pass instead, add `--cycles 1`. With `--resume --cycles 1`, it runs one
additional full pass from the saved cycle. To stop an unlimited run after its current
segment, create the output's `.stop` signal file from another PowerShell
window:

```powershell
New-Item -ItemType File -Path "offline\ortools_rolling_route_job.json.stop"
```

The focused route tests run with:

```powershell
python -m unittest offline.test_rolling_route_solver offline.test_rolling_route_ortools
```

The optional **Walking network** overlay shows the baked quest-location
clusters and their baked walking-cost connections for Eastern Kingdoms and
Kalimdor, independent of the quest filters. Hover or click a dot for its node
number and connection count; clicking also lists the linked node IDs and baked
edge costs. Hover near a line to see the closest connection costs and reference
times at the baked network's base speed. These are estimated walking-equivalent
yards, potentially including terrain or swimming penalties, not character-specific
travel times. Lines join nodes for visualization; they are not the walking paths
used to calculate the costs. Hide quest marker types to make the network easier
to see. For Eastern Kingdoms and Kalimdor, the planner uses precomputed detour ratios,
not the displayed lines: endpoints snap to nodes within 400 yards; uncovered or
disconnected pairs have no walking estimate. Some Eastern Kingdoms graph
edges connect previously disconnected components using MapWise user-reviewed
roads and estimated approaches. Its scaled, quantized estimate can differ from
a displayed edge cost. On Zephras, the lines are MapWise
user-reviewed road edges; endpoints connect to their closest road without a
distance cap. Those straight-line approaches are estimates, not verified
walks. Disconnected roads remain disconnected. The overlay does not show
flight or other transport links.

Route builds stop before search if selected or conditional tasks lack a
modeled walking or transport connection, and report the affected tasks.
This can reflect incomplete coverage rather than an impossible in-game trip.
The tested Forever client reports Zephras as world 2991; MapWise supplies
airship, map and reviewed road data. The road-review status is MapWise metadata,
not independent proof of a live walk.

Hovering quest markers draws arrows for the same estimated pickup, objective
and turn-in sequence used by their completion-time estimate. It also shows
connected quests through explicit next-quest and positive prerequisite links,
including branches and stages outside the loaded level range. Each linked
group shares a color; separately hovered groups have different colors.
Directed links connect the preceding stage's estimated turn-in to the next
stage's estimated pickup. Prerequisites can be alternatives or other
dependencies, so a group is not necessarily a playable linear chain or route.
Hidden, repeatable and filtered PvP stages have no arrows, though eligible
stages beyond them remain included; the tooltip reports excluded stages and
how many included stages have mapped estimates. Missing or cross-continent
estimates and connectors cannot be drawn. Out-of-range stages do not add
markers. Arrows connect selected locations, not actual walking paths or
walking-network edges; the selected location may differ from the hovered
spawn. These estimates are not the character-specific planner route.

Hover and selection details group visible markers by NPC, enemy objective,
object or event location. Direct pickup, turn-in and objective quests
appear under the entity; item drops or vendor goods follow, each with its
associated quests. Known direct NPC drop rates and container chains are shown
when available. NPC labels describe their role in the quest data, not confirmed
hostility or friendliness to the current character. Only quests and item
sources represented by the loaded, visible markers are listed, not every item
an entity can drop. Hover limits large groups; click for the full list and
source provenance. Quest-giver and vendor NPC hover headings omit NPC level
and map coordinates; the clicked details retain them.

The map is a static catalog, not a character-specific availability list. It
excludes Questie's statically hidden quests (including inactive event lists),
repeatable quests, and, by default, known PvP quests. The **Include known PvP
quests** option restores the latter when the range is loaded. PvP is identified using Questie's tag
corrections, battleground quest categories, or an objective whose known source
locations are exclusively in Alterac Valley, Warsong Gulch, Arathi Basin or
Darkspear Islands.
Mixed, unknown and untagged sources are not assumed to be PvP; the map can
therefore still include unidentified PvP quests. These map filters do not
change the planner, whose PvP setting is independent. Faction, class,
prerequisites, completion and current event restrictions are not evaluated.
It shows QuestieDB pickup and turn-in sources and mapped objective
sources (including item drops, vendors and event coordinates). Optional
OneForAll library-book markers are static map points only; they do not add
planner tasks or replace QuestieDB quest objectives. Definitions without
usable locations cannot be drawn. Dungeon interiors and other
unsupported or absent coordinates can be missing. Flight discoveries, class
skills and other character-specific activities are not included. The displayed
missing count counts source groups without mapped points, not individual
missing spawns or quests.

Open the printed localhost URL and choose a starting state, or paste a
TTFW1/TTFW2 state export. The built-in `level1` Human Paladin uses the same
Elwynn world position as the saved `lvl1human` export, rather than the map
center; its class and other template settings remain independent.
Refreshing the same tab keeps the pasted export, target selection,
planning-horizon input, task-source choices, search text, and search
diagnostics. It does not reload a character or restore route history.
**Complete all tasks** makes every task from the selected sources required;
the planning horizon caps quest levels from the starting player level (from
-60 to 60; 0 or a negative value keeps only quests at or below the starting
level), and the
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
The minimum quest XP rate applies to available quests; the planning horizon
also covers their future stages. By default, neither filter applies to quests
currently in the log; `applyQuestFiltersToQuestLog` extends both filters to
those quests. Before optimization, the planner prepares quest locations and stages for
potential unlocks within the planning horizon. Records with both level fields
set to zero and explicitly empty finisher and objective lists are skipped as
new pickups, without hiding quests already in the log. Search still checks eligibility
against each simulated state. Questie `questLevel = -1` records use the effective
simulated player level, bounded by `requiredLevel`; genuinely unknown quest levels
are excluded and reported once with their quest IDs under **Diagnostics**.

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
Candidate previews also reuse the planner inputs (collected tasks and quest
discovery) captured for the same state export and settings, so a prefixed
preview only replays the prefix and ranks candidates. Reseeding clears them.
The transport hub matrix is reused only while its network and movement inputs
match; per-build callbacks and point-access caches remain independent.
Candidate previews skip pairwise travel lower bounds used only by full search.
Cold startup still loads the installed game data (about 1.6 seconds: QuestieDB
decodes records on demand, and MapWise's whole-database Questie catalogue is
deferred by `mapwise_catalogue.lua` until something such as the flight-master
name fallback reads it), and changed states still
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
control resumes that job. **Stop search** ends it instead: the visualizer keeps
the recorded search, but the stopped build does not apply a new route. State selection and route navigation remain
available during a build. Those requests use a separate runtime so they
cannot change the state being searched. Planning settings remain editable;
changing them stops the current search and prevents using its result. If
target-task inputs changed, load tasks again before building a replacement
route. Selecting a planned step switches to that step's captured state export
and refreshes the candidates.
Build route can optionally capture a bounded search tree (up to 1,000 trace entries).
Expand its branches to inspect costs, lower bounds, duplicate state prunes,
incumbent improvements, and branches cut by the current best, or open the
captured trace as JSON in a new tab. The export includes the run's stop reason,
expansion counts, active branch and remaining candidate/travel choices at the cutoff,
run-wide counts for memoized-state, lower-bound, and incumbent-branch prunes,
and the best route found, even when the tree itself is truncated. Tree capture
is diagnostic and is off by default. Capturing a tree
also applies the configured expansion limit; if reached, any returned route
is explicitly marked as unproven. With tree capture off, there is no diagnostic
expansion limit; other errors or search limitations can still prevent an
optimality proof.

The separate **Open optimizer visualizer** tab polls the running job's
lightweight event stream. Open it before or during a build; playback follows
the explored branch and brightly highlights the complete latest best route.
Each horizontal edge represents the action's estimated travel plus task time:
30 graph units per minute, with a 12-unit minimum for short or zero-time actions.
Vertical connectors separate branches rather than representing time. Selecting
a node shows its travel, task and total estimates. Dashed edges have unknown
timing and use a fixed width, including traces recorded before timing was added.
Different travel choices or timings are shown as separate branches.
Playback pause, step and scrub affect only the visualization. While playback
is running during a live search, it catches up to the latest received events;
playback speed applies to retained traces. The separate **Pause search**,
**Resume search**, and **Stop search** controls operate the optimizer.
Stopping retains the displayed trace; pausing permits the same search to resume.
When a search finishes, the visualizer reports whether optimality was proved
within the modeled candidates; stopping does not prove it.
Zoom or pan without pausing the optimizer. **Fit graph**
zooms out to show all currently explored branches; the mouse wheel can zoom out
further when needed. **Follow search** keeps the active branch centered while
zooming and as playback advances; dragging or fitting switches to manual view.
**Save trace**
exports the events as JSON; the visualizer can replay that file later with
**Replay trace**. Event capture is enabled by default and emits progress
snapshots every ten expanded states plus incumbent and lifecycle events. The
server keeps only the newest 20,000 events per job; a viewer that falls behind
is told when its live trace has a gap. This event capture does not calculate
additional planner bounds.

**Map view** switches from the graph to loaded candidate locations: yellow
pickups, purple objectives, orange hand-ins, and pale blue other tasks. Shared
locations show each task-type color. The best route is green and the branch
under consideration is cyan. Candidate
locations remain visible as playback advances, including alternatives and
tasks discovered during the search. By default, Eastern Kingdoms and Kalimdor
are shown together as separate panels, not in verified geographic positions;
choose one continent to focus on it. Zoom with the wheel, drag to pan, and hover
markers for task, quest, target, progress, and matching route-step details when
available. Lines connect selected locations directly, not the actual travel
path. Dotted cross-panel connectors are schematic, and dashed segments show
Hearthstone use. Missing or unsupported locations cannot be drawn, and the map
reports unavailable tasks and route steps. Progress is sampled every ten
expanded states, so the considered route reflects the latest sampled branch.
Saved traces include the map data; older traces without it can still replay as
graphs but cannot display their route map. A new search with event capture
enabled is needed to obtain map data.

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

`build_plan` and `begin_plan` also accept `firstSolutionOnly = true`. The search
then stops at its first verified route, which is the greedy branch, and reports
`summary.goalSearch.firstSolutionOnly`. Its status is `bestFound`, not `exact`.
Tests and probes use it when they need a valid route but no proof of optimality.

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
