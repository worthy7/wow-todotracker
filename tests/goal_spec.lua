return function(Harness, ToDo, loadAddonChunk, testStates)
  loadAddonChunk("QuestXPProjection.lua", ToDo)
  loadAddonChunk("QuestAvailability.lua", ToDo)
  loadAddonChunk("GoalPlanner.lua", ToDo)
  ToDo.RouteObjective = {
    TRAVEL_TIME = "travelTime",
    XP_PER_TRAVEL_TIME = "xpPerTravelTime",
  }

  local Goals = ToDo.GoalModel
  local Planner = ToDo.GoalPlanner

  local function searchQuestPrerequisites(prerequisiteField, prerequisiteIDs)
    local records = {
      [100] = { id = 100, requiredLevel = 1, level = 1 },
      [101] = { id = 101, requiredLevel = 1, level = 1 },
      [200] = {
        id = 200,
        requiredLevel = 1,
        level = 1,
        [prerequisiteField] = prerequisiteIDs,
      },
    }
    local state, stateError = Planner.HydrateState({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {
        [100] = { active = true },
        [101] = { active = true },
      },
      completedQuests = { [100] = false, [101] = false, [200] = false },
      questObjectives = {},
      questReadyToTurnIn = { [100] = true, [101] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = { [100] = false, [101] = false, [200] = false } })
    if not state then return nil, nil, stateError end

    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 100, 101, 200 } end,
      GetQuest = function(_, questID) return records[questID] end,
    })
    local initial = provider:Evaluate(state)
    local route = {
      {
        kind = "turnin",
        questID = 100,
        routeKey = "quest-turnin:100",
        point = { c = 0, x = 100, y = 0 },
      },
      {
        kind = "turnin",
        questID = 101,
        routeKey = "quest-turnin:101",
        point = { c = 0, x = 10, y = 0 },
      },
    }
    local function targetStages()
      return {
        {
          kind = "availableQuest",
          questID = 200,
          routeKey = "quest-accept:200",
          goalAvailabilityQuestID = 200,
          point = { c = 0, x = 11, y = 0 },
        },
        {
          kind = "objective",
          questID = 200,
          questObjectiveIndex = 1,
          objectiveRequired = 1,
          routeKey = "quest-objective:200:1",
          requiredStopKeys = { "quest-accept:200" },
          point = { c = 0, x = 12, y = 0 },
        },
        {
          kind = "turnin",
          questID = 200,
          routeKey = "quest-turnin:200",
          requiredStopKeys = { "quest-objective:200:1" },
          point = { c = 0, x = 13, y = 0 },
        },
      }
    end
    local function discoverStops(projectedState, previousAvailability)
      local evaluated = provider:Evaluate(projectedState)
      local stops = evaluated.available[200]
        and not previousAvailability.available[200] and targetStages() or {}
      return stops, { available = evaluated.available }
    end
    return Planner.SearchRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 200 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      initialAvailability = { available = initial.available },
      discoverStops = discoverStops,
    })
  end

  Harness.test("goal model normalizes and validates saved goal plans", function()
    local plan, warning = Goals.NormalizePlan({
      mode = "any",
      nextID = 2,
      goals = {
        { id = 1, type = Goals.TYPE_LEVEL, target = 50 },
        { id = 1, type = Goals.TYPE_BOOKS, target = 20 },
        { id = 2, type = Goals.TYPE_LEVEL, target = 61 },
      },
    })

    Harness.assertEqual(Goals.MODE_ANY, plan.mode)
    Harness.assertEqual(1, #plan.goals)
    Harness.assertEqual(2, plan.nextID)
    Harness.assertStringContains(warning, "invalid or duplicate")
    local updated, added = Goals.Add(plan, Goals.TYPE_BOOKS, 20)
    Harness.assertEqual(2, added.id)
    Harness.assertEqual(3, updated.nextID)
    local removed, didRemove = Goals.Remove(updated, added.id)
    Harness.assertTrue(didRemove)
    Harness.assertEqual(1, #removed.goals)
  end)

  Harness.test("quest level constraints use the simulated player level", function()
    local plan = {
      constraints = { questLevelGap = 2 },
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 50 } },
    }
    Harness.assertFalse(Goals.AllowsQuestLevel(plan, { level = 20 }, 22))
    Harness.assertTrue(Goals.AllowsQuestLevel(plan, { level = 21 }, 22))
    Harness.assertTrue(Goals.AllowsQuestLevel(plan, { level = 22 }, 22))

    local disabled = Goals.SetQuestLevelGap(plan, 0)
    Harness.assertTrue(Goals.AllowsQuestLevel(disabled, { level = 20 }, 22))
  end)

  Harness.test("goal model evaluates all and any goal completion", function()
    local plan = {
      mode = Goals.MODE_ALL,
      goals = {
        { id = 1, type = Goals.TYPE_LEVEL, target = 50 },
        { id = 2, type = Goals.TYPE_QUEST, target = 7001 },
        { id = 3, type = Goals.TYPE_BOOKS, target = 20 },
      },
    }
    local state = {
      level = 50,
      completedQuests = { [7001] = true },
      booksHandedIn = 18,
    }
    local all = Goals.EvaluatePlan(plan, state)
    Harness.assertFalse(all.complete)
    Harness.assertEqual(2, all.completeCount)
    Harness.assertEqual("18 / 20 handed in", all.goals[3].progress)

    plan.mode = Goals.MODE_ANY
    local any = Goals.EvaluatePlan(plan, state)
    Harness.assertTrue(any.complete)

    local unknown = Goals.EvaluatePlan({
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 99 } },
    }, {})
    Harness.assertEqual("unknown", unknown.status)
  end)

  Harness.test("goal state capture reads level, quest completion, and book hand-ins", function()
    local previousPorts, previousBookSources = ToDo.Ports, ToDo.BookSources
    local client = {
      UnitLevel = function() return 30 end,
      C_QuestLog = {
        GetAllCompletedQuestIDs = function() return { 100 } end,
      },
    }
    ToDo.Ports = {
      Get = function(name) return name == "wow" and client or nil end,
    }
    ToDo.BookSources = {
      GetBookStates = function()
        return {
          { state = "done" },
          { state = "manual" },
          { state = "bag" },
        }
      end,
    }

    local ok, state = pcall(Planner.CaptureState, {
      goals = {
        { id = 1, type = Goals.TYPE_LEVEL, target = 50 },
        { id = 2, type = Goals.TYPE_QUEST, target = 100 },
        { id = 3, type = Goals.TYPE_QUEST, target = 200 },
        { id = 4, type = Goals.TYPE_BOOKS, target = 20 },
      },
    })

    ToDo.Ports, ToDo.BookSources = previousPorts, previousBookSources
    Harness.assertTrue(ok, state)
    Harness.assertEqual(30, state.level)
    Harness.assertTrue(state.completedQuests[100])
    Harness.assertFalse(state.completedQuests[200])
    Harness.assertEqual(2, state.booksHandedIn)
    Harness.assertNil(state.captureWarning)
  end)

  Harness.test("planner hydration creates an action-ready character snapshot", function()
    local state, stateError = Planner.HydrateState({
      level = 30,
      faction = "Alliance",
      mapPosition = { mapID = 12, x = 0.25, y = 0.75, zone = "Test Zone" },
      worldPosition = { c = 0, x = 1, y = 2, zone = "Test Zone" },
      quests = {
        [42] = { active = true, complete = false },
      },
      completedQuests = { [100] = true },
      questObjectives = {
        [42] = { [1] = { current = 0, required = 1, complete = false } },
      },
      questReadyToTurnIn = {},
      bags = { [2001] = 2 },
      bank = { [2002] = 3 },
      knownFlightPaths = { [10] = true },
      flightPathStatuses = { [10] = "discovered" },
    }, {
      level = 30,
      completedQuests = { [100] = true },
      booksHandedIn = 1,
      completedBooks = { [3001] = true },
    }, ToDo.QuestXPProjection.CreateState(30, 10, 47400, 60))

    Harness.assertNotNil(state, stateError)
    Harness.assertTrue(state.simulationReady)
    Harness.assertTrue(state.simulationRequested)
    Harness.assertEqual(30, state.level)
    Harness.assertEqual(12, state.position.mapID)
    Harness.assertEqual(0.25, state.position.x)
    Harness.assertTrue(state.activeQuests[42].active)
    Harness.assertTrue(state.completedQuests[100])
    Harness.assertEqual(0, state.questObjectives[42][1].current)
    Harness.assertEqual(2, state.bagItems[2001])
    Harness.assertEqual(3, state.bankItems[2002])
    Harness.assertTrue(state.knownFlightPaths[10])
    Harness.assertEqual(1, state.booksHandedIn)
    Harness.assertTrue(state.completedBooks[3001])
    Harness.assertEqual(10, state.xpState.xp)
    Harness.assertTrue(state.captureAvailability.completedQuests)
  end)

  Harness.test("goal capture hydrates the live snapshot and XP projection", function()
    local previousPorts = ToDo.Ports
    local previousFakeWoWState = ToDo.FakeWoWState
    local previousFromClient = ToDo.QuestXPProjection.FromClient
    ToDo.Ports = {
      Get = function(name)
        if name == "wow" then return { UnitLevel = function() return 30 end } end
      end,
    }
    ToDo.FakeWoWState = {
      Capture = function()
        return {
          level = 30,
          faction = "Alliance",
          mapPosition = { mapID = 12, x = 0.25, y = 0.75 },
          worldPosition = { c = 0, x = 1, y = 2 },
          quests = {},
          completedQuests = {},
          questObjectives = {},
          questReadyToTurnIn = {},
          bags = {},
          bank = {},
          knownFlightPaths = {},
          flightPathStatuses = {},
        }
      end,
    }
    ToDo.QuestXPProjection.FromClient = function()
      return ToDo.QuestXPProjection.CreateState(30, 10, 47400, 60)
    end

    local ok, state = pcall(Planner.CaptureState, {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 50 } },
    }, true)

    ToDo.Ports = previousPorts
    ToDo.FakeWoWState = previousFakeWoWState
    ToDo.QuestXPProjection.FromClient = previousFromClient
    Harness.assertTrue(ok, state)
    Harness.assertTrue(state.simulationReady)
    Harness.assertTrue(state.simulationRequested)
    Harness.assertEqual(30, state.level)
    Harness.assertEqual(12, state.position.mapID)
    Harness.assertEqual(10, state.xpState.xp)
    Harness.assertNil(state.captureWarning)
  end)

  Harness.test("unknown captured goal fields remain unknown", function()
    local result = Goals.EvaluatePlan({
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 20 } },
    }, {
      level = 10,
      captureAvailability = { level = false },
    })

    Harness.assertEqual("unknown", result.status)
    Harness.assertFalse(result.goals[1].known)
  end)

  Harness.test("goal routing reports unavailable hydrated state instead of simulating defaults", function()
    local state = Planner.HydrateState(nil, {
      level = 10,
      completedQuests = {},
    }, nil, { "Character snapshot API is unavailable." })
    local _, _, routeError = Planner.TrimRoute({ { kind = "turnin", questID = 42 } }, {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 20 } },
    }, state)

    Harness.assertStringContains(routeError, "Character snapshot API is unavailable.")
  end)

  Harness.test("goal traversal applies quest and book transitions to hydrated state", function()
    local state = Planner.HydrateState({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 1, y = 2 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 10,
      completedQuests = {},
      booksHandedIn = 0,
    })
    local route = {
      { kind = "availableQuest", questID = 42, questTitle = "First quest" },
      {
        kind = "objective",
        questID = 42,
        questTitle = "First quest",
        questObjectiveIndex = 1,
        objectiveRequired = 1,
        objectiveCurrent = 0,
      },
      { kind = "turnin", questID = 42, questTitle = "First quest" },
      { kind = "bookPickup", bookItemID = 55, bookName = "Test book" },
      {
        kind = "bookTurnIn",
        bookItemID = 55,
        bookQuestID = 500,
        bookTasks = { { itemID = 55, questID = 500 } },
      },
    }

    local trimmed, result, routeError = Planner.TrimRoute(route, {
      mode = Goals.MODE_ALL,
      goals = {
        { id = 1, type = Goals.TYPE_QUEST, target = 42 },
        { id = 2, type = Goals.TYPE_BOOKS, target = 1 },
      },
    }, state)

    Harness.assertNil(routeError)
    Harness.assertEqual(5, #trimmed)
    Harness.assertTrue(result.complete)
    Harness.assertNil(state.activeQuests[42])
    Harness.assertNil(state.bagItems[55])
    Harness.assertEqual(0, state.booksHandedIn)
    Harness.assertTrue(trimmed[#trimmed].kind == "bookTurnIn")
  end)

  Harness.test("goal traversal applies projected XP and level transitions", function()
    local state = Planner.HydrateState({
      level = 30,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 1, y = 2 },
      quests = { [42] = { active = true, complete = true } },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [42] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 30,
      completedQuests = {},
    }, ToDo.QuestXPProjection.CreateState(30, 47000, 47400, 60))
    local route = {{
      kind = "turnin",
      questID = 42,
      questTitle = "XP quest",
      questXPBase = 1000,
      questXPLevel = 30,
    }}

    local trimmed, result, routeError = Planner.TrimRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 31 } },
    }, state)

    Harness.assertNil(routeError)
    Harness.assertEqual(1, #trimmed)
    Harness.assertTrue(result.complete)
    Harness.assertEqual(31, trimmed.projectedPlayerLevelAfter)
    Harness.assertEqual(30, state.level)
  end)

  Harness.test("bounded goal search finds the cheapest feasible quest sequence", function()
    local state = Planner.HydrateState({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = {} })
    local route = {
      {
        kind = "availableQuest",
        questID = 42,
        routeKey = "quest-accept:42",
        point = { c = 0, x = 10, y = 0 },
        estimatedTaskSeconds = 0,
      },
      {
        kind = "objective",
        questID = 42,
        questObjectiveIndex = 1,
        objectiveRequired = 1,
        routeKey = "quest-objective:42:1",
        requiredStopKeys = { "quest-accept:42" },
        point = { c = 0, x = 20, y = 0 },
        estimatedTaskSeconds = 60,
      },
      {
        kind = "turnin",
        questID = 42,
        routeKey = "quest-turnin:42",
        requiredStopKeys = { "quest-objective:42:1" },
        point = { c = 0, x = 30, y = 0 },
        estimatedTaskSeconds = 0,
      },
      {
        kind = "availableQuest",
        questID = 99,
        routeKey = "quest-accept:99",
        point = { c = 0, x = 100, y = 0 },
        estimatedTaskSeconds = 0,
      },
    }

    local searched, info, searchError = Planner.SearchRoute(route, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 42 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end)

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertTrue(info.exact)
    Harness.assertEqual(3, #searched)
    Harness.assertEqual(42, searched[1].questID)
    Harness.assertEqual("objective", searched[2].kind)
    Harness.assertEqual("turnin", searched[3].kind)
    Harness.assertEqual(90, info.estimatedSeconds)
    Harness.assertNil(state.completedQuests[42])
  end)

  Harness.test("bounded goal search discovers a quest unlocked by a hand-in", function()
    local state = Planner.HydrateState({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [10] = { active = true } },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [10] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 20, completedQuests = {} })
    local initialAvailability = { available = { [20] = false } }
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "turnin",
        questID = 10,
        routeKey = "quest-turnin:10",
        point = { c = 0, x = 1, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 20 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      initialAvailability = initialAvailability,
      discoverStops = function(projectedState, previousAvailability)
        local unlocked = projectedState.completedQuests[10] == true
        local availability = { available = { [20] = unlocked } }
        if not unlocked or previousAvailability.available[20] then
          return {}, availability
        end
        return {
          {
            kind = "availableQuest",
            questID = 20,
            routeKey = "quest-accept:20",
            goalAvailabilityQuestID = 20,
            point = { c = 0, x = 2, y = 0 },
          },
          {
            kind = "objective",
            questID = 20,
            questObjectiveIndex = 1,
            objectiveRequired = 1,
            routeKey = "quest-objective:20:1",
            requiredStopKeys = { "quest-accept:20" },
            point = { c = 0, x = 3, y = 0 },
          },
          {
            kind = "turnin",
            questID = 20,
            routeKey = "quest-turnin:20",
            requiredStopKeys = { "quest-objective:20:1" },
            point = { c = 0, x = 4, y = 0 },
          },
        }, availability
      end,
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(1, info.discoveredQuestCount)
    Harness.assertEqual(4, #searched)
    Harness.assertEqual(10, searched[1].questID)
    Harness.assertEqual(20, searched[2].questID)
    Harness.assertEqual("objective", searched[3].kind)
    Harness.assertEqual("turnin", searched[4].kind)
  end)

  Harness.test("skill targets require training the cap and can unlock quest goals", function()
    local state, stateError = Planner.HydrateState({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      quests = {},
      completedQuests = { [200] = false },
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
      skills = { [185] = { value = 150, maxValue = 150 } },
      professions = {
        Cooking = { name = "Cooking", skillLine = 185, skill = 150, maxSkill = 150 },
      },
    }, { level = 20, completedQuests = { [200] = false } })
    Harness.assertNotNil(state, stateError)
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 200 } },
    }
    local capUnlock = {
      kind = "cookingSkill",
      routeKey = "skill-cap:185:225",
      skillID = 185,
      profession = "Cooking",
      professionSkillLine = 185,
      skillCapTarget = 225,
      point = { c = 0, x = 1, y = 0 },
    }
    local skillTarget = {
      kind = "skillTarget",
      routeKey = "skill-target:185:225",
      skillID = 185,
      profession = "Cooking",
      professionSkillLine = 185,
      skillTarget = 225,
      requiredPlayerLevel = 20,
      skillSecondsPerPoint = 120,
      noLocation = true,
    }
    local filtered = Planner.FilterStops({ capUnlock, skillTarget }, plan, state)
    Harness.assertEqual(2, #filtered)

    local searched, info, searchError = Planner.SearchRoute({
      capUnlock,
      skillTarget,
    }, plan, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      initialAvailability = { available = { [200] = false } },
      discoverStops = function(projectedState, previousAvailability)
        local cooking = projectedState.professions.Cooking
        local unlocked = cooking.skill >= 225
        local availability = { available = { [200] = unlocked } }
        if not unlocked or previousAvailability.available[200] then
          return {}, availability
        end
        return {
          {
            kind = "availableQuest",
            questID = 200,
            routeKey = "quest-accept:200",
            goalAvailabilityQuestID = 200,
            point = { c = 0, x = 2, y = 0 },
          },
          {
            kind = "objective",
            questID = 200,
            questObjectiveIndex = 1,
            objectiveRequired = 1,
            routeKey = "quest-objective:200:1",
            requiredStopKeys = { "quest-accept:200" },
            point = { c = 0, x = 3, y = 0 },
          },
          {
            kind = "turnin",
            questID = 200,
            routeKey = "quest-turnin:200",
            requiredStopKeys = { "quest-objective:200:1" },
            point = { c = 0, x = 4, y = 0 },
          },
        }, availability
      end,
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(5, #searched)
    Harness.assertEqual("cookingSkill", searched[1].kind)
    Harness.assertEqual("skillTarget", searched[2].kind)
    Harness.assertEqual(9000, searched[2].estimatedTaskSeconds)
    Harness.assertEqual(0, searched[2].estimatedTravelSeconds)
    Harness.assertEqual("availableQuest", searched[3].kind)
    Harness.assertEqual("objective", searched[4].kind)
    Harness.assertEqual("turnin", searched[5].kind)
  end)

  Harness.test("goal optimizer chooses the cheaper any-of Questie prerequisite", function()
    local searched, info, searchError =
      searchQuestPrerequisites("preQuestSingle", { 100, 101 })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(4, #searched)
    Harness.assertEqual("turnin", searched[1].kind)
    Harness.assertEqual(101, searched[1].questID,
      "the closer of the two alternative prerequisites is selected")
    Harness.assertEqual("availableQuest", searched[2].kind)
    Harness.assertEqual(200, searched[2].questID)
    Harness.assertEqual("objective", searched[3].kind)
    Harness.assertEqual("turnin", searched[4].kind)
    for _, stop in ipairs(searched) do
      Harness.assertFalse(stop.kind == "turnin" and stop.questID == 100,
        "the other alternative is not treated as mandatory")
    end
  end)

  Harness.test("goal optimizer requires every Questie preQuestGroup prerequisite", function()
    local searched, info, searchError =
      searchQuestPrerequisites("preQuestGroup", { 100, 101 })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(5, #searched)
    Harness.assertEqual(101, searched[1].questID)
    Harness.assertEqual(100, searched[2].questID)
    Harness.assertEqual("availableQuest", searched[3].kind)
    Harness.assertEqual(200, searched[3].questID)
    Harness.assertEqual("objective", searched[4].kind)
    Harness.assertEqual("turnin", searched[5].kind)
  end)

  Harness.test("bounded goal search discovers quests unlocked by a projected level-up", function()
    local state = Planner.HydrateState({
      level = 30,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = { [10] = { active = true, complete = true } },
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = { [10] = true },
      bags = {},
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 30, completedQuests = {} },
      ToDo.QuestXPProjection.CreateState(30, 47000, 47400, 60))
    local unlockedAtLevel
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "turnin",
        questID = 10,
        questXPBase = 1000,
        questXPLevel = 30,
        routeKey = "quest-turnin:10",
        point = { c = 0, x = 1, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 20 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      initialAvailability = { available = { [20] = false } },
      discoverStops = function(projectedState, previousAvailability)
        local unlocked = projectedState.level >= 31
        local availability = { available = { [20] = unlocked } }
        if not unlocked or previousAvailability.available[20] then
          return {}, availability
        end
        unlockedAtLevel = projectedState.level
        return {
          {
            kind = "availableQuest",
            questID = 20,
            routeKey = "quest-accept:20",
            goalAvailabilityQuestID = 20,
            point = { c = 0, x = 2, y = 0 },
          },
          {
            kind = "turnin",
            questID = 20,
            questXPBase = 0,
            questXPLevel = 31,
            routeKey = "quest-turnin:20",
            requiredStopKeys = { "quest-accept:20" },
            point = { c = 0, x = 3, y = 0 },
          },
        }, availability
      end,
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(31, unlockedAtLevel)
    Harness.assertEqual(1, info.discoveredQuestCount)
    Harness.assertEqual(3, #searched)
    Harness.assertEqual(20, searched[2].questID)
    Harness.assertEqual("turnin", searched[3].kind)
  end)

  Harness.test("bounded goal search selects the nearest held book", function()
    local state = Planner.HydrateState({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [10] = 1, [20] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 20,
      completedQuests = {},
      booksHandedIn = 0,
      completedBooks = {},
    })
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "bookTurnIn",
        bookItemID = 10,
        bookQuestID = 110,
        bookTasks = { { itemID = 10, questID = 110 } },
        point = { c = 0, x = 40, y = 0 },
      },
      {
        kind = "bookTurnIn",
        bookItemID = 20,
        bookQuestID = 120,
        bookTasks = { { itemID = 20, questID = 120 } },
        point = { c = 0, x = 5, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_BOOKS, target = 1 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end)

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertEqual(20, searched[1].bookItemID)
    Harness.assertEqual(5, info.estimatedSeconds)
  end)

  Harness.test("bounded goal search accounts for a ready hearthstone", function()
    local state = Planner.HydrateState({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [10] = 1, [20] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 20,
      completedQuests = {},
      booksHandedIn = 0,
      completedBooks = {},
    })
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "bookTurnIn",
        bookItemID = 10,
        bookTasks = { { itemID = 10 } },
        point = { c = 0, x = 45, y = 0 },
        hearthstoneBefore = true,
      },
      {
        kind = "bookTurnIn",
        bookItemID = 20,
        bookTasks = { { itemID = 20 } },
        point = { c = 0, x = 80, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_BOOKS, target = 1 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, {
      hearthstoneAvailable = true,
      hearthstoneDestination = { c = 0, x = 100, y = 0 },
    })

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual(20, searched[1].bookItemID)
    Harness.assertTrue(searched[1].hearthstoneBefore)
    Harness.assertEqual(true, info.hearthstoneUsed)
    Harness.assertEqual(30, info.estimatedSeconds)
  end)

  Harness.test("bounded goal search clears stale hearthstone instructions", function()
    local state = Planner.HydrateState({
      level = 20,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [10] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, {
      level = 20,
      completedQuests = {},
      booksHandedIn = 0,
      completedBooks = {},
    })
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "bookTurnIn",
        bookItemID = 10,
        bookTasks = { { itemID = 10 } },
        point = { c = 0, x = 45, y = 0 },
        hearthstoneBefore = true,
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_BOOKS, target = 1 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end)

    Harness.assertNotNil(searched, searchError)
    Harness.assertEqual("optimalWithinCandidates", info.status)
    Harness.assertNil(searched[1].hearthstoneBefore)
    Harness.assertEqual(45, searched[1].estimatedTravelSeconds)
  end)

  Harness.test("bounded goal search reports when its expansion limit is reached", function()
    local state = Planner.HydrateState({
      level = 10,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0.1, y = 0.2 },
      worldPosition = { c = 0, x = 0, y = 0 },
      quests = {},
      completedQuests = {},
      questObjectives = {},
      questReadyToTurnIn = {},
      bags = { [20] = 1 },
      bank = {},
      knownFlightPaths = {},
      flightPathStatuses = {},
    }, { level = 10, completedQuests = {}, booksHandedIn = 0 })
    local searched, info, searchError = Planner.SearchRoute({
      {
        kind = "bookTurnIn",
        bookItemID = 20,
        bookTasks = { { itemID = 20 } },
        point = { c = 0, x = 1, y = 0 },
      },
      {
        kind = "bookTurnIn",
        bookItemID = 21,
        bookTasks = { { itemID = 21 } },
        point = { c = 0, x = 2, y = 0 },
      },
    }, {
      goals = { { id = 1, type = Goals.TYPE_BOOKS, target = 2 } },
    }, state, { c = 0, x = 0, y = 0 }, function(from, to)
      return math.abs(to.x - from.x)
    end, { maxExpansions = 1 })

    Harness.assertNil(searched)
    Harness.assertEqual("limit", info.status)
    Harness.assertEqual(1, info.expandedStates)
    Harness.assertStringContains(searchError, "expansion limit")
  end)

  Harness.test("goal candidate filtering retains task dependencies only", function()
    local pickup = { kind = "bookPickup", routeKey = "book-pickup:1" }
    local handIn = {
      kind = "bookTurnIn",
      routeKey = "book-turn-in:1",
      requiredStopKeys = { "book-pickup:1" },
      bookTasks = { { itemID = 1 } },
    }
    local unrelated = { kind = "flightPath", routeKey = "flight:2" }
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_BOOKS, target = 1 } },
    }

    local filtered = Planner.FilterStops({ pickup, handIn, unrelated }, plan, {
      level = 20,
      completedQuests = {},
      booksHandedIn = 0,
    })

    Harness.assertEqual(2, #filtered)
    Harness.assertEqual(pickup, filtered[1])
    Harness.assertEqual(handIn, filtered[2])
  end)

  Harness.test("quest goal filtering keeps active and Questie prerequisite tasks", function()
    local activePrerequisite = { kind = "turnin", questID = 10 }
    local prerequisiteStarter = {
      kind = "availableQuest",
      questID = 11,
      routeKey = "quest-accept:11",
    }
    local prerequisiteObjective = {
      kind = "objective",
      questID = 11,
      futureQuestStage = true,
      plannedForAvailableQuestID = 11,
      requiredStopKeys = { "quest-accept:11" },
    }
    local targetTask = { kind = "turnin", questID = 20 }
    local unrelated = { kind = "turnin", questID = 30 }
    local filtered = Planner.FilterStops({
      activePrerequisite,
      prerequisiteStarter,
      prerequisiteObjective,
      targetTask,
      unrelated,
    }, {
      goals = { { id = 1, type = Goals.TYPE_QUEST, target = 20 } },
    }, {
      level = 20,
      activeQuests = { [10] = { active = true } },
      completedQuests = { [20] = false },
    }, {
      [10] = true,
      [11] = true,
      [20] = true,
    })

    Harness.assertEqual(4, #filtered)
    Harness.assertEqual(activePrerequisite, filtered[1])
    Harness.assertEqual(prerequisiteStarter, filtered[2])
    Harness.assertEqual(prerequisiteObjective, filtered[3])
    Harness.assertEqual(targetTask, filtered[4])
  end)

  Harness.test("goal route trimming stops at the first fulfilled goal", function()
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_BOOKS, target = 2 } },
    }
    local first = {
      kind = "bookTurnIn",
      bookTasks = { { itemID = 100 } },
      estimatedTravelSeconds = 60,
      estimatedTaskSeconds = 0,
    }
    local second = {
      kind = "bookTurnIn",
      bookTasks = { { itemID = 101 } },
      estimatedTravelSeconds = 120,
      estimatedTaskSeconds = 0,
    }
    local extra = {
      kind = "bookTurnIn",
      bookTasks = { { itemID = 102 } },
      estimatedTravelSeconds = 120,
      estimatedTaskSeconds = 0,
    }
    local original = { first, second, extra, estimatedTotalSeconds = 300 }

    local trimmed, result = Planner.TrimRoute(original, plan, {
      booksHandedIn = 0,
      completedQuests = {},
    })

    Harness.assertEqual(2, #trimmed)
    Harness.assertEqual(180, trimmed.estimatedTotalSeconds)
    Harness.assertTrue(result.complete)
  end)

  Harness.test("level goal route trimming projects XP before retaining later tasks", function()
    local xpState = ToDo.QuestXPProjection.CreateState(30, 47000, 47400, 60)
    local turnIn = {
      kind = "turnin",
      questID = 42,
      questXPBase = 1000,
      questXPLevel = 30,
      points = { { c = 0, x = 1, y = 0 } },
      estimatedTravelSeconds = 60,
      estimatedTaskSeconds = 0,
    }
    local extra = {
      kind = "objective",
      objectiveTaskType = "kill",
      points = { { c = 0, x = 2, y = 0 } },
      estimatedTravelSeconds = 60,
      estimatedTaskSeconds = 60,
    }
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 31 } },
    }

    local trimmed, result = Planner.TrimRoute({ turnIn, extra }, plan, {
      level = 30,
      completedQuests = {},
      booksHandedIn = 0,
    }, xpState)

    Harness.assertEqual(1, #trimmed)
    Harness.assertTrue(result.complete)
    local _, finalXPState = ToDo.QuestXPProjection.ProjectRoute(trimmed, xpState)
    Harness.assertEqual(31, finalXPState.level)
    Harness.assertEqual(60, trimmed.estimatedTravelSeconds)
    Harness.assertEqual(60, trimmed.estimatedTotalSeconds)
  end)

  Harness.test("all goals use shortest estimated-time ordering", function()
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 50 } },
    }
    Harness.assertEqual("travelTime",
      Planner.RecommendedRouteObjective(plan, "travelTime"))
  end)

  Harness.test("level-one local state plans through newly unlocked quests to level three", function()
    local xpState, xpError =
      ToDo.QuestXPProjection.CreateState(1, 0, 400, 60)
    Harness.assertNotNil(xpState, xpError)
    local fixture = testStates.load_default_human_paladin_state({
      mapPosition = { mapID = 1429, x = 0.5, y = 0.5, zone = "Elwynn Forest" },
      xpState = xpState,
    })
    local plan = {
      goals = { { id = 1, type = Goals.TYPE_LEVEL, target = 3 } },
    }

    local function questStops(questID, title, questLevel, questXP, x)
      local prefix = "quest:" .. tostring(questID)
      local acceptKey = prefix .. ":accept"
      local objectiveKey = prefix .. ":objective"
      return {
        {
          kind = "availableQuest",
          questID = questID,
          questTitle = title,
          goalAvailabilityQuestID = questID,
          routeKey = acceptKey,
          point = { c = 0, x = x, y = 0 },
        },
        {
          kind = "objective",
          questID = questID,
          questTitle = title,
          questObjectiveIndex = 1,
          objectiveRequired = 1,
          requiredStopKeys = { acceptKey },
          routeKey = objectiveKey,
          point = { c = 0, x = x + 1, y = 0 },
        },
        {
          kind = "turnin",
          questID = questID,
          questTitle = title,
          questXPBase = questXP,
          questXPLevel = questLevel,
          requiredStopKeys = { objectiveKey },
          routeKey = prefix .. ":turnin",
          point = { c = 0, x = x + 2, y = 0 },
        },
      }
    end

    local secondQuestStops = questStops(102, "Level-two quest", 2, 800, 10)
    local candidates = questStops(101, "Starting quest", 1, 600, 1)
    local initialAvailability = { available = { [101] = true } }
    local function discoverStops(state, previousAvailability)
      local available = {}
      for questID, isAvailable in pairs(previousAvailability.available) do
        available[questID] = isAvailable
      end
      local newStops = {}
      if state.level >= 2 and available[102] ~= true then
        available[102] = true
        newStops = secondQuestStops
      end
      return newStops, { available = available }
    end
    local function travelTime(from, to)
      return math.abs(from.x - to.x)
    end
    local origin = { c = 0, x = 0, y = 0, name = "Northshire" }
    local route, searchInfo, searchError = Planner.SearchRoute(
      candidates, plan, fixture.plannerState, origin, travelTime, {
        initialAvailability = initialAvailability,
        discoverStops = discoverStops,
      })

    Harness.assertNotNil(route, searchError)
    Harness.assertEqual(6, #route)
    Harness.assertEqual("optimalWithinCandidates", searchInfo.status)
    Harness.assertEqual(1, searchInfo.discoveredQuestCount)
    local routeKeys = {}
    for _, stop in ipairs(route) do
      routeKeys[#routeKeys + 1] = stop.routeKey
    end
    Harness.assertEqual(table.concat({
      "quest:101:accept",
      "quest:101:objective",
      "quest:101:turnin",
      "quest:102:accept",
      "quest:102:objective",
      "quest:102:turnin",
    }, ","), table.concat(routeKeys, ","))

    local _, finalXPState = ToDo.QuestXPProjection.ProjectRoute(route, xpState)
    Harness.assertEqual(3, finalXPState.level)
    Harness.assertTrue(ToDo.GoalModel.EvaluatePlan(plan, {
      level = finalXPState.level,
    }).complete)
    Harness.assertEqual(1, fixture.plannerState.level,
      "planning must not mutate the level-one starting state")

    io.write("PLAN level 1 -> 3:\n")
    for index, stop in ipairs(route) do
      io.write(string.format("  %d. %s - %s\n",
        index, tostring(stop.questTitle), tostring(stop.kind)))
    end
    io.write(string.format("PLAN result: level %d; discovered %d quest during planning.\n",
      finalXPState.level, searchInfo.discoveredQuestCount))
  end)

  Harness.test("test-state loaders return isolated fixtures", function()
    local first = testStates.load_default_human_paladin_state()
    local second = testStates.load_default_human_paladin_state()
    Harness.assertEqual("PALADIN", first.client.class)
    Harness.assertEqual("Human", first.client.race)
    Harness.assertTrue(first.client ~= second.client)
    Harness.assertTrue(first.plannerState ~= second.plannerState)

    first.client.bags[990501] = 1
    first.plannerState.bagItems[990501] = 1
    Harness.assertNil(second.client.bags[990501])
    Harness.assertNil(second.plannerState.bagItems[990501])
  end)

  Harness.test("named level-goal state pre-collects quest 705 items before acceptance", function()
      local fixture = testStates.load_state("wont_finish_build_issue")
      local exportedState = fixture.snapshot
      local plannerSettings = exportedState.plannerSettings
      local savedGoals = plannerSettings and plannerSettings.goalPlan
        and plannerSettings.goalPlan.goals
      local savedGoal = type(savedGoals) == "table" and savedGoals[1]
      Harness.assertEqual(Goals.TYPE_LEVEL, savedGoal and savedGoal.type)
      Harness.assertEqual(44, savedGoal and savedGoal.target)
      Harness.assertEqual("required",
        plannerSettings and plannerSettings.sources
          and plannerSettings.sources.availableQuests)
      Harness.assertTrue(fixture.plannerState.simulationReady)
      local itemID = 990500
      local objective = {
        kind = "objective",
        questID = 705,
        questTitle = "Quest 705",
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 1,
        objectiveItemID = itemID,
        preQuestCollectible = true,
        routeKey = "precollect:705:1",
      }
      local catalog = {
        [705] = {
          [1] = {
            current = 0,
            required = 1,
            complete = false,
            itemID = itemID,
          },
        },
      }

      local precollected, _, _, collectError =
        Planner.ApplyStop(fixture.plannerState, objective, nil, catalog)
      Harness.assertNil(collectError)
      Harness.assertEqual(1, precollected.bagItems[itemID])
    end)
end
