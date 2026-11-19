return function(Harness, fixtures)
  local FakeWoWClient = fixtures.FakeWoWClient
  local FakeQuestie = dofile(TESTS_DIR .. "\\fake_questie.lua")

  local function loadChunk(path, addonName, namespace, environment)
    local chunk, loadError = loadfile(path)
    if not chunk then error("could not load " .. path .. ": " .. tostring(loadError), 0) end
    setfenv(chunk, environment)
    local ok, result = pcall(chunk, addonName, namespace)
    if not ok then error(path .. ": " .. tostring(result), 0) end
    return result
  end

  local function newContext()
    local ToDo = {}
    local wow = FakeWoWClient.new({
      level = 1,
      faction = "Alliance",
      position = { mapID = 101, x = 0.5, y = 0.5, zone = "Test Zone" },
    })
    wow.C_Map = wow.C_Map or {}
    wow.CreateVector2D = function(x, y)
      return { x = x, y = y }
    end
    wow.C_Map.GetWorldPosFromMapPos = function(_, point)
      return 0, { x = point.x * 10000, y = point.y * 10000 }
    end

    loadChunk(ADDON_DIR .. "\\WoW\\WoWClient.lua", "ToDoTracker", ToDo, _G)
    loadChunk(ADDON_DIR .. "\\core\\IntegrationPorts.lua", "ToDoTracker", ToDo, _G)
    ToDo.Ports.Set("wow", wow)

    local environment = ToDo.Ports.Environment()
    for _, fileName in ipairs({
      "core\\WorldGeometry.lua",
      "WoW\\WorldContext.lua",
      "core\\QuestAvailability.lua",
      "core\\MasterDataCatalog.lua",
      "core\\QuestieSources.lua",
    }) do
      loadChunk(ADDON_DIR .. "\\" .. fileName, "ToDoTracker", ToDo, environment)
    end

    local fakeQuestie = FakeQuestie.new({
      quests = {
        [99000] = {
          name = "First Step",
          requiredLevel = 1,
          questLevel = 1,
        },
        [99001] = {
          name = "Two Possible Targets",
          requiredLevel = 1,
          questLevel = 1,
          preQuestSingle = { 99000 },
          objectiveData = {
            {
              Id = 99303,
              Type = "killcredit",
              RootId = 99303,
              IdList = { 99303, 99304 },
              text = "Defeat either creature",
            },
          },
          objectives = {
            [5] = {
              { { 99303, 99304 }, 99303, "Defeat either creature" },
            },
          },
          objectivesText = { "Defeat either creature" },
          startedBy = { { 99303 }, {}, {} },
          finishedBy = { { 99303 }, {}, {} },
          extraObjectives = {
            { { [100] = { { 50, 51 } } }, nil, "Hidden objective location", 1, {
              { "monster", 99303 },
              { "monster", 99304 },
            } },
          },
        },
      },
      npcs = {
        [99303] = {
          name = "Sand Crawler",
          spawns = { [100] = { { 61, 62 } } },
        },
        [99304] = {
          name = "Dust Howler",
          spawns = { [100] = { { 71, 72 } } },
        },
      },
      support = {
        ZoneDB = {
          private = {
            areaIdToUiMapId = { [100] = 101 },
            areaIdToUiMapIdOverride = {},
            dungeons = {},
          },
        },
      },
    })
    ToDo.Ports.Set("questie", fakeQuestie.questie)
    ToDo.Ports.Set("questieDB", fakeQuestie.libQuestieDB)

    return {
      ToDo = ToDo,
      fakeQuestie = fakeQuestie,
    }
  end

  Harness.test("FakeQuestie harness evaluates configured quests and objectives", function()
    local context = newContext()
    local provider = context.ToDo.MasterDataCatalog.GetQuestAvailabilityProvider()
    local state = {
      level = 1,
      faction = "Alliance",
      activeQuests = {},
      completedQuests = {},
    }

    local initial = provider:Evaluate(state)
    Harness.assertEqual(1, #initial.questIDs)
    Harness.assertEqual(99000, initial.questIDs[1])
    Harness.assertEqual("pre_quest_single", initial.excluded[99001])

    state.completedQuests[99000] = true
    local unlocked = provider:Evaluate(state)
    Harness.assertEqual(1, #unlocked.questIDs)
    Harness.assertEqual(99001, unlocked.questIDs[1])

    local objectiveData =
      context.ToDo.MasterDataCatalog.GetQuestObjectiveData(99001)
    Harness.assertEqual("Defeat either creature", objectiveData[1].text)
    Harness.assertEqual(99001,
      context.fakeQuestie.questie:ImportModule("QuestieDB").GetQuest(99001).id)
  end)

  Harness.test("FakeQuestie task catalog prepares every Questie objective location", function()
    local context = newContext()
    local catalog = context.ToDo.MasterDataCatalog
    local first, reason = catalog.GetQuestTaskData(99001)
    Harness.assertTrue(type(first) == "table", reason)
    Harness.assertEqual(1, #first.goals)
    Harness.assertEqual("npc", first.goals[1].kind)
    Harness.assertEqual(1, first.goals[1].objectiveIndex)
    Harness.assertEqual(3, #first.goals[1].points)
    Harness.assertEqual(99303, first.goals[1].points[1].recordID)
    Harness.assertEqual(99304, first.goals[1].points[2].recordID)
    Harness.assertEqual("101", first.goals[1].points[3].zone)
    Harness.assertEqual(1, #first.starts)
    Harness.assertEqual(1, #first.turnIns)
    Harness.assertNil(context.ToDo.Ports.Get("mapwise"),
      "the shared Questie task plan does not require MapWise")

    local second = catalog.GetQuestTaskData(99001)
    Harness.assertEqual(first, second, "Questie task plans are cached per provider")
  end)

  Harness.test("FakeQuestie routes all configured extra-objective mob alternatives", function()
    local context = newContext()
    local points, reason, names =
      context.ToDo.QuestieSources.QuestExtraObjectivePoints(99001, "Two Possible Targets")

    Harness.assertNil(reason)
    Harness.assertEqual(2, #points)
    Harness.assertEqual(2, #names)
    Harness.assertEqual("Sand Crawler", names[1])
    Harness.assertEqual("Dust Howler", names[2])
    Harness.assertEqual(99303, points[1].recordID)
    Harness.assertEqual(99304, points[2].recordID)
    Harness.assertEqual("101", points[1].zone)
    Harness.assertEqual(6100, points[1].x)
  end)
end
