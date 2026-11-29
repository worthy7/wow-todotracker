return function(Harness, ToDo)
  Harness.test("simulated hand-ins consume assumed quest items before another pickup", function()
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true, activeQuests = { [1] = true },
      questReadyToTurnIn = { [1] = true }, bagItems = { [9001] = 3 },
    })
    local turned, _, err = ToDo.TaskActionSimulator.Apply(state, {
      kind = "turnin", questID = 1,
      assumedConsumedItems = { { itemID = 9001, required = 2 } },
    }, nil, { strictAvailability = true })
    Harness.assertNotNil(turned, err)
    Harness.assertEqual(1, turned.bagItems[9001])
    Harness.assertEqual(3, state.bagItems[9001])
    local accepted, _, acceptError = ToDo.TaskActionSimulator.Apply(turned, {
      kind = "availableQuest", questID = 2,
      precollectItemRequirements = { { objectiveID = 1, itemID = 9001, required = 2 } },
    }, nil, { strictAvailability = true })
    Harness.assertNotNil(accepted, acceptError)
    Harness.assertFalse(accepted.questObjectives[2][1].complete)
    Harness.assertEqual(1, accepted.questObjectives[2][1].current)

    local bothActive = ToDo.ActionState.Create({
      level = 10, simulationReady = true, activeQuests = { [1] = true, [2] = true },
      questReadyToTurnIn = { [1] = true, [2] = true }, bagItems = { [9001] = 2 },
      questObjectives = { [2] = { [1] = { current = 2, required = 2, complete = true } } },
    })
    local after, _, afterError = ToDo.TaskActionSimulator.Apply(bothActive, {
      kind = "turnin", questID = 1,
      assumedConsumedItems = { { itemID = 9001, required = 2 } },
    }, { [2] = { [1] = { itemID = 9001, required = 2 } } }, { strictAvailability = true })
    Harness.assertNotNil(after, afterError)
    Harness.assertNil(after.bagItems[9001])
    Harness.assertEqual(0, after.questObjectives[2][1].current)
    Harness.assertFalse(after.questReadyToTurnIn[2])

    local unknownCount = ToDo.TaskActionSimulator.Apply(state, {
      kind = "turnin", questID = 1,
      assumedConsumedItems = { { itemID = 9001 } },
    }, nil, { strictAvailability = true })
    Harness.assertNil(unknownCount.bagItems[9001])

    local missing = ToDo.ActionState.Create({
      level = 10, simulationReady = true, activeQuests = { [1] = true },
      questReadyToTurnIn = { [1] = true }, bagItems = { [9001] = 1 },
      captureAvailability = { bagItems = true },
    })
    local invalid, _, reason = ToDo.TaskActionSimulator.Apply(missing, {
      kind = "turnin", questID = 1,
      assumedConsumedItems = { { itemID = 9001, required = 2 } },
    }, nil, { strictAvailability = true })
    Harness.assertNil(invalid)
    Harness.assertStringContains(reason, "only 1 are in bags")
  end)

  Harness.test("precollected items are reserved separately for future quests", function()
    local state = ToDo.ActionState.Create({ level = 10, simulationReady = true })
    local function collect(current, questID, count)
      return ToDo.TaskActionSimulator.Apply(current, {
        kind = "objective", questID = questID, questObjectiveIndex = 1,
        preQuestCollectible = true, inventoryTracked = true,
        objectiveItemID = 9001, objectiveRequired = count,
      }, nil, { strictAvailability = true })
    end
    local first, _, err = collect(state, 1, 8)
    Harness.assertNotNil(first, err)
    local second, _, secondError = collect(first, 2, 5)
    Harness.assertNotNil(second, secondError)
    Harness.assertEqual(13, second.bagItems[9001])
    local accepted, _, acceptError = ToDo.TaskActionSimulator.Apply(second, {
      kind = "availableQuest", questID = 2,
      precollectItemRequirements = { { objectiveID = 1, itemID = 9001, required = 5 } },
    }, nil, { strictAvailability = true })
    Harness.assertNotNil(accepted, acceptError)
    Harness.assertTrue(accepted.questReadyToTurnIn[2])
    Harness.assertEqual(8, accepted.plannedItemReservations[1][9001])
    Harness.assertEqual(5, accepted.plannedItemReservations[2][9001])
    Harness.assertNil(first.plannedItemReservations[2], "reservation writes must not mutate the parent")
    local turned, _, turnError = ToDo.TaskActionSimulator.Apply(accepted, {
      kind = "turnin", questID = 2,
      assumedConsumedItems = { { itemID = 9001, required = 5 } },
    }, nil, { strictAvailability = true, copyOnWrite = true })
    Harness.assertNotNil(turned, turnError)
    Harness.assertNil(turned.plannedItemReservations[2])
    Harness.assertEqual(8, turned.plannedItemReservations[1][9001])
    Harness.assertEqual(5, accepted.plannedItemReservations[2][9001])
  end)

  Harness.test("action-state forks share untouched maps and isolate reducer writes", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      position = { mapID = 100, x = 0.1, y = 0.2 },
      bagItems = { [9001] = 2 },
      simulationReady = true,
    })
    local fork = ToDo.ActionState.Fork(state)

    Harness.assertEqual(state.bagItems, fork.bagItems)
    Harness.assertTrue(state.position ~= fork.position)

    local nextState = ToDo.ActionState.Reduce(fork, {
      type = "lootItem",
      itemID = 9001,
      count = 1,
    })
    Harness.assertEqual(2, state.bagItems[9001])
    Harness.assertEqual(3, nextState.bagItems[9001])
    Harness.assertTrue(state.bagItems ~= nextState.bagItems)
  end)

  Harness.test("planner simulation accepts quests past the client quest-log cap", function()
    local activeQuests = {}
    for questID = 1, ToDo.ActionState.MAX_QUEST_LOG_SIZE do
      activeQuests[questID] = true
    end
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      activeQuests = activeQuests,
      completedQuests = {},
      simulationReady = true,
    })
    local stop = { kind = "availableQuest", questID = 9100, questTitle = "Overflow" }
    local nextState, _, _, applyError = ToDo.GoalActionModel.ApplyStop(
      state, stop, nil, nil, true)

    Harness.assertNotNil(nextState, applyError)
    Harness.assertTrue(nextState.activeQuests[9100] ~= nil)
    local clientState = ToDo.TaskActionSimulator.Apply(state, stop, nil,
      { strictAvailability = true })
    Harness.assertNil(clientState)
  end)

  Harness.test("task simulation can omit captured actions without mutating its input", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      activeQuests = {},
      completedQuests = {},
      simulationReady = true,
    })
    local nextState, actions, simulationError =
      ToDo.TaskActionSimulator.Apply(state, {
        kind = "availableQuest",
        questID = 9002,
        questTitle = "Capture suppression test",
      }, nil, {
        strictAvailability = true,
        copyOnWrite = true,
        captureActions = false,
      })

    Harness.assertNil(simulationError)
    Harness.assertNil(actions)
    Harness.assertNil(state.activeQuests[9002])
    Harness.assertTrue(nextState.activeQuests[9002])

    local defaultState, defaultActions =
      ToDo.TaskActionSimulator.Apply(state, {
        kind = "availableQuest",
        questID = 9003,
        questTitle = "Default capture test",
      })
    Harness.assertNotNil(defaultActions)
    Harness.assertEqual("acceptQuest", defaultActions[1].type)
    Harness.assertNil(state.activeQuests[9003])
    Harness.assertTrue(defaultState.activeQuests[9003])
  end)

  Harness.test("blocked prerequisites follow quest snapshots across branches", function()
    local provider = ToDo.GoalActionProvider
    local entry = { kind = "dungeonEntry", routeKey = "entry" }
    local objective = { kind = "objective", questID = 81, questObjectiveIndex = 1,
      objectiveRequired = 1, routeKey = "objective" }
    local turnin = { kind = "turnin", questID = 81, requiredStopKeys = { "objective" } }
    local inside = { kind = "objective", questID = 82, requiredStopKeys = { "entry" } }
    local late = { kind = "turnin", questID = 83, requiredStopKeys = { "late" } }
    local route = { entry, objective, turnin, inside, late }
    local context = provider.CreateContext(route)
    local state = ToDo.ActionState.Create({
      level = 10, simulationReady = true, activeQuests = { [81] = true },
      questObjectives = { [81] = { [1] = { current = 0, required = 1 } } },
    })
    local node, options = { state = state }, { done = "", gatesOnly = true }
    local function blocked(index)
      return provider.HasUnchangedBlockedDependency(index, node, context, options)
    end
    local function check(index)
      return provider.GetApplicableAction(route[index], index, node, nil, context, options)
    end

    Harness.assertNil(check(3))
    Harness.assertTrue(blocked(3))
    local unrelated = ToDo.ActionState.Reduce(state, { type = "lootItem", itemID = 99 })
    node.state = unrelated
    Harness.assertTrue(blocked(3))
    local completed = ToDo.ActionState.Reduce(unrelated, {
      type = "completeQuestObjective", questID = 81, objectiveID = 1,
      current = 1, required = 1,
    })
    node.state = completed
    Harness.assertFalse(blocked(3))
    Harness.assertTrue(check(3))
    node.state = state
    Harness.assertNil(check(3))
    options.done = string.char(2)
    Harness.assertFalse(blocked(3))
    Harness.assertTrue(check(3))
    options.done = ""

    Harness.assertNil(check(5))
    Harness.assertTrue(blocked(5))
    local appended, appendError = provider.AppendDiscoveredStops(route, context, {
      { kind = "availableQuest", questID = 83, routeKey = "late" },
    })
    Harness.assertEqual(1, appended, appendError)
    Harness.assertFalse(blocked(5))
  end)

  Harness.test("goal action provider leaves duration validation to cost estimation", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      simulationReady = true,
    })
    local stop = {
      kind = "availableQuest",
      routeKey = "quest:42:accept",
      questID = 42,
      questLevel = 1,
      noLocation = true,
      estimatedTaskSeconds = -1,
    }
    local plan = ToDo.GoalModel.NormalizePlan({
      goals = {
        { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 42 },
      },
    })
    local context = ToDo.GoalActionProvider.CreateContext({ stop })
    local candidate, candidateError =
      ToDo.GoalActionProvider.GetApplicableAction(stop, 1, {
        state = state,
        availability = nil,
      }, plan, context, {
        isDone = function() return false end,
        captureActions = true,
      })

    Harness.assertNil(candidateError)
    Harness.assertNotNil(candidate)
    Harness.assertNotNil(candidate.actions)
    local estimate, estimateError =
      ToDo.GoalActionCost.Estimate(stop, nil, nil)
    Harness.assertNil(estimate)
    Harness.assertStringContains(estimateError, "duration")
  end)

  Harness.test("only a known objective-free quest becomes turn-in ready on acceptance", function()
    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      activeQuests = {},
      completedQuests = {},
      simulationReady = true,
    })
    local route = {
      {
        kind = "availableQuest",
        questID = 42,
        objectiveFree = true,
      },
    }
    local context = ToDo.GoalActionProvider.CreateContext(route)
    local accepted, _, acceptError = ToDo.TaskActionSimulator.Apply(state, {
      kind = "availableQuest",
      questID = 42,
      questTitle = "Objective-free quest",
    }, context.catalog, { strictAvailability = true })

    Harness.assertNil(acceptError)
    Harness.assertTrue(accepted.questReadyToTurnIn[42])

    local turnedIn, _, turnInError = ToDo.TaskActionSimulator.Apply(accepted, {
      kind = "turnin",
      questID = 42,
      questTitle = "Objective-free quest",
    }, nil, { strictAvailability = true })
    Harness.assertNil(turnInError)
    Harness.assertTrue(turnedIn.completedQuests[42])

    local unknownObjectives = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      activeQuests = {},
      completedQuests = {},
      simulationReady = true,
    })
    local acceptedUnknown = ToDo.TaskActionSimulator.Apply(unknownObjectives, {
      kind = "availableQuest",
      questID = 43,
      questTitle = "Quest with unclassified objectives",
    }, nil, { strictAvailability = true })
    Harness.assertNil(acceptedUnknown.questReadyToTurnIn[43])
  end)

  Harness.test("action provider exposes one fake quest action at each stage", function()
    local pickupPoint = { c = 0, x = 10, y = 20 }
    local targetPoint = { c = 0, x = 30, y = 40 }
    local fakeTarget = {
      id = 9001,
      name = "Synthetic quest target",
      point = targetPoint,
    }
    local route = {
      {
        kind = "availableQuest",
        routeKey = "fake-quest:42:pickup",
        questID = 42,
        questTitle = "Synthetic quest",
        questLevel = 1,
        goalAvailabilityQuestID = 42,
        quest = { id = 42, name = "Synthetic quest" },
        point = pickupPoint,
      },
      {
        kind = "objective",
        routeKey = "fake-quest:42:objective:1",
        questID = 42,
        questTitle = "Synthetic quest",
        questLevel = 1,
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 1,
        targetID = fakeTarget.id,
        targetName = fakeTarget.name,
        target = fakeTarget,
        point = fakeTarget.point,
        requiredStopKeys = { "fake-quest:42:pickup" },
      },
      {
        kind = "turnin",
        routeKey = "fake-quest:42:turnin",
        questID = 42,
        questTitle = "Synthetic quest",
        questLevel = 1,
        point = { c = 0, x = 50, y = 60 },
        requiredStopKeys = { "fake-quest:42:objective:1" },
      },
    }
    local plan = ToDo.GoalModel.NormalizePlan({
      goals = {
        { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 42 },
      },
    })
    local context = ToDo.GoalActionProvider.CreateContext(route)
    local done = {}
    local availability = { available = { [42] = true } }

    local function applicableActions(state)
      local candidates = {}
      for index, stop in ipairs(route) do
        local candidate, candidateError =
          ToDo.GoalActionProvider.GetApplicableAction(stop, index, {
            state = state,
            availability = availability,
          }, plan, context, {
            isDone = function(candidateIndex)
              return done[candidateIndex] == true
            end,
            captureActions = true,
          })
        Harness.assertNil(candidateError)
        if candidate then candidates[#candidates + 1] = candidate end
      end
      return candidates
    end

    local state = ToDo.ActionState.Create({
      level = 1,
      faction = "Alliance",
      activeQuests = {},
      completedQuests = {},
      simulationReady = true,
    })
    local candidates = applicableActions(state)
    Harness.assertEqual(1, #candidates)
    Harness.assertEqual("availableQuest", candidates[1].stop.kind)
    Harness.assertEqual("acceptQuest", candidates[1].actions[1].type)
    done[candidates[1].index] = true

    state = candidates[1].state
    local activeRoute = {
      route[1],
      {
        kind = "objective",
        routeKey = "fake-quest:42:active-objective:1",
        questID = 42,
        questTitle = "Synthetic quest",
        questLevel = 1,
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 1,
        targetID = fakeTarget.id,
        targetName = fakeTarget.name,
        target = fakeTarget,
        point = fakeTarget.point,
      },
    }
    local activeContext = ToDo.GoalActionProvider.CreateContext(activeRoute)
    local freshCandidates = {}
    for index, stop in ipairs(activeRoute) do
      local candidate, candidateError =
        ToDo.GoalActionProvider.GetApplicableAction(stop, index, {
          state = state,
          availability = availability,
        }, plan, activeContext, {
          isDone = function() return false end,
          captureActions = true,
        })
      if candidate then
        freshCandidates[#freshCandidates + 1] = candidate
      elseif stop.kind == "availableQuest" then
        Harness.assertStringContains(candidateError, "already active or complete")
      else
        Harness.assertNil(candidateError)
      end
    end
    Harness.assertEqual(1, #freshCandidates)
    Harness.assertEqual("objective", freshCandidates[1].stop.kind)
    Harness.assertEqual("completeQuestObjective", freshCandidates[1].actions[1].type)

    candidates = applicableActions(state)
    Harness.assertEqual(1, #candidates)
    Harness.assertEqual("objective", candidates[1].stop.kind)
    Harness.assertEqual(fakeTarget, candidates[1].stop.target)
    Harness.assertEqual(targetPoint, candidates[1].stop.point)
    Harness.assertEqual("completeQuestObjective", candidates[1].actions[1].type)
    done[candidates[1].index] = true

    state = candidates[1].state
    candidates = applicableActions(state)
    Harness.assertEqual(1, #candidates)
    Harness.assertEqual("turnin", candidates[1].stop.kind)
    Harness.assertEqual("turnInQuest", candidates[1].actions[1].type)
    Harness.assertTrue(candidates[1].state.completedQuests[42])
  end)

  Harness.test("task levels do not gate actions but true requirements still do", function()
    local stop = {
      kind = "availableQuest",
      questID = 500,
      routeKey = "quest-accept:500",
      taskLevel = 60,
      requiredPlayerLevel = 60,
      noLocation = true,
    }
    local plan = ToDo.GoalModel.NormalizePlan()
    local context = ToDo.GoalActionProvider.CreateContext({ stop })
    local function applicableAt(level, actionContext)
      return ToDo.GoalActionProvider.GetApplicableAction(stop, 1, {
        state = ToDo.ActionState.Create({
          level = level,
          faction = "Alliance",
          simulationReady = true,
        }),
      }, plan, actionContext or context, {
        isDone = function() return false end,
      })
    end

    Harness.assertNil(applicableAt(59))
    Harness.assertNotNil(applicableAt(60))
    stop.requiredPlayerLevel = nil
    Harness.assertNotNil(applicableAt(
      1, ToDo.GoalActionProvider.CreateContext({ stop })))
  end)

  Harness.test("quest level and Elite status do not gate simulated actions", function()
    local stop = {
      kind = "availableQuest",
      routeKey = "quest:206:accept",
      questID = 206,
      questTitle = "Mai'Zoth",
      questLevel = 46,
      isEliteQuest = true,
      noLocation = true,
    }
    local plan = ToDo.GoalModel.NormalizePlan()
    local context = ToDo.GoalActionProvider.CreateContext({ stop })
    local function applicableAt(level, actionContext)
      return ToDo.GoalActionProvider.GetApplicableAction(stop, 1, {
        state = ToDo.ActionState.Create({
          level = level,
          faction = "Alliance",
          simulationReady = true,
        }),
      }, plan, actionContext or context, {
        isDone = function() return false end,
      })
    end

    Harness.assertNotNil(applicableAt(1))
    stop.isEliteQuest = false
    Harness.assertNotNil(applicableAt(
      1, ToDo.GoalActionProvider.CreateContext({ stop })))
  end)

  Harness.test("goal action cost keeps task and travel estimates separate", function()
    local estimate, estimateError = ToDo.GoalActionCost.Estimate({
      kind = "objective",
      questTitle = "Travel estimate test",
      point = { c = 0, x = 100, y = 0 },
      estimatedTaskSeconds = 25,
    }, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      hearthstoneAvailable = true,
      hearthstoneDestination = { c = 0, x = 20, y = 0 },
    })

    Harness.assertNil(estimateError)
    Harness.assertEqual(25, estimate.taskSeconds)
    Harness.assertEqual(2, #estimate.travelChoices)
    Harness.assertEqual(100, estimate.travelChoices[1].seconds)
    Harness.assertFalse(estimate.travelChoices[1].hearthstone)
    Harness.assertEqual(90, estimate.travelChoices[2].seconds)
    Harness.assertTrue(estimate.travelChoices[2].hearthstone)
  end)

  Harness.test("buying a collect item from the Auction House costs no task time", function()
    local auctionHouse = { c = 0, x = 50, y = 0, itemSourceCategory = "auctionHouse" }
    local distantAuctionHouse = { c = 0, x = 400, y = 0, itemSourceCategory = "auctionHouse" }
    local farm = { c = 0, x = 10, y = 0, itemSourceCategory = "farming" }
    local function estimateAt(destination, buyFrom)
      return ToDo.GoalActionCost.Estimate({
        kind = "objective",
        objectiveTaskType = "collect",
        questTitle = "Auction House timing test",
        points = { farm, buyFrom },
        estimatedTaskSeconds = 300,
      }, { c = 0, x = 0, y = 0 }, function(from, to)
        return math.abs(to.x - from.x)
      end, {
        closestStopPoint = function() return destination end,
      })
    end

    local bought = estimateAt(auctionHouse, auctionHouse)
    Harness.assertEqual(0, bought.taskSeconds)
    Harness.assertEqual(50, bought.travelChoices[1].seconds)

    -- The travel-closest farm costs 10 + 300 s, so the AH at 50 s wins.
    local preferred = estimateAt(farm, auctionHouse)
    Harness.assertEqual(auctionHouse, preferred.point)
    Harness.assertEqual(0, preferred.taskSeconds)

    local farmed = estimateAt(farm, distantAuctionHouse)
    Harness.assertEqual(farm, farmed.point)
    Harness.assertEqual(300, farmed.taskSeconds)

    local stop = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveRemaining = 3,
      point = auctionHouse,
    }
    Harness.assertEqual(0, ToDo.QuestXPProjection.EstimateTaskSeconds({ stop }, true, 10))
    Harness.assertStringContains(stop.details[#stop.details], "Auction House")
  end)

  Harness.test("goal action cost passes simulated state to state-aware travel", function()
    local state = { flightPathStatuses = { [17] = "discovered" } }
    local destination = { c = 0, x = 25, y = 0 }
    local estimate, estimateError = ToDo.GoalActionCost.Estimate({
      kind = "objective",
      questTitle = "State-aware travel test",
      points = { destination },
      estimatedTaskSeconds = 12,
    }, { c = 0, x = 0, y = 0 }, function()
      error("the static travel estimator should not be used")
    end, {
      flightPathState = state,
      closestStopPointForState = function(_, _, receivedState)
        Harness.assertEqual(state, receivedState)
        return destination
      end,
      travelTimeForState = function(_, _, receivedState)
        Harness.assertEqual(state, receivedState)
        return 40
      end,
    })

    Harness.assertNil(estimateError)
    Harness.assertEqual(destination, estimate.point)
    Harness.assertEqual(40, estimate.travelChoices[1].seconds)
  end)

  Harness.test("goal action cost allows cooperative travel callbacks to yield", function()
    local state = { flightPathStatuses = { [17] = "discovered" } }
    local destination = { c = 0, x = 25, y = 0 }
    local worker = coroutine.create(function()
      return ToDo.GoalActionCost.Estimate({
        kind = "objective",
        questTitle = "Yielding travel estimate test",
        points = { destination },
        estimatedTaskSeconds = 12,
      }, { c = 0, x = 0, y = 0 }, function()
        error("the static travel estimator should not be used")
      end, {
        flightPathState = state,
        closestStopPointForState = function()
          coroutine.yield("location")
          return destination
        end,
        travelTimeForState = function()
          coroutine.yield("travel")
          return 40
        end,
      })
    end)

    local resumed, checkpoint = coroutine.resume(worker)
    Harness.assertTrue(resumed)
    Harness.assertEqual("location", checkpoint)
    resumed, checkpoint = coroutine.resume(worker)
    Harness.assertTrue(resumed)
    Harness.assertEqual("travel", checkpoint)
    local estimate, estimateError
    resumed, estimate, estimateError = coroutine.resume(worker)
    Harness.assertTrue(resumed)
    Harness.assertNil(estimateError)
    Harness.assertEqual("dead", coroutine.status(worker))
    Harness.assertEqual(destination, estimate.point)
    Harness.assertEqual(40, estimate.travelChoices[1].seconds)
  end)

  Harness.test("goal search orders actions fastest first with stable tie-breakers", function()
    local route = {
      { kind = "objective", questID = 101, projectedXP = 500 },
      { kind = "availableQuest", questID = 100, projectedXP = 0 },
      { kind = "objective", questID = 102, projectedXP = 100 },
      { kind = "turnin", questID = 100, projectedXP = 100 },
    }
    local plan = ToDo.GoalModel.NormalizePlan({
      goals = {
        { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 100 },
      },
    })
    local estimatedSeconds = { 30, 10, 10, 10 }

    local ordered = ToDo.GoalSearchOrder.Order(route, plan, function(_, index)
      return estimatedSeconds[index]
    end)

    Harness.assertEqual(4, #ordered)
    Harness.assertEqual(4, ordered[1])
    Harness.assertEqual(2, ordered[2])
    Harness.assertEqual(3, ordered[3])
    Harness.assertEqual(1, ordered[4])
    Harness.assertEqual(101, route[1].questID)
  end)

  Harness.test("goal-directed priority prefers the goal path before distance", function()
    local route = {
      { kind = "objective", questID = 100 },
      { kind = "objective", questID = 200 },
    }
    local goalPath = ToDo.GoalSearchOrder.Priority(route, {}, 1, 60)
    goalPath.goalMatch = 1
    local nearbyOther = ToDo.GoalSearchOrder.Priority(route, {}, 2, 5)

    Harness.assertTrue(ToDo.GoalSearchOrder.CompareGoalPriority(
      goalPath, nearbyOther))
    Harness.assertFalse(ToDo.GoalSearchOrder.CompareGoalPriority(
      nearbyOther, goalPath))
  end)
end
