# Concrete state changes and route work

This is an action ledger: each entry describes one state change, how ToDoTracker
detects it, which task-source state it can affect, and whether tasks need to be
recollected or reordered.

## What “recollect” and “reorder” mean

- **Recollect** means rerun an affected task source and compare its candidate
  stops with the route. An event-triggered refresh requires Auto rebuild to be
  enabled; otherwise refreshes may be left for the next manual build.
- **Reorder** means run the route optimizer. A changed task count, task kind,
  or route point requires it. A progress-only change does not. A changed player
  origin or travel input can require it even when the task list is identical.
- A non-forced build currently keeps the existing order when its route-stop
  keys match. A forced build skips that shortcut.

## Task-source types

- `questObjectives`: active quest objectives and quest turn-ins.
- `pvpQuests`: PvP quest objectives and turn-ins.
- `availableQuests`: eligible unaccepted quest tasks.
- `skillUpgrades`: class or profession training tasks.
- `flightPaths`: undiscovered or unconfirmed flight-path tasks.
- `books`: missing-book pickups and held-book turn-ins.

For each event with a dependency map, the policy queues only enabled source
caches that may depend on the detected change. Regular quest objectives and PvP
quest objectives are tracked separately, so a change does not invalidate a
disabled quest source. Entering the world explicitly refreshes every enabled
source and records those sources in the event trace.

## Action ledger

### A quest is accepted

- **Detect:** `QUEST_ACCEPTED` plus the quest-log snapshot identifying an added
  quest ID. The event alone is a trigger; the snapshot confirms the change.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** the new quest's objectives/turn-in, PvP tasks,
  prerequisite-unlocked quests, and book pickup/turn-in tasks.
- **Recollect:** Yes, unless the active route action is confirmed and reconciled
  incrementally.
- **Reorder:** Yes if route stops are added, removed, or changed; otherwise no.

### A quest is abandoned or removed

- **Detect:** `QUEST_REMOVED` plus a removed quest ID in the quest-log snapshot.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** stops belonging to the removed quest, quests whose
  prerequisites changed, and book tasks.
- **Recollect:** Yes, unless reconciled as a confirmed active-route action.
- **Reorder:** Yes if the resulting route stops differ; otherwise no.

### A quest is turned in

- **Detect:** `QUEST_TURNED_IN` plus the quest-log snapshot showing removal or a
  completion-state change.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`, `books`.
- **Tasks that may differ:** the completed quest's turn-in, newly unlocked
  quests, PvP tasks, and book pickup/turn-in tasks.
- **Recollect:** Yes, unless reconciled as a confirmed active-route action.
- **Reorder:** Yes if stops change; a confirmed turn-in can update and reorder
  the remaining route incrementally.

### A quest objective's progress changes

- **Detect:** compare the quest-log snapshot's objective type, text,
  `numFulfilled`, `numRequired`, and `finished` fields before and after
  `QUEST_LOG_UPDATE` or `QUEST_WATCH_UPDATE`.
- **Source state:** `questObjectives` and `pvpQuests`.
- **Tasks that may differ:** displayed progress; if an objective completes, it
  may be replaced by a turn-in or removed.
- **Recollect:** Yes for an accepted snapshot change; an unchanged snapshot is
  ignored. Progress-only updates to the active objective may be reconciled in
  place, but confirmed objective completion triggers source recollection.
- **Reorder:** No for progress-only changes with the same stop and point. Yes
  if completion changes the route stops.

### A quest's completion state changes

- **Detect:** the quest-log snapshot's `complete` value changes.
- **Source state:** `questObjectives`, `pvpQuests`; `availableQuests` is also
  refreshed when completion changes can affect quest availability.
- **Tasks that may differ:** an objective can become a turn-in, and completed
  prerequisites can expose new available quests.
- **Recollect:** Yes.
- **Reorder:** Yes if the route-stop list or a stop's route data changes;
  otherwise no.

### A quest POI or destination changes

- **Detect:** `QUEST_POI_UPDATE` signals a possible change. The current code
  confirms a route-relevant difference only after recollecting and comparing
  the resulting route points.
- **Source state:** `questObjectives`, `pvpQuests`, `availableQuests`.
- **Tasks that may differ:** the locations of objective/turn-in stops or
  location-filtered available-quest candidates.
- **Recollect:** Yes on the event when relevant route sources are enabled.
- **Reorder:** Yes if a route point or stop changes; no if recollection returns
  the same route-stop keys.

### Bag contents change

- **Detect:** compare aggregate item counts from the player's bags before and
  after `BAG_UPDATE_DELAYED`. If counts are unchanged, active quest sources
  are still checked because quest objective progress can update independently
  of the net inventory count. If the inventory snapshot is unavailable, the
  handler refreshes conservatively and reports why the item delta could not be
  determined.
- **Source state:** `questObjectives`, `pvpQuests`, `skillUpgrades`, `books`.
- **Tasks that may differ:** item-objective progress/turn-ins, book pickup or
  turn-in state, and any skill-source result dependent on inventory.
- **Recollect:** Yes when item counts change. With unchanged counts, only
  active quest sources are recollected; unrelated book and skill sources are
  skipped.
- **Reorder:** No for progress-only changes; yes if a task is added, removed, or
  its route data changes.

## Route event trace

`/todotracker log` records one compact summary for each handled event. It
reports the event, inferred action, sources selected for refresh, whether the
ordered route changed, and millisecond timings for event handling, debounce
wait, per-source refresh/cache lookup, route comparison, ordering, other build
work, build duration, and end-to-end duration. When several events coalesce
into one build, each event gets a summary sharing that build's timings and
route result. Events that do not trigger a build report the route result and
event-handling time with zero build work. `/todotracker events` remains the
separate raw payload logger.

Automatic refreshes use a 500 ms trailing debounce, capped at 1.5 seconds from
the first event in a burst. Later events extend the quiet period up to that
cap; superseded timers do not trigger additional builds.

### The character levels up

- **Detect:** `PLAYER_LEVEL_UP`; the route handler treats the event as a
  possible level-state change without comparing a before/after level snapshot.
- **Source state:** `questObjectives`, `pvpQuests`, `skillUpgrades`,
  `availableQuests`; `books` when safe-book-zone filtering is enabled.
- **Tasks that may differ:** level-gated quests, newly eligible available
  quests, skill upgrades, and safe-zone-filtered book pickups.
- **Recollect:** Yes for the enabled sources.
- **Reorder:** Yes if the task list or stop data changes; otherwise no.

### A spell, skill line, or recipe changes

- **Detect:** `SPELLS_CHANGED`, `SKILL_LINES_CHANGED`, or
  `NEW_RECIPE_LEARNED`. These are event signals; the current handler does not
  compare a prior spell/skill snapshot before refreshing.
- **Source state:** `skillUpgrades`, `availableQuests`.
- **Tasks that may differ:** remaining class/profession training tasks and
  quests gated by a spell or profession requirement.
- **Recollect:** Yes for the enabled sources.
- **Reorder:** Yes if stops change; otherwise no.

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

### Flight-path knowledge changes through map exploration

- **Detect:** `MAP_EXPLORATION_UPDATED` is a change signal. The current handler
  does not first compare a flight-path snapshot; the source is recollected and
  its resulting task data is compared with the route.
- **Source state:** `flightPaths`, `availableQuests`.
- **Tasks that may differ:** undiscovered/unconfirmed path tasks and
  available-quest candidates based on route anchors.
- **Recollect:** Yes when flight paths are enabled.
- **Reorder:** Yes if task stops change. A travel-network change can also
  warrant reordering, but the current non-forced same-stop shortcut may retain
  the old order.

### A taxi-map capture finds changed node data

- **Detect:** `TAXIMAP_OPENED` or `TAXI_NODE_STATUS_CHANGED` schedules a delayed
  taxi-dialog capture. The capture compares saved node data; an unchanged
  capture is ignored.
- **Source state:** `flightPaths`; `availableQuests` is also refreshed on the
  normal route-build path.
- **Tasks that may differ:** flight-path tasks and available-quest anchors.
- **Recollect:** Yes when captured data changed. A confirmed active flight
  action may instead be reconciled incrementally.
- **Reorder:** Yes for a changed capture unless the active action is
  incrementally reconciled.

### The player enters the world

- **Detect:** `PLAYER_ENTERING_WORLD`; the current player origin is read from
  WoW APIs during route building.
- **Source state:** All enabled task sources are explicitly invalidated.
- **Tasks that may differ:** any selected source whose live state may have
  changed while the player was out of the world.
- **Recollect:** Yes for enabled sources.
- **Reorder:** Yes. This event forces ordering from the current origin.

### The player changes zones

- **Detect:** `ZONE_CHANGED_NEW_AREA`; the new zone/origin is read during route
  building.
- **Source state:** `skillUpgrades`, `availableQuests`.
- **Tasks that may differ:** zone-sensitive skill tasks and available-quest
  candidates.
- **Recollect:** Yes for those sources.
- **Reorder:** Yes. This event forces ordering from the new origin.

### The hearthstone bind location changes

- **Detect:** `HEARTHSTONE_BOUND`; the handler records the player's current
  position as the new bind destination.
- **Source state:** None.
- **Tasks that may differ:** no task source; the travel input may change.
- **Recollect:** No.
- **Reorder:** The changed travel input can require it. Currently this event
  schedules a non-forced build, so identical route-stop keys can preserve the
  old ordering.

### The player uses a hearthstone

- **Detect:** `UNIT_SPELLCAST_SUCCEEDED` where `unit == "player"` and
  `spellID == 8690`; unrelated casts are ignored. The new player origin is
  read during route building.
- **Source state:** `skillUpgrades`, `availableQuests` under the
  `"Hearthstone used"` trigger.
- **Tasks that may differ:** location-sensitive available quests; the player
  origin also changes even if task membership does not.
- **Recollect:** Yes for those sources.
- **Reorder:** The changed origin can require it. Currently this refresh is
  non-forced, so identical route-stop keys can preserve the old ordering.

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
snapshot is unchanged, it does not refresh quest sources or schedule a route
build.

## Source references

Event-to-source rules are in [RouteEventPolicy.lua](./RouteEventPolicy.lua).
Event handling, delayed trainer/taxi checks, and route scheduling are in
[FlowUpPlanner.lua](./FlowUpPlanner.lua). The non-forced route-stop comparison
and optimizer call are also in [FlowUpPlanner.lua](./FlowUpPlanner.lua).
