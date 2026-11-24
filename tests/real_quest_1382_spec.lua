return function(Harness, ToDo, questieDB, mapwise, completeQuests, testStates)
  return {
    {
      name = "Quest 704 acceptance maps exactly one hand-in to Prospector Ironband",
      callback = function()
        local fixture = ToDo.RealQuestFixture
        local questID = 704
        local previousTitle = fixture.questTitles[questID]
        local previousObjectives = fixture.objectivesByQuest[questID]
        local previousComplete = completeQuests[questID]
        fixture.questTitles[questID] = "Agmond's Fate"
        fixture.objectivesByQuest[questID] = {
          { text = "Carved Stone Urn: 0/4", type = "item",
            numFulfilled = 0, numRequired = 4, finished = false },
        }
        fixture.questIDs[#fixture.questIDs + 1] = questID
        completeQuests[questID] = nil
        local ok, failure = pcall(function()
          for _, ready in ipairs({ false, true }) do
            completeQuests[questID] = ready or nil
            local objective = fixture.objectivesByQuest[questID][1]
            objective.numFulfilled = ready and 4 or 0
            objective.text = ready and "Carved Stone Urn: 4/4" or "Carved Stone Urn: 0/4"
            objective.finished = ready
            local stops, missing, err, unmapped =
              ToDo.QuestObjectiveProgress.CollectStops(
                mapwise, { questID }, { questID }, function() end)
            Harness.assertNil(err)
            Harness.assertEqual(0, missing)
            Harness.assertEqual(0, #unmapped)
            local handIn, count
            count = 0
            for _, stop in ipairs(stops) do
              if stop.kind == "turnin" and stop.questID == questID then
                handIn, count = stop, count + 1
              end
            end
            Harness.assertEqual(1, count)
            Harness.assertEqual("Prospector Ironband", handIn.targetName)
            Harness.assertEqual(not ready, handIn.futureTurnIn == true)
            Harness.assertEqual(1432, tonumber(handIn.points[1].zone))
            Harness.assertEqual(1344, handIn.points[1].recordID)
          end
        end)
        table.remove(fixture.questIDs)
        fixture.questTitles[questID] = previousTitle
        fixture.objectivesByQuest[questID] = previousObjectives
        completeQuests[questID] = previousComplete
        if not ok then error(failure, 0) end
      end,
    },
    {
      name = "Quest 2459 routes Tallonkai's Jewel near the other objective",
      callback = function()
        -- Disable Polestar so the test covers only the sibling fallback.
        local polestar = ToDo.Ports.Get("polestar")
        ToDo.Ports.Set("polestar", {})
        local ok, failure = pcall(function()
        local plan, err = ToDo.MasterDataCatalog.GetQuestTaskData(2459)
        Harness.assertNotNil(plan, err)
        Harness.assertEqual("Ferocitas the Dream Eater", plan.title)
        Harness.assertTrue(#plan.goals[1].points > 0)
        Harness.assertEqual("Tallonkai's Jewel", plan.goals[2].label)
        Harness.assertEqual(0, #plan.goals[2].points)
        local fixture = ToDo.RealQuestFixture
        local oldTitle = fixture.questTitles[2459]
        local oldObjectives = fixture.objectivesByQuest[2459]
        fixture.questTitles[2459] = plan.title
        fixture.objectivesByQuest[2459] = {
          { text = "Gnarlpine Mystic slain: 0/7", type = "monster",
            numFulfilled = 0, numRequired = 7, finished = false },
          { text = "Tallonkai's Jewel", type = "item",
            numFulfilled = 0, numRequired = 1, finished = false },
        }
        fixture.questIDs[#fixture.questIDs + 1] = 2459
        local ok, stops, missing, collectionError, unmapped = pcall(
          ToDo.QuestObjectiveProgress.CollectStops,
          mapwise, { 2459 }, {}, function() end)
        table.remove(fixture.questIDs)
        fixture.questTitles[2459] = oldTitle
        fixture.objectivesByQuest[2459] = oldObjectives
        Harness.assertTrue(ok, stops)
        Harness.assertNil(collectionError)
        Harness.assertEqual(0, missing)
        Harness.assertEqual(0, #unmapped)
        local boss, loot
        for _, stop in ipairs(stops) do
          if stop.kind == "objective" and stop.questObjectiveIndex == 1 then boss = stop end
          if stop.kind == "objective" and stop.questObjectiveIndex == 2 then loot = stop end
        end
        Harness.assertNotNil(boss)
        Harness.assertNotNil(loot)
        Harness.assertTrue(loot.assumedSiblingObjective)
        Harness.assertEqual(boss.points[1].c, loot.points[1].c)
        Harness.assertEqual(boss.points[1].x, loot.points[1].x)
        Harness.assertEqual(boss.points[1].y, loot.points[1].y)
        Harness.assertNil(loot.points[1].targetName)
        Harness.assertStringContains(table.concat(loot.details, " "), "another objective")
        local ordered, _, _, orderError = ToDo.RouteOrdering.OrderStops(
          stops, boss.points[1], mapwise.RoutePlanner, function() return 1 end,
          nil, true, true)
        Harness.assertNotNil(ordered, orderError)
        local routedLoot
        for _, stop in ipairs(ordered) do
          if stop.kind == "objective" and stop.questObjectiveIndex == 2 then
            routedLoot = stop
          end
        end
        Harness.assertNotNil(routedLoot)
        Harness.assertNotNil(routedLoot.point)
        Harness.assertStringContains(
          ToDo.RouteAnalysis.DescribeTaskLocation(routedLoot, routedLoot.point),
          "Approximate area")

        local future, futureMissing, futureError = ToDo.QuestObjectiveProgress.CollectStops(
          mapwise, {}, {}, function() end, { futureQuestIDs = { 2459 } })
        Harness.assertNotNil(future, futureError)
        Harness.assertEqual(0, futureMissing)
        local futureLoot, futureTurnIn
        for _, stop in ipairs(future) do
          if stop.kind == "objective" and stop.questObjectiveIndex == 2 then
            futureLoot = stop
          elseif stop.kind == "turnin" then
            futureTurnIn = stop
          end
        end
        Harness.assertNotNil(futureLoot)
        Harness.assertTrue(futureLoot.assumedSiblingObjective)
        Harness.assertTrue(futureLoot.futureUntilAccepted)
        Harness.assertEqual("quest-accept:2459", futureLoot.requiredStopKeys[1])
        Harness.assertNotNil(futureTurnIn)
        local requiresLoot = false
        for _, key in ipairs(futureTurnIn.requiredStopKeys or {}) do
          if key == futureLoot.routeKey then requiresLoot = true end
        end
        Harness.assertTrue(requiresLoot)
        end)
        ToDo.Ports.Set("polestar", polestar)
        if not ok then error(failure, 0) end
      end,
    },
    {
      name = "Quest 95326 item objective supplies the Questie target macro",
      callback = function()
        local plan, planError = ToDo.QuestieSources.QuestTaskPlan(95326)
        Harness.assertNotNil(plan, planError)
        Harness.assertEqual("The Big Payback", plan.title)
        Harness.assertEqual(1, #plan.goals)
        local goal = plan.goals[1]
        Harness.assertEqual("item", goal.kind)
        Harness.assertEqual(268810, goal.id)
        Harness.assertEqual(260429, goal.itemSources.questieMobDropIDs[1])
        Harness.assertEqual("Venture Co. Agent",
          goal.itemSources.questieMobDropNames[1])
        Harness.assertTrue(#goal.itemSources.questieMobDropPoints > 0)

        local names = ToDo.Targeting.NamesForStep({
          point = goal.points[1],
          mobTargetNames = goal.itemSources.questieMobDropNames,
        })
        local macro = ToDo.Targeting.MacroText(names)
        Harness.assertStringContains(macro, "/targetexact Venture Co. Agent")
      end,
    },
    {
      name = "QuestieDB distinguishes the 12 to 13 to 14 chain from standalone quest 95534",
      callback = function()
        Harness.assertEqual(13, questieDB.Quest.Get(12, "nextQuestInChain"))
        Harness.assertEqual(14, questieDB.Quest.Get(13, "nextQuestInChain"))
        Harness.assertTrue(questieDB.Quest.Exists(95534))
        local nonChainNext = tonumber(questieDB.Quest.Get(95534, "nextQuestInChain"))
        Harness.assertTrue(nonChainNext == nil or nonChainNext == 0,
          "QuestieDB quest 95534 is a standalone quest")
      end,
    },
    {
      name = "available quest route preplans the complete 12 to 13 to 14 chain",
      callback = function()
        local state = testStates.load_default_human_paladin_state({ level = 20 }).plannerState
        local projection = {
          provider = {
            GetQuest = function(_, questID)
              return {
                nextQuestInChain =
                  tonumber(questieDB.Quest.Get(questID, "nextQuestInChain")),
              }
            end,
          },
          state = state,
          availability = { questIDs = { 13, 14 } },
        }
        local origin = { c = 0, x = 0, y = 0 }
        local pickup = {
          kind = "availableQuest",
          questID = 12,
          points = { origin },
        }
        local originalCollector = ToDo.AvailableQuest.CollectStops
        local ok, failure = pcall(function()
          ToDo.AvailableQuest.CollectStops = function(_, _, _, _, _, _, chainProjection)
            local chainStops = {}
            for _, questID in ipairs(chainProjection.availability.questIDs) do
              chainStops[#chainStops + 1] = {
                kind = "availableQuest",
                questID = questID,
                points = { { c = 0, x = questID, y = questID } },
              }
            end
            return chainStops, {}, nil
          end
          local stops, _, collectionError =
            ToDo.AvailableQuest.AttachFutureStages(mapwise, { pickup }, function() end,
              projection, { pickup })
          Harness.assertNil(collectionError)

          local plannedPickups, objectives, turnIns = {}, {}, {}
          for _, stop in ipairs(stops) do
            if stop.kind == "availableQuest" then
              plannedPickups[stop.questID] = stop
            elseif stop.kind == "objective" then
              objectives[stop.questID] = objectives[stop.questID] or {}
              objectives[stop.questID][#objectives[stop.questID] + 1] = stop
            elseif stop.kind == "turnin" then
              turnIns[stop.questID] = stop
            end
          end
          local route, _, _, orderingError = ToDo.RouteOrdering.OrderStops(
            stops, origin, mapwise.RoutePlanner,
            function() return 1 end, nil, true, true)
          Harness.assertNotNil(route, orderingError)

          local routeIndexes = {}
          for index, stop in ipairs(route) do
            routeIndexes[stop] = index
          end
          for _, questID in ipairs({ 12, 13, 14 }) do
            Harness.assertTrue(type(plannedPickups[questID]) == "table",
              "quest #" .. questID .. " pickup is preplanned")
            Harness.assertTrue(type(objectives[questID]) == "table"
              and #objectives[questID] > 0,
              "quest #" .. questID .. " has routeable objectives")
            Harness.assertTrue(type(turnIns[questID]) == "table",
              "quest #" .. questID .. " hand-in is preplanned")
            Harness.assertTrue(routeIndexes[plannedPickups[questID]]
              < routeIndexes[turnIns[questID]],
              "quest #" .. questID .. " pickup precedes its hand-in")
            for _, objective in ipairs(objectives[questID]) do
              Harness.assertTrue(objective.futureQuestStage)
              Harness.assertEqual(questID, objective.plannedForAvailableQuestID)
              Harness.assertTrue(routeIndexes[plannedPickups[questID]]
                < routeIndexes[objective],
                "quest #" .. questID .. " pickup precedes its objectives")
              Harness.assertTrue(routeIndexes[objective] < routeIndexes[turnIns[questID]],
                "quest #" .. questID .. " objectives precede its hand-in")
            end
          end
          local function requiresStop(stop, routeKey)
            for _, requiredKey in ipairs(stop.requiredStopKeys or {}) do
              if requiredKey == routeKey then return true end
            end
            return false
          end
          Harness.assertTrue(requiresStop(plannedPickups[13], "quest-turnin:12"),
            "quest 13 pickup depends on quest 12 hand-in")
          Harness.assertTrue(requiresStop(plannedPickups[14], "quest-turnin:13"),
            "quest 14 pickup depends on quest 13 hand-in")
          Harness.assertNil(plannedPickups[13].plannedForAvailableQuestID,
            "a future pickup is not mistaken for one of its own objective stages")
          Harness.assertTrue(routeIndexes[turnIns[12]] < routeIndexes[plannedPickups[13]],
            "quest 13 pickup follows quest 12 hand-in")
          Harness.assertTrue(routeIndexes[turnIns[13]] < routeIndexes[plannedPickups[14]],
            "quest 14 pickup follows quest 13 hand-in")
        end)
        ToDo.AvailableQuest.CollectStops = originalCollector
        Harness.assertTrue(ok, failure)
      end,
    },
    {
      name = "available quest 459 retains quest 458 as its routeable predecessor",
      callback = function()
        local state =
          testStates.load_default_human_paladin_state({ level = 1 }).plannerState
        local provider = ToDo.QuestAvailability.FromQuestie({}, questieDB)
        local quest458 = provider:GetQuest(458)
        Harness.assertEqual(459, tonumber(quest458 and quest458.nextQuestInChain))
        local quest458Plan = ToDo.MasterDataCatalog.GetQuestTaskData(458)
        Harness.assertNotNil(quest458Plan)
        Harness.assertEqual(0, #quest458Plan.goals,
          "quest 458 has no Questie objective tasks")
        local pickup458 = {
          kind = "availableQuest",
          questID = 458,
          routeKey = "quest-accept:458",
          points = { { c = 0, x = 0, y = 0 } },
        }
        local originalCollectStops = ToDo.AvailableQuest.CollectStops
        local ok, stops, missing, collectionError, unmapped = pcall(function()
          ToDo.AvailableQuest.CollectStops = function(_, _, _, _, _, _, projection)
            local pickups = {}
            for _, questID in ipairs(projection.availability.questIDs) do
              pickups[#pickups + 1] = {
                kind = "availableQuest",
                questID = questID,
                points = { { c = 0, x = questID, y = 0 } },
              }
            end
            return pickups, {}, nil
          end
          return ToDo.AvailableQuest.AttachFutureStages(
            mapwise, { pickup458 }, function() end, {
              provider = provider,
              state = state,
              availability = { questIDs = { 458 } },
            }, { pickup458 })
        end)
        ToDo.AvailableQuest.CollectStops = originalCollectStops
        Harness.assertTrue(ok, stops)
        Harness.assertNil(collectionError)
        local predecessorTurnIn, successorPickup
        for _, stop in ipairs(stops) do
          if stop.kind == "turnin" and stop.questID == 458 then
            predecessorTurnIn = stop
          elseif stop.kind == "availableQuest" and stop.questID == 459 then
            successorPickup = stop
          end
        end
        local unmappedDetails = {}
        for _, row in ipairs(unmapped or {}) do
          local task = type(row.task) == "table" and row.task or {}
          unmappedDetails[#unmappedDetails + 1] = string.format("%s: %s (%s)",
            tostring(task.questID or "unknown"), tostring(row.title), tostring(row.reason))
        end
        Harness.assertNotNil(predecessorTurnIn,
          "quest 458 should have a future hand-in task; unmapped: "
            .. table.concat(unmappedDetails, " | "))
        Harness.assertNotNil(successorPickup,
          "quest 459 should remain a planned quest")
        local requiresPredecessor = false
        for _, key in ipairs(successorPickup.requiredStopKeys or {}) do
          if key == "quest-turnin:458" then requiresPredecessor = true end
        end
        Harness.assertTrue(requiresPredecessor,
          "quest 459 pickup must follow quest 458 hand-in")
        Harness.assertEqual(0, #unmapped)
        Harness.assertEqual(0, missing)
      end,
    },
    {
      name = "Quest 705 pre-acceptance item collection seeds objective progress",
      callback = function()
        Harness.assertTrue(questieDB.Quest.Exists(705), "QuestieDB quest 705")
        Harness.assertEqual("Pearl Diving", questieDB.Quest.Get(705, "name"))
        local wow = ToDo.Ports.Get("wow")
        local originalGetItemInfo = wow.GetItemInfo
        wow.GetItemInfo = function(itemID)
          if itemID == 4611 then
            return "Blue Pearl", nil, nil, nil, nil, nil, nil, nil, nil, nil,
              nil, 15, 0, 2, 0
          end
        end

        local pickup = {
          kind = "availableQuest",
          questID = 705,
          routeKey = "quest-accept:705",
          sameGiver = ToDo.QuestAvailability.StartsAndEndsAtSameGiver({
            startedBy = questieDB.Quest.Get(705, "startedBy"),
            finishedBy = questieDB.Quest.Get(705, "finishedBy"),
          }),
        }
        Harness.assertTrue(pickup.sameGiver, "Pearl Diving starts and ends at Drizzlik")
        local ok, stops, missing, collectionError, unmapped = pcall(
          ToDo.AvailableQuest.AttachFutureStages,
          mapwise, { pickup }, function() end)
        wow.GetItemInfo = originalGetItemInfo
        Harness.assertTrue(ok, stops)
        Harness.assertNil(collectionError)
        Harness.assertEqual(0, missing)
        Harness.assertEqual(0, #unmapped)

        local itemStop, turnInStop
        for _, stop in ipairs(stops) do
          if stop.kind == "objective" and stop.questID == 705 then
            itemStop = stop
          elseif stop.kind == "turnin" and stop.questID == 705 then
            turnInStop = stop
          end
        end
        Harness.assertTrue(type(itemStop) == "table", "Questie/MapWise future item task")
        Harness.assertEqual("Pearl Diving", itemStop.questTitle)
        Harness.assertEqual("Blue Pearl", itemStop.objectiveText)
        Harness.assertEqual(4611, itemStop.objectiveItemID)
        Harness.assertEqual(9, itemStop.objectiveRequired,
          "QuestieDB objective text supplies the required Blue Pearl count")
        Harness.assertEqual(true, itemStop.preQuestCollectible)
        Harness.assertEqual(true, itemStop.inventoryTracked)
        Harness.assertTrue(itemStop.futureQuestStage)
        Harness.assertEqual(705, itemStop.plannedForAvailableQuestID)
        Harness.assertNil(itemStop.futureUntilAccepted)
        Harness.assertEqual(1, pickup.precollectItemRequirements[1].objectiveID)
        Harness.assertTrue(type(turnInStop) == "table", "Quest 705 future hand-in")
        Harness.assertEqual("Pearl Diving", turnInStop.questTitle)
        Harness.assertTrue(turnInStop.futureUntilAccepted)
        Harness.assertEqual(turnInStop.routeKey, pickup.pairedTurnInKey,
          "the real same-giver quest is planned as collection then pickup and hand-in")
        Harness.assertContains(pickup.pairedRequiredStopKeys, itemStop.routeKey)

        local fixture = testStates.load_default_human_paladin_state({ level = 43 })
        local state = fixture.plannerState
        local catalog = {
          [705] = {
            [1] = {
              current = 0,
              required = itemStop.objectiveRequired,
              complete = false,
              itemID = itemStop.objectiveItemID,
            },
          },
        }
        local collected, _, _, collectError =
          ToDo.GoalPlanner.ApplyStop(state, itemStop, nil, catalog)
        Harness.assertNil(collectError,
          "pre-quest collection should acquire the item without an active quest")
        Harness.assertEqual(9, collected.bagItems[4611])

        local accepted, _, _, acceptError =
          ToDo.GoalPlanner.ApplyStop(collected, pickup, nil, catalog)
        Harness.assertNil(acceptError)
        Harness.assertEqual(9, accepted.questObjectives[705][1].current)
        Harness.assertTrue(accepted.questReadyToTurnIn[705])

        pickup.point = turnInStop.points[1]
        itemStop.point = itemStop.points[1]
        local searched, searchInfo, searchError = ToDo.GoalPlanner.SearchRoute(
          stops, { goals = {
            { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 705 },
          } }, state, pickup.point, function(from, to)
            return math.abs(to.x - from.x) + math.abs(to.y - from.y)
          end, { maxDepth = 2, taskGrouping = "off" })
        Harness.assertNotNil(searched, searchError)
        Harness.assertEqual(3, #searched,
          "the real quest needs one collection choice and one pickup/hand-in choice")
        Harness.assertEqual(itemStop.routeKey, searched[1].routeKey)
        Harness.assertEqual(pickup.routeKey, searched[2].routeKey)
        Harness.assertEqual(turnInStop.routeKey, searched[3].routeKey)
        Harness.assertTrue(searchInfo.exact)
        local finished, _, _, replayError = ToDo.GoalPlanner.ReplayRoutePrefix(
          searched, state, nil, #searched)
        Harness.assertNotNil(finished, replayError)
        Harness.assertTrue(finished.completedQuests[705])
        Harness.assertNil(finished.bagItems[4611])

        local acceptedFirst = ToDo.GoalPlanner.ApplyStop(state, pickup, nil, catalog)
        local collectedAfterAcceptance, _, _, activeCollectError =
          ToDo.GoalPlanner.ApplyStop(acceptedFirst, itemStop, nil, catalog)
        Harness.assertNil(activeCollectError)
        Harness.assertEqual(9, collectedAfterAcceptance.bagItems[4611])
        Harness.assertEqual(9, collectedAfterAcceptance.questObjectives[705][1].current)
        Harness.assertTrue(collectedAfterAcceptance.questReadyToTurnIn[705])
      end,
    },
    {
      name = "Quest 308 is handed in at its giver without a pickup or quest-log slot",
      callback = function()
        local function record(questID)
          return {
            specialFlags = questieDB.Quest.Get(questID, "specialFlags"),
            startedBy = questieDB.Quest.Get(questID, "startedBy"),
            finishedBy = questieDB.Quest.Get(questID, "finishedBy"),
          }
        end
        Harness.assertTrue(ToDo.QuestAvailability.IsRepeatableQuest(record(308)))
        Harness.assertTrue(ToDo.QuestAvailability.StartsAndEndsAtSameGiver(record(308)),
          "Distracting Jarven starts and ends at Jarven Thunderbrew")
        Harness.assertTrue(ToDo.QuestAvailability.StartsAndEndsAtSameGiver(record(403)),
          "Guarded Thunderbrew Barrel starts and ends at the same barrel")
        Harness.assertFalse(ToDo.QuestAvailability.StartsAndEndsAtSameGiver(record(310)),
          "Bitter Rivals is handed in elsewhere")

        local wow = ToDo.Ports.Get("wow")
        local originalGetItemInfo = wow.GetItemInfo
        wow.GetItemInfo = function(itemID)
          if itemID == 2686 then
            return "Thunder Ale", nil, nil, nil, nil, nil, nil, nil, nil, nil,
              nil, 0, 0, 1, 0
          end
        end
        local pickup = {
          kind = "availableQuest",
          questID = 308,
          routeKey = "quest-accept:308",
          handInAtStarter = true,
        }
        local ok, stops, missing, collectionError, unmapped = pcall(
          ToDo.AvailableQuest.AttachFutureStages,
          mapwise, { pickup }, function() end)
        wow.GetItemInfo = originalGetItemInfo
        Harness.assertTrue(ok, stops)
        Harness.assertNil(collectionError)
        Harness.assertEqual(0, missing)
        Harness.assertEqual(0, #unmapped)

        local itemStop, turnInStop
        for _, stop in ipairs(stops) do
          Harness.assertTrue(stop.kind ~= "availableQuest", "no pickup step for quest 308")
          for _, key in ipairs(stop.requiredStopKeys or {}) do
            Harness.assertTrue(key ~= "quest-accept:308", "no stop waits for a pickup")
          end
          if stop.kind == "objective" and stop.questID == 308 then itemStop = stop end
          if stop.kind == "turnin" and stop.questID == 308 then turnInStop = stop end
        end
        Harness.assertTrue(type(itemStop) == "table", "Thunder Ale collection task")
        Harness.assertEqual(2686, itemStop.objectiveItemID)
        Harness.assertTrue(itemStop.preQuestCollectible)
        Harness.assertTrue(type(turnInStop) == "table", "quest 308 hand-in task")
        Harness.assertTrue(turnInStop.handInOnly)
        Harness.assertNil(turnInStop.futureTurnIn, "the hand-in is navigable")
        Harness.assertEqual(itemStop.routeKey, turnInStop.requiredStopKeys[1])

        local state = testStates.load_default_human_paladin_state({ level = 10 }).plannerState
        state.activeQuests = {}
        for questID = 90001, 90000 + ToDo.ActionState.MAX_QUEST_LOG_SIZE do
          state.activeQuests[questID] = true
        end
        local catalog = ToDo.GoalActionProvider.CreateContext(stops).catalog
        local _, _, _, emptyBagsError =
          ToDo.GoalPlanner.ApplyStop(state, turnInStop, nil, catalog)
        Harness.assertNotNil(emptyBagsError, "the hand-in needs the Thunder Ale first")
        local collected, _, _, collectError =
          ToDo.GoalPlanner.ApplyStop(state, itemStop, nil, catalog)
        Harness.assertNil(collectError)
        local handedIn, _, _, handInError =
          ToDo.GoalPlanner.ApplyStop(collected, turnInStop, nil, catalog)
        Harness.assertNil(handInError, "a full quest log does not block the hand-in")
        Harness.assertTrue(handedIn.completedQuests[308])
        Harness.assertNil(handedIn.activeQuests[308])
        local overflowIndex = ToDo.ActionState.QuestLogOverflow(
          ToDo.ActionState.MAX_QUEST_LOG_SIZE,
          { turnInStop, { kind = "availableQuest", questID = 90100 } })
        Harness.assertEqual(2, overflowIndex,
          "the hand-in frees no quest-log slot for a later pickup")

        local barrelPickup = {
          kind = "availableQuest",
          questID = 403,
          routeKey = "quest-accept:403",
          handInAtStarter = true,
        }
        local barrelStops = ToDo.AvailableQuest.AttachFutureStages(
          mapwise, { barrelPickup }, function() end)
        Harness.assertEqual(1, #barrelStops, "quest 403 is a single hand-in step")
        local barrelTurnIn = barrelStops[1]
        Harness.assertEqual("turnin", barrelTurnIn.kind)
        Harness.assertTrue(barrelTurnIn.handInOnly)
        local barrelCatalog = ToDo.GoalActionProvider.CreateContext(barrelStops).catalog
        local barrelDone, _, _, barrelError =
          ToDo.GoalPlanner.ApplyStop(state, barrelTurnIn, nil, barrelCatalog)
        Harness.assertNil(barrelError, "an objective-free hand-in is immediately ready")
        Harness.assertTrue(barrelDone.completedQuests[403])
      end,
    },
    {
      name = "QuestieDB extra-objective mob references resolve to Questie NPC spawns",
      callback = function()
        Harness.assertTrue(questieDB.Quest.Exists(1382), "QuestieDB quest 1382")
        Harness.assertEqual("Strange Alliance", questieDB.Quest.Get(1382, "name"))
        local extraObjectives = questieDB.Quest.Get(1382, "extraObjectives") or {}
        Harness.assertTrue(#extraObjectives > 0,
          "QuestieDB quest 1382 extra objectives")

        local plan, planError = ToDo.MasterDataCatalog.GetQuestTaskData(1382)
        Harness.assertTrue(type(plan) == "table", planError)
        local snapshot = ToDo.QuestRoute.QuestLogSnapshot(1382, plan)
        Harness.assertTrue(snapshot.onQuest, "fake WoW quest state is active")
        Harness.assertEqual(1, #snapshot.objectives)
        Harness.assertEqual("reputation", snapshot.objectives[1].kind)
        Harness.assertEqual(0, #plan.goals[1].points)

        Harness.assertTrue(type(ToDo.QuestObjectiveProgress) == "table"
          and type(ToDo.QuestObjectiveProgress.CollectStops) == "function",
          "production quest collector is available")
        local previousFromPorts = ToDo.QuestAvailability.FromPorts
        local availability = ToDo.QuestAvailability.FromQuestie(
          {}, ToDo.Ports.Get("questieDB"))
        ToDo.QuestAvailability.FromPorts = function() return availability end
        local questRecord = availability:GetQuest(1382)
        local questLevel = tonumber(questRecord and questRecord.questLevel)
        Harness.assertNotNil(questLevel, "Questie quest record has a quest level")
        local previousTargets = mapwise.QuestTargets
        local previousQuestXPReward = ToDo.QuestieSources.QuestXPReward
        mapwise.QuestTargets = nil
        ToDo.QuestieSources.QuestXPReward = function()
          return nil, nil, "test: Quest XP level is unavailable"
        end
        local callOK, stops, missing, collectionError, unmapped = pcall(
          ToDo.QuestObjectiveProgress.CollectStops, mapwise, { 1382 }, {}, function() end)
        ToDo.QuestieSources.QuestXPReward = previousQuestXPReward
        ToDo.QuestAvailability.FromPorts = previousFromPorts
        mapwise.QuestTargets = previousTargets
        Harness.assertTrue(callOK, stops)
        Harness.assertNil(collectionError)
        Harness.assertTrue(#unmapped == 0,
          "quest 1382 should not return as an unmapped task: "
            .. tostring(unmapped[1] and unmapped[1].reason))
        Harness.assertEqual(0, missing)
        Harness.assertEqual(2, #stops)
        Harness.assertEqual(1382, stops[1].questID)
        Harness.assertEqual("objective", stops[1].kind)
        Harness.assertEqual(questLevel, stops[1].questLevel,
          "objective task gets its level from the Questie quest record")
        Harness.assertTrue(type(stops[1].routeCandidates) == "table"
          and #stops[1].routeCandidates >= #stops[1].points,
          "objective stop retains all real locations for route-aware selection")
        Harness.assertTrue(#stops[1].points > 0, "quest objective stop has routeable points")
        Harness.assertTrue(#stops[1].mobTargetNames > 1,
          "quest objective stop retains all QuestieDB mob target names")
        Harness.assertEqual(
          "Using QuestieDB extra-objective mob references and NPC spawn locations.",
          stops[1].details[1])
        for _, point in ipairs(stops[1].points) do
          Harness.assertTrue(tonumber(point.c) ~= nil, "Questie spawn point has a continent ID")
          Harness.assertTrue(tonumber(point.zone) ~= nil, "Questie spawn point has a map ID")
          Harness.assertTrue(type(point.x) == "number" and type(point.y) == "number",
            "Questie spawn point has world coordinates")
        end
      end,
    },
    {
      name = "Task Explorer maps quest 1382 through Questie extra objectives",
      callback = function()
        local rows, breakdownError = ToDo.TaskExplorer.GetQuestBreakdown(1382)
        Harness.assertNil(breakdownError)
        local objective
        for _, row in ipairs(rows) do
          if row.section == "Objective" then
            objective = row
            break
          end
        end
        Harness.assertTrue(type(objective) == "table", "quest objective row is visible")
        Harness.assertTrue(objective.showMapButton,
          "unmapped QuestieDB objectives retain their Map button")
        Harness.assertTrue(type(objective.point) == "table",
          "Questie extra-objective spawns resolve a map point")
        Harness.assertTrue(objective.pointCount > 0,
          "Questie extra-objective spawns provide map alternatives")
      end,
    },
    {
      name = "Quest 96771 uses the WoW quest-map marker when sources have no coordinates",
      callback = function()
        local questID, title = 96771, "Vengeance of the Highborne"
        Harness.assertTrue(questieDB.Quest.Exists(questID), "QuestieDB quest " .. questID)
        Harness.assertEqual(title, questieDB.Quest.Get(questID, "name"))
        local plan = mapwise.QuestTargets:Plan(questID)
        Harness.assertTrue(#plan.goals == 0
          or #(plan.goals[1].points or {}) == 0,
          "Questie/MapWise has no database coordinates for quest " .. questID)

        local fixture = ToDo.RealQuestFixture
        local questLog = fixture.wow.C_QuestLog
        local getQuestsOnMap = questLog.GetQuestsOnMap
        fixture.questIDs[#fixture.questIDs + 1] = questID
        fixture.questTitles[questID] = title
        fixture.objectivesByQuest[questID] = {
          { text = "Zalfan Moonshadow slain: 0/1", type = "monster",
            numFulfilled = 0, numRequired = 1, finished = false },
        }
        questLog.GetQuestsOnMap = function(mapID)
          if mapID ~= 101 then return {} end
          return { { questID = questID, x = 0.25, y = 0.75,
            isQuestStart = false, inProgress = true } }
        end
        local ok, failure = pcall(function()
          local snapshot = mapwise.QuestTargets:Snapshot(questID, "objective")
          Harness.assertTrue(snapshot.onQuest, "fake WoW quest state is active")
          Harness.assertEqual(1, #snapshot.objectives)
          Harness.assertNil(snapshot.reason, "client quest POI resolves the MapWise snapshot")
          Harness.assertEqual(1, #snapshot.targets)
          Harness.assertEqual("client", snapshot.targets[1].source)
          Harness.assertEqual(0.25, snapshot.targets[1].point.mx)
          Harness.assertEqual(0.75, snapshot.targets[1].point.my)

          local stops, missing, collectionError, unmapped =
            ToDo.QuestObjectiveProgress.CollectStops(mapwise, { questID }, {}, function() end)
          Harness.assertNil(collectionError)
          Harness.assertEqual(0, #unmapped,
            "quest " .. questID .. " should not return as an unmapped task")
          Harness.assertEqual(0, missing)
          Harness.assertEqual(2, #stops)
          Harness.assertEqual(questID, stops[1].questID)
          Harness.assertEqual("objective", stops[1].kind)
          Harness.assertEqual(1, #stops[1].points)
          Harness.assertEqual(0.25, stops[1].points[1].mx)
          Harness.assertEqual(0.75, stops[1].points[1].my)
          local usesClientMarker = false
          for _, detail in ipairs(stops[1].details or {}) do
            usesClientMarker = usesClientMarker or detail
              == "Using the WoW client quest-map marker as a final location fallback."
          end
          Harness.assertTrue(usesClientMarker, "objective explains the client marker fallback")
        end)
        questLog.GetQuestsOnMap = getQuestsOnMap
        table.remove(fixture.questIDs)
        fixture.questTitles[questID], fixture.objectivesByQuest[questID] = nil, nil
        if not ok then error(failure, 0) end
      end,
    },
    {
      name = "Quest 92066 assumes its hand-in location when the Totem of Ursoc has no coordinates",
      callback = function()
        local questID, itemID, starterID = 92066, 249694, 249853
        local rawObjectives = questieDB.Quest.Get(questID, "objectives")
        local itemObjectiveFound = false
        for _, row in ipairs(rawObjectives and rawObjectives[3] or {}) do
          if tonumber(row[1]) == itemID then itemObjectiveFound = true end
        end
        Harness.assertTrue(itemObjectiveFound,
          "QuestieDB links Totem of Ursoc #249694 to quest #92066")
        Harness.assertEqual("Totem of Ursoc", questieDB.Item.Get(itemID, "name"))
        local objectDrops = questieDB.Item.Get(itemID, "objectDrops") or {}
        Harness.assertEqual(570890, objectDrops[1])
        local objectSpawns = questieDB.Object.Get(objectDrops[1], "spawns")
        Harness.assertTrue(type(objectSpawns) ~= "table" or next(objectSpawns) == nil,
          "the listed object drop has no QuestieDB spawn coordinates")

        local startedBy = questieDB.Quest.Get(questID, "startedBy")
        local finishedBy = questieDB.Quest.Get(questID, "finishedBy")
        Harness.assertEqual(starterID, startedBy[1][1])
        Harness.assertEqual(starterID, finishedBy[1][1])
        local starterPoints = ToDo.QuestieSources.QuestStarterPoints(mapwise, questID)
        Harness.assertTrue(#starterPoints > 0,
          "the quest starter has routable QuestieDB spawn coordinates")
        local assumedHandInPoint = {
          c = starterPoints[1].c,
          x = starterPoints[1].x + 12345,
          y = starterPoints[1].y + 23456,
          name = "Test quest hand-in",
          n = "Test quest hand-in",
        }

        local fixture = ToDo.RealQuestFixture
        local existedInQuestLog = false
        for _, activeQuestID in ipairs(fixture.questIDs) do
          if activeQuestID == questID then existedInQuestLog = true end
        end
        local previousObjectives = fixture.objectivesByQuest[questID]
        local previousTitle = fixture.questTitles[questID]
        fixture.objectivesByQuest[questID] = {
          { text = "Totem of Ursoc: 0/1", type = "item",
            numFulfilled = 0, numRequired = 1, finished = false },
          { text = "Totem of Ursol: 0/1", type = "item",
            numFulfilled = 0, numRequired = 1, finished = false },
        }
        fixture.questTitles[questID] = "The Twin Bears"
        if not existedInQuestLog then fixture.questIDs[#fixture.questIDs + 1] = questID end

        local catalog = ToDo.MasterDataCatalog
        local originalGetQuestTaskData = catalog.GetQuestTaskData
        catalog.GetQuestTaskData = function(candidateQuestID)
          local plan, planError = originalGetQuestTaskData(candidateQuestID)
          if tonumber(candidateQuestID) ~= questID or type(plan) ~= "table" then
            return plan, planError
          end
          local testPlan = {}
          for key, value in pairs(plan) do testPlan[key] = value end
          testPlan.turnIns = {
            { name = assumedHandInPoint.name, positions = { assumedHandInPoint } },
          }
          return testPlan, planError
        end
        local ok, stops, missing, collectionError, unmapped = pcall(
          ToDo.QuestObjectiveProgress.CollectStops,
          mapwise, { questID }, {}, function() end)
        catalog.GetQuestTaskData = originalGetQuestTaskData
        fixture.objectivesByQuest[questID] = previousObjectives
        fixture.questTitles[questID] = previousTitle
        if not existedInQuestLog then
          for index = #fixture.questIDs, 1, -1 do
            if fixture.questIDs[index] == questID then
              table.remove(fixture.questIDs, index)
              break
            end
          end
        end

        Harness.assertTrue(ok, stops)
        Harness.assertNil(collectionError)
        Harness.assertEqual(0, missing)
        Harness.assertEqual(0, #unmapped)
        local objectiveStop
        for _, stop in ipairs(stops) do
          if stop.kind == "objective" and stop.questID == questID
            and stop.questObjectiveIndex == 1 then
            objectiveStop = stop
            break
          end
        end
        Harness.assertTrue(type(objectiveStop) == "table",
          "the totem objective remains routable")
        local usesStarter = false
        for _, objectivePoint in ipairs(objectiveStop.points or {}) do
          for _, starterPoint in ipairs(starterPoints) do
            if objectivePoint.c == starterPoint.c and objectivePoint.x == starterPoint.x
              and objectivePoint.y == starterPoint.y then
              usesStarter = true
            end
          end
        end
        Harness.assertFalse(usesStarter,
          "the objective fallback must not use the quest starter")
        local usesHandIn = false
        for _, objectivePoint in ipairs(objectiveStop.points or {}) do
          if objectivePoint.c == assumedHandInPoint.c
            and objectivePoint.x == assumedHandInPoint.x
            and objectivePoint.y == assumedHandInPoint.y then
            usesHandIn = true
          end
        end
        Harness.assertTrue(usesHandIn,
          "the objective fallback uses the quest hand-in location")
        local labeledFallback = false
        for _, detail in ipairs(objectiveStop.details or {}) do
          if detail == "Objective location unavailable; assuming the quest hand-in location." then
            labeledFallback = true
          end
        end
        Harness.assertTrue(labeledFallback,
          "the route clearly labels the assumed hand-in location")
      end,
    },
    {
      name = "Quest 95789 maps a zone-gated objective after dungeon entry",
      callback = function()
        local questID = 95789
        Harness.assertTrue(questieDB.Quest.Exists(questID), "QuestieDB quest 95789")
        local plan = mapwise.QuestTargets:Plan(questID)
        Harness.assertTrue(#(plan.goals or {}) > 0,
          "MapWise has an objective for quest 95789")
        local snapshot = mapwise.QuestTargets:Snapshot(questID, "objective")
        Harness.assertTrue(snapshot.onQuest, "fake WoW quest state is active")
        Harness.assertTrue(#snapshot.objectives > 0,
          "FakeWoWClient supplies the quest's unfinished objective")

        local stops, missing, collectionError, unmapped =
          ToDo.QuestObjectiveProgress.CollectStops(mapwise, { questID }, {}, function() end)
        Harness.assertNil(collectionError)
        Harness.assertEqual(0, missing)
        Harness.assertEqual(0, #unmapped)
        local entryStop, objectiveStop, handInStop
        for _, stop in ipairs(stops) do
          if stop.kind == "dungeonEntry" then entryStop = stop
          elseif stop.kind == "objective" then objectiveStop = stop
          elseif stop.kind == "turnin" then handInStop = stop end
        end
        Harness.assertTrue(type(entryStop) == "table")
        Harness.assertTrue(type(objectiveStop) == "table")
        Harness.assertTrue(type(handInStop) == "table")
        Harness.assertEqual("dungeonEntry", entryStop.kind)
        Harness.assertEqual("drowned", entryStop.dungeonKey)
        Harness.assertEqual("Enter The Drowned City", entryStop.objectiveText)
        Harness.assertEqual(1, #entryStop.routeCandidates)
        Harness.assertEqual("1434", entryStop.routeCandidates[1].zone)
        Harness.assertTrue(math.abs(entryStop.routeCandidates[1].mx - 0.214) < 0.000001)
        Harness.assertTrue(math.abs(entryStop.routeCandidates[1].my - 0.279) < 0.000001)
        Harness.assertStringContains(table.concat(entryStop.details or {}, " "),
          "coordinates are unverified")
        Harness.assertEqual("objective", objectiveStop.kind)
        Harness.assertTrue(objectiveStop.noLocation,
          "the objective has no invented in-dungeon coordinates")
        Harness.assertEqual("drowned", objectiveStop.requiredDungeonKey)
        Harness.assertEqual("The Drowned City", objectiveStop.requiredZoneName)
        Harness.assertEqual(entryStop.routeKey, objectiveStop.requiredStopKeys[1],
          "the objective requires entering its dungeon zone")
        Harness.assertEqual(objectiveStop.routeKey, handInStop.requiredStopKeys[1],
          "the quest hand-in follows the mapped objective")

        local origin = { c = 0, x = 0, y = 0 }
        local route, _, _, orderingError = ToDo.RouteOrdering.OrderStops(
          stops, origin, mapwise.RoutePlanner, function() return 1 end, nil, true, true)
        Harness.assertNotNil(route, orderingError)
        Harness.assertEqual(2, #route)
        Harness.assertEqual(objectiveStop.routeKey, route[1].routeKey)
        Harness.assertEqual(entryStop.routeKey, route[1].dungeonRegionKey)
        Harness.assertEqual(2401, route[1].estimatedTravelSeconds)
        Harness.assertEqual(handInStop.routeKey, route[2].routeKey)

        local entrance = entryStop.points[1]
        local enteredRoute, _, _, enteredOrderingError = ToDo.RouteOrdering.OrderStops(
          stops, { c = entrance.c, x = entrance.x, y = entrance.y,
            dungeonKey = "drowned", dungeonName = "The Drowned City" }, mapwise.RoutePlanner,
          function() return 1 end, nil, true, true)
        Harness.assertNotNil(enteredRoute, enteredOrderingError)
        Harness.assertEqual(2, #enteredRoute)
        Harness.assertEqual(objectiveStop.routeKey, enteredRoute[1].routeKey)
        Harness.assertEqual(0, enteredRoute[1].estimatedTravelSeconds)
        Harness.assertEqual(handInStop.routeKey, enteredRoute[2].routeKey)
      end,
    },
    {
      name = "Quest 2398 uses Questie's known dungeon entrance for its turn-in",
      callback = function()
        Harness.assertTrue(questieDB.Quest.Exists(2398), "QuestieDB quest 2398")
        Harness.assertEqual("The Lost Dwarves", questieDB.Quest.Get(2398, "name"))
        local plan = mapwise.QuestTargets:Plan(2398)
        local databasePointCount = 0
        for _, record in ipairs(plan.turnIns or {}) do
          databasePointCount = databasePointCount + #(record.positions or {})
        end
        Harness.assertEqual(0, databasePointCount,
          "MapWise has no database coordinates for quest 2398's turn-in")

        local finishers = questieDB.Quest.Get(2398, "finishedBy")
        Harness.assertEqual(6906, finishers[1][1],
          "QuestieDB identifies Baelog as the finisher")
        local finisherSpawns = questieDB.Npc.Get(6906, "spawns")
        Harness.assertEqual(-1, finisherSpawns[1337][1][1],
          "QuestieDB marks Baelog's Uldaman spawn as unmapped")
        Harness.assertEqual(-1, finisherSpawns[1337][1][2])
        local zoneSupport = questieDB.Support.Get("ZoneDB")
        local dungeonData = zoneSupport.private.dungeons[1337]
        Harness.assertTrue(#dungeonData[4] > 0,
          "QuestieDB has known Uldaman entrance coordinates")

        local snapshot = mapwise.QuestTargets:Snapshot(2398, "turnin")
        Harness.assertTrue(snapshot.onQuest, "fake WoW quest state is active")
        Harness.assertTrue(snapshot.complete, "fake WoW quest is ready to turn in")
        Harness.assertEqual("no_turnin", snapshot.reason,
          "MapWise cannot resolve this finisher from its plan")
        Harness.assertEqual(0, #snapshot.targets)

        local stops, missing, collectionError, unmapped =
          ToDo.QuestObjectiveProgress.CollectStops(mapwise, {}, { 2398 }, function() end)
        Harness.assertNil(collectionError)
        Harness.assertEqual(0, #unmapped,
          "quest 2398 should not return as an unmapped turn-in")
        Harness.assertEqual(0, missing)
        Harness.assertEqual(2, #stops)
        local entryStop, handIn
        for _, stop in ipairs(stops) do
          if stop.kind == "dungeonEntry" then entryStop = stop
          elseif stop.kind == "turnin" then handIn = stop end
        end
        Harness.assertNotNil(entryStop, "the in-dungeon hand-in gets an entry step")
        Harness.assertNotNil(handIn)
        Harness.assertEqual("Enter Uldaman", entryStop.objectiveText)
        Harness.assertEqual("dungeon-entry:questie:1337", entryStop.routeKey)
        Harness.assertEqual(entryStop.routeKey, handIn.requiredStopKeys[1],
          "the hand-in follows entering Uldaman")
        Harness.assertEqual(2398, handIn.questID)
        Harness.assertEqual("Baelog", handIn.targetName)
        Harness.assertEqual(#dungeonData[4], #handIn.points)
        Harness.assertEqual(
          "Questie's finisher is inside a dungeon; routing to its known entrance.",
          handIn.details[1])
        Harness.assertEqual(
          "QuestieDB XP reward: 315 base XP at quest level 40.",
          handIn.details[2])
        local xpReward, xpQuestLevel = ToDo.QuestieSources.QuestXPReward(2398)
        Harness.assertEqual(315, xpReward)
        Harness.assertEqual(40, xpQuestLevel)
        for index, entrance in ipairs(dungeonData[4]) do
          Harness.assertEqual(entrance[2] / 100, handIn.points[index].mx)
          Harness.assertEqual(entrance[3] / 100, handIn.points[index].my)
          Harness.assertEqual(entrance[2] / 100, entryStop.routeCandidates[index].mx)
        end

        local seconds = ToDo.QuestXPProjection.EstimateStopTaskSeconds(entryStop, 40)
        Harness.assertEqual(0, seconds, "dungeon traversal is charged when exiting")
      end,
    },
    {
      name = "Quest 1022 completion requests a full refresh before its turn-in",
      callback = function()
        Harness.assertTrue(questieDB.Quest.Exists(1022), "QuestieDB quest 1022")
        local stops, _, collectionError =
          ToDo.QuestObjectiveProgress.CollectStops(mapwise, { 1022 }, {}, function() end)
        Harness.assertNil(collectionError)
        local objectiveStep
        for _, stop in ipairs(stops) do
          if stop.kind == "objective" and stop.questID == 1022 then
            objectiveStep = stop
            break
          end
        end
        Harness.assertTrue(type(objectiveStep) == "table",
          "quest 1022 starts with a routeable objective task")
        local futureTurnIn
        for _, stop in ipairs(stops) do
          if stop.kind == "turnin" and stop.questID == 1022 then
            futureTurnIn = stop
            break
          end
        end
        Harness.assertTrue(type(futureTurnIn) == "table",
          "an active quest includes its planned hand-in")
        Harness.assertTrue(futureTurnIn.futureTurnIn,
          "the hand-in is gated until objectives are complete")
        local requiredKeys = {}
        for _, key in ipairs(futureTurnIn.requiredStopKeys or {}) do
          requiredKeys[key] = true
        end
        for _, stop in ipairs(stops) do
          if stop.kind == "objective" and stop.questID == 1022 then
            Harness.assertTrue(type(stop.routeKey) == "string",
              "each routeable quest objective has a stable prerequisite key")
            Harness.assertTrue(requiredKeys[stop.routeKey],
              "the future hand-in depends on every routeable objective")
          end
        end

        local objectiveID = objectiveStep.questObjectiveIndex
        local required = tonumber(objectiveStep.objectiveRequired) or 1
        local completed = ToDo.RouteActionConfirmation.ObserveQuest(
          objectiveStep, "QUEST_LOG_UPDATE", nil,
          {
            changedQuestIDs = { [1022] = true },
            objectives = {
              {
                questID = 1022,
                objectiveID = objectiveID,
                current = {
                  numFulfilled = required,
                  numRequired = required,
                  finished = true,
                },
              },
            },
          },
          { [1022] = { complete = true } })
        Harness.assertEqual("confirmed", completed.status)

        completeQuests[1022] = true
        local completedStops, _, completedError =
          ToDo.QuestObjectiveProgress.CollectStops(mapwise, {}, { 1022 }, function() end)
        Harness.assertNil(completedError)
        local turnInStep
        for _, stop in ipairs(completedStops) do
          if stop.kind == "turnin" and stop.questID == 1022 then
            turnInStep = stop
            break
          end
        end
        Harness.assertTrue(type(turnInStep) == "table",
          "quest 1022 completion produces a routeable turn-in task")
        Harness.assertNil(turnInStep.futureTurnIn,
          "a completed quest hand-in is no longer marked as future")
      end,
    },
    {
      name = "unaccepted quest objectives match their live route keys on acceptance",
      callback = function()
        local fixture = ToDo.RealQuestFixture
        local questID, removedIndex = 1022
        for index, activeQuestID in ipairs(fixture.questIDs) do
          if activeQuestID == questID then
            removedIndex = index
            break
          end
        end
        Harness.assertNotNil(removedIndex, "quest 1022 is initially in the fake quest log")

        table.remove(fixture.questIDs, removedIndex)
        local ok, failure = pcall(function()
          local inactive = mapwise.QuestTargets:Snapshot(questID, "objective")
          Harness.assertFalse(inactive.onQuest,
            "the preview starts from a genuinely unaccepted quest")
          local pickup = { kind = "availableQuest", questID = questID }
          local preview, _, previewError =
            ToDo.AvailableQuest.AttachFutureStages(mapwise, { pickup }, function() end)
          Harness.assertNil(previewError)
          local pickupKey = "quest-accept:" .. questID
          Harness.assertEqual(pickupKey, pickup.routeKey)

          local plannedObjectives, plannedHandIn = {}, nil
          for _, stop in ipairs(preview) do
            if stop.questID == questID and stop.kind == "objective" then
              plannedObjectives[stop.routeKey] = stop
              Harness.assertTrue(stop.futureUntilAccepted)
              local requiresPickup = false
              for _, key in ipairs(stop.requiredStopKeys or {}) do
                if key == pickupKey then requiresPickup = true end
              end
              Harness.assertTrue(requiresPickup)
            elseif stop.questID == questID and stop.kind == "turnin" then
              plannedHandIn = stop
            end
          end
          Harness.assertTrue(next(plannedObjectives) ~= nil,
            "pre-accept planning creates routeable objective tasks")
          Harness.assertTrue(type(plannedHandIn) == "table",
            "pre-accept planning includes the future hand-in")
          Harness.assertTrue(plannedHandIn.futureUntilAccepted)
          Harness.assertTrue(plannedHandIn.futureTurnIn)

          table.insert(fixture.questIDs, removedIndex, questID)
          local active, _, activeError =
            ToDo.QuestObjectiveProgress.CollectStops(mapwise, { questID }, {}, function() end)
          Harness.assertNil(activeError)
          local activeKeys = {}
          for _, stop in ipairs(active) do
            if stop.questID == questID and stop.kind == "objective" then
              activeKeys[stop.routeKey] = true
            end
          end
          for routeKey in pairs(plannedObjectives) do
            Harness.assertTrue(activeKeys[routeKey],
              "acceptance preserves the planned objective key " .. routeKey)
          end
          local starters, starterError =
            ToDo.QuestieSources.QuestStarterPoints(fixture.wow, questID, true)
          Harness.assertNotNil(starters, starterError)
          Harness.assertTrue(#starters > 0, "the held quest has a mapped NPC or object starter")
          pickup.points = starters
          for _, stop in ipairs(preview) do
            stop.conditionalAvailabilityQuestID = questID
          end
          local state = ToDo.ActionState.Create({
            level = 60, activeQuests = { [questID] = true }, completedQuests = {},
            questObjectives = { [questID] = { { current = 0, required = 1 } } },
          })
          local availability = { questIDs = {}, available = { [questID] = false } }
          local discovery = {
            conditionalStops = preview, recoveryStops = preview,
            affectedQuestIDs = function() return { questID } end,
            evaluateQuestIDs = function(projected)
              local available = not projected.activeQuests[questID]
              return { available = { [questID] = available }, excluded = {} }
            end,
            createDiscoverStops = function() return function() return {} end end,
          }
          local projected, accepted = ToDo.GoalQuestDiscovery.ProjectAbandons({
            tasks = active,
            planningContext = {
              goalState = state, discovery = discovery,
              availableQuestProjection = { availability = availability },
            },
          }, { { questID = questID, starterPoint = starters[1] } })
          Harness.assertNotNil(projected, accepted)
          Harness.assertEqual(1, #accepted, "the real quest can use its cached future stages")
          local projectedPickup, projectedObjective, projectedHandIn
          for _, stop in ipairs(projected.tasks) do
            if stop.questID == questID and stop.kind == "availableQuest" then projectedPickup = stop end
            if stop.questID == questID and stop.kind == "objective" then projectedObjective = stop end
            if stop.questID == questID and stop.kind == "turnin" then projectedHandIn = stop end
          end
          Harness.assertNotNil(projectedPickup)
          Harness.assertTrue(#projectedPickup.points > 0, "the real pickup remains located")
          Harness.assertNotNil(projectedObjective)
          Harness.assertTrue(#projectedObjective.points > 0, "the real objective remains located")
          Harness.assertNotNil(projectedHandIn)
          Harness.assertTrue(#projectedHandIn.points > 0, "the real hand-in remains located")
          Harness.assertTrue(state.activeQuests[questID], "actual quest state is unchanged")
        end)
        if fixture.questIDs[removedIndex] ~= questID then
          table.insert(fixture.questIDs, removedIndex, questID)
        end
        Harness.assertTrue(ok, failure)
      end,
    },
    {
      name = "Quest 577 partial item progress from FakeWoW does not rebuild or sort",
      callback = function()
        local fixture = ToDo.RealQuestFixture
        Harness.assertTrue(questieDB.Quest.Exists(577), "QuestieDB quest 577")
        Harness.assertEqual(questieDB.Quest.Get(577, "name"), fixture.questTitles[577])

        local plan = mapwise.QuestTargets:Plan(577)
        local objectiveRows = fixture.objectivesByQuest[577]
        local itemGoal, objective
        for _, goal in ipairs(plan.goals or {}) do
          if goal.kind == "item" and questieDB.Item.Exists(goal.id) and #goal.points > 0 then
            for index, row in ipairs(objectiveRows or {}) do
              if row.type == "item" and row.text == goal.label
                and tonumber(row.numRequired)
                and (tonumber(row.numFulfilled) or 0) < row.numRequired
                and row.finished ~= true then
                itemGoal, objective = goal, row
                break
              end
            end
          end
          if itemGoal then break end
        end
        local questObjectiveText = questieDB.Quest.Get(577, "objectivesText") or {}
        Harness.assertTrue(type(itemGoal) == "table",
          "QuestieDB and MapWise provide a routeable item objective for quest 577")
        local describedRequired = tonumber(table.concat(questObjectiveText, " "):match("%d+"))
        Harness.assertEqual(describedRequired, objective.numRequired,
          "FakeWoW uses the item count described by QuestieDB")
        Harness.assertTrue(objective.numRequired > 1,
          "quest 577 supports an incomplete item-progress state")

        local function collectStops()
          local stops, _, collectionError =
            ToDo.QuestObjectiveProgress.CollectStops(mapwise, { 577 }, {}, function() end)
          Harness.assertNil(collectionError)
          return stops
        end
        local initialStops = collectStops()
        Harness.assertTrue(#initialStops > 0, "quest 577 has a route task")
        local current = initialStops[1].points[1]
        local initialRoute, _, _, initialSortError = ToDo.RouteOrdering.OrderStops(
          initialStops, current, mapwise.RoutePlanner, function() return 1 end,
          nil, true, true)
        Harness.assertNotNil(initialRoute, initialSortError)
        local initialTaskCount = #initialRoute

        local generation, buildCount, sortCount = 0, 0, 0
        local lifecycle = {}
        function lifecycle:ScheduleRefresh()
          generation = generation + 1
          return generation
        end
        function lifecycle:IsRefreshCurrent(value) return value == generation end
        function lifecycle:TakePendingRefresh() return nil end

        local enabled = {
          questSources = true,
          availableQuests = false,
          bookPickups = false,
          bookTurnIns = false,
          skills = true,
        }
        local routeTasks = initialRoute
        local coordinator = ToDo.RouteRefreshCoordinator.New({
          lifecycle = lifecycle,
          policy = ToDo.RouteEventPolicy,
          enabled = function() return enabled end,
          canRun = function() return true end,
          isBuilding = function() return false end,
          after = function(_, callback) callback(); return true end,
          build = function()
            buildCount = buildCount + 1
            local stops = collectStops()
            local ordered, _, _, sortError = ToDo.RouteOrdering.OrderStops(
              stops, current, mapwise.RoutePlanner, function() return 1 end,
              nil, true, true)
            Harness.assertNotNil(ordered, sortError)
            routeTasks = ordered
            sortCount = sortCount + 1
          end,
        })

        local previousBagCount = fixture.wow:GetBagCount(itemGoal.id)
        fixture.wow:On("BAG_UPDATE_DELAYED", function()
          local currentBagCount = fixture.wow:GetBagCount(itemGoal.id)
          local changed = currentBagCount ~= previousBagCount
          previousBagCount = currentBagCount
          coordinator:OnEvent("BAG_UPDATE_DELAYED", false,
            "Quest objective item picked up", changed)
        end)

        local questLogAPI = { C_QuestLog = fixture.wow.C_QuestLog }
        local tracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
        Harness.assertTrue(tracker:Prime(questLogAPI))
        local questLogChanged, questDiff
        Harness.assertTrue(fixture.wow:Off("QUEST_LOG_UPDATE", ToDo.HandleAddonEvent),
          "isolate the test's route coordinator from the addon's event listener")
        fixture.wow:On("QUEST_LOG_UPDATE", function()
          questLogChanged, questDiff = tracker:Observe(questLogAPI)
          coordinator:OnEvent("QUEST_LOG_UPDATE", false,
            "Quest objective item progress", questLogChanged, questDiff)
        end)

        fixture.wow:SetBagCount(itemGoal.id, 2)
        objective.numFulfilled = 2
        fixture.wow:Emit("QUEST_LOG_UPDATE")

        Harness.assertTrue(questLogChanged,
          "FakeWoW quest log reports incomplete objective progress")
        Harness.assertTrue(questDiff.changedQuestIDs[577])
        Harness.assertNil(questDiff.quests[577],
          "quest completion remains unchanged")
        Harness.assertFalse(completeQuests[577] == true)

        local partialStops = collectStops()
        Harness.assertEqual(initialTaskCount, #partialStops,
          "an objective-item bag update preserves the route task count")
        Harness.assertEqual(0, buildCount, "an objective-item bag update does not rebuild")
        Harness.assertEqual(0, sortCount, "an objective-item bag update does not sort")
        Harness.assertEqual(initialTaskCount, #routeTasks,
          "the existing route remains unchanged")
        fixture.wow:On("QUEST_LOG_UPDATE", ToDo.HandleAddonEvent)
      end,
    },
    {
      name = "Quest 338 page objectives do not become unmapped tasks",
      callback = function()
        Harness.assertTrue(questieDB.Quest.Exists(338), "QuestieDB quest 338")
        Harness.assertEqual("The Green Hills of Stranglethorn",
          questieDB.Quest.Get(338, "name"))
        local childQuests = questieDB.Quest.Get(338, "childQuests")
        Harness.assertEqual(4, #childQuests)
        for index, childID in ipairs(childQuests) do
          Harness.assertEqual(338, questieDB.Quest.Get(childID, "parentQuest"))
          Harness.assertEqual(childID,
            questieDB.Item.Get(2755 + index, "questRewards")[1])
        end
        local plan = mapwise.QuestTargets:Plan(338)
        Harness.assertEqual(4, #plan.goals, "Quest 338 has four page objectives")
        for _, goal in ipairs(plan.goals) do
          Harness.assertEqual("item", goal.kind)
        end
        local childPlan = mapwise.QuestTargets:Plan(339)
        Harness.assertEqual(4, #childPlan.goals,
          "Chapter I has four actual page-item objectives")
        for _, goal in ipairs(childPlan.goals) do
          Harness.assertTrue(#goal.points > 0,
            "QuestieDB provides routeable sources for " .. tostring(goal.label))
        end

        local snapshot = mapwise.QuestTargets:Snapshot(338, "objective")
        Harness.assertTrue(snapshot.onQuest, "fake WoW quest state is active")
        Harness.assertEqual(4, #snapshot.objectives)

        local stops, missing, collectionError, unmapped =
          ToDo.QuestObjectiveProgress.CollectStops(mapwise, { 338 }, {}, function() end)
        Harness.assertNil(collectionError)
        if #unmapped > 0 then
          local reasons = {}
          for _, row in ipairs(unmapped) do
            reasons[#reasons + 1] = tostring(row.title) .. ": " .. tostring(row.reason)
          end
          Harness.assertTrue(false,
            "Quest 338 should not contain unmapped pages: " .. table.concat(reasons, " | "))
        end
        Harness.assertEqual(0, missing)
        local objectiveCount, futureTurnInCount = 0, 0
        local pagesByChild = {}
        for _, stop in ipairs(stops) do
          if stop.kind == "objective" then
            objectiveCount = objectiveCount + 1
            Harness.assertTrue(stop.questID >= 339 and stop.questID <= 342,
              "chapter page task points to its rewarding child quest")
            Harness.assertTrue(#stop.points > 0, "each page objective has a routeable location")
            pagesByChild[stop.questID] = (pagesByChild[stop.questID] or 0) + 1
          elseif stop.kind == "turnin" then
            futureTurnInCount = futureTurnInCount + 1
            Harness.assertTrue(stop.futureTurnIn,
              "the parent quest's planned hand-in is shown as a future task")
          end
        end
        Harness.assertEqual(15, objectiveCount)
        Harness.assertEqual(1, futureTurnInCount)
        Harness.assertEqual(4, pagesByChild[339])
        Harness.assertEqual(4, pagesByChild[340])
        Harness.assertEqual(4, pagesByChild[341])
        Harness.assertEqual(3, pagesByChild[342])
      end,
    },
    {
      name = "Quest 338 does not duplicate a child chapter that is already active",
      callback = function()
        local fixture = ToDo.RealQuestFixture
        local childPlan = mapwise.QuestTargets:Plan(339)
        fixture.questTitles[339] = questieDB.Quest.Get(339, "name")
        fixture.wow.quests[339] = { active = true }
        fixture.questIDs[#fixture.questIDs + 1] = 339
        fixture.objectivesByQuest[339] = {}
        for _, goal in ipairs(childPlan.goals) do
          fixture.objectivesByQuest[339][#fixture.objectivesByQuest[339] + 1] = {
            text = goal.label,
            type = goal.kind,
            numFulfilled = 0,
            numRequired = 1,
            finished = false,
          }
        end

        local stops, missing, collectionError, unmapped =
          ToDo.QuestObjectiveProgress.CollectStops(mapwise, { 338, 339 }, {}, function() end)
        Harness.assertNil(collectionError)
        Harness.assertEqual(0, #unmapped)
        Harness.assertEqual(0, missing)
        local objectiveCount, futureTurnInCount = 0, 0
        local pagesByChild = {}
        for _, stop in ipairs(stops) do
          if stop.kind == "objective" then
            objectiveCount = objectiveCount + 1
            pagesByChild[stop.questID] = (pagesByChild[stop.questID] or 0) + 1
          elseif stop.kind == "turnin" then
            futureTurnInCount = futureTurnInCount + 1
            Harness.assertTrue(stop.futureTurnIn)
          end
        end
        Harness.assertEqual(15, objectiveCount)
        Harness.assertEqual(2, futureTurnInCount)
        local parentTurnIn, activeChildTurnIn
        for _, stop in ipairs(stops) do
          if stop.kind == "turnin" and stop.questID == 338 then
            parentTurnIn = stop
          elseif stop.kind == "turnin" and stop.questID == 339 then
            activeChildTurnIn = stop
          end
        end
        Harness.assertTrue(type(parentTurnIn) == "table")
        Harness.assertTrue(type(activeChildTurnIn) == "table")
        local parentPrerequisites = {}
        for _, key in ipairs(parentTurnIn.requiredStopKeys or {}) do
          parentPrerequisites[key] = true
        end
        Harness.assertTrue(parentPrerequisites[activeChildTurnIn.routeKey],
          "the parent hand-in waits for its active child quest's hand-in")
        Harness.assertEqual(4, pagesByChild[339])
        Harness.assertEqual(4, pagesByChild[340])
        Harness.assertEqual(4, pagesByChild[341])
        Harness.assertEqual(3, pagesByChild[342])
      end,
    },
  }
end
