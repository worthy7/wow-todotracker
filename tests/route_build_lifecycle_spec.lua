return function(Harness, fixtures, loadAddonChunk)
  local ToDo = {}
  loadAddonChunk("IntegrationPorts.lua", ToDo)
  loadAddonChunk("RouteEventPolicy.lua", ToDo)
  local loaded, loadError = pcall(loadAddonChunk, "RouteBuildLifecycle.lua", ToDo)
  local coordinatorLoaded, coordinatorLoadError =
    pcall(loadAddonChunk, "RouteRefreshCoordinator.lua", ToDo)
  local stateLoaded, stateLoadError =
    pcall(loadAddonChunk, "ActionState.lua", ToDo)
  local availabilityLoaded, availabilityLoadError =
    pcall(loadAddonChunk, "QuestAvailability.lua", ToDo)
  local confirmationLoaded, confirmationLoadError =
    pcall(loadAddonChunk, "RouteActionConfirmation.lua", ToDo)
  if not loaded then
    Harness.test("route build lifecycle preserves refresh generations", function()
      error("EXPECTED RED: RouteBuildLifecycle.lua is missing or failed to load: "
        .. tostring(loadError), 0)
    end)
    return
  end

  Harness.test("automatic build start does not invalidate a newer refresh timer", function()
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local timer = { callbacks = {} }
    local function after(_, callback)
      timer.callbacks[#timer.callbacks + 1] = callback
    end

    local firstRefresh = lifecycle:ScheduleRefresh()
    after(2, function()
      if lifecycle:IsRefreshCurrent(firstRefresh) then
        lifecycle:BeginBuild(true)
      end
    end)

    timer.callbacks[1]()
    Harness.assertTrue(lifecycle:IsRefreshCurrent(firstRefresh))
    Harness.assertEqual(1, lifecycle:CurrentBuildGeneration())

    local newerRefresh = lifecycle:ScheduleRefresh()
    lifecycle:ResumeBuild()
    Harness.assertTrue(
      lifecycle:IsRefreshCurrent(newerRefresh),
      "resuming an automatic build must not cancel a later event's refresh"
    )
    Harness.assertFalse(lifecycle:IsRefreshCurrent(firstRefresh))
  end)

  Harness.test("manual builds supersede old refresh timers but refresh builds do not", function()
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local scheduled = lifecycle:ScheduleRefresh()
    lifecycle:BeginBuild(false)
    Harness.assertFalse(lifecycle:IsRefreshCurrent(scheduled))
    local current = lifecycle:ScheduleRefresh()
    lifecycle:BeginBuild(true)
    Harness.assertTrue(lifecycle:IsRefreshCurrent(current))
  end)

  Harness.test("gameplay events never auto-build after the initial plan", function()
    Harness.assertTrue(coordinatorLoaded, coordinatorLoadError)
    local autoRebuild = false
    local callbacks = {}
    local buildCount = 0
    local acceptedDiff = {
      addedQuestIDs = { [101] = true },
      removedQuestIDs = {},
      changedQuestIDs = { [101] = true },
      quests = {},
      objectives = {},
    }
    local turnedInDiff = {
      addedQuestIDs = {},
      removedQuestIDs = { [101] = true },
      changedQuestIDs = { [101] = true },
      quests = {},
      objectives = {},
    }
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = ToDo.RouteBuildLifecycle.New(),
      policy = ToDo.RouteEventPolicy,
      enabled = function() return { questSources = true } end,
      canRun = function() return autoRebuild end,
      isBuilding = function() return false end,
      build = function() buildCount = buildCount + 1 end,
      after = function(_, callback)
        callbacks[#callbacks + 1] = callback
        return true
      end,
      delay = 1,
    })

    Harness.assertFalse(coordinator:OnEvent("QUEST_ACCEPTED"))
    Harness.assertEqual(0, #callbacks)
    Harness.assertEqual(0, buildCount)

    autoRebuild = true
    Harness.assertFalse(coordinator:OnEvent(
      "QUEST_ACCEPTED", false, "Quest accepted", true, acceptedDiff))
    Harness.assertEqual(0, #callbacks)
    Harness.assertEqual(0, buildCount)
    Harness.assertFalse(coordinator:OnEvent(
      "QUEST_TURNED_IN", false, "Quest turned in", true, turnedInDiff))
    autoRebuild = false
    Harness.assertEqual(0, #callbacks)
    Harness.assertEqual(0, buildCount)
  end)

  Harness.test("a newer route build invalidates old background work", function()
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local firstBuild = lifecycle:BeginBuild(false)
    Harness.assertTrue(lifecycle:IsBuildCurrent(firstBuild))
    local secondBuild = lifecycle:BeginBuild(true)
    Harness.assertTrue(lifecycle:IsBuildCurrent(secondBuild))
    Harness.assertFalse(lifecycle:IsBuildCurrent(firstBuild))
  end)

  Harness.test("quest changes only prevent route restoration when reconciliation changed it", function()
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local frame = { buildingRoute = true }

    Harness.assertFalse(lifecycle:MarkRouteChangedDuringBuild(frame, "route-a", "route-a"))
    Harness.assertNil(frame.routeBuildStateChangedDuringBuild,
      "an unrelated quest-state delta must not discard the previous route")
    Harness.assertTrue(lifecycle:ShouldRestorePreviousRoute(
      "stale", false, frame.routeBuildStateChangedDuringBuild))

    Harness.assertTrue(lifecycle:MarkRouteChangedDuringBuild(frame, "route-a", "route-b"))
    Harness.assertTrue(frame.routeBuildStateChangedDuringBuild,
      "a confirmed planned action must preserve its in-place route reconciliation")
    Harness.assertFalse(lifecycle:ShouldRestorePreviousRoute(
      "stale", false, frame.routeBuildStateChangedDuringBuild))
  end)

  Harness.test("stale optimization restores the last visible route only when reconciliation empties it", function()
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local visibleRoute = {
      { routeKey = "quest-objective:621:1" },
      { routeKey = "quest-objective:700:1" },
    }

    Harness.assertTrue(lifecycle:ShouldRestoreVisibleRoute(
      "stale", {}, visibleRoute))
    Harness.assertFalse(lifecycle:ShouldRestoreVisibleRoute(
      "stale", { { routeKey = "quest-objective:700:1" } }, visibleRoute),
      "an already retained route is not replaced")
    Harness.assertFalse(lifecycle:ShouldRestoreVisibleRoute(
      "cancelled", {}, visibleRoute),
      "manual cancellation keeps its existing behavior")
    Harness.assertFalse(lifecycle:ShouldRestoreVisibleRoute(
      "stale", {}, {}),
      "an empty prior route is not restored")
  end)

  Harness.test("stale optimization restores confirmed objective progress, including an empty route", function()
    local lifecycle = ToDo.RouteBuildLifecycle.New()

    Harness.assertTrue(lifecycle:ShouldRestoreReconciledRoute(
      "stale", true, { routeSteps = {} }))
    Harness.assertFalse(lifecycle:ShouldRestoreReconciledRoute(
      "stale", false, { routeSteps = {} }))
    Harness.assertFalse(lifecycle:ShouldRestoreReconciledRoute(
      "cancelled", true, { routeSteps = {} }))
    Harness.assertFalse(lifecycle:ShouldRestoreReconciledRoute(
      "stale", true, nil))
  end)

  Harness.test("stale optimization keeps remaining tasks after a kill objective completes", function()
    Harness.assertTrue(confirmationLoaded, confirmationLoadError)
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local route = {
      {
        kind = "objective",
        questID = 9001,
        questObjectiveIndex = 1,
        objectiveText = "Kill Captain Stillwater",
        objectiveCurrent = 0,
        objectiveRequired = 1,
        routeKey = "quest-objective:9001:1",
      },
      {
        kind = "objective",
        questID = 9002,
        questObjectiveIndex = 1,
        objectiveText = "Complete the next task",
        routeKey = "quest-objective:9002:1",
      },
    }

    local remaining, _, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
      route, 1, {
        status = "confirmed",
        expected = { type = "completeQuestObjective", questID = 9001 },
      }, {})
    Harness.assertTrue(applied)
    Harness.assertEqual(1, #remaining)
    Harness.assertEqual("quest-objective:9002:1", remaining[1].routeKey)
    Harness.assertTrue(lifecycle:ShouldRestoreReconciledRoute(
      "stale", true, { routeSteps = remaining }))
  end)

  Harness.test("a build cancelled on its draft restores the previous goal route with event progress", function()
    Harness.assertTrue(confirmationLoaded, confirmationLoadError)
    local function key(step) return step and step.routeKey end
    local goalSearch = { status = "complete", exact = true }
    local previous = {
      { kind = "objective", questID = 9001, questObjectiveIndex = 1,
        objectiveText = "Kill Captain Stillwater", objectiveCurrent = 0,
        objectiveRequired = 1, routeKey = "quest-objective:9001:1" },
      { kind = "objective", questID = 9002, questObjectiveIndex = 1,
        objectiveText = "Bandanas: 2/8", objectiveCurrent = 2,
        objectiveRequired = 8, routeKey = "quest-objective:9002:1" },
      -- Found by the earlier goal search; never part of the draft.
      { kind = "availableQuest", questID = 9003, routeKey = "quest-accept:9003" },
      goalSearch = goalSearch,
    }
    local draft = {
      { kind = "objective", questID = 9002, questObjectiveIndex = 1,
        objectiveText = "Bandanas: 2/8", objectiveCurrent = 2,
        objectiveRequired = 8, routeKey = "quest-objective:9002:1" },
      { kind = "objective", questID = 9001, questObjectiveIndex = 1,
        objectiveText = "Kill Captain Stillwater", objectiveCurrent = 0,
        objectiveRequired = 1, routeKey = "quest-objective:9001:1" },
      routeBuildGoalUnverified = true,
    }
    local draftKeys = { ["quest-objective:9001:1"] = true, ["quest-objective:9002:1"] = true }

    -- Killing the captain during the search completes 9001 on the draft.
    local edited, _, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
      draft, 2, {
        status = "confirmed",
        expected = { type = "completeQuestObjective", questID = 9001 },
      }, {})
    Harness.assertTrue(applied)
    edited[1].objectiveCurrent = 3
    edited[1].objectiveText = "Bandanas: 3/8"

    local restored, activeIndex = ToDo.RouteBuildLifecycle.ReconcileGoalRoute(
      previous, 2, edited, draftKeys, key)
    Harness.assertNotNil(restored, "the previous goal route replaces the draft")
    Harness.assertEqual(goalSearch, restored.goalSearch)
    Harness.assertEqual(2, #restored)
    Harness.assertEqual("quest-objective:9002:1", restored[1].routeKey)
    Harness.assertEqual(3, restored[1].objectiveCurrent)
    Harness.assertEqual("Bandanas: 3/8", restored[1].objectiveText)
    Harness.assertEqual("quest-accept:9003", restored[2].routeKey,
      "goal-search tasks outside the draft are kept")
    Harness.assertEqual(1, activeIndex)

    edited.routeBuildGoalUnverified = nil
    Harness.assertEqual(nil, ToDo.RouteBuildLifecycle.ReconcileGoalRoute(
      previous, 2, edited, draftKeys, key), "a goal route on screen is kept as is")
  end)

  Harness.test("refreshes during a build are coalesced and survive until finish", function()
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local buildGeneration = lifecycle:BeginBuild(true)
    local firstEvent = lifecycle:ScheduleRefresh()
    lifecycle:QueueRefresh(false, "QUEST_LOG_UPDATE")
    local secondEvent = lifecycle:ScheduleRefresh()
    lifecycle:QueueRefresh(true, "QUEST_TURNED_IN")

    Harness.assertTrue(lifecycle:IsRefreshCurrent(secondEvent))
    Harness.assertFalse(lifecycle:IsRefreshCurrent(firstEvent))
    Harness.assertTrue(lifecycle:IsBuildCurrent(buildGeneration))

    local pending = lifecycle:TakePendingRefresh()
    Harness.assertTrue(pending.forceRebuild)
    Harness.assertEqual("QUEST_TURNED_IN", pending.trigger)
    Harness.assertNil(lifecycle:TakePendingRefresh())
  end)

  Harness.test("turn-in does not rebuild for a known skipped low-level quest", function()
    Harness.assertTrue(availabilityLoaded, availabilityLoadError)
    Harness.assertTrue(confirmationLoaded, confirmationLoadError)

    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 1, 12, 13 } end,
      GetQuest = function(_, questID)
        return ({
          [1] = { requiredLevel = 1, level = 1 },
          [12] = { requiredLevel = 1, level = 12 },
          [13] = { requiredLevel = 1, level = 13, preQuestSingle = { 12 } },
        })[questID]
      end,
    })
    local client = fixtures.FakeWoWClient.new({
      level = 50,
      quests = { [12] = { active = true } },
    })
    local state = ToDo.ActionState.Create({
      level = 50,
      faction = "Alliance",
      activeQuests = { [12] = true },
    })
    local initialAvailability = provider:Evaluate(state)
    Harness.assertTrue(initialAvailability.available[1],
      "the level-1 quest is known to the availability evaluation")
    Harness.assertFalse(initialAvailability.available[13],
      "the follow-up is not yet available before the hand-in")

    local route = {
      { kind = "availableQuest", questID = 13, routeKey = "quest-accept:13" },
    }
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local buildCount = 0
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = ToDo.RouteEventPolicy,
      enabled = function()
        return { questSources = true, availableQuests = true, hasRouteSources = true }
      end,
      canRun = function() return true end,
      isBuilding = function() return false end,
      after = function(delay, callback)
        client:After(delay, callback)
        return true
      end,
      delay = 2,
      build = function() buildCount = buildCount + 1 end,
    })

    client:On("QUEST_REMOVED", function()
      coordinator:Schedule(false, "QUEST_REMOVED")
    end)
    client:On("QUEST_TURNED_IN", function(_, questID)
      state = ToDo.ActionState.Reduce(state, {
        type = "turnInQuest",
        questID = questID,
      })
      local projectedAvailability = provider:Evaluate(state)
      local unexpected = ToDo.RouteActionConfirmation.FindUnexpectedAvailableQuestIDs(
        initialAvailability, projectedAvailability, route)
      Harness.assertTrue(not unexpected[1],
        "the already-evaluated low-level quest stays intentionally skipped")
      Harness.assertTrue(not unexpected[13],
        "the newly available follow-up is already represented by the plan")
      Harness.assertNil(next(unexpected),
        "known availability and planned continuations are not unexpected")
      coordinator:CancelPendingRefresh("QUEST_TURNED_IN")
    end)

    client:TurnInQuest(12)
    Harness.assertTrue(client:RunNextTimer())
    Harness.assertEqual(0, buildCount,
      "a planned turn-in and a previously evaluated skipped quest do not rebuild")

    local availabilityWithNewQuest = {
      available = { [1] = true, [13] = true, [99] = true },
    }
    local unexpected = ToDo.RouteActionConfirmation.FindUnexpectedAvailableQuestIDs(
      initialAvailability, availabilityWithNewQuest, route)
    Harness.assertTrue(unexpected[99],
      "a genuinely new, unplanned unlock remains detectable")
  end)

  Harness.test("player turn-ins preserve standalone and chained route plans", function()
    Harness.assertTrue(coordinatorLoaded, coordinatorLoadError)
    Harness.assertTrue(confirmationLoaded, confirmationLoadError)

    local function playThroughTurnIn(questID, plannedContinuation)
      local client = fixtures.FakeWoWClient.new({
        quests = { [questID] = { active = true } },
        questObjectives = {
          [questID] = {
            [1] = { current = 0, required = 1, text = "Complete the objective" },
          },
        },
      })
      local route = {
        {
          kind = "objective",
          questID = questID,
          questObjectiveIndex = 1,
          objectiveRequired = 1,
          routeKey = "quest-objective:" .. tostring(questID) .. ":1",
        },
        {
          kind = "turnin",
          questID = questID,
          routeKey = "quest-turnin:" .. tostring(questID),
        },
      }
      for _, step in ipairs(plannedContinuation) do
        route[#route + 1] = step
      end
      local activeStepIndex = 1
      local tracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
      Harness.assertTrue(tracker:Prime(client))
      local buildCount = 0
      local coordinator = ToDo.RouteRefreshCoordinator.New({
        lifecycle = ToDo.RouteBuildLifecycle.New(),
        policy = ToDo.RouteEventPolicy,
        enabled = function()
          return { questSources = true, availableQuests = true, hasRouteSources = true }
        end,
        canRun = function() return true end,
        isBuilding = function() return false end,
        after = function(delay, callback)
          client:After(delay, callback)
          return true
        end,
        delay = 2,
        build = function() buildCount = buildCount + 1 end,
      })

      local function onPlayerEvent(eventName, eventQuestID)
        local changed, diff = tracker:ObserveEvent(eventName, client, eventQuestID)
        if eventName == "QUEST_REMOVED" then
          coordinator:OnEvent(eventName, false, eventName, changed, diff)
          return
        end
        local result = ToDo.RouteActionConfirmation.ObserveQuest(
          route[activeStepIndex], eventName, eventQuestID, diff, tracker.snapshot)
        if type(result) == "table" and result.status == "confirmed" then
          local updated, nextIndex, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
            route, activeStepIndex, result)
          if applied then
            route, activeStepIndex = updated, nextIndex
            if eventName == "QUEST_TURNED_IN" then
              coordinator:CancelPendingRefresh()
            end
            return
          end
        end
        coordinator:OnEvent(eventName, false, eventName, changed, diff)
      end

      for _, eventName in ipairs({
        "QUEST_WATCH_UPDATE", "QUEST_LOG_UPDATE", "QUEST_REMOVED", "QUEST_TURNED_IN",
      }) do
        client:On(eventName, onPlayerEvent)
      end

      client:CompleteQuestObjective(questID, 1, 1)
      Harness.assertEqual("turnin", route[activeStepIndex].kind,
        "the completed objective advances the existing route to its hand-in")

      client:TurnInQuest(questID)
      Harness.assertEqual(0, client:PendingTimerCount(),
        "quest state changes must not schedule route rebuilds")
      Harness.assertEqual(0, buildCount,
        "quest completion and turn-in must preserve the initial route")
      Harness.assertEqual(#plannedContinuation, #route,
        "the remaining planned tasks should stay on the route")
      for index, plannedStep in ipairs(plannedContinuation) do
        Harness.assertEqual(plannedStep.routeKey, route[index].routeKey)
      end
    end

    playThroughTurnIn(95534, {
      {
        kind = "availableQuest",
        questID = 802,
        routeKey = "quest-accept:802",
      },
    })
    playThroughTurnIn(12, {
      {
        kind = "availableQuest",
        questID = 13,
        routeKey = "quest-accept:13",
      },
      {
        kind = "objective",
        questID = 13,
        routeKey = "quest-objective:13:1",
        futureQuestStage = true,
        plannedForAvailableQuestID = 13,
      },
      {
        kind = "turnin",
        questID = 13,
        routeKey = "quest-turnin:13",
        futureQuestStage = true,
        plannedForAvailableQuestID = 13,
      },
      {
        kind = "availableQuest",
        questID = 14,
        routeKey = "quest-accept:14",
      },
    })
  end)

  Harness.test("fake WoW client actions update state without a second route build", function()
    Harness.assertTrue(coordinatorLoaded, coordinatorLoadError)
    Harness.assertTrue(stateLoaded, stateLoadError)
    Harness.assertTrue(availabilityLoaded, availabilityLoadError)

    local client = fixtures.FakeWoWClient.new({
      level = 20,
      quests = { [801] = { active = true } },
    })
    ToDo.Ports.Reset()
    ToDo.Ports.Set("wow", client)
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 801, 802, 803 } end,
      GetQuest = function(_, questID)
        return ({
          [801] = { requiredLevel = 1, level = 1 },
          [802] = { requiredLevel = 1, level = 1, preQuestSingle = { 801 } },
          [803] = { requiredLevel = 25, level = 25 },
        })[questID]
      end,
    })
    local state = ToDo.ActionState.Create({
      level = 20,
      faction = "Alliance",
      activeQuests = { [801] = true },
    })
    local isBuilding, buildCount = false, 1
    local routes, logs = {}, {}
    local coordinator
    coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = ToDo.RouteEventPolicy,
      enabled = function()
        return { questSources = true, availableQuests = true, hasRouteSources = true }
      end,
      canRun = function() return true end,
      isBuilding = function() return isBuilding end,
      after = function(delay, callback) return ToDo.Ports.After(delay, callback) end,
      delay = 2,
      log = function(trigger, outcome)
        logs[#logs + 1] = trigger .. ":" .. outcome
      end,
      build = function(_, trigger)
        buildCount = buildCount + 1
        lifecycle:BeginBuild(true)
        isBuilding = true
        routes[#routes + 1] = provider:Evaluate(state).questIDs
        if buildCount == 1 then
          client:LevelUp(25)
        end
        lifecycle:ResumeBuild()
        isBuilding = false
        coordinator:AfterBuild()
      end,
    })
    routes[1] = provider:Evaluate(state).questIDs

    client:On("QUEST_TURNED_IN", function(_, questID)
      state = ToDo.ActionState.Reduce(state, {
        type = "turnInQuest",
        questID = questID,
      })
      coordinator:OnEvent("QUEST_TURNED_IN", false, "Quest turned in", true, {
        addedQuestIDs = {},
        removedQuestIDs = { [questID] = true },
        changedQuestIDs = { [questID] = true },
        quests = {},
        objectives = {},
      })
    end)
    client:On("PLAYER_LEVEL_UP", function(_, level)
      state = ToDo.ActionState.Reduce(state, {
        type = "levelUp",
        level = level,
      })
      coordinator:OnEvent("PLAYER_LEVEL_UP", false, "Player leveled up")
    end)

    client:TurnInQuest(801)
    client:LevelUp(25)
    Harness.assertEqual(0, client:PendingTimerCount())
    Harness.assertEqual(1, buildCount)
    Harness.assertEqual(25, state.level)
    Harness.assertEqual(1, #routes)
    Harness.assertTrue(#logs == 0,
      "runtime quest and level events should not queue automatic route builds")
  end)
end
