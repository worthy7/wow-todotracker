return function(Harness, ToDo, questieDB, mapwise, testStates)
  return {
    {
      name = "level-one real QuestieDB plan reaches level four and empties",
      callback = function()
        local projection = ToDo.QuestXPProjection
        local xpState, xpError = projection.CreateState(1, 0, 400, 60)
        Harness.assertNotNil(xpState, xpError)
        local fixture = testStates.load_default_human_paladin_state({
          mapPosition = { mapID = 1429, x = 0.5, y = 0.5, zone = "Elwynn Forest" },
          xpState = xpState,
        })
        local state = ToDo.ActionState.Create(fixture.plannerState)
        local plan = {
          goals = {
            { id = 1, type = ToDo.GoalModel.TYPE_LEVEL, target = 4 },
          },
        }

        local questieDBModule = {}
        function questieDBModule.GetQuest(questID)
          local name = questieDB.Quest.Get(questID, "name")
          if type(name) ~= "string" then return nil end
          return { name = name }
        end
        local availability = ToDo.QuestAvailability.FromQuestie(
          questieDBModule, questieDB, { availableQuestLevelGap = 5 })
        local identityOK, identityError =
          ToDo.GoalQuestDiscovery.IdentityMasks(state, {}, questieDB)
        Harness.assertTrue(identityOK, identityError)

        local candidateByID = {}
        for level = 1, 3 do
          local projectedState = ToDo.ActionState.Create(state)
          projectedState.level = level
          local evaluated = availability:Evaluate(projectedState)
          for _, questID in ipairs(evaluated.questIDs) do
            if not candidateByID[questID] then
              local baseXP, questLevel =
                ToDo.QuestieSources.QuestXPReward(questID)
              if baseXP and questLevel then
                candidateByID[questID] = {
                  id = questID,
                  name = questieDB.Quest.Get(questID, "name"),
                  quest = availability:GetQuest(questID),
                  baseXP = baseXP,
                  level = questLevel,
                  availableAtLevel = level,
                }
              end
            end
          end
        end

        local candidatesByLevel = { {}, {}, {} }
        for _, candidate in pairs(candidateByID) do
          local adjustedXP = projection.AdjustReward(
            candidate.baseXP, candidate.level, candidate.availableAtLevel, 60)
          candidate.adjustedXP = adjustedXP or 0
          local points =
            ToDo.QuestieSources.QuestFinisherPoints(mapwise, candidate.id)
          if candidate.adjustedXP > 0 and type(points) == "table" and #points > 0 then
            candidate.point = points[1]
            local group = candidatesByLevel[candidate.availableAtLevel]
            if group then group[#group + 1] = candidate end
          end
        end

        local candidates = {}
        for level = 1, 3 do
          local group = candidatesByLevel[level]
          table.sort(group, function(first, second)
            if first.adjustedXP ~= second.adjustedXP then
              return first.adjustedXP > second.adjustedXP
            end
            return first.id < second.id
          end)
          for index = 1, math.min(6, #group) do
            local candidate = group[index]
            candidates[#candidates + 1] = candidate
          end
        end
        table.sort(candidates, function(first, second) return first.id < second.id end)
        Harness.assertTrue(#candidates > 0,
          "real QuestieDB has available low-level quests with XP and finisher points")

        local function questStages(candidate)
          local prefix = "real-quest:" .. tostring(candidate.id)
          local acceptKey = prefix .. ":accept"
          local objectiveKey = prefix .. ":objective"
          return {
            {
              kind = "availableQuest",
              questID = candidate.id,
              questTitle = candidate.name,
              quest = candidate.quest,
              goalAvailabilityQuestID = candidate.id,
              routeKey = acceptKey,
              point = candidate.point,
            },
            {
              kind = "objective",
              questID = candidate.id,
              questTitle = candidate.name,
              questObjectiveIndex = 1,
              objectiveCurrent = 0,
              objectiveRequired = 1,
              routeKey = objectiveKey,
              requiredStopKeys = { acceptKey },
              point = candidate.point,
            },
            {
              kind = "turnin",
              questID = candidate.id,
              questTitle = candidate.name,
              questXPBase = candidate.baseXP,
              questXPLevel = candidate.level,
              routeKey = prefix .. ":turnin",
              requiredStopKeys = { objectiveKey },
              point = candidate.point,
            },
          }
        end

        local route, initialAvailability, discovered = {}, { available = {} }, {}
        for _, candidate in ipairs(candidates) do
          local availableAtStart = candidate.availableAtLevel == 1
          initialAvailability.available[candidate.id] = availableAtStart
          if availableAtStart then
            discovered[candidate.id] = true
            for _, stop in ipairs(questStages(candidate)) do
              route[#route + 1] = stop
            end
          end
        end

        local function discoverStops(projectedState, previousAvailability)
          local evaluated = availability:Evaluate(projectedState)
          local currentAvailability, newStops = {}, {}
          for _, candidate in ipairs(candidates) do
            local questID = candidate.id
            local availableNow = evaluated.available[questID] == true
            currentAvailability[questID] = availableNow
            if availableNow and not previousAvailability.available[questID]
              and not discovered[questID] then
              discovered[questID] = true
              for _, stop in ipairs(questStages(candidate)) do
                newStops[#newStops + 1] = stop
              end
            end
          end
          return newStops, { available = currentAvailability }
        end

        local origin, originError =
          ToDo.RouteGeometry.World(1429, 0.5, 0.5, "Elwynn Forest")
        Harness.assertNotNil(origin, originError)
        local planned, searchInfo, searchError = ToDo.GoalPlanner.SearchRoute(
          route, plan, state, origin, function() return 1 end, {
            initialAvailability = initialAvailability,
            discoverStops = discoverStops,
          })
        Harness.assertNotNil(planned, searchError)
        Harness.assertTrue(searchInfo.status == "optimalWithinCandidates"
          or searchInfo.status == "verifiedFallback",
          "the real-data route is an optimal search result or a verified fallback")
        Harness.assertTrue(searchInfo.discoveredQuestCount > 0,
          "level progression dynamically unlocks additional real QuestieDB quests")
        Harness.assertTrue(#planned > 0, "the level goal requires planned quest actions")

        local simulatedState = ToDo.ActionState.Create(state)
        local simulatedXP = xpState
        for _, stop in ipairs(planned) do
          local nextState, nextXP, _, actionError =
            ToDo.GoalPlanner.ApplyStop(simulatedState, stop, simulatedXP)
          Harness.assertNotNil(nextState, actionError)
          simulatedState, simulatedXP = nextState, nextXP
          if stop.kind == "turnin" then
            Harness.assertTrue(simulatedState.completedQuests[stop.questID],
              "turn-in simulation completes the real QuestieDB quest")
          end
        end

        local evaluation = ToDo.GoalModel.EvaluatePlan(plan, simulatedState)
        Harness.assertTrue(evaluation.complete)
        Harness.assertTrue(simulatedState.level >= 4,
          "real QuestieDB rewards reach or exceed the level-four goal")
        local remaining, remainingEvaluation, trimError =
          ToDo.GoalPlanner.TrimRoute(planned, plan, simulatedState, simulatedXP)
        Harness.assertNil(trimError)
        Harness.assertTrue(remainingEvaluation.complete)
        Harness.assertEqual(0, #remaining,
          "a completed level goal has no remaining plan steps")

        io.write("PLAN real QuestieDB level 1 -> 4:\n")
        for index, stop in ipairs(planned) do
          io.write(string.format("  %d. #%d %s - %s\n", index,
            stop.questID, tostring(stop.questTitle), tostring(stop.kind)))
        end
        io.write(string.format(
          "PLAN result: level %d; remaining steps: %d.\n",
          simulatedState.level, #remaining))
      end,
    },
  }
end
