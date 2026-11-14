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
    function questieDB.Npc.GetAll(id)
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
      sources = {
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
      Harness.assertEqual(1, #stops)
      Harness.assertEqual("cookingSkill", stops[1].kind)
      Harness.assertEqual("Cooking skill trainer", stops[1].questTitle)
      Harness.assertEqual(0, missing)
    end,
  }

  specs[#specs + 1] = {
    name = "below-cap profession skill does not create an upgrade task",
    callback = function()
      local context = makeContext()
      context.player.profession.skill = 224
      context.player:LevelUp(35)

      local stops, missing = skillStops(context)
      Harness.assertEqual(0, #stops)
      Harness.assertEqual(0, missing)
    end,
  }

  specs[#specs + 1] = {
    name = "switching QuestieDB endpoints does not reuse cached trainer data",
    callback = function()
      local context = makeContext()
      context.player:LevelUp(35)
      local stops, missing, warning = skillStops(context)
      Harness.assertEqual(1, #stops)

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
      Harness.assertEqual(0, #stops)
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
      Harness.assertEqual(1, #stops)
      Harness.assertEqual("Cooking skill trainer", stops[1].questTitle)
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
        sources = {
          classSkills = true,
        },
        trainerChecks = {},
      }

      local stops = context.sources.CollectSkillStops(context.api, db, function() end, projected)
      Harness.assertEqual(1, #stops)
      Harness.assertEqual("classSkill", stops[1].kind)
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

  return specs
end
