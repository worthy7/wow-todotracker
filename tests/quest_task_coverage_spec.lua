local function taskKey(questID, objectiveIndex)
  return tostring(questID) .. ":" .. tostring(objectiveIndex)
end

return function(Harness, runtime)
  Harness.test("all Questie quest objectives are routeable", function()
    local settings = {
      planTarget = { mode = "allTasks", level = 1 },
      constraints = {
        minimumQuestXPPercent = 0,
        planningHorizonLevels = 60,
      },
    }
    runtime:get_state(TEST_STATE_EXPORTS.lvl50, { settings = settings })
    local addon = runtime._runtime.Addon()
    local questIDs = addon.QuestAvailability.FromPorts():GetQuestIDs()
    local expected, labels = {}, {}
    local goalCount = 0

    for _, rawQuestID in ipairs(questIDs) do
      local questID = tonumber(rawQuestID)
      local plan = addon.MasterDataCatalog.GetQuestTaskData(questID)
      local goals = type(plan) == "table" and type(plan.goals) == "table"
        and plan.goals or {}
      for goalIndex, goal in ipairs(goals) do
        local key = taskKey(questID, goalIndex)
        expected[key] = true
        labels[key] = type(goal) == "table" and goal.label or "Invalid quest goal"
        goalCount = goalCount + 1
      end
    end

    local routeable, explicitGaps, reasons, invalidStops = {}, {}, {}, {}
    local missingTotal = 0
    local function accountTask(target, task)
      local function account(questID, objectiveIndex)
        questID, objectiveIndex = tonumber(questID), tonumber(objectiveIndex)
        local key = questID and objectiveIndex and taskKey(questID, objectiveIndex)
        if key and expected[key] then target[key] = true end
      end
      account(task.questID, task.questObjectiveIndex)
      for _, alias in ipairs(task.parentQuestObjectiveAliases or {}) do
        account(alias.questID, alias.objectiveIndex)
      end
    end
    local batchSize = 500
    for first = 1, #questIDs, batchSize do
      local batch = {}
      for index = first, math.min(first + batchSize - 1, #questIDs) do
        batch[#batch + 1] = questIDs[index]
      end
      local stops, missing, collectError, unmapped =
        addon.QuestObjectiveProgress.CollectStops(
          addon.Ports.Get("mapwise"), {}, {}, function() end,
          { futureQuestIDs = batch })
      Harness.assertNotNil(stops, collectError)
      Harness.assertTrue(type(unmapped) == "table", "collector must return mapping gaps")
      missingTotal = missingTotal + (tonumber(missing) or 0)

      for _, stop in ipairs(stops) do
        if stop.kind == "objective" then
          if stop.noLocation == true
            or type(stop.points) == "table" and #stop.points > 0 then
            accountTask(routeable, stop)
          else
            invalidStops[#invalidStops + 1] = tostring(stop.questID)
              .. ":" .. tostring(stop.questObjectiveIndex)
          end
        end
      end
      for _, row in ipairs(unmapped) do
        local task = type(row) == "table" and row.task
        if type(task) == "table" and task.kind == "objective" then
          accountTask(explicitGaps, task)
          Harness.assertTrue(type(row.reason) == "string" and row.reason ~= "",
            "every unmapped objective must explain its mapping gap")
          local reason = type(row.reason) == "string" and row.reason or "No reason provided"
          local summary = reasons[reason]
          if not summary then
            summary = { count = 0, sample = row.title }
            reasons[reason] = summary
          end
          summary.count = summary.count + 1
        end
      end
      stops, unmapped, batch = nil, nil, nil
      collectgarbage("collect")
    end

    local unaccounted = {}
    for key in pairs(expected) do
      if not routeable[key] and not explicitGaps[key] then
        unaccounted[#unaccounted + 1] = key .. " | " .. tostring(labels[key])
      end
    end
    table.sort(unaccounted)
    local routeableCount, gapCount = 0, 0
    for _ in pairs(routeable) do routeableCount = routeableCount + 1 end
    for _ in pairs(explicitGaps) do gapCount = gapCount + 1 end

    io.write(string.format(
      "Quest-task coverage: %d quests, %d goals, %d routeable, %d explicit gaps, %d unaccounted, %d invalid task stops (collector missing=%d)\n",
      #questIDs, goalCount, routeableCount, gapCount, #unaccounted, #invalidStops,
      missingTotal))
    local rankedReasons = {}
    for reason, summary in pairs(reasons) do
      rankedReasons[#rankedReasons + 1] = {
        reason = reason,
        count = summary.count,
        sample = summary.sample,
      }
    end
    table.sort(rankedReasons, function(first, second)
      if first.count ~= second.count then return first.count > second.count end
      return first.reason < second.reason
    end)
    for index = 1, math.min(8, #rankedReasons) do
      local entry = rankedReasons[index]
      io.write(string.format("  gap %d (e.g. %s): %s\n",
        entry.count, tostring(entry.sample), entry.reason))
    end
    for index = 1, math.min(20, #unaccounted) do
      io.write("  unaccounted: ", unaccounted[index], "\n")
    end
    for index = 1, math.min(20, #invalidStops) do
      io.write("  invalid task stop: ", invalidStops[index], "\n")
    end

    Harness.assertEqual(0, #unaccounted,
      "every Questie quest goal must be accounted for")
    Harness.assertEqual(0, gapCount,
      "every Questie quest objective must have a routeable task")
    Harness.assertEqual(0, #invalidStops,
      "every emitted objective task must have a location or be location-free")
  end)
end
