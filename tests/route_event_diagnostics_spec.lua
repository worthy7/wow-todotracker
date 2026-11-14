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

  Harness.test("bag action descriptions distinguish item deltas from unchanged counts", function()
    Harness.assertEqual(
      "Inventory delta: gained 2 x item #7001, lost 1 x item #7002",
      diagnostics.DescribeAction("BAG_UPDATE_DELAYED", nil, nil, {
        { itemID = 7001, delta = 2 },
        { itemID = 7002, delta = -1 },
      }))
    Harness.assertEqual(
      "Bag slots updated; net item counts unchanged; checking quest progress",
      diagnostics.DescribeAction("BAG_UPDATE_DELAYED", nil, nil, {}))
    Harness.assertStringContains(
      diagnostics.DescribeAction("BAG_UPDATE_DELAYED", nil, nil, nil,
        "An inventory baseline is unavailable."),
      "inventory baseline is unavailable")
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
      sourceTimings = {
        questObjectives = { ms = 3.5, refreshed = true },
        books = { ms = 0.4, refreshed = false },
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
    Harness.assertStringContains(line, "questObjectives=3.5ms(refresh)")
    Harness.assertStringContains(line, "books=0.4ms(cache)")
    Harness.assertStringContains(line, "event=1.2 wait=10.0")
    Harness.assertStringContains(line, "build=10.1 total=21.3")
  end)
end
