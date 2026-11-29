return function(Harness, loadAddonChunk)
  local ToDo = {}
  loadAddonChunk("RouteEventDiagnostics.lua", ToDo)
  local diagnostics = ToDo.RouteEventDiagnostics

  Harness.test("bag inventory diffs report gained and lost item stacks", function()
    local changes, reason = diagnostics.InventoryDelta(
      { ["7001"] = 2, [7002] = 1 },
      { [7001] = 4, [7003] = 1 })

    Harness.assertNil(reason)
    Harness.assertEqual(3, #changes)
    Harness.assertEqual(7001, changes[1].itemID)
    Harness.assertEqual(2, changes[1].delta)
    Harness.assertEqual(7002, changes[2].itemID)
    Harness.assertEqual(-1, changes[2].delta)
    Harness.assertEqual(7003, changes[3].itemID)
    Harness.assertEqual(1, changes[3].delta)
  end)

  Harness.test("bag descriptions reflect inventory-backed objective progress", function()
    Harness.assertEqual("Bag contents changed; inventory progress reconciled",
      diagnostics.DescribeAction("BAG_UPDATE_DELAYED"))
  end)

  Harness.test("route build start records its trigger, mode, and refreshed sources", function()
    local line = diagnostics.FormatBuildStart("QUEST_TURNED_IN", true, false, {
      questObjectives = true,
      availableQuests = true,
    })

    Harness.assertStringContains(line, "reason=QUEST_TURNED_IN")
    Harness.assertStringContains(line, "mode=automatic")
    Harness.assertStringContains(line, "forceRebuild=false")
    Harness.assertStringContains(line, "sourceRefreshes=availableQuests,questObjectives")
    Harness.assertStringContains(
      diagnostics.FormatBuildStart("Manual build", false, true, nil),
      "sourceRefreshes=none")
  end)

  Harness.test("route traces explain combat resumption and omit irrelevant item events", function()
    Harness.assertFalse(diagnostics.ShouldTraceEvent("UNIT_SPELLCAST_SUCCEEDED", false))
    Harness.assertFalse(diagnostics.ShouldTraceEvent("UNIT_SPELLCAST_SUCCEEDED", nil))
    Harness.assertTrue(diagnostics.ShouldTraceEvent("UNIT_SPELLCAST_SUCCEEDED", true))
    Harness.assertTrue(diagnostics.ShouldTraceEvent("PLAYER_REGEN_ENABLED", false))
    Harness.assertEqual(
      "Combat ended; resuming any queued route build",
      diagnostics.DescribeAction("PLAYER_REGEN_ENABLED"))
    Harness.assertTrue(diagnostics.ShouldTraceEvent("BAG_UPDATE_DELAYED", false))
  end)

  Harness.test("quest event descriptions identify objective progress and no-op updates", function()
    local description = diagnostics.DescribeAction("QUEST_LOG_UPDATE", true, {
      objectives = { { questID = 7101, objectiveID = 2 } },
    })
    Harness.assertEqual("Objective changed: quest #7101 objective #2", description)
    Harness.assertEqual("No quest-log state change",
      diagnostics.DescribeAction("QUEST_LOG_UPDATE", false))
  end)

  Harness.test("route event summaries include refresh, route result, and timed phases", function()
    local line = diagnostics.Format({
      event = "BAG_UPDATE_DELAYED",
      action = "Inventory delta: gained 1 x item #7001",
      sources = { "questObjectives" },
      route = "changed",
      taskListRefresh = true,
      phases = { questState = 2, questReconcile = 3 },
      sourceTimings = {
        questObjectives = { ms = 3.5, refreshed = true },
        availableQuests = { ms = 0.4, refreshed = false },
      },
      timings = {
        event = 1.2,
        wait = 10,
        sourceTotal = 3.9,
        compare = 0.2,
        order = 5,
        other = 1,
        build = 10.1,
        total = 21.3,
      },
    })

    Harness.assertStringContains(line, "Event=BAG_UPDATE_DELAYED")
    Harness.assertStringContains(line, "Refresh=questObjectives")
    Harness.assertStringContains(line, "Route=changed")
    Harness.assertStringContains(line, "TaskList=refresh scheduled")
    Harness.assertStringContains(line, "questObjectives=3.5ms(refresh)")
    Harness.assertStringContains(line, "availableQuests=0.4ms(cache)")
    Harness.assertStringContains(line, "handler=1.2 (render=0.0)")
    Harness.assertStringContains(line, "phases={questReconcile=3.0ms,questState=2.0ms}")
    Harness.assertStringContains(line, "wait=10.0")
    Harness.assertStringContains(line, "build=10.1 total=21.3")
  end)
end
