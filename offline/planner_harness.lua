-- Offline runtime for the planner service and web API.
--
-- Preview mode (ROUTE_PREVIEW_ONLY): replays raw simulation actions on a
-- FakeWoW client without loading QuestieDB or MapWise, and exposes
-- ROUTE_ANALYSIS_SESSION.
--
-- Full mode: loads master data (QuestieDB, MapWise, the addon TOC) once per
-- environment, then exposes ROUTE_RUNTIME. Every request seeds the runtime
-- from a TTFW state export via SeedState; the runtime keeps no task history
-- and no undo stack. Callers own their own state-export history.
local ToDo = {}
local fixtures = dofile(ADDON_DIR .. "\\WoW\\FakeWoWClient.lua")
local routeStateDeltas = dofile(ADDON_DIR .. "\\offline\\route_state_deltas.lua")
local FakeWoWClient = fixtures.FakeWoWClient

-- Standard Lua globals the fake client never provides. Copying them into each
-- addon environment avoids a metamethod call per lookup in the hot QuestieDB
-- and MapWise loaders; client and addon globals still resolve dynamically.
local STANDARD_GLOBALS = {
  "assert", "error", "getmetatable", "ipairs", "next", "pairs", "pcall",
  "rawequal", "rawget", "rawset", "select", "setmetatable", "tonumber",
  "tostring", "type", "unpack", "xpcall", "math", "string", "table",
}

local function clientEnvironment(client)
  local environment = {}
  for _, key in ipairs(STANDARD_GLOBALS) do
    if client[key] == nil then environment[key] = _G[key] end
  end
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

loadChunk(ADDON_DIR .. "\\core\\ActionState.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\core\\FakeWoWState.lua", "ToDoTracker", ToDo, _G)
FakeWoWClient.SetActionState(ToDo.ActionState)

-- Mutable per-seed runtime state. All session closures read these upvalues.
local wow
local inputState
local capturedXPState = {}
local hasMapPosition = false
local routeSettings
local routeActionTrace = {}

local function copyWorldPosition(position)
  if type(position) ~= "table" then return nil end
  return {
    c = position.c,
    x = position.x,
    y = position.y,
    zone = position.zone,
  }
end

local function copyXPState(state)
  if type(state) ~= "table" or tonumber(state.level) == nil
    or tonumber(state.xp) == nil or tonumber(state.maxLevel) == nil then
    return nil
  end
  local copied, copyError = ToDo.QuestXPProjection.CopyState(state)
  if not copied then error(copyError or "Could not copy XP state.", 0) end
  return copied
end

local function captureSimulationState()
  local state = wow.actionState
  return {
    level = wow.level,
    faction = wow.faction,
    class = wow.class,
    classMask = state.classMask,
    race = wow.race,
    raceMask = state.raceMask,
    inCombat = wow.inCombat,
    mapPosition = hasMapPosition and wow.position or nil,
    worldPosition = wow.worldPosition,
    quests = wow.quests,
    completedQuests = wow.completedQuests,
    questObjectives = state.questObjectives,
    questReadyToTurnIn = state.questReadyToTurnIn,
    bags = wow.bags,
    bank = wow.bank,
    knownFlightPaths = state.knownFlightPaths,
    flightPathStatuses = state.flightPathStatuses,
    skills = state.skills,
    knownSpells = state.knownSpells,
    knownRecipes = state.knownRecipes,
    recipeCatalog = ToDo.RecipeCatalog and next(ToDo.RecipeCatalog.Get()) ~= nil
      and ToDo.RecipeCatalog.Get() or nil,
    professions = state.professions,
    professionSlots = state.professionSlots,
    classTrainerSpellsDue = state.classTrainerSpellsDue,
    reputation = state.reputation,
    xpState = capturedXPState,
    plannerSettings = routeSettings,
  }
end

local questLogDefinitions = {}
local itemNameCache = {}

local function questDefinition(questID, lib)
  local definition = questLogDefinitions[questID]
  local getQuest = type(lib) == "table" and type(lib.Quest) == "table"
    and lib.Quest.GetAll
  if definition == nil and type(getQuest) == "function" then
    definition = getQuest(questID, { "name", "objectivesText", "questLevel", "requiredLevel" })
    questLogDefinitions[questID] = type(definition) == "table" and definition or false
  end
  return type(definition) == "table" and definition or nil
end

local function addQuestLevels(row, definition)
  if definition then
    row.questLevel = tonumber(definition[3]) or row.questLevel
    row.requiredPlayerLevel = tonumber(definition[4]) or row.requiredPlayerLevel
  end
  return row
end

local function addRouteQuestLevels(stop, lib)
  if stop and stop.questID and (stop.kind == "availableQuest"
    or stop.kind == "objective" or stop.kind == "turnin") then
    addQuestLevels(stop, questDefinition(stop.questID, lib))
  end
end

local function buildQuestLog(state, lib, omitCompleted)
  local function byQuestID(a, b) return a.questID < b.questID end
  local entries = {}
  for questID, quest in pairs(state.quests) do
    if type(questID) == "number" and quest then
      local definition = questDefinition(questID, lib)
      local record = type(quest) == "table" and quest or {}
      local captured = state.questObjectives[questID]
      captured = type(captured) == "table" and captured or {}
      local texts = definition and definition[2] or {}
      local objectiveIDs = {}
      for id in pairs(type(texts) == "table" and texts or {}) do
        if type(id) == "number" then objectiveIDs[id] = true end
      end
      for id in pairs(captured) do
        if type(id) == "number" then objectiveIDs[id] = true end
      end
      local objectives = {}
      for id in pairs(objectiveIDs) do
        local progress = type(captured[id]) == "table" and captured[id] or {}
        local current = progress.current or progress.numFulfilled
        local required = progress.required or progress.numRequired
        objectives[#objectives + 1] = {
          id = id,
          text = progress.text or (type(texts) == "table" and texts[id]) or nil,
          current = current,
          required = required,
          complete = progress.complete == true or progress.finished == true
            or (type(current) == "number" and type(required) == "number"
              and required > 0 and current >= required),
        }
      end
      table.sort(objectives, function(a, b) return a.id < b.id end)
      local ready = state.questReadyToTurnIn[questID]
      if ready == nil then ready = record.complete end
      entries[#entries + 1] = addQuestLevels({
        questID = questID,
        title = record.title or record.name or (definition and definition[1]),
        readyToTurnIn = ready == true,
        objectives = objectives,
      }, definition)
    end
  end
  local completedEntries = {}
  for questID, completed in pairs(omitCompleted and {} or state.completedQuests) do
    if type(questID) == "number" and completed == true then
      local definition = questDefinition(questID, lib)
      completedEntries[#completedEntries + 1] = addQuestLevels({
        questID = questID,
        title = definition and definition[1],
      }, definition)
    end
  end
  table.sort(entries, byQuestID)
  table.sort(completedEntries, byQuestID)
  return {
    entries = entries,
    completedEntries = not omitCompleted and completedEntries or nil,
    capacity = ToDo.ActionState.MAX_QUEST_LOG_SIZE,
  }
end

local function buildItemNames(state, lib)
  local names = {}
  local getItem = type(lib) == "table" and type(lib.Item) == "table" and lib.Item.GetAll
  if type(getItem) ~= "function" then return names end
  local function addNames(items)
    for itemID in pairs(items) do
      local name = itemNameCache[itemID]
      if not name then
        local fields = getItem(itemID, { "name" })
        name = type(fields) == "table" and fields[1]
        if type(name) == "string" and name ~= "" then
          itemNameCache[itemID] = name
        else
          name = nil
        end
      end
      names[tostring(itemID)] = name
    end
  end
  addNames(state.bags)
  addNames(state.bank)
  return names
end

-- Route steps can number in the thousands, so their snapshots omit data that
-- would be repeated at every step: the static master recipe catalog (cached in
-- the runtime; seeding without one keeps the cache) and the titled
-- completed-quest list (state.completedQuests still lists the IDs). Later
-- route steps are sent as deltas, so they also skip the state export.
local function createStateSnapshot(routeStep, withoutExport)
  local state = captureSimulationState()
  if routeStep then state.recipeCatalog = nil end
  local stateExport, exportError
  if not withoutExport then
    stateExport, exportError = ToDo.FakeWoWState.Encode(state)
    if type(stateExport) ~= "string" then
      error("Could not encode the FakeWoW state snapshot: "
        .. tostring(exportError), 0)
    end
  end
  local lib = ToDo.Ports and ToDo.Ports.Get("questieDB")
  return {
    state = state,
    stateExport = stateExport,
    questLog = buildQuestLog(state, lib, routeStep),
    itemNames = buildItemNames(state, lib),
  }
end

local function applySimulationAction(action)
  local index = #routeActionTrace + 1
  local _, events, delta = wow:ApplyAction(action)
  if action.type == "move" then hasMapPosition = true end
  routeActionTrace[index] = {
    index = index,
    action = action,
    events = events,
    delta = delta,
    state = captureSimulationState(),
  }
  return routeActionTrace[index]
end

local function decodeSeedState(stateExport)
  local stateOptions, stateError = ToDo.FakeWoWState.Decode(stateExport)
  if type(stateOptions) ~= "table" then
    error(stateError or "Invalid FakeWoW state.", 0)
  end
  local client, clientError = FakeWoWClient.FromEncodedState(
    stateExport, ToDo.FakeWoWState)
  if not client then error(clientError or "Could not create FakeWoW client.", 0) end
  return stateOptions, client
end

if ROUTE_PREVIEW_ONLY then
  local stateOptions, client = decodeSeedState(ROUTE_STATE_EXPORT)
  wow = client
  inputState = stateOptions
  capturedXPState = type(stateOptions.xpState) == "table" and stateOptions.xpState or {}
  hasMapPosition = stateOptions.mapPosition ~= nil
  routeSettings = stateOptions.plannerSettings
  for _, action in ipairs(ROUTE_ACTIONS or {}) do
    applySimulationAction(action)
  end
  ROUTE_ANALYSIS_SESSION = {
    GetState = captureSimulationState,
    GetStateSnapshot = createStateSnapshot,
    GetInputState = function() return inputState end,
    GetActionTrace = function() return routeActionTrace end,
    ApplyAction = applySimulationAction,
  }
  return
end

-- Full mode: master data loaded once; per-seed state swapped underneath it.
local masterInitialized = false
local mapwise
local mapwiseRouteKnown

-- QuestieDB and MapWise capture this proxy at load time; it always reads the
-- currently seeded client so re-seeding does not leave them a stale client.
-- Its __index is repointed whenever the client changes (see setClient).
local wowProxyMeta = {}
local wowProxy = setmetatable({}, wowProxyMeta)
local function setClient(client)
  wow = client
  wowProxyMeta.__index = client
end

local function applyClientOverrides()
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
    return { GetXY = function() return x, y end }
  end
  if mapwise then
    local worldBySet = { Azeroth = 0, Kalimdor = 1, ["2991"] = 2991 }
    wow.C_Map.GetWorldPosFromMapPos = function(mapID, point)
      local set, bounds = mapwise.NativeMap:Box(mapID)
      if type(bounds) ~= "table" then return nil end
      local x, y = point:GetXY()
      -- MapWise terrain bounds are west/north; C_Map vectors are north/west.
      local west = bounds[1] + x * (bounds[2] - bounds[1])
      local north = bounds[3] + y * (bounds[4] - bounds[3])
      local continent = worldBySet[set]
      if continent == nil then return nil end
      return continent, { GetXY = function() return north, west end }
    end
  else
    wow.C_Map.GetWorldPosFromMapPos = function(mapID, point)
      local x, y = point:GetXY()
      return mapID, { GetXY = function() return x, y end }
    end
  end
  wow.C_Map.GetMapInfo = function(mapID)
    return { mapID = mapID, parentMapID = mapID == 405 and 401 or nil }
  end
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) == "table" and type(catalog.GetQuestTaskData) == "function" then
    local libQuestieDB = ToDo.Ports.Get("questieDB")
    wow.questObjectiveProvider = function(questID)
      local plan = catalog.GetQuestTaskData(questID)
      if type(plan) ~= "table" then return {} end
      local objectiveTexts = libQuestieDB.Quest.Get(questID, "objectivesText")
      if type(objectiveTexts) ~= "table" then return {} end
      local objectives = {}
      for index, text in ipairs(objectiveTexts) do
        local goal = type(plan.goals) == "table" and plan.goals[index]
        objectives[index] = {
          text = text,
          objectiveType = type(goal) == "table" and goal.kind or nil,
          numFulfilled = 0,
          numRequired = type(goal) == "table" and tonumber(goal.count) or 1,
        }
      end
      return objectives
    end
  end
end

local function initializeMasterData()
  loadChunk(ADDON_DIR .. "\\WoW\\WoWClient.lua", "ToDoTracker", ToDo, _G)
  loadChunk(ADDON_DIR .. "\\core\\IntegrationPorts.lua", "ToDoTracker", ToDo, _G)
  ToDo.Ports.Set("wow", wow)

  local libQuestieDB = {}
  loadTocFiles(QUESTIE_DB_DIR .. "\\QuestieDB_Forever.toc", QUESTIE_DB_DIR,
    "QuestieDB", libQuestieDB, clientEnvironment(wowProxy))
  ToDo.Ports.Set("questieDB", libQuestieDB)
  -- Load Questie's static Forever policy modules without booting its UI,
  -- runtime caches, or user settings; ToDo.QuestieData reads them like live.
  local questiePolicyModules = {}
  local function noop() end
  local questiePolicyEnvironment = clientEnvironment({
    Questie = { IsForever = true, Debug = noop, Error = noop },
    LibQuestieDB = libQuestieDB,
    QuestieLoader = {
      CreateModule = function(_, name)
        local module = questiePolicyModules[name] or {}
        questiePolicyModules[name] = module
        return module
      end,
      ImportModule = function(_, name) return questiePolicyModules[name] end,
    },
  })
  local questieDir = ADDON_DIR .. "\\..\\Questie"
  loadChunk(questieDir .. "\\Modules\\Expansions.lua", "Questie", {}, questiePolicyEnvironment)
  questiePolicyModules.LibQuestieDB = libQuestieDB
  questiePolicyModules.QuestieDB = { private = {} }
  questiePolicyModules.l10n = function(text) return text end
  questiePolicyModules.TitanReforgedQuestTags = {}
  loadChunk(questieDir .. "\\Database\\Corrections\\questTagInfoCorrections.lua",
    "Questie", {}, questiePolicyEnvironment)
  questiePolicyModules.QuestieDB.private.InitializeQuestTagInfoCorrections()
  loadChunk(questieDir .. "\\Database\\Corrections\\ContentPhases\\ContentPhases.lua",
    "Questie", {}, questiePolicyEnvironment)
  loadChunk(questieDir .. "\\Database\\Corrections\\QuestieQuestBlacklist.lua",
    "Questie", {}, questiePolicyEnvironment)
  loadChunk(questieDir .. "\\Database\\SupportValidation.lua",
    "Questie", {}, questiePolicyEnvironment)
  loadChunk(questieDir .. "\\Database\\DropTables\\dropDB.lua",
    "Questie", {}, questiePolicyEnvironment)
  local dropReady, dropReport = questiePolicyModules.DropDB:Initialize()
  if not dropReady then
    error("Questie DropDB could not initialize offline: " .. tostring(dropReport), 0)
  end
  -- Like the live endpoint, flavor flags (IsForever, IsSoD) read through to Questie.
  local questieLoader = setmetatable({ API = { isReady = true } },
    { __index = questiePolicyEnvironment.Questie })
  function questieLoader:ImportModule(moduleName)
    return questiePolicyModules[moduleName]
  end
  ToDo.Ports.Set("questie", questieLoader)

  mapwise = {}
  local mapwiseEnvironment = clientEnvironment(wowProxy)
  mapwiseEnvironment.LibQuestieDB = libQuestieDB
  local selectedMapWiseFiles = {
    ["Localization.lua"] = true,
    ["Locale_enUS.lua"] = true,
    ["LocaleData_enUS.lua"] = true,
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
  mapwise.db = mapwise.Defaults({})
  mapwise.db.routeCharacters = mapwise.db.routeCharacters or {}
  mapwiseRouteKnown = {}
  mapwise.db.routeCharacters.routeCLI = { known = mapwiseRouteKnown, quotes = {} }
  mapwise.Locale:Initialize(mapwise.db)
  ToDo.Ports.Set("mapwise", mapwise)
  ToDo.Ports.Set("polestar", dofile(ADDON_DIR .. "\\offline\\polestar_questdb.lua")(ADDON_DIR))
  -- OneForAll's dungeon quest/entrance data, as used in game, when installed.
  local oneForAllToc = ONEFORALL_DIR and io.open(ONEFORALL_DIR .. "\\OneForAll.toc", "r")
  if oneForAllToc then
    oneForAllToc:close()
    local oneForAll = {}
    local oneForAllFiles = {}
    for line in io.lines(ONEFORALL_DIR .. "\\OneForAll.toc") do
      local fileName = line:match("^([^#].-%.lua)%s*$")
      if fileName and (fileName == "Data.lua" or fileName == "DungeonRegistry.lua"
        or fileName == "DungeonData.lua" or fileName:find("^Data\\Dungeons\\")) then
        oneForAllFiles[#oneForAllFiles + 1] = fileName
      end
    end
    local oneForAllEnvironment = clientEnvironment(wowProxy)
    for _, fileName in ipairs(oneForAllFiles) do
      loadChunk(ONEFORALL_DIR .. "\\" .. fileName, "OneForAll", oneForAll,
        oneForAllEnvironment)
    end
    ToDo.Ports.Set("oneForAll", oneForAll)
  end
  dofile(ADDON_DIR .. "\\offline\\mapwise_catalogue.lua").Defer(mapwise)

  local addonToc = ADDON_DIR .. "\\ToDoTracker.toc"
  local skippedAddonFiles = {
    ["WoW\\WoWClient.lua"] = true,
    ["core\\IntegrationPorts.lua"] = true,
    ["core\\ActionState.lua"] = true,
    ["core\\FakeWoWState.lua"] = true,
    ["game\\FlowUpPlanner.lua"] = true,
    ["game\\PlannerWindows.lua"] = true,
    ["game\\PlannerBindings.lua"] = true,
    ["game\\TaskExplorer.lua"] = true,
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

  loadChunk(ADDON_DIR .. "\\game\\FlowUpPlanner.lua", "ToDoTracker", ToDo,
    ToDo.Ports.Environment())
  ToDo.RouteAnalysis.travelNetworkCache = {}

  -- Chain goal-search profiling onto the production callbacks without
  -- replacing them; the production onProgress drives build yields.
  local originalSearchRoute = ToDo.GoalPlanner.SearchRoute
  local searchProfile
  -- The core copies these options for its greedy seed; do not reapply overrides there.
  local searchOverridesApplied = {}
  local originalApplyStop = ToDo.GoalActionModel.ApplyStop
  ToDo.GoalActionModel.ApplyStop = function(...)
    if not searchProfile then return originalApplyStop(...) end
    local startedAt = os.clock()
    local state, xpState, reward, errorMessage = originalApplyStop(...)
    searchProfile.applySeconds = searchProfile.applySeconds + os.clock() - startedAt
    searchProfile.applyCalls = searchProfile.applyCalls + 1
    return state, xpState, reward, errorMessage
  end
  local originalGetApplicableAction = ToDo.GoalActionProvider.GetApplicableAction
  ToDo.GoalActionProvider.GetApplicableAction = function(...)
    if not searchProfile then return originalGetApplicableAction(...) end
    local startedAt = os.clock()
    local action, errorMessage, ineligibility, detail = originalGetApplicableAction(...)
    searchProfile.eligibilitySeconds =
      searchProfile.eligibilitySeconds + os.clock() - startedAt
    searchProfile.eligibilityCalls = searchProfile.eligibilityCalls + 1
    return action, errorMessage, ineligibility, detail
  end
  local originalEstimateCost = ToDo.GoalActionCost.Estimate
  ToDo.GoalActionCost.Estimate = function(...)
    if not searchProfile then return originalEstimateCost(...) end
    local startedAt = os.clock()
    local estimate, errorMessage, taskSeconds, point = originalEstimateCost(...)
    searchProfile.costSeconds = searchProfile.costSeconds + os.clock() - startedAt
    searchProfile.costCalls = searchProfile.costCalls + 1
    return estimate, errorMessage, taskSeconds, point
  end
  local originalEvaluatePlan = ToDo.GoalModel.EvaluatePlan
  ToDo.GoalModel.EvaluatePlan = function(...)
    if not searchProfile then return originalEvaluatePlan(...) end
    local startedAt = os.clock()
    local evaluation, errorMessage = originalEvaluatePlan(...)
    searchProfile.evaluationSeconds =
      searchProfile.evaluationSeconds + os.clock() - startedAt
    searchProfile.evaluationCalls = searchProfile.evaluationCalls + 1
    return evaluation, errorMessage
  end
  ToDo.GoalPlanner.SearchRoute = function(route, plan, state, origin, travelTime, options)
    if options and options[searchOverridesApplied] then
      return originalSearchRoute(route, plan, state, origin, travelTime, options)
    end
    options = options or {}
    options[searchOverridesApplied] = true
    if type(ROUTE_SEARCH_ORDER) == "string" then
      options.searchOrder = ROUTE_SEARCH_ORDER
    end
    local readyQuestDelayPenaltyWeight =
      tonumber(ROUTE_READY_QUEST_DELAY_PENALTY_WEIGHT)
    if readyQuestDelayPenaltyWeight then
      options.readyQuestDelayPenaltyWeight = readyQuestDelayPenaltyWeight
    end
    if type(ROUTE_CANDIDATE_ORDER) == "string" then
      options.candidateOrder = ROUTE_CANDIDATE_ORDER
    end
    if options.requireAllTasks == true then
      if type(ROUTE_SEARCH_ALGORITHM) == "string" then
        options.searchAlgorithm = ROUTE_SEARCH_ALGORITHM
      end
      local maxExpansions = tonumber(ROUTE_SEARCH_MAX_EXPANSIONS)
      if maxExpansions and not options.maxExpansions then
        options.maxExpansions = maxExpansions
      end
      local maxQueuedStates = tonumber(ROUTE_SEARCH_MAX_QUEUED_STATES)
      if maxQueuedStates then options.maxQueuedStates = maxQueuedStates end
    end
    if ROUTE_CAPTURE_SEARCH_TREE == true then
      options.captureSearchTree = true
    end
    if ROUTE_FIRST_SOLUTION_ONLY == true then
      options.firstSolutionOnly = true
    end
    if type(ROUTE_SEED_WITH_GREEDY) == "boolean" then
      options.seedWithGreedy = ROUTE_SEED_WITH_GREEDY
    end
    local minimumImprovementSeconds = tonumber(ROUTE_MINIMUM_IMPROVEMENT_SECONDS)
    if minimumImprovementSeconds then
      options.minimumImprovementSeconds = minimumImprovementSeconds
    end
    searchProfile = {
      applySeconds = 0,
      applyCalls = 0,
      eligibilitySeconds = 0,
      eligibilityCalls = 0,
      costSeconds = 0,
      costCalls = 0,
      discoverySeconds = 0,
      discoveryCalls = 0,
      evaluationSeconds = 0,
      evaluationCalls = 0,
      travelSeconds = 0,
      travelCalls = 0,
      stateTravelSeconds = 0,
      stateTravelCalls = 0,
    }
    local profile = searchProfile
    local startedAt = os.clock()
    local originalTravelTime = travelTime
    travelTime = function(from, to)
      local travelStartedAt = os.clock()
      local seconds = originalTravelTime(from, to)
      profile.travelSeconds = profile.travelSeconds + os.clock() - travelStartedAt
      profile.travelCalls = profile.travelCalls + 1
      return seconds
    end
    if type(options.travelTimeForState) == "function" then
      local originalTravelTimeForState = options.travelTimeForState
      options.travelTimeForState = function(from, to, flightPathState)
        local travelStartedAt = os.clock()
        local seconds = originalTravelTimeForState(from, to, flightPathState)
        profile.stateTravelSeconds =
          profile.stateTravelSeconds + os.clock() - travelStartedAt
        profile.stateTravelCalls = profile.stateTravelCalls + 1
        return seconds
      end
    end
    if type(options.discoverStops) == "function" then
      local originalDiscoverStops = options.discoverStops
      options.discoverStops = function(...)
        local discoveryStartedAt = os.clock()
        local stops, availability, errorMessage, warning =
          originalDiscoverStops(...)
        profile.discoverySeconds =
          profile.discoverySeconds + os.clock() - discoveryStartedAt
        profile.discoveryCalls = profile.discoveryCalls + 1
        return stops, availability, errorMessage, warning
      end
    end
    local originalOnProgress = options.onProgress
    options.onProgress = function(expanded, metrics)
      if type(originalOnProgress) == "function" then
        originalOnProgress(expanded, metrics)
      end
      if expanded % 500 == 0 then
        local elapsed = os.clock() - startedAt
        local measured = profile.applySeconds + profile.discoverySeconds
          + profile.evaluationSeconds + profile.costSeconds
        io.stderr:write(string.format(
          "GOAL_SEARCH_PROFILE expanded=%d candidates=%d elapsed=%.1fs "
            .. "visited=%d active=%d peak_active=%d queued=%d peak_queued=%d "
              .. "memoized=%d memo_resets=%d "
            .. "best_seconds=%.0f lua_heap_kb=%.0f "
            .. "apply=%.1fs/%d eligibility=%.1fs/%d cost=%.1fs/%d "
            .. "discovery=%.1fs/%d eval=%.1fs/%d travel=%.1fs/%d "
            .. "other=%.1fs\n",
          expanded, #route, elapsed,
          metrics and metrics.visitedStates or 0,
          metrics and metrics.activeStates or 0,
          metrics and metrics.peakActiveStates or 0,
          metrics and metrics.queuedStates or 0,
          metrics and metrics.peakQueuedStates or 0,
          metrics and metrics.memoizedStates or 0,
          metrics and metrics.memoizationResets or 0,
          tonumber(metrics and metrics.bestEstimatedSeconds) or -1,
          collectgarbage("count"),
          profile.applySeconds, profile.applyCalls,
          profile.eligibilitySeconds, profile.eligibilityCalls,
          profile.costSeconds, profile.costCalls,
          profile.discoverySeconds, profile.discoveryCalls,
          profile.evaluationSeconds, profile.evaluationCalls,
          profile.stateTravelSeconds, profile.stateTravelCalls,
          elapsed - measured))
        io.stderr:flush()
      end
    end
    local searched, info, searchError =
      originalSearchRoute(route, plan, state, origin, travelTime, options)
    local searchElapsedSeconds = os.clock() - startedAt
    if type(info) == "table" then
      info.searchElapsedSeconds = searchElapsedSeconds
    end
    io.stderr:write(string.format(
      "GOAL_SEARCH_RESULT status=%s elapsed_seconds=%.3f "
        ..         "expanded=%d visited=%d active=%d "
          .. "peak_active=%d queued=%d peak_queued=%d algorithm=%s "
          .. "memoized=%d memo_resets=%d best_seconds=%.0f "
        .. "lua_heap_kb=%.0f error=%s\n",
      tostring(info and info.status or "unknown"),
      searchElapsedSeconds,
      tonumber(info and (info.totalExpandedStates or info.expandedStates)) or 0,
      tonumber(info and info.visitedStates) or 0,
      tonumber(info and info.activeStates) or 0,
      tonumber(info and info.peakActiveStates) or 0,
      tonumber(info and info.queuedStates) or 0,
      tonumber(info and info.peakQueuedStates) or 0,
      tostring(info and info.searchAlgorithm or "depthFirst"),
      tonumber(info and info.memoizedStates) or 0,
      tonumber(info and info.memoizationResets) or 0,
      tonumber(info and info.bestEstimatedSeconds) or -1,
      collectgarbage("count"),
      tostring(searchError or "")))
    io.stderr:flush()
    searchProfile = nil
    return searched, info, searchError
  end

  masterInitialized = true
end

-- Shared task discovery plus travel-time ranking for the offline client.

local function questTaskPlan(questID, cache)
  questID = tonumber(questID)
  if not questID then return nil, "The task has no valid quest ID." end
  local cached = cache[questID]
  if cached then return cached.plan, cached.error end
  local catalog = ToDo.MasterDataCatalog
  local plan, planError
  if type(catalog) == "table" and type(catalog.GetQuestTaskData) == "function" then
    plan, planError = catalog.GetQuestTaskData(questID)
  else
    planError = "The Questie-backed task catalog is unavailable."
  end
  cache[questID] = { plan = plan, error = planError }
  return plan, planError
end

local function taskLocationCandidates(task, planCache)
  local details = type(task.details) == "table" and task.details or {}
  local action = type(task.action) == "table" and task.action or {}
  if task.kind == "availableQuest" or task.kind == "turnin" then
    local plan, planError = questTaskPlan(task.questID or action.questID, planCache)
    local isStarter = task.kind == "availableQuest"
    local records
    if type(plan) == "table" then
      if isStarter then
        records = plan.starts or plan.startPointers
      else
        records = plan.turnIns or plan.ends or plan.endPointers
      end
    end
    if type(records) ~= "table" then
      local reason = planError
        or type(plan) == "table" and (isStarter and plan.startReason or plan.turnInReason)
      return {}, isStarter and "Quest starter locations" or "Quest turn-in locations",
        "Quest location data could not be loaded: " .. tostring(reason)
    end
    local candidates = {}
    for _, record in ipairs(records) do
      local positions = type(record) == "table"
        and (record.positions or record.points)
      if type(positions) == "table" and #positions > 0 then
        for _, point in ipairs(positions) do candidates[#candidates + 1] = point end
      elseif type(record) == "table" then
        candidates[#candidates + 1] = record
      end
    end
    if #candidates == 0 then
      local summaries = isStarter and details.starts or details.turnIns
      for _, candidate in ipairs(type(summaries) == "table" and summaries or {}) do
        candidates[#candidates + 1] = candidate
      end
    end
    local reason = isStarter and plan.startReason or plan.turnInReason
    return candidates,
      isStarter and "Quest starter locations" or "Quest turn-in locations",
      reason
  elseif task.kind == "objective" then
    local plan, planError = questTaskPlan(task.questID or action.questID, planCache)
    if type(plan) ~= "table" then
      return {}, "Quest objective coordinates",
        "Quest objective data could not be loaded: " .. tostring(planError)
    end
    local objectiveIndex = tonumber(action.questObjectiveIndex)
    if not objectiveIndex then
      return {}, "Quest objective coordinates",
        "The task has no valid objective index."
    end
    for _, goal in ipairs(type(plan.goals) == "table" and plan.goals or {}) do
      if type(goal) == "table"
        and tonumber(goal.objectiveIndex) == objectiveIndex then
        local candidates = {}
        for _, candidate in ipairs(type(goal.points) == "table" and goal.points
          or type(goal.positions) == "table" and goal.positions or {}) do
          candidates[#candidates + 1] = candidate
        end
        local extraByIndex = plan.extraObjectiveLocationsByIndex
        local extra = type(extraByIndex) == "table" and extraByIndex[objectiveIndex]
        for _, candidate in ipairs(type(extra) == "table"
          and type(extra.points) == "table" and extra.points or {}) do
          candidates[#candidates + 1] = candidate
        end
        return candidates, "Quest objective coordinates"
      end
    end
    return {}, "Quest objective coordinates",
      "The objective index was not found in the Questie task plan."
  elseif task.kind == "flightPath" then
    local candidates = details.locations
    if type(candidates) ~= "table" or #candidates == 0 then
      candidates = details.location and { { name = details.location } } or {}
    end
    return candidates, "Flight-path location catalog"
  end

  local candidates = action.points or task.points or details.points or details.locations
  if type(candidates) ~= "table" then candidates = {} end
  if task.kind == "classSkill" then
    return candidates, "Class-trainer location catalog"
  end
  return candidates, "Task location data"
end

local function summarizeLocationCandidate(candidate, point, resolutionError)
  local summary = {}
  if type(candidate) == "table" then
    for _, key in ipairs({
      "name", "n", "label", "mapID", "zone", "mapName", "x", "y", "mx", "my", "c",
    }) do
      local value = candidate[key]
      if type(value) == "string" or type(value) == "number" then
        summary[key] = value
      end
    end
  end
  if type(point) == "table" then
    summary.worldPoint = { c = point.c, x = point.x, y = point.y }
  end
  if resolutionError then summary.error = tostring(resolutionError) end
  return summary
end

local function addTaskTravelTimes(snapshot)
  local origin, originError = ToDo.WorldContext.Player()
  if not origin then
    error("Could not resolve the current player position for task ranking: "
      .. tostring(originError), 0)
  end
  local inputs, captureError = ToDo.WorldContext.CaptureTravel()
  if not inputs then
    error("Could not capture task travel inputs: " .. tostring(captureError), 0)
  end
  local travelModel, modelError = ToDo.TravelTimeModel.Build(inputs)
  if type(travelModel) ~= "table" then
    error("Could not build the transport-aware task travel model: "
      .. tostring(modelError), 0)
  end

  local planCache = {}
  local mappedCount = 0
  for _, task in ipairs(snapshot.tasks) do
    local candidates, source, sourceError =
      taskLocationCandidates(task, planCache)
    candidates = type(candidates) == "table" and candidates or {}
    local points, attempts, seenPoints = {}, {}, {}
    for _, candidate in ipairs(candidates) do
      local rawPoint = type(candidate) == "table" and candidate.point
        or candidate
      local point, resolutionError
      local questRoute = ToDo.QuestRoute
      if type(questRoute) == "table"
        and type(questRoute.CandidatePoint) == "function" then
        point, resolutionError = questRoute.CandidatePoint(rawPoint, task.title)
      else
        resolutionError = "The quest location resolver is unavailable."
      end
      local attempt = summarizeLocationCandidate(candidate, point, resolutionError)
      attempts[#attempts + 1] = attempt
      if point then
        local key = table.concat({
          tostring(point.c), tostring(point.x), tostring(point.y),
        }, ":")
        if not seenPoints[key] then
          points[#points + 1] = point
          seenPoints[key] = true
        end
      end
    end

    local bestPoint, seconds
    if #points > 0 then
      bestPoint, seconds = travelModel.closestStopPoint({ points = points }, origin)
    end
    if bestPoint and type(seconds) == "number" and seconds >= 0
      and seconds < ToDo.TravelTimeModel.UNREACHABLE_TRAVEL_TIME then
      task.locationStatus = "mapped"
      task.locationSource = source
      task.locationName = bestPoint.name or bestPoint.n or task.title
      task.travelTimeSeconds = seconds
      mappedCount = mappedCount + 1
    else
      local reason = sourceError
      if not reason and #points == 0 then
        reason = #candidates == 0
          and "The task source supplied no coordinate candidates."
          or "Candidate coordinates could not be resolved to world positions."
      elseif not reason then
        reason = "World coordinates resolved, but no walking, flight, ship, or tram route connects them to the player."
      end
      task.locationStatus = "unmapped"
      task.locationSource = source
      task.unmappedReason = reason
      task.locationDiagnostics = {
        source = source,
        reason = reason,
        candidates = attempts,
      }
    end
  end
  snapshot.routeMetrics = {
    total = #snapshot.tasks,
    mapped = mappedCount,
    unmapped = #snapshot.tasks - mappedCount,
  }
end

local function discoverySources()
  return {
    captureProjection = ToDo.AvailableQuest.CaptureProjection,
    getQuestGoals = function(provider, state, filters)
      local plan = ToDo.PlanTarget.BuildRuntimeGoalPlan(
        routeSettings and routeSettings.planTarget, routeSettings and routeSettings.constraints)
      local maximumQuestLevel, reason = ToDo.GoalModel.PlanningLevelCeiling(plan, state)
      if not maximumQuestLevel then return nil, reason end
      return ToDo.TaskGoalCatalog.GetQuestGoals(provider, state, filters, maximumQuestLevel)
    end,
    reconcileQuestGoals = ToDo.TaskGoalReconciler.ReconcileQuestGoals,
    getSkillTasks = ToDo.ClassSkillTaskCatalog.GetCurrentTasks,
  }
end

local function taskSnapshot(filters, goalIDs, rankByTravelTime)
  filters = ToDo.RouteSettings.EffectiveGoalFilters(
    routeSettings and routeSettings.planTarget,
    filters,
    routeSettings and routeSettings.includeDungeons)
  local snapshot, snapshotError =
    ToDo.TaskDiscovery.GetAvailableTasks(discoverySources(), filters, goalIDs)
  if type(snapshot) ~= "table" then
    error(snapshotError or "Could not read available FakeWoW tasks.", 0)
  end
  if rankByTravelTime ~= false then addTaskTravelTimes(snapshot) end
  return snapshot
end

local function goalSnapshot(filters)
  filters = ToDo.RouteSettings.EffectiveGoalFilters(
    routeSettings and routeSettings.planTarget,
    filters,
    routeSettings and routeSettings.includeDungeons)
  local snapshot, snapshotError =
    ToDo.TaskDiscovery.GetAvailableGoals(discoverySources(), filters)
  if type(snapshot) ~= "table" then
    error(snapshotError or "Could not read available FakeWoW goals.", 0)
  end
  return snapshot
end

local function objectiveSnapshot(goalIDs, filters)
  filters = ToDo.RouteSettings.EffectiveGoalFilters(
    routeSettings and routeSettings.planTarget,
    filters,
    routeSettings and routeSettings.includeDungeons)
  local snapshot, snapshotError =
    ToDo.TaskDiscovery.GetAvailableObjectives(discoverySources(), goalIDs, filters)
  if type(snapshot) ~= "table" then
    error(snapshotError or "Could not convert FakeWoW goals to objectives.", 0)
  end
  return snapshot
end

local function restoreState(state, hadMapPosition, actionCount, worldPosition, xpState)
  wow.actionState = state
  wow.level = state.level
  wow.faction = state.faction
  wow.inCombat = state.inCombat
  wow.quests = state.activeQuests
  wow.completedQuests = state.completedQuests
  wow.position = state.position
  wow.worldPosition = copyWorldPosition(worldPosition)
  wow.bags = state.bagItems
  wow.bank = state.bankItems
  if xpState ~= nil then capturedXPState = xpState end
  hasMapPosition = hadMapPosition
  while #routeActionTrace > actionCount do
    routeActionTrace[#routeActionTrace] = nil
  end
end

local function applyTaskAction(action)
  local index = #routeActionTrace + 1
  local previousPosition = wow.position
  local nextState, events, delta = ToDo.ActionState.Reduce(wow.actionState, action)
  wow.actionState = nextState
  wow.level = nextState.level
  wow.faction = nextState.faction
  wow.inCombat = nextState.inCombat
  wow.quests = nextState.activeQuests
  wow.completedQuests = nextState.completedQuests
  wow.position = nextState.position
  if previousPosition.mapID ~= wow.position.mapID
    or previousPosition.x ~= wow.position.x
    or previousPosition.y ~= wow.position.y
    or previousPosition.zone ~= wow.position.zone then
    wow.worldPosition = nil
  end
  wow.bags = nextState.bagItems
  wow.bank = nextState.bankItems
  if action.type == "move" then hasMapPosition = true end
  routeActionTrace[index] = {
    index = index,
    action = action,
    events = events,
    delta = delta,
    state = captureSimulationState(),
  }
  return routeActionTrace[index]
end

local runtime = {}

function runtime.WorldCatalog(minLevel, maxLevel, includeUnknown, includePvP,
    geometryOnly, state, useSharedQuestPlan)
  if not masterInitialized then
    setClient(FakeWoWClient.new())
    applyClientOverrides()
    initializeMasterData()
    applyClientOverrides()
  end
  if not runtime.worldCatalog then
    runtime.worldCatalog = dofile(ADDON_DIR .. "\\offline\\world_catalog.lua")(ToDo, mapwise)
  end
  return runtime.worldCatalog(minLevel, maxLevel, includeUnknown, includePvP,
    geometryOnly, state, useSharedQuestPlan)
end

function runtime.WorldGeometry()
  if not masterInitialized then
    setClient(FakeWoWClient.new())
    applyClientOverrides()
    initializeMasterData()
    applyClientOverrides()
  end
  if not runtime.worldCatalog then
    runtime.worldCatalog = dofile(ADDON_DIR .. "\\offline\\world_catalog.lua")(ToDo, mapwise)
  end
  return runtime.worldCatalog(nil, nil, nil, nil, true)
end

function runtime.WorldTransport()
  if not masterInitialized then
    setClient(FakeWoWClient.new())
    applyClientOverrides()
    initializeMasterData()
    applyClientOverrides()
  end
  local routePlanner = mapwise and mapwise.RoutePlanner
  local routeData
  if type(routePlanner) == "table" and type(routePlanner.Data) == "function" then
    local ok, value = pcall(routePlanner.Data, routePlanner)
    if not ok then error(value, 0) end
    routeData = value
  end
  return {
    mapWise = routeData,
    walking = ToDo.WalkNetworkData,
  }
end

local function requireSeeded()
  if wow == nil then
    error("Seed a FakeWoW state before using the runtime.", 0)
  end
end

-- Planner inputs for the current state and settings. Prefixed previews replay
-- from the same starting state, so they reuse these instead of recollecting.
local cachedPlannerInputs

function runtime.SeedState(stateExport, settings)
  local stateOptions, client = decodeSeedState(stateExport)
  setClient(client)
  cachedPlannerInputs = nil
  inputState = stateOptions
  capturedXPState = type(stateOptions.xpState) == "table" and stateOptions.xpState or {}
  hasMapPosition = stateOptions.mapPosition ~= nil
  routeSettings = settings or stateOptions.plannerSettings
  routeActionTrace = {}
  applyClientOverrides()
  if not masterInitialized then
    initializeMasterData()
    applyClientOverrides()
  else
    ToDo.Ports.Set("wow", wow)
  end

  for nodeID in pairs(mapwiseRouteKnown) do mapwiseRouteKnown[nodeID] = nil end
  for nodeID, known in pairs(stateOptions.knownFlightPaths or {}) do
    if known == true then mapwiseRouteKnown[nodeID] = true end
  end

  local initialized, settingsError =
    ToDo.RouteAnalysis.InitializeSavedVariables(routeSettings)
  if not initialized then
    error("Could not initialize planner settings: " .. tostring(settingsError), 0)
  end
  if type(stateOptions.recipeCatalog) == "table" then
    ToDo.RecipeCatalog.Set(stateOptions.recipeCatalog)
  end
  ToDo.RecipeCatalog.SetCharacter({
    knownRecipes = stateOptions.knownRecipes,
    professions = stateOptions.professions,
  })
  return createStateSnapshot()
end

function runtime.GetState()
  requireSeeded()
  return captureSimulationState()
end

function runtime.GetStateSnapshot()
  requireSeeded()
  return createStateSnapshot()
end

function runtime.GetInputState()
  requireSeeded()
  return inputState
end

function runtime.GetActionTrace()
  requireSeeded()
  return routeActionTrace
end

function runtime.ApplyAction(action)
  requireSeeded()
  return applySimulationAction(action)
end

function runtime.GetGoalSnapshot(filters)
  requireSeeded()
  local snapshot = goalSnapshot(filters)
  local result = createStateSnapshot()
  result.goals = snapshot.goals
  result.filters = snapshot.filters
  result.warnings = snapshot.warnings
  return result
end

function runtime.GetObjectiveSnapshot(goalIDs, filters)
  requireSeeded()
  local snapshot = objectiveSnapshot(goalIDs, filters)
  local result = createStateSnapshot()
  result.objectives = snapshot.objectives
  result.filters = snapshot.filters
  result.warnings = snapshot.warnings
  return result
end

function runtime.GetTaskSnapshot(filters, goalIDs)
  requireSeeded()
  local snapshot = taskSnapshot(filters, goalIDs, true)
  local result = createStateSnapshot()
  result.tasks = snapshot.tasks
  result.filters = snapshot.filters
  result.warnings = snapshot.warnings
  result.routeMetrics = snapshot.routeMetrics
  return result
end

function runtime.ApplyTask(taskID, filters, goalIDs)
  requireSeeded()
  if type(taskID) ~= "string" or taskID == "" then
    error("A task ID is required.", 0)
  end
  local snapshot = taskSnapshot(filters, goalIDs, false)
  local selected
  for _, task in ipairs(snapshot.tasks) do
    if task.id == taskID then selected = task; break end
  end
  if not selected then error("The selected task is no longer available.", 0) end
  if selected.selectable ~= true then error("The selected task is blacklisted.", 0) end

  local nextState, actions, applyError = ToDo.TaskActionSimulator.Apply(
    wow.actionState,
    selected.action,
    snapshot.objectiveCatalog,
    { strictAvailability = true })
  if not nextState then error(applyError or "Could not simulate the selected task.", 0) end

  local previousState = wow.actionState
  local previousMapPosition = hasMapPosition
  local previousActionCount = #routeActionTrace
  local previousWorldPosition = copyWorldPosition(wow.worldPosition)
  local previousXPState = copyXPState(capturedXPState) or capturedXPState
  local applied, applyFailure = pcall(function()
    for _, action in ipairs(actions) do applyTaskAction(action) end
  end)
  if not applied then
    restoreState(previousState, previousMapPosition, previousActionCount,
      previousWorldPosition, previousXPState)
    error("Could not apply the selected task: " .. tostring(applyFailure), 0)
  end
  local result = createStateSnapshot()
  result.task = { id = selected.id, title = selected.title, kind = selected.kind }
  result.actions = actions
  return result
end

local function buildSnapshot(candidatePreview, onProgress, yieldBetweenProgress,
    preparedPlannerInputs)
  local planStart
  if candidatePreview == nil then
    local copied, state = pcall(ToDo.ActionState.Create, wow.actionState)
    if not copied then
      error("Could not capture the plan starting state: " .. tostring(state), 0)
    end
    planStart = {
      state = state,
      xpState = copyXPState(capturedXPState),
      capturedXPState = capturedXPState,
      hasMapPosition = hasMapPosition,
      worldPosition = copyWorldPosition(wow.worldPosition),
    }
  end
  local snapshot, snapshotError =
    ToDo.RouteAnalysis.BuildSnapshot(routeSettings, candidatePreview, nil, onProgress,
      yieldBetweenProgress, preparedPlannerInputs)
  if not snapshot then
    error(snapshotError or "Route analysis failed.", 0)
  end
  if planStart then
    local originalState, stateCopyError =
      ToDo.ActionState.Create(wow.actionState)
    if not originalState then
      error("Could not preserve the current state while capturing route states: "
        .. tostring(stateCopyError), 0)
    end
    local originalHasMapPosition = hasMapPosition
    local originalWorldPosition = copyWorldPosition(wow.worldPosition)
    local originalXPState = capturedXPState
    local originalActionCount = #routeActionTrace
    local _, _, _, replayError, entries =
      ToDo.GoalPlanner.ReplayRoutePrefix(
        snapshot.route or {},
        planStart.state,
        planStart.xpState,
        #(snapshot.route or {}),
        true
      )
    snapshot.route.replayObjectiveCatalog = nil
    if not entries then
      error("Could not capture optimized route states: "
        .. tostring(replayError), 0)
    end

    local stateSnapshots = {}
    local deltaTracker = routeStateDeltas.NewTracker()
    local captured, captureError = pcall(function()
      for index, entry in ipairs(entries) do
        local completedSteps = index - 1
        restoreState(
          entry.state,
          completedSteps == 0 and planStart.hasMapPosition or false,
          originalActionCount,
          entry.point or planStart.worldPosition,
          entry.xpState or planStart.capturedXPState
        )
        stateSnapshots[index] =
          deltaTracker.Next(createStateSnapshot(true, index > 1))
        entries[index] = false
        if index % 128 == 0 then collectgarbage("collect") end
      end
    end)
    restoreState(
      originalState,
      originalHasMapPosition,
      originalActionCount,
      originalWorldPosition,
      originalXPState
    )
    capturedXPState = originalXPState
    if not captured then
      error("Could not encode optimized route states: "
        .. tostring(captureError), 0)
    end
    snapshot.stateSnapshots = stateSnapshots
    local lib = ToDo.Ports.Get("questieDB")
    for _, stop in ipairs(snapshot.route or {}) do
      addRouteQuestLevels(stop, lib)
    end
  end
  return snapshot
end

function runtime.BuildSnapshot(options)
  requireSeeded()
  local candidatePreview
  if type(options) == "table" and type(options.prefix) == "table" then
    candidatePreview = { prefix = options.prefix }
  end
  return buildSnapshot(candidatePreview)
end

local cachedCandidatePreview
local function candidatePreviewSnapshot(prefix)
  local cacheable = prefix == nil or #prefix == 0
  local stateExport = createStateSnapshot().stateExport
  if cacheable and cachedCandidatePreview
    and cachedCandidatePreview.stateExport == stateExport then
    return cachedCandidatePreview.preview
  end
  local prepared = cachedPlannerInputs
    and cachedPlannerInputs.stateExport == stateExport
    and cachedPlannerInputs.settings == routeSettings
    and cachedPlannerInputs.inputs or nil
  if not prepared then
    local captured, captureError =
      ToDo.RouteAnalysis.BuildSnapshot(routeSettings, nil, true)
    if not captured then error(captureError or "Route analysis failed.", 0) end
    if type(captured.plannerInputs) == "table"
      and type(captured.plannerInputs.planningContext) == "table" then
      prepared = captured.plannerInputs
      cachedPlannerInputs = {
        stateExport = stateExport,
        settings = routeSettings,
        inputs = prepared,
      }
    end
  end
  local snapshot = buildSnapshot({ prefix = prefix or {} }, nil, nil, prepared)
  local preview = snapshot.candidatePreview
  if type(preview) ~= "table" then
    error(snapshot.message or "The planner did not return candidate-preview data.", 0)
  end
  preview.unmapped = snapshot.unmapped
  preview.summary = snapshot.summary
  if cacheable then
    cachedCandidatePreview = { stateExport = stateExport, preview = preview }
  end
  return preview
end

function runtime.Addon()
  requireSeeded()
  return ToDo
end

function runtime.GetQuestTasks(questIDs, maximumQuestLevel)
  requireSeeded()
  local result, collectError =
    ToDo.AvailableQuest.CollectQuestTasks(questIDs, maximumQuestLevel)
  if not result then
    error(collectError or "Quest tasks are unavailable.", 0)
  end
  return result
end

function runtime.GetCandidatePreview(prefix)
  requireSeeded()
  local preview = ToDo.RouteSourceCache.Clone(candidatePreviewSnapshot(prefix))
  if type(preview.state) == "table" then
    local originalState = ToDo.ActionState.Create(wow.actionState)
    local originalHasMapPosition = hasMapPosition
    local originalWorldPosition = copyWorldPosition(wow.worldPosition)
    local originalXPState = capturedXPState
    local originalActionCount = #routeActionTrace
    local captured, stateSnapshot = pcall(function()
      restoreState(
        preview.state,
        originalHasMapPosition,
        originalActionCount,
        preview.point or originalWorldPosition,
        preview.xpState or originalXPState
      )
      return createStateSnapshot()
    end)
    restoreState(
      originalState,
      originalHasMapPosition,
      originalActionCount,
      originalWorldPosition,
      originalXPState
    )
    if not captured then
      error("Could not encode the candidate state: " .. tostring(stateSnapshot), 0)
    end
    preview.stateSnapshot = stateSnapshot
  else
    preview.stateSnapshot = createStateSnapshot()
  end
  preview.state = nil
  preview.xpState = nil
  preview.point = nil
  local lib = ToDo.Ports.Get("questieDB")
  for _, candidate in ipairs(preview.candidates or {}) do
    candidate.state = nil
    candidate.xpState = nil
    addRouteQuestLevels(candidate.stop, lib)
  end
  return preview
end

function runtime.ApplyCandidate(routeKey, hearthstone, prefix)
  requireSeeded()
  if type(routeKey) ~= "string" or routeKey == ""
    or type(hearthstone) ~= "boolean" then
    error("A candidate route key and travel choice are required.", 0)
  end
  prefix = type(prefix) == "table" and prefix or {}
  local preview = candidatePreviewSnapshot(prefix)
  if #prefix > 0 and type(preview.state) ~= "table" then
    error("Could not restore the candidate-prefix state.", 0)
  end
  local selected
  for _, candidate in ipairs(preview.candidates or {}) do
    if candidate.routeKey == routeKey
      and (candidate.hearthstone == true) == hearthstone then
      selected = candidate
      break
    end
  end
  if type(selected) ~= "table" then
    error("The selected planner candidate is no longer available.", 0)
  end
  selected = ToDo.RouteSourceCache.Clone(selected)

  local previousState = ToDo.ActionState.Create(wow.actionState)
  local previousMapPosition = hasMapPosition
  local previousActionCount = #routeActionTrace
  local previousWorldPosition = copyWorldPosition(wow.worldPosition)
  local previousXPState = copyXPState(capturedXPState) or capturedXPState
  local applied, applyFailure = pcall(function()
    local positionBeforeCandidate = previousWorldPosition
    if #prefix > 0 then
      positionBeforeCandidate = copyWorldPosition(preview.point)
        or previousWorldPosition
      restoreState(
        preview.state,
        previousMapPosition,
        previousActionCount,
        positionBeforeCandidate,
        preview.xpState or previousXPState
      )
    end
    local destination = copyWorldPosition(selected.point)
    if destination and (not positionBeforeCandidate
      or destination.c ~= positionBeforeCandidate.c
      or destination.x ~= positionBeforeCandidate.x
      or destination.y ~= positionBeforeCandidate.y) then
      wow.worldPosition = destination
      local index = #routeActionTrace + 1
      routeActionTrace[index] = {
        index = index,
        action = {
          type = "travel",
          routeKey = routeKey,
          hearthstone = hearthstone,
          point = destination,
        },
        events = {},
        delta = {
          actionType = "travel",
          fields = {
            worldPosition = {
              previous = positionBeforeCandidate,
              current = destination,
            },
          },
        },
        state = captureSimulationState(),
      }
    end
    for _, action in ipairs(selected.actions or {}) do
      applySimulationAction(action)
    end
    restoreState(
      selected.state,
      previousMapPosition,
      #routeActionTrace,
      destination or positionBeforeCandidate,
      selected.xpState or capturedXPState
    )
    if #routeActionTrace > previousActionCount then
      routeActionTrace[#routeActionTrace].state = captureSimulationState()
    end
  end)
  if not applied then
    restoreState(previousState, previousMapPosition, previousActionCount,
      previousWorldPosition, previousXPState)
    error("Could not apply the selected planner candidate: "
      .. tostring(applyFailure), 0)
  end

  local stop = type(selected.stop) == "table" and selected.stop or {}
  local title = stop.objectiveText or stop.questTitle or stop.name or routeKey
  local result = createStateSnapshot()
  result.task = { id = routeKey, title = title, kind = stop.kind }
  result.actions = selected.actions
  result.candidate = {
    routeKey = routeKey,
    hearthstone = hearthstone,
    estimatedTaskSeconds = selected.estimatedTaskSeconds,
    estimatedTravelSeconds = selected.estimatedTravelSeconds,
  }
  return result
end

-- A stepped full-plan build for async jobs. Each Step resumes the build
-- coroutine until the next production yield point; Cancel aborts at the next
-- yield and the build restores the pre-build runtime state.
function runtime.BeginBuild()
  requireSeeded()
  local finished = false
  local started = false
  local cancelRequested = false
  local co = coroutine.create(function()
    return buildSnapshot(nil, function(progress)
      return cancelRequested
    end, true)
  end)
  local stepper = {}
  function stepper.Cancel()
    cancelRequested = true
  end
  function stepper.Step()
    if finished then
      return { done = true, error = "The plan build already finished." }
    end
    if cancelRequested and not started then
      finished = true
      return { done = true, cancelled = true }
    end
    started = true
    local resumeCancelled = cancelRequested
    cancelRequested = false
    local ok, result = coroutine.resume(co, resumeCancelled)
    if not ok then
      finished = true
      return {
        done = true,
        error = tostring(result),
        cancelled = resumeCancelled,
      }
    end
    if coroutine.status(co) == "dead" then
      finished = true
      return { done = true, snapshot = result }
    end
    return {
      done = false,
      progress = result,
    }
  end
  return stepper
end

function runtime.SetSearchEventCallback(callback)
  local setter = ToDo.RouteAnalysis
    and ToDo.RouteAnalysis.SetSearchEventCallback
  if type(setter) ~= "function" then
    return false, "Route search event callback support is unavailable."
  end
  return setter(callback)
end

function runtime.SetSearchFinishCallback(callback)
  local setter = ToDo.RouteAnalysis
    and ToDo.RouteAnalysis.SetSearchFinishCallback
  if type(setter) ~= "function" then
    return false, "Route search finish callback support is unavailable."
  end
  return setter(callback)
end

ROUTE_RUNTIME = runtime
