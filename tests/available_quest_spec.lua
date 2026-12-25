return function(Harness, fixtures, loadAddonChunk)
  local specs = {}

  local function makeContext()
    local ToDo = {}
    local function load(fileName)
      return loadAddonChunk(fileName, ToDo)
    end
    load("IntegrationPorts.lua")
    load("ActionState.lua")
    load("QuestAvailability.lua")
    load("RouteSimulation.lua")
    load("QuestSelection.lua")
    load("MasterDataCatalog.lua")
    load("RouteEventPolicy.lua")
    load("RouteBuildLifecycle.lua")
    load("RouteRefreshCoordinator.lua")
    load("QuestieSources.lua")

    local player = fixtures.FakeWoWClient.new({
      level = 20,
      faction = "Alliance",
      class = "WARRIOR",
      race = "Human",
      position = { mapID = 101, x = 0.1, y = 0.1, zone = "Test Zone" },
    })
    player.C_Map.GetWorldPosFromMapPos = function(_, point)
      return 0, { x = point.x * 10000, y = point.y * 10000 }
    end
    player.SlashCmdList = {}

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

    local questTagCorrections = {}
    local questiePolicyModules = {
      QuestieDB = { private = { questTagCorrections = questTagCorrections } },
    }
    local questieLoader = {}
    function questieLoader:ImportModule(name)
      return questiePolicyModules[name]
    end

    local libNpcRows = npcRows
    local questXPRows = {}
    local libQuestieDB = {
      flavor = { expansion = "Era" },
      Enum = {
        npcFlags = { TRAINER = 16 },
        classKeys = { WARRIOR = 1 },
        byExpansion = { Era = { raceKeys = { HUMAN = 1 } } },
      },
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
    -- LibQuestieDB-shaped quest records; ToDo Tracker projects availability.
    local function libQuestRecord(questID)
      local row = questRows[questID]
      if type(row) ~= "table" then return nil end
      local starts = row.Starts or {}
      return {
        name = row.name,
        startedBy = { starts.NPC, starts.GameObject, starts.Item },
        requiredLevel = row.requiredLevel,
        questLevel = row.level,
        preQuestSingle = row.preQuestSingle,
        requiredSkill = row.requiredSkill,
        requiredSpell = row.requiredSpell,
        specialFlags = row.IsRepeatable and 1 or 0,
        finishedBy = row.finishedBy,
        objectives = row.objectives,
        objectivesText = row.objectivesText,
        triggerEnd = row.triggerEnd,
      }
    end
    function libQuestieDB.Quest.GetAllIds()
      local ids = {}
      for questID in pairs(questRows) do ids[#ids + 1] = questID end
      table.sort(ids)
      return ids
    end
    function libQuestieDB.Quest.Get(questID, field)
      local record = libQuestRecord(questID)
      return record and record[field] or nil
    end
    function libQuestieDB.Quest.GetAll(questID, fields)
      local record = libQuestRecord(questID)
      if not record then return nil end
      local values = {}
      for index, fieldName in ipairs(fields) do values[index] = record[fieldName] end
      return values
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
      elseif name == "QuestXP" then
        return { db = questXPRows }
      end
    end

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
    }
    ToDo.Ports.Reset()
    for name, endpoint in pairs(endpoints) do ToDo.Ports.Set(name, endpoint) end
    load("RouteActionConfirmation.lua")
    load("FlowUpPlanner.lua")

    return {
      ToDo = ToDo,
      api = endpoints.mapwise,
      questieDB = ToDo.QuestieData.Database(),
      questTagCorrections = questTagCorrections,
      questiePolicyModules = questiePolicyModules,
      masterQuestRows = questRows,
      questRows = questRows,
      npcRows = npcRows,
      player = player,
      libQuestieDB = libQuestieDB,
      questXPRows = questXPRows,
    }
  end

  -- An explicit candidate set, for specs about collection rather than eligibility.
  local function candidates(questIDs)
    return { state = { faction = "Alliance" }, availability = { questIDs = questIDs } }
  end

  local function collect(context, settings, projection)
    return context.ToDo.AvailableQuest.CollectStops(
      context.api,
      function() end,
      false,
      { npc = true, mobDrops = false, other = false },
      nil,
      settings,
      projection
    )
  end

  local function questIDs(stops)
    local ids = {}
    for _, stop in ipairs(stops or {}) do ids[stop.questID] = true end
    return ids
  end

  specs[#specs + 1] = {
    name = "available quest XP metadata comes from Questie's XP record",
    callback = function()
      local context = makeContext()
      context.masterQuestRows[93585] = {
        name = "This Light of Mine",
        requiredLevel = 1,
        level = 49,
        Starts = { NPC = { 801 } },
      }
      context.questXPRows[93585] = { 34, 2700 }

      local stops = collect(context, { availableQuestBlacklist = {} },
        candidates({ 93585 }))
      Harness.assertEqual(1, #stops)
      Harness.assertEqual(49, stops[1].questLevel)
      Harness.assertEqual(34, stops[1].questXPLevel)
      Harness.assertEqual(2700, stops[1].questXPBase)
    end,
  }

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
    name = "available-quest type filters do not exclude collected quests",
    callback = function()
      local context = makeContext()
      context.questTagCorrections[7001] = { 41, "PvP" }
      local settings = {
        availableQuestBlacklist = {},
        goalFilters = { pvpQuests = false },
      }

      local stops = collect(context, settings, candidates({ 7001, 7002 }))
      Harness.assertEqual(2, #stops)
      Harness.assertEqual(7001, stops[1].questID)
      Harness.assertTrue(stops[1].availableQuestCategories.pvp)

      local initialized, initializeError =
        context.ToDo.RouteAnalysis.InitializeSavedVariables({
          goalFilters = { pvpQuests = false },
        })
      Harness.assertNotNil(initialized, initializeError)
      Harness.assertFalse(initialized.taskListAvailableFilters.pvp)
      Harness.assertTrue(initialized.goalFilters.pvpQuests)
      context.ToDo.RouteSourceCache.pending = {}
      local toggled, toggleError = context.ToDo.GoalFilters.SetEnabled("pvpQuests", false)
      Harness.assertNil(toggled)
      Harness.assertStringContains(toggleError, "Task List filters")
      Harness.assertNil(context.ToDo.RouteSourceCache.pending.availableQuests,
        "display filters must not invalidate collected available quests")
    end,
  }

  specs[#specs + 1] = {
    name = "available quests follow accept, turn-in chain, and level changes",
    callback = function()
      local context = makeContext()
      local loadedZoneDB, loadedQuestieDB = context.ToDo.AvailableQuest.QuestieModules()
      Harness.assertNotNil(loadedZoneDB, "QuestieDB zone lookup")
      Harness.assertNotNil(loadedQuestieDB.GetQuest(7001), "QuestieDB port lookup")
      local settings = {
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
      context.npcRows[801].spawns = { [100] = { { 10, 10 } } }
      context.npcRows[802].spawns = { [100] = { { 80, 80 } } }
      context.libQuestieDB.Enum.itemClasses = { QUEST = 12 }
      context.libQuestieDB.Enum.itemFlags = { QUEST_ITEM = 1 }
      context.questRows[7001].objectives = { [3] = { { itemID, "Wolf Pelt" } } }
      context.questRows[7001].objectivesText = { "Collect 2 Wolf Pelts." }
      context.questRows[7001].finishedBy = { { 803 }, {} }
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
        return route, plannedStops
      end
      local function findStep(route, kind, questID)
        for index, step in ipairs(route) do
          if step.kind == kind
            and (questID == nil or tonumber(step.questID) == questID) then
            return step, index
          end
        end
      end

      local route, plannedStops = plannedRoute()
      local itemTask, itemIndex = findStep(route, "objective", 7001)
      local pickup, questIndex = findStep(route, "availableQuest", 7001)
      local turnIn, turnInIndex = findStep(route, "turnin", 7001)
      local plannedPickup
      for _, stop in ipairs(plannedStops) do
        if stop.kind == "availableQuest" and stop.questID == 7001 then
          plannedPickup = stop
        end
      end
      Harness.assertNotNil(plannedPickup)
      local plannedPickupRequiresItem = false
      for _, key in ipairs(plannedPickup.requiredStopKeys or {}) do
        if key == itemTask.routeKey then plannedPickupRequiresItem = true end
      end
      Harness.assertTrue(plannedPickupRequiresItem,
        "the collected objective should be a required pickup dependency")
      Harness.assertNotNil(itemTask, "the route should include the missing item objective")
      Harness.assertTrue(itemTask.preQuestCollectible)
      Harness.assertEqual(itemID, itemTask.objectiveItemID)
      Harness.assertEqual(0, itemTask.objectiveCurrent)
      Harness.assertEqual(requiredCount, itemTask.objectiveRequired)
      Harness.assertEqual(itemID, turnIn.assumedConsumedItems[1].itemID)
      Harness.assertEqual(requiredCount, turnIn.assumedConsumedItems[1].required)
      Harness.assertStringContains(table.concat(turnIn.details, " "), "assumes")
      Harness.assertTrue(itemIndex < questIndex,
        "the item objective should be routed before accepting the quest")
      Harness.assertTrue(questIndex < turnInIndex,
        "the hand-in should follow quest acceptance")
      Harness.assertNil(context.ToDo.RouteActionConfirmation.ExpectedAction(itemTask),
        "a pre-quest collection task should be completed by bag progress, not quest-log credit")
      local planner = context.api.RoutePlanner
      local travelTime = function(first, second) return planner.Distance(first, second) end
      local futureRows, futureError = context.ToDo.TaskListOrdering.BuildNearestTaskList(
        plannedStops, planner:Player(), travelTime, "nearest", nil, {
          hideFuture = false,
          hideCompleted = true,
          includeActivityTime = false,
        })
      Harness.assertNotNil(futureRows, futureError)
      local blockedPickup
      for _, row in ipairs(futureRows) do
        if row.routeKey == pickup.routeKey then blockedPickup = row end
      end
      Harness.assertTrue(type(blockedPickup) == "table" and blockedPickup.nearestBlocked,
        "show-Future mode should mark the pickup blocked until collection")
      local activeRows = context.ToDo.TaskListOrdering.BuildNearestTaskList(
        plannedStops, planner:Player(), travelTime, "nearest", nil, {
          hideFuture = true,
          hideCompleted = true,
          includeActivityTime = false,
        })
      for _, row in ipairs(activeRows or {}) do
        Harness.assertFalse(row.routeKey == pickup.routeKey,
          "the pickup stays hidden until its pre-quest objective is collected")
      end

      local levelRows, levelError = context.ToDo.TaskListOrdering.BuildNearestTaskList(
        plannedStops, planner:Player(), travelTime, "level", nil, {
          hideFuture = false,
          hideCompleted = true,
          includeActivityTime = false,
        })
      Harness.assertNotNil(levelRows, levelError)
      local levelPickup
      for _, row in ipairs(levelRows) do
        if row.routeKey == pickup.routeKey then levelPickup = row end
      end
      Harness.assertTrue(type(levelPickup) == "table"
        and levelPickup.nearestBlocked == true,
        "By level must keep the pickup blocked while the pre-quest objective is missing")
      local committedRows, commitError =
        context.ToDo.TaskListOrdering.CommitTaskListOrder(levelRows, plannedStops)
      Harness.assertNotNil(committedRows, commitError)
      local canonicalPickup
      for _, row in ipairs(plannedStops) do
        if row.routeKey == pickup.routeKey then canonicalPickup = row end
      end
      Harness.assertNotNil(canonicalPickup)
      local previousTaskListMode = context.ToDo._taskListMode
      context.ToDo._taskListMode = true
      Harness.assertTrue(context.ToDo.Navigation.IsTaskListStepFuture(canonicalPickup),
        "the blocked pickup must be presented as Future")
      context.ToDo._taskListMode = previousTaskListMode

      context.player:SetBagCount(itemID, requiredCount)
      local _, collectedStops = plannedRoute()
      local collectedRows = context.ToDo.TaskListOrdering.BuildNearestTaskList(
        collectedStops, planner:Player(), travelTime, "level", nil, {
          hideFuture = false,
          hideCompleted = true,
          includeActivityTime = false,
        })
      local collectedPickup
      for _, row in ipairs(collectedRows or {}) do
        if row.routeKey == pickup.routeKey then collectedPickup = row end
      end
      Harness.assertTrue(type(collectedPickup) == "table"
        and collectedPickup.nearestBlocked ~= true,
        "the pickup should unblock after its pre-quest objective is collected")
      local committedCollectedRows = context.ToDo.TaskListOrdering.CommitTaskListOrder(
        collectedRows, collectedStops)
      Harness.assertNotNil(committedCollectedRows)
      local canonicalCollectedPickup
      for _, row in ipairs(collectedStops) do
        if row.routeKey == pickup.routeKey then
          canonicalCollectedPickup = row
        end
      end
      Harness.assertNotNil(canonicalCollectedPickup)
      context.ToDo._taskListMode = true
      Harness.assertFalse(context.ToDo.Navigation.IsTaskListStepFuture(
        canonicalCollectedPickup),
        "the pickup should no longer be Future after collection")
      context.ToDo._taskListMode = previousTaskListMode
      context.player:SetBagCount(itemID, 0)

      itemClass = 12
      route = plannedRoute()
      local _, questIndexForQuestItem = findStep(route, "availableQuest", 7001)
      local _, objectiveIndexForQuestItem = findStep(route, "objective", 7001)
      Harness.assertTrue(questIndexForQuestItem < objectiveIndexForQuestItem,
        "Quest-class items must remain gated on quest acceptance")

      itemClass = 15
      route = plannedRoute()
      itemTask, itemIndex = findStep(route, "objective", 7001)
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
      local lostRoute = context.ToDo.RouteActionConfirmation.ApplyBagItemProgress(
        progressedRoute, { [itemID] = 0 })
      local reappeared = false
      for _, displayStep in ipairs(context.ToDo.RouteOrdering.BuildDisplaySteps(lostRoute, {})) do
        if displayStep.type == "task" and displayStep.task.routeKey == itemTask.routeKey then
          reappeared = true
        end
      end
      Harness.assertTrue(reappeared, "losing the items restores the collection step")

      route = plannedRoute()
      itemTask = findStep(route, "objective", 7001)
      local _, questIndexAfterLoot = findStep(route, "availableQuest", 7001)
      local _, turnInIndexAfterLoot = findStep(route, "turnin", 7001)
      -- The whole quest keeps its collect step; owned items satisfy it.
      Harness.assertNotNil(itemTask)
      Harness.assertTrue(itemTask.heldItemCompletes,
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
      Harness.assertEqual(2, #handInStops,
        "a ready quest retains its completed objective beside the hand-in")
      local completedObjective, handIn
      for _, stop in ipairs(handInStops) do
        if stop.kind == "objective" then
          completedObjective = stop
        elseif stop.kind == "turnin" then
          handIn = stop
        end
      end
      Harness.assertNotNil(completedObjective)
      Harness.assertTrue(completedObjective.objectiveSatisfied)
      Harness.assertNotNil(handIn)
      Harness.assertEqual(itemID, handIn.assumedConsumedItems[1].itemID)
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

        local staleCompletion = {
          kind = "objective",
          inventoryTracked = true,
          objectiveItemID = 9001,
          objectiveRequired = 2,
          objectiveCurrent = 2,
          objectiveSatisfied = false,
        }
        local corrected, _, completionChanged =
          context.ToDo.RouteActionConfirmation.ApplyBagItemProgress(
            { staleCompletion }, { [9001] = 2 })
        Harness.assertTrue(corrected[1].objectiveSatisfied)
        Harness.assertTrue(completionChanged,
          "a completion-state correction must trigger a full route render")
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
        function() end,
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
    name = "Questie runtime availability and settings do not change available tasks",
    callback = function()
      local context = makeContext()
      -- What Questie exposes after the user hides low-level quests.
      context.questiePolicyModules.AvailableQuests = { __availableQuests = { [7005] = true } }
      _G.Questie = { db = { profile = { lowLevelStyle = 3, showRepeatableQuests = false } } }
      local stops = collect(context, { availableQuestBlacklist = {} })
      _G.Questie = nil
      local ids = questIDs(stops)
      Harness.assertTrue(ids[7001], "a low-level quest Questie hides is still a task")
      Harness.assertTrue(ids[7005])
    end,
  }

  specs[#specs + 1] = {
    name = "available quest eligibility does not depend on player location",
    callback = function()
      local context = makeContext()
      local settings = {
        availableQuestBlacklist = {},
      }
      local function collectAvailable()
        return context.ToDo.AvailableQuest.CollectStops(
          context.api,
          function() end,
          false,
          { npc = true, mobDrops = false, other = false },
          nil,
          settings
        )
      end

      local stops = collectAvailable()
      local ids = questIDs(stops)
      Harness.assertTrue(ids[7001])
      local originalPoint = stops[1].points[1]

      context.player:SetPosition(101, 0.2, 0, "Test Zone")
      stops = collectAvailable()
      ids = questIDs(stops)
      Harness.assertTrue(ids[7001])
      Harness.assertEqual(originalPoint.x, stops[1].points[1].x)
      Harness.assertEqual(originalPoint.y, stops[1].points[1].y)
    end,
  }

  specs[#specs + 1] = {
    name = "available quest horizon is applied before starter classification and mapping",
    callback = function()
      local context = makeContext()
      local questID = 7810
      context.questRows[questID] = {
        name = "Arena Master", level = 55, requiredLevel = 1,
        Starts = { Item = { 18706 } },
      }
      local classified, itemLookups = {}, 0
      context.ToDo.TaskGoalCatalog = {
        IsBookQuest = function(id)
          classified[id] = true
          return false
        end,
      }
      local getItem = context.questieDB.GetItem
      context.questieDB.GetItem = function(...)
        itemLookups = itemLookups + 1
        return getItem(...)
      end
      local stops, stats = context.ToDo.AvailableQuest.CollectStops(
        context.api, function() end, true, { npc = true, other = true }, nil,
        { availableQuestBlacklist = {} }, candidates({ questID, 7001 }), 5)
      Harness.assertEqual(1, #stops)
      Harness.assertEqual(7001, stops[1].questID)
      Harness.assertTrue(classified[7001])
      Harness.assertNil(classified[questID])
      Harness.assertEqual(0, itemLookups)
      Harness.assertEqual(1, stats.excludedByLevel)
    end,
  }

  specs[#specs + 1] = {
    name = "available quests retain all candidate starter locations",
    callback = function()
      local context = makeContext()
      local questID, candidateCount = 7990, 64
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

      local stops, stats = context.ToDo.AvailableQuest.CollectStops(
        context.api,
        function() end,
        false,
        { npc = true, mobDrops = false, other = false },
        "Starter-location collection test",
        {
          availableQuestBlacklist = {},
        },
        candidates({ questID })
      )

      Harness.assertEqual(1, #stops)
      Harness.assertEqual(questID, stops[1].questID)
      Harness.assertEqual(1, stats.candidateCount)
      Harness.assertEqual(candidateCount, #stops[1].points)
      local actualPoints = {}
      for _, point in ipairs(stops[1].points) do
        actualPoints[tostring(point.x) .. ":" .. tostring(point.y)] = true
      end
      for _, candidate in ipairs(candidatePoints) do
        Harness.assertTrue(actualPoints[tostring(candidate.x) .. ":" .. tostring(candidate.y)],
          "all Questie starter locations should reach the route optimizer")
      end
    end,
  }

  specs[#specs + 1] = {
    name = "projected pickups exclude repeatable quests",
    callback = function()
      local context = makeContext()
      context.questRows[8863] = {
        name = "Repeatable quest",
        requiredLevel = 1,
        level = 1,
        IsRepeatable = true,
        Starts = { NPC = { 8863 } },
      }
      context.npcRows[8863] = {
        name = "Repeatable quest giver",
        friendlyToFaction = "AH",
        spawns = { [100] = { { 10, 10 } } },
      }
      local stops = collect(context, {
        availableQuestBlacklist = {},
      })

      for _, stop in ipairs(stops) do
        Harness.assertTrue(stop.questID ~= 8863, "repeatable quests are not pickup tasks")
      end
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
      })
      local planner = context.api.RoutePlanner
      local visibleRouteCalculations = 0
      context.api.Calculate = function()
        visibleRouteCalculations = visibleRouteCalculations + 1
      end

      local settings = {
        availableQuestBlacklist = {},
      }
      local replanCount = 0
      local function collectTasks(state, availability)
        local stops = context.ToDo.AvailableQuest.CollectStops(
          context.api,
          function() end,
          false,
          { npc = true, mobDrops = false, other = false },
          nil,
          settings,
          { state = state, availability = availability }
        )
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

      local initial = context.ToDo.ActionState.Create({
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
      Harness.assertEqual(300, trace[7].state.professions.Cooking.skill)
      Harness.assertEqual(300, trace[7].state.professions.Cooking.maxSkill)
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
      })
      local planner = context.api.RoutePlanner
      local visibleRouteCalculations = 0
      context.api.Calculate = function()
        visibleRouteCalculations = visibleRouteCalculations + 1
      end

      local settings = {
        availableQuestBlacklist = {},
      }
      local function collectTasks(state, availability)
        return context.ToDo.AvailableQuest.CollectStops(
          context.api,
          function() end,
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

      local initial = context.ToDo.ActionState.Create({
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
        availableQuestBlacklist = {},
      }

      local function collectTasks(state, availability)
        return context.ToDo.AvailableQuest.CollectStops(
          context.api,
          function() end,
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

      local initial = context.ToDo.ActionState.Create({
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

  specs[#specs + 1] = {
    name = "repeatable Questie quests are excluded from available pickups",
    callback = function()
      local ToDo = {}
      loadAddonChunk("QuestAvailability.lua", ToDo)
      local requestedFields = {}
      local libQuestieDB = {
        Enum = { specialFlags = { REPEATABLE = 1 } },
        Quest = {
          GetAllIds = function() return { 8863, 8864 } end,
          GetAll = function(questID, fields)
            local values = {}
            for index, field in ipairs(fields) do
              requestedFields[field] = true
              if field == "name" then
                values[index] = "Repeatable quest " .. tostring(questID)
              elseif field == "requiredLevel" then
                values[index] = 1
              elseif field == "specialFlags" then
                values[index] = 1
              end
            end
            return values
          end,
        },
      }
      local provider = ToDo.QuestAvailability.FromQuestie(nil, libQuestieDB)
      local state = {
        level = 60,
        faction = "Alliance",
        activeQuests = {},
        completedQuests = {},
      }
      local available = provider:Evaluate(state)
      local potential = provider:EvaluatePotential(state)
      local goalChildIDs = { [8863] = true }
      local goalAvailable = provider:EvaluateQuestIDs(
        state, { 8863, 8864 }, { allowRepeatableQuestIDs = goalChildIDs })
      local goalPotential = provider:EvaluatePotential(
        state, { allowRepeatableQuestIDs = goalChildIDs })

      Harness.assertTrue(requestedFields.specialFlags)
      for _, questID in ipairs({ 8863, 8864 }) do
        Harness.assertFalse(available.available[questID])
        Harness.assertEqual("repeatable", available.excluded[questID])
        Harness.assertFalse(potential.potential[questID])
        Harness.assertEqual("repeatable", potential.excluded[questID])
      end
      Harness.assertTrue(goalAvailable.available[8863],
        "a selected goal's required child quest may be repeatable")
      Harness.assertFalse(goalAvailable.available[8864],
        "the repeatable exception is limited to required child quests")
      Harness.assertTrue(goalPotential.potential[8863])
      Harness.assertFalse(goalPotential.potential[8864])
    end,
  }

  specs[#specs + 1] = {
    name = "incomplete zero-level quest records do not become pickups",
    callback = function()
      local ToDo = {}
      loadAddonChunk("QuestAvailability.lua", ToDo)
      local quests = {
        [100] = { requiredLevel = 0, questLevel = 0, finishedBy = {}, objectives = {} },
        [101] = { requiredLevel = 0, questLevel = 0, finishedBy = { { 1 } }, objectives = {} },
        [102] = { requiredLevel = 0, questLevel = 0, finishedBy = {}, objectives = { [3] = { 2 } } },
        [103] = { requiredLevel = 1, questLevel = 2, finishedBy = {}, objectives = {} },
      }
      local provider = ToDo.QuestAvailability.FromQuestie({}, { Quest = {
        GetAllIds = function() return { 100, 101, 102, 103 } end,
        GetAll = function(id, fields)
          local values = {}
          for index, name in ipairs(fields) do values[index] = quests[id][name] end
          return values
        end,
      } })
      local state = { level = 2, activeQuests = {} }
      local available, potential = provider:Evaluate(state), provider:EvaluatePotential(state)
      Harness.assertEqual("incomplete_pickup", available.excluded[100])
      Harness.assertEqual("incomplete_pickup", potential.excluded[100])
      for _, id in ipairs({ 101, 102, 103 }) do
        Harness.assertTrue(available.available[id])
        Harness.assertTrue(potential.potential[id])
      end
      state.activeQuests[100] = true
      Harness.assertTrue(provider:EvaluatePotential(state).potential[100],
        "Do not hide a quest already in the character's log.")
    end,
  }

  specs[#specs + 1] = {
    name = "generic quest plans exclude class-gated quests from availability and potential",
    callback = function()
      local ToDo = {}
      loadAddonChunk("QuestAvailability.lua", ToDo)
      local quests = {
        [100] = { id = 100, requiredClasses = 1 },
        [101] = { id = 101 },
      }
      local provider = ToDo.QuestAvailability.New({
        GetQuestIDs = function() return { 100, 101 } end,
        GetQuest = function(_, questID) return quests[questID] end,
      }, { excludeClassGatedQuests = true })
      local state = {
        level = 10,
        faction = "Alliance",
        classMask = 0,
        activeQuests = {},
        completedQuests = {},
      }
      local available = provider:Evaluate(state)
      local potential = provider:EvaluatePotential(state)
      Harness.assertEqual("class", available.excluded[100])
      Harness.assertEqual("class", potential.excluded[100])
      Harness.assertTrue(available.available[101])
      Harness.assertTrue(potential.potential[101])
    end,
  }

  specs[#specs + 1] = {
    name = "potential catalog eligibility can enforce current required profession skills",
    callback = function()
      local ToDo = {}
      loadAddonChunk("QuestAvailability.lua", ToDo)
      local provider = ToDo.QuestAvailability.New({
        GetQuestIDs = function() return { 100 } end,
        GetQuest = function()
          return { id = 100, requiredSkill = { 182, 1 } }
        end,
      })
      local state = {
        level = 10,
        activeQuests = {},
        completedQuests = {},
        professions = {},
      }

      Harness.assertTrue(provider:EvaluatePotential(state).potential[100],
        "general future-quest discovery may retain learnable skill gates")
      local currentEligibility = provider:EvaluatePotential(state, {
        enforceRequiredSkill = true,
      })
      Harness.assertFalse(currentEligibility.potential[100])
      Harness.assertEqual("required_skill", currentEligibility.excluded[100])

      state.professions[182] = { skillLine = 182, skill = 1 }
      currentEligibility = provider:EvaluatePotential(state, {
        enforceRequiredSkill = true,
      })
      Harness.assertTrue(currentEligibility.potential[100])
    end,
  }

  specs[#specs + 1] = {
    name = "future quest candidates relax only prerequisite eligibility",
    callback = function()
      local context = makeContext()
      local rows = {
        [901] = { id = 901, requiredLevel = 1, preQuestSingle = { 1001 } },
        [902] = {
          id = 902, requiredLevel = 1, preQuestSingle = { 1001 },
          requiredSkill = { 185, 100 },
        },
        [903] = {
          id = 903, requiredLevel = 1, preQuestSingle = { 1001 },
          requiredMinRep = { 72, 3000 },
        },
        [904] = {
          id = 904, requiredLevel = 1, preQuestGroup = { 1001 },
          requiredSpell = 7001,
        },
        [905] = { id = 905, requiredLevel = 1, preQuestSingle = { 1002 } },
        [1002] = { id = 1002, exclusiveTo = { 1003 } },
      }
      local provider = context.ToDo.QuestAvailability.New({
        GetQuestIDs = function() return { 901, 902, 903, 904, 905 } end,
        GetQuest = function(_, questID) return rows[questID] end,
      })
      local state = {
        level = 20,
        faction = "Alliance",
        activeQuests = {},
        completedQuests = { [1003] = true },
        professions = {},
        knownSpells = {},
      }
      local availability = provider:Evaluate(state)
      Harness.assertEqual("pre_quest_single", availability.excluded[901])
      Harness.assertEqual("pre_quest_single", availability.excluded[902])
      Harness.assertEqual("pre_quest_single", availability.excluded[903])
      Harness.assertEqual("pre_quest_group", availability.excluded[904])
      Harness.assertEqual("pre_quest_exclusive", availability.excluded[905])
      local potential = provider:EvaluatePotential(state)
      Harness.assertFalse(potential.potential[905],
        "a completed exclusive alternative makes its only prerequisite impossible")
      Harness.assertEqual("pre_quest_exclusive", potential.excluded[905])
      local futureIDs = provider:PrerequisiteBlockedQuestIDs(state, availability)
      Harness.assertEqual("901", table.concat(futureIDs, ","),
        "skill, level, and spell blockers must not be relaxed")
      local stateInputs = {}
      for _, questID in ipairs(provider:StateInputIDs(905)) do stateInputs[questID] = true end
      Harness.assertTrue(stateInputs[1002])
      Harness.assertTrue(stateInputs[1003],
        "the exclusive alternative status must invalidate future eligibility")
    end,
  }

  return specs
end
