return function(Harness, fixtures, loadAddonChunk)
  local ToDo = {}
  loadAddonChunk("IntegrationPorts.lua", ToDo)
  local loaded, loadError = pcall(loadAddonChunk, "ActionState.lua", ToDo)
  if not loaded then
    Harness.test("ActionState exposes a pure action reducer", function()
      error("EXPECTED RED: ActionState.lua is missing or failed to load: "
        .. tostring(loadError), 0)
    end)
    Harness.test("QuestAvailability evaluates Questie master records", function()
      error("EXPECTED RED: QuestAvailability.lua is missing.", 0)
    end)
    Harness.test("RouteSimulation replans after each projected action", function()
      error("EXPECTED RED: RouteSimulation.lua is missing.", 0)
    end)
    return
  end

  local availabilityLoaded, availabilityLoadError =
    pcall(loadAddonChunk, "QuestAvailability.lua", ToDo)
  local simulationLoaded, simulationLoadError =
    pcall(loadAddonChunk, "RouteSimulation.lua", ToDo)

  Harness.test("ActionState exposes a pure action reducer", function()
    Harness.assertTrue(availabilityLoaded, availabilityLoadError)
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local Simulation = ToDo.ActionState
    Harness.assertNotNil(Simulation)

    local initial = Simulation.Create({
      level = 10,
      faction = "Alliance",
      raceMask = 2,
      classMask = 1,
      position = { continent = 0, mapID = 101, x = 0.1, y = 0.2, zone = "Start" },
      activeQuests = { [100] = true },
      bagItems = { [501] = 2 },
    })

    local accepted, acceptEvents = Simulation.Reduce(initial, {
      type = "acceptQuest",
      questID = 200,
    })
    Harness.assertEqual(true, accepted.activeQuests[200])
    Harness.assertNil(initial.activeQuests[200])
    Harness.assertEqual("QUEST_ACCEPTED", acceptEvents[1].name)

    local looted, lootEvents = Simulation.Reduce(accepted, {
      type = "lootItem",
      itemID = 7001,
      count = 2,
    })
    Harness.assertEqual(2, looted.bagItems[7001])
    Harness.assertNil(accepted.bagItems[7001])
    Harness.assertEqual("BAG_UPDATE_DELAYED", lootEvents[1].name)

    local turnedIn, turnInEvents = Simulation.Reduce(looted, {
      type = "turnInQuest",
      questID = 200,
      consumeItems = { { itemID = 7001, count = 1 } },
    })
    Harness.assertNil(turnedIn.activeQuests[200])
    Harness.assertEqual(true, turnedIn.completedQuests[200])
    Harness.assertEqual(1, turnedIn.bagItems[7001])
    Harness.assertEqual("BAG_UPDATE_DELAYED", turnInEvents[1].name)
    Harness.assertEqual("QUEST_REMOVED", turnInEvents[2].name)
    Harness.assertEqual("QUEST_TURNED_IN", turnInEvents[3].name)

    local consumed, consumeEvents = Simulation.Reduce(turnedIn, {
      type = "consumeItem",
      itemID = 7001,
      count = 1,
    })
    Harness.assertNil(consumed.bagItems[7001])
    Harness.assertEqual("BAG_UPDATE_DELAYED", consumeEvents[1].name)

    local levelled, levelEvents = Simulation.Reduce(consumed, {
      type = "levelUp",
      level = 20,
    })
    Harness.assertEqual(20, levelled.level)
    Harness.assertEqual("PLAYER_LEVEL_UP", levelEvents[1].name)

    local moved, moveEvents = Simulation.Reduce(levelled, {
      type = "move",
      position = { continent = 1, mapID = 102, x = 0.4, y = 0.7, zone = "Next" },
    })
    Harness.assertEqual(102, moved.position.mapID)
    Harness.assertEqual("Next", moved.position.zone)
    Harness.assertEqual("SIMULATION_PLAYER_MOVED", moveEvents[1].name)
    Harness.assertEqual("ZONE_CHANGED_NEW_AREA", moveEvents[2].name)

    local trained, trainEvents = Simulation.Reduce(moved, {
      type = "train",
      skillID = 185,
      value = 75,
      maxValue = 150,
      spellID = 9999,
      recipeID = 7001,
    })
    Harness.assertEqual(75, trained.skills[185].value)
    Harness.assertEqual(true, trained.knownSpells[9999])
    Harness.assertEqual(true, trained.knownRecipes[7001])
    Harness.assertEqual("SKILL_LINES_CHANGED", trainEvents[1].name)
    Harness.assertEqual("SPELLS_CHANGED", trainEvents[2].name)
    Harness.assertEqual("NEW_RECIPE_LEARNED", trainEvents[3].name)
    Harness.assertEqual(7001, trainEvents[3].args[1])

    local learned, flightEvents = Simulation.Reduce(trained, {
      type = "learnFlightPath",
      flightPathID = 15,
    })
    Harness.assertEqual(true, learned.knownFlightPaths[15])
    Harness.assertEqual("TAXI_NODE_STATUS_CHANGED", flightEvents[1].name)
    Harness.assertEqual(15, flightEvents[1].args[1])
    Harness.assertEqual("discovered", flightEvents[1].args[2])
    Harness.assertEqual(1, #flightEvents)

    local objectiveState = Simulation.Create({
      activeQuests = { [300] = true },
      questObjectives = {
        [300] = {
          [1] = { current = 1, required = 2, complete = false },
          [2] = { current = 0, required = 1, complete = false },
        },
      },
    })
    local progressed, objectiveEvents, objectiveDelta = Simulation.Reduce(
      objectiveState, {
        type = "completeQuestObjective",
        questID = 300,
        objectiveID = 1,
      })
    Harness.assertEqual(2, progressed.questObjectives[300][1].current)
    Harness.assertEqual(1, objectiveState.questObjectives[300][1].current)
    Harness.assertFalse(progressed.questReadyToTurnIn[300])
    Harness.assertEqual(true, objectiveDelta.invalidatedSources.questObjectives)
    Harness.assertTrue(objectiveDelta.objectives[300][1] ~= nil)
    Harness.assertEqual("QUEST_WATCH_UPDATE", objectiveEvents[1].name)
    Harness.assertEqual("QUEST_LOG_UPDATE", objectiveEvents[2].name)
    Harness.assertEqual(objectiveState.bagItems, progressed.bagItems,
      "unaffected state should be structurally shared")

    local questReady, _, readyDelta = Simulation.Reduce(progressed, {
      type = "completeQuestObjective",
      questID = 300,
      objectiveID = 2,
    })
    Harness.assertTrue(questReady.questReadyToTurnIn[300])
    Harness.assertTrue(readyDelta.invalidatedSources.availableQuests)

    -- Captured quest logs carry raw WoW rows (finished/numFulfilled), not
    -- simulated `complete` flags; finishing the last objective readies the quest.
    local rawObjectives = Simulation.Create({
      activeQuests = { [301] = true },
      questObjectives = {
        [301] = {
          [1] = { finished = true, numFulfilled = 5, numRequired = 5 },
          [2] = { numFulfilled = 0, numRequired = 1 },
        },
      },
    })
    local rawReady = Simulation.Reduce(rawObjectives, {
      type = "completeQuestObjective", questID = 301, objectiveID = 2,
    })
    Harness.assertTrue(rawReady.questReadyToTurnIn[301])

    local flightDeltaState, _, flightDelta = Simulation.Reduce(learned, {
      type = "learnFlightPath",
      flightPathID = 16,
    })
    Harness.assertEqual("discovered", flightDeltaState.flightPathStatuses[16])
    Harness.assertEqual("unknown", flightDelta.flightPaths[16].previous)
    Harness.assertEqual("discovered", flightDelta.flightPaths[16].current)
    Harness.assertEqual(true, flightDelta.invalidatedSources.transportCosts)

    local ok = pcall(Simulation.Reduce, learned, {
      type = "consumeItem",
      itemID = 12345,
      count = 1,
    })
    Harness.assertFalse(ok, "consuming unavailable projected inventory must fail")
  end)

  Harness.test("FakeWoW enforces quest log capacity and turn-ins free a slot", function()
    local activeQuests = {}
    for questID = 1, 40 do activeQuests[questID] = true end
    local client = fixtures.FakeWoWClient.new({ quests = activeQuests })
    local accepted, failure = pcall(client.AcceptQuest, client, 41)
    Harness.assertFalse(accepted)
    Harness.assertTrue(string.find(tostring(failure), "quest log is full", 1, true) ~= nil)

    client:TurnInQuest(1)
    client:AcceptQuest(41)
    Harness.assertTrue(client.quests[41])
    Harness.assertEqual(40, client.C_QuestLog.GetNumQuestLogEntries())
  end)

  Harness.test("remaining quest-log validation tracks held quest IDs", function()
    local activeQuests = {}
    for questID = 1, 40 do activeQuests[questID] = true end

    local overflowIndex, peak, issue = ToDo.ActionState.ValidateQuestLogCapacity(
      activeQuests, {
        { kind = "turnin", questID = 999 },
        { kind = "turnin", questID = 1, handInOnly = true },
        { kind = "availableQuest", questID = 41 },
      })
    Harness.assertEqual(3, overflowIndex,
      "a non-held or hand-in-only quest must not free a slot")
    Harness.assertEqual(41, peak)
    Harness.assertNil(issue)

    overflowIndex, peak, issue = ToDo.ActionState.ValidateQuestLogCapacity(
      activeQuests, {
        { kind = "turnin", questID = 1 },
        { kind = "availableQuest", questID = 41 },
      })
    Harness.assertNil(overflowIndex, "a held quest turn-in frees a slot")
    Harness.assertEqual(40, peak)
    Harness.assertNil(issue)

    overflowIndex = ToDo.ActionState.ValidateQuestLogCapacity(activeQuests, {
      { kind = "turnin", questID = 1 },
      { kind = "availableQuest", questID = 41 },
    })
    Harness.assertNil(overflowIndex, "a held quest frees exactly one slot")
  end)

  Harness.test("remaining quest-log validation reports duplicate pickups", function()
    local overflowIndex, peak, issue = ToDo.ActionState.ValidateQuestLogCapacity(
      { [100] = true }, {
        { kind = "availableQuest", questID = 101 },
        { kind = "availableQuest", questID = 101 },
      })
    Harness.assertNil(overflowIndex)
    Harness.assertEqual(2, peak, "duplicate pickups must not inflate occupancy")
    Harness.assertEqual("duplicatePickup", issue.code)
    Harness.assertEqual(2, issue.index)
    Harness.assertEqual(101, issue.questID)
    Harness.assertStringContains(issue.message, "already held")

    _, _, issue = ToDo.ActionState.ValidateQuestLogCapacity(
      { [100] = true }, { { kind = "availableQuest", questID = 100 } })
    Harness.assertEqual("duplicatePickup", issue.code)
    Harness.assertEqual(100, issue.questID)
  end)

  Harness.test("QuestAvailability evaluates Questie prerequisite and character fields", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function()
        return {
          100, 101, 102, 103, 104, 105, 106, 107, 108, 109,
          110, 111, 112, 114, 115, 116, 117,
        }
      end,
      GetQuest = function(_, questID)
        return ({
          [100] = { requiredLevel = 1, level = 5 },
          [101] = { requiredLevel = 1, level = 5, preQuestSingle = { 100 } },
          [102] = { requiredLevel = 1, level = 5, preQuestGroup = { 100, 101 } },
          [103] = { requiredLevel = 25, level = 25 },
          [104] = { requiredLevel = 1, level = 5, requiredFaction = "Horde" },
          [105] = { requiredLevel = 1, level = 5, requiredRaces = 4 },
          [106] = { requiredLevel = 1, level = 5, parentQuest = 100 },
          [107] = { requiredLevel = 1, level = 5, nextQuestInChain = 108 },
          [108] = { requiredLevel = 1, level = 5 },
          [109] = { requiredLevel = 1, level = 5, requiredSpell = 9999 },
          [110] = { requiredLevel = 1, level = 5, requiredClasses = 2 },
          [111] = { requiredLevel = 1, level = 5, requiredSkill = { 185, 100 } },
          [112] = { requiredLevel = 1, level = 5, requiredMaxLevel = 15 },
          [114] = { requiredLevel = 1, level = 5, availableUntilCompleted = 100 },
          [115] = { requiredLevel = 1, level = 5, availableStartingWith = 100 },
          [116] = { requiredLevel = 1, level = 5, disabledByQuest = 100 },
          [117] = { requiredLevel = 1, level = 5, exclusiveTo = { 100 } },
        })[questID]
      end,
    })
    local state = ToDo.ActionState.Create({
      level = 20,
      faction = "Alliance",
      raceMask = 2,
      classMask = 1,
    })
    local result = provider:Evaluate(state)
    Harness.assertTrue(result.available[100])
    Harness.assertFalse(result.available[101])
    Harness.assertFalse(result.available[102])
    Harness.assertFalse(result.available[103])
    Harness.assertFalse(result.available[104])
    Harness.assertFalse(result.available[105])
    Harness.assertFalse(result.available[106])
    Harness.assertTrue(result.available[107])
    Harness.assertTrue(result.available[108])
    Harness.assertFalse(result.available[109])
    Harness.assertFalse(result.available[110])
    Harness.assertFalse(result.available[111])
    Harness.assertFalse(result.available[112])
    Harness.assertTrue(result.available[114])
    Harness.assertFalse(result.available[115])
    Harness.assertTrue(result.available[116])
    Harness.assertTrue(result.available[117])

    state.completedQuests[100] = true
    state.activeQuests[100] = true
    result = provider:Evaluate(state)
    Harness.assertTrue(result.available[101])
    state.completedQuests[108] = true
    result = provider:Evaluate(state)
    Harness.assertFalse(result.available[107])
    state.completedQuests[108] = nil
    Harness.assertTrue(result.available[106])
    Harness.assertFalse(result.available[114])
    Harness.assertTrue(result.available[115])
    Harness.assertFalse(result.available[116])
    Harness.assertFalse(result.available[117])
    Harness.assertFalse(result.available[102])
    Harness.assertFalse(result.available[100])

    state.completedQuests[101] = true
    state.level = 25
    state.faction = "Horde"
    state.raceMask = 4
    state.classMask = 2
    state.professions.Cooking = {
      name = "Cooking", skillLine = 185, skill = 100, maxSkill = 150,
    }
    state.knownSpells[9999] = true
    result = provider:Evaluate(state)
    Harness.assertTrue(result.available[102])
    Harness.assertTrue(result.available[103])
    Harness.assertTrue(result.available[104])
    Harness.assertTrue(result.available[105])
    Harness.assertTrue(result.available[109])
    Harness.assertTrue(result.available[110])
    Harness.assertTrue(result.available[111])
    Harness.assertFalse(result.available[112])
  end)

  Harness.test("QuestAvailability can gate chain successors until a predecessor is complete", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 107, 108 } end,
      GetQuest = function(_, questID)
        return ({
          [107] = { requiredLevel = 1, nextQuestInChain = 108 },
          [108] = { requiredLevel = 1 },
        })[questID]
      end,
    }, { enforceQuestChainOrder = true })
    local state = ToDo.ActionState.Create({ level = 1 })
    local result = provider:Evaluate(state)
    Harness.assertTrue(result.available[107])
    Harness.assertFalse(result.available[108])
    Harness.assertEqual("pre_quest_chain", result.excluded[108])
    Harness.assertTrue(provider:EvaluatePotential(state).potential[108],
      "chain successors remain discoverable as future tasks")
    Harness.assertEqual(107, provider:StateInputIDs(108)[2],
      "incremental availability tracks predecessor completion")

    state.completedQuests[107] = true
    result = provider:Evaluate(state)
    Harness.assertTrue(result.available[108])
    state.completedQuests[107] = nil
    state.completedQuests[108] = true
    result = provider:Evaluate(state)
    Harness.assertFalse(result.available[107])
    Harness.assertEqual("later_quest_active_or_complete", result.excluded[107])
  end)

  Harness.test("QuestAvailability can ignore max-level metadata for the all-task route", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 107, 108 } end,
      GetQuest = function(_, questID)
        return ({
          [107] = {
            requiredLevel = 1,
            requiredMaxLevel = 1,
            nextQuestInChain = 108,
          },
          [108] = { requiredLevel = 1, requiredMaxLevel = 1 },
        })[questID]
      end,
    }, {
      enforceQuestChainOrder = true,
      ignoreRequiredMaxLevel = true,
    })
    local state = ToDo.ActionState.Create({ level = 20 })
    local result = provider:Evaluate(state)
    Harness.assertTrue(result.available[107])
    Harness.assertFalse(result.available[108])
    Harness.assertEqual("pre_quest_chain", result.excluded[108])

    state.completedQuests[107] = true
    result = provider:Evaluate(state)
    Harness.assertTrue(result.available[108])
  end)

  Harness.test("QuestAvailability retains future quests and filters only completion and identity", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 100, 101, 102, 103, 104, 105, 106, 107 } end,
      GetQuest = function(_, questID)
        return ({
          [100] = { requiredLevel = 1 },
          [101] = { requiredLevel = 60, preQuestSingle = { 999 } },
          [102] = { requiredFaction = "Horde" },
          [103] = { requiredClasses = 2 },
          [104] = { requiredRaces = 8 },
          [105] = { requiredSkill = { 185, 300 }, requiredSpell = 9999 },
          [106] = { requiredClasses = 2 },
        })[questID]
      end,
    }, {
      factionRaceMasks = { Alliance = 2, Horde = 4 },
    })
    local state = ToDo.ActionState.Create({
      level = 10,
      faction = "Alliance",
      raceMask = 2,
      classMask = 1,
      activeQuests = { [106] = true },
      completedQuests = { [100] = true },
    })

    local result = provider:EvaluatePotential(state)
    Harness.assertTrue(result.potential[101], "level and prerequisite gates may be met later")
    Harness.assertTrue(result.potential[105], "skill and spell gates may be met later")
    Harness.assertTrue(result.potential[106], "active quests remain visible")
    Harness.assertTrue(result.potential[107], "missing records are retained conservatively")
    Harness.assertFalse(result.potential[100])
    Harness.assertFalse(result.potential[102])
    Harness.assertFalse(result.potential[103])
    Harness.assertFalse(result.potential[104])
    Harness.assertEqual("completed", result.excluded[100])
    Harness.assertEqual("faction", result.excluded[102])
    Harness.assertEqual("class", result.excluded[103])
    Harness.assertEqual("race", result.excluded[104])
    Harness.assertTrue(result.missingRecords[107])
  end)

  Harness.test("QuestAvailability can evaluate a prefiltered quest ID list", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local reads = {}
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 201, 202, 203, 204 } end,
      GetQuest = function(_, questID)
        reads[questID] = (reads[questID] or 0) + 1
        return questID == 201 and { requiredLevel = 1 }
          or questID == 202 and { requiredLevel = 60 }
      end,
    })
    local state = ToDo.ActionState.Create({ level = 10 })

    local result = provider:EvaluateQuestIDs(state, { 202, 201, 203, 202 })

    Harness.assertEqual(1, #result.questIDs)
    Harness.assertEqual(201, result.questIDs[1])
    Harness.assertTrue(result.available[201])
    Harness.assertFalse(result.available[202])
    Harness.assertFalse(result.available[203])
    Harness.assertTrue(result.missingRecords[203])
    Harness.assertNil(result.available[204])
    Harness.assertEqual(1, reads[201])
    Harness.assertEqual(1, reads[202])
    Harness.assertEqual(1, reads[203])
    Harness.assertNil(reads[204])
  end)

  Harness.test("QuestAvailability matches Questie master-data adapter fields", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local rows = {
      [201] = {
        "Root",
        { {}, {}, {} },
        {},
        1,
        5,
        0,
        0,
        {},
        {},
        {},
        0,
        {},
        {},
        {},
        {},
        {},
        1,
        {},
        {},
        {},
        {},
        0,
        0,
        0,
        0,
        {},
        0,
        {},
        {},
        0,
        0,
        0,
        0,
        0,
        {},
        0,
      },
      [202] = {
        "Follow-up",
        { {}, {}, {} },
        {},
        1,
        5,
        0,
        0,
        {},
        {},
        {},
        0,
        {},
        { 201 },
        {},
        {},
        {},
        1,
        {},
        {},
        {},
        {},
        0,
        0,
        0,
        0,
        {},
        0,
        {},
        {},
        0,
        0,
        0,
        0,
        0,
        {},
        0,
      },
    }
    local libQuestieDB = {
      Quest = {
        GetAllIds = function() return { 201, 202 } end,
        GetAll = function(questID, fields)
          local row = rows[questID]
          local values = {}
          for index, fieldName in ipairs(fields) do
            local fieldIndex = ({
              name = 1,
              requiredLevel = 4,
              questLevel = 5,
              requiredRaces = 6,
              requiredClasses = 7,
              preQuestGroup = 12,
              preQuestSingle = 13,
              exclusiveTo = 16,
              nextQuestInChain = 22,
              parentQuest = 25,
              requiredMaxLevel = 32,
              availableUntilCompleted = 33,
              availableStartingWith = 34,
              requiredSpell = 30,
              disabledByQuest = 36,
            })[fieldName]
            values[index] = row[fieldIndex]
          end
          return values
        end,
      },
    }
    local adapter = ToDo.QuestAvailability.FromQuestie(nil, libQuestieDB)
    local result = adapter:Evaluate(ToDo.ActionState.Create({ level = 10 }))
    Harness.assertEqual(1, #result.questIDs)
    Harness.assertTrue(result.available[201])
    Harness.assertFalse(result.available[202])
    local withPrereq = ToDo.ActionState.Create({
      level = 10,
      completedQuests = { [201] = true },
    })
    result = adapter:Evaluate(withPrereq)
    Harness.assertEqual(1, #result.questIDs)
    Harness.assertTrue(result.available[202])

    ToDo.Ports.Set("questie", {
      ImportModule = function(_, name)
        if name == "QuestieDB" then return {} end
      end,
    })
    ToDo.Ports.Set("questieDB", libQuestieDB)
    local portAdapter = ToDo.QuestAvailability.FromPorts()
    result = portAdapter:Evaluate(ToDo.ActionState.Create({ level = 10 }))
    Harness.assertEqual(1, #result.questIDs)
    Harness.assertTrue(result.available[201])

    local initialState = ToDo.ActionState.Create({ level = 10 })
    local parity = portAdapter:Compare(initialState, { [201] = true })
    Harness.assertTrue(parity.inParity)
    Harness.assertEqual(1, #parity.matched)
    Harness.assertEqual(0, #parity.onlyProjected)
    Harness.assertEqual(0, #parity.onlyLive)
    parity = portAdapter:Compare(initialState, { [201] = true, [999] = true })
    Harness.assertFalse(parity.inParity)
    Harness.assertEqual(999, parity.onlyLive[1])
  end)

  Harness.test("RouteSimulation recollects and reorders after every projected action", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 301, 302, 303 } end,
      GetQuest = function(_, questID)
        return ({
          [301] = { name = "Intro", requiredLevel = 1, level = 1, point = { c = 0, x = 100, y = 0 } },
          [302] = { name = "Chain", requiredLevel = 1, level = 1, preQuestSingle = { 301 }, point = { c = 0, x = 200, y = 0 } },
          [303] = { name = "Level gate", requiredLevel = 25, level = 25, point = { c = 0, x = 300, y = 0 } },
        })[questID]
      end,
    })
    local routePlanner = {
      Distance = function(from, to)
        return math.abs(from.x - to.x) + math.abs(from.y - to.y)
      end,
    }
    local routeReplans, mapWiseCalculations = 0, 0
    local client = fixtures.FakeWoWClient.new()
    local function collectTasks(state, availability)
      local stops = {}
      for _, questID in ipairs(availability.questIDs) do
        local quest = provider:GetQuest(questID)
        stops[#stops + 1] = {
          kind = "availableQuest",
          questID = questID,
          questTitle = quest.name,
          points = { quest.point },
        }
      end
      return stops
    end
    local function optimize(stops, state)
      routeReplans = routeReplans + 1
      local copy = {}
      for _, stop in ipairs(stops) do
        copy[#copy + 1] = {
          kind = stop.kind,
          questID = stop.questID,
          questTitle = stop.questTitle,
          points = stop.points,
        }
      end
      table.sort(copy, function(left, right)
        local function cost(stop)
          local point = stop.points[1]
          return math.abs(point.x - state.position.x)
            + math.abs(point.y - state.position.y)
        end
        local leftCost, rightCost = cost(left), cost(right)
        if leftCost ~= rightCost then return leftCost < rightCost end
        return left.questID < right.questID
      end)
      return copy
    end
    local initialState = ToDo.ActionState.Create({
      level = 20,
      position = { continent = 0, mapID = 1, x = 0, y = 0, zone = "Start" },
    })
    local trace = ToDo.RouteSimulation.Run(initialState, {
      { type = "acceptQuest", questID = 301 },
      { type = "turnInQuest", questID = 301 },
      { type = "levelUp", level = 25 },
      { type = "move", position = { continent = 0, mapID = 1, x = 200, y = 0, zone = "Start" } },
      { type = "train", skillID = 185, value = 150, maxValue = 225 },
      { type = "learnFlightPath", flightPathID = 11 },
    }, provider, {
      events = client,
      collectTasks = collectTasks,
      optimize = optimize,
      beforeReplan = function()
        mapWiseCalculations = mapWiseCalculations + 1
      end,
    })

    Harness.assertEqual(7, #trace)
    Harness.assertEqual(1, #trace[1].route)
    Harness.assertEqual(301, trace[1].route[1].questID)
    Harness.assertEqual(0, #trace[2].route)
    Harness.assertEqual(1, #trace[3].route)
    Harness.assertEqual(302, trace[3].route[1].questID)
    Harness.assertEqual(2, #trace[4].route)
    Harness.assertEqual("QUEST_ACCEPTED", client.eventHistory[1].event)
    Harness.assertEqual(7, mapWiseCalculations)
    Harness.assertEqual(7, routeReplans)
    Harness.assertEqual(20, initialState.level)
    Harness.assertNil(initialState.completedQuests[301])
    Harness.assertEqual(0, initialState.position.x)

    local acceptedUnavailable = pcall(ToDo.RouteSimulation.Run, initialState, {
      { type = "acceptQuest", questID = 302 },
    }, provider, {
      events = client,
      collectTasks = collectTasks,
      optimize = optimize,
    })
    Harness.assertFalse(acceptedUnavailable,
      "simulation must reject quest acceptance before prerequisites are completed")
    Harness.assertNil(initialState.activeQuests[302])
  end)

  Harness.test("RouteSimulation discovers chain quests after a simulated hand-in", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 301, 302 } end,
      GetQuest = function(_, questID)
        return ({
          [301] = { requiredLevel = 1, level = 1 },
          [302] = { requiredLevel = 1, level = 1, preQuestSingle = { 301 } },
        })[questID]
      end,
    })
    local collectCount, optimizeCount = 0, 0
    local updateAvailabilityCount, updateTasksCount, updateRouteCount = 0, 0, 0
    local function collectTasks(_, availability)
      collectCount = collectCount + 1
      local stops = {}
      for _, questID in ipairs(availability.questIDs) do
        stops[#stops + 1] = { kind = "availableQuest", questID = questID }
      end
      return stops
    end
    local function optimize(stops)
      optimizeCount = optimizeCount + 1
      local route = {}
      for _, stop in ipairs(stops) do route[#route + 1] = stop end
      return route
    end

    local trace = ToDo.RouteSimulation.Run({}, {
      { type = "acceptQuest", questID = 301 },
      { type = "turnInQuest", questID = 301 },
    }, provider, {
      collectTasks = collectTasks,
      optimize = optimize,
      updateAvailability = function(_, previous)
        updateAvailabilityCount = updateAvailabilityCount + 1
        return previous
      end,
      updateTasks = function(_, _, previousStops)
        updateTasksCount = updateTasksCount + 1
        return previousStops
      end,
      updateRoute = function(_, _, _, previousRoute)
        updateRouteCount = updateRouteCount + 1
        return previousRoute
      end,
    })

    Harness.assertTrue(trace[3].availability.available[302])
    Harness.assertEqual(1, #trace[3].stops)
    Harness.assertEqual(302, trace[3].stops[1].questID)
    Harness.assertEqual(302, trace[3].route[1].questID)
    Harness.assertEqual(2, collectCount)
    Harness.assertEqual(2, optimizeCount)
    Harness.assertEqual(1, updateAvailabilityCount)
    Harness.assertEqual(1, updateTasksCount)
    Harness.assertEqual(1, updateRouteCount)
  end)

  Harness.test("RouteSimulation passes scoped changes to incremental updates", function()
    Harness.assertTrue(simulationLoaded, simulationLoadError)
    local evaluateCount, collectCount, updateCount, routeUpdateCount = 0, 0, 0, 0
    local provider = {
      Evaluate = function()
        evaluateCount = evaluateCount + 1
        return { available = {}, questIDs = {} }
      end,
    }
    local initialStops = { { id = "initial" } }
    local initialRoute = { { id = "initial" } }
    local trace = ToDo.RouteSimulation.Run({
      activeQuests = { [401] = true },
      questObjectives = {
        [401] = { [1] = { current = 0, required = 1, complete = false } },
      },
    }, {
      { type = "completeQuestObjective", questID = 401, objectiveID = 1 },
      { type = "learnFlightPath", flightPathID = 81 },
    }, provider, {
      collectTasks = function()
        collectCount = collectCount + 1
        return initialStops
      end,
      optimize = function()
        return initialRoute
      end,
      updateAvailability = function(_, previous, delta)
        updateCount = updateCount + 1
        Harness.assertNotNil(delta)
        return previous
      end,
      updateTasks = function(_, _, previousStops, delta)
        Harness.assertTrue(next(delta.invalidatedSources) ~= nil)
        return previousStops
      end,
      updateRoute = function(_, _, _, previousRoute, delta)
        routeUpdateCount = routeUpdateCount + 1
        Harness.assertTrue(next(delta.invalidatedSources) ~= nil)
        return previousRoute
      end,
    })

    Harness.assertEqual(3, #trace)
    Harness.assertEqual(1, evaluateCount,
      "incremental actions should not trigger a full availability scan")
    Harness.assertEqual(1, collectCount,
      "incremental actions should not recollect every task")
    Harness.assertEqual(2, updateCount)
    Harness.assertEqual(2, routeUpdateCount)
    Harness.assertEqual("completeQuestObjective", trace[2].delta.actionType)
    Harness.assertEqual("learnFlightPath", trace[3].delta.actionType)
  end)
end
