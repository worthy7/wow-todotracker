local ToDo = {}
local fixtures = dofile(ADDON_DIR .. "\\WoW\\FakeWoWClient.lua")
local FakeWoWClient = fixtures.FakeWoWClient

local function clientEnvironment(client)
  local environment = {}
  setmetatable(environment, {
    __index = function(_, key)
      if key == "_G" then return environment end
      local value = client[key]
      if value ~= nil then return value end
      return _G[key]
    end,
    __newindex = function(_, key, value)
      rawset(environment, key, value)
    end,
  })
  return environment
end

local function loadChunk(path, addonName, namespace, environment)
  local chunk, loadError = loadfile(path)
  if not chunk then error("could not load " .. path .. ": " .. tostring(loadError), 0) end
  setfenv(chunk, environment)
  local ok, result = pcall(chunk, addonName, namespace)
  if not ok then error(path .. ": " .. tostring(result), 0) end
  return result
end

local function loadTocFiles(tocPath, directory, addonName, namespace, environment, selected)
  local toc, openError = io.open(tocPath, "r")
  if not toc then error("could not open " .. tocPath .. ": " .. tostring(openError), 0) end
  for line in toc:lines() do
    local fileName = line:match("^([^#].-%.lua)%s*$")
    if fileName and (not selected or selected[fileName:match("[^\\]+$")]) then
      loadChunk(directory .. "\\" .. fileName, addonName, namespace, environment)
    end
  end
  toc:close()
end

local function noopFrame()
  return {
    RegisterEvent = function() end,
    SetScript = function() end,
  }
end

loadChunk(ADDON_DIR .. "\\ActionState.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\SimulationState.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\FakeWoWState.lua", "ToDoTracker", ToDo, _G)
FakeWoWClient.SetActionState(ToDo.ActionState)

local stateOptions, stateError = ToDo.FakeWoWState.Decode(ROUTE_STATE_EXPORT)
if type(stateOptions) ~= "table" then error(stateError or "Invalid FakeWoW state.", 0) end
local wow, clientError = FakeWoWClient.FromEncodedState(
  ROUTE_STATE_EXPORT, ToDo.FakeWoWState)
if not wow then error(clientError or "Could not create FakeWoW client.", 0) end
ROUTE_INPUT_STATE = stateOptions
local capturedXPState = type(stateOptions.xpState) == "table" and stateOptions.xpState or {}

wow.GetLocale = function() return "enUS" end
wow.date = os.date
wow.time = os.time
wow.UnitGUID = function() return "route-cli" end
wow.CreateFrame = noopFrame
wow.UnitXP = function() return tonumber(capturedXPState.xp) or 0 end
wow.UnitXPMax = function()
  return ToDo.QuestXPProjection.XPToNextLevel(wow.level) or 0
end
wow.GetMaxPlayerLevel = function()
  return tonumber(capturedXPState.maxLevel) or 60
end
wow.C_AddOns.GetAddOnMetadata = function(addonName, key)
  if addonName == "QuestieDB" then return QUESTIE_DB_METADATA[key] end
end
wow.C_EncodingUtil = {
  DecodeBase64 = questie_db_decode_base64,
  DecompressString = questie_db_decompress,
  DeserializeCBOR = questie_db_deserialize,
}
wow.CreateVector2D = function(x, y)
  return { GetXY = function() return x * 10000, y * 10000 end }
end
wow.C_Map.GetWorldPosFromMapPos = function(mapID, point)
  local x, y = point:GetXY()
  return mapID, { GetXY = function() return x, y end }
end
wow.C_Map.GetMapInfo = function(mapID)
  return { mapID = mapID, parentMapID = mapID == 405 and 401 or nil }
end

loadChunk(ADDON_DIR .. "\\WoW\\WoWClient.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\IntegrationPorts.lua", "ToDoTracker", ToDo, _G)
ToDo.Ports.Set("wow", wow)

local libQuestieDB = {}
loadTocFiles(QUESTIE_DB_DIR .. "\\QuestieDB_Forever.toc", QUESTIE_DB_DIR,
  "QuestieDB", libQuestieDB, clientEnvironment(wow))
ToDo.Ports.Set("questieDB", libQuestieDB)
ToDo.Ports.Set("questie", {
  ImportModule = function(_, moduleName)
    if moduleName == "QuestieDB" then return {} end
  end,
})

local mapwise = {}
local mapwiseEnvironment = clientEnvironment(wow)
mapwiseEnvironment.LibQuestieDB = libQuestieDB
local selectedMapWiseFiles = {
  ["Localization.lua"] = true,
  ["Locale_enUS.lua"] = true,
  ["SearchLocale.lua"] = true,
  ["RouteLocale.lua"] = true,
  ["Core.lua"] = true,
  ["DemandData.lua"] = true,
  ["Data.lua"] = true,
  ["NativeIndex.lua"] = true,
  ["Boundaries.lua"] = true,
  ["CoastMasks.lua"] = true,
  ["NativeMap.lua"] = true,
  ["Providers.lua"] = true,
  ["QuestieCatalog.lua"] = true,
  ["FishingPools.lua"] = true,
  ["RouteData.lua"] = true,
  ["RouteTerrain0.lua"] = true,
  ["RouteTerrain1.lua"] = true,
  ["RouteTerrain.lua"] = true,
  ["RouteRoadData.lua"] = true,
  ["RouteCitySurveyData.lua"] = true,
  ["RouteThunderBluffData.lua"] = true,
  ["RouteCitySurvey.lua"] = true,
  ["RouteRoads.lua"] = true,
  ["RoutePlanner.lua"] = true,
  ["QuestData.lua"] = true,
  ["QuestTargets.lua"] = true,
}
loadTocFiles(MAPWISE_DIR .. "\\MapWise.toc", MAPWISE_DIR, "MapWise", mapwise,
  mapwiseEnvironment, selectedMapWiseFiles)
wow.C_Map.GetWorldPosFromMapPos = function(mapID, point)
  local set, bounds = mapwise.NativeMap:Box(mapID)
  if type(bounds) ~= "table" then return nil end
  local x, y = point:GetXY()
  local worldX = bounds[1] + x * (bounds[2] - bounds[1])
  local worldY = bounds[3] + y * (bounds[4] - bounds[3])
  local continent = set == "Kalimdor" and 1 or 0
  return continent, { GetXY = function() return worldX, worldY end }
end
mapwise.db = mapwise.Defaults({})
mapwise.db.routeCharacters = mapwise.db.routeCharacters or {}
local routeCharacter = { known = {}, quotes = {} }
for nodeID, known in pairs(stateOptions.knownFlightPaths or {}) do
  if known == true then routeCharacter.known[nodeID] = true end
end
mapwise.db.routeCharacters.routeCLI = routeCharacter
mapwise.Locale:Initialize(mapwise.db)
ToDo.Ports.Set("mapwise", mapwise)
local mapwiseReady, mapwiseError = mapwise.Provider:InitializeCatalogue()
if not mapwiseReady then
  error(mapwiseError or "MapWise could not initialize its QuestieDB catalogue.", 0)
end

local addonToc = ADDON_DIR .. "\\ToDoTracker.toc"
local skippedAddonFiles = {
  ["WoW\\WoWClient.lua"] = true,
  ["IntegrationPorts.lua"] = true,
  ["ActionState.lua"] = true,
  ["SimulationState.lua"] = true,
  ["FakeWoWState.lua"] = true,
  ["FlowUpPlanner.lua"] = true,
  ["TaskExplorer.lua"] = true,
}
local toc, tocError = io.open(addonToc, "r")
if not toc then error("could not open " .. addonToc .. ": " .. tostring(tocError), 0) end
for line in toc:lines() do
  local fileName = line:match("^([^#].-%.lua)%s*$")
  if fileName and not skippedAddonFiles[fileName] then
    loadChunk(ADDON_DIR .. "\\" .. fileName, "ToDoTracker", ToDo,
      ToDo.Ports.Environment())
  end
end
toc:close()

local catalog = ToDo.MasterDataCatalog
if type(catalog) == "table" and type(catalog.Initialize) == "function" then
  local initialized, catalogStatus = catalog.Initialize()
  if not initialized then
    error("Master data catalog initialization failed: " .. tostring(catalogStatus), 0)
  end
end

loadChunk(ADDON_DIR .. "\\FlowUpPlanner.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
local routeSettings = ROUTE_SETTINGS or stateOptions.plannerSettings
local snapshot, snapshotError = ToDo.RouteAnalysis.BuildSnapshot(routeSettings)
if not snapshot then error(snapshotError or "Route analysis failed.", 0) end
ROUTE_SNAPSHOT = snapshot
