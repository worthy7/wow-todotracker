return function(Harness, fixtures, ToDo, loadAddonChunk)
  loadAddonChunk("BookSources.lua", ToDo)
  loadAddonChunk("TaskExplorer.lua", ToDo)

  Harness.test("Task Explorer lists active quests with objective progress", function()
    local entries = {
      { isHeader = true, title = "Test zone" },
      { questID = 501, title = "Find the relic", isComplete = false },
    }
    local questLog = {}
    function questLog.GetNumQuestLogEntries() return #entries end
    function questLog.GetInfo(index) return entries[index] end
    function questLog.IsComplete(questID) return questID == 501 end
    function questLog.GetQuestObjectives(questID)
      if questID ~= 501 then return {} end
      return {
        {
          text = "Collect fragments",
          numFulfilled = 2,
          numRequired = 5,
          finished = false,
        },
      }
    end

    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", { C_QuestLog = questLog })
    local rows, warning = ToDo.TaskExplorer.GetSnapshot("quests")

    Harness.assertEqual(1, #rows)
    Harness.assertEqual("Find the relic", rows[1].quest)
    Harness.assertEqual("ready", rows[1].status)
    Harness.assertTrue(string.find(rows[1].objectives, "2/5", 1, true) ~= nil)
    Harness.assertNil(warning)
  end)

  Harness.test("Task Explorer reads book ownership using BookSources", function()
    local bagCounts = { [601] = 1 }
    local oneForAll = {
      BOOKS = {
        { itemId = 601, questId = 701, name = "Book in bags", status = "verified" },
        { itemId = 602, questId = 702, name = "Missing book", status = "verified" },
      },
    }
    function oneForAll:GetBookState(book)
      if book.itemId == 601 then return "missing" end
      return "missing"
    end
    local game = {
      GetItemCount = function(itemID) return bagCounts[itemID] or 0 end,
    }

    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("oneForAll", oneForAll)
    local rows, warning = ToDo.TaskExplorer.GetSnapshot("books")

    Harness.assertEqual(2, #rows)
    Harness.assertEqual("bag", rows[1].state)
    Harness.assertEqual("missing", rows[2].state)
    Harness.assertNil(warning)
  end)

  Harness.test("Task Explorer lists profession and non-header skill lines", function()
    local game = {}
    function game.GetProfessions() return 1, nil, nil, nil, 2 end
    function game.GetProfessionInfo(index)
      if index == 1 then return "Cooking", nil, 250, 300, nil, nil, 185 end
      if index == 2 then return "Fishing", nil, 100, 150, nil, nil, 356 end
    end
    function game.GetNumSkillLines() return 3 end
    function game.GetSkillLineInfo(index)
      if index == 1 then return "Cooking", false, false, 240, 0, 0, 300 end
      if index == 2 then return "Defense", false, false, 50, 0, 0, 100 end
      if index == 3 then return "Weapon Skills", true, false, 0, 0, 0, 0 end
    end

    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", game)
    local rows, warning = ToDo.TaskExplorer.GetSnapshot("skills")
    local found = {}
    for _, row in ipairs(rows) do found[row.skill] = row end

    Harness.assertEqual(3, #rows)
    Harness.assertEqual(250, found.Cooking.rank)
    Harness.assertEqual("Profession", found.Cooking.source)
    Harness.assertEqual(50, found.Defense.rank)
    Harness.assertNil(found["Weapon Skills"])
    Harness.assertNil(warning)
  end)

  Harness.test("Task Explorer flight snapshot exposes taxi IDs and saved states", function()
    local flightToDo = {}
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
      loadAddonChunk(fileName, flightToDo)
    end
    local game = fixtures.FakeWoWClient.new()
    flightToDo.Ports.Set("wow", game)
    flightToDo.Ports.Set("questie", {})
    flightToDo.Ports.Set("questieDB", {})
    flightToDo.Ports.Set("mapwise", {})
    flightToDo.Ports.Set("oneForAll", {})
    loadAddonChunk("FlowUpPlanner.lua", flightToDo)
    loadAddonChunk("TaskExplorer.lua", flightToDo)

    local rows, snapshotError = flightToDo.FlightPathKnowledge.BuildSnapshot({
      nodes = {
        ["1"] = { status = "discovered", source = "taxiMap", at = 123 },
        ["2"] = { status = "notDiscovered", source = "nativeMap" },
        ["3"] = { status = "invalid-status" },
      },
      mapExploration = {
        ["3"] = { maps = { [10] = { explored = true } } },
      },
    }, {
      nodes = {
        [1] = { n = "Zul'Gurub", z = "Stranglethorn Vale" },
        [2] = { n = "Ashenvale", z = "Ashenvale" },
        [3] = { n = "Darkshore", z = "Darkshore" },
      },
    })

    Harness.assertNil(snapshotError)
    Harness.assertEqual(3, #rows)
    Harness.assertEqual("Ashenvale", rows[1].location)
    Harness.assertEqual(2, rows[1].id)
    Harness.assertEqual("notDiscovered", rows[1].status)
    Harness.assertEqual("Darkshore", rows[2].location)
    Harness.assertEqual("discovered", rows[2].status)
    Harness.assertEqual("unknown", rows[2].storedStatus)
    Harness.assertTrue(rows[2].mapExplored)
    Harness.assertEqual("Zul'Gurub", rows[3].location)
    Harness.assertEqual(1, rows[3].id)
    Harness.assertEqual("discovered", rows[3].storedStatus)
    Harness.assertEqual(123, rows[3].at)

    local worldMap = {}
    function worldMap:Show() self.shown = true end
    function worldMap:IsShown() return self.shown == true end
    function worldMap:GetMapID() return self.mapID end
    function worldMap:SetMapID(mapID) self.mapID = mapID end
    local previousVectorMixin, previousLoadAddOn = _G.Vector2DMixin, _G.LoadAddOn
    _G.Vector2DMixin = nil
    _G.LoadAddOn = function(addonName)
      Harness.assertEqual("Blizzard_SharedXML", addonName)
      _G.Vector2DMixin = {}
      return true
    end
    game.C_AddOns = { LoadAddOn = _G.LoadAddOn }
    game.C_TaxiMap = {
      GetTaxiNodesForMap = function(mapID)
        Harness.assertTrue(type(_G.Vector2DMixin) == "table")
        if mapID == 1414 then
          return { { nodeID = 2, position = { x = 0.25, y = 0.75 } } }
        end
        return {}
      end,
    }
    game.C_Map.GetBestMapForUnit = function() return 1414 end
    game.C_Map.OpenWorldMap = function(mapID)
      worldMap.shown = true
      worldMap.mapID = mapID
      return true
    end
    game.C_Map.CanSetUserWaypointOnMap = function(mapID) return mapID == 1414 end
    game.C_Map.SetUserWaypoint = function(point)
      game.userWaypoint = point
      return true
    end
    game.UiMapPoint = {
      CreateFromCoordinates = function(mapID, x, y)
        return { mapID = mapID, x = x, y = y }
      end,
    }
    game.C_SuperTrack = {
      SetSuperTrackedUserWaypoint = function(isTracked)
        game.userWaypointTracked = isTracked
        return true
      end,
    }
    game.WorldMapFrame = worldMap

    local opened, mapWarning = flightToDo.TaskExplorer.ShowOnMap(2)
    _G.Vector2DMixin, _G.LoadAddOn = previousVectorMixin, previousLoadAddOn
    Harness.assertTrue(opened, mapWarning)
    Harness.assertTrue(worldMap.shown)
    Harness.assertEqual(1414, worldMap.mapID)
    Harness.assertEqual(0.25, game.userWaypoint.x)
    Harness.assertEqual(0.75, game.userWaypoint.y)
    Harness.assertEqual(true, game.userWaypointTracked)

    flightToDo.Ports.Set("mapwise", {
      RoutePlanner = {
        Data = function()
          return {
            nodes = {
              [43] = { n = "Aerie Peak, The Hinterlands", z = "The Hinterlands" },
            },
          }
        end,
      },
      Data = {
        records = {
          {
            en = "Aerie Peak",
            exactText = "aeriepeak|aeriepeakthehinterlands",
            services = { "flightmaster" },
            positions = { { zone = 1425, x = 0.11, y = 0.46 } },
          },
        },
      },
    })
    game.C_TaxiMap.GetTaxiNodesForMap = function()
      error("unable to find mixin or metatable (Vector2DMixin)")
    end
    local fallbackLocation, fallbackError =
      flightToDo.FlightPathKnowledge.FindMapLocation(43)
    _G.Vector2DMixin = previousVectorMixin
    Harness.assertNil(fallbackError)
    Harness.assertEqual(1425, fallbackLocation.mapID)
    Harness.assertEqual(0.11, fallbackLocation.x)
    Harness.assertEqual(0.46, fallbackLocation.y)
    Harness.assertEqual("MapWise", fallbackLocation.source)
  end)

  Harness.test("FakeWoW export separates map and route-world positions", function()
    local captureToDo = {}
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
      loadAddonChunk(fileName, captureToDo)
    end

    local player = fixtures.FakeWoWClient.new({
      level = 35,
      faction = "Alliance",
      position = { mapID = 101, x = 0.25, y = 0.75, zone = "Stranglethorn Vale" },
    })
    player.GetZoneText = function() return "Stranglethorn Vale" end
    player.C_Map.GetWorldPosFromMapPos = function()
      return 0, { x = -11526.8, y = -713.2 }
    end
    player.C_QuestLog = {
      GetNumQuestLogEntries = function() return 1 end,
      GetInfo = function(index)
        if index == 1 then
          return { questID = 7001, title = "Position test", isHeader = false, isComplete = false }
        end
      end,
      IsComplete = function() return false end,
      GetQuestObjectives = function() return {} end,
    }

    captureToDo.Ports.Set("wow", player)
    captureToDo.Ports.Set("questie", {})
    captureToDo.Ports.Set("questieDB", {})
    captureToDo.Ports.Set("mapwise", {
      RoutePlanner = {
        Character = function() return { known = {} } end,
      },
    })
    captureToDo.Ports.Set("oneForAll", {})
    loadAddonChunk("FlowUpPlanner.lua", captureToDo)

    local snapshot, captureError = captureToDo.FakeWoWState.Capture()
    Harness.assertTrue(type(snapshot) == "table", captureError)
    Harness.assertEqual(101, snapshot.mapPosition.mapID)
    Harness.assertEqual(0.25, snapshot.mapPosition.x)
    Harness.assertEqual(0, snapshot.worldPosition.c)
    Harness.assertEqual(-11526.8, snapshot.worldPosition.x)

    local encoded, encodeError = captureToDo.FakeWoWState.Encode(snapshot)
    Harness.assertTrue(type(encoded) == "string", encodeError)
    local imported, importError = fixtures.FakeWoWClient.FromEncodedState(
      encoded, captureToDo.FakeWoWState)
    Harness.assertTrue(imported ~= nil, importError)
    captureToDo.Ports.Set("wow", imported)
    local worldPosition, positionError = captureToDo.RouteGeometry.Player()
    Harness.assertNil(positionError)
    Harness.assertEqual(0, worldPosition.c)
    Harness.assertEqual(-11526.8, worldPosition.x)
    Harness.assertEqual(101, imported.position.mapID)
    Harness.assertEqual(0.75, imported.position.y)
  end)
end
