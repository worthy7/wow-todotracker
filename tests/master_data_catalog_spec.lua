return function(Harness, fixtures, loadAddonChunk)
  Harness.test("master catalog captures providers without scanning global taxi maps", function()
    local ToDo = {}
    loadAddonChunk("IntegrationPorts.lua", ToDo)
    loadAddonChunk("BookSources.lua", ToDo)
    loadAddonChunk("MasterDataCatalog.lua", ToDo)

    local game = fixtures.FakeWoWClient.new()
    game.position.mapID = 200
    local taxiCalls, mapWiseCalls = 0, 0
    game.C_Map.GetMapChildrenInfo = function(mapID)
      if mapID == 2 then
        local children = {}
        children[#children + 1] = { mapID = 20, name = "Parent zone" }
        for childID = 30, 38 do
          children[#children + 1] = {
            mapID = childID,
            name = "Zone " .. tostring(childID),
          }
        end
        return children
      elseif mapID == 20 then
        return { { mapID = 200, name = "Current zone" } }
      end
      return {}
    end
    game.C_Map.GetMapInfo = function(mapID)
      local parentMapID = mapID == 200 and 20 or mapID == 20 and 2 or 0
      return {
        mapID = mapID,
        name = mapID == 2 and "World" or mapID == 20 and "Parent zone"
          or mapID == 200 and "Current zone" or ("Zone " .. tostring(mapID)),
        mapType = mapID == 2 and 0 or 3,
        parentMapID = parentMapID,
      }
    end
    game.C_Map.GetBestMapForUnit = function(unit)
      return unit == "player" and 200 or nil
    end
    game.C_TaxiMap = {
      GetTaxiNodesForMap = function(mapID)
        taxiCalls = taxiCalls + 1
        if mapID == 20 then
          return {
            {
              nodeID = 501,
              name = "Catalog node",
              position = { x = 0.25, y = 0.75 },
              isUndiscovered = true,
            },
          }
        elseif mapID == 30 then
          return {
            {
              nodeID = 501,
              name = "Catalog node",
              position = { x = 0.5, y = 0.6 },
              isUndiscovered = false,
            },
            { nodeID = 502, name = "WoW-only node", position = { x = 0.1, y = 0.2 } },
            {
              nodeID = 503,
              name = "Unconfirmed node",
              position = { x = 0.2, y = 0.3 },
              isUndiscovered = false,
            },
          }
        end
        return {}
      end,
    }

    local books = {
      BOOKS = {
        { itemId = 601, questId = 701, name = "Catalog book", status = "verified" },
      },
    }
    function books:GetBookState() return "missing" end
    local mapwise = {
      RoutePlanner = {
        Data = function()
          mapWiseCalls = mapWiseCalls + 1
          return {
            nodes = {
              [501] = {
                n = "Catalog node",
                z = "Parent zone",
                c = 0,
                x = 100,
                y = 200,
              },
            },
          }
        end,
      },
    }
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", mapwise)
    ToDo.Ports.Set("oneForAll", books)

    Harness.assertTrue(ToDo.MasterDataCatalog.Initialize())
    local snapshot = ToDo.MasterDataCatalog.GetSnapshot()
    Harness.assertEqual("ready", snapshot.status)
    Harness.assertEqual(0, taxiCalls)
    Harness.assertEqual(0, game:PendingTimerCount(),
      "the provider catalogs initialize without a world-map scan")
    Harness.assertEqual(1, mapWiseCalls)
    Harness.assertNil(snapshot.sources.wowTaxi)
    Harness.assertNil(snapshot.taxiNodes)
    Harness.assertEqual("Catalog node", snapshot.mapWiseNodes["501"].name)
    Harness.assertEqual("Catalog book", snapshot.bookDefinitions[1].name)

    ToDo.MasterDataCatalog.Initialize()
    Harness.assertEqual(0, taxiCalls, "global taxi nodes are never queried")
    Harness.assertEqual(1, mapWiseCalls, "MapWise's static catalog is captured once")
  end)

  Harness.test("book catalog definitions are isolated from live provider tables", function()
    local ToDo = {}
    loadAddonChunk("IntegrationPorts.lua", ToDo)
    loadAddonChunk("BookSources.lua", ToDo)
    local oneForAll = {
      BOOKS = {
        { itemId = 800, questId = 900, name = "Original definition" },
      },
    }
    ToDo.Ports.Set("oneForAll", oneForAll)

    local firstSnapshot = ToDo.BookSources.GetCatalog()
    oneForAll.BOOKS[1].name = "Changed provider data"
    local secondSnapshot = ToDo.BookSources.GetCatalog()

    Harness.assertEqual("Original definition", firstSnapshot[1].name)
    Harness.assertEqual("Original definition", secondSnapshot[1].name)
    Harness.assertTrue(firstSnapshot[1] ~= secondSnapshot[1])
  end)

  Harness.test("quest availability shares one cached Questie catalog provider", function()
    local ToDo = {}
    loadAddonChunk("IntegrationPorts.lua", ToDo)
    loadAddonChunk("QuestAvailability.lua", ToDo)
    loadAddonChunk("MasterDataCatalog.lua", ToDo)

    local getAllIDsCalls, getAllCalls = 0, {}
    local libQuestieDB = {
      Quest = {
        GetAllIds = function()
          getAllIDsCalls = getAllIDsCalls + 1
          return { 801, 802 }
        end,
        GetAll = function(questID, fields)
          getAllCalls[questID] = (getAllCalls[questID] or 0) + 1
          local record = {
            name = "Quest " .. tostring(questID),
            requiredLevel = 1,
            questLevel = 1,
          }
          local packed = {}
          for index, field in ipairs(fields) do packed[index] = record[field] end
          return packed
        end,
      },
    }
    local questieDB = { GetQuest = function() return nil end }
    local questie = {
      ImportModule = function(_, moduleName)
        Harness.assertEqual("QuestieDB", moduleName)
        return questieDB
      end,
    }
    ToDo.Ports.Set("questie", questie)
    ToDo.Ports.Set("questieDB", libQuestieDB)

    local first = ToDo.QuestAvailability.FromPorts()
    local second = ToDo.QuestAvailability.FromPorts()
    Harness.assertEqual(first, second)

    local firstIDs = first:GetQuestIDs()
    firstIDs[1] = 999
    local secondIDs = second:GetQuestIDs()
    Harness.assertEqual(801, secondIDs[1],
      "callers cannot mutate the cached quest ID list")
    Harness.assertEqual(1, getAllIDsCalls,
      "Questie master-data IDs are read once for the cached provider")

    Harness.assertEqual("Quest 801", first:GetQuest(801).name)
    Harness.assertEqual("Quest 801", second:GetQuest(801).name)
    Harness.assertEqual(1, getAllCalls[801],
      "a Questie quest record is read once and reused across consumers")

    local configured = ToDo.QuestAvailability.FromPorts({
      factionRaceMasks = { Alliance = 1, Horde = 2 },
    })
    Harness.assertFalse(configured == first,
      "evaluation options get a separate provider")
    Harness.assertEqual(1, configured.options.factionRaceMasks.Alliance)
    Harness.assertEqual("Quest 801", configured:GetQuest(801).name)
    Harness.assertEqual(1, getAllIDsCalls)
    Harness.assertEqual(1, getAllCalls[801],
      "providers with different evaluation options share static records")
  end)

  Harness.test("Questie objective data is read once per quest", function()
    local ToDo = {}
    loadAddonChunk("IntegrationPorts.lua", ToDo)
    loadAddonChunk("MasterDataCatalog.lua", ToDo)

    local importCalls, questCalls = 0, 0
    local objectiveData = { { id = 9001, type = "monster" } }
    local questieDB = {
      GetQuest = function(questID)
        Harness.assertEqual(903, questID)
        questCalls = questCalls + 1
        return { ObjectiveData = objectiveData }
      end,
    }
    local questie = {
      ImportModule = function(_, moduleName)
        Harness.assertEqual("QuestieDB", moduleName)
        importCalls = importCalls + 1
        return questieDB
      end,
    }
    ToDo.Ports.Set("questie", questie)

    local first = ToDo.MasterDataCatalog.GetQuestObjectiveData(903)
    local second = ToDo.MasterDataCatalog.GetQuestObjectiveData(903)

    Harness.assertEqual(first, second)
    Harness.assertEqual(9001, second[1].id)
    Harness.assertEqual(1, importCalls)
    Harness.assertEqual(1, questCalls)
  end)

  Harness.test("Questie extra-objective NPC spawns are captured once per quest", function()
    local ToDo = {}
    loadAddonChunk("IntegrationPorts.lua", ToDo)
    loadAddonChunk("MasterDataCatalog.lua", ToDo)

    local questCalls, npcCalls, zoneCalls = 0, {}, 0
    local questieDB = {
      Quest = {
        Get = function(questID, field)
          Harness.assertEqual(903, questID)
          Harness.assertEqual("extraObjectives", field)
          questCalls = questCalls + 1
          return {
            { nil, nil, nil, nil, {
              { "monster", 303 },
              { "monster", 304 },
              { "monster", 303 },
            } },
          }
        end,
      },
      Npc = {
        GetAll = function(npcID, fields)
          Harness.assertEqual("name", fields[1])
          Harness.assertEqual("spawns", fields[5])
          npcCalls[npcID] = (npcCalls[npcID] or 0) + 1
          return {
            "NPC " .. tostring(npcID),
            "",
            nil,
            0,
            { [100] = { { npcID == 303 and 61 or 71, 62 } } },
          }
        end,
      },
      Support = {
        Get = function(name)
          Harness.assertEqual("ZoneDB", name)
          zoneCalls = zoneCalls + 1
          return {
            private = {
              areaIdToUiMapId = { [100] = 100 },
              areaIdToUiMapIdOverride = { [100] = 101 },
              dungeons = {},
            },
          }
        end,
      },
    }
    ToDo.Ports.Set("questieDB", questieDB)

    local first, firstError = ToDo.MasterDataCatalog.GetQuestExtraObjectiveData(903)
    Harness.assertTrue(type(first) == "table", firstError)
    Harness.assertEqual(2, #first.npcs)
    Harness.assertEqual(303, first.npcs[1].id)
    Harness.assertEqual("NPC 303", first.npcs[1].name)
    Harness.assertEqual(101, first.areaMap[100])
    first.npcs[1].spawns[100][1][1] = -1

    local second, secondError = ToDo.MasterDataCatalog.GetQuestExtraObjectiveData(903)
    Harness.assertTrue(type(second) == "table", secondError)
    Harness.assertEqual(61, second.npcs[1].spawns[100][1][1],
      "callers cannot mutate cached NPC spawn records")
    Harness.assertEqual(1, questCalls)
    Harness.assertEqual(1, npcCalls[303])
    Harness.assertEqual(1, npcCalls[304])
    Harness.assertEqual(1, zoneCalls)
  end)

  Harness.test("master catalog does not depend on map or taxi APIs", function()
    local ToDo = {}
    loadAddonChunk("IntegrationPorts.lua", ToDo)
    loadAddonChunk("BookSources.lua", ToDo)
    loadAddonChunk("MasterDataCatalog.lua", ToDo)
    local game = fixtures.FakeWoWClient.new()
    game.C_Map = nil
    game.C_TaxiMap = nil
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", nil)
    ToDo.Ports.Set("oneForAll", nil)

    Harness.assertTrue(ToDo.MasterDataCatalog.Initialize())
    local snapshot = ToDo.MasterDataCatalog.GetSnapshot()
    Harness.assertEqual("partial", snapshot.status)
    Harness.assertEqual("unavailable", snapshot.sources.mapWise.status)
    Harness.assertEqual(0, game:PendingTimerCount())
  end)
end
