local _, ToDo = ...
ToDo = ToDo or {}

local Policy = {}
ToDo.RouteEventPolicy = Policy

local questEvents = {
  QUEST_WATCH_UPDATE = true,
  QUEST_ACCEPTED = true,
  QUEST_REMOVED = true,
  QUEST_TURNED_IN = true,
}
local bookQuestEvents = {
  QUEST_ACCEPTED = true,
  QUEST_REMOVED = true,
  QUEST_TURNED_IN = true,
}

local skillEvents = {
  SPELLS_CHANGED = true,
  SKILL_LINES_CHANGED = true,
  NEW_RECIPE_LEARNED = true,
}

local function appendSignatureValue(parts, value)
  local text = value == nil and "" or tostring(value)
  parts[#parts + 1] = tostring(#text) .. ":" .. text
end

local function captureQuestLogSignature(api)
  local questLog = type(api) == "table" and api.C_QuestLog
  if type(questLog) ~= "table"
    or type(questLog.GetNumQuestLogEntries) ~= "function"
    or type(questLog.GetInfo) ~= "function"
    or type(questLog.GetQuestObjectives) ~= "function" then
    return nil, "C_QuestLog snapshot APIs are unavailable."
  end

  local countOK, entryCount = pcall(questLog.GetNumQuestLogEntries)
  if not countOK or type(entryCount) ~= "number" or entryCount < 0
    or entryCount ~= math.floor(entryCount) then
    return nil, "C_QuestLog returned an invalid quest-entry count."
  end

  local quests, snapshot = {}, {}
  for index = 1, entryCount do
    local infoOK, info = pcall(questLog.GetInfo, index)
    if not infoOK or type(info) ~= "table" then
      return nil, "C_QuestLog could not read entry " .. tostring(index) .. "."
    end
    if not info.isHeader then
      local questID = tonumber(info.questID)
      if not questID or questID <= 0 then
        return nil, "C_QuestLog returned an entry without a quest ID."
      end

      local objectivesOK, objectives = pcall(questLog.GetQuestObjectives, questID)
      if not objectivesOK or type(objectives) ~= "table" then
        return nil, "C_QuestLog could not read objectives for quest "
          .. tostring(questID) .. "."
      end

      local isComplete = info.isComplete
      if type(questLog.IsComplete) == "function" then
        local completeOK, complete = pcall(questLog.IsComplete, questID)
        if not completeOK then
          return nil, "C_QuestLog could not read completion for quest "
            .. tostring(questID) .. "."
        end
        if type(complete) == "boolean" then isComplete = complete end
      end

      local state = {}
      local objectiveSnapshot = {}
      appendSignatureValue(state, questID)
      appendSignatureValue(state, isComplete)
      appendSignatureValue(state, #objectives)
      for objectiveIndex, objective in ipairs(objectives) do
        if type(objective) ~= "table" then
          return nil, "C_QuestLog returned invalid objective data for quest "
            .. tostring(questID) .. "."
        end
        appendSignatureValue(state, objectiveIndex)
        appendSignatureValue(state, objective.type)
        appendSignatureValue(state, objective.text)
        appendSignatureValue(state, objective.numFulfilled)
        appendSignatureValue(state, objective.numRequired)
        appendSignatureValue(state, objective.finished)
        objectiveSnapshot[objectiveIndex] = {
          index = objectiveIndex,
          type = objective.type,
          text = objective.text,
          numFulfilled = objective.numFulfilled,
          numRequired = objective.numRequired,
          finished = objective.finished,
        }
      end
      snapshot[questID] = {
        questID = questID,
        complete = isComplete == true,
        objectives = objectiveSnapshot,
      }
      quests[#quests + 1] = {
        questID = questID,
        signature = table.concat(state),
      }
    end
  end

  table.sort(quests, function(first, second)
    return first.questID < second.questID
  end)
  local signature = {}
  appendSignatureValue(signature, #quests)
  for _, quest in ipairs(quests) do
    appendSignatureValue(signature, quest.signature)
  end
  return table.concat(signature), snapshot
end

function Policy.ReadQuestLogEntryCount(api)
  local questLog = type(api) == "table" and api.C_QuestLog
  if type(questLog) ~= "table"
    or type(questLog.GetNumQuestLogEntries) ~= "function"
    or type(questLog.GetInfo) ~= "function" then
    return nil, "C_QuestLog count APIs are unavailable."
  end

  local countOK, entryCount, questCount = pcall(questLog.GetNumQuestLogEntries)
  if not countOK or type(entryCount) ~= "number" or entryCount < 0
    or entryCount ~= math.floor(entryCount) then
    return nil, "C_QuestLog returned an invalid quest-entry count."
  end
  if questCount ~= nil then
    if type(questCount) ~= "number" or questCount < 0
      or questCount ~= math.floor(questCount) then
      return nil, "C_QuestLog returned an invalid active quest count."
    end
    return questCount
  end

  local questIDs, scannedQuestCount = {}, 0
  for index = 1, entryCount do
    local infoOK, info = pcall(questLog.GetInfo, index)
    if not infoOK or type(info) ~= "table" then
      return nil, "C_QuestLog could not read entry " .. tostring(index) .. "."
    end
    if info.isHeader ~= true and info.isHeader ~= 1 then
      local questID = tonumber(info.questID or info.questId)
      if not questID or questID <= 0 or questID ~= math.floor(questID) then
        return nil, "C_QuestLog returned an entry without a valid quest ID."
      end
      if not questIDs[questID] then
        questIDs[questID] = true
        scannedQuestCount = scannedQuestCount + 1
      end
    end
  end
  return scannedQuestCount
end

local function equalObjective(first, second)
  if type(first) ~= "table" or type(second) ~= "table" then
    return first == second
  end
  return first.type == second.type
    and first.text == second.text
    and first.numFulfilled == second.numFulfilled
    and first.numRequired == second.numRequired
    and first.finished == second.finished
end

local function diffQuestSnapshots(previous, current)
  local diff = {
    addedQuestIDs = {},
    removedQuestIDs = {},
    changedQuestIDs = {},
    quests = {},
    objectives = {},
  }
  local questIDs, seen = {}, {}
  for questID in pairs(previous or {}) do
    questIDs[#questIDs + 1] = questID
    seen[questID] = true
  end
  for questID in pairs(current or {}) do
    if not seen[questID] then questIDs[#questIDs + 1] = questID end
  end
  table.sort(questIDs)

  for _, questID in ipairs(questIDs) do
    local before, after = previous and previous[questID], current and current[questID]
    if not before then
      diff.addedQuestIDs[questID] = true
      diff.changedQuestIDs[questID] = true
      diff.quests[questID] = { previous = nil, current = after }
    elseif not after then
      diff.removedQuestIDs[questID] = true
      diff.changedQuestIDs[questID] = true
      diff.quests[questID] = { previous = before, current = nil }
    else
      if before.complete ~= after.complete then
        diff.changedQuestIDs[questID] = true
        diff.quests[questID] = { previous = before, current = after }
      end
      local objectiveIDs, seenObjectives = {}, {}
      for objectiveID in pairs(before.objectives or {}) do
        objectiveIDs[#objectiveIDs + 1] = objectiveID
        seenObjectives[objectiveID] = true
      end
      for objectiveID in pairs(after.objectives or {}) do
        if not seenObjectives[objectiveID] then
          objectiveIDs[#objectiveIDs + 1] = objectiveID
        end
      end
      table.sort(objectiveIDs)
      for _, objectiveID in ipairs(objectiveIDs) do
        local oldObjective = before.objectives and before.objectives[objectiveID]
        local newObjective = after.objectives and after.objectives[objectiveID]
        if not equalObjective(oldObjective, newObjective) then
          diff.changedQuestIDs[questID] = true
          diff.objectives[#diff.objectives + 1] = {
            questID = questID,
            objectiveID = objectiveID,
            previous = oldObjective,
            current = newObjective,
          }
        end
      end
    end
  end
  return diff
end

local QuestLogTracker = {}
QuestLogTracker.__index = QuestLogTracker

function Policy.NewQuestLogTracker()
  return setmetatable({}, QuestLogTracker)
end

function QuestLogTracker:Prime(api)
  local signature, snapshotOrReason = captureQuestLogSignature(api)
  if not signature then return false, snapshotOrReason end
  self.signature = signature
  self.snapshot = snapshotOrReason
  return true
end

function QuestLogTracker:Observe(api)
  local signature, snapshotOrReason = captureQuestLogSignature(api)
  if not signature then return nil, nil, snapshotOrReason end
  local changed = self.signature == nil or self.signature ~= signature
  local diff = diffQuestSnapshots(self.snapshot, snapshotOrReason)
  self.signature = signature
  self.snapshot = snapshotOrReason
  return changed, diff
end

function QuestLogTracker:ApplyTurnIn(questID)
  questID = tonumber(questID)
  if not questID or questID <= 0 or questID ~= math.floor(questID) then
    return nil, nil, "QUEST_TURNED_IN did not provide a valid quest ID."
  end

  local snapshot = type(self.snapshot) == "table" and self.snapshot or {}
  local previous = snapshot[questID]
  snapshot[questID] = nil
  self.snapshot = snapshot
  self.signature = nil
  return true, {
    addedQuestIDs = {},
    removedQuestIDs = { [questID] = true },
    changedQuestIDs = { [questID] = true },
    quests = { [questID] = { previous = previous, current = nil } },
    objectives = {},
  }
end

function QuestLogTracker:ObserveEvent(eventName, api, eventQuestID)
  if eventName == "QUEST_TURNED_IN" then
    return self:ApplyTurnIn(eventQuestID)
  end
  return self:Observe(api)
end

local questDiffAffectsRouteTasks
local questDiffAffectsAvailability
local questActionConfirmed

function Policy.ShouldRefresh(eventName, enabled, eventStateChanged, questDiff)
  enabled = type(enabled) == "table" and enabled or {}
  if eventName == "QUEST_LOG_UPDATE" then
    if questDiffAffectsRouteTasks(questDiff) ~= true then return false end
    return eventStateChanged == true
      and (enabled.questSources == true or enabled.availableQuests == true
        or (questDiffAffectsAvailability(questDiff) == true
          and (enabled.bookPickups == true or enabled.bookTurnIns == true)))
  end
  if eventName == "QUEST_WATCH_UPDATE" then
    return eventStateChanged == true
      and questDiffAffectsRouteTasks(questDiff) == true
      and (enabled.questSources == true or enabled.availableQuests == true
        or (questDiffAffectsAvailability(questDiff) == true
          and (enabled.bookPickups == true or enabled.bookTurnIns == true)))
  end
  if bookQuestEvents[eventName] then
    return questActionConfirmed(eventName, eventStateChanged, questDiff)
      and (enabled.questSources == true or enabled.availableQuests == true
        or enabled.bookPickups == true or enabled.bookTurnIns == true)
  end
  if questEvents[eventName] then
    return false
  end
  if eventName == "BAG_UPDATE_DELAYED" then
    return false
  end
  if eventName == "ITEM_PUSH" then
    return eventStateChanged == true
      and (enabled.bookPickups == true or enabled.bookTurnIns == true)
  end
  if eventName == "PLAYER_LEVEL_UP" then
    return enabled.questSources == true
      or enabled.availableQuests == true
      or enabled.skills == true
      or (enabled.bookPickups == true and enabled.safeBookZones == true)
  end
  if skillEvents[eventName] then return enabled.skills == true end
  if eventName == "PLAYER_ENTERING_WORLD" or eventName == "ZONE_CHANGED_NEW_AREA"
    or eventName == "HEARTHSTONE_BOUND" then
    if eventName == "HEARTHSTONE_BOUND" then
      return eventStateChanged == true and enabled.hasRouteSources == true
    end
    return enabled.hasRouteSources == true
  end
  return false
end

questDiffAffectsAvailability = function(questDiff)
  if type(questDiff) ~= "table" then return nil end
  if next(questDiff.addedQuestIDs or {}) or next(questDiff.removedQuestIDs or {}) then
    return true
  end
  for _, change in pairs(questDiff.quests or {}) do
    local previous, current = change.previous, change.current
    if type(previous) ~= "table" or type(current) ~= "table"
      or previous.complete ~= current.complete then
      return true
    end
  end
  return false
end

questActionConfirmed = function(eventName, eventStateChanged, questDiff)
  if eventStateChanged ~= true or questDiffAffectsRouteTasks(questDiff) ~= true then
    return false
  end
  if eventName == "QUEST_ACCEPTED" then
    return type(questDiff.addedQuestIDs) == "table"
      and next(questDiff.addedQuestIDs) ~= nil
  end
  if eventName == "QUEST_REMOVED" or eventName == "QUEST_TURNED_IN" then
    return type(questDiff.removedQuestIDs) == "table"
      and next(questDiff.removedQuestIDs) ~= nil
  end
  return false
end

local function objectiveIsComplete(objective)
  if type(objective) ~= "table" then return false end
  if objective.finished == true then return true end
  local current = tonumber(objective.numFulfilled)
  local required = tonumber(objective.numRequired)
  return current ~= nil and required ~= nil and current >= required
end

questDiffAffectsRouteTasks = function(questDiff)
  if type(questDiff) ~= "table"
    or type(questDiff.addedQuestIDs) ~= "table"
    or type(questDiff.removedQuestIDs) ~= "table"
    or type(questDiff.quests) ~= "table"
    or type(questDiff.objectives) ~= "table" then
    return nil
  end
  if next(questDiff.addedQuestIDs) or next(questDiff.removedQuestIDs) then
    return true
  end
  for _, change in pairs(questDiff.quests) do
    local previous, current = change.previous, change.current
    if type(previous) ~= "table" or type(current) ~= "table"
      or previous.complete ~= current.complete then
      return true
    end
  end
  for _, change in ipairs(questDiff.objectives) do
    local previous, current = change.previous, change.current
    if type(previous) ~= "table" or type(current) ~= "table"
      or previous.type ~= current.type
      or previous.text ~= current.text
      or previous.numRequired ~= current.numRequired
      or previous.finished ~= current.finished
      or objectiveIsComplete(previous) ~= objectiveIsComplete(current) then
      return true
    end
    if previous.numFulfilled == current.numFulfilled then return true end
  end
  return false
end

local function sourceEnabled(settings, key, legacyKey, defaultEnabled)
  local enabled = settings[key]
  if enabled == nil and legacyKey then enabled = settings[legacyKey] end
  if enabled == nil then return defaultEnabled end
  return enabled == true
end

local function addQuestSourceRefreshes(refresh, settings)
  if sourceEnabled(settings, "questObjectives", "questSources", true) then
    refresh.questObjectives = true
  end
  if sourceEnabled(settings, "pvpQuests", "questSources", true) then
    refresh.pvpQuests = true
  end
end

local function addAvailableQuestRefresh(refresh, settings)
  if sourceEnabled(settings, "availableQuests", nil, true) then
    refresh.availableQuests = true
  end
end

local function bookPickupEnabled(settings)
  return sourceEnabled(settings, "bookPickups", nil, true)
end

local function bookSourcesEnabled(settings)
  if settings.bookPickups == nil and settings.bookTurnIns == nil then return true end
  return settings.bookPickups == true or settings.bookTurnIns == true
end

function Policy.SourcesToRefresh(eventName, settings, questDiff, eventStateChanged)
  settings = type(settings) == "table" and settings or {}
  if eventName == "BAG_UPDATE_DELAYED" then
    return {}
  end
  if eventName == "ITEM_PUSH" then
    if eventStateChanged == true and bookSourcesEnabled(settings) then
      return { books = true }
    end
    return {}
  end
  if eventName == "QUEST_LOG_UPDATE" or eventName == "QUEST_WATCH_UPDATE" then
    if eventStateChanged ~= true or questDiffAffectsRouteTasks(questDiff) ~= true then
      return {}
    end
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    local availabilityChanged = questDiffAffectsAvailability(questDiff)
    if availabilityChanged == nil then availabilityChanged = eventStateChanged == true end
    if availabilityChanged then
      addAvailableQuestRefresh(refresh, settings)
      if bookSourcesEnabled(settings) then refresh.books = true end
    end
    return refresh
  end
  if bookQuestEvents[eventName] then
    if not questActionConfirmed(eventName, eventStateChanged, questDiff) then
      return {}
    end
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    addAvailableQuestRefresh(refresh, settings)
    if bookSourcesEnabled(settings) then refresh.books = true end
    return refresh
  end
  if questEvents[eventName] then
    return {}
  end
  if eventName == "PLAYER_LEVEL_UP" then
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    if sourceEnabled(settings, "skills", nil, true) then refresh.skillUpgrades = true end
    addAvailableQuestRefresh(refresh, settings)
    if settings.safeBookZones == true and bookPickupEnabled(settings) then
      refresh.books = true
    end
    return refresh
  end
  if eventName == "Quest objective fallback changed"
    or eventName == "Objective cluster radius changed" then
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    return refresh
  end
  if eventName == "Quest level filter changed"
    or eventName == "Dungeon filter changed" then
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if eventName == "Optional-task radius changed"
    or eventName == "Available quest blacklist changed" then
    local refresh = {}
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if eventName == "Class skill blacklist changed" then
    return sourceEnabled(settings, "skills", nil, true)
      and { skillUpgrades = true } or {}
  end
  if eventName == "Master provider catalogs loaded" then
    local refresh = {}
    if sourceEnabled(settings, "flightPaths", nil, true) then
      refresh.flightPaths = true
    end
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if skillEvents[eventName] or eventName == "TRAINER_SHOW" or eventName == "TRAINER_UPDATE" then
    local refresh = {}
    if sourceEnabled(settings, "skills", nil, true) then refresh.skillUpgrades = true end
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if eventName == "TAXIMAP_OPENED"
    or eventName == "TAXI_NODE_STATUS_CHANGED" or eventName == "Flight paths" then
    local refresh = {}
    if sourceEnabled(settings, "flightPaths", nil, true) then refresh.flightPaths = true end
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if eventName == "ZONE_CHANGED_NEW_AREA" or eventName == "Hearthstone used" then
    local refresh = {}
    if sourceEnabled(settings, "skills", nil, true) then refresh.skillUpgrades = true end
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if eventName == "PLAYER_ENTERING_WORLD" then
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    if sourceEnabled(settings, "skills", nil, true) then refresh.skillUpgrades = true end
    if sourceEnabled(settings, "flightPaths", nil, true) then refresh.flightPaths = true end
    addAvailableQuestRefresh(refresh, settings)
    if bookSourcesEnabled(settings) then refresh.books = true end
    return refresh
  end
  if eventName == "HEARTHSTONE_BOUND" then
    return {}
  end
end

function Policy.Decide(eventName, settings, eventStateChanged, questDiff)
  local needsEvaluation = Policy.ShouldRefresh(
    eventName, settings, eventStateChanged, questDiff)
  local sourceRefreshes = {}
  if needsEvaluation then
    local selectedSources = Policy.SourcesToRefresh(
      eventName, settings, questDiff, eventStateChanged)
    if type(selectedSources) == "table" then sourceRefreshes = selectedSources end
  end
  return {
    eventName = eventName,
    needsEvaluation = needsEvaluation,
    sourceRefreshes = sourceRefreshes,
  }
end
