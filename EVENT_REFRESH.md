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
acceptance and turn-in events also update matching Target Goals tasks from the
event and targeted quest data; they do not recollect unrelated sources or
re-optimize the route. The tracker keeps the current route and marks it stale
until tasks are explicitly reloaded and the route is rebuilt. Unexpected
quests or tasks are surfaced with a warning and stale-plan reason. Route-input
changes and contradicted planned actions can also mark the plan stale.
Confirmed quest-state changes cancel an active route optimization before
reconciliation. A cancelled build keeps the route that was shown before it.
If the build was still showing its nearest-first draft, the previous goal
route is shown instead. Tasks the events removed from the draft are dropped
from it, objective progress is copied across, and it is marked outdated. One
debounced rebuild with the new state is then scheduled; it obeys the Auto
setting. Turn-in handling advances the local projected state but does
not scan all quests for newly available follow-ups; those appear after an
explicit task reload.

Route builds can be requested by startup/readiness paths, changed route inputs,
or the user. A taxi capture no longer requests source refresh or route
optimization: changed flight-master data is saved and reported as requiring an
explicit task reload. The action entries below describe which task sources or
route inputs are relevant if an evaluation occurs.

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
  against the 40-quest log, so pickups wait until hand-ins free a slot. When
  the log is full (or the no-goal route would overflow it), the task list
  shows Recommended Abandons above the unmapped tasks, each with its reason:
  first held quests without objective progress that the route only works on
  later (latest first), then quests the route never works on, easiest to take
  again first. Recommendations drop out once the quest leaves the log.
- On confirmed acceptance, projected stages are matched to the live objective
  tasks by stable route keys and activated in their existing positions. The
  optimizer is skipped when the projected and live task sets reconcile
  exactly; a mismatch falls back to the conservative route reorder. If the live
  quest is already complete on acceptance (objective items collected in
  advance), its objective stages are dropped and the hand-in is activated in
  place. Clicking a future hand-in also activates it when the quest log reports
  the quest complete.
- **Recollect:** No broad source recollection. The event updates quest tasks
  from projected stages or a targeted collection of this quest only.
- **Reorder:** No. Matching Target Goals tasks and the tracker are updated
  immediately, then the route is marked stale until the user reloads tasks and
  rebuilds it.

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
- **Recollect:** No automatic source scan. Reload tasks to refresh dependent
  quest and book tasks.
- **Reorder:** No. The removed quest's steps, and any steps that depend on
  them, are removed from the route and Target Goals in place. Only the
  location choices next to the gap are updated.

### A quest is turned in

- **Detect:** `QUEST_TURNED_IN` supplies the exact quest ID. Remove that quest
  from the local active-quest snapshot immediately; no full quest-log read is
  needed to confirm this action. Later quest-log events reconcile other changes.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** the completed quest's turn-in, newly unlocked
  quests, PvP tasks, and book pickup/turn-in tasks.
- **Recollect:** No broad source recollection. The completed quest's tasks are
  removed from Target Goals and the tracker from the confirmed event. The
  projected action state advances without reevaluating global availability.
- **Reorder:** No. The current route is not re-optimized; it is marked stale
  until the user reloads tasks and rebuilds it.
- If a route search is active, it stops because the character state changed.
  The previous route is kept unless reconciliation actually changed its steps;
  a quest event by itself does not clear the route.
- **Hand-in-only quests:** a repeatable quest started and finished by the same
  NPC/object, whose objectives are all items collectable beforehand (or none),
  has no pickup step (for example Distracting Jarven, 308). The giver takes
  the items in one dialog, so it never holds a quest-log slot and the hand-in
  step is confirmed by `QUEST_TURNED_IN` alone. Observed on WoW Forever: 308
  offers no accept step. Unverified: whether `QUEST_ACCEPTED` fires during that
  dialog.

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
  recollecting sources. A change that cannot be matched to an existing task, an
  objective definition change, or objective completion uses the conservative
  refresh path.
- Unplanned-objective warnings compare against the current route, unmapped
  tasks, and the active planner-input snapshot. An objective present in the
  search's task set is not reported as unplanned just because it is absent from
  the current best route.
- **Reorder:** No for matched incomplete progress-only changes. Yes if
  objective or quest completion changes the route stops.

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
- **Recollect:** No. Bag updates alone do not trigger route-source recollection.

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
- **Recollect:** Only when a changed item ID is referenced by an installed
  route task (item-objective source or book); that marks the route stale and
  schedules a normal refresh. During a goal search, the search is marked as
  having stale inputs instead. Other bank changes only re-render the item
  source cards (Bank · N stored · last seen …).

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

## Route event trace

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
zero route-ordering work. `/todotracker events` remains the separate raw payload
logger.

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

- **Detect:** `SPELLS_CHANGED`, `SKILL_LINES_CHANGED`, or
  `NEW_RECIPE_LEARNED`. These are source-check signals; the refreshed task
  state is compared with the current route.
- **Source state:** `skillUpgrades`, `availableQuests`.
- **Tasks that may differ:** remaining class/profession training tasks and
  quests gated by a spell or profession requirement.
- **Evaluate:** Yes for the enabled sources.
- **Reorder:** Only if stops or route-planning inputs change.

The client does not expose the legacy `TRADE_SKILL_UPDATE` event. `CHAT_MSG_SKILL`
and `SKILL_LINES_CHANGED` are retained in the Events log to verify which skill-up
signals this client emits.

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
- **Reorder:** No. The current route is marked stale when captured data or a
  confirmed flight-path action changes its relevance.

### The player enters the world

- **Detect:** `PLAYER_ENTERING_WORLD`; enabled sources are checked and the
  current player origin is compared as a route-planning input.
- **Source state:** All enabled task sources are explicitly invalidated.
- **Tasks that may differ:** any selected source whose live state may have
  changed while the player was out of the world.
- **Evaluate:** Yes for enabled sources.
- **Reorder:** Only if tasks or route-planning inputs differ from the current
  route. Re-entering the world at the same state does not force ordering.

### The player changes zones

- **Detect:** `ZONE_CHANGED_NEW_AREA`; invalidate an active goal search because
  its starting position may have changed, then return without route hashing.
- **Source state:** None. Quest availability depends on quest/player state, not
  the current zone; the new origin is read when a route is next built.
- **Evaluate / recollect / reorder:** No. A zone transition alone does not
  change task data or rebuild the installed route.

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
- **Reorder:** A changed destination is compared with the other planning inputs
  and triggers ordering only when the effective route state changes.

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
schedule a route evaluation.

## Source references

Event-to-source rules are in [RouteEventPolicy.lua](./RouteEventPolicy.lua).
Event handling, delayed trainer/taxi checks, and route scheduling are in
[FlowUpPlanner.lua](./FlowUpPlanner.lua). The task/input-state comparison and
conditional optimizer call are also in [FlowUpPlanner.lua](./FlowUpPlanner.lua).
