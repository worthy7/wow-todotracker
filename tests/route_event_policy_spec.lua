return function(Harness, loadAddonChunk, fixtures)
  local ToDo = {}
  local loaded, loadError = pcall(loadAddonChunk, "RouteEventPolicy.lua", ToDo)
  if not loaded then
    Harness.test("RouteEventPolicy exposes state-change refresh rules", function()
      error("EXPECTED RED: RouteEventPolicy.lua is missing or failed to load: "
        .. tostring(loadError), 0)
    end)
    return
  end

  local policy = ToDo.RouteEventPolicy
  Harness.test("planner event bindings subscribe to recipe learning, not QUEST_REMOVED", function()
    local registeredEvents
    local wow = { SlashCmdList = {} }
    local bindingNamespace = {
      HandlePlannerCommand = function() end,
      Ports = {
        Get = function() return wow end,
        RegisterEvents = function(events)
          registeredEvents = events
          return {}
        end,
      },
    }

    loadAddonChunk("PlannerBindings.lua", bindingNamespace)

    local questRemovedSubscribed, recipeLearnedSubscribed = false, false
    for _, eventName in ipairs(registeredEvents or {}) do
      if eventName == "QUEST_REMOVED" then questRemovedSubscribed = true end
      if eventName == "NEW_RECIPE_LEARNED" then recipeLearnedSubscribed = true end
    end
    Harness.assertFalse(questRemovedSubscribed)
    Harness.assertTrue(recipeLearnedSubscribed)
  end)

  local confirmationLoaded, confirmationError =
    pcall(loadAddonChunk, "RouteActionConfirmation.lua", ToDo)
  Harness.assertTrue(confirmationLoaded, confirmationError)
  local confirmation = ToDo.RouteActionConfirmation
  local function questDiff(eventName)
    local added, removed = {}, {}
    if eventName == "QUEST_ACCEPTED" then added[101] = true
    else removed[101] = true end
    return {
      addedQuestIDs = added,
      removedQuestIDs = removed,
      changedQuestIDs = { [101] = true },
      quests = {},
      objectives = {},
    }
  end

  local function should(eventName, enabled, eventStateChanged, diff)
    return policy.ShouldRefresh(eventName, enabled, eventStateChanged, diff)
  end

  Harness.test("quest-log changes never schedule source evaluation", function()
    local disabled = {
      questObjectives = false, pvpQuests = false, availableQuests = false,
    }
    for _, eventName in ipairs({
      "QUEST_LOG_UPDATE", "QUEST_WATCH_UPDATE",
      "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN",
    }) do
      Harness.assertFalse(should(eventName, disabled, true, questDiff(eventName)))
    end

    local quests = { questSources = true }
    Harness.assertFalse(should("QUEST_LOG_UPDATE", quests, false), "unchanged quest log")
    Harness.assertFalse(should("QUEST_LOG_UPDATE", quests, true), "missing quest snapshot")
    Harness.assertFalse(should("QUEST_LOG_UPDATE", quests, true, questDiff("QUEST_ACCEPTED")))
    local readinessChange = {
      addedQuestIDs = {}, removedQuestIDs = {}, changedQuestIDs = { [101] = true },
      quests = { [101] = {
        previous = { complete = false, failed = false },
        current = { complete = true, failed = false },
      } },
      objectives = {},
    }
    Harness.assertFalse(should("QUEST_LOG_UPDATE", quests, true, readinessChange))
    Harness.assertFalse(policy.ShouldRefresh(
      "QUEST_LOG_UPDATE", quests, true, readinessChange, true),
      "already-reconciled route actions do not schedule a second evaluation")
    Harness.assertFalse(should("QUEST_LOG_UPDATE", disabled, true, readinessChange),
      "disabled quest sources do not schedule evaluation")
    Harness.assertFalse(should("QUEST_LOG_UPDATE", quests, true, {
      addedQuestIDs = {}, removedQuestIDs = {}, quests = {
        [101] = {
          previous = { complete = false, failed = false },
          current = { complete = false, failed = false },
        },
      }, objectives = {},
    }), "ordinary objective progress does not refresh task sources")
    Harness.assertFalse(should("QUEST_WATCH_UPDATE", quests, false,
      questDiff("QUEST_ACCEPTED")), "unchanged watched quest")
    Harness.assertFalse(should("QUEST_WATCH_UPDATE", quests, true,
      questDiff("QUEST_ACCEPTED")))
    Harness.assertFalse(should("QUEST_POI_UPDATE", disabled))
    Harness.assertFalse(should("QUEST_POI_UPDATE", quests))

    for _, eventName in ipairs({ "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN" }) do
      Harness.assertFalse(should(eventName, quests), eventName .. " without state delta")
      Harness.assertFalse(should(eventName, quests, false, questDiff(eventName)),
        eventName .. " with unchanged state")
      Harness.assertFalse(should(eventName, quests, true, questDiff(eventName)),
        eventName .. " with confirmed state delta")
    end

    Harness.assertFalse(should("QUEST_LOG_UPDATE", { availableQuests = true }, true,
      questDiff("QUEST_ACCEPTED")))
    Harness.assertFalse(should("QUEST_ACCEPTED", { availableQuests = true }, true,
      questDiff("QUEST_ACCEPTED")))
    Harness.assertFalse(should("QUEST_ACCEPTED", quests, true,
      questDiff("QUEST_TURNED_IN")), "event and snapshot action mismatch")
    Harness.assertFalse(should("TAXIMAP_OPENED", { flightPaths = true }, true))
    Harness.assertFalse(should("TAXI_NODE_STATUS_CHANGED", { flightPaths = true }, true))
  end)

  Harness.test("quest log snapshots ignore UI changes and detect quest progress", function()
    local entries = {
      { questID = 101, isComplete = false },
      { isHeader = true, title = "Zone Header", isCollapsed = false },
    }
    local objectives = {
      [101] = {
        {
          type = "monster",
          text = "Defeat the guards",
          numFulfilled = 0,
          numRequired = 3,
          finished = false,
        },
      },
    }
    local complete = {}
    local questLog = {}
    function questLog.GetNumQuestLogEntries() return #entries end
    function questLog.GetInfo(index) return entries[index] end
    function questLog.GetQuestObjectives(questID) return objectives[questID] or {} end
    function questLog.IsComplete(questID) return complete[questID] == true end

    local tracker = policy.NewQuestLogTracker()
    local api = { C_QuestLog = questLog }
    Harness.assertTrue(tracker:Prime(api))
    Harness.assertFalse(tracker:Observe(api))

    entries[2].isCollapsed = true
    entries[1].title = "A renamed UI label"
    Harness.assertFalse(tracker:Observe(api))

    objectives[101][1].numFulfilled = 1
    local changed, diff = tracker:Observe(api)
    Harness.assertTrue(changed)
    Harness.assertEqual(1, #diff.objectives)
    Harness.assertEqual(101, diff.objectives[1].questID)
    Harness.assertEqual(1, diff.objectives[1].objectiveID)
    Harness.assertEqual(1, diff.objectives[1].current.numFulfilled)
    Harness.assertFalse(tracker:Observe(api))

    complete[101] = true
    changed, diff = tracker:Observe(api)
    Harness.assertTrue(changed)
    Harness.assertTrue(diff.changedQuestIDs[101])
    Harness.assertTrue(diff.quests[101].current.complete)

    local failed = {}
    function questLog.IsFailed(questID) return failed[questID] == true end
    tracker:Observe(api)
    failed[101] = true
    changed, diff = tracker:Observe(api)
    Harness.assertTrue(changed, "a timed quest failing is a quest-log change")
    Harness.assertTrue(diff.changedQuestIDs[101])
    local refresh = policy.SourcesToRefresh("QUEST_LOG_UPDATE", {}, diff, true)
    Harness.assertNil(next(refresh),
      "a failed quest is reconciled from loaded tasks without source collection")
  end)

  Harness.test("quest-log objective updates inspect known quests before a full scan", function()
    local entries = {
      { questID = 101, isComplete = false },
      { questID = 202, isComplete = false },
    }
    local objectives = {
      [101] = { { type = "item", text = "Find a token",
        numFulfilled = 0, numRequired = 2, finished = false } },
      [202] = { { type = "monster", text = "Defeat guards",
        numFulfilled = 0, numRequired = 3, finished = false } },
    }
    local fullScans, indexedLookups = 0, 0
    local questLog = {
      GetNumQuestLogEntries = function()
        fullScans = fullScans + 1
        return #entries
      end,
      GetInfo = function(index) return entries[index] end,
      GetLogIndexForQuestID = function(questID)
        indexedLookups = indexedLookups + 1
        for index, entry in ipairs(entries) do
          if entry.questID == questID then return index end
        end
        return 0
      end,
      GetQuestObjectives = function(questID) return objectives[questID] or {} end,
    }
    local tracker = policy.NewQuestLogTracker()
    local api = { C_QuestLog = questLog }
    Harness.assertTrue(tracker:Prime(api))
    local scansBeforeProgress = fullScans

    objectives[101][1].numFulfilled = 1
    local changed, diff = tracker:ObserveEvent("QUEST_LOG_UPDATE", api)

    Harness.assertTrue(changed)
    Harness.assertEqual(scansBeforeProgress, fullScans,
      "known objective progress should not enumerate every quest-log entry")
    Harness.assertEqual(2, indexedLookups)
    Harness.assertEqual(1, #diff.objectives)
    Harness.assertEqual(101, diff.objectives[1].questID)
  end)

  Harness.test("an early quest-accepted event does not consume the confirming log update", function()
    local entries = {}
    local questLog = {
      GetNumQuestLogEntries = function() return #entries end,
      GetInfo = function(index) return entries[index] end,
      GetLogIndexForQuestID = function(questID)
        for index, entry in ipairs(entries) do
          if entry.questID == questID then return index end
        end
        return 0
      end,
      GetQuestObjectives = function() return {} end,
    }
    local tracker = policy.NewQuestLogTracker()
    local api = { C_QuestLog = questLog }
    Harness.assertTrue(tracker:Prime(api))
    tracker:ObserveEvent("QUEST_TURNED_IN", api, 999)

    local changed, diff = tracker:ObserveEvent("QUEST_ACCEPTED", api, 101)
    Harness.assertFalse(changed)
    Harness.assertNil(diff.addedQuestIDs[101])

    entries[1] = { questID = 101, isComplete = false }
    changed, diff = tracker:ObserveEvent("QUEST_LOG_UPDATE", api)
    Harness.assertTrue(changed)
    Harness.assertTrue(diff.addedQuestIDs[101])
  end)

  Harness.test("quest turn-in waits for the quest log to confirm removal", function()
    local readCount = 0
    local entries = { { questID = 101, isComplete = true } }
    local questLog = {
      GetNumQuestLogEntries = function()
        readCount = readCount + 1
        return #entries
      end,
      GetInfo = function(index) return entries[index] end,
      GetLogIndexForQuestID = function(id)
        return entries[1] and entries[1].questID == id and 1 or 0
      end,
      GetQuestObjectives = function() return {} end,
    }
    local tracker = policy.NewQuestLogTracker()
    local api = { C_QuestLog = questLog }
    Harness.assertTrue(tracker:Prime(api))
    local readsBeforeTurnIn = readCount

    local changed, diff = tracker:ObserveEvent("QUEST_TURNED_IN", api, 101)

    Harness.assertFalse(changed)
    Harness.assertEqual(readsBeforeTurnIn, readCount,
      "the event checks only the affected quest")
    Harness.assertNotNil(tracker.snapshot[101])
    Harness.assertNil(diff.removedQuestIDs[101])

    entries[1] = nil
    changed, diff = tracker:ObserveEvent("QUEST_LOG_UPDATE", api)
    Harness.assertTrue(changed)
    Harness.assertNil(tracker.snapshot[101])
    Harness.assertTrue(diff.removedQuestIDs[101])
    Harness.assertTrue(diff.changedQuestIDs[101])
    Harness.assertTrue(diff.confirmedTurnInQuestIDs[101])
  end)

  Harness.test("a duplicate quest removal after turn-in is a no-op", function()
    local entries = { { questID = 101, isComplete = true } }
    local questLog = {
      GetNumQuestLogEntries = function() return #entries end,
      GetInfo = function(index) return entries[index] end,
      GetLogIndexForQuestID = function(id)
        return entries[1] and entries[1].questID == id and 1 or 0
      end,
      GetQuestObjectives = function() return {} end,
    }
    local tracker = policy.NewQuestLogTracker()
    local api = { C_QuestLog = questLog }
    Harness.assertTrue(tracker:Prime(api))
    entries[1] = nil
    tracker:ObserveEvent("QUEST_TURNED_IN", api, 101)

    local changed, diff = tracker:ObserveEvent("QUEST_REMOVED", api, 101)

    Harness.assertFalse(changed)
    Harness.assertNil(diff.changedQuestIDs[101])
  end)

  Harness.test("quest objective events compare the full log without duplicating changes", function()
    local client = fixtures.FakeWoWClient.new({
      quests = {
        [101] = { active = true },
        [202] = { active = true },
      },
      questObjectives = {
        [101] = {
          [1] = {
            text = "Defeat three guards",
            current = 0,
            required = 3,
            complete = false,
          },
        },
        [202] = {
          [1] = {
            text = "Collect two herbs",
            current = 0,
            required = 2,
            complete = false,
          },
        },
      },
    })
    local questLog = client.C_QuestLog
    local reads = { entries = 0, info = 0, objectives = {} }
    local getNumQuestLogEntries = questLog.GetNumQuestLogEntries
    local getInfo = questLog.GetInfo
    local getQuestObjectives = questLog.GetQuestObjectives
    questLog.GetNumQuestLogEntries = function(...)
      reads.entries = reads.entries + 1
      return getNumQuestLogEntries(...)
    end
    questLog.GetInfo = function(...)
      reads.info = reads.info + 1
      return getInfo(...)
    end
    questLog.GetQuestObjectives = function(questID, ...)
      reads.objectives[questID] = (reads.objectives[questID] or 0) + 1
      return getQuestObjectives(questID, ...)
    end

    local tracker = policy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    reads.entries, reads.info, reads.objectives = 0, 0, {}
    local eventResults = {}
    client:On("QUEST_WATCH_UPDATE", function(eventName, questID)
      eventResults[#eventResults + 1] = {
        eventName,
        tracker:ObserveEvent(eventName, client, questID),
      }
    end)
    client:On("QUEST_LOG_UPDATE", function(eventName, questID)
      eventResults[#eventResults + 1] = {
        eventName,
        tracker:ObserveEvent(eventName, client, questID),
      }
    end)

    client:CompleteQuestObjective(101, 1, 3, 1)

    Harness.assertEqual(2, #eventResults)
    Harness.assertEqual("QUEST_WATCH_UPDATE", eventResults[1][1])
    Harness.assertTrue(eventResults[1][2])
    Harness.assertEqual(1, #eventResults[1][3].objectives)
    Harness.assertEqual(101, eventResults[1][3].objectives[1].questID)
    Harness.assertEqual(1, eventResults[1][3].objectives[1].current.numFulfilled)
    Harness.assertEqual("QUEST_LOG_UPDATE", eventResults[2][1])
    Harness.assertFalse(eventResults[2][2])
    Harness.assertEqual(0, #eventResults[2][3].objectives)
    Harness.assertEqual(1, reads.entries)
    Harness.assertEqual(3, reads.info)
    Harness.assertEqual(2, reads.objectives[101])
    Harness.assertEqual(1, reads.objectives[202])
  end)

  Harness.test("a general quest log update detects changes to another quest", function()
    local client = fixtures.FakeWoWClient.new({
      quests = { [101] = { active = true }, [202] = { active = true } },
      questObjectives = {
        [101] = { [1] = { current = 0, required = 2, complete = false } },
        [202] = { [1] = { current = 0, required = 2, complete = false } },
      },
    })
    local tracker = policy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    client.actionState.questObjectives[101][1].current = 1
    local changed = tracker:ObserveEvent("QUEST_WATCH_UPDATE", client, 101)
    Harness.assertTrue(changed)
    client.actionState.questObjectives[202][1].current = 1
    local logChanged, diff = tracker:ObserveEvent("QUEST_LOG_UPDATE", client)
    Harness.assertTrue(logChanged)
    Harness.assertTrue(diff.changedQuestIDs[202])
    Harness.assertEqual(1, diff.objectives[1].current.numFulfilled)
    Harness.assertFalse(tracker:ObserveEvent("QUEST_LOG_UPDATE", client))
  end)

  Harness.test("unchanged watched quest does not suppress a later objective change", function()
    local client = fixtures.FakeWoWClient.new({
      quests = { [48] = { active = true } },
      questObjectives = {
        [48] = {
          [1] = {
            text = "Find the spring",
            current = 0,
            required = 1,
            complete = false,
          },
        },
      },
    })
    local tracker = policy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))

    local watchChanged = tracker:ObserveEvent("QUEST_WATCH_UPDATE", client, 48)
    Harness.assertFalse(watchChanged)

    client.actionState.questObjectives[48][1].current = 1
    client.actionState.questObjectives[48][1].complete = true
    local logChanged, diff = tracker:ObserveEvent("QUEST_LOG_UPDATE", client)
    Harness.assertTrue(logChanged)
    Harness.assertEqual(1, #diff.objectives)
    Harness.assertEqual(1, diff.objectives[1].current.numFulfilled)
  end)

  Harness.test("simulated quest actions update planned tasks in place without rescanning", function()
    local client = fixtures.FakeWoWClient.new({
      quests = {
        [202] = { active = true },
      },
      questObjectives = {
        [202] = {
          [1] = {
            text = "Collect two herbs",
            current = 0,
            required = 2,
            complete = false,
          },
        },
      },
    })
    local questLog = client.C_QuestLog
    local reads = { entries = 0, info = 0, objectives = {} }
    local getNumQuestLogEntries = questLog.GetNumQuestLogEntries
    local getInfo = questLog.GetInfo
    local getQuestObjectives = questLog.GetQuestObjectives
    questLog.GetNumQuestLogEntries = function(...)
      reads.entries = reads.entries + 1
      return getNumQuestLogEntries(...)
    end
    questLog.GetInfo = function(...)
      reads.info = reads.info + 1
      return getInfo(...)
    end
    questLog.GetQuestObjectives = function(questID, ...)
      reads.objectives[questID] = (reads.objectives[questID] or 0) + 1
      return getQuestObjectives(questID, ...)
    end
    local tracker = policy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    reads.entries, reads.info, reads.objectives = 0, 0, {}

    local objective = {
      kind = "objective",
      questID = 101,
      questObjectiveIndex = 1,
      objectiveCurrent = 0,
      objectiveRequired = 2,
      objectiveText = "Rescue two gryphons",
      routeKey = "quest-objective:101:1",
      futureQuestStage = true,
      plannedForAvailableQuestID = 101,
      futureUntilAccepted = true,
    }
    local turnIn = {
      kind = "turnin",
      questID = 101,
      routeKey = "quest-turnin:101",
      futureQuestStage = true,
      plannedForAvailableQuestID = 101,
      futureUntilAccepted = true,
      futureTurnIn = true,
      requiredStopKeys = { objective.routeKey },
    }
    local unrelated = { kind = "objective", questID = 202, questObjectiveIndex = 1 }
    local route = {
      { kind = "availableQuest", questID = 101, routeKey = "quest-accept:101" },
      objective,
      turnIn,
      unrelated,
    }
    local rebuildCount = 0

    local function onGameEvent(eventName, eventQuestID)
      local changed, diff, reason =
        tracker:ObserveEvent(eventName, client, eventQuestID)
      Harness.assertNil(reason)
      local decision = policy.Decide(eventName, {
        questObjectives = true,
        availableQuests = true,
      }, changed, diff, eventName == "QUEST_WATCH_UPDATE"
        or eventName == "QUEST_LOG_UPDATE")
      if decision.needsEvaluation then rebuildCount = rebuildCount + 1 end

      if eventName == "QUEST_ACCEPTED" then
        for index, step in ipairs(route) do
          local result = confirmation.ObserveQuest(
            step, eventName, eventQuestID, diff, tracker.snapshot)
          if result and result.status == "confirmed" then
            local futureStages = {}
            for _, candidate in ipairs(route) do
              if candidate.futureQuestStage == true
                and tonumber(candidate.plannedForAvailableQuestID) == 101 then
                futureStages[#futureStages + 1] = candidate
              end
            end
            local updated, _, applied = confirmation.ApplyToRoute(
              route, index, result, futureStages)
            Harness.assertTrue(applied, "planned quest acceptance is reconciled")
            route = updated
            break
          end
        end
      elseif eventName == "QUEST_WATCH_UPDATE" or eventName == "QUEST_LOG_UPDATE" then
        local updated, _, progressApplied =
          confirmation.ApplyPartialObjectiveProgress(route, diff)
        if progressApplied then
          route = updated
        else
          for index, step in ipairs(route) do
            local result = confirmation.ObserveQuest(
              step, eventName, eventQuestID, diff, tracker.snapshot)
            if result and result.status == "confirmed"
              and result.expected.type == "completeQuestObjective" then
              if tracker.snapshot[101] and tracker.snapshot[101].complete then
                result.actual.questComplete = true
              end
              local replacements = {}
              for _, candidate in ipairs(route) do
                if candidate.kind == "turnin" and candidate.questID == 101 then
                  local activeTurnIn = {}
                  for key, value in pairs(candidate) do activeTurnIn[key] = value end
                  activeTurnIn.futureTurnIn = nil
                  activeTurnIn.futureQuestStage = nil
                  activeTurnIn.plannedForAvailableQuestID = nil
                  activeTurnIn.futureUntilAccepted = nil
                  activeTurnIn.requiredStopKeys = nil
                  replacements[1] = activeTurnIn
                  break
                end
              end
              local nextRoute, _, applied = confirmation.ApplyToRoute(
                route, index, result, replacements)
              Harness.assertTrue(applied, "completed objective is reconciled")
              route = nextRoute
              break
            end
          end
        end
      elseif eventName == "QUEST_TURNED_IN" then
        for index, step in ipairs(route) do
          local result = confirmation.ObserveQuest(
            step, eventName, eventQuestID, diff, tracker.snapshot)
          if result and result.status == "confirmed"
            and result.expected.type == "turnInQuest" then
            local updated, _, applied =
              confirmation.ApplyToRoute(route, index, result)
            Harness.assertTrue(applied, "planned quest hand-in is reconciled")
            route = updated
            break
          end
        end
      end
    end

    for _, eventName in ipairs({
      "QUEST_ACCEPTED", "QUEST_TURNED_IN",
      "QUEST_WATCH_UPDATE", "QUEST_LOG_UPDATE",
    }) do
      client:On(eventName, onGameEvent)
    end

    client:ApplyAction({
      type = "acceptQuest",
      questID = 101,
      objectives = {
        [1] = {
          text = "Rescue two gryphons",
          current = 0,
          required = 2,
          complete = false,
        },
      },
    })
    Harness.assertEqual(3, #route, "acceptance removes the pickup task only")
    Harness.assertEqual("objective", route[1].kind)
    Harness.assertNil(route[1].futureUntilAccepted)
    Harness.assertTrue(route[2].futureTurnIn,
      "the hand-in remains gated until objectives are complete")

    client:CompleteQuestObjective(101, 1, 2, 1)
    Harness.assertEqual(3, #route, "partial progress does not change route shape")
    Harness.assertEqual(1, route[1].objectiveCurrent)
    Harness.assertEqual("1/2", route[1].progressText)

    client:CompleteQuestObjective(101, 1, 2, 2)
    Harness.assertEqual(2, #route, "objective completion removes that task")
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertNil(route[1].futureTurnIn,
      "objective completion activates the planned hand-in")

    client:TurnInQuest(101)
    Harness.assertEqual(1, #route, "turn-in removes only the quest's planned tasks")
    Harness.assertEqual(202, route[1].questID,
      "unrelated quest tasks remain in their original route")
    Harness.assertEqual(0, rebuildCount,
      "expected quest events update the route without evaluation or sorting")
    Harness.assertEqual(4, reads.entries,
      "each general update compares the full quest log")
    Harness.assertEqual(4, reads.objectives[202])
  end)

  Harness.test("shared item reservations stay visible after quest completion", function()
    local steps = {
      { kind = "availableQuest", questID = 2, routeKey = "accept:2" },
      { kind = "objective", questID = 2, questObjectiveIndex = 1,
        routeKey = "objective:2", futureQuestStage = true, futureUntilAccepted = true,
        plannedForAvailableQuestID = 2, inventoryTracked = true, objectiveItemID = 9001,
        objectiveRequired = 5, inventoryRequired = 13, inventoryReservations = { [1] = 8 },
        inventoryCurrent = 8, objectiveSatisfied = false },
      { kind = "turnin", questID = 2, routeKey = "turnin:2",
        futureQuestStage = true, futureUntilAccepted = true, futureTurnIn = true,
        plannedForAvailableQuestID = 2, requiredStopKeys = { "objective:2" } },
      { kind = "turnin", questID = 1, routeKey = "turnin:1" },
    }
    local result = { status = "confirmed",
      expected = { type = "acceptQuest", questID = 2 }, actual = { questComplete = true } }
    local route, _, applied = confirmation.ApplyToRoute(steps, 1, result, { steps[3] })
    Harness.assertTrue(applied)
    Harness.assertEqual(3, #route)
    Harness.assertEqual(13, route[1].inventoryRequired)
    Harness.assertEqual("objective:2", route[2].requiredStopKeys[1])
    local progress = confirmation.ApplyBagItemProgress(route, { [9001] = 8 })
    Harness.assertFalse(progress[1].objectiveSatisfied)
    Harness.assertStringContains(progress[1].progressText, "8/13")
    local done = confirmation.ApplyBagItemProgress(progress, { [9001] = 13 })
    Harness.assertTrue(done[1].objectiveSatisfied)
    local afterTurnIn = confirmation.ApplyToRoute(progress, 3, {
      status = "confirmed", expected = { type = "turnInQuest", questID = 1 },
    })
    Harness.assertEqual(5, afterTurnIn[1].inventoryRequired)
    Harness.assertTrue(afterTurnIn[1].objectiveSatisfied)
    local afterBags = confirmation.ApplyBagItemProgress(afterTurnIn, {})
    Harness.assertFalse(afterBags[1].objectiveSatisfied)
  end)

  Harness.test("bagging a crafted quest item retires its optional craft chain", function()
    local steps = {
      { kind = "objective", routeKey = "objective:craft", inventoryTracked = true,
        objectiveItemID = 7931, objectiveRequired = 1, objectiveCurrent = 0,
        objectiveSatisfied = false },
      { kind = "craftReagent", routeKey = "reagent:3860",
        parentRouteKey = "craft:recipe", craftObjectiveKey = "objective:craft",
        craftGoalItemID = 7931, craftGoalRequired = 1, inventoryTracked = true,
        objectiveItemID = 3860, objectiveRequired = 12, objectiveCurrent = 12,
        objectiveSatisfied = true },
      { kind = "craft", routeKey = "craft:recipe",
        parentRouteKey = "objective:craft", craftObjectiveKey = "objective:craft",
        craftGoalItemID = 7931, craftGoalRequired = 1, inventoryTracked = true,
        objectiveItemID = 7931, objectiveRequired = 1, objectiveCurrent = 0,
        objectiveSatisfied = false },
    }

    local held, changedCount, thresholdChanged =
      confirmation.ApplyBagItemProgress(steps, { [7931] = 1, [3860] = 0 })
    Harness.assertEqual(3, changedCount)
    Harness.assertTrue(thresholdChanged)
    Harness.assertTrue(held[1].objectiveSatisfied)
    Harness.assertTrue(held[2].craftChainObsolete)
    Harness.assertTrue(held[3].craftChainObsolete)
    Harness.assertTrue(held[2].objectiveSatisfied)
    Harness.assertTrue(held[3].objectiveSatisfied)

    local lost = confirmation.ApplyBagItemProgress(
      held, { [7931] = 0, [3860] = 0 })
    Harness.assertFalse(lost[1].objectiveSatisfied)
    Harness.assertNil(lost[2].craftChainObsolete)
    Harness.assertNil(lost[3].craftChainObsolete)
    Harness.assertFalse(lost[2].objectiveSatisfied)
    Harness.assertFalse(lost[3].objectiveSatisfied)
  end)

  Harness.test("fake quest progress preserves shared item reservations in planner inputs", function()
    local client = fixtures.FakeWoWClient.new()
    client:ApplyAction({ type = "acceptQuest", questID = 2,
      objectives = { [1] = { text = "Wolf meat", type = "item", current = 0, required = 5 } } })
    local tracker = policy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    local task = { kind = "objective", questID = 2, questObjectiveIndex = 1,
      routeKey = "objective:2", inventoryTracked = true, objectiveItemID = 9001,
      objectiveRequired = 5 }
    local route = { {
      kind = "objective", questID = 2, questObjectiveIndex = 1,
      routeKey = "objective:2", inventoryTracked = true, objectiveItemID = 9001,
      objectiveRequired = 5, inventoryRequired = 13, inventoryReservations = { [1] = 8 },
      inventoryCurrent = 8, objectiveSatisfied = false,
      progressText = "8/13 items reserved for quests",
    } }
    local snapshot = { tasks = { task }, planningContext = {
      goalState = { activeQuests = { [2] = true }, questObjectives = {},
        questReadyToTurnIn = {} },
    } }
    client:On("QUEST_LOG_UPDATE", function(eventName)
      local changed, diff = tracker:ObserveEvent(eventName, client)
      if changed then
        local reason
        snapshot, reason = confirmation.ApplyQuestProgressToPlannerInputs(
          snapshot, diff, tracker.snapshot, route)
        Harness.assertNotNil(snapshot, reason)
        Harness.assertNil(confirmation.ObserveQuest(
          route[1], eventName, 2, diff, tracker.snapshot))
      end
    end)
    client:ApplyAction({ type = "completeQuestObjective", questID = 2,
      objectiveID = 1, current = 5, required = 5 })
    Harness.assertEqual(1, #snapshot.tasks)
    Harness.assertEqual(13, snapshot.tasks[1].inventoryRequired)
    Harness.assertStringContains(snapshot.tasks[1].progressText, "8/13")
    local updated = confirmation.ApplyBagItemProgress(route, { [9001] = 13 })
    Harness.assertTrue(updated[1].objectiveSatisfied)
  end)

  Harness.test("accepting a quest whose items are already collected activates its hand-in", function()
    -- Quest 1578 shape: precollected Copper Axe and Copper Chain Belt.
    local client = fixtures.FakeWoWClient.new()
    local tracker = policy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    local function planned(fields)
      fields.questID = 1578
      fields.futureQuestStage = true
      fields.futureUntilAccepted = true
      fields.plannedForAvailableQuestID = 1578
      return fields
    end
    local route = {
      { kind = "availableQuest", questID = 1578, routeKey = "quest-accept:1578" },
      planned({ kind = "objective", questObjectiveIndex = 1,
        routeKey = "quest-objective:1578:1" }),
      planned({ kind = "turnin", routeKey = "quest-turnin:1578", futureTurnIn = true,
        requiredStopKeys = { "quest-objective:1578:1" } }),
    }
    client:On("QUEST_ACCEPTED", function(eventName, questID)
      local _, diff = tracker:ObserveEvent(eventName, client, questID)
      local result = confirmation.ObserveQuest(
        route[1], eventName, questID, diff, tracker.snapshot)
      Harness.assertEqual("confirmed", result and result.status)
      route = confirmation.ApplyToRoute(route, 1, result, { route[2], route[3] })
    end)

    client:ApplyAction({
      type = "acceptQuest",
      questID = 1578,
      objectives = {
        [1] = { text = "Copper Axe", current = 1, required = 1, complete = true },
      },
    })
    Harness.assertEqual(1, #route, "satisfied objective stages are dropped")
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertNil(route[1].futureTurnIn, "the hand-in is routeable immediately")
    Harness.assertNil(route[1].requiredStopKeys)
  end)

  Harness.test("a simulated flight-path discovery completes only its planned task", function()
    local client = fixtures.FakeWoWClient.new()
    local flightTask = {
      kind = "flightPath",
      flightPathStatus = "undiscovered",
      point = { nodeID = 909 },
    }
    local unrelated = { kind = "objective", questID = 202, questObjectiveIndex = 1 }
    local route = { flightTask, unrelated }
    local rebuildCount = 0

    client:On("TAXI_NODE_STATUS_CHANGED", function(eventName, nodeID, status)
      local result = confirmation.ObserveFlightPath(flightTask, eventName, status)
      Harness.assertEqual("confirmed", result.status)
      Harness.assertEqual(909, nodeID)
      local updated, _, applied = confirmation.ApplyToRoute(route, 1, result)
      Harness.assertTrue(applied)
      route = updated
      local decision = policy.Decide(eventName, { flightPaths = true }, true)
      if decision.needsEvaluation then rebuildCount = rebuildCount + 1 end
    end)

    client:ApplyAction({ type = "learnFlightPath", flightPathID = 909 })

    Harness.assertEqual(1, #route)
    Harness.assertEqual(202, route[1].questID)
    Harness.assertEqual(0, rebuildCount,
      "learning the planned flight path is reconciled without route evaluation")
  end)

  Harness.test("quest log occupancy uses the quest count rather than headers", function()
    local api = {
      C_QuestLog = {
        GetNumQuestLogEntries = function() return 5, 3 end,
        GetInfo = function()
          error("the API-provided quest count should include collapsed sections")
        end,
      },
    }
    Harness.assertEqual(3, policy.ReadQuestLogEntryCount(api))

    local entries = {
      { questID = 101 },
      { isHeader = true },
      { questID = 102 },
    }
    api.C_QuestLog.GetNumQuestLogEntries = function() return #entries end
    api.C_QuestLog.GetInfo = function(index) return entries[index] end
    Harness.assertEqual(2, policy.ReadQuestLogEntryCount(api))
  end)

  Harness.test("quest 577 progress and readiness stay local", function()
    local entries = { { questID = 577, isComplete = false } }
    local objectives = {
      {
        type = "item",
        text = "Collect raptor scales",
        numFulfilled = 2,
        numRequired = 6,
        finished = false,
      },
    }
    local complete = false
    local questLog = {}
    function questLog.GetNumQuestLogEntries() return #entries end
    function questLog.GetInfo(index) return entries[index] end
    function questLog.GetQuestObjectives(questID)
      return questID == 577 and objectives or {}
    end
    function questLog.IsComplete(questID)
      return questID == 577 and complete
    end

    local tracker = policy.NewQuestLogTracker()
    local api = { C_QuestLog = questLog }
    Harness.assertTrue(tracker:Prime(api))

    objectives[1].numFulfilled = 3
    local changed, diff = tracker:Observe(api)
    Harness.assertTrue(changed)
    Harness.assertTrue(diff.changedQuestIDs[577])
    Harness.assertEqual(577, diff.objectives[1].questID)
    Harness.assertNil(diff.quests[577],
      "partial item progress must not change quest completion status")
    Harness.assertFalse(tracker.snapshot[577].complete)

    loadAddonChunk("RouteRefreshCoordinator.lua", ToDo)
    local generation, buildCount, sortCount = 0, 0, 0
    local routeTasks = {
      { kind = "objective", questID = 577, priority = 2 },
      { kind = "availableQuest", questID = 9001, priority = 1 },
    }
    local originalTaskCount = #routeTasks
    local lifecycle = {}
    function lifecycle:ScheduleRefresh()
      generation = generation + 1
      return generation
    end
    function lifecycle:IsRefreshCurrent(value) return value == generation end
    function lifecycle:TakePendingRefresh() return nil end
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = policy,
      enabled = function() return { questSources = true } end,
      canRun = function() return true end,
      isBuilding = function() return false end,
      after = function(_, callback) callback(); return true end,
      build = function()
        buildCount = buildCount + 1
        if complete then routeTasks[1].kind = "turnin" end
        table.sort(routeTasks, function(first, second)
          return first.priority < second.priority
        end)
        sortCount = sortCount + 1
      end,
    })

    Harness.assertFalse(coordinator:OnEvent(
      "QUEST_LOG_UPDATE", false, "quest 577 item progress", changed, diff))
    Harness.assertEqual(0, buildCount)
    Harness.assertEqual(0, sortCount)
    Harness.assertEqual(originalTaskCount, #routeTasks)
    Harness.assertEqual("objective", routeTasks[1].kind)
    local progressSources = policy.SourcesToRefresh(
      "QUEST_LOG_UPDATE", { questSources = true }, diff, changed)
    Harness.assertNil(next(progressSources))
    complete = true
    objectives[1].numFulfilled = 6
    objectives[1].finished = true
    changed, diff = tracker:Observe(api)
    Harness.assertTrue(changed)
    Harness.assertFalse(coordinator:OnEvent(
      "QUEST_LOG_UPDATE", false, "quest 577 complete", changed, diff))
    Harness.assertEqual(0, buildCount, "a ready quest is reconciled in place")
    Harness.assertEqual(0, sortCount, "quest readiness does not reorder the route")
    Harness.assertEqual(originalTaskCount, #routeTasks)
    Harness.assertEqual("objective", routeTasks[1].kind)
    local completionSources = policy.SourcesToRefresh(
      "QUEST_LOG_UPDATE", { questSources = true }, diff, changed)
    Harness.assertNil(next(completionSources),
      "quest readiness does not recollect task sources")
  end)

  Harness.test("route coordinator ignores quest-log changes after initial planning", function()
    loadAddonChunk("RouteRefreshCoordinator.lua", ToDo)
    local generation, buildCount = 0, 0
    local now, timingLogs = 0, {}
    local lifecycle = {}
    function lifecycle:ScheduleRefresh()
      generation = generation + 1
      return generation
    end
    function lifecycle:IsRefreshCurrent() return true end
    function lifecycle:TakePendingRefresh() return nil end
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = policy,
      enabled = function() return { questSources = true } end,
      canRun = function() return true end,
      isBuilding = function() return false end,
      after = function(delay, callback)
        now = now + delay * 1000
        callback()
        return true
      end,
      build = function() buildCount = buildCount + 1 end,
      delay = 2,
      nowMilliseconds = function() return now end,
      log = function(_, message) timingLogs[#timingLogs + 1] = message end,
    })

    Harness.assertFalse(coordinator:OnEvent("QUEST_LOG_UPDATE", false, "unchanged", false))
    Harness.assertEqual(0, buildCount)
    Harness.assertFalse(coordinator:OnEvent("QUEST_LOG_UPDATE", false, "progress", true,
      questDiff("QUEST_ACCEPTED")))
    Harness.assertEqual(0, buildCount)
    Harness.assertEqual(0, #timingLogs)
  end)

  Harness.test("route coordinator bounds trailing debounce during an event burst", function()
    local generation, buildCount = 0, 0
    local now, callbacks, timingLogs = 0, {}, {}
    local lifecycle = {}
    function lifecycle:ScheduleRefresh()
      generation = generation + 1
      return generation
    end
    function lifecycle:IsRefreshCurrent(value) return value == generation end
    function lifecycle:TakePendingRefresh() return nil end
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = policy,
      enabled = function() return { questSources = true } end,
      canRun = function() return true end,
      isBuilding = function() return false end,
      after = function(delay, callback)
        callbacks[#callbacks + 1] = {
          deadline = now + delay * 1000,
          callback = callback,
        }
        return true
      end,
      build = function() buildCount = buildCount + 1 end,
      delay = 0.5,
      maxDelay = 1.5,
      nowMilliseconds = function() return now end,
      log = function(_, message) timingLogs[#timingLogs + 1] = message end,
    })

    coordinator:Schedule(false, "explicit refresh burst-1")
    now = 400
    coordinator:Schedule(false, "explicit refresh burst-2")
    now = 800
    coordinator:Schedule(false, "explicit refresh burst-3")
    now = 1200
    coordinator:Schedule(false, "explicit refresh burst-4")
    Harness.assertStringContains(timingLogs[#timingLogs], "300 ms debounce")

    now = 1500
    for _, scheduled in ipairs(callbacks) do
      if scheduled.deadline <= now then scheduled.callback() end
    end
    Harness.assertEqual(1, buildCount)
  end)

  Harness.test("bag events reconcile in place without route refreshes", function()
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { questSources = true }))
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { questSources = true }, true))
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { questSources = true }, false))
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { availableQuests = true }))
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { skills = true }))
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { flightPaths = true }))

  end)

  Harness.test("source refreshes are scoped to event dependencies", function()
    Harness.assertFalse(should("PLAYER_REGEN_ENABLED", {
      questSources = true,
      availableQuests = true,
      classSkills = true,
    }, true))
    local combatEnded = policy.SourcesToRefresh("PLAYER_REGEN_ENABLED", {
      questSources = true,
      availableQuests = true,
      classSkills = true,
    }, nil, true)
    Harness.assertNil(combatEnded)

    local spellsChanged = policy.SourcesToRefresh("SPELLS_CHANGED", {
      classSkills = true,
      availableQuests = true,
    })
    Harness.assertTrue(spellsChanged.classSkills)
    Harness.assertTrue(spellsChanged.availableQuests)
    Harness.assertFalse(should("SKILL_LINES_CHANGED", {
      classSkills = true,
      availableQuests = true,
    }, true))
    Harness.assertNil(policy.SourcesToRefresh("SKILL_LINES_CHANGED", {
      classSkills = true,
      availableQuests = true,
    }))

    local bags = policy.SourcesToRefresh("BAG_UPDATE_DELAYED")
    Harness.assertFalse(bags.questObjectives == true)
    Harness.assertFalse(bags.pvpQuests == true)
    Harness.assertFalse(bags.classSkills == true)
    Harness.assertFalse(bags.availableQuests == true)
    Harness.assertFalse(bags.flightPaths == true)

    local unchangedBags = policy.SourcesToRefresh("BAG_UPDATE_DELAYED",
      { questSources = true }, nil, false)
    Harness.assertNil(next(unchangedBags))

    local questLogUpdate = policy.SourcesToRefresh("QUEST_LOG_UPDATE")
    Harness.assertNil(next(questLogUpdate))
    local objectiveProgress = policy.SourcesToRefresh("QUEST_LOG_UPDATE", {},
      {
        quests = {},
        objectives = {
          { questID = 101, objectiveID = 1, previous = { numFulfilled = 2 },
            current = { numFulfilled = 3 } },
        },
        addedQuestIDs = {},
        removedQuestIDs = {},
        changedQuestIDs = { [101] = true },
        objectives = {},
      }, true)
    Harness.assertNil(next(objectiveProgress))
    local completion = policy.SourcesToRefresh("QUEST_LOG_UPDATE", {},
      {
        quests = {
          [101] = {
            previous = { complete = false },
            current = { complete = true },
          },
        },
        addedQuestIDs = {},
        removedQuestIDs = {},
        changedQuestIDs = { [101] = true },
        objectives = {},
      }, true)
    Harness.assertNil(next(completion),
      "a quest becoming ready to hand in does not recollect task sources")
    local questTurnIn = policy.SourcesToRefresh("QUEST_TURNED_IN", {},
      questDiff("QUEST_TURNED_IN"), true)
    Harness.assertNil(next(questTurnIn))
    Harness.assertNil(next(policy.SourcesToRefresh("QUEST_TURNED_IN", {
      questObjectives = true,
      availableQuests = true,
    }, questDiff("QUEST_TURNED_IN"), true)),
      "a confirmed turn-in is reconciled from the event state")

    local turnInDecision = policy.Decide("QUEST_TURNED_IN", {
      questObjectives = false,
      pvpQuests = false,
      availableQuests = true,
    }, true, questDiff("QUEST_TURNED_IN"))
    Harness.assertFalse(turnInDecision.needsEvaluation)
    Harness.assertNil(next(turnInDecision.sourceRefreshes))

    local ignoredDecision = policy.Decide("QUEST_POI_UPDATE", {
      questSources = true,
      availableQuests = true,
    }, true)
    Harness.assertFalse(ignoredDecision.needsEvaluation)
    Harness.assertNil(next(ignoredDecision.sourceRefreshes))

    local onlyQuestObjectives = policy.SourcesToRefresh("QUEST_ACCEPTED", {
      questObjectives = true,
      pvpQuests = false,
      availableQuests = false,
    }, questDiff("QUEST_ACCEPTED"), true)
    Harness.assertNil(next(onlyQuestObjectives),
      "quest acceptance updates loaded tasks instead of recollecting sources")

    local fallbackChange = policy.SourcesToRefresh("Quest objective fallback changed", {
      questObjectives = true,
      pvpQuests = false,
    })
    Harness.assertTrue(fallbackChange.questObjectives)
    Harness.assertFalse(fallbackChange.pvpQuests == true)
    local catalogChange = policy.SourcesToRefresh("Master provider catalogs loaded", {
      flightPaths = true,
      availableQuests = false,
    })
    Harness.assertTrue(catalogChange.flightPaths)
    Harness.assertFalse(catalogChange.availableQuests == true)

    local preciseBagChange = policy.SourcesToRefresh("BAG_UPDATE_DELAYED", {
      questObjectives = true,
      pvpQuests = false,
      classSkills = true,
    }, nil, true)
    Harness.assertFalse(preciseBagChange.questObjectives == true)
    Harness.assertFalse(preciseBagChange.pvpQuests == true)
    Harness.assertFalse(preciseBagChange.classSkills == true)

    for _, eventName in ipairs({ "MAP_EXPLORATION_UPDATED", "QUEST_POI_UPDATE" }) do
      local refresh = policy.SourcesToRefresh(eventName)
      Harness.assertFalse(type(refresh) == "table" and next(refresh) ~= nil, eventName)
    end

    local zoneChange = policy.SourcesToRefresh("ZONE_CHANGED_NEW_AREA")
    Harness.assertFalse(zoneChange.classSkills == true)
    Harness.assertFalse(zoneChange.availableQuests == true,
      "changing zones does not refresh task-source data")

    local worldEntry = policy.SourcesToRefresh("PLAYER_ENTERING_WORLD", {
      questObjectives = true,
      pvpQuests = false,
      availableQuests = false,
      classSkills = false,
      flightPaths = true,
    })
    Harness.assertTrue(worldEntry.questObjectives)
    Harness.assertFalse(worldEntry.pvpQuests == true)
    Harness.assertFalse(worldEntry.availableQuests == true)
    Harness.assertFalse(worldEntry.classSkills == true)
    Harness.assertTrue(worldEntry.flightPaths)
  end)

  Harness.test("level and travel events preserve the planned route", function()
    Harness.assertFalse(should("PLAYER_LEVEL_UP", { questSources = true }))
    Harness.assertFalse(should("PLAYER_LEVEL_UP", { availableQuests = true }))
    Harness.assertFalse(should("PLAYER_LEVEL_UP", { skills = true }))

    Harness.assertFalse(should("MAP_EXPLORATION_UPDATED", { flightPaths = true }))
    Harness.assertFalse(should("MAP_EXPLORATION_UPDATED", { questSources = true }))
    Harness.assertFalse(should("ZONE_CHANGED_NEW_AREA", { hasRouteSources = true }))
    Harness.assertFalse(should("HEARTHSTONE_BOUND", { hasRouteSources = true }))
    Harness.assertFalse(should("HEARTHSTONE_BOUND", { hasRouteSources = true }, false))
    Harness.assertFalse(should("HEARTHSTONE_BOUND", { hasRouteSources = true }, true))
    Harness.assertFalse(should("ZONE_CHANGED_NEW_AREA", { hasRouteSources = false }))
  end)

  Harness.test("route action confirmation compares quest and flight deltas", function()
    local objectiveStep = {
      kind = "objective",
      questID = 101,
      questObjectiveIndex = 1,
      objectiveCurrent = 0,
      objectiveRequired = 2,
    }
    local progress = confirmation.ObserveQuest(
      objectiveStep,
      "QUEST_LOG_UPDATE",
      nil,
      {
        changedQuestIDs = { [101] = true },
        objectives = {
          {
            questID = 101,
            objectiveID = 1,
            current = { numFulfilled = 1, numRequired = 2, finished = false },
          },
        },
      },
      { [101] = { complete = false } })
    Harness.assertEqual("progress", progress.status)
    Harness.assertEqual(1, progress.actual.current)

    local completed = confirmation.ObserveQuest(
      objectiveStep,
      "QUEST_WATCH_UPDATE",
      nil,
      {
        changedQuestIDs = { [101] = true },
        objectives = {
          {
            questID = 101,
            objectiveID = 1,
            current = { numFulfilled = 2, numRequired = 2, finished = true },
          },
        },
      },
      { [101] = { complete = true } })
    Harness.assertEqual("confirmed", completed.status)
    completed.actual.questComplete = true
    local routeBeforeAction = {
      objectiveStep,
      { kind = "turnin", questID = 101, futureTurnIn = true },
      { kind = "objective", questID = 202, questObjectiveIndex = 1 },
    }
    local routeAfterAction, nextStep, applied = confirmation.ApplyToRoute(
      routeBeforeAction, 1, completed, {
        { kind = "turnin", questID = 101 },
      })
    Harness.assertTrue(applied)
    Harness.assertEqual(1, nextStep)
    Harness.assertEqual("turnin", routeAfterAction[1].kind)
    Harness.assertNil(routeAfterAction[1].futureTurnIn)
    Harness.assertEqual(202, routeAfterAction[2].questID)
    Harness.assertEqual("objective", routeBeforeAction[1].kind,
      "route advancement must not mutate the previous route snapshot")
    local noUnexpectedTask, _, noUnexpectedApplied, unplanned =
      confirmation.ApplyToRoute(
        { objectiveStep, { kind = "objective", questID = 202 } },
        1, completed, { { kind = "turnin", questID = 101 } })
    Harness.assertTrue(noUnexpectedApplied)
    Harness.assertTrue(unplanned)
    Harness.assertEqual(1, #noUnexpectedTask,
      "source tasks must not be appended after the initial plan")

    local mismatch = confirmation.ObserveQuest(
      objectiveStep,
      "QUEST_LOG_UPDATE",
      nil,
      {
        changedQuestIDs = { [101] = true },
        objectives = {
          {
            questID = 101,
            objectiveID = 2,
            current = { numFulfilled = 1, numRequired = 1, finished = true },
          },
        },
      },
      { [101] = { complete = true } })
    Harness.assertEqual("mismatch", mismatch.status)

    local staleQuestCompletion = confirmation.ObserveQuest(
      objectiveStep,
      "QUEST_LOG_UPDATE",
      nil,
      {
        changedQuestIDs = { [101] = true },
        objectives = {
          {
            questID = 101,
            objectiveID = 1,
            current = { numFulfilled = 1, numRequired = 2, finished = false },
          },
        },
      },
      { [101] = { complete = true } })
    Harness.assertEqual("progress", staleQuestCompletion.status)

    local removedObjective = confirmation.ObserveQuest(
      objectiveStep, "QUEST_LOG_UPDATE", nil,
      { changedQuestIDs = { [101] = true } }, {})
    Harness.assertEqual("mismatch", removedObjective.status)

    local flightStep = {
      kind = "flightPath",
      flightPathStatus = "undiscovered",
      point = { nodeID = 909 },
    }
    local flight = confirmation.ObserveFlightPath(
      flightStep, "TAXI_NODE_STATUS_CHANGED", "discovered")
    Harness.assertEqual("confirmed", flight.status)
    Harness.assertEqual(909, flight.actual.flightPathID)
    Harness.assertNil(confirmation.ObserveFlightPath(
      flightStep, "QUEST_LOG_UPDATE", "discovered"))
    local undiscoveredStep = {
      kind = "flightPath",
      flightPathStatus = "undiscovered",
      point = { nodeID = 910 },
    }
    Harness.assertEqual("progress", confirmation.ObserveFlightPath(
      undiscoveredStep, "TAXI_NODE_STATUS_CHANGED", "notDiscovered").status)
    Harness.assertEqual("confirmed", confirmation.ObserveFlightPath(
      undiscoveredStep, "TAXI_NODE_STATUS_CHANGED", "discovered").status)

    local turnInStep = { kind = "turnin", questID = 101 }
    Harness.assertNil(confirmation.ObserveQuest(
      turnInStep, "QUEST_LOG_UPDATE", nil,
      { removedQuestIDs = { [101] = true } }, {}))
    local turnedIn = confirmation.ObserveQuest(
      turnInStep, "QUEST_TURNED_IN", 101,
      { removedQuestIDs = { [101] = true } }, {})
    Harness.assertEqual("confirmed", turnedIn.status)
  end)

  Harness.test("turning in a quest removes all of its planned route stages", function()
    local routeBefore = {
      { kind = "availableQuest", questID = 401 },
      {
        kind = "objective",
        questID = 401,
        plannedForAvailableQuestID = 401,
        futureQuestStage = true,
      },
      {
        kind = "turnin",
        questID = 401,
        plannedForAvailableQuestID = 401,
        futureTurnIn = true,
      },
      { kind = "objective", questID = 402 },
    }
    routeBefore.goalSearch = { complete = true }
    local turnedIn = confirmation.ObserveQuest(
      routeBefore[3], "QUEST_TURNED_IN", 401,
      { removedQuestIDs = { [401] = true } }, {})
    local routeAfter, _, applied = confirmation.ApplyToRoute(
      routeBefore, 3, turnedIn)

    Harness.assertTrue(applied)
    Harness.assertEqual(1, #routeAfter)
    Harness.assertEqual(402, routeAfter[1].questID)
    Harness.assertEqual(true, routeAfter.goalSearch.complete)
    Harness.assertEqual(4, #routeBefore,
      "turn-in reconciliation must not mutate the previous route snapshot")
  end)

  Harness.test("quest events update only matching Target Goals tasks", function()
    local snapshot = {
      tasks = {
        { kind = "availableQuest", questID = 401, routeKey = "accept:401" },
        {
          kind = "objective", questID = 401, routeKey = "objective:401",
          plannedForAvailableQuestID = 401, futureQuestStage = true,
        },
        { kind = "objective", questID = 402, routeKey = "objective:402" },
      },
      conditionalTasks = {
        {
          kind = "turnin", questID = 401, routeKey = "turnin:401",
          plannedForAvailableQuestID = 401, futureTurnIn = true,
        },
        {
          kind = "objective", questID = 403, routeKey = "objective:403",
          conditionalAvailabilityQuestID = 401,
        },
      },
      warnings = {},
    }
    local updated, changed = confirmation.ApplyQuestEventToPlannerInputs(
      snapshot, "QUEST_ACCEPTED", 401, {
        { kind = "objective", questID = 401, routeKey = "objective:401" },
        { kind = "turnin", questID = 401, routeKey = "turnin:401" },
      })

    Harness.assertTrue(changed)
    Harness.assertEqual(3, #updated.tasks)
    Harness.assertEqual("objective:402", updated.tasks[1].routeKey)
    Harness.assertEqual("objective:401", updated.tasks[2].routeKey)
    Harness.assertEqual("turnin:401", updated.tasks[3].routeKey)
    Harness.assertEqual(1, #updated.conditionalTasks)
    Harness.assertEqual("objective:403", updated.conditionalTasks[1].routeKey)
    Harness.assertEqual(3, #snapshot.tasks,
      "event reconciliation must preserve the previous Target Goals snapshot")

    local turnedIn, turnInChanged = confirmation.ApplyQuestEventToPlannerInputs(
      updated, "QUEST_TURNED_IN", 401)
    Harness.assertTrue(turnInChanged)
    Harness.assertEqual(1, #turnedIn.tasks)
    Harness.assertEqual("objective:402", turnedIn.tasks[1].routeKey)
    Harness.assertEqual(1, #turnedIn.conditionalTasks)
    Harness.assertEqual("objective:403", turnedIn.conditionalTasks[1].routeKey)
  end)

  Harness.test("quest turn-in removes canonical Task List rows and releases dependencies", function()
    local tasks = {
      { kind = "turnin", questID = 401, routeKey = "quest-turnin:401" },
      { kind = "objective", questID = 402, routeKey = "objective:402",
        requiredStopKeys = { "quest-turnin:401", "objective:402:prerequisite" } },
      { kind = "objective", questID = 403, plannedForAvailableQuestID = 401,
        routeKey = "future:401" },
    }
    local orderedSteps = { tasks[1], tasks[2], tasks[3] }
    local retainedTask = tasks[2]

    local updated, changedCount =
      confirmation.ApplyTurnedInQuestToTaskList(tasks, orderedSteps, 401)

    Harness.assertEqual(3, changedCount)
    Harness.assertEqual(tasks, updated, "the canonical task array is mutated in place")
    Harness.assertEqual(1, #tasks)
    Harness.assertEqual(1, #orderedSteps)
    Harness.assertEqual(retainedTask, orderedSteps[1],
      "the visible order keeps a reference to the canonical record")
    Harness.assertEqual("objective:402", tasks[1].routeKey)
    Harness.assertEqual("objective:402:prerequisite",
      tasks[1].requiredStopKeys[1])
  end)

  Harness.test("quest progress updates prepared tasks and character state", function()
    local snapshot = {
      tasks = {
        { kind = "objective", questID = 401, questObjectiveIndex = 1,
          routeKey = "objective:401", objectiveCurrent = 0, objectiveRequired = 2 },
        { kind = "turnin", questID = 401, futureTurnIn = true,
          requiredStopKeys = { "objective:401", "other-required" } },
      },
      taskListSeedTasks = {
        { kind = "turnin", questID = 401, routeKey = "task-list-turnin:401",
          futureTurnIn = true, futureUntilAccepted = true, futureQuestStage = true,
          plannedForAvailableQuestID = 401 },
      },
      planningContext = { goalState = {
        activeQuests = { [401] = { active = true } },
        questObjectives = {}, questReadyToTurnIn = {},
      }, conditionalTasks = {} },
    }
    local first = { type = "monster", numFulfilled = 1, numRequired = 2,
      finished = false, text = "1/2 wolves" }
    local quest = { complete = false, objectives = { first } }
    local updated, reason = confirmation.ApplyQuestProgressToPlannerInputs(snapshot, {
      quests = { [401] = { previous = { complete = false }, current = quest } },
      objectives = { { questID = 401, objectiveID = 1,
        previous = { type = "monster" }, current = first } },
    }, { [401] = quest })
    Harness.assertNotNil(updated, reason)
    Harness.assertEqual(1, updated.tasks[1].objectiveCurrent)
    Harness.assertEqual(0, snapshot.tasks[1].objectiveCurrent)
    Harness.assertTrue(updated.tasks[2].futureTurnIn)
    Harness.assertEqual(snapshot.taskListSeedTasks[1], updated.taskListSeedTasks[1],
      "planner reconciliation must not publish Task List progress")
    Harness.assertTrue(updated.taskListSeedTasks[1].futureTurnIn)

    local last = { type = "monster", numFulfilled = 2, numRequired = 2,
      finished = true, text = "2/2 wolves" }
    local ready = { complete = true, objectives = { last } }
    local completed, completeError = confirmation.ApplyQuestProgressToPlannerInputs(updated, {
      quests = { [401] = { previous = quest, current = ready } },
      objectives = { { questID = 401, objectiveID = 1, previous = first, current = last } },
    }, { [401] = ready })
    Harness.assertNotNil(completed, completeError)
    Harness.assertEqual(1, #completed.tasks)
    Harness.assertNil(completed.tasks[1].futureTurnIn)
    Harness.assertEqual("other-required", completed.tasks[1].requiredStopKeys[1])
    Harness.assertTrue(completed.taskListSeedTasks[1].futureTurnIn,
      "Task List progress is owned by its live source store")
    Harness.assertTrue(completed.planningContext.goalState.questReadyToTurnIn[401])
  end)

  Harness.test("confirmed objective row changes reconcile without staling planner inputs", function()
    local priorObjective = {
      type = "monster", numFulfilled = 0, numRequired = 2,
      finished = false, text = "Defeat two guards",
    }
    local currentObjective = {
      type = "item", numFulfilled = 1, numRequired = 2,
      finished = false, text = "Collect two sigils: 1/2",
    }
    local quest = { complete = false, objectives = { currentObjective } }
    local snapshot = {
      tasks = {
        { kind = "objective", questID = 402, questObjectiveIndex = 1,
          routeKey = "objective:402:1", objectiveCurrent = 0,
          objectiveRequired = 2 },
        { kind = "turnin", questID = 402, routeKey = "turnin:402",
          requiredStopKeys = { "objective:402:1", "other-required" } },
      },
      planningContext = { goalState = {
        activeQuests = { [402] = { active = true } },
        questObjectives = {}, questReadyToTurnIn = {},
      }, conditionalTasks = {} },
    }
    local updated, reason = confirmation.ApplyQuestProgressToPlannerInputs(snapshot, {
      addedQuestIDs = {}, removedQuestIDs = {}, changedQuestIDs = { [402] = true },
      quests = { [402] = { previous = { complete = false }, current = quest } },
      objectives = { {
        questID = 402, objectiveID = 1,
        previous = priorObjective, current = currentObjective,
      } },
    }, { [402] = quest })
    Harness.assertNotNil(updated, reason)
    Harness.assertEqual(1, updated.tasks[1].objectiveCurrent)

    local objectiveRemoved = { complete = false, objectives = {} }
    local afterRemoval, removalReason =
      confirmation.ApplyQuestProgressToPlannerInputs(updated, {
        addedQuestIDs = {}, removedQuestIDs = {}, changedQuestIDs = { [402] = true },
        quests = { [402] = { previous = quest, current = objectiveRemoved } },
        objectives = { {
          questID = 402, objectiveID = 1,
          previous = currentObjective, current = nil,
        } },
      }, { [402] = objectiveRemoved })
    Harness.assertNotNil(afterRemoval, removalReason)
    Harness.assertEqual(1, #afterRemoval.tasks,
      "a vanished objective row is removed from the planner snapshot")
    Harness.assertEqual("other-required",
      afterRemoval.tasks[1].requiredStopKeys[1],
      "removing the objective also clears only its dependent prerequisite")
  end)

  Harness.test("accepting a quest activates its planned route stages in place", function()
    local pickupKey = "quest-accept:401"
    local plannedObjective = {
      kind = "objective",
      questID = 401,
      routeKey = "quest-objective:401:goal:1:1",
      futureUntilAccepted = true,
      futureQuestStage = true,
      plannedForAvailableQuestID = 401,
      requiredStopKeys = { pickupKey },
    }
    local plannedHandIn = {
      kind = "turnin",
      questID = 401,
      routeKey = "quest-turnin:401",
      futureUntilAccepted = true,
      futureQuestStage = true,
      plannedForAvailableQuestID = 401,
      futureTurnIn = true,
      requiredStopKeys = { plannedObjective.routeKey, pickupKey },
    }
    local route, _, applied, reconciled = confirmation.ApplyToRoute({
      {
        kind = "availableQuest",
        questID = 401,
        routeKey = pickupKey,
      },
      plannedObjective,
      { kind = "objective", questID = 402, routeKey = "other-quest" },
      plannedHandIn,
    }, 1, {
      status = "confirmed",
      expected = { type = "acceptQuest", questID = 401 },
    }, {
      {
        kind = "objective",
        questID = 401,
        routeKey = plannedObjective.routeKey,
        questObjectiveIndex = 1,
        objectiveCurrent = 2,
      },
      {
        kind = "turnin",
        questID = 401,
        routeKey = plannedHandIn.routeKey,
        futureTurnIn = true,
      },
    })

    Harness.assertTrue(applied)
    Harness.assertTrue(reconciled)
    Harness.assertEqual(3, #route)
    Harness.assertEqual(plannedObjective.routeKey, route[1].routeKey)
    Harness.assertEqual(2, route[1].objectiveCurrent)
    Harness.assertNil(route[1].futureUntilAccepted)
    Harness.assertNil(route[1].futureQuestStage)
    Harness.assertEqual(402, route[2].questID)
    Harness.assertEqual("quest-turnin:401", route[3].routeKey)
    Harness.assertNil(route[3].futureUntilAccepted)
    Harness.assertTrue(route[3].futureTurnIn)
  end)

  Harness.test("quest acceptance does not append source tasks absent from the plan", function()
    local plannedObjective = {
      kind = "objective",
      questID = 401,
      routeKey = "planned-objective",
      futureQuestStage = true,
      plannedForAvailableQuestID = 401,
    }
    local route, _, applied, reconciled = confirmation.ApplyToRoute({
      { kind = "availableQuest", questID = 401 },
      plannedObjective,
      { kind = "objective", questID = 402 },
    }, 1, {
      status = "confirmed",
      expected = { type = "acceptQuest", questID = 401 },
    }, {
      { kind = "objective", questID = 401, routeKey = "planned-objective" },
      { kind = "objective", questID = 401, routeKey = "unexpected-objective" },
    })

    Harness.assertTrue(applied)
    Harness.assertFalse(reconciled)
    Harness.assertEqual(2, #route)
    Harness.assertEqual("planned-objective", route[1].routeKey)
    Harness.assertNil(route[1].futureQuestStage)
    Harness.assertEqual(402, route[2].questID)
  end)

  Harness.test("spell changes complete only matching class-skill tasks", function()
    local route = {
      {
        kind = "classSkill",
        spellID = 1234,
      },
      {
        kind = "objective",
        spellID = 5678,
      },
      {
        kind = "classSkill",
        spellID = 9999,
      },
    }
    local updated, changed, completed = confirmation.ApplyClassSkillProgress(
      route, { [1234] = true, [5678] = true, [9999] = false })

    Harness.assertEqual(1, changed)
    Harness.assertEqual(1, completed)
    Harness.assertTrue(updated[1].objectiveSatisfied)
    Harness.assertNil(updated[2].objectiveSatisfied)
    Harness.assertNil(updated[3].objectiveSatisfied)
    Harness.assertEqual("classSkill", route[1].kind,
      "reconciliation must not mutate the previously planned task")
  end)

end
