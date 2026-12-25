#  ToDoTracker

ToDoTracker is a World of Warcraft addon that plans tasks from the character's
current state, enabled task sources, goals, and constraints. The FakeWoW
simulators and offline tests run the production planner with local QuestieDB
and MapWise data.

See [REQUIREMENTS.md](REQUIREMENTS.md) for the living, reviewable behavior
contract. It distinguishes user-confirmed requirements from behavior that is
only represented by current tests.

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
button's nearby macro targeting searches loaded tasks for actionable objectives,
available quest pickups, and completed turn-ins with NPCs within 400 yards.
Future, unavailable, and completed work is excluded. Object locations and
dungeon-entrance approximations are not treated as nearby NPCs. Position data is
an estimate, not proof that an NPC is present.

The target macro independently selects nearby actionable NPC and enemy names
from the loaded tasks, prioritizing the closest candidate as the player moves.
Available quest starters, hand-ins, and mob objectives can all contribute
targets; future and completed work is excluded. For mob objectives, it checks
individual QuestieDB spawn locations for the unfinished objective rather than
treating Questie's broader tracker-area markers as mob spawns. Objective targets
are considered independently of route order and prerequisites, but must still
be present in the loaded task set and within range. Clicking a task row does not
change macro targeting. The quest icon still opens the quest log.

The enabled Blizzard waypoint and TomTom arrow follow the immediate walking
target for the first visible task in the selected Task List ordering: its next
boarding point when transport is needed, otherwise the task location. MapWise
uses mixed mode to route to the task's actual objective, including available
transport legs. Rows hidden by Task List filters, including craft/reagent rows
hidden by **Other options**, are not automatic navigation targets; changing
those filters updates navigation without reordering the task snapshot. Clicking
a task pins navigation to it and highlights it orange; clicking that pinned
task again restores automatic top-task tracking and removes the highlight. This
manual/automatic mode only affects navigation, not macro targeting.

The secure macro has a 255-byte limit, so not every name will necessarily fit.
It tries names in order with `/targetexact`, without relying on nameplates.
Updates are deferred during combat and applied afterward. The existing `tar`
macro is synchronized if it exists, but is not required for the binding.
The draggable **Target Macro** HUD shows the exact names currently included in
the bound macro, in nearest-first order, plus any names omitted by the 255-byte
limit. Use `/todotracker targethud` to show or hide it; its visibility and
position are saved.

## State simulation architecture

The online addon and offline tools use different state adapters around the
shared Lua library in `core/`. `WoW/` holds the live and fake client adapters.
The game's windows and event bindings live in `game/`. The web runner skips
those modules and the Task Explorer; it still uses the shared build entry
point in `game/FlowUpPlanner.lua`. The browser is the current offline front end.
`game/TaskListOrdering.lua` owns Task List dependency, travel-order, and
completion-estimate algorithms; `FlowUpPlanner.lua` invokes them while
orchestrating route builds and updates. `game/RouteTaskPresentation.lua`
owns task labels, route-header text, and the search-status helper.
`game/RouteBuildRunner.lua` owns sliced coroutine execution, pause/combat
handling, and resume scheduling for route builds; `FlowUpPlanner.lua` owns
route evaluation setup and finalization.
`game/PlannerTaskListControls.lua` owns the Task List filtering and ordering
controls used by `game/PlannerWindows.lua`.
`game/ZonePlanProfiles.lua` contains generated, character-independent route
orders for each mapped zone; `offline/zone_plan_ortools.py` and
`offline/build_zone_plans.ps1` build those profiles without a character state.
`Taxi/FlightPathKnowledge.lua` owns character flight-profile persistence,
captured taxi snapshots, map-location reconciliation, and flight discovery
tasks; `FlowUpPlanner.lua` supplies its route/source dependencies.
`game/TaskExplorerRecipes.lua` owns recipe workflow snapshots and task/row
projections; `game/TaskExplorerPlannerRows.lua` builds task-tab, Zone Prep,
exclusion, and abandon-recommendation projections; `game/TaskExplorerFlight.lua`
owns saved flight-profile projection and continent grouping. These modules
provide data to `game/TaskExplorer.lua`, which owns the UI.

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
stays eligible. Auction House eligibility and precollection use QuestieDB item
classes, flags, and drop/vendor records only; the planner does not query live
item metadata or tooltips. Quest-class, `QUEST_ITEM`, `NO_AUCTION`, quest-only,
and object-only non-reagent items are excluded. Other items are assumed
auctionable, including crafted quest items such as Lesser Troll's Blood Elixir
(3388). This deterministic fallback can include an item that is not actually
listed or whose client-only binding/uniqueness is not represented by QuestieDB.
Items looted only from world objects (no vendor, NPC, or container source) are
quest-only too unless they are trade goods/reagents (item class 5 or 7), since
QuestieDB often mislabels such quest loot as consumables (for example quest
2438's Emerald Dreamcatcher). Object-only loot is not bought or precollected.
Client-only uniqueness and binding restrictions are intentionally not used to
suppress sources because they are unavailable to offline planning and
regression tests. Bookgiver quests use the ordinary QuestieDB quest pipeline;
the only Bookgiver-specific behavior is the optional filter matching NPC
starter IDs 211022 and 211033. When an NPC is both starter and finisher, the
generic quest pipeline uses that NPC for pickup, even if QuestieDB also lists
an object starter. A listed item starter is accepted only when its QuestieDB
`startQuest` field matches that quest, and a valid item starter takes
precedence over NPC starters.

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
Task List's "Fastest objective completion" ordering compares travel and
estimated work for available item sources, including known bank stock,
partial bank-plus-source plans, point-specific drop rates, and learned
crafting recipes with their reagent work. **Other options** reveals slower
source plans and their breakdowns. Turn off **Include activity** in Settings >
Quests to rank by travel only. "Time to complete" includes estimated quest
activity time by default and estimates all remaining objectives and the
hand-in.
The separate "Time to complete quest chain" ordering extends a quest's
remaining completion estimate through its linked next quests, including travel
from each hand-in to the next pickup. It reuses cached per-quest routes and
refreshes the inter-quest travel legs when the player's position changes.
The **By level** sort orders eligible tasks lowest-level first, with current
travel time as the tie-breaker for tasks at the same level; required
prerequisites always appear first, even when that means a higher-level task
precedes its dependent. Unknown or dynamic levels appear last.
A pickup waiting on a pre-quest objective is marked **Future** until that
objective is satisfied.
Outside Path mode, the Task List groups visible rows by quest for display while
leaving the ordered task snapshot unchanged. A quest's position follows its
first pending row in the selected ordering, with its hand-in displayed after
its other rows. Optional Zone, Level, and Status grouping controls have been
removed.
Quest names in the Task List show their Questie chain position: for example,
`3/4 · Next: Westfall` or `4/4 · Ends`; a standalone quest shows `1/1`.
Next-quest zones come from its objective locations and can list multiple zones.
If those locations are unavailable, the row says `location unknown`.
With **Zone plan**, the current zone is first and other zones sort by the
precomputed median quest level, then zone name; areas without median data follow
known zones. Each section still shows its minimum pending quest level.
Zone-plan sections are recalculated from visible tasks on every render.
Within each zone, tasks follow that area's static optimized plan; unmatched
tasks remain visible after the planned tasks in that zone. Task names show the
profile action rank (for example, `[#257]`); unmatched tasks show `[unranked]`.
Zone plan order retains an existing task location or resolves one from its
candidate points so navigation can use the selected task.
In Zone plan mode, each zone heading also has a MAP switch. Switches are
independent, and each map shows that zone's complete static plan, including
actions that are currently completed, filtered, or unavailable.
For partially completed quests, enabling **Options > Filter > Task: Completed**
or **Task: Future** keeps those steps alongside the quest's other steps;
completed steps do not add time to the remaining-completion estimate.

Choose **Options > Zone Guide** in the Task List to open a separate window.
The left-side zone list links to every zone section in the guide, and clicking
a zone scrolls to it. The list shows concise readiness labels; readiness
reasons, local-only quest counts, and (for ready zones) minimum quest levels
appear beneath each zone name in the right pane. Each zone's counted,
collapsible sections show incoming quests whose pickup is in another zone,
objectives and hand-ins in that zone, and unlearned vendor-sold recipes for
professions your character has. Local-only pickup/objective tasks and pickups
inside the zone are omitted; pending hand-ins are listed in a separate section
at their hand-in location. The zone navigation item and section header still
show the count of distinct local-only quests represented by pickup, objective,
or hand-in tasks in that zone; this count does not create sections for zones
with no other guide entries. The six capital cities are marked as neutral
**HUB** locations rather than outing-ready destinations. Their local pickups
and turn-ins have a dedicated section, and outbound quest work is grouped by
destination.
The guide's **Recommended next** line uses the loaded Task List tasks and
current time estimates to suggest one located, actionable stop, excluding
future and prerequisite-blocked steps. It ranks by estimated travel plus work;
when the Task List is sorted by **Nearest**, it ranks by travel time only.
With **Current route plan**, it reports the route's next stop instead.
Pickup tasks are grouped by giver/location, objectives are grouped by quest,
and both are shown as compact indented lists rather than large task cards.
Known quest and task levels appear in each task row's metadata; the zone header
continues to show the minimum quest level. The minimum uses unfinished quest
pickups in the zone, single-zone objectives, and hand-ins; quest level is
preferred, with task level as a fallback. Multi-zone objective alternatives
remain listed but do not set a zone's level. Recipe and skill tasks do not
affect quest-zone levels, and zones with no known quest-work level show it as
unknown rather than defaulting to level 1. Dungeon
work is grouped under the dungeon's name rather than the outdoor map used for
its entrance. A dungeon with relevant quest work in the planner snapshot gets a
zone entry even when that work is local-only; the guide is not an all-dungeons
catalog. Not-ready zones identify the quest pickup and its starter zone in
plain language rather than exposing internal task keys.
Recipe item names are
matched to captured trade-skill recipe names
after their prefix (for example, `Plans: `) is removed. Open each profession
window to let ToDo Tracker capture its recipe catalog before loading or
reloading the Task List. These rows are
also included in the main Task List as a nested workflow that resolves its
acquisition step from current inventory. **Learn Profession: Recipe** is one
learning task; while its item is not in your bags, learning is marked as future
work because its prerequisite state has not been reached. The Task List's
**Future** filter hides or shows it alongside future quest stages, while a
currently available acquisition step remains visible. The learning instruction
changes to using the recipe item once it is in your bags, and the task remains
incomplete until the client confirms the learned recipe. If the item is in your
bags and other learning gates permit it, the acquisition step is omitted and
learning becomes locationless zero-travel work in **Nearest** ordering, without
a map waypoint.
If it is in your bank, the workflow adds **Take from bank: Recipe item** and
routes to a mapped bank when available; external purchase choices are
suppressed. Otherwise, **Get recipe: Recipe item** routes to available vendor
sources. Auction House candidates are kept separately in Task Explorer's
**Shopping** tab and are never selected as automatic route stops; check current
stock and price in-game. Bag and bank inventory changes re-resolve these rows
without reloading unrelated task sources. The
steps participate in Task List ordering and navigation, but are not added to
planner actions or goal search; in **Current route plan** ordering they follow
the generated route. When Route has a zone scope selected, only recipe workflow
steps located in that zone are appended. The observed `NEW_RECIPE_LEARNED` event confirms the
recipe and saves its knowledge for that character. If no mapped vendor source
is available, the workflow remains listed without a waypoint; this unknown
location is not treated as self work or zero travel.

Recipe vendor availability is checked by NPC rather than by hard-coded recipe
item IDs. When recipe tasks are generated, the addon compares Questie's runtime
NPC blacklist with its static blacklist and filters vendor points Questie has
dynamically hidden. If all catalog vendors for an item are hidden and there is
no bag, bank, or Auction House alternative, the acquisition remains listed as
future work. Other vendor, bank, bag, and Auction House choices remain
independent. If Questie's event policy cannot be read, static vendor candidates
are retained and a warning is surfaced. This uses Questie's internal
event-related NPC policy; it does not prove that a vendor is spawned or has
stock, and it is rechecked when recipe task data is refreshed rather than at
automatic event boundaries.

The Task Explorer **Recipes** tab lets you choose individual recipe goals with
**Add**/**Remove** or **Select only**; **All unlearned** restores the default
all-recipes mode. Its **Early acquisition** row is off by default; enabling it
allows acquisition before the required profession skill. Skill gating applies
only when trusted recipe metadata provides a required skill;
the current live trade-skill capture does not establish that requirement.
Likewise, vendor affordability is enforced only when both the vendor price and
player money are known. Check vendor restrictions and price in-game when either
piece of data is unavailable.

Prerequisite-blocked future quests are labeled **Blocked · prerequisites**.

For destinations, **Ready** or **NOT READY** describes the current planning
window, not every quest ever associated with that zone. A red destination has
an outstanding pickup required by its loaded quest-task chain; catalog-only
cross-zone suggestions stay informational and do not make a destination red.
The guide shows the pickup and the destination steps so the current chain is
clear. Prerequisite-blocked future quest cards remain marked
**Blocked · prerequisites**, but that alone does not make a destination not
ready. Multi-zone objective candidates are alternatives and do not set any
one zone's level or readiness. A pending hand-in alone does not block a zone.
Tasks above the current planning ceiling are labeled **Later** and do not
block the current outing; if a zone has only later work, its status is
**LATER**. Dungeons use the same rule over the loaded in-window dungeon tasks:
required preparation for the chosen outing blocks entry, while later-level
quests do not. Completion means all loaded work in the current window is
complete, not that the zone has no higher-level quests.
**HUB** cities are neutral staging locations, not destinations, and are not
included in **Only ready zones**. Ready destinations sort by minimum quest
level, then blocked destinations, later-only locations, and completed zones.
The guide is a display projection, not extra planner actions.
**Options > Filter > Task: Only ready zones** applies the same readiness
classification to the main Task List, showing tasks whose displayed location
maps to a green Zone Guide zone. A ready alternate candidate does not keep a
row displayed at a NOT READY location; tasks without a selected point use their
known candidate locations. It changes the displayed rows, not planner task
discovery or route ordering. Readiness is derived from the current planner
snapshot and recalculated when a new snapshot is published after confirmed
quest events or task-source refreshes; it is not a fixed zone list.
Zone Prep, Abandon Quests, and Future task projections can still load when the
player has no routeable world coordinate. Distance estimates and route
ordering still need a usable origin; in an instance, the addon may use a
separate dungeon-entrance fallback when one is available.

World objects that drop an objective item are a last resort, used only when no
mob drop, vendor, Auction House, crafting, or marker location exists. Generic
random-loot chests (Solid Chest, Battered Chest, Large Iron Bound Chest and
similar) give an item only by chance, so they are never item objective
sources, including Polestar's fallback object locations; quest-specific chests
such as the Duskwood Chest are kept. An item whose only sources are such
chests (Truesilver Bar for 2762) is unmapped unless another source, such as
the Auction House or a learned crafting recipe, is enabled.

The Route tab has independent **Quest item sources for routing** checkboxes
for AH, mob, craft, and vendor sources. The Task List's **Options > Filter**
menu has separate item-source checkboxes that only hide or show source-option
cards; they do not change route planning. Route search tries the selected
sources first and automatically includes Auction House candidates when those
sources have no candidate. If the goal search returns a dead-end result because
an item with no known location is required, it retries with an explicit
zero-travel **Unknown source** step. This step is red and warns that item
acquisition is assumed, not verified; budget-limited or partial searches do
not activate it.
If an unresolved item objective has no mapped source but its quest has a known
hand-in, the task remains routeable at that same-quest hand-in. Its row is
tagged **Unmapped source; route location assumed at quest hand-in**. This is a
route-location approximation only; it does not claim the item can be acquired
there.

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
Owned reagent counts use the character bag-snapshot reader, keeping crafting
progress consistent with the inventory state used by the planner. In Task List,
the craft is nested under its quest item objective and each reagent is nested
under its craft step; the route planner still keeps these executable stops
separate. Once the objective item is held, its optional craft and reagent tasks
are no longer needed. Unlearned
recipes are not offered; the objective details note them. Not yet modeled:
reagents that must themselves be crafted, and faction restrictions on
crafting stations.

### Blacksmithing Materials window

Open **Materials** from the Task List header or run `/todotracker materials`.
The window lists stocked items used as reagents in the captured Blacksmithing
recipe catalog, compares bag stock with the most recent bank snapshot, shows
the best direct sale value (Auctionator AH estimate after a 5% cut versus the
client's vendor sell price), and lists profitable crafts from recipes the
character knows. It does not enumerate every item in the bags or bank. Craft
gains compare the output's estimated sale value with
the direct-sale value of the required inputs; they are estimates, not guaranteed
sales or profit. Craft rows can compete for the same materials.

Enter quantities in **Reserve** to protect the remaining materials shown by
OneForAll's Skill-Up Helper. Reserves are saved per character but entered
manually, so this window does not change or recompute OneForAll's plan. Bank
recommendations stay disabled until a bank snapshot exists; open the bank to
refresh that snapshot. Open Blacksmithing once to capture its recipe catalog.
Bag, bank, recipe, item-info, and Auction House close events update the open
window without rebuilding the route; use **Refresh** to request a fresh estimate
at any time. The advisor does not craft, buy, or sell items.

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
For nearest-first route ordering, player-origin walking legs up to 400 yd use
straight-line distance instead of a network detour; longer legs and
task-to-task legs keep the network estimate. These costs do not yet provide the road geometry as a detailed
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

The Blizzard waypoint and TomTom arrow target the place to walk to now: the
next flight master, boat or zeppelin dock, or tram station when the planned
travel starts with transport (the first leg of `RouteOrdering.TravelPath`),
otherwise the task location or dungeon entrance. MapWise instead uses mixed
mode to route to the task's actual objective, so its route can include the
flight, train, and other transport legs beyond the next boarding point. On
`PLAYER_CONTROL_GAINED` (for example, after landing),
`ZONE_CHANGED_NEW_AREA`, and `PLAYER_ENTERING_WORLD`, the walking targets are
re-evaluated for the next leg while MapWise continues routing to the objective.

With the task list or a route loaded, `/todotravel <questID>` prints the live
origin, task destination, walking segments, transport legs, and model total
for a mapped task. This is a read-only travel diagnostic; it uses the same
movement, flight-path, walking-network, and transport snapshots as the task
estimate.
If the quest is absent or has no usable route point, the command reports which.
Use `/todotravel status <questID>` to inspect the row's route key, point state,
zone metadata, candidate counts, and first candidate coordinates. It also
reports whether the current route preserved its saved-template incumbent. In
Current route plan mode it notes that the travel model is not built for the
ordering; use another ordering if a fresh travel comparison is needed.
`/todotravel status` without an ID reports the first matching task row.

Use `/todotracker sources <questID>` to compare a quest's membership in the
Task List input, Zone Guide snapshot and conditional tasks, current Task List
source, and currently displayed Task List steps.

Hover a Task List quest row for the approximate remaining time through
unfinished objectives and hand-in, including pickup when needed. When Questie
reward data is available, the tooltip also shows the quest XP adjusted for the
current player level and the estimated XP per hour from that quest reward.

Source preparation resolves Questie and map-marker locations before planning.
XP-grind action construction also receives resolved enemy locations, separately
from the nearby-enemy source lookup, and does not read the client or convert
coordinates. The existing game build coordinator still orchestrates these
adapters for both clients; this is not yet a fully stateless coordinator.

The in-game Settings window combines general addon settings and planner
configuration. Its **General**, **Flight**, **Quests**, **Skills**, **Nav**,
**Route**, and **Debug** tabs replace the
former separate settings and Target Goals windows. General contains startup
and catalog-loading preferences. Nav
contains the route-navigation display integrations; Route contains
near-term planning and route-ordering controls. Goal-route searches optimize
until stopped. Quests contains task-time estimation controls,
including activity time and danger radius, plus the Quest abandon suggestion
radius used by Task Explorer. Debug contains
the FakeWoW state export. The Flight tab shows Kalimdor
and Eastern Kingdoms as continent panels, with captured flight masters placed
on each panel. A check mark means discovered, an exclamation mark means
undiscovered, and a question mark means the node or continent has not been
classified. The panel IDs are resolved from live client map names, so WoW
Forever map-ID variants appear on the correct continent. The Quests tab
contains the Available Quests loading switch, quest-specific **Levels above
player** and **Minimum quest XP rate** sliders, and the **Quest item sources**
multi-select dropdown. **Also apply to current quest log** controls whether
those filters hide active quest-log rows in the Task List; route planning still
loads and includes every active quest objective and turn-in regardless of that
setting, source filters, or planning level. The Task List's source filters still
control which rows are shown. By default, the XP filter applies to available
quests and the level window also covers their future stages. Quest objectives
and turn-ins load together. An available quest's pickup,
future objectives, and hand-in follow the Available Quests source switch as
one chain; current quest-log filters do not hide those future stages. When the
Task List is active, changing loading or planning settings reloads it using
its selected ordering; choose **Path** only when you want to build a route.
During a load, task-option changes cancel and restart data capture; sort-only
changes reuse in-progress inputs and apply the latest ordering. Choosing
**Path** during travel estimation cancels that estimate and builds from the
captured inputs. Future prerequisite tasks are included in the initial Task
List snapshot; **Options > Filter > Task: Future** only controls whether they
are shown; automatic navigation continues to target the next actionable task,
not a visible future row. Mutually exclusive available quests appear as
separate chains in the non-Path Task List; Path planning still selects one.
Accepting either choice removes the competing chain and makes the accepted
quest's stages current. The Quests tab
does not display a task table or search field. The Skills tab shows its loaded
task sources. The Task List's **Options > Filter** menu combines available
quest starter/type filters (NPC, mob drops, PvP, bookgiver, dungeon, or other)
prefixed **Available:** with completed/future row filters prefixed **Task:**.
These filters are display-only: changing them neither reloads nor reorders
tasks. Blacklist exclusions still apply when future rows are shown.
**Task: This zone only** keeps tasks with a location in the player's
current zone and future tasks from other zones. It uses the client's current
map/zone and does not change planning inputs. **Options > Sort** contains the
task ordering choices. The gear button
is the single Settings entry point in the Task List header. The **Re-sort after
running** checkbox is in the main **Options** menu; it toggles movement-based
re-sorting without reopening Settings.

Use **Options > Import baked order...** to paste a `TDT-ORDER-V1`
profile. Its sort matches profile task IDs to the currently loaded live rows;
unlisted rows are hidden while that sort is selected. Quest progress, task
details, and locations still come from the live character data.

Choose **Path** in **Options > Sort** to run the full planner.
The planner uses a prepared input snapshot, including conditional future
tasks, and passes that same snapshot into route search rather than recollecting
task sources. Relevant input, setting, or player-position changes invalidate
the snapshot and require tasks to be reloaded before a new path can start. The
first complete route is shown in the Task List. On the Route tab, **Improve
path** controls whether the planner continues optimizing after finding that
route; when it is off, the first route is retained. The Route tab also exposes
pause/resume controls while a Path build is active. The live planner uses
depth-first search, nearest-first candidates, no greedy seed, no hand-in delay
penalty, and exact improvement checks. It searches each task stop individually;
source-point clustering remains a pre-search step. Individual heuristic
controls remain available only to offline benchmark experiments.
The Route tab's **Zone scope** defaults to **All zones**. Selecting a zone
limits route search to unfinished pickups, objectives, hand-ins, prerequisite
steps, and discovered future tasks located in that zone; tasks with candidate
locations in multiple zones keep only candidates in the selected zone. The
scope affects route search and the recipe workflow supplements shown after the
optimized Path, not the shared planner snapshot, Task List, or Zone Guide.
Task-source-affecting Settings changes mark the loaded snapshot dirty and
require tasks to be reloaded. Route-only settings such as zone scope do not
reload or narrow those shared inputs; rebuild the plan to apply them.
Catalog and task-list load failures keep the UI status concise; their detailed
error messages are written to the ToDoTracker Log. Use `/todotracker log` to
open it and copy the diagnostic text.
If a quest already in the loaded inputs is accepted during goal search, the
search restarts from the reconciled character state without reloading the task
sources. The current route stays visible until a new result is found. If the
change cannot be reconciled safely, tasks must be reloaded instead.

Quests are planned whole, from pickup through objectives to hand-in, before
character state is applied. Every item objective gets its collection task even
when the item is already in the bags; during the search, held items are
allocated to quests (active quests first, then the planned order), and a task
whose allocated items are already held costs nothing. If an item is later sold
or used elsewhere, the collection task is already part of the plan. Child
quests that a parent requires (including repeatable ones) are planned for any
discovered quest, regardless of the level window or repeatable filters;
children Questie marks hidden are not requirements. A discovered quest whose
tasks need a task that cannot be planned is reported by route preflight; the
planner will not start a search with a required task or relevant quest known to
be unplannable. Missing task mappings and prerequisite keys are listed in the
preflight message, and the previous route remains visible. Objective locations
for both active and discovered future quests are fixed from that quest's start,
not recalculated from the player's last route step.

In **Complete all tasks**, choose **Options > Abandon Quests** in the Task List
to open a separate window suggesting accepted quests with confirmed zero
objective progress whose known NPC or object pickup is within
the configured Quest abandon suggestion radius of an objective or hand-in for
another quest in the quest log. Quest levels are not compared. The window shows
the level of both the suggested quest and the nearby quest work
as context for planning your quest order; a higher-level nearby quest alone
does not imply that the lower-level quest should be abandoned.
Known running timed quests, unknown progress, disabled pickups, incomplete
cached stages, and quests not currently eligible for reacceptance are excluded.
Suggestions are withheld when their nearby supporting quest is itself another
eligible abandon suggestion, so one suggestion cannot depend on abandoning
another.
This proximity heuristic does not guarantee a time saving or that the chosen
route visits the nearby pickup.

Each suggestion has an **Abandon** button with a confirmation dialog; quest
progress and quest items may be lost. The addon never abandons quests without
confirmation. Suggestions are advice only: the route never assumes a quest is
abandoned, so it plans with every held quest. When an abandon is confirmed, the loaded planning snapshot drops that quest's
tasks, reusing cached quest stages and updating dependent availability without
reloading tasks when possible (otherwise Settings explains why a reload is
needed), and the route is marked for rebuilding.

The planner's find box searches the displayed planned task titles and details
without filtering the route. Typing jumps to the first match; Find Next or
Enter advances and wraps. In Zone plan mode, use the MAP switch beside a zone
heading to add or remove that zone's numbered static plan on the MapWise world
map. Switches are independent; use MapWise's normal zoom and pan controls to
explore enabled zones. Numbers follow the optimizer's action order, with
arrows connecting consecutive visible steps. The arrows indicate order, not
actual walking paths. Hover a marker for its planned action, or hover a
matching Task List row to highlight its marker. Markers sharing a location are
offset for access and do not indicate exact coordinates. A map view shows only
locations that can be projected into its current bounds. This feature requires
MapWise.

The search has no fixed action-depth cap. While looking for a goal-complete
route, it shows the first simulated partial route immediately, then coalesces
deeper candidates and publishes them at most once every five seconds. The
planner checks for partial candidates at the first search depth and then every
five depths. Each decision may group several nearby tasks. Partial routes do
not reach the goal and are not proven optimal. Search continues until it
finishes or reaches the **Route search time limit** in Settings (default 10
minutes; 0 means no limit; a change applies to a running search). If the limit
is reached before any result is found, the previous route remains visible, if
there is one. After the search stops, complete the steps of a partial route and
rebuild to plan the remaining work.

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
complete route. Manual **Pause/Resume** suspends and resumes the search;
**Stop search** keeps the best verified route found so far. Goal-route search
has no wall-clock time limit.

The search always enforces the same prerequisites, inventory, quest-log capacity,
level/XP simulation, travel model, source-point clustering and mandatory
pickup/hand-in pairs.
While a build is paused, **Reload tasks** (in game) or **Load tasks** (web)
stops the paused build and reloads task data; build a new route afterwards.
The **Quest data window** accepts -60 to 60: 0 limits quests to the player's
level and negative values filter out quests above `player level + value`.
Pausing preserves the current search; stopping it returns the best verified
route, without claiming that the search proved it optimal.

The planner searches nearby task stops individually; it does not combine
spatially close pickups, objectives or hand-ins into one search action.
Objective source points are still clustered before search, reducing redundant
location candidates without changing the number of planner actions. The
**Quest abandon suggestion radius** setting is used only by Task Explorer's
pre-build abandon recommendations.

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
follow-up quests are left out, and Settings shows which quest was kept.
Right-click the kept pickup in the route or Settings and choose **Do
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

Quests done at an object or gathering point can be guarded by
much stronger mobs than the quest's level suggests. For each object place, the
planner finds the highest-level hostile or neutral NPC spawned within the
**Danger radius** (Options, default 110 yards, 0 turns it off) on the same map.
When the object has several locations, the safest one counts. That danger
level then applies to the whole quest:

- The planning horizon uses the higher of the quest level and the danger
  level, so a level-20 object quest guarded by a level-55 elite waits until the
  character is in range.
- Each stop at the guarded place costs an extra 60 s × (2^(danger − player
  level) − 1). This is nothing at or above the danger level, and doubles for
  each level below it.

The route and Settings show the NPC responsible, for example "Danger level
55: Karos Razok (level 55 elite) 101 yd away" for object quest 79096. QuestieDB
"??" placeholder levels (such as Season of Discovery event bosses) are
ignored. Neutral event NPCs and spawns just across a zone border may still
make a place look more or less dangerous than it is in game. A radius change
applies on the next task reload.

When a quest objective has no known location, the planner can use locations
from its other objectives as an approximate search area. This is an assumption,
not a confirmed location; the route and Settings identify it as approximate.

Right-click any quest task panel in the route, Task List, or Settings and select
**Blacklist quest** to exclude all its stages, including future or completed
objectives and turn-ins for accepted quests. This does not abandon the quest.
Blacklisted quests are omitted from quest selection and Task Explorer task rows,
including accepted quest-log rows.
Its steps, plus any steps that depend on them, are removed from the current
route immediately. Only the location choices next to the gap are updated; the
route is not rebuilt. The quest is also removed from the Task List and cached
planning inputs used downstream. If a build is running, it keeps the stripped route visible and its
search restarts without the quest, so the result never depends on it. An abandon
outside the route assumptions marks the current route for rebuilding when
cached stages can be reconciled.
Right-click a recipe task in the Task List or route and select **Blacklist
recipe** to exclude that recipe's learn, acquisition, bank-retrieval, use, and
vendor-reminder steps. Blacklisting is saved and recipe workflows stay excluded
when tasks reload or inventory refreshes. Blacklisted recipes are omitted from
generated recipe-goal rows, vendor reminders, and workflow tasks. Use
**View blacklist** on the Quests tab to enter a quest ID and blacklist it even
when no matching task is currently listed, or to remove a quest or recipe entry.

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
(depth/state/queue limit, stopped by you, or task clustering preventing a
proof). A search that reaches a dead end is labeled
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
while the bank is open and saved per character as the last seen bank contents.
Item-objective progress shows saved bank stock separately; it is not counted as
carried inventory until withdrawn. Bag items needed by loaded Task List,
optional, and conditional quest tasks get
a "Do not sell" tooltip section and a chat warning if sold to a merchant,
regardless of Task List display filters (so a tooltip can name a quest not
currently shown in the list; blacklisting a prerequisite also suppresses its
downstream quest-item warnings; see `game/QuestItemKeep.lua`),
level/class/XP and known-spell
or profession APIs, position through `C_Map`, taxi data through `C_TaxiMap`,
and the bind location through `GetBindLocation`. Other ports expose Questie
and LibQuestieDB for quest data, MapWise for route data, OneForAll for
class-trainer and reagent data, and (optionally) Auctionator for the Auction
House and recorded vendor prices shown on item tasks' source option cards (each card is clickable to navigate to that source).
When alternatives are available, the Task List keeps each task's source cards
collapsed behind a per-task `+ N others` control. Non-recipe alternatives
require enabling **Other options**; recipe-acquisition alternatives retain
their existing exception to that global filter.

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
The Task List's Available: Bookgiver filter is display-only and matches quests
started by NPC 211022 or 211033. It does not create separate pickup or
objective tasks; quest stages and locations come from the normal pipeline.
In Task List **Options > Filter**, **Lowest 40 levels** counts current
quest-log quests first (unless blacklisted), then fills any remaining slots
with the lowest-level quests that pass the active Task List filters. Available,
future, and unmapped quest rows can fill those remaining slots; hidden,
blacklisted quests do not. Current quest-log quests still count toward 40 even
when another display filter hides their rows. Quest levels not known to Questie
rank last, non-quest tasks remain visible, and the filter works with the
selected Task List ordering without reloading task sources.

`RouteEventPolicy.ShouldRefresh` currently returns false for event-driven
evaluations. A changed taxi capture, an enabled open-on-login build, catalog
initialization with no route, and explicit user builds are separate build
paths. Until a rebuild occurs, the displayed route is retained but may not be
optimal or complete.

See [offline/README.md](offline/README.md) for simulator commands and
[tests/README.md](tests/README.md) for regression coverage.
