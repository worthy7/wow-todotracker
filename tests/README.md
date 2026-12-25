# ToDoTracker automated tests

## Routine regression checks

From the repository root, run the fast FakeWoW/unit regression suite with the
installed Lua 5.1 interpreter:

```powershell
lua tests\run_lua.lua
```

The default run does not load QuestieDB/MapWise integration data, run broad
catalog audits, or perform performance benchmarks. Keep this command fast; if
it becomes slow, narrow or split the test rather than normalizing a long
regression run.

To run one focused test by its exact registered name:

```powershell
lua tests\run_lua.lua "action provider exposes one fake quest action at each stage"
```

Each `PASS`/`FAIL` line ends with its elapsed time when a test takes at least
one second. Prefer this focused command while iterating on a change.

## Opt-in functional integration

Use installed QuestieDB/MapWise data only when the change or diagnosis needs
real catalog records or integration between the offline service and shared
planner logic:

```powershell
lua tests\run_lua.lua --integration
lua tests\run_lua.lua --integration --lua-test "Real quest data: <exact test name>"
```

The unfiltered integration run is intentionally opt-in and includes a full
branch-and-bound level-two plan-job scenario. Prefer the focused filter above;
do not run the unfiltered integration suite as a routine regression check.

`--quest-tasks [questID ...]` is a focused data-backed diagnostic and enables
the required data automatically. `--quest-task-coverage` is a broad catalog
audit, not a routine regression command. `--fakewow-state FILE` replays a
provided export and also enables integration data. `--unit-only` remains as a
compatibility alias for the default fast run.

To profile the actual Task List load and nearest-ordering path for a named
state in `offline/states.json`, run:

```powershell
lua tests\run_lua.lua --profile-task-list-state freezing_walking
```

This opt-in profile requires the installed QuestieDB/MapWise integration data.
It forces nearest ordering, uses the host CPU clock through FakeWoW, drains the
load/travel/order timers, and prints catalog/load/ordering CPU time, the slowest
timer-callback CPU time and stage (including snapshot/travel/ordering maxima),
the existing ordering breakdown, and source/ordered task counts. Future
prerequisite-task collection is part of the planner-input snapshot and its load
timings, rather than a separate post-order collection.

The **Options > Recalculate on run** checkbox checks player movement every
0.5 seconds and refreshes estimates after the player moves 20 yards from the
last estimate origin. It uses the current task snapshot and travel model; it
does not recollect task data. Checks stop when movement stops, and the next
threshold is measured from the latest estimate origin. The selected sorter
determines whether refreshed estimates reorder the rows: By level preserves
level priority and reorders same-level tasks by current travel time, while
respecting prerequisites such as a pre-quest objective before its pickup;
**Current route plan** keeps its route order, **Zone plan** uses the generated
static order for each task's area, and baked profiles keep their imported order.
With **Options > Recalculate on run** enabled, the Zone plan stays in profile
order while current travel estimates can still refresh for navigation.

The optional **Options > Navigation > Auto-target** setting runs the normal
navigation action when a Nearest sort changes the first task. It is off by
default and does not affect other ordering modes. The Navigation tab toggle
should be checked manually in WoW.

Route generation is separate from Task List sorting. Build or rebuild the plan
from the Task Explorer's **Route** tab; selecting **Current route plan** in the
Task List applies the latest available plan and does not start a search or
reload task sources.
Imported baked orders are also sort-only: they match their task IDs against
loaded live rows and hide unmatched tasks. Manually verify the import dialog
and Sort menu in WoW; automated tests cover profile validation and ordering,
not interface layout or interaction.
Zone plans are generated offline and are also sort-only. They never add task
rows; each displayed zone uses its own profile, unmatched live tasks stay
visible after planned actions in that zone, and live prerequisite edges remain
enforced. After rebuilding
`game\ZonePlanProfiles.lua`, reload the addon and manually confirm that
**Options > Sort > Zone plan** changes task ordering for the current zone,
keeps that zone first, then orders other zones by their precomputed median
quest level (ascending, ties by zone name). Areas without median data,
such as dungeons, follow zones with known medians. Within each area, actions
follow their own profile; unmatched tasks remain visible after ranked actions.
Verify it reorders after entering another zone and selects the dungeon profile
while inside a supported dungeon. Confirm task titles show their profile rank or
`[unranked]` in this mode, and verify that a task with candidate locations can
still be navigated to. Rebuild the route while Zone plan is selected and
confirm the sort and rank labels remain active.
Also manually verify that MAP switches appear only in Zone plan mode, toggle
independently per zone, show the full static action order with arrows on the
MapWise map, and remove only the selected zone's overlay when switched off.
After generating profiles, run `offline\build_zone_plan_site.ps1`. In the
offline web app, open `/zone_plans.html`, check that the combined area list is
sorted by median quest level, labels areas as Zone, Hub, or Dungeon, and shows
the median in each zone card. Areas without a zone median, including dungeons,
should follow the median-ranked zones. Open a detail page to verify the
numbered pickup, objective, and turn-in breakdown and best-found (not proven
optimal) label. Hover an overlapping map marker and confirm its tooltip lists
every action shown at that location. The static page should load its plan and
map JSON without calling the planner API.
While `offline\build_zone_plans.ps1` is running, open
`/zone_plan_progress.html` and verify that area search times and recent
improvement costs update from `/api/zone-plan-progress`; the heartbeat should
continue during quiet searches and become stale if the builder stops
unexpectedly. The progress view is local-only and is not part of the static
site.
Use **Clear route** on the Route tab to remove the current plan and its
navigation markers without changing saved route settings.
When player position and planner context are available, the Task List builds
its travel model in the background for every ordering so navigation can choose
transport boarding points independently of row order. Travel-based sorters keep
each objective as its own display unit instead of pulling same-quest objectives
together; optional category groups use each task's own zone, level, and status.
Time-to-complete sorters remain quest-level. Switching from path-based
ordering to a travel-time ordering reuses the already-loaded model and planner
snapshot without recollecting task sources. A manual distance re-estimate or
enabled movement update can also build the model on demand without recollecting
task sources or changing the route order.
The Task List header's quest completion record counts WoW-reported completed
quest IDs plus unique quest IDs in the loaded tasks and unmapped rows; it is not
a percentage of every quest in the game. Manually verify it updates after
accepting and turning in a quest without requiring a full task reload.

The route coroutine regression `goal search keeps the previous route when no
result is found` exercises the user sequence through the normal Task List
toggle, Current route plan sort action, and Route-tab rebuild button, then
drains FakeWoW timer callbacks. FakeWoW already provides a controllable clock
and timer queue; tests can advance time explicitly when exercising work-slice
budgets rather than introducing a separate scheduler.

Route goals operate on the currently loaded task pool: all-task plans optimize
the selected tasks, while level-target plans seek that level using eligible
loaded tasks. Quest source and eligibility filters define the pool; changing
the route goal does not reload it. In-game goal-route search keeps optimizing
after its first complete route until **Stop search** is requested; the best
verified route is retained, and optimality is not claimed. **Pause/Resume**
suspends and continues the same search. There is no wall-clock search budget.

The separate Task List estimate-refresh operation can still update estimates
incrementally. Runtime `Task-list estimate refresh` diagnostics include
long-estimate progress and periodic timings for estimate work, full sorting,
edge/index updates, and window rendering. Coalesced render diagnostics separate
window and Task Explorer time, report filled viewport rows separately from full
route-layout items, and split preparation, widget filling, and optional
route-map redraw time. Progressive full-window renders are coalesced to at
most one per second; the list still fills only the visible widget rows that
intersect the scroll viewport. The full route layout metadata is retained for
grouping and scrollbar extent, but offscreen row widgets are not filled. The
Task Planner debug work-budget and callback-delay settings also control route
build slices. Changing either setting while a job is paused between slices
updates the active job without restarting it. The
event log measures event-handler work; these refreshes run in separate timer
callbacks.

**Recipe-state caveat:** the named-state profile initializes from
`snapshot.plannerSettings` but does not seed the export's separate
`recipeCatalog`, `knownRecipes`, or `professions` into the recipe catalog and
saved character state. A state export may contain recipe data that this profile
does not use, so verify those inputs before interpreting craft alternatives.
Progress such as `collecting source point` or `checking drop target` is direct
item-source estimation before craft alternatives are evaluated; recipe data
does not explain time spent in those stages.

## Manual interface checks

In WoW, verify that two objectives from one quest with different nearest
locations remain independently ordered in Nearest and Fastest objective
completion modes. Confirm the Groups control is no longer present and that
sorting and filtering remain available in the Task List.
In Task List, confirm objective cards use the full left-aligned text area
without right-side source/target details, and that hovering still shows the
target name and location source.
Shift-click a task card and a quest group header in Task Explorer: with chat
closed, a chat draft should open with the quest link; with chat already active,
the link should be inserted at the cursor. Confirm neither action sends the
message. A quest that is not in the quest log should report that its link is
unavailable.

Do not treat mock-frame or browser automation as acceptance for human-visible
interface behavior. Layout, rendering, labels, click/scroll behavior, and
other presentation changes require a person to inspect the actual browser or
WoW UI. Manually confirm the Route tab offers the 15/30-minute, 1/2/4/8-hour,
and Whole route focus choices and the Exact/1-minute quality cutoff; confirm
that the planner optimizes until stopped, and that **Stop search** keeps the best verified route. Confirm that a
focused plan shows the collected near-term actions and indicates that later
tasks require a rebuild. Also confirm selecting **Current
route plan** in the Task List consumes the latest plan without starting another
search. Keep automated tests focused on the underlying state, data, and
planning behavior consumed by the interface.
In WoW, confirm the draggable Target Macro HUD lists the same exact names as
the bound macro in nearest-first order and shows each target's quest title
(or quest ID when no title is available). These annotations are HUD-only; the
macro remains executable target commands. Confirm it reports names omitted by
the macro length limit, can be hidden and reopened with
`/todotracker targethud`, and restores its position and visibility after a UI
reload.
When manually pinning a Task List objective, verify Questie's map and minimap
show each spawn location for that objective. Clicking the pinned task again
should return to automatic tracking and remove only ToDoTracker's markers;
Questie's unrelated manual notes should remain.
Also inspect **Options > Zone Prep** in WoW: it should show one selected zone
at a time, include an unlearned vendor recipe for an active profession when its
recipe data has been captured, and stop showing that reminder after the recipe
is learned. If knowledge is captured by opening a profession window after the
Task List is loaded, verify the learned recipe reminder disappears without a
reload. In the Task List, verify **Options > Filter > Task: Recipes** hides and
restores recipe workflow rows without hiding quest craft alternatives or
removing recipe data. Also verify that **Learn Profession: Recipe** is future
work while its item is outside the bags, and that the **Future** filter
hides/shows it consistently with future quest stages. A currently available
acquisition step should remain visible while learning is future. In the bank,
a bank-retrieval step replaces external sources; otherwise, mapped vendor
sources are offered for routing. When the item reaches the bags, the acquisition
step disappears and the learn task becomes local work (when learning gates
permit it); its instruction tells the player to use the item. Moving the item
across bags/bank updates the rows without reloading unrelated sources. Using
the item should complete the workflow after the observed learned-recipe event.
Confirm the local learning step has zero travel in **Nearest** ordering without
creating a waypoint.
In Zone Prep, also verify quest work is grouped into **Come here from
elsewhere** (with the preceding/pickup zone), **Complete entirely here**
(pickup, objectives, and hand-in only when all known quest work is local), and
**Leave for objectives/hand-in** (with the destination zone). Recipes should
remain in their separate section. For a multi-zone chain, confirm an earlier
objective is shown as the source for a later local hand-in, not as work to do
after that hand-in. After blacklisting a quest, verify its pickup, objectives,
and hand-in disappear from all Zone Prep sections. On a red zone, confirm the
incoming section is a flat list of pickup/objective/hand-in actions, each with
its source location and progress/status, without repeating downstream
quest-chain steps. Confirm the Zone Guide opens wider and can be resized for
long task labels. For a precollectible objective that precedes an external
pickup (such as quest 81955), confirm that later pickup is not shown as a
before-arrival task for the objective zone. A zone should be gray/complete only
when the loaded snapshot includes completed single-zone quest work and no
unfinished quest work remains there; a zone absent from the snapshot should
not be inferred complete. Verify Stormwind, Ironforge, Darnassus, Orgrimmar,
Undercity, and Thunder Bluff appear as neutral **HUB** locations, with local
pickups/turn-ins separated from outbound work grouped by destination. Hubs
should not be treated as ready destinations by the **Only ready zones** filter.
Check the current planning ceiling: higher-level tasks should be labeled
**Later** and must not make an otherwise ready destination red; a location
with only later quest work should be labeled **LATER**. A dungeon outing should
remain red while its loaded in-window required pickup steps are incomplete.
Hover a recipe task and confirm it shows both its recipe ID and its recipe-item
ID; the latter is the item identifier to search in QuestieDB.
Also inspect the Task Explorer **Shopping** tab: an external recipe acquisition
with an Auction House source should appear there, but not as a route stop; items
already in bags or bank should not be listed for purchase. The list is advisory
and should not imply live stock or price.
On the **Recipes** tab, confirm **Add**/**Remove** and **Select only** update
which recipe goals appear in both the Task List and Zone Guide, and **All
unlearned** restores the default selection. Confirm the **Early acquisition**
row toggles and persists its skill-gate override. The live trade-skill capture
currently does not supply a verified required-skill field, so validate actual
skill gating only with recipe metadata that includes a trusted requirement.
Confirm these informational tasks do not change the planner route.

## Performance and search diagnostics

Benchmarks and experimental search probes are separate opt-in workflows; they
are not part of routine regression testing. Run them only when investigating
performance or when explicitly requested. For all-task planner search work,
read the [planner-search research log](./PLANNER_SEARCH_RESEARCH.md) and follow
the [planner-search research skill](../.github/skills/planner-search-research/SKILL.md)
so measurements remain comparable.

The fixed all-task `benchmark_search_heuristics.lua` workload measures one
search over the complete loaded task pool.

Compare player-relative objective-point selection with fixed quest-start
selection using alternating matched samples:

```powershell
lua tests\benchmark_search_heuristics.lua objective-location 4 "" 200000
```

This runs dynamic, quest-start, quest-start, dynamic on the fixed one-level
`lvl1human` all-task workload.

Compare one quest-level 1–10 search against cumulative staged searches
(levels 1–5, then 1–6 through 1–10) with:

```powershell
lua tests\benchmark_search_heuristics.lua incremental-window 4 "" 200000
```

The mode runs single, staged, staged, single. The expansion budget applies to
each stage, so the staged arm can use up to six times the single-search budget.
For each expanded stage, overlapping prior-route keys are retained in order
and remaining current route tasks are appended to form an initial incumbent;
search can still reorder the expanded task set. It reports whether the first
window was proven exact; only an exact, complete first-window route is marked
eligible to publish as a partial plan. If a stage dead-ends, the error is
recorded and later stages continue without an incumbent. This benchmark does
not change live planner behavior.

The Task List ownership benchmark compares copy-on-write, indexed mirrored
source/order rows, and one canonical task-record set with an ordered array of
references. It checks final task data, visible-row checksums, and reference
identity as well as setup and per-event time:

```powershell
lua tests\benchmark_task_list_ownership.lua [eventsPerSample] [rounds]
```

Route tests that only need a valid route, its dependencies, or its first greedy
branch pass `firstSolutionOnly = true` to `build_plan`. The search stops at its
first verified route and reports `summary.goalSearch.firstSolutionOnly`. Only
`Lua plan job builds a level-two plan with progress updates` runs a full
branch-and-bound search; run it only through the opt-in integration suite when
that exact job-completion behavior is under investigation. Dead-path checks
such as missing keys and dependency cycles use the static
`GoalQuestDiscovery.ReachableRouteKeys` check and do not need a search.

The `running search reconciles expected progress and compares character signals`
test covers live route replay during quest progress, inventory increases and
decreases, XP gains and level-ups, both bank-transfer event orders, spell and
movement changes, world entry, and deferred flight-master snapshots during
search. The loaded-quest acceptance test checks that search continues without
recollecting sources. The early simulated-prefix test checks that search
publishes a usable first action before reaching the configured partial-route
interval, then continues. `abandon suggestions are not assumed; a confirmed
abandon updates Target Goals` covers planning with held quests, then the
abandon-and-reaccept workflow. Task Explorer abandon recommendations only use
objective and hand-in locations from other accepted quests as proximity
anchors; unaccepted pickup tasks do not qualify. `task edges preserve
location-free actions and report missing locations` checks that restored routes
can display location-free tasks without calling the travel model with missing
points; genuinely missing locations remain unavailable.
The nearest Task List quest-acceptance and learned-skill regressions verify that
the live Task List source records are updated and reordered without recollecting
all task sources or mutating planner snapshots. Confirmed quest acceptance also
publishes the completed pickup and newly actionable quest tasks immediately in
the existing order while the selected ordering is recalculated asynchronously.
Quest-readiness coverage verifies that only the changed quest's current
objective/turn-in source is collected and repositioned; it does not reload
available quests or unrelated task sources.
The Task List Options > Filter regression verifies that Completed, Future,
available-quest categories, and Other options only change visibility and
rerender; they do not collect or reorder tasks. The recipe-workflow visibility
regression verifies the Recipes setting hides recipe tasks without hiding quest
craft alternatives, and that the setting is excluded from planner-input
comparison. Future prerequisite tasks are
included in the task-list snapshot before the filters are applied only when
their prerequisite can still be completed; branches locked by a completed or
active exclusive quest, and breadcrumbs whose target is active or completed,
are excluded. This does not duplicate stages already present through an
available quest chain. Accepting a cached future quest also refreshes local
prerequisite-blocker estimates, so the Future filter does not use stale event
state.
The pre-quest collection regression also checks that a dependent pickup is
classified as Future in By level ordering until bag progress satisfies its
required objective.
Bag-progress coverage verifies that obtaining a crafted quest item retires its
optional craft and reagent rows, including with Completed visibility enabled,
and that losing the item restores the chain. Quest-objective progress coverage
also verifies that completed steps remain available to the Task List's
Completed visibility filter without re-entering actionable ordering. The
Truesilver Bar fixture also verifies that a task reload preserves completed
objectives from both partially completed quests and quests awaiting turn-in.
Nearest-task ranking and quest-completion route estimates coarsen candidate
locations to a 500-yard radius only for those estimates; stored task points
remain unchanged, and other modes' per-task location scoring keeps its source
precision.
Quest-event route traces label synchronous handler time separately from a
scheduled Task List refresh; the ordering completion diagnostic breaks that
refresh into queued wait, refresh preparation, ordering startup wait, ordering
wall time, and end-to-end time. Quest-event tests cover changes coalesced into a
general log update. Planner tests cover pickup and spell-dependent availability,
and conservative item consumption at hand-in. Shared item requirements are
counted separately even when collected before either quest is accepted; a
route is partial if already complete quests share too few items and no
collection task remains.

Task-list ordering completion diagnostics separate candidate-estimate wall
time from dependency-graph, dependency-index, and heap work. They also report
the slowest source task's candidate clustering, item-source planning, and
individual travel-time call timings, helping distinguish a slow single estimate
from the final heap ordering.

Fully precollectable quests that start and end at the same giver wait until
their objectives are met, then pickup and hand-in form one search choice.
Both steps remain in the playable route, with their own costs and normal
quest-log capacity checks. Different-giver, mixed-objective and unmapped quests
retain separate stages.
True hand-in-only quests (for example repeatable same-giver quests) omit
pickup; route input assembly drops the pickups they replace. The same-giver
planner regression covers adjacency, replay, inventory, capacity, depth and
candidate previews; the real Pearl Diving (705) case checks database-backed
pairing.

**Fast quest-task regressions.**
`tests\quest_task_spec.lua` seeds a saved state and runs the build's own
quest pickup, future-stage and route-input collection for only the listed
quest IDs, then asserts on the resulting tasks. It also checks Task List-only
future stages for prerequisite-blocked quests without adding them to planner
stops. The full integration suite gives these cases and the offline-service specs one
shared planner runtime, so QuestieDB/MapWise
load once. QuestieDB decodes only the records a case reads, and MapWise's
whole-database catalogue is built only if something reads it (see
`offline\mapwise_catalogue.lua`), so a `--quest-tasks` run takes about 2
seconds of loading plus a few seconds per case. Add a case there when a quest resolves to the wrong tasks. Run all
cases, or only those covering given quest IDs:

```powershell
lua tests\run_lua.lua --quest-tasks
lua tests\run_lua.lua --quest-tasks 78127 705
lua tests\run_lua.lua --quest-tasks 79096 97263
```

Current cases: quest 78127 verifies that pickup and hand-in share the librarian
NPC; quest 78124 verifies that the collectible objective keeps its QuestieDB
object location and that the object is not a quest pickup;
quest 79953 verifies an item-only objective does not replace that starter;
quest 1579 verifies its unindexed fishing location routes its sole item objective;
quest 705 checks same-giver pairing; and the bookgiver filter is limited to
QuestieDB NPC starter IDs 211022 and 211033. Ira's Dagger (96137) checks that
a dropped start item takes precedence over an extra NPC starter. Quest 79096
checks that an object place takes the level of the strongest hostile NPC
within the danger radius (Karos Razok, 55), for its planning horizon and time
cost. Quest 79236 verifies that an uncompleted prerequisite does not hide its
precollectable objective or future hand-in from the Task List. The full
integration run includes them.
Quest 97263 verifies that factionless Boborus Overvolt does not create an
object-starter danger estimate.
Quest 2771 verifies that Mithril Bar progress comes from the bag snapshot
instead of a stale targeted count, that 16 held bars cover a 12-bar recipe,
that missing recipe-catalog data is explained on the quest objective, and that
a learned craft-only objective uses its forge locations.

The catalog-wide objective coverage audit uses the `lvl50` state, All Tasks,
zero minimum quest XP, and a 60-level horizon. It expands all QuestieDB quest
IDs as future quests, requires every planned objective to have a routeable
task, and prints the largest gap reasons and examples:

```powershell
lua tests\run_lua.lua --quest-task-coverage
```

The audit fails while any objective lacks a route. It does not treat an
explicit gap or a location-free placeholder as a successful route.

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

Planner search treats each task stop as an individual action. Runtime area
sweeps and objective-only task grouping have been removed; source-point
clustering remains a pre-search step that reduces redundant location candidates
without combining planner actions.

The `travel` benchmark mode repeats the ungrouped all-task search with every
task duration forced to zero in the benchmark cost model. This changes neither
live route timing nor action eligibility; compare it with a `taskAndTravel`
run to isolate the effect of task duration on route selection.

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

The `frames` benchmark compares the ordinary DFS node allocations with an
experimental pool that reuses one node table per active recursion depth. Both
arms use the same level-one fixture, nearest-first ordering, memo limit, and
expansion budget; the result records the selected route, elapsed time, frame
count, and frame reuse count. Elapsed `os.clock()` CPU time is the primary
measure; heap samples are diagnostic only. This tests DFS node storage only,
not memo-table capacity or cluster-transition caching:

```powershell
lua tests\benchmark_search_heuristics.lua frames 4 "" 250000
```

The four runs use A-B-B-A order (ordinary, pooled, pooled, ordinary) to reduce
run-order drift.

The experimental `suffix-cache` benchmark compares ordinary memo dominance
with reuse of a route suffix only when a depth-first all-task state was fully
explored. States interrupted or cut short by bounds, limits, or dynamic task
discovery are not marked solved. The four runs use A-B-B-A order at the same
fixed `lvl1human` workload and expansion budget:

```powershell
lua tests\benchmark_search_heuristics.lua suffix-cache 4 "" 200000
```

`solvedStateSuffixCacheAvoidedExpansions` counts revisits with a better
cost-so-far that used a proven suffix instead of re-expanding the state. The
feature remains opt-in via `reuseSolvedStateSuffixes` pending benchmark
results.

To compare the suffix cache on the saved level-50 character's quest log only:

```powershell
lua tests\benchmark_search_heuristics.lua suffix-cache-lvl50-log 4 "tests\benchmark_lvl50_suffix_cache_history.jsonl" 1000000
```

This mode uses the 37 active quest-log entries, disables available-quest
discovery and class-skill tasks, and prints and records each incumbent as it
is found, along with the first solution and suffix-cache counters.
`bookQuests` is the separate Bookgiver quest-source filter; it is enabled here
so it does not exclude a quest already present in the log.

The opt-in `actions` mode uses the existing `onActionCandidate` callback to
stream aggregate counts by stable route key and action kind. It separates
candidates considered before the first solution, after the first solution, and
since the latest incumbent improvement:

```powershell
lua tests\benchmark_search_heuristics.lua actions 1 "" 200000
```

These are eligible candidate considerations after cost estimation, not
successful branch entries or per-action CPU timings. This instrumented run is
for search-shape diagnosis; do not compare its elapsed time with ordinary
benchmark timings.

The opt-in `branches` mode counts action states that actually enter expansion,
grouped by action, predecessor route key, and source/destination map-zone IDs.
This excludes candidates that were considered but never entered, and is still
a branch-frequency diagnostic rather than a CPU-time profile:

```powershell
lua tests\benchmark_search_heuristics.lua branches 1 "" 200000
```

Like `actions`, this instrumentation is for search-shape diagnosis; do not
compare its elapsed time with ordinary benchmark timings.

The experimental `region` benchmark adds a coarse `stayWithinRegion` gate:
while an eligible unfinished action has a point in the current point's
`zone` value, actions with a different value are suppressed. Once no eligible
local action remains, the search may move to any other region. These values
are source map IDs carried by route points, not a validated adjacency graph or
travel-network nodes. The gate is intentionally approximate, so its result is
never reported as an optimality proof; compare task coverage and route cost
against the ordinary run:

```powershell
lua tests\benchmark_search_heuristics.lua region 1 "" 200000
```

This is a benchmark-only prototype, not a live-planner setting. It does not
add explicit travel actions or change production route behavior.

The `same-map` experiment is an ordering-only preference. It adds a fixed
seconds bias to candidates whose selected `point.zone` differs from the
current point, while keeping all candidates eligible. The values are source
map IDs, not validated parent-zone identities; treat the result as a proxy
experiment, not a production zone model. The mode runs nearest/same-map/
same-map/nearest (A-B-B-A) and reports the best route's source-map sequence:

```powershell
lua tests\benchmark_search_heuristics.lua same-map 4 "" 200000 300
lua tests\benchmark_search_heuristics.lua same-map 4 "" 200000 1800
```

The benchmark-only `map-batch` prototype adds a hierarchy to candidate
ordering: it groups the 0–10 quest workload by source `point.zone`, favors
regions with more route actions in the initial and potential stop sets, then
retains nearest-first ordering within that bias. The bias is soft;
cross-region candidates remain eligible.
These are source map IDs, not validated parent-zone identities. The mode runs
nearest / map-batch / map-batch / nearest (A-B-B-A):

```powershell
lua tests\benchmark_search_heuristics.lua map-batch 4 "" 200000 300
```

The benchmark-only `quest-range` mode restricts quest tasks to an inclusive
quest-level range. Its default is 0–10; the level-1 fixture's planning ceiling
is raised to the selected maximum, class-skill tasks are disabled, and
quest-levels that cannot be resolved are excluded. Non-quest tasks retain their
existing filters. This is a separate workload, not a comparable sample of the
standard one-level all-task benchmark:

```powershell
lua tests\benchmark_search_heuristics.lua quest-range 1 "" 200000 0,10
```

The `pickup-window` mode runs a matched off/on/on/off (A-B-B-A) comparison of
the rolling pickup-action window. Its default window width is 2 levels; the
optional fifth argument changes it. The optional sixth argument sets the
inclusive pickup quest-level range as `min,max` (default `1,10`); the
source-planning horizon is raised to `max - 1` so later levels can become
available during simulation. For example, a 5-level window over levels 1–20
uses:

```powershell
lua tests\benchmark_search_heuristics.lua pickup-window "" "" 200000 5 1,20
```

Only new available-quest actions are gated; objectives and turn-ins remain
available. The window advances after all currently available or active quests
at the lowest unfinished level are completed. Locked lower-level quests do not
hold the window closed, and may become the frontier if they unlock later. This
is a wider candidate workload, not the standard one-level benchmark. Results
include first- and best-route timings; a budget-limited best route is not proof
of optimality. Each pickup-window incumbent also prints its summed travel and
task costs and the three largest individual stop costs, including mob-level
inputs, for diagnosis.

## Persisted best-route template

The `long` benchmark mode appends every improving route to
`tests\best_route_incumbents.jsonl`, flushes each record immediately, and
atomically updates `game\BestRouteData.lua` plus
`tests\best_route_latest.json` whenever it beats the currently saved cost:

```powershell
lua tests\benchmark_search_heuristics.lua long 1 "tests\best_route_long_history.jsonl" 1000000
```

The versioned template records its fixture, state checksum, search settings,
cost, route keys, and selected points. In-game all-task builds reconcile those
keys with current route tasks, append newly current tasks, and pass the result
through the existing live-state route validation before publishing it. The
template is a provisional candidate and can break ties in nearest-order
all-task search; current task eligibility, objective progress, and
selected-location checks remain authoritative. Reload the UI (`/reload`) to
load a generated update.

The incumbent files survive an interrupted search, but they are not a search
checkpoint: restarting `long` starts a fresh DFS from the beginning. The
serialized DFS stack and memoized state are not restored, and the fresh search
does not import the saved route as a planner bound. The addon continues to use
the best route template already saved, and replaces it only when a later run
finds a lower estimated cost.

The iterative DFS microbenchmark exhaustively visits every permutation of ten
independent stops. It compares recursive node allocation, recursive
preallocated frames, and an iterative preallocated frame stack in A-B-C-C-B-A
order. All modes must produce the same expanded-node count, leaf count, best
cost, and route. This isolates search control flow and DFS-node storage; it
does not model planner action-state transitions or their allocations:

```powershell
lua tests\benchmark_iterative_dfs.lua
```

The done-mask microbenchmark compares the planner's byte-string completion set
with a numeric mask for ten independent stops. It runs byte-string/numeric/
numeric/byte-string (A-B-B-A). Both arms use the same recursive search and
preallocated frames, exhaust the same tree, and verify identical results. It
isolates completion-bit lookup/update cost; Lua's garbage collector remains
enabled:

```powershell
lua tests\benchmark_done_mask.lua
```

The multiword done-mask benchmark compares byte strings with a reversible,
preallocated 32-bit-word mask for eight stops spread across a 2,000-task
universe. It uses A-B-B-A order and verifies identical exhaustive-search
results. It includes stable mask-key encoding, but not full planner-state key
construction or memo pruning:

```powershell
lua tests\benchmark_multiword_done_mask.lua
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
dungeon carries Questie's entrance points as region metadata and does not
create a separate entry task. The travel planner derives the "Enter
<dungeon>" leg and its 40-minute cost from that region when routing into it;
exiting adds no traversal cost. OneForAll's quest mapping is preferred;
otherwise QuestieDB supplies the entrance under a `questie:<dungeonID>` key.
Pickups work the same way when the starter, or the mob dropping the starter
item, is inside a dungeon (for example The Unsent Letter, 373, from VanCleef):
the pickup itself carries the region metadata and is grouped/planned as dungeon
work. Route headers and Zone plan Task List sections label the tasks as
`Dungeon: <name>`; the entrance remains only a travel anchor.
Quest 704 also exercises acceptance with both objective and hand-in sources
enabled: it must produce one hand-in at Prospector Ironband, without a
duplicate unmapped hand-in, both before and after the objectives are complete.

The integration run also registers real-data service tests. The default
`lua tests\run_lua.lua` command does not load these; use `--integration` or the
focused data-backed commands above when needed.

The world-map diagnostics cover state-independent quest pickup, turn-in,
item-source and event locations and their provenance, level and per-location
pickup-source filtering, API validation, zone and marker data, and map
coordinates. For user-visible presentation, verify the actual browser manually;
these diagnostics are not a substitute for human inspection.
walking-network projection, line hover and overlay interaction, completion-time
colors and walking/activity breakdowns, selected mob drop rates, unknown-rate
fallbacks and vendor purchases, grouped NPC/enemy/object details, associated
item and quest ordering, duplicate markers and container provenance,
hovered quest and linked-chain arrows, including out-of-range branches, cycles,
excluded and unmapped stages, shared chain colors, static hidden/repeatable/PvP
exclusions, and real QuestieDB quests against the installed MapWise geometry.
They also exercise selecting a route-analysis center and rendering both
outside-to-inside and inside-to-outside quest-stage transitions. The zone graph
marks the Northshire/Elwynn start, exposes directed zone changes, and lists
cross-zone quests in quest-level order. `route_crossings_spec.js` checks the
shared geometry, transition classification, graph model, and command-line
Markdown output.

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
start a server or replace live-browser validation. Zone-guide data tests keep
character-current tasks separate from catalog-only cross-zone pickup and
objective hints.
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
the starting level), mob-drop and PvP quests off, class skills on, librarian-
started quests off, and dungeon and flight tasks off. It searches each route
stop individually, using
depth-first search with no expansion or depth limit. The `planned` record
reports the loaded task stops, distinct quest IDs, and class-skill count. The benchmark rejects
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
optional fourth argument caps its queued states. Reach-level searches remain
depth-first. Compare search time, queue size, expansion count, best route cost,
and status together: a capped `bestFound` run is not an optimality proof. The
focused Lua test checks that best-first modes prove the same exact small-case
route and report queue-limit interruptions. These modes are diagnostic only;
the measured `lvl1human` case currently favors depth-first search, so it remains
the production default.

Before benchmarking search, verify the Deadmines target data and direct costs:

```powershell
lua tests\audit_deadmines_targets.lua
```

This audit stops before search expansion. It checks that quests 166, 214,
2040, and 92753 have objectives carrying Deadmines region metadata, quest 373's
pickup carries the same region, and quests 167 and 168 remain outside-instance
tunnel work.
It prints each target's direct travel and activity estimates from the fixture's
player position, and checks that a level-1 Deadmines objective retains its
level-scaled activity cost. The dungeon model adds a fixed 40-minute entry
cost; interior objectives are anchored to the entrance, so this is not an
estimate of travel between individual interior targets.

To inspect the current nearest-first planner's first complete route for this
same real-data quest set, run:

```powershell
lua tests\audit_deadmines_first_solution.lua [expansions=50000] [questID ...]
```

To attempt an optimality proof for the same restricted candidates, run:

```powershell
lua tests\audit_deadmines_first_solution.lua --optimal
```

This mode runs depth-first search to completion with no expansion cap. It may
take a long time. It prints the first and best estimated costs, their
difference, and the first action where they diverge, then prints the best
route. Any proof is only within this audit's restricted quest pool and cost
model, not a global WoW route optimum. The command exits with an error if it
cannot prove optimality.

The audit resolves the Deadmines entrance from prepared Questie/MapWise task
data, then starts a level-60 state there with an empty quest log and no
completed quests. By default it filters initial, conditional, and dynamically
discovered planner stops to quests 166, 167, 168, 214, 373, 2040, and 92753,
plus their recursive `preQuestSingle`/`preQuestGroup` and
`nextQuestInChain` predecessor closure. The chain closure is required because
the all-task planner enforces quest-chain order even when Questie does not list
the predecessor in the target quest's `preQuest` fields. An optional quest-ID
list replaces that default. It prints the first nearest-first solution, or the
deepest partial route and dead-end reason when the restricted set has no
complete solution. The expansion cap bounds the audit. This is a diagnostic
of the current search order, not a change to production behavior or a proof
of optimality.

An isolated OR-Tools RoutingModel prototype can optimize the QuestieDB-backed
candidate actions without using a Lua-planned route order or changing the
production planner. The exporter stops before Lua route search, after task
collection and location/travel estimation:

```powershell
$input = Join-Path $env:TEMP "deadmines_ortools_input.json"
$job = Join-Path $env:TEMP "deadmines_ortools_job.json"
lua tests\audit_deadmines_first_solution.lua "--export-ortools=$input"
python offline\deadmines_ortools.py $input $job --time-limit 30
```

The Python prototype requires the optional `ortools` package
(`python -m pip install ortools`). Its output is a schema-version-1 saved
route-job JSON; open `/quest_route.html` and use **Choose JSON from offline
folder...** to view the generated job. It models task lifecycle and prerequisite
order, quest-log capacity, and pairwise travel from the offline travel model,
including dungeon-entry cost. It selects one location per task from the
scenario start and does not simulate inventory changes or all dynamic quest
availability. Treat the result as an optimization prototype for visualization,
not as a state-validated in-game route or an optimality proof.

Run its small synthetic dependency/capacity regression with:

```powershell
python offline\test_deadmines_ortools.py
```

For a matched Lua BnB versus CP-SAT benchmark, run GoalPlanner against the
same exported action set, locations, and frozen travel matrix:

```powershell
lua tests\audit_deadmines_first_solution.lua "--export-ortools=$input" --run-lua-bnb
$luaJob = "$input.lua-bnb.json"
$cpSatJob = Join-Path $env:TEMP "deadmines_cp_sat_job.json"
python offline\deadmines_cp_sat.py $input $cpSatJob --time-limit 120
```

Both outputs are saved route-job JSON files that can be opened in
`offline\quest_route.html`. The Lua mode adapts the existing GoalPlanner BnB:
all exported actions are required, locations and travel costs are fixed to
the export, task duration has zero objective weight, and quest-log capacity
and inventory requirements are disabled (except the objective-credit behavior
needed for pre-quest collectables). The CP-SAT model uses the same fixed
actions, costs, and exported precedence constraints. The Lua run uses the
script's expansion budget (50,000 by default); `--optimal` removes the budget
but may take a long time. For a time-limited comparison, pass
`--lua-bnb-seconds=60` (or `120`) with `--run-lua-bnb`. That limit uses Lua
process CPU time and cancels while retaining the best complete route found
so far.

CP-SAT reports `best.exact: true` only when it returns `OPTIMAL`; a
`FEASIBLE` result found a route but did not prove optimality before the time
limit. Its optimality proof applies only to the exported travel matrix, fixed
task locations, selected action set, and precedence rules. It does not prove
a live-game route optimal because runtime character state and inventory are
not modeled. The RoutingModel prototype retains a quest-log capacity
dimension, but it is nonbinding for the frozen 61-action comparison: its 23
pickup actions are below the capacity of 40. Its objective scale matches
CP-SAT's microsecond precision. The five-minute comparison and its resource
caveats are recorded in
[`PLANNER_SEARCH_RESEARCH.md`](./PLANNER_SEARCH_RESEARCH.md).

The Deadmines search benchmark compares route quality for `lvl1human` at a
fixed search-node budget:

```powershell
lua tests\benchmark_deadmines.lua [expansions=2000] [cpuBudgetSeconds=120]
```

It runs two goals, each stopped after the same number of expanded nodes,
and reports nodes and CPU time (which is noisy) for the first and best
routes:
- **level**: reach level 23 with a one-level horizon. Skipping The Deadmines
  is fine; the score is the best route's estimated seconds.
- **all**: every task within a 22-level horizon. The best route must turn in
  all seven Deadmines quests in one Deadmines entry; the score is its estimated
  seconds.

Deadmines entries are reported for both. Setup is not counted. The all-tasks
benchmark fails unless every Deadmines quest is turned in during exactly one
entry. This search has recently timed out at its 120-second budget before
finding a route with the default objective-cluster/nearest ranking, so the
target audit above is the focused way to validate locations and costs
independently of search performance.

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
lua tests\run_lua.lua --integration --lua-test "Real quest data: Quest 1175 uses objective-text kill counts for XP"
```

The real-data suite is registered only with `--integration`. Filtered runs are
preferred to loading all integration cases when one data-backed behavior is
under investigation.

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
lua tests\run_lua.lua --integration --lua-test "Real quest data: Quest 1175 uses objective-text kill counts for XP"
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
- The unified Settings window has General, Flight, Quests, Skills, Nav, Route,
  and Debug tabs. Startup/catalog preferences, navigation, route search and
  grouping, task-time estimation, and FakeWoW export controls stay in their
  corresponding tabs.   The Task List's Show menu filters completed and future
  rows at render time without changing task sources or order. Showing future
  rows must not change the automatic navigation target from the next actionable
  task. It loads one
  location-resolved planner-input snapshot only when
  requested, showing immediately available and conditional future tasks with
  the unlocking quest identified. Available-quest source filters apply to
  pickups and their future objectives/hand-ins as one chain; current quest-log
  filters do not hide those future stages. Source filters apply to every Task
  List ordering, including Reach Level. Changing planner options marks the snapshot
  stale; build a plan from the Route tab to apply updated inputs. The Current
  route plan sort consumes the latest plan without starting another search or
  recollecting task sources. Status, location, progress, level,
  requirements, and notes have separate columns. The Route tab exposes the
  search algorithm, candidate order, greedy seed, minimum-improvement
  threshold, ready-quest delay penalty, and combat difficulty. The optimization
  target remains to complete selected tasks (or the selected level target) in
  the shortest estimated route, using branch-and-bound; benchmark workflows
  remain the place to compare search variants.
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
- Persisted all/any goal plans for reaching a level or completing a quest.
  The planner hydrates an `ActionState` from the live character snapshot,
  including quest objectives, bags, bank, flight paths, and XP where needed.
  It simulates quest acceptance/objectives/turn-ins and level transitions in a depth-first
  branch-and-bound shortest-estimated-time search over the collected candidate
  stops, including an available Hearthstone as an optional single-use travel
  leg. Production search has no fixed depth limit; tests and other callers can
  still set the goal planner's `maxDepth` option explicitly. Each route stop is
  searched as an individual action. Dynamic area-sweep grouping is not used;
  source-point clustering remains a pre-search step. Search states are
  memoized by quest content,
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
  and the bookgiver filter affects only quests started by NPC 211022 or 211033.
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
- Quest-objective, quest-acceptance, quest-turn-in, item, skill, recipe,
  and already-planned flight-path events update existing route tasks in place;
  completed tasks are hidden and the optimizer's original ordering is
  preserved. Quest acceptance activates only its preplanned objective and
  hand-in stages, and quest completion activates an already-planned hand-in
  in both the live task rows and the planner snapshot used by subsequent list
  refreshes.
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
- Quest-related task buttons resolve quest IDs for objective, available-quest
  and turn-in tasks, using the modern quest-details API with a quest-log
  selection fallback.
- Secure route targeting keeps current-task names first and includes eligible
  nearby mob and quest-NPC spawn identities from loaded tasks. Mob objectives
  use individual QuestieDB spawn points rather than broader tracker-area
  markers. Tests cover the 400-yard boundary, alternate spawns, unavailable or
  blocked tasks, object and dungeon-entrance exclusions, the macro limit, and
  combat deferral.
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
- Object-only drops remain unavailable from the Auction House. When QuestieDB
  identifies the item as a non-quest item, it can be precollected before quest
  acceptance; unknown-class or quest-item drops remain gated.
- Auction House eligibility uses QuestieDB item flags and sources without
  querying client item metadata; ordinary and crafted objectives, including
  Lesser Troll's Blood Elixir (3388), use the fallback unless QuestieDB marks
  them non-auctionable.
- Buying a collect objective from the Auction House costs no activity time, and
  the goal action cost picks an Auction House candidate over the travel-closest
  farm when its travel beats the farm's travel plus farming time.
- QuestieDB dungeon entrances adopt the OneForAll key when the dungeon names
  match (ignoring a leading "The"), so a quest mapped only by QuestieDB and one
  mapped by OneForAll share a dungeon region descriptor, not a synthetic
  `dungeon-entry:<key>` task. Wing-split instances such as Scarlet Monastery
  keep separate QuestieDB keys.
- Dungeon identity and entrance anchors belong to the quest task; the travel
  planner derives entry/exit legs from that metadata. Entry costs 40 minutes,
  leaving adds no traversal cost, and a later re-entry costs another 40
  minutes. Interior objective activity is estimated from its mob levels and
  collection drop rates, scaling with simulated player level independently of
  the entry charge. Tests cover interior pickups, starting and finishing inside,
  repeat visits, dynamic discovery, hearthstone, replay, and displayed
  entry/exit travel guidance.
- Quest items sold only by vendors (Dry Times, 116) get vendor-category
  objective stops with no activity time, not the quest hand-in fallback.
- Travel-model setup and hub-matrix construction yield in bounded work slices
  when built in a route-build coroutine; later quest-event lookups do not yield
  outside a coroutine.
- Flight, boat, zeppelin, and tram travel rows are reconstructed from ToDo's
  local transit graph and current player position, without consuming
  `MapWise.RouteUI:Itinerary()`; completed flight legs disappear after arrival.
- The displayed route is a typed sequence of transit and task nodes, with
  transit legs interleaved before their destination task; task rows and gap
  estimates do not display MapWise itinerary details.
- Profession cap eligibility after level changes using fake WoW and QuestieDB
  data; switching master-data endpoints invalidates source caches.
- Final route ordering changes when travel-time costs change, and route refresh
  events arriving during an in-progress build survive the handoff.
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
| `oneForAll` | World/dungeon metadata, reagent sources, and trainer/profession master data |

## Player actions and projected route API

- `ToDo.ActionState.Create(seed)` creates an isolated player snapshot.
- `ToDo.ActionState.Reduce(state, action)` returns a new snapshot plus
  ordered WoW-shaped event records. Supported action types are `acceptQuest`,
  `turnInQuest`, `lootItem`, `consumeItem`, `setBagCount`,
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
  quest collector accepts projected-state input. The loop never
  writes to live player state or calls MapWise's visible route UI.

The test suite includes an end-to-end simulation through the production
available-quest collector and route optimizer, plus a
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
