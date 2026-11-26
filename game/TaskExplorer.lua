local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local Explorer = {}
ToDo.TaskExplorer = Explorer
local questCatalogProvider
local questCatalogQuestie, questCatalogDB
local getQuestCatalogProvider

local TAB_ORDER = { "flight", "quests", "skills", "route" }
local TAB_LABELS = {
  flight = "Flight",
  quests = "Quests",
  skills = "Skills",
  route = "Route",
}
local TAB_EMPTY_LABELS = {
  flight = "flight-path planner steps",
  quests = "quest planner steps",
  skills = "class-skill planner steps",
}
local TAB_SOURCE_NOTES = {
  flight = "Captured flight-master snapshots for this character",
  quests = "Quest source settings used when loading planner tasks",
  skills = "Location-resolved steps from the current route-planner input snapshot",
}
local FLIGHT_CONTINENTS = {
  { id = 1414, name = "Kalimdor" },
  { id = 1415, name = "Eastern Kingdoms" },
}
local FLIGHT_STATUS_TEXTURES = {
  discovered = "Interface\\RAIDFRAME\\ReadyCheck-Ready",
}
local STATUS_LABELS = {
  discovered = "Discovered",
  notDiscovered = "Not discovered",
  unknown = "Unknown",
  known = "Known",
  notKnown = "Not known",
  missing = "Missing",
  blacklisted = "Blacklisted",
}

local function wow()
  return type(ToDo.Ports) == "table" and ToDo.Ports.Get("wow")
end

local FLIGHT_MAP_CANDIDATES = { 1414, 1415, 1463, 1464 }
local FLIGHT_MAP_NAMES = {
  [1414] = "Kalimdor",
  [1415] = "Eastern Kingdoms",
  [1463] = "Eastern Kingdoms",
  [1464] = "Kalimdor",
}

local function isFlightMapCandidate(mapID)
  mapID = tonumber(mapID)
  for _, candidate in ipairs(FLIGHT_MAP_CANDIDATES) do
    if candidate == mapID then return true end
  end
  return false
end

local function continentHasMasters(continentData)
  return type(continentData) == "table"
    and type(continentData.masters) == "table"
    and next(continentData.masters) ~= nil
end

local function mapName(mapID)
  local game = wow()
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapAPI) == "table" and type(mapAPI.GetMapInfo) == "function" then
    local ok, info = pcall(mapAPI.GetMapInfo, tonumber(mapID))
    if ok and type(info) == "table" and type(info.name) == "string"
      and info.name ~= "" then
      return info.name
    end
  end
  return FLIGHT_MAP_NAMES[tonumber(mapID)]
end

local function flightRowFactionAllowed(row)
  if type(row) ~= "table" or row.faction == nil then return true end
  local game = wow()
  if type(game) ~= "table" or type(game.UnitFactionGroup) ~= "function" then
    return true
  end
  local factionOK, playerFaction = pcall(game.UnitFactionGroup, "player")
  if not factionOK or (playerFaction ~= "Alliance" and playerFaction ~= "Horde") then
    return true
  end

  local factionEnum = type(game.Enum) == "table" and game.Enum.FlightPathFaction or nil
  local neutralID = type(factionEnum) == "table" and factionEnum.Neutral or 0
  local allianceID = type(factionEnum) == "table" and factionEnum.Alliance or 2
  local hordeID = type(factionEnum) == "table" and factionEnum.Horde or 1
  local nodeFaction = tonumber(row.faction) or row.faction
  if nodeFaction == neutralID or nodeFaction == "Neutral" then return true end
  if playerFaction == "Alliance" and nodeFaction == allianceID then return true end
  if playerFaction == "Horde" and nodeFaction == hordeID then return true end
  if type(nodeFaction) ~= "string" then return false end
  nodeFaction = nodeFaction:upper()
  if nodeFaction == "NEUTRAL" or nodeFaction == "N" then return true end
  if playerFaction == "Alliance" then
    return nodeFaction == "A" or nodeFaction == "ALLIANCE"
  end
  return nodeFaction == "H" or nodeFaction == "HORDE"
end

local function flightContinentDefinitions(profile)
  local definitions = {}
  for index, continent in ipairs(FLIGHT_CONTINENTS) do
    definitions[index] = {
      id = continent.id,
      name = continent.name,
      hasMasters = false,
    }
  end

  local function consider(mapID, continentData)
    mapID = tonumber(mapID)
    if not mapID then return end
    local name = mapName(mapID)
    for index, continent in ipairs(definitions) do
      if name == continent.name then
        if not continent.hasMasters or continentHasMasters(continentData) then
          continent.id = mapID
          continent.hasMasters = continentHasMasters(continentData)
        end
        return
      end
    end
  end

  if type(profile) == "table" and type(profile.continents) == "table" then
    for mapID, continentData in pairs(profile.continents) do
      if isFlightMapCandidate(mapID) then consider(mapID, continentData) end
    end
  end
  for _, mapID in ipairs(FLIGHT_MAP_CANDIDATES) do
    consider(mapID)
  end
  if not definitions[1].hasMasters or not definitions[2].hasMasters then
    for mapID, continentData in pairs(type(profile) == "table"
      and profile.continents or {}) do
      if not isFlightMapCandidate(mapID) then consider(mapID, continentData) end
    end
  end
  return definitions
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
  if #goals > 0 then
    for index, goal in ipairs(goals) do
      if type(goal) == "table" then
        local points = mapPoints(goal)
        local pointInfo = type(objectivePointInfo) == "table" and objectivePointInfo[goal]
        if #points == 0 and type(pointInfo) == "table" then
          points = pointInfo.points or {}
        end
        local name = questRecordLabel(goal, "Objective " .. tostring(index))
        local label = "Objective: " .. name
        if #points > 1 then
          label = label .. " (" .. tostring(#points) .. " locations; Map opens the first)"
        elseif #points == 0 then
          label = label .. " (no map location)"
        end
        rows[#rows + 1] = {
          section = "Objective",
          label = label,
          point = points[1],
          pointCount = #points,
          showMapButton = true,
          mapReason = #points == 0 and type(pointInfo) == "table" and pointInfo.reason or nil,
          xpText = objectiveXPText(goal, xpInfo, usedObjectives),
        }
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
  if tabID == "quests" then
    options.includeDungeons = filters.IsEnabled("includeDungeons") == true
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
  local function applyBlacklistStatus(row)
    local blacklist = ToDo.AvailableQuest
    if type(blacklist) == "table" and type(blacklist.IsBlacklisted) == "function"
      and blacklist.IsBlacklisted(row.questID) then
      row.status = "blacklisted"
      row.statusText = "Blacklisted"
      row.characterState = "Blacklisted"
    end
  end
  for _, goal in ipairs(goals) do
    local questID = goal.questID
    local record = goal.record
    local activeRow = activeRows[questID]
    local level = displayQuestLevel(record, activeRow)
    if activeRow then
      activeRow.questLevel = level
      applyBlacklistStatus(activeRow)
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
      applyBlacklistStatus(rows[#rows])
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
        applyBlacklistStatus(activeRow)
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
    local filters = explorerFilterOptions(tabID)
    if filters and filters.flightPathsUndiscovered ~= true then return {} end
    local state = ToDo.FlightPathKnowledge
    if type(state) ~= "table" or type(state.GetSnapshot) ~= "function" then
      return nil, "ToDo Tracker flight-path state is unavailable."
    end
    local rows, warning = state.GetSnapshot()
    if not rows then return nil, warning end
    if filters then
      local selected = {}
      for _, row in ipairs(rows) do
        if row.status == "notDiscovered" then selected[#selected + 1] = row end
      end
      rows = selected
    end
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
local blacklistWindow
local showBlacklist
local ROW_HEIGHT = 42
-- Only ten rows are bound to pooled frames at a time.
local MAX_VISIBLE_ROWS = 10
local FALLBACK_VIEW_HEIGHT = 800
local visibleList = { rows = {} }
local plannerRows, plannerInputSnapshot, lastWarning, lastError, lastRefreshedAt
-- Snapshot whose rows are built when the hidden explorer is next drawn.
local pendingRowsSnapshot
local plannerSnapshotDirty = false
local plannerSnapshotDirtyReason
local plannerSnapshotLoading = false
local plannerSnapshotLoadProgress
local plannerSnapshotLoadGeneration = 0
local questSearchText = ""
local render, loadPlannerTasks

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
  return STATUS_LABELS[value] or stringValue(value)
end

local function layoutColumns(columns)
  local baseWidth, gap = 0, 4
  for _, column in ipairs(columns) do baseWidth = baseWidth + column.width end
  local available = window.content:GetWidth()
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

local function updateColumnHeaders(columns, layout)
  for index, label in ipairs(window.columnLabels) do
    local column = columns[index]
    local placement = layout[index]
    if column then
      label:ClearAllPoints()
      label:SetPoint("TOPLEFT", window.columnHeader, "TOPLEFT", placement.offset, -2)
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
    local label = window.columnHeader:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", window.columnHeader, "TOPLEFT", placement.offset, -2)
    label:SetWidth(placement.width)
    label:SetText(column.label)
    colorText(label, { 0.45, 0.9, 0.8 })
    window.columnLabels[index] = label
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
    constraints = { planningHorizonLevels = 0, minimumQuestXPPercent = 0 },
  }
end

local function markTargetGoalOptionsChanged(reason)
  local changed, changeError = reason()
  if changed == nil then
    window.status:SetText(tostring(changeError or "Could not update Target Goals."))
    return false
  end
  if changed then
    Explorer.MarkPlannerInputsDirty(
      "Target Goal options changed. Reload tasks before building.")
  end
  render()
  return true
end

local function updateTargetOptions()
  if not window then return false end
  local taskPage = not isRouteTab()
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
  local xpLabel =
    xpPercent == 0 and "Minimum quest XP rate: All"
      or "Minimum quest XP rate: " .. tostring(xpPercent) .. "%"
  if levelMode then
    setSliderTitle(window.horizonSlider, window.horizonLabel,
      "Quest data window: automatic through level " .. tostring(target.level))
    window.horizonSlider:Hide()
    setSliderTitle(window.questXPFilterSlider, window.questXPFilterLabel, xpLabel)
    window.questXPFilterLabel:Hide()
    window.questXPFilterSlider:Hide()
    window.targetDescription:SetText(
      "All task sources are considered; eligible tasks are optional, and planning stops at the target level.")
  else
    setSliderTitle(window.horizonSlider, window.horizonLabel,
      "Levels above player: " .. tostring(constraints.planningHorizonLevels))
    setSliderTitle(window.questXPFilterSlider, window.questXPFilterLabel, xpLabel)
    window.horizonLabel:Show()
    window.questXPFilterLabel:Show()
    window.horizonSlider:Show()
    window.questXPFilterSlider:Show()
    window.targetDescription:SetText(
      "Every task from the selected sources is required. The route minimizes estimated total time.")
  end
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
  if levelMode or plannerSnapshotLoading then
    window.horizonSlider:Disable()
    window.questXPFilterSlider:Disable()
  else
    window.horizonSlider:Enable()
    window.questXPFilterSlider:Enable()
  end
  local itemSources = ToDo.RouteSettings.NormalizeQuestObjectiveFallback(
    options.questObjectiveFallback)
  window.itemSourceDropdown:SetSelection(itemSources)
  window.itemSourceDropdown:SetSelectionEnabled(not plannerSnapshotLoading)
  for _, control in ipairs({
      window.allTasksRadio, window.reachLevelRadio, window.targetLevelInput,
      window.targetDescription, window.editHint, window.routeOptionsPanel,
    }) do
    control:SetShown(taskPage)
  end
  window.horizonLabel:SetShown(taskPage and questPage)
  window.horizonSlider:SetShown(taskPage and questPage and not levelMode)
  window.questXPFilterLabel:SetShown(taskPage and questPage and not levelMode)
  window.questXPFilterSlider:SetShown(taskPage and questPage and not levelMode)
  local function positionGroup(parent, radios, modes, x, y)
    local offset = x
    for _, mode in ipairs(modes) do
      local radio = radios[mode.id or mode.seconds]
      radio:ClearAllPoints()
      radio:SetPoint("TOPLEFT", parent, "TOPLEFT", offset, y)
      offset = offset + 22 + radio.labelWidth + 10
    end
  end
  window.itemSourceHeading:SetShown(taskPage and activeTab == "quests")
  window.itemSourceDropdown:SetShown(taskPage and activeTab == "quests")
  window.routeOptionsPanel:SetHeight(52)
  return levelMode
end

local function updateGoalFilters()
  local levelMode = updateTargetOptions()
  local taskPage = not isRouteTab()
  local flightPage = activeTab == "flight"
  local options = taskPage and ToDo.GoalFilters.GetExplorerOptions(activeTab) or {}
  local perRow = 4
  local cellWidth = math.max(150, (window.filterPanel:GetWidth() - 12) / perRow)
  local rowCount = levelMode and 0 or math.max(1, math.ceil(#options / perRow))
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
        Explorer.MarkPlannerInputsDirty(
          "Target Goals changed. Reload tasks, then build a new route.")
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

  local filterHeight = rowCount * 24
  window.filterPanel:SetHeight(filterHeight)
  window.filterPanel:SetShown(taskPage and not levelMode and not flightPage)
  window.refreshButton:ClearAllPoints()
  window.refreshButton:SetPoint("TOPLEFT", window.filterPanel, "BOTTOMLEFT", 0, -8)
  window.sourceNote:ClearAllPoints()
  window.sourceNote:SetPoint("TOPLEFT", window.refreshButton, "BOTTOMLEFT", 0, -6)
  window.sourceNote:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.sourceNote:SetWordWrap(true)
  window.sourceNote:SetHeight(16)
  window.status:ClearAllPoints()
  window.status:SetPoint("TOPLEFT", window.sourceNote, "BOTTOMLEFT", 0, -4)
  window.status:SetHeight(22)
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
  window.abandonButton:SetShown(showTaskTable)
  window.buildRouteButton:SetShown(isRouteTab())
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
      "Route settings control how the planner searches and evaluates the loaded tasks.")
    window.routePageNote:Show()
    window.status:ClearAllPoints()
    window.status:SetPoint("TOPLEFT", window.routePageNote, "BOTTOMLEFT", 0, -4)
    window.status:SetPoint("RIGHT", window, "RIGHT", -18, 0)
    window.routingOptionsPanel:ClearAllPoints()
    window.routingOptionsPanel:SetPoint(
      "TOPLEFT", window, "TOPLEFT", 16, -140)
    window.routingOptionsPanel:SetPoint("TOPRIGHT", window, "TOPRIGHT", -16, -140)
    window.routingOptionsPanel:SetHeight(500)
  end
end

local function currentAbandonRecommendation(questID)
  local inputs = ToDo.RoutePlannerInputSnapshot
  if not plannerRows or plannerSnapshotDirty or plannerSnapshotLoading
    or type(inputs) == "table" and inputs.staleReason then
    return nil, "Reload Target Goals before abandoning this quest."
  end
  for _, row in ipairs(plannerRows.recommendations or {}) do
    if row.abandonQuestID == questID then return row end
  end
  return nil, "This quest is no longer an abandon recommendation."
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
  if window and window.status then window.status:SetText(tostring(reason)) end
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
  if window and window.status then
    window.status:SetText("Abandon requested for quest #" .. questID .. "; awaiting quest-log confirmation.")
  end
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

local function updateRowFrame(rowFrame, rowIndex, row, columns, layout, topOffset, height)
  rowFrame.row = row
  rowFrame:ClearAllPoints()
  rowFrame:SetPoint("TOPLEFT", window.content, "TOPLEFT", 0, -(topOffset or (rowIndex - 1) * ROW_HEIGHT))
  rowFrame:SetSize(window.content:GetWidth(), height or ROW_HEIGHT)
  rowFrame.bg:SetColorTexture(0.1, 0.12, 0.15, rowIndex % 2 == 0 and 0.72 or 0.42)
  rowFrame:Show()

  local hasMapButton = false
  for columnIndex, column in ipairs(columns) do
    local placement = layout[columnIndex]
    if column.action == "showMap" then
      hasMapButton = true
      if not rowFrame.mapButton then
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
      if not rowFrame.abandonQuestButton then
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
      if not row.abandonQuestID and rowFrame.abandonQuestButton then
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
  if not hasMapButton and rowFrame.mapButton then rowFrame.mapButton:Hide() end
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
    window.refreshButton:SetText(plannerSnapshotLoading and "Loading..."
      or hasRows and "Reload tasks" or "Load tasks")
    if buildState.active and not buildState.paused or plannerSnapshotLoading
      or buildState.pauseRequested or buildState.cancelRequested then
      window.refreshButton:Disable()
    else window.refreshButton:Enable() end
  end
  if window.buildRouteButton then
    if plannerSnapshotLoading then
      window.buildRouteButton:SetText("Loading...")
      window.buildRouteButton:Disable()
    elseif buildState.active then
      window.buildRouteButton:SetText(buildState.cancelRequested
        and "Stopping..." or buildState.pauseRequested
          and "Pausing..." or buildState.paused and "Resume" or "Pause")
      if buildState.cancelRequested or buildState.pauseRequested then
        window.buildRouteButton:Disable()
      else
        window.buildRouteButton:Enable()
      end
    else
      window.buildRouteButton:SetText(snapshotDirty
        and (hasRows and "Reload + build" or "Load + build")
        or hasRows and "Build route" or "Load + build")
      if snapshotDirty or type(plannerInputSnapshot) == "table" or not hasRows then
        window.buildRouteButton:Enable()
      else
        window.buildRouteButton:Disable()
      end
    end
  end
  if window.status then
    local statusText = plannerSnapshotLoading
      and (plannerSnapshotLoadProgress or "Loading Target Goals...")
      or snapshotDirty
      and "Changes saved. Reload tasks, then build a new route."
      or reason and ("Existing route needs rebuilding: " .. reason
        .. " Target Goals are loaded; click Build route.")
      or window.entryStatusText or ""
    window.status:SetText(statusText)
  end
end

local function taskTab(kind)
  if kind == "flightPath" then return "flight" end
  if kind == "classSkill" then return "skills" end
  if type(kind) == "string" then return "quests" end
end

local function taskDetailsText(task)
  local parts = {}
  local function add(value)
    if type(value) == "string" and value ~= "" then parts[#parts + 1] = value end
  end

  if type(task.details) == "string" then
    add(task.details)
  elseif type(task.details) == "table" then
    for _, detail in ipairs(task.details) do
      if type(detail) == "string" then add(detail) end
    end
  end
  return table.concat(parts, " | ")
end

local function taskProgressText(task)
  if tonumber(task.objectiveCurrent) and tonumber(task.objectiveRequired) then
    return string.format("%s/%s",
      tostring(task.objectiveCurrent), tostring(task.objectiveRequired))
  end
  return ""
end

local function taskLevelText(task)
  local levels = {}
  if tonumber(task.questLevel) then
    levels[#levels + 1] = "Quest " .. tostring(task.questLevel)
  end
  if tonumber(task.taskLevel) then
    levels[#levels + 1] = "Task " .. tostring(task.taskLevel)
  end
  return table.concat(levels, "; ")
end

local function taskRequirementsText(task)
  return type(task.requiredStopKeys) == "table"
    and table.concat(task.requiredStopKeys, ", ") or ""
end

function Explorer.PrebuildAbandonRecommendations(snapshot)
  local context = type(snapshot) == "table" and snapshot.planningContext
  if type(context) ~= "table" or context.allTasksTarget ~= true then return {} end
  local state = context.goalState
  if type(state) ~= "table" or type(state.activeQuests) ~= "table"
    or type(state.questObjectives) ~= "table" or type(snapshot.tasks) ~= "table" then
    return nil, "Quest progress is unavailable for pre-build abandon suggestions."
  end
  local sources = ToDo.QuestieSources
  if type(sources) ~= "table" or type(sources.QuestStarterPoints) ~= "function" then
    return nil, "Quest starter locations are unavailable for pre-build abandon suggestions."
  end
  local settings = type(context.settings) == "table" and context.settings or {}
  local radius = ToDo.RouteSettings.NormalizeAreaSweepYards(settings.areaSweepYards)
    or ToDo.GoalPlanner.DEFAULT_AREA_SWEEP_YARDS
  local grid, heldTasks = {}, {}
  local function cellKey(c, x, y)
    return tostring(c) .. ":" .. tostring(x) .. ":" .. tostring(y)
  end
  local function usable(point)
    return type(point) == "table" and finiteNumber(point.c)
      and finiteNumber(point.x) and finiteNumber(point.y)
      and point.questieDungeonEntrance ~= true
  end
  for _, task in ipairs(snapshot.tasks) do
    if type(task) == "table" and task.goalOptional ~= true and task.noLocation ~= true then
      local questID = tonumber(task.questID or task.bookQuestID)
      if questID and state.activeQuests[questID] and not heldTasks[questID] then
        heldTasks[questID] = task.questTitle or task.name or ("Quest #" .. questID)
      end
      local function addPoint(point)
        if usable(point) then
          local key = cellKey(point.c, math.floor(point.x / radius), math.floor(point.y / radius))
          grid[key] = grid[key] or {}
          grid[key][#grid[key] + 1] = { point = point, task = task, questID = questID }
        end
      end
      if type(task.point) == "table" then addPoint(task.point) end
      for _, point in ipairs(task.routeCandidates or task.points or {}) do addPoint(point) end
    end
  end
  local timers = type(ToDo.QuestRoute) == "table"
    and type(ToDo.QuestRoute.ReadQuestTimers) == "function"
    and ToDo.QuestRoute.ReadQuestTimers(wow()) or {}
  local recommendations, missingStarters, starterError = {}, 0, nil
  for questID, title in pairs(heldTasks) do
    local objectives = state.questObjectives[questID]
    local unprogressed = type(objectives) == "table" and next(objectives) ~= nil
      and not (state.questReadyToTurnIn and state.questReadyToTurnIn[questID])
      and not timers[questID]
    if unprogressed then
      for _, progress in pairs(objectives) do
        local current = type(progress) == "table"
          and tonumber(progress.current or progress.numFulfilled)
        if not finiteNumber(current) or current ~= 0
          or progress.complete == true or progress.finished == true then
          unprogressed = false
          break
        end
      end
    end
    if unprogressed then
      local points, reason = sources.QuestStarterPoints(wow(), questID, true)
      if type(points) ~= "table" then
        return nil, "Could not read quest starter locations: " .. tostring(reason)
      end
      if #points == 0 then
        missingStarters = missingStarters + 1
        starterError = starterError or reason
      end
      local bestDistance, bestTask, bestPoint
      for _, point in ipairs(points) do
        if usable(point) and (point.locationEntityType == "npc"
          or point.locationEntityType == "object") then
          local x, y = math.floor(point.x / radius), math.floor(point.y / radius)
          for dx = -1, 1 do
            for dy = -1, 1 do
              for _, entry in ipairs(grid[cellKey(point.c, x + dx, y + dy)] or {}) do
                if entry.questID ~= questID then
                  local distance = ToDo.WorldGeometry.Distance(point, entry.point)
                  if distance and distance <= radius
                    and (not bestDistance or distance < bestDistance) then
                    bestDistance, bestTask, bestPoint = distance, entry.task, point
                  end
                end
              end
            end
          end
        end
      end
      if bestDistance then
        recommendations[#recommendations + 1] = {
          questID = questID, title = title, distance = bestDistance,
          starterPoint = bestPoint,
          starter = bestPoint.targetName or bestPoint.name or "quest giver",
          nearbyTask = bestTask.questTitle or bestTask.bookName or bestTask.name
            or bestTask.objectiveText or "another task",
        }
      end
    end
  end
  table.sort(recommendations, function(a, b)
    return a.distance == b.distance and a.questID < b.questID or a.distance < b.distance
  end)
  return recommendations, missingStarters > 0
    and (tostring(missingStarters) .. " held quests have no known pickup location."
      .. (starterError and (" " .. tostring(starterError)) or "")) or nil
end

function Explorer.ProjectRecommendedAbandons(snapshot)
  local recommendations, warning = Explorer.PrebuildAbandonRecommendations(snapshot)
  if type(recommendations) ~= "table" then return nil, nil, warning end
  if #recommendations == 0 then return snapshot, recommendations, warning end
  local discovery = ToDo.GoalQuestDiscovery
  if type(discovery) ~= "table" or type(discovery.ProjectAbandons) ~= "function" then
    return nil, nil, "Cached quest-stage projection is unavailable."
  end
  local projected, accepted, rejected = discovery.ProjectAbandons(snapshot, recommendations)
  if not projected then return nil, nil, accepted end
  if #rejected > 0 then
    local parts = {}
    for _, item in ipairs(rejected) do
      parts[#parts + 1] = "Quest #" .. tostring(item.questID) .. ": " .. item.reason
    end
    local message = "Some nearby quests cannot safely be assumed abandoned: "
      .. table.concat(parts, " ")
    warning = warning and (warning .. " " .. message) or message
  end
  return projected, accepted, warning
end

-- Quests dropped before the search starts, so the player can see why a goal
-- will not appear in the route: a mutually exclusive alternative was kept, or
-- a required task can never be planned.
function Explorer.PreSearchExclusionRows(snapshot)
  local rows, seen = {}, {}
  local function add(questID, title, statusText, details, exclusive)
    questID = tonumber(questID)
    if not questID or seen[questID] then return end
    seen[questID] = true
    title = tostring(title or ("Quest #" .. tostring(questID)))
    rows[#rows + 1] = {
      taskID = "excluded:" .. tostring(questID),
      questID = questID,
      quest = title,
      taskKind = "excluded",
      statusText = statusText,
      location = "Not planned",
      hasLocation = false,
      plannerDetails = details,
      -- Right-click can blacklist the quest, or choose an excluded alternative.
      plannerTask = {
        kind = "availableQuest", questID = questID, questTitle = title,
        exclusiveAlternatives = exclusive
          and { { questID = questID, questTitle = title } } or nil,
      },
    }
  end
  for _, task in ipairs(type(snapshot) == "table" and type(snapshot.tasks) == "table"
      and snapshot.tasks or {}) do
    for _, alternative in ipairs(type(task) == "table"
        and type(task.exclusiveAlternatives) == "table" and task.exclusiveAlternatives or {}) do
      add(alternative.questID, alternative.questTitle, "Excluded · exclusive choice",
        ("Mutually exclusive with %s #%s, which is planned. Right-click to do this quest instead.")
          :format(tostring(task.questTitle), tostring(task.questID)), true)
    end
  end
  local context = type(snapshot) == "table" and snapshot.planningContext
  local discovery = type(context) == "table" and context.discovery
  for _, row in ipairs(type(discovery) == "table"
      and type(discovery.unplannableQuests) == "table" and discovery.unplannableQuests or {}) do
    add(row.questID, row.questTitle, "Excluded · cannot be planned",
      "Needs " .. tostring(row.blockedKey)
        .. ", which no planned task provides (missing data or a circular requirement).")
  end
  table.sort(rows, function(a, b) return a.questID < b.questID end)
  return rows
end

local function plannerRowsByTab(snapshot)
  if type(snapshot) ~= "table" or type(snapshot.tasks) ~= "table" then
    return nil, "The planner task snapshot is unavailable."
  end
  local rows = { flight = {}, quests = {}, skills = {} }
  local seenTaskIDs, sourceOrder = {}, 0
  local function addTasks(tasks, conditional)
    for _, task in ipairs(tasks or {}) do
      sourceOrder = sourceOrder + 1
      if type(task) ~= "table" or type(task.kind) ~= "string" then
        return nil, "The route planner returned a step without a task kind."
      end
      local tabID = taskTab(task.kind)
      if not tabID then
        return nil, "The planner returned an unsupported task kind: " .. tostring(task.kind)
      end
      local taskID = task.routeKey
      if type(taskID) ~= "string" or taskID == "" then
        local trace = ToDo.RouteEventTraceState
        taskID = type(trace) == "table" and type(trace.RouteItemKey) == "function"
          and trace.RouteItemKey(task)
      end
      if type(taskID) ~= "string" or taskID == "" then
        taskID = table.concat({
          task.kind,
          tostring(task.questID or task.flightPathID or task.name or sourceOrder),
        }, ":")
      end
      if not seenTaskIDs[taskID] then
        seenTaskIDs[taskID] = true
        local title = task.objectiveText or task.questTitle or task.name
          or task.dungeonName or task.location or "Planner task"
        if (task.kind == "objective" or task.kind == "craftReagent" or task.kind == "craft")
          and task.questTitle and task.objectiveText then
          title = task.title or (task.questTitle .. ": " .. task.objectiveText)
        elseif task.kind == "bookPickup" then
          title = "Pick up: " .. tostring(task.bookName or task.questTitle or "Library book")
        elseif task.kind == "bookTurnIn" then
          title = "Turn in: " .. tostring(task.bookName or task.questTitle or "Library book")
        elseif task.kind == "turnin" then
          title = "Turn in: " .. tostring(task.questTitle or task.name or title)
        elseif task.kind == "availableQuest" then
          title = "Accept: " .. tostring(task.questTitle or task.name or title)
        elseif task.kind == "flightPath" then
          title = "Discover flight path: " .. tostring(task.questTitle or task.name or title)
        end
        local routeAnalysis = ToDo.RouteAnalysis
        local location, hasLocation
        if type(routeAnalysis) == "table"
          and type(routeAnalysis.DescribePlannerTaskLocations) == "function" then
          location, hasLocation = routeAnalysis.DescribePlannerTaskLocations(task)
        else
          hasLocation = false
        end
        local unlockQuestID = tonumber(task.conditionalAvailabilityQuestID)
        local statusText = "Planner input"
        if conditional then
          statusText = unlockQuestID and ("Conditional · quest #" .. tostring(unlockQuestID))
            or "Conditional"
        end
        rows[tabID][#rows[tabID] + 1] = {
          id = task.flightPathID,
          taskID = taskID,
          questID = task.questID or task.bookQuestID,
          quest = title,
          taskKind = task.kind,
          statusText = statusText,
          location = hasLocation and location or "NO LOCATION",
          hasLocation = hasLocation == true,
          progress = taskProgressText(task),
          level = taskLevelText(task),
          requirements = taskRequirementsText(task),
          sourceOrder = sourceOrder,
          plannerDetails = taskDetailsText(task),
          plannerTask = task,
        }
      end
    end
    return true
  end
  local added, addError = addTasks(snapshot.tasks, false)
  if not added then return nil, addError end
  added, addError = addTasks(snapshot.conditionalTasks, true)
  if not added then return nil, addError end
  for _, tabRows in pairs(rows) do
    table.sort(tabRows, function(first, second)
      if first.hasLocation ~= second.hasLocation then
        return not first.hasLocation
      end
      return first.sourceOrder < second.sourceOrder
    end)
    for _, row in ipairs(tabRows) do row.sourceOrder = nil end
  end
  rows.excluded = Explorer.PreSearchExclusionRows(snapshot)
  local _, recommendations, recommendationWarning = Explorer.ProjectRecommendedAbandons(snapshot)
  rows.recommendationWarning = recommendationWarning
  rows.recommendationsAvailable = type(recommendations) == "table"
  rows.recommendationsEnabled = type(snapshot.planningContext) == "table"
    and snapshot.planningContext.allTasksTarget == true
  rows.recommendationCount = recommendations and #recommendations or 0
  rows.recommendations = {}
  if rows.recommendationsEnabled then
    rows.recommendations[#rows.recommendations + 1] = {
      taskID = "RECOMMENDED ABANDONS",
      quest = "Optional: abandoning frees a log slot; the plan keeps these quests",
      statusText = "Abandon manually",
    }
    for _, candidate in ipairs(recommendations or {}) do
      rows.recommendations[#rows.recommendations + 1] = {
        taskID = "Quest #" .. candidate.questID,
        questID = candidate.questID,
        abandonQuestID = candidate.questID,
        quest = candidate.title,
        taskKind = "Abandon?",
        statusText = "No objective progress",
        location = string.format("%s: %.0f yd from %s", candidate.starter,
          candidate.distance, candidate.nearbyTask),
        plannerDetails = "The route keeps this quest. If you abandon it, Target Goals are updated and the route must be rebuilt.",
      }
    end
    if not recommendations or #recommendations == 0 then
      rows.recommendations[#rows.recommendations + 1] = {
        taskID = "Recommendations",
        quest = recommendations and "No eligible nearby quests found."
          or "Could not evaluate abandon recommendations.",
        abandonDetails = recommendations
          and "Suggestions require a held quest with known zero progress, a nearby enabled pickup, complete cached stages, and current reacceptance eligibility."
          or recommendationWarning,
      }
    end
    if recommendationWarning then
      rows.recommendations[#rows.recommendations + 1] = {
        taskID = "Warning",
        quest = recommendationWarning,
        plannerDetails = recommendationWarning,
        abandonDetails = recommendationWarning,
      }
    end
  end
  return rows
end

local function acquireRowFrame(slot)
  local rowFrame = rowFrames[slot]
  if rowFrame then return rowFrame end
  rowFrame = CreateFrame("Frame", nil, window.content)
  rowFrame.bg = rowFrame:CreateTexture(nil, "BACKGROUND")
  rowFrame.bg:SetAllPoints()
  rowFrame.cells = {}
  rowFrame:EnableMouse(true)
  rowFrame:SetScript("OnEnter", function(self)
    local details = self.row and self.row.abandonDetails
    if not details then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Recommended abandons", 1, 1, 1)
    GameTooltip:AddLine(details, 0.8, 0.8, 0.8, true)
    GameTooltip:Show()
  end)
  rowFrame:SetScript("OnLeave", function() GameTooltip:Hide() end)
  rowFrame:SetScript("OnMouseUp", function(self, button)
    if button ~= "RightButton" then return end
    local menu = ToDo.TaskContextMenu
    if type(menu) ~= "table" or type(menu.Open) ~= "function" then
      window.status:SetText("The task context menu is unavailable.")
      return
    end
    menu.Open(self, self.plannerTask, function(message)
      window.status:SetText(message)
    end)
  end)
  rowFrames[slot] = rowFrame
  return rowFrame
end

local function layoutVisibleRows()
  if not window then return end
  local rows = visibleList.rows
  local offset = tonumber((window.scroll.GetVerticalScroll
    and window.scroll:GetVerticalScroll())) or 0
  local viewHeight = tonumber((window.scroll:GetHeight()))
  if not viewHeight or viewHeight <= 0 then viewHeight = FALLBACK_VIEW_HEIGHT end
  local first = math.max(1, math.floor(offset / ROW_HEIGHT) + 1)
  local last = math.min(#rows, first + MAX_VISIBLE_ROWS - 1,
    math.ceil((offset + viewHeight) / ROW_HEIGHT))
  local slot = 0
  for index = first, last do
    slot = slot + 1
    local rowFrame = acquireRowFrame(slot)
    local row = rows[index]
    updateRowFrame(rowFrame, index, row, visibleList.columns, visibleList.layout,
      (index - 1) * ROW_HEIGHT)
    rowFrame.plannerTask = row.plannerTask
  end
  for index = slot + 1, #rowFrames do rowFrames[index]:Hide() end
end

local function setPlannerRowsError(rowsError)
  plannerRows = nil
  plannerInputSnapshot = nil
  pendingRowsSnapshot = nil
  lastWarning = nil
  lastError = rowsError
  lastRefreshedAt = nil
end

local function profileFlightRows(profile)
  if type(profile) ~= "table" or type(profile.continents) ~= "table" then return {} end
  local game = wow()
  local stateEnum = type(game) == "table" and type(game.Enum) == "table"
    and game.Enum.FlightPathState or {}
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local reachableState = type(stateEnum) == "table" and stateEnum.Reachable or 1
  local unreachableState = type(stateEnum) == "table" and stateEnum.Unreachable or 2
  local rows, byID = {}, {}
  for continentID, continentData in pairs(profile.continents) do
    for _, snapshot in pairs(type(continentData) == "table"
      and continentData.masters or {}) do
      local nodeIDs = {}
      for nodeID in pairs(type(snapshot) == "table" and snapshot.states or {}) do
        nodeIDs[tostring(nodeID)] = nodeID
      end
      for nodeID in pairs(type(snapshot) == "table" and snapshot.nodes or {}) do
        nodeIDs[tostring(nodeID)] = nodeID
      end
      for key, nodeID in pairs(nodeIDs) do
        local metadata = type(snapshot) == "table" and type(snapshot.nodes) == "table"
          and (snapshot.nodes[key] or snapshot.nodes[nodeID]) or {}
        local saved = type(profile.nodes) == "table"
          and (profile.nodes[key] or profile.nodes[nodeID])
        local status = type(saved) == "table" and saved.status
        local state = type(snapshot.states) == "table"
          and (snapshot.states[key] or snapshot.states[nodeID])
        if status ~= "discovered" and status ~= "notDiscovered" then
          if state == currentState or state == reachableState then
            status = "discovered"
          elseif state == unreachableState then
            status = "notDiscovered"
          else
            status = "unknown"
          end
        end
        local row = byID[tostring(nodeID)]
        if not row then
          row = {
            id = tonumber(nodeID) or nodeID,
            continentID = tonumber(continentID),
            name = type(metadata) == "table" and metadata.name or nil,
            location = type(metadata) == "table" and metadata.name
              or ("Flight path #" .. tostring(nodeID)),
            faction = type(metadata) == "table" and metadata.faction or nil,
            status = status,
            storedStatus = status,
            source = type(saved) == "table" and saved.source or "taxiMap",
            locations = type(metadata) == "table" and metadata.locations or {},
          }
          byID[tostring(nodeID)] = row
          rows[#rows + 1] = row
        elseif row.status ~= "discovered" and status == "discovered" then
          row.status = status
          row.storedStatus = status
        end
      end
    end
  end
  return rows
end

local function activeSavedFlightProfile()
  if type(FlowUpPlannerDB) ~= "table"
    or type(FlowUpPlannerDB.flightPathKnowledge) ~= "table" then
    return nil
  end
  local game = wow()
  local key
  if type(game) == "table" and type(game.UnitGUID) == "function" then
    local ok, guid = pcall(game.UnitGUID, "player")
    if ok and type(guid) == "string" and guid ~= "" then key = guid end
  end
  if not key then return nil end
  local profile = FlowUpPlannerDB.flightPathKnowledge[key]
  return type(profile) == "table" and profile or nil
end

local function profileNodeContinents(profile)
  local result = {}
  if type(profile) ~= "table" or type(profile.continents) ~= "table" then return result end
  local function collect(onlyCandidates)
    for continentID, continentData in pairs(profile.continents) do
      local numericID = tonumber(continentID)
      if numericID and (not onlyCandidates or isFlightMapCandidate(numericID)) then
        for _, snapshot in pairs(type(continentData) == "table"
          and continentData.masters or {}) do
          for nodeID in pairs(type(snapshot) == "table" and snapshot.states or {}) do
            if onlyCandidates or not result[tostring(nodeID)] then
              result[tostring(nodeID)] = numericID
            end
          end
          for nodeID in pairs(type(snapshot) == "table" and snapshot.nodes or {}) do
            if onlyCandidates or not result[tostring(nodeID)] then
              result[tostring(nodeID)] = numericID
            end
          end
        end
      end
    end
  end
  collect(true)
  collect(false)
  return result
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
  local profile = activeSavedFlightProfile()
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
  if #rows == 0 then rows = profileFlightRows(profile) end
  local continents = type(profile) == "table" and profile.continents or {}
  local continentDefinitions = flightContinentDefinitions(profile)
  local nodeContinents = profileNodeContinents(profile)
  local function groupRows(candidateRows)
    local grouped = {}
    local groupedKeys = {}
    local function markerKey(row)
      local point = type(row) == "table" and type(row.locations) == "table"
        and row.locations[1]
      local mapID = tonumber(point and point.mapID)
      local x = tonumber(point and point.x)
      local y = tonumber(point and point.y)
      if mapID and x and y then
        return string.format("%d:%.6f:%.6f", mapID, x, y)
      end
      return "id:" .. tostring(row.id)
    end
    local function preferredRow(candidate, existing)
      local candidateLegacy = tostring(candidate.name or ""):lower():match("^zzold") ~= nil
      local existingLegacy = tostring(existing.name or ""):lower():match("^zzold") ~= nil
      if candidateLegacy ~= existingLegacy then return not candidateLegacy end
      local statusRank = { notDiscovered = 1, unknown = 2, discovered = 3 }
      local candidateRank = statusRank[candidate.status] or 0
      local existingRank = statusRank[existing.status] or 0
      if candidateRank ~= existingRank then return candidateRank > existingRank end
      return tostring(candidate.name or "") < tostring(existing.name or "")
    end
    for _, row in ipairs(candidateRows) do
      if flightRowFactionAllowed(row) then
        local continentID = tonumber(row.continentID)
        local capturedContinentID = nodeContinents[tostring(row.id)]
        if capturedContinentID then continentID = capturedContinentID end
        if continentID then
          local targetID = continentID
          local rowContinentName = mapName(continentID)
          for _, continent in ipairs(continentDefinitions) do
            if rowContinentName == continent.name then
              targetID = continent.id
              break
            end
          end
          grouped[targetID] = grouped[targetID] or {}
          groupedKeys[targetID] = groupedKeys[targetID] or {}
          local key = markerKey(row)
          local existingIndex = groupedKeys[targetID][key]
          if existingIndex then
            local existing = grouped[targetID][existingIndex]
            if preferredRow(row, existing) then
              grouped[targetID][existingIndex] = row
            end
          else
            groupedKeys[targetID][key] = #grouped[targetID] + 1
            grouped[targetID][#grouped[targetID] + 1] = row
          end
        end
      end
    end
    return grouped
  end
  local byContinent = groupRows(rows)
  local visibleRows = false
  for _, continent in ipairs(continentDefinitions) do
    if type(byContinent[continent.id]) == "table"
      and #byContinent[continent.id] > 0 then
      visibleRows = true
      break
    end
  end
  if not visibleRows then
    local fallbackRows = profileFlightRows(profile)
    if #fallbackRows > 0 then
      rows = fallbackRows
      byContinent = groupRows(rows)
    end
  end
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
    local known = continentHasMasters(continentData)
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
          GameTooltip:AddLine(STATUS_LABELS[self.row.status] or "Unknown", 0.8, 0.8, 0.8)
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
      local iconTexture = FLIGHT_STATUS_TEXTURES[row.status]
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
    window.flightError:SetText(tostring(snapshotError))
    window.flightError:Show()
  elseif window.flightError then
    window.flightError:Hide()
  end
end

render = function()
  if not window or windowBuilding then return end
  if pendingRowsSnapshot then
    if not window:IsShown() then return end
    local rows, rowsError = plannerRowsByTab(pendingRowsSnapshot)
    pendingRowsSnapshot = nil
    if rows then plannerRows = rows else setPlannerRowsError(rowsError) end
  end
  updateTabs()
  updateGoalFilters()
  if activeTab == "flight" then
    renderFlightPage()
    return
  end
  if isRouteTab() then
    updatePlanStatus()
    return
  end
  local isQuestPage = activeTab == "quests"
  window.questSearchLabel:Hide()
  window.questSearch:Hide()
  window.questSearch:ClearFocus()
  window.status:ClearAllPoints()
  window.status:SetPoint("TOPLEFT", window.sourceNote, "BOTTOMLEFT", 0, -4)
  window.status:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.columnHeader:ClearAllPoints()
  window.columnHeader:SetPoint("TOPLEFT", window.status, "BOTTOMLEFT", 0, -6)
  window.columnHeader:SetPoint("TOPRIGHT", window, "TOPRIGHT", -28, 0)
  window.scroll:ClearAllPoints()
  window.scroll:SetPoint("TOPLEFT", window.columnHeader, "BOTTOMLEFT", 0, -4)
  window.scroll:SetPoint(
    "BOTTOMRIGHT", window, "BOTTOMRIGHT", -28, 44)
  local columns = TAB_COLUMNS[activeTab]
  local layout = layoutColumns(columns)
  updateColumnHeaders(columns, layout)
  window.sourceNote:SetText(TAB_SOURCE_NOTES[activeTab])
  window.sourceNote:Show()
  window.refreshButton:SetText(plannerRows and "Reload tasks" or "Load tasks")
  if not plannerRows then
    window.abandonButton:SetText("Abandons: load tasks")
    window.abandonButton:Disable()
    visibleList = { rows = {} }
    for _, rowFrame in ipairs(rowFrames) do rowFrame:Hide() end
    window.entryStatusText = lastError and ("Could not load planner tasks: "
      .. tostring(lastError)) or "Planner tasks have not been loaded."
    updatePlanStatus()
    window.empty:SetText(lastError and window.entryStatusText
      or "Click Load tasks to prepare the current filtered tasks for the planner.")
    window.empty:Show()
    window.content:SetHeight(1)
    return
  end

  local lastRows = plannerRows[activeTab] or {}
  local displayRows = isQuestPage and filterQuestRows(lastRows, questSearchText) or lastRows
  local displayTaskCount = #displayRows
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  local snapshotStale = plannerSnapshotDirty or plannerSnapshotLoading
    or type(plannerInputs) == "table" and plannerInputs.staleReason
  if snapshotStale then
    window.abandonButton:SetText("Abandons: reload tasks")
    window.abandonButton:Disable()
  elseif not plannerRows.recommendationsEnabled then
    window.abandonButton:SetText("Abandons: all-tasks only")
    window.abandonButton:Disable()
  else
    local label = not plannerRows.recommendationsAvailable and "unavailable"
      or plannerRows.recommendationCount == 0 and "none"
      or tostring(plannerRows.recommendationCount) .. " suggested"
    if plannerRows.recommendationWarning then label = label .. " (warning)" end
    window.abandonButton:SetText("Abandons: " .. label)
    window.abandonButton:Enable()
  end
  if isQuestPage and not snapshotStale and not questSearchText:match("%S")
    and (#plannerRows.recommendations > 0 or #(plannerRows.excluded or {}) > 0) then
    local combined = {}
    for _, row in ipairs(displayRows) do combined[#combined + 1] = row end
    for _, row in ipairs(plannerRows.excluded or {}) do combined[#combined + 1] = row end
    for _, row in ipairs(plannerRows.recommendations) do combined[#combined + 1] = row end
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
  local entryCount = isQuestPage and questSearchText:match("%S")
    and (tostring(displayTaskCount) .. " of " .. tostring(#lastRows) .. " planner tasks")
    or (tostring(displayTaskCount) .. " planner tasks")
  window.entryStatusText = entryCount
    .. (lastWarning and ("; " .. lastWarning) or "")
    .. (plannerRows.recommendationWarning
      and ("; " .. plannerRows.recommendationWarning) or "")
    .. (type(lastRefreshedAt) == "string" and lastRefreshedAt ~= ""
      and ("; refreshed " .. lastRefreshedAt) or "")
  updatePlanStatus()
end

-- Event reconciliation republishes the snapshot often; rows for a hidden
-- explorer are built when it is next shown.
function Explorer.UsePlannerInputSnapshot(snapshot)
  local rows, rowsError
  if type(snapshot) ~= "table" or type(snapshot.tasks) ~= "table" then
    rowsError = "The planner task snapshot is unavailable."
  elseif window and window:IsShown() then
    rows, rowsError = plannerRowsByTab(snapshot)
  end
  if rowsError then
    setPlannerRowsError(rowsError)
    if window then render() end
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
  lastRefreshedAt = type(date) == "function" and date("%H:%M:%S") or ""
  if window then render() end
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
      "Target Goals changed. Reload tasks, then build a new route.")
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
      window.status:SetText("Pause the route build before reloading Target Goals.")
      return
    end
    if buildState.paused and not buildState.pauseRequested
      and type(routeAnalysis.CancelBuildForSettingsChange) == "function" then
      routeAnalysis.CancelBuildForSettingsChange(
        "Reloading Target Goals. Build a new route when tasks are loaded.")
      buildState = routeAnalysis.GetBuildState()
    end
    if buildState.active then
      -- The worker may not stop synchronously (for example, in combat).
      window.status:SetText(
        "Stopping the paused route build before reloading Target Goals...")
      ToDo.Ports.After(0.25, function() loadPlannerTasks(buildAfterLoad) end)
      return
    end
  end
  plannerSnapshotLoadGeneration = plannerSnapshotLoadGeneration + 1
  local generation = plannerSnapshotLoadGeneration
  plannerSnapshotLoading = true
  plannerSnapshotLoadProgress = "Preparing Target Goals..."
  lastError = nil
  updatePlanStatus()

  local started, loadError = routeAnalysis.BeginBuildPlannerInputSnapshot(
    function(progress)
      if generation ~= plannerSnapshotLoadGeneration then return end
      plannerSnapshotLoadProgress = type(progress) == "string" and progress ~= ""
        and ("Loading Target Goals: " .. progress) or "Loading Target Goals..."
      if window and window.status then
        window.status:SetText(plannerSnapshotLoadProgress)
      end
    end,
    function(snapshot, snapshotError)
      if generation ~= plannerSnapshotLoadGeneration then return end
      plannerSnapshotLoading = false
      plannerSnapshotLoadProgress = nil
      if type(snapshot) ~= "table" then
        setPlannerRowsError(snapshotError or "The planner did not return a task snapshot.")
        render()
        return
      end
      plannerSnapshotDirty = false
      Explorer.UsePlannerInputSnapshot(snapshot)
      if buildAfterLoad and not plannerSnapshotDirty then
        local built, buildError = routeAnalysis.BuildRoute(snapshot)
        if built == false and window and window.status then
          window.status:SetText(tostring(buildError or "Could not build from Target Goals."))
        end
      elseif buildAfterLoad and window and window.status then
        window.status:SetText(
          "Planner inputs changed while loading. Reload Target Goals before building.")
      end
    end)
  if started == false then
    plannerSnapshotLoading = false
    plannerSnapshotLoadProgress = nil
    lastError = tostring(loadError or "Could not start Target Goals loading.")
    render()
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

local function renderBlacklist()
  if not blacklistWindow then return end
  local blacklist = ToDo.AvailableQuest
  if type(blacklist) ~= "table" or type(blacklist.GetBlacklistRows) ~= "function" then
    blacklistWindow.status:SetText("Quest blacklist is unavailable.")
    return
  end
  local entries = blacklist.GetBlacklistRows()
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
    row.questID = entry.questID
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", blacklistWindow.content, "TOPLEFT", 4, -(index - 1) * 26)
    row:SetPoint("RIGHT", blacklistWindow.content, "RIGHT", -4, 0)
    row.label:ClearAllPoints()
    row.label:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.label:SetPoint("RIGHT", row.remove, "LEFT", -6, 0)
    row.label:SetText(string.format("%s (#%d)", entry.title, entry.questID))
    row.remove:ClearAllPoints()
    row.remove:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.remove:SetScript("OnClick", function(self)
      local selectedID = self:GetParent().questID
      local removed, reason = blacklist.RemoveBlacklist(selectedID)
      if not removed then
        blacklistWindow.status:SetText(tostring(reason or "Quest was not blacklisted."))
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
  blacklistWindow.status:SetText(tostring(#entries) .. " blacklisted quests")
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
    blacklistWindow.title:SetText("Quest Blacklist")
    colorText(blacklistWindow.title, { 0.45, 0.9, 0.8 })
    local close = CreateFrame("Button", nil, blacklistWindow, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", blacklistWindow, "TOPRIGHT", -3, -3)
    blacklistWindow.status = blacklistWindow:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    blacklistWindow.status:SetPoint("TOPLEFT", blacklistWindow, "TOPLEFT", 14, -42)
    blacklistWindow.status:SetPoint("RIGHT", blacklistWindow, "RIGHT", -14, 0)
    blacklistWindow.status:SetJustifyH("LEFT")
    blacklistWindow.scroll = CreateFrame(
      "ScrollFrame", nil, blacklistWindow, "UIPanelScrollFrameTemplate")
    blacklistWindow.scroll:SetPoint("TOPLEFT", blacklistWindow, "TOPLEFT", 12, -62)
    blacklistWindow.scroll:SetPoint("BOTTOMRIGHT", blacklistWindow, "BOTTOMRIGHT", -30, 12)
    blacklistWindow.content = CreateFrame("Frame", nil, blacklistWindow.scroll)
    blacklistWindow.content:SetSize(410, 1)
    blacklistWindow.scroll:SetScrollChild(blacklistWindow.content)
    blacklistWindow.rows = {}
    blacklistWindow.empty = blacklistWindow.content:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    blacklistWindow.empty:SetPoint("TOPLEFT", blacklistWindow.content, "TOPLEFT", 6, -8)
    blacklistWindow.empty:SetText("No quests are blacklisted.")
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
  if type(UIDropDownMenu_SetWidth) == "function" then
    UIDropDownMenu_SetWidth(dropdown, width)
  end
  if type(UIDropDownMenu_Initialize) == "function" then
    UIDropDownMenu_Initialize(dropdown, function()
      for _, mode in ipairs(modes) do
        local info = UIDropDownMenu_CreateInfo()
        info.text = mode.label
        info.value = mode.id or mode.seconds
        info.func = function()
          onSelect(info.value)
        end
        info.checked = dropdown.selectedValue == info.value
        UIDropDownMenu_AddButton(info)
      end
    end)
  end
  function dropdown:SetSelection(value)
    self.selectedValue = value
    for _, mode in ipairs(modes) do
      if (mode.id or mode.seconds) == value then
        self.selectedLabel = mode.label
        break
      end
    end
    if type(UIDropDownMenu_SetSelectedValue) == "function" then
      UIDropDownMenu_SetSelectedValue(self, value)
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
  return dropdown
end

local function createWindow()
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
  window.title:SetText("Target Goals")
  colorText(window.title, { 0.45, 0.9, 0.8 })
  window.close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
  window.close:SetPoint("TOPRIGHT", window, "TOPRIGHT", -3, -3)

  window.tabs = {}
  for index, tabID in ipairs(TAB_ORDER) do
    local button = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    local width = tabID == "skills" and 112 or 92
    local offset = tabID == "flight" and 14
      or tabID == "quests" and 112
      or tabID == "skills" and 210
      or 330
    button:SetSize(width, 24)
    button:SetPoint("TOPLEFT", window, "TOPLEFT", offset, -52)
    button:SetText(TAB_LABELS[tabID])
    button.label = button:GetFontString()
    button:SetScript("OnClick", function()
      activeTab = tabID
      render()
    end)
    window.tabs[tabID] = button
  end
  window.allTasksRadio = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
  window.allTasksRadio:SetSize(22, 22)
  window.allTasksRadio:SetPoint("TOPLEFT", window, "TOPLEFT", 12, -79)
  window.allTasksRadio.label =
    window.allTasksRadio:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.allTasksRadio.label:SetPoint("LEFT", window.allTasksRadio, "RIGHT", 1, 0)
  window.allTasksRadio.label:SetText("Complete all tasks")
  window.allTasksRadio:SetScript("OnClick", function()
    markTargetGoalOptionsChanged(function()
      return ToDo.RouteAnalysis.SetPlanTarget(ToDo.PlanTarget.ALL_TASKS)
    end)
  end)
  window.reachLevelRadio = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
  window.reachLevelRadio:SetSize(22, 22)
  window.reachLevelRadio:SetPoint("TOPLEFT", window, "TOPLEFT", 190, -79)
  window.reachLevelRadio.label =
    window.reachLevelRadio:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.reachLevelRadio.label:SetPoint("LEFT", window.reachLevelRadio, "RIGHT", 1, 0)
  window.reachLevelRadio.label:SetText("Reach level")
  window.reachLevelRadio:SetScript("OnClick", function()
    markTargetGoalOptionsChanged(function()
      local options = currentTargetGoalOptions()
      local target = ToDo.PlanTarget.Normalize(options.planTarget)
      return ToDo.RouteAnalysis.SetPlanTarget(
        ToDo.PlanTarget.REACH_LEVEL, target.level)
    end)
  end)
  window.targetLevelInput = CreateFrame("EditBox", nil, window, "InputBoxTemplate")
  window.targetLevelInput:SetAutoFocus(false)
  window.targetLevelInput:SetNumeric(true)
  window.targetLevelInput:SetMaxLetters(2)
  window.targetLevelInput:SetSize(42, 22)
  window.targetLevelInput:SetPoint("LEFT", window.reachLevelRadio, "LEFT", 135, 0)
  window.targetLevelInput:SetScript("OnEnterPressed", function(edit)
    markTargetGoalOptionsChanged(function()
      return ToDo.RouteAnalysis.SetPlanTarget(
        ToDo.PlanTarget.REACH_LEVEL, edit:GetText())
    end)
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
    markTargetGoalOptionsChanged(function()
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
    markTargetGoalOptionsChanged(function()
      return ToDo.RouteAnalysis.SetMinimumQuestXPPercent(percent)
    end)
  end)
  window.targetDescription = window:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.targetDescription:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -158)
  window.targetDescription:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.targetDescription:SetHeight(22)
  window.targetDescription:SetJustifyH("LEFT")
  window.targetDescription:SetWordWrap(true)
  colorText(window.targetDescription, { 0.7, 0.75, 0.8 })
  window.editHint = window:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.editHint:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -182)
  window.editHint:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.editHint:SetHeight(34)
  window.editHint:SetJustifyH("LEFT")
  window.editHint:SetWordWrap(true)
  window.editHint:SetText(
    "You can change Target Goals during a build. Changes stop the current build; reload tasks and build again.")
  colorText(window.editHint, { 0.45, 0.9, 0.8 })
  window.routeOptionsPanel = CreateFrame("Frame", nil, window)
  window.routeOptionsPanel:SetPoint(
    "TOPLEFT", window.editHint, "BOTTOMLEFT", 0, -8)
  window.routeOptionsPanel:SetPoint("RIGHT", window, "RIGHT", -16, 0)
  window.routeOptionsPanel:SetHeight(96)
  window.itemSourceHeading =
    window.routeOptionsPanel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  window.itemSourceHeading:SetPoint(
    "TOPLEFT", window.routeOptionsPanel, "TOPLEFT", 16, -2)
  window.itemSourceHeading:SetText("Quest item sources")
  colorText(window.itemSourceHeading, { 0.45, 0.9, 0.8 })
  window.itemSourceDropdown = createSelectionDropdown(
    window.routeOptionsPanel, ToDo.RouteSettings.QuestObjectiveFallbacks, 240, function(value)
      markTargetGoalOptionsChanged(function()
        return ToDo.RouteAnalysis.SetQuestItemSources(value)
      end)
    end)
  window.itemSourceDropdown:SetPoint(
    "TOPLEFT", window.routeOptionsPanel, "TOPLEFT", 0, -22)
  window.filterPanel = CreateFrame("Frame", nil, window)
  window.filterPanel:SetPoint(
    "TOPLEFT", window.routeOptionsPanel, "BOTTOMLEFT", 0, -10)
  window.filterPanel:SetPoint("TOPRIGHT", window, "TOPRIGHT", -28, 0)
  window.filterChecks = {}
  window.refreshButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.refreshButton:SetSize(92, 24)
  window.refreshButton:SetText("Load tasks")
  window.refreshButton:SetScript("OnClick", function()
    loadPlannerTasks(false)
  end)
  window.buildRouteButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.buildRouteButton:SetSize(120, 24)
  window.buildRouteButton:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -16, 12)
  window.buildRouteButton:SetText("Build route")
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
    if plannerSnapshotLoading then return end
    local plannerInputs = ToDo.RoutePlannerInputSnapshot
    if plannerSnapshotDirty or type(plannerInputs) == "table"
      and type(plannerInputs.staleReason) == "string"
      and plannerInputs.staleReason ~= "" then
      loadPlannerTasks(true)
      return
    end
    if type(routeAnalysis) ~= "table" or type(routeAnalysis.BuildRoute) ~= "function" then
      window.status:SetText("Route building is unavailable.")
      return
    end
    if type(plannerInputSnapshot) ~= "table" then
      loadPlannerTasks(true)
      return
    end
    local built, buildError = routeAnalysis.BuildRoute(plannerInputSnapshot)
    if built == false then
      window.status:SetText(tostring(buildError or "Could not build from Target Goals."))
    end
  end)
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
  window.bestPlannerSummary = window.routingOptionsPanel:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  window.bestPlannerSummary:SetPoint(
    "TOPLEFT", window.routingOptionsPanel, "TOPLEFT", 16, -30)
  window.bestPlannerSummary:SetWidth(720)
  window.bestPlannerSummary:SetJustifyH("LEFT")
  window.bestPlannerSummary:SetJustifyV("TOP")
  window.bestPlannerSummary:SetText(
    "Using the offline-tested route search: objective-only grouping, depth-first search, "
      .. "nearest-first candidates, no greedy seed, no hand-in delay penalty, exact "
        .. "improvement checks. The nearest-first route is shown first; resume the "
        .. "build to apply advanced optimization.")
  colorText(window.bestPlannerSummary, { 0.82, 0.85, 0.88 })
  window.abandonButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.abandonButton:SetSize(220, 24)
  window.abandonButton:SetPoint("BOTTOMLEFT", window, "BOTTOMLEFT", 16, 12)
  window.abandonButton:SetScript("OnClick", function()
    local inputs = ToDo.RoutePlannerInputSnapshot
    if not plannerRows or not plannerRows.recommendationsEnabled
      or plannerSnapshotDirty or plannerSnapshotLoading
      or type(inputs) == "table" and inputs.staleReason then return end
    activeTab = "quests"
      questSearchText = ""
      window.questSearch:SetText("")
      window.questSearch:ClearFocus()
    render()
      local offset = (#plannerRows.quests + #(plannerRows.excluded or {})) * ROW_HEIGHT
      local range = window.scroll.GetVerticalScrollRange
        and tonumber(window.scroll:GetVerticalScrollRange())
      window.scroll:SetVerticalScroll(range and math.min(offset, range) or offset)
      layoutVisibleRows()
  end)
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
      window.status:SetText("The master catalog loader is unavailable.")
      return
    end
    window.loadAllButton:SetEnabled(false)
    window.loadAllButton:SetText("Loading...")
    local loaded, message = catalog.Initialize()
    if not loaded then
      window.status:SetText("Catalog load failed: " .. tostring(message))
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
  for index, continent in ipairs(FLIGHT_CONTINENTS) do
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
  windowBuilding = false
end

function Explorer.Open()
  if not window then createWindow() end
  window:Show()
  window:Raise()
  refresh()
end

function Explorer.Refresh()
  refresh()
end

function Explorer.UpdateRouteStatus()
  if window and window:IsShown() then render() else updatePlanStatus() end
end

function Explorer.SelectTab(tabID)
  if tabID ~= "route" and not TAB_COLUMNS[tabID] then
    return false, "Unknown Task Explorer tab: " .. tostring(tabID)
  end
  activeTab = tabID
  if window then render() end
  return true
end
