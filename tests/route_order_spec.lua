return function(Harness, fixtures, loadAddonChunk)
  local ToDo = {}
  local player = fixtures.FakeWoWClient.new()
  local function load(fileName)
    return loadAddonChunk(fileName, ToDo)
  end
  for _, fileName in ipairs({
    "IntegrationPorts.lua",
    "ActionState.lua",
    "GoalModel.lua",
    "QuestSelection.lua",
    "RouteEventPolicy.lua",
    "RouteBuildLifecycle.lua",
    "RouteRefreshCoordinator.lua",
    "QuestXPProjection.lua",
    "QuestieSources.lua",
    "BookSources.lua",
    "WalkRouteRefinement.lua",
  }) do
    load(fileName)
  end
  ToDo.Ports.Set("wow", player)
  ToDo.Ports.Set("questie", {})
  ToDo.Ports.Set("questieDB", {})
  ToDo.Ports.Set("mapwise", {})
  ToDo.Ports.Set("oneForAll", {})
  load("FlowUpPlanner.lua")

  local routeOrdering = ToDo.RouteOrdering
  local function noQuestTaskFilters()
    return {
      quests = false,
      availableQuests = false,
      availableQuestNPC = false,
      availableQuestMobDrops = false,
      availableQuestOther = false,
      turnIns = false,
      pvpQuests = false,
    }
  end

  if type(routeOrdering) ~= "table" or type(routeOrdering.OrderStops) ~= "function" then
    Harness.test("route optimizer exposes a testable ordering function", function()
      error("EXPECTED RED: FlowUpPlanner must expose its route-ordering core.", 0)
    end)
    return
  end

  local function setDiscoveredFlightPaths(nodeIDs)
    player.UnitGUID = function() return "route-order-test" end
    player.date = os.date
    local savedVariables = ToDo.RouteAnalysis.InitializeSavedVariables({})
    local nodes = {}
    for _, nodeID in ipairs(nodeIDs) do
      nodes[tostring(nodeID)] = { status = "discovered", source = "taxiMap" }
    end
    savedVariables.flightPathKnowledge = {
      ["route-order-test"] = { nodes = nodes, continents = {} },
    }
  end

  local function setCatalogRouteData(data)
    local catalog = ToDo.MasterDataCatalog
    local previousGetMapWiseData = catalog.GetMapWiseData
    catalog.GetMapWiseData = function() return data end
    return function()
      catalog.GetMapWiseData = previousGetMapWiseData
    end
  end

  Harness.test("goal quest discovery maps class and race masks", function()
    local state = { class = "Warrior", race = "Human" }
    local game = {
      UnitClass = function() return "Warrior", "WARRIOR" end,
      UnitRace = function() return "Human", "Human" end,
    }
    local libQuestieDB = {
      flavor = { expansion = "Forever" },
      Enum = {
        classKeys = { WARRIOR = 1 },
        byExpansion = { Forever = { raceKeys = { HUMAN = 1 } } },
      },
    }

    local ok, reason = ToDo.GoalQuestDiscovery.IdentityMasks(state, game, libQuestieDB)

    Harness.assertTrue(ok, reason)
    Harness.assertEqual(1, state.classMask)
    Harness.assertEqual(1, state.raceMask)
  end)

  Harness.test("goal quest discovery traces Questie prerequisite and chain links", function()
    local records = {
      [10] = { id = 10, nextQuestInChain = 11 },
      [11] = {
        id = 11,
        preQuestSingle = { 10 },
        nextQuestInChain = 20,
        exclusiveTo = { 13 },
      },
      [12] = { id = 12 },
      [13] = { id = 13 },
      [20] = { id = 20, preQuestGroup = { 11, 12 } },
    }
    local provider = {
      GetQuest = function(_, questID) return records[questID] end,
    }
    local relevant = ToDo.GoalQuestDiscovery.RelevantQuestIDs({
      goals = { { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 20 } },
    }, {
      level = 20,
      completedQuests = { [20] = false },
    }, { records = records }, provider)

    Harness.assertTrue(relevant[10])
    Harness.assertTrue(relevant[11])
    Harness.assertTrue(relevant[12])
    Harness.assertTrue(relevant[13],
      "exclusive quest alternatives can satisfy a required group prerequisite")
    Harness.assertTrue(relevant[20])
    Harness.assertNil(relevant[30])
  end)

  Harness.test("headless route snapshot restores addon state after building", function()
    local settings = {
      taskFilters = noQuestTaskFilters(),
      availableQuestBlacklist = {},
    }
    local previousDB = player.FlowUpPlannerDB
    local previousHeadless = ToDo._headlessRouteBuild
    local snapshot, snapshotError = ToDo.RouteAnalysis.BuildSnapshot(settings)

    Harness.assertTrue(type(snapshot) == "table", tostring(snapshotError))
    Harness.assertEqual("cleared-no-sources", snapshot.status)
    Harness.assertEqual(0, #snapshot.route)
    Harness.assertEqual(0, #snapshot.unmapped)
    Harness.assertEqual(previousDB, player.FlowUpPlannerDB)
    Harness.assertEqual(previousHeadless, ToDo._headlessRouteBuild)
  end)

  Harness.test("headless route snapshot clears when the selected goal is already met", function()
    local snapshot, snapshotError = ToDo.RouteAnalysis.BuildSnapshot({
      taskFilters = noQuestTaskFilters(),
      routeDisplays = {
        blizzardWaypoint = false,
        mapWiseRoute = false,
        tomTomArrow = false,
      },
      goalPlan = {
        mode = "all",
        goals = {
          { id = 1, type = ToDo.GoalModel.TYPE_LEVEL, target = player.level },
        },
      },
    })

    Harness.assertTrue(type(snapshot) == "table", tostring(snapshotError))
    Harness.assertEqual("cleared-goals", snapshot.status)
    Harness.assertEqual(0, #snapshot.route)
    Harness.assertStringContains(snapshot.message, "already satisfied")
    Harness.assertEqual(player.level, snapshot.settings.goalPlan.goals[1].target)
  end)

  Harness.test("route evaluation orders only when task or planning state changed", function()
    local signature = ToDo.RouteEventTraceState.RoutePlanningInputSignature
    local decision = ToDo.RouteEventTraceState.RouteRefreshDecision
    local inputs = {
      origin = { c = 0, x = 1, y = 2 },
      routeObjective = "travelTime",
      hearthstoneDestination = { c = 0, x = 3, y = 4 },
      walkRefinement = {
        enabled = false,
        minDistance = 200,
        maxDistance = 2000,
        clusterRadius = 250,
      },
    }
    local previousSignature = signature(inputs)
    local previous = {
      { kind = "objective", questID = 101, point = { c = 0, x = 10, y = 20 } },
    }
    previous.routePlanningInputSignature = previousSignature

    local unchanged, unchangedReason = decision(previous, {
      { kind = "objective", questID = 101, point = { c = 0, x = 10, y = 20 } },
    }, previousSignature, signature(inputs), false)
    Harness.assertEqual("unchanged", unchanged)
    Harness.assertEqual("task sources and route inputs are unchanged", unchangedReason)

    local pointChanged, pointReason = decision(previous, {
      { kind = "objective", questID = 101, point = { c = 0, x = 11, y = 20 } },
    }, previousSignature, signature(inputs), false)
    Harness.assertEqual("rebuild", pointChanged)
    Harness.assertEqual("route task state changed", pointReason)

    local movedInputs = {
      origin = { c = 0, x = 2, y = 2 },
      routeObjective = inputs.routeObjective,
      hearthstoneDestination = inputs.hearthstoneDestination,
      walkRefinement = inputs.walkRefinement,
    }
    local originChanged, originReason = decision(previous, {
      { kind = "objective", questID = 101, point = { c = 0, x = 10, y = 20 } },
    }, previousSignature, signature(movedInputs), false)
    Harness.assertEqual("rebuild", originChanged)
    Harness.assertEqual("route planning inputs changed", originReason)

    local refinedInputs = {
      origin = inputs.origin,
      routeObjective = inputs.routeObjective,
      hearthstoneDestination = inputs.hearthstoneDestination,
      walkRefinement = {
        enabled = true,
        minDistance = 200,
        maxDistance = 2000,
        clusterRadius = 250,
      },
    }
    Harness.assertFalse(signature(inputs) == signature(refinedInputs))

    local xpInputs = {
      origin = inputs.origin,
      routeObjective = "xpPerTravelTime",
      hearthstoneDestination = inputs.hearthstoneDestination,
      walkRefinement = inputs.walkRefinement,
      xpState = { level = 20, xp = 100, maxLevel = 60 },
    }
    local xpChanged = {
      origin = inputs.origin,
      routeObjective = "xpPerTravelTime",
      hearthstoneDestination = inputs.hearthstoneDestination,
      walkRefinement = inputs.walkRefinement,
      xpState = { level = 20, xp = 101, maxLevel = 60 },
    }
    Harness.assertFalse(signature(xpInputs) == signature(xpChanged))
  end)

  local origin = { c = 0, x = 0, y = 0, name = "origin" }
  local first = { c = 0, x = 100, y = 0, name = "first" }
  local second = { c = 0, x = 200, y = 0, name = "second" }
  local planner = {}

  local function makeStops()
    return {
      {
        kind = "objective",
        questTitle = "First objective",
        points = { first },
      },
      {
        kind = "objective",
        questTitle = "Second objective",
        points = { second },
      },
    }
  end

  local function baseTravelTime(from, to, walkingOverride)
    if walkingOverride then return walkingOverride(from, to) end
    if from == origin and to == first then return 1 end
    if from == origin and to == second then return 10 end
    return 5
  end

  Harness.test("quest-related task rows expose their related quest IDs", function()
    local getQuestID = ToDo.QuestOpening.QuestIDForStep
    Harness.assertEqual(7001, getQuestID({ questID = 7001 }))
    Harness.assertEqual(7002, getQuestID({ bookQuestID = 7002 }))
    Harness.assertEqual(7003, getQuestID({
      kind = "bookTurnIn",
      bookTasks = {
        { questID = 7003 },
        { questID = 7004 },
      },
    }))
    Harness.assertNil(getQuestID({ kind = "flightPath" }))
  end)

  Harness.test("quest task mouseover tooltip shows the related quest ID", function()
    local oldTooltip = player.GameTooltip
    local tooltip = { lines = {} }
    function tooltip:SetOwner(owner, anchor)
      self.owner = owner
      self.anchor = anchor
    end
    function tooltip:AddLine(text) self.lines[#self.lines + 1] = text end
    function tooltip:Show() self.shown = true end
    player.GameTooltip = tooltip

    local cases = {
      { { kind = "objective", questID = 7001 }, 7001 },
      { { kind = "turnin", questID = 7002 }, 7002 },
      { { kind = "availableQuest", questID = 7003 }, 7003 },
      {
        { kind = "bookTurnIn", bookTasks = { { questID = 7004 } } },
        7004,
      },
    }
    for _, case in ipairs(cases) do
      local owner = {}
      tooltip.lines = {}
      tooltip.shown = false
      Harness.assertTrue(ToDo.QuestOpening.ShowStepTooltip(owner, case[1]))
      Harness.assertEqual(owner, tooltip.owner)
      Harness.assertEqual("ANCHOR_RIGHT", tooltip.anchor)
      Harness.assertEqual("Quest ID: " .. tostring(case[2]), tooltip.lines[1])
      Harness.assertTrue(tooltip.shown)
    end

    player.GameTooltip = oldTooltip
  end)

  Harness.test("opening a flight master records the current node as discovered", function()
    player.Enum = {
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    player.C_TaxiMap = {
      GetAllTaxiNodes = function(mapID)
        if mapID == 1414 then
          return {
            { nodeID = 9001, name = "Visited master", state = 0 },
            { nodeID = 9005, name = "Unreachable path", state = 2 },
          }
        end
        return {}
      end,
    }
    local profile = { nodes = {}, continents = {}, mapExploration = {} }
    local _, _, snapshots, statusChanged =
      ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot(profile)

    Harness.assertEqual(1, snapshots)
    Harness.assertTrue(statusChanged)
    Harness.assertEqual("discovered", profile.nodes["9001"].status)
    Harness.assertEqual("taxiMap", profile.nodes["9001"].source)
    Harness.assertEqual(2,
      profile.continents["1414"].masters["9001"].states["9005"],
      "the flight-master state snapshot is saved for reuse after reload")

    local _, _, _, repeatedStatusChange =
      ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot(profile)
    Harness.assertFalse(repeatedStatusChange)
  end)

  Harness.test("legacy current taxi slot records its node as discovered", function()
    player.GetTaxiMapID = function() return 1414 end
    player.NumTaxiNodes = function() return 2 end
    player.TaxiNodeGetType = function(slot)
      return slot == 2 and "CURRENT" or "REACHABLE"
    end
    player.Enum = {
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    player.C_TaxiMap = {
      GetAllTaxiNodes = function(mapID)
        if mapID == 1414 then
          return {
            { nodeID = 9002, slotIndex = 2, state = 2 },
            { nodeID = 9003, slotIndex = 1, state = 1 },
          }
        end
        return {}
      end,
    }
    local profile = { nodes = {}, continents = {}, mapExploration = {} }
    local _, _, snapshots, statusChanged =
      ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot(profile)

    Harness.assertEqual(1, snapshots)
    Harness.assertTrue(statusChanged)
    Harness.assertEqual("discovered", profile.nodes["9002"].status)
    Harness.assertEqual("taxiMap", profile.nodes["9002"].source)
  end)

  Harness.test("taxi-map open evidence persists its current node as discovered", function()
    local game = fixtures.FakeWoWClient.new()
    game.GetTaxiMapID = function() return 1415 end
    game.C_TaxiMap = {
      GetAllTaxiNodes = function() return {} end,
    }
    local mapwise = {
      RoutePlanner = {
        Data = function()
          return { nodes = {}, flights = {} }
        end,
      },
    }
    local previousWow = ToDo.Ports.Get("wow")
    local previousMapWise = ToDo.Ports.Get("mapwise")
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", mapwise)
    local profile = { nodes = {}, continents = {}, mapExploration = {} }
    local ok, changed, _, _, _, currentNodeIDs = pcall(function()
      return ToDo.FlightPathKnowledge.CaptureForProfile(profile, "TAXIMAP_OPENED", {
        currentNodes = { { nodeID = 9004, name = "Current master" } },
      })
    end)
    ToDo.Ports.Set("wow", previousWow)
    ToDo.Ports.Set("mapwise", previousMapWise)

    Harness.assertTrue(ok, tostring(changed))
    Harness.assertTrue(changed)
    Harness.assertEqual("discovered", profile.nodes["9004"].status)
    Harness.assertEqual("taxiMap", profile.nodes["9004"].source)
    Harness.assertEqual("9004", currentNodeIDs[1])
    Harness.assertEqual(0,
      profile.continents["1415"].masters["9004"].states["9004"])
    Harness.assertEqual("Current master",
      profile.continents["1415"].masters["9004"].nodes["9004"].name)
  end)

  Harness.test("current taxi-master status clears stale Booty Bay knowledge", function()
    Harness.assertTrue(type(ToDo.FlightPathKnowledge.CollectStopsForProfile) == "function",
      "flight-path collection must be injectable for realistic regression tests")
    Harness.assertTrue(type(ToDo.FlightPathKnowledge.CaptureForProfile) == "function",
      "flight-map capture must be injectable for realistic regression tests")
    local game = fixtures.FakeWoWClient.new({
      faction = "Alliance",
      position = { mapID = 1434, x = 0.3, y = 0.7, zone = "Stranglethorn Vale" },
    })
    game.GetRealmPVPType = function() return "pvp" end
    game.GetTaxiMapID = function() return 1434 end
    game.Enum = {
      FlightPathFaction = { Neutral = 0, Horde = 1, Alliance = 2 },
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    local taxiNodeMapQueries, taxiSnapshotQueries = 0, 0
    game.C_TaxiMap = {
      GetTaxiNodesForMap = function(mapID)
        taxiNodeMapQueries = taxiNodeMapQueries + 1
        if mapID ~= 1434 then return {} end
        return {
          { nodeID = 18, name = "Booty Bay, Stranglethorn", faction = "H", isUndiscovered = true },
          { nodeID = 19, name = "Booty Bay, Stranglethorn", faction = "A", isUndiscovered = false },
        }
      end,
      GetAllTaxiNodes = function(mapID)
        taxiSnapshotQueries = taxiSnapshotQueries + 1
        if mapID == 1434 then
          return {
            { nodeID = 19, name = "Booty Bay, Stranglethorn", state = 0, slotIndex = 1 },
          }
        end
        return {}
      end,
    }

    local mapwise = {
      RoutePlanner = {
        Data = function()
          return {
            nodes = {
              [18] = {
                n = "Booty Bay, Stranglethorn", c = 0, x = -14444.3, y = 509.6,
                f = "H", z = "Stranglethorn Vale",
              },
              [19] = {
                n = "Booty Bay, Stranglethorn", c = 0, x = -14473.0, y = 464.1,
                f = "A", z = "Stranglethorn Vale",
              },
            },
            flights = {},
          }
        end,
      },
    }
    local taxiNode18 = {
      nodeID = 18,
      name = "Booty Bay, Stranglethorn",
      faction = 1,
      locations = { { mapID = 1434, mapName = "Stranglethorn Vale", x = 0.3, y = 0.7 } },
    }
    local taxiNode19 = {
      nodeID = 19,
      name = "Booty Bay, Stranglethorn",
      faction = 2,
      locations = { { mapID = 1434, mapName = "Stranglethorn Vale", x = 0.3, y = 0.7 } },
    }
    local previousCatalog = ToDo.MasterDataCatalog
    ToDo.MasterDataCatalog = {
      GetSnapshot = function()
        return {
          status = "ready",
          rootMapID = 1434,
          taxiNodes = { taxiNode18, taxiNode19 },
          taxiNodesByID = { ["18"] = taxiNode18, ["19"] = taxiNode19 },
          taxiObservationsByID = {
            ["18"] = { status = "notDiscovered" },
            ["19"] = { status = "unknown", isUndiscovered = false },
          },
        }
      end,
    }
    local previousWow = ToDo.Ports.Get("wow")
    local previousMapWise = ToDo.Ports.Get("mapwise")
    local previousDiagnostic = ToDo.LogDiagnostic
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", mapwise)
    local captureDiagnostics = {}
    ToDo.LogDiagnostic = function(source, message)
      captureDiagnostics[#captureDiagnostics + 1] = {
        source = source,
        message = message,
      }
      return true
    end
    local profile = {
      nodes = {
        ["19"] = { status = "notDiscovered", source = "taxiMap" },
      },
      continents = {},
      mapExploration = {},
    }
    local previousTaskExplorer = ToDo.TaskExplorer
    local refreshCount = 0
    ToDo.TaskExplorer = {
      Refresh = function() refreshCount = refreshCount + 1 end,
    }
    local ok, changed, _, _, _, currentNodeIDs
    ok, changed, _, _, _, currentNodeIDs = pcall(function()
      return ToDo.FlightPathKnowledge.CaptureForProfile(
        profile, "TAXIMAP_OPENED", { uiMapSystem = 1 })
    end)
    local taxiQueriesAfterCapture = taxiNodeMapQueries + taxiSnapshotQueries
    local stops, missing, _, unmapped
    if ok then
      local collectOK, collected, missingCount, _, unmappedRows = pcall(function()
        return ToDo.FlightPathKnowledge.CollectStopsForProfile(mapwise, profile)
      end)
      ok = collectOK
      stops, missing, unmapped = collected, missingCount, unmappedRows
    end
    ToDo.TaskExplorer = previousTaskExplorer
    ToDo.LogDiagnostic = previousDiagnostic
    ToDo.Ports.Set("wow", previousWow)
    ToDo.Ports.Set("mapwise", previousMapWise)
    ToDo.MasterDataCatalog = previousCatalog

    Harness.assertTrue(ok, tostring(stops))
    Harness.assertTrue(changed, "opening the taxi map should update the saved status")
    Harness.assertEqual(1, refreshCount,
      "Task Explorer refreshes after taxi-map state is captured")
    Harness.assertEqual("discovered", profile.nodes["19"].status)
    Harness.assertEqual("19", currentNodeIDs[1],
      "the current taxi node ID is derived from C_TaxiMap, not the event payload")
    local captureLog
    for _, diagnostic in ipairs(captureDiagnostics) do
      if diagnostic.message:find("TODOTRACKER_TAXI_CAPTURE", 1, true) then
        captureLog = diagnostic
      end
    end
    Harness.assertNotNil(captureLog, "capture details go to the ToDoTracker Log")
    Harness.assertEqual("Taxi capture", captureLog.source)
    Harness.assertStringContains(captureLog.message, "uiMapSystem=1")
    Harness.assertStringContains(captureLog.message, "currentNodeIDs=19")
    Harness.assertEqual(0, missing)
    Harness.assertEqual(0, #unmapped)
    Harness.assertEqual(0, #stops,
      "the learned Alliance node 19 must not be offered; Horde node 18 is faction-excluded")
    Harness.assertEqual(taxiQueriesAfterCapture, taxiNodeMapQueries + taxiSnapshotQueries,
      "route collection reuses captured character state instead of querying taxi maps")
  end)

  Harness.test("captured taxi snapshot classifies unreachable paths and saves metadata", function()
    local game = fixtures.FakeWoWClient.new({ faction = "Alliance" })
    game.GetTaxiMapID = function() return 1415 end
    game.Enum = {
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    game.C_TaxiMap = {
      GetTaxiNodesForMap = function(mapID)
        if mapID == 947 or mapID == 1415 then
          return {
            {
              nodeID = 43,
              name = "Aerie Peak, The Hinterlands",
              faction = 2,
              isUndiscovered = false,
            },
          }
        end
        return {}
      end,
      GetAllTaxiNodes = function(mapID)
        if mapID == 1415 then
          return {
            { nodeID = 9001, name = "Current master", state = 0, slotIndex = 1 },
            {
              nodeID = 43,
              name = "Aerie Peak, The Hinterlands",
              state = 2,
              slotIndex = 2,
              position = { x = 0.11, y = 0.46 },
            },
          }
        end
        return {}
      end,
    }
    local previousWow = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local profile = { nodes = {}, continents = {}, mapExploration = {} }
    local ok, changed = pcall(function()
      return ToDo.FlightPathKnowledge.CaptureForProfile(profile, "TAXIMAP_OPENED")
    end)
    ToDo.Ports.Set("wow", previousWow)

    Harness.assertTrue(ok, tostring(changed))
    Harness.assertTrue(changed)
    Harness.assertEqual("notDiscovered", profile.nodes["43"].status)
    Harness.assertEqual("taxiMap", profile.nodes["43"].source)
    Harness.assertEqual(2,
      profile.continents["1415"].masters["9001"].states["43"])
    local savedNode = profile.continents["1415"].masters["9001"].nodes["43"]
    Harness.assertEqual("Aerie Peak, The Hinterlands", savedNode.name)
    Harness.assertEqual(1415, savedNode.locations[1].mapID)
    Harness.assertEqual(0.11, savedNode.locations[1].x)
    Harness.assertEqual(0.46, savedNode.locations[1].y)
  end)

  Harness.test("flight-path tasks include only captured unreachable nodes", function()
    local game = fixtures.FakeWoWClient.new({ faction = "Alliance" })
    game.Enum = {
      FlightPathFaction = { Neutral = 0, Horde = 1, Alliance = 2 },
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
      UIMapType = { World = 1, Continent = 2 },
    }
    game.C_Map.GetMapInfo = function()
      return { mapType = game.Enum.UIMapType.Continent }
    end
    game.C_Map.GetMapInfoAtPosition = function()
      return { mapID = 1434, name = "Redridge Mountains" }
    end
    local taxiNode = {
      nodeID = 9001,
      name = "Lakeshire, Redridge Mountains",
      faction = game.Enum.FlightPathFaction.Alliance,
      locations = {
        { mapID = 1415, mapName = "Eastern Kingdoms", x = 0.42, y = 0.63 },
      },
    }
    local unreachableNode = {
      nodeID = 9002,
      name = "Thelsamar, Loch Modan",
      faction = game.Enum.FlightPathFaction.Alliance,
      locations = {
        { mapID = 1415, mapName = "Eastern Kingdoms", x = 0.41, y = 0.62 },
      },
    }
    local mapwise = {
      RoutePlanner = {
        Data = function()
          return {
            nodes = {
              [9001] = { n = taxiNode.name, c = 1415, x = 1, y = 2, f = "A", z = "Redridge" },
              [9002] = { n = unreachableNode.name, c = 1415, x = 3, y = 4, f = "A", z = "Loch Modan" },
            },
            flights = { [88] = { [9002] = { s = 5 } } },
          }
        end,
      },
    }
    local previousWow = ToDo.Ports.Get("wow")
    local previousMapWise = ToDo.Ports.Get("mapwise")
    local previousCatalog = ToDo.MasterDataCatalog
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", mapwise)
    ToDo.MasterDataCatalog = {
      GetSnapshot = function()
        return {
          status = "ready",
          rootMapID = 947,
          taxiNodes = { taxiNode, unreachableNode },
          taxiNodesByID = { ["9001"] = taxiNode, ["9002"] = unreachableNode },
          taxiObservationsByID = {
            ["9001"] = { status = "notDiscovered" },
            ["9002"] = { status = "unknown", isUndiscovered = false },
          },
        }
      end,
    }
    local profile = {
      nodes = {},
      continents = {
        ["1415"] = {
          masters = {
            ["88"] = {
              states = { ["9002"] = 2, ["9003"] = "unknown" },
              nodes = {
                ["9002"] = {
                  name = unreachableNode.name,
                  faction = game.Enum.FlightPathFaction.Alliance,
                  locations = {
                    { mapID = 1415, mapName = "Eastern Kingdoms", x = 0.41, y = 0.62 },
                  },
                },
                ["9003"] = {
                  name = "Unknown captured node",
                  faction = game.Enum.FlightPathFaction.Alliance,
                  locations = {
                    { mapID = 1415, mapName = "Eastern Kingdoms", x = 0.42, y = 0.63 },
                  },
                },
              },
            },
          },
        },
      },
      mapExploration = {},
    }
    local stops, missing, warning, unmapped =
      ToDo.FlightPathKnowledge.CollectStopsForProfile(mapwise, profile)
    ToDo.Ports.Set("wow", previousWow)
    ToDo.Ports.Set("mapwise", previousMapWise)
    ToDo.MasterDataCatalog = previousCatalog

    Harness.assertEqual(
      "1 captured flight paths have unknown status and are not routed.", warning)
    Harness.assertEqual(0, missing)
    Harness.assertEqual(0, #unmapped)
    Harness.assertEqual(1, #stops)
    Harness.assertEqual("undiscovered", stops[1].flightPathStatus)
    Harness.assertEqual(9002, stops[1].points[1].nodeID)
    Harness.assertEqual(1415, stops[1].points[1].c)
    Harness.assertEqual(0.41, stops[1].points[1].x)
    Harness.assertEqual(0.62, stops[1].points[1].y)
    Harness.assertEqual("Redridge Mountains", stops[1].points[1].zone)
    Harness.assertNil(profile.nodes["9001"],
      "a global taxi catalog candidate without a captured snapshot is ignored")
    Harness.assertEqual("notDiscovered", profile.nodes["9002"].status)
    Harness.assertNil(profile.nodes["9003"],
      "a captured but unclassified node remains out of the route")
    Harness.assertStringContains(stops[1].details[1], "unreachable")
  end)

  Harness.test("TAXIMAP_OPENED dispatches its UI-map system to flight-path capture", function()
    local originalCapture = ToDo.ScheduleTaxiDialogCapture
    local capturedTrigger, capturedInfo
    local game = ToDo.Ports.Get("wow")
    local previousPositionMapID = game.position.mapID
    local previousGetTaxiMapID, previousTaxiMap, previousEnum =
      game.GetTaxiMapID, game.C_TaxiMap, game.Enum
    local previousNumTaxiNodes, previousTaxiNodeGetType =
      game.NumTaxiNodes, game.TaxiNodeGetType
    game.position.mapID = 1434
    game.GetTaxiMapID = function() return 1434 end
    game.NumTaxiNodes = function() return 0 end
    game.TaxiNodeGetType = function() return "REACHABLE" end
    game.Enum = { FlightPathState = { Current = 0 } }
    game.C_TaxiMap = {
      GetAllTaxiNodes = function(mapID)
        if mapID == 1434 then
          return {
            { nodeID = 19, name = "Booty Bay, Stranglethorn", state = 0 },
            { nodeID = 21, name = "Grom'gol, Stranglethorn", state = 1, slotIndex = 2 },
            { nodeID = 22, name = "Rebel Camp, Stranglethorn", state = 2, slotIndex = 3 },
          }
        end
        return {}
      end,
    }
    local originalDiagnostic = ToDo.LogDiagnostic
    local diagnostics = {}
    ToDo.LogDiagnostic = function(source, message)
      diagnostics[#diagnostics + 1] = message
      return true
    end
    local originalPrint = print
    local debugPrints = {}
    _G.print = function(message) debugPrints[#debugPrints + 1] = message end
    ToDo.ScheduleTaxiDialogCapture = function(trigger, _, eventInfo)
      capturedTrigger, capturedInfo = trigger, eventInfo
    end
    local ok, failure = pcall(game.Emit, game, "TAXIMAP_OPENED", 1)
    ToDo.ScheduleTaxiDialogCapture = originalCapture
    ToDo.LogDiagnostic = originalDiagnostic
    _G.print = originalPrint
    game.position.mapID = previousPositionMapID
    game.GetTaxiMapID, game.C_TaxiMap, game.Enum =
      previousGetTaxiMapID, previousTaxiMap, previousEnum
    game.NumTaxiNodes, game.TaxiNodeGetType =
      previousNumTaxiNodes, previousTaxiNodeGetType

    Harness.assertTrue(ok, tostring(failure))
    Harness.assertEqual("TAXIMAP_OPENED", capturedTrigger)
    Harness.assertEqual(1, capturedInfo.uiMapSystem)
    local log = table.concat(diagnostics, "\n")
    Harness.assertStringContains(log, "TODOTRACKER_TAXIMAP_OPENED")
    Harness.assertStringContains(log, "uiMapSystem=1")
    Harness.assertStringContains(log, "TODOTRACKER_TAXI_CURRENT_NODE_QUERY")
    Harness.assertStringContains(log, "nodeID=19")
    Harness.assertStringContains(log, "mapID=1434")
    Harness.assertStringContains(log, "api=C_TaxiMap.GetAllTaxiNodes")
    Harness.assertStringContains(log, "resultIDs=19,21,22")
    Harness.assertNil(log:find("api=C_TaxiMap.GetTaxiNodesForMap", 1, true),
      "capture diagnostics no longer query global taxi-map rows")
    Harness.assertStringContains(log, "TODOTRACKER_TAXI_DESTINATION")
    Harness.assertStringContains(log, "destinationID=21")
    Harness.assertStringContains(log, "Grom'gol, Stranglethorn")
    Harness.assertStringContains(log, "destinationID=22")
    Harness.assertStringContains(log, "Rebel Camp, Stranglethorn")
    local visibleDebug = table.concat(debugPrints, "\n")
    Harness.assertStringContains(visibleDebug, "TODOTRACKER_TAXIMAP_OPENED")
    Harness.assertStringContains(visibleDebug, "uiMapSystem=1")
    Harness.assertStringContains(visibleDebug, "TODOTRACKER_TAXI_CURRENT_NODE_QUERY")
    Harness.assertStringContains(visibleDebug, "nodeID=19")
  end)

  Harness.test("taxi vector dependency logs SharedXML load status", function()
    local previousVectorMixin, previousLoadAddOn = _G.Vector2DMixin, _G.LoadAddOn
    local originalDiagnostic = ToDo.LogDiagnostic
    local previousWow = ToDo.Ports.Get("wow")
    local helperEnvironment = getfenv(ToDo.FlightPathKnowledge.EnsureSharedMapVectors)
    local previousCallerMixin = rawget(helperEnvironment, "Vector2DMixin")
    local diagnostics, loadedAddonName = {}, nil
    _G.Vector2DMixin = nil
    rawset(helperEnvironment, "Vector2DMixin", nil)
    _G.LoadAddOn = function(addonName)
      loadedAddonName = addonName
      return false, "MISSING"
    end
    local game = {
      C_AddOns = {
        LoadAddOn = _G.LoadAddOn,
        IsAddOnLoaded = function() return false end,
      },
    }
    ToDo.Ports.Set("wow", game)
    ToDo.LogDiagnostic = function(source, message)
      diagnostics[#diagnostics + 1] = source .. " " .. message
      return true
    end

    local ok, mixinAvailable = pcall(
      ToDo.FlightPathKnowledge.EnsureSharedMapVectors, game)

    ToDo.LogDiagnostic = originalDiagnostic
    ToDo.Ports.Set("wow", previousWow)
    _G.Vector2DMixin, _G.LoadAddOn = previousVectorMixin, previousLoadAddOn
    rawset(helperEnvironment, "Vector2DMixin", previousCallerMixin)
    local log = table.concat(diagnostics, "\n")
    Harness.assertTrue(ok)
    Harness.assertEqual(false, mixinAvailable)
    Harness.assertEqual("Blizzard_SharedXML", loadedAddonName)
    Harness.assertStringContains(log, "TODOTRACKER_TAXI_VECTOR_DEPENDENCY")
    Harness.assertStringContains(log, "loadCallOK=true")
    Harness.assertStringContains(log, "loadResult=false")
    Harness.assertStringContains(log, "loadReason=MISSING")
    Harness.assertStringContains(log, "isLoadedBefore=false")
    Harness.assertStringContains(log, "isLoadedAfter=false")
    Harness.assertStringContains(log, "mixinAfter=false")
  end)

  Harness.test("taxi map mixin is installed in its API caller environment", function()
    local helper = ToDo.FlightPathKnowledge.EnsureSharedMapVectors
    local callerEnvironment = getfenv(helper)
    local previousCallerMixin = rawget(callerEnvironment, "Vector2DMixin")
    local originalDiagnostic = ToDo.LogDiagnostic
    local diagnostics = {}
    local vectorMixin = { GetXY = function() return 0, 0 end }
    rawset(callerEnvironment, "Vector2DMixin", nil)
    ToDo.LogDiagnostic = function(source, message)
      diagnostics[#diagnostics + 1] = source .. " " .. message
      return true
    end

    local ok, mixinAvailable = pcall(helper, {
      Vector2DMixin = vectorMixin,
      C_AddOns = { IsAddOnLoaded = function() return true end },
    })
    local copiedMixin = rawget(callerEnvironment, "Vector2DMixin")

    rawset(callerEnvironment, "Vector2DMixin", previousCallerMixin)
    ToDo.LogDiagnostic = originalDiagnostic
    local log = table.concat(diagnostics, "\n")
    Harness.assertTrue(ok)
    Harness.assertTrue(mixinAvailable)
    Harness.assertEqual(vectorMixin, copiedMixin)
    Harness.assertStringContains(log, "mixinCallerEnvBefore=false")
    Harness.assertStringContains(log, "mixinCallerEnvAfter=true")
    Harness.assertStringContains(log, "mixinCopiedToCallerEnv=true")
  end)

  Harness.test("FakeWoW taxi APIs reproduce the captured flight-master query", function()
    local names = {
      [2] = "Stormwind, Elwynn",
      [4] = "Sentinel Hill, Westfall",
      [5] = "Lakeshire, Redridge",
      [6] = "Ironforge, Dun Morogh",
      [7] = "Menethil Harbor, Wetlands",
      [8] = "Thelsamar, Loch Modan",
      [12] = "Darkshire, Duskwood",
      [14] = "Southshore, Hillsbrad",
      [16] = "Refuge Pointe, Arathi",
      [19] = "Booty Bay, Stranglethorn",
      [43] = "Aerie Peak, The Hinterlands",
      [45] = "Nethergarde Keep, Blasted Lands",
      [66] = "Chillwind Camp, Western Plaguelands",
      [67] = "Light's Hope Chapel, Eastern Plaguelands",
      [71] = "Morgan's Vigil, Burning Steppes",
      [74] = "Thorium Point, Searing Gorge",
      [3207] = "zzOLDRiverglades, Farholde Keep",
      [3276] = "Farholde Keep, Riverglades",
    }
    local allNodeSpecs = {
      { 4, 1, 2 }, { 5, 1, 3 }, { 6, 1, 4 }, { 7, 1, 5 },
      { 8, 1, 6 }, { 12, 1, 7 }, { 14, 1, 8 }, { 16, 1, 9 },
      { 19, 0, 10 }, { 43, 2, 11 }, { 45, 2, 12 }, { 66, 1, 13 },
      { 67, 2, 14 }, { 71, 2, 15 }, { 74, 2, 16 }, { 3207, 2, 17 },
      { 3276, 1, 18 }, { 2, 1, 1 },
    }
    local allNodes = {}
    for index, spec in ipairs(allNodeSpecs) do
      allNodes[index] = {
        nodeID = spec[1],
        name = names[spec[1]],
        state = spec[2],
        slotIndex = spec[3],
        position = { x = spec[1] == 19 and 0.55 or index / 20, y = 0.46 },
      }
    end
    local mapNodeIDs = {
      4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 16, 17, 18, 19, 20, 21, 43, 45,
      56, 66, 67, 68, 70, 71, 74, 75, 76, 84, 85, 86, 87, 3203, 3206, 3207,
      3276, 2,
    }
    local mapNodes = {}
    for index, nodeID in ipairs(mapNodeIDs) do
      mapNodes[index] = {
        nodeID = nodeID,
        name = names[nodeID] or ("Taxi node " .. tostring(nodeID)),
        position = { x = nodeID == 19 and 0.55 or index / 40, y = 0.46 },
        isUndiscovered = false,
      }
    end
    local taxiMaps = {
      [1463] = { mapNodes = mapNodes },
      [1414] = { mapNodes = mapNodes },
      [1415] = { mapNodes = mapNodes },
      [1434] = { mapNodes = mapNodes },
    }
    local game = fixtures.FakeWoWClient.new({
      mapPosition = { mapID = 1434, x = 0.3, y = 0.7, zone = "Stranglethorn Vale" },
      taxiMapID = 1463,
      taxiMasterNodes = allNodes,
      taxiMaps = taxiMaps,
    })
    local previousWow = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local currentNodes, queryError, destinations =
      ToDo.FlightPathKnowledge.ReadCurrentTaxiNodes()
    local profile = {
      nodes = { ["19"] = { status = "discovered", source = "taxiMap" } },
      continents = {
        ["1463"] = {
          masters = {
            ["19"] = {
              states = { ["19"] = 0 },
              nodes = {
                ["19"] = {
                  name = names[19],
                  locations = { { mapID = 1463, x = 0.55, y = 0.46 } },
                },
              },
            },
          },
        },
      },
    }
    local location, locationError =
      ToDo.FlightPathKnowledge.FindMapLocation(19, profile)
    ToDo.Ports.Set("wow", previousWow)

    Harness.assertNil(queryError)
    Harness.assertEqual(1, #currentNodes)
    Harness.assertEqual(19, currentNodes[1].nodeID)
    Harness.assertEqual(1463, currentNodes[1].mapID)
    Harness.assertEqual(10, currentNodes[1].slotIndex)
    Harness.assertEqual(68, #destinations)
    Harness.assertNil(locationError)
    Harness.assertEqual(1463, location.mapID)
    Harness.assertEqual(0.55, location.x)
    Harness.assertEqual(0.46, location.y)
    Harness.assertEqual(4, #game.taxiMapApiCalls)
    for index, mapID in ipairs({ 1463, 1414, 1415, 1434 }) do
      local allNodesCall = game.taxiMapApiCalls[index]
      Harness.assertEqual("C_TaxiMap.GetAllTaxiNodes", allNodesCall.api)
      Harness.assertEqual(mapID, allNodesCall.mapID)
    end
  end)

  Harness.test("MapWise navigation selects and pins the walking route", function()
    local selectedIndex
    local routeUI = {
      ShowRoute = function(self, index, userSelected)
        selectedIndex = index
        self.selectedIndex = index
        self.userSelected = userSelected
      end,
    }

    local selected, reason = ToDo.MapWiseNavigation.SelectWalkingRoute(routeUI)
    Harness.assertTrue(selected, reason)
    Harness.assertEqual(4, selectedIndex)
    Harness.assertEqual(4, routeUI.selectedIndex)
    Harness.assertTrue(routeUI.userSelected)
  end)

  Harness.test("quest opening uses the native quest details API", function()
    local openedQuestID
    player.QuestMapFrame_OpenToQuestDetails = function(questID)
      openedQuestID = questID
    end
    local opened, reason = ToDo.QuestOpening.Open(7005)
    Harness.assertTrue(opened, reason)
    Harness.assertEqual(7005, openedQuestID)
    player.QuestMapFrame_OpenToQuestDetails = nil
  end)

  Harness.test("quest opening falls back to selecting an active quest-log entry", function()
    local openedFrame, selectedIndex, refreshed
    local frame = {}
    player.C_QuestLog = {
      GetLogIndexForQuestID = function(questID)
        Harness.assertEqual(7006, questID)
        return 3
      end,
    }
    player.QuestLogFrame = frame
    player.ShowUIPanel = function(target) openedFrame = target end
    player.QuestLog_SetSelection = function(index) selectedIndex = index end
    player.QuestLog_Update = function() refreshed = true end

    local opened, reason = ToDo.QuestOpening.Open(7006)
    Harness.assertTrue(opened, reason)
    Harness.assertEqual(frame, openedFrame)
    Harness.assertEqual(3, selectedIndex)
    Harness.assertTrue(refreshed)

    player.C_QuestLog = nil
    player.QuestLogFrame = nil
    player.ShowUIPanel = nil
    player.QuestLog_SetSelection = nil
    player.QuestLog_Update = nil
  end)

  Harness.test("route order follows the supplied travel-time costs", function()
    local route, _, _, failure = routeOrdering.OrderStops(
      makeStops(),
      origin,
      planner,
      baseTravelTime,
      nil,
      true,
      true
    )
    Harness.assertNotNil(route, failure)
    Harness.assertEqual("First objective", route[1].questTitle)
    Harness.assertEqual("Second objective", route[2].questTitle)

    local refinedWalkingCost = function(from, to)
      if from == origin and to == first then return 20 end
      if from == origin and to == second then return 2 end
      return 5
    end
    route, _, _, failure = routeOrdering.OrderStops(
      makeStops(),
      origin,
      planner,
      baseTravelTime,
      refinedWalkingCost,
      true,
      true
    )
    Harness.assertNotNil(route, failure)
    Harness.assertEqual("Second objective", route[1].questTitle)
    Harness.assertEqual("First objective", route[2].questTitle)
  end)

  Harness.test("dungeon objectives stay after their separate entry task", function()
    local entrance = { c = 0, x = 50, y = 0, name = "dungeon entrance" }
    local objective = { c = 0, x = 60, y = 0, name = "inside dungeon" }
    local other = { c = 0, x = 70, y = 0, name = "other task" }
    local stops = {
      {
        kind = "objective",
        questTitle = "Dungeon quest",
        points = { objective },
        requiredStopKeys = { "dungeon-entry:drowned" },
      },
      { kind = "objective", questTitle = "Other task", points = { other } },
      {
        kind = "dungeonEntry",
        routeKey = "dungeon-entry:drowned",
        questTitle = "Dungeon quest",
        points = { entrance },
      },
    }
    local costs = {
      origin = { ["dungeon entrance"] = 10, ["inside dungeon"] = 1, ["other task"] = 20 },
      ["dungeon entrance"] = { ["inside dungeon"] = 15, ["other task"] = 10 },
      ["other task"] = { ["inside dungeon"] = 10, ["dungeon entrance"] = 1 },
      ["inside dungeon"] = { ["other task"] = 1, ["dungeon entrance"] = 1 },
    }
    local route, _, _, failure = routeOrdering.OrderStops(stops, origin, planner,
      function(from, to)
        return costs[from.name] and costs[from.name][to.name] or 50
      end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("dungeonEntry", route[1].kind)
    Harness.assertEqual("inside dungeon", route[2].point.name)
  end)

  Harness.test("tasks with missing prerequisites are reported without blocking unrelated tasks", function()
    local independent = { kind = "objective", routeKey = "independent" }
    local blockedRoot = {
      kind = "availableQuest",
      routeKey = "blocked-root",
      requiredStopKeys = { "missing-root" },
    }
    local blockedChild = {
      kind = "objective",
      routeKey = "blocked-child",
      requiredStopKeys = { "blocked-root" },
    }
    local validRoot = { kind = "availableQuest", routeKey = "valid-root" }
    local validChild = {
      kind = "objective",
      routeKey = "valid-child",
      requiredStopKeys = { "valid-root" },
    }

    local retained, blocked = routeOrdering.PruneBlockedPrerequisiteStops({
      independent, blockedRoot, blockedChild, validRoot, validChild,
    })

    Harness.assertEqual(3, #retained)
    Harness.assertEqual(2, #blocked)
    Harness.assertEqual(blockedRoot, blocked[1].stop)
    Harness.assertEqual("missing-root", blocked[1].missingKeys[1])
    Harness.assertEqual(blockedChild, blocked[2].stop)
    Harness.assertEqual("blocked-root", blocked[2].blockedKeys[1])
    Harness.assertEqual(validRoot, retained[2])
    Harness.assertEqual(validChild, retained[3])
  end)

  Harness.test("future quest hand-ins stay after every objective prerequisite", function()
    local objectiveOne = { c = 0, x = 10, y = 0, name = "objective one" }
    local objectiveTwo = { c = 0, x = 20, y = 0, name = "objective two" }
    local handIn = { c = 0, x = 1, y = 0, name = "hand-in" }
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "objective",
        routeKey = "quest-objective:7001:1:1",
        points = { objectiveOne },
      },
      {
        kind = "objective",
        routeKey = "quest-objective:7001:2:1",
        points = { objectiveTwo },
      },
      {
        kind = "turnin",
        questID = 7001,
        futureTurnIn = true,
        requiredStopKeys = {
          "quest-objective:7001:1:1",
          "quest-objective:7001:2:1",
        },
        points = { handIn },
      },
    }, { c = 0, x = 0, y = 0, name = "origin" }, planner, function(from, to)
      if to.name == "hand-in" then return 1 end
      return 10
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("objective one", route[1].point.name)
    Harness.assertEqual("objective two", route[2].point.name)
    Harness.assertTrue(route[3].futureTurnIn)
    Harness.assertEqual("hand-in", route[3].point.name)
  end)

  Harness.test("quest capacity is released only after a future hand-in's prerequisites", function()
    local origin = { c = 0, x = 0, y = 0, name = "origin" }
    local objective = { c = 0, x = 10, y = 0, name = "objective" }
    local handIn = { c = 0, x = 20, y = 0, name = "hand-in" }
    local available = { c = 0, x = 1, y = 0, name = "available quest" }
    local route, _, _, failure = routeOrdering.OrderStops({
      { kind = "availableQuest", points = { available } },
      {
        kind = "objective",
        routeKey = "quest-objective:7002:1:1",
        points = { objective },
      },
      {
        kind = "turnin",
        questID = 7002,
        futureTurnIn = true,
        requiredStopKeys = { "quest-objective:7002:1:1" },
        points = { handIn },
      },
    }, origin, planner, function(from, to)
      return math.abs(from.x - to.x)
    end, nil, true, true, ToDo.ActionState.MAX_QUEST_LOG_SIZE)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("objective", route[1].kind)
    Harness.assertEqual("turnin", route[2].kind)
    Harness.assertEqual("availableQuest", route[3].kind)
  end)

  Harness.test("unmapped dungeon objectives display immediately after their entry", function()
    local entry = {
      kind = "dungeonEntry",
      routeKey = "dungeon-entry:drowned",
      questTitle = "Dungeon quest",
    }
    local other = { kind = "objective", questTitle = "Other task" }
    local objective = {
      title = "Dungeon quest — Shady Saltseers",
      reason = "No in-dungeon coordinates are available.",
      task = {
        kind = "objective",
        questTitle = "Dungeon quest",
        objectiveText = "Collect Voodoo Infused Artifacts",
        afterRouteKey = entry.routeKey,
      },
    }
    local generalUnmapped = { title = "Unmapped task", reason = "No location." }
    local afterRouteKey, visibleGroups = routeOrdering.PartitionUnmappedRows({
      { title = "Quest objectives", items = { objective } },
      { title = "Other tasks", items = { generalUnmapped } },
    }, { entry, other })
    local displaySteps = routeOrdering.BuildDisplaySteps({ entry, other }, {}, afterRouteKey)

    Harness.assertEqual(3, #displaySteps)
    Harness.assertEqual("task", displaySteps[1].type)
    Harness.assertEqual(entry, displaySteps[1].task)
    Harness.assertEqual("unmappedTask", displaySteps[2].type)
    Harness.assertEqual(objective, displaySteps[2].item)
    Harness.assertEqual(1, displaySteps[2].stepIndex)
    Harness.assertEqual("task", displaySteps[3].type)
    Harness.assertEqual(other, displaySteps[3].task)
    Harness.assertEqual(1, #visibleGroups)
    Harness.assertEqual(generalUnmapped, visibleGroups[1].items[1])
  end)

  Harness.test("objective route selects the closest real point to the previous task", function()
    local previousPoint = { c = 0, x = 100, y = 0, name = "previous task" }
    local closestPoint = { c = 0, x = 120, y = 0, name = "closest objective point" }
    local fartherPoint = { c = 0, x = 300, y = 0, name = "farther objective point" }
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "objective",
        questTitle = "Previous task",
        points = { previousPoint },
      },
      {
        kind = "objective",
        questTitle = "Next task",
        points = { fartherPoint },
        routeCandidates = { fartherPoint, closestPoint },
      },
    }, origin, planner, function(from, to)
      if from.c ~= to.c then return 100000 end
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("Previous task", route[1].questTitle)
    Harness.assertEqual("Next task", route[2].questTitle)
    Harness.assertEqual(closestPoint, route[2].point)
  end)

  Harness.test("default route ordering uses local walking math with MapWise data only", function()
    local dataCalls = 0
    local restoreCatalog = setCatalogRouteData({ nodes = {}, flights = {}, ships = {} })
    local planner = {
      Data = function()
        dataCalls = dataCalls + 1
        error("route ordering must use cached MapWise route data")
      end,
    }
    ToDo.Ports.Set("mapwise", { RoutePlanner = planner })
    local route, _, travelTime, failure = routeOrdering.OrderStops({
      { kind = "objective", questTitle = "Near", points = {
        { c = 0, x = 70, y = 0, name = "near" },
      } },
      { kind = "objective", questTitle = "Far", points = {
        { c = 0, x = 140, y = 0, name = "far" },
      } },
    }, origin, planner, nil, nil, true, true)

    Harness.assertNotNil(route, failure)
    restoreCatalog()
    Harness.assertEqual(0, dataCalls)
    Harness.assertEqual("Near", route[1].questTitle)
    Harness.assertEqual("Far", route[2].questTitle)
    Harness.assertTrue(travelTime(origin, route[1].point) > 0)
  end)

  Harness.test("collected mount makes walking preferable to a slower flight", function()
    setDiscoveredFlightPaths({ 9801, 9802 })
    local data = {
      nodes = {
        [9801] = { c = 0, x = 0, y = 0, z = 1, n = "West flight master", f = "A" },
        [9802] = { c = 0, x = 800, y = 0, z = 2, n = "East flight master", f = "A" },
      },
      flights = {
        [9801] = { [9802] = { s = 80 } },
      },
      ships = {},
    }
    local dataCalls = 0
    local restoreCatalog = setCatalogRouteData(data)
    local characterCalls = 0
    local transitPlanner = {
      Data = function()
        dataCalls = dataCalls + 1
        error("route ordering must use cached MapWise route data")
      end,
      Character = function()
        characterCalls = characterCalls + 1
        error("route ordering must use persisted flight-path knowledge")
      end,
    }
    local game = ToDo.Ports.Get("wow")
    local previousMountJournal = game.C_MountJournal
    local destination = { c = 0, x = 800, y = 0, name = "East task" }
    ToDo.Ports.Set("mapwise", { RoutePlanner = transitPlanner })

    local function estimate()
      local route, _, travelTime, failure, _, travelPath = routeOrdering.OrderStops({
        { kind = "objective", questTitle = "East task", points = { destination } },
      }, origin, transitPlanner, nil, nil, true, true)
      Harness.assertNotNil(route, failure)
      return travelTime(origin, destination), travelPath(origin, destination)
    end

    local noMountOK, noMountTime, noMountPath = pcall(estimate)
    game.C_MountJournal = {
      GetMountIDs = function() return { 98001 } end,
      GetMountInfoByID = function(mountID)
        Harness.assertEqual(98001, mountID)
        return "Test Mount", 98001, 0, false, true, 1, false, false, nil, false, true
      end,
    }
    local mountOK, mountTime, mountPath = pcall(estimate)
    game.C_MountJournal = previousMountJournal

    Harness.assertTrue(noMountOK, tostring(noMountTime))
    Harness.assertTrue(mountOK, tostring(mountTime))
    Harness.assertEqual(1, #noMountPath,
      "without a mount, the flight should beat unmounted walking")
    Harness.assertEqual("flight", noMountPath[1].k)
    Harness.assertEqual(0, #mountPath,
      "with a collected mount, walking should beat the flight")
    Harness.assertTrue(mountTime < noMountTime)
    restoreCatalog()
    Harness.assertEqual(0, dataCalls)
    Harness.assertEqual(0, characterCalls)
  end)

  Harness.test("local transit graph supplies flight legs and removes them after arrival", function()
    setDiscoveredFlightPaths({ 101, 102 })
    local data = {
      nodes = {
        [101] = { c = 0, x = 100, y = 0, z = 1, n = "West flight master", f = "A" },
        [102] = { c = 0, x = 10000, y = 0, z = 2, n = "East flight master", f = "A" },
      },
      flights = {
        [101] = { [102] = { s = 40 } },
      },
      ships = {},
    }
    local dataCalls = 0
    local restoreCatalog = setCatalogRouteData(data)
    local characterCalls = 0
    local transitPlanner = {
      Data = function()
        dataCalls = dataCalls + 1
        error("route ordering must use cached MapWise route data")
      end,
      Character = function()
        characterCalls = characterCalls + 1
        error("route ordering must use persisted flight-path knowledge")
      end,
    }
    ToDo.Ports.Set("mapwise", { RoutePlanner = transitPlanner })
    local destination = { c = 0, x = 10100, y = 0, name = "East task" }
    local route, _, travelTime, failure, _, travelPath = routeOrdering.OrderStops({
      { kind = "objective", questTitle = "East task", points = { destination } },
    }, origin, transitPlanner, nil, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertTrue(travelTime(origin, destination) < 100)
    local flightLegs = travelPath(origin, destination)
    Harness.assertEqual(1, #flightLegs)
    Harness.assertEqual("flight", flightLegs[1].k)
    Harness.assertEqual(101, flightLegs[1].fromTaxi)
    Harness.assertEqual(102, flightLegs[1].toTaxi)
    Harness.assertEqual(50, flightLegs[1].s)
    Harness.assertEqual(40, flightLegs[1].ride)
    restoreCatalog()
    Harness.assertEqual(0, dataCalls)
    Harness.assertEqual(0, characterCalls)

    local travelPathCalls = 0
    routeOrdering.TravelPath = function(from, to)
      travelPathCalls = travelPathCalls + 1
      return travelPath(from, to)
    end
    routeOrdering.TravelLegCache = nil
    local routeStops = {
      { kind = "objective", point = data.nodes[101] },
      { kind = "objective", point = destination },
    }
    local rowsByStep, rowCount =
      routeOrdering.GetTravelLegsForStops(origin, routeStops, 1)
    Harness.assertEqual(1, rowCount)
    Harness.assertEqual(0, #(rowsByStep[1] or {}))
    Harness.assertEqual(1, #rowsByStep[2])
    local displaySteps = routeOrdering.BuildDisplaySteps(routeStops, rowsByStep)
    Harness.assertEqual(3, #displaySteps)
    Harness.assertEqual("task", displaySteps[1].type)
    Harness.assertEqual("travel", displaySteps[2].type)
    Harness.assertEqual(2, displaySteps[2].stepIndex)
    Harness.assertEqual("flight", displaySteps[2].leg.k)
    Harness.assertEqual("task", displaySteps[3].type)

    local callsAfterFirstDisplay = travelPathCalls
    rowsByStep = routeOrdering.GetTravelLegsForStops(origin, routeStops, 1)
    Harness.assertEqual(callsAfterFirstDisplay, travelPathCalls,
      "re-rendering an unchanged route should reuse computed travel legs")

    rowsByStep, rowCount =
      routeOrdering.GetTravelLegsForStops(data.nodes[102], { routeStops[2] }, 1)
    Harness.assertEqual(0, rowCount)
    Harness.assertEqual(0, #routeOrdering.GetTravelLegs(data.nodes[102], destination),
      "the travel task should disappear once the player reaches the flight destination")
    routeOrdering.TravelPath = nil
    routeOrdering.TravelLegCache = nil

    local landedLegs = travelPath(data.nodes[102], destination)
    Harness.assertEqual(0, #landedLegs)
  end)

  Harness.test("task edges are materialized with travel costs and legs", function()
    local originalPath = routeOrdering.TravelPath
    local originalCache = routeOrdering.TravelLegCache
    local first = { c = 0, x = 10, y = 0 }
    local second = { c = 0, x = 20, y = 0 }
    local third = { c = 0, x = 30, y = 0 }
    local bindPoint = { c = 0, x = 100, y = 0 }
    routeOrdering.TravelPath = function(from, to)
      return { { k = "flight", a = from, b = to } }
    end
    routeOrdering.TravelLegCache = nil

    local edges = routeOrdering.BuildTaskEdges({
      { point = first },
      { point = second },
      { point = third, hearthstoneBefore = true },
    }, function(from, to)
      return math.abs(to.x - from.x)
    end, bindPoint)

    Harness.assertNil(edges[1])
    Harness.assertEqual(first, edges[2].from)
    Harness.assertEqual(second, edges[2].to)
    Harness.assertEqual(10, edges[2].seconds)
    Harness.assertEqual("flight", edges[2].legs[1].k)
    Harness.assertEqual(bindPoint, edges[3].from)
    Harness.assertEqual(70, edges[3].seconds)
    Harness.assertTrue(edges[3].hearthstone)

    routeOrdering.TravelPath = originalPath
    routeOrdering.TravelLegCache = originalCache
    routeOrdering.TaskEdges = nil
  end)

  Harness.test("book turn-in has no forced dependency on future pickups", function()
    local pickupPoint = { c = 0, x = 1000, y = 0, name = "book pickup" }
    local librarianPoint = { c = 0, x = 1, y = 0, name = "librarian" }
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "bookTurnIn",
        questTitle = "Turn in books",
        points = { librarianPoint },
        bookTasks = { { itemID = 6010 } },
      },
      {
        kind = "bookPickup",
        questTitle = "Pick up book",
        points = { pickupPoint },
        bookItemID = 6010,
      },
    }, origin, planner, function(from, to)
      if from == origin and to == librarianPoint then return 1 end
      if from == origin and to == pickupPoint then return 10 end
      return 1
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("bookTurnIn", route[1].kind)
    Harness.assertEqual("bookPickup", route[2].kind)
  end)

  Harness.test("quest pickups respect log capacity and route turn-ins first", function()
    local activeQuests = {}
    for questID = 1, 40 do activeQuests[questID] = true end
    local fullClient = fixtures.FakeWoWClient.new({ quests = activeQuests })
    ToDo.Ports.Set("wow", fullClient)
    local pickup = { c = 0, x = 1, y = 0, name = "quest pickup" }
    local turnIn = { c = 0, x = 10, y = 0, name = "quest turn-in" }
    local route, _, _, failure, _, _, deferred = routeOrdering.OrderStops({
      { kind = "availableQuest", questID = 41, questTitle = "New quest", points = { pickup } },
      { kind = "turnin", questID = 1, questTitle = "Completed quest", points = { turnIn } },
    }, origin, planner, function(from, to)
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertEqual("availableQuest", route[2].kind)
    Harness.assertEqual(0, #deferred)
    fullClient:TurnInQuest(1)
    fullClient:AcceptQuest(41)
    Harness.assertEqual(40, ToDo.RouteEventPolicy.ReadQuestLogEntryCount(fullClient))
  end)

  Harness.test("multiple pickups are deferred until enough turn-ins free slots", function()
    local activeQuests = {}
    for questID = 1, 40 do activeQuests[questID] = true end
    local fullClient = fixtures.FakeWoWClient.new({ quests = activeQuests })
    ToDo.Ports.Set("wow", fullClient)
    local stops = {
      { kind = "availableQuest", questID = 41, questTitle = "Pickup one",
        points = { { c = 0, x = 1, y = 0 } } },
      { kind = "availableQuest", questID = 42, questTitle = "Pickup two",
        points = { { c = 0, x = 2, y = 0 } } },
      { kind = "availableQuest", questID = 43, questTitle = "Pickup three",
        points = { { c = 0, x = 3, y = 0 } } },
      { kind = "turnin", questID = 1, questTitle = "Turn-in one",
        points = { { c = 0, x = 10, y = 0 } } },
      { kind = "turnin", questID = 2, questTitle = "Turn-in two",
        points = { { c = 0, x = 20, y = 0 } } },
    }
    local route, _, _, failure, _, _, deferred = routeOrdering.OrderStops(
      stops, origin, planner, function(from, to)
        return math.abs(from.x - to.x)
      end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual(4, #route)
    Harness.assertEqual(1, #deferred)
    Harness.assertEqual("availableQuest", deferred[1].kind)
    local projectedCount, pickupCount, turnInCount = 40, 0, 0
    for _, stop in ipairs(route) do
      if stop.kind == "availableQuest" then
        Harness.assertTrue(projectedCount < 40,
          "the route must not accept a quest into a full log")
        projectedCount = projectedCount + 1
        pickupCount = pickupCount + 1
      elseif stop.kind == "turnin" then
        projectedCount = math.max(0, projectedCount - 1)
        turnInCount = turnInCount + 1
      end
    end
    Harness.assertEqual(2, pickupCount)
    Harness.assertEqual(2, turnInCount)
  end)

  Harness.test("a full quest log defers pickups when no turn-in is available", function()
    local activeQuests = {}
    for questID = 1, 40 do activeQuests[questID] = true end
    ToDo.Ports.Set("wow", fixtures.FakeWoWClient.new({ quests = activeQuests }))
    local route, _, _, failure, _, _, deferred = routeOrdering.OrderStops({
      { kind = "availableQuest", questID = 41, questTitle = "Blocked quest",
        points = { { c = 0, x = 10, y = 0 } } },
    }, origin, planner, function(from, to)
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual(0, #route)
    Harness.assertEqual(1, #deferred)
    Harness.assertEqual("Blocked quest", deferred[1].questTitle)
  end)

  Harness.test("a deferred pickup also defers its projected quest stages", function()
    local activeQuests = {}
    for questID = 1, 40 do activeQuests[questID] = true end
    ToDo.Ports.Set("wow", fixtures.FakeWoWClient.new({ quests = activeQuests }))
    local route, _, _, failure, _, _, deferred = routeOrdering.OrderStops({
      {
        kind = "availableQuest",
        questID = 41,
        questTitle = "Blocked quest",
        routeKey = "quest-accept:41",
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "objective",
        questID = 41,
        futureUntilAccepted = true,
        futureQuestStage = true,
        plannedForAvailableQuestID = 41,
        routeKey = "quest-objective:41:goal:1:1",
        requiredStopKeys = { "quest-accept:41" },
        points = { { c = 0, x = 20, y = 0 } },
      },
      {
        kind = "turnin",
        questID = 41,
        futureUntilAccepted = true,
        futureQuestStage = true,
        plannedForAvailableQuestID = 41,
        futureTurnIn = true,
        routeKey = "quest-turnin:41",
        requiredStopKeys = {
          "quest-objective:41:goal:1:1",
          "quest-accept:41",
        },
        points = { { c = 0, x = 30, y = 0 } },
      },
      {
        kind = "objective",
        questID = 99,
        points = { { c = 0, x = 40, y = 0 } },
      },
    }, origin, planner, function(from, to)
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual(1, #route)
    Harness.assertEqual(99, route[1].questID)
    Harness.assertEqual(1, #deferred)
    Harness.assertEqual(41, deferred[1].questID)
  end)

  Harness.test("a planned book hand-in follows its pickup task", function()
    local pickupKey = "book-pickup:1234"
    local turnInKey = "book-turn-in:1234"
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "bookPickup",
        bookItemID = 1234,
        routeKey = pickupKey,
        followupStopKeys = { turnInKey },
        points = { { c = 0, x = 200, y = 0 } },
      },
      {
        kind = "bookTurnIn",
        bookItemID = 1234,
        routeKey = turnInKey,
        requiredStopKeys = { pickupKey },
        futureBookTurnIn = true,
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "objective",
        questID = 9001,
        points = { { c = 0, x = 20, y = 0 } },
      },
    }, origin, planner, function(from, to)
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    local pickupIndex, turnInIndex
    for index, stop in ipairs(route) do
      if stop.routeKey == pickupKey then pickupIndex = index end
      if stop.routeKey == turnInKey then turnInIndex = index end
    end
    Harness.assertNotNil(pickupIndex)
    Harness.assertNotNil(turnInIndex)
    Harness.assertTrue(pickupIndex < turnInIndex)
  end)

  Harness.test("quest XP is projected without an XP-per-time route objective", function()
    local projection = ToDo.QuestXPProjection
    Harness.assertEqual("travelTime", ToDo.RouteObjective.Normalize(nil))
    Harness.assertEqual(320, projection.AdjustReward(315, 40, 40, 60),
      "Questie rounds the level-adjusted reward before applying bonuses")
    Harness.assertEqual(0, projection.AdjustReward(1000, 60, 60, 60),
      "quests stop granting XP at the player level cap")
    local oldQuestie = ToDo.Ports.Get("questie")
    local questXPModule = {
      GetQuestLogRewardXP = function() return 352 end,
    }
    ToDo.Ports.Set("questie", {
      ImportModule = function(_, name)
        return name == "QuestXP" and questXPModule or nil
      end,
    })
    local xpMultiplier = projection.QuestieMultiplier(8000, 315, 40, 40, 60)
    Harness.assertTrue(math.abs(xpMultiplier - 1.1) < 0.0001)
    ToDo.Ports.Set("questie", oldQuestie)
    local xpState = projection.CreateState(30, 40000, 47400, 60)
    Harness.assertNotNil(xpState)
    local clientState = projection.FromClient({
      UnitLevel = function() return 30 end,
      UnitXP = function() return 40000 end,
      UnitXPMax = function() return 47400 end,
      GetMaxPlayerLevel = function() return 60 end,
    })
    Harness.assertEqual(30, clientState.level)
    local unsupportedState, unsupportedReason = projection.FromClient({
      UnitLevel = function() return 30 end,
      UnitXP = function() return 40000 end,
      UnitXPMax = function() return 50000 end,
      GetMaxPlayerLevel = function() return 60 end,
    })
    Harness.assertNil(unsupportedState)
    Harness.assertStringContains(unsupportedReason, "does not match")

    local lowQuest = {
      kind = "turnin",
      questID = 8001,
      questTitle = "Lower-level turn-in",
      questXPBase = 5000,
      questXPLevel = 25,
      questXPMultiplier = 1,
      points = { { c = 0, x = 1.05, y = 0 } },
    }
    local highQuest = {
      kind = "turnin",
      questID = 8002,
      questTitle = "Higher-level turn-in",
      questXPBase = 10000,
      questXPLevel = 30,
      questXPMultiplier = 1,
      points = { { c = 0, x = 1, y = 0 } },
    }
    local lowerFirstXP, lowerFirstState, lowerFirstRewards =
      projection.ProjectRoute({ lowQuest, highQuest }, xpState)
    local higherFirstXP, _, higherFirstRewards =
      projection.ProjectRoute({ highQuest, lowQuest }, xpState)
    Harness.assertEqual(15000, lowerFirstXP)
    Harness.assertEqual(5000, lowerFirstRewards[lowQuest].reward)
    Harness.assertEqual(14000, higherFirstXP)
    Harness.assertEqual(4000, higherFirstRewards[lowQuest].reward,
      "the later low-level quest loses XP after the projected level-up")
    Harness.assertEqual(31, lowerFirstState.level)

    local countFallbackStop = {}
    ToDo.QuestObjectiveProgress.ApplyTaskMetadata(countFallbackStop,
      { kind = "npc", count = 4 }, { Type = "monster" },
      { kind = "monster", numFulfilled = 1 })
    Harness.assertEqual("kill", countFallbackStop.objectiveTaskType)
    Harness.assertEqual(4, countFallbackStop.objectiveRequired,
      "Questie goal counts fill missing live objective totals")
    Harness.assertEqual(1, countFallbackStop.objectiveCurrent)
    Harness.assertTrue(countFallbackStop.objectiveCurrentKnown)

    local activitySeconds, approximateActivityCount =
      projection.EstimateTaskSeconds({
        {
          kind = "objective",
          objectiveTaskType = "kill",
          objectiveCurrent = 2,
          objectiveCurrentKnown = true,
          objectiveRequired = 5,
        },
        {
          kind = "objective",
          objectiveTaskType = "collect",
          objectiveCurrent = 4,
          objectiveCurrentKnown = true,
          objectiveRequired = 10,
        },
      })
    Harness.assertEqual(9 * 60, activitySeconds,
      "activity time uses remaining kill and item counts")
    Harness.assertEqual(0, approximateActivityCount)

    local dungeonSeconds = projection.EstimateTaskSeconds({
      { kind = "dungeonEntry", routeKey = "dungeon-entry:test" },
      { kind = "dungeonEntry", routeKey = "dungeon-entry:test" },
      {
        kind = "objective",
        objectiveTaskType = "kill",
        objectiveRequired = 20,
        objectiveCurrent = 3,
        objectiveCurrentKnown = true,
        requiredStopKeys = { "dungeon-entry:test" },
      },
      { kind = "objective", objectiveTaskType = "collect" },
    })
    Harness.assertEqual(21 * 60, dungeonSeconds,
      "dungeon objectives are covered by one 20-minute dungeon estimate")

    local fallbackSeconds, fallbackCount = projection.EstimateTaskSeconds({
      { kind = "objective", objectiveTaskType = "kill" },
    })
    Harness.assertEqual(60, fallbackSeconds)
    Harness.assertEqual(1, fallbackCount,
      "an unknown objective count uses a flagged one-minute fallback")

    local function routeTime(from, to)
      if from == origin and to == highQuest.points[1] then return 1 end
      if from == origin and to == lowQuest.points[1] then return 1.05 end
      return 0.1
    end
    local travelRoute, _, _, travelError = routeOrdering.OrderStops({
      lowQuest, highQuest,
    }, origin, planner, routeTime, nil, true, true)
    Harness.assertNotNil(travelRoute, travelError)
    Harness.assertEqual("Higher-level turn-in", travelRoute[1].questTitle,
      "the default objective keeps the shortest estimated travel order")

    local xpRoute, _, _, xpError = routeOrdering.OrderStops({
      lowQuest, highQuest,
    }, origin, planner, routeTime, nil, true, true, nil,
    "travelTime", xpState)
    Harness.assertNotNil(xpRoute, xpError)
    Harness.assertEqual("Higher-level turn-in", xpRoute[1].questTitle)
    Harness.assertEqual(14000, xpRoute.projectedQuestXP)
    Harness.assertEqual(31, xpRoute.projectedPlayerLevelAfter)
    Harness.assertStringContains(
      xpRoute[1].details[1], "10000 XP at player level 30")
    for _, step in ipairs(xpRoute) do
      Harness.assertNotNil(step.estimatedTravelSeconds)
      Harness.assertNotNil(step.estimatedTaskSeconds)
      Harness.assertEqual(step.estimatedTravelSeconds + step.estimatedTaskSeconds,
        step.estimatedTotalSeconds)
    end
    Harness.assertEqual(
      "Estimated time: 2.0 min total (1.5 min travel + 0.5 min activity); estimated XP: 123.",
      routeOrdering.TaskEstimateDescription({
        estimatedTravelSeconds = 90,
        estimatedTaskSeconds = 30,
        estimatedTotalSeconds = 120,
        projectedXP = 123,
      }))
    Harness.assertStringContains(
      routeOrdering.TaskEstimateDescription({
        estimatedTravelSeconds = 60,
        estimatedTaskSeconds = 0,
        estimatedTotalSeconds = 60,
      }),
      "XP estimate unavailable")
    Harness.assertTrue(xpRoute.xpPerEstimatedHour > 0)

    local activityStop = {
      kind = "objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 100,
      points = { { c = 0, x = 0, y = 0 } },
    }
    local function taskAwareTravelTime(from, to)
      if from.x == to.x and from.y == to.y then return 0 end
      if from.x == 0 and to.x == highQuest.points[1].x then return 1 end
      if from.x == 0 and to.x == lowQuest.points[1].x then return 1.05 end
      return 0.1
    end
    local taskAwareRoute, _, _, taskAwareError = routeOrdering.OrderStops({
      lowQuest, highQuest, activityStop,
    }, origin, planner, taskAwareTravelTime, nil, true, true, nil,
    "travelTime", xpState)
    Harness.assertNotNil(taskAwareRoute, taskAwareError)
    local firstTurnIn
    for _, step in ipairs(taskAwareRoute) do
      if step.kind == "turnin" then
        firstTurnIn = step
        break
      end
    end
    Harness.assertEqual("Higher-level turn-in", firstTurnIn.questTitle)
    Harness.assertEqual(100 * 60, taskAwareRoute.estimatedTaskSeconds)

    local missingXPRoute, _, _, missingXPError = routeOrdering.OrderStops({
      {
        kind = "turnin",
        questTitle = "Missing XP record",
        points = { { c = 0, x = 1, y = 0 } },
      },
    }, origin, planner, routeTime, nil, true, true, nil,
    "travelTime", xpState)
    Harness.assertNotNil(missingXPRoute, missingXPError)
  end)

  Harness.test("shortest-time ordering is independent of XP rewards", function()
    local projection = ToDo.QuestXPProjection
    local xpState = projection.CreateState(30, 47000, 47400, 60)
    local objective = {
      kind = "objective",
      questTitle = "Nearby kill objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 3,
      mobXPTargets = { { npcID = 503, minLevel = 30, maxLevel = 30 } },
      points = { { c = 0, x = 1, y = 0 } },
    }
    local turnIn = {
      kind = "turnin",
      questTitle = "Already completed quest",
      questXPBase = 5000,
      questXPLevel = 25,
      questXPMultiplier = 1,
      points = { { c = 0, x = 2, y = 0 } },
    }
    local objectiveFirstXP, _, objectiveFirstRewards =
      projection.ProjectRoute({ objective, turnIn }, xpState)
    local turnInFirstXP, _, turnInFirstRewards =
      projection.ProjectRoute({ turnIn, objective }, xpState)

    Harness.assertEqual(4585, objectiveFirstXP)
    Harness.assertEqual(4000, objectiveFirstRewards[turnIn].reward,
      "the quest reward is lower after the objective levels the player")
    Harness.assertEqual(5537, turnInFirstXP)
    Harness.assertEqual(5000, turnInFirstRewards[turnIn].reward,
      "handing in the completed quest first preserves its current-level reward")

    local function travelTime(from, to)
      return math.abs(from.x - to.x)
    end
    local shortestRoute, _, _, shortestError = routeOrdering.OrderStops({
      objective, turnIn,
    }, origin, planner, travelTime, nil, true, true, nil, "travelTime", xpState)
    Harness.assertNotNil(shortestRoute, shortestError)
    Harness.assertEqual("Nearby kill objective", shortestRoute[1].questTitle,
      "shortest-travel mode intentionally chooses the nearer objective")

    local xpRoute, _, _, xpError = routeOrdering.OrderStops({
      objective, turnIn,
    }, origin, planner, travelTime, nil, true, true, nil,
    "travelTime", xpState)
    Harness.assertNotNil(xpRoute, xpError)
    Harness.assertEqual("Nearby kill objective", xpRoute[1].questTitle)
    Harness.assertEqual(4585, xpRoute.projectedRouteXP)
    Harness.assertEqual(4000, xpRoute.projectedQuestXP)
    Harness.assertEqual(585, xpRoute.projectedMobXP)
  end)

  Harness.test("route order does not maximize XP per estimated hour", function()
    local xpState = ToDo.QuestXPProjection.CreateState(30, 47000, 47400, 60)
    local firstObjective = {
      kind = "objective",
      questTitle = "First nearby objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPTargets = { { npcID = 503, minLevel = 30, maxLevel = 30 } },
      points = { { c = 0, x = 1, y = 0 } },
    }
    local secondObjective = {
      kind = "objective",
      questTitle = "Second nearby objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPTargets = { { npcID = 504, minLevel = 30, maxLevel = 30 } },
      points = { { c = 0, x = 2, y = 0 } },
    }
    local turnIn = {
      kind = "turnin",
      questTitle = "Completed lower-level quest",
      questXPBase = 5000,
      questXPLevel = 25,
      questXPMultiplier = 1,
      points = { { c = 0, x = 3, y = 0 } },
    }
    local function travelTime(from, to)
      return math.abs(from.x - to.x)
    end
    local objectiveFirstXP = ToDo.QuestXPProjection.ProjectRoute({
      firstObjective, secondObjective, turnIn,
    }, xpState)
    local turnInFirstXP = ToDo.QuestXPProjection.ProjectRoute({
      turnIn, secondObjective, firstObjective,
    }, xpState)
    local splitObjectivesXP = ToDo.QuestXPProjection.ProjectRoute({
      firstObjective, turnIn, secondObjective,
    }, xpState)
    Harness.assertEqual(4764, objectiveFirstXP)
    Harness.assertEqual(5716, turnInFirstXP)
    Harness.assertEqual(5748, splitObjectivesXP,
      "one objective can be completed first if its XP does not yet trigger a level-up")
    local route, _, _, routeError = routeOrdering.OrderStops({
      firstObjective, secondObjective, turnIn,
    }, origin, planner, travelTime, nil, true, true, nil,
    "travelTime", xpState)

    Harness.assertNotNil(route, routeError)
    Harness.assertEqual("First nearby objective", route[1].questTitle)
    Harness.assertEqual("Second nearby objective", route[2].questTitle)
    Harness.assertEqual("Completed lower-level quest", route[3].questTitle)
    Harness.assertEqual(4764, route.projectedRouteXP)
  end)

  Harness.test("mob XP estimates objective kills and item farming before turn-ins", function()
    local projection = ToDo.QuestXPProjection
    local npcIDs = ToDo.QuestObjectiveProgress.MobTargetIDs(
      { kind = "npc", id = 503 },
      { RootId = 503, IdList = { 503, 504 } })
    Harness.assertEqual(2, #npcIDs)
    Harness.assertEqual(503, npcIDs[1])
    Harness.assertEqual(504, npcIDs[2])
    Harness.assertEqual(195, projection.MobKillXP(30, 30))
    Harness.assertEqual(158, projection.MobKillXP(21, 20))
    Harness.assertEqual(110, projection.MobKillXP(18, 20))
    Harness.assertEqual(0, projection.MobKillXP(13, 20),
      "gray-level mobs award no XP")

    local xpState = projection.CreateState(30, 47100, 47400, 60)
    local killStop = {
      kind = "objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPTargets = { { npcID = 503, minLevel = 30, maxLevel = 30 } },
    }
    local turnIn = {
      kind = "turnin",
      questTitle = "Follow-up turn-in",
      questXPBase = 500,
      questXPLevel = 25,
      questXPMultiplier = 1,
    }
    local totalXP, finalState, byStop =
      projection.ProjectRoute({ killStop, turnIn }, xpState)
    Harness.assertEqual(790, totalXP)
    Harness.assertEqual(390, byStop[killStop].reward)
    Harness.assertEqual(31, byStop[killStop].levelAfter)
    Harness.assertEqual(31, byStop[turnIn].level,
      "mob XP level-ups affect the following quest reward")
    Harness.assertEqual(400, byStop[turnIn].reward)
    Harness.assertEqual(31, finalState.level)

    local collectStop = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPRequireTargetID = true,
      mobXPTargets = {
        { npcID = 601, minLevel = 30, maxLevel = 30, dropRatePercent = 25 },
      },
      point = { recordID = 601 },
    }
    local collectionXP, _, collectionByStop =
      projection.ProjectRoute({ collectStop }, projection.CreateState(30, 40000, 47400, 60))
    Harness.assertEqual(1560, collectionXP)
    Harness.assertEqual(8, collectionByStop[collectStop].kills,
      "two items at a 25% drop rate require eight expected mob kills")
    local collectionSeconds =
      projection.EstimateTaskSeconds({ collectStop })
    Harness.assertEqual(8 * 60, collectionSeconds,
      "known item drop rates also scale the farming-time estimate")

    local unknownRateStop = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPRequireTargetID = true,
      mobXPTargets = { { npcID = 601, minLevel = 30, maxLevel = 30 } },
      point = { recordID = 601 },
    }
    local unknownRateXP, _, unknownRateByStop =
      projection.ProjectRoute({ unknownRateStop }, xpState)
    Harness.assertEqual(0, unknownRateXP)
    Harness.assertNil(unknownRateByStop[unknownRateStop],
      "item objectives without a known drop rate do not claim kill XP")
    local cappedStop = {
      kind = "objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 1,
      mobXPTargets = { { npcID = 60, minLevel = 60, maxLevel = 60 } },
    }
    local cappedXP, cappedState, cappedByStop =
      projection.ProjectRoute({ cappedStop }, projection.CreateState(60, 0, nil, 60))
    Harness.assertEqual(0, cappedXP)
    Harness.assertEqual(60, cappedState.level)
    Harness.assertEqual(0, cappedByStop[cappedStop].reward,
      "mob kills do not award XP at the player level cap")

    local purchasedItemStop = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPRequireTargetID = true,
      mobXPTargets = {
        { npcID = 601, minLevel = 30, maxLevel = 30, dropRatePercent = 25 },
      },
      point = { c = 0, x = 10, y = 10 },
    }
    local purchasedItemXP = projection.ProjectRoute({ purchasedItemStop }, xpState)
    Harness.assertEqual(0, purchasedItemXP,
      "auction-house or craft locations do not accrue mob XP")

    local objectiveOnlyRoute, _, _, routeError = routeOrdering.OrderStops({
      {
        kind = "objective",
        objectiveTaskType = "kill",
        objectiveCurrent = 0,
        objectiveCurrentKnown = true,
        objectiveRequired = 2,
        mobXPTargets = { { npcID = 503, minLevel = 30, maxLevel = 30 } },
        points = { { c = 0, x = 1, y = 0 } },
      },
    }, origin, planner, function(from, to) return math.abs(from.x - to.x) end,
    nil, true, true, nil, "travelTime", xpState)
    Harness.assertNotNil(objectiveOnlyRoute, routeError)
    Harness.assertEqual(390, objectiveOnlyRoute.projectedRouteXP,
      "objective-only routes still project and score mob XP")
    Harness.assertEqual(390, objectiveOnlyRoute.projectedMobXP)
    Harness.assertEqual(0, objectiveOnlyRoute.projectedQuestXP)
    local mobXPDetailFound = false
    for _, detail in ipairs(objectiveOnlyRoute[1].details or {}) do
      if detail:find("Estimated mob XP: 390 XP", 1, true) then
        mobXPDetailFound = true
        break
      end
    end
    Harness.assertTrue(mobXPDetailFound)
  end)

  Harness.test("route optimization yields between bounded work slices", function()
    local clockClient = ToDo.Ports.Get("wow")
    local originalClock = clockClient.NowMilliseconds
    local elapsed = 0
    clockClient.NowMilliseconds = function()
      elapsed = elapsed + 5
      return elapsed
    end
    local stops = {}
    for index = 1, 5 do
      stops[index] = {
        kind = "objective",
        points = { { c = 0, x = index * 10, y = 0 } },
      }
    end
    local worker = coroutine.create(function()
      return routeOrdering.OrderStops(stops, origin, planner,
        function(from, to) return math.abs(from.x - to.x) end,
        nil, false, true)
    end)
    local yields = 0
    while coroutine.status(worker) ~= "dead" do
      local resumed, result = coroutine.resume(worker)
      if not resumed then
        clockClient.NowMilliseconds = originalClock
        error(result)
      end
      if coroutine.status(worker) ~= "dead" then
        yields = yields + 1
        if yields > 200 then
          clockClient.NowMilliseconds = originalClock
          error("route optimizer yielded excessively")
        end
      end
    end
    clockClient.NowMilliseconds = originalClock
    Harness.assertTrue(yields > 1,
      "optimization must yield after route setup, not only before it")
  end)

  Harness.test("no-location skill targets preserve the current route position", function()
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "skillTarget",
        questTitle = "Get Cooking to 150",
        noLocation = true,
      },
      {
        kind = "objective",
        questTitle = "Nearby objective",
        points = { { c = 0, x = 5, y = 0 } },
      },
    }, origin, planner, function(from, to)
      if type(from) ~= "table" or type(to) ~= "table" then
        error("travel-time calculations require two world points")
      end
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("skillTarget", route[1].kind)
    Harness.assertEqual(0, route[1].point.x)
    Harness.assertEqual(0, route[1].point.y)
    Harness.assertEqual("Nearby objective", route[2].questTitle)
  end)

end
