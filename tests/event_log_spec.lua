return function(Harness, ToDo)
  ToDo.AddonEventLog.active = true

  Harness.test("AddonEventLog keeps a bounded session-only event buffer", function()
    ToDo.AddonEventLog.Clear()
    for index = 1, 501 do
      ToDo.AddonEventLog.Record("EVENT_" .. tostring(index))
    end

    Harness.assertEqual(500, #ToDo.AddonEventLog.entries)
    Harness.assertStringContains(ToDo.AddonEventLog.entries[1], "EVENT_2")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[500], "EVENT_501")
  end)

  Harness.test("AddonEventLog records hook interpretation and total time", function()
    local clock = 0
    local previousNow = ToDo.Ports.NowMilliseconds
    ToDo.Ports.NowMilliseconds = function()
      clock = clock + 2
      return clock
    end

    ToDo.AddonEventLog.Clear()
    local trace = ToDo.AddonEventLog.BeginHook("QUEST_LOG_UPDATE", "raw")
    ToDo.AddonEventLog.InterpretHook(trace, "Quest removed: #1234")
    ToDo.AddonEventLog.FinishHook(trace, "reaction complete")

    Harness.assertEqual(3, #ToDo.AddonEventLog.entries)
    Harness.assertStringContains(ToDo.AddonEventLog.entries[1],
      "hook QUEST_LOG_UPDATE")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[1], '"raw"')
    Harness.assertStringContains(ToDo.AddonEventLog.entries[2],
      "interpret QUEST_LOG_UPDATE")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[2],
      "Quest removed: #1234")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[3],
      "done QUEST_LOG_UPDATE")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[3], "total=4.0ms")

    ToDo.Ports.NowMilliseconds = previousNow
  end)

  Harness.test("AddonEventLog measures timer wait and callback work", function()
    local clock = 0
    local previousNow = ToDo.Ports.NowMilliseconds
    ToDo.Ports.NowMilliseconds = function()
      clock = clock + 5
      return clock
    end

    ToDo.AddonEventLog.Clear()
    local callback = ToDo.AddonEventLog.WrapTimer(0.25, function() end, "bag reconciliation")
    callback()

    Harness.assertEqual(2, #ToDo.AddonEventLog.entries)
    Harness.assertStringContains(ToDo.AddonEventLog.entries[1],
      "timer scheduled")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[1],
      "bag reconciliation")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[2],
      "timer fired")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[2], "wait=5.0ms")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[2], "work=5.0ms")

    ToDo.Ports.NowMilliseconds = previousNow
  end)

  Harness.test("AddonEventLog does not create a second event hook", function()
    local previousFrame = ToDo.AddonEventLog.eventFrame
    ToDo.AddonEventLog.eventFrame = nil
    local attached = ToDo.AddonEventLog.AttachExisting()

    Harness.assertFalse(attached)
    Harness.assertNil(ToDo.AddonEventLog.eventFrame)
    ToDo.AddonEventLog.eventFrame = previousFrame
  end)
end
