return function(Harness, ToDo, testStates, stateName)
  Harness.test(
      "Real quest data: Task List ordering profile: " .. stateName,
      function()
    local fixture = testStates.load_state(stateName)
    local previousWow = ToDo.Ports.Get("wow")
    local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
    local previousLogDiagnostic = ToDo.LogDiagnostic
    local orderingStartedAt, orderingCompletedAt
    local timerCallbacks = 0
    local maxTimerCallbackCpuMs, slowestTimerCallback = 0, 0
    local slowestTimerCallbackStage = "unknown"
    local maxTimerCallbackByStage = {}

    ToDo.LogDiagnostic = function(source, message)
      if source == "Task list ordering" then
        message = tostring(message)
        io.write("[Task List profile] ", message, "\n")
        if message:find("^Started mode=") then
          orderingStartedAt = os.clock()
        elseif message:find("^Completed mode=") then
          orderingCompletedAt = os.clock()
        end
      elseif type(source) == "string" and source:lower():find("task list", 1, true) then
        io.write("[Task List profile] ", source, ": ", tostring(message), "\n")
        if type(previousLogDiagnostic) == "function" then
          return previousLogDiagnostic(source, message)
        end
      elseif type(previousLogDiagnostic) == "function" then
        return previousLogDiagnostic(source, message)
      end
      return true
    end

    local ok, failure = pcall(function()
      local snapshot = fixture.snapshot
      local xpState = snapshot.xpState
      Harness.assertTrue(type(xpState) == "table"
          and tonumber(xpState.xp) ~= nil
          and tonumber(xpState.maxLevel) ~= nil,
        "the named state has no captured XP projection")
      local playerLevel = tonumber(snapshot.level or xpState.level)
      local currentXP = tonumber(xpState.xp)
      local maxPlayerLevel = tonumber(xpState.maxLevel)
      Harness.assertTrue(playerLevel ~= nil,
        "the named state has no player level for XP projection")
      fixture.client.debugprofilestop = function()
        return os.clock() * 1000
      end
      fixture.client.UnitLevel = function() return playerLevel end
      fixture.client.UnitXP = function() return currentXP end
      fixture.client.UnitXPMax = function()
        return ToDo.QuestXPProjection.XPToNextLevel(playerLevel) or 0
      end
      fixture.client.GetMaxPlayerLevel = function() return maxPlayerLevel end
      ToDo.Ports.Set("wow", fixture.client)
      local settings = ToDo.RouteSourceCache.Clone(
        snapshot.plannerSettings or {})
      settings.taskListOrdering = "nearest"
      ToDo.RouteAnalysis.InitializeSavedVariables(settings)
      local catalogStartedAt = os.clock()
      local catalogReady, catalogStatus = ToDo.MasterDataCatalog.Initialize()
      Harness.assertTrue(catalogReady,
        "master data catalog initialization failed: " .. tostring(catalogStatus))
      local catalogCpuMs = (os.clock() - catalogStartedAt) * 1000

      local loadStartedAt = os.clock()
      local loadCallStartedAt = os.clock()
      local started, startError = ToDo.LoadTaskList()
      local loadCallCpuMs = (os.clock() - loadCallStartedAt) * 1000
      Harness.assertTrue(started, tostring(startError))
      while ToDo._taskListLoadJob or ToDo._taskListTravelModelJob
        or ToDo._taskListOrderingJob do
        timerCallbacks = timerCallbacks + 1
        Harness.assertTrue(timerCallbacks <= 200000,
          "Task List profiling exceeded the timer callback limit")
        local stage = type(ToDo._taskListLoadJob) == "table"
          and ToDo._taskListLoadJob.stage
          or type(ToDo._taskListTravelModelJob) == "table" and "travel-model"
          or type(ToDo._taskListOrderingJob) == "table" and "ordering"
          or "unknown"
        local callbackStartedAt = os.clock()
        local advanced = fixture.client:RunNextTimer()
        local callbackCpuMs = (os.clock() - callbackStartedAt) * 1000
        maxTimerCallbackByStage[stage] = math.max(
          maxTimerCallbackByStage[stage] or 0, callbackCpuMs)
        if callbackCpuMs > maxTimerCallbackCpuMs then
          maxTimerCallbackCpuMs = callbackCpuMs
          slowestTimerCallback = timerCallbacks
          slowestTimerCallbackStage = stage
        end
        Harness.assertTrue(advanced,
          "Task List profiling stopped with unfinished work and no timer")
      end
      local loadCpuMs = (os.clock() - loadStartedAt) * 1000

      local sourceTasks = ToDo._taskListSourceTasks
      local orderedTasks = ToDo._taskListSteps
      Harness.assertTrue(type(sourceTasks) == "table" and #sourceTasks > 0,
        "the named state produced no Task List source tasks")
      Harness.assertTrue(type(orderedTasks) == "table",
        "the named state did not publish its ordered task list")
      if stateName == "97536" then
        local snapshot = ToDo.RoutePlannerInputSnapshot.Get()
        local context = type(snapshot) == "table" and snapshot.planningContext
        local foundObjective = false
        for _, row in ipairs(type(context) == "table"
            and context.unmappedRows or {}) do
          local task = type(row) == "table" and row.task
          if type(task) == "table" and task.questID == 97536
            and task.kind == "objective" then
            foundObjective = true
            break
          end
        end
        Harness.assertTrue(foundObjective,
          "the active quest's unmapped objective remains in the loaded Task List snapshot")
      end
      Harness.assertNotNil(orderingStartedAt,
        "the ordering start diagnostic was not emitted")
      Harness.assertNotNil(orderingCompletedAt,
        "the ordering completion diagnostic was not emitted")
      io.write(string.format(
        "[Task List profile] state=%s sourceTasks=%d orderedTasks=%d timerCallbacks=%d catalogCpu=%.1f ms loadCpu=%.1f ms loadCallCpu=%.1f ms maxTimerCallbackCpu=%.1f ms at=%d stage=%s maxSnapshotCallback=%.1f ms maxTravelCallback=%.1f ms maxOrderingCallback=%.1f ms orderingCpu=%.1f ms\n",
        stateName, #sourceTasks, #orderedTasks, timerCallbacks, catalogCpuMs,
        loadCpuMs, loadCallCpuMs, maxTimerCallbackCpuMs, slowestTimerCallback,
        slowestTimerCallbackStage, maxTimerCallbackByStage.snapshot or 0,
        maxTimerCallbackByStage.travel or maxTimerCallbackByStage["travel-model"] or 0,
        maxTimerCallbackByStage.ordering or 0,
        math.max(0, orderingCompletedAt - orderingStartedAt) * 1000))
    end)

    if type(ToDo.StopTaskListQuestCompletionEstimate) == "function" then
      ToDo.StopTaskListQuestCompletionEstimate()
    end
    if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
      ToDo.StopNearestTaskListEstimateRefresh()
    end
    ToDo.Ports.Set("wow", previousWow)
    ToDo.LogDiagnostic = previousLogDiagnostic
    ToDo.RouteAnalysis.InitializeSavedVariables(previousSettings)
    if not ok then error(failure, 0) end
  end)
end
