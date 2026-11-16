local _, ToDo = ...
ToDo = ToDo or {}

local Diagnostics = {}
ToDo.RouteEventDiagnostics = Diagnostics

local eventActions = {
  BAG_UPDATE_DELAYED = "Bag contents changed",
  ITEM_PUSH = "Item pushed into a bag",
  HEARTHSTONE_BOUND = "Hearthstone bind changed",
  PLAYER_ENTERING_WORLD = "Player entered the world",
  PLAYER_LEVEL_UP = "Player leveled up",
  QUEST_ACCEPTED = "Quest accepted",
  QUEST_REMOVED = "Quest removed",
  QUEST_TURNED_IN = "Quest turned in",
  QUEST_WATCH_UPDATE = "Quest watch state updated",
  QUEST_LOG_UPDATE = "Quest log updated",
  NEW_RECIPE_LEARNED = "Recipe learned",
  SKILL_LINES_CHANGED = "Skill lines changed",
  SPELLS_CHANGED = "Spells changed",
  TAXIMAP_OPENED = "Taxi map opened",
  TAXI_NODE_STATUS_CHANGED = "Taxi node status changed",
  TRAINER_SHOW = "Trainer opened",
  TRAINER_UPDATE = "Trainer updated",
  ZONE_CHANGED_NEW_AREA = "Player changed zones",
}

local function sortedKeys(values)
  local keys = {}
  for key in pairs(type(values) == "table" and values or {}) do
    keys[#keys + 1] = key
  end
  table.sort(keys, function(first, second)
    if type(first) == "number" and type(second) == "number" then
      return first < second
    end
    return tostring(first) < tostring(second)
  end)
  return keys
end

function Diagnostics.SourceNames(sources)
  local names = {}
  for name, enabled in pairs(type(sources) == "table" and sources or {}) do
    if enabled == true then names[#names + 1] = tostring(name) end
  end
  table.sort(names)
  return names
end

function Diagnostics.FormatBuildStart(trigger, isAutomatic, forceRebuild, sources)
  local sourceNames = Diagnostics.SourceNames(sources)
  local sourceText = #sourceNames > 0 and table.concat(sourceNames, ",") or "none"
  return string.format(
    "Started (reason=%s; mode=%s; forceRebuild=%s; sourceRefreshes=%s)",
    tostring(trigger or "Unknown"),
    isAutomatic == true and "automatic" or "manual",
    tostring(forceRebuild == true),
    sourceText)
end

function Diagnostics.InventoryDelta(previous, current)
  if type(previous) ~= "table" or type(current) ~= "table" then
    return nil, "An inventory baseline is unavailable."
  end
  local oldCounts, newCounts, itemIDs = {}, {}, {}
  for itemID, count in pairs(previous) do
    local id = tonumber(itemID)
    if id then oldCounts[id] = tonumber(count) or 0 end
  end
  for itemID, count in pairs(current) do
    local id = tonumber(itemID)
    if id then newCounts[id] = tonumber(count) or 0 end
  end
  local seen = {}
  for itemID in pairs(oldCounts) do
    itemIDs[#itemIDs + 1] = itemID
    seen[itemID] = true
  end
  for itemID in pairs(newCounts) do
    if not seen[itemID] then itemIDs[#itemIDs + 1] = itemID end
  end
  table.sort(itemIDs)

  local changes = {}
  for _, itemID in ipairs(itemIDs) do
    local oldCount, newCount = oldCounts[itemID] or 0, newCounts[itemID] or 0
    local delta = newCount - oldCount
    if delta ~= 0 then changes[#changes + 1] = { itemID = itemID, delta = delta } end
  end
  return changes
end

local function idList(ids)
  local values = {}
  for _, questID in ipairs(sortedKeys(ids)) do
    values[#values + 1] = tostring(questID)
    if #values == 3 then break end
  end
  return table.concat(values, ",")
end

function Diagnostics.DescribeAction(eventName, stateChanged, questDiff, inventoryChanges,
    inventoryError, spellID)
  if eventName == "ITEM_PUSH" then
    return stateChanged == true and "A needed library book was added"
      or "The pushed item is not a needed library book"
  end
  if eventName == "BAG_UPDATE_DELAYED" then
    return "Bag contents changed; route refresh uses quest and book events"
  end
  if eventName == "UNIT_SPELLCAST_SUCCEEDED" and tonumber(spellID) == 8690 then
    return "Player used Hearthstone"
  end
  if eventName == "HEARTHSTONE_BOUND" then
    return stateChanged == true and "Hearthstone destination changed"
      or "Hearthstone destination unchanged"
  end
  if eventName == "QUEST_LOG_UPDATE" or eventName == "QUEST_WATCH_UPDATE" then
    if stateChanged == false then return "No quest-log state change" end
    questDiff = type(questDiff) == "table" and questDiff or {}
    local added = idList(questDiff.addedQuestIDs)
    if added ~= "" then return "Quest added: #" .. added end
    local removed = idList(questDiff.removedQuestIDs)
    if removed ~= "" then return "Quest removed: #" .. removed end
    local objective = type(questDiff.objectives) == "table" and questDiff.objectives[1]
    if type(objective) == "table" then
      return string.format("Objective changed: quest #%s objective #%s",
        tostring(objective.questID), tostring(objective.objectiveID))
    end
    local changedQuestID = idList(questDiff.changedQuestIDs)
    if changedQuestID ~= "" then return "Quest completion changed: #" .. changedQuestID end
    if stateChanged == nil then return "Quest state could not be compared" end
    return "Quest-log state changed"
  end
  if eventName == "TRAINER_SHOW" or eventName == "TRAINER_UPDATE" then
    if stateChanged == false then return "Trainer offerings unchanged" end
    if stateChanged == true then return "Trainer offerings changed" end
  end

  if eventName == "QUEST_ACCEPTED" or eventName == "QUEST_REMOVED"
    or eventName == "QUEST_TURNED_IN" then
    local ids = type(questDiff) == "table" and (
      eventName == "QUEST_ACCEPTED" and questDiff.addedQuestIDs
      or questDiff.removedQuestIDs)
    local id = idList(ids)
    if id ~= "" then return eventActions[eventName] .. ": #" .. id end
    return stateChanged == false and "Quest event had no quest-log state change"
      or "Quest event state is unconfirmed"
  end
  local action = eventActions[eventName]
  if action then return action end
  if eventName == "UNIT_SPELLCAST_SUCCEEDED" then
    return "Player spell cast completed: #" .. tostring(spellID or "unknown")
  end
  if eventName == "PLAYER_REGEN_ENABLED" then
    return "Combat ended; resuming any queued route build or refinement"
  end
  return tostring(eventName or "Unknown event")
end

function Diagnostics.ShouldTraceEvent(eventName, hearthstoneUsed, neededBook)
  if eventName == "UNIT_SPELLCAST_SUCCEEDED" then return hearthstoneUsed == true end
  if eventName == "ITEM_PUSH" then return neededBook == true end
  return true
end

local function formatMilliseconds(value)
  return string.format("%.1f", math.max(0, tonumber(value) or 0))
end

function Diagnostics.Format(record)
  assert(type(record) == "table", "route event record is required")
  local sourceTimings = {}
  for _, source in ipairs(sortedKeys(record.sourceTimings)) do
    local timing = record.sourceTimings[source]
    sourceTimings[#sourceTimings + 1] = string.format("%s=%sms(%s)",
      tostring(source), formatMilliseconds(timing.ms),
      timing.refreshed and "refresh" or "cache")
  end
  local sourceText = #sourceTimings > 0 and table.concat(sourceTimings, ",") or "none"
  local requested = type(record.sources) == "table" and #record.sources > 0
    and table.concat(record.sources, ",") or "none"
  local timings = type(record.timings) == "table" and record.timings or {}
  return string.format(
    "Event=%s | Action=%s | Refresh=%s | Route=%s | Time(ms): event=%.1f wait=%.1f sources={%s} sourceTotal=%.1f compare=%.1f order=%.1f other=%.1f build=%.1f total=%.1f",
    tostring(record.event or "Unknown"),
    tostring(record.action or "Unknown"),
    requested,
    tostring(record.route or "unknown"),
    math.max(0, tonumber(timings.event) or 0),
    math.max(0, tonumber(timings.wait) or 0),
    sourceText,
    math.max(0, tonumber(timings.sourceTotal) or 0),
    math.max(0, tonumber(timings.compare) or 0),
    math.max(0, tonumber(timings.order) or 0),
    math.max(0, tonumber(timings.other) or 0),
    math.max(0, tonumber(timings.build) or 0),
    math.max(0, tonumber(timings.total) or 0)
  )
end

return Diagnostics
