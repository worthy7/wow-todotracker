local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local Explorer = {}
ToDo.TaskExplorer = Explorer
local RecipeTasks = ToDo.TaskExplorerRecipes
local PlannerRows = ToDo.TaskExplorerPlannerRows
local Flight = ToDo.TaskExplorerFlight
if type(Flight) ~= "table" then
  error("TaskExplorerFlight must load before TaskExplorer.")
end
if type(RecipeTasks) ~= "table" then
  error("TaskExplorerRecipes must load before TaskExplorer.")
end
if type(PlannerRows) ~= "table" then
  error("TaskExplorerPlannerRows must load before TaskExplorer.")
end

function Explorer.GetRecipeVendorTasks(snapshot, bagItemsOverride)
  return RecipeTasks.GetRecipeVendorTasks(snapshot, bagItemsOverride)
end

Explorer.GetReadyZoneIDs = PlannerRows.GetReadyZoneIDs
Explorer.IsPlannerTaskInReadyZone = PlannerRows.IsPlannerTaskInReadyZone

local questCatalogProvider
local questCatalogQuestie, questCatalogDB
local getQuestCatalogProvider

local TAB_ORDER = {
  "flight", "quests", "skills", "recipes", "shopping", "nav", "route", "general", "debug",
}
local TAB_LABELS = {
  flight = "Flight",
  quests = "Quests",
  skills = "Skills",
  recipes = "Recipes",
  shopping = "Shopping",
  nav = "Nav",
  route = "Route",
  general = "General",
  debug = "Debug",
}
local TAB_EMPTY_LABELS = {
  flight = "captured flight-path state",
  quests = "quest planner steps",
  skills = "class-skill planner steps",
  recipes = "available recipe goals",
  shopping = "recipe items available from the Auction House",
}
local TAB_SOURCE_NOTES = {
  flight = "Captured flight-master snapshots for this character",
  skills = "Location-resolved steps from the current route-planner input snapshot",
  recipes = "Choose recipe goals; early acquisition is off by default",
  shopping = "Recipe items to buy separately; Auction House sources are not route stops",
}
local function wow()
  return type(ToDo.Ports) == "table" and ToDo.Ports.Get("wow")
end

local function stringValue(value)
  if value == nil or value == "" then return "-" end
  return tostring(value)
end

local function finiteNumber(value)
  return type(value) == "number" and value - value == 0
end

local function displayQuestLevel(record, logRow)
  local rawLevel = type(record) == "table" and (record.level or record.questLevel)
    or type(logRow) == "table" and logRow.questLevel
  local level = tonumber(rawLevel)
  if level == -1 then return "Dynamic" end
  return level
end

local function abandonQuestLevelText(level)
  local displayLevel = displayQuestLevel({ questLevel = level })
  return "Level " .. tostring(displayLevel or "?")
end

local function validMapPoint(point)
  if type(point) ~= "table" then return nil end
  local mapID = tonumber(point.mapID or point.zone)
  local x, y = tonumber(point.x), tonumber(point.y)
  if not mapID or mapID <= 0 or mapID == math.huge or mapID ~= math.floor(mapID)
    or not x or not y or x ~= x or y ~= y or x == math.huge or y == math.huge
    or x == -math.huge or y == -math.huge or x < 0 or x > 1 or y < 0 or y > 1 then
    return nil
  end
  return { mapID = mapID, x = x, y = y }
end

local function mapPoints(record)
  if type(record) ~= "table" then return {} end
  local points, seen = {}, {}
  local candidates = record.positions or record.points
  for _, candidate in ipairs(type(candidates) == "table" and candidates or {}) do
    local point = type(candidate) == "table" and validMapPoint({
      mapID = candidate.mapID or candidate.zone,
      x = candidate.mx or candidate.x,
      y = candidate.my or candidate.y,
    })
    if point then
      local key = table.concat({ point.mapID, point.x, point.y }, ":")
      if not seen[key] then
        seen[key] = true
        points[#points + 1] = point
      end
    end
  end
  if #points == 0 and type(record.record) == "table" then
    return mapPoints(record.record)
  end
  return points
end

local function questieMapPoints(candidates)
  local points, seen = {}, {}
  for _, candidate in ipairs(type(candidates) == "table" and candidates or {}) do
    if type(candidate) == "table" then
      local point = validMapPoint({
        mapID = candidate.mapID or candidate.zone,
        x = candidate.mx or candidate.x,
        y = candidate.my or candidate.y,
      })
      if point then
        local key = table.concat({ point.mapID, point.x, point.y }, ":")
        if not seen[key] then
          seen[key] = true
          points[#points + 1] = point
        end
      end
    end
  end
  return points
end

local function questRecordLabel(record, fallback)
  if type(record) ~= "table" then return fallback end
  local nested = type(record.record) == "table" and record.record or nil
  local label = record.name or record.label or record.title
    or nested and (nested.name or nested.label or nested.title)
  if type(label) == "string" and label ~= "" then return label end
  return fallback
end

local function objectiveDataIndex(objective, objectiveData)
  local expectedType = type(objective) == "table" and objective.kind
  for index, data in ipairs(type(objectiveData) == "table" and objectiveData or {}) do
    if type(data) == "table"
      and type(data.Type) == "string"
      and data.Type:lower() == expectedType then
      if expectedType == "monster" and tonumber(data.Id) == objective.rootID then
        return index
      elseif expectedType == "item" and tonumber(data.Id) == objective.itemID then
        return index
      elseif expectedType == "killcredit" then
        if tonumber(data.RootId) == objective.rootID then return index end
        local ids = {}
        for _, npcID in pairs(type(data.IdList) == "table" and data.IdList or {}) do
          ids[tonumber(npcID)] = true
        end
        for _, npcID in ipairs(objective.npcIDs or {}) do
          if ids[npcID] then return index end
        end
      end
    end
  end
end

local function objectiveMatchesGoal(objective, goal)
  if type(objective) ~= "table" or type(goal) ~= "table" then
    return false
  end
  local goalID = tonumber(goal.id)
  if not goalID then return false end
  if objective.kind == "item" then
    return goal.kind == "item" and goalID == objective.itemID
  end
  if goal.kind ~= "npc" then return false end
  if objective.rootID == goalID then return true end
  for _, npcID in ipairs(objective.npcIDs or {}) do
    if npcID == goalID then return true end
  end
  return false
end

local function questObjectiveData(questID)
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) ~= "table" or type(catalog.GetQuestObjectiveData) ~= "function" then
    return nil
  end
  local ok, data = pcall(catalog.GetQuestObjectiveData, questID)
  return ok and type(data) == "table" and data or nil
end

local function questieObjectiveIndexForGoal(goal, objectiveData)
  if type(goal) ~= "table" then return nil end
  local catalogIndex = tonumber(goal.objectiveIndex)
  if catalogIndex and type(objectiveData) == "table"
    and type(objectiveData[catalogIndex]) == "table" then
    return catalogIndex
  end
  local goalID = tonumber(goal.id or goal.gameId
    or type(goal.record) == "table" and (goal.record.id or goal.record.gameId))
  local kind = goal.kind
  for index, data in ipairs(type(objectiveData) == "table" and objectiveData or {}) do
    local dataType = type(data) == "table" and type(data.Type) == "string"
      and data.Type:lower()
    if dataType then
      if kind == "npc" then
        if dataType == "monster" and goalID and tonumber(data.Id) == goalID then
          return index
        elseif dataType == "killcredit" and goalID then
          if tonumber(data.RootId) == goalID then return index end
          for _, npcID in pairs(type(data.IdList) == "table" and data.IdList or {}) do
            if tonumber(npcID) == goalID then return index end
          end
        end
      else
        local expectedType = (kind == "reputation" or kind == "rep")
            and "reputation"
          or kind == "object" and "object"
          or kind == "item" and "item"
          or kind == "spell" and "spell"
          or kind == "event" and "event"
        if expectedType == dataType and goalID and tonumber(data.Id) == goalID then
          return index
        end
      end
    end
  end
end

local function questXPState()
  local projection = ToDo.QuestXPProjection
  if type(projection) ~= "table" or type(projection.FromClient) ~= "function" then
    return nil, "The quest XP projection module is unavailable."
  end
  return projection.FromClient(wow())
end

local function questXPInfo(questID, fallbackQuestLevel, activeObjectives, xpState, xpStateError)
  local info = { objectives = {} }
  info.objectiveData = questObjectiveData(questID)
  local sources = ToDo.QuestieSources
  local projection = ToDo.QuestXPProjection
  if type(sources) ~= "table" or type(projection) ~= "table"
    or type(projection.ProjectRoute) ~= "function" then
    info.text = "Unavailable"
    return info
  end

  local rewardXP, questLevel, rewardError
  if type(sources.QuestXPReward) == "function" then
    local rewardOK, baseXP, baseLevel, reason =
      pcall(sources.QuestXPReward, questID)
    if rewardOK then
      rewardXP, questLevel, rewardError = baseXP, baseLevel, reason
    else
      rewardError = tostring(baseXP)
    end
  else
    rewardError = "Questie quest XP data is unavailable."
  end
  questLevel = tonumber(questLevel) or tonumber(fallbackQuestLevel)
  if not finiteNumber(rewardXP) or rewardXP < 0 or rewardXP ~= math.floor(rewardXP) then
    rewardXP = nil
  end

  local objectives, objectiveError
  if type(sources.QuestMobObjectives) == "function" then
    local objectivesOK, values, reason = pcall(sources.QuestMobObjectives, questID)
    if objectivesOK then
      objectives, objectiveError = values, reason
    else
      objectiveError = tostring(values)
    end
  else
    objectiveError = "Questie mob-objective data is unavailable."
  end
  local objectiveDataAvailable = type(objectives) == "table"

  local mobStops, stopByObjective = {}, {}
  local hasMobObjectives = type(objectives) == "table" and #objectives > 0
  local incompleteMobXP = not objectiveDataAvailable
    or hasMobObjectives and not finiteNumber(xpState and xpState.level)
  for _, objective in ipairs(type(objectives) == "table" and objectives or {}) do
    local index = objectiveDataIndex(objective, info.objectiveData)
    local live = index and type(activeObjectives) == "table" and activeObjectives[index]
    local required = type(live) == "table" and tonumber(live.numRequired) or nil
    required = required or tonumber(objective.count)
    local current = type(live) == "table" and tonumber(live.numFulfilled) or nil
    local currentKnown = activeObjectives == nil or finiteNumber(current)
    if activeObjectives == nil then current = 0 end

    local mobTargets, mobReason
    if type(sources.MobExperienceInfo) == "function" then
      local targetsOK, targets, reason =
        pcall(sources.MobExperienceInfo, objective.npcIDs, objective.itemID)
      if targetsOK then
        mobTargets, mobReason = targets, reason
      else
        mobReason = tostring(targets)
      end
    else
      mobReason = "Questie mob experience data is unavailable."
    end

    local selectedTargetID
    if objective.kind == "item" and type(mobTargets) == "table"
      and finiteNumber(required) and required > 0 and currentKnown
      and finiteNumber(xpState and xpState.level) then
      local remaining = math.max(0, required - (current or 0))
      local bestExpectedXP
      for _, target in ipairs(mobTargets) do
        local npcID = type(target) == "table" and tonumber(target.npcID)
        local minimum = type(target) == "table" and tonumber(target.minLevel)
        local maximum = type(target) == "table" and tonumber(target.maxLevel)
        local dropRate = type(target) == "table" and tonumber(target.dropRatePercent)
        local mobLevel
        if finiteNumber(minimum) and minimum > 0 and finiteNumber(maximum)
          and maximum > 0 then
          mobLevel = math.floor((minimum + maximum) / 2 + 0.5)
        else
          mobLevel = minimum or maximum
        end
        if finiteNumber(npcID) and npcID > 0 and npcID == math.floor(npcID)
          and finiteNumber(mobLevel) and mobLevel > 0
          and finiteNumber(dropRate) and dropRate > 0 and dropRate <= 100 then
          local xpPerKill = projection.MobKillXP(mobLevel, xpState.level)
          local expectedXP = xpPerKill and remaining * 100 / dropRate * xpPerKill
          if expectedXP and (bestExpectedXP == nil or expectedXP < bestExpectedXP) then
            selectedTargetID, bestExpectedXP = npcID, expectedXP
          end
        end
      end
    end

    local stop = {
      kind = "objective",
      objectiveTaskType = objective.kind == "item" and "collect" or "kill",
      objectiveCurrent = current,
      objectiveCurrentKnown = currentKnown,
      objectiveRequired = required,
      mobXPTargets = mobTargets,
    }
    if selectedTargetID then
      stop.point = { recordID = selectedTargetID }
      stop.mobXPRequireTargetID = true
    end
    objective.objectiveIndex = index
    objective.required = required
    objective.current = current
    objective.mobReason = mobReason or objectiveError
    objective.xpText = "Unavailable"
    if currentKnown and finiteNumber(required) and required <= (current or 0) then
      objective.xpText = "0 XP"
    elseif not finiteNumber(required) or required <= 0 or not currentKnown
      or type(mobTargets) ~= "table" or #mobTargets == 0 or mobReason
      or objective.kind == "item" and not selectedTargetID then
      incompleteMobXP = true
    else
      mobStops[#mobStops + 1] = stop
      stopByObjective[objective] = stop
    end
  end

  local stops = {}
  for _, stop in ipairs(mobStops) do stops[#stops + 1] = stop end
  local turnIn
  if rewardXP ~= nil and finiteNumber(questLevel)
    and questLevel >= 1 and questLevel <= 100 and xpState then
    turnIn = {
      kind = "turnin",
      questXPBase = rewardXP,
      questXPLevel = questLevel,
    }
    stops[#stops + 1] = turnIn
  end

  local projectedXP, _, byStop
  if xpState then
    projectedXP, _, byStop = projection.ProjectRoute(stops, xpState)
  end
  local mobXP, handinXP = 0, nil
  if type(byStop) == "table" then
    for _, stop in ipairs(mobStops) do
      local projected = byStop[stop]
      if type(projected) == "table" then
        mobXP = mobXP + (tonumber(projected.reward) or 0)
        for objective, objectiveStop in pairs(stopByObjective) do
          if objectiveStop == stop then
            local remaining = math.max(0,
              (tonumber(objective.required) or 0) - (tonumber(objective.current) or 0))
            if remaining <= 0 then
              objective.xpText = "0 XP"
            elseif objective.kind == "item" then
              objective.xpText = string.format("~%d*%d XP",
                math.ceil(tonumber(projected.kills) or 0), projected.xpPerKill)
            else
              objective.xpText = string.format("%d*%d XP",
                math.floor(remaining), projected.xpPerKill)
            end
            break
          end
        end
      end
    end
    handinXP = turnIn and type(byStop[turnIn]) == "table"
      and tonumber(byStop[turnIn].reward) or nil
  end

  if not xpState then
    info.text = "Unavailable"
  else
    local handinText = handinXP ~= nil and (tostring(handinXP) .. " XP") or "Unavailable"
    if hasMobObjectives or not objectiveDataAvailable then
      local mobText = incompleteMobXP and "?" or tostring(mobXP)
      info.text = handinText .. " (+" .. mobText .. " XP)"
    else
      info.text = handinText
    end
  end
  if projectedXP == nil and xpState and (#stops > 0) then
    info.text = "Unavailable"
    for _, objective in ipairs(objectives or {}) do objective.xpText = "Unavailable" end
  end
  info.objectives = objectives or {}
  info.error = rewardError or objectiveError or xpStateError
  return info
end

local function objectiveXPText(goal, xpInfo, usedObjectives)
  for _, objective in ipairs(type(xpInfo) == "table" and xpInfo.objectives or {}) do
    if not usedObjectives[objective] and objectiveMatchesGoal(objective, goal) then
      usedObjectives[objective] = true
      return objective.xpText
    end
  end
end

local function resolveQuestObjectivePoints(questID, plan, xpInfo)
  local sources = ToDo.QuestieSources
  local objectiveData = type(xpInfo) == "table" and xpInfo.objectiveData
  local resolved = {}
  for _, goal in ipairs(type(plan.goals) == "table" and plan.goals or {}) do
    if type(goal) == "table" and #mapPoints(goal) == 0 then
      local points, reason = {}, nil
      local objectiveIndex = questieObjectiveIndexForGoal(goal, objectiveData)
      if objectiveIndex and type(sources) == "table"
        and type(sources.TrackerObjectivePoints) == "function" then
        local ok, values, trackerReason = pcall(
          sources.TrackerObjectivePoints, wow(), questID, objectiveIndex, goal.label)
        if ok then
          points = questieMapPoints(values)
          reason = trackerReason
        else
          reason = tostring(values)
        end
      elseif not objectiveIndex then
        reason = "Questie has no objective-data match for this task."
      end

      local extraLocation = objectiveIndex
        and type(plan.extraObjectiveLocationsByIndex) == "table"
        and plan.extraObjectiveLocationsByIndex[objectiveIndex]
      if #points == 0 and type(extraLocation) == "table"
        and type(extraLocation.points) == "table" then
        points = questieMapPoints(extraLocation.points)
      end

      if #points == 0 and goal.kind == "item" and type(sources) == "table"
        and type(sources.ItemObjectiveSources) == "function" and tonumber(goal.id) then
        local ok, itemSources = pcall(
          sources.ItemObjectiveSources, wow(), tonumber(goal.id), nil, { "farming" })
        if ok and type(itemSources) == "table" then
          local candidates = itemSources.questieMobDropPoints
          if type(candidates) ~= "table" or #candidates == 0 then
            candidates = itemSources.questieMobDropKnown and itemSources.farmingPoints
          end
          points = questieMapPoints(candidates)
          if #points == 0 then reason = itemSources.questieMobDropReason or reason end
        elseif not ok then
          reason = tostring(itemSources)
        end
      end

      if #points == 0 and type(plan.extraObjectivePoints) == "table" then
        points = questieMapPoints(plan.extraObjectivePoints)
        if #points == 0 then reason = plan.extraObjectivePointError or reason end
      elseif #points == 0 and type(sources) == "table"
        and type(sources.QuestExtraObjectivePoints) == "function" then
        local ok, values, extraReason = pcall(
          sources.QuestExtraObjectivePoints, questID, goal.label)
        if ok then
          points = questieMapPoints(values)
          if #points == 0 then reason = extraReason or reason end
        else
          reason = tostring(values)
        end
      end

      if #points == 0 then
        reason = reason or "QuestieDB has no map coordinates for this task."
      end
      resolved[goal] = { points = points, reason = reason }
    end
  end
  return resolved
end

local function buildQuestBreakdown(plan, xpInfo, objectivePointInfo)
  if type(plan) ~= "table" then
    return nil, "The quest location plan is unavailable."
  end
  local rows = {}

  local function addRecordPart(section, records, fallback, seen)
    local added = 0
    for _, record in ipairs(type(records) == "table" and records or {}) do
      if type(record) == "table" then
        local id = record.id or record.gameId
          or type(record.record) == "table" and (record.record.id or record.record.gameId)
        local key = tostring(id or questRecordLabel(record, fallback))
        if not seen[key] then
          seen[key] = true
          local points = mapPoints(record)
          local name = questRecordLabel(record, fallback)
          local label = section .. ": " .. name
          if #points > 1 then
            label = label .. " (" .. tostring(#points) .. " locations; Map opens the first)"
          elseif #points == 0 then
            label = label .. " (no map location)"
          end
          rows[#rows + 1] = {
            section = section,
            label = label,
            point = points[1],
            pointCount = #points,
          }
          added = added + 1
        end
      end
    end
    return added
  end

  local startSeen, startCount = {}, 0
  for _, marker in ipairs(type(plan.markers) == "table" and plan.markers or {}) do
    if type(marker) == "table" and marker.questRole == "start" then
      startCount = startCount + addRecordPart("Pickup", { marker }, "Quest giver", startSeen)
    end
  end
  for _, records in ipairs({ plan.starts or {}, plan.startPointers or {} }) do
    startCount = startCount + addRecordPart("Pickup", records, "Quest giver", startSeen)
  end
  if startCount == 0 then
    rows[#rows + 1] = { section = "Pickup", label = "No pickup location is available." }
  end
  if type(plan.startSourceWarning) == "string" then
    rows[#rows + 1] = { section = "Pickup", label = plan.startSourceWarning }
  end

  local goals = type(plan.goals) == "table" and plan.goals or {}
  local usedObjectives = {}
  local objectiveRows, approximatePoint = {}, nil
  if #goals > 0 then
    for index, goal in ipairs(goals) do
      if type(goal) == "table" then
        local points = mapPoints(goal)
        local pointInfo = type(objectivePointInfo) == "table" and objectivePointInfo[goal]
        if #points == 0 and type(pointInfo) == "table" then
          points = pointInfo.points or {}
        end
        if not approximatePoint then approximatePoint = points[1] end
        local name = questRecordLabel(goal, "Objective " .. tostring(index))
        local label = "Objective: " .. name
        if #points > 1 then
          label = label .. " (" .. tostring(#points) .. " locations; Map opens the first)"
        elseif #points == 0 then
          label = label .. " (no map location)"
        end
        local row = {
          section = "Objective",
          label = label,
          point = points[1],
          pointCount = #points,
          showMapButton = true,
          mapReason = #points == 0 and type(pointInfo) == "table" and pointInfo.reason or nil,
          xpText = objectiveXPText(goal, xpInfo, usedObjectives),
        }
        rows[#rows + 1] = row
        objectiveRows[#objectiveRows + 1] = row
      end
    end
    if approximatePoint then
      for _, row in ipairs(objectiveRows) do
        if not row.point then
          row.point = approximatePoint
          row.label = row.label:gsub(" %(no map location%)$", " (approximate)")
          row.mapReason = nil
        end
      end
    end
  end

  local endSeen, endCount = {}, 0
  endCount = endCount + addRecordPart("End", plan.turnIns, "Quest turn-in", endSeen)
  for _, marker in ipairs(type(plan.markers) == "table" and plan.markers or {}) do
    if type(marker) == "table" and marker.questRole == "finish" then
      endCount = endCount + addRecordPart("End", { marker }, "Quest turn-in", endSeen)
    end
  end
  for _, records in ipairs({ plan.ends or {}, plan.endPointers or {} }) do
    endCount = endCount + addRecordPart("End", records, "Quest turn-in", endSeen)
  end
  if endCount == 0 then
    rows[#rows + 1] = { section = "End", label = "No end location is available." }
  end
  return rows
end

Explorer.BuildQuestBreakdown = buildQuestBreakdown

function Explorer.GetQuestBreakdown(questID, activeObjectives)
  questID = tonumber(questID)
  if not questID or questID <= 0 or questID ~= math.floor(questID) then
    return nil, "The quest ID is invalid."
  end
  local reconciler = ToDo.TaskGoalReconciler
  if type(reconciler) ~= "table" or type(reconciler.ReconcileQuestGoals) ~= "function" then
    return nil, "Quest task reconciliation is unavailable."
  end
  local goals, reconcileError = reconciler.ReconcileQuestGoals({
    { id = questID, questID = questID },
  })
  if type(goals) ~= "table" or type(goals[1]) ~= "table" then
    return nil, reconcileError or "QuestieDB returned no quest task data."
  end
  local plan = goals[1].plan
  local xpState, xpStateError = questXPState()
  local xpInfo = questXPInfo(questID, nil, activeObjectives, xpState, xpStateError)
  local objectivePoints = resolveQuestObjectivePoints(questID, plan, xpInfo)
  return buildQuestBreakdown(plan, xpInfo, objectivePoints)
end

local function questLogRows()
  local game = wow()
  local api = type(game) == "table" and game.C_QuestLog
  if type(api) ~= "table" or type(api.GetNumQuestLogEntries) ~= "function"
    or type(api.GetInfo) ~= "function" then
    return nil, "The current quest-log API is unavailable."
  end

  local countOK, countOrError = pcall(api.GetNumQuestLogEntries)
  local count = countOK and tonumber(countOrError)
  if not countOK then
    return nil, "Could not read the number of quest-log entries: " .. tostring(countOrError)
  elseif not count then
    return nil, "The quest-log entry count is unavailable."
  end

  local rows, warnings = {}, {}
  for index = 1, count do
    local infoOK, info = pcall(api.GetInfo, index)
    if not infoOK then
      return nil, "Could not read quest-log entry " .. tostring(index) .. ": "
        .. tostring(info)
    end
    if type(info) == "table" and info.isHeader ~= true and info.isHeader ~= 1
      and tonumber(info.questID or info.questId) then
      local questID = tonumber(info.questID or info.questId)
      local complete = info.isComplete == true
      if type(api.IsComplete) == "function" then
        local completeOK, isComplete = pcall(api.IsComplete, questID)
        if not completeOK then
          return nil, "Could not read completion state for quest " .. tostring(questID)
            .. ": " .. tostring(isComplete)
        end
        complete = complete or isComplete == true
      end

      local objectives, objectiveProgress = {}, {}
      if type(api.GetQuestObjectives) == "function" then
        local objectivesOK, values = pcall(api.GetQuestObjectives, questID)
        if not objectivesOK then
          return nil, "Could not read objectives for quest " .. tostring(questID)
            .. ": " .. tostring(values)
        end
        if type(values) == "table" then
          for objectiveIndex, objective in ipairs(values) do
            if type(objective) == "table" then
              local text = objective.text or objective.objectiveText or objective.name
                or ("Objective " .. tostring(objectiveIndex))
              local fulfilled = tonumber(objective.numFulfilled or objective.fulfilled)
              local required = tonumber(objective.numRequired or objective.required)
              objectiveProgress[objectiveIndex] = {
                numFulfilled = fulfilled,
                numRequired = required,
              }
              if required then
                text = tostring(text) .. " (" .. tostring(fulfilled or 0)
                  .. "/" .. tostring(required) .. ")"
              elseif objective.finished == true then
                text = tostring(text) .. " (done)"
              end
              objectives[#objectives + 1] = tostring(text)
            end
          end
        end
      else
        warnings[#warnings + 1] = "Quest objective details are unavailable."
      end

      local title = info.title or ("Quest #" .. tostring(questID))
      local objectiveSummary = #objectives > 0 and table.concat(objectives, " | ")
        or "No objectives reported"
      rows[questID] = {
        quest = title,
        questLevel = tonumber(info.level),
        status = complete and "ready" or "inProgress",
        statusText = complete and "Ready to turn in" or "In progress",
        objectives = objectiveSummary,
        objectiveProgress = objectiveProgress,
        questID = questID,
        masterData = "WoW Quest Log | Quest #" .. tostring(questID) .. " | " .. title,
        characterState = (complete and "Ready to turn in" or "In progress")
          .. " | " .. objectiveSummary,
      }
    end
  end
  return rows, #warnings > 0 and table.concat(warnings, " ") or nil
end

local function completedQuestFlags(game, questIDs)
  local api = type(game) == "table" and game.C_QuestLog
  local getAll = type(api) == "table" and api.GetAllCompletedQuestIDs
  local completed = {}
  if type(getAll) == "function" then
    local ok, values = pcall(getAll)
    if not ok or type(values) ~= "table" then
      return nil, "Could not read completed quest IDs: " .. tostring(values)
    end
    for _, rawQuestID in ipairs(values) do
      local questID = tonumber(rawQuestID)
      if questID and questID > 0 then completed[questID] = true end
    end
    return completed
  end

  local checker = type(api) == "table" and api.IsQuestFlaggedCompleted
    or type(game) == "table" and game.IsQuestFlaggedCompleted
  if type(checker) ~= "function" then
    return nil, "The client cannot report completed quest IDs."
  end
  for _, rawQuestID in ipairs(questIDs) do
    local questID = tonumber(rawQuestID)
    if questID and questID > 0 then
      local ok, isComplete = pcall(checker, questID)
      if not ok or type(isComplete) ~= "boolean" then
        return nil, "Could not read completion state for quest "
          .. tostring(questID) .. ": " .. tostring(isComplete)
      end
      if isComplete then completed[questID] = true end
    end
  end
  return completed
end

local function completedQuestSet(game, questIDs)
  local completed, reason = completedQuestFlags(game, questIDs)
  -- Repeatable hand-ins the client never flags, saved from QUEST_TURNED_IN.
  local observed = completed and type(ToDo.ObservedTurnIns) == "function"
    and ToDo.ObservedTurnIns()
  for questID in pairs(type(observed) == "table" and observed or {}) do
    completed[questID] = true
  end
  return completed, reason
end

local function currentAvailableQuestSet()
  local capture = ToDo.AvailableQuest and ToDo.AvailableQuest.CaptureProjection
  if type(capture) ~= "function" then
    return {}, "ToDo Tracker quest availability is unavailable."
  end
  local _, _, availability, captureError = capture()
  if type(availability) ~= "table" or type(availability.available) ~= "table" then
    return {}, captureError or "ToDo Tracker quest availability is unavailable."
  end
  return availability.available
end

getQuestCatalogProvider = function()
  local questie = ToDo.Ports.Get("questie")
  local questieDB = ToDo.Ports.Get("questieDB")
  if questCatalogProvider and questCatalogQuestie == questie
    and questCatalogDB == questieDB then
    return questCatalogProvider
  end

  local providerOK, provider = pcall(ToDo.QuestAvailability.FromPorts)
  if not providerOK or type(provider) ~= "table" then
    return nil, "Could not initialize the Questie quest catalog: " .. tostring(provider)
  end
  questCatalogProvider = provider
  questCatalogQuestie, questCatalogDB = questie, questieDB
  return provider
end

local function explorerFilterOptions(tabID)
  local filters = ToDo.GoalFilters
  if type(filters) ~= "table" or type(filters.GetExplorerOptions) ~= "function"
    or type(filters.IsEnabled) ~= "function" then
    return nil
  end
  local options = {}
  for _, option in ipairs(filters.GetExplorerOptions(tabID) or {}) do
    options[option.id] = filters.IsEnabled(option.id) == true
  end
  return options
end

local function questRows()
  local game = wow()
  local activeRows, questLogWarning = questLogRows()
  if not activeRows then return nil, questLogWarning end

  local availability = ToDo.QuestAvailability
  if type(availability) ~= "table" or type(availability.FromPorts) ~= "function" then
    return nil, "Questie quest-catalog access is unavailable."
  end
  local provider, providerError = getQuestCatalogProvider()
  if type(provider) ~= "table"
    or type(provider.GetQuestIDs) ~= "function"
    or type(provider.EvaluatePotential) ~= "function" then
    return nil, providerError or "Questie quest-catalog evaluation is unavailable."
  end

  local idsOK, questIDs = pcall(provider.GetQuestIDs, provider)
  if not idsOK or type(questIDs) ~= "table" then
    return nil, "Could not enumerate Questie quest IDs: " .. tostring(questIDs)
  end
  local completed, completedError = completedQuestSet(game, questIDs)
  if not completed then return nil, completedError end

  local activeQuestIDs = {}
  local readyQuestIDs = {}
  local state = {
    activeQuests = activeQuestIDs,
    completedQuests = completed,
    questReadyToTurnIn = readyQuestIDs,
  }
  for questID, row in pairs(activeRows) do
    activeQuestIDs[questID] = true
    if row.status == "ready" then readyQuestIDs[questID] = true end
  end
  if type(game) == "table" and type(game.UnitFactionGroup) == "function" then
    local factionOK, faction = pcall(game.UnitFactionGroup, "player")
    if factionOK then state.faction = faction end
  end

  local warnings = {}
  if questLogWarning then warnings[#warnings + 1] = questLogWarning end
  local discovery = ToDo.GoalQuestDiscovery
  if type(discovery) == "table" and type(discovery.IdentityMasks) == "function" then
    local identityOK, identityResult, identityError =
      pcall(discovery.IdentityMasks, state, game, ToDo.Ports.Get("questieDB"))
    if not identityOK or identityResult ~= true then
      warnings[#warnings + 1] = "Could not verify class/race quest restrictions: "
        .. tostring(identityOK and identityError or identityResult)
    end
  else
    warnings[#warnings + 1] = "Class/race quest restrictions could not be verified."
  end

  local goalCatalog = ToDo.TaskGoalCatalog
  if type(goalCatalog) ~= "table" or type(goalCatalog.GetQuestGoals) ~= "function" then
    return nil, "Quest goal discovery and filtering are unavailable."
  end
  local goals, goalMetadata = goalCatalog.GetQuestGoals(
    provider, state, explorerFilterOptions("quests"))
  if type(goals) ~= "table" or type(goalMetadata) ~= "table"
    or type(goalMetadata.evaluation) ~= "table" then
    return nil, type(goalMetadata) == "string" and goalMetadata
      or "Could not discover and filter Questie quest goals."
  end
  local potential = goalMetadata.evaluation

  local currentAvailable, currentWarning = currentAvailableQuestSet()
  if currentWarning then warnings[#warnings + 1] = currentWarning end

  local xpState, xpStateError = questXPState()
  local function addXP(row)
    local info = questXPInfo(row.questID, row.questLevel,
      row.objectiveProgress, xpState, xpStateError)
    row.xpText = info.text
  end

  local rows, included = {}, {}
  for _, goal in ipairs(goals) do
    local questID = goal.questID
    local record = goal.record
    local activeRow = activeRows[questID]
    local level = displayQuestLevel(record, activeRow)
    if activeRow then
      activeRow.questLevel = level
      addXP(activeRow)
      rows[#rows + 1] = activeRow
    else
      local title = record and type(record.name) == "string" and record.name ~= ""
        and record.name or ("Quest #" .. tostring(questID))
      local isAvailable = currentAvailable[questID] == true
      rows[#rows + 1] = {
        questID = questID,
        quest = title,
        questLevel = level,
        status = isAvailable and "available" or "future",
        statusText = isAvailable and "Available now" or "Future",
        objectives = "Not accepted",
        masterData = (record and "QuestieDB" or "QuestieDB record unavailable")
          .. " | Quest #" .. tostring(questID) .. " | " .. title,
        characterState = isAvailable and "Available now | Not accepted"
          or "Future | Not currently available",
      }
      addXP(rows[#rows])
    end
    included[questID] = true
  end

  for questID, activeRow in pairs(activeRows) do
    if not included[questID] and not completed[questID] then
      local fallbackGoal = {
        id = questID,
        questID = questID,
        active = true,
        turnIn = activeRow.status == "ready",
        record = nil,
      }
      local selected, filterError = goalCatalog.FilterQuestGoals(
        { fallbackGoal }, explorerFilterOptions("quests"))
      if not selected then return nil, filterError end
      if #selected > 0 then
        addXP(activeRow)
        rows[#rows + 1] = activeRow
        included[questID] = true
      end
    end
  end

  table.sort(rows, function(first, second)
    local firstName, secondName = first.quest:lower(), second.quest:lower()
    if firstName == secondName then return first.questID < second.questID end
    return firstName < secondName
  end)

  local missingRecords = 0
  for _ in pairs(potential.missingRecords or {}) do missingRecords = missingRecords + 1 end
  if missingRecords > 0 then
    warnings[#warnings + 1] = string.format(
      "%d QuestieDB records are unavailable; those quest IDs are included as possible.",
      missingRecords)
  end
  local unclassified = (goalMetadata.unclassifiedDungeons or 0)
    + (goalMetadata.unclassifiedPvP or 0)
    + (goalMetadata.unclassifiedStarters or 0)
    + (goalMetadata.unclassifiedBookQuests or 0)
  if unclassified > 0 then
    warnings[#warnings + 1] = string.format(
      "%d quest goals were omitted because a requested source filter could not be verified.",
      unclassified)
  end
  return rows, #warnings > 0 and table.concat(warnings, " ") or nil
end

local function skillRows()
  local api = wow()
  if type(api) ~= "table" then return nil, "The WoW skill APIs are unavailable." end

  local warnings, rows = {}, {}
  local taskCatalog = ToDo.ClassSkillTaskCatalog
  if type(taskCatalog) == "table" and type(taskCatalog.GetCurrentTasks) == "function" then
    local callOK, tasks, taskWarning = pcall(taskCatalog.GetCurrentTasks)
    if not callOK or type(tasks) ~= "table" then
      warnings[#warnings + 1] = "Could not read possible class skills: "
        .. tostring(callOK and taskWarning or tasks)
    else
      if taskWarning then warnings[#warnings + 1] = tostring(taskWarning) end
      for _, task in ipairs(tasks) do
        local title = type(task.questTitle) == "string" and task.questTitle
          or "Class skill"
        local details = {}
        for _, detail in ipairs(type(task.details) == "table" and task.details or {}) do
          if type(detail) == "string" and detail ~= "" then
            details[#details + 1] = detail
          end
        end
        local characterState = task.objectiveText or "Available class skill"
        local requiredLevel = tonumber(task.requiredPlayerLevel)
        local playerLevel = type(api.UnitLevel) == "function"
          and tonumber(api.UnitLevel("player")) or nil
        if requiredLevel and playerLevel and requiredLevel > playerLevel then
          characterState = string.format("Available at level %d; %s",
            requiredLevel, characterState)
        end
        rows[#rows + 1] = {
          skill = title,
          rank = task.objectiveText or "-",
          source = "Class trainer",
          masterData = table.concat(details, " | "),
          characterState = characterState,
          status = "available",
        }
      end
    end
  else
    return nil, "ToDo Tracker's class-skill task catalog is unavailable."
  end
  table.sort(rows, function(first, second)
    return first.skill:lower() < second.skill:lower()
  end)
  return rows, #warnings > 0 and table.concat(warnings, " ") or nil
end

local function snapshot(tabID)
  if tabID == "flight" then
    local state = ToDo.FlightPathKnowledge
    if type(state) ~= "table" or type(state.GetSnapshot) ~= "function" then
      return nil, "ToDo Tracker flight-path state is unavailable."
    end
    local rows, warning = state.GetSnapshot()
    if not rows then return nil, warning end
    return rows, warning
  elseif tabID == "quests" then
    return questRows()
  elseif tabID == "skills" then
    local filters = explorerFilterOptions(tabID)
    if filters and filters.classSkills ~= true then return {} end
    local rows, warning = skillRows()
    if not rows then return rows, warning end
    return rows, warning
  end
  return nil, "Unknown Task Explorer tab: " .. tostring(tabID)
end

Explorer.GetSnapshot = snapshot

local function gamepadIsActive(game)
  local getCVar = type(game) == "table" and game.GetCVar or GetCVar
  local gamePad = type(game) == "table" and game.C_GamePad or C_GamePad
  if type(getCVar) ~= "function" or type(gamePad) ~= "table"
    or type(gamePad.GetAllDeviceIDs) ~= "function" then
    return false
  end
  local enabledOK, enabled = pcall(getCVar, "GamePadEnable")
  if not enabledOK or enabled ~= "1" then return false end
  local devicesOK, devices = pcall(gamePad.GetAllDeviceIDs)
  return devicesOK and type(devices) == "table" and #devices > 0
end

local function forceWorldMap(game, mapFrame, mapAPI, mapID)
  local isShown = false
  if type(mapFrame.IsShown) == "function" then
    local shownOK, shown = pcall(mapFrame.IsShown, mapFrame)
    isShown = shownOK and shown == true
  end
  if isShown then
    if not mapID then return true end
    if type(mapFrame.SetMapID) == "function" then
      local setOK, setResult = pcall(mapFrame.SetMapID, mapFrame, mapID)
      if setOK and setResult ~= false then return true end
    end
  end

  if gamepadIsActive(game) then return "pending" end
  if mapID and type(mapAPI) == "table" and type(mapAPI.OpenWorldMap) == "function" then
    local openOK, openResult = pcall(mapAPI.OpenWorldMap, mapID)
    if openOK and openResult ~= false then return true end
  end

  local openWorldMap = type(game) == "table" and game.OpenWorldMap or OpenWorldMap
  if mapID and type(openWorldMap) == "function" then
    local openOK, openResult = pcall(openWorldMap, mapID)
    if openOK and openResult ~= false then return true end
  end

  local toggleWorldMap = type(game) == "table" and game.ToggleWorldMap or ToggleWorldMap
  if not isShown and type(toggleWorldMap) == "function" then
    pcall(toggleWorldMap)
  end
  if mapID and type(mapFrame.SetMapID) == "function" then
    local setOK, setResult = pcall(mapFrame.SetMapID, mapFrame, mapID)
    if setOK and setResult ~= false then return true end
  end
  if not mapID and type(mapFrame.IsShown) == "function" then
    local shownOK, shown = pcall(mapFrame.IsShown, mapFrame)
    return shownOK and shown == true
  end
  return false
end

local window
local windowBuilding = false

local function inCombat(game)
  local checker = type(game) == "table" and game.InCombatLockdown or InCombatLockdown
  if type(checker) ~= "function" then return false end
  local combatOK, combat = pcall(checker)
  return combatOK and combat == true
end

local function setWaypoint(game, mapFrame, mapAPI, location, targetDescription)
  if type(mapFrame) ~= "table" then
    return false, "The Blizzard World Map frame is unavailable."
  end
  if inCombat(game) then
    return false, "The World Map cannot be switched by the addon during combat."
  end
  local selected = forceWorldMap(game, mapFrame, mapAPI, location.mapID)
  if selected == "pending" then
    return false, "The World Map must be opened with the controller before placing a waypoint."
  elseif not selected then
    return false, "Could not open the map for this " .. targetDescription .. "."
  end

  local mapPoint = type(game) == "table" and game.UiMapPoint or UiMapPoint
  local superTrack = type(game) == "table" and game.C_SuperTrack or C_SuperTrack
  if type(mapAPI) ~= "table" or type(mapAPI.SetUserWaypoint) ~= "function"
    or type(mapPoint) ~= "table" or type(mapPoint.CreateFromCoordinates) ~= "function" then
    return false, "Opened the Blizzard World Map, but the waypoint API is unavailable."
  end
  if type(mapAPI.CanSetUserWaypointOnMap) == "function" then
    local allowedOK, allowed = pcall(mapAPI.CanSetUserWaypointOnMap, location.mapID)
    if not allowedOK then
      return false, "Could not check whether the Blizzard map accepts a waypoint."
    elseif allowed ~= true then
      return false, "The Blizzard map does not allow a waypoint on this map."
    end
  end

  local pointOK, point = pcall(mapPoint.CreateFromCoordinates,
    location.mapID, location.x, location.y)
  if not pointOK or not point then
    return false, "The client could not create a waypoint for this " .. targetDescription .. "."
  end
  local waypointOK, waypointResult = pcall(mapAPI.SetUserWaypoint, point)
  if not waypointOK or waypointResult == false then
    return false, "The client could not place a waypoint for this " .. targetDescription .. "."
  end
  if type(superTrack) == "table"
    and type(superTrack.SetSuperTrackedUserWaypoint) == "function" then
    local trackedOK, trackedResult =
      pcall(superTrack.SetSuperTrackedUserWaypoint, true)
    if not trackedOK or trackedResult == false then
      return true, "Waypoint placed, but user-waypoint tracking could not be enabled."
    end
  end
  return true
end

function Explorer.ShowOnMap(nodeID)
  local game = wow()
  local mapFrame = type(game) == "table" and game.WorldMapFrame or WorldMapFrame
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapFrame) ~= "table" then
    return false, "The Blizzard World Map frame is unavailable."
  end
  if inCombat(game) then
    return false, "The World Map cannot be switched by the addon during combat."
  end

  local currentMapID
  if type(mapFrame.IsShown) == "function" and type(mapFrame.GetMapID) == "function" then
    local currentOK, shown = pcall(mapFrame.IsShown, mapFrame)
    if currentOK and shown then
      local mapOK, mapID = pcall(mapFrame.GetMapID, mapFrame)
      if mapOK then currentMapID = mapID end
    end
  end
  if not currentMapID and type(mapAPI) == "table"
    and type(mapAPI.GetBestMapForUnit) == "function" then
    local mapOK, mapID = pcall(mapAPI.GetBestMapForUnit, "player")
    if mapOK then currentMapID = mapID end
  end
  local opened = forceWorldMap(game, mapFrame, mapAPI, currentMapID)
  if opened == "pending" then
    return false, "Open the World Map with the controller, then click Map again."
  elseif not opened then
    return false, "Could not open the Blizzard World Map."
  end

  local flightState = ToDo.FlightPathKnowledge
  if type(flightState) ~= "table" or type(flightState.FindMapLocation) ~= "function" then
    return false, "Opened the Blizzard World Map, but taxi-node lookup is unavailable."
  end
  local location, locationError = flightState.FindMapLocation(nodeID)
  if not location then
    return false, "Opened the Blizzard World Map, but " .. tostring(locationError)
  end
  if location.source == "MapWise" then
    ToDo.LogDiagnostic("Task Explorer map coordinates",
      "Using MapWise's flight-master location for taxi node " .. tostring(nodeID) .. ".")
  end

  local placed, placeError =
    setWaypoint(game, mapFrame, mapAPI, location, "taxi node")
  if not placed and placeError and not placeError:find("World Map", 1, true) then
    return false, "Opened the Blizzard World Map, but " .. placeError
  end
  return placed, placeError
end

function Explorer.ShowPointOnMap(mapID, x, y)
  local location = validMapPoint({ mapID = mapID, x = x, y = y })
  if not location then
    return false, "The quest location has invalid map coordinates."
  end
  local game = wow()
  local mapFrame = type(game) == "table" and game.WorldMapFrame or WorldMapFrame
  local mapAPI = type(game) == "table" and game.C_Map or C_Map
  return setWaypoint(game, mapFrame, mapAPI, location, "quest location")
end

local function logAPIProbe(message)
  if type(ToDo.LogDiagnostic) ~= "function" then
    return false, "The ToDoTracker Log is unavailable."
  end
  local logged = ToDo.LogDiagnostic("Task Explorer API probe", message)
  if logged == false then return false, "The ToDoTracker Log could not save the probe." end
  return true
end

local function resolvedMapChain(game)
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) ~= "table" or type(catalog.ResolveCurrentMapRoot) ~= "function" then
    return nil, "The current-map resolver is unavailable."
  end
  local callOK, result, reason = pcall(catalog.ResolveCurrentMapRoot, game)
  if not callOK then return nil, "Map hierarchy lookup raised an error: " .. tostring(result) end
  if type(result) ~= "table" then
    return nil, tostring(reason or "The current UI map could not be resolved.")
  end
  return result
end

local function probeStatus(message)
  if window and window.status then window.status:SetText(message) end
end

local function probeMapIDs(result)
  local mapIDs, seen = {}, {}
  local function add(mapID)
    mapID = tonumber(mapID)
    if mapID and mapID > 0 and not seen[mapID] then
      seen[mapID] = true
      mapIDs[#mapIDs + 1] = mapID
    end
  end
  for _, map in ipairs(type(result.chain) == "table" and result.chain or {}) do
    add(map.mapID)
  end
  add(result.startMapID)
  add(result.rootMapID)
  return mapIDs
end

function Explorer.ProbeMapHierarchy()
  local game = wow()
  local result, reason = resolvedMapChain(game)
  if not result then
    logAPIProbe("Map hierarchy probe failed: " .. tostring(reason))
    probeStatus("Map hierarchy probe failed; see ToDoTracker Log.")
    return false, reason
  end

  local logged, logError = logAPIProbe(string.format(
    "Map hierarchy: start=%s source=%s root=%s complete=%s levels=%d.",
    tostring(result.startMapID), tostring(result.startMapSource or "unknown"),
    tostring(result.rootMapID), tostring(result.complete == true), #result.chain))
  if not logged then
    probeStatus(tostring(logError))
    return false, logError
  end
  for depth, map in ipairs(result.chain) do
    logAPIProbe(string.format(
      "C_Map.GetMapInfo depth=%d mapID=%s name=%s mapType=%s parentMapID=%s.",
      depth, tostring(map.mapID), tostring(map.name or "unavailable"),
      tostring(map.mapType or "unavailable"), tostring(map.parentMapID)))
  end
  if result.error then logAPIProbe("Map hierarchy note: " .. tostring(result.error)) end
  probeStatus("Map chain logged to ToDoTracker Log; candidate root "
    .. tostring(result.rootMapID) .. ".")
  return result.complete == true, result
end

function Explorer.ProbeMapChildren()
  local game = wow()
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapAPI) ~= "table" or type(mapAPI.GetMapChildrenInfo) ~= "function" then
    local reason = "C_Map.GetMapChildrenInfo is unavailable."
    logAPIProbe(reason)
    probeStatus(reason)
    return false, reason
  end
  local result, reason = resolvedMapChain(game)
  if not result then
    logAPIProbe("Map-children probe failed: " .. tostring(reason))
    probeStatus("Map-children probe failed; see ToDoTracker Log.")
    return false, reason
  end

  local mapIDs = { result.startMapID }
  if result.rootMapID ~= result.startMapID then
    mapIDs[#mapIDs + 1] = result.rootMapID
  end
  for _, mapID in ipairs(mapIDs) do
    if mapID then
      local callOK, children = pcall(mapAPI.GetMapChildrenInfo, mapID)
      if not callOK then
        logAPIProbe("C_Map.GetMapChildrenInfo(" .. tostring(mapID)
          .. ") failed: " .. tostring(children))
      elseif type(children) ~= "table" then
        logAPIProbe("C_Map.GetMapChildrenInfo(" .. tostring(mapID)
          .. ") returned " .. type(children) .. ".")
      else
        logAPIProbe("C_Map.GetMapChildrenInfo(" .. tostring(mapID)
          .. ") returned " .. tostring(#children) .. " children.")
        for index, child in ipairs(children) do
          if type(child) == "table" then
            logAPIProbe(string.format(
              "Child map parent=%s index=%d mapID=%s name=%s mapType=%s.",
              tostring(mapID), index, tostring(child.mapID),
              tostring(child.name or "unavailable"), tostring(child.mapType or "unavailable")))
          end
        end
      end
    end
  end
  probeStatus("Map children logged to ToDoTracker Log.")
  return true, result
end

function Explorer.ProbeTaxiNodes()
  local game = wow()
  local taxiAPI = type(game) == "table" and game.C_TaxiMap
  if type(taxiAPI) ~= "table" or type(taxiAPI.GetTaxiNodesForMap) ~= "function" then
    local reason = "C_TaxiMap.GetTaxiNodesForMap is unavailable."
    logAPIProbe(reason)
    probeStatus(reason)
    return false, reason
  end

  local flightState = ToDo.FlightPathKnowledge
  if type(flightState) == "table"
    and type(flightState.EnsureSharedMapVectors) == "function" then
    local vectorOK, vectorError = pcall(flightState.EnsureSharedMapVectors, game)
    if not vectorOK then logAPIProbe("Vector dependency check failed: " .. tostring(vectorError)) end
  end
  local result, reason = resolvedMapChain(game)
  if not result then
    logAPIProbe("Taxi-node probe failed: " .. tostring(reason))
    probeStatus("Taxi-node probe failed; see ToDoTracker Log.")
    return false, reason
  end

  local mapIDs = probeMapIDs(result)
  logAPIProbe("Taxi-node probe: C_TaxiMap.GetTaxiNodesForMap across current-to-root maps "
    .. table.concat(mapIDs, ",") .. ".")
  local sampled = 0
  for _, mapID in ipairs(mapIDs) do
    local callOK, nodes = pcall(taxiAPI.GetTaxiNodesForMap, mapID)
    if not callOK then
      logAPIProbe("C_TaxiMap.GetTaxiNodesForMap(" .. tostring(mapID)
        .. ") failed: " .. tostring(nodes))
    elseif type(nodes) ~= "table" then
      logAPIProbe("C_TaxiMap.GetTaxiNodesForMap(" .. tostring(mapID)
        .. ") returned " .. type(nodes) .. ".")
    else
      logAPIProbe("C_TaxiMap.GetTaxiNodesForMap(" .. tostring(mapID)
        .. ") returned " .. tostring(#nodes) .. " rows.")
      local loggedForMap = 0
      for index, node in ipairs(nodes) do
        if index <= 20 and sampled < 60 and type(node) == "table" then
          local x, y = nil, nil
          local position = node.position
          if type(position) == "table" then
            x, y = tonumber(position.x), tonumber(position.y)
            if (not x or not y) and type(position.GetXY) == "function" then
              local positionOK, vectorX, vectorY = pcall(position.GetXY, position)
              if positionOK then x, y = tonumber(vectorX), tonumber(vectorY) end
            end
          end
          logAPIProbe(string.format(
            "Taxi map=%s row=%d nodeID=%s name=%s undiscovered=%s faction=%s position=%s atlas=%s transition=%s.",
            tostring(mapID), index, tostring(node.nodeID),
            tostring(node.name or "unavailable"), tostring(node.isUndiscovered),
            tostring(node.faction or "unavailable"),
            x and y and string.format("%.4f,%.4f", x, y) or "unavailable",
            tostring(node.atlasName or "unavailable"),
            tostring(node.isMapLayerTransition == true)))
          sampled = sampled + 1
          loggedForMap = loggedForMap + 1
        end
      end
      if #nodes > loggedForMap then
        logAPIProbe("Taxi map=" .. tostring(mapID) .. " omitted "
          .. tostring(#nodes - loggedForMap) .. " additional rows.")
      end
    end
  end
  probeStatus("Taxi API results logged to ToDoTracker Log ("
    .. tostring(sampled) .. " rows sampled).")
  return true, result
end

local function reportMapAction(nodeID)
  ToDo.LogDiagnostic("Task Explorer map click",
    "Handler fired for taxi node " .. tostring(nodeID) .. ".")
  local callOK, opened, message = pcall(Explorer.ShowOnMap, nodeID)
  local shouldLogFailure = not callOK or not opened or message ~= nil
  if not callOK then
    message = "Map action raised an error: " .. tostring(opened)
  elseif opened and not message then
    message = "Opened the Blizzard map for taxi node " .. tostring(nodeID) .. "."
  elseif not opened then
    message = message or "Could not open the Blizzard map."
  end
  if shouldLogFailure then
    ToDo.LogDiagnostic("Task Explorer map action", tostring(message))
  end
  if window and window.status then
    window.status:SetText("Map action: " .. tostring(message))
  end
end

local TAB_COLUMNS = {
  flight = {
    { key = "taskID", label = "Planner task ID", width = 180 },
    { key = "quest", label = "Task", width = 230 },
    { key = "taskKind", label = "Kind", width = 85 },
    { key = "statusText", label = "Status", width = 150 },
    { key = "location", label = "Location", width = 220 },
    { key = "progress", label = "Progress", width = 75 },
    { key = "level", label = "Level", width = 80 },
    { key = "requirements", label = "Requires", width = 140 },
    { key = "plannerDetails", label = "Notes", width = 240 },
    { label = "Map", action = "showMap", width = 55 },
  },
  quests = {
    { key = "taskID", label = "Planner task ID", width = 180 },
    { key = "quest", label = "Task", width = 230 },
    { key = "taskKind", label = "Kind", width = 125 },
    { key = "statusText", label = "Status", width = 150 },
    { key = "location", label = "Location", width = 220 },
    { key = "progress", label = "Progress", width = 75 },
    { key = "level", label = "Level", width = 80 },
    { key = "requirements", label = "Requires", width = 140 },
    { key = "plannerDetails", label = "Notes", width = 240 },
  },
  abandon = {
    { key = "quest", label = "Quest to abandon", width = 220 },
    { key = "statusText", label = "Eligibility", width = 150 },
    { key = "location", label = "Nearby pickup/work", width = 330 },
    { key = "taskKind", label = "Action", width = 100 },
    { key = "plannerDetails", label = "Details", width = 270 },
  },
  skills = {
    { key = "taskID", label = "Planner task ID", width = 180 },
    { key = "quest", label = "Task", width = 230 },
    { key = "taskKind", label = "Kind", width = 85 },
    { key = "statusText", label = "Status", width = 150 },
    { key = "location", label = "Location", width = 220 },
    { key = "progress", label = "Progress", width = 75 },
    { key = "level", label = "Level", width = 80 },
    { key = "requirements", label = "Requires", width = 140 },
    { key = "plannerDetails", label = "Notes", width = 240 },
  },
  shopping = {
    { key = "itemName", label = "Recipe item", width = 270 },
    { key = "progress", label = "Needed", width = 85 },
    { key = "requirements", label = "For recipe", width = 300 },
    { key = "location", label = "Source", width = 150 },
    { key = "plannerDetails", label = "Notes", width = 300 },
  },
  recipes = {
    { key = "recipeName", label = "Recipe", width = 250 },
    { key = "professionName", label = "Profession", width = 150 },
    { key = "skillText", label = "Skill / required", width = 155 },
    { key = "statusText", label = "Goal", width = 150 },
    { action = "toggleRecipeGoal", label = "Selection", width = 100 },
  },
}

local function filterQuestRows(rows, query)
  local search = tostring(query or ""):lower():match("^%s*(.-)%s*$")
  if search == "" then return rows end

  local filtered = {}
  for _, row in ipairs(type(rows) == "table" and rows or {}) do
    local searchable = table.concat({
      tostring(row.taskID or ""),
      tostring(row.questID or ""),
      tostring(row.quest or ""),
      tostring(row.taskKind or ""),
      tostring(row.questLevel or ""),
      tostring(row.statusText or ""),
      tostring(row.location or ""),
      tostring(row.xpText or ""),
      tostring(row.plannerDetails or ""),
    }, " "):lower()
    if searchable:find(search, 1, true) then
      filtered[#filtered + 1] = row
    end
  end
  return filtered
end

Explorer.FilterQuestRows = filterQuestRows

local activeTab = "quests"
local rowFrames = {}
local auxiliaryWindows = {}
local renderAuxiliaryWindows
local function hasVisibleAuxiliaryWindow()
  for _, auxiliary in pairs(auxiliaryWindows) do
    if auxiliary:IsShown() then return true end
  end
  return false
end
local blacklistWindow
local showBlacklist
local ROW_HEIGHT = 42
local ZONE_PREP_TASK_HEIGHT = 22
local ZONE_PREP_TASK_GAP = 2
local ZONE_PREP_GROUP_HEIGHT = 18
local ZONE_PREP_GROUP_GAP = 2
local ZONE_PREP_ZONE_HEADER_HEIGHT = 54
local ZONE_PREP_ZONE_GAP = 6
local ZONE_PREP_SECTION_HEIGHT = 22
local ZONE_PREP_SECTION_GAP = 3
-- Standard task lists virtualize ten rows; Zone Guide binds visible compact rows.
local MAX_VISIBLE_ROWS = 10
local FALLBACK_VIEW_HEIGHT = 800
local visibleList = { rows = {} }
local plannerRows, plannerInputSnapshot, lastWarning, lastError, lastErrorLogged,
  lastRefreshedAt
-- Snapshot whose rows are built when the hidden explorer is next drawn.
local pendingRowsSnapshot
local plannerSnapshotDirty = false
local plannerSnapshotDirtyReason
local plannerSnapshotLoading = false
local plannerSnapshotLoadProgress
local plannerSnapshotLoadGeneration = 0
local lastFlightError, lastFlightErrorLogged
local questSearchText = ""
local staticZoneQuestLevelCatalog
local render, loadPlannerTasks, createWindow, startRoutePlan

local function logLoadError(source, detail)
  if type(ToDo.LogDiagnostic) ~= "function" then return false end
  return ToDo.LogDiagnostic(source, tostring(detail)) ~= false
end

local function hasVisibleZoneGuide()
  local frame = auxiliaryWindows.zonePrep
  return frame ~= nil and frame:IsShown()
end

function Explorer.AddQuestPlanToZoneLevelIndex(
    index, questID, questLevel, plan, itemSourcePoints)
  questID, questLevel = tonumber(questID), tonumber(questLevel)
  if type(index) ~= "table" or not questID or questID <= 0
    or questID ~= math.floor(questID) or not finiteNumber(questLevel)
    or questLevel <= 0 or type(plan) ~= "table" then
    return 0
  end

  local addedZones = {}
  local function addPoint(point)
    if type(point) ~= "table" then return end
    if type(point.point) == "table" then point = point.point end
    local rawZone = point.mapID or point.zone
    local numericZone = tonumber(rawZone)
    local zoneID
    if finiteNumber(numericZone) and numericZone >= 0
      and numericZone == math.floor(numericZone) then
      zoneID = tostring(numericZone)
    elseif type(rawZone) == "string" and rawZone ~= "" then
      zoneID = "name:" .. rawZone
    end
    if not zoneID then return end

    local zoneLevels = index[zoneID]
    if not zoneLevels then
      zoneLevels = {}
      index[zoneID] = zoneLevels
    end
    if zoneLevels[questID] == nil then
      zoneLevels[questID] = questLevel
      addedZones[zoneID] = true
    end
  end
  local function addPoints(points)
    for _, point in ipairs(type(points) == "table" and points or {}) do
      addPoint(point)
    end
  end
  local function addLocations(locations)
    for _, location in ipairs(type(locations) == "table" and locations or {}) do
      if type(location) == "table" then
        addPoints(location.positions)
        addPoints(location.points)
        addPoint(location.point)
      end
    end
  end

  addLocations(plan.starts)
  addLocations(plan.turnIns)
  for _, goal in ipairs(type(plan.goals) == "table" and plan.goals or {}) do
    if type(goal) == "table" then
      addPoints(goal.points)
      addPoints(goal.extraObjectivePoints)
    end
  end
  addPoints(plan.extraObjectivePoints)
  addPoints(itemSourcePoints)
  for _, locations in pairs(
      type(plan.extraObjectiveLocationsByIndex) == "table"
        and plan.extraObjectiveLocationsByIndex or {}) do
    addPoints(locations)
  end

  local count = 0
  for _ in pairs(addedZones) do count = count + 1 end
  return count
end

local function staticZoneQuestLevelData()
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) ~= "table"
    or type(catalog.GetQuestAvailabilityProvider) ~= "function"
    or type(catalog.GetQuestTaskData) ~= "function" then
    return nil, "unavailable", "Static Questie quest data is unavailable."
  end

  local providerOK, provider = pcall(catalog.GetQuestAvailabilityProvider)
  if not providerOK or type(provider) ~= "table"
    or type(provider.GetQuestIDs) ~= "function"
    or type(provider.GetQuest) ~= "function" then
    local reason = providerOK and "The Questie quest provider is incomplete."
      or tostring(provider)
    return nil, "unavailable", "Static Questie quest data unavailable: " .. reason
  end

  local polestarReady = type(ToDo.PolestarSources) == "table"
    and type(ToDo.PolestarSources.IsReady) == "function"
    and ToDo.PolestarSources.IsReady() == true
  local state = staticZoneQuestLevelCatalog
  if not state or state.provider ~= provider
    or state.polestarReady ~= polestarReady then
    if state and state.job then state.job.completed = true end
    state = {
      provider = provider,
      polestarReady = polestarReady,
    }
    staticZoneQuestLevelCatalog = state
  end

  if state.index then
    return state.index, "ready", state.detail
  end
  if state.error then
    return nil, "unavailable", state.error
  end
  if state.job then
    local progress = state.processed and state.total and state.total > 0
      and string.format(" (%d/%d quests)", state.processed, state.total) or ""
    return nil, "loading", "Loading static Questie levels" .. progress .. "."
  end

  local idsOK, questIDs = pcall(provider.GetQuestIDs, provider)
  if not idsOK or type(questIDs) ~= "table" then
    local reason = idsOK and "The Questie quest ID list is unavailable."
      or tostring(questIDs)
    state.error = "Static Questie quest data unavailable: " .. reason
    logLoadError("Zone Guide static quest-level catalog", state.error)
    return nil, "unavailable", state.error
  end

  local workerJob = { processed = 0, total = #questIDs }
  state.job = workerJob
  local worker = coroutine.create(function()
    local index = {}
    local counts = { mapped = 0, skipped = 0, sourceErrors = 0 }
    local itemSourceCache = {}
    for questIndex, questID in ipairs(questIDs) do
      local recordOK, quest = pcall(provider.GetQuest, provider, questID)
      local questLevel = recordOK and type(quest) == "table"
        and (tonumber(quest.questLevel) or tonumber(quest.level))
      if not recordOK or type(quest) ~= "table" then
        counts.skipped = counts.skipped + 1
      elseif finiteNumber(questLevel) and questLevel > 0 then
        local planOK, plan = pcall(catalog.GetQuestTaskData, questID)
        if planOK and type(plan) == "table" then
          local itemSourcePoints = {}
          for _, goal in ipairs(type(plan.goals) == "table" and plan.goals or {}) do
            local itemID = type(goal) == "table"
              and (goal.kind == "item" and tonumber(goal.id)
                or goal.kind == "spell" and tonumber(goal.itemID))
            if itemID then
              local itemSources = itemSourceCache[itemID]
              if itemSources == nil then
                local sources = ToDo.QuestieSources
                if type(sources) == "table"
                  and type(sources.ItemObjectiveSources) == "function" then
                  local sourceOK, resolved, sourceError =
                    pcall(sources.ItemObjectiveSources, nil, itemID, nil,
                      { "farming", "vendor" })
                  if sourceOK and type(resolved) == "table" then
                    itemSources = resolved
                  else
                    itemSources = false
                    counts.sourceErrors = counts.sourceErrors + 1
                    counts.sourceErrorDetail = counts.sourceErrorDetail
                      or tostring(sourceOK and sourceError or resolved
                        or "Questie item-source data was unavailable.")
                  end
                else
                  itemSources = false
                  counts.sourceErrors = counts.sourceErrors + 1
                  counts.sourceErrorDetail = counts.sourceErrorDetail
                    or "Questie item-source resolver is unavailable."
                end
                itemSourceCache[itemID] = itemSources
              end
              if type(itemSources) == "table" then
                for _, field in ipairs({
                    "farmingPoints", "questieMobDropPoints",
                    "questieObjectDropPoints", "vendorPoints",
                  }) do
                  for _, point in ipairs(itemSources[field] or {}) do
                    itemSourcePoints[#itemSourcePoints + 1] = point
                  end
                end
              end
            end
          end
          if Explorer.AddQuestPlanToZoneLevelIndex(
              index, questID, questLevel, plan, itemSourcePoints) > 0 then
            counts.mapped = counts.mapped + 1
          else
            counts.skipped = counts.skipped + 1
          end
        else
          counts.skipped = counts.skipped + 1
        end
      else
        counts.skipped = counts.skipped + 1
      end
      workerJob.processed = questIndex
      if questIndex % 20 == 0 then coroutine.yield() end
    end
    return index, counts
  end)

  local runner = ToDo.TaskListEstimates
  if type(runner) ~= "table" or type(runner.Run) ~= "function" then
    state.job = nil
    state.error = "Static Questie quest data cannot be built asynchronously."
    logLoadError("Zone Guide static quest-level catalog", state.error)
    return nil, "unavailable", state.error
  end
  local started, startError = runner.Run(workerJob, worker, function(index, counts)
    if staticZoneQuestLevelCatalog ~= state then return end
    state.job = nil
    state.index = type(index) == "table" and index or {}
    counts = type(counts) == "table" and counts or {}
    state.detail = string.format(
      "Static Questie levels (all identities): %d mapped, %d skipped; %d item-source errors.",
      tonumber(counts.mapped) or 0, tonumber(counts.skipped) or 0,
      tonumber(counts.sourceErrors) or 0)
    if tonumber(counts.sourceErrors) and counts.sourceErrors > 0 then
      logLoadError("Zone Guide static item sources",
        tostring(counts.sourceErrorDetail or "Some item-source lookups failed.")
          .. " Failed lookups: " .. tostring(counts.sourceErrors))
    end
    if hasVisibleZoneGuide() and plannerInputSnapshot then
      Explorer.UsePlannerInputSnapshot(plannerInputSnapshot)
    end
  end, function(reason)
    if staticZoneQuestLevelCatalog ~= state then return end
    state.job = nil
    state.error = "Static Questie quest-level catalog failed: " .. tostring(reason)
    logLoadError("Zone Guide static quest-level catalog", state.error)
    if hasVisibleZoneGuide() and plannerInputSnapshot then
      Explorer.UsePlannerInputSnapshot(plannerInputSnapshot)
    elseif renderAuxiliaryWindows then
      renderAuxiliaryWindows()
    end
  end, "Zone Guide static quest levels")
  if started ~= true then
    state.job = nil
    state.error = "Static Questie quest-level catalog could not start: "
      .. tostring(startError or "unknown error")
    logLoadError("Zone Guide static quest-level catalog", state.error)
    return nil, "unavailable", state.error
  end
  return nil, "loading", "Loading static Questie levels."
end

Explorer.GetStaticZoneQuestLevelData = staticZoneQuestLevelData

local function loadErrorStatus(subject, logged)
  if logged then
    return "Could not load " .. subject .. ". See /todotracker log."
  end
  return "Could not load " .. subject .. "; diagnostic logging is unavailable."
end

local function colorText(fontString, color)
  fontString:SetTextColor(color[1], color[2], color[3])
end

local function createBackdrop(frame)
  if type(BackdropTemplateMixin) == "table" and type(frame.SetBackdrop) == "function" then
    frame:SetBackdrop({
      bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 14,
      insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    frame:SetBackdropColor(0.035, 0.045, 0.06, 0.96)
    frame:SetBackdropBorderColor(0.3, 0.52, 0.52, 0.95)
  else
    frame.bg = frame:CreateTexture(nil, "BACKGROUND")
    frame.bg:SetAllPoints()
    frame.bg:SetColorTexture(0.035, 0.045, 0.06, 0.96)
  end
end

local function columnValue(column, row)
  if type(column.value) == "function" then
    return stringValue(column.value(row))
  end
  local value = row[column.key]
  return Flight.StatusLabels[value] or stringValue(value)
end

local function layoutColumns(columns, targetWindow)
  local baseWidth, gap = 0, 4
  for _, column in ipairs(columns) do baseWidth = baseWidth + column.width end
  targetWindow = targetWindow or window
  local available = tonumber(targetWindow.content:GetWidth()) or 0
  if available <= 0 and targetWindow.scroll then
    available = tonumber(targetWindow.scroll:GetWidth()) or 0
  end
  if available <= 0 then available = math.max(1, targetWindow:GetWidth() - 48) end
  local usable = math.max(1, available - 16 - gap * (#columns - 1))
  local scale = usable / baseWidth
  local result, offset = {}, 8
  for index, column in ipairs(columns) do
    local width = math.max(32, math.floor(column.width * scale))
    result[index] = { offset = offset, width = width }
    offset = offset + width + gap
  end
  return result
end

local function updateColumnHeaders(columns, layout, targetWindow)
  targetWindow = targetWindow or window
  for index, label in ipairs(targetWindow.columnLabels) do
    local column = columns[index]
    local placement = layout[index]
    if column then
      label:ClearAllPoints()
      label:SetPoint("TOPLEFT", targetWindow.columnHeader, "TOPLEFT", placement.offset, -2)
      label:SetWidth(placement.width)
      label:SetText(column.label)
      label:Show()
    else
      label:Hide()
    end
  end
  for index = #window.columnLabels + 1, #columns do
    local column = columns[index]
    local placement = layout[index]
    local label = targetWindow.columnHeader:CreateFontString(
      nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", targetWindow.columnHeader, "TOPLEFT", placement.offset, -2)
    label:SetWidth(placement.width)
    label:SetText(column.label)
    colorText(label, { 0.45, 0.9, 0.8 })
    targetWindow.columnLabels[index] = label
  end
end

local function updateTabs()
  if not window then return end
  for _, tabID in ipairs(TAB_ORDER) do
    local button = window.tabs[tabID]
    if button then
      button:SetShown(true)
      colorText(button.label, tabID == activeTab
        and { 0.45, 0.9, 0.8 } or { 0.82, 0.85, 0.88 })
    end
  end
end

local function isRouteTab()
  return activeTab == "route"
end

local function currentTargetGoalOptions()
  local routeAnalysis = ToDo.RouteAnalysis
  if type(routeAnalysis) == "table"
    and type(routeAnalysis.GetTargetGoalOptions) == "function" then
    local options = routeAnalysis.GetTargetGoalOptions()
    if type(options) == "table" then return options end
  end
  return {
    planTarget = { mode = ToDo.PlanTarget.ALL_TASKS, level = ToDo.PlanTarget.DEFAULT_LEVEL },
    routeZoneScope = "all",
    constraints = {
      planningHorizonLevels = 0,
      minimumQuestXPPercent = 0,
      applyQuestFiltersToQuestLog = false,
    },
  }
end

local function routeZoneScopeModes(selected)
  selected = ToDo.RouteSettings.NormalizeRouteZoneScope(selected)
  local modes = { { id = "all", label = "All zones" } }
  local seen = { all = true }
  local zones = type(plannerRows) == "table" and plannerRows.zonePrepZones or {}
  for _, zone in ipairs(zones) do
    local zoneID = type(zone) == "table"
      and ToDo.RouteSettings.NormalizeRouteZoneScope(zone.id) or "all"
    if zoneID ~= "all" and not seen[zoneID] then
      local label = type(zone.name) == "string" and zone.name ~= ""
        and zone.name or zoneID
      modes[#modes + 1] = { id = zoneID, label = label }
      seen[zoneID] = true
    end
  end
  if selected ~= "all" and not seen[selected] then
    local routeAnalysis = ToDo.RouteAnalysis
    local mapID = tonumber(selected)
    local label = mapID and type(routeAnalysis) == "table"
      and type(routeAnalysis.TaskZoneName) == "function"
      and routeAnalysis.TaskZoneName({ zone = mapID }) or nil
    modes[#modes + 1] = {
      id = selected,
      label = type(label) == "string" and label ~= ""
        and (label .. " (saved)") or ("Saved zone: " .. selected),
    }
  end
  return modes
end

local function updateRouteBuildProgress()
  if not window or not window.routeBuildProgressHeading then return end
  local routeAnalysis = ToDo.RouteAnalysis
  local buildState = type(routeAnalysis) == "table"
    and type(routeAnalysis.GetBuildState) == "function"
    and routeAnalysis.GetBuildState() or {}
  local progress = ToDo.RouteProgress
  local stages = type(progress) == "table"
    and type(progress.StageRows) == "function" and progress.StageRows() or nil
  local status = type(progress) == "table"
    and type(progress.GetBuildStatus) == "function"
    and progress.GetBuildStatus() or ""
  local rows = stages or {}
  local visible = isRouteTab()
    and (buildState.active == true or #rows > 0 or status ~= "")
  window.routeBuildProgressHeading:SetShown(visible)
  window.routeBuildProgressStatus:SetShown(visible)
  if visible then
    local heading = buildState.paused and "ROUTE BUILD PAUSED"
      or buildState.active and "ROUTE BUILD PROGRESS" or "ROUTE BUILD STATUS"
    window.routeBuildProgressHeading:SetText(heading)
    window.routeBuildProgressStatus:SetText(
      status ~= "" and status or "Preparing the route build...")
  end
  for index, rowText in ipairs(window.routeBuildStageRows) do
    local stage = rows[index]
    if visible and stage then
      local text = stage.label
      if stage.detail and stage.detail ~= "" then
        text = text .. " · " .. stage.detail
      end
      text = text .. " · " .. tostring(stage.status)
      if stage.time then text = text .. " · " .. stage.time end
      rowText:SetText(text)
      colorText(rowText, stage.done and { 0.55, 0.78, 0.63 }
        or stage.status == "waiting" and { 0.7, 0.75, 0.8 }
        or { 0.45, 0.9, 0.8 })
      rowText:Show()
    else
      rowText:Hide()
    end
  end
end

local function reloadActiveTaskList()
  if ToDo._taskListMode ~= true or type(ToDo.LoadTaskList) ~= "function" then
    return
  end
  local routeAnalysis = ToDo.RouteAnalysis
  local buildState = type(routeAnalysis) == "table"
    and type(routeAnalysis.GetBuildState) == "function"
    and routeAnalysis.GetBuildState() or {}
  if buildState.active then return end
  local loaded, reason = ToDo.LoadTaskList()
  if loaded == false and reason ~= "Tasks are already loading." then
    window.status:SetText("Task settings changed; reload failed. "
      .. tostring(reason or ""))
  end
end

local function markTaskInputOptionsChanged(reason)
  local changed, changeError = reason()
  if changed == nil then
    window.status:SetText(tostring(changeError or "Could not update planning options."))
    return false
  end
  if changed then
    Explorer.MarkPlannerInputsDirty(
      "Planning options changed. Build a plan from the Route tab to apply them.")
    reloadActiveTaskList()
  end
  render()
  return true
end

local function updateTargetOptions()
  if not window then return false end
  local settingsPage = activeTab == "general" or activeTab == "nav"
    or activeTab == "debug"
  local taskPage = not isRouteTab() and not settingsPage
  local questPage = activeTab == "quests"
  local options = currentTargetGoalOptions()
  local target = ToDo.PlanTarget.Normalize(options.planTarget)
  local constraints = ToDo.RouteConstraints.Normalize(options.constraints)
  local levelMode = target.mode == ToDo.PlanTarget.REACH_LEVEL
  local function setSliderTitle(slider, fallback, text)
    local title = slider.Text
    if (type(title) == "table" or type(title) == "userdata")
      and type(title.SetText) == "function" then
      title:SetText(text)
      fallback:Hide()
    else
      fallback:SetText(text)
      fallback:Show()
    end
  end
  local function setSliderEndLabel(slider, name, text)
    local label = slider[name]
    if (type(label) == "table" or type(label) == "userdata")
      and type(label.SetText) == "function" then
      label:SetText(text)
    end
  end
  window.allTasksRadio:SetChecked(not levelMode)
  window.reachLevelRadio:SetChecked(levelMode)
  if not window.targetLevelInput:HasFocus() then
    window.targetLevelInput:SetText(tostring(target.level))
  end
  window.horizonSlider:SetValue(constraints.planningHorizonLevels)
  local xpPercent = constraints.minimumQuestXPPercent
  local xpIndex = 1
  for index, percent in ipairs(ToDo.RouteConstraints.MinimumQuestXPPercentages) do
    if percent == xpPercent then xpIndex = index end
  end
  window.questXPFilterSlider:SetValue(xpIndex)
  window.questLogFilterCheck:SetChecked(
    constraints.applyQuestFiltersToQuestLog == true)
  local xpLabel =
    xpPercent == 0 and "Minimum quest XP rate: All"
      or "Minimum quest XP rate: " .. tostring(xpPercent) .. "%"
  setSliderTitle(window.horizonSlider, window.horizonLabel,
    "Levels above player: " .. tostring(constraints.planningHorizonLevels))
  setSliderTitle(window.questXPFilterSlider, window.questXPFilterLabel, xpLabel)
  window.targetDescription:SetText(
    "This goal uses loaded tasks. Quest sources and eligibility filters on Quests control that pool.")
  setSliderEndLabel(window.horizonSlider, "Low", "-5")
  setSliderEndLabel(window.horizonSlider, "High", "+5")
  setSliderEndLabel(window.questXPFilterSlider, "Low", "All")
  setSliderEndLabel(window.questXPFilterSlider, "High", "100%")
  if plannerSnapshotLoading then
    window.allTasksRadio:Disable()
    window.reachLevelRadio:Disable()
  else
    window.allTasksRadio:Enable()
    window.reachLevelRadio:Enable()
  end
  if levelMode and not plannerSnapshotLoading then window.targetLevelInput:Enable()
  else window.targetLevelInput:Disable() end
  if plannerSnapshotLoading then
    window.horizonSlider:Disable()
    window.questXPFilterSlider:Disable()
    window.questLogFilterCheck:Disable()
  else
    window.horizonSlider:Enable()
    window.questXPFilterSlider:Enable()
    window.questLogFilterCheck:Enable()
  end
  local itemSources = ToDo.RouteSettings.NormalizeQuestObjectiveSources(
    options.routeQuestItemSources)
  window.itemSourceDropdown:SetSelections(itemSources)
  window.itemSourceDropdown:SetSelectionEnabled(true)
  for _, control in ipairs({
      window.allTasksRadio, window.reachLevelRadio, window.targetLevelInput,
      window.targetDescription,
    }) do
    control:SetShown(isRouteTab())
  end
  window.editHint:SetShown(questPage)
  window.routeOptionsPanel:SetShown(
    taskPage and activeTab ~= "zonePrep" and activeTab ~= "abandon")
  local questSettingsVisible = activeTab == "quests"
  window.targetDescription:ClearAllPoints()
  window.targetDescription:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 12, -124)
  window.targetDescription:SetPoint(
    "RIGHT", window.routingOptionsPanel, "RIGHT", -12, 0)
  window.editHint:ClearAllPoints()
  window.editHint:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -178)
  window.editHint:SetPoint("RIGHT", window, "RIGHT",
    questSettingsVisible and -500 or -18, 0)
  window.routeOptionsPanel:ClearAllPoints()
  window.routeOptionsPanel:SetPoint(
    "TOPLEFT", window.editHint, "BOTTOMLEFT", 0, -8)
  window.routeOptionsPanel:SetPoint("TOPRIGHT", window, "TOPRIGHT",
    questSettingsVisible and -500 or -16, 0)
  window.horizonLabel:SetShown(taskPage and questPage)
  window.horizonSlider:SetShown(taskPage and questPage)
  window.questXPFilterLabel:SetShown(taskPage and questPage)
  window.questXPFilterSlider:SetShown(taskPage and questPage)
  window.questLogFilterCheck:SetShown(taskPage and questPage)
  local function positionGroup(parent, radios, modes, x, y)
    local offset = x
    for _, mode in ipairs(modes) do
      local radio = radios[mode.id or mode.seconds]
      radio:ClearAllPoints()
      radio:SetPoint("TOPLEFT", parent, "TOPLEFT", offset, y)
      offset = offset + 22 + radio.labelWidth + 10
    end
  end
  window.itemSourceHeading:SetShown(isRouteTab())
  window.itemSourceDropdown:SetShown(isRouteTab())
  window.routeItemSourceNote:SetShown(isRouteTab())
  window.routeOptionsPanel:SetHeight(8)
  return levelMode
end

local function updateGoalFilters()
  updateTargetOptions()
  local routeAnalysis = ToDo.RouteAnalysis
  local getTimingSettings = type(routeAnalysis) == "table"
    and routeAnalysis.GetTaskListOrderingTimingSettings
  if type(getTimingSettings) == "function"
    and window.taskListOrderingWorkBudgetInput
    and window.taskListOrderingTimerDelayInput then
    local timing = getTimingSettings()
    if type(timing) == "table" then
      if not window.taskListOrderingWorkBudgetInput:HasFocus() then
        window.taskListOrderingWorkBudgetInput:SetText(
          tostring(timing.workBudgetMS))
      end
      if not window.taskListOrderingTimerDelayInput:HasFocus() then
        window.taskListOrderingTimerDelayInput:SetText(
          tostring(timing.timerDelayMS))
      end
    end
  end
  local settingsPage = activeTab == "general" or activeTab == "nav"
    or activeTab == "debug"
  local taskPage = not isRouteTab() and not settingsPage
  local flightPage = activeTab == "flight"
  local options = taskPage
    and (ToDo.GoalFilters.GetExplorerOptions(activeTab) or {}) or {}
  local perRow = activeTab == "quests" and 2 or 4
  window.filterPanel:ClearAllPoints()
  window.filterPanel:SetPoint(
    "TOPLEFT", window.routeOptionsPanel, "BOTTOMLEFT", 0, -10)
  window.filterPanel:SetPoint("TOPRIGHT", window, "TOPRIGHT",
    activeTab == "quests" and -500 or -28, 0)
  local cellWidth = math.max(150, (window.filterPanel:GetWidth() - 12) / perRow)
  local rowCount = math.max(1, math.ceil(#options / perRow))
  for index, option in ipairs(options) do
    local check = window.filterChecks[index]
    if not check then
      check = CreateFrame("CheckButton", nil, window.filterPanel, "UICheckButtonTemplate")
      check:SetSize(22, 22)
      check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      check.label:SetPoint("LEFT", check, "RIGHT", 1, 0)
      check.label:SetJustifyH("LEFT")
      check:SetScript("OnClick", function(self)
        local filterID = self.filterID
        local changed, reason =
          ToDo.GoalFilters.SetEnabled(filterID, self:GetChecked() == true)
        if changed == nil then
          self:SetChecked(ToDo.GoalFilters.IsEnabled(filterID))
          window.status:SetText(tostring(reason))
          return
        end
        if changed then
          Explorer.MarkPlannerInputsDirty(
            "Task sources changed. Reload tasks to apply the selected sources.")
          reloadActiveTaskList()
        end
      end)
      window.filterChecks[index] = check
    end
    local column = (index - 1) % perRow
    local row = math.floor((index - 1) / perRow)
    check.filterID = option.id
    check:ClearAllPoints()
    check:SetPoint("TOPLEFT", window.filterPanel, "TOPLEFT",
      column * cellWidth, -row * 24)
    check.label:SetWidth(cellWidth - 26)
    check.label:SetText(option.label)
    check:SetChecked(ToDo.GoalFilters.IsEnabled(option.id))
    check:Show()
  end
  for index = #options + 1, #window.filterChecks do
    window.filterChecks[index]:Hide()
  end

  window.filterPanel:SetHeight(rowCount * 24)
  window.filterPanel:SetShown(taskPage and not flightPage)
  window.generalSettingsPanel:SetShown(activeTab == "general")
  window.navSettingsPanel:SetShown(activeTab == "nav")
  window.debugSettingsPanel:SetShown(activeTab == "debug")
  window.questSettingsPanel:SetShown(activeTab == "quests")
  window.routeSettingsPanel:SetShown(isRouteTab())
  window.refreshButton:ClearAllPoints()
  if activeTab == "quests" then
    window.refreshButton:SetPoint("BOTTOMLEFT", window, "BOTTOMLEFT", 16, 12)
  else
    window.refreshButton:SetPoint("TOPLEFT", window.filterPanel, "BOTTOMLEFT", 0, -8)
  end
  window.sourceNote:ClearAllPoints()
  window.sourceNote:SetPoint("TOPLEFT", window.refreshButton, "BOTTOMLEFT", 0, -6)
  window.sourceNote:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.sourceNote:SetWordWrap(true)
  window.sourceNote:SetHeight(16)
  window.status:ClearAllPoints()
  if activeTab == "quests" then
    window.status:SetPoint("LEFT", window.refreshButton, "RIGHT", 8, 0)
  else
    window.status:SetPoint("TOPLEFT", window.sourceNote, "BOTTOMLEFT", 0, -4)
  end
  window.status:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.status:SetHeight(22)
  if activeTab == "quests" then
    window.questSettingsPanel:ClearAllPoints()
    window.questSettingsPanel:SetPoint(
      "TOPLEFT", window.filterPanel, "BOTTOMLEFT", 0, -10)
    window.questSettingsPanel:SetPoint(
      "TOPRIGHT", window.filterPanel, "BOTTOMRIGHT", 0, -10)
    window.questSettingsPanel:SetPoint(
      "BOTTOMLEFT", window, "BOTTOMLEFT", 16, 44)
    window.questSettingsPanel:SetPoint(
      "BOTTOMRIGHT", window, "BOTTOMRIGHT", -500, 44)
  end
  window.questSearch:ClearAllPoints()
  window.questSearch:SetPoint("TOPRIGHT", window.sourceNote, "BOTTOMRIGHT", 0, -4)
  window.questSearchLabel:ClearAllPoints()
  window.questSearchLabel:SetPoint("RIGHT", window.questSearch, "LEFT", -8, 0)
  window.columnHeader:ClearAllPoints()
  window.columnHeader:SetPoint("TOPLEFT", window.status, "BOTTOMLEFT", 0, -6)
  window.columnHeader:SetPoint("TOPRIGHT", window, "TOPRIGHT", -28, 0)
  window.scroll:ClearAllPoints()
  window.scroll:SetPoint("TOPLEFT", window.columnHeader, "BOTTOMLEFT", 0, -4)
  window.scroll:SetPoint(
    "BOTTOMRIGHT", window, "BOTTOMRIGHT", -28, 44)

  for _, button in pairs(window.probeButtons) do button:Hide() end
  window.viewBlacklistButton:SetShown(taskPage and activeTab == "quests")
  local catalog = ToDo.MasterDataCatalog
  local snapshot = type(catalog) == "table" and catalog.GetSnapshot()
  local status = type(snapshot) == "table" and snapshot.status or "notStarted"
  window.loadAllButton:SetShown(status == "notStarted")
  window.loadAllButton:SetEnabled(status ~= "loading")
  window.loadAllButton:SetText(status == "loading" and "Loading..." or "Load all")
  window.refreshButton:SetShown(taskPage and not flightPage)
  window.sourceNote:SetShown(taskPage and not flightPage)
  window.questSearch:SetShown(false)
  window.questSearchLabel:SetShown(false)
  local showTaskTable = taskPage and not flightPage and activeTab ~= "quests"
  window.columnHeader:SetShown(showTaskTable)
  window.scroll:SetShown(showTaskTable)
  window.loadAllButton:SetShown(taskPage and not flightPage and status == "notStarted")
  local routeAnalysis = ToDo.RouteAnalysis
  local buildState = type(routeAnalysis) == "table"
    and type(routeAnalysis.GetBuildState) == "function"
    and routeAnalysis.GetBuildState() or {}
  window.buildRouteButton:SetShown(isRouteTab())
  window.buildRouteButton:SetText(buildState.active
    and (buildState.paused and "Resume" or "Pause") or "Build plan")
  window.buildRouteButton:SetEnabled(not buildState.cancelRequested
    and not buildState.pauseRequested and not plannerSnapshotLoading)
  window.stopRouteButton:SetShown(
    isRouteTab() and buildState.active and buildState.searching)
  window.stopRouteButton:SetEnabled(not buildState.stopRequested
    and not buildState.cancelRequested and not plannerSnapshotLoading)
  window.clearRouteButton:SetShown(isRouteTab())
  window.clearRouteButton:SetEnabled(not buildState.active and not plannerSnapshotLoading)
  window.optimizationNote:SetShown(isRouteTab())
  window.routePageNote:SetShown(isRouteTab())
  window.routingOptionsPanel:SetShown(isRouteTab())
  window.flightMap:SetShown(flightPage)
  window.viewBlacklistButton:SetShown(taskPage and activeTab == "quests")
  for _, control in ipairs({
      window.allTasksRadio, window.reachLevelRadio, window.targetLevelInput,
      window.targetDescription, window.editHint, window.routeOptionsPanel,
    }) do
    control:SetShown(taskPage and not flightPage)
  end
  if not isRouteTab() then
    window.routePageNote:Hide()
  else
    window.routePageNote:SetText(
      "Building a plan selects Current route plan in the Task List. The list follows each "
        .. "new best route; changing the sort never starts a search.")
    window.routePageNote:ClearAllPoints()
    window.routePageNote:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -84)
    window.routePageNote:SetPoint("RIGHT", window, "RIGHT", -500, 0)
    window.routePageNote:SetHeight(32)
    window.routePageNote:Show()
    window.status:ClearAllPoints()
    window.status:SetPoint("TOPLEFT", window.routePageNote, "BOTTOMLEFT", 0, -4)
    window.status:SetPoint("RIGHT", window, "RIGHT", -500, 0)
    window.routingOptionsPanel:ClearAllPoints()
    window.routingOptionsPanel:SetPoint(
      "TOPLEFT", window, "TOPLEFT", 16, -152)
    window.routingOptionsPanel:SetPoint(
      "TOPRIGHT", window, "TOPRIGHT", -500, -152)
    window.routingOptionsPanel:SetHeight(500)
  end
end

local function currentAbandonRecommendation(questID)
  local inputs = ToDo.RoutePlannerInputSnapshot
  if not plannerRows or plannerSnapshotDirty or plannerSnapshotLoading
    or type(inputs) == "table" and inputs.staleReason then
    return nil, "Reload tasks before abandoning this quest."
  end
  for _, row in ipairs(plannerRows.recommendations or {}) do
    if row.abandonQuestID == questID then return row end
  end
  return nil, "This quest is no longer an abandon recommendation."
end

local function setTaskExplorerStatus(message)
  if window and window.status then window.status:SetText(message) end
  for _, auxiliary in pairs(auxiliaryWindows) do
    if auxiliary.status then auxiliary.status:SetText(message) end
  end
end

local function liveAbandonQuest(questID)
  local game = wow()
  local api = type(game) == "table" and game.C_QuestLog
  if type(api) ~= "table" or type(api.GetLogIndexForQuestID) ~= "function"
    or type(api.GetInfo) ~= "function" or type(api.SetSelectedQuest) ~= "function"
    or type(api.SetAbandonQuest) ~= "function" or type(api.GetAbandonQuest) ~= "function"
    or type(api.AbandonQuest) ~= "function" then
    return nil, "The quest abandonment API is unavailable on this client."
  end
  local ok, index = pcall(api.GetLogIndexForQuestID, questID)
  if not ok then return nil, "Could not locate quest #" .. questID .. ": " .. tostring(index) end
  if not tonumber(index) or tonumber(index) <= 0 then
    return nil, "Quest #" .. questID .. " is no longer in the quest log."
  end
  local readOK, info = pcall(api.GetInfo, index)
  if not readOK then return nil, "Could not read quest #" .. questID .. ": " .. tostring(info) end
  if type(info) ~= "table" or tonumber(info.questID) ~= questID then
    return nil, "The quest log entry no longer matches quest #" .. questID .. "."
  end
  return api
end

local function reportAbandonError(reason)
  setTaskExplorerStatus(tostring(reason))
  if type(ToDo.LogDiagnostic) == "function" then
    ToDo.LogDiagnostic("Abandon quest", tostring(reason))
  end
end

local function confirmAbandonQuest(frame, data)
  data = data or frame and frame.data
  local questID = type(data) == "table" and tonumber(data.questID)
  if not questID then return reportAbandonError("The quest to abandon is unavailable.") end
  local recommendation, reason = currentAbandonRecommendation(questID)
  if not recommendation then return reportAbandonError(reason) end
  local api
  api, reason = liveAbandonQuest(questID)
  if not api then return reportAbandonError(reason) end
  local selected, selectError = pcall(api.SetSelectedQuest, questID)
  if not selected then return reportAbandonError("Could not select the quest: " .. tostring(selectError)) end
  local marked, markError = pcall(api.SetAbandonQuest)
  if not marked then return reportAbandonError("Could not prepare abandonment: " .. tostring(markError)) end
  local readOK, target = pcall(api.GetAbandonQuest)
  if not readOK or tonumber(target) ~= questID then
    return reportAbandonError("The game did not confirm the intended quest for abandonment.")
  end
  local requested, abandonError = pcall(api.AbandonQuest)
  if not requested then return reportAbandonError("Could not abandon the quest: " .. tostring(abandonError)) end
  setTaskExplorerStatus(
    "Abandon requested for quest #" .. questID .. "; awaiting quest-log confirmation.")
end

local function requestAbandonQuest(row)
  local questID = type(row) == "table" and tonumber(row.abandonQuestID)
  if not questID then return reportAbandonError("The quest to abandon is unavailable.") end
  local recommendation, reason = currentAbandonRecommendation(questID)
  if not recommendation then return reportAbandonError(reason) end
  local api
  api, reason = liveAbandonQuest(questID)
  if not api then return reportAbandonError(reason) end
  local game = wow()
  if type(game.StaticPopupDialogs) ~= "table" or type(game.StaticPopup_Show) ~= "function" then
    return reportAbandonError("Quest abandonment confirmation is unavailable.")
  end
  game.StaticPopupDialogs.TODOTRACKER_ABANDON_QUEST = {
    text = "Abandon %s?\nQuest progress and quest items may be lost.",
    button1 = "Abandon",
    button2 = game.CANCEL or "Cancel",
    OnAccept = confirmAbandonQuest,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
  }
  local ok, popup = pcall(game.StaticPopup_Show, "TODOTRACKER_ABANDON_QUEST",
    recommendation.quest .. " (#" .. questID .. ")", nil, { questID = questID })
  if not ok or not popup then
    return reportAbandonError("Could not display the abandonment confirmation: " .. tostring(popup))
  end
end

local function isUIElement(value)
  local valueType = type(value)
  return valueType == "table" or valueType == "userdata"
end

local function userFacingZoneText(value)
  if type(value) ~= "string" then return "" end
  local text = value:gsub("%s*%[[^%]]+%]", "")
  return text:gsub("%s+", " "):match("^%s*(.-)%s*$")
end

local function updateRowFrame(rowFrame, rowIndex, row, columns, layout, topOffset, height,
    targetWindow, isZonePrepView)
  targetWindow = targetWindow or window
  rowFrame.row = row
  rowFrame:ClearAllPoints()
  rowFrame:SetPoint("TOPLEFT", targetWindow.content, "TOPLEFT",
    isZonePrepView and 4 or 0,
    -(topOffset or (rowIndex - 1) * ROW_HEIGHT))
  rowFrame:SetSize(math.max(1, targetWindow.content:GetWidth()
    - (isZonePrepView and 8 or 0)), height or ROW_HEIGHT)
  rowFrame:Show()

  if isZonePrepView and row.isZonePrepZoneHeader then
    rowFrame.bg:SetColorTexture(0.055, 0.075, 0.105, 0.98)
    if not isUIElement(rowFrame.zonePrepAccent) then
      rowFrame.zonePrepAccent = rowFrame:CreateTexture(nil, "ARTWORK")
      rowFrame.zonePrepAccent:SetPoint("TOPLEFT", rowFrame, "TOPLEFT", 0, 0)
      rowFrame.zonePrepAccent:SetPoint("BOTTOMLEFT", rowFrame, "BOTTOMLEFT", 0, 0)
      rowFrame.zonePrepAccent:SetWidth(4)
    end
    rowFrame.zonePrepAccent:SetColorTexture(0.35, 0.8, 0.55, 0.95)
    rowFrame.zonePrepAccent:Show()
    if not rowFrame.zonePrepZoneTitle then
      rowFrame.zonePrepZoneTitle = rowFrame:CreateFontString(
        nil, "OVERLAY", "GameFontNormal")
      rowFrame.zonePrepZoneStatus = rowFrame:CreateFontString(
        nil, "OVERLAY", "GameFontHighlightSmall")
      rowFrame.zonePrepZoneStatus:SetJustifyH("RIGHT")
      rowFrame.zonePrepZoneDetails = rowFrame:CreateFontString(
        nil, "OVERLAY", "GameFontDisableSmall")
      rowFrame.zonePrepZoneDetails:SetJustifyH("LEFT")
      rowFrame.zonePrepZoneDetails:SetJustifyV("MIDDLE")
      rowFrame.zonePrepZoneDetails:SetWordWrap(true)
    end
    rowFrame.zonePrepZoneTitle:ClearAllPoints()
    rowFrame.zonePrepZoneTitle:SetPoint("TOPLEFT", rowFrame, "TOPLEFT", 14, -4)
    rowFrame.zonePrepZoneTitle:SetPoint(
      "RIGHT", rowFrame.zonePrepZoneStatus, "LEFT", -8, 0)
    rowFrame.zonePrepZoneTitle:SetHeight(20)
    rowFrame.zonePrepZoneStatus:ClearAllPoints()
    rowFrame.zonePrepZoneStatus:SetPoint("TOPRIGHT", rowFrame, "TOPRIGHT", -12, -5)
    rowFrame.zonePrepZoneStatus:SetHeight(18)
    rowFrame.zonePrepZoneDetails:ClearAllPoints()
    rowFrame.zonePrepZoneDetails:SetPoint("TOPLEFT", rowFrame, "TOPLEFT", 14, -27)
    rowFrame.zonePrepZoneDetails:SetPoint("TOPRIGHT", rowFrame, "TOPRIGHT", -12, -27)
    rowFrame.zonePrepZoneDetails:SetHeight(22)
    rowFrame.zonePrepZoneTitle:Show()
    rowFrame.zonePrepZoneStatus:Show()
    rowFrame.zonePrepZoneDetails:Show()
    rowFrame.zonePrepZoneTitle:SetText(row.zoneTitle or "Unknown zone")
    rowFrame.zonePrepZoneStatus:SetText(
      (row.zoneStatusColor or "") .. tostring(row.zoneStatusText or "") .. "|r")
    rowFrame.zonePrepZoneDetails:SetText(row.zoneDetailsText or "")
    rowFrame.zonePrepZoneTitle:SetTextColor(0.92, 0.95, 0.98)
    if row.zoneStatusText == "NOT READY" then
      rowFrame.zonePrepZoneDetails:SetTextColor(1, 0.65, 0.6)
    elseif row.zoneStatusText == "COMPLETE" then
      rowFrame.zonePrepZoneDetails:SetTextColor(0.68, 0.72, 0.76)
    elseif row.zoneStatusText == "HUB" then
      rowFrame.zonePrepZoneDetails:SetTextColor(0.66, 0.78, 0.9)
    elseif row.zoneStatusText == "LATER" then
      rowFrame.zonePrepZoneDetails:SetTextColor(0.9, 0.78, 0.55)
    else
      rowFrame.zonePrepZoneDetails:SetTextColor(0.65, 0.82, 0.7)
    end
    for _, key in ipairs({
      "zonePrepSectionTitle", "zonePrepSectionToggle",
      "zonePrepMeta", "zonePrepStatus", "zonePrepTitle", "zonePrepDetails",
    }) do
      if isUIElement(rowFrame[key]) then rowFrame[key]:Hide() end
    end
    for _, cell in ipairs(rowFrame.cells) do cell:Hide() end
    if isUIElement(rowFrame.mapButton) then rowFrame.mapButton:Hide() end
    if isUIElement(rowFrame.abandonQuestButton) then rowFrame.abandonQuestButton:Hide() end
    if isUIElement(rowFrame.recipeGoalButton) then rowFrame.recipeGoalButton:Hide() end
    return
  end

  if isUIElement(rowFrame.zonePrepZoneTitle) then
    rowFrame.zonePrepZoneTitle:Hide()
    rowFrame.zonePrepZoneStatus:Hide()
  end
  if isUIElement(rowFrame.zonePrepZoneDetails) then
    rowFrame.zonePrepZoneDetails:Hide()
  end
  if isZonePrepView and row.isZonePrepHeader then
    rowFrame.bg:SetColorTexture(0, 0, 0, 0)
    if isUIElement(rowFrame.zonePrepAccent) then rowFrame.zonePrepAccent:Hide() end
    if not rowFrame.zonePrepSectionTitle then
      rowFrame.zonePrepSectionTitle = rowFrame:CreateFontString(
        nil, "OVERLAY", "GameFontNormalSmall")
      rowFrame.zonePrepSectionToggle = rowFrame:CreateFontString(
        nil, "OVERLAY", "GameFontDisableSmall")
    end
    rowFrame.zonePrepSectionTitle:ClearAllPoints()
    rowFrame.zonePrepSectionTitle:SetPoint(
      "LEFT", rowFrame, "LEFT", row.indent or 16, 0)
    rowFrame.zonePrepSectionTitle:SetPoint("RIGHT", rowFrame, "RIGHT", -28, 0)
    rowFrame.zonePrepSectionTitle:SetJustifyV("MIDDLE")
    rowFrame.zonePrepSectionTitle:Show()
    rowFrame.zonePrepSectionTitle:SetText(row.sectionTitle)
    rowFrame.zonePrepSectionTitle:SetTextColor(unpack(row.sectionAccent))
    rowFrame.zonePrepSectionToggle:ClearAllPoints()
    rowFrame.zonePrepSectionToggle:SetPoint("RIGHT", rowFrame, "RIGHT", -10, 0)
    rowFrame.zonePrepSectionToggle:SetJustifyV("MIDDLE")
    rowFrame.zonePrepSectionToggle:Show()
    rowFrame.zonePrepSectionToggle:SetText(row.collapsed and "+" or "-")
    rowFrame.zonePrepSectionToggle:SetTextColor(0.75, 0.8, 0.84)
    for _, key in ipairs({
      "zonePrepMeta", "zonePrepStatus", "zonePrepTitle", "zonePrepDetails",
    }) do
      if isUIElement(rowFrame[key]) then rowFrame[key]:Hide() end
    end
    for _, cell in ipairs(rowFrame.cells) do cell:Hide() end
    if isUIElement(rowFrame.mapButton) then rowFrame.mapButton:Hide() end
    if isUIElement(rowFrame.abandonQuestButton) then rowFrame.abandonQuestButton:Hide() end
    if isUIElement(rowFrame.recipeGoalButton) then rowFrame.recipeGoalButton:Hide() end
    return
  end

  if isZonePrepView and row.isZonePrepGroupHeader then
    rowFrame.bg:SetColorTexture(0, 0, 0, 0)
    if isUIElement(rowFrame.zonePrepAccent) then rowFrame.zonePrepAccent:Hide() end
    if not rowFrame.zonePrepMeta then
      rowFrame.zonePrepMeta = rowFrame:CreateFontString(
        nil, "OVERLAY", "GameFontDisableSmall")
    end
    rowFrame.zonePrepMeta:ClearAllPoints()
    rowFrame.zonePrepMeta:SetPoint(
      "LEFT", rowFrame, "LEFT", row.indent or 28, 0)
    rowFrame.zonePrepMeta:SetPoint("RIGHT", rowFrame, "RIGHT", -10, 0)
    rowFrame.zonePrepMeta:SetJustifyH("LEFT")
    rowFrame.zonePrepMeta:SetJustifyV("MIDDLE")
    rowFrame.zonePrepMeta:SetText(row.groupTitle or "")
    rowFrame.zonePrepMeta:SetTextColor(0.7, 0.74, 0.8)
    rowFrame.zonePrepMeta:Show()
    for _, key in ipairs({
      "zonePrepStatus", "zonePrepTitle", "zonePrepDetails",
      "zonePrepSectionTitle", "zonePrepSectionToggle",
    }) do
      if isUIElement(rowFrame[key]) then rowFrame[key]:Hide() end
    end
    for _, cell in ipairs(rowFrame.cells) do cell:Hide() end
    if isUIElement(rowFrame.mapButton) then rowFrame.mapButton:Hide() end
    if isUIElement(rowFrame.abandonQuestButton) then rowFrame.abandonQuestButton:Hide() end
    if isUIElement(rowFrame.recipeGoalButton) then rowFrame.recipeGoalButton:Hide() end
    return
  end

  if isUIElement(rowFrame.zonePrepSectionTitle) then
    rowFrame.zonePrepSectionTitle:Hide()
    rowFrame.zonePrepSectionToggle:Hide()
  end
  if isZonePrepView then
    rowFrame.bg:SetColorTexture(0, 0, 0, 0)
    if isUIElement(rowFrame.zonePrepAccent) then rowFrame.zonePrepAccent:Hide() end
    if isUIElement(rowFrame.zonePrepMeta) then rowFrame.zonePrepMeta:Hide() end
    if not rowFrame.zonePrepStatus then
      rowFrame.zonePrepStatus = rowFrame:CreateFontString(
        nil, "OVERLAY", "GameFontDisableSmall")
    end
    if not rowFrame.zonePrepTitle then
      rowFrame.zonePrepTitle = rowFrame:CreateFontString(
        nil, "OVERLAY", "GameFontHighlightSmall")
    end
    rowFrame.zonePrepStatus:ClearAllPoints()
    rowFrame.zonePrepStatus:SetPoint("RIGHT", rowFrame, "RIGHT", -10, 0)
    rowFrame.zonePrepStatus:SetWidth(
      math.min(220, math.max(80, rowFrame:GetWidth() * 0.4)))
    rowFrame.zonePrepStatus:SetJustifyH("RIGHT")
    rowFrame.zonePrepStatus:SetJustifyV("MIDDLE")
    rowFrame.zonePrepStatus:SetWordWrap(false)
    rowFrame.zonePrepStatus:SetHeight(height or ZONE_PREP_TASK_HEIGHT)
    rowFrame.zonePrepTitle:ClearAllPoints()
    rowFrame.zonePrepTitle:SetPoint(
      "LEFT", rowFrame, "LEFT", row.indent or 24, 0)
    rowFrame.zonePrepTitle:SetPoint("RIGHT", rowFrame.zonePrepStatus, "LEFT", -8, 0)
    rowFrame.zonePrepTitle:SetJustifyH("LEFT")
    rowFrame.zonePrepTitle:SetJustifyV("MIDDLE")
    rowFrame.zonePrepTitle:SetHeight(height or ZONE_PREP_TASK_HEIGHT)
    rowFrame.zonePrepTitle:SetWordWrap(false)
    rowFrame.zonePrepStatus:Show()
    rowFrame.zonePrepTitle:Show()
    if isUIElement(rowFrame.zonePrepDetails) then rowFrame.zonePrepDetails:Hide() end
    for _, cell in ipairs(rowFrame.cells) do cell:Hide() end
    if isUIElement(rowFrame.mapButton) then rowFrame.mapButton:Hide() end
    if isUIElement(rowFrame.abandonQuestButton) then rowFrame.abandonQuestButton:Hide() end
    if isUIElement(rowFrame.recipeGoalButton) then rowFrame.recipeGoalButton:Hide() end

    local statusParts = {}
    if type(row.level) == "string" and row.level ~= "" then
      statusParts[#statusParts + 1] = row.level
    end
    if type(row.progress) == "string" and row.progress ~= "" then
      statusParts[#statusParts + 1] = row.progress
    end
    if type(row.statusText) == "string" and row.statusText ~= ""
      and row.statusText ~= "Quest task" then
      statusParts[#statusParts + 1] = row.statusText
    end
    if type(row.journeyNote) == "string" and row.journeyNote ~= "" then
      statusParts[#statusParts + 1] = row.journeyNote
    end
    if row.phase == "Buy recipe" and row.hasLocation then
      local location = userFacingZoneText(row.location)
      if location ~= "" then statusParts[#statusParts + 1] = location end
    end
    rowFrame.zonePrepTitle:SetText(
      tostring(row.compactText or row.quest or "Quest task"))
    rowFrame.zonePrepTitle:SetTextColor(0.92, 0.94, 0.97)
    rowFrame.zonePrepStatus:SetText(table.concat(statusParts, " · "))
    if row.statusText == "Blocked · prerequisites" then
      rowFrame.zonePrepStatus:SetTextColor(1, 0.68, 0.3)
    elseif row.statusText == "Future · gated" then
      rowFrame.zonePrepStatus:SetTextColor(0.78, 0.66, 0.98)
    else
      rowFrame.zonePrepStatus:SetTextColor(0.65, 0.72, 0.8)
    end
    return
  end

  if isUIElement(rowFrame.zonePrepAccent) then rowFrame.zonePrepAccent:Hide() end
  for _, key in ipairs({
    "zonePrepMeta", "zonePrepStatus", "zonePrepTitle", "zonePrepDetails",
  }) do
    if isUIElement(rowFrame[key]) then rowFrame[key]:Hide() end
  end
  rowFrame.bg:SetColorTexture(0.1, 0.12, 0.15, rowIndex % 2 == 0 and 0.72 or 0.42)

  local hasMapButton, hasRecipeGoalButton = false, false
  for columnIndex, column in ipairs(columns) do
    local placement = layout[columnIndex]
    if column.action == "toggleRecipeGoal" then
      hasRecipeGoalButton = true
      if not isUIElement(rowFrame.recipeGoalButton) then
        rowFrame.recipeGoalButton =
          CreateFrame("Button", nil, rowFrame, "UIPanelButtonTemplate")
        rowFrame.recipeGoalButton:SetScript("OnClick", function()
          local current = rowFrame.row
          local changed, reason
          if current then
            changed, reason = RecipeTasks.ChangeRecipeGoalSelection(
              current.recipeID, current.recipeGoalAction)
          else
            reason = "The selected recipe row is unavailable."
          end
          if changed ~= true and window.status then
            window.status:SetText(tostring(reason or "Could not update recipe goals."))
          end
        end)
      end
      rowFrame.recipeGoalButton:ClearAllPoints()
      rowFrame.recipeGoalButton:SetPoint(
        "TOPLEFT", rowFrame, "TOPLEFT", placement.offset, -9)
      rowFrame.recipeGoalButton:SetSize(placement.width, 24)
      rowFrame.recipeGoalButton:SetText(tostring(row.recipeGoalActionLabel or "Select"))
      rowFrame.recipeGoalButton:Show()
    elseif column.action == "showMap" then
      hasMapButton = true
      if not isUIElement(rowFrame.mapButton) then
        rowFrame.mapButton = CreateFrame("Button", nil, rowFrame, "UIPanelButtonTemplate")
        rowFrame.mapButton:EnableMouse(true)
        rowFrame.mapButton:RegisterForClicks("LeftButtonUp")
        rowFrame.mapButton:SetText("Map")
        rowFrame.mapButton:SetScript("OnEnter", function(self)
          GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
          GameTooltip:AddLine("Show on Blizzard map", 1, 1, 1)
          GameTooltip:AddLine("Opens the WoW map and replaces the current user waypoint. Task Explorer stays open.",
            0.75, 0.8, 0.82, true)
          GameTooltip:Show()
        end)
        rowFrame.mapButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
        rowFrame.mapButton:SetScript("OnClick", function()
          reportMapAction(rowFrame.row and rowFrame.row.id)
        end)
      end
      rowFrame.mapButton:ClearAllPoints()
      rowFrame.mapButton:SetPoint("TOPLEFT", rowFrame, "TOPLEFT", placement.offset, -9)
      rowFrame.mapButton:SetSize(placement.width, 24)
      rowFrame.mapButton:Show()
    elseif column.key == "taskKind" and row.abandonQuestID then
      if rowFrame.cells[columnIndex] then rowFrame.cells[columnIndex]:Hide() end
      if not isUIElement(rowFrame.abandonQuestButton) then
        rowFrame.abandonQuestButton = CreateFrame("Button", nil, rowFrame, "UIPanelButtonTemplate")
        rowFrame.abandonQuestButton:SetText("Abandon")
        rowFrame.abandonQuestButton:SetScript("OnClick", function()
          requestAbandonQuest(rowFrame.row)
        end)
      end
      rowFrame.abandonQuestButton:ClearAllPoints()
      rowFrame.abandonQuestButton:SetPoint("TOPLEFT", rowFrame, "TOPLEFT", placement.offset, -9)
      rowFrame.abandonQuestButton:SetSize(placement.width, 24)
      rowFrame.abandonQuestButton:Show()
    else
      local cell = rowFrame.cells[columnIndex]
      if not cell then
        cell = rowFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        cell:SetJustifyH("LEFT")
        cell:SetJustifyV("TOP")
        cell:SetWordWrap(true)
        rowFrame.cells[columnIndex] = cell
      end
      if not row.abandonQuestID and isUIElement(rowFrame.abandonQuestButton) then
        rowFrame.abandonQuestButton:Hide()
      end
      cell:ClearAllPoints()
      cell:SetPoint("TOPLEFT", rowFrame, "TOPLEFT", placement.offset, -5)
      cell:SetWidth(placement.width)
      cell:SetText(columnValue(column, row))
      colorText(cell, { 0.88, 0.9, 0.92 })
      cell:Show()
    end
  end
  for columnIndex = #columns + 1, #rowFrame.cells do
    rowFrame.cells[columnIndex]:Hide()
  end
  if not hasMapButton and isUIElement(rowFrame.mapButton) then rowFrame.mapButton:Hide() end
  if not hasRecipeGoalButton and isUIElement(rowFrame.recipeGoalButton) then
    rowFrame.recipeGoalButton:Hide()
  end
end

local function updatePlanStatus()
  if not window or windowBuilding then return end
  updateTargetOptions()
  local reason
  local staleness = ToDo.RouteStaleness
  if type(staleness) == "table" and type(staleness.GetReason) == "function" then
    local value = staleness.GetReason()
    if type(value) == "string" and value ~= "" then reason = value end
  end
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  local snapshotReason = type(plannerInputs) == "table" and plannerInputs.staleReason
  if type(snapshotReason) == "string" and snapshotReason ~= "" then
    reason = snapshotReason
  end
  local taskListOrdering = type(ToDo.RouteAnalysis) == "table"
    and type(ToDo.RouteAnalysis.GetTaskListOrdering) == "function"
    and ToDo.RouteAnalysis.GetTaskListOrdering()
  if ToDo._taskListMode == true and taskListOrdering ~= "path" then
    reason = nil
  end
  local buildState = type(ToDo.RouteAnalysis) == "table"
    and type(ToDo.RouteAnalysis.GetBuildState) == "function"
    and ToDo.RouteAnalysis.GetBuildState() or {}
  local snapshotDirty = plannerSnapshotDirty
    or type(snapshotReason) == "string" and snapshotReason ~= ""
  local hasRows = plannerRows or pendingRowsSnapshot
  for _, check in ipairs(window.filterChecks or {}) do
    if plannerSnapshotLoading then check:Disable() else check:Enable() end
  end
  if window.refreshButton then
    local refreshLabel
    if plannerSnapshotLoading then
      refreshLabel = "Loading..."
    elseif hasRows and activeTab == "recipes" then
      refreshLabel = "All unlearned"
    else
      refreshLabel = hasRows and "Reload tasks" or "Load tasks"
    end
    window.refreshButton:SetText(refreshLabel)
    window.refreshButton:SetWidth(activeTab == "recipes" and 112 or 92)
    if buildState.active and not buildState.paused or plannerSnapshotLoading
      or buildState.pauseRequested or buildState.cancelRequested then
      window.refreshButton:Disable()
    else window.refreshButton:Enable() end
  end
  if window.buildRouteButton then
    window.buildRouteButton:SetShown(isRouteTab())
    if buildState.active then
      window.buildRouteButton:SetText(buildState.cancelRequested
        and "Stopping..." or buildState.pauseRequested
          and "Pausing..." or buildState.paused and "Resume" or "Pause")
      if buildState.cancelRequested or buildState.pauseRequested then
        window.buildRouteButton:Disable()
      else
        window.buildRouteButton:Enable()
      end
    else
      local routeAnalysis = ToDo.RouteAnalysis
      local currentPlan = type(routeAnalysis) == "table"
        and type(routeAnalysis.GetCurrentPlan) == "function"
        and routeAnalysis.GetCurrentPlan()
      window.buildRouteButton:SetText(currentPlan and "Rebuild plan" or "Build plan")
      if plannerSnapshotLoading then window.buildRouteButton:Disable()
      else window.buildRouteButton:Enable() end
    end
  end
  if window.clearRouteButton then
    window.clearRouteButton:SetShown(isRouteTab())
    if buildState.active or plannerSnapshotLoading then
      window.clearRouteButton:Disable()
    else
      window.clearRouteButton:Enable()
    end
  end
  if window.routeObjectiveSummary then
    local target = ToDo.PlanTarget.Normalize(currentTargetGoalOptions().planTarget)
    local targetText = target.mode == ToDo.PlanTarget.REACH_LEVEL
      and ("Reach level " .. tostring(target.level))
      or "Complete all selected tasks"
    window.routeObjectiveSummary:SetText(
      "Goal: " .. targetText
        .. ". Uses the loaded task pool; Quests settings control which tasks are included.")
  end
  local options = currentTargetGoalOptions()
  for _, control in ipairs({
      window.routeZoneScopeDropdown,
      window.searchAlgorithmDropdown,
      window.searchOrderDropdown,
      window.minimumImprovementDropdown,
      window.readyQuestDelayDropdown,
      window.mobDifficultyDropdown,
    }) do
    if control and type(control.SetSelectionEnabled) == "function" then
      control:SetSelectionEnabled(not buildState.cancelRequested
        and not buildState.pauseRequested)
    end
  end
  if window.routeZoneScopeDropdown then
    local modes = routeZoneScopeModes(options.routeZoneScope)
    window.routeZoneScopeDropdown:SetModes(modes)
    window.routeZoneScopeDropdown:SetSelection(options.routeZoneScope)
    window.routeZoneScopeDropdown:SetSelectionEnabled(
      #modes > 1 and not buildState.cancelRequested
        and not buildState.pauseRequested)
  end
  if window.searchAlgorithmDropdown then
    window.searchAlgorithmDropdown:SetSelection(options.searchAlgorithm)
  end
  if window.searchOrderDropdown then
    window.searchOrderDropdown:SetSelection(options.searchOrder)
  end
  if window.minimumImprovementDropdown then
    window.minimumImprovementDropdown:SetSelection(options.minimumImprovementSeconds)
  end
  if window.readyQuestDelayDropdown then
    window.readyQuestDelayDropdown:SetSelection(options.readyQuestDelayPenaltyWeight)
  end
  if window.mobDifficultyDropdown then
    window.mobDifficultyDropdown:SetSelection(options.mobDifficulty)
  end
  if window.greedySeedToggle then
    window.greedySeedToggle:SetChecked(options.seedWithGreedy == true)
    if buildState.cancelRequested or buildState.pauseRequested then
      window.greedySeedToggle:Disable()
    else
      window.greedySeedToggle:Enable()
    end
  end
  if window.questPickupLevelGatesToggle then
    window.questPickupLevelGatesToggle:SetChecked(
      options.questPickupLevelGates ~= false)
    if buildState.cancelRequested or buildState.pauseRequested then
      window.questPickupLevelGatesToggle:Disable()
    else
      window.questPickupLevelGatesToggle:Enable()
    end
  end
  if window.questPickupWindowDropdown then
    window.questPickupWindowDropdown:SetSelection(
      options.questPickupWindowLevels)
    window.questPickupWindowDropdown:SetSelectionEnabled(
      not buildState.cancelRequested and not buildState.pauseRequested
        and options.questPickupLevelGates ~= false)
  end
  if window.status then
    local statusText = plannerSnapshotLoading
      and (plannerSnapshotLoadProgress or "Loading tasks...")
      or lastError and window.entryStatusText
      or snapshotDirty and isRouteTab()
      and "Plan inputs changed. Build a plan to reload inputs and search."
      or snapshotDirty
      and "Changes saved. Reload tasks to apply the selected sources and settings."
      or reason and ("Existing route needs rebuilding: " .. reason
        .. " Use Build plan on the Route tab.")
      or activeTab ~= "quests" and window.entryStatusText or ""
    window.status:SetText(statusText)
  end
end

local ZONE_PREP_SECTIONS = {
  {
    id = "Hub stops",
    label = "Local pickups and turn-ins",
    accent = { 0.48, 0.68, 0.84, 0.95 },
  },
  {
    id = "Come here from elsewhere",
    label = "Come here from elsewhere",
    accent = { 0.95, 0.38, 0.34, 0.95 },
  },
  {
    id = "Complete here",
    label = "Complete entirely here",
    accent = { 0.3, 0.75, 0.65, 0.95 },
  },
  {
    id = "Leave this zone",
    label = "Leave for objectives/hand-in",
    accent = { 0.92, 0.68, 0.32, 0.95 },
  },
  {
    id = "Buy recipe",
    label = "Recipes",
    accent = { 0.75, 0.58, 0.9, 0.95 },
  },
}

local function buildZonePrepSectionRows(rows, collapsedSections, zoneID, top)
  local rowsBySection = {}
  for _, section in ipairs(ZONE_PREP_SECTIONS) do
    rowsBySection[section.id] = {}
  end
  for _, row in ipairs(rows) do
    local sectionRows = rowsBySection[row.phase]
    if sectionRows then sectionRows[#sectionRows + 1] = row end
  end

  local displayRows = {}
  top = top or 0
  local function questTitle(row)
    local task = type(row.plannerTask) == "table" and row.plannerTask or {}
    local questID = tonumber(row.questID or task.questID)
    local displayTask = {
      kind = task.kind or row.taskKind,
      questID = questID,
      questTitle = row.questTitle or task.questTitle or task.name or "Quest",
      questLevel = tonumber(row.questLevel) or tonumber(task.questLevel),
      questLevelUnknown = row.questLevelUnknown == true
        or task.questLevelUnknown == true or row.level == "Level unknown",
      isEliteQuest = task.isEliteQuest == true,
      isDungeonQuest = task.isDungeonQuest == true,
      timedQuestExpiresAt = task.timedQuestExpiresAt,
    }
    local presentation = ToDo.RouteTaskPresentation
    local title = type(presentation) == "table"
      and type(presentation.QuestTitle) == "function"
      and presentation.QuestTitle(displayTask)
      or displayTask.questTitle
    if questID then title = title .. " (#" .. tostring(questID) .. ")" end
    return title
  end
  local function incomingTaskText(row)
    local task = type(row.plannerTask) == "table" and row.plannerTask or {}
    local title = questTitle(row)
    if task.kind == "availableQuest" then return "Pick up " .. title end
    if task.kind == "turnin" then return "Hand in " .. title end
    if task.kind == "objective" then
      local objective = task.objectiveText
      if type(objective) == "string" and objective ~= ""
        and objective ~= (row.questTitle or task.questTitle or task.name) then
        return "Do " .. objective .. " for " .. title
      end
      return "Do " .. title
    end
    local stepLabel = row.stepLabel
    return type(stepLabel) == "string" and stepLabel ~= ""
      and ("Do " .. stepLabel) or ("Do " .. title)
  end
  local function incomingTaskLocation(row)
    local pickupZone = userFacingZoneText(row.sourceZones or row.pickupZones)
    local location = row.hasLocation
      and userFacingZoneText(row.location) or ""
    if location == "" then return pickupZone end
    if pickupZone ~= "" and not location:find(pickupZone, 1, true) then
      return location .. " · " .. pickupZone
    end
    return location
  end
  local function appendTaskRow(row, indent, compactTextOverride, statusTextOverride)
    local displayRow = {}
    for key, value in pairs(row) do displayRow[key] = value end
    displayRow.isZonePrepTask = true
    displayRow.indent = indent
    if row.phase == "Come here from elsewhere" then
      displayRow.compactText =
        tostring(row.displayTitle or row.questTitle or row.quest or "Quest")
          :gsub("^Accept:%s*", "")
    elseif row.phase == "Hub stops" then
      local task = row.plannerTask
      displayRow.compactText = type(task) == "table"
        and task.kind == "turnin" and ("Turn in " .. questTitle(row))
        or ("Pick up " .. questTitle(row))
    elseif row.phase == "Complete here" then
      local task = row.plannerTask
      displayRow.compactText = type(task) == "table"
        and (task.objectiveText or questTitle(row)) or questTitle(row)
    elseif row.phase == "Leave this zone" then
      local task = row.plannerTask
      local objective = type(task) == "table" and task.objectiveText
      displayRow.compactText = objective and objective ~= row.questTitle
        and (questTitle(row) .. " · " .. objective) or questTitle(row)
    else
      displayRow.compactText = tonumber(row.questID)
        and questTitle(row) or row.quest
    end
    if type(compactTextOverride) == "string" then
      displayRow.compactText = compactTextOverride
    end
    if type(statusTextOverride) == "string" then
      displayRow.statusText = statusTextOverride
    end
    displayRow.layoutTop = top
    displayRow.layoutHeight = ZONE_PREP_TASK_HEIGHT
    displayRows[#displayRows + 1] = displayRow
    top = top + ZONE_PREP_TASK_HEIGHT + ZONE_PREP_TASK_GAP
  end
  local function appendGroupHeader(title, count, indent, questID)
    displayRows[#displayRows + 1] = {
      isZonePrepGroupHeader = true,
      groupTitle = count > 1 and string.format("%s (%d)", title, count) or title,
      questID = tonumber(questID),
      indent = indent,
      layoutTop = top,
      layoutHeight = ZONE_PREP_GROUP_HEIGHT,
    }
    top = top + ZONE_PREP_GROUP_HEIGHT + ZONE_PREP_GROUP_GAP
  end
  local function sortedGroupKeys(groups, nameField)
    local keys = {}
    for key in pairs(groups) do keys[#keys + 1] = key end
    table.sort(keys, function(first, second)
      return tostring(groups[first][nameField]):lower()
        < tostring(groups[second][nameField]):lower()
    end)
    return keys
  end
  for _, section in ipairs(ZONE_PREP_SECTIONS) do
    local entries = rowsBySection[section.id]
    if #entries > 0 then
      local sectionKey = tostring(zoneID) .. ":" .. section.id
      displayRows[#displayRows + 1] = {
        isZonePrepHeader = true,
        sectionID = sectionKey,
        sectionTitle = section.label .. " (" .. tostring(#entries) .. ")",
        sectionCount = #entries,
        sectionAccent = section.accent,
        collapsed = type(collapsedSections) == "table"
          and collapsedSections[sectionKey] == true,
        layoutTop = top,
        layoutHeight = ZONE_PREP_SECTION_HEIGHT,
      }
      top = top + ZONE_PREP_SECTION_HEIGHT + ZONE_PREP_SECTION_GAP
      if not (type(collapsedSections) == "table"
        and collapsedSections[sectionKey] == true) then
        if section.id == "Hub stops" then
          table.sort(entries, function(first, second)
            return tostring(first.quest):lower() < tostring(second.quest):lower()
          end)
          for _, row in ipairs(entries) do
            appendTaskRow(row, 24,
              nil, row.statusText == "Quest task" and "Not started" or nil)
          end
        elseif section.id == "Come here from elsewhere" then
          local taskOrder = {
            availableQuest = 1,
            objective = 2,
            turnin = 3,
          }
          table.sort(entries, function(first, second)
            local firstBlocker = first.readinessBlocker == true
            local secondBlocker = second.readinessBlocker == true
            if firstBlocker ~= secondBlocker then
              return firstBlocker
            end
            local firstLater = first.later == true
            local secondLater = second.later == true
            if firstLater ~= secondLater then return not firstLater end
            local firstTitle = tostring(first.questTitle or first.quest):lower()
            local secondTitle = tostring(second.questTitle or second.quest):lower()
            if firstTitle ~= secondTitle then return firstTitle < secondTitle end
            local firstOrder = taskOrder[first.taskKind] or 4
            local secondOrder = taskOrder[second.taskKind] or 4
            if firstOrder ~= secondOrder then return firstOrder < secondOrder end
            return tostring(first.taskID) < tostring(second.taskID)
          end)
          for _, row in ipairs(entries) do
            local compactText = incomingTaskText(row)
            local location = incomingTaskLocation(row)
            if location ~= "" then compactText = compactText .. " — " .. location end
            appendTaskRow(row, 24, compactText,
              row.statusText == "Quest task" and "Not started" or nil)
          end
        elseif section.id == "Complete here" then
          local groups = {}
          for _, row in ipairs(entries) do
            local task = row.plannerTask
            local questID = tonumber(row.questID
              or (type(task) == "table" and task.questID))
            local title = questTitle(row)
            local groupKey = tostring(questID or row.taskID)
            local group = groups[groupKey]
            if not group then
              group = { title = title, questID = questID, rows = {} }
              groups[groupKey] = group
            end
            group.rows[#group.rows + 1] = row
          end
          for _, groupKey in ipairs(sortedGroupKeys(groups, "title")) do
            local group = groups[groupKey]
            table.sort(group.rows, function(first, second)
              local firstTask = first.plannerTask
              local secondTask = second.plannerTask
              local firstText = type(firstTask) == "table"
                and (firstTask.objectiveText or first.quest) or first.quest
              local secondText = type(secondTask) == "table"
                and (secondTask.objectiveText or second.quest) or second.quest
              return tostring(firstText):lower() < tostring(secondText):lower()
            end)
            local hasObjectiveText = false
            for _, row in ipairs(group.rows) do
              local task = row.plannerTask
              if type(task) == "table" and type(task.objectiveText) == "string"
                and task.objectiveText ~= "" and task.objectiveText ~= group.title then
                hasObjectiveText = true
                break
              end
            end
            if hasObjectiveText then
              appendGroupHeader(group.title, #group.rows, 24, group.questID)
              for _, row in ipairs(group.rows) do appendTaskRow(row, 40) end
            else
              for _, row in ipairs(group.rows) do appendTaskRow(row, 24) end
            end
          end
        elseif section.id == "Leave this zone" then
          local groups = {}
          for _, row in ipairs(entries) do
            local destination = userFacingZoneText(row.destinationZones)
            local location = row.hasLocation
              and userFacingZoneText(row.location) or ""
            local groupTitle = destination
            if location ~= "" and not location:find(destination, 1, true) then
              groupTitle = destination == ""
                and location or (location .. " · " .. destination)
            end
            if groupTitle == "" then groupTitle = "Destination unavailable" end
            local group = groups[groupTitle]
            if not group then
              group = { title = groupTitle, rows = {} }
              groups[groupTitle] = group
            end
            group.rows[#group.rows + 1] = row
          end
          for _, groupTitle in ipairs(sortedGroupKeys(groups, "title")) do
            local group = groups[groupTitle]
            appendGroupHeader(group.title, #group.rows, 24)
            table.sort(group.rows, function(first, second)
              return tostring(first.quest):lower() < tostring(second.quest):lower()
            end)
            for _, row in ipairs(group.rows) do
              local task = row.plannerTask
              local label = type(task) == "table"
                and task.objectiveText or row.questTitle or row.quest
              appendTaskRow(row, 40, questTitle(row) .. " · "
                .. tostring(label or "Quest step"))
            end
          end
        else
          table.sort(entries, function(first, second)
            return tostring(first.quest):lower() < tostring(second.quest):lower()
          end)
          for _, row in ipairs(entries) do appendTaskRow(row, 24) end
        end
      end
    end
  end
  return displayRows, top
end

local function zoneLocalQuestCountText(zone)
  local count = math.max(0, math.floor(tonumber(zone.localQuestCount) or 0))
  return string.format("%d local quest%s", count, count == 1 and "" or "s")
end

local function zoneGuideTitle(zone)
  local name = type(zone.name) == "string" and zone.name ~= ""
    and zone.name or "Unknown zone"
  local medianQuestLevel = tonumber(zone.medianQuestLevel)
  if not medianQuestLevel then return name end
  return string.format("%s · median quest level %g", name, medianQuestLevel)
end

local function buildZonePrepDisplayRows(rows, collapsedSections, zoneOptions)
  local rowsByZone = {}
  for _, row in ipairs(rows) do
    local zoneID = tostring(row.zoneID)
    rowsByZone[zoneID] = rowsByZone[zoneID] or {}
    rowsByZone[zoneID][#rowsByZone[zoneID] + 1] = row
  end

  local displayRows, zoneOffsets, top = {}, {}, 0
  for _, zone in ipairs(type(zoneOptions) == "table" and zoneOptions or {}) do
    local zoneID = tostring(zone.id)
    zoneOffsets[zoneID] = top
    local levelText = zone.minimumQuestLevel
      and string.format("Minimum quest level %g", zone.minimumQuestLevel)
      or "Quest level unknown"
    local statusText = zone.status == "notReady" and "NOT READY"
      or zone.status == "complete" and "COMPLETE"
      or zone.status == "hub" and "HUB"
      or zone.status == "later" and "LATER" or "READY"
    local details = {}
    if zone.status == "hub" then
      if (zone.hubPickupCount or 0) > 0 then
        details[#details + 1] = string.format("%d local pickup%s",
          zone.hubPickupCount, zone.hubPickupCount == 1 and "" or "s")
      end
      if (zone.hubTurninCount or 0) > 0 then
        details[#details + 1] = string.format("%d local turn-in%s",
          zone.hubTurninCount, zone.hubTurninCount == 1 and "" or "s")
      end
      if (zone.outboundDestinationCount or 0) > 0 then
        details[#details + 1] = string.format(
          "outbound quests grouped by %d destination%s",
          zone.outboundDestinationCount,
          zone.outboundDestinationCount == 1 and "" or "s")
      end
      if #details == 0 then details[#details + 1] = "Travel hub" end
    elseif zone.status == "notReady" then
      local readiness = PlannerRows.ZoneNotReadyStatus(zone)
      local prefix = "NOT READY · "
      if readiness:sub(1, #prefix) == prefix then
        readiness = readiness:sub(#prefix + 1)
      elseif readiness == "NOT READY" then
        readiness = ""
      end
      if readiness ~= "" then details[#details + 1] = readiness end
    elseif zone.status == "complete" then
      details[#details + 1] = "All tracked quest work complete"
    elseif zone.status == "later" then
      details[#details + 1] = "No quest work within the current planning window"
    else
      details[#details + 1] = levelText
    end
    if (zone.laterCount or 0) > 0 then
      details[#details + 1] = string.format("%d later quest%s",
        zone.laterCount, zone.laterCount == 1 and "" or "s")
    end
    local localQuestCount = math.max(0,
      math.floor(tonumber(zone.localQuestCount) or 0))
    if localQuestCount > 0 and zone.status ~= "hub" then
      details[#details + 1] = zoneLocalQuestCountText(zone)
    end
    displayRows[#displayRows + 1] = {
      isZonePrepZoneHeader = true,
      zoneID = zoneID,
      zoneTitle = zoneGuideTitle(zone),
      zoneStatusText = statusText,
      zoneDetailsText = table.concat(details, " · "),
      zoneStatusColor = zone.colorCode,
      layoutTop = top,
      layoutHeight = ZONE_PREP_ZONE_HEADER_HEIGHT,
    }
    top = top + ZONE_PREP_ZONE_HEADER_HEIGHT + ZONE_PREP_ZONE_GAP
    local sectionRows, sectionTop = buildZonePrepSectionRows(
      rowsByZone[zoneID] or {}, collapsedSections, zoneID, top)
    for _, row in ipairs(sectionRows) do
      displayRows[#displayRows + 1] = row
    end
    top = sectionTop
  end
  return displayRows, math.max(1, top - ZONE_PREP_ZONE_GAP), zoneOffsets
end

local function truncateSummary(text, maxCharacters)
  local characterCount, byteIndex = 0, 1
  local lastSpaceByte, lastSpaceCharacter
  while byteIndex <= #text do
    local byte = text:byte(byteIndex)
    if characterCount >= maxCharacters then
      local endByte = byteIndex - 1
      if lastSpaceByte and lastSpaceCharacter >= math.floor(maxCharacters * 0.6) then
        endByte = lastSpaceByte
      end
      return text:sub(1, endByte):gsub("%s+$", "") .. "..."
    end
    characterCount = characterCount + 1
    if byte == 32 then
      lastSpaceByte = byteIndex - 1
      lastSpaceCharacter = characterCount - 1
    end
    byteIndex = byteIndex + (byte < 0x80 and 1
      or byte < 0xE0 and 2 or byte < 0xF0 and 3 or 4)
  end
  return text
end

local function nextStopSummary()
  local ordering = type(ToDo.RouteAnalysis) == "table"
    and type(ToDo.RouteAnalysis.GetTaskListOrdering) == "function"
    and ToDo.RouteAnalysis.GetTaskListOrdering()
  local selected = PlannerRows.SelectNextStop(ToDo._taskListSteps, ordering)
  if not selected then
    if ToDo._taskListMode ~= true then
      return "Next stop: load the Task List to calculate a time-based suggestion."
    end
    return "Next stop: no actionable task with a location and time estimate. "
      .. "Choose Fastest objective completion or Nearest sorting."
  end

  local task = selected.task
  local routeAnalysis = ToDo.RouteAnalysis
  local zoneName = type(routeAnalysis) == "table"
    and type(routeAnalysis.TaskZoneName) == "function"
    and routeAnalysis.TaskZoneName(selected.point)
  if type(zoneName) ~= "string" or zoneName == "" then
    zoneName = type(routeAnalysis) == "table"
      and type(routeAnalysis.DescribeTaskLocation) == "function"
      and routeAnalysis.DescribeTaskLocation(task, selected.point)
  end
  zoneName = type(zoneName) == "string" and zoneName ~= ""
    and zoneName or "location unavailable"

  local presentation = ToDo.RouteTaskPresentation
  local title = type(presentation) == "table"
      and type(presentation.QuestTitle) == "function"
      and presentation.QuestTitle(task)
    or tostring(task.questTitle or task.name or "Task")
  local questID = tonumber(task.questID)
  if questID then title = title .. " (#" .. tostring(questID) .. ")" end
  local action = type(presentation) == "table"
      and type(presentation.TaskObjectiveLabels) == "function"
      and presentation.TaskObjectiveLabels(task)
  if type(action) == "string" and action ~= "" then
    if task.kind == "availableQuest" then
      title = "Pick up " .. title
    elseif task.kind == "turnin" then
      title = "Hand in " .. title
    elseif task.kind == "objective" and action ~= "Complete task" then
      title = title .. " · " .. action
    end
  end

  local function duration(seconds)
    seconds = tonumber(seconds)
    local limit = type(ToDo.TravelTimeModel) == "table"
      and tonumber(ToDo.TravelTimeModel.UNREACHABLE_TRAVEL_TIME) or math.huge
    if not finiteNumber(seconds) or seconds < 0 or seconds >= limit then return nil end
    local minutes = math.floor(seconds / 60 + 0.5)
    if minutes < 1 then return "under 1 min" end
    if minutes < 60 then return tostring(minutes) .. " min" end
    return string.format("%dh %dm", math.floor(minutes / 60), minutes % 60)
  end

  local timeParts = {}
  local travelText = duration(selected.travelSeconds)
  local totalText = duration(selected.totalSeconds)
  if travelText then timeParts[#timeParts + 1] = travelText .. " travel" end
  if totalText and totalText ~= travelText then
    timeParts[#timeParts + 1] = totalText .. " total"
  end
  local nextLabel = selected.ordering == "path"
    and "Next on route" or "Recommended next"
  local summary = nextLabel .. ": " .. zoneName
    .. (#timeParts > 0 and (" · " .. table.concat(timeParts, ", "))
      or " · time estimate unavailable")
    .. " · " .. title
  if type(action) == "string" and action ~= "" then
    summary = summary .. " · " .. action
  end
  return truncateSummary(summary, 120)
end

local function acquireRowFrame(slot, targetWindow, framePool)
  targetWindow = targetWindow or window
  framePool = framePool or rowFrames
  local rowFrame = framePool[slot]
  if rowFrame then return rowFrame end
  rowFrame = CreateFrame("Frame", nil, targetWindow.content)
  rowFrame.bg = rowFrame:CreateTexture(nil, "BACKGROUND")
  rowFrame.bg:SetAllPoints()
  rowFrame.cells = {}
  rowFrame:EnableMouse(true)
  rowFrame:SetScript("OnEnter", function(self)
    local row = self.row
    local details = row and row.abandonDetails
    if details then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Recommended abandons", 1, 1, 1)
      GameTooltip:AddLine(details, 0.8, 0.8, 0.8, true)
      GameTooltip:Show()
      return
    end
    local task = type(row) == "table" and row.plannerTask
    local questID = type(row) == "table" and tonumber(row.questID)
      or type(task) == "table" and tonumber(task.questID)
    if not questID then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Quest #" .. tostring(questID), 1, 1, 1)
    GameTooltip:AddLine(
      "Shift-click to add its link to chat. The quest must be in your log.",
      0.7, 0.78, 0.72, true)
    GameTooltip:Show()
  end)
  rowFrame:SetScript("OnLeave", function() GameTooltip:Hide() end)
  rowFrame:SetScript("OnMouseUp", function(self, button)
    if button == "LeftButton" and type(IsShiftKeyDown) == "function"
      and IsShiftKeyDown() == true then
      local questID = ToDo.QuestOpening.QuestIDForStep(self.row)
        or ToDo.QuestOpening.QuestIDForStep(self.plannerTask)
      if questID then
        local inserted, reason = ToDo.QuestOpening.InsertLink(questID)
        targetWindow.status:SetText(
          inserted and "Inserted quest link into chat." or reason)
        return
      end
    end
    if button == "LeftButton" and self.row and self.row.isZonePrepHeader then
      if type(targetWindow.onZonePrepSectionToggle) == "function" then
        targetWindow.onZonePrepSectionToggle(self.row.sectionID)
      end
      return
    end
    if button ~= "RightButton" then return end
    local menu = ToDo.TaskContextMenu
    if type(menu) ~= "table" or type(menu.Open) ~= "function" then
      targetWindow.status:SetText("The task context menu is unavailable.")
      return
    end
    menu.Open(self, self.plannerTask, function(message)
      targetWindow.status:SetText(message)
    end)
  end)
  framePool[slot] = rowFrame
  return rowFrame
end

local function layoutRows(targetWindow, rows, columns, layout, framePool, isZonePrepView)
  if not targetWindow then return end
  local offset = tonumber((targetWindow.scroll.GetVerticalScroll
    and targetWindow.scroll:GetVerticalScroll())) or 0
  local viewHeight = tonumber((targetWindow.scroll:GetHeight()))
  if not viewHeight or viewHeight <= 0 then viewHeight = FALLBACK_VIEW_HEIGHT end
  local first, last
  if isZonePrepView then
    first, last = #rows + 1, 0
    for index, row in ipairs(rows) do
      local rowTop = row.layoutTop or 0
      local rowHeight = row.layoutHeight or ZONE_PREP_TASK_HEIGHT
      if rowTop + rowHeight >= offset and rowTop <= offset + viewHeight then
        first = math.min(first, index)
        last = index
      end
    end
  else
    first = math.max(1, math.floor(offset / ROW_HEIGHT) + 1)
    last = math.min(#rows, first + MAX_VISIBLE_ROWS - 1,
      math.ceil((offset + viewHeight) / ROW_HEIGHT))
  end
  local slot = 0
  for index = first, last do
    slot = slot + 1
    local rowFrame = acquireRowFrame(slot, targetWindow, framePool)
    local row = rows[index]
    updateRowFrame(rowFrame, index, row, columns, layout,
      isZonePrepView and row.layoutTop or (index - 1) * ROW_HEIGHT,
      isZonePrepView and row.layoutHeight or ROW_HEIGHT,
      targetWindow, isZonePrepView)
    rowFrame.plannerTask = row.plannerTask
  end
  for index = slot + 1, #framePool do framePool[index]:Hide() end
end

local function layoutVisibleRows()
  layoutRows(window, visibleList.rows, visibleList.columns, visibleList.layout,
    rowFrames, false)
end

local function setPlannerRowsError(rowsError)
  plannerRows = nil
  plannerInputSnapshot = nil
  pendingRowsSnapshot = nil
  lastWarning = nil
  lastError = tostring(rowsError or "The planner task snapshot is unavailable.")
  lastErrorLogged = logLoadError("Task Explorer load error", lastError)
  lastRefreshedAt = nil
  if renderAuxiliaryWindows then renderAuxiliaryWindows() end
end

local function renderFlightMapArt(card, mapID, width, height)
  local game = wow()
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapAPI) ~= "table"
    or type(mapAPI.GetMapArtLayers) ~= "function"
    or type(mapAPI.GetMapArtLayerTextures) ~= "function" then
    return false
  end
  local layersOK, layers = pcall(mapAPI.GetMapArtLayers, mapID)
  if not layersOK or type(layers) ~= "table" then return false end
  local selected
  for index, layer in ipairs(layers) do
    local layerWidth = tonumber(layer.layerWidth)
    local layerHeight = tonumber(layer.layerHeight)
    local tileWidth = tonumber(layer.tileWidth)
    local tileHeight = tonumber(layer.tileHeight)
    if layerWidth and layerHeight and tileWidth and tileHeight
      and tileWidth > 0 and tileHeight > 0
      and math.ceil(layerWidth / tileWidth) * math.ceil(layerHeight / tileHeight) <= 64
      and (not selected or layerWidth > selected.layerWidth) then
      selected = {
        index = index, layerWidth = layerWidth, layerHeight = layerHeight,
        tileWidth = tileWidth, tileHeight = tileHeight,
      }
    end
  end
  if not selected then return false end
  local filesOK, files = pcall(mapAPI.GetMapArtLayerTextures, mapID, selected.index)
  if not filesOK or type(files) ~= "table" then return false end
  local mapTop, mapHeight = 38, math.max(1, height - 46)
  local columns = math.ceil(selected.layerWidth / selected.tileWidth)
  local rows = math.ceil(selected.layerHeight / selected.tileHeight)
  local tileIndex = 0
  for row = 0, rows - 1 do
    for column = 0, columns - 1 do
      tileIndex = tileIndex + 1
      local file = files[tileIndex]
      local texture = card.mapTiles[tileIndex]
      if file then
        if not texture then
          texture = card:CreateTexture(nil, "ARTWORK")
          card.mapTiles[tileIndex] = texture
        end
        local tileWidth = math.min(selected.tileWidth,
          selected.layerWidth - column * selected.tileWidth)
        local tileHeight = math.min(selected.tileHeight,
          selected.layerHeight - row * selected.tileHeight)
        texture:SetTexture(file)
        texture:SetTexCoord(0, tileWidth / selected.tileWidth,
          0, tileHeight / selected.tileHeight)
        texture:ClearAllPoints()
        texture:SetPoint("TOPLEFT", card, "TOPLEFT",
          column * width / columns,
          -(mapTop + row * mapHeight / rows))
        texture:SetSize(
          tileWidth / selected.layerWidth * width,
          tileHeight / selected.layerHeight * mapHeight)
        texture:Show()
      elseif texture then
        texture:Hide()
      end
    end
  end
  for index = tileIndex + 1, #card.mapTiles do card.mapTiles[index]:Hide() end
  return true
end

local function renderFlightPage()
  local rows, snapshotError
  local flightState = ToDo.FlightPathKnowledge
  if type(flightState) == "table" and type(flightState.GetSnapshot) == "function" then
    rows, snapshotError = flightState.GetSnapshot()
  else
    snapshotError = "Flight-path state is unavailable."
  end
  rows = type(rows) == "table" and rows or {}
  local profile = Flight.ActiveSavedProfile()
    or type(flightState) == "table"
    and type(flightState.GetProfile) == "function"
    and flightState.GetProfile() or {}
  if #rows == 0 and type(flightState) == "table"
    and type(flightState.BuildSnapshot) == "function" then
    local rebuilt, rebuildError = flightState.BuildSnapshot(profile)
    if type(rebuilt) == "table" and #rebuilt > 0 then
      rows = rebuilt
      snapshotError = nil
    elseif snapshotError == nil then
      snapshotError = rebuildError
    end
  end
  local byContinent, continentDefinitions, continents
  rows, byContinent, continentDefinitions, continents =
    Flight.GetDisplayData(profile, rows)
  local mapWidth = math.max(1, tonumber(window.flightMap:GetWidth() or 0) or 880)
  local mapHeight = math.max(1, tonumber(window.flightMap:GetHeight() or 0) or 560)
  local gap = 12
  local cardWidth = math.floor((mapWidth - gap) / 2)
  for index, continent in ipairs(continentDefinitions) do
    local card = window.flightContinents[index]
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", window.flightMap, "TOPLEFT",
      index == 1 and 0 or cardWidth + gap, 0)
    card:SetSize(cardWidth, mapHeight)
    if type(card.SetBackdropColor) == "function" then
      if index == 1 then
        card:SetBackdropColor(0.03, 0.14, 0.10, 0.98)
      else
        card:SetBackdropColor(0.04, 0.08, 0.18, 0.98)
      end
    elseif card.bg and type(card.bg.SetColorTexture) == "function" then
      if index == 1 then
        card.bg:SetColorTexture(0.03, 0.14, 0.10, 0.98)
      else
        card.bg:SetColorTexture(0.04, 0.08, 0.18, 0.98)
      end
    end
    renderFlightMapArt(card, continent.id, cardWidth, mapHeight)
    local continentData = type(continents) == "table" and continents[tostring(continent.id)]
      or nil
    if type(continentData) ~= "table" and type(continents) == "table" then
      continentData = continents[continent.id]
    end
    local known = Flight.ContinentHasMasters(continentData)
    card.title:SetText(continent.name)
    card.question:SetShown(not known)
    local continentRows = byContinent[continent.id] or {}
    card.empty:SetShown(#continentRows == 0 and known)
    if #continentRows == 0 and known then
      card.empty:SetText("Captured flight-master rows are unavailable.")
    end
    local markers = card.markers
    for markerIndex, row in ipairs(continentRows) do
      local marker = markers[markerIndex]
      if not marker then
        marker = CreateFrame("Button", nil, card)
        local cardFrameLevel = type(card.GetFrameLevel) == "function"
          and card:GetFrameLevel() or nil
        cardFrameLevel = tonumber(cardFrameLevel or 0)
        if cardFrameLevel and type(marker.SetFrameLevel) == "function" then
          marker:SetFrameLevel(cardFrameLevel + 2)
        end
        marker.icon = marker:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        marker.icon:SetPoint("CENTER", marker, "CENTER", 0, 0)
        marker.icon:SetWidth(20)
        marker.iconTexture = marker:CreateTexture(nil, "OVERLAY")
        marker.iconTexture:SetPoint("CENTER", marker, "CENTER", 0, 0)
        marker.iconTexture:SetSize(16, 16)
        marker.iconTexture:Hide()
        marker.name = marker:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        marker.name:SetPoint("CENTER", marker, "CENTER", 0, 0)
        marker.name:SetJustifyH("LEFT")
        marker.name:SetWordWrap(false)
        marker.name:Hide()
        colorText(marker.icon, { 0.9, 0.9, 0.9 })
        colorText(marker.name, { 1, 1, 1 })
        marker:SetScript("OnEnter", function(self)
          GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
          GameTooltip:AddLine(self.row.name or self.row.location or "Flight master", 1, 1, 1)
          GameTooltip:AddLine(Flight.StatusLabels[self.row.status] or "Unknown", 0.8, 0.8, 0.8)
          GameTooltip:Show()
        end)
        marker:SetScript("OnLeave", function() GameTooltip:Hide() end)
        markers[markerIndex] = marker
      end
      local point = type(row.locations) == "table" and row.locations[1]
      local x = tonumber(point and point.x)
      local y = tonumber(point and point.y)
      if not x or x < 0 or x > 1 then
        x = 0.08 + ((markerIndex - 1) % 10) * 0.09
      end
      if not y or y < 0 or y > 1 then
        y = 0.08 + math.floor((markerIndex - 1) / 10) * 0.08
      end
      marker:SetSize(22, 22)
      marker:ClearAllPoints()
      marker:SetPoint("TOPLEFT", card, "TOPLEFT",
        x * cardWidth - 11, -(38 + y * math.max(1, mapHeight - 46) - 11))
      marker.row = row
      local iconTexture = Flight.StatusTextures[row.status]
      if iconTexture then
        marker.icon:SetText("")
        marker.iconTexture:SetTexture(iconTexture)
        marker.iconTexture:Show()
      else
        marker.iconTexture:Hide()
        marker.icon:SetText(row.status == "notDiscovered" and "!" or "?")
      end
      marker.name:SetText(row.name or row.location or ("Flight master #" .. tostring(row.id)))
      marker:SetScript("OnClick", function()
        local opened, reason = Explorer.ShowOnMap(row.id)
        if opened == false and window.status then
          window.status:SetText(tostring(reason or "Could not open the flight-master location."))
        end
      end)
      marker:Show()
    end
    for markerIndex = #continentRows + 1, #markers do
      markers[markerIndex]:Hide()
    end
    card:Show()
  end
  if snapshotError and window.flightError then
    local detail = tostring(snapshotError)
    if detail ~= lastFlightError then
      lastFlightError = detail
      lastFlightErrorLogged = logLoadError("Flight-path snapshot error", detail)
    end
    window.flightError:SetText(lastFlightErrorLogged
      and "Flight-path data unavailable. See /todotracker log."
      or "Flight-path data unavailable; diagnostic logging is unavailable.")
    window.flightError:Show()
  elseif window.flightError then
    lastFlightError = nil
    lastFlightErrorLogged = nil
    window.flightError:Hide()
  end
end

render = function()
  if not window or windowBuilding then return end
  if pendingRowsSnapshot then
    if not window:IsShown() then return end
    local rows, rowsError = PlannerRows.BuildTabRows(
      pendingRowsSnapshot, abandonQuestLevelText)
    pendingRowsSnapshot = nil
    if rows then plannerRows = rows else setPlannerRowsError(rowsError) end
  end
  updateTabs()
  updateGoalFilters()
  if type(Explorer.RefreshSettings) == "function" then
    Explorer.RefreshSettings()
  end
  if activeTab == "flight" then
    renderFlightPage()
    return
  end
  if isRouteTab() then
    updatePlanStatus()
    updateRouteBuildProgress()
    return
  end
  if activeTab == "general" or activeTab == "nav" or activeTab == "debug" then
    updatePlanStatus()
    return
  end
  local isQuestPage = activeTab == "quests"
  window.questSearchLabel:Hide()
  window.questSearch:Hide()
  window.questSearch:ClearFocus()
  window.status:ClearAllPoints()
  if isQuestPage then
    window.status:SetPoint("LEFT", window.refreshButton, "RIGHT", 8, 0)
  else
    window.status:SetPoint("TOPLEFT", window.sourceNote, "BOTTOMLEFT", 0, -4)
  end
  window.status:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.columnHeader:ClearAllPoints()
  window.columnHeader:SetPoint("TOPLEFT", window.status, "BOTTOMLEFT", 0, -6)
  window.columnHeader:SetPoint("TOPRIGHT", window, "TOPRIGHT", -28, 0)
  window.columnHeader:Show()
  window.scroll:ClearAllPoints()
  window.scroll:SetPoint("TOPLEFT", window.columnHeader, "BOTTOMLEFT", 0, -4)
  window.scroll:SetPoint(
    "BOTTOMRIGHT", window, "BOTTOMRIGHT", -28, 44)
  local columns = TAB_COLUMNS[activeTab]
  local layout = layoutColumns(columns)
  updateColumnHeaders(columns, layout)
  local sourceNote = TAB_SOURCE_NOTES[activeTab]
  window.sourceNote:SetText(sourceNote or "")
  window.sourceNote:SetShown(sourceNote ~= nil)
  window.refreshButton:SetText(plannerRows and "Reload tasks" or "Load tasks")
  if not plannerRows then
    visibleList = { rows = {} }
    for _, rowFrame in ipairs(rowFrames) do rowFrame:Hide() end
    window.entryStatusText = lastError and loadErrorStatus(
      "planner tasks", lastErrorLogged) or "Planner tasks have not been loaded."
    updatePlanStatus()
    window.empty:SetText(lastError and window.entryStatusText
      or "Click Load tasks to prepare the current filtered tasks for the planner.")
    window.empty:Show()
    window.content:SetHeight(1)
    if isQuestPage then
      window.columnHeader:Hide()
      window.scroll:Hide()
    end
    return
  end

  local lastRows = plannerRows[activeTab] or {}
  local displayRows
  if isQuestPage then
    displayRows = filterQuestRows(lastRows, questSearchText)
  else
    displayRows = lastRows
  end
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  local snapshotStale = plannerSnapshotDirty or plannerSnapshotLoading
    or type(plannerInputs) == "table" and plannerInputs.staleReason
  if isQuestPage and not snapshotStale and not questSearchText:match("%S")
    and #(plannerRows.excluded or {}) > 0 then
    local combined = {}
    for _, row in ipairs(displayRows) do combined[#combined + 1] = row end
    for _, row in ipairs(plannerRows.excluded or {}) do combined[#combined + 1] = row end
    displayRows = combined
  end

  visibleList = { rows = displayRows, columns = columns, layout = layout }
  local listHeight = #displayRows * ROW_HEIGHT
  window.content:SetHeight(math.max(1, listHeight))
  if window.scroll.UpdateScrollChildRect then window.scroll:UpdateScrollChildRect() end
  local scrollRange = window.scroll.GetVerticalScrollRange
    and tonumber((window.scroll:GetVerticalScrollRange()))
  local offset = tonumber((window.scroll.GetVerticalScroll
    and window.scroll:GetVerticalScroll()))
  if scrollRange and offset and offset > scrollRange then
    window.scroll:SetVerticalScroll(scrollRange)
  end
  layoutVisibleRows()
  if #displayRows == 0 then
    if isQuestPage and questSearchText:match("%S") then
      window.empty:SetText("No planner tasks match the search.")
    else
      window.empty:SetText("No " .. TAB_EMPTY_LABELS[activeTab] .. " to display.")
    end
    window.empty:Show()
  else
    window.empty:Hide()
  end
  local entryLabel = "planner tasks"
  local entryCount = isQuestPage and questSearchText:match("%S")
    and (tostring(#displayRows) .. " of " .. tostring(#lastRows) .. " " .. entryLabel)
    or (tostring(#displayRows) .. " " .. entryLabel)
  window.entryStatusText = entryCount
    .. (lastWarning and ("; " .. lastWarning) or "")
    .. (activeTab == "quests" and plannerRows.questChainWarning
      and ("; " .. plannerRows.questChainWarning) or "")
    .. (activeTab == "shopping" and plannerRows.shoppingWarning
      and ("; " .. plannerRows.shoppingWarning) or "")
    .. (activeTab == "recipes" and plannerRows.recipeGoalWarning
      and ("; " .. plannerRows.recipeGoalWarning) or "")
    .. (plannerRows.recommendationWarning
      and ("; " .. plannerRows.recommendationWarning) or "")
    .. (type(lastRefreshedAt) == "string" and lastRefreshedAt ~= ""
      and ("; refreshed " .. lastRefreshedAt) or "")
  if isQuestPage then
    window.columnHeader:Hide()
    window.scroll:Hide()
  end
  updatePlanStatus()
end

-- Event reconciliation republishes snapshots often; defer row building until
-- the main explorer or an auxiliary window is visible.
function Explorer.UsePlannerInputSnapshot(snapshot, timings)
  local timingStartedAt = type(timings) == "table"
    and ToDo.RouteEventTraceState.NowMilliseconds()
  local rowsStartedAt = type(timings) == "table"
    and ToDo.RouteEventTraceState.NowMilliseconds()
  local rows, rowsError
  if type(snapshot) ~= "table" or type(snapshot.tasks) ~= "table" then
    rowsError = "The planner task snapshot is unavailable."
  elseif (window and window:IsShown()) or hasVisibleAuxiliaryWindow() then
    rows, rowsError = PlannerRows.BuildTabRows(snapshot, abandonQuestLevelText)
  end
  if type(timings) == "table" then
    timings.explorerRowsMs =
      ToDo.RouteEventTraceState.NowMilliseconds() - rowsStartedAt
  end
  if rowsError then
    setPlannerRowsError(rowsError)
    local renderStartedAt = type(timings) == "table"
      and ToDo.RouteEventTraceState.NowMilliseconds()
    if window then render() end
    if renderAuxiliaryWindows then renderAuxiliaryWindows() end
    if type(timings) == "table" then
      timings.explorerRenderMs =
        ToDo.RouteEventTraceState.NowMilliseconds() - renderStartedAt
      timings.explorerTotalMs =
        ToDo.RouteEventTraceState.NowMilliseconds() - timingStartedAt
    end
    return false, rowsError
  end
  if rows then
    plannerRows, pendingRowsSnapshot = rows, nil
  else
    pendingRowsSnapshot = snapshot
  end
  plannerInputSnapshot = snapshot
  plannerSnapshotLoadProgress = nil
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  plannerSnapshotDirty = type(plannerInputs) == "table"
    and type(plannerInputs.staleReason) == "string"
    and plannerInputs.staleReason ~= ""
  plannerSnapshotDirtyReason = plannerSnapshotDirty
    and plannerInputs.staleReason or nil
  local warnings = {}
  for _, warning in ipairs(type(snapshot.warnings) == "table" and snapshot.warnings or {}) do
    if type(warning) == "string" and warning ~= "" then
      warnings[#warnings + 1] = warning
    end
  end
  lastWarning = #warnings > 0 and table.concat(warnings, " ") or nil
  lastError = nil
  lastErrorLogged = nil
  lastRefreshedAt = type(date) == "function" and date("%H:%M:%S") or ""
  local renderStartedAt = type(timings) == "table"
    and ToDo.RouteEventTraceState.NowMilliseconds()
  if window then render() end
  if renderAuxiliaryWindows then renderAuxiliaryWindows() end
  if type(timings) == "table" then
    timings.explorerRenderMs =
      ToDo.RouteEventTraceState.NowMilliseconds() - renderStartedAt
    timings.explorerTotalMs =
      ToDo.RouteEventTraceState.NowMilliseconds() - timingStartedAt
  end
  return true
end

function Explorer.MarkPlannerInputsDirty(reason)
  plannerSnapshotDirty = true
  plannerSnapshotDirtyReason = reason
    or "Target Goal options changed. Reload tasks before building."
  local routeAnalysis = ToDo.RouteAnalysis
  local buildState = type(routeAnalysis) == "table"
    and type(routeAnalysis.GetBuildState) == "function"
    and routeAnalysis.GetBuildState() or {}
  if buildState.active
    and type(routeAnalysis.CancelBuildForSettingsChange) == "function" then
    routeAnalysis.CancelBuildForSettingsChange(
      "Planning settings changed. Build a plan from the Route tab when inputs are ready.")
  end
  local staleness = ToDo.RouteStaleness
  if type(staleness) == "table" and type(staleness.Mark) == "function" then
    staleness.Mark(plannerSnapshotDirtyReason)
  end
  if window then
    if type(staleness) == "table"
      and type(staleness.UpdateTaskExplorer) == "function" then
      staleness.UpdateTaskExplorer()
    else
      render()
    end
  end
  if renderAuxiliaryWindows then renderAuxiliaryWindows() end
end

local function markRouteSearchOptionChanged(settingName, setterName, value)
  local routeAnalysis = ToDo.RouteAnalysis
  local options = currentTargetGoalOptions()
  local current = options[settingName]
  local same = current == value
  if type(current) == "table" and type(value) == "table" then
    same = true
    for key, selected in pairs(current) do
      if value[key] ~= selected then same = false; break end
    end
    if same then
      for key, selected in pairs(value) do
        if current[key] ~= selected then same = false; break end
      end
    end
  end
  if same then return false end
  local setter = type(routeAnalysis) == "table" and routeAnalysis[setterName]
  if type(setter) ~= "function" then
    window.status:SetText("Route search settings are unavailable.")
    return false
  end
  local changed, changeError = setter(value)
  if changed == nil then
    window.status:SetText(tostring(changeError or "Could not update route search settings."))
    return false
  end
  if changed then
    local reason = "Route search settings changed. Build a plan to use the new settings."
    local buildState = type(routeAnalysis.GetBuildState) == "function"
      and routeAnalysis.GetBuildState() or {}
    if buildState.active
      and type(routeAnalysis.CancelBuildForSettingsChange) == "function" then
      routeAnalysis.CancelBuildForSettingsChange(reason)
    end
    local staleness = ToDo.RouteStaleness
    if type(staleness) == "table"
      and type(staleness.MarkForCurrentRoute) == "function" then
      staleness.MarkForCurrentRoute(reason, "Route search settings changed", false)
    elseif type(staleness) == "table" and type(staleness.Mark) == "function" then
      staleness.Mark(reason, false)
    end
    window.status:SetText(reason)
  end
  render()
  return true
end

local function markRouteGoalChanged(mode, level)
  local routeAnalysis = ToDo.RouteAnalysis
  local target = ToDo.PlanTarget.Normalize(currentTargetGoalOptions().planTarget)
  if target.mode == mode
    and (mode ~= ToDo.PlanTarget.REACH_LEVEL or target.level == tonumber(level)) then
    return false
  end
  local setter = type(routeAnalysis) == "table" and routeAnalysis.SetPlanTarget
  if type(setter) ~= "function" then
    window.status:SetText("Route goal settings are unavailable.")
    return false
  end
  local changed, changeError = setter(mode, level)
  if changed == nil then
    window.status:SetText(tostring(changeError or "Could not update the route goal."))
    return false
  end
  if changed then
    local reason = "Route goal changed. Build a plan to use the new goal."
    local buildState = type(routeAnalysis.GetBuildState) == "function"
      and routeAnalysis.GetBuildState() or {}
    if buildState.active
      and type(routeAnalysis.CancelBuildForSettingsChange) == "function" then
      routeAnalysis.CancelBuildForSettingsChange(reason)
    end
    local staleness = ToDo.RouteStaleness
    if type(staleness) == "table"
      and type(staleness.MarkForCurrentRoute) == "function" then
      staleness.MarkForCurrentRoute(reason, "Route goal changed", false)
    elseif type(staleness) == "table" and type(staleness.Mark) == "function" then
      staleness.Mark(reason, false)
    end
    window.status:SetText(reason)
  end
  render()
  return true
end

loadPlannerTasks = function(buildAfterLoad)
  if not window then return end
  if plannerSnapshotLoading then return end
  local routeAnalysis = ToDo.RouteAnalysis
  if type(routeAnalysis) ~= "table"
    or type(routeAnalysis.BeginBuildPlannerInputSnapshot) ~= "function" then
    setPlannerRowsError("The asynchronous route planner input loader is unavailable.")
    render()
    return
  end
  local buildState = type(routeAnalysis.GetBuildState) == "function"
    and routeAnalysis.GetBuildState() or {}
  if buildState.active then
    if not buildState.paused and not buildState.cancelRequested then
      window.status:SetText("Pause the route build before reloading tasks.")
      return
    end
    if buildState.paused and not buildState.pauseRequested
      and type(routeAnalysis.CancelBuildForSettingsChange) == "function" then
      routeAnalysis.CancelBuildForSettingsChange(
      "Reloading tasks. Build a plan from the Route tab when loading is complete.")
      buildState = routeAnalysis.GetBuildState()
    end
    if buildState.active then
      -- The worker may not stop synchronously (for example, in combat).
      window.status:SetText(
        "Stopping the paused route build before reloading tasks...")
      ToDo.Ports.After(0.25, function() loadPlannerTasks(buildAfterLoad) end)
      return
    end
  end
  plannerSnapshotLoadGeneration = plannerSnapshotLoadGeneration + 1
  local generation = plannerSnapshotLoadGeneration
  plannerSnapshotLoading = true
  plannerSnapshotLoadProgress = "Preparing planner inputs..."
  lastError = nil
  lastErrorLogged = nil
  updatePlanStatus()

  local started, loadError = routeAnalysis.BeginBuildPlannerInputSnapshot(
    function(progress)
      if generation ~= plannerSnapshotLoadGeneration then return end
      plannerSnapshotLoadProgress = type(progress) == "string" and progress ~= ""
        and ("Loading tasks: " .. progress) or "Loading tasks..."
      if window and window.status then
        window.status:SetText(plannerSnapshotLoadProgress)
      end
      if renderAuxiliaryWindows then renderAuxiliaryWindows() end
    end,
    function(snapshot, snapshotError)
      if generation ~= plannerSnapshotLoadGeneration then return end
      plannerSnapshotLoading = false
      plannerSnapshotLoadProgress = nil
      if type(snapshot) ~= "table" then
        setPlannerRowsError(snapshotError or "The planner did not return a task snapshot.")
        render()
        if renderAuxiliaryWindows then renderAuxiliaryWindows() end
        return
      end
      plannerSnapshotDirty = false
      Explorer.UsePlannerInputSnapshot(snapshot)
      if buildAfterLoad and not plannerSnapshotDirty then
        local built, buildError = routeAnalysis.BuildRoute(snapshot)
        if built == false and window and window.status then
          local detail = tostring(buildError or "Could not start the route plan build.")
          local logged = logLoadError("Task Explorer route build error", detail)
          window.status:SetText(logged
            and "Could not build the route. See /todotracker log."
            or "Could not build the route; diagnostic logging is unavailable.")
        end
      elseif buildAfterLoad and window and window.status then
        window.status:SetText(
          "Planner inputs changed while loading. Build the plan again when ready.")
      end

      if renderAuxiliaryWindows then renderAuxiliaryWindows() end
    end)
  if started == false then
    plannerSnapshotLoading = false
    plannerSnapshotLoadProgress = nil
    lastError = tostring(loadError or "Could not start task loading.")
    lastErrorLogged = logLoadError("Task Explorer load error", lastError)
    render()
    if renderAuxiliaryWindows then renderAuxiliaryWindows() end
  end
end

startRoutePlan = function()
  if not window then return end
  if plannerSnapshotLoading then
    window.status:SetText("Wait for task loading to finish before building a plan.")
    return
  end
  local routeAnalysis = ToDo.RouteAnalysis
  if type(routeAnalysis) ~= "table"
    or type(routeAnalysis.BuildRoute) ~= "function" then
    window.status:SetText("Route planning is unavailable.")
    return
  end
  local service = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(service) == "table"
    and type(service.Get) == "function" and service.Get()
  if plannerSnapshotDirty or type(snapshot) ~= "table"
    or service.staleReason then
    loadPlannerTasks(true)
    return
  end
  local started, buildError = routeAnalysis.BuildRoute(snapshot)
  if started ~= true then
    local detail = tostring(buildError or "Could not start the route plan.")
    local logged = logLoadError("Task Explorer route build error", detail)
    window.status:SetText(logged
      and "Could not build the route. See /todotracker log."
      or "Could not build the route; diagnostic logging is unavailable.")
  end
end

local function refresh()
  local service = ToDo.RoutePlannerInputSnapshot
  if type(service) == "table" and type(service.Get) == "function" then
    local snapshot = service.Get()
    if type(snapshot) == "table" then
      Explorer.UsePlannerInputSnapshot(snapshot)
      return
    end
  end
  render()
end

local function renderBlacklist(statusMessage)
  if not blacklistWindow then return end
  local questBlacklist = ToDo.AvailableQuest
  local recipeBlacklist = ToDo.RecipeBlacklist
  if type(questBlacklist) ~= "table"
    or type(questBlacklist.GetBlacklistRows) ~= "function"
    or type(recipeBlacklist) ~= "table"
    or type(recipeBlacklist.GetBlacklistRows) ~= "function" then
    blacklistWindow.status:SetText("Task blacklist is unavailable.")
    return
  end
  local entries = {}
  for _, entry in ipairs(questBlacklist.GetBlacklistRows()) do
    entries[#entries + 1] = {
      kind = "quest",
      id = entry.questID,
      title = entry.title,
    }
  end
  for _, entry in ipairs(recipeBlacklist.GetBlacklistRows()) do
    entries[#entries + 1] = {
      kind = "recipe",
      id = entry.recipeID,
      title = entry.title,
    }
  end
  table.sort(entries, function(first, second)
    if first.kind ~= second.kind then return first.kind < second.kind end
    return first.id < second.id
  end)
  for index, entry in ipairs(entries) do
    local row = blacklistWindow.rows[index]
    if not row then
      row = CreateFrame("Frame", nil, blacklistWindow.content)
      row:SetHeight(26)
      row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      row.label:SetJustifyH("LEFT")
      row.remove = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
      row.remove:SetSize(64, 20)
      row.remove:SetText("Remove")
      blacklistWindow.rows[index] = row
    end
    row.kind = entry.kind
    row.id = entry.id
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", blacklistWindow.content, "TOPLEFT", 4, -(index - 1) * 26)
    row:SetPoint("RIGHT", blacklistWindow.content, "RIGHT", -4, 0)
    row.label:ClearAllPoints()
    row.label:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.label:SetPoint("RIGHT", row.remove, "LEFT", -6, 0)
    local genericQuestTitle = "Quest #" .. tostring(entry.id)
    row.label:SetText(entry.kind == "quest" and entry.title == genericQuestTitle
      and genericQuestTitle
      or string.format("%s: %s (#%d)",
        entry.kind == "recipe" and "Recipe" or "Quest", entry.title, entry.id))
    row.remove:ClearAllPoints()
    row.remove:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.remove:SetScript("OnClick", function(self)
      local selectedRow = self:GetParent()
      local blacklist = selectedRow.kind == "recipe"
        and recipeBlacklist or questBlacklist
      local removed, reason = blacklist.RemoveBlacklist(selectedRow.id)
      if not removed then
        blacklistWindow.status:SetText(tostring(reason
          or "Task was not blacklisted."))
        return
      end
      loadPlannerTasks()
      renderBlacklist()
    end)
    row:Show()
  end
  for index = #entries + 1, #blacklistWindow.rows do
    blacklistWindow.rows[index]:Hide()
  end
  blacklistWindow.content:SetHeight(math.max(1, #entries * 26))
  blacklistWindow.empty:SetShown(#entries == 0)
  blacklistWindow.status:SetText(statusMessage
    or (tostring(#entries) .. " blacklisted tasks"))
end

local function addQuestBlacklistID()
  local blacklist = ToDo.AvailableQuest
  if type(blacklist) ~= "table" or type(blacklist.AddBlacklist) ~= "function" then
    blacklistWindow.status:SetText("Quest blacklist is unavailable.")
    return
  end
  local questID = tonumber(blacklistWindow.questIDInput:GetText())
  local added, reason = blacklist.AddBlacklist(questID)
  if not added then
    blacklistWindow.status:SetText(tostring(reason or "Quest was not blacklisted."))
    return
  end
  blacklistWindow.questIDInput:SetText("")
  blacklistWindow.questIDInput:ClearFocus()
  renderBlacklist("Added Quest #" .. tostring(questID) .. ".")
end

showBlacklist = function()
  if not blacklistWindow then
    local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
    blacklistWindow = CreateFrame("Frame", "ToDoTrackerQuestBlacklist", UIParent, template)
    blacklistWindow:SetSize(460, 390)
    blacklistWindow:SetFrameStrata("DIALOG")
    blacklistWindow:SetClampedToScreen(true)
    createBackdrop(blacklistWindow)
    blacklistWindow:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    blacklistWindow.title = blacklistWindow:CreateFontString(
      nil, "OVERLAY", "GameFontNormalLarge")
    blacklistWindow.title:SetPoint("TOPLEFT", blacklistWindow, "TOPLEFT", 14, -14)
    blacklistWindow.title:SetText("Task Blacklist")
    colorText(blacklistWindow.title, { 0.45, 0.9, 0.8 })
    local close = CreateFrame("Button", nil, blacklistWindow, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", blacklistWindow, "TOPRIGHT", -3, -3)
    blacklistWindow.questIDLabel = blacklistWindow:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    blacklistWindow.questIDLabel:SetPoint(
      "TOPLEFT", blacklistWindow, "TOPLEFT", 14, -45)
    blacklistWindow.questIDLabel:SetText("Quest ID:")
    blacklistWindow.questIDInput =
      CreateFrame("EditBox", nil, blacklistWindow, "InputBoxTemplate")
    blacklistWindow.questIDInput:SetAutoFocus(false)
    blacklistWindow.questIDInput:SetNumeric(true)
    blacklistWindow.questIDInput:SetMaxLetters(10)
    blacklistWindow.questIDInput:SetSize(92, 22)
    blacklistWindow.questIDInput:SetPoint(
      "LEFT", blacklistWindow.questIDLabel, "RIGHT", 5, 0)
    blacklistWindow.questIDInput:SetScript("OnEscapePressed", function(editBox)
      editBox:ClearFocus()
    end)
    blacklistWindow.questIDInput:SetScript("OnEnterPressed", function()
      addQuestBlacklistID()
    end)
    blacklistWindow.addQuestButton =
      CreateFrame("Button", nil, blacklistWindow, "UIPanelButtonTemplate")
    blacklistWindow.addQuestButton:SetSize(82, 22)
    blacklistWindow.addQuestButton:SetPoint(
      "LEFT", blacklistWindow.questIDInput, "RIGHT", 8, 0)
    blacklistWindow.addQuestButton:SetText("Add Quest")
    blacklistWindow.addQuestButton:SetScript("OnClick", addQuestBlacklistID)
    blacklistWindow.status = blacklistWindow:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    blacklistWindow.status:SetPoint("LEFT", blacklistWindow.addQuestButton, "RIGHT", 8, 0)
    blacklistWindow.status:SetPoint("RIGHT", blacklistWindow, "RIGHT", -14, 0)
    blacklistWindow.status:SetJustifyH("LEFT")
    blacklistWindow.scroll = CreateFrame(
      "ScrollFrame", nil, blacklistWindow, "UIPanelScrollFrameTemplate")
    blacklistWindow.scroll:SetPoint("TOPLEFT", blacklistWindow, "TOPLEFT", 12, -74)
    blacklistWindow.scroll:SetPoint("BOTTOMRIGHT", blacklistWindow, "BOTTOMRIGHT", -30, 12)
    blacklistWindow.content = CreateFrame("Frame", nil, blacklistWindow.scroll)
    blacklistWindow.content:SetSize(410, 1)
    blacklistWindow.scroll:SetScrollChild(blacklistWindow.content)
    blacklistWindow.rows = {}
    blacklistWindow.empty = blacklistWindow.content:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    blacklistWindow.empty:SetPoint("TOPLEFT", blacklistWindow.content, "TOPLEFT", 6, -8)
    blacklistWindow.empty:SetText("No quests or recipes are blacklisted.")
    colorText(blacklistWindow.empty, { 0.7, 0.75, 0.8 })
  end
  renderBlacklist()
  blacklistWindow:Show()
  blacklistWindow:Raise()
end

local function createRadioGroup(parent, modes, x, y, onSelect)
  local radios = {}
  local offset = x
  for index, mode in ipairs(modes) do
    local value = mode.id or mode.seconds
    local radio = CreateFrame("CheckButton", nil, parent, "UIRadioButtonTemplate")
    radio:SetSize(22, 22)
    radio:SetPoint("TOPLEFT", parent, "TOPLEFT", offset, y)
    radio.label = radio:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    radio.label:SetPoint("LEFT", radio, "RIGHT", 1, 0)
    radio.label:SetText(mode.label)
    local measuredWidth = type(radio.label.GetStringWidth) == "function"
      and radio.label:GetStringWidth()
    local labelWidth = type(measuredWidth) == "number" and measuredWidth > 0
      and measuredWidth
      or #mode.label * 7
    radio.label:SetWidth(labelWidth)
    radio.labelWidth = labelWidth
    radio:SetScript("OnClick", function()
      onSelect(value)
    end)
    radios[value] = radio
    offset = offset + 22 + labelWidth + 10
  end
  return radios
end

local function createSelectionDropdown(parent, modes, width, onSelect)
  local dropdown = CreateFrame("Frame", nil, parent, "UIDropDownMenuTemplate")
  local function modeText(mode)
    if type(mode.colorCode) == "string" then
      return mode.colorCode .. tostring(mode.label or "") .. "|r"
    end
    return mode.label
  end
  if type(UIDropDownMenu_SetWidth) == "function" then
    UIDropDownMenu_SetWidth(dropdown, width)
  end
  if type(UIDropDownMenu_Initialize) == "function" then
    UIDropDownMenu_Initialize(dropdown, function()
      for _, mode in ipairs(modes) do
        local info = UIDropDownMenu_CreateInfo()
        local value = mode.id or mode.seconds
        info.text = modeText(mode)
        info.value = value
        info.func = function()
          dropdown:SetSelection(value)
          onSelect(value)
        end
        info.checked = dropdown.selectedValue == value
        UIDropDownMenu_AddButton(info)
      end
    end)
  end
  function dropdown:SetSelection(value)
    self.selectedValue = value
    self.selectedLabel = nil
    for _, mode in ipairs(modes) do
      if (mode.id or mode.seconds) == value then
        self.selectedLabel = modeText(mode)
        break
      end
    end
    if type(UIDropDownMenu_SetSelectedValue) == "function" then
      UIDropDownMenu_SetSelectedValue(self, value)
    end
    if type(UIDropDownMenu_SetText) == "function" then
      UIDropDownMenu_SetText(self, self.selectedLabel or "")
    end
  end
  function dropdown:SetModes(value)
    if type(value) ~= "table" then return false end
    modes = value
    local found = false
    for _, mode in ipairs(modes) do
      if (mode.id or mode.seconds) == self.selectedValue then
        found = true
        break
      end
    end
    if not found then self:SetSelection(modes[1] and (modes[1].id or modes[1].seconds)) end
    return true
  end
  function dropdown:SetSelectionEnabled(enabled)
    local setEnabled
    if enabled then setEnabled = UIDropDownMenu_EnableDropDown
    else setEnabled = UIDropDownMenu_DisableDropDown end
    if type(setEnabled) == "function" then
      setEnabled(self)
    elseif type(self.Button) == "table" or type(self.Button) == "userdata" then
      if enabled and type(self.Button.Enable) == "function" then
        self.Button:Enable()
      elseif not enabled and type(self.Button.Disable) == "function" then
        self.Button:Disable()
      end
    elseif enabled and type(self.Enable) == "function" then
      self:Enable()
    elseif not enabled and type(self.Disable) == "function" then
      self:Disable()
    end
  end
  return dropdown
end

local function auxiliarySnapshotStale()
  local inputs = ToDo.RoutePlannerInputSnapshot
  return plannerSnapshotDirty or plannerSnapshotLoading
    or type(inputs) == "table" and inputs.staleReason
end

local function zoneNavigationStatus(zone)
  if zone.status == "notReady" then
    return "NOT READY"
  elseif zone.status == "complete" then
    return "COMPLETE"
  elseif zone.status == "hub" then
    return "HUB"
  elseif zone.status == "later" then
    return "LATER"
  end
  return "READY"
end

local function renderZoneGuideNavigation(frame, zones)
  if not frame.zoneNavScroll or not frame.zoneNavContent then return end
  local scrollWidth = tonumber(frame.zoneNavScroll:GetWidth())
  local contentWidth = math.max(1, (scrollWidth and scrollWidth > 0
    and scrollWidth or 205) - 18)
  local buttonHeight = 48
  frame.zoneNavContent:SetWidth(contentWidth)
  frame.zoneNavContent:SetHeight(math.max(1, #zones * buttonHeight))

  for index, zone in ipairs(zones) do
    local button = frame.zoneNavButtons[index]
    if not button then
      button = CreateFrame("Button", nil, frame.zoneNavContent)
      button.background = button:CreateTexture(nil, "BACKGROUND")
      button.background:SetAllPoints()
      button.name = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      button.name:SetPoint("TOPLEFT", button, "TOPLEFT", 8, -4)
      button.name:SetPoint("RIGHT", button, "RIGHT", -8, 0)
      button.name:SetHeight(26)
      button.name:SetJustifyH("LEFT")
      button.name:SetWordWrap(true)
      button.status = button:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      button.status:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 8, 4)
      button.status:SetPoint("RIGHT", button, "RIGHT", -8, 0)
      button.status:SetJustifyH("LEFT")
      button:SetScript("OnClick", function(self)
        frame.selectedZone = self.zoneID
        if frame.scroll then frame.scroll:SetVerticalScroll(0) end
        if renderAuxiliaryWindows then renderAuxiliaryWindows() end
      end)
      frame.zoneNavButtons[index] = button
    end
    button.zoneID = tostring(zone.id)
    button:ClearAllPoints()
    button:SetPoint("TOPLEFT", frame.zoneNavContent, "TOPLEFT", 0,
      -(index - 1) * buttonHeight)
    button:SetSize(contentWidth, buttonHeight - 3)
    button.name:SetText(zoneGuideTitle(zone))
    button.status:SetText(zoneNavigationStatus(zone))
    if zone.status == "notReady" then
      button.background:SetColorTexture(0.27, 0.10, 0.11, 0.9)
      button.status:SetTextColor(1, 0.55, 0.5)
    elseif zone.status == "complete" then
      button.background:SetColorTexture(0.18, 0.19, 0.21, 0.9)
      button.status:SetTextColor(0.68, 0.72, 0.76)
    elseif zone.status == "hub" then
      button.background:SetColorTexture(0.12, 0.17, 0.23, 0.9)
      button.status:SetTextColor(0.66, 0.82, 0.96)
    elseif zone.status == "later" then
      button.background:SetColorTexture(0.19, 0.18, 0.14, 0.9)
      button.status:SetTextColor(0.9, 0.78, 0.48)
    else
      local strength = zone.greenStrength or 0.5
      button.background:SetColorTexture(
        0.045 + strength * 0.025, 0.13 + strength * 0.26, 0.08 + strength * 0.04, 0.9)
      button.status:SetTextColor(0.65, 0.95, 0.72)
    end
    if button.zoneID == frame.selectedZone then
      button.background:SetColorTexture(0.12, 0.24, 0.32, 1)
      button.name:SetTextColor(0.72, 0.9, 1)
    else
      button.name:SetTextColor(0.9, 0.92, 0.95)
    end
    button:Show()
  end
  for index = #zones + 1, #frame.zoneNavButtons do
    frame.zoneNavButtons[index]:Hide()
  end
  if frame.zoneNavScroll.UpdateScrollChildRect then
    frame.zoneNavScroll:UpdateScrollChildRect()
  end
end

local function renderAuxiliaryWindow(frame)
  if not frame or not frame:IsShown() or not frame.content then return end
  local zonePrep = frame.viewKind == "zonePrep"
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  local staleReason = type(plannerInputs) == "table" and plannerInputs.staleReason
  local zoneOptions = zonePrep and plannerRows
    and plannerRows.zonePrepZones or {}
  local allRows = plannerRows and plannerRows[frame.viewKind] or {}
  local rows = {}
  if not (frame.viewKind == "abandon" and auxiliarySnapshotStale()) then
    for _, row in ipairs(allRows) do
      rows[#rows + 1] = row
    end
  end
  local zonePrepItemCount = #rows
  local zonePrepContentHeight
  if zonePrep then
    frame.onZonePrepSectionToggle = function(sectionID)
      frame.collapsedSections = frame.collapsedSections or {}
      frame.collapsedSections[sectionID] = not frame.collapsedSections[sectionID]
      renderAuxiliaryWindow(frame)
    end
    local selectedZone
    for _, zone in ipairs(zoneOptions) do
      if tostring(zone.id) == frame.selectedZone then
        selectedZone = zone
        break
      end
    end
    if not selectedZone then
      selectedZone = zoneOptions[1]
      local selectedZoneID = selectedZone and tostring(selectedZone.id) or nil
      local selectionChanged = frame.selectedZone ~= selectedZoneID
      frame.selectedZone = selectedZoneID
      if selectionChanged and frame.scroll then
        frame.scroll:SetVerticalScroll(0)
      end
    end
    local selectedZoneRows = {}
    if selectedZone then
      local selectedZoneID = tostring(selectedZone.id)
      for _, row in ipairs(rows) do
        if tostring(row.zoneID) == selectedZoneID then
          selectedZoneRows[#selectedZoneRows + 1] = row
        end
      end
    end
    zonePrepItemCount = #selectedZoneRows
    rows, zonePrepContentHeight = buildZonePrepDisplayRows(
      selectedZoneRows, frame.collapsedSections,
      selectedZone and { selectedZone } or {})
    renderZoneGuideNavigation(frame, zoneOptions)
    frame.nextStop:SetText(nextStopSummary())
    frame.nextStop:Show()
  end

  frame.refreshButton:SetText(plannerSnapshotLoading and "Loading..." or "Reload tasks")
  frame.refreshButton:SetEnabled(not plannerSnapshotLoading)
  if plannerSnapshotLoading then
    frame.status:SetText(plannerSnapshotLoadProgress or "Loading planner tasks...")
  elseif not plannerRows then
    frame.status:SetText(lastError and loadErrorStatus("planner tasks", lastErrorLogged)
      or "Planner tasks have not been loaded.")
  elseif auxiliarySnapshotStale() then
    frame.status:SetText(plannerSnapshotDirtyReason or staleReason
      or "Planner tasks are stale. Reload tasks to refresh this window.")
  else
    local detail = zonePrep and (tostring(zonePrepItemCount) .. " zone info items")
      or (tostring(#rows) .. " abandon suggestions")
    if zonePrep and plannerRows.zonePrepWarning then
      detail = detail .. "; " .. plannerRows.zonePrepWarning
    end
    if lastWarning then detail = detail .. "; " .. lastWarning end
    if frame.viewKind == "abandon" and plannerRows.recommendationWarning then
      detail = detail .. "; " .. plannerRows.recommendationWarning
    end
    frame.status:SetText(detail)
  end

  local scrollTop
  local columns, layout
  if zonePrep then
    frame.columnHeader:Hide()
    frame.zoneLabel:Show()
    frame.zoneLabel:ClearAllPoints()
    frame.zoneLabel:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -54)
    frame.zoneLabel:SetText("Zones")
    frame.status:ClearAllPoints()
    frame.status:SetPoint("LEFT", frame.zoneLabel, "RIGHT", 12, 0)
    frame.status:SetPoint("RIGHT", frame, "RIGHT", -18, 0)
    frame.zoneNavScroll:ClearAllPoints()
    frame.zoneNavScroll:SetPoint("TOPLEFT", frame.nextStop, "BOTTOMLEFT", 0, -6)
    frame.zoneNavScroll:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 16, 44)
    frame.zoneNavScroll:SetWidth(214)
    frame.zoneNavScroll:Show()
    frame.scroll:ClearAllPoints()
    frame.scroll:SetPoint("TOPLEFT", frame.zoneNavScroll, "TOPRIGHT", 8, 0)
    frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -28, 44)
    columns, layout = {}, {}
  else
    frame.zoneLabel:Hide()
    frame.nextStop:Hide()
    frame.zoneNavScroll:Hide()
    frame.status:ClearAllPoints()
    frame.status:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -56)
    frame.status:SetPoint("RIGHT", frame, "RIGHT", -18, 0)
    frame.columnHeader:ClearAllPoints()
    frame.columnHeader:SetPoint("TOPLEFT", frame.status, "BOTTOMLEFT", 0, -6)
    frame.columnHeader:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -28, 0)
    frame.columnHeader:SetHeight(22)
    frame.columnHeader:Show()
    columns = TAB_COLUMNS.abandon
    layout = layoutColumns(columns, frame)
    updateColumnHeaders(columns, layout, frame)
    scrollTop = frame.columnHeader
  end

  if not zonePrep then
    frame.scroll:ClearAllPoints()
    frame.scroll:SetPoint("TOPLEFT", scrollTop, "BOTTOMLEFT", 0, -4)
    frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -28, 44)
  end
  local scrollWidth = tonumber(frame.scroll:GetWidth())
  frame.content:SetWidth(scrollWidth and scrollWidth > 0
    and scrollWidth or math.max(1, frame:GetWidth() - 48))
  local contentHeight = zonePrep and zonePrepContentHeight or #rows * ROW_HEIGHT
  frame.content:SetHeight(math.max(1, contentHeight or 0))
  if frame.scroll.UpdateScrollChildRect then frame.scroll:UpdateScrollChildRect() end
  local scrollRange = frame.scroll.GetVerticalScrollRange
    and tonumber(frame.scroll:GetVerticalScrollRange())
  local offset = frame.scroll.GetVerticalScroll
    and tonumber(frame.scroll:GetVerticalScroll())
  if scrollRange and offset and offset > scrollRange then
    frame.scroll:SetVerticalScroll(scrollRange)
  end
  layoutRows(frame, rows, columns, layout, frame.rowFrames, zonePrep)
  if #rows == 0 then
    if frame.viewKind == "abandon" and auxiliarySnapshotStale() then
      frame.empty:SetText("Abandon suggestions are stale. Reload tasks to refresh them.")
    elseif not plannerRows then
      frame.empty:SetText("Load planner tasks to view this window.")
    else
      frame.empty:SetText(zonePrep
        and "No zones with planner tasks or recipe reminders."
        or "No eligible nearby quests found.")
    end
    frame.empty:Show()
  else
    frame.empty:Hide()
  end
end

renderAuxiliaryWindows = function()
  for _, frame in pairs(auxiliaryWindows) do renderAuxiliaryWindow(frame) end
end

local function createAuxiliaryWindow(viewKind)
  local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
  local name = viewKind == "zonePrep"
    and "ToDoTrackerZonePrepWindow" or "ToDoTrackerAbandonWindow"
  local frame = CreateFrame("Frame", name, UIParent, template)
  frame.viewKind = viewKind
  frame.rowFrames = {}
  frame.columnLabels = {}
  frame.selectedZone = nil
  frame.collapsedSections = {}
  frame:SetSize(viewKind == "zonePrep" and 1120 or 1060, 700)
  frame:SetFrameStrata("DIALOG")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  if viewKind == "zonePrep" then
    if type(frame.SetResizable) == "function" then frame:SetResizable(true) end
    if type(frame.SetResizeBounds) == "function" then
      frame:SetResizeBounds(900, 600, 1600, 1000)
    else
      if type(frame.SetMinResize) == "function" then frame:SetMinResize(900, 600) end
      if type(frame.SetMaxResize) == "function" then frame:SetMaxResize(1600, 1000) end
    end
  end
  frame:EnableMouse(true)
  createBackdrop(frame)
  frame:SetPoint("CENTER", UIParent, "CENTER",
    viewKind == "zonePrep" and -80 or 80, 0)

  frame.header = CreateFrame("Frame", nil, frame)
  frame.header:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -8)
  frame.header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -8)
  frame.header:SetHeight(38)
  frame.header:EnableMouse(true)
  frame.header:RegisterForDrag("LeftButton")
  frame.header:SetScript("OnDragStart", function() frame:StartMoving() end)
  frame.header:SetScript("OnDragStop", function() frame:StopMovingOrSizing() end)
  frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  frame.title:SetPoint("LEFT", frame.header, "LEFT", 10, 0)
  frame.title:SetText(viewKind == "zonePrep" and "Zone Guide" or "Abandon Quests")
  colorText(frame.title, { 0.45, 0.9, 0.8 })
  frame.close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -3, -3)
  if viewKind == "zonePrep" then
    frame.resizeGrip = CreateFrame("Button", nil, frame)
    frame.resizeGrip:SetSize(16, 16)
    frame.resizeGrip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -7, 7)
    frame.resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    frame.resizeGrip:SetHighlightTexture(
      "Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    frame.resizeGrip:RegisterForDrag("LeftButton")
    frame.resizeGrip:SetScript("OnDragStart", function()
      frame:StartSizing("BOTTOMRIGHT")
    end)
    frame.resizeGrip:SetScript("OnDragStop", function()
      frame:StopMovingOrSizing()
      renderAuxiliaryWindow(frame)
    end)
  end

  frame.zoneLabel = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  frame.zoneLabel:SetText("Zones")
  colorText(frame.zoneLabel, { 0.45, 0.9, 0.8 })
  frame.nextStop = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.nextStop:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, -76)
  frame.nextStop:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -18, -76)
  frame.nextStop:SetHeight(30)
  frame.nextStop:SetJustifyH("LEFT")
  frame.nextStop:SetJustifyV("TOP")
  frame.nextStop:SetWordWrap(true)
  colorText(frame.nextStop, { 0.72, 0.9, 0.78 })
  frame.nextStop:Hide()
  frame.zoneNavScroll = CreateFrame(
    "ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  frame.zoneNavContent = CreateFrame("Frame", nil, frame.zoneNavScroll)
  frame.zoneNavScroll:SetScrollChild(frame.zoneNavContent)
  frame.zoneNavButtons = {}

  frame.status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.status:SetJustifyH("LEFT")
  frame.status:SetWordWrap(true)
  colorText(frame.status, { 0.7, 0.75, 0.8 })
  frame.columnHeader = CreateFrame("Frame", nil, frame)
  frame.columnLabels = {}
  frame.scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  frame.content = CreateFrame("Frame", nil, frame.scroll)
  frame.scroll:SetScrollChild(frame.content)
  frame.empty = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  frame.empty:SetPoint("CENTER", frame, "CENTER", 0, -20)
  frame.empty:SetTextColor(0.7, 0.75, 0.8)
  frame.empty:Hide()
  frame.refreshButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  frame.refreshButton:SetSize(112, 24)
  frame.refreshButton:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 16, 12)
  frame.refreshButton:SetText("Reload tasks")
  frame.refreshButton:SetScript("OnClick", function()
    if not plannerSnapshotLoading then loadPlannerTasks(false) end
  end)
  frame.scroll:SetScript("OnVerticalScroll", function()
    renderAuxiliaryWindow(frame)
  end)
  frame:SetScript("OnSizeChanged", function()
    renderAuxiliaryWindow(frame)
  end)
  frame:SetScript("OnShow", function()
    renderAuxiliaryWindow(frame)
  end)
  frame:Hide()
  UISpecialFrames = UISpecialFrames or {}
  UISpecialFrames[#UISpecialFrames + 1] = name
  auxiliaryWindows[viewKind] = frame
  return frame
end

local function openAuxiliaryWindow(viewKind)
  if not window then createWindow() end
  local frame = auxiliaryWindows[viewKind] or createAuxiliaryWindow(viewKind)
  frame:Show()
  frame:Raise()
  local service = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(service) == "table" and type(service.Get) == "function"
    and service.Get()
  if type(snapshot) == "table" then
    Explorer.UsePlannerInputSnapshot(snapshot)
  elseif not plannerRows and not plannerSnapshotLoading then
    loadPlannerTasks(false)
  else
    renderAuxiliaryWindow(frame)
  end
  return frame
end

function Explorer.OpenZonePrep()
  return openAuxiliaryWindow("zonePrep")
end

function Explorer.OpenAbandons()
  return openAuxiliaryWindow("abandon")
end

local function createMultiSelectionDropdown(parent, modes, width, onSelect)
  local dropdown = CreateFrame("Frame", nil, parent, "UIDropDownMenuTemplate")
  if type(UIDropDownMenu_SetWidth) == "function" then
    UIDropDownMenu_SetWidth(dropdown, width)
  end
  function dropdown:SetSelections(value)
    self.selectedValues = ToDo.RouteSettings.NormalizeQuestObjectiveSources(value)
    local labels, selectedCount = {}, 0
    for _, mode in ipairs(modes) do
      if self.selectedValues[mode.id] then
        selectedCount = selectedCount + 1
        labels[#labels + 1] = mode.label
      end
    end
    if selectedCount == #modes then
      self.selectedLabel = "All sources"
    elseif selectedCount == 0 then
      self.selectedLabel = "No sources"
    else
      self.selectedLabel = table.concat(labels, ", ")
    end
    if type(UIDropDownMenu_SetText) == "function" then
      UIDropDownMenu_SetText(self, self.selectedLabel)
    end
  end
  function dropdown:SetSelectionEnabled(enabled)
    local setEnabled
    if enabled then setEnabled = UIDropDownMenu_EnableDropDown
    else setEnabled = UIDropDownMenu_DisableDropDown end
    if type(setEnabled) == "function" then
      setEnabled(self)
    elseif type(self.Button) == "table" or type(self.Button) == "userdata" then
      if enabled and type(self.Button.Enable) == "function" then
        self.Button:Enable()
      elseif not enabled and type(self.Button.Disable) == "function" then
        self.Button:Disable()
      end
    elseif enabled and type(self.Enable) == "function" then
      self:Enable()
    elseif not enabled and type(self.Disable) == "function" then
      self:Disable()
    end
  end
  if type(UIDropDownMenu_Initialize) == "function" then
    UIDropDownMenu_Initialize(dropdown, function(_, level)
      if level and level ~= 1 then return end
      for _, mode in ipairs(modes) do
        local sourceID, sourceLabel = mode.id, mode.label
        local info = UIDropDownMenu_CreateInfo()
        info.text = sourceLabel
        info.value = sourceID
        info.isNotRadio = true
        info.keepShownOnClick = true
        info.checked = function()
          return dropdown.selectedValues
            and dropdown.selectedValues[sourceID] == true
        end
        info.func = function()
          local selections = {}
          for _, option in ipairs(modes) do
            selections[option.id] = dropdown.selectedValues[option.id] == true
          end
          selections[sourceID] = not selections[sourceID]
          if onSelect(selections) ~= false then dropdown:SetSelections(selections) end
        end
        UIDropDownMenu_AddButton(info, level or 1)
      end
    end)
  end
  return dropdown
end

createWindow = function()
  windowBuilding = true
  local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
  window = CreateFrame("Frame", "ToDoTrackerTaskExplorer", UIParent, template)
  window:SetSize(960, 780)
  window:SetFrameStrata("DIALOG")
  window:SetClampedToScreen(true)
  window:SetMovable(true)
  if type(window.SetResizable) == "function" then window:SetResizable(true) end
  if type(window.SetResizeBounds) == "function" then
    window:SetResizeBounds(900, 700, 1400, 1000)
  else
    if type(window.SetMinResize) == "function" then window:SetMinResize(900, 700) end
    if type(window.SetMaxResize) == "function" then window:SetMaxResize(1400, 1000) end
  end
  window:EnableMouse(true)
  createBackdrop(window)
  window:SetPoint("CENTER", UIParent, "CENTER", 0, 0)

  window.header = CreateFrame("Frame", nil, window)
  window.header:SetPoint("TOPLEFT", window, "TOPLEFT", 8, -8)
  window.header:SetPoint("TOPRIGHT", window, "TOPRIGHT", -8, -8)
  window.header:SetHeight(38)
  window.header:EnableMouse(true)
  window.header:RegisterForDrag("LeftButton")
  window.header:SetScript("OnDragStart", function() window:StartMoving() end)
  window.header:SetScript("OnDragStop", function() window:StopMovingOrSizing() end)
  window.title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  window.title:SetPoint("LEFT", window.header, "LEFT", 10, 0)
  window.title:SetText("Settings")
  colorText(window.title, { 0.45, 0.9, 0.8 })
  window.close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
  window.close:SetPoint("TOPRIGHT", window, "TOPRIGHT", -3, -3)

  window.tabs = {}
  local tabOffset = 14
  for _, tabID in ipairs(TAB_ORDER) do
    local button = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    local width = tabID == "skills" and 112 or tabID == "general" and 100 or 92
    button:SetSize(width, 24)
    button:SetPoint("TOPLEFT", window, "TOPLEFT", tabOffset, -52)
    tabOffset = tabOffset + width + 4
    button:SetText(TAB_LABELS[tabID])
    button.label = button:GetFontString()
    button:SetScript("OnClick", function()
      activeTab = tabID
      render()
    end)
    window.tabs[tabID] = button
  end
  window.generalSettingsPanel = CreateFrame("Frame", nil, window)
  window.generalSettingsPanel:SetPoint(
    "TOPLEFT", window, "TOPLEFT", 16, -84)
  window.generalSettingsPanel:SetPoint(
    "BOTTOMRIGHT", window, "BOTTOMRIGHT", -16, 44)
  window.generalSettingsPanel:Hide()
  window.navSettingsPanel = CreateFrame("Frame", nil, window)
  window.navSettingsPanel:SetPoint(
    "TOPLEFT", window, "TOPLEFT", 16, -84)
  window.navSettingsPanel:SetPoint(
    "BOTTOMRIGHT", window, "BOTTOMRIGHT", -16, 44)
  window.navSettingsPanel:Hide()
  window.routeSettingsPanel = CreateFrame("Frame", nil, window)
  window.routeSettingsPanel:SetPoint(
    "TOPLEFT", window, "TOPLEFT", 470, -84)
  window.routeSettingsPanel:SetPoint(
    "BOTTOMRIGHT", window, "BOTTOMRIGHT", -16, 44)
  window.routeSettingsPanel:Hide()
  window.questSettingsPanel = CreateFrame("Frame", nil, window)
  window.questSettingsPanel:SetPoint(
    "TOPLEFT", window, "TOPLEFT", 470, -106)
  window.questSettingsPanel:SetPoint(
    "BOTTOMRIGHT", window, "BOTTOMRIGHT", -16, 44)
  window.questSettingsPanel:Hide()
  window.debugSettingsPanel = CreateFrame("Frame", nil, window)
  window.debugSettingsPanel:SetPoint(
    "TOPLEFT", window, "TOPLEFT", 16, -84)
  window.debugSettingsPanel:SetPoint(
    "BOTTOMRIGHT", window, "BOTTOMRIGHT", -16, 44)
  window.debugSettingsPanel:Hide()
  window.taskListOrderingTimingHeading =
    window.debugSettingsPanel:CreateFontString(
      nil, "OVERLAY", "GameFontNormalSmall")
  window.taskListOrderingTimingHeading:SetPoint(
    "TOPLEFT", window.debugSettingsPanel, "TOPLEFT", 0, -8)
  window.taskListOrderingTimingHeading:SetText("Task List ordering")
  colorText(window.taskListOrderingTimingHeading, { 0.45, 0.9, 0.8 })
  local function createTimingInput(label, x, setting, setter)
    local text = window.debugSettingsPanel:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", window.debugSettingsPanel, "TOPLEFT", x, -34)
    text:SetText(label)
    local input = CreateFrame("EditBox", nil, window.debugSettingsPanel, "InputBoxTemplate")
    input:SetAutoFocus(false)
    input:SetNumeric(true)
    input:SetMaxLetters(4)
    input:SetSize(64, 22)
    input:SetPoint("TOPLEFT", text, "BOTTOMLEFT", 0, -6)
    local function commit(edit)
      local routeAnalysis = ToDo.RouteAnalysis
      local get = type(routeAnalysis) == "table"
        and routeAnalysis.GetIncrementalWorkTimingSettings
      if type(routeAnalysis) ~= "table" or type(setter) ~= "function"
        or type(get) ~= "function" then
        window.status:SetText("Task List ordering timing settings are unavailable.")
        return false
      end
      local current = get()
      if type(current) == "table" and tonumber(edit:GetText()) == current[setting] then
        edit:SetText(tostring(current[setting]))
        return true
      end
      local saved, result = setter(edit:GetText())
      if saved ~= true then
        window.status:SetText(tostring(result or "Could not update the timing setting."))
        local latest = get()
        if type(latest) == "table" then
          edit:SetText(tostring(latest[setting]))
        end
        return false
      end
      edit:SetText(tostring(result))
      window.status:SetText(label .. " set to " .. tostring(result) .. " ms.")
      return true
    end
    input:SetScript("OnEnterPressed", function(edit)
      commit(edit)
      edit:ClearFocus()
    end)
    input:SetScript("OnEditFocusLost", commit)
    input:SetScript("OnEscapePressed", function(edit)
      local routeAnalysis = ToDo.RouteAnalysis
      local get = type(routeAnalysis) == "table"
        and routeAnalysis.GetTaskListOrderingTimingSettings
      local current = type(get) == "function" and get()
      if type(current) == "table" then
        edit:SetText(tostring(current[setting]))
      end
      edit:ClearFocus()
    end)
    return input
  end
  window.taskListOrderingWorkBudgetInput = createTimingInput(
    "Work budget per callback (ms)",
    0,
    "workBudgetMS",
    ToDo.RouteAnalysis and ToDo.RouteAnalysis.SetIncrementalWorkBudgetMS)
  window.taskListOrderingTimerDelayInput = createTimingInput(
    "Delay between callbacks (ms)",
    484,
    "timerDelayMS",
    ToDo.RouteAnalysis and ToDo.RouteAnalysis.SetIncrementalWorkTimerDelayMS)
  window.taskListOrderingTimingNote =
    window.debugSettingsPanel:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
  window.taskListOrderingTimingNote:SetPoint(
    "TOPLEFT", window.debugSettingsPanel, "TOPLEFT", 0, -88)
  window.taskListOrderingTimingNote:SetWidth(900)
  window.taskListOrderingTimingNote:SetHeight(32)
  window.taskListOrderingTimingNote:SetJustifyH("LEFT")
  window.taskListOrderingTimingNote:SetWordWrap(true)
  window.taskListOrderingTimingNote:SetText(
    "Task List loading, ordering, and route builds yield after the work budget, "
      .. "then wait for the configured delay; changes apply to active jobs. "
      .. "Budget: 1-100 ms (default 30). Delay: 0-1000 ms (default 0).")
  colorText(window.taskListOrderingTimingNote, { 0.7, 0.75, 0.8 })
  window.allTasksRadio = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
  window.allTasksRadio:SetSize(22, 22)
  window.allTasksRadio:SetPoint("TOPLEFT", window, "TOPLEFT", 12, -79)
  window.allTasksRadio.label =
    window.allTasksRadio:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.allTasksRadio.label:SetPoint("LEFT", window.allTasksRadio, "RIGHT", 1, 0)
  window.allTasksRadio.label:SetText("Complete all tasks")
  window.allTasksRadio:SetScript("OnClick", function()
    markRouteGoalChanged(ToDo.PlanTarget.ALL_TASKS)
  end)
  window.reachLevelRadio = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
  window.reachLevelRadio:SetSize(22, 22)
  window.reachLevelRadio:SetPoint("TOPLEFT", window, "TOPLEFT", 190, -79)
  window.reachLevelRadio.label =
    window.reachLevelRadio:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.reachLevelRadio.label:SetPoint("LEFT", window.reachLevelRadio, "RIGHT", 1, 0)
  window.reachLevelRadio.label:SetText("Reach level")
  window.reachLevelRadio:SetScript("OnClick", function()
    local target = ToDo.PlanTarget.Normalize(
      currentTargetGoalOptions().planTarget)
    markRouteGoalChanged(ToDo.PlanTarget.REACH_LEVEL, target.level)
  end)
  window.targetLevelInput = CreateFrame("EditBox", nil, window, "InputBoxTemplate")
  window.targetLevelInput:SetAutoFocus(false)
  window.targetLevelInput:SetNumeric(true)
  window.targetLevelInput:SetMaxLetters(2)
  window.targetLevelInput:SetSize(42, 22)
  window.targetLevelInput:SetPoint("LEFT", window.reachLevelRadio, "LEFT", 135, 0)
  window.targetLevelInput:SetScript("OnEnterPressed", function(edit)
    markRouteGoalChanged(ToDo.PlanTarget.REACH_LEVEL, edit:GetText())
    edit:ClearFocus()
  end)
  window.targetLevelInput:SetScript("OnEditFocusLost", function(edit)
    local options = currentTargetGoalOptions()
    local target = ToDo.PlanTarget.Normalize(options.planTarget)
    if target.mode == ToDo.PlanTarget.REACH_LEVEL
      and tonumber(edit:GetText()) == target.level then return end
    local apply = edit:GetScript("OnEnterPressed")
    if type(apply) == "function" then apply(edit) end
  end)
  window.targetLevelInput:SetScript("OnEscapePressed", function(edit)
    local target = ToDo.PlanTarget.Normalize(
      currentTargetGoalOptions().planTarget)
    edit:SetText(tostring(target.level))
    edit:ClearFocus()
  end)
  window.horizonLabel = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.horizonLabel:SetPoint("TOPLEFT", window, "TOPLEFT", 500, -104)
  window.horizonLabel:SetWidth(420)
  window.horizonLabel:SetJustifyH("LEFT")
  window.horizonSlider = CreateFrame("Slider", nil, window, "OptionsSliderTemplate")
  window.horizonSlider:SetSize(420, 18)
  window.horizonSlider:SetPoint("TOPLEFT", window, "TOPLEFT", 500, -128)
  window.horizonSlider:SetMinMaxValues(-5, 5)
  window.horizonSlider:SetValueStep(1)
  window.horizonSlider:SetObeyStepOnDrag(true)
  window.horizonSlider:SetScript("OnValueChanged", function(slider, value)
    markTaskInputOptionsChanged(function()
      return ToDo.RouteAnalysis.SetPlanningHorizonLevels(math.floor(value + 0.5))
    end)
  end)
  window.questXPFilterLabel = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.questXPFilterLabel:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -104)
  window.questXPFilterLabel:SetWidth(420)
  window.questXPFilterLabel:SetJustifyH("LEFT")
  window.questXPFilterSlider = CreateFrame("Slider", nil, window, "OptionsSliderTemplate")
  window.questXPFilterSlider:SetSize(420, 18)
  window.questXPFilterSlider:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -128)
  window.questXPFilterSlider:SetMinMaxValues(1, #ToDo.RouteConstraints.MinimumQuestXPPercentages)
  window.questXPFilterSlider:SetValueStep(1)
  window.questXPFilterSlider:SetObeyStepOnDrag(true)
  window.questXPFilterSlider:SetScript("OnValueChanged", function(slider, value)
    local index = math.floor(value + 0.5)
    local percent = ToDo.RouteConstraints.MinimumQuestXPPercentages[index]
    if percent == nil then return end
    markTaskInputOptionsChanged(function()
      return ToDo.RouteAnalysis.SetMinimumQuestXPPercent(percent)
    end)
  end)
  window.questLogFilterCheck = CreateFrame(
    "CheckButton", nil, window, "UICheckButtonTemplate")
  window.questLogFilterCheck:SetSize(22, 22)
  window.questLogFilterCheck:SetPoint("TOPLEFT", window, "TOPLEFT", 12, -150)
  window.questLogFilterCheck.label = window.questLogFilterCheck:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.questLogFilterCheck.label:SetPoint(
    "LEFT", window.questLogFilterCheck, "RIGHT", 1, 0)
  window.questLogFilterCheck.label:SetJustifyH("LEFT")
  window.questLogFilterCheck.label:SetText("Also apply to current quest log")
  window.questLogFilterCheck:SetScript("OnClick", function(check)
    markTaskInputOptionsChanged(function()
      return ToDo.RouteAnalysis.SetApplyQuestFiltersToQuestLog(
        check:GetChecked() == true)
    end)
  end)
  window.targetDescription = window:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.targetDescription:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -178)
  window.targetDescription:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.targetDescription:SetHeight(22)
  window.targetDescription:SetJustifyH("LEFT")
  window.targetDescription:SetWordWrap(true)
  colorText(window.targetDescription, { 0.7, 0.75, 0.8 })
  window.editHint = window:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.editHint:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -202)
  window.editHint:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.editHint:SetHeight(34)
  window.editHint:SetJustifyH("LEFT")
  window.editHint:SetWordWrap(true)
  window.editHint:SetText(
    "Planning options remain editable during a build. Changes stop the current build; "
      .. "use Build plan on the Route tab to apply updated inputs.")
  colorText(window.editHint, { 0.45, 0.9, 0.8 })
  window.routeOptionsPanel = CreateFrame("Frame", nil, window)
  window.routeOptionsPanel:SetPoint(
    "TOPLEFT", window.editHint, "BOTTOMLEFT", 0, -8)
  window.routeOptionsPanel:SetPoint("RIGHT", window, "RIGHT", -16, 0)
  window.routeOptionsPanel:SetHeight(96)
  window.filterPanel = CreateFrame("Frame", nil, window)
  window.filterPanel:SetPoint(
    "TOPLEFT", window.routeOptionsPanel, "BOTTOMLEFT", 0, -10)
  window.filterPanel:SetPoint("TOPRIGHT", window, "TOPRIGHT", -28, 0)
  window.filterChecks = {}
  window.refreshButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.refreshButton:SetSize(92, 24)
  window.refreshButton:SetText("Load tasks")
  window.refreshButton:SetScript("OnClick", function()
    if activeTab == "recipes" and plannerRows then
      local changed, reason = RecipeTasks.ChangeRecipeGoalSelection(nil, "all")
      if changed ~= true and window.status then
        window.status:SetText(tostring(reason or "Could not include all unlearned recipes."))
      end
      return
    end
    loadPlannerTasks(false)
  end)
  window.buildRouteButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.buildRouteButton:SetSize(120, 24)
  window.buildRouteButton:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -16, 12)
  window.buildRouteButton:SetText("Pause")
  window.buildRouteButton:SetScript("OnClick", function()
    local routeAnalysis = ToDo.RouteAnalysis
    local buildState = type(routeAnalysis) == "table"
      and type(routeAnalysis.GetBuildState) == "function"
      and routeAnalysis.GetBuildState() or {}
    if buildState.active then
      local action = type(routeAnalysis) == "table"
        and (buildState.paused and routeAnalysis.ResumeBuild or routeAnalysis.PauseBuild)
      if type(action) == "function" then
        local changed, changeError = action()
        if changed == false then
          window.status:SetText(tostring(changeError or "Could not change route build state."))
        end
      end
      return
    end
    startRoutePlan()
  end)
  window.stopRouteButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.stopRouteButton:SetSize(92, 24)
  window.stopRouteButton:SetPoint("RIGHT", window.buildRouteButton, "LEFT", -6, 0)
  window.stopRouteButton:SetText("Stop search")
  window.stopRouteButton:SetScript("OnClick", function()
    local routeAnalysis = ToDo.RouteAnalysis
    if type(routeAnalysis) ~= "table" or type(routeAnalysis.StopBuild) ~= "function" then
      window.status:SetText("Stopping route optimization is unavailable.")
      return
    end
    local stopped, stopError = routeAnalysis.StopBuild()
    if not stopped then
      window.status:SetText(tostring(stopError or "Could not stop route optimization."))
    end
  end)
  window.stopRouteButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Stop search", 1, 1, 1)
    GameTooltip:AddLine(
      "Stop optimizing and keep the best verified route found so far.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  window.stopRouteButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  window.clearRouteButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.clearRouteButton:SetSize(100, 24)
  window.clearRouteButton:SetPoint("RIGHT", window.stopRouteButton, "LEFT", -6, 0)
  window.clearRouteButton:SetText("Clear route")
  window.clearRouteButton:SetScript("OnClick", function()
    local routeAnalysis = ToDo.RouteAnalysis
    if type(routeAnalysis) ~= "table"
      or type(routeAnalysis.ClearCurrentPlan) ~= "function" then
      window.status:SetText("Clearing the current route is unavailable.")
      return
    end
    local cleared, message = routeAnalysis.ClearCurrentPlan()
    window.status:SetText(tostring(message or (cleared
      and "Current route plan cleared." or "Could not clear the current route.")))
  end)
  window.clearRouteButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine("Clear route", 1, 1, 1)
    GameTooltip:AddLine(
      "Remove the current plan and its navigation markers. Route settings are kept.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  window.clearRouteButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  window.buildRouteButton:SetScript("OnEnter", function(self)
    local routeAnalysis = ToDo.RouteAnalysis
    local buildState = type(routeAnalysis) == "table"
      and type(routeAnalysis.GetBuildState) == "function"
      and routeAnalysis.GetBuildState() or {}
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    if buildState.active then
      GameTooltip:AddLine(buildState.paused and "Resume search" or "Pause search", 1, 1, 1)
      GameTooltip:AddLine(
        "Pause or resume the active route search without reloading tasks.",
        0.75, 0.8, 0.82, true)
    else
      GameTooltip:AddLine("Build route plan", 1, 1, 1)
      GameTooltip:AddLine(
        "Load planner inputs only when needed, then search in the background. "
          .. "The Task List can consume the latest plan without starting another search.",
        0.75, 0.8, 0.82, true)
    end
    GameTooltip:Show()
  end)
  window.buildRouteButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  window.routingOptionsPanel = CreateFrame("Frame", nil, window)
  window.routingOptionsPanel:SetPoint(
    "TOPLEFT", window, "TOPLEFT", 16, -140)
  window.routingOptionsPanel:SetPoint(
    "TOPRIGHT", window, "TOPRIGHT", -16, -140)
  window.routingOptionsPanel:SetHeight(500)
  window.routingOptionsHeading = window.routingOptionsPanel:CreateFontString(
    nil, "OVERLAY", "GameFontNormalSmall")
  window.routingOptionsHeading:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 16, -2)
  window.routingOptionsHeading:SetText("ROUTE OPTIONS")
  colorText(window.routingOptionsHeading, { 0.45, 0.9, 0.8 })
  window.itemSourceHeading =
    window.routingOptionsPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  window.itemSourceHeading:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 12, -414)
  window.itemSourceHeading:SetText("Quest item sources for routing")
  colorText(window.itemSourceHeading, { 0.45, 0.9, 0.8 })
  window.itemSourceDropdown = createMultiSelectionDropdown(
    window.routingOptionsPanel, ToDo.RouteSettings.QuestObjectiveSourceModes, 240, function(value)
      return markRouteSearchOptionChanged(
        "routeQuestItemSources", "SetRouteQuestItemSources", value)
    end)
  window.itemSourceDropdown:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", -4, -432)
  window.routeItemSourceNote = window.routingOptionsPanel:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.routeItemSourceNote:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 238, -430)
  window.routeItemSourceNote:SetWidth(570)
  window.routeItemSourceNote:SetHeight(42)
  window.routeItemSourceNote:SetJustifyH("LEFT")
  window.routeItemSourceNote:SetWordWrap(true)
  window.routeItemSourceNote:SetText(
    "AH is used when selected sources have no candidate. Unknown source is only "
      .. "used if route search reaches a dead end.")
  colorText(window.routeItemSourceNote, { 0.75, 0.8, 0.82 })
  window.optimizationNote =
    window.routingOptionsPanel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.optimizationNote:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 16, -24)
  window.optimizationNote:SetText("Optimizes until stopped")
  window.routeObjectiveSummary = window.routingOptionsPanel:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.routeObjectiveSummary:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 12, -48)
  window.routeObjectiveSummary:SetWidth(420)
  window.routeObjectiveSummary:SetHeight(32)
  window.routeObjectiveSummary:SetJustifyH("LEFT")
  window.routeObjectiveSummary:SetWordWrap(true)
  colorText(window.routeObjectiveSummary, { 0.75, 0.8, 0.82 })
  window.allTasksRadio:ClearAllPoints()
  window.allTasksRadio:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 12, -84)
  window.reachLevelRadio:ClearAllPoints()
  window.reachLevelRadio:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 190, -84)
  window.targetLevelInput:ClearAllPoints()
  window.targetLevelInput:SetPoint("LEFT", window.reachLevelRadio, "LEFT", 135, 0)

  window.searchStrategyHeading =
    window.routingOptionsPanel:CreateFontString(
      nil, "OVERLAY", "GameFontNormalSmall")
  window.searchStrategyHeading:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 12, -158)
  window.searchStrategyHeading:SetText("ADVANCED SEARCH OPTIONS")
  colorText(window.searchStrategyHeading, { 0.45, 0.9, 0.8 })

  local function createRouteSearchDropdown(field, labelText, modes,
      setterName, x, labelY, dropdownY)
    local label = window.routingOptionsPanel:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("TOPLEFT", window.routingOptionsPanel, "TOPLEFT", x, labelY)
    label:SetText(labelText)
    colorText(label, { 0.75, 0.8, 0.82 })
    local dropdown = createSelectionDropdown(
      window.routingOptionsPanel, modes, 155, function(value)
        markRouteSearchOptionChanged(field, setterName, value)
      end)
    dropdown:SetPoint(
      "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", x - 16, dropdownY)
    dropdown:SetSelection(currentTargetGoalOptions()[field])
    return dropdown
  end

  window.searchAlgorithmDropdown = createRouteSearchDropdown(
    "searchAlgorithm", "Algorithm", ToDo.RouteSettings.SearchAlgorithmModes,
    "SetSearchAlgorithm", 12, -178, -190)
  window.searchOrderDropdown = createRouteSearchDropdown(
    "searchOrder", "Candidate order", ToDo.RouteSettings.SearchOrderModes,
    "SetSearchOrder", 222, -178, -190)
  window.minimumImprovementDropdown = createRouteSearchDropdown(
    "minimumImprovementSeconds", "Minimum improvement", ToDo.RouteSettings.ImprovementModes,
    "SetMinimumImprovement", 12, -236, -248)
  window.minimumImprovementDropdown:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Quality cutoff", 1, 1, 1)
    GameTooltip:AddLine(
      "Ignore under 1 minute prunes branches that cannot improve the current route enough. It is not a guarantee of how close the result is to optimal. Exact is the default.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  window.minimumImprovementDropdown:SetScript(
    "OnLeave", function() GameTooltip:Hide() end)
  window.readyQuestDelayDropdown = createRouteSearchDropdown(
    "readyQuestDelayPenaltyWeight", "Ready-quest delay penalty",
    ToDo.RouteSettings.ReadyQuestDelayPenaltyModes,
    "SetReadyQuestDelayPenalty", 222, -236, -248)
  window.greedySeedToggle = CreateFrame(
    "CheckButton", nil, window.routingOptionsPanel, "UICheckButtonTemplate")
  window.greedySeedToggle:SetSize(22, 22)
  window.greedySeedToggle:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 12, -300)
  window.greedySeedToggle.label =
    window.greedySeedToggle:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
  window.greedySeedToggle.label:SetPoint(
    "LEFT", window.greedySeedToggle, "RIGHT", 1, 0)
  window.greedySeedToggle.label:SetWidth(165)
  window.greedySeedToggle.label:SetText("Seed search with greedy route")
  window.greedySeedToggle:SetScript("OnClick", function(self)
    markRouteSearchOptionChanged(
      "seedWithGreedy", "SetSeedWithGreedy", self:GetChecked() == true)
  end)
  window.greedySeedToggle:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Greedy seed", 1, 1, 1)
    GameTooltip:AddLine(
      "Find a quick complete route first and use it as the initial branch-and-bound limit.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  window.greedySeedToggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
  window.mobDifficultyDropdown = createRouteSearchDropdown(
    "mobDifficulty", "Combat difficulty", ToDo.RouteSettings.MobDifficultyModes,
    "SetMobDifficulty", 222, -292, -304)
  window.questPickupLevelGatesToggle = CreateFrame(
    "CheckButton", nil, window.routingOptionsPanel, "UICheckButtonTemplate")
  window.questPickupLevelGatesToggle:SetSize(22, 22)
  window.questPickupLevelGatesToggle:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 12, -340)
  window.questPickupLevelGatesToggle.label =
    window.questPickupLevelGatesToggle:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
  window.questPickupLevelGatesToggle.label:SetPoint(
    "LEFT", window.questPickupLevelGatesToggle, "RIGHT", 1, 0)
  window.questPickupLevelGatesToggle.label:SetWidth(210)
  window.questPickupLevelGatesToggle.label:SetText("Stage pickups by quest level")
  window.questPickupLevelGatesToggle:SetScript("OnClick", function(self)
    markRouteSearchOptionChanged(
      "questPickupLevelGates", "SetQuestPickupLevelGates",
      self:GetChecked() == true)
  end)
  window.questPickupLevelGatesToggle:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Quest-pickup level window", 1, 1, 1)
    GameTooltip:AddLine(
      "For all-task plans, new quest pickups above the active level window "
        .. "wait until available or active quests at its lowest level are "
        .. "completed. Locked lower-level quests do not hold the window closed. "
        .. "Objectives and turn-ins remain available.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  window.questPickupLevelGatesToggle:SetScript(
    "OnLeave", function() GameTooltip:Hide() end)
  window.questPickupWindowLabel =
    window.routingOptionsPanel:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
  window.questPickupWindowLabel:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 12, -368)
  window.questPickupWindowLabel:SetText("Pickup window (quest levels)")
  colorText(window.questPickupWindowLabel, { 0.75, 0.8, 0.82 })
  window.questPickupWindowDropdown = createSelectionDropdown(
    window.routingOptionsPanel, ToDo.RouteSettings.QuestPickupWindowModes, 90,
    function(value)
      markRouteSearchOptionChanged(
        "questPickupWindowLevels", "SetQuestPickupWindowLevels", value)
    end)
  window.questPickupWindowDropdown:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", -4, -378)
  window.questPickupWindowDropdown:SetSelection(
    currentTargetGoalOptions().questPickupWindowLevels)
  window.questPickupWindowDropdown:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Pickup window", 1, 1, 1)
    GameTooltip:AddLine(
      "Controls how many quest levels ahead of the lowest available or "
        .. "active unfinished quest can be picked up. Locked lower-level "
        .. "quests do not block the window; if one becomes available later, "
        .. "it can become the frontier.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  window.questPickupWindowDropdown:SetScript(
    "OnLeave", function() GameTooltip:Hide() end)
  window.routeZoneScopeLabel =
    window.routingOptionsPanel:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
  window.routeZoneScopeLabel:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 222, -368)
  window.routeZoneScopeLabel:SetText("Route zone scope")
  colorText(window.routeZoneScopeLabel, { 0.75, 0.8, 0.82 })
  window.routeZoneScopeDropdown = createSelectionDropdown(
    window.routingOptionsPanel,
    routeZoneScopeModes(currentTargetGoalOptions().routeZoneScope),
    220,
    function(value)
      markRouteSearchOptionChanged(
        "routeZoneScope", "SetRouteZoneScope", value)
    end)
  window.routeZoneScopeDropdown:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 206, -378)
  window.routeZoneScopeDropdown:SetSelection(
    currentTargetGoalOptions().routeZoneScope)
  window.routeZoneScopeDropdown:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Route zone scope", 1, 1, 1)
    GameTooltip:AddLine(
      "Route only unfinished actions located in this zone. Task List and Zone Guide inputs remain unchanged. Recipe workflow stops are included only when their action is in this zone.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  window.routeZoneScopeDropdown:SetScript(
    "OnLeave", function() GameTooltip:Hide() end)
  window.itemSourceHeading:SetShown(false)
  window.itemSourceDropdown:SetShown(false)
  window.routeItemSourceNote:SetShown(false)
  window.viewBlacklistButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.viewBlacklistButton:SetSize(108, 24)
  window.viewBlacklistButton:SetPoint("TOPRIGHT", window, "TOPRIGHT", -38, -52)
  window.viewBlacklistButton:SetText("View blacklist")
  window.viewBlacklistButton:SetScript("OnClick", function()
    if showBlacklist then showBlacklist() end
  end)
  window.loadAllButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.loadAllButton:SetSize(74, 24)
  window.loadAllButton:SetPoint("RIGHT", window.viewBlacklistButton, "LEFT", -4, 0)
  window.loadAllButton:SetText("Load all")
  window.loadAllButton:SetScript("OnClick", function()
    local catalog = ToDo.MasterDataCatalog
    if type(catalog) ~= "table" or type(catalog.Initialize) ~= "function" then
      local logged = logLoadError(
        "Master catalog load error", "The master catalog loader is unavailable.")
      window.status:SetText(logged
        and "Master catalog loader unavailable. See /todotracker log."
        or "Master catalog loader unavailable; diagnostic logging is unavailable.")
      return
    end
    window.loadAllButton:SetEnabled(false)
    window.loadAllButton:SetText("Loading...")
    local loaded, message = catalog.Initialize()
    if not loaded then
      local logged = logLoadError("Master catalog load error", message)
      window.status:SetText(logged
        and "Catalog load failed. See /todotracker log."
        or "Catalog load failed; diagnostic logging is unavailable.")
    else
      window.status:SetText("Catalogs loaded: " .. tostring(message))
      refresh()
    end
    if window:IsShown() then render() end
  end)
  window.probeButtons = {}
  local probeSpecs = {
    { key = "taxiNodes", label = "Taxi API", width = 78, action = Explorer.ProbeTaxiNodes },
    { key = "children", label = "Children", width = 80, action = Explorer.ProbeMapChildren },
    { key = "mapChain", label = "Map chain", width = 84, action = Explorer.ProbeMapHierarchy },
  }
  local precedingButton = window.loadAllButton
  for _, spec in ipairs(probeSpecs) do
    local probe = spec
    local button = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    button:SetSize(probe.width, 24)
    button:SetPoint("RIGHT", precedingButton, "LEFT", -6, 0)
    button:EnableMouse(true)
    button:RegisterForClicks("LeftButtonUp")
    button:SetText(probe.label)
    button:SetScript("OnClick", probe.action)
    window.probeButtons[probe.key] = button
    precedingButton = button
  end
  window.sourceNote = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.sourceNote:SetPoint("TOPLEFT", window.refreshButton, "BOTTOMLEFT", 0, -6)
  window.sourceNote:SetText(TAB_SOURCE_NOTES.flight)
  window.sourceNote:SetWordWrap(true)
  window.sourceNote:SetHeight(16)
  colorText(window.sourceNote, { 0.45, 0.9, 0.8 })
  window.status = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.status:SetPoint("TOPLEFT", window.sourceNote, "BOTTOMLEFT", 0, -4)
  window.status:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.status:SetHeight(22)
  window.status:SetJustifyH("LEFT")
  window.status:SetWordWrap(true)
  colorText(window.status, { 0.7, 0.75, 0.8 })
  window.routePageNote = window:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.routePageNote:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -84)
  window.routePageNote:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.routePageNote:SetHeight(22)
  window.routePageNote:SetJustifyH("LEFT")
  window.routePageNote:SetWordWrap(true)
  colorText(window.routePageNote, { 0.7, 0.75, 0.8 })
  window.routeBuildProgressHeading = window:CreateFontString(
    nil, "OVERLAY", "GameFontNormalSmall")
  window.routeBuildProgressHeading:SetPoint(
    "TOPLEFT", window, "TOPLEFT", 16, -151)
  colorText(window.routeBuildProgressHeading, { 0.45, 0.9, 0.8 })
  window.routeBuildProgressHeading:Hide()
  window.routeBuildProgressStatus = window:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.routeBuildProgressStatus:SetPoint(
    "TOPLEFT", window.routeBuildProgressHeading, "BOTTOMLEFT", 0, -5)
  window.routeBuildProgressStatus:SetWidth(430)
  window.routeBuildProgressStatus:SetHeight(38)
  window.routeBuildProgressStatus:SetJustifyH("LEFT")
  window.routeBuildProgressStatus:SetWordWrap(true)
  colorText(window.routeBuildProgressStatus, { 0.82, 0.85, 0.88 })
  window.routeBuildProgressStatus:Hide()
  window.routeBuildStageRows = {}
  for index = 1, 4 do
    local row = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row:SetPoint("TOPLEFT", window.routeBuildProgressStatus, "BOTTOMLEFT",
      0, -4 - ((index - 1) * 18))
    row:SetWidth(430)
    row:SetHeight(16)
    row:SetJustifyH("LEFT")
    row:SetWordWrap(false)
    row:Hide()
    window.routeBuildStageRows[index] = row
  end

  window.questSearch = CreateFrame("EditBox", nil, window, "InputBoxTemplate")
  window.questSearch:SetSize(190, 22)
  window.questSearch:SetPoint("TOPRIGHT", window.sourceNote, "BOTTOMRIGHT", 0, -4)
  window.questSearch:SetAutoFocus(false)
  window.questSearch:SetMaxLetters(80)
  window.questSearch:SetText(questSearchText)
  window.questSearch:SetScript("OnEscapePressed", function(editBox)
    editBox:ClearFocus()
  end)
  window.questSearch:SetScript("OnTextChanged", function(editBox)
    local text = editBox:GetText() or ""
    if questSearchText ~= text then
      questSearchText = text
      if activeTab == "quests" then render() end
    end
  end)
  window.questSearchLabel = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.questSearchLabel:SetPoint("RIGHT", window.questSearch, "LEFT", -8, 0)
  window.questSearchLabel:SetText("Search")
  colorText(window.questSearchLabel, { 0.7, 0.75, 0.8 })

  window.columnHeader = CreateFrame("Frame", nil, window)
  window.columnHeader:SetPoint("TOPLEFT", window.status, "BOTTOMLEFT", 0, -6)
  window.columnHeader:SetPoint("TOPRIGHT", window, "TOPRIGHT", -28, 0)
  window.columnHeader:SetHeight(20)
  window.columnLabels = {}

  window.scroll = CreateFrame("ScrollFrame", nil, window, "UIPanelScrollFrameTemplate")
  window.scroll:SetPoint("TOPLEFT", window.columnHeader, "BOTTOMLEFT", 0, -4)
  window.scroll:SetPoint(
    "BOTTOMRIGHT", window.routingOptionsPanel, "TOPRIGHT", 0, 8)
  window.content = CreateFrame("Frame", nil, window.scroll)
  window.content:SetSize(840, 1)
  window.scroll:SetScrollChild(window.content)
  window.scroll:HookScript("OnVerticalScroll", function() layoutVisibleRows() end)
  local scrollWidth = window.scroll:GetWidth()
  if scrollWidth > 0 then window.content:SetWidth(scrollWidth) end
  window.empty = window.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.empty:SetPoint("TOPLEFT", window.content, "TOPLEFT", 8, -8)
  window.empty:SetJustifyH("LEFT")
  colorText(window.empty, { 0.7, 0.75, 0.8 })
  window.flightMap = CreateFrame("Frame", nil, window)
  window.flightMap:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -86)
  window.flightMap:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -16, 44)
  window.flightContinents = {}
  for index, continent in ipairs(Flight.Continents) do
    local card = CreateFrame("Frame", nil, window.flightMap)
    createBackdrop(card)
    card.title = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    card.title:SetPoint("TOP", card, "TOP", 0, -12)
    card.title:SetText(continent.name)
    colorText(card.title, { 0.45, 0.9, 0.8 })
    card.question = card:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
    card.question:SetPoint("TOP", card, "TOP", 0, -44)
    card.question:SetText("?")
    card.question:SetTextColor(0.7, 0.75, 0.8)
    card.markers = {}
    card.mapTiles = {}
    card.empty = card:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    card.empty:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -58)
    card.empty:SetWidth(190)
    card.empty:SetJustifyH("LEFT")
    card.empty:SetTextColor(0.7, 0.75, 0.8)
    window.flightContinents[index] = card
  end
  window.flightError = window.flightMap:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.flightError:SetPoint("BOTTOMLEFT", window.flightMap, "BOTTOMLEFT", 8, 4)
  window.flightError:SetPoint("BOTTOMRIGHT", window.flightMap, "BOTTOMRIGHT", -8, 4)
  window.flightError:SetJustifyH("LEFT")
  colorText(window.flightError, { 0.9, 0.7, 0.4 })

  window.resizeGrip = CreateFrame("Button", nil, window)
  window.resizeGrip:SetSize(16, 16)
  window.resizeGrip:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -7, 7)
  window.resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
  window.resizeGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
  window.resizeGrip:RegisterForDrag("LeftButton")
  window.resizeGrip:SetScript("OnDragStart", function() window:StartSizing("BOTTOMRIGHT") end)
  window.resizeGrip:SetScript("OnDragStop", function()
    window:StopMovingOrSizing()
    render()
  end)
  window:SetScript("OnSizeChanged", function()
    local width = window.scroll:GetWidth()
    if width > 0 then window.content:SetWidth(width) end
    render()
  end)
  window:Hide()
  windowBuilding = false
end

function Explorer.Open()
  if not window then createWindow() end
  window:Show()
  window:Raise()
  refresh()
end

function Explorer.GetSettingsContainer()
  if not window then createWindow() end
  if activeTab == "nav" then return window.navSettingsPanel end
  if isRouteTab() then return window.routeSettingsPanel end
  if activeTab == "quests" then return window.questSettingsPanel end
  if activeTab == "debug" then return window.debugSettingsPanel end
  if activeTab == "general" then return window.generalSettingsPanel end
  return nil
end

function Explorer.GetActiveSettingsTab()
  return activeTab
end

function Explorer.OpenSettings()
  if not window then createWindow() end
  activeTab = "general"
  window:Show()
  window:Raise()
  refresh()
end

function Explorer.ToggleSettings()
  if not window then createWindow() end
  if window:IsShown() and activeTab == "general" then
    window:Hide()
    return
  end
  activeTab = "general"
  window:Show()
  window:Raise()
  refresh()
end

function Explorer.Refresh()
  refresh()
end

function Explorer.UpdateRouteStatus()
  if window and window:IsShown() then render() else updatePlanStatus() end
  if renderAuxiliaryWindows then renderAuxiliaryWindows() end
end

function Explorer.UpdateRouteProgress()
  if window and window:IsShown() and isRouteTab() then
    updateRouteBuildProgress()
  end
end

function Explorer.SelectTab(tabID)
  if tabID == "abandon" or tabID == "zonePrep" then
    return false, "This view opens from the Task List."
  end
  if tabID ~= "route" and tabID ~= "general" and not TAB_COLUMNS[tabID] then
    return false, "Unknown Task Explorer tab: " .. tostring(tabID)
  end
  activeTab = tabID
  if window then render() end
  return true
end
