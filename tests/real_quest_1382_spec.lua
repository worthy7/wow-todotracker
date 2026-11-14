return function(Harness, ToDo, questieDB, mapwise, completeQuests)
  return {
    {
      name = "QuestieDB extra-objective mob references resolve to MapWise points",
      callback = function()
        Harness.assertTrue(questieDB.Quest.Exists(1382), "QuestieDB quest 1382")
        Harness.assertEqual("Strange Alliance", questieDB.Quest.Get(1382, "name"))
        local extraObjectives = questieDB.Quest.Get(1382, "extraObjectives") or {}
        Harness.assertTrue(#extraObjectives > 0,
          "QuestieDB quest 1382 extra objectives")

        local plan = mapwise.QuestTargets:Plan(1382)
        local snapshot = mapwise.QuestTargets:Snapshot(1382, "objective")
        Harness.assertTrue(snapshot.onQuest, "fake WoW quest state is active")
        Harness.assertEqual(1, #snapshot.objectives)
        Harness.assertEqual("reputation", snapshot.objectives[1].kind)
        Harness.assertEqual("no_coordinates", snapshot.reason)
        Harness.assertEqual(0, #plan.goals[1].points)

        Harness.assertTrue(type(ToDo.QuestObjectiveProgress) == "table"
          and type(ToDo.QuestObjectiveProgress.CollectStops) == "function",
          "production quest collector is available")
        local stops, missing, collectionError, unmapped =
          ToDo.QuestObjectiveProgress.CollectStops(mapwise, { 1382 }, {}, function() end)
        Harness.assertNil(collectionError)
        Harness.assertTrue(#unmapped == 0, "quest 1382 should not return as an unmapped task")
        Harness.assertEqual(0, missing)
        Harness.assertEqual(1, #stops)
        Harness.assertEqual(1382, stops[1].questID)
        Harness.assertTrue(#stops[1].points > 0, "quest objective stop has routeable points")
        Harness.assertTrue(#stops[1].mobTargetNames > 1,
          "quest objective stop retains all QuestieDB mob target names")
        Harness.assertEqual(
          "Using QuestieDB extra-objective mob references and MapWise spawn locations.",
          stops[1].details[1])
        for _, point in ipairs(stops[1].points) do
          Harness.assertTrue(tonumber(point.c) ~= nil, "MapWise point has a continent ID")
          Harness.assertTrue(tonumber(point.zone) ~= nil, "MapWise point has a map ID")
          Harness.assertTrue(type(point.x) == "number" and type(point.y) == "number",
            "MapWise point has world coordinates")
        end
      end,
    },
    {
      name = "Quest 95534 uses the WoW quest-map marker when sources have no coordinates",
      callback = function()
        Harness.assertTrue(questieDB.Quest.Exists(95534), "QuestieDB quest 95534")
        Harness.assertEqual("Strahnbrad Mystery", questieDB.Quest.Get(95534, "name"))
        local plan = mapwise.QuestTargets:Plan(95534)
        Harness.assertTrue(#plan.goals == 0
          or #(plan.goals[1].points or {}) == 0,
          "Questie/MapWise has no database coordinates for quest 95534")

        local snapshot = mapwise.QuestTargets:Snapshot(95534, "objective")
        Harness.assertTrue(snapshot.onQuest, "fake WoW quest state is active")
        Harness.assertEqual(1, #snapshot.objectives)
        Harness.assertNil(snapshot.reason, "client quest POI resolves the MapWise snapshot")
        Harness.assertEqual(1, #snapshot.targets)
        Harness.assertEqual("client", snapshot.targets[1].source)
        Harness.assertEqual(0.25, snapshot.targets[1].point.mx)
        Harness.assertEqual(0.75, snapshot.targets[1].point.my)

        local stops, missing, collectionError, unmapped =
          ToDo.QuestObjectiveProgress.CollectStops(mapwise, { 95534 }, {}, function() end)
        Harness.assertNil(collectionError)
        Harness.assertEqual(0, #unmapped,
          "quest 95534 should not return as an unmapped task")
        Harness.assertEqual(0, missing)
        Harness.assertEqual(1, #stops)
        Harness.assertEqual(95534, stops[1].questID)
        Harness.assertEqual(1, #stops[1].points)
        Harness.assertEqual(0.25, stops[1].points[1].mx)
        Harness.assertEqual(0.75, stops[1].points[1].my)
        Harness.assertEqual(
          "Using the WoW client quest-map marker as a final location fallback.",
          stops[1].details[1])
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
        Harness.assertEqual(1, #stops)
        Harness.assertEqual("turnin", stops[1].kind)
        Harness.assertEqual(2398, stops[1].questID)
        Harness.assertEqual("Baelog", stops[1].targetName)
        Harness.assertEqual(#dungeonData[4], #stops[1].points)
        Harness.assertEqual(
          "Questie's finisher is inside a dungeon; routing to its known entrance.",
          stops[1].details[1])
        for index, entrance in ipairs(dungeonData[4]) do
          Harness.assertEqual(entrance[2] / 100, stops[1].points[index].mx)
          Harness.assertEqual(entrance[3] / 100, stops[1].points[index].my)
        end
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
        Harness.assertTrue(ToDo.RouteActionConfirmation.RequiresFullRouteRefresh(completed),
          "completed quest objectives must recollect sources to add the turn-in task")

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
        Harness.assertEqual(15, #stops)
        local pagesByChild = {}
        for _, stop in ipairs(stops) do
          Harness.assertTrue(stop.questID >= 339 and stop.questID <= 342,
            "chapter page task points to its rewarding child quest")
          Harness.assertEqual("objective", stop.kind)
          Harness.assertTrue(#stop.points > 0, "each page objective has a routeable location")
          pagesByChild[stop.questID] = (pagesByChild[stop.questID] or 0) + 1
        end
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
        Harness.assertEqual(15, #stops)
        local pagesByChild = {}
        for _, stop in ipairs(stops) do
          pagesByChild[stop.questID] = (pagesByChild[stop.questID] or 0) + 1
        end
        Harness.assertEqual(4, pagesByChild[339])
        Harness.assertEqual(4, pagesByChild[340])
        Harness.assertEqual(4, pagesByChild[341])
        Harness.assertEqual(3, pagesByChild[342])
      end,
    },
  }
end
