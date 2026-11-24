-- Fast quest-scoped regressions: seed a saved state, run the build's own
-- quest pickup + future-stage collection for only the listed quest IDs, and
-- assert on the resulting tasks. One shared runtime pays the QuestieDB and
-- MapWise load once; each case then takes well under a second.
--
-- Run only these cases: lua tests\run_quest_tasks.lua [questID ...]
return function(Harness, options)
  options = options or {}
  local service = dofile(ADDON_DIR .. "\\offline\\planner_service.lua")
  local states = service.LoadNamedStates()
  local runtime = options.runtime

  local function sharedRuntime()
    runtime = runtime or service.NewRuntime()
    return runtime
  end

  local function collect(stateName, questIDs)
    local state = states[stateName]
    Harness.assertNotNil(state, "missing named state " .. tostring(stateName))
    return sharedRuntime():get_quest_tasks(state, questIDs), state
  end

  local function questTasks(result, questID)
    local tasks = { objectives = {} }
    for _, stop in ipairs(result.stops) do
      if tonumber(stop.questID) == questID then
        if stop.kind == "availableQuest" then
          Harness.assertNil(tasks.pickup, "duplicate pickup for quest " .. questID)
          tasks.pickup = stop
        elseif stop.kind == "objective" then
          tasks.objectives[#tasks.objectives + 1] = stop
        elseif stop.kind == "turnin" then
          Harness.assertNil(tasks.turnIn, "duplicate turn-in for quest " .. questID)
          tasks.turnIn = stop
        end
      end
    end
    for _, row in ipairs(result.unmapped) do
      local task = type(row) == "table" and row.task
      if type(task) == "table"
        and tonumber(task.plannedForAvailableQuestID or task.questID) == questID then
        tasks.unmapped = row
      end
    end
    return tasks
  end

  local function contains(values, wanted)
    for _, value in ipairs(values or {}) do
      if value == wanted then return true end
    end
    return false
  end

  -- A book hand-in quest is never accepted: the book is collected (before
  -- the quest exists) and handed in, and the quest never takes a log slot.
  local function assertBookHandIn(result, questID, expected)
    local tasks = questTasks(result, questID)
    local label = "quest " .. questID
    Harness.assertNil(tasks.pickup, label .. " must not ask for a quest pickup")
    Harness.assertNil(tasks.unmapped, label .. " should be routeable")
    Harness.assertEqual(1, #tasks.objectives, label .. " book objective")
    local book = tasks.objectives[1]
    Harness.assertTrue(book.preQuestCollectible, label .. " book is precollectable")
    Harness.assertEqual(expected.itemID, book.objectiveItemID)
    if expected.bookAt then
      Harness.assertEqual(expected.bookAt, book.points[1].targetName)
    end
    Harness.assertEqual("farming", book.points[1].itemSourceCategory,
      label .. " book must be looted, not bought")
    local turnIn = tasks.turnIn
    Harness.assertNotNil(turnIn, label .. " hand-in")
    Harness.assertTrue(turnIn.handInOnly, label .. " hand-in is hand-in-only")
    Harness.assertNil(turnIn.futureUntilAccepted)
    Harness.assertEqual("Hand in quest (no pickup needed)", turnIn.objectiveText)
    Harness.assertTrue(contains(turnIn.requiredStopKeys, book.routeKey),
      label .. " hand-in waits for the book")
    Harness.assertFalse(contains(turnIn.requiredStopKeys,
      "quest-accept:" .. questID), label .. " hand-in must not wait for a pickup")
    if expected.handInAt then
      Harness.assertEqual(expected.handInAt, turnIn.points[1].targetName)
    end
    return book, turnIn
  end

  -- Replays book then hand-in through the planner's simulator, and checks
  -- the hand-in cannot happen before the book is in bags.
  local function assertBookReplay(questID, book, turnIn)
    local addon = sharedRuntime()._runtime.Addon()
    local simulator = addon.TaskActionSimulator
    local state = sharedRuntime()._runtime.GetState()
    local strict = { strictAvailability = true }
    local early = simulator.Apply(state, turnIn, nil, strict)
    Harness.assertNil(early, "hand-in must not succeed without the book")
    local withBook, _, bookError = simulator.Apply(state, book, nil, strict)
    Harness.assertNotNil(withBook, bookError)
    Harness.assertFalse(withBook.activeQuests[questID] ~= nil,
      "collecting the book must not accept the quest")
    local done, _, turnInError = simulator.Apply(withBook, turnIn, nil, strict)
    Harness.assertNotNil(done, turnInError)
    Harness.assertTrue(done.completedQuests[questID] == true)
    Harness.assertNil(done.activeQuests[questID])
    Harness.assertEqual(0, tonumber(done.bagItems[book.objectiveItemID]) or 0)
  end

  local cases = {
    {
      -- User-reported: Garion only offers The Dalaran Digest with the book in
      -- bags; it cannot be accepted beforehand.
      name = "library book 78127 is collected and handed in without a pickup",
      state = "should_be_book_quest_first",
      questIDs = { 78127 },
      run = function(result)
        local book, turnIn = assertBookHandIn(result, 78127, {
          itemID = 209844, bookAt = "Dalaran Digest", handInAt = "Garion Wendell",
        })
        assertBookReplay(78127, book, turnIn)
      end,
    },
    {
      name = "library books 79951 and 79953 are looted, not bought, and need no pickup",
      state = "should_not_plan_to_buy_unique_item_objectives_in_AH_and_book_is_not_quest_start",
      questIDs = { 79951, 79953 },
      run = function(result)
        local book = assertBookHandIn(result, 79953,
          { itemID = 215824, handInAt = "Garion Wendell" })
        Harness.assertEqual("1435", tostring(book.points[1].zone))
        Harness.assertTrue(math.abs(book.points[1].mx - 0.614) < 0.0001)
        Harness.assertTrue(math.abs(book.points[1].my - 0.224) < 0.0001)
        -- 79951's book is already in bags: the whole quest keeps its collect
        -- step, which the held book satisfies, so losing the book restores it.
        local ready = questTasks(result, 79951)
        Harness.assertNil(ready.pickup)
        Harness.assertEqual(1, #ready.objectives)
        Harness.assertTrue(ready.objectives[1].heldItemCompletes)
        Harness.assertTrue(ready.turnIn.handInOnly)
        Harness.assertEqual(ready.objectives[1].routeKey,
          (ready.turnIn.requiredStopKeys or {})[1])
        Harness.assertEqual("Garion Wendell", ready.turnIn.points[1].targetName)
      end,
    },
    {
      -- Every book hand-in QuestieDB shape: OneForAll-catalogued books at
      -- Garion and at NPC 5497, plus uncatalogued librarian quest 81951.
      name = "every book hand-in quest omits its pickup",
      state = "lvl1human",
      questIDs = {
        78124, 78127, 78142, 78143, 78145, 78146, 78147, 78148, 78149,
        79091, 79092, 79093, 79094, 79095, 79096, 79097, 79535,
        79947, 79948, 79949, 79950, 79951, 79952, 79953,
        81947, 81949, 81951, 81952, 81953, 81954, 81955, 81956,
        84395, 84396, 84397, 84398, 84399, 84400, 84401, 84402,
      },
      run = function(result)
        Harness.assertEqual(0, #result.unavailableQuestIDs,
          "unavailable: " .. table.concat(result.unavailableQuestIDs, ","))
        for _, questID in ipairs({
          78124, 78127, 78142, 78143, 78145, 78146, 78147, 78148, 78149,
          79091, 79092, 79093, 79094, 79095, 79096, 79097, 79535,
          79947, 79948, 79949, 79950, 79951, 79952, 79953,
          81947, 81949, 81951, 81952, 81953, 81954, 81955, 81956,
          84395, 84396, 84397, 84398, 84399, 84400, 84401, 84402,
        }) do
          local quest = sharedRuntime()._runtime.Addon().QuestieData.Database()
            .GetQuest(questID)
          local objective = quest.ObjectiveData[1]
          assertBookHandIn(result, questID, { itemID = objective.Id })
        end
      end,
    },
    {
      -- Same giver/finisher but an ordinary quest: accept and hand in
      -- together once the pearls are collected.
      name = "same-giver quest 705 keeps its pickup paired with the hand-in",
      state = "should_be_book_quest_first",
      questIDs = { 705 },
      run = function(result)
        local tasks = questTasks(result, 705)
        Harness.assertNotNil(tasks.pickup)
        Harness.assertNil(tasks.pickup.bookHandIn)
        Harness.assertEqual("quest-turnin:705", tasks.pickup.pairedTurnInKey)
        Harness.assertNotNil(tasks.turnIn)
        Harness.assertNil(tasks.turnIn.handInOnly)
        Harness.assertTrue(contains(tasks.turnIn.requiredStopKeys, "quest-accept:705"))
      end,
    },
    {
      -- User-reported: Greater Friend of the Library (79536) and its siblings
      -- have no objectives; they complete from handing in other books and
      -- cannot be accepted, so neither a pickup nor a hand-in is planned.
      name = "objective-less library milestone quests are never planned",
      state = "lvl48",
      questIDs = { 78150, 79536, 82208, 97286 },
      run = function(result)
        for _, questID in ipairs({ 78150, 79536, 82208, 97286 }) do
          local tasks = questTasks(result, questID)
          Harness.assertNil(tasks.pickup, "quest " .. questID .. " must not ask for a pickup")
          Harness.assertNil(tasks.turnIn, "quest " .. questID .. " must not plan a hand-in")
          Harness.assertEqual(0, #tasks.objectives)
        end
        Harness.assertTrue(contains(result.unavailableQuestIDs, 79536))
      end,
    },
    {
      -- 249 has the book quest's starter shape (object + finisher NPC, one
      -- item objective) but no book evidence, so it stays an ordinary quest.
      name = "book-shaped quest without book evidence is not a book hand-in",
      state = "lvl1human",
      questIDs = { 78127 },
      run = function()
        local addon = sharedRuntime()._runtime.Addon()
        Harness.assertFalse(addon.BookSources.IsBookHandInQuest(249))
        Harness.assertTrue(addon.BookSources.IsBookHandInQuest(78127))
        Harness.assertTrue(addon.BookSources.IsBookHandInQuest(84395))
        Harness.assertTrue(addon.BookSources.IsBookHandInQuest(81951))
      end,
    },
  }

  cases[#cases + 1] = {
    -- The Great Silver Deceiver (2762): QuestieDB's only Truesilver Bar
    -- sources are Solid Chests, which drop it only by chance.
    name = "item objectives never use random-loot chests but keep quest chests",
    state = "lvl1human",
    questIDs = { 2762 },
    run = function()
      local addon = sharedRuntime()._runtime.Addon()
      local function candidates(itemID, categories)
        local sources = addon.QuestieSources.ItemObjectiveSources(
          addon.Ports.Get("wow"), itemID, nil, categories)
        return addon.QuestObjectiveRules.ItemSourceCandidates(sources, categories)
      end
      Harness.assertEqual(0, #candidates(6037, { "farming" }),
        "Truesilver Bar must not be farmed from Solid Chests")
      local journal = candidates(7908, { "farming" })
      Harness.assertTrue(#journal > 0)
      Harness.assertEqual("Duskwood Chest", journal[1].targetName,
        "quest-specific chests stay available")
    end,
  }

  cases[#cases + 1] = {
    -- The Great Silver Deceiver (2762): Truesilver Bar has no reliable drop,
    -- so it is smelted. The chain only exists once the character knows the
    -- recipe; gathering ore and the Forge visit are optional planner steps.
    name = "Truesilver Bar objective is smelted only with a learned recipe",
    state = "lvl48",
    questIDs = { 2762 },
    run = function()
      local rt = sharedRuntime()
      local addon = rt._runtime.Addon()
      local function collectActive(learned, oreHeld)
        local state = assert(addon.FakeWoWState.Decode(states.lvl48))
        state.quests[2762] = { active = true }
        state.questObjectives[2762] = {
          { index = 1, type = "item", text = "Mithril Bar: 1/1",
            numRequired = 1, numFulfilled = 1, finished = true },
          { index = 2, type = "item", text = "Truesilver Bar: 0/1",
            numRequired = 1, numFulfilled = 0, finished = false },
        }
        state.bags[6037] = nil
        state.bags[7911] = oreHeld
        state.recipeCatalog = { [10098] = {
          name = "Smelt Truesilver", professionID = 186, professionName = "Mining",
          outputItemID = 6037, outputQuantity = 1,
          reagents = { { itemID = 7911, count = 1 } }, tools = { "Forge" },
        } }
        state.knownRecipes = learned and { [10098] = true } or {}
        state.professions = { [186] = { name = "Mining", skill = 230, maxSkill = 300 } }
        rt:_seed(assert(addon.FakeWoWState.Encode(state)))
        local stops = assert(addon.QuestObjectiveProgress.CollectStops(
          addon.Ports.Get("mapwise"), { 2762 }, {}, function() end))
        local byKind = {}
        for _, stop in ipairs(stops) do
          if tonumber(stop.questID) == 2762 then
            Harness.assertNil(byKind[stop.kind], "duplicate " .. stop.kind)
            byKind[stop.kind] = stop
          end
        end
        return byKind, stops
      end
      local function assertNoChest(stop)
        for _, point in ipairs(stop.points or {}) do
          Harness.assertFalse(addon.QuestieSources.IsRandomLootChestName(
            point.targetName or point.name), "objective routed to a random-loot chest")
        end
      end

      local unlearned = collectActive(false)
      Harness.assertNotNil(unlearned.objective)
      Harness.assertNil(unlearned.craft, "an unlearned recipe must not be offered")
      Harness.assertNil(unlearned.craftReagent)
      assertNoChest(unlearned.objective)

      local learned, stops = collectActive(true)
      local objective, reagent, craft =
        learned.objective, learned.craftReagent, learned.craft
      Harness.assertTrue(objective.requiresHeldItem, "objective waits for the bar")
      Harness.assertTrue(objective.noLocation)
      assertNoChest(objective)
      Harness.assertEqual(7911, reagent.objectiveItemID)
      Harness.assertEqual("Gather Truesilver Ore x1 for Smelt Truesilver",
        reagent.objectiveText)
      Harness.assertTrue(reagent.goalOptional)
      Harness.assertTrue(#reagent.points > 0, "ore has drop or node locations")
      Harness.assertEqual(objective.routeKey, reagent.craftObjectiveKey)
      Harness.assertTrue(craft.goalOptional)
      Harness.assertEqual("Forge", craft.points[1].targetName)
      Harness.assertEqual(6037, craft.craftOutputItemID)

      -- Replay the collected chain: the bar exists only after ore is
      -- gathered and smelted, and then the quest objective completes.
      local simulator = addon.TaskActionSimulator
      local catalog = simulator.BuildObjectiveCatalog(stops)
      local state = addon.ActionState.Create({
        level = 48, simulationReady = true, activeQuests = { [2762] = true },
      })
      Harness.assertNil((simulator.Apply(state, objective, catalog)))
      Harness.assertNil((simulator.Apply(state, craft, catalog)))
      local gathered = assert(simulator.Apply(state, reagent, catalog))
      Harness.assertEqual(1, gathered.bagItems[7911])
      local smelted = assert(simulator.Apply(gathered, craft, catalog))
      Harness.assertNil(smelted.bagItems[7911])
      Harness.assertEqual(1, smelted.bagItems[6037])
      Harness.assertNotNil((simulator.Apply(smelted, objective, catalog)))

      local withOre = collectActive(true, 1)
      Harness.assertNil(withOre.craftReagent, "held ore needs no gathering step")
      Harness.assertNotNil(withOre.craft)
    end,
  }

  cases[#cases + 1] = {
    -- Unnerving Silence (94484) and A Sacrifice in Vain (94493) exclude each
    -- other, so planning both is impossible. One is kept (nearest until the
    -- character chooses), and the kept pickup offers the other as a switch.
    name = "mutually exclusive quests plan only the chosen one",
    state = "lvl48",
    questIDs = { 94484, 94493 },
    run = function(result)
      local addon = sharedRuntime()._runtime.Addon()
      local function kept(collected)
        local first, second = questTasks(collected, 94484), questTasks(collected, 94493)
        Harness.assertTrue((first.pickup == nil) ~= (second.pickup == nil),
          "exactly one exclusive quest is planned")
        local keptID = first.pickup and 94484 or 94493
        local droppedID = keptID == 94484 and 94493 or 94484
        for _, stop in ipairs(collected.stops) do
          Harness.assertTrue(tonumber(stop.questID) ~= droppedID,
            "no tasks for the unchosen quest " .. droppedID)
        end
        local pickup = (first.pickup or second.pickup)
        Harness.assertEqual(1, #pickup.exclusiveAlternatives)
        Harness.assertEqual(droppedID, pickup.exclusiveAlternatives[1].questID)
        return keptID, droppedID, pickup
      end
      local autoID, otherID, autoPickup = kept(result)
      Harness.assertTrue(autoPickup.exclusiveAutoPicked)
      Harness.assertStringContains(tostring(result.warnings.availableQuests),
        "mutually exclusive")

      Harness.assertTrue(addon.AvailableQuest.ChooseExclusiveQuest(otherID))
      local chosenID, _, chosenPickup = kept(assert(
        addon.AvailableQuest.CollectQuestTasks({ 94484, 94493 })))
      Harness.assertEqual(otherID, chosenID, "the saved choice wins")
      Harness.assertNil(chosenPickup.exclusiveAutoPicked)

      Harness.assertTrue(addon.AvailableQuest.ChooseExclusiveQuest(autoID))
      Harness.assertEqual(autoID, (kept(assert(
        addon.AvailableQuest.CollectQuestTasks({ 94484, 94493 })))),
        "the latest choice wins")
    end,
  }

  cases[#cases + 1] = {
    -- Ira's Dagger (96137) lists Bath'rah (Alterac Mountains) as an NPC
    -- starter beside its start item, which drops from Duskwood's Lost
    -- Stalkers. Questie draws the item droppers first and they fill its icon
    -- budget, so in game the quest is picked up from the item, never Bath'rah.
    name = "a dropped start item takes precedence over extra NPC starters",
    state = "lvl48",
    questIDs = { 96137 },
    run = function(result)
      local pickup = questTasks(result, 96137).pickup
      Harness.assertNotNil(pickup, "quest 96137 needs a pickup")
      Harness.assertTrue(#pickup.points > 0)
      for _, point in ipairs(pickup.points) do
        Harness.assertEqual("Lost Stalker", point.targetName,
          "the pickup is the dropped Ira's Dagger, not an NPC starter")
      end
      local addon = sharedRuntime()._runtime.Addon()
      for _, questID in ipairs({ 96137, 79362 }) do
        local points = addon.QuestieSources.QuestStarterPoints(addon.Ports.Get("wow"), questID)
        Harness.assertTrue(#points > 0)
        for _, point in ipairs(points) do
          Harness.assertTrue(point.targetName ~= "Bath'rah the Windwatcher",
            "quest " .. questID .. " must not start at Bath'rah")
        end
      end
    end,
  }
  cases[#cases + 1] = {
    -- The Ataeric book lies in The Sepulcher; the level-20 quest is guarded
    -- by Karos Razok (level 55 elite) 101 yd away, so the object place takes
    -- that danger level for the whole quest's planning window and time cost.
    name = "an object place takes the strongest hostile NPC level in the danger radius",
    state = "lvl48",
    questIDs = { 79096 },
    run = function(result)
      local tasks = questTasks(result, 79096)
      local objective, turnIn = tasks.objectives[1], tasks.turnIn
      Harness.assertNotNil(objective, "quest 79096 needs its book objective")
      Harness.assertNotNil(turnIn, "quest 79096 needs its hand-in")
      Harness.assertEqual(20, objective.questLevel, "the XP quest level is unchanged")
      Harness.assertEqual(55, objective.dangerLevel)
      Harness.assertEqual("Karos Razok", objective.dangerSource.name)
      Harness.assertNil(turnIn.dangerLevel, "an NPC hand-in is not an object place")
      Harness.assertEqual(55, turnIn.questDangerLevel,
        "every stage of the quest plans at its danger level")

      local addon = sharedRuntime()._runtime.Addon()
      local stops = { objective, turnIn }
      local function kept(horizon)
        local filtered = addon.GoalPlanner.FilterStopsByPlanningHorizon(
          stops, { planningHorizonLevels = horizon }, 48)
        return #filtered
      end
      Harness.assertEqual(0, kept(6), "level 55 is beyond a 48+6 planning window")
      Harness.assertEqual(2, kept(7))

      local projection = addon.QuestXPProjection
      Harness.assertEqual(60 * (2 ^ 7 - 1),
        projection.EstimateStopTaskSeconds(objective, 48)
          - projection.EstimateStopTaskSeconds(objective, 55),
        "seven levels under the guard adds a level-scaled fight")

      for radius, level in pairs({ [45] = 30, [70] = 40 }) do
        addon.RouteInputs.ApplyDangerLevels(stops, "Alliance", radius)
        Harness.assertEqual(level, objective.dangerLevel,
          "danger level within " .. radius .. " yd")
      end
      addon.RouteInputs.ApplyDangerLevels(stops, "Alliance", 0)
      Harness.assertNil(objective.dangerLevel, "a 0 yd radius turns danger off")
      Harness.assertNil(turnIn.questDangerLevel)
    end,
  }

  local selected = options.questIDs
  local registered = {}
  for _, case in ipairs(cases) do
    local include = type(selected) ~= "table" or next(selected) == nil
    for _, questID in ipairs(case.questIDs) do
      if type(selected) == "table" and selected[questID] then include = true end
    end
    if include then registered[#registered + 1] = case end
  end
  local remaining = #registered
  for _, case in ipairs(registered) do
    Harness.test("Real quest data: Quest tasks: " .. case.name, function()
      local ok, err = pcall(function()
        case.run(collect(case.state, case.questIDs))
      end)
      remaining = remaining - 1
      -- The runtime holds QuestieDB and MapWise; free it for later suites.
      if remaining == 0 then
        runtime = nil
        collectgarbage("collect")
      end
      if not ok then error(err, 0) end
    end)
  end
end
