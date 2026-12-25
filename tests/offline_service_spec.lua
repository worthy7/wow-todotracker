return function(Harness, sharedRuntime)
  local service = dofile(ADDON_DIR .. "\\offline\\planner_service.lua")
  -- QuestieDB/MapWise load once per runtime; tests that do not need an isolated
  -- environment or a separate heap share this one.
  sharedRuntime = sharedRuntime or service.NewRuntime()
  local api = dofile(ADDON_DIR .. "\\offline\\fakewow_web_api.lua")
  local codec = dofile(ADDON_DIR .. "\\offline\\questie_db_support.lua")
  local json = require("json")

  Harness.test("world catalog resolves sources and projects shared quest eligibility", function()
    local zoneDataAddon = {}
    assert(loadfile(ADDON_DIR .. "\\core\\QuestieData.lua"))(
      "ToDoTracker", zoneDataAddon)
    local identityQuest = zoneDataAddon.QuestieData.New({
      Quest = {
        GetAll = function(id, fields)
          if id ~= 1 then return nil end
          local record = {
            name = "Identity quest", questLevel = 5,
            requiredRaces = 12, requiredClasses = 8
          }
          local values = {}
          for index, field in ipairs(fields) do values[index] = record[field] end
          return values
        end,
        Get = function(_, field)
          return field == "specialFlags" and 0 or nil
        end
      }
    }).GetQuest(1)
    Harness.assertEqual(12, identityQuest.requiredRaces)
    Harness.assertEqual(8, identityQuest.requiredClasses)
    local zoneDB = zoneDataAddon.QuestieData.NewZoneDB({
      Support = { Get = function(name)
        Harness.assertEqual("ZoneDB", name)
        return { private = {
          areaIdToUiMapId = { [100] = 10 },
          dungeons = { [1337] = { "Uldaman", { 1338 }, nil,
            { { 100, 40, 40 } } } }
        } }
      end }
    })
    local entrancePoints, dungeonID, dungeonName =
      zoneDB:GetDungeonLocation(1338)
    Harness.assertEqual(40, entrancePoints[1][2])
    Harness.assertEqual(1337, dungeonID)
    Harness.assertEqual("Uldaman", dungeonName)

    local quests = {
      [1] = { Id = 1, name = "Test quest", level = 5, requiredLevel = 3,
        Starts = { NPC = { 10 }, Item = { 30 } }, Finisher = { GameObject = { 20 } },
        ObjectiveData = {
          { Type = "item", Id = 31, Text = "Collect" },
          { Type = "event", Text = "Visit", Coordinates = { [100] = { { 75, 25 } } } },
          { Type = "reputation" },
        } },
      [2] = { Id = 2, name = "Dynamic", level = -1, Starts = { GameObject = { 20 } },
        Finisher = {}, ObjectiveData = {} },
      [3] = { Id = 3, name = "Walking itinerary", level = 6, Starts = { NPC = { 10, 13 } },
        Finisher = { GameObject = { 20 } }, ObjectiveData = {
          { Type = "monster", Id = 11, Text = "Defeat" },
          { Type = "event", Text = "Visit", Coordinates = { [100] = { { 75, 25 } } } },
        } },
      [4] = { Id = 4, name = "Unmapped", level = 6, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } }, ObjectiveData = { { Type = "reputation" } } },
      [5] = { Id = 5, name = "Delivery", level = 6, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } }, ObjectiveData = {} },
      [6] = { Id = 6, name = "Across continents", level = 6, Starts = { NPC = { 10 } },
        Finisher = { NPC = { 12 } }, ObjectiveData = {} },
      [7] = { Id = 7, name = "Hidden event", level = 6, isHidden = true,
        Starts = { NPC = { 10 } }, Finisher = {}, ObjectiveData = {} },
      [8] = { Id = 8, name = "Repeatable", level = 6, specialFlags = 1,
        Starts = { NPC = { 10 } }, Finisher = {}, ObjectiveData = {} },
      [9] = { Id = 9, name = "Tagged PvP", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {}, ObjectiveData = {} },
      [10] = { Id = 10, name = "Battleground event", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "event", Coordinates = { [300] = { { 20, 20 } } } } } },
      [11] = { Id = 11, name = "Mixed locations", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "event", Coordinates = {
          [300] = { { 20, 20 } }, [100] = { { 20, 20 } },
        } } } },
      [12] = { Id = 12, name = "Battleground category", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {}, ObjectiveData = {} },
      [13] = { Id = 13, name = "Battleground enemy", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "monster", Id = 14 } } },
      [14] = { Id = 14, name = "Enemy in mixed locations", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "monster", Id = 15 } } },
      [15] = { Id = 15, name = "Battleground item drop", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "item", Id = 33 } } },
      [16] = { Id = 16, name = "Unknown alternative", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "killcredit", IdList = { 14, 99 } } } },
      [17] = { Id = 17, name = "Darkspear Islands", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "event", Coordinates = { [400] = { { 20, 20 } } } } } },
      [18] = { Id = 18, name = "Extra outdoor alternative", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "event", Coordinates = { [300] = { { 20, 20 } } } } } },
      [19] = { Id = 19, name = "Extra battleground alternative", level = 6,
        Starts = { NPC = { 10 } }, Finisher = {},
        ObjectiveData = { { Type = "event", Coordinates = { [300] = { { 20, 20 } } } } } },
      [20] = { Id = 20, name = "Mob drops", level = 6, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } },
        ObjectiveData = { { Type = "item", Id = 34, Text = "Collect drops" } } },
      [21] = { Id = 21, name = "Vendor supplies", level = 6, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } },
        ObjectiveData = { { Type = "item", Id = 35, Text = "Buy supplies" } } },
      [22] = { Id = 22, name = "Unknown rate", level = 6, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } },
        ObjectiveData = { { Type = "item", Id = 36, Text = "Collect unknown drops" } } },
      [23] = { Id = 23, name = "Container drops", level = 6, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } },
        ObjectiveData = { { Type = "item", Id = 37, Text = "Collect from containers" } } },
      [24] = { Id = 24, name = "Unknown count", level = 6, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } },
        ObjectiveData = { { Type = "monster", Id = 11, Text = "Defeat enemies" } } },
      [25] = { Id = 25, name = "Next stage", level = 20, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } }, ObjectiveData = {}, preQuestSingle = { 3 } },
      [26] = { Id = 26, name = "Branch", level = 21, Starts = { NPC = { 13 } },
        Finisher = { GameObject = { 20 } }, ObjectiveData = {}, preQuestSingle = { 25 },
        nextQuestInChain = 25 },
      [27] = { Id = 27, name = "Book branch", level = 22, Starts = {},
        Finisher = { GameObject = { 20 } }, ObjectiveData = {}, preQuestGroup = { { 25 } } },
      [28] = { Id = 28, name = "Negative prerequisite", level = 23, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } }, ObjectiveData = {}, preQuestSingle = { -25 } },
      [29] = { Id = 29, name = "Hidden chain stage", level = 24, isHidden = true,
        Starts = { NPC = { 10 } }, Finisher = { GameObject = { 20 } }, ObjectiveData = {},
        preQuestSingle = { 25 } },
      [30] = { Id = 30, name = "Beyond hidden stage", level = 25, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } }, ObjectiveData = {}, preQuestSingle = { 29 } },
      [31] = { Id = 31, name = "Battleground chain stage", level = 26, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } }, preQuestSingle = { 25 },
        ObjectiveData = { { Type = "event", Coordinates = { [300] = { { 20, 20 } } } } } },
      [32] = { Id = 32, name = "Unmapped chain stage", level = 27, Starts = { NPC = { 10 } },
        Finisher = { GameObject = { 20 } }, ObjectiveData = { { Type = "reputation" } },
        preQuestSingle = { 25 } },
      [33] = { Id = 33, name = "Item-start quest", level = 6,
        Starts = { NPC = { 10 }, Item = { 39 } }, Finisher = {}, ObjectiveData = {} },
      [34] = { Id = 34, name = "Dungeon objective", level = 6,
        Starts = { NPC = { 10 } }, Finisher = { GameObject = { 20 } },
        requiredRaces = 12, requiredClasses = 8,
        ObjectiveData = { { Type = "monster", Id = 16, Text = "Defeat the dungeon mob" } } },
      [1498] = { Id = 1498, name = "Path of Defense", level = 10,
        Starts = { NPC = { 10 } }, Finisher = {}, requiredRaces = 12,
        requiredClasses = 1, ObjectiveData = {} },
    }
    quests[3].nextQuestInChain = 25
    local lib = {
      flavor = { expansion = 1 },
      Enum = {
        factionRaceMasks = { Alliance = 3, Horde = 12 },
        classKeys = { WARRIOR = 1, PALADIN = 2, ROGUE = 8 },
        byExpansion = { [1] = { raceKeys = { HUMAN = 1, ORC = 4 } } },
      },
      Quest = { GetAllIds = function() return { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 1498 } end,
        GetAll = function(id, fields)
          local quest = quests[id]
          if not quest then return nil end
          local values = {}
          for index, field in ipairs(fields or {}) do
            values[index] = field == "questLevel" and quest.level or quest[field]
          end
          return values
        end,
        Get = function(id, field)
          if id == 12 and field == "zoneOrSort" then return 300 end
          if id == 11 and field == "extraObjectives" then
            return { { { [300] = { { 20, 20 } } }, nil, "Alternative location", 1 } }
          end
          if (id == 18 or id == 19) and field == "extraObjectives" then
            local area = id == 18 and 100 or 300
            return { { { [area] = { { 20, 20 } } }, nil, "Alternative location", 1 } }
          end
          return quests[id] and quests[id][field]
        end },
      Npc = { GetAll = function(id, fields)
        local records = {
          [10] = { name = "Starter", friendlyToFaction = "H",
            spawns = { [100] = { { 25, 50 } } } },
          [11] = { name = "Dropper", friendlyToFaction = "AH",
            spawns = { [100] = { { 50, 50 } } } },
          [12] = { name = "Other continent", spawns = { [200] = { { 50, 50 } } } },
          [13] = { name = "Alternative", spawns = { [100] = { { 70, 25 } } } },
          [14] = { name = "Battleground enemy", spawns = { [300] = { { 20, 20 } } } },
          [15] = { name = "Mixed enemy",
            spawns = { [300] = { { 20, 20 } }, [100] = { { 30, 30 } } } },
          [16] = { name = "Uldaman Mob", spawns = { [1337] = { { 20, 20 } } } },
        }
        local record = records[id]
        if not record then return nil end
        local values = {}
        for index, field in ipairs(fields or {}) do values[index] = record[field] end
        return values
      end },
      Object = { GetAll = function(id)
        if id == 20 then return { "Chest", { [100] = { { 10, 20 } } } } end
      end },
      Item = { GetAll = function(id, fields)
        local items = {
          [30] = { name = "Quest letter", startQuest = 0, npcDrops = { 11 },
            objectDrops = { 20 }, vendors = { 10 }, itemDrops = { 32 } },
          [31] = { name = "Supplies", startQuest = 0, objectDrops = { 20 } },
          [32] = { name = "Lockbox", startQuest = 0, npcDrops = { 11 } },
          [33] = { name = "Battleground item", startQuest = 0, npcDrops = { 14 } },
          [34] = { name = "Drops", startQuest = 0, npcDrops = { 11, 13 } },
          [35] = { name = "Supplies", startQuest = 0, vendors = { 10 } },
          [36] = { name = "Unknown drops", startQuest = 0, npcDrops = { 11 } },
          [37] = { name = "Nested drops", startQuest = 0, itemDrops = { 38 } },
          [38] = { name = "Container", startQuest = 0, npcDrops = { 11 } },
          [39] = { name = "Quest token", startQuest = 33, npcDrops = { 11 } },
        }
        local record = items[id]
        if not record then return nil end
        local values = {}
        for index, field in ipairs(fields or {}) do values[index] = record[field] end
        return values
      end },
    }
    local addon = {
      ActionState = { MAX_QUEST_LOG_SIZE = 40 },
      WalkNetworkData = { speed = 7, continents = {
        [0] = { nodes = { 50, 75, 25, 50 }, edges = { 1, 2, 80 } },
      } },
      WalkNetwork = { Yards = function(a, b)
        if a.c ~= b.c then return nil end
        return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
      end },
      Ports = { Get = function() return lib end },
      QuestieData = {
        ZoneDB = function() return { GetUiMapIdByAreaId = function(_, id)
          if id == 100 then return 10 end
          if id == 200 then return 20 end
          if id == 300 then return 1459 end
          if id == 400 then return 2524 end
          if id == 1337 then return 10 end
        end, GetDungeonLocation = function(_, id)
          if id == 1337 then return { { 100, 40, 40 } }, 1337, "Uldaman" end
        end } end,
        Database = function() return { GetQuest = function(id) return quests[id] end,
          GetQuestTagInfo = function(id) if id == 9 then return 41, "PvP" end end } end,
      },
      QuestieSources = {
        QuestMobObjectives = function(id)
          if id == 3 then return { { kind = "monster", rootID = 11, npcIDs = { 11 }, count = 4 } } end
          if id == 20 then return { { kind = "item", itemID = 34, count = 8 } } end
          if id == 21 then return { { kind = "item", itemID = 35, count = 8 } } end
          if id == 34 then return { { kind = "monster", rootID = 16,
            npcIDs = { 16 }, count = 1 } } end
          if id == 22 then return { { kind = "item", itemID = 36, count = 2 } } end
          if id == 23 then return { { kind = "item", itemID = 37, count = 2 } } end
          return {}
        end,
        ObjectiveTextCount = function() return nil end,
        MobExperienceInfo = function(ids, itemID)
          return { { npcID = ids[1], minLevel = 6, maxLevel = 6,
            dropRatePercent = itemID == 34 and (ids[1] == 11 and 25 or 50) or nil } }
        end,
      },
    }
    assert(loadfile(ADDON_DIR .. "\\core\\QuestAvailability.lua"))("ToDoTracker", addon)
    assert(loadfile(ADDON_DIR .. "\\core\\GoalQuestDiscovery.lua"))("ToDoTracker", addon)
    assert(loadfile(ADDON_DIR .. "\\core\\TaskGoalCatalog.lua"))("ToDoTracker", addon)
    assert(loadfile(ADDON_DIR .. "\\core\\QuestXPProjection.lua"))("ToDoTracker", addon)
    local mapwise = {
      TerrainIndex = { boxes = { Azeroth = { [0] = { 100, 0, 100, 0 } },
        Kalimdor = { [0] = { 100, 0, 100, 0 } } } },
      NativeMap = { Box = function(_, id)
        if id == 10 then return "Azeroth", { 100, 0, 100, 0 } end
        if id == 20 then return "Kalimdor", { 100, 0, 100, 0 } end
      end },
      Locale = { DataField = function(_, group, id)
        if group == "maps" and id == 10 then return "Fixture zone" end
      end },
      Boundaries = { [10] = { set = "Azeroth", rings = {
        { { 100, 100 }, { 100, 0 }, { 0, 0 }, { 0, 100 } },
      } } },
    }
    local catalog = dofile(ADDON_DIR .. "\\offline\\world_catalog.lua")(addon, mapwise)
    quests[1].nextQuestInChain = 1
    local result = catalog(5, 5, false)
    Harness.assertEqual(4, #result.tasks)
    Harness.assertEqual(0, #result.questPrerequisites["1"].chainPredecessors)
    Harness.assertEqual(40, result.questLogCapacity)
    Harness.assertEqual("pickup", result.tasks[1].actionKey)
    Harness.assertEqual("turnin", result.tasks[2].actionKey)
    Harness.assertEqual("objective:1", result.tasks[3].actionKey)
    Harness.assertEqual("objective:2", result.tasks[4].actionKey)
    Harness.assertEqual(1, result.missing)
    Harness.assertEqual(0.25, result.tasks[1].points[1][2])
    Harness.assertEqual(0.5, result.tasks[1].points[1][3])
    Harness.assertEqual("Fixture zone", result.maps[1].boundaries[1].name)
    Harness.assertEqual("Fixture zone", result.zoneNames["10"])
    local graph = result.maps[1].walkNetwork
    Harness.assertEqual(7, graph.baseSpeed)
    Harness.assertEqual(0.25, graph.nodes[1])
    Harness.assertEqual(0.5, graph.nodes[2])
    Harness.assertEqual(0.5, graph.nodes[3])
    Harness.assertEqual(0.75, graph.nodes[4])
    Harness.assertEqual(1, graph.edges[1])
    Harness.assertEqual(2, graph.edges[2])
    Harness.assertEqual(80, graph.edges[3])
    Harness.assertEqual("QuestieDB: NPC (#10)", result.tasks[1].points[1][8])
    local npcInfo = result.sourceInfo[result.tasks[1].points[1][8]]
    Harness.assertEqual("npc", npcInfo.entityKind)
    Harness.assertEqual(10, npcInfo.entityID)
    Harness.assertEqual("H", npcInfo.friendlyToFaction)
    local object = result.sourceInfo["QuestieDB: item Supplies (#31) from object drop (#20)"]
    Harness.assertEqual("object", object.entityKind)
    Harness.assertEqual(20, object.entityID)
    Harness.assertEqual("turnin", result.tasks[2].kind)
    Harness.assertEqual("QuestieDB: object (#20)", result.tasks[2].points[1][8])
    Harness.assertEqual("QuestieDB: item Supplies (#31) from object drop (#20)", result.tasks[3].points[1][8])
    Harness.assertEqual("QuestieDB: event coordinates", result.tasks[4].points[1][8])
    Harness.assertEqual(3, result.tasks[1].requiredLevel)
    Harness.assertStringContains(dofile(ADDON_DIR .. "\\offline\\json_output.lua").Encode(result),
      '"QuestieDB: event coordinates"')
    Harness.assertNil(getmetatable(addon.WalkNetworkData.continents[0].edges))
    Harness.assertEqual(5, #catalog(5, 5, true).tasks)
    local otherRange = catalog(6, 6, false)
    local vendorObjective
    for _, task in ipairs(otherRange.tasks) do
      if task.questID == 21 and task.kind == "objective" then
        vendorObjective = task
        break
      end
    end
    Harness.assertTrue(vendorObjective ~= nil)
    local vendorSource = otherRange.sourceInfo[vendorObjective.points[1][8]]
    Harness.assertEqual("vendor", vendorSource.relation)
    Harness.assertEqual(35, vendorSource.items[1].id)
    local mobDropObjective
    for _, task in ipairs(otherRange.tasks) do
      if task.questID == 20 and task.kind == "objective" then
        mobDropObjective = task
        break
      end
    end
    Harness.assertTrue(mobDropObjective ~= nil)
    local mobDropSource = otherRange.sourceInfo[mobDropObjective.points[1][8]]
    Harness.assertEqual("NPC drop", mobDropSource.relation)
    Harness.assertEqual(34, mobDropSource.items[1].id)
    local dungeonObjective
    for _, task in ipairs(otherRange.tasks) do
      if task.questID == 34 and task.kind == "objective" then
        dungeonObjective = task
        break
      end
    end
    Harness.assertTrue(dungeonObjective ~= nil)
    Harness.assertEqual(10, dungeonObjective.points[1][4],
      "the point is placed at the known entrance's parent map")
    Harness.assertEqual(40, dungeonObjective.points[1][5],
      "the point uses entrance coordinates instead of a parent-map spawn marker")
    Harness.assertEqual(1337, dungeonObjective.points[1][9])
    Harness.assertEqual("Uldaman", dungeonObjective.points[1][10])
    local function hasEligibleQuest(result, questID)
      for _, id in ipairs(result.eligibleQuestIDs or {}) do
        if id == questID then return true end
      end
      return false
    end
    addon.MasterDataCatalog = {
      GetQuestTaskData = function(id)
        if id ~= 1498 then return nil, "No fixture task plan." end
        return {
          questID = id,
          starts = { {
            id = 10,
            name = "Master catalog giver",
            positions = { {
              c = 0, x = 70, y = 80, zone = "10", mx = 0.7, my = 0.8,
              targetName = "Master catalog giver", recordID = 10,
              locationEntityType = "npc",
            }, {
              c = 0, x = 40, y = 40, zone = "10", mx = 0.4, my = 0.4,
              targetName = "Master catalog giver", recordID = 10,
              locationEntityType = "npc", questieDungeonID = 1337,
              questieDungeonName = "Uldaman",
            } },
          } },
          turnIns = {},
          goals = {},
          missing = 0,
        }
      end,
    }
    local allianceState = { faction = "Alliance", class = "WARRIOR", race = "Human" }
    local hordeWarriorState = { faction = "Horde", class = "WARRIOR", race = "Orc" }
    local hordePaladinState = { faction = "Horde", class = "PALADIN", race = "Orc" }
    local allianceRange = catalog(10, 10, false, false, false, allianceState)
    local hordeWarriorRange = catalog(10, 10, false, false, false, hordeWarriorState)
    local hordePaladinRange = catalog(10, 10, false, false, false, hordePaladinState)
    Harness.assertFalse(hasEligibleQuest(allianceRange, 1498),
      "shared eligibility excludes Path of Defense for Alliance")
    Harness.assertTrue(hasEligibleQuest(hordeWarriorRange, 1498),
      "shared eligibility retains Path of Defense for Horde Warriors")
    local pathOfDefenseTask
    for _, task in ipairs(hordeWarriorRange.tasks) do
      if task.questID == 1498 and task.kind == "pickup" then
        pathOfDefenseTask = task
        break
      end
    end
    Harness.assertNotNil(pathOfDefenseTask)
    Harness.assertEqual("Master catalog giver", pathOfDefenseTask.points[1][7])
    Harness.assertEqual(0.7, pathOfDefenseTask.points[1][2],
      "character-scoped hints use the cached master task plan's resolved location")
    Harness.assertNil(pathOfDefenseTask.points[1][9],
      "ordinary locations must not be interpreted as dungeon locations")
    Harness.assertNil(pathOfDefenseTask.points[1][10],
      "ordinary locations must not be interpreted as dungeon locations")
    Harness.assertEqual(1337, pathOfDefenseTask.points[2][9])
    Harness.assertEqual("Uldaman", pathOfDefenseTask.points[2][10])
    Harness.assertFalse(hasEligibleQuest(hordePaladinRange, 1498),
      "class masks derived from the character name exclude Path of Defense for Paladins")
    Harness.assertEqual(1, hordeWarriorState.classMask)
    Harness.assertEqual(4, hordeWarriorState.raceMask)
    local byQuest = {}
    for _, task in ipairs(otherRange.tasks) do
      byQuest[task.questID] = byQuest[task.questID] or {}
      byQuest[task.questID][#byQuest[task.questID] + 1] = task
    end
    Harness.assertEqual(1, #byQuest[33])
    Harness.assertEqual("pickup", byQuest[33][1].kind)
    Harness.assertStringContains(byQuest[33][1].points[1][8],
      "item Quest token (#39) from NPC drop (#11)")
    local expected = (5 + math.sqrt(1250) + 50) / 7
    for _, task in ipairs(byQuest[3]) do
      Harness.assertTrue(math.abs(task.travelSeconds - expected) < 0.000001)
      Harness.assertEqual(240, task.activitySeconds)
      Harness.assertTrue(math.abs(task.completionSeconds - expected - 240) < 0.000001)
    end
    Harness.assertEqual(1920, byQuest[20][1].activitySeconds,
      "eight items at the chosen mob's 25% rate require 32 kills")
    Harness.assertEqual(0, byQuest[21][1].activitySeconds,
      "direct vendor purchases have no activity time")
    Harness.assertEqual(120, byQuest[22][1].activitySeconds,
      "unknown rates use one activity per item")
    Harness.assertTrue(byQuest[22][1].completionApproximate)
    Harness.assertEqual(120, byQuest[23][1].activitySeconds,
      "a container's drop is not treated as a direct drop of its contents")
    Harness.assertTrue(byQuest[23][1].completionApproximate)
    Harness.assertEqual(60, byQuest[24][1].activitySeconds)
    Harness.assertTrue(byQuest[24][1].completionApproximate,
      "an unknown objective count is marked as a fallback")
    local path = otherRange.travelPaths["3"]
    Harness.assertEqual(4, #path)
    for index, point in ipairs({ { 0.70, 0.25 }, { 0.75, 0.25 }, { 0.50, 0.50 }, { 0.10, 0.20 } }) do
      Harness.assertEqual("Azeroth", path[index][1])
      Harness.assertTrue(math.abs(path[index][2] - point[1]) < 0.000001)
      Harness.assertTrue(math.abs(path[index][3] - point[2]) < 0.000001)
    end
    for _, task in ipairs(byQuest[4]) do
      Harness.assertNil(task.travelSeconds)
      Harness.assertStringContains(task.travelEstimateReason, "objective")
    end
    Harness.assertTrue(math.abs(byQuest[5][1].travelSeconds - math.sqrt(1125) / 7) < 0.000001)
    Harness.assertEqual(2, #otherRange.travelPaths["5"])
    local chain = otherRange.chains[otherRange.questChains["3"]]
    Harness.assertEqual("3,25,26,27,30,32", table.concat(chain.stages, ","))
    Harness.assertEqual(2, chain.excluded)
    Harness.assertEqual(5, #chain.links)
    Harness.assertEqual(3, chain.links[1][1])
    Harness.assertEqual(25, chain.links[1][2])
    Harness.assertEqual(26, chain.links[2][2])
    Harness.assertEqual(27, chain.links[3][2])
    Harness.assertEqual(32, chain.links[4][2])
    Harness.assertEqual(25, chain.links[5][2])
    Harness.assertNotNil(otherRange.travelPaths["25"])
    Harness.assertNotNil(otherRange.travelPaths["26"])
    Harness.assertNil(otherRange.travelPaths["27"],
      "quests without QuestieDB locations do not get a separate book pickup")
    Harness.assertNil(otherRange.travelPaths["32"], "unmapped stages remain in the chain without a path")
    for _, id in ipairs({ 25, 26, 27, 28, 29, 30, 31, 32 }) do
      Harness.assertNil(byQuest[id], "out-of-range stages do not add visible markers")
    end
    Harness.assertNil(otherRange.questChains["28"], "negative prerequisites are not progression links")
    Harness.assertEqual(otherRange.questChains["3"], otherRange.questChains["30"],
      "eligible stages beyond an excluded quest remain in the group")
    Harness.assertNotNil(otherRange.travelPaths["30"])
    Harness.assertNil(otherRange.travelPaths["4"])
    Harness.assertNil(byQuest[6][1].travelSeconds)
    Harness.assertNil(otherRange.travelPaths["6"])
    Harness.assertStringContains(byQuest[6][1].travelEstimateReason, "single-continent")
    for _, id in ipairs({ 7, 8, 9, 10, 12, 13, 15, 17, 19 }) do
      Harness.assertNil(byQuest[id], "excluded quest #" .. id .. " has no map markers")
      Harness.assertNil(otherRange.travelPaths[tostring(id)])
    end
    for _, id in ipairs({ 11, 14, 16, 18 }) do
      Harness.assertNotNil(byQuest[id], "mixed or unknown sources are not classified as PvP")
    end
    Harness.assertEqual(1, otherRange.excluded.hidden)
    Harness.assertEqual(1, otherRange.excluded.repeatable)
    Harness.assertEqual(7, otherRange.excluded.pvp)
    local includingPvP = catalog(6, 6, false, true)
    local included = {}
    for _, task in ipairs(includingPvP.tasks) do included[task.questID] = true end
    for _, id in ipairs({ 9, 10, 12, 13, 15, 17, 19 }) do
      Harness.assertTrue(included[id], "PvP option restores quest #" .. id)
    end
    Harness.assertNil(included[7])
    Harness.assertNil(included[8])
    Harness.assertEqual(0, includingPvP.excluded.pvp)
    Harness.assertNotNil(includingPvP.questChains["31"], "PvP option includes linked battleground stages")
    Harness.assertEqual(80, otherRange.maps[1].walkNetwork.edges[3])
    local cached = catalog(3, 6, false)
    Harness.assertEqual(path, cached.travelPaths["3"])
    local output = dofile(ADDON_DIR .. "\\offline\\json_output.lua")
    local projectedOutput = json.decode(output.Encode(hordeWarriorRange))
    Harness.assertTrue(json.util.IsArray(projectedOutput.eligibleQuestIDs))
    local emptyProjection = json.decode(output.Encode(
      catalog(99, 99, false, false, false, allianceState)))
    Harness.assertTrue(json.util.IsArray(emptyProjection.eligibleQuestIDs))
    local chunks = {}
    output.EncodeTo(otherRange, { write = function(_, part) chunks[#chunks + 1] = part end })
    local encoded = table.concat(chunks)
    local decoded = json.decode(encoded)
    Harness.assertFalse(json.util.IsArray(decoded.travelPaths))
    Harness.assertFalse(json.util.IsArray(decoded.sourceInfo))
    Harness.assertTrue(json.util.IsArray(decoded.sourceInfo["QuestieDB: item Drops (#34) from NPC drop (#11)"].items))
    Harness.assertTrue(json.util.IsArray(decoded.travelPaths["3"]))
    Harness.assertTrue(json.util.IsArray(decoded.travelPaths["3"][1]))
    Harness.assertTrue(json.util.IsArray(decoded.chains[decoded.questChains["3"]].stages))
    Harness.assertTrue(json.util.IsArray(decoded.chains[decoded.questChains["3"]].links))
    Harness.assertEqual("Azeroth", decoded.travelPaths["3"][1][1])
    Harness.assertEqual("{}", output.Encode(catalog(99, 99, false).travelPaths))
  end)

  Harness.test("world map API validates range and forwards optional character state", function()
    local runtime = { get_world_catalog = function(_, low, high, unknown, pvp, state)
      return { tasks = {}, maps = {}, missing = 0, low = low, high = high,
        unknown = unknown, pvp = pvp, state = state }
    end }
    local status, result = api.Handle("/api/world",
      { minLevel = 3, maxLevel = 10, includeUnknown = true }, runtime)
    Harness.assertEqual(200, status)
    Harness.assertEqual(3, result.low)
    Harness.assertTrue(result.unknown)
    Harness.assertFalse(result.pvp)
    status, result = api.Handle("/api/world",
      { minLevel = 3, maxLevel = 10, includeUnknown = true,
        state = { faction = "Alliance" } }, runtime)
    Harness.assertEqual(200, status)
    Harness.assertEqual("Alliance", result.state.faction)
    status, result = api.Handle("/api/world",
      { minLevel = 3, maxLevel = 10, includeUnknown = true, includePvP = true }, runtime)
    Harness.assertEqual(200, status)
    Harness.assertTrue(result.pvp)
    status = api.Handle("/api/world",
      { minLevel = 3, maxLevel = 10, includeUnknown = true, includePvP = "true" }, runtime)
    Harness.assertEqual(400, status)
    status = api.Handle("/api/world",
      { minLevel = 10, maxLevel = 3, includeUnknown = false }, runtime)
    Harness.assertEqual(400, status)
    status = api.Handle("/api/world", { minLevel = 1, maxLevel = 5 }, runtime)
    Harness.assertEqual(400, status)
    status = api.Handle("/api/world",
      { minLevel = 1, maxLevel = 5, includeUnknown = false, state = "Alliance" }, runtime)
    Harness.assertEqual(400, status)
  end)

  Harness.test("optimizer map retains candidates while a plan job is running", function()
    local isolated = dofile(ADDON_DIR .. "\\offline\\fakewow_web_api.lua")
    local callback, count = nil, 0
    local runtime = {
      begin_plan = function(_, _, options)
        callback = options.onSearchEvent
        return { Step = function()
          count = count + 1
          if count == 1 then
            callback({ type = "mapLocations", reset = true, origin = { c = 0, x = 1, y = 2 },
              tasks = { { routeKey = "a", task = "Initial", kind = "objective", questID = 235,
                objectiveText = "Collect livers", targetName = "Goretusk", progressText = "1/8",
                points = { { c = 0, x = 3, y = 4 } } } } })
          elseif count == 2 then
            callback({ type = "mapLocations", tasks = {
              { routeKey = "a", points = { { c = 0, x = 3, y = 4, targetName = "Young Goretusk" },
                { c = 0, x = 5, y = 6 } } },
              { routeKey = "b", task = "Discovered", points = { { c = 0, x = 7, y = 8 } } },
            } })
          else
            callback({ type = "incumbent", path = { { routeKey = "b", point = { c = 0, x = 7, y = 8 } } } })
          end
          return { done = false }
        end, Cancel = function() end }
      end,
      get_world_geometry = function()
        return { { id = "Azeroth", continent = 0, aspect = 1,
          worldBounds = { 100, 0, 100, 0 }, boundaries = {} } }
      end,
    }
    local status, response = isolated.Handle("/api/plan",
      { state = "TTFW2:test", captureSearchEvents = true }, runtime)
    Harness.assertEqual(200, status)
    status, response = isolated.Handle("/api/world-geometry", nil, runtime)
    Harness.assertEqual(200, status)
    Harness.assertEqual("ready", response.status)
    Harness.assertEqual(1, #response.maps)
    isolated.StepJob(0)
    status, response = isolated.Handle("/api/plan/map", nil, runtime)
    Harness.assertEqual(200, status)
    Harness.assertEqual("ready", response.status)
    Harness.assertEqual(1, #response.tasks)
    Harness.assertEqual(1, response.revision)
    isolated.StepJob(0)
    isolated.StepJob(0)
    status, response = isolated.Handle("/api/plan/map", nil, runtime)
    Harness.assertEqual("ready", response.status)
    Harness.assertEqual(3, response.revision)
    Harness.assertEqual(2, #response.tasks)
    Harness.assertEqual(2, #response.tasks[1].points)
    Harness.assertEqual("Young Goretusk", response.tasks[1].points[1].targetName)
    Harness.assertEqual(235, response.tasks[1].questID)
    Harness.assertEqual("Collect livers", response.tasks[1].objectiveText)
    Harness.assertEqual("Goretusk", response.tasks[1].targetName)
    Harness.assertEqual("1/8", response.tasks[1].progressText)
    Harness.assertEqual("b", response.bestPath[1].routeKey)
    status, response = isolated.Handle("/api/plan/events", { after = 0 }, runtime)
    Harness.assertEqual(3, response.mapRevision)
  end)

  Harness.test("finishing a paused plan keeps its route while cancellation discards it", function()
    local isolated = dofile(ADDON_DIR .. "\\offline\\fakewow_web_api.lua")
    local runtime = {
      begin_plan = function()
        local finished, cancelled = false, false
        return {
          Finish = function() finished = true end,
          Cancel = function() cancelled = true end,
          Step = function()
            if cancelled then return { done = true, cancelled = true } end
            if finished then
              return { done = true, snapshot = { route = { { routeKey = "best" } } } }
            end
            return { done = false }
          end,
        }
      end,
    }
    local status, result = isolated.Handle("/api/plan", { state = "TTFW2:test" }, runtime)
    Harness.assertEqual(200, status)
    status, result = isolated.Handle("/api/plan/pause", {}, runtime)
    Harness.assertEqual("paused", result.job.status)
    status, result = isolated.Handle("/api/plan/finish", {}, runtime)
    Harness.assertEqual(200, status)
    Harness.assertEqual("running", result.job.status)
    isolated.StepJob(0)
    status, result = isolated.Handle("/api/plan/job", nil, runtime)
    Harness.assertEqual("done", result.job.status)
    Harness.assertEqual("best", result.job.planSnapshot.route[1].routeKey)

    isolated.Handle("/api/plan", { state = "TTFW2:test" }, runtime)
    isolated.Handle("/api/plan/pause", {}, runtime)
    isolated.Handle("/api/plan/cancel", {}, runtime)
    isolated.StepJob(0)
    status, result = isolated.Handle("/api/plan/job", nil, runtime)
    Harness.assertEqual("cancelled", result.job.status)
    Harness.assertNil(result.job.planSnapshot)
  end)

  Harness.test("optimizer job retains its trace when stopped and reports proof", function()
    local isolated = dofile(ADDON_DIR .. "\\offline\\fakewow_web_api.lua")
    local callback, cancelled, exact = nil, false, false
    local runtime = {
      begin_plan = function(_, _, options)
        callback, cancelled = options.onSearchEvent, false
        return {
          Step = function()
            if cancelled then return { done = true, cancelled = true } end
            callback({ type = "incumbent", path = { { routeKey = "best" } } })
            if exact ~= nil then
              return { done = true, snapshot = { summary = { goalSearch = { exact = exact } } } }
            end
            return { done = false }
          end,
          Cancel = function() cancelled = true end,
        }
      end,
    }
    for _, proven in ipairs({ false, true }) do
      exact = proven
      local status = isolated.Handle("/api/plan",
        { state = "TTFW2:test", captureSearchEvents = true }, runtime)
      Harness.assertEqual(200, status)
      isolated.StepJob(0)
      local _, result = isolated.Handle("/api/plan/events", { after = 0 }, runtime)
      Harness.assertEqual(proven, result.exact)
    end
    exact = nil
    local status = isolated.Handle("/api/plan",
      { state = "TTFW2:test", captureSearchEvents = true }, runtime)
    Harness.assertEqual(200, status)
    isolated.StepJob(0)
    status = isolated.Handle("/api/plan/pause", {}, runtime)
    Harness.assertEqual(200, status)
    status = isolated.Handle("/api/plan/cancel", {}, runtime)
    Harness.assertEqual(200, status)
    isolated.StepJob(0)
    local _, result = isolated.Handle("/api/plan/events", { after = 0 }, runtime)
    Harness.assertEqual("cancelled", result.status)
    Harness.assertEqual("incumbent", result.events[2].type)
    Harness.assertEqual("best", result.events[2].path[1].routeKey)
    Harness.assertEqual("finished", result.events[#result.events].type)
  end)

  Harness.test("Lua planner service previews FakeWoW actions", function()
    local states = service.LoadNamedStates()
    local result = service.RunRouteAnalysis(states.v2_obres_issue, {
      actions = { { type = "setCombat", inCombat = true } },
      previewOnly = true,
    })
    Harness.assertEqual("preview", result.summary.status)
    Harness.assertEqual(1, result.summary.actionCount)
    Harness.assertTrue(result.finalState.inCombat)
    Harness.assertEqual("PLAYER_REGEN_DISABLED", result.simulation[1].events[1].name)
    Harness.assertTrue(type(result.stateSnapshot.stateExport) == "string")
  end)

  Harness.test("Lua web API validates state exports and planning horizons", function()
    local states = service.LoadNamedStates()
    local payload = json.decode('{"state":"  TTFW2:encoded-state  ","actions":[],'
    .. '"settings":{"constraints":{"planningHorizonLevels":5}}}')
    local state, actions, settings = api.ValidateRequest(payload)
    Harness.assertEqual("TTFW2:encoded-state", state)
    Harness.assertEqual(0, #actions)
    Harness.assertEqual(5, settings.constraints.planningHorizonLevels)

    local invalid = json.decode('{"state":"TTFW2:encoded-state",'
      .. '"settings":{"constraints":{"planningHorizonLevels":6}}}')
    local ok, err = pcall(api.ValidateRequest, invalid)
    Harness.assertFalse(ok)
    Harness.assertEqual(400, err.status)
    Harness.assertStringContains(err.message, "Planning horizon")
    local tooManyActions = json.util.InitArray({})
    for index = 1, 501 do tooManyActions[index] = { type = "setCombat" } end
    ok, err = pcall(api.ValidateRequest, {
      state = "TTFW2:encoded-state",
      actions = tooManyActions,
    })
    Harness.assertFalse(ok)
    Harness.assertEqual(400, err.status)
    Harness.assertStringContains(err.message, "At most 500 actions")
    Harness.assertTrue(type(states.lvl1human) == "string")
  end)

  Harness.test("offline JSON output keeps empty search paths and event lists as arrays", function()
    local output = dofile(ADDON_DIR .. "\\offline\\json_output.lua")
    local value = {
      candidateExport = {
        limitations = {},
        nodes = { { prerequisiteQuestIDs = {} } },
        precedence = {},
        precedenceAny = {},
        questIDs = {},
      },
      run = {
        events = {},
        title = "Quote \" slash \\ newline\n",
        activeBranch = {
          actions = {},
          choiceCursor = {
            remainingCandidates = {},
            remainingTravelChoices = {},
          },
        },
        currentEvent = { path = {} },
      },
    }
    local chunks = {}
    output.EncodeTo(value, { write = function(_, part) chunks[#chunks + 1] = part end })
    for _, encoded in ipairs({ output.Encode(value), table.concat(chunks) }) do
      local decoded = json.decode(encoded)
      local cursor = decoded.run.activeBranch.choiceCursor
      Harness.assertEqual(value.run.title, decoded.run.title)
      Harness.assertTrue(json.util.IsArray(decoded.run.events))
      Harness.assertTrue(json.util.IsArray(decoded.run.activeBranch.actions))
      Harness.assertTrue(json.util.IsArray(cursor.remainingCandidates))
      Harness.assertTrue(json.util.IsArray(cursor.remainingTravelChoices))
      Harness.assertTrue(json.util.IsArray(decoded.run.currentEvent.path))
      local candidateExport = decoded.candidateExport
      Harness.assertTrue(json.util.IsArray(candidateExport.limitations))
      Harness.assertTrue(json.util.IsArray(candidateExport.nodes[1].prerequisiteQuestIDs))
      Harness.assertTrue(json.util.IsArray(candidateExport.precedence))
      Harness.assertTrue(json.util.IsArray(candidateExport.precedenceAny))
      Harness.assertTrue(json.util.IsArray(candidateExport.questIDs))
    end
  end)

  Harness.test("Lua QuestieDB bridge decodes base64 and CBOR values", function()
    local function fromHex(value)
      return (value:gsub("..", function(byte)
        return string.char(tonumber(byte, 16))
      end))
    end
    Harness.assertEqual("hello", codec.DecodeBase64("aGVsbG8="))
    local decoded = codec.DeserializeCBOR(fromHex("a2616101616282f5f6"))
    Harness.assertEqual(1, decoded.a)
    Harness.assertTrue(decoded.b[1])
    Harness.assertNil(decoded.b[2])
    Harness.assertEqual(1.5, codec.DeserializeCBOR(fromHex("f93e00")))
    Harness.assertEqual(1.5, codec.DeserializeCBOR(fromHex("fa3fc00000")))
    Harness.assertEqual(1.5, codec.DeserializeCBOR(fromHex("fb3ff8000000000000")))
  end)

  if type(FAKEWOW_STATE_EXPORT) == "string" and FAKEWOW_STATE_EXPORT ~= "" then
    Harness.test("Lua planner service replays a supplied in-game state export", function()
      local result = service.RunRouteAnalysis(FAKEWOW_STATE_EXPORT, {
        previewOnly = true,
      })
      Harness.assertEqual("preview", result.summary.status)
      Harness.assertTrue(type(result.finalState) == "table")
      Harness.assertTrue(result.input.format == "TTFW1" or result.input.format == "TTFW2")
    end)
  end

  if RUN_REAL_DATA_TESTS == true then
    -- Search fixtures exclude quests without baked walking coverage.
    local uncoveredZephrasQuests = {
      ["92460"] = "Coming of Age", ["92461"] = "Harmony in Balance",
      ["92462"] = "Infestation Investigation", ["92463"] = "The Cirrusfly Queen",
      ["92464"] = "Elemental Unrest", ["92465"] = "Agitators",
      ["92532"] = "The Warrior's Path", ["94414"] = "The Anchors of Zephras",
    }
    Harness.test("world map catalog uses installed quest data independently of state", function()
      local runtime = sharedRuntime
      local result = runtime:get_world_catalog(1, 10, false)
      local kinds, letterDrop = {}, nil
      for _, task in ipairs(result.tasks) do
        if task.questID == 6 then
          kinds[task.kind] = task
          Harness.assertTrue(task.questLevel >= 1 and task.questLevel <= 10)
        elseif task.questID == 123 and task.kind == "pickup" then
          for _, point in ipairs(task.points) do
            if point[8] == "QuestieDB: item Gold Pickup Schedule (#1307) from NPC drop (#97)" then
              letterDrop = point
              break
            end
          end
        end
      end
      Harness.assertNotNil(kinds.pickup)
      Harness.assertNotNil(kinds.turnin)
      Harness.assertNotNil(kinds.objective)
      local researchRange = runtime:get_world_catalog(1, 62, false)
      local goretusk
      for _, task in ipairs(researchRange.tasks) do
        Harness.assertTrue(task.questID ~= 7025, "Winter Veil quest must be excluded")
        Harness.assertTrue(task.questID ~= 7081, "tagged PvP quest must be excluded")
        Harness.assertTrue(task.questID ~= 7863, "untagged battleground-category quest must be excluded")
        if task.questID == 22 and task.kind == "objective" then goretusk = task end
      end
      Harness.assertNotNil(goretusk)
      local bookgiverPickup
      for _, task in ipairs(researchRange.tasks) do
        if task.questID == 78127 and task.kind == "pickup" then
          bookgiverPickup = task
          break
        end
      end
      Harness.assertNotNil(bookgiverPickup,
        "bookgiver quests use their shared NPC starter")
      Harness.assertStringContains(bookgiverPickup.points[1][8],
        "QuestieDB: NPC (#")
      local selected = researchRange.travelPaths["22"][2]
      local mobID, selectedSource
      for _, point in ipairs(goretusk.points) do
        if point[1] == selected[1] and point[2] == selected[2] and point[3] == selected[3] then
          mobID = tonumber((point[8] or ""):match("NPC drop %(#(%d+)%)$"))
          if mobID then selectedSource = point[8]; break end
        end
      end
      Harness.assertNotNil(mobID, "the selected Goretusk point identifies its drop source")
      runtime:get_state(service.LoadNamedStates().lvl1human)
      local addon = runtime._runtime.Addon()
      local target = addon.QuestieSources.MobExperienceInfo({ mobID }, 723)[1]
      Harness.assertNotNil(target.dropRatePercent)
      local info = researchRange.sourceInfo[selectedSource]
      Harness.assertEqual("npc", info.entityKind)
      Harness.assertEqual(mobID, info.entityID)
      Harness.assertEqual(723, info.items[1].id)
      Harness.assertEqual(target.dropRatePercent, info.dropRatePercent)
      local stop = { kind = "objective", objectiveTaskType = "collect",
        objectiveCurrent = 0, objectiveCurrentKnown = true, objectiveRequired = 8,
        mobXPRequireTargetID = true, mobXPTargets = { target }, point = { recordID = mobID } }
      local expectedActivity = addon.QuestXPProjection.EstimateStopTaskSeconds(stop, 12)
      Harness.assertTrue(math.abs(goretusk.activitySeconds - expectedActivity) < 0.000001,
        "the map includes the selected mob's drop-rate and level estimates")
      Harness.assertTrue(math.abs(goretusk.completionSeconds
        - goretusk.travelSeconds - expectedActivity) < 0.000001)
      Harness.assertTrue(researchRange.excluded.hidden > 0)
      Harness.assertTrue(researchRange.excluded.repeatable > 0)
      Harness.assertTrue(researchRange.excluded.pvp > 0)
      for level, questID in pairs({ [34] = 7863, [60] = 7081 }) do
        local withPvP = runtime:get_world_catalog(level, level, false, true)
        local found = false
        for _, task in ipairs(withPvP.tasks) do
          if task.questID == questID then found = true end
          Harness.assertTrue(task.questID ~= 7025, "including PvP must not restore hidden event quests")
        end
        Harness.assertTrue(found, "PvP option must restore quest #" .. questID)
      end
      Harness.assertTrue(type(kinds.pickup.travelSeconds) == "number" and kinds.pickup.travelSeconds > 0)
      Harness.assertEqual(kinds.pickup.travelSeconds, kinds.objective.travelSeconds)
      local path = result.travelPaths["6"]
      Harness.assertNotNil(path)
      Harness.assertTrue(#path >= 3)
      local function containsPoint(task, point)
        for _, candidate in ipairs(task.points) do
          if candidate[1] == point[1] and candidate[2] == point[2] and candidate[3] == point[3] then
            return true
          end
        end
        return false
      end
      Harness.assertTrue(containsPoint(kinds.pickup, path[1]))
      Harness.assertTrue(containsPoint(kinds.turnin, path[#path]))
      Harness.assertTrue(#kinds.pickup.points > 0)
      Harness.assertEqual("Azeroth", kinds.pickup.points[1][1])
      Harness.assertStringContains(kinds.pickup.points[1][8], "QuestieDB: NPC")
      Harness.assertNotNil(letterDrop)
      Harness.assertEqual("Riverpaw Runt", letterDrop[7])
      Harness.assertEqual(1429, letterDrop[4])
      Harness.assertTrue(#result.maps > 0)
      local elwynn, worldNetworks
      worldNetworks = {}
      for _, map in ipairs(result.maps) do
        if map.walkNetwork then worldNetworks[map.id] = map.walkNetwork end
        for _, boundary in ipairs(map.boundaries) do
          if boundary.mapID == 1429 then elwynn = boundary.name end
        end
      end
      Harness.assertEqual("Elwynn Forest", elwynn)
      Harness.assertTrue(#worldNetworks.Azeroth.nodes > 2000)
      Harness.assertTrue(#worldNetworks.Kalimdor.nodes > 2000)
      Harness.assertTrue(#worldNetworks["2991"].nodes > 0)
      Harness.assertTrue(#worldNetworks["2991"].edges > 0)
      Harness.assertEqual(7, worldNetworks.Azeroth.baseSpeed)
      Harness.assertEqual(0, #worldNetworks.Azeroth.edges % 3)
      Harness.assertEqual(1, worldNetworks.Azeroth.edges[1])
      Harness.assertEqual(2, worldNetworks.Azeroth.edges[2])
      Harness.assertEqual(28, worldNetworks.Azeroth.edges[3])
      for _, task in ipairs(researchRange.tasks) do
        for _, point in ipairs(task.points or {}) do
          Harness.assertFalse(tostring(point[8]):find(
            "OneForAll: library book coordinates", 1, true) ~= nil,
            "book locations must come from the ordinary QuestieDB pipeline")
        end
      end
      local snapshot = runtime:get_state(service.LoadNamedStates().lvl1human)
      Harness.assertTrue(type(snapshot.stateExport) == "string")
    end)

    local runtime = sharedRuntime
    Harness.test("character-scoped world catalog uses shared master task resolution", function()
      local state = {
        faction = "Alliance",
        race = "Human",
        class = "PALADIN",
        level = 10,
      }
      local result = runtime:get_world_catalog(1, 10, false, false, state)
      Harness.assertTrue(type(result.eligibleQuestIDs) == "table",
        "the selected character snapshot reaches the world catalog")
      local eligible = {}
      for _, questID in ipairs(result.eligibleQuestIDs) do eligible[questID] = true end
      local hasHerbalismQuest = false
      for _, task in ipairs(result.tasks or {}) do
        if tonumber(task.questID) == 97968 then
          hasHerbalismQuest = true
          break
        end
      end
      Harness.assertTrue(hasHerbalismQuest,
        "the catalog fixture includes Camping 101: Herbalism")
      Harness.assertFalse(eligible[97968] == true,
        "world hints exclude quests requiring an unlearned profession")
      Harness.assertTrue(eligible[1498] ~= true,
        "shared character availability excludes Path of Defense for an Alliance Paladin")
      Harness.assertTrue(#result.tasks > 0,
        "shared master quest-task plans still provide future-zone hints")
    end)

    Harness.test("offline Zephras coordinates match the observed live world", function()
      runtime:get_state(service.LoadNamedStates().lvl1human)
      local addon = runtime._runtime.Addon()
      local wow = addon.Ports.Get("wow")
      local world, point = wow.C_Map.GetWorldPosFromMapPos(2521,
        { GetXY = function() return 0.5, 0.5 end })
      Harness.assertEqual(2991, world)
      local x, y = point:GetXY()
      Harness.assertTrue(math.abs(x - 3102.0834960938) < 1)
      Harness.assertTrue(math.abs(y - 1450) < 1)
      local yards, source = addon.WalkNetwork.Yards(
        { c = world, x = x, y = y }, { c = world, x = x + 100, y = y })
      Harness.assertTrue(yards >= 100)
      Harness.assertEqual("road-approach-estimate", source)
      local geometry = runtime:get_world_geometry()
      local found
      for _, map in ipairs(geometry or {}) do
        if map.continent == 2991 then found = true; break end
      end
      Harness.assertTrue(found, "the optimizer map should include Zephras geometry")
    end)

    Harness.test("real Zephras quest connects to its recorded dock and planning starts", function()
      local state = service.LoadNamedStates().lvl1human
      local settings = { planTarget = { mode = "allTasks" },
        constraints = { planningHorizonLevels = 2 } }
      local preview = runtime:get_candidates(state, { settings = settings })
      local quest
      for _, candidate in ipairs(preview.candidates or {}) do
        if candidate.routeKey == "quest-accept:92460" then quest = candidate; break end
      end
      Harness.assertNotNil(quest, "Coming of Age should be a planning candidate")
      Harness.assertEqual(2991, quest.point.c)
      local addon = runtime._runtime.Addon()
      local yards, source = addon.WalkNetwork.Yards(
        { c = 2991, x = 1871.235050753385, y = 573.9767089044212 }, quest.point)
      Harness.assertTrue(type(yards) == "number" and yards > 0)
      Harness.assertEqual("road-approach-estimate", source)
      local ship
      for _, row in ipairs(addon.Ports.Get("mapwise").RoutePlanner:Data().ships) do
        if row.id == "nauticus-13" then ship = row; break end
      end
      Harness.assertNotNil(ship, "MapWise should provide the Alliance Zephras airship")
      local model = assert(addon.TravelTimeModel.Build({
        mapWiseData = { nodes = {}, ships = { ship } },
        playerFaction = "Alliance", flightPathProfile = { knownFlightPaths = {} },
        movement = { { name = "Walk", speed = 7, cast = 0 } },
      }))
      local seconds = model.travelTime(ship.stops[2], quest.point)
      local legs = model.travelPath(ship.stops[2], quest.point)
      Harness.assertTrue(seconds < addon.TravelTimeModel.UNREACHABLE_TRAVEL_TIME)
      Harness.assertEqual("zeppelin", legs[1].k)
      Harness.assertEqual(0, legs[1].a.c)
      Harness.assertEqual(2991, legs[1].b.c)
      Harness.assertTrue(seconds > legs[1].s, "the route includes walking on Zephras")
      local snapshot = runtime:build_plan(service.LoadNamedStates().lvl1human, {
        maxExpansions = 2, settings = settings,
      })
      Harness.assertEqual("rebuilt", snapshot.status)
      Harness.assertTrue(#snapshot.route > 0)
      Harness.assertEqual(2, snapshot.summary.goalSearch.maxExpansions)
      Harness.assertNil(snapshot.summary.goalSearch.searchTree)
    end)

    Harness.test("reported quest locations pass travel preflight from the connected mainland", function()
      runtime:get_state(service.LoadNamedStates().lvl1human)
      local addon = runtime._runtime.Addon()
      local stops = {}
      for _, row in ipairs({
        { 3182, "starts", "availableQuest" },
        { 3201, "turnIns", "turnin" },
      }) do
        local plan = assert(addon.MasterDataCatalog.GetQuestTaskData(row[1]))
        local point = plan[row[2]][1].positions[1]
        stops[#stops + 1] = {
          questID = row[1], kind = row[3], point = point,
          routeKey = row[3] .. ":" .. row[1],
        }
      end
      local origin = addon.Ports.Get("mapwise").RoutePlanner:Data().tram.b
      local model = assert(addon.TravelTimeModel.Build({
        mapWiseData = { nodes = {} }, playerFaction = "Alliance",
        flightPathProfile = { knownFlightPaths = {} },
        movement = { { name = "Walk", speed = 7, cast = 0 } },
      }))
      local valid, failure = addon.TravelTimeModel.ValidateStops(
        stops, origin, model.travelTime, { fixedPoints = true })
      Harness.assertTrue(valid, failure)
    end)

    Harness.test("Lua candidate distances match live Forever world coordinates", function()
      local preview = runtime:get_candidates(service.LoadNamedStates().lvl1human)
      local willem, distant, nearest
      for _, candidate in ipairs(preview.candidates) do
        if candidate.routeKey == "quest-accept:783" then willem = candidate end
        if candidate.routeKey == "quest-accept:179" then distant = candidate end
        if type(candidate.estimatedTravelSeconds) == "number"
          and (not nearest
            or candidate.estimatedTravelSeconds < nearest.estimatedTravelSeconds) then
          nearest = candidate
        end
      end
      Harness.assertNotNil(willem)
      Harness.assertNotNil(distant)
      -- User-confirmed Forever C_Map probe: UI map 1429 at (0.4817, 0.4294).
      Harness.assertEqual(0, willem.point.c)
      Harness.assertTrue(math.abs(willem.point.x - (-8933.465)) < 0.05)
      Harness.assertTrue(math.abs(willem.point.y - (-136.484)) < 0.05)
      Harness.assertTrue(willem.estimatedTravelSeconds > 0
        and willem.estimatedTravelSeconds < 3,
        "Willem should be a short walk from the exported Northshire position.")
      Harness.assertEqual("quest-accept:783", nearest.routeKey)
      Harness.assertTrue(distant.estimatedTravelSeconds > willem.estimatedTravelSeconds)
      Harness.assertTrue(distant.estimatedTravelSeconds >= 15 * 60,
        "Quest 179 should be at least 15 minutes from the level-1 Human Warrior.")
      Harness.assertEqual(-8940.701171875, preview.stateSnapshot.state.worldPosition.x)
      Harness.assertEqual(-129.85125732421875, preview.stateSnapshot.state.worldPosition.y)
    end)

    Harness.test("lvl48 routes Frost Oil through the static Auction House fallback", function()
      -- 3372/3566 follow Dwarven Justice and 97029 is chained to The Ancient
      -- Hilt; prerequisite quests are kept despite the planning window.
      local result = runtime:get_quest_tasks(service.LoadNamedStates().lvl48, { 713 })
      local frostOilTask, missingFrostOil = nil, false
      for _, stop in ipairs(result.stops or {}) do
        if tonumber(stop.questID) == 713 and stop.kind == "objective"
          and tostring(stop.objectiveText):find("Frost Oil", 1, true) then
          frostOilTask = stop
        end
      end
      for _, row in ipairs(result.unmapped or {}) do
        local task = type(row) == "table" and row.task or {}
        if tonumber(task.questID) == 713
          and tostring(task.objectiveText):find("Frost Oil", 1, true) then
          missingFrostOil = true
        end
      end
      Harness.assertFalse(missingFrostOil, "the Frost Oil objective is no longer unmapped")
      Harness.assertNotNil(frostOilTask, "the quest task snapshot includes the Frost Oil objective")
      local hasAuctionHouseCandidate = false
      for _, point in ipairs(frostOilTask.routeCandidates or frostOilTask.points or {}) do
        if point.itemSourceCategory == "auctionHouse" then
          hasAuctionHouseCandidate = true
          break
        end
      end
      Harness.assertTrue(hasAuctionHouseCandidate,
        "the Frost Oil objective has a routeable Auction House location")
    end)

    Harness.test("required repeatable child quests keep their parent quest routeable", function()
      -- Bitter Rivals (310) needs repeatable children 308 and 403 handed in;
      -- Questie's IsRepeatable must not drop their goal-discovery starters.
      local preview = runtime:get_candidates(service.LoadNamedStates()["310_311_unmapped"])
      local routeableQuestIDs = {}
      for _, candidate in ipairs(preview.candidates or {}) do
        local stop = type(candidate.stop) == "table" and candidate.stop or {}
        local questID = tonumber(stop.questID)
        if questID then routeableQuestIDs[questID] = true end
      end
      local foundRouteableParent = routeableQuestIDs[310] or routeableQuestIDs[311]
      Harness.assertTrue(foundRouteableParent,
        "Bitter Rivals or its parent quest remains routeable; found: "
          .. table.concat((function()
            local ids = {}
            for id in pairs(routeableQuestIDs) do ids[#ids + 1] = id end
            table.sort(ids)
            for index, id in ipairs(ids) do ids[index] = tostring(id) end
            return ids
          end)(), ","))
    end)

    Harness.test("dead-end state plans whole quests: children, hidden children, held items", function()
      local state = service.LoadNamedStates()["dead-end"]
      -- A high-level character decodes much more master data; a separate
      -- runtime releases it for the following specs.
      local runtime = service.NewRuntime()
      runtime:get_state(state)
      local addon = runtime._runtime.Addon()
      local configure = addon.GoalQuestDiscovery.Configure
      local seedStops, discovery
      addon.GoalQuestDiscovery.Configure = function(api, stops, ...)
        seedStops = stops
        local result, err = configure(api, stops, ...)
        discovery = result
        return result, err
      end
      local ok, preview = pcall(runtime.get_candidates, runtime, state)
      addon.GoalQuestDiscovery.Configure = configure
      Harness.assertTrue(ok, tostring(preview))
      local byKey = {}
      for _, stop in ipairs(seedStops) do byKey[stop.routeKey] = stop end
      for _, stop in ipairs(discovery.conditionalStops) do byKey[stop.routeKey] = stop end
      local function requires(key, dependency)
        for _, required in ipairs(byKey[key].requiredStopKeys or {}) do
          if required == dependency then return true end
        end
        return false
      end
      -- 1190 needs repeatable child 1191, which is discovered for a quest that
      -- is not yet available rather than only for initial parents.
      Harness.assertNotNil(byKey["quest-turnin:1191"])
      Harness.assertTrue(requires("quest-turnin:1190", "quest-turnin:1191"))
      -- Questie hides 1119's child 1127, so it is not a requirement.
      Harness.assertNotNil(byKey["quest-turnin:1119"])
      Harness.assertFalse(requires("quest-turnin:1119", "quest-turnin:1127"))
      -- Sweet Amber (50) gets its Truesilver Bar step even though the bar is
      -- already in the bags; held items are allocated during the search.
      local amber = byKey["quest-objective:50:goal:1:1"]
      Harness.assertNotNil(amber)
      Harness.assertEqual(6037, amber.objectiveItemID)
      Harness.assertTrue(requires("quest-turnin:50", "quest-objective:50:goal:1:1"))
      Harness.assertFalse(tostring(preview.searchInfo.discoveryWarning)
        :find("excluded before planning", 1, true) ~= nil,
        tostring(preview.searchInfo.discoveryWarning))
      runtime, addon, seedStops, discovery, byKey, preview = nil
      collectgarbage("collect")
    end)

    Harness.test("all-task first solutions go beyond 50 actions without backtracking", function()
      local function build(seedWithGreedy)
        return runtime:build_plan(service.LoadNamedStates().lvl1human, {
          firstSolutionOnly = true,
          searchAlgorithm = "depthFirst",
          seedWithGreedy = seedWithGreedy,
          settings = {
            planTarget = { mode = "allTasks" },
            constraints = { planningHorizonLevels = 2 },
            availableQuestBlacklist = uncoveredZephrasQuests,
            seedWithGreedy = true,
          },
        })
      end
      -- Ungrouped, the route is longer than the former 50-action default, and
      -- the greedy first branch reaches the goal without backtracking.
      local snapshot = build(false)
      Harness.assertEqual("rebuilt", snapshot.status, snapshot.message)
      Harness.assertEqual("bestFound", snapshot.summary.goalSearch.status)
      Harness.assertNil(snapshot.summary.goalSearch.taskGrouping)
      Harness.assertTrue(snapshot.summary.goalSearch.firstSolutionOnly)
      Harness.assertFalse(snapshot.summary.goalSearch.seedWithGreedy)
      Harness.assertTrue(snapshot.summary.goalSearch.partial ~= true)
      Harness.assertTrue(#snapshot.route > 50, tostring(#snapshot.route))
      -- One expansion per action plus the root node means no backtracking.
      Harness.assertTrue(snapshot.summary.goalSearch.expandedStates <= #snapshot.route + 1,
        "first branch backtracked: " .. tostring(snapshot.summary.goalSearch.expandedStates))
      Harness.assertEqual(#snapshot.route + 1, #snapshot.stateSnapshots)

      local seeded = runtime:build_plan(service.LoadNamedStates().lvl1human, {
        searchAlgorithm = "aStar",
        seedWithGreedy = true,
        maxExpansions = 100,
        captureSearchTree = true,
        settings = {
          planTarget = { mode = "allTasks" },
          constraints = { planningHorizonLevels = 2 },
          availableQuestBlacklist = uncoveredZephrasQuests,
        },
      })
      Harness.assertTrue(seeded.summary.goalSearch.seedWithGreedy)
      Harness.assertTrue(seeded.summary.goalSearch.seedExpandedStates > 0)
      Harness.assertTrue(seeded.summary.goalSearch.totalExpandedStates <= 100)
    end)

    Harness.test("Lua source filters exclude mob-drop starters from planner candidates", function()
      local state = service.LoadNamedStates().lvl1human
      local function candidateFor(preview, questID)
        for _, candidate in ipairs(preview.candidates or {}) do
          if candidate.stop.questID == questID then return candidate end
        end
      end
      local baselineSettings = { constraints = { planningHorizonLevels = 4 } }
      local status, initial = api.Handle("/api/candidates", {
        state = state, settings = baselineSettings,
      }, runtime)
      Harness.assertEqual(200, status, initial.error)
      Harness.assertNotNil(candidateFor(initial.candidatePreview, 91741),
        "Nibbled-On Book starts from the mob-dropped item 247834.")
      local filters = { availableQuestMobDrops = false, availableQuestNPC = true }
      local settings = {
        goalFilters = filters,
        constraints = { planningHorizonLevels = 4 },
      }
      local excluded
      status, excluded = api.Handle("/api/candidates", {
        state = state, settings = settings,
      }, runtime)
      Harness.assertEqual(200, status, excluded.error)
      Harness.assertNil(candidateFor(excluded.candidatePreview, 91741))
      Harness.assertNotNil(candidateFor(excluded.candidatePreview, 783),
        "disabling mob drops must preserve enabled NPC starters")
      Harness.assertFalse(excluded.stateSnapshot.state.plannerSettings
        .goalFilters.availableQuestMobDrops)

      local discovery
      status, discovery = api.Handle("/api/goals", {
        state = state, settings = settings, goalFilters = filters,
      }, runtime)
      Harness.assertEqual(200, status, discovery.error)
      for _, goal in ipairs(discovery.goalSnapshot.goals) do
        Harness.assertTrue(goal.id ~= "quest:91741",
          "goal discovery and planner candidates must use the same source selection")
      end

      filters.availableQuestMobDrops = true
      local restored
      status, restored = api.Handle("/api/candidates", {
        state = state, settings = settings,
      }, runtime)
      Harness.assertEqual(200, status, restored.error)
      Harness.assertNotNil(candidateFor(restored.candidatePreview, 91741),
        "reenabling mob drops must invalidate the filtered candidate cache")
    end)

    Harness.test("Goretusk objective candidate uses the selected mob drop rate", function()
      local snapshot = runtime:get_state(service.LoadNamedStates().lvl1human, {
        actions = {
          { type = "levelUp", level = 10 },
          { type = "acceptQuest", questID = 22, quest = { title = "Goretusk Liver Pie" },
            objectives = { [1] = { current = 0, required = 8, complete = false } } },
        },
      })
      local preview = runtime:get_candidates(snapshot.stateExport, {
        settings = {
          questObjectiveFallback = "farming",
          constraints = { planningHorizonLevels = 4 },
        },
      })
      local candidate
      for _, row in ipairs(preview.candidates) do
        if row.routeKey == "quest-objective:22:goal:1:1" then candidate = row; break end
      end
      Harness.assertNotNil(candidate)
      Harness.assertNotNil(candidate.point.dropNPCID)
      local addon = runtime._runtime.Addon()
      local targets = addon.QuestieSources.MobExperienceInfo({ candidate.point.dropNPCID }, 723)
      Harness.assertNotNil(targets[1].dropRatePercent)
      local stop = { objectiveTaskType = "collect", mobXPRequireTargetID = true,
        mobXPTargets = targets, point = candidate.point }
      local multiplier = addon.QuestXPProjection.MobLevelTimeMultiplier(stop, 10)
      local expected = 8 * 100 / targets[1].dropRatePercent * 60 * multiplier
      Harness.assertTrue(math.abs(candidate.estimatedTaskSeconds - expected) < 0.000001,
        "the selected source's drop rate must price the candidate")
      Harness.assertTrue(candidate.estimatedTaskSeconds > 8 * 60)
    end)

    Harness.test("Lua web planner skips unsupported pickups but routes logged quests", function()
      local state = service.LoadNamedStates().lvl1human
      local options = { settings = {
        constraints = { planningHorizonLevels = 1 },
        goalFilters = { pvpQuests = true },
      } }
      local excluded = {
        [5805] = true, [7790] = true, [8565] = true, [92067] = true, [93162] = true,
        [98898] = true, [97271] = true,
      }
      local preview = runtime:get_candidates(state, options)
      local available = {}
      for _, candidate in ipairs(preview.candidates) do available[candidate.routeKey] = true end
      Harness.assertTrue(available["quest-accept:783"] == true, "mapped pickups should still be available")
      for questID in pairs(excluded) do
        Harness.assertNil(available["quest-accept:" .. questID], "unexpected pickup #" .. questID)
      end
      for _, group in ipairs(preview.unmapped) do
        for _, row in ipairs(group.items) do
          Harness.assertFalse(row.task ~= nil and excluded[row.task.questID] == true,
            "skipped pickups should not be listed as mapping failures")
        end
      end
      local discovered = runtime:get_goals(state, options)
      Harness.assertTrue(#discovered.goals > 0)
      for _, goal in ipairs(discovered.goals) do
        Harness.assertTrue(goal.questID ~= 7790 and goal.questID ~= 8565,
          "Questie's blacklist applies even with PvP enabled")
        Harness.assertTrue(goal.questID ~= 98898,
          "The incomplete variant should not appear as a potential quest either")
      end
      local accepted = runtime:get_state(state, {
        actions = { { type = "acceptQuest", questID = 5805, objectives = {} } },
      })
      local active = runtime:get_candidates(accepted.stateExport, options)
      local turnIn
      for _, candidate in ipairs(active.candidates) do
        if candidate.routeKey == "quest-turnin:5805" then turnIn = candidate end
      end
      Harness.assertNotNil(turnIn, "a logged quest does not depend on a mapped starter")
    end)

    Harness.test("Forever hides Questie's inactive invasion and AQ War Effort quests", function()
      -- Lieutenant Nevell (NPC 16484) starts Scourge Invasion quest 9261;
      -- QuestieDB.IsDoable hides InvasionQuests and AQWarEffortQuests on Forever.
      -- The filter is a static source rule, so one high-level character (where
      -- event quests would fall in the planning window) plus direct database
      -- checks covers it without scanning every saved state.
      local states = service.LoadNamedStates()
      local names = { "lvl48" }
      local blacklist
      local function inactiveEvent(questID)
        return blacklist.InvasionQuests[questID] or blacklist.AQWarEffortQuests[questID]
      end
      for _, name in ipairs(names) do
        local snapshot = runtime:get_tasks(states[name])
        blacklist = blacklist or runtime._runtime.Addon().Ports.Get("questie")
          :ImportModule("QuestieQuestBlacklist")
        local questTasks = 0
        for _, task in ipairs(snapshot.tasks or snapshot) do
          if task.questID then
            questTasks = questTasks + 1
            Harness.assertNil(inactiveEvent(task.questID), name .. " task #" .. task.questID)
          end
        end
        Harness.assertTrue(questTasks > 0, name .. " should still offer quest tasks")
        for _, goal in ipairs(runtime:get_goals(states[name]).goals) do
          Harness.assertNil(goal.questID and inactiveEvent(goal.questID),
            name .. " goal #" .. tostring(goal.questID))
        end
      end
      local database = runtime._runtime.Addon().QuestieData.Database()
      for _, questID in ipairs({ 9260, 9261, 9262, 8811 }) do
        Harness.assertTrue(database.IsHidden(questID), "inactive event quest #" .. questID)
      end
    end)

    Harness.test("quest blacklist excludes pickup and active quest route tasks", function()
      local state = service.LoadNamedStates().lvl1human
      local options = { settings = {
        availableQuestBlacklist = { ["456"] = "The Balance of Nature" },
      } }
      local function hasCandidate(preview, routeKey)
        for _, candidate in ipairs(preview.candidates or {}) do
          if candidate.routeKey == routeKey then return true end
        end
        return false
      end
      local pickup = "quest-accept:456"
      local objective = "quest-objective:456:goal:1:1"
      local nextObjective = "quest-objective:456:goal:2:1"
      local turnIn = "quest-turnin:456"
      local baselineSettings = { constraints = { planningHorizonLevels = 4 } }
      Harness.assertTrue(hasCandidate(runtime:get_candidates(state, {
        settings = baselineSettings,
      }), pickup))
      Harness.assertFalse(hasCandidate(runtime:get_candidates(state, options), pickup))

      local accepted = runtime:apply_candidate(state, pickup, false, {
        settings = baselineSettings,
      })
      Harness.assertTrue(hasCandidate(runtime:get_candidates(accepted.stateExport, {
        settings = baselineSettings,
      }), objective))
      local filtered = runtime:get_candidates(accepted.stateExport, options)
      Harness.assertFalse(hasCandidate(filtered, objective))
      Harness.assertFalse(hasCandidate(filtered, nextObjective))
      Harness.assertNotNil(filtered.stateSnapshot.state.quests[456],
        "blacklisting must not abandon the accepted quest")
      Harness.assertTrue(hasCandidate(runtime:get_candidates(accepted.stateExport), objective),
        "removing the blacklist restores the active objective")

      local completed = runtime:apply_candidate(accepted.stateExport, objective, false, {
        settings = baselineSettings,
      })
      Harness.assertTrue(hasCandidate(runtime:get_candidates(completed.stateExport, {
        settings = baselineSettings,
      }), nextObjective))
      completed = runtime:apply_candidate(completed.stateExport, nextObjective, false, {
        settings = baselineSettings,
      })
      Harness.assertTrue(hasCandidate(runtime:get_candidates(completed.stateExport, {
        settings = baselineSettings,
      }), turnIn))
      Harness.assertFalse(hasCandidate(runtime:get_candidates(completed.stateExport, options), turnIn))
    end)

    Harness.test("Lua candidate previews remain reusable across actions and explicit undo", function()
      local state = service.LoadNamedStates().lvl1human
      local baselineSettings = { constraints = { planningHorizonLevels = 4 } }
      local preview = runtime:get_candidates(state, { settings = baselineSettings })
      local selected
      for _, candidate in ipairs(preview.candidates) do
        if candidate.routeKey == "quest-accept:179" then selected = candidate end
      end
      Harness.assertNotNil(selected)
      Harness.assertNil(selected.state)
      selected.actions = {}
      preview.candidates = {}
      local filtered = runtime:get_candidates(state, {
        settings = {
          goalFilters = { availableQuestNPC = false },
          constraints = { planningHorizonLevels = 4 },
        },
      })
      for _, candidate in ipairs(filtered.candidates) do
        Harness.assertTrue(candidate.routeKey ~= selected.routeKey)
      end
      runtime:get_candidates(state, { settings = baselineSettings })
      local status, response = api.Handle("/api/candidate/apply", {
        state = state, routeKey = selected.routeKey, hearthstone = false,
        settings = baselineSettings,
      }, runtime)
      Harness.assertEqual(200, status, response.error)
      local applied = response.stateSnapshot
      Harness.assertNotNil(applied.state.quests[179])
      local prefix = { { routeKey = selected.routeKey, hearthstone = false } }
      local prefixPreview = runtime:get_candidates(state, {
        prefix = prefix, settings = baselineSettings,
      })
      Harness.assertTrue(prefixPreview.stateSnapshot.state.quests[179],
        "candidate-prefix replay must reproduce the selected manual step")
      local prefixObjectiveFound = false
      for _, candidate in ipairs(prefixPreview.candidates) do
        if candidate.routeKey == "quest-objective:179:goal:1:1" then
          prefixObjectiveFound = true
        end
      end
      Harness.assertTrue(prefixObjectiveFound,
        "candidate-prefix replay must expose the same next action")
      local encode = dofile(ADDON_DIR .. "\\offline\\json_output.lua").Encode
      local entries = json.decode(encode(response)).stateSnapshot.questLog.entries
      Harness.assertTrue(json.util.IsArray(entries))
      local quest = entries[1]
      Harness.assertEqual(179, quest.questID)
      Harness.assertEqual("Dwarven Outfitters", quest.title)
      Harness.assertEqual(1, quest.requiredPlayerLevel)
      Harness.assertEqual(1, quest.questLevel)
      Harness.assertEqual(quest.requiredPlayerLevel, selected.stop.requiredPlayerLevel)
      Harness.assertEqual(quest.questLevel, selected.stop.questLevel)
      Harness.assertFalse(quest.readyToTurnIn)
      Harness.assertEqual(1, #quest.objectives)
      Harness.assertStringContains(quest.objectives[1].text, "Tough Wolf Meat")
      Harness.assertEqual(0, quest.objectives[1].current)
      Harness.assertEqual(8, quest.objectives[1].required)
      Harness.assertEqual(selected.point.x, applied.state.worldPosition.x)
      Harness.assertEqual(selected.point.y, applied.state.worldPosition.y)
      local nextPreview = runtime:get_candidates(applied.stateExport, {
        settings = baselineSettings,
      })
      local objectiveFound = false
      for _, candidate in ipairs(nextPreview.candidates) do
        Harness.assertTrue(candidate.routeKey ~= "quest-accept:179")
        if candidate.routeKey == "quest-objective:179:goal:1:1" then
          objectiveFound = true
          Harness.assertEqual(quest.requiredPlayerLevel, candidate.stop.requiredPlayerLevel)
          Harness.assertEqual(quest.questLevel, candidate.stop.questLevel)
        end
      end
      Harness.assertTrue(objectiveFound, "Accepting quest 179 must preserve its next mapped objective.")
      local undone = runtime:get_candidates(state, { settings = baselineSettings })
      Harness.assertNil(undone.stateSnapshot.state.quests[179])
      Harness.assertEqual(0, #undone.stateSnapshot.questLog.entries)
      local reapplied = runtime:apply_candidate(state, selected.routeKey, false, {
        settings = baselineSettings,
      })
      Harness.assertEqual(applied.stateExport, reapplied.stateExport)
      local completed = runtime:apply_candidate(
        reapplied.stateExport, "quest-objective:179:goal:1:1", false, {
          settings = baselineSettings,
        })
      local prefixCompleted = runtime:apply_candidate(
        state,
        "quest-objective:179:goal:1:1",
        false,
        { prefix = prefix, settings = baselineSettings }
      )
      Harness.assertEqual(completed.state.completedQuests[179],
        prefixCompleted.state.completedQuests[179])
      Harness.assertEqual(completed.state.bags[750],
        prefixCompleted.state.bags[750])
      local apiPrefix = json.util.InitArray(prefix)
      local prefixStatus, prefixResponse = api.Handle("/api/candidate/apply", {
        state = state,
        routeKey = "quest-objective:179:goal:1:1",
        hearthstone = false,
        prefix = apiPrefix,
        settings = baselineSettings,
      }, runtime)
      Harness.assertEqual(200, prefixStatus, prefixResponse.error)
      Harness.assertEqual(completed.state.completedQuests[179],
        prefixResponse.stateSnapshot.state.completedQuests[179])
      Harness.assertEqual(completed.state.bags[750],
        prefixResponse.stateSnapshot.state.bags[750])
      local completedQuest = completed.questLog.entries[1]
      Harness.assertTrue(completedQuest.readyToTurnIn)
      Harness.assertTrue(completedQuest.objectives[1].complete)
      Harness.assertEqual(8, completedQuest.objectives[1].current)
      local completedSnapshot = service.StateSnapshot(completed)
      local inventory = json.decode(encode(completedSnapshot))
      Harness.assertEqual("Tough Wolf Meat", inventory.itemNames["750"])
      Harness.assertEqual(8, completed.state.bags[750])
      Harness.assertNil(applied.itemNames["750"], "Earlier steps must not show items looted later.")
      Harness.assertEqual(0, applied.questLog.entries[1].objectives[1].current,
        "Older snapshots must retain their progress.")
      local completedPreview = runtime:get_candidates(completed.stateExport)
      local turnInFound = false
      for _, candidate in ipairs(completedPreview.candidates) do
        Harness.assertTrue(candidate.routeKey ~= "quest-objective:179:goal:1:1")
        if candidate.routeKey == "quest-turnin:179" then
          turnInFound = true
          Harness.assertEqual(quest.requiredPlayerLevel, candidate.stop.requiredPlayerLevel)
          Harness.assertEqual(quest.questLevel, candidate.stop.questLevel)
        end
      end
      Harness.assertTrue(turnInFound, "Completing the objective must expose its hand-in.")
      local handedIn = runtime:apply_candidate(
        completed.stateExport, "quest-turnin:179", false)
      Harness.assertNil(handedIn.state.quests[179])
      Harness.assertTrue(handedIn.state.completedQuests[179])
      Harness.assertEqual(0, #handedIn.questLog.entries)
      local handedInLog = json.decode(encode(service.StateSnapshot(handedIn))).questLog
      Harness.assertEqual(1, #handedInLog.completedEntries)
      Harness.assertEqual(179, handedInLog.completedEntries[1].questID)
      Harness.assertEqual("Dwarven Outfitters", handedInLog.completedEntries[1].title)
      Harness.assertEqual(quest.requiredPlayerLevel, handedInLog.completedEntries[1].requiredPlayerLevel)
      Harness.assertEqual(quest.questLevel, handedInLog.completedEntries[1].questLevel)
      local earlierLog = json.decode(encode(service.StateSnapshot(completed))).questLog
      Harness.assertTrue(json.util.IsArray(earlierLog.completedEntries))
      Harness.assertEqual(0, #earlierLog.completedEntries,
        "Ready-to-turn-in quests are not yet completed.")
      local handedInPreview = runtime:get_candidates(handedIn.stateExport, {
        settings = baselineSettings,
      })
      for _, candidate in ipairs(handedInPreview.candidates) do
        Harness.assertTrue(candidate.routeKey ~= "quest-accept:179"
          and candidate.routeKey ~= "quest-turnin:179"
          and not candidate.routeKey:find("^quest%-objective:179:"),
          "A completed quest must not retain cached actions.")
      end
      local leveled = runtime:get_state(state, {
        actions = { { type = "levelUp", level = 2 } },
      })
      local levelTwo = runtime:get_candidates(leveled.stateExport, {
        settings = baselineSettings,
      })
      local unlocked = false
      for _, candidate in ipairs(levelTwo.candidates) do
        if candidate.routeKey == "quest-accept:183" then unlocked = true end
      end
      Harness.assertTrue(unlocked, "Leveling to 2 must expose quest 183.")
      local originalAgain = runtime:get_candidates(state, {
        settings = baselineSettings,
      })
      Harness.assertNil(originalAgain.stateSnapshot.state.completedQuests[179])
      local acceptFound = false
      local earlyQuest183
      for _, candidate in ipairs(originalAgain.candidates) do
        if candidate.routeKey == selected.routeKey then acceptFound = true end
        if candidate.routeKey == "quest-accept:183" then
          earlyQuest183 = candidate
        end
      end
      Harness.assertTrue(acceptFound, "Undo after hand-in must restore acceptance.")
      Harness.assertNotNil(earlyQuest183,
        "A feasible over-level quest is not blocked by default.")
      local requiredLevel = tonumber(earlyQuest183.stop.requiredPlayerLevel)
      Harness.assertTrue(not requiredLevel or requiredLevel <= 1,
        "Only an unmet required player level should block quest acceptance.")
    end)

    Harness.test("Lua stateless API applies a task and undoes it by resending the old export",
      function()
        local states = service.LoadNamedStates()
        local baselineSettings = { constraints = { planningHorizonLevels = 4 } }
        local status, response = api.Handle("/api/goals",
          { state = states.lvl1human, settings = baselineSettings }, runtime)
        Harness.assertEqual(200, status)
        Harness.assertTrue(#response.goalSnapshot.goals > 0)
        Harness.assertNil(response.stateSnapshot.state.quests[33])

        status, response = api.Handle("/api/task/apply", {
          state = states.lvl1human,
          taskID = "quest:33:accept",
          settings = baselineSettings,
        }, runtime)
        Harness.assertEqual(200, status)
        Harness.assertEqual("quest:33:accept", response.applied.task.id)
        Harness.assertNotNil(response.stateSnapshot.state.quests[33])
        Harness.assertTrue(type(response.taskSnapshot.tasks) == "table")
        Harness.assertTrue(type(response.objectiveSnapshot.objectives) == "table")
        local appliedExport = response.stateSnapshot.stateExport
        Harness.assertTrue(appliedExport ~= states.lvl1human)

        status, response = api.Handle("/api/candidates",
          { state = appliedExport, settings = baselineSettings }, runtime)
        Harness.assertEqual(200, status, response.error)
        Harness.assertTrue(type(response.stateSnapshot.state) == "table")
        local found = false
        for _, candidate in ipairs(response.candidatePreview.candidates or {}) do
          if candidate.routeKey == "quest-objective:33:goal:1:1" then
            found = true
            break
          end
        end
        Harness.assertTrue(found, "quest 33's objective should be available after acceptance")

        status, response = api.Handle("/api/tasks",
          { state = appliedExport }, runtime)
        Harness.assertEqual(200, status)
        Harness.assertTrue(type(response.taskSnapshot.tasks) == "table")
        local encode = dofile(ADDON_DIR .. "\\offline\\json_output.lua").Encode
        local decoded = json.decode(encode(response))
        Harness.assertTrue(json.util.IsArray(decoded.taskSnapshot.tasks))
        local entries = decoded.stateSnapshot.questLog.entries
        Harness.assertTrue(json.util.IsArray(entries))
        Harness.assertEqual("Wolves Across the Border", entries[1].title)

        -- Client-side undo: resending the earlier export restores its state.
        local baselineSettings = { constraints = { planningHorizonLevels = 4 } }
        status, response = api.Handle("/api/goals",
          { state = states.lvl1human, settings = baselineSettings }, runtime)
        Harness.assertEqual(200, status)
        Harness.assertNil(response.stateSnapshot.state.quests[33])
        local empty = json.decode(encode(response))
        Harness.assertTrue(json.util.IsArray(empty.stateSnapshot.questLog.entries))
        Harness.assertEqual(0, #empty.stateSnapshot.questLog.entries)
      end)

    Harness.test("Lua runtime isolates replay actions and failures between requests", function()
      local state = service.LoadNamedStates().lvl1human
      local changed = runtime:get_state(state, { actions = { { type = "levelUp", level = 2 } } })
      Harness.assertEqual(2, changed.state.level)
      Harness.assertEqual(1, #changed.simulation)
      local readBack = runtime:get_state(changed.stateExport)
      Harness.assertEqual(2, readBack.state.level)
      Harness.assertEqual(0, #readBack.simulation)

      local ok = pcall(runtime.get_state, runtime, changed.stateExport, {
        actions = { { type = "levelUp", level = 3 }, { type = "invalidAction" } },
      })
      Harness.assertFalse(ok)
      local retried = runtime:get_state(changed.stateExport)
      Harness.assertEqual(2, retried.state.level)
      Harness.assertEqual(0, #retried.simulation)
    end)

    Harness.test("Lua queued plan job can be cancelled without loading its character", function()
      local cold = service.NewRuntime()
      local job = cold:begin_plan("TTFW2:invalid")
      Harness.assertTrue(cold:is_busy())
      job.Cancel()
      local result = job.Step()
      Harness.assertTrue(result.done)
      Harness.assertTrue(result.cancelled)
      Harness.assertNil(result.error)
      Harness.assertFalse(cold:is_busy())
      Harness.assertNil(cold._runtime)
    end)

    local function stateNearLevelTwo()
      local namespace = {}
      assert(loadfile(ADDON_DIR .. "\\core\\FakeWoWState.lua"))("ToDoTracker", namespace)
      local state = assert(namespace.FakeWoWState.Decode(service.LoadNamedStates().lvl1human))
      -- A valid Northshire hand-in must suffice without the now-excluded quest #7790.
      state.xpState.xp = 399
      return assert(namespace.FakeWoWState.Encode(state))
    end

    Harness.test("Lua focused plan job finishes with its best replayed route", function()
      local state = service.LoadNamedStates().island
      local namespace = {}
      assert(loadfile(ADDON_DIR .. "\\core\\FakeWoWState.lua"))("ToDoTracker", namespace)
      local decoded = assert(namespace.FakeWoWState.Decode(state))
      local settings = decoded.plannerSettings or {}
      settings.planTarget = { mode = "allTasks", level = 60 }
      local incumbent = false
      local job = runtime:begin_plan(state, {
        settings = settings, maxExpansions = 1000,
        onSearchEvent = function(event)
          if event.type == "incumbent" then incumbent = true end
        end,
      })
      local requested, result = false
      for _ = 1, 10000 do
        result = job.Step()
        if incumbent and not requested and not result.done then
          job.Finish()
          requested = true
        end
        if result.done then break end
      end
      Harness.assertTrue(requested, "a focused incumbent should be available")
      Harness.assertTrue(result.done)
      Harness.assertNil(result.error)
      Harness.assertNotNil(result.snapshot)
      local info = result.snapshot.summary.goalSearch
      Harness.assertEqual("searchWorkStopped", info.terminationReason)
      Harness.assertTrue(info.partial)
      Harness.assertTrue(#result.snapshot.route > 0)
      Harness.assertEqual(#result.snapshot.route + 1, #result.snapshot.stateSnapshots)
      Harness.assertNotNil(result.snapshot.stateSnapshots[1].stateExport)
      Harness.assertFalse(runtime:is_busy())

      local early = runtime:begin_plan(state, { settings = settings })
      early.Finish()
      local stopped
      for _ = 1, 10000 do
        stopped = early.Step()
        if stopped.done then break end
      end
      Harness.assertTrue(stopped.done)
      Harness.assertNil(stopped.snapshot)
      Harness.assertStringContains(stopped.error, "before a route was found")
      Harness.assertFalse(runtime:is_busy())
    end)

    Harness.test("Lua plan job builds a level-two plan with progress updates", function()
      collectgarbage("collect")
      local states = service.LoadNamedStates()
      local state = stateNearLevelTwo()
      local settings = {
        -- Headless jobs ignore the in-game pause-after-first-route policy.
        autoOptimize = false,
        planTarget = { mode = "reachLevel", level = 2 },
        constraints = { planningHorizonLevels = 1 },
        availableQuestBlacklist = uncoveredZephrasQuests,
      }
      local cancelled = runtime:begin_plan(state, { settings = settings })
      Harness.assertFalse(cancelled.Step().done) -- Load the character.
      local building = cancelled.Step()
      Harness.assertFalse(building.done, "the plan job should yield before completion"
        .. (building.error and (": " .. building.error) or ""))
      Harness.assertTrue(type(building.progress) == "string")
      cancelled.Cancel()
      local stopped = building
      for _ = 1, 100 do
        stopped = cancelled.Step()
        if stopped.done then break end
      end
      Harness.assertTrue(stopped.done)
      Harness.assertTrue(stopped.cancelled)
      Harness.assertFalse(runtime:is_busy())

      local status, response = api.Handle("/api/plan", {
        state = state,
        settings = settings,
        captureSearchEvents = true,
        searchOrder = "input",
        seedWithGreedy = false,
        readyQuestDelayPenaltyWeight = 0.25,
        minimumImprovementSeconds = 0,
      }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual("running", response.job.status)
      local jobID = response.job.id

      -- Independent scenario requests use another runtime while the job runs.
      status, response = api.Handle("/api/tasks",
        { state = states.lvl1human }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertNotNil(response.taskSnapshot)
      Harness.assertTrue(runtime:is_busy(),
        "state exploration must not reseed the active plan runtime")

      status, response = api.Handle("/api/plan/pause", {}, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual(jobID, response.job.id)
      Harness.assertEqual("paused", response.job.status)
      local pausedProgress = response.job.progress
      api.StepJob(0.5)
      status, response = api.Handle("/api/plan/job", nil, runtime)
      Harness.assertEqual("paused", response.job.status)
      Harness.assertEqual(pausedProgress, response.job.progress,
        "a paused job must not advance when the server steps jobs")
      status, response = api.Handle("/api/tasks",
        { state = states.lvl1human }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertNotNil(response.taskSnapshot)
      Harness.assertTrue(runtime:is_busy(),
        "independent requests remain isolated while the plan is paused")
      status, response = api.Handle("/api/plan/resume", {}, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual(jobID, response.job.id)
      Harness.assertEqual("running", response.job.status)

      local sawProgress = false
      for _ = 1, 10000 do
        api.StepJob(0.5)
        status, response = api.Handle("/api/plan/job", nil, runtime)
        Harness.assertEqual(200, status)
        Harness.assertEqual(jobID, response.job.id)
        if type(response.job.progress) == "string"
          and response.job.progress ~= "" then
          sawProgress = true
        end
        if response.job.status ~= "running" then break end
      end
      Harness.assertEqual("done", response.job.status)
      Harness.assertTrue(sawProgress, "the job should report progress text")
      local plan = response.job.planSnapshot
      Harness.assertEqual("rebuilt", plan.status)
      Harness.assertNil(plan.settings.autoOptimize)
      Harness.assertEqual("depthFirst", plan.summary.goalSearch.searchAlgorithm)
      Harness.assertFalse(plan.summary.goalSearch.partial == true)
      Harness.assertEqual("input", plan.summary.goalSearch.searchOrder)
      Harness.assertFalse(plan.summary.goalSearch.seedWithGreedy)
      Harness.assertEqual(0.25,
        plan.summary.goalSearch.readyQuestDelayPenaltyWeight)
      Harness.assertNil(plan.summary.goalSearch.firstSolutionOnly,
        "the plan job runs branch-and-bound to completion")
      Harness.assertNil(plan.stateSnapshots[1].state.mapPosition)
      Harness.assertNotNil(plan.stateSnapshots[1].state.worldPosition)
      Harness.assertNil(plan.message:lower():find("character position is unavailable", 1, true))
      Harness.assertTrue(#plan.route > 0)
      Harness.assertEqual(#plan.route + 1, #plan.stateSnapshots)
      -- Later steps are deltas without exports. The browser rebuilds each
      -- step from the JSON and re-encodes it; that must match the Lua state.
      for index = 2, #plan.stateSnapshots do
        Harness.assertNil(plan.stateSnapshots[index].stateExport)
        Harness.assertEqual(index - 2, plan.stateSnapshots[index].deltaFrom)
      end
      local jsonOutput = dofile(ADDON_DIR .. "\\offline\\json_output.lua")
      local steps = service.ExpandStateSnapshots(plan.stateSnapshots)
      local wireSteps = service.ExpandStateSnapshots(
        json.decode(jsonOutput.Encode(plan)).stateSnapshots)
      local codecNamespace = {}
      assert(loadfile(ADDON_DIR .. "\\core\\FakeWoWState.lua"))("ToDoTracker", codecNamespace)
      local codec = codecNamespace.FakeWoWState
      -- JSON keeps 14 significant digits, so both sides share that rounding.
      local function reencoded(state)
        return assert(codec.Encode(assert(codec.Decode(assert(codec.Encode(state))))))
      end
      for index, snapshot in ipairs(steps) do
        Harness.assertEqual(
          reencoded(json.decode(jsonOutput.Encode(snapshot.state))),
          reencoded(wireSteps[index].state),
          "route step " .. index .. " survives the JSON delta round trip")
      end
      status, response = api.Handle("/api/plan/events", { after = 0 }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual(jobID, response.jobID)
      Harness.assertEqual(plan.summary.goalSearch.exact, response.exact,
        "the visualizer reports whether the finished search proved optimality")
      Harness.assertTrue(#response.events >= 3,
        "the live event log includes start, progress, and finish events")
      Harness.assertEqual(1, response.events[1].sequence)
      Harness.assertEqual("started", response.events[1].type)
      Harness.assertEqual("finished",
        response.events[#response.events].type)
      local sawProgress, sawIncumbent, sawTimedIncumbent = false, false, false
      for _, event in ipairs(response.events) do
        if event.type == "progress" then
          sawProgress = true
          Harness.assertTrue(type(event.path) == "table")
        elseif event.type == "incumbent" then
          sawIncumbent = true
          Harness.assertTrue(type(event.path) == "table")
          if #event.path > 0 then sawTimedIncumbent = true end
        end
        for _, step in ipairs(event.path or {}) do
          Harness.assertTrue(type(step.estimatedTravelSeconds) == "number")
          Harness.assertTrue(type(step.estimatedTaskSeconds) == "number")
          Harness.assertTrue(type(step.hearthstone) == "boolean")
        end
      end
      local eventTypes = {}
      for _, event in ipairs(response.events) do
        eventTypes[#eventTypes + 1] = tostring(event.type)
      end
      Harness.assertTrue(sawProgress,
        "search progress is streamed: " .. table.concat(eventTypes, ","))
      Harness.assertTrue(sawIncumbent, "new best routes are streamed")
      Harness.assertTrue(sawTimedIncumbent, "the streamed best route includes action timings")
      local eventResponse = response
      status, response = api.Handle("/api/plan/map", nil, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual("ready", response.status)
      Harness.assertEqual(jobID, response.jobID)
      Harness.assertTrue(#response.maps >= 2)
      Harness.assertTrue(#response.tasks > 0)
      Harness.assertEqual(plan.stateSnapshots[1].state.worldPosition.c, response.origin.c)
      local foundRoutePoint = false
      for _, event in ipairs(eventResponse.events) do
        if event.type == "incumbent" then
          for _, step in ipairs(event.path) do
            if step.point then
              for _, task in ipairs(response.tasks) do
                if task.routeKey == step.routeKey then
                  for _, point in ipairs(task.points) do
                    if point.c == step.point.c and point.x == step.point.x and point.y == step.point.y then
                      foundRoutePoint = true
                    end
                  end
                end
              end
            end
          end
        end
      end
      Harness.assertTrue(foundRoutePoint, "the selected route uses a retained candidate location")
      local output = dofile(ADDON_DIR .. "\\offline\\json_output.lua")
      local decodedMap = json.decode(output.Encode(response))
      Harness.assertTrue(json.util.IsArray(decodedMap.maps))
      Harness.assertTrue(json.util.IsArray(decodedMap.tasks))
      Harness.assertTrue(json.util.IsArray(decodedMap.maps[1].worldBounds))
      local decodedEvents = json.decode(output.Encode(eventResponse)).events
      for _, event in ipairs(decodedEvents) do
        if event.type == "incumbent" and #event.path > 0 then
          Harness.assertTrue(type(event.path[1].estimatedTravelSeconds) == "number")
          Harness.assertTrue(type(event.path[1].estimatedTaskSeconds) == "number")
        end
      end
      status, response = api.Handle("/api/plan/events", {
        after = eventResponse.events[1].sequence,
      }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertTrue(response.events[1].sequence > 1,
        "event cursors return only newer events")
      status, response = api.Handle("/api/plan/events", { after = -1 }, runtime)
      Harness.assertEqual(400, status)
      Harness.assertEqual(2, steps[#steps].state.level)
      local finalStep = plan.route[#plan.route]
      Harness.assertEqual("turnin", finalStep.kind)
      local finalSnapshot = steps[#steps]
      Harness.assertTrue(finalSnapshot.state.completedQuests[finalStep.questID] == true)
      Harness.assertNil(finalSnapshot.questLog.completedEntries,
        "route steps omit the per-step titled completed-quest list")
      Harness.assertNil(finalSnapshot.state.recipeCatalog,
        "route steps omit the master recipe catalog")
      -- The quest was in the log before turn-in; the web UI takes titles and
      -- levels for completed quests from those earlier entries.
      local turnedIn
      for _, snapshot in ipairs(steps) do
        for _, entry in ipairs(snapshot.questLog.entries) do
          if entry.questID == finalStep.questID then turnedIn = entry end
        end
      end
      Harness.assertNotNil(turnedIn)
      Harness.assertNotNil(finalStep.requiredPlayerLevel)
      Harness.assertNotNil(finalStep.questLevel)
      Harness.assertEqual(turnedIn.requiredPlayerLevel, finalStep.requiredPlayerLevel)
      Harness.assertEqual(turnedIn.questLevel, finalStep.questLevel)
      for _, snapshot in ipairs(steps) do
        local active = 0
        for _ in pairs(snapshot.state.quests) do active = active + 1 end
        Harness.assertEqual(active, #snapshot.questLog.entries)
        for _, entry in ipairs(snapshot.questLog.entries) do
          Harness.assertNotNil(snapshot.state.quests[entry.questID])
        end
      end

      -- The runtime accepts normal requests again after the job finishes.
      status, response = api.Handle("/api/tasks",
        { state = states.lvl1human }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertTrue(type(response.taskSnapshot.tasks) == "table")
    end)

    Harness.test("Lua route service builds a level-two plan from lvl1human", function()
      collectgarbage("collect")
      local state = stateNearLevelTwo()
      local settings = {
        planTarget = { mode = "reachLevel", level = 2 },
        constraints = { planningHorizonLevels = 1 },
        availableQuestBlacklist = uncoveredZephrasQuests,
      }
      local runtime = service.NewRuntime()
      runtime:_ensureEnvironment()
      -- Addon code writes globals through the client; a route build must not
      -- leak locals into the game's global table.
      local harness = runtime._runtime
      local buildSnapshot = harness.BuildSnapshot
      local orderCalls = 0
      local leaked = {}
      harness.BuildSnapshot = function(...)
        local optimizer = harness.Addon().RouteOptimizer
        local orderStops = optimizer.OrderStops
        optimizer.OrderStops = function(...)
          orderCalls = orderCalls + 1
          return orderStops(...)
        end
        local clientMeta = getmetatable(harness.Addon().Ports.Get("wow"))
        local originalNewIndex = clientMeta.__newindex
        local writeGlobal = originalNewIndex or rawset
        clientMeta.__newindex = function(client, key, value)
          leaked[#leaked + 1] = tostring(key)
          writeGlobal(client, key, value)
        end
        local results = { pcall(buildSnapshot, ...) }
        clientMeta.__newindex = originalNewIndex
        optimizer.OrderStops = orderStops
        if not results[1] then error(results[2], 0) end
        return unpack(results, 2)
      end
      -- Leak and preliminary-route checks need any feasible route, not BnB.
      local ok, result = pcall(runtime.build_plan, runtime, state,
        { settings = settings, firstSolutionOnly = true })
      harness.BuildSnapshot = buildSnapshot
      if not ok then error(result, 0) end
      Harness.assertEqual("rebuilt", result.status)
      Harness.assertTrue(result.summary.goalSearch.firstSolutionOnly)
      Harness.assertTrue(#result.route > 0)
      Harness.assertEqual(0, orderCalls, "goal search must not build a preliminary route")
      local finalStates = service.ExpandStateSnapshots(result.stateSnapshots)
      Harness.assertEqual(2, finalStates[#finalStates].state.level)
      for _, group in ipairs(result.unmapped or {}) do
        for _, item in ipairs(group.items or {}) do
          Harness.assertTrue(item.task == nil, "unexpected unmapped task")
        end
      end
      table.sort(leaked)
      Harness.assertEqual("", table.concat(leaked, ","))
    end)
  else
    Harness.skip("Lua planner service QuestieDB integration",
      "run lua tests\\run_lua.lua --integration to load QuestieDB and MapWise")
  end
end
