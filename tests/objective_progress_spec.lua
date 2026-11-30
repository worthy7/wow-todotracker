return function(Harness, fixtures, loadAddonChunk)
  local ToDo = {}
  local player = fixtures.FakeWoWClient.new({
    bags = { [6010] = 0 },
  })
  player.SlashCmdList = {}

  local function load(fileName)
    return loadAddonChunk(fileName, ToDo)
  end
  load("IntegrationPorts.lua")
  load("ActionState.lua")
  load("QuestSelection.lua")
  load("RouteEventPolicy.lua")
  load("RouteActionConfirmation.lua")
  load("RouteBuildLifecycle.lua")
  load("RouteRefreshCoordinator.lua")
  load("QuestieSources.lua")
  ToDo.Ports.Set("wow", player)
  ToDo.Ports.Set("questie", {})
  ToDo.Ports.Set("questieDB", {})
  ToDo.Ports.Set("mapwise", {})
  ToDo.Ports.Set("oneForAll", {})
  load("FlowUpPlanner.lua")

  local objectiveAPI = ToDo.QuestObjectiveProgress
  Harness.assertNotNil(objectiveAPI, "QuestObjectiveProgress should be exposed")

  Harness.test("planner input objectives count as planned during route reconciliation", function()
    local taskListSourceTasks = {
      { kind = "objective", questID = 626, questObjectiveIndex = 1 },
    }
    local index = ToDo.RouteActionConfirmation.BuildPlannedQuestTaskIndex(
      { { kind = "objective", questID = 617, questObjectiveIndex = 2 } },
      {},
      {
        tasks = {
          { kind = "objective", questID = 617, questObjectiveIndex = 1 },
        },
        optionalTasks = {
          { kind = "availableQuest", questID = 618 },
        },
        conditionalTasks = {
          { kind = "turnin", questID = 622 },
          { kind = "objective", questID = 623, questObjectiveIndex = 1,
            plannedForAvailableQuestID = 623 },
        },
        taskListSeedTasks = {
          { kind = "objective", questID = 624, questObjectiveIndex = 1 },
        },
        planningContext = {
          conditionalTasks = {
            { kind = "turnin", questID = 619 },
            { kind = "objective", questID = 621, questObjectiveIndex = 1,
              plannedForAvailableQuestID = 621 },
          },
          unmappedRows = {
            { task = { kind = "objective", questID = 620, questObjectiveIndex = 3 } },
          },
        },
      }, taskListSourceTasks)

    Harness.assertTrue(index.objectives[617][1],
      "the initial task snapshot covers objectives not on the current route")
    Harness.assertTrue(index.objectives[617][2],
      "current route tasks remain covered")
    Harness.assertTrue(index.accepts[618], "optional tasks remain covered")
    Harness.assertTrue(index.turnIns[622],
      "top-level conditional hand-ins remain covered")
    Harness.assertTrue(index.accepts[623],
      "top-level conditional stages identify their planned acceptance")
    Harness.assertTrue(index.turnIns[619], "conditional tasks remain covered")
    Harness.assertTrue(index.accepts[621], "future stages identify their planned acceptance")
    Harness.assertTrue(index.quests[624],
      "loaded Task List seed tasks count as known quest work")
    Harness.assertTrue(index.objectives[620][3],
      "unmapped initial tasks remain covered")
    Harness.assertTrue(index.objectives[626][1],
      "loaded Task List source tasks count as planned even when hidden")
    Harness.assertNil(index.quests[625],
      "quests absent from every planner input remain unexplained")
    Harness.assertNil(index.objectives[617][3],
      "objectives absent from all planner inputs remain unplanned")

    local progressDiff = {
      changedQuestIDs = { [626] = true },
      objectives = {
        {
          questID = 626,
          objectiveID = 1,
          previous = {
            type = "item", text = "Gather the relics",
            numFulfilled = 0, numRequired = 1,
          },
          current = {
            type = "item", text = "Gather the relics",
            numFulfilled = 1, numRequired = 1,
          },
        },
      },
    }
    local snapshot = { tasks = {}, planningContext = { goalState = {} } }
    Harness.assertFalse(ToDo.RouteActionConfirmation.IsExpectedPlannerQuestChange(
      snapshot, "QUEST_LOG_UPDATE", nil, progressDiff),
      "an objective missing from all loaded inputs remains unexpected")
    Harness.assertTrue(ToDo.RouteActionConfirmation.IsExpectedPlannerQuestChange(
      snapshot, "QUEST_LOG_UPDATE", nil, progressDiff, taskListSourceTasks),
      "a completed hidden Task List objective is recognized as planned")
  end)

  Harness.test("bag snapshots read only requested item counts when supported", function()
    local reads = {}
    local counts, reason = ToDo.CharacterSnapshot.ReadBagItems({
      GetItemCount = function(itemID, includeBank)
        reads[#reads + 1] = { itemID = itemID, includeBank = includeBank }
        return itemID == 6010 and 2 or 0
      end,
      GetBagItemCounts = function()
        error("targeted reads must not enumerate bag slots")
      end,
    }, { 6010, 6010, 6011 })

    Harness.assertNotNil(counts, reason)
    Harness.assertEqual(2, counts[6010])
    Harness.assertEqual(0, counts[6011])
    Harness.assertEqual(2, #reads)
    Harness.assertEqual(false, reads[1].includeBank)
    Harness.assertEqual(false, reads[2].includeBank)
  end)

  Harness.test("loaded Target Goals flag bag items not to sell in tooltips and at merchants", function()
    local previousCatalog, previousGame = ToDo.MasterDataCatalog, ToDo.Ports.Get("wow")
    local game = fixtures.FakeWoWClient.new({ bags = { [6010] = 3, [6011] = 2, [7001] = 1 } })
    local messages = {}
    game.DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) messages[#messages + 1] = text end }
    game.GetItemInfo = function(itemID) return itemID == 6010 and "Wolf Pelt" or nil end
    ToDo.Ports.Set("wow", game)
    -- The active quest's pelt objective is already satisfied, so the snapshot
    -- only has its hand-in; the item goal comes from the master catalog.
    ToDo.MasterDataCatalog = { GetQuestTaskData = function(questID)
      if questID == 33 then
        return { goals = { { kind = "item", id = 6010, count = 3 }, { kind = "npc", id = 5 } } }
      end
    end }
    ToDo.RoutePlannerInputSnapshot.Set({
      tasks = {
        { kind = "turnin", questID = 33, questTitle = "The wolf hunt" },
        { kind = "availableQuest", questID = 34, questTitle = "Pelts for Paxton",
          precollectItemRequirements = { { itemID = 6010, required = 5 } } },
        { kind = "objective", questID = 35, questTitle = "The wolf lore",
          objectiveItemID = 7001, objectiveRequired = 1 },
      },
      taskListSeedTasks = {
        { kind = "objective", questID = 35, questTitle = "The wolf lore",
          objectiveItemID = 7001, objectiveRequired = 1 },
      },
      conditionalTasks = {},
    })

    local ok, failure = pcall(function()
      local itemIndex, indexPending = ToDo.QuestItemKeepIndex()
      local lines, hook, tooltipShown = {}, nil, false
      local tooltip = {
        HookScript = function(_, script, callback)
          Harness.assertEqual("OnTooltipSetItem", script)
          hook = callback
        end,
        GetItem = function() return "Wolf Pelt", "|Hitem:6010:0|h[Wolf Pelt]|h" end,
        IsShown = function() return tooltipShown end,
        AddLine = function(_, text) lines[#lines + 1] = text end,
        Show = function()
          tooltipShown = true
          lines[#lines + 1] = "<resized>"
        end,
      }
      Harness.assertTrue(ToDo.QuestItemKeepGuard.InstallTooltip(tooltip))
      hook(tooltip)
      Harness.assertEqual(0, #lines,
        "tooltip annotations wait for the asynchronous loaded-task index")
      tooltipShown = true
      while indexPending do
        Harness.assertTrue(game:RunNextTimer(),
          "the cooperative item index should schedule its next slice")
        itemIndex, indexPending = ToDo.QuestItemKeepIndex()
      end
      Harness.assertEqual("The wolf lore", itemIndex[7001][1].title)
      Harness.assertNil(itemIndex[6011])
      Harness.assertEqual(table.concat({
        "Do not sell: needed for a quest (ToDo Tracker)",
        "The wolf hunt · need 3",
        "Pelts for Paxton · need 5 (not yet accepted)",
        "<resized>",
      }, "\n"), table.concat(lines, "\n"))
      lines = {}
      tooltipShown = false
      hook(tooltip)
      Harness.assertEqual(table.concat({
        "Do not sell: needed for a quest (ToDo Tracker)",
        "The wolf hunt · need 3",
        "Pelts for Paxton · need 5 (not yet accepted)",
        "<resized>",
      }, "\n"), table.concat(lines, "\n"),
        "item annotations are added even before the default tooltip is shown")

      ToDo.HandleAddonEvent("MERCHANT_SHOW")
      game.bags[6011] = 0
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      while game:PendingTimerCount() > 0 do game:RunNextTimer() end
      Harness.assertEqual(0, #messages, "unneeded items sell silently")
      game.bags[6010] = 1
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      while game:PendingTimerCount() > 0 do game:RunNextTimer() end
      Harness.assertEqual(1, #messages)
      Harness.assertTrue(messages[1]:find("Sold Wolf Pelt x2, needed for The wolf hunt", 1, true) ~= nil,
        messages[1])
      ToDo.HandleAddonEvent("MERCHANT_CLOSED")
      game.bags[6010] = 0
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      while game:PendingTimerCount() > 0 do game:RunNextTimer() end
      Harness.assertEqual(1, #messages, "only bag losses at a merchant warn")
    end)

    ToDo.MasterDataCatalog = previousCatalog
    ToDo.Ports.Set("wow", previousGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("quest item index builds in slices and survives bag-only snapshot copies", function()
    local game = fixtures.FakeWoWClient.new()
    local previousGame = ToDo.Ports.Get("wow")
    local previousCatalog = ToDo.MasterDataCatalog
    local previousState = ToDo._questItemKeepIndexState
    local service = ToDo.RoutePlannerInputSnapshot
    local previousSnapshot = service.current
    local previousRevision = service.revision
    local previousReason = service.reason
    local previousStaleReason = service.staleReason
    local previousBagRegistration = service.bagUpdateEventRegistered
    local tasks, optionalTasks, conditionalTasks = {}, {}, {}
    local catalogCalls = 0
    for questID = 1, 64 do
      tasks[questID] = {
        kind = "objective",
        questID = questID,
        questTitle = "Quest " .. questID,
        objectiveItemID = 50000 + questID,
        objectiveRequired = 1,
      }
    end
    optionalTasks[1] = {
      kind = "objective",
      questID = 65,
      questTitle = "Optional quest",
      objectiveItemID = 60065,
      objectiveRequired = 1,
    }
    conditionalTasks[1] = {
      kind = "objective",
      questID = 66,
      questTitle = "Conditional quest",
      objectiveItemID = 60066,
      objectiveRequired = 1,
    }
    ToDo.Ports.Set("wow", game)
    ToDo.MasterDataCatalog = {
      GetQuestTaskData = function()
        catalogCalls = catalogCalls + 1
        return { goals = {} }
      end,
    }
    ToDo._questItemKeepIndexState = {}
    service.bagUpdateEventRegistered = false

    local ok, failure = pcall(function()
      service.Set({
        tasks = tasks,
        taskListSeedTasks = tasks,
        optionalTasks = optionalTasks,
        planningContext = { conditionalTasks = conditionalTasks },
      }, false)
      local index, pending = ToDo.QuestItemKeepIndex()
      Harness.assertNil(index)
      Harness.assertTrue(pending)
      Harness.assertEqual(0, catalogCalls,
        "index construction must start on a timer, not inside snapshot publication")

      Harness.assertTrue(game:RunNextTimer())
      index, pending = ToDo.QuestItemKeepIndex()
      Harness.assertTrue(pending,
        "large quest indexes must yield between bounded timer slices")
      Harness.assertEqual(0, catalogCalls,
        "the initial task scan should yield before catalog expansion")

      while pending do
        Harness.assertTrue(game:RunNextTimer(),
          "each index slice should schedule a continuation")
        index, pending = ToDo.QuestItemKeepIndex()
      end
      Harness.assertEqual(66, catalogCalls)
      Harness.assertEqual("Quest 64", index[50064][1].title)
      Harness.assertEqual("Optional quest", index[60065][1].title)
      Harness.assertEqual("Conditional quest", index[60066][1].title)

      local bagUpdatedTasks = {}
      for indexInTasks, task in ipairs(tasks) do
        local copy = {}
        for key, value in pairs(task) do copy[key] = value end
        copy.objectiveSatisfied = true
        bagUpdatedTasks[indexInTasks] = copy
      end
      local bagUpdatedOptionalTasks = {}
      for indexInTasks, task in ipairs(optionalTasks) do
        local copy = {}
        for key, value in pairs(task) do copy[key] = value end
        copy.objectiveSatisfied = true
        bagUpdatedOptionalTasks[indexInTasks] = copy
      end
      local bagUpdatedConditionalTasks = {}
      for indexInTasks, task in ipairs(conditionalTasks) do
        local copy = {}
        for key, value in pairs(task) do copy[key] = value end
        copy.objectiveSatisfied = true
        bagUpdatedConditionalTasks[indexInTasks] = copy
      end
      service.Set({
        tasks = bagUpdatedTasks,
        taskListSeedTasks = tasks,
        optionalTasks = bagUpdatedOptionalTasks,
        planningContext = { conditionalTasks = bagUpdatedConditionalTasks },
      }, false)
      local reused, stillPending = ToDo.QuestItemKeepIndex()
      Harness.assertTrue(reused == index,
        "inventory-only snapshots should keep the loaded quest index")
      Harness.assertFalse(stillPending)
      Harness.assertEqual(66, catalogCalls,
        "bag-only snapshot changes must not repeat quest catalog reads")

      local refreshedTasks = {}
      for indexInTasks, task in ipairs(tasks) do
        refreshedTasks[indexInTasks] = task
      end
      refreshedTasks[65] = {
        kind = "objective",
        questID = 67,
        questTitle = "Quest 67",
        objectiveItemID = 50067,
        objectiveRequired = 1,
      }
      local plannerOnlyTasks = {}
      for indexInTasks, task in ipairs(tasks) do
        plannerOnlyTasks[indexInTasks] = task
      end
      plannerOnlyTasks[65] = refreshedTasks[65]
      local callsBeforeRefresh = catalogCalls
      service.Set({
        tasks = plannerOnlyTasks,
        taskListSeedTasks = tasks,
        optionalTasks = optionalTasks,
        planningContext = { conditionalTasks = conditionalTasks },
      }, false)
      index, pending = ToDo.QuestItemKeepIndex()
      Harness.assertTrue(pending,
        "planner tasks absent from the Task List seed should refresh the index")
      while pending do
        Harness.assertTrue(game:RunNextTimer(),
          "the refreshed index should schedule each continuation")
        index, pending = ToDo.QuestItemKeepIndex()
      end
      Harness.assertEqual(callsBeforeRefresh + 67, catalogCalls)
      Harness.assertEqual("Quest 67", index[50067][1].title)
    end)

    ToDo._questItemKeepIndexState = previousState
    ToDo.MasterDataCatalog = previousCatalog
    ToDo.Ports.Set("wow", previousGame)
    service.current = previousSnapshot
    service.revision = previousRevision
    service.reason = previousReason
    service.staleReason = previousStaleReason
    service.bagUpdateEventRegistered = previousBagRegistration
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("shared quest collector links future objectives and hand-in without a client", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local killPoint = { c = 0, x = 10, y = 20 }
    local handInPoint = { c = 0, x = 40, y = 50 }
    local snapshot = { title = "Original title", onQuest = false }
    local eliteTagReads = 0
    local stops, missing, reason = library.QuestStopCollector.Collect({}, {}, {
      getQuestTaskData = function()
        return {
          goals = { { kind = "npc", id = 4, count = 2,
            label = "Defeat two wolves", points = { killPoint } } },
          turnIns = { { name = "Marshal", points = { handInPoint } } },
        }
      end,
      getQuestSnapshot = function() return snapshot end,
      displayTitle = function() return "The wolves" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 2 end,
      questXPDetail = function() return "100 XP" end,
      isEliteQuest = function(questID)
        eliteTagReads = eliteTagReads + 1
        return questID == 33
      end,
    }, { futureQuestIDs = { 33 } })
    Harness.assertNotNil(stops, reason)
    Harness.assertEqual(0, missing)
    Harness.assertEqual(2, #stops)
    Harness.assertEqual("objective", stops[1].kind)
    Harness.assertTrue(stops[1].isEliteQuest)
    Harness.assertEqual(2, stops[1].objectiveRequired)
    Harness.assertEqual(killPoint, stops[1].points[1])
    Harness.assertEqual("quest-accept:33", stops[1].requiredStopKeys[1])
    Harness.assertEqual("turnin", stops[2].kind)
    Harness.assertTrue(stops[2].isEliteQuest)
    Harness.assertEqual(1, eliteTagReads)
    Harness.assertEqual(handInPoint, stops[2].points[1])
    Harness.assertEqual(stops[1].routeKey, stops[2].requiredStopKeys[1])
    Harness.assertEqual("Original title", snapshot.title)
    Harness.assertFalse(snapshot.onQuest)
  end)

  Harness.test("ready active quests produce current hand-ins without a turn-in source selection", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local handInPoint = { c = 0, x = 40, y = 50 }
    local stops, missing, reason = library.QuestStopCollector.Collect({ 35 }, {}, {
      getQuestTaskData = function()
        return { goals = {}, turnIns = { { name = "Marshal", points = { handInPoint } } } }
      end,
      getQuestSnapshot = function()
        return { title = "Ready quest", onQuest = true, complete = true, objectives = {} }
      end,
      displayTitle = function() return "Ready quest" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 2 end,
      questXPDetail = function() return "100 XP" end,
    })
    Harness.assertNotNil(stops, reason)
    Harness.assertEqual(0, missing)
    local handIn
    for _, stop in ipairs(stops) do
      if stop.kind == "turnin" then handIn = stop end
    end
    Harness.assertNotNil(handIn, "the current quest should still have its hand-in task")
    Harness.assertNil(handIn.futureTurnIn)
    Harness.assertNil(handIn.futureUntilAccepted)
    Harness.assertNil(handIn.futureQuestStage)
  end)

  Harness.test("duplicate quest IDs collect each active objective only once", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local firstPoint = { c = 0, x = 10, y = 20 }
    local secondPoint = { c = 0, x = 30, y = 40 }
    local taskReads, snapshotReads = 0, 0
    local stops, _, err = library.QuestStopCollector.Collect(
      { 98403, 98403 }, {}, {
        getQuestTaskData = function()
          taskReads = taskReads + 1
          return { goals = {
            { kind = "npc", id = 4, count = 1, label = "Defeat the first foe",
              points = { firstPoint } },
            { kind = "npc", id = 5, count = 1, label = "Defeat the second foe",
              points = { secondPoint } },
          }, turnIns = {} }
        end,
        getQuestSnapshot = function()
          snapshotReads = snapshotReads + 1
          return { onQuest = true, objectives = {
            { index = 1, key = "a", kind = "monster",
              text = "Defeat the first foe", current = 0, required = 1,
              numFulfilled = 0, numRequired = 1 },
            { index = 2, key = "b", kind = "monster",
              text = "Defeat the second foe", current = 0, required = 1,
              numFulfilled = 0, numRequired = 1 },
          } }
        end,
        displayTitle = function() return "Duplicate-row quest" end,
        candidatePoint = function(point) return point end,
        getObjectiveData = function()
          return {
            { Type = "monster", Id = 4 },
            { Type = "monster", Id = 5 },
          }
        end,
        questXPReward = function() return 100, 2 end,
        questXPDetail = function() return "100 XP" end,
      })

    Harness.assertNotNil(stops, err)
    Harness.assertEqual(2, #stops)
    Harness.assertEqual("objective", stops[1].kind)
    Harness.assertEqual("objective", stops[2].kind)
    Harness.assertEqual(firstPoint, stops[1].points[1])
    Harness.assertEqual(secondPoint, stops[2].points[1])
    Harness.assertEqual(2, taskReads)
    Harness.assertEqual(2, snapshotReads)
  end)

  Harness.test("future event objectives map by planned goal order when ambiguous", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local firstEventPoint = { c = 0, x = 10, y = 20 }
    local secondEventPoint = { c = 0, x = 30, y = 40 }
    local handInPoint = { c = 0, x = 50, y = 60 }
    local plan = {
      goals = {
        { kind = "event", label = "Complete the event", points = { firstEventPoint } },
        { kind = "event", label = "Complete the event", points = { secondEventPoint } },
      },
      turnIns = { { name = "Marshal", points = { handInPoint } } },
    }
    local stops, missing, err = library.QuestStopCollector.Collect({}, {}, {
      getQuestTaskData = function() return plan end,
      getQuestSnapshot = function() return { onQuest = false } end,
      displayTitle = function() return "The event quest" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function()
        return { { Type = "event" }, { Type = "event" } }
      end,
      questXPReward = function() return 100, 2 end,
      questXPDetail = function() return "100 XP" end,
    }, { futureQuestIDs = { 34 } })

    Harness.assertNotNil(stops, err)
    Harness.assertEqual(0, missing)
    local objectiveStops = {}
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" then
        objectiveStops[#objectiveStops + 1] = stop
      end
    end
    Harness.assertEqual(2, #objectiveStops)
    Harness.assertEqual(firstEventPoint, objectiveStops[1].points[1])
    Harness.assertEqual(secondEventPoint, objectiveStops[2].points[1])
  end)

  Harness.test("vendor-sold quest items route to the vendor, not the hand-in", function()
    -- Dry Times (116) drinks have no drops; Questie lists only vendors.
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    loadAddonChunk("QuestXPProjection.lua", library)
    local rules = library.QuestObjectiveRules
    local vendor = { c = 0, x = 300, y = 300, targetName = "Barkeep Dobbins",
      locationSource = "QuestieDB vendor" }
    local handIn = { c = 0, x = 900, y = 900 }
    local plan = { goals = { { kind = "item", id = 1939, count = 1,
      label = "Skin of Sweet Rum", points = {} } },
      turnIns = { { name = "Barkeep Daniels", points = { handIn } } } }
    local loaded = false
    local sources = {
      getQuestTaskData = function() return plan end,
      getQuestSnapshot = function()
        return { onQuest = true, objectives = { { index = 1, key = "a",
          kind = "item", text = "Skin of Sweet Rum: 0/1", current = 0,
          required = 1, numFulfilled = 0, numRequired = 1 } } }
      end,
      displayTitle = function() return "Dry Times" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 8 end,
      questXPDetail = function() return "100 XP" end,
      pvpQuestStatus = function() return false end,
      itemSourceSelection = { categories = { "vendor" } },
      itemSources = function()
        return { precollectable = false, vendorPoints = loaded and { vendor } or {},
          crafts = { {
            recipe = {
              recipeID = 4401, name = "Test Item", outputQuantity = 1,
              reagents = {}, tools = {},
            },
            stationPoints = { vendor },
          } },
          fallbackDetails = { vendor = { "Vendor: buy it from Barkeep Dobbins." } } }
      end,
      itemCandidates = rules.ItemSourceCandidates,
    }
    local before = library.QuestStopCollector.Collect({ 116 }, {}, sources)
    for _, stop in ipairs(before) do
      Harness.assertFalse(stop.kind == "objective" and stop.points
        and stop.points[1] and stop.points[1].itemSourceCategory == "vendor",
        "unavailable item data must not offer a vendor")
    end
    loaded = true
    sources.itemSourceSelection.categories = {}
    local filteredStops, filteredMissing, filteredError =
      library.QuestStopCollector.Collect({ 116 }, {}, sources)
    Harness.assertNotNil(filteredStops, filteredError)
    Harness.assertTrue(filteredMissing > 0,
      "a vendor is not a solution when its source checkbox is off")
    for _, stop in ipairs(filteredStops) do
      Harness.assertFalse(stop.kind == "objective",
        "disabled vendor sources do not create an objective stop")
    end
    sources.itemSourceSelection.categories = { "vendor" }
    local stops, missing, err = library.QuestStopCollector.Collect({ 116 }, {}, sources)
    Harness.assertNotNil(stops, err)
    Harness.assertEqual(0, missing)
    local objective
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" then objective = stop end
    end
    Harness.assertNotNil(objective)
    Harness.assertEqual("Barkeep Dobbins", objective.points[1].targetName)
    Harness.assertEqual("vendor", objective.points[1].itemSourceCategory)
    Harness.assertTrue(library.QuestXPProjection.IsInstantItemSource(objective.points[1]))
    for _, stop in ipairs(stops) do
      Harness.assertFalse(stop.kind == "craft",
        "an unchecked crafting source does not add a craft step")
    end

    sources.itemSourceSelection.categories = { "crafting" }
    local craftStops, craftMissing, craftError =
      library.QuestStopCollector.Collect({ 116 }, {}, sources)
    Harness.assertNotNil(craftStops, craftError)
    Harness.assertEqual(0, craftMissing)
    local craftCount = 0
    for _, stop in ipairs(craftStops) do
      if stop.kind == "craft" then craftCount = craftCount + 1 end
    end
    Harness.assertEqual(1, craftCount,
      "a checked crafting source adds the learned recipe step")
  end)

  Harness.test("in-dungeon pickups carry region metadata without an entry task", function()
    -- The Unsent Letter (373) starts from an item VanCleef drops inside The
    -- Deadmines; its starter location is only the dungeon entrance.
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    loadAddonChunk("DungeonTravel.lua", library)
    local collector = library.QuestStopCollector
    local entrance = { c = 0, x = -10, y = 1500, dungeonKey = "deadmines",
      dungeonName = "The Deadmines" }
    local pickup = {
      kind = "availableQuest",
      questID = 373,
      questTitle = "The Unsent Letter",
      points = { { c = 0, x = -12, y = 1502, questieDungeonEntrance = true,
        questieDungeonID = 1581 } },
    }
    -- No OneForAll mapping: its QuestieDB entrance shares the OneForAll key.
    local questiePickup = {
      kind = "availableQuest",
      questID = 9001,
      questTitle = "Questie-only Deadmines starter",
      points = { { c = 0, x = -12, y = 1502, questieDungeonEntrance = true,
        questieDungeonID = 1581, dungeonKey = "deadmines" } },
    }
    local sources = {
      getQuestTaskData = function()
        return { goals = {}, turnIns = { { name = "Baros",
          points = { { c = 0, x = 900, y = 300 } } } } }
      end,
      getQuestSnapshot = function() return nil end,
      displayTitle = function() return "The Unsent Letter" end,
      candidatePoint = function(point) return point end,
      getObjectiveData = function() return nil end,
      questXPReward = function() return 100, 22 end,
      questXPDetail = function() return "100 XP" end,
      dungeonEntrancePoints = function(questID)
        if questID == 373 then return { entrance } end
        return {}
      end,
    }
    local stops, _, warning = collector.AttachFutureStages(
      { pickup, questiePickup }, nil, {}, {
      collectFutureStops = function(options)
        return collector.Collect({}, {}, sources, options)
      end,
    })
    Harness.assertNotNil(stops, warning)
    local entryCount = 0
    for _, stop in ipairs(stops) do
      if stop.kind == "dungeonEntry" then entryCount = entryCount + 1 end
    end
    Harness.assertEqual(0, entryCount)
    Harness.assertEqual("dungeon:deadmines", pickup.dungeonRegion.regionKey)
    Harness.assertEqual("quest-accept:373", pickup.routeKey)
    Harness.assertNil(pickup.requiredStopKeys)
    Harness.assertEqual("deadmines", pickup.requiredDungeonKey)
    Harness.assertEqual("dungeon:deadmines", questiePickup.dungeonRegion.regionKey)
    Harness.assertNil(questiePickup.requiredStopKeys)
    local prepared, preparationError = library.DungeonTravel.Prepare(stops)
    Harness.assertNotNil(prepared, preparationError)
    local preparedPickup
    for _, stop in ipairs(prepared) do
      if stop.kind == "availableQuest" and stop.questID == 373 then
        preparedPickup = stop
      end
    end
    Harness.assertNotNil(preparedPickup)
    Harness.assertEqual("dungeon:deadmines", preparedPickup.dungeonRegionKey)
  end)

  Harness.test("matched dungeon objectives keep Questie region markers", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local entrance = {
      c = 0, x = 44, y = 12, questieDungeonEntrance = true,
      questieDungeonID = 1337, questieDungeonName = "Uldaman", dungeonKey = "ulda",
    }
    local handIn = { c = 0, x = 50, y = 20 }
    local snapshot = {
      onQuest = true,
      complete = false,
      objectives = { {
        index = 1, key = "objective:1", kind = "object",
        text = "Open the Uldaman door", current = 0, required = 1,
        numFulfilled = 0, numRequired = 1,
      } },
    }
    local stops, missing, collectionError =
      library.QuestStopCollector.Collect({ 8401 }, {}, {
        getQuestTaskData = function()
          return {
            goals = { {
              kind = "object", label = "Open the Uldaman door", points = { entrance },
            } },
            turnIns = { { name = "Uldaman quest giver", points = { handIn } } },
          }
        end,
        getQuestSnapshot = function() return snapshot end,
        displayTitle = function() return "Uldaman task" end,
        candidatePoint = function(point) return point end,
        getObjectiveData = function() return { { Type = "object" } } end,
        dungeonEntrancePoints = function() return {} end,
        questXPReward = function() return 100, 40 end,
        questXPDetail = function() return "100 XP" end,
      })
    Harness.assertNotNil(stops, collectionError)
    Harness.assertEqual(0, missing)
    local objectiveStop
    for _, stop in ipairs(stops) do
      if stop.kind == "objective" then objectiveStop = stop end
    end
    Harness.assertNotNil(objectiveStop)
    Harness.assertEqual("dungeon:ulda", objectiveStop.dungeonRegion.regionKey)
    Harness.assertEqual("Uldaman", objectiveStop.dungeonRegion.dungeonName)
    Harness.assertNil(objectiveStop.requiredStopKeys)
  end)

  Harness.test("unmapped objectives use only same-quest objective locations", function()
    local library = {}
    loadAddonChunk("QuestObjectiveRules.lua", library)
    loadAddonChunk("QuestStopCollector.lua", library)
    local rules = library.QuestObjectiveRules
    local bossPoint = {
      c = 0, x = 120, y = 30, zone = 101, mx = 0.4, my = 0.5,
      targetName = "Other objective target", recordID = 123,
    }
    local handIn = { c = 0, x = 500, y = 500 }
    local plans = {
      [10] = {
        goals = {
          { kind = "npc", id = 1, label = "Defeat boss",
            points = { bossPoint } },
          { kind = "npc", id = 2, label = "Defeat patrol",
            points = { { c = 0, x = 300, y = 60, targetName = "Patrol" } } },
        },
        turnIns = { { name = "Quest giver", points = { handIn } } },
      },
      [11] = { goals = {}, turnIns = {} },
    }
    local snapshots = {
      [10] = { onQuest = true, objectives = {
        { index = 1, key = "a", kind = "monster", text = "Defeat boss",
          current = 1, required = 1, numFulfilled = 1, numRequired = 1,
          finished = true },
        { index = 2, key = "b", kind = "item", text = "Collect the loot",
          current = 0, required = 1, numFulfilled = 0, numRequired = 1 },
        { index = 3, key = "d", kind = "monster", text = "Defeat patrol",
          current = 0, required = 1, numFulfilled = 0, numRequired = 1 },
      } },
      [11] = { onQuest = true, objectives = {
        { index = 1, key = "c", kind = "item", text = "Unrelated loot",
          current = 0, required = 1, numFulfilled = 0, numRequired = 1 },
      } },
    }
    local stops, missing, err, unmapped = library.QuestStopCollector.Collect(
      { 10, 11 }, {}, {
        getQuestTaskData = function(id) return plans[id] end,
        getQuestSnapshot = function(id) return snapshots[id] end,
        displayTitle = function(id) return "Quest " .. id end,
        candidatePoint = rules.CandidatePoint,
        getObjectiveData = function() return nil end,
        questXPReward = function() return 0, 10 end,
        questXPDetail = function() return "0 XP" end,
      })
    Harness.assertNotNil(stops, err)
    local loot, patrol, turnIn
    for _, stop in ipairs(stops) do
      if stop.questID == 10 and stop.kind == "objective"
        and stop.questObjectiveIndex == 2 then loot = stop end
      if stop.questID == 10 and stop.kind == "objective"
        and stop.questObjectiveIndex == 3 then patrol = stop end
      if stop.questID == 10 and stop.kind == "turnin" then turnIn = stop end
    end
    Harness.assertNil(loot,
      "an objective without its own location must not borrow a sibling location")
    Harness.assertNotNil(patrol)
    Harness.assertNil(patrol.assumedSiblingObjective)
    Harness.assertEqual("Patrol", patrol.points[1].targetName)
    Harness.assertNil(turnIn,
      "a hand-in must remain unresolved while an objective has no routeable location")
    local unresolvedLoot
    for _, row in ipairs(unmapped) do
      if row.task and row.task.questID == 10
        and row.task.questObjectiveIndex == 2 then
        unresolvedLoot = row
      end
    end
    Harness.assertNotNil(unresolvedLoot,
      "the unresolved objective remains visible for location-resolution work")
    Harness.assertNil(unresolvedLoot.task.assumedSiblingObjective)
    local unresolvedTurnIn
    for _, row in ipairs(unmapped) do
      if row.task and row.task.questID == 10 and row.task.kind == "turnin" then
        unresolvedTurnIn = row
      end
    end
    Harness.assertNotNil(unresolvedTurnIn,
      "the dependent hand-in remains visible instead of hiding the missing location")
    local unrelated
    for _, row in ipairs(unmapped) do
      if row.task and row.task.questID == 11
        and row.task.kind == "objective" then unrelated = row end
    end
    Harness.assertNotNil(unrelated, "another quest cannot supply the fallback")
    Harness.assertTrue(missing > 0)
  end)

  Harness.test("shared item progress uses only the supplied count and objective", function()
    local isolated = {}
    loadAddonChunk("QuestObjectiveRules.lua", isolated)
    local goal = { kind = "item", id = 6010, count = 4 }
    local objective = { current = 2, required = 3 }
    local count, required, satisfied = isolated.QuestObjectiveRules.ItemProgress(
      goal, objective, 1)
    Harness.assertEqual(2, count)
    Harness.assertEqual(3, required)
    Harness.assertFalse(satisfied)
    count, required, satisfied = isolated.QuestObjectiveRules.ItemProgress(goal, objective, 3)
    Harness.assertEqual(3, count)
    Harness.assertTrue(satisfied)
  end)

  Harness.test("world-object item sources are used only when nothing else supplies the item", function()
    local isolated = {}
    loadAddonChunk("QuestObjectiveRules.lua", isolated)
    local itemCandidates = isolated.QuestObjectiveRules.ItemSourceCandidates
    -- Silver Bar (quest 2199): QuestieDB lists only chests, but it is auctionable.
    local chest = { c = 0, x = 10, y = 20, targetName = "Battered Chest" }
    local silverBar = {
      questieObjectDropPoints = { chest },
      auctionHousePoints = { { c = 0, x = 50, y = 50, targetName = "Auctioneer" } },
    }
    local all = { "auctionHouse", "farming", "crafting" }
    local points = itemCandidates(silverBar, all,
      { { c = 0, x = 10, y = 20, targetName = "Battered Chest" } })
    Harness.assertEqual(1, #points, "the catalog's copy of the chest is dropped too")
    Harness.assertEqual("auctionHouse", points[1].itemSourceCategory)

    local mobDrop = { questieObjectDropPoints = { chest },
      questieMobDropPoints = { { c = 0, x = 30, y = 40 } } }
    points = itemCandidates(mobDrop, all)
    Harness.assertEqual(1, #points)
    Harness.assertEqual(30, points[1].x, "mob drops win over chests")

    points = itemCandidates({ questieObjectDropPoints = { chest } }, all, { chest })
    Harness.assertEqual(1, #points, "a chest-only item still has a location")
    Harness.assertEqual("farming", points[1].itemSourceCategory)
    points = itemCandidates({ questieObjectDropPoints = { chest } }, {})
    Harness.assertEqual(0, #points, "no selected source disables object fallbacks")
  end)

  Harness.test("task icons vary by quest objective kind", function()
    local iconForStep = ToDo.QuestRoute.IconForStep
    Harness.assertEqual("Interface\\Icons\\INV_Sword_04",
      iconForStep({ kind = "objective", objectiveTaskType = "kill" }))
    Harness.assertEqual("Interface\\Icons\\INV_Misc_Bag_08",
      iconForStep({ kind = "objective", objectiveTaskType = "collect" }))
    Harness.assertEqual("Interface\\Icons\\INV_Misc_Map_01",
      iconForStep({ kind = "objective" }),
      "unclassified objectives keep the generic objective icon")
    Harness.assertEqual("Interface\\GossipFrame\\AvailableQuestIcon",
      iconForStep({ kind = "availableQuest" }),
      "non-objective task icons remain unchanged")
  end)

  Harness.test("legacy quest logs provide titles, completion, and objective progress", function()
    local legacyClient = {
      GetNumQuestLogEntries = function() return 2 end,
      GetQuestLogTitle = function(index)
        if index == 1 then
          return "Header", 0, 0, true, false, nil, nil, nil
        end
        return "Old Quest", 10, 0, false, false, true, 0, 8401
      end,
      GetNumQuestLeaderBoards = function(index) return index == 2 and 1 or 0 end,
      GetQuestLogLeaderBoard = function(objectiveIndex, questIndex)
        Harness.assertEqual(1, objectiveIndex)
        Harness.assertEqual(2, questIndex)
        return "Kill 2 gnolls", "monster", false
      end,
    }
    local previousClient = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", legacyClient)
    local callOK, snapshot, snapshotError = pcall(
      ToDo.QuestRoute.QuestLogSnapshot, 8401, { goals = {} })
    ToDo.Ports.Set("wow", previousClient)
    Harness.assertTrue(callOK, snapshot)
    Harness.assertTrue(type(snapshot) == "table", snapshotError)
    Harness.assertEqual("Old Quest", snapshot.title)
    Harness.assertTrue(snapshot.onQuest)
    Harness.assertTrue(snapshot.complete)
    Harness.assertEqual("Kill 2 gnolls", snapshot.objectives[1].text)
    Harness.assertEqual("monster", snapshot.objectives[1].kind)
    Harness.assertFalse(snapshot.objectives[1].finished)
  end)

  Harness.test("objective candidate locations cluster within 50 yards by default", function()
    local anchor = { c = 0, x = 0, y = 0, name = "anchor" }
    local nearby = { c = 0, x = 50, y = 0, name = "nearby" }
    local chained = { c = 0, x = 100, y = 0, name = "chained" }
    local otherContinent = { c = 1, x = 50, y = 0, name = "other continent" }
    local representatives = objectiveAPI.ClusterPoints({
      anchor, nearby, chained, otherContinent,
    })
    local selected = {}
    for _, point in ipairs(representatives) do selected[point] = true end

    Harness.assertEqual(3, #representatives)
    Harness.assertTrue(selected[anchor] or selected[nearby])
    Harness.assertTrue(selected[chained])
    Harness.assertTrue(selected[otherContinent])
  end)

  Harness.test("objective clustering radius is configurable and can be disabled", function()
    local anchor = { c = 0, x = 0, y = 0 }
    local nearby = { c = 0, x = 75, y = 0 }

    Harness.assertEqual(50, objectiveAPI.NormalizeClusterRadius(nil))
    Harness.assertEqual(0, objectiveAPI.NormalizeClusterRadius(-5))
    Harness.assertEqual(1000, objectiveAPI.NormalizeClusterRadius(1200))
    Harness.assertEqual(2, #objectiveAPI.ClusterPoints({ anchor, nearby }))
    Harness.assertEqual(1, #objectiveAPI.ClusterPoints({ anchor, nearby }, 100))
    Harness.assertEqual(2, #objectiveAPI.ClusterPoints({ anchor, nearby }, 0))
  end)

  Harness.test("bag changes update item-objective completion thresholds", function()
    local goal = { kind = "item", id = 6010, count = 2 }
    local objective = { current = 0, required = 2 }

    local count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(0, count)
    Harness.assertEqual(2, required)
    Harness.assertFalse(satisfied)

    player:SetBagCount(6010, 1)
    count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(1, count)
    Harness.assertEqual(2, required)
    Harness.assertFalse(satisfied)

    player:SetBagCount(6010, 2)
    count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(2, count)
    Harness.assertTrue(satisfied)
  end)

  Harness.test("item objective progress reads the current bag count", function()
    local traceState = ToDo.RouteEventTraceState
    local previousSnapshot = traceState.bagInventorySnapshot
    local previousGetItemCount = player.GetItemCount
    local liveCount = 5
    player.GetItemCount = function() return liveCount end
    traceState.bagInventorySnapshot = { [6010] = 5 }

    local goal = { kind = "item", id = 6010, count = 6 }
    local objective = { current = 5, required = 6 }
    local count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(5, count)
    Harness.assertEqual(6, required)
    Harness.assertFalse(satisfied)

    traceState.bagInventorySnapshot = { [6010] = 5 }
    liveCount = 6
    count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(6, count)
    Harness.assertEqual(6, required)
    Harness.assertTrue(satisfied)

    traceState.bagInventorySnapshot = previousSnapshot
    player.GetItemCount = previousGetItemCount
  end)

  Harness.test("quest objective completion supports structured and textual progress", function()
    Harness.assertTrue(objectiveAPI.IsComplete({ finished = true }))
    Harness.assertTrue(objectiveAPI.IsComplete({ current = 3, required = 3 }))
    Harness.assertTrue(objectiveAPI.IsComplete({ text = "Items: 2/2" }))
    Harness.assertFalse(objectiveAPI.IsComplete({ current = 1, required = 2 }))
    Harness.assertFalse(objectiveAPI.IsComplete({ text = "Items: 1/2" }))
  end)

  Harness.test("quest objective labels refresh embedded counters from live progress", function()
    local label, progress = objectiveAPI.Details({
      text = "Defeat 0/5 enemies",
      current = 3,
      required = 5,
    })
    Harness.assertEqual("Defeat 3/5 enemies", label)
    Harness.assertNil(progress,
      "the inline counter should not be duplicated as a separate progress string")

    label, progress = objectiveAPI.Details({
      text = "Collect the tokens",
      current = 2,
      required = 5,
    })
    Harness.assertEqual("Collect the tokens", label)
    Harness.assertEqual("2/5", progress)
  end)

  Harness.test("partial quest progress refreshes inline counters without duplication", function()
    local step = {
      kind = "objective",
      questID = 94843,
      questObjectiveIndex = 1,
      objectiveText = "0.1 0/5 Sapling planted",
      objectiveCurrent = 0,
      objectiveRequired = 5,
      progressText = "4/5",
    }
    local updated, _, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
      { step, { kind = "objective", questID = 1022 } }, 1, {
        status = "progress",
        expected = { type = "completeQuestObjective" },
        actual = { current = 4, required = 5 },
      })
    Harness.assertTrue(applied)
    Harness.assertEqual("0.1 4/5 Sapling planted", updated[1].objectiveText)
    Harness.assertNil(updated[1].progressText,
      "progress already included in the objective label is not duplicated")
    Harness.assertEqual(1022, updated[2].questID)
  end)

  Harness.test("unchanged quest objective progress does not replace the route", function()
    local step = {
      kind = "objective",
      questID = 48,
      questObjectiveIndex = 1,
      objectiveText = "Find the spring",
      objectiveCurrent = 0,
      objectiveRequired = 1,
      progressText = "0/1",
    }
    local route = { step, { kind = "objective", questID = 1022 } }
    local updated, nextIndex, applied =
      ToDo.RouteActionConfirmation.ApplyToRoute(route, 1, {
        status = "progress",
        expected = { type = "completeQuestObjective" },
        actual = {
          current = 0,
          required = 1,
          text = "Find the spring",
        },
      })

    Harness.assertFalse(applied)
    Harness.assertEqual(route, updated)
    Harness.assertEqual(1, nextIndex)
  end)

  Harness.test("partial progress updates a matching non-first quest task in place", function()
    local first = {
      kind = "objective",
      questID = 94678,
      questObjectiveIndex = 1,
      objectiveText = "0/8 Redridge Mystics",
      objectiveCurrent = 0,
      objectiveRequired = 8,
    }
    local second = {
      kind = "objective",
      questID = 94678,
      questObjectiveIndex = 2,
      objectiveText = "0/8 Redridge Trappers",
      objectiveCurrent = 0,
      objectiveRequired = 8,
    }
    local route = { first, second, { kind = "objective", questID = 2000 } }
    local updated, count, applied =
      ToDo.RouteActionConfirmation.ApplyPartialObjectiveProgress(route, {
        addedQuestIDs = {},
        removedQuestIDs = {},
        changedQuestIDs = { [94678] = true },
        quests = {},
        objectives = {{
          questID = 94678,
          objectiveID = 2,
          previous = {
            type = "monster", text = "0/8 Redridge Trappers",
            numFulfilled = 0, numRequired = 8, finished = false,
          },
          current = {
            type = "monster", text = "1/8 Redridge Trappers",
            numFulfilled = 1, numRequired = 8, finished = false,
          },
        }},
      })

    Harness.assertTrue(applied)
    Harness.assertEqual(1, count)
    Harness.assertEqual(3, #updated)
    Harness.assertEqual(first, updated[1], "the unrelated first task is preserved")
    Harness.assertEqual("1/8 Redridge Trappers", updated[2].objectiveText)
    Harness.assertEqual(1, updated[2].objectiveCurrent)
    Harness.assertEqual(2000, updated[3].questID)
    Harness.assertEqual("0/8 Redridge Trappers", second.objectiveText,
      "the existing route snapshot is not mutated")
  end)

  Harness.test("partial objective update rejects completion and unrelated text changes", function()
    local step = {
      kind = "objective",
      questID = 94678,
      questObjectiveIndex = 2,
      objectiveText = "0/8 Redridge Trappers",
      objectiveCurrent = 0,
      objectiveRequired = 8,
    }
    local base = {
      addedQuestIDs = {},
      removedQuestIDs = {},
      changedQuestIDs = { [94678] = true },
      quests = {},
      objectives = {{
        questID = 94678,
        objectiveID = 2,
        previous = {
          type = "monster", text = "0/8 Redridge Trappers",
          numFulfilled = 0, numRequired = 8, finished = false,
        },
        current = {
          type = "monster", text = "8/8 Redridge Trappers",
          numFulfilled = 8, numRequired = 8, finished = true,
        },
      }},
    }
    local unchanged, _, applied =
      ToDo.RouteActionConfirmation.ApplyPartialObjectiveProgress({ step }, base)
    Harness.assertFalse(applied, "completed objectives must use the existing refresh path")
    Harness.assertEqual(step, unchanged[1])

    base.objectives[1].current = {
      type = "monster", text = "1/8 A different objective",
      numFulfilled = 1, numRequired = 8, finished = false,
    }
    unchanged, _, applied =
      ToDo.RouteActionConfirmation.ApplyPartialObjectiveProgress({ step }, base)
    Harness.assertFalse(applied, "non-counter text changes must use the existing refresh path")
    Harness.assertEqual(step, unchanged[1])
  end)

  Harness.test("partial progress accepts labels that show a count without a fraction", function()
    local step = {
      kind = "objective",
      questID = 95792,
      questObjectiveIndex = 1,
      objectiveText = "Cinderscale Whelps slain: 0",
      objectiveCurrent = 0,
      objectiveRequired = 8,
    }
    local updated, _, applied =
      ToDo.RouteActionConfirmation.ApplyPartialObjectiveProgress({ step }, {
        addedQuestIDs = {},
        removedQuestIDs = {},
        changedQuestIDs = { [95792] = true },
        quests = {},
        objectives = {{
          questID = 95792,
          objectiveID = 1,
          previous = {
            type = "monster", text = "Cinderscale Whelps slain: 0",
            numFulfilled = 0, numRequired = 8, finished = false,
          },
          current = {
            type = "monster", text = "Cinderscale Whelps slain: 1",
            numFulfilled = 1, numRequired = 8, finished = false,
          },
        }},
      })

    Harness.assertTrue(applied)
    Harness.assertEqual("Cinderscale Whelps slain: 1", updated[1].objectiveText)
    Harness.assertEqual("1/8", updated[1].progressText)
  end)

  Harness.test("confirmed route actions mutate tasks before reordering remaining stops", function()
    local confirmation = ToDo.RouteActionConfirmation
    local client
    local questLog = {
      GetNumQuestLogEntries = function()
        return client.actionState.activeQuests[101] and 1 or 0
      end,
      GetInfo = function(index)
        if index ~= 1 or not client.actionState.activeQuests[101] then return nil end
        return { questID = 101, isHeader = false }
      end,
      GetQuestObjectives = function(questID)
        local objective = client.actionState.questObjectives[questID][1]
        return {{
          type = "monster",
          text = "Defeat two targets",
          numFulfilled = objective.current,
          numRequired = objective.required,
          finished = objective.complete,
        }}
      end,
      IsComplete = function(questID)
        return client.actionState.questReadyToTurnIn[questID] == true
      end,
    }
    client = fixtures.FakeWoWClient.new({
      quests = { [101] = true },
      questObjectives = {
        [101] = { [1] = { current = 0, required = 2, complete = false } },
      },
      api = { C_QuestLog = questLog },
    })
    local tracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    local firedEvent
    client:On("QUEST_WATCH_UPDATE", function(eventName)
      firedEvent = eventName
    end)
    client:ApplyAction({
      type = "completeQuestObjective",
      questID = 101,
      objectiveID = 1,
      required = 2,
    })
    Harness.assertEqual("QUEST_WATCH_UPDATE", firedEvent)
    local changed, diff = tracker:Observe(client)
    Harness.assertTrue(changed)
    local step = {
      kind = "objective",
      questID = 101,
      questObjectiveIndex = 1,
      objectiveCurrent = 0,
      objectiveRequired = 2,
    }
    local result = confirmation.ObserveQuest(
      step, firedEvent, 101, diff, tracker.snapshot)
    result.actual.questComplete = true
    local route, _, applied = confirmation.ApplyToRoute({
      step,
      { kind = "turnin", questID = 101, futureTurnIn = true },
      {
        kind = "objective",
        questID = 202,
        questObjectiveIndex = 1,
        points = { { c = 0, x = 10, y = 0 } },
      },
    }, 1, result, {
      { kind = "turnin", questID = 101, points = { { c = 0, x = 100, y = 0 } } },
    })
    Harness.assertTrue(applied)
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertNil(route[1].futureTurnIn)
    Harness.assertEqual("objective", route[2].kind)
    local remaining, _, removed = confirmation.ApplyToRoute({
      step,
      { kind = "objective", questID = 202 },
    }, 1, result)
    Harness.assertTrue(removed)
    Harness.assertEqual(1, #remaining)
    Harness.assertEqual(202, remaining[1].questID)

    local ordered = ToDo.RouteOrdering.ReorderAfterAction(
      route, { c = 0, x = 0, y = 0 }, {}, result,
      function(from, to) return math.abs(from.x - to.x) + math.abs(from.y - to.y) end)
    Harness.assertEqual(202, ordered[1].questID)
    Harness.assertEqual(101, ordered[2].questID)

    local unchanged, _, mismatchApplied = confirmation.ApplyToRoute(
      route, 1, { status = "mismatch" })
    Harness.assertFalse(mismatchApplied)
    Harness.assertEqual(route, unchanged)
    Harness.assertTrue(ToDo.RouteEventPolicy.ShouldRefresh(
      "QUEST_WATCH_UPDATE", { questSources = true }, true, diff))
    Harness.assertFalse(ToDo.RouteEventPolicy.ShouldRefresh(
      "QUEST_WATCH_UPDATE", { questSources = true }, true, diff, true),
      "in-place route reconciliation suppresses duplicate source evaluation")
  end)

  Harness.test("turn-in confirmation advances a known route only after the quest log changes", function()
    local client = fixtures.FakeWoWClient.new({
      quests = { [101] = true },
      questObjectives = {
        [101] = { [1] = {
          text = "Defeat two targets",
          current = 2,
          required = 2,
          complete = true,
        } },
      },
      questReadyToTurnIn = { [101] = true },
    })
    local tracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))
    local route = {
      { kind = "turnin", questID = 101 },
      { kind = "objective", questID = 202, questObjectiveIndex = 1 },
    }
    local generation, buildCount, sortCount, handledCount = 0, 0, 0, 0
    local lifecycle = {}
    function lifecycle:ScheduleRefresh()
      generation = generation + 1
      return generation
    end
    function lifecycle:IsRefreshCurrent(value) return value == generation end
    function lifecycle:TakePendingRefresh() return nil end
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = ToDo.RouteEventPolicy,
      enabled = function()
        return { questSources = true, availableQuests = true }
      end,
      canRun = function() return true end,
      isBuilding = function() return false end,
      after = function(_, callback) callback(); return true end,
      build = function()
        buildCount = buildCount + 1
        table.sort(route, function(first, second)
          return tostring(first.kind) < tostring(second.kind)
        end)
        sortCount = sortCount + 1
      end,
    })

    local turnInResult
    client:On("QUEST_TURNED_IN", function(eventName, questID)
      local changed, diff = tracker:ObserveEvent(eventName, client, questID)
      local result = ToDo.RouteActionConfirmation.ObserveQuest(
        route[1], eventName, questID, diff, tracker.snapshot)
      turnInResult = result
      local routeActionHandled = false
      if result and result.status == "confirmed" then
        local updatedRoute, _, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
          route, 1, result)
        if applied then
          route = updatedRoute
          routeActionHandled = true
          handledCount = handledCount + 1
        end
      end
      if not routeActionHandled then
        coordinator:OnEvent(eventName, false, "Quest turned in", changed, diff)
      end
    end)

    client:Emit("QUEST_TURNED_IN", 101)

    Harness.assertEqual(0, handledCount)
    Harness.assertNil(turnInResult)
    Harness.assertEqual(2, #route)
    client:TurnInQuest(101)

    Harness.assertEqual(1, handledCount)
    Harness.assertEqual("confirmed", turnInResult.status)
    Harness.assertFalse(turnInResult.actual.questLogStillActive)
    Harness.assertEqual(0, buildCount)
    Harness.assertEqual(0, sortCount)
    Harness.assertEqual(1, #route)
    Harness.assertEqual("objective", route[1].kind)
    Harness.assertEqual(202, route[1].questID)
  end)

  Harness.test("completing the first known quest objective advances its planned hand-in without rebuilding", function()
    local client = fixtures.FakeWoWClient.new({
      quests = { [101] = true },
      questObjectives = {
        [101] = { [1] = {
          text = "Defeat two targets",
          current = 0,
          required = 2,
          complete = false,
        } },
      },
    })
    local tracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
    Harness.assertTrue(tracker:Prime(client))

    local route = {
      {
        kind = "objective",
        questID = 101,
        questObjectiveIndex = 1,
        objectiveCurrent = 0,
        objectiveRequired = 2,
        routeKey = "quest-objective:101:1",
      },
      {
        kind = "turnin",
        questID = 101,
        routeKey = "quest-turnin:101",
        futureTurnIn = true,
      },
      { kind = "objective", questID = 202, questObjectiveIndex = 1 },
    }
    local generation, buildCount, sortCount, handledCount = 0, 0, 0, 0
    local lifecycle = {}
    function lifecycle:ScheduleRefresh()
      generation = generation + 1
      return generation
    end
    function lifecycle:IsRefreshCurrent(value) return value == generation end
    function lifecycle:TakePendingRefresh() return nil end
    local coordinator = ToDo.RouteRefreshCoordinator.New({
      lifecycle = lifecycle,
      policy = ToDo.RouteEventPolicy,
      enabled = function()
        return { questSources = true, availableQuests = true }
      end,
      canRun = function() return true end,
      isBuilding = function() return false end,
      after = function(_, callback) callback(); return true end,
      build = function()
        buildCount = buildCount + 1
        table.sort(route, function(first, second)
          return tostring(first.kind) < tostring(second.kind)
        end)
        sortCount = sortCount + 1
      end,
    })

    local function onQuestEvent(eventName)
      local changed, diff = tracker:Observe(client)
      local result = ToDo.RouteActionConfirmation.ObserveQuest(
        route[1], eventName, nil, diff, tracker.snapshot)
      local routeActionHandled = false
      if result then
        local updatedRoute, _, applied = ToDo.RouteActionConfirmation.ApplyToRoute(
          route, 1, result, {
            { kind = "turnin", questID = 101, routeKey = "quest-turnin:101" },
          })
        if applied then
          route = updatedRoute
          routeActionHandled = true
          handledCount = handledCount + 1
        end
      end
      if not routeActionHandled then
        coordinator:OnEvent(eventName, false, "Quest objective completed", changed, diff)
      end
    end

    client:On("QUEST_WATCH_UPDATE", onQuestEvent)
    client:On("QUEST_LOG_UPDATE", onQuestEvent)
    client:ApplyAction({
      type = "completeQuestObjective",
      questID = 101,
      objectiveID = 1,
      required = 2,
    })

    Harness.assertEqual(1, handledCount)
    Harness.assertEqual(0, buildCount)
    Harness.assertEqual(0, sortCount)
    Harness.assertEqual(2, #route)
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertEqual(101, route[1].questID)
    Harness.assertNil(route[1].futureTurnIn)
    Harness.assertEqual("objective", route[2].kind)
    Harness.assertEqual(202, route[2].questID)
  end)

  Harness.test("completing a quest upgrades its planned hand-in without duplicating it", function()
    local confirmation = ToDo.RouteActionConfirmation
    local route, nextIndex, applied = confirmation.ApplyToRoute({
      { kind = "objective", questID = 101, questObjectiveIndex = 1 },
      {
        kind = "turnin",
        questID = 101,
        futureTurnIn = true,
        requiredStopKeys = { "quest-objective:101:1:1" },
      },
      { kind = "objective", questID = 202, questObjectiveIndex = 1 },
    }, 1, {
      status = "confirmed",
      expected = { type = "completeQuestObjective", questID = 101 },
    }, {
      { kind = "turnin", questID = 101, routeKey = "quest-turnin:101" },
    })

    Harness.assertTrue(applied)
    Harness.assertEqual(1, nextIndex)
    Harness.assertEqual(2, #route)
    Harness.assertEqual("turnin", route[1].kind)
    Harness.assertNil(route[1].futureTurnIn)
    Harness.assertEqual("quest-turnin:101", route[1].routeKey)
    Harness.assertEqual(202, route[2].questID)
  end)

  Harness.test("target button tries each safe mob name in order", function()
    local names = ToDo.Targeting.NamesForStep({
      point = { targetName = "Crag Crawler" },
      mobTargetNames = {
        "Murloc",
        "Crag Crawler",
        "Gnoll; /stopmacro",
        "Bandit\n/run",
        "Worgen",
      },
      mobTargetName = "Murloc",
    })
    Harness.assertEqual(3, #names)
    Harness.assertEqual("Crag Crawler", names[1])
    Harness.assertEqual("Murloc", names[2])
    Harness.assertEqual("Worgen", names[3])

    local macroText, triedNames = ToDo.Targeting.MacroText(names)
    Harness.assertEqual("/cleartarget\n/targetexact Crag Crawler\n"
      .. "/targetexact [noexists][dead] Murloc\n"
      .. "/targetexact [noexists][dead] Worgen\n"
      .. "/cleartarget [dead]", macroText)
    Harness.assertEqual(3, #triedNames)
  end)

  Harness.test("target macro includes every enemy available for the focused objective", function()
    local names = ToDo.Targeting.NamesForStep({
      point = { targetName = "Selected Wolf", locationEntityType = "enemy" },
      routeCandidates = {
        { targetName = "Selected Wolf", locationEntityType = "enemy" },
        { targetName = "Alternate Wolf", locationEntityType = "enemy" },
        { targetName = "Quest Chest", locationEntityType = "object" },
        { targetName = "Nearby Guard", locationEntityType = "npc" },
      },
    })
    Harness.assertEqual("Selected Wolf,Alternate Wolf", table.concat(names, ","))
    local macroText = ToDo.Targeting.MacroText(names)
    Harness.assertStringContains(macroText, "/targetexact Selected Wolf")
    Harness.assertStringContains(macroText, "Alternate Wolf")
    Harness.assertNil(macroText:find("Quest Chest", 1, true))
    Harness.assertNil(macroText:find("Nearby Guard", 1, true))

    names = ToDo.Targeting.NamesForStep({
      points = { { targetName = "Alternate Bear", locationEntityType = "enemy" } },
    })
    Harness.assertEqual("Alternate Bear", table.concat(names, ","))
  end)

  Harness.test("target macro follows a provisional route during BnB search", function()
    local step = { mobTargetNames = { "Venture Co. Agent" } }
    local provisionalRoute = { step, routeBuildProvisional = true }
    local names = ToDo.Targeting.NamesForRoute(provisionalRoute, 1, true)
    Harness.assertEqual(1, #names)
    Harness.assertEqual("Venture Co. Agent", names[1])

    local unfinishedRoute = { step }
    Harness.assertEqual(0, #ToDo.Targeting.NamesForRoute(unfinishedRoute, 1, true),
      "do not target from an old route before a provisional route is available")
  end)

  Harness.test("target macro includes actionable nearby upcoming mobs and NPCs", function()
    local function point(x, name, continent)
      return { c = continent or 0, x = x, y = 0, targetName = name,
        locationEntityType = "npc" }
    end
    local route = {
      { kind = "availableQuest", point = point(900, "Current") },
      { kind = "objective", questID = 2,
        point = { c = 0, x = 100, y = 0, targetName = "Wolf", locationEntityType = "enemy" },
        mobTargetName = "Wolf" },
      { kind = "availableQuest", questID = 3, point = point(150, "Giver") },
      { kind = "turnin", questID = 4, point = point(200, "Finisher") },
      { kind = "availableQuest", questID = 5, point = point(20, "Future"),
        requiredStopKeys = { "blocked" } },
      { kind = "objective", questID = 6, point = point(10, "Future mob"),
        mobTargetName = "Future mob", futureUntilAccepted = true },
      { kind = "availableQuest", questID = 7, point = point(401, "Too far") },
      { kind = "availableQuest", questID = 8, point = point(10, "Other continent", 1) },
      { kind = "turnin", questID = 9, point = point(30, "Not ready") },
      { kind = "objective", questID = 10, routeKey = "blocked",
        point = point(50, "Done mob"), mobTargetName = "Done mob",
        objectiveSatisfied = true },
      { kind = "availableQuest", questID = 11, point = point(400, "Boundary") },
      { kind = "availableQuest", questID = 12, point = point(5, "Beyond window") },
    }
    -- A pending prerequisite may be farther down than the target's search window.
    route[13] = { routeKey = "blocked", kind = "objective" }
    local available = { [3] = true, [5] = true, [7] = true, [8] = true,
      [11] = true, [12] = true }
    local projection = { availability = { available = available },
      state = { activeQuests = { [2] = true, [4] = true, [9] = true } } }
    local function snapshot(id)
      if id == 2 or id == 9 then return { onQuest = true, complete = false } end
      if id == 4 then return { onQuest = true, complete = true } end
      return { onQuest = false, complete = false }
    end
    local names = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(0, "Player"), projection, snapshot)
    Harness.assertEqual("Current,Wolf,Giver,Finisher,Boundary", table.concat(names, ","))
    local macro = ToDo.Targeting.MacroText(names)
    Harness.assertStringContains(macro, "/targetexact Current")
    Harness.assertStringContains(macro, "Wolf")
    Harness.assertStringContains(macro, "Giver")
    Harness.assertTrue(#macro <= 255)
  end)

  Harness.test("target macro keeps nearby targets within the focused quest", function()
    local function point(x, name)
      return { c = 0, x = x, y = 0, targetName = name,
        locationEntityType = "enemy" }
    end
    local route = {
      { kind = "objective", questID = 20, routeKey = "quest-20-focused",
        point = point(0, "Focused wolf"), mobTargetName = "Focused wolf" },
      { kind = "objective", questID = 21, routeKey = "quest-21",
        point = point(10, "Other quest wolf"), mobTargetName = "Other quest wolf" },
      { kind = "objective", questID = 20, routeKey = "quest-20-next",
        point = point(20, "Same quest wolf"), mobTargetName = "Same quest wolf" },
    }
    local projection = { state = { activeQuests = { [20] = true, [21] = true } } }
    local names = ToDo.Targeting.NamesForRoute(route, 1, false,
      { c = 0, x = 0, y = 0 }, projection, function(questID)
        return { onQuest = questID == 20 or questID == 21, complete = false }
      end)
    Harness.assertEqual("Focused wolf,Same quest wolf", table.concat(names, ","))
  end)

  Harness.test("target macro uses nearby spawn identity and current quest state", function()
    local function point(x, name, entity)
      return { c = 0, x = x, y = 0, targetName = name,
        locationEntityType = entity }
    end
    local route = {
      { kind = "objective", futureUntilAccepted = true, point = point(0, "Blocked", "enemy") },
      { kind = "objective", questID = 20, point = point(600, "Far wolf", "enemy"),
        routeCandidates = {
          point(600, "Far wolf", "enemy"), point(50, "Nearby wolf", "enemy"),
          point(60, "Nearby wolf", "enemy"), point(30, "Crate", "object"),
        } },
      { kind = "availableQuest", questID = 21, point = point(40, "Chest", "object") },
      { kind = "availableQuest", questID = 22, point = point(30, "Not available", "npc") },
      { kind = "availableQuest", questID = 23, point = point(500, "Far giver", "npc"),
        routeCandidates = { point(80, "Near giver", "npc") } },
      { kind = "objective", questID = 24, preQuestCollectible = true,
        point = point(10, "Completed drop", "enemy") },
      { kind = "objective", questID = 25,
        point = point(10, "Dungeon mob", "enemy") },
      { kind = "objective", questID = 26, questObjectiveIndex = 1,
        point = point(10, "Finished objective", "enemy") },
      { kind = "objective", questID = 27,
        point = point(10, "Unknown quest state", "enemy") },
    }
    route[7].point.questieDungeonEntrance = true
    local projection = { availability = { available = { [21] = true, [23] = true } },
      state = { activeQuests = { [20] = true, [25] = true },
        completedQuests = { [24] = true } } }
    local function snapshot(id)
      if id == 26 then
        return { onQuest = true, complete = false, objectives = { { finished = true } } }
      end
      if id == 27 then return nil, "quest log unavailable" end
      return { onQuest = id == 20 or id == 25, complete = false }
    end
    local names = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(0, "Player", "npc"), projection, snapshot)
    Harness.assertEqual("Nearby wolf,Near giver", table.concat(names, ","))
    local farNames = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(1000, "Player", "npc"), projection, snapshot)
    Harness.assertEqual("Far wolf", table.concat(farNames, ","))
    projection.availability = nil
    names = ToDo.Targeting.NamesForRoute(route, 1, false,
      point(0, "Player", "npc"), projection, snapshot)
    Harness.assertEqual("Nearby wolf", table.concat(names, ","))
  end)

  Harness.test("target button clears stale targets without a saved tar macro", function()
    local targeting = ToDo.Targeting
    local oldButton, oldBody, oldSync = targeting.button, targeting.buttonBody,
      targeting.SyncSavedMacro
    local oldWatcher, oldWatcherOnUpdate, oldWatcherActive =
      targeting.watcher, targeting.watcherOnUpdate, targeting.watcherActive
    local oldDiagnostic, oldPosition = ToDo.LogDiagnostic, ToDo.WorldContext.Player
    local oldPositionError, oldMacroError = targeting.lastPositionError,
      targeting.lastMacroSyncError
    local button = {}
    function button:SetAttribute(key, value) self[key] = value end
    local ok, failure = pcall(function()
      targeting.button, targeting.buttonBody = button, "old target"
      targeting.SyncSavedMacro = function() return false, 'No macro named "tar".' end
      ToDo.LogDiagnostic = function() end
      ToDo.WorldContext.Player = function() return { c = 0, x = 0, y = 0 } end
      targeting.UpdateSavedMacro()
      Harness.assertEqual("/stopmacro", button.macrotext)
    end)
    targeting.button, targeting.buttonBody, targeting.SyncSavedMacro = oldButton, oldBody, oldSync
    targeting.watcher, targeting.watcherOnUpdate, targeting.watcherActive =
      oldWatcher, oldWatcherOnUpdate, oldWatcherActive
    if oldWatcher and type(oldWatcher.SetScript) == "function" then
      oldWatcher:SetScript("OnUpdate",
        oldWatcherActive and oldWatcherOnUpdate or nil)
    end
    ToDo.LogDiagnostic, ToDo.WorldContext.Player = oldDiagnostic, oldPosition
    targeting.lastPositionError, targeting.lastMacroSyncError = oldPositionError, oldMacroError
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("target macro stays within the secure macro length limit", function()
    local names = {}
    for index = 1, 20 do
      names[index] = "Mob " .. string.rep("x", 15) .. tostring(index)
    end
    local macroText, triedNames, skippedNames = ToDo.Targeting.MacroText(names)
    Harness.assertTrue(#macroText <= 255)
    Harness.assertTrue(#triedNames < #names)
    Harness.assertEqual(#names, #triedNames + skippedNames)
  end)

  Harness.test("route source cache reuses clean sources and returns fresh stops", function()
    local cache = ToDo.RouteSourceCache
    local key, fetchCount = "objective-progress-cache-spec", 0
    local function collect(title, x)
      fetchCount = fetchCount + 1
      return {
        stops = {
          { objectiveText = title, points = { { c = 0, x = x, y = 2 } } },
        },
      }
    end

    local first, _, firstRefreshed = cache.Get(key, nil, "Cache test",
      function() return collect("original", 1) end, nil, false)
    Harness.assertTrue(firstRefreshed)
    first.stops[1].objectiveText = "mutated"
    first.stops[1].points[1] = { c = 0, x = 9, y = 9 }

    local second, _, secondRefreshed = cache.Get(key, {}, "Cache test",
      function() return collect("unexpected", 3) end, nil, false)
    Harness.assertFalse(secondRefreshed)
    Harness.assertEqual(1, fetchCount)
    Harness.assertEqual("original", second.stops[1].objectiveText)
    Harness.assertEqual(1, second.stops[1].points[1].x)

    local updated, _, updatedRefreshed = cache.Get(key, { [key] = true }, "Cache test",
      function() return collect("updated", 4) end, nil, false)
    Harness.assertTrue(updatedRefreshed)
    Harness.assertEqual(2, fetchCount)
    Harness.assertEqual("updated", updated.stops[1].objectiveText)

  end)

  Harness.test("route source refresh queue preserves coalesced and in-flight events", function()
    local cache = ToDo.RouteSourceCache
    cache.pending = {}
    cache.Queue({ questObjectives = true })
    local inFlight = cache.Take()
    Harness.assertTrue(inFlight.questObjectives)

    cache.Queue({ classSkills = true })
    cache.Finish(inFlight, false)
    local retried = cache.Take()
    Harness.assertTrue(retried.questObjectives)
    Harness.assertTrue(retried.classSkills)

    cache.Queue(nil)
    Harness.assertNil(cache.Take())
    cache.pending = {}
  end)
end
