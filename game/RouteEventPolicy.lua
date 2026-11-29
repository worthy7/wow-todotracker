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
local questActionEvents = {
  QUEST_ACCEPTED = true,
  QUEST_REMOVED = true,
  QUEST_TURNED_IN = true,
}

local spellEvents = {
  SPELLS_CHANGED = true,
}

local function appendSignatureValue(parts, value)
  local text = value == nil and "" or tostring(value)
  parts[#parts + 1] = tostring(#text) .. ":" .. text
end

local function composeQuestLogSignature(signatures)
  local questIDs = {}
  for questID in pairs(signatures or {}) do
    questIDs[#questIDs + 1] = questID
  end
  table.sort(questIDs)
  local parts = {}
  appendSignatureValue(parts, #questIDs)
  for _, questID in ipairs(questIDs) do
    appendSignatureValue(parts, signatures[questID])
  end
  return table.concat(parts)
end

local function captureQuestLogRecord(questLog, questID, info)
  local objectivesOK, objectives = pcall(questLog.GetQuestObjectives, questID)
  if not objectivesOK or type(objectives) ~= "table" then
    return nil, nil, "C_QuestLog could not read objectives for quest "
      .. tostring(questID) .. "."
  end

  local isComplete = info.isComplete
  if type(questLog.IsComplete) == "function" then
    local completeOK, complete = pcall(questLog.IsComplete, questID)
    if not completeOK then
      return nil, nil, "C_QuestLog could not read completion for quest "
        .. tostring(questID) .. "."
    end
    if type(complete) == "boolean" then isComplete = complete end
  end
  local failed = false
  if type(questLog.IsFailed) == "function" then
    local failedOK, value = pcall(questLog.IsFailed, questID)
    failed = failedOK and value == true
  end

  local state, objectiveSnapshot = {}, {}
  appendSignatureValue(state, questID)
  appendSignatureValue(state, isComplete)
  appendSignatureValue(state, failed)
  appendSignatureValue(state, #objectives)
  for objectiveIndex, objective in ipairs(objectives) do
    if type(objective) ~= "table" then
      return nil, nil, "C_QuestLog returned invalid objective data for quest "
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
  return {
    questID = questID,
    complete = isComplete == true,
    failed = failed,
    objectives = objectiveSnapshot,
  }, table.concat(state)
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

  local quests, snapshot, signatures = {}, {}, {}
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

      local record, recordSignature, recordError =
        captureQuestLogRecord(questLog, questID, info)
      if not record then return nil, recordError end
      snapshot[questID] = record
      signatures[questID] = recordSignature
      quests[#quests + 1] = {
        questID = questID,
        signature = recordSignature,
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
  return table.concat(signature), snapshot, signatures, #quests
end

function Policy.ReadQuestLogSnapshot(api)
  local signature, snapshotOrReason = captureQuestLogSignature(api)
  if not signature then return nil, snapshotOrReason end
  return snapshotOrReason
end

local function captureQuestLogQuest(api, questID)
  local questLog = type(api) == "table" and api.C_QuestLog
  if type(questLog) ~= "table"
    or type(questLog.GetLogIndexForQuestID) ~= "function"
    or type(questLog.GetInfo) ~= "function"
    or type(questLog.GetQuestObjectives) ~= "function" then
    return nil, nil, "C_QuestLog indexed quest APIs are unavailable."
  end
  local indexOK, logIndex = pcall(questLog.GetLogIndexForQuestID, questID)
  if not indexOK then
    return nil, nil, "C_QuestLog could not find quest " .. tostring(questID) .. "."
  end
  logIndex = tonumber(logIndex)
  if not logIndex or logIndex <= 0 or logIndex ~= math.floor(logIndex) then
    return nil, nil
  end
  local infoOK, info = pcall(questLog.GetInfo, logIndex)
  if not infoOK or type(info) ~= "table" or info.isHeader
    or tonumber(info.questID) ~= questID then
    return nil, nil, "C_QuestLog returned an invalid indexed entry for quest "
      .. tostring(questID) .. "."
  end
  return captureQuestLogRecord(questLog, questID, info)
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
      if before.complete ~= after.complete or before.failed ~= after.failed then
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
  local signature, snapshotOrReason, signatures, questCount = captureQuestLogSignature(api)
  if not signature then return false, snapshotOrReason end
  self.signature = signature
  self.snapshot = snapshotOrReason
  self.signatures = signatures
  self.questCount = questCount
  return true
end

function QuestLogTracker:Observe(api)
  local signature, snapshotOrReason, signatures, questCount = captureQuestLogSignature(api)
  if not signature then return nil, nil, snapshotOrReason end
  local changed = self.signature == nil or self.signature ~= signature
  local diff = diffQuestSnapshots(self.snapshot, snapshotOrReason)
  self.signature = signature
  self.snapshot = snapshotOrReason
  self.signatures = signatures
  self.questCount = questCount
  return changed, diff
end

local function emptyQuestDiff()
  return {
    addedQuestIDs = {},
    removedQuestIDs = {},
    changedQuestIDs = {},
    quests = {},
    objectives = {},
  }
end

function QuestLogTracker:ApplyRemoval(questID, eventName)
  questID = tonumber(questID)
  if not questID or questID <= 0 or questID ~= math.floor(questID) then
    return nil, nil, tostring(eventName or "Quest removal")
      .. " did not provide a valid quest ID."
  end

  local snapshot = type(self.snapshot) == "table" and self.snapshot or {}
  local previous = snapshot[questID]
  if eventName == "QUEST_REMOVED" and not previous then
    return false, emptyQuestDiff()
  end
  snapshot[questID] = nil
  self.snapshot = snapshot
  if previous and self.questCount then self.questCount = self.questCount - 1 end
  self.signatures = type(self.signatures) == "table" and self.signatures or {}
  self.signatures[questID] = nil
  self.signature = composeQuestLogSignature(self.signatures)
  return true, {
    addedQuestIDs = {},
    removedQuestIDs = { [questID] = true },
    changedQuestIDs = { [questID] = true },
    quests = { [questID] = { previous = previous, current = nil } },
    objectives = {},
  }
end

function QuestLogTracker:ApplyTurnIn(questID)
  return self:ApplyRemoval(questID, "QUEST_TURNED_IN")
end

function QuestLogTracker:ObserveQuest(api, questID, requirePresent)
  questID = tonumber(questID)
  if not questID or questID <= 0 or questID ~= math.floor(questID) then
    return nil, nil, "Quest update did not provide a valid quest ID."
  end
  local record, recordSignature, reason = captureQuestLogQuest(api, questID)
  if reason then return nil, nil, reason end
  if requirePresent == true and not record then
    return false, emptyQuestDiff()
  end

  local previous = self.snapshot and self.snapshot[questID]
  local before = previous and { [questID] = previous } or {}
  local after = record and { [questID] = record } or {}
  local diff = diffQuestSnapshots(before, after)

  self.snapshot = type(self.snapshot) == "table" and self.snapshot or {}
  self.snapshot[questID] = record
  if self.questCount then
    if not previous and record then self.questCount = self.questCount + 1
    elseif previous and not record then self.questCount = self.questCount - 1 end
  end
  self.signatures = type(self.signatures) == "table" and self.signatures or {}
  self.signatures[questID] = recordSignature
  self.signature = composeQuestLogSignature(self.signatures)
  local changed = next(diff.changedQuestIDs) ~= nil
  return changed, diff
end

function QuestLogTracker:ObserveKnownQuests(api)
  local questLog = type(api) == "table" and api.C_QuestLog
  if type(self.snapshot) ~= "table"
    or type(questLog) ~= "table"
    or type(questLog.GetLogIndexForQuestID) ~= "function" then
    return self:Observe(api)
  end

  local previous = self.snapshot
  local questIDs = {}
  for questID in pairs(previous) do questIDs[#questIDs + 1] = questID end
  table.sort(questIDs)
  local snapshot, signatures = {}, {}
  local missingKnownQuest = false
  for _, questID in ipairs(questIDs) do
    local record, signature, reason = captureQuestLogQuest(api, questID)
    if reason then return nil, nil, reason end
    if record then
      snapshot[questID] = record
      signatures[questID] = signature
    else
      missingKnownQuest = true
    end
  end

  if missingKnownQuest then
    return self:Observe(api)
  end

  local signature = composeQuestLogSignature(signatures)
  local changed = self.signature == nil or self.signature ~= signature
  local diff = diffQuestSnapshots(previous, snapshot)
  if changed then
    self.signature = signature
    self.snapshot = snapshot
    self.signatures = signatures
    return true, diff
  end

  local currentQuestCount = Policy.ReadQuestLogEntryCount(api)
  if currentQuestCount == nil then return self:Observe(api) end
  if currentQuestCount ~= self.questCount then return self:Observe(api) end

  self.signature = signature
  self.snapshot = snapshot
  self.signatures = signatures
  self.questCount = currentQuestCount
  return false, emptyQuestDiff()
end

function QuestLogTracker:ObserveEvent(eventName, api, eventQuestID)
  local function confirmPending(changed, diff, reason)
    if type(diff) == "table" and type(self.pendingTurnIns) == "table" then
      for questID in pairs(self.pendingTurnIns) do
        if diff.removedQuestIDs[questID] then
          diff.confirmedTurnInQuestIDs = diff.confirmedTurnInQuestIDs or {}
          diff.confirmedTurnInQuestIDs[questID] = true
          self.pendingTurnIns[questID] = nil
        end
      end
    end
    return changed, diff, reason
  end
  if eventName == "QUEST_TURNED_IN" then
    local questID = tonumber(eventQuestID)
    local previous = self.snapshot and self.snapshot[questID]
    if not previous then
      return false, emptyQuestDiff()
    end
    local record, _, reason = captureQuestLogQuest(api, questID)
    if reason then return nil, nil, reason end
    if record then
      self.pendingTurnIns = self.pendingTurnIns or {}
      self.pendingTurnIns[questID] = true
      return false, emptyQuestDiff()
    end
    local changed, diff, observeReason = self:ObserveQuest(api, questID, false)
    if observeReason then return changed, diff, observeReason end
    if self.pendingTurnIns then self.pendingTurnIns[questID] = nil end
    diff.confirmedTurnInQuestIDs = { [questID] = true }
    return changed, diff
  end
  if eventName == "QUEST_REMOVED" then
    return self:ApplyRemoval(eventQuestID, eventName)
  end
  if eventName == "QUEST_ACCEPTED" or eventName == "QUEST_WATCH_UPDATE" then
    return confirmPending(self:ObserveQuest(api, eventQuestID, eventName == "QUEST_ACCEPTED"))
  end
  if eventName == "QUEST_LOG_UPDATE" then
    local changed, diff, reason = self:ObserveKnownQuests(api)
    if reason or changed ~= nil then return confirmPending(changed, diff, reason) end
  end
  return confirmPending(self:Observe(api))
end

local questDiffAffectsRouteTasks
local questDiffAffectsAvailability
local questActionConfirmed

function Policy.QuestDiffRequiresTaskSourceRefresh(questDiff)
  if type(questDiff) ~= "table" or type(questDiff.quests) ~= "table" then
    return false
  end
  for _, change in pairs(questDiff.quests) do
    local previous, current = change.previous, change.current
    if type(previous) == "table" and type(current) == "table"
      and (current.complete == true and previous.complete ~= true
        or current.failed == true and previous.failed ~= true) then
      return true
    end
  end
  return false
end

function Policy.ShouldRefresh(eventName, enabled, eventStateChanged, questDiff,
    actionReconciled)
  enabled = type(enabled) == "table" and enabled or {}
  if eventName == "QUEST_LOG_UPDATE" or eventName == "QUEST_WATCH_UPDATE" then
    if actionReconciled == true or eventStateChanged ~= true
      or not Policy.QuestDiffRequiresTaskSourceRefresh(questDiff) then
      return false
    end
    local refreshes = Policy.SourcesToRefresh(
      eventName, enabled, questDiff, eventStateChanged)
    return type(refreshes) == "table" and next(refreshes) ~= nil
  end
  if questActionEvents[eventName] then
    return false
  end
  if questEvents[eventName] then
    return false
  end
  if eventName == "BAG_UPDATE_DELAYED" then
    return false
  end
  if eventName == "PLAYER_LEVEL_UP" then
    return false
  end
  if spellEvents[eventName] then return false end
  if eventName == "PLAYER_ENTERING_WORLD" or eventName == "ZONE_CHANGED_NEW_AREA"
    or eventName == "HEARTHSTONE_BOUND" then
    return false
  end
  return false
end

function Policy.QuestDiffRequiresTaskListReordering(diff, ordering)
  if type(diff) ~= "table" then return true end
  if next(diff.addedQuestIDs or {}) or next(diff.removedQuestIDs or {}) then
    return true
  end
  if ordering ~= "nearest" and ordering ~= "travel" then return true end
  for _, change in pairs(diff.quests or {}) do
    local previous = type(change) == "table" and change.previous
    local current = type(change) == "table" and change.current
    if type(current) == "table" and current.complete == true
      and (type(previous) ~= "table" or previous.complete ~= true) then
      return true
    end
  end
  for _, change in ipairs(diff.objectives or {}) do
    local current = type(change) == "table" and change.current
    local fulfilled = type(current) == "table" and tonumber(current.numFulfilled)
    local required = type(current) == "table" and tonumber(current.numRequired)
    if type(current) == "table" and (current.finished == true
      or fulfilled and required and required > 0 and fulfilled >= required) then
      return true
    end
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
      or previous.complete ~= current.complete
      or previous.failed ~= current.failed then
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

function Policy.SourcesToRefresh(eventName, settings, questDiff, eventStateChanged)
  settings = type(settings) == "table" and settings or {}
  if eventName == "BAG_UPDATE_DELAYED" then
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
    end
    return refresh
  end
  if questActionEvents[eventName] then
    if not questActionConfirmed(eventName, eventStateChanged, questDiff) then
      return {}
    end
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if questEvents[eventName] then
    return {}
  end
  if eventName == "PLAYER_LEVEL_UP" then
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    if sourceEnabled(settings, "classSkills", nil, true) then refresh.classSkills = true end
    addAvailableQuestRefresh(refresh, settings)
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
  if eventName == "Available quest blacklist changed" then
    local refresh = {}
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if eventName == "Class skill blacklist changed" then
    return sourceEnabled(settings, "classSkills", nil, true)
      and { classSkills = true } or {}
  end
  if eventName == "Master provider catalogs loaded" then
    local refresh = {}
    if sourceEnabled(settings, "flightPaths", nil, true) then
      refresh.flightPaths = true
    end
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if spellEvents[eventName] then
    local refresh = {}
    if sourceEnabled(settings, "classSkills", nil, true) then
      refresh.classSkills = true
    end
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
  if eventName == "ZONE_CHANGED_NEW_AREA" then return {} end
  if eventName == "Hearthstone used" then
    local refresh = {}
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if eventName == "PLAYER_ENTERING_WORLD" then
    local refresh = {}
    addQuestSourceRefreshes(refresh, settings)
    if sourceEnabled(settings, "classSkills", nil, true) then refresh.classSkills = true end
    if sourceEnabled(settings, "flightPaths", nil, true) then refresh.flightPaths = true end
    addAvailableQuestRefresh(refresh, settings)
    return refresh
  end
  if eventName == "HEARTHSTONE_BOUND" then
    return {}
  end
end

function Policy.Decide(eventName, settings, eventStateChanged, questDiff,
    actionReconciled)
  local needsEvaluation = Policy.ShouldRefresh(
    eventName, settings, eventStateChanged, questDiff, actionReconciled)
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
