local _, ToDo = ...
ToDo = ToDo or {}

local Catalog = {}
ToDo.MasterDataCatalog = Catalog

local MAX_WARNINGS = 12
local MAX_PARENT_DEPTH = 64
local EXTRA_OBJECTIVE_NPC_FIELDS = {
  "name", "subName", "friendlyToFaction", "npcFlags", "spawns",
}

local state = {
  status = "notStarted",
  mapWiseData = nil,
  mapWiseProvider = nil,
  bankerRawPoints = nil,
  bankerPoints = nil,
  bankerProvider = nil,
  bankerPointError = nil,
  sources = {
    mapWise = { status = "unavailable", nodeCount = 0 },
    bankers = { status = "unavailable", locationCount = 0 },
  },
  warnings = {},
  warningCount = 0,
  revision = 0,
}
local readyCallback
local questAvailabilityProviders = {}
local questExtraObjectiveProviders = {}
local questTaskProviders = {}

local function addWarning(message)
  state.warningCount = state.warningCount + 1
  if #state.warnings < MAX_WARNINGS then
    state.warnings[#state.warnings + 1] = tostring(message)
  end
end

local function copyFields(source)
  local result = {}
  for key, value in pairs(type(source) == "table" and source or {}) do
    result[key] = value
  end
  return result
end

local function copyTable(source)
  local result = {}
  for key, value in pairs(type(source) == "table" and source or {}) do
    result[key] = type(value) == "table" and copyTable(value) or value
  end
  return result
end

local function captureProviderCatalogs()
  local ports = ToDo.Ports
  local mapWise = type(ports) == "table" and ports.Get("mapwise")
  local planner = type(mapWise) == "table" and mapWise.RoutePlanner
  if type(planner) == "table" and type(planner.Data) == "function" then
    local dataOK, data = pcall(planner.Data, planner)
    if dataOK and type(data) == "table" and type(data.nodes) == "table" then
      state.mapWiseData = data
      state.mapWiseProvider = mapWise
      state.sources.mapWise = {
        status = "ready",
      }
    else
      state.sources.mapWise.status = "unavailable"
      state.sources.mapWise.error = "MapWise route-node catalog is unavailable."
      addWarning("MapWise route-node catalog is unavailable: "
        .. tostring(dataOK and "route data is missing nodes" or data))
    end
  else
    state.sources.mapWise.status = "unavailable"
    state.sources.mapWise.error = "MapWise RoutePlanner.Data() is unavailable."
    addWarning("MapWise RoutePlanner.Data() is unavailable.")
  end

  local provider = type(mapWise) == "table" and mapWise.Provider
  local npcRecords = type(provider) == "table"
      and type(provider.kinds) == "table" and provider.kinds.npc
  if type(npcRecords) ~= "table" or type(provider.Entity) ~= "function" then
    state.sources.bankers = {
      status = "unavailable",
      locationCount = 0,
      error = "MapWise banker service catalog is unavailable.",
    }
    return
  end

  local rawPoints, seen = {}, {}
  local bankerCount, missingPositionCount = 0, 0
  for _, record in ipairs(npcRecords) do
    local isBanker = false
    for _, service in ipairs(type(record) == "table"
        and type(record.services) == "table" and record.services or {}) do
      if service == "banker" then
        isBanker = true
        break
      end
    end
    if isBanker then
      bankerCount = bankerCount + 1
      local entityOK, entity = pcall(provider.Entity, provider, record)
      if entityOK and type(entity) == "table"
        and type(entity.positions) == "table" then
        for _, position in ipairs(entity.positions) do
          local mapID = tonumber(position.zone)
          local x, y = tonumber(position.x), tonumber(position.y)
          if mapID and mapID > 0 and x and y
            and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
            local npcID = tonumber(record.gameId)
              or tonumber(tostring(record.id or ""):match("^n(%d+)$"))
            local key = table.concat({
              tostring(npcID or record.id), tostring(mapID),
              string.format("%.7f", x), string.format("%.7f", y),
            }, ":")
            if not seen[key] then
              seen[key] = true
              rawPoints[#rawPoints + 1] = {
                mapID = mapID,
                x = x,
                y = y,
                name = entity.name or record.name or "Banker",
                npcID = npcID,
                faction = entity.faction or record.faction,
                positionSource = entity.positionSource or record.source,
              }
            end
          end
        end
      else
        missingPositionCount = missingPositionCount + 1
      end
    end
  end
  state.bankerRawPoints = rawPoints
  state.bankerProvider = mapWise
  state.sources.bankers = {
    status = #rawPoints > 0 and "ready" or "unavailable",
    locationCount = #rawPoints,
    bankerCount = bankerCount,
    missingPositionCount = missingPositionCount,
    source = "MapWise NPC service catalog",
  }
end

function Catalog.ResolveCurrentMapRoot(game)
  local ports = ToDo.Ports
  game = game or type(ports) == "table" and ports.Get("wow")
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapAPI) ~= "table" then return nil, "C_Map is unavailable." end

  local startMapID, startMapSource
  if type(mapAPI.GetBestMapForUnit) == "function" then
    local ok, mapID = pcall(mapAPI.GetBestMapForUnit, "player")
    if ok then
      startMapID = tonumber(mapID)
      if startMapID then startMapSource = "C_Map.GetBestMapForUnit" end
    else
      startMapSource = "C_Map.GetBestMapForUnit failed: " .. tostring(mapID)
    end
  end
  if (not startMapID or startMapID <= 0) and type(game) == "table"
    and type(game.GetCurrentMapAreaID) == "function" then
    local ok, mapID = pcall(game.GetCurrentMapAreaID)
    if ok and tonumber(mapID) and tonumber(mapID) > 0 then
      startMapID = tonumber(mapID)
      startMapSource = "GetCurrentMapAreaID fallback"
    end
  end
  if (not startMapID or startMapID <= 0) and type(game) == "table"
    and type(game.WorldMapFrame) == "table" then
    local frame = game.WorldMapFrame
    local shownOK, shown = false, false
    if type(frame.IsShown) == "function" then shownOK, shown = pcall(frame.IsShown, frame) end
    if shownOK and shown and type(frame.GetMapID) == "function" then
      local mapOK, mapID = pcall(frame.GetMapID, frame)
      if mapOK and tonumber(mapID) and tonumber(mapID) > 0 then
        startMapID = tonumber(mapID)
        startMapSource = "WorldMapFrame fallback"
      end
    end
  end
  if not startMapID or startMapID <= 0 or startMapID ~= math.floor(startMapID) then
    return nil, startMapSource or "The player's current UI map is unavailable."
  end

  local result = {
    startMapID = startMapID,
    startMapSource = startMapSource,
    rootMapID = startMapID,
    chain = {},
    complete = false,
  }
  if type(mapAPI.GetMapInfo) ~= "function" then
    result.error = "C_Map.GetMapInfo is unavailable; using the current map as a scan root."
    return result
  end

  local seen, currentMapID = {}, startMapID
  for _ = 1, MAX_PARENT_DEPTH do
    if seen[currentMapID] then
      result.error = "The map parent chain contains a cycle at UI map "
        .. tostring(currentMapID) .. "."
      return result
    end
    seen[currentMapID] = true
    local infoOK, info = pcall(mapAPI.GetMapInfo, currentMapID)
    if not infoOK or type(info) ~= "table" then
      result.error = "C_Map.GetMapInfo failed for UI map "
        .. tostring(currentMapID) .. ": " .. tostring(info)
      return result
    end

    local mapID = tonumber(info.mapID) or currentMapID
    local parentMapID = tonumber(info.parentMapID)
    result.chain[#result.chain + 1] = {
      mapID = mapID,
      name = info.name,
      mapType = info.mapType,
      parentMapID = parentMapID,
    }
    result.rootMapID = mapID
    if parentMapID == nil then
      result.error = "C_Map.GetMapInfo omitted parentMapID for UI map "
        .. tostring(mapID) .. "."
      return result
    elseif parentMapID == 0 or parentMapID == mapID then
      result.complete = true
      return result
    end
    currentMapID = parentMapID
  end

  result.error = "The map parent chain exceeded " .. tostring(MAX_PARENT_DEPTH) .. " levels."
  return result
end

local function sameOptions(first, second)
  for key, value in pairs(first) do
    if second[key] ~= value then return false end
  end
  for key, value in pairs(second) do
    if first[key] ~= value then return false end
  end
  return true
end

local function questExtraObjectiveProviderFor(lib)
  for _, cached in ipairs(questExtraObjectiveProviders) do
    if cached.lib == lib then return cached end
  end
  local cached = { lib = lib, quests = {}, npcs = {} }
  questExtraObjectiveProviders[#questExtraObjectiveProviders + 1] = cached
  return cached
end

function Catalog.GetQuestAvailabilityProvider(options)
  local ports = ToDo.Ports
  if type(ports) ~= "table" or type(ports.Get) ~= "function" then
    error("Quest availability integration ports are unavailable.", 2)
  end

  local libQuestieDB = ports.Get("questieDB")
  if type(libQuestieDB) ~= "table" then
    error("LibQuestieDB is unavailable.", 2)
  end
  local questieDB, databaseError = ToDo.QuestieData.Database()
  if not questieDB then error(databaseError, 2) end

  local selectedOptions = copyFields(options)
  for _, cached in ipairs(questAvailabilityProviders) do
    if cached.questieDB == questieDB and cached.libQuestieDB == libQuestieDB
      and sameOptions(cached.options, selectedOptions) then
      return cached.provider
    end
  end

  local availability = ToDo.QuestAvailability
  if type(availability) ~= "table" or type(availability.FromQuestie) ~= "function" then
    error("Quest availability adapter is unavailable.", 2)
  end

  local provider = availability.FromQuestie(questieDB, libQuestieDB, selectedOptions)
  questAvailabilityProviders[#questAvailabilityProviders + 1] = {
    questieDB = questieDB,
    libQuestieDB = libQuestieDB,
    options = selectedOptions,
    provider = provider,
  }
  return provider
end

function Catalog.GetQuestObjectiveData(questID)
  questID = tonumber(questID)
  if not questID or questID <= 0 or questID ~= math.floor(questID) then
    return nil, "A valid quest ID is required."
  end
  local questieDB, databaseError = ToDo.QuestieData.Database()
  if not questieDB then return nil, databaseError end
  local quest = questieDB.GetQuest(questID)
  return type(quest) == "table" and type(quest.ObjectiveData) == "table"
    and quest.ObjectiveData or nil
end

function Catalog.GetQuestExtraObjectiveData(questID)
  questID = tonumber(questID)
  if not questID or questID <= 0 or questID ~= math.floor(questID) then
    return nil, "A valid quest ID is required."
  end
  local ports = ToDo.Ports
  if type(ports) ~= "table" or type(ports.Get) ~= "function" then
    return nil, "Questie integration ports are unavailable."
  end
  local lib = ports.Get("questieDB")
  if type(lib) ~= "table" then return nil, "QuestieDB is unavailable." end
  if type(lib.Quest) ~= "table" or type(lib.Quest.Get) ~= "function" then
    return nil, "QuestieDB quest data is unavailable."
  end
  if type(lib.Npc) ~= "table" or type(lib.Npc.GetAll) ~= "function" then
    return nil, "QuestieDB NPC spawn data is unavailable."
  end

  local cache = questExtraObjectiveProviderFor(lib)
  local npcs = cache.quests[questID]
  if npcs == nil then
    local extraObjectives = lib.Quest.Get(questID, "extraObjectives")
    if type(extraObjectives) ~= "table" then
      cache.quests[questID] = false
      return nil, "QuestieDB has no extra-objective references for this quest."
    end

    local npcIDs, seen = {}, {}
    for _, extra in ipairs(extraObjectives) do
      local references = type(extra) == "table" and extra[5]
      for _, reference in ipairs(type(references) == "table" and references or {}) do
        local npcID = type(reference) == "table" and reference[1] == "monster"
          and tonumber(reference[2])
        if npcID and npcID > 0 and npcID == math.floor(npcID) and not seen[npcID] then
          seen[npcID] = true
          npcIDs[#npcIDs + 1] = npcID
        end
      end
    end

    npcs = {}
    for _, npcID in ipairs(npcIDs) do
      local npc = cache.npcs[npcID]
      if npc == nil then
        local packed = lib.Npc.GetAll(npcID, EXTRA_OBJECTIVE_NPC_FIELDS)
        npc = type(packed) == "table" and {
          id = npcID,
          name = packed[1],
          spawns = packed[5],
        } or false
        cache.npcs[npcID] = npc
      end
      npcs[#npcs + 1] = npc or { id = npcID }
    end
    cache.quests[questID] = npcs
  elseif npcs == false then
    return nil, "QuestieDB has no extra-objective references for this quest."
  end

  if #npcs == 0 then return { areaMap = {}, dungeons = {}, npcs = {} } end
  local zoneData, zoneError = ToDo.QuestieData.ZoneDB()
  if not zoneData then return nil, zoneError end
  local copiedNPCs = {}
  for index, npc in ipairs(npcs) do
    copiedNPCs[index] = {
      id = npc.id,
      name = npc.name,
      spawns = copyTable(npc.spawns),
    }
  end
  return {
    areaMap = zoneData.areaMap,
    dungeons = zoneData.dungeons,
    npcs = copiedNPCs,
  }
end

local function objectiveDataMatchesGoal(goal, data)
  if type(goal) ~= "table" or type(data) ~= "table" then return false end
  local kind = type(data.Type) == "string" and data.Type:lower()
  local id = tonumber(goal.id)
  if goal.kind == "npc" then
    if kind == "monster" then return id ~= nil and id == tonumber(data.Id) end
    if kind ~= "killcredit" then return false end
    if id == tonumber(data.RootId) then return true end
    for _, npcID in pairs(type(data.IdList) == "table" and data.IdList or {}) do
      if id == tonumber(npcID) then return true end
    end
    for _, npcID in ipairs(goal.npcIDs or {}) do
      if tonumber(data.RootId) == tonumber(npcID) then return true end
      for _, targetID in pairs(type(data.IdList) == "table" and data.IdList or {}) do
        if tonumber(targetID) == tonumber(npcID) then return true end
      end
    end
    return false
  end
  local expectedType = goal.kind == "item" and "item"
    or goal.kind == "object" and "object"
    or goal.kind == "spell" and "spell"
    or goal.kind == "reputation" and "reputation"
    or goal.kind == "event" and "event"
  if expectedType == "event" or expectedType == "reputation" then
    return kind == expectedType and (id == nil or id == tonumber(data.Id))
  end
  return expectedType ~= nil and kind == expectedType
    and id ~= nil and id == tonumber(data.Id)
end

function Catalog.GetQuestTaskData(questID)
  questID = tonumber(questID)
  if not questID or questID <= 0 or questID ~= math.floor(questID) then
    return nil, "A valid quest ID is required."
  end
  local ports = ToDo.Ports
  if type(ports) ~= "table" or type(ports.Get) ~= "function" then
    return nil, "Questie integration ports are unavailable."
  end
  local questie, lib = ports.Get("questie"), ports.Get("questieDB")
  if type(lib) ~= "table" then
    return nil, "QuestieDB task data is unavailable."
  end

  local polestarReady = type(ToDo.PolestarSources) == "table"
    and ToDo.PolestarSources.IsReady() or false
  local cache
  for _, candidate in ipairs(questTaskProviders) do
    if candidate.questie == questie and candidate.lib == lib
      and candidate.polestar == polestarReady then
      cache = candidate
      break
    end
  end
  if not cache then
    cache = { questie = questie, lib = lib, polestar = polestarReady, quests = {} }
    questTaskProviders[#questTaskProviders + 1] = cache
  end
  local cached = cache.quests[questID]
  if cached ~= nil then return cached or nil end

  local sources = ToDo.QuestieSources
  if type(sources) ~= "table" or type(sources.QuestTaskPlan) ~= "function" then
    return nil, "The Questie-backed quest task catalog is unavailable."
  end
  local ok, plan, reason = pcall(sources.QuestTaskPlan, questID)
  if not ok then
    return nil, "Could not prepare Questie quest task data: " .. tostring(plan)
  end
  if type(plan) ~= "table" then
    return nil, reason or "QuestieDB returned no quest task data."
  end
  if polestarReady then
    local enriched, enrichError = pcall(ToDo.PolestarSources.EnrichQuestPlan, plan, questID)
    if not enriched then plan.polestarError = tostring(enrichError) end
  end

  local objectiveData, objectiveError = Catalog.GetQuestObjectiveData(questID)
  plan.objectiveData = objectiveData
  plan.objectiveDataError = objectiveError
  if type(sources.QuestExtraObjectivePoints) == "function" then
    local extraOK, extraPoints, extraPointError, extraNames =
      pcall(sources.QuestExtraObjectivePoints, questID)
    if extraOK then
      plan.extraObjectivePoints = type(extraPoints) == "table" and extraPoints or {}
      plan.extraObjectivePointError = extraPointError
      plan.extraObjectiveNames = type(extraNames) == "table" and extraNames or {}
    else
      plan.extraObjectivePoints = {}
      plan.extraObjectivePointError = tostring(extraPoints)
    end
  end
  local matchedData = {}
  for _, goal in ipairs(plan.goals or {}) do
    local match
    for index, data in ipairs(objectiveData or {}) do
      if not matchedData[index] and objectiveDataMatchesGoal(goal, data) then
        if match then match = nil; break end
        match = index
      end
    end
    if match then
      matchedData[match] = true
      goal.objectiveIndex = match
      local extraLocation = type(plan.extraObjectiveLocationsByIndex) == "table"
        and plan.extraObjectiveLocationsByIndex[match]
      if type(extraLocation) == "table" and type(extraLocation.points) == "table" then
        goal.extraObjectiveLocations = extraLocation.points
        goal.points = type(goal.points) == "table" and goal.points or {}
        for _, candidate in ipairs(extraLocation.points) do
          local duplicate = false
          for _, existing in ipairs(goal.points) do
            if type(existing) == "table" and tonumber(existing.zone or existing.mapID)
                == tonumber(candidate.zone or candidate.mapID)
              and tonumber(existing.x) == tonumber(candidate.x)
              and tonumber(existing.y) == tonumber(candidate.y) then
              duplicate = true
              break
            end
          end
          if not duplicate then goal.points[#goal.points + 1] = candidate end
        end
      end
    end
  end
  cache.quests[questID] = plan
  return plan
end

function Catalog.Initialize()
  if state.status ~= "notStarted" then
    return state.status ~= "failed", state.status
  end

  state.status = "loading"
  captureProviderCatalogs()
  state.status = state.warningCount > 0 and "partial" or "ready"
  state.revision = state.revision + 1

  if type(ToDo.LogDiagnostic) == "function" then
    ToDo.LogDiagnostic("Master data catalog", string.format(
      "Loaded provider catalogs: MapWise=%s status=%s warnings=%d.",
      tostring(state.sources.mapWise.status),
      state.status, state.warningCount))
  end
  local explorer = ToDo.TaskExplorer
  if type(explorer) == "table" and type(explorer.Refresh) == "function" then
    explorer.Refresh()
  end
  if type(readyCallback) == "function" then readyCallback(false) end
  return true, state.status
end

function Catalog.GetSnapshot()
  return {
    status = state.status,
    revision = state.revision,
    sources = {
      mapWise = state.sources.mapWise,
      bankers = state.sources.bankers,
    },
    warnings = state.warnings,
    warningCount = state.warningCount,
  }
end

function Catalog.GetMapWiseData(provider)
  if provider ~= nil and provider ~= state.mapWiseProvider then
    return nil, "The cached MapWise catalog belongs to a different provider."
  end
  if type(state.mapWiseData) == "table" then return state.mapWiseData end
  return nil, "MapWise catalog data has not been loaded."
end

function Catalog.GetBankerPoints(provider)
  if provider ~= nil and provider ~= state.bankerProvider then
    return nil, "The cached banker catalog belongs to a different MapWise provider."
  end
  if type(state.bankerPoints) == "table" then return state.bankerPoints end
  if type(state.bankerRawPoints) ~= "table" then
    return nil, state.sources.bankers and state.sources.bankers.error
      or "MapWise banker locations have not been loaded."
  end
  local world = type(ToDo.WorldContext) == "table" and ToDo.WorldContext.World
  if type(world) ~= "function" then
    state.bankerPointError = "WoW map coordinate conversion is unavailable."
    return nil, state.bankerPointError
  end

  local points = {}
  for _, raw in ipairs(state.bankerRawPoints) do
    local ok, point, reason = pcall(world, raw.mapID, raw.x, raw.y, raw.name)
    if ok and type(point) == "table" then
      point.name = raw.name
      point.n = raw.name
      point.bankNPCID = raw.npcID
      point.bankFaction = raw.faction
      point.bankLocationSource = raw.positionSource
      point.masterDataSource = "MapWise"
      points[#points + 1] = point
    elseif not ok then
      state.bankerPointError = tostring(point)
    elseif reason then
      state.bankerPointError = tostring(reason)
    end
  end
  table.sort(points, function(left, right)
    if left.c ~= right.c then return left.c < right.c end
    if left.x ~= right.x then return left.x < right.x end
    if left.y ~= right.y then return left.y < right.y end
    return (left.bankNPCID or 0) < (right.bankNPCID or 0)
  end)
  state.bankerPoints = points
  state.sources.bankers.locationCount = #points
  state.sources.bankers.status = #points > 0 and "ready" or "unavailable"
  state.sources.bankers.error = state.bankerPointError
  return points
end

function Catalog.SetReadyCallback(callback)
  readyCallback = callback
  if state.status == "ready" or state.status == "partial" then
    if type(readyCallback) == "function" then readyCallback(false) end
  end
end

return Catalog
