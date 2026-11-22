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
  mapWiseNodes = {},
  mapWiseData = nil,
  mapWiseProvider = nil,
  sources = {
    mapWise = { status = "unavailable", nodeCount = 0 },
  },
  warnings = {},
  warningCount = 0,
  revision = 0,
}
local readyCallback
local questAvailabilityProviders = {}
local questieDBModules = {}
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

local function copyMapWiseNodes(data)
  local nodes = {}
  for nodeID, node in pairs(type(data) == "table" and data.nodes or {}) do
    if type(node) == "table" then
      nodes[tostring(nodeID)] = {
        nodeID = tonumber(nodeID) or nodeID,
        name = node.n,
        zone = node.z,
        faction = node.f,
        continent = node.c,
        x = node.x,
        y = node.y,
      }
    end
  end
  return nodes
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
      state.mapWiseNodes = copyMapWiseNodes(data)
      state.sources.mapWise = {
        status = "ready",
        nodeCount = (function()
          local count = 0
          for _ in pairs(state.mapWiseNodes) do count = count + 1 end
          return count
        end)(),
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

local function questieDBModuleFor(questie)
  if type(questie) ~= "table" or type(questie.ImportModule) ~= "function" then
    return nil, "Questie does not expose ImportModule for master-data access."
  end
  for _, cached in ipairs(questieDBModules) do
    if cached.questie == questie then return cached end
  end

  local ok, questieDB = pcall(questie.ImportModule, questie, "QuestieDB")
  if not ok or type(questieDB) ~= "table" then
    return nil, "Questie QuestieDB module is unavailable: " .. tostring(questieDB)
  end
  local cached = { questie = questie, questieDB = questieDB, objectiveData = {} }
  questieDBModules[#questieDBModules + 1] = cached
  return cached
end

local function questExtraObjectiveProviderFor(lib)
  for _, cached in ipairs(questExtraObjectiveProviders) do
    if cached.lib == lib then return cached end
  end
  local cached = { lib = lib, quests = {}, npcs = {} }
  questExtraObjectiveProviders[#questExtraObjectiveProviders + 1] = cached
  return cached
end

local function decodeQuestieTable(value, label)
  if type(value) == "table" then return value end
  if type(value) ~= "string" then
    return nil, "QuestieDB did not provide " .. label .. " data."
  end
  local loader = loadstring or load
  if type(loader) ~= "function" then
    return nil, "This client cannot read QuestieDB " .. label .. " data."
  end
  local chunk, compileError = loader(value, "@QuestieDB:" .. label)
  if not chunk then return nil, tostring(compileError) end
  local ok, result = pcall(chunk)
  if not ok or type(result) ~= "table" then
    return nil, "QuestieDB " .. label .. " data could not be decoded."
  end
  return result
end

local function questExtraObjectiveZoneData(cache, lib)
  if cache.zoneData then return cache.zoneData end
  local support = type(lib.Support) == "table" and type(lib.Support.Get) == "function"
    and lib.Support.Get("ZoneDB")
  local private = type(support) == "table" and support.private
  if type(private) ~= "table" then
    return nil, "QuestieDB zone mapping is unavailable."
  end
  local areaMap, reason = decodeQuestieTable(private.areaIdToUiMapId, "AreaID-to-map")
  if not areaMap then return nil, reason end
  areaMap = copyTable(areaMap)
  local overrides = decodeQuestieTable(
    private.areaIdToUiMapIdOverride, "AreaID map overrides")
  if overrides then
    for area, mapID in pairs(overrides) do areaMap[area] = mapID end
  end
  cache.zoneData = {
    areaMap = areaMap,
    dungeons = type(private.dungeons) == "table" and private.dungeons or {},
  }
  return cache.zoneData
end

function Catalog.GetQuestAvailabilityProvider(options)
  local ports = ToDo.Ports
  if type(ports) ~= "table" or type(ports.Get) ~= "function" then
    error("Quest availability integration ports are unavailable.", 2)
  end

  local questie = ports.Get("questie")
  local libQuestieDB = ports.Get("questieDB")
  if type(libQuestieDB) ~= "table" then
    error("LibQuestieDB is unavailable.", 2)
  end

  local selectedOptions = copyFields(options)
  for _, cached in ipairs(questAvailabilityProviders) do
    if cached.questie == questie and cached.libQuestieDB == libQuestieDB
      and sameOptions(cached.options, selectedOptions) then
      return cached.provider
    end
  end

  local module, moduleError = questieDBModuleFor(questie)
  if not module then error(moduleError, 2) end
  local availability = ToDo.QuestAvailability
  if type(availability) ~= "table" or type(availability.FromQuestie) ~= "function" then
    error("Quest availability adapter is unavailable.", 2)
  end

  local provider = availability.FromQuestie(module.questieDB, libQuestieDB, selectedOptions)
  questAvailabilityProviders[#questAvailabilityProviders + 1] = {
    questie = questie,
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
  local ports = ToDo.Ports
  if type(ports) ~= "table" or type(ports.Get) ~= "function" then
    return nil, "Questie integration ports are unavailable."
  end
  local module, moduleError = questieDBModuleFor(ports.Get("questie"))
  if not module then return nil, moduleError end
  if module.objectiveData[questID] ~= nil then
    return module.objectiveData[questID] or nil
  end
  if type(module.questieDB.GetQuest) ~= "function" then
    return nil, "Questie's QuestieDB module does not expose GetQuest()."
  end

  local quest = module.questieDB.GetQuest(questID)
  if type(quest) ~= "table" then return nil end
  local objectiveData = quest.ObjectiveData
  if type(objectiveData) ~= "table" then
    module.objectiveData[questID] = false
    return nil
  end
  module.objectiveData[questID] = objectiveData
  return objectiveData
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
  local zoneData, zoneError = questExtraObjectiveZoneData(cache, lib)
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
  local flightPaths = ToDo.FlightPathKnowledge
  if type(flightPaths) == "table"
    and type(flightPaths.ReconcileTaskLevels) == "function" then
    local reconcileOK, taskLevelsOrError, taskLevelErrors =
      pcall(flightPaths.ReconcileTaskLevels)
    if not reconcileOK then
      addWarning("Flight-path danger levels could not be reconciled: "
        .. tostring(taskLevelsOrError))
    elseif type(taskLevelErrors) == "table" then
      local unresolved = 0
      for _ in pairs(taskLevelErrors) do unresolved = unresolved + 1 end
      if unresolved > 0 then
        addWarning(string.format(
          "%d captured flight paths have unresolved danger levels; see Unmapped Tasks.",
          unresolved))
      end
    end
  end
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
    mapWiseNodes = state.mapWiseNodes,
    sources = {
      mapWise = state.sources.mapWise,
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

function Catalog.SetReadyCallback(callback)
  readyCallback = callback
  if state.status == "ready" or state.status == "partial" then
    if type(readyCallback) == "function" then readyCallback(false) end
  end
end

return Catalog
