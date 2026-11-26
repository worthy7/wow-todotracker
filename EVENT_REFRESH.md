# Concrete state changes and route work

This is an action ledger for the state dependencies of route tasks: each entry
describes how ToDoTracker detects a change, which task-source state it can
affect, and what work would be needed to reflect it in a route. An event is
only a signal to evaluate relevant state; it is never, by itself, proof that
the route must be rebuilt.

## Current runtime behavior

The dependency ledger below is not a promise that every event currently starts
source evaluation. `RouteEventPolicy.ShouldRefresh` currently returns false
for every event, so the generic event path does not recollect sources or rerun
the planner. `HandleAddonEvent` still reads event-relevant WoW APIs and
reconciles supported, already-planned actions in place. Confirmed quest
acceptance, removal and turn-in events also update matching Target Goals tasks from the
event and current character state; they do not recollect unrelated task
sources or re-optimize the route. A successfully reconciled route and Target
Goals snapshot remain usable. A quest-log capacity or dependency conflict
marks the route as potentially blocked independently of whether the inputs need
reloading. Unexpected work is reported; incomplete reconciliation marks the
inputs stale rather than silently treating them as current.
Confirmed objective progress, acceptance, supported removals and turn-ins
update the visible route and prepared snapshot without stopping an active
goal search when the changes reconcile with loaded tasks. Unplanned or
unreconcilable changes use the conservative refresh path.
Quest availability is reevaluated against cached master definitions;
reconciliation does not rescan the static catalog or reorder the installed
route. Captured objective counts and completion flags are normalized for
simulation before the reconciled state is searched.
XP and bag events compare the captured values with the prepared inputs;
unchanged signals leave the search running. A same-level XP increase updates
the prepared snapshot without restarting the search, including during search
setup or Target Goals loading. A level change during loading cancels the load;
a relevant non-book bag increase keeps a ready search running; a decrease
restarts it from reconciled inputs.
Unrelated bag changes and bank changes without a loaded book dependency update
character state without stopping search. Quest item simulation uses bag counts,
not bank counts.
Items are checked against loaded, optional, conditional and recovery tasks, not
just the visible route. Changes to items used by loaded book tasks require a
reload; failed captures are reported.

The nearest Task List is an actionable frontier, not a preview of the planned
route. It omits future quest stages, delayed turn-ins and tasks with an
unsatisfied local prerequisite, except that objectives explicitly marked as
pre-collectable remain actionable before their quest pickup. Confirmed
quest-log changes reload that list, so accepting a quest replaces its pickup
with the now-active objective tasks.
While the player is moving, the nearest list keeps its existing order but
refreshes each displayed travel estimate from the latest player origin on a
throttled timer using the cached travel model. When movement stops, one
network-aware nearest reorder runs using the final origin; path and
time-to-complete views retain their planned-task behavior.
The Nearest settings can opt into showing completed tasks and/or future tasks.
Completed rows are marked complete and are not navigable; future rows remain
faded and disabled until their prerequisites are satisfied. Both options are
hidden by default to preserve the actionable-frontier behavior.

Spell, world-entry, bind and taxi events are signals, not evidence of a change.
During search, relevant known spells and persistent movement options are
compared with their initial inputs. World entry also compares level, XP, bags
and quest-log state. An unchanged event leaves search running. A confirmed
change that cannot be reconciled, or an input that cannot be verified, requires
a reload rather than publishing a route based on uncertain data.

After supported progress during search, the displayed route is replayed at the
next search checkpoint and each new candidate is replayed before publication,
including quest dependencies, availability, goal completion and travel
estimates. Already completed quest actions are removed; remaining known
actions use their updated task definitions. If validation fails, the candidate
is not published. If the old search finishes without a usable complete result,
a fresh search starts from the reconciled inputs without recollecting task
sources, unless the search time budget has expired.
Results are marked
approximate: the search itself still uses its initial snapshot, so it cannot
prove optimality for the current character. A displayed route awaiting
revalidation is labelled accordingly. Level changes, inventory decreases and
other unsupported inputs retain their conservative restart or refresh behavior.

Goal search publishes its first simulated action as a partial route, then
offers deeper prefixes every five actions until it finds a goal-complete route.
Publication is throttled after the first result; a partial route does not
establish that the goal is reachable or that its order is optimal.

When a turn-in event arrives before the quest disappears from the log,
intermediate objective updates for that planned quest are reconciled and
validated without stopping the search. Removal from the quest log confirms the
turn-in and updates the search's live snapshot. Unrelated or unplanned changes
still follow the conservative path.

Route builds can be requested by startup/readiness paths, changed route inputs,
or the user. A taxi capture no longer requests source refresh or route
optimization: changed flight-master data is saved and reported as requiring an
explicit task reload. The action entries below describe which task sources or
route inputs are relevant if an evaluation occurs.

The target button independently checks player position once per second while a
route is present. Movement can update its nearby target names without
recollecting tasks or rebuilding/reordering the route. Protected button and
saved-macro updates wait until combat ends; the combat-end render reapplies the
current route and position.

Adding a quest blacklist entry queues the active-quest, PvP, and available-quest
sources for refresh. It also removes the quest's tasks, and any tasks that
depend on them, from the current route and the Target Goals snapshot. Only the
location choices next to each gap are updated, followed by fresh travel
estimates. No build or reorder runs. During a build the same removal is
applied to the displayed route, and a running goal search restarts without the
blacklisted tasks (a blacklist revision counter cancels the current search
run). Only while Target Goals inputs are being reloaded does the change mark
the planner inputs stale instead. Removing a blacklist entry
marks the inputs stale, because the quest must be planned again. Blacklisting
does not change the quest log, and later quest events do not add blacklisted
tasks.

## What “recollect” and “reorder” mean

- **Evaluate** means debounce event signals, rerun affected task sources, and
  compare their candidate stops and route-planning inputs with the current
  route. This work does not imply a route rebuild. The current generic event
  policy does not request these evaluations; the runtime exceptions are listed
  above.
- **Recollect** means rerun an affected task source during that evaluation.
- **Reorder** means run the route optimizer. A changed task count, task kind,
  selected route point, player origin, hearthstone destination, route objective,
  or XP projection state requires it. A
  progress-only change does not. Matching task and planning-state snapshots
  keep the current order.
- A confirmed in-place route action can update the active route without a
  source recollection. Confirmed quest events update Target Goals, but do not
  re-optimize the installed route. Ordinary events do not force ordering.

## Task-source types

- `questObjectives`: active quest objectives and quest turn-ins.
- `pvpQuests`: PvP quest objectives and turn-ins.
- `availableQuests`: eligible unaccepted quest tasks.
- `skillUpgrades`: class or profession training tasks.
- `flightPaths`: captured flight paths confirmed undiscovered.
- `books`: missing-book pickups and held-book turn-ins.

`SourcesToRefresh` describes which enabled source caches could depend on a
confirmed change. `Decide` only selects those caches when `ShouldRefresh`
requests an evaluation; with the current policy, it does not do so for
gameplay events. Quest-log snapshots and targeted API reads still support
in-place reconciliation. `QUEST_POI_UPDATE` and `MAP_EXPLORATION_UPDATED` are
not subscribed route-work signals. Regular quest objectives and PvP quest
objectives remain separate sources.

The event policy decision contains whether source evaluation is needed and
which caches to refresh. The coordinator only schedules a requested evaluation;
a confirmed in-place route action can consume the event without scheduling
source evaluation.

## Action ledger

### A quest is accepted

- **Detect:** `QUEST_ACCEPTED` plus the quest-log snapshot identifying an added
  quest ID. A mismatched or unconfirmed event is ignored; a later quest-log
  snapshot can confirm the action.
- Added quests are only resolved into tasks once Questie reports
  `API.isReady`. Quest-log snapshots taken during login, before Questie's
  database initialization, are left to the route build, which also waits for
  Questie.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** the new quest's objectives/turn-in, PvP tasks,
  prerequisite-unlocked quests, and book pickup/turn-in tasks.
- Active quests with routeable unfinished objectives also include a planned
  future hand-in. The optimizer requires all those objective stops first; the
  Nav and target actions stay disabled until the quest is ready. If an
  unfinished objective or required child-quest hand-in cannot be routed, the
  future hand-in remains visible as an unmapped, blocked task.
- Each available-quest pickup retained in the route also carries its
  routeable future objectives and hand-in. Those stages are gated until the
  pickup is confirmed. Optional quest filtering selects the pickup as a chain:
  if it is retained, all of its planned stages are retained; if it is omitted,
  its future stages are omitted too. Goal planning counts every held quest
  against the 40-quest log, so pickups wait until hand-ins free a slot. Before
  building an all-task route, Target Goals suggests unprogressed held quests
  whose known pickup is within the configured area-sweep distance of another
  required loaded task's candidate location. Suggestions require enabled,
  complete cached stages and currently satisfied reacceptance prerequisites.
  Suggestions are advice only: search plans with every held quest, and a
  confirmed abandon updates Target Goals (see below). The heuristic does not
  guarantee a time saving. Failed timed quests
  remain visible in the route's Recommended Abandons section.
- On confirmed acceptance, projected stages are matched to the live objective
  tasks by stable route keys and activated in their existing positions. The
  optimizer is skipped when the projected and live task sets reconcile
  exactly; a mismatch is reported without automatically reordering. Objective
  progress already present on acceptance is applied to the prepared tasks. If the live
  quest is already complete on acceptance (objective items collected in
  advance), its objective stages are dropped and the hand-in is activated in
  place. Clicking a future hand-in also activates it when the quest log reports
  the quest complete.
- **Recollect:** No broad source recollection. The event updates quest tasks
  from projected stages or a targeted collection of this quest only.
- **Reorder:** No. Matching Target Goals tasks and the tracker are updated in
  place. The remaining pickups are checked against the actual quest log,
  including quests outside the route. Forty held quests are allowed, but a
  further pickup before a hand-in is reported as blocked.
- **During goal search:** Confirmed progress, acceptance, objective completion,
  or turn-in represented in loaded inputs keeps a ready search running; routes
  are replayed against current state. If replay cannot produce a usable result,
  search restarts from reconciled inputs without reloading sources. If
  reconciliation fails or other quest changes cannot be reconciled, the
  snapshot is marked stale instead. Window positions do not invalidate planner
  settings; a settings or filter mismatch is logged by field name when a
  restart is rejected. If acceptance occurs before inputs are ready, planned
  coverage is unknown rather than reported as an unplanned quest; a refresh
  may still be necessary.

### A timed quest's timer runs or expires

- **Detect:** `C_QuestLog.GetQuestTimers()` rows (`questID`, `questTimer`
  seconds) are read whenever a route is published. Expiry is detected by
  `C_QuestLog.IsFailed(questID)`, which is part of the `QUEST_LOG_UPDATE`
  snapshot signature and diff.
- **Route:** while a timer runs, that quest's steps and the steps they require
  are moved to the front of the published route (relative order otherwise
  kept) and labelled `TIMED ~M:SS left`. This is a post-process; the goal
  search does not score it. A failed quest is excluded from quest selection,
  so its steps leave the route, and it is listed first in Recommended
  Abandons.
- **Observed (WoW Forever):** `C_QuestLog.GetQuestTimers` returns the rows
  above (quest 3364 showed 299 s); legacy `GetQuestTimers` and
  `GetNumQuestLogEntries` are absent; `C_QuestLog.IsFailed` exists.
- **Unverified:** that `IsFailed` returns true after the timer expires, and
  that expiry fires `QUEST_LOG_UPDATE`.

### A quest is abandoned or removed

- **Detect:** a removed quest ID in the `QUEST_LOG_UPDATE` snapshot.
  `QUEST_REMOVED` is not subscribed by the planner because the client can also
  emit it during a turn-in; `/todotracker events` does not record it either.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** stops belonging to the removed quest, quests whose
  prerequisites changed, and book tasks.
- **Recollect:** No automatic source scan. Cached pickup, objective, and
  hand-in stages are reused, and dependent availability is reevaluated.
  Missing stages, unsupported book changes or unconfirmed state require a
  Target Goals reload.
- **Reorder:** No automatic reorder of an installed route. A confirmed removal
  updates Target Goals and marks the installed route for rebuilding. A ready
  search can continue from the reconciled inputs; an unreconcilable removal
  marks Target Goals stale.

### A quest is turned in

- **Detect:** `QUEST_TURNED_IN` supplies the quest ID; the quest must also
  disappear from the quest log. If it is still present, the handler waits for
  a later log update instead of treating the event alone as confirmation.
- **Repeatable hand-ins:** the client may never flag repeatable or
  auto-complete quests (for example 308) as completed. When QuestieDB marks the
  quest repeatable and the client does not report it completed, the turn-in is
  saved per character in `observedTurnIns` and merged into the character
  snapshot's and Task Explorer's completed quests. Whether the client fires
  `QUEST_TURNED_IN` for auto-complete quests is not yet verified live.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** the completed quest's turn-in, newly unlocked
  quests, PvP tasks, and book pickup/turn-in tasks.
- **Recollect:** No broad source recollection. The completed quest's tasks are
  removed from Target Goals and the tracker from the confirmed event. The
  character and projected availability snapshots are updated when the client
  provides sufficient state. Otherwise Target Goals require a reload.
- **Reorder:** No. The current route remains in place; a future build uses
  reconciled inputs when available.
- If a route search is active, a confirmed planned turn-in updates its live
  inputs when available; candidates are replayed before publication.
- **Hand-in-only quests:** a repeatable quest started and finished by the same
  NPC/object, whose objectives are all items collectable beforehand (or none),
  has no pickup step (for example Distracting Jarven, 308). Library-book
  quests (for example The Dalaran Digest, 78127) are also hand-in-only: the
  librarian offers them only while the book is in bags. The giver takes
  the items in one dialog, so it never holds a quest-log slot and the hand-in
  Observed on WoW Forever: 308 offers no accept step. Because it may never
  appear in the quest log, an event alone cannot confirm its removal. If the
  completed-quest list changes from incomplete to complete, that state delta
  confirms the hand-in. Otherwise the task is retained and a warning requests
  a reload. Unverified: whether `QUEST_ACCEPTED` fires during that dialog or
  whether every repeatable hand-in updates the completed-quest list.

### A quest objective's progress changes

- **Detect:** compare the quest-log snapshot's objective type, text,
  `numFulfilled`, `numRequired`, and `finished` fields before and after
  `QUEST_LOG_UPDATE` or `QUEST_WATCH_UPDATE`.
- **Source state:** `questObjectives` and `pvpQuests`.
- **Tasks that may differ:** displayed progress; if an objective completes, it
  may be replaced by a turn-in or removed. An active quest's planned hand-in
  already follows its objective stops; when the quest becomes ready, that
  placeholder is upgraded to the current hand-in instead of duplicated.
- **Recollect:** Unchanged snapshots are ignored. Incomplete progress-only
  changes, including objective text changes limited to the embedded counter,
  update matching route or unmapped objective tasks in place without
  recollecting sources. Matched completions also update prepared inputs. A
  change that cannot be matched or changes an objective definition uses the
  conservative refresh path.
- Unplanned-objective warnings compare against the current route, unmapped
  tasks, and the active planner-input snapshot. An objective present in the
  search's task set is not reported as unplanned just because it is absent from
  the current best route.
- **Reorder:** No. Matched progress and completion update the existing route
  and prepared tasks in place; unreconcilable objective data requires a reload.

### A quest's completion state changes

- **Detect:** the quest-log snapshot's `complete` value changes.
- **Source state:** `questObjectives`, `pvpQuests`; `availableQuests` is also
  refreshed when completion changes can affect quest availability.
- **Tasks that may differ:** an objective can become a turn-in, and completed
  prerequisites can expose new available quests.
- **Recollect:** Yes.
- **Reorder:** Yes if the route-stop list or a stop's route data changes;
  otherwise no.

### Bag contents change

- **Detect:** `BAG_UPDATE_DELAYED` does not trigger a route refresh. Bag-backed
  progress reconciliation is coalesced into one deferred check per 150 ms
  burst, querying only route-referenced item counts when the client exposes
  that API and falling back to a bag snapshot only when needed. Intermediate
  count changes update visible item rows in place; a full render occurs only
  when an objective becomes satisfied or unsatisfied. No-op bag events skip
route hashing and UI work. Quest progress is handled through
`QUEST_LOG_UPDATE`; possible library books are checked through `ITEM_PUSH`.
- **Recollect:** No, unless an item used by a loaded book task changes.
  Relevant non-book increases are replayed against a running search; relevant
  decreases restart it. Unrelated items and unchanged signals do not.

### Bank contents change

- **Detect:** `BANKFRAME_OPENED`, then `PLAYERBANKSLOTS_CHANGED` or
  `BAG_UPDATE_DELAYED` while the bank frame is open, schedule one bank scan per
  200 ms burst. Bank containers (the `CharacterBankTab_N` containers; on WoW
  Forever tab 1 is container 6 and bank bags appear as later tabs, while -1 is
  the keyring) are
  readable only while the bank is open, so `BANKFRAME_CLOSED` stops scanning
  and keeps the saved per-character snapshot (`bankSnapshots`, last seen at the
  bank). The snapshot is character state; captures include it as `bank` only
  once the bank has been seen, otherwise bank contents are unknown.
- **Recollect:** A changed book item referenced by a loaded, optional, conditional,
  recovery or displayed task may affect the plan; during search it requires
  a reload. Other bank changes update the character snapshot and re-render item
  source cards (Bank · N stored · last seen …), without stopping search.

### Merchant open (quest item sale warning)

- **Detect:** `MERCHANT_SHOW` records bag counts; `BAG_UPDATE_DELAYED` while the
  merchant is open compares counts (100 ms debounce) and prints a chat warning
  when an item needed by the loaded Target Goals (active or not-yet-accepted
  quest items, including satisfied objectives from the master catalog, and
  library books) leaves the bags. `MERCHANT_CLOSED` drops the baseline. The
  same index adds a "Do not sell" section to bag item tooltips.
- **Recollect:** Never. These events and the index read the loaded planner
  input snapshot only; they do not evaluate, reorder, or rebuild the route.

### A library book is added

- **Detect:** `ITEM_PUSH` supplies the receiving bag ID. Inspect only that
  bag's slots and compare item IDs with OneForAll's book catalog. Ignore books
  already marked done, manual, or quest-flagged.
- **Source state:** `books`.
- **Tasks that may differ:** a book pickup or book turn-in task.
- **Recollect:** Yes when a needed book is found and book sources are enabled.
  If the bag APIs or OneForAll data are unavailable, report the failure and
  do not schedule a book refresh without evidence of a matching item.
- **Reorder:** Only if a task is added, removed, or its route data changes.

## Event and route trace

`/todotracker log` records compact summaries for route-relevant events. It
reports the event, inferred action, sources selected for evaluation, whether the
ordered route changed, and millisecond timings for event handling, debounce
wait, per-source refresh/cache lookup, route comparison, ordering, other
evaluation work, and end-to-end duration. When several events coalesce into
one evaluation, each event gets a summary sharing its timings and route result.
Bag events are coalesced separately and logged only when tracked item progress
crosses an objective threshold; intermediate count updates do not rebuild the
route UI or produce traces. No-op bag events skip route work and do not produce
traces. Only after
the source and route-input comparison detects a difference does the logger
report that route ordering started. Events with no relevant state delta report
zero route-ordering work.

`/todotracker events` opens the opt-in event timeline used for lag diagnosis.
While the Events tab is open, the main addon event callback records the raw
hook arguments, the interpreted state change (for example `Quest removed:
#1234` or `item #1234 added`), the synchronous reaction result, and elapsed
milliseconds. Timer jobs scheduled through the client timer port record their
label, wait time, and callback work time. This is one timeline rather than a
second event frame, so opening it does not add duplicate WoW event hooks.
The timeline remains active for the session after it is opened; reload the UI
before normal play when timing overhead matters.

Each addon event renders open route windows at most once: in-place edits made
while handling the event (for example several confirmed steps for one turn-in)
are batched and drawn when the handler finishes. The trace reports that draw as
`event=X (render=Y)`, where the render time is included in the event time.
In-place route edits keep the cached travel legs for unchanged point pairs; the
cache is replaced only by a rebuild. While Task Explorer is hidden, route
updates store the planner snapshot and its rows are built when it is next shown.

Automatic evaluations use a 3-second trailing debounce with no maximum window.
Each later event resets the timer, so evaluation starts after 3 seconds without
another qualifying event; superseded timers do not trigger additional evaluations.

### The character levels up

- **Detect:** `PLAYER_LEVEL_UP`; the route handler treats the event as a
  source-check signal. The candidate tasks and, in XP routing mode, the current
  XP projection state are compared before ordering.
- **Source state:** `questObjectives`, `pvpQuests`, `skillUpgrades`,
  `availableQuests`; `books` when safe-book-zone filtering is enabled.
- **Tasks that may differ:** level-gated quests, newly eligible available
  quests, skill upgrades, and safe-zone-filtered book pickups.
- **Evaluate:** Yes for the enabled sources.
- **Reorder:** Only if task data or route-planning inputs changed.

### A spell, skill line, or recipe changes

- **Detect:** During search, `SPELLS_CHANGED` compares spells used by loaded
  skills or spell-gated quests, and persistent movement options. An unchanged
  signal does not interrupt search; an affected input or a failed comparison
  requires task reload. Other skill and recipe events remain diagnostic signals
  under the current generic event policy.
- **Source state:** `skillUpgrades`, `availableQuests`.
- **Tasks that may differ:** remaining class/profession training tasks and
  quests gated by a spell or profession requirement.
- **Recollect / reorder:** Not automatically for the signal alone.

The client does not expose the legacy `TRADE_SKILL_UPDATE` event. `CHAT_MSG_SKILL`
and `SKILL_LINES_CHANGED` are retained in the Events log to verify which skill-up
signals this client emits.

### A profession window shows recipes

- **Detect:** `TRADE_SKILL_SHOW` or `TRADE_SKILL_LIST_UPDATE`, debounced to one
  recipe scan per burst. `TRADE_SKILL_CLOSE` is logged only.
- **Source state:** the master `recipeCatalog` (merged recipe definitions) and
  the character's `knownRecipes`, saved per character.
- **Tasks that may differ:** craft chains for item objectives whose item is an
  output of a newly recorded or newly learned recipe.
- **Recollect:** Quest objective and available-quest task sources only when a
  loaded task references a changed recipe output item; the route is then
  marked stale. Otherwise the capture updates saved state only.
- **Reorder:** Not directly; only after a reload finds changed tasks. Each
  capture logs a "Recipe capture" diagnostic.

### A trainer's reviewed offerings change

- **Detect:** `TRAINER_SHOW` or `TRAINER_UPDATE`, followed by a delayed
  `MarkTrainerReview` comparison. Opening a trainer without a changed review
  is ignored.
- **Source state:** `skillUpgrades`, `availableQuests`.
- **Tasks that may differ:** newly learned or remaining trainer upgrades and
  quests affected by training prerequisites.
- **Recollect:** Yes when the review changes and automatic refresh is allowed;
  otherwise task counts are invalidated for later refresh.
- **Reorder:** Yes if stops change; otherwise no.

### A taxi-map capture finds changed node data

- **Detect:** `TAXIMAP_OPENED` or `TAXI_NODE_STATUS_CHANGED` schedules a delayed
  taxi-dialog capture. The event handler does not query taxi nodes itself.
  One deferred capture reads and saves the open master's `GetAllTaxiNodes`
  snapshot; a second attempt is scheduled only if the first finds no current
  master snapshot.
- **Source state:** `flightPaths`; `availableQuests` is also refreshed during
  a later explicit task reload.
- **Tasks that may differ:** flight-path tasks and available-quest anchors.
- **Recollect:** No. Changed flight-path state is saved and the user is told
  to reload tasks; opening the flight master does not recollect any task source.
  Unchanged snapshots do not refresh Task Explorer or the route UI.
- **Reorder:** No. The current route is marked stale and an active or paused
  search is stopped when captured data or a confirmed flight-path action
  changes its relevance.

### The player enters the world

- **Detect:** During an active search, `PLAYER_ENTERING_WORLD` compares level,
  XP, bags, relevant spells and movement, and the quest log against captured
  state. Supported quest progress is reconciled; an unreadable quest log is
  reported and invalidates the search.
- **Recollect / reorder:** No for unchanged state. Relevant changes follow the
  same reconciliation or conservative reload paths as their individual events.

### The player changes zones

- **Detect:** `ZONE_CHANGED_NEW_AREA`; refresh walking navigation and, for an
  active nearest Task List, reload its current actionable frontier from the
  new origin.
- **Source state:** None. Quest availability depends on quest/player state, not
  the current zone; the new origin is read when a route is next built.
- **Evaluate / recollect / reorder:** No route rebuild. The nearest Task List
  refresh is limited to its own display and does not affect path or
  time-to-complete ordering.

### The player starts or stops moving

- **Detect:** `PLAYER_STARTED_MOVING` and `PLAYER_STOPPED_MOVING`.
- **Source state:** None; the reconciled task snapshot and cached travel model
  are reused.
- **Evaluate / recollect / reorder:** Movement does not start planner work.
  Stopping movement performs one exact network-based reorder from the latest
  player position. If movement stops during an active ordering job, one final
  reorder is queued after it completes. Other Task List modes and the installed
  route are unchanged.

### The walk-now target may change

- **Detect:** `PLAYER_CONTROL_GAINED` (for example landing from a flight),
  `ZONE_CHANGED_NEW_AREA`, and `PLAYER_ENTERING_WORLD`.
- **Source state:** None.
- **Evaluate:** The active step's walk target (boarding transport hub or the
  task location) is recomputed from the player position. When it is
  unchanged nothing happens; otherwise the step is re-navigated, retargeting
  the TomTom arrow, Blizzard waypoint, and optional MapWise route, and
  diagnostics log "retargeted … route unchanged".
- **Reorder:** No. Retargeting navigation never rebuilds or reorders the route;
  the other handlers above still apply to the zone and world events.

### The hearthstone bind location changes

- **Detect:** `HEARTHSTONE_BOUND`; the handler compares the recorded destination
  coordinates and evaluates the route only when they changed.
- **Source state:** None.
- **Tasks that may differ:** no task source; the travel input may change.
- **Recollect:** No.
- **Reorder:** No for an unchanged destination. A confirmed change, or failure
  to capture it, invalidates an active search and requires a reload.

### The player uses a hearthstone

- **Detect:** `UNIT_SPELLCAST_SUCCEEDED` where `unit == "player"` and
  `spellID == 8690`; unrelated casts are ignored. The new player origin is
  read during route building.
- **Source state:** `skillUpgrades`, `availableQuests` under the
  `"Hearthstone used"` trigger.
- **Tasks that may differ:** location-sensitive available quests; the player
  origin also changes even if task membership does not.
- **Recollect:** Yes for those sources.
- **Reorder:** Only if task state or the route-planning inputs (including the
  player origin) changed.

### Combat ends

- **Detect:** `PLAYER_REGEN_ENABLED` and a pending build/refinement recorded
  during combat.
- **Source state:** None changed by this event.
- **Tasks that may differ:** none from combat ending itself.
- **Recollect:** No new invalidation; the deferred build resumes with its
  original refresh state.
- **Reorder:** Only if the resumed build was already marked for reordering.

## No-op quest-log events

`QUEST_LOG_UPDATE` and `QUEST_WATCH_UPDATE` can fire without a quest change.
ToDoTracker compares quest IDs, completion, and objective fields. If the
snapshot is unchanged or unavailable, it does not refresh quest sources or
schedule a route evaluation. Indexed events update their individual quest;
every general log update compares the full log so a coalesced change to another
quest is not lost.

For route simulation, identified item objectives are conservatively assumed
consumed at hand-in. Consumption is not confirmed by the quest objective data;
the route status and hand-in details identify this assumption.

## Source references

Event-to-source rules are in [RouteEventPolicy.lua](./RouteEventPolicy.lua).
Event handling, delayed trainer/taxi checks, and route scheduling are in
[FlowUpPlanner.lua](./FlowUpPlanner.lua). The task/input-state comparison and
conditional optimizer call are also in [FlowUpPlanner.lua](./FlowUpPlanner.lua).
