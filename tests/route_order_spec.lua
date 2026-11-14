return function(Harness, fixtures, loadAddonChunk)
  local ToDo = {}
  local player = fixtures.FakeWoWClient.new()
  local function load(fileName)
    return loadAddonChunk(fileName, ToDo)
  end
  for _, fileName in ipairs({
    "IntegrationPorts.lua",
    "QuestSelection.lua",
    "RouteEventPolicy.lua",
    "RouteBuildLifecycle.lua",
    "RouteRefreshCoordinator.lua",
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
  if type(routeOrdering) ~= "table" or type(routeOrdering.OrderStops) ~= "function" then
    Harness.test("route optimizer exposes a testable ordering function", function()
      error("EXPECTED RED: FlowUpPlanner must expose its route-ordering core.", 0)
    end)
    return
  end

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

  Harness.test("opening a flight master records the current node as discovered", function()
    player.Enum = {
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    player.C_TaxiMap = {
      GetAllTaxiNodes = function(mapID)
        if mapID == 1414 then
          return { { nodeID = 9001, name = "Visited master", state = 0 } }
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
    game.C_TaxiMap = {
      GetAllTaxiNodes = function() return {} end,
      GetTaxiNodesForMap = function() return {} end,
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
  end)

  Harness.test("native discovered status clears stale Booty Bay taxi-map knowledge", function()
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
    game.C_TaxiMap = {
      GetTaxiNodesForMap = function(mapID)
        if mapID ~= 1434 then return {} end
        return {
          { nodeID = 18, name = "Booty Bay, Stranglethorn", faction = "H", isUndiscovered = true },
          { nodeID = 19, name = "Booty Bay, Stranglethorn", faction = "A", isUndiscovered = false },
        }
      end,
      GetAllTaxiNodes = function(mapID)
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
      GetTaxiNodesForMap = function(mapID)
        if mapID == 1434 then
          return {
            { nodeID = 19, name = "Booty Bay, Stranglethorn", isUndiscovered = true },
            { nodeID = 22, name = "Rebel Camp, Stranglethorn", isUndiscovered = false },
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
    Harness.assertStringContains(log, "api=C_TaxiMap.GetTaxiNodesForMap")
    Harness.assertStringContains(log, "resultIDs=19,22")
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
    local diagnostics, loadedAddonName = {}, nil
    _G.Vector2DMixin = nil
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
    ToDo.LogDiagnostic = function(source, message)
      diagnostics[#diagnostics + 1] = source .. " " .. message
      return true
    end

    local ok, mixinAvailable = pcall(
      ToDo.FlightPathKnowledge.EnsureSharedMapVectors, game)

    ToDo.LogDiagnostic = originalDiagnostic
    _G.Vector2DMixin, _G.LoadAddOn = previousVectorMixin, previousLoadAddOn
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

  Harness.test("default route ordering uses local walking math with MapWise data only", function()
    local planner = {
      Data = function()
        return { nodes = {}, flights = {}, ships = {} }
      end,
      Character = function()
        return { known = {} }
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
    Harness.assertEqual("Near", route[1].questTitle)
    Harness.assertEqual("Far", route[2].questTitle)
    Harness.assertTrue(travelTime(origin, route[1].point) > 0)
  end)

  Harness.test("local transit graph supplies flight legs and removes them after arrival", function()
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
    local transitPlanner = {
      Data = function() return data end,
      Character = function()
        return { known = { [101] = true, [102] = true } }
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

end
