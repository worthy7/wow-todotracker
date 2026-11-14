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
  load("QuestSelection.lua")
  load("RouteEventPolicy.lua")
  load("RouteActionConfirmation.lua")
  load("RouteBuildLifecycle.lua")
  load("RouteRefreshCoordinator.lua")
  load("QuestieSources.lua")
  load("BookSources.lua")
  load("WalkRouteRefinement.lua")
  ToDo.Ports.Set("wow", player)
  ToDo.Ports.Set("questie", {})
  ToDo.Ports.Set("questieDB", {})
  ToDo.Ports.Set("mapwise", {})
  ToDo.Ports.Set("oneForAll", {})
  load("FlowUpPlanner.lua")

  local objectiveAPI = ToDo.QuestObjectiveProgress
  Harness.assertNotNil(objectiveAPI, "QuestObjectiveProgress should be exposed")

  Harness.test("objective candidate locations cluster within 100 yards", function()
    local anchor = { c = 0, x = 0, y = 0, name = "anchor" }
    local nearby = { c = 0, x = 100, y = 0, name = "nearby" }
    local chained = { c = 0, x = 200, y = 0, name = "chained" }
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

  Harness.test("bag changes update item-objective completion thresholds", function()
    local goal = { kind = "item", id = 6010, count = 2 }
    local objective = { current = 0, required = 2 }

    local count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(0, count)
    Harness.assertEqual(2, required)
    Harness.assertFalse(satisfied)

    player:PickUpBook(6010)
    count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(1, count)
    Harness.assertEqual(2, required)
    Harness.assertFalse(satisfied)

    player:PickUpBook(6010)
    count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(2, count)
    Harness.assertTrue(satisfied)
  end)

  Harness.test("sixth quest item is counted from the refreshed bag snapshot", function()
    local traceState = ToDo.RouteEventTraceState
    local previousSnapshot = traceState.bagInventorySnapshot
    local previousGetItemCount = player.GetItemCount
    player.GetItemCount = function() return 5 end
    traceState.bagInventorySnapshot = { [6010] = 5 }

    local goal = { kind = "item", id = 6010, count = 6 }
    local objective = { current = 5, required = 6 }
    local count, required, satisfied = objectiveAPI.ItemProgress(goal, objective)
    Harness.assertEqual(5, count)
    Harness.assertEqual(6, required)
    Harness.assertFalse(satisfied)

    traceState.bagInventorySnapshot = { [6010] = 6 }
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
    local route, _, applied = confirmation.ApplyToRoute({
      step,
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
    Harness.assertEqual("objective", route[2].kind)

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
      "QUEST_WATCH_UPDATE", { questSources = true }, true))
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

    local originalAnchors = cache.AnchorSignature({
      { questTitle = "Required quest", points = { { c = 0, x = 1, y = 2 } } },
    })
    local sameAnchors = cache.AnchorSignature({
      {
        questTitle = "Required quest",
        progressText = "1/2",
        points = { { c = 0, x = 1, y = 2 } },
      },
    })
    Harness.assertEqual(originalAnchors, sameAnchors)
    Harness.assertFalse(originalAnchors == cache.AnchorSignature({
      { questTitle = "Required quest", points = { { c = 0, x = 2, y = 2 } } },
    }))
    cache.values.availableQuests = { anchorSignature = originalAnchors }
    local bagRefresh = { questObjectives = true }
    local unchangedAnchors = cache.IncludeAvailableQuestsForAnchorChanges(
      bagRefresh, { { questTitle = "Required quest", points = { { c = 0, x = 1, y = 2 } } } })
    Harness.assertNil(unchangedAnchors.availableQuests)
    local changedAnchors = cache.IncludeAvailableQuestsForAnchorChanges(
      bagRefresh, { { questTitle = "Required quest", points = { { c = 0, x = 2, y = 2 } } } })
    Harness.assertTrue(changedAnchors.availableQuests)
    Harness.assertNil(bagRefresh.availableQuests)
  end)

  Harness.test("route source refresh queue preserves coalesced and in-flight events", function()
    local cache = ToDo.RouteSourceCache
    cache.pending = {}
    cache.Queue({ questObjectives = true })
    cache.Queue({ books = true })
    local inFlight = cache.Take()
    Harness.assertTrue(inFlight.questObjectives)
    Harness.assertTrue(inFlight.books)

    cache.Queue({ skillUpgrades = true })
    cache.Finish(inFlight, false)
    local retried = cache.Take()
    Harness.assertTrue(retried.questObjectives)
    Harness.assertTrue(retried.books)
    Harness.assertTrue(retried.skillUpgrades)

    cache.Queue(nil)
    Harness.assertNil(cache.Take())
    cache.pending = {}
  end)
end
