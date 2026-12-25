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

  local cases = {
    {
      name = "bookgiver quest pickup and hand-in use the shared NPC giver",
      state = "lvl1human",
      questIDs = { 78127 },
      run = function(result)
        local tasks = questTasks(result, 78127)
        local pickup = tasks.pickup
        Harness.assertNotNil(pickup, "quest 78127 has an ordinary quest pickup")
        Harness.assertTrue(#pickup.points > 0)
        local firstPoint = pickup.points[1].point or pickup.points[1]
        Harness.assertEqual("npc", firstPoint.locationEntityType)
        Harness.assertEqual("Garion Wendell", firstPoint.targetName)
        Harness.assertNil(pickup.handInOnly)
        local turnIn = tasks.turnIn
        Harness.assertNotNil(turnIn, "quest 78127 has its ordinary hand-in")
        local sameLocation = false
        for _, pickupPoint in ipairs(pickup.points) do
          pickupPoint = pickupPoint.point or pickupPoint
          for _, turnInPoint in ipairs(turnIn.points) do
            turnInPoint = turnInPoint.point or turnInPoint
            if pickupPoint.c == turnInPoint.c and pickupPoint.x == turnInPoint.x
              and pickupPoint.y == turnInPoint.y then
              sameLocation = true
              break
            end
          end
          if sameLocation then break end
        end
        Harness.assertTrue(sameLocation, "quest pickup shares its hand-in location")
        local addon = sharedRuntime()._runtime.Addon()
        local points = addon.QuestieSources.QuestStarterPoints(
          addon.Ports.Get("wow"), 78127)
        Harness.assertTrue(#points > 0)
        for _, point in ipairs(points) do
          Harness.assertEqual("npc", point.locationEntityType)
          Harness.assertEqual(211033, point.recordID)
        end
      end,
    },
    {
      name = "Auction House fallback routes an item without overriding its object starter",
      state = "lvl1human",
      questIDs = { 79953 },
      run = function(result)
        local tasks = questTasks(result, 79953)
        Harness.assertNotNil(tasks.pickup)
        local firstPoint = tasks.pickup.points[1].point or tasks.pickup.points[1]
        Harness.assertEqual("object", firstPoint.locationEntityType)
        Harness.assertTrue(#tasks.objectives > 0,
          "the item objective gets the QuestieDB Auction House fallback")
        local objective = tasks.objectives[1]
        Harness.assertTrue(type(objective.points) == "table" and #objective.points > 0)
        local objectivePoint = objective.points[1].point or objective.points[1]
        Harness.assertEqual("auctionHouse", objectivePoint.itemSourceCategory)
        Harness.assertNil(tasks.unmapped)
      end,
    },
    {
      name = "Gaffer Jacks uses its QuestieDB fishing location",
      state = "lvl50",
      questIDs = { 1579 },
      run = function(result)
        local tasks = questTasks(result, 1579)
        Harness.assertEqual(1, #tasks.objectives)
        Harness.assertTrue(#tasks.objectives[1].points > 0,
          "the sole item objective uses its unindexed QuestieDB special location")
        for _, row in ipairs(result.unmapped or {}) do
          local task = type(row) == "table" and row.task
          Harness.assertFalse(type(task) == "table"
            and task.kind == "objective" and tonumber(task.questID) == 1579,
            "quest 1579's item objective must not remain unmapped")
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
        Harness.assertEqual("quest-turnin:705", tasks.pickup.pairedTurnInKey)
        Harness.assertNotNil(tasks.turnIn)
        Harness.assertNil(tasks.turnIn.handInOnly)
        Harness.assertTrue(contains(tasks.turnIn.requiredStopKeys, "quest-accept:705"))
      end,
    },
    {
      name = "Quest 4161 requires pre-quest objectives before pickup",
      state = "lvl50",
      questIDs = { 4161 },
      run = function(result)
        local tasks = questTasks(result, 4161)
        Harness.assertNotNil(tasks.pickup)
        local preQuestObjectives = {}
        for _, objective in ipairs(tasks.objectives) do
          if objective.preQuestCollectible then
            preQuestObjectives[#preQuestObjectives + 1] = objective
          end
        end
        Harness.assertTrue(#preQuestObjectives > 0,
          "Quest 4161 should expose its pre-quest collectible objective")
        for _, objective in ipairs(preQuestObjectives) do
          Harness.assertTrue(contains(tasks.pickup.requiredStopKeys, objective.routeKey),
            "pickup must require objective " .. tostring(objective.routeKey))
        end
      end,
    },
    {
      name = "Quest 81951 requires pre-quest objectives before pickup",
      state = "lvl50",
      questIDs = { 81951 },
      run = function(result)
        local tasks = questTasks(result, 81951)
        Harness.assertNotNil(tasks.pickup)
        local objectiveItem
        for _, objective in ipairs(tasks.objectives) do
          if tonumber(objective.objectiveItemID) == 220347 then
            objectiveItem = objective
            break
          end
        end
        Harness.assertNotNil(objectiveItem,
          "Quest 81951 should expose its book item objective")
        Harness.assertTrue(objectiveItem.preQuestCollectible)
        Harness.assertTrue(contains(tasks.pickup.requiredStopKeys, objectiveItem.routeKey),
          "pickup must require the pre-quest objective")
      end,
    },
    {
      name = "Quest 81955 collects its book before pickup",
      state = "lvl50",
      questIDs = { 81955 },
      run = function(result)
        local tasks = questTasks(result, 81955)
        Harness.assertNotNil(tasks.pickup)
        local bookObjective
        for _, objective in ipairs(tasks.objectives) do
          if tonumber(objective.objectiveItemID) == 220352 then
            bookObjective = objective
            break
          end
        end
        Harness.assertNotNil(bookObjective,
          "Quest 81955 should expose its A Mind of Metal book objective")
        Harness.assertTrue(bookObjective.preQuestCollectible)
        Harness.assertTrue(contains(tasks.pickup.requiredStopKeys,
          bookObjective.routeKey),
          "quest pickup must require collecting the book first")
        Harness.assertFalse(contains(bookObjective.requiredStopKeys,
          tasks.pickup.routeKey),
          "the book objective must not wait for quest acceptance")
      end,
    },
    {
      name = "Quest 79095 collects the Apothecary Society Primer before pickup",
      state = "lvl50",
      questIDs = { 79095 },
      run = function(result)
        local tasks = questTasks(result, 79095)
        Harness.assertNotNil(tasks.pickup)
        local primer
        for _, objective in ipairs(tasks.objectives) do
          if tonumber(objective.objectiveItemID) == 208185 then
            primer = objective
            break
          end
        end
        Harness.assertNotNil(primer,
          "Quest 79095 should expose the Apothecary Society Primer objective")
        Harness.assertTrue(primer.preQuestCollectible)
        Harness.assertFalse(contains(primer.requiredStopKeys,
          tasks.pickup.routeKey),
          "the primer must not wait for quest acceptance")
        Harness.assertTrue(contains(tasks.pickup.requiredStopKeys, primer.routeKey),
          "quest acceptance must wait for the primer objective")
      end,
    },
    {
      name = "bookgiver filter matches only QuestieDB NPC starter IDs",
      state = "lvl1human",
      questIDs = { 78127, 249 },
      run = function()
        local addon = sharedRuntime()._runtime.Addon()
        local database = addon.QuestieData.Database()
        Harness.assertTrue(addon.TaskGoalCatalog.IsBookQuest(
          78127, database.GetQuest(78127), database))
        Harness.assertFalse(addon.TaskGoalCatalog.IsBookQuest(
          249, database.GetQuest(249), database))
      end,
    },
  }

  cases[#cases + 1] = {
    name = "Quest 97263 ignores factionless Boborus as a danger source",
    state = "lvl1human",
    questIDs = { 97263 },
    run = function(result)
      local pickup = questTasks(result, 97263).pickup
      Harness.assertNotNil(pickup)
      local point = pickup.points[1].point or pickup.points[1]
      Harness.assertEqual("object", point.locationEntityType)
      Harness.assertEqual("Misplaced Packages", point.name)
      local addon = sharedRuntime()._runtime.Addon()
      local applied, applyError =
        addon.RouteInputs.ApplyDangerLevels({ pickup }, "Alliance", 20)
      Harness.assertTrue(applied, applyError)
      local dangerSource = pickup.dangerSource
      Harness.assertFalse(type(dangerSource) == "table"
        and tonumber(dangerSource.npcID) == 274917,
        "factionless Boborus must not create a danger estimate")
    end,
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
    -- The Great Silver Deceiver (2762): Truesilver Bar has an Auction House
    -- fallback. Smelting is an optional alternative once the recipe is known.
    name = "Truesilver Bar objectives remain visible through partial and completed states",
    state = "lvl48",
    questIDs = { 2762 },
    run = function()
      local rt = sharedRuntime()
      local addon = rt._runtime.Addon()
      local function collectActive(learned, oreHeld, readyToTurnIn)
        local state = assert(addon.FakeWoWState.Decode(states.lvl48))
        state.quests[2762] = { active = true, complete = readyToTurnIn == true }
        state.questReadyToTurnIn = state.questReadyToTurnIn or {}
        state.questReadyToTurnIn[2762] = readyToTurnIn == true or nil
        state.questObjectives[2762] = {
          { index = 1, type = "item", text = "Mithril Bar: 1/1",
            numRequired = 1, numFulfilled = 1, finished = true },
          { index = 2, type = "item",
            text = readyToTurnIn and "Truesilver Bar: 1/1" or "Truesilver Bar: 0/1",
            numRequired = 1, numFulfilled = readyToTurnIn and 1 or 0,
            finished = readyToTurnIn == true },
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
        local stops, _, _, unmapped = addon.QuestObjectiveProgress.CollectStops(
          addon.Ports.Get("mapwise"),
          readyToTurnIn and {} or { 2762 },
          readyToTurnIn and { 2762 } or {}, function() end)
        assert(stops)
        local byKind = { objectives = {} }
        for _, stop in ipairs(stops) do
          if tonumber(stop.questID) == 2762 then
            if stop.kind == "objective" then
              local objectiveIndex = tonumber(stop.questObjectiveIndex)
              Harness.assertNil(byKind.objectives[objectiveIndex],
                "duplicate quest objective " .. tostring(objectiveIndex))
              byKind.objectives[objectiveIndex] = stop
            else
              Harness.assertNil(byKind[stop.kind], "duplicate " .. stop.kind)
              byKind[stop.kind] = stop
            end
          end
        end
        return byKind, stops, unmapped
      end
      local function assertNoChest(stop)
        for _, point in ipairs(stop.points or {}) do
          Harness.assertFalse(addon.QuestieSources.IsRandomLootChestName(
            point.targetName or point.name), "objective routed to a random-loot chest")
        end
      end

      local unlearned, _, unlearnedUnmapped = collectActive(false)
      Harness.assertTrue(unlearned.objectives[1].objectiveSatisfied,
        "completed steps from a partially completed quest remain in the task snapshot")
      local unlearnedObjective = unlearned.objectives[2]
      Harness.assertNotNil(unlearnedObjective,
        "the unlearned Truesilver Bar objective uses the Auction House fallback")
      Harness.assertTrue(#unlearnedObjective.points > 0)
      Harness.assertEqual("auctionHouse", unlearnedObjective.points[1].itemSourceCategory)
      Harness.assertEqual(0, #unlearnedUnmapped)
      Harness.assertNil(unlearned.craft, "an unlearned recipe must not be offered")
      Harness.assertNil(unlearned.craftReagent)

      local learned, stops = collectActive(true)
      local completedObjective = learned.objectives[1]
      local objective, reagent, craft =
        learned.objectives[2], learned.craftReagent, learned.craft
      Harness.assertTrue(completedObjective.objectiveSatisfied)
      Harness.assertNil(objective.noLocation)
      Harness.assertTrue(#objective.points > 0)
      Harness.assertEqual("auctionHouse", objective.points[1].itemSourceCategory)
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

      local readyToTurnIn = collectActive(false, nil, true)
      Harness.assertTrue(readyToTurnIn.objectives[1].objectiveSatisfied)
      Harness.assertTrue(readyToTurnIn.objectives[2].objectiveSatisfied,
        "completed objective rows remain available while the accepted quest awaits turn-in")

      -- Replay the collected chain: the bar exists only after ore is
      -- gathered and smelted, and then the quest objective completes.
      local simulator = addon.TaskActionSimulator
      local catalog = simulator.BuildObjectiveCatalog(stops)
      local state = addon.ActionState.Create({
        level = 48, simulationReady = true, activeQuests = { [2762] = true },
      })
      local gatheredByItemSource = assert(simulator.Apply(state, objective, catalog))
      Harness.assertEqual(1, gatheredByItemSource.bagItems[6037],
        "the selected Auction House source can satisfy the objective directly")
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
    name = "quest 5283 craft chains remain available before quest acceptance",
    state = "97536",
    questIDs = { 5283 },
    run = function(result)
      local tasks = questTasks(result, 5283)
      Harness.assertNotNil(tasks.pickup)
      local preQuestObjectives = {}
      for _, objective in ipairs(tasks.objectives) do
        if objective.preQuestCollectible then
          preQuestObjectives[objective.routeKey] = true
        end
      end
      Harness.assertTrue(next(preQuestObjectives) ~= nil,
        "quest 5283 should have at least one pre-collectible item objective")

      local craftCount = 0
      for _, stop in ipairs(result.stops) do
        if tonumber(stop.questID) == 5283
          and (stop.kind == "craft" or stop.kind == "craftReagent") then
          craftCount = craftCount + 1
          Harness.assertTrue(stop.preQuestCollectible,
            "craft-chain tasks for a pre-collectible objective must also be pre-collectible")
          Harness.assertNil(stop.futureUntilAccepted,
            "craft-chain tasks must not wait for quest acceptance")
          Harness.assertFalse(contains(stop.requiredStopKeys, tasks.pickup.routeKey),
            "craft-chain tasks must not depend on quest acceptance")
          Harness.assertTrue(preQuestObjectives[stop.craftObjectiveKey],
            "craft-chain tasks must point to a pre-collectible objective")
        end
      end
      Harness.assertTrue(craftCount > 0,
        "the fixture should expose the craft chain involved in the reported dead end")
    end,
  }

  cases[#cases + 1] = {
    name = "quest 2771 shows Mithril Bar progress and explains missing recipes",
    state = "lvl50",
    questIDs = { 2771 },
    run = function()
      local rt = sharedRuntime()
      local addon = rt._runtime.Addon()
      local function withStaleBarCount(callback)
        local game = addon.Ports.Get("wow")
        local getItemCount = game.GetItemCount
        game.GetItemCount = function(itemID, includeBank)
          if tonumber(itemID) == 3860 then return 0 end
          return getItemCount(itemID, includeBank)
        end
        local ok, first, second, third = pcall(callback)
        game.GetItemCount = getItemCount
        if not ok then error(first) end
        return first, second, third
      end
      local function collect(withRecipe)
        local state = assert(addon.FakeWoWState.Decode(states.lvl50))
        state.quests[2771] = { active = true }
        state.questObjectives[2771] = {
          { index = 1, type = "item", text = "Mithril Coif: 0/2",
            numRequired = 2, numFulfilled = 0 },
          { index = 2, type = "item", text = "Ornate Mithril Shoulder: 0/1",
            numRequired = 1, numFulfilled = 0 },
        }
        state.bags[3860] = 8
        state.recipeCatalog = withRecipe and { [99001] = {
          name = "Mithril Coif",
          professionID = 164,
          professionName = "Blacksmithing",
          outputItemID = 7931,
          outputQuantity = 1,
          reagents = { { itemID = 3860, count = 10 } },
          tools = { "Forge" },
        } } or {}
        state.knownRecipes = withRecipe and { [99001] = true } or {}
        rt:_seed(assert(addon.FakeWoWState.Encode(state)))
        local function collectStops()
          return addon.QuestObjectiveProgress.CollectStops(
            addon.Ports.Get("mapwise"), { 2771 }, {}, function() end)
        end
        local stops, missing, reason
        if withRecipe then
          local originalItemSources = addon.QuestieSources.ItemObjectiveSources
          addon.QuestieSources.ItemObjectiveSources = function(game, itemID, ...)
            local sources = originalItemSources(game, itemID, ...)
            if tonumber(itemID) ~= 7931 or type(sources) ~= "table" then
              return sources
            end
            local craftOnlySources = {}
            for key, value in pairs(sources) do
              craftOnlySources[key] = value
            end
            for _, key in ipairs({
              "auctionHousePoints", "questieMobDropPoints", "farmingPoints",
              "gatheringPoints", "questieObjectDropPoints", "vendorPoints",
            }) do
              craftOnlySources[key] = {}
            end
            return craftOnlySources
          end
          local ok
          ok, stops, missing, reason = pcall(withStaleBarCount, collectStops)
          addon.QuestieSources.ItemObjectiveSources = originalItemSources
          if not ok then error(stops) end
        else
          stops, missing, reason = collectStops()
        end
        Harness.assertNotNil(stops, reason)
        Harness.assertEqual(0, missing)
        return stops
      end

      local noRecipe = collect(false)
      local coifObjective
      for _, stop in ipairs(noRecipe) do
        if stop.kind == "objective" and stop.objectiveItemID == 7931 then
          coifObjective = stop
        end
      end
      Harness.assertNotNil(coifObjective)
      local hasRecipeHint = false
      for _, detail in ipairs(coifObjective.details or {}) do
        if detail:find("No recorded recipe makes this item", 1, true) then
          hasRecipeHint = true
        end
      end
      Harness.assertTrue(hasRecipeHint,
        "the task should explain why no crafting progress is shown")

      local withRecipe = collect(true)
      local mithrilBars, coifCraft, coifObjective
      for _, stop in ipairs(withRecipe) do
        if stop.kind == "objective" and stop.objectiveItemID == 7931 then
          coifObjective = stop
        elseif stop.kind == "craft" and stop.craftOutputItemID == 7931 then
          coifCraft = stop
        elseif stop.kind == "craftReagent" and tonumber(stop.questID) == 2771
          and tonumber(stop.objectiveItemID) == 3860 then
          mithrilBars = stop
        end
      end
      Harness.assertNotNil(coifObjective)
      Harness.assertNotNil(coifCraft)
      Harness.assertNil(coifObjective.noLocation,
        "a learned craft-only objective should route to its station")
      Harness.assertTrue(#coifObjective.points > 0)
      Harness.assertEqual("Forge", coifObjective.points[1].targetName)
      Harness.assertNotNil(mithrilBars,
        "a learned Coif recipe should expose its Mithril Bar ingredient")
      Harness.assertEqual(coifObjective.routeKey, coifCraft.parentRouteKey)
      Harness.assertEqual(coifCraft.routeKey, mithrilBars.parentRouteKey)
      Harness.assertEqual(8, mithrilBars.objectiveCurrent)
      Harness.assertEqual(20, mithrilBars.objectiveRequired)
      Harness.assertEqual("8/20", mithrilBars.progressText)

      local state = assert(addon.FakeWoWState.Decode(states.lvl50))
      state.quests[2771] = { active = true }
      state.questObjectives[2771] = {
        { index = 1, type = "item", text = "Mithril Coif: 0/1",
          numRequired = 1, numFulfilled = 0 },
      }
      state.bags[3860] = 16
      state.recipeCatalog = { [99002] = {
        name = "Mithril Coif",
        professionID = 164,
        professionName = "Blacksmithing",
        outputItemID = 7931,
        outputQuantity = 1,
        reagents = { { itemID = 3860, count = 12 } },
        tools = { "Forge" },
      } }
      state.knownRecipes = { [99002] = true }
      rt:_seed(assert(addon.FakeWoWState.Encode(state)))
      local enoughBars = withStaleBarCount(function()
        return addon.QuestObjectiveProgress.CollectStops(
          addon.Ports.Get("mapwise"), { 2771 }, {}, function() end)
      end)
      local missingBars, enoughBarsCraft
      for _, stop in ipairs(enoughBars) do
        if stop.kind == "craftReagent" and tonumber(stop.objectiveItemID) == 3860 then
          missingBars = stop
        elseif stop.kind == "craft" and stop.craftOutputItemID == 7931 then
          enoughBarsCraft = stop
        end
      end
      Harness.assertNil(missingBars,
        "16 held bars cover the 12-bar recipe despite a stale targeted count")
      Harness.assertNotNil(enoughBarsCraft)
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
        local displayedAlternative
        for _, stop in ipairs(collected.alternativeStops or {}) do
          if stop.kind == "availableQuest" and tonumber(stop.questID) == droppedID then
            displayedAlternative = stop
            break
          end
        end
        Harness.assertNotNil(displayedAlternative,
          "the Task List display includes the mutually exclusive pickup")
        Harness.assertEqual(keptID, displayedAlternative.exclusiveWithQuestID)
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
      Harness.assertEqual(1, #pickup.questStarterItemIDs)
      local starterItemID = pickup.questStarterItemIDs[1]
      for _, point in ipairs(pickup.points) do
        Harness.assertEqual("Lost Stalker", point.targetName,
          "the pickup is the dropped Ira's Dagger, not an NPC starter")
        Harness.assertEqual(starterItemID, point.questStarterItemID)
      end
      local addon = sharedRuntime()._runtime.Addon()
      local accepted, actions, simulationError = addon.TaskActionSimulator.Apply(
        addon.ActionState.Create({ level = 48 }), pickup, nil,
        { strictAvailability = true })
      Harness.assertNotNil(accepted, simulationError)
      Harness.assertEqual("lootItem", actions[1].type)
      Harness.assertEqual(starterItemID, actions[1].itemID)
      Harness.assertEqual("acceptQuest", actions[2].type)
      Harness.assertEqual(1, accepted.bagItems[starterItemID])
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
  cases[#cases + 1] = {
    name = "prerequisite-blocked quest 79236 retains its precollected objective and hand-in",
    state = "lvl48",
    questIDs = { 79236 },
    run = function()
      local rt = sharedRuntime()
      local addon = rt._runtime.Addon()
      local progressCount = 0
      local beforeItems, collectError
      local collection = coroutine.create(function()
        return addon.AvailableQuest.CollectPrerequisiteBlockedTasks(
          { 79236 }, nil, nil, nil, function()
            progressCount = progressCount + 1
            coroutine.yield()
          end)
      end)
      while coroutine.status(collection) ~= "dead" do
        local resumed, result, reason = coroutine.resume(collection)
        Harness.assertTrue(resumed, tostring(result))
        if coroutine.status(collection) == "dead" then
          beforeItems, collectError = result, reason
        end
      end
      Harness.assertNotNil(beforeItems, collectError)
      Harness.assertTrue(progressCount > 0,
        "prerequisite-blocked collection yields at progress checkpoints")
      local before = questTasks(beforeItems, 79236)
      Harness.assertNotNil(before.pickup)
      Harness.assertTrue(before.pickup.futureQuestStage)
      Harness.assertNotNil(before.objectives[1], "the future objective should be collected")
      local itemID = tonumber(before.objectives[1].objectiveItemID
        or before.objectives[1].itemSourceItemID)
      Harness.assertNotNil(itemID, "the precollectable objective should identify its item")

      local state = assert(addon.FakeWoWState.Decode(states.lvl48))
      state.bags = state.bags or {}
      state.bags[itemID] = 1
      rt:_seed(assert(addon.FakeWoWState.Encode(state)))
      local collected, errorMessage =
        addon.AvailableQuest.CollectPrerequisiteBlockedTasks({ 79236 })
      Harness.assertNotNil(collected, errorMessage)
      local tasks = questTasks(collected, 79236)
      Harness.assertNotNil(tasks.pickup)
      Harness.assertNotNil(tasks.objectives[1],
        "the already-held objective remains visible as a completed future step")
      Harness.assertTrue(tasks.objectives[1].heldItemCompletes)
      local handIn = tasks.turnIn
      for _, row in ipairs(collected.unmapped or {}) do
        local task = type(row) == "table" and row.task
        if type(task) == "table" and task.kind == "turnin"
          and tonumber(task.questID) == 79236 then
          handIn = handIn or task
        end
      end
      Harness.assertNotNil(handIn, "the future hand-in remains visible")
      Harness.assertTrue(handIn.futureTurnIn or handIn.futureQuestStage)
    end,
  }
  cases[#cases + 1] = {
    name = "Quest 1003 resolves its object hand-in from QuestieDB without Polestar",
    state = "long_estimating_latest",
    questIDs = { 1003 },
    run = function()
      local addon = sharedRuntime()._runtime.Addon()
      local previousPolestar = addon.Ports.Get("polestar")
      addon.Ports.Set("polestar", {})
      local ok, err = pcall(function()
        local plan, planError = addon.MasterDataCatalog.GetQuestTaskData(1003)
        Harness.assertNotNil(plan, planError)
        Harness.assertEqual(1, #plan.turnIns)
        Harness.assertEqual(17185, tonumber(plan.turnIns[1].id))
        Harness.assertEqual("Buzzbox 525", plan.turnIns[1].name)
        local point = plan.turnIns[1].positions[1]
        Harness.assertNotNil(point)
        Harness.assertEqual("object", point.locationEntityType)
        Harness.assertEqual(17185, tonumber(point.recordID))
        Harness.assertEqual("Buzzbox 525", point.targetName)
        Harness.assertEqual(1439, tonumber(point.zone))
        Harness.assertTrue(math.abs(point.mx - 0.4139) < 0.0001)
        Harness.assertTrue(math.abs(point.my - 0.8056) < 0.0001)
      end)
      addon.Ports.Set("polestar", previousPolestar)
      if not ok then error(err, 0) end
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
