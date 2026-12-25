return function(Harness)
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

local oneForAllDirectory = ADDON_DIR .. "\\..\\OneForAll"
local oneForAll = {}
local oneForAllEnvironment = clientEnvironment({})
for _, fileName in ipairs({
  "Data.lua",
  "DungeonRegistry.lua",
  "Data\\Dungeons\\DrownedCity.lua",
  "DungeonData.lua",
}) do
  loadChunk(oneForAllDirectory .. "\\" .. fileName, "OneForAll", oneForAll,
    oneForAllEnvironment)
end

loadChunk(ADDON_DIR .. "\\core\\ActionState.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\core\\TaskActionSimulator.lua", "ToDoTracker", ToDo, _G)
FakeWoWClient.SetActionState(ToDo.ActionState)
loadChunk(ADDON_DIR .. "\\WoW\\WoWClient.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\core\\IntegrationPorts.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\core\\WorldGeometry.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\WoW\\WorldContext.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\QuestieData.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\QuestAvailability.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\MasterDataCatalog.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\TaskGoalCatalog.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\TaskGoalReconciler.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\RecipeCatalog.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\QuestieSources.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\PolestarSources.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
local polestarQuestDB = dofile(ADDON_DIR .. "\\offline\\polestar_questdb.lua")(ADDON_DIR)

local questIDs = { 1382, 95534, 2398, 1022, 338, 577, 95789 }
local objectiveQuestIDs = { 1382, 95534, 1022, 338, 577, 95789 }
local questTitles = {
  [1382] = "Strange Alliance",
  [95534] = "Strahnbrad Mystery",
  [2398] = "The Lost Dwarves",
}
local completeQuests = { [2398] = true }
local objectivesByQuest = {}
local wow = FakeWoWClient.new({
  level = 35,
  quests = {
    [1382] = { active = true },
    [95534] = { active = true },
    [2398] = { active = true },
    [338] = { active = true },
    [577] = { active = true },
    [95789] = { active = true },
  },
  position = { mapID = 101, x = 0.5, y = 0.5, zone = "Desolace" },
})
wow.GetLocale = function() return "enUS" end
wow.UnitClassBase = function() return "Warrior" end
wow.CreateFrame = function()
  return {
    RegisterEvent = function() end,
    SetScript = function() end,
  }
end
wow.C_AddOns = {
  GetAddOnMetadata = function(addonName, key)
    return questie_db_get_metadata(addonName, key)
  end,
}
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
wow.C_QuestLog = {
  GetTitleForQuestID = function(questID)
    return questTitles[questID]
  end,
  GetLogIndexForQuestID = function(questID)
    for index, activeQuestID in ipairs(questIDs) do
      if activeQuestID == questID then return index end
    end
  end,
  GetNumQuestLogEntries = function() return #questIDs end,
  GetInfo = function(index)
    local questID = questIDs[index]
    if questID then
      return {
        questID = questID,
        title = questTitles[questID],
        isHeader = false,
        isComplete = completeQuests[questID] == true,
      }
    end
  end,
  IsOnQuest = function(questID)
    for _, activeQuestID in ipairs(questIDs) do
      if activeQuestID == questID then return true end
    end
    return false
  end,
  IsComplete = function(questID) return completeQuests[questID] == true end,
  GetQuestObjectives = function(questID)
    return objectivesByQuest[questID] or {}
  end,
  GetQuestsOnMap = function(mapID)
    if mapID == 101 then
      return {
        {
          questID = 95534,
          x = 0.25,
          y = 0.75,
          isQuestStart = false,
          inProgress = true,
        },
      }
    end
    return {}
  end,
}
ToDo.Ports.Set("wow", wow)
ToDo.Ports.Set("oneForAll", oneForAll)

local libQuestieDB = {}
local dbEnvironment = clientEnvironment(wow)
local dbToc = assert(io.open(QUESTIE_DB_DIR .. "\\QuestieDB_Forever.toc", "r"))
for line in dbToc:lines() do
  local fileName = line:match("^([^#].-%.lua)%s*$")
  if fileName then
    loadChunk(QUESTIE_DB_DIR .. "\\" .. fileName, "QuestieDB", libQuestieDB, dbEnvironment)
  end
end
dbToc:close()
ToDo.Ports.Set("questieDB", libQuestieDB)
ToDo.Ports.Set("polestar", polestarQuestDB)
questTitles[1022] = libQuestieDB.Quest.Get(1022, "name")
assert(type(questTitles[1022]) == "string" and questTitles[1022] ~= "",
  "QuestieDB quest 1022 has a title")
questTitles[338] = libQuestieDB.Quest.Get(338, "name")
assert(type(questTitles[338]) == "string" and questTitles[338] ~= "",
  "QuestieDB quest 338 has a title")
questTitles[577] = libQuestieDB.Quest.Get(577, "name")
assert(type(questTitles[577]) == "string" and questTitles[577] ~= "",
  "QuestieDB quest 577 has a title")
questTitles[95789] = libQuestieDB.Quest.Get(95789, "name")
assert(type(questTitles[95789]) == "string" and questTitles[95789] ~= "",
  "QuestieDB quest 95789 has a title")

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
  ["RoutePlanner.lua"] = true,
  ["RouteData.lua"] = true,
  ["QuestData.lua"] = true,
  ["QuestTargets.lua"] = true,
}
local mapwiseToc = assert(io.open(MAPWISE_DIR .. "\\MapWise.toc", "r"))
for line in mapwiseToc:lines() do
  local fileName = line:match("^([^#].-%.lua)%s*$")
  if fileName and selectedMapWiseFiles[fileName:match("[^\\]+$")] then
    loadChunk(MAPWISE_DIR .. "\\" .. fileName, "MapWise", mapwise, mapwiseEnvironment)
  end
end
mapwiseToc:close()
ToDo.Ports.Set("mapwise", mapwise)
dofile(ADDON_DIR .. "\\offline\\mapwise_catalogue.lua").Defer(mapwise)
-- MapWise plans need its catalogue, so build the objective fixtures when the
-- first real-data test runs rather than while the suite registers.
local objectiveFixturesPrepared = false
local function prepareObjectiveFixtures()
if objectiveFixturesPrepared then return end
objectiveFixturesPrepared = true
local questPlan = mapwise.QuestTargets:Plan(1382)
assert(type(questPlan) == "table" and type(questPlan.goals) == "table"
  and type(questPlan.goals[1]) == "table" and type(questPlan.goals[1].label) == "string",
  "MapWise could not resolve quest 1382's objective label")
for _, questID in ipairs(objectiveQuestIDs) do
  local plan = questID == 1382 and questPlan or mapwise.QuestTargets:Plan(questID)
  assert(type(plan) == "table" and type(plan.goals) == "table",
    "MapWise could not create quest " .. questID .. "'s plan")
  if questID == 577 then
    local rawObjectives = libQuestieDB.Quest.Get(questID, "objectives") or {}
    local requiredByItem = {}
    for _, row in ipairs(rawObjectives[3] or {}) do
      local itemID, count = tonumber(row[1]), tonumber(row[3])
      if itemID and count and count > 0 then requiredByItem[itemID] = count end
    end
    local objectiveText = table.concat(
      libQuestieDB.Quest.Get(questID, "objectivesText") or {}, " ")
    local describedRequired = tonumber(objectiveText:match("%d+"))
    assert(describedRequired and describedRequired > 0,
      "QuestieDB objective text has no count for quest 577")
    -- QuestieDB's structured item row has a zero count here; its objective text supplies 5.
    objectivesByQuest[questID] = {}
    for _, goal in ipairs(plan.goals) do
      objectivesByQuest[questID][#objectivesByQuest[questID] + 1] = {
        text = goal.label,
        type = goal.kind,
        numFulfilled = 0,
        numRequired = requiredByItem[goal.id] or goal.count or describedRequired,
        finished = false,
      }
    end
    assert(#objectivesByQuest[questID] > 0,
      "MapWise has no objectives for quest 577")
  elseif questID == 338 or questID == 95789 then
    objectivesByQuest[questID] = {}
    for _, goal in ipairs(plan.goals) do
      objectivesByQuest[questID][#objectivesByQuest[questID] + 1] = {
        text = goal.label,
        type = goal.kind,
        numFulfilled = 0,
        numRequired = goal.count or 1,
        finished = false,
      }
    end
  elseif plan.goals[1] then
    local goal = plan.goals[1]
    objectivesByQuest[questID] = {
      {
        text = goal.label,
        type = goal.kind,
        numFulfilled = 0,
        numRequired = goal.count or 1,
        finished = false,
      },
    }
  else
    local rawObjectives = libQuestieDB.Quest.Get(questID, "objectives") or {}
    local groups = {
      { index = 1, kind = "monster", textIndex = 2 },
      { index = 2, kind = "object", textIndex = 2 },
      { index = 3, kind = "item", textIndex = 2 },
      { index = 5, kind = "killcredit", textIndex = 3 },
      { index = 6, kind = "spell", textIndex = 2 },
    }
    local objectives = {}
    for _, group in ipairs(groups) do
      for _, row in ipairs(rawObjectives[group.index] or {}) do
        objectives[#objectives + 1] = {
          text = row[group.textIndex] or questTitles[questID],
          type = group.kind,
          numFulfilled = 0,
          numRequired = 1,
          finished = false,
        }
      end
    end
    if rawObjectives[4] then
      objectives[#objectives + 1] = {
        text = questTitles[questID],
        type = "reputation",
        numFulfilled = 0,
        numRequired = 1,
        finished = false,
      }
    end
    if #objectives == 0 then
      for _, text in ipairs(libQuestieDB.Quest.Get(questID, "objectivesText") or {}) do
        objectives[#objectives + 1] = {
          text = text,
          type = "event",
          numFulfilled = 0,
          numRequired = 1,
          finished = false,
        }
      end
    end
    assert(#objectives > 0, "QuestieDB has no objective rows for quest " .. questID)
    objectivesByQuest[questID] = objectives
  end
end
end

for _, fileName in ipairs({
  "core\\QuestSelection.lua",
  "game\\RouteEventPolicy.lua",
  "game\\RouteEventDiagnostics.lua",
  "game\\RouteActionConfirmation.lua",
  "game\\RouteBuildLifecycle.lua",
  "game\\RouteRefreshCoordinator.lua",
  "core\\FakeWoWState.lua",
  "core\\WalkNetworkData.lua",
  "core\\WalkNetwork.lua",
  "core\\DungeonTravel.lua",
  "core\\TravelTimeModel.lua",
  "core\\RouteOptimizer.lua",
  "core\\RouteConstraints.lua",
  "core\\GoalModel.lua",
  "core\\PlanTarget.lua",
  "core\\QuestXPProjection.lua",
  "core\\GoalActionModel.lua",
  "core\\GoalActionProvider.lua",
  "core\\GoalActionCost.lua",
  "core\\GoalSearchOrder.lua",
  "core\\HearthstoneAvailability.lua",
  "core\\GoalPlanner.lua",
  "core\\PlayerStateProvider.lua",
}) do
  loadChunk(ADDON_DIR .. "\\" .. fileName, "ToDoTracker", ToDo, ToDo.Ports.Environment())
end
loadChunk(ADDON_DIR .. "\\core\\QuestObjectiveRules.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\QuestStopCollector.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\RouteInputs.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\GoalQuestDiscovery.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\WoW\\CharacterSnapshot.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\core\\RouteSettings.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\PlannerTaskListControls.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\PlannerWindows.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\Taxi\\FlightPathKnowledge.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\QuestItemKeep.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\TaskListEstimates.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\TaskListOrdering.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\RouteTaskPresentation.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\RouteBuildRunner.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\FlowUpPlanner.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\PlannerBindings.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\TaskExplorerRecipes.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\ZoneQuestLevelData.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\TaskExplorerPlannerRows.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\TaskExplorerFlight.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\game\\TaskExplorer.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
local testStates = dofile(TESTS_DIR .. "\\test_state_fixtures.lua")(ToDo, fixtures)
ToDo.RealQuestFixture = {
  questIDs = questIDs,
  questTitles = questTitles,
  objectivesByQuest = objectivesByQuest,
  wow = wow,
}

local buildSpecs = dofile(TESTS_DIR .. "\\real_quest_1382_spec.lua")
local registerTest = Harness.test
Harness = setmetatable({
  test = function(name, callback)
    registerTest(name, function(...)
      prepareObjectiveFixtures()
      return callback(...)
    end)
  end,
}, { __index = Harness })
Harness.test(
  "Real quest data: lvl50 excludes quest 420 blocked by a completed exclusive prerequisite",
  function()
    local player = testStates.load_state("lvl50")
    local state = player.plannerState
    local provider = ToDo.QuestAvailability.FromPorts()
    local quest = provider:GetQuest(420)
    local prerequisite = provider:GetQuest(282)
    local hasCompletedExclusivePrerequisite = false

    Harness.assertTrue(state.completedQuests[287], "lvl50 must include completed quest 287")
    Harness.assertEqual(282, tonumber(quest.preQuestSingle[1]))
    for _, exclusiveQuestID in ipairs(prerequisite.exclusiveTo or {}) do
      if tonumber(exclusiveQuestID) == 287 then
        hasCompletedExclusivePrerequisite = true
        break
      end
    end
    Harness.assertTrue(hasCompletedExclusivePrerequisite,
      "quest 282 must be exclusive with completed quest 287")

    local potential = provider:EvaluatePotential(state)
    Harness.assertFalse(potential.potential[420],
      "quest 420 cannot be future when its only prerequisite is locked out")
  end
)
Harness.test(
  "Real quest data: lvl50 excludes breadcrumb quest 469 after its target is completed",
  function()
    local state = testStates.load_state("lvl50").plannerState
    local identityOK, identityError =
      ToDo.GoalQuestDiscovery.IdentityMasks(state, nil, libQuestieDB)
    Harness.assertTrue(identityOK, identityError)
    local targetID = tonumber(libQuestieDB.Quest.Get(469, "breadcrumbForQuestId"))
    local provider = ToDo.QuestAvailability.FromPorts()

    Harness.assertEqual(484, targetID)
    Harness.assertTrue(state.completedQuests[targetID],
      "lvl50 must include completed breadcrumb target 484")

    local quest = provider:GetQuest(469)
    Harness.assertEqual(targetID, tonumber(quest.breadcrumbForQuestId))
    local availability = provider:Evaluate(state)
    Harness.assertFalse(availability.available[469],
      "a completed breadcrumb target makes quest 469 unavailable")
    Harness.assertEqual("breadcrumb_target", availability.excluded[469])
    local potential = provider:EvaluatePotential(state)
    Harness.assertFalse(potential.potential[469],
      "an unavailable breadcrumb must not remain a future candidate")
    Harness.assertEqual("breadcrumb_target", potential.excluded[469])
    local stateInputs = {}
    for _, questID in ipairs(provider:StateInputIDs(469)) do stateInputs[questID] = true end
    Harness.assertTrue(stateInputs[targetID],
      "completing the breadcrumb target must invalidate quest 469 eligibility")

    local goals, goalError = ToDo.TaskGoalCatalog.GetQuestGoals(provider, state)
    Harness.assertTrue(type(goals) == "table", goalError)
    for _, goal in ipairs(goals) do
      Harness.assertFalse(tonumber(goal.questID) == 469,
        "unavailable breadcrumb quest 469 must not enter the Task Explorer catalog")
    end
  end
)
local profileStateName = rawget(_G, "TASK_LIST_PROFILE_STATE")
if type(profileStateName) == "string" and profileStateName ~= "" then
  dofile(TESTS_DIR .. "\\task_list_ordering_profile_spec.lua")(
    Harness, ToDo, testStates, profileStateName)
end
for _, spec in ipairs(buildSpecs(
  Harness,
  ToDo,
  libQuestieDB,
  mapwise,
  completeQuests,
  testStates
)) do
  Harness.test("Real quest data: " .. spec.name, spec.callback)
end
local buildGoalSpecs = dofile(TESTS_DIR .. "\\real_quest_goal_spec.lua")
for _, spec in ipairs(buildGoalSpecs(Harness, ToDo, libQuestieDB, mapwise, testStates)) do
  Harness.test("Real quest data: " .. spec.name, spec.callback)
end
Harness.test("Real flight data: taxi capture unlocks a newly available flight route", function()
  local routeData = mapwise.RoutePlanner:Data()
  Harness.assertTrue(type(routeData) == "table" and type(routeData.nodes) == "table")
  Harness.assertTrue(type(routeData.flights) == "table")

  local ports = ToDo.Ports
  local previousWow = ports.Get("wow")
  local previousTaskExplorer = ToDo.TaskExplorer
  local player = testStates.load_default_human_paladin_state()
  local profile = { nodes = {}, continents = {}, mapExploration = {} }
  local currentContinent, currentMapID, currentNodeID = 0, 1415, 2
  local function rowsForTaxiMap(mapID)
    if mapID ~= currentMapID then return {} end
    local reachable = routeData.flights[currentNodeID] or {}
    local rows = {}
    for nodeID, node in pairs(routeData.nodes) do
      if tonumber(node.c) == currentContinent
        and (node.f == nil or node.f == "A" or node.f == "N") then
        local state = tonumber(nodeID) == currentNodeID and 0
          or reachable[nodeID] and 1 or 2
        rows[#rows + 1] = {
          nodeID = nodeID,
          name = node.n,
          faction = node.f,
          state = state,
          slotIndex = #rows + 1,
          position = { x = 0.5, y = 0.5 },
        }
      end
    end
    return rows
  end

  player.client.GetTaxiMapID = function() return currentMapID end
  player.client.Enum = {
    FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
  }
  player.client.C_TaxiMap = { GetAllTaxiNodes = rowsForTaxiMap }
  ports.Set("wow", player.client)
  ToDo.TaskExplorer = nil

  local ok, testError = pcall(function()
    local _, _, _, _, currentNodeIDs, addedNodeIDs =
      ToDo.FlightPathKnowledge.CaptureForProfile(profile, "TAXIMAP_OPENED")
    Harness.assertEqual(1, #currentNodeIDs)
    Harness.assertEqual("2", currentNodeIDs[1])
    local expectedNodeCount = 0
    local currentNeighbors = routeData.flights[2] or {}
    for nodeID, node in pairs(routeData.nodes) do
      if tonumber(node.c) == currentContinent
        and (node.f == nil or node.f == "A" or node.f == "N") then
        expectedNodeCount = expectedNodeCount + 1
        local expectedStatus = "notDiscovered"
        if tonumber(nodeID) == currentNodeID or currentNeighbors[nodeID] then
          expectedStatus = "discovered"
        end
        local capturedNode = profile.nodes[tostring(nodeID)]
        Harness.assertNotNil(capturedNode,
          "captured record for MapWise flight node " .. tostring(nodeID))
        Harness.assertEqual(expectedStatus, capturedNode.status,
          "captured status for MapWise flight node " .. tostring(nodeID))
      end
    end
    Harness.assertEqual(expectedNodeCount, #addedNodeIDs,
      "the first taxi-map capture adds every node record on the continent")
    Harness.assertEqual("discovered", profile.nodes["2"].status,
      "the current flight master is captured as discovered")
    local initialNeighbor
    for nodeID in pairs(routeData.flights[2] or {}) do
      if profile.nodes[tostring(nodeID)]
        and profile.nodes[tostring(nodeID)].status == "discovered" then
        initialNeighbor = tonumber(nodeID)
        break
      end
    end
    Harness.assertNotNil(initialNeighbor,
      "a reachable MapWise flight destination is captured as discovered")

    local model, modelError = ToDo.TravelTimeModel.Build({
      mapWiseData = routeData,
      geometry = ToDo.WorldGeometry,
      movement = ToDo.WorldContext.Movement(),
      playerFaction = "Alliance",
      flightPathProfile = profile,
      nowMilliseconds = function() return 0 end,
      eventNowMilliseconds = function() return 0 end,
    })
    Harness.assertNotNil(model, modelError)

    local plannerPlayer = testStates.load_default_human_paladin_state()
    local initialState = ToDo.ActionState.Create(plannerPlayer.plannerState)
    initialState.flightPathStatuses = profile.nodes
    initialState.knownFlightPaths = {}
    for nodeID, knowledge in pairs(profile.nodes) do
      if knowledge.status == "discovered" then
        initialState.knownFlightPaths[tonumber(nodeID) or nodeID] = true
      end
    end

    local sourceID, destinationID, sourcePoint, destinationPoint, startPoint
    for candidateID, candidateNode in pairs(routeData.nodes) do
      local candidateKey = tostring(candidateID)
      if tonumber(candidateNode.c) == currentContinent
        and profile.nodes[candidateKey]
        and profile.nodes[candidateKey].status == "notDiscovered"
        and candidateNode.x and candidateNode.y then
        local destinations = routeData.flights[candidateID] or {}
        for knownID in pairs(initialState.knownFlightPaths) do
          local knownNode = routeData.nodes[tonumber(knownID) or knownID]
          if destinations[tonumber(knownID) or knownID]
            and knownNode and tonumber(knownNode.c) == currentContinent then
            local candidatePoint = {
              c = candidateNode.c,
              x = candidateNode.x,
              y = candidateNode.y,
            }
            local knownPoint = {
              c = knownNode.c,
              x = knownNode.x,
              y = knownNode.y,
            }
            local beforeSeconds = model.travelTimeForState(
              candidatePoint, knownPoint, initialState)
            local learnedState = ToDo.ActionState.Reduce(initialState, {
              type = "learnFlightPath",
              flightPathID = tonumber(candidateID) or candidateID,
            })
            local afterSeconds = model.travelTimeForState(
              candidatePoint, knownPoint, learnedState)
            if afterSeconds < beforeSeconds then
              sourceID, destinationID = tonumber(candidateID) or candidateID,
                tonumber(knownID) or knownID
              sourcePoint, destinationPoint = candidatePoint, knownPoint
              startPoint = {
                c = candidateNode.c,
                x = candidateNode.x + 5,
                y = candidateNode.y + 5,
              }
              break
            end
          end
        end
      end
      if sourceID then break end
    end
    Harness.assertNotNil(sourceID,
      "real MapWise edges include a nearby undiscovered node connected to a known path")

    plannerPlayer.move_to_world_position(startPoint)
    ports.Set("wow", plannerPlayer.client)
    local origin, originError = ToDo.WorldContext.Player()
    Harness.assertNotNil(origin, originError)
    Harness.assertEqual(startPoint.x, origin.x,
      "the test fixture can place the player at arbitrary route-world coordinates")
    local route = {
      {
        kind = "flightPath",
        flightPathID = sourceID,
        flightPathStatus = "undiscovered",
        point = sourcePoint,
        routeKey = "discover-source",
      },
      {
        kind = "classSkill",
        spellID = 990001,
        point = destinationPoint,
        routeKey = "known-destination",
        requiredStopKeys = { "discover-source" },
      },
    }
    local planned, _, planningError = ToDo.GoalPlanner.SearchRoute(
      route, { goals = {} }, initialState, origin, model.travelTime, {
        requireAllTasks = true,
        travelTimeForState = model.travelTimeForState,
      })
    Harness.assertNotNil(planned, planningError)
    Harness.assertEqual(sourceID, planned[1].flightPathID)
    Harness.assertEqual("classSkill", planned[2].kind)
    Harness.assertTrue(planned[1].estimatedTravelSeconds > 0
      and planned[1].estimatedTravelSeconds < 30,
      "the plan walks from the arbitrary nearby start to the new flight master")
    local beforeFlightSeconds =
      model.travelTimeForState(sourcePoint, destinationPoint, initialState)
    Harness.assertTrue(planned[2].estimatedTravelSeconds < beforeFlightSeconds,
      "after learning the new path, the planner uses the faster flight connection")

    ports.Set("wow", player.client)
    currentNodeID = sourceID
    local statusChanged, _, _, _, _, discoveredNodeIDs =
      ToDo.FlightPathKnowledge.CaptureForProfile(profile, "TAXI_NODE_STATUS_CHANGED")
    Harness.assertTrue(statusChanged,
      "opening the newly discovered master changes node status")
    Harness.assertEqual(0, #discoveredNodeIDs,
      "status-only discovery does not add taxi-node data or request a catalog rebuild")

    currentContinent, currentMapID, currentNodeID = 1, 1414, 26
    local _, _, _, _, _, secondContinentNodeIDs =
      ToDo.FlightPathKnowledge.CaptureForProfile(profile, "TAXIMAP_OPENED")
    Harness.assertTrue(#secondContinentNodeIDs > 0,
      "opening a master on the other continent adds that continent's node records")
    local _, _, _, _, _, repeatedNodeIDs =
      ToDo.FlightPathKnowledge.CaptureForProfile(profile, "TAXI_NODE_STATUS_CHANGED")
    Harness.assertEqual(0, #repeatedNodeIDs,
      "reopening the captured continent adds no further node data")
  end)

  ports.Set("wow", previousWow)
  ToDo.TaskExplorer = previousTaskExplorer
  Harness.assertTrue(ok, tostring(testError))
end)
Harness.test("Real quest data: walking estimates follow the terrain network", function()
  local WalkNetwork, Geometry = ToDo.WalkNetwork, ToDo.WorldGeometry
  -- Harold Riggs (Wetlands) to Bink (Ironforge): 875 yd apart, but the walk
  -- detours through Dun Algaz and Dun Morogh (MapWise measures ~8,500 yd).
  local riggs = { c = 0, x = -3762.8, y = -723.7 }
  local bink = { c = 0, x = -4613.0, y = -929.0 }
  local straight = Geometry.Distance(riggs, bink)
  local yards, source = WalkNetwork.Yards(riggs, bink)
  Harness.assertEqual("network", source)
  Harness.assertTrue(yards > straight * 6 and yards < straight * 16,
    "the walking network prices the mountain detour: " .. tostring(yards))
  Harness.assertEqual(yards, Geometry.WalkingDistance(riggs, bink))

  local nearby = { c = 0, x = -3700, y = -700 }
  local nearYards = WalkNetwork.Yards(riggs, nearby)
  Harness.assertTrue(nearYards >= Geometry.Distance(riggs, nearby),
    "walking is never shorter than the straight line")

  local open = { c = 0, x = 90000, y = 90000 }
  local openYards, openSource = WalkNetwork.Yards(open, { c = 0, x = 90500, y = 90000 })
  Harness.assertNil(openYards)
  Harness.assertStringContains(openSource, "outside")
  Harness.assertNil(WalkNetwork.Yards(riggs, { c = 1, x = riggs.x, y = riggs.y }))
end)

Harness.test("Real quest data: Quest 1175 uses objective-text kill counts for XP", function()
  local ports = ToDo.Ports
  local previous = {
    wow = ports.Get("wow"),
    questieDB = ports.Get("questieDB"),
    mapwise = ports.Get("mapwise"),
  }
  local game = setmetatable({
    UnitLevel = function() return 35 end,
    UnitXP = function() return 0 end,
    UnitXPMax = function() return ToDo.QuestXPProjection.XPToNextLevel(35) end,
    GetMaxPlayerLevel = function() return 60 end,
  }, { __index = wow })
  ports.Set("wow", game)
  ports.Set("questieDB", libQuestieDB)
  ports.Set("mapwise", mapwise)

  local ok, testError = pcall(function()
    local objectives, objectiveError = ToDo.QuestieSources.QuestMobObjectives(1175)
    Harness.assertNotNil(objectives, objectiveError)
    Harness.assertEqual(3, #objectives)
    local expectedCounts = { 10, 10, 6 }
    for index, objective in ipairs(objectives) do
      Harness.assertEqual(expectedCounts[index], objective.count,
        "QuestieDB objective text provides the required kill count")
    end

    local details, breakdownError = ToDo.TaskExplorer.GetQuestBreakdown(1175)
    Harness.assertNotNil(details, breakdownError)
    local objectiveRows = {}
    for _, row in ipairs(details) do
      if row.section == "Objective" then
        objectiveRows[#objectiveRows + 1] = row
      end
    end
    Harness.assertEqual(3, #objectiveRows)
    for index, row in ipairs(objectiveRows) do
      local count = tonumber((row.xpText or ""):match("^(%d+)%*%d+ XP$"))
      Harness.assertEqual(expectedCounts[index], count,
        "each kill objective displays XP for its required mob count")
    end
  end)

  for name, endpoint in pairs(previous) do ports.Set(name, endpoint) end
  if not ok then error(testError, 0) end
end)

Harness.test("Real quest data: quest-only drops stay gated and object items can be precollected", function()
  local Sources = ToDo.QuestieSources
  -- Quest 719's Ryedol's Lucky Pick (4616) only drops while the quest is
  -- active; QuestieDB marks it MULTI_DROP. Shadow Hunter Knife (5040) is a
  -- dropped quest weapon without that flag.
  for _, itemID in ipairs({ 4616, 5040 }) do
    local sources = Sources.ItemObjectiveSources(wow, itemID, nil, { "auctionHouse" })
    Harness.assertEqual(0, #sources.auctionHousePoints)
    Harness.assertFalse(sources.precollectable)
    Harness.assertStringContains(table.concat(sources.fallbackDetails.auctionHouse, " "),
      "non-auctionable")
  end
  -- Vendor-sold MULTI_DROP Southshore Stout (3703) and crafted Copper Axe (2845)
  -- can still be gathered before the quest.
  Harness.assertTrue(Sources.ItemObjectiveSources(wow, 3703, nil, {}).precollectable)
  Harness.assertTrue(Sources.ItemObjectiveSources(wow, 2845, nil, {}).precollectable)
  -- Known non-quest items from objects can be collected before acceptance,
  -- including ordinary misc items whose source is object-only.
  for _, itemID in ipairs({ 8048, 13703, 22434, 203754, 220347 }) do
    local sources = Sources.ItemObjectiveSources(wow, itemID, nil, { "auctionHouse" })
    Harness.assertEqual(0, #sources.auctionHousePoints, tostring(itemID))
    Harness.assertTrue(sources.precollectable, tostring(itemID))
  end
  -- These ordinary items, including Lesser Troll's Blood Elixir (3388), use
  -- the deterministic Auction House fallback without live item metadata.
  for _, itemID in ipairs({ 3388, 4611, 2589, 6037 }) do
    local sources = Sources.ItemObjectiveSources(wow, itemID, nil, { "auctionHouse" })
    Harness.assertTrue(#sources.auctionHousePoints > 0, tostring(itemID))
  end
end)

Harness.test("Real quest data: Questie indexes vendor plans by recipe name", function()
  local database, databaseError = ToDo.QuestieData.Database()
  Harness.assertTrue(type(database) == "table", tostring(databaseError))
  local items, itemError = database:GetVendorRecipeItems()
  Harness.assertTrue(type(items) == "table", tostring(itemError))
  local plan
  for _, item in ipairs(items) do
    if item.itemID == 12164 then plan = item; break end
  end
  Harness.assertTrue(type(plan) == "table", "Questie should expose vendor plan 12164")
  Harness.assertTrue(type(plan.name) == "string" and plan.name:match(": .+") ~= nil,
    "Questie should provide the recipe item's prefixed name")
  local itemData = database:GetItem(12164)
  Harness.assertTrue(type(itemData) == "table" and type(itemData.vendors) == "table")
  Harness.assertTrue(#itemData.vendors > 0, "Questie should expose plan vendors")
end)

Harness.test("Real quest data: legacy item sources migrate to routing and display preferences", function()
  local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
  local ok, testError = pcall(function()
    local legacySelections = {
      all = { auctionHouse = true, farming = true, crafting = true, vendor = true },
      auction_house = { auctionHouse = true, farming = false, crafting = false, vendor = true },
      farming = { auctionHouse = false, farming = true, crafting = false, vendor = true },
      crafting = { auctionHouse = false, farming = false, crafting = true, vendor = true },
      none = { auctionHouse = false, farming = true, crafting = false, vendor = true },
    }
    for preference, expected in pairs(legacySelections) do
      local settings, settingsError = ToDo.RouteAnalysis.InitializeSavedVariables({
        goalFilters = { quests = true, turnIns = true },
        questObjectiveFallback = preference,
      })
      Harness.assertNotNil(settings, settingsError)
      Harness.assertNil(settings.questObjectiveFallback)
      Harness.assertNil(settings.questObjectiveSources)
      for source, enabled in pairs(expected) do
        Harness.assertEqual(enabled, settings.routeQuestItemSources[source],
          "legacy preference " .. preference .. " migrates route source " .. source)
        Harness.assertEqual(enabled, settings.taskListItemSourceFilters[source],
          "legacy preference " .. preference .. " migrates display source " .. source)
      end
    end

    local sources = {
      auctionHousePoints = {
        { c = 0, x = 100, y = 0, name = "Auction House" },
      },
      questieMobDropPoints = {
        { c = 0, x = 5, y = 0, name = "Mob drop" },
      },
      gatheringPoints = {
        { c = 0, x = 20, y = 0, name = "Ore node" },
      },
      vendorPoints = {
        { c = 0, x = 50, y = 0, name = "Vendor" },
      },
      fallbackDetails = {
        auctionHouse = { "Buy the item." },
        farming = { "Farm the item." },
        crafting = { "Craft the item." },
        vendor = { "Buy from a vendor." },
      },
    }
    local auctionCandidates = ToDo.ItemObjectiveSourceCandidates(
      sources, { "auctionHouse" })
    Harness.assertEqual(1, #auctionCandidates)
    Harness.assertEqual("auctionHouse", auctionCandidates[1].itemSourceCategory)

    local candidates, detailsByCategory =
      ToDo.ItemObjectiveSourceCandidates(sources, {
        "auctionHouse", "farming", "crafting",
      })
    Harness.assertEqual(3, #candidates)
    local stop = {
      kind = "objective",
      points = candidates,
      routeCandidates = candidates,
      itemSourceBaseDetails = { "Collect the item." },
      itemSourceDetailsByCategory = detailsByCategory,
    }
    local origin = { c = 0, x = 0, y = 0 }
    local route, _, _, orderError = ToDo.RouteOrdering.OrderStops(
      { stop }, origin, mapwise.RoutePlanner, function(from, to)
        return math.abs(from.x - to.x) + math.abs(from.y - to.y)
      end, nil, true, true)

    Harness.assertNotNil(route, orderError)
    Harness.assertEqual("farming", route[1].itemSourceCategory)
    Harness.assertEqual(5, route[1].point.x)
    local selectedDetails = table.concat(route[1].details or {}, " ")
    Harness.assertStringContains(selectedDetails, "Farm the item.")
    Harness.assertNil(selectedDetails:find("Buy the item.", 1, true))
    Harness.assertNil(selectedDetails:find("Craft the item.", 1, true))

    local vendorCandidates = ToDo.ItemObjectiveSourceCandidates(
      sources, { "vendor" })
    Harness.assertEqual(1, #vendorCandidates)
    Harness.assertEqual("vendor", vendorCandidates[1].itemSourceCategory)
    Harness.assertEqual(0, #ToDo.ItemObjectiveSourceCandidates(sources, {}),
      "no checked source means no fallback candidate")
  end)

  ToDo.RouteAnalysis.InitializeSavedVariables(previousSettings)
  if not ok then error(testError, 0) end
end)

Harness.test("Real quest data: accepting quest 94316 does not collect tasks during gameplay", function()
  local questID, itemID = 94316, 264116
  local starterData = libQuestieDB.Quest.Get(questID, "startedBy")
  local startedByItem = false
  for _, starterItemID in pairs(type(starterData) == "table"
      and (starterData[3] or starterData.Item) or {}) do
    if tonumber(starterItemID) == itemID then startedByItem = true end
  end
  Harness.assertTrue(startedByItem, "Quest 94316 is started by item 264116")

  local plan, planError = ToDo.MasterDataCatalog.GetQuestTaskData(questID)
  Harness.assertNotNil(plan, planError)
  local objectiveRows, hasItemObjective = {}, false
  for _, goal in ipairs(plan.goals or {}) do
    if goal.kind == "item" then hasItemObjective = true end
    objectiveRows[#objectiveRows + 1] = {
      text = goal.label,
      type = goal.kind,
      numFulfilled = 0,
      numRequired = goal.count or 1,
      finished = false,
    }
  end
  Harness.assertTrue(hasItemObjective, "Quest 94316 has a catalogued item objective")

  local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
  local previousRouteStaleReason = ToDo.RouteStaleness.GetReason()
  local previousQuestTitle = questTitles[questID]
  local previousObjectiveRows = objectivesByQuest[questID]
  local previousComplete = completeQuests[questID]
  local previousActionState, previousQuests = wow.actionState, wow.quests
  local previousCompletedQuests = wow.completedQuests
  local previousPosition, previousBags, previousBank =
    wow.position, wow.bags, wow.bank
  local previousLevel, previousFaction, previousInCombat =
    wow.level, wow.faction, wow.inCombat
  local previousEventCount = #wow.eventHistory
  local originalGetQuestTaskData = ToDo.MasterDataCatalog.GetQuestTaskData
  local originalReconcileQuest = ToDo.RouteActionIntegration.ReconcileQuest
  local requestedQuestIDs = {}
  local eventReconciliation
  local questLogIndex
  for index, activeQuestID in ipairs(questIDs) do
    if activeQuestID == questID then questLogIndex = index; break end
  end
  Harness.assertNil(questLogIndex, "quest 94316 starts outside the quest log")
  local acceptedEventObserved = false
  local acceptListener = function(_, acceptedQuestID)
    if acceptedQuestID == questID then acceptedEventObserved = true end
  end
  wow:On("QUEST_ACCEPTED", acceptListener)

  local ok, testError = pcall(function()
    ToDo.RouteAnalysis.InitializeSavedVariables({
      goalFilters = { quests = true, turnIns = true },
      questObjectiveFallback = "all",
    })
    wow:Emit("QUEST_LOG_UPDATE")
    ToDo.MasterDataCatalog.GetQuestTaskData = function(requestedQuestID, ...)
      requestedQuestIDs[#requestedQuestIDs + 1] = tonumber(requestedQuestID)
      return originalGetQuestTaskData(requestedQuestID, ...)
    end
    ToDo.RouteActionIntegration.ReconcileQuest = function(event, ...)
      local handled, needsRefresh, summary = originalReconcileQuest(event, ...)
      if event == "QUEST_ACCEPTED" then
        eventReconciliation = {
          handled = handled,
          needsRefresh = needsRefresh,
          summary = summary,
        }
      end
      return handled, needsRefresh, summary
    end

    questTitles[questID] = libQuestieDB.Quest.Get(questID, "name")
    objectivesByQuest[questID] = objectiveRows
    table.insert(questIDs, questID)
    wow:AcceptQuest(questID, { active = true })
    Harness.assertTrue(acceptedEventObserved, "FakeWoW emitted QUEST_ACCEPTED")

    Harness.assertNotNil(eventReconciliation, "the addon reconciled the emitted event")
    Harness.assertFalse(eventReconciliation.needsRefresh)
    local summary = eventReconciliation.summary
    Harness.assertNotNil(summary)
    Harness.assertEqual(0, #summary.tasks,
      "an unplanned acceptance is reported without adding new task data")
    Harness.assertEqual(0, #requestedQuestIDs,
      "acceptance must not query Questie task data")
  end)

  ToDo.MasterDataCatalog.GetQuestTaskData = originalGetQuestTaskData
  ToDo.RouteActionIntegration.ReconcileQuest = originalReconcileQuest
  wow:Off("QUEST_ACCEPTED", acceptListener)
  for index = #questIDs, 1, -1 do
    if questIDs[index] == questID then table.remove(questIDs, index) end
  end
  questTitles[questID] = previousQuestTitle
  objectivesByQuest[questID] = previousObjectiveRows
  completeQuests[questID] = previousComplete
  wow.actionState, wow.quests = previousActionState, previousQuests
  wow.completedQuests = previousCompletedQuests
  wow.position, wow.bags, wow.bank = previousPosition, previousBags, previousBank
  wow.level, wow.faction, wow.inCombat = previousLevel, previousFaction, previousInCombat
  for index = #wow.eventHistory, previousEventCount + 1, -1 do
    wow.eventHistory[index] = nil
  end
  ToDo.RouteAnalysis.InitializeSavedVariables(previousSettings)
  ToDo.RouteStaleness.Clear()
  if previousRouteStaleReason then ToDo.RouteStaleness.Mark(previousRouteStaleReason) end
  if not ok then error(testError, 0) end
end)

local polestarTest = polestarQuestDB and Harness.test or function(name)
  Harness.skip(name, "Polestar and Polestar_QuestDB are not installed beside ToDoTracker")
end
polestarTest("Real quest data: Polestar fills objectives QuestieDB lacks", function()
  Harness.assertTrue(ToDo.PolestarSources.IsReady(), "Polestar_QuestDB loads beside ToDoTracker")
  -- Each case is an objective that QuestieDB has no coordinates for; Polestar
  -- supplies them. Item objectives keep other sources (AH, vendors) as well.
  local cases = {
    { questID = 714, title = "Gyro... What?", objective = "Gyrochronatom",
      x = 0.561, y = 0.087, rows = {
        { text = "Gyrochronatom: 0/1", type = "item", numRequired = 1 },
      } },
  }
  for _, case in ipairs(cases) do
    local questID = case.questID
    local previousTitle, previousRows = questTitles[questID], objectivesByQuest[questID]
    questTitles[questID] = case.title
    objectivesByQuest[questID] = {}
    for index, row in ipairs(case.rows) do
      objectivesByQuest[questID][index] = {
        text = row.text, type = row.type, numFulfilled = 0,
        numRequired = row.numRequired, finished = false,
      }
    end
    table.insert(questIDs, questID)
    local ok, stops, _, collectError, unmapped = pcall(ToDo.QuestObjectiveProgress.CollectStops,
      mapwise, { questID }, {}, function() end)
    table.remove(questIDs)
    questTitles[questID], objectivesByQuest[questID] = previousTitle, previousRows
    if not ok then error(stops, 0) end
    Harness.assertNil(collectError)

    local polestarStop, nearest
    for _, stop in ipairs(stops or {}) do
      for _, point in ipairs(stop.kind == "objective" and stop.routeCandidates or {}) do
        if point.locationSource == "Polestar" then
          polestarStop = stop
          local distance = math.abs(point.mx - case.x) + math.abs(point.my - case.y)
          nearest = math.min(nearest or distance, distance)
        end
      end
    end
    Harness.assertNotNil(polestarStop, "quest " .. questID .. " has a Polestar-located objective")
    for _, row in ipairs(unmapped or {}) do
      Harness.assertTrue(type(row.task) ~= "table" or row.task.kind ~= "objective",
        "quest " .. questID .. " has no unmapped objective: " .. tostring(row.reason))
    end
    Harness.assertTrue(nearest < 0.002, "quest " .. questID .. " points at Polestar's spawn")
    Harness.assertTrue(polestarStop.objectiveText:find(case.objective, 1, true) ~= nil)
  end
end)
end
