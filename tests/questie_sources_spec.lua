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
      [303] = { 12, 14 },
      [304] = { 20, 20 },
    }
    local questieDB = {
      Enum = { npcFlags = { TRAINER = 16 } },
      Npc = {},
      Item = {},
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
        return levels and { levels[1], levels[2] }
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
    loadAddonChunk("SimulationState.lua", ToDo)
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

  local function skillStops(context, projectedState)
    return context.sources.CollectSkillStops(context.api, {
      taskFilters = {
        cookingSkill = true,
        cookingRecipes = false,
        classSkills = false,
      },
      trainerChecks = {},
    }, function() end, projectedState)
  end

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
          if name == "QuestieDB" then
            return {
              GetItemDroprate = function(itemID, npcID)
                if itemID == 6011 and npcID == 303 then
                  return { dropRatePercent = 25, source = "test" }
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
    end,
  }

  specs[#specs + 1] = {
    name = "quest item source alternatives coexist and crafting requires a profession",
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
      context.ToDo.Ports.Set("oneForAll", {
        REAGENT_SOURCES = { [6011] = { d = { 303 } } },
        REAGENT_MOBS = { [303] = { "Sand Crawler", 100, 60, 60 } },
        PROFESSION_RECIPES = {
          Cooking = {
            { i = 6011, n = "Craftable Quest Item", req = 1, s = 9001, reagents = {} },
          },
        },
      })

      context.player.GetProfessions = function() return nil end
      local withoutProfession = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end)
      Harness.assertTrue(#withoutProfession.auctionHousePoints > 0)
      Harness.assertTrue(#withoutProfession.farmingPoints > 0)
      Harness.assertEqual(0, #withoutProfession.craftingPoints)

      context.player.GetProfessions = function() return 1 end
      context.player.IsPlayerSpell = function() return false end
      local withProfession = context.sources.ItemObjectiveSources(
        context.api, 6011, function() end)
      Harness.assertTrue(#withProfession.auctionHousePoints > 0)
      Harness.assertTrue(#withProfession.farmingPoints > 0)
      Harness.assertTrue(#withProfession.craftingPoints > 0)
    end,
  }

  specs[#specs + 1] = {
    name = "profession cap eligibility responds to level-up state",
    callback = function()
      local context = makeContext()
      local stops, missing = skillStops(context)
      Harness.assertEqual(0, #stops)
      Harness.assertEqual(0, missing)

      local eventLevel, eventObserved
      context.player:On("PLAYER_LEVEL_UP", function(_, level)
        eventLevel = level
        eventObserved = context.player.level
      end)
      context.player:LevelUp(35)
      Harness.assertEqual(35, eventLevel)
      Harness.assertEqual(35, eventObserved)

      stops, missing = skillStops(context)
      Harness.assertEqual(2, #stops)
      Harness.assertEqual("skillTarget", stops[1].kind)
      Harness.assertEqual(300, stops[1].skillTarget)
      Harness.assertTrue(stops[1].noLocation)
      Harness.assertEqual("cookingSkill", stops[2].kind)
      Harness.assertEqual("Cooking skill trainer", stops[2].questTitle)
      Harness.assertEqual(185, stops[2].skillID)
      Harness.assertEqual("Cooking", stops[2].profession)
      Harness.assertEqual(300, stops[2].skillCapTarget)
      Harness.assertEqual(0, missing)
    end,
  }

  specs[#specs + 1] = {
    name = "future profession targets exclude achieved tiers",
    callback = function()
      local context = makeContext()
      context.player.profession.skill = 224
      context.player:LevelUp(35)

      local stops, missing = skillStops(context)
      Harness.assertEqual(2, #stops)
      Harness.assertEqual("skillTarget", stops[1].kind)
      Harness.assertEqual(225, stops[1].skillTarget)
      Harness.assertEqual("skillTarget", stops[2].kind)
      Harness.assertEqual(300, stops[2].skillTarget)
      Harness.assertEqual(0, missing)
    end,
  }

  specs[#specs + 1] = {
    name = "future profession targets use two minutes per remaining skill point",
    callback = function()
      local context = makeContext()
      local projected = ToDo.SimulationState.Create({
        level = 20,
        faction = "Alliance",
        professions = {
          Cooking = { name = "Cooking", skillLine = 185, skill = 100, maxSkill = 150 },
        },
      })
      local stops, missing = context.sources.CollectSkillStops(context.api, {
        taskFilters = {
          cookingSkill = true,
          cookingRecipes = false,
          classSkills = false,
        },
        trainerChecks = {},
        includeFutureSkillTargets = true,
      }, function() end, projected)

      Harness.assertEqual(3, #stops)
      Harness.assertEqual(150, stops[1].skillTarget)
      Harness.assertEqual(6000, stops[1].estimatedTaskSeconds)
      Harness.assertEqual(225, stops[2].skillTarget)
      Harness.assertEqual(15000, stops[2].estimatedTaskSeconds)
      Harness.assertEqual(300, stops[3].skillTarget)
      Harness.assertEqual(24000, stops[3].estimatedTaskSeconds)
      for _, stop in ipairs(stops) do
        Harness.assertTrue(stop.noLocation)
        Harness.assertNil(stop.points)
      end
      Harness.assertEqual(0, missing)
    end,
  }

  specs[#specs + 1] = {
    name = "profession matching checks inventory only for selected recipe subclasses",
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
      skillStops(context)
      Harness.assertEqual(1, itemCountCalls)
    end,
  }

  specs[#specs + 1] = {
    name = "switching QuestieDB endpoints does not reuse cached trainer data",
    callback = function()
      local context = makeContext()
      context.player:LevelUp(35)
      local stops, missing, warning = skillStops(context)
      Harness.assertEqual(2, #stops)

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
      stops, missing, warning = skillStops(context)
      Harness.assertEqual(1, #stops)
      Harness.assertEqual("skillTarget", stops[1].kind)
      Harness.assertTrue(missing > 0)
      Harness.assertStringContains(warning, "rank-specific")
    end,
  }

  specs[#specs + 1] = {
    name = "projected training eligibility ignores live profession level state",
    callback = function()
      local context = makeContext()
      local projected = ToDo.SimulationState.Create({
        level = 35,
        faction = "Alliance",
        professions = {
          Cooking = { name = "Cooking", skillLine = 185, skill = 225, maxSkill = 225 },
        },
      })

      local stops, missing = skillStops(context, projected)
      Harness.assertEqual(2, #stops)
      Harness.assertEqual("skillTarget", stops[1].kind)
      Harness.assertEqual(300, stops[1].skillTarget)
      Harness.assertEqual("Cooking skill trainer", stops[2].questTitle)
      Harness.assertEqual(0, missing)
      Harness.assertEqual(20, context.player.level)
      Harness.assertEqual(225, context.player.profession.skill)
    end,
  }

  specs[#specs + 1] = {
    name = "projected maxed profession has no remaining trainer upgrade",
    callback = function()
      local context = makeContext()
      local projected = ToDo.SimulationState.Create({
        level = 35,
        faction = "Alliance",
        professions = {
          Cooking = { name = "Cooking", skillLine = 185, skill = 300, maxSkill = 300 },
        },
      })
      local stops, missing = skillStops(context, projected)
      if #stops ~= 0 then
        error("unexpected projected stop: " .. tostring(stops[1].questTitle)
          .. " " .. tostring(stops[1].objectiveText)
          .. " " .. table.concat(stops[1].details or {}, "|"))
      end
      Harness.assertEqual(0, missing)
    end,
  }

  specs[#specs + 1] = {
    name = "projected class training consumes the due-spell state",
    callback = function()
      local context = makeContext()
      local projected = ToDo.SimulationState.Create({
        level = 10,
        faction = "Alliance",
        class = "Mage",
        classID = 8,
        classTrainerSpellsDue = { { 10, 8888, "Frostbolt", 1 } },
      })
      local db = {
        taskFilters = {
          classSkills = true,
        },
        trainerChecks = {},
      }

      local stops = context.sources.CollectSkillStops(context.api, db, function() end, projected)
      Harness.assertEqual(1, #stops)
      Harness.assertEqual("classSkill", stops[1].kind)
      Harness.assertEqual(8888, stops[1].spellID)
      Harness.assertEqual("Learn Frostbolt (Rank 1)", stops[1].questTitle)

      local trained, emitted = ToDo.SimulationState.Reduce(projected, {
        type = "train",
        skillID = 1,
        value = 1,
        maxValue = 1,
        spellID = 8888,
      })
      Harness.assertEqual("SPELLS_CHANGED", emitted[2].name)
      stops = context.sources.CollectSkillStops(context.api, db, function() end, trained)
      Harness.assertEqual(0, #stops)
      Harness.assertEqual(1, #projected.classTrainerSpellsDue)
      Harness.assertEqual(0, #trained.classTrainerSpellsDue)
    end,
  }

  specs[#specs + 1] = {
    name = "class skill blacklist omits only the ignored spell",
    callback = function()
      local context = makeContext()
      local projected = ToDo.SimulationState.Create({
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
        taskFilters = { classSkills = true },
        trainerChecks = {},
        classSkillBlacklist = { [8888] = "Learn Frostbolt (Rank 1)" },
      }

      local stops, missing =
        context.sources.CollectSkillStops(context.api, db, function() end, projected)
      Harness.assertEqual(1, #stops)
      Harness.assertEqual(9999, stops[1].spellID)
      Harness.assertEqual("Learn Fire Blast (Rank 1)", stops[1].questTitle)
      Harness.assertEqual(0, missing)
    end,
  }

  return specs
end
