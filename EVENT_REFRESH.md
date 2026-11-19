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
reconciles supported, already-planned actions in place. If it finds an
unexpected quest or task, it logs a warning, marks the plan stale with a
reason, and exposes a rebuild action in Task Explorer. It preserves the
current route until the user rebuilds; it does not insert the task or
automatically replan. Route-input changes and contradicted planned actions can
also mark the plan stale. A successful route evaluation clears the stale
notice.

There are separate build paths: a changed taxi capture can request a rebuild
when automatic rebuilding is allowed, open-on-login can request the initial
build, catalog initialization can request a build when no route exists, route
input changes can request one according to the auto-rebuild setting, and the
user can explicitly build a route. The action entries below describe which
task sources or route inputs are relevant if such an evaluation occurs.

## What “recollect” and “reorder” mean

- **Evaluate** means debounce event signals, rerun affected task sources, and
  compare their candidate stops and route-planning inputs with the current
  route. This work does not imply a route rebuild. The current generic event
  policy does not request these evaluations; the runtime exceptions are listed
  above.
- **Recollect** means rerun an affected task source during that evaluation.
- **Reorder** means run the route optimizer. A changed task count, task kind,
  selected route point, player origin, hearthstone destination, route objective,
  XP projection state, or walking-refinement settings requires it. A
  progress-only change does not. Matching task and planning-state snapshots
  keep the current order.
- A confirmed in-place route action can update the active route without a
  source recollection. Manual builds and confirmed taxi-capture changes may
  explicitly force ordering; ordinary events do not.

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
  its future stages are omitted too. A pickup deferred by quest-log capacity
  defers its projected stages with it.
- On confirmed acceptance, projected stages are matched to the live objective
  tasks by stable route keys and activated in their existing positions. The
  optimizer is skipped when the projected and live task sets reconcile
  exactly; a mismatch falls back to the conservative route reorder.
- **Recollect:** Yes, unless the active route action is confirmed and reconciled
  incrementally.
- **Reorder:** Yes if route stops are added, removed, or changed; otherwise no.

### A quest is abandoned or removed

- **Detect:** `QUEST_REMOVED` plus a removed quest ID in the quest-log snapshot.
  A mismatched event is ignored.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** stops belonging to the removed quest, quests whose
  prerequisites changed, and book tasks.
- **Recollect:** Yes, unless reconciled as a confirmed active-route action.
- **Reorder:** Yes if the resulting route stops differ; otherwise no.

### A quest is turned in

- **Detect:** `QUEST_TURNED_IN` supplies the exact quest ID. Remove that quest
  from the local active-quest snapshot immediately; no full quest-log read is
  needed to confirm this action. Later quest-log events reconcile other changes.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** the completed quest's turn-in, newly unlocked
  quests, PvP tasks, and book pickup/turn-in tasks.
- **Recollect:** Only when the turn-in cannot be reconciled against the active
  route; newly unlocked available quests are checked for a confirmed active turn-in.
- **Reorder:** Only when task membership or route inputs change. Removing a
  confirmed task is applied to the current route without rebuilding it.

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

- **Detect:** `BAG_UPDATE_DELAYED` does not trigger a route refresh. Quest
  progress is handled through `QUEST_LOG_UPDATE`; possible library books are
  checked through `ITEM_PUSH`.
- **Recollect:** No. Bag updates alone do not change tracked route sources.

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

`/todotracker log` records one compact summary for each handled event. It
reports the event, inferred action, sources selected for evaluation, whether the
ordered route changed, and millisecond timings for event handling, debounce
wait, per-source refresh/cache lookup, route comparison, ordering, other
evaluation work, and end-to-end duration. When several events coalesce into
one evaluation, each event gets a summary sharing its timings and route result.
Only after the source and route-input comparison detects a difference does the
logger report that route ordering started. Events with no relevant state delta
report zero route-ordering work. `/todotracker events` remains the separate raw
payload logger.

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
  taxi-dialog capture. The capture compares saved node data; an unchanged
  capture is ignored.
- **Source state:** `flightPaths`; `availableQuests` is also refreshed during
  the route evaluation.
- **Tasks that may differ:** flight-path tasks and available-quest anchors.
- **Recollect:** Yes when captured data changed. A confirmed active flight
  action may instead be reconciled incrementally.
- **Reorder:** Yes for a changed capture unless the active action is
  incrementally reconciled.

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

- **Detect:** `ZONE_CHANGED_NEW_AREA`; the new zone/origin is compared as a
  route-planning input.
- **Source state:** `skillUpgrades`, `availableQuests`.
- **Tasks that may differ:** zone-sensitive skill tasks and available-quest
  candidates.
- **Evaluate:** Yes for those sources.
- **Reorder:** Only when task state or the route origin changed.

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
