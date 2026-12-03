return function(Harness, fixtures, ToDo, loadAddonChunk, portNames)
  local specs = {}

  local function makeContext()
    local player = fixtures.FakeWoWClient.new({
      level = 20,
      faction = "Alliance",
    })
    player.C_Map.GetWorldPosFromMapPos = function(_, point)
      return 0, { x = point.x * 10000, y = point.y * 10000 }
    end
    player.profession = {
      name = "Cooking",
      skill = 225,
      maxSkill = 225,
      skillLine = 185,
    }
    player.UnitGUID = function() return "Player-1-FAKE" end
    player.GetProfessions = function() return 1 end
    player.GetProfessionInfo = function(index)
      if index == 1 then
        local profession = player.profession
        return profession.name, nil, profession.skill, profession.maxSkill, nil, nil,
          profession.skillLine
      end
    end
    player.GetNumSkillLines = function() return 0 end

    local mapwise = {}
    mapwise.World = function(_, mapID, x, y, name)
      return {
        c = 0,
        x = x * 10000,
        y = y * 10000,
        mapID = mapID,
        name = name,
      }
    end
    mapwise.Distance = function(first, second)
      local dx, dy = first.x - second.x, first.y - second.y
      return math.sqrt(dx * dx + dy * dy)
    end
    mapwise.Player = function()
      return { c = 0, x = 5000, y = 5000, mapID = 101 }
    end

    local npcRows = {
      [301] = {
        "Artisan Cook",
        "Artisan Cooking Trainer",
        "AH",
        16,
        { [100] = { { 50, 50 } } },
      },
      [302] = {
        "Mage Trainer",
        "Mage Trainer",
        "AH",
        16,
        { [100] = { { 55, 55 } } },
      },
      [303] = {
        "Sand Crawler",
        "",
        "H",
        0,
        { [100] = { { 60, 60 } } },
      },
      [304] = {
        "Dust Howler",
        "",
        nil,
        0,
        { [100] = { { 70, 70 } } },
      },
      [305] = {
        "Stoneback",
        "",
        "H",
        0,
        { [100] = { { 80, 80 } } },
      },
    }
    local npcExperienceLevels = {
      [303] = { 12, 14, 0 },
      [304] = { 20, 20, 1 },
      [305] = { 16, 16, 0 },
    }
    local questieDB = {
      Enum = { npcFlags = { TRAINER = 16 } },
      Quest = {},
      Npc = {},
      Item = {},
      Object = {},
      Support = {},
    }
    function questieDB.RequireContract(version)
      return version == 4
    end
    function questieDB.Npc.GetAllIds()
      return { 301, 302 }
    end
    function questieDB.Npc.GetAll(id, fields)
      if type(fields) == "table" and fields[1] == "minLevel" then
        local levels = npcExperienceLevels[id]
        return levels and { levels[1], levels[2], levels[3] }
      end
      return npcRows[id]
    end
    function questieDB.Item.GetAllIds()
      return {}
    end
    function questieDB.Item.GetAll(id)
      if tonumber(id) == 6011 then return { { 303, 304 } } end
    end
    function questieDB.Support.Get(name)
      if name == "ZoneDB" then
        return {
          private = {
            areaIdToUiMapId = { [100] = 101 },
            areaIdToUiMapIdOverride = {},
          },
        }
      end
    end

    local endpoints = {
      wow = player,
      events = player,
      questie = {},
      questieDB = questieDB,
      mapwise = { RoutePlanner = mapwise },
      oneForAll = {},
      timer = {},
    }
    ToDo.Ports.Reset()
    for _, name in ipairs(portNames) do
      ToDo.Ports.Set(name, endpoints[name])
    end
    loadAddonChunk("ActionState.lua", ToDo)
    loadAddonChunk("MasterDataCatalog.lua", ToDo)
    loadAddonChunk("QuestieSources.lua", ToDo)

    return {
      api = endpoints.mapwise,
      ToDo = ToDo,
      questieDB = questieDB,
      player = player,
      sources = ToDo.QuestieSources,
    }
  end

  Harness.test("Questie event NPC availability excludes only dynamic blacklist additions", function()
    local context = makeContext()
    local originalQuestie = context.ToDo.Ports.Get("questie")
    local modules = {
      QuestieCorrections = {
        questNPCBlacklist = {
          [13420] = true,
          [13429] = true,
          [13432] = false,
          ["13435"] = true,
          [8001] = true,
        },
      },
      QuestieNPCBlacklist = {
        Load = function()
          return {
            [13429] = true,
            [8001] = true,
          }
        end,
      },
    }
    context.ToDo.Ports.Set("questie", {
      ImportModule = function(_, name) return modules[name] end,
    })
    local unavailable, err = context.sources.EventUnavailableNPCs()
    context.ToDo.Ports.Set("questie", originalQuestie)

    Harness.assertNil(err)
    Harness.assertTrue(unavailable[13420])
    Harness.assertTrue(unavailable[13435])
    Harness.assertNil(unavailable[13429],
      "static Questie exclusions are not treated as event exclusions")
    Harness.assertNil(unavailable[8001],
      "a baseline exclusion remains separate from dynamic event state")
    Harness.assertNil(unavailable[13432],
      "a false runtime entry is not unavailable")
  end)

  Harness.test("Questie vendor source points retain their NPC identity", function()
    local context = makeContext()
    local getNPC = context.questieDB.Npc.GetAll
    context.questieDB.Npc.GetAll = function(id, fields)
      if tonumber(id) == 302 then
        return {
          "Mage Trainer",
          "Mage Trainer",
          "AH",
          16,
          { [100] = { { 50, 50 } } },
        }
      end
      return getNPC(id, fields)
    end
    context.questieDB.Item.GetAll = function(id, fields)
      local result = {}
      for index, field in ipairs(fields) do
        if field == "name" then result[index] = "Item " .. id
        elseif field == "npcDrops" then result[index] = {}
        elseif field == "objectDrops" then result[index] = {}
        elseif field == "vendors" then result[index] = { 301, 302 }
        elseif field == "class" then result[index] = 15
        elseif field == "flags" then result[index] = 0 end
      end
      return result
    end
    local sources = context.sources.ItemObjectiveSources(
      context.api, 6011, nil, { "vendor" })

    Harness.assertEqual(2, #sources.vendorPoints,
      "co-located vendors must not lose identity during point deduplication")
    local vendorIDs = {}
    for _, point in ipairs(sources.vendorPoints) do
      vendorIDs[point.vendorNPCID] = true
    end
    Harness.assertTrue(vendorIDs[301])
    Harness.assertTrue(vendorIDs[302])
  end)

  Harness.test("fake client exposes saved profession skill levels", function()
    local context = makeContext()
    local previousGame = context.ToDo.Ports.Get("wow")
    local game = fixtures.FakeWoWClient.new({
      professions = {
        [356] = { name = "Fishing", skill = 225, maxSkill = 225, skillLine = 356 },
      },
    })
    context.ToDo.Ports.Set("wow", game)
    local indexes = { game.GetProfessions() }
    Harness.assertEqual(1, indexes[1])
    local name, _, skill, _, _, _, skillLine = game.GetProfessionInfo(indexes[1])
    Harness.assertEqual("Fishing", name)
    Harness.assertEqual(225, skill)
    Harness.assertEqual(356, skillLine)
    local states = context.sources.CurrentProfessionStates()
    context.ToDo.Ports.Set("wow", previousGame)
    local fishing
    for _, profession in pairs(states) do
      if tonumber(profession.skillLine) == 356 then fishing = profession break end
    end
    local stateNames = {}
    for key in pairs(states) do stateNames[#stateNames + 1] = tostring(key) end
    Harness.assertNotNil(fishing,
      "profession state keys: " .. table.concat(stateNames, ", "))
    Harness.assertEqual(225, fishing.skill)
  end)

  local function classSkillStops(context, projectedState)
    return context.sources.CollectClassSkillStops(context.api, {
      goalFilters = { classSkills = false },
    }, function() end, projectedState)
  end

  specs[#specs + 1] = {
    name = "Polestar fills only objectives and hand-ins QuestieDB lacks",
    callback = function()
      local context = makeContext()
      loadAddonChunk("PolestarSources.lua", context.ToDo)
      local world = context.ToDo.WorldContext.World
      context.ToDo.WorldContext.World = function(mapID, x, y, name)
        return { c = 0, x = x * 10000, y = y * 10000, zone = tostring(mapID),
          mx = x, my = y, name = name }
      end
      local function npc(id, name, spawns) return { id = id, name = name, spawns = spawns } end
      context.ToDo.Ports.Set("polestar", {
        IsLoaded = function() return true end,
        GetQuest = function(id)
          if id ~= 7 then return nil end
          return {
            objectives = { { kind = "kill", id = 10, count = 1 }, { kind = "item", id = 20, count = 3 } },
            start = { npc = {}, object = {} },
            finish = { npc = { 10 }, object = {} },
          }
        end,
        GetNpc = function(id)
          if id == 10 then return npc(10, "Raider", { { map = 1, x = 50, y = 50 } }) end
          if id == 11 then return npc(11, "Era Raider", { { map = 1, f = "e", x = 10, y = 10 } }) end
        end,
        GetObject = function(id)
          if id == 30 then return npc(30, "Loot Pile", { { map = 1, x = 20, y = 40 } }) end
        end,
        GetItem = function(id)
          if id == 20 then
            return { id = 20, name = "Loot", droppers = { { id = 11 } }, objects = { { id = 30 } } }
          end
        end,
      })
      local ok, testError = pcall(function()
        local questiePoint = { c = 0, x = 1, y = 1, locationSource = "QuestieDB" }
        local plan = {
          goals = { { kind = "npc", id = 10, npcIDs = { 10 }, points = { questiePoint } } },
          starts = {}, turnIns = {}, missing = 0,
        }
        context.ToDo.PolestarSources.EnrichQuestPlan(plan, 7)
        Harness.assertEqual(1, #plan.goals[1].points, "QuestieDB locations are kept as they are")
        Harness.assertEqual(questiePoint, plan.goals[1].points[1])
        local loot = plan.goals[2]
        Harness.assertEqual("item", loot.kind)
        Harness.assertEqual(3, loot.count)
        Harness.assertEqual(1, #loot.points, "Era-frame dropper spawns are skipped")
        Harness.assertEqual("Loot Pile", loot.points[1].targetName)
        Harness.assertEqual("Polestar", loot.points[1].locationSource)
        Harness.assertEqual("Raider", plan.turnIns[1].name)
        Harness.assertEqual("Polestar", plan.turnIns[1].locationSource)

        -- A QuestieDB goal Polestar does not describe means the leftovers may be the
        -- same objectives under other IDs, so nothing is added.
        local unmatched = {
          goals = { { kind = "npc", id = 99, npcIDs = { 99 }, points = {} } },
          turnIns = { { name = "Questie finisher", positions = { questiePoint } } },
          missing = 1,
        }
        context.ToDo.PolestarSources.EnrichQuestPlan(unmatched, 7)
        Harness.assertEqual(1, #unmatched.goals)
        Harness.assertEqual("Questie finisher", unmatched.turnIns[1].name)
      end)
      context.ToDo.WorldContext.World = world
      context.ToDo.Ports.Set("polestar", nil)
      if not ok then error(testError, 0) end
    end,
  }

  specs[#specs + 1] = {
    name = "missing QuestieDB quest XP uses the zero-XP assumption",
    callback = function()
      local context = makeContext()
      context.questieDB.Support.Get = function(name)
        if name == "QuestXP" then return { db = {} } end
      end

      local xp, level, reason, source =
        context.sources.QuestXPReward(8744)
      Harness.assertEqual(0, xp)
      Harness.assertNil(level)
      Harness.assertStringContains(reason, "no XP record")
      Harness.assertEqual("ToDoTracker fallback", source)
      Harness.assertStringContains(
        context.sources.QuestXPDetail(8744, 1),
        "ToDoTracker assumption: 0 base XP")

      local secondXP, secondLevel, secondReason, secondSource =
        context.sources.QuestXPReward(8767)
      Harness.assertEqual(0, secondXP)
      Harness.assertNil(secondLevel)
      Harness.assertStringContains(secondReason, "no XP record")
      Harness.assertEqual("ToDoTracker fallback", secondSource)

      local unrelatedXP, _, unrelatedReason =
        context.sources.QuestXPReward(999)
      Harness.assertEqual(0, unrelatedXP)
      Harness.assertStringContains(unrelatedReason, "no XP record")

      context.questieDB.Support.Get = function(name)
        if name == "QuestXP" then
          return { db = { [8744] = { 1, 125 } } }
        end
      end
      local questieXP, questieLevel =
        context.sources.QuestXPReward(8744)
      Harness.assertEqual(125, questieXP,
        "QuestieDB data takes precedence over the fallback")
      Harness.assertEqual(1, questieLevel)
    end,
  }

  specs[#specs + 1] = {
    name = "quest item drop sources expose every known mob name",
    callback = function()
      local context = makeContext()
      local sources = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end, {})
      local names = {}
      for _, name in ipairs(sources.questieMobDropNames) do names[name] = true end
      Harness.assertEqual(2, #sources.questieMobDropNames)
      Harness.assertTrue(names["Sand Crawler"])
      Harness.assertTrue(names["Dust Howler"])
      Harness.assertEqual(303, sources.questieMobDropIDs[1])
      Harness.assertEqual(304, sources.questieMobDropIDs[2])
      Harness.assertEqual("Sand Crawler", sources.questieMobDropDetails[1].name)
      Harness.assertEqual(12, sources.questieMobDropDetails[1].minLevel)
      Harness.assertEqual(14, sources.questieMobDropDetails[1].maxLevel)
      Harness.assertEqual(0, sources.questieMobDropDetails[1].rank)
      Harness.assertEqual(1, sources.questieMobDropDetails[2].rank)
      Harness.assertEqual("enemy",
        sources.questieMobDropPoints[1].locationEntityType)
      Harness.assertEqual("QuestieDB",
        sources.questieMobDropPoints[1].locationSource)
    end,
  }

  specs[#specs + 1] = {
    name = "object-only non-quest items are precollectable but quest items are not",
    callback = function()
      local context = makeContext()
      context.questieDB.Enum.itemClasses = { QUEST = 12 }
      context.questieDB.Item.GetAll = function(itemID, fields)
        local values = {}
        for index, field in ipairs(fields) do
          if field == "class" then values[index] = itemID == 6011 and 15 or 12
          elseif field == "flags" then values[index] = 0
          elseif field == "objectDrops" then values[index] = { 901 } end
        end
        return values
      end

      local ordinary = context.sources.ItemObjectiveSources(
        context.api, 6011, nil, { "auctionHouse" })
      Harness.assertTrue(ordinary.precollectable)
      Harness.assertEqual(0, #ordinary.auctionHousePoints,
        "object-only items remain unavailable from the Auction House")

      local questItem = context.sources.ItemObjectiveSources(
        context.api, 6012, nil, { "auctionHouse" })
      Harness.assertFalse(questItem.precollectable)
    end,
  }

  specs[#specs + 1] = {
    name = "item drop definitions are reused without retaining character options or response mutations",
    callback = function()
      local context = makeContext()
      local reads = 0
      local getItem = context.questieDB.Item.GetAll
      context.questieDB.Item.GetAll = function(id, fields)
        if fields[1] == "npcDrops" then reads = reads + 1 end
        return getItem(id, fields)
      end
      local first = context.sources.ItemObjectiveSources(context.api, 6011, nil, {})
      Harness.assertEqual(2, #first.questieMobDropPoints)
      local originalX = first.questieMobDropPoints[1].x
      first.questieMobDropPoints[1].x = -1
      first.questieMobDropNames[1] = "changed"
      first.questieMobDropDetails[1].name = "changed"
      first.details[1] = "changed"
      local second = context.sources.ItemObjectiveSources(
        context.api, 6011, nil, { "farming" })
      Harness.assertEqual(1, reads, "Static drop definitions should not be queried per action.")
      Harness.assertEqual(originalX, second.questieMobDropPoints[1].x)
      Harness.assertTrue(second.questieMobDropNames[1] ~= "changed")
      Harness.assertTrue(second.questieMobDropDetails[1].name ~= "changed")
      Harness.assertTrue(second.details[1] ~= "changed")
      Harness.assertEqual(0, #first.farmingPoints)
      Harness.assertEqual(2, #second.farmingPoints)

      local world = context.ToDo.WorldContext.World
      context.ToDo.WorldContext.World = function(...)
        local point = world(...)
        if point then point.x = point.x + 123 end
        return point
      end
      local moved = context.sources.ItemObjectiveSources(context.api, 6011, nil, {})
      context.ToDo.WorldContext.World = world
      Harness.assertEqual(2, reads)
      Harness.assertEqual(originalX + 123, moved.questieMobDropPoints[1].x)

      local replacement = {}
      for key, value in pairs(context.questieDB) do replacement[key] = value end
      replacement.Item = { GetAll = function(id, fields)
        if fields[1] == "npcDrops" then return { { 304 } } end
        return getItem(id, fields)
      end }
      context.ToDo.Ports.Set("questieDB", replacement)
      local changed = context.sources.ItemObjectiveSources(context.api, 6011, nil, {})
      Harness.assertEqual(1, #changed.questieMobDropPoints)
      Harness.assertEqual("Dust Howler", changed.questieMobDropNames[1])
    end,
  }

  specs[#specs + 1] = {
    name = "item drop definitions retry unavailable coordinate conversion",
    callback = function()
      local context = makeContext()
      local world = context.ToDo.WorldContext.World
      local ready = false
      context.ToDo.WorldContext.World = function(...)
        if ready then return world(...) end
        return nil, "Maps not ready"
      end
      local before = context.sources.ItemObjectiveSources(context.api, 6011, nil, {})
      Harness.assertEqual(0, #before.questieMobDropPoints)
      ready = true
      local after = context.sources.ItemObjectiveSources(context.api, 6011, nil, {})
      context.ToDo.WorldContext.World = world
      Harness.assertEqual(2, #after.questieMobDropPoints)
    end,
  }

  specs[#specs + 1] = {
    name = "Questie nearby enemy spawns exclude friendly and unclassified NPCs",
    callback = function()
      local context = makeContext()
      context.questieDB.Npc.GetAllIds = function()
        return { 301, 302, 303, 304, 305 }
      end
      local spawns, spawnError =
        context.sources.NearestEnemyNPCSpawns({
          { mapID = 101, x = 50, y = 50 },
        }, "Alliance")

      Harness.assertNotNil(spawns, spawnError)
      Harness.assertEqual(2, #spawns[1])
      Harness.assertEqual(303, spawns[1][1].npcID)
      Harness.assertEqual("Sand Crawler", spawns[1][1].name)
      Harness.assertEqual(60, spawns[1][1].x)
      Harness.assertEqual(305, spawns[1][2].npcID)

      local resolved, resolutionError = context.sources.NearbyEnemyLocations({
        c = 0, x = 5000, y = 5000, zone = "101", mx = 0.5, my = 0.5,
      }, { faction = "Alliance" })
      Harness.assertNotNil(resolved, resolutionError)
      Harness.assertEqual(303, resolved[1].npcID)
      Harness.assertEqual(0, resolved[1].point.c)
      Harness.assertEqual(6000, resolved[1].point.x)
      Harness.assertEqual(6000, resolved[1].point.y)
      Harness.assertEqual(0.6, resolved[1].point.mx)
      Harness.assertEqual(nil, spawns[1][1].point,
        "resolving targets must not mutate cached source definitions")

      local unavailable, locationError = context.sources.NearbyEnemyLocations({
        c = 0, x = 5000, y = 5000,
      }, { faction = "Alliance" })
      Harness.assertEqual(nil, unavailable)
      Harness.assertStringContains(locationError, "map-local position is unavailable")

      local world = context.ToDo.WorldContext.World
      context.ToDo.WorldContext.World = function()
        return nil, "Map conversion unavailable"
      end
      local unmapped = context.sources.NearbyEnemyLocations(nil, {
        faction = "Alliance", position = { mapID = 101, x = 0.5, y = 0.5 },
      })
      context.ToDo.WorldContext.World = world
      Harness.assertEqual(nil, unmapped[1].point)
      Harness.assertEqual("Map conversion unavailable", unmapped[1].locationError)
    end,
  }

  specs[#specs + 1] = {
    name = "Questie enemy level and danger lookups ignore unclassified NPCs",
    callback = function()
      local context = makeContext()
      context.questieDB.Npc.GetAllIds = function() return { 303, 304 } end
      local getAll = context.questieDB.Npc.GetAll
      context.questieDB.Npc.GetAll = function(id, fields)
        local values = getAll(id, fields)
        if tonumber(id) == 304 and fields[1] ~= "minLevel" then
          values = {
            values[1], values[2], values[3], values[4],
            { [100] = { { 60, 60 } } },
          }
        end
        return values
      end

      local location = { mapID = 101, x = 60, y = 60 }
      local levels, levelError =
        context.sources.NearestEnemyNPCLevels({ location }, "Alliance")
      Harness.assertNotNil(levels, levelError)
      Harness.assertEqual(14, levels[1])

      local dangers, dangerError =
        context.sources.EnemyDangerLevels({ location }, "Alliance", 110)
      Harness.assertNotNil(dangers, dangerError)
      Harness.assertEqual(303, dangers[1].npcID)
      Harness.assertEqual(14, dangers[1].level)
    end,
  }

  specs[#specs + 1] = {
    name = "Questie item object drops provide objective and dungeon entrance locations",
    callback = function()
      local context = makeContext()
      context.questieDB.Item.GetAll = function(itemID, fields)
        if tonumber(itemID) ~= 6012 then return end
        if fields[1] == "startQuest" then return { 9102 } end
        if fields[1] == "name" then return { "Test Relic" } end
        if fields[1] == "npcDrops" then return { { 303 }, { 904, 905 } } end
      end
      context.questieDB.Object.GetAll = function(objectID)
        if objectID == 904 then
          return { "Relic Crate", { [100] = { { 25, 35 } } } }
        end
        if objectID == 905 then
          return { "Dungeon Relic", { [100] = { { -1, -1 } } } }
        end
      end
      context.questieDB.Support.Get = function(name)
        if name == "ZoneDB" then
          return {
            private = {
              areaIdToUiMapId = { [100] = 101 },
              areaIdToUiMapIdOverride = {},
              dungeons = {
                [100] = { "Test Dungeon", nil, 100, { { 100, 50, 50 } } },
              },
            },
          }
        end
      end
      context.questieDB.Quest = {
        Get = function(_, field)
          if field == "objectives" then return { [3] = { { 6012 } } } end
          if field == "objectivesText" then return { "Collect 1 Test Relic" } end
          if field == "name" then return "Object-drop objective" end
          if field == "startedBy" then return { {}, {}, { 6012 } } end
          if field == "finishedBy" then return { {}, {} } end
        end,
      }

      local sources = context.sources.ItemObjectiveSources(
        context.api, 6012, function() end, {})
      Harness.assertTrue(sources.questieObjectDropKnown)
      Harness.assertEqual(2, #sources.questieObjectDropIDs)
      Harness.assertEqual(2, #sources.questieObjectDropPoints)
      local usedDungeonEntrance = false
      local pointSummary = {}
      for _, point in ipairs(sources.questieObjectDropPoints) do
        pointSummary[#pointSummary + 1] = string.format(
          "%s:%s", tostring(point.recordID), tostring(point.questieDungeonEntrance))
        if point.recordID == 905 and point.questieDungeonEntrance then
          usedDungeonEntrance = true
        end
      end
      Harness.assertTrue(usedDungeonEntrance, table.concat(pointSummary, ", "))
      Harness.assertEqual("object",
        sources.questieObjectDropPoints[1].locationEntityType)
      local itemStarter = context.sources.QuestStarterPoints(context.api, 9102)
      Harness.assertTrue(#itemStarter > 0, "ordinary starter lookup includes item drops")
      local giverOnly = context.sources.QuestStarterPoints(context.api, 9102, true)
      Harness.assertEqual(0, #giverOnly, "giver-only lookup excludes item-drop objects")

      local plan, reason = context.sources.QuestTaskPlan(9102)
      Harness.assertTrue(type(plan) == "table", reason)
      Harness.assertEqual(1, #plan.goals)
      Harness.assertEqual(3, #plan.goals[1].points)
      Harness.assertEqual(0, plan.missing)
    end,
  }

  specs[#specs + 1] = {
    name = "Questie extra-objective points use cached NPC spawn data",
    callback = function()
      local context = makeContext()
      local questReads, npcReads, supportReads, positionReads = 0, 0, 0, 0
      context.questieDB.Quest = {
        Get = function(questID, field)
          Harness.assertEqual(9101, questID)
          Harness.assertEqual("extraObjectives", field)
          questReads = questReads + 1
          return { { nil, nil, nil, nil, { { "monster", 303 } } } }
        end,
      }
      context.questieDB.Support.Get = function(name)
        Harness.assertEqual("ZoneDB", name)
        supportReads = supportReads + 1
        return {
          private = {
            areaIdToUiMapId = { [100] = 101 },
            areaIdToUiMapIdOverride = {},
          },
        }
      end
      context.api.Provider = {
        Positions = function()
          positionReads = positionReads + 1
          return { { zone = 100, x = 1, y = 2 } }
        end,
      }
      context.questieDB.Npc.GetAll = function(npcID, fields)
        Harness.assertEqual(303, npcID)
        Harness.assertEqual("name", fields[1])
        Harness.assertEqual("spawns", fields[5])
        npcReads = npcReads + 1
        return { "Sand Crawler", "", nil, 0, { [100] = { { 61, 62 } } } }
      end

      local captured, captureReason =
        context.ToDo.MasterDataCatalog.GetQuestExtraObjectiveData(9101)
      Harness.assertTrue(type(captured) == "table", captureReason)
      Harness.assertEqual(1, #captured.npcs)
      Harness.assertEqual(101, captured.areaMap[100])
      Harness.assertEqual(61, captured.npcs[1].spawns[100][1][1])

      context.questieDB.Quest.Get = function()
        error("QuestieDB quest data must not be queried after catalog capture")
      end
      context.questieDB.Npc.GetAll = function()
        error("QuestieDB NPC data must not be queried after catalog capture")
      end
      context.questieDB.Support.Get = function()
        error("QuestieDB zone data must not be queried after catalog capture")
      end

      local first = context.sources.QuestExtraObjectivePoints(
        9101, "Sand Crawler")
      first[1].x = -1
      local second, reason, names = context.sources.QuestExtraObjectivePoints(
        9101, "Sand Crawler")

      Harness.assertNil(reason)
      Harness.assertEqual(1, #second)
      Harness.assertTrue(second[1].x ~= -1,
        "route points do not alias captured Questie spawn records")
      Harness.assertEqual("Sand Crawler", second[1].targetName)
      Harness.assertEqual(303, second[1].recordID)
      Harness.assertEqual("Sand Crawler", names[1])
      Harness.assertEqual(1, questReads)
      Harness.assertEqual(1, npcReads)
      Harness.assertEqual(1, supportReads)
      Harness.assertEqual(0, positionReads, "MapWise positions are not queried")

      local replacementQuestReads = 0
      context.ToDo.Ports.Set("questieDB", {
        Quest = {
          Get = function()
            replacementQuestReads = replacementQuestReads + 1
            return {}
          end,
        },
        Npc = { GetAll = function() return {} end },
        Item = {},
        Support = {
          Get = function()
            return {
              private = {
                areaIdToUiMapId = { [100] = 101 },
                areaIdToUiMapIdOverride = {},
              },
            }
          end,
        },
      })
      local _, replacementReason = context.sources.QuestExtraObjectivePoints(
        9101, "Sand Crawler")
      Harness.assertEqual(1, replacementQuestReads,
        "switching QuestieDB invalidates cached quest references")
      Harness.assertNotNil(replacementReason)
    end,
  }

  specs[#specs + 1] = {
    name = "mob XP sources include NPC levels and item drop rates",
    callback = function()
      local context = makeContext()
      context.ToDo.Ports.Set("questie", {
        ImportModule = function(_, name)
          if name == "DropDB" then
            return {
              GetItemDroprate = function(itemID, npcID)
                if itemID == 6011 and npcID == 303 then
                  return { 25, "test" }
                end
              end,
            }
          end
        end,
      })
      local targets, warning = context.sources.MobExperienceInfo({ 303, 304 }, 6011)
      Harness.assertEqual(2, #targets)
      Harness.assertEqual(12, targets[1].minLevel)
      Harness.assertEqual(14, targets[1].maxLevel)
      Harness.assertEqual(25, targets[1].dropRatePercent)
      Harness.assertEqual(20, targets[2].minLevel)
      Harness.assertNil(targets[2].dropRatePercent)
      Harness.assertStringContains(warning, "no usable drop rate")
    end,
  }

  specs[#specs + 1] = {
    name = "mob XP objective targets require confirmed hostile creatures",
    callback = function()
      local context = makeContext()
      local getAll = context.questieDB.Npc.GetAll
      context.questieDB.Npc.GetAll = function(id, fields)
        if fields[1] == "minLevel" and (id == 306 or id == 307) then
          return { 60, 60, 0 }
        end
        if id == 306 then return { "Credit", "", nil, 0, {} } end
        if id == 307 then return { "Friendly Guard", "", "A", 0, {} } end
        return getAll(id, fields)
      end

      local targets, warning =
        context.sources.MobExperienceInfo({ 303, 304, 306, 307 })
      Harness.assertEqual(2, #targets)
      Harness.assertEqual(303, targets[1].npcID,
        "an explicitly hostile NPC is retained for an Alliance character")
      Harness.assertEqual(304, targets[2].npcID,
        "QuestieDB nil friendliness means hostile to both factions")
      Harness.assertStringContains(warning, "Excluded 2")

      local excluded, exclusionReason = context.sources.MobExperienceInfo({ 306, 307 })
      Harness.assertEqual(0, #excluded)
      Harness.assertStringContains(exclusionReason, "no confirmed hostile creature")

      context.player.UnitFactionGroup = function() return nil end
      local unavailable, reason = context.sources.MobExperienceInfo({ 303 })
      Harness.assertNil(unavailable)
      Harness.assertStringContains(reason, "player's faction is unavailable")
    end,
  }

  specs[#specs + 1] = {
    name = "OneForAll farming points retain their mob IDs",
    callback = function()
      local context = makeContext()
      context.ToDo.Ports.Set("oneForAll", {
        REAGENT_SOURCES = { [6012] = { d = { 303 } } },
        REAGENT_MOBS = { [303] = { "Sand Crawler", 100, 10, 20 } },
      })
      local sources = context.sources.ItemObjectiveSources(
        context.api, 6012, function() end, { "farming" })
      Harness.assertEqual(303, sources.farmingMobIDs[1])
      Harness.assertEqual(303, sources.farmingPoints[1].recordID)
      Harness.assertEqual("enemy",
        sources.farmingPoints[1].locationEntityType)
      Harness.assertEqual("OneForAll", sources.farmingPoints[1].locationSource)
    end,
  }

  specs[#specs + 1] = {
    name = "missing OneForAll farming data adds no status detail",
    callback = function()
      local context = makeContext()
      context.ToDo.Ports.Set("oneForAll", {
        REAGENT_SOURCES = {},
        REAGENT_MOBS = {},
      })
      local sources = context.sources.ItemObjectiveSources(
        context.api, 6012, function() end, { "farming" })
      Harness.assertEqual(0, #sources.fallbackDetails.farming)
    end,
  }

  specs[#specs + 1] = {
    name = "crafted item AH fallbacks use Questie data without client item reads",
    callback = function()
      local context = makeContext()
      local originalNPCGetAll = context.questieDB.Npc.GetAll
      context.questieDB.Enum.npcFlags.AUCTIONEER = 4096
      context.questieDB.Npc.GetAllIds = function()
        return { 301, 302, 303, 304, 305 }
      end
      context.questieDB.Npc.GetAll = function(npcID, fields)
        if tonumber(npcID) == 305 then
          return {
            "Auctioneer",
            "",
            "AH",
            4096,
            { [100] = { { 25, 25 } } },
          }
        end
        return originalNPCGetAll(npcID, fields)
      end
      context.questieDB.Item.GetAll = function(itemID, fields)
        if tonumber(itemID) ~= 6011 then return nil end
        local values = {}
        for index, field in ipairs(fields) do
          if field == "name" then values[index] = "Craftable Quest Item"
          elseif field == "npcDrops" then values[index] = { 303 }
          elseif field == "class" then values[index] = 15
          elseif field == "flags" then values[index] = 0 end
        end
        return values
      end
      context.player.GetItemInfo = function()
        error("item planning must not query GetItemInfo")
      end
      context.player.C_Item = {
        GetItemInfo = function() error("item planning must not query C_Item") end,
        RequestLoadItemDataByID = function()
          error("item planning must not request client item data")
        end,
      }
      context.player.C_TooltipInfo = {
        GetItemByID = function() error("item planning must not read item tooltips") end,
      }
      context.ToDo.Ports.Set("oneForAll", {
        REAGENT_SOURCES = { [6011] = { d = { 303 } } },
        REAGENT_MOBS = { [303] = { "Sand Crawler", 100, 60, 60 } },
      })
      local recipes = context.ToDo.RecipeCatalog
      recipes.Set({ [9001] = { name = "Craftable Quest Item", professionID = 185,
        professionName = "Cooking", outputItemID = 6011,
        reagents = { { itemID = 2589, count = 1 } } } })
      recipes.SetCharacter({})

      local withoutProfession = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end, { "auctionHouse", "farming", "crafting" })
      Harness.assertTrue(#withoutProfession.auctionHousePoints > 0,
        "unclassified crafted items default to an Auction House source")
      Harness.assertTrue(table.concat(
        withoutProfession.fallbackDetails.auctionHouse, " "):find("assume", 1, true) ~= nil)
      Harness.assertTrue(#withoutProfession.farmingPoints > 0)
      Harness.assertEqual(0, #withoutProfession.crafts,
        "an unlearned recipe is not a craft option")

      recipes.SetCharacter({ knownRecipes = { [9001] = true } })
      local withProfession = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end, { "auctionHouse", "farming", "crafting" })
      recipes.Set({})
      recipes.SetCharacter({})
      Harness.assertTrue(#withProfession.auctionHousePoints > 0)
      Harness.assertTrue(#withProfession.farmingPoints > 0)
      Harness.assertEqual(1, #withProfession.crafts)
      Harness.assertEqual(9001, withProfession.crafts[1].recipe.recipeID)
      Harness.assertNil(withProfession.crafts[1].stationPoints,
        "a recipe without tools can be crafted anywhere")
    end,
  }

  specs[#specs + 1] = {
    name = "Questie NO_AUCTION flags suppress purchase but not vendor or crafting sources",
    callback = function()
      local context = makeContext()
      local npcGetAll = context.questieDB.Npc.GetAll
      context.questieDB.Enum.itemFlags = { QUEST_ITEM = 2, NO_AUCTION = 1 }
      context.questieDB.Enum.npcFlags.AUCTIONEER = 4096
      context.questieDB.Npc.GetAllIds = function() return { 301, 305 } end
      context.questieDB.Npc.GetAll = function(id, fields)
        if tonumber(id) == 305 then
          return { "Auctioneer", "", "AH", 4096, { [100] = { { 25, 25 } } } }
        end
        return npcGetAll(id, fields)
      end
      context.questieDB.Item.GetAll = function(id, fields)
        local result = {}
        for index, field in ipairs(fields) do
          if field == "name" then result[index] = "Item " .. id
          elseif field == "npcDrops" then result[index] = { 303 }
          elseif field == "vendors" then result[index] = { 301 }
          elseif field == "class" then result[index] = 15
          elseif field == "flags" then result[index] = 1 end
        end
        return result
      end
      context.player.GetItemInfo = function()
        error("item planning must not query GetItemInfo")
      end
      context.player.C_TooltipInfo = {
        GetItemByID = function() error("item planning must not read item tooltips") end,
      }
      local recipes = context.ToDo.RecipeCatalog
      local reagents = { { itemID = 2589, count = 1 } }
      recipes.Set({
        [9001] = { name = "Item 6011", outputItemID = 6011, reagents = reagents },
      })
      recipes.SetCharacter({ knownRecipes = { [9001] = true } })
      local sources = context.sources.ItemObjectiveSources(context.api, 6011)
      Harness.assertEqual(0, #sources.auctionHousePoints)
      Harness.assertTrue(#sources.vendorPoints > 0)
      Harness.assertTrue(#sources.questieMobDropPoints > 0)
      Harness.assertEqual(1, #sources.crafts)
      Harness.assertTrue(sources.precollectable)
      recipes.Set({})
      recipes.SetCharacter({})
    end,
  }

  specs[#specs + 1] = {
    name = "disabled class skills do not scan profession recipe inventory",
    callback = function()
      local context = makeContext()
      local itemIDs, itemRows = {}, {}
      for index = 1, 1000 do
        local itemID = 7000 + index
        itemIDs[#itemIDs + 1] = itemID
        itemRows[itemID] = { "Blacksmithing recipe", 9, 4, 0, { 301 } }
      end
      itemIDs[#itemIDs + 1] = 8001
      itemRows[8001] = { "Cooking recipe", 9, 5, 8001, { 301 } }
      function context.questieDB.Item.GetAllIds()
        return itemIDs
      end
      function context.questieDB.Item.GetAll(id)
        return itemRows[id]
      end

      local itemCountCalls = 0
      context.player.GetItemCount = function()
        itemCountCalls = itemCountCalls + 1
        return 0
      end
      classSkillStops(context)
      Harness.assertEqual(0, itemCountCalls)
    end,
  }

  specs[#specs + 1] = {
    name = "switching QuestieDB endpoints refreshes class trainer data",
    callback = function()
      local context = makeContext()
      local projected = ToDo.ActionState.Create({
        level = 10,
        faction = "Alliance",
        class = "Mage",
        classID = 8,
        classTrainerSpellsDue = { { 10, 8888, "Frostbolt", 1 } },
      })
      local settings = { goalFilters = { classSkills = true } }
      local stops, missing = context.sources.CollectClassSkillStops(
        context.api, settings, function() end, projected)
      Harness.assertEqual(1, #stops)
      Harness.assertEqual(0, missing)

      local replacement = {
        Npc = {},
        Item = {},
        Support = {},
      }
      function replacement.RequireContract(version)
        return version == 4
      end
      function replacement.Npc.GetAllIds()
        return {}
      end
      function replacement.Item.GetAllIds()
        return {}
      end
      function replacement.Support.Get(name)
        if name == "ZoneDB" then
          return {
            private = {
              areaIdToUiMapId = { [100] = 101 },
              areaIdToUiMapIdOverride = {},
            },
          }
        end
      end

      context.ToDo.Ports.Set("questieDB", replacement)
      local warning
      stops, missing, warning = context.sources.CollectClassSkillStops(
        context.api, settings, function() end, projected)
      Harness.assertEqual(0, #stops)
      Harness.assertEqual(1, missing)
      Harness.assertStringContains(warning, "no located class trainer")
    end,
  }

  specs[#specs + 1] = {
    name = "class skill catalog excludes profession skill progression",
    callback = function()
      local context = makeContext()
      local projected = ToDo.ActionState.Create({
        level = 35,
        faction = "Alliance",
        class = "Mage",
        classID = 8,
        classTrainerSpellsDue = {},
        professions = {
          Cooking = { name = "Cooking", skillLine = 185, skill = 150, maxSkill = 150 },
        },
      })
      local stops, missing = context.sources.CollectClassSkillStops(context.api, {
        goalFilters = { classSkills = true },
      }, function() end, projected)

      Harness.assertEqual(0, #stops)
      Harness.assertEqual(0, missing)
    end,
  }

  specs[#specs + 1] = {
    name = "projected class training consumes the due-spell state",
    callback = function()
      local context = makeContext()
      local projected = ToDo.ActionState.Create({
        level = 10,
        faction = "Alliance",
        class = "Mage",
        classID = 8,
        classTrainerSpellsDue = { { 10, 8888, "Frostbolt", 1 } },
      })
      local db = {
        goalFilters = {
          classSkills = true,
        },
      }

      local stops = context.sources.CollectClassSkillStops(
        context.api, db, function() end, projected)
      Harness.assertEqual(1, #stops)
      Harness.assertEqual("classSkill", stops[1].kind)
      Harness.assertEqual(8888, stops[1].spellID)
      Harness.assertEqual("Learn Frostbolt (Rank 1)", stops[1].questTitle)

      local trained, emitted = ToDo.ActionState.Reduce(projected, {
        type = "train",
        skillID = 1,
        value = 1,
        maxValue = 1,
        spellID = 8888,
      })
      Harness.assertEqual("SPELLS_CHANGED", emitted[2].name)
      stops = context.sources.CollectClassSkillStops(
        context.api, db, function() end, trained)
      Harness.assertEqual(0, #stops)
      Harness.assertEqual(1, #projected.classTrainerSpellsDue)
      Harness.assertEqual(0, #trained.classTrainerSpellsDue)
    end,
  }

  specs[#specs + 1] = {
    name = "class skill blacklist omits only the ignored spell",
    callback = function()
      local context = makeContext()
      local projected = ToDo.ActionState.Create({
        level = 10,
        faction = "Alliance",
        class = "Mage",
        classID = 8,
        classTrainerSpellsDue = {
          { 10, 8888, "Frostbolt", 1 },
          { 10, 9999, "Fire Blast", 1 },
        },
      })
      local db = {
        goalFilters = { classSkills = true },
        classSkillBlacklist = { [8888] = "Learn Frostbolt (Rank 1)" },
      }

      local stops, missing =
        context.sources.CollectClassSkillStops(
          context.api, db, function() end, projected)
      Harness.assertEqual(1, #stops)
      Harness.assertEqual(9999, stops[1].spellID)
      Harness.assertEqual("Learn Fire Blast (Rank 1)", stops[1].questTitle)
      Harness.assertEqual(0, missing)
    end,
  }

  return specs
end
