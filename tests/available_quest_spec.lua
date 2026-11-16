return function(Harness, fixtures, loadAddonChunk)
  local specs = {}

  local function makeContext()
    local ToDo = {}
    local function load(fileName)
      return loadAddonChunk(fileName, ToDo)
    end
    load("IntegrationPorts.lua")
    load("SimulationState.lua")
    load("QuestAvailability.lua")
    load("RouteSimulation.lua")
    load("QuestSelection.lua")
    load("MasterDataCatalog.lua")
    load("RouteEventPolicy.lua")
    load("RouteBuildLifecycle.lua")
    load("RouteRefreshCoordinator.lua")
    load("QuestieSources.lua")
    load("BookSources.lua")
    load("WalkRouteRefinement.lua")

    local player = fixtures.FakeWoWClient.new({
      level = 20,
      faction = "Alliance",
      position = { mapID = 101, x = 0.1, y = 0.1, zone = "Test Zone" },
    })
    player.C_Map.GetWorldPosFromMapPos = function(_, point)
      return 0, { x = point.x * 10000, y = point.y * 10000 }
    end
    player.SlashCmdList = {}

    local questDefinitions = {
      [7001] = {
        id = 7001,
        name = "First quest",
        minLevel = 1,
        starts = { NPC = { 801 } },
      },
      [7002] = {
        id = 7002,
        name = "Chained quest",
        minLevel = 1,
        requires = { 7001 },
        preQuestSingle = { 7001 },
        starts = { NPC = { 802 } },
      },
      [7003] = {
        id = 7003,
        name = "Level-gated quest",
        minLevel = 25,
        requiredLevel = 25,
        starts = { NPC = { 803 } },
      },
      [7004] = {
        id = 7004,
        name = "Opposing faction quest",
        minLevel = 1,
        starts = { NPC = { 804 } },
      },
      [7005] = {
        id = 7005,
        name = "High-level available quest",
        minLevel = 1,
        starts = { NPC = { 805 } },
      },
      [7006] = {
        id = 7006,
        name = "Profession-gated quest",
        minLevel = 1,
        requiredSkill = { 185, 100 },
        starts = { NPC = { 806 } },
      },
      [7007] = {
        id = 7007,
        name = "Spell-gated quest",
        minLevel = 1,
        requiredSpell = 9999,
        starts = { NPC = { 807 } },
      },
    }

    local questRows = {
      [7001] = {
        name = "First quest",
        requiredLevel = 1,
        level = 1,
        Starts = { NPC = { 801 } },
      },
      [7002] = {
        name = "Chained quest",
        requiredLevel = 1,
        level = 1,
        preQuestSingle = { 7001 },
        Starts = { NPC = { 802 } },
      },
      [7003] = {
        name = "Level-gated quest",
        requiredLevel = 25,
        level = 25,
        Starts = { NPC = { 803 } },
      },
      [7004] = {
        name = "Opposing faction quest",
        requiredLevel = 1,
        level = 1,
        Starts = { NPC = { 804 } },
      },
      [7005] = {
        name = "High-level available quest",
        requiredLevel = 1,
        level = 25,
        Starts = { NPC = { 805 } },
      },
      [7006] = {
        name = "Profession-gated quest",
        requiredLevel = 1,
        level = 10,
        requiredSkill = { 185, 100 },
        Starts = { NPC = { 806 } },
      },
      [7007] = {
        name = "Spell-gated quest",
        requiredLevel = 1,
        level = 10,
        requiredSpell = 9999,
        Starts = { NPC = { 807 } },
      },
    }
    local npcRows = {
      [801] = { name = "First Giver", friendlyToFaction = "AH", spawns = { [100] = { { 10, 10 } } } },
      [802] = { name = "Chain Giver", friendlyToFaction = "AH", spawns = { [100] = { { 20, 20 } } } },
      [803] = { name = "Level Giver", friendlyToFaction = "AH", spawns = { [100] = { { 30, 30 } } } },
      [804] = { name = "Enemy Giver", friendlyToFaction = "H", spawns = { [100] = { { 40, 40 } } } },
      [805] = { name = "High-level Giver", friendlyToFaction = "AH", spawns = { [100] = { { 60, 60 } } } },
      [806] = { name = "Profession Giver", friendlyToFaction = "AH", spawns = { [100] = { { 70, 70 } } } },
      [807] = { name = "Spell Giver", friendlyToFaction = "AH", spawns = { [100] = { { 80, 80 } } } },
      [301] = {
        name = "Artisan Cook",
        subName = "Artisan Cooking Trainer",
        friendlyToFaction = "AH",
        npcFlags = 16,
        spawns = { [100] = { { 50, 50 } } },
      },
    }

    local availableModule = { __availableQuests = {} }
    function availableModule.__getPassState()
      return false
    end
    local zoneDB = {}
    function zoneDB:GetUiMapIdByAreaId(areaID)
      return areaID == 100 and 101 or nil
    end
    local questieDB = {}
    function questieDB.GetQuest(id)
      return questRows[id]
    end
    function questieDB:GetNPC(id)
      return npcRows[id]
    end
    function questieDB:GetObject()
      return nil
    end
    function questieDB:GetItem()
      return nil
    end

    local questieLoader = {}
    function questieLoader:ImportModule(name)
      if name == "AvailableQuests" then return availableModule end
      if name == "ZoneDB" then return zoneDB end
      if name == "QuestieDB" then return questieDB end
    end

    local libNpcRows = {}
    for npcID, row in pairs(npcRows) do
      libNpcRows[npcID] = row
    end
    local libQuestieDB = {
      Enum = { npcFlags = { TRAINER = 16 } },
      Npc = {},
      Item = {},
      Quest = {},
      Support = {},
    }
    function libQuestieDB.RequireContract(version)
      return version == 4
    end
    function libQuestieDB.Npc.GetAllIds()
      local npcIDs = {}
      for npcID in pairs(libNpcRows) do npcIDs[#npcIDs + 1] = npcID end
      table.sort(npcIDs)
      return npcIDs
    end
    function libQuestieDB.Npc.GetAll(npcID, fields)
      local row = libNpcRows[npcID]
      if not row then return nil end
      local values = {}
      for index, fieldName in ipairs(fields) do
        local value = row[fieldName]
        if fieldName == "npcFlags" then value = row.npcFlags end
        values[index] = value
      end
      return values
    end
    function libQuestieDB.Item.GetAllIds()
      return {}
    end
    function libQuestieDB.Item.GetAll()
      return nil
    end
    function libQuestieDB.Quest.GetAllIds()
      return {}
    end
    function libQuestieDB.Quest.GetAll()
      return nil
    end
    function libQuestieDB.Support.Get(name)
      if name == "ZoneDB" then
        return {
          private = {
            areaIdToUiMapId = { [100] = 101 },
            areaIdToUiMapIdOverride = {},
            dungeons = {},
          },
        }
      end
    end

    local book = {
      itemId = 9001,
      questId = 9001,
      name = "Projected library book",
      status = "verified",
      zone = "Test Zone",
      subzone = "Library shelf",
      x = 50,
      y = 50,
      container = "Bookshelf",
    }
    local oneForAll = {
      BOOKS = { book },
      MAP_IDS = { ["Test Zone"] = 101 },
    }
    function oneForAll:GetBookState(candidate)
      if player.completedQuests[candidate.questId] then return "done" end
      if player:GetBagCount(candidate.itemId) > 0 then return "bag" end
      return "missing"
    end
    function oneForAll:ItemName(itemID, fallback)
      for _, candidate in ipairs(self.BOOKS) do
        if candidate.itemId == itemID then return candidate.name end
      end
      return fallback
    end
    function oneForAll:FindMapID(zone)
      return self.MAP_IDS[zone]
    end

    local function refreshAvailable()
      local available = {}
      for questID, definition in pairs(questDefinitions) do
        local eligible = not player.quests[questID]
          and not player.completedQuests[questID]
          and player.level >= definition.minLevel
        for _, requiredQuestID in ipairs(definition.requires or {}) do
          if not player.completedQuests[requiredQuestID] then eligible = false end
        end
        if definition.requiredSkill or definition.requiredSpell then eligible = false end
        if eligible then available[questID] = true end
      end
      availableModule.__availableQuests = available
    end
    player:On("QUEST_ACCEPTED", refreshAvailable)
    player:On("QUEST_TURNED_IN", refreshAvailable)
    player:On("PLAYER_LEVEL_UP", refreshAvailable)
    refreshAvailable()

    local mapwise = {}
    function mapwise:World(mapID, x, y, name)
      return {
        c = 0,
        x = x * 10000,
        y = y * 10000,
        mapID = mapID,
        zone = "Test Zone",
        n = name,
      }
    end
    mapwise.Distance = function(first, second)
      local dx, dy = first.x - second.x, first.y - second.y
      return math.sqrt(dx * dx + dy * dy)
    end
    mapwise.DistanceSquared = function(first, second)
      local dx, dy = first.x - second.x, first.y - second.y
      return dx * dx + dy * dy
    end
    function mapwise:Player()
      return {
        c = 0,
        x = player.position.x * 10000,
        y = player.position.y * 10000,
        mapID = player.position.mapID,
        zone = player.position.zone,
      }
    end

    local endpoints = {
      wow = player,
      questie = questieLoader,
      questieDB = libQuestieDB,
      mapwise = { RoutePlanner = mapwise },
      oneForAll = oneForAll,
    }
    ToDo.Ports.Reset()
    for name, endpoint in pairs(endpoints) do ToDo.Ports.Set(name, endpoint) end
    load("RouteActionConfirmation.lua")
    load("FlowUpPlanner.lua")

    return {
      ToDo = ToDo,
      api = endpoints.mapwise,
      available = availableModule,
      masterQuestRows = questRows,
      questRows = questRows,
      npcRows = npcRows,
      oneForAll = oneForAll,
      player = player,
      libQuestieDB = libQuestieDB,
      refreshAvailable = refreshAvailable,
    }
  end

  local function collect(context, settings)
    return context.ToDo.AvailableQuest.CollectStops(
      context.api,
      {},
      function() end,
      true,
      false,
      { npc = true, mobDrops = false, other = false },
      nil,
      settings
    )
  end

  local function questIDs(stops)
    local ids = {}
    for _, stop in ipairs(stops or {}) do ids[stop.questID] = true end
    return ids
  end

  local function orderWithFixedStop(context, availableStops)
    local stops = {}
    for _, stop in ipairs(availableStops or {}) do
      stops[#stops + 1] = stop
    end
    stops[#stops + 1] = {
      kind = "objective",
      questTitle = "Fixed objective",
      points = { { c = 0, x = 9000, y = 9000, zone = "Test Zone" } },
    }

    local planner = context.api.RoutePlanner
    local travelTime = function(first, second)
      return planner.Distance(first, second)
    end
    return context.ToDo.RouteOrdering.OrderStops(
      stops,
      planner:Player(),
      planner,
      travelTime,
      nil,
      true,
      true
    )
  end

  specs[#specs + 1] = {
    name = "route planner subscribes to bag updates for item objectives",
    callback = function()
      local context = makeContext()
      local listeners = context.player.listeners.BAG_UPDATE_DELAYED
      Harness.assertTrue(type(listeners) == "table" and #listeners > 0,
        "bag updates must reach the planner's item-objective reconciliation")
      local plannerListenerRegistered = false
      for _, listener in ipairs(listeners) do
        if listener == context.ToDo.HandleAddonEvent then
          plannerListenerRegistered = true
          break
        end
      end
      Harness.assertTrue(plannerListenerRegistered,
        "the planner's addon event handler must receive bag updates")
    end,
  }

  specs[#specs + 1] = {
    name = "available quests follow accept, turn-in chain, and level changes",
    callback = function()
      local context = makeContext()
      local _, _, loadedQuestieDB = context.ToDo.AvailableQuest.QuestieModules()
      Harness.assertNotNil(loadedQuestieDB.GetQuest(7001), "QuestieDB port lookup")
      local settings = {
        availableQuestLevelGap = 2,
        optionalTaskRadius = 500,
        availableQuestBlacklist = {},
      }
      local stops, stats, warning = collect(context, settings)
      local ids = questIDs(stops)
      if not ids[7001] then
        error("Quest 7001 missing: candidates=" .. tostring(stats.candidateCount)
          .. ", located=" .. tostring(stats.located)
          .. ", unlocated=" .. tostring(stats.unlocated)
          .. ", warning=" .. tostring(warning))
      end
      Harness.assertTrue(ids[7001])
      Harness.assertFalse(ids[7002] == true)
      Harness.assertFalse(ids[7003] == true)
      Harness.assertFalse(ids[7004] == true)
      Harness.assertTrue(ids[7005], "quest level is constrained during path search")
      Harness.assertEqual(3, stats.candidateCount)
      Harness.assertEqual(0, stats.excludedByLevel)
      local route = orderWithFixedStop(context, stops)
      Harness.assertEqual("First quest", route[1].questTitle)

      context.player:AcceptQuest(7001)
      stops = collect(context, settings)
      ids = questIDs(stops)
      Harness.assertFalse(ids[7001] == true)
      Harness.assertTrue(ids[7005])
      route = orderWithFixedStop(context, stops)
      Harness.assertEqual("High-level available quest", route[1].questTitle)

      context.player:TurnInQuest(7001)
      stops = collect(context, settings)
      ids = questIDs(stops)
      Harness.assertFalse(ids[7001] == true)
      Harness.assertTrue(ids[7002])
      Harness.assertFalse(ids[7003] == true)
      route = orderWithFixedStop(context, stops)
      Harness.assertEqual("Chained quest", route[1].questTitle)

      context.player:LevelUp(25)
      stops = collect(context, settings)
      ids = questIDs(stops)
      Harness.assertTrue(ids[7002])
      Harness.assertTrue(ids[7003])
      Harness.assertFalse(ids[7004] == true)
      Harness.assertTrue(ids[7005])
      route = orderWithFixedStop(context, stops)
      Harness.assertEqual("Chained quest", route[1].questTitle)
      Harness.assertEqual("Level-gated quest", route[2].questTitle)
    end,
  }

  specs[#specs + 1] = {
    name = "ordinary item quest objectives can be collected before quest acceptance",
    callback = function()
      local context = makeContext()
      local itemID, requiredCount = 9901, 2
      local itemClass = 15
      context.npcRows[801].spawns = { [100] = { { 80, 80 } } }
      context.libQuestieDB.Enum.itemClasses = { QUEST = 12 }
      context.libQuestieDB.Enum.itemFlags = { QUEST_ITEM = 1 }
      context.libQuestieDB.Quest.Get = function(requestedQuestID, field)
        if requestedQuestID ~= 7001 then return nil end
        if field == "objectives" then
          return { [3] = { { itemID, "Wolf Pelt" } } }
        elseif field == "objectivesText" then
          return { "Collect 2 Wolf Pelts." }
        elseif field == "startedBy" or field == "finishedBy" then
          return { { 801 }, {}, {} }
        elseif field == "name" then
          return "First quest"
        end
      end
      context.libQuestieDB.Item.GetAll = function(requestedItemID, fields)
        if requestedItemID ~= itemID then return nil end
        local values = {}
        for index, field in ipairs(fields) do
          if field == "name" then values[index] = "Wolf Pelt"
          elseif field == "class" then values[index] = itemClass
          elseif field == "flags" then values[index] = 0
          elseif field == "npcDrops" then values[index] = { 802 } end
        end
        return values
      end

      local settings = {
        availableQuestLevelGap = 2,
        optionalTaskRadius = 100000,
        availableQuestBlacklist = {},
      }
      local function plannedRoute()
        local availableStops = collect(context, settings)
        local plannedStops, _, planningError =
          context.ToDo.AvailableQuest.AttachFutureStages(
            context.api, availableStops, function() end)
        Harness.assertNotNil(plannedStops, planningError)
        local planner = context.api.RoutePlanner
        local route, _, _, orderingError =
          context.ToDo.RouteOrdering.OrderStops(plannedStops, planner:Player(), planner,
            function(first, second) return planner.Distance(first, second) end,
            nil, true, true)
        Harness.assertNotNil(route, orderingError)
        return route
      end
      local function findStep(route, kind)
        for index, step in ipairs(route) do
          if step.kind == kind then return step, index end
        end
      end

      local route = plannedRoute()
      local itemTask, itemIndex = findStep(route, "objective")
      local _, questIndex = findStep(route, "availableQuest")
      local _, turnInIndex = findStep(route, "turnin")
      Harness.assertNotNil(itemTask, "the route should include the missing item objective")
      Harness.assertTrue(itemTask.preQuestCollectible)
      Harness.assertEqual(itemID, itemTask.objectiveItemID)
      Harness.assertEqual(0, itemTask.objectiveCurrent)
      Harness.assertEqual(requiredCount, itemTask.objectiveRequired)
      Harness.assertTrue(itemIndex < questIndex,
        "the item objective should be routed before accepting the quest")
      Harness.assertTrue(questIndex < turnInIndex,
        "the hand-in should follow quest acceptance")
      Harness.assertNil(context.ToDo.RouteActionConfirmation.ExpectedAction(itemTask),
        "a pre-quest collection task should be completed by bag progress, not quest-log credit")

      itemClass = 12
      route = plannedRoute()
      local _, questIndexForQuestItem = findStep(route, "availableQuest")
      local _, objectiveIndexForQuestItem = findStep(route, "objective")
      Harness.assertTrue(questIndexForQuestItem < objectiveIndexForQuestItem,
        "Quest-class items must remain gated on quest acceptance")

      itemClass = 15
      route = plannedRoute()
      itemTask, itemIndex = findStep(route, "objective")
      context.player:ApplyAction({
        type = "lootItem",
        itemID = itemID,
        count = requiredCount,
      })
      local progressedRoute, changedCount, thresholdChanged =
        context.ToDo.RouteActionConfirmation.ApplyBagItemProgress(
          route, context.player:GetBagItemCounts())
      Harness.assertTrue(changedCount > 0)
      Harness.assertTrue(thresholdChanged)
      Harness.assertEqual(requiredCount, progressedRoute[itemIndex].objectiveCurrent)
      Harness.assertTrue(progressedRoute[itemIndex].precollectSatisfied)
      Harness.assertTrue(progressedRoute[itemIndex].objectiveSatisfied)
      local displaySteps = context.ToDo.RouteOrdering.BuildDisplaySteps(
        progressedRoute, {})
      for _, displayStep in ipairs(displaySteps) do
        Harness.assertFalse(displayStep.type == "task"
          and displayStep.task.routeKey == itemTask.routeKey,
          "satisfied item objectives should disappear from the route list")
      end

      route = plannedRoute()
      itemTask = findStep(route, "objective")
      local _, questIndexAfterLoot = findStep(route, "availableQuest")
      local _, turnInIndexAfterLoot = findStep(route, "turnin")
      Harness.assertNil(itemTask,
        "owned items should satisfy the pre-quest collection task")
      Harness.assertEqual("availableQuest", route[questIndexAfterLoot].kind)
      Harness.assertTrue(questIndexAfterLoot < turnInIndexAfterLoot)

      context.player:AcceptQuest(7001)
      local activeStops = context.ToDo.QuestObjectiveProgress.CollectStops(
        context.api, { 7001 }, {}, function() end)
      Harness.assertEqual(0, #activeStops,
        "pre-collected items should satisfy the accepted item objective")
      context.player:ApplyAction({
        type = "completeQuestObjective",
        questID = 7001,
        objectiveID = 1,
        required = requiredCount,
        current = requiredCount,
      })
      local handInStops = context.ToDo.QuestObjectiveProgress.CollectStops(
        context.api, {}, { 7001 }, function() end)
      Harness.assertEqual(1, #handInStops)
      Harness.assertEqual("turnin", handInStops[1].kind)
      context.player:TurnInQuest(7001)
      Harness.assertTrue(context.player.completedQuests[7001])
      Harness.assertEqual(requiredCount, context.player:GetBagCount(itemID))
    end,
  }

  specs[#specs + 1] = {
    name = "future quest item objectives track bag counts when items are not precollectable",
    callback = function()
      local context = makeContext()
      local questieSources = context.ToDo.QuestieSources
      local previousPrecollectable = questieSources.IsPrecollectableItem
      local ok, failure = pcall(function()
        questieSources.IsPrecollectableItem = function() return false end
        local objective = {
          futureQuestStage = true,
          plannedForAvailableQuestID = 9001,
        }
        context.ToDo.QuestObjectiveProgress.ApplyTaskMetadata(
          objective, { kind = "item", id = 9001, count = 2 }, nil,
          { index = 1, current = 0, required = 2 })
        Harness.assertEqual(9001, objective.objectiveItemID)
        Harness.assertTrue(objective.inventoryTracked,
          "all item objectives should be reconciled against bag inventory")

        local updated, changedCount, thresholdChanged =
          context.ToDo.RouteActionConfirmation.ApplyBagItemProgress(
            { objective }, { [9001] = 1 })
        Harness.assertEqual(1, changedCount)
        Harness.assertEqual(1, updated[1].objectiveCurrent)
        Harness.assertEqual("1/2", updated[1].progressText)
        Harness.assertFalse(updated[1].objectiveSatisfied)
        Harness.assertFalse(thresholdChanged)

        local completed, _, reachedThreshold =
          context.ToDo.RouteActionConfirmation.ApplyBagItemProgress(
            updated, { [9001] = 2 })
        Harness.assertTrue(completed[1].objectiveSatisfied)
        Harness.assertTrue(reachedThreshold)
      end)
      questieSources.IsPrecollectableItem = previousPrecollectable
      Harness.assertTrue(ok, failure)
    end,
  }

  specs[#specs + 1] = {
    name = "available quest source honors starter category and blacklist filters",
    callback = function()
      local context = makeContext()
      local settings = {
        availableQuestLevelGap = 0,
        optionalTaskRadius = 500,
        availableQuestBlacklist = { [7001] = true },
      }
      local stops, stats, warning = collect(context, settings)
      local ids = questIDs(stops)
      if not ids[7001] and not settings.availableQuestBlacklist[7001] then
        error("Quest 7001 missing after unblacklisting: candidates="
          .. tostring(stats.candidateCount) .. ", located=" .. tostring(stats.located)
          .. ", warning=" .. tostring(warning))
      end
      Harness.assertFalse(ids[7001] == true)

      settings.availableQuestBlacklist[7001] = nil
      stops = context.ToDo.AvailableQuest.CollectStops(
        context.api,
        {},
        function() end,
        true,
        false,
        { npc = false, mobDrops = true, other = false },
        nil,
        settings
      )
      ids = questIDs(stops)
      Harness.assertFalse(ids[7001] == true)
    end,
  }

  specs[#specs + 1] = {
    name = "available quest task eligibility does not use player proximity",
    callback = function()
      local context = makeContext()
      local settings = {
        availableQuestLevelGap = 0,
        optionalTaskRadius = 500,
        availableQuestBlacklist = {},
      }
      local function collectOptional()
        return context.ToDo.AvailableQuest.CollectStops(
          context.api,
          {},
          function() end,
          false,
          false,
          { npc = true, mobDrops = false, other = false },
          nil,
          settings
        )
      end

      local stops = collectOptional()
      local ids = questIDs(stops)
      Harness.assertTrue(ids[7001])

      context.player:SetPosition(101, 0.2, 0, "Test Zone")
      stops = collectOptional()
      ids = questIDs(stops)
      Harness.assertTrue(ids[7001])
    end,
  }

  specs[#specs + 1] = {
    name = "available quests retain all candidate tasks and choose a nearby starter",
    callback = function()
      local context = makeContext()
      local questID, candidateCount, anchorCount = 7990, 64, 16
      local starterIDs = {}
      local candidatePoints = {}
      for index = 1, candidateCount do
        local x = (index * 7919) % 10000
        local y = (index * 1543) % 10000
        candidatePoints[index] = { x = x, y = y }
        local npcID = 10000 + index
        starterIDs[index] = npcID
        context.npcRows[npcID] = {
          name = "Starter " .. tostring(index),
          friendlyToFaction = "AH",
          spawns = { [100] = { { x / 100, y / 100 } } },
        }
      end
      context.questRows[questID] = {
        name = "Dense starter quest",
        level = 20,
        Starts = { NPC = starterIDs },
      }
      context.available.__availableQuests = { [questID] = true }

      local anchors = {}
      for index = 1, anchorCount do
        local candidate = candidatePoints[index]
        anchors[index] = {
          kind = "objective",
          questTitle = "Anchor " .. tostring(index),
          points = { { c = 0, x = candidate.x + 30, y = candidate.y + 40 } },
        }
      end
      local stops, stats = context.ToDo.AvailableQuest.CollectStops(
        context.api,
        anchors,
        function() end,
        false,
        false,
        { npc = true, mobDrops = false, other = false },
        "Nearest-anchor stress test",
        {
          availableQuestLevelGap = 0,
          optionalTaskRadius = 500,
          availableQuestBlacklist = {},
        }
      )

      Harness.assertEqual(1, #stops)
      Harness.assertEqual(questID, stops[1].questID)
      Harness.assertEqual(1, stats.candidateCount)

      local expectedDistanceSquared = math.huge
      local actualDistanceSquared = math.huge
      local actualPoint = stops[1].points[1]
      local actualIsStarter = false
      for _, candidate in ipairs(candidatePoints) do
        local dx, dy
        for _, anchor in ipairs(anchors) do
          local point = anchor.points[1]
          dx, dy = candidate.x - point.x, candidate.y - point.y
          expectedDistanceSquared = math.min(expectedDistanceSquared, dx * dx + dy * dy)
        end
        if math.abs(candidate.x - actualPoint.x) < 0.001
          and math.abs(candidate.y - actualPoint.y) < 0.001 then
          actualIsStarter = true
        end
      end
      local dx, dy
      for _, anchor in ipairs(anchors) do
        local point = anchor.points[1]
        dx, dy = actualPoint.x - point.x, actualPoint.y - point.y
        actualDistanceSquared = math.min(actualDistanceSquared, dx * dx + dy * dy)
      end
      Harness.assertTrue(actualIsStarter, string.format(
        "selected point %.3f,%.3f did not match generated starter coordinates",
        actualPoint.x, actualPoint.y))
      Harness.assertTrue(math.abs(expectedDistanceSquared - actualDistanceSquared) < 0.001,
        "the selected starter must still be globally closest to an anchor")
    end,
  }

  specs[#specs + 1] = {
    name = "projected actions feed the production collector and route optimizer",
    callback = function()
      local context = makeContext()
      local ids = { 7001, 7002, 7003, 7004, 7005, 7006, 7007 }
      local provider = context.ToDo.QuestAvailability.New({
        GetQuestIDs = function() return ids end,
        GetQuest = function(_, questID) return context.masterQuestRows[questID] end,
      }, {
        availableQuestLevelGap = 2,
      })
      local planner = context.api.RoutePlanner
      local visibleRouteCalculations = 0
      context.api.Calculate = function()
        visibleRouteCalculations = visibleRouteCalculations + 1
      end

      local settings = {
        availableQuestLevelGap = 2,
        optionalTaskRadius = 500,
        availableQuestBlacklist = {},
      }
      local replanCount = 0
      local function collectTasks(state, availability)
        local stops = context.ToDo.AvailableQuest.CollectStops(
          context.api,
          {},
          function() end,
          true,
          false,
          { npc = true, mobDrops = false, other = false },
          nil,
          settings,
          { state = state, availability = availability }
        )
        local skillStops, skillMissing, skillWarning =
          context.ToDo.QuestieSources.CollectSkillStops(
          context.api,
          {
            taskFilters = {
              cookingSkill = true,
              cookingRecipes = false,
              classSkills = false,
            },
            trainerChecks = {},
          },
          function() end,
          state
        )
        local cooking = state.professions and state.professions.Cooking
        if state.level >= 35 and cooking and cooking.skill < 300
          and #skillStops == 0 then
          error("projected profession stops missing: " .. tostring(skillWarning)
            .. "; missing=" .. tostring(skillMissing)
            .. "; cooking=" .. tostring(cooking and cooking.skill)
            .. "/" .. tostring(cooking and cooking.maxSkill))
        end
        for _, stop in ipairs(skillStops) do stops[#stops + 1] = stop end
        local pickups, turnIns = context.ToDo.BookSources.CollectStops(
          context.api,
          true,
          true,
          state
        )
        for _, stop in ipairs(pickups) do stops[#stops + 1] = stop end
        for _, stop in ipairs(turnIns) do stops[#stops + 1] = stop end
        return stops
      end
      local function optimize(stops, state)
        replanCount = replanCount + 1
        local origin = planner:World(state.position.mapID,
          state.position.x, state.position.y, "Projected player")
        local function travelTime(first, second)
          return planner.Distance(first, second)
        end
        return context.ToDo.RouteOrdering.OrderStops(
          stops, origin, planner, travelTime, nil, true, true)
      end

      local initial = context.ToDo.SimulationState.Create({
        level = 20,
        faction = "Alliance",
        raceMask = 2,
        classMask = 1,
        position = {
          continent = 0, mapID = 101, x = 0.1, y = 0.1, zone = "Test Zone",
        },
        professions = {
          Cooking = { name = "Cooking", skillLine = 185, skill = 225, maxSkill = 225 },
        },
        activeQuests = { [9001] = true },
      })
      local trace = context.ToDo.RouteSimulation.Run(initial, {
        { type = "acceptQuest", questID = 7001 },
        { type = "turnInQuest", questID = 7001 },
        { type = "levelUp", level = 35 },
        { type = "lootItem", itemID = 9001 },
        {
          type = "turnInQuest",
          questID = 9001,
          consumeItems = { { itemID = 9001, count = 1 } },
        },
        {
          type = "train",
          skillID = 185,
          professionSkillLine = 185,
          profession = "Cooking",
          value = 300,
          maxValue = 300,
          spellID = 9999,
        },
        { type = "learnFlightPath", flightPathID = 11 },
        {
          type = "move",
          position = { continent = 0, mapID = 101, x = 0.8, y = 0.8, zone = "Test Zone" },
        },
      }, provider, {
        events = context.player,
        collectTasks = collectTasks,
        optimize = optimize,
      })

      local function findStep(record, kind, id)
        for _, step in ipairs(record.route) do
          if step.kind == kind and (id == nil or step.questID == id) then return step end
        end
      end
      Harness.assertEqual(9, #trace)
      Harness.assertNotNil(findStep(trace[1], "availableQuest", 7001))
      Harness.assertNil(findStep(trace[2], "availableQuest", 7001))
      Harness.assertNotNil(findStep(trace[3], "availableQuest", 7002))
      if not findStep(trace[4], "availableQuest", 7003) then
        error("level-up projected IDs: " .. table.concat(trace[4].availability.questIDs, ",")
          .. "; collected stops: " .. #trace[4].stops
          .. "; route: " .. table.concat((function()
            local names = {}
            for _, step in ipairs(trace[4].route) do
              names[#names + 1] = tostring(step.kind) .. ":" .. tostring(step.questID)
                .. ":" .. tostring(step.questTitle)
            end
            return names
          end)(), ","))
      end
      Harness.assertNotNil(findStep(trace[4], "availableQuest", 7005))
      Harness.assertNotNil(findStep(trace[1], "bookPickup"))
      Harness.assertTrue(findStep(trace[1], "bookTurnIn").futureBookTurnIn)
      Harness.assertNil(findStep(trace[5], "bookPickup"))
      Harness.assertNotNil(findStep(trace[5], "bookTurnIn"))
      Harness.assertNil(findStep(trace[6], "bookTurnIn"))
      Harness.assertEqual(300, trace[7].state.professions.Cooking.skill)
      Harness.assertEqual(300, trace[7].state.professions.Cooking.maxSkill)
      Harness.assertNil(findStep(trace[7], "cookingSkill"))
      Harness.assertNotNil(findStep(trace[7], "availableQuest", 7006))
      Harness.assertNotNil(findStep(trace[7], "availableQuest", 7007))
      Harness.assertEqual(9, replanCount)
      Harness.assertEqual(0, visibleRouteCalculations)
      Harness.assertEqual(20, initial.level)
      Harness.assertNil(initial.completedQuests[7001])
      Harness.assertNil(initial.bagItems[9001])
      Harness.assertEqual(0.1, initial.position.x)
      Harness.assertEqual(0, context.player.level - 20)
    end,
  }

  specs[#specs + 1] = {
    name = "projected movement does not remove available quest tasks",
    callback = function()
      local context = makeContext()
      local questIDs = { 7001, 7002, 7003, 7004, 7005, 7006, 7007 }
      local provider = context.ToDo.QuestAvailability.New({
        GetQuestIDs = function() return questIDs end,
        GetQuest = function(_, questID) return context.masterQuestRows[questID] end,
      }, {
        availableQuestLevelGap = 2,
      })
      local planner = context.api.RoutePlanner
      local visibleRouteCalculations = 0
      context.api.Calculate = function()
        visibleRouteCalculations = visibleRouteCalculations + 1
      end

      local settings = {
        availableQuestLevelGap = 2,
        optionalTaskRadius = 500,
        availableQuestBlacklist = {},
      }
      local function collectTasks(state, availability)
        return context.ToDo.AvailableQuest.CollectStops(
          context.api,
          {},
          function() end,
          false,
          false,
          { npc = true, mobDrops = false, other = false },
          nil,
          settings,
          { state = state, availability = availability }
        )
      end
      local function optimize(stops, state)
        local origin = planner:World(state.position.mapID,
          state.position.x, state.position.y, "Projected player")
        local function travelTime(first, second)
          return planner.Distance(first, second)
        end
        return context.ToDo.RouteOrdering.OrderStops(
          stops, origin, planner, travelTime, nil, true, true)
      end

      local initial = context.ToDo.SimulationState.Create({
        level = 20,
        faction = "Alliance",
        raceMask = 2,
        classMask = 1,
        position = {
          continent = 0, mapID = 101, x = 0.1, y = 0.1, zone = "Test Zone",
        },
      })
      local trace = context.ToDo.RouteSimulation.Run(initial, {
        {
          type = "move",
          position = { continent = 0, mapID = 101, x = 0.8, y = 0.8, zone = "Test Zone" },
        },
      }, provider, {
        events = context.player,
        collectTasks = collectTasks,
        optimize = optimize,
      })

      local function findStep(record, kind, id)
        for _, step in ipairs(record.route) do
          if step.kind == kind and (id == nil or step.questID == id) then
            return step
          end
        end
      end
      Harness.assertEqual(2, #trace)
      Harness.assertNotNil(findStep(trace[1], "availableQuest", 7001))
      Harness.assertNotNil(findStep(trace[2], "availableQuest", 7001))
      Harness.assertEqual(0, visibleRouteCalculations)
      Harness.assertEqual(0.1, initial.position.x)
      Harness.assertEqual(20, context.player.level)
    end,
  }

  specs[#specs + 1] = {
    name = "learning a flight path changes production route ordering",
    callback = function()
      local context = makeContext()
      local provider = context.ToDo.QuestAvailability.New({
        GetQuestIDs = function() return { 7006, 7007 } end,
        GetQuest = function(_, questID) return context.masterQuestRows[questID] end,
      })
      local planner = context.api.RoutePlanner
      local visibleRouteCalculations = 0
      context.api.Calculate = function()
        visibleRouteCalculations = visibleRouteCalculations + 1
      end
      local settings = {
        availableQuestLevelGap = 0,
        optionalTaskRadius = 500,
        availableQuestBlacklist = {},
      }

      local function collectTasks(state, availability)
        return context.ToDo.AvailableQuest.CollectStops(
          context.api,
          {},
          function() end,
          true,
          false,
          { npc = true, mobDrops = false, other = false },
          nil,
          settings,
          { state = state, availability = availability }
        )
      end
      local function optimize(stops, state)
        local origin = planner:World(state.position.mapID,
          state.position.x, state.position.y, "Projected player")
        local function travelTime(from, to)
          if state.knownFlightPaths[11] and math.abs(from.x - origin.x) < 0.01 then
            if math.abs(to.x - 8000) < 0.01 then return 1 end
            if math.abs(to.x - 7000) < 0.01 then return 50000 end
          end
          return planner.Distance(from, to)
        end
        return context.ToDo.RouteOrdering.OrderStops(
          stops, origin, planner, travelTime, nil, true, true)
      end

      local initial = context.ToDo.SimulationState.Create({
        level = 35,
        faction = "Alliance",
        raceMask = 2,
        classMask = 1,
        professions = {
          Cooking = { name = "Cooking", skillLine = 185, skill = 100, maxSkill = 150 },
        },
        knownSpells = { [9999] = true },
        position = {
          continent = 0, mapID = 101, x = 0.1, y = 0.1, zone = "Test Zone",
        },
      })
      local trace = context.ToDo.RouteSimulation.Run(initial, {
        { type = "learnFlightPath", flightPathID = 11 },
      }, provider, {
        collectTasks = collectTasks,
        optimize = optimize,
      })

      Harness.assertEqual(2, #trace[1].route)
      Harness.assertEqual(7006, trace[1].route[1].questID)
      Harness.assertEqual(7007, trace[1].route[2].questID)
      Harness.assertEqual(7007, trace[2].route[1].questID)
      Harness.assertEqual(7006, trace[2].route[2].questID)
      Harness.assertEqual(0, visibleRouteCalculations)
      Harness.assertNil(initial.knownFlightPaths[11])
    end,
  }

  return specs
end
