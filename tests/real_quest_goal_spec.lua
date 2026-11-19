return function(Harness, ToDo, questieDB, mapwise, testStates)
  return {
    {
      name = "goal candidate preview replays planner branches through ApplyStop",
      callback = function()
        local state = ToDo.ActionState.Create({
          level = 1,
          faction = "Alliance",
          position = { mapID = 1, x = 0.1, y = 0.1 },
          simulationReady = true,
        })
        local plan = {
          constraints = { questLevelGap = 0 },
          goals = {
            { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 1 },
          },
        }
        local route = {
          {
            kind = "availableQuest",
            noLocation = true,
            routeKey = "quest:1:accept",
            questID = 1,
            questTitle = "Preview quest",
            questLevel = 1,
            questObjectiveTexts = { "Bring the item to the quest giver." },
          },
          {
            kind = "objective",
            routeKey = "quest:1:objective",
            questID = 1,
            questTitle = "Preview quest",
            questLevel = 1,
            questObjectiveIndex = 1,
            objectiveRequired = 1,
            requiredStopKeys = { "quest:1:accept" },
            points = {
              { c = 0, x = 0.2, y = 0.2, targetName = "Nearby objective" },
              { c = 0, x = 0.9, y = 0.9, targetName = "Distant objective" },
            },
          },
          {
            kind = "turnin",
            routeKey = "quest:1:turnin",
            questID = 1,
            questTitle = "Preview quest",
            questLevel = 1,
            requiredStopKeys = { "quest:1:objective" },
            point = { c = 0, x = 0.3, y = 0.3 },
          },
        }
        local function preview(prefix)
          local _, info, previewError = ToDo.GoalPlanner.SearchRoute(
            route, plan, state, { c = 0, x = 0.1, y = 0.1 },
            function(from, to) return math.abs(to.x - from.x) end, {
              candidatePreview = true,
              candidatePreviewPrefix = prefix,
              closestStopPoint = function(stop, from)
                local bestPoint, bestSeconds
                for _, point in ipairs(stop.points or {}) do
                  local seconds = math.abs(point.x - from.x)
                  if not bestSeconds or seconds < bestSeconds then
                    bestPoint, bestSeconds = point, seconds
                  end
                end
                return bestPoint, bestSeconds
              end,
            })
          Harness.assertNil(previewError)
          Harness.assertEqual("candidatePreview", info.status)
          return info.candidatePreview
        end

        local first = preview({})
        Harness.assertEqual(1, #first.candidates)
        Harness.assertEqual("quest:1:accept", first.candidates[1].routeKey)
        Harness.assertEqual("acceptQuest", first.candidates[1].actions[1].type)
        Harness.assertTrue(first.candidates[1].state.activeQuests[1])
        Harness.assertTrue(first.candidates[1].stop.noLocation)
        Harness.assertEqual(
          "Bring the item to the quest giver.",
          first.candidates[1].stop.questObjectiveTexts[1])
        Harness.assertEqual(0.1, first.candidates[1].point.x)

        local afterAccept = preview({
          { routeKey = "quest:1:accept", hearthstone = false },
        })
        Harness.assertTrue(afterAccept.state.activeQuests[1])
        Harness.assertEqual(1, #afterAccept.selectedPath)
        Harness.assertEqual(0.1, afterAccept.point.x)
        Harness.assertEqual("quest:1:objective", afterAccept.candidates[1].routeKey)
        Harness.assertEqual(0.2, afterAccept.candidates[1].stop.point.x)
        Harness.assertEqual("Nearby objective",
          afterAccept.candidates[1].stop.targetName)
        Harness.assertTrue(math.abs(
          afterAccept.candidates[1].estimatedTravelSeconds - 0.1) < 1e-9)
        Harness.assertEqual(0.2, afterAccept.candidates[1].point.x)

        local afterObjective = preview({
          { routeKey = "quest:1:accept", hearthstone = false },
          { routeKey = "quest:1:objective", hearthstone = false },
        })
        Harness.assertTrue(afterObjective.state.questObjectives[1][1].complete)
        Harness.assertEqual("quest:1:turnin", afterObjective.candidates[1].routeKey)
        Harness.assertTrue(math.abs(
          afterObjective.candidates[1].estimatedTravelSeconds - 0.1) < 1e-9)
        Harness.assertEqual(0.3, afterObjective.candidates[1].point.x)
      end,
    },
    {
      name = "Quest 78124 book item coordinates are retained by the Questie quest plan",
      callback = function()
        local questID, itemID = 78124, 409496
        local startedBy = questieDB.Quest.Get(questID, "startedBy")
        Harness.assertTrue(type(startedBy) == "table")
        local isBookStarter = false
        for _, starterKind in ipairs({ 2, 3 }) do
          for _, rawStarterID in ipairs(startedBy[starterKind] or {}) do
            if tonumber(rawStarterID) == itemID then isBookStarter = true end
          end
        end
        Harness.assertTrue(isBookStarter,
          "Questie identifies Nar'thalas Almanac as a quest starter")

        local plan, planError = ToDo.MasterDataCatalog.GetQuestTaskData(questID)
        Harness.assertTrue(type(plan) == "table", planError)
        local bookStarterPointFound = false
        for _, starter in ipairs(plan.starts or {}) do
          for _, point in ipairs(starter.positions or {}) do
            if tonumber(point.recordID) == itemID
              and tonumber(point.c or point.mapID)
              and tonumber(point.x) and tonumber(point.y) then
              bookStarterPointFound = true
            end
          end
        end
        Harness.assertTrue(bookStarterPointFound,
          "the normal quest plan retains Questie coordinates for the book starter")
      end,
    },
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
          constraints = { questLevelGap = 0 },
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
              questLevel = candidate.level,
              questTitle = candidate.name,
              quest = candidate.quest,
              goalAvailabilityQuestID = candidate.id,
              routeKey = acceptKey,
              point = candidate.point,
            },
            {
              kind = "objective",
              questID = candidate.id,
              questLevel = candidate.level,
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
              questLevel = candidate.level,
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
          ToDo.WorldContext.World(1429, 0.5, 0.5, "Elwynn Forest")
        Harness.assertNotNil(origin, originError)
        local planned, searchInfo, searchError = ToDo.GoalPlanner.SearchRoute(
          route, plan, state, origin, function() return 1 end, {
            initialAvailability = initialAvailability,
            discoverStops = discoverStops,
          })
        Harness.assertNotNil(planned, searchError)
        Harness.assertEqual("optimalWithinCandidates", searchInfo.status)
        Harness.assertTrue(searchInfo.exact)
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
    {
      name = "real QuestieDB quest actions follow the one-level simulated constraint",
      callback = function()
        local projection = ToDo.QuestXPProjection
        local xpState, xpError = projection.CreateState(1, 0, 400, 60)
        Harness.assertNotNil(xpState, xpError)
        local fixture = testStates.load_default_human_paladin_state({
          mapPosition = { mapID = 1429, x = 0.5, y = 0.5, zone = "Elwynn Forest" },
          xpState = xpState,
        })
        local state = ToDo.ActionState.Create(fixture.plannerState)
        state.xpState = xpState
        local questieDBModule = {}
        function questieDBModule.GetQuest(questID)
          local name = questieDB.Quest.Get(questID, "name")
          if type(name) ~= "string" then return nil end
          return { name = name }
        end
        local availability = ToDo.QuestAvailability.FromQuestie(
          questieDBModule, questieDB, { availableQuestLevelGap = 5 })
        local mapPoints = ToDo.QuestieSources
        local initialAvailability = availability:Evaluate(state)
        local outsideWindowQuest
        for _, questID in ipairs(initialAvailability.questIDs) do
          local quest = availability:GetQuest(questID)
          local questLevel = quest and tonumber(quest.questLevel)
          if questLevel and questLevel > 5 then
            outsideWindowQuest = { id = questID, questLevel = questLevel }
            break
          end
        end
        Harness.assertNotNil(outsideWindowQuest,
          "real QuestieDB exposes a quest beyond the level-one planning window")
        local inWindowStops, outOfWindowStops, maximumQuestLevel =
          ToDo.GoalPlanner.FilterStopsByPlanningHorizon({
            {
              kind = "availableQuest",
              questID = outsideWindowQuest.id,
              questLevel = outsideWindowQuest.questLevel,
            },
            {
              kind = "objective",
              questID = outsideWindowQuest.id,
              questLevel = outsideWindowQuest.questLevel,
            },
          }, { planningHorizonLevels = 4 }, state)
        Harness.assertEqual(5, maximumQuestLevel)
        Harness.assertEqual(0, #inWindowStops)
        Harness.assertEqual(2, #outOfWindowStops)
        local function candidateFor(questID, expectedQuestLevel, minXP, maxXP)
          local quest = availability:GetQuest(questID)
          local baseXP, xpLevel = mapPoints.QuestXPReward(questID)
          local questLevel = quest and tonumber(quest.questLevel)
          if not questLevel or expectedQuestLevel
            and questLevel ~= expectedQuestLevel then return nil end
          if not baseXP or not xpLevel then return nil end
          local adjustedXP = projection.AdjustReward(
            baseXP, xpLevel, state.level, 60)
          if minXP and (adjustedXP < minXP or adjustedXP >= maxXP) then return nil end
          local points = mapPoints.QuestFinisherPoints(mapwise, questID)
          if type(points) ~= "table" or #points == 0 then return nil end
          return {
            id = questID,
            name = quest.name or questieDB.Quest.Get(questID, "name"),
            quest = quest,
            questLevel = questLevel,
            baseXP = baseXP,
            xpLevel = xpLevel,
            point = points[1],
            adjustedXP = adjustedXP,
          }
        end
        local levelUpCandidate
        for _, questID in ipairs(initialAvailability.questIDs) do
          local quest = availability:GetQuest(questID)
          local questLevel = quest and tonumber(quest.questLevel)
          if questLevel and questLevel <= 2 and not levelUpCandidate then
            levelUpCandidate = candidateFor(questID, nil, 1, 1300)
          end
          if levelUpCandidate then break end
        end
        Harness.assertNotNil(levelUpCandidate,
          "real level-one QuestieDB quests can project one level-up")

        local levelTwoState = ToDo.ActionState.Create(state)
        levelTwoState.level = 2
        local availableAtLevelTwo = availability:Evaluate(levelTwoState)
        local levelTwoCandidate
        for _, questID in ipairs(availableAtLevelTwo.questIDs) do
          local quest = availability:GetQuest(questID)
          if quest and tonumber(quest.questLevel) == 2 then
            levelTwoCandidate = candidateFor(questID, 2)
            if levelTwoCandidate then break end
          end
        end
        Harness.assertNotNil(levelTwoCandidate,
          "real level-two QuestieDB quests are available to the simulated level-two Paladin")
        local initialXP = math.max(0, 400 - levelUpCandidate.adjustedXP)
        xpState, xpError = projection.CreateState(1, initialXP, 400, 60)
        Harness.assertNotNil(xpState, xpError)
        state.xpState = xpState

        local function questStages(candidate)
          local prefix = "questie-constraint:" .. tostring(candidate.id)
          local acceptKey = prefix .. ":accept"
          local objectiveKey = prefix .. ":objective"
          return {
            {
              kind = "availableQuest",
              questID = candidate.id,
              questLevel = candidate.questLevel,
              questTitle = candidate.name,
              quest = candidate.quest,
              goalAvailabilityQuestID = candidate.id,
              routeKey = acceptKey,
              point = candidate.point,
            },
            {
              kind = "objective",
              questID = candidate.id,
              questLevel = candidate.questLevel,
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
              questLevel = candidate.questLevel,
              questTitle = candidate.name,
              questXPBase = candidate.baseXP,
              questXPLevel = candidate.xpLevel,
              routeKey = prefix .. ":turnin",
              requiredStopKeys = { objectiveKey },
              point = candidate.point,
            },
          }
        end
        local origin, originError =
          ToDo.WorldContext.World(1429, 0.5, 0.5, "Elwynn Forest")
        Harness.assertNotNil(origin, originError)
        local function search(candidate, startState)
          return ToDo.GoalPlanner.SearchRoute(questStages(candidate), {
            constraints = { questLevelGap = 2 },
            planningHorizonLevels = 4,
            goals = {
              { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = candidate.id },
            },
          }, startState, origin, function() return 1 end, {
            initialAvailability = { available = { [candidate.id] = true } },
          })
        end

        local levelTwoRoute, _, levelTwoError =
          search(levelTwoCandidate, state)
        Harness.assertNotNil(levelTwoRoute, levelTwoError,
          "the one-level constraint admits a real level-two QuestieDB task at level one")

        local levelUpRoute, _, levelUpError = search(levelUpCandidate, state)
        Harness.assertNotNil(levelUpRoute, levelUpError)
        local simulatedState, simulatedXP = state, xpState
        for _, stop in ipairs(levelUpRoute) do
          local nextState, nextXP, _, applyError =
            ToDo.GoalPlanner.ApplyStop(simulatedState, stop, simulatedXP)
          Harness.assertNotNil(nextState, applyError)
          simulatedState, simulatedXP = nextState, nextXP
        end
        Harness.assertEqual(2, simulatedState.level,
          "the real QuestieDB quest projects exactly one level-up")

        local postLevelAvailability = availability:Evaluate(simulatedState)
        local levelThreeCandidate
        for _, questID in ipairs(postLevelAvailability.questIDs) do
          local quest = availability:GetQuest(questID)
          if quest and tonumber(quest.questLevel) == 3 then
            levelThreeCandidate = candidateFor(questID, 3)
            if levelThreeCandidate then break end
          end
        end
        Harness.assertNotNil(levelThreeCandidate,
          "real level-three QuestieDB quests are available after reaching level two")

        local levelThreeStages = questStages(levelThreeCandidate)
        local levelThreeWindowStops, _, levelThreeMaximumLevel =
          ToDo.GoalPlanner.FilterStopsByPlanningHorizon(
            levelThreeStages, { planningHorizonLevels = 4 }, state)
        Harness.assertEqual(5, levelThreeMaximumLevel)
        Harness.assertEqual(3, #levelThreeWindowStops,
          "a real level-three quest remains in the level-one task pool")
        local levelThreeRoute, levelThreeInfo =
          search(levelThreeCandidate, state)
        Harness.assertNil(levelThreeRoute,
          "the real level-three pickup is blocked while the simulated player is level one")
        Harness.assertEqual("unreachable", levelThreeInfo.status)

        local activeState, activeError = ToDo.ActionState.Reduce(state, {
          type = "acceptQuest",
          questID = levelThreeCandidate.id,
          quest = levelThreeCandidate.quest,
          objectives = {
            [1] = { current = 0, required = 1, complete = false },
          },
        })
        Harness.assertNotNil(activeState, activeError)
        local activeObjectiveRoute, activeObjectiveInfo =
          ToDo.GoalPlanner.SearchRoute(
            { levelThreeStages[2], levelThreeStages[3] }, {
              constraints = { questLevelGap = 2 },
              goals = {
                {
                  id = 1,
                  type = ToDo.GoalModel.TYPE_QUEST,
                  target = levelThreeCandidate.id,
                },
              },
            }, activeState, origin, function() return 1 end)
        Harness.assertNil(activeObjectiveRoute,
          "the real level-three objective is blocked while the player is level one")
        Harness.assertEqual("unreachable", activeObjectiveInfo.status)

        local postLevelRoute, _, postLevelError =
          search(levelThreeCandidate, simulatedState)
        Harness.assertNotNil(postLevelRoute, postLevelError,
          "the real level-three quest becomes a valid action after the level-up")
      end,
    },
  }
end
