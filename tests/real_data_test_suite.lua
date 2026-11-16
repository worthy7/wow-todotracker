return function(Harness)
local ToDo = {}
local fixtures = dofile(ADDON_DIR .. "\\WoW\\FakeWoWClient.lua")
local FakeWoWClient = fixtures.FakeWoWClient

local function clientEnvironment(client)
  local environment = {}
  setmetatable(environment, {
    __index = function(_, key)
      if key == "_G" then return environment end
      local value = client[key]
      if value ~= nil then return value end
      return _G[key]
    end,
    __newindex = function(_, key, value)
      rawset(environment, key, value)
    end,
  })
  return environment
end

local function loadChunk(path, addonName, namespace, environment)
  local chunk, loadError = loadfile(path)
  if not chunk then error("could not load " .. path .. ": " .. tostring(loadError), 0) end
  setfenv(chunk, environment)
  local ok, result = pcall(chunk, addonName, namespace)
  if not ok then error(path .. ": " .. tostring(result), 0) end
  return result
end

local oneForAllDirectory = ADDON_DIR .. "\\..\\OneForAll"
local oneForAll = {}
local oneForAllEnvironment = clientEnvironment({})
for _, fileName in ipairs({
  "Data.lua",
  "DungeonRegistry.lua",
  "Data\\Dungeons\\DrownedCity.lua",
  "DungeonData.lua",
}) do
  loadChunk(oneForAllDirectory .. "\\" .. fileName, "OneForAll", oneForAll,
    oneForAllEnvironment)
end

loadChunk(ADDON_DIR .. "\\ActionState.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\SimulationState.lua", "ToDoTracker", ToDo, _G)
FakeWoWClient.SetActionState(ToDo.ActionState)
loadChunk(ADDON_DIR .. "\\WoW\\WoWClient.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\IntegrationPorts.lua", "ToDoTracker", ToDo, _G)
loadChunk(ADDON_DIR .. "\\RouteGeometry.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\QuestAvailability.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\MasterDataCatalog.lua", "ToDoTracker", ToDo,
  ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\QuestieSources.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())

local questIDs = { 1382, 95534, 2398, 1022, 338, 577, 95789 }
local objectiveQuestIDs = { 1382, 95534, 1022, 338, 577, 95789 }
local questTitles = {
  [1382] = "Strange Alliance",
  [95534] = "Strahnbrad Mystery",
  [2398] = "The Lost Dwarves",
}
local completeQuests = { [2398] = true }
local objectivesByQuest = {}
local wow = FakeWoWClient.new({
  level = 35,
  quests = {
    [1382] = { active = true },
    [95534] = { active = true },
    [2398] = { active = true },
    [338] = { active = true },
    [577] = { active = true },
    [95789] = { active = true },
  },
  position = { mapID = 101, x = 0.5, y = 0.5, zone = "Desolace" },
})
wow.GetLocale = function() return "enUS" end
wow.UnitClassBase = function() return "Warrior" end
wow.CreateFrame = function()
  return {
    RegisterEvent = function() end,
    SetScript = function() end,
  }
end
wow.C_AddOns = {
  GetAddOnMetadata = function(addonName, key)
    return questie_db_get_metadata(addonName, key)
  end,
}
wow.C_EncodingUtil = {
  DecodeBase64 = questie_db_decode_base64,
  DecompressString = questie_db_decompress,
  DeserializeCBOR = questie_db_deserialize,
}
wow.CreateVector2D = function(x, y)
  return { GetXY = function() return x * 10000, y * 10000 end }
end
wow.C_Map.GetWorldPosFromMapPos = function(mapID, point)
  local x, y = point:GetXY()
  return mapID, { GetXY = function() return x, y end }
end
wow.C_Map.GetMapInfo = function(mapID)
  return { mapID = mapID, parentMapID = mapID == 405 and 401 or nil }
end
wow.C_QuestLog = {
  GetTitleForQuestID = function(questID)
    return questTitles[questID]
  end,
  GetLogIndexForQuestID = function(questID)
    for index, activeQuestID in ipairs(questIDs) do
      if activeQuestID == questID then return index end
    end
  end,
  GetNumQuestLogEntries = function() return #questIDs end,
  GetInfo = function(index)
    local questID = questIDs[index]
    if questID then
      return {
        questID = questID,
        title = questTitles[questID],
        isHeader = false,
        isComplete = completeQuests[questID] == true,
      }
    end
  end,
  IsOnQuest = function(questID)
    for _, activeQuestID in ipairs(questIDs) do
      if activeQuestID == questID then return true end
    end
    return false
  end,
  IsComplete = function(questID) return completeQuests[questID] == true end,
  GetQuestObjectives = function(questID)
    return objectivesByQuest[questID] or {}
  end,
  GetQuestsOnMap = function(mapID)
    if mapID == 101 then
      return {
        {
          questID = 95534,
          x = 0.25,
          y = 0.75,
          isQuestStart = false,
          inProgress = true,
        },
      }
    end
    return {}
  end,
}
ToDo.Ports.Set("wow", wow)
ToDo.Ports.Set("oneForAll", oneForAll)

local libQuestieDB = {}
local dbEnvironment = clientEnvironment(wow)
local dbToc = assert(io.open(QUESTIE_DB_DIR .. "\\QuestieDB_Forever.toc", "r"))
for line in dbToc:lines() do
  local fileName = line:match("^([^#].-%.lua)%s*$")
  if fileName then
    loadChunk(QUESTIE_DB_DIR .. "\\" .. fileName, "QuestieDB", libQuestieDB, dbEnvironment)
  end
end
dbToc:close()
ToDo.Ports.Set("questieDB", libQuestieDB)
questTitles[1022] = libQuestieDB.Quest.Get(1022, "name")
assert(type(questTitles[1022]) == "string" and questTitles[1022] ~= "",
  "QuestieDB quest 1022 has a title")
questTitles[338] = libQuestieDB.Quest.Get(338, "name")
assert(type(questTitles[338]) == "string" and questTitles[338] ~= "",
  "QuestieDB quest 338 has a title")
questTitles[577] = libQuestieDB.Quest.Get(577, "name")
assert(type(questTitles[577]) == "string" and questTitles[577] ~= "",
  "QuestieDB quest 577 has a title")
questTitles[95789] = libQuestieDB.Quest.Get(95789, "name")
assert(type(questTitles[95789]) == "string" and questTitles[95789] ~= "",
  "QuestieDB quest 95789 has a title")

local mapwise = {}
local mapwiseEnvironment = clientEnvironment(wow)
mapwiseEnvironment.LibQuestieDB = libQuestieDB
local selectedMapWiseFiles = {
  ["Localization.lua"] = true,
  ["Locale_enUS.lua"] = true,
  ["SearchLocale.lua"] = true,
  ["RouteLocale.lua"] = true,
  ["Core.lua"] = true,
  ["DemandData.lua"] = true,
  ["Data.lua"] = true,
  ["NativeIndex.lua"] = true,
  ["Boundaries.lua"] = true,
  ["CoastMasks.lua"] = true,
  ["NativeMap.lua"] = true,
  ["Providers.lua"] = true,
  ["QuestieCatalog.lua"] = true,
  ["FishingPools.lua"] = true,
  ["RoutePlanner.lua"] = true,
  ["QuestData.lua"] = true,
  ["QuestTargets.lua"] = true,
}
local mapwiseToc = assert(io.open(MAPWISE_DIR .. "\\MapWise.toc", "r"))
for line in mapwiseToc:lines() do
  local fileName = line:match("^([^#].-%.lua)%s*$")
  if fileName and selectedMapWiseFiles[fileName:match("[^\\]+$")] then
    loadChunk(MAPWISE_DIR .. "\\" .. fileName, "MapWise", mapwise, mapwiseEnvironment)
  end
end
mapwiseToc:close()
ToDo.Ports.Set("mapwise", mapwise)
local mapwiseReady, mapwiseError = mapwise.Provider:InitializeCatalogue()
assert(mapwiseReady, mapwiseError or "MapWise could not initialize its QuestieDB catalogue")
local questPlan = mapwise.QuestTargets:Plan(1382)
assert(type(questPlan) == "table" and type(questPlan.goals) == "table"
  and type(questPlan.goals[1]) == "table" and type(questPlan.goals[1].label) == "string",
  "MapWise could not resolve quest 1382's objective label")
for _, questID in ipairs(objectiveQuestIDs) do
  local plan = questID == 1382 and questPlan or mapwise.QuestTargets:Plan(questID)
  assert(type(plan) == "table" and type(plan.goals) == "table",
    "MapWise could not create quest " .. questID .. "'s plan")
  if questID == 577 then
    local rawObjectives = libQuestieDB.Quest.Get(questID, "objectives") or {}
    local requiredByItem = {}
    for _, row in ipairs(rawObjectives[3] or {}) do
      local itemID, count = tonumber(row[1]), tonumber(row[3])
      if itemID and count and count > 0 then requiredByItem[itemID] = count end
    end
    local objectiveText = table.concat(
      libQuestieDB.Quest.Get(questID, "objectivesText") or {}, " ")
    local describedRequired = tonumber(objectiveText:match("%d+"))
    assert(describedRequired and describedRequired > 0,
      "QuestieDB objective text has no count for quest 577")
    -- QuestieDB's structured item row has a zero count here; its objective text supplies 5.
    objectivesByQuest[questID] = {}
    for _, goal in ipairs(plan.goals) do
      objectivesByQuest[questID][#objectivesByQuest[questID] + 1] = {
        text = goal.label,
        type = goal.kind,
        numFulfilled = 0,
        numRequired = requiredByItem[goal.id] or goal.count or describedRequired,
        finished = false,
      }
    end
    assert(#objectivesByQuest[questID] > 0,
      "MapWise has no objectives for quest 577")
  elseif questID == 338 or questID == 95789 then
    objectivesByQuest[questID] = {}
    for _, goal in ipairs(plan.goals) do
      objectivesByQuest[questID][#objectivesByQuest[questID] + 1] = {
        text = goal.label,
        type = goal.kind,
        numFulfilled = 0,
        numRequired = goal.count or 1,
        finished = false,
      }
    end
  elseif plan.goals[1] then
    local goal = plan.goals[1]
    objectivesByQuest[questID] = {
      {
        text = goal.label,
        type = goal.kind,
        numFulfilled = 0,
        numRequired = goal.count or 1,
        finished = false,
      },
    }
  else
    local rawObjectives = libQuestieDB.Quest.Get(questID, "objectives") or {}
    local groups = {
      { index = 1, kind = "monster", textIndex = 2 },
      { index = 2, kind = "object", textIndex = 2 },
      { index = 3, kind = "item", textIndex = 2 },
      { index = 5, kind = "killcredit", textIndex = 3 },
      { index = 6, kind = "spell", textIndex = 2 },
    }
    local objectives = {}
    for _, group in ipairs(groups) do
      for _, row in ipairs(rawObjectives[group.index] or {}) do
        objectives[#objectives + 1] = {
          text = row[group.textIndex] or questTitles[questID],
          type = group.kind,
          numFulfilled = 0,
          numRequired = 1,
          finished = false,
        }
      end
    end
    if rawObjectives[4] then
      objectives[#objectives + 1] = {
        text = questTitles[questID],
        type = "reputation",
        numFulfilled = 0,
        numRequired = 1,
        finished = false,
      }
    end
    if #objectives == 0 then
      for _, text in ipairs(libQuestieDB.Quest.Get(questID, "objectivesText") or {}) do
        objectives[#objectives + 1] = {
          text = text,
          type = "event",
          numFulfilled = 0,
          numRequired = 1,
          finished = false,
        }
      end
    end
    assert(#objectives > 0, "QuestieDB has no objective rows for quest " .. questID)
    objectivesByQuest[questID] = objectives
  end
end

for _, fileName in ipairs({
  "QuestSelection.lua",
  "RouteEventPolicy.lua",
  "RouteEventDiagnostics.lua",
  "RouteActionConfirmation.lua",
  "RouteBuildLifecycle.lua",
  "RouteRefreshCoordinator.lua",
  "FakeWoWState.lua",
  "BookSources.lua",
  "WalkRouteRefinement.lua",
  "GoalModel.lua",
  "QuestXPProjection.lua",
  "GoalPlanner.lua",
}) do
  loadChunk(ADDON_DIR .. "\\" .. fileName, "ToDoTracker", ToDo, ToDo.Ports.Environment())
end
loadChunk(ADDON_DIR .. "\\FlowUpPlanner.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
loadChunk(ADDON_DIR .. "\\TaskExplorer.lua", "ToDoTracker", ToDo, ToDo.Ports.Environment())
local testStates = dofile(TESTS_DIR .. "\\test_state_fixtures.lua")(ToDo, fixtures)
ToDo.RealQuestFixture = {
  questIDs = questIDs,
  questTitles = questTitles,
  objectivesByQuest = objectivesByQuest,
  wow = wow,
}

local buildSpecs = dofile(TESTS_DIR .. "\\real_quest_1382_spec.lua")
for _, spec in ipairs(buildSpecs(
  Harness,
  ToDo,
  libQuestieDB,
  mapwise,
  completeQuests,
  testStates
)) do
  Harness.test("Real quest data: " .. spec.name, spec.callback)
end
local buildGoalSpecs = dofile(TESTS_DIR .. "\\real_quest_goal_spec.lua")
for _, spec in ipairs(buildGoalSpecs(Harness, ToDo, libQuestieDB, mapwise, testStates)) do
  Harness.test("Real quest data: " .. spec.name, spec.callback)
end
Harness.test("Real quest data: Quest 1175 uses objective-text kill counts for XP", function()
  local ports = ToDo.Ports
  local previous = {
    wow = ports.Get("wow"),
    questieDB = ports.Get("questieDB"),
    mapwise = ports.Get("mapwise"),
  }
  local game = setmetatable({
    UnitLevel = function() return 35 end,
    UnitXP = function() return 0 end,
    UnitXPMax = function() return ToDo.QuestXPProjection.XPToNextLevel(35) end,
    GetMaxPlayerLevel = function() return 60 end,
  }, { __index = wow })
  ports.Set("wow", game)
  ports.Set("questieDB", libQuestieDB)
  ports.Set("mapwise", mapwise)

  local ok, testError = pcall(function()
    local objectives, objectiveError = ToDo.QuestieSources.QuestMobObjectives(1175)
    Harness.assertNotNil(objectives, objectiveError)
    Harness.assertEqual(3, #objectives)
    local expectedCounts = { 10, 10, 6 }
    for index, objective in ipairs(objectives) do
      Harness.assertEqual(expectedCounts[index], objective.count,
        "QuestieDB objective text provides the required kill count")
    end

    local details, breakdownError = ToDo.TaskExplorer.GetQuestBreakdown(1175)
    Harness.assertNotNil(details, breakdownError)
    local objectiveRows = {}
    for _, row in ipairs(details) do
      if row.section == "Objective" then
        objectiveRows[#objectiveRows + 1] = row
      end
    end
    Harness.assertEqual(3, #objectiveRows)
    for index, row in ipairs(objectiveRows) do
      local count = tonumber((row.xpText or ""):match("^(%d+)%*%d+ XP$"))
      Harness.assertEqual(expectedCounts[index], count,
        "each kill objective displays XP for its required mob count")
    end
  end)

  for name, endpoint in pairs(previous) do ports.Set(name, endpoint) end
  if not ok then error(testError, 0) end
end)
end
