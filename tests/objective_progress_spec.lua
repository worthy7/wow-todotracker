return function(Harness, fixtures, loadAddonChunk)
  local ToDo = {}
  local player = fixtures.FakeWoWClient.new({
    bags = { [6010] = 0 },
  })
  player.SlashCmdList = {}

  local function load(fileName)
    return loadAddonChunk(fileName, ToDo)
  end
  load("IntegrationPorts.lua")
  load("ActionState.lua")
  load("TaskWorkBreakdown.lua")
  load("QuestSelection.lua")
  load("RouteEventPolicy.lua")
  load("RouteActionConfirmation.lua")
  load("RouteBuildLifecycle.lua")
  load("RouteRefreshCoordinator.lua")
  load("QuestieSources.lua")
  ToDo.Ports.Set("wow", player)
  ToDo.Ports.Set("questie", {})
  ToDo.Ports.Set("questieDB", {})
  ToDo.Ports.Set("mapwise", {})
  ToDo.Ports.Set("oneForAll", {})
  load("FlowUpPlanner.lua")

  local objectiveAPI = ToDo.QuestObjectiveProgress
  Harness.assertNotNil(objectiveAPI, "QuestObjectiveProgress should be exposed")

  Harness.test("recipe item possession changes instructions without completing the reminder", function()
    local oldCatalog = ToDo.RecipeCatalog
    local learned = false
    ToDo.RecipeCatalog = {
      IsKnown = function() return learned end,
    }
    local vendorPoints = { { c = 0, x = 20, y = 10 } }
    local task = {
      kind = "recipeVendorReminder",
      recipeID = 3498,
      recipeName = "Massive Iron Axe",
      recipeItemID = 12164,
      recipeItemName = "Plans: Massive Iron Axe",
      targetName = "Vharr",
      inventoryTracked = true,
      objectiveItemID = 12164,
      vendorPoint = vendorPoints[1],
      vendorRouteCandidates = vendorPoints,
      point = vendorPoints[1],
      points = vendorPoints,
      routeCandidates = vendorPoints,
    }
    local ok, failure = pcall(function()
      local _, changedCount, thresholdChanged =
        ToDo.RouteActionConfirmation.ApplyBagItemProgress({ task }, { [12164] = 1 }, { 1 })
      Harness.assertEqual(1, changedCount)
      Harness.assertFalse(thresholdChanged)
      Harness.assertTrue(task.recipeItemInBags)
      Harness.assertFalse(task.objectiveSatisfied)
      Harness.assertStringContains(task.objectiveText, "Use")
      Harness.assertNil(task.point)
      Harness.assertEqual(0, #task.routeCandidates)

      ToDo.RouteActionConfirmation.ApplyBagItemProgress(
        { task }, { [12164] = 0 }, { 1 })
      Harness.assertFalse(task.recipeItemInBags)
      Harness.assertEqual(vendorPoints[1], task.point)
      Harness.assertEqual(vendorPoints, task.routeCandidates)

      learned = true
      ToDo.RouteActionConfirmation.ApplyBagItemProgress(
        { task }, { [12164] = 0 }, { 1 })
      Harness.assertTrue(task.objectiveSatisfied,
        "only confirmed recipe knowledge completes the reminder")
    end)
    ToDo.RecipeCatalog = oldCatalog
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("recipe learn task combines use with confirmed learning", function()
    local oldCatalog = ToDo.RecipeCatalog
    local learned = false
    ToDo.RecipeCatalog = {
      IsKnown = function() return learned end,
    }
    local point = { c = 0, x = 20, y = 10 }
    local learnRouteKey = "recipe-learn:test"
    local acquisitionRouteKey = "recipe-acquire:test"
    local learn = {
      routeKey = learnRouteKey,
      recipeAcquisitionRouteKey = acquisitionRouteKey,
      kind = "recipeLearn",
      recipeID = 3498,
      recipeName = "Massive Iron Axe",
      recipeItemID = 12164,
      recipeItemName = "Plans: Massive Iron Axe",
      inventoryTracked = true,
      objectiveItemID = 12164,
      routeCandidates = { point },
      point = point,
      workBreakdown = {
        kind = "all",
        children = {
          {
            kind = "any",
            children = {
              {
                kind = "quantity",
                itemID = 12164,
                required = 1,
                sources = { "bags" },
              },
              { kind = "action", actionID = acquisitionRouteKey },
              { kind = "action", actionID = learnRouteKey },
            },
          },
          { kind = "action", actionID = learnRouteKey },
        },
      },
    }
    local acquisition = {
      routeKey = acquisitionRouteKey,
      recipeLearnRouteKey = learnRouteKey,
      kind = "recipeAcquisition",
      recipeID = 3498,
      recipeName = "Massive Iron Axe",
      recipeItemID = 12164,
      recipeItemName = "Plans: Massive Iron Axe",
      inventoryTracked = true,
      objectiveRequired = 1,
      inventoryRequired = 1,
      objectiveItemID = 12164,
      recipeSourceCandidates = { point },
      routeCandidates = { point },
      point = point,
      workBreakdown = {
        kind = "any",
        children = {
          {
            kind = "quantity",
            itemID = 12164,
            required = 1,
            sources = { "bags" },
          },
          { kind = "action", actionID = learnRouteKey },
        },
      },
    }
    local ok, failure = pcall(function()
      ToDo.RouteActionConfirmation.ApplyBagItemProgress(
        { learn, acquisition }, { [12164] = 1 }, { 1, 2 })
      Harness.assertTrue(acquisition.objectiveSatisfied)
      Harness.assertTrue(acquisition.workBreakdownProgress.complete)
      Harness.assertFalse(learn.objectiveSatisfied,
        "possessing the recipe item does not learn its recipe")
      Harness.assertFalse(learn.workBreakdownProgress.complete)
      Harness.assertNil(learn.point)
      Harness.assertStringContains(learn.objectiveText, "Use Plans: Massive Iron Axe")
      Harness.assertStringContains(learn.progressText, "Use")
      Harness.assertNil(acquisition.point)

      learned = true
      ToDo.RouteActionConfirmation.ApplyRecipeLearned(
        { learn, acquisition }, 3498)
      Harness.assertTrue(acquisition.objectiveSatisfied)
      Harness.assertTrue(learn.objectiveSatisfied,
        "only confirmed recipe knowledge completes the learn task")
      Harness.assertTrue(acquisition.workBreakdownProgress.complete)
      Harness.assertTrue(learn.workBreakdownProgress.complete)
      Harness.assertStringContains(learn.progressText, "Recipe learned")
    end)
    ToDo.RecipeCatalog = oldCatalog
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("quest objectives update through shared work-breakdown progress", function()
    local objective = {
      kind = "objective",
      routeKey = "quest:503:objective:1",
      objectiveItemID = 6011,
      objectiveCurrent = 1,
      objectiveRequired = 2,
      inventoryTracked = true,
      workBreakdown = {
        kind = "quantity",
        progressID = "quest:503:objective:1",
        current = 1,
        required = 2,
      },
    }

    ToDo.RouteActionConfirmation.ApplyBagItemProgress(
      { objective }, { [6011] = 1 }, { 1 })
    Harness.assertEqual(1, objective.workBreakdownProgress.current)
    Harness.assertFalse(objective.workBreakdownProgress.complete)

    ToDo.RouteActionConfirmation.ApplyBagItemProgress(
      { objective }, { [6011] = 2 }, { 1 })
    Harness.assertEqual(2, objective.workBreakdownProgress.current)
    Harness.assertTrue(objective.workBreakdownProgress.complete)
  end)

  Harness.test("bank retrieval completes only when the recipe item enters bags", function()
    local oldCatalog = ToDo.RecipeCatalog
    ToDo.RecipeCatalog = { IsKnown = function() return false end }
    local bankPoint = { c = 0, x = 20, y = 10, itemSourceCategory = "bank" }
    local retrieval = {
      kind = "recipeBankRetrieve",
      recipeID = 3498,
      recipeName = "Massive Iron Axe",
      recipeItemID = 12164,
      recipeItemName = "Plans: Massive Iron Axe",
      inventoryTracked = true,
      objectiveItemID = 12164,
      recipeSourceCandidates = { bankPoint },
      routeCandidates = { bankPoint },
      point = bankPoint,
    }
    local ok, failure = pcall(function()
      ToDo.RouteActionConfirmation.ApplyBagItemProgress(
        { retrieval }, { [12164] = 0 }, { 1 })
      Harness.assertFalse(retrieval.objectiveSatisfied)
      Harness.assertStringContains(retrieval.progressText, "Stored in your bank")
      ToDo.RouteActionConfirmation.ApplyBagItemProgress(
        { retrieval }, { [12164] = 1 }, { 1 })
      Harness.assertTrue(retrieval.objectiveSatisfied)
      Harness.assertStringContains(retrieval.objectiveText, "out of your bank")
      Harness.assertStringContains(retrieval.progressText, "In your bags")
      Harness.assertNil(retrieval.point)
    end)
    ToDo.RecipeCatalog = oldCatalog
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("recipe inventory refresh replaces only resolved recipe rows", function()
    local oldSnapshotService = ToDo.RoutePlannerInputSnapshot
    local oldExplorer = ToDo.TaskExplorer
    local oldOrdering = ToDo.SetTaskListOrdering
    local oldNormalizeOrdering = ToDo.RouteSettings.NormalizeTaskListOrdering
    local oldTaskListMode = ToDo._taskListMode
    local oldSourceTasks = ToDo._taskListSourceTasks
    local oldSupplemental = ToDo._taskListSupplementalTasks
    local oldSteps = ToDo._taskListSteps
    local oldQuestCompletionCache = ToDo._taskListQuestCompletionCache
    local oldFutureTasksCache = ToDo._taskListFutureTasksCache
    local oldManualRouteKey = ToDo.Navigation.manualRouteKey
    local oldManualSourceCategory = ToDo.Navigation.manualSourceCategory
    local oldManualSourceStepIndex = ToDo.Navigation.manualSourceStepIndex
    local unrelated = { routeKey = "quest:unrelated", kind = "objective" }
    local parent = {
      routeKey = "recipe-learn:test",
      kind = "recipeLearn",
      recipeID = 3498,
      recipeItemID = 12164,
      recipeResolution = "external",
      noLocation = false,
      point = { c = 0, x = 20, y = 10 },
    }
    local acquisition = {
      routeKey = "recipe-acquire:test",
      kind = "recipeAcquisition",
      recipeID = 3498,
      recipeItemID = 12164,
      recipeResolution = "external",
      recipeAcquisition = true,
      objectiveText = "Have the item in your bags.",
      routeCandidates = { parent.point },
      point = parent.point,
    }
    local snapshot = {
      planningContext = { goalState = { bagItems = { [12164] = 0 } } },
    }
    local orderingCalls, banked = 0, false
    ToDo.RoutePlannerInputSnapshot = { Get = function() return snapshot end }
    ToDo.RouteSettings.NormalizeTaskListOrdering = function() return "nearest" end
    ToDo.TaskExplorer = {
      GetRecipeVendorTasks = function(_, bagItems)
        if (tonumber(bagItems[12164]) or 0) > 0 then
          return {
            {
              routeKey = parent.routeKey,
              kind = parent.kind,
              recipeID = parent.recipeID,
              recipeItemID = parent.recipeItemID,
              recipeResolution = "bags",
              noLocation = true,
              objectiveText = "Use the item to learn the recipe.",
            },
          }
        end
        if banked then
          return {
            {
              routeKey = parent.routeKey,
              kind = parent.kind,
              recipeID = parent.recipeID,
              recipeItemID = parent.recipeItemID,
              recipeResolution = "bank",
              noLocation = false,
              point = { c = 0, x = 25, y = 10 },
            },
            {
              routeKey = acquisition.routeKey,
              kind = "recipeBankRetrieve",
              recipeID = acquisition.recipeID,
              recipeItemID = acquisition.recipeItemID,
              recipeResolution = "bank",
              recipeAcquireFromBank = true,
              objectiveText = "Take the item out of your bank.",
              routeCandidates = { { c = 0, x = 25, y = 10 } },
            },
          }
        end
        return { parent, acquisition }
      end,
    }
    ToDo.SetTaskListOrdering = function(_, _, _, trace)
      orderingCalls = orderingCalls + 1
      Harness.assertTrue(trace.preserveSnapshot)
      return true
    end
    ToDo._taskListMode = true
    ToDo._taskListSourceTasks = { unrelated, parent, acquisition }
    ToDo._taskListSupplementalTasks = { parent, acquisition }
    ToDo._taskListSteps = { unrelated, parent, acquisition }

    local ok, failure = pcall(function()
      Harness.assertFalse(ToDo.RefreshRecipeTaskListWorkflows(
        { [999] = true }, { [12164] = 1 }, { 12164 }))
      Harness.assertEqual(0, orderingCalls,
        "unrelated item changes do not reorder the task list")
      Harness.assertTrue(ToDo.RefreshRecipeTaskListWorkflows(
        { [12164] = true }, { [12164] = 1 }, { 12164 }))
      Harness.assertEqual(1, orderingCalls)
      Harness.assertEqual(2, #ToDo._taskListSourceTasks)
      Harness.assertEqual(unrelated, ToDo._taskListSourceTasks[1])
      Harness.assertEqual("recipeLearn", ToDo._taskListSourceTasks[2].kind)
      Harness.assertEqual(1, #ToDo._taskListSupplementalTasks)

      banked = true
      Harness.assertTrue(ToDo.RefreshRecipeTaskListWorkflows(
        { [12164] = true }, { [12164] = 0 }, { 12164 }))
      Harness.assertEqual("recipeBankRetrieve", ToDo._taskListSourceTasks[3].kind)
      Harness.assertEqual(2, #ToDo._taskListSupplementalTasks)

      banked = false
      Harness.assertTrue(ToDo.RefreshRecipeTaskListWorkflows(
        { [12164] = true }, { [12164] = 0 }, { 12164 }))
      Harness.assertEqual("recipeAcquisition", ToDo._taskListSourceTasks[3].kind)
      Harness.assertEqual(2, #ToDo._taskListSupplementalTasks)
      Harness.assertEqual(3, orderingCalls)

      banked = true
      Harness.assertTrue(ToDo.RefreshRecipeTaskListWorkflows({}, {}, {}, true),
        "a bank snapshot change must re-resolve recipe goals even when none were previously banked")
      Harness.assertEqual("recipeBankRetrieve", ToDo._taskListSourceTasks[3].kind)
      Harness.assertEqual(4, orderingCalls)

      banked = false
      ToDo._taskListSourceTasks = { unrelated }
      ToDo._taskListSupplementalTasks = {}
      ToDo._taskListSteps = { unrelated }
      Harness.assertTrue(ToDo.RefreshRecipeTaskListWorkflows({}, {}, {}, true),
        "selecting a recipe must add its workflow even when no recipe was previously selected")
      Harness.assertEqual(3, #ToDo._taskListSourceTasks)
      Harness.assertEqual("recipeLearn", ToDo._taskListSourceTasks[2].kind)
      Harness.assertEqual(5, orderingCalls)
    end)

    ToDo.RoutePlannerInputSnapshot = oldSnapshotService
    ToDo.TaskExplorer = oldExplorer
    ToDo.SetTaskListOrdering = oldOrdering
    ToDo.RouteSettings.NormalizeTaskListOrdering = oldNormalizeOrdering
    ToDo._taskListMode = oldTaskListMode
    ToDo._taskListSourceTasks = oldSourceTasks
    ToDo._taskListSupplementalTasks = oldSupplemental
    ToDo._taskListSteps = oldSteps
    ToDo._taskListQuestCompletionCache = oldQuestCompletionCache
    ToDo._taskListFutureTasksCache = oldFutureTasksCache
    ToDo.Navigation.manualRouteKey = oldManualRouteKey
    ToDo.Navigation.manualSourceCategory = oldManualSourceCategory
    ToDo.Navigation.manualSourceStepIndex = oldManualSourceStepIndex
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("blacklisted recipe stays excluded when its workflow is refreshed", function()
    local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({})
    settings.recipeBlacklist[3498] = "Blacklisted recipe"
    local oldSnapshotService = ToDo.RoutePlannerInputSnapshot
    local oldExplorer = ToDo.TaskExplorer
    local oldOrdering = ToDo.SetTaskListOrdering
    local oldNormalizeOrdering = ToDo.RouteSettings.NormalizeTaskListOrdering
    local oldTaskListMode = ToDo._taskListMode
    local oldSourceTasks = ToDo._taskListSourceTasks
    local oldSupplemental = ToDo._taskListSupplementalTasks
    local oldSteps = ToDo._taskListSteps
    local oldQuestCompletionCache = ToDo._taskListQuestCompletionCache
    local oldFutureTasksCache = ToDo._taskListFutureTasksCache
    local oldManualRouteKey = ToDo.Navigation.manualRouteKey
    local oldManualSourceCategory = ToDo.Navigation.manualSourceCategory
    local oldManualSourceStepIndex = ToDo.Navigation.manualSourceStepIndex
    local unrelated = { routeKey = "quest:unrelated", kind = "objective" }
    local blacklisted = {
      routeKey = "recipe-learn:3498",
      kind = "recipeLearn",
      recipeID = 3498,
      recipeItemID = 12164,
      recipeResolution = "external",
    }
    local retained = {
      routeKey = "recipe-learn:4012",
      kind = "recipeLearn",
      recipeID = 4012,
      recipeItemID = 9999,
      recipeResolution = "external",
    }
    local snapshot = {
      planningContext = { goalState = { bagItems = { [12164] = 0 } } },
    }
    ToDo.RoutePlannerInputSnapshot = { Get = function() return snapshot end }
    ToDo.RouteSettings.NormalizeTaskListOrdering = function() return "nearest" end
    ToDo.TaskExplorer = {
      GetRecipeVendorTasks = function()
        return {
          blacklisted,
          retained,
        }
      end,
    }
    ToDo.SetTaskListOrdering = function(_, _, _, trace)
      Harness.assertTrue(trace.preserveSnapshot)
      return true
    end
    ToDo._taskListMode = true
    ToDo._taskListSourceTasks = { unrelated, blacklisted, retained }
    ToDo._taskListSupplementalTasks = { blacklisted, retained }
    ToDo._taskListSteps = { unrelated, blacklisted, retained }

    local ok, failure = pcall(function()
      Harness.assertTrue(ToDo.RefreshRecipeTaskListWorkflows(
        { [12164] = true }, { [12164] = 1 }, { 12164 }))
      Harness.assertEqual(2, #ToDo._taskListSourceTasks)
      Harness.assertEqual(unrelated, ToDo._taskListSourceTasks[1])
      Harness.assertEqual(4012, ToDo._taskListSourceTasks[2].recipeID)
      Harness.assertEqual(1, #ToDo._taskListSupplementalTasks)
      Harness.assertEqual(4012, ToDo._taskListSupplementalTasks[1].recipeID)
    end)

    ToDo.RoutePlannerInputSnapshot = oldSnapshotService
    ToDo.TaskExplorer = oldExplorer
    ToDo.SetTaskListOrdering = oldOrdering
    ToDo.RouteSettings.NormalizeTaskListOrdering = oldNormalizeOrdering
    ToDo._taskListMode = oldTaskListMode
    ToDo._taskListSourceTasks = oldSourceTasks
    ToDo._taskListSupplementalTasks = oldSupplemental
    ToDo._taskListSteps = oldSteps
    ToDo._taskListQuestCompletionCache = oldQuestCompletionCache
    ToDo._taskListFutureTasksCache = oldFutureTasksCache
    ToDo.Navigation.manualRouteKey = oldManualRouteKey
    ToDo.Navigation.manualSourceCategory = oldManualSourceCategory
    ToDo.Navigation.manualSourceStepIndex = oldManualSourceStepIndex
    ToDo.RouteAnalysis.InitializeSavedVariables(previousSettings)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("path task lists reconcile recipe reminders from bag updates", function()
    local oldGame = ToDo.Ports.Get("wow")
    local oldMode, oldPath = ToDo._taskListMode, ToDo._taskListPathActive
    local oldSource, oldSteps = ToDo._taskListSourceTasks, ToDo._taskListSteps
    local oldSupplemental = ToDo._taskListSupplementalTasks
    local point = { c = 0, x = 20, y = 10 }
    local task = {
      kind = "recipeVendorReminder",
      routeKey = "recipe-vendor:test",
      recipeID = 3498,
      recipeName = "Massive Iron Axe",
      recipeItemID = 12164,
      recipeItemName = "Plans: Massive Iron Axe",
      targetName = "Vharr",
      objectiveItemID = 12164,
      inventoryTracked = true,
      objectiveSatisfied = false,
      vendorPoint = point,
      vendorRouteCandidates = { point },
      point = point,
      points = { point },
      routeCandidates = { point },
    }
    player.bags[12164] = 1
    ToDo._taskListMode = true
    ToDo._taskListPathActive = true
    ToDo._taskListSourceTasks = { task }
    ToDo._taskListSteps = { task }
    ToDo._taskListSupplementalTasks = { task }
    local ok, failure = pcall(function()
      local handled, thresholdChanged =
        ToDo.RouteActionIntegration.ReconcileBagItemObjectives(
          "BAG_UPDATE_DELAYED", { 12164 })
      Harness.assertTrue(handled)
      Harness.assertFalse(thresholdChanged)
      Harness.assertTrue(task.recipeItemInBags)
      Harness.assertFalse(task.objectiveSatisfied)
      Harness.assertNil(task.point)
      Harness.assertNil(ToDo.Navigation.AutomaticStepIndex({ task }),
        "a local use step must not keep an automatic vendor waypoint")
    end)
    player.bags[12164] = nil
    ToDo.Ports.Set("wow", oldGame)
    ToDo._taskListMode, ToDo._taskListPathActive = oldMode, oldPath
    ToDo._taskListSourceTasks, ToDo._taskListSteps = oldSource, oldSteps
    ToDo._taskListSupplementalTasks = oldSupplemental
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("planner input objectives count as planned during route reconciliation", function()
    local taskListSourceTasks = {
      { kind = "objective", questID = 626, questObjectiveIndex = 1 },
      {
        kind = "objective",
        questID = 627,
        questObjectiveIndex = 1,
        parentQuestObjectiveAliases = {
          { questID = 628, objectiveIndex = 2 },
        },
      },
    }
    local index = ToDo.RouteActionConfirmation.BuildPlannedQuestTaskIndex(
      { { kind = "objective", questID = 617, questObjectiveIndex = 2 } },
      {},
      {
        tasks = {
          { kind = "objective", questID = 617, questObjectiveIndex = 1 },
        },
        optionalTasks = {
          { kind = "availableQuest", questID = 618 },
        },
        conditionalTasks = {
          { kind = "turnin", questID = 622 },
          { kind = "objective", questID = 623, questObjectiveIndex = 1,
            plannedForAvailableQuestID = 623 },
        },
        taskListSeedTasks = {
          { kind = "objective", questID = 624, questObjectiveIndex = 1 },
        },
        planningContext = {
          conditionalTasks = {
            { kind = "turnin", questID = 619 },
            { kind = "objective", questID = 621, questObjectiveIndex = 1,
              plannedForAvailableQuestID = 621 },
          },
          unmappedRows = {
            { task = { kind = "objective", questID = 620, questObjectiveIndex = 3 } },
          },
        },
      }, taskListSourceTasks)

    Harness.assertTrue(index.objectives[617][1],
      "the initial task snapshot covers objectives not on the current route")
    Harness.assertTrue(index.objectives[617][2],
      "current route tasks remain covered")
    Harness.assertTrue(index.accepts[618], "optional tasks remain covered")
    Harness.assertTrue(index.turnIns[622],
      "top-level conditional hand-ins remain covered")
    Harness.assertTrue(index.accepts[623],
      "top-level conditional stages identify their planned acceptance")
    Harness.assertTrue(index.turnIns[619], "conditional tasks remain covered")
    Harness.assertTrue(index.accepts[621], "future stages identify their planned acceptance")
    Harness.assertTrue(index.quests[624],
      "loaded Task List seed tasks count as known quest work")
    Harness.assertTrue(index.objectives[620][3],
      "unmapped initial tasks remain covered")
    Harness.assertTrue(index.objectives[626][1],
      "loaded Task List source tasks count as planned even when hidden")
    Harness.assertTrue(index.quests[628],
      "parent quests represented by child-page tasks count as loaded")
    Harness.assertTrue(index.objectives[628][2],
      "parent objective aliases count as planned objective coverage")
    Harness.assertNil(index.turnIns[628],
      "an aliased child objective does not invent a parent hand-in task")
    Harness.assertNil(index.quests[625],
      "quests absent from every planner input remain unexplained")
    Harness.assertNil(index.objectives[617][3],
      "objectives absent from all planner inputs remain unplanned")

    local progressDiff = {
      changedQuestIDs = { [626] = true },
      objectives = {
        {
          questID = 626,
          objectiveID = 1,
          previous = {
            type = "item", text = "Gather the relics",
            numFulfilled = 0, numRequired = 1,
          },
          current = {
            type = "item", text = "Gather the relics",
            numFulfilled = 1, numRequired = 1,
          },
        },
      },
    }
    local snapshot = { tasks = {}, planningContext = { goalState = {} } }
    Harness.assertFalse(ToDo.RouteActionConfirmation.IsExpectedPlannerQuestChange(
      snapshot, "QUEST_LOG_UPDATE", nil, progressDiff),
      "an objective missing from all loaded inputs remains unexpected")
    Harness.assertTrue(ToDo.RouteActionConfirmation.IsExpectedPlannerQuestChange(
      snapshot, "QUEST_LOG_UPDATE", nil, progressDiff, taskListSourceTasks),
      "a completed hidden Task List objective is recognized as planned")

    local aliasedProgressDiff = {
      changedQuestIDs = { [628] = true },
      objectives = {
        {
          questID = 628,
          objectiveID = 2,
          previous = {
            type = "item", text = "Collect the pages",
            numFulfilled = 0, numRequired = 1,
          },
          current = {
            type = "item", text = "Collect the pages",
            numFulfilled = 1, numRequired = 1,
          },
        },
      },
    }
    Harness.assertTrue(ToDo.RouteActionConfirmation.IsExpectedPlannerQuestChange(
      snapshot, "QUEST_LOG_UPDATE", nil, aliasedProgressDiff, taskListSourceTasks),
      "parent objective progress is recognized through a loaded child-page task")
  end)

  Harness.test("bag snapshots read only requested item counts when supported", function()
    local reads = {}
    local counts, reason = ToDo.CharacterSnapshot.ReadBagItems({
      GetItemCount = function(itemID, includeBank)
        reads[#reads + 1] = { itemID = itemID, includeBank = includeBank }
        return itemID == 6010 and 2 or 0
      end,
      GetBagItemCounts = function()
        error("targeted reads must not enumerate bag slots")
      end,
    }, { 6010, 6010, 6011 })

    Harness.assertNotNil(counts, reason)
    Harness.assertEqual(2, counts[6010])
    Harness.assertEqual(0, counts[6011])
    Harness.assertEqual(2, #reads)
    Harness.assertEqual(false, reads[1].includeBank)
    Harness.assertEqual(false, reads[2].includeBank)
  end)

  Harness.test("loaded Target Goals flag bag items not to sell in tooltips and at merchants", function()
    local previousCatalog, previousGame = ToDo.MasterDataCatalog, ToDo.Ports.Get("wow")
    local game = fixtures.FakeWoWClient.new({ bags = { [6010] = 3, [6011] = 2, [7001] = 1 } })
    local messages = {}
    game.DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) messages[#messages + 1] = text end }
    game.GetItemInfo = function(itemID) return itemID == 6010 and "Wolf Pelt" or nil end
    ToDo.Ports.Set("wow", game)
    -- The active quest's pelt objective is already satisfied, so the snapshot
    -- only has its hand-in; the item goal comes from the master catalog.
    ToDo.MasterDataCatalog = { GetQuestTaskData = function(questID)
      if questID == 33 then
        return { goals = { { kind = "item", id = 6010, count = 3 }, { kind = "npc", id = 5 } } }
      end
    end }
    ToDo.RoutePlannerInputSnapshot.Set({
      tasks = {
        { kind = "turnin", questID = 33, questTitle = "The wolf hunt" },
        { kind = "availableQuest", questID = 34, questTitle = "Pelts for Paxton",
          precollectItemRequirements = { { itemID = 6010, required = 5 } } },
        { kind = "objective", questID = 35, questTitle = "The wolf lore",
          objectiveItemID = 7001, objectiveRequired = 1 },
      },
      taskListSeedTasks = {
        { kind = "objective", questID = 35, questTitle = "The wolf lore",
          objectiveItemID = 7001, objectiveRequired = 1 },
      },
      conditionalTasks = {},
    })

    local ok, failure = pcall(function()
      local itemIndex, indexPending = ToDo.QuestItemKeepIndex()
      local lines, hook, tooltipShown = {}, nil, false
      local tooltip = {
        HookScript = function(_, script, callback)
          Harness.assertEqual("OnTooltipSetItem", script)
          hook = callback
        end,
        GetItem = function() return "Wolf Pelt", "|Hitem:6010:0|h[Wolf Pelt]|h" end,
        IsShown = function() return tooltipShown end,
        AddLine = function(_, text) lines[#lines + 1] = text end,
        Show = function()
          tooltipShown = true
          lines[#lines + 1] = "<resized>"
        end,
      }
      Harness.assertTrue(ToDo.QuestItemKeepGuard.InstallTooltip(tooltip))
      hook(tooltip)
      Harness.assertEqual(0, #lines,
        "tooltip annotations wait for the asynchronous loaded-task index")
      tooltipShown = true
      while indexPending do
        Harness.assertTrue(game:RunNextTimer(),
          "the cooperative item index should schedule its next slice")
        itemIndex, indexPending = ToDo.QuestItemKeepIndex()
      end
      Harness.assertEqual("The wolf lore", itemIndex[7001][1].title)
      Harness.assertNil(itemIndex[6011])
      Harness.assertEqual(table.concat({
        "Do not sell: needed for a quest (ToDo Tracker)",
        "The wolf hunt · need 3",
        "Pelts for Paxton · need 5 (not yet accepted)",
        "<resized>",
      }, "\n"), table.concat(lines, "\n"))
      lines = {}
      tooltipShown = false
      hook(tooltip)
      Harness.assertEqual(table.concat({
        "Do not sell: needed for a quest (ToDo Tracker)",
        "The wolf hunt · need 3",
        "Pelts for Paxton · need 5 (not yet accepted)",
        "<resized>",
      }, "\n"), table.concat(lines, "\n"),
        "item annotations are added even before the default tooltip is shown")

      ToDo.HandleAddonEvent("MERCHANT_SHOW")
      game.bags[6011] = 0
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      while game:PendingTimerCount() > 0 do game:RunNextTimer() end
      Harness.assertEqual(0, #messages, "unneeded items sell silently")
      game.bags[6010] = 1
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      while game:PendingTimerCount() > 0 do game:RunNextTimer() end
      Harness.assertEqual(1, #messages)
      Harness.assertTrue(messages[1]:find("Sold Wolf Pelt x2, needed for The wolf hunt", 1, true) ~= nil,
        messages[1])
      ToDo.HandleAddonEvent("MERCHANT_CLOSED")
      game.bags[6010] = 0
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      while game:PendingTimerCount() > 0 do game:RunNextTimer() end
      Harness.assertEqual(1, #messages, "only bag losses at a merchant warn")
    end)

    ToDo.MasterDataCatalog = previousCatalog
    ToDo.Ports.Set("wow", previousGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("blacklisted prerequisite ancestry suppresses quest item warnings", function()
    local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({})
    settings.availableQuestBlacklist = {}
    local previousGame = ToDo.Ports.Get("wow")
    local previousCatalog = ToDo.MasterDataCatalog
    local previousState = ToDo._questItemKeepIndexState
    local previousGuard = ToDo.QuestItemKeepGuard
    local previousExplorer = ToDo.TaskExplorer
    local previousRemoveTasks = ToDo.RouteActionIntegration.RemoveTasks
    local routeSources = ToDo.RouteSourceCache
    local previousQueue = routeSources and routeSources.Queue
    local service = ToDo.RoutePlannerInputSnapshot
    local previousSnapshot = service.current
    local previousRevision = service.revision
    local previousReason = service.reason
    local previousStaleReason = service.staleReason
    local previousBagRegistration = service.bagUpdateEventRegistered
    local game = fixtures.FakeWoWClient.new()
    local tasks = {
      {
        kind = "objective",
        questID = 92818,
        questTitle = "Big, No, MASSIVE Iron Axes",
        objectiveItemID = 7001,
        objectiveRequired = 1,
      },
    }
    local quests = {
      [92818] = { preQuestSingle = { 1369 } },
      [1369] = { preQuestSingle = { 1367, 1386 } },
      [1367] = {},
      [1386] = { preQuestSingle = { 1385 } },
      [1385] = {},
    }
    local provider = {
      GetQuest = function(_, questID) return quests[questID] end,
    }
    ToDo.Ports.Set("wow", game)
    ToDo.MasterDataCatalog = {
      GetQuestAvailabilityProvider = function() return provider end,
      GetQuestTaskData = function(questID)
        if questID == 92818 then
          return { goals = { { kind = "item", id = 6010, count = 2 } } }
        end
        return { goals = {} }
      end,
    }
    ToDo._questItemKeepIndexState = {}
    ToDo.QuestItemKeepGuard = nil
    ToDo.TaskExplorer = nil
    ToDo.RouteActionIntegration.RemoveTasks = function() end
    if routeSources then routeSources.Queue = function() end end

    local ok, failure = pcall(function()
      service.Set({
        tasks = tasks,
        taskListSeedTasks = tasks,
        optionalTasks = {},
        conditionalTasks = {},
      }, false)
      local index, pending = ToDo.QuestItemKeepIndex()
      while pending do
        Harness.assertTrue(game:RunNextTimer())
        index, pending = ToDo.QuestItemKeepIndex()
      end
      Harness.assertNotNil(index[6010],
        "the catalog item is protected before blacklisting the chain")

      local added, reason = ToDo.AvailableQuest.AddBlacklist(1385, "Brutal Politics")
      Harness.assertTrue(added, reason)
      index, pending = ToDo.QuestItemKeepIndex()
      Harness.assertNil(index)
      Harness.assertTrue(pending,
        "a blacklist change rebuilds the cached item index")
      while pending do
        Harness.assertTrue(game:RunNextTimer())
        index, pending = ToDo.QuestItemKeepIndex()
      end
      Harness.assertNil(index[6010],
        "a blacklisted prerequisite suppresses descendant quest item warnings")
      Harness.assertNil(index[7001],
        "task-provided item goals are also excluded for the blacklisted chain")
    end)

    ToDo.RouteActionIntegration.RemoveTasks = previousRemoveTasks
    if routeSources then routeSources.Queue = previousQueue end
    ToDo.TaskExplorer = previousExplorer
    ToDo.QuestItemKeepGuard = previousGuard
    ToDo._questItemKeepIndexState = previousState
    ToDo.MasterDataCatalog = previousCatalog
    ToDo.Ports.Set("wow", previousGame)
    service.current = previousSnapshot
    service.revision = previousRevision
    service.reason = previousReason
    service.staleReason = previousStaleReason
    service.bagUpdateEventRegistered = previousBagRegistration
    ToDo.RouteAnalysis.InitializeSavedVariables(previousSettings)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("quest item index builds in slices and survives bag-only snapshot copies", function()
    local game = fixtures.FakeWoWClient.new()
    local previousGame = ToDo.Ports.Get("wow")
    local previousCatalog = ToDo.MasterDataCatalog
    local previousState = ToDo._questItemKeepIndexState
    local service = ToDo.RoutePlannerInputSnapshot
    local previousSnapshot = service.current
    local previousRevision = service.revision
    local previousReason = service.reason
    local previousStaleReason = service.staleReason
    local previousBagRegistration = service.bagUpdateEventRegistered
    local tasks, optionalTasks, conditionalTasks = {}, {}, {}
    local catalogCalls = 0
    for questID = 1, 64 do
      tasks[questID] = {
        kind = "objective",
        questID = questID,
        questTitle = "Quest " .. questID,
        objectiveItemID = 50000 + questID,
        objectiveRequired = 1,
      }
    end
    optionalTasks[1] = {
      kind = "objective",
      questID = 65,
      questTitle = "Optional quest",
      objectiveItemID = 60065,
      objectiveRequired = 1,
    }
    conditionalTasks[1] = {
      kind = "objective",
      questID = 66,
      questTitle = "Conditional quest",
      objectiveItemID = 60066,
      objectiveRequired = 1,
    }
    ToDo.Ports.Set("wow", game)
    ToDo.MasterDataCatalog = {
      GetQuestTaskData = function()
        catalogCalls = catalogCalls + 1
        return { goals = {} }
      end,
    }
    ToDo._questItemKeepIndexState = {}
    service.bagUpdateEventRegistered = false

    local ok, failure = pcall(function()
      service.Set({
        tasks = tasks,
        taskListSeedTasks = tasks,
        optionalTasks = optionalTasks,
        planningContext = { conditionalTasks = conditionalTasks },
      }, false)
      local index, pending = ToDo.QuestItemKeepIndex()
      Harness.assertNil(index)
      Harness.assertTrue(pending)
      Harness.assertEqual(0, catalogCalls,
        "index construction must start on a timer, not inside snapshot publication")

      Harness.assertTrue(game:RunNextTimer())
      index, pending = ToDo.QuestItemKeepIndex()
      Harness.assertTrue(pending,
        "large quest indexes must yield between bounded timer slices")
      Harness.assertEqual(0, catalogCalls,
        "the initial task scan should yield before catalog expansion")

      while pending do
        Harness.assertTrue(game:RunNextTimer(),
          "each index slice should schedule a continuation")
        index, pending = ToDo.QuestItemKeepIndex()
      end
      Harness.assertEqual(66, catalogCalls)
      Harness.assertEqual("Quest 64", index[50064][1].title)
      Harness.assertEqual("Optional quest", index[60065][1].title)
      Harness.assertEqual("Conditional quest", index[60066][1].title)

      local bagUpdatedTasks = {}
      for indexInTasks, task in ipairs(tasks) do
        local copy = {}
        for key, value in pairs(task) do copy[key] = value end
        copy.objectiveSatisfied = true
        bagUpdatedTasks[indexInTasks] = copy
      end
      local bagUpdatedOptionalTasks = {}
      for indexInTasks, task in ipairs(optionalTasks) do
        local copy = {}
        for key, value in pairs(task) do copy[key] = value end
        copy.objectiveSatisfied = true
        bagUpdatedOptionalTasks[indexInTasks] = copy
      end
      local bagUpdatedConditionalTasks = {}
      for indexInTasks, task in ipairs(conditionalTasks) do
        local copy = {}
        for key, value in pairs(task) do copy[key] = value end
        copy.objectiveSatisfied = true
        bagUpdatedConditionalTasks[indexInTasks] = copy
      end
      service.Set({
        tasks = bagUpdatedTasks,
        taskListSeedTasks = tasks,
        optionalTasks = bagUpdatedOptionalTasks,
        planningContext = { conditionalTasks = bagUpdatedConditionalTasks },
      }, false)
      local reused, stillPending = ToDo.QuestItemKeepIndex()
      Harness.assertTrue(reused == index,
        "inventory-only snapshots should keep the loaded quest index")
      Harness.assertFalse(stillPending)
      Harness.assertEqual(66, catalogCalls,
        "bag-only snapshot changes must not repeat quest catalog reads")

      local refreshedTasks = {}
      for indexInTasks, task in ipairs(tasks) do
        refreshedTasks[indexInTasks] = task
      end
      refreshedTasks[65] = {
        kind = "objective",
        questID = 67,
        questTitle = "Quest 67",
        objectiveItemID = 50067,
        objectiveRequired = 1,
      }
      local plannerOnlyTasks = {}
      for indexInTasks, task in ipairs(tasks) do
        plannerOnlyTasks[indexInTasks] = task
      end
      plannerOnlyTasks[65] = refreshedTasks[65]
      local callsBeforeRefresh = catalogCalls
      service.Set({
        tasks = plannerOnlyTasks,
        taskListSeedTasks = tasks,
        optionalTasks = optionalTasks,
        planningContext = { conditionalTasks = conditionalTasks },
      }, false)
      index, pending = ToDo.QuestItemKeepIndex()
      Harness.assertTrue(pending,
        "planner tasks absent from the Task List seed should refresh the index")
      while pending do
        Harness.assertTrue(game:RunNextTimer(),
          "the refreshed index should schedule each continuation")
        index, pending = ToDo.QuestItemKeepIndex()
      end
      Harness.assertEqual(callsBeforeRefresh + 67, catalogCalls)
      Harness.assertEqual("Quest 67", index[50067][1].title)
    end)

    ToDo._questItemKeepIndexState = previousState
    ToDo.MasterDataCatalog = previousCatalog
    ToDo.Ports.Set("wow", previousGame)
    service.current = previousSnapshot
    service.revision = previousRevision
    service.reason = previousReason
    service.staleReason = previousStaleReason
    service.bagUpdateEventRegistered = previousBagRegistration
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("shared quest collector links future objectives and hand-in without a client", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local killPoint = {
      c = 0, x = 10, y = 20, targetName = "Wolf",
      locationEntityType = "enemy",
    }
    local trackerPoint = { c = 0, x = 12, y = 22, name = "Quest area marker" }
    local handInPoint = { c = 0, x = 40, y = 50 }
    local snapshot = { title = "Original title", onQuest = false }
    local eliteTagReads = 0
    local dungeonTagReads = 0
    local stops, missing, reason = library.QuestStopCollector.Collect({}, {}, {
      getQuestTaskData = function()
        return {
          goals = { { kind = "npc", id = 4, count = 2,
            label = "Defeat two wolves", points = { killPoint } } },
          turnIns = { { name = "Marshal", points = { handInPoint } } },
        }
      end,
      getQuestSnapshot = function() return snapshot end,
      displayTitle = function() return "The wolves" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      trackerPoints = function() return { trackerPoint } end,
      questXPReward = function() return 100, 2 end,
      questXPDetail = function() return "100 XP" end,
      isEliteQuest = function(questID)
        eliteTagReads = eliteTagReads + 1
        return questID == 33
      end,
      isDungeonQuest = function(questID)
        dungeonTagReads = dungeonTagReads + 1
        return questID == 33
      end,
    }, { futureQuestIDs = { 33 } })
    Harness.assertNotNil(stops, reason)
    Harness.assertEqual(0, missing)
    Harness.assertEqual(2, #stops)
    Harness.assertEqual("objective", stops[1].kind)
    Harness.assertTrue(stops[1].isEliteQuest)
    Harness.assertTrue(stops[1].isDungeonQuest)
    Harness.assertEqual(2, stops[1].objectiveRequired)
    Harness.assertEqual(trackerPoint, stops[1].points[1])
    Harness.assertEqual(killPoint, stops[1].mobTargetPoints[1],
      "macro mob locations remain separate from Questie's route-area marker")
    Harness.assertEqual("quest-accept:33", stops[1].requiredStopKeys[1])
    Harness.assertEqual("turnin", stops[2].kind)
    Harness.assertTrue(stops[2].isEliteQuest)
    Harness.assertTrue(stops[2].isDungeonQuest)
    Harness.assertEqual(1, eliteTagReads)
    Harness.assertEqual(1, dungeonTagReads)
    Harness.assertEqual(handInPoint, stops[2].points[1])
    Harness.assertEqual(stops[1].routeKey, stops[2].requiredStopKeys[1])
    Harness.assertEqual("Original title", snapshot.title)
    Harness.assertFalse(snapshot.onQuest)
  end)

  Harness.test("future objective source collection and clustering report coroutine progress", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local rules = library.QuestObjectiveRules
    local points = {}
    for index = 1, 4096 do
      points[index] = { c = 0, x = index * 100, y = 0 }
    end
    local candidateProgressCalls, clusterProgressCalls = 0, 0
    local worker = coroutine.create(function()
      return library.QuestStopCollector.Collect({}, {}, {
      progress = function(detail)
        if type(detail) == "string" then
          if detail:find("collecting item source candidates", 1, true) then
            candidateProgressCalls = candidateProgressCalls + 1
          elseif detail:find("clustering source points", 1, true) then
            clusterProgressCalls = clusterProgressCalls + 1
          end
          if detail:find("collecting item source candidates", 1, true)
            or detail:find("clustering source points", 1, true) then
          coroutine.yield(detail)
          end
        end
      end,
      getQuestTaskData = function()
        return {
          goals = {
            { kind = "item", id = 9001, count = 1, label = "Collect the item" },
          },
          turnIns = { { name = "Marshal", points = { { c = 0, x = 0, y = 0 } } } },
        }
      end,
      getQuestSnapshot = function() return { onQuest = false } end,
      displayTitle = function() return "Future item quest" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 2 end,
      questXPDetail = function() return "100 XP" end,
      pvpQuestStatus = function() return false end,
      itemSources = function()
        return { precollectable = true, questieMobDropPoints = points }
      end,
      itemCandidates = rules.ItemSourceCandidates,
      }, { futureQuestIDs = { 33 } })
    end)

    local resumed, first = coroutine.resume(worker)
    Harness.assertTrue(resumed, tostring(first))
    Harness.assertStringContains(first, "collecting item source candidates")
    local stops, missing, reason
    while coroutine.status(worker) ~= "dead" do
      local ok, result, resultMissing, resultReason = coroutine.resume(worker)
      Harness.assertTrue(ok, tostring(result))
      if coroutine.status(worker) == "dead" then
        stops, missing, reason = result, resultMissing, resultReason
      end
    end

    Harness.assertNotNil(stops, reason)
    Harness.assertEqual(0, missing,
      "collector should map all source points: " .. tostring(reason))
    Harness.assertEqual(#points, #stops[1].points)
    Harness.assertTrue(candidateProgressCalls > 0,
      "large item-source candidate lists should yield through the collector callback")
    Harness.assertTrue(candidateProgressCalls < #points / 128,
      "item-source candidate collection should batch work instead of rescheduling too often")
    Harness.assertTrue(clusterProgressCalls > 0,
      "large source-point clustering should yield through the collector callback")
  end)

  Harness.test("ready active quests produce current hand-ins without a turn-in source selection", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local handInPoint = { c = 0, x = 40, y = 50 }
    local stops, missing, reason = library.QuestStopCollector.Collect({ 35 }, {}, {
      getQuestTaskData = function()
        return { goals = {}, turnIns = { { name = "Marshal", points = { handInPoint } } } }
      end,
      getQuestSnapshot = function()
        return { title = "Ready quest", onQuest = true, complete = true, objectives = {} }
      end,
      displayTitle = function() return "Ready quest" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 2 end,
      questXPDetail = function() return "100 XP" end,
    })
    Harness.assertNotNil(stops, reason)
    Harness.assertEqual(0, missing)
    local handIn
    for _, stop in ipairs(stops) do
      if stop.kind == "turnin" then handIn = stop end
    end
    Harness.assertNotNil(handIn, "the current quest should still have its hand-in task")
    Harness.assertNil(handIn.futureTurnIn)
    Harness.assertNil(handIn.futureUntilAccepted)
    Harness.assertNil(handIn.futureQuestStage)
  end)

  Harness.test("duplicate quest IDs collect each active objective only once", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local firstPoint = { c = 0, x = 10, y = 20 }
    local secondPoint = { c = 0, x = 30, y = 40 }
    local taskReads, snapshotReads = 0, 0
    local stops, _, err = library.QuestStopCollector.Collect(
      { 98403, 98403 }, {}, {
        getQuestTaskData = function()
          taskReads = taskReads + 1
          return { goals = {
            { kind = "npc", id = 4, count = 1, label = "Defeat the first foe",
              points = { firstPoint } },
            { kind = "npc", id = 5, count = 1, label = "Defeat the second foe",
              points = { secondPoint } },
          }, turnIns = {} }
        end,
        getQuestSnapshot = function()
          snapshotReads = snapshotReads + 1
          return { onQuest = true, objectives = {
            { index = 1, key = "a", kind = "monster",
              text = "Defeat the first foe", current = 0, required = 1,
              numFulfilled = 0, numRequired = 1 },
            { index = 2, key = "b", kind = "monster",
              text = "Defeat the second foe", current = 0, required = 1,
              numFulfilled = 0, numRequired = 1 },
          } }
        end,
        displayTitle = function() return "Duplicate-row quest" end,
        candidatePoint = function(point) return point end,
        getObjectiveData = function()
          return {
            { Type = "monster", Id = 4 },
            { Type = "monster", Id = 5 },
          }
        end,
        questXPReward = function() return 100, 2 end,
        questXPDetail = function() return "100 XP" end,
      })

    Harness.assertNotNil(stops, err)
    Harness.assertEqual(2, #stops)
    Harness.assertEqual("objective", stops[1].kind)
    Harness.assertEqual("objective", stops[2].kind)
    Harness.assertEqual(firstPoint, stops[1].points[1])
    Harness.assertEqual(secondPoint, stops[2].points[1])
    Harness.assertEqual(2, taskReads)
    Harness.assertEqual(2, snapshotReads)
  end)

  Harness.test("future event objectives map by planned goal order when ambiguous", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local firstEventPoint = { c = 0, x = 10, y = 20 }
    local secondEventPoint = { c = 0, x = 30, y = 40 }
    local handInPoint = { c = 0, x = 50, y = 60 }
    local plan = {
      goals = {
        { kind = "event", label = "Complete the event", points = { firstEventPoint } },
        { kind = "event", label = "Complete the event", points = { secondEventPoint } },
      },
      turnIns = { { name = "Marshal", points = { handInPoint } } },
    }
    local stops, missing, err = library.QuestStopCollector.Collect({}, {}, {
      getQuestTaskData = function() return plan end,
      getQuestSnapshot = function() return { onQuest = false } end,
      displayTitle = function() return "The event quest" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function()
        return { { Type = "event" }, { Type = "event" } }
      end,
      questXPReward = function() return 100, 2 end,
      questXPDetail = function() return "100 XP" end,
    }, { futureQuestIDs = { 34 } })

    Harness.assertNotNil(stops, err)
    Harness.assertEqual(0, missing)
    local objectiveStops = {}
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" then
        objectiveStops[#objectiveStops + 1] = stop
      end
    end
    Harness.assertEqual(2, #objectiveStops)
    Harness.assertEqual(firstEventPoint, objectiveStops[1].points[1])
    Harness.assertEqual(secondEventPoint, objectiveStops[2].points[1])
  end)

  Harness.test("vendor-sold quest items route to the vendor, not the hand-in", function()
    -- Dry Times (116) drinks have no drops; Questie lists only vendors.
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    loadAddonChunk("QuestXPProjection.lua", library)
    local rules = library.QuestObjectiveRules
    local vendor = { c = 0, x = 300, y = 300, targetName = "Barkeep Dobbins",
      locationSource = "QuestieDB vendor" }
    local handIn = { c = 0, x = 900, y = 900 }
    local plan = { goals = { { kind = "item", id = 1939, count = 1,
      label = "Skin of Sweet Rum", points = {} } },
      turnIns = { { name = "Barkeep Daniels", points = { handIn } } } }
    local loaded = false
    local sources = {
      getQuestTaskData = function() return plan end,
      getQuestSnapshot = function()
        return { onQuest = true, objectives = { { index = 1, key = "a",
          kind = "item", text = "Skin of Sweet Rum: 0/1", current = 0,
          required = 1, numFulfilled = 0, numRequired = 1 } } }
      end,
      displayTitle = function() return "Dry Times" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 8 end,
      questXPDetail = function() return "100 XP" end,
      pvpQuestStatus = function() return false end,
      itemSourceSelection = { categories = { "vendor" } },
      itemSources = function()
        return { precollectable = false, vendorPoints = loaded and { vendor } or {},
          crafts = { {
            recipe = {
              recipeID = 4401, name = "Test Item", outputQuantity = 1,
              reagents = {}, tools = {},
            },
            stationPoints = { vendor },
          } },
          fallbackDetails = { vendor = { "Vendor: buy it from Barkeep Dobbins." } } }
      end,
      itemCandidates = rules.ItemSourceCandidates,
    }
    local before = library.QuestStopCollector.Collect({ 116 }, {}, sources)
    for _, stop in ipairs(before) do
      Harness.assertFalse(stop.kind == "objective" and stop.points
        and stop.points[1] and stop.points[1].itemSourceCategory == "vendor",
        "unavailable item data must not offer a vendor")
    end
    loaded = true
    sources.itemSourceSelection.categories = {}
    local filteredStops, filteredMissing, filteredError =
      library.QuestStopCollector.Collect({ 116 }, {}, sources)
    Harness.assertNotNil(filteredStops, filteredError)
    Harness.assertEqual(0, filteredMissing,
      "the same-quest hand-in makes the objective routeable")
    local assumedObjective
    for _, stop in ipairs(filteredStops) do
      if stop.kind == "objective" then assumedObjective = stop end
      Harness.assertFalse(stop.kind == "craft",
        "an unchecked crafting source does not add a craft step")
    end
    Harness.assertNotNil(assumedObjective,
      "the task can still route to the hand-in when no item source is enabled")
    Harness.assertTrue(assumedObjective.assumedQuestHandIn)
    Harness.assertEqual(handIn.x, assumedObjective.points[1].x)
    Harness.assertNil(assumedObjective.points[1].itemSourceCategory,
      "the hand-in fallback must not be presented as a vendor source")
    sources.itemSourceSelection.categories = { "vendor" }
    local stops, missing, err = library.QuestStopCollector.Collect({ 116 }, {}, sources)
    Harness.assertNotNil(stops, err)
    Harness.assertEqual(0, missing)
    local objective
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" then objective = stop end
    end
    Harness.assertNotNil(objective)
    Harness.assertEqual("Barkeep Dobbins", objective.points[1].targetName)
    Harness.assertEqual("vendor", objective.points[1].itemSourceCategory)
    Harness.assertTrue(library.QuestXPProjection.IsInstantItemSource(objective.points[1]))
    for _, stop in ipairs(stops) do
      Harness.assertFalse(stop.kind == "craft",
        "an unchecked crafting source does not add a craft step")
    end

    sources.itemSourceSelection.categories = { "crafting" }
    local craftStops, craftMissing, craftError =
      library.QuestStopCollector.Collect({ 116 }, {}, sources)
    Harness.assertNotNil(craftStops, craftError)
    Harness.assertEqual(0, craftMissing)
    local craftCount = 0
    for _, stop in ipairs(craftStops) do
      if stop.kind == "craft" then craftCount = craftCount + 1 end
    end
    Harness.assertEqual(1, craftCount,
      "a checked crafting source adds the learned recipe step")
  end)

  Harness.test("future precollectible craft chains are not gated by quest acceptance", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local collector = library.QuestStopCollector
    local itemID, reagentID, questID = 9901, 9902, 33
    local objectivePoint = { c = 0, x = 10, y = 20 }
    local reagentPoint = { c = 0, x = 30, y = 40 }
    local stationPoint = { c = 0, x = 50, y = 60 }
    local pickup = { kind = "availableQuest", questID = questID, points = { objectivePoint } }
    local recipe = {
      recipeID = 5501,
      name = "Test Bar",
      outputQuantity = 1,
      reagents = { { itemID = reagentID, count = 1 } },
      tools = {},
    }
    local sources = {
      getQuestTaskData = function()
        return {
          goals = { { kind = "item", id = itemID, count = 1, label = "Test Bar" } },
          turnIns = { { name = "Quest Giver", points = { objectivePoint } } },
        }
      end,
      getQuestSnapshot = function()
        return {
          title = "Future craft quest",
          onQuest = false,
          objectives = { {
            index = 1, key = "test-bar", kind = "item", text = "Test Bar: 0/1",
            current = 0, required = 1, numFulfilled = 0, numRequired = 1,
          } },
        }
      end,
      displayTitle = function() return "Future craft quest" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 2 end,
      questXPDetail = function() return "100 XP" end,
      pvpQuestStatus = function() return false end,
      itemSourceSelection = { categories = { "farming", "crafting" } },
      itemSources = function(requestedItemID)
        if requestedItemID == itemID then
          return {
            precollectable = true,
            points = { objectivePoint },
            crafts = { { recipe = recipe, stationPoints = { stationPoint } } },
          }
        end
        if requestedItemID == reagentID then return { points = { reagentPoint } } end
        return {}
      end,
      itemCandidates = function(itemSourceData)
        return itemSourceData.points or {}
      end,
      bagCount = function() return 0 end,
      getItemName = function(requestedItemID)
        return requestedItemID == reagentID and "Test Ore" or "Test Bar"
      end,
    }
    local stops, warning = collector.AttachFutureStages({ pickup }, nil, {}, {
      collectFutureStops = function(options)
        return collector.Collect({}, {}, sources, options)
      end,
    })
    Harness.assertNotNil(stops, warning)

    local objective, craft, reagent
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" and stop.questID == questID then objective = stop
      elseif stop.kind == "craft" and stop.questID == questID then craft = stop
      elseif stop.kind == "craftReagent" and stop.questID == questID then reagent = stop
      end
    end
    Harness.assertNotNil(objective)
    Harness.assertNotNil(craft)
    Harness.assertNotNil(reagent)
    Harness.assertTrue(objective.preQuestCollectible)
    Harness.assertTrue(craft.preQuestCollectible)
    Harness.assertTrue(reagent.preQuestCollectible)
    Harness.assertNil(craft.futureUntilAccepted)
    Harness.assertNil(reagent.futureUntilAccepted)
    Harness.assertTrue(reagent.parentRouteKey == craft.routeKey)
    Harness.assertTrue(craft.parentRouteKey == objective.routeKey)
    local pickupRequiresObjective = false
    for _, routeKey in ipairs(pickup.requiredStopKeys or {}) do
      if routeKey == objective.routeKey then pickupRequiresObjective = true end
      Harness.assertFalse(routeKey == pickup.routeKey,
        "the pickup must not depend on itself through its craft chain")
    end
    Harness.assertTrue(pickupRequiresObjective,
      "the pickup should still wait for the pre-collected objective")
    for _, stop in ipairs({ craft, reagent }) do
      for _, routeKey in ipairs(stop.requiredStopKeys or {}) do
        Harness.assertFalse(routeKey == pickup.routeKey,
          "crafting and reagent tasks must not wait for quest acceptance")
      end
    end
  end)

  Harness.test("in-dungeon pickups carry region metadata without an entry task", function()
    -- The Unsent Letter (373) starts from an item VanCleef drops inside The
    -- Deadmines; its starter location is only the dungeon entrance.
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    loadAddonChunk("DungeonTravel.lua", library)
    local collector = library.QuestStopCollector
    local entrance = { c = 0, x = -10, y = 1500, dungeonKey = "deadmines",
      dungeonName = "The Deadmines" }
    local pickup = {
      kind = "availableQuest",
      questID = 373,
      questTitle = "The Unsent Letter",
      points = { { c = 0, x = -12, y = 1502, questieDungeonEntrance = true,
        questieDungeonID = 1581 } },
    }
    -- No OneForAll mapping: its QuestieDB entrance shares the OneForAll key.
    local questiePickup = {
      kind = "availableQuest",
      questID = 9001,
      questTitle = "Questie-only Deadmines starter",
      points = { { c = 0, x = -12, y = 1502, questieDungeonEntrance = true,
        questieDungeonID = 1581, dungeonKey = "deadmines" } },
    }
    local sources = {
      getQuestTaskData = function()
        return { goals = {}, turnIns = { { name = "Baros",
          points = { { c = 0, x = 900, y = 300 } } } } }
      end,
      getQuestSnapshot = function() return nil end,
      displayTitle = function() return "The Unsent Letter" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 22 end,
      questXPDetail = function() return "100 XP" end,
      dungeonEntrancePoints = function(questID)
        if questID == 373 then return { entrance } end
        return {}
      end,
    }
    local stops, _, warning = collector.AttachFutureStages(
      { pickup, questiePickup }, nil, {}, {
      collectFutureStops = function(options)
        return collector.Collect({}, {}, sources, options)
      end,
    })
    Harness.assertNotNil(stops, warning)
    local entryCount = 0
    for _, stop in ipairs(stops) do
      if stop.kind == "dungeonEntry" then entryCount = entryCount + 1 end
    end
    Harness.assertEqual(0, entryCount)
    Harness.assertEqual("dungeon:deadmines", pickup.dungeonRegion.regionKey)
    Harness.assertEqual("quest-accept:373", pickup.routeKey)
    Harness.assertNil(pickup.requiredStopKeys)
    Harness.assertEqual("deadmines", pickup.requiredDungeonKey)
    Harness.assertEqual("dungeon:deadmines", questiePickup.dungeonRegion.regionKey)
    Harness.assertNil(questiePickup.requiredStopKeys)
    local prepared, preparationError = library.DungeonTravel.Prepare(stops)
    Harness.assertNotNil(prepared, preparationError)
    local preparedPickup
    for _, stop in ipairs(prepared) do
      if stop.kind == "availableQuest" and stop.questID == 373 then
        preparedPickup = stop
      end
    end
    Harness.assertNotNil(preparedPickup)
    Harness.assertEqual("dungeon:deadmines", preparedPickup.dungeonRegionKey)
  end)

  Harness.test("matched dungeon objectives keep Questie region markers", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local entrance = {
      c = 0, x = 44, y = 12, questieDungeonEntrance = true,
      questieDungeonID = 1337, questieDungeonName = "Uldaman", dungeonKey = "ulda",
    }
    local handIn = { c = 0, x = 50, y = 20 }
    local snapshot = {
      onQuest = true,
      complete = false,
      objectives = { {
        index = 1, key = "objective:1", kind = "object",
        text = "Open the Uldaman door", current = 0, required = 1,
        numFulfilled = 0, numRequired = 1,
      } },
    }
    local stops, missing, collectionError =
      library.QuestStopCollector.Collect({ 8401 }, {}, {
        getQuestTaskData = function()
          return {
            goals = { {
              kind = "object", label = "Open the Uldaman door", points = { entrance },
            } },
            turnIns = { { name = "Uldaman quest giver", points = { handIn } } },
          }
        end,
        getQuestSnapshot = function() return snapshot end,
        displayTitle = function() return "Uldaman task" end,
        candidatePoint = function(point) return point end,
        getObjectiveData = function() return { { Type = "object" } } end,
        dungeonEntrancePoints = function() return {} end,
        questXPReward = function() return 100, 40 end,
        questXPDetail = function() return "100 XP" end,
      })
    Harness.assertNotNil(stops, collectionError)
    Harness.assertEqual(0, missing)
    local objectiveStop
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" then objectiveStop = stop end
    end
    Harness.assertNotNil(objectiveStop)
    Harness.assertEqual("dungeon:ulda", objectiveStop.dungeonRegion.regionKey)
    Harness.assertEqual("Uldaman", objectiveStop.dungeonRegion.dungeonName)
    Harness.assertNil(objectiveStop.requiredStopKeys)
  end)

  Harness.test("outdoor objective points do not inherit quest dungeon region", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local cityPoint = {
      c = 0, x = 48.65, y = 49.12, zone = "1453",
      mx = 0.4865, my = 0.4912, source = "WoW",
    }
    local dungeonEntrance = {
      c = 0, x = 44, y = 12, dungeonKey = "sm-cathedral",
      dungeonName = "Scarlet Monastery: Cathedral",
    }
    local snapshot = {
      onQuest = true,
      objectives = { {
        index = 1, key = "objective:1", kind = "event",
        text = "Meet Aeonas at the Cathedral of Light in Stormwind",
        current = 0, required = 1, numFulfilled = 0, numRequired = 1,
      } },
    }
    local stops, _, collectionError =
      library.QuestStopCollector.Collect({ 79970 }, {}, {
        getQuestTaskData = function()
          return {
            goals = { {
              kind = "event",
              label = "Meet Aeonas at the Cathedral of Light in Stormwind",
              points = { cityPoint },
            } },
            turnIns = {},
          }
        end,
        getQuestSnapshot = function() return snapshot end,
        displayTitle = function() return "Aeonas the Vindicated" end,
        candidatePoint = function(point) return point end,
        getObjectiveData = function() return { { Type = "event" } } end,
        dungeonEntrancePoints = function() return { dungeonEntrance } end,
        questXPReward = function() return 100, 40 end,
        questXPDetail = function() return "100 XP" end,
      })

    Harness.assertNotNil(stops, collectionError)
    local objectiveStop
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" then objectiveStop = stop end
    end
    Harness.assertNotNil(objectiveStop)
    Harness.assertEqual(cityPoint, objectiveStop.routeCandidates[1])
    Harness.assertNil(objectiveStop.dungeonRegion)
    Harness.assertNil(objectiveStop.requiredZoneName)
    Harness.assertNil(objectiveStop.requiredDungeonKey)
  end)

  Harness.test("client objective markers do not inherit quest dungeon region", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local cityPoint = {
      c = 0, x = 48.65, y = 49.12, zone = "1453",
      mx = 0.4865, my = 0.4912, source = "WoW",
    }
    local dungeonEntrance = {
      c = 0, x = 44, y = 12, dungeonKey = "sm-cathedral",
      dungeonName = "Scarlet Monastery: Cathedral",
    }
    local snapshot = {
      onQuest = true,
      objectives = { {
        index = 1, key = "objective:1", kind = "event",
        text = "Meet Aeonas at the Cathedral of Light in Stormwind",
        current = 0, required = 1, numFulfilled = 0, numRequired = 1,
      } },
      targets = { {
        role = "objective", source = "client", goalKey = "objective:1",
        label = "Meet Aeonas at the Cathedral of Light in Stormwind",
        point = cityPoint,
      } },
    }
    local stops, _, collectionError =
      library.QuestStopCollector.Collect({ 79970 }, {}, {
        getQuestTaskData = function() return { goals = {}, turnIns = {} } end,
        getQuestSnapshot = function() return snapshot end,
        displayTitle = function() return "Aeonas the Vindicated" end,
        candidatePoint = function(point) return point end,
        getObjectiveData = function() return nil end,
        dungeonEntrancePoints = function() return { dungeonEntrance } end,
        questXPReward = function() return 100, 40 end,
        questXPDetail = function() return "100 XP" end,
      })

    Harness.assertNotNil(stops, collectionError)
    local objectiveStop
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" then objectiveStop = stop end
    end
    Harness.assertNotNil(objectiveStop)
    Harness.assertEqual(cityPoint, objectiveStop.points[1])
    Harness.assertNil(objectiveStop.dungeonRegion)
    Harness.assertNil(objectiveStop.requiredZoneName)
  end)

  Harness.test("item goals without a source route to their quest hand-in", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local rules = library.QuestObjectiveRules
    local handIn = { c = 0, x = 500, y = 500 }
    local stops, _, err = library.QuestStopCollector.Collect({ 3791 }, {}, {
      getQuestTaskData = function()
        return {
          goals = { {
            kind = "item", id = 11040, count = 1, label = "Collect Morrowgrain",
          } },
          turnIns = { { name = "Quest giver", points = { handIn } } },
        }
      end,
      getQuestSnapshot = function()
        return {
          title = "Morrowgrain",
          onQuest = true,
          objectives = { {
            index = 1, key = "item:11040", kind = "item",
            text = "Collect Morrowgrain", current = 0, required = 1,
            numFulfilled = 0, numRequired = 1,
          } },
        }
      end,
      displayTitle = function() return "Morrowgrain" end,
      candidatePoint = rules.CandidatePoint,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 0, 10 end,
      questXPDetail = function() return "0 XP" end,
      pvpQuestStatus = function() return false end,
      itemSources = function() return { precollectable = false } end,
      itemCandidates = function() return {}, {} end,
      bagCount = function() return 0 end,
    })
    Harness.assertNotNil(stops, err)
    local objective
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" and stop.questID == 3791 then
        objective = stop
      end
    end
    Harness.assertNotNil(objective,
      "the item objective should be a normal route task")
    Harness.assertTrue(objective.assumedQuestHandIn)
    Harness.assertEqual(handIn.x, objective.points[1].x)
    Harness.assertEqual(handIn.y, objective.points[1].y)
  end)

  Harness.test("unmatched item objectives assume only their own quest's hand-in", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local rules = library.QuestObjectiveRules
    local bossPoint = {
      c = 0, x = 120, y = 30, zone = 101, mx = 0.4, my = 0.5,
      targetName = "Other objective target", recordID = 123,
    }
    local handIn = { c = 0, x = 500, y = 500 }
    local plans = {
      [10] = {
        goals = {
          { kind = "npc", id = 1, label = "Defeat boss",
            points = { bossPoint } },
          { kind = "npc", id = 2, label = "Defeat patrol",
            points = { { c = 0, x = 300, y = 60, targetName = "Patrol" } } },
        },
        starts = {
          { name = "Quest giver", positions = { { c = 0, x = 25, y = 35 } } },
        },
        turnIns = { { name = "Quest giver", points = { handIn } } },
      },
      [11] = { goals = {}, turnIns = {} },
    }
    local snapshots = {
      [10] = { onQuest = true, objectives = {
        { index = 1, key = "a", kind = "monster", text = "Defeat boss",
          current = 1, required = 1, numFulfilled = 1, numRequired = 1,
          finished = true },
        { index = 2, key = "b", kind = "item", text = "Collect the loot",
          current = 0, required = 1, numFulfilled = 0, numRequired = 1 },
        { index = 3, key = "d", kind = "monster", text = "Defeat patrol",
          current = 0, required = 1, numFulfilled = 0, numRequired = 1 },
      } },
      [11] = { onQuest = true, objectives = {
        { index = 1, key = "c", kind = "item", text = "Unrelated loot",
          current = 0, required = 1, numFulfilled = 0, numRequired = 1 },
      } },
    }
    local stops, missing, err, unmapped = library.QuestStopCollector.Collect(
      { 10, 11 }, {}, {
        getQuestTaskData = function(id) return plans[id] end,
        getQuestSnapshot = function(id) return snapshots[id] end,
        displayTitle = function(id) return "Quest " .. id end,
        candidatePoint = rules.CandidatePoint,
        getObjectiveData = function() return nil end,
        getQuestLevelProvider = function()
          return {
            GetQuest = function(_, questID)
              return questID == 10 and { questLevel = 45 } or nil
            end,
          }
        end,
        questXPReward = function() return 0, 10 end,
        questXPDetail = function() return "0 XP" end,
      })
    Harness.assertNotNil(stops, err)
    local loot, patrol, turnIn
    for _, stop in ipairs(stops) do
      if stop.questID == 10 and stop.kind == "objective"
        and stop.questObjectiveIndex == 2 then loot = stop end
      if stop.questID == 10 and stop.kind == "objective"
        and stop.questObjectiveIndex == 3 then patrol = stop end
      if stop.questID == 10 and stop.kind == "turnin" then turnIn = stop end
    end
    Harness.assertNotNil(loot,
      "an unresolved item should use its same-quest hand-in as an assumed route point")
    Harness.assertTrue(loot.assumedQuestHandIn)
    Harness.assertEqual(handIn.x, loot.points[1].x)
    Harness.assertEqual(handIn.y, loot.points[1].y)
    Harness.assertNotNil(patrol)
    Harness.assertNil(patrol.assumedSiblingObjective)
    Harness.assertEqual("Patrol", patrol.points[1].targetName)
    Harness.assertEqual(25, patrol.questStartPoints[1].x)
    Harness.assertNotNil(turnIn,
      "the quest hand-in remains routeable after its objective gets an assumed location")
    local unresolvedLoot
    for _, row in ipairs(unmapped) do
      if row.task and row.task.questID == 10
        and row.task.questObjectiveIndex == 2 then
        unresolvedLoot = row
      end
    end
    Harness.assertNil(unresolvedLoot,
      "the routable item objective should no longer remain in Unmapped Tasks")
    local unrelated
    for _, row in ipairs(unmapped) do
      if row.task and row.task.questID == 11
        and row.task.kind == "objective" then unrelated = row end
    end
    Harness.assertNotNil(unrelated, "another quest cannot supply the fallback")
    Harness.assertTrue(missing > 0)
  end)

  Harness.test("shared item progress uses only the supplied count and objective", function()
    local isolated = {}
    loadAddonChunk("QuestObjectiveRules.lua", isolated)
    local goal = { kind = "item", id = 6010, count = 4 }
    local objective = { current = 2, required = 3 }
    local count, required, satisfied = isolated.QuestObjectiveRules.ItemProgress(
      goal, objective, 1)
    Harness.assertEqual(2, count)
    Harness.assertEqual(3, required)
    Harness.assertFalse(satisfied)
    count, required, satisfied = isolated.QuestObjectiveRules.ItemProgress(goal, objective, 3)
    Harness.assertEqual(3, count)
    Harness.assertTrue(satisfied)
  end)

  Harness.test("world-object item sources are used only when nothing else supplies the item", function()
    local isolated = {}
    loadAddonChunk("QuestObjectiveRules.lua", isolated)
    local itemCandidates = isolated.QuestObjectiveRules.ItemSourceCandidates
    -- Silver Bar (quest 2199): QuestieDB lists only chests, but it is auctionable.
    local chest = { c = 0, x = 10, y = 20, targetName = "Battered Chest" }
    local silverBar = {
      questieObjectDropPoints = { chest },
      auctionHousePoints = { { c = 0, x = 50, y = 50, targetName = "Auctioneer" } },
    }
    local all = { "auctionHouse", "farming", "crafting" }
    local points = itemCandidates(silverBar, all,
      { { c = 0, x = 10, y = 20, targetName = "Battered Chest" } })
    Harness.assertEqual(1, #points, "the catalog's copy of the chest is dropped too")
    Harness.assertEqual("auctionHouse", points[1].itemSourceCategory)

    local mobDrop = { questieObjectDropPoints = { chest },
      questieMobDropPoints = { { c = 0, x = 30, y = 40 } } }
    points = itemCandidates(mobDrop, all)
    Harness.assertEqual(1, #points)
    Harness.assertEqual(30, points[1].x, "mob drops win over chests")

    points = itemCandidates({ questieObjectDropPoints = { chest } }, all, { chest })
    Harness.assertEqual(1, #points, "a chest-only item still has a location")
    Harness.assertEqual("farming", points[1].itemSourceCategory)
    points = itemCandidates({ questieObjectDropPoints = { chest } }, {})
    Harness.assertEqual(0, #points, "no selected source disables object fallbacks")
  end)

  Harness.test("task icons vary by quest objective kind", function()
    local iconForStep = ToDo.QuestRoute.IconForStep
    Harness.assertEqual("Interface\\Icons\\INV_Sword_04",
      iconForStep({ kind = "objective", objectiveTaskType = "kill" }))
    Harness.assertEqual("Interface\\Icons\\INV_Misc_Bag_08",
      iconForStep({ kind = "objective", objectiveTaskType = "collect" }))
    Harness.assertEqual("Interface\\Icons\\INV_Misc_Map_01",
      iconForStep({ kind = "objective" }),
      "unclassified objectives keep the generic objective icon")
    Harness.assertEqual("Interface\\GossipFrame\\AvailableQuestIcon",
      iconForStep({ kind = "availableQuest" }),
      "non-objective task icons remain unchanged")
  end)

  Harness.test("legacy quest logs provide titles, completion, and objective progress", function()
    local legacyClient = {
      GetNumQuestLogEntries = function() return 2 end,
      GetQuestLogTitle = function(index)
        if index == 1 then
          return "Header", 0, 0, true, false, nil, nil, nil
        end
        return "Old Quest", 10, 0, false, false, true, 0, 8401
      end,
      GetNumQuestLeaderBoards = function(index) return index == 2 and 1 or 0 end,
      GetQuestLogLeaderBoard = function(objectiveIndex, questIndex)
        Harness.assertEqual(1, objectiveIndex)
        Harness.assertEqual(2, questIndex)
        return "Kill 2 gnolls", "monster", false
      end,
    }
    local previousClient = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", legacyClient)
    local callOK, snapshot, snapshotError = pcall(
      ToDo.QuestRoute.QuestLogSnapshot, 8401, { goals = {} })
    ToDo.Ports.Set("wow", previousClient)
    Harness.assertTrue(callOK, snapshot)
    Harness.assertTrue(type(snapshot) == "table", snapshotError)
    Harness.assertEqual("Old Quest", snapshot.title)
    Harness.assertTrue(snapshot.onQuest)
    Harness.assertTrue(snapshot.complete)
    Harness.assertEqual("Kill 2 gnolls", snapshot.objectives[1].text)
    Harness.assertEqual("monster", snapshot.objectives[1].kind)
    Harness.assertFalse(snapshot.objectives[1].finished)
  end)

  Harness.test("objective candidate locations cluster within 50 yards by default", function()
    local anchor = { c = 0, x = 0, y = 0, name = "anchor" }
    local nearby = { c = 0, x = 50, y = 0, name = "nearby" }
    local chained = { c = 0, x = 100, y = 0, name = "chained" }
    local otherContinent = { c = 1, x = 50, y = 0, name = "other continent" }
    local representatives = objectiveAPI.ClusterPoints({
      anchor, nearby, chained, otherContinent,
    })
    local selected = {}
    for _, point in ipairs(representatives) do selected[point] = true end

    Harness.assertEqual(3, #representatives)
    Harness.assertTrue(selected[anchor] or selected[nearby])
    Harness.assertTrue(selected[chained])
    Harness.assertTrue(selected[otherContinent])
  end)

  Harness.test("objective clustering radius is configurable and can be disabled", function()
    local anchor = { c = 0, x = 0, y = 0 }
    local nearby = { c = 0, x = 75, y = 0 }

    Harness.assertEqual(50, objectiveAPI.NormalizeClusterRadius(nil))
    Harness.assertEqual(0, objectiveAPI.NormalizeClusterRadius(-5))
    Harness.assertEqual(1000, objectiveAPI.NormalizeClusterRadius(1200))
    Harness.assertEqual(2, #objectiveAPI.ClusterPoints({ anchor, nearby }))
    Harness.assertEqual(1, #objectiveAPI.ClusterPoints({ anchor, nearby }, 100))
    Harness.assertEqual(2, #objectiveAPI.ClusterPoints({ anchor, nearby }, 0))
  end)

  Harness.test("bag changes update item-objective completion thresholds", function()
    local goal = { kind = "item", id = 6010, count = 2 }
    local objective = { current = 0, required = 2 }

    local count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(0, count)
    Harness.assertEqual(2, required)
    Harness.assertFalse(satisfied)

    player:SetBagCount(6010, 1)
    count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(1, count)
    Harness.assertEqual(2, required)
    Harness.assertFalse(satisfied)

    player:SetBagCount(6010, 2)
    count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(2, count)
    Harness.assertTrue(satisfied)
  end)

  Harness.test("item objective progress reads the current bag count", function()
    local traceState = ToDo.RouteEventTraceState
    local previousSnapshot = traceState.bagInventorySnapshot
    local previousGetItemCount = player.GetItemCount
    local liveCount = 5
    player.GetItemCount = function() return liveCount end
    traceState.bagInventorySnapshot = { [6010] = 5 }

    local goal = { kind = "item", id = 6010, count = 6 }
    local objective = { current = 5, required = 6 }
    local count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(5, count)
    Harness.assertEqual(6, required)
    Harness.assertFalse(satisfied)

    traceState.bagInventorySnapshot = { [6010] = 5 }
    liveCount = 6
    count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(6, count)
    Harness.assertEqual(6, required)
    Harness.assertTrue(satisfied)

    traceState.bagInventorySnapshot = previousSnapshot
    player.GetItemCount = previousGetItemCount
  end)

  Harness.test("quest objective completion supports structured and textual progress", function()
    Harness.assertTrue(objectiveAPI.IsComplete({ finished = true }))
    Harness.assertTrue(objectiveAPI.IsComplete({ current = 3, required = 3 }))
    Harness.assertTrue(objectiveAPI.IsComplete({ text = "Items: 2/2" }))
    Harness.assertFalse(objectiveAPI.IsComplete({ current = 1, required = 2 }))
    Harness.assertFalse(objectiveAPI.IsComplete({ text = "Items: 1/2" }))
  end)

  Harness.test("quest objective labels refresh embedded counters from live progress", function()
    local label, progress = objectiveAPI.Details({
      text = "Defeat 0/5 enemies",
      current = 3,
      required = 5,
    })
    Harness.assertEqual("Defeat 3/5 enemies", label)
    Harness.assertNil(progress,
      "the inline counter should not be duplicated as a separate progress string")

    label, progress = objectiveAPI.Details({
      text = "Collect the tokens",
      current = 2,
      required = 5,
    })
    Harness.assertEqual("Collect the tokens", label)
    Harness.assertEqual("2/5", progress)
  end)

  Harness.test("partial quest progress refreshes inline counters without duplication", function()
    local step = {
      kind = "objective",
      questID = 94843,
      questObjectiveIndex = 1,
      objectiveText = "0.1 0/5 Sapling planted",
      objectiveCurrent = 0,
      objectiveRequired = 5,
      progressText = "4/5",
    }
    local updated, _, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
      { step, { kind = "objective", questID = 1022 } }, 1, {
        status = "progress",
        expected = { type = "completeQuestObjective" },
        actual = { current = 4, required = 5 },
      })
    Harness.assertTrue(applied)
    Harness.assertEqual("0.1 4/5 Sapling planted", updated[1].objectiveText)
    Harness.assertNil(updated[1].progressText,
      "progress already included in the objective label is not duplicated")
    Harness.assertEqual(1022, updated[2].questID)
  end)

  Harness.test("unchanged quest objective progress does not replace the route", function()
    local step = {
      kind = "objective",
      questID = 48,
      questObjectiveIndex = 1,
      objectiveText = "Find the spring",
      objectiveCurrent = 0,
      objectiveRequired = 1,
      progressText = "0/1",
    }
    local route = { step, { kind = "objective", questID = 1022 } }
    local updated, nextIndex, applied =
      ToDo.RouteActionConfirmation.ApplyToRoute(route, 1, {
        status = "progress",
        expected = { type = "completeQuestObjective" },
        actual = {
          current = 0,
          required = 1,
          text = "Find the spring",
        },
      })

    Harness.assertFalse(applied)
    Harness.assertEqual(route, updated)
    Harness.assertEqual(1, nextIndex)
  end)

  Harness.test("partial progress updates a matching non-first quest task in place", function()
    local first = {
      kind = "objective",
      questID = 94678,
      questObjectiveIndex = 1,
      objectiveText = "0/8 Redridge Mystics",
      objectiveCurrent = 0,
      objectiveRequired = 8,
    }
    local second = {
      kind = "objective",
      questID = 94678,
      questObjectiveIndex = 2,
      objectiveText = "0/8 Redridge Trappers",
      objectiveCurrent = 0,
      objectiveRequired = 8,
    }
    local route = { first, second, { kind = "objective", questID = 2000 } }
    local updated, count, applied =
      ToDo.RouteActionConfirmation.ApplyPartialObjectiveProgress(route, {
        addedQuestIDs = {},
        removedQuestIDs = {},
        changedQuestIDs = { [94678] = true },
        quests = {},
        objectives = {{
          questID = 94678,
          objectiveID = 2,
          previous = {
            type = "monster", text = "0/8 Redridge Trappers",
            numFulfilled = 0, numRequired = 8, finished = false,
          },
          current = {
            type = "monster", text = "1/8 Redridge Trappers",
            numFulfilled = 1, numRequired = 8, finished = false,
          },
        }},
      })

    Harness.assertTrue(applied)
    Harness.assertEqual(1, count)
    Harness.assertEqual(3, #updated)
    Harness.assertEqual(first, updated[1], "the unrelated first task is preserved")
    Harness.assertEqual("1/8 Redridge Trappers", updated[2].objectiveText)
    Harness.assertEqual(1, updated[2].objectiveCurrent)
    Harness.assertEqual(2000, updated[3].questID)
    Harness.assertEqual("0/8 Redridge Trappers", second.objectiveText,
      "the existing route snapshot is not mutated")
  end)

  Harness.test("partial objective update rejects completion and unrelated text changes", function()
    local step = {
      kind = "objective",
      questID = 94678,
      questObjectiveIndex = 2,
      objectiveText = "0/8 Redridge Trappers",
      objectiveCurrent = 0,
      objectiveRequired = 8,
    }
    local base = {
      addedQuestIDs = {},
      removedQuestIDs = {},
      changedQuestIDs = { [94678] = true },
      quests = {},
      objectives = {{
        questID = 94678,
        objectiveID = 2,
        previous = {
          type = "monster", text = "0/8 Redridge Trappers",
          numFulfilled = 0, numRequired = 8, finished = false,
        },
        current = {
          type = "monster", text = "8/8 Redridge Trappers",
          numFulfilled = 8, numRequired = 8, finished = true,
        },
      }},
    }
    local unchanged, _, applied =
      ToDo.RouteActionConfirmation.ApplyPartialObjectiveProgress({ step }, base)
    Harness.assertFalse(applied, "completed objectives must use the existing refresh path")
    Harness.assertEqual(step, unchanged[1])

    base.objectives[1].current = {
      type = "monster", text = "1/8 A different objective",
      numFulfilled = 1, numRequired = 8, finished = false,
    }
    unchanged, _, applied =
      ToDo.RouteActionConfirmation.ApplyPartialObjectiveProgress({ step }, base)
    Harness.assertFalse(applied, "non-counter text changes must use the existing refresh path")
    Harness.assertEqual(step, unchanged[1])
  end)

  Harness.test("partial progress accepts labels that show a count without a fraction", function()
    local step = {
      kind = "objective",
      questID = 95792,
      questObjectiveIndex = 1,
      objectiveText = "Cinderscale Whelps slain: 0",
      objectiveCurrent = 0,
      objectiveRequired = 8,
    }
    local updated, _, applied =
      ToDo.RouteActionConfirmation.ApplyPartialObjectiveProgress({ step }, {
        addedQuestIDs = {},
        removedQuestIDs = {},
        changedQuestIDs = { [95792] = true },
        quests = {},
        objectives = {{
          questID = 95792,
          objectiveID = 1,
          previous = {
            type = "monster", text = "Cinderscale Whelps slain: 0",
            numFulfilled = 0, numRequired = 8, finished = false,
          },
          current = {
            type = "monster", text = "Cinderscale Whelps slain: 1",
            numFulfilled = 1, numRequired = 8, finished = false,
          },
        }},
      })

    Harness.assertTrue(applied)
    Harness.assertEqual("Cinderscale Whelps slain: 1", updated[1].objectiveText)
    Harness.assertEqual("1/8", updated[1].progressText)
  end)

  Harness.test("confirmed route actions mutate tasks before reordering remaining stops", function()
    local confirmation = ToDo.RouteActionConfirmation
    local client
    local questLog = {
      GetNumQuestLogEntries = function()
        return client.actionState.activeQuests[101] and 1 or 0
      end,
      GetInfo = function(index)
        if index ~= 1 or not client.actionState.activeQuests[101] then return nil end
        return { questID = 101, isHeader = false }
      end,
      GetQuestObjectives = function(questID)
        local objective = client.actionState.questObjectives[questID][1]
        return {{
          type = "monster",
          text = "Defeat two targets",
          numFulfilled = objective.current,
          numRequired = objective.required,
          finished = objective.complete,
        }}
      end,
      IsComplete = function(questID)
        return client.actionState.questReadyToTurnIn[questID] == true
      end,
    }
    client = fixtures.FakeWoWClient.new({
      quests = { [101] = true },
      questObjectives = {
        [101] = { [1] = { current = 0, required = 2, complete = false } },
      },
      api = { C_QuestLog = questLog },
    })
    local tracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    local firedEvent
    client:On("QUEST_WATCH_UPDATE", function(eventName)
      firedEvent = eventName
    end)
    client:ApplyAction({
      type = "completeQuestObjective",
      questID = 101,
      objectiveID = 1,
      required = 2,
    })
    Harness.assertEqual("QUEST_WATCH_UPDATE", firedEvent)
    local changed, diff = tracker:Observe(client)
    Harness.assertTrue(changed)
    local step = {
      kind = "objective",
      questID = 101,
      questObjectiveIndex = 1,
      objectiveCurrent = 0,
      objectiveRequired = 2,
    }
    local result = confirmation.ObserveQuest(
      step, firedEvent, 101, diff, tracker.snapshot)
    result.actual.questComplete = true
    local route, _, applied = confirmation.ApplyToRoute({
      step,
      { kind = "turnin", questID = 101, futureTurnIn = true },
      {
        kind = "objective",
        questID = 202,
        questObjectiveIndex = 1,
        points = { { c = 0, x = 10, y = 0 } },
      },
    }, 1, result, {
      { kind = "turnin", questID = 101, points = { { c = 0, x = 100, y = 0 } } },
    })
    Harness.assertTrue(applied)
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertNil(route[1].futureTurnIn)
    Harness.assertEqual("objective", route[2].kind)
    local remaining, _, removed = confirmation.ApplyToRoute({
      step,
      { kind = "objective", questID = 202 },
    }, 1, result)
    Harness.assertTrue(removed)
    Harness.assertEqual(1, #remaining)
    Harness.assertEqual(202, remaining[1].questID)

    local ordered = ToDo.RouteOrdering.ReorderAfterAction(
      route, { c = 0, x = 0, y = 0 }, {}, result,
      function(from, to) return math.abs(from.x - to.x) + math.abs(from.y - to.y) end)
    Harness.assertEqual(202, ordered[1].questID)
    Harness.assertEqual(101, ordered[2].questID)

    local unchanged, _, mismatchApplied = confirmation.ApplyToRoute(
      route, 1, { status = "mismatch" })
    Harness.assertFalse(mismatchApplied)
    Harness.assertEqual(route, unchanged)
    Harness.assertFalse(ToDo.RouteEventPolicy.ShouldRefresh(
      "QUEST_WATCH_UPDATE", { questSources = true }, true, diff))
    Harness.assertFalse(ToDo.RouteEventPolicy.ShouldRefresh(
      "QUEST_WATCH_UPDATE", { questSources = true }, true, diff, true),
      "in-place route reconciliation suppresses duplicate source evaluation")
  end)

  Harness.test("turn-in confirmation advances a known route only after the quest log changes", function()
    local client = fixtures.FakeWoWClient.new({
      quests = { [101] = true },
      questObjectives = {
        [101] = { [1] = {
          text = "Defeat two targets",
          current = 2,
          required = 2,
          complete = true,
        } },
      },
      questReadyToTurnIn = { [101] = true },
    })
    local tracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    local route = {
      { kind = "turnin", questID = 101 },
      { kind = "objective", questID = 202, questObjectiveIndex = 1 },
    }
    local generation, buildCount, sortCount, handledCount = 0, 0, 0, 0
    local lifecycle = {}
    function lifecycle:ScheduleRefresh()
      generation = generation + 1
      return generation
    end
    function lifecycle:IsRefreshCurrent(value) return value == generation end
    function lifecycle:TakePendingRefresh() return nil end
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = ToDo.RouteEventPolicy,
      enabled = function()
        return { questSources = true, availableQuests = true }
      end,
      canRun = function() return true end,
      isBuilding = function() return false end,
      after = function(_, callback) callback(); return true end,
      build = function()
        buildCount = buildCount + 1
        table.sort(route, function(first, second)
          return tostring(first.kind) < tostring(second.kind)
        end)
        sortCount = sortCount + 1
      end,
    })

    local turnInResult
    client:On("QUEST_TURNED_IN", function(eventName, questID)
      local changed, diff = tracker:ObserveEvent(eventName, client, questID)
      local result = ToDo.RouteActionConfirmation.ObserveQuest(
        route[1], eventName, questID, diff, tracker.snapshot)
      turnInResult = result
      local routeActionHandled = false
      if result and result.status == "confirmed" then
        local updatedRoute, _, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
          route, 1, result)
        if applied then
          route = updatedRoute
          routeActionHandled = true
          handledCount = handledCount + 1
        end
      end
      if not routeActionHandled then
        coordinator:OnEvent(eventName, false, "Quest turned in", changed, diff)
      end
    end)

    client:Emit("QUEST_TURNED_IN", 101)

    Harness.assertEqual(0, handledCount)
    Harness.assertNil(turnInResult)
    Harness.assertEqual(2, #route)
    client:TurnInQuest(101)

    Harness.assertEqual(1, handledCount)
    Harness.assertEqual("confirmed", turnInResult.status)
    Harness.assertFalse(turnInResult.actual.questLogStillActive)
    Harness.assertEqual(0, buildCount)
    Harness.assertEqual(0, sortCount)
    Harness.assertEqual(1, #route)
    Harness.assertEqual("objective", route[1].kind)
    Harness.assertEqual(202, route[1].questID)
  end)

  Harness.test("completing the first known quest objective advances its planned hand-in without rebuilding", function()
    local client = fixtures.FakeWoWClient.new({
      quests = { [101] = true },
      questObjectives = {
        [101] = { [1] = {
          text = "Defeat two targets",
          current = 0,
          required = 2,
          complete = false,
        } },
      },
    })
    local tracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))

    local route = {
      {
        kind = "objective",
        questID = 101,
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 2,
        routeKey = "quest-objective:101:1",
      },
      {
        kind = "turnin",
        questID = 101,
        routeKey = "quest-turnin:101",
        futureTurnIn = true,
      },
      { kind = "objective", questID = 202, questObjectiveIndex = 1 },
    }
    local generation, buildCount, sortCount, handledCount = 0, 0, 0, 0
    local lifecycle = {}
    function lifecycle:ScheduleRefresh()
      generation = generation + 1
      return generation
    end
    function lifecycle:IsRefreshCurrent(value) return value == generation end
    function lifecycle:TakePendingRefresh() return nil end
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = ToDo.RouteEventPolicy,
      enabled = function()
        return { questSources = true, availableQuests = true }
      end,
      canRun = function() return true end,
      isBuilding = function() return false end,
      after = function(_, callback) callback(); return true end,
      build = function()
        buildCount = buildCount + 1
        table.sort(route, function(first, second)
          return tostring(first.kind) < tostring(second.kind)
        end)
        sortCount = sortCount + 1
      end,
    })

    local function onQuestEvent(eventName)
      local changed, diff = tracker:Observe(client)
      local result = ToDo.RouteActionConfirmation.ObserveQuest(
        route[1], eventName, nil, diff, tracker.snapshot)
      local routeActionHandled = false
      if result then
        local updatedRoute, _, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
          route, 1, result, {
            { kind = "turnin", questID = 101, routeKey = "quest-turnin:101" },
          })
        if applied then
          route = updatedRoute
          routeActionHandled = true
          handledCount = handledCount + 1
        end
      end
      if not routeActionHandled then
        coordinator:OnEvent(eventName, false, "Quest objective completed", changed, diff)
      end
    end

    client:On("QUEST_WATCH_UPDATE", onQuestEvent)
    client:On("QUEST_LOG_UPDATE", onQuestEvent)
    client:ApplyAction({
      type = "completeQuestObjective",
      questID = 101,
      objectiveID = 1,
      required = 2,
    })

    Harness.assertEqual(1, handledCount)
    Harness.assertEqual(0, buildCount)
    Harness.assertEqual(0, sortCount)
    Harness.assertEqual(2, #route)
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertEqual(101, route[1].questID)
    Harness.assertNil(route[1].futureTurnIn)
    Harness.assertEqual("objective", route[2].kind)
    Harness.assertEqual(202, route[2].questID)
  end)

  Harness.test("completing a quest upgrades its planned hand-in without duplicating it", function()
    local confirmation = ToDo.RouteActionConfirmation
    local route, nextIndex, applied = confirmation.ApplyToRoute({
      { kind = "objective", questID = 101, questObjectiveIndex = 1 },
      {
        kind = "turnin",
        questID = 101,
        futureTurnIn = true,
        requiredStopKeys = { "quest-objective:101:1:1" },
      },
      { kind = "objective", questID = 202, questObjectiveIndex = 1 },
    }, 1, {
      status = "confirmed",
      expected = { type = "completeQuestObjective", questID = 101 },
    }, {
      { kind = "turnin", questID = 101, routeKey = "quest-turnin:101" },
    })

    Harness.assertTrue(applied)
    Harness.assertEqual(1, nextIndex)
    Harness.assertEqual(2, #route)
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertNil(route[1].futureTurnIn)
    Harness.assertEqual("quest-turnin:101", route[1].routeKey)
    Harness.assertEqual(202, route[2].questID)
  end)

  Harness.test("target button tries each safe mob name in order", function()
    local names = ToDo.Targeting.NamesForStep({
      point = { targetName = "Crag Crawler" },
      mobTargetNames = {
        "Murloc",
        "Crag Crawler",
        "Gnoll; /stopmacro",
        "Bandit\n/run",
        "Worgen",
      },
      mobTargetName = "Murloc",
    })
    Harness.assertEqual(3, #names)
    Harness.assertEqual("Crag Crawler", names[1])
    Harness.assertEqual("Murloc", names[2])
    Harness.assertEqual("Worgen", names[3])

    local macroText, triedNames = ToDo.Targeting.MacroText(names)
    Harness.assertEqual("/cleartarget\n/targetexact Crag Crawler\n"
      .. "/targetexact [noexists][dead] Murloc\n"
      .. "/targetexact [noexists][dead] Worgen\n"
      .. "/cleartarget [dead]", macroText)
    Harness.assertEqual(3, #triedNames)
  end)

  Harness.test("target macro includes every enemy available for the focused objective", function()
    local names = ToDo.Targeting.NamesForStep({
      point = { targetName = "Selected Wolf", locationEntityType = "enemy" },
      routeCandidates = {
        { targetName = "Selected Wolf", locationEntityType = "enemy" },
        { targetName = "Alternate Wolf", locationEntityType = "enemy" },
        { targetName = "Quest Chest", locationEntityType = "object" },
        { targetName = "Nearby Guard", locationEntityType = "npc" },
      },
    })
    Harness.assertEqual("Selected Wolf,Alternate Wolf", table.concat(names, ","))
    local macroText = ToDo.Targeting.MacroText(names)
    Harness.assertStringContains(macroText, "/targetexact Selected Wolf")
    Harness.assertStringContains(macroText, "Alternate Wolf")
    Harness.assertNil(macroText:find("Quest Chest", 1, true))
    Harness.assertNil(macroText:find("Nearby Guard", 1, true))

    names = ToDo.Targeting.NamesForStep({
      points = { { targetName = "Alternate Bear", locationEntityType = "enemy" } },
    })
    Harness.assertEqual("Alternate Bear", table.concat(names, ","))
  end)

  Harness.test("target macro skips completed focused objectives", function()
    local function point(x, name)
      return { c = 0, x = x, y = 0, targetName = name,
        locationEntityType = "enemy" }
    end
    local focused = {
      kind = "objective", questID = 30, questObjectiveIndex = 1,
      routeKey = "quest-objective:30:1", objectiveSatisfied = true,
      point = point(10, "Completed wolf"), mobTargetName = "Completed wolf",
    }
    local pending = {
      kind = "objective", questID = 30, questObjectiveIndex = 2,
      routeKey = "quest-objective:30:2",
      point = point(20, "Pending wolf"), mobTargetName = "Pending wolf",
    }
    local projection = { state = { activeQuests = { [30] = true } } }
    local function snapshot()
      return {
        onQuest = true, complete = false,
        objectives = {
          { finished = false, numFulfilled = 6, numRequired = 6 },
          { finished = false, numFulfilled = 1, numRequired = 6 },
        },
      }
    end
    local names = ToDo.Targeting.NamesForRoute({ focused, pending }, 1, false,
      point(0, "Player"), projection, snapshot)
    Harness.assertEqual("Pending wolf", table.concat(names, ","))

    focused.objectiveSatisfied = nil
    names = ToDo.Targeting.NamesForRoute({ focused }, 1, false,
      point(0, "Player"), projection, snapshot)
    Harness.assertEqual(0, #names,
      "the live quest snapshot must suppress a stale completed objective row")
  end)

  Harness.test("target macro skips focused objectives for inactive quests", function()
    local point = { c = 0, x = 10, y = 0, targetName = "Stale wolf",
      locationEntityType = "enemy" }
    local step = {
      kind = "objective", questID = 1057, questObjectiveIndex = 1,
      routeKey = "quest-objective:1057:1", point = point,
      mobTargetName = "Stale wolf",
    }
    local projection = { state = { activeQuests = {}, completedQuests = {} } }
    local names = ToDo.Targeting.NamesForRoute({ step }, 1, false,
      { c = 0, x = 0, y = 0 }, projection, function()
        return {
          onQuest = false, complete = false,
          objectives = { { finished = false } },
        }
      end)
    Harness.assertEqual(0, #names,
      "an objective target is not actionable after its quest leaves the quest log")
  end)

  Harness.test("auto-target includes only nearby actionable task candidates", function()
    local function point(x, name)
      return { c = 0, x = x, y = 0, targetName = name,
        locationEntityType = "enemy" }
    end
    local steps = {
      { kind = "objective", questID = 30, questObjectiveIndex = 1,
        routeKey = "completed-objective", point = point(10, "Completed wolf") },
      { kind = "objective", questID = 31, questObjectiveIndex = 1,
        routeKey = "future-objective", futureQuestStage = true,
        futureUntilAccepted = true, point = point(20, "Future wolf") },
      { kind = "objective", questID = 32, questObjectiveIndex = 1,
        routeKey = "pending-objective", point = point(30, "Pending wolf") },
    }
    local projection = { state = {
      activeQuests = { [30] = true, [32] = true }, completedQuests = {},
    } }
    local names = ToDo.Targeting.NamesForRoute(steps, 1, false,
      point(0, "Player"), projection, function(questID)
        if questID == 30 then
          return { onQuest = true, complete = false,
            objectives = { { finished = true } } }
        elseif questID == 31 then
          return { onQuest = false, complete = false, objectives = {} }
        end
        return { onQuest = true, complete = false,
          objectives = { { finished = false } } }
      end)
    Harness.assertEqual("Pending wolf", table.concat(names, ","))
  end)

  Harness.test("auto-target uses Questie mob spawns instead of route markers", function()
    local steps = {
      { routeKey = "route-prerequisite", kind = "travel" },
      {
        kind = "objective", questID = 33, questObjectiveIndex = 1,
        objectiveTaskType = "kill", routeKey = "questie-kill-objective",
        requiredStopKeys = { "route-prerequisite" },
        routeCandidates = {
          { c = 0, x = 20, y = 0, targetName = "Questie area marker" },
        },
        mobTargetPoints = {
          { c = 0, x = 350, y = 0, targetName = "QuestieDB Wolf Spawn",
            locationEntityType = "enemy", recordID = 5240 },
        },
      },
      {
        kind = "objective", questID = 34, questObjectiveIndex = 1,
        objectiveTaskType = "collect",
        routeCandidates = {
          { c = 0, x = 20, y = 0, targetName = "Unclassified item marker" },
        },
      },
    }
    local projection = { state = { activeQuests = { [33] = true, [34] = true } } }
    local names = ToDo.Targeting.NamesForRoute(steps, 1, false,
      { c = 0, x = 0, y = 0 }, projection, function()
        return {
          onQuest = true, complete = false,
          objectives = { { finished = false, numFulfilled = 0, numRequired = 1 } },
        }
      end)
    Harness.assertEqual("QuestieDB Wolf Spawn", table.concat(names, ","))
  end)

  Harness.test("macro targeting remains nearest-first and independent of nav mode", function()
    local function point(x, name)
      return { c = 0, x = x, y = 0, targetName = name,
        locationEntityType = "enemy" }
    end
    local steps = {
      { kind = "objective", questID = 40, questObjectiveIndex = 1,
        routeKey = "nearby-objective", point = point(10, "Nearby wolf") },
      { kind = "objective", questID = 41, questObjectiveIndex = 1,
        routeKey = "manual-objective", point = point(1000, "Manual distant wolf") },
    }
    local projection = { state = {
      activeQuests = { [40] = true, [41] = true }, completedQuests = {},
    } }
    local function snapshot()
      return { onQuest = true, complete = false,
        objectives = { { finished = false } } }
    end
    local previousRouteKey = ToDo.Navigation.manualRouteKey
    ToDo.Navigation.manualRouteKey = "manual-objective"
    local names = ToDo.Targeting.NamesForRoute(steps, 1, false,
      point(0, "Player"), projection, snapshot)
    ToDo.Navigation.manualRouteKey = previousRouteKey
    Harness.assertEqual("Nearby wolf", table.concat(names, ","),
      "manual navigation selection must not override distance-ranked macro targeting")
  end)

  Harness.test("manual navigation selection toggles independently", function()
    local navigation = ToDo.Navigation
    local previousKey = navigation.manualRouteKey
    local previousCategory = navigation.manualSourceCategory
    local previousSourceStepIndex = navigation.manualSourceStepIndex
    local previousTaskListMode = ToDo._taskListMode
    local previousTaskListSteps = ToDo._taskListSteps
    navigation.manualRouteKey = nil
    navigation.manualSourceCategory = nil
    navigation.manualSourceStepIndex = nil
    local first = { routeKey = "first-manual-task" }
    local second = { routeKey = "second-manual-task" }
    ToDo._taskListMode = true
    ToDo._taskListSteps = { first, second }
    local ok, selected = navigation.ToggleManualTask(first)
    Harness.assertTrue(ok)
    Harness.assertTrue(selected)
    Harness.assertTrue(navigation.IsManualTaskSelected(first))

    ok, selected = navigation.ToggleManualTask(second)
    Harness.assertTrue(ok)
    Harness.assertTrue(selected)
    Harness.assertFalse(navigation.IsManualTaskSelected(first))
    Harness.assertTrue(navigation.IsManualTaskSelected(second))

    ok, selected = navigation.ToggleManualTask(second)
    Harness.assertTrue(ok)
    Harness.assertFalse(selected)
    Harness.assertFalse(navigation.IsManualTaskSelected(second))
    navigation.manualRouteKey = previousKey
    navigation.manualSourceCategory = previousCategory
    navigation.manualSourceStepIndex = previousSourceStepIndex
    ToDo._taskListMode = previousTaskListMode
    ToDo._taskListSteps = previousTaskListSteps
  end)

  Harness.test("target macro follows a provisional route during BnB search", function()
    local step = { mobTargetNames = { "Venture Co. Agent" } }
    local provisionalRoute = { step, routeBuildProvisional = true }
    local names = ToDo.Targeting.NamesForRoute(provisionalRoute, 1, true)
    Harness.assertEqual(1, #names)
    Harness.assertEqual("Venture Co. Agent", names[1])

    local unfinishedRoute = { step }
    Harness.assertEqual(0, #ToDo.Targeting.NamesForRoute(unfinishedRoute, 1, true),
      "do not target from an old route before a provisional route is available")
  end)

  Harness.test("target macro includes actionable nearby tasks beyond the route window", function()
    local function point(x, name, continent)
      return { c = continent or 0, x = x, y = 0, targetName = name,
        locationEntityType = "npc" }
    end
    local route = {
      { kind = "availableQuest", point = point(900, "Current") },
      { kind = "objective", questID = 2,
        point = { c = 0, x = 100, y = 0, targetName = "Wolf", locationEntityType = "enemy" },
        mobTargetName = "Wolf" },
      { kind = "availableQuest", questID = 3, point = point(150, "Giver") },
      { kind = "turnin", questID = 4, point = point(200, "Finisher") },
      { kind = "availableQuest", questID = 5, point = point(20, "Future"),
        requiredStopKeys = { "blocked" } },
      { kind = "objective", questID = 6, point = point(10, "Future mob"),
        mobTargetName = "Future mob", futureUntilAccepted = true },
      { kind = "availableQuest", questID = 7, point = point(401, "Too far") },
      { kind = "availableQuest", questID = 8, point = point(10, "Other continent", 1) },
      { kind = "turnin", questID = 9, point = point(30, "Not ready") },
      { kind = "objective", questID = 10, routeKey = "blocked",
        point = point(50, "Done mob"), mobTargetName = "Done mob",
        objectiveSatisfied = true },
      { kind = "availableQuest", questID = 11, point = point(400, "Boundary") },
      { kind = "availableQuest", questID = 12, point = point(5, "Beyond window") },
    }
    -- A pending prerequisite may be farther down than the target's search window.
    route[13] = { routeKey = "blocked", kind = "objective" }
    local available = { [3] = true, [5] = true, [7] = true, [8] = true,
      [11] = true, [12] = true }
    local projection = { availability = { available = available },
      state = { activeQuests = { [2] = true, [4] = true, [9] = true } } }
    local function snapshot(id)
      if id == 2 or id == 9 then return { onQuest = true, complete = false } end
      if id == 4 then return { onQuest = true, complete = true } end
      return { onQuest = false, complete = false }
    end
    local names = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(0, "Player"), projection, snapshot)
    Harness.assertEqual("Beyond window,Wolf,Giver,Finisher,Boundary",
      table.concat(names, ","))
    local macro = ToDo.Targeting.MacroText(names)
    Harness.assertNil(macro:find("Current", 1, true))
    Harness.assertStringContains(macro, "Wolf")
    Harness.assertStringContains(macro, "Giver")
    Harness.assertTrue(#macro <= 255)
  end)

  Harness.test("target macro searches nearby actionable targets across quests", function()
    local function point(x, name)
      return { c = 0, x = x, y = 0, targetName = name,
        locationEntityType = "enemy" }
    end
    local route = {
      { kind = "objective", questID = 20, routeKey = "quest-20-focused",
        point = point(0, "Focused wolf"), mobTargetName = "Focused wolf" },
      { kind = "objective", questID = 21, routeKey = "quest-21",
        point = point(10, "Other quest wolf"), mobTargetName = "Other quest wolf" },
      { kind = "objective", questID = 20, routeKey = "quest-20-next",
        point = point(20, "Same quest wolf"), mobTargetName = "Same quest wolf" },
    }
    local projection = { state = { activeQuests = { [20] = true, [21] = true } } }
    local names = ToDo.Targeting.NamesForRoute(route, 1, false,
      { c = 0, x = 0, y = 0 }, projection, function(questID)
        return { onQuest = questID == 20 or questID == 21, complete = false }
      end)
    Harness.assertEqual("Focused wolf,Other quest wolf,Same quest wolf",
      table.concat(names, ","))
  end)

  Harness.test("target macro records quest context for each nearby target", function()
    local function point(x, name)
      return { c = 0, x = x, y = 0, targetName = name,
        locationEntityType = "enemy" }
    end
    local route = {
      { kind = "objective", questID = 20, questTitle = "The Felbeast Hunt",
        routeKey = "quest-20", point = point(10, "Felbeast") },
      { kind = "objective", questID = 21,
        routeKey = "quest-21", point = point(20, "Felbeast") },
    }
    local projection = { state = { activeQuests = { [20] = true, [21] = true } } }
    local names, _, contexts = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(0, "Player"), projection, function()
        return { onQuest = true, complete = false }
      end)

    Harness.assertEqual("Felbeast", table.concat(names, ","))
    Harness.assertEqual("The Felbeast Hunt",
      contexts.Felbeast.questLabels[1])
    Harness.assertEqual("Quest #21", contexts.Felbeast.questLabels[2])
  end)

  Harness.test("target macro uses nearby spawn identity and current quest state", function()
    local function point(x, name, entity)
      return { c = 0, x = x, y = 0, targetName = name,
        locationEntityType = entity }
    end
    local route = {
      { kind = "objective", futureUntilAccepted = true, point = point(0, "Blocked", "enemy") },
      { kind = "objective", questID = 20, point = point(600, "Far wolf", "enemy"),
        routeCandidates = {
          point(600, "Far wolf", "enemy"), point(50, "Nearby wolf", "enemy"),
          point(60, "Nearby wolf", "enemy"), point(30, "Crate", "object"),
        } },
      { kind = "availableQuest", questID = 21, point = point(40, "Chest", "object") },
      { kind = "availableQuest", questID = 22, point = point(30, "Not available", "npc") },
      { kind = "availableQuest", questID = 23, point = point(500, "Far giver", "npc"),
        routeCandidates = { point(80, "Near giver", "npc") } },
      { kind = "objective", questID = 24, preQuestCollectible = true,
        point = point(10, "Completed drop", "enemy") },
      { kind = "objective", questID = 25,
        point = point(10, "Dungeon mob", "enemy") },
      { kind = "objective", questID = 26, questObjectiveIndex = 1,
        point = point(10, "Finished objective", "enemy") },
      { kind = "objective", questID = 27,
        point = point(10, "Unknown quest state", "enemy") },
    }
    route[7].point.questieDungeonEntrance = true
    local projection = { availability = { available = { [21] = true, [23] = true } },
      state = { activeQuests = { [20] = true, [25] = true },
        completedQuests = { [24] = true } } }
    local function snapshot(id)
      if id == 26 then
        return { onQuest = true, complete = false, objectives = { { finished = true } } }
      end
      if id == 27 then return nil, "quest log unavailable" end
      return { onQuest = id == 20 or id == 25, complete = false }
    end
    local names = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(0, "Player", "npc"), projection, snapshot)
    Harness.assertEqual("Nearby wolf,Near giver", table.concat(names, ","))
    local farNames = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(1000, "Player", "npc"), projection, snapshot)
    Harness.assertEqual("Far wolf", table.concat(farNames, ","))
    projection.availability = nil
    names = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(0, "Player", "npc"), projection, snapshot)
    Harness.assertEqual("Nearby wolf", table.concat(names, ","))
  end)

  Harness.test("target macro uses the loaded Task List availability projection", function()
    local targeting = ToDo.Targeting
    local oldTaskListMode, oldTaskListSteps =
      ToDo._taskListMode, ToDo._taskListSteps
    local oldProjection = ToDo.AvailableQuest.projection
    local oldInputGet = ToDo.RoutePlannerInputSnapshot.Get
    local oldQuestSnapshot = ToDo.QuestRoute.QuestLogSnapshot
    local oldButton, oldButtonBody = targeting.button, targeting.buttonBody
    local oldHUD, oldUpdateHUD, oldHUDError =
      targeting.hud, targeting.UpdateHUD, targeting.lastHUDError
    local oldSyncButton, oldSyncSavedMacro = targeting.SyncButton, targeting.SyncSavedMacro
    local oldSetWatcherActive, oldDiagnostic = targeting.SetWatcherActive, ToDo.LogDiagnostic
    local actualMacro, hudState
    local point = {
      c = 0, x = 10, y = 10,
      targetName = "Riverpaw Runt",
      locationEntityType = "enemy",
    }

    ToDo._taskListMode = true
    ToDo._taskListSteps = {
      { kind = "availableQuest", questID = 123,
        questTitle = "The Riverpaw Threat", points = { point } },
    }
    ToDo.AvailableQuest.projection = {}
    ToDo.RoutePlannerInputSnapshot.Get = function()
      return {
        planningContext = {
          availableQuestProjection = {
            availability = { available = { [123] = true } },
            state = { activeQuests = {} },
          },
        },
      }
    end
    ToDo.QuestRoute.QuestLogSnapshot = function()
      return { onQuest = false, complete = false }
    end
    targeting.button = {}
    targeting.hud = {}
    targeting.SyncButton = function(body)
      actualMacro = body
      return true
    end
    targeting.UpdateHUD = function(_, names, skippedCount, _, targetContexts)
      hudState = { names = names, skippedCount = skippedCount,
        targetContexts = targetContexts }
      return true
    end
    targeting.SyncSavedMacro = function() return true, 1, true end
    targeting.SetWatcherActive = function() return true end
    ToDo.LogDiagnostic = function() end

    local ok, failure = pcall(function()
      targeting.UpdateSavedMacro({ c = 0, x = 10, y = 10 })
      Harness.assertStringContains(actualMacro, "/targetexact Riverpaw Runt")
      Harness.assertEqual("Riverpaw Runt", hudState.names[1])
      Harness.assertEqual(0, hudState.skippedCount)
      Harness.assertEqual("The Riverpaw Threat",
        hudState.targetContexts["Riverpaw Runt"].questLabels[1])
    end)

    ToDo._taskListMode, ToDo._taskListSteps = oldTaskListMode, oldTaskListSteps
    ToDo.AvailableQuest.projection = oldProjection
    ToDo.RoutePlannerInputSnapshot.Get = oldInputGet
    ToDo.QuestRoute.QuestLogSnapshot = oldQuestSnapshot
    targeting.button, targeting.buttonBody = oldButton, oldButtonBody
    targeting.hud, targeting.UpdateHUD = oldHUD, oldUpdateHUD
    targeting.lastHUDError = oldHUDError
    targeting.SyncButton, targeting.SyncSavedMacro = oldSyncButton, oldSyncSavedMacro
    targeting.SetWatcherActive, ToDo.LogDiagnostic = oldSetWatcherActive, oldDiagnostic
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("target button clears stale targets without a saved tar macro", function()
    local targeting = ToDo.Targeting
    local oldButton, oldBody, oldSync = targeting.button, targeting.buttonBody,
      targeting.SyncSavedMacro
    local oldWatcher, oldWatcherOnUpdate, oldWatcherActive =
      targeting.watcher, targeting.watcherOnUpdate, targeting.watcherActive
    local oldDiagnostic, oldPosition = ToDo.LogDiagnostic, ToDo.WorldContext.Player
    local oldPositionError, oldMacroError = targeting.lastPositionError,
      targeting.lastMacroSyncError
    local button = {}
    function button:SetAttribute(key, value) self[key] = value end
    local ok, failure = pcall(function()
      targeting.button, targeting.buttonBody = button, "old target"
      targeting.SyncSavedMacro = function() return false, 'No macro named "tar".' end
      ToDo.LogDiagnostic = function() end
      ToDo.WorldContext.Player = function() return { c = 0, x = 0, y = 0 } end
      targeting.UpdateSavedMacro()
      Harness.assertEqual("/stopmacro", button.macrotext)
    end)
    targeting.button, targeting.buttonBody, targeting.SyncSavedMacro = oldButton, oldBody, oldSync
    targeting.watcher, targeting.watcherOnUpdate, targeting.watcherActive =
      oldWatcher, oldWatcherOnUpdate, oldWatcherActive
    if oldWatcher and type(oldWatcher.SetScript) == "function" then
      oldWatcher:SetScript("OnUpdate",
        oldWatcherActive and oldWatcherOnUpdate or nil)
    end
    ToDo.LogDiagnostic, ToDo.WorldContext.Player = oldDiagnostic, oldPosition
    targeting.lastPositionError, targeting.lastMacroSyncError = oldPositionError, oldMacroError
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("target macro stays within the secure macro length limit", function()
    local names = {}
    for index = 1, 20 do
      names[index] = "Mob " .. string.rep("x", 15) .. tostring(index)
    end
    local macroText, triedNames, skippedNames = ToDo.Targeting.MacroText(names)
    Harness.assertTrue(#macroText <= 255)
    Harness.assertTrue(#triedNames < #names)
    Harness.assertEqual(#names, #triedNames + skippedNames)
  end)

  Harness.test("route source cache reuses clean sources and returns fresh stops", function()
    local cache = ToDo.RouteSourceCache
    local key, fetchCount = "objective-progress-cache-spec", 0
    local function collect(title, x)
      fetchCount = fetchCount + 1
      return {
        stops = {
          { objectiveText = title, points = { { c = 0, x = x, y = 2 } } },
        },
      }
    end

    local first, _, firstRefreshed = cache.Get(key, nil, "Cache test",
      function() return collect("original", 1) end, nil, false)
    Harness.assertTrue(firstRefreshed)
    first.stops[1].objectiveText = "mutated"
    first.stops[1].points[1] = { c = 0, x = 9, y = 9 }

    local second, _, secondRefreshed = cache.Get(key, {}, "Cache test",
      function() return collect("unexpected", 3) end, nil, false)
    Harness.assertFalse(secondRefreshed)
    Harness.assertEqual(1, fetchCount)
    Harness.assertEqual("original", second.stops[1].objectiveText)
    Harness.assertEqual(1, second.stops[1].points[1].x)

    local updated, _, updatedRefreshed = cache.Get(key, { [key] = true }, "Cache test",
      function() return collect("updated", 4) end, nil, false)
    Harness.assertTrue(updatedRefreshed)
    Harness.assertEqual(2, fetchCount)
    Harness.assertEqual("updated", updated.stops[1].objectiveText)

  end)

  Harness.test("route source refresh queue preserves coalesced and in-flight events", function()
    local cache = ToDo.RouteSourceCache
    cache.pending = {}
    cache.Queue({ questObjectives = true })
    local inFlight = cache.Take()
    Harness.assertTrue(inFlight.questObjectives)

    cache.Queue({ classSkills = true })
    cache.Finish(inFlight, false)
    local retried = cache.Take()
    Harness.assertTrue(retried.questObjectives)
    Harness.assertTrue(retried.classSkills)

    cache.Queue(nil)
    Harness.assertNil(cache.Take())
    cache.pending = {}
  end)
end
