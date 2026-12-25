local Harness = dofile(TESTS_DIR .. "\\harness.lua")
local ToDo = {}
local fixtures = dofile(ADDON_DIR .. "\\WoW\\FakeWoWClient.lua")

local PORT_NAMES = {
  "wow",
  "questie",
  "questieDB",
  "mapwise",
  "oneForAll",
  "polestar",
}

local function resolveAddonPath(fileName)
  if fileName:find("\\", 1, true) then
    return ADDON_DIR .. "\\" .. fileName
  end
  for _, folder in ipairs({ "core", "game" }) do
    local candidate = ADDON_DIR .. "\\" .. folder .. "\\" .. fileName
    local file = io.open(candidate, "r")
    if file then
      file:close()
      return candidate
    end
  end
  return ADDON_DIR .. "\\" .. fileName
end

local QUESTIE_DATA_CONSUMERS = {
  ["FlowUpPlanner.lua"] = true,
  ["QuestAvailability.lua"] = true,
  ["MasterDataCatalog.lua"] = true,
  ["TaskGoalCatalog.lua"] = true,
  ["QuestieSources.lua"] = true,
}

local function loadAddonChunk(fileName, ToDo)
  if (fileName == "GoalPlanner.lua" or fileName == "RouteOptimizer.lua")
    and type(ToDo.DungeonTravel) ~= "table" then
    loadAddonChunk("DungeonTravel.lua", ToDo)
  end
  if (fileName == "GoalPlanner.lua" or fileName == "RouteOptimizer.lua")
    and type(ToDo.TravelTimeModel) ~= "table" then
    loadAddonChunk("TravelTimeModel.lua", ToDo)
  end
  if (fileName == "QuestieSources.lua" or fileName == "FlowUpPlanner.lua")
    and type(ToDo.RecipeCatalog) ~= "table" then
    loadAddonChunk("RecipeCatalog.lua", ToDo)
  end
  if QUESTIE_DATA_CONSUMERS[fileName] and type(ToDo.QuestieData) ~= "table" then
    loadAddonChunk("QuestieData.lua", ToDo)
  end
  if fileName == "GoalPlanner.lua" then
    if type(ToDo.GoalActionModel) ~= "table" then
      loadAddonChunk("GoalActionModel.lua", ToDo)
    end
    if type(ToDo.GoalActionProvider) ~= "table" then
      loadAddonChunk("GoalActionProvider.lua", ToDo)
    end
    if type(ToDo.GoalActionCost) ~= "table" then
      loadAddonChunk("GoalActionCost.lua", ToDo)
    end
    if type(ToDo.GoalSearchOrder) ~= "table" then
      loadAddonChunk("GoalSearchOrder.lua", ToDo)
    end
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.RouteEventDiagnostics) ~= "table" then
    loadAddonChunk("RouteEventDiagnostics.lua", ToDo)
  end
  if fileName == "PlannerWindows.lua"
    and type(ToDo.CreatePlannerTaskListControls) ~= "function" then
    loadAddonChunk("PlannerTaskListControls.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.TravelTimeModel) ~= "table" then
    loadAddonChunk("TravelTimeModel.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.RouteOptimizer) ~= "table" then
    loadAddonChunk("RouteOptimizer.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua"
    and type(ToDo.HearthstoneAvailability) ~= "table" then
    loadAddonChunk("HearthstoneAvailability.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.FakeWoWState) ~= "table" then
    loadAddonChunk("FakeWoWState.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.CharacterSnapshot) ~= "table" then
    loadAddonChunk("WoW\\CharacterSnapshot.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.MasterDataCatalog) ~= "table" then
    loadAddonChunk("MasterDataCatalog.lua", ToDo)
  end
  if (fileName == "GoalModel.lua" or fileName == "FlowUpPlanner.lua"
    or fileName == "PlanTarget.lua")
    and type(ToDo.RouteConstraints) ~= "table" then
    loadAddonChunk("RouteConstraints.lua", ToDo)
  end
  if fileName == "PlanTarget.lua" and type(ToDo.GoalModel) ~= "table" then
    loadAddonChunk("GoalModel.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.GoalModel) ~= "table" then
    loadAddonChunk("GoalModel.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.PlanTarget) ~= "table" then
    loadAddonChunk("PlanTarget.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.QuestXPProjection) ~= "table" then
    loadAddonChunk("QuestXPProjection.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.QuestObjectiveRules) ~= "table" then
    loadAddonChunk("QuestObjectiveRules.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.QuestStopCollector) ~= "table" then
    loadAddonChunk("QuestStopCollector.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.RouteInputs) ~= "table" then
    loadAddonChunk("RouteInputs.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.QuestieSources) ~= "table" then
    loadAddonChunk("QuestieSources.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.GoalXPGrind) ~= "table" then
    loadAddonChunk("GoalXPGrind.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.GoalPlanner) ~= "table" then
    loadAddonChunk("GoalPlanner.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.GoalQuestDiscovery) ~= "table" then
    loadAddonChunk("GoalQuestDiscovery.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" and type(ToDo.PlayerStateProvider) ~= "table" then
    loadAddonChunk("PlayerStateProvider.lua", ToDo)
  end
  if fileName == "FlowUpPlanner.lua" then
    loadAddonChunk("RouteSettings.lua", ToDo)
    loadAddonChunk("PlannerTaskListControls.lua", ToDo)
    loadAddonChunk("PlannerWindows.lua", ToDo)
    loadAddonChunk("Taxi\\FlightPathKnowledge.lua", ToDo)
    loadAddonChunk("QuestItemKeep.lua", ToDo)
    loadAddonChunk("TaskListEstimates.lua", ToDo)
    loadAddonChunk("TaskListOrdering.lua", ToDo)
    loadAddonChunk("RouteTaskPresentation.lua", ToDo)
    loadAddonChunk("RouteBuildRunner.lua", ToDo)
    loadAddonChunk("ManualObjectiveMap.lua", ToDo)
  end
  if fileName == "TaskExplorer.lua"
    and type(ToDo.TaskExplorerRecipes) ~= "table" then
    loadAddonChunk("TaskExplorerRecipes.lua", ToDo)
  end
  if fileName == "TaskExplorer.lua"
    and type(ToDo.TaskListOrdering) ~= "table" then
    if type(ToDo.TravelTimeModel) ~= "table" then
      loadAddonChunk("TravelTimeModel.lua", ToDo)
    end
    loadAddonChunk("TaskListOrdering.lua", ToDo)
  end
  if fileName == "TaskExplorerPlannerRows.lua"
    and type(ToDo.RouteInputs) ~= "table" then
    loadAddonChunk("RouteInputs.lua", ToDo)
  end
  if fileName == "TaskExplorerPlannerRows.lua"
    and type(ToDo.ZoneQuestLevelData) ~= "table" then
    loadAddonChunk("ZoneQuestLevelData.lua", ToDo)
  end
  if fileName == "TaskExplorer.lua"
    and type(ToDo.TaskExplorerPlannerRows) ~= "table" then
    loadAddonChunk("TaskExplorerPlannerRows.lua", ToDo)
  end
  if fileName == "TaskExplorer.lua"
    and type(ToDo.TaskExplorerFlight) ~= "table" then
    loadAddonChunk("TaskExplorerFlight.lua", ToDo)
  end
  local path = resolveAddonPath(fileName)
  local chunk, loadError = loadfile(path)
  if not chunk then
    error(
      "required addon chunk '" .. fileName .. "' could not be loaded: "
        .. tostring(loadError),
      0
    )
  end

  if fileName == "IntegrationPorts.lua" then
    loadAddonChunk("WoW\\WoWClient.lua", ToDo)
  end

  -- WoW passes the addon name and namespace to every TOC chunk as (..., ToDo).
  local result = chunk("ToDoTracker", ToDo)
  if fileName == "FlowUpPlanner.lua" then
    loadAddonChunk("PlannerBindings.lua", ToDo)
  end
  if fileName == "ActionState.lua"
    and type(fixtures.FakeWoWClient.ActionState) ~= "table" then
    fixtures.FakeWoWClient.SetActionState(ToDo.ActionState)
  end
  if fileName == "IntegrationPorts.lua" then
    loadAddonChunk("AddonEventLog.lua", ToDo)
    loadAddonChunk("TargetMacroSync.lua", ToDo)
    loadAddonChunk("WorldGeometry.lua", ToDo)
    loadAddonChunk("WoW\\WorldContext.lua", ToDo)
  end
  return result
end

loadAddonChunk("ActionState.lua", ToDo)
loadAddonChunk("TaskActionSimulator.lua", ToDo)
loadAddonChunk("RouteConstraints.lua", ToDo)
loadAddonChunk("GoalModel.lua", ToDo)
loadAddonChunk("PlanTarget.lua", ToDo)
loadAddonChunk("FakeWoWState.lua", ToDo)
loadAddonChunk("QuestXPProjection.lua", ToDo)
loadAddonChunk("GoalPlanner.lua", ToDo)
loadAddonChunk("PlayerStateProvider.lua", ToDo)
local testStates = dofile(TESTS_DIR .. "\\test_state_fixtures.lua")(ToDo, fixtures)

local buildFakeWoWStateSpecs = dofile(TESTS_DIR .. "\\fakewow_state_spec.lua")
buildFakeWoWStateSpecs(Harness, ToDo, fixtures)

Harness.test("FakeWoWClient mutates state before emitting WoW-shaped events", function()
  local client = fixtures.FakeWoWClient.new({
    level = 12,
    quests = {
      [7001] = { active = true },
    },
    position = {
      mapID = 10,
      x = 0.1,
      y = 0.2,
      zone = "Old Zone",
    },
  })

  local levelObserved = false
  local positionObserved = false
  local bagCountsObserved = {}
  local questTurnInObserved = false

  client:On("PLAYER_LEVEL_UP", function(eventName, newLevel)
    Harness.assertEqual("PLAYER_LEVEL_UP", eventName)
    Harness.assertEqual(13, newLevel)
    Harness.assertEqual(newLevel, client.level)
    levelObserved = true
  end)

  client:On("ZONE_CHANGED_NEW_AREA", function(eventName)
    Harness.assertEqual("ZONE_CHANGED_NEW_AREA", eventName)
    Harness.assertEqual("New Zone", client.position.zone)
    Harness.assertEqual(11, client.position.mapID)
    positionObserved = true
  end)

  client:On("BAG_UPDATE_DELAYED", function(eventName)
    Harness.assertEqual("BAG_UPDATE_DELAYED", eventName)
    bagCountsObserved[#bagCountsObserved + 1] = client:GetBagCount(7002)
  end)

  client:On("QUEST_TURNED_IN", function(eventName, questID)
    Harness.assertEqual("QUEST_TURNED_IN", eventName)
    Harness.assertEqual(7001, questID)
    Harness.assertNil(client.quests[questID])
    Harness.assertEqual(true, client.completedQuests[questID])
    Harness.assertEqual(0, client:GetBagCount(7002))
    questTurnInObserved = true
  end)

  client:LevelUp(13)
  client:SetPosition(11, 0.3, 0.4, "New Zone")
  client:SetBagCount(7002, 1)
  client:TurnInQuest(7001, 7002, 40, 5)

  Harness.assertTrue(levelObserved)
  Harness.assertTrue(positionObserved)
  Harness.assertTrue(questTurnInObserved)
  Harness.assertEqual(2, #bagCountsObserved)
  Harness.assertEqual(1, bagCountsObserved[1])
  Harness.assertEqual(0, bagCountsObserved[2])
  local completedQuestIDs = client.C_QuestLog.GetAllCompletedQuestIDs()
  Harness.assertEqual(1, #completedQuestIDs)
  Harness.assertEqual(7001, completedQuestIDs[1])
end)

Harness.test("FakeWoWClient preserves exported quest objective progress", function()
  local client = fixtures.FakeWoWClient.new({
    quests = { [7001] = { active = true } },
    questObjectives = {
      [7001] = {
        [1] = {
          text = "1/3 Arathi Basin Marks of Honor",
          numFulfilled = 1,
          numRequired = 3,
          finished = false,
        },
        [2] = {
          text = "Friendly / Friendly Gelkis Clan Centaur",
          numFulfilled = 1,
          numRequired = 1,
          finished = true,
        },
      },
    },
  })

  local objectives = client.C_QuestLog.GetQuestObjectives(7001)
  Harness.assertEqual(1, objectives[1].numFulfilled)
  Harness.assertEqual(3, objectives[1].numRequired)
  Harness.assertFalse(objectives[1].finished)
  Harness.assertEqual(1, objectives[2].numFulfilled)
  Harness.assertEqual(1, objectives[2].numRequired)
  Harness.assertTrue(objectives[2].finished)
end)

Harness.test("live WoW client snapshots stack counts across player bags", function()
  local namespace = {}
  loadAddonChunk("WoW\\WoWClient.lua", namespace)
  local slots = { [0] = 1, [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 }
  local items = {
    [0] = { [1] = { itemID = 7001, stackCount = 2 } },
    [2] = { [1] = { itemID = 7001, stackCount = 3 } },
    [5] = { [1] = { itemID = 7002, stackCount = 1 } },
  }
  local client = namespace.WoWClient.CreateLive({
    NUM_BAG_SLOTS = 4,
    Enum = { BagIndex = { ReagentBag = 5 } },
    C_Container = {
      GetContainerNumSlots = function(bagID) return slots[bagID] or 0 end,
      GetContainerItemInfo = function(bagID, slot)
        return items[bagID] and items[bagID][slot]
      end,
    },
  })

  local counts = client:GetBagItemCounts()
  Harness.assertEqual(5, counts[7001])
  Harness.assertEqual(1, counts[7002])
end)

Harness.test("live WoW client reads the character bank tabs, not the keyring or account bank", function()
  local namespace = {}
  loadAddonChunk("WoW\\WoWClient.lua", namespace)
  -- Container layout reported by the WoW Forever client with the bank open and
  -- one bag placed in the first bank bag slot (it appears as tab 2, container 7).
  local slots = { [-1] = 32, [0] = 20, [5] = 4, [6] = 48, [7] = 14, [15] = 1 }
  local items = {
    [-1] = { [1] = { itemID = 9001, stackCount = 1 } },
    [0] = { [1] = { itemID = 9002, stackCount = 1 } },
    [6] = { [1] = { itemID = 2589, stackCount = 3 }, [48] = { itemID = 2589, stackCount = 2 } },
    [7] = { [14] = { itemID = 2589, stackCount = 4 } },
    [15] = { [1] = { itemID = 9003, stackCount = 1 } },
  }
  local client = namespace.WoWClient.CreateLive({
    NUM_BAG_SLOTS = 4,
    Enum = { BagIndex = {
      Keyring = -1, Characterbanktab = -2, Accountbanktab = -3, Backpack = 0,
      ReagentBag = 5, CharacterBankTab_1 = 6, CharacterBankTab_2 = 7,
      AccountBankTab_1 = 15,
    } },
    C_Container = {
      GetContainerNumSlots = function(bagID) return slots[bagID] or 0 end,
      GetContainerItemInfo = function(bagID, slot)
        return items[bagID] and items[bagID][slot]
      end,
    },
  })

  local counts = client:GetBankItemCounts()
  Harness.assertEqual(9, counts[2589])
  Harness.assertNil(counts[9001], "the keyring is not the bank")
  Harness.assertNil(counts[9002], "player bags are not the bank")
  Harness.assertNil(counts[9003], "account bank tabs are not character state")
end)

Harness.test("FakeWoWClient uses shared action transitions and event delivery", function()
  local actionState = ToDo.ActionState
  local initialState = actionState.Create({
    level = 12,
    faction = "Alliance",
    activeQuests = { [7001] = { active = true } },
    bagItems = { [7002] = 1 },
  })
  local action = {
    type = "turnInQuest",
    questID = 7001,
    consumeItems = { { itemID = 7002, count = 1 } },
    xpReward = 40,
    moneyReward = 5,
  }
  local expectedState, expectedEvents = actionState.Reduce(initialState, action)
  local client = fixtures.FakeWoWClient.new({
    level = 12,
    quests = { [7001] = { active = true } },
    bags = { [7002] = 1 },
  })
  local listenedEvents = {}
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", client)
  ToDo.Ports.RegisterEvents({
    "BAG_UPDATE_DELAYED", "QUEST_REMOVED", "QUEST_TURNED_IN", "QUEST_LOG_UPDATE",
  }, function(eventName)
    listenedEvents[#listenedEvents + 1] = eventName
  end)

  client:TurnInQuest(7001, 7002, 40, 5)

  Harness.assertEqual(actionState, fixtures.FakeWoWClient.ActionState)
  Harness.assertNil(client.quests[7001])
  Harness.assertEqual(expectedState.completedQuests[7001], client.completedQuests[7001])
  Harness.assertEqual(expectedState.bagItems[7002], client.bags[7002])
  Harness.assertEqual(#expectedEvents, #client.eventHistory)
  Harness.assertEqual(#expectedEvents, #listenedEvents)
  for index, expected in ipairs(expectedEvents) do
    Harness.assertEqual(expected.name, client.eventHistory[index].event)
    Harness.assertEqual(expected.name, listenedEvents[index])
  end
end)

Harness.test("FakeWoW taxi master snapshot is independent of map query context", function()
  local game = fixtures.FakeWoWClient.new({
    taxiMapID = 2548,
    taxiMasterNodes = {
      {
        nodeID = 3276,
        name = "Farholde Keep",
        state = 0,
        slotIndex = 1,
        position = { x = 0.2, y = 0.3 },
      },
      {
        nodeID = 3207,
        name = "zzOLDRiverglades, Farholde Keep",
        state = 2,
        slotIndex = 2,
      },
    },
    taxiMaps = {
      [2548] = {
        mapNodes = {
          { nodeID = 3276, name = "Farholde Keep", position = { x = 0.2, y = 0.3 } },
        },
      },
      [1415] = {
        mapNodes = {
          { nodeID = 3207, name = "zzOLDRiverglades, Farholde Keep", position = { x = 0.4, y = 0.5 } },
        },
      },
    },
  })

  local localNodes = game.C_TaxiMap.GetTaxiNodesForMap(2548)
  local continentNodes = game.C_TaxiMap.GetTaxiNodesForMap(1415)
  local masterByLocalMap = game.C_TaxiMap.GetAllTaxiNodes(2548)
  local masterByContinent = game.C_TaxiMap.GetAllTaxiNodes(1415)

  Harness.assertEqual(3276, localNodes[1].nodeID)
  Harness.assertEqual(3207, continentNodes[1].nodeID)
  Harness.assertEqual(2, #masterByLocalMap)
  Harness.assertEqual(#masterByLocalMap, #masterByContinent)
  for index, node in ipairs(masterByLocalMap) do
    Harness.assertEqual(node.nodeID, masterByContinent[index].nodeID)
    Harness.assertEqual(node.state, masterByContinent[index].state)
  end
  Harness.assertEqual(2, game.NumTaxiNodes())
  Harness.assertEqual("CURRENT", game.TaxiNodeGetType(1))
  Harness.assertEqual("DISTANT", game.TaxiNodeGetType(2))
  Harness.assertTrue(masterByLocalMap ~= masterByContinent)
  Harness.assertTrue(masterByLocalMap[1] ~= masterByContinent[1])

  game:SetTaxiMasterSnapshot(1415, {
    { nodeID = 3207, state = 0, slotIndex = 1 },
  })
  Harness.assertEqual(1415, game.GetTaxiMapID())
  Harness.assertEqual(3207, game.C_TaxiMap.GetAllTaxiNodes(2548)[1].nodeID)
  Harness.assertEqual("CURRENT", game.TaxiNodeGetType(1))
end)

Harness.test("FakeWoW exposes native taxi route segments in taxi-map coordinates", function()
  local game = fixtures.FakeWoWClient.new({
    taxiMapID = 1434,
    taxiMasterNodes = {
      {
        nodeID = 5,
        state = 0,
        slotIndex = 3,
        position = { x = 0.51793897151947, y = 0.71998924016953 },
      },
      {
        nodeID = 3276,
        state = 1,
        slotIndex = 18,
        position = { x = 0.5917763710022, y = 0.70613980293274 },
      },
    },
    taxiMapPositions = {
      [3] = { x = 0.55734276771545, y = 0.69945859909058 },
      [18] = { x = 0.67658257484436, y = 0.68454831838608 },
    },
    taxiRoutes = {
      [18] = {
        {
          srcX = 0.55734276771545,
          srcY = 0.69945859909058,
          destX = 0.67658257484436,
          destY = 0.68454831838608,
        },
      },
    },
  })

  local sourceX, sourceY = game.TaxiNodePosition(3)
  local destinationX, destinationY = game.TaxiNodePosition(18)
  Harness.assertEqual(1, game.GetNumRoutes(18))
  Harness.assertEqual(0, game.GetNumRoutes(3))
  Harness.assertEqual(sourceX, game.TaxiGetSrcX(18, 1))
  Harness.assertEqual(sourceY, game.TaxiGetSrcY(18, 1))
  Harness.assertEqual(destinationX, game.TaxiGetDestX(18, 1))
  Harness.assertEqual(destinationY, game.TaxiGetDestY(18, 1))
  Harness.assertEqual(0.51793897151947,
    game.C_TaxiMap.GetAllTaxiNodes(1415)[1].position.x)
  Harness.assertTrue(sourceX
    ~= game.C_TaxiMap.GetAllTaxiNodes(1415)[1].position.x)
end)

Harness.test("FakeWoW preserves multi-segment routes and duplicate node positions", function()
  local game = fixtures.FakeWoWClient.new({
    taxiMapID = 1434,
    taxiMasterNodes = {
      { nodeID = 5, state = 0, slotIndex = 3 },
      { nodeID = 3276, state = 1, slotIndex = 18 },
      { nodeID = 8, state = 1, slotIndex = 6 },
      { nodeID = 16, state = 1, slotIndex = 9 },
      { nodeID = 14, state = 1, slotIndex = 8 },
      { nodeID = 3207, state = 2, slotIndex = 17 },
      { nodeID = 66, state = 1, slotIndex = 13 },
    },
    taxiMapPositions = {
      [3] = { x = 0.55734276771545, y = 0.69945859909058 },
      [18] = { x = 0.67658257484436, y = 0.68454831838608 },
      [6] = { x = 0.58939349651337, y = 0.51561725139618 },
      [9] = { x = 0.57035875320435, y = 0.32378447055817 },
      [8] = { x = 0.478619992733, y = 0.29951280355453 },
      [17] = { x = 0.478619992733, y = 0.29951280355453 },
      [13] = { x = 0.52058124542236, y = 0.22414457798004 },
    },
    taxiRoutes = {
      [13] = {
        {
          srcX = 0.55734276771545, srcY = 0.69945859909058,
          destX = 0.67658257484436, destY = 0.68454831838608,
        },
        {
          srcX = 0.67658257484436, srcY = 0.68454831838608,
          destX = 0.58939349651337, destY = 0.51561725139618,
        },
        {
          srcX = 0.58939349651337, srcY = 0.51561725139618,
          destX = 0.57035875320435, destY = 0.32378434300423,
        },
        {
          srcX = 0.57035875320435, srcY = 0.32378434300423,
          destX = 0.478619992733, destY = 0.29951280355453,
        },
        {
          srcX = 0.478619992733, srcY = 0.29951280355453,
          destX = 0.52058124542236, destY = 0.22414457798004,
        },
      },
    },
  })

  Harness.assertEqual(5, game.GetNumRoutes(13))
  for index = 1, 4 do
    Harness.assertEqual(game.TaxiGetDestX(13, index),
      game.TaxiGetSrcX(13, index + 1))
    Harness.assertEqual(game.TaxiGetDestY(13, index),
      game.TaxiGetSrcY(13, index + 1))
  end
  local southshoreX, southshoreY = game.TaxiNodePosition(8)
  local legacyNodeX, legacyNodeY = game.TaxiNodePosition(17)
  Harness.assertEqual(southshoreX, legacyNodeX)
  Harness.assertEqual(southshoreY, legacyNodeY)
  local hinterlandsX, hinterlandsY = game.TaxiNodePosition(13)
  Harness.assertTrue(math.abs(hinterlandsX - game.TaxiGetDestX(13, 5)) < 0.000001)
  Harness.assertTrue(math.abs(hinterlandsY - game.TaxiGetDestY(13, 5)) < 0.000001)
  local lochModanX, lochModanY = game.TaxiNodePosition(9)
  Harness.assertEqual(lochModanX, game.TaxiGetDestX(13, 3))
  Harness.assertTrue(math.abs(lochModanY - game.TaxiGetDestY(13, 3)) < 0.000001)
end)

local integrationLoaded, integrationLoadError =
  pcall(loadAddonChunk, "IntegrationPorts.lua", ToDo)

local contractProblem
if not integrationLoaded then
  contractProblem =
    "EXPECTED RED: required production module IntegrationPorts.lua is missing "
    .. "or failed to load: " .. tostring(integrationLoadError)
elseif type(ToDo.Ports) ~= "table" then
  contractProblem = "EXPECTED RED: IntegrationPorts.lua must expose ToDo.Ports."
else
  for _, methodName in ipairs({ "Get", "Set", "Reset" }) do
    if type(ToDo.Ports[methodName]) ~= "function" then
      contractProblem =
        "EXPECTED RED: ToDo.Ports." .. methodName .. " must be a function."
      break
    end
  end
end

Harness.test(
  "IntegrationPorts exposes the required test-port contract",
  function()
    if contractProblem then
      error(contractProblem, 0)
    end

    local ports = ToDo.Ports
    local injected = {}
    ports.Reset()

    for _, name in ipairs(PORT_NAMES) do
      local endpoint = { testEndpoint = name }
      injected[name] = endpoint
      ports.Set(name, endpoint)
      Harness.assertEqual(endpoint, ports.Get(name), "port " .. name)
    end

    ports.Reset()
    for _, name in ipairs(PORT_NAMES) do
      Harness.assertTrue(
        ports.Get(name) ~= injected[name],
        "Reset must discard the injected " .. name .. " endpoint"
      )
    end
  end
)

Harness.test("IntegrationPorts registers WoW events through the client", function()
  local client = fixtures.FakeWoWClient.new()
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", client)
  local observed
  ToDo.Ports.RegisterEvents({ "QUEST_TURNED_IN" }, function(eventName, questID)
    observed = { eventName, questID }
  end)

  client:Emit("QUEST_TURNED_IN", 7101)
  Harness.assertEqual("QUEST_TURNED_IN", observed[1])
  Harness.assertEqual(7101, observed[2])
end)

Harness.test("live WoW client subscribes through the frame API", function()
  local liveFrame = {
    registered = {},
  }
  local taxiTrace = {}
  function liveFrame:RegisterEvent(eventName)
    self.registered[eventName] = true
  end
  function liveFrame:SetScript(scriptName, callback)
    self[scriptName] = callback
  end
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", ToDo.WoWClient.CreateLive({
    CreateFrame = function(frameType)
      Harness.assertEqual("Frame", frameType)
      return liveFrame
    end,
    print = function(message)
      taxiTrace[#taxiTrace + 1] = message
    end,
  }))

  local received
  local listener = function(eventName, value)
    received = { eventName, value }
  end
  ToDo.Ports.Get("wow"):On("FAKE_CLIENT_EVENT", listener)
  Harness.assertTrue(liveFrame.registered.FAKE_CLIENT_EVENT)
  liveFrame.OnEvent(liveFrame, "FAKE_CLIENT_EVENT", 42)
  Harness.assertEqual("FAKE_CLIENT_EVENT", received[1])
  Harness.assertEqual(42, received[2])

  ToDo.Ports.Off("FAKE_CLIENT_EVENT", listener)
  liveFrame.OnEvent(liveFrame, "FAKE_CLIENT_EVENT", 43)
  Harness.assertEqual(42, received[2])

  local taxiListenerCalled = false
  ToDo.Ports.Get("wow"):On("TAXIMAP_OPENED", function()
    taxiListenerCalled = true
  end)
  Harness.assertTrue(liveFrame.registered.TAXIMAP_OPENED)
  local isTaxiRegistered, taxiListenerCount =
    ToDo.Ports.Get("wow"):GetEventRegistration("TAXIMAP_OPENED")
  Harness.assertTrue(isTaxiRegistered)
  Harness.assertEqual(1, taxiListenerCount)
  liveFrame.OnEvent(liveFrame, "TAXIMAP_OPENED", 1)
  Harness.assertTrue(taxiListenerCalled)
  local taxiTraceText = table.concat(taxiTrace, "\n")
  Harness.assertStringContains(taxiTraceText, "registered TAXIMAP_OPENED")
  Harness.assertStringContains(taxiTraceText, "received TAXIMAP_OPENED listeners=1")
  Harness.assertStringContains(taxiTraceText, "calling listener=1")
  Harness.assertStringContains(taxiTraceText, "listener=1 returned")
end)

Harness.test("live WoW client reports event registration failures", function()
  local liveFrame = {}
  function liveFrame:RegisterEvent(eventName)
    if eventName == "TAXIMAP_OPENED" then
      error("event registration rejected: " .. eventName)
    end
  end
  function liveFrame:SetScript() end
  local client = ToDo.WoWClient.CreateLive({
    CreateFrame = function() return liveFrame end,
  })

  local registeredResult, errorMessage =
    client:On("TAXIMAP_OPENED", function() end)
  Harness.assertFalse(registeredResult)
  Harness.assertStringContains(errorMessage, "event registration rejected")
  local registered, listenerCount, attempted, registrationError, lastAttempt =
    client:GetEventRegistration("TAXIMAP_OPENED")
  Harness.assertFalse(registered)
  Harness.assertEqual(0, listenerCount)
  Harness.assertTrue(attempted)
  Harness.assertStringContains(registrationError, "event registration rejected")
  Harness.assertEqual("TAXIMAP_OPENED", lastAttempt)
end)

Harness.test("IntegrationPorts continues registering after an unsupported event", function()
  local previousWoW = ToDo.Ports.Get("wow")
  local client = { registered = {} }
  function client:On(eventName, listener)
    if eventName == "UNSUPPORTED_EVENT" then
      return false, "unknown event"
    end
    self.registered[eventName] = listener
    return listener
  end
  ToDo.Ports.Set("wow", client)
  local listener = function() end
  local failures = ToDo.Ports.RegisterEvents({
    "UNSUPPORTED_EVENT", "TAXIMAP_OPENED",
  }, listener)
  ToDo.Ports.Set("wow", previousWoW)

  Harness.assertEqual(1, #failures)
  Harness.assertEqual("UNSUPPORTED_EVENT", failures[1].eventName)
  Harness.assertEqual("unknown event", failures[1].error)
  Harness.assertEqual(listener, client.registered.TAXIMAP_OPENED)
end)

Harness.test("IntegrationPorts schedules against a deterministic fake timer", function()
  local client = fixtures.FakeWoWClient.new()
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", client)

  local fired = false
  Harness.assertTrue(ToDo.Ports.After(2, function() fired = true end))
  Harness.assertEqual(1, client:PendingTimerCount())
  client:AdvanceTime(1.9)
  Harness.assertFalse(fired)
  client:AdvanceTime(0.1)
  Harness.assertTrue(fired)
  Harness.assertEqual(0, client:PendingTimerCount())
end)

Harness.test("IntegrationPorts exposes fake combat and clock state", function()
  local client = fixtures.FakeWoWClient.new({ inCombat = true })
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", client)
  Harness.assertTrue(ToDo.Ports.InCombat())
  Harness.assertEqual(0, ToDo.Ports.NowMilliseconds())

  client:AdvanceTime(1.25)
  Harness.assertEqual(1250, ToDo.Ports.NowMilliseconds())
  client:SetCombat(false)
  Harness.assertFalse(ToDo.Ports.InCombat())
end)

Harness.test("IntegrationPorts treats numeric zero as out of combat", function()
  local combatFlag = 0
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", fixtures.FakeWoWClient.new({
    api = { InCombatLockdown = function() return combatFlag end },
  }))

  Harness.assertFalse(ToDo.Ports.InCombat())
  combatFlag = 1
  Harness.assertTrue(ToDo.Ports.InCombat())
end)

Harness.test("world context resolves locations through WoW map APIs", function()
  local worldCalls = {}
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", fixtures.FakeWoWClient.new({
    api = {
      CreateVector2D = function(x, y) return { x = x, y = y } end,
      C_Map = {
      GetWorldPosFromMapPos = function(mapID, point)
        worldCalls[#worldCalls + 1] = mapID
        return 2, {
          GetXY = function() return mapID + point.x, point.y * 10 end,
        }
      end,
      GetBestMapForUnit = function(unit)
        Harness.assertEqual("player", unit)
        return 102
      end,
      GetPlayerMapPosition = function(mapID, unit)
        Harness.assertEqual(102, mapID)
        Harness.assertEqual("player", unit)
        return { GetXY = function() return 0.25, 0.75 end }
      end,
      },
    },
  }))

  local point = ToDo.WorldContext.World(101, 0.2, 0.3, "Quest target")
  Harness.assertEqual(2, point.c)
  Harness.assertEqual(101.2, point.x)
  Harness.assertEqual(3, point.y)
  Harness.assertEqual("101", point.zone)
  Harness.assertEqual(0.2, point.mx)
  Harness.assertEqual("Quest target", point.n)

  local player = ToDo.WorldContext.Player()
  Harness.assertEqual(2, player.c)
  Harness.assertEqual(102.25, player.x)
  Harness.assertEqual(7.5, player.y)
  Harness.assertEqual(2, #worldCalls)
  ToDo.Ports.Reset()
end)

Harness.test("world context uses a marked dungeon entrance when player map position is unavailable", function()
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", {
    IsInInstance = function() return true end,
    GetInstanceInfo = function()
      return "The Drowned City", "party", 2, 5, false, false, false, 2970
    end,
    CreateVector2D = function(x, y) return { x = x, y = y } end,
    C_Map = {
      GetWorldPosFromMapPos = function(mapID, point)
        Harness.assertEqual(1434, mapID)
        Harness.assertTrue(math.abs(point.x - 0.214) < 0.000001)
        Harness.assertTrue(math.abs(point.y - 0.279) < 0.000001)
        return 2, { x = 214, y = 279 }
      end,
    },
  })
  ToDo.Ports.Set("oneForAll", {
    MAP_IDS = { ["Stranglethorn Vale"] = 1434 },
    DUNGEONS = {
      {
        key = "drowned",
        name = "The Drowned City",
        mapZone = "Stranglethorn Vale",
        mapX = 21.4,
        mapY = 27.9,
        coordsUnverified = true,
      },
    },
  })

  local origin, reason = ToDo.WorldContext.RouteOrigin()

  Harness.assertNotNil(origin, reason)
  Harness.assertEqual(214, origin.x)
  Harness.assertEqual(279, origin.y)
  Harness.assertEqual("drowned", origin.dungeonKey)
  Harness.assertTrue(origin.approximate)
  Harness.assertTrue(origin.entranceCoordinatesUnverified)
  ToDo.Ports.Reset()
end)

Harness.test("world context preserves player position errors outside instances", function()
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", {
    IsInInstance = function() return false, "none" end,
    GetInstanceInfo = function() return nil end,
    C_Map = {
      GetBestMapForUnit = function() return nil end,
      GetPlayerMapPosition = function() return nil end,
    },
  })

  local origin, reason = ToDo.WorldContext.RouteOrigin()

  Harness.assertNil(origin)
  Harness.assertEqual("The client could not determine the player's map.", reason)
  ToDo.Ports.Reset()
end)

Harness.test("world context matches the observed Hall of Thanes instance name", function()
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", {
    IsInInstance = function() return true, "party" end,
    GetInstanceInfo = function()
      return "The Hall of Thanes", "party", 1, "Normal", 5, 0, false, 3065
    end,
    CreateVector2D = function(x, y) return { x = x, y = y } end,
    C_Map = {
      GetBestMapForUnit = function() return nil end,
      GetWorldPosFromMapPos = function(mapID, point)
        Harness.assertEqual(1455, mapID)
        return 2, { x = point.x * 1000, y = point.y * 1000 }
      end,
    },
  })
  ToDo.Ports.Set("oneForAll", {
    MAP_IDS = { Ironforge = 1455 },
    DUNGEONS = {
      { key = "hall", name = "Hall of Thanes",
        mapZone = "Ironforge", mapX = 27.63, mapY = 47.83 },
    },
  })
  local origin, reason = ToDo.WorldContext.RouteOrigin()
  Harness.assertNotNil(origin, reason)
  Harness.assertEqual("hall", origin.dungeonKey)
  Harness.assertTrue(origin.approximate)
  ToDo.Ports.Set("oneForAll", {
    MAP_IDS = { Ironforge = 1455 },
    DUNGEONS = {
      { key = "a", name = "Hall of Thanes", mapZone = "Ironforge",
        mapX = 27.63, mapY = 47.83 },
      { key = "b", name = "The Hall of Thanes", mapZone = "Ironforge",
        mapX = 27.63, mapY = 47.83 },
      { key = "c", name = "Hall of Thanes", mapZone = "Ironforge",
        mapX = 27.63, mapY = 47.83 },
    },
  })
  local ambiguous, ambiguousError = ToDo.WorldContext.RouteOrigin()
  Harness.assertNil(ambiguous)
  Harness.assertStringContains(ambiguousError, "No known dungeon entrance matches")
  ToDo.Ports.Reset()
end)

Harness.test("world geometry and candidate points need no client context", function()
  local domain = {}
  loadAddonChunk("WorldGeometry.lua", domain)
  loadAddonChunk("QuestObjectiveRules.lua", domain)
  Harness.assertEqual(5, domain.WorldGeometry.Distance(
    { c = 1, x = 0, y = 0 }, { c = 1, x = 3, y = 4 }))
  local seconds = domain.WorldGeometry.WalkTime(10, {
    { name = "Walk", speed = 2, cast = 0 },
    { name = "Mount", speed = 10, cast = 2 },
  })
  Harness.assertEqual(3, seconds)
  local supplied = { c = 1, x = 3, y = 4 }
  local point = domain.QuestObjectiveRules.CandidatePoint(supplied, "Destination")
  Harness.assertEqual(3, point.x)
  Harness.assertEqual("Destination", point.name)
  Harness.assertEqual(nil, supplied.name)
  local unresolved, reason = domain.QuestObjectiveRules.CandidatePoint({
    mapID = 101, x = 0.2, y = 0.3,
  })
  Harness.assertEqual(nil, unresolved)
  Harness.assertStringContains(reason, "not been resolved")
end)

Harness.test("world context captures travel inputs without rescanning master data", function()
  local faction, profileReads = "Alliance", 0
  local game = fixtures.FakeWoWClient.new({
    api = { UnitFactionGroup = function() return faction end },
  })
  local mapwise = { RoutePlanner = {
    Data = function() error("Travel capture must not rescan master data") end,
  } }
  local transport, savedProfile = { nodes = {} }, { nodes = {} }
  local domain = {
    Ports = {
      Get = function(name)
        if name == "wow" then return game end
        if name == "mapwise" then return mapwise end
        error("Unexpected port: " .. tostring(name))
      end,
    },
    MasterDataCatalog = {
      GetMapWiseData = function(provider)
        Harness.assertEqual(mapwise, provider)
        return transport
      end,
    },
    FlightPathKnowledge = {
      GetProfile = function()
        profileReads = profileReads + 1
        return savedProfile
      end,
    },
  }
  loadAddonChunk("WoW\\WorldContext.lua", domain)
  local captured, reason = domain.WorldContext.CaptureTravel()
  Harness.assertNotNil(captured, reason)
  Harness.assertEqual(transport, captured.mapWiseData)
  Harness.assertEqual("Alliance", captured.playerFaction)
  Harness.assertEqual(savedProfile, captured.flightPathProfile)
  Harness.assertEqual(7, captured.movement[1].speed)

  local projectedProfile = { knownFlightPaths = { [101] = true } }
  faction = "Horde"
  local projected = domain.WorldContext.CaptureTravel(projectedProfile)
  Harness.assertEqual("Horde", projected.playerFaction)
  Harness.assertEqual(projectedProfile, projected.flightPathProfile)
  Harness.assertEqual(1, profileReads,
    "an explicit character snapshot must bypass the saved live profile")
  Harness.assertEqual("Alliance", captured.playerFaction)

  faction = nil
  local missing, captureError = domain.WorldContext.CaptureTravel()
  Harness.assertEqual(nil, missing)
  Harness.assertStringContains(captureError, "valid player faction")
end)

Harness.test("integration environment resolves bare WoW and addon globals through ports", function()
  local wow = fixtures.FakeWoWClient.new({
    api = { UnitLevel = function() return 37 end },
  })
  local mapwise = { RoutePlanner = { identity = "fake-mapwise" } }
  local questieDB = { identity = "fake-questiedb" }
  local questie = {
    ImportModule = function(_, name)
      if name == "QuestieDB" then return questieDB end
    end,
  }
  ToDo.Ports.Reset()
  ToDo.Ports.Set("wow", wow)
  ToDo.Ports.Set("mapwise", mapwise)
  ToDo.Ports.Set("questie", questie)
  ToDo.Ports.Set("questieDB", questieDB)

  local chunk = assert(loadstring(
    "return UnitLevel('player'), MapWiseAPI, LibQuestieDB, QuestieDB, QuestieLoader, C_Timer"))
  setfenv(chunk, ToDo.Ports.Environment())
  local level, routedMap, libDB, moduleDB, loader, routedTimer = chunk()
  Harness.assertEqual(37, level)
  Harness.assertEqual(mapwise, routedMap)
  Harness.assertEqual(questieDB, libDB)
  Harness.assertEqual(questieDB, moduleDB)
  Harness.assertEqual(questie, loader)
  Harness.assertEqual(wow.C_Timer, routedTimer)
end)

local buildEventLogSpecs = dofile(TESTS_DIR .. "\\event_log_spec.lua")
buildEventLogSpecs(Harness, ToDo, fixtures)

local buildQuestSelectionSpecs = dofile(TESTS_DIR .. "\\quest_selection_spec.lua")
buildQuestSelectionSpecs(Harness, loadAddonChunk)

local buildRouteEventSpecs = dofile(TESTS_DIR .. "\\route_event_policy_spec.lua")
buildRouteEventSpecs(Harness, loadAddonChunk, fixtures)

local buildRouteEventDiagnosticsSpecs =
  dofile(TESTS_DIR .. "\\route_event_diagnostics_spec.lua")
buildRouteEventDiagnosticsSpecs(Harness, loadAddonChunk)

local buildQuestieSpecs = dofile(TESTS_DIR .. "\\questie_sources_spec.lua")
local questieSpecs = buildQuestieSpecs(
  Harness,
  fixtures,
  ToDo,
  loadAddonChunk,
  PORT_NAMES
)
for _, spec in ipairs(questieSpecs) do
  Harness.test("QuestieSources: " .. spec.name, spec.callback)
end

local buildAvailableQuestSpecs = dofile(TESTS_DIR .. "\\available_quest_spec.lua")
local availableQuestSpecs = buildAvailableQuestSpecs(
  Harness,
  fixtures,
  loadAddonChunk
)
for _, spec in ipairs(availableQuestSpecs) do
  Harness.test("AvailableQuests: " .. spec.name, spec.callback)
end

local buildObjectiveProgressSpecs = dofile(TESTS_DIR .. "\\objective_progress_spec.lua")
buildObjectiveProgressSpecs(Harness, fixtures, loadAddonChunk)

local buildTargetMacroSyncSpecs = dofile(TESTS_DIR .. "\\target_macro_sync_spec.lua")
buildTargetMacroSyncSpecs(Harness, ToDo)

local buildRouteOrderSpecs = dofile(TESTS_DIR .. "\\route_order_spec.lua")
buildRouteOrderSpecs(Harness, fixtures, loadAddonChunk)

local buildLifecycleSpecs = dofile(TESTS_DIR .. "\\route_build_lifecycle_spec.lua")
buildLifecycleSpecs(Harness, fixtures, loadAddonChunk)

local buildSimulationSpecs = dofile(TESTS_DIR .. "\\simulation_spec.lua")
buildSimulationSpecs(Harness, fixtures, loadAddonChunk)
local buildGoalSpecs = dofile(TESTS_DIR .. "\\goal_spec.lua")
local RouteSearchComparison =
  dofile(TESTS_DIR .. "\\route_search_comparison.lua")
buildGoalSpecs(Harness, ToDo, loadAddonChunk, testStates, RouteSearchComparison)
local buildGoalActionComponentsSpecs =
  dofile(TESTS_DIR .. "\\goal_action_components_spec.lua")
buildGoalActionComponentsSpecs(Harness, ToDo)
local buildTaskExplorerSpecs = dofile(TESTS_DIR .. "\\task_explorer_spec.lua")
buildTaskExplorerSpecs(Harness, fixtures, ToDo, loadAddonChunk)
local buildMaterialAdvisorSpecs = dofile(TESTS_DIR .. "\\material_advisor_spec.lua")
buildMaterialAdvisorSpecs(Harness, loadAddonChunk)
local buildTaskGoalPipelineSpecs = dofile(TESTS_DIR .. "\\task_goal_pipeline_spec.lua")
buildTaskGoalPipelineSpecs(Harness, ToDo, loadAddonChunk)

local buildMasterDataCatalogSpecs =
  dofile(TESTS_DIR .. "\\master_data_catalog_spec.lua")
buildMasterDataCatalogSpecs(Harness, fixtures, loadAddonChunk)

-- One planner runtime (and its QuestieDB/MapWise load) serves the quest-task
-- and offline-service specs; loading is deferred until a test needs it.
local plannerRuntime = dofile(ADDON_DIR .. "\\offline\\planner_service.lua").NewRuntime()

if RUN_REAL_DATA_TESTS == true then
  -- The real-data suite builds its in-game-shaped environment while it
  -- registers, so skip it when a name filter selects one of the other tests.
  local filter = TEST_FILTER
  if filter == nil or (filter:find("^Real quest data: ") or filter:find("^Real flight data: "))
    and not filter:find("^Real quest data: Quest tasks: ") then
    local registerRealDataTestSuite =
      dofile(TESTS_DIR .. "\\real_data_test_suite.lua")
    registerRealDataTestSuite(Harness)
  end
  dofile(TESTS_DIR .. "\\quest_task_spec.lua")(Harness, { runtime = plannerRuntime })
else
  Harness.skip("real QuestieDB integration tests",
    "run lua tests\\run_lua.lua --integration to load QuestieDB and MapWise")
end

local registerFakeQuestieTestSuite =
  dofile(TESTS_DIR .. "\\fake_questie_test_suite.lua")
registerFakeQuestieTestSuite(Harness, fixtures)

local registerOfflineServiceSpecs =
  dofile(TESTS_DIR .. "\\offline_service_spec.lua")
registerOfflineServiceSpecs(Harness, plannerRuntime)

local registerZonePlanDataSpecs =
  dofile(TESTS_DIR .. "\\zone_plan_data_spec.lua")
registerZonePlanDataSpecs(Harness)

local registerOfflineWebServerSpecs =
  dofile(TESTS_DIR .. "\\offline_web_server_spec.lua")
registerOfflineWebServerSpecs(Harness)

if not Harness.run(TEST_FILTER) then
  error("Lua test run failed.", 0)
end
