return function(Harness, loadAddonChunk)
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
  local confirmationLoaded, confirmationError =
    pcall(loadAddonChunk, "RouteActionConfirmation.lua", ToDo)
  Harness.assertTrue(confirmationLoaded, confirmationError)
  local confirmation = ToDo.RouteActionConfirmation
  local function should(eventName, enabled, eventStateChanged)
    return policy.ShouldRefresh(eventName, enabled, eventStateChanged)
  end

  Harness.test("quest changes refresh quest and available-quest sources", function()
    local disabled = {}
    for _, eventName in ipairs({
      "QUEST_LOG_UPDATE", "QUEST_POI_UPDATE", "QUEST_WATCH_UPDATE",
      "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN",
    }) do
      Harness.assertFalse(should(eventName, disabled))
    end

    local quests = { questSources = true }
    for _, eventName in ipairs({
      "QUEST_LOG_UPDATE", "QUEST_POI_UPDATE", "QUEST_WATCH_UPDATE",
      "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN",
    }) do
      if eventName == "QUEST_LOG_UPDATE" then
        Harness.assertFalse(should(eventName, quests), "unchanged quest log")
        Harness.assertTrue(should(eventName, quests, true), "changed quest log")
      elseif eventName == "QUEST_WATCH_UPDATE" then
        Harness.assertFalse(should(eventName, quests, false), "unchanged watched quest")
        Harness.assertTrue(should(eventName, quests, true), "changed watched quest")
      else
        Harness.assertTrue(should(eventName, quests), eventName)
      end
    end

    Harness.assertTrue(should("QUEST_LOG_UPDATE", { availableQuests = true }, true))
    Harness.assertFalse(should("QUEST_LOG_UPDATE", { bookPickups = true }, true))
    Harness.assertTrue(should("QUEST_ACCEPTED", { availableQuests = true }))
    Harness.assertTrue(should("QUEST_TURNED_IN", { bookTurnIns = true }))
    Harness.assertTrue(should("QUEST_TURNED_IN", { bookPickups = true }))
    Harness.assertTrue(should("QUEST_ACCEPTED", { bookTurnIns = true }))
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
  end)

  Harness.test("route coordinator rebuilds only for changed quest-log state", function()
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
    Harness.assertTrue(coordinator:OnEvent("QUEST_LOG_UPDATE", false, "progress", true))
    Harness.assertEqual(1, buildCount)
    Harness.assertStringContains(timingLogs[1], "2000 ms debounce")
    Harness.assertStringContains(timingLogs[2], "2000 ms")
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

    coordinator:OnEvent("QUEST_LOG_UPDATE", false, "burst-1", true)
    now = 400
    coordinator:OnEvent("QUEST_LOG_UPDATE", false, "burst-2", true)
    now = 800
    coordinator:OnEvent("QUEST_LOG_UPDATE", false, "burst-3", true)
    now = 1200
    coordinator:OnEvent("QUEST_LOG_UPDATE", false, "burst-4", true)
    Harness.assertStringContains(timingLogs[#timingLogs], "300 ms debounce")

    now = 1500
    for _, scheduled in ipairs(callbacks) do
      if scheduled.deadline <= now then scheduled.callback() end
    end
    Harness.assertEqual(1, buildCount)
  end)

  Harness.test("bag changes refresh quest item progress and book ownership", function()
    Harness.assertTrue(should("BAG_UPDATE_DELAYED", { questSources = true }))
    Harness.assertTrue(should("BAG_UPDATE_DELAYED", { questSources = true }, false))
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { bookPickups = true }, false))
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { availableQuests = true }))
    Harness.assertTrue(should("BAG_UPDATE_DELAYED", { bookPickups = true }))
    Harness.assertTrue(should("BAG_UPDATE_DELAYED", { bookTurnIns = true }))
    Harness.assertTrue(should("BAG_UPDATE_DELAYED", { skills = true }))
    Harness.assertFalse(should("BAG_UPDATE_DELAYED", { flightPaths = true }))
  end)

  Harness.test("source refreshes are scoped to event dependencies", function()
    local recipeLearned = policy.SourcesToRefresh("NEW_RECIPE_LEARNED")
    Harness.assertTrue(recipeLearned.skillUpgrades)
    Harness.assertTrue(recipeLearned.availableQuests)

    local bags = policy.SourcesToRefresh("BAG_UPDATE_DELAYED")
    Harness.assertTrue(bags.questObjectives)
    Harness.assertTrue(bags.pvpQuests)
    Harness.assertTrue(bags.skillUpgrades)
    Harness.assertTrue(bags.books)
    Harness.assertFalse(bags.availableQuests == true)
    Harness.assertFalse(bags.flightPaths == true)

    local unchangedBags = policy.SourcesToRefresh("BAG_UPDATE_DELAYED",
      { questSources = true }, nil, false)
    Harness.assertTrue(unchangedBags.questObjectives)
    Harness.assertTrue(unchangedBags.pvpQuests)
    Harness.assertFalse(unchangedBags.skillUpgrades == true)
    Harness.assertFalse(unchangedBags.books == true)

    local questLogUpdate = policy.SourcesToRefresh("QUEST_LOG_UPDATE")
    Harness.assertFalse(questLogUpdate.books == true)
    Harness.assertFalse(questLogUpdate.availableQuests == true)
    local objectiveProgress = policy.SourcesToRefresh("QUEST_LOG_UPDATE", {},
      {
        quests = {},
        objectives = {
          { questID = 101, objectiveID = 1, previous = { numFulfilled = 2 },
            current = { numFulfilled = 3 } },
        },
        addedQuestIDs = {},
        removedQuestIDs = {},
      }, true)
    Harness.assertFalse(objectiveProgress.availableQuests == true)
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
      }, true)
    Harness.assertTrue(completion.availableQuests)
    local questTurnIn = policy.SourcesToRefresh("QUEST_TURNED_IN")
    Harness.assertTrue(questTurnIn.availableQuests)
    Harness.assertTrue(questTurnIn.books)

    local onlyQuestObjectives = policy.SourcesToRefresh("QUEST_ACCEPTED", {
      questObjectives = true,
      pvpQuests = false,
      availableQuests = false,
      bookPickups = false,
      bookTurnIns = false,
    })
    Harness.assertTrue(onlyQuestObjectives.questObjectives)
    Harness.assertFalse(onlyQuestObjectives.pvpQuests == true)
    Harness.assertFalse(onlyQuestObjectives.availableQuests == true)
    Harness.assertFalse(onlyQuestObjectives.books == true)

    local preciseBagChange = policy.SourcesToRefresh("BAG_UPDATE_DELAYED", {
      questObjectives = true,
      pvpQuests = false,
      skills = false,
      bookPickups = false,
      bookTurnIns = false,
    }, nil, true)
    Harness.assertTrue(preciseBagChange.questObjectives)
    Harness.assertFalse(preciseBagChange.pvpQuests == true)
    Harness.assertFalse(preciseBagChange.skillUpgrades == true)
    Harness.assertFalse(preciseBagChange.books == true)

    local exploration = policy.SourcesToRefresh("MAP_EXPLORATION_UPDATED")
    Harness.assertTrue(exploration.flightPaths)
    Harness.assertTrue(exploration.availableQuests)
    Harness.assertFalse(exploration.questObjectives == true)
    Harness.assertFalse(exploration.skillUpgrades == true)
    Harness.assertFalse(exploration.books == true)

    local safeBookLevelUp = policy.SourcesToRefresh("PLAYER_LEVEL_UP", {
      safeBookZones = true,
    })
    Harness.assertTrue(safeBookLevelUp.books)
    local normalLevelUp = policy.SourcesToRefresh("PLAYER_LEVEL_UP", {
      safeBookZones = false,
    })
    Harness.assertFalse(normalLevelUp.books == true)

    local zoneChange = policy.SourcesToRefresh("ZONE_CHANGED_NEW_AREA")
    Harness.assertTrue(zoneChange.skillUpgrades)
    Harness.assertTrue(zoneChange.availableQuests)

    local worldEntry = policy.SourcesToRefresh("PLAYER_ENTERING_WORLD", {
      questObjectives = true,
      pvpQuests = false,
      availableQuests = false,
      skills = false,
      flightPaths = true,
      bookPickups = false,
      bookTurnIns = false,
    })
    Harness.assertTrue(worldEntry.questObjectives)
    Harness.assertFalse(worldEntry.pvpQuests == true)
    Harness.assertFalse(worldEntry.availableQuests == true)
    Harness.assertFalse(worldEntry.skillUpgrades == true)
    Harness.assertTrue(worldEntry.flightPaths)
    Harness.assertFalse(worldEntry.books == true)
  end)

  Harness.test("level and travel events refresh only affected route sources", function()
    Harness.assertTrue(should("PLAYER_LEVEL_UP", { questSources = true }))
    Harness.assertTrue(should("PLAYER_LEVEL_UP", { availableQuests = true }))
    Harness.assertTrue(should("PLAYER_LEVEL_UP", { skills = true }))
    Harness.assertFalse(should("PLAYER_LEVEL_UP", { bookPickups = true }))
    Harness.assertTrue(should("PLAYER_LEVEL_UP", {
      bookPickups = true, safeBookZones = true,
    }))
    Harness.assertFalse(should("PLAYER_LEVEL_UP", {
      bookPickups = true, safeBookZones = false,
    }))

    Harness.assertTrue(should("MAP_EXPLORATION_UPDATED", { flightPaths = true }))
    Harness.assertFalse(should("MAP_EXPLORATION_UPDATED", { questSources = true }))
    Harness.assertTrue(should("ZONE_CHANGED_NEW_AREA", { hasRouteSources = true }))
    Harness.assertTrue(should("HEARTHSTONE_BOUND", { hasRouteSources = true }))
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
    Harness.assertFalse(confirmation.RequiresFullRouteRefresh(progress))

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
    Harness.assertTrue(confirmation.RequiresFullRouteRefresh(completed))
    local routeBeforeAction = {
      objectiveStep,
      { kind = "objective", questID = 202, questObjectiveIndex = 1 },
    }
    local routeAfterAction, nextStep, applied = confirmation.ApplyToRoute(
      routeBeforeAction, 1, completed, {
        { kind = "turnin", questID = 101 },
      })
    Harness.assertTrue(applied)
    Harness.assertEqual(1, nextStep)
    Harness.assertEqual("turnin", routeAfterAction[1].kind)
    Harness.assertEqual(202, routeAfterAction[2].questID)
    Harness.assertEqual("objective", routeBeforeAction[1].kind,
      "route advancement must not mutate the previous route snapshot")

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
      flightPathStatus = "unconfirmed",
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
    Harness.assertFalse(confirmation.RequiresFullRouteRefresh(turnedIn))
  end)
end
