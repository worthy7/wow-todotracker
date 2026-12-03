return function(Harness, fixtures, ToDo, loadAddonChunk)
  loadAddonChunk("QuestAvailability.lua", ToDo)
  loadAddonChunk("TaskGoalCatalog.lua", ToDo)
  loadAddonChunk("TaskGoalReconciler.lua", ToDo)
  loadAddonChunk("QuestObjectiveRules.lua", ToDo)
  loadAddonChunk("TaskLocation.lua", ToDo)
  loadAddonChunk("TaskWorkBreakdown.lua", ToDo)
  loadAddonChunk("TaskDiscovery.lua", ToDo)
  loadAddonChunk("TaskExplorer.lua", ToDo)
  loadAddonChunk("TaskActionSimulator.lua", ToDo)

  Harness.test("pre-build abandon suggestions use nearby loaded tasks and known zero progress", function()
    if not ToDo.RouteSettings then loadAddonChunk("RouteSettings.lua", ToDo) end
    local original = ToDo.QuestieSources
    local starters = {
      [1] = { { c = 0, x = 0, y = 0, locationEntityType = "npc", targetName = "Giver" } },
      [2] = { { c = 0, x = -1, y = 0, locationEntityType = "npc" } },
      [3] = { { c = 0, x = 0, y = 0, locationEntityType = "npc" } },
      [4] = { { c = 0, x = 0, y = 0, locationEntityType = "npc" } },
      [5] = { { c = 1, x = 200, y = 0, locationEntityType = "npc" } },
    }
    ToDo.QuestieSources = {
      QuestStarterPoints = function(_, id, excludeItemSources)
        Harness.assertTrue(excludeItemSources, "item-drop locations are not quest givers")
        return starters[id] or {}
      end,
    }
    local snapshot = {
      planningContext = {
        allTasksTarget = true, settings = { nearbyTaskRadiusYards = 200 },
        goalState = {
          activeQuests = {
            [1] = true, [2] = true, [3] = true, [4] = true, [5] = true, [6] = true,
          },
          questObjectives = {
            [1] = { { current = 0, required = 5 } },
            [2] = { { current = 0, required = 5 } },
            [3] = { { current = 1, required = 5 } },
            [4] = { { required = 5 } },
            [5] = { { current = 0, required = 5 } },
            [6] = { { current = 1, required = 5 } },
          },
        },
      },
      tasks = {
        { kind = "objective", questID = 1, questTitle = "Held quest", questLevel = 10,
          points = { { c = 0, x = 1000, y = 0 } } },
        { kind = "objective", questID = 2, questTitle = "Too far",
          points = { { c = 0, x = 2000, y = 0 } } },
        { kind = "objective", questID = 3, questTitle = "Progressed",
          points = { { c = 0, x = 3000, y = 0 } } },
        { kind = "objective", questID = 4, questTitle = "Unknown progress",
          points = { { c = 0, x = 4000, y = 0 } } },
        { kind = "objective", questID = 5, questTitle = "Other continent",
          points = { { c = 0, x = 5000, y = 0 } } },
        { kind = "objective", questID = 6, questTitle = "Logged nearby work", questLevel = 20,
          points = { { c = 0, x = 200, y = 0 } } },
        { kind = "availableQuest", questID = 99, questTitle = "Nearby pickup",
          routeCandidates = { { c = 0, x = 10, y = 0 } } },
        { kind = "objective", questID = 100, goalOptional = true,
          points = { { c = 0, x = -1, y = 0 } } },
      },
    }
    local candidates, warning = ToDo.TaskExplorer.PrebuildAbandonRecommendations(snapshot)
    Harness.assertNil(warning)
    Harness.assertEqual(1, #candidates)
    Harness.assertEqual(1, candidates[1].questID)
    Harness.assertEqual(10, candidates[1].questLevel)
    Harness.assertEqual(200, candidates[1].distance)
    Harness.assertEqual("Logged nearby work", candidates[1].nearbyTask)
    Harness.assertEqual(6, candidates[1].nearbyQuestID)
    Harness.assertEqual(20, candidates[1].nearbyQuestLevel)
    Harness.assertEqual("objective", candidates[1].nearbyTaskKind)
    Harness.assertEqual("Giver", candidates[1].starter)
    snapshot.planningContext.settings.nearbyTaskRadiusYards = 199
    Harness.assertEqual(0, #ToDo.TaskExplorer.PrebuildAbandonRecommendations(snapshot),
      "the configured distance is inclusive and must not be exceeded")
    snapshot.planningContext.allTasksTarget = false
    Harness.assertEqual(0, #ToDo.TaskExplorer.PrebuildAbandonRecommendations(snapshot))
    ToDo.QuestieSources = original
  end)

  Harness.test("abandon suggestions do not rely on another suggested quest", function()
    if not ToDo.RouteSettings then loadAddonChunk("RouteSettings.lua", ToDo) end
    if not ToDo.GoalQuestDiscovery then loadAddonChunk("GoalQuestDiscovery.lua", ToDo) end
    local originalSources = ToDo.QuestieSources
    local originalProjectAbandons = ToDo.GoalQuestDiscovery.ProjectAbandons
    ToDo.QuestieSources = {
      QuestStarterPoints = function(_, id)
        local x = ({ [1] = 0, [2] = 100 })[id]
        return x and { {
          c = 0, x = x, y = 0, locationEntityType = "npc",
        } } or {}
      end,
    }
    local snapshot = {
      planningContext = {
        allTasksTarget = true,
        settings = { nearbyTaskRadiusYards = 200 },
        goalState = {
          activeQuests = { [1] = true, [2] = true, [3] = true },
          questObjectives = {
            [1] = { { current = 0, required = 1 } },
            [2] = { { current = 0, required = 1 } },
            [3] = { { current = 1, required = 1 } },
          },
        },
      },
      tasks = {
        { kind = "objective", questID = 1, points = { { c = 0, x = 1000, y = 0 } } },
        { kind = "objective", questID = 2, points = { { c = 0, x = 10, y = 0 } } },
        { kind = "objective", questID = 3, points = { { c = 0, x = 110, y = 0 } } },
      },
    }
    local projectCalls = 0
    ToDo.GoalQuestDiscovery.ProjectAbandons = function(base, recommendations)
      projectCalls = projectCalls + 1
      return base, recommendations, {}
    end
    local ok, err = pcall(function()
      local _, recommendations, warning =
        ToDo.TaskExplorer.ProjectRecommendedAbandons(snapshot)
      Harness.assertEqual(1, #recommendations)
      Harness.assertEqual(2, recommendations[1].questID,
        "quest 1 is withheld because its nearby supporting quest 2 is also suggested")
      Harness.assertEqual(3, recommendations[1].nearbyQuestID,
        "the retained recommendation relies on logged work from quest 3")
      Harness.assertEqual(2, projectCalls,
        "the final projection excludes withheld recommendations")
      Harness.assertStringContains(warning, "nearby supporting quest is also recommended")
    end)
    ToDo.QuestieSources = originalSources
    ToDo.GoalQuestDiscovery.ProjectAbandons = originalProjectAbandons
    if not ok then error(err) end
  end)

  Harness.test("Task Explorer Zone Guide averages planner snapshot quest levels", function()
    local pickup = {
      routeKey = "quest:92461:pickup",
      kind = "availableQuest",
      questID = 92461,
      questLevel = 16,
      questTitle = "Cross-zone chain",
      futureQuestStage = true,
      plannedForAvailableQuestID = 92461,
      routeCandidates = { { zone = 101, c = 0, x = 0.2, y = 0.3 } },
    }
    local objective = {
      routeKey = "quest:92461:objective",
      kind = "objective",
      questID = 92461,
      questTitle = "Cross-zone chain",
      details = { questLevel = 24 },
      objectiveText = "Complete the objective",
      futureQuestStage = true,
      plannedForAvailableQuestID = 92461,
      points = { { zone = 102, c = 0, x = 0.4, y = 0.5 } },
    }
    local turnin = {
      routeKey = "quest:92461:turnin",
      kind = "turnin",
      questID = 92461,
      questLevel = 40,
      questTitle = "Cross-zone chain",
      futureQuestStage = true,
      plannedForAvailableQuestID = 92461,
      points = { { zone = 102, c = 0, x = 0.6, y = 0.7 } },
    }
    local localPickup = {
      routeKey = "quest:100:pickup",
      kind = "availableQuest",
      questID = 100,
      questTitle = "Local-only quest",
      routeCandidates = { { zone = 102, c = 0, x = 0.2, y = 0.3 } },
    }
    local localObjective = {
      routeKey = "quest:100:objective",
      kind = "objective",
      questID = 100,
      questTitle = "Local-only quest",
      details = { questLevel = 18 },
      objectiveText = "Complete it locally",
      points = { { zone = 102, c = 0, x = 0.4, y = 0.5 } },
    }
    local turninOnly = {
      routeKey = "quest:101:turnin",
      kind = "turnin",
      questID = 101,
      questLevel = 30,
      points = { { zone = 102, c = 0, x = 0.6, y = 0.7 } },
    }
    local unknownLevel = {
      routeKey = "quest:102:objective",
      kind = "objective",
      questID = 102,
      points = { { zone = 102, c = 0, x = 0.7, y = 0.8 } },
    }
    local availableHere = {
      routeKey = "quest:103:pickup",
      kind = "availableQuest",
      questID = 103,
      questLevel = 12,
      routeCandidates = { { zone = 102, c = 0, x = 0.8, y = 0.9 } },
    }
    local plannerTasks = {
      pickup, objective, turnin, localPickup, localObjective, turninOnly,
      unknownLevel, availableHere,
    }
    local rows, zones = ToDo.TaskExplorer.BuildZonePrepRows({
      taskListSeedTasks = plannerTasks,
      tasks = plannerTasks,
      planningContext = {
        availableQuestProjection = {
          availability = { excluded = { [92461] = "pre_quest_chain" } },
        },
        goalState = { activeQuests = {} },
      },
    }, function(point)
      return "Zone " .. tostring(point.zone)
    end)

    Harness.assertEqual(2, #rows,
      "only incoming pickups and objectives remain, without local-only or hand-in rows")
    Harness.assertEqual(1, #zones)
    Harness.assertEqual("102", zones[1].id)
    Harness.assertEqual("notReady", zones[1].status)
    Harness.assertEqual(1, zones[1].pendingCount)
    Harness.assertEqual("|cffff7777", zones[1].colorCode)
    Harness.assertEqual(6.5, zones[1].averageQuestLevel,
      "only distinct available quests in this zone contribute to its level")
    Harness.assertEqual("Cross-zone chain", zones[1].pendingPickups[1].questTitle)
    Harness.assertEqual("Zone 101", zones[1].pendingPickups[1].pickupZones)
    local zone102 = {}
    for _, row in ipairs(rows) do
      Harness.assertEqual("Blocked · prerequisites", row.statusText)
      Harness.assertEqual(92461, row.questID)
      if row.zoneID == "102" then zone102[row.phase] = row end
    end
    Harness.assertTrue(zone102["Pick up before arrival"] ~= nil)
    Harness.assertTrue(zone102["Do here"] ~= nil)
    Harness.assertNil(zone102["Turn in here"])
  end)

  Harness.test("static Questie zone levels include each resolved zone once and reuse the cache", function()
    local originalCatalog, originalRunner, originalSources =
      ToDo.MasterDataCatalog, ToDo.TaskListEstimates, ToDo.QuestieSources
    local planCalls, runCalls, sourceCalls = 0, 0, 0
    local plans = {
      [7101] = {
        starts = {
          { positions = { { zone = 101 }, { zone = 101 } } },
        },
        goals = {
          { points = { { zone = 102 }, { zone = 102 } } },
          { kind = "item", id = 2320, points = { { zone = 102 } } },
        },
        extraObjectivePoints = { { zone = 102 } },
      },
      [7102] = {
        turnIns = { { positions = { { mapID = 102 } } } },
        goals = { { points = { { zone = 103 } } } },
      },
    }
    local provider = {
      GetQuestIDs = function() return { 7101, 7102 } end,
      GetQuest = function(_, questID)
        return {
          questLevel = questID == 7101 and 10 or 20,
          faction = "other faction",
          requiredClasses = { 99 },
        }
      end,
    }
    ToDo.MasterDataCatalog = {
      GetQuestAvailabilityProvider = function() return provider end,
      GetQuestTaskData = function(questID)
        planCalls = planCalls + 1
        return plans[questID]
      end,
    }
    ToDo.QuestieSources = {
      ItemObjectiveSources = function(_, itemID, _, categories)
        sourceCalls = sourceCalls + 1
        Harness.assertEqual(2320, itemID)
        Harness.assertEqual("farming", categories[1])
        Harness.assertEqual("vendor", categories[2])
        return {
          questieMobDropPoints = { { zone = 102 } },
          vendorPoints = { { mapID = 104 } },
        }
      end,
    }
    ToDo.TaskListEstimates = {
      Run = function(_, worker, onComplete, onError)
        runCalls = runCalls + 1
        while true do
          local ok, index, counts = coroutine.resume(worker, false)
          if not ok then onError(index); return false, index end
          if coroutine.status(worker) == "dead" then
            onComplete(index, counts)
            break
          end
        end
        return true
      end,
    }

    local ok, err = pcall(function()
      local _, state = ToDo.TaskExplorer.GetStaticZoneQuestLevelData()
      Harness.assertEqual("loading", state)
      local index, cachedState = ToDo.TaskExplorer.GetStaticZoneQuestLevelData()
      Harness.assertEqual("ready", cachedState)
      Harness.assertEqual(10, index["101"][7101])
      Harness.assertEqual(10, index["102"][7101])
      Harness.assertEqual(20, index["102"][7102])
      Harness.assertEqual(20, index["103"][7102])
      Harness.assertEqual(10, index["104"][7101],
        "resolved item vendor sources contribute their actual zone")
      Harness.assertEqual(1, runCalls)
      Harness.assertEqual(2, planCalls)
      Harness.assertEqual(1, sourceCalls, "item sources are cached by item ID")
      ToDo.TaskExplorer.GetStaticZoneQuestLevelData()
      Harness.assertEqual(1, runCalls, "the completed static catalog is reused")
      Harness.assertEqual(2, planCalls, "resolved Questie plans are not rescanned")
      Harness.assertEqual(1, sourceCalls, "resolved item sources are not rescanned")
    end)
    ToDo.MasterDataCatalog, ToDo.TaskListEstimates, ToDo.QuestieSources =
      originalCatalog, originalRunner, originalSources
    if not ok then error(err, 0) end
  end)

  Harness.test("Task Explorer Zone Guide sorts ready zones before pickup-blocked zones", function()
    local pickup = {
      routeKey = "quest:92500:pickup",
      kind = "availableQuest",
      questID = 92500,
      questTitle = "Cross-zone chain",
      routeCandidates = { { zone = 101, c = 0, x = 0.2, y = 0.3 } },
    }
    local objective = {
      routeKey = "quest:92500:objective",
      kind = "objective",
      questID = 92500,
      questTitle = "Cross-zone chain",
      objectiveText = "Complete the objective",
      points = { { zone = 102, c = 0, x = 0.4, y = 0.5 } },
    }
    local recipeData = {
      recipes = {
        [3498] = {
          recipeID = 3498,
          name = "Massive Iron Axe",
          professionID = 164,
          professionName = "Blacksmithing",
        },
      },
      knownRecipes = {},
      professions = { Blacksmithing = { skillLine = 164, name = "Blacksmithing" } },
      items = { { itemID = 12164, name = "Plans: Massive Iron Axe" } },
      vendorPointsByItem = {
        [12164] = {
          { mapID = 103, targetName = "Vendor A" },
          { mapID = 104, targetName = "Vendor B" },
        },
      },
    }
    local _, zones = ToDo.TaskExplorer.BuildZonePrepRows({
      taskListSeedTasks = { pickup, objective },
      planningContext = { goalState = { activeQuests = {} } },
    }, function(point)
      return "Zone " .. tostring(point.zone)
    end, recipeData)

    Harness.assertEqual(3, #zones)
    Harness.assertEqual("103", zones[1].id)
    Harness.assertEqual("ready", zones[1].status)
    Harness.assertEqual(1, zones[1].averageQuestLevel,
      "vendor-only zones default to level 1")
    Harness.assertEqual("104", zones[2].id)
    Harness.assertEqual("ready", zones[2].status)
    Harness.assertEqual("102", zones[3].id)
    Harness.assertEqual("notReady", zones[3].status)
    local readyZoneIDs = ToDo.TaskExplorer.ReadyZoneIDsFromZones(zones)
    Harness.assertTrue(readyZoneIDs["103"])
    Harness.assertTrue(readyZoneIDs["104"])
    Harness.assertNil(readyZoneIDs["102"])
    Harness.assertTrue(ToDo.TaskExplorer.IsPlannerTaskInReadyZone({
      routeCandidates = { { point = { mapID = 103 } } },
    }, readyZoneIDs, function(point)
      return "Zone " .. tostring(point.zone)
    end))
    Harness.assertFalse(ToDo.TaskExplorer.IsPlannerTaskInReadyZone({
      point = { zone = "102" },
    }, readyZoneIDs))
    Harness.assertFalse(ToDo.TaskExplorer.IsPlannerTaskInReadyZone({
      kind = "objective",
    }, readyZoneIDs))
  end)

  Harness.test("Task Explorer Zone Prep lists unlearned vendor recipes by zone", function()
    local recipeData = {
      recipes = {
        [3498] = {
          recipeID = 3498,
          name = "Massive Iron Axe",
          professionID = 164,
          professionName = "Blacksmithing",
        },
        [7001] = {
          recipeID = 7001,
          name = "Savory Deviate Delight",
          professionID = 185,
          professionName = "Cooking",
        },
      },
      knownRecipes = {},
      professions = { Blacksmithing = { skillLine = 164, name = "Blacksmithing" } },
      items = {
        { itemID = 12164, name = "Plans: Massive Iron Axe" },
        { itemID = 9999, name = "Recipe: Savory Deviate Delight" },
        { itemID = 9998, name = "Plans: No matching recipe" },
      },
      vendorPointsByItem = {
        [12164] = {
          { mapID = 1434, c = 0, x = 100, y = 200, targetName = "Vharr" },
          { mapID = 1434, c = 0, x = 150, y = 250, targetName = "Vharr" },
        },
        [9999] = { { mapID = 1434, targetName = "A vendor" } },
      },
      itemSourcesByItem = {
        [12164] = {
          vendorPoints = {
            { mapID = 1434, c = 0, x = 100, y = 200, targetName = "Vharr" },
          },
          auctionHousePoints = {
            { c = 0, x = 25, y = 35, targetName = "Auction House" },
          },
        },
      },
    }
    local rows, zones = ToDo.TaskExplorer.BuildZonePrepRows({
      tasks = {},
      planningContext = { goalState = { activeQuests = {} } },
    }, function(point)
      return "Zone " .. tostring(point.zone)
    end, recipeData)

    Harness.assertEqual(1, #rows)
    Harness.assertEqual("Plans: Massive Iron Axe", rows[1].quest)
    Harness.assertEqual("Not learned", rows[1].statusText)
    Harness.assertEqual("Vharr", rows[1].location)
    Harness.assertEqual(3498, rows[1].recipeID)
    Harness.assertEqual("1434", rows[1].zoneID)
    Harness.assertEqual(1, #zones)
    Harness.assertEqual("1434", zones[1].id)
    Harness.assertEqual("ready", zones[1].status)
    Harness.assertEqual(0, zones[1].pendingCount)
    Harness.assertTrue(type(zones[1].colorCode) == "string")
    Harness.assertStringContains(zones[1].label, "Ready")

    local reminderTasks = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    Harness.assertEqual(2, #reminderTasks)
    local learnTask, acquireTask = reminderTasks[1], reminderTasks[2]
    Harness.assertEqual("recipeLearn", learnTask.kind)
    Harness.assertStringContains(learnTask.title, "Learn Blacksmithing: Massive Iron Axe")
    Harness.assertStringContains(learnTask.objectiveText, "Get Plans: Massive Iron Axe")
    Harness.assertEqual("future", learnTask.status,
      "learning is future work until the recipe item is in bags")
    Harness.assertEqual("available", acquireTask.status,
      "an available vendor purchase is the current prerequisite")
    Harness.assertFalse(learnTask.noLocation,
      "before acquisition the workflow is located at an available source")
    Harness.assertEqual(acquireTask and acquireTask.point, learnTask.point)
    Harness.assertEqual("recipeAcquisition", acquireTask.kind)
    Harness.assertEqual("candidates",
      type(acquireTask.location) == "table" and acquireTask.location.kind,
      "acquisition keeps its alternative source locations as one work location")
    Harness.assertEqual(learnTask.routeKey, acquireTask.parentRouteKey)
    Harness.assertStringContains(acquireTask.objectiveText, "in your bags")
    Harness.assertEqual(1, #acquireTask.routeCandidates,
      "ordinary routing uses purchase sources, not Auction Houses")
    Harness.assertEqual("all", learnTask.workBreakdown.kind)
    Harness.assertEqual("any", learnTask.workBreakdown.children[1].kind,
      "source choices remain alternatives within one acquisition requirement")
    Harness.assertEqual("all", learnTask.workBreakdownProgress.kind)
    Harness.assertFalse(learnTask.workBreakdownProgress.complete)
    Harness.assertFalse(learnTask.workBreakdownProgress.children[1].complete,
      "the shared resolver sees that the acquisition prerequisite is unmet")
    Harness.assertEqual("any", acquireTask.workBreakdown.kind)
    Harness.assertEqual("quantity", acquireTask.workBreakdown.children[1].kind)
    Harness.assertFalse(acquireTask.workBreakdownProgress.complete)
    Harness.assertEqual(learnTask.routeKey,
      learnTask.workBreakdown.children[2].actionID,
      "learning is represented by the single goal task")
    Harness.assertEqual("vendor", acquireTask.routeCandidates[1].itemSourceCategory)
    Harness.assertEqual(1, #acquireTask.shoppingCandidates)
    Harness.assertEqual("auctionHouse",
      acquireTask.shoppingCandidates[1].itemSourceCategory)
    Harness.assertFalse(acquireTask.progressText:find("not in bags", 1, true) ~= nil)
    local shoppingRows =
      ToDo.TaskExplorer.BuildRecipeShoppingRows(reminderTasks)
    Harness.assertEqual(1, #shoppingRows,
      "Auction House purchases appear in a separate shopping list")
    Harness.assertEqual(12164, shoppingRows[1].itemID)
    Harness.assertEqual("Plans: Massive Iron Axe", shoppingRows[1].itemName)
    Harness.assertEqual("Massive Iron Axe", shoppingRows[1].requirements)
    Harness.assertEqual(1, #shoppingRows[1].shoppingCandidates)
    local carriedRecipeTasks = ToDo.TaskExplorer.BuildRecipeVendorTasks(
      recipeData, nil, { [12164] = 1 })
    Harness.assertEqual(1, #carriedRecipeTasks,
      "items already in bags leave only the learn goal")
    Harness.assertTrue(carriedRecipeTasks[1].noLocation,
      "once the item is held, learning is local zero-travel work")
    Harness.assertEqual("current", carriedRecipeTasks[1].location
      and carriedRecipeTasks[1].location.kind,
      "self work is distinct from a missing source location")
    Harness.assertEqual("available", carriedRecipeTasks[1].status,
      "learning becomes current work once the recipe item is in bags")
    Harness.assertNil(carriedRecipeTasks[1].point,
      "local learning does not create a map waypoint")
    Harness.assertTrue(carriedRecipeTasks[1].recipeItemInBags)
    Harness.assertTrue(carriedRecipeTasks[1].workBreakdownProgress.children[1].complete,
      "the shared resolver sees the item-in-bags state")
    Harness.assertFalse(carriedRecipeTasks[1].workBreakdownProgress.children[2].complete,
      "the shared resolver still waits for confirmed learning")
    Harness.assertFalse(carriedRecipeTasks[1].objectiveSatisfied,
      "the learn goal remains incomplete until recipe knowledge is confirmed")
    Harness.assertStringContains(carriedRecipeTasks[1].progressText, "Use")
    Harness.assertEqual(0,
      #ToDo.TaskExplorer.BuildRecipeShoppingRows(carriedRecipeTasks),
      "items already in bags are not listed for purchase")

    local bankedRecipeTasks = ToDo.TaskExplorer.BuildRecipeVendorTasks(
      recipeData, nil, nil, { [12164] = 1 })
    Harness.assertEqual(2, #bankedRecipeTasks)
    Harness.assertEqual("bank", bankedRecipeTasks[1].recipeResolution)
    Harness.assertEqual("future", bankedRecipeTasks[1].status,
      "learning remains future until the banked item is in bags")
    Harness.assertEqual("recipeBankRetrieve", bankedRecipeTasks[2].kind)
    Harness.assertEqual("available", bankedRecipeTasks[2].status,
      "bank retrieval is the current prerequisite")
    Harness.assertStringContains(bankedRecipeTasks[2].title, "Take from bank")
    Harness.assertStringContains(bankedRecipeTasks[2].objectiveText, "out of your bank")
    Harness.assertStringContains(bankedRecipeTasks[1].objectiveText, "bank")
    Harness.assertTrue(bankedRecipeTasks[2].recipeAcquireFromBank)
    Harness.assertEqual(0, #bankedRecipeTasks[2].itemSourceDisplayCandidates,
      "banked items do not offer external acquisition choices")
    Harness.assertEqual(0, #ToDo.TaskExplorer.BuildRecipeShoppingRows(bankedRecipeTasks),
      "bank retrieval does not create an Auction House shopping entry")

    local routeablePoints = recipeData.vendorPointsByItem[12164]
    local routeableSources = recipeData.itemSourcesByItem[12164]
    recipeData.itemSourcesByItem[12164] = nil
    recipeData.vendorPointsByItem[12164] = {
      { mapID = 1434, targetName = "Vharr" },
    }
    local unrouteableTasks, locationWarning =
      ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    Harness.assertEqual(2, #unrouteableTasks)
    Harness.assertNil(unrouteableTasks[2].point)
    Harness.assertFalse(unrouteableTasks[2].noLocation,
      "an unmapped acquisition must not be estimated as zero-travel work")
    Harness.assertEqual("unknown", unrouteableTasks[2].location
      and unrouteableTasks[2].location.kind)
    Harness.assertStringContains(locationWarning, "remain listed without a waypoint")
    recipeData.vendorPointsByItem[12164] = routeablePoints
    recipeData.itemSourcesByItem[12164] = routeableSources

    recipeData.knownRecipes[3498] = true
    local learnedRows, learnedZones = ToDo.TaskExplorer.BuildZonePrepRows({
      tasks = {},
      planningContext = { goalState = { activeQuests = {} } },
    }, nil, recipeData)
    Harness.assertEqual(0, #learnedRows, "known recipes do not produce reminders")
    Harness.assertEqual(0, #learnedZones)
    Harness.assertEqual(0, #ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData),
      "known recipes do not produce Task List reminders")
  end)

  Harness.test("task work breakdown resolves AND, OR and combined quantities", function()
    local graph = ToDo.TaskWorkBreakdown
    Harness.assertTrue(type(graph) == "table" and type(graph.Evaluate) == "function")
    local work = {
      kind = "all",
      children = {
        {
          kind = "any",
          children = {
            { kind = "quantity", itemID = 6011, required = 3,
              sources = { "bags", "bank" } },
            { kind = "action", actionID = "retrieve:6011" },
          },
        },
        { kind = "action", actionID = "use:recipe:9001" },
      },
    }

    local state = {
      inventory = {
        bags = { [6011] = 1 },
        bank = { [6011] = 2 },
      },
      completedActions = {},
    }
    local result, err = graph.Evaluate(work, state)
    Harness.assertTrue(type(result) == "table", err)
    Harness.assertFalse(result.complete,
      "having ingredients is not enough while the required use action remains")
    Harness.assertTrue(result.children[1].complete,
      "combined source quantities satisfy the OR-side item requirement")
    Harness.assertEqual(3, result.children[1].children[1].current)

    state.inventory = {}
    state.completedActions["retrieve:6011"] = true
    local retrieved, retrieveError = graph.Evaluate(work, state)
    Harness.assertTrue(type(retrieved) == "table", retrieveError)
    Harness.assertTrue(retrieved.children[1].complete,
      "the alternative retrieval action can satisfy the OR requirement")
    Harness.assertFalse(retrieved.complete)

    state.completedActions["use:recipe:9001"] = true
    local completed, completeError = graph.Evaluate(work, state)
    Harness.assertTrue(type(completed) == "table", completeError)
    Harness.assertTrue(completed.complete,
      "all required work is complete after the learned/use action is confirmed")
  end)

  Harness.test("recipe goals honor selection, profession skill and known vendor cost", function()
    local recipeData = {
      recipes = {
        [9001] = {
          recipeID = 9001, name = "Iron Widget", professionID = 164,
          professionName = "Blacksmithing", requiredSkill = 50,
        },
        [9002] = {
          recipeID = 9002, name = "Steel Widget", professionID = 164,
          professionName = "Blacksmithing", requiredSkill = 100,
        },
      },
      knownRecipes = {},
      professions = {
        Blacksmithing = { skillLine = 164, skill = 75, name = "Blacksmithing" },
      },
      playerMoneyCopper = 40,
      vendorPricesByItem = { [9201] = 50, [9202] = 25 },
      items = {
        { itemID = 9201, name = "Plans: Iron Widget" },
        { itemID = 9202, name = "Plans: Steel Widget" },
      },
      vendorPointsByItem = {
        [9201] = { { mapID = 1434, c = 0, x = 10, y = 20, targetName = "Vendor" } },
        [9202] = { { mapID = 1434, c = 0, x = 30, y = 40, targetName = "Vendor" } },
      },
      selectedRecipeIDs = { 9001 },
    }

    local selected = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    Harness.assertEqual(2, #selected,
      "an explicit recipe goal selection excludes other known recipes")
    Harness.assertEqual(9001, selected[1].recipeID)
    local selectedRows = ToDo.TaskExplorer.BuildRecipeVendorRows(recipeData)
    Harness.assertEqual(1, #selectedRows,
      "the Zone Guide and Task List use the same selected recipe goals")
    Harness.assertEqual(9001, selectedRows[1].recipeID)
    local goalRows = ToDo.TaskExplorer.BuildRecipeGoalRows(recipeData)
    Harness.assertEqual(3, #goalRows)
    Harness.assertEqual("early", goalRows[1].recipeGoalAction)
    Harness.assertTrue(goalRows[2].selected)
    Harness.assertEqual("Remove", goalRows[2].recipeGoalActionLabel)
    Harness.assertFalse(goalRows[3].selected)

    recipeData.selectedRecipeIDs = { 9002 }
    local gated = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    Harness.assertEqual(1, #gated,
      "a future recipe remains visible as a goal but is not acquired below its skill gate")
    Harness.assertEqual("future", gated[1].status)
    Harness.assertEqual("skill", gated[1].blockedBy)
    Harness.assertEqual("unknown", gated[1].location.kind)

    recipeData.allowEarlyRecipeAcquisition = true
    local early = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    Harness.assertEqual(2, #early,
      "the explicit early-acquisition option bypasses only the acquisition skill gate")

    recipeData.selectedRecipeIDs = { 9001 }
    recipeData.allowEarlyRecipeAcquisition = false
    local unaffordable = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    Harness.assertEqual(2, #unaffordable)
    Harness.assertEqual("blocked", unaffordable[2].status)
    Harness.assertEqual("money", unaffordable[2].blockedBy)
    Harness.assertEqual(0, #unaffordable[2].routeCandidates,
      "an unaffordable vendor is not presented as a route destination")

    recipeData.playerMoneyCopper = 100
    local affordable = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    Harness.assertEqual(2, #affordable)
    Harness.assertEqual("available", affordable[2].status)
    Harness.assertEqual(1, #affordable[2].routeCandidates)

    recipeData.selectedRecipeIDs = {}
    Harness.assertEqual(0, #ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData),
      "an empty explicit selection means no recipe goals")
    recipeData.selectedRecipeIDs = nil
    recipeData.allowEarlyRecipeAcquisition = true
    Harness.assertEqual(4, #ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData),
      "an absent selection retains the all-unlearned-recipes behavior")
  end)

  Harness.test("Questie event-hidden vendors gate every recipe they sell", function()
    local vendorNPCIDs = { 13420, 13429, 13432, 13433, 13435 }
    local eventUnavailableVendorNPCIDs = {}
    for _, npcID in ipairs(vendorNPCIDs) do
      eventUnavailableVendorNPCIDs[npcID] = true
    end
    local function vendorPoint(npcID, x)
      return {
        mapID = 1434,
        c = 0,
        x = x,
        y = 20,
        targetName = "Vendor " .. npcID,
        vendorNPCID = npcID,
        itemSourceCategory = "vendor",
      }
    end
    local firstItemVendors = {
      vendorPoint(13420, 10),
      vendorPoint(13435, 11),
    }
    local secondItemVendors = {
      vendorPoint(13429, 12),
      vendorPoint(13433, 13),
    }
    local recipeData = {
      recipes = {
        [21143] = {
          recipeID = 21143,
          name = "Gingerbread Cookie",
          professionID = 185,
          professionName = "Cooking",
        },
        [21144] = {
          recipeID = 21144,
          name = "Egg Nog",
          professionID = 185,
          professionName = "Cooking",
        },
      },
      knownRecipes = {},
      professions = { Cooking = { skillLine = 185, skill = 1 } },
      items = {
        {
          itemID = 17200,
          name = "Recipe: Gingerbread Cookie",
          vendorNPCIDs = vendorNPCIDs,
        },
        {
          itemID = 17201,
          name = "Recipe: Egg Nog",
          vendorNPCIDs = vendorNPCIDs,
        },
      },
      vendorPointsByItem = {
        [17200] = firstItemVendors,
        [17201] = secondItemVendors,
      },
      eventUnavailableVendorNPCIDs = eventUnavailableVendorNPCIDs,
    }
    local function tasksFor(tasks, recipeID)
      local matching = {}
      for _, task in ipairs(tasks) do
        if task.recipeID == recipeID then matching[#matching + 1] = task end
      end
      return matching
    end

    local unavailable = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    Harness.assertEqual(4, #unavailable)
    for _, recipeID in ipairs({ 21143, 21144 }) do
      local tasks = tasksFor(unavailable, recipeID)
      Harness.assertEqual(2, #tasks)
      Harness.assertEqual("future", tasks[1].status)
      Harness.assertEqual("event", tasks[1].blockedBy)
      Harness.assertStringContains(tasks[1].blockReason, "event")
      Harness.assertEqual("future", tasks[2].status)
      Harness.assertEqual("event", tasks[2].blockedBy)
      Harness.assertEqual(0, #tasks[2].routeCandidates)
      Harness.assertEqual("unknown", tasks[2].location.kind)
    end
    Harness.assertEqual(0, #ToDo.TaskExplorer.BuildRecipeVendorRows(recipeData),
      "the Zone Guide omits vendors Questie currently marks unavailable")

    recipeData.eventUnavailableVendorNPCIDs = {}
    local available = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    for _, recipeID in ipairs({ 21143, 21144 }) do
      local tasks = tasksFor(available, recipeID)
      Harness.assertEqual("future", tasks[1].status,
        "learning remains future until the recipe item is in bags")
      Harness.assertEqual("available", tasks[2].status)
      Harness.assertEqual(2, #tasks[2].routeCandidates)
    end
    Harness.assertTrue(#ToDo.TaskExplorer.BuildRecipeVendorRows(recipeData) > 0)

    recipeData.eventUnavailableVendorNPCIDs = { [13420] = true }
    local oneVendorBlocked = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    local gingerbreadTasks = tasksFor(oneVendorBlocked, 21143)
    Harness.assertEqual("available", gingerbreadTasks[2].status,
      "a remaining vendor source keeps the recipe obtainable")
    Harness.assertEqual(1, #gingerbreadTasks[2].routeCandidates)
    Harness.assertEqual(13435, gingerbreadTasks[2].routeCandidates[1].vendorNPCID)

    local carried = ToDo.TaskExplorer.BuildRecipeVendorTasks(
      recipeData, nil, { [17200] = 1 })
    local carriedTasks = tasksFor(carried, 21143)
    Harness.assertEqual(1, #carriedTasks,
      "a recipe already in bags leaves only the learn goal")
    Harness.assertEqual("available", carriedTasks[1].status)
    Harness.assertStringContains(carriedTasks[1].progressText, "Use")

    local banked = ToDo.TaskExplorer.BuildRecipeVendorTasks(
      recipeData, nil, nil, { [17200] = 1 })
    local bankedTasks = tasksFor(banked, 21143)
    Harness.assertEqual("bank", bankedTasks[1].recipeResolution)
    Harness.assertEqual("recipeBankRetrieve", bankedTasks[2].kind,
      "bank retrieval remains available when vendors are event-hidden")

    recipeData.itemSourcesByItem = {
      [17200] = {
        vendorPoints = firstItemVendors,
        auctionHousePoints = {
          { c = 0, x = 30, y = 40, targetName = "Auction House" },
        },
      },
    }
    recipeData.eventUnavailableVendorNPCIDs = eventUnavailableVendorNPCIDs
    local auctionHouseAlternative =
      ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    local auctionHouseTasks = tasksFor(auctionHouseAlternative, 21143)
    Harness.assertEqual("available", auctionHouseTasks[2].status,
      "an Auction House alternative remains valid when vendors are event-hidden")
    Harness.assertEqual(0, #auctionHouseTasks[2].routeCandidates)
    Harness.assertEqual(1, #auctionHouseTasks[2].shoppingCandidates)
    Harness.assertEqual(1,
      #ToDo.TaskExplorer.BuildRecipeShoppingRows(auctionHouseAlternative))

    recipeData.eventUnavailableVendorNPCIDs = nil
    local unknownEventPolicy = ToDo.TaskExplorer.BuildRecipeVendorTasks(recipeData)
    local unknownTasks = tasksFor(unknownEventPolicy, 21144)
    Harness.assertEqual("available", unknownTasks[2].status,
      "unknown Questie event data does not falsely mark a source unavailable")
    Harness.assertEqual(2, #unknownTasks[2].routeCandidates)
  end)

  Harness.test("recipe goals expose the early acquisition policy", function()
    local rows = ToDo.TaskExplorer.BuildRecipeGoalRows({
      recipes = {},
      items = {},
      allowEarlyRecipeAcquisition = false,
    })
    Harness.assertEqual(1, #rows)
    Harness.assertEqual("Early acquisition", rows[1].recipeName)
    Harness.assertEqual("Off", rows[1].statusText)
    Harness.assertEqual("Allow", rows[1].recipeGoalActionLabel)
    Harness.assertEqual("early", rows[1].recipeGoalAction)

    local enabledRows = ToDo.TaskExplorer.BuildRecipeGoalRows({
      recipes = {},
      items = {},
      allowEarlyRecipeAcquisition = true,
    })
    Harness.assertEqual("On", enabledRows[1].statusText)
    Harness.assertEqual("Disable", enabledRows[1].recipeGoalActionLabel)
  end)

  Harness.test("early acquisition changes persisted settings and refreshes recipe work", function()
    if not ToDo.RouteSettings then loadAddonChunk("RouteSettings.lua", ToDo) end
    local oldAnalysis = ToDo.RouteAnalysis
    local oldWorkflowRefresh = ToDo.RefreshRecipeTaskListWorkflows
    local oldExplorerRefresh = ToDo.TaskExplorer.Refresh
    local settings = {
      recipeGoalMode = "all",
      selectedRecipeIDs = {},
      allowEarlyRecipeAcquisition = false,
    }
    local refreshed
    ToDo.RouteAnalysis = { GetSettings = function() return settings end }
    ToDo.RefreshRecipeTaskListWorkflows = function(_, _, _, force)
      refreshed = force
      return true
    end
    ToDo.TaskExplorer.Refresh = function() end
    local ok, failure = pcall(function()
      Harness.assertTrue(ToDo.TaskExplorer.ChangeRecipeGoalSelection(nil, "early"))
      Harness.assertTrue(settings.allowEarlyRecipeAcquisition)
      Harness.assertTrue(refreshed,
        "changing the gate must re-resolve recipe workflows")
      refreshed = false
      Harness.assertTrue(ToDo.TaskExplorer.ChangeRecipeGoalSelection(nil, "early"))
      Harness.assertFalse(settings.allowEarlyRecipeAcquisition)
      Harness.assertTrue(refreshed)
    end)
    ToDo.RouteAnalysis = oldAnalysis
    ToDo.RefreshRecipeTaskListWorkflows = oldWorkflowRefresh
    ToDo.TaskExplorer.Refresh = oldExplorerRefresh
    if not ok then error(failure) end
  end)

  Harness.test("captured recipe definitions retain trusted skill requirements", function()
    local isolated = {}
    loadAddonChunk("RecipeCatalog.lua", isolated)
    local merged = isolated.RecipeCatalog.Merge({
      [9001] = {
        outputItemID = 6011,
        outputQuantity = 1,
        requiredSkill = 50,
        reagents = { { itemID = 2589, count = 1 } },
      },
    }, {
      [9001] = {
        outputItemID = 6011,
        outputQuantity = 1,
        reagents = { { itemID = 2589, count = 1 } },
      },
    })
    Harness.assertEqual(50, merged[9001].requiredSkill,
      "trade-skill-window capture must not erase trusted master-catalog metadata")
  end)

  Harness.test("Questie data caches vendor recipe items and seller IDs", function()
    local isolated = {}
    loadAddonChunk("QuestieData.lua", isolated)
    local idsCalls, itemCalls = 0, {}
    local itemRows = {
      [17200] = {
        name = "Recipe: Gingerbread Cookie",
        class = 9,
        vendors = { 13420 },
      },
      [12164] = { name = "Plans: Massive Iron Axe", class = 9, vendors = { 1146, 2483 } },
      [12165] = { name = "Stone: Fine", class = 4, vendors = { 1146 } },
      [12166] = { name = "Plans: Not sold", class = 9, vendors = {} },
      [12167] = { name = "Plans Massive Iron Axe", class = 9, vendors = { 1146 } },
    }
    local lib = {
      Quest = {},
      Enum = { itemClasses = { RECIPE = 9 } },
      Item = {
        GetAllIds = function()
          idsCalls = idsCalls + 1
          return { 17200, 12167, 12166, 12165, 12164 }
        end,
        GetAll = function(itemID, fields)
          itemCalls[itemID] = (itemCalls[itemID] or 0) + 1
          local values = {}
          for index, field in ipairs(fields) do
            values[index] = itemRows[itemID][field]
          end
          return values
        end,
      },
    }
    local database = isolated.QuestieData.New(lib)
    local items, itemError = database:GetVendorRecipeItems()
    Harness.assertTrue(type(items) == "table", itemError)
    Harness.assertEqual(2, #items)
    Harness.assertEqual(12164, items[1].itemID)
    Harness.assertEqual(17200, items[2].itemID)
    Harness.assertEqual("Recipe: Gingerbread Cookie", items[2].name)
    Harness.assertEqual(1146, items[1].vendorNPCIDs[1])
    Harness.assertEqual(2483, items[1].vendorNPCIDs[2])
    Harness.assertEqual(13420, items[2].vendorNPCIDs[1])

    Harness.assertEqual(items, database:GetVendorRecipeItems(),
      "the Questie item catalog is cached for the provider")
    Harness.assertEqual(1, idsCalls)
    Harness.assertEqual(1, itemCalls[12164])
    Harness.assertEqual(1, itemCalls[17200])
  end)

  Harness.test("Task Explorer combines active and future quests in one catalog", function()
    local entries = {
      { isHeader = true, title = "Test zone" },
      { questID = 501, title = "Find the relic", isComplete = false },
    }
    local questLog = {}
    function questLog.GetNumQuestLogEntries() return #entries end
    function questLog.GetInfo(index) return entries[index] end
    function questLog.IsComplete() return false end
    function questLog.GetAllCompletedQuestIDs() return { 503 } end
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

    local records = {
      [501] = { id = 501, name = "Find the relic", level = 12 },
      [502] = {
        id = 502,
        name = "Future chain quest",
        level = 60,
        requiredLevel = 60,
        preQuestSingle = { 499 },
      },
      [503] = { id = 503, name = "Completed quest" },
      [504] = { id = 504, name = "Class restricted", requiredClasses = 2 },
      [505] = { id = 505, name = "Available now", questLevel = -1 },
      [507] = {
        id = 507,
        name = "Locked future quest",
        preQuestSingle = { 508 },
      },
      [508] = {
        id = 508,
        name = "Completed exclusive branch",
        exclusiveTo = { 503 },
      },
      [509] = {
        id = 509,
        name = "Completed breadcrumb target",
        breadcrumbForQuestId = 503,
      },
    }
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 501, 502, 503, 504, 505, 506, 507, 508, 509 } end,
      GetQuest = function(_, questID) return records[questID] end,
    })
    local previousFromPorts = ToDo.QuestAvailability.FromPorts
    ToDo.QuestAvailability.FromPorts = function() return provider end
    local previousGoalDiscovery = ToDo.GoalQuestDiscovery
    ToDo.GoalQuestDiscovery = {
      IdentityMasks = function(state)
        state.classMask = 1
        state.raceMask = 1
        return true
      end,
    }
    local previousAvailableQuest = ToDo.AvailableQuest
    ToDo.AvailableQuest = {
      CaptureProjection = function()
        return nil, nil, { available = { [505] = true } }
      end,
    }
    local loader = {}
    function loader:ImportModule() end
    local game = {
      C_QuestLog = questLog,
      UnitFactionGroup = function() return "Alliance" end,
    }

    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("questie", loader)
    local rows, warning = ToDo.TaskExplorer.GetSnapshot("quests")
    ToDo.QuestAvailability.FromPorts = previousFromPorts
    ToDo.GoalQuestDiscovery = previousGoalDiscovery
    ToDo.AvailableQuest = previousAvailableQuest

    Harness.assertTrue(type(rows) == "table", warning)
    Harness.assertEqual(4, #rows)
    local byID = {}
    for _, row in ipairs(rows) do byID[row.questID] = row end
    Harness.assertEqual("Find the relic", byID[501].quest)
    Harness.assertEqual("inProgress", byID[501].status)
    Harness.assertEqual("In progress", byID[501].statusText)
    Harness.assertEqual(12, byID[501].questLevel)
    Harness.assertStringContains(byID[501].characterState, "2/5")
    Harness.assertEqual("Future chain quest", byID[502].quest)
    Harness.assertEqual("future", byID[502].status)
    Harness.assertEqual("Future", byID[502].statusText)
    Harness.assertEqual(60, byID[502].questLevel)
    Harness.assertStringContains(byID[502].characterState, "Future")
    Harness.assertEqual("Available now", byID[505].quest)
    Harness.assertEqual("available", byID[505].status)
    Harness.assertEqual("Available now", byID[505].statusText)
    Harness.assertEqual("Dynamic", byID[505].questLevel)
    Harness.assertStringContains(byID[505].characterState, "Available now")
    Harness.assertEqual("Quest #506", byID[506].quest)
    Harness.assertStringContains(byID[506].masterData, "record unavailable")
    Harness.assertNil(byID[503], "completed quests are excluded")
    Harness.assertNil(byID[504], "quests restricted to another class are excluded")
    Harness.assertNil(byID[507], "a future quest with an impossible prerequisite is excluded")
    Harness.assertNil(byID[508], "a quest with a completed exclusive is excluded")
    Harness.assertNil(byID[509], "a quest with a completed breadcrumb target is excluded")
    Harness.assertStringContains(warning, "1 QuestieDB records are unavailable")
  end)

  Harness.test("Task Explorer filters quest goals before XP reconciliation", function()
    local oldFromPorts = ToDo.QuestAvailability.FromPorts
    local oldIdentityMasks = ToDo.GoalQuestDiscovery
    local oldGoalFilters = ToDo.GoalFilters
    local oldQuestXPReward = ToDo.QuestieSources.QuestXPReward
    local oldWow, oldQuestie = ToDo.Ports.Get("wow"), ToDo.Ports.Get("questie")
    local oldQuestieDB, oldMapwise =
      ToDo.Ports.Get("questieDB"), ToDo.Ports.Get("mapwise")
    local xpCalls = 0
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 551 } end,
      GetQuest = function()
        return { id = 551, name = "Filtered quest" }
      end,
    })
    ToDo.QuestAvailability.FromPorts = function() return provider end
    ToDo.GoalQuestDiscovery = {
      IdentityMasks = function(state)
        state.classMask, state.raceMask = 1, 1
        return true
      end,
    }
    ToDo.GoalFilters = {
      GetExplorerOptions = function()
        return {
          { id = "availableQuests" },
        }
      end,
      IsEnabled = function() return false end,
    }
    ToDo.QuestieSources.QuestXPReward = function()
      xpCalls = xpCalls + 1
      return 100, 1
    end
    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", {
      C_QuestLog = {
        GetNumQuestLogEntries = function() return 0 end,
        GetInfo = function() return nil end,
        GetAllCompletedQuestIDs = function() return {} end,
      },
      UnitFactionGroup = function() return "Alliance" end,
    })
    local oldAvailableQuest = ToDo.AvailableQuest
    ToDo.AvailableQuest = {
      CaptureProjection = function() return nil, nil, { available = {} } end,
    }
    ToDo.Ports.Set("questie", { ImportModule = function() end })

    local rows, warning = ToDo.TaskExplorer.GetSnapshot("quests")
    Harness.assertTrue(type(rows) == "table", warning)
    Harness.assertEqual(0, #rows)
    Harness.assertEqual(0, xpCalls)

    ToDo.QuestAvailability.FromPorts = oldFromPorts
    ToDo.GoalQuestDiscovery = oldIdentityMasks
    ToDo.GoalFilters = oldGoalFilters
    ToDo.QuestieSources.QuestXPReward = oldQuestXPReward
    ToDo.AvailableQuest = oldAvailableQuest
    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", oldWow)
    ToDo.Ports.Set("questie", oldQuestie)
    ToDo.Ports.Set("questieDB", oldQuestieDB)
    ToDo.Ports.Set("mapwise", oldMapwise)
  end)

  Harness.test("Task Explorer has no Books tab or book-catalog dependency", function()
    local skillReads = 0
    local oldGoalFilters = ToDo.GoalFilters
    local oldSkillCatalog = ToDo.ClassSkillTaskCatalog
    ToDo.GoalFilters = {
      GetExplorerOptions = function(tabID)
        if tabID == "skills" then return { { id = "classSkills" } } end
        return {}
      end,
      IsEnabled = function() return false end,
    }
    ToDo.ClassSkillTaskCatalog = {
      GetCurrentTasks = function()
        skillReads = skillReads + 1
        error("skill catalog should not be read")
      end,
    }

    local books, bookWarning = ToDo.TaskExplorer.GetSnapshot("books")
    local skills, skillWarning = ToDo.TaskExplorer.GetSnapshot("skills")
    Harness.assertNil(books)
    Harness.assertStringContains(bookWarning, "Unknown Task Explorer tab")
    Harness.assertTrue(type(skills) == "table", skillWarning)
    Harness.assertEqual(0, #skills)
    Harness.assertEqual(0, skillReads)

    ToDo.GoalFilters = oldGoalFilters
    ToDo.ClassSkillTaskCatalog = oldSkillCatalog
  end)

  Harness.test("Task Explorer projects quest hand-in and mob-objective XP", function()
    local oldFromPorts = ToDo.QuestAvailability.FromPorts
    local oldIdentityMasks = ToDo.GoalQuestDiscovery
    local oldQuestXPReward = ToDo.QuestieSources.QuestXPReward
    local oldMobExperienceInfo = ToDo.QuestieSources.MobExperienceInfo
    local catalog = ToDo.MasterDataCatalog
    local oldObjectiveData = catalog.GetQuestObjectiveData
    local oldTaskData = catalog.GetQuestTaskData
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 777 } end,
      GetQuest = function()
        return { id = 777, name = "Wolf Cull", level = 20, questLevel = 20 }
      end,
    })
    local questDB = {
      RequireContract = function() return true end,
      Quest = {
        Get = function(questID, field)
          Harness.assertEqual(777, questID)
          if field == "objectivesText" then
            return { "Kill 8 Wolves and collect 2 Wolf Pelts." }
          end
          Harness.assertEqual("objectives", field)
          return {
            [1] = { { 7001, "Cull wolves", 8 } },
            [3] = { { 9001, "Collect wolf pelts", 2 } },
          }
        end,
      },
      Npc = {
        GetAll = function(npcID, fields)
          if fields[1] == "name" then
            return { "Wolf" }
          end
          return { 20, 20 }
        end,
      },
      Item = {
        Get = function(itemID, field)
          Harness.assertEqual(9001, itemID)
          Harness.assertEqual("name", field)
          return "Wolf Pelt"
        end,
        GetAll = function(itemID, fields)
          Harness.assertEqual(9001, itemID)
          Harness.assertEqual("npcDrops", fields[1])
          return { { 7001, 7002 } }
        end,
      },
    }
    local plan = {
      goals = {
        {
          kind = "npc",
          id = 7001,
          count = 8,
          label = "Cull wolves",
          points = {},
        },
        {
          kind = "item",
          id = 9001,
          count = 2,
          label = "Collect wolf pelts",
          points = {},
        },
      },
      markers = {},
      turnIns = {},
    }
    local game = {
      C_QuestLog = {
        GetNumQuestLogEntries = function() return 0 end,
        GetInfo = function() return nil end,
        GetAllCompletedQuestIDs = function() return {} end,
      },
      UnitFactionGroup = function() return "Alliance" end,
      UnitLevel = function() return 20 end,
      UnitXP = function() return 0 end,
      UnitXPMax = function() return ToDo.QuestXPProjection.XPToNextLevel(20) end,
      GetMaxPlayerLevel = function() return 60 end,
    }
    local loader = { ImportModule = function() end }
    local oldAvailableQuest = ToDo.AvailableQuest
    ToDo.AvailableQuest = {
      CaptureProjection = function() return nil, nil, { available = {} } end,
    }
    ToDo.QuestAvailability.FromPorts = function() return provider end
    ToDo.GoalQuestDiscovery = {
      IdentityMasks = function(state)
        state.classMask, state.raceMask = 1, 1
        return true
      end,
    }
    ToDo.QuestieSources.QuestXPReward = function(questID)
      Harness.assertEqual(777, questID)
      return 1000, 20
    end
    ToDo.QuestieSources.MobExperienceInfo = function(npcIDs, itemID)
      if itemID == 9001 then
        Harness.assertEqual(2, #npcIDs)
        return {
          { npcID = 7001, minLevel = 20, maxLevel = 20, dropRatePercent = 25 },
          { npcID = 7002, minLevel = 20, maxLevel = 20, dropRatePercent = 50 },
        }
      elseif #npcIDs == 1 then
        Harness.assertEqual(7001, npcIDs[1])
        return { { npcID = 7001, minLevel = 20, maxLevel = 20 } }
      end
      error("unexpected mob objective source")
    end
    catalog.GetQuestObjectiveData = function(questID)
      Harness.assertEqual(777, questID)
      return {
        { Type = "monster", Id = 7001 },
        { Type = "item", Id = 9001 },
      }
    end
    catalog.GetQuestTaskData = function(questID)
      Harness.assertEqual(777, questID)
      return plan
    end
    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("questie", loader)
    ToDo.Ports.Set("questieDB", questDB)
    ToDo.Ports.Set("mapwise", {
      QuestTargets = {
        Plan = function(_, questID)
          Harness.assertEqual(777, questID)
          return plan
        end,
      },
    })

    local rows, warning = ToDo.TaskExplorer.GetSnapshot("quests")
    Harness.assertNil(warning)
    Harness.assertEqual(1, #rows)
    local details = ToDo.TaskExplorer.GetQuestBreakdown(777)
    Harness.assertEqual("1000 XP (+1740 XP)", rows[1].xpText)
    Harness.assertEqual("8*145 XP", details[2].xpText)
    Harness.assertEqual("~4*145 XP", details[3].xpText)
    local activeDetails = ToDo.TaskExplorer.GetQuestBreakdown(
      777, {
        { numFulfilled = 2, numRequired = 8 },
        { numFulfilled = 0, numRequired = 2 },
      })
    Harness.assertEqual("6*145 XP", activeDetails[2].xpText)
    Harness.assertEqual("~4*145 XP", activeDetails[3].xpText)

    ToDo.QuestAvailability.FromPorts = oldFromPorts
    ToDo.GoalQuestDiscovery = oldIdentityMasks
    ToDo.QuestieSources.QuestXPReward = oldQuestXPReward
    ToDo.QuestieSources.MobExperienceInfo = oldMobExperienceInfo
    ToDo.AvailableQuest = oldAvailableQuest
    catalog.GetQuestObjectiveData = oldObjectiveData
    catalog.GetQuestTaskData = oldTaskData
    ToDo.Ports.Reset()
  end)

  Harness.test("Task Explorer builds pickup, objective, and end quest locations", function()
    local start = {
      id = "n10",
      name = "Quest giver",
      positions = { { zone = 100, x = 0.2, y = 0.3 } },
      questRole = "start",
    }
    local rows, warning = ToDo.TaskExplorer.BuildQuestBreakdown({
      markers = { start },
      starts = { start },
      goals = {
        {
          label = "Collect wolf pelts",
          points = {
            { zone = 101, x = 0.4, y = 0.5 },
            { zone = 102, x = 0.6, y = 0.7 },
          },
        },
        { label = "Speak to the scout", points = {} },
      },
      turnIns = {
        {
          id = "n20",
          name = "Quest recipient",
          positions = { { zone = 103, x = 0.8, y = 0.9 } },
        },
      },
    })

    Harness.assertNil(warning)
    Harness.assertEqual(4, #rows)
    Harness.assertEqual("Pickup", rows[1].section)
    Harness.assertEqual(100, rows[1].point.mapID)
    Harness.assertEqual("Objective", rows[2].section)
    Harness.assertEqual(2, rows[2].pointCount)
    Harness.assertEqual(101, rows[2].point.mapID)
    Harness.assertEqual("Objective", rows[3].section)
    Harness.assertEqual(101, rows[3].point.mapID)
    Harness.assertStringContains(rows[3].label, "approximate")
    Harness.assertTrue(rows[3].showMapButton,
      "every objective row has a Map action, including unresolved objectives")
    Harness.assertEqual("End", rows[4].section)
    Harness.assertEqual(103, rows[4].point.mapID)
  end)

  Harness.test("Task Explorer resolves objective map actions through Questie sources", function()
    local catalog = ToDo.MasterDataCatalog
    local oldObjectiveData = catalog.GetQuestObjectiveData
    local oldTaskData = catalog.GetQuestTaskData
    local oldQuestXPReward = ToDo.QuestieSources.QuestXPReward
    local oldQuestMobObjectives = ToDo.QuestieSources.QuestMobObjectives
    local oldTrackerPoints = ToDo.QuestieSources.TrackerObjectivePoints
    local oldExtraPoints = ToDo.QuestieSources.QuestExtraObjectivePoints
    local oldFromClient = ToDo.QuestXPProjection.FromClient
    local plan = {
      goals = {
        { kind = "npc", id = 7001, label = "Cull the wolves", points = {} },
        { kind = "reputation", id = 77, label = "Earn reputation", points = {} },
        { kind = "event", id = 99, label = "Complete the ceremony", points = {} },
      },
    }

    catalog.GetQuestTaskData = function(questID)
      Harness.assertEqual(777, questID)
      return plan
    end
    catalog.GetQuestObjectiveData = function(questID)
      Harness.assertEqual(777, questID)
      return {
        { Type = "monster", Id = 7001 },
        { Type = "reputation", Id = 77 },
        { Type = "event", Id = 99 },
      }
    end
    ToDo.QuestieSources.QuestXPReward = function() return 0, 20 end
    ToDo.QuestieSources.QuestMobObjectives = function() return {} end
    ToDo.QuestieSources.TrackerObjectivePoints = function(_, questID, index)
      Harness.assertEqual(777, questID)
      if index == 1 then
        return { { mapID = 101, x = 0.25, y = 0.35 } }
      end
      return {}, "Questie tracker has no coordinates."
    end
    ToDo.QuestieSources.QuestExtraObjectivePoints = function(questID, label)
      Harness.assertEqual(777, questID)
      if label == "Earn reputation" then
        return { { mapID = 102, x = 0.45, y = 0.55 } }
      end
      return {}, "Questie extra objectives have no coordinates."
    end
    ToDo.QuestXPProjection.FromClient = function()
      return nil, "XP projection is not needed for this test."
    end

    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", {})
    ToDo.Ports.Set("mapwise", {
      QuestTargets = {
        Plan = function(_, questID)
          Harness.assertEqual(777, questID)
          return plan
        end,
      },
    })
    local rows, warning = ToDo.TaskExplorer.GetQuestBreakdown(777)

    catalog.GetQuestObjectiveData = oldObjectiveData
    ToDo.QuestieSources.QuestXPReward = oldQuestXPReward
    ToDo.QuestieSources.QuestMobObjectives = oldQuestMobObjectives
    ToDo.QuestieSources.TrackerObjectivePoints = oldTrackerPoints
    ToDo.QuestieSources.QuestExtraObjectivePoints = oldExtraPoints
    ToDo.QuestXPProjection.FromClient = oldFromClient
    ToDo.Ports.Reset()
    catalog.GetQuestTaskData = oldTaskData

    Harness.assertNil(warning)
    Harness.assertEqual(5, #rows)
    Harness.assertEqual(101, rows[2].point.mapID, "tracker objective coordinates")
    Harness.assertEqual(102, rows[3].point.mapID, "extra-objective fallback coordinates")
    Harness.assertEqual(101, rows[4].point.mapID)
    Harness.assertStringContains(rows[4].label, "approximate")
    Harness.assertTrue(rows[4].showMapButton)
    Harness.assertNil(rows[4].mapReason)
  end)

  Harness.test("Task Explorer omits the objective row when a quest has no objectives", function()
    local rows, warning = ToDo.TaskExplorer.BuildQuestBreakdown({})

    Harness.assertNil(warning)
    Harness.assertEqual(2, #rows)
    Harness.assertEqual("Pickup", rows[1].section)
    Harness.assertStringContains(rows[1].label, "No pickup")
    Harness.assertEqual("End", rows[2].section)
    Harness.assertStringContains(rows[2].label, "No end")
  end)

  Harness.test("Task Explorer reads quest pickup locations from the shared catalog", function()
    local catalog = ToDo.MasterDataCatalog
    local oldTaskData = catalog.GetQuestTaskData
    local plan = {
      starts = {
        {
          id = "npc:50",
          name = "Forest wolf",
          positions = { { zone = 104, x = 0.3, y = 0.4 } },
        },
      },
      goals = {},
      turnIns = {},
    }

    ToDo.Ports.Reset()
    catalog.GetQuestTaskData = function(questID)
      Harness.assertEqual(777, questID)
      return plan
    end
    local rows, warning = ToDo.TaskExplorer.GetQuestBreakdown(777)

    Harness.assertNil(warning)
    Harness.assertEqual("Pickup", rows[1].section)
    Harness.assertStringContains(rows[1].label, "Forest wolf")
    Harness.assertEqual(104, rows[1].point.mapID)
    Harness.assertEqual(1, #plan.starts)
    catalog.GetQuestTaskData = oldTaskData
    ToDo.Ports.Reset()
  end)

  Harness.test("Task Explorer lists only class-skill tasks", function()
    local previousClassSkillTaskCatalog = ToDo.ClassSkillTaskCatalog
    ToDo.ClassSkillTaskCatalog = {
      GetCurrentTasks = function()
        return {
          {
            questTitle = "Learn Frostbolt (Rank 1)",
            objectiveText = "Train at a class trainer",
            details = { "Available at level 10." },
          },
        }
      end,
    }
    local game = {}

    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", game)
    local rows, warning = ToDo.TaskExplorer.GetSnapshot("skills")
    ToDo.ClassSkillTaskCatalog = previousClassSkillTaskCatalog
    local found = {}
    for _, row in ipairs(rows) do found[row.skill] = row end

    Harness.assertEqual(1, #rows)
    Harness.assertEqual("Class trainer", found["Learn Frostbolt (Rank 1)"].source)
    Harness.assertStringContains(found["Learn Frostbolt (Rank 1)"].masterData,
      "Available at level 10.")
    Harness.assertNil(warning)
  end)

  Harness.test("gameplay state changes check projected quest coverage without rebuilding", function()
    local projectionToDo = {}
    for _, fileName in ipairs({
      "IntegrationPorts.lua",
      "ActionState.lua",
      "QuestSelection.lua",
      "RouteEventPolicy.lua",
      "RouteBuildLifecycle.lua",
      "RouteRefreshCoordinator.lua",
      "QuestieSources.lua",
      "RouteActionConfirmation.lua",
    }) do
      loadAddonChunk(fileName, projectionToDo)
    end
    local game = fixtures.FakeWoWClient.new()
    game.SlashCmdList = {}
    projectionToDo.Ports.Reset()
    projectionToDo.Ports.Set("wow", game)
    loadAddonChunk("FlowUpPlanner.lua", projectionToDo)

    local projection = projectionToDo.AvailableQuest.projection
    projection.state = {
      level = 20,
      skills = {},
      position = { mapID = 1, x = 0.1, y = 0.1, zone = "Start" },
    }
    projection.availability = { available = {} }
    projection.provider = {
      Evaluate = function(_, state)
        local available = {}
        if state.level >= 21 then available[9001] = true end
        if state.skills[185] then available[9002] = true end
        if state.position.mapID == 2 then available[9003] = true end
        return { available = available }
      end,
    }
    local reports = {}
    local collectionCalls, appendCalls = 0, 0
    projectionToDo.AvailableQuest.CollectStops = function()
      collectionCalls = collectionCalls + 1
      return {}
    end
    projectionToDo.RouteActionIntegration.AppendUnplannedQuestTasks = function()
      appendCalls = appendCalls + 1
      return {}, {}
    end
    projectionToDo.RouteActionIntegration.ReportUnplannedEventTask = function(
        _, eventName, taskIdentity)
      reports[#reports + 1] = { event = eventName, task = taskIdentity }
    end

    Harness.assertTrue(
      projectionToDo.RouteActionIntegration.ReconcileAvailableQuestCoverage(
        "PLAYER_LEVEL_UP", { { type = "levelUp", level = 21 } }))
    Harness.assertEqual(21, projection.state.level)
    Harness.assertEqual("available quest #9001", reports[1].task)

    Harness.assertTrue(
      projectionToDo.RouteActionIntegration.ReconcileAvailableQuestCoverage(
        "SKILL_LINES_CHANGED", {
          {
            type = "train",
            skillID = 185,
            professionSkillLine = 185,
            profession = "Cooking",
            value = 1,
            maxValue = 75,
          },
        }))
    Harness.assertEqual(1, projection.state.skills[185].value)
    Harness.assertEqual("available quest #9002", reports[2].task)

    Harness.assertTrue(
      projectionToDo.RouteActionIntegration.ReconcileAvailableQuestCoverage(
        "ZONE_CHANGED_NEW_AREA", {
          { type = "move", position = { mapID = 2, x = 0.5, y = 0.5, zone = "Next" } },
        }))
    Harness.assertEqual(2, projection.state.position.mapID)
    Harness.assertEqual("available quest #9003", reports[3].task)
    Harness.assertEqual(0, collectionCalls,
      "player-state changes must not recollect available-quest sources")
    Harness.assertEqual(0, appendCalls,
      "newly eligible quests must not be appended automatically")
  end)

  Harness.test("Task Explorer lists only paths captured at flight masters", function()
    local flightToDo = {}
    for _, fileName in ipairs({
      "IntegrationPorts.lua",
      "ActionState.lua",
      "QuestSelection.lua",
      "RouteEventPolicy.lua",
      "RouteBuildLifecycle.lua",
      "RouteRefreshCoordinator.lua",
      "QuestieSources.lua",
      "RouteActionConfirmation.lua",
    }) do
      loadAddonChunk(fileName, flightToDo)
    end
    local game = fixtures.FakeWoWClient.new()
    flightToDo.Ports.Set("wow", game)
    flightToDo.Ports.Set("mapwise", {})
    loadAddonChunk("FlowUpPlanner.lua", flightToDo)

    local savedProfile = {
      nodes = {
        ["10"] = { status = "discovered", source = "taxiMap", at = 123 },
        ["11"] = { status = "notDiscovered", source = "taxiMap", at = 124 },
      },
      continents = {
        ["100"] = {
          masters = {
            ["10"] = {
              states = { ["10"] = 0, ["11"] = 2 },
              nodes = {
                ["10"] = { name = "MapWise node", faction = 2 },
                ["11"] = { name = "Captured-only node", faction = 2 },
              },
            },
          },
        },
      },
    }
    local rows, snapshotError = flightToDo.FlightPathKnowledge.BuildSnapshot(savedProfile, {
      nodes = {
        [10] = { n = "MapWise node", z = "Zone A" },
        [12] = { n = "zzOLDBolder", z = "Old Zone" },
      },
      taxiNodes = {
        {
          nodeID = 12,
          name = "zzOLDBolder",
        },
      },
    })

    Harness.assertNil(snapshotError)
    Harness.assertEqual(2, #rows)
    local byID = {}
    for _, row in ipairs(rows) do byID[row.id] = row end
    Harness.assertEqual("MapWise node", byID[10].location)
    Harness.assertEqual("Captured-only node", byID[11].location)
    Harness.assertEqual("discovered", byID[10].status)
    Harness.assertEqual("notDiscovered", byID[11].status)
    Harness.assertNil(byID[12], "global taxi/map catalogs must not add rows")
  end)

  Harness.test("Task Explorer API probes log map ancestry, children, and taxi rows", function()
    local probeToDo = {}
    loadAddonChunk("IntegrationPorts.lua", probeToDo)
    loadAddonChunk("MasterDataCatalog.lua", probeToDo)
    loadAddonChunk("TaskExplorer.lua", probeToDo)
    local game = fixtures.FakeWoWClient.new()
    game.position.mapID = 300
    game.C_Map.GetBestMapForUnit = function(unit)
      return unit == "player" and 300 or nil
    end
    game.C_Map.GetMapInfo = function(mapID)
      local parentMapID = mapID == 300 and 30 or mapID == 30 and 3 or 0
      return {
        mapID = mapID,
        name = "Map " .. tostring(mapID),
        mapType = mapID == 3 and 0 or 3,
        parentMapID = parentMapID,
      }
    end
    game.C_Map.GetMapChildrenInfo = function(mapID)
      if mapID == 3 then return { { mapID = 30, name = "Map 30" } } end
      if mapID == 300 then return { { mapID = 301, name = "Map 301" } } end
      return {}
    end
    game.C_TaxiMap = {
      GetTaxiNodesForMap = function(mapID)
        if mapID == 300 then
          return {
            {
              nodeID = 88,
              name = "Probe flight master",
              isUndiscovered = false,
              faction = "A",
              position = { x = 0.12, y = 0.34 },
              atlasName = "TaxiNodeAlliance",
            },
          }
        end
        return {}
      end,
    }
    probeToDo.Ports.Set("wow", game)
    local logRows = {}
    probeToDo.LogDiagnostic = function(source, message)
      logRows[#logRows + 1] = { source = source, message = message }
      return true
    end

    local chainOK, chain = probeToDo.TaskExplorer.ProbeMapHierarchy()
    local childrenOK = probeToDo.TaskExplorer.ProbeMapChildren()
    local taxiOK = probeToDo.TaskExplorer.ProbeTaxiNodes()

    Harness.assertTrue(chainOK)
    Harness.assertEqual(3, chain.rootMapID)
    Harness.assertTrue(childrenOK)
    Harness.assertTrue(taxiOK)
    local messages = {}
    for _, row in ipairs(logRows) do
      messages[#messages + 1] = row.message
      Harness.assertEqual("Task Explorer API probe", row.source)
    end
    local text = table.concat(messages, "\n")
    Harness.assertStringContains(text, "C_Map.GetMapInfo depth=3 mapID=3")
    Harness.assertStringContains(text, "C_Map.GetMapChildrenInfo(3)")
    Harness.assertStringContains(text, "C_TaxiMap.GetTaxiNodesForMap(300)")
    Harness.assertStringContains(text, "Probe flight master")
    Harness.assertStringContains(text, "position=0.1200,0.3400")
  end)

  Harness.test("Task Explorer flight snapshot requires captured flight IDs", function()
    local flightToDo = {}
    for _, fileName in ipairs({
      "IntegrationPorts.lua",
      "QuestSelection.lua",
      "RouteEventPolicy.lua",
      "RouteBuildLifecycle.lua",
      "RouteRefreshCoordinator.lua",
      "QuestieSources.lua",
    }) do
      loadAddonChunk(fileName, flightToDo)
    end
    local game = fixtures.FakeWoWClient.new()
    local dropdownInitializers, activeDropdownInitialization, dropdownButtons = {}, nil, {}
    game.UIDropDownMenu_SetWidth = function() end
    game.UIDropDownMenu_SetSelectedValue = function(dropdown, value)
      dropdown.selectedValue = value
    end
    game.UIDropDownMenu_SetText = function(dropdown, text)
      dropdown:SetText(text)
    end
    game.UIDropDownMenu_Initialize = function(dropdown, initialize)
      dropdownInitializers[dropdown] = initialize
    end
    game.UIDropDownMenu_CreateInfo = function() return {} end
    game.UIDropDownMenu_AddButton = function(info)
      if activeDropdownInitialization then
        local buttons = dropdownButtons[activeDropdownInitialization] or {}
        dropdownButtons[activeDropdownInitialization] = buttons
        buttons[#buttons + 1] = info
      end
    end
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
      continents = {
        ["1414"] = {
          masters = {
            ["19"] = {
              states = { ["1"] = 0, ["2"] = "unknown", ["3"] = "unknown" },
              nodes = {
                ["1"] = { name = "Zul'Gurub" },
                ["2"] = {
                  name = "Ashenvale",
                  locations = {
                    { mapID = 1414, x = 0.25, y = 0.75 },
                  },
                },
                ["3"] = { name = "Darkshore" },
              },
            },
          },
        },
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
    Harness.assertEqual("unknown", rows[1].status)
    Harness.assertEqual("unknown", rows[1].storedStatus)
    Harness.assertEqual("Darkshore", rows[2].location)
    Harness.assertEqual("unknown", rows[2].status)
    Harness.assertEqual("unknown", rows[2].storedStatus)
    Harness.assertEqual("Unknown", rows[1].characterState)
    Harness.assertEqual("Flight path #2 | Ashenvale", rows[1].masterData)
    Harness.assertEqual("Zul'Gurub", rows[3].location)
    Harness.assertEqual(1, rows[3].id)
    Harness.assertEqual("discovered", rows[3].storedStatus)
    Harness.assertEqual(123, rows[3].at)

    local worldMap = {}
    function worldMap:Show() self.shown = true end
    function worldMap:IsShown() return self.shown == true end
    function worldMap:GetMapID() return self.mapID end
    function worldMap:SetMapID(mapID) self.mapID = mapID end
    flightToDo.Ports.Set("mapwise", {
      RoutePlanner = {
        Data = function()
          return {
            nodes = {
              [2] = { n = "Ashenvale", z = "Ashenvale" },
              [43] = { n = "Aerie Peak, The Hinterlands", z = "The Hinterlands" },
            },
          }
        end,
      },
      Data = {
        records = {
          {
            en = "Ashenvale",
            exactText = "ashenvale",
            services = { "flightmaster" },
            positions = { { zone = 1414, x = 0.25, y = 0.75 } },
          },
          {
            en = "Aerie Peak",
            exactText = "aeriepeak|aeriepeakthehinterlands",
            services = { "flightmaster" },
            positions = { { zone = 1425, x = 0.11, y = 0.46 } },
          },
        },
      },
    })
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
    Harness.assertFalse(opened)
    Harness.assertStringContains(mapWarning, "Taxi node was not captured")
    Harness.assertTrue(worldMap.shown)

    local questOpened, questMapWarning =
      flightToDo.TaskExplorer.ShowPointOnMap(1414, 0.4, 0.6)
    Harness.assertTrue(questOpened, questMapWarning)
    Harness.assertEqual(1414, game.userWaypoint.mapID)
    Harness.assertEqual(0.4, game.userWaypoint.x)
    Harness.assertEqual(0.6, game.userWaypoint.y)
    local badPoint, badPointWarning = flightToDo.TaskExplorer.ShowPointOnMap(1414, 2, 0.6)
    Harness.assertFalse(badPoint)
    Harness.assertStringContains(badPointWarning, "invalid map coordinates")

    local fallbackLocation, fallbackError =
      flightToDo.FlightPathKnowledge.FindMapLocation(43)
    Harness.assertNil(fallbackLocation)
    Harness.assertStringContains(fallbackError, "Taxi node was not captured")

    local taskExplorerWindow
    local createdFrames = {}
    local newFrame
    newFrame = function()
      local frame = { scripts = {}, width = 900, shown = false, anchors = {} }
      createdFrames[#createdFrames + 1] = frame
      function frame:SetScript(name, callback) self.scripts[name] = callback end
      function frame:SetText(text) self.text = text end
      function frame:SetTexture(texture) self.texture = texture end
      function frame:GetText() return self.text end
      function frame:SetChecked(checked) self.checked = checked end
      function frame:GetChecked() return self.checked end
      function frame:Disable() self.disabled = true end
      function frame:Enable() self.disabled = false end
      function frame:SetEnabled(enabled) self.disabled = not enabled end
      function frame:SetSize(width) self.width = width end
      function frame:SetWidth(width) self.width = width end
      function frame:SetHeight(height) self.height = height end
      function frame:SetJustifyH(justify) self.justifyH = justify end
      function frame:SetPoint(...) self.anchors[#self.anchors + 1] = { ... } end
      function frame:ClearAllPoints() self.anchors = {} end
      function frame:HookScript(name, callback) self.scripts[name] = callback end
      function frame:GetWidth() return self.width end
      function frame:GetVerticalScroll() return self.scroll or 0 end
      function frame:GetVerticalScrollRange() return self.scrollRange end
      function frame:SetVerticalScroll(value)
        self.scroll = value
        if self.scripts.OnVerticalScroll then self.scripts.OnVerticalScroll(self, value) end
      end
      function frame:IsShown() return self.shown end
      function frame:Show() self.shown = true end
      function frame:Hide() self.shown = false end
      function frame:SetShown(shown) self.shown = shown end
      function frame:CreateFontString() return newFrame() end
      function frame:CreateTexture() return newFrame() end
      function frame:GetFontString() return newFrame() end
      return setmetatable(frame, {
        __index = function(_, key)
          if key == "routeButton" or key == "mapButton"
            or key == "abandonQuestButton" or key == "detailLabel"
            or key == "detailXP" or key == "questMapButton" then
            return nil
          end
          return function() end
        end,
      })
    end
    game.UIParent = newFrame()
    game.CreateFrame = function(_, name)
      local frame = newFrame()
      if name == "ToDoTrackerTaskExplorer" then taskExplorerWindow = frame end
      return frame
    end
    local oldBeginBuildPlannerInputSnapshot =
      flightToDo.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldGetTargetGoalOptions =
      flightToDo.RouteAnalysis.GetTargetGoalOptions
    local oldSetPlanTarget = flightToDo.RouteAnalysis.SetPlanTarget
    local oldSetPlanningHorizonLevels =
      flightToDo.RouteAnalysis.SetPlanningHorizonLevels
    local oldSetApplyQuestFiltersToQuestLog =
      flightToDo.RouteAnalysis.SetApplyQuestFiltersToQuestLog
    local oldSetRouteQuestItemSources =
      flightToDo.RouteAnalysis.SetRouteQuestItemSources
    local oldSetAutoOptimize = flightToDo.RouteAnalysis.SetAutoOptimize
    local oldGoalFilters = flightToDo.GoalFilters
    local oldLoadTaskList = flightToDo.LoadTaskList
    local oldTaskListMode, oldTaskListPathActive =
      flightToDo._taskListMode, flightToDo._taskListPathActive
    local filterState = { quests = false }
    local taskLoadCount = 0
    local targetOptions = {
      planTarget = { mode = flightToDo.PlanTarget.ALL_TASKS, level = 60 },
      routeQuestItemSources = {
        auctionHouse = true, farming = true, crafting = true, vendor = true,
      },
      constraints = {
        planningHorizonLevels = 4,
        applyQuestFiltersToQuestLog = false,
      },
    }
    flightToDo.RouteAnalysis.GetTargetGoalOptions = function()
      return targetOptions
    end
    flightToDo.RouteAnalysis.SetPlanTarget = function(mode, level)
      targetOptions.planTarget = { mode = mode, level = tonumber(level) or 60 }
      return true
    end
    flightToDo.RouteAnalysis.SetPlanningHorizonLevels = function(value)
      targetOptions.constraints.planningHorizonLevels = tonumber(value)
      return true
    end
    flightToDo.RouteAnalysis.SetApplyQuestFiltersToQuestLog = function(value)
      targetOptions.constraints.applyQuestFiltersToQuestLog = value
      return true
    end
    flightToDo.RouteAnalysis.SetRouteQuestItemSources = function(value)
      targetOptions.routeQuestItemSources = value
      return true
    end
    flightToDo.RouteAnalysis.SetAutoOptimize = function(enabled)
      targetOptions.autoOptimize = enabled
      return true
    end
    flightToDo.GoalFilters = {
      GetExplorerOptions = function(tabID)
        return tabID == "quests" and {
          { id = "quests", label = "Quest objectives" },
        } or {}
      end,
      IsEnabled = function(id) return filterState[id] == true end,
      SetEnabled = function(id, enabled)
        filterState[id] = enabled
        return true
      end,
    }
    local loadedSettings = {
      planTarget = { mode = flightToDo.PlanTarget.ALL_TASKS, level = 60 },
      constraints = { planningHorizonLevels = 4 },
      flightPathKnowledge = { character = { dataVersion = 2, nodes = {} } },
      flightPathLog = { "captured a flight path" },
      routeBuildLog = { "route build entry" },
      routeDisplays = { blizzardWaypoint = true },
      window = { x = 1, y = 2 },
      settingsWindow = { x = 3, y = 4 },
      launcher = { left = 5, bottom = 6 },
    }
    local currentSettings = {
      planTarget = { mode = flightToDo.PlanTarget.ALL_TASKS, level = 60 },
      constraints = { planningHorizonLevels = 4 },
    }
    Harness.assertTrue(flightToDo.RoutePlannerInputSnapshot.MatchesSettings(
      { settings = loadedSettings }, currentSettings),
      "per-character flight data, diagnostics and window positions do not invalidate planner settings")
    currentSettings.constraints.planningHorizonLevels = 5
    Harness.assertFalse(flightToDo.RoutePlannerInputSnapshot.MatchesSettings(
      { settings = loadedSettings }, currentSettings),
      "a changed planning horizon still invalidates prepared planner inputs")
    local loadedPlannerSnapshot
    local completePlannerInputLoad
    local failPlannerInputLoad
    flightToDo.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(onProgress, onComplete)
      taskLoadCount = taskLoadCount + 1
      loadedPlannerSnapshot = {
        tasks = {
          {
            routeKey = "quest-objective:9001:1",
            kind = "objective",
            questTitle = "Prepared quest",
            objectiveText = "Defeat the target",
            questID = 9001,
            questLevel = 10,
            objectiveCurrent = 2,
            objectiveRequired = 5,
            requiredStopKeys = { "dungeon-entry:9001" },
            details = { "Quest objective location resolved" },
            points = {
              {
                c = 0,
                x = 100,
                y = 200,
                zone = "1434",
                mx = 0.25,
                my = 0.75,
                n = "Raven Hill Graveyard",
                locationEntityType = "enemy",
              },
            },
          },
          {
            routeKey = "quest-objective:9002:1",
            kind = "objective",
            questTitle = "Unlocated quest",
            objectiveText = "Find its location",
            questID = 9002,
            points = {},
          },
          {
            routeKey = "available-quest:8102",
            kind = "availableQuest",
            questID = 8102,
            questTitle = "The Traveler's Handbook",
            objectiveText = "Accept this quest",
            points = {
              {
                c = 0,
                x = 120,
                y = 220,
                zone = "1434",
                mx = 0.3,
                my = 0.7,
                n = "Librarian",
              },
            },
          },
          {
            routeKey = "turnin:8102",
            kind = "turnin",
            questID = 8102,
            questTitle = "The Traveler's Handbook",
            objectiveText = "Turn in this quest",
            points = {
              {
                c = 0,
                x = 120,
                y = 220,
                zone = "1434",
                mx = 0.3,
                my = 0.7,
                n = "Librarian",
              },
            },
          },
        },
        conditionalTasks = {
          {
            routeKey = "future-objective:9001:2",
            kind = "objective",
            questTitle = "Prepared quest",
            objectiveText = "Complete the unlocked stage",
            questID = 9001,
            conditionalAvailabilityQuestID = 9100,
            points = {},
          },
        },
        warnings = {},
      }
      completePlannerInputLoad = function()
        flightToDo.RoutePlannerInputSnapshot.Set(loadedPlannerSnapshot, false)
        onComplete(loadedPlannerSnapshot)
      end
      failPlannerInputLoad = function(reason)
        onComplete(nil, reason)
      end
      return true, {}
    end
    local staleReason = "Available quest #9001 was not in the planned route."
    Harness.assertTrue(flightToDo.RouteStaleness.Mark(staleReason))
    Harness.assertFalse(flightToDo.RouteStaleness.Mark("A later reason"))
    flightToDo.TaskExplorer.SelectTab("quests")
    flightToDo.TaskExplorer.Open()
    Harness.assertTrue(taskExplorerWindow and taskExplorerWindow.shown,
      "Task Explorer opens before the map action")
    Harness.assertEqual(0, taskLoadCount, "opening Task Explorer does not load planner tasks")
    Harness.assertEqual("Load tasks", taskExplorerWindow.refreshButton.text)
    Harness.assertNil(taskExplorerWindow.tabs.abandon,
      "abandon recommendations no longer occupy a Settings tab control")
    Harness.assertFalse(taskExplorerWindow.allTasksRadio.shown,
      "route goals are not shown on the Quests tab")
    taskExplorerWindow.tabs.route.scripts.OnClick()
    taskExplorerWindow.reachLevelRadio.scripts.OnClick()
    Harness.assertEqual(flightToDo.PlanTarget.REACH_LEVEL,
      targetOptions.planTarget.mode)
    taskExplorerWindow.allTasksRadio.scripts.OnClick()
    Harness.assertEqual(flightToDo.PlanTarget.ALL_TASKS,
      targetOptions.planTarget.mode)
    Harness.assertEqual(0, taskLoadCount,
      "changing the route goal reuses the loaded task pool")
    taskExplorerWindow.tabs.quests.scripts.OnClick()
    Harness.assertTrue(taskExplorerWindow.filterPanel.shown,
      "source filters remain editable on the Quests tab")
    taskExplorerWindow.refreshButton.scripts.OnClick()
    Harness.assertEqual(1, taskLoadCount, "the Load tasks button builds one planner snapshot")
    Harness.assertEqual("Loading...", taskExplorerWindow.refreshButton.text)
    Harness.assertFalse(taskExplorerWindow.buildRouteButton.shown,
      "route builds start from the Task List Path ordering, not this window")
    Harness.assertStringContains(taskExplorerWindow.status.text, "Preparing planner inputs")
    local originalDiagnostic = flightToDo.LogDiagnostic
    local loadDiagnostics = {}
    flightToDo.LogDiagnostic = function(source, message)
      loadDiagnostics[#loadDiagnostics + 1] = { source = source, message = message }
      return true
    end
    local detailedLoadError = "Quest provider initialization failed: "
      .. string.rep("provider detail ", 25)
    failPlannerInputLoad(detailedLoadError)
    Harness.assertEqual("Could not load planner tasks. See /todotracker log.",
      taskExplorerWindow.status.text)
    Harness.assertEqual(taskExplorerWindow.status.text, taskExplorerWindow.empty.text)
    Harness.assertEqual("Task Explorer load error", loadDiagnostics[1].source)
    Harness.assertEqual(detailedLoadError, loadDiagnostics[1].message)
    Harness.assertNil(taskExplorerWindow.status.text:find("provider detail", 1, true))
    flightToDo.LogDiagnostic = originalDiagnostic
    taskExplorerWindow.refreshButton.scripts.OnClick()
    Harness.assertEqual(2, taskLoadCount, "retry starts a fresh planner snapshot")
    completePlannerInputLoad()
    Harness.assertEqual("Reload tasks", taskExplorerWindow.refreshButton.text)
    Harness.assertNil(taskExplorerWindow.status.text:find("planner tasks", 1, true),
      "the Quests tab omits the loaded-task summary")
    Harness.assertNil(taskExplorerWindow.status.text:find("refreshed", 1, true),
      "the Quests tab omits the refresh timestamp")
    Harness.assertFalse(taskExplorerWindow.columnHeader.shown,
      "the Quests tab does not display the planner task table")
    Harness.assertFalse(taskExplorerWindow.scroll.shown,
      "the Quests tab does not display the planner task table")
    Harness.assertFalse(taskExplorerWindow.questSearch.shown,
      "the Quests tab does not display task search")
    local preparedTaskWasRendered = false
    for _, created in ipairs(createdFrames) do
      if created.text == "Prepared quest: Defeat the target" then
        preparedTaskWasRendered = true
        break
      end
    end
    Harness.assertTrue(preparedTaskWasRendered, "planner-ready task is shown in Task Explorer")
    local previousSources = flightToDo.QuestieSources
    flightToDo.QuestieSources = {
      QuestStarterPoints = function(_, id)
        if id == 9001 then
          return { { c = 0, x = 120, y = 200, locationEntityType = "npc",
            targetName = "Quest giver" } }
        end
        return {}
      end,
    }
    local recommendationSnapshot = {
      tasks = {
        loadedPlannerSnapshot.tasks[1],
        {
          kind = "objective",
          questID = 8102,
          questTitle = "The Traveler's Handbook",
          objectiveText = "Read the book",
          points = loadedPlannerSnapshot.tasks[4].points,
        },
      },
      planningContext = {
        allTasksTarget = true, settings = { nearbyTaskRadiusYards = 200 },
        goalState = { activeQuests = { [9001] = true, [8102] = true },
          questObjectives = { [9001] = { { current = 0, required = 5 } } } },
      },
    }
    local previousProjectAbandons = flightToDo.GoalQuestDiscovery.ProjectAbandons
    flightToDo.GoalQuestDiscovery.ProjectAbandons = function(snapshot, recommendations)
      return snapshot, recommendations, {}
    end
    flightToDo.RoutePlannerInputSnapshot.Set(recommendationSnapshot, false)
    Harness.assertTrue(flightToDo.TaskExplorer.UsePlannerInputSnapshot(recommendationSnapshot))
    local abandonTabSelected, abandonTabError =
      flightToDo.TaskExplorer.SelectTab("abandon")
    Harness.assertFalse(abandonTabSelected,
      "abandon recommendations open in their own window, not a Settings tab")
    Harness.assertStringContains(abandonTabError, "opens from the Task List")
    local abandonWindow = flightToDo.TaskExplorer.OpenAbandons()
    Harness.assertTrue(abandonWindow:IsShown())
    local recommendation
    for _, created in ipairs(createdFrames) do
      if created.shown and type(created.row) == "table"
        and created.row.abandonQuestID == 9001 then
        recommendation = created.row
      end
    end
    Harness.assertNotNil(recommendation,
      "the dedicated pane shows the pickup and logged objective")
    Harness.assertStringContains(recommendation.location,
      "objective for The Traveler's Handbook")
    flightToDo.TaskExplorer.SelectTab("flight")
    Harness.assertTrue(taskExplorerWindow.flightMap.shown,
      "the Flight tab displays the continent map")
    Harness.assertEqual("Kalimdor", taskExplorerWindow.flightContinents[1].title.text)
    Harness.assertEqual("Eastern Kingdoms", taskExplorerWindow.flightContinents[2].title.text)
    Harness.assertTrue(taskExplorerWindow.flightContinents[1].question.shown,
      "an unobserved continent displays a question mark")
    Harness.assertTrue(taskExplorerWindow.flightContinents[2].question.shown,
      "both unobserved continents display a question mark")
    game.C_Map = game.C_Map or {}
    game.C_Map.GetMapInfo = function(mapID)
      return ({
        [1463] = { name = "Eastern Kingdoms" },
        [1464] = { name = "Kalimdor" },
        [1414] = { name = "Kalimdor" },
        [1415] = { name = "Eastern Kingdoms" },
      })[mapID]
    end
    game.Enum.FlightPathFaction = { Neutral = 0, Horde = 1, Alliance = 2 }
    local oldGetFlightSnapshot = flightToDo.FlightPathKnowledge.GetSnapshot
    local oldGetFlightProfile = flightToDo.FlightPathKnowledge.GetProfile
    flightToDo.FlightPathKnowledge.GetProfile = function()
      return {
        continents = {
          ["1463"] = { masters = { ["20"] = {} } },
          ["1464"] = { masters = { ["21"] = {} } },
        },
      }
    end
    flightToDo.FlightPathKnowledge.GetSnapshot = function()
      return {
        {
          id = 2001, continentID = 1464, name = "Kalimdor Master",
          status = "discovered", faction = 2,
          locations = { { mapID = 1464, x = 0.2, y = 0.3 } },
        },
        {
          id = 2002, continentID = 1463, name = "Eastern Master",
          status = "notDiscovered", faction = 2,
          locations = { { mapID = 1463, x = 0.7, y = 0.6 } },
        },
        {
          id = 2003, continentID = 1464, name = "Horde Master",
          status = "discovered", faction = 1,
          locations = { { mapID = 1464, x = 0.4, y = 0.5 } },
        },
        {
          id = 2004, continentID = 1464, name = "zzOLDKalimdor Master",
          status = "notDiscovered", faction = 2,
          locations = { { mapID = 1464, x = 0.2, y = 0.3 } },
        },
      }
    end
    flightToDo.TaskExplorer.SelectTab("flight")
    Harness.assertFalse(taskExplorerWindow.flightContinents[1].question.shown,
      "the live Eastern Kingdoms map ID is resolved from the client")
    Harness.assertFalse(taskExplorerWindow.flightContinents[2].question.shown,
      "the live Kalimdor map ID is resolved from the client")
    Harness.assertEqual(
      "Interface\\RAIDFRAME\\ReadyCheck-Ready",
      taskExplorerWindow.flightContinents[1].markers[1].iconTexture.texture)
    Harness.assertEqual("!", taskExplorerWindow.flightContinents[2].markers[1].icon.text)
    local secondMarker = taskExplorerWindow.flightContinents[1].markers[2]
    Harness.assertTrue(not secondMarker or not secondMarker.shown,
      "opposing-faction and duplicate flight masters are hidden")
    flightToDo.FlightPathKnowledge.GetSnapshot = oldGetFlightSnapshot
    flightToDo.FlightPathKnowledge.GetProfile = oldGetFlightProfile
    Harness.assertFalse(taskExplorerWindow.filterPanel.shown,
      "the Flight tab does not display task-source filters")
    Harness.assertFalse(taskExplorerWindow.scroll.shown,
      "the Flight tab does not display the planner task table")
    taskExplorerWindow.questSearch:SetText("hidden search")
    taskExplorerWindow.questSearch.scripts.OnTextChanged(taskExplorerWindow.questSearch)
    taskExplorerWindow.scroll.scrollRange = 28
    flightToDo.TaskExplorer.SelectTab("skills")
    abandonWindow = flightToDo.TaskExplorer.OpenAbandons()
    Harness.assertEqual("hidden search", taskExplorerWindow.questSearch:GetText(),
      "opening the pane does not discard the quest search")
    Harness.assertEqual("skills", flightToDo.TaskExplorer.GetActiveSettingsTab(),
      "opening the popout does not change the Settings tab")
    taskExplorerWindow.scroll.scrollRange = nil
    local jumpRecommendation
    for _, created in ipairs(createdFrames) do
      if created.shown and type(created.row) == "table"
        and created.row.abandonQuestID == 9001 then
        jumpRecommendation = true
      end
    end
    Harness.assertTrue(jumpRecommendation,
      "the shortcut opens the dedicated pane even from another tab")
    game.quests[9001] = { title = "Prepared quest" }
    game.quests[9002] = { title = "Another quest" }
    local selected, target, popupData, abandonCalls
    abandonCalls = 0
    game.C_QuestLog.SetSelectedQuest = function(id) selected = id end
    game.C_QuestLog.SetAbandonQuest = function() target = selected end
    game.C_QuestLog.GetAbandonQuest = function() return target end
    game.C_QuestLog.AbandonQuest = function()
      abandonCalls = abandonCalls + 1
      game.quests[target] = nil
    end
    game.StaticPopupDialogs = {}
    game.StaticPopup_Show = function(name, title, _, data)
      Harness.assertEqual("TODOTRACKER_ABANDON_QUEST", name)
      Harness.assertStringContains(title, "#9001")
      popupData = data
      return {}
    end
    local questButton
    for _, created in ipairs(createdFrames) do
      if created.shown and type(created.row) == "table" and created.row.abandonQuestID == 9001 then
        questButton = created.abandonQuestButton
        break
      end
    end
    Harness.assertNotNil(questButton, "each suggested quest has an Abandon button")
    Harness.assertTrue(questButton.shown)
    Harness.assertTrue(questButton.width >= 60, "the Abandon label has room to display")
    questButton.scripts.OnClick()
    Harness.assertNotNil(popupData, "the button opens confirmation")
    Harness.assertEqual(0, abandonCalls, "opening or cancelling the dialog cannot abandon")
    game.C_QuestLog.GetAbandonQuest = function() return 9002 end
    game.StaticPopupDialogs.TODOTRACKER_ABANDON_QUEST.OnAccept(nil, popupData)
    Harness.assertEqual(0, abandonCalls, "a mismatched game target is never abandoned")
    Harness.assertNotNil(game.quests[9002])
    game.C_QuestLog.GetAbandonQuest = function() return target end
    flightToDo.RoutePlannerInputSnapshot.staleReason = "Quest log changed."
    game.StaticPopupDialogs.TODOTRACKER_ABANDON_QUEST.OnAccept(nil, popupData)
    Harness.assertEqual(0, abandonCalls, "stale recommendations cannot be confirmed")
    flightToDo.RoutePlannerInputSnapshot.staleReason = nil
    game.StaticPopupDialogs.TODOTRACKER_ABANDON_QUEST.OnAccept(nil, popupData)
    Harness.assertEqual(1, abandonCalls)
    Harness.assertNil(game.quests[9001], "the confirmed quest is abandoned")
    Harness.assertNotNil(game.quests[9002], "other quests are untouched")
    popupData = nil
    questButton.scripts.OnClick()
    Harness.assertNil(popupData, "a missing live quest cannot open a confirmation")
    Harness.assertStringContains(taskExplorerWindow.status.text, "no longer in the quest log")
    game.quests[9001] = { title = "Prepared quest" }
    game.quests[9002] = nil
    local withRecommendations = abandonWindow.content.height
    flightToDo.RoutePlannerInputSnapshot.staleReason = "Quest log changed."
    flightToDo.TaskExplorer.UpdateRouteStatus()
    Harness.assertStringContains(abandonWindow.status.text, "Quest log changed.")
    Harness.assertTrue(abandonWindow.content.height < withRecommendations,
      "stale recommendations are removed until tasks are reloaded")
    flightToDo.RoutePlannerInputSnapshot.staleReason = nil
    recommendationSnapshot.planningContext.goalState.questObjectives[9001][1].current = 1
    Harness.assertTrue(flightToDo.TaskExplorer.UsePlannerInputSnapshot(recommendationSnapshot))
    abandonWindow = flightToDo.TaskExplorer.OpenAbandons()
    local noneShown
    for _, created in ipairs(createdFrames) do
      if created.shown and created.text == "No eligible nearby quests found." then noneShown = true end
    end
    Harness.assertTrue(noneShown, "an empty evaluation is explained in the recommendations")
    local previousRecommendations = flightToDo.TaskExplorer.ProjectRecommendedAbandons
    flightToDo.TaskExplorer.ProjectRecommendedAbandons = function()
      return nil, nil, "Quest starter locations are unavailable."
    end
    Harness.assertTrue(flightToDo.TaskExplorer.UsePlannerInputSnapshot(recommendationSnapshot))
    abandonWindow = flightToDo.TaskExplorer.OpenAbandons()
    local errorShown
    for _, created in ipairs(createdFrames) do
      if created.shown and created.text == "Quest starter locations are unavailable." then
        errorShown = true
      end
    end
    Harness.assertTrue(errorShown, "evaluation failures are visible in the recommendation section")
    flightToDo.TaskExplorer.ProjectRecommendedAbandons = previousRecommendations
    taskExplorerWindow.scroll:SetVerticalScroll(0)
    flightToDo.QuestieSources = previousSources
    flightToDo.GoalQuestDiscovery.ProjectAbandons = previousProjectAbandons
    flightToDo.TaskExplorer.SelectTab("quests")
    taskExplorerWindow.questSearch:SetText("")
    taskExplorerWindow.questSearch.scripts.OnTextChanged(taskExplorerWindow.questSearch)
    Harness.assertTrue(flightToDo.TaskExplorer.UsePlannerInputSnapshot(loadedPlannerSnapshot))
    local clickedTask
    local previousMenu = flightToDo.TaskContextMenu
    flightToDo.TaskContextMenu = {
      Open = function(owner, task, report)
        clickedTask = task
        Harness.assertEqual("function", type(report),
          "Settings reports blacklist results in the unified window")
      end,
    }
    local taskRow
    for _, created in ipairs(createdFrames) do
      if type(created.plannerTask) == "table"
        and created.plannerTask.routeKey == "quest-objective:9001:1" then
        taskRow = created
        break
      end
    end
    Harness.assertNotNil(taskRow, "prepared quest has a clickable task row")
    taskRow.scripts.OnMouseUp(taskRow, "RightButton")
    Harness.assertEqual(9001, clickedTask.questID)
    flightToDo.TaskContextMenu = previousMenu
    local shownValues = {}
    for _, created in ipairs(createdFrames) do
      if type(created.text) == "string" then shownValues[created.text] = true end
    end
    for _, expected in ipairs({
        "Location", "Progress", "Level", "Requires", "Notes",
        "2/5", "Quest 10", "dungeon-entry:9001",
        "Quest objective location resolved", "Enemy · Raven Hill Graveyard",
        "Conditional · quest #9100",
      }) do
      Harness.assertTrue(shownValues[expected], "Settings displays " .. expected)
    end
    local missingLocationIndex, locatedIndex
    for index, created in ipairs(createdFrames) do
      if created.text == "NO LOCATION" then missingLocationIndex = index end
      if created.text == "Enemy · Raven Hill Graveyard" then locatedIndex = index end
    end
    Harness.assertTrue(missingLocationIndex and locatedIndex
      and missingLocationIndex < locatedIndex,
      "tasks without a planner location are listed first")
    Harness.assertEqual("Enemy · Raven Hill Graveyard",
      flightToDo.RouteAnalysis.DescribeTaskLocation({
        kind = "objective",
        point = {
          c = 0,
          x = 100,
          y = 200,
          zone = "1434",
          mx = 0.25,
          my = 0.75,
          n = "Raven Hill Graveyard",
          locationEntityType = "enemy",
        },
      }), "the route tracker can use the same typed location label")
    Harness.assertEqual("Enemy · Raven Hill Graveyard [OneForAll]",
      flightToDo.RouteAnalysis.DescribeTaskLocation({
        kind = "objective",
        point = {
          c = 0,
          x = 100,
          y = 200,
          zone = "1434",
          mx = 0.25,
          my = 0.75,
          n = "Raven Hill Graveyard",
          locationEntityType = "enemy",
          locationSource = "OneForAll",
        },
      }), "the location label shows its provenance in brackets")
    local filterCheck
    for _, created in ipairs(createdFrames) do
      if created.filterID == "quests" then filterCheck = created; break end
    end
    Harness.assertTrue(filterCheck ~= nil, "quest source filter is available")
    filterCheck:SetChecked(true)
    filterCheck.scripts.OnClick(filterCheck)
    Harness.assertEqual(2, taskLoadCount,
      "changing a source filter marks the loaded tasks dirty instead of reloading")
    Harness.assertStringContains(taskExplorerWindow.status.text, "Reload tasks")
    taskExplorerWindow.refreshButton.scripts.OnClick()
    Harness.assertEqual(3, taskLoadCount, "Load tasks refreshes the changed options")
    completePlannerInputLoad()
    taskExplorerWindow.tabs.quests.scripts.OnClick()
    Harness.assertEqual(3, taskLoadCount, "tab changes reuse the loaded planner snapshot")
    taskExplorerWindow.questSearch:SetText("prepared")
    taskExplorerWindow.questSearch.scripts.OnTextChanged(taskExplorerWindow.questSearch)
    Harness.assertEqual(3, taskLoadCount, "searching filters the rendered snapshot")
    taskExplorerWindow.questSearch:SetText("8102")
    taskExplorerWindow.questSearch.scripts.OnTextChanged(taskExplorerWindow.questSearch)
    local questAcceptWasRendered, questTurnInWasRendered = false, false
    for _, created in ipairs(createdFrames) do
      if created.text == "Accept: The Traveler's Handbook" then
        questAcceptWasRendered = true
      elseif created.text == "Turn in: The Traveler's Handbook" then
        questTurnInWasRendered = true
      end
    end
    Harness.assertTrue(questAcceptWasRendered and questTurnInWasRendered,
      "ordinary quest IDs search accept and turn-in tasks")
    Harness.assertEqual("ROUTE OPTIONS", taskExplorerWindow.routingOptionsHeading.text)
    Harness.assertEqual("Flight", taskExplorerWindow.tabs.flight.text)
    Harness.assertEqual("Quests", taskExplorerWindow.tabs.quests.text)
    Harness.assertEqual("Skills", taskExplorerWindow.tabs.skills.text)
    Harness.assertEqual("Nav", taskExplorerWindow.tabs.nav.text)
    Harness.assertEqual("Route", taskExplorerWindow.tabs.route.text)
    Harness.assertEqual("General", taskExplorerWindow.tabs.general.text)
    Harness.assertEqual("Debug", taskExplorerWindow.tabs.debug.text)
    Harness.assertEqual("Settings", taskExplorerWindow.title.text)
    local function assertRouteGoalControlsShown(expectedShown, tabName)
      for _, control in ipairs({
          taskExplorerWindow.allTasksRadio,
          taskExplorerWindow.reachLevelRadio,
          taskExplorerWindow.targetLevelInput,
          taskExplorerWindow.targetDescription,
        }) do
        Harness.assertEqual(expectedShown, control.shown,
          "Route goal controls should match the Route tab on " .. tabName)
      end
      Harness.assertEqual(tabName == "Quests", taskExplorerWindow.editHint.shown,
        "task-input guidance should match the Quests tab on " .. tabName)
    end
    taskExplorerWindow.tabs.general.scripts.OnClick()
    assertRouteGoalControlsShown(false, "General")
    Harness.assertTrue(taskExplorerWindow.generalSettingsPanel.shown,
      "general preferences are available in the unified Settings window")
    Harness.assertEqual(-84, taskExplorerWindow.generalSettingsPanel.anchors[1][5],
      "general settings start directly below the tabs")
    local outerGeneralHeading = false
    for _, created in ipairs(createdFrames) do
      if created.text == "GENERAL SETTINGS" then outerGeneralHeading = true end
    end
    Harness.assertFalse(outerGeneralHeading,
      "the General page does not repeat its tab title")
    Harness.assertFalse(taskExplorerWindow.navSettingsPanel.shown)
    Harness.assertFalse(taskExplorerWindow.debugSettingsPanel.shown)
    Harness.assertFalse(taskExplorerWindow.horizonLabel.shown,
      "quest-specific controls are hidden on the General tab")
    taskExplorerWindow.tabs.nav.scripts.OnClick()
    assertRouteGoalControlsShown(false, "Nav")
    Harness.assertTrue(taskExplorerWindow.navSettingsPanel.shown,
      "navigation settings have their own tab")
    Harness.assertEqual("TOPLEFT", taskExplorerWindow.navSettingsPanel.anchors[1][1])
    Harness.assertEqual(taskExplorerWindow,
      taskExplorerWindow.navSettingsPanel.anchors[1][2])
    Harness.assertEqual(-84, taskExplorerWindow.navSettingsPanel.anchors[1][5],
      "the navigation section starts directly below the tabs")
    local outerNavigationHeading = false
    for _, created in ipairs(createdFrames) do
      if created.text == "NAVIGATION" then outerNavigationHeading = true end
    end
    Harness.assertFalse(outerNavigationHeading,
      "the navigation page has no duplicate outer title")
    Harness.assertFalse(taskExplorerWindow.generalSettingsPanel.shown)
    taskExplorerWindow.tabs.debug.scripts.OnClick()
    assertRouteGoalControlsShown(false, "Debug")
    Harness.assertTrue(taskExplorerWindow.debugSettingsPanel.shown,
      "debug settings have their own tab")
    Harness.assertEqual(-84, taskExplorerWindow.debugSettingsPanel.anchors[1][5],
      "debug settings start directly below the tabs")
    local outerDebugHeading = false
    for _, created in ipairs(createdFrames) do
      if created.text == "DEBUG" then outerDebugHeading = true end
    end
    Harness.assertFalse(outerDebugHeading,
      "the Debug page does not repeat its tab title")
    Harness.assertFalse(taskExplorerWindow.navSettingsPanel.shown)
    taskExplorerWindow.tabs.quests.scripts.OnClick()
    assertRouteGoalControlsShown(false, "Quests")
    Harness.assertTrue(taskExplorerWindow.questSettingsPanel.shown,
      "quest task-time settings are shown alongside quest options")
    local duplicateQuestHeading = false
    for _, created in ipairs(createdFrames) do
      if created.text == "QUEST SETTINGS" then duplicateQuestHeading = true end
    end
    Harness.assertFalse(duplicateQuestHeading,
      "quest task-time settings have no duplicate outer heading")
    Harness.assertEqual(taskExplorerWindow.filterPanel,
      taskExplorerWindow.questSettingsPanel.anchors[1][2],
      "task-time settings follow the quest filters in the same column")
    Harness.assertEqual("BOTTOMLEFT", taskExplorerWindow.refreshButton.anchors[1][1],
      "the task reload control is in the page footer")
    Harness.assertEqual(taskExplorerWindow,
      taskExplorerWindow.refreshButton.anchors[1][2])
    Harness.assertFalse(taskExplorerWindow.sourceNote.shown,
      "the Quests tab hides the redundant loaded-source note")
    Harness.assertFalse(taskExplorerWindow.debugSettingsPanel.shown)
    Harness.assertTrue(taskExplorerWindow.horizonLabel.shown,
      "quest level horizon is shown on the Quests tab")
    Harness.assertTrue(taskExplorerWindow.questXPFilterSlider.shown,
      "minimum quest XP is shown on the Quests tab")
    Harness.assertTrue(taskExplorerWindow.questLogFilterCheck.shown,
      "the accepted-quest filter scope is shown below the quest sliders")
    Harness.assertFalse(taskExplorerWindow.questLogFilterCheck.checked,
      "accepted quest-log filtering is off by default")
    Harness.assertEqual("Also apply to current quest log",
      taskExplorerWindow.questLogFilterCheck.label.text)
    taskExplorerWindow.tabs.flight.scripts.OnClick()
    assertRouteGoalControlsShown(false, "Flight")
    Harness.assertFalse(taskExplorerWindow.horizonLabel.shown,
      "quest level horizon is hidden on the Flight tab")
    Harness.assertFalse(taskExplorerWindow.questXPFilterSlider.shown,
      "minimum quest XP is hidden on the Flight tab")
    Harness.assertFalse(taskExplorerWindow.questLogFilterCheck.shown,
      "the accepted-quest scope is hidden on the Flight tab")
    taskExplorerWindow.tabs.skills.scripts.OnClick()
    assertRouteGoalControlsShown(false, "Skills")
    Harness.assertFalse(taskExplorerWindow.horizonLabel.shown,
      "quest level horizon is hidden on the Skills tab")
    taskExplorerWindow.tabs.quests.scripts.OnClick()
    local horizonLabelAnchor = taskExplorerWindow.horizonLabel.anchors[1]
    local horizonSliderAnchor = taskExplorerWindow.horizonSlider.anchors[1]
    local questXPLabelAnchor = taskExplorerWindow.questXPFilterLabel.anchors[1]
    local questXPSliderAnchor = taskExplorerWindow.questXPFilterSlider.anchors[1]
    Harness.assertEqual(500, horizonLabelAnchor[4],
      "levels-above-player remains on the right")
    Harness.assertEqual(500, horizonSliderAnchor[4],
      "levels-above-player slider remains on the right")
    Harness.assertEqual(16, questXPLabelAnchor[4],
      "minimum quest XP moves to the left")
    Harness.assertEqual(16, questXPSliderAnchor[4],
      "minimum quest XP slider moves to the left")
    Harness.assertTrue(horizonSliderAnchor[5] < horizonLabelAnchor[5] - 12,
      "the horizon slider is separated from its label")
    local scrollTop = taskExplorerWindow.scroll.anchors[1]
    Harness.assertEqual(taskExplorerWindow.columnHeader, scrollTop[2])
    local scrollBottom = taskExplorerWindow.scroll.anchors[2]
    Harness.assertEqual(taskExplorerWindow, scrollBottom[2])
    Harness.assertEqual("BOTTOMRIGHT", scrollBottom[3])
    Harness.assertEqual(44, scrollBottom[5],
      "the task table ends above the bottom action controls")
    local scrollAnchor = taskExplorerWindow.scroll.anchors[2]
    Harness.assertEqual("BOTTOMRIGHT", scrollAnchor[1])
    Harness.assertStringContains(taskExplorerWindow.status.text, staleReason)
    taskExplorerWindow.tabs.route.scripts.OnClick()
    assertRouteGoalControlsShown(true, "Route")
    Harness.assertNil(taskExplorerWindow.routeButton,
      "Settings has no duplicate Pause control")
    Harness.assertTrue(taskExplorerWindow.routeSettingsPanel.shown,
      "route settings have their own tab")
    Harness.assertEqual("TOPLEFT", taskExplorerWindow.routeSettingsPanel.anchors[1][1])
    Harness.assertEqual(taskExplorerWindow,
      taskExplorerWindow.routeSettingsPanel.anchors[1][2])
    Harness.assertEqual(470, taskExplorerWindow.routeSettingsPanel.anchors[1][4])
    Harness.assertEqual(-84, taskExplorerWindow.routeSettingsPanel.anchors[1][5],
      "the route section starts directly below the tabs")
    local outerRouteHeading = false
    for _, created in ipairs(createdFrames) do
      if created.text == "ROUTE SETTINGS" then outerRouteHeading = true end
    end
    Harness.assertFalse(outerRouteHeading,
      "the route page has no duplicate outer title")
    Harness.assertFalse(taskExplorerWindow.questSettingsPanel.shown)
    Harness.assertTrue(taskExplorerWindow.routingOptionsPanel.shown,
      "route settings are shown on their own page")
    Harness.assertFalse(taskExplorerWindow.horizonLabel.shown,
      "quest level horizon is hidden on the Route tab")
    Harness.assertFalse(taskExplorerWindow.questXPFilterSlider.shown,
      "minimum quest XP is hidden on the Route tab")
    Harness.assertFalse(taskExplorerWindow.questLogFilterCheck.shown,
      "the accepted-quest scope is hidden on the Route tab")
    local routePanelAnchor = taskExplorerWindow.routingOptionsPanel.anchors[1]
    local routePanelRightAnchor = taskExplorerWindow.routingOptionsPanel.anchors[2]
    Harness.assertEqual(taskExplorerWindow, routePanelAnchor[2])
    Harness.assertEqual(taskExplorerWindow, routePanelRightAnchor[2])
    Harness.assertEqual(-500, routePanelRightAnchor[4],
      "route planning controls leave room for Route settings")
    Harness.assertEqual(470, taskExplorerWindow.routeSettingsPanel.anchors[1][4],
      "route configuration is placed beside route-planning controls")
    Harness.assertTrue(taskExplorerWindow.buildRouteButton.shown,
      "the Route tab always provides a plan-generation control")
    Harness.assertEqual("Build plan", taskExplorerWindow.buildRouteButton.text)
    Harness.assertTrue(taskExplorerWindow.optimizationNote.shown)
    Harness.assertEqual("Optimizes until stopped", taskExplorerWindow.optimizationNote.text)
    Harness.assertTrue(taskExplorerWindow.tabs.quests.shown)
    taskExplorerWindow.tabs.quests.scripts.OnClick()
    Harness.assertFalse(taskExplorerWindow.routingOptionsPanel.shown)
    local originalGetBuildState = flightToDo.RouteAnalysis.GetBuildState
    local originalPauseBuild = flightToDo.RouteAnalysis.PauseBuild
    local originalResumeBuild = flightToDo.RouteAnalysis.ResumeBuild
    local originalStopBuild = flightToDo.RouteAnalysis.StopBuild
    local originalCancelBuild =
      flightToDo.RouteAnalysis.CancelBuildForSettingsChange
    local buildState = { active = true, searching = true }
    local pauseCount, resumeCount, stopCount, cancelCount = 0, 0, 0, 0
    flightToDo.RouteAnalysis.GetBuildState = function() return buildState end
    flightToDo.RouteAnalysis.CancelBuildForSettingsChange = function()
      cancelCount = cancelCount + 1
      buildState.cancelRequested = true
      return true
    end
    flightToDo.RouteAnalysis.PauseBuild = function()
      pauseCount = pauseCount + 1
      buildState.paused = true
      return true
    end
    flightToDo.RouteAnalysis.ResumeBuild = function()
      resumeCount = resumeCount + 1
      buildState.paused = false
      return true
    end
    flightToDo.RouteAnalysis.StopBuild = function()
      stopCount = stopCount + 1
      buildState.stopRequested = true
      return true
    end
    taskExplorerWindow.tabs.route.scripts.OnClick()
    flightToDo.TaskExplorer.UpdateRouteStatus()
    Harness.assertTrue(taskExplorerWindow.buildRouteButton.shown,
      "the active Path build can be controlled from Route settings")
    Harness.assertEqual("Pause", taskExplorerWindow.buildRouteButton.text)
    Harness.assertTrue(taskExplorerWindow.refreshButton.disabled,
      "loaded tasks cannot be refreshed during a build")
    Harness.assertFalse(filterCheck.disabled,
      "Settings filters remain editable during a build")
    Harness.assertFalse(taskExplorerWindow.allTasksRadio.disabled,
      "Target Goal modes remain editable during a build")
    taskExplorerWindow.buildRouteButton.scripts.OnClick()
    Harness.assertEqual(1, pauseCount)
    flightToDo.TaskExplorer.UpdateRouteStatus()
    Harness.assertTrue(taskExplorerWindow.buildRouteButton.shown,
      "Resume remains available while the search is paused")
    Harness.assertEqual("Resume", taskExplorerWindow.buildRouteButton.text)
    taskExplorerWindow.buildRouteButton.scripts.OnClick()
    Harness.assertEqual(1, resumeCount)
    Harness.assertTrue(taskExplorerWindow.stopRouteButton.shown)
    taskExplorerWindow.stopRouteButton.scripts.OnClick()
    Harness.assertEqual(1, stopCount)
    flightToDo.TaskExplorer.UpdateRouteStatus()
    Harness.assertTrue(taskExplorerWindow.stopRouteButton.disabled,
      "repeated stop requests are prevented")
    taskExplorerWindow.tabs.quests.scripts.OnClick()
    filterCheck:SetChecked(false)
    filterCheck.scripts.OnClick(filterCheck)
    Harness.assertEqual(1, cancelCount,
      "changing a filter requests cancellation without restarting the build")
    taskExplorerWindow.tabs.route.scripts.OnClick()
    flightToDo.TaskExplorer.UpdateRouteStatus()
    Harness.assertEqual("Stopping...", taskExplorerWindow.buildRouteButton.text)
    taskExplorerWindow.tabs.route.scripts.OnClick()
    taskExplorerWindow.reachLevelRadio.scripts.OnClick()
    Harness.assertEqual(flightToDo.PlanTarget.REACH_LEVEL,
      targetOptions.planTarget.mode,
      "Route goal remains editable while cancellation is pending")
    Harness.assertEqual(2, cancelCount,
      "changing the route goal cancels the active search without reloading tasks")
    Harness.assertFalse(taskExplorerWindow.targetLevelInput.disabled,
      "the level target remains editable during a build")
    taskExplorerWindow.tabs.quests.scripts.OnClick()
    buildState = { active = true, paused = true }
    flightToDo.RouteAnalysis.CancelBuildForSettingsChange = function()
      cancelCount = cancelCount + 1
      buildState = { active = false }
      return true
    end
    flightToDo.TaskExplorer.UpdateRouteStatus()
    Harness.assertFalse(taskExplorerWindow.refreshButton.disabled,
      "tasks can be reloaded while the build is paused")
    local cancelsBeforePausedReload = cancelCount
    taskExplorerWindow.refreshButton.scripts.OnClick()
    Harness.assertEqual(cancelsBeforePausedReload + 1, cancelCount,
      "reloading tasks stops the paused build that used the old tasks")
    Harness.assertEqual(4, taskLoadCount, "the paused reload loads tasks")
    completePlannerInputLoad()
    flightToDo.TaskExplorer.MarkPlannerInputsDirty()
    flightToDo.RouteAnalysis.GetBuildState = originalGetBuildState
    flightToDo.RouteAnalysis.PauseBuild = originalPauseBuild
    flightToDo.RouteAnalysis.ResumeBuild = originalResumeBuild
    flightToDo.RouteAnalysis.StopBuild = originalStopBuild
    flightToDo.RouteAnalysis.CancelBuildForSettingsChange = originalCancelBuild
    Harness.assertTrue(flightToDo.RouteStaleness.Clear())
    flightToDo.TaskExplorer.UpdateRouteStatus()
    Harness.assertFalse(taskExplorerWindow.buildRouteButton.shown,
      "idle route controls stay hidden")
    Harness.assertStringContains(taskExplorerWindow.status.text, "Reload tasks")
    taskExplorerWindow.refreshButton.scripts.OnClick()
    Harness.assertEqual(5, taskLoadCount,
      "the edited planning inputs can be reloaded after the build stops")
    completePlannerInputLoad()
    Harness.assertFalse(taskExplorerWindow.status.text:find(staleReason, 1, true) ~= nil)
    local openedWithExplorer, explorerMapWarning =
      flightToDo.TaskExplorer.ShowPointOnMap(1414, 0.3, 0.7)
    Harness.assertTrue(openedWithExplorer, explorerMapWarning)
    Harness.assertTrue(taskExplorerWindow.shown,
      "placing a quest waypoint leaves Task Explorer open")
    -- Long task lists bind only the rows near the viewport, and scrolling
    -- rebinds the same pooled frames to later rows.
    taskExplorerWindow.questSearch:SetText("")
    taskExplorerWindow.questSearch.scripts.OnTextChanged(taskExplorerWindow.questSearch)
    local bulkTasks = {}
    for index = 1, 300 do
      bulkTasks[index] = {
        routeKey = "quest-objective:" .. (20000 + index) .. ":1",
        kind = "objective",
        questTitle = "Bulk quest " .. index,
        objectiveText = "Defeat",
        questID = 20000 + index,
        points = { { c = 0, x = 1, y = 1, zone = "1434", mx = 0.5, my = 0.5, n = "Spot" } },
      }
    end
    local scrollOffset = 0
    taskExplorerWindow.scroll.GetHeight = function() return 420 end
    taskExplorerWindow.scroll.GetVerticalScroll = function() return scrollOffset end
    Harness.assertTrue(flightToDo.TaskExplorer.UsePlannerInputSnapshot({ tasks = bulkTasks }))
    local function shownBulkRows()
      local keys, count = {}, 0
      for _, created in ipairs(createdFrames) do
        if created.shown and type(created.plannerTask) == "table"
          and tostring(created.plannerTask.routeKey):find("^quest%-objective:2") then
          keys[created.plannerTask.routeKey] = true
          count = count + 1
        end
      end
      return keys, count
    end
    local topRows, topCount = shownBulkRows()
    Harness.assertTrue(topCount > 0 and topCount <= 10,
      "only ten rows near the viewport are bound, got " .. topCount)
    Harness.assertEqual(300 * 42, taskExplorerWindow.content.height,
      "the scroll child keeps the full list height")
    scrollOffset = 100 * 42
    taskExplorerWindow.scroll.scripts.OnVerticalScroll(taskExplorerWindow.scroll, scrollOffset)
    local scrolledRows, scrolledCount = shownBulkRows()
    Harness.assertTrue(scrolledCount > 0 and scrolledCount <= 10,
      "scrolling keeps ten or fewer rows bound, got " .. scrolledCount)
    for key in pairs(scrolledRows) do
      Harness.assertNil(topRows[key], "scrolling rebinds rows to later tasks: " .. key)
    end
    -- Route updates while the explorer is hidden defer row building to the
    -- next show instead of rebuilding rows nobody can see. Auxiliary windows
    -- must be hidden too for this to be a fully hidden explorer.
    abandonWindow:Hide()
    taskExplorerWindow:Hide()
    local shorterTasks = {}
    for index = 1, 100 do shorterTasks[index] = bulkTasks[index] end
    Harness.assertTrue(flightToDo.TaskExplorer.UsePlannerInputSnapshot({ tasks = shorterTasks }))
    Harness.assertEqual(300 * 42, taskExplorerWindow.content.height,
      "a hidden explorer does not rebuild its rows")
    taskExplorerWindow:Show()
    flightToDo.TaskExplorer.SelectTab("quests")
    Harness.assertEqual(100 * 42, taskExplorerWindow.content.height,
      "showing the explorer builds the deferred rows")
    local taskListReloads = 0
    flightToDo._taskListMode = true
    flightToDo._taskListPathActive = false
    flightToDo.LoadTaskList = function()
      taskListReloads = taskListReloads + 1
      return true
    end
    taskExplorerWindow.questLogFilterCheck:SetChecked(true)
    taskExplorerWindow.questLogFilterCheck.scripts.OnClick(
      taskExplorerWindow.questLogFilterCheck)
    Harness.assertEqual(1, taskListReloads,
      "changing quest filter scope reloads the current task list automatically")
    Harness.assertFalse(flightToDo._taskListPathActive,
      "reloading task-list inputs does not start a Path build")
    flightToDo.RoutePlannerInputSnapshot.Set(loadedPlannerSnapshot, false)
    flightToDo.TaskExplorer.UsePlannerInputSnapshot(loadedPlannerSnapshot)
    Harness.assertNil(taskExplorerWindow.status.text:find(
      "Existing route needs rebuilding", 1, true),
      "a stale route does not appear as a task-list reload error")
    flightToDo.LoadTaskList = oldLoadTaskList
    flightToDo._taskListMode = oldTaskListMode
    flightToDo._taskListPathActive = oldTaskListPathActive
    flightToDo.RouteAnalysis.BeginBuildPlannerInputSnapshot =
      oldBeginBuildPlannerInputSnapshot
    flightToDo.RouteAnalysis.GetTargetGoalOptions = oldGetTargetGoalOptions
    flightToDo.RouteAnalysis.SetPlanTarget = oldSetPlanTarget
    flightToDo.RouteAnalysis.SetPlanningHorizonLevels =
      oldSetPlanningHorizonLevels
    flightToDo.RouteAnalysis.SetApplyQuestFiltersToQuestLog =
      oldSetApplyQuestFiltersToQuestLog
    flightToDo.RouteAnalysis.SetRouteQuestItemSources =
      oldSetRouteQuestItemSources
    flightToDo.RouteAnalysis.SetAutoOptimize = oldSetAutoOptimize
    flightToDo.GoalFilters = oldGoalFilters
  end)

  Harness.test("FakeWoW character-state export excludes settings and master recipe catalog", function()
    local captureToDo = {}
    for _, fileName in ipairs({
      "IntegrationPorts.lua",
      "QuestSelection.lua",
      "RouteEventPolicy.lua",
      "RouteBuildLifecycle.lua",
      "RouteRefreshCoordinator.lua",
      "QuestieSources.lua",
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
    loadAddonChunk("WoW\\CharacterSnapshot.lua", captureToDo)
    loadAddonChunk("FakeWoWState.lua", captureToDo)
    local snapshot, captureError = captureToDo.CharacterSnapshot.Capture(player, {
      worldPosition = captureToDo.WorldContext.Player,
      questLog = captureToDo.RouteEventPolicy.ReadQuestLogSnapshot,
      flightNodes = function()
        return { [2] = { status = "discovered" }, [3] = { status = "notDiscovered" } }
      end,
      bank = function() return { [2589] = 3 } end,
      observedTurnIns = function() return { [308] = true } end,
      recipes = function()
        return {
          knownRecipes = { [7002] = true },
          recipeCatalog = { [7002] = { outputItemID = 2589 } },
          professions = { [164] = { skill = 50, maxSkill = 75 } },
        }
      end,
    })
    Harness.assertTrue(type(snapshot) == "table", captureError)
    Harness.assertTrue(snapshot.completedQuests[308],
      "saved repeatable hand-ins are reported as completed")
    Harness.assertEqual(3, snapshot.bank[2589])
    Harness.assertEqual(101, snapshot.mapPosition.mapID)
    Harness.assertEqual(0.25, snapshot.mapPosition.x)
    Harness.assertEqual(0, snapshot.worldPosition.c)
    Harness.assertEqual(-11526.8, snapshot.worldPosition.x)
    Harness.assertNil(snapshot.plannerSettings)
    Harness.assertTrue(snapshot.knownRecipes[7002])
    Harness.assertEqual(50, snapshot.professions[164].skill)
    Harness.assertNil(snapshot.recipeCatalog,
      "master recipe definitions are not part of character state")
    Harness.assertTrue(snapshot.quests[7001].active)
    Harness.assertTrue(snapshot.knownFlightPaths[2])
    Harness.assertNil(snapshot.knownFlightPaths[3])

    local encoded, encodeError = captureToDo.FakeWoWState.Encode(snapshot)
    Harness.assertTrue(type(encoded) == "string", encodeError)
    local decoded, decodeError = captureToDo.FakeWoWState.Decode(encoded)
    Harness.assertTrue(type(decoded) == "table", decodeError)
    Harness.assertNil(decoded.plannerSettings)
    Harness.assertNil(decoded.recipeCatalog)
    local imported, importError = fixtures.FakeWoWClient.FromEncodedState(
      encoded, captureToDo.FakeWoWState)
    Harness.assertTrue(imported ~= nil, importError)
    captureToDo.Ports.Set("wow", imported)
    local worldPosition, positionError = captureToDo.WorldContext.Player()
    Harness.assertNil(positionError)
    Harness.assertEqual(0, worldPosition.c)
    Harness.assertEqual(-11526.8, worldPosition.x)
    Harness.assertEqual(101, imported.position.mapID)
    Harness.assertEqual(0.75, imported.position.y)
  end)

  Harness.test("character snapshot retains task state without player coordinates", function()
    local snapshotToDo = {}
    loadAddonChunk("ActionState.lua", snapshotToDo)
    loadAddonChunk("PlayerStateProvider.lua", snapshotToDo)
    loadAddonChunk("WoW\\CharacterSnapshot.lua", snapshotToDo)

    local player = fixtures.FakeWoWClient.new({
      level = 35,
      faction = "Alliance",
    })
    player.C_Map = {}
    local snapshot, captureError = snapshotToDo.CharacterSnapshot.Capture(player, {
      worldPosition = function()
        return nil, "The player is not in a detected instance."
      end,
      questLog = function()
        return { [7001] = { complete = false, objectives = {} } }
      end,
      flightNodes = function() return {} end,
    })
    Harness.assertTrue(type(snapshot) == "table", tostring(captureError))
    Harness.assertNil(snapshot.mapPosition)
    Harness.assertNil(snapshot.worldPosition)
    Harness.assertEqual("The player is not in a detected instance.",
      snapshot.positionWarning)

    local state, stateError = snapshotToDo.PlayerStateProvider.FromSnapshot(snapshot, {
      level = 35,
      completedQuests = {},
    })
    Harness.assertTrue(type(state) == "table", tostring(stateError))
    Harness.assertTrue(state.simulationReady,
      "missing coordinates do not invalidate captured character state")
    Harness.assertFalse(state.captureAvailability.position)
    Harness.assertTrue(type(state.activeQuests[7001]) == "table")
    Harness.assertTrue(state.captureAvailability.bagItems)
    Harness.assertTrue(state.captureWarning:find(
      "The player is not in a detected instance.", 1, true) ~= nil)
  end)

  Harness.test("task discovery reconciles only current filtered simulation quests", function()
    local sources = {}
    local captureCalls = 0
    local reconcileCalls = 0
    local itemMobDetails = {
      { name = "Sand Crawler", minLevel = 12, maxLevel = 14, rank = 0 },
      { name = "Dust Howler", minLevel = 20, maxLevel = 20, rank = 1 },
    }
    local provider = {}
    local playerState = {
      level = 1,
      activeQuests = { [503] = true },
      completedQuests = { [504] = true },
      questObjectives = { [503] = { [1] = { current = 1, required = 2 } } },
      questReadyToTurnIn = {},
      bagItems = {},
    }
    sources.captureProjection = function()
      captureCalls = captureCalls + 1
      return provider, playerState, {
        available = {
          [501] = true, [502] = false, [504] = true, [505] = true,
        },
      }
    end
    sources.getQuestGoals = function(_, _, filters)
      Harness.assertTrue(filters.availableQuests)
      return {
        { id = 501, questID = 501, title = "Available quest", active = false,
          record = { requiredLevel = 1, questLevel = 2 } },
        { id = 502, questID = 502, title = "Future quest", active = false,
          record = {} },
        { id = 503, questID = 503, title = "Active quest", active = true,
          turnIn = false, record = { questLevel = 3 } },
        { id = 504, questID = 504, title = "Completed quest", active = false,
          record = {} },
        { id = 505, questID = 505, title = "Report-only quest",
          active = playerState.activeQuests[505] ~= nil,
          turnIn = playerState.questReadyToTurnIn[505] == true,
          record = { requiredLevel = 1, questLevel = 1 } },
      }, {}
    end
    sources.reconcileQuestGoals = function(goals)
      reconcileCalls = reconcileCalls + 1
      local reconciled = {}
      for _, goal in ipairs(goals) do
        reconciled[#reconciled + 1] = {
          questID = goal.questID,
          title = goal.title,
          selectable = true,
          prerequisites = {},
          locations = {
            starts = {},
            turnIns = goal.questID == 505 and {
              { name = "Marshal McBride" },
            } or {},
          },
          plan = {
            goals = goal.questID == 505 and {} or {
              {
                objectiveIndex = 1,
                count = 2,
                label = goal.questID == 503 and "Collect two wolf fangs"
                  or "Defeat two targets",
                kind = goal.questID == 503 and "item" or "npc",
                itemID = goal.questID == 503 and 6011 or nil,
                itemSources = goal.questID == 503 and {
                  questieMobDropDetails = itemMobDetails,
                } or nil,
              },
            },
          },
        }
      end
      Harness.assertTrue(#goals == 1 or #goals == 3)
      for _, goal in ipairs(goals) do
        Harness.assertTrue(goal.questID == 501 or goal.questID == 503
          or goal.questID == 505)
      end
      return reconciled
    end

    local filters = {
      quests = true,
      turnIns = true,
      availableQuests = true,
      availableQuestNPC = true,
      availableQuestMobDrops = true,
      availableQuestOther = true,
      pvpQuests = true,
      includeDungeons = true,
      bookQuests = false,
      classSkills = false,
    }
    local goalSnapshot, goalError = ToDo.TaskDiscovery.GetAvailableGoals(sources, filters)
    Harness.assertTrue(type(goalSnapshot) == "table", goalError)
    Harness.assertEqual(0, reconcileCalls)
    Harness.assertEqual(4, #goalSnapshot.goals)
    local goalStatusByID = {}
    for _, goal in ipairs(goalSnapshot.goals) do
      goalStatusByID[goal.id] = goal.status
    end
    Harness.assertEqual("notCurrentlyAvailable", goalStatusByID["quest:502"])
    local objectives, objectiveError =
      ToDo.TaskDiscovery.GetAvailableObjectives(sources, { "quest:501" }, filters)
    Harness.assertTrue(type(objectives) == "table", objectiveError)
    Harness.assertEqual(1, reconcileCalls)
    Harness.assertEqual(2, captureCalls)
    Harness.assertEqual(1, #objectives.objectives)
    Harness.assertEqual("quest:501", objectives.objectives[1].goalID)
    Harness.assertEqual("quest:501", objectives.objectives[1].id)
    Harness.assertEqual(501, objectives.objectives[1].details.questID)

    local snapshot, snapshotError = ToDo.TaskDiscovery.GetAvailableTasks(sources, filters)

    Harness.assertTrue(type(snapshot) == "table", snapshotError)
    Harness.assertEqual(2, reconcileCalls)
    local byID = {}
    for _, task in ipairs(snapshot.tasks) do byID[task.id] = task end
    Harness.assertTrue(byID["quest:501:accept"] ~= nil)
    Harness.assertTrue(byID["quest:503:objective:1"] ~= nil)
    Harness.assertEqual("quantity",
      byID["quest:503:objective:1"].action.workBreakdown.kind)
    Harness.assertEqual(2,
      byID["quest:503:objective:1"].action.workBreakdown.required)
    Harness.assertEqual(1,
      byID["quest:503:objective:1"].action.workBreakdownProgress.current)
    Harness.assertEqual(2,
      byID["quest:503:objective:1"].action.workBreakdownProgress.required)
    Harness.assertFalse(
      byID["quest:503:objective:1"].action.workBreakdownProgress.complete,
      "the shared resolver retains quest-log objective progress")
    Harness.assertEqual(
      "Active quest: Collect two wolf fangs - Enemies: Sand Crawler (levels 12-14, normal); Dust Howler (level 20, elite)",
      byID["quest:503:objective:1"].title)
    Harness.assertEqual("quest:501", byID["quest:501:accept"].objectiveID)
    Harness.assertEqual("quest:503", byID["quest:503:objective:1"].objectiveID)
    Harness.assertNil(byID["quest:502:accept"])
    Harness.assertEqual(2, snapshot.objectiveCatalog[501][1].required)
    Harness.assertEqual(2, snapshot.objectiveCatalog[503][1].required)
    Harness.assertNotNil(snapshot.objectiveCatalog[505],
      "an empty known objective list must be represented in the acceptance catalog")

    for index = 3, 6 do
      itemMobDetails[index] = { name = "Enemy " .. index }
    end
    local manySources, manySourcesError =
      ToDo.TaskDiscovery.GetAvailableTasks(sources, filters)
    Harness.assertNotNil(manySources, manySourcesError)
    local manySourceTitle
    for _, task in ipairs(manySources.tasks) do
      if task.id == "quest:503:objective:1" then manySourceTitle = task.title end
    end
    Harness.assertEqual("Active quest: Collect two wolf fangs - Many enemies", manySourceTitle)
    Harness.assertEqual(6, #itemMobDetails, "presentation must not truncate source data")

    local acceptedState, _, acceptError = ToDo.TaskActionSimulator.Apply(
      ToDo.ActionState.Create({ level = 1 }),
      byID["quest:505:accept"].action,
      snapshot.objectiveCatalog,
      { strictAvailability = true })
    Harness.assertNil(acceptError)
    Harness.assertTrue(acceptedState.questReadyToTurnIn[505])

    playerState.activeQuests = acceptedState.activeQuests
    playerState.questReadyToTurnIn = acceptedState.questReadyToTurnIn
    local readySnapshot, readyError = ToDo.TaskDiscovery.GetAvailableTasks(sources, filters)
    Harness.assertTrue(type(readySnapshot) == "table", readyError)
    local turnIn = {}
    local readyTaskIDs = {}
    for _, task in ipairs(readySnapshot.tasks) do
      readyTaskIDs[#readyTaskIDs + 1] = task.id
      if task.id == "quest:505:turnin" then turnIn = task; break end
    end
    Harness.assertEqual("turnin", turnIn.kind, table.concat(readyTaskIDs, ", "))
    Harness.assertEqual("Marshal McBride", turnIn.details.turnIns[1].name)
  end)
end
