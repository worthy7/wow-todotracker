return function(Harness, loadAddonChunk)
  local ToDo = {}
  local loaded, loadError = pcall(loadAddonChunk, "QuestSelection.lua", ToDo)
  if not loaded then
    Harness.test("QuestSelection exposes the pure source-filter contract", function()
      error("EXPECTED RED: QuestSelection.lua is missing or failed to load: "
        .. tostring(loadError), 0)
    end)
    return
  end

  local selection = ToDo.QuestSelection
  local function select(rows, options)
    return selection.Select(rows, options)
  end

  Harness.test("Quest source modes partition pending, turn-in, and PvP quests", function()
    local rows = {
      { id = 1, complete = false, level = 10 },
      { id = 2, complete = true, level = 40 },
      { id = 3, complete = false, level = 10 },
      { id = 4, complete = false, level = 10 },
    }
    local options = {
      sources = {
        quests = "required",
        turnIns = "off",
        pvpQuests = "optional",
      },
      playerLevel = 40,
      levelGap = 2,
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
    Harness.assertEqual(1, stats.pvpUnclassified)

    options.sources.turnIns = "required"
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

  Harness.test("level-gap boundary retains one-below and removes at-boundary quests", function()
    local rows = {
      { id = 11, complete = false, level = 41 },
      { id = 12, complete = false, level = 42 },
      { id = 13, complete = false },
      { id = 14, complete = true, level = 80 },
    }
    local options = {
      sources = { quests = "required", turnIns = "required" },
      playerLevel = 40,
      levelGap = 2,
      includeDungeons = true,
      pvpStatus = function() return false end,
    }

    local objectives, turnIns, stats = select(rows, options)
    Harness.assertEqual(2, #objectives)
    Harness.assertEqual(11, objectives[1])
    Harness.assertEqual(13, objectives[2])
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual(14, turnIns[1])
    Harness.assertEqual(1, stats.excludedByLevel)

    options.levelGap = 0
    objectives = select(rows, options)
    Harness.assertEqual(3, #objectives)
    Harness.assertEqual(12, objectives[2])
  end)

  Harness.test("dungeon filter keeps unclassified quests with an explicit warning count", function()
    local rows = {
      { id = 21, complete = false, level = 10 },
      { id = 22, complete = true, level = 10 },
      { id = 23, complete = false, level = 10 },
    }
    local options = {
      sources = { quests = "required", turnIns = "required" },
      playerLevel = 20,
      levelGap = 2,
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
