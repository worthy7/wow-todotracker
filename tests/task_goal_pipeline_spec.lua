return function(Harness, ToDo, loadAddonChunk)
  loadAddonChunk("TaskGoalCatalog.lua", ToDo)
  loadAddonChunk("TaskGoalReconciler.lua", ToDo)

  Harness.test("Questie scaling levels follow the simulated player level", function()
    local effectiveLevel = ToDo.QuestieData.EffectiveQuestLevel
    Harness.assertEqual(1,
      effectiveLevel({ questLevel = -1, requiredLevel = 1 }, 1))
    Harness.assertEqual(50,
      effectiveLevel({ questLevel = -1, requiredLevel = 1 }, 50))
    Harness.assertEqual(40,
      effectiveLevel({ questLevel = -1, requiredLevel = 40 }, 20))
    Harness.assertEqual(30,
      effectiveLevel({ questLevel = 30, requiredLevel = 1 }, 50))
    Harness.assertNil(effectiveLevel({ questLevel = -1, requiredLevel = 1 }))
  end)

  Harness.test("Quest goal filters run before task reconciliation", function()
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 601, 602, 603 } end,
      GetQuest = function(_, questID)
        local starters = {
          [601] = { { 1001 }, {}, {} },
          [602] = { {}, {}, { 2001 } },
          [603] = { {}, { 3001 }, {} },
        }
        return {
          id = questID,
          name = "Quest " .. tostring(questID),
          startedBy = starters[questID],
          preQuestSingle = { 599 },
        }
      end,
    })
    local oldQuestieDB = ToDo.Ports.Get("questieDB")
    ToDo.Ports.Set("questieDB", {
      Item = {
        GetAll = function(itemID, fields)
          Harness.assertEqual(2001, itemID)
          Harness.assertEqual("npcDrops", fields[1])
          return { { 9001 } }
        end,
      },
    })

    local goals, evaluation = ToDo.TaskGoalCatalog.GetQuestGoals(provider, {
      level = 10,
      activeQuests = {},
      completedQuests = {},
    }, {
      availableQuests = true,
      availableQuestNPC = true,
      availableQuestMobDrops = false,
      availableQuestOther = false,
    })
    Harness.assertEqual(1, #goals)
    Harness.assertEqual(601, goals[1].questID)
    Harness.assertTrue(type(evaluation.evaluation) == "table")

    local reconciliationCalls = {}
    local reconciled, reason = ToDo.TaskGoalReconciler.ReconcileQuestGoals(goals, {
      GetQuestTaskData = function(questID)
        reconciliationCalls[#reconciliationCalls + 1] = questID
        return {
          goals = { { kind = "item", id = 7001, points = { { mapID = 1, x = 0.2, y = 0.3 } } } },
          starts = { { id = 8001 } },
          turnIns = { { id = 8002 } },
        }
      end,
    })
    Harness.assertNil(reason)
    Harness.assertEqual(1, #reconciliationCalls)
    Harness.assertEqual(601, reconciliationCalls[1])
    Harness.assertEqual(601, reconciled[1].questID)
    Harness.assertEqual(599, reconciled[1].prerequisites.quest.preQuestSingle[1])
    Harness.assertEqual(7001, reconciled[1].objectives[1].id)
    Harness.assertEqual(8001, reconciled[1].locations.starts[1].id)
    Harness.assertEqual(8002, reconciled[1].locations.turnIns[1].id)
    ToDo.Ports.Set("questieDB", oldQuestieDB)
  end)

  Harness.test("Quest goal source filters distinguish active objectives and turn-ins", function()
    local goals = {
      { questID = 701, active = true, turnIn = false },
      { questID = 702, active = true, turnIn = true },
    }
    local selected = ToDo.TaskGoalCatalog.FilterQuestGoals(goals, {
      quests = false,
      turnIns = true,
    })
    Harness.assertEqual(1, #selected)
    Harness.assertEqual(702, selected[1].questID)
  end)

  Harness.test("Quest goal filtering omits blacklisted goals without source filters", function()
    local selected = ToDo.TaskGoalCatalog.FilterQuestGoals({
      { questID = 703, blacklisted = true },
      { questID = 704 },
    }, {})
    Harness.assertEqual(1, #selected)
    Harness.assertEqual(704, selected[1].questID)
  end)

  Harness.test("Elite quest classification uses Questie tag metadata", function()
    local oldQuestieDB = ToDo.Ports.Get("questieDB")
    local oldQuestie = ToDo.Ports.Get("questie")
    local tagCorrections = { [206] = { 1, "Elite" }, [207] = { 81, "Dungeon" } }
    ToDo.Ports.Set("questie", {
      ImportModule = function(_, name)
        if name == "QuestieDB" then
          return { private = { questTagCorrections = tagCorrections } }
        end
      end,
    })
    ToDo.Ports.Set("questieDB", { Quest = {} })
    local database = ToDo.QuestieData.Database()

    Harness.assertTrue(ToDo.TaskGoalCatalog.IsEliteQuest(206, database))
    Harness.assertFalse(ToDo.TaskGoalCatalog.IsEliteQuest(207, database))
    Harness.assertNil(ToDo.TaskGoalCatalog.IsEliteQuest(208, database))
    local selected = ToDo.TaskGoalCatalog.FilterQuestGoals({
      { questID = 206, record = { questLevel = 46 } },
    }, {}, 60)
    Harness.assertTrue(selected[1].isEliteQuest)
    ToDo.Ports.Set("questie", oldQuestie)
    ToDo.Ports.Set("questieDB", oldQuestieDB)
  end)

  Harness.test("book quest category filters only the two librarian NPCs", function()
    local provider = ToDo.QuestAvailability.New({
      GetQuestIDs = function() return { 78124, 78127, 802 } end,
      GetQuest = function(_, questID)
        local starters = {
          [78124] = { { 211033 }, {}, { 409496 } },
          [78127] = { { 211022 }, {}, { 409501 } },
          [802] = { { 302 }, {}, {} },
        }
        return {
          id = questID,
          name = "Quest " .. tostring(questID),
          startedBy = starters[questID],
        }
      end,
    })
    local state = { level = 60, activeQuests = {}, completedQuests = {} }
    local filters = {
      availableQuests = true,
      availableQuestNPC = false,
      availableQuestMobDrops = false,
      availableQuestOther = false,
      bookQuests = true,
    }

    local selected, metadata = ToDo.TaskGoalCatalog.GetQuestGoals(
      provider, state, filters)
    Harness.assertEqual(2, #selected)
    Harness.assertEqual(78124, selected[1].questID)
    Harness.assertEqual(78127, selected[2].questID)
    Harness.assertEqual(0, metadata.unclassifiedBookQuests)

    filters.availableQuestNPC = true
    filters.bookQuests = false
    selected, metadata = ToDo.TaskGoalCatalog.GetQuestGoals(
      provider, state, filters)
    Harness.assertEqual(1, #selected)
    Harness.assertEqual(802, selected[1].questID)
    Harness.assertEqual(0, metadata.unclassifiedBookQuests)
  end)

  Harness.test("item and object starters are not unknown book givers", function()
    local catalog = ToDo.TaskGoalCatalog
    Harness.assertFalse(catalog.IsBookQuest(10, { startedBy = { [3] = { 11 } } }))
    Harness.assertFalse(catalog.IsBookQuest(20, { Starts = { GameObject = { 21 } } }))
    Harness.assertTrue(catalog.IsBookQuest(30, {
      Starts = { NPC = { 211033 }, Item = { 31 } },
    }))
  end)
end
