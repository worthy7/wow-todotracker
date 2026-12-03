return function(Harness, ToDo, loadAddonChunk, testStates, RouteSearchComparison)
  Harness.test("plan targets produce the matching runtime goal plan", function()
    local PlanTarget = ToDo.PlanTarget
    local defaultTarget = PlanTarget.Normalize()
    Harness.assertEqual(PlanTarget.ALL_TASKS, defaultTarget.mode)

    local target = PlanTarget.SetMode(defaultTarget, PlanTarget.REACH_LEVEL)
    target = PlanTarget.SetLevel(target, 42)
    local runtimePlan = PlanTarget.BuildRuntimeGoalPlan(target, {
      planningHorizonLevels = 2,
    })
    Harness.assertEqual(1, #runtimePlan.goals)
    Harness.assertEqual(ToDo.GoalModel.TYPE_LEVEL, runtimePlan.goals[1].type)
    Harness.assertEqual(42, runtimePlan.goals[1].target)
    Harness.assertEqual(2, runtimePlan.planningHorizonLevels)
    Harness.assertNil(runtimePlan.constraints)

    local allTaskPlan = PlanTarget.BuildRuntimeGoalPlan(defaultTarget, {})
    Harness.assertEqual(0, #allTaskPlan.goals)
    Harness.assertEqual(0, allTaskPlan.planningHorizonLevels)
  end)

  loadAddonChunk("QuestXPProjection.lua", ToDo)
  loadAddonChunk("QuestAvailability.lua", ToDo)
  loadAddonChunk("QuestStopCollector.lua", ToDo)
  loadAddonChunk("BestRouteTemplate.lua", ToDo)
  loadAddonChunk("GoalPlanner.lua", ToDo)
  loadAddonChunk("PlayerStateProvider.lua", ToDo)
  ToDo.RouteObjective = {
    TRAVEL_TIME = "travelTime",
    XP_PER_TRAVEL_TIME = "xpPerTravelTime",
  }

  local Goals = ToDo.GoalModel
  local Planner = ToDo.GoalPlanner
  local PlayerState = ToDo.PlayerStateProvider

  Harness.test("objective locations are fixed from their quest start", function()
    local origin = { c = 0, x = 0, y = 0 }
    local playerNearest = { c = 0, x = 10, y = 0 }
    local questStartNearest = { c = 0, x = 90, y = 0 }
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      worldPosition = origin,
      quests = { [1] = { active = true } },
      completedQuests = { [1] = false },
      questObjectives = {
        [1] = { [1] = { current = 0, required = 1, complete = false } },
      },
      questReadyToTurnIn = { [1] = false },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = { [1] = false } })
    local function makeRoute()
      return {
        {
          kind = "objective",
          questID = 1,
          questLevel = 10,
          questObjectiveIndex = 1,
          objectiveCurrent = 0,
          objectiveRequired = 1,
          routeKey = "quest-objective:1:1",
          points = { playerNearest, questStartNearest },
          questStartPoints = { { c = 0, x = 100, y = 0 } },
          estimatedTaskSeconds = 10,
        },
      }
    end
    local function travelTime(from, to)
      return math.abs(to.x - from.x)
    end
    local staticRoute = makeRoute()
    local staticResult, _, staticError = Planner.SearchRoute(
      staticRoute, { goals = {} }, state, origin, travelTime,
      { requireAllTasks = true })
    Harness.assertNotNil(staticResult, staticError)
    Harness.assertEqual(90, staticResult[1].point.x)
    Harness.assertNil(staticRoute[1].point, "search must not mutate source tasks")

    local dynamicResult, _, dynamicError = Planner.SearchRoute(
      makeRoute(), { goals = {} }, state, origin, travelTime, {
        requireAllTasks = true,
        objectiveLocationPolicy = "dynamic",
        closestStopPoint = function(_, fromPoint)
          return math.abs(playerNearest.x - fromPoint.x)
              < math.abs(questStartNearest.x - fromPoint.x)
            and playerNearest or questStartNearest
        end,
      })
    Harness.assertNotNil(dynamicResult, dynamicError)
    Harness.assertEqual(10, dynamicResult[1].point.x)
  end)

  Harness.test("best-route templates reconcile saved keys to current tasks", function()
    local template = {
      schemaVersion = 1,
      best = {
        costSeconds = 120,
        routeKeys = { "task:second", "task:missing", "task:first" },
        steps = {
          { routeKey = "task:second" },
          { routeKey = "task:missing" },
          {
            routeKey = "task:first",
            point = { c = 1, x = 0.3, y = 0.4, recordID = 77 },
            hearthstoneBefore = true,
          },
        },
      },
    }
    local first = {
      routeKey = "task:first", kind = "objective",
      point = { c = 1, x = 0.1, y = 0.2, recordID = 77 },
    }
    local current = {
      first,
      {
        routeKey = "task:new",
        kind = "objective",
        points = { { c = 1, x = 0.6, y = 0.7 } },
        routeCandidates = { { c = 1, x = 0.6, y = 0.7 } },
      },
      {
        routeKey = "task:second",
        kind = "turnin",
        point = { c = 1, x = 0.1, y = 0.1 },
      },
      hearthstoneAvailable = true,
    }

    local candidate, stats, err =
      ToDo.BestRouteTemplate.Reconcile(template, current)
    Harness.assertNotNil(candidate, err)
    Harness.assertEqual(2, stats.matchedSteps)
    Harness.assertEqual(1, stats.missingSavedSteps)
    Harness.assertEqual(1, stats.currentOnlySteps)
    Harness.assertEqual(1, stats.missingSelectedPointSteps)
    Harness.assertEqual("task:second", candidate[1].routeKey)
    Harness.assertEqual("task:first", candidate[2].routeKey)
    Harness.assertEqual("task:new", candidate[3].routeKey)
    Harness.assertEqual(0.3, candidate[2].point.x)
    Harness.assertEqual(0.1, first.point.x, "reconciliation must not mutate live tasks")
    Harness.assertTrue(candidate[2].hearthstoneBefore)
    Harness.assertTrue(candidate.hearthstoneAvailable)

    local invalid = {
      schemaVersion = 1,
      best = {
        costSeconds = 10,
        routeKeys = { "task:first" },
        steps = { { routeKey = "task:other" } },
      },
    }
    local rejected, _, validationError =
      ToDo.BestRouteTemplate.Reconcile(invalid, current)
    Harness.assertNil(rejected)
    Harness.assertStringContains(validationError, "match its route key")
  end)

  Harness.test("all-task search uses saved route order only to break ties", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      worldPosition = origin,
      quests = {
        [1] = { active = true },
        [2] = { active = true },
      },
      completedQuests = { [1] = false, [2] = false },
      questObjectives = {
        [1] = { [1] = { current = 0, required = 1, complete = false } },
        [2] = { [1] = { current = 0, required = 1, complete = false } },
      },
      questReadyToTurnIn = { [1] = false, [2] = false },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = { [1] = false, [2] = false } })
    local route = {
      {
        kind = "objective", questID = 1, questLevel = 10,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:1:1", point = origin,
        estimatedTaskSeconds = 10,
      },
      {
        kind = "objective", questID = 2, questLevel = 10,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:2:1", point = origin,
        estimatedTaskSeconds = 10,
      },
    }
    local result, _, err = Planner.SearchRoute(route, { goals = {} }, state,
      origin, function() return 0 end, {
        requireAllTasks = true,
        preferredRouteKeys = { "quest-objective:2:1", "quest-objective:1:1" },
      })
    Harness.assertNotNil(result, err)
    Harness.assertEqual("quest-objective:2:1", result[1].routeKey)
  end)

  Harness.test("goal search defers yields requested by partial publication", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      worldPosition = origin,
      quests = { [1] = { active = true }, [2] = { active = true } },
      completedQuests = { [1] = false, [2] = false },
      questObjectives = {
        [1] = { [1] = { current = 0, required = 1, complete = false } },
        [2] = { [1] = { current = 0, required = 1, complete = false } },
      },
      questReadyToTurnIn = { [1] = false, [2] = false },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = { [1] = false, [2] = false } })
    local route = {
      {
        kind = "objective", questID = 1, questLevel = 10,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:1:1", point = origin,
      },
      {
        kind = "objective", questID = 2, questLevel = 10,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:2:1", point = origin,
      },
    }
    local partialPublished, yieldStack = false, nil
    local worker = coroutine.create(function()
      return Planner.SearchRoute(route, { goals = {} }, state, origin,
        function() return 0 end, {
          requireAllTasks = true,
          partialEveryDepth = 1,
          onPartialSolution = function()
            partialPublished = true
            return true
          end,
          onSearchWork = function()
            return false, partialPublished
          end,
          onSearchYield = function()
            yieldStack = debug.traceback()
            coroutine.yield("search checkpoint")
          end,
        })
    end)
    local resumed, value = coroutine.resume(worker)
    Harness.assertTrue(resumed, tostring(value))
    Harness.assertEqual("search checkpoint", value)
    Harness.assertTrue(partialPublished)
    Harness.assertFalse(yieldStack:find("reportPartial", 1, true) ~= nil,
      "the callback-requested yield must wait until partial publication unwinds")
  end)

  Harness.test("offline quest profile enforces tiers, travel-only scoring, and incumbent resume", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      worldPosition = origin,
      quests = {
        [1] = { active = true },
        [2] = { active = true },
        [3] = { active = true },
        [4] = { active = true },
      },
      completedQuests = {
        [1] = false, [2] = false, [3] = false, [4] = false,
      },
      questObjectives = {
        [1] = { [1] = { current = 0, required = 1, complete = false } },
        [2] = { [1] = { current = 0, required = 1, complete = false } },
        [3] = { [1] = { current = 0, required = 1, complete = false } },
        [4] = { [1] = { current = 0, required = 1, complete = false } },
      },
      questReadyToTurnIn = {
        [1] = false, [2] = false, [3] = false, [4] = false,
      },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 10,
      completedQuests = {
        [1] = false, [2] = false, [3] = false, [4] = false,
      },
    })
    local route = {
      {
        kind = "objective", questID = 1, questLevel = 1,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:1:1",
        point = { c = 0, x = 20, y = 0 }, estimatedTaskSeconds = 100,
      },
      {
        kind = "objective", questID = 2, questLevel = 1,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:2:1",
        point = { c = 0, x = 10, y = 0 }, estimatedTaskSeconds = 1000,
      },
      {
        kind = "objective", questID = 3, questLevel = 2,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:3:1",
        point = origin, estimatedTaskSeconds = 1,
      },
      {
        kind = "objective", questID = 4,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:4:1",
        point = origin, estimatedTaskSeconds = 1,
      },
    }
    local function travelTime(from, to)
      return math.abs(from.x - to.x)
    end
    local options = {
      requireAllTasks = true,
      strictQuestLevelTiers = true,
      taskTimeWeight = 0,
    }
    local result, info, err = Planner.SearchRoute(
      route, { goals = {} }, state, origin, travelTime, options)
    Harness.assertNotNil(result, err)
    Harness.assertEqual(1, result[1].questLevel)
    Harness.assertEqual(1, result[2].questLevel)
    Harness.assertEqual(2, result[3].questLevel)
    Harness.assertNil(result[4].questLevel,
      "unknown Questie levels are deferred until known tiers finish")
    Harness.assertTrue(result.estimatedTaskSeconds > 0)
    Harness.assertEqual(result.estimatedTravelSeconds, info.bestEstimatedSeconds)

    local incumbent = {}
    for _, stop in ipairs(result) do
      incumbent[#incumbent + 1] = {
        routeKey = stop.routeKey,
        hearthstone = stop.hearthstoneBefore == true,
        estimatedTravelSeconds = stop.estimatedTravelSeconds,
        estimatedTaskSeconds = stop.estimatedTaskSeconds,
      }
    end
    local savedSteps = {}
    for _, stop in ipairs(result) do
      local savedStep = {}
      for key, value in pairs(stop) do savedStep[key] = value end
      savedStep.savedIncumbentTravelSeconds = stop.estimatedTravelSeconds
      savedStep.savedIncumbentTaskSeconds = stop.estimatedTaskSeconds
      savedSteps[#savedSteps + 1] = savedStep
    end
    local revalidated, revalidationError = Planner.ValidateRoute(
      savedSteps, { goals = {} }, state, origin, function() return nil end, {
        requireAllTasks = true,
        tasks = route,
        strictQuestLevelTiers = true,
        allowSavedIncumbentCosts = true,
        initialXPState = ToDo.QuestXPProjection.CreateState(10, 0,
          ToDo.QuestXPProjection.XPToNextLevel(10), 60),
      })
    Harness.assertNotNil(revalidated, revalidationError)
    Harness.assertEqual(result.estimatedTravelSeconds,
      revalidated.estimatedTravelSeconds)

    local initialIncumbentEvent, mapLocationsEvent
    local resumed, resumedInfo, resumeError = Planner.SearchRoute(
      route, { goals = {} }, state, origin, travelTime, {
        requireAllTasks = true,
        strictQuestLevelTiers = true,
        taskTimeWeight = 0,
        initialIncumbent = incumbent,
        maxExpansions = 1,
        initialXPState = ToDo.QuestXPProjection.CreateState(10, 0,
          ToDo.QuestXPProjection.XPToNextLevel(10), 60),
        onSearchEvent = function(event)
          if event.type == "mapLocations" then
            mapLocationsEvent = event
          elseif event.type == "incumbent" and event.initialIncumbent then
            initialIncumbentEvent = event
          end
        end,
      })
    Harness.assertNotNil(resumed, resumeError)
    Harness.assertTrue(resumedInfo.initialIncumbentUsed)
    Harness.assertTrue(mapLocationsEvent.initialIncumbentUsed)
    Harness.assertNil(mapLocationsEvent.initialIncumbentError)
    Harness.assertNotNil(initialIncumbentEvent)
    Harness.assertEqual(10, initialIncumbentEvent.path[1].playerLevelBefore)
    Harness.assertEqual(0, initialIncumbentEvent.path[1].playerXPBefore)
    Harness.assertEqual(result.estimatedTravelSeconds, resumedInfo.bestEstimatedSeconds)
    Harness.assertEqual(result[1].routeKey, resumed[1].routeKey)

    local invalidTierIncumbent = {}
    for _, stepIndex in ipairs({ 3, 1, 2, 4 }) do
      local stop = result[stepIndex]
      invalidTierIncumbent[#invalidTierIncumbent + 1] = {
        routeKey = stop.routeKey,
        hearthstone = stop.hearthstoneBefore == true,
        estimatedTravelSeconds = stop.estimatedTravelSeconds,
        estimatedTaskSeconds = stop.estimatedTaskSeconds,
      }
    end
    local invalidTierMapEvent
    Planner.SearchRoute(route, { goals = {} }, state, origin, travelTime, {
      requireAllTasks = true,
      strictQuestLevelTiers = true,
      taskTimeWeight = 0,
      initialIncumbent = invalidTierIncumbent,
      maxExpansions = 1,
      initialXPState = ToDo.QuestXPProjection.CreateState(10, 0,
        ToDo.QuestXPProjection.XPToNextLevel(10), 60),
      onSearchEvent = function(event)
        if event.type == "mapLocations" then invalidTierMapEvent = event end
      end,
    })
    Harness.assertNotNil(invalidTierMapEvent)
    Harness.assertNotNil(invalidTierMapEvent.initialIncumbentError)
    Harness.assertNotNil(invalidTierMapEvent.initialIncumbentTracePath)
    Harness.assertEqual(#invalidTierIncumbent,
      #invalidTierMapEvent.initialIncumbentTracePath)
    Harness.assertNotNil(
      invalidTierMapEvent.initialIncumbentTracePath[1].playerLevelBefore)

    local scalingRoute = {
      {
        kind = "objective", questID = 3, questLevel = 11,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "strict-static:3", point = origin,
      },
      {
        kind = "objective", questID = 1, questLevel = 10,
        questLevelDynamic = true,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "strict-scaling:1",
        point = { c = 0, x = 100, y = 0 },
      },
    }
    local scalingOptions = {
      requireAllTasks = true,
      strictQuestLevelTiers = true,
      taskTimeWeight = 0,
      questLevelForStop = function(stop, node)
        if stop.questLevelDynamic then return node.state.level end
        return stop.questLevel
      end,
    }
    local scalingResult, _, scalingError = Planner.SearchRoute(
      scalingRoute, { goals = {} }, state, origin, travelTime, scalingOptions)
    Harness.assertNotNil(scalingResult, scalingError)
    Harness.assertEqual("strict-scaling:1", scalingResult[1].routeKey,
      "the dynamic quest uses the current simulated level, not its stored snapshot")
    Harness.assertEqual("strict-static:3", scalingResult[2].routeKey)

    local scalingIncumbent = {}
    for _, stop in ipairs(scalingResult) do
      scalingIncumbent[#scalingIncumbent + 1] = {
        routeKey = stop.routeKey,
        hearthstone = stop.hearthstoneBefore == true,
      }
    end
    scalingOptions.initialIncumbent = scalingIncumbent
    scalingOptions.maxExpansions = 1
    local resumedScaling, scalingResumeInfo, scalingResumeError =
      Planner.SearchRoute(scalingRoute, { goals = {} }, state, origin,
        travelTime, scalingOptions)
    Harness.assertNotNil(resumedScaling, scalingResumeError)
    Harness.assertTrue(scalingResumeInfo.initialIncumbentUsed)
  end)

  Harness.test("strict quest tiers skip unavailable lower-level tasks", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 39,
      faction = "Alliance",
      simulationReady = true,
      activeQuests = { [36] = true },
      questObjectives = {
        [36] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local route = {
      {
        kind = "availableQuest",
        questID = 35,
        questLevel = 35,
        goalAvailabilityQuestID = 35,
        routeKey = "unavailable-level-35",
        point = origin,
        estimatedTaskSeconds = 1,
      },
      {
        kind = "objective",
        questID = 36,
        questLevel = 36,
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 1,
        routeKey = "available-level-36",
        point = origin,
        estimatedTaskSeconds = 1,
      },
    }

    for _, searchOrder in ipairs({ "input", "nearest" }) do
      local result, info, err = Planner.SearchRoute(route,
        { goals = {} }, state, origin, function() return 0 end, {
          requireAllTasks = true,
          strictQuestLevelTiers = true,
          taskTimeWeight = 0,
          searchOrder = searchOrder,
          initialAvailability = { available = {} },
        })
      Harness.assertNil(result)
      Harness.assertNotNil(info, err)
      Harness.assertEqual("deadEnd", info.status)
      Harness.assertEqual(1, info.deadEnd.depth,
        "the actionable higher-level task should be done before the dead end")
      Harness.assertEqual("available-level-36", info.deadEnd.lastRouteKey)
    end
  end)

  Harness.test("strict scaling quest tiers follow simulated level-ups", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
      activeQuests = { [601] = true, [602] = true },
      questObjectives = {
        [601] = { [1] = { current = 0, required = 1, complete = false } },
        [602] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local xpState = ToDo.QuestXPProjection.CreateState(1, 350, 400, 60)
    local dynamicLevels = {}
    local route, _, routeError = Planner.SearchRoute({
      {
        kind = "objective", routeKey = "static-level-one", questID = 601,
        questLevel = 1, questObjectiveIndex = 1, objectiveTaskType = "kill",
        objectiveCurrent = 0, objectiveCurrentKnown = true, objectiveRequired = 1,
        mobXPTargets = { { npcID = 6011, minLevel = 1, maxLevel = 1 } },
        point = { c = 0, x = 0, y = 0 },
      },
      {
        kind = "objective", routeKey = "scaling-quest", questID = 602,
        questLevel = 1, questLevelDynamic = true,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        point = { c = 0, x = 1, y = 0 },
      },
    }, Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(from.x - to.x) end, {
        requireAllTasks = true,
        strictQuestLevelTiers = true,
        taskTimeWeight = 0,
        searchOrder = "input",
        initialXPState = xpState,
        questLevelForStop = function(stop, node)
          if stop.questLevelDynamic then
            dynamicLevels[#dynamicLevels + 1] = node.state.level
            return node.state.level
          end
          return stop.questLevel
        end,
      })
    Harness.assertNotNil(route, routeError)
    Harness.assertEqual("static-level-one", route[1].routeKey)
    Harness.assertEqual("scaling-quest", route[2].routeKey)
    local observedLevelTwo = false
    for _, level in ipairs(dynamicLevels) do
      if level == 2 then observedLevelTwo = true end
    end
    Harness.assertTrue(observedLevelTwo,
      "the scaling quest tier must be recomputed after the first task levels up")
    Harness.assertEqual(1, state.level,
      "searching must not mutate the starting character level")
  end)

  Harness.test("benchmark action-candidate counts split incumbent phases", function()
    local counts = dofile(TESTS_DIR .. "\\benchmark_search_metrics.lua")
      .NewActionCandidateCounts()
    counts:ObserveCandidate({
      routeKey = "quest:1:objective", kind = "objective", task = "Quest 1",
    })
    counts:ObserveSolution({ expandedStates = 3 })
    counts:ObserveCandidate({
      routeKey = "quest:1:objective", kind = "objective", task = "Quest 1",
    })
    counts:ObserveCandidate({
      routeKey = "quest:2:turnin", kind = "turnin", task = "Quest 2",
    })
    counts:ObserveSolution({ expandedStates = 7 })
    counts:ObserveCandidate({
      routeKey = "quest:2:turnin", kind = "turnin", task = "Quest 2",
    })
    counts:ObserveCandidate({
      routeKey = "quest:2:turnin", kind = "turnin", task = "Quest 2",
    })

    local result = counts:Finish()
    Harness.assertEqual(5, result.totalCandidates)
    Harness.assertEqual(1, result.beforeFirstSolution)
    Harness.assertEqual(4, result.afterFirstSolution)
    Harness.assertEqual(2, result.afterLastImprovement)
    Harness.assertEqual(2, result.solutionImprovements)
    Harness.assertEqual(3, result.firstSolutionExpandedStates)
    Harness.assertEqual(7, result.lastImprovementExpandedStates)
    Harness.assertEqual("quest:2:turnin", result.actions[1].routeKey)
    Harness.assertEqual(2, result.actions[1].afterLastImprovement)
    Harness.assertEqual("turnin", result.kinds[1].kind)
    Harness.assertEqual(3, result.kinds[1].total)
  end)

  Harness.test("benchmark action expansions group by region and predecessor", function()
    local counts = dofile(TESTS_DIR .. "\\benchmark_search_metrics.lua")
      .NewActionExpansionCounts()
    counts:ObserveExpansion({
      routeKey = "quest:1:objective", kind = "objective", task = "Quest 1",
      predecessorRouteKey = "quest:2:turnin",
      fromZone = "Elwynn", toZone = "Westfall", expandedStates = 4,
    })
    counts:ObserveExpansion({
      routeKey = "quest:1:objective", kind = "objective", task = "Quest 1",
      predecessorRouteKey = "quest:2:turnin",
      fromZone = "Elwynn", toZone = "Westfall", expandedStates = 8,
    })
    counts:ObserveExpansion({
      routeKey = "quest:1:objective", kind = "objective", task = "Quest 1",
      fromZone = "Westfall", toZone = "Westfall", expandedStates = 12,
    })

    local result = counts:Finish()
    Harness.assertEqual("expandedActionBranches", result.metric)
    Harness.assertEqual(3, result.totalExpandedBranches)
    Harness.assertEqual(1, #result.actions)
    Harness.assertEqual("quest:1:objective", result.actions[1].routeKey)
    Harness.assertEqual(3, result.actions[1].total)
    Harness.assertEqual(2, #result.actions[1].transitions)
    Harness.assertEqual(2, result.actions[1].transitions[1].count)
    Harness.assertEqual("Elwynn", result.actions[1].transitions[1].fromZone)
    Harness.assertEqual("Westfall", result.actions[1].transitions[1].toZone)
    Harness.assertEqual("quest:2:turnin",
      result.actions[1].transitions[1].predecessorRouteKey)
    Harness.assertEqual("origin", result.actions[1].transitions[2].predecessorRouteKey)
  end)

  Harness.test("goal search stops before expansion for unverified tasks", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({ level = 10, simulationReady = true })
    local events = 0
    local result, info, err = Planner.SearchRoute({
      { kind = "availableQuest", routeKey = "quest:1", questID = 1,
        questTitle = "Island pickup", point = { c = 2991, x = 10, y = 10 } },
      { kind = "objective", routeKey = "quest:2", questID = 2,
        questTitle = "Other island", point = { c = 2991, x = 20, y = 20 },
        points = { origin } },
    }, { goals = {} }, state, origin, function(a, b)
      return a.c == b.c and 1 or 1000000000
    end, { requireAllTasks = true, onSearchEvent = function() events = events + 1 end })
    Harness.assertNil(result)
    Harness.assertEqual("travelPreflightFailed", info.status)
    Harness.assertEqual(0, info.expandedStates)
    Harness.assertEqual(2, #info.unverifiedTravelTasks)
    Harness.assertEqual(0, events)
    Harness.assertStringContains(err, "Island pickup")
    Harness.assertStringContains(err, "Other island")
  end)

  Harness.test("goal search stops when discovery adds unverified tasks", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true,
      activeQuests = { [61] = true }, questReadyToTurnIn = { [61] = true },
    })
    local result, info, err = Planner.SearchRoute({
      { kind = "turnin", routeKey = "turnin:61", questID = 61, point = origin },
    }, { goals = { { id = 1, type = Goals.TYPE_QUEST, target = 62 } } },
      state, origin, function(a, b) return a.c == b.c and 0 or 1000000000 end, {
        initialAvailability = { available = {} },
        discoverStops = function(projected, previous)
          if projected.completedQuests[61] then
            return { { kind = "availableQuest", routeKey = "accept:62", questID = 62,
              questTitle = "Discovered island quest", point = { c = 2991, x = 1, y = 1 } } },
              { available = { [62] = true } }
          end
          return {}, previous
        end,
      })
    Harness.assertNil(result)
    Harness.assertEqual("travelPreflightFailed", info.status)
    Harness.assertEqual(1, #info.unverifiedTravelTasks)
    Harness.assertStringContains(err, "Discovered island quest")
  end)

  Harness.test("same-giver precollection makes pickup and hand-in one search choice", function()
    local town = { c = 0, x = 0, y = 0 }
    local pickup = {
      kind = "availableQuest", questID = 1, sameGiver = true,
      routeKey = "accept:1", point = town, estimatedTaskSeconds = 3,
      precollectItemRequirements = {
        { objectiveID = 1, itemID = 9001, required = 2 },
      },
    }
    local collect = {
      kind = "objective", questID = 1, questObjectiveIndex = 1,
      routeKey = "collect:1", point = { c = 0, x = 10, y = 0 },
      preQuestCollectible = true, inventoryTracked = true,
      objectiveItemID = 9001, objectiveRequired = 2, estimatedTaskSeconds = 11,
    }
    local turnIn = {
      kind = "turnin", questID = 1, routeKey = "turnin:1",
      point = town, estimatedTaskSeconds = 7, futureUntilAccepted = true,
      requiredStopKeys = { "collect:1", "accept:1" },
      assumedConsumedItems = { { objectiveID = 1, itemID = 9001, required = 2 } },
    }
    local removed = ToDo.QuestStopCollector.PrepareSameGiverQuests(
      { pickup }, { collect, turnIn }, {}, { [1] = pickup.precollectItemRequirements }, {})
    Harness.assertNil(removed[pickup], "ordinary quests still need actual acceptance")
    Harness.assertEqual(turnIn.routeKey, pickup.pairedTurnInKey)
    local route = { pickup, collect, {
      kind = "classSkill", spellID = 5001, routeKey = "skill",
      point = town, requiredStopKeys = { pickup.routeKey },
    }, turnIn }
    local state = ToDo.ActionState.Create({ level = 10, simulationReady = true })
    local function travel(from, to) return math.abs(to.x - from.x) end
    for _, variant in ipairs({
      { algorithm = "depthFirst" },
      { algorithm = "aStar", seedWithGreedy = true },
    }) do
      local searched, info, searchError = Planner.SearchRoute(route,
        Goals.NormalizePlan(), state, town, travel, {
          requireAllTasks = true, maxDepth = 3,
          searchAlgorithm = variant.algorithm, seedWithGreedy = variant.seedWithGreedy,
        })
      Harness.assertNotNil(searched, searchError)
      Harness.assertEqual(4, #searched)
      Harness.assertEqual("collect:1", searched[1].routeKey)
      Harness.assertEqual("accept:1", searched[2].routeKey)
      Harness.assertEqual("turnin:1", searched[3].routeKey,
        "no other task can be inserted between acceptance and hand-in")
      Harness.assertEqual("skill", searched[4].routeKey)
      Harness.assertEqual(41, info.estimatedSeconds,
        "both interaction durations and the collection round trip are charged")
      Harness.assertEqual(0, searched[3].estimatedTravelSeconds)
      local replayed, _, _, replayError =
        Planner.ReplayRoutePrefix(searched, state, nil, #searched)
      Harness.assertNotNil(replayed, replayError)
      Harness.assertTrue(replayed.completedQuests[1])
      Harness.assertNil(replayed.activeQuests[1])
      Harness.assertNil(replayed.bagItems[9001])
      Harness.assertTrue(replayed.knownSpells[5001])
      local overflow, peak, issue =
        ToDo.ActionState.ValidateQuestLogCapacity({}, searched)
      Harness.assertNil(overflow)
      Harness.assertNil(issue)
      Harness.assertEqual(1, peak, "acceptance still temporarily needs a log slot")
    end
    local _, previewInfo, previewError = Planner.SearchRoute(route,
      Goals.NormalizePlan(), state, town, travel, {
        requireAllTasks = true, candidatePreview = true,
        candidatePreviewPrefix = {
          { routeKey = "collect:1", hearthstone = false },
          { routeKey = "accept:1", hearthstone = false },
        },
      })
    Harness.assertNil(previewError)
    Harness.assertEqual(1, #previewInfo.candidatePreview.candidates)
    Harness.assertEqual("turnin:1",
      previewInfo.candidatePreview.candidates[1].routeKey)

    local context = ToDo.GoalActionProvider.CreateContext(route)
    local held = {}
    for id = 100, 100 + ToDo.ActionState.MAX_QUEST_LOG_SIZE - 1 do held[id] = true end
    local full = ToDo.ActionState.Create({
      level = 10, simulationReady = true, activeQuests = held, bagItems = { [9001] = 2 },
    })
    local eligible = ToDo.GoalActionProvider.GetApplicableAction(pickup, 1,
      { state = full }, nil, context, { isDone = function(i) return i == 2 end })
    Harness.assertNil(eligible, "a full log blocks the real acceptance")
    eligible = ToDo.GoalActionProvider.GetApplicableAction(pickup, 1,
      { state = state }, nil, context, { isDone = function(i) return i == 2 end })
    Harness.assertNil(eligible, "lost items block acceptance even after a collection done bit")

    ToDo.QuestStopCollector.PrepareSameGiverQuests({ pickup }, {
      { kind = "turnin", questID = 1, routeKey = "turnin:1",
        futureUntilAccepted = true, requiredStopKeys = { "accept:1" } },
    }, {}, { [1] = pickup.precollectItemRequirements }, {})
    Harness.assertNil(pickup.pairedRequiredStopKeys,
      "cached pickups must not retain collection dependencies after items are already owned")
  end)

  Harness.test("same-giver pairing leaves mixed objectives and different givers unchanged", function()
    local pickups, stages, requirements = {}, {}, {}
    for id = 1, 3 do
      pickups[id] = { kind = "availableQuest", questID = id,
        routeKey = "accept:" .. id, sameGiver = id ~= 2 }
      requirements[id] = { { objectiveID = 1, itemID = 9000 + id, required = 1 } }
      stages[#stages + 1] = { kind = "objective", questID = id,
        preQuestCollectible = id ~= 1 }
      stages[#stages + 1] = { kind = "turnin", questID = id,
        routeKey = "turnin:" .. id, futureUntilAccepted = true }
    end
    ToDo.QuestStopCollector.PrepareSameGiverQuests(pickups, stages,
      { { task = { questID = 3 } } }, requirements, {})
    for _, pickup in ipairs(pickups) do
      Harness.assertNil(pickup.pairedTurnInKey,
        "mixed, different-giver, or unmapped quests must retain independent stages")
    end
  end)

  Harness.test("planner reserves shared items for both quest hand-ins", function()
    local point = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true, activeQuests = { [1] = true, [2] = true },
      bagItems = { [9001] = 8 }, questReadyToTurnIn = { [1] = true },
      questObjectives = {
        [1] = { [1] = { itemID = 9001, current = 8, required = 8, complete = true } },
        [2] = { [1] = { itemID = 9001, current = 0, required = 5, complete = false } },
      },
    })
    local tasks = {
      { kind = "objective", questID = 2, questObjectiveIndex = 1, routeKey = "objective:2",
        inventoryTracked = true, objectiveItemID = 9001, objectiveRequired = 5, point = point },
      { kind = "turnin", questID = 1, routeKey = "turnin:1", point = point,
        requiredStopKeys = { "objective:2" },
        assumedConsumedItems = { { itemID = 9001, required = 8 } } },
      { kind = "turnin", questID = 2, routeKey = "turnin:2", point = point,
        requiredStopKeys = { "turnin:1" },
        assumedConsumedItems = { { itemID = 9001, required = 5 } } },
    }
    local result, info, err = Planner.SearchRoute(tasks, { goals = {} }, state, point,
      function() return 0 end, { requireAllTasks = true })
    Harness.assertNotNil(result, err)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(3, #result)
    Harness.assertEqual(13, result[1].inventoryRequired)
    Harness.assertEqual(8, result[1].inventoryReservations[1])
    local final, _, _, replayError = Planner.ReplayRoutePrefix(result, state, nil, #result)
    Harness.assertNotNil(final, replayError)
    Harness.assertTrue(final.completedQuests[1])
    Harness.assertTrue(final.completedQuests[2])
    Harness.assertNil(final.bagItems[9001])
  end)

  Harness.test("planner counts shared items collected before accepting either quest", function()
    local point = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({ level = 10, simulationReady = true })
    local tasks = {
      { kind = "objective", questID = 1, questObjectiveIndex = 1, routeKey = "collect:1",
        preQuestCollectible = true, inventoryTracked = true,
        objectiveItemID = 9001, objectiveRequired = 8, point = point },
      { kind = "objective", questID = 2, questObjectiveIndex = 1, routeKey = "collect:2",
        preQuestCollectible = true, inventoryTracked = true, requiredStopKeys = { "collect:1" },
        objectiveItemID = 9001, objectiveRequired = 5, point = point },
      { kind = "availableQuest", questID = 1, routeKey = "accept:1", point = point,
        requiredStopKeys = { "collect:2" },
        precollectItemRequirements = { { objectiveID = 1, itemID = 9001, required = 8 } } },
      { kind = "availableQuest", questID = 2, routeKey = "accept:2", point = point,
        requiredStopKeys = { "accept:1" },
        precollectItemRequirements = { { objectiveID = 1, itemID = 9001, required = 5 } } },
      { kind = "turnin", questID = 1, routeKey = "turnin:1", point = point,
        requiredStopKeys = { "accept:2" },
        assumedConsumedItems = { { objectiveID = 1, itemID = 9001, required = 8 } } },
      { kind = "turnin", questID = 2, routeKey = "turnin:2", point = point,
        requiredStopKeys = { "turnin:1" },
        assumedConsumedItems = { { objectiveID = 1, itemID = 9001, required = 5 } } },
    }
    local result, info, err = Planner.SearchRoute(tasks, { goals = {} }, state, point,
      function() return 0 end, { requireAllTasks = true })
    Harness.assertNotNil(result, err)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(13, result[2].inventoryRequired)
    local collected, _, _, collectError = Planner.ReplayRoutePrefix(result, state, nil, 2)
    Harness.assertNotNil(collected, collectError)
    Harness.assertEqual(13, collected.bagItems[9001])
    local final, _, _, replayError = Planner.ReplayRoutePrefix(result, state, nil, #result)
    Harness.assertNotNil(final, replayError)
    Harness.assertTrue(final.completedQuests[1])
    Harness.assertTrue(final.completedQuests[2])
    Harness.assertNil(final.bagItems[9001])
  end)

  Harness.test("all-task route includes every loaded task", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true,
      activeQuests = { [1] = true, [2] = true, [3] = true },
      questReadyToTurnIn = { [1] = true, [2] = true, [3] = true },
    })
    local route = {
      { kind = "turnin", routeKey = "turnin:1", questID = 1,
        handInOnly = true, objectiveFree = true, point = { c = 0, x = 100, y = 0 },
        estimatedTaskSeconds = 600 },
      { kind = "turnin", routeKey = "turnin:2", questID = 2,
        handInOnly = true, objectiveFree = true, point = { c = 0, x = 10, y = 0 },
        estimatedTaskSeconds = 600 },
      { kind = "turnin", routeKey = "turnin:3", questID = 3,
        handInOnly = true, objectiveFree = true, point = { c = 0, x = 11, y = 0 },
        estimatedTaskSeconds = 600 },
    }
    local function travel(from, to) return math.abs(to.x - from.x) end
    local routeResult, info, searchError = Planner.SearchRouteWithExclusions(
      route, Goals.NormalizePlan(), state, origin, travel, {
        requireAllTasks = true,
        searchOrder = "input",
        removeExcluded = function(stops) return stops end,
        exclusionRevision = function() return 1 end,
      })

    Harness.assertNotNil(routeResult, searchError)
    Harness.assertEqual(3, #routeResult)
    Harness.assertTrue(info.exact)
    local included = {}
    for _, stop in ipairs(routeResult) do included[stop.routeKey] = true end
    Harness.assertTrue(included["turnin:1"])
    Harness.assertTrue(included["turnin:2"])
    Harness.assertTrue(included["turnin:3"])
  end)

  Harness.test("planner dead-ends when completed quests share insufficient items", function()
    local point = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true,
      activeQuests = { [1] = true, [2] = true }, bagItems = { [9001] = 8 },
      questReadyToTurnIn = { [1] = true, [2] = true },
      questObjectives = {
        [1] = { [1] = { current = 8, required = 8, complete = true } },
        [2] = { [1] = { current = 8, required = 8, complete = true } },
      },
    })
    local tasks = {
      { kind = "turnin", questID = 1, routeKey = "turnin:1", point = point,
        assumedConsumedItems = { { objectiveID = 1, itemID = 9001, required = 8 } } },
      { kind = "turnin", questID = 2, routeKey = "turnin:2", point = point,
        assumedConsumedItems = { { objectiveID = 1, itemID = 9001, required = 8 } } },
    }
    local result, info, err = Planner.SearchRoute(tasks, { goals = {} }, state, point,
      function() return 0 end, { requireAllTasks = true })
    Harness.assertNil(result)
    Harness.assertEqual("deadEnd", info.status)
    Harness.assertStringContains(err, "simulation failed: Quest objectives are not complete.")
  end)

  Harness.test("held items satisfy and hide a whole-quest collection step", function()
    local point = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true, bagItems = { [9001] = 5 },
    })
    local tasks = {
      { kind = "objective", questID = 2, questObjectiveIndex = 1, routeKey = "collect:2",
        preQuestCollectible = true, inventoryTracked = true, heldItemCompletes = true,
        objectiveItemID = 9001, objectiveRequired = 5, point = { c = 0, x = 50, y = 50 } },
      { kind = "availableQuest", questID = 2, routeKey = "accept:2", point = point,
        requiredStopKeys = { "collect:2" },
        precollectItemRequirements = { { objectiveID = 1, itemID = 9001, required = 5 } } },
      { kind = "turnin", questID = 2, routeKey = "turnin:2", point = point,
        requiredStopKeys = { "accept:2" },
        assumedConsumedItems = { { objectiveID = 1, itemID = 9001, required = 5 } } },
    }
    local result, _, err = Planner.SearchRoute(tasks, { goals = {} }, state, point,
      function(from, to) return math.abs(from.x - to.x) + math.abs(from.y - to.y) end,
      { requireAllTasks = true })
    Harness.assertNotNil(result, err)
    Harness.assertEqual("collect:2", result[1].routeKey)
    Harness.assertTrue(result[1].heldItemsCovered)
    Harness.assertTrue(result[1].objectiveSatisfied)
    Harness.assertEqual(0, result.estimatedTotalSeconds)
  end)

  Harness.test("route validation retains precollected future quest reservations", function()
    local point = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true, bagItems = { [9001] = 8 },
    })
    local tasks = {
      { kind = "objective", questID = 2, questObjectiveIndex = 1, routeKey = "collect:2",
        preQuestCollectible = true, inventoryTracked = true, objectiveItemID = 9001,
        objectiveRequired = 5, inventoryRequired = 13, inventoryReservations = { [1] = 8 },
        point = point },
      { kind = "availableQuest", questID = 1, routeKey = "accept:1", point = point,
        requiredStopKeys = { "collect:2" },
        precollectItemRequirements = { { objectiveID = 1, itemID = 9001, required = 8 } } },
      { kind = "availableQuest", questID = 2, routeKey = "accept:2", point = point,
        requiredStopKeys = { "accept:1" },
        precollectItemRequirements = { { objectiveID = 1, itemID = 9001, required = 5 } } },
      { kind = "turnin", questID = 1, routeKey = "turnin:1", point = point,
        requiredStopKeys = { "accept:2" },
        assumedConsumedItems = { { objectiveID = 1, itemID = 9001, required = 8 } } },
      { kind = "turnin", questID = 2, routeKey = "turnin:2", point = point,
        requiredStopKeys = { "turnin:1" },
        assumedConsumedItems = { { objectiveID = 1, itemID = 9001, required = 5 } } },
    }
    local validated, err = Planner.ValidateRoute(tasks, { goals = {} }, state, point,
      function() return 0 end, { requireAllTasks = true, tasks = tasks })
    Harness.assertNotNil(validated, err)
    Harness.assertEqual(13, validated[1].inventoryRequired)
    local final, _, _, replayError = Planner.ReplayRoutePrefix(validated, state, nil, #validated)
    Harness.assertNotNil(final, replayError)
    Harness.assertTrue(final.completedQuests[1])
    Harness.assertTrue(final.completedQuests[2])
  end)

  Harness.test("route validation preserves the selected candidate point", function()
    local origin = { c = 0, x = 0, y = 0 }
    local selectedPoint = {
      c = 0, x = 10, y = 0, dungeonRegionKey = "dungeon:test",
      zoneName = "Test Zone",
    }
    local state = ToDo.ActionState.Create({ level = 10, simulationReady = true })
    local task = {
      kind = "availableQuest",
      questID = 7,
      routeKey = "accept:7",
      goalAvailabilityQuestID = 7,
      objectiveFree = true,
      dungeonRegionKey = "dungeon:test",
      points = { selectedPoint },
      routeCandidates = { selectedPoint },
    }
    local result, err = Planner.ValidateRoute(
      { task }, { goals = {} }, state, origin,
      function(from, to) return math.abs(to.x - from.x) end,
      {
        tasks = { task },
        requireAllTasks = true,
        initialAvailability = { available = { [7] = true } },
      })
    Harness.assertNotNil(result, err)
    Harness.assertEqual(selectedPoint, result[1].point)
  end)

  Harness.test("quest availability follows pickups and training during search and replay", function()
    local point = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({ level = 10, simulationReady = true })
    local tasks = {
      { kind = "availableQuest", questID = 1, routeKey = "accept:1",
        goalAvailabilityQuestID = 1, objectiveFree = true, point = point },
      { kind = "availableQuest", questID = 2, routeKey = "accept:2",
        goalAvailabilityQuestID = 2, objectiveFree = true, point = point },
    }
    local function discover(current)
      return {}, { available = {
        [1] = not current.activeQuests[1] and not current.activeQuests[2],
        [2] = not current.activeQuests[1] and not current.activeQuests[2],
      } }
    end
    local options = {
      tasks = tasks, requireAllTasks = true,
      initialAvailability = { available = { [1] = true, [2] = true } },
      discoverStops = discover,
    }
    local result, info, reason = Planner.SearchRoute(
      tasks, { goals = {} }, state, point, function() return 0 end, options)
    Harness.assertNil(result)
    Harness.assertEqual("deadEnd", info.status)
    Harness.assertStringContains(reason, "questUnavailable=1")
    local invalid = Planner.ValidateRoute(
      tasks, { goals = {} }, state, point, function() return 0 end, options)
    Harness.assertNil(invalid, "replay must reject the mutually exclusive pickup")

    local learned = {
      { kind = "classSkill", spellID = 123, routeKey = "learn:123", point = point },
    }
    local quest = { kind = "availableQuest", questID = 7, routeKey = "accept:7",
      goalAvailabilityQuestID = 7, objectiveFree = true, point = point }
    local turnin = { kind = "turnin", questID = 7, routeKey = "turnin:7", point = point,
      requiredStopKeys = { "accept:7" } }
    local function discoverSpell(current)
      local available = current.knownSpells[123] and not current.activeQuests[7]
        and not current.completedQuests[7]
      return available and { quest, turnin } or {}, { available = { [7] = available } }
    end
    local result, info, reason = Planner.SearchRoute(learned,
      { goals = { { id = 1, type = Goals.TYPE_QUEST, target = 7 } } },
      state, point, function() return 0 end, {
        initialAvailability = { available = { [7] = false } }, discoverStops = discoverSpell,
      })
    Harness.assertNotNil(result, reason)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(3, #result)
    Harness.assertEqual("classSkill", result[1].kind)
    Harness.assertEqual(7, result[2].questID)
    Harness.assertEqual("turnin", result[3].kind)
  end)

  Harness.test("candidate validation replays current progress and rejects invalid routes", function()
    local xp = ToDo.QuestXPProjection.CreateState(
      10, 100, ToDo.QuestXPProjection.XPToNextLevel(10), 60)
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true, xpState = xp,
      activeQuests = { [42] = true },
      questObjectives = { [42] = { [1] = {
        current = 1, required = 2, complete = false,
      } } },
    })
    local objective = {
      kind = "objective", questID = 42, questObjectiveIndex = 1,
      routeKey = "objective:42", objectiveCurrent = 0, objectiveRequired = 2,
      estimatedTaskSeconds = 60, point = { c = 0, x = 10, y = 0 },
    }
    local turnin = {
      kind = "turnin", questID = 42, routeKey = "turnin:42",
      questXPBase = 0, requiredStopKeys = { "objective:42" },
      point = { c = 0, x = 20, y = 0 },
    }
    local fresh = {}
    for key, value in pairs(objective) do fresh[key] = value end
    fresh.objectiveCurrent, fresh.objectiveCurrentKnown = 1, true
    fresh.estimatedTaskSeconds = 30
    local origin = { c = 0, x = 5, y = 0 }
    local function travel(from, to) return math.abs(to.x - from.x) end
    local options = { tasks = { fresh, turnin }, requireAllTasks = true }
    local result, reason = Planner.ValidateRoute(
      { objective, turnin }, { goals = {} }, state, origin, travel, options)
    Harness.assertNotNil(result, reason)
    Harness.assertEqual(1, result[1].objectiveCurrent)
    Harness.assertEqual(5, result[1].estimatedTravelSeconds)
    Harness.assertEqual(30, result[1].estimatedTaskSeconds)
    Harness.assertEqual(45, result.estimatedTotalSeconds)
    Harness.assertEqual(100, state.xpState.xp, "replay must not change the live snapshot")

    local invalid, invalidReason = Planner.ValidateRoute(
      { turnin, objective }, { goals = {} }, state, origin, travel, options)
    Harness.assertNil(invalid)
    Harness.assertStringContains(invalidReason, "no longer eligible")
    local missing, missingReason = Planner.ValidateRoute(
      { objective }, { goals = {} }, state, origin, travel, options)
    Harness.assertNil(missing)
    Harness.assertStringContains(missingReason, "required task")
    local inaccessible, travelReason = Planner.ValidateRoute(
      { objective, turnin }, { goals = {} }, state, origin,
      function() return 1000000000 end, options)
    Harness.assertNil(inaccessible)
    Harness.assertStringContains(travelReason, "no usable cost")
    local interrupted, interruptedReason = Planner.ValidateRoute(
      { objective, turnin }, { goals = {} }, state, origin, travel, {
        tasks = { fresh, turnin }, requireAllTasks = true,
        onWork = function() return false, "snapshot changed" end,
      })
    Harness.assertNil(interrupted)
    Harness.assertStringContains(interruptedReason, "snapshot changed")

    local pickup = {
      kind = "availableQuest", questID = 99, routeKey = "accept:99",
      goalAvailabilityQuestID = 99, objectiveFree = true,
      requiredStopKeys = { "turnin:42" }, point = { c = 0, x = 25, y = 0 },
    }
    local availableOptions = {
      tasks = { fresh, turnin, pickup }, requireAllTasks = true,
      initialAvailability = { available = { [99] = false } },
      discoverStops = function()
        return {}, { available = { [99] = true } }
      end,
    }
    local unlocked, unlockError = Planner.ValidateRoute(
      { objective, turnin, pickup }, { goals = {} }, state, origin, travel, availableOptions)
    Harness.assertNotNil(unlocked, unlockError)
    availableOptions.discoverStops = function()
      return {}, { available = { [99] = false } }
    end
    local blocked, blockedError = Planner.ValidateRoute(
      { objective, turnin, pickup }, { goals = {} }, state, origin, travel, availableOptions)
    Harness.assertNil(blocked)
    Harness.assertStringContains(blockedError, "no longer eligible")

    local nearLevel = ToDo.ActionState.Create(state)
    nearLevel.xpState = ToDo.QuestXPProjection.CreateState(
      10, ToDo.QuestXPProjection.XPToNextLevel(10) - 1,
      ToDo.QuestXPProjection.XPToNextLevel(10), 60)
    local rewardingTurnin = {}
    for key, value in pairs(turnin) do rewardingTurnin[key] = value end
    rewardingTurnin.questXPBase, rewardingTurnin.questXPLevel = 1000, 10
    local trimmed, trimError, evaluation = Planner.ValidateRoute(
      { objective, rewardingTurnin, pickup },
      { goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 11 } } },
      nearLevel, origin, travel, {
        tasks = { fresh, rewardingTurnin, pickup },
        initialAvailability = { available = { [99] = false } },
      })
    Harness.assertNotNil(trimmed, trimError)
    Harness.assertEqual(2, #trimmed, "stop once the current level goal is reached")
    Harness.assertTrue(evaluation.complete)
  end)

  Harness.test("candidate validation replays native flight and class tasks without route keys", function()
    local xp = ToDo.QuestXPProjection.CreateState(
      10, 100, ToDo.QuestXPProjection.XPToNextLevel(10), 60)
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true, xpState = xp,
      knownSpells = {}, knownFlightPaths = {}, flightPathStatuses = {},
    })
    local tasks = {
      { kind = "flightPath", flightPathID = 123, flightPathStatus = "undiscovered",
        point = { c = 0, x = 1, y = 0 }, estimatedTaskSeconds = 10 },
      { kind = "classSkill", spellID = 456,
        point = { c = 0, x = 2, y = 0 }, estimatedTaskSeconds = 20 },
    }
    local origin = { c = 0, x = 0, y = 0 }
    local function travel(from, to) return math.abs(to.x - from.x) end
    local searched, _, searchError = Planner.SearchRoute(
      tasks, { goals = {} }, state, origin, travel, { requireAllTasks = true })
    Harness.assertNotNil(searched, searchError)
    local current = ToDo.ActionState.Create(state)
    current.xpState = ToDo.QuestXPProjection.CreateState(
      10, 200, ToDo.QuestXPProjection.XPToNextLevel(10), 60)
    local validated, reason = Planner.ValidateRoute(
      searched, { goals = {} }, current, origin, travel,
      { tasks = tasks, requireAllTasks = true })
    Harness.assertNotNil(validated, reason)
    Harness.assertEqual(2, #validated)
    local final, _, _, replayError = Planner.ReplayRoutePrefix(
      validated, current, current.xpState, #validated)
    Harness.assertNotNil(final, replayError)
    Harness.assertTrue(final.knownFlightPaths[123])
    Harness.assertTrue(final.knownSpells[456])

    local incomplete, incompleteReason = Planner.ValidateRoute(
      { searched[1] }, { goals = {} }, current, origin, travel,
      { tasks = tasks, requireAllTasks = true })
    Harness.assertNil(incomplete)
    Harness.assertStringContains(incompleteReason, "required task")
    local duplicate, duplicateReason = Planner.ValidateRoute(
      { searched[1], searched[1] }, { goals = {} }, current, origin, travel,
      { tasks = tasks, requireAllTasks = true })
    Harness.assertNil(duplicate)
    Harness.assertStringContains(duplicateReason, "duplicate")
    Harness.assertStringContains(duplicateReason, "Route step 2")
    local missing, missingReason = Planner.ValidateRoute(
      { { kind = "objective", point = origin } }, { goals = {} }, current, origin, travel,
      { partial = true })
    Harness.assertNil(missing)
    Harness.assertStringContains(missingReason, "missing identity")
    Harness.assertStringContains(missingReason, "objective")
    local learned = ToDo.ActionState.Create(current)
    learned.knownFlightPaths[123] = true
    local invalid, invalidReason = Planner.ValidateRoute(
      searched, { goals = {} }, learned, origin, travel,
      { tasks = tasks, requireAllTasks = true })
    Harness.assertNil(invalid)
    Harness.assertStringContains(invalidReason, "no longer eligible")

    local collisionTasks = {
      tasks[1],
      { kind = "classSkill", spellID = 456, routeKey = "flightPath:123",
        point = tasks[2].point, estimatedTaskSeconds = 20 },
    }
    local collisionRoute, _, collisionError = Planner.SearchRoute(
      collisionTasks, { goals = {} }, state, origin, travel, { requireAllTasks = true })
    Harness.assertNotNil(collisionRoute, collisionError)
    local collisionResult, collisionReason = Planner.ValidateRoute(
      collisionRoute, { goals = {} }, current, origin, travel,
      { tasks = collisionTasks, requireAllTasks = true })
    Harness.assertNotNil(collisionResult, collisionReason)
    Harness.assertEqual(2, #collisionResult)
  end)

  Harness.test("dungeon anchors preserve task identity and route metadata", function()
    local entryKey = "dungeon-entry:test"
    local source = {
      { kind = "dungeonEntry", routeKey = entryKey, dungeonName = "Test",
        point = { c = 0, x = 10, y = 0, questID = 99, questTitle = "Other quest",
          recordID = 55, targetName = "Other target", locationEntityType = "npc" } },
      { kind = "objective", questID = 42, questTitle = "My quest",
        requiredStopKeys = { entryKey },
        points = { { c = 0, x = 20, y = 0, recordID = 77,
          targetName = "My target", locationEntityType = "object" } } },
    }
    source.estimatedTotalSeconds = 123
    local prepared, preparationError = ToDo.DungeonTravel.Prepare(source)
    Harness.assertNotNil(prepared, preparationError)
    Harness.assertEqual(123, prepared.estimatedTotalSeconds)
    Harness.assertEqual(1, #prepared)
    local task = prepared[1]
    Harness.assertEqual(42, task.questID)
    Harness.assertEqual("My quest", task.questTitle)
    Harness.assertNil(task.point.questID)
    Harness.assertNil(task.point.questTitle)
    Harness.assertEqual(77, task.point.recordID)
    Harness.assertEqual("My target", task.point.targetName)
    Harness.assertEqual("object", task.point.locationEntityType)
  end)

  Harness.test("supplemental dungeon tasks prepare as tasks, not entry rows", function()
    local region = {
      regionKey = "dungeon:test",
      dungeonKey = "test",
      dungeonName = "Test",
      entrancePoints = { { c = 0, x = 10, y = 0 } },
    }
    local mainTask = {
      kind = "objective", routeKey = "objective:1", dungeonRegion = region,
      points = { { c = 0, x = 20, y = 0, targetName = "Interior target" } },
    }
    local preparedMain, preparationError, regions =
      ToDo.DungeonTravel.Prepare({ mainTask })
    Harness.assertNotNil(preparedMain, preparationError)
    Harness.assertEqual(1, #preparedMain)

    local futureTask = {
      kind = "availableQuest", routeKey = "pickup:2", dungeonRegion = region,
      points = { { c = 0, x = 30, y = 0, targetName = "Dungeon starter" } },
    }
    local taskListTasks = { preparedMain[1], futureTask }
    local preparedTaskList, taskListError =
      ToDo.DungeonTravel.Prepare(taskListTasks, regions)
    Harness.assertNotNil(preparedTaskList, taskListError)
    Harness.assertEqual(2, #preparedTaskList)
    Harness.assertEqual("objective:1", preparedTaskList[1].routeKey)
    Harness.assertEqual("pickup:2", preparedTaskList[2].routeKey)
    Harness.assertEqual("dungeon:test", preparedTaskList[2].dungeonRegionKey)
    Harness.assertEqual("Dungeon starter", preparedTaskList[2].point.targetName)
    for _, task in ipairs(preparedTaskList) do
      Harness.assertFalse(task.kind == "dungeonEntry",
        "the entrance is region metadata, not a selectable task")
    end
    local travel = ToDo.DungeonTravel.Wrap(
      function(from, to) return math.abs(to.x - from.x) end)
    Harness.assertEqual(2410, travel({ c = 0, x = 0, y = 0 },
      preparedTaskList[2].point))
    Harness.assertEqual(0, travel(preparedTaskList[1].point,
      preparedTaskList[2].point))
  end)

  Harness.test("starting inside matches dungeon key before an ambiguous name", function()
    local origin = { c = 0, x = 0, y = 0, dungeonKey = "right", dungeonName = "Test" }
    local result = ToDo.DungeonTravel.Origin(origin, {
      ["entry:right"] = { dungeonKey = "right", dungeonName = "Test" },
    }, { { dungeonRegionKey = "entry:other", dungeonName = "Test" } })
    Harness.assertEqual("entry:right", result.dungeonRegionKey)
  end)

  Harness.test("dungeon metadata does not pull an outside-horizon quest into the plan", function()
    local region = {
      regionKey = "dungeon:test",
      dungeonName = "Test",
      entrancePoints = { { c = 0, x = 10, y = 0 } },
    }
    local highQuest = {
      kind = "objective", questID = 99, questLevel = 60,
      futureQuestStage = true, plannedForAvailableQuestID = 99,
    }
    local localQuest = { kind = "turnin", questID = 42, questLevel = 30,
      dungeonRegion = region }
    local filtered, excluded = Planner.FilterStopsByPlanningHorizon(
      { highQuest, localQuest },
      { planningHorizonLevels = 2 }, { level = 30 })
    Harness.assertEqual(1, #filtered)
    Harness.assertEqual(localQuest, filtered[1])
    Harness.assertEqual("dungeon:test", filtered[1].dungeonRegion.regionKey)
    Harness.assertEqual(1, #excluded)
    Harness.assertEqual(highQuest, excluded[1].stop)
  end)

  Harness.test("a dungeon pickup includes entry travel before its outside hand-in", function()
    local state = ToDo.ActionState.Create({
      level = 30, faction = "Alliance", simulationReady = true,
      activeQuests = {}, completedQuests = {},
    })
    local region = {
      regionKey = "dungeon:gnomeregan",
      dungeonKey = "gnomeregan",
      dungeonName = "Gnomeregan",
      entrancePoints = { { c = 0, x = 10, y = 0 } },
    }
    local route = {
      { kind = "availableQuest", routeKey = "accept:2945", questID = 2945,
        objectiveFree = true, noLocation = true, dungeonRegion = region },
      { kind = "turnin", routeKey = "turnin:2945", questID = 2945,
        requiredStopKeys = { "accept:2945" }, point = { c = 0, x = 100, y = 0 } },
    }
    local searched, info, searchError = Planner.SearchRoute(route, Goals.NormalizePlan(),
      state, { c = 0, x = 0, y = 0 },
      function(a, b) return math.abs(a.x - b.x) end, { requireAllTasks = true })
    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(2, #searched)
    Harness.assertEqual("accept:2945", searched[1].routeKey)
    Harness.assertEqual("turnin:2945", searched[2].routeKey)
    Harness.assertEqual(2410, searched[1].estimatedTravelSeconds)
    Harness.assertEqual(90, searched[2].estimatedTravelSeconds)
    Harness.assertEqual(2500, info.bestEstimatedSeconds)
    local final, _, _, replayError = Planner.ReplayRoutePrefix(searched, state, nil, #searched)
    Harness.assertNotNil(final, replayError)
    Harness.assertTrue(final.completedQuests[2945])
    Harness.assertNil(final.insideDungeon)
    local validated, validationError = Planner.ValidateRoute(
      searched, Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function(a, b) return math.abs(a.x - b.x) end,
      { tasks = route, requireAllTasks = true })
    Harness.assertNotNil(validated, validationError)
    Harness.assertEqual(2500, validated.estimatedTotalSeconds,
      "replay preserves dungeon entry travel without requiring removed anchors")
  end)

  Harness.test("a dungeon can be re-entered for a quest unlocked after leaving", function()
    local state = ToDo.ActionState.Create({
      level = 30, faction = "Alliance", simulationReady = true,
      activeQuests = {}, completedQuests = {},
    })
    local region = {
      regionKey = "dungeon:test",
      dungeonKey = "test",
      dungeonName = "Test",
      entrancePoints = { { c = 0, x = 10, y = 0 } },
    }
    local route = {
      { kind = "availableQuest", routeKey = "accept:1", questID = 1,
        objectiveFree = true, noLocation = true, dungeonRegion = region },
      { kind = "turnin", routeKey = "turnin:1", questID = 1,
        requiredStopKeys = { "accept:1" }, point = { c = 0, x = 20, y = 0 } },
      { kind = "availableQuest", routeKey = "accept:2", questID = 2,
        objectiveFree = true, noLocation = true,
        requiredStopKeys = { "turnin:1" }, dungeonRegion = region },
      { kind = "turnin", routeKey = "turnin:2", questID = 2,
        requiredStopKeys = { "accept:2" }, point = { c = 0, x = 20, y = 0 } },
    }
    local searched, _, searchError = Planner.SearchRoute(route, Goals.NormalizePlan(),
      state, { c = 0, x = 0, y = 0 },
      function(a, b) return math.abs(a.x - b.x) end, { requireAllTasks = true })
    Harness.assertNotNil(searched, searchError)
    local keys, entrySeconds = {}, 0
    for _, stop in ipairs(searched) do
      keys[#keys + 1] = stop.routeKey
      if stop.dungeonRegionKey then
        entrySeconds = entrySeconds + stop.estimatedTravelSeconds
      end
    end
    Harness.assertEqual("accept:1,turnin:1,accept:2,turnin:2", table.concat(keys, ","))
    Harness.assertEqual(4820, entrySeconds)
  end)

  Harness.test("a route starting inside exits before outside tasks", function()
    local state = ToDo.ActionState.Create({
      level = 30, faction = "Alliance", simulationReady = true,
      activeQuests = { [51] = true }, questReadyToTurnIn = { [51] = true },
    })
    local origin = { c = 0, x = 10, y = 0, dungeonKey = "other", dungeonName = "The Test" }
    local route = {
      { kind = "turnin", routeKey = "turnin:51", questID = 51,
        point = { c = 0, x = 20, y = 0 } },
    }
    local searched, _, searchError = Planner.SearchRoute(route, Goals.NormalizePlan(),
      state, origin, function(a, b) return math.abs(a.x - b.x) end,
      { requireAllTasks = true })
    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(1, #searched)
    Harness.assertEqual("turnin:51", searched[1].routeKey)
    Harness.assertEqual(10, searched[1].estimatedTravelSeconds)
    local final, _, _, replayError = Planner.ReplayRoutePrefix(searched, state, nil, #searched)
    Harness.assertNotNil(final, replayError)
    Harness.assertTrue(final.completedQuests[51])
    Harness.assertNil(final.insideDungeon)
  end)

  Harness.test("a goal completed inside a dungeon does not require an exit", function()
    local state = ToDo.ActionState.Create({
      level = 30, faction = "Alliance", simulationReady = true,
    })
    local region = {
      regionKey = "dungeon:test",
      dungeonName = "Test",
      entrancePoints = { { c = 0, x = 10, y = 0 } },
    }
    local route = {
      { kind = "availableQuest", routeKey = "accept:52", questID = 52,
        objectiveFree = true, noLocation = true, dungeonRegion = region },
    }
    local searched, _, searchError = Planner.SearchRoute(route, Goals.NormalizePlan(),
      state, { c = 0, x = 0, y = 0 },
      function(a, b) return math.abs(a.x - b.x) end, { requireAllTasks = true })
    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(1, #searched)
    Harness.assertEqual("availableQuest", searched[1].kind)
    Harness.assertEqual(2410, searched[1].estimatedTravelSeconds)
  end)

  Harness.test("a route starting inside can do local work before leaving", function()
    local state = ToDo.ActionState.Create({
      level = 30, faction = "Alliance", simulationReady = true,
    })
    local origin = { c = 0, x = 10, y = 0, dungeonKey = "test", dungeonName = "Test" }
    local region = {
      regionKey = "dungeon:test",
      dungeonKey = "test",
      dungeonName = "Test",
      entrancePoints = { { c = 0, x = 10, y = 0 } },
    }
    local route = {
      { kind = "availableQuest", routeKey = "accept:53", questID = 53,
        objectiveFree = true, noLocation = true, dungeonRegion = region },
      { kind = "turnin", routeKey = "turnin:53", questID = 53,
        requiredStopKeys = { "accept:53" }, point = { c = 0, x = 20, y = 0 } },
    }
    local searched, _, searchError = Planner.SearchRoute(route, Goals.NormalizePlan(),
      state, origin, function(a, b) return math.abs(a.x - b.x) end,
      { requireAllTasks = true })
    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(2, #searched)
    Harness.assertEqual("availableQuest", searched[1].kind)
    Harness.assertEqual(0, searched[1].estimatedTravelSeconds)
    Harness.assertEqual("turnin", searched[2].kind)
    Harness.assertEqual(10, searched[2].estimatedTravelSeconds)
  end)

  Harness.test("hearthstone from a dungeon avoids world travel but not a later entry", function()
    local state = ToDo.ActionState.Create({
      level = 30, faction = "Alliance", simulationReady = true,
    })
    local origin = { c = 0, x = 0, y = 0, dungeonKey = "first" }
    local region = {
      regionKey = "dungeon:second",
      dungeonKey = "second",
      dungeonName = "Second",
      entrancePoints = { { c = 0, x = 101, y = 0 } },
    }
    local route = {
      { kind = "flightPath", routeKey = "flight:1", flightPathID = 1,
        dungeonRegion = region, noLocation = true },
    }
    local searched, _, searchError = Planner.SearchRoute(route, Goals.NormalizePlan(),
      state, origin, function(a, b) return math.abs(a.x - b.x) end, {
        requireAllTasks = true, hearthstoneAvailable = true,
        hearthstoneDestination = { c = 0, x = 100, y = 0 },
      })
    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(1, #searched)
    Harness.assertTrue(searched[1].hearthstoneBefore)
    Harness.assertEqual(2411, searched[1].estimatedTravelSeconds)
  end)

  Harness.test("dynamically discovered dungeon work gets an exit", function()
    local state = ToDo.ActionState.Create({
      level = 30, faction = "Alliance", simulationReady = true,
      activeQuests = { [61] = true }, questReadyToTurnIn = { [61] = true },
    })
    local route = {
      { kind = "turnin", routeKey = "turnin:61", questID = 61,
        questTitle = "First quest", objectiveText = "Quest hand-in",
        targetName = "Quest giver", progressText = "Ready",
        point = { c = 0, x = 0, y = 0, targetName = "Specific giver" } },
    }
    local function discover(projected, previous)
      if projected.completedQuests[61] and not previous.available[62] then
        return {
          { kind = "availableQuest", routeKey = "accept:62", questID = 62,
            goalAvailabilityQuestID = 62, objectiveFree = true, noLocation = true,
            dungeonRegion = {
              regionKey = "dungeon:test",
              dungeonKey = "test",
              dungeonName = "Test",
              entrancePoints = { { c = 0, x = 10, y = 0 } },
            } },
          { kind = "turnin", routeKey = "turnin:62", questID = 62,
            requiredStopKeys = { "accept:62" }, point = { c = 0, x = 20, y = 0 } },
        }, { available = { [62] = true } }
      end
      return {}, previous
    end
    local mapEvents = {}
    local searched, _, searchError = Planner.SearchRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 62 } },
    }, state, { c = 0, x = 0, y = 0 },
      function(a, b) return math.abs(a.x - b.x) end,
      { initialAvailability = { available = {} }, discoverStops = discover,
        onSearchEvent = function(event)
          if event.type == "mapLocations" then mapEvents[#mapEvents + 1] = event end
        end })
    Harness.assertNotNil(searched, searchError)
    local kinds = {}
    for _, stop in ipairs(searched) do kinds[#kinds + 1] = stop.kind end
    Harness.assertEqual("turnin,availableQuest,turnin",
      table.concat(kinds, ","))
    Harness.assertEqual(2410, searched[2].estimatedTravelSeconds)
    Harness.assertEqual(10, searched[3].estimatedTravelSeconds)
    Harness.assertTrue(mapEvents[1].reset)
    Harness.assertEqual("turnin:61", mapEvents[1].tasks[1].routeKey)
    Harness.assertEqual(61, mapEvents[1].tasks[1].questID)
    Harness.assertEqual("Quest hand-in", mapEvents[1].tasks[1].objectiveText)
    Harness.assertEqual("Quest giver", mapEvents[1].tasks[1].targetName)
    Harness.assertEqual("Specific giver", mapEvents[1].tasks[1].points[1].targetName)
    Harness.assertEqual("Ready", mapEvents[1].tasks[1].progressText)
    local discovered = {}
    for index = 2, #mapEvents do
      for _, task in ipairs(mapEvents[index].tasks) do discovered[task.routeKey] = task end
    end
    Harness.assertEqual(20, discovered["turnin:62"].points[1].x)
    Harness.assertEqual(10, discovered["accept:62"].points[1].x,
      "dungeon work is mapped to its prepared entrance")
  end)

  Harness.test("quest pickup window slides after lowest-level quests are turned in", function()
    local origin = { c = 0, x = 0, y = 0 }
    local function run(targetLevel, blockerLevels, enabled, includeOtherActions,
        targetRequiredLevel, levelResolver)
      local activeQuests, readyToTurnIn, objectives = {}, {}, {}
      local route = {
        {
          kind = "availableQuest", questID = 600, questLevel = targetLevel,
          questRequiredLevel = targetRequiredLevel or targetLevel,
          goalAvailabilityQuestID = 600,
          routeKey = "accept:600", objectiveFree = true, point = origin,
        },
      }
      for index, blockerLevel in ipairs(blockerLevels) do
        local questID = 100 + index
        activeQuests[questID] = true
        readyToTurnIn[questID] = true
        route[#route + 1] = {
          kind = "turnin", questID = questID, questLevel = blockerLevel,
          handInOnly = true, objectiveFree = true, routeKey = "turnin:" .. questID,
          point = { c = 0, x = index * 10, y = 0 },
        }
      end
      if includeOtherActions then
        activeQuests[900] = true
        objectives[900] = {
          [1] = { current = 0, required = 1, complete = false },
        }
        table.insert(route, 2, {
          kind = "objective", questID = 900, questLevel = 60,
          questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
          routeKey = "objective:900:1", point = origin,
        })
      end
      local state = ToDo.ActionState.Create({
        level = 1, simulationReady = true, activeQuests = activeQuests,
        questReadyToTurnIn = readyToTurnIn, questObjectives = objectives,
      })
      return Planner.SearchRoute(route, { goals = {} }, state, origin,
        function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true,
          questPickupLevelGates = enabled,
          questPickupWindowLevels = 2,
          searchOrder = "input",
          initialAvailability = { available = { [600] = true } },
          questLevelForStop = levelResolver,
        })
    end

    local initialWindow, _, initialWindowError = run(2, { 1 }, true)
    Harness.assertNotNil(initialWindow, initialWindowError)
    Harness.assertEqual("accept:600", initialWindow[1].routeKey,
      "the initial two-level window permits level 2 pickups")

    local lockedLowLevel = Planner.SearchRoute({
      {
        kind = "availableQuest", questID = 600, questLevel = 3,
        goalAvailabilityQuestID = 600, routeKey = "accept:600",
        objectiveFree = true, point = origin,
      },
    }, { goals = {} }, ToDo.ActionState.Create({
      level = 1, simulationReady = true,
    }), origin, function() return 0 end, {
      requireAllTasks = true,
      questPickupLevelGates = true,
      questPickupWindowLevels = 2,
      initialAvailability = { available = { [600] = true, [101] = false } },
      potentialStops = {
        {
          kind = "availableQuest", questID = 101, questLevel = 1,
          goalAvailabilityQuestID = 101, routeKey = "accept:101",
          objectiveFree = true, point = origin,
        },
        {
          kind = "turnin", questID = 101, questLevel = 1,
          routeKey = "turnin:101", point = origin,
        },
      },
    })
    Harness.assertNotNil(lockedLowLevel,
      "an unavailable lower-level quest must not hold the pickup window closed")
    Harness.assertEqual("accept:600", lockedLowLevel[1].routeKey)

    local unlockLevel3, _, unlockLevel3Error = run(3, { 1, 2 }, true)
    Harness.assertNotNil(unlockLevel3, unlockLevel3Error)
    Harness.assertEqual("turnin:101,accept:600,turnin:102",
      unlockLevel3[1].routeKey .. "," .. unlockLevel3[2].routeKey
        .. "," .. unlockLevel3[3].routeKey,
      "turning in all level 1 quests shifts the window to levels 2 and 3")

    local unlockLevel4, _, unlockLevel4Error = run(4, { 1, 2 }, true)
    Harness.assertNotNil(unlockLevel4, unlockLevel4Error)
    Harness.assertEqual("turnin:101,turnin:102,accept:600",
      unlockLevel4[1].routeKey .. "," .. unlockLevel4[2].routeKey
        .. "," .. unlockLevel4[3].routeKey,
      "level 4 stays gated until all level 2 quests are turned in")

    local multiple, _, multipleError = run(6, { 1, 1 }, true)
    Harness.assertNotNil(multiple, multipleError)
    Harness.assertEqual("turnin:101,turnin:102,accept:600",
      multiple[1].routeKey .. "," .. multiple[2].routeKey .. "," .. multiple[3].routeKey,
      "every eligible blocker at the target level must be completed")

    local ungated, _, ungatedError = run(6, { 1 }, false)
    Harness.assertNotNil(ungated, ungatedError)
    Harness.assertEqual("accept:600", ungated[1].routeKey,
      "the setting must disable the pickup gate")

    local otherActions, _, otherActionsError = run(6, { 1 }, true, true)
    Harness.assertNotNil(otherActions, otherActionsError)
    Harness.assertEqual("objective:900:1", otherActions[1].routeKey,
      "higher-level objectives remain available before the blocker turn-in")
    Harness.assertEqual("turnin:101", otherActions[2].routeKey,
      "turn-ins remain available before the gated pickup")
    Harness.assertEqual("accept:600", otherActions[3].routeKey)

    local fallback, _, fallbackError = run(-1, { 1 }, true, false, 6)
    Harness.assertNotNil(fallback, fallbackError)
    Harness.assertEqual("turnin:101", fallback[1].routeKey,
      "an unresolved dynamic level uses its required-level fallback")

    local resolvedDynamic, _, resolvedDynamicError = run(
      -1, { 1 }, true, false, 1, function(stop)
        if stop.questID == 600 then return 6 end
      end)
    Harness.assertNotNil(resolvedDynamic, resolvedDynamicError)
    Harness.assertEqual("turnin:101", resolvedDynamic[1].routeKey,
      "a dynamic level resolver takes precedence over the required-level fallback")

    local unfinishablePickupRoute = {
      {
        kind = "availableQuest", questID = 600, questLevel = 6,
        goalAvailabilityQuestID = 600, routeKey = "accept:600",
        objectiveFree = true, point = origin,
      },
      {
        kind = "availableQuest", questID = 101, questLevel = 1,
        goalAvailabilityQuestID = 101, routeKey = "accept:101",
        objectiveFree = true, point = origin,
      },
    }
    local unfinishable, _, unfinishableError = Planner.SearchRoute(
      unfinishablePickupRoute, { goals = {} },
      ToDo.ActionState.Create({ level = 1, simulationReady = true }),
      origin, function() return 0 end, {
        requireAllTasks = true,
        questPickupLevelGates = true,
        questPickupWindowLevels = 2,
        searchOrder = "input",
        initialAvailability = { available = { [600] = true, [101] = true } },
      })
    Harness.assertNotNil(unfinishable, unfinishableError)
    Harness.assertEqual("accept:600", unfinishable[1].routeKey,
      "a lower-level pickup without a planned turn-in cannot block the route")

  end)

  Harness.test("incremental prerequisite checks preserve quest routes while avoiding repeated gates", function()
    local route, quests, completed = {}, {}, {}
    for id = 1, 4 do
      local questID = 8000 + id
      quests[questID], completed[questID] = { title = "Quest " .. id }, false
      local objectiveKey = "objective:" .. questID
      route[#route + 1] = {
        kind = "objective", questID = questID, questObjectiveIndex = 1,
        objectiveRequired = 1, routeKey = objectiveKey,
        point = { c = 0, x = id * 10, y = 0 },
      }
      route[#route + 1] = {
        kind = "turnin", questID = questID, routeKey = "turnin:" .. questID,
        requiredStopKeys = { objectiveKey },
        point = { c = 0, x = 0, y = 0 },
      }
    end
    local state = PlayerState.FromSnapshot({
      level = 10, faction = "Alliance", quests = quests, completedQuests = completed,
      questObjectives = {}, questReadyToTurnIn = {}, bags = {}, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
    }, { level = 10, completedQuests = completed })
    local original = ToDo.GoalActionProvider.GetApplicableAction
    local calls = 0
    ToDo.GoalActionProvider.GetApplicableAction = function(...)
      calls = calls + 1
      return original(...)
    end
    local function run(incremental)
      calls = 0
      local first
      local result, info, err = Planner.SearchRoute(route, Goals.NormalizePlan(), state,
        { c = 0, x = 0, y = 0 }, function(a, b) return math.abs(a.x - b.x) end, {
          requireAllTasks = true, incrementalEligibility = incremental,
          onSolution = function(solution) first = first or solution end,
        })
      local function keys(stops)
        local list = {}
        for _, stop in ipairs(stops or {}) do list[#list + 1] = stop.routeKey end
        return table.concat(list, ",")
      end
      return { result = result, info = info, err = err, calls = calls,
        first = keys(first), keys = keys(result) }
    end
    local baseline, incremental = run(false), run(true)
    ToDo.GoalActionProvider.GetApplicableAction = original

    Harness.assertNotNil(baseline.result, baseline.err)
    Harness.assertNotNil(incremental.result, incremental.err)
    Harness.assertEqual(baseline.first, incremental.first)
    Harness.assertEqual(baseline.keys, incremental.keys)
    Harness.assertEqual(baseline.info.bestEstimatedSeconds, incremental.info.bestEstimatedSeconds)
    Harness.assertEqual(baseline.info.expandedStates, incremental.info.expandedStates)
    Harness.assertTrue(incremental.calls < baseline.calls)
  end)

  local function searchQuestPrerequisites(prerequisiteField, prerequisiteIDs)
    local records = {
      [100] = { id = 100, requiredLevel = 1, level = 1 },
      [101] = { id = 101, requiredLevel = 1, level = 1 },
      [200] = {
        id = 200,
        requiredLevel = 1,
        level = 1,
        [prerequisiteField] = prerequisiteIDs,
      },
    }
    local state, stateError = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {
        [100] = { active = true },
        [101] = { active = true },
      },
      completedQuests = { [100] = false, [101] = false, [200] = false },
      questObjectives = {},
      questReadyToTurnIn = { [100] = true, [101] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = { [100] = false, [101] = false, [200] = false } })
    if not state then return nil, nil, stateError end

    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 100, 101, 200 } end,
      GetQuest = function(_, questID) return records[questID] end,
    })
    local initial = provider:Evaluate(state)
    local route = {
      {
        kind = "turnin",
        questID = 100,
        questLevel = 1,
        routeKey = "quest-turnin:100",
        point = { c = 0, x = 100, y = 0 },
      },
      {
        kind = "turnin",
        questID = 101,
        questLevel = 1,
        routeKey = "quest-turnin:101",
        point = { c = 0, x = 10, y = 0 },
      },
    }
    local function targetStages()
      return {
        {
          kind = "availableQuest",
          questID = 200,
          questLevel = 1,
          routeKey = "quest-accept:200",
          goalAvailabilityQuestID = 200,
          point = { c = 0, x = 11, y = 0 },
        },
        {
          kind = "objective",
          questID = 200,
          questLevel = 1,
          questObjectiveIndex = 1,
          objectiveRequired = 1,
          routeKey = "quest-objective:200:1",
          requiredStopKeys = { "quest-accept:200" },
          point = { c = 0, x = 12, y = 0 },
        },
        {
          kind = "turnin",
          questID = 200,
          questLevel = 1,
          routeKey = "quest-turnin:200",
          requiredStopKeys = { "quest-objective:200:1" },
          point = { c = 0, x = 13, y = 0 },
        },
      }
    end
    local function discoverStops(projectedState, previousAvailability)
      local evaluated = provider:Evaluate(projectedState)
      local stops = evaluated.available[200]
        and not previousAvailability.available[200] and targetStages() or {}
      return stops, { available = evaluated.available }
    end
    return Planner.SearchRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 200 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      initialAvailability = { available = initial.available },
      discoverStops = discoverStops,
    })
  end

  Harness.test("goal model validates saved goals", function()
    local plan, warning = Goals.NormalizePlan({
      mode = "any",
      nextID = 2,
      goals = {
        { id = 1, type = Goals.TYPE_LEVEL, target = 50 },
        { id = 1, type = "unsupported", target = 20 },
        { id = 2, type = Goals.TYPE_LEVEL, target = 61 },
      },
    })

    Harness.assertNil(plan.mode)
    Harness.assertEqual(1, #plan.goals)
    Harness.assertEqual(2, plan.nextID)
    Harness.assertStringContains(warning, "invalid or duplicate")
    local unsupported, reason = Goals.Add(plan, "unsupported", 20)
    Harness.assertNil(unsupported)
    Harness.assertStringContains(reason, "goal type")
    local updated, added = Goals.Add(plan, Goals.TYPE_QUEST, 20)
    Harness.assertEqual(2, added.id)
    Harness.assertEqual(3, updated.nextID)
    local removed, didRemove = Goals.Remove(updated, added.id)
    Harness.assertTrue(didRemove)
    Harness.assertEqual(1, #removed.goals)
  end)

  Harness.test("planning horizon bounds quest candidates from the real player level", function()
    local plan = Goals.NormalizePlan({
      planningHorizonLevels = 4,
      goals = {},
    })
    Harness.assertEqual(4, plan.planningHorizonLevels)
    local ceiling, ceilingError = Goals.PlanningLevelCeiling(plan, {
      level = 1,
      captureAvailability = { level = true },
    })
    Harness.assertEqual(5, ceiling, ceilingError)

    local planningState = {
      level = 1,
      captureAvailability = { level = true },
      activeQuests = { [2] = true, [3] = true },
    }
    local filtered, excluded, maximumLevel =
      Planner.FilterStopsByPlanningHorizon({
        { kind = "availableQuest", questID = 0, questLevel = 0 },
        { kind = "availableQuest", questID = 1, questLevel = 5 },
        { kind = "objective", questID = 2, questLevel = 6,
          futureQuestStage = true, plannedForAvailableQuestID = 2 },
        { kind = "turnin", questID = 3 },
        { kind = "classSkill", spellID = 1 },
        { kind = "flightPath", flightPathID = 2, taskLevel = 60 },
        { kind = "availableQuest", questID = 6, questLevel = 6 },
      }, plan, planningState)
    Harness.assertEqual(5, maximumLevel)
    Harness.assertEqual(6, #filtered)
    Harness.assertEqual(1, #excluded)
    Harness.assertEqual(0, filtered[1].questLevel)
    Harness.assertEqual("availableQuest", filtered[2].kind)
    Harness.assertEqual("objective", filtered[3].kind,
      "accepted quest objectives bypass the level window by default")
    Harness.assertEqual("turnin", filtered[4].kind,
      "accepted quest turn-ins bypass the level window by default")
    Harness.assertEqual("classSkill", filtered[5].kind)
    Harness.assertEqual("flightPath", filtered[6].kind)
    Harness.assertEqual(6, excluded[1].stop.questID)
    Harness.assertStringContains(excluded[1].reason, "beyond the planning window")

    local chained = Planner.FilterStopsByPlanningHorizon({
      { kind = "availableQuest", questID = 20, questLevel = 9, routeKey = "quest-accept:20" },
      { kind = "turnin", questID = 20, questLevel = 9, futureQuestStage = true,
        plannedForAvailableQuestID = 20, routeKey = "quest-turnin:20",
        requiredStopKeys = { "quest-accept:20" } },
      { kind = "availableQuest", questID = 21, questLevel = 4, routeKey = "quest-accept:21",
        requiredStopKeys = { "quest-turnin:20" } },
      { kind = "availableQuest", questID = 22, questLevel = 9, routeKey = "quest-accept:22" },
    }, plan, { level = 1, captureAvailability = { level = true } })
    local chainedIDs = {}
    for _, stop in ipairs(chained) do chainedIDs[#chainedIDs + 1] = stop.questID end
    Harness.assertEqual("20,20,21", table.concat(chainedIDs, ","),
      "a high-level predecessor of an in-window quest stays; unrelated ones do not")

    local realPlayerState = {
      level = 1,
      captureAvailability = { level = true },
    }
    local simulatedPlayerState = { level = 2 }
    local function filterDiscoveredStops(_, newlyDiscoveredStops)
      return Planner.FilterStopsByPlanningHorizon(
        newlyDiscoveredStops, plan, realPlayerState)
    end
    local discoveredStops, discoveryExclusions, discoveryCeiling =
      filterDiscoveredStops(simulatedPlayerState, {
        { kind = "availableQuest", questID = 10, questLevel = 5 },
        { kind = "availableQuest", questID = 11, questLevel = 6 },
      })
    Harness.assertEqual(5, discoveryCeiling)
    Harness.assertEqual(1, #discoveredStops)
    Harness.assertEqual(1, #discoveryExclusions)
    Harness.assertEqual(10, discoveredStops[1].questID)

    local updated, setError = Goals.SetPlanningHorizonLevels(plan, 5)
    Harness.assertNotNil(updated, setError)
    Harness.assertEqual(5, updated.planningHorizonLevels)
    local invalid, invalidError = Goals.SetPlanningHorizonLevels(plan, 61)
    Harness.assertNil(invalid)
    Harness.assertStringContains(invalidError, "whole number from -5 to 5")
    local capped = Goals.PlanningLevelCeiling(updated, 59)
    Harness.assertEqual(60, capped)

    local belowPlayer = Goals.SetPlanningHorizonLevels(plan, -2)
    Harness.assertEqual(-2, belowPlayer.planningHorizonLevels)
    local playerTen = { level = 10, captureAvailability = { level = true } }
    local lowStops, lowExcluded, lowCeiling = Planner.FilterStopsByPlanningHorizon({
      { kind = "availableQuest", questID = 30, questLevel = 8 },
      { kind = "availableQuest", questID = 31, questLevel = 9 },
      { kind = "availableQuest", questID = 32, questLevel = 10 },
    }, belowPlayer, playerTen)
    Harness.assertEqual(8, lowCeiling)
    Harness.assertEqual(1, #lowStops)
    Harness.assertEqual(30, lowStops[1].questID)
    Harness.assertEqual(2, #lowExcluded)
    local atPlayer = Goals.SetPlanningHorizonLevels(plan, 0)
    Harness.assertEqual(10, Goals.PlanningLevelCeiling(atPlayer, playerTen))
    local nothing = Goals.SetPlanningHorizonLevels(plan, -5)
    Harness.assertEqual(5, Goals.PlanningLevelCeiling(nothing, playerTen))

    local xpPlan = Goals.NormalizePlan({
      constraints = {
        planningHorizonLevels = 0,
        minimumQuestXPPercent = 80,
      },
    })
    local xpFiltered, xpExcluded = Planner.FilterStopsByPlanningHorizon({
      { kind = "availableQuest", questID = 40, questLevel = 3 },
      { kind = "availableQuest", questID = 41, questLevel = 4 },
      { kind = "objective", questID = 42, questLevel = 3 },
    }, xpPlan, playerTen)
    Harness.assertEqual(2, #xpFiltered)
    Harness.assertEqual(1, #xpExcluded)
    Harness.assertEqual(41, xpFiltered[1].questID)
    Harness.assertEqual(42, xpFiltered[2].questID)
    Harness.assertStringContains(xpExcluded[1].reason, "minimum XP threshold")

    local questLogFiltered, questLogExcluded =
      Planner.FilterStopsByPlanningHorizon({
        { kind = "objective", questID = 42, questLevel = 3 },
        { kind = "turnin", questID = 43, questLevel = 11,
          futureQuestStage = true, plannedForAvailableQuestID = 43 },
      }, Goals.NormalizePlan({
        constraints = {
          planningHorizonLevels = 0,
          minimumQuestXPPercent = 80,
          applyQuestFiltersToQuestLog = true,
        },
      }), {
        level = 10,
        captureAvailability = { level = true },
        activeQuests = { [42] = true, [43] = true },
      })
    Harness.assertEqual(0, #questLogFiltered)
    Harness.assertEqual(2, #questLogExcluded,
      "the checkbox applies both level constraints to accepted quest-log tasks")
    Harness.assertStringContains(questLogExcluded[1].reason, "minimum XP threshold")
    Harness.assertStringContains(questLogExcluded[2].reason, "planning window")

    local fullRatePlan = Goals.NormalizePlan({
      constraints = {
        planningHorizonLevels = 0,
        minimumQuestXPPercent = 100,
      },
    })
    local fullRateFiltered, fullRateExcluded = Planner.FilterStopsByPlanningHorizon({
      {
        kind = "availableQuest",
        questID = 93585,
        questLevel = 49,
        questXPLevel = 34,
        questXPBase = 2700,
      },
      {
        kind = "availableQuest",
        questID = 93429,
        questLevel = 49,
        questXPLevel = 35,
        questXPBase = 0,
      },
    }, fullRatePlan, 49)
    Harness.assertEqual(0, #fullRateFiltered)
    Harness.assertEqual(2, #fullRateExcluded)
    Harness.assertStringContains(fullRateExcluded[1].reason, "Quest XP level 34")
    Harness.assertStringContains(fullRateExcluded[2].reason, "Quest XP level 35")
  end)

  Harness.test("reach-level target automatically loads quest data through its level", function()
    local PlanTarget = ToDo.PlanTarget
    local plan = PlanTarget.BuildRuntimeGoalPlan({
      mode = PlanTarget.REACH_LEVEL,
      level = 20,
    }, { planningHorizonLevels = 2 })
    local ceiling, ceilingError = Goals.PlanningLevelCeiling(plan, {
      level = 1,
      captureAvailability = { level = true },
    })
    Harness.assertEqual(20, ceiling, ceilingError)

    local completedTargetCeiling = Goals.PlanningLevelCeiling(plan, 21)
    Harness.assertEqual(21, completedTargetCeiling)

    local allTasksPlan = PlanTarget.BuildRuntimeGoalPlan({
      mode = PlanTarget.ALL_TASKS,
    }, { planningHorizonLevels = 2 })
    Harness.assertEqual(3, Goals.PlanningLevelCeiling(allTasksPlan, 1))
  end)

  Harness.test("planning window can capture the real player level without active goals", function()
    local game = ToDo.Ports.Get("wow")
    Harness.assertTrue(type(game) == "table" and type(game.UnitLevel) == "function",
      "the test WoW client exposes UnitLevel")
    local expectedLevel = tonumber(game.UnitLevel("player"))
    local realPlayerLevel, levelError = PlayerState.CaptureRealPlayerLevel()
    Harness.assertEqual(expectedLevel, realPlayerLevel, levelError)
  end)

  Harness.test("goal search ignores task-level gaps", function()
    local state, stateError = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    Harness.assertNotNil(state, stateError)
    local plan = {
      planningHorizonLevels = 60,
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 9001 } },
    }
    local function questRoute(questLevel)
      return {
        {
          kind = "availableQuest",
          questID = 9001,
          questLevel = questLevel,
          routeKey = "quest-accept:9001",
          point = { c = 0, x = 1, y = 0 },
        },
        {
          kind = "objective",
          questID = 9001,
          questLevel = questLevel,
          futureQuestStage = true,
          plannedForAvailableQuestID = 9001,
          questObjectiveIndex = 1,
          objectiveRequired = 1,
          routeKey = "quest-objective:9001:1",
          requiredStopKeys = { "quest-accept:9001" },
          point = { c = 0, x = 2, y = 0 },
        },
        {
          kind = "turnin",
          questID = 9001,
          questLevel = questLevel,
          futureQuestStage = true,
          plannedForAvailableQuestID = 9001,
          routeKey = "quest-turnin:9001",
          requiredStopKeys = { "quest-objective:9001:1" },
          point = { c = 0, x = 3, y = 0 },
        },
      }
    end
    local function search(questLevel)
      return Planner.SearchRoute(questRoute(questLevel), plan, state,
        { c = 0, x = 0, y = 0 }, function(from, to)
          return math.abs(to.x - from.x)
        end)
    end

    local overLevelRoute, overLevelInfo, overLevelError = search(28)
    Harness.assertNotNil(overLevelRoute, overLevelError)
    Harness.assertEqual("optimalWithinCandidates", overLevelInfo.status)
    Harness.assertEqual(3, #overLevelRoute)

    local eligibleRoute, eligibleInfo, eligibleError = search(20)
    Harness.assertNotNil(eligibleRoute, eligibleError)
    Harness.assertEqual("optimalWithinCandidates", eligibleInfo.status)
    Harness.assertEqual(3, #eligibleRoute)

    local unknownLevelStops, unknownLevelExcluded =
      Planner.FilterStopsByPlanningHorizon(questRoute(nil), plan, 20)
    Harness.assertEqual(0, #unknownLevelStops)
    Harness.assertEqual(3, #unknownLevelExcluded)
  end)

  Harness.test("goal model requires every custom goal to be complete", function()
    local plan = {
      goals = {
        { id = 1, type = Goals.TYPE_LEVEL, target = 50 },
        { id = 2, type = Goals.TYPE_QUEST, target = 7001 },
        { id = 3, type = Goals.TYPE_QUEST, target = 7002 },
      },
    }
    local state = {
      level = 50,
      completedQuests = { [7001] = true },
    }
    local evaluation = Goals.EvaluatePlan(plan, state)
    Harness.assertFalse(evaluation.complete)
    Harness.assertEqual(2, evaluation.completeCount)
    Harness.assertEqual("Not completed", evaluation.goals[3].progress)

    state.completedQuests[7002] = true
    Harness.assertTrue(Goals.EvaluatePlan(plan, state).complete)

    local unknown = Goals.EvaluatePlan({
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 99 } },
    }, {})
    Harness.assertEqual("unknown", unknown.status)
  end)

  Harness.test("goal state capture reads level and quest completion", function()
    local previousPorts = ToDo.Ports
    local client = {
      UnitLevel = function() return 30 end,
      C_QuestLog = {
        GetAllCompletedQuestIDs = function() return { 100 } end,
      },
    }
    ToDo.Ports = {
      Get = function(name) return name == "wow" and client or nil end,
    }
    local ok, state = pcall(PlayerState.CaptureForPlan, {
      goals = {
        { id = 1, type = Goals.TYPE_LEVEL, target = 50 },
        { id = 2, type = Goals.TYPE_QUEST, target = 100 },
        { id = 3, type = Goals.TYPE_QUEST, target = 200 },
      },
    })

    ToDo.Ports = previousPorts
    Harness.assertTrue(ok, state)
    Harness.assertEqual(30, state.level)
    Harness.assertTrue(state.completedQuests[100])
    Harness.assertFalse(state.completedQuests[200])
    Harness.assertNil(state.captureWarning)
  end)

  Harness.test("planner hydration creates an action-ready character snapshot", function()
    local state, stateError = PlayerState.FromSnapshot({
      level = 30,
      faction = "Alliance",
      mapPosition = { mapID = 12, x = 0.25, y = 0.75, zone = "Test Zone" },
      worldPosition = { c = 0, x = 1, y = 2, zone = "Test Zone" },
      quests = {
        [42] = { active = true, complete = false },
      },
      completedQuests = { [100] = true },
      questObjectives = {
        [42] = { [1] = { current = 0, required = 1, complete = false } },
      },
      questReadyToTurnIn = {},
      bags = { [2001] = 2 },
      bank = { [2002] = 3 },
      knownFlightPaths = { [10] = true },
      flightPathStatuses = { [10] = "discovered" },
    }, {
      level = 30,
      completedQuests = { [100] = true },
    }, ToDo.QuestXPProjection.CreateState(30, 10, 47400, 60))

    Harness.assertNotNil(state, stateError)
    Harness.assertTrue(state.simulationReady)
    Harness.assertTrue(state.simulationRequested)
    Harness.assertEqual(30, state.level)
    Harness.assertEqual(12, state.position.mapID)
    Harness.assertEqual(0.25, state.position.x)
    Harness.assertTrue(state.activeQuests[42].active)
    Harness.assertTrue(state.completedQuests[100])
    Harness.assertEqual(0, state.questObjectives[42][1].current)
    Harness.assertEqual(2, state.bagItems[2001])
    Harness.assertEqual(3, state.bankItems[2002])
    Harness.assertTrue(state.knownFlightPaths[10])
    Harness.assertEqual(10, state.xpState.xp)
    Harness.assertTrue(state.captureAvailability.completedQuests)

    local unknown = assert(PlayerState.FromSnapshot({
      level = 30, completedQuests = {}, completedQuestsKnown = false,
    }, { completedQuests = {} }))
    Harness.assertFalse(unknown.captureAvailability.completedQuests,
      "an unavailable full completed-quest list cannot confirm a new hand-in")
  end)

  Harness.test("planner hydration only warns when neither coordinate format is usable", function()
    local worldOnly = assert(PlayerState.FromSnapshot({
      level = 1, worldPosition = { c = 0, x = -8940, y = -129 },
    }))
    Harness.assertNil(worldOnly.captureWarning)
    Harness.assertNil(worldOnly.mapPosition)
    Harness.assertEqual(-8940, worldOnly.worldPosition.x)

    local mapOnly = assert(PlayerState.FromSnapshot({
      level = 1, mapPosition = { mapID = 1429, x = 0.48, y = 0.42 },
    }))
    Harness.assertNil(mapOnly.captureWarning)

    local invalid = assert(PlayerState.FromSnapshot({
      level = 1, worldPosition = { c = 0, x = -8940, y = math.huge },
    }))
    Harness.assertStringContains(invalid.captureWarning, "Character position is unavailable")
  end)

  Harness.test("goal capture hydrates the live snapshot and XP projection", function()
    local previousPorts = ToDo.Ports
    local previousFromClient = ToDo.QuestXPProjection.FromClient
    ToDo.Ports = {
      Get = function(name)
        if name == "wow" then return { UnitLevel = function() return 30 end } end
      end,
    }
    local function captureSnapshot()
      return {
        level = 30,
        faction = "Alliance",
        mapPosition = { mapID = 12, x = 0.25, y = 0.75 },
        worldPosition = { c = 0, x = 1, y = 2 },
        quests = {},
        completedQuests = {},
        questObjectives = {},
        questReadyToTurnIn = {},
        bags = {},
        bank = {},
        knownFlightPaths = {},
        flightPathStatuses = {},
      }
    end
    ToDo.QuestXPProjection.FromClient = function()
      return ToDo.QuestXPProjection.CreateState(30, 10, 47400, 60)
    end

    local ok, state = pcall(PlayerState.CaptureForPlan, {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 50 } },
    }, true, false, captureSnapshot)

    ToDo.Ports = previousPorts
    ToDo.QuestXPProjection.FromClient = previousFromClient
    Harness.assertTrue(ok, state)
    Harness.assertTrue(state.simulationReady)
    Harness.assertTrue(state.simulationRequested)
    Harness.assertEqual(30, state.level)
    Harness.assertEqual(12, state.position.mapID)
    Harness.assertEqual(10, state.xpState.xp)
    Harness.assertNil(state.captureWarning)
  end)

  Harness.test("unknown captured goal fields remain unknown", function()
    local result = Goals.EvaluatePlan({
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 20 } },
    }, {
      level = 10,
      captureAvailability = { level = false },
    })

    Harness.assertEqual("unknown", result.status)
    Harness.assertFalse(result.goals[1].known)
  end)

  Harness.test("goal routing reports unavailable hydrated state instead of simulating defaults", function()
    local state = PlayerState.FromSnapshot(nil, {
      level = 10,
      completedQuests = {},
    }, nil, { "Character snapshot API is unavailable." })
    local _, _, routeError = Planner.TrimRoute({ { kind = "turnin", questID = 42 } }, {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 20 } },
    }, state)

    Harness.assertStringContains(routeError, "Character snapshot API is unavailable.")
  end)

  Harness.test("goal traversal applies quest transitions to hydrated state", function()
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 1, y = 2 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 10,
      completedQuests = {},
    })
    local route = {
      { kind = "availableQuest", questID = 42, questTitle = "First quest" },
      {
        kind = "objective",
        questID = 42,
        questTitle = "First quest",
        questObjectiveIndex = 1,
        objectiveRequired = 1,
        objectiveCurrent = 0,
      },
      { kind = "turnin", questID = 42, questTitle = "First quest" },
    }

    local trimmed, result, routeError = Planner.TrimRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 42 } },
    }, state)

    Harness.assertNil(routeError)
    Harness.assertEqual(3, #trimmed)
    Harness.assertTrue(result.complete)
    Harness.assertNil(state.activeQuests[42])
    Harness.assertNil(state.bagItems[55])
    Harness.assertEqual("turnin", trimmed[#trimmed].kind)
  end)

  Harness.test("goal traversal applies projected XP and level transitions", function()
    local state = PlayerState.FromSnapshot({
      level = 30,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 1, y = 2 },
      quests = { [42] = { active = true, complete = true } },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [42] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 30,
      completedQuests = {},
    }, ToDo.QuestXPProjection.CreateState(30, 47000, 47400, 60))
    local route = {{
      kind = "turnin",
      questID = 42,
      questTitle = "XP quest",
      questXPBase = 1000,
      questXPLevel = 30,
    }}

    local trimmed, result, routeError = Planner.TrimRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 31 } },
    }, state)

    Harness.assertNil(routeError)
    Harness.assertEqual(1, #trimmed)
    Harness.assertTrue(result.complete)
    Harness.assertEqual(31, trimmed.projectedPlayerLevelAfter)
    Harness.assertEqual(30, state.level)
  end)

  Harness.test("zero-XP turn-ins do not require Questie quest-level data", function()
    local xpState, xpError =
      ToDo.QuestXPProjection.CreateState(1, 0, 400, 60)
    Harness.assertNotNil(xpState, xpError)

    local reward, projected, _, projectionError =
      ToDo.QuestXPProjection.ProjectRoute({
        { kind = "turnin", questID = 8767, questXPBase = 0 },
      }, xpState)

    Harness.assertNil(projectionError)
    Harness.assertEqual(0, reward)
    Harness.assertEqual(1, projected.level)
    Harness.assertStringContains(
      ToDo.QuestXPProjection.FormatDetail(0, nil, 1, 0, 1, true),
      "ToDoTracker assumption: 0 XP")
  end)

  Harness.test("XP projection traces every step across a level-up", function()
    local projection = ToDo.QuestXPProjection
    local initial = projection.CreateState(1, 390, 400, 60)
    local turnIn = {
      kind = "turnin",
      questID = 8768,
      questXPBase = 45,
      questXPLevel = 1,
    }
    local pickup = { kind = "availableQuest", questID = 8769 }
    local total, final, _, projectionError, trace =
      projection.ProjectRoute({ turnIn, pickup }, initial)

    Harness.assertNil(projectionError)
    Harness.assertEqual(45, total)
    Harness.assertEqual(2, final.level)
    Harness.assertEqual(35, final.xp)
    Harness.assertEqual(1, trace[turnIn].level)
    Harness.assertEqual(390, trace[turnIn].xp)
    Harness.assertEqual(45, trace[turnIn].reward)
    Harness.assertEqual(2, trace[turnIn].levelAfter)
    Harness.assertEqual(35, trace[turnIn].xpAfter)
    Harness.assertEqual(2, trace[pickup].level)
    Harness.assertEqual(35, trace[pickup].xp)
    Harness.assertEqual(0, trace[pickup].reward)
    Harness.assertEqual(35, trace[pickup].xpAfter)
  end)

  Harness.test("bounded goal search finds the cheapest feasible quest sequence", function()
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {
      {
        kind = "availableQuest",
        questID = 42,
        questLevel = 10,
        routeKey = "quest-accept:42",
        point = { c = 0, x = 10, y = 0 },
        estimatedTaskSeconds = 0,
      },
      {
        kind = "objective",
        questID = 42,
        questLevel = 10,
        questObjectiveIndex = 1,
        objectiveRequired = 1,
        routeKey = "quest-objective:42:1",
        requiredStopKeys = { "quest-accept:42" },
        point = { c = 0, x = 20, y = 0 },
        estimatedTaskSeconds = 60,
      },
      {
        kind = "turnin",
        questID = 42,
        questLevel = 10,
        routeKey = "quest-turnin:42",
        requiredStopKeys = { "quest-objective:42:1" },
        point = { c = 0, x = 30, y = 0 },
        estimatedTaskSeconds = 0,
      },
      {
        kind = "availableQuest",
        questID = 99,
        questLevel = 10,
        routeKey = "quest-accept:99",
        point = { c = 0, x = 100, y = 0 },
        estimatedTaskSeconds = 0,
      },
    }

    local searched, info, searchError = Planner.SearchRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 42 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end)

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertTrue(info.exact)
    Harness.assertEqual(3, #searched)
    Harness.assertEqual(42, searched[1].questID)
    Harness.assertEqual("objective", searched[2].kind)
    Harness.assertEqual("turnin", searched[3].kind)
    Harness.assertEqual(90, info.estimatedSeconds)
    Harness.assertNil(state.completedQuests[42])
  end)

  Harness.test("bounded goal search discovers a quest unlocked by a hand-in", function()
    local state = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [10] = { active = true } },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [10] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    local initialAvailability = { available = { [20] = false } }
    local discoveredStops = {
      {
        kind = "availableQuest",
        questID = 20,
        questLevel = 20,
        routeKey = "quest-accept:20",
        goalAvailabilityQuestID = 20,
        point = { c = 0, x = 2, y = 0 },
      },
      {
        kind = "objective",
        questID = 20,
        questLevel = 20,
        questObjectiveIndex = 1,
        objectiveRequired = 1,
        routeKey = "quest-objective:20:1",
        requiredStopKeys = { "quest-accept:20" },
        point = { c = 0, x = 3, y = 0 },
        points = {
          { c = 0, x = 3, y = 0 },
          { c = 0, x = 30, y = 0 },
        },
        questStartPoints = { { c = 0, x = 100, y = 0 } },
      },
      {
        kind = "turnin",
        questID = 20,
        questLevel = 20,
        routeKey = "quest-turnin:20",
        requiredStopKeys = { "quest-objective:20:1" },
        point = { c = 0, x = 4, y = 0 },
      },
    }
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "turnin",
        questID = 10,
        questLevel = 20,
        routeKey = "quest-turnin:10",
        point = { c = 0, x = 1, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 20 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      initialAvailability = initialAvailability,
      potentialStops = discoveredStops,
      discoverStops = function(projectedState, previousAvailability)
        local unlocked = projectedState.completedQuests[10] == true
        local availability = { available = { [20] = unlocked } }
        if not unlocked or previousAvailability.available[20] then
          return {}, availability
        end
        return discoveredStops, availability
      end,
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(1, info.discoveredQuestCount)
    Harness.assertEqual(4, info.maximumBranchDepth,
      "the initial task and prepared conditional stops bound branch depth")
    Harness.assertEqual(4, #searched)
    Harness.assertEqual(10, searched[1].questID)
    Harness.assertEqual(20, searched[2].questID)
    Harness.assertEqual("objective", searched[3].kind)
    Harness.assertEqual(30, searched[3].point.x,
      "discovered objectives use the location selected from their quest start")
    Harness.assertEqual("turnin", searched[4].kind)
  end)

  Harness.test("all-task search batches town quests around unlocked chain stages", function()
    local town = { c = 0, x = 0, y = 0 }
    local questLocations = {
      [101] = 10,
      [102] = 20,
      [202] = 20,
      [103] = 30,
      [303] = 30,
    }
    local function questStops(questID, title)
      local prefix = "quest:" .. tostring(questID)
      local point = { c = 0, x = questLocations[questID], y = 0 }
      return {
        {
          kind = "availableQuest",
          questID = questID,
          questTitle = title,
          questLevel = 20,
          goalAvailabilityQuestID = questID,
          routeKey = prefix .. ":accept",
          point = town,
        },
        {
          kind = "objective",
          questID = questID,
          questTitle = title,
          questLevel = 20,
          questObjectiveIndex = 1,
          objectiveRequired = 1,
          routeKey = prefix .. ":objective",
          requiredStopKeys = { prefix .. ":accept" },
          point = point,
        },
        {
          kind = "turnin",
          questID = questID,
          questTitle = title,
          questLevel = 20,
          routeKey = prefix .. ":turnin",
          requiredStopKeys = { prefix .. ":objective" },
          point = town,
        },
      }
    end
    local route = {}
    for _, quest in ipairs({
        { 101, "Chain: A" },
        { 102, "Chain: B" },
        { 202, "Town quest: B" },
        { 303, "Town quest: C" },
        { 103, "Chain: C" },
      }) do
      for _, stop in ipairs(questStops(quest[1], quest[2])) do
        route[#route + 1] = stop
      end
    end
    local plan = Goals.NormalizePlan()
    local initialAvailability = {
      available = {
        [101] = true,
        [102] = false,
        [103] = false,
        [202] = true,
        [303] = true,
      },
    }
    local function discoverStops(projectedState, previousAvailability)
      local available = {}
      for questID, isAvailable in pairs(previousAvailability.available) do
        available[questID] = isAvailable
      end
      if projectedState.completedQuests[101] and not available[102] then
        available[102] = true
      end
      if projectedState.completedQuests[102] and not available[103] then
        available[103] = true
      end
      return {}, { available = available }
    end

    local state, stateError = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = town,
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    Harness.assertNotNil(state, stateError)

    local comparison = RouteSearchComparison.New()
    local benchmark = dofile(TESTS_DIR .. "\\benchmark_search_metrics.lua").New()
    local function travelTime(from, to)
      return math.abs(to.x - from.x)
    end
    local searched, info, searchError = Planner.SearchRoute(route, plan,
      state, town, travelTime, {
      requireAllTasks = true,
      initialAvailability = initialAvailability,
      discoverStops = discoverStops,
      onSolution = function(result, resultInfo)
        comparison.onSolution(result, resultInfo)
        benchmark:Observe(resultInfo, resultInfo.expandedStates)
      end,
      onActionCandidate = comparison.onActionCandidate,
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertTrue(info.exact)
    Harness.assertEqual(15, #searched)
    Harness.assertEqual(120, info.estimatedSeconds)
    local firstSolution = comparison.solutions[1]
    local firstOptimal = RouteSearchComparison.FirstOptimal(comparison, searched)
    Harness.assertNotNil(firstSolution)
    Harness.assertNotNil(firstOptimal)
    Harness.assertEqual(140, firstSolution.cost)
    Harness.assertEqual(120, firstOptimal.cost)
    local outcome = benchmark:Finish(info, info.expandedStates)
    Harness.assertEqual(140, outcome.first.costSeconds)
    Harness.assertEqual(120, outcome.firstOptimal.costSeconds)
    Harness.assertEqual(firstOptimal.expandedStates, outcome.firstOptimal.expandedStates)
    Harness.assertEqual(info.expandedStates, outcome.proofExpandedStates)
    Harness.assertEqual(info.expandedStates, outcome.proofElapsedSeconds)
    local unproven = benchmark:Finish({
      status = "bestFound", exact = false, expandedStates = info.expandedStates,
    }, info.expandedStates)
    Harness.assertNil(unproven.firstOptimal)
    Harness.assertNil(unproven.proofExpandedStates)
    Harness.assertNil(unproven.proofElapsedSeconds)
    Harness.assertTrue(firstOptimal.expandedStates <= 75,
      "the known-optimal town-chain route took "
        .. tostring(firstOptimal.expandedStates) .. " expansions to find")

    local function matchesPrefix(candidate, routePrefix, prefixLength)
      if #candidate.prefix ~= prefixLength then return false end
      for index = 1, prefixLength do
        if candidate.prefix[index] ~= routePrefix[index].routeKey then
          return false
        end
      end
      return true
    end
    local candidatesAtB = {}
    for _, candidate in ipairs(comparison.actionCandidates) do
      if matchesPrefix(candidate, firstSolution.route, 8) then
        candidatesAtB[#candidatesAtB + 1] = candidate
      end
    end
    table.sort(candidatesAtB, function(left, right)
      return left.candidateOrderPosition < right.candidateOrderPosition
    end)
    Harness.assertTrue(#candidatesAtB > 0,
      "the first branch's actions at B were captured")
    Harness.assertEqual("quest:303:objective", candidatesAtB[1].routeKey)
    Harness.assertEqual(10, candidatesAtB[1].estimatedTravelSeconds)

    local townTurnIn
    for _, candidate in ipairs(candidatesAtB) do
      if candidate.routeKey == "quest:102:turnin" then
        townTurnIn = candidate
        break
      end
    end
    Harness.assertNotNil(townTurnIn,
      "the town quest turn-in is available at the B split")
    Harness.assertTrue(townTurnIn.candidateOrderPosition
      > candidatesAtB[1].candidateOrderPosition)
    Harness.assertEqual(20, townTurnIn.estimatedTravelSeconds)

    local routeIndexByKey = {}
    for index, stop in ipairs(searched) do
      routeIndexByKey[stop.routeKey] = index
    end
    Harness.assertTrue(routeIndexByKey["quest:101:turnin"]
      < routeIndexByKey["quest:102:accept"])
    Harness.assertTrue(routeIndexByKey["quest:102:turnin"]
      < routeIndexByKey["quest:103:accept"])

    local locationSequence = {}
    for _, stop in ipairs(searched) do
      local x = stop.point.x
      if locationSequence[#locationSequence] ~= x then
        locationSequence[#locationSequence + 1] = x
      end
    end
    Harness.assertEqual("0,10,0,20,0,30,0",
      table.concat(locationSequence, ","))

    local comparisonReport =
      RouteSearchComparison.Format(comparison, searched)
    Harness.assertStringContains(comparisonReport,
      "First split after 8 shared actions")
    Harness.assertStringContains(comparisonReport,
      "#1/15 objective Town quest: C")
    Harness.assertStringContains(comparisonReport,
      "#2/15 turnin Chain: B")
    io.write(comparisonReport, "\n")
  end)

  Harness.test("goal-directed search reranks actions from the current point", function()
    local town = { c = 0, x = 0, y = 0 }
    local objectivePoint = { c = 0, x = 20, y = 0 }
    local function questStops(questID, title)
      local prefix = "quest:" .. tostring(questID)
      return {
        {
          kind = "availableQuest",
          questID = questID,
          questTitle = title,
          questLevel = 20,
          routeKey = prefix .. ":accept",
          goalAvailabilityQuestID = questID,
          point = town,
        },
        {
          kind = "objective",
          questID = questID,
          questTitle = title,
          questLevel = 20,
          routeKey = prefix .. ":objective",
          questObjectiveIndex = 1,
          objectiveRequired = 1,
          requiredStopKeys = { prefix .. ":accept" },
          point = objectivePoint,
        },
        {
          kind = "turnin",
          questID = questID,
          questTitle = title,
          questLevel = 20,
          routeKey = prefix .. ":turnin",
          requiredStopKeys = { prefix .. ":objective" },
          point = town,
        },
      }
    end
    local route = {}
    for _, stop in ipairs(questStops(101, "Quest A")) do
      route[#route + 1] = stop
    end
    for _, stop in ipairs(questStops(202, "Quest B")) do
      route[#route + 1] = stop
    end
    local state, stateError = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = town,
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    Harness.assertNotNil(state, stateError)

    local comparison = RouteSearchComparison.New()
    local searched, info, searchError = Planner.SearchRoute(route, {
      goals = {
        { id = 1, type = Goals.TYPE_QUEST, target = 101 },
        { id = 2, type = Goals.TYPE_QUEST, target = 202 },
      },
    }, state, town, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      requireAllTasks = false,
      initialAvailability = { available = { [101] = true, [202] = true } },
      onSolution = comparison.onSolution,
      onActionCandidate = comparison.onActionCandidate,
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertTrue(info.exact)
    Harness.assertEqual(40, info.estimatedSeconds)
    local firstSolution = comparison.solutions[1]
    Harness.assertNotNil(firstSolution)
    Harness.assertEqual("quest:101:objective", firstSolution.route[3].routeKey)

    local candidatesAtMine = {}
    for _, candidate in ipairs(comparison.actionCandidates) do
      local matchesPrefix = #candidate.prefix == 3
      for index = 1, 3 do
        if candidate.prefix[index] ~= firstSolution.route[index].routeKey then
          matchesPrefix = false
          break
        end
      end
      if matchesPrefix then
        candidatesAtMine[#candidatesAtMine + 1] = candidate
      end
    end
    table.sort(candidatesAtMine, function(left, right)
      return left.candidateOrderPosition < right.candidateOrderPosition
    end)
    Harness.assertEqual("quest:202:objective", candidatesAtMine[1].routeKey)
    Harness.assertEqual(0, candidatesAtMine[1].estimatedTravelSeconds)
    local questATurnIn
    for _, candidate in ipairs(candidatesAtMine) do
      if candidate.routeKey == "quest:101:turnin" then
        questATurnIn = candidate
        break
      end
    end
    Harness.assertNotNil(questATurnIn)
    Harness.assertTrue(questATurnIn.candidateOrderPosition
      > candidatesAtMine[1].candidateOrderPosition)
    Harness.assertEqual(20, questATurnIn.estimatedTravelSeconds)
  end)

  Harness.test("goal optimizer chooses the cheaper any-of Questie prerequisite", function()
    local searched, info, searchError =
      searchQuestPrerequisites("preQuestSingle", { 100, 101 })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(4, #searched)
    Harness.assertEqual("turnin", searched[1].kind)
    Harness.assertEqual(101, searched[1].questID,
      "the closer of the two alternative prerequisites is selected")
    Harness.assertEqual("availableQuest", searched[2].kind)
    Harness.assertEqual(200, searched[2].questID)
    Harness.assertEqual("objective", searched[3].kind)
    Harness.assertEqual("turnin", searched[4].kind)
    for _, stop in ipairs(searched) do
      Harness.assertFalse(stop.kind == "turnin" and stop.questID == 100,
        "the other alternative is not treated as mandatory")
    end
  end)

  Harness.test("goal optimizer requires every Questie preQuestGroup prerequisite", function()
    local searched, info, searchError =
      searchQuestPrerequisites("preQuestGroup", { 100, 101 })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(5, #searched)
    Harness.assertEqual(101, searched[1].questID)
    Harness.assertEqual(100, searched[2].questID)
    Harness.assertEqual("availableQuest", searched[3].kind)
    Harness.assertEqual(200, searched[3].questID)
    Harness.assertEqual("objective", searched[4].kind)
    Harness.assertEqual("turnin", searched[5].kind)
  end)

  Harness.test("bounded goal search discovers quests unlocked by a projected level-up", function()
    local state = PlayerState.FromSnapshot({
      level = 30,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [10] = { active = true, complete = true } },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [10] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 30, completedQuests = {} },
      ToDo.QuestXPProjection.CreateState(30, 47000, 47400, 60))
    local unlockedAtLevel
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "turnin",
        questID = 10,
        questLevel = 30,
        questXPBase = 1000,
        questXPLevel = 30,
        routeKey = "quest-turnin:10",
        point = { c = 0, x = 1, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 20 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      initialAvailability = { available = { [20] = false } },
      discoverStops = function(projectedState, previousAvailability)
        local unlocked = projectedState.level >= 31
        local availability = { available = { [20] = unlocked } }
        if not unlocked or previousAvailability.available[20] then
          return {}, availability
        end
        unlockedAtLevel = projectedState.level
        return {
          {
            kind = "availableQuest",
            questID = 20,
            questLevel = 31,
            objectiveFree = true,
            routeKey = "quest-accept:20",
            goalAvailabilityQuestID = 20,
            point = { c = 0, x = 2, y = 0 },
          },
          {
            kind = "turnin",
            questID = 20,
            questLevel = 31,
            questXPBase = 0,
            questXPLevel = 31,
            routeKey = "quest-turnin:20",
            requiredStopKeys = { "quest-accept:20" },
            point = { c = 0, x = 3, y = 0 },
          },
        }, availability
      end,
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(31, unlockedAtLevel)
    Harness.assertEqual(1, info.discoveredQuestCount)
    Harness.assertEqual(3, #searched)
    Harness.assertEqual(20, searched[2].questID)
    Harness.assertEqual("turnin", searched[3].kind)
  end)

  Harness.test("bounded goal search selects the nearest quest task", function()
    local state = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 20,
      completedQuests = {},
    })
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "turnin",
        questID = 110,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 40, y = 0 },
      },
      {
        kind = "turnin",
        questID = 110,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 5, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 110 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end)

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(5, searched[1].point.x)
    Harness.assertEqual(5, info.estimatedSeconds)
  end)

  Harness.test("goal search ranks candidates by exact cost, not their distance bound", function()
    local state = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [1] = 1, [2] = 1, [3] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    local route = {}
    for questID, x in ipairs({ 5, 40, 45 }) do
      route[questID] = {
        kind = "turnin",
        questID = questID,
        handInOnly = true,
        objectiveFree = true,
        routeKey = "quest:" .. questID,
        point = { c = 0, x = x, y = 0 },
      }
    end
    -- The nearest quest by straight line is the slowest to reach.
    local seconds = { [5] = 100, [40] = 40, [45] = 50 }
    local _, info = Planner.SearchRoute(route, {
      goals = {
        { id = 1, type = Goals.TYPE_QUEST, target = 1 },
        { id = 2, type = Goals.TYPE_QUEST, target = 2 },
        { id = 3, type = Goals.TYPE_QUEST, target = 3 },
      },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return from.x == 0 and seconds[to.x] or math.abs(to.x - from.x)
    end, { maxExpansions = 1, captureSearchTree = true, distanceSpeedCeiling = 1 })

    local order = { info.activeBranch.actions[1].stop.routeKey }
    for _, candidate in ipairs(info.activeBranch.choiceCursor.remainingCandidates) do
      order[#order + 1] = candidate.routeKey
    end
    Harness.assertEqual("quest:2,quest:3,quest:1", table.concat(order, ","))
  end)

  Harness.test("travel-biased first route completes nearby work without changing route costs", function()
    local state = PlayerState.FromSnapshot({
      level = 20, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [101] = { title = "Nearby" }, [202] = { title = "Distant" } },
      completedQuests = {}, questObjectives = {}, questReadyToTurnIn = {},
      bags = {}, bank = {}, knownFlightPaths = {}, flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    local route = {
      { kind = "objective", questID = 101, questObjectiveIndex = 1,
        objectiveTaskType = "collect", objectiveCurrent = 0,
        objectiveRequired = 5, routeKey = "near-objective",
        point = { c = 0, x = 1, y = 0 } },
      { kind = "turnin", questID = 101, routeKey = "near-turnin",
        requiredStopKeys = { "near-objective" },
        point = { c = 0, x = 2, y = 0 } },
      { kind = "objective", questID = 202, questObjectiveIndex = 1,
        objectiveTaskType = "collect", objectiveCurrent = 0,
        objectiveRequired = 1, routeKey = "far-objective",
        point = { c = 0, x = 226, y = 0 } },
      { kind = "turnin", questID = 202, routeKey = "far-turnin",
        requiredStopKeys = { "far-objective" },
        point = { c = 0, x = 226, y = 0 } },
    }
    local function run(weight)
      local first
      local result, info, searchError = Planner.SearchRoute(route, { goals = {} },
        state, { c = 0, x = 0, y = 0 },
        function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true, rankingTravelWeight = weight,
          onSolution = function(candidate) first = first or candidate end,
        })
      Harness.assertNotNil(result, searchError)
      return first, result, info
    end
    local baselineFirst, baseline, baselineInfo = run(1)
    local biasedFirst, biased, biasedInfo = run(1.1)
    Harness.assertEqual("far-objective", baselineFirst[1].routeKey)
    Harness.assertEqual("near-objective", biasedFirst[1].routeKey)
    Harness.assertEqual("near-turnin", biasedFirst[2].routeKey)
    Harness.assertEqual(baselineInfo.bestEstimatedSeconds, biasedInfo.bestEstimatedSeconds)
    Harness.assertEqual(baseline.estimatedTravelSeconds, biased.estimatedTravelSeconds)
    Harness.assertEqual(226, biased.estimatedTravelSeconds)
    Harness.assertEqual(360, biased.estimatedTaskSeconds)
    Harness.assertTrue(biasedInfo.exact)
  end)

  Harness.test("ready quests add a small penalty to delaying their hand-in", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true,
      activeQuests = { [101] = true },
      questReadyToTurnIn = { [101] = true },
    })
    local route = {
      { kind = "availableQuest", questID = 202, goalAvailabilityQuestID = 202,
        routeKey = "pickup:202", point = { c = 0, x = 10, y = 0 },
        estimatedTaskSeconds = 0 },
      { kind = "turnin", questID = 101, routeKey = "turnin:101",
        point = { c = 0, x = 10.5, y = 0 }, estimatedTaskSeconds = 0 },
    }
    local function firstRoute(delayPenaltyWeight)
      local result, info, searchError = Planner.SearchRoute(route, { goals = {} },
        state, origin, function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true,
          firstSolutionOnly = true,
          initialAvailability = { available = { [202] = true } },
          readyQuestDelayPenaltyWeight = delayPenaltyWeight,
        })
      Harness.assertNotNil(result, searchError)
      return result, info
    end

    local baseline, baselineInfo = firstRoute(0)
    local preferred, preferredInfo = firstRoute(0.1)
    Harness.assertEqual("pickup:202", baseline[1].routeKey)
    Harness.assertEqual("turnin:101", preferred[1].routeKey)
    Harness.assertEqual(10.5, baselineInfo.bestEstimatedSeconds)
    Harness.assertEqual(11, preferredInfo.bestEstimatedSeconds)

    local approximate, approximateInfo, approximateError =
      Planner.SearchRoute({ route[2] }, { goals = {} }, state, origin,
        function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true,
          minimumImprovementSeconds = 1,
        })
    Harness.assertNotNil(approximate, approximateError)
    Harness.assertFalse(approximateInfo.exact,
      "a nonzero minimum-improvement threshold cannot prove optimality")
  end)

  Harness.test("bounded goal search accounts for a ready hearthstone", function()
    local state = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [10] = 1, [20] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 20,
      completedQuests = {},
    })
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "turnin",
        questID = 10,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 45, y = 0 },
        hearthstoneBefore = true,
      },
      {
        kind = "turnin",
        questID = 10,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 80, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 10 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      hearthstoneAvailable = true,
      hearthstoneDestination = { c = 0, x = 100, y = 0 },
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(80, searched[1].point.x)
    Harness.assertTrue(searched[1].hearthstoneBefore)
    Harness.assertEqual(true, info.hearthstoneUsed)
    Harness.assertEqual(30, info.estimatedSeconds)
  end)

  Harness.test("bounded goal search clears stale hearthstone instructions", function()
    local state = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [10] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 20,
      completedQuests = {},
    })
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "turnin",
        questID = 10,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 45, y = 0 },
        hearthstoneBefore = true,
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 10 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end)

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertNil(searched[1].hearthstoneBefore)
    Harness.assertEqual(45, searched[1].estimatedTravelSeconds)
  end)

  Harness.test("goal search handles more than 96 candidate tasks exactly", function()
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [20] = 1, [21] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {}
    for index = 1, 96 do
      route[index] = {
        kind = "turnin",
        questID = index % 2 + 1,
        handInOnly = true,
        objectiveFree = true,
        requiredPlayerLevel = 11,
        point = { c = 0, x = index, y = 0 },
      }
    end
    route[97] = {
      kind = "turnin",
      questID = 1,
      handInOnly = true,
      objectiveFree = true,
      routeKey = "turnin:97",
      point = { c = 0, x = 97, y = 0 },
    }
    route[98] = {
      kind = "turnin",
      questID = 2,
      handInOnly = true,
      objectiveFree = true,
      routeKey = "turnin:98",
      requiredStopKeys = { "turnin:97" },
      point = { c = 0, x = 98, y = 0 },
    }
    local searched, info, searchError = Planner.SearchRoute(route, {
      goals = {
        { id = 1, type = Goals.TYPE_QUEST, target = 1 },
        { id = 2, type = Goals.TYPE_QUEST, target = 2 },
      },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end)

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertTrue(info.exact)
    Harness.assertEqual(98, info.candidateCount)
    Harness.assertNil(info.maxDepth)
    Harness.assertEqual(2, #searched)
    Harness.assertEqual("turnin:97", searched[1].routeKey)
    Harness.assertEqual("turnin:98", searched[2].routeKey)
  end)

  Harness.test("goal search continues beyond the former default depth cap", function()
    local state = PlayerState.FromSnapshot({
      level = 10, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {}, completedQuests = {}, questObjectives = {},
      questReadyToTurnIn = {}, bags = {}, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {}
    for index = 1, 201 do
      route[index] = {
        kind = "flightPath", flightPathID = 10000 + index,
        routeKey = "flight:" .. index, point = { c = 0, x = 0, y = 0 },
      }
    end
    local found = false
    local result, info, searchError = Planner.SearchRoute(route, { goals = {} },
      state, { c = 0, x = 0, y = 0 }, function() return 0 end, {
        requireAllTasks = true, searchOrder = "input",
        onSolution = function() found = true end,
        shouldCancel = function() return found end,
      })
    Harness.assertNotNil(result, searchError)
    Harness.assertEqual(201, #result)
    Harness.assertNil(info.maxDepth)
    Harness.assertNil(info.depthLimitReached)
    Harness.assertEqual("flight:201", result[201].routeKey)
  end)

  Harness.test("goal search publishes an early simulated prefix and continues", function()
    local state = PlayerState.FromSnapshot({
      level = 10, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {}, completedQuests = {}, questObjectives = {},
      questReadyToTurnIn = {}, bags = {}, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {}
    for index = 1, 4 do
      route[index] = {
        kind = "flightPath", flightPathID = 20000 + index,
        routeKey = "flight:" .. index, point = { c = 0, x = index, y = 0 },
      }
    end
    local first, publishedDepths = nil, {}
    local options = {
      requireAllTasks = true, searchOrder = "input", partialEveryDepth = 2,
      onPartialSolution = function(partial, info)
        if not first then first = { route = partial, info = info } end
        publishedDepths[#partial] = true
      end,
    }
    local origin = { c = 0, x = 0, y = 0 }
    local travel = function(from, to) return math.abs(to.x - from.x) end
    local result, info, searchError = Planner.SearchRoute(
      route, { goals = {} }, state, origin, travel, options)
    Harness.assertNotNil(result, searchError)
    Harness.assertNotNil(first)
    Harness.assertEqual(1, #first.route)
    Harness.assertTrue(first.info.partial)
    Harness.assertNil(first.info.depthLimitReached)
    Harness.assertNil(first.info.deadEndReached)
    Harness.assertTrue(publishedDepths[2], "search must extend the published prefix")
    local replayed, _, _, replayError =
      Planner.ReplayRoutePrefix(first.route, state, nil, #first.route)
    Harness.assertNotNil(replayed, replayError)
    Harness.assertTrue(replayed.knownFlightPaths[20001])
    Harness.assertNil(replayed.knownFlightPaths[20002])
    Harness.assertNil(replayed.knownFlightPaths[20003])
    Harness.assertEqual(4, #result)
    Harness.assertFalse(info.partial == true)

    options.maxExpansions = 3
    local partial, partialInfo = Planner.SearchRoute(
      route, { goals = {} }, state, origin, travel, options)
    Harness.assertNotNil(partial)
    Harness.assertEqual(2, #partial)
    Harness.assertEqual("partial", partialInfo.status)
    Harness.assertNil(partialInfo.depthLimitReached)
    Harness.assertEqual("maxExpansions", partialInfo.terminationReason)
  end)

  Harness.test("goal search enforces a configurable action-depth limit", function()
    local bags, route = {}, {}
    local previousRouteKey
    for index = 1, 51 do
      local questID = 1000 + index
      local routeKey = "turnin:" .. questID
      route[index] = {
        kind = "turnin",
        questID = questID,
        handInOnly = true,
        objectiveFree = true,
        routeKey = routeKey,
        requiredStopKeys = previousRouteKey and { previousRouteKey } or nil,
        point = { c = 0, x = 0, y = 0 },
      }
      previousRouteKey = routeKey
    end
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = bags,
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local plan = Goals.NormalizePlan({ goals = {} })
    local origin = { c = 0, x = 0, y = 0 }
    local travelTime = function() return 0 end
    local limited, limitedInfo, limitError = Planner.SearchRoute(
      route, plan, state, origin, travelTime, {
        requireAllTasks = true,
        captureSearchTree = true,
        searchAlgorithm = "aStar",
        maxDepth = 50,
      })

    Harness.assertNotNil(limited, limitError)
    Harness.assertEqual(50, #limited)
    Harness.assertEqual("turnin:1001", limited[1].routeKey)
    Harness.assertEqual("turnin:1050", limited[50].routeKey)
    Harness.assertEqual(50, limitedInfo.maxDepth)
    Harness.assertEqual("partial", limitedInfo.status)
    Harness.assertTrue(limitedInfo.partial)
    Harness.assertFalse(limitedInfo.exact)
    Harness.assertEqual("maxDepth", limitedInfo.terminationReason)
    Harness.assertNil(limitedInfo.activeBranch)
    Harness.assertNil(limitError)

    local questPlan = { goals = {} }
    for index = 1, 51 do
      questPlan.goals[index] = {
        id = index, type = Goals.TYPE_QUEST, target = 1000 + index,
      }
    end
    local goalPartial, goalInfo, goalError = Planner.SearchRoute(
      route, questPlan, state, origin, travelTime, { maxDepth = 50 })
    Harness.assertNotNil(goalPartial, goalError)
    Harness.assertEqual(50, #goalPartial)
    Harness.assertEqual("partial", goalInfo.status)
    local replayed, _, _, replayError =
      Planner.ReplayRoutePrefix(goalPartial, state, nil, #goalPartial)
    Harness.assertNotNil(replayed, replayError)
    Harness.assertFalse(Goals.EvaluatePlan(questPlan, replayed).complete)

    local boundaryRoute = {}
    for index = 1, 50 do boundaryRoute[index] = route[index] end
    local boundary, boundaryInfo, boundaryError = Planner.SearchRoute(
      boundaryRoute, plan, state, origin, travelTime,
      { requireAllTasks = true, maxDepth = 50 })
    Harness.assertNotNil(boundary, boundaryError)
    Harness.assertEqual(50, #boundary)
    Harness.assertEqual("optimalWithinCandidates", boundaryInfo.status)
    Harness.assertTrue(boundaryInfo.exact)

    local complete, completeInfo, completeError = Planner.SearchRoute(
      route, plan, state, origin, travelTime, {
        requireAllTasks = true,
        maxDepth = 51,
      })
    Harness.assertNotNil(complete, completeError)
    Harness.assertEqual(51, completeInfo.maxDepth)
    Harness.assertEqual("optimalWithinCandidates", completeInfo.status)
    Harness.assertTrue(completeInfo.exact)
    Harness.assertEqual(51, #complete)

    local invalid, invalidInfo, invalidError = Planner.SearchRoute(
      route, plan, state, origin, travelTime, {
        requireAllTasks = true,
        maxDepth = 0,
      })
    Harness.assertNil(invalid)
    Harness.assertEqual("invalidBounds", invalidInfo.status)
    Harness.assertStringContains(invalidError, "depth limit")
  end)

  Harness.test("goal search fails at a dead end and names each remaining task's reason", function()
    local bags, route = {}, {}
    for index = 1, 3 do
      local questID = 2000 + index
      route[index] = {
        kind = "turnin",
        questID = questID,
        handInOnly = true,
        objectiveFree = true,
        routeKey = "turnin:" .. questID,
        requiredPlayerLevel = index == 3 and 99 or nil,
        point = { c = 0, x = index, y = 0 },
      }
    end
    local state = PlayerState.FromSnapshot({
      level = 10, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {}, completedQuests = {}, questObjectives = {},
      questReadyToTurnIn = {}, bags = bags, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local deadEnds = {}
    local partial, info, searchError = Planner.SearchRoute(
      route, Goals.NormalizePlan({ goals = {} }), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end,
      { requireAllTasks = true, onDeadEnd = function(event)
        deadEnds[#deadEnds + 1] = event
      end })

    Harness.assertNil(partial)
    Harness.assertEqual("deadEnd", info.status)
    Harness.assertEqual("deadEnd", info.terminationReason)
    Harness.assertStringContains(searchError, "dead end after 2 step(s)")
    Harness.assertStringContains(searchError, "levelBlocked=1")
    Harness.assertStringContains(searchError, "[turnin:2003]: requires level 99")
    Harness.assertEqual(1, #deadEnds, "the first dead end stops the search")
    Harness.assertEqual(2, deadEnds[1].depth)
    Harness.assertEqual(10, deadEnds[1].level)
    Harness.assertEqual(0, deadEnds[1].applicableActions)
    Harness.assertTrue(deadEnds[1].levelBlocked)
    Harness.assertNotNil(deadEnds[1].lastRouteKey)
    Harness.assertEqual(info.deadEnd, deadEnds[1])
    Harness.assertEqual("turnin:2003", deadEnds[1].blockedTasks[1].routeKey)
    Harness.assertEqual(99, deadEnds[1].blockedTasks[1].detail)
  end)

  Harness.test("unknown item sources are added only after a dead end", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true,
      activeQuests = { [1] = true },
      questObjectives = {
        [1] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local route = {
      {
        kind = "objective", routeKey = "objective:crafted",
        questID = 1, questObjectiveIndex = 1, inventoryTracked = true,
        objectiveItemID = 9002, objectiveRequired = 1, objectiveCurrent = 0,
        noLocation = true, requiresHeldItem = true, hasSelectedCraftSource = true,
      },
      {
        kind = "craftReagent", routeKey = "craft:crafted:reagent:9001",
        questID = 1, goalOptional = true, inventoryTracked = true,
        objectiveItemID = 9001, objectiveRequired = 2,
        noLocation = true, requiresHeldItem = true,
        craftObjectiveKey = "objective:crafted",
        craftGoalItemID = 9002, craftGoalRequired = 1,
      },
      {
        kind = "craft", routeKey = "craft:crafted",
        questID = 1, goalOptional = true, craftObjectiveKey = "objective:crafted",
        craftGoalItemID = 9002, craftGoalRequired = 1,
        craftOutputItemID = 9002, craftOutputCount = 1,
        craftReagents = { { itemID = 9001, count = 2 } },
        noLocation = true,
      },
    }
    local options = {
      requireAllTasks = true,
      allowUnknownSourceFallback = true,
      removeExcluded = function(stops) return stops end,
      exclusionRevision = function() return 1 end,
    }
    local result, info, searchError = Planner.SearchRouteWithExclusions(
      route, Goals.NormalizePlan(), state, origin,
      function() return 0 end, options)

    Harness.assertNotNil(result, searchError)
    Harness.assertTrue(info.unknownSourceFallback)
    Harness.assertTrue(info.approximate)
    Harness.assertFalse(info.exact)
    Harness.assertEqual(1, info.unknownSourceFallbackAttempts)
    local fallback, crafted, objective = false, false, false
    for _, stop in ipairs(result) do
      if stop.kind == "unknownSource" then
        fallback = true
        Harness.assertEqual(9001, stop.objectiveItemID)
        Harness.assertEqual(2, stop.objectiveRequired)
        Harness.assertTrue(stop.inventoryTracked)
        Harness.assertTrue(stop.noLocation)
        Harness.assertStringContains(stop.title, "Unknown source")
      elseif stop.kind == "craft" then
        crafted = true
      elseif stop.kind == "objective" then
        objective = true
      end
    end
    Harness.assertTrue(fallback, "the route includes an explicit assumed-source step")
    Harness.assertTrue(crafted, "the selected crafting path remains usable")
    Harness.assertTrue(objective, "the quest item objective completes after crafting")

    local noFallback, deadEndInfo = Planner.SearchRouteWithExclusions(
      route, Goals.NormalizePlan(), state, origin, function() return 0 end, {
        requireAllTasks = true,
        removeExcluded = function(stops) return stops end,
        exclusionRevision = function() return 1 end,
      })
    Harness.assertNil(noFallback)
    Harness.assertEqual("deadEnd", deadEndInfo.status)
    Harness.assertFalse(deadEndInfo.unknownSourceFallback == true)
  end)

  Harness.test("budget-limited goal search does not enable unknown-source fallback", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true,
      activeQuests = { [5] = true },
      questReadyToTurnIn = { [5] = true },
    })
    local route = {
      {
        kind = "turnin", routeKey = "turnin:5", questID = 5,
        handInOnly = true, objectiveFree = true, point = origin,
      },
      {
        kind = "objective", routeKey = "objective:unknown",
        questID = 6, questObjectiveIndex = 1, inventoryTracked = true,
        objectiveItemID = 9003, objectiveRequired = 1,
        noLocation = true, requiresHeldItem = true,
      },
    }
    local result, info = Planner.SearchRouteWithExclusions(
      route, Goals.NormalizePlan(), state, origin, function() return 0 end, {
        requireAllTasks = true, maxDepth = 1, allowUnknownSourceFallback = true,
        removeExcluded = function(stops) return stops end,
        exclusionRevision = function() return 1 end,
      })
    Harness.assertNotNil(result)
    Harness.assertEqual("partial", info.status)
    Harness.assertFalse(info.unknownSourceFallback == true)
    for _, stop in ipairs(result) do
      Harness.assertFalse(stop.kind == "unknownSource")
    end
  end)

  Harness.test("goal search turns in a quest after its remaining captured objective", function()
    local capturedObjectives = {
      { index = 1, numFulfilled = 1, numRequired = 1, finished = true },
      { index = 2, numFulfilled = 0, numRequired = 1, finished = false },
      { index = 3, numFulfilled = 1, numRequired = 1, finished = true },
    }
    local snapshot = {
      level = 20, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [49] = { active = true } }, completedQuests = {},
      questObjectives = { [49] = capturedObjectives }, questReadyToTurnIn = {},
      bags = {}, bank = {}, knownFlightPaths = {}, flightPathStatuses = {},
    }
    local state = PlayerState.FromSnapshot(snapshot, { level = 20, completedQuests = {} })
    local route = {
      { kind = "objective", questID = 49, questObjectiveIndex = 2,
        objectiveCurrent = 0, objectiveRequired = 1, routeKey = "corn",
        point = { c = 0, x = 1, y = 0 } },
      { kind = "turnin", questID = 49, routeKey = "hand-in",
        requiredStopKeys = { "corn" }, point = { c = 0, x = 2, y = 0 } },
    }
    local result, info, searchError = Planner.SearchRoute(route, { goals = {} },
      state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end,
      { requireAllTasks = true })
    Harness.assertNotNil(result, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(2, #result)
    Harness.assertEqual("corn", result[1].routeKey)
    Harness.assertEqual("hand-in", result[2].routeKey)
    Harness.assertNil(capturedObjectives[1].complete)

    capturedObjectives[3] = { index = 3 }
    local unknownState = PlayerState.FromSnapshot(
      snapshot, { level = 20, completedQuests = {} })
    local partial, partialInfo, partialError = Planner.SearchRoute(route, { goals = {} },
      unknownState, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end,
      { requireAllTasks = true })
    Harness.assertNil(partial)
    Harness.assertEqual("deadEnd", partialInfo.status)
    Harness.assertStringContains(partialError, "[hand-in]: simulation failed")
  end)

  Harness.test("goal search skips completed objective stops before quest hand-in", function()
    local snapshot = {
      level = 20, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [49] = { active = true } }, completedQuests = {},
      questObjectives = {
        [49] = {
          { index = 1, numFulfilled = 1, numRequired = 1, finished = true },
          { index = 2, numFulfilled = 0, numRequired = 1, finished = false },
          { index = 3, numFulfilled = 1, numRequired = 1, finished = true },
        },
      },
      questReadyToTurnIn = {}, bags = {}, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
    }
    local state = PlayerState.FromSnapshot(snapshot, { level = 20, completedQuests = {} })
    local route = {
      { kind = "objective", questID = 49, questObjectiveIndex = 1,
        objectiveCurrent = 1, objectiveRequired = 1, objectiveSatisfied = true,
        routeKey = "completed-one", noLocation = true },
      { kind = "objective", questID = 49, questObjectiveIndex = 2,
        objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "remaining", point = { c = 0, x = 1, y = 0 } },
      { kind = "objective", questID = 49, questObjectiveIndex = 3,
        objectiveCurrent = 1, objectiveRequired = 1, objectiveSatisfied = true,
        routeKey = "completed-three", noLocation = true },
      { kind = "turnin", questID = 49, routeKey = "hand-in",
        requiredStopKeys = { "completed-one", "remaining", "completed-three" },
        point = { c = 0, x = 2, y = 0 } },
    }
    local result, _, searchError = Planner.SearchRoute(route, { goals = {} },
      state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(from.x - to.x) end,
      { requireAllTasks = true })
    Harness.assertNotNil(result, searchError)
    Harness.assertEqual(2, #result)
    Harness.assertEqual("remaining", result[1].routeKey)
    Harness.assertEqual("hand-in", result[2].routeKey)
  end)

  Harness.test("first route picks up a quest that also needs the dungeon before entering", function()
    local completed = { [301] = false, [302] = false }
    local state = PlayerState.FromSnapshot({
      level = 30, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [301] = { title = "Held dungeon quest" } },
      completedQuests = completed, questObjectives = {},
      questReadyToTurnIn = {}, bags = {}, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
    }, { level = 30, completedQuests = completed })
    local dungeon = { c = 0, x = 5000, y = 0 }
    local region = {
      regionKey = "dungeon:test",
      dungeonKey = "test",
      dungeonName = "Test",
      entrancePoints = { dungeon },
    }
    local function inside(questID, required)
      return {
        kind = "objective", questID = questID, questLevel = 30,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:" .. questID .. ":1",
        requiredStopKeys = required, dungeonRegion = region, point = dungeon,
      }
    end
    local route = {
      inside(301),
      { kind = "availableQuest", questID = 302, questLevel = 30,
        routeKey = "quest-accept:302", point = { c = 0, x = -7000, y = 0 } },
      inside(302, { "quest-accept:302" }),
    }
    local firstRoute
    local searched, _, searchError = Planner.SearchRoute(route, Goals.NormalizePlan(),
      state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end, {
        requireAllTasks = true,
        onSolution = function(solution) firstRoute = firstRoute or solution end,
      })

    Harness.assertNotNil(searched, searchError)
    Harness.assertNotNil(firstRoute)
    Harness.assertEqual("quest-accept:302", firstRoute[1].routeKey)
    for _, stop in ipairs(firstRoute) do
      Harness.assertFalse(stop.kind == "dungeonEntry" or stop.kind == "dungeonExit")
    end
  end)

  Harness.test("entry travel cost encourages batching dungeon quests", function()
    local state = ToDo.ActionState.Create({
      level = 30, faction = "Alliance", simulationReady = true,
      activeQuests = { [301] = true },
    })
    local point = { c = 0, x = 0, y = 0 }
    local region = {
      regionKey = "dungeon:ranking",
      dungeonName = "Test",
      entrancePoints = { point },
    }
    local route = {
      { kind = "objective", questID = 301, questObjectiveIndex = 1,
        objectiveRequired = 1, routeKey = "objective:301",
        dungeonRegion = region, point = point },
      { kind = "availableQuest", questID = 302, routeKey = "accept:302",
        point = { c = 0, x = 10, y = 0 } },
      { kind = "objective", questID = 302, questObjectiveIndex = 1,
        objectiveRequired = 1, routeKey = "objective:302",
        requiredStopKeys = { "accept:302" }, dungeonRegion = region, point = point },
    }
    local first
    local searched, _, searchError = Planner.SearchRoute(route, Goals.NormalizePlan(),
      state, point, function(a, b) return math.abs(a.x - b.x) end, {
        requireAllTasks = true,
        onSolution = function(solution) first = first or solution end,
      })
    Harness.assertNotNil(searched, searchError)
    Harness.assertNotNil(first)
    Harness.assertEqual("accept:302", first[1].routeKey)
    Harness.assertEqual("objective:301", first[2].routeKey)
    Harness.assertEqual("objective:302", first[3].routeKey)
    Harness.assertEqual(2410, first[2].estimatedTravelSeconds)
    Harness.assertEqual(0, first[3].estimatedTravelSeconds)
  end)

  Harness.test("DFS node-frame reuse preserves the selected route", function()
    local state = PlayerState.FromSnapshot({
      level = 10, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {}, completedQuests = {}, questObjectives = {},
      questReadyToTurnIn = {}, bags = {}, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local origin = { c = 0, x = 0, y = 0 }
    local route = {}
    for index = 1, 3 do
      route[index] = {
        kind = "flightPath", flightPathID = 7000 + index,
        routeKey = "flight:" .. index, point = { c = 0, x = index, y = 0 },
      }
    end
    local function travel(from, to)
      if from.x == 0 then return to.x end
      if from.x == 2 and to.x == 3 then return 0.1 end
      return 10
    end
    local function search(reuseFrames)
      return Planner.SearchRoute(route, { goals = {} }, state, origin, travel, {
        requireAllTasks = true,
        searchOrder = "input",
        reuseDFSNodeFrames = reuseFrames,
      })
    end
    local allocated, allocatedInfo, allocatedError = search(false)
    local pooled, pooledInfo, pooledError = search(true)
    Harness.assertNotNil(allocated, allocatedError)
    Harness.assertNotNil(pooled, pooledError)
    Harness.assertEqual(#allocated, #pooled)
    Harness.assertEqual(allocatedInfo.bestEstimatedSeconds,
      pooledInfo.bestEstimatedSeconds)
    Harness.assertEqual(allocatedInfo.expandedStates, pooledInfo.expandedStates)
    Harness.assertTrue(pooledInfo.dfsNodeFrameCount > 0)
    for index, stop in ipairs(allocated) do
      Harness.assertEqual(stop.routeKey, pooled[index].routeKey)
    end
  end)

  Harness.test("depth-limited search improves partial routes across branches", function()
    local state = PlayerState.FromSnapshot({
      level = 10, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {}, completedQuests = {}, questObjectives = {},
      questReadyToTurnIn = {}, bags = {}, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {}
    for index = 1, 3 do
      route[index] = {
        kind = "flightPath", flightPathID = 7000 + index,
        routeKey = "flight:" .. index, point = { c = 0, x = index, y = 0 },
      }
    end
    local function travel(from, to)
      if from.x == 0 then return to.x end
      if from.x == 2 and to.x == 3 then return 0.1 end
      return 10
    end
    for _, algorithm in ipairs({ "depthFirst", "aStar", "dijkstra" }) do
      local published = {}
      local result, info, err = Planner.SearchRoute(route, { goals = {} }, state,
        { c = 0, x = 0, y = 0 }, travel, {
          requireAllTasks = true, maxDepth = 2,
          searchAlgorithm = algorithm, searchOrder = "input",
          onPartialSolution = function(candidate, candidateInfo)
            published[#published + 1] = {
              first = candidate[1].routeKey,
              cost = candidateInfo.bestEstimatedSeconds,
            }
          end,
        })
      Harness.assertNotNil(result, err)
      Harness.assertEqual("partial", info.status)
      Harness.assertFalse(info.exact)
      Harness.assertEqual(2, #result)
      Harness.assertEqual("flight:2", result[1].routeKey)
      Harness.assertEqual("flight:3", result[2].routeKey)
      Harness.assertTrue(#published >= 1)
      if algorithm == "depthFirst" then
        Harness.assertTrue(#published >= 2, "search must improve the first partial route")
        Harness.assertEqual("flight:1", published[1].first)
        Harness.assertTrue(published[#published].cost < published[1].cost)
      end
    end

    local cancelled = false
    local result, info = Planner.SearchRoute(route, { goals = {} }, state,
      { c = 0, x = 0, y = 0 }, travel, {
        requireAllTasks = true, maxDepth = 2, searchOrder = "input",
        onPartialSolution = function() cancelled = true end,
        shouldCancel = function() return cancelled end,
      })
    Harness.assertNotNil(result)
    Harness.assertEqual("partial", info.status)
    Harness.assertTrue(info.cancelled)
    Harness.assertEqual(2, #result)

    local budgetReached = false
    result, info = Planner.SearchRoute(route, { goals = {} }, state,
      { c = 0, x = 0, y = 0 }, travel, {
        requireAllTasks = true, maxDepth = 2, searchOrder = "input",
        onPartialSolution = function() budgetReached = true end,
        onSearchWork = function() return budgetReached end,
      })
    Harness.assertNotNil(result)
    Harness.assertEqual("partial", info.status)
    Harness.assertEqual("searchWorkStopped", info.terminationReason)
    Harness.assertEqual(2, #result)

    local excluded, revision, restarted = {}, 0, 0
    result, info = Planner.SearchRouteWithExclusions(route, { goals = {} }, state,
      { c = 0, x = 0, y = 0 }, travel, {
        requireAllTasks = true, searchOrder = "input",
        removeExcluded = function(stops)
          local kept = {}
          for _, stop in ipairs(stops) do
            if not excluded[stop.routeKey] then kept[#kept + 1] = stop end
          end
          return kept
        end,
        exclusionRevision = function() return revision end,
        onExclusionRestart = function() restarted = restarted + 1 end,
        onSolution = function()
          if not excluded["flight:1"] then
            excluded["flight:1"] = true
            revision = revision + 1
          end
        end,
      })
    Harness.assertNotNil(result)
    Harness.assertEqual(1, restarted)
    Harness.assertEqual(1, info.exclusionRestarts)
    Harness.assertEqual(2, #result, "the restarted search excludes the blacklisted task")
    for _, step in ipairs(result) do
      Harness.assertTrue(step.routeKey ~= "flight:1")
    end
  end)

  Harness.test("depth-limited search prefers a later complete goal route", function()
    local state = PlayerState.FromSnapshot({
      level = 10, faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {}, completedQuests = {}, questObjectives = {},
      questReadyToTurnIn = {}, bags = { [8001] = 1 }, bank = {},
      knownFlightPaths = {}, flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {
      { kind = "flightPath", flightPathID = 7001, routeKey = "flight:1",
        point = { c = 0, x = 1, y = 0 } },
      { kind = "flightPath", flightPathID = 7002, routeKey = "flight:2",
        point = { c = 0, x = 2, y = 0 } },
      { kind = "turnin", questID = 8001, handInOnly = true,
        objectiveFree = true,
        routeKey = "quest:8001", point = { c = 0, x = 4, y = 0 } },
    }
    local partialCount, completeCount = 0, 0
    local result, info, err = Planner.SearchRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 8001 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      if from.x == 0 then return to.x end
      if from.x == 1 and to.x == 2 then return 1 end
      return 10
    end, {
      maxDepth = 2,
      onPartialSolution = function() partialCount = partialCount + 1 end,
      onSolution = function() completeCount = completeCount + 1 end,
    })
    Harness.assertNotNil(result, err)
    Harness.assertTrue(partialCount > 0)
    Harness.assertTrue(completeCount > 0)
    Harness.assertNil(info.partial)
    Harness.assertEqual("quest:8001", result[#result].routeKey)
    Harness.assertTrue(info.depthLimitReached)
    Harness.assertFalse(info.exact)
  end)

  Harness.test("goal search reports branches rejected by the incumbent", function()
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [20] = 1, [21] = 1, [22] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {}
    for index = 1, 3 do
      local itemID = 19 + index
      route[index] = {
        kind = "turnin",
        questID = 1,
        handInOnly = true,
        objectiveFree = true,
        routeKey = "turnin:" .. itemID,
        point = { c = 0, x = index, y = 0 },
      }
    end
    local searched, info, searchError = Planner.SearchRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 1 } },
    }, state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end)

    Harness.assertNotNil(searched, searchError)
    Harness.assertTrue(info.exact)
    Harness.assertTrue(info.incumbentBranchPrunes > 0)
  end)

  Harness.test("all-task search reports equivalent-state memoization prunes", function()
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [20] = 1, [21] = 1, [22] = 1, [23] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local positions = {
      { x = 10, y = 1 },
      { x = 1, y = 0 },
      { x = 10, y = 0 },
      { x = 10, y = 0 },
    }
    local function makeRoute()
      local route = {}
      for index, point in ipairs(positions) do
        local questID = 19 + index
        route[index] = {
          kind = "turnin",
          questID = questID,
          handInOnly = true,
          objectiveFree = true,
          routeKey = "turnin:" .. questID,
          point = { c = 0, x = point.x, y = point.y },
          estimatedTaskSeconds = index,
        }
      end
      return route
    end
    local function search(reuseSolvedStateSuffixes)
      return Planner.SearchRoute(makeRoute(),
        Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
        function(from, to)
          local dx, dy = to.x - from.x, to.y - from.y
          return 10 * math.sqrt(dx * dx + dy * dy)
        end,
        { requireAllTasks = true, searchOrder = "input",
          distanceSpeedCeiling = 1000,
          reuseSolvedStateSuffixes = reuseSolvedStateSuffixes })
    end

    local baseline, baselineInfo, baselineError = search(false)
    Harness.assertNotNil(baseline, baselineError)
    local searched, info, searchError = search(true)
    Harness.assertNotNil(searched, searchError)
    Harness.assertTrue(info.exact)
    Harness.assertTrue(info.memoizedStatePrunes > 0)
    Harness.assertTrue(info.solvedStateSuffixCacheHits > 0)
    Harness.assertTrue(info.solvedStateSuffixCacheAvoidedExpansions > 0)
    Harness.assertEqual(baselineInfo.bestEstimatedSeconds, info.bestEstimatedSeconds)
    Harness.assertEqual(#baseline, #searched)
    for index, stop in ipairs(baseline) do
      Harness.assertEqual(stop.routeKey, searched[index].routeKey)
    end
  end)

  Harness.test("transposed hand-ins reaching the same availability merge in the memo", function()
    local state = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [10] = { active = true }, [11] = { active = true },
        [12] = { active = true } },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [10] = true, [11] = true, [12] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    local route = {}
    for index, questID in ipairs({ 10, 11, 12 }) do
      route[index] = {
        kind = "turnin",
        questID = questID,
        questLevel = 20,
        routeKey = "quest-turnin:" .. questID,
        point = { c = 0, x = questID == 12 and 50 or 1, y = 0 },
      }
    end
    local searched, info, searchError = Planner.SearchRoute(route,
      Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end, {
        requireAllTasks = true,
        initialAvailability = { available = {} },
        discoverStops = function(projectedState)
          local completed = projectedState.completedQuests
          return {}, { available = { [20] = completed[10] == true
            and completed[11] == true } }
        end,
      })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(3, #searched)
    Harness.assertTrue(info.memoizedStatePrunes > 0)
  end)

  Harness.test("goal search returns a verified incumbent when its diagnostic limit is reached", function()
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {
        [20] = { active = true }, [21] = { active = true },
        [22] = { active = true }, [23] = { active = true },
      },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [20] = true, [21] = true, [22] = true, [23] = true },
      bags = { [20] = 1, [21] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {
      {
        kind = "turnin",
        questID = 20,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 1, y = 0 },
      },
      {
        kind = "turnin",
        questID = 21,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 2, y = 0 },
      },
    }
    local plan = {
      goals = {
        { id = 1, type = Goals.TYPE_QUEST, target = 20 },
        { id = 2, type = Goals.TYPE_QUEST, target = 21 },
      },
    }
    local travelTime = function(from, to) return math.abs(to.x - from.x) end
    local searched, info, searchError =
      Planner.SearchRoute(route, plan, state, { c = 0, x = 0, y = 0 },
        travelTime, { maxExpansions = 1, captureSearchTree = true })

    Harness.assertNil(searched)
    Harness.assertEqual("limit", info.status)
    Harness.assertEqual(1, info.expandedStates)
    Harness.assertEqual("maxExpansions", info.terminationReason)
    Harness.assertEqual(1, info.activeBranch.depth)
    Harness.assertEqual(1, #info.activeBranch.actions)
    Harness.assertEqual(20, info.activeBranch.actions[1].stop.questID)
    Harness.assertTrue(#info.activeBranch.choiceCursor.remainingCandidates > 0)
    Harness.assertEqual("maxExpansions", info.searchTree[1].interruptionReason)
    Harness.assertFalse(info.exact)
    Harness.assertEqual(0, info.activeStates)
    Harness.assertStringContains(searchError, "diagnostic limit")

    local _, seededInfo = Planner.SearchRoute(route, plan, state,
      { c = 0, x = 0, y = 0 }, travelTime, {
        requireAllTasks = true,
        searchAlgorithm = "aStar",
        seedWithGreedy = true,
        maxExpansions = 3,
        seedMaxExpansions = 1,
      })
    Harness.assertEqual(1, seededInfo.seedExpandedStates)
    Harness.assertEqual(3, seededInfo.maxExpansions)
    Harness.assertEqual(seededInfo.expandedStates + 1,
      seededInfo.totalExpandedStates)
    Harness.assertTrue(seededInfo.totalExpandedStates <= 3,
      "greedy seeding exceeded the total expansion budget")

    local incumbentRoute = {
      {
        kind = "turnin",
        questID = 20,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 10, y = 0 },
      },
      {
        kind = "turnin",
        questID = 21,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = -10, y = 0 },
      },
      {
        kind = "turnin",
        questID = 22,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 11, y = 0 },
      },
      {
        kind = "turnin",
        questID = 23,
        handInOnly = true,
        objectiveFree = true,
        point = { c = 0, x = 12, y = 0 },
      },
    }
    local incumbentPlan = {
      goals = {
        { id = 1, type = Goals.TYPE_QUEST, target = 20 },
        { id = 2, type = Goals.TYPE_QUEST, target = 21 },
      },
    }
    local publishedRoute, publishedInfo
    local incumbent, incumbentInfo, incumbentError =
      Planner.SearchRoute(incumbentRoute, incumbentPlan, state,
        { c = 0, x = 0, y = 0 },
        travelTime, {
          maxExpansions = 8,
          onSolution = function(candidate, candidateInfo)
            publishedRoute, publishedInfo = candidate, candidateInfo
          end,
        })

    Harness.assertNotNil(incumbent, incumbentError)
    Harness.assertEqual("bestFound", incumbentInfo.status)
    Harness.assertFalse(incumbentInfo.exact)
    local verifiedState, _, _, replayError =
      Planner.ReplayRoutePrefix(incumbent, state, nil, #incumbent)
    Harness.assertNotNil(verifiedState, replayError)
    Harness.assertTrue(Goals.EvaluatePlan(incumbentPlan, verifiedState).complete)
    Harness.assertEqual(incumbent, publishedRoute)
    Harness.assertEqual("bestFound", publishedInfo.status)
    Harness.assertFalse(publishedInfo.exact)

    local stoppedBeforeSolution, stoppedInfo, stoppedError =
      Planner.SearchRoute(incumbentRoute, incumbentPlan, state,
        { c = 0, x = 0, y = 0 }, travelTime, {
          shouldCancel = function() return true end,
          captureSearchTree = true,
        })
    Harness.assertNil(stoppedBeforeSolution, stoppedError)
    Harness.assertEqual("cancelled", stoppedInfo.status)
    Harness.assertEqual("cancelled", stoppedInfo.terminationReason)
    Harness.assertEqual(0, stoppedInfo.activeBranch.depth)
    Harness.assertTrue(stoppedInfo.cancelled)
    Harness.assertEqual(0, stoppedInfo.expandedStates)

    local cooperativeCancel = false
    local cooperativeRoute, cooperativeInfo, cooperativeError =
      Planner.SearchRoute(incumbentRoute, incumbentPlan, state,
        { c = 0, x = 0, y = 0 }, travelTime, {
          onSearchWork = function() cooperativeCancel = true end,
          shouldCancel = function() return cooperativeCancel end,
        })
    Harness.assertNil(cooperativeRoute, cooperativeError)
    Harness.assertEqual("cancelled", cooperativeInfo.status)
    Harness.assertTrue(cooperativeInfo.cancelled)

    local cancelRequested = false
    local cancelledRoute, cancelledInfo, cancelError =
      Planner.SearchRoute(incumbentRoute, incumbentPlan, state,
        { c = 0, x = 0, y = 0 }, travelTime, {
          onSolution = function() cancelRequested = true end,
          shouldCancel = function() return cancelRequested end,
        })
    Harness.assertNotNil(cancelledRoute, cancelError)
    Harness.assertEqual("bestFound", cancelledInfo.status)
    Harness.assertTrue(cancelledInfo.cancelled)
    Harness.assertFalse(cancelledInfo.exact)

    local memoized, memoizedInfo, memoizedError =
      Planner.SearchRoute(route, plan, state, { c = 0, x = 0, y = 0 },
        travelTime, { maxMemoizedStates = 1 })
    Harness.assertNotNil(memoized, memoizedError)
    Harness.assertEqual("optimalWithinCandidates", memoizedInfo.status)
    Harness.assertTrue(memoizedInfo.exact)
    Harness.assertTrue(memoizedInfo.memoizationResets > 0)
  end)

  Harness.test("goal candidate filtering retains task dependencies only", function()
    local pickup = {
      kind = "availableQuest", questID = 1, routeKey = "quest-accept:1",
    }
    local handIn = {
      kind = "turnin", questID = 1, routeKey = "quest-turnin:1",
      requiredStopKeys = { "quest-accept:1" },
    }
    local unrelated = { kind = "flightPath", routeKey = "flight:2" }
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 1 } },
    }

    local filtered = Planner.FilterStops({ pickup, handIn, unrelated }, plan, {
      level = 20,
      completedQuests = {},
    })

    Harness.assertEqual(2, #filtered)
    Harness.assertEqual(pickup, filtered[1])
    Harness.assertEqual(handIn, filtered[2])
  end)

  Harness.test("target candidate filtering applies the minimum quest XP rate", function()
    local filtered = Planner.FilterStops({
      {
        kind = "availableQuest",
        questID = 93429,
        questLevel = 35,
        questXPBase = 0,
      },
      {
        kind = "availableQuest",
        questID = 95000,
        questLevel = 49,
        questXPBase = 1000,
      },
    }, {
      constraints = { minimumQuestXPPercent = 100 },
    }, { level = 49, completedQuests = {} })

    Harness.assertEqual(1, #filtered)
    Harness.assertEqual(95000, filtered[1].questID)

    local questLogTask = {
      kind = "objective",
      questID = 95001,
      questLevel = 35,
      questXPLevel = 35,
    }
    local questLogState = {
      level = 49,
      completedQuests = {},
      activeQuests = { [95001] = true },
    }
    local availableOnly = Planner.FilterStops({ questLogTask }, {
      constraints = { minimumQuestXPPercent = 100 },
    }, questLogState)
    Harness.assertEqual(1, #availableOnly,
      "accepted quests bypass the XP filter unless the checkbox is enabled")
    local alsoQuestLog = Planner.FilterStops({ questLogTask }, {
      constraints = {
        minimumQuestXPPercent = 100,
        applyQuestFiltersToQuestLog = true,
      },
    }, questLogState)
    Harness.assertEqual(0, #alsoQuestLog)
  end)

  Harness.test("level goal filtering keeps every hand-in's collect objective", function()
    local stops = {}
    for questID = 1, 300 do
      stops[#stops + 1] = {
        kind = "objective",
        questID = questID,
        routeKey = "quest-objective:" .. questID,
      }
      stops[#stops + 1] = {
        kind = "turnin",
        questID = questID,
        routeKey = "quest-turnin:" .. questID,
        requiredStopKeys = { "quest-objective:" .. questID },
      }
    end

    local filtered = Planner.FilterStops(stops, {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 10 } },
    }, { level = 1, completedQuests = {} })

    Harness.assertEqual(#stops, #filtered)
  end)

  Harness.test("candidate preview recognizes a quest already accepted in the selected state", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      position = { mapID = 1, x = 0.1, y = 0.1 },
      simulationReady = true,
      activeQuests = { [1] = true },
      questObjectives = {
        [1] = {
          [1] = { current = 0, required = 1, complete = false },
        },
      },
    })
    local route = {
      {
        kind = "availableQuest",
        questID = 1,
        questLevel = 1,
        routeKey = "quest:1:accept",
        noLocation = true,
      },
      {
        kind = "objective",
        questID = 1,
        questLevel = 1,
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 1,
        routeKey = "quest:1:objective",
        requiredStopKeys = { "quest:1:accept" },
        point = { c = 0, x = 0.2, y = 0.2 },
      },
      {
        kind = "turnin",
        questID = 1,
        questLevel = 1,
        routeKey = "quest:1:turnin",
        requiredStopKeys = { "quest:1:objective" },
        point = { c = 0, x = 0.3, y = 0.3 },
      },
    }
    local previousGeometry = ToDo.WorldGeometry
    ToDo.WorldGeometry = {
      Distance = function() error("Candidate preview must not build all-task travel bounds.") end,
    }
    local ok, routeOrError, info, previewError = pcall(Planner.SearchRoute, route,
      Goals.NormalizePlan({
        goals = { { id = 1, type = Goals.TYPE_QUEST, target = 1 } },
      }), state, { c = 0, x = 0.1, y = 0.1 }, function(from, to)
        return math.abs(to.x - from.x)
      end, {
        candidatePreview = true,
        candidatePreviewPrefix = {},
        distanceSpeedCeiling = 7,
      })
    ToDo.WorldGeometry = previousGeometry

    Harness.assertTrue(ok, routeOrError)
    Harness.assertNil(previewError)
    Harness.assertEqual("candidatePreview", info.status)
    Harness.assertEqual(1, #info.candidatePreview.candidates)
    Harness.assertEqual("quest:1:objective",
      info.candidatePreview.candidates[1].routeKey)
  end)

  Harness.test("quest goal filtering keeps active and Questie prerequisite tasks", function()
    local activePrerequisite = { kind = "turnin", questID = 10 }
    local prerequisiteStarter = {
      kind = "availableQuest",
      questID = 11,
      routeKey = "quest-accept:11",
    }
    local prerequisiteObjective = {
      kind = "objective",
      questID = 11,
      futureQuestStage = true,
      plannedForAvailableQuestID = 11,
      requiredStopKeys = { "quest-accept:11" },
    }
    local targetTask = { kind = "turnin", questID = 20 }
    local unrelated = { kind = "turnin", questID = 30 }
    local filtered = Planner.FilterStops({
      activePrerequisite,
      prerequisiteStarter,
      prerequisiteObjective,
      targetTask,
      unrelated,
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 20 } },
    }, {
      level = 20,
      activeQuests = { [10] = { active = true } },
      completedQuests = { [20] = false },
    }, {
      [10] = true,
      [11] = true,
      [20] = true,
    })

    Harness.assertEqual(4, #filtered)
    Harness.assertEqual(activePrerequisite, filtered[1])
    Harness.assertEqual(prerequisiteStarter, filtered[2])
    Harness.assertEqual(prerequisiteObjective, filtered[3])
    Harness.assertEqual(targetTask, filtered[4])
  end)

  Harness.test("goal route trimming stops at the first fulfilled goal", function()
    local plan = {
      goals = {
        { id = 1, type = Goals.TYPE_QUEST, target = 100 },
        { id = 2, type = Goals.TYPE_QUEST, target = 101 },
      },
    }
    local first = {
      kind = "turnin", questID = 100, handInOnly = true,
      estimatedTravelSeconds = 60,
      estimatedTaskSeconds = 0,
    }
    local second = {
      kind = "turnin", questID = 101, handInOnly = true,
      estimatedTravelSeconds = 120,
      estimatedTaskSeconds = 0,
    }
    local extra = {
      kind = "turnin", questID = 102, handInOnly = true,
      estimatedTravelSeconds = 120,
      estimatedTaskSeconds = 0,
    }
    local original = { first, second, extra, estimatedTotalSeconds = 300 }

    local trimmed, result = Planner.TrimRoute(original, plan, {
      completedQuests = {},
    })

    Harness.assertEqual(2, #trimmed)
    Harness.assertEqual(180, trimmed.estimatedTotalSeconds)
    Harness.assertTrue(result.complete)
  end)

  Harness.test("level goal route trimming projects XP before retaining later tasks", function()
    local xpState = ToDo.QuestXPProjection.CreateState(30, 47000, 47400, 60)
    local turnIn = {
      kind = "turnin",
      questID = 42,
      questXPBase = 1000,
      questXPLevel = 30,
      points = { { c = 0, x = 1, y = 0 } },
      estimatedTravelSeconds = 60,
      estimatedTaskSeconds = 0,
    }
    local extra = {
      kind = "objective",
      objectiveTaskType = "kill",
      points = { { c = 0, x = 2, y = 0 } },
      estimatedTravelSeconds = 60,
      estimatedTaskSeconds = 60,
    }
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 31 } },
    }

    local trimmed, result = Planner.TrimRoute({ turnIn, extra }, plan, {
      level = 30,
      completedQuests = {},
    }, xpState)

    Harness.assertEqual(1, #trimmed)
    Harness.assertTrue(result.complete)
    local _, finalXPState = ToDo.QuestXPProjection.ProjectRoute(trimmed, xpState)
    Harness.assertEqual(31, finalXPState.level)
    Harness.assertEqual(60, trimmed.estimatedTravelSeconds)
    Harness.assertEqual(60, trimmed.estimatedTotalSeconds)
  end)

  Harness.test("all goals use shortest estimated-time ordering", function()
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 50 } },
    }
    Harness.assertEqual("travelTime",
      Planner.RecommendedRouteObjective(plan, "travelTime"))
  end)

  Harness.test("all-task search tries the prepared route order first", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
    })
    state.simulationReady = true
    local route = {
      {
        kind = "availableQuest",
        questID = 101,
        questLevel = 1,
        routeKey = "quest-accept:101",
        noLocation = true,
        estimatedTaskSeconds = 20,
      },
      {
        kind = "availableQuest",
        questID = 102,
        questLevel = 1,
        routeKey = "quest-accept:102",
        noLocation = true,
        estimatedTaskSeconds = 0,
      },
    }
    local firstSolution
    local searched, info, searchError = Planner.SearchRoute(route,
      Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function() return 0 end, {
        requireAllTasks = true,
        searchOrder = "input",
        onSolution = function(candidate)
          if not firstSolution then firstSolution = candidate end
        end,
      })

    Harness.assertNotNil(searched, searchError)
    Harness.assertTrue(info.exact)
    Harness.assertNotNil(firstSolution)
    Harness.assertEqual(route[1].routeKey, firstSolution[1].routeKey)
    Harness.assertEqual(20, info.estimatedSeconds)
  end)

  Harness.test("all-task progress advances once per completed root branch", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
    })
    state.simulationReady = true
    local route = {}
    for index = 1, 5 do
      route[index] = {
        kind = "availableQuest",
        questID = 100 + index,
        questLevel = 1,
        routeKey = "quest-accept:" .. tostring(100 + index),
        noLocation = true,
        estimatedTaskSeconds = 1,
      }
    end
    local progress = {}
    local lastCompletedBranches = 0
    local searched, info, searchError = Planner.SearchRoute(route,
      Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function() return 0 end, {
        requireAllTasks = true,
        onProgress = function(_, metrics)
          if metrics.rootBranchesCompleted > lastCompletedBranches then
            progress[#progress + 1] = {
              completed = metrics.rootBranchesCompleted,
              total = metrics.rootBranchCount,
            }
            lastCompletedBranches = metrics.rootBranchesCompleted
          end
        end,
      })

    Harness.assertNotNil(searched, searchError)
    Harness.assertTrue(info.exact)
    Harness.assertEqual(5, #progress)
    for index, update in ipairs(progress) do
      Harness.assertEqual(index, update.completed)
      Harness.assertEqual(5, update.total)
    end
  end)

  Harness.test("all-task search does not require tasks discovered during planning", function()
    local state = PlayerState.FromSnapshot({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {
        [10] = { active = true, complete = true },
        [11] = { active = true, complete = true },
      },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [10] = true, [11] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    local route = {
      {
        kind = "turnin",
        questID = 10,
        questLevel = 20,
        routeKey = "quest-turnin:10",
        point = { c = 0, x = 1, y = 0 },
      },
      {
        kind = "turnin",
        questID = 11,
        questLevel = 20,
        routeKey = "quest-turnin:11",
        point = { c = 0, x = 2, y = 0 },
      },
    }
    local searched, info, searchError = Planner.SearchRoute(route,
      Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(from.x - to.x) end, {
        requireAllTasks = true,
        initialAvailability = { available = { [20] = false } },
        discoverStops = function(projectedState, previousAvailability)
          local unlocked = projectedState.completedQuests[10] == true
          local available = { [20] = unlocked or previousAvailability.available[20] }
          if not unlocked or previousAvailability.available[20] then
            return {}, { available = available }
          end
          return {
            {
              kind = "availableQuest",
              questID = 20,
              questLevel = 20,
              routeKey = "quest-accept:20",
              goalAvailabilityQuestID = 20,
              point = { c = 0, x = 3, y = 0 },
            },
          }, { available = available }
        end,
      })

    Harness.assertNotNil(searched, searchError)
    Harness.assertTrue(info.exact)
    Harness.assertEqual(2, #searched)
    Harness.assertEqual("quest-turnin:10", searched[1].routeKey)
    Harness.assertEqual("quest-turnin:11", searched[2].routeKey)
  end)

  Harness.test("all-task search adds a safe remaining-travel lower bound", function()
    local function search(distanceSpeedCeiling, hearthstoneAvailable,
        fastestCrossContinentTransitSeconds)
      local state = PlayerState.FromSnapshot({
        level = 20,
        faction = "Alliance",
        mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
        worldPosition = { c = 0, x = 0, y = 0 },
        quests = {
          [10] = { active = true, complete = true },
          [11] = { active = true, complete = true },
          [12] = { active = true, complete = true },
        },
        completedQuests = {},
        questObjectives = {},
        questReadyToTurnIn = { [10] = true, [11] = true, [12] = true },
        bags = {},
        bank = {},
        knownFlightPaths = {},
        flightPathStatuses = {},
      }, { level = 20, completedQuests = {} })
      local route = {
        {
          kind = "turnin",
          questID = 12,
          questLevel = 20,
          routeKey = "quest-turnin:12",
          point = { c = 0, x = 1000, y = 0 },
          estimatedTaskSeconds = 10,
        },
        {
          kind = "turnin",
          questID = 10,
          questLevel = 20,
          routeKey = "quest-turnin:10",
          point = { c = 0, x = 100, y = 0 },
          estimatedTaskSeconds = 20,
        },
        {
          kind = "turnin",
          questID = 11,
          questLevel = 20,
          routeKey = "quest-turnin:11",
          point = { c = 0, x = 200, y = 0 },
          estimatedTaskSeconds = 30,
        },
      }
      return Planner.SearchRoute(route, Goals.NormalizePlan(), state,
        { c = 0, x = 0, y = 0 },
        function(from, to) return math.abs(from.x - to.x) end, {
          requireAllTasks = true,
          distanceSpeedCeiling = distanceSpeedCeiling,
          hearthstoneAvailable = hearthstoneAvailable == true,
          hearthstoneDestination = hearthstoneAvailable
            and { c = 0, x = 0, y = 0 } or nil,
          fastestCrossContinentTransitSeconds =
            fastestCrossContinentTransitSeconds,
          captureSearchTree = true,
        })
    end

    local withoutBound, withoutInfo, withoutError = search(nil)
    local withBound, withInfo, withError = search(1)
    local withoutHearthstoneBound, withoutHearthstoneInfo, withoutHSerr =
      search(nil, true)
    local withHearthstone, hearthstoneInfo, hearthstoneError = search(1, true)
    local withTransitBound, transitInfo, transitError = search(1, false, 120)
    Harness.assertNotNil(withoutBound, withoutError)
    Harness.assertNotNil(withBound, withError)
    Harness.assertNotNil(withoutHearthstoneBound, withoutHSerr)
    Harness.assertNotNil(withHearthstone, hearthstoneError)
    Harness.assertNotNil(withTransitBound, transitError)
    Harness.assertTrue(withoutInfo.exact)
    Harness.assertTrue(withInfo.exact)
    Harness.assertTrue(hearthstoneInfo.exact)
    Harness.assertTrue(transitInfo.exact)
    Harness.assertEqual(withoutInfo.estimatedSeconds, withInfo.estimatedSeconds)
    Harness.assertEqual(withoutHearthstoneInfo.estimatedSeconds,
      hearthstoneInfo.estimatedSeconds)
    Harness.assertEqual(withoutInfo.estimatedSeconds,
      transitInfo.estimatedSeconds)
    Harness.assertTrue(withInfo.expandedStates < withoutInfo.expandedStates,
      "the travel lower bound should prune branches that cannot beat the incumbent")
    Harness.assertTrue(withInfo.lowerBoundPrunes > 0)
    local withoutBoundRoot = withoutInfo.searchTree[1]
    local withBoundRoot = withInfo.searchTree[1]
    local hearthstoneRoot = hearthstoneInfo.searchTree[1]
    local transitRoot = transitInfo.searchTree[1]
    Harness.assertEqual(60, withoutBoundRoot.remainingTaskSeconds)
    Harness.assertEqual(0, withoutBoundRoot.remainingTravelSeconds)
    Harness.assertEqual(60, withoutBoundRoot.lowerBoundSeconds)
    Harness.assertEqual(60, withBoundRoot.remainingTaskSeconds)
    Harness.assertEqual(1000, withBoundRoot.remainingTravelSeconds)
    Harness.assertEqual(1060, withBoundRoot.lowerBoundSeconds)
    Harness.assertEqual(1000, hearthstoneRoot.remainingTravelSeconds)
    Harness.assertEqual(1060, hearthstoneRoot.lowerBoundSeconds)
    Harness.assertEqual(440, transitRoot.remainingTravelSeconds)
    Harness.assertEqual(500, transitRoot.lowerBoundSeconds)
    for _, info in ipairs({ withoutInfo, withInfo, hearthstoneInfo, transitInfo }) do
      for _, entry in ipairs(info.searchTree) do
        if entry.remainingTaskSeconds ~= nil
          and entry.remainingTravelSeconds ~= nil then
          Harness.assertEqual(entry.costSeconds + entry.remainingTaskSeconds
              + entry.remainingTravelSeconds,
            entry.lowerBoundSeconds)
        end
      end
    end
  end)

  Harness.test("all-task travel bounds yield during large location comparisons", function()
    local route, active, ready = {}, {}, {}
    for id = 1, 8 do
      local points = {}
      for point = 1, 25 do points[point] = { c = 0, x = id * 100 + point, y = point } end
      route[id] = { kind = "turnin", questID = id, questLevel = 20,
        routeKey = "quest-turnin:" .. id, points = points, estimatedTaskSeconds = 1 }
      active[id], ready[id] = true, true
    end
    local state = ToDo.ActionState.Create({
      level = 20, simulationReady = true, activeQuests = active, questReadyToTurnIn = ready,
    })
    local originalDistance = ToDo.WorldGeometry.Distance
    local calls, checkpointCalls, maximum, yields = 0, 0, 0, 0
    ToDo.WorldGeometry.Distance = function(...)
      calls = calls + 1
      return originalDistance(...)
    end
    local worker = coroutine.create(function()
      return Planner.SearchRoute(route, Goals.NormalizePlan(), state,
        { c = 0, x = 0, y = 0 }, function() return 1 end, {
          requireAllTasks = true, distanceSpeedCeiling = 1,
          captureSearchTree = true, maxExpansions = 1,
          onSearchWork = function()
            maximum = math.max(maximum, calls - checkpointCalls)
            checkpointCalls = calls
            return false, true
          end,
          onSearchYield = function()
            yields = yields + 1
            coroutine.yield()
          end,
        })
    end)
    local ok, result
    repeat
      ok, result = coroutine.resume(worker)
    until not ok or coroutine.status(worker) == "dead"
    maximum = math.max(maximum, calls - checkpointCalls)
    ToDo.WorldGeometry.Distance = originalDistance
    Harness.assertTrue(ok, tostring(result))
    Harness.assertTrue(calls > 1000, "the route exercises multi-location lower bounds")
    Harness.assertTrue(maximum <= 128,
      "distance comparisons between cooperative checkpoints: " .. maximum)
    Harness.assertTrue(yields > 0, "search should yield at safe checkpoints")
  end)

  Harness.test("all-task search proves a route without repeatedly spending the hearthstone", function()
    local origin = { c = 0, x = 0, y = 0 }
    local state = ToDo.ActionState.Create({ level = 20, faction = "Alliance" })
    state.simulationReady = true
    local tasks = {}
    for index = 1, 8 do
      tasks[index] = {
        kind = "flightPath",
        routeKey = "flight:" .. index,
        flightPathID = 500 + index,
        point = { c = 0, x = index * 100, y = 0 },
      }
    end
    local function search(homeX, maxExpansions)
      return Planner.SearchRoute(tasks, Goals.NormalizePlan(), state, origin,
        function(from, to) return math.abs(from.x - to.x) end, {
          requireAllTasks = true,
          distanceSpeedCeiling = 1,
          hearthstoneAvailable = true,
          hearthstoneDestination = { c = 0, x = homeX, y = 0 },
          maxExpansions = maxExpansions,
        })
    end

    -- If home is behind every stop, no teleport can beat the direct path.
    local route, info, searchError = search(-100, 25)
    Harness.assertNotNil(route, searchError)
    Harness.assertEqual(800, info.estimatedSeconds)
    Harness.assertTrue(info.exact, "proof did not finish in " .. info.expandedStates .. " states")
    Harness.assertFalse(info.hearthstoneUsed)

    -- When home is at the far end, the useful route walks partway, then
    -- teleports and visits the other stops in reverse.
    route, info, searchError = search(800)
    Harness.assertNotNil(route, searchError)
    Harness.assertEqual(710, info.estimatedSeconds)
    Harness.assertTrue(info.hearthstoneUsed)
    Harness.assertTrue(info.exact)
  end)

  Harness.test("nearby task stops remain individual planner actions", function()
    local quests = { 201, 202, 203 }
    local completed = {}
    for _, questID in ipairs(quests) do completed[questID] = false end
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = completed,
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = completed })
    -- The objectives are spatially close, but proximity does not combine them.
    local objectiveX = { [201] = 120, [202] = 125, [203] = 900 }
    local route = {}
    for offset, questID in ipairs(quests) do
      route[#route + 1] = {
        kind = "availableQuest", questID = questID, questLevel = 10,
        routeKey = "quest-accept:" .. questID,
        point = { c = 0, x = offset, y = 0 },
      }
      route[#route + 1] = {
        kind = "objective", questID = questID, questLevel = 10,
        questObjectiveIndex = 1, objectiveCurrent = 0, objectiveRequired = 1,
        routeKey = "quest-objective:" .. questID .. ":1",
        requiredStopKeys = { "quest-accept:" .. questID },
        point = { c = 0, x = objectiveX[questID], y = 0 },
      }
      route[#route + 1] = {
        kind = "turnin", questID = questID, questLevel = 10,
        routeKey = "quest-turnin:" .. questID,
        requiredStopKeys = { "quest-objective:" .. questID .. ":1" },
        point = { c = 0, x = offset + 3, y = 0 },
      }
    end
    local plan = Goals.NormalizePlan()
    local function search(maxDepth, reuseDFSNodeFrames, legacyGrouping)
      local options = {
        requireAllTasks = true,
        maxDepth = maxDepth,
        reuseDFSNodeFrames = reuseDFSNodeFrames,
      }
      if legacyGrouping then
        options.taskGrouping = "replace"
        options.areaSweepYards = 1000
      end
      return Planner.SearchRoute(route, plan, state, { c = 0, x = 0, y = 0 },
        function(from, to) return math.abs(to.x - from.x) end, options)
    end

    local partial, partialInfo, partialError = search(1, false, true)
    Harness.assertNotNil(partial, partialError)
    Harness.assertEqual(1, #partial,
      "legacy grouping options must not combine nearby tasks")
    Harness.assertTrue(partialInfo.depthLimitReached)
    Harness.assertNil(partialInfo.taskGrouping)
    Harness.assertNil(partialInfo.groupedCandidateSkips)

    local searched, info, searchError = search(9)
    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(9, #searched)
    Harness.assertTrue(searched.goalSearch.partial ~= true)
    local keys = {}
    for index, stop in ipairs(searched) do keys[index] = stop.routeKey end
    local pooledRoute, pooledInfo, pooledError = search(9, true)
    Harness.assertNotNil(pooledRoute, pooledError)
    Harness.assertEqual(info.bestEstimatedSeconds,
      pooledInfo.bestEstimatedSeconds)
    Harness.assertTrue(pooledInfo.dfsNodeFrameCount > 0)
    for index, stop in ipairs(pooledRoute) do
      Harness.assertEqual(keys[index], stop.routeKey)
    end
  end)

  Harness.test("a full quest log defers pickups until hand-ins free a slot", function()
    local held, ready, completed = {}, {}, { [101] = false, [102] = false }
    -- With a 3-quest log, quests 1-2 are ready hand-ins on the route; quest 3
    -- is held without a route task but still fills a slot.
    for questID = 1, 3 do
      held[questID] = { title = "Held " .. questID }
      ready[questID] = true
      completed[questID] = false
    end
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = held,
      completedQuests = completed,
      questObjectives = {},
      questReadyToTurnIn = ready,
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = completed })
    local route = {}
    for _, questID in ipairs({ 101, 102 }) do
      route[#route + 1] = {
        kind = "availableQuest", questID = questID, questLevel = 10,
        routeKey = "quest-accept:" .. questID,
        point = { c = 0, x = questID - 100, y = 0 },
      }
    end
    for questID = 1, 2 do
      route[#route + 1] = {
        kind = "turnin", questID = questID, questLevel = 10,
        routeKey = "quest-turnin:" .. questID,
        point = { c = 0, x = 500, y = 0 },
      }
    end
    local logSize = ToDo.ActionState.MAX_QUEST_LOG_SIZE
    ToDo.ActionState.MAX_QUEST_LOG_SIZE = 3
    local ok, searched, _, searchError = pcall(Planner.SearchRoute, route,
      Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end,
      { requireAllTasks = true })
    ToDo.ActionState.MAX_QUEST_LOG_SIZE = logSize
    Harness.assertTrue(ok, searched)
    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(4, #searched)
    Harness.assertEqual("turnin", searched[1].kind,
      "the nearby pickup waits for a hand-in to free a slot")
    Harness.assertEqual("availableQuest", searched[#searched].kind)
  end)

  Harness.test("a pickup that would trap the quest log waits for one that can be handed in", function()
    local state = ToDo.ActionState.Create({
      level = 10, faction = "Alliance", simulationReady = true,
      activeQuests = { [1] = true, [2] = true }, completedQuests = {},
    })
    local route = {
      { kind = "availableQuest", questID = 101, objectiveFree = true,
        routeKey = "accept:101", point = { c = 0, x = 1, y = 0 } },
      { kind = "availableQuest", questID = 102, objectiveFree = true,
        routeKey = "accept:102", point = { c = 0, x = 2, y = 0 } },
      { kind = "turnin", questID = 102, routeKey = "turnin:102",
        requiredStopKeys = { "accept:102" }, point = { c = 0, x = 3, y = 0 } },
    }
    local logSize = ToDo.ActionState.MAX_QUEST_LOG_SIZE
    ToDo.ActionState.MAX_QUEST_LOG_SIZE = 3
    local ok, searched, info, searchError = pcall(Planner.SearchRoute, route,
      Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end,
      { requireAllTasks = true })
    ToDo.ActionState.MAX_QUEST_LOG_SIZE = logSize
    Harness.assertTrue(ok, searched)
    Harness.assertNotNil(searched, searchError)
    local keys = {}
    for _, stop in ipairs(searched) do keys[#keys + 1] = stop.routeKey end
    Harness.assertEqual("accept:102,turnin:102,accept:101", table.concat(keys, ","),
      "the nearer pickup would hold the last slot that 102 needs")
    Harness.assertTrue(info.status ~= "deadEnd")
  end)

  Harness.test("a quest log held by quests without hand-ins is a dead-end error", function()
    local state = ToDo.ActionState.Create({
      level = 10, faction = "Alliance", simulationReady = true,
      activeQuests = { [1] = true, [2] = true, [3] = true }, completedQuests = {},
    })
    local route = {
      { kind = "availableQuest", questID = 102, objectiveFree = true,
        routeKey = "accept:102", point = { c = 0, x = 2, y = 0 } },
      { kind = "turnin", questID = 102, routeKey = "turnin:102",
        requiredStopKeys = { "accept:102" }, point = { c = 0, x = 3, y = 0 } },
    }
    local deadEnds = {}
    local logSize = ToDo.ActionState.MAX_QUEST_LOG_SIZE
    ToDo.ActionState.MAX_QUEST_LOG_SIZE = 3
    local ok, searched, info, searchError = pcall(Planner.SearchRoute, route,
      Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end,
      { requireAllTasks = true, onDeadEnd = function(event)
        deadEnds[#deadEnds + 1] = event
      end })
    ToDo.ActionState.MAX_QUEST_LOG_SIZE = logSize
    Harness.assertTrue(ok, searched)
    Harness.assertNil(searched)
    Harness.assertEqual("deadEnd", info.status)
    Harness.assertEqual(1, #deadEnds)
    Harness.assertEqual("accept:102", deadEnds[1].blockedTasks[1].routeKey)
    Harness.assertEqual("questLogFull", deadEnds[1].blockedTasks[1].reason)
    Harness.assertEqual("dependencyIncomplete", deadEnds[1].blockedTasks[2].reason,
      "tasks waiting on another remaining task follow the root causes")
    Harness.assertStringContains(searchError, "quest log is full (3 quests)")
  end)

  Harness.test("dead-end diagnostics retain each candidate's cost error", function()
    local state = ToDo.ActionState.Create({
      level = 10, faction = "Alliance", simulationReady = true,
    })
    local route = {
      {
        kind = "availableQuest",
        questID = 101,
        questTitle = "First stranded pickup",
        routeKey = "accept:101",
        point = { c = 0, x = 1, y = 0 },
        estimatedTaskSeconds = -1,
      },
      {
        kind = "availableQuest",
        questID = 102,
        questTitle = "Second stranded pickup",
        routeKey = "accept:102",
        point = { c = 0, x = 1, y = 0 },
        estimatedTaskSeconds = -1,
      },
    }
    local travelCalls = 0
    local function travel()
      travelCalls = travelCalls + 1
      return travelCalls <= #route and 0 or nil
    end
    local result, info = Planner.SearchRoute(route, { goals = {} }, state,
      { c = 0, x = 0, y = 0 }, travel,
      { requireAllTasks = true, searchOrder = "input" })

    Harness.assertNil(result)
    Harness.assertEqual("deadEnd", info.status)
    Harness.assertEqual(0, info.deadEnd.currentPoint.x)
    Harness.assertEqual(0, info.deadEnd.currentPoint.y)
    Harness.assertStringContains(
      info.deadEnd.blockedTasks[1].detail, "First stranded pickup")
    Harness.assertStringContains(
      info.deadEnd.blockedTasks[2].detail, "Second stranded pickup")
    Harness.assertNil(info.deadEnd.blockedTasks[2].detail:find(
      "First stranded pickup", 1, true))
  end)

  Harness.test("all-task nearest-action ordering improves the early incumbent", function()
    local state = PlayerState.FromSnapshot({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [101] = { active = true } },
      completedQuests = { [101] = false, [102] = false },
      questObjectives = {
        [101] = { [1] = { current = 0, required = 1, complete = false } },
      },
      questReadyToTurnIn = { [101] = false },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = { [101] = false, [102] = false } })
    local route = {
      {
        kind = "objective",
        questID = 101,
        questLevel = 10,
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 1,
        routeKey = "quest-objective:101:1",
        point = { c = 0, x = 10, y = 0 },
      },
      {
        kind = "availableQuest",
        questID = 102,
        questLevel = 12,
        routeKey = "quest-accept:102",
        point = { c = 0, x = 1, y = 0 },
      },
      {
        kind = "objective",
        questID = 102,
        questLevel = 12,
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 1,
        routeKey = "quest-objective:102:1",
        requiredStopKeys = { "quest-accept:102" },
        point = { c = 0, x = 11, y = 0 },
      },
      {
        kind = "turnin",
        questID = 101,
        questLevel = 10,
        routeKey = "quest-turnin:101",
        requiredStopKeys = { "quest-objective:101:1" },
        point = { c = 0, x = 100, y = 0 },
      },
      {
        kind = "turnin",
        questID = 102,
        questLevel = 12,
        routeKey = "quest-turnin:102",
        requiredStopKeys = { "quest-objective:102:1" },
        point = { c = 0, x = 12, y = 0 },
      },
    }
    local socket = require("socket")
    local plan = Goals.NormalizePlan()
    Harness.assertNil(plan.constraints)
    local function run(order, expansionLimit, captureTiming, algorithm,
        queueLimit)
      local solutions = {}
      local options = {
        requireAllTasks = true,
        maxExpansions = expansionLimit,
        searchOrder = order,
        searchAlgorithm = algorithm,
        maxQueuedStates = queueLimit,
      }
      if expansionLimit then
        options.onSolution = function(candidate, candidateInfo)
          solutions[#solutions + 1] = {
            expanded = candidateInfo.expandedStates,
            seconds = candidateInfo.bestEstimatedSeconds,
            hops = #candidate,
          }
        end
      end
      if captureTiming then options.searchTimingClock = socket.gettime end
      local result, info = Planner.SearchRoute(route, plan,
        state, { c = 0, x = 0, y = 0 },
        function(from, to) return math.abs(to.x - from.x) end, options)
      return result, info, solutions
    end
    local cutoffs = { 6, 10, 20, 40 }
    local report = {}
    local firstInput, firstInputInfo, firstInputSolutions =
      run("input", cutoffs[1])
    local firstNearest, firstNearestInfo, firstNearestSolutions =
      run(nil, cutoffs[1])
    Harness.assertNotNil(firstInput)
    Harness.assertNotNil(firstNearest)
    Harness.assertEqual(5, #firstInput)
    Harness.assertEqual(5, #firstNearest)
    Harness.assertEqual(206, firstInputInfo.bestEstimatedSeconds)
    Harness.assertEqual(100, firstNearestInfo.bestEstimatedSeconds)
    Harness.assertEqual(6, firstInputSolutions[1].expanded)
    Harness.assertEqual(6, firstNearestSolutions[1].expanded)
    report[#report + 1] = string.format(
      "X=6 input=%.0fs/%dhops first@%d nearest=%.0fs/%dhops first@%d",
      firstInputInfo.bestEstimatedSeconds, #firstInput,
      firstInputSolutions[1].expanded,
      firstNearestInfo.bestEstimatedSeconds, #firstNearest,
      firstNearestSolutions[1].expanded)

    for _, cutoff in ipairs({ 10, 20, 40 }) do
      local inputRoute, inputInfo, inputSolutions = run("input", cutoff)
      local nearestRoute, nearestInfo, nearestSolutions =
        run(nil, cutoff)
      local inputFirst = inputSolutions[1]
      local nearestFirst = nearestSolutions[1]
      report[#report + 1] = string.format(
        "X=%d input=%s first@%s nearest=%s first@%s",
        cutoff,
        inputRoute and string.format("%.0fs/%dhops",
          inputInfo.bestEstimatedSeconds, #inputRoute) or "none",
        inputFirst and string.format("%d/%dhops",
          inputFirst.expanded, inputFirst.hops) or "none",
        nearestRoute and string.format("%.0fs/%dhops",
          nearestInfo.bestEstimatedSeconds, #nearestRoute) or "none",
        nearestFirst and string.format("%d/%dhops",
          nearestFirst.expanded, nearestFirst.hops) or "none")
    end

    local inputRoute, inputInfo = run("input")
    local nearestRoute, nearestInfo = run(nil)
    Harness.assertNotNil(inputRoute)
    Harness.assertNotNil(nearestRoute)
    Harness.assertTrue(inputInfo.exact)
    Harness.assertTrue(nearestInfo.exact)
    Harness.assertEqual(inputInfo.estimatedSeconds, nearestInfo.estimatedSeconds)
    for _, algorithm in ipairs({ "aStar", "dijkstra" }) do
      local bestFirstRoute, bestFirstInfo = run(nil, nil, nil, algorithm)
      Harness.assertNotNil(bestFirstRoute)
      Harness.assertTrue(bestFirstInfo.exact,
        algorithm .. " did not prove the all-task route optimal")
      Harness.assertEqual(nearestInfo.estimatedSeconds,
        bestFirstInfo.estimatedSeconds)
      Harness.assertEqual(0, bestFirstInfo.queuedStates)
      Harness.assertTrue(bestFirstInfo.peakQueuedStates > 0)
    end
    local _, queueLimitedInfo = run(nil, nil, nil, "aStar", 1)
    Harness.assertEqual("limit", queueLimitedInfo.status)
    Harness.assertEqual("maxQueuedStates", queueLimitedInfo.terminationReason)
    Harness.assertEqual(1, queueLimitedInfo.peakQueuedStates)
    io.write("Search-order comparison: ", table.concat(report, " | "),
      string.format(
        " | exact=%.0fs/%.0fs expanded=%d/%d lowerBoundPrunes=%d/%d"
          .. " memoizedPrunes=%d/%d incumbentPrunes=%d/%d\n",
        inputInfo.estimatedSeconds, nearestInfo.estimatedSeconds,
        inputInfo.expandedStates, nearestInfo.expandedStates,
        inputInfo.lowerBoundPrunes, nearestInfo.lowerBoundPrunes,
        inputInfo.memoizedStatePrunes, nearestInfo.memoizedStatePrunes,
        inputInfo.incumbentBranchPrunes, nearestInfo.incumbentBranchPrunes))

    local trials = 100
    local timings = {
      input = { elapsed = 0, sort = 0, ranking = 0, navigation = 0 },
      nearest = { elapsed = 0, sort = 0, ranking = 0, navigation = 0 },
    }
    for _ = 1, 5 do
      run("input", nil, true)
      run(nil, nil, true)
    end
    local function addTiming(total, info)
      local timing = info.searchTiming
      Harness.assertNotNil(timing, "search timing was not reported")
      total.elapsed = total.elapsed + timing.elapsedSeconds
      total.sort = total.sort + timing.candidateSortSeconds
      total.ranking = total.ranking + timing.candidateRankingSeconds
      total.navigation = total.navigation + timing.searchNavigationSeconds
    end
    for trial = 1, trials do
      local _, inputMeasured
      local _, nearestMeasured
      if trial % 2 == 0 then
        _, nearestMeasured = run(nil, nil, true)
        _, inputMeasured = run("input", nil, true)
      else
        _, inputMeasured = run("input", nil, true)
        _, nearestMeasured = run(nil, nil, true)
      end
      addTiming(timings.input, inputMeasured)
      addTiming(timings.nearest, nearestMeasured)
    end
    local inputAverage = timings.input.elapsed * 1000 / trials
    local nearestAverage = timings.nearest.elapsed * 1000 / trials
    Harness.assertTrue(timings.nearest.sort + timings.nearest.ranking > 0,
      "nearest candidate-ordering time was not reported")
    io.write(string.format(
      "Wall-clock (%d warm trials): input=%.3fms; nearest=%.3fms; "
        .. "nearest/input=%.2fx\n",
      trials,
      inputAverage,
      nearestAverage,
      inputAverage > 0 and nearestAverage / inputAverage or 0))
  end)

  Harness.test("hotspot ordering defers a dense cluster for an isolated action", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
      activeQuests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
    })
    local route = {
      {
        kind = "availableQuest", questID = 701, questTitle = "Cluster one",
        quest = { id = 701, name = "Cluster one" },
        routeKey = "quest-accept:701", point = { c = 0, x = 10, y = 0 },
      },
      {
        kind = "availableQuest", questID = 702, questTitle = "Cluster two",
        quest = { id = 702, name = "Cluster two" },
        routeKey = "quest-accept:702", point = { c = 0, x = 11, y = 0 },
      },
      {
        kind = "availableQuest", questID = 703, questTitle = "Isolated",
        quest = { id = 703, name = "Isolated" },
        routeKey = "quest-accept:703", point = { c = 0, x = 100, y = 0 },
      },
    }
    local function preview(candidateOrder)
      local _, info, searchError = Planner.SearchRoute(route,
        Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
        function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true,
          candidatePreview = true,
          candidatePreviewPrefix = {},
          candidateOrder = candidateOrder,
          hotspotRadiusYards = 20,
          hotspotPenaltySeconds = 100,
        })
      Harness.assertNil(searchError)
      Harness.assertNotNil(info.candidatePreview)
      return info.candidatePreview.candidates
    end
    local nearest = preview("nearest")
    local hotspot = preview("hotspot")
    Harness.assertEqual("quest-accept:701", nearest[1].routeKey)
    Harness.assertEqual("quest-accept:703", hotspot[1].routeKey)
  end)

  Harness.test("same-map-first ordering biases candidates without suppressing remote work", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
      activeQuests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
    })
    local route = {
      {
        kind = "availableQuest", questID = 704, questTitle = "Local",
        quest = { id = 704, name = "Local" },
        routeKey = "quest-accept:704",
        point = { c = 0, x = 50, y = 0, zone = "map-a" },
      },
      {
        kind = "availableQuest", questID = 705, questTitle = "Remote",
        quest = { id = 705, name = "Remote" },
        routeKey = "quest-accept:705",
        point = { c = 0, x = 1, y = 0, zone = "map-b" },
      },
    }
    local function preview(candidateOrder)
      local _, info, searchError = Planner.SearchRoute(route,
        Goals.NormalizePlan(), state,
        { c = 0, x = 0, y = 0, zone = "map-a" },
        function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true,
          candidatePreview = true,
          candidatePreviewPrefix = {},
          candidateOrder = candidateOrder,
          sameMapPreferenceSeconds = 60,
        })
      Harness.assertNil(searchError)
      Harness.assertNotNil(info.candidatePreview)
      return info.candidatePreview.candidates
    end
    local nearest = preview("nearest")
    local sameMapFirst = preview("sameMapFirst")
    Harness.assertEqual("quest-accept:705", nearest[1].routeKey)
    Harness.assertEqual("quest-accept:704", sameMapFirst[1].routeKey)
    Harness.assertEqual(2, #sameMapFirst,
      "the preference must keep the remote candidate in the search")
  end)

  Harness.test("map-batch-first favors the region with more route work", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
      activeQuests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
    })
    local route = {
      {
        kind = "availableQuest", questID = 706, questTitle = "Local one",
        quest = { id = 706, name = "Local one" },
        routeKey = "quest-accept:706",
        point = { c = 0, x = 150, y = 0, zone = "map-a" },
      },
      {
        kind = "availableQuest", questID = 707, questTitle = "Local two",
        quest = { id = 707, name = "Local two" },
        routeKey = "quest-accept:707",
        point = { c = 0, x = 160, y = 0, zone = "map-a" },
      },
      {
        kind = "availableQuest", questID = 708, questTitle = "Remote",
        quest = { id = 708, name = "Remote" },
        routeKey = "quest-accept:708",
        point = { c = 0, x = 1, y = 0, zone = "map-b" },
      },
    }
    local function preview(candidateOrder)
      local _, info, searchError = Planner.SearchRoute(route,
        Goals.NormalizePlan(), state,
        { c = 0, x = 0, y = 0, zone = "map-a" },
        function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true,
          candidatePreview = true,
          candidatePreviewPrefix = {},
          candidateOrder = candidateOrder,
          mapBatchPreferenceSeconds = 1000,
        })
      Harness.assertNil(searchError)
      Harness.assertNotNil(info.candidatePreview)
      return info.candidatePreview.candidates
    end
    local nearest = preview("nearest")
    local mapBatchFirst = preview("mapBatchFirst")
    Harness.assertEqual("quest-accept:708", nearest[1].routeKey)
    Harness.assertEqual("quest-accept:706", mapBatchFirst[1].routeKey)
    Harness.assertEqual(3, #mapBatchFirst,
      "the preference must keep all regions eligible")
  end)

  Harness.test("task costs are repriced after a simulated level-up", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
      activeQuests = { [601] = true, [602] = true },
      questObjectives = {
        [601] = { [1] = { current = 0, required = 1, complete = false } },
        [602] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local xpState = ToDo.QuestXPProjection.CreateState(1, 350, 400, 60)
    local origin = { c = 0, x = 0, y = 0, zone = "origin" }
    local actionExpansions = {}
    local route, _, routeError = Planner.SearchRoute({
      {
        kind = "objective",
        routeKey = "quest:601:objective:1",
        questID = 601,
        questObjectiveIndex = 1,
        objectiveTaskType = "kill",
        objectiveCurrent = 0,
        objectiveCurrentKnown = true,
        objectiveRequired = 1,
        mobXPTargets = { { npcID = 6011, minLevel = 1, maxLevel = 1 } },
        point = { c = 0, x = 0, y = 0, zone = "zone-a" },
      },
      {
        kind = "objective",
        routeKey = "quest:602:objective:1",
        questID = 602,
        questObjectiveIndex = 1,
        objectiveTaskType = "kill",
        objectiveCurrent = 0,
        objectiveCurrentKnown = true,
        objectiveRequired = 1,
        mobXPTargets = { { npcID = 6021, minLevel = 1, maxLevel = 1 } },
        point = { c = 0, x = 10, y = 0, zone = "zone-b" },
      },
    }, Goals.NormalizePlan(), state, origin,
      function(from, to) return math.abs(to.x - from.x) end, {
        requireAllTasks = true,
        initialXPState = xpState,
        onActionExpansion = function(expansion)
          actionExpansions[#actionExpansions + 1] = expansion
        end,
      })

    Harness.assertNotNil(route, routeError)
    Harness.assertEqual("quest:601:objective:1", route[1].routeKey)
    Harness.assertEqual("quest:602:objective:1", route[2].routeKey)
    Harness.assertEqual(60, route[1].estimatedTaskSeconds)
    Harness.assertTrue(route[2].estimatedTaskSeconds < 60,
      "the second objective should be cheaper after the first level-up")
    Harness.assertEqual(30, route[2].estimatedTaskSeconds,
      "a level-1 mob takes half as long at level 2")
    local firstActionExpansion
    for _, expansion in ipairs(actionExpansions) do
      if expansion.routeKey == "quest:601:objective:1"
        and expansion.depth == 1 then
        firstActionExpansion = expansion
        break
      end
    end
    Harness.assertNotNil(firstActionExpansion)
    Harness.assertEqual("origin", firstActionExpansion.fromZone)
    Harness.assertEqual("zone-a", firstActionExpansion.toZone)
    Harness.assertNil(firstActionExpansion.predecessorRouteKey)
    Harness.assertTrue(firstActionExpansion.expandedStates > 0)
    Harness.assertEqual(1, state.level,
      "searching must not mutate the starting character level")
  end)

  Harness.test("experimental region gate batches eligible actions in the current region", function()
    local state = ToDo.ActionState.Create({
      level = 10, faction = "Alliance", simulationReady = true,
      activeQuests = { [611] = true, [612] = true },
      questObjectives = {
        [611] = { [1] = { current = 0, required = 1, complete = false } },
        [612] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local origin = { c = 0, x = 0, y = 0, zone = "zone-a" }
    local route = {
      {
        kind = "objective", routeKey = "quest:611:objective:1", questID = 611,
        questObjectiveIndex = 1, objectiveTaskType = "kill",
        objectiveCurrent = 0, objectiveCurrentKnown = true, objectiveRequired = 1,
        mobXPTargets = { { npcID = 6111, minLevel = 10, maxLevel = 10 } },
        point = { c = 0, x = 100, y = 0, zone = "zone-a" },
      },
      {
        kind = "objective", routeKey = "quest:612:objective:1", questID = 612,
        questObjectiveIndex = 1, objectiveTaskType = "kill",
        objectiveCurrent = 0, objectiveCurrentKnown = true, objectiveRequired = 1,
        mobXPTargets = { { npcID = 6121, minLevel = 10, maxLevel = 10 } },
        point = { c = 0, x = 1, y = 0, zone = "zone-b" },
      },
    }
    local function search(regionGateMode)
      return Planner.SearchRoute(route, Goals.NormalizePlan(), state, origin,
        function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true,
          regionGateMode = regionGateMode,
        })
    end

    local ordinary, ordinaryInfo, ordinaryError = search(nil)
    Harness.assertNotNil(ordinary, ordinaryError)
    local gated, gatedInfo, gatedError = search("stayWithinRegion")
    Harness.assertNotNil(gated, gatedError)
    Harness.assertEqual("quest:612:objective:1", ordinary[1].routeKey,
      "ordinary nearest-first search should choose the closer other-region task")
    Harness.assertEqual("quest:611:objective:1", gated[1].routeKey,
      "the gate should finish eligible work in the current region first")
    Harness.assertTrue(gatedInfo.bestEstimatedSeconds
      > ordinaryInfo.bestEstimatedSeconds)
    Harness.assertEqual(false, gatedInfo.exact,
      "a gated search must not claim proof over the unsearched cross-region branches")
    Harness.assertEqual("stayWithinRegion", gatedInfo.regionGateMode)
    Harness.assertTrue(gatedInfo.regionGateSkippedCandidates > 0)
  end)

  Harness.test("goal search prices item drops at the chosen mob source", function()
    local state = ToDo.ActionState.Create({
      level = 10, faction = "Alliance", simulationReady = true,
      activeQuests = { [601] = true },
      questObjectives = { [601] = { [1] = { current = 1, required = 3, complete = false } } },
    })
    local stop = {
      kind = "objective", routeKey = "drop-objective", questID = 601,
      questObjectiveIndex = 1, objectiveTaskType = "collect",
      objectiveCurrent = 1, objectiveCurrentKnown = true, objectiveRequired = 3,
      mobXPRequireTargetID = true,
      mobXPTargets = {
        { npcID = 6011, minLevel = 10, maxLevel = 10, dropRatePercent = 25 },
        { npcID = 6012, minLevel = 10, maxLevel = 10, dropRatePercent = 50 },
      },
      points = {
        { c = 0, x = 0, y = 0, dropNPCID = 6011, itemSourceCategory = "farming" },
        { c = 0, x = 100, y = 0, recordID = 6012, itemSourceCategory = "farming" },
        { c = 0, x = 200, y = 0, dropNPCID = 6013, itemSourceCategory = "farming" },
      },
    }
    local function routeFrom(x)
      local route, _, err = Planner.SearchRoute({ stop }, Goals.NormalizePlan(), state,
        { c = 0, x = x, y = 0 }, function(from, to) return math.abs(to.x - from.x) end, {
          requireAllTasks = true,
          closestStopPoint = function(task, from)
            local best
            for _, point in ipairs(task.points) do
              if not best or math.abs(point.x - from.x) < math.abs(best.x - from.x) then best = point end
            end
            return best
          end,
        })
      Harness.assertNotNil(route, err)
      return route[1]
    end
    Harness.assertEqual(480, routeFrom(0).estimatedTaskSeconds, "25% drop uses eight expected kills")
    Harness.assertEqual(240, routeFrom(100).estimatedTaskSeconds, "50% drop uses four expected kills")
    Harness.assertEqual(120, routeFrom(200).estimatedTaskSeconds, "unknown drop rate keeps existing fallback")
    stop.points[4] = { c = 0, x = 300, y = 0, itemSourceCategory = "vendor" }
    Harness.assertEqual(0, routeFrom(300).estimatedTaskSeconds, "vendor purchase stays instant")
    Harness.assertEqual(0, routeFrom(0).estimatedTaskSeconds,
      "the vendor wins when its travel time is less than farming time")

    stop.points[4] = nil
    local other = {
      kind = "objective", routeKey = "other-objective", questID = 602,
      questObjectiveIndex = 1, objectiveTaskType = "kill",
      objectiveCurrent = 0, objectiveCurrentKnown = true, objectiveRequired = 1,
      point = { c = 0, x = 100, y = 0 },
    }
    local bothState = ToDo.ActionState.Create({
      level = 10, faction = "Alliance", simulationReady = true,
      activeQuests = { [601] = true, [602] = true },
      questObjectives = {
        [601] = { [1] = { current = 1, required = 3, complete = false } },
        [602] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local route, _, err = Planner.SearchRoute({ stop, other }, Goals.NormalizePlan(), bothState,
      { c = 0, x = 0, y = 0 }, function(from, to) return math.abs(to.x - from.x) end, {
        requireAllTasks = true,
        closestStopPoint = function(task, from)
          local best
          for _, point in ipairs(task.points or {}) do
            if not best or math.abs(point.x - from.x) < math.abs(best.x - from.x) then best = point end
          end
          return best
        end,
      })
    Harness.assertNotNil(route, err)
    Harness.assertEqual("other-objective", route[1].routeKey)
    Harness.assertEqual("drop-objective", route[2].routeKey)
    Harness.assertEqual(240, route[2].estimatedTaskSeconds,
      "different search branches must price the source selected in that branch")
    Harness.assertEqual(400, route.estimatedTotalSeconds)
  end)

  Harness.test("level search projects mob XP for the point it travels to", function()
    -- Averaged over both targets one kill would level up; the nearest point
    -- only has the weaker mob, so the search must not count the level early.
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
      activeQuests = { [701] = true, [702] = true },
      questObjectives = {
        [701] = { [1] = { current = 0, required = 1, complete = false } },
        [702] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local function killStop(questID, targets, points)
      return {
        kind = "objective",
        routeKey = "quest:" .. questID .. ":objective:1",
        questID = questID,
        questObjectiveIndex = 1,
        objectiveTaskType = "kill",
        objectiveCurrent = 0,
        objectiveCurrentKnown = true,
        objectiveRequired = 1,
        mobXPTargets = targets,
        points = points,
      }
    end
    local route, _, routeError = Planner.SearchRoute({
      killStop(701, {
        { npcID = 7011, minLevel = 1, maxLevel = 1 },
        { npcID = 7012, minLevel = 5, maxLevel = 5 },
      }, {
        { c = 0, x = 0, y = 0, recordID = 7011 },
        { c = 0, x = 1000, y = 0, recordID = 7012 },
      }),
      killStop(702, { { npcID = 7021, minLevel = 1, maxLevel = 1 } },
        { { c = 0, x = 20, y = 0, recordID = 7021 } }),
    }, Goals.NormalizePlan({
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 2 } },
    }), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end, {
        initialXPState = ToDo.QuestXPProjection.CreateState(1, 340, 400, 60),
        closestStopPoint = function(stop, from)
          local best
          for _, point in ipairs(stop.points) do
            if not best or math.abs(point.x - from.x) < math.abs(best.x - from.x) then
              best = point
            end
          end
          return best
        end,
      })

    Harness.assertNotNil(route, routeError)
    Harness.assertEqual(2, #route)
    Harness.assertEqual(7011, route[1].point.recordID)
    Harness.assertEqual("quest:702:objective:1", route[2].routeKey)
  end)

  Harness.test("a located-elsewhere kill objective keeps its own mob XP in the route", function()
    -- The objective without a location is shown at the previous stop, whose
    -- enemy record must not replace its own targets when the route is replayed.
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
      activeQuests = { [801] = true, [802] = true },
      questObjectives = {
        [801] = { [1] = { current = 0, required = 1, complete = false } },
        [802] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local function killStop(questID, npcID)
      return {
        kind = "objective",
        routeKey = "quest:" .. questID .. ":objective:1",
        questID = questID,
        questObjectiveIndex = 1,
        objectiveTaskType = "kill",
        objectiveCurrent = 0,
        objectiveCurrentKnown = true,
        objectiveRequired = 1,
        mobXPTargets = { { npcID = npcID, minLevel = 1, maxLevel = 1 } },
      }
    end
    local located = killStop(801, 8011)
    located.point = { c = 0, x = 10, y = 0, recordID = 8011 }
    local unlocated = killStop(802, 8021)
    unlocated.noLocation = true
    unlocated.requiredStopKeys = { located.routeKey }
    local route, _, routeError = Planner.SearchRoute({ located, unlocated },
      Goals.NormalizePlan({
        goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 2 } },
      }), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end, {
        initialXPState = ToDo.QuestXPProjection.CreateState(1, 340, 400, 60),
      })

    Harness.assertNotNil(route, routeError)
    Harness.assertEqual(2, #route)
    Harness.assertEqual(unlocated.routeKey, route[2].routeKey)
    Harness.assertEqual(8011, route[2].point.recordID,
      "the unlocated objective is shown where the player already is")
    local finalState, finalXP, _, replayError =
      Planner.ReplayRoutePrefix(route, state, ToDo.QuestXPProjection.CreateState(1, 340, 400, 60), #route)
    Harness.assertNotNil(finalState, replayError)
    Harness.assertEqual(2, finalXP.level)
    local _, _, projected = ToDo.QuestXPProjection.ProjectRoute(route,
      ToDo.QuestXPProjection.CreateState(1, 340, 400, 60))
    Harness.assertEqual(projected[route[1]].reward, route[1].projectedXP)
    Harness.assertEqual(projected[route[2]].reward, route[2].projectedXP)
  end)

  Harness.test("search retains resolved XP for multiple steps without replaying the result", function()
    local state = ToDo.ActionState.Create({
      level = 1, faction = "Alliance", simulationReady = true,
      activeQuests = { [811] = true, [812] = true },
      questObjectives = {
        [811] = { [1] = { current = 0, required = 1 } },
        [812] = { [1] = { current = 0, required = 1 } },
      },
    })
    local xp = ToDo.QuestXPProjection.CreateState(1, 340, 400, 60)
    local function objective(questID, x)
      return {
        kind = "objective", routeKey = "objective:" .. questID, questID = questID,
        questObjectiveIndex = 1, objectiveTaskType = "kill",
        objectiveCurrent = 0, objectiveCurrentKnown = true, objectiveRequired = 1,
        mobXPTargets = {
          { npcID = questID * 10, minLevel = 1, maxLevel = 1 },
          { npcID = questID * 10 + 1, minLevel = 5, maxLevel = 5 },
        },
        points = { { c = 0, x = x, y = 0, recordID = questID * 10 } },
      }
    end
    local model = ToDo.GoalActionModel
    local original, replayCalls = model.ApplyStop, 0
    model.ApplyStop = function(current, stop, xpState, catalog, suppress, ...)
      if not suppress then replayCalls = replayCalls + 1 end
      return original(current, stop, xpState, catalog, suppress, ...)
    end
    local ok, route, info, searchError = pcall(Planner.SearchRoute,
      { objective(811, 10), objective(812, 20) }, Goals.NormalizePlan(), state,
      { c = 0, x = 0, y = 0 }, function(a, b) return math.abs(a.x - b.x) end, {
        requireAllTasks = true, maxDepth = 2,
        initialXPState = xp, closestStopPoint = function(stop) return stop.points[1] end,
      })
    model.ApplyStop = original
    Harness.assertTrue(ok, tostring(route))
    Harness.assertNotNil(route, searchError)
    Harness.assertFalse(info.partial == true)
    Harness.assertEqual(2, #route)
    Harness.assertEqual(0, replayCalls, "publishing must use the searched transition results")
    local _, expectedXP, projected, _, trace =
      ToDo.QuestXPProjection.ProjectRoute(route, xp)
    for _, stop in ipairs(route) do
      Harness.assertNotNil(projected[stop])
      Harness.assertEqual(projected[stop].reward, stop.projectedXP)
      Harness.assertEqual(trace[stop].level, stop.playerLevelBefore)
      Harness.assertEqual(trace[stop].xp, stop.playerXPBefore)
      Harness.assertEqual(trace[stop].levelAfter, stop.playerLevelAfter)
      Harness.assertEqual(trace[stop].xpAfter, stop.playerXPAfter)
    end
    local final, replayXP, _, replayError = Planner.ReplayRoutePrefix(route, state, xp, #route)
    Harness.assertNotNil(final, replayError)
    Harness.assertEqual(expectedXP.level, replayXP.level)
    Harness.assertEqual(expectedXP.xp, replayXP.xp)
  end)

  Harness.test("partial routes preserve existing XP when no XP state is available", function()
    local state = ToDo.ActionState.Create({
      level = 1, faction = "Alliance", simulationReady = true,
    })
    local route, info, searchError = Planner.SearchRoute({
      { kind = "flightPath", routeKey = "flight:1", flightPathID = 1,
        noLocation = true, estimatedTaskSeconds = 0, projectedXP = 17 },
      { kind = "flightPath", routeKey = "flight:2", flightPathID = 2,
        noLocation = true, estimatedTaskSeconds = 0, projectedXP = 23 },
    }, Goals.NormalizePlan(), state, { c = 0, x = 0, y = 0 },
      function(from, to) return math.abs(to.x - from.x) end,
      { requireAllTasks = true, maxDepth = 1 })

    Harness.assertNotNil(route, searchError)
    Harness.assertTrue(info.partial)
    Harness.assertEqual(1, #route)
    Harness.assertEqual(route[1].routeKey == "flight:1" and 17 or 23,
      route[1].projectedXP)
  end)

  Harness.test("all-task BnB inserts an XP grind for a true player-level requirement", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
    })
    state.simulationReady = true
    local xpState = ToDo.QuestXPProjection.CreateState(1, 350, 400, 60)
    local origin = { c = 0, x = 0, y = 0 }
    local plan = Goals.NormalizePlan()
    local grindCalls = 0
    local route, searchInfo, searchError = Planner.SearchRoute({
      {
        kind = "flightPath",
        routeKey = "flight:available",
        flightPathID = 501,
        taskLevel = 1,
        noLocation = true,
        estimatedTaskSeconds = 0,
      },
      {
        kind = "flightPath",
        routeKey = "flight:level-two",
        flightPathID = 502,
        taskLevel = 2,
        requiredPlayerLevel = 2,
        noLocation = true,
        estimatedTaskSeconds = 0,
      },
    }, plan, state, origin, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      requireAllTasks = true,
      initialXPState = xpState,
      getXPGrindAction = function(_, currentXPState)
        grindCalls = grindCalls + 1
        Harness.assertEqual(1, currentXPState.level)
        return {
          kind = "xpGrind",
          routeKey = "xp-grind:2:1",
          name = "Get XP",
          questTitle = "Get XP",
          objectiveText = "Kill the nearest enemy until level 2.",
          xpGrindTargetLevel = 2,
          mobXPRequireTargetID = true,
          mobXPTargets = { { npcID = 1, minLevel = 1, maxLevel = 1 } },
          point = { c = 0, x = 0, y = 0, recordID = 1 },
          estimatedKills = 1,
          estimatedTaskSeconds = 60,
        }
      end,
    })

    Harness.assertNotNil(route, searchError)
    Harness.assertEqual("optimalWithinCandidates", searchInfo.status)
    Harness.assertTrue(searchInfo.taskSearch)
    Harness.assertEqual(3, #route)
    Harness.assertEqual("flightPath", route[1].kind)
    Harness.assertEqual("xpGrind", route[2].kind)
    Harness.assertEqual(1, grindCalls,
      "the XP grind must not be offered while a task is available")
    Harness.assertEqual(2, route[2].xpGrindTargetLevel)
    local _, _, grindProjection = ToDo.QuestXPProjection.ProjectRoute({ route[2] }, xpState)
    Harness.assertEqual(grindProjection[route[2]].reward, route[2].projectedXP)
    Harness.assertEqual("flightPath", route[3].kind)
    local finalState = Planner.ReplayRoutePrefix(route, state, xpState, #route)
    Harness.assertEqual(2, finalState.level)
    Harness.assertEqual(1, state.level,
      "planning must not mutate the character's starting state")
  end)

  Harness.test("level-goal candidates and search offer XP grind when no actions remain", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
    })
    local xpState = ToDo.QuestXPProjection.CreateState(1, 350, 400, 60)
    local plan = Goals.NormalizePlan({
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 2 } },
    })
    local origin = { c = 0, x = 0, y = 0 }
    local function getXPGrindAction(_, currentXPState)
      Harness.assertEqual(1, currentXPState.level)
      return {
        kind = "xpGrind",
        routeKey = "xp-grind:2:1",
        name = "Get XP",
        questTitle = "Get XP",
        xpGrindTargetLevel = 2,
        mobXPRequireTargetID = true,
        mobXPTargets = { { npcID = 1, minLevel = 1, maxLevel = 1 } },
        point = { c = 0, x = 0, y = 0, recordID = 1 },
        estimatedKills = 1,
        estimatedTaskSeconds = 60,
      }
    end
    local function travelTime()
      return 0
    end

    local _, previewInfo, previewError = Planner.SearchRoute({}, plan, state,
      origin, travelTime, {
        candidatePreview = true,
        candidatePreviewPrefix = {},
        initialXPState = xpState,
        getXPGrindAction = getXPGrindAction,
      })
    Harness.assertNil(previewError)
    Harness.assertEqual("candidatePreview", previewInfo.status)
    Harness.assertEqual(1, #previewInfo.candidatePreview.candidates)
    Harness.assertEqual("xpGrind",
      previewInfo.candidatePreview.candidates[1].stop.kind)

    local route, searchInfo, searchError = Planner.SearchRoute({}, plan, state,
      origin, travelTime, {
        initialXPState = xpState,
        getXPGrindAction = getXPGrindAction,
      })
    Harness.assertNotNil(route, searchError)
    Harness.assertEqual("optimalWithinCandidates", searchInfo.status)
    Harness.assertEqual(1, #route)
    Harness.assertEqual("xpGrind", route[1].kind)
    Harness.assertEqual(2, route[1].xpGrindTargetLevel)
  end)

  Harness.test("level-goal search prunes branches by remaining-XP lower bound", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
    })
    local plan = Goals.NormalizePlan({
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 2 } },
    })
    local function questStops(questID, objectiveSeconds)
      local prefix = "quest:" .. questID
      return {
        { kind = "availableQuest", questID = questID, questLevel = 1,
          goalAvailabilityQuestID = questID, routeKey = prefix .. ":accept",
          point = { c = 0, x = 0, y = 0 } },
        { kind = "objective", questID = questID, questLevel = 1,
          questObjectiveIndex = 1, objectiveRequired = 1,
          estimatedTaskSeconds = objectiveSeconds,
          requiredStopKeys = { prefix .. ":accept" },
          routeKey = prefix .. ":objective", point = { c = 0, x = 0, y = 0 } },
        { kind = "turnin", questID = questID, questLevel = 1,
          questXPBase = 1000, questXPLevel = 1,
          requiredStopKeys = { prefix .. ":objective" },
          routeKey = prefix .. ":turnin", point = { c = 0, x = 0, y = 0 } },
      }
    end
    local candidates = questStops(101, 60)
    for questID = 102, 105 do
      for _, stop in ipairs(questStops(questID, 900)) do
        candidates[#candidates + 1] = stop
      end
    end
    local initialAvailability = { available = {} }
    for questID = 101, 105 do initialAvailability.available[questID] = true end
    local function search(extraOptions)
      local options = {
        initialXPState = ToDo.QuestXPProjection.CreateState(1, 0, 400, 60),
        initialAvailability = initialAvailability,
      }
      for key, value in pairs(extraOptions or {}) do options[key] = value end
      return Planner.SearchRoute(candidates, plan, state, { c = 0, x = 0, y = 0 },
        function() return 0 end, options)
    end

    local route, info, searchError = search()
    Harness.assertNotNil(route, searchError)
    local function objectiveKeys(stops)
      local keys = {}
      for _, stop in ipairs(stops) do
        if stop.kind ~= "availableQuest" then keys[#keys + 1] = stop.routeKey end
      end
      return table.concat(keys, ",")
    end
    Harness.assertEqual("quest:101:objective,quest:101:turnin", objectiveKeys(route))
    Harness.assertTrue(info.lowerBoundPrunes > 0,
      "slower quests must be pruned once the fast route is known")

    local function discoverStops() return {}, initialAvailability end
    local discoveredRoute, discoveredInfo = search({
      discoverStops = discoverStops,
    })
    Harness.assertNotNil(discoveredRoute)
    Harness.assertEqual(0, discoveredInfo.lowerBoundPrunes,
      "discovery without potential stops must not use the XP bound")
    local boundedRoute, boundedInfo = search({
      discoverStops = discoverStops,
      potentialStops = {},
    })
    Harness.assertNotNil(boundedRoute)
    Harness.assertTrue(boundedInfo.lowerBoundPrunes > 0)
    Harness.assertEqual(objectiveKeys(route), objectiveKeys(boundedRoute))

    local goalIncumbent = {}
    for _, stop in ipairs(route) do
      goalIncumbent[#goalIncumbent + 1] = {
        routeKey = stop.routeKey,
        hearthstone = stop.hearthstoneBefore == true,
      }
    end
    local resumedRoute, resumedInfo, resumeError = search({
      initialIncumbent = goalIncumbent,
      maxExpansions = 1,
    })
    Harness.assertNotNil(resumedRoute, resumeError)
    Harness.assertTrue(resumedInfo.initialIncumbentUsed)
    Harness.assertEqual(route[1].routeKey, resumedRoute[1].routeKey)
    Harness.assertEqual(route[#route].routeKey, resumedRoute[#resumedRoute].routeKey)
  end)

  Harness.test("goal search estimates only applicable candidates, once per node", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
    })
    local plan = Goals.NormalizePlan({
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 2 } },
    })
    local town, camp = { c = 0, x = 0, y = 0 }, { c = 0, x = 100, y = 0 }
    local candidates, initialAvailability = {}, { available = {} }
    for questID = 201, 205 do
      initialAvailability.available[questID] = true
      local prefix = "quest:" .. questID
      candidates[#candidates + 1] = { kind = "availableQuest", questID = questID,
        questLevel = 1, goalAvailabilityQuestID = questID,
        routeKey = prefix .. ":accept", point = town }
      candidates[#candidates + 1] = { kind = "objective", questID = questID,
        questLevel = 1, questObjectiveIndex = 1, objectiveRequired = 1,
        estimatedTaskSeconds = 60, requiredStopKeys = { prefix .. ":accept" },
        routeKey = prefix .. ":objective", point = camp }
      candidates[#candidates + 1] = { kind = "turnin", questID = questID,
        questLevel = 1, questXPBase = 100, questXPLevel = 1,
        requiredStopKeys = { prefix .. ":objective" },
        routeKey = prefix .. ":turnin", point = town }
    end
    -- Each estimate must follow an applicable result for the same stop at
    -- the same position, and no (position, stop) pair is estimated twice
    -- in a row without a new eligibility check.
    local applicable, pending, estimates, unexpected = 0, {}, 0, {}
    local originalApplicable = ToDo.GoalActionProvider.GetApplicableAction
    local originalEstimate = ToDo.GoalActionCost.Estimate
    ToDo.GoalActionProvider.GetApplicableAction = function(stop, index, node, ...)
      local candidate, candidateError, ineligibility =
        originalApplicable(stop, index, node, ...)
      if candidate then
        applicable = applicable + 1
        pending[stop] = (pending[stop] or 0) + 1
      end
      return candidate, candidateError, ineligibility
    end
    ToDo.GoalActionCost.Estimate = function(stop, ...)
      estimates = estimates + 1
      if (pending[stop] or 0) <= 0 then
        unexpected[#unexpected + 1] = stop.routeKey
      else
        pending[stop] = pending[stop] - 1
      end
      return originalEstimate(stop, ...)
    end
    local ok, route, info, searchError = pcall(Planner.SearchRoute, candidates,
      plan, state, town, function(from, to) return math.abs(from.x - to.x) end, {
        initialXPState = ToDo.QuestXPProjection.CreateState(1, 0, 400, 60),
        initialAvailability = initialAvailability,
      })
    ToDo.GoalActionProvider.GetApplicableAction = originalApplicable
    ToDo.GoalActionCost.Estimate = originalEstimate
    Harness.assertTrue(ok, route)
    Harness.assertNotNil(route, searchError)
    Harness.assertTrue(info.expandedStates > 20)
    Harness.assertEqual(0, #unexpected, table.concat(unexpected, ","))
    Harness.assertTrue(estimates <= applicable,
      string.format("estimates %d, applicable %d", estimates, applicable))
  end)

  Harness.test("all-task search does not level-grind for a task with unmet prerequisites", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
    })
    local xpState = ToDo.QuestXPProjection.CreateState(1, 350, 400, 60)
    local grindCalls = 0
    local route, searchInfo, searchError = Planner.SearchRoute({
      {
        kind = "flightPath",
        routeKey = "flight:locked",
        flightPathID = 503,
        taskLevel = 2,
        requiredStopKeys = { "flight:missing-prerequisite" },
        noLocation = true,
        estimatedTaskSeconds = 60,
      },
    }, Goals.NormalizePlan(),
      state, { c = 0, x = 0, y = 0 }, function() return 0 end, {
        requireAllTasks = true,
        initialXPState = xpState,
        getXPGrindAction = function()
          grindCalls = grindCalls + 1
          return nil, "The task is not ready for execution."
        end,
      })

    Harness.assertNil(route)
    Harness.assertEqual("deadEnd", searchInfo.status)
    Harness.assertStringContains(searchError,
      "[flight:locked]: needs flight:missing-prerequisite, which is not a planned task")
    Harness.assertEqual(0, grindCalls,
      "an unready, high-level task must not make an XP grind available")
  end)

  Harness.test("XP grind uses the nearest hostile enemy that can still grant XP", function()
    local domain = {
      QuestXPProjection = ToDo.QuestXPProjection,
      GoalModel = Goals,
    }
    loadAddonChunk("GoalXPGrind.lua", domain)
    local targets = {
      { npcID = 303, name = "Gray Mob", minLevel = 13, maxLevel = 13,
        point = { c = 0, x = 51, y = 50 } },
      { npcID = 304, name = "XP Mob", minLevel = 21, maxLevel = 21,
        point = { c = 0, x = 52, y = 50 } },
      { npcID = 305, name = "Too Dangerous", minLevel = 23, maxLevel = 23,
        point = { c = 0, x = 53, y = 50 } },
    }
    local xpState = ToDo.QuestXPProjection.CreateState(20, 0, 23200, 60)
    local action, actionError = domain.GoalXPGrind.CreateAction({
      level = 20,
      faction = "Alliance",
    }, xpState, targets, Goals.NormalizePlan())

    Harness.assertNotNil(action, actionError)
    Harness.assertEqual(304, action.point.recordID)
    Harness.assertEqual("XP Mob", action.targetName)
    Harness.assertEqual(21, action.xpGrindTargetLevel)
    Harness.assertEqual(147, action.estimatedKills)
    Harness.assertEqual(52, action.point.x)
    Harness.assertEqual(nil, targets[2].point.recordID,
      "action construction must not mutate supplied locations")
    local reward, projected =
      ToDo.QuestXPProjection.ProjectRoute({ action }, xpState)
    Harness.assertTrue(reward > 0)
    Harness.assertEqual(21, projected.level)

    local missing, missingError = domain.GoalXPGrind.CreateAction({
      level = 20, faction = "Alliance",
    }, xpState, {
      { npcID = 304, minLevel = 21, maxLevel = 21,
        locationError = "Map conversion unavailable" },
    })
    Harness.assertEqual(nil, missing)
    Harness.assertStringContains(missingError, "Map conversion unavailable")
    local aboveLevel, aboveLevelError =
      domain.GoalXPGrind.CreateAction({ level = 20, faction = "Alliance" },
        xpState, {
          { npcID = 306, name = "High-level XP Mob", minLevel = 23,
            maxLevel = 23, point = { c = 0, x = 54, y = 50 } },
        }, Goals.NormalizePlan())
    Harness.assertNotNil(aboveLevel, aboveLevelError)
    Harness.assertEqual(306, aboveLevel.point.recordID,
      "the level-gap setting must not hard-block an XP-yielding target")
  end)

  Harness.test("level-one local state plans through newly unlocked quests to level three", function()
    local xpState, xpError =
      ToDo.QuestXPProjection.CreateState(1, 0, 400, 60)
    Harness.assertNotNil(xpState, xpError)
    local fixture = testStates.load_default_human_paladin_state({
      mapPosition = { mapID = 1429, x = 0.5, y = 0.5, zone = "Elwynn Forest" },
      xpState = xpState,
    })
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 3 } },
    }

    local function questStops(questID, title, questLevel, questXP, x)
      local prefix = "quest:" .. tostring(questID)
      local acceptKey = prefix .. ":accept"
      local objectiveKey = prefix .. ":objective"
      return {
        {
          kind = "availableQuest",
          questID = questID,
          questLevel = questLevel,
          questTitle = title,
          goalAvailabilityQuestID = questID,
          routeKey = acceptKey,
          point = { c = 0, x = x, y = 0 },
        },
        {
          kind = "objective",
          questID = questID,
          questLevel = questLevel,
          questTitle = title,
          questObjectiveIndex = 1,
          objectiveRequired = 1,
          requiredStopKeys = { acceptKey },
          routeKey = objectiveKey,
          point = { c = 0, x = x + 1, y = 0 },
        },
        {
          kind = "turnin",
          questID = questID,
          questLevel = questLevel,
          questTitle = title,
          questXPBase = questXP,
          questXPLevel = questLevel,
          requiredStopKeys = { objectiveKey },
          routeKey = prefix .. ":turnin",
          point = { c = 0, x = x + 2, y = 0 },
        },
      }
    end

    local secondQuestStops = questStops(102, "Level-two quest", 2, 800, 10)
    local candidates = questStops(101, "Starting quest", 1, 600, 1)
    local initialAvailability = { available = { [101] = true } }
    local function discoverStops(state, previousAvailability)
      local available = {}
      for questID, isAvailable in pairs(previousAvailability.available) do
        available[questID] = isAvailable
      end
      local newStops = {}
      if state.level >= 2 and available[102] ~= true then
        available[102] = true
        newStops = secondQuestStops
      end
      return newStops, { available = available }
    end
    local function travelTime(from, to)
      return math.abs(from.x - to.x)
    end
    local origin = { c = 0, x = 0, y = 0, name = "Northshire" }
    local route, searchInfo, searchError = Planner.SearchRoute(
      candidates, plan, fixture.plannerState, origin, travelTime, {
        initialAvailability = initialAvailability,
        discoverStops = discoverStops,
      })

    Harness.assertNotNil(route, searchError)
    Harness.assertEqual(6, #route)
    Harness.assertEqual("optimalWithinCandidates", searchInfo.status)
    Harness.assertEqual(1, searchInfo.discoveredQuestCount)
    local routeKeys = {}
    for _, stop in ipairs(route) do
      routeKeys[#routeKeys + 1] = stop.routeKey
    end
    Harness.assertEqual(table.concat({
      "quest:101:accept",
      "quest:101:objective",
      "quest:101:turnin",
      "quest:102:accept",
      "quest:102:objective",
      "quest:102:turnin",
    }, ","), table.concat(routeKeys, ","))

    local _, finalXPState = ToDo.QuestXPProjection.ProjectRoute(route, xpState)
    Harness.assertEqual(3, finalXPState.level)
    Harness.assertTrue(ToDo.GoalModel.EvaluatePlan(plan, {
      level = finalXPState.level,
    }).complete)
    Harness.assertEqual(1, fixture.plannerState.level,
      "planning must not mutate the level-one starting state")

    io.write("PLAN level 1 -> 3:\n")
    for index, stop in ipairs(route) do
      io.write(string.format("  %d. %s - %s\n",
        index, tostring(stop.questTitle), tostring(stop.kind)))
    end
    io.write(string.format("PLAN result: level %d; discovered %d quest during planning.\n",
      finalXPState.level, searchInfo.discoveredQuestCount))
  end)

  Harness.test("test-state loaders return isolated fixtures", function()
    local first = testStates.load_default_human_paladin_state()
    local second = testStates.load_default_human_paladin_state()
    Harness.assertEqual("PALADIN", first.client.class)
    Harness.assertEqual("Human", first.client.race)
    Harness.assertTrue(first.client ~= second.client)
    Harness.assertTrue(first.plannerState ~= second.plannerState)

    first.client.bags[990501] = 1
    first.plannerState.bagItems[990501] = 1
    Harness.assertNil(second.client.bags[990501])
    Harness.assertNil(second.plannerState.bagItems[990501])
  end)

  local namedState = "wont_finish_build_issue"
  if testStates.has_state(namedState) then
    Harness.test("named level-goal state pre-collects quest 705 items before acceptance", function()
      local fixture = testStates.load_state(namedState)
      local exportedState = fixture.snapshot
      local plannerSettings = exportedState.plannerSettings
      local savedGoals = plannerSettings and plannerSettings.goalPlan
        and plannerSettings.goalPlan.goals
      local savedGoal = type(savedGoals) == "table" and savedGoals[1]
      Harness.assertEqual(Goals.TYPE_LEVEL, savedGoal and savedGoal.type)
      Harness.assertEqual(44, savedGoal and savedGoal.target)
      Harness.assertEqual("required",
        plannerSettings and plannerSettings.sources
          and plannerSettings.sources.availableQuests)
      Harness.assertTrue(fixture.plannerState.simulationReady)
      local itemID = 990500
      local objective = {
        kind = "objective",
        questID = 705,
        questTitle = "Quest 705",
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 1,
        objectiveItemID = itemID,
        preQuestCollectible = true,
        routeKey = "precollect:705:1",
      }
      local catalog = {
        [705] = {
          [1] = {
            current = 0,
            required = 1,
            complete = false,
            itemID = itemID,
          },
        },
      }

      local precollected, _, _, collectError =
        Planner.ApplyStop(fixture.plannerState, objective, nil, catalog)
      Harness.assertNil(collectError)
      Harness.assertEqual(1, precollected.bagItems[itemID])
    end)
  else
    Harness.skip("named level-goal state pre-collects quest 705 items before acceptance",
      "named FakeWoW exports are supplied by tests\\run_lua.lua")
  end

  Harness.test("route prefix replay applies transitions without mutating its start state", function()
    local initialState = ToDo.ActionState.Create({
      level = 1,
      position = { mapID = 1, x = 0.1, y = 0.2 },
    })
    local route = {
      {
        kind = "flightPath",
        flightPathID = 7001,
        point = { c = 0, x = 10, y = 20 },
      },
      {
        kind = "dungeonEntry",
        point = { c = 1, x = 30, y = 40 },
      },
    }

    local partial, _, partialPoint, replayError =
      Planner.ReplayRoutePrefix(route, initialState, nil, 1)
    Harness.assertNil(replayError)
    Harness.assertTrue(partial.knownFlightPaths[7001])
    Harness.assertNil(initialState.knownFlightPaths[7001])
    Harness.assertEqual(10, partialPoint.x)

    local complete, _, completePoint =
      Planner.ReplayRoutePrefix(route, initialState, nil, 2)
    Harness.assertTrue(complete.knownFlightPaths[7001])
    Harness.assertEqual(30, completePoint.x)

    local invalid, _, _, invalidError =
      Planner.ReplayRoutePrefix(route, initialState, nil, 3)
    Harness.assertNil(invalid)
    Harness.assertStringContains(invalidError, "valid route")
  end)

  Harness.test("goal search reports branch depth and explored-state progress", function()
    local fixture = testStates.load_default_human_paladin_state()
    local route = {}
    for index = 1, 8 do
      route[index] = {
        kind = "flightPath",
        flightPathID = 7100 + index,
        routeKey = "progress-test:" .. tostring(index),
        point = { c = 0, x = index * 10, y = 0 },
      }
    end
    local progress, progressEvent, incumbentEvent
    local searched, info, searchError = Planner.SearchRoute(route, {
      goals = {
        { id = 1, type = Goals.TYPE_LEVEL, target = 1 },
      },
    }, fixture.plannerState, { c = 0, x = 0, y = 0 }, function()
      return 1
    end, {
      requireAllTasks = true,
      onProgress = function(expanded, metrics)
        if not progress and expanded >= 10 then
          progress = { expanded = expanded, metrics = metrics }
        end
      end,
      onSearchEvent = function(event)
        if event.type == "progress" and #event.path > 0 then progressEvent = event end
        if event.type == "incumbent" then incumbentEvent = event end
      end,
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertNotNil(progress)
    Harness.assertEqual(10, progress.expanded)
    Harness.assertEqual(10, progress.metrics.expandedStates)
    Harness.assertTrue(progress.metrics.currentBranchDepth > 0)
    Harness.assertEqual(8, progress.metrics.currentBranchTaskCount)
    Harness.assertEqual(8, progress.metrics.maximumBranchDepth)
    Harness.assertTrue(progress.metrics.taskSearch)
    Harness.assertEqual(8, progress.metrics.requiredTaskCount)
    Harness.assertTrue(progress.metrics.completedRequiredTaskCount > 0)
    Harness.assertEqual(8, info.requiredTaskCount)
    Harness.assertEqual(8, info.maximumBranchDepth)
    Harness.assertEqual(1, progress.metrics.completedGoals)
    Harness.assertEqual(1, progress.metrics.goalCount)
    Harness.assertNil(progress.metrics.totalSearchStates)
    Harness.assertNotNil(progressEvent)
    for _, step in ipairs(progressEvent.path) do
      Harness.assertEqual(1, step.estimatedTravelSeconds)
      Harness.assertTrue(type(step.estimatedTaskSeconds) == "number")
    end
    Harness.assertNotNil(incumbentEvent)
    Harness.assertEqual(#searched, #incumbentEvent.path)
    for index, step in ipairs(incumbentEvent.path) do
      Harness.assertEqual(searched[index].estimatedTravelSeconds, step.estimatedTravelSeconds)
      Harness.assertEqual(searched[index].estimatedTaskSeconds, step.estimatedTaskSeconds)
      Harness.assertEqual(searched[index].hearthstoneBefore == true, step.hearthstone)
    end
  end)
end
