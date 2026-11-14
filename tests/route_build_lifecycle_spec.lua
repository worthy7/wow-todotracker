return function(Harness, fixtures, loadAddonChunk)
  local ToDo = {}
  loadAddonChunk("IntegrationPorts.lua", ToDo)
  loadAddonChunk("RouteEventPolicy.lua", ToDo)
  local loaded, loadError = pcall(loadAddonChunk, "RouteBuildLifecycle.lua", ToDo)
  local coordinatorLoaded, coordinatorLoadError =
    pcall(loadAddonChunk, "RouteRefreshCoordinator.lua", ToDo)
  local stateLoaded, stateLoadError =
    pcall(loadAddonChunk, "SimulationState.lua", ToDo)
  local availabilityLoaded, availabilityLoadError =
    pcall(loadAddonChunk, "QuestAvailability.lua", ToDo)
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

  Harness.test("automatic route events respect the auto-rebuild preference", function()
    Harness.assertTrue(coordinatorLoaded, coordinatorLoadError)
    local autoRebuild = false
    local callbacks = {}
    local buildCount = 0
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
    Harness.assertTrue(coordinator:OnEvent("QUEST_ACCEPTED"))
    Harness.assertEqual(1, #callbacks)
    callbacks[1]()
    Harness.assertEqual(1, buildCount)

    Harness.assertTrue(coordinator:OnEvent("QUEST_TURNED_IN"))
    autoRebuild = false
    callbacks[2]()
    Harness.assertEqual(1, buildCount)
  end)

  Harness.test("a newer route build invalidates old background work", function()
    local lifecycle = ToDo.RouteBuildLifecycle.New()
    local firstBuild = lifecycle:BeginBuild(false)
    Harness.assertTrue(lifecycle:IsBuildCurrent(firstBuild))
    local secondBuild = lifecycle:BeginBuild(true)
    Harness.assertTrue(lifecycle:IsBuildCurrent(secondBuild))
    Harness.assertFalse(lifecycle:IsBuildCurrent(firstBuild))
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

  Harness.test("fake WoW client actions queue a second build after turn-in and level-up", function()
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
    local state = ToDo.SimulationState.Create({
      level = 20,
      faction = "Alliance",
      activeQuests = { [801] = true },
    })
    local isBuilding, buildCount = false, 0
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

    client:On("QUEST_TURNED_IN", function(_, questID)
      state = ToDo.SimulationState.Reduce(state, {
        type = "turnInQuest",
        questID = questID,
      })
      coordinator:OnEvent("QUEST_TURNED_IN", false, "Quest turned in")
    end)
    client:On("PLAYER_LEVEL_UP", function(_, level)
      state = ToDo.SimulationState.Reduce(state, {
        type = "levelUp",
        level = level,
      })
      coordinator:OnEvent("PLAYER_LEVEL_UP", false, "Player leveled up")
    end)

    client:TurnInQuest(801)
    Harness.assertEqual(1, client:PendingTimerCount())
    Harness.assertTrue(client:RunNextTimer())
    Harness.assertEqual(1, buildCount)
    Harness.assertEqual(25, state.level)
    Harness.assertEqual(1, #routes[1])
    Harness.assertEqual(802, routes[1][1])
    Harness.assertEqual(1, client:PendingTimerCount(),
      "the level-up refresh during the build must be replayed after build completion")

    Harness.assertTrue(client:RunNextTimer())
    Harness.assertEqual(2, buildCount)
    Harness.assertEqual(2, #routes[2])
    Harness.assertEqual(802, routes[2][1])
    Harness.assertEqual(803, routes[2][2])
    Harness.assertEqual(0, client:PendingTimerCount())
    Harness.assertTrue(#logs > 0)
  end)
end
