return function(Harness, ToDo, questieDB, mapwise, testStates)
  return {
    {
      name = "Questie scaling quests use the effective simulated player level",
      callback = function()
        local database = ToDo.QuestieData.Database()
        for _, questID in ipairs({ 97029, 93161 }) do
          local quest = database.GetQuest(questID)
          Harness.assertNotNil(quest, "QuestieDB quest #" .. questID)
          Harness.assertEqual(-1, tonumber(quest.questLevel))
          Harness.assertEqual(1, tonumber(quest.requiredLevel))
          Harness.assertEqual(1, database.GetEffectiveQuestLevel(questID, 1))
          Harness.assertEqual(50, database.GetEffectiveQuestLevel(questID, 50))
        end

        local quest = database.GetQuest(93161)
        local estimated = {
          kind = "availableQuest",
          questID = 93161,
          questLevel = -1,
          questRequiredLevel = tonumber(quest.requiredLevel),
        }
        ToDo.RouteAnalysis.ResolveMissingQuestLevel(estimated, 60)
        Harness.assertEqual(60, estimated.questLevel,
          "the nearest hostile estimate takes precedence over player scaling and required level")
        Harness.assertEqual("nearestHostileNPC", estimated.questLevelSource)
        local inWindow = ToDo.GoalPlanner.FilterStopsByPlanningHorizon(
          { estimated }, { planningHorizonLevels = 4 },
          { level = 50, captureAvailability = { level = true } })
        Harness.assertEqual(0, #inWindow,
          "a level-60 estimate is excluded from a level-50 + 4 planning window")

        local requiredFallback = {
          kind = "availableQuest",
          questID = 93161,
          questLevel = -1,
          questRequiredLevel = tonumber(quest.requiredLevel),
        }
        ToDo.RouteAnalysis.ResolveMissingQuestLevel(requiredFallback)
        Harness.assertEqual(1, requiredFallback.questLevel)
        Harness.assertEqual("requiredPlayerLevel", requiredFallback.questLevelSource)

        local unknown = { kind = "availableQuest", questID = 93161, questLevel = -1 }
        local future = {
          kind = "objective",
          questID = 93161,
          plannedForAvailableQuestID = 93161,
          futureQuestStage = true,
          questLevel = -1,
        }
        ToDo.RouteAnalysis.ResolveMissingQuestLevel(unknown)
        Harness.assertTrue(unknown.questLevelUnknown)
        Harness.assertNil(unknown.questLevel)
        local taskListOnly = {}
        ToDo.RouteAnalysis.AppendUnknownQuestLevelTaskListStops(
          taskListOnly, { unknown, future })
        Harness.assertEqual(0, #ToDo.GoalPlanner.FilterStopsByPlanningHorizon(
          { unknown, future }, { planningHorizonLevels = 4 },
          { level = 50, captureAvailability = { level = true } }))
        Harness.assertEqual(2, #taskListOnly)
        Harness.assertTrue(future.questLevelUnknown)
        Harness.assertNil(future.questLevel)
        Harness.assertTrue(future.taskListOnlyUnknownLevel)
      end,
    },
    {
      name = "Quest 348 route discovers and completes child quest 349 first",
      callback = function()
        local stateFixture =
          testStates.load_default_human_paladin_state({ level = 60 })
        local state = ToDo.ActionState.Create(stateFixture.plannerState)
        local identityOK, identityError =
        ToDo.GoalQuestDiscovery.IdentityMasks(state, {}, questieDB)
        Harness.assertTrue(identityOK, identityError)
        local provider = ToDo.QuestAvailability.FromQuestie({}, questieDB)
        local quest348 = provider:GetQuest(348)
        local childQuestID = type(quest348) == "table"
          and tonumber(type(quest348.childQuests) == "table" and quest348.childQuests[1])
        Harness.assertEqual(349, childQuestID,
          "QuestieDB parent metadata links Stranglethorn Fever 348 to 349")

        local initialAvailability = provider:Evaluate(state)
        local _, _, requiredChildQuestIDs = ToDo.GoalQuestDiscovery.RelevantQuestIDs(
          { goals = {
            { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 348 },
          } }, state, initialAvailability, provider)
        Harness.assertTrue(requiredChildQuestIDs[349],
          "the child quest is marked as a goal-specific repeatable exception")
        Harness.assertFalse(initialAvailability.available[349] == true,
          "the child quest is unavailable before accepting its parent")
        local parentPickup = {
          kind = "availableQuest",
          questID = 348,
          questLevel = tonumber(quest348.questLevel),
        }
        local parentStops, _, parentError =
          ToDo.AvailableQuest.AttachFutureStages(
            mapwise, { parentPickup }, function() end)
        Harness.assertNil(parentError)
        local parentObjective
        for _, stop in ipairs(parentStops) do
          if stop.kind == "objective" and stop.questID == 348 then
            parentObjective = stop
          end
        end
        Harness.assertNotNil(parentObjective,
          "the parent quest's real objective is mapped from Questie and MapWise data")

        local sources = {
          collectStarters = function(_, questIDs)
            local stops = {}
            for _, questID in ipairs(questIDs) do
              local quest = provider:GetQuest(questID)
              stops[#stops + 1] = {
                kind = "availableQuest",
                questID = questID,
                questLevel = tonumber(quest and quest.questLevel),
                noLocation = true,
              }
            end
            return stops
          end,
          attachFutureStages = function(stops)
            return ToDo.AvailableQuest.AttachFutureStages(
              mapwise, stops, function() end)
          end,
        }
        local discovery, discoveryError = ToDo.GoalQuestDiscovery.ForBuild(
          parentStops,
          state,
          { goals = {
            { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 348 },
          } },
          provider,
          initialAvailability,
          60,
          false,
          sources)
        Harness.assertNotNil(discovery, discoveryError)
        Harness.assertTrue(discovery.relevantQuestIDs[349])

        local childAvailableState = ToDo.ActionState.Create(state)
        childAvailableState.activeQuests[348] = true
        local childAvailability = provider:Evaluate(childAvailableState)
        Harness.assertEqual("repeatable", childAvailability.excluded[349],
          "the general available-quest list continues to exclude repeatable quests")
        local childStops, _, childError =
          discovery.discoverStops(childAvailableState, discovery.initialAvailability)
        Harness.assertNotNil(childStops, childError)
        local childObjective, childTurnin
        local preparedChildKinds = {}
        for _, stop in ipairs(discovery.conditionalStops) do
          if stop.questID == 349 then
            preparedChildKinds[#preparedChildKinds + 1] = tostring(stop.kind)
          end
        end
        for _, stop in ipairs(childStops) do
          if stop.questID == 349 and stop.kind == "objective" then
            childObjective = stop
          elseif stop.questID == 349 and stop.kind == "turnin" then
            childTurnin = stop
          end
        end
        Harness.assertNotNil(childObjective,
          "Questie and MapWise provide the child Gorilla Fang objective; discovered="
            .. tostring(#childStops) .. ", prepared="
            .. table.concat(preparedChildKinds, ",") .. ", warning="
            .. tostring(discovery.initialWarning))
        Harness.assertTrue(type(childObjective.points) == "table"
          and #childObjective.points > 0,
          "the child objective has a routeable location")
        Harness.assertNotNil(childTurnin, "the child quest has a mapped hand-in")
        local requiresChildTurnin = false
        for _, key in ipairs(parentObjective.requiredStopKeys or {}) do
          if key == childTurnin.routeKey then requiresChildTurnin = true end
        end
        Harness.assertTrue(requiresChildTurnin,
          "every parent objective waits for the child's hand-in")
      end,
    },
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
      name = "Quest 78124 starts and hands in at its bookgiver, retaining objective locations",
      callback = function()
        local questID, objectID, itemID = 78124, 409496, 209843
        local startedBy = questieDB.Quest.Get(questID, "startedBy")
        Harness.assertTrue(type(startedBy) == "table")
        local objectListed = false
        for _, id in ipairs(startedBy[2] or {}) do
          if tonumber(id) == objectID then objectListed = true end
        end
        Harness.assertTrue(objectListed, "Questie also lists the book container as a starter")
        Harness.assertFalse(ToDo.QuestieSources.IsPrecollectableItem(itemID),
          "the object-only objective follows generic collection eligibility")

        local plan, planError = ToDo.MasterDataCatalog.GetQuestTaskData(questID)
        Harness.assertTrue(type(plan) == "table", planError)
        local startNPCID, handInNPCID
        local objectStarterFound = false
        for _, starter in ipairs(plan.starts or {}) do
          if starter.name == "Garion Wendell" then
            for _, point in ipairs(starter.positions or {}) do
              startNPCID = tonumber(point.recordID)
            end
          end
          for _, point in ipairs(starter.positions or {}) do
            if tonumber(point.recordID) == objectID then objectStarterFound = true end
          end
        end
        for _, turnIn in ipairs(plan.turnIns or {}) do
          if turnIn.name == "Garion Wendell" then
            for _, point in ipairs(turnIn.positions or {}) do
              handInNPCID = tonumber(point.recordID)
            end
          end
        end
        Harness.assertEqual(211033, startNPCID,
          "quest pickup is at the shared NPC starter")
        Harness.assertEqual(startNPCID, handInNPCID,
          "quest pickup and hand-in use the same NPC")
        Harness.assertFalse(objectStarterFound,
          "the collectible book object is not a quest pickup location")
        local bookObjectiveFound = false
        for _, goal in ipairs(plan.goals or {}) do
          if tonumber(goal.itemID) == itemID then
            for _, point in ipairs(goal.points or {}) do
              if tonumber(point.recordID) == objectID
                and tonumber(point.c or point.mapID)
                and tonumber(point.x) and tonumber(point.y) then
                bookObjectiveFound = true
              end
            end
          end
        end
        Harness.assertTrue(bookObjectiveFound,
          "the book objective retains its Questie container coordinates")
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
        local availability =
          ToDo.QuestAvailability.FromQuestie(questieDBModule, questieDB)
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
      name = "real QuestieDB actions have no level-gap eligibility filter",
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
        local availability =
          ToDo.QuestAvailability.FromQuestie(questieDBModule, questieDB)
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
              futureQuestStage = true,
              plannedForAvailableQuestID = outsideWindowQuest.id,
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
          "a real level-two QuestieDB task is available at level one")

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
        Harness.assertNotNil(levelThreeRoute,
          "the real level-three pickup is not hard-blocked at player level one")
        Harness.assertEqual("optimalWithinCandidates", levelThreeInfo.status)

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
            levelThreeStages, {
              goals = {
                {
                  id = 1,
                  type = ToDo.GoalModel.TYPE_QUEST,
                  target = levelThreeCandidate.id,
                },
              },
            }, activeState, origin, function() return 1 end)
        Harness.assertNotNil(activeObjectiveRoute,
          "the real level-three objective is not hard-blocked at player level one")
        Harness.assertEqual("optimalWithinCandidates", activeObjectiveInfo.status)

        local postLevelRoute, _, postLevelError =
          search(levelThreeCandidate, simulatedState)
        Harness.assertNotNil(postLevelRoute, postLevelError,
          "the real level-three quest becomes a valid action after the level-up")
      end,
    },
  }
end
