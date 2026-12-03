return function(Harness, ToDo)
  Harness.test("secure target button updates only outside combat", function()
    local targeting = ToDo.Targeting
    local previousButton, previousWatcher, previousBody =
      targeting.button, targeting.watcher, targeting.buttonBody
    local previousWatcherOnUpdate, previousWatcherActive =
      targeting.watcherOnUpdate, targeting.watcherActive
    targeting.button, targeting.watcher, targeting.buttonBody = nil, nil, nil
    targeting.watcherOnUpdate, targeting.watcherActive = nil, nil
    local frames = {}
    local api = {
      UIParent = {},
      CreateFrame = function(frameType, name, parent, template)
        local frame = { kind = frameType, name = name, parent = parent,
          template = template, attributes = {}, writes = 0 }
        function frame:RegisterForClicks(...) self.clicks = { ... } end
        function frame:SetAttribute(key, value)
          self.attributes[key] = value
          self.writes = self.writes + 1
        end
        function frame:Hide() self.hidden = true end
        function frame:SetScript(key, value) self[key] = value end
        frames[#frames + 1] = frame
        return frame
      end,
    }
    local ok, failure = pcall(function()
      local update = function() end
      Harness.assertTrue(targeting.InitializeButton(api, update, false, false))
      local button = frames[1]
      Harness.assertEqual("ToDoTrackerTargetButton", button.name)
      Harness.assertEqual("SecureActionButtonTemplate", button.template)
      Harness.assertEqual("macro", button.attributes.type)
      Harness.assertNil(frames[2].OnUpdate)
      Harness.assertFalse(targeting.watcherActive)
      Harness.assertTrue(targeting.SetWatcherActive(true))
      Harness.assertEqual(update, frames[2].OnUpdate)
      Harness.assertEqual("Target route task",
        api["BINDING_NAME_CLICK ToDoTrackerTargetButton:LeftButton"])
      Harness.assertTrue(targeting.SyncButton("/targetexact Wolf", false))
      local writes = button.writes
      Harness.assertTrue(targeting.SyncButton("/targetexact Wolf", false))
      Harness.assertEqual(writes, button.writes)
      Harness.assertFalse(targeting.SyncButton("/targetexact Bear", true))
      Harness.assertEqual("/targetexact Wolf", button.attributes.macrotext)
      Harness.assertEqual(writes, button.writes)
      Harness.assertTrue(targeting.SyncButton("/targetexact Bear", false))
      Harness.assertEqual("/targetexact Bear", button.attributes.macrotext)
      Harness.assertTrue(targeting.SyncButton("/stopmacro", false))
      Harness.assertEqual("/stopmacro", button.attributes.macrotext)
      frames[2].targetElapsed, frames[2].targetPosition = 3, { x = 1, y = 2 }
      Harness.assertTrue(targeting.SetWatcherActive(false))
      Harness.assertNil(frames[2].OnUpdate)
      Harness.assertEqual(0, frames[2].targetElapsed)
      Harness.assertNil(frames[2].targetPosition)
    end)
    targeting.button, targeting.watcher, targeting.buttonBody =
      previousButton, previousWatcher, previousBody
    targeting.watcherOnUpdate, targeting.watcherActive =
      previousWatcherOnUpdate, previousWatcherActive
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("target macro reader returns the exact saved body", function()
    local body = "/cleartarget\n/targetexact Scorpashi Lasher"
    local api = {
      GetMacroIndexByName = function(name)
        Harness.assertEqual("tar", name)
        return 12
      end,
      GetMacroInfo = function(index)
        Harness.assertEqual(12, index)
        return "tar", "icon", body
      end,
    }

    local found, index, savedBody = ToDo.Targeting.ReadSavedMacro(api, "tar")
    Harness.assertTrue(found)
    Harness.assertEqual(12, index)
    Harness.assertEqual(body, savedBody)
  end)

  Harness.test("target macro sync updates the existing macro only when its body changes", function()
    local body = "/say original"
    local editCalls = 0
    local api = {
      GetMacroIndexByName = function(name)
        Harness.assertEqual("tar", name)
        return 7
      end,
      GetMacroInfo = function(index)
        Harness.assertEqual(7, index)
        return "tar", "icon", body
      end,
      EditMacro = function(index, name, icon, updatedBody)
        Harness.assertEqual(7, index)
        Harness.assertNil(name)
        Harness.assertNil(icon)
        editCalls = editCalls + 1
        body = updatedBody
        return index
      end,
    }

    local updated, index, changed = ToDo.Targeting.SyncSavedMacro(
      api, "tar", "/targetexact Scorpashi Lasher", false)
    Harness.assertTrue(updated)
    Harness.assertEqual(7, index)
    Harness.assertTrue(changed)
    Harness.assertEqual("/targetexact Scorpashi Lasher", body)

    local unchanged, unchangedIndex, unchangedBody = ToDo.Targeting.SyncSavedMacro(
      api, "tar", body, false)
    Harness.assertTrue(unchanged)
    Harness.assertEqual(7, unchangedIndex)
    Harness.assertFalse(unchangedBody)
    Harness.assertEqual(1, editCalls)
  end)

  Harness.test("target macro sync does not call restricted APIs in combat", function()
    local apiCalled = false
    local api = {
      GetMacroIndexByName = function()
        apiCalled = true
      end,
    }
    local updated, reason = ToDo.Targeting.SyncSavedMacro(api, "tar", "/stopmacro", true)
    Harness.assertFalse(updated)
    Harness.assertStringContains(reason, "in combat")
    Harness.assertFalse(apiCalled)
  end)

  Harness.test("target macro sync reports when the named macro is missing", function()
    local api = {
      GetMacroIndexByName = function() return 0 end,
      GetMacroInfo = function() error("must not be called") end,
      EditMacro = function() error("must not be called") end,
    }
    local updated, reason = ToDo.Targeting.SyncSavedMacro(api, "tar", "/stopmacro", false)
    Harness.assertFalse(updated)
    Harness.assertStringContains(reason, "No existing macro named")
  end)

end
