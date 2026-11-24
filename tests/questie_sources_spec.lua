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
        nil,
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
    }
    local npcExperienceLevels = {
      [303] = { 12, 14, 0 },
      [304] = { 20, 20, 1 },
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
    name = "Questie nearby enemy spawns are ordered by distance and exclude friendly NPCs",
    callback = function()
      local context = makeContext()
      context.questieDB.Npc.GetAllIds = function()
        return { 301, 302, 303, 304 }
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
      Harness.assertEqual(304, spawns[1][2].npcID)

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
    name = "Questie item object drops provide objective and dungeon-entry locations",
    callback = function()
      local context = makeContext()
      context.questieDB.Item.GetAll = function(itemID, fields)
        if tonumber(itemID) ~= 6012 then return end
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
    name = "PvP item AH alternatives require confirmed eligibility",
    callback = function()
      local context = makeContext()
      local originalNPCGetAll = context.questieDB.Npc.GetAll
      local itemBindType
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
        if itemBindType == nil then return nil end
        return "Craftable Quest Item", nil, nil, nil, nil, nil, nil, nil, nil, nil,
          nil, 15, 1, itemBindType, 10
      end
      context.player.ITEM_UNIQUE = "Unique"
      context.player.ITEM_UNIQUE_MULTIPLE = "Unique (%d)"
      context.player.C_TooltipInfo = { GetItemByID = function()
        return { lines = { { leftText = "Craftable Quest Item" },
          { leftText = "Non-unique item" } } }
      end }
      context.ToDo.Ports.Set("oneForAll", {
        REAGENT_SOURCES = { [6011] = { d = { 303 } } },
        REAGENT_MOBS = { [303] = { "Sand Crawler", 100, 60, 60 } },
      })
      local recipes = context.ToDo.RecipeCatalog
      recipes.Set({ [9001] = { name = "Craftable Quest Item", professionID = 185,
        professionName = "Cooking", outputItemID = 6011,
        reagents = { { itemID = 2589, count = 1 } } } })
      recipes.SetCharacter({})

      context.player.GetProfessions = function() return nil end
      local withoutProfession = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end)
      Harness.assertEqual(0, #withoutProfession.auctionHousePoints,
        "unknown uniqueness without client bind data is not bought")

      local unknownPvPItem = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end, nil, true)
      Harness.assertEqual(0, #unknownPvPItem.auctionHousePoints,
        "unknown binding data must not be assumed auctionable for PvP quest items")
      Harness.assertFalse(table.concat(
        unknownPvPItem.fallbackDetails.auctionHouse, " "):find("binding data", 1, true) ~= nil)
      Harness.assertTrue(#withoutProfession.farmingPoints > 0)
      Harness.assertEqual(0, #withoutProfession.crafts,
        "an unlearned recipe is not a craft option")

      itemBindType = 1
      local boundItem = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end, nil, true)
      Harness.assertEqual(0, #boundItem.auctionHousePoints,
        "bind-on-pickup items must not produce an Auction House option")

      itemBindType = 2
      local auctionableItem = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end, nil, true)
      Harness.assertTrue(#auctionableItem.auctionHousePoints > 0,
        "confirmed bind-on-equip items may be bought from the Auction House")

      -- WoW Forever exposes only C_Item.GetItemInfo (no legacy global).
      local legacyGetItemInfo = context.player.GetItemInfo
      context.player.GetItemInfo = nil
      context.player.C_Item = { GetItemInfo = legacyGetItemInfo }
      itemBindType = 4
      local cItemQuestBound = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end, nil, true)
      Harness.assertEqual(0, #cItemQuestBound.auctionHousePoints,
        "C_Item quest-bound items must not produce an Auction House option")
      Harness.assertFalse(cItemQuestBound.precollectable)
      context.player.C_Item = nil
      context.player.GetItemInfo = legacyGetItemInfo
      itemBindType = 2

      recipes.SetCharacter({ knownRecipes = { [9001] = true } })
      local withProfession = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end)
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
    name = "unique objective items do not offer purchase sources but may be crafted",
    callback = function()
      local context = makeContext()
      local npcGetAll = context.questieDB.Npc.GetAll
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
          elseif field == "flags" then result[index] = 0 end
        end
        return result
      end
      context.player.GetItemInfo = function(id)
        return "Item " .. id, nil, nil, nil, nil, nil, nil, nil, nil, nil,
          nil, 15, 1, 2
      end
      context.player.ITEM_UNIQUE = "Einzigartig"
      context.player.ITEM_UNIQUE_MULTIPLE = "Einzigartig (%d)"
      local loaded = false
      context.player.C_TooltipInfo = { GetItemByID = function(id)
        if not loaded then return { lines = { { leftText = "Retrieving item information" } } } end
        local label = id == 6011 and "Einzigartig"
          or id == 6012 and "Einzigartig (2)" or "Other"
        return { lines = { { leftText = "Item " .. id }, { leftText = label } } }
      end }
      local recipes = context.ToDo.RecipeCatalog
      local reagents = { { itemID = 2589, count = 1 } }
      recipes.Set({
        [9001] = { name = "Item 6011", outputItemID = 6011, reagents = reagents },
        [9002] = { name = "Item 6012", outputItemID = 6012, reagents = reagents },
        [9003] = { name = "Item 6013", outputItemID = 6013, reagents = reagents },
      })
      recipes.SetCharacter({ knownRecipes = { [9001] = true, [9002] = true, [9003] = true } })
      local unavailable = context.sources.ItemObjectiveSources(context.api, 6011)
      Harness.assertNil(unavailable.unique)
      Harness.assertNotNil(unavailable.uniquenessWarning)
      -- Unknown uniqueness keeps purchase and craft options available.
      Harness.assertTrue(#unavailable.auctionHousePoints > 0)
      Harness.assertTrue(#unavailable.vendorPoints > 0)
      Harness.assertTrue(#unavailable.questieMobDropPoints > 0)
      loaded = true
      for _, itemID in ipairs({ 6011, 6012 }) do
        local sources = context.sources.ItemObjectiveSources(context.api, itemID)
        Harness.assertTrue(sources.unique)
        Harness.assertEqual(0, #sources.auctionHousePoints)
        Harness.assertEqual(0, #sources.vendorPoints)
        Harness.assertEqual(1, #sources.crafts,
          "a unique item the character can craft is still a craft option")
        Harness.assertTrue(#sources.questieMobDropPoints > 0)
        Harness.assertTrue(sources.precollectable)
      end
      local ordinary = context.sources.ItemObjectiveSources(context.api, 6013)
      Harness.assertFalse(ordinary.unique)
      Harness.assertTrue(#ordinary.auctionHousePoints > 0)
      Harness.assertTrue(#ordinary.vendorPoints > 0)
      Harness.assertEqual(1, #ordinary.crafts)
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
