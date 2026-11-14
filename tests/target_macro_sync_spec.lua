return function(Harness, ToDo)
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
