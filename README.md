#  ToDoTracker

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

## Route targeting

Bind **Target route task** under ToDoTracker in the game's key bindings. The
button uses the current task's target names first, followed by actionable mob
objectives and quest NPCs from the next 10 route tasks whose recorded spawn is
within 400 yards on the same continent. Future or unavailable pickups and
unfinished hand-ins are excluded. Object locations and dungeon-entrance
approximations are not treated as nearby NPCs. Position data is an estimate,
not proof that an NPC is present.

The secure macro has a 255-byte limit, so not every name will necessarily fit.
It tries names in order with `/targetexact`, without relying on nameplates.
Updates are deferred during combat and applied afterward. The existing `tar`
macro is synchronized if it exists, but is not required for the binding.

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
Uniqueness can be unknown while tooltip data is unavailable. The planner still
offers vendor and crafting alternatives for such items and notes that
uniqueness is unverified. It offers an Auction House purchase only when client
item data (`GetItemInfo` bind type) confirms the item is not bound; only items
confirmed unique lose all purchase and crafting options.
Offline state exports include neither item tooltips nor bind data, so their
uniqueness is generally unknown and they offer no unverified purchases. OneForAll's book location
supplies missing library-book objective coordinates. The book container is not
a quest starter, and library-book quests have no pickup task: the librarian
only offers them while the book is in bags and completes them in the same
dialog, so the route collects the book, then hands it in (hand-in-only).
A quest counts as a book hand-in when QuestieDB lists a GameObject and an NPC
as starters, the NPC also finishes it, its single objective is an item, and
OneForAll catalogs that item as the quest's book (or a known librarian starts
it). This covers Garion Wendell's books and, by the identical data shape, NPC
5497's books 84395–84402; the latter are not yet confirmed in game. A book
quest whose book has no routeable location is listed as unmapped rather than
offered as an impossible pickup. Librarian quests with no objectives, such as
Friend of the Library (78150) and Greater Friend of the Library (79536,
82208), are reputation milestones completed by handing in other books; they
cannot be accepted and are excluded from availability (`library_milestone`).

Buying a collect objective from the Auction House costs travel only, with no
per-item activity time. Because candidate locations are chosen by travel, the
planner also checks each Auction House candidate against the closest farm's
travel plus farming time and buys when that is faster.

For a selected mob-drop source with a known QuestieDB drop rate, collection
time uses the remaining item count divided by that rate as the expected number
of kills, with the existing per-kill and mob-level adjustment. Rates are
estimates, not guarantees; if the selected mob's rate is unknown, the planner
falls back to one activity per item. This estimates farming at the chosen
location, not incidental kills while traveling between other tasks.

World objects that drop an objective item are a last resort, used only when no
mob drop, vendor, Auction House, crafting, or marker location exists. Generic
random-loot chests (Solid Chest, Battered Chest, Large Iron Bound Chest and
similar) give an item only by chance, so they are never item objective
sources, including Polestar's fallback object locations; quest-specific chests
such as the Duskwood Chest are kept. An item whose only sources are such
chests (Truesilver Bar for 2762) is unmapped unless another source, such as
the Auction House or a learned crafting recipe, is enabled.

The Target Goals Quests tab's **Quest item sources** dropdown selects which item sources
the planner may use: all (nearest), Auction House only, drops only, crafting
only, or Questie sources only.

Crafting uses recipes the character has learned. Recipes are captured live
from the client each time a profession window (including Mining's smelting
list) is open, merged per character, because the client shows one profession
at a time; open each profession once to record it. The recipe definitions are
master data (`recipeCatalog`); learned recipe IDs and profession skill are
character state (`knownRecipes`, `professions`), and both travel in state
exports. For an item objective with a learned recipe the route adds an
optional chain: gather each missing reagent (mob drops, Auction House, or
gathering nodes the character's skill can harvest), then craft at the
recipe's station (for example a Forge) or anywhere when it needs none. If the
item has no other source, the objective waits until the crafted item is held.
Owned reagents are counted from bags. Unlearned recipes are not offered; the
objective details note them. Not yet modeled: reagents that must themselves be
crafted, and faction restrictions on crafting stations.

Items verified as non-unique that QuestieDB lists as sold by friendly vendors are offered as a
vendor source, whatever item-source setting is selected, and buying them also
costs travel only. For example, the Dry Times (116) drinks route to their
barkeeps instead of the quest's hand-in NPC. Vendor-sold quest-class items
remain unavailable before the quest is accepted.
When an item has more than five named enemy sources, its task title says
"Many enemies" instead of listing them all. This only shortens the display;
the planner retains the full source data and its separate source cards.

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

`core/WalkNetworkData.lua` is a precomputed walking network for the Eastern
Kingdoms and Kalimdor: one node per 250 yd cell of QuestieDB quest
giver/turn-in/objective points, each linked to its nearest neighbours with the
measured length of a MapWise walking route (roads plus terrain grid).
`core/WalkNetwork.lua` snaps both endpoints to their nearest node (within
400 yd) and scales the straight-line distance by the network path's detour
ratio. The builder precomputes every node pair's shortest-path detour ratio
(quantized to 4% steps), so runtime lookups need no graph search. Pairs the
network does not cover, or whose snapped nodes are disconnected, have no walking
estimate. Estimates are never shorter than the straight line, so the planner's
straight-line lower bound stays admissible. Some disconnected Eastern Kingdoms
components have additional connections measured along MapWise user-reviewed
roads, with estimated straight-line approaches to those roads; the data records
their edge indexes in `estimatedBridges`. Other disconnected components remain
unconnected. For Zephras (world 2991), the
network instead stores MapWise's user-reviewed road edges and precomputed
road distances. Each endpoint connects to the closest point on a road,
without a distance cap; the straight-line approach to that road is an
estimate, not a verified walk. Disconnected road components remain
unconnected. These costs do not yet provide the road geometry as a detailed
walking itinerary. This Zephras policy does not change the existing 400-yard
node coverage limit for the other worlds.
Before building a route, the planner checks selected and conditional tasks
against walking, known transport, available Hearthstone, and reachable projected
flight discoveries. It stops and lists tasks without a modeled connection;
missing coverage does not establish that a task is unreachable in the game.
Newly discovered tasks are checked during search as well. Candidate previews
remain available for inspecting tasks, but do not produce a route. World 2991
was observed on the tested Forever client; the airship definitions and road
review status are MapWise data, not independently verified live routes.
Level-goal searches also prune with an optimistic remaining-XP bound: the
cheapest activity time (objectives valued by mob XP plus a share of their
turn-in XP, topped up by XP grinding when offered) that could earn the XP
still needed. It ignores travel, so it is loose when travel dominates.
All-task candidates are tried nearest-first from the current point. During a
goal-directed first-solution search, actions belonging to the configured goal
are tried before unrelated actions, then ranked by travel plus activity time.
Normal goal searches retain nearest-first exploration. Finished tasks sort
last, and ranking only steers the search, so route costs remain exact.
Published search routes reuse each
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
Rebuild the quest-location data after QuestieDB or MapWise updates with
`lua offline\build_walk_network.lua --merge core\WalkNetworkData.lua --out core\WalkNetworkData.lua`
(about 40 minutes of MapWise
measurement; `--continent`, `--cell`, `--radius`, `--neighbors`, and `--out`
adjust the build). `--reuse` recomputes distances from the measured edges
already in the output file (about 20 seconds). To replace only the Zephras
road graph without remeasuring the other worlds, use
`lua offline\build_walk_network.lua --roads --continent 2991 --merge core\WalkNetworkData.lua --out core\WalkNetworkData.lua`.
To find additional reviewed-road connections between disconnected Eastern
Kingdoms components, run
`lua offline\build_walk_network.lua --connect --continent 0 --merge core\WalkNetworkData.lua --out core\WalkNetworkData.lua`.
This tries up to 50 nearby node pairs per component and leaves components
disconnected when no qualifying route is found. Run it again after rebuilding
the quest-location network if those connections are needed.
`--merge` preserves worlds not rebuilt by the command; without it, a build
writes only the selected data to its output, dropping Zephras from a regular
terrain-based rebuild.

Until the first search result is published, the route list shows the build
stages as rows: collecting tasks, the travel-time model, and the goal search.
Each row shows its percentage (live goal, depth, state, and prune counts for
the search), then a check and the time it took. An existing route remains
visible until a new result is found. Builds without goal search instead use
the route ordering stage. Travel-model lookups made after the hub
matrix pass no status text, so they do not overwrite the current phase status.
By default, the first usable route is the complete task list in nearest-first
order and the search pauses there. Resume the build to apply the advanced route
optimization step.

In-game goal search yields at a 50 ms work checkpoint to let the client run;
remaining-travel bounds also check during their location comparisons and tree
construction. Individual slices can take longer and may cause visible stutters. The
ToDoTracker Log reports cumulative goal-search timing at yields roughly every
10 seconds and when search stops: active wall time, route-publication time
(included in active), wait time between yields and resumes, expanded states,
yield count, and the longest measured slice. Wait time includes pauses and
combat suspension; these wall-clock measurements are not CPU profiling.

The TomTom arrow, Blizzard waypoint, and optional MapWise route all target
the place to walk to now: the boarding flight master, boat or zeppelin dock,
or tram station when the planned travel to the task starts with transport
(the first leg of `RouteOrdering.TravelPath`), otherwise the task location
(or a dungeon entrance). No display follows a precomputed path. MapWise's
path checkpoints are turned off, so while its route is active its waypoint
marks the same destination. The target is re-evaluated on
`PLAYER_CONTROL_GAINED` (landing), `ZONE_CHANGED_NEW_AREA`, and
`PLAYER_ENTERING_WORLD`, and every display is retargeted when it changes.

With the task list or a route loaded, `/todotravel <questID>` prints the live
origin, task destination, walking segments, transport legs, and model total
for a mapped task. This is a read-only travel diagnostic; it uses the same
movement, flight-path, walking-network, and transport snapshots as the task
estimate.
Use `/todotravel status` or `/todotravel status <questID>` to compare the
cached Nearest row estimate with a fresh travel calculation and inspect the
movement-refresh and ordering-job state.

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
The view has **Flight**, **Quests**, **Skills**, and **Route** tabs. The Flight
tab shows Kalimdor and Eastern Kingdoms as continent panels, with captured
flight masters placed on each panel. A check mark means discovered, an
exclamation mark means undiscovered, and a question mark means the node or
continent has not been classified. The panel IDs are resolved from the live
client map names, so WoW Forever map-ID variants are displayed on the correct
continent. The Quests tab contains only quest loading
and filtering controls; it does not display a task table or search field. The
Skills tab shows its loaded task sources, and the Route tab shows the offline-tested
planner configuration, with **Build route** at the bottom. The live planner
always uses objective-only grouping, depth-first search, nearest-first
candidates, no greedy seed, no hand-in delay penalty, exact improvement checks,
with the nearest-first route shown first; resume the build to apply advanced
optimization. The individual heuristic controls remain available only to
offline benchmark experiments.
The Quests tab also contains the quest-specific **Levels above player** and
**Minimum quest XP rate** sliders, with the XP-rate slider on the left and the
level-window slider on the right, plus a **Quest item sources** dropdown. These
controls are not shown on the other tabs.
During a build, the control pauses and resumes the same search; pausing keeps
the current best route visible. Changing Target Goals options marks the loaded
snapshot dirty and requires another load before a new build.
If a quest already in the loaded inputs is accepted during goal search, the
search restarts from the reconciled character state without reloading the task
sources. The current route stays visible until a new result is found. If the
change cannot be reconciled safely, Target Goals must be refreshed instead.

Quests are planned whole, from pickup through objectives to hand-in, before
character state is applied. Every item objective gets its collection task even
when the item is already in the bags; during the search, held items are
allocated to quests (active quests first, then the planned order), and a task
whose allocated items are already held costs nothing. If an item is later sold
or used elsewhere, the collection task is already part of the plan. Child
quests that a parent requires (including repeatable ones) are planned for any
discovered quest, regardless of the level window or repeatable filters;
children Questie marks hidden are not requirements. A discovered quest whose
tasks need a task that cannot be planned is excluded before the search and
named in the discovery warning, rather than leaving the search at a dead end.

In **Complete all tasks**, the **Abandons** button on the task-source tabs shows the
recommendation count after loading tasks and jumps to the section at the
bottom of the Quests list. It also reports when none qualify, evaluation fails,
or tasks need reloading. The section can suggest held,
unprogressed quests to abandon before building. A known NPC or object pickup
must be within the configured area-sweep distance of another required loaded
task's candidate location. Known running timed quests, unknown progress, disabled
pickups, incomplete cached stages, and quests not currently eligible for
reacceptance are excluded. This proximity heuristic does not guarantee a
time saving or that the chosen route visits the nearby pickup.

Each suggestion has an **Abandon** button with a confirmation dialog; quest
progress and quest items may be lost. The addon never abandons quests without
confirmation. Suggestions are advice only: the route never assumes a quest is
abandoned, so it plans with every held quest. When an abandon is confirmed,
Target Goals drops that quest's tasks, reusing cached quest stages and updating
dependent availability without reloading tasks when possible (otherwise
Target Goals explains why a reload is needed), and the route is marked for
rebuilding.

The planner's find box searches the displayed planned task titles and details
without filtering the route. Typing jumps to the first match; Find Next or
Enter advances and wraps. The Map button toggles numbered route-task markers
on the MapWise world map; use its normal zoom and pan controls to explore.
Hover a marker for its task, or hover a planner task to highlight its marker.
Markers sharing a location are offset for access and do not indicate exact
coordinates. Tasks without world locations are reported when the overlay is
enabled; locations that cannot be projected onto the current map are not
shown. The overlay displays planned task locations, not the actual travel
paths between them, and requires MapWise.

The search has no fixed action-depth cap. While looking for a goal-complete
route, it can show progressively deeper simulated partial routes at
50-decision intervals. Each decision may group
several nearby tasks. Partial routes do not reach the goal and are not proven
optimal. Search continues until it finishes or reaches the **Route search time
limit** in Settings (default 10 minutes; 0 means no limit; a change applies to a
running search). If the limit is reached before any result is found, the
previous route remains visible, if there is one. After the search stops,
complete the steps of a partial route and rebuild to plan the remaining work.

Same-level XP gains and confirmed partial
objective progress normally do not restart an active search.
New candidates are replayed
against current character state before they are shown, and marked approximate
because the search used its original snapshot; rebuild to search from current
state. Invalid candidates are not published. Objective completion, quest
acceptance or turn-in, and supported inventory changes still restart the search
from updated inputs without reloading all tasks; unchanged signals and zone
changes do not stop it.

A dead end, where no remaining task has a modelled next action, is treated as a
planner or task-data defect. The search stops with an error instead of trying
other orderings. The ToDoTracker Log records the depth, level and last task,
then each remaining task with its reason: a level gate, an unfinished or
missing prerequisite task, a full quest log (or a pickup that would trap it),
an unavailable quest, missing
items, or a failed simulation. Root causes are listed before tasks that only
wait on another remaining task. The previous route stays visible.

For the first route, candidate ranking favors nearby work. The default
ready-hand-in delay penalty is off because the fixed-budget benchmarks found
that adding it worsens route quality. Actual route estimates and comparisons
use the unweighted travel and activity times; this is a search heuristic, not
a guarantee that nearby quests are completed together.

The live planner continues searching for shorter valid routes after the first
complete route. Manual **Pause/Resume** remains available from the build
control, but the automatic optimization policy is fixed to the
offline-tested behavior.

The search always enforces the same prerequisites, inventory, quest-log capacity,
level/XP simulation, travel model, grouping and mandatory pickup/hand-in pairs.
While a build is paused, **Reload tasks** (in game) or **Load tasks** (web)
stops the paused build and reloads task data; build a new route afterwards.
The **Quest data window** accepts -60 to 60: 0 limits quests to the player's
level and negative values filter out quests above `player level + value`.
Time spent paused does not consume the goal-search time budget. Existing
cancellation and search limits still apply.

The live planner uses **Objectives only** grouping. An objective anchor consumes
every eligible objective within the **Area sweep size** (in Settings; default
200 yards) as one planner action, but only for objectives whose quest level is
no more than five levels above the simulated player level. Higher-level
objectives remain separate until they are reasonably level-appropriate.
Pickups and hand-ins remain separate actions. Clustered and Off grouping remain
available to the offline benchmark scripts for comparison, but are not exposed
by the addon.

The Route tab does not expose heuristic switches. The live addon always uses
the configuration selected by the offline fixed-budget benchmarks; changing
the selected target, task sources, quest level window, or objective filters
does not alter those planner settings.

When all of a quest's objectives can be completed before acceptance and it
starts and ends at the same giver, the planner waits for those objectives,
then treats pickup and immediate hand-in as one choice. Both tasks remain
visible in order, and acceptance still needs a free quest-log slot. Quests
with different givers or acceptance-required objectives are unchanged; actual
hand-in-only quests still have no pickup task.

Planning enforces the 40-quest log: every held quest occupies a slot, and
pickups wait until space is available.
When every task must be done, a pickup is also refused if accepting it would
leave every slot held by quests that no remaining task hands in while another
pickup still needs a slot; the route does a quest that frees its slot first.
This is a necessary condition, not a full capacity proof. A log already held
entirely by quests without hand-ins remains a dead-end error.

Some quests exclude each other (Questie `exclusiveTo`): doing one makes the
others unavailable, so a route cannot contain them all. Among available
pickups, each such group keeps one quest: the character's latest choice, or
the starter nearest the player until a choice is made. The others and their
follow-up quests are left out, and Target Goals shows which quest was kept.
Right-click the kept pickup in the route or Target Goals and choose **Do
instead: …** to switch; choices are saved per character and need a task
reload. Exclusive quests that only become available later in a chain, and
quests needing more of a shared item than can be obtained, are still reported
as dead-end errors.

When a quest starts from an item that drops from mobs or objects, the pickup is
that item's drop sources; NPC or object starters listed beside it are ignored.
This matches what Questie shows in game: it draws the item droppers first and
they fill its per-quest icon limit, so the other starters (for example Bath'rah
for Ira's Dagger, 96137) never appear. Other starters are used only when the
start item has no located source.

Quests done at an object (books, chests, gathering items) can be guarded by
much stronger mobs than the quest's level suggests. For each object place, the
planner finds the highest-level hostile or neutral NPC spawned within the
**Danger radius** (Options, default 110 yards, 0 turns it off) on the same map.
When the object has several locations, the safest one counts. That danger
level then applies to the whole quest:

- The planning horizon uses the higher of the quest level and the danger
  level, so a level-20 book guarded by a level-55 elite waits until the
  character is in range.
- Each stop at the guarded place costs an extra 60 s × (2^(danger − player
  level) − 1). This is nothing at or above the danger level, and doubles for
  each level below it.

The route and Target Goals show the NPC responsible, for example "Danger level
55: Karos Razok (level 55 elite) 101 yd away" for book quest 79096. QuestieDB
"??" placeholder levels (such as Season of Discovery event bosses) are
ignored. Neutral event NPCs and spawns just across a zone border may still
make a place look more or less dangerous than it is in game. A radius change
applies on the next task reload.

When a quest objective has no known location, the planner can use locations
from its other objectives as an approximate search area. This is an assumption,
not a confirmed location; the route and Target Goals identify it as approximate.

Right-click a quest task in the route or Target Goals and select **Blacklist
quest** to exclude all its stages, including objectives and turn-ins for
accepted quests. This does not abandon the quest. Its steps, plus any steps
that depend on them, are removed from the current route immediately. Only the
location choices next to the gap are updated; the route is not rebuilt. If a
build is running, it keeps the stripped route visible and its search restarts
without the quest, so the result never depends on it. An abandon outside the
route assumptions marks the current route for rebuilding when cached stages can
be reconciled.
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
(time limit, depth limit, search/queue limit, stopped by you, or task
clustering preventing a proof). A search that reaches a dead end is labeled
"Search error · dead end". Hover it for candidate and
state counts.

For planning, identified quest objective items are assumed to be consumed at
hand-in; actual consumption is unverified. Shared items are counted separately
for quests whose hand-ins are still pending. If more items are needed but no
collection task is available, the planner can report a partial route.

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
