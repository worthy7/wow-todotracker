return function(Harness, loadAddonChunk)
  local ToDo = {}
  local loaded, loadError = pcall(loadAddonChunk, "QuestSelection.lua", ToDo)
  if not loaded then
    Harness.test("QuestSelection exposes the boolean task-filter contract", function()
      error("EXPECTED RED: QuestSelection.lua is missing or failed to load: "
        .. tostring(loadError), 0)
    end)
    return
  end

  local selection = ToDo.QuestSelection
  local function select(rows, options)
    return selection.Select(rows, options)
  end

  Harness.test("boolean task filters partition objectives, turn-ins, and PvP quests", function()
    local rows = {
      { id = 1, complete = false, level = 10 },
      { id = 2, complete = true, level = 40 },
      { id = 3, complete = false, level = 10 },
      { id = 4, complete = false, level = 10 },
    }
    local options = {
      goalFilters = {
        quests = true,
        turnIns = false,
        pvpQuests = true,
      },
      includeDungeons = true,
      pvpOnly = nil,
      pvpStatus = function(id)
        if id == 3 then return true end
        if id == 4 then return nil end
        return false
      end,
    }

    local objectives, turnIns, stats = select(rows, options)
    Harness.assertEqual(3, #objectives)
    Harness.assertEqual(1, objectives[1])
    Harness.assertEqual(3, objectives[2])
    Harness.assertEqual(4, objectives[3])
    Harness.assertEqual(0, #turnIns)
    Harness.assertEqual(0, stats.pvpUnclassified,
      "a missing tag does not matter when PvP and regular quests are both included")

    options.goalFilters.pvpQuests = false
    local _, _, excludedStats = select(rows, options)
    Harness.assertEqual(1, excludedStats.pvpUnclassified,
      "a missing tag matters when PvP quests are excluded")
    options.goalFilters.pvpQuests = true

    options.goalFilters.turnIns = true
    objectives, turnIns = select(rows, options)
    Harness.assertEqual(3, #objectives)
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual(2, turnIns[1])

    options.pvpOnly = true
    objectives, turnIns = select(rows, options)
    Harness.assertEqual(1, #objectives)
    Harness.assertEqual(3, objectives[1])
    Harness.assertEqual(0, #turnIns)
  end)

  Harness.test("duplicate quest-log rows select each quest only once", function()
    local objectives, turnIns = select({
      { id = 98403, complete = false },
      { id = 98403, complete = false },
    }, {
      goalFilters = { quests = true, turnIns = true },
      pvpStatus = function() return false end,
    })

    Harness.assertEqual(1, #objectives)
    Harness.assertEqual(98403, objectives[1])
    Harness.assertEqual(0, #turnIns)
  end)

  Harness.test("quest task selection does not apply the path-level constraint", function()
    local rows = {
      { id = 11, complete = false, level = 41 },
      { id = 12, complete = false, level = 42 },
      { id = 13, complete = false },
      { id = 14, complete = true, level = 80 },
    }
    local options = {
      goalFilters = { quests = true, turnIns = true },
      includeDungeons = true,
      pvpStatus = function() return false end,
    }

    local objectives, turnIns, stats = select(rows, options)
    Harness.assertEqual(3, #objectives)
    Harness.assertEqual(11, objectives[1])
    Harness.assertEqual(12, objectives[2])
    Harness.assertEqual(13, objectives[3])
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual(14, turnIns[1])
    Harness.assertNil(stats.excludedByLevel)
  end)

  Harness.test("quest blacklist excludes active objectives and ready turn-ins", function()
    local rows = {
      { id = 21, complete = false },
      { id = 22, complete = true },
      { id = 23, complete = false },
      { id = 24, complete = true },
    }
    local options = {
      goalFilters = { quests = true, turnIns = true, pvpQuests = true },
      questBlacklist = { [21] = "Ignored", ["22"] = "Ignored too" },
      pvpStatus = function(id) return id == 22 end,
    }
    local objectives, turnIns = select(rows, options)
    Harness.assertEqual(1, #objectives)
    Harness.assertEqual(23, objectives[1])
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual(24, turnIns[1])

    options.questBlacklist[21] = nil
    options.questBlacklist["22"] = nil
    objectives, turnIns = select(rows, options)
    Harness.assertEqual(2, #objectives)
    Harness.assertEqual(2, #turnIns)
  end)

  Harness.test("planner quest-log selection ignores source filters but honors quest blacklist", function()
    local objectives, turnIns = select({
      { id = 94246, complete = false },
      { id = 94247, complete = true },
    }, {
      includeQuestLogRegardless = true,
      goalFilters = { quests = false, turnIns = false, pvpQuests = false },
      questBlacklist = { [94246] = "Ignored" },
      includeDungeons = false,
      dungeonStatus = function() return true, true end,
      bookQuests = false,
      bookQuestStatus = function() return true end,
      pvpStatus = function() return false end,
    })

    Harness.assertEqual(0, #objectives,
      "blacklisted active quests are excluded even when source filters are bypassed")
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual(94247, turnIns[1])
  end)

  Harness.test("dungeon filter keeps unclassified quests with an explicit warning count", function()
    local rows = {
      { id = 21, complete = false, level = 10 },
      { id = 22, complete = true, level = 10 },
      { id = 23, complete = false, level = 10 },
    }
    local options = {
      goalFilters = { quests = true, turnIns = true },
      includeDungeons = false,
      pvpStatus = function() return false end,
      dungeonStatus = function(id)
        if id == 21 then return true, true end
        if id == 22 then return false, true end
        return nil, false
      end,
    }

    local objectives, turnIns, stats = select(rows, options)
    Harness.assertEqual(1, #objectives)
    Harness.assertEqual(23, objectives[1])
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual(22, turnIns[1])
    Harness.assertEqual(1, stats.excludedDungeons)
    Harness.assertEqual(1, stats.dungeonUnknown)
  end)
end
