local ADDON, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end
ToDo.TaskFilters = ToDo.TaskFilters or {}

local MIN_WIDTH, MIN_HEIGHT = 340, 420
local MAX_WIDTH, MAX_HEIGHT = 620, 820
local SETTINGS_WIDTH, SETTINGS_HEIGHT = 390, 640
local ROUTE_REFRESH_DEBOUNCE = 3
local ACCENT = { 0.56, 0.74, 0.72 }
local TEXT = { 0.93, 0.94, 0.95 }
local MUTED = { 0.62, 0.67, 0.71 }
ToDo.AvailableQuest = ToDo.AvailableQuest or {}
ToDo.AvailableQuest.DEFAULT_RADIUS = 500
ToDo.AvailableQuest.MAX_RADIUS = 5000
local sources = {
  { id = "quests", title = "Pending quest objectives", detail = "Route unfinished objectives and their required dungeon-entry steps with local estimates and QuestieDB target data." },
  { id = "availableQuests", title = "Available quests", detail = "Include future Questie quests whose starter types are enabled in Task Explorer." },
  { id = "availableQuestNPC", title = "NPCs", detail = "Include quests offered directly by NPC quest givers.", parent = "availableQuests", compact = true },
  { id = "availableQuestMobDrops", title = "Mob drops", detail = "Include quests started by items dropped by NPCs.", parent = "availableQuests", compact = true },
  { id = "availableQuestOther", title = "Other starters", detail = "Include game objects, items from objects, and faction-available item vendors.", parent = "availableQuests", compact = true },
  { id = "turnIns", title = "Completed quest turn-ins", detail = "Route completed quests to their hand-in locations.", },
  { id = "pvpQuests", title = "PvP quests", detail = "Route unfinished objectives and completed turn-ins tagged as PvP by QuestieDB." },
  { id = "includeDungeons", title = "Include dungeons", detail = "Include dungeon quests across all quest sources." },
  { id = "flightPaths", title = "Untaken flight paths", detail = "Route only flight paths confirmed as unreachable in a saved flight-master snapshot.", group = true },
  { id = "flightPathsUndiscovered", title = "Undiscovered", detail = "Route taxi nodes marked Unreachable in a captured flight-master snapshot.", parent = "flightPaths", compact = true, master = true },
  { id = "skillUpgrades", title = "Skill upgrades", detail = "Choose class skills and profession cap unlocks or recipes.", master = true },
  { id = "classSkills", title = "Class skills", detail = "Spells your class can currently learn at a trainer. Ignore incorrect spell records until removed in Settings.", parent = "skillUpgrades" },
  { id = "firstAidSkill", title = "First Aid", mode = "skill", detail = "Find the next First Aid skill-cap unlock.", parent = "skillUpgrades", compact = true },
  { id = "firstAidRecipes", title = "First Aid", mode = "recipes", detail = "Find unlearned First Aid recipes sold by vendors.", parent = "skillUpgrades", compact = true },
  { id = "cookingSkill", title = "Cooking", mode = "skill", detail = "Find the next Cooking skill-cap unlock.", parent = "skillUpgrades", compact = true },
  { id = "cookingRecipes", title = "Cooking", mode = "recipes", detail = "Find unlearned Cooking recipes sold by vendors.", parent = "skillUpgrades", compact = true },
  { id = "fishingSkill", title = "Fishing", mode = "skill", detail = "Find the next Fishing skill-cap unlock.", parent = "skillUpgrades", compact = true },
  { id = "fishingRecipes", title = "Fishing", mode = "recipes", detail = "Find unlearned Fishing recipes sold by vendors.", parent = "skillUpgrades", compact = true },
  { id = "profession1Skill", detail = "Find the next skill-cap unlock for your first selected profession.", parent = "skillUpgrades", professionSlot = 1, mode = "skill", compact = true },
  { id = "profession1Recipes", detail = "Find unlearned recipes sold for your first selected profession.", parent = "skillUpgrades", professionSlot = 1, mode = "recipes", compact = true },
  { id = "profession2Skill", detail = "Find the next skill-cap unlock for your second selected profession.", parent = "skillUpgrades", professionSlot = 2, mode = "skill", compact = true },
  { id = "profession2Recipes", detail = "Find unlearned recipes sold for your second selected profession.", parent = "skillUpgrades", professionSlot = 2, mode = "recipes", compact = true },
  { id = "books", title = "Books", detail = "Route missing library books and batch their individual turn-ins at your faction's librarian.", master = true },
  { id = "bookPickups", title = "Pick up books", detail = "Route each missing library book from OneForAll's book catalog.", parent = "books", compact = true },
  { id = "bookTurnIns", title = "Turn in books", detail = "Plan a separate hand-in for each carried book and each planned pickup.", parent = "books", compact = true },
}
local sourceDefaults = {
  quests = true,
  availableQuests = true,
  availableQuestNPC = true,
  availableQuestMobDrops = true,
  availableQuestOther = true,
  turnIns = true,
  pvpQuests = true,
  flightPathsUndiscovered = false,
  skillUpgrades = false,
  books = false,
  bookPickups = false,
  bookTurnIns = false,
  classSkills = false,
  firstAidSkill = false,
  firstAidRecipes = false,
  cookingSkill = false,
  cookingRecipes = false,
  fishingSkill = false,
  fishingRecipes = false,
  profession1Skill = false,
  profession1Recipes = false,
  profession2Skill = false,
  profession2Recipes = false,
}
local sourceTaskKinds = {
  classSkills = "classSkill",
}
local routeDisplayDefaults = {
  blizzardWaypoint = true,
  mapWiseRoute = false,
  tomTomArrow = false,
}
local DEFAULT_QUEST_LEVEL_GAP = 2
local DEFAULT_AVAILABLE_QUEST_LEVEL_GAP = 5
local MAX_QUEST_LEVEL_GAP = 60
ToDo.RouteObjective = ToDo.RouteObjective or {}
ToDo.RouteObjective.TRAVEL_TIME = "travelTime"
ToDo.RouteObjective.XP_PER_TRAVEL_TIME = "xpPerTravelTime"
ToDo.GoalUI = ToDo.GoalUI or {}
local QUEST_OBJECTIVE_FALLBACKS = {
  { id = "all", label = "All alternatives", categories = { "auctionHouse", "farming", "crafting" } },
  { id = "auction_house", label = "AH fallback", categories = { "auctionHouse" } },
  { id = "farming", label = "Drop fallback", categories = { "farming" } },
  { id = "none", label = "No fallback", categories = {} },
}

ToDo.RouteObjective.Normalize = function()
  return ToDo.RouteObjective.TRAVEL_TIME
end

local frame, settingsFrame, launcher
local RenderSettings
local CreateSettingsWindow
local OpenSettingsWindow
local ToggleSettingsWindow
local rows = {}
local routeGapRows = {}
local routeStartGapRow
local routeTravelRows = {}
local sourceRows = {}
local routeSteps = {}
local activeStepIndex
local routeTravelTime
ToDo.AvailableQuest.projection = ToDo.AvailableQuest.projection or {}
local mapWiseRouteGeneration = 0
local sourceTaskCountDetails = {}
local unmappedGroups = {}
local unmappedExpanded = false
local immediateWaypointHandoff
local tomTomWaypointUID
local mapwiseRouteOwned = false
local mapwiseRouteGoal
local mapwiseRouteActiveRoute
local db
local diagnosticChatFrame
local autoRouteEnabled = false
local routeBuildLifecycle = ToDo.RouteBuildLifecycle.New()
local routeRefreshCoordinator
local questLogStateTracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
local taxiCaptureGeneration = 0
local autoOpenOnLoginHandled = false
local routeStartGapElapsed = 0
local ScheduleRouteRefresh
local sourceTaskCounts = {}
local sourceTaskCountWarnings = {}
local sourceTaskCountsDirty = true
local sourceTaskCountGeneration = 0
local sourceTaskCountRefreshRunning = false
local InvalidateSourceTaskCounts
local StartSourceTaskCountRefresh
local SetStatus
local RenderOpenWindows
ToDo.RouteEventTraceState = ToDo.RouteEventTraceState or { pending = {} }
local MAX_FLIGHT_PATH_LOG_ENTRIES = 120
local MAX_FLIGHT_PATH_LOG_LINE_LENGTH = 1400

local function Number(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local RouteGeometry = ToDo.RouteGeometry

ToDo.TaskFilters.IsEnabled = function(id)
  local selected = db and db.taskFilters
  if id == "includeDungeons" then return db and db.includeDungeons == true or false end
  if id == "flightPaths" then id = "flightPathsUndiscovered" end
  return type(selected) == "table" and selected[id] == true or false
end
ToDo.TaskFilters.GetExplorerOptions = function(tabID)
  local options = {
    quests = {
      { id = "quests", label = "Quest objectives" },
      { id = "availableQuests", label = "Available quests" },
      { id = "availableQuestNPC", label = "NPC starters" },
      { id = "availableQuestMobDrops", label = "Mob drops" },
      { id = "availableQuestOther", label = "Other starters" },
      { id = "turnIns", label = "Quest turn-ins" },
      { id = "pvpQuests", label = "PvP quests" },
      { id = "includeDungeons", label = "Include dungeons" },
    },
    flight = {
      { id = "flightPathsUndiscovered", label = "Undiscovered flight paths" },
    },
    books = {
      { id = "books", label = "Books" },
    },
    skills = {
      { id = "skillUpgrades", label = "All skill tasks" },
      { id = "classSkills", label = "Class skills" },
      { id = "firstAidSkill", label = "First Aid caps" },
      { id = "firstAidRecipes", label = "First Aid recipes" },
      { id = "cookingSkill", label = "Cooking caps" },
      { id = "cookingRecipes", label = "Cooking recipes" },
      { id = "fishingSkill", label = "Fishing caps" },
      { id = "fishingRecipes", label = "Fishing recipes" },
      { id = "profession1Skill", label = "Profession 1 caps" },
      { id = "profession1Recipes", label = "Profession 1 recipes" },
      { id = "profession2Skill", label = "Profession 2 caps" },
      { id = "profession2Recipes", label = "Profession 2 recipes" },
    },
  }
  local result = {}
  for _, option in ipairs(options[tabID] or {}) do
    result[#result + 1] = { id = option.id, label = option.label }
  end
  return result
end
ToDo.AvailableQuest.IsBlacklisted = function(questID)
  questID = tonumber(questID)
  if not db or not Number(questID) or type(db.availableQuestBlacklist) ~= "table" then
    return false
  end
  return db.availableQuestBlacklist[questID] ~= nil
    or db.availableQuestBlacklist[tostring(questID)] ~= nil
end
ToDo.AvailableQuest.GetBlacklistRows = function()
  local result, seen = {}, {}
  for questID, title in pairs(db and db.availableQuestBlacklist or {}) do
    questID = tonumber(questID)
    if Number(questID) and questID > 0 and questID == math.floor(questID)
      and not seen[questID] then
      seen[questID] = true
      result[#result + 1] = {
        questID = questID,
        title = type(title) == "string" and title ~= "" and title
          or ("Quest #" .. tostring(questID)),
      }
    end
  end
  table.sort(result, function(first, second) return first.questID < second.questID end)
  return result
end
ToDo.AvailableQuest.RemoveBlacklist = function(questID)
  questID = tonumber(questID)
  if not db or not Number(questID) or questID <= 0 or questID ~= math.floor(questID) then
    return false, "A valid blacklisted quest ID is required."
  end
  local existed = db.availableQuestBlacklist[questID] ~= nil
    or db.availableQuestBlacklist[tostring(questID)] ~= nil
  db.availableQuestBlacklist[questID] = nil
  db.availableQuestBlacklist[tostring(questID)] = nil
  if existed and InvalidateSourceTaskCounts then InvalidateSourceTaskCounts() end
  return existed
end
local function FlightPathsEnabled()
  return ToDo.TaskFilters.IsEnabled("flightPathsUndiscovered")
end
local function SourceGroupEnabled(id)
  return id == "flightPaths" or ToDo.TaskFilters.IsEnabled(id)
end
local function FlightPathSourceID(stop)
  if stop.flightPathStatus == "undiscovered" then return "flightPathsUndiscovered" end
end
ToDo.TaskFilters.HasAvailableQuestCategories = function()
  local selected = db and db.taskFilters or {}
  return selected.availableQuests == true
    and (selected.availableQuestNPC == true
      or selected.availableQuestMobDrops == true or selected.availableQuestOther == true)
end
ToDo.AvailableQuest.SelectedCategories = function()
  local selected = db and db.taskFilters or {}
  return {
    npc = selected.availableQuestNPC == true,
    mobDrops = selected.availableQuestMobDrops == true,
    other = selected.availableQuestOther == true,
  }
end
ToDo.TaskFilters.AddStop = function(stops, _, stop, id)
  if ToDo.TaskFilters.IsEnabled(id) then
    stops[#stops + 1] = stop
  end
end
ToDo.TaskFilters.SetEnabled = function(id, enabled)
  if type(id) ~= "string" or type(enabled) ~= "boolean" then
    return nil, "A task filter ID and boolean state are required."
  end
  if not db or type(db.taskFilters) ~= "table" then
    return nil, "Task filters are not initialized."
  end
  local changed = false
  if id == "includeDungeons" then
    if db.includeDungeons == enabled then return false end
    db.includeDungeons = enabled
  elseif sourceDefaults[id] ~= nil then
    if db.taskFilters[id] == enabled then
      if id ~= "books" and id ~= "skillUpgrades" then return false end
    end
    db.taskFilters[id] = enabled
    changed = true
    if enabled and (id == "availableQuestNPC"
      or id == "availableQuestMobDrops" or id == "availableQuestOther") then
      db.taskFilters.availableQuests = true
    end
  else
    return nil, "Unknown task filter: " .. id
  end

  if id == "books" then
    for _, childID in ipairs({ "bookPickups", "bookTurnIns" }) do
      if db.taskFilters[childID] ~= enabled then
        db.taskFilters[childID] = enabled
        changed = true
      end
    end
  elseif id == "skillUpgrades" then
    for _, source in ipairs(sources) do
      if source.parent == "skillUpgrades"
        and db.taskFilters[source.id] ~= enabled then
        db.taskFilters[source.id] = enabled
        changed = true
      end
    end
  elseif id:match("Skill$") or id:match("Recipes$") or id == "classSkills" then
    db.taskFilters.skillUpgrades = true
    changed = true
  end
  if id == "includeDungeons" then changed = true end
  if not changed then return false end

  local shouldAutoRebuild = ToDo.RouteAutoRebuild.CanRun()
  if InvalidateSourceTaskCounts then InvalidateSourceTaskCounts() end
  local refresh = {}
  if id == "quests" or id == "turnIns" or id == "pvpQuests"
    or id == "includeDungeons" then
    refresh.questObjectives = true
    refresh.pvpQuests = true
  end
  if id == "availableQuests" or id == "availableQuestNPC"
    or id == "availableQuestMobDrops" or id == "availableQuestOther"
    or id == "includeDungeons" then
    refresh.availableQuests = true
  end
  if id == "skillUpgrades" or id:match("Skill$") or id:match("Recipes$") then
    refresh.skillUpgrades = true
  end
  if id == "books" or id == "bookPickups" or id == "bookTurnIns" then
    refresh.books = true
  end
  if id == "flightPathsUndiscovered" then refresh.flightPaths = true end
  if next(refresh) then ToDo.RouteSourceCache.Queue(refresh) end

  routeSteps = {}
  activeStepIndex = nil
  routeTravelTime = nil
  autoRouteEnabled = false
  routeBuildLifecycle:InvalidateRefresh()
  RenderOpenWindows()
  if shouldAutoRebuild then
    ScheduleRouteRefresh(false, "Task filters changed")
  else
    SetStatus("Task filters changed. Build the route to apply them.")
  end
  return true
end

local function SetColor(region, color)
  region:SetTextColor(color[1], color[2], color[3])
end

local function NormalizeQuestLevelGap(value, defaultValue)
  value = tonumber(value)
  if not Number(value) then return defaultValue or DEFAULT_QUEST_LEVEL_GAP end
  return math.max(0, math.min(MAX_QUEST_LEVEL_GAP, math.floor(value)))
end

ToDo.AvailableQuest.NormalizeRadius = function(value)
  value = tonumber(value)
  if not Number(value) then return ToDo.AvailableQuest.DEFAULT_RADIUS end
  return math.max(0, math.min(ToDo.AvailableQuest.MAX_RADIUS, math.floor(value)))
end

local function NormalizeQuestObjectiveFallback(value)
  if value == "all" then return value end
  return "all"
end

local function QuestObjectiveFallbackOption()
  local selected = NormalizeQuestObjectiveFallback(db and db.questObjectiveFallback)
  for _, option in ipairs(QUEST_OBJECTIVE_FALLBACKS) do
    if option.id == selected then return option end
  end
  return QUEST_OBJECTIVE_FALLBACKS[1]
end

local function ProfessionTitle(slot)
  local fallback = "Selected profession " .. slot
  local game = ToDo.Ports.Get("wow")
  if type(game) ~= "table" or type(game.GetProfessions) ~= "function"
    or type(game.GetProfessionInfo) ~= "function" then return fallback end
  local first, second = game.GetProfessions()
  local index = slot == 1 and first or second
  if type(index) ~= "number" then return fallback end
  local name = game.GetProfessionInfo(index)
  return type(name) == "string" and name ~= "" and name or fallback
end

local function SourceTitle(source)
  local title = source.professionSlot and ProfessionTitle(source.professionSlot) or source.title
  if source.mode then title = title .. (source.mode == "skill" and " - skill" or " - recipes") end
  return title
end

local function QuestieDatabase()
  local questieDB = ToDo.Ports.Get("questieDB")
  if type(questieDB) == "table" and type(questieDB.GetQuest) == "function"
    and type(questieDB.GetNPC) == "function" and type(questieDB.GetObject) == "function"
    and type(questieDB.GetItem) == "function" then
    return questieDB
  end
  local questie = ToDo.Ports.Get("questie")
  if type(questie) == "table" and type(questie.ImportModule) == "function" then
    questieDB = questie:ImportModule("QuestieDB")
  end
  return type(questieDB) == "table" and questieDB or nil
end

ToDo.AvailableQuest.QuestieModules = function()
  local loader = ToDo.Ports.Get("questie")
  if type(loader) ~= "table" or type(loader.ImportModule) ~= "function" then
    return nil, nil, nil
  end
  local availableOK, available = pcall(loader.ImportModule, loader, "AvailableQuests")
  local zoneOK, zoneDB = pcall(loader.ImportModule, loader, "ZoneDB")
  if not availableOK or type(available) ~= "table"
    or not zoneOK or type(zoneDB) ~= "table" then
    return nil, nil, nil
  end
  return available, zoneDB, QuestieDatabase()
end

local function DungeonQuestStatus(questID)
  local questieDB = QuestieDatabase()
  local game = ToDo.Ports.Get("wow")
  local dungeonTagID = 81
  if type(questieDB) == "table" and type(questieDB.questTagIds) == "table"
    and Number(questieDB.questTagIds.DUNGEON) then
    dungeonTagID = questieDB.questTagIds.DUNGEON
  end

  local nativeAvailable = false
  if type(game) == "table" and type(game.C_QuestLog) == "table"
    and type(game.C_QuestLog.GetQuestTagInfo) == "function" then
    local ok, info = pcall(game.C_QuestLog.GetQuestTagInfo, questID)
    if ok then
      nativeAvailable = true
      if type(info) == "table" then
        local tagID = tonumber(info.tagID)
        local tagName = type(info.tagName) == "string" and info.tagName:lower()
        if tagID == dungeonTagID or tagName == "dungeon" then return true, true end
      end
    end
  end

  if type(questieDB) == "table" and type(questieDB.IsDungeonQuest) == "function" then
    local ok, isDungeon = pcall(questieDB.IsDungeonQuest, questID)
    if ok and type(isDungeon) == "boolean" then return isDungeon, true end
  end

  if nativeAvailable then return false, true end
  return nil, false
end

local function PvPQuestStatus(questID)
  local questieDB = QuestieDatabase()
  if type(questieDB) ~= "table" then return nil end
  if type(questieDB.GetQuestTagInfo) == "function" then
    local tagOK, tagID, tagName = pcall(questieDB.GetQuestTagInfo, questID)
    if tagOK and (tagID ~= nil or tagName ~= nil) then
      local pvpTagID = tonumber(type(questieDB.questTagIds) == "table"
        and questieDB.questTagIds.PVP) or 41
      if tonumber(tagID) == pvpTagID
        or type(tagName) == "string" and tagName:lower() == "pvp" then
        return true
      end
      return false
    end
  end
  if type(questieDB.IsPvPQuest) == "function" then
    local ok, isPvP = pcall(questieDB.IsPvPQuest, questID)
    if ok and type(isPvP) == "boolean" then return isPvP end
  end
  return nil
end

local function HasQuestSources()
  return ToDo.TaskFilters.IsEnabled("quests") or ToDo.TaskFilters.IsEnabled("turnIns")
    or ToDo.TaskFilters.IsEnabled("pvpQuests")
end

ToDo.QuestRoute = ToDo.QuestRoute or {}
ToDo.QuestRoute.ReadQuestLogRows = function(game)
  local questLog = type(game) == "table" and game.C_QuestLog
  local getInfo = type(questLog) == "table" and questLog.GetInfo
  local getCount = type(questLog) == "table" and questLog.GetNumQuestLogEntries
  local isComplete = type(questLog) == "table" and questLog.IsComplete
  if type(getInfo) == "function" and type(getCount) == "function" then
    local countOK, entryCount = pcall(getCount)
    if not countOK or type(entryCount) ~= "number" or entryCount < 0 then
      return nil, nil, "The WoW quest log entry count is unavailable: " .. tostring(entryCount)
    end
    local rows = {}
    for index = 1, entryCount do
      local infoOK, info = pcall(getInfo, index)
      if not infoOK then
        return nil, nil, "Could not read WoW quest-log entry " .. tostring(index)
          .. ": " .. tostring(info)
      end
      if type(info) == "table" and info.isHeader ~= true then
        local questID = tonumber(info.questID)
        if questID and questID > 0 then
          local complete = info.isComplete
          if type(complete) ~= "boolean" and type(isComplete) == "function" then
            local completeOK, value = pcall(isComplete, questID)
            if completeOK and type(value) == "boolean" then complete = value end
          end
          if type(complete) ~= "boolean" then
            return nil, nil, "WoW did not provide completion state for quest #"
              .. tostring(questID) .. "."
          end
          rows[#rows + 1] = {
            id = questID,
            title = info.title,
            level = tonumber(info.level),
            complete = complete,
          }
        end
      end
    end
    return rows, { available = true, ready = true, count = #rows }
  end

  local getLegacyCount = type(game) == "table" and game.GetNumQuestLogEntries
  local getLegacyTitle = type(game) == "table" and game.GetQuestLogTitle
  if type(getLegacyCount) == "function" and type(getLegacyTitle) == "function" then
    local countOK, entryCount = pcall(getLegacyCount)
    if not countOK or type(entryCount) ~= "number" or entryCount < 0 then
      return nil, nil, "The WoW quest log entry count is unavailable: " .. tostring(entryCount)
    end
    local rows = {}
    for index = 1, entryCount do
      local titleOK, title, level, _, isHeader, _, complete, _, questID =
        pcall(getLegacyTitle, index)
      if not titleOK then
        return nil, nil, "Could not read WoW quest-log entry " .. tostring(index)
          .. ": " .. tostring(title)
      end
      questID = tonumber(questID)
      if not isHeader and questID and questID > 0 then
        if type(complete) ~= "boolean" then
          return nil, nil, "WoW did not provide completion state for quest #"
            .. tostring(questID) .. "."
        end
        rows[#rows + 1] = {
          id = questID,
          title = title,
          level = tonumber(level),
          complete = complete,
        }
      end
    end
    return rows, { available = true, ready = true, count = #rows }
  end
  return nil, nil, "WoW quest-log APIs are unavailable."
end

local function SelectedQuestIDs(includeDisabledSources, pvpOnly)
  local game = ToDo.Ports.Get("wow")
  local questRows, meta, logError = ToDo.QuestRoute.ReadQuestLogRows(game)
  if type(questRows) ~= "table" or type(meta) ~= "table" then
    return nil, nil, logError or "WoW cannot read the current quest log."
  end
  local objectiveIDs, turnInIDs, selectionStats = ToDo.QuestSelection.Select(questRows, {
    taskFilters = db and db.taskFilters or {},
    includeDisabledSources = includeDisabledSources == true,
    includeDungeons = not db or db.includeDungeons ~= false,
    pvpOnly = pvpOnly,
    pvpStatus = PvPQuestStatus,
    dungeonStatus = DungeonQuestStatus,
  })
  return objectiveIDs, turnInIDs, nil, meta.ready ~= true and meta.count > 0,
    0, selectionStats.excludedDungeons,
    selectionStats.dungeonUnknown, selectionStats.pvpUnclassified
end

local function QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown, pvpUnclassified)
  local notes = {}
  if excludedDungeons > 0 then
    notes[#notes + 1] = string.format("%d dungeon quests excluded.", excludedDungeons)
  end
  if dungeonUnknown > 0 then
    notes[#notes + 1] = string.format(
      "Dungeon classification was unavailable for %d quests; those quests were kept.", dungeonUnknown)
  end
  if pvpUnclassified > 0 then
    notes[#notes + 1] = string.format(
      "PvP tags were unavailable for %d quests; they cannot be assigned to the PvP Quests source.", pvpUnclassified)
  end
  return table.concat(notes, " ")
end

local function SkillSourcesEnabled()
  if not ToDo.TaskFilters.IsEnabled("skillUpgrades") then return false end
  for _, source in ipairs(sources) do
    if source.parent == "skillUpgrades" and db.taskFilters[source.id] == true then return true end
  end
  return false
end

local function QuestieReadyForSelectedSources()
  if not HasQuestSources()
    and not (ToDo.TaskFilters.IsEnabled("availableQuests")
      and ToDo.TaskFilters.HasAvailableQuestCategories())
    and not SkillSourcesEnabled() then
    return true
  end
  local questie = ToDo.Ports.Get("questie")
  local questieAPI = type(questie) == "table" and questie.API
  return type(questieAPI) ~= "table" or type(questieAPI.isReady) ~= "boolean"
    or questieAPI.isReady
end

local function HasRouteSources()
  return HasQuestSources()
    or ToDo.TaskFilters.IsEnabled("availableQuests")
      and ToDo.TaskFilters.HasAvailableQuestCategories()
    or FlightPathsEnabled()
    or SkillSourcesEnabled()
    or ToDo.TaskFilters.IsEnabled("books")
      and (db.taskFilters.bookPickups or db.taskFilters.bookTurnIns)
end

ToDo.RouteAutoRebuild = ToDo.RouteAutoRebuild or {}
ToDo.RouteAutoRebuild.IsEnabled = function()
  return db ~= nil and db.autoRebuildOnEvents == true
end

ToDo.RouteAutoRebuild.CanRun = function()
  return ToDo.RouteAutoRebuild.IsEnabled() and autoRouteEnabled and HasRouteSources()
end

ToDo.RouteAutoRebuild.SetEnabled = function(enabled)
  if not db then return false end
  db.autoRebuildOnEvents = enabled == true
  if db.autoRebuildOnEvents then return true end

  routeBuildLifecycle:InvalidateRefresh()
  routeBuildLifecycle:TakePendingRefresh()
  if frame and frame.routeBuildPendingForCombat and not frame.routeBuildPendingManual then
    frame.routeBuildPendingForCombat = nil
    frame.routeBuildPendingForce = nil
    frame.routeBuildPendingTrigger = nil
  end
  return true
end

SetStatus = function(message)
  message = message or ""
  if frame then
    if frame.routeBuildProgressStatus and message ~= frame.routeBuildProgressStatus then
      frame.routeBuildProgressStatus = nil
    end
    if frame.status then frame.status:SetText(message) end
  end
  if settingsFrame and settingsFrame.status then settingsFrame.status:SetText(message or "") end
end

ToDo.RouteProgress = ToDo.RouteProgress or {}
function ToDo.RouteProgress.SetRefinement(completed, total)
  ToDo.RouteProgress.active = Number(total) and total > 0 or false
  ToDo.RouteProgress.completed = completed
  ToDo.RouteProgress.total = total
  local function set(progress)
    if not progress then return end
    if not Number(total) or total <= 0 then
      progress:Hide()
      return
    end
    local value = Number(completed) and completed or 0
    progress:SetMinMaxValues(0, total)
    progress:SetValue(math.max(0, math.min(value, total)))
    progress:Show()
  end
  set(frame and frame.refinementProgress)
  set(settingsFrame and settingsFrame.refinementProgress)
end

function ToDo.RouteProgress.ClearRefinement()
  ToDo.RouteProgress.active = false
  ToDo.RouteProgress.completed = nil
  ToDo.RouteProgress.total = nil
  local function clear(progress)
    if not progress then return end
    progress:SetValue(0)
    progress:Hide()
  end
  clear(frame and frame.refinementProgress)
  clear(settingsFrame and settingsFrame.refinementProgress)
end

RenderOpenWindows = function()
  local targeting = ToDo.Targeting
  if frame and frame:IsShown() and frame.Render then
    frame:Render()
  elseif type(targeting) == "table" and type(targeting.UpdateSavedMacro) == "function" then
    targeting.UpdateSavedMacro()
  end
  if settingsFrame and settingsFrame:IsShown() and settingsFrame.Render then settingsFrame:Render() end
end

local function AddUnmapped(rows, source, title, reason, task)
  rows[#rows + 1] = {
    source = source,
    title = type(title) == "string" and title ~= "" and title or "Unlabeled task",
    reason = type(reason) == "string" and reason ~= "" and reason or "No location was resolved.",
    task = type(task) == "table" and task or nil,
  }
end

local function GroupUnmappedRows(rows)
  local groups, bySource = {}, {}
  for _, row in ipairs(rows or {}) do
    local group = bySource[row.source]
    if not group then
      group = { title = row.source, items = {} }
      bySource[row.source] = group
      groups[#groups + 1] = group
    end
    group.items[#group.items + 1] = row
  end
  return groups
end

local function CountUnmappedRows(groups)
  local count = 0
  for _, group in ipairs(groups or {}) do count = count + #group.items end
  return count
end

local function YieldRouteBuild(message)
  if not ToDo._headlessRouteBuild then
    if frame then frame.routeBuildProgressStatus = message end
    SetStatus(message)
  end
  coroutine.yield()
end

local function IsGenericPointLabel(label)
  if type(label) ~= "string" or label == "" then return true end
  local prefix = label:match("^(.-) · ") or label
  prefix = prefix:lower():gsub("^%s+", ""):gsub("%s+$", "")
  return prefix == "map point" or prefix == "map marker" or prefix == "map location" or prefix == "location"
    or prefix == "kartenpunkt" or prefix == "kartenmarker" or prefix == "ort"
end

local function StepLocation(step)
  local point = step.point
  local api = ToDo.Ports.Get("mapwise")
  local routeUI = type(api) == "table" and api.RouteUI
  if type(routeUI) == "table" and type(routeUI.PointLabel) == "function" then
    local label = routeUI:PointLabel(point)
    if not IsGenericPointLabel(label) then return label end
  end
  if not IsGenericPointLabel(point.n) then return point.n end
  local zoneID = tonumber(point.zone)
  local game = ToDo.Ports.Get("wow")
  if zoneID and type(game) == "table" and type(game.C_Map) == "table"
    and type(game.C_Map.GetMapInfo) == "function" then
    local ok, info = pcall(game.C_Map.GetMapInfo, zoneID)
    if ok and type(info) == "table" and type(info.name) == "string" and info.name ~= "" then
      if Number(point.mx) and Number(point.my) then
        return string.format("%s (%.1f%%, %.1f%%)", info.name, point.mx * 100, point.my * 100)
      end
      return info.name
    end
  end
  if Number(point.mx) and Number(point.my) then
    return string.format("Map point (%.1f%%, %.1f%%)", point.mx * 100, point.my * 100)
  end
  if Number(point.c) and Number(point.x) and Number(point.y) then
    return string.format("World map %d (%.1f, %.1f)", point.c, point.x, point.y)
  end
  return "Unknown map location"
end

local function TaskSourceLabel(step)
  if step.kind == "turnin" and step.futureTurnIn then
    return "FUTURE QUEST HAND-IN"
  end
  if step.futureUntilAccepted
    or (step.kind == "objective" and step.futureQuestStage) then
    return "FUTURE QUEST OBJECTIVE"
  end
  local labels = {
    objective = "QUEST OBJECTIVE",
    dungeonEntry = "DUNGEON ENTRY",
    availableQuest = "AVAILABLE QUEST",
    turnin = "QUEST COMPLETION",
    flightPath = "FLIGHT PATH",
    bookPickup = "BOOK PICKUP",
    bookTurnIn = "BOOK TURN-IN",
    classSkill = "CLASS SKILL",
    professionSkill = "PROFESSION SKILL",
    skillTarget = "PROFESSION SKILL TARGET",
    professionRecipe = "PROFESSION RECIPE",
    firstAidSkill = "FIRST AID SKILL",
    firstAidRecipe = "FIRST AID RECIPE",
    cookingSkill = "COOKING SKILL",
    cookingRecipe = "COOKING RECIPE",
    fishingSkill = "FISHING SKILL",
    fishingRecipe = "FISHING RECIPE",
  }
  return labels[step.kind] or "TASK"
end

local function TaskSourceIcon(step)
  local icons = {
    objective = "Interface\\Icons\\INV_Misc_Map_01",
    dungeonEntry = "Interface\\Icons\\Achievement_Dungeon_ClassicDungeonMaster",
    availableQuest = "Interface\\GossipFrame\\AvailableQuestIcon",
    turnin = "Interface\\GossipFrame\\ActiveQuestIcon",
    flightPath = "Interface\\MINIMAP\\TRACKING\\FlightMaster",
    bookPickup = "Interface\\Icons\\INV_Misc_Book_09",
    bookTurnIn = "Interface\\Icons\\INV_Misc_Book_09",
    classSkill = "Interface\\GossipFrame\\TrainerGossipIcon",
    professionSkill = "Interface\\GossipFrame\\TrainerGossipIcon",
    skillTarget = "Interface\\GossipFrame\\TrainerGossipIcon",
    professionRecipe = "Interface\\Icons\\INV_Scroll_05",
    firstAidSkill = "Interface\\Icons\\Spell_Holy_SealOfSacrifice",
    firstAidRecipe = "Interface\\Icons\\Spell_Holy_SealOfSacrifice",
    cookingSkill = "Interface\\Icons\\INV_Misc_Food_15",
    cookingRecipe = "Interface\\Icons\\INV_Misc_Food_15",
    fishingSkill = "Interface\\Icons\\Trade_Fishing",
    fishingRecipe = "Interface\\Icons\\Trade_Fishing",
  }
  return icons[step.kind]
end

local function QuestObjectiveDetails(objective, fallback)
  local label
  if type(objective) == "table" and type(objective.text) == "string" and objective.text ~= "" then
    label = objective.text
  elseif type(fallback) == "string" and fallback ~= "" then
    label = fallback
  else
    label = "Quest objective"
  end
  local progressText
  if type(objective) == "table" and Number(objective.current) and Number(objective.required)
    and objective.required > 0 then
    local updated, replacements = label:gsub("(%d+)(%s*/%s*)(%d+)", function(_, separator)
      return tostring(objective.current) .. separator .. tostring(objective.required)
    end, 1)
    if replacements > 0 then
      label = updated
    else
      progressText = string.format("%d/%d", objective.current, objective.required)
    end
  end
  return label, progressText
end

local function ObjectiveComplete(objective)
  if type(objective) ~= "table" then return false end
  if objective.finished == true then return true end
  if Number(objective.current) and Number(objective.required)
    and objective.required > 0 and objective.current >= objective.required then
    return true
  end
  if type(objective.text) == "string" then
    local current, required = objective.text:match("(%d+)%s*/%s*(%d+)")
    current, required = tonumber(current), tonumber(required)
    return Number(current) and Number(required) and required > 0 and current >= required
  end
  return false
end

local function NormalizeObjectiveLabel(value)
  if type(value) ~= "string" then return "" end
  value = value:lower():gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
  value = value:gsub("[%p]", " "):gsub("%s+", " ")
  return value:gsub("^%s+", ""):gsub("%s+$", "")
end

local function FindItemObjectiveIndex(goal, objectives)
  local itemName = type(goal) == "table" and goal.record and goal.record.name
  if type(itemName) ~= "string" or itemName == "" then
    itemName = type(goal) == "table" and goal.label
    if type(itemName) == "string" then
      itemName = itemName:gsub("^%s*%d+%s*[xX×]%s*", "")
    end
  end
  local game = ToDo.Ports.Get("wow")
  if (type(itemName) ~= "string" or itemName == "")
    and type(game) == "table" and type(game.GetItemInfo) == "function" then
    local ok, name = pcall(game.GetItemInfo, goal and goal.id)
    if ok then itemName = name end
  end
  local itemLabel = NormalizeObjectiveLabel(itemName)
  if #itemLabel < 3 then return end
  local found
  for index, objective in ipairs(objectives) do
    local text = NormalizeObjectiveLabel(objective.text)
    if text:find(itemLabel, 1, true) then
      if found then return end
      found = index
    end
  end
  return found
end

local function ItemObjectiveProgress(goal, objective)
  local game = ToDo.Ports.Get("wow")
  if type(goal) ~= "table" or goal.kind ~= "item" or not Number(goal.id)
    or type(game) ~= "table" then
    return nil, nil, false
  end
  local count
  local itemAPI = game.C_Item
  local getItemCount = type(itemAPI) == "table" and itemAPI.GetItemCount
  if type(getItemCount) == "function" then
    local ok, value = pcall(getItemCount, goal.id)
    if ok and Number(value) then count = value end
  end
  if not Number(count) and type(game.GetItemCount) == "function" then
    local ok, value = pcall(game.GetItemCount, goal.id)
    if ok and Number(value) then count = value end
  end
  local required = type(objective) == "table" and Number(objective.required)
      and objective.required > 0 and objective.required
    or Number(goal.count) and goal.count > 0 and goal.count or nil
  if type(objective) == "table" and Number(objective.current) then
    count = math.max(count or 0, objective.current)
  end
  if not count then return nil, required, false end
  return count, required, required ~= nil and count >= required
end

ToDo.QuestObjectiveProgress = ToDo.QuestObjectiveProgress or {}
ToDo.QuestObjectiveProgress.IsComplete = ObjectiveComplete
ToDo.QuestObjectiveProgress.Details = QuestObjectiveDetails
ToDo.QuestObjectiveProgress.ItemProgress = ItemObjectiveProgress
ToDo.QuestObjectiveProgress.MobTargetIDs = function(goal, objectiveData, itemSources)
  local ids, seen = {}, {}
  local function add(value)
    local id = tonumber(value)
    if Number(id) and id > 0 and id == math.floor(id) and not seen[id] then
      seen[id] = true
      ids[#ids + 1] = id
    end
  end
  if type(goal) == "table" and goal.kind == "npc" then
    add(goal.id)
    add(type(objectiveData) == "table" and objectiveData.RootId)
    for _, id in pairs(type(objectiveData) == "table"
      and type(objectiveData.IdList) == "table" and objectiveData.IdList or {}) do
      add(id)
    end
  elseif type(goal) == "table" and goal.kind == "item" then
    local sourceIDs = itemSources and itemSources.questieMobDropKnown
      and itemSources.questieMobDropIDs or itemSources and itemSources.farmingMobIDs
    for _, id in pairs(type(sourceIDs) == "table" and sourceIDs or {}) do
      add(id)
    end
  end
  return ids
end
ToDo.QuestObjectiveProgress.ApplyTaskMetadata = function(stop, goal, objectiveData,
    objective, goals, matches, objectiveIndex)
  if type(goal) ~= "table" and type(goals) == "table" and type(matches) == "table" then
    for goalIndex, matchedIndex in pairs(matches) do
      if matchedIndex == objectiveIndex then
        goal = goals[goalIndex]
        break
      end
    end
  end
  local goalKind = type(goal) == "table" and goal.kind or nil
  local objectiveType = type(objectiveData) == "table"
    and type(objectiveData.Type) == "string" and objectiveData.Type:lower() or ""
  local objectiveKind = NormalizeObjectiveLabel(objective and objective.kind)
  local isItemObjective = goalKind == "item" or objectiveType == "item"
    or objectiveKind == "item"
  local isMobObjective = objectiveType == "monster" or objectiveType == "killcredit"
    or objectiveKind == "monster" or objectiveKind == "kill"
    or objectiveKind == "killcredit"
  local activity = isItemObjective and "collect" or isMobObjective and "kill"
  if not activity then return end

  local current = type(objective) == "table" and tonumber(objective.numFulfilled) or nil
  local required = type(objective) == "table" and tonumber(objective.numRequired) or nil
  if not Number(required) or required <= 0 then required = nil end
  if type(goal) == "table" then
    local goalCount = tonumber(goal.count)
    required = required or Number(goalCount) and goalCount > 0 and goalCount or nil
    if goalKind == "item" then
      local itemCount, itemRequired = ItemObjectiveProgress(goal, objective)
      current = itemCount or current
      required = itemRequired or required
    end
  end
  stop.objectiveTaskType = activity
  stop.objectiveCurrent = current or 0
  stop.objectiveCurrentKnown = Number(current)
  stop.objectiveRequired = required
  if goalKind == "item" and Number(tonumber(goal.id)) then
    stop.objectiveItemID = tonumber(goal.id)
    stop.inventoryTracked = true
  end
end
ToDo.QuestObjectiveProgress.POINT_CLUSTER_RADIUS = 50
ToDo.QuestObjectiveProgress.MAX_POINT_CLUSTER_RADIUS = 1000
ToDo.QuestObjectiveProgress.NormalizeClusterRadius = function(value)
  value = tonumber(value)
  if not Number(value) then return ToDo.QuestObjectiveProgress.POINT_CLUSTER_RADIUS end
  return math.max(0, math.min(ToDo.QuestObjectiveProgress.MAX_POINT_CLUSTER_RADIUS, math.floor(value)))
end
ToDo.QuestObjectiveProgress.ClusterPoints = function(points, radius)
  if type(points) ~= "table" or #points < 2 then return points end
  if radius == nil then radius = db and db.questObjectiveClusterRadius end
  radius = ToDo.QuestObjectiveProgress.NormalizeClusterRadius(radius)
  if radius <= 0 then return points end

  local clusters, buckets = {}, {}
  local radiusSquared = radius * radius
  for _, point in ipairs(points) do
    if type(point) == "table" and Number(point.c)
      and Number(point.x) and Number(point.y) then
      local cellX, cellY = math.floor(point.x / radius), math.floor(point.y / radius)
      local continentBuckets = buckets[point.c]
      if not continentBuckets then
        continentBuckets = {}
        buckets[point.c] = continentBuckets
      end

      local match
      for offsetX = -1, 1 do
        local column = continentBuckets[cellX + offsetX]
        if column then
          for offsetY = -1, 1 do
            local cell = column[cellY + offsetY]
            for _, cluster in ipairs(cell or {}) do
              local dx, dy = point.x - cluster.anchor.x, point.y - cluster.anchor.y
              if dx * dx + dy * dy <= radiusSquared then
                match = cluster
                break
              end
            end
            if match then break end
          end
        end
        if match then break end
      end

      if not match then
        match = { anchor = point, points = {} }
        clusters[#clusters + 1] = match
        local column = continentBuckets[cellX]
        if not column then
          column = {}
          continentBuckets[cellX] = column
        end
        local cell = column[cellY]
        if not cell then
          cell = {}
          column[cellY] = cell
        end
        cell[#cell + 1] = match
      end
      match.points[#match.points + 1] = point
    else
      clusters[#clusters + 1] = { points = { point } }
    end
  end

  local representatives = {}
  for _, cluster in ipairs(clusters) do
    local sumX, sumY = 0, 0
    for _, point in ipairs(cluster.points) do
      if type(point) == "table" and Number(point.x) and Number(point.y) then
        sumX, sumY = sumX + point.x, sumY + point.y
      end
    end
    local centerX, centerY = sumX / #cluster.points, sumY / #cluster.points
    local bestPoint, bestDistanceSquared
    for _, point in ipairs(cluster.points) do
      if type(point) == "table" and Number(point.x) and Number(point.y) then
        local dx, dy = point.x - centerX, point.y - centerY
        local distanceSquared = dx * dx + dy * dy
        if not bestDistanceSquared or distanceSquared < bestDistanceSquared then
          bestPoint, bestDistanceSquared = point, distanceSquared
        end
      end
    end
    representatives[#representatives + 1] = bestPoint or cluster.points[1]
  end
  return representatives
end

local function GoalTypeMatchesObjective(goal, objective)
  if type(goal) ~= "table" or type(objective) ~= "table" then return false end
  local kind = NormalizeObjectiveLabel(objective.kind)
  if kind == "" then return true end
  if goal.kind == "npc" then
    return kind == "monster" or kind == "npc" or kind == "kill" or kind == "killcredit"
  elseif goal.kind == "item" then
    return kind == "item"
  elseif goal.kind == "object" then
    return kind == "object" or kind == "gameobject"
  elseif goal.kind == "spell" then
    return kind == "spell" or kind == "object"
  elseif goal.kind == "event" then
    return kind == "event" or kind == "object"
  elseif goal.kind == "reputation" then
    return kind == "reputation"
  end
  return false
end

local function GoalCountMatchesObjective(goal, objective)
  local count = type(goal) == "table" and tonumber(goal.count)
  local required = type(objective) == "table" and tonumber(objective.required)
  return not count or not required or count == required
end

-- Questie builds ObjectiveData in native quest-log row order and includes target IDs.
local function QuestieObjectiveDataFor(questID)
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) == "table" and type(catalog.GetQuestObjectiveData) == "function" then
    return catalog.GetQuestObjectiveData(questID)
  end
end

ToDo.QuestRoute.QuestLogSnapshot = function(questID, plan)
  local game = ToDo.Ports.Get("wow")
  local questLog = type(game) == "table" and game.C_QuestLog
  local index, info
  if type(questLog) == "table" and type(questLog.GetLogIndexForQuestID) == "function" then
    local indexOK, value = pcall(questLog.GetLogIndexForQuestID, questID)
    if indexOK then index = tonumber(value) end
  end
  if not index or index <= 0 then
    local getCount = type(questLog) == "table" and questLog.GetNumQuestLogEntries
    local getInfo = type(questLog) == "table" and questLog.GetInfo
    if type(getCount) == "function" and type(getInfo) == "function" then
      local countOK, count = pcall(getCount)
      if not countOK or type(count) ~= "number" then
        return nil, "The WoW quest-log entry count is unavailable: " .. tostring(count)
      end
      for entryIndex = 1, count do
        local infoOK, candidate = pcall(getInfo, entryIndex)
        if not infoOK then
          return nil, "Could not read WoW quest-log entry " .. tostring(entryIndex)
            .. ": " .. tostring(candidate)
        end
        if type(candidate) == "table" and candidate.isHeader ~= true
          and tonumber(candidate.questID) == questID then
          index, info = entryIndex, candidate
          break
        end
      end
    end
    if (not index or index <= 0) and type(game) == "table"
      and type(game.GetNumQuestLogEntries) == "function"
      and type(game.GetQuestLogTitle) == "function" then
      local countOK, count = pcall(game.GetNumQuestLogEntries)
      if not countOK or type(count) ~= "number" then
        return nil, "The legacy WoW quest-log entry count is unavailable: " .. tostring(count)
      end
      for entryIndex = 1, count do
        local titleOK, title, _, _, isHeader, _, isComplete, _, candidateQuestID =
          pcall(game.GetQuestLogTitle, entryIndex)
        if not titleOK then
          return nil, "Could not read legacy quest-log entry " .. tostring(entryIndex)
            .. ": " .. tostring(title)
        end
        if isHeader ~= true and tonumber(candidateQuestID) == questID then
          index = entryIndex
          info = { title = title, isComplete = isComplete }
          break
        end
      end
    end
  end
  if (not index or index <= 0) and type(game) == "table"
    and type(game.GetQuestLogIndexByID) == "function" then
    local indexOK, value = pcall(game.GetQuestLogIndexByID, questID)
    if indexOK then index = tonumber(value) end
  end
  if not index or index <= 0 then
    return {
      questID = questID,
      onQuest = false,
      complete = false,
      objectives = {},
      targets = {},
      reason = "The quest is not available in the active quest log.",
    }
  end

  if not info and type(questLog) == "table" and type(questLog.GetInfo) == "function" then
    local infoOK, value = pcall(questLog.GetInfo, index)
    if infoOK then info = value
    else return nil, "Could not read quest-log details for quest #" .. questID .. ": " .. tostring(value) end
  end
  local complete = type(info) == "table" and info.isComplete
  if type(complete) ~= "boolean" and type(game) == "table"
    and type(game.GetQuestLogIsComplete) == "function" then
    local completeOK, value = pcall(game.GetQuestLogIsComplete, index)
    if completeOK and type(value) == "boolean" then complete = value end
  end
  if type(complete) ~= "boolean" and type(questLog) == "table"
    and type(questLog.IsComplete) == "function" then
    local completeOK, value = pcall(questLog.IsComplete, questID)
    if completeOK and type(value) == "boolean" then complete = value end
  end
  local title = type(info) == "table" and info.title
  if type(title) ~= "string" and type(game) == "table"
    and type(game.GetQuestLogTitle) == "function" then
    local titleOK, value, _, _, _, _, legacyComplete =
      pcall(game.GetQuestLogTitle, index)
    if titleOK then
      title = value
      if type(complete) ~= "boolean" and type(legacyComplete) == "boolean" then
        complete = legacyComplete
      end
    end
  end
  if type(complete) ~= "boolean" then
    return nil, "WoW did not provide completion state for quest #" .. questID .. "."
  end

  local objectives
  if type(questLog) == "table" and type(questLog.GetQuestObjectives) == "function" then
    local objectivesOK, value = pcall(questLog.GetQuestObjectives, questID)
    if not objectivesOK then
      return nil, "Could not read WoW objectives for quest #" .. questID .. ": " .. tostring(value)
    end
    if type(value) ~= "table" then
      return nil, "WoW returned no objective list for quest #" .. questID .. "."
    end
    objectives = {}
    for objectiveIndex, rawObjective in ipairs(value) do
      if type(rawObjective) == "table" then
        objectives[#objectives + 1] = {
          key = tostring(objectiveIndex),
          index = objectiveIndex,
          kind = rawObjective.objectiveType or rawObjective.type,
          text = rawObjective.text,
          current = tonumber(rawObjective.numFulfilled) or tonumber(rawObjective.current),
          required = tonumber(rawObjective.numRequired) or tonumber(rawObjective.required),
          numFulfilled = tonumber(rawObjective.numFulfilled) or tonumber(rawObjective.current),
          numRequired = tonumber(rawObjective.numRequired) or tonumber(rawObjective.required),
          finished = rawObjective.finished == true,
        }
      end
    end
  else
    objectives = {}
    local getCount = type(game) == "table" and game.GetNumQuestLeaderBoards
    local getObjective = type(game) == "table" and game.GetQuestLogLeaderBoard
    if type(getCount) == "function" and type(getObjective) == "function" then
      local countOK, objectiveCount = pcall(getCount, index)
      if countOK and type(objectiveCount) == "number" then
        for objectiveIndex = 1, objectiveCount do
          local objectiveOK, text, kind, finished = pcall(getObjective, objectiveIndex, index)
          if objectiveOK then
            objectives[#objectives + 1] = {
              key = tostring(objectiveIndex),
              index = objectiveIndex,
              kind = kind,
              text = text,
              finished = finished == true,
            }
          end
        end
      end
    end
  end

  local snapshot = {
    questID = questID,
    title = title,
    onQuest = true,
    complete = complete,
    objectives = objectives,
    targets = {},
  }
  local mapAPI = type(game) == "table" and game.C_Map
  local mapIDs, seenMaps = {}, {}
  local function addMapID(mapID)
    mapID = tonumber(mapID)
    if Number(mapID) and mapID > 0 and not seenMaps[mapID] then
      seenMaps[mapID] = true
      mapIDs[#mapIDs + 1] = mapID
    end
  end
  if type(mapAPI) == "table" and type(mapAPI.GetBestMapForUnit) == "function" then
    local mapOK, mapID = pcall(mapAPI.GetBestMapForUnit, "player")
    if mapOK then addMapID(mapID) end
  end
  local getQuestMap = type(game) == "table" and game.GetQuestUiMapID
    or type(questLog) == "table" and questLog.GetQuestUiMapID
  if type(getQuestMap) == "function" then
    local mapOK, mapID = pcall(getQuestMap, questID)
    if mapOK then addMapID(mapID) end
  end
  for _, group in ipairs({
    type(plan) == "table" and plan.goals or {},
    type(plan) == "table" and plan.starts or {},
    type(plan) == "table" and plan.turnIns or {},
  }) do
    for _, record in ipairs(group) do
      for _, candidate in ipairs(record.points or record.positions or {}) do
        addMapID(candidate.mapID or candidate.zone)
      end
    end
  end
  local getQuestsOnMap = type(questLog) == "table" and questLog.GetQuestsOnMap
  if type(getQuestsOnMap) == "function" and type(RouteGeometry) == "table"
    and type(RouteGeometry.World) == "function" then
    for _, mapID in ipairs(mapIDs) do
      local rowsOK, rows = pcall(getQuestsOnMap, mapID)
      if rowsOK and type(rows) == "table" then
        for _, row in ipairs(rows) do
          if type(row) == "table" and tonumber(row.questID) == questID
            and row.isQuestStart ~= true then
            local x, y = tonumber(row.x), tonumber(row.y)
            local point = x and y and RouteGeometry.World(
              mapID, x, y, complete and "Quest hand-in" or "Current quest objective")
            if point then
              snapshot.targets[#snapshot.targets + 1] = {
                role = complete and "turnin" or "objective",
                source = "client",
                point = point,
              }
            end
          end
        end
      elseif not rowsOK then
        snapshot.mapMarkerWarning = "Could not read quest-map objectives on map "
          .. tostring(mapID) .. ": " .. tostring(rows)
      end
    end
  end
  return snapshot
end

ToDo.QuestRoute.CandidatePoint = function(candidate, label)
  if type(candidate) ~= "table" then return nil end
  local continent, worldX, worldY = tonumber(candidate.c),
    tonumber(candidate.x), tonumber(candidate.y)
  if Number(continent) and Number(worldX) and Number(worldY) then
    local point = {}
    for key, value in pairs(candidate) do point[key] = value end
    point.name = point.name or label
    point.n = point.n or point.name
    return point
  end
  if type(RouteGeometry) ~= "table" or type(RouteGeometry.World) ~= "function" then return nil end
  local mapID = tonumber(candidate.mapID or candidate.zone)
  local x, y = tonumber(candidate.mx or candidate.x), tonumber(candidate.my or candidate.y)
  return RouteGeometry.World(mapID, x, y, label)
end

local function QuestieObjectiveMatchesGoal(goal, objectiveData)
  if type(goal) ~= "table" or type(objectiveData) ~= "table" then return false end
  local goalID = tonumber(goal.id)
  local objectiveType = type(objectiveData.Type) == "string" and objectiveData.Type:lower()
  if goal.kind == "npc" then
    if objectiveType == "monster" then return goalID ~= nil and goalID == tonumber(objectiveData.Id) end
    if objectiveType ~= "killcredit" or not goalID then return false end
    if goalID == tonumber(objectiveData.RootId) then return true end
    for _, npcID in pairs(type(objectiveData.IdList) == "table" and objectiveData.IdList or {}) do
      if goalID == tonumber(npcID) then return true end
    end
    return false
  elseif goal.kind == "object" then
    return objectiveType == "object" and goalID ~= nil and goalID == tonumber(objectiveData.Id)
  elseif goal.kind == "item" then
    return objectiveType == "item" and goalID ~= nil and goalID == tonumber(objectiveData.Id)
  elseif goal.kind == "spell" then
    return objectiveType == "spell" and goalID ~= nil and goalID == tonumber(objectiveData.Id)
  elseif goal.kind == "event" then
    return objectiveType == "event"
  elseif goal.kind == "reputation" then
    return objectiveType == "reputation"
  end
  return false
end

local function NameMatchesObjective(name, objectiveText)
  local normalizedName = NormalizeObjectiveLabel(name)
  local normalizedText = NormalizeObjectiveLabel(objectiveText)
  if normalizedName == "" or normalizedText == "" then return false end
  if normalizedText:find(normalizedName, 1, true) then return true end

  local nameWords, textWords = {}, {}
  for word in normalizedName:gmatch("%S+") do nameWords[#nameWords + 1] = word end
  for word in normalizedText:gmatch("%S+") do textWords[#textWords + 1] = word end
  if #nameWords == 0 or #nameWords > #textWords then return false end
  local function wordMatches(expected, actual)
    if expected == actual or actual == expected .. "s" or actual == expected .. "es" then return true end
    if expected:sub(-1) == "y" and actual == expected:sub(1, -2) .. "ies" then return true end
    if expected:sub(-1) == "f" and actual == expected:sub(1, -2) .. "ves" then return true end
    if expected:sub(-2) == "fe" and actual == expected:sub(1, -3) .. "ves" then return true end
    return false
  end
  for start = 1, #textWords - #nameWords + 1 do
    local matches = true
    for offset, expected in ipairs(nameWords) do
      if not wordMatches(expected, textWords[start + offset - 1]) then
        matches = false
        break
      end
    end
    if matches then return true end
  end
  return false
end

local function GoalNameMatchesObjective(goal, objective)
  if not GoalTypeMatchesObjective(goal, objective) then return false end
  if type(goal.record) == "table" and NameMatchesObjective(goal.record.name, objective.text) then
    return true
  end
  local label = type(goal.label) == "string"
    and goal.label:gsub("^%s*%d+%s*[xX×]%s*", "") or nil
  return NameMatchesObjective(label, objective.text)
end

local function MatchQuestGoals(goals, objectives, initialMatches, questieObjectiveData)
  local goalToObjective, objectiveToGoal = {}, {}
  if type(questieObjectiveData) == "table" then
    local byGoal, byObjective = {}, {}
    for objectiveIndex, objective in ipairs(objectives) do
      local rowIndex = type(objective) == "table" and tonumber(objective.index) or objectiveIndex
      local objectiveData = rowIndex and questieObjectiveData[rowIndex]
      if type(objectiveData) == "table" then
        for goalIndex, goal in ipairs(goals) do
          if type(goal) == "table" and GoalTypeMatchesObjective(goal, objective)
            and (tonumber(goal.objectiveIndex) == nil
              or tonumber(goal.objectiveIndex) == rowIndex)
            and QuestieObjectiveMatchesGoal(goal, objectiveData) then
            byGoal[goalIndex] = byGoal[goalIndex] or {}
            byGoal[goalIndex][#byGoal[goalIndex] + 1] = objectiveIndex
            byObjective[objectiveIndex] = byObjective[objectiveIndex] or {}
            byObjective[objectiveIndex][#byObjective[objectiveIndex] + 1] = goalIndex
          end
        end
      end
    end
    for goalIndex, candidates in pairs(byGoal) do
      if #candidates == 1 then
        local objectiveIndex = candidates[1]
        if #byObjective[objectiveIndex] == 1 then
          goalToObjective[goalIndex] = objectiveIndex
          objectiveToGoal[objectiveIndex] = goalIndex
        end
      end
    end
  end

  for goalIndex, objectiveIndex in pairs(type(initialMatches) == "table" and initialMatches or {}) do
    if type(goalIndex) == "number" and type(objectiveIndex) == "number"
      and goals[goalIndex] and objectives[objectiveIndex]
      and not goalToObjective[goalIndex] and not objectiveToGoal[objectiveIndex]
      and GoalTypeMatchesObjective(goals[goalIndex], objectives[objectiveIndex]) then
      goalToObjective[goalIndex] = objectiveIndex
      objectiveToGoal[objectiveIndex] = goalIndex
    end
  end

  for goalIndex, goal in ipairs(goals) do
    if not goalToObjective[goalIndex] and type(goal) == "table" and goal.kind == "item" then
      local objectiveIndex = FindItemObjectiveIndex(goal, objectives)
      if objectiveIndex and not objectiveToGoal[objectiveIndex]
        and GoalTypeMatchesObjective(goal, objectives[objectiveIndex]) then
        goalToObjective[goalIndex] = objectiveIndex
        objectiveToGoal[objectiveIndex] = goalIndex
      end
    end
  end

  local function assignUniquePairs(predicate)
    local byGoal, byObjective = {}, {}
    for goalIndex, goal in ipairs(goals) do
      if not goalToObjective[goalIndex] then
        for objectiveIndex, objective in ipairs(objectives) do
          if not objectiveToGoal[objectiveIndex] and predicate(goal, objective) then
            byGoal[goalIndex] = byGoal[goalIndex] or {}
            byGoal[goalIndex][#byGoal[goalIndex] + 1] = objectiveIndex
            byObjective[objectiveIndex] = byObjective[objectiveIndex] or {}
            byObjective[objectiveIndex][#byObjective[objectiveIndex] + 1] = goalIndex
          end
        end
      end
    end
    for goalIndex, candidates in pairs(byGoal) do
      if #candidates == 1 then
        local objectiveIndex = candidates[1]
        if #byObjective[objectiveIndex] == 1 then
          goalToObjective[goalIndex] = objectiveIndex
          objectiveToGoal[objectiveIndex] = goalIndex
        end
      end
    end
  end

  assignUniquePairs(GoalNameMatchesObjective)
  assignUniquePairs(function(goal, objective)
    local kind = type(objective) == "table" and NormalizeObjectiveLabel(objective.kind)
    return kind ~= "" and GoalTypeMatchesObjective(goal, objective)
      and GoalCountMatchesObjective(goal, objective)
  end)

  local pendingGoals, pendingObjectives, pendingKind = {}, {}, nil
  local homogeneousGoals, homogeneousObjectives = true, true
  for goalIndex, goal in ipairs(goals) do
    if not goalToObjective[goalIndex] then
      if type(goal) ~= "table" or not ({ npc = true, item = true, object = true })[goal.kind]
        or pendingKind and pendingKind ~= goal.kind then
        homogeneousGoals = false
        break
      end
      pendingKind = goal.kind
      pendingGoals[#pendingGoals + 1] = goalIndex
    end
  end
  if homogeneousGoals and pendingKind then
    for objectiveIndex, objective in ipairs(objectives) do
      if not objectiveToGoal[objectiveIndex] then
        local kind = type(objective) == "table" and NormalizeObjectiveLabel(objective.kind)
        if kind == "" or not GoalTypeMatchesObjective({ kind = pendingKind }, objective) then
          homogeneousObjectives = false
          break
        end
        pendingObjectives[#pendingObjectives + 1] = objectiveIndex
      end
    end
  end
  if homogeneousGoals and homogeneousObjectives and #pendingGoals > 0
    and #pendingGoals == #pendingObjectives then
    for index, goalIndex in ipairs(pendingGoals) do
      local objectiveIndex = pendingObjectives[index]
      goalToObjective[goalIndex] = objectiveIndex
      objectiveToGoal[objectiveIndex] = goalIndex
    end
  end
  return goalToObjective, objectiveToGoal
end

local function CollectQuestStops(api, objectiveIDs, turnInIDs, progress, options)
  progress = type(progress) == "function" and progress or YieldRouteBuild
  options = type(options) == "table" and options or {}
  options.precollectRequirements = type(options.precollectRequirements) == "table"
    and options.precollectRequirements or {}
  api = ToDo.Ports.Get("wow")
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) ~= "table" or type(catalog.GetQuestTaskData) ~= "function" then
    return nil, 0, "The Questie-backed quest task catalog is unavailable."
  end
  local playerLevel
  local game = ToDo.Ports.Get("wow")
  if type(game) == "table" and type(game.UnitLevel) == "function" then
    local levelOK, level = pcall(game.UnitLevel, "player")
    if levelOK and Number(level) then playerLevel = level end
  end
  local function clientObjectivePoints(snapshot, objectiveKey, allowUnkeyed)
    local points = {}
    local targetRows = type(snapshot) == "table" and type(snapshot.targets) == "table"
      and snapshot.targets or {}
    for _, target in ipairs(targetRows) do
      if type(target) == "table" and target.role == "objective"
        and target.source == "client" and type(target.point) == "table"
        and (target.goalKey == objectiveKey
          or (target.goalKey == nil and allowUnkeyed)) then
        points[#points + 1] = target.point
      end
    end
    return points
  end

  local representedQuestIDs = {}
  for _, questID in ipairs(objectiveIDs) do representedQuestIDs[tonumber(questID)] = true end
  for _, questID in ipairs(turnInIDs) do representedQuestIDs[tonumber(questID)] = true end
  local objectiveWork, representedObjectives = {}, {}
  for _, questID in ipairs(objectiveIDs) do
    questID = tonumber(questID)
    if questID then
      objectiveWork[#objectiveWork + 1] = { questID = questID }
      representedObjectives[questID] = true
    end
  end
  for _, questID in ipairs(options.futureQuestIDs or {}) do
    questID = tonumber(questID)
    if questID and not representedObjectives[questID] then
      objectiveWork[#objectiveWork + 1] = { questID = questID, future = true }
      representedQuestIDs[questID] = true
    end
  end
  local childQuestPrerequisitesByQuest = {}
  local satisfiedFutureObjectivesByQuest = {}

  -- Aggregate parent objectives may be rewards from child quests, not lootable items.
  local function childRewardObjectiveStops(parentQuestID, rewardItemID, parentTitle,
      fallbackOption, progressCallback)
    local lib = ToDo.Ports.Get("questieDB")
    local questDB = type(lib) == "table" and lib.Quest
    local itemDB = type(lib) == "table" and lib.Item
    if type(questDB) ~= "table" or type(questDB.Get) ~= "function"
      or type(itemDB) ~= "table" or type(itemDB.Get) ~= "function" then
      return {}, {}, false
    end

    local function get(entity, id, key)
      local ok, value = pcall(entity.Get, id, key)
      return ok and value or nil
    end
    local childSet = {}
    local rawChildren = get(questDB, parentQuestID, "childQuests")
    local rawRewards = get(itemDB, rewardItemID, "questRewards")
    for _, childID in ipairs(rawChildren or {}) do
      childID = tonumber(childID)
      if Number(childID) and childID > 0 then childSet[childID] = true end
    end
    local rewardChildren, seenChildren = {}, {}
    for _, childID in ipairs(rawRewards or {}) do
      childID = tonumber(childID)
      if Number(childID) and childID > 0 and childSet[childID] and not seenChildren[childID]
        and tonumber(get(questDB, childID, "parentQuest")) == parentQuestID then
        rewardChildren[#rewardChildren + 1] = childID
        seenChildren[childID] = true
      end
    end
    if #rewardChildren == 0 then return {}, {}, false end

    local tasks, unmapped = {}, {}
    local representedChildren = childQuestPrerequisitesByQuest[parentQuestID]
    if not representedChildren then
      representedChildren = {}
      childQuestPrerequisitesByQuest[parentQuestID] = representedChildren
    end
    for _, childID in ipairs(rewardChildren) do
      if representedQuestIDs[childID] then
        representedChildren[childID] = true
      else
        local childTitle = get(questDB, childID, "name")
          or string.format("Quest #%d", childID)
        local plan = catalog.GetQuestTaskData(childID)
        local goals = type(plan) == "table" and type(plan.goals) == "table"
          and plan.goals or {}
        if #goals == 0 then
          unmapped[#unmapped + 1] = {
            title = childTitle,
            reason = "QuestieDB links this chapter to the parent quest, but has no page objectives for it.",
          }
        end

        for goalIndex, pageGoal in ipairs(goals) do
          if type(pageGoal) ~= "table" or pageGoal.kind ~= "item"
            or not Number(tonumber(pageGoal.id)) then
            local objectiveText = tostring(pageGoal and pageGoal.label or "chapter objective")
            unmapped[#unmapped + 1] = {
              title = childTitle .. " — " .. objectiveText,
              reason = "The child chapter objective is not a resolvable page item.",
              objectiveText = objectiveText,
            }
          else
            local current, required, satisfied = ItemObjectiveProgress(pageGoal, nil)
            current = Number(current) and current or 0
            required = Number(required) and required
              or Number(pageGoal.count) and pageGoal.count > 0 and pageGoal.count or 1
            if not satisfied and current < required then
              local itemSources
              local questieSources = ToDo.QuestieSources
              if type(questieSources) == "table"
                and type(questieSources.ItemObjectiveSources) == "function" then
                itemSources = questieSources.ItemObjectiveSources(
                  api, pageGoal.id, progressCallback, fallbackOption.categories)
              end

              local points = {}
              local mobDropPoints = itemSources and itemSources.questieMobDropPoints or {}
              local farmingPoints = itemSources and itemSources.farmingPoints or {}
              local sourcePoints = #mobDropPoints > 0 and mobDropPoints
                or itemSources and itemSources.questieMobDropKnown and farmingPoints or {}
              for _, point in ipairs(sourcePoints) do points[#points + 1] = point end

              local label = pageGoal.label or itemSources and itemSources.questieMobDropNames
                and itemSources.questieMobDropNames[1] or ("Page item #" .. tostring(pageGoal.id))
              if #points == 0 then
                for _, candidate in ipairs(pageGoal.points or {}) do
                  local point = ToDo.QuestRoute.CandidatePoint(candidate, label)
                  if point then points[#points + 1] = point end
                end
              end
              if #points == 0 and itemSources and not itemSources.questieMobDropKnown then
                local categoryFields = {
                  auctionHouse = "auctionHousePoints",
                  farming = "farmingPoints",
                  crafting = "craftingPoints",
                }
                for _, category in ipairs(fallbackOption.categories or {}) do
                  for _, point in ipairs(itemSources[categoryFields[category]] or {}) do
                    points[#points + 1] = point
                  end
                end
              end

              if #points > 0 then
                tasks[#tasks + 1] = {
                  kind = "objective",
                  questID = childID,
                  questObjectiveIndex = goalIndex,
                  objectiveCurrent = current,
                  objectiveCurrentKnown = Number(current),
                  objectiveRequired = required,
                  objectiveTaskType = "collect",
                  questTitle = childTitle,
                  objectiveText = label,
                  mobTargetNames = itemSources and itemSources.questieMobDropNames,
                  progressText = string.format("%d/%d", current, required),
                  details = {
                    string.format("Collect this page to complete the chapter rewarded to %s.",
                      parentTitle),
                  },
                  routeCandidates = points,
                  points = ToDo.QuestObjectiveProgress.ClusterPoints(points),
                }
              else
                unmapped[#unmapped + 1] = {
                  title = childTitle .. " — " .. tostring(label),
                  reason = "The chapter page has no QuestieDB drop coordinates.",
                  objectiveText = label,
                }
              end
            end
          end
        end
      end
    end
    return tasks, unmapped, true
  end

  local stops, missing, unmapped = {}, 0, {}
  local objectiveRouteKeysByQuest, objectiveRouteKeyCounts = {}, {}
  local unmappedObjectivesByQuest = {}
  local routeableTurnInByQuestID = {}
  local function AddObjectiveStop(stop, prerequisiteQuestID, goalIndex)
    local ownerQuestID = tonumber(prerequisiteQuestID) or tonumber(stop.questID)
    local stopQuestID = tonumber(stop.questID) or ownerQuestID
    local objectiveIndex = tonumber(stop.questObjectiveIndex)
    local keyBase = "quest-objective:" .. tostring(stopQuestID) .. ":"
      .. tostring(stop.objectiveRouteIdentity
        or (goalIndex and ("goal:" .. tostring(goalIndex)))
        or (objectiveIndex and ("objective:" .. tostring(objectiveIndex)))
        or "unindexed")
    local sequence = (objectiveRouteKeyCounts[keyBase] or 0) + 1
    objectiveRouteKeyCounts[keyBase] = sequence
    stop.routeKey = keyBase .. ":" .. tostring(sequence)
    if ownerQuestID then
      objectiveRouteKeysByQuest[ownerQuestID] =
        objectiveRouteKeysByQuest[ownerQuestID] or {}
      local keys = objectiveRouteKeysByQuest[ownerQuestID]
      keys[#keys + 1] = stop.routeKey
    end
    stops[#stops + 1] = stop
  end
  local function MarkUnmappedObjective(questID)
    questID = tonumber(questID)
    if questID then unmappedObjectivesByQuest[questID] = true end
  end
  local dungeonEntriesByKey = {}
  local totalQuests = #objectiveWork + #turnInIDs
  for questIndex, work in ipairs(objectiveWork) do
    local questID, futureQuest = work.questID, work.future == true
    local firstQuestStopIndex = #stops + 1
    local firstQuestUnmappedIndex = #unmapped + 1
    local plan, planError = catalog.GetQuestTaskData(questID)
    local snapshot, snapshotError = ToDo.QuestRoute.QuestLogSnapshot(questID, plan)
    plan = type(plan) == "table" and plan or { questID = questID, goals = {} }
    if futureQuest then
      local plannedObjectives = {}
      local goals = type(plan) == "table" and type(plan.goals) == "table" and plan.goals or {}
      local objectiveKinds = {
        npc = "monster",
        object = "object",
        item = "item",
        spell = "spell",
        event = "event",
        reputation = "reputation",
      }
      for goalIndex, goal in ipairs(goals) do
        if type(goal) == "table" then
          local required = tonumber(goal.count)
          if not Number(required) or required <= 0 then required = 1 end
          local label = type(goal.label) == "string" and goal.label or "Quest objective"
          label = label:gsub("^%s*%d+%s*[xX×]%s*", "")
          plannedObjectives[#plannedObjectives + 1] = {
            key = "planned:" .. tostring(goalIndex),
            index = goalIndex,
            kind = objectiveKinds[goal.kind] or goal.kind,
            text = label,
            current = 0,
            required = required,
            numFulfilled = 0,
            numRequired = required,
            finished = false,
          }
        end
      end
      local projected = {}
      for key, value in pairs(type(snapshot) == "table" and snapshot or {}) do
        projected[key] = value
      end
      projected.onQuest = true
      projected.complete = false
      projected.objectives = plannedObjectives
      projected.targets = {}
      snapshot = projected
    end
    local addedForQuest = 0
    if type(snapshot) == "table" and snapshot.onQuest == true then
      local objectives = type(snapshot.objectives) == "table" and snapshot.objectives or {}
      local goals = type(plan) == "table" and type(plan.goals) == "table" and plan.goals or {}
      local questieObjectiveData = QuestieObjectiveDataFor(questID)
      local matches, matchedObjectives = MatchQuestGoals(
        goals, objectives, nil, questieObjectiveData)
      local unresolvedGoals = 0
      local allFutureObjectivesSatisfied = futureQuest and #goals > 0 or false
      local clientFallbackObjectiveCount = 0
      local dungeonEntry = {}
      for objectiveIndex, objective in ipairs(objectives) do
        if not ObjectiveComplete(objective) then
          local itemSatisfied = false
          for goalIndex, matchedIndex in pairs(matches) do
            if matchedIndex == objectiveIndex then
              local _, _, satisfied = ItemObjectiveProgress(goals[goalIndex], objective)
              if futureQuest then satisfied = false end
              itemSatisfied = satisfied
              break
            end
          end
          if not itemSatisfied then
            clientFallbackObjectiveCount = clientFallbackObjectiveCount + 1
          end
        end
      end
      if clientFallbackObjectiveCount > 0 then
        local questieSources = ToDo and ToDo.QuestieSources
        if type(questieSources) == "table"
          and type(questieSources.QuestDungeonEntrancePoints) == "function" then
          dungeonEntry.points, dungeonEntry.reason, dungeonEntry.detail =
            questieSources.QuestDungeonEntrancePoints(api, questID)
        end
        if type(dungeonEntry.points) == "table" and #dungeonEntry.points > 0 then
          local entrance = dungeonEntry.points[1]
          dungeonEntry.name = entrance.dungeonName or entrance.name or entrance.n
          dungeonEntry.key = entrance.dungeonKey
          dungeonEntry.routeKey = "dungeon-entry:"
            .. tostring(entrance.dungeonKey or dungeonEntry.name or questID)
          if not dungeonEntriesByKey[dungeonEntry.routeKey] then
            stops[#stops + 1] = {
              kind = "dungeonEntry",
              sourceKind = "dungeonEntry",
              routeKey = dungeonEntry.routeKey,
              prerequisiteOnly = true,
              questID = questID,
              questTitle = snapshot.title or ("Quest #" .. questID),
              dungeonName = dungeonEntry.name,
              objectiveText = "Enter " .. tostring(dungeonEntry.name or "the dungeon"),
              details = { dungeonEntry.detail },
              routeCandidates = dungeonEntry.points,
              points = ToDo.QuestObjectiveProgress.ClusterPoints(dungeonEntry.points),
            }
            dungeonEntriesByKey[dungeonEntry.routeKey] = true
          end
        end
      end
      for goalIndex, goal in ipairs(goals) do
        local objectiveIndex = matches[goalIndex]
        local objective = objectiveIndex and objectives[objectiveIndex]
        local fallbackOption = QuestObjectiveFallbackOption()
        local questieSources = ToDo and ToDo.QuestieSources
        local itemSources
        if goal.kind == "item" and Number(tonumber(goal.id))
          and type(questieSources) == "table"
          and type(questieSources.ItemObjectiveSources) == "function" then
          itemSources = questieSources.ItemObjectiveSources(
            api, goal.id, progress, fallbackOption.categories)
        end
        local itemCount, itemRequired, itemSatisfied = ItemObjectiveProgress(goal, objective)
        if futureQuest then
          itemRequired = tonumber(objective and objective.numRequired)
            or tonumber(goal.count) or itemRequired
          local canPrecollect = goal.kind == "item"
            and itemSources and itemSources.precollectable == true
          if canPrecollect then
            itemCount = itemCount or 0
            itemSatisfied = itemRequired ~= nil and itemCount >= itemRequired
            if itemRequired then
              local requirements = options.precollectRequirements[questID]
              if not requirements then
                requirements = {}
                options.precollectRequirements[questID] = requirements
              end
              requirements[#requirements + 1] = {
                itemID = tonumber(goal.id),
                objectiveID = tonumber(objective.index) or objectiveIndex,
                required = itemRequired,
                current = itemCount,
              }
            end
          else
            itemCount = 0
            itemSatisfied = false
          end
        end
        local objectiveFinished = ObjectiveComplete(objective)
        if futureQuest and (not objective
          or (not objectiveFinished and not itemSatisfied)) then
          allFutureObjectivesSatisfied = false
        end
        if type(goal) == "table" and not objectiveFinished and not itemSatisfied
          and objective then
          unresolvedGoals = unresolvedGoals + 1
          local mobTargetName, objectiveData, isMobObjective
          if goal.kind == "npc" then
            local objectiveDataIndex = tonumber(objective.index) or objectiveIndex
            objectiveData = type(questieObjectiveData) == "table"
              and questieObjectiveData[objectiveDataIndex]
            local objectiveType = type(objectiveData) == "table"
              and type(objectiveData.Type) == "string" and objectiveData.Type:lower() or ""
            local objectiveKind = NormalizeObjectiveLabel(objective.kind)
            isMobObjective = objectiveType == "monster" or objectiveType == "killcredit"
              or objectiveKind == "monster" or objectiveKind == "kill"
              or objectiveKind == "killcredit"
            if isMobObjective then
              local recordName = type(goal.record) == "table" and goal.record.name
              if NameMatchesObjective(recordName, objective.text) then
                mobTargetName = recordName
              elseif NameMatchesObjective(goal.label, objective.text) then
                mobTargetName = goal.label
              end
            end
          end
          local fallback = goal.label or (goal.record and goal.record.name)
          local label, progressText = QuestObjectiveDetails(objective, fallback)
          if goal.kind == "item" and itemRequired and itemCount then
            if label:match("%d+%s*/%s*%d+") then
              label = label:gsub("(%d+)(%s*/%s*)(%d+)", function(_, separator)
                return tostring(itemCount) .. separator .. tostring(itemRequired)
              end, 1)
              progressText = nil
            else
              progressText = string.format("%d/%d", itemCount, itemRequired)
            end
          end
          local objectiveDetails = {}
          local mobXPTargets, mobXPReason
          local mobTargetIDs = ToDo.QuestObjectiveProgress.MobTargetIDs(
            goal, objectiveData, itemSources)
          if #mobTargetIDs > 0 and (isMobObjective or goal.kind == "item")
            and type(questieSources) == "table"
            and type(questieSources.MobExperienceInfo) == "function" then
            mobXPTargets, mobXPReason = questieSources.MobExperienceInfo(
              mobTargetIDs, goal.kind == "item" and goal.id or nil)
            if mobXPReason then
              objectiveDetails[#objectiveDetails + 1] =
                "Mob XP estimate: " .. tostring(mobXPReason)
            end
          end
          local catalogPoints = {}
          for _, candidate in ipairs(type(goal.points) == "table" and goal.points or {}) do
            local point = ToDo.QuestRoute.CandidatePoint(candidate, label)
            if point then catalogPoints[#catalogPoints + 1] = point end
          end
          local trackerPoints, trackerReason = {}, nil
          if type(questieSources) == "table"
            and type(questieSources.TrackerObjectivePoints) == "function" then
            trackerPoints, trackerReason = questieSources.TrackerObjectivePoints(
              api, questID, objective.index or objectiveIndex, label)
          end
          local questieMobDropPoints = itemSources and itemSources.questieMobDropPoints or {}
          local questieMobDropKnown = itemSources
            and itemSources.questieMobDropKnown == true
          local fallbackMobPoints = itemSources and itemSources.farmingPoints or {}
          local extraObjectivePoints, extraObjectiveReason, extraObjectiveNames = {}, nil, nil
          local points
          if #questieMobDropPoints > 0 then
            points = questieMobDropPoints
            objectiveDetails[#objectiveDetails + 1] = itemSources.questieMobDropUsesDungeonEntrance
              and "Using QuestieDB mob-drop locations and known dungeon entrances; Auction House and crafting alternatives are skipped."
              or "Using QuestieDB mob-drop locations; Auction House and crafting alternatives are skipped."
          elseif questieMobDropKnown and #fallbackMobPoints > 0 then
            points = fallbackMobPoints
            objectiveDetails[#objectiveDetails + 1] =
              "QuestieDB identifies this as a mob-drop item; using available mob locations."
          elseif #(trackerPoints or {}) > 0 then
            points = trackerPoints
            objectiveDetails[#objectiveDetails + 1] = trackerReason
              or "Using Questie's tracker map markers for this objective."
          else
            points = catalogPoints
          end
          if not questieMobDropKnown and itemSources and #catalogPoints > 0
            and #(trackerPoints or {}) == 0 then
            objectiveDetails[#objectiveDetails + 1] =
              "QuestieDB objective coordinates and item-source markers are included as route alternatives."
          end
          if #points == 0 and goal.kind ~= "event"
            and type(plan.extraObjectivePoints) == "table" then
            extraObjectivePoints = plan.extraObjectivePoints
            extraObjectiveReason = plan.extraObjectivePointError
            extraObjectiveNames = plan.extraObjectiveNames
            if #extraObjectivePoints > 0 then
              points = extraObjectivePoints
              objectiveDetails[#objectiveDetails + 1] =
                "Using QuestieDB extra-objective mob references and NPC spawn locations."
            end
          end
          if questieMobDropKnown and #questieMobDropPoints == 0 then
            if #fallbackMobPoints == 0 then
              objectiveDetails[#objectiveDetails + 1] =
                "QuestieDB lists mob drops but no routable mob coordinates were found; Auction House and crafting alternatives are skipped."
            end
            local details = itemSources and itemSources.fallbackDetails
              and itemSources.fallbackDetails.farming
            for _, detail in ipairs(type(details) == "table" and details or {}) do
              objectiveDetails[#objectiveDetails + 1] = detail
            end
          elseif not questieMobDropKnown then
            for _, category in ipairs(fallbackOption.categories) do
              local pointField = category == "auctionHouse" and "auctionHousePoints"
                or category == "farming" and "farmingPoints" or "craftingPoints"
              for _, point in ipairs(itemSources and itemSources[pointField] or {}) do
                points[#points + 1] = point
              end
              local details = itemSources and itemSources.fallbackDetails
                and itemSources.fallbackDetails[category]
              for _, detail in ipairs(type(details) == "table" and details or {}) do
                objectiveDetails[#objectiveDetails + 1] = detail
              end
            end
          end
          if #points == 0 then
            local clientPoints = clientObjectivePoints(
              snapshot, objective.key, clientFallbackObjectiveCount == 1)
            if #clientPoints > 0 then
              points = clientPoints
              objectiveDetails[#objectiveDetails + 1] =
                "Using the WoW client quest-map marker as a final location fallback."
            end
          end
          if #points > 0 and dungeonEntry.routeKey then
            objectiveDetails[#objectiveDetails + 1] = "This objective is inside "
              .. tostring(dungeonEntry.name) .. "; follow the separate dungeon-entry task first."
          end
          local childPageTasks, childPageUnmapped, childPageHandled = {}, {}, false
          if #points == 0 and goal.kind == "item" and Number(tonumber(goal.id)) then
            childPageTasks, childPageUnmapped, childPageHandled =
              childRewardObjectiveStops(questID, tonumber(goal.id),
                snapshot.title or ("Quest #" .. questID), fallbackOption, progress)
          end
          if childPageHandled then
            for _, childTask in ipairs(childPageTasks) do
              AddObjectiveStop(childTask, questID, goalIndex)
              addedForQuest = addedForQuest + 1
            end
            for _, childUnmapped in ipairs(childPageUnmapped) do
              MarkUnmappedObjective(questID)
              missing = missing + 1
              AddUnmapped(unmapped, "Quest objectives", childUnmapped.title,
                childUnmapped.reason, {
                  kind = "objective",
                  questID = childID,
                  questTitle = childTitle,
                  objectiveText = childUnmapped.objectiveText,
                afterRouteKey = dungeonEntry.routeKey,
                })
            end
            matchedObjectives[objectiveIndex] = true
          elseif #points > 0 then
            local objectiveStop = {
              kind = "objective",
              questID = questID,
              questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
              objectiveCurrent = tonumber(objective.numFulfilled) or 0,
              objectiveRequired = tonumber(objective.numRequired),
              questTitle = snapshot.title or ("Quest #" .. questID),
              objectiveText = label,
              mobTargetName = mobTargetName,
              mobTargetNames = extraObjectiveNames
                or (itemSources and itemSources.questieMobDropNames),
              mobXPTargets = mobXPTargets,
              mobXPRequireTargetID = goal.kind == "item",
              progressText = progressText,
              details = #objectiveDetails > 0 and objectiveDetails or nil,
              requiredStopKeys = dungeonEntry.routeKey and { dungeonEntry.routeKey } or nil,
              routeCandidates = points,
              points = ToDo.QuestObjectiveProgress.ClusterPoints(points),
              objectiveRouteIdentity = "goal:" .. tostring(goalIndex),
            }
            ToDo.QuestObjectiveProgress.ApplyTaskMetadata(objectiveStop, goal,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective)
            if futureQuest then
              objectiveStop.objectiveCurrent = itemCount or 0
              objectiveStop.objectiveCurrentKnown = true
              objectiveStop.objectiveRequired = itemRequired
              if goal.kind == "item" and itemSources
                and itemSources.precollectable == true then
                objectiveStop.preQuestCollectible = true
                objectiveStop.objectiveItemID = tonumber(goal.id)
                objectiveStop.inventoryTracked = true
              end
              objectiveStop.progressText = itemRequired
                and string.format("%d/%d", itemCount or 0, itemRequired)
                or objectiveStop.progressText
            end
            AddObjectiveStop(objectiveStop, nil, goalIndex)
            addedForQuest = addedForQuest + 1
          elseif dungeonEntry.routeKey then
            objectiveDetails[#objectiveDetails + 1] = "No in-dungeon coordinates are known; "
              .. "enter " .. tostring(dungeonEntry.name)
              .. " before completing this objective."
            local objectiveStop = {
              kind = "objective",
              questID = questID,
              questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
              objectiveCurrent = tonumber(objective.numFulfilled) or 0,
              objectiveRequired = tonumber(objective.numRequired),
              questTitle = snapshot.title or ("Quest #" .. questID),
              objectiveText = label,
              mobTargetName = mobTargetName,
              mobTargetNames = extraObjectiveNames
                or (itemSources and itemSources.questieMobDropNames),
              mobXPTargets = mobXPTargets,
              mobXPRequireTargetID = goal.kind == "item",
              progressText = progressText,
              details = objectiveDetails,
              requiredStopKeys = { dungeonEntry.routeKey },
              requiredDungeonKey = dungeonEntry.key or dungeonEntry.routeKey,
              requiredZoneName = dungeonEntry.name,
              noLocation = true,
              points = {},
              objectiveRouteIdentity = "goal:" .. tostring(goalIndex),
            }
            ToDo.QuestObjectiveProgress.ApplyTaskMetadata(objectiveStop, goal,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective)
            if futureQuest then
              objectiveStop.objectiveCurrent = itemCount or 0
              objectiveStop.objectiveCurrentKnown = true
              objectiveStop.objectiveRequired = itemRequired
              if goal.kind == "item" and itemSources
                and itemSources.precollectable == true then
                objectiveStop.preQuestCollectible = true
                objectiveStop.objectiveItemID = tonumber(goal.id)
                objectiveStop.inventoryTracked = true
              end
              objectiveStop.progressText = itemRequired
                and string.format("%d/%d", itemCount or 0, itemRequired)
                or objectiveStop.progressText
            end
            AddObjectiveStop(objectiveStop, nil, goalIndex)
            addedForQuest = addedForQuest + 1
          else
            MarkUnmappedObjective(questID)
            missing = missing + 1
            local reason = "QuestieDB has no route coordinates for this objective."
            if goal.kind == "item" and #fallbackOption.categories == 0 then
              reason = "QuestieDB has no objective markers, and item-source fallbacks are disabled."
            end
            if trackerReason then reason = reason .. " " .. trackerReason end
            if extraObjectiveReason then reason = reason .. " " .. extraObjectiveReason end
            if #objectiveDetails > 0 then
              reason = reason .. " " .. table.concat(objectiveDetails, " ")
            end
            if dungeonEntry.routeKey then
              reason = reason .. " This objective is inside " .. tostring(dungeonEntry.name)
                .. ". Use the dungeon-entry task to enter, but no in-dungeon coordinates are available."
            end
            AddUnmapped(unmapped, "Quest objectives",
              string.format("%s — %s", snapshot.title or ("Quest #" .. questID), label),
              reason, {
                kind = "objective",
                questID = questID,
                questTitle = snapshot.title or ("Quest #" .. questID),
                objectiveText = label,
                progressText = progressText,
                afterRouteKey = dungeonEntry.routeKey,
              })
          end
        end
      end
      if futureQuest and allFutureObjectivesSatisfied then
        satisfiedFutureObjectivesByQuest[questID] = true
      end

      if addedForQuest == 0 and (#goals == 0 or unresolvedGoals > 0) then
        for _, target in ipairs(snapshot.targets or {}) do
          if target.role == "objective" and target.point then
            local objective, objectiveIndex
            for candidateIndex, candidate in pairs(objectives) do
              if target.goalKey and candidate.key == target.goalKey then
                objective, objectiveIndex = candidate, candidateIndex
                break
              end
            end
            local targetSatisfied = objectiveIndex and ObjectiveComplete(objective)
            if not targetSatisfied and objectiveIndex then
              for goalIndex, matchedIndex in pairs(matches) do
                if matchedIndex == objectiveIndex then
                  local _, _, itemSatisfied = ItemObjectiveProgress(goals[goalIndex], objective)
                  if futureQuest then itemSatisfied = false end
                  if itemSatisfied then targetSatisfied = true end
                  break
                end
              end
            end
            if objectiveIndex and not targetSatisfied then
              local label, progressText = QuestObjectiveDetails(objective, target.label)
              local objectiveDataIndex = tonumber(objective.index) or objectiveIndex
              local objectiveData = type(questieObjectiveData) == "table"
                and questieObjectiveData[objectiveDataIndex]
              local objectiveType = type(objectiveData) == "table"
                and type(objectiveData.Type) == "string" and objectiveData.Type:lower() or ""
              local objectiveKind = NormalizeObjectiveLabel(objective.kind)
              local isMobObjective = objectiveType == "monster" or objectiveType == "killcredit"
                or objectiveKind == "monster" or objectiveKind == "kill"
                or objectiveKind == "killcredit"
              local mobTargetName = isMobObjective
                and NameMatchesObjective(target.label, objective.text) and target.label or nil
              local objectiveStop = {
                kind = "objective",
                questID = questID,
                questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
                objectiveCurrent = tonumber(objective.numFulfilled) or 0,
                objectiveRequired = tonumber(objective.numRequired),
                questTitle = snapshot.title or ("Quest #" .. questID),
                objectiveText = label,
                mobTargetName = mobTargetName,
                progressText = progressText,
                details = dungeonEntry.routeKey and {
                  "This objective is inside " .. tostring(dungeonEntry.name)
                    .. "; follow the separate dungeon-entry task first.",
                } or nil,
                requiredStopKeys = dungeonEntry.routeKey and { dungeonEntry.routeKey } or nil,
                points = { target.point },
              }
              ToDo.QuestObjectiveProgress.ApplyTaskMetadata(objectiveStop, nil,
                type(questieObjectiveData) == "table"
                  and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
                objective, goals, matches, objectiveIndex)
              local matchedGoalIndex
              for goalIndex, matchedIndex in pairs(matches) do
                if matchedIndex == objectiveIndex then
                  matchedGoalIndex = goalIndex
                  objectiveStop.objectiveRouteIdentity = "goal:" .. tostring(goalIndex)
                  break
                end
              end
              AddObjectiveStop(objectiveStop, nil, matchedGoalIndex)
              addedForQuest = addedForQuest + 1
              matchedObjectives[objectiveIndex] = true
            end
          end
        end
      end
      for objectiveIndex, objective in ipairs(objectives) do
        if not matchedObjectives[objectiveIndex] and not ObjectiveComplete(objective) then
          local label, progressText = QuestObjectiveDetails(objective)
          local questieSources = ToDo and ToDo.QuestieSources
          local trackerPoints, trackerReason = {}, nil
          if type(questieSources) == "table"
            and type(questieSources.TrackerObjectivePoints) == "function" then
            trackerPoints, trackerReason = questieSources.TrackerObjectivePoints(
              api, questID, objective.index or objectiveIndex, label)
          end
          local extraLocation = type(plan.extraObjectiveLocationsByIndex) == "table"
            and plan.extraObjectiveLocationsByIndex[
              tonumber(objective.index) or objectiveIndex]
          if #(trackerPoints or {}) == 0 and type(extraLocation) == "table"
            and type(extraLocation.points) == "table" then
            trackerPoints = extraLocation.points
            trackerReason = "Using QuestieDB's indexed hidden-objective locations."
          end
          local extraObjectiveNames
          if #(trackerPoints or {}) == 0
            and NormalizeObjectiveLabel(objective.kind) ~= "event"
            and NormalizeObjectiveLabel(objective.kind) ~= "explore"
            and type(plan.extraObjectivePoints) == "table" then
            trackerPoints = plan.extraObjectivePoints
            extraObjectiveNames = plan.extraObjectiveNames
            local extraObjectiveReason = plan.extraObjectivePointError
            if #trackerPoints == 0 and extraObjectiveReason then
              trackerReason = trackerReason and (trackerReason .. " " .. extraObjectiveReason)
                or extraObjectiveReason
            end
          end
          if #(trackerPoints or {}) == 0 and clientFallbackObjectiveCount == 1 then
            trackerPoints = clientObjectivePoints(snapshot, nil, true)
            if #trackerPoints > 0 then
              trackerReason =
                "Using the WoW client quest-map marker as a final location fallback."
            end
          end
          if #(trackerPoints or {}) > 0 then
            local objectiveStop = {
              kind = "objective",
              questID = questID,
              questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
              objectiveCurrent = tonumber(objective.numFulfilled) or 0,
              objectiveRequired = tonumber(objective.numRequired),
              questTitle = snapshot.title or ("Quest #" .. questID),
              objectiveText = label,
              mobTargetNames = extraObjectiveNames,
              progressText = progressText,
              details = {
                extraObjectiveNames and
                  "Using QuestieDB extra-objective mob references and NPC spawn locations."
                  or trackerReason
                  or                   "Using Questie's tracker map markers; no matching QuestieDB source goal was identified.",
                dungeonEntry.routeKey and ("This objective is inside "
                  .. tostring(dungeonEntry.name)
                  .. "; follow the separate dungeon-entry task first.") or nil,
              },
              requiredStopKeys = dungeonEntry.routeKey and { dungeonEntry.routeKey } or nil,
              routeCandidates = trackerPoints,
              points = ToDo.QuestObjectiveProgress.ClusterPoints(trackerPoints),
            }
            ToDo.QuestObjectiveProgress.ApplyTaskMetadata(objectiveStop, nil,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective, goals, matches, objectiveIndex)
            AddObjectiveStop(objectiveStop)
            addedForQuest = addedForQuest + 1
            matchedObjectives[objectiveIndex] = true
          else
            MarkUnmappedObjective(questID)
            missing = missing + 1
            local reason =
              "WoW reports this active objective, but no matching QuestieDB source goal was identified."
            if trackerReason then reason = reason .. " " .. trackerReason end
            if dungeonEntry.routeKey then
              reason = reason .. " This objective is inside " .. tostring(dungeonEntry.name)
                .. ". Use the dungeon-entry task to enter, but no in-dungeon coordinates are available."
            end
            AddUnmapped(unmapped, "Quest objectives",
              string.format("%s — %s", snapshot.title or ("Quest #" .. questID), label), reason, {
                kind = "objective",
                questID = questID,
                questTitle = snapshot.title or ("Quest #" .. questID),
                objectiveText = label,
                progressText = progressText,
                afterRouteKey = dungeonEntry.routeKey,
              })
          end
        end
      end
    else
      MarkUnmappedObjective(questID)
      missing = missing + 1
      AddUnmapped(unmapped, "Quest objectives",
        type(snapshot) == "table" and snapshot.title or ("Quest #" .. questID),
        type(snapshot) == "table" and (snapshot.reason or "The quest is not available in the active quest log.")
          or snapshotError or planError or "WoW did not return a quest objective snapshot.", {
            kind = "objective",
            questID = questID,
            questTitle = type(snapshot) == "table" and snapshot.title or ("Quest #" .. questID),
          })
    end
    if futureQuest then
      local pickupRouteKey = type(options.pickupRouteKeys) == "table"
          and options.pickupRouteKeys[questID]
        or "quest-accept:" .. tostring(questID)
      for stopIndex = firstQuestStopIndex, #stops do
        local stop = stops[stopIndex]
        stop.futureQuestStage = true
        stop.plannedForAvailableQuestID = questID
        if not stop.preQuestCollectible then
          stop.futureUntilAccepted = true
        end
        if not stop.preQuestCollectible and type(pickupRouteKey) == "string" then
          stop.requiredStopKeys = stop.requiredStopKeys or {}
          stop.requiredStopKeys[#stop.requiredStopKeys + 1] = pickupRouteKey
        end
      end
      for unmappedIndex = firstQuestUnmappedIndex, #unmapped do
        local row = unmapped[unmappedIndex]
        row.task = type(row.task) == "table" and row.task or { questID = questID }
        row.task.plannedForAvailableQuestID = questID
        row.task.afterRouteKey = pickupRouteKey
      end
    end
    progress(string.format("Resolving quest objectives (%d/%d)...",
      questIndex, totalQuests))
  end

  local turnInWork = {}
  for _, work in ipairs(objectiveWork) do
    turnInWork[#turnInWork + 1] = {
      questID = work.questID,
      future = true,
      futureUntilAccepted = work.future == true,
    }
  end
  for _, questID in ipairs(turnInIDs) do
    turnInWork[#turnInWork + 1] = { questID = questID }
  end
  for turnInIndex, turnIn in ipairs(turnInWork) do
    local questID, futureTurnIn = turnIn.questID, turnIn.future == true
    local turnInPlan, turnInPlanError = catalog.GetQuestTaskData(questID)
    local snapshot, snapshotError = ToDo.QuestRoute.QuestLogSnapshot(questID, turnInPlan)
    local turnInRecords = type(turnInPlan) == "table"
      and type(turnInPlan.turnIns) == "table" and turnInPlan.turnIns or {}
    local points = {}
    local usedDungeonEntrance = type(turnInPlan) == "table"
      and turnInPlan.turnInUsesDungeonEntrance == true
    local targetName
    if futureTurnIn or type(snapshot) == "table"
      and snapshot.onQuest == true and snapshot.complete == true then
      for _, record in ipairs(turnInRecords) do
        local recordName = type(record.name) == "string" and record.name or nil
        for _, candidate in ipairs(record.positions or record.points or {}) do
          local point = ToDo.QuestRoute.CandidatePoint(candidate, recordName or "Quest hand-in")
          if point then
            point.targetName = point.targetName or recordName
            points[#points + 1] = point
            targetName = targetName or recordName or point.targetName
            usedDungeonEntrance = usedDungeonEntrance
              or point.questieDungeonEntrance == true
          end
        end
        if #points == 0 then
          for _, target in ipairs(type(snapshot) == "table" and snapshot.targets or {}) do
            if target.role == "turnin" and type(target.point) == "table" then
              points[#points + 1] = target.point
            end
          end
        end
      end
    end
    local finisherDetails = #points > 0 and (usedDungeonEntrance
      and "Questie's finisher is inside a dungeon; routing to its known entrance."
      or "Using QuestieDB quest hand-in locations.") or nil
    local questXPBase, questXPLevel =
      ToDo.QuestieSources.QuestXPReward(questID)
    local objectiveRouteKeys = objectiveRouteKeysByQuest[questID] or {}
    local futurePrerequisiteMissing = futureTurnIn
      and (unmappedObjectivesByQuest[questID]
        or (#objectiveRouteKeys == 0 and not satisfiedFutureObjectivesByQuest[questID]))
    if #points > 0 and not futurePrerequisiteMissing then
      local turnInStop = {
        kind = "turnin",
        questID = questID,
        questTitle = snapshot.title or ("Quest #" .. questID),
        objectiveText = "Quest hand-in",
        futureTurnIn = futureTurnIn or nil,
        futureUntilAccepted = turnIn.futureUntilAccepted or nil,
        futureQuestStage = turnIn.futureUntilAccepted or nil,
        plannedForAvailableQuestID = turnIn.futureUntilAccepted and questID or nil,
        routeKey = "quest-turnin:" .. tostring(questID),
        requiredStopKeys = futureTurnIn and objectiveRouteKeys or nil,
        targetName = targetName,
        questXPBase = questXPBase,
        questXPLevel = questXPLevel,
        finisherDetails = finisherDetails,
        details = futureTurnIn and {
          "Future hand-in; navigate only after all quest objectives are complete.",
          finisherDetails,
          ToDo.QuestieSources.QuestXPDetail(questID),
        } or finisherDetails and {
          finisherDetails,
          ToDo.QuestieSources.QuestXPDetail(questID),
        } or { ToDo.QuestieSources.QuestXPDetail(questID) },
        points = points,
      }
      if turnIn.futureUntilAccepted then
        turnInStop.requiredStopKeys = turnInStop.requiredStopKeys or {}
        turnInStop.requiredStopKeys[#turnInStop.requiredStopKeys + 1] =
          type(options.pickupRouteKeys) == "table" and options.pickupRouteKeys[questID]
            or "quest-accept:" .. tostring(questID)
      end
      stops[#stops + 1] = turnInStop
      routeableTurnInByQuestID[questID] = turnInStop
    else
      missing = missing + 1
      local reason = type(snapshot) == "table"
        and (snapshot.reason or "No hand-in location was resolved.")
        or snapshotError or "WoW did not return a quest hand-in snapshot."
      if turnInPlanError then reason = reason .. " " .. turnInPlanError end
      if futurePrerequisiteMissing then
        reason = "The hand-in is planned after the quest objectives, but at least one unfinished objective has no routeable task."
      end
      local turnInTask = {
        kind = "turnin",
        questID = questID,
        questTitle = type(snapshot) == "table" and snapshot.title or ("Quest #" .. questID),
        objectiveText = "Quest hand-in",
        futureTurnIn = futureTurnIn or nil,
        futureUntilAccepted = turnIn.futureUntilAccepted or nil,
        futureQuestStage = turnIn.futureUntilAccepted or nil,
        plannedForAvailableQuestID = turnIn.futureUntilAccepted and questID or nil,
        questXPBase = questXPBase,
        questXPLevel = questXPLevel,
        details = futureTurnIn and {
          "Future hand-in; this task becomes routeable after every unfinished objective has a routeable task.",
          ToDo.QuestieSources.QuestXPDetail(questID, playerLevel),
        } or { ToDo.QuestieSources.QuestXPDetail(questID, playerLevel) },
      }
      if turnIn.futureUntilAccepted then
        turnInTask.afterRouteKey =
          type(options.pickupRouteKeys) == "table" and options.pickupRouteKeys[questID]
          or "quest-accept:" .. tostring(questID)
      end
      AddUnmapped(unmapped, "Quest turn-ins",
        type(snapshot) == "table" and snapshot.title or ("Quest #" .. questID),
        reason, turnInTask)
    end
    progress(string.format("Resolving quest hand-ins (%d/%d)...",
      turnInIndex, totalQuests))
  end
  for parentQuestID, childQuestIDs in pairs(childQuestPrerequisitesByQuest) do
    local parentTurnIn = routeableTurnInByQuestID[parentQuestID]
    if parentTurnIn and parentTurnIn.futureTurnIn then
      local blockedChildID
      for childQuestID in pairs(childQuestIDs) do
        local childTurnIn = routeableTurnInByQuestID[childQuestID]
        if childTurnIn then
          parentTurnIn.requiredStopKeys[#parentTurnIn.requiredStopKeys + 1] =
            childTurnIn.routeKey
        else
          blockedChildID = childQuestID
          break
        end
      end
      if blockedChildID then
        for index = #stops, 1, -1 do
          if stops[index] == parentTurnIn then
            table.remove(stops, index)
            break
          end
        end
        routeableTurnInByQuestID[parentQuestID] = nil
        missing = missing + 1
        AddUnmapped(unmapped, "Quest turn-ins", parentTurnIn.questTitle,
          string.format(
            "The future hand-in also depends on child quest #%d, which has no routeable hand-in task.",
            blockedChildID), {
            kind = "turnin",
            questID = parentQuestID,
            questTitle = parentTurnIn.questTitle,
            objectiveText = "Quest hand-in",
            futureTurnIn = true,
            questXPBase = parentTurnIn.questXPBase,
            questXPLevel = parentTurnIn.questXPLevel,
            details = parentTurnIn.details,
          })
      end
    end
  end
  local questLevelByID = {}
  local questSources = ToDo.QuestieSources
  for _, stop in ipairs(stops) do
    local questID = tonumber(stop.questID)
    if questID and stop.questLevel == nil
      and type(questSources) == "table"
      and type(questSources.QuestXPReward) == "function" then
      local questLevel = questLevelByID[questID]
      if questLevel == nil then
        local rewardOK, _, level = pcall(questSources.QuestXPReward, questID)
        if rewardOK and Number(tonumber(level)) then
          questLevel = tonumber(level)
          questLevelByID[questID] = questLevel
        else
          questLevelByID[questID] = false
        end
      end
      if questLevel ~= false then stop.questLevel = questLevel end
    end
  end
  return stops, missing, nil, unmapped
end
ToDo.QuestObjectiveProgress.CollectStops = CollectQuestStops

ToDo.AvailableQuest = ToDo.AvailableQuest or {}
ToDo.AvailableQuest.AttachFutureStages = function(api, availableStops, progress,
  projection, baseStops)
  local questIDs, pickupRouteKeys, seen = {}, {}, {}
  local pickups, roots, rootSeen = {}, {}, {}
  local existingPickups, routeableTurnIns = {}, {}

  local function addRoot(questID)
    if not rootSeen[questID] then
      roots[#roots + 1] = questID
      rootSeen[questID] = true
    end
  end

  local function stateHasQuest(state, field, questID)
    local quests = type(state) == "table" and state[field]
    if type(quests) ~= "table" then return false end
    local value = quests[questID]
    if value == nil then value = quests[tostring(questID)] end
    return value == true or value == 1 or type(value) == "table"
  end

  local function addRequiredStopKey(stop, routeKey)
    if type(routeKey) ~= "string" then return end
    stop.requiredStopKeys = stop.requiredStopKeys or {}
    for _, existingKey in ipairs(stop.requiredStopKeys) do
      if existingKey == routeKey then return end
    end
    stop.requiredStopKeys[#stop.requiredStopKeys + 1] = routeKey
  end

  for _, stop in ipairs(baseStops or {}) do
    local questID = tonumber(stop.questID)
    if questID and stop.kind == "availableQuest" then
      existingPickups[questID] = existingPickups[questID] or stop
    elseif questID and stop.kind == "turnin" then
      routeableTurnIns[questID] = true
      addRoot(questID)
    end
  end
  for _, stop in ipairs(availableStops or {}) do
    local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
    if questID then
      stop.routeKey = stop.routeKey or ("quest-accept:" .. tostring(questID))
      existingPickups[questID] = stop
      pickups[#pickups + 1] = stop
      addRoot(questID)
      if not seen[questID] then
        questIDs[#questIDs + 1] = questID
        pickupRouteKeys[questID] = stop.routeKey
        seen[questID] = true
      end
    end
  end

  local chainQuestIDs, chainQuestSeen, predecessorByQuestID = {}, {}, {}
  local plannedTurnIns = {}
  for questID in pairs(routeableTurnIns) do plannedTurnIns[questID] = true end
  for questID in pairs(existingPickups) do
    if not stateHasQuest(projection and projection.state, "completedQuests", questID) then
      plannedTurnIns[questID] = true
    end
  end
  local provider = type(projection) == "table" and projection.provider
  local projectedState = type(projection) == "table" and projection.state
  local chainWarning
  if type(provider) == "table" and type(provider.GetQuest) == "function"
    and type(projectedState) == "table" then
    local function getQuest(questID)
      local ok, quest = pcall(provider.GetQuest, provider, questID)
      if not ok then
        chainWarning = "Quest-chain data could not be read: " .. tostring(quest)
        return nil
      end
      return type(quest) == "table" and quest or nil
    end
    for _, rootQuestID in ipairs(roots) do
      local currentQuestID = rootQuestID
      local currentQuest = getQuest(currentQuestID)
      local pathSeen = { [currentQuestID] = true }
      while currentQuest do
        local nextQuestID = tonumber(currentQuest.nextQuestInChain)
        if not Number(nextQuestID) or nextQuestID <= 0
          or nextQuestID ~= math.floor(nextQuestID) or pathSeen[nextQuestID] then
          break
        end
        pathSeen[nextQuestID] = true
        local predecessorQuestID = currentQuestID
        if not predecessorByQuestID[nextQuestID] then
          predecessorByQuestID[nextQuestID] = predecessorQuestID
        end
        if stateHasQuest(projectedState, "completedQuests", nextQuestID) then
          plannedTurnIns[nextQuestID] = false
        elseif stateHasQuest(projectedState, "activeQuests", nextQuestID) then
          plannedTurnIns[nextQuestID] = routeableTurnIns[nextQuestID] == true
        elseif existingPickups[nextQuestID] then
          plannedTurnIns[nextQuestID] = routeableTurnIns[nextQuestID] == true
            or seen[nextQuestID] == true
        else
          plannedTurnIns[nextQuestID] = true
          if not chainQuestSeen[nextQuestID] then
            chainQuestIDs[#chainQuestIDs + 1] = nextQuestID
            chainQuestSeen[nextQuestID] = true
          end
        end
        currentQuestID = nextQuestID
        currentQuest = getQuest(currentQuestID)
        if chainWarning then break end
      end
      if chainWarning then break end
    end
  end

  if chainWarning then return nil, 0, chainWarning, {} end
  if #chainQuestIDs > 0 then
    local selectedCategories = type(db) == "table"
      and ToDo.AvailableQuest.SelectedCategories() or nil
    local chainStops, _, collectionWarning = ToDo.AvailableQuest.CollectStops(
      api, baseStops or availableStops, progress, true, false,
      selectedCategories, nil, db, {
        state = projectedState,
        availability = { questIDs = chainQuestIDs },
      })
    if type(chainStops) ~= "table" then
      return nil, 0, collectionWarning or "Quest-chain pickup data is unavailable.", {}
    end
    chainWarning = collectionWarning
    local chainPickupsByQuestID = {}
    for _, stop in ipairs(chainStops) do
      local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
      if questID then chainPickupsByQuestID[questID] = stop end
    end
    for _, questID in ipairs(chainQuestIDs) do
      local stop = chainPickupsByQuestID[questID]
      local predecessorQuestID = predecessorByQuestID[questID]
      local predecessorComplete = predecessorQuestID
        and stateHasQuest(projectedState, "completedQuests", predecessorQuestID)
      local predecessorRouteable = not predecessorQuestID or predecessorComplete
        or plannedTurnIns[predecessorQuestID] == true
      local predecessorPickupMissing = predecessorQuestID
        and chainQuestSeen[predecessorQuestID]
        and not chainPickupsByQuestID[predecessorQuestID]
      if stop and predecessorRouteable and not predecessorPickupMissing then
        stop.routeKey = "quest-accept:" .. tostring(questID)
        stop.futureQuestStage = true
        if plannedTurnIns[predecessorQuestID] then
          addRequiredStopKey(stop, "quest-turnin:" .. tostring(predecessorQuestID))
        end
        pickups[#pickups + 1] = stop
        existingPickups[questID] = stop
        plannedTurnIns[questID] = true
        if not seen[questID] then
          questIDs[#questIDs + 1] = questID
          pickupRouteKeys[questID] = stop.routeKey
          seen[questID] = true
        end
      else
        plannedTurnIns[questID] = false
        if not stop then
          chainWarning = chainWarning or string.format(
            "Quest-chain pickup for quest #%d has no routeable starter location.",
            questID)
        end
      end
    end
  end

  for questID, stop in pairs(existingPickups) do
    local predecessorQuestID = predecessorByQuestID[questID]
    if predecessorQuestID and plannedTurnIns[predecessorQuestID] then
      addRequiredStopKey(stop, "quest-turnin:" .. tostring(predecessorQuestID))
    end
  end

  if #questIDs == 0 then return availableStops or {}, 0, chainWarning, {} end

  local precollectRequirements = {}
  local futureStops, missing, reason, unmapped = CollectQuestStops(
    api, {}, {}, progress, {
      futureQuestIDs = questIDs,
      pickupRouteKeys = pickupRouteKeys,
      precollectRequirements = precollectRequirements,
    })
  if type(futureStops) ~= "table" then
    return nil, missing, reason, unmapped
  end
  local combined = {}
  for _, stop in ipairs(pickups) do
    local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
    if questID and precollectRequirements[questID] then
      stop.precollectItemRequirements = precollectRequirements[questID]
    end
    combined[#combined + 1] = stop
  end
  for _, stop in ipairs(futureStops) do combined[#combined + 1] = stop end
  return combined, missing, chainWarning, unmapped
end

local function RealmIsPvP()
  local game = ToDo.Ports.Get("wow")
  if type(game) ~= "table" or type(game.GetRealmPVPType) ~= "function" then return nil end
  local ok, realmType = pcall(game.GetRealmPVPType)
  if not ok then return nil end
  if type(realmType) == "boolean" then return realmType end
  if type(realmType) ~= "string" then return nil end
  realmType = realmType:lower():gsub("[%s_%-]", "")
  if realmType == "pvp" or realmType == "rppvp" then return true end
  if realmType == "normal" or realmType == "pve" or realmType == "rp" then return false end
  return nil
end

local function TaxiFactionAllowed(nodeFaction, playerFaction, isPvPRealm)
  local game = ToDo.Ports.Get("wow")
  local factionEnum = type(game) == "table" and type(game.Enum) == "table"
    and game.Enum.FlightPathFaction or nil
  local neutralID = type(factionEnum) == "table" and factionEnum.Neutral or 0
  local allianceID = type(factionEnum) == "table" and factionEnum.Alliance or 2
  local hordeID = type(factionEnum) == "table" and factionEnum.Horde or 1
  if nodeFaction == neutralID or nodeFaction == "Neutral" then return true, false, true end
  local nodeSide
  if nodeFaction == allianceID then
    nodeSide = "A"
  elseif nodeFaction == hordeID then
    nodeSide = "H"
  elseif type(nodeFaction) == "string" then
    local value = nodeFaction:upper()
    if value == "NEUTRAL" or value == "N" then return true, false, true end
    local alliance = value == "A" or value == "ALLIANCE" or value:find("A", 1, true) ~= nil
    local horde = value == "H" or value == "HORDE" or value:find("H", 1, true) ~= nil
    if alliance and horde then return true, false, true end
    if alliance then nodeSide = "A" elseif horde then nodeSide = "H" end
  end
  if not nodeSide then return false, false, false end
  if nodeSide == playerFaction then return true, false, true end
  return isPvPRealm == false, true, true
end

local function FlightPathCharacterKey()
  local game = ToDo.Ports.Get("wow")
  if type(game) == "table" and type(game.UnitGUID) == "function" then
    local ok, guid = pcall(game.UnitGUID, "player")
    if ok and type(guid) == "string" and guid ~= "" then return guid end
  end
  local realm = type(game) == "table" and type(game.GetRealmName) == "function"
    and game.GetRealmName() or ""
  local name = type(game) == "table" and type(game.UnitName) == "function"
    and game.UnitName("player") or "player"
  return tostring(realm) .. ":" .. tostring(name)
end

local function FlightPathProfile()
  local profileDB = type(db) == "table" and db or {}
  profileDB.flightPathKnowledge = type(profileDB.flightPathKnowledge) == "table"
    and profileDB.flightPathKnowledge or {}
  local key = FlightPathCharacterKey()
  local profile = profileDB.flightPathKnowledge[key]
  if type(profile) ~= "table" then
    profile = { nodes = {}, continents = {} }
    profileDB.flightPathKnowledge[key] = profile
  end
  profile.nodes = type(profile.nodes) == "table" and profile.nodes or {}
  profile.continents = type(profile.continents) == "table" and profile.continents or {}
  if (tonumber(profile.dataVersion) or 0) < 2 then
    for nodeID, knowledge in pairs(profile.nodes) do
      if type(knowledge) == "table" and knowledge.source == "nativeMap" then
        profile.nodes[nodeID] = nil
      end
    end
    profile.mapExploration = nil
    profile.dataVersion = 2
  end
  return profile
end

local function FlightPathTimestamp()
  return type(time) == "function" and time() or 0
end

local function FlightPathLog(event, fields)
  if not db then return end
  db.flightPathLog = type(db.flightPathLog) == "table" and db.flightPathLog or {}
  local parts = { date("%Y-%m-%d %H:%M:%S"), tostring(event) }
  local keys = {}
  for key, value in pairs(type(fields) == "table" and fields or {}) do
    if type(value) == "string" or type(value) == "number" or type(value) == "boolean" then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local value = tostring(fields[key]):gsub("[%c|]", " ")
    if #value > 400 then value = value:sub(1, 397) .. "..." end
    parts[#parts + 1] = tostring(key) .. "=" .. value
  end
  local line = table.concat(parts, " ")
  if #line > MAX_FLIGHT_PATH_LOG_LINE_LENGTH then
    line = line:sub(1, MAX_FLIGHT_PATH_LOG_LINE_LENGTH - 3) .. "..."
  end
  local log = db.flightPathLog
  log[#log + 1] = line
  while #log > MAX_FLIGHT_PATH_LOG_ENTRIES do
    table.remove(log, 1)
  end
end

local function RouteBuildLog(trigger, outcome)
  if not db then return end
  local message = tostring(outcome)
  if trigger == "Route event response"
    or message:match("^Refresh scheduled with ")
    or message:match("^Refresh timer fired")
    or message == "Route not rebuilt (automatic updates are off)" then
    return
  end
  if ToDo.RouteEventTraceState.active and trigger ~= "Route trace"
    and not (trigger == "Route rebuild" and message:match("^Started %("))
    and not (trigger == "Route evaluation" and message:match("^Started "))
    and trigger ~= "Route build error"
    and trigger ~= "Hub-to-hub model"
    and trigger ~= "Route ordering timing"
    and trigger ~= "Route display timing"
    and trigger ~= "Taxi capture" then
    return
  end
  db.routeBuildLog = type(db.routeBuildLog) == "table" and db.routeBuildLog or {}
  local labels = {
    PLAYER_ENTERING_WORLD = "World entered or reloaded",
    ZONE_CHANGED_NEW_AREA = "Area changed",
    QUEST_WATCH_UPDATE = "Quest progress changed",
    QUEST_ACCEPTED = "Quest accepted",
    QUEST_REMOVED = "Quest removed",
    QUEST_TURNED_IN = "Quest turned in",
    PLAYER_LEVEL_UP = "Player leveled up",
    SPELLS_CHANGED = "Spells changed",
    SKILL_LINES_CHANGED = "Skill lines changed",
    NEW_RECIPE_LEARNED = "Recipe learned",
    TRAINER_SHOW = "Trainer opened",
    TRAINER_UPDATE = "Trainer updated",
    TAXIMAP_OPENED = "Flight map opened",
    TAXI_NODE_STATUS_CHANGED = "Flight path status changed",
    BAG_UPDATE_DELAYED = "Bag contents changed",
    ITEM_PUSH = "Library book item added",
    QUEST_LOG_UPDATE = "Quest log changed",
    ["Quest objectives and turn-ins"] = "Quest objectives and turn-ins",
    ["PvP quests"] = "PvP quests",
    ["Flight paths"] = "Flight paths",
    ["Skill upgrades"] = "Skill upgrades",
    ["Available quests"] = "Available quests",
    ["Optional task filtering"] = "Optional task filtering",
    ["Route trace"] = "Route trace",
  }
  local event = labels[trigger] or tostring(trigger or "Unknown event")
    :gsub("_", " "):gsub("%-", " "):lower()
    :gsub("(%a)([%w]*)", function(first, rest) return first:upper() .. rest end)
  local timestamp = date("%Y-%m-%d %H:%M:%S")
  local game = ToDo.Ports.Get("wow")
  if type(game) == "table" and type(game.GetTime) == "function" then
    local elapsedOK, elapsed = pcall(game.GetTime)
    if elapsedOK and Number(elapsed) then
      timestamp = timestamp .. string.format(" (+%.3f)", elapsed)
    end
  end
  local line = timestamp .. " | " .. event .. " | " .. message
  local log = db.routeBuildLog
  log[#log + 1] = line
  while #log > MAX_FLIGHT_PATH_LOG_ENTRIES do
    table.remove(log, 1)
  end

  if diagnosticChatFrame and type(diagnosticChatFrame.AddMessage) == "function" then
    diagnosticChatFrame:AddMessage("|cff66ccffToDoTracker|r " .. line)
  end
end

function ToDo.RouteEventTraceState.LogRouteTrace(record)
  RouteBuildLog("Route trace", ToDo.RouteEventDiagnostics.Format(record))
end

function ToDo.LogDiagnostic(source, message)
  if not db then return false end
  local category = type(source) == "string" and source ~= "" and source or "Diagnostic"
  RouteBuildLog(category, tostring(message))
  return true
end

function ToDo.RouteEventTraceState.NowMilliseconds()
  return ToDo.Ports.NowMilliseconds()
end

function ToDo.RouteEventTraceState.CaptureBagInventory()
  local game = ToDo.Ports.Get("wow")
  if type(game) ~= "table" or type(game.GetBagItemCounts) ~= "function" then
    return nil, "The WoW client does not expose a bag inventory snapshot."
  end
  local ok, counts, reason = pcall(game.GetBagItemCounts, game)
  if not ok then return nil, "Bag inventory snapshot failed: " .. tostring(counts) end
  if type(counts) ~= "table" then
    return nil, tostring(reason or "The WoW client returned invalid bag inventory data.")
  end
  return counts
end

function ToDo.RouteEventTraceState.NewRouteEventTrace(event, startedAt, stateChanged, questDiff,
    inventoryChanges, inventoryError, spellID, sources)
  return {
    event = event,
    action = ToDo.RouteEventDiagnostics.DescribeAction(event, stateChanged, questDiff,
      inventoryChanges, inventoryError, spellID),
    sources = ToDo.RouteEventDiagnostics.SourceNames(sources),
    receivedAt = startedAt,
    handlerMs = 0,
    sourceTimings = {},
  }
end

function ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(trace, reason, completedAt)
  completedAt = completedAt or ToDo.RouteEventTraceState.NowMilliseconds()
  local eventDuration = math.max(0, trace.handlerMs or (completedAt - trace.receivedAt))
  local waitDuration = math.max(0, trace.waitMs or 0)
  ToDo.RouteEventTraceState.LogRouteTrace({
    event = trace.event,
    action = trace.action,
    sources = trace.sources,
    route = reason,
    sourceTimings = {},
    timings = {
      event = eventDuration,
      wait = waitDuration,
      sourceTotal = 0,
      compare = 0,
      order = 0,
      other = 0,
      build = 0,
      total = eventDuration + waitDuration,
    },
  })
end

function ToDo.RouteEventTraceState.QueueRouteEventTrace(trace)
  ToDo.RouteEventTraceState.pending[#ToDo.RouteEventTraceState.pending + 1] = trace
end

local questLogSnapshotWarningLogged = false
local function RecordQuestLogState(trigger, prime, eventName, eventQuestID)
  local changed, diff, reason
  if prime then
    changed, reason = questLogStateTracker:Prime(ToDo.Ports.Get("wow"))
  else
    changed, diff, reason = questLogStateTracker:ObserveEvent(
      eventName, ToDo.Ports.Get("wow"), eventQuestID)
  end
  if reason then
    if not questLogSnapshotWarningLogged then
      RouteBuildLog(trigger,
        "Quest state could not be compared; refreshing conservatively. " .. tostring(reason))
      questLogSnapshotWarningLogged = true
    end
  else
    questLogSnapshotWarningLogged = false
  end
  return changed, diff
end

local function RouteSourceStart(source)
  RouteBuildLog(source, "Source state refresh started.")
  return ToDo.Ports.NowMilliseconds()
end

local function RouteSourceFinish(source, startedAt, result)
  local finishedAt = ToDo.Ports.NowMilliseconds()
  local elapsed = math.max(0, finishedAt - startedAt)
  if ToDo.RouteEventTraceState.active and source == "Optional task filtering" then
    ToDo.RouteEventTraceState.active.sourceTimings.optionalFiltering = {
      ms = elapsed,
      refreshed = true,
    }
  end
  RouteBuildLog(source, string.format("Source state refresh finished in %.0f ms (%s).",
    elapsed, tostring(result)))
end

function ToDo.RouteEventTraceState.RecordRouteSourceTiming(key, startedAt, refreshed)
  if not ToDo.RouteEventTraceState.active then return end
  ToDo.RouteEventTraceState.active.sourceTimings[key] = {
    ms = math.max(0, ToDo.RouteEventTraceState.NowMilliseconds() - startedAt),
    refreshed = refreshed == true,
  }
end

ToDo.RouteSourceCache = ToDo.RouteSourceCache or { values = {} }
ToDo.RouteSourceCache.values = ToDo.RouteSourceCache.values or {}
ToDo.RouteSourceCache.pending = type(ToDo.RouteSourceCache.pending) == "table"
  and ToDo.RouteSourceCache.pending or {}

function ToDo.RouteSourceCache.Clone(value, seen)
  if type(value) ~= "table" then return value end
  if Number(value.c) and Number(value.x) and Number(value.y) then return value end
  seen = seen or {}
  if seen[value] then return seen[value] end
  local copy = {}
  seen[value] = copy
  for key, item in pairs(value) do
    copy[key] = ToDo.RouteSourceCache.Clone(item, seen)
  end
  return copy
end

function ToDo.RouteSourceCache.AnchorSignature(stops)
  local anchors, seen = {}, {}
  local function add(point, label)
    if type(point) ~= "table" or not Number(point.c)
      or not Number(point.x) or not Number(point.y) then
      return
    end
    local coordinateKey = table.concat({
      tostring(point.c), tostring(point.x), tostring(point.y),
    }, ":")
    if seen[coordinateKey] then return end
    seen[coordinateKey] = true
    local name = tostring(label or point.n or "selected task")
    anchors[#anchors + 1] = coordinateKey .. ":" .. tostring(#name) .. ":" .. name
  end

  for _, stop in ipairs(stops or {}) do
    if type(stop) == "table" then
      if type(stop.point) == "table" and Number(stop.point.c)
        and Number(stop.point.x) and Number(stop.point.y) then
        add(stop.point, stop.questTitle)
      else
        for _, point in ipairs(stop.points or {}) do add(point, stop.questTitle) end
      end
    end
  end
  table.sort(anchors)
  return table.concat(anchors, "\31")
end

function ToDo.RouteSourceCache.IncludeAvailableQuestsForAnchorChanges(refreshSources, stops)
  if type(refreshSources) ~= "table" or refreshSources.availableQuests == true then
    return refreshSources
  end
  local cached = ToDo.RouteSourceCache.values.availableQuests
  if type(cached) ~= "table"
    or cached.anchorSignature == ToDo.RouteSourceCache.AnchorSignature(stops) then
    return refreshSources
  end
  local updated = ToDo.RouteSourceCache.Clone(refreshSources)
  updated.availableQuests = true
  return updated
end

function ToDo.RouteSourceCache.Get(key, refreshSources, source, collect, summarize)
  local values = ToDo.RouteSourceCache.values
  local refresh = values[key] == nil
    or type(refreshSources) ~= "table" or refreshSources[key] == true
  local measuredAt = ToDo.RouteEventTraceState.active
    and ToDo.RouteEventTraceState.NowMilliseconds() or nil
  local startedAt = refresh and RouteSourceStart(source)
  if refresh then
    values[key] = nil
    local data, reason = collect()
    if not data then
      if startedAt then RouteSourceFinish(source, startedAt, "failed") end
      if measuredAt then
        ToDo.RouteEventTraceState.RecordRouteSourceTiming(key, measuredAt, true)
      end
      return nil, reason, true
    end
    values[key] = data
  else
    RouteBuildLog(source, "Source state cache hit; refresh skipped.")
  end
  local data = ToDo.RouteSourceCache.Clone(values[key])
  if startedAt then
    RouteSourceFinish(source, startedAt, summarize and summarize(data) or "finished")
  end
  if measuredAt then
    ToDo.RouteEventTraceState.RecordRouteSourceTiming(key, measuredAt, refresh)
  end
  return data, nil, refresh
end

function ToDo.RouteSourceCache.Queue(refreshSources)
  if type(refreshSources) ~= "table" then
    ToDo.RouteSourceCache.pending = nil
    return
  end
  local pending = ToDo.RouteSourceCache.pending
  if type(pending) ~= "table" then return end
  for key, refresh in pairs(refreshSources) do
    if refresh == true then pending[key] = true end
  end
end

function ToDo.RouteSourceCache.Take()
  local pending = ToDo.RouteSourceCache.pending
  ToDo.RouteSourceCache.pending = {}
  return pending
end

function ToDo.RouteSourceCache.Finish(refreshSources, completed)
  if completed then return end
  if type(refreshSources) ~= "table" then
    ToDo.RouteSourceCache.pending = nil
    return
  end
  local pending = ToDo.RouteSourceCache.pending
  if type(pending) ~= "table" then return end
  for key, refresh in pairs(refreshSources) do
    if refresh == true then pending[key] = true end
  end
end

local function FlightPathLogSample(samples, value, limit)
  if #samples >= (limit or 12) then return end
  samples[#samples + 1] = tostring(value)
end

ToDo.FlightPathKnowledge = type(ToDo.FlightPathKnowledge) == "table"
  and ToDo.FlightPathKnowledge or {}

ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic = function(event, fields)
  fields = type(fields) == "table" and fields or {}
  local parts = { tostring(event) }
  local eventInfo = fields.eventInfo
  for _, key in ipairs({ "uiMapSystem", "nodeID", "status" }) do
    local value = type(eventInfo) == "table" and eventInfo[key]
    if type(value) == "string" or type(value) == "number" or type(value) == "boolean" then
      parts[#parts + 1] = key .. "=" .. tostring(value)
    end
  end
  for _, key in ipairs({
    "trigger", "nativeTaxiAPI", "taxiMaps", "snapshots", "statusChanged",
    "firstCaptureScheduled", "finalCaptureScheduled", "savedVariablesReady",
    "taxiMapAPI", "delay", "reason", "error", "mapID", "nodeID", "name", "state",
    "slotIndex", "currentNodeID", "destinationID", "api", "resultIDs",
    "resultDetails", "addon", "mixinBefore", "mixinAfter", "loadAttempted",
    "loadCallOK", "loadResult", "loadReason", "isLoadedBefore", "isLoadedAfter",
    "callerEnvAvailable", "mixinCallerEnvBefore", "mixinCallerEnvAfter",
    "mixinCopiedToCallerEnv",
  }) do
    local value = fields[key]
    if type(value) == "string" or type(value) == "number" or type(value) == "boolean" then
      parts[#parts + 1] = key .. "=" .. tostring(value)
    end
  end
  if type(fields.currentNodeIDs) == "table" then
    local ids = {}
    for _, nodeID in ipairs(fields.currentNodeIDs) do ids[#ids + 1] = tostring(nodeID) end
    parts[#parts + 1] = "currentNodeIDs="
      .. (#ids > 0 and table.concat(ids, ",") or "none")
  end
  if type(fields.currentNodes) == "table" then
    for _, node in ipairs(fields.currentNodes) do
      if type(node) == "table" then
        parts[#parts + 1] = string.format("nodeID=%s name=%s mapID=%s state=%s slot=%s",
          tostring(node.nodeID), tostring(node.name or "?"), tostring(node.mapID or "?"),
          tostring(node.state or "?"), tostring(node.slotIndex or "?"))
      end
    end
  end
  local message = table.concat(parts, " ")
  if event == "TODOTRACKER_TAXIMAP_OPENED"
    or event == "TODOTRACKER_TAXI_CURRENT_NODE_QUERY"
    or event == "TODOTRACKER_TAXI_STATUS_CHANGED"
    or event == "TODOTRACKER_TAXI_CAPTURE_SCHEDULED"
    or event == "TODOTRACKER_TAXI_CAPTURE"
    or event == "TODOTRACKER_TAXI_CAPTURE_SKIPPED"
    or event == "TODOTRACKER_TAXI_NODE_API_RESULTS"
    or event == "TODOTRACKER_TAXI_VECTOR_DEPENDENCY" then
    print("|cff66ccffToDoTracker|r [taxi capture] " .. message)
  end
  return ToDo.LogDiagnostic("Taxi capture", message)
end

function ToDo.FlightPathKnowledge.GetRouteData(api)
  api = api or ToDo.Ports.Get("mapwise")
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) == "table" and type(catalog.GetMapWiseData) == "function" then
    local data = catalog.GetMapWiseData(api)
    if type(data) == "table" and type(data.nodes) == "table" then return data end
  end
  local planner = type(api) == "table" and api.RoutePlanner
  if type(planner) ~= "table" or type(planner.Data) ~= "function" then
    return nil, "MapWise RoutePlanner.Data() is unavailable."
  end
  local dataOK, data = pcall(planner.Data, planner)
  if not dataOK then
    return nil, "MapWise RoutePlanner.Data() failed: " .. tostring(data)
  elseif type(data) ~= "table" or type(data.nodes) ~= "table" then
    return nil, "MapWise route data is missing its flight-node list."
  end
  return data
end

local function FlightPathStateStatus(state)
  local game = ToDo.Ports.Get("wow")
  local stateEnum = type(game) == "table" and type(game.Enum) == "table"
    and game.Enum.FlightPathState or {}
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local reachableState = type(stateEnum) == "table" and stateEnum.Reachable or 1
  local unreachableState = type(stateEnum) == "table" and stateEnum.Unreachable or 2
  if state == currentState or state == reachableState then return "discovered" end
  if state == unreachableState then return "notDiscovered" end
end

local function CapturedTaxiNodes(profile, mapWiseNodes)
  profile = type(profile) == "table" and profile or {}
  local captured = {}
  local function getNode(nodeID)
    local key = tostring(nodeID)
    local node = captured[key]
    if not node then
      node = {
        nodeID = tonumber(nodeID) or nodeID,
        key = key,
        states = {},
        locations = {},
      }
      captured[key] = node
    end
    return node
  end
  for continentID, continentData in pairs(type(profile.continents) == "table"
    and profile.continents or {}) do
    local mapID = tonumber(continentID)
    for _, snapshot in pairs(type(continentData) == "table"
      and continentData.masters or {}) do
      if type(snapshot) == "table" then
        local ids = {}
        for nodeID in pairs(type(snapshot.states) == "table" and snapshot.states or {}) do
          ids[tostring(nodeID)] = nodeID
        end
        for nodeID in pairs(type(snapshot.nodes) == "table" and snapshot.nodes or {}) do
          ids[tostring(nodeID)] = nodeID
        end
        for key, nodeID in pairs(ids) do
          local node = getNode(nodeID)
          local state = type(snapshot.states) == "table"
            and (snapshot.states[key] or snapshot.states[nodeID])
          if state ~= nil then node.states[#node.states + 1] = state end
          local metadata = type(snapshot.nodes) == "table"
            and (snapshot.nodes[key] or snapshot.nodes[nodeID])
          if type(metadata) == "table" then
            node.name = node.name or metadata.name
            node.faction = node.faction or metadata.faction
            node.atlasName = node.atlasName or metadata.atlasName
            for _, location in ipairs(type(metadata.locations) == "table"
              and metadata.locations or {}) do
              local x, y = tonumber(location.x), tonumber(location.y)
              local locationMapID = tonumber(location.mapID)
              if locationMapID and x and y then
                local locationKey = table.concat({
                  tostring(locationMapID), tostring(x), tostring(y),
                }, ":")
                if not node.locationKeys then node.locationKeys = {} end
                if not node.locationKeys[locationKey] then
                  node.locationKeys[locationKey] = true
                  node.locations[#node.locations + 1] = {
                    mapID = locationMapID,
                    mapName = location.mapName,
                    x = x,
                    y = y,
                  }
                end
              end
            end
          end
        end
      end
    end
  end

  local nodes, byID = {}, {}
  for key, node in pairs(captured) do
    local record = type(profile.nodes) == "table"
      and (profile.nodes[key] or profile.nodes[node.nodeID])
    local savedStatus = type(record) == "table" and record.source ~= "nativeMap"
      and (record.status == "discovered" or record.status == "notDiscovered")
      and record.status
    local snapshotStatus
    for _, state in ipairs(node.states) do
      local stateStatus = FlightPathStateStatus(state)
      if stateStatus == "discovered" then
        snapshotStatus = stateStatus
        break
      elseif stateStatus == "notDiscovered" then
        snapshotStatus = stateStatus
      end
    end
    if savedStatus == "discovered" or snapshotStatus == "discovered" then
      node.status = "discovered"
    elseif savedStatus == "notDiscovered" or snapshotStatus == "notDiscovered" then
      node.status = "notDiscovered"
    else
      node.status = "unknown"
    end
    if savedStatus then
      node.source = type(record.source) == "string" and record.source or "taxiMap"
      node.at = Number(record.at) and record.at or nil
    else
      node.source = "taxiMap"
    end
    local mapWiseNode = type(mapWiseNodes) == "table"
      and (mapWiseNodes[key] or mapWiseNodes[node.nodeID])
    if type(mapWiseNode) == "table" then
      node.name = node.name or mapWiseNode.n or mapWiseNode.name
      node.zone = mapWiseNode.z or mapWiseNode.zone
      node.faction = node.faction or mapWiseNode.f
    end
    node.location = type(node.name) == "string" and node.name ~= ""
      and node.name or ("Flight path #" .. tostring(node.nodeID))
    table.sort(node.locations, function(first, second)
      if first.mapID ~= second.mapID then return first.mapID < second.mapID end
      if first.x ~= second.x then return first.x < second.x end
      return first.y < second.y
    end)
    nodes[#nodes + 1] = node
    byID[key] = node
  end
  table.sort(nodes, function(first, second)
    local firstName, secondName = first.location:lower(), second.location:lower()
    if firstName == secondName then return tostring(first.nodeID) < tostring(second.nodeID) end
    return firstName < secondName
  end)
  return nodes, byID
end

function ToDo.FlightPathKnowledge.BuildSnapshot(profile, data)
  local mapWiseNodes = type(data) == "table" and data.nodes
  local nodes = CapturedTaxiNodes(profile, mapWiseNodes)
  local rows = {}
  for _, node in ipairs(nodes) do
    local statusLabel = node.status == "discovered" and "Discovered"
      or node.status == "notDiscovered" and "Not discovered" or "Unknown"
    local row = {
      id = node.nodeID,
      name = node.name,
      zone = node.zone,
      location = node.location,
      status = node.status,
      storedStatus = node.status,
      source = node.source,
      at = node.at,
      faction = node.faction,
      locations = node.locations,
      masterData = "Flight path #" .. tostring(node.nodeID) .. " | " .. node.location,
      characterState = statusLabel,
    }
    rows[#rows + 1] = row
  end
  return rows
end

function ToDo.FlightPathKnowledge.GetSnapshot()
  local api = ToDo.Ports.Get("mapwise")
  local data, dataError = ToDo.FlightPathKnowledge.GetRouteData(api)

  local profile = FlightPathProfile()
  local rows, snapshotError = ToDo.FlightPathKnowledge.BuildSnapshot(profile, data)
  if not rows then return nil, snapshotError end
  return rows, dataError
end

local function SetFlightPathStatus(profile, nodeID, status, source)
  if nodeID == nil or (status ~= "discovered" and status ~= "notDiscovered") then return false end
  local key = tostring(nodeID)
  local old = profile.nodes[key]
  local oldStatus = type(old) == "table" and old.status or "unknown"
  local oldSource = type(old) == "table" and old.source or nil
  if oldStatus == "discovered" and status == "notDiscovered" and oldSource == "taxiMap" then
    return false
  end
  if oldStatus == status then
    if source ~= "taxiMap" or oldSource == "taxiMap" then return false end
    profile.nodes[key] = { status = status, source = source, at = FlightPathTimestamp() }
    return true
  end
  profile.nodes[key] = { status = status, source = source, at = FlightPathTimestamp() }
  return true
end

local function TaxiMapIDs()
  local game = ToDo.Ports.Get("wow")
  local maps, seenMaps = {}, {}
  local function add(mapID)
    if Number(mapID) and not seenMaps[mapID] then
      seenMaps[mapID] = true
      maps[#maps + 1] = mapID
    end
  end
  if type(game.GetTaxiMapID) == "function" then
    local ok, mapID = pcall(game.GetTaxiMapID)
    if ok then add(mapID) end
  end
  add(1414)
  add(1415)
  if type(game.C_Map) == "table" and type(game.C_Map.GetBestMapForUnit) == "function" then
    local ok, mapID = pcall(game.C_Map.GetBestMapForUnit, "player")
    if ok then add(mapID) end
  end
  return maps
end

function ToDo.FlightPathKnowledge.EnsureSharedMapVectors(game)
  local callerEnvironment = type(getfenv) == "function" and getfenv(1) or nil
  local function readVectorMixin()
    local mixin = type(game) == "table" and game.Vector2DMixin
    if type(mixin) ~= "table" then mixin = Vector2DMixin end
    return mixin
  end
  local mixin = readVectorMixin()
  local mixinBefore = type(mixin) == "table"
  local mixinCallerEnvBefore = type(callerEnvironment) == "table"
    and type(rawget(callerEnvironment, "Vector2DMixin")) == "table"
  local addons = type(game) == "table" and type(game.C_AddOns) == "table"
    and game.C_AddOns or C_AddOns
  local isAddOnLoaded = type(addons) == "table" and addons.IsAddOnLoaded
  if type(isAddOnLoaded) ~= "function" then
    isAddOnLoaded = type(game) == "table" and game.IsAddOnLoaded or IsAddOnLoaded
  end
  local function readLoadedState()
    if type(isAddOnLoaded) ~= "function" then return "unavailable" end
    local ok, loaded = pcall(isAddOnLoaded, "Blizzard_SharedXML")
    return ok and tostring(loaded) or ("error:" .. tostring(loaded))
  end
  local loadedBefore = readLoadedState()
  local loadAddOn = type(addons) == "table" and addons.LoadAddOn
  if type(loadAddOn) ~= "function" then
    loadAddOn = type(game) == "table" and game.LoadAddOn or LoadAddOn
  end
  local loadAttempted = not mixinBefore and type(loadAddOn) == "function"
  local loadCallOK, loadResult, loadReason
  if mixinBefore then
    loadCallOK, loadResult, loadReason = "not-needed", "already-available", "mixin-present"
  elseif loadAttempted then
    loadCallOK, loadResult, loadReason = pcall(loadAddOn, "Blizzard_SharedXML")
  else
    loadCallOK, loadResult, loadReason = false, "LoadAddOn API unavailable", "no-loader"
  end
  mixin = readVectorMixin()
  local mixinAvailable = type(mixin) == "table"
  local mixinCopiedToCallerEnv = false
  if mixinAvailable and type(callerEnvironment) == "table"
    and type(rawget(callerEnvironment, "Vector2DMixin")) ~= "table" then
    rawset(callerEnvironment, "Vector2DMixin", mixin)
    mixinCopiedToCallerEnv = true
  end
  local mixinCallerEnvAfter = type(callerEnvironment) == "table"
    and type(rawget(callerEnvironment, "Vector2DMixin")) == "table"
  local dependencyError
  if not mixinAvailable then
    dependencyError = "Vector2DMixin is still unavailable after LoadAddOn"
  elseif type(callerEnvironment) ~= "table" or not mixinCallerEnvAfter then
    dependencyError = "Vector2DMixin is unavailable in the caller environment"
  end
  ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic(
    "TODOTRACKER_TAXI_VECTOR_DEPENDENCY", {
      addon = "Blizzard_SharedXML",
      mixinBefore = tostring(mixinBefore),
      mixinAfter = tostring(mixinAvailable),
      callerEnvAvailable = tostring(type(callerEnvironment) == "table"),
      mixinCallerEnvBefore = tostring(mixinCallerEnvBefore),
      mixinCallerEnvAfter = tostring(mixinCallerEnvAfter),
      mixinCopiedToCallerEnv = tostring(mixinCopiedToCallerEnv),
      loadAttempted = tostring(loadAttempted),
      loadCallOK = tostring(loadCallOK),
      loadResult = tostring(loadResult),
      loadReason = tostring(loadReason),
      isLoadedBefore = loadedBefore,
      isLoadedAfter = readLoadedState(),
      error = dependencyError,
    })
  return mixinAvailable
end

ToDo.FlightPathKnowledge.CurrentTaxiMapSlot = function()
  local game = ToDo.Ports.Get("wow")
  if type(game) ~= "table" then return nil, nil end

  local mapID
  if type(game.GetTaxiMapID) == "function" then
    local ok, value = pcall(game.GetTaxiMapID)
    if ok and Number(value) then mapID = value end
  end
  if not mapID or type(game.NumTaxiNodes) ~= "function"
    or type(game.TaxiNodeGetType) ~= "function" then
    return mapID, nil
  end

  local countOK, count = pcall(game.NumTaxiNodes)
  if not countOK or not Number(count) then return mapID, nil end
  for slot = 1, count do
    local typeOK, nodeType = pcall(game.TaxiNodeGetType, slot)
    if typeOK and nodeType == "CURRENT" then return mapID, slot end
  end
  return mapID, nil
end

ToDo.FlightPathKnowledge.ReadCurrentTaxiNodes = function()
  local function formatTaxiNodeAPIResults(rows, api)
    local ids, details = {}, {}
    for _, node in ipairs(type(rows) == "table" and rows or {}) do
      if type(node) == "table" and node.nodeID and not node.isMapLayerTransition then
        local nodeID = tostring(node.nodeID)
        ids[#ids + 1] = nodeID
        if api == "C_TaxiMap.GetAllTaxiNodes" then
          details[#details + 1] = nodeID .. ":state=" .. tostring(node.state or "?")
            .. ":slot=" .. tostring(node.slotIndex or "?")
        else
          details[#details + 1] = nodeID .. ":isUndiscovered="
            .. tostring(node.isUndiscovered)
        end
      end
    end
    return #ids > 0 and table.concat(ids, ",") or "none",
      #details > 0 and table.concat(details, ",") or "none"
  end

  local game = ToDo.Ports.Get("wow")
  local taxiMap = type(game) == "table" and game.C_TaxiMap
  local getAllTaxiNodes = type(taxiMap) == "table"
    and type(taxiMap.GetAllTaxiNodes) == "function" and taxiMap.GetAllTaxiNodes
  local stateEnum = type(game.Enum) == "table" and game.Enum.FlightPathState
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local currentMapID, currentSlot = ToDo.FlightPathKnowledge.CurrentTaxiMapSlot()
  local rows, destinations, seen, seenDestinations, errors = {}, {}, {}, {}, {}
  if not getAllTaxiNodes then
    ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic(
      "TODOTRACKER_TAXI_NODE_API_RESULTS", {
        api = "C_TaxiMap.GetAllTaxiNodes", error = "API unavailable",
      })
    errors[#errors + 1] = "C_TaxiMap.GetAllTaxiNodes is unavailable."
  end
  if getAllTaxiNodes then
    ToDo.FlightPathKnowledge.EnsureSharedMapVectors(game)
  end

  for _, mapID in ipairs(TaxiMapIDs()) do
    local nodes
    if getAllTaxiNodes then
      local ok
      ok, nodes = pcall(getAllTaxiNodes, mapID)
      if not ok then
        errors[#errors + 1] = "map " .. tostring(mapID) .. ": " .. tostring(nodes)
        ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic(
          "TODOTRACKER_TAXI_NODE_API_RESULTS", {
            api = "C_TaxiMap.GetAllTaxiNodes", mapID = mapID,
            error = tostring(nodes),
          })
      elseif type(nodes) == "table" then
        local resultIDs, resultDetails =
          formatTaxiNodeAPIResults(nodes, "C_TaxiMap.GetAllTaxiNodes")
        ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic(
          "TODOTRACKER_TAXI_NODE_API_RESULTS", {
            api = "C_TaxiMap.GetAllTaxiNodes", mapID = mapID,
            resultIDs = resultIDs, resultDetails = resultDetails,
          })
      else
        ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic(
          "TODOTRACKER_TAXI_NODE_API_RESULTS", {
            api = "C_TaxiMap.GetAllTaxiNodes", mapID = mapID,
            error = "unexpected result type " .. type(nodes),
          })
      end
    end

    if type(nodes) == "table" then
      local mapCurrentNodes = {}
      for _, node in ipairs(nodes) do
        if type(node) == "table" and node.nodeID and not node.isMapLayerTransition then
          local isCurrent = node.state == currentState
            or mapID == currentMapID and currentSlot ~= nil
              and tonumber(node.slotIndex) == currentSlot
          local key = tostring(node.nodeID)
          if isCurrent then
            local currentNode = {
              nodeID = tonumber(node.nodeID) or node.nodeID,
              name = node.name,
              mapID = mapID,
              state = node.state,
              slotIndex = node.slotIndex,
            }
            mapCurrentNodes[#mapCurrentNodes + 1] = currentNode
            if not seen[key] then
              rows[#rows + 1] = currentNode
              seen[key] = true
            end
          end
        end
      end
      for _, currentNode in ipairs(mapCurrentNodes) do
        for _, node in ipairs(nodes) do
          if type(node) == "table" and node.nodeID and not node.isMapLayerTransition
            and tostring(node.nodeID) ~= tostring(currentNode.nodeID) then
            local key = table.concat({
              tostring(mapID), tostring(currentNode.nodeID), tostring(node.nodeID),
            }, ":")
            if not seenDestinations[key] then
              destinations[#destinations + 1] = {
                mapID = mapID,
                currentNodeID = currentNode.nodeID,
                destinationID = tonumber(node.nodeID) or node.nodeID,
                name = node.name,
                state = node.state,
                slotIndex = node.slotIndex,
              }
              seenDestinations[key] = true
            end
          end
        end
      end
    end
  end
  if #rows > 0 then
    return rows, #errors > 0 and table.concat(errors, "; ") or nil, destinations
  end
  if #errors > 0 then return rows, table.concat(errors, "; "), destinations end
  return rows, "No current taxi node was returned by C_TaxiMap.", destinations
end

function ToDo.FlightPathKnowledge.FindMapWiseLocation(nodeID)
  local api = ToDo.Ports.Get("mapwise")
  local routeData = ToDo.FlightPathKnowledge.GetRouteData(api)
  if type(routeData) ~= "table" then return nil, "MapWise route nodes are unavailable." end
  local node = routeData.nodes[nodeID] or routeData.nodes[tonumber(nodeID)]
  if type(node) ~= "table" or type(node.n) ~= "string" then
    return nil, "MapWise has no name for taxi node " .. tostring(nodeID) .. "."
  end
  local catalog = type(api.Data) == "table" and api.Data.records
  if type(catalog) ~= "table" then
    return nil, "MapWise's mapped-place catalog is unavailable."
  end

  local wantedFull = node.n:lower():gsub("[^%w]", "")
  local baseName = node.n:match("^(.-),") or node.n
  local wantedName = baseName:lower():gsub("[^%w]", "")
  for _, record in ipairs(catalog) do
    if type(record) == "table" and type(record.services) == "table" then
      local flightMaster = false
      for _, service in ipairs(record.services) do
        if service == "flightmaster" then
          flightMaster = true
          break
        end
      end
      if flightMaster then
        local recordName = tostring(record.en or record.name or ""):lower()
          :gsub("[^%w]", "")
        local matches = recordName == wantedName or recordName == wantedFull
        if not matches and type(record.exactText) == "string" then
          for alias in record.exactText:gmatch("[^|]+") do
            alias = alias:lower():gsub("[^%w]", "")
            if alias == wantedName or alias == wantedFull then
              matches = true
              break
            end
          end
        end
        if matches and type(record.positions) == "table" then
          for _, point in ipairs(record.positions) do
            local mapID = type(point) == "table" and tonumber(point.zone)
            local x = type(point) == "table" and tonumber(point.x)
            local y = type(point) == "table" and tonumber(point.y)
            if Number(mapID) and Number(x) and Number(y)
              and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
              return { mapID = mapID, x = x, y = y, source = "MapWise" }
            end
          end
        end
      end
    end
  end
  return nil, "MapWise has no mapped flight-master position for " .. node.n .. "."
end

function ToDo.FlightPathKnowledge.FindMapLocation(nodeID, profileOverride)
  if nodeID == nil then return nil, "A taxi node ID is required." end

  local routeData = ToDo.FlightPathKnowledge.GetRouteData()
  local profile = type(profileOverride) == "table" and profileOverride or FlightPathProfile()
  local _, capturedNodes = CapturedTaxiNodes(profile,
    type(routeData) == "table" and routeData.nodes)
  local captured = capturedNodes[tostring(nodeID)]
  for _, location in ipairs(type(captured) == "table"
    and type(captured.locations) == "table" and captured.locations or {}) do
    local x, y = tonumber(location.x), tonumber(location.y)
    if Number(location.mapID) and Number(x) and Number(y)
      and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
      return {
        mapID = location.mapID,
        x = x,
        y = y,
        source = "Flight master",
      }
    end
  end

  local mapped, mappedError = ToDo.FlightPathKnowledge.FindMapWiseLocation(nodeID)
  if mapped then return mapped end
  return nil, "No captured flight-master location is available. MapWise fallback failed: "
    .. tostring(mappedError)
end

local function CaptureTaxiMapSnapshot(profile)
  profile.nodes = type(profile.nodes) == "table" and profile.nodes or {}
  profile.continents = type(profile.continents) == "table" and profile.continents or {}
  local game = ToDo.Ports.Get("wow")
  local taxiMap = type(game) == "table" and game.C_TaxiMap
  if type(taxiMap) ~= "table" or type(taxiMap.GetAllTaxiNodes) ~= "function" then
    FlightPathLog("taxi-map-api-missing", { api = "C_TaxiMap.GetAllTaxiNodes" })
    return false, 0, 0
  end
  local stateEnum = type(game.Enum) == "table" and game.Enum.FlightPathState or nil
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local changed, masterStatusChanged = false, false
  local seenOrigins = {}
  local mapScans, snapshots, originSamples = 0, 0, {}
  local currentTaxiMapID, currentTaxiSlot = ToDo.FlightPathKnowledge.CurrentTaxiMapSlot()

  for _, mapID in ipairs(TaxiMapIDs()) do
    local ok, rows = pcall(taxiMap.GetAllTaxiNodes, mapID)
    if not ok then
      FlightPathLog("taxi-map-scan", { map = mapID, error = rows })
    elseif type(rows) == "table" then
      mapScans = mapScans + 1
      local originID
      local originDetection
      local stateCounts, samples = {}, {}
      local nodeRows = 0
      for _, node in ipairs(rows) do
        if type(node) == "table" and node.nodeID and not node.isMapLayerTransition then
          nodeRows = nodeRows + 1
          if Number(node.state) then
            local stateKey = tostring(node.state)
            stateCounts[stateKey] = (stateCounts[stateKey] or 0) + 1
          end
          local currentByState = node.state == currentState
          local currentBySlot = mapID == currentTaxiMapID and currentTaxiSlot ~= nil
            and tonumber(node.slotIndex) == currentTaxiSlot
          if currentByState or currentBySlot then
            originID = originID or node.nodeID
            originDetection = currentByState and "state" or "legacySlot"
          end
        end
      end
      local stateParts = {}
      for state, count in pairs(stateCounts) do
        stateParts[#stateParts + 1] = state .. ":" .. count
      end
      table.sort(stateParts)
      if originID and not seenOrigins[originID] then
        seenOrigins[originID] = true
        snapshots = snapshots + 1
        masterStatusChanged = SetFlightPathStatus(
          profile, originID, "discovered", "taxiMap") or masterStatusChanged
        FlightPathLogSample(originSamples, tostring(originID))
        local continentKey = tostring(mapID)
        local continentData = profile.continents[continentKey]
        if type(continentData) ~= "table" then
          continentData = { masters = {} }
          profile.continents[continentKey] = continentData
        end
        continentData.masters = type(continentData.masters) == "table" and continentData.masters or {}
        local masterKey = tostring(originID)
        local snapshot = { states = {}, nodes = {}, updatedAt = FlightPathTimestamp() }
        for _, node in ipairs(rows) do
          if type(node) == "table" and node.nodeID and not node.isMapLayerTransition then
            local nodeKey = tostring(node.nodeID)
            snapshot.states[nodeKey] = Number(node.state) and node.state or "unknown"
            local metadata = {
              name = type(node.name) == "string" and node.name or nil,
              faction = node.faction,
              atlasName = type(node.atlasName) == "string" and node.atlasName or nil,
              locations = {},
            }
            local position = node.position
            local positionOK, x, y = pcall(function()
              if type(position) ~= "table" then return nil, nil end
              local positionX, positionY = tonumber(position.x), tonumber(position.y)
              if (not positionX or not positionY) and type(position.GetXY) == "function" then
                positionX, positionY = position:GetXY()
                positionX, positionY = tonumber(positionX), tonumber(positionY)
              end
              return positionX, positionY
            end)
            if positionOK and Number(x) and Number(y)
              and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
              metadata.locations[1] = {
                mapID = mapID,
                x = x,
                y = y,
              }
            end
            snapshot.nodes[nodeKey] = metadata
            FlightPathLogSample(samples, tostring(node.nodeID) .. ":" ..
              tostring(node.name or "?") ..
              ":state=" .. tostring(node.state) ..
              ":f=" .. tostring(node.faction or "?"))
          end
        end
        continentData.masters[masterKey] = snapshot
        changed = true
      end
      FlightPathLog("taxi-map-scan", {
        map = mapID, rows = nodeRows, origin = originID or "none",
        originDetection = originDetection or "none",
        states = table.concat(stateParts, ","),
        sample = table.concat(samples, ","),
      })
    else
      FlightPathLog("taxi-map-scan", { map = mapID, resultType = type(rows) })
    end
  end
  FlightPathLog("taxi-map-snapshot", {
    maps = mapScans, origins = snapshots, originIDs = table.concat(originSamples, ","),
  })
  return changed, mapScans, snapshots, masterStatusChanged, originSamples
end

ToDo.FlightPathKnowledge = ToDo.FlightPathKnowledge or {}
ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot = CaptureTaxiMapSnapshot

local function ApplyTaxiMapSnapshots(profile)
  local game = ToDo.Ports.Get("wow")
  local stateEnum = type(game) == "table" and type(game.Enum) == "table"
    and game.Enum.FlightPathState or nil
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local reachableState = type(stateEnum) == "table" and stateEnum.Reachable or 1
  local unreachableState = type(stateEnum) == "table" and stateEnum.Unreachable or 2
  local changed, snapshots, reachable, unreachable = false, 0, 0, 0

  for _, continentData in pairs(profile.continents) do
    for masterKey, snapshot in pairs(type(continentData) == "table" and continentData.masters or {}) do
      snapshots = snapshots + 1
      for nodeKey, state in pairs(type(snapshot) == "table" and snapshot.states or {}) do
        local nodeID = tonumber(nodeKey) or nodeKey
        if state == currentState or state == reachableState then
          reachable = reachable + 1
          changed = SetFlightPathStatus(profile, nodeID, "discovered", "taxiMap") or changed
        elseif state == unreachableState then
          unreachable = unreachable + 1
          changed = SetFlightPathStatus(profile, nodeID, "notDiscovered", "taxiMap") or changed
        end
      end
    end
  end
  FlightPathLog("taxi-snapshot-apply", {
    snapshots = snapshots, reachable = reachable, unreachable = unreachable,
    changed = changed, stateValues = currentState .. "," .. reachableState .. "," .. unreachableState,
  })
  return changed, snapshots, reachable, unreachable
end

local function FlightPathScanCount(profile)
  local count = 0
  for _, continentData in pairs(profile.continents) do
    for _ in pairs(type(continentData) == "table" and continentData.masters or {}) do
      count = count + 1
    end
  end
  return count
end

local function NativeTaxiTaskPoint(nodeID, node)
  local locations = type(node) == "table" and node.locations
  if type(locations) ~= "table" or #locations == 0 then
    local mapped, mapError = ToDo.FlightPathKnowledge.FindMapWiseLocation(nodeID)
    if not mapped then
      return nil, "No captured map location is available. " .. tostring(mapError)
    end
    locations = { mapped }
  end

  local game = ToDo.Ports.Get("wow")
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapAPI) ~= "table" or type(mapAPI.GetMapInfoAtPosition) ~= "function" then
    return nil, "WoW could not validate the taxi-node map coordinates."
  end
  local geometry = ToDo.RouteGeometry
  if type(geometry) ~= "table" or type(geometry.World) ~= "function" then
    return nil, "The native map-to-route coordinate converter is unavailable."
  end

  local mapTypes = type(game.Enum) == "table" and game.Enum.UIMapType or {}
  local candidates = {}
  for _, location in ipairs(locations) do
    local x, y = tonumber(location.x), tonumber(location.y)
    if Number(location.mapID) and Number(x) and Number(y)
      and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
      local mapInfo
      if type(mapAPI.GetMapInfo) == "function" then
        local ok, result = pcall(mapAPI.GetMapInfo, location.mapID)
        if ok and type(result) == "table" then mapInfo = result end
      end
      local rank = 10
      if mapInfo and mapInfo.mapType == (mapTypes.Continent or 2) then
        rank = 1
      elseif mapInfo and mapInfo.mapType == (mapTypes.World or 1) then
        rank = 2
      end
      if mapInfo then
        candidates[#candidates + 1] = {
          location = location,
          rank = rank,
        }
      end
    end
  end
  table.sort(candidates, function(left, right)
    if left.rank ~= right.rank then return left.rank < right.rank end
    return tonumber(left.location.mapID) < tonumber(right.location.mapID)
  end)

  for _, candidate in ipairs(candidates) do
    local location = candidate.location
    local ok, areaInfo = pcall(mapAPI.GetMapInfoAtPosition,
      location.mapID, location.x, location.y)
    if ok and type(areaInfo) == "table" then
      local point, pointError = geometry.World(
        location.mapID, location.x, location.y, node.name)
      if type(point) == "table" and point.source == "WoW"
        and Number(point.c) and Number(point.x) and Number(point.y) then
        point.zone = type(areaInfo.name) == "string" and areaInfo.name
          or location.mapName or point.zone
        point.n = node.name
        point.nodeID = tonumber(nodeID) or nodeID
        return point
      elseif pointError then
        return nil, pointError
      end
    end
  end
  return nil, "WoW could not resolve a captured taxi-node position on a world map."
end

local function CollectFlightPathStops(_, includeDisabled, includeAllStatuses, profileOverride)
  if not includeDisabled and not FlightPathsEnabled() then
    FlightPathLog("flightpath-build-skipped", { reason = "source disabled" })
    return {}, 0, nil, {}
  end

  local profile = type(profileOverride) == "table" and profileOverride or FlightPathProfile()
  local _, appliedSnapshots, taxiReachable, taxiUnreachable = ApplyTaxiMapSnapshots(profile)
  local routeData = ToDo.FlightPathKnowledge.GetRouteData()
  local mapWiseNodes = type(routeData) == "table" and routeData.nodes
  local taxiNodes = CapturedTaxiNodes(profile, mapWiseNodes)
  local game = ToDo.Ports.Get("wow")
  local playerFactionName = type(game) == "table" and type(game.UnitFactionGroup) == "function"
    and game.UnitFactionGroup("player")
  local playerFaction = playerFactionName == "Horde" and "H" or playerFactionName == "Alliance" and "A" or nil
  if not playerFaction then
    FlightPathLog("flightpath-build-failed", { reason = "player faction unavailable" })
    return {}, 0, "Could not determine the player's faction for flight-path filtering.", {}, false
  end
  local isPvPRealm = RealmIsPvP()
  local includeUndiscovered = includeAllStatuses
    or ToDo.TaskFilters.IsEnabled("flightPathsUndiscovered")
  local stops, missing, unmapped, warnings = {}, 0, {}, {}
  local candidateCount, eligibleCount = 0, 0
  local unknownCount, discoveredCount, notDiscoveredCount = 0, 0, 0
  local factionExcluded, missingFaction, unknownRealmWithOpposingNodes = 0, false, false
  local unknownSamples, taskSamples = {}, {}
  for _, node in ipairs(taxiNodes) do
    local nodeID = type(node) == "table" and tonumber(node.nodeID)
    if nodeID and type(node) == "table" then
      candidateCount = candidateCount + 1
      local allowed, opposingFaction, factionKnown =
        TaxiFactionAllowed(node.faction, playerFaction, isPvPRealm)
      if not factionKnown then missingFaction = true end
      if opposingFaction and isPvPRealm == nil then unknownRealmWithOpposingNodes = true end
      if allowed then
        eligibleCount = eligibleCount + 1
        if node.status == "notDiscovered" then
          notDiscoveredCount = notDiscoveredCount + 1
          if includeUndiscovered then
            local point, pointError = NativeTaxiTaskPoint(nodeID, node)
            if point then
              stops[#stops + 1] = {
                kind = "flightPath",
                sourceKind = "flightPath",
                flightPathStatus = "undiscovered",
                questTitle = node.name or "Flight path",
                objectiveText = "Discover flight path",
                details = { "A captured flight-master snapshot reports this node as unreachable." },
                points = { point },
              }
              FlightPathLogSample(taskSamples, tostring(nodeID) .. ":" .. tostring(node.name or "?") ..
                ":" .. tostring(node.source))
            else
              missing = missing + 1
              AddUnmapped(unmapped, "Flight paths", node.name or ("Flight path #" .. tostring(nodeID)),
                pointError or "WoW did not provide a verified map location for this taxi node.")
            end
          end
        elseif node.status == "discovered" then
          discoveredCount = discoveredCount + 1
        else
          unknownCount = unknownCount + 1
          FlightPathLogSample(unknownSamples, tostring(nodeID) .. ":" .. tostring(node.name or "?") ..
            ":f=" .. tostring(node.faction or "?") .. ":src=" .. tostring(node.source or "none"))
        end
      else
        factionExcluded = factionExcluded + 1
      end
    end
  end

  if unknownCount > 0 then
    if FlightPathScanCount(profile) == 0 then
      warnings[#warnings + 1] =
        "No flight-master snapshot has been captured; visit a flight master to populate this list."
    else
      warnings[#warnings + 1] = string.format(
        "%d captured flight paths have unknown status and are not routed.",
        unknownCount)
    end
  end
  if missingFaction then warnings[#warnings + 1] = "Some taxi nodes had no usable faction data and were skipped." end
  if unknownRealmWithOpposingNodes then
    warnings[#warnings + 1] = "Could not determine whether this realm is PvP; opposing-faction flight paths were omitted."
  end
  local statusDetails = {
    discovered = discoveredCount,
    undiscovered = notDiscoveredCount,
    unchecked = unknownCount,
    eligible = eligibleCount,
    factionExcluded = factionExcluded,
    realmUnknown = isPvPRealm == nil,
  }
  FlightPathLog("flightpath-build", {
    capturedNodes = candidateCount, eligible = eligibleCount, factionExcluded = factionExcluded,
    appliedSnapshots = appliedSnapshots,
    taxiReachable = taxiReachable, taxiUnreachable = taxiUnreachable,
    pvpRealm = isPvPRealm == nil and "unknown" or isPvPRealm,
    faction = playerFaction, unknown = unknownCount, discovered = discoveredCount,
    notDiscovered = notDiscoveredCount, tasks = #stops, missingCoordinates = missing,
    unknownSample = table.concat(unknownSamples, ";"),
    taskSample = table.concat(taskSamples, ";"),
    warning = #warnings > 0 and table.concat(warnings, " ") or "none",
  })
  return stops, missing, #warnings > 0 and table.concat(warnings, " ") or nil,
    unmapped, true, statusDetails
end

ToDo.FlightPathKnowledge.CollectStopsForProfile = function(api, profile)
  return CollectFlightPathStops(api, true, true, profile)
end

local function CaptureFlightPathDialog(profileOverride, trigger, eventInfo)
  if not db and type(profileOverride) ~= "table" then return false, false, 0 end
  local profile = type(profileOverride) == "table" and profileOverride or FlightPathProfile()
  local function saveCurrentTaxiNode(node)
    local nodeID = type(node) == "table" and node.nodeID
    if nodeID == nil then return false end
    local game = ToDo.Ports.Get("wow")
    local mapID = tonumber(node.mapID)
    if not mapID then mapID = select(1, ToDo.FlightPathKnowledge.CurrentTaxiMapSlot()) end
    if not mapID and type(game) == "table" and type(game.GetTaxiMapID) == "function" then
      local ok, value = pcall(game.GetTaxiMapID)
      if ok then mapID = tonumber(value) end
    end
    if not mapID then mapID = 0 end

    local continentKey, masterKey, nodeKey =
      tostring(mapID), tostring(nodeID), tostring(nodeID)
    local continentData = profile.continents[continentKey]
    if type(continentData) ~= "table" then
      continentData = { masters = {} }
      profile.continents[continentKey] = continentData
    end
    continentData.masters = type(continentData.masters) == "table"
      and continentData.masters or {}
    local snapshot = continentData.masters[masterKey]
    if type(snapshot) ~= "table" then
      snapshot = { states = {}, nodes = {} }
      continentData.masters[masterKey] = snapshot
    end
    snapshot.states = type(snapshot.states) == "table" and snapshot.states or {}
    snapshot.nodes = type(snapshot.nodes) == "table" and snapshot.nodes or {}
    snapshot.states[nodeKey] = type(game) == "table" and type(game.Enum) == "table"
      and type(game.Enum.FlightPathState) == "table"
      and game.Enum.FlightPathState.Current or 0
    local metadata = snapshot.nodes[nodeKey]
    metadata = type(metadata) == "table" and metadata or { locations = {} }
    metadata.name = type(node.name) == "string" and node.name or metadata.name
    metadata.faction = node.faction ~= nil and node.faction or metadata.faction
    metadata.locations = type(metadata.locations) == "table" and metadata.locations or {}
    snapshot.nodes[nodeKey] = metadata
    snapshot.updatedAt = FlightPathTimestamp()
    return true
  end
  local _, maps, snapshots, masterStatusChanged, currentNodeIDs =
    CaptureTaxiMapSnapshot(profile)
  local appliedStatusChanged = ApplyTaxiMapSnapshots(profile)
  currentNodeIDs = type(currentNodeIDs) == "table" and currentNodeIDs or {}
  local seenCurrentNodeIDs = {}
  for _, nodeID in ipairs(currentNodeIDs) do
    seenCurrentNodeIDs[tostring(nodeID)] = true
  end
  for _, node in ipairs(type(eventInfo) == "table" and eventInfo.currentNodes or {}) do
    if type(node) == "table" and node.nodeID ~= nil then
      local nodeID = tostring(node.nodeID)
      saveCurrentTaxiNode(node)
      masterStatusChanged = SetFlightPathStatus(
        profile, node.nodeID, "discovered", "taxiMap") or masterStatusChanged
      if not seenCurrentNodeIDs[nodeID] then
        currentNodeIDs[#currentNodeIDs + 1] = nodeID
        seenCurrentNodeIDs[nodeID] = true
      end
    end
  end
  local changed = masterStatusChanged or appliedStatusChanged
  local game = ToDo.Ports.Get("wow")
  local taxiMap = type(game) == "table" and game.C_TaxiMap
  local taxiMapAPI = type(taxiMap) == "table"
    and type(taxiMap.GetAllTaxiNodes) == "function"
  FlightPathLog("taxi-capture", {
    nativeTaxiAPI = taxiMapAPI,
    maps = maps, snapshots = snapshots, statusChanged = changed,
    masterStatusChanged = masterStatusChanged,
    currentNodeIDs = table.concat(currentNodeIDs or {}, ","),
  })
  ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic("TODOTRACKER_TAXI_CAPTURE", {
      trigger = trigger or "manual",
      eventInfo = eventInfo,
      nativeTaxiAPI = taxiMapAPI,
      taxiMaps = maps,
      taxiMapAPI = taxiMapAPI,
      currentNodeIDs = currentNodeIDs or {},
      snapshots = snapshots,
      statusChanged = changed,
    })
  -- Task Explorer displays a snapshot and does not subscribe to route events.
  local explorer = ToDo.TaskExplorer
  if type(explorer) == "table" and type(explorer.Refresh) == "function" then
    explorer.Refresh()
  end
  return changed, taxiMapAPI, snapshots, 0, currentNodeIDs
end

ToDo.FlightPathKnowledge.CaptureForProfile = function(profile, trigger, eventInfo)
  return CaptureFlightPathDialog(profile, trigger, eventInfo)
end

local function CollectSkillStops(api, progress, sourceDB, projectedState,
    includeFutureSkillTargets)
  local questieSources = ToDo.QuestieSources
  if type(questieSources) ~= "table" or type(questieSources.CollectSkillStops) ~= "function" then
    return {}, 0, "QuestieDB trainer search is unavailable.", {}
  end
  local skillDB = sourceDB or db
  if includeFutureSkillTargets then
    local expanded = {}
    for key, value in pairs(skillDB or {}) do expanded[key] = value end
    expanded.includeFutureSkillTargets = true
    skillDB = expanded
  end
  return questieSources.CollectSkillStops(api, skillDB,
    type(progress) == "function" and progress or YieldRouteBuild, projectedState)
end

ToDo.AvailableQuest.CreateNearestAnchorSearch = function(anchorsByMap)
  local function buildTree(anchors, depth)
    if #anchors == 0 then return nil end
    local axis = depth % 2 == 0 and "x" or "y"
    local otherAxis = axis == "x" and "y" or "x"
    table.sort(anchors, function(first, second)
      local firstPoint, secondPoint = first.point, second.point
      if firstPoint[axis] ~= secondPoint[axis] then
        return firstPoint[axis] < secondPoint[axis]
      end
      if firstPoint[otherAxis] ~= secondPoint[otherAxis] then
        return firstPoint[otherAxis] < secondPoint[otherAxis]
      end
      return first.order < second.order
    end)

    local middle = math.floor((#anchors + 1) / 2)
    local anchor = anchors[middle]
    local point = anchor.point
    local node = {
      anchor = anchor,
      axis = axis,
      minX = point.x,
      maxX = point.x,
      minY = point.y,
      maxY = point.y,
    }
    local left, right = {}, {}
    for index = 1, middle - 1 do left[#left + 1] = anchors[index] end
    for index = middle + 1, #anchors do right[#right + 1] = anchors[index] end
    node.left = buildTree(left, depth + 1)
    node.right = buildTree(right, depth + 1)
    local function includeChild(child)
      if child then
        node.minX = math.min(node.minX, child.minX)
        node.maxX = math.max(node.maxX, child.maxX)
        node.minY = math.min(node.minY, child.minY)
        node.maxY = math.max(node.maxY, child.maxY)
      end
    end
    includeChild(node.left)
    includeChild(node.right)
    return node
  end

  local trees = {}
  for mapID, mapAnchors in pairs(anchorsByMap) do
    local points = {}
    for index, anchor in ipairs(mapAnchors) do points[index] = anchor end
    trees[mapID] = buildTree(points, 0)
  end

  local function nearestWithin(tree, point, radiusSquared, stack)
    if not tree then return nil, nil, 0 end
    local bestAnchor, bestDistanceSquared = nil, radiusSquared
    local checks, stackSize = 0, 1
    stack[1] = tree
    while stackSize > 0 do
      local node = stack[stackSize]
      stack[stackSize] = nil
      stackSize = stackSize - 1

      local dxToBounds = point.x < node.minX and node.minX - point.x
        or point.x > node.maxX and point.x - node.maxX or 0
      local dyToBounds = point.y < node.minY and node.minY - point.y
        or point.y > node.maxY and point.y - node.maxY or 0
      if dxToBounds * dxToBounds + dyToBounds * dyToBounds <= bestDistanceSquared then
        local anchor, anchorPoint = node.anchor, node.anchor.point
        local dx, dy = point.x - anchorPoint.x, point.y - anchorPoint.y
        local distanceSquared = dx * dx + dy * dy
        checks = checks + 1
        if distanceSquared <= bestDistanceSquared
          and (not bestAnchor or distanceSquared < bestDistanceSquared
            or anchor.order < bestAnchor.order) then
          bestAnchor, bestDistanceSquared = anchor, distanceSquared
        end

        local near, far
        if point[node.axis] < anchorPoint[node.axis] then
          near, far = node.left, node.right
        else
          near, far = node.right, node.left
        end
        if far then
          stackSize = stackSize + 1
          stack[stackSize] = far
        end
        if near then
          stackSize = stackSize + 1
          stack[stackSize] = near
        end
      end
    end
    return bestAnchor, bestAnchor and bestDistanceSquared or nil, checks
  end

  return function(mapID, point, radiusSquared, stack)
    return nearestWithin(trees[mapID], point, radiusSquared, stack)
  end
end

ToDo.AvailableQuest.CollectStops = function(api, baseStops, progress, requiredMode,
  includeDiagnostics, selectedCategories, profileLabel, routeSettings, projection)
  requiredMode = true
  routeSettings = routeSettings or db
  if type(routeSettings) ~= "table" then
    return {}, {}, "Available-quest settings are unavailable."
  end
  local projectedState = type(projection) == "table" and projection.state
  local projectedAvailability = type(projection) == "table" and projection.availability
  if projection and (type(projectedState) ~= "table"
    or type(projectedAvailability) ~= "table"
    or type(projectedAvailability.questIDs) ~= "table") then
    return {}, {}, "Projected quest availability requires state and questIDs."
  end
  local game = ToDo.Ports.Get("wow")
  game = type(game) == "table" and game or _G
  local profiling = type(profileLabel) == "string" and profileLabel ~= ""
  local function profileClock()
    return type(game.debugprofilestop) == "function" and game.debugprofilestop()
      or type(game.GetTime) == "function" and game.GetTime() * 1000 or 0
  end
  local function reportProfile(phase, elapsed, details)
    if not profiling then return end
    RouteBuildLog(profileLabel .. " / " .. phase,
      string.format("Finished in %.0f ms (%s)", math.max(0, elapsed), tostring(details)))
  end
  local totalProfileStartedAt = profiling and profileClock() or nil
  local function categoryEnabled(category)
    return type(selectedCategories) ~= "table" or selectedCategories[category] == true
  end
  local function hasWorldPoint(point)
    return type(point) == "table" and Number(point.c) and Number(point.x) and Number(point.y)
  end
  local stats = {
    routeable = 0,
    anchorCount = 0,
    located = 0,
    unlocated = 0,
    withoutStarter = 0,
    candidateCount = 0,
    categoryCounts = { npc = 0, mobDrops = 0, other = 0 },
    excludedByLevel = 0,
    locationsChecked = false,
    requiredMode = requiredMode == true,
    diagnostics = includeDiagnostics and {} or nil,
    diagnosticsOmitted = 0,
    mode = "Task candidates",
  }
  local function addDiagnostic(diagnostic)
    if not stats.diagnostics then return end
    if #stats.diagnostics < 200 then
      stats.diagnostics[#stats.diagnostics + 1] = diagnostic
    else
      stats.diagnosticsOmitted = stats.diagnosticsOmitted + 1
    end
  end
  local function addReason(diagnostic, reason)
    if diagnostic and #diagnostic.reasons < 6 then
      diagnostic.reasons[#diagnostic.reasons + 1] = reason
    end
  end
  local geometry = RouteGeometry
  if type(geometry) ~= "table" or type(geometry.World) ~= "function"
    or type(geometry.Distance) ~= "function" then
    return {}, stats,
      "ToDo Tracker world coordinates are unavailable for nearby quest checks."
  end

  local anchorPoints = {}
  local function addAnchor(point, label)
    if not hasWorldPoint(point) then return false end
    for _, anchor in ipairs(anchorPoints) do
      if point.c == anchor.point.c and point.x == anchor.point.x and point.y == anchor.point.y then
        return true
      end
    end
    anchorPoints[#anchorPoints + 1] = {
      point = point,
      label = label or point.n or "selected task",
      order = #anchorPoints + 1,
    }
    return true
  end
  for _, stop in ipairs(baseStops or {}) do
    if hasWorldPoint(stop.point) then
      addAnchor(stop.point, stop.questTitle)
    else
      for _, point in ipairs(stop.points or {}) do
        addAnchor(point, stop.questTitle)
      end
    end
  end
  local playerWarning
  if not requiredMode then
    if type(projectedState) == "table" and type(projectedState.position) == "table"
      and Number(projectedState.position.mapID)
      and Number(projectedState.position.x) and Number(projectedState.position.y) then
      local position = projectedState.position
      local pointOK, point = pcall(geometry.World,
        position.mapID, position.x, position.y, position.zone or "your current position")
      if pointOK and addAnchor(point, "your current position") then
        playerWarning = nil
      elseif not pointOK then
        playerWarning = "Could not map the projected player position: " .. tostring(point)
      else
        playerWarning = "ToDo Tracker could not map the projected player position."
      end
    elseif type(geometry.Player) == "function" then
      local ok, point = pcall(geometry.Player)
      if ok and addAnchor(point, "your current position") then
        playerWarning = nil
      elseif not ok then
        playerWarning = "Could not read the player location for available-quest proximity checks: "
          .. tostring(point)
      else
        playerWarning = "ToDo Tracker could not resolve the player location for available-quest proximity checks."
      end
    else
      playerWarning = "ToDo Tracker player location is unavailable for available-quest proximity checks."
    end
  end
  stats.anchorCount = #anchorPoints

  local distanceSquaredFunction = type(geometry.DistanceSquared) == "function"
    and geometry.DistanceSquared
  local anchorsByMap, noAnchors = {}, {}
  local radiusSquared = 0
  for _, anchor in ipairs(anchorPoints) do
    local point = anchor.point
    local mapAnchors = anchorsByMap[point.c]
    if not mapAnchors then
      mapAnchors = {}
      anchorsByMap[point.c] = mapAnchors
    end
    mapAnchors[#mapAnchors + 1] = anchor
  end
  local anchorQueryStack = {}
  local findNearestAnchor = not requiredMode
    and ToDo.AvailableQuest.CreateNearestAnchorSearch(anchorsByMap)

  local availableModule, zoneDB, questieDB = ToDo.AvailableQuest.QuestieModules()
  -- Use Questie's filtered set so its prerequisite, level, and availability rules stay authoritative.
  local availableIDs = type(availableModule) == "table" and availableModule.__availableQuests
  if projectedAvailability then
    availableIDs = {}
    for _, questID in ipairs(projectedAvailability.questIDs) do
      availableIDs[questID] = true
    end
  end
  if type(availableIDs) ~= "table" or type(zoneDB) ~= "table"
    or type(questieDB) ~= "table" or type(questieDB.GetQuest) ~= "function"
    or type(questieDB.GetNPC) ~= "function" or type(questieDB.GetObject) ~= "function"
    or type(questieDB.GetItem) ~= "function" then
    return {}, stats, "Questie's available-quest starter data is unavailable."
  end

  local passRunning = false
  if type(availableModule.__getPassState) == "function" then
    local ok, running = pcall(availableModule.__getPassState)
    passRunning = ok and running == true
  end

  local candidateListStartedAt = profiling and profileClock() or nil
  local candidateListMs = 0
  local questIDs = {}
  for questID, available in pairs(availableIDs) do
    questID = tonumber(questID)
    local blacklist = routeSettings.availableQuestBlacklist
    if available == true and Number(questID) and questID > 0
      and not (type(blacklist) == "table"
        and (blacklist[math.floor(questID)] or blacklist[tostring(math.floor(questID))])) then
      questIDs[#questIDs + 1] = math.floor(questID)
    end
  end
  table.sort(questIDs)
  if candidateListStartedAt then
    candidateListMs = profileClock() - candidateListStartedAt
  end
  stats.candidateCount = #questIDs
  reportProfile("Candidate ID scan and sort", candidateListMs,
    string.format("%d candidate quests", #questIDs))
  if #anchorPoints == 0 and not requiredMode then
    return {}, stats, playerWarning or "No required task or player location is available to anchor optional quests."
  end

  local playerFaction = type(projectedState) == "table" and projectedState.faction
  if not playerFaction and type(game.UnitFactionGroup) == "function" then
    playerFaction = game.UnitFactionGroup("player")
  end
  local function addWorldPoint(points, category, areaID, x, y, starterName, diagnostic,
    sourceLabel, targetName)
    local rawAreaID, rawX, rawY = areaID, x, y
    areaID, x, y = tonumber(areaID), tonumber(x), tonumber(y)
    if not areaID or not Number(x) or not Number(y)
      or x < 0 or x > 100 or y < 0 or y > 100 then
      addReason(diagnostic, string.format("%s: invalid spawn area=%s x=%s y=%s",
        sourceLabel, tostring(rawAreaID), tostring(rawX), tostring(rawY)))
      return
    end
    if type(zoneDB.GetUiMapIdByAreaId) ~= "function" then
      addReason(diagnostic, string.format(
        "%s: no area-to-map lookup for area %s at %.2f,%.2f",
        sourceLabel, tostring(areaID), x / 100, y / 100))
      return
    end
    local mapOK, mapID = pcall(zoneDB.GetUiMapIdByAreaId, zoneDB, areaID)
    mapID = mapOK and tonumber(mapID)
    if not Number(mapID) then
      local parentAreaID
      if type(game.C_Map) == "table" and type(game.C_Map.GetMapInfo) == "function" then
        local infoOK, info = pcall(game.C_Map.GetMapInfo, areaID)
        if infoOK and type(info) == "table" then parentAreaID = tonumber(info.parentMapID) end
      end
      if not Number(parentAreaID) and type(zoneDB.GetParentZoneId) == "function" then
        local parentOK, parent = pcall(zoneDB.GetParentZoneId, zoneDB, areaID)
        if parentOK then parentAreaID = tonumber(parent) end
      end
      if Number(parentAreaID) then
        local parentMapOK, parentMapID =
          pcall(zoneDB.GetUiMapIdByAreaId, zoneDB, parentAreaID)
        mapID = parentMapOK and tonumber(parentMapID)
      end
    end
    if not Number(mapID) then
      addReason(diagnostic, string.format(
        "%s: no UI map mapping for area %s at %.2f,%.2f",
        sourceLabel, tostring(areaID), x / 100, y / 100))
      return
    end
    local ok, point = pcall(geometry.World, mapID, x / 100, y / 100, starterName)
    if ok and hasWorldPoint(point) then
      if type(targetName) == "string" and targetName ~= "" then
        point.targetName = targetName
      end
      points[#points + 1] = {
        point = point,
        starterName = starterName or "Quest giver",
        targetName = targetName,
        category = category,
      }
    else
      addReason(diagnostic, string.format("%s: ToDo Tracker rejected map %s at %.2f,%.2f%s",
        sourceLabel, tostring(mapID), x / 100, y / 100,
        ok and "" or " (" .. tostring(point) .. ")"))
    end
  end
  local function addStarterSpawns(points, starter, directNPC, diagnostic, sourceLabel,
    category, isNPC)
    if type(starter) ~= "table" then return end
    if directNPC then
      if playerFaction == "Alliance" and starter.friendlyToFaction == "H" then
        addReason(diagnostic, sourceLabel .. ": excluded by faction")
        return
      end
      if playerFaction == "Horde" and starter.friendlyToFaction == "A" then
        addReason(diagnostic, sourceLabel .. ": excluded by faction")
        return
      end
    end
    local spawns = starter.spawns
    if type(spawns) ~= "table" then
      addReason(diagnostic, sourceLabel .. ": starter record has no spawn table")
      return
    end
    local starterName = type(starter.name) == "string" and starter.name ~= ""
      and starter.name or "Quest giver"
    local targetName = isNPC and type(starter.name) == "string"
      and starter.name ~= "" and starter.name or nil
    local hadCoordinates = false
    for areaID, coordinates in pairs(spawns) do
      if type(coordinates) == "table" then
        for _, coordinate in pairs(coordinates) do
          if type(coordinate) == "table" and (coordinate[1] == -1 or coordinate[2] == -1) then
            hadCoordinates = true
            if type(zoneDB.GetDungeonLocation) == "function" then
              local ok, locations = pcall(zoneDB.GetDungeonLocation, zoneDB, tonumber(areaID))
              if ok and type(locations) == "table" then
                for _, location in ipairs(locations) do
                  if type(location) == "table" then
                    addWorldPoint(points, category, location[1], location[2], location[3], starterName,
                      diagnostic, sourceLabel, targetName)
                  end
                end
                if #locations == 0 then
                  addReason(diagnostic, string.format("%s: no dungeon locations for area %s",
                    sourceLabel, tostring(areaID)))
                end
              else
                addReason(diagnostic, string.format("%s: dungeon locations unavailable for area %s",
                  sourceLabel, tostring(areaID)))
              end
            else
              addReason(diagnostic, sourceLabel .. ": ZoneDB has no dungeon-location lookup")
            end
          elseif type(coordinate) == "table" then
            hadCoordinates = true
            addWorldPoint(points, category, areaID, coordinate[1], coordinate[2], starterName,
              diagnostic, sourceLabel, targetName)
          end
        end
      end
    end
    if not hadCoordinates then
      addReason(diagnostic, sourceLabel .. ": starter record has no coordinates")
    end
  end

  local function getRecord(method, id)
    if type(id) ~= "number" or id <= 0 then return nil, false end
    local ok, record = pcall(method, questieDB, id)
    return ok and type(record) == "table" and record or nil, not ok or type(record) ~= "table"
  end

  local function getQuest(id)
    local ok, record = pcall(questieDB.GetQuest, id)
    return ok and type(record) == "table" and record or nil, not ok or type(record) ~= "table"
  end

  local starterResolutionMs, proximitySearchMs, checkpointWaitMs = 0, 0, 0
  local candidatePointCount, distanceCheckCount, checkpointCount = 0, 0, 0
  local function checkpoint(index)
    if index % 24 ~= 0 then return end
    if type(progress) == "function" then
      progress()
    else
      local waitStartedAt = profiling and profileClock() or nil
      YieldRouteBuild("Finding nearby available quests...")
      if waitStartedAt then
        checkpointWaitMs = checkpointWaitMs + profileClock() - waitStartedAt
        checkpointCount = checkpointCount + 1
      end
    end
  end

  local stops, missingRecords = {}, 0
  for index, questID in ipairs(questIDs) do
    local questStartedAt = profiling and profileClock() or nil
    local quest, questMissing = getQuest(questID)
    local questLevel = quest and tonumber(quest.level)
    local diagnostic = includeDiagnostics and {
      questID = questID,
      sources = {},
      reasons = {},
    } or nil
    local function addSource(source)
      if diagnostic and #diagnostic.sources < 12 then
        diagnostic.sources[#diagnostic.sources + 1] = source
      end
    end
    if quest then
      local points, hadStarter, missingRecord = {}, false, false
      local starts = type(quest.Starts) == "table" and quest.Starts or {}
      if diagnostic then diagnostic.questTitle = quest.name end
      local function addNPC(id, direct, sourceType, category)
        hadStarter = true
        local sourceLabel = string.format("%s NPC #%s", sourceType, tostring(id))
        addSource(sourceLabel)
        local numericID = tonumber(id)
        if not Number(numericID) or numericID <= 0 then
          addReason(diagnostic, sourceLabel .. ": invalid NPC ID")
          return
        end
        local npc, failed = getRecord(questieDB.GetNPC, numericID)
        if failed then
          missingRecord = true
          addReason(diagnostic, sourceLabel .. ": QuestieDB record unavailable")
        end
        if npc then addStarterSpawns(points, npc, direct, diagnostic, sourceLabel, category, true) end
      end
      local function addObject(id, sourceType, category)
        hadStarter = true
        local sourceLabel = string.format("%s object #%s", sourceType, tostring(id))
        addSource(sourceLabel)
        local numericID = tonumber(id)
        if not Number(numericID) or numericID <= 0 then
          addReason(diagnostic, sourceLabel .. ": invalid object ID")
          return
        end
        local object, failed = getRecord(questieDB.GetObject, numericID)
        if failed then
          missingRecord = true
          addReason(diagnostic, sourceLabel .. ": QuestieDB record unavailable")
        end
        if object then addStarterSpawns(points, object, false, diagnostic, sourceLabel, category, false) end
      end

      for _, npcID in pairs(type(starts.NPC) == "table" and starts.NPC or {}) do
        addNPC(npcID, true, "direct", "npc")
      end
      for _, objectID in pairs(type(starts.GameObject) == "table" and starts.GameObject or {}) do
        addObject(objectID, "direct", "other")
      end
      for _, itemID in pairs(type(starts.Item) == "table" and starts.Item or {}) do
        hadStarter = true
        local itemSource = "starter item #" .. tostring(itemID)
        addSource(itemSource)
        local numericID = tonumber(itemID)
        if not Number(numericID) or numericID <= 0 then
          addReason(diagnostic, itemSource .. ": invalid item ID")
        else
          local item, failed = getRecord(questieDB.GetItem, numericID)
          if failed then
            missingRecord = true
            addReason(diagnostic, itemSource .. ": QuestieDB record unavailable")
          end
          if item then
            local hasDropSources = false
            for _, npcID in pairs(type(item.npcDrops) == "table" and item.npcDrops or {}) do
              hasDropSources = true
              addNPC(npcID, false, itemSource .. " drop", "mobDrops")
            end
            for _, objectID in pairs(type(item.objectDrops) == "table" and item.objectDrops or {}) do
              hasDropSources = true
              addObject(objectID, itemSource .. " drop", "other")
            end
            local hasVendorSources = false
            for _, itemSourceData in pairs(type(item.Sources) == "table" and item.Sources or {}) do
              if type(itemSourceData) == "table" and itemSourceData.Vendor == true then
                hasVendorSources = true
                addNPC(itemSourceData.Id, false, itemSource .. " vendor", "other")
              end
            end
            if not hasDropSources and not hasVendorSources then
              addReason(diagnostic, itemSource .. ": no NPC/object drop or faction-available vendor sources in QuestieDB")
            end
          end
        end
      end

      if missingRecord then missingRecords = missingRecords + 1 end
      if hadStarter then
        if #points > 0 then stats.located = stats.located + 1
        else stats.unlocated = stats.unlocated + 1 end
      else
        stats.withoutStarter = stats.withoutStarter + 1
        addReason(diagnostic, "Questie quest record has no NPC, object, or item starters")
      end

      if questStartedAt then
        starterResolutionMs = starterResolutionMs + profileClock() - questStartedAt
        questStartedAt = nil
      end
      local bestPoint, bestStarter, bestAnchor, bestDistanceSquared, bestTargetName
      local categoryBest, selectedFallback, selectedPointCount = {}, nil, 0
      local proximityStartedAt = profiling and profileClock() or nil
      local function considerAnchor(candidate, category, anchor, distanceSquared)
        if requiredMode or distanceSquared <= radiusSquared then
          local categoryEntry = categoryBest[category]
          if categoryEntry
            and (not categoryEntry.distanceSquared
              or distanceSquared < categoryEntry.distanceSquared) then
            categoryEntry.point = candidate
            categoryEntry.distanceSquared = distanceSquared
          end
          if categoryEnabled(category)
            and (not bestDistanceSquared or distanceSquared < bestDistanceSquared) then
            bestPoint, bestStarter, bestAnchor, bestDistanceSquared, bestTargetName =
              candidate.point, candidate.starterName, anchor.label, distanceSquared,
              candidate.targetName
          end
        end
      end
      for _, candidate in ipairs(points) do
        if profiling then candidatePointCount = candidatePointCount + 1 end
        local category = candidate.category
        if stats.categoryCounts[category] ~= nil then
          local categoryEntry = categoryBest[category]
          if not categoryEntry then
            categoryEntry = { fallback = candidate }
            categoryBest[category] = categoryEntry
          end
          if categoryEnabled(category) then
            selectedPointCount = selectedPointCount + 1
            if not selectedFallback then selectedFallback = candidate end
          end
        end
        if requiredMode then
          for _, anchor in ipairs(anchorsByMap[candidate.point.c] or noAnchors) do
            distanceCheckCount = distanceCheckCount + 1
            local ok, distanceSquared
            if distanceSquaredFunction then
              ok, distanceSquared = pcall(distanceSquaredFunction, candidate.point, anchor.point)
            else
              ok, distanceSquared = pcall(geometry.Distance, candidate.point, anchor.point)
              if ok and Number(distanceSquared) then
                distanceSquared = distanceSquared * distanceSquared
              end
            end
            if not ok then
              addReason(diagnostic, "ToDo Tracker distance calculation failed: " .. tostring(distanceSquared))
            elseif not Number(distanceSquared) or distanceSquared < 0 then
              addReason(diagnostic, "ToDo Tracker returned an invalid distance")
            else
              considerAnchor(candidate, category, anchor, distanceSquared)
            end
          end
        else
          local anchor, distanceSquared, checks = findNearestAnchor(
            candidate.point.c, candidate.point, radiusSquared, anchorQueryStack)
          distanceCheckCount = distanceCheckCount + checks
          if anchor then considerAnchor(candidate, category, anchor, distanceSquared) end
        end
      end
      if proximityStartedAt then
        proximitySearchMs = proximitySearchMs + profileClock() - proximityStartedAt
      end
      for category, categoryEntry in pairs(categoryBest) do
        if requiredMode and not categoryEntry.point then
          categoryEntry.point = categoryEntry.fallback
        end
        if categoryEntry.point then
          stats.categoryCounts[category] = stats.categoryCounts[category] + 1
        end
      end
      if requiredMode and not bestPoint and selectedFallback then
        bestPoint, bestStarter, bestTargetName =
          selectedFallback.point, selectedFallback.starterName, selectedFallback.targetName
      end

      if bestPoint then
        local questTitle = type(quest.name) == "string" and quest.name ~= ""
          and quest.name or ("Quest #" .. tostring(questID))
        local questDetails = { "Quest giver: " .. bestStarter }
        if not requiredMode then
          questDetails[#questDetails + 1] = string.format(
            "Within %.0f yd of %s", math.sqrt(bestDistanceSquared), bestAnchor)
        end
        stops[#stops + 1] = {
          kind = "availableQuest",
          questID = questID,
          questLevel = questLevel,
          questTitle = questTitle,
          objectiveText = "Pick up this quest",
          targetName = bestTargetName,
          points = { bestPoint },
          details = questDetails,
        }
      end

      if diagnostic then
        if not hadStarter then
          diagnostic.status = "NO_STARTER_RECORDS"
        elseif #points == 0 then
          diagnostic.status = missingRecord and "STARTER_RECORD_MISSING" or "NO_USABLE_COORDINATES"
        elseif selectedPointCount == 0 then
          diagnostic.status = "STARTER_CATEGORIES_FILTERED"
          addReason(diagnostic, "All starter categories with usable coordinates are disabled.")
        elseif bestPoint and missingRecord then
          diagnostic.status = "PARTIAL_STARTER_DATA"
        end
        if diagnostic.status then addDiagnostic(diagnostic) end
      end
    elseif questMissing then
      missingRecords = missingRecords + 1
      if diagnostic then
        addReason(diagnostic, "QuestieDB quest record unavailable")
        diagnostic.status = "QUEST_RECORD_MISSING"
        addDiagnostic(diagnostic)
      end
    end
    if questStartedAt then
      starterResolutionMs = starterResolutionMs + profileClock() - questStartedAt
    end
    checkpoint(index)
  end

  stats.proximityDistanceChecks = distanceCheckCount
  if profiling then
    local totalElapsed = profileClock() - totalProfileStartedAt
    local otherElapsed = totalElapsed - candidateListMs - starterResolutionMs
      - proximitySearchMs - checkpointWaitMs
    reportProfile("Starter lookups and coordinate conversion", starterResolutionMs,
      string.format("%d candidate quests", #questIDs))
    reportProfile("Anchor proximity checks", proximitySearchMs,
      string.format("%d starter points, %d distance calls, %d anchors",
        candidatePointCount, distanceCheckCount, #anchorPoints))
    reportProfile("Coroutine checkpoint waits", checkpointWaitMs,
      string.format("%d yields", checkpointCount))
    reportProfile("Other setup and loop overhead", otherElapsed, "remaining collector time")
  end

  stats.locationsChecked = true
  stats.routeable = #stops
  stats.missingRecords = missingRecords
  stats.diagnosticCount = stats.diagnostics and #stats.diagnostics or nil
  local warnings = {}
  if missingRecords > 0 then
    warnings[#warnings + 1] = string.format(
      "Questie could not load starter records for %d available quests.", missingRecords)
  end
  if passRunning then
    warnings[#warnings + 1] = "Questie is refreshing its available-quest list; this count may be incomplete."
  end
  if playerWarning then warnings[#warnings + 1] = playerWarning end
  return stops, stats, #warnings > 0 and table.concat(warnings, " ") or nil
end

local function CountStopsOfKind(stops, kind)
  local count = 0
  for _, stop in ipairs(stops or {}) do
    if stop.kind == kind then count = count + 1 end
  end
  return count
end

local function CountUnmappedSource(rows, source)
  local count = 0
  for _, row in ipairs(rows or {}) do
    if row.source == source then count = count + 1 end
  end
  return count
end

local function CountTaskSourceKind(stops, unmapped, sourceID)
  local taskKind = sourceTaskKinds[sourceID] or sourceID
  local mapped, unmappedCount = 0, 0
  for _, stop in ipairs(stops or {}) do
    if (stop.sourceKind or stop.kind) == taskKind then mapped = mapped + 1 end
  end
  for _, row in ipairs(unmapped or {}) do
    if row.sourceKind == taskKind then unmappedCount = unmappedCount + 1 end
  end
  return mapped + unmappedCount, mapped, unmappedCount
end

local function SkillPreviewDatabase()
  local preview = {}
  for key, value in pairs(db) do preview[key] = value end
  preview.taskFilters = {}
  for key, value in pairs(db.taskFilters) do preview.taskFilters[key] = value end
  preview.taskFilters.skillUpgrades = true
  preview.includeFutureSkillTargets = true
  for _, source in ipairs(sources) do
    if source.parent == "skillUpgrades" then preview.taskFilters[source.id] = true end
  end
  return preview
end

ToDo.SkillTaskCatalog = ToDo.SkillTaskCatalog or {}
ToDo.SkillTaskCatalog.GetCurrentTasks = function()
  if not db then return nil, "Task settings are not initialized." end
  local stops, missing, warning, unmapped =
    CollectSkillStops(ToDo.Ports.Get("wow"), function() end, SkillPreviewDatabase(),
      nil, true)
  if type(stops) ~= "table" then
    return nil, warning or "Skill task catalog is unavailable."
  end
  return stops, warning, missing, unmapped
end

local function EnumerateSourceTaskCounts(progress)
  local counts, warnings = {}, {}
  local details = {}
  local anchorStops, optionalSourceStops, anchorWarnings = {}, {}, {}
  local api = ToDo.Ports.Get("mapwise")
  local objectiveIDs, turnInIDs, questError, _, _, _, _, pvpUnclassified =
    SelectedQuestIDs(true, false)
  local pvpObjectiveIDs, pvpTurnInIDs, pvpQuestError = SelectedQuestIDs(true, true)
  if objectiveIDs and pvpObjectiveIDs then
    local questStops, _, collectError, questUnmapped =
      CollectQuestStops(api, objectiveIDs, turnInIDs, progress)
    if questStops then
      counts.turnIns = CountStopsOfKind(questStops, "turnin")
        + CountUnmappedSource(questUnmapped, "Quest turn-ins")
      counts.quests = CountStopsOfKind(questStops, "objective")
        + CountStopsOfKind(questStops, "dungeonEntry")
        + CountUnmappedSource(questUnmapped, "Quest objectives")
      for _, stop in ipairs(questStops) do
        ToDo.TaskFilters.AddStop(anchorStops, optionalSourceStops, stop,
          (stop.kind == "objective" or stop.kind == "dungeonEntry"
            or stop.futureTurnIn == true)
            and "quests" or "turnIns")
      end
    else
      warnings.quests = collectError
      if ToDo.TaskFilters.IsEnabled("quests") or ToDo.TaskFilters.IsEnabled("turnIns") then
        anchorWarnings[#anchorWarnings + 1] = collectError or "Selected quest tasks could not be used as proximity anchors."
      end
    end
    local pvpStops, _, pvpCollectError, pvpUnmapped =
      CollectQuestStops(api, pvpObjectiveIDs, pvpTurnInIDs, progress)
    if pvpStops then
      counts.pvpQuests = CountStopsOfKind(pvpStops, "turnin")
        + CountStopsOfKind(pvpStops, "objective")
        + CountStopsOfKind(pvpStops, "dungeonEntry")
        + CountUnmappedSource(pvpUnmapped, "Quest objectives")
        + CountUnmappedSource(pvpUnmapped, "Quest turn-ins")
      for _, stop in ipairs(pvpStops) do
        ToDo.TaskFilters.AddStop(anchorStops, optionalSourceStops, stop, "pvpQuests")
      end
      details.pvpQuests = {
        objectives = CountStopsOfKind(pvpStops, "objective")
          + CountUnmappedSource(pvpUnmapped, "Quest objectives"),
        dungeonEntries = CountStopsOfKind(pvpStops, "dungeonEntry"),
        turnIns = CountStopsOfKind(pvpStops, "turnin")
          + CountUnmappedSource(pvpUnmapped, "Quest turn-ins"),
      }
    else
      warnings.pvpQuests = pvpCollectError
      if ToDo.TaskFilters.IsEnabled("pvpQuests") then
        anchorWarnings[#anchorWarnings + 1] = pvpCollectError
          or "Selected PvP quest tasks could not be used as proximity anchors."
      end
    end
    if pvpUnclassified > 0 then
      local tagWarning = string.format(
        "QuestieDB could not classify PvP tags for %d quests.", pvpUnclassified)
      warnings.pvpQuests = warnings.pvpQuests
        and (warnings.pvpQuests .. " " .. tagWarning) or tagWarning
    end
  else
    warnings.quests = questError
    warnings.turnIns = questError
    warnings.pvpQuests = pvpQuestError or questError
    if ToDo.TaskFilters.IsEnabled("quests") or ToDo.TaskFilters.IsEnabled("turnIns")
      or ToDo.TaskFilters.IsEnabled("pvpQuests") then
      anchorWarnings[#anchorWarnings + 1] = questError or pvpQuestError
        or "Selected quest tasks could not be used as proximity anchors."
    end
  end

  local flightStops, _, flightWarning, _, flightDataAvailable, flightStatusDetails =
    CollectFlightPathStops(api, true, true)
  if flightDataAvailable then
    counts.flightPathsUndiscovered = flightStatusDetails.undiscovered
    counts.flightPaths = ToDo.TaskFilters.IsEnabled("flightPathsUndiscovered")
      and counts.flightPathsUndiscovered or 0
    details.flightPaths = flightStatusDetails
    if FlightPathsEnabled() then
      for _, stop in ipairs(flightStops) do
        local sourceID = FlightPathSourceID(stop)
        if sourceID then
          ToDo.TaskFilters.AddStop(anchorStops, optionalSourceStops, stop, sourceID)
        end
      end
    end
  elseif FlightPathsEnabled() then
    anchorWarnings[#anchorWarnings + 1] =
      flightWarning or "Selected flight-path tasks could not be used as proximity anchors."
  end
  if flightWarning then warnings.flightPaths = flightWarning end

  local skillStops, skillMissing, skillWarning, skillUnmapped =
    CollectSkillStops(api, progress, SkillPreviewDatabase())
  if skillStops and not (skillWarning and #skillStops == 0 and skillMissing == 0) then
    counts.skillUpgrades = #skillStops + skillMissing
    details.skillUpgrades = { routeable = #skillStops, unmapped = skillMissing }
    for _, source in ipairs(sources) do
      if source.parent == "skillUpgrades" then
        local count, routeable, unmappedCount =
          CountTaskSourceKind(skillStops, skillUnmapped, source.id)
        counts[source.id] = count
        details[source.id] = { routeable = routeable, unmapped = unmappedCount }
      end
    end
  end
  if skillWarning then warnings.skillUpgrades = skillWarning end

  local bookSources = ToDo.BookSources
  if type(bookSources) == "table" and type(bookSources.CollectStops) == "function" then
    local bookPickups, bookTurnIns, bookStats, bookWarning =
      bookSources.CollectStops(api, true, true, nil, false)
    if type(bookStats) == "table" then
      local pickupCount = #bookPickups
      local turnInCount = bookStats.turnInCount or #bookTurnIns
      details.bookPickups = {
        routeable = pickupCount,
        unmapped = bookStats.pickupUnmapped or 0,
      }
      details.bookTurnIns = {
        routeable = turnInCount,
        unmapped = bookStats.turnInUnmapped or 0,
      }
      details.books = {
        routeable = pickupCount + turnInCount,
        unmapped = (bookStats.pickupUnmapped or 0) + (bookStats.turnInUnmapped or 0),
        banked = bookStats.banked or 0,
        ambiguous = bookStats.ambiguous or 0,
      }
      if bookStats.dataAvailable ~= false then
        counts.bookPickups = pickupCount + (bookStats.pickupUnmapped or 0)
        counts.bookTurnIns = turnInCount + (bookStats.turnInUnmapped or 0)
        counts.books = counts.bookPickups + counts.bookTurnIns
      end
      if ToDo.TaskFilters.IsEnabled("books")
        and (db.taskFilters.bookPickups or db.taskFilters.bookTurnIns) then
        for _, stop in ipairs(bookPickups) do
          ToDo.TaskFilters.AddStop(anchorStops, optionalSourceStops, stop, "books")
        end
        for _, stop in ipairs(bookTurnIns) do
          ToDo.TaskFilters.AddStop(anchorStops, optionalSourceStops, stop, "books")
        end
        if bookWarning then anchorWarnings[#anchorWarnings + 1] = bookWarning end
      end
      if bookWarning then warnings.books = bookWarning end
    else
      warnings.books = bookWarning or "OneForAll returned invalid book source data."
      if ToDo.TaskFilters.IsEnabled("books") then
        anchorWarnings[#anchorWarnings + 1] = warnings.books
      end
    end
  else
    warnings.books = "ToDo Tracker's OneForAll book source is unavailable."
    if ToDo.TaskFilters.IsEnabled("books") then
      anchorWarnings[#anchorWarnings + 1] = warnings.books
    end
  end

  if ToDo.TaskFilters.IsEnabled("skillUpgrades") then
    local selectedSkillStops, _, selectedSkillWarning = CollectSkillStops(api, progress)
    if selectedSkillStops then
      for _, stop in ipairs(selectedSkillStops) do
        ToDo.TaskFilters.AddStop(anchorStops, optionalSourceStops, stop, "skillUpgrades")
      end
    elseif selectedSkillWarning then
      anchorWarnings[#anchorWarnings + 1] = selectedSkillWarning
    end
  end

  local availableStops, availableDetails, availableWarning =
    ToDo.AvailableQuest.CollectStops(api, anchorStops, progress,
      true,
      ToDo.AvailableQuest.diagnosticsRequested == true,
      ToDo.AvailableQuest.SelectedCategories())
  counts.availableQuests = #availableStops
  details.availableQuests = availableDetails
  local categoryCounts = availableDetails.categoryCounts or {}
  counts.availableQuestNPC = categoryCounts.npc or 0
  counts.availableQuestMobDrops = categoryCounts.mobDrops or 0
  counts.availableQuestOther = categoryCounts.other or 0
  details.availableQuestNPC = { routeable = counts.availableQuestNPC }
  details.availableQuestMobDrops = { routeable = counts.availableQuestMobDrops }
  details.availableQuestOther = { routeable = counts.availableQuestOther }
  if availableWarning then anchorWarnings[#anchorWarnings + 1] = availableWarning end
  if #anchorWarnings > 0 then warnings.availableQuests = table.concat(anchorWarnings, " ") end
  return counts, warnings, details
end

ToDo.AvailableQuest.FormatDiagnostics = function(details, warning)
  local function clean(value)
    return (tostring(value or "?"):gsub("[%c|]", " "))
  end
  local lines = {
    "ToDo Tracker - Available Quest Diagnostics",
  }
  if type(details) ~= "table" then
    lines[#lines + 1] = "No completed available-quest scan is available."
    if warning then lines[#lines + 1] = "Warning: " .. clean(warning) end
    return table.concat(lines, "\n")
  end

  lines[#lines + 1] = string.format("Mode: %s | candidates: %d | routeable: %d",
    clean(details.mode), details.candidateCount or 0, details.routeable or 0)
  lines[#lines + 1] = "Quest-level constraints are evaluated against each simulated path state."
  local categoryCounts = details.categoryCounts or {}
  lines[#lines + 1] = string.format(
    "Starter types (may overlap): NPC %d | mob drops %d | other %d",
    categoryCounts.npc or 0, categoryCounts.mobDrops or 0, categoryCounts.other or 0)
  lines[#lines + 1] = string.format("Task locations checked: %d",
    details.locationsChecked and details.candidateCount or 0)
  lines[#lines + 1] = string.format("With coordinates: %d | no usable coordinates: %d",
    details.located or 0, details.unlocated or 0)
  lines[#lines + 1] = string.format("No starter records: %d | record failures: %d",
    details.withoutStarter or 0, details.missingRecords or 0)
  if warning then lines[#lines + 1] = "Warning: " .. clean(warning) end
  if not details.diagnostics then
    lines[#lines + 1] = "Per-quest details were not requested for this scan."
    return table.concat(lines, "\n")
  end
  if not details.locationsChecked then
    lines[#lines + 1] = "Starter coordinate checks did not complete."
  elseif #details.diagnostics == 0 then
    lines[#lines + 1] = "No candidates with missing or unusable starter data were found."
  end
  for _, diagnostic in ipairs(details.diagnostics) do
    lines[#lines + 1] = string.format("Quest #%s | %s | %s",
      clean(diagnostic.questID), clean(diagnostic.status), clean(diagnostic.questTitle))
    for _, source in ipairs(diagnostic.sources or {}) do
      lines[#lines + 1] = "  Starter: " .. clean(source)
    end
    for _, reason in ipairs(diagnostic.reasons or {}) do
      lines[#lines + 1] = "  - " .. clean(reason)
    end
  end
  if (details.diagnosticsOmitted or 0) > 0 then
    lines[#lines + 1] = string.format(
      "... %d additional diagnostic entries omitted (limit: 200).", details.diagnosticsOmitted)
  end
  return table.concat(lines, "\n")
end

InvalidateSourceTaskCounts = function()
  sourceTaskCountsDirty = true
  sourceTaskCountGeneration = sourceTaskCountGeneration + 1
  sourceTaskCountRefreshRunning = false
  sourceTaskCounts = {}
  sourceTaskCountWarnings = {}
  sourceTaskCountDetails = {}
end

StartSourceTaskCountRefresh = function()
  local diagnosticsWindow = ToDo.AvailableQuest.diagnosticsWindow
  local windowOpen = (settingsFrame and settingsFrame:IsShown())
    or (diagnosticsWindow and diagnosticsWindow:IsShown())
  if not db or not windowOpen or (frame and frame.buildingRoute)
    or not sourceTaskCountsDirty or sourceTaskCountRefreshRunning then
    return
  end
  sourceTaskCountsDirty = false
  sourceTaskCountRefreshRunning = true
  sourceTaskCountGeneration = sourceTaskCountGeneration + 1
  local generation = sourceTaskCountGeneration
  local refreshStartedAt = ToDo.Ports.NowMilliseconds()
  RouteBuildLog("Task source counts", "Refresh started.")
  local worker = coroutine.create(function()
    return EnumerateSourceTaskCounts(function() coroutine.yield() end)
  end)

  local function resume()
    if generation ~= sourceTaskCountGeneration then return end
    local diagnosticsWindow = ToDo.AvailableQuest.diagnosticsWindow
    local windowVisible = (settingsFrame and settingsFrame:IsShown())
      or (diagnosticsWindow and diagnosticsWindow:IsShown())
    if not windowVisible then
      sourceTaskCountsDirty = true
      sourceTaskCountRefreshRunning = false
      ToDo.AvailableQuest.diagnosticsRequested = false
      RouteBuildLog("Task source counts", string.format(
        "Refresh abandoned after %.0f ms because its windows closed.",
        math.max(0, ToDo.Ports.NowMilliseconds() - refreshStartedAt)))
      return
    end
    if frame and frame.buildingRoute then
      sourceTaskCountsDirty = true
      sourceTaskCountRefreshRunning = false
      RouteBuildLog("Task source counts", string.format(
        "Refresh deferred after %.0f ms because a route build started.",
        math.max(0, ToDo.Ports.NowMilliseconds() - refreshStartedAt)))
      return
    end
    local ok, counts, warnings, details = coroutine.resume(worker)
    if not ok then
      sourceTaskCounts = {}
      sourceTaskCountWarnings = { all = "Could not enumerate task-source counts: " .. tostring(counts) }
      sourceTaskCountDetails = {}
      sourceTaskCountRefreshRunning = false
      RouteBuildLog("Task source counts", string.format(
        "Refresh failed after %.0f ms (%s).",
        math.max(0, ToDo.Ports.NowMilliseconds() - refreshStartedAt), tostring(counts)))
      if ToDo.AvailableQuest.diagnosticsRequested then
        ToDo.AvailableQuest.diagnosticsRequested = false
        ToDo.AvailableQuest.UpdateDiagnosticsWindow(
          "Available quest diagnostics failed: " .. tostring(counts))
      end
      FlightPathLog("source-count-refresh-failed", { error = tostring(counts) })
      RenderOpenWindows()
    elseif coroutine.status(worker) == "dead" then
      sourceTaskCounts = counts or {}
      sourceTaskCountWarnings = warnings or {}
      sourceTaskCountDetails = details or {}
      sourceTaskCountRefreshRunning = false
      local sourceCount = 0
      for _ in pairs(sourceTaskCounts) do sourceCount = sourceCount + 1 end
      RouteBuildLog("Task source counts", string.format(
        "Refresh finished in %.0f ms (%d sources).",
        math.max(0, ToDo.Ports.NowMilliseconds() - refreshStartedAt), sourceCount))
      if ToDo.AvailableQuest.diagnosticsRequested then
        ToDo.AvailableQuest.diagnosticsRequested = false
        ToDo.AvailableQuest.UpdateDiagnosticsWindow()
      end
      RenderOpenWindows()
    elseif not ToDo.Ports.After(0, resume) then
      resume()
    end
  end

  if not ToDo.Ports.After(0, resume) then
    resume()
  end
end

local UNREACHABLE_TRAVEL_TIME = 1000000000
local TWO_OPT_STOP_LIMIT = 160
local TWO_OPT_MAX_PASSES = 6

local function HasWorldPoint(point)
  return type(point) == "table" and Number(point.c) and Number(point.x) and Number(point.y)
end

local function BuildTravelTimeModel()
  local geometry = RouteGeometry
  if type(geometry) ~= "table" or type(geometry.Distance) ~= "function"
    or type(geometry.Movement) ~= "function" or type(geometry.WalkTime) ~= "function" then
    return nil, "ToDo Tracker's local travel-time functions are unavailable."
  end

  local catalog = ToDo.MasterDataCatalog
  local data, dataError
  if type(catalog) == "table" and type(catalog.GetMapWiseData) == "function" then
    data, dataError = catalog.GetMapWiseData(ToDo.Ports.Get("mapwise"))
  else
    dataError = "The cached MapWise route catalog is unavailable."
  end
  if type(data) ~= "table" then
    return nil, "Cached MapWise route data is unavailable: "
      .. tostring(dataError or "no data was returned")
  elseif type(data.nodes) ~= "table" then
    return nil, "Cached MapWise route data is missing its nodes table."
  end

  local movement = geometry.Movement()
  local hasMovementSpeed = false
  for _, option in ipairs(movement) do
    if type(option) == "table" and Number(option.speed) and option.speed > 0 then
      hasMovementSpeed = true
      break
    end
  end
  if not hasMovementSpeed then
    return nil, "ToDo Tracker returned no usable movement speeds for walking estimates."
  end

  local game = ToDo.Ports.Get("wow")
  if type(game) ~= "table" or type(game.UnitFactionGroup) ~= "function" then
    return nil, "The player faction is unavailable for filtering travel hubs."
  end
  local factionOK, playerFaction = pcall(game.UnitFactionGroup, "player")
  if not factionOK then
    return nil, "Could not read the player faction: " .. tostring(playerFaction)
  elseif playerFaction ~= "Alliance" and playerFaction ~= "Horde" then
    return nil, "The client did not return a valid player faction for travel estimates."
  end

  local faction = playerFaction == "Horde" and "H" or "A"
  local hubs, hubByKey, taxiByID, transitEdges = {}, {}, {}, {}
  local function AddHub(key, point)
    if not HasWorldPoint(point) then return nil end
    local existing = hubByKey[key]
    if existing then return existing end
    local index = #hubs + 1
    hubs[index] = point
    hubByKey[key] = index
    return index
  end
  local function AddTransitEdge(from, to, seconds, transit)
    if from and to and Number(seconds) and seconds >= 0 then
      transitEdges[#transitEdges + 1] = {
        from = from,
        to = to,
        seconds = seconds,
        transit = transit,
      }
    end
  end
  local function IsFactionAllowed(point)
    return type(point.f) ~= "string" or point.f:find(faction, 1, true) ~= nil
  end

  local flightPathProfile = FlightPathProfile()
  for id, point in pairs(data.nodes) do
    local knowledge = flightPathProfile.nodes[tostring(id)] or flightPathProfile.nodes[id]
    if point.z and IsFactionAllowed(point)
      and type(knowledge) == "table" and knowledge.status == "discovered" then
      taxiByID[id] = AddHub("taxi:" .. tostring(id), point)
    end
  end

  for fromID, destinations in pairs(data.flights or {}) do
    local from = taxiByID[fromID]
    if from then
      for toID, flight in pairs(destinations) do
        local to = taxiByID[toID]
        if to and type(flight) == "table" and Number(flight.s) then
          AddTransitEdge(from, to, flight.s + 10, {
            kind = "flight",
            wait = 10,
            ride = flight.s,
            fromTaxi = fromID,
            toTaxi = toID,
          })
        end
      end
    end
  end

  for shipIndex, ship in ipairs(data.ships or {}) do
    local stops = type(ship.stops) == "table" and ship.stops or {}
    local shipKey = tostring(ship.id or shipIndex)
    local stopIndexes = {}
    for stopIndex, rawPoint in ipairs(stops) do
      if IsFactionAllowed(rawPoint) then
        local point = rawPoint
        local approaches = data.boardingApproaches
        local binding = type(approaches) == "table" and approaches[ship.id]
          and approaches[ship.id][stopIndex]
        if type(binding) == "table" and binding.c == rawPoint.c
          and Number(binding.x) and Number(binding.y)
          and Number(binding.shipX) and Number(binding.shipY) then
          local shipPosition = { c = rawPoint.c, x = binding.shipX, y = binding.shipY }
          local recordedDistance = geometry.Distance(rawPoint, shipPosition)
          if Number(recordedDistance) and recordedDistance < 0.01 then
            point = {}
            for key, value in pairs(rawPoint) do point[key] = value end
            point.c, point.x, point.y = binding.c, binding.x, binding.y
          end
        end
        stopIndexes[stopIndex] = AddHub("ship:" .. shipKey .. ":" .. stopIndex, point)
      end
    end

    for startIndex = 1, #stops do
      if stopIndexes[startIndex] then
        local total = 0
        for step = 1, #stops - 1 do
          local currentIndex = (startIndex + step - 2) % #stops + 1
          local nextIndex = currentIndex % #stops + 1
          local from, to = stopIndexes[currentIndex], stopIndexes[nextIndex]
          local ride = ship.s and ship.s[currentIndex]
          local wait = step == 1 and ship.w or (ship.d and ship.d[currentIndex] or 60)
          if not from or not to or not Number(ride) or not Number(wait) then break end
          total = total + wait + ride
          local initialWait = Number(ship.w) and ship.w or 0
          AddTransitEdge(stopIndexes[startIndex], to, total, {
            kind = ship.k,
            wait = initialWait,
            ride = math.max(0, total - initialWait),
            onboard = step > 1,
          })
        end
      end
    end
  end

  if faction == "A" and type(data.tram) == "table" then
    local a = AddHub("tram:stormwind", data.tram.a)
    local b = AddHub("tram:ironforge", data.tram.b)
    local seconds = data.tram.s
    if not Number(seconds) and Number(data.tram.wait) and Number(data.tram.ride) then
      seconds = data.tram.wait + data.tram.ride
    end
    AddTransitEdge(a, b, seconds, { kind = "tram", wait = 0, ride = seconds })
    AddTransitEdge(b, a, seconds, { kind = "tram", wait = 0, ride = seconds })
  end

  local workSinceYield = 0
  local function CheckpointWork()
    workSinceYield = workSinceYield + 1
    if workSinceYield >= 100000 then
      workSinceYield = 0
      YieldRouteBuild("Calculating transport-aware travel-time estimates...")
    end
  end
  local walkCache = {}
  local function WalkTimeBetween(a, b)
    if not HasWorldPoint(a) or not HasWorldPoint(b) or a.c ~= b.c then return nil end
    local row = walkCache[a]
    if row and row[b] ~= nil then
      if row[b] == false then return nil end
      return row[b]
    end

    local seconds
    local distance = geometry.Distance(a, b)
    if Number(distance) and distance >= 0 then
      if distance < 0.01 then
        seconds = 0
      else
        local estimate = geometry.WalkTime(distance, movement)
        if Number(estimate) and estimate >= 0 then seconds = estimate end
      end
    end
    row = row or {}
    walkCache[a] = row
    row[b] = seconds or false
    local reverse = walkCache[b] or {}
    walkCache[b] = reverse
    reverse[a] = seconds or false
    CheckpointWork()
    return seconds
  end

  local hubMatrixStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
  local hubDistances, hubNext, hubTransit = {}, {}, {}
  for i, from in ipairs(hubs) do
    local row, nextRow, transitRow = {}, {}, {}
    hubDistances[i], hubNext[i], hubTransit[i] = row, nextRow, transitRow
    row[i] = 0
    nextRow[i] = i
    for j, to in ipairs(hubs) do
      if i ~= j then
        local seconds = WalkTimeBetween(from, to)
        if seconds then
          row[j] = seconds
          nextRow[j] = j
        end
      end
    end
  end
  for _, edge in ipairs(transitEdges) do
    local row = hubDistances[edge.from]
    if row and (not row[edge.to] or edge.seconds < row[edge.to]) then
      row[edge.to] = edge.seconds
      hubNext[edge.from][edge.to] = edge.to
      hubTransit[edge.from][edge.to] = edge
    end
  end

  for via = 1, #hubs do
    local viaRow = hubDistances[via]
    for from = 1, #hubs do
      local row = hubDistances[from]
      local toVia = row[via]
      if toVia then
        for to = 1, #hubs do
          local fromVia = viaRow[to]
          if fromVia then
            local estimate = toVia + fromVia
            if not row[to] or estimate < row[to] then
              row[to] = estimate
              hubNext[from][to] = hubNext[from][via]
            end
          end
          CheckpointWork()
        end
      end
    end
    if via % 16 == 0 then
      YieldRouteBuild(string.format("Calculating transport connections (%d/%d)...", via, #hubs))
    end
  end
  local hubMatrixMs = math.max(0,
    ToDo.RouteEventTraceState.NowMilliseconds() - hubMatrixStartedAt)
  RouteBuildLog("Hub-to-hub model", string.format(
    "Built the hub-to-hub cost matrix in %.1f ms (%d hubs, %d transit edges).",
    hubMatrixMs, #hubs, #transitEdges))

  local accessCache, profileCache, routeCostCache, routeCostCacheByWalkingOverride = {}, {}, {}, {}
  local function AccessCosts(point)
    local cached = accessCache[point]
    if cached then return cached end
    local access = {}
    for index, hub in ipairs(hubs) do
      access[index] = WalkTimeBetween(point, hub)
    end
    accessCache[point] = access
    return access
  end
  local function TravelProfile(point)
    local cached = profileCache[point]
    if cached then return cached end
    local access, profile = AccessCosts(point), {}
    for destination = 1, #hubs do
      local best
      for origin = 1, #hubs do
        local approach = access[origin]
        local between = hubDistances[origin][destination]
        if approach and between then
          local estimate = approach + between
          if not best or estimate < best then best = estimate end
        end
        CheckpointWork()
      end
      profile[destination] = best
    end
    profileCache[point] = profile
    return profile
  end
  local function TravelTime(a, b, walkingOverride)
    if a == b then return 0 end
    local activeRouteCostCache = routeCostCache
    if walkingOverride then
      activeRouteCostCache = routeCostCacheByWalkingOverride[walkingOverride]
      if not activeRouteCostCache then
        activeRouteCostCache = {}
        routeCostCacheByWalkingOverride[walkingOverride] = activeRouteCostCache
      end
    end
    local row = activeRouteCostCache[a]
    if row and row[b] ~= nil then return row[b] end

    local best = walkingOverride and walkingOverride(a, b) or WalkTimeBetween(a, b)
    if not Number(best) then best = WalkTimeBetween(a, b) end
    local profile, access = TravelProfile(a), AccessCosts(b)
    for hub = 1, #hubs do
      local toHub, fromHub = profile[hub], access[hub]
      if toHub and fromHub then
        local estimate = toHub + fromHub
        if not best or estimate < best then best = estimate end
      end
      CheckpointWork()
    end
    best = best or UNREACHABLE_TRAVEL_TIME
    row = row or {}
    activeRouteCostCache[a] = row
    row[b] = best
    return best
  end

  local function TravelPath(a, b)
    local legs = {}
    if not HasWorldPoint(a) or not HasWorldPoint(b) or a == b then return legs end

    local best = WalkTimeBetween(a, b)
    local firstHub, lastHub
    for fromIndex, fromHub in ipairs(hubs) do
      local approach = WalkTimeBetween(a, fromHub)
      if approach then
        for toIndex, toHub in ipairs(hubs) do
          local between = hubDistances[fromIndex][toIndex]
          local exit = WalkTimeBetween(toHub, b)
          if between and exit then
            local estimate = approach + between + exit
            if not best or estimate < best then
              best, firstHub, lastHub = estimate, fromIndex, toIndex
            end
          end
        end
      end
    end
    if not firstHub or not lastHub then return legs end

    local current = firstHub
    for _ = 1, #hubs do
      if current == lastHub then break end
      local nextRow = hubNext[current]
      local nextHub = nextRow and nextRow[lastHub]
      if not nextHub or nextHub == current then return {} end

      local transitRow = hubTransit[current]
      local transitEdge = transitRow and transitRow[nextHub]
      local transit = type(transitEdge) == "table" and transitEdge.transit
      if type(transit) == "table" then
        legs[#legs + 1] = {
          k = transit.kind,
          a = hubs[current],
          b = hubs[nextHub],
          s = transitEdge.seconds,
          wait = transit.wait,
          ride = transit.ride,
          onboard = transit.onboard,
          fromTaxi = transit.fromTaxi,
          toTaxi = transit.toTaxi,
        }
      end
      current = nextHub
    end
    if current ~= lastHub then return {} end
    return legs
  end

  return TravelTime, nil, WalkTimeBetween, TravelPath, hubMatrixMs
end

local function ClosestPoint(stop, current, travelTime, checkpoint)
  if stop.noLocation then return current, 0 end
  local best, bestTime
  for _, point in ipairs(stop.points) do
    if checkpoint then checkpoint("Choosing route task locations...") end
    local estimate = travelTime(current, point)
    if not bestTime or estimate < bestTime then
      best, bestTime = point, estimate
    end
  end
  return best, bestTime
end

local function ReverseStops(stops, first, last)
  while first < last do
    stops[first], stops[last] = stops[last], stops[first]
    first, last = first + 1, last - 1
  end
end

local function ImproveOrder(stops, start, travelTime, initialQuestLogCount,
    routeObjective, xpState, checkpoint)
  if routeObjective == ToDo.RouteObjective.XP_PER_TRAVEL_TIME then
    if #stops < 2 or #stops > TWO_OPT_STOP_LIMIT then return false end
  elseif #stops < 3 or #stops > TWO_OPT_STOP_LIMIT then
    return false
  end
  local improved = false
  local function EvaluateXPRoute(routeStops)
    local projection = ToDo.QuestXPProjection
    if type(projection) ~= "table" or type(projection.ProjectRoute) ~= "function"
      or type(projection.EstimateTaskSeconds) ~= "function" then
      return nil, nil, nil, "The quest XP projection module is unavailable."
    end
    local hasXPProjectionInput = false
    for _, stop in ipairs(routeStops) do
      if checkpoint then checkpoint("Scoring route order...") end
      if stop.kind == "turnin"
        or (stop.kind == "objective"
          and (stop.objectiveTaskType == "kill" or stop.objectiveTaskType == "collect")
          and type(stop.mobXPTargets) == "table" and #stop.mobXPTargets > 0) then
        hasXPProjectionInput = true
        break
      end
    end
    local totalXP = 0
    if hasXPProjectionInput then
      local finalState, byStop, projectionError
      totalXP, finalState, byStop, projectionError =
        projection.ProjectRoute(routeStops, xpState)
      if totalXP == nil then return nil, nil, nil, projectionError end
    end
    local travelSeconds, previous = 0, start
    for _, stop in ipairs(routeStops) do
      if checkpoint then checkpoint("Scoring route travel time...") end
      local leg = travelTime(previous, stop.point)
      if not Number(leg) or leg < 0 or leg >= UNREACHABLE_TRAVEL_TIME then
        return nil, nil, nil, "The route contains a leg without a valid travel-time estimate."
      end
      travelSeconds = travelSeconds + leg
      previous = stop.point
    end
    local taskSeconds = projection.EstimateTaskSeconds(routeStops)
    local estimatedSeconds = travelSeconds + taskSeconds
    return totalXP / math.max(1, estimatedSeconds), estimatedSeconds, totalXP
  end
  local function ReversalPreservesRequirements(first, last)
    local positions, proposed = {}, {}
    for index, stop in ipairs(stops) do
      if checkpoint then checkpoint("Checking route task dependencies...") end
      local position = index >= first and index <= last and first + last - index or index
      proposed[position] = stop
      if stop.routeKey then
        local previous = positions[stop.routeKey]
        if not previous or position < previous then positions[stop.routeKey] = position end
      end
    end
    local questLogCount = initialQuestLogCount
    for position, stop in ipairs(proposed) do
      if checkpoint then checkpoint("Checking route task dependencies...") end
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        local requiredPosition = positions[key]
        if not requiredPosition or requiredPosition >= position then return false end
      end
      if questLogCount ~= nil then
        if stop.kind == "availableQuest" then
          if questLogCount >= ToDo.ActionState.MAX_QUEST_LOG_SIZE then return false end
          questLogCount = questLogCount + 1
        elseif stop.kind == "turnin" then
          questLogCount = math.max(0, questLogCount - 1)
        end
      end
    end
    return true
  end
  if routeObjective == ToDo.RouteObjective.XP_PER_TRAVEL_TIME then
    for _ = 1, TWO_OPT_MAX_PASSES do
      local bestScore, bestTravelSeconds = EvaluateXPRoute(stops)
      local bestFirst, bestLast
      for first = 1, #stops - 1 do
        for last = first + 1, #stops do
          if checkpoint then checkpoint("Improving XP-per-time route order...") end
          if ReversalPreservesRequirements(first, last) then
            ReverseStops(stops, first, last)
            local score, travelSeconds = EvaluateXPRoute(stops)
            if score and (score > bestScore + 0.0001
              or (math.abs(score - bestScore) <= 0.0001
                and travelSeconds < bestTravelSeconds - 0.001)) then
              bestScore, bestTravelSeconds = score, travelSeconds
              bestFirst, bestLast = first, last
            end
            ReverseStops(stops, first, last)
          end
        end
      end
      if not bestFirst then break end
      ReverseStops(stops, bestFirst, bestLast)
      improved = true
    end
    return improved
  end
  for _ = 1, TWO_OPT_MAX_PASSES do
    local reverseDifference, prefixDifference = {}, { [0] = 0 }
    for edge = 1, #stops - 1 do
      if checkpoint then checkpoint("Improving route order...") end
      local from, to = stops[edge].point, stops[edge + 1].point
      reverseDifference[edge] = travelTime(to, from) - travelTime(from, to)
      prefixDifference[edge] = prefixDifference[edge - 1] + reverseDifference[edge]
    end
    local bestFirst, bestLast, bestSaving
    for first = 1, #stops - 1 do
      local before = first == 1 and start or stops[first - 1].point
      local oldEntry = travelTime(before, stops[first].point)
      for last = first + 1, #stops do
        if checkpoint then checkpoint("Improving route order...") end
        local after = last < #stops and stops[last + 1].point or nil
        local oldExit = after and travelTime(stops[last].point, after) or 0
        local newEntry = travelTime(before, stops[last].point)
        local newExit = after and travelTime(stops[first].point, after) or 0
        local reversedEdges = prefixDifference[last - 1] - prefixDifference[first - 1]
        local saving = oldEntry + oldExit - newEntry - newExit - reversedEdges
        if saving > 0.001 and ReversalPreservesRequirements(first, last)
          and (not bestSaving or saving > bestSaving) then
          bestFirst, bestLast, bestSaving = first, last, saving
        end
      end
    end
    if not bestFirst then break end
    ReverseStops(stops, bestFirst, bestLast)
    improved = true
  end
  return improved
end

local function SetStopPoint(stop, point)
  stop.point = point
  if point.questID then
    stop.questID = point.questID
    stop.questTitle = point.questTitle or stop.questTitle
  end
end

local function RefineStopPoints(stops, start, travelTime, checkpoint)
  local changed = false
  for index, stop in ipairs(stops) do
    local before = index == 1 and start or stops[index - 1].point
    local after = index < #stops and stops[index + 1].point or nil
    local bestPoint, bestTime
    for _, point in ipairs(stop.routeCandidates or stop.points) do
      if checkpoint then checkpoint("Selecting route task locations...") end
      local estimate = travelTime(before, point)
      if not stop.routeCandidates and after then
        estimate = estimate + travelTime(point, after)
      end
      if not bestTime or estimate < bestTime - 0.001 then
        bestPoint, bestTime = point, estimate
      end
    end
    if bestPoint and bestPoint ~= stop.point then
      SetStopPoint(stop, bestPoint)
      changed = true
    end
  end
  return changed
end

local function OrderStops(stops, current, planner, travelTimeOverride, walkingTimeOverride,
    skipProgress, skipHearthstone, initialQuestLogCount, routeObjective, initialXPState)
  routeObjective = routeObjective == nil and db and db.routeObjective or routeObjective
  local normalizedObjective = ToDo.RouteObjective.Normalize(routeObjective)
  if routeObjective ~= nil and normalizedObjective ~= routeObjective then
    return nil, false, nil, "The selected route objective is invalid."
  end
  routeObjective = normalizedObjective
  local hasTurnIn, hasMobXPObjective, hasNoLocationStops = false, false, false
  for _, stop in ipairs(stops) do
    if stop.noLocation then hasNoLocationStops = true end
    if stop.kind == "turnin" then
      hasTurnIn = true
    elseif stop.kind == "objective"
      and (stop.objectiveTaskType == "kill" or stop.objectiveTaskType == "collect")
      and type(stop.mobXPTargets) == "table" and #stop.mobXPTargets > 0 then
      hasMobXPObjective = true
    end
  end
  local hasXPProjectionInput = hasTurnIn or hasMobXPObjective
  local xpState, xpStateError = initialXPState, nil
  local xpProjection = ToDo.QuestXPProjection
  if hasXPProjectionInput and not xpState and type(xpProjection) == "table"
    and type(xpProjection.FromClient) == "function" then
    xpState, xpStateError = xpProjection.FromClient(ToDo.Ports.Get("wow"))
  end
  if routeObjective == ToDo.RouteObjective.XP_PER_TRAVEL_TIME
    and hasXPProjectionInput and not xpState then
    return nil, false, nil, xpStateError
      or "The current player XP state is unavailable for XP-per-estimated-time routing."
  end
  if xpState and type(xpProjection) == "table"
    and type(xpProjection.QuestieMultiplier) == "function" then
    for _, stop in ipairs(stops) do
      if stop.kind == "turnin" and Number(stop.questXPBase)
        and Number(stop.questXPLevel) then
        stop.questXPMultiplier = xpProjection.QuestieMultiplier(
          stop.questID, stop.questXPBase, stop.questXPLevel,
          xpState.level, xpState.maxLevel)
      end
    end
  end
  local timingEnabled = not skipProgress
  local timingStartedAt = timingEnabled and ToDo.RouteEventTraceState.NowMilliseconds()
  local canYieldOptimization = timingEnabled and coroutine.running() ~= nil
  local optimizerSliceStartedAt = canYieldOptimization
    and ToDo.Ports.NowMilliseconds() or 0
  local optimizerProgressMessage = string.format(
    "Optimizing route order and task locations (%d tasks)...", #stops)
  local function OptimizerCheckpoint()
    if not canYieldOptimization then return end
    local now = ToDo.Ports.NowMilliseconds()
    if now - optimizerSliceStartedAt < 5 then return end
    YieldRouteBuild(optimizerProgressMessage)
    optimizerSliceStartedAt = ToDo.Ports.NowMilliseconds()
  end
  local hubMatrixMs, travelTimeQueryMs, travelTimeQueryCount = nil, 0, 0
  local greedyMs, improveMs, routeCostMs, hearthstoneMs = 0, 0, 0, 0
  local greedyStartedAt
  local function LogOrderTiming()
    if not timingStartedAt then return end
    local totalMs = math.max(0,
      ToDo.RouteEventTraceState.NowMilliseconds() - timingStartedAt)
    local matrixMs = Number(hubMatrixMs) and hubMatrixMs or 0
    local otherMs = math.max(0,
      totalMs - matrixMs - greedyMs - improveMs - routeCostMs - hearthstoneMs)
    RouteBuildLog("Route ordering timing", string.format(
      "OrderStops for %d stops took %.1f ms: hub matrix %.1f ms; travel-time queries %.1f ms across %d calls (included in phase times); greedy %.1f ms; 2-opt/point refinement %.1f ms; route validation %.1f ms; Hearthstone analysis %.1f ms; setup/other %.1f ms.",
      #stops, totalMs, matrixMs, travelTimeQueryMs, travelTimeQueryCount,
      greedyMs, improveMs, routeCostMs, hearthstoneMs, otherMs))
  end

  local hasAvailableQuest = false
  for _, stop in ipairs(stops) do
    if stop.kind == "availableQuest" then
      hasAvailableQuest = true
      break
    end
  end
  local questLogCount, deferredQuestStops = initialQuestLogCount, {}
  if hasAvailableQuest then
    if questLogCount == nil then
      local readCount = ToDo.RouteEventPolicy
        and ToDo.RouteEventPolicy.ReadQuestLogEntryCount
      if type(readCount) ~= "function" then
        return nil, false, nil, "The quest-log capacity reader is unavailable."
      end
      local countError
      questLogCount, countError = readCount(ToDo.Ports.Get("wow"))
      if questLogCount == nil then
        return nil, false, nil, "Could not determine quest-log occupancy: "
          .. tostring(countError)
      end
    end
    if type(questLogCount) ~= "number" or questLogCount < 0
      or questLogCount ~= math.floor(questLogCount) then
      return nil, false, nil, "The current quest-log occupancy is invalid."
    end
  end
  local initialRouteQuestLogCount = questLogCount

  if not skipProgress then
    YieldRouteBuild("Building the transport-aware travel-time model...")
  end
  if not HasWorldPoint(current) then
    return nil, false, nil,
      "MapWise did not provide valid world coordinates for the current player position."
  end
  local travelTime, modelError, walkingTime, travelPath
  if travelTimeOverride ~= nil then
    if type(travelTimeOverride) ~= "function" then
      return nil, false, nil, "The supplied travel-time model is invalid."
    end
    travelTime = travelTimeOverride
    walkingTime = walkingTimeOverride
  else
    travelTime, modelError, walkingTime, travelPath, hubMatrixMs =
      BuildTravelTimeModel()
  end
  if not travelTime then
    return nil, false, nil,
      modelError or "MapWise could not build the transport-aware travel-time model."
  end
  if walkingTimeOverride then
    if type(walkingTimeOverride) ~= "function" then
      return nil, false, nil, "The supplied walking-time model is invalid."
    end
    local baselineTravelTime = travelTime
    travelTime = function(from, to)
      return baselineTravelTime(from, to, walkingTimeOverride)
    end
    walkingTime = walkingTimeOverride
  end
  if timingEnabled then
    local unmeasuredTravelTime = travelTime
    travelTime = function(from, to, override)
      local queryStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
      local estimate = unmeasuredTravelTime(from, to, override)
      travelTimeQueryMs = travelTimeQueryMs + math.max(0,
        ToDo.RouteEventTraceState.NowMilliseconds() - queryStartedAt)
      travelTimeQueryCount = travelTimeQueryCount + 1
      return estimate
    end
  end

  greedyStartedAt = timingEnabled and ToDo.RouteEventTraceState.NowMilliseconds()
  local origin = current
  local remaining, ordered, orderedRouteKeys = {}, {}, {}
  for _, stop in ipairs(stops) do remaining[#remaining + 1] = stop end
  while #remaining > 0 do
    local bestIndex, bestPoint, bestTime
    local capacityBlocked = false
    for index, stop in ipairs(remaining) do
      OptimizerCheckpoint("Ordering route stops...")
      local ready = true
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        OptimizerCheckpoint("Checking route task dependencies...")
        if not orderedRouteKeys[key] then ready = false; break end
      end
      if ready and stop.kind == "availableQuest"
        and questLogCount >= ToDo.ActionState.MAX_QUEST_LOG_SIZE then
        capacityBlocked = true
      elseif ready then
        local point, estimate = ClosestPoint(
          stop, current, travelTime, OptimizerCheckpoint)
        if not bestIndex or estimate < bestTime then
          bestIndex, bestPoint, bestTime = index, point, estimate
        end
      end
    end
    if not bestIndex then
      if capacityBlocked then
        local deferredQuestIDs, retained = {}, {}
        for _, stop in ipairs(remaining) do
          if stop.kind == "availableQuest"
            and questLogCount >= ToDo.ActionState.MAX_QUEST_LOG_SIZE then
            deferredQuestStops[#deferredQuestStops + 1] = stop
            local questID = tonumber(stop.questID)
            if questID then deferredQuestIDs[questID] = true end
          end
        end
        if next(deferredQuestIDs) then
          for _, stop in ipairs(remaining) do
            local deferredPickup = stop.kind == "availableQuest"
              and deferredQuestIDs[tonumber(stop.questID)]
            local deferredFutureStage = stop.futureQuestStage
              and deferredQuestIDs[tonumber(stop.plannedForAvailableQuestID)]
            if not deferredPickup and not deferredFutureStage then
              retained[#retained + 1] = stop
            end
          end
          remaining = retained
          if #remaining == 0 then break end
        else
          LogOrderTiming()
          return nil, false, nil, "The route contains tasks with unsatisfied ordering prerequisites."
        end
      else
        LogOrderTiming()
        return nil, false, nil, "The route contains tasks with unsatisfied ordering prerequisites."
      end
    end
    if not bestIndex then
      if #remaining == 0 then break end
    else
      local stop = table.remove(remaining, bestIndex)
      SetStopPoint(stop, bestPoint)
      ordered[#ordered + 1] = stop
      if stop.routeKey then orderedRouteKeys[stop.routeKey] = true end
      if questLogCount ~= nil then
        if stop.kind == "availableQuest" then
          questLogCount = questLogCount + 1
        elseif stop.kind == "turnin" then
          questLogCount = math.max(0, questLogCount - 1)
        end
      end
      current = bestPoint
    end
  end
  if timingEnabled then
    greedyMs = math.max(0,
      ToDo.RouteEventTraceState.NowMilliseconds() - greedyStartedAt)
  end

  local improveStartedAt = timingEnabled and ToDo.RouteEventTraceState.NowMilliseconds()
  local improved = false
  if routeObjective == ToDo.RouteObjective.XP_PER_TRAVEL_TIME then
    if hasXPProjectionInput then
      local totalXP, projectedState, byStop, projectionError =
        xpProjection.ProjectRoute(ordered, xpState)
      if totalXP == nil then
        LogOrderTiming()
        return nil, false, nil, projectionError
      end
    end
  end
  if not hasNoLocationStops then
    for _ = 1, 2 do
      improved = ImproveOrder(ordered, origin, travelTime, initialRouteQuestLogCount,
        routeObjective, xpState, OptimizerCheckpoint) or improved
      if not RefineStopPoints(
        ordered, origin, travelTime, OptimizerCheckpoint) then break end
    end
  end
  if timingEnabled then
    improveMs = math.max(0,
      ToDo.RouteEventTraceState.NowMilliseconds() - improveStartedAt)
  end
  local routeCostStartedAt = timingEnabled and ToDo.RouteEventTraceState.NowMilliseconds()
  local previous = origin
  local routeCost = 0
  for _, stop in ipairs(ordered) do
    OptimizerCheckpoint("Validating route travel times...")
    local estimatedSeconds = travelTime(previous, stop.point)
    if not Number(estimatedSeconds) or estimatedSeconds >= UNREACHABLE_TRAVEL_TIME then
      local fromName = type(previous.n) == "string" and previous.n
        or string.format("continent %s (%.0f, %.0f)",
          tostring(previous.c), previous.x, previous.y)
      local toName = type(stop.point.n) == "string" and stop.point.n
        or string.format("continent %s (%.0f, %.0f)",
          tostring(stop.point.c), stop.point.x, stop.point.y)
      if timingEnabled then
        routeCostMs = math.max(0,
          ToDo.RouteEventTraceState.NowMilliseconds() - routeCostStartedAt)
        LogOrderTiming()
      end
      return nil, false, nil, string.format(
        "The travel-time model found no walking or known-transit connection from %s to %s. Check discovered flight paths and MapWise transport data.",
        fromName, toName)
    end
    stop.estimatedTravelSeconds = estimatedSeconds
    routeCost = routeCost + estimatedSeconds
    previous = stop.point
  end
  ordered.routeObjective = routeObjective
  local estimatedTaskSeconds, approximateTaskCounts = 0, 0
  if type(xpProjection) == "table"
    and type(xpProjection.EstimateTaskSeconds) == "function" then
    estimatedTaskSeconds, approximateTaskCounts =
      xpProjection.EstimateTaskSeconds(ordered, true)
  end
  for _, stop in ipairs(ordered) do
    if Number(stop.estimatedTravelSeconds) and Number(stop.estimatedTaskSeconds) then
      stop.estimatedTotalSeconds =
        stop.estimatedTravelSeconds + stop.estimatedTaskSeconds
    end
  end
  ordered.estimatedTravelSeconds = routeCost
  ordered.estimatedTaskSeconds = estimatedTaskSeconds
  ordered.estimatedTotalSeconds = routeCost + estimatedTaskSeconds
  ordered.approximateTaskCounts = approximateTaskCounts
  if xpState and hasXPProjectionInput and type(xpProjection) == "table"
    and type(xpProjection.ProjectRoute) == "function" then
    local totalXP, finalXPState, xpByStop, projectionError =
      xpProjection.ProjectRoute(ordered, xpState)
    if totalXP == nil then
      if routeObjective == ToDo.RouteObjective.XP_PER_TRAVEL_TIME then
        if timingEnabled then
          routeCostMs = math.max(0,
            ToDo.RouteEventTraceState.NowMilliseconds() - routeCostStartedAt)
          LogOrderTiming()
        end
        return nil, false, nil, projectionError
      end
    else
      local projectedMobXP = 0
      for stop, projected in pairs(xpByStop or {}) do
        local detail
        if projected.kind == "mob" then
          detail = xpProjection.FormatMobXPDetail(projected)
          projectedMobXP = projectedMobXP + projected.reward
          local details = {}
          for _, existing in ipairs(stop.details or {}) do
            details[#details + 1] = existing
          end
          details[#details + 1] = detail
          stop.details = details
        else
          detail = xpProjection.FormatDetail(
            stop.questXPBase, stop.questXPLevel, projected.level,
            projected.reward, projected.levelAfter)
          stop.details = stop.finisherDetails
            and { stop.finisherDetails, detail } or { detail }
        end
        stop.projectedXP = projected.reward
        stop.projectedPlayerLevel = projected.level
        stop.projectedPlayerLevelAfter = projected.levelAfter
      end
      ordered.projectedQuestXP = totalXP - projectedMobXP
      ordered.projectedMobXP = projectedMobXP
      ordered.projectedRouteXP = totalXP
      ordered.projectedPlayerLevel = xpState.level
      ordered.projectedPlayerLevelAfter = finalXPState.level
      ordered.xpPerEstimatedHour = ordered.estimatedTotalSeconds > 0
        and totalXP * 3600 / ordered.estimatedTotalSeconds or 0
      ordered.routeObjective = routeObjective
    end
  end
  if timingEnabled then
    routeCostMs = math.max(0,
      ToDo.RouteEventTraceState.NowMilliseconds() - routeCostStartedAt)
  end

  if skipHearthstone then
    return ordered, improved, travelTime, nil, walkingTime, travelPath, deferredQuestStops
  end
  local hearthstoneStartedAt = timingEnabled and ToDo.RouteEventTraceState.NowMilliseconds()
  local game = ToDo.Ports.Get("wow")
  local bindPoint = db and db.hearthstoneDestination
  local hearthstoneReady, hearthstoneReason = false, nil
  if not HasWorldPoint(bindPoint) then
    hearthstoneReason = "bind destination not recorded; bind once to save its location"
  elseif type(game) ~= "table" or type(game.GetItemCount) ~= "function" then
    hearthstoneReason = "item inventory API is unavailable"
  else
    local countOK, count = pcall(game.GetItemCount, 6948)
    if not countOK then
      hearthstoneReason = "item inventory lookup failed: " .. tostring(count)
    elseif not Number(count) or count < 1 then
      hearthstoneReason = "Hearthstone is not in the player's bags"
    else
      local cooldownFunction = type(game.C_Item) == "table" and game.C_Item.GetItemCooldown
      if type(cooldownFunction) ~= "function" then cooldownFunction = game.GetItemCooldown end
      if type(cooldownFunction) ~= "function" then
        hearthstoneReason = "item cooldown API is unavailable"
      else
        local cooldownOK, start, duration, enabled = pcall(cooldownFunction, 6948)
        if not cooldownOK then
          hearthstoneReason = "item cooldown lookup failed: " .. tostring(start)
        else
          if type(start) == "table" then
            local cooldown = start
            start = cooldown.startTime or cooldown.start
            duration = cooldown.duration
            enabled = cooldown.isEnabled
            if enabled == nil then enabled = cooldown.enable end
          end
          if not Number(start) or not Number(duration) or enabled == nil then
            hearthstoneReason = "item cooldown API returned incomplete data"
          elseif enabled == 0 or enabled == false then
            hearthstoneReason = "Hearthstone is disabled"
          elseif duration > 0 then
            if type(game.GetTime) ~= "function" then
              hearthstoneReason = "game time API is unavailable for cooldown checks"
            else
              local timeOK, now = pcall(game.GetTime)
              if not timeOK or not Number(now) then
                hearthstoneReason = "game time lookup failed: " .. tostring(now)
              elseif start + duration > now then
                hearthstoneReason = "Hearthstone is on cooldown"
              else
                hearthstoneReady = true
              end
            end
          else
            hearthstoneReady = true
          end
        end
      end
    end
  end

  if hearthstoneReady and #ordered > 0 then
    local bestCost, bestPrefix
    local prefixCost = 0
    for prefixCount = 0, #ordered - 1 do
      if prefixCount > 0 then
        local before = prefixCount == 1 and origin or ordered[prefixCount - 1].point
        prefixCost = prefixCost + travelTime(before, ordered[prefixCount].point)
      end
      local nextIndex = prefixCount + 1
      local candidateCost = prefixCost + 10
        + travelTime(bindPoint, ordered[nextIndex].point)
      local routePoint = ordered[nextIndex].point
      for index = nextIndex + 1, #ordered do
        candidateCost = candidateCost + travelTime(routePoint, ordered[index].point)
        routePoint = ordered[index].point
      end
      if not bestCost or candidateCost < bestCost then
        bestCost, bestPrefix = candidateCost, prefixCount
      end
    end
    if bestCost and bestCost < routeCost then
      ordered[bestPrefix + 1].hearthstoneBefore = true
      local after = bestPrefix > 0 and tostring(ordered[bestPrefix].questTitle)
        or "the route start"
      RouteBuildLog("Hearthstone routing", string.format(
        "Included one use after %s to %s (estimated %d seconds saved).",
        after, tostring(bindPoint.n or "your bind location"),
        math.floor(routeCost - bestCost + 0.5)))
    else
      RouteBuildLog("Hearthstone routing",
        "Ready, but one use would not improve the estimated route.")
    end
  else
    RouteBuildLog("Hearthstone routing", "Skipped: " .. tostring(
      hearthstoneReason or "no route stops are available"))
  end
  ordered.hearthstoneAvailable = hearthstoneReady
  ordered.hearthstoneDestination = hearthstoneReady and bindPoint or nil
  if timingEnabled then
    hearthstoneMs = math.max(0,
      ToDo.RouteEventTraceState.NowMilliseconds() - hearthstoneStartedAt)
    LogOrderTiming()
  end
  return ordered, improved, travelTime, nil, walkingTime, travelPath
end

ToDo.RouteOrdering = ToDo.RouteOrdering or {}
ToDo.RouteOrdering.PartitionUnmappedRows = function(groups, routeStops)
  local routeKeys, afterRouteKey, visibleGroups = {}, {}, {}
  for _, step in ipairs(routeStops or {}) do
    if type(step.routeKey) == "string" then routeKeys[step.routeKey] = true end
  end
  for _, group in ipairs(groups or {}) do
    local visibleItems = {}
    for _, item in ipairs(group.items or {}) do
      local task = item.task
      local routeKey = type(task) == "table" and task.afterRouteKey
      if type(routeKey) == "string" and routeKeys[routeKey] then
        afterRouteKey[routeKey] = afterRouteKey[routeKey] or {}
        afterRouteKey[routeKey][#afterRouteKey[routeKey] + 1] = item
      else
        visibleItems[#visibleItems + 1] = item
      end
    end
    if #visibleItems > 0 then
      visibleGroups[#visibleGroups + 1] = {
        title = group.title,
        items = visibleItems,
      }
    end
  end
  return afterRouteKey, visibleGroups
end
ToDo.RouteOrdering.OrderStops = OrderStops
ToDo.RouteOrdering.PruneBlockedPrerequisiteStops = function(stops)
  local resolvedStops, resolvedKeys, availableKeys = {}, {}, {}
  for _, stop in ipairs(stops or {}) do
    if type(stop.routeKey) == "string" then availableKeys[stop.routeKey] = true end
  end

  local changed = true
  while changed do
    changed = false
    for _, stop in ipairs(stops or {}) do
      if not resolvedStops[stop] then
        local ready = true
        for _, key in ipairs(stop.requiredStopKeys or {}) do
          if not resolvedKeys[key] then ready = false; break end
        end
        if ready then
          resolvedStops[stop] = true
          if type(stop.routeKey) == "string" then resolvedKeys[stop.routeKey] = true end
          changed = true
        end
      end
    end
  end

  local retained, blocked = {}, {}
  for _, stop in ipairs(stops or {}) do
    if resolvedStops[stop] then
      retained[#retained + 1] = stop
    else
      local missingKeys, blockedKeys = {}, {}
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        if not resolvedKeys[key] then
          local target = availableKeys[key] and blockedKeys or missingKeys
          target[#target + 1] = key
        end
      end
      blocked[#blocked + 1] = {
        stop = stop,
        missingKeys = missingKeys,
        blockedKeys = blockedKeys,
      }
    end
  end
  return retained, blocked
end
ToDo.RouteOrdering.TaskEstimateDescription = function(step)
  if type(step) ~= "table" then return "Estimated time unavailable; XP estimate unavailable." end
  local timeDescription = "Estimated time unavailable"
  local travelSeconds = step.estimatedTravelSeconds
  local activitySeconds = step.estimatedTaskSeconds
  local totalSeconds = step.estimatedTotalSeconds
  if Number(travelSeconds) and travelSeconds >= 0
    and Number(activitySeconds) and activitySeconds >= 0
    and Number(totalSeconds) and totalSeconds >= 0 then
    timeDescription = string.format(
      "Estimated time: %.1f min total (%.1f min travel + %.1f min activity)",
      totalSeconds / 60, travelSeconds / 60, activitySeconds / 60)
  end
  local xpDescription = Number(step.projectedXP) and step.projectedXP >= 0
    and string.format("estimated XP: %d", math.floor(step.projectedXP + 0.5))
    or "XP estimate unavailable"
  return timeDescription .. "; " .. xpDescription .. "."
end
ToDo.RouteOrdering.ReorderAfterAction = function(stops, current, planner, delta,
    travelTimeOverride, walkingTimeOverride)
  if type(delta) ~= "table" or delta.status ~= "confirmed" then
    return nil, false, nil, "A confirmed action delta is required to reorder the route."
  end
  return OrderStops(stops, current, planner, travelTimeOverride,
    walkingTimeOverride, true, false)
end

local function StartBackgroundWalkRefinement(stops, origin, planner, baselineTravelTime,
    baselineWalkingTime, settings, generation)
  local refinement = ToDo.WalkRouteRefinement
  if type(refinement) ~= "table" or type(refinement.StartBackground) ~= "function"
    or type(refinement.NormalizeSettings) ~= "function" then
    local reason = "The background refinement module is unavailable."
    RouteBuildLog("Experimental MapWise walk refinement", "Skipped: " .. reason)
    return false, reason
  end

  settings = refinement.NormalizeSettings(settings)
  local reorderFailures, lastReorderError = 0, nil
  local routeUpdates, orderChanges = 0, 0
  local function updateRoute(walkingTimeModel, stats)
    if not routeBuildLifecycle:IsBuildCurrent(generation) then return false end
    local currentRoute = routeSteps
    if type(currentRoute) ~= "table" or #currentRoute < 2 then return true end

    local currentActiveIndex = activeStepIndex
    local pinnedCount = Number(currentActiveIndex)
      and math.floor(currentActiveIndex) or 1
    pinnedCount = math.max(1, math.min(#currentRoute, pinnedCount))
    local startPoint = currentRoute[pinnedCount] and currentRoute[pinnedCount].point
    if not HasWorldPoint(startPoint) then
      reorderFailures = reorderFailures + 1
      lastReorderError = "the active route step has no valid world coordinates"
      return false
    end

    local remaining, originalStops = {}, {}
    for index = pinnedCount + 1, #currentRoute do
      local stop = currentRoute[index]
      local copy = {}
      for key, value in pairs(stop) do copy[key] = value end
      copy.points = { stop.point }
      remaining[#remaining + 1] = copy
      originalStops[copy] = stop
    end
    if #remaining == 0 then return true end

    -- TravelTime caches by override identity, so each refined snapshot needs a fresh wrapper.
    local currentWalkingModel = function(from, to)
      return walkingTimeModel(from, to)
    end
    local projectedQuestLogCount
    local hasAvailableQuest = false
    for _, stop in ipairs(remaining) do
      if stop.kind == "availableQuest" then
        hasAvailableQuest = true
        break
      end
    end
    if hasAvailableQuest then
      local readQuestLogCount = ToDo.RouteEventPolicy
        and ToDo.RouteEventPolicy.ReadQuestLogEntryCount
      if type(readQuestLogCount) ~= "function" then
        reorderFailures = reorderFailures + 1
        lastReorderError = "the quest-log capacity reader is unavailable"
        return false
      end
      projectedQuestLogCount, lastReorderError =
        readQuestLogCount(ToDo.Ports.Get("wow"))
      if projectedQuestLogCount == nil then
        reorderFailures = reorderFailures + 1
        return false
      end
      for index = 1, pinnedCount do
        local stop = currentRoute[index]
        if stop.kind == "availableQuest" then
          projectedQuestLogCount = projectedQuestLogCount + 1
        elseif stop.kind == "turnin" then
          projectedQuestLogCount = math.max(0, projectedQuestLogCount - 1)
        end
      end
    end
    local ordered, _, refinedTravelTime, orderingError = OrderStops(
      remaining, startPoint, planner, baselineTravelTime, currentWalkingModel,
      true, true, projectedQuestLogCount)
    if not routeBuildLifecycle:IsBuildCurrent(generation)
      or activeStepIndex ~= currentActiveIndex
      or routeSteps ~= currentRoute then
      return false
    end
    if not ordered then
      reorderFailures = reorderFailures + 1
      lastReorderError = orderingError
      return false
    end

    local refinedRoute = {}
    for index = 1, pinnedCount do refinedRoute[index] = currentRoute[index] end
    for _, stop in ipairs(ordered) do
      refinedRoute[#refinedRoute + 1] = originalStops[stop]
    end
    local orderChanged = false
    for index, stop in ipairs(refinedRoute) do
      if currentRoute[index] ~= stop then
        orderChanged = true
        break
      end
    end

    routeSteps = refinedRoute
    routeTravelTime = refinedTravelTime
    ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
      routeSteps, routeTravelTime, db and db.hearthstoneDestination)
    routeUpdates = routeUpdates + 1
    if orderChanged then
      orderChanges = orderChanges + 1
      if not headless and frame then frame:Render() end
    end
    SetStatus(string.format(
      "MapWise processed %d/%d eligible edges (%d cached, %d estimates refined); route order %s.",
      stats.processedPairs, stats.candidates, stats.cacheHits, stats.refinedPairs,
      orderChanged and "updated" or "unchanged"))
    return true
  end

  local function report(completed, total, cacheHits, cacheResetReason)
    if routeBuildLifecycle:IsBuildCurrent(generation) then
      ToDo.RouteProgress.SetRefinement(completed, total)
      SetStatus(string.format(
        "Route is ready; MapWise is processing eligible edges (%d/%d, %d cached%s)...",
        completed, total, cacheHits or 0,
        cacheResetReason and ("; " .. cacheResetReason) or ""))
    end
  end

  local function finish(success, _, stats, failure)
    if not routeBuildLifecycle:IsBuildCurrent(generation) then return end
    ToDo.RouteProgress.ClearRefinement()
    if not success then
      RouteBuildLog("Experimental MapWise walk refinement",
        "Background worker failed: " .. tostring(failure))
      SetStatus("Route is ready, but background MapWise refinement failed. See the ToDo Tracker log.")
      return
    end

    if stats then
      local outcome = string.format(
        "Finished: %d/%d edge candidates processed; %d estimates refined, %d new queries, %d cached paths, %d failed queries, %d cached failures; %d incremental route passes (%d order changes).",
        stats.processedPairs, stats.candidates, stats.refinedPairs, stats.queries,
        stats.cacheHits, stats.failedQueries, stats.cachedFailures,
        routeUpdates, orderChanges)
      if stats.cacheResetReason then
        outcome = outcome .. " Cache reset: " .. tostring(stats.cacheResetReason) .. "."
      end
      if failure then outcome = outcome .. " " .. tostring(failure) end
      if reorderFailures > 0 then
        outcome = outcome .. string.format(
          " %d re-optimizations failed; last error: %s.",
          reorderFailures, tostring(lastReorderError))
      end
      RouteBuildLog("Experimental MapWise walk refinement", outcome)
      if stats.processedPairs > 0 then
        SetStatus(string.format(
          "MapWise processed %d/%d eligible edges (%d cached, %d estimates refined); %d route updates (%d order changes).",
          stats.processedPairs, stats.candidates, stats.cacheHits, stats.refinedPairs,
          routeUpdates, orderChanges))
      else
        SetStatus("Route is ready; MapWise did not refine any walking edges. See the ToDo Tracker log.")
      end
    else
      RouteBuildLog("Experimental MapWise walk refinement",
        "Background worker finished without refinement statistics.")
    end
  end

  local started, reason = refinement.StartBackground(
    stops, origin, baselineWalkingTime, settings, report, updateRoute, finish)
  if not started then
    ToDo.RouteProgress.ClearRefinement()
    RouteBuildLog("Experimental MapWise walk refinement",
      "Skipped: " .. tostring(reason))
    return false, reason
  end
  RouteBuildLog("Experimental MapWise walk refinement", string.format(
    "Started in background for %d stops (edge range %d-%d yd, cluster radius %d yd; processing all eligible edges).",
    #stops, settings.minDistance, settings.maxDistance,
    settings.clusterRadius))
  return true
end

local function CancelBackgroundWalkRefinement()
  local refinement = ToDo.WalkRouteRefinement
  if type(refinement) == "table" and type(refinement.CancelBackground) == "function" then
    refinement.CancelBackground()
  end
  ToDo.RouteProgress.ClearRefinement()
end

local function DurationText(seconds)
  if not Number(seconds) or seconds < 0 then return end
  local minutes, remaining = math.floor(seconds / 60), math.floor(seconds % 60)
  if minutes > 0 then return string.format("%dm %02ds", minutes, remaining) end
  return string.format("%ds", remaining)
end

local function IsAccessible(value)
  local api = ToDo.Ports.Get("mapwise")
  if type(api) ~= "table" or type(api.Accessible) ~= "function" then return true end
  local ok, accessible = pcall(api.Accessible, value)
  return ok and accessible == true
end

local function SameWaypoint(a, b)
  if type(a) ~= "table" or type(b) ~= "table"
    or not Number(a.map) or not Number(b.map) or a.map ~= b.map
    or not Number(a.x) or not Number(b.x) or not Number(a.y) or not Number(b.y) then
    return false
  end
  return math.abs(a.x - b.x) < 0.000001 and math.abs(a.y - b.y) < 0.000001
    and (a.z == nil or b.z == nil or Number(a.z) and Number(b.z) and math.abs(a.z - b.z) < 0.01)
end

local function MapWiseNumber(api, value)
  if type(api.Number) == "function" then
    local ok, number = pcall(api.Number, value)
    return ok and Number(number) and number or nil
  end
  return Number(value) and value or nil
end

local function MapWiseVectorXY(api, value)
  if not IsAccessible(value) then return end
  if type(api.VectorXY) == "function" then
    local ok, x, y = pcall(api.VectorXY, value)
    x, y = ok and MapWiseNumber(api, x), ok and MapWiseNumber(api, y)
    if x and y then return x, y end
  end

  if type(api.SafeTable) == "function" then
    local ok, safe = pcall(api.SafeTable, value)
    if not ok or safe ~= true then return end
  elseif type(value) ~= "table" then
    return
  end
  local ok, x, y = pcall(function() return value.x, value.y end)
  x, y = ok and MapWiseNumber(api, x), ok and MapWiseNumber(api, y)
  if x and y then return x, y end
end

local function NativeWaypointPosition()
  local api = ToDo.Ports.Get("mapwise")
  local game = ToDo.Ports.Get("wow")
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapAPI) ~= "table" or type(mapAPI.GetUserWaypoint) ~= "function"
    or type(api) ~= "table" or type(api.VectorXY) ~= "function" then
    return nil, false
  end
  local ok, native = pcall(mapAPI.GetUserWaypoint)
  if not ok then return nil, false end
  if native == nil then return nil, true end
  if not IsAccessible(native) then return nil, false end
  local fieldOK, mapID, position, z = pcall(function()
    return native.uiMapID, native.position, native.z
  end)
  mapID = fieldOK and MapWiseNumber(api, mapID)
  if not mapID or mapID <= 0 then return nil, false end
  local x, y = MapWiseVectorXY(api, position)
  if not x or not y then return nil, false end
  local hasZ = z ~= nil
  z = z ~= nil and MapWiseNumber(api, z) or nil
  if hasZ and not z then return nil, false end
  return { map = mapID, x = x, y = y, z = z }, true
end

local function CaptureWaypointState()
  local game = ToDo.Ports.Get("wow")
  local tracking = type(game) == "table" and game.C_SuperTrack
  if type(tracking) ~= "table"
    or type(tracking.IsSuperTrackingUserWaypoint) ~= "function"
    or type(tracking.IsSuperTrackingQuest) ~= "function"
    or type(tracking.GetSuperTrackedQuestID) ~= "function" then
    return nil, "The client cannot safely preserve its current map tracking state."
  end
  local previous, readable = NativeWaypointPosition()
  if not readable then return nil, "The current map waypoint could not be read safely." end
  local userOK, previousUser = pcall(tracking.IsSuperTrackingUserWaypoint)
  local questOK, previousQuest = pcall(tracking.IsSuperTrackingQuest)
  local questIDOK, previousQuestID = pcall(tracking.GetSuperTrackedQuestID)
  userOK = userOK and IsAccessible(previousUser)
  questOK = questOK and IsAccessible(previousQuest)
  questIDOK = questIDOK and (previousQuestID == nil or IsAccessible(previousQuestID))
  if not userOK or type(previousUser) ~= "boolean"
    or not questOK or type(previousQuest) ~= "boolean" or not questIDOK
    or previousUser and not previous
    or previousQuest and (not Number(previousQuestID) or previousQuestID <= 0) then
    return nil, "The client could not report its current map tracking state."
  end
  return {
    previous = previous,
    previousUser = previousUser,
    previousQuest = previousQuest,
    previousQuestID = previousQuestID,
  }
end

local function RestoreWaypointState(state)
  local game = ToDo.Ports.Get("wow")
  local mapAPI = type(game) == "table" and game.C_Map
  local tracking = type(game) == "table" and game.C_SuperTrack
  local questLog = type(game) == "table" and game.C_QuestLog
  local mapPoint = type(game) == "table" and game.UiMapPoint
  if state.previous then
    local created, point = pcall(mapPoint.CreateFromCoordinates,
      state.previous.map, state.previous.x, state.previous.y, state.previous.z)
    if not created or not point then return false, "Could not recreate the previous map waypoint." end
    local set = pcall(mapAPI.SetUserWaypoint, point)
    local restored, readable = NativeWaypointPosition()
    if not set or not readable or not SameWaypoint(restored, state.previous) then
      return false, "Could not restore the previous map waypoint."
    end
  else
    local cleared = pcall(mapAPI.ClearUserWaypoint)
    if not cleared then return false, "Could not clear the temporary map waypoint." end
  end

  if state.previousUser then
    local restored = pcall(tracking.SetSuperTrackedUserWaypoint, true)
    if not restored then return false, "Could not restore user-waypoint tracking." end
  elseif state.previousQuest then
    local active
    if type(questLog) == "table" and type(questLog.IsOnQuest) == "function" then
      local checked, result = pcall(questLog.IsOnQuest, state.previousQuestID)
      if checked then active = result end
    end
    if active ~= false then
      local restored = pcall(tracking.SetSuperTrackedQuestID, state.previousQuestID)
      if not restored then return false, "Could not restore quest tracking." end
    end
  else
    local restored = pcall(tracking.SetSuperTrackedUserWaypoint, false)
    if not restored then return false, "Could not restore map tracking." end
  end
  return true
end

local function PlaceImmediateWaypoint(point)
  local api = ToDo.Ports.Get("mapwise")
  local game = ToDo.Ports.Get("wow")
  local worldNavigation = type(api) == "table" and api.RouteWorldNavigation
  local mapAPI = type(game) == "table" and game.C_Map
  local tracking = type(game) == "table" and game.C_SuperTrack
  local mapPoint = type(game) == "table" and game.UiMapPoint
  if type(worldNavigation) ~= "table" or type(worldNavigation.Project) ~= "function"
    or type(mapAPI) ~= "table" or type(mapAPI.SetUserWaypoint) ~= "function"
    or type(tracking) ~= "table" or type(tracking.SetSuperTrackedUserWaypoint) ~= "function"
    or type(mapPoint) ~= "table" or type(mapPoint.CreateFromCoordinates) ~= "function" then
    return nil
  end
  if worldNavigation.session then
    return nil, "MapWise is still transferring its previous waypoint; the early pin was skipped."
  end

  local current, readable = NativeWaypointPosition()
  if not readable then return nil, "Could not read the current waypoint; the early pin was skipped." end
  local previousState = immediateWaypointHandoff
  if not (previousState and SameWaypoint(current, previousState.target)) then
    local errorMessage
    previousState, errorMessage = CaptureWaypointState()
    if not previousState then
      return nil, errorMessage .. " The early pin was skipped."
    end
  end

  local projectedOK, projected = pcall(worldNavigation.Project, worldNavigation, point)
  if not projectedOK or type(projected) ~= "table"
    or not Number(projected.map) or not Number(projected.x) or not Number(projected.y) then
    return nil, "MapWise could not project the destination for an early map pin."
  end
  local pointOK, nativePoint = pcall(mapPoint.CreateFromCoordinates,
    projected.map, projected.x, projected.y, projected.z)
  if not pointOK or not nativePoint then
    return nil, "The client could not create an early map pin."
  end
  local setOK, setError = pcall(mapAPI.SetUserWaypoint, nativePoint)
  local trackedOK = pcall(tracking.SetSuperTrackedUserWaypoint, true)
  local target, targetReadable = NativeWaypointPosition()
  local isTrackedOK, isTracked = pcall(tracking.IsSuperTrackingUserWaypoint)
  if not setOK or not trackedOK or not targetReadable
    or not SameWaypoint(target, projected) or not isTrackedOK or isTracked ~= true then
    local restored, restoreError = RestoreWaypointState(previousState)
    local message
    if not setOK then
      message = "The client rejected the early map pin: " .. tostring(setError)
    elseif not targetReadable or not SameWaypoint(target, projected) then
      message = "The client did not retain the early map pin."
    elseif not isTrackedOK or isTracked ~= true or not trackedOK then
      message = "The early map pin was placed but could not be tracked."
    else
      message = "The client could not verify the early map pin."
    end
    message = message .. " MapWise will try after calculating."
    if not restored then message = message .. " " .. restoreError end
    return nil, message
  end

  local state = {
    previous = previousState.previous,
    previousUser = previousState.previousUser,
    previousQuest = previousState.previousQuest,
    previousQuestID = previousState.previousQuestID,
    target = target,
  }
  immediateWaypointHandoff = state
  ToDo.LogDiagnostic("Route navigation", "Placed the temporary Blizzard waypoint.")
  return state
end

local function AdoptImmediateWaypoint(state, route)
  if not state or immediateWaypointHandoff ~= state then return true end
  local api = ToDo.Ports.Get("mapwise")
  local worldNavigation = type(api) == "table" and api.RouteWorldNavigation
  local navigation = type(api) == "table" and api.RouteNavigation
  local session = type(worldNavigation) == "table" and worldNavigation.session
  if type(session) ~= "table" or session.route ~= route
    or type(navigation) ~= "table" or navigation.route ~= route
    or not SameWaypoint(session.previous, state.target) then
    return false
  end
  -- Keep MapWise's later release from treating the temporary pin as the user's previous waypoint.
  session.previous = state.previous
  session.previousUser = state.previousUser
  session.previousQuest = state.previousQuest
  session.previousQuestID = state.previousQuestID
  immediateWaypointHandoff = nil
  return true
end

local function RestoreImmediateWaypoint()
  local state = immediateWaypointHandoff
  if not state then return true end
  local current, readable = NativeWaypointPosition()
  local game = ToDo.Ports.Get("wow")
  local tracking = type(game) == "table" and game.C_SuperTrack
  local trackedOK, tracked = false, nil
  if type(tracking) == "table" and type(tracking.IsSuperTrackingUserWaypoint) == "function" then
    trackedOK, tracked = pcall(tracking.IsSuperTrackingUserWaypoint)
  end
  if not readable or not trackedOK then
    return false, "Could not verify the ToDo Tracker waypoint before restoring it."
  end
  if not SameWaypoint(current, state.target) or tracked ~= true then
    immediateWaypointHandoff = nil
    local message = "The map waypoint changed outside ToDo Tracker; it was left unchanged."
    ToDo.LogDiagnostic("Route navigation", message)
    return true, message
  end
  local restored, message = RestoreWaypointState(state)
  if restored then
    immediateWaypointHandoff = nil
    ToDo.LogDiagnostic("Route navigation", "Restored the previous Blizzard waypoint and tracking state.")
  end
  return restored, message
end

local function TomTomMapPoint(point)
  if type(point) ~= "table" then return end
  local map, x, y = tonumber(point and point.zone), point and point.mx, point and point.my
  if map and Number(x) and Number(y) and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
    return map, x, y
  end
  local api = ToDo.Ports.Get("mapwise")
  local worldNavigation = type(api) == "table" and api.RouteWorldNavigation
  if type(worldNavigation) == "table" and type(worldNavigation.Project) == "function" then
    local projectedOK, projected = pcall(worldNavigation.Project, worldNavigation, point)
    if projectedOK and type(projected) == "table" and Number(projected.map)
      and Number(projected.x) and Number(projected.y) then
      return projected.map, projected.x, projected.y
    end
  end
end

local function RemoveTomTomWaypoint()
  if not tomTomWaypointUID then return true end
  if type(TomTom) ~= "table" or type(TomTom.RemoveWaypoint) ~= "function" then
    return false, "TomTom is unavailable; its current waypoint could not be removed."
  end
  local removed, message = pcall(TomTom.RemoveWaypoint, TomTom, tomTomWaypointUID)
  if not removed then return false, "TomTom could not remove its current waypoint: " .. tostring(message) end
  tomTomWaypointUID = nil
  ToDo.LogDiagnostic("Route navigation", "Removed ToDo Tracker's temporary TomTom waypoint.")
  return true
end

local function AddTomTomWaypoint(step)
  local removed, removeMessage = RemoveTomTomWaypoint()
  if not removed then return false, removeMessage end
  if type(TomTom) ~= "table" or type(TomTom.AddWaypoint) ~= "function" then
    return false, "TomTom is not loaded; its arrow could not be enabled."
  end
  local map, x, y = TomTomMapPoint(step.point)
  if not map then return false, "MapWise could not convert this task to TomTom map coordinates." end
  local title = "ToDo Tracker: " .. tostring(step.questTitle or "Task")
  if step.objectiveText then
    title = title .. " - " .. tostring(step.objectiveText)
  elseif step.kind == "turnin" then
    title = title .. " - turn in"
  end
  local added, uid = pcall(TomTom.AddWaypoint, TomTom, map, x, y, {
    title = title,
    persistent = false,
    crazy = true,
    from = "ToDoTracker",
  })
  if not added or not uid then
    return false, "TomTom could not add the route waypoint: " .. tostring(uid)
  end
  tomTomWaypointUID = uid
  ToDo.LogDiagnostic("Route navigation", "Added a temporary TomTom waypoint for the current route task.")
  return true
end

local function SetMapWiseNativeWaypoint(route, enabled)
  local api = ToDo.Ports.Get("mapwise")
  local navigation = type(api) == "table" and api.RouteNavigation
  local worldNavigation = type(api) == "table" and api.RouteWorldNavigation
  if type(navigation) ~= "table" or navigation.route ~= route
    or type(worldNavigation) ~= "table" or type(worldNavigation.StoreEnabled) ~= "function" then
    return false, "MapWise navigation has not adopted this route yet."
  end
  local stored, storeMessage = pcall(worldNavigation.StoreEnabled, worldNavigation, enabled == true)
  if not stored then
    return false, "MapWise could not update its waypoint setting: " .. tostring(storeMessage)
  end
  if enabled then
    if type(worldNavigation.Update) ~= "function" then
      return false, "MapWise waypoint navigation is unavailable."
    end
    local updated, updateMessage = pcall(worldNavigation.Update, worldNavigation)
    if not updated then
      return false, "MapWise could not enable waypoint navigation: " .. tostring(updateMessage)
    end
    if immediateWaypointHandoff then AdoptImmediateWaypoint(immediateWaypointHandoff, route) end
    ToDo.LogDiagnostic("Route navigation", "Enabled MapWise waypoint navigation for the active route.")
    return true
  end
  if type(worldNavigation.Release) == "function" then
    local released, result = pcall(worldNavigation.Release, worldNavigation)
    if not released or result == false then
      return false, "MapWise could not release its waypoint."
    end
  end
  local restored, restoreMessage = RestoreImmediateWaypoint()
  if not restored then return false, restoreMessage end
  ToDo.LogDiagnostic("Route navigation", "Released MapWise waypoint navigation for the active route.")
  return true, restoreMessage
end

local MAPWISE_WALK_ROUTE_INDEX = 4
ToDo.MapWiseNavigation = ToDo.MapWiseNavigation or {}
ToDo.MapWiseNavigation.SelectWalkingRoute = function(routeUI)
  if type(routeUI) ~= "table" or type(routeUI.ShowRoute) ~= "function" then
    return false, "MapWise cannot select the walking route."
  end
  routeUI:ShowRoute(MAPWISE_WALK_ROUTE_INDEX, true)
  if routeUI.selectedIndex ~= MAPWISE_WALK_ROUTE_INDEX or routeUI.userSelected ~= true then
    return false, "MapWise could not select the walking route."
  end
  return true
end

local function ScheduleMapWiseNativeWaypoint(generation, index, point, route, attempt)
  local function apply()
    if generation ~= mapWiseRouteGeneration or not frame or activeStepIndex ~= index
      or not mapwiseRouteOwned or mapwiseRouteGoal ~= point then return end
    local api = ToDo.Ports.Get("mapwise")
    local routeUI = type(api) == "table" and api.RouteUI
    if type(routeUI) ~= "table" or routeUI.goal ~= point or routeUI.activeRoute ~= route then return end
    local navigation = type(api) == "table" and api.RouteNavigation
    if type(navigation) == "table" and navigation.route == route then
      local enabled = db and db.routeDisplays and db.routeDisplays.blizzardWaypoint == true
      local applied, message = SetMapWiseNativeWaypoint(route, enabled)
      if applied then return end
      if attempt >= 50 then
        SetStatus(message)
        return
      end
    end
    if attempt >= 50 then
      SetStatus("MapWise calculated the route but did not activate its navigation waypoint.")
      return
    end
    ToDo.Ports.After(0.1, function()
      ScheduleMapWiseNativeWaypoint(generation, index, point, route, attempt + 1)
    end)
  end
  apply()
end

local function StartMapWiseRouteNavigation(index, point)
  mapWiseRouteGeneration = mapWiseRouteGeneration + 1
  local generation = mapWiseRouteGeneration

  local function poll(attempt)
    if generation ~= mapWiseRouteGeneration or not frame or activeStepIndex ~= index then return end
    local api = ToDo.Ports.Get("mapwise")
    local routeUI = type(api) == "table" and api.RouteUI
    if type(routeUI) ~= "table" or routeUI.goal ~= point then return end

    if type(routeUI.activeRoute) == "table" then
      local calculatedRoute = routeUI.activeRoute
      if mapwiseRouteOwned and mapwiseRouteGoal == point then
        mapwiseRouteActiveRoute = calculatedRoute
        ToDo.LogDiagnostic("Route navigation", string.format(
          "MapWise route calculation completed for step %d.", index))
        ScheduleMapWiseNativeWaypoint(generation, index, point, calculatedRoute, 0)
      end
      return
    end

    if routeUI.loading == false then
      local planner = type(api) == "table" and api.RoutePlanner
      local selected = type(planner) == "table" and planner.routes
        and planner.routes[routeUI.selectedIndex or 4]
      local reason = selected and selected.error or routeUI.fullStatus
        or "MapWise could not calculate this leg."
      RouteBuildLog("MapWise route display", "Route calculation failed: " .. tostring(reason))
      SetStatus("MapWise could not calculate the optional display route: " .. tostring(reason))
      return
    end

    if attempt >= 120 then
      RouteBuildLog("MapWise route display", "Route calculation timed out.")
      SetStatus("MapWise is still calculating the optional display route.")
      return
    end
    ToDo.Ports.After(0.5, function() poll(attempt + 1) end)
  end

  if not ToDo.Ports.After(0.25, function() poll(1) end) then
    RouteBuildLog("MapWise route display", "Timer unavailable; route calculation was not polled.")
    SetStatus("MapWise route details are unavailable on this client.")
  end
end

local function SameWorldPoint(a, b)
  return type(a) == "table" and type(b) == "table"
    and Number(a.c) and Number(b.c) and a.c == b.c
    and Number(a.x) and Number(b.x) and math.abs(a.x - b.x) < 0.001
    and Number(a.y) and Number(b.y) and math.abs(a.y - b.y) < 0.001
end

ToDo.RouteOrdering.GetTravelLegs = function(origin, destination)
  local routeOrdering = ToDo.RouteOrdering
  local travelPath = type(routeOrdering) == "table" and routeOrdering.TravelPath
  if type(travelPath) ~= "function" or not HasWorldPoint(origin)
    or not HasWorldPoint(destination) then
    return {}
  end

  local cache = routeOrdering.TravelLegCache
  if type(cache) ~= "table" or cache.travelPath ~= travelPath
    or type(cache.legsByPair) ~= "table" then
    cache = { travelPath = travelPath, legsByPair = {} }
    routeOrdering.TravelLegCache = cache
  end

  local pairKey = string.format("%.17g:%.17g:%.17g>%.17g:%.17g:%.17g",
    origin.c, origin.x, origin.y, destination.c, destination.x, destination.y)
  local cachedLegs = cache.legsByPair[pairKey]
  if cachedLegs then return cachedLegs end

  local legs = travelPath(origin, destination)
  if type(legs) ~= "table" then legs = {} end
  cache.legsByPair[pairKey] = legs
  return legs
end

ToDo.RouteOrdering.GetTravelLegsForStops = function(origin, stops, firstIndex, bindPoint)
  local legsByStep, legCount = {}, 0
  firstIndex = math.max(1, math.floor(tonumber(firstIndex) or 1))
  for index = firstIndex, #(stops or {}) do
    local step = stops[index]
    if type(step) == "table" then
      if step.hearthstoneBefore and HasWorldPoint(bindPoint) then
        origin = bindPoint
      end
      local stepLegs = {}
      for _, leg in ipairs(ToDo.RouteOrdering.GetTravelLegs(origin, step.point)) do
        if leg.k == "flight" or leg.k == "boat"
          or leg.k == "zeppelin" or leg.k == "tram" then
          stepLegs[#stepLegs + 1] = { leg = leg }
          legCount = legCount + 1
        end
      end
      legsByStep[index] = stepLegs
      if HasWorldPoint(step.point) then origin = step.point end
    end
  end
  return legsByStep, legCount
end

ToDo.RouteOrdering.BuildDisplaySteps = function(routeStops, travelLegsByStep,
  unmappedAfterRouteKey)
  local displaySteps = {}
  for index, step in ipairs(routeStops or {}) do
    if step.objectiveSatisfied ~= true then
      for _, travel in ipairs(travelLegsByStep[index] or {}) do
        displaySteps[#displaySteps + 1] = {
          type = "travel",
          stepIndex = index,
          leg = travel.leg or travel,
        }
      end
      displaySteps[#displaySteps + 1] = {
        type = "task",
        stepIndex = index,
        task = step,
      }
      for _, item in ipairs(unmappedAfterRouteKey and unmappedAfterRouteKey[step.routeKey] or {}) do
        displaySteps[#displaySteps + 1] = {
          type = "unmappedTask",
          stepIndex = index,
          item = item,
        }
      end
    end
  end
  return displaySteps
end

ToDo.RouteOrdering.BuildTaskEdges = function(stops, travelTime, bindPoint)
  local edges = {}
  for index = 2, #(stops or {}) do
    local step = stops[index]
    local from = stops[index - 1].point
    if step.hearthstoneBefore and HasWorldPoint(bindPoint) then
      from = bindPoint
    end
    local to = step.point
    local seconds = type(travelTime) == "function" and travelTime(from, to) or nil
    local distance
    if HasWorldPoint(from) and HasWorldPoint(to) and from.c == to.c
      and type(RouteGeometry) == "table" and type(RouteGeometry.Distance) == "function" then
      local measured, value = pcall(RouteGeometry.Distance, from, to)
      if measured and Number(value) and value >= 0 then distance = value end
    end
    edges[index] = {
      from = from,
      to = to,
      seconds = seconds,
      distance = distance,
      hearthstone = step.hearthstoneBefore == true and from == bindPoint,
      legs = ToDo.RouteOrdering.GetTravelLegs(from, to),
    }
  end
  return edges
end

local function ForgetOwnedMapWiseRoute()
  mapwiseRouteOwned = false
  mapwiseRouteGoal = nil
  mapwiseRouteActiveRoute = nil
end

local function StopOwnedMapWiseRoute()
  if not mapwiseRouteOwned then return true end
  local api = ToDo.Ports.Get("mapwise")
  local routeUI = type(api) == "table" and api.RouteUI
  if type(routeUI) ~= "table" or routeUI.goal ~= mapwiseRouteGoal then
    ForgetOwnedMapWiseRoute()
    ToDo.LogDiagnostic("Route navigation",
      "MapWise route ownership changed; left the current route untouched.")
    return true
  end

  local warnings = {}
  local navigation = type(api) == "table" and api.RouteNavigation
  local route = mapwiseRouteActiveRoute or routeUI.activeRoute
    or (type(navigation) == "table" and navigation.route)
  if route and type(navigation) == "table" and navigation.route == route
    and type(navigation.Stop) == "function" then
    local stopped, message = pcall(navigation.Stop, navigation)
    if not stopped then warnings[#warnings + 1] = "MapWise navigation could not be stopped: " .. tostring(message) end
  end
  local worldNavigation = type(api) == "table" and api.RouteWorldNavigation
  if route and type(worldNavigation) == "table" and worldNavigation.session
    and (worldNavigation.session.route == route
      or type(navigation) == "table" and navigation.route == worldNavigation.session.route)
    and type(worldNavigation.Release) == "function" then
    local released, result = pcall(worldNavigation.Release, worldNavigation)
    if not released or result == false then
      warnings[#warnings + 1] = "MapWise is still releasing its previous waypoint."
    end
  end
  local minimapRoute = type(api) == "table" and api.MinimapRoute
  if route and type(minimapRoute) == "table" and type(minimapRoute.Clear) == "function" then
    local cleared, message = pcall(minimapRoute.Clear, minimapRoute)
    if not cleared then warnings[#warnings + 1] = "MapWise minimap route could not be cleared: " .. tostring(message) end
  end
  if type(routeUI.Reset) == "function" then
    local reset, message = pcall(routeUI.Reset, routeUI)
    if not reset then warnings[#warnings + 1] = "MapWise route could not be cleared: " .. tostring(message) end
  else
    warnings[#warnings + 1] = "MapWise does not expose a route reset function."
  end
  ForgetOwnedMapWiseRoute()
  local warningMessage = table.concat(warnings, " ")
  ToDo.LogDiagnostic("Route navigation", warningMessage == ""
    and "Stopped and cleared ToDo Tracker's MapWise route."
    or "Attempted to stop ToDo Tracker's MapWise route: " .. warningMessage)
  return true, warningMessage
end

local function ClearToDoRouteDisplays()
  mapWiseRouteGeneration = mapWiseRouteGeneration + 1
  local warnings = {}
  local stopped, stopMessage = StopOwnedMapWiseRoute()
  if not stopped or stopMessage and stopMessage ~= "" then warnings[#warnings + 1] = stopMessage end
  local removed, removeMessage = RemoveTomTomWaypoint()
  if not removed then warnings[#warnings + 1] = removeMessage end
  local restored, restoreMessage = RestoreImmediateWaypoint()
  if not restored or restoreMessage and restoreMessage ~= "" then warnings[#warnings + 1] = restoreMessage end
  return #warnings == 0, table.concat(warnings, " ")
end

local function SetNoRouteStatus(message)
  message = tostring(message or "The route could not be built.")
  routeSteps = {}
  activeStepIndex = nil
  routeTravelTime = nil
  ToDo.RouteOrdering.TravelPath = nil
  ToDo.RouteOrdering.TravelLegCache = nil
  ToDo.RouteOrdering.TaskEdges = nil
  mapWiseRouteGeneration = mapWiseRouteGeneration + 1
  if ToDo._headlessRouteBuild then
    ToDo._headlessRouteBuildStatus = message
  else
    local _, displayWarning = ClearToDoRouteDisplays()
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    SetStatus(message)
  end
end

local function RouteToStep(index, navigationPoint, navigationTitle)
  if not Number(index) or index < 1 or index > #routeSteps or index ~= math.floor(index) then
    return false, "The selected task is no longer in the route."
  end
  local step = routeSteps[index]
  if not step then return false, "The selected task is no longer in the route." end
  if step.preQuestCollectible and step.precollectSatisfied then
    return false, "The required items are already in your bags."
  end
  if step.futureUntilAccepted then
    return false, "This task is available after the quest is accepted."
  end
  if step.futureTurnIn then
    return false, "This hand-in is unavailable until all quest objectives are complete."
  end
  if step.futureBookTurnIn then
    return false, "This hand-in is unavailable until you pick up the book."
  end
  if step.noLocation then
    local _, displayWarning = ClearToDoRouteDisplays()
    activeStepIndex = index
    local message = "No travel is required for this task."
    if displayWarning and displayWarning ~= "" then
      message = message .. " " .. displayWarning
    end
    if ToDo._headlessRouteBuild then ToDo._headlessRouteBuildStatus = message
    else SetStatus(message) end
    return true, message
  end
  local targetPoint = navigationPoint or step.point
  if not HasWorldPoint(targetPoint) then
    return false, "The selected navigation point has no valid MapWise world coordinates."
  end
  activeStepIndex = index
  local api = ToDo.Ports.Get("mapwise")
  local routeUI = type(api) == "table" and api.RouteUI
  mapWiseRouteGeneration = mapWiseRouteGeneration + 1
  local useMapWise = db and db.routeDisplays and db.routeDisplays.mapWiseRoute == true
  local sameMapWiseRoute = useMapWise and type(routeUI) == "table"
    and SameWorldPoint(routeUI.goal, targetPoint) and (routeUI.activeRoute or routeUI.loading)
  local stopMessage
  if mapwiseRouteOwned and (not useMapWise or not sameMapWiseRoute) then
    local _, warning = StopOwnedMapWiseRoute()
    stopMessage = warning
  end
  local existingWalkingRoute, existingWalkingRouteError
  if sameMapWiseRoute then
    targetPoint = routeUI.goal
    if not navigationPoint then step.point = routeUI.goal end
    existingWalkingRoute, existingWalkingRouteError =
      ToDo.MapWiseNavigation.SelectWalkingRoute(routeUI)
    if mapwiseRouteOwned then mapwiseRouteActiveRoute = nil end
  end

  local nativeEnabled = db and db.routeDisplays and db.routeDisplays.blizzardWaypoint == true
  local tomTomEnabled = db and db.routeDisplays and db.routeDisplays.tomTomArrow == true
  local nativeMessage
  local ownedRoute
  if mapwiseRouteOwned and type(routeUI) == "table" and routeUI.goal == mapwiseRouteGoal
    and type(routeUI.activeRoute) == "table" and routeUI.activeRoute.mode == "walk" then
    ownedRoute = routeUI.activeRoute
    mapwiseRouteActiveRoute = ownedRoute
  end
  if nativeEnabled then
    local worldNavigation = type(api) == "table" and api.RouteWorldNavigation
    if useMapWise and not sameMapWiseRoute and type(worldNavigation) == "table"
      and worldNavigation.session and type(worldNavigation.Release) == "function" then
      local released, result = pcall(worldNavigation.Release, worldNavigation)
      if not released or result == false then
        nativeMessage = "MapWise is still transferring its previous waypoint."
      end
    end
    local navigation = type(api) == "table" and api.RouteNavigation
    if ownedRoute and type(navigation) == "table" and navigation.route == ownedRoute then
      local applied, warning = SetMapWiseNativeWaypoint(ownedRoute, true)
      if not applied then nativeMessage = warning end
    elseif not (sameMapWiseRoute and mapwiseRouteOwned and mapwiseRouteActiveRoute) then
      local waypointState, warning = PlaceImmediateWaypoint(targetPoint)
      immediateWaypointHandoff = waypointState or immediateWaypointHandoff
      nativeMessage = nativeMessage or warning
      if not waypointState and not nativeMessage then
        nativeMessage = "The Blizzard waypoint could not be placed."
      end
    end
  else
    local navigation = type(api) == "table" and api.RouteNavigation
    if ownedRoute then
      if type(navigation) == "table" and navigation.route == ownedRoute then
        local applied, warning = SetMapWiseNativeWaypoint(ownedRoute, false)
        if not applied then nativeMessage = warning end
      else
        nativeMessage = "MapWise navigation has not adopted this route yet."
      end
    else
      local restored, warning = RestoreImmediateWaypoint()
      if not restored or warning then nativeMessage = warning end
    end
  end

  local tomTomMessage
  if tomTomEnabled then
    local navigationStep = step
    if navigationPoint then
      navigationStep = {
        point = targetPoint,
        questTitle = navigationTitle or "Flight master",
        objectiveText = "Board flight here",
      }
    end
    local added, warning = AddTomTomWaypoint(navigationStep)
    if not added then tomTomMessage = warning end
  else
    local removed, warning = RemoveTomTomWaypoint()
    if not removed then tomTomMessage = warning end
  end

  local mapWiseMessage
  if useMapWise then
    if type(routeUI) ~= "table" or type(routeUI.RouteTo) ~= "function" then
      mapWiseMessage = "MapWise route planning is unavailable."
    elseif sameMapWiseRoute then
      if existingWalkingRoute then
        if mapwiseRouteOwned and type(routeUI.activeRoute) == "table" then
          mapwiseRouteActiveRoute = routeUI.activeRoute
        end
        StartMapWiseRouteNavigation(index, targetPoint)
        mapWiseMessage = "Keeping the existing MapWise walking route."
      else
        mapWiseMessage = existingWalkingRouteError or "MapWise could not select the walking route."
      end
    else
      local modernUI = type(api) == "table" and api.ModernUI
      if type(modernUI) == "table" and type(modernUI.Activate) == "function" then
        modernUI:Activate("route")
      end
      if routeUI:RouteTo(targetPoint, true) then
        mapwiseRouteOwned = true
        mapwiseRouteGoal = routeUI.goal
        mapwiseRouteActiveRoute = nil
        local selectedWalkingRoute, selectionMessage =
          ToDo.MapWiseNavigation.SelectWalkingRoute(routeUI)
        if selectedWalkingRoute then
          StartMapWiseRouteNavigation(index, targetPoint)
          mapWiseMessage = string.format("MapWise is walking to step %d.", index)
        else
          mapWiseMessage = selectionMessage
        end
      else
        mapWiseMessage = "MapWise could not start routing to this objective."
      end
    end
  else
    mapWiseMessage = "MapWise route is off."
    if frame then frame:Render() end
  end

  if frame then frame:Render() end
  local messages = { mapWiseMessage }
  if nativeEnabled then
    messages[#messages + 1] = nativeMessage and ("Waypoint: " .. nativeMessage) or "Blizzard waypoint enabled."
  else
    messages[#messages + 1] = "Blizzard waypoint off."
  end
  if tomTomEnabled then
    messages[#messages + 1] = tomTomMessage and ("TomTom: " .. tomTomMessage) or "TomTom arrow enabled."
  else
    messages[#messages + 1] = "TomTom arrow off."
  end
  if stopMessage and stopMessage ~= "" then messages[#messages + 1] = stopMessage end
  ToDo.LogDiagnostic("Route navigation", string.format("Step %d navigation result: %s",
    index, table.concat(messages, " ")))
  return true, table.concat(messages, " ")
end

ToDo.RouteActionIntegration = ToDo.RouteActionIntegration or {}

function ToDo.RouteActionIntegration.DescribeRouteAction(result)
  local expected = type(result) == "table" and result.expected or {}
  local actual = type(result) == "table" and result.actual or {}
  local action = tostring(expected.type or "unknown action")
  local target = expected.questID and ("quest " .. tostring(expected.questID))
    or expected.flightPathID and ("flight path " .. tostring(expected.flightPathID))
    or "unknown target"
  if expected.type == "completeQuestObjective" then
    target = target .. ", objective " .. tostring(expected.objectiveID)
  end
  if result.status == "mismatch" then
    local detail = actual.status and ("; actual status " .. tostring(actual.status))
      or actual.current and string.format("; actual progress %s/%s",
        tostring(actual.current), tostring(actual.required or "?"))
      or actual.active ~= nil and ("; quest active " .. tostring(actual.active))
      or ""
    return string.format("Mismatch: expected %s for %s%s.", action, target, detail)
  end
  if result.status == "progress" then
    return string.format("Progress: %s for %s is %s/%s.",
      action, target, tostring(actual.current or actual.status or "?"),
      tostring(actual.required or "?"))
  end
  return string.format("Confirmed %s for %s.", action, target)
end

function ToDo.RouteActionIntegration.ReportUnplannedEventTask(
  trigger, eventName, taskIdentity, reason)
  local message = string.format(
    "WARNING: %s revealed unplanned task %s. Route order was preserved and no task was inserted. %s",
    tostring(eventName or trigger or "Gameplay event"),
    tostring(taskIdentity or "with unknown identity"),
    tostring(reason or "Investigate why this task was not present in the initial plan."))
  RouteBuildLog(trigger or eventName, message)
  ToDo.LogDiagnostic("Unplanned event task", message)
end

function ToDo.RouteActionIntegration.ReconcileAvailableQuestCoverage(event, actions)
  local projection = ToDo.AvailableQuest.projection
  if type(projection) ~= "table" or type(projection.provider) ~= "table"
    or type(projection.state) ~= "table"
    or type(projection.availability) ~= "table"
    or type(actions) ~= "table" or #actions == 0 then
    return false
  end

  local nextState = projection.state
  for _, action in ipairs(actions) do
    local shouldApply = true
    if action.type == "levelUp" then
      shouldApply = tonumber(action.level) and tonumber(action.level) > (tonumber(nextState.level) or 0)
    elseif action.type == "train" then
      local oldSkill = nextState.skills and nextState.skills[tonumber(action.skillID)]
      shouldApply = type(oldSkill) ~= "table"
        or tonumber(oldSkill.value) ~= tonumber(action.value)
        or tonumber(oldSkill.maxValue) ~= tonumber(action.maxValue)
    elseif action.type == "move" then
      local oldPosition = nextState.position
      local position = action.position
      shouldApply = type(oldPosition) ~= "table"
        or oldPosition.mapID ~= position.mapID
        or oldPosition.x ~= position.x
        or oldPosition.y ~= position.y
        or oldPosition.zone ~= position.zone
    end
    if shouldApply then
      local reduced, value = pcall(ToDo.ActionState.Reduce, nextState, action)
      if not reduced then
        RouteBuildLog(event, "Could not update projected availability after "
          .. tostring(action.type) .. ": " .. tostring(value))
        return false
      end
      nextState = value
    end
  end
  if nextState == projection.state then return false end

  local evaluated, nextAvailability = pcall(
    projection.provider.Evaluate, projection.provider, nextState)
  if not evaluated or type(nextAvailability) ~= "table" then
    RouteBuildLog(event, "Could not check planned quest coverage after the state change: "
      .. tostring(nextAvailability))
    return false
  end
  local unexpected = ToDo.RouteActionConfirmation.FindUnexpectedAvailableQuestIDs(
    projection.availability, nextAvailability, routeSteps)
  local unexpectedIDs = {}
  for questID in pairs(unexpected) do unexpectedIDs[#unexpectedIDs + 1] = questID end
  table.sort(unexpectedIDs)
  projection.state, projection.availability = nextState, nextAvailability
  for _, questID in ipairs(unexpectedIDs) do
    ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
      "available quest #" .. tostring(questID),
      "The quest became available after a player-state change and was not in the initial plan.")
  end
  return #unexpectedIDs > 0
end

function ToDo.RouteActionIntegration.CurrentSimulationPosition()
  local game = ToDo.Ports.Get("wow")
  local map = type(game) == "table" and game.C_Map
  if type(map) ~= "table" or type(map.GetBestMapForUnit) ~= "function"
    or type(map.GetPlayerMapPosition) ~= "function" then
    return nil, "The client player-map APIs are unavailable."
  end
  local mapOK, mapID = pcall(map.GetBestMapForUnit, "player")
  mapID = mapOK and tonumber(mapID)
  if not mapID or mapID <= 0 then
    return nil, "The client could not determine the player's map."
  end
  local positionOK, position = pcall(map.GetPlayerMapPosition, mapID, "player")
  if not positionOK or position == nil then
    return nil, "The client could not read the player's map position."
  end
  local x, y
  if type(position) == "table" and Number(position.x) and Number(position.y) then
    x, y = position.x, position.y
  else
    local xyOK
    xyOK, x, y = pcall(function() return position:GetXY() end)
    if not xyOK then x, y = nil, nil end
  end
  if not Number(x) or not Number(y) then
    return nil, "The client returned invalid player-map coordinates."
  end
  local zone
  if type(game.GetRealZoneText) == "function" then
    local zoneOK, value = pcall(game.GetRealZoneText)
    if zoneOK and type(value) == "string" and value ~= "" then zone = value end
  end
  return { mapID = mapID, x = x, y = y, zone = zone }
end

function ToDo.RouteActionIntegration.PrepareRouteSteps(stops)
  if type(stops) ~= "table" then return false end
  for _, stop in ipairs(stops) do
    local candidates = stop.routeCandidates or stop.points
    if not HasWorldPoint(stop.point) and type(candidates) == "table" then
      for _, point in ipairs(candidates) do
        if HasWorldPoint(point) then
          stop.point = point
          break
        end
      end
    end
    if not HasWorldPoint(stop.point) then return false end
  end
  return true
end

function ToDo.RouteActionIntegration.ReconcileBookPickup(itemID, trigger)
  local confirmation = ToDo.RouteActionConfirmation
  if type(confirmation) ~= "table"
    or type(confirmation.ApplyBookPickup) ~= "function" then
    return false
  end
  local updatedSteps, removedIndex, activatedCount, applied =
    confirmation.ApplyBookPickup(routeSteps, itemID)
  if not applied then return false end

  local oldActiveIndex = activeStepIndex
  local wasNavigating = oldActiveIndex ~= nil
  local removedStep = routeSteps[removedIndex]
  local removedTaskSeconds = removedStep and tonumber(removedStep.estimatedTaskSeconds) or 0
  routeSteps = updatedSteps
  routeSteps.estimatedTaskSeconds = math.max(0,
    (tonumber(routeSteps.estimatedTaskSeconds) or 0) - removedTaskSeconds)
  local unmappedHandInsActivated = 0
  for _, group in ipairs(unmappedGroups or {}) do
    for _, row in ipairs(group.items or {}) do
      local task = row.task
      if type(task) == "table" and task.kind == "bookTurnIn"
        and tonumber(task.bookItemID) == tonumber(itemID)
        and task.futureBookTurnIn == true then
        task.futureBookTurnIn = nil
        task.held = true
        task.objectiveText = "Turn in this book"
        unmappedHandInsActivated = unmappedHandInsActivated + 1
      end
    end
  end
  activeStepIndex = oldActiveIndex
  if activeStepIndex then
    if activeStepIndex > removedIndex then
      activeStepIndex = activeStepIndex - 1
    elseif activeStepIndex == removedIndex then
      activeStepIndex = math.min(removedIndex, #routeSteps)
    end
    if activeStepIndex < 1 or activeStepIndex > #routeSteps then
      activeStepIndex = nil
    end
  end

  ToDo.RouteOrdering.TravelLegCache = nil
  ToDo.RouteOrdering.TaskEdges = nil
  ToDo.RouteOrdering.TravelPath = nil
  local estimatedTravelSeconds, previousPoint
  if #routeSteps > 0 and type(routeTravelTime) == "function" then
    local playerOK, playerPoint = pcall(RouteGeometry.Player)
    if playerOK and HasWorldPoint(playerPoint) then
      previousPoint = playerPoint
      estimatedTravelSeconds = 0
      for _, step in ipairs(routeSteps) do
        local estimateOK, seconds = false, nil
        if HasWorldPoint(step.point) then
          estimateOK, seconds = pcall(routeTravelTime, previousPoint, step.point)
        end
        if not estimateOK or not Number(seconds) or seconds < 0
          or seconds >= UNREACHABLE_TRAVEL_TIME then
          estimatedTravelSeconds = nil
          break
        end
        step.estimatedTravelSeconds = seconds
        step.estimatedTotalSeconds = Number(step.estimatedTaskSeconds)
          and seconds + step.estimatedTaskSeconds or nil
        estimatedTravelSeconds = estimatedTravelSeconds + seconds
        previousPoint = step.point
      end
    end
  end
  if estimatedTravelSeconds ~= nil then
    routeSteps.estimatedTravelSeconds = estimatedTravelSeconds
    routeSteps.estimatedTotalSeconds =
      routeSteps.estimatedTravelSeconds + routeSteps.estimatedTaskSeconds
    if Number(routeSteps.projectedRouteXP) and routeSteps.estimatedTotalSeconds > 0 then
      routeSteps.xpPerEstimatedHour =
        routeSteps.projectedRouteXP * 3600 / routeSteps.estimatedTotalSeconds
    end
    ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
      routeSteps, routeTravelTime, db and db.hearthstoneDestination)
  else
    routeSteps.estimatedTravelSeconds = nil
    routeSteps.estimatedTotalSeconds = nil
    for _, step in ipairs(routeSteps) do
      step.estimatedTravelSeconds = nil
      step.estimatedTotalSeconds = nil
    end
  end

  local actionMessage = string.format(
    "Book pickup recorded; removed its pickup task and activated %d hand-in task%s (%d unmapped). Route order unchanged.",
    activatedCount, activatedCount == 1 and "" or "s", unmappedHandInsActivated)
  RouteBuildLog(trigger or "ITEM_PUSH", actionMessage)
  InvalidateSourceTaskCounts()
  if #routeSteps == 0 then
    activeStepIndex = nil
    routeTravelTime = nil
    local _, warning = ClearToDoRouteDisplays()
    SetStatus(warning and warning ~= "" and warning
      or "Book pickup recorded; no mapped route tasks remain.")
  elseif wasNavigating and activeStepIndex
    and oldActiveIndex >= removedIndex then
    local routed, message = RouteToStep(activeStepIndex)
    SetStatus(routed and actionMessage
      or (actionMessage .. " Navigation could not be updated: " .. tostring(message)))
  else
    SetStatus(actionMessage)
  end
  if frame then frame:Render() end
  RenderOpenWindows()
  return true
end

function ToDo.RouteActionIntegration.ApplyConfirmation(index, result, trigger)
  if type(result) ~= "table" then return false end
  RouteBuildLog(trigger, ToDo.RouteActionIntegration.DescribeRouteAction(result))
  if result.status == "mismatch" then return false end

  local step = routeSteps[index]
  if not step then return false end
  if result.status == "progress" then
    local previousActiveStep = routeSteps[activeStepIndex]
    local updatedSteps, nextIndex, applied =
      ToDo.RouteActionConfirmation.ApplyToRoute(routeSteps, index, result)
    if not applied then return false end
    routeSteps = updatedSteps
    if previousActiveStep then
      activeStepIndex = nil
      for routeIndex, candidate in ipairs(routeSteps) do
        if candidate == previousActiveStep
          or (type(previousActiveStep.routeKey) == "string"
            and candidate.routeKey == previousActiveStep.routeKey) then
          activeStepIndex = routeIndex
          break
        end
      end
      if not activeStepIndex then activeStepIndex = nextIndex end
    end
    if frame then frame:Render() end
    RenderOpenWindows()
    return true
  end

  local replacements = {}
  local unexpectedQuestIDs = {}
  local reconciliationWarnings = {}
  local projectedTurnInState, projectedTurnInAvailability
  local api = ToDo.Ports.Get("mapwise")
  local action = result.expected.type
  if action == "completeQuestObjective" then
    local quest = questLogStateTracker.snapshot
      and questLogStateTracker.snapshot[result.expected.questID]
    if type(quest) == "table" and quest.complete then
      result.actual.questComplete = true
      local stops, _, reason = CollectQuestStops(api, {},
        { result.expected.questID }, function() end)
      if type(stops) == "table" then
        replacements = stops
        if #stops == 0 then
          reconciliationWarnings[#reconciliationWarnings + 1] =
            "The completed quest's turn-in was not returned by the source collector."
        end
      else
        reconciliationWarnings[#reconciliationWarnings + 1] =
          "Could not resolve the completed quest's turn-in: "
            .. tostring(reason or "quest source data is unavailable.")
      end
    end
  elseif action == "acceptQuest" then
    local stops, _, reason = CollectQuestStops(api,
      { result.expected.questID }, {}, function() end)
    if type(stops) == "table" then
      replacements = stops
    else
      reconciliationWarnings[#reconciliationWarnings + 1] =
        "Could not resolve the accepted quest's objectives: "
          .. tostring(reason or "quest objective data is unavailable.")
    end
  elseif action == "turnInQuest"
    and ToDo.TaskFilters.IsEnabled("availableQuests")
    and ToDo.TaskFilters.HasAvailableQuestCategories() then
    local projection = ToDo.AvailableQuest.projection
    if type(projection.provider) ~= "table"
      or type(projection.state) ~= "table"
      or type(projection.availability) ~= "table" then
      reconciliationWarnings[#reconciliationWarnings + 1] =
        "Could not inspect follow-up quest availability because the projected state is unavailable."
    else
      local reducedOK, nextState = pcall(ToDo.ActionState.Reduce,
        projection.state, {
          type = "turnInQuest",
          questID = result.expected.questID,
        })
      if not reducedOK then
        reconciliationWarnings[#reconciliationWarnings + 1] =
          "Could not simulate the confirmed quest hand-in: " .. tostring(nextState)
      else
        local evaluated, nextAvailability = pcall(
          projection.provider.Evaluate,
          projection.provider, nextState)
        if not evaluated or type(nextAvailability) ~= "table" then
          reconciliationWarnings[#reconciliationWarnings + 1] =
            "Could not project Questie availability after the hand-in: "
              .. tostring(nextAvailability)
        else
          projectedTurnInState, projectedTurnInAvailability = nextState, nextAvailability
          local newlyAvailable =
            ToDo.RouteActionConfirmation.FindUnexpectedAvailableQuestIDs(
              projection.availability, nextAvailability, routeSteps)
          for questID in pairs(newlyAvailable) do
            unexpectedQuestIDs[#unexpectedQuestIDs + 1] = questID
          end
          table.sort(unexpectedQuestIDs)
        end
      end
    end
  end

  if not ToDo.RouteActionIntegration.PrepareRouteSteps(replacements) then
    reconciliationWarnings[#reconciliationWarnings + 1] =
      "Updated source data lacked valid coordinates; the existing planned task was retained."
    replacements = {}
  end

  local wasNavigating = activeStepIndex ~= nil
  local previousActiveStep = routeSteps[activeStepIndex]
  local updatedSteps, nextRouteIndex, applied, actionState =
    ToDo.RouteActionConfirmation.ApplyToRoute(routeSteps, index, result, replacements)
  if not applied then return false end
  routeSteps = updatedSteps
  local projection = ToDo.AvailableQuest.projection
  if action == "turnInQuest" and projectedTurnInState then
    projection.state = projectedTurnInState
    projection.availability = projectedTurnInAvailability
  elseif projection.provider and projection.state
    and (action == "acceptQuest" or action == "completeQuestObjective") then
    local simulationAction = {
      type = action,
      questID = result.expected.questID,
      objectiveID = result.expected.objectiveID,
      required = result.expected.required,
    }
    local reducedOK, nextState = pcall(ToDo.ActionState.Reduce,
      projection.state, simulationAction)
    if reducedOK then
      projection.state = nextState
    else
      projection.provider = nil
      projection.state = nil
      projection.availability = nil
      RouteBuildLog(trigger, "Projected availability state was discarded: "
        .. tostring(nextState))
    end
  end
  ToDo.RouteOrdering.TravelLegCache = nil
  ToDo.RouteOrdering.TaskEdges = nil
  if #routeSteps == 0 then
    activeStepIndex = nil
    routeTravelTime = nil
    ToDo.RouteOrdering.TravelPath = nil
    local _, warning = ClearToDoRouteDisplays()
    SetStatus(warning and warning ~= "" and warning
      or "All route tasks are complete.")
  else
    if action == "acceptQuest" and actionState ~= true then
      ToDo.RouteActionIntegration.ReportUnplannedEventTask(trigger, trigger,
        "quest #" .. tostring(result.expected.questID),
        "The accepted quest's future objectives or hand-in were not fully represented in the route.")
    elseif action ~= "acceptQuest" and actionState == true then
      ToDo.RouteActionIntegration.ReportUnplannedEventTask(trigger, trigger,
        "quest #" .. tostring(result.expected.questID),
        "The event produced a replacement task that did not match a task in the initial plan.")
    end
    for _, warning in ipairs(reconciliationWarnings) do
      RouteBuildLog(trigger, warning .. " Route order was preserved.")
      ToDo.LogDiagnostic("Route event reconciliation", warning
        .. " Existing route order was preserved.")
    end
    for _, questID in ipairs(unexpectedQuestIDs) do
      ToDo.RouteActionIntegration.ReportUnplannedEventTask(trigger, trigger,
        "available quest #" .. tostring(questID),
        "The quest became available after the initial plan and was not already represented.")
    end

    activeStepIndex = nil
    if wasNavigating then
      if previousActiveStep then
        for routeIndex, candidate in ipairs(routeSteps) do
          if candidate == previousActiveStep
            or (type(previousActiveStep.routeKey) == "string"
              and candidate.routeKey == previousActiveStep.routeKey) then
            activeStepIndex = routeIndex
            break
          end
        end
      end
      if not activeStepIndex then
        activeStepIndex = math.min(nextRouteIndex or index, #routeSteps)
      end
      while activeStepIndex <= #routeSteps
        and routeSteps[activeStepIndex].objectiveSatisfied == true do
        activeStepIndex = activeStepIndex + 1
      end
      if activeStepIndex > #routeSteps then activeStepIndex = nil end
    end
    ToDo.RouteOrdering.TravelPath = nil
    ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
      routeSteps, routeTravelTime, db and db.hearthstoneDestination)
    if activeStepIndex then
      local routed, message = RouteToStep(activeStepIndex)
      SetStatus(routed and ("Route advanced. "
        .. ToDo.RouteActionIntegration.DescribeRouteAction(result))
        or ("Route advanced, but navigation could not be updated: " .. tostring(message)))
    else
      SetStatus("Route advanced. " .. ToDo.RouteActionIntegration.DescribeRouteAction(result))
    end
  end
  if frame then frame:Render() end
  RenderOpenWindows()
  InvalidateSourceTaskCounts()
  return true, false
end

function ToDo.RouteActionIntegration.ReconcileQuest(event, questID, diff)
  local confirmation = ToDo.RouteActionConfirmation
  local objectiveTasks, unmappedTaskRows = {}, {}
  local plannedObjectives, plannedAccepts, plannedTurnIns = {}, {}, {}
  local function recordPlannedTask(task)
    if type(task) ~= "table" then return end
    local taskQuestID = tonumber(task.questID)
    local objectiveID = tonumber(task.questObjectiveIndex)
    if task.kind == "objective" and taskQuestID and objectiveID then
      plannedObjectives[taskQuestID] = plannedObjectives[taskQuestID] or {}
      plannedObjectives[taskQuestID][objectiveID] = true
    elseif task.kind == "availableQuest" and taskQuestID then
      plannedAccepts[taskQuestID] = true
    elseif task.kind == "turnin" and taskQuestID then
      plannedTurnIns[taskQuestID] = true
    elseif task.kind == "bookTurnIn" then
      local bookQuestID = tonumber(task.bookQuestID or task.questID)
      if bookQuestID then plannedTurnIns[bookQuestID] = true end
      for _, book in ipairs(task.bookTasks or {}) do
        local taskQuestID = type(book) == "table"
          and tonumber(book.questID or book.bookQuestID)
        if taskQuestID then plannedTurnIns[taskQuestID] = true end
      end
    end
  end
  for _, step in ipairs(routeSteps or {}) do
    objectiveTasks[#objectiveTasks + 1] = step
    unmappedTaskRows[#objectiveTasks] = false
    recordPlannedTask(step)
  end
  for _, group in ipairs(unmappedGroups or {}) do
    for _, row in ipairs(group.items or {}) do
      if type(row.task) == "table" then
        objectiveTasks[#objectiveTasks + 1] = row.task
        unmappedTaskRows[#objectiveTasks] = row
        recordPlannedTask(row.task)
      end
    end
  end
  local handled = false
  if event == "QUEST_TURNED_IN" then
    local updatedSteps, removedIndex, bookTurnInApplied =
      confirmation.ApplyBookTurnIn(routeSteps, questID)
    if bookTurnInApplied then
      local previousActiveStep = routeSteps[activeStepIndex]
      routeSteps = updatedSteps
      activeStepIndex = nil
      if previousActiveStep then
        for index, step in ipairs(routeSteps) do
          if step == previousActiveStep
            or (type(previousActiveStep.routeKey) == "string"
              and step.routeKey == previousActiveStep.routeKey) then
            activeStepIndex = index
            break
          end
        end
        if not activeStepIndex and #routeSteps > 0 then
          activeStepIndex = math.min(removedIndex or 1, #routeSteps)
        end
      end
      ToDo.RouteOrdering.TravelLegCache = nil
      ToDo.RouteOrdering.TravelPath = nil
      ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
        routeSteps, routeTravelTime, db and db.hearthstoneDestination)
      RouteBuildLog(event,
        "Updated the planned book hand-in in place; route order unchanged.")
      handled = true
    end
    local turnedInQuestID = tonumber(questID)
    if turnedInQuestID then
      for groupIndex = #(unmappedGroups or {}), 1, -1 do
        local group = unmappedGroups[groupIndex]
        for rowIndex = #(group.items or {}), 1, -1 do
          local task = group.items[rowIndex].task
          if type(task) == "table" and task.kind == "bookTurnIn"
            and tonumber(task.bookQuestID or task.questID) == turnedInQuestID then
            table.remove(group.items, rowIndex)
            handled = true
          end
        end
        if #group.items == 0 then table.remove(unmappedGroups, groupIndex) end
      end
    end
    if handled then
      if activeStepIndex then
        local routed, message = RouteToStep(activeStepIndex)
        if not routed then
          RouteBuildLog(event, "Could not update navigation after book hand-in: "
            .. tostring(message))
        end
      elseif #routeSteps == 0 then
        ClearToDoRouteDisplays()
      end
      InvalidateSourceTaskCounts()
      if frame then frame:Render() end
      RenderOpenWindows()
    end
  end
  if #objectiveTasks > 0 and type(confirmation) == "table"
    and type(confirmation.ApplyPartialObjectiveProgress) == "function" then
    local updatedSteps, updatedTaskCount, progressApplied =
      confirmation.ApplyPartialObjectiveProgress(objectiveTasks, diff)
    if progressApplied then
      for index = 1, #routeSteps do routeSteps[index] = updatedSteps[index] end
      for index = #routeSteps + 1, #updatedSteps do
        local row = unmappedTaskRows[index]
        if row then
          local previousText = row.task.objectiveText
          row.task = updatedSteps[index]
          local updatedText = row.task.objectiveText
          if type(row.title) == "string" and type(previousText) == "string"
            and type(updatedText) == "string" then
            local suffixStart = #row.title - #previousText + 1
            if suffixStart > 0 and row.title:sub(suffixStart) == previousText then
              row.title = row.title:sub(1, suffixStart - 1) .. updatedText
            end
          end
        end
      end
      RouteBuildLog(event, string.format(
        "Updated progress for %d objective task(s) in place; route order unchanged.",
        updatedTaskCount))
      if frame then frame:Render() end
      RenderOpenWindows()
      return true
    end
  end
  if type(diff) == "table" and type(diff.objectives) == "table" then
    for _, change in ipairs(diff.objectives) do
      if type(change) == "table" then
        local previous, current = change.previous, change.current
        local previousCount = type(previous) == "table" and tonumber(previous.numFulfilled)
        local currentCount = type(current) == "table" and tonumber(current.numFulfilled)
        local required = type(current) == "table" and tonumber(current.numRequired)
        if previousCount and currentCount and required and previousCount ~= currentCount
          and previousCount < required and currentCount < required then
          RouteBuildLog(event, string.format(
            "Could not safely update progress for quest #%s objective #%s in place; no route rebuild was scheduled.",
            tostring(change.questID), tostring(change.objectiveID)))
          break
        end
      end
    end
  end

  for index = #routeSteps, 1, -1 do
    local result = ToDo.RouteActionConfirmation.ObserveQuest(
      routeSteps[index], event, questID, diff, questLogStateTracker.snapshot)
    if result and result.status ~= "mismatch" then
      local applied = ToDo.RouteActionIntegration.ApplyConfirmation(index, result, event)
      handled = applied or handled
    end
  end

  if type(diff) == "table" then
    for _, change in ipairs(diff.objectives or {}) do
      local changedQuestID, objectiveID =
        tonumber(change.questID), tonumber(change.objectiveID)
      if changedQuestID and objectiveID
        and not (plannedObjectives[changedQuestID]
          and plannedObjectives[changedQuestID][objectiveID]) then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          string.format("quest #%d objective #%d", changedQuestID, objectiveID),
          "The changed quest objective had no mapped or unmapped task in the initial plan.")
      end
    end
    for rawQuestID in pairs(diff.addedQuestIDs or {}) do
      local addedQuestID = tonumber(rawQuestID)
      if addedQuestID and not plannedAccepts[addedQuestID] then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          "quest #" .. tostring(addedQuestID),
          "The quest was accepted without a corresponding planned quest task.")
      end
    end
    for rawQuestID, change in pairs(diff.quests or {}) do
      local changedQuestID = tonumber(rawQuestID)
      local current = type(change) == "table" and change.current
      if changedQuestID and type(current) == "table" and current.complete == true
        and not plannedTurnIns[changedQuestID] then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          "quest #" .. tostring(changedQuestID) .. " hand-in",
          "The quest became complete without a planned hand-in task.")
      end
    end
    if event == "QUEST_TURNED_IN" then
      local turnedInQuestID = tonumber(questID)
      if turnedInQuestID and not plannedTurnIns[turnedInQuestID] then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          "quest #" .. tostring(turnedInQuestID) .. " hand-in",
          "The quest had no planned hand-in task.")
      end
    end
  end
  return handled
end

function ToDo.RouteActionIntegration.ReconcileBagItemObjectives(event)
  local isTracked = false
  for _, step in ipairs(routeSteps or {}) do
    if step.inventoryTracked == true
      or (step.kind == "availableQuest"
        and type(step.precollectItemRequirements) == "table") then
      isTracked = true
      break
    end
  end
  if not isTracked then return false end

  local bagItems, inventoryError = ToDo.RouteEventTraceState.CaptureBagInventory()
  if type(bagItems) ~= "table" then
    local message = tostring(inventoryError
      or "The bag inventory snapshot is unavailable.")
    RouteBuildLog(event, "Could not update item objective progress: " .. message)
    SetStatus("Could not read bag contents for item objective progress: " .. message)
    return false
  end
  local confirmation = ToDo.RouteActionConfirmation
  if type(confirmation) ~= "table"
    or type(confirmation.ApplyBagItemProgress) ~= "function" then
    local message = "The bag-backed objective progress handler is unavailable."
    RouteBuildLog(event, message)
    SetStatus(message)
    return false
  end
  local updatedSteps, updatedCount, thresholdChanged =
    confirmation.ApplyBagItemProgress(routeSteps, bagItems)
  if updatedCount == 0 then return false end
  routeSteps = updatedSteps
  RouteBuildLog(event, string.format(
    "Updated bag-backed progress for %d item objective or quest requirement(s).",
    updatedCount))

  if thresholdChanged and activeStepIndex then
    local activeStep = routeSteps[activeStepIndex]
    if activeStep and activeStep.objectiveSatisfied then
      local desiredIndex
      for index = activeStepIndex + 1, #routeSteps do
        local candidate = routeSteps[index]
        if candidate.objectiveSatisfied ~= true then
          desiredIndex = index
          break
        end
      end
      if desiredIndex then
        local routed, navigationError = RouteToStep(desiredIndex)
        if not routed then
          RouteBuildLog(event, "Could not advance to the next item objective: "
            .. tostring(navigationError))
        end
      else
        activeStepIndex = nil
        ClearToDoRouteDisplays()
      end
    end
  end

  SetStatus(thresholdChanged
    and "Item objective state updated from your bags."
    or "Item objective progress updated from your bags.")
  if frame then frame:Render() end
  RenderOpenWindows()
  return true
end

function ToDo.RouteActionIntegration.ReconcileSkillObjectives(event)
  local sources = ToDo.QuestieSources
  local confirmation = ToDo.RouteActionConfirmation
  if type(sources) ~= "table"
    or type(sources.CurrentProfessionStates) ~= "function"
    or type(confirmation) ~= "table"
    or type(confirmation.ApplySkillProgress) ~= "function" then
    return false
  end

  local professionStates = sources.CurrentProfessionStates()
  local knownSpells = {}
  local game = ToDo.Ports.Get("wow")
  for _, step in ipairs(routeSteps or {}) do
    local spellID = tonumber(step.spellID or step.teachesSpell)
    if spellID then
      local known
      if step.teachesSpell ~= nil and type(sources.IsRecipeLearned) == "function" then
        local ok, value = pcall(sources.IsRecipeLearned, spellID)
        if ok then known = value == true end
      end
      if known == nil and type(game) == "table" then
        for _, query in ipairs({ game.IsPlayerSpell, game.IsSpellKnown }) do
          if type(query) == "function" then
            local ok, value = pcall(query, spellID)
            if ok and value == true then known = true; break end
            if ok and value == false then known = false end
          end
        end
      end
      if known ~= nil then knownSpells[spellID] = known end
    end
  end

  local projectedSkillActions = {}
  for _, state in pairs(professionStates or {}) do
    local skillID = type(state) == "table" and tonumber(state.skillLine)
    local skill = type(state) == "table" and tonumber(state.skill)
    local maxSkill = type(state) == "table" and tonumber(state.maxSkill)
    if skillID and skill and maxSkill and skill >= 0 and maxSkill >= skill then
      projectedSkillActions[#projectedSkillActions + 1] = {
        type = "train",
        skillID = skillID,
        value = skill,
        maxValue = maxSkill,
        profession = state.name,
        professionSkillLine = skillID,
      }
    end
  end
  local unplannedFound = ToDo.RouteActionIntegration.ReconcileAvailableQuestCoverage(
    event, projectedSkillActions)
  local oldActiveStep = routeSteps[activeStepIndex]
  local updatedSteps, updatedCount, newlySatisfied =
    confirmation.ApplySkillProgress(routeSteps, professionStates, knownSpells)
  if updatedCount > 0 then routeSteps = updatedSteps end
  if SkillSourcesEnabled() then
    local candidates, _, collectionWarning, unmapped =
      CollectSkillStops(game, function() end, nil, nil, true)
    if type(candidates) ~= "table" then
      RouteBuildLog(event, "Could not verify planned skill-task coverage: "
        .. tostring(collectionWarning or "skill source data is unavailable."))
    else
      local plannedKeys, plannedSpells, plannedSkillTargets, plannedCaps = {}, {}, {}, {}
      local function remember(task)
        if type(task) ~= "table" then return end
        if type(task.routeKey) == "string" then plannedKeys[task.routeKey] = true end
        local spellID = tonumber(task.spellID or task.teachesSpell)
        if spellID then plannedSpells[spellID] = true end
        local skillID = tonumber(task.professionSkillLine or task.skillID)
        local target = tonumber(task.skillTarget)
        if skillID and target then
          plannedSkillTargets[tostring(skillID) .. ":" .. tostring(target)] = true
        end
        local cap = tonumber(task.skillCapTarget)
        if skillID and cap then
          plannedCaps[tostring(skillID) .. ":" .. tostring(cap)] = true
        end
      end
      for _, task in ipairs(routeSteps) do remember(task) end
      for _, group in ipairs(unmappedGroups or {}) do
        for _, row in ipairs(group.items or {}) do remember(row.task) end
      end
      local function verify(task)
        if type(task) ~= "table" then return end
        local spellID = tonumber(task.spellID or task.teachesSpell)
        local skillID = tonumber(task.professionSkillLine or task.skillID)
        local target = tonumber(task.skillTarget)
        local cap = tonumber(task.skillCapTarget)
        local planned = type(task.routeKey) == "string" and plannedKeys[task.routeKey]
          or spellID and plannedSpells[spellID]
          or skillID and target
            and plannedSkillTargets[tostring(skillID) .. ":" .. tostring(target)]
          or skillID and cap and plannedCaps[tostring(skillID) .. ":" .. tostring(cap)]
        if not planned then
          unplannedFound = true
          ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
            task.questTitle or task.objectiveText or task.kind or "skill task",
            "The skill source catalog now contains a task absent from the initial route.")
        end
      end
      for _, task in ipairs(candidates) do verify(task) end
      for _, group in ipairs(unmapped or {}) do
        for _, row in ipairs(group.items or {}) do verify(row.task) end
      end
    end
  end
  if updatedCount == 0 then
    if unplannedFound then RenderOpenWindows() end
    return unplannedFound
  end
  if oldActiveStep then
    activeStepIndex = nil
    for index, step in ipairs(routeSteps) do
      if step == oldActiveStep
        or (type(oldActiveStep.routeKey) == "string"
          and step.routeKey == oldActiveStep.routeKey) then
        activeStepIndex = index
        break
      end
    end
    if activeStepIndex and routeSteps[activeStepIndex].objectiveSatisfied then
      for index = activeStepIndex + 1, #routeSteps do
        if routeSteps[index].objectiveSatisfied ~= true then
          activeStepIndex = index
          break
        end
      end
      if routeSteps[activeStepIndex]
        and routeSteps[activeStepIndex].objectiveSatisfied == true then
        activeStepIndex = nil
      end
    end
  end

  RouteBuildLog(event, string.format(
    "Updated %d planned skill or recipe task(s) in place; %d completed. Route order unchanged.",
    updatedCount, newlySatisfied))
  ToDo.RouteOrdering.TravelLegCache = nil
  ToDo.RouteOrdering.TravelPath = nil
  ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
    routeSteps, routeTravelTime, db and db.hearthstoneDestination)
  if activeStepIndex then
    local routed, message = RouteToStep(activeStepIndex)
    if not routed then
      RouteBuildLog(event, "Could not update navigation after skill progress: "
        .. tostring(message))
    end
  elseif newlySatisfied > 0 then
    ClearToDoRouteDisplays()
  end
  SetStatus("Skill and recipe objectives updated from player state.")
  if frame then frame:Render() end
  RenderOpenWindows()
  return true
end

function ToDo.RouteActionIntegration.ReconcileFlight(event, previousStatus, eventNodeID)
  local profile = FlightPathProfile()
  local handled = false
  for index = #routeSteps, 1, -1 do
    local step = routeSteps[index]
    local expected = ToDo.RouteActionConfirmation.ExpectedAction(step)
    if expected and (expected.type == "learnFlightPath"
      or expected.type == "inspectFlightPath")
      and (not tonumber(eventNodeID)
        or tonumber(eventNodeID) == tonumber(expected.flightPathID)) then
      local node = profile.nodes and profile.nodes[tostring(expected.flightPathID)]
      local actualStatus = type(node) == "table" and node.status or nil
      if actualStatus == "discovered"
        and not (event == "TAXI_NODE_STATUS_CHANGED"
          and tonumber(eventNodeID) == tonumber(expected.flightPathID)
          and previousStatus == actualStatus) then
        local result = ToDo.RouteActionConfirmation.ObserveFlightPath(
          step, event, actualStatus)
        if result and result.status == "confirmed" then
          handled = ToDo.RouteActionIntegration.ApplyConfirmation(
            index, result, event) or handled
        end
      end
    end
  end
  return handled
end

local function ToggleRouteDisplay(id, enabled)
  if not db then return end
  db.routeDisplays[id] = enabled == true
  local displayName = ({
    blizzardWaypoint = "Blizzard waypoint",
    mapWiseRoute = "MapWise route",
    tomTomArrow = "TomTom arrow",
  })[id] or tostring(id)
  local preference = enabled and "enabled" or "disabled"
  if #routeSteps == 0 then
    ToDo.LogDiagnostic("Route navigation", string.format(
      "Saved %s preference as %s; no route exists, so navigation displays were not changed.",
      displayName, preference))
    SetStatus("Route display preference saved. Build a route to apply it.")
    RenderOpenWindows()
    return
  end
  local routeIndex = activeStepIndex or 1
  ToDo.LogDiagnostic("Route navigation", string.format(
    "Saved %s preference as %s; reapplying navigation displays to step %d%s.",
    displayName, preference, routeIndex,
    activeStepIndex and "" or " (no active step; defaulting to the first task)"))
  local routed, message = RouteToStep(routeIndex)
  if not routed then
    ToDo.LogDiagnostic("Route navigation",
      "Could not reapply navigation displays: " .. tostring(message))
  end
  SetStatus("Route display updated. " .. tostring(message))
  RenderOpenWindows()
end

local BuildRoute

function ToDo.RouteEventTraceState.RouteItemKey(stop)
  local fields = {
    tostring(stop.kind or ""),
    tostring(stop.sourceKind or ""),
    tostring(stop.questID or ""),
    tostring(stop.questObjectiveIndex or ""),
    tostring(stop.questID and "" or stop.questTitle or ""),
    tostring(stop.objectiveText or ""),
    tostring(stop.mobTargetName or ""),
    table.concat(stop.mobTargetNames or {}, ","),
    tostring(stop.targetName or ""),
    tostring(stop.flightPathStatus or ""),
    tostring(stop.dungeonName or ""),
    tostring(stop.routeKey or ""),
    table.concat(stop.requiredStopKeys or {}, ","),
    tostring(stop.bookItemID or ""),
    tostring(stop.bookQuestID or ""),
    tostring(stop.bookName or ""),
    tostring(stop.librarianName or ""),
  }
  local pointKeys, bookKeys = {}, {}
  for _, point in ipairs(stop.points or {}) do
    if type(point) == "table" then
      pointKeys[#pointKeys + 1] = table.concat({
        tostring(point.c or ""), tostring(point.x or ""), tostring(point.y or ""),
        tostring(point.n or ""), tostring(point.questID or ""), tostring(point.id or ""),
      }, ":")
    else
      pointKeys[#pointKeys + 1] = tostring(point)
    end
  end
  if type(stop.point) == "table" then
    pointKeys[#pointKeys + 1] = "selected:" .. table.concat({
      tostring(stop.point.c or ""), tostring(stop.point.x or ""),
      tostring(stop.point.y or ""), tostring(stop.point.n or ""),
      tostring(stop.point.questID or ""), tostring(stop.point.id or ""),
    }, ":")
  end
  for _, point in ipairs(stop.routeCandidates or {}) do
    if type(point) == "table" then
      pointKeys[#pointKeys + 1] = "route:" .. table.concat({
        tostring(point.c or ""), tostring(point.x or ""), tostring(point.y or ""),
        tostring(point.n or ""), tostring(point.questID or ""), tostring(point.id or ""),
      }, ":")
    else
      pointKeys[#pointKeys + 1] = "route:" .. tostring(point)
    end
  end
  table.sort(pointKeys)
  fields[#fields + 1] = table.concat(pointKeys, ",")
  for _, book in ipairs(stop.bookTasks or {}) do
    if type(book) == "table" then
      bookKeys[#bookKeys + 1] = table.concat({
        tostring(book.itemID or ""), tostring(book.questID or ""),
        tostring(book.name or ""), tostring(book.held == true),
      }, ":")
    else
      bookKeys[#bookKeys + 1] = tostring(book)
    end
  end
  table.sort(bookKeys)
  fields[#fields + 1] = table.concat(bookKeys, ",")
  return table.concat(fields, "\31")
end

function ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, value)
  local text = value == nil and "" or tostring(value)
  parts[#parts + 1] = tostring(#text) .. ":" .. text
end

function ToDo.RouteEventTraceState.AppendRoutePlanningPoint(parts, point)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(
    parts, type(point) == "table" and point.c)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(
    parts, type(point) == "table" and point.x)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(
    parts, type(point) == "table" and point.y)
end

function ToDo.RouteEventTraceState.RoutePlanningInputSignature(input)
  input = type(input) == "table" and input or {}
  local parts = {}
  ToDo.RouteEventTraceState.AppendRoutePlanningPoint(parts, input.origin)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, input.routeObjective)
  ToDo.RouteEventTraceState.AppendRoutePlanningPoint(parts, input.hearthstoneDestination)

  local refinement = type(input.walkRefinement) == "table"
    and input.walkRefinement or {}
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, refinement.enabled)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, refinement.minDistance)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, refinement.maxDistance)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, refinement.clusterRadius)

  local xpState = type(input.xpState) == "table" and input.xpState or {}
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, xpState.level)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, xpState.xp)
  ToDo.RouteEventTraceState.AppendRoutePlanningValue(parts, xpState.maxLevel)
  return table.concat(parts, "\31")
end

function ToDo.RouteEventTraceState.RouteRefreshDecision(previousSteps, candidateStops,
    previousInputSignature, currentInputSignature, forceRebuild)
  previousSteps = type(previousSteps) == "table" and previousSteps or {}
  candidateStops = type(candidateStops) == "table" and candidateStops or {}
  if forceRebuild == true then return "rebuild", "forced route update" end
  if #previousSteps == 0 then return "rebuild", "no current route" end
  if previousInputSignature ~= currentInputSignature then
    return "rebuild", "route planning inputs changed"
  end
  if #previousSteps ~= #candidateStops then
    return "rebuild", "route task count changed"
  end

  local previousKeys, candidateKeys = {}, {}
  for _, step in ipairs(previousSteps) do
    previousKeys[#previousKeys + 1] = ToDo.RouteEventTraceState.RouteItemKey(step)
  end
  for _, stop in ipairs(candidateStops) do
    candidateKeys[#candidateKeys + 1] = ToDo.RouteEventTraceState.RouteItemKey(stop)
  end
  table.sort(previousKeys)
  table.sort(candidateKeys)
  for index, key in ipairs(previousKeys) do
    if key ~= candidateKeys[index] then
      return "rebuild", "route task state changed"
    end
  end
  return "unchanged", "task sources and route inputs are unchanged"
end

function ToDo.RouteEventTraceState.RouteSignature(steps)
  local keys = {}
  for _, step in ipairs(steps or {}) do
    keys[#keys + 1] = ToDo.RouteEventTraceState.RouteItemKey(step)
  end
  return table.concat(keys, "\30")
end

function ToDo.RouteEventTraceState.RecordBuildTiming(name, startedAt)
  if ToDo.RouteEventTraceState.active then
    ToDo.RouteEventTraceState.active[name] = math.max(0,
      ToDo.RouteEventTraceState.NowMilliseconds() - startedAt)
  end
end

ToDo.RouteAnalysis = ToDo.RouteAnalysis or {}
function ToDo.RouteAnalysis.InitializeSavedVariables(settings)
  if settings ~= nil then
    if type(settings) ~= "table" then
      return nil, "Route settings must be a table."
    end
    FlowUpPlannerDB = settings
  end
  FlowUpPlannerDB = type(FlowUpPlannerDB) == "table" and FlowUpPlannerDB or {}
  db = FlowUpPlannerDB
  db.eventLog = nil
  local legacySources = type(db.sources) == "table" and db.sources or {}
  local legacyTaskFilters = type(db.taskFilters) == "table" and db.taskFilters or {}
  db.taskFilters = legacyTaskFilters
  for id, default in pairs(sourceDefaults) do
    if type(db.taskFilters[id]) ~= "boolean" then
      local legacy = legacyTaskFilters[id]
      if legacy == nil then legacy = legacySources[id] end
      if type(legacy) == "boolean" then
        db.taskFilters[id] = legacy
      elseif legacy == "required" or legacy == "optional" then
        db.taskFilters[id] = true
      elseif legacy == "off" then
        db.taskFilters[id] = false
      else
        db.taskFilters[id] = default
      end
    end
  end
  local legacyFlightMode = legacyTaskFilters.flightPaths
  if legacyFlightMode == nil then legacyFlightMode = legacySources.flightPaths end
  local legacyFlightEnabled = legacyTaskFilters.flightPathsUndiscovered
  if type(legacyFlightEnabled) ~= "boolean" then
    legacyFlightEnabled = legacySources.flightPathsUndiscovered == true
  end
  if legacyFlightMode == "off" then
    db.taskFilters.flightPathsUndiscovered = false
  elseif legacyFlightMode == "required" or legacyFlightMode == "optional" then
    db.taskFilters.flightPathsUndiscovered = legacyFlightEnabled
  end
  db.taskFilters.flightPaths = nil
  db.taskFilters.flightPathsUnconfirmed = nil
  db.sources = nil
  db.routeDisplays = type(db.routeDisplays) == "table" and db.routeDisplays or {}
  db.availableQuestBlacklist = type(db.availableQuestBlacklist) == "table"
    and db.availableQuestBlacklist or {}
  db.classSkillBlacklist = type(db.classSkillBlacklist) == "table"
    and db.classSkillBlacklist or {}
  local savedConstraints = type(db.goalPlan) == "table"
      and type(db.goalPlan.constraints) == "table" and db.goalPlan.constraints or {}
  local hadQuestLevelConstraint = Number(tonumber(savedConstraints.questLevelGap))
  local legacyQuestLevelGap = tonumber(db.questLevelGap)
  local normalizedGoalPlan, goalPlanWarning = ToDo.GoalModel.NormalizePlan(db.goalPlan)
  if not hadQuestLevelConstraint and legacyQuestLevelGap ~= nil then
    normalizedGoalPlan = ToDo.GoalModel.SetQuestLevelGap(normalizedGoalPlan,
      NormalizeQuestLevelGap(legacyQuestLevelGap))
  end
  db.goalPlan = normalizedGoalPlan
  if goalPlanWarning and type(ToDo.LogDiagnostic) == "function" then
    ToDo.LogDiagnostic("Goal plan", goalPlanWarning)
  end
  db.experimentalWalkRefinement = ToDo.WalkRouteRefinement.NormalizeSettings(
    db.experimentalWalkRefinement)
  if type(db.openOnLogin) ~= "boolean" then db.openOnLogin = true end
  if type(db.autoRebuildOnEvents) ~= "boolean" then db.autoRebuildOnEvents = true end
  if type(db.autoLoadCatalogs) ~= "boolean" then db.autoLoadCatalogs = true end
  for id, enabled in pairs(routeDisplayDefaults) do
    if type(db.routeDisplays[id]) ~= "boolean" then db.routeDisplays[id] = enabled end
  end
  if db.mapWiseRouteDisplayMigration ~= true then
    db.routeDisplays.mapWiseRoute = false
    db.mapWiseRouteDisplayMigration = true
  end
  db.routeObjective = ToDo.RouteObjective.TRAVEL_TIME
  db.questLevelGap = nil
  db.availableQuestLevelGap = nil
  db.optionalTaskRadius = nil
  db.questObjectiveClusterRadius = ToDo.QuestObjectiveProgress.NormalizeClusterRadius(
    db.questObjectiveClusterRadius)
  if type(db.includeDungeons) ~= "boolean" then db.includeDungeons = true end
  db.questObjectiveFallback = NormalizeQuestObjectiveFallback(db.questObjectiveFallback)
  db.routeBuildLog = type(db.routeBuildLog) == "table" and db.routeBuildLog or {}
  return db
end

ToDo.GoalQuestDiscovery = ToDo.GoalQuestDiscovery or {}

function ToDo.GoalQuestDiscovery.IdentityMasks(state, game, libQuestieDB)
  local enum = type(libQuestieDB) == "table" and libQuestieDB.Enum
  local classKeys = type(enum) == "table" and enum.classKeys
  if type(state.classMask) ~= "number" then
    local classToken = type(state.class) == "string" and state.class
    if type(game) == "table" and type(game.UnitClass) == "function" then
      local ok, _, token = pcall(game.UnitClass, "player")
      if ok and type(token) == "string" then classToken = token end
    end
    local normalized = type(classToken) == "string"
      and classToken:upper():gsub("[^A-Z0-9]", "")
    for key, mask in pairs(type(classKeys) == "table" and classKeys or {}) do
      if type(key) == "string"
        and key:upper():gsub("[^A-Z0-9]", "") == normalized
        and Number(mask) then
        state.classMask = mask
        break
      end
    end
  end

  if type(state.raceMask) ~= "number" then
    local raceMaskByID = type(enum) == "table" and enum.raceMaskById
    local raceToken = type(state.race) == "string" and state.race
    local raceID
    if type(game) == "table" and type(game.UnitRace) == "function" then
      local ok, _, englishRace, id = pcall(game.UnitRace, "player")
      if ok and type(englishRace) == "string" then raceToken = englishRace end
      if ok then raceID = tonumber(id) end
    end
    if raceID then
      local mask = type(raceMaskByID) == "table"
        and raceMaskByID[raceID]
      if Number(mask) then state.raceMask = mask end
    end
    if type(state.raceMask) ~= "number" and type(raceToken) == "string"
      and type(enum) == "table" and type(enum.byExpansion) == "table"
      and type(libQuestieDB.flavor) == "table" then
      local expansion = enum.byExpansion[libQuestieDB.flavor.expansion]
      local raceKeys = type(expansion) == "table" and expansion.raceKeys
      local normalized = raceToken:upper():gsub("[^A-Z0-9]", "")
      for key, mask in pairs(type(raceKeys) == "table" and raceKeys or {}) do
        if type(key) == "string"
          and key:upper():gsub("[^A-Z0-9]", "") == normalized
          and Number(mask) then
          state.raceMask = mask
          break
        end
      end
    end
  end
  if type(state.classMask) ~= "number" or type(state.raceMask) ~= "number" then
    return nil, "The player's class or race mask is unavailable for projected quest eligibility."
  end
  return true
end

function ToDo.AvailableQuest.CaptureProjection(state)
  local projectedState = state
  if type(projectedState) ~= "table" or projectedState.simulationReady ~= true then
    local snapshot, captureError = ToDo.FakeWoWState.Capture()
    if type(snapshot) ~= "table" then
      return nil, nil, nil, "Could not capture quest availability state: "
        .. tostring(captureError)
    end
    local progress = {
      level = snapshot.level,
      completedQuests = snapshot.completedQuests,
    }
    local hydrated, stateError = ToDo.GoalPlanner.HydrateState(snapshot, progress)
    if type(hydrated) ~= "table" then
      return nil, nil, nil, "Could not hydrate quest availability state: "
        .. tostring(stateError)
    end
    projectedState = hydrated
  end

  local game = ToDo.Ports.Get("wow")
  local libQuestieDB = ToDo.Ports.Get("questieDB")
  local identityOK, identityError =
    ToDo.GoalQuestDiscovery.IdentityMasks(projectedState, game, libQuestieDB)
  if not identityOK then return nil, nil, nil, identityError end

  local providerOK, provider = pcall(ToDo.QuestAvailability.FromPorts)
  if not providerOK or type(provider) ~= "table" then
    return nil, nil, nil, "Could not initialize Questie quest availability: "
      .. tostring(provider)
  end
  local evaluateOK, availability = pcall(provider.Evaluate, provider, projectedState)
  if not evaluateOK or type(availability) ~= "table" then
    return nil, nil, nil, "Could not project Questie quest availability: "
      .. tostring(availability)
  end
  return provider, projectedState, availability
end

function ToDo.GoalQuestDiscovery.RelevantQuestIDs(goalPlan, goalState,
  initialAvailability, provider)
  local relevantQuestIDs, pendingQuestIDs = {}, {}
  local includeAllNewQuests = false
  local function addRelevantQuest(questID)
    questID = math.abs(tonumber(questID) or 0)
    if questID > 0 and not relevantQuestIDs[questID] then
      relevantQuestIDs[questID] = true
      pendingQuestIDs[#pendingQuestIDs + 1] = questID
    end
  end
  local normalizedPlan = ToDo.GoalModel.NormalizePlan(goalPlan)
  local planEvaluation = ToDo.GoalModel.EvaluatePlan(normalizedPlan, goalState)
  for index, goal in ipairs(normalizedPlan.goals) do
    if goal.type == ToDo.GoalModel.TYPE_QUEST then
      addRelevantQuest(goal.target)
    elseif goal.type == ToDo.GoalModel.TYPE_LEVEL
      and not (planEvaluation.goals[index] and planEvaluation.goals[index].complete) then
      includeAllNewQuests = true
    end
  end

  local chainPredecessors = {}
  for questID, record in pairs(initialAvailability.records or {}) do
    local nextQuestID = type(record) == "table" and tonumber(record.nextQuestInChain)
    if nextQuestID and nextQuestID > 0 then
      chainPredecessors[nextQuestID] = chainPredecessors[nextQuestID] or {}
      chainPredecessors[nextQuestID][#chainPredecessors[nextQuestID] + 1] =
        tonumber(questID)
    end
  end
  local pendingIndex = 1
  while pendingIndex <= #pendingQuestIDs do
    local questID = pendingQuestIDs[pendingIndex]
    pendingIndex = pendingIndex + 1
    local quest = provider:GetQuest(questID)
    if type(quest) == "table" then
      for _, prerequisiteID in ipairs(type(quest.preQuestSingle) == "table"
          and quest.preQuestSingle or {}) do
        addRelevantQuest(prerequisiteID)
      end
      local function addGroupPrerequisite(prerequisiteID)
        addRelevantQuest(prerequisiteID)
        local numericID = tonumber(prerequisiteID)
        if numericID and numericID > 0 then
          local prerequisite = provider:GetQuest(numericID)
          for _, alternativeID in ipairs(type(prerequisite) == "table"
              and prerequisite.exclusiveTo or {}) do
            addRelevantQuest(alternativeID)
          end
        end
      end
      for _, prerequisiteID in ipairs(type(quest.preQuestGroup) == "table"
          and quest.preQuestGroup or {}) do
        if type(prerequisiteID) == "table" then
          for _, nestedID in ipairs(prerequisiteID) do
            addGroupPrerequisite(nestedID)
          end
        else
          addGroupPrerequisite(prerequisiteID)
        end
      end
      addRelevantQuest(quest.parentQuest)
      addRelevantQuest(quest.availableStartingWith)
    end
    for _, predecessorID in ipairs(chainPredecessors[questID] or {}) do
      addRelevantQuest(predecessorID)
    end
  end
  return relevantQuestIDs, includeAllNewQuests
end

function ToDo.GoalQuestDiscovery.Configure(api, routeStops, goalState, goalPlan,
    questAvailabilityProjection)
  if not ToDo.TaskFilters.IsEnabled("availableQuests")
    or not ToDo.TaskFilters.HasAvailableQuestCategories() then
    return nil
  end
  local availabilityModule = ToDo.QuestAvailability
  if type(availabilityModule) ~= "table"
    or type(availabilityModule.FromPorts) ~= "function" then
    return nil, "The Questie-backed quest availability provider is unavailable."
  end
  local game = ToDo.Ports.Get("wow")
  local libQuestieDB = ToDo.Ports.Get("questieDB")
  local identityOK, identityError =
    ToDo.GoalQuestDiscovery.IdentityMasks(goalState, game, libQuestieDB)
  if not identityOK then return nil, identityError end
  local provider, initialAvailability
  if type(questAvailabilityProjection) == "table"
    and questAvailabilityProjection.state == goalState
    and type(questAvailabilityProjection.provider) == "table"
    and type(questAvailabilityProjection.availability) == "table" then
    provider = questAvailabilityProjection.provider
    initialAvailability = questAvailabilityProjection.availability
  else
    local providerOK
    providerOK, provider = pcall(availabilityModule.FromPorts)
    if not providerOK or type(provider) ~= "table" then
      return nil, "Could not initialize Questie quest availability: "
        .. tostring(provider)
    end
    local evaluateOK
    evaluateOK, initialAvailability = pcall(provider.Evaluate, provider, goalState)
    if not evaluateOK or type(initialAvailability) ~= "table" then
      return nil, "Could not capture initial Questie quest availability: "
        .. tostring(initialAvailability)
    end
  end

  local relevantQuestIDs, includeAllNewQuests =
    ToDo.GoalQuestDiscovery.RelevantQuestIDs(
      goalPlan, goalState, initialAvailability, provider)
  local function compactAvailability(snapshot)
    local available = {}
    for _, questID in ipairs(snapshot.questIDs or {}) do
      available[questID] = true
    end
    return {
      questIDs = snapshot.questIDs,
      available = available,
    }
  end
  local initialSnapshot = compactAvailability(initialAvailability)

  local knownQuestIDs = {}
  for _, stop in ipairs(routeStops or {}) do
    local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
    if questID then knownQuestIDs[questID] = true end
  end

  local availabilityCache = {}
  local function availabilityStateKey(state)
    local function ids(values)
      local result = {}
      for key, value in pairs(type(values) == "table" and values or {}) do
        if value == true or value == 1 or type(value) == "table" then
          local id = tonumber(key)
          if id then result[#result + 1] = id end
        end
      end
      table.sort(result)
      for index, id in ipairs(result) do result[index] = tostring(id) end
      return table.concat(result, ",")
    end
    local skillStates = {}
    for skillID, skill in pairs(type(state.skills) == "table" and state.skills or {}) do
      local value = type(skill) == "table" and (skill.value or skill.skill) or skill
      local maximum = type(skill) == "table"
        and (skill.maxValue or skill.maxSkill) or nil
      skillStates[#skillStates + 1] = table.concat({
        tostring(skillID), tostring(value or ""), tostring(maximum or ""),
      }, ":")
    end
    for name, profession in pairs(
        type(state.professions) == "table" and state.professions or {}) do
      if type(profession) == "table" then
        skillStates[#skillStates + 1] = table.concat({
          tostring(name), tostring(profession.skill or profession.value or ""),
          tostring(profession.maxSkill or profession.maxValue or ""),
        }, ":")
      end
    end
    table.sort(skillStates)
    return table.concat({
      tostring(state.level),
      tostring(state.faction),
      tostring(state.classMask),
      tostring(state.raceMask),
      ids(state.activeQuests),
      ids(state.completedQuests),
      table.concat(skillStates, ","),
    }, "|")
  end
  availabilityCache[availabilityStateKey(goalState)] = initialSnapshot

  local function discoverStops(state, previousAvailability, previousStop)
    local key = availabilityStateKey(state)
    local availability = availabilityCache[key]
    if not availability then
      local ok, evaluated = pcall(provider.Evaluate, provider, state)
      if not ok or type(evaluated) ~= "table" then
        return nil, nil, "Could not evaluate projected Questie availability: "
          .. tostring(evaluated)
      end
      availability = compactAvailability(evaluated)
      availabilityCache[key] = availability
    end
    local newlyAvailable = {}
    for _, questID in ipairs(availability.questIDs or {}) do
      if (includeAllNewQuests or relevantQuestIDs[questID] == true)
        and not (previousAvailability and previousAvailability.available
          and previousAvailability.available[questID] == true)
        and not knownQuestIDs[questID] then
        newlyAvailable[questID] = true
      end
    end
    if type(previousStop) == "table" and previousStop.kind == "turnin" then
      local completedQuest = provider:GetQuest(previousStop.questID)
      local nextQuestID = type(completedQuest) == "table"
        and tonumber(completedQuest.nextQuestInChain)
      if nextQuestID and (includeAllNewQuests or relevantQuestIDs[nextQuestID] == true)
        and availability.available[nextQuestID]
        and not knownQuestIDs[nextQuestID] then
        newlyAvailable[nextQuestID] = true
      end
    end

    local questIDs = {}
    for questID in pairs(newlyAvailable) do questIDs[#questIDs + 1] = questID end
    table.sort(questIDs)
    if #questIDs == 0 then return {}, availability end

    local projectedAvailability = { questIDs = questIDs }
    local availableStops, _, collectWarning = ToDo.AvailableQuest.CollectStops(
      api, routeStops, function()
        YieldRouteBuild("Collecting newly unlocked quests...")
      end, true, false, ToDo.AvailableQuest.SelectedCategories(),
      "Goal quest discovery", db, {
        state = state,
        availability = projectedAvailability,
      })
    if type(availableStops) ~= "table" then
      return nil, availability, collectWarning
        or "Questie could not map newly available quest starters."
    end
    if #availableStops == 0 then return {}, availability, nil, collectWarning end

    local plannedStops, _, stageError =
      ToDo.AvailableQuest.AttachFutureStages(api, availableStops, YieldRouteBuild)
    if type(plannedStops) ~= "table" then
      return nil, availability, stageError
        or "Could not collect future objectives and hand-ins for newly available quests."
    end
    for _, stop in ipairs(plannedStops) do
      if stop.kind == "availableQuest" then
        local questID = tonumber(stop.questID)
        if questID then
          stop.goalAvailabilityQuestID = questID
          knownQuestIDs[questID] = true
        end
      end
    end
    return plannedStops, availability, nil, collectWarning
  end

  return {
    initialAvailability = initialSnapshot,
    discoverStops = discoverStops,
    relevantQuestIDs = relevantQuestIDs,
    includeAllNewQuests = includeAllNewQuests,
  }
end

local function BuildRouteNow(forceRebuild, buildGeneration, sourceRefreshes, headless, trigger)
  local previousRouteSteps = routeSteps
  autoRouteEnabled = HasRouteSources()
  unmappedGroups = {}
  ToDo._routeBuildDiagnostics = {}
  local goalPlan = db and db.goalPlan or ToDo.GoalModel.NormalizePlan(nil)
  local goalState = ToDo.GoalPlanner.CaptureState(goalPlan, #goalPlan.goals > 0)
  local goalEvaluation = ToDo.GoalModel.EvaluatePlan(goalPlan, goalState)
  if not headless and frame then frame:Render() end
  if goalEvaluation.active and goalEvaluation.complete then
    routeSteps = {}
    activeStepIndex = nil
    routeTravelTime = nil
    ToDo.RouteOrdering.TravelPath = nil
    ToDo.RouteOrdering.TravelLegCache = nil
    ToDo.RouteOrdering.TaskEdges = nil
    mapWiseRouteGeneration = mapWiseRouteGeneration + 1
    local _, displayWarning = ClearToDoRouteDisplays()
    if not headless and frame then frame:Render() end
    local message = "Selected goals are already satisfied."
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    if headless then ToDo._headlessRouteBuildStatus = message
    else SetStatus(message) end
    local goalWindow = ToDo.GoalUI.frame
    if goalWindow and goalWindow:IsShown() and ToDo.GoalUI.Render then
      ToDo.GoalUI.Render()
    end
    return "cleared-goals"
  end
  if not HasRouteSources() then
    SetNoRouteStatus("Enable a task source before building a route.")
    return "cleared-no-sources"
  end

  ToDo.AvailableQuest.projection = {}
  if ToDo.TaskFilters.IsEnabled("availableQuests")
    and ToDo.TaskFilters.HasAvailableQuestCategories() then
    local provider, projectedState, availability, projectionError =
      ToDo.AvailableQuest.CaptureProjection(goalState)
    if provider then
      ToDo.AvailableQuest.projection = {
        provider = provider,
        state = projectedState,
        availability = availability,
      }
    else
      RouteBuildLog(trigger or "Available quest availability",
        "Projected quest availability is unavailable: "
          .. tostring(projectionError))
    end
  end

  local objectiveIDs, turnInIDs, pvpObjectiveIDs, pvpTurnInIDs = {}, {}, {}, {}
  local partial, excluded, excludedDungeons, dungeonUnknown, pvpUnclassified =
    false, 0, 0, 0, 0
  if HasQuestSources() then
    local reason, pvpReason
    local regularPartial, regularExcluded, regularExcludedDungeons, regularDungeonUnknown
    objectiveIDs, turnInIDs, reason, regularPartial, regularExcluded,
      regularExcludedDungeons, regularDungeonUnknown, pvpUnclassified = SelectedQuestIDs(false, false)
    pvpObjectiveIDs, pvpTurnInIDs, pvpReason, partial, excluded,
      excludedDungeons, dungeonUnknown = SelectedQuestIDs(false, true)
    if not objectiveIDs or not pvpObjectiveIDs then
      SetNoRouteStatus(reason or pvpReason)
      return "failed"
    end
    partial = partial or regularPartial
    excluded = excluded + (regularExcluded or 0)
    excludedDungeons = excludedDungeons + (regularExcludedDungeons or 0)
    dungeonUnknown = dungeonUnknown + (regularDungeonUnknown or 0)
    local questObjectiveCount = #objectiveIDs + #pvpObjectiveIDs
    local questTurnInCount = #turnInIDs + #pvpTurnInIDs
    if questObjectiveCount == 0 and questTurnInCount == 0 and partial
      and not SkillSourcesEnabled() and not FlightPathsEnabled()
      and not (ToDo.TaskFilters.IsEnabled("availableQuests")
        and ToDo.TaskFilters.HasAvailableQuestCategories())
      and not (ToDo.TaskFilters.IsEnabled("books")
        and (db.taskFilters.bookPickups or db.taskFilters.bookTurnIns)) then
      SetNoRouteStatus("WoW could not identify quest IDs. Expand collapsed quest-log sections and try again.")
      return "failed"
    end
    if questObjectiveCount == 0 and questTurnInCount == 0
      and (excluded > 0 or excludedDungeons > 0) and not SkillSourcesEnabled()
      and not FlightPathsEnabled()
      and not (ToDo.TaskFilters.IsEnabled("availableQuests")
        and ToDo.TaskFilters.HasAvailableQuestCategories())
      and not (ToDo.TaskFilters.IsEnabled("books")
        and (db.taskFilters.bookPickups or db.taskFilters.bookTurnIns)) then
      SetNoRouteStatus("No eligible quests. "
        .. QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown, pvpUnclassified))
      return "cleared"
    end
  end

  local api = ToDo.Ports.Get("mapwise")
  local planner = type(api) == "table" and api.RoutePlanner
  if type(RouteGeometry) ~= "table" or type(RouteGeometry.Player) ~= "function"
    or type(planner) ~= "table" or type(planner.Data) ~= "function" then
    SetNoRouteStatus("ToDo Tracker's local geometry or MapWise transit data is unavailable.")
    return "failed"
  end

  local unmappedRows = {}
  local questCapacityWarning
  local stops, optionalStops = {}, {}
  local missing, questStops, questUnmapped = 0, {}, {}
  if ToDo.TaskFilters.IsEnabled("quests") or ToDo.TaskFilters.IsEnabled("turnIns") then
    local questData, reason = ToDo.RouteSourceCache.Get("questObjectives", sourceRefreshes,
      "Quest objectives and turn-ins", function()
        local collected, missingCount, collectReason, unmapped =
          CollectQuestStops(api, objectiveIDs, turnInIDs)
        if not collected then return nil, collectReason end
        return {
          stops = collected,
          missing = missingCount,
          unmapped = unmapped or {},
        }
      end, function(data)
        return string.format("%d stops", #data.stops)
      end)
    if not questData then
      SetNoRouteStatus(reason)
      return "failed"
    end
    questStops, missing, questUnmapped =
      questData.stops, questData.missing, questData.unmapped
  end
  for _, row in ipairs(questUnmapped or {}) do unmappedRows[#unmappedRows + 1] = row end
  for _, stop in ipairs(questStops) do
    ToDo.TaskFilters.AddStop(stops, optionalStops, stop,
      (stop.kind == "objective" or stop.kind == "dungeonEntry"
        or stop.futureTurnIn == true)
        and "quests" or "turnIns")
  end
  local pvpStops, pvpMissing, pvpUnmapped = {}, 0, {}
  if ToDo.TaskFilters.IsEnabled("pvpQuests") then
    local pvpData, pvpReason = ToDo.RouteSourceCache.Get("pvpQuests", sourceRefreshes,
      "PvP quests", function()
        local collected, missingCount, collectReason, unmapped =
          CollectQuestStops(api, pvpObjectiveIDs, pvpTurnInIDs)
        if not collected then return nil, collectReason end
        return {
          stops = collected,
          missing = missingCount,
          unmapped = unmapped or {},
        }
      end, function(data)
        return string.format("%d stops", #data.stops)
      end)
    if not pvpData then
      SetNoRouteStatus(pvpReason)
      return "failed"
    end
    pvpStops, pvpMissing, pvpUnmapped =
      pvpData.stops, pvpData.missing, pvpData.unmapped
  end
  for _, stop in ipairs(pvpStops) do
    ToDo.TaskFilters.AddStop(stops, optionalStops, stop, "pvpQuests")
  end
  missing = missing + pvpMissing
  for _, row in ipairs(pvpUnmapped or {}) do unmappedRows[#unmappedRows + 1] = row end
  local flightData = { stops = {}, missing = 0, unmapped = {} }
  if FlightPathsEnabled() then
    local flightError
    flightData, flightError = ToDo.RouteSourceCache.Get("flightPaths", sourceRefreshes,
      "Flight paths", function()
        local collected, missingCount, warning, unmapped = CollectFlightPathStops(api)
        if type(collected) ~= "table" then
          return nil, warning or "Flight-path source data is unavailable."
        end
        return {
          stops = collected,
          missing = missingCount or 0,
          warning = warning,
          unmapped = unmapped or {},
        }
      end, function(data)
        return string.format("%d stops", #data.stops)
      end)
    if not flightData then
      SetNoRouteStatus(flightError)
      return "failed"
    end
  end
  local flightStops, flightMissing, flightWarning, flightUnmapped =
    flightData.stops, flightData.missing, flightData.warning, flightData.unmapped
  for _, stop in ipairs(flightStops) do
    local sourceID = FlightPathSourceID(stop)
    if sourceID then ToDo.TaskFilters.AddStop(stops, optionalStops, stop, sourceID) end
  end
  missing = missing + flightMissing
  for _, row in ipairs(flightUnmapped or {}) do unmappedRows[#unmappedRows + 1] = row end
  if flightWarning then
    AddUnmapped(unmappedRows, "Flight paths", "Flight-path source", flightWarning)
  end
  local skillData = { stops = {}, missing = 0, unmapped = {} }
  if SkillSourcesEnabled() then
    local skillError
    skillData, skillError = ToDo.RouteSourceCache.Get("skillUpgrades", sourceRefreshes,
      "Skill upgrades", function()
        local collected, missingCount, warning, unmapped = CollectSkillStops(
          api, nil, nil, nil, goalEvaluation.active)
        if type(collected) ~= "table" then
          return nil, warning or "Skill source data is unavailable."
        end
        return {
          stops = collected,
          missing = missingCount or 0,
          warning = warning,
          unmapped = unmapped or {},
        }
      end, function(data)
        return string.format("%d stops", #data.stops)
      end)
    if not skillData then
      SetNoRouteStatus(skillError)
      return "failed"
    end
  end
  local skillStops, skillMissing, skillWarning, skillUnmapped =
    skillData.stops, skillData.missing, skillData.warning, skillData.unmapped
  for _, stop in ipairs(skillStops) do
    ToDo.TaskFilters.AddStop(stops, optionalStops, stop, "skillUpgrades")
  end
  missing = missing + skillMissing
  for _, row in ipairs(skillUnmapped or {}) do unmappedRows[#unmappedRows + 1] = row end
  if skillWarning and #(skillUnmapped or {}) == 0 then
    AddUnmapped(unmappedRows, "Skill tasks", "Skill source", skillWarning)
  end
  local bookTurnIns, bookWarning
  if ToDo.TaskFilters.IsEnabled("books")
    and (db.taskFilters.bookPickups or db.taskFilters.bookTurnIns) then
    local bookSources = ToDo.BookSources
    if type(bookSources) == "table" and type(bookSources.CollectStops) == "function" then
      local bookData, reason = ToDo.RouteSourceCache.Get("books", sourceRefreshes,
        "Books", function()
          local pickups, turnIns, stats, warning, unmapped =
            bookSources.CollectStops(api,
            db.taskFilters.bookPickups == true, db.taskFilters.bookTurnIns == true, nil,
            false)
          return {
            pickups = pickups or {},
            turnIns = turnIns or {},
            stats = stats,
            warning = warning,
            unmapped = unmapped or {},
          }
        end, function(data)
          return string.format("%d pickup stops, %d turn-in tasks", #data.pickups,
            data.stats and data.stats.turnInCount
              or #data.turnIns)
        end)
      if not bookData then
        bookWarning = reason or "The OneForAll book source could not be refreshed."
      else
        bookTurnIns, bookWarning = bookData.turnIns, bookData.warning
        for _, row in ipairs(bookData.unmapped) do
          AddUnmapped(unmappedRows, row.source or "Books",
            row.title or "Library book", row.reason or "The book task could not be mapped.",
            row.task)
        end
        if db.taskFilters.bookPickups then
          for _, stop in ipairs(bookData.pickups) do
            ToDo.TaskFilters.AddStop(stops, optionalStops, stop, "books")
          end
        end
        for _, stop in ipairs(bookTurnIns) do
          ToDo.TaskFilters.AddStop(stops, optionalStops, stop, "books")
        end
      end
    else
      bookWarning = "ToDo Tracker's OneForAll book source is unavailable."
      AddUnmapped(unmappedRows, "Books", "Book source", bookWarning)
    end
  end
  local availableQuestWarning
  if ToDo.TaskFilters.IsEnabled("availableQuests")
    and ToDo.TaskFilters.HasAvailableQuestCategories() then
    local availableAnchorSignature = ToDo.RouteSourceCache.AnchorSignature(stops)
    local availableSourceRefreshes =
      ToDo.RouteSourceCache.IncludeAvailableQuestsForAnchorChanges(sourceRefreshes, stops)
    local availableData, reason = ToDo.RouteSourceCache.Get("availableQuests",
      availableSourceRefreshes,
      "Available quests", function()
        local availableStops, _, warning = ToDo.AvailableQuest.CollectStops(
          api, stops, nil, true,
          false, ToDo.AvailableQuest.SelectedCategories(), "Available quests")
        if type(availableStops) ~= "table" then
          return nil, warning or "Available-quest source data is unavailable."
        end
        return {
          stops = availableStops,
          warning = warning,
          anchorSignature = availableAnchorSignature,
        }
      end, function(data)
        return string.format("%d stops", #data.stops)
      end)
    if not availableData then
      availableQuestWarning = reason or "Available-quest source data is unavailable."
    end
    for _, stop in ipairs(availableData and availableData.stops or {}) do
      ToDo.TaskFilters.AddStop(stops, optionalStops, stop, "availableQuests")
    end
    if availableData and availableData.warning then
      availableQuestWarning = availableData.warning
    end
  end
  local optionalStopsWarning
  local availablePickups = {}
  for _, stop in ipairs(stops) do
    if stop.kind == "availableQuest" then
      availablePickups[#availablePickups + 1] = stop
    end
  end
  do
    local plannedStops, _, planningWarning, plannedUnmapped =
      ToDo.AvailableQuest.AttachFutureStages(api, availablePickups, YieldRouteBuild,
        ToDo.AvailableQuest.projection, stops)
    if type(plannedStops) == "table" then
      for _, stop in ipairs(plannedStops) do
        if stop.futureQuestStage then stops[#stops + 1] = stop end
      end
      for _, row in ipairs(plannedUnmapped or {}) do
        unmappedRows[#unmappedRows + 1] = row
      end
      if planningWarning then
        availableQuestWarning = availableQuestWarning
          and (availableQuestWarning .. " " .. planningWarning) or planningWarning
      end
    elseif planningWarning then
      availableQuestWarning = availableQuestWarning
        and (availableQuestWarning .. " " .. planningWarning) or planningWarning
    end
  end
  if availableQuestWarning then
    AddUnmapped(unmappedRows, "Available quests", "Available quest source",
      availableQuestWarning)
  end
  local goalQuestDiscovery
  if goalEvaluation.active then
    local discovery, discoveryError =
      ToDo.GoalQuestDiscovery.Configure(api, stops, goalState, goalPlan,
        ToDo.AvailableQuest.projection)
    if discoveryError then
      SetNoRouteStatus("Goal-directed quest discovery could not initialize: "
        .. tostring(discoveryError))
      return "failed"
    end
    goalQuestDiscovery = discovery
    if goalQuestDiscovery and availableQuestWarning then
      goalQuestDiscovery.initialWarning = availableQuestWarning
    end
  end
  if goalEvaluation.active then
    stops, goalEvaluation = ToDo.GoalPlanner.FilterStops(stops, goalPlan,
      goalState, goalQuestDiscovery and goalQuestDiscovery.relevantQuestIDs)
  end
  for index = #unmappedRows + 1, missing do
    AddUnmapped(unmappedRows, "Other tasks", "Unmapped source task",
      "The source returned no more specific task name or mapping reason.")
  end
  stops, optionalStops = ToDo.RouteOrdering.PruneBlockedPrerequisiteStops(stops)
  for _, blocked in ipairs(optionalStops) do
    local stop = blocked.stop
    AddUnmapped(unmappedRows, "Ordering prerequisites",
      stop.questTitle or stop.objectiveText or stop.name or stop.routeKey or "Blocked route task",
      "This task was omitted because required route task(s) are unavailable: "
        .. (#blocked.missingKeys > 0 and table.concat(blocked.missingKeys, ", ") or "none")
        .. "; blocked by unresolved prerequisites: "
        .. (#blocked.blockedKeys > 0 and table.concat(blocked.blockedKeys, ", ") or "none")
        .. ".",
      stop)
  end
  unmappedGroups = GroupUnmappedRows(unmappedRows)
  local unmappedCount = CountUnmappedRows(unmappedGroups)
  ToDo._routeBuildDiagnostics = {
    collectedTaskCount = #stops,
    collectedObjectiveTaskCount = CountStopsOfKind(stops, "objective")
      + CountStopsOfKind(stops, "dungeonEntry"),
    unmappedTaskCount = unmappedCount,
    unmappedObjectiveTaskCount = 0,
    unmappedBySource = {},
    blockedPrerequisiteTaskCount = #optionalStops,
  }
  for _, group in ipairs(unmappedGroups) do
    ToDo._routeBuildDiagnostics.unmappedBySource[group.title] = #group.items
    for _, row in ipairs(group.items or {}) do
      if type(row.task) == "table" and row.task.kind == "objective" then
        ToDo._routeBuildDiagnostics.unmappedObjectiveTaskCount =
          ToDo._routeBuildDiagnostics.unmappedObjectiveTaskCount + 1
      end
    end
  end
  local playerPoint, routePlanningInputSignature
  local effectiveRouteObjective = ToDo.GoalPlanner.RecommendedRouteObjective(
    goalPlan, db and db.routeObjective, goalState)
  local initialXPState
  if #stops > 0 then
    local playerPositionOK
    playerPositionOK, playerPoint = pcall(RouteGeometry.Player)
    if not playerPositionOK then
      SetNoRouteStatus("Route ordering could not read local player coordinates: "
        .. tostring(playerPoint))
      return "failed"
    elseif not HasWorldPoint(playerPoint) then
      SetNoRouteStatus("Route ordering requires valid world coordinates for the current player position.")
      return "failed"
    end
    if ToDo.RouteObjective.Normalize(effectiveRouteObjective)
      == ToDo.RouteObjective.XP_PER_TRAVEL_TIME
      and type(ToDo.QuestXPProjection) == "table"
      and type(ToDo.QuestXPProjection.FromClient) == "function" then
      initialXPState = goalState.xpState
        or ToDo.QuestXPProjection.FromClient(ToDo.Ports.Get("wow"))
    end
    if goalQuestDiscovery and not initialXPState then
      local projection = ToDo.QuestXPProjection
      if type(projection) ~= "table" or type(projection.FromClient) ~= "function" then
        SetNoRouteStatus("Goal-directed quest discovery requires XP projection to detect level unlocks.")
        return "failed"
      end
      local xpOK, xpState, xpError =
        pcall(projection.FromClient, ToDo.Ports.Get("wow"))
      if not xpOK or type(xpState) ~= "table" then
        SetNoRouteStatus("Goal-directed quest discovery could not capture XP: "
          .. tostring(xpOK and xpError or xpState))
        return "failed"
      end
      initialXPState = xpState
    end
    local walkRefinement = type(ToDo.WalkRouteRefinement) == "table"
      and ToDo.WalkRouteRefinement.NormalizeSettings(db and db.experimentalWalkRefinement)
      or {}
    routePlanningInputSignature =
      ToDo.RouteEventTraceState.RoutePlanningInputSignature({
        origin = playerPoint,
        routeObjective = ToDo.RouteObjective.Normalize(effectiveRouteObjective),
        hearthstoneDestination = db and db.hearthstoneDestination,
        walkRefinement = walkRefinement,
        xpState = initialXPState,
      })
  end
  local comparisonStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
  local routeDecision, routeDecisionReason
  if goalEvaluation.active then
    routeDecision, routeDecisionReason = "rebuild", "active goal plan"
  elseif #stops > 0 then
    routeDecision, routeDecisionReason =
      ToDo.RouteEventTraceState.RouteRefreshDecision(previousRouteSteps, stops,
        previousRouteSteps.routePlanningInputSignature,
        routePlanningInputSignature, forceRebuild)
  else
    routeDecision, routeDecisionReason = "rebuild", "no route tasks remain"
  end
  if routeDecision == "unchanged" then
    local candidatesByKey = {}
    for _, stop in ipairs(stops) do
      local key = ToDo.RouteEventTraceState.RouteItemKey(stop)
      local matches = candidatesByKey[key]
      if not matches then
        matches = {}
        candidatesByKey[key] = matches
      end
      matches[#matches + 1] = stop
    end
    local refreshedSteps = {}
    for _, previousStep in ipairs(previousRouteSteps) do
      local matches = candidatesByKey[ToDo.RouteEventTraceState.RouteItemKey(previousStep)]
      local refreshedStep = matches and table.remove(matches, 1)
      if refreshedStep then
        refreshedStep.point = previousStep.point
        refreshedSteps[#refreshedSteps + 1] = refreshedStep
      end
    end
    for key, value in pairs(previousRouteSteps) do
      if type(key) ~= "number" then refreshedSteps[key] = value end
    end
    refreshedSteps.routePlanningInputSignature = routePlanningInputSignature
    ToDo.RouteEventTraceState.RecordBuildTiming("compareMs", comparisonStartedAt)
    routeSteps = refreshedSteps
    if frame then frame:Render() end
    SetStatus("Task sources and route inputs are unchanged. Keeping the current route.")
    return "unchanged"
  end
  ToDo.RouteEventTraceState.RecordBuildTiming("compareMs", comparisonStartedAt)
  routeSteps = {}
  activeStepIndex = nil
  routeTravelTime = nil
  ToDo.RouteOrdering.TravelPath = nil
  ToDo.RouteOrdering.TravelLegCache = nil
  ToDo.RouteOrdering.TaskEdges = nil
  mapWiseRouteGeneration = mapWiseRouteGeneration + 1
  if #stops == 0 then
    if frame then frame:Render() end
    local _, displayWarning = ClearToDoRouteDisplays()
    local message
    if skillWarning or flightWarning or availableQuestWarning or optionalStopsWarning or bookWarning then
      local warnings = {}
      if skillWarning then warnings[#warnings + 1] = skillWarning end
      if flightWarning then warnings[#warnings + 1] = flightWarning end
      if availableQuestWarning then warnings[#warnings + 1] = availableQuestWarning end
      if optionalStopsWarning then warnings[#warnings + 1] = optionalStopsWarning end
      if bookWarning then warnings[#warnings + 1] = bookWarning end
      if unmappedCount > 0 then
        warnings[#warnings + 1] = string.format(
          "%d tasks could not be mapped. Expand Unmapped Tasks for details.", unmappedCount)
      end
      message = table.concat(warnings, " ")
    elseif unmappedCount > 0 then
      message = string.format(
        "No routeable tasks. %d tasks could not be mapped. Expand Unmapped Tasks for details.",
        unmappedCount)
    else
      message = "No tasks matching the selected filters were found."
    end
    if goalEvaluation.active then
      message = "No currently available route tasks match the selected goals. "
        .. "Enable the matching task sources; newly eligible quests are discovered "
        .. "after simulated hand-ins and level-ups."
    end
    if goalState.captureWarning then
      message = message .. " Goal progress warning: " .. goalState.captureWarning
    end
    local filterSummary = QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown, pvpUnclassified)
    if filterSummary ~= "" then message = message .. " " .. filterSummary end
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    if headless then ToDo._headlessRouteBuildStatus = message
    else SetStatus(message) end
    return "cleared"
  end

  if not headless then
    RouteBuildLog("Route rebuild", string.format(
      "Started (reason=%s; trigger=%s; generation=%d).",
      tostring(routeDecisionReason), tostring(trigger or "Manual build"), buildGeneration))
  end
  YieldRouteBuild(string.format("Optimizing order for %d route stops...", #stops))
  local usedTwoOpt, orderingError, routeWalkingTime, localTravelPath, deferredQuestStops
  local orderStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
  routeSteps, usedTwoOpt, routeTravelTime, orderingError, routeWalkingTime, localTravelPath,
    deferredQuestStops =
    OrderStops(stops, playerPoint, planner, nil, nil, nil, nil, nil,
      effectiveRouteObjective, initialXPState)
  ToDo.RouteEventTraceState.RecordBuildTiming("orderMs", orderStartedAt)
  ToDo.RouteOrdering.TravelPath = localTravelPath
  ToDo.RouteOrdering.TravelLegCache = nil
  if not routeSteps then
    SetNoRouteStatus("Route ordering failed: " .. tostring(orderingError))
    return "failed"
  end
  ToDo._routeBuildDiagnostics.orderedTaskCount = #routeSteps
  ToDo._routeBuildDiagnostics.orderedObjectiveTaskCount =
    CountStopsOfKind(routeSteps, "objective") + CountStopsOfKind(routeSteps, "dungeonEntry")
  local goalSearchInfo
  if goalEvaluation.active then
    local searched, searchInfo, searchError = ToDo.GoalPlanner.SearchRoute(
      routeSteps, goalPlan, goalState, playerPoint, routeTravelTime,
      {
        initialXPState = initialXPState,
        maxStops = 96,
        initialDiscoveryWarning = goalQuestDiscovery
          and goalQuestDiscovery.initialWarning,
        hearthstoneAvailable = routeSteps.hearthstoneAvailable,
        hearthstoneDestination = routeSteps.hearthstoneDestination,
        initialAvailability = goalQuestDiscovery
          and goalQuestDiscovery.initialAvailability,
        discoverStops = goalQuestDiscovery and goalQuestDiscovery.discoverStops,
        onProgress = function(expanded)
          YieldRouteBuild(string.format("Searching goal states (%d explored)...", expanded))
        end,
      })
    if searched then
      routeSteps = searched
      goalSearchInfo = searchInfo
    elseif searchInfo and searchInfo.status == "limit" then
      local fallback, fallbackEvaluation, fallbackError =
        ToDo.GoalPlanner.TrimRoute(routeSteps, goalPlan, goalState, initialXPState)
      if fallbackError or not fallbackEvaluation.complete then
        SetNoRouteStatus("Goal-directed search reached its bound and the ordered fallback "
          .. "could not verify the goals: " .. tostring(fallbackError or searchError)
          .. (searchInfo.discoveryWarning and (" " .. searchInfo.discoveryWarning) or ""))
        return "failed"
      end
      routeSteps = fallback
      searchInfo.fallback = true
      searchInfo.warning = searchError
      goalSearchInfo = searchInfo
      routeSteps.goalSearch = searchInfo
    elseif searchInfo and searchInfo.status == "discoveryFailed" then
      SetNoRouteStatus("Goal-directed quest discovery could not verify the level goal: "
        .. tostring(searchError or "Quest availability data is incomplete.")
        .. (searchInfo.discoveryWarning and (" " .. searchInfo.discoveryWarning) or ""))
      return "failed"
    else
      SetNoRouteStatus("Goal-directed search failed: "
        .. tostring(searchError or "No feasible task sequence was found.")
        .. (searchInfo and searchInfo.discoveryWarning
          and (" " .. searchInfo.discoveryWarning) or ""))
      return "failed"
    end
  end
  if goalEvaluation.active then
    local trimmed, finalEvaluation, trimError = ToDo.GoalPlanner.TrimRoute(
      routeSteps, goalPlan, goalState, initialXPState)
    if trimError then
      SetNoRouteStatus("Goal-aware route could not be verified: " .. tostring(trimError))
      return "failed"
    end
    routeSteps = trimmed
    goalEvaluation = finalEvaluation
    routeSteps.goalEvaluation = finalEvaluation
    routeSteps.goalReached = finalEvaluation.complete
    routeSteps.goalCaptureWarning = goalState.captureWarning
    routeSteps.goalSearch = goalSearchInfo or routeSteps.goalSearch
  end
  routeSteps.routePlanningInputSignature = routePlanningInputSignature
  for _, stop in ipairs(deferredQuestStops or {}) do
    AddUnmapped(unmappedRows, "Quest log capacity", stop.questTitle,
      string.format("The quest log is full (%d/%d). Turn in an active quest to free a slot before picking this up.",
        ToDo.ActionState.MAX_QUEST_LOG_SIZE, ToDo.ActionState.MAX_QUEST_LOG_SIZE),
      stop)
  end
  if #(deferredQuestStops or {}) > 0 then
    local count = #deferredQuestStops
    questCapacityWarning = string.format(
      "%d available quest pickup%s deferred because the quest log is full. Turn in an active quest to free space.",
      count, count == 1 and " was" or "s were")
    unmappedGroups = GroupUnmappedRows(unmappedRows)
    unmappedCount = CountUnmappedRows(unmappedGroups)
  end
  if #routeSteps == 0 then
    routeTravelTime = nil
    ToDo.RouteOrdering.TravelPath = nil
    local displayWarning
    if not headless then
      local _, warning = ClearToDoRouteDisplays()
      displayWarning = warning
    end
    if frame then frame:Render() end
    local message = questCapacityWarning or "No routeable tasks were found."
    if unmappedCount > 0 then
      message = message .. string.format(
        " %d tasks are not in the route; expand Tasks Not in Route for details.",
        unmappedCount)
    end
    for _, warning in ipairs({
      skillWarning, flightWarning, availableQuestWarning, optionalStopsWarning, bookWarning,
    }) do
      if warning then message = message .. " " .. warning end
    end
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    SetStatus(message)
    return "cleared"
  end
  ToDo._routeBuildDiagnostics.finalRouteTaskCount = #routeSteps
  ToDo._routeBuildDiagnostics.finalRouteObjectiveTaskCount =
    CountStopsOfKind(routeSteps, "objective") + CountStopsOfKind(routeSteps, "dungeonEntry")
  ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
    routeSteps, routeTravelTime, db and db.hearthstoneDestination)
  local refinementSettings = db and db.experimentalWalkRefinement
  local started, message = true, ""
  if not headless then
    frame:Render()
    YieldRouteBuild("Activating route displays for the first task...")
    local routeDisplayStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    started, message = RouteToStep(1)
    RouteBuildLog("Route display timing", string.format(
      "Initial navigation setup took %.1f ms (activated=%s).",
      math.max(0, ToDo.RouteEventTraceState.NowMilliseconds() - routeDisplayStartedAt),
      tostring(started == true)))
  end
  local objectiveCount, dungeonEntryCount, turnInCount, flightCount,
    availableQuestCount, skillCount = 0, 0, 0, 0, 0, 0
  local bookPickupCount, bookTurnInCount = 0, 0
  for _, step in ipairs(routeSteps) do
    if step.kind == "turnin" then turnInCount = turnInCount + 1
    elseif step.kind == "objective" then objectiveCount = objectiveCount + 1
    elseif step.kind == "dungeonEntry" then dungeonEntryCount = dungeonEntryCount + 1
    elseif step.kind == "flightPath" then flightCount = flightCount + 1
    elseif step.kind == "availableQuest" then availableQuestCount = availableQuestCount + 1
    elseif step.kind == "bookPickup" then bookPickupCount = bookPickupCount + 1
    elseif step.kind == "bookTurnIn" then bookTurnInCount = bookTurnInCount + #(step.bookTasks or {})
    else skillCount = skillCount + 1 end
  end
  if not started then message = message .. " The ordered objective list is still available below." end
  if started then
    local xpObjective = routeSteps.routeObjective
      == ToDo.RouteObjective.XP_PER_TRAVEL_TIME
    local ordering = usedTwoOpt and (xpObjective
        and "2-opt improved the estimated XP-per-time order."
        or "2-opt improved the estimated travel-time order.")
      or #routeSteps > TWO_OPT_STOP_LIMIT and (xpObjective
        and "Large list; using greedy order without XP-per-time improvement."
        or "Large list; using greedy travel-time order without 2-opt.")
      or xpObjective and "Using greedy order with XP-per-time improvement."
      or "Using greedy travel-time order."
    if goalSearchInfo then
      ordering = goalSearchInfo.fallback
        and "Using the verified ordered-route fallback."
        or "Using the bounded goal-directed search order."
    end
    message = string.format("Built %d steps (%d objectives, %d dungeon entries, %d turn-ins, %d flight paths, %d available quests, %d book pickups, %d book turn-ins, %d skill tasks). %s %s Use Nav to route to a task.",
      #routeSteps, objectiveCount, dungeonEntryCount, turnInCount, flightCount, availableQuestCount,
      bookPickupCount, bookTurnInCount, skillCount, ordering, message)
    if goalSearchInfo then
      if goalSearchInfo.fallback then
        message = message .. " Goal search reached its bound; the displayed fallback route was verified to satisfy the goals."
      else
        message = message .. string.format(
          " Goal search found a shortest estimated-time sequence among %d candidate tasks after exploring %d states.",
          goalSearchInfo.candidateCount or 0, goalSearchInfo.expandedStates or 0)
        if (goalSearchInfo.discoveredQuestCount or 0) > 0 then
          message = message .. string.format(" It discovered %d newly eligible Questie quests.",
            goalSearchInfo.discoveredQuestCount)
        end
        if goalSearchInfo.discoveryWarning then
          message = message .. " Questie discovery warning: "
            .. goalSearchInfo.discoveryWarning
        end
      end
    end
    if Number(routeSteps.projectedRouteXP) and Number(routeSteps.xpPerEstimatedHour) then
      message = message .. string.format(
        " Projected route XP: %d (%d from quest turn-ins, %d estimated from mobs) at %.0f XP per estimated hour (%.0f min travel + %.0f min activity).",
        routeSteps.projectedRouteXP, routeSteps.projectedQuestXP or 0,
        routeSteps.projectedMobXP or 0, routeSteps.xpPerEstimatedHour,
        routeSteps.estimatedTravelSeconds / 60, routeSteps.estimatedTaskSeconds / 60)
      if routeSteps.approximateTaskCounts > 0 then
        message = message .. string.format(
          " %d activity estimate%s approximate because objective counts or progress were unavailable.",
          routeSteps.approximateTaskCounts,
          routeSteps.approximateTaskCounts == 1 and " is" or "s are")
      end
      if goalEvaluation.active then
        message = message .. (goalEvaluation.complete
          and " The selected goal plan is reached."
          or " The current route does not yet satisfy every selected goal.")
        if effectiveRouteObjective ~= ToDo.RouteObjective.Normalize(db.routeObjective) then
          message = message .. " Level goals use XP-per-estimated-time ordering."
        end
      end
      if goalState.captureWarning then
        message = message .. " Goal progress warning: " .. goalState.captureWarning
      end
    end
  end
  if partial then
    message = message .. " Some quests may be omitted; expand collapsed quest-log sections."
  end
  if unmappedCount > 0 then
    if #(deferredQuestStops or {}) > 0 then
      message = message .. string.format(
        " %d tasks are not in the route; deferred quest pickups and other details are under Tasks Not in Route.",
        unmappedCount)
    else
      message = message .. string.format(
        " %d tasks remain unmapped; dungeon objectives appear after their entry steps in the route, and other details are under Unmapped Tasks.",
        unmappedCount)
    end
  end
  if questCapacityWarning then message = message .. " " .. questCapacityWarning end
  local filterSummary = QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown, pvpUnclassified)
  if filterSummary ~= "" then message = message .. " " .. filterSummary end
  if skillWarning then message = message .. " " .. skillWarning end
  if bookWarning then message = message .. " " .. bookWarning end
  if flightWarning then message = message .. " " .. flightWarning end
  if availableQuestWarning then message = message .. " " .. availableQuestWarning end
  if optionalStopsWarning then message = message .. " " .. optionalStopsWarning end
  if not headless and refinementSettings and refinementSettings.enabled == true then
    local started, refinementError = StartBackgroundWalkRefinement(
      routeSteps, playerPoint, planner, routeTravelTime, routeWalkingTime,
      refinementSettings, buildGeneration)
    if started then
      message = message .. " Experimental MapWise walking refinement is running in the background."
    else
      message = message .. " Experimental MapWise walking refinement was skipped: "
        .. tostring(refinementError)
    end
  end
  if headless then ToDo._headlessRouteBuildStatus = message
  else SetStatus(message) end
  local goalWindow = ToDo.GoalUI.frame
  if goalWindow and goalWindow:IsShown() and ToDo.GoalUI.Render then
    ToDo.GoalUI.Render()
  end
  return "rebuilt"
end

function ToDo.RouteAnalysis.BuildSnapshot(settings)
  local selectedSettings = settings
  if selectedSettings == nil then selectedSettings = FlowUpPlannerDB end
  if selectedSettings ~= nil then
    selectedSettings = ToDo.RouteSourceCache.Clone(selectedSettings)
  end
  local previousState = {
    savedVariables = FlowUpPlannerDB,
    db = db,
    routeSteps = routeSteps,
    activeStepIndex = activeStepIndex,
    routeTravelTime = routeTravelTime,
    availableQuestProjection = ToDo.AvailableQuest.projection,
    unmappedGroups = unmappedGroups,
    routeBuildDiagnostics = ToDo._routeBuildDiagnostics,
    autoRouteEnabled = autoRouteEnabled,
    mapWiseRouteGeneration = mapWiseRouteGeneration,
    sourceCacheValues = ToDo.RouteSourceCache.values,
    sourceCachePending = ToDo.RouteSourceCache.pending,
    travelPath = ToDo.RouteOrdering.TravelPath,
    travelLegCache = ToDo.RouteOrdering.TravelLegCache,
    taskEdges = ToDo.RouteOrdering.TaskEdges,
    headlessRouteBuild = ToDo._headlessRouteBuild,
    headlessRouteBuildStatus = ToDo._headlessRouteBuildStatus,
  }
  local initialized, settingsError = ToDo.RouteAnalysis.InitializeSavedVariables(selectedSettings)
  if not initialized then return nil, settingsError end

  local function restorePreviousState()
    FlowUpPlannerDB = previousState.savedVariables
    db = previousState.db
    routeSteps = previousState.routeSteps
    activeStepIndex = previousState.activeStepIndex
    routeTravelTime = previousState.routeTravelTime
    ToDo.AvailableQuest.projection = previousState.availableQuestProjection
    unmappedGroups = previousState.unmappedGroups
    ToDo._routeBuildDiagnostics = previousState.routeBuildDiagnostics
    autoRouteEnabled = previousState.autoRouteEnabled
    mapWiseRouteGeneration = previousState.mapWiseRouteGeneration
    ToDo.RouteSourceCache.values = previousState.sourceCacheValues
    ToDo.RouteSourceCache.pending = previousState.sourceCachePending
    ToDo.RouteOrdering.TravelPath = previousState.travelPath
    ToDo.RouteOrdering.TravelLegCache = previousState.travelLegCache
    ToDo.RouteOrdering.TaskEdges = previousState.taskEdges
    ToDo._headlessRouteBuild = previousState.headlessRouteBuild
    ToDo._headlessRouteBuildStatus = previousState.headlessRouteBuildStatus
  end

  ToDo.RouteSourceCache.values = {}
  ToDo.RouteSourceCache.pending = {}
  routeSteps = {}
  activeStepIndex = nil
  routeTravelTime = nil
  ToDo.AvailableQuest.projection = {}
  unmappedGroups = {}
  ToDo._routeBuildDiagnostics = {}
  ToDo.RouteOrdering.TravelPath = nil
  ToDo.RouteOrdering.TravelLegCache = nil
  ToDo.RouteOrdering.TaskEdges = nil
  ToDo._headlessRouteBuild = true
  ToDo._headlessRouteBuildStatus = nil

  local worker = coroutine.create(function()
    return BuildRouteNow(true, 0, nil, true)
  end)
  local status
  while true do
    local success, result = coroutine.resume(worker)
    if not success then
      restorePreviousState()
      return nil, tostring(result)
    end
    if coroutine.status(worker) == "dead" then
      status = result
      break
    end
  end

  local route = {}
  for _, step in ipairs(routeSteps) do
    route[#route + 1] = ToDo.RouteSourceCache.Clone(step)
  end
  local unmapped = ToDo.RouteSourceCache.Clone(unmappedGroups)
  local summary = {
    routeTaskCount = #route,
    unmappedTaskCount = CountUnmappedRows(unmappedGroups),
    collectedTaskCount = ToDo._routeBuildDiagnostics.collectedTaskCount or 0,
    collectedObjectiveTaskCount = ToDo._routeBuildDiagnostics.collectedObjectiveTaskCount or 0,
    orderedTaskCount = ToDo._routeBuildDiagnostics.orderedTaskCount or 0,
    orderedObjectiveTaskCount = ToDo._routeBuildDiagnostics.orderedObjectiveTaskCount or 0,
    finalRouteTaskCount = ToDo._routeBuildDiagnostics.finalRouteTaskCount or 0,
    finalRouteObjectiveTaskCount =
      ToDo._routeBuildDiagnostics.finalRouteObjectiveTaskCount or 0,
    unmappedObjectiveTaskCount =
      ToDo._routeBuildDiagnostics.unmappedObjectiveTaskCount or 0,
    unmappedBySource = ToDo._routeBuildDiagnostics.unmappedBySource or {},
    routeObjective = routeSteps.routeObjective or db.routeObjective,
    projectedRouteXP = routeSteps.projectedRouteXP,
    projectedQuestXP = routeSteps.projectedQuestXP,
    projectedMobXP = routeSteps.projectedMobXP,
    estimatedTravelSeconds = routeSteps.estimatedTravelSeconds,
    estimatedTaskSeconds = routeSteps.estimatedTaskSeconds,
    xpPerEstimatedHour = routeSteps.xpPerEstimatedHour,
    approximateTaskCounts = routeSteps.approximateTaskCounts,
  }
  local reportSettings = ToDo.RouteSourceCache.Clone(db)
  reportSettings.routeBuildLog = nil
  reportSettings.routeDisplays = nil
  local snapshot = {
    status = status,
    message = ToDo._headlessRouteBuildStatus,
    route = route,
    unmapped = unmapped,
    summary = summary,
    settings = reportSettings,
  }
  restorePreviousState()
  return snapshot
end

BuildRoute = function(fromRefresh, forceRebuild, trigger)
  if forceRebuild == nil then forceRebuild = fromRefresh ~= true end
  trigger = type(trigger) == "string" and trigger ~= "" and trigger
    or fromRefresh == true and "Automatic refresh" or "Manual build"
  CancelBackgroundWalkRefinement()
  if frame.buildingRoute then
    if fromRefresh then
      routeBuildLifecycle:QueueRefresh(forceRebuild, trigger)
    end
    return
  end

  if ToDo.Ports.InCombat() then
    frame.routeBuildPendingForCombat = true
    if fromRefresh ~= true then
      frame.routeBuildPendingManual = true
    elseif forceRebuild then
      frame.routeBuildPendingForce = true
    end
    frame.routeBuildPendingTrigger = trigger
    SetStatus("Route rebuild queued until combat ends.")
    return
  end

  if not QuestieReadyForSelectedSources() then
    SetStatus("Questie is still initializing. Build the route again once Questie is ready.")
    RouteBuildLog(trigger, "Route not rebuilt (Questie is still initializing)")
    return
  end

  if fromRefresh == true then
    local triggerSourceRefreshes = ToDo.RouteEventPolicy.SourcesToRefresh(
      trigger, routeRefreshCoordinator.enabled())
    if triggerSourceRefreshes ~= nil then
      ToDo.RouteSourceCache.Queue(triggerSourceRefreshes)
    end
  end
  local queuedSourceRefreshes = ToDo.RouteSourceCache.Take()
  local sourceRefreshes = fromRefresh == true and queuedSourceRefreshes or nil
  local previousRouteSignature = ToDo.RouteEventTraceState.RouteSignature(routeSteps)
  local buildEventTraces = ToDo.RouteEventTraceState.pending
  ToDo.RouteEventTraceState.pending = {}
  local buildTrace
  if #buildEventTraces > 0 then
    buildTrace = {
      events = buildEventTraces,
      sourceTimings = {},
      compareMs = 0,
      orderMs = 0,
    }
  end
  ToDo.RouteEventTraceState.active = buildTrace
  local buildGeneration = routeBuildLifecycle:BeginBuild(fromRefresh == true)
  local buildStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
  local startDetails = ToDo.RouteEventDiagnostics.FormatBuildStart(
    trigger, fromRefresh == true, forceRebuild, sourceRefreshes)
    :gsub("^Started %(", ""):gsub("%)$", "")
  RouteBuildLog("Route evaluation", string.format(
    "Started source refresh and route-state comparison (%s; generation=%d).",
    startDetails, buildGeneration))
  if sourceRefreshes == nil or next(sourceRefreshes) ~= nil then
    InvalidateSourceTaskCounts()
  end
  frame.buildingRoute = true
  if settingsFrame and settingsFrame.routeButton then
    settingsFrame.routeButton:Disable()
    settingsFrame.routeButton:SetText("Updating...")
  end
  RenderOpenWindows()
  SetStatus("Refreshing task sources and comparing route state...")

  local worker = coroutine.create(function()
    return BuildRouteNow(forceRebuild == true, buildGeneration, sourceRefreshes, false, trigger)
  end)
  local function finish(success, result)
    ToDo.RouteSourceCache.Finish(sourceRefreshes,
      success and result ~= "failed" and result ~= "cleared")
    if ToDo.WalkRouteRefinement
      and type(ToDo.WalkRouteRefinement.FinishRouteBuild) == "function" then
      ToDo.WalkRouteRefinement.FinishRouteBuild()
    end
    frame.buildingRoute = false
    frame.routeBuildResume = nil
    frame.routeBuildPausedForCombat = nil
    if settingsFrame and settingsFrame.routeButton then
      settingsFrame.routeButton:Enable()
      settingsFrame.routeButton:SetText("Build route")
    end
    if not success then
      routeSteps = {}
      activeStepIndex = nil
      routeTravelTime = nil
      ToDo.RouteOrdering.TravelPath = nil
      ToDo.RouteOrdering.TravelLegCache = nil
      ToDo.RouteOrdering.TaskEdges = nil
      unmappedGroups = {}
      local _, displayWarning = ClearToDoRouteDisplays()
      local errorText = tostring(result)
      local failureStatus = "Route evaluation failed: " .. errorText
      if displayWarning and displayWarning ~= "" then
        failureStatus = failureStatus .. " " .. displayWarning
      end
      SetStatus(failureStatus)
      local message = errorText
      if type(debug) == "table" and type(debug.traceback) == "function" then
        message = debug.traceback(worker, message)
      end
      ToDo.LogDiagnostic("Route build error", message)
      if type(geterrorhandler) == "function" then
        geterrorhandler()(message)
      end
      RouteBuildLog(trigger, "Route not rebuilt (build error)")
    elseif result == "unchanged" then
      RouteBuildLog(trigger, "Route unchanged (task sources and route inputs match)")
    elseif result == "cleared-no-sources" then
      RouteBuildLog(trigger, "Route cleared (no task sources enabled)")
    elseif result == "cleared" then
      RouteBuildLog(trigger, "Route cleared (no eligible tasks)")
    elseif result == "failed" then
      RouteBuildLog(trigger, "Route not rebuilt (route data unavailable)")
    else
      RouteBuildLog(trigger, "Route rebuilt")
    end
    local finalStatus = frame.status and frame.status:GetText()
    local progressStatus = frame.routeBuildProgressStatus
    frame.routeBuildProgressStatus = nil
    if success then
      if progressStatus and finalStatus == progressStatus then
        local completion = result == "rebuilt" and "The route is ready."
          or result == "unchanged" and "The route is unchanged."
          or (result == "cleared" or result == "cleared-no-sources")
            and "No routeable tasks were found."
          or result == "failed" and "Route data was unavailable."
          or "Route evaluation finished."
        SetStatus("Route evaluation finished. " .. completion)
      else
        SetStatus("Route evaluation finished. " .. tostring(finalStatus or ""))
      end
    end
    local buildFinishedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    RouteBuildLog("Route evaluation", string.format(
      "Finished in %.0f ms (trigger=%s, result=%s).",
      math.max(0, buildFinishedAt - buildStartedAt),
      tostring(trigger), success and tostring(result) or "failed"))
    if buildTrace then
      local sourceTotal = 0
      for _, timing in pairs(buildTrace.sourceTimings) do
        sourceTotal = sourceTotal + math.max(0, tonumber(timing.ms) or 0)
      end
      local buildDuration = math.max(0, buildFinishedAt - buildStartedAt)
      local compareDuration = math.max(0, buildTrace.compareMs or 0)
      local orderDuration = math.max(0, buildTrace.orderMs or 0)
      local otherDuration = math.max(0,
        buildDuration - sourceTotal - compareDuration - orderDuration)
      local routeChanged =
        ToDo.RouteEventTraceState.RouteSignature(routeSteps) ~= previousRouteSignature
      for _, trace in ipairs(buildTrace.events) do
        local eventDuration = math.max(0, tonumber(trace.handlerMs) or 0)
        local eventCompletedAt = trace.receivedAt + eventDuration
        ToDo.RouteEventTraceState.LogRouteTrace({
          event = trace.event,
          action = trace.action,
          sources = trace.sources,
          route = routeChanged and "changed" or "unchanged",
          sourceTimings = buildTrace.sourceTimings,
          timings = {
            event = eventDuration,
            wait = math.max(0, buildStartedAt - eventCompletedAt),
            sourceTotal = sourceTotal,
            compare = compareDuration,
            order = orderDuration,
            other = otherDuration,
            build = buildDuration,
            total = math.max(0, buildFinishedAt - trace.receivedAt),
          },
        })
      end
    end
    if ToDo.RouteEventTraceState.active == buildTrace then ToDo.RouteEventTraceState.active = nil end
    RenderOpenWindows()

    if routeRefreshCoordinator then routeRefreshCoordinator:AfterBuild() end
  end

  local function resume()
    if ToDo.Ports.InCombat() then
      frame.routeBuildPausedForCombat = true
      SetStatus("Route rebuild paused until combat ends.")
      return
    end
    routeBuildLifecycle:ResumeBuild()
    frame.routeBuildPausedForCombat = nil
    if ToDo.WalkRouteRefinement
      and type(ToDo.WalkRouteRefinement.BeforeRouteBuildResume) == "function" then
      ToDo.WalkRouteRefinement.BeforeRouteBuildResume()
    end
    local ok, result = coroutine.resume(worker)
    if not ok then
      finish(false, result)
    elseif coroutine.status(worker) == "dead" then
      finish(true, result)
    elseif not ToDo.Ports.After(0, resume) then
      resume()
    end
  end

  frame.routeBuildResume = resume
  if not ToDo.Ports.After(0, resume) then
    resume()
  end
end

ScheduleRouteRefresh = function(forceRebuild, trigger)
  if not routeRefreshCoordinator then
    error("Route refresh coordinator is unavailable.", 2)
  end
  if not ToDo.RouteAutoRebuild.IsEnabled() then
    routeBuildLifecycle:InvalidateRefresh()
    routeBuildLifecycle:TakePendingRefresh()
    RouteBuildLog(trigger or "Automatic refresh",
      "Route not rebuilt (automatic updates are off)")
    return false
  end
  return routeRefreshCoordinator:Schedule(forceRebuild, trigger)
end

routeRefreshCoordinator = ToDo.RouteRefreshCoordinator.New({
  lifecycle = routeBuildLifecycle,
  policy = ToDo.RouteEventPolicy,
  enabled = function()
    return {
      questSources = HasQuestSources(),
      questObjectives = ToDo.TaskFilters.IsEnabled("quests")
        or ToDo.TaskFilters.IsEnabled("turnIns"),
      pvpQuests = ToDo.TaskFilters.IsEnabled("pvpQuests"),
      availableQuests = ToDo.TaskFilters.IsEnabled("availableQuests")
        and ToDo.TaskFilters.HasAvailableQuestCategories(),
      bookPickups = ToDo.TaskFilters.IsEnabled("books")
        and db and db.taskFilters and db.taskFilters.bookPickups == true,
      safeBookZones = false,
      bookTurnIns = ToDo.TaskFilters.IsEnabled("books")
        and db and db.taskFilters and db.taskFilters.bookTurnIns == true,
      skills = SkillSourcesEnabled(),
      flightPaths = FlightPathsEnabled(),
      hasRouteSources = HasRouteSources(),
    }
  end,
  canRun = function()
    return frame ~= nil and ToDo.RouteAutoRebuild.CanRun()
  end,
  isBuilding = function() return frame and frame.buildingRoute == true end,
  build = function(forceRebuild, trigger)
    if ToDo.RouteAutoRebuild.CanRun() then
      BuildRoute(true, forceRebuild, trigger)
    end
  end,
  after = function(delay, callback) return ToDo.Ports.After(delay, callback) end,
  beforeSchedule = function() CancelBackgroundWalkRefinement() end,
  log = RouteBuildLog,
  delay = ROUTE_REFRESH_DEBOUNCE,
  nowMilliseconds = function() return ToDo.Ports.NowMilliseconds() end,
})

local function CycleQuestObjectiveFallback()
  if frame and frame.buildingRoute then return end
  local current = QuestObjectiveFallbackOption().id
  local nextIndex = 1
  for index, option in ipairs(QUEST_OBJECTIVE_FALLBACKS) do
    if option.id == current then
      nextIndex = index % #QUEST_OBJECTIVE_FALLBACKS + 1
      break
    end
  end
  db.questObjectiveFallback = QUEST_OBJECTIVE_FALLBACKS[nextIndex].id
  InvalidateSourceTaskCounts()
  RenderOpenWindows()
  if ToDo.RouteAutoRebuild.CanRun() and HasQuestSources() then
    SetStatus("Quest fallback changed. Updating the route...")
    ScheduleRouteRefresh(false, "Quest objective fallback changed")
  else
    SetStatus("Quest fallback changed. Build the route again to apply it.")
  end
end

ToDo.RouteAnalysis.BuildRoute = function()
  if type(BuildRoute) ~= "function" then
    return false, "Route building is unavailable."
  end
  BuildRoute(false, nil, "Task Explorer")
  return true
end

local function ApplyQuestLevelGap(edit)
  local current = db.goalPlan.constraints.questLevelGap
  local parsed = tonumber(edit:GetText())
  local value = Number(parsed) and NormalizeQuestLevelGap(parsed) or current
  local updated, reason = ToDo.GoalModel.SetQuestLevelGap(db.goalPlan, value)
  if not updated then
    edit:SetText(tostring(current))
    SetStatus(tostring(reason))
    edit:ClearFocus()
    return
  end
  local changed = value ~= current
  db.goalPlan = updated
  edit:SetText(tostring(value))
  edit:ClearFocus()
  if changed then InvalidateSourceTaskCounts() end
  UpdateHeader()
  if changed then RenderOpenWindows() end
  if changed then BuildRoute(false, nil, "Quest level constraint changed") end
end

ToDo.AvailableQuest.ApplyRadius = function(edit)
  if edit then edit:ClearFocus() end
  SetStatus("Optional task distance is no longer available.")
end

ToDo.QuestObjectiveProgress.ApplyClusterRadius = function(edit)
  local parsed = tonumber(edit:GetText())
  local current = db.questObjectiveClusterRadius
  local value = Number(parsed)
    and ToDo.QuestObjectiveProgress.NormalizeClusterRadius(parsed) or current
  local changed = value ~= current
  db.questObjectiveClusterRadius = value
  edit:SetText(tostring(value))
  edit:ClearFocus()
  if not changed then return end

  InvalidateSourceTaskCounts()
  RenderOpenWindows()
  local objectiveSourcesEnabled = ToDo.TaskFilters.IsEnabled("quests")
    or ToDo.TaskFilters.IsEnabled("pvpQuests")
  if ToDo.RouteAutoRebuild.CanRun() and objectiveSourcesEnabled then
    SetStatus("Objective cluster radius changed. Updating the route...")
    ScheduleRouteRefresh(false, "Objective cluster radius changed")
  elseif objectiveSourcesEnabled then
    SetStatus("Objective cluster radius saved. Build the route again to apply it.")
  end
end

ToDo.WalkRouteRefinement.ApplySettings = function(widget)
  if not db or not widget then return end
  if frame and frame.buildingRoute then
    RenderSettings()
    return
  end

  local current = ToDo.WalkRouteRefinement.NormalizeSettings(db.experimentalWalkRefinement)
  local updated = {}
  for key, value in pairs(current) do updated[key] = value end
  local key = widget.settingKey
  if key == "enabled" then
    updated.enabled = widget:GetChecked() == true
  elseif key and current[key] ~= nil then
    local value = tonumber(widget:GetText())
    if Number(value) then updated[key] = value end
  else
    return
  end

  local normalized = ToDo.WalkRouteRefinement.NormalizeSettings(updated)
  local changed = false
  for setting, value in pairs(normalized) do
    if current[setting] ~= value then changed = true end
  end
  db.experimentalWalkRefinement = normalized
  if key ~= "enabled" then widget:SetText(tostring(normalized[key])) end
  if type(widget.ClearFocus) == "function" then widget:ClearFocus() end
  if not changed then return end

  RenderOpenWindows()
  if ToDo.RouteAutoRebuild.CanRun() then
    SetStatus("Experimental walking settings changed. Updating the route...")
    ScheduleRouteRefresh(false, "Experimental walking settings changed")
  else
    SetStatus("Experimental walking settings saved. Build a route to apply them.")
  end
end

local function SaveWindowPosition()
  if not (frame and db) then return end
  local x, y = frame:GetCenter()
  local centerX, centerY = UIParent:GetCenter()
  if Number(x) and Number(y) and Number(centerX) and Number(centerY) then
    db.window = {
      x = x - centerX, y = y - centerY,
      width = frame:GetWidth(), height = frame:GetHeight(),
    }
  end
end

local function PlaceWindow()
  frame:ClearAllPoints()
  local saved = db and db.window
  local width = type(saved) == "table" and Number(saved.width) and saved.width or 600
  local height = type(saved) == "table" and Number(saved.height) and saved.height or 560
  frame:SetSize(math.max(MIN_WIDTH, math.min(MAX_WIDTH, width)), math.max(MIN_HEIGHT, math.min(MAX_HEIGHT, height)))
  if type(saved) == "table" and Number(saved.x) and Number(saved.y) then
    frame:SetPoint("CENTER", UIParent, "CENTER", saved.x, saved.y)
  else
    frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
  end
end

local function SaveSettingsWindowPosition()
  if not (settingsFrame and db) then return end
  local x, y = settingsFrame:GetCenter()
  local centerX, centerY = UIParent:GetCenter()
  if Number(x) and Number(y) and Number(centerX) and Number(centerY) then
    db.settingsWindow = { x = x - centerX, y = y - centerY }
  end
end

local function PlaceSettingsWindow()
  settingsFrame:ClearAllPoints()
  local saved = db and db.settingsWindow
  if type(saved) == "table" and Number(saved.x) and Number(saved.y) then
    settingsFrame:SetPoint("CENTER", UIParent, "CENTER", saved.x, saved.y)
  elseif frame then
    settingsFrame:SetPoint("LEFT", frame, "RIGHT", 12, 0)
  else
    settingsFrame:SetPoint("CENTER", UIParent, "CENTER", 250, 0)
  end
end

local function CreateBackdrop(f)
  if type(BackdropTemplateMixin) == "table" and f.SetBackdrop then
    f:SetBackdrop({
      bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 14,
      insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    f:SetBackdropColor(0.035, 0.045, 0.06, 0.96)
    f:SetBackdropBorderColor(0.3, 0.52, 0.52, 0.95)
  else
    f.bg = f:CreateTexture(nil, "BACKGROUND")
    f.bg:SetAllPoints()
    f.bg:SetColorTexture(0.035, 0.045, 0.06, 0.96)
    f.edge = {}
    for _, side in ipairs({ "top", "bottom", "left", "right" }) do
      local edge = f:CreateTexture(nil, "BORDER")
      edge:SetTexture("Interface\\Buttons\\WHITE8X8")
      edge:SetColorTexture(0.3, 0.52, 0.52, 0.95)
      f.edge[side] = edge
    end
    f.edge.top:SetPoint("TOPLEFT"); f.edge.top:SetPoint("TOPRIGHT"); f.edge.top:SetHeight(1)
    f.edge.bottom:SetPoint("BOTTOMLEFT"); f.edge.bottom:SetPoint("BOTTOMRIGHT"); f.edge.bottom:SetHeight(1)
    f.edge.left:SetPoint("TOPLEFT"); f.edge.left:SetPoint("BOTTOMLEFT"); f.edge.left:SetWidth(1)
    f.edge.right:SetPoint("TOPRIGHT"); f.edge.right:SetPoint("BOTTOMRIGHT"); f.edge.right:SetWidth(1)
  end
end

local function UpdateHeader()
  if not frame then return end
  local objectiveIDs, turnInIDs, reason, partial, excluded, excludedDungeons, dungeonUnknown,
    pvpUnclassified = SelectedQuestIDs()
  frame.progress:SetText(objectiveIDs
    and string.format("%d objectives · %d turn-ins%s", #objectiveIDs, #turnInIDs,
      (excluded > 0 and string.format(" · %d too high", excluded) or "")
        .. (excludedDungeons > 0 and string.format(" · %d dungeons excluded", excludedDungeons) or "")
        .. (dungeonUnknown > 0 and string.format(" · %d dungeon checks unavailable", dungeonUnknown) or "")
        .. (pvpUnclassified > 0 and string.format(" · %d PvP tags unavailable", pvpUnclassified) or "")
        .. (partial and " · partial" or ""))
    or reason)
end

ToDo.SettingsUI = ToDo.SettingsUI or {}

function ToDo.SettingsUI.IsSourceModeRow(source)
  return false
end

local function ToggleSource(source)
  if frame and frame.buildingRoute then return end
  if type(source) ~= "table" or source.group then return end
  local _, errorMessage = ToDo.TaskFilters.SetEnabled(
    source.id, not ToDo.TaskFilters.IsEnabled(source.id))
  if errorMessage then SetStatus(errorMessage) end
end

ToDo.SettingsUI.RouteObjectiveOptions = {
  { value = ToDo.RouteObjective.TRAVEL_TIME, label = "Shortest estimated time to goals" },
}

function ToDo.SettingsUI.NewRadio(parent, label, width, onClick)
  local radio = CreateFrame("CheckButton", nil, parent, "SettingsCheckboxTemplate")
  radio:SetSize(width, 20)
  local function createRadioTexture(atlas, desaturated)
    local texture = radio:CreateTexture(nil, "ARTWORK")
    texture:SetAtlas(atlas)
    texture:SetSize(16, 16)
    texture:SetPoint("LEFT", radio, "LEFT", 0, 0)
    if desaturated then texture:SetDesaturated(true) end
    return texture
  end
  local slot = "gamepad-flyout-circular-slot-normal"
  local tick = "common-dropdown-icon-radialtick-yellow"
  radio:SetNormalTexture(createRadioTexture(slot))
  radio:SetPushedTexture(createRadioTexture(slot))
  radio:SetDisabledTexture(createRadioTexture("gamepad-flyout-circular-slot-disabled", true))
  radio:SetCheckedTexture(createRadioTexture(tick))
  radio:SetDisabledCheckedTexture(createRadioTexture(tick, true))
  radio.label = radio:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  radio.label:SetPoint("LEFT", radio, "LEFT", 19, 0)
  radio.label:SetPoint("RIGHT", radio, "RIGHT", 0, 0)
  radio.label:SetJustifyH("LEFT")
  radio.label:SetText(label)
  radio:SetScript("OnClick", function()
    if onClick then onClick() end
  end)
  return radio
end

local function NewSourceRow(parent, source)
  local row = CreateFrame("Button", nil, parent)
  row.source = source
  row.bg = row:CreateTexture(nil, "BACKGROUND")
  row.bg:SetAllPoints()
  row.bg:SetColorTexture(0.07, 0.09, 0.12, 0.55)
  row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
  row.highlight:SetAllPoints()
  row.highlight:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.12)
  row:SetHighlightTexture(row.highlight)
  row.check = row:CreateTexture(nil, "ARTWORK")
  row.check:SetSize(12, 12)
  row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.label:SetJustifyH("LEFT")
  row.label:SetWordWrap(false)
  row:SetScript("OnClick", function()
    if not ToDo.SettingsUI.IsSourceModeRow(source) then ToggleSource(source) end
  end)
  row:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(SourceTitle(source), 1, 1, 1)
    GameTooltip:AddLine(source.detail, 0.75, 0.8, 0.82, true)
    if source.id == "skillUpgrades" or source.parent == "skillUpgrades" then
      local countDetail = sourceTaskCountDetails[source.id]
      if countDetail then
        GameTooltip:AddLine(string.format(
          "%d routeable; %d unmapped.", countDetail.routeable, countDetail.unmapped),
          ACCENT[1], ACCENT[2], ACCENT[3], true)
        if countDetail.unmapped > 0 then
          GameTooltip:AddLine("Unmapped skill tasks are listed under Unmapped Tasks in the route panel.",
            0.75, 0.8, 0.82, true)
        end
      end
    end
    if source.id == "books" or source.parent == "books" then
      local countDetail = sourceTaskCountDetails[source.id]
      if countDetail then
        GameTooltip:AddLine(string.format(
          "%d routeable; %d unmapped.", countDetail.routeable, countDetail.unmapped),
          ACCENT[1], ACCENT[2], ACCENT[3], true)
        if countDetail.banked and countDetail.banked > 0 then
          GameTooltip:AddLine(string.format(
            "%d owned books in the bank are omitted until moved to your bags.", countDetail.banked),
            0.75, 0.8, 0.82, true)
        end
        if countDetail.ambiguous and countDetail.ambiguous > 0 then
          GameTooltip:AddLine(string.format(
            "%d books have unverified quest-completion flags and were omitted.", countDetail.ambiguous),
            1, 0.72, 0.45, true)
        end
        if countDetail.unmapped > 0 then
          GameTooltip:AddLine("Unmapped book tasks are listed under Unmapped Tasks in the route panel.",
            0.75, 0.8, 0.82, true)
        end
      end
    end
    if source.parent == "availableQuests" then
      local countDetail = sourceTaskCountDetails[source.id]
      if countDetail then
        GameTooltip:AddLine(string.format("%d routeable quests from this starter type.",
          countDetail.routeable or 0), ACCENT[1], ACCENT[2], ACCENT[3], true)
      end
    end
    if source.id == "availableQuests" then
      local availableDetail = sourceTaskCountDetails.availableQuests
      if availableDetail then
        GameTooltip:AddLine(string.format(
          "%d routeable; Questie lists %d candidates.",
          availableDetail.routeable, availableDetail.candidateCount),
          ACCENT[1], ACCENT[2], ACCENT[3], true)
        local categoryCounts = availableDetail.categoryCounts or {}
        GameTooltip:AddLine(string.format(
          "Starter types: NPC %d | mob drops %d | other %d (may overlap).",
          categoryCounts.npc or 0, categoryCounts.mobDrops or 0,
          categoryCounts.other or 0), 0.75, 0.8, 0.82, true)
        GameTooltip:AddLine(
          "Quest-level constraints are evaluated against each simulated path state.",
          0.75, 0.8, 0.82, true)
        GameTooltip:AddLine(
          "Task filters control eligibility, not whether catalog entries are loaded.",
          0.75, 0.8, 0.82, true)
        if availableDetail.locationsChecked and availableDetail.located > 0 then
          GameTooltip:AddLine(string.format(
            "Starter coordinates resolved for %d quests.", availableDetail.located),
            0.75, 0.8, 0.82, true)
        end
        if availableDetail.unlocated > 0 then
          GameTooltip:AddLine(string.format(
            "%d available quests had no usable starter coordinates.", availableDetail.unlocated),
            0.75, 0.8, 0.82, true)
        end
        if availableDetail.withoutStarter > 0 then
          GameTooltip:AddLine(string.format(
            "%d candidates had no NPC, object, or item starter records.", availableDetail.withoutStarter),
            0.75, 0.8, 0.82, true)
        end
        if availableDetail.missingRecords and availableDetail.missingRecords > 0 then
          GameTooltip:AddLine(string.format(
            "Questie failed to load starter data for %d candidates.", availableDetail.missingRecords),
            1, 0.72, 0.45, true)
        end
      end
      GameTooltip:AddLine("Each quest is added once, at its nearest eligible giver.",
        0.75, 0.8, 0.82, true)
      local questie = ToDo.Ports.Get("questie")
      local profile = type(questie) == "table" and type(questie.db) == "table"
        and type(questie.db.profile) == "table" and questie.db.profile
      if profile then
        local style = profile.lowLevelStyle
        local game = ToDo.Ports.Get("wow")
        local playerLevel = type(game) == "table" and type(game.UnitLevel) == "function"
          and game.UnitLevel("player") or nil
        local levelMode, lowLevelMode, levelRange
        if questie.LOWLEVEL_NONE ~= nil and style == questie.LOWLEVEL_NONE then
          levelMode, lowLevelMode = "XP-granting quests only", "excluded"
          if Number(playerLevel) and type(game.GetQuestGreenRange) == "function" then
            local ok, greenRange = pcall(game.GetQuestGreenRange, "player")
            if ok and Number(greenRange) then
              levelRange = string.format("%d–%d (XP range)",
                math.max(1, playerLevel - greenRange), playerLevel)
            end
          end
        elseif questie.LOWLEVEL_ALL ~= nil and style == questie.LOWLEVEL_ALL then
          levelMode, lowLevelMode = "all low-level quests", "included"
          levelRange = "no lower-level cutoff"
        elseif questie.LOWLEVEL_OFFSET ~= nil and style == questie.LOWLEVEL_OFFSET then
          local offset = tonumber(profile.manualLevelOffset)
          levelMode = "player-level offset"
          lowLevelMode = Number(offset) and string.format("included to %d levels below player", offset)
            or "controlled by offset"
          if Number(playerLevel) and Number(offset) then
            levelRange = string.format("%d–%d (offset %d)",
              math.max(1, playerLevel - offset), playerLevel, offset)
          end
        elseif questie.LOWLEVEL_RANGE ~= nil and style == questie.LOWLEVEL_RANGE then
          local minimum, maximum = tonumber(profile.minLevelFilter), tonumber(profile.maxLevelFilter)
          levelMode, lowLevelMode = "custom level range", "included within range"
          if Number(minimum) and Number(maximum) then
            levelRange = string.format("%d–%d", minimum, maximum)
          end
        else
          levelMode = "unknown (" .. tostring(style or "unset") .. ")"
          lowLevelMode = "unknown"
        end
        GameTooltip:AddLine("Questie level filter: " .. levelMode .. ".", 0.75, 0.8, 0.82, true)
        if levelRange then
          GameTooltip:AddLine("Quest level range: " .. levelRange .. ".", 0.75, 0.8, 0.82, true)
        end
        GameTooltip:AddLine("Low-level/no-XP quests: " .. lowLevelMode .. ".",
          0.75, 0.8, 0.82, true)
        local function setting(value)
          return value == true and "On" or value == false and "Off" or "Unknown"
        end
        GameTooltip:AddLine(string.format(
          "Repeatable %s | Dungeon %s | Raid %s | PvP %s | AQ War Effort %s",
          setting(profile.showRepeatableQuests), setting(profile.showDungeonQuests),
          setting(profile.showRaidQuests), setting(profile.showPvPQuests),
          setting(profile.showAQWarEffortQuests)), 0.75, 0.8, 0.82, true)
      else
        GameTooltip:AddLine("Current Questie filter settings are unavailable.", 1, 0.72, 0.45, true)
      end
      GameTooltip:AddLine("Questie's available-quest and low-level filters apply. Change these in Questie Options > General > Quest Level Options.",
        0.75, 0.8, 0.82, true)
    end
    local countWarning = sourceTaskCountWarnings[source.id] or sourceTaskCountWarnings.all
    if not countWarning and source.parent == "skillUpgrades" then
      countWarning = sourceTaskCountWarnings.skillUpgrades
    end
    if not countWarning and source.parent == "books" then
      countWarning = sourceTaskCountWarnings.books
    end
    if countWarning then
      GameTooltip:AddLine("Task count note: " .. tostring(countWarning), 1, 0.72, 0.45, true)
    end
    if source.id == "flightPaths" then
      local flightStatus = sourceTaskCountDetails.flightPaths
      if flightStatus then
        GameTooltip:AddLine(string.format("Status: %d discovered, %d undiscovered, %d unconfirmed.",
          flightStatus.discovered, flightStatus.undiscovered, flightStatus.unchecked),
          ACCENT[1], ACCENT[2], ACCENT[3], true)
        if flightStatus.factionExcluded > 0 then
          GameTooltip:AddLine(string.format("%d candidates are excluded by faction filtering%s.",
            flightStatus.factionExcluded,
            flightStatus.realmUnknown and " because realm PvP status is unknown" or ""),
            0.75, 0.8, 0.82, true)
        end
      end
      local flightTasks = {}
      for _, step in ipairs(routeSteps) do
        if step.kind == "flightPath" then
          local point = step.point
          local name = type(point) == "table" and point.n
          if type(name) ~= "string" or name == "" then
            name = "Flight path #" .. tostring(type(point) == "table" and point.nodeID or "?")
          end
          name = name .. " (undiscovered)"
          flightTasks[#flightTasks + 1] = name
        end
      end
      if #flightTasks == 0 then
        GameTooltip:AddLine(not autoRouteEnabled
          and "Build a route to see selected flight-path tasks."
          or "No selected flight-path tasks are in the current route.", 0.75, 0.8, 0.82, true)
      else
        GameTooltip:AddLine(string.format("Selected flight-path tasks (%d):", #flightTasks),
          ACCENT[1], ACCENT[2], ACCENT[3], true)
        for _, name in ipairs(flightTasks) do
          GameTooltip:AddLine("- " .. name, 0.88, 0.9, 0.92, true)
        end
      end
    end
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function() GameTooltip:Hide() end)

  if source.id == "quests" or source.id == "availableQuests" then
    local settingKey = source.id == "quests" and "questLevelGap" or "availableQuestLevelGap"
    row.levelGapKey = settingKey
    row.levelGapLabel = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.levelGapLabel:SetPoint("TOPLEFT", row, "TOPLEFT", 7,
      ToDo.SettingsUI.IsSourceModeRow(source) and -50 or -30)
    row.levelGapLabel:SetText("Exclude at +")
    SetColor(row.levelGapLabel, MUTED)
    row.levelGapInput = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
    row.levelGapInput:SetSize(30, 18)
    row.levelGapInput:SetPoint("TOPLEFT", row, "TOPLEFT", 72,
      ToDo.SettingsUI.IsSourceModeRow(source) and -47 or -27)
    row.levelGapInput:SetAutoFocus(false)
    row.levelGapInput:SetNumeric(true)
    row.levelGapInput:SetMaxLetters(2)
    row.levelGapInput:SetText(tostring(db[settingKey]))
    row.levelGapInput:SetScript("OnEnterPressed", function(edit)
      ApplyQuestLevelGap(edit, settingKey)
    end)
    row.levelGapInput:SetScript("OnEditFocusLost", function(edit)
      ApplyQuestLevelGap(edit, settingKey)
    end)
    row.levelGapInput:SetScript("OnEscapePressed", function(edit)
      edit:SetText(tostring(db[settingKey]))
      edit:ClearFocus()
    end)
    row.levelGapInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP")
      if source.id == "availableQuests" then
        GameTooltip:AddLine("Available quest level cutoff")
        GameTooltip:AddLine("Further filters Questie's available quest list. Excludes quests at least this many levels above you; set 0 to disable. Default: 5.",
          1, 1, 1, true)
      else
        GameTooltip:AddLine("Quest level cutoff")
        GameTooltip:AddLine("Excludes quests at least this many levels above you. Set 0 to disable.", 1, 1, 1, true)
      end
      GameTooltip:Show()
    end)
    row.levelGapInput:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.levelGapSuffix = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.levelGapSuffix:SetPoint("LEFT", row.levelGapInput, "RIGHT", 4, 0)
    row.levelGapSuffix:SetText("levels")
    SetColor(row.levelGapSuffix, MUTED)
  end
  return row
end

local MAX_TARGET_MACRO_LENGTH = 255

local function SafeTargetName(name)
  return type(name) == "string" and name ~= "" and not name:find("[;\r\n]")
end

local function StepTargetNames(step)
  if type(step) ~= "table" then return {} end
  local names, seen = {}, {}
  local function add(name)
    if SafeTargetName(name) and not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  add(type(step.point) == "table" and step.point.targetName)
  for _, name in ipairs(type(step.mobTargetNames) == "table" and step.mobTargetNames or {}) do
    add(name)
  end
  add(step.mobTargetName)
  add(step.targetName)
  add(step.librarianName)
  return names
end

local function TargetMacroText(names)
  local lines, selectedNames = { "/cleartarget" }, {}
  local clearDeadCommand = "/cleartarget [dead]"
  local cleanupLength = 1 + #clearDeadCommand
  local length, skipped = #lines[1], 0
  for _, name in ipairs(type(names) == "table" and names or {}) do
    if SafeTargetName(name) then
      local command = #selectedNames == 0
        and "/targetexact " .. name
        or "/targetexact [noexists][dead] " .. name
      local nextLength = length + 1 + #command
      if nextLength + cleanupLength <= MAX_TARGET_MACRO_LENGTH then
        lines[#lines + 1] = command
        selectedNames[#selectedNames + 1] = name
        length = nextLength
      else
        skipped = skipped + 1
      end
    end
  end
  if #selectedNames == 0 then return nil, selectedNames, skipped end
  lines[#lines + 1] = clearDeadCommand
  return table.concat(lines, "\n"), selectedNames, skipped
end

ToDo.Targeting = ToDo.Targeting or {}
ToDo.Targeting.NamesForStep = StepTargetNames
ToDo.Targeting.MacroText = TargetMacroText
ToDo.Targeting.UpdateSavedMacro = function()
  if ToDo.Ports.InCombat() then return end
  local targetStep = routeSteps[activeStepIndex] or routeSteps[1]
  if not targetStep and not (frame and frame.buildingRoute) then return end
  local targetNames = targetStep
      and not targetStep.futureUntilAccepted and not targetStep.futureTurnIn
    and StepTargetNames(targetStep) or {}
  if frame and frame.buildingRoute then targetNames = {} end
  local targetMacro, selectedTargetNames = TargetMacroText(targetNames)
  local macroBody = targetMacro or "/stopmacro"
  local sync = ToDo.Targeting.SyncSavedMacro
  if type(sync) ~= "function" then
    ToDo.LogDiagnostic("Target macro", "Saved macro synchronization is unavailable.")
    return
  end

  local success, macroIndex, changedOrReason = sync(
    ToDo.Ports.Get("wow"), "tar", macroBody, false)
  if not success then
    local reason = tostring(macroIndex)
    if ToDo.Targeting.lastMacroSyncError ~= reason then
      ToDo.LogDiagnostic("Target macro", reason)
    end
    ToDo.Targeting.lastMacroSyncError = reason
    return
  end

  ToDo.Targeting.lastMacroSyncError = nil
  if changedOrReason then
    ToDo.LogDiagnostic("Target macro", string.format(
      "Updated macro \"tar\" (index %d) for the active task: %s.",
      macroIndex, #selectedTargetNames > 0
        and table.concat(selectedTargetNames, ", ") or "no NPC target; macro disabled"))
  end
end

ToDo.QuestOpening = ToDo.QuestOpening or {}
ToDo.QuestOpening.QuestIDForStep = function(step)
  if type(step) ~= "table" then return nil end
  local questID = tonumber(step.questID or step.bookQuestID)
  if Number(questID) and questID > 0 and questID == math.floor(questID) then
    return questID
  end
  for _, book in ipairs(type(step.bookTasks) == "table" and step.bookTasks or {}) do
    questID = type(book) == "table" and tonumber(book.questID)
    if Number(questID) and questID > 0 and questID == math.floor(questID) then
      return questID
    end
  end
end

ToDo.QuestOpening.ShowStepTooltip = function(owner, step)
  local questID = ToDo.QuestOpening.QuestIDForStep(step)
  if not questID then return false end
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  GameTooltip:AddLine("Quest ID: " .. tostring(questID), 0.75, 0.8, 0.82, true)
  GameTooltip:Show()
  return true
end

ToDo.QuestOpening.Open = function(questID)
  local game = ToDo.Ports.Get("wow")
  local openDetails = type(game) == "table" and game.QuestMapFrame_OpenToQuestDetails
    or QuestMapFrame_OpenToQuestDetails
  local mapOpenError
  if type(openDetails) == "function" then
    local opened, result = pcall(openDetails, questID)
    if opened then return true end
    mapOpenError = result
  end

  local questLog = type(game) == "table" and game.C_QuestLog
  local getIndex = type(questLog) == "table" and questLog.GetLogIndexForQuestID
  if type(getIndex) ~= "function" then
    getIndex = type(game) == "table" and game.GetQuestLogIndexByID
      or GetQuestLogIndexByID
  end
  local index
  if type(getIndex) == "function" then
    local found, result = pcall(getIndex, questID)
    if found then index = tonumber(result) end
  end

  local logFrame = type(game) == "table" and game.QuestLogFrame or QuestLogFrame
  local selectQuest = type(game) == "table" and game.QuestLog_SetSelection
    or QuestLog_SetSelection
  local showPanel = type(game) == "table" and game.ShowUIPanel or ShowUIPanel
  if index and index > 0 and logFrame and type(selectQuest) == "function" then
    if type(showPanel) == "function" then
      local shown, reason = pcall(showPanel, logFrame)
      if not shown then return false, "Could not open the quest log: " .. tostring(reason) end
    end
    local selected, reason = pcall(selectQuest, index)
    if not selected then return false, "Could not select the quest: " .. tostring(reason) end
    local update = type(game) == "table" and game.QuestLog_Update or QuestLog_Update
    if type(update) == "function" then pcall(update) end
    return true
  end

  return false, "Quest details are unavailable on this client."
    .. (mapOpenError and (" " .. tostring(mapOpenError)) or "")
end

local function NewTaskRow(parent)
  local row = CreateFrame("Frame", nil, parent)
  row:EnableMouse(true)
  row:SetHeight(58)
  row:SetScript("OnEnter", function(self)
    ToDo.QuestOpening.ShowStepTooltip(self, self.step)
  end)
  row:SetScript("OnLeave", function() GameTooltip:Hide() end)
  row.bg = row:CreateTexture(nil, "BACKGROUND")
  row.bg:SetAllPoints()
  row.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
  row.category = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  row.category:SetJustifyH("LEFT")
  row.kindIcon = row:CreateTexture(nil, "ARTWORK")
  row.kindIcon:SetSize(14, 14)
  row.title = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  row.title:SetJustifyH("LEFT")
  row.title:SetWordWrap(true)
  row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.detail:SetJustifyH("LEFT")
  row.detail:SetWordWrap(true)
  row.detail:SetJustifyV("TOP")
  row.navButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.navButton:SetSize(42, 18)
  row.navButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -5)
  row.navButton:SetText("Nav")
  row.navButton:SetScript("OnClick", function(self)
    local taskRow = self:GetParent()
    ToDo.LogDiagnostic("Nav button", "Handler fired for step "
      .. tostring(taskRow.stepIndex) .. ".")
    if frame.buildingRoute then return end
    local routed, message = RouteToStep(taskRow.stepIndex)
    if not routed then
      SetStatus(message)
      return
    end
    SetStatus(string.format("Navigation target updated to step %d: %s. %s",
      taskRow.stepIndex, tostring(taskRow.step.questTitle or "Task"), tostring(message)))
  end)
  row.navButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local step = self:GetParent().step
    if step and step.futureUntilAccepted then
      GameTooltip:AddLine("Future quest objective", 1, 1, 1)
      GameTooltip:AddLine("Available after accepting this quest.",
        0.75, 0.8, 0.82, true)
    elseif step and step.kind == "objective" and step.futureQuestStage then
      GameTooltip:AddLine("Future quest objective", 1, 1, 1)
      GameTooltip:AddLine("This item can be collected before accepting the quest.",
        0.75, 0.8, 0.82, true)
    elseif self:GetParent().step and self:GetParent().step.futureTurnIn then
      GameTooltip:AddLine("Future quest hand-in", 1, 1, 1)
      GameTooltip:AddLine("Available after all quest objectives are complete.",
        0.75, 0.8, 0.82, true)
    else
      GameTooltip:AddLine("Navigate to this task", 1, 1, 1)
      GameTooltip:AddLine("Updates the enabled route displays to this task.",
        0.75, 0.8, 0.82, true)
    end
    GameTooltip:Show()
  end)
  row.navButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  row.questButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.questButton:SetSize(48, 18)
  row.questButton:SetText("Quest")
  row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -52, -5)
  row.questButton:SetScript("OnClick", function(self)
    if frame.buildingRoute then return end
    local step = self:GetParent().step
    local questID = ToDo.QuestOpening.QuestIDForStep(step)
    if not questID then
      SetStatus("This task has no related quest.")
      return
    end
    local opened, reason = ToDo.QuestOpening.Open(questID)
    if not opened then
      SetStatus(reason)
      return
    end
    local title = type(step.questTitle) == "string" and step.questTitle ~= ""
      and step.questTitle or ("Quest #" .. tostring(questID))
    SetStatus("Opened " .. title .. " in the quest log.")
  end)
  row.questButton:SetScript("OnEnter", function(self)
    local step = self:GetParent().step
    local questID = ToDo.QuestOpening.QuestIDForStep(step)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Open related quest", 1, 1, 1)
    if questID then
      GameTooltip:AddLine("Quest #" .. tostring(questID), 0.75, 0.8, 0.82, true)
    else
      GameTooltip:AddLine("No quest is associated with this task.", 0.75, 0.8, 0.82, true)
    end
    GameTooltip:Show()
  end)
  row.questButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  row.questButton:Hide()
  row.blacklistButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.blacklistButton:SetSize(64, 18)
  row.blacklistButton:SetText("Ignore")
  row.blacklistButton:SetScript("OnClick", function(self)
    if frame.buildingRoute or not db then return end
    local step = self:GetParent().step
    if type(step) ~= "table" then
      SetStatus("This task cannot be ignored.")
      return
    end
    local blacklist, itemID, title, source
    if step.kind == "availableQuest" then
      itemID = tonumber(step.questID)
      blacklist = "availableQuestBlacklist"
      source = "Available quest"
      title = step.questTitle
    elseif step.kind == "classSkill" then
      itemID = tonumber(step.spellID)
      blacklist = "classSkillBlacklist"
      source = "Class skill"
      title = step.questTitle
    else
      SetStatus("This task cannot be ignored.")
      return
    end
    if not Number(itemID) or itemID <= 0 or itemID ~= math.floor(itemID) then
      SetStatus(source .. " has no valid ID to blacklist.")
      return
    end
    title = type(title) == "string" and title ~= "" and title
      or (source .. " #" .. tostring(itemID))
    db[blacklist] = type(db[blacklist]) == "table" and db[blacklist] or {}
    db[blacklist][itemID] = title
    InvalidateSourceTaskCounts()
    BuildRoute(false, nil, source .. " ignored")
  end)
  row.blacklistButton:SetScript("OnEnter", function(self)
    local step = self:GetParent().step
    local message = type(step) == "table" and step.kind == "classSkill"
      and "This spell will stay ignored until removed in Settings."
      or "This quest will stay ignored until removed in Settings."
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Ignore this task", 1, 1, 1)
    GameTooltip:AddLine(message, 0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  row.blacklistButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  row.blacklistButton:Hide()
  return row
end

local function NewRouteGapRow(parent)
  local row = CreateFrame("Frame", nil, parent)
  row.bg = row:CreateTexture(nil, "BACKGROUND")
  row.bg:SetAllPoints()
  row.bg:SetColorTexture(0.045, 0.06, 0.08, 0.55)
  row.useHearthstone = CreateFrame("Button", nil, row, "SecureActionButtonTemplate")
  row.useHearthstone:SetSize(104, 18)
  row.useHearthstone:SetPoint("RIGHT", row, "RIGHT", -8, -1)
  row.useHearthstone:RegisterForClicks("LeftButtonUp")
  if not ToDo.Ports.InCombat() then
    row.useHearthstone:SetAttribute("type", "item")
    row.useHearthstone:SetAttribute("item", "item:6948")
    row.useHearthstone.hearthstoneAction = true
  end
  row.useHearthstone.bg = row.useHearthstone:CreateTexture(nil, "BACKGROUND")
  row.useHearthstone.bg:SetAllPoints()
  row.useHearthstone.bg:SetColorTexture(0.12, 0.18, 0.24, 0.95)
  row.useHearthstone.label = row.useHearthstone:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  row.useHearthstone.label:SetAllPoints()
  row.useHearthstone.label:SetJustifyH("CENTER")
  row.useHearthstone.label:SetText("Use Hearthstone")
  row.useHearthstone:SetScript("PostClick", function()
    SetStatus("Hearthstone used. The route will update after the cast succeeds.")
  end)
  row.useHearthstone:Hide()
  row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.label:SetPoint("TOPLEFT", row, "TOPLEFT", 12, -3)
  row.label:SetPoint("RIGHT", row, "RIGHT", -8, 0)
  row.label:SetJustifyH("LEFT")
  row.label:SetWordWrap(true)
  SetColor(row.label, MUTED)
  return row
end

local function NewTravelTaskRow(parent)
  local row = CreateFrame("Frame", nil, parent)
  row:SetHeight(38)
  row.bg = row:CreateTexture(nil, "BACKGROUND")
  row.bg:SetAllPoints()
  row.bg:SetColorTexture(0.06, 0.1, 0.14, 0.78)
  row.kindIcon = row:CreateTexture(nil, "ARTWORK")
  row.kindIcon:SetSize(14, 14)
  row.kindIcon:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -6)
  row.category = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  row.category:SetPoint("TOPLEFT", row.kindIcon, "TOPRIGHT", 5, -1)
  row.category:SetText("TRAVEL TASK")
  SetColor(row.category, ACCENT)
  row.navButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.navButton:SetSize(42, 18)
  row.navButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -3)
  row.navButton:SetText("Nav")
  row.navButton:SetScript("OnClick", function(self)
    if frame.buildingRoute then return end
    local travelRow = self:GetParent()
    local leg = travelRow.leg
    if type(leg) ~= "table" or type(leg.a) ~= "table" then
      SetStatus("This travel instruction has no usable boarding point.")
      return
    end
    local boardingName = StepLocation({ point = leg.a })
    local boardingKind = leg.k == "boat" and "Boat dock"
      or leg.k == "zeppelin" and "Zeppelin dock"
      or leg.k == "tram" and "Tram station" or "Flight master"
    local title = boardingKind .. " at " .. boardingName
    local routed, message = RouteToStep(travelRow.stepIndex, leg.a, title)
    if not routed then
      SetStatus(message)
      return
    end
    SetStatus("Navigation target updated to " .. title .. ". " .. tostring(message))
  end)
  row.navButton:SetScript("OnEnter", function(self)
    local travelRow = self:GetParent()
    local leg = travelRow.leg
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local boardingText = leg and leg.k == "boat" and "boat dock"
      or leg and leg.k == "zeppelin" and "zeppelin dock"
      or leg and leg.k == "tram" and "tram station" or "boarding flight master"
    GameTooltip:AddLine("Navigate to the " .. boardingText, 1, 1, 1)
    if type(leg) == "table" and type(leg.a) == "table" then
      GameTooltip:AddLine(StepLocation({ point = leg.a }), ACCENT[1], ACCENT[2], ACCENT[3], true)
    end
    GameTooltip:AddLine("Updates the enabled route displays to this location.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  row.navButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  row.title = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.title:SetPoint("LEFT", row.category, "RIGHT", 6, 0)
  row.title:SetPoint("RIGHT", row.navButton, "LEFT", -4, 0)
  row.title:SetHeight(14)
  row.title:SetJustifyH("LEFT")
  row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.detail:SetPoint("TOPLEFT", row.category, "BOTTOMLEFT", 0, -2)
  row.detail:SetPoint("RIGHT", row.navButton, "LEFT", -4, 0)
  row.detail:SetHeight(14)
  row.detail:SetJustifyH("LEFT")
  SetColor(row.detail, MUTED)
  return row
end

ToDo.RouteTravelSeconds = function(from, to, planner, transportAware)
  if transportAware and type(routeTravelTime) == "function" then
    local ok, seconds = pcall(routeTravelTime, from, to)
    if ok and Number(seconds) and seconds >= 0 and seconds < UNREACHABLE_TRAVEL_TIME then
      return seconds
    end
  end

  local geometry = RouteGeometry
  if not HasWorldPoint(from) or not HasWorldPoint(to) or from.c ~= to.c
    or type(geometry) ~= "table" or type(geometry.Movement) ~= "function"
    or type(geometry.WalkTime) ~= "function" or type(geometry.Distance) ~= "function" then
    return
  end
  local distanceOK, distance = pcall(geometry.Distance, from, to)
  if not distanceOK or not Number(distance) or distance < 0 then return end
  local movementOK, movement = pcall(geometry.Movement)
  if not movementOK or type(movement) ~= "table" then return end
  local ok, seconds = pcall(geometry.WalkTime, distance, movement)
  return ok and Number(seconds) and seconds >= 0 and seconds or nil
end

ToDo.RouteGapSummary = function(distance, seconds)
  local distanceText = Number(distance) and distance >= 0
    and string.format("%.0f yd", math.floor(distance + 0.5)) or "— yd"
  local duration = DurationText(seconds)
  return distanceText .. " · " .. (duration and ("~" .. duration) or "time unavailable"), 1
end

ToDo.RouteGapText = function(current, nextStep, edge)
  local from = type(edge) == "table" and edge.from
    or nextStep.hearthstoneBefore and db and db.hearthstoneDestination
    or current.point
  local to = nextStep.point
  local distance = type(edge) == "table" and edge.distance or nil
  local seconds = type(edge) == "table" and edge.seconds or nil
  local usesHearthstone = type(edge) == "table" and edge.hearthstone == true
    or type(edge) ~= "table" and nextStep.hearthstoneBefore and HasWorldPoint(from)
  if type(edge) ~= "table" then
    local geometry = RouteGeometry
    if usesHearthstone then
      if HasWorldPoint(to) and from.c == to.c
        and type(geometry) == "table" and type(geometry.Distance) == "function" then
        local ok, value = pcall(geometry.Distance, from, to)
        if ok and Number(value) and value >= 0 then distance = value end
      end
      seconds = ToDo.RouteTravelSeconds(from, to, nil, true)
    elseif HasWorldPoint(from) and HasWorldPoint(to) and from.c == to.c
      and type(geometry) == "table" and type(geometry.Distance) == "function" then
      local ok, value = pcall(geometry.Distance, from, to)
      if ok and Number(value) and value >= 0 then distance = value end
    end
    if not usesHearthstone then seconds = ToDo.RouteTravelSeconds(from, to, nil, true) end
  end
  if usesHearthstone then
    local summary, lines = ToDo.RouteGapSummary(distance, seconds)
    return "Use Hearthstone to " .. tostring(from.n or "your bind location")
      .. " · then " .. summary, lines + 1
  end
  return ToDo.RouteGapSummary(distance, seconds)
end

ToDo.RouteStartGapText = function(nextStep)
  if nextStep.hearthstoneBefore and db and HasWorldPoint(db.hearthstoneDestination) then
    return ToDo.RouteGapText({ point = db.hearthstoneDestination }, nextStep)
  end
  local playerPoint
  if type(RouteGeometry) == "table" and type(RouteGeometry.Player) == "function" then
    local ok, point = pcall(RouteGeometry.Player)
    if ok and HasWorldPoint(point) then playerPoint = point end
  end

  local distance
  if HasWorldPoint(playerPoint) and HasWorldPoint(nextStep.point)
    and playerPoint.c == nextStep.point.c
    and type(RouteGeometry) == "table" and type(RouteGeometry.Distance) == "function" then
    local ok, value = pcall(RouteGeometry.Distance, playerPoint, nextStep.point)
    if ok and Number(value) and value >= 0 then distance = value end
  end
  local seconds = playerPoint
    and ToDo.RouteTravelSeconds(playerPoint, nextStep.point, nil, true)
  return ToDo.RouteGapSummary(distance, seconds)
end

ToDo.FakeWoWState.Capture = function()
  local game = ToDo.Ports.Get("wow")
  if type(game) ~= "table" then
    return nil, "The WoW client API is unavailable."
  end
  if type(game.UnitLevel) ~= "function" or type(game.UnitFactionGroup) ~= "function" then
    return nil, "The WoW client does not expose character level and faction."
  end

  local levelOK, level = pcall(game.UnitLevel, "player")
  if not levelOK or not Number(level) or level < 1 then
    return nil, "Could not read the character level: " .. tostring(level)
  end
  local factionOK, faction = pcall(game.UnitFactionGroup, "player")
  if not factionOK or type(faction) ~= "string" then
    return nil, "Could not read the character faction: " .. tostring(faction)
  end
  if type(RouteGeometry) ~= "table" or type(RouteGeometry.Player) ~= "function" then
    return nil, "ToDo Tracker's player-position API is unavailable."
  end
  local positionOK, position = pcall(RouteGeometry.Player)
  if not positionOK or not HasWorldPoint(position) then
    return nil, "Could not read a routeable player position: " .. tostring(position)
  end

  local questTracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
  local questLogReady, questLogReason = questTracker:Prime(game)
  if not questLogReady then
    return nil, "Could not capture the quest log: " .. tostring(questLogReason)
  end
  local bags, inventoryReason = ToDo.RouteEventTraceState.CaptureBagInventory()
  if type(bags) ~= "table" then
    return nil, "Could not capture bag inventory: " .. tostring(inventoryReason)
  end

  local zone
  if type(game.GetZoneText) == "function" then
    local zoneOK, value = pcall(game.GetZoneText)
    if zoneOK and type(value) == "string" then zone = value end
  end
  local mapPosition
  local mapAPI = game.C_Map
  if type(mapAPI) == "table"
    and type(mapAPI.GetBestMapForUnit) == "function"
    and type(mapAPI.GetPlayerMapPosition) == "function" then
    local mapOK, mapID = pcall(mapAPI.GetBestMapForUnit, "player")
    if mapOK and Number(mapID) and mapID > 0 then
      local positionOK, mapPoint =
        pcall(mapAPI.GetPlayerMapPosition, mapID, "player")
      if positionOK and mapPoint ~= nil then
        local coordinatesOK, x, y = pcall(function()
          if type(mapPoint) == "table" and Number(mapPoint.x) and Number(mapPoint.y) then
            return mapPoint.x, mapPoint.y
          end
          return mapPoint:GetXY()
        end)
        if coordinatesOK and Number(x) and Number(y)
          and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
          mapPosition = { mapID = mapID, x = x, y = y, zone = zone }
        end
      end
    end
  end
  local plannerSettingsSource = type(db) == "table" and db or FlowUpPlannerDB
  local plannerSettings
  if type(plannerSettingsSource) == "table" then
    plannerSettings = {}
    for _, key in ipairs({
      "goalPlan",
      "taskFilters",
      "routeObjective",
      "questObjectiveClusterRadius",
      "includeDungeons",
      "availableQuestBlacklist",
      "classSkillBlacklist",
    }) do
      if plannerSettingsSource[key] ~= nil then
        plannerSettings[key] = ToDo.RouteSourceCache.Clone(plannerSettingsSource[key])
      end
    end
  end
  local state = {
    level = level,
    faction = faction,
    mapPosition = mapPosition,
    worldPosition = {
      c = position.c, x = position.x, y = position.y, zone = zone,
    },
    quests = {},
    completedQuests = {},
    questObjectives = {},
    questReadyToTurnIn = {},
    bags = bags,
    knownFlightPaths = {},
    flightPathStatuses = {},
    plannerSettings = plannerSettings,
  }
  if type(ToDo.QuestXPProjection) == "table"
    and type(ToDo.QuestXPProjection.FromClient) == "function" then
    local xpState, xpError = ToDo.QuestXPProjection.FromClient(game)
    if xpState then state.xpState = xpState
    elseif type(xpError) == "string" then state.xpCaptureWarning = xpError end
  end
  if type(game.InCombat) == "function" then
    local combatOK, inCombat = pcall(game.InCombat, game)
    if not combatOK then return nil, "Could not read combat state: " .. tostring(inCombat) end
    state.inCombat = inCombat == true
  end
  if type(game.UnitClassBase) == "function" then
    local classOK, class = pcall(game.UnitClassBase, "player")
    if classOK and type(class) == "string" then state.class = class end
  end
  if type(game.UnitRace) == "function" then
    local raceOK, _, race = pcall(game.UnitRace, "player")
    if raceOK and type(race) == "string" then state.race = race end
  end
  for questID, quest in pairs(questTracker.snapshot or {}) do
    state.quests[questID] = { active = true, complete = quest.complete == true }
    state.questObjectives[questID] = quest.objectives
    if quest.complete == true then state.questReadyToTurnIn[questID] = true end
  end
  local questLog = game.C_QuestLog
  local completedFunction = type(questLog) == "table" and questLog.GetAllCompletedQuestIDs
  if type(completedFunction) == "function" then
    local completedOK, completed = pcall(completedFunction)
    if not completedOK or type(completed) ~= "table" then
      return nil, "Could not read completed quest IDs: " .. tostring(completed)
    end
    for _, questID in ipairs(completed) do
      questID = tonumber(questID)
      if Number(questID) and questID > 0 then state.completedQuests[questID] = true end
    end
  end
  local profile = FlightPathProfile()
  for nodeID, knowledge in pairs(profile.nodes) do
    local numericNodeID = tonumber(nodeID)
    state.flightPathStatuses[nodeID] = knowledge
    if type(knowledge) == "table" and knowledge.status == "discovered" then
      state.knownFlightPaths[numericNodeID or nodeID] = true
    end
  end
  return state
end

RenderSettings = function()
  if not settingsFrame then return end
  for id, toggle in pairs(settingsFrame.routeDisplayToggles or {}) do
    toggle:SetChecked(db and db.routeDisplays and db.routeDisplays[id] == true)
    if frame.buildingRoute then toggle:Disable() else toggle:Enable() end
  end
  settingsFrame.autoOpenToggle:SetChecked(db and db.openOnLogin == true)
  settingsFrame.autoRebuildToggle:SetChecked(ToDo.RouteAutoRebuild.IsEnabled())
  settingsFrame.autoLoadCatalogsToggle:SetChecked(db and db.autoLoadCatalogs == true)
  if frame.buildingRoute then settingsFrame.autoOpenToggle:Disable()
  else settingsFrame.autoOpenToggle:Enable() end
  if frame.buildingRoute then settingsFrame.autoLoadCatalogsToggle:Disable()
  else settingsFrame.autoLoadCatalogsToggle:Enable() end
  settingsFrame.sourceHeading:Hide()
  settingsFrame.sourceScroll:Hide()
  do return end

  local sourceWidth = math.max(160, settingsFrame:GetWidth() - 52)
  settingsFrame.sourceHeading:SetWidth(sourceWidth)
  settingsFrame.sourceScroll:ClearAllPoints()
  settingsFrame.sourceScroll:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 12, -153)
  settingsFrame.sourceScroll:SetPoint("BOTTOMRIGHT", settingsFrame, "BOTTOMRIGHT", -30, 86)
  settingsFrame.sourceContent:SetWidth(sourceWidth)
  settingsFrame.sourceContent:ClearAllPoints()
  settingsFrame.sourceContent:SetPoint("TOPLEFT", settingsFrame.sourceScroll, "TOPLEFT", 0, 0)

  local sourceY = 0
  for _, source in ipairs(sources) do
    local row = sourceRows[source.id]
    if not row then
      row = NewSourceRow(settingsFrame.sourceContent, source)
      sourceRows[source.id] = row
    end
    local locked = source.parent and not SourceGroupEnabled(source.parent)
    local modeRow = false
    local hasLevelGap = source.id == "quests" or source.id == "availableQuests"
    local rowHeight = modeRow
      and (hasLevelGap and 72 or 44)
      or hasLevelGap and 52 or source.compact and 21 or 26
    local selected
    if source.id == "includeDungeons" then
      selected = db.includeDungeons == true
    elseif source.group then
      selected = false
    else
      selected = ToDo.TaskFilters.IsEnabled(source.id)
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY)
    row:SetSize(sourceWidth, rowHeight)
    local controlsDisabled = locked or frame.buildingRoute
    if controlsDisabled then row:Disable() else row:Enable() end
    row:SetAlpha(locked and 0.55 or 1)
    row.check:ClearAllPoints()
    row.check:SetPoint("TOPLEFT", row, "TOPLEFT", source.parent and 15 or 5, -7)
    if source.group or modeRow then
      row.check:Hide()
    else
      row.check:SetTexture(selected and "Interface\\Buttons\\UI-CheckBox-Check"
        or "Interface\\Buttons\\UI-CheckBox-Up")
      row.check:SetAlpha(locked and 0.55 or 1)
      row.check:Show()
    end
    row.label:ClearAllPoints()
    if modeRow then
      row.label:SetPoint("TOPLEFT", row, "TOPLEFT", source.parent and 15 or 5, -4)
      row.label:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    else
      row.label:SetPoint("LEFT", row.check, "RIGHT", 5, 0)
      row.label:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    end
    local count = sourceTaskCounts[source.id]
    local countWarning = sourceTaskCountWarnings[source.id] or sourceTaskCountWarnings.all
    if not countWarning and source.parent == "skillUpgrades" then
      countWarning = sourceTaskCountWarnings.skillUpgrades
    elseif not countWarning and source.parent == "books" then
      countWarning = sourceTaskCountWarnings.books
    elseif not countWarning and source.parent == "availableQuests" then
      countWarning = sourceTaskCountWarnings.availableQuests
    end
    local countSuffix = ""
    if source.id ~= "includeDungeons" then
      countSuffix = type(count) == "number" and string.format(" (%d)", count)
        or countWarning and " (?)"
        or (sourceTaskCountRefreshRunning or sourceTaskCountsDirty) and " (...)" or ""
    end
    row.label:SetText(SourceTitle(source) .. countSuffix)
    SetColor(row.label, locked and MUTED or (selected and ACCENT or TEXT))
    row.bg:SetColorTexture(0.07, 0.09, 0.12, source.parent and 0.35 or 0.55)
    if row.levelGapInput and not row.levelGapInput:HasFocus() then
      row.levelGapInput:SetText(tostring(db[row.levelGapKey]))
    end
    sourceY = sourceY + rowHeight + 2
  end
  settingsFrame.routeObjectiveHeading:ClearAllPoints()
  settingsFrame.routeObjectiveHeading:SetPoint(
    "TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY - 5)
  settingsFrame.routeObjectiveHeading:SetWidth(sourceWidth - 8)
  settingsFrame.routeObjectiveHeading:SetText("ROUTE OBJECTIVE")
  local selectedObjective = ToDo.RouteObjective.Normalize(db.routeObjective)
  for index, option in ipairs(ToDo.SettingsUI.RouteObjectiveOptions) do
    local radio = settingsFrame.routeObjectiveRadios[option.value]
    radio:ClearAllPoints()
    radio:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT",
      4, -sourceY - 20 - (index - 1) * 22)
    radio:SetSize(sourceWidth - 8, 20)
    radio:SetChecked(selectedObjective == option.value)
    if frame.buildingRoute then radio:Disable() else radio:Enable() end
    SetColor(radio.label, selectedObjective == option.value and ACCENT or TEXT)
  end
  settingsFrame.routeObjectiveDescription:ClearAllPoints()
  settingsFrame.routeObjectiveDescription:SetPoint(
    "TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 5, -sourceY - 67)
  settingsFrame.routeObjectiveDescription:SetWidth(sourceWidth - 10)
  settingsFrame.routeObjectiveDescription:SetHeight(32)
  sourceY = sourceY + 104
  local fallbackOption = QuestObjectiveFallbackOption()
  settingsFrame.questFallbackHeading:ClearAllPoints()
  settingsFrame.questFallbackHeading:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY - 5)
  settingsFrame.questFallbackHeading:SetWidth(sourceWidth - 8)
  settingsFrame.questFallbackHeading:SetText("QUEST ITEM FALLBACK")
  settingsFrame.questFallbackButton:ClearAllPoints()
  settingsFrame.questFallbackButton:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY - 23)
  settingsFrame.questFallbackButton:SetSize(sourceWidth, 24)
  settingsFrame.questFallbackButton:SetText(fallbackOption.label)
  sourceY = sourceY + 52
  settingsFrame.optionalRadiusHeading:ClearAllPoints()
  settingsFrame.optionalRadiusHeading:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY - 5)
  settingsFrame.optionalRadiusHeading:SetWidth(sourceWidth - 8)
  settingsFrame.optionalRadiusHeading:SetText("OPTIONAL TASK DISTANCE")
  settingsFrame.optionalRadiusLabel:ClearAllPoints()
  settingsFrame.optionalRadiusLabel:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 5, -sourceY - 25)
  settingsFrame.optionalRadiusLabel:SetText("Include optional tasks within")
  settingsFrame.optionalRadiusInput:ClearAllPoints()
  settingsFrame.optionalRadiusInput:SetPoint("LEFT", settingsFrame.optionalRadiusLabel, "RIGHT", 6, 0)
  if not settingsFrame.optionalRadiusInput:HasFocus() then
    settingsFrame.optionalRadiusInput:SetText(tostring(db.optionalTaskRadius))
  end
  if frame.buildingRoute then settingsFrame.optionalRadiusInput:Disable()
  else settingsFrame.optionalRadiusInput:Enable() end
  settingsFrame.optionalRadiusSuffix:ClearAllPoints()
  settingsFrame.optionalRadiusSuffix:SetPoint("LEFT", settingsFrame.optionalRadiusInput, "RIGHT", 4, 0)
  sourceY = sourceY + 54
  settingsFrame.questObjectiveClusterHeading:ClearAllPoints()
  settingsFrame.questObjectiveClusterHeading:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY - 5)
  settingsFrame.questObjectiveClusterHeading:SetWidth(sourceWidth - 8)
  settingsFrame.questObjectiveClusterHeading:SetText("QUEST OBJECTIVE LOCATION CLUSTERING")
  settingsFrame.questObjectiveClusterLabel:ClearAllPoints()
  settingsFrame.questObjectiveClusterLabel:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 5, -sourceY - 25)
  settingsFrame.questObjectiveClusterLabel:SetText("Group locations within")
  settingsFrame.questObjectiveClusterInput:ClearAllPoints()
  settingsFrame.questObjectiveClusterInput:SetPoint(
    "LEFT", settingsFrame.questObjectiveClusterLabel, "RIGHT", 6, 0)
  if not settingsFrame.questObjectiveClusterInput:HasFocus() then
    settingsFrame.questObjectiveClusterInput:SetText(tostring(db.questObjectiveClusterRadius))
  end
  if frame.buildingRoute then settingsFrame.questObjectiveClusterInput:Disable()
  else settingsFrame.questObjectiveClusterInput:Enable() end
  settingsFrame.questObjectiveClusterSuffix:ClearAllPoints()
  settingsFrame.questObjectiveClusterSuffix:SetPoint(
    "LEFT", settingsFrame.questObjectiveClusterInput, "RIGHT", 4, 0)
  sourceY = sourceY + 54
  settingsFrame.availableQuestDebugButton:ClearAllPoints()
  settingsFrame.availableQuestDebugButton:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY)
  settingsFrame.availableQuestDebugButton:SetSize(sourceWidth, 24)
  settingsFrame.availableQuestDebugButton:SetText(sourceTaskCountRefreshRunning
    and ToDo.AvailableQuest.diagnosticsRequested
    and "Collecting available quest diagnostics..." or "Show available quest diagnostics")
  if frame.buildingRoute or sourceTaskCountRefreshRunning then
    settingsFrame.availableQuestDebugButton:Disable()
  else settingsFrame.availableQuestDebugButton:Enable() end
  sourceY = sourceY + 32
  local blacklistedQuestIDs = {}
  for questID in pairs(db.availableQuestBlacklist) do
    questID = tonumber(questID)
    if Number(questID) and questID > 0 then
      blacklistedQuestIDs[#blacklistedQuestIDs + 1] = math.floor(questID)
    end
  end
  table.sort(blacklistedQuestIDs)
  settingsFrame.availableQuestBlacklistHeading:ClearAllPoints()
  settingsFrame.availableQuestBlacklistHeading:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY)
  settingsFrame.availableQuestBlacklistHeading:SetWidth(sourceWidth - 8)
  settingsFrame.availableQuestBlacklistHeading:SetText(string.format(
    "AVAILABLE QUEST BLACKLIST (%d)", #blacklistedQuestIDs))
  settingsFrame.availableQuestBlacklistHeading:Show()
  sourceY = sourceY + 20
  if #blacklistedQuestIDs == 0 then
    settingsFrame.availableQuestBlacklistEmpty:ClearAllPoints()
    settingsFrame.availableQuestBlacklistEmpty:SetPoint("TOPLEFT",
      settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY)
    settingsFrame.availableQuestBlacklistEmpty:SetWidth(sourceWidth - 8)
    settingsFrame.availableQuestBlacklistEmpty:SetText(
      "None. Use Ignore on an available-quest task to add one.")
    settingsFrame.availableQuestBlacklistEmpty:Show()
    sourceY = sourceY + 28
  else
    settingsFrame.availableQuestBlacklistEmpty:Hide()
    for index, questID in ipairs(blacklistedQuestIDs) do
      local row = settingsFrame.availableQuestBlacklistRows[index]
      if not row then
        row = CreateFrame("Frame", nil, settingsFrame.sourceContent)
        row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.label:SetJustifyH("LEFT")
        row.label:SetWordWrap(false)
        row.removeButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        row.removeButton:SetSize(58, 20)
        row.removeButton:SetText("Remove")
        row.removeButton:SetScript("OnClick", function(self)
          if frame.buildingRoute or not db then return end
          local entry = self:GetParent()
          if not Number(entry.questID) then return end
          db.availableQuestBlacklist[entry.questID] = nil
          InvalidateSourceTaskCounts()
          BuildRoute(false, nil, "Available quest blacklist changed")
        end)
        settingsFrame.availableQuestBlacklistRows[index] = row
      end
      row.questID = questID
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY)
      row:SetSize(sourceWidth, 22)
      row.removeButton:ClearAllPoints()
      row.removeButton:SetPoint("RIGHT", row, "RIGHT", -4, 0)
      row.removeButton:SetEnabled(not frame.buildingRoute)
      row.label:ClearAllPoints()
      row.label:SetPoint("LEFT", row, "LEFT", 4, 0)
      row.label:SetPoint("RIGHT", row.removeButton, "LEFT", -4, 0)
      local title = db.availableQuestBlacklist[questID]
      if type(title) ~= "string" or title == "" then title = "Quest #" .. tostring(questID) end
      row.label:SetText(string.format("%s (#%d)", title, questID))
      row:Show()
      sourceY = sourceY + 24
    end
  end
  for index = #blacklistedQuestIDs + 1, #settingsFrame.availableQuestBlacklistRows do
    settingsFrame.availableQuestBlacklistRows[index]:Hide()
  end
  local blacklistedSpellIDs = {}
  for spellID in pairs(db.classSkillBlacklist) do
    spellID = tonumber(spellID)
    if Number(spellID) and spellID > 0 then
      blacklistedSpellIDs[#blacklistedSpellIDs + 1] = math.floor(spellID)
    end
  end
  table.sort(blacklistedSpellIDs)
  settingsFrame.classSkillBlacklistHeading:ClearAllPoints()
  settingsFrame.classSkillBlacklistHeading:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY)
  settingsFrame.classSkillBlacklistHeading:SetWidth(sourceWidth - 8)
  settingsFrame.classSkillBlacklistHeading:SetText(string.format(
    "CLASS SKILL BLACKLIST (%d)", #blacklistedSpellIDs))
  settingsFrame.classSkillBlacklistHeading:Show()
  sourceY = sourceY + 20
  if #blacklistedSpellIDs == 0 then
    settingsFrame.classSkillBlacklistEmpty:ClearAllPoints()
    settingsFrame.classSkillBlacklistEmpty:SetPoint("TOPLEFT",
      settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY)
    settingsFrame.classSkillBlacklistEmpty:SetWidth(sourceWidth - 8)
    settingsFrame.classSkillBlacklistEmpty:SetText(
      "None. Use Ignore on a class-skill task to add one.")
    settingsFrame.classSkillBlacklistEmpty:Show()
    sourceY = sourceY + 28
  else
    settingsFrame.classSkillBlacklistEmpty:Hide()
    for index, spellID in ipairs(blacklistedSpellIDs) do
      local row = settingsFrame.classSkillBlacklistRows[index]
      if not row then
        row = CreateFrame("Frame", nil, settingsFrame.sourceContent)
        row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.label:SetJustifyH("LEFT")
        row.label:SetWordWrap(false)
        row.removeButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        row.removeButton:SetSize(58, 20)
        row.removeButton:SetText("Remove")
        row.removeButton:SetScript("OnClick", function(self)
          if frame.buildingRoute or not db then return end
          local entry = self:GetParent()
          if not Number(entry.spellID) then return end
          db.classSkillBlacklist[entry.spellID] = nil
          InvalidateSourceTaskCounts()
          BuildRoute(false, nil, "Class skill blacklist changed")
        end)
        settingsFrame.classSkillBlacklistRows[index] = row
      end
      row.spellID = spellID
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY)
      row:SetSize(sourceWidth, 22)
      row.removeButton:ClearAllPoints()
      row.removeButton:SetPoint("RIGHT", row, "RIGHT", -4, 0)
      row.removeButton:SetEnabled(not frame.buildingRoute)
      row.label:ClearAllPoints()
      row.label:SetPoint("LEFT", row, "LEFT", 4, 0)
      row.label:SetPoint("RIGHT", row.removeButton, "LEFT", -4, 0)
      local title = db.classSkillBlacklist[spellID]
      if type(title) ~= "string" or title == "" then
        title = "Class skill #" .. tostring(spellID)
      end
      row.label:SetText(string.format("%s (#%d)", title, spellID))
      row:Show()
      sourceY = sourceY + 24
    end
  end
  for index = #blacklistedSpellIDs + 1, #settingsFrame.classSkillBlacklistRows do
    settingsFrame.classSkillBlacklistRows[index]:Hide()
  end
  local refinementSettings = db.experimentalWalkRefinement
  settingsFrame.walkRefinementHeading:ClearAllPoints()
  settingsFrame.walkRefinementHeading:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY)
  settingsFrame.walkRefinementHeading:SetWidth(sourceWidth - 8)
  settingsFrame.walkRefinementHeading:SetText("EXPERIMENTAL")
  sourceY = sourceY + 19
  settingsFrame.walkRefinementToggle:ClearAllPoints()
  settingsFrame.walkRefinementToggle:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY - 2)
  settingsFrame.walkRefinementToggle.label:ClearAllPoints()
  settingsFrame.walkRefinementToggle.label:SetPoint("LEFT",
    settingsFrame.walkRefinementToggle, "RIGHT", 1, 0)
  settingsFrame.walkRefinementToggle:SetChecked(refinementSettings.enabled == true)
  if frame.buildingRoute then settingsFrame.walkRefinementToggle:Disable()
  else settingsFrame.walkRefinementToggle:Enable() end
  sourceY = sourceY + 27
  settingsFrame.walkRefinementDescription:ClearAllPoints()
  settingsFrame.walkRefinementDescription:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 5, -sourceY)
  settingsFrame.walkRefinementDescription:SetWidth(sourceWidth - 10)
  settingsFrame.walkRefinementDescription:SetHeight(32)
  sourceY = sourceY + 37
  for _, key in ipairs({ "minDistance", "maxDistance", "clusterRadius" }) do
    local input = settingsFrame.walkRefinementInputs[key]
    input.label:ClearAllPoints()
    input.label:SetPoint("LEFT", settingsFrame.sourceContent, "TOPLEFT", 5, -sourceY - 9)
    input:SetPoint("RIGHT", settingsFrame.sourceContent, "TOPRIGHT", -5, -sourceY - 1)
    if not input:HasFocus() then
      input:SetText(tostring(refinementSettings[key]))
    end
    if frame.buildingRoute then input:Disable() else input:Enable() end
    sourceY = sourceY + 23
  end
  sourceY = sourceY + 6
  settingsFrame.fakeWoWStateHeading:ClearAllPoints()
  settingsFrame.fakeWoWStateHeading:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY)
  settingsFrame.fakeWoWStateHeading:SetWidth(sourceWidth - 8)
  sourceY = sourceY + 20
  settingsFrame.fakeWoWStateDescription:ClearAllPoints()
  settingsFrame.fakeWoWStateDescription:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 4, -sourceY)
  settingsFrame.fakeWoWStateDescription:SetWidth(sourceWidth - 8)
  settingsFrame.fakeWoWStateDescription:SetText(
    "Exports character state, XP, goals, and route source settings. Character name, realm, and GUID are excluded. Copy the text into tests/test_states.json, then run python tests\\route_cli.py --test-state <name>.")
  settingsFrame.fakeWoWStateDescription:SetHeight(60)
  sourceY = sourceY + 64
  settingsFrame.fakeWoWStateButton:ClearAllPoints()
  settingsFrame.fakeWoWStateButton:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY)
  settingsFrame.fakeWoWStateButton:SetSize(sourceWidth, 24)
  if frame.buildingRoute then settingsFrame.fakeWoWStateButton:Disable()
  else settingsFrame.fakeWoWStateButton:Enable() end
  sourceY = sourceY + 30
  settingsFrame.fakeWoWStateEditBox:ClearAllPoints()
  settingsFrame.fakeWoWStateEditBox:SetPoint("TOPLEFT",
    settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY)
  settingsFrame.fakeWoWStateEditBox:SetSize(sourceWidth, 100)
  sourceY = sourceY + 106
  settingsFrame.sourceContent:SetHeight(math.max(sourceY, 1))
  if settingsFrame.sourceScroll.UpdateScrollChildRect then
    settingsFrame.sourceScroll:UpdateScrollChildRect()
  end
  settingsFrame.routeButton:ClearAllPoints()
  settingsFrame.routeButton:SetPoint("BOTTOMLEFT", settingsFrame, "BOTTOMLEFT", 12, 48)
  settingsFrame.routeButton:SetWidth(math.max(120, sourceWidth - 64))
  settingsFrame.autoRebuildToggle:ClearAllPoints()
  settingsFrame.autoRebuildToggle:SetPoint("LEFT", settingsFrame.routeButton, "RIGHT", 4, 0)
end

ToDo.AvailableQuest.UpdateDiagnosticsWindow = function(text)
  local window = ToDo.AvailableQuest.diagnosticsWindow
  if not window or not window:IsShown() then return end
  if not text then
    if sourceTaskCountRefreshRunning and ToDo.AvailableQuest.diagnosticsRequested then
      text = "Collecting available quest diagnostics..."
    else
      local details = sourceTaskCountDetails.availableQuests
      if not details or not details.diagnostics then
        if window.lastText then return end
      end
      text = ToDo.AvailableQuest.FormatDiagnostics(details,
        sourceTaskCountWarnings.availableQuests or sourceTaskCountWarnings.all)
    end
  end
  if window.lastText == text then return end
  window.lastText = text
  window.editBox:SetText(text)
  local width = math.max(200, window.scroll:GetWidth() - 12)
  window.content:SetWidth(width)
  window.editBox:SetWidth(width)
  local estimatedLines = 0
  local charsPerLine = math.max(40, math.floor(width / 7))
  for line in text:gmatch("[^\n]+") do
    estimatedLines = estimatedLines + math.max(1, math.ceil(#line / charsPerLine))
  end
  local measuredHeight = window.editBox.GetStringHeight and window.editBox:GetStringHeight() or 0
  local textHeight = math.max(estimatedLines * 16,
    Number(measuredHeight) and measuredHeight or 0)
  window.editBox:SetHeight(math.max(window.scroll:GetHeight(),
    textHeight + 16))
  window.content:SetHeight(window.editBox:GetHeight())
  if window.scroll.UpdateScrollChildRect then window.scroll:UpdateScrollChildRect() end
end

ToDo.AvailableQuest.OpenDiagnostics = function(initialText)
  local window = ToDo.AvailableQuest.diagnosticsWindow
  if not window then
    local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
    window = CreateFrame("Frame", "ToDoTrackerAvailableQuestDiagnostics", UIParent, template)
    window:SetSize(720, 520)
    window:SetPoint("CENTER")
    window:SetFrameStrata("DIALOG")
    window:SetClampedToScreen(true)
    window:SetMovable(true)
    window:EnableMouse(true)
    CreateBackdrop(window)
    window.header = CreateFrame("Frame", nil, window)
    window.header:SetPoint("TOPLEFT", window, "TOPLEFT", 8, -8)
    window.header:SetPoint("TOPRIGHT", window, "TOPRIGHT", -8, -8)
    window.header:SetHeight(38)
    window.header:EnableMouse(true)
    window.header:RegisterForDrag("LeftButton")
    window.header:SetScript("OnDragStart", function() window:StartMoving() end)
    window.header:SetScript("OnDragStop", function() window:StopMovingOrSizing() end)
    window.header.bg = window.header:CreateTexture(nil, "BACKGROUND")
    window.header.bg:SetAllPoints()
    window.header.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
    window.title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    window.title:SetPoint("LEFT", window.header, "LEFT", 12, 0)
    window.title:SetText("Available Quest Diagnostics")
    SetColor(window.title, ACCENT)
    window.close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    window.close:SetPoint("TOPRIGHT", window, "TOPRIGHT", -3, -3)
    window.help = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    window.help:SetPoint("TOPLEFT", window, "TOPLEFT", 14, -52)
    window.help:SetText("Select All, then press Ctrl+C to copy the log.")
    SetColor(window.help, MUTED)
    window.selectAll = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    window.selectAll:SetSize(88, 22)
    window.selectAll:SetPoint("TOPRIGHT", window, "TOPRIGHT", -14, -48)
    window.selectAll:SetText("Select All")
    window.scroll = CreateFrame("ScrollFrame", nil, window, "UIPanelScrollFrameTemplate")
    window.scroll:SetPoint("TOPLEFT", window, "TOPLEFT", 12, -78)
    window.scroll:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -30, 12)
    window.content = CreateFrame("Frame", nil, window.scroll)
    window.content:SetSize(640, 400)
    window.scroll:SetScrollChild(window.content)
    window.editBox = CreateFrame("EditBox", nil, window.content)
    window.editBox:SetMultiLine(true)
    window.editBox:SetAutoFocus(false)
    window.editBox:SetFontObject(ChatFontNormal)
    window.editBox:SetMaxLetters(0)
    window.editBox:SetJustifyH("LEFT")
    window.editBox:SetJustifyV("TOP")
    window.editBox:SetTextInsets(6, 6, 6, 6)
    window.editBox:SetPoint("TOPLEFT", window.content, "TOPLEFT", 0, 0)
    window.editBox:SetScript("OnEscapePressed", function(editBox) editBox:ClearFocus() end)
    window.editBox:SetScript("OnTextChanged", function(editBox, userInput)
      if userInput then
        editBox:SetText(window.lastText)
        editBox:HighlightText()
      end
    end)
    window.editBox:SetScript("OnEditFocusGained", function(editBox) editBox:HighlightText() end)
    window.editBox:SetScript("OnMouseUp", function(editBox) editBox:HighlightText() end)
    window.selectAll:SetScript("OnClick", function()
      window.editBox:SetFocus()
      window.editBox:HighlightText()
    end)
    ToDo.AvailableQuest.diagnosticsWindow = window
  end
  window:Show()
  window:Raise()
  ToDo.AvailableQuest.UpdateDiagnosticsWindow(initialText)
end

local function Render()
  local targeting = ToDo.Targeting
  if type(targeting) == "table" and type(targeting.UpdateSavedMacro) == "function" then
    targeting.UpdateSavedMacro()
  end
  if not frame then return end
  UpdateHeader()
  StartSourceTaskCountRefresh()
  frame.routeHeading:ClearAllPoints()
  frame.routeHeading:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -78)
  frame.routeHeading:SetPoint("RIGHT", frame, "RIGHT", -12, 0)
  local routeTravelLegsByStep = {}
  if not frame.buildingRoute and #routeSteps > 0 then
    local firstIndex = math.max(1, math.floor(tonumber(activeStepIndex) or 1))
    while firstIndex <= #routeSteps
      and routeSteps[firstIndex].objectiveSatisfied == true do
      firstIndex = firstIndex + 1
    end
    local firstStep = routeSteps[firstIndex]
    if firstStep then
      local playerOK, playerPoint = pcall(RouteGeometry.Player)
      if playerOK and HasWorldPoint(playerPoint) then
        if firstStep.hearthstoneBefore and HasWorldPoint(db and db.hearthstoneDestination) then
          playerPoint = db.hearthstoneDestination
        end
        routeTravelLegsByStep[firstIndex] =
          ToDo.RouteOrdering.GetTravelLegs(playerPoint, firstStep.point)
      end
    end
    local taskEdges = ToDo.RouteOrdering.TaskEdges or {}
    for index = firstIndex + 1, #routeSteps do
      local edge = taskEdges[index]
      routeTravelLegsByStep[index] = edge and edge.legs or {}
    end
  end
  local unmappedAfterRouteKey, visibleUnmappedGroups =
    ToDo.RouteOrdering.PartitionUnmappedRows(unmappedGroups, routeSteps)
  local displaySteps = ToDo.RouteOrdering.BuildDisplaySteps(routeSteps,
    routeTravelLegsByStep, unmappedAfterRouteKey)
  frame.routeHeading:SetText(string.format("ROUTE TASKS (%d)", #displaySteps))
  frame.scroll:ClearAllPoints()
  frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -96)
  frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -30, 42)

  local width = math.max(180, frame.scroll:GetWidth() - 24)
  frame.content:SetWidth(width)
  local unmappedCount = CountUnmappedRows(unmappedGroups)
  local visibleUnmappedCount = CountUnmappedRows(visibleUnmappedGroups)
  local visibleRouteTaskCount = 0
  for _, step in ipairs(routeSteps) do
    if step.objectiveSatisfied ~= true then
      visibleRouteTaskCount = visibleRouteTaskCount + 1
    end
  end
  local y = 0
  frame.emptyTasks:ClearAllPoints()
  frame.emptyTasks:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 8, -10)
  frame.emptyTasks:SetPoint("RIGHT", frame.content, "RIGHT", -8, 0)
  frame.emptyTasks:SetHeight(36)
  frame.emptyTasks:SetShown(visibleRouteTaskCount == 0 and unmappedCount == 0)
  if visibleRouteTaskCount == 0 and unmappedCount == 0 then
    frame.emptyTasks:SetText(frame.buildingRoute
      and "Building the route. Progress appears below."
      or (#routeSteps > 0 and "All route tasks are complete."
        or "Build a route to see its tasks here."))
    y = 42
  end
  local hasDeferredTasks = false
  for _, group in ipairs(visibleUnmappedGroups) do
    if group.title == "Quest log capacity" then
      hasDeferredTasks = true
      break
    end
  end
  if visibleUnmappedCount > 0 then
    frame.unmappedHeader:ClearAllPoints()
    frame.unmappedHeader:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
    frame.unmappedHeader:SetSize(width, 24)
    frame.unmappedHeader.label:SetText(string.format("%s %s (%d)",
      unmappedExpanded and "[-]" or "[+]",
      hasDeferredTasks and "TASKS NOT IN ROUTE" or "UNMAPPED TASKS",
      visibleUnmappedCount))
    frame.unmappedHeader:Show()
    y = y + 28
    if unmappedExpanded then
      local usedGroups, usedTasks = 0, 0
      for _, group in ipairs(visibleUnmappedGroups) do
        usedGroups = usedGroups + 1
        local groupHeader = frame.unmappedGroupHeaders[usedGroups]
        if not groupHeader then
          groupHeader = frame.content:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
          groupHeader:SetJustifyH("LEFT")
          frame.unmappedGroupHeaders[usedGroups] = groupHeader
        end
        groupHeader:ClearAllPoints()
        groupHeader:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 8, -y)
        groupHeader:SetPoint("RIGHT", frame.content, "RIGHT", -8, 0)
        groupHeader:SetHeight(18)
        groupHeader:SetText(string.format("%s (%d)", string.upper(group.title), #group.items))
        SetColor(groupHeader, ACCENT)
        groupHeader:Show()
        y = y + 20

        for _, item in ipairs(group.items) do
          usedTasks = usedTasks + 1
          local row = frame.unmappedTaskRows[usedTasks]
          if not row then
            row = NewTaskRow(frame.content)
            frame.unmappedTaskRows[usedTasks] = row
          end
          local step = {}
          for key, value in pairs(item.task or {}) do step[key] = value end
          if not step.kind then
            local fallbackKinds = {
              ["Quest objectives"] = "objective",
              ["Quest turn-ins"] = "turnin",
              ["Flight paths"] = "flightPath",
              ["Skill tasks"] = "professionSkill",
              ["Book pickups"] = "bookPickup",
              ["Book turn-ins"] = "bookTurnIn",
            }
            step.kind = fallbackKinds[group.title] or "unmapped"
          end
          step.questTitle = step.questTitle or item.title
          row.step = step
          row.stepIndex = nil
          row:ClearAllPoints()
          row:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 8, -y)
          local rowWidth = math.max(160, width - 8)
          row:SetWidth(rowWidth)
          row.navButton:Hide()
          row.navButton:SetEnabled(false)
          local blacklistItemID = step.kind == "availableQuest" and tonumber(step.questID)
            or step.kind == "classSkill" and tonumber(step.spellID)
          local blacklistButtonVisible = Number(blacklistItemID)
            and blacklistItemID > 0 and blacklistItemID == math.floor(blacklistItemID)
          row.blacklistButton:SetEnabled(not frame.buildingRoute)
          if blacklistButtonVisible then
            row.blacklistButton:ClearAllPoints()
            row.blacklistButton:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -6, 4)
            row.blacklistButton:Show()
          else
            row.blacklistButton:Hide()
          end
          local questButtonVisible = ToDo.QuestOpening.QuestIDForStep(step) ~= nil
          row.questButton:SetEnabled(not frame.buildingRoute)
          row.questButton:ClearAllPoints()
          if questButtonVisible then
            row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -5)
            row.questButton:Show()
          else
            row.questButton:Hide()
          end
          local rightOffset = questButtonVisible and -58 or -8
          row.kindIcon:ClearAllPoints()
          row.kindIcon:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -8)
          row.kindIcon:SetTexture(TaskSourceIcon(step)
            or "Interface\\Icons\\INV_Misc_QuestionMark")
          row.kindIcon:Show()
          row.category:ClearAllPoints()
          row.category:SetPoint("TOPLEFT", row, "TOPLEFT", 29, -6)
          row.category:SetPoint("RIGHT", row, "RIGHT", rightOffset, 0)
          row.category:SetHeight(14)
          row.category:SetText(step.kind == "unmapped"
            and "UNMAPPED TASK" or TaskSourceLabel(step))
          SetColor(row.category, ACCENT)
          row.title:ClearAllPoints()
          row.title:SetPoint("TOPLEFT", row.category, "BOTTOMLEFT", 0, -2)
          row.title:SetPoint("RIGHT", row, "RIGHT", rightOffset, 0)
          row.title:SetHeight(28)
          row.title:SetText(tostring(step.questTitle))
          SetColor(row.title, TEXT)
          local titleHeight = math.max(18, Number(row.title:GetStringHeight())
            and row.title:GetStringHeight() or 0)
          row.title:SetHeight(titleHeight)
          row.detail:ClearAllPoints()
          row.detail:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -3)
          row.detail:SetPoint("RIGHT", row, "RIGHT", -8, 0)
          SetColor(row.detail, MUTED)
          local detailLines = {}
          local objective = step.kind == "turnin"
            and (step.futureTurnIn and "Future quest hand-in" or "Quest hand-in")
            or step.objectiveText
          if step.futureUntilAccepted and step.kind == "turnin" then
            objective = "Future quest hand-in (after acceptance and objectives)"
          elseif (step.futureUntilAccepted
            or (step.kind == "objective" and step.futureQuestStage))
            and type(objective) == "string" then
            objective = "Future: " .. objective
          end
          if type(objective) == "string" and objective ~= "" then
            detailLines[#detailLines + 1] = "Objective: " .. objective
          end
          if type(step.progressText) == "string" and step.progressText ~= "" then
            detailLines[#detailLines + 1] = "Progress: " .. step.progressText
          end
          for _, detail in ipairs(step.details or {}) do
            detailLines[#detailLines + 1] = "   - " .. tostring(detail)
          end
          detailLines[#detailLines + 1] = "Why: " .. tostring(item.reason)
          row.detail:SetHeight(#detailLines * 14)
          row.detail:SetText(table.concat(detailLines, "\n"))
          local detailHeight = math.max(14, Number(row.detail:GetStringHeight())
            and row.detail:GetStringHeight() or 0)
          row.detail:SetHeight(detailHeight)
          local rowHeight = math.max(94, 54 + detailHeight)
          if blacklistButtonVisible then rowHeight = rowHeight + 24 end
          row:SetSize(rowWidth, rowHeight)
          row.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
          row:Show()
          y = y + rowHeight + 4
        end
      end
      for index = usedGroups + 1, #frame.unmappedGroupHeaders do
        frame.unmappedGroupHeaders[index]:Hide()
      end
      for index = usedTasks + 1, #frame.unmappedTaskRows do
        frame.unmappedTaskRows[index]:Hide()
      end
    else
      for _, groupHeader in ipairs(frame.unmappedGroupHeaders) do groupHeader:Hide() end
      for _, row in ipairs(frame.unmappedTaskRows) do row:Hide() end
    end
  else
    frame.unmappedHeader:Hide()
    for _, groupHeader in ipairs(frame.unmappedGroupHeaders) do groupHeader:Hide() end
    for _, row in ipairs(frame.unmappedTaskRows) do row:Hide() end
  end
  local startGapText, startGapLines
  local startGapStepIndex = activeStepIndex
  if not startGapStepIndex
    or not routeSteps[startGapStepIndex]
    or routeSteps[startGapStepIndex].objectiveSatisfied == true then
    startGapStepIndex = nil
    for index, step in ipairs(routeSteps) do
      if step.objectiveSatisfied ~= true then
        startGapStepIndex = index
        break
      end
    end
  end
  local nextStep = startGapStepIndex and routeSteps[startGapStepIndex]
  if nextStep then startGapText, startGapLines = ToDo.RouteStartGapText(nextStep) end
  if startGapText then
    if not routeStartGapRow then routeStartGapRow = NewRouteGapRow(frame.content) end
    local gapHeight = math.max(20, startGapLines * 14 + 6)
    routeStartGapRow:ClearAllPoints()
    routeStartGapRow:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
    routeStartGapRow:SetSize(width, gapHeight)
    routeStartGapRow.label:SetText(startGapText)
    if not ToDo.Ports.InCombat() then
      local useHearthstone = nextStep and nextStep.hearthstoneBefore
        and not frame.buildingRoute
      local button = routeStartGapRow.useHearthstone
      if not button.hearthstoneAction then
        button:SetAttribute("type", "item")
        button:SetAttribute("item", "item:6948")
        button.hearthstoneAction = true
      end
      routeStartGapRow.label:ClearAllPoints()
      routeStartGapRow.label:SetPoint("TOPLEFT", routeStartGapRow, "TOPLEFT", 12, -3)
      routeStartGapRow.label:SetPoint("RIGHT",
        useHearthstone and button or routeStartGapRow,
        useHearthstone and "LEFT" or "RIGHT", useHearthstone and -6 or -8, 0)
      if useHearthstone then button:Show() else button:Hide() end
    end
    routeStartGapRow:Show()
    y = y + gapHeight + 4
  elseif routeStartGapRow then
    routeStartGapRow:Hide()
  end
  for index = 1, #routeSteps do
    if not rows[index] then rows[index] = NewTaskRow(frame.content) end
  end
  local usedTravelRows, usedAfterEntryRows, displayStepIndex, usedGapRows = 0, 0, 1, 0
  local nextVisibleStepIndex, nextVisibleIndex = {}, nil
  for index = #routeSteps, 1, -1 do
    nextVisibleStepIndex[index] = nextVisibleIndex
    if routeSteps[index].objectiveSatisfied ~= true then
      nextVisibleIndex = index
    end
  end
  for index, step in ipairs(routeSteps) do
    if step.objectiveSatisfied == true then
      if rows[index] then rows[index]:Hide() end
    else
    while displaySteps[displayStepIndex]
      and displaySteps[displayStepIndex].type == "travel" do
      local displayStep = displaySteps[displayStepIndex]
      local travel = displayStep.leg
      usedTravelRows = usedTravelRows + 1
      local travelRow = routeTravelRows[usedTravelRows]
      if not travelRow then
        travelRow = NewTravelTaskRow(frame.content)
        routeTravelRows[usedTravelRows] = travelRow
      end
      local isBoat = travel.k == "boat" or travel.k == "zeppelin"
      travelRow.stepIndex = displayStep.stepIndex
      travelRow.leg = travel
      travelRow.kindIcon:SetTexture(isBoat and "Interface\\Icons\\INV_Misc_Boat_01"
        or "Interface\\MINIMAP\\TRACKING\\FlightMaster")
      travelRow.navButton:SetEnabled(not frame.buildingRoute)
      travelRow:ClearAllPoints()
      travelRow:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
      travelRow:SetSize(width, 38)
      travelRow.category:SetText(isBoat and "BOAT TASK"
        or travel.k == "tram" and "TRAM TASK" or "TRAVEL TASK")
      SetColor(travelRow.category, ACCENT)
      local transitVerb = travel.k == "boat" and "Take boat to "
        or travel.k == "zeppelin" and "Take zeppelin to "
        or travel.k == "tram" and "Take tram to " or "Take flight to "
      travelRow.title:SetText(transitVerb .. StepLocation({ point = travel.b }))
      local travelDetails = { "Board at " .. StepLocation({ point = travel.a }) }
      local travelDuration = DurationText(Number(travel.ride) and travel.ride or travel.s)
      if travelDuration then travelDetails[#travelDetails + 1] = "~" .. travelDuration end
      if Number(travel.wait) and travel.wait > 0 then
        local waitDuration = DurationText(travel.wait)
        if waitDuration then travelDetails[#travelDetails + 1] = "wait " .. waitDuration end
      end
      travelRow.detail:SetText(table.concat(travelDetails, " · "))
      travelRow:Show()
      y = y + 42
      displayStepIndex = displayStepIndex + 1
    end
    local taskDisplayStep = displaySteps[displayStepIndex]
    if type(taskDisplayStep) ~= "table" or taskDisplayStep.type ~= "task"
      or taskDisplayStep.stepIndex ~= index then
      error("The typed route display is out of sync with route tasks.")
    end
    step = taskDisplayStep.task
    displayStepIndex = displayStepIndex + 1
    local row = rows[index]
    row.step = step
    row.stepIndex = index
    local questButtonVisible = ToDo.QuestOpening.QuestIDForStep(step) ~= nil
    row.questButton:SetEnabled(not frame.buildingRoute)
    if questButtonVisible then
      row.questButton:ClearAllPoints()
      row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -52, -5)
      row.questButton:Show()
    else
      row.questButton:Hide()
    end
    row.navButton:SetEnabled(not frame.buildingRoute
      and not step.futureUntilAccepted and not step.futureTurnIn)
    local actionButtonTextOffset = questButtonVisible and -104 or -52
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
    local active = index == activeStepIndex
    local icon = TaskSourceIcon(step)
    if icon then
      row.kindIcon:SetTexture(icon)
      row.kindIcon:ClearAllPoints()
      row.kindIcon:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -5)
      row.kindIcon:Show()
    else
      row.kindIcon:Hide()
    end
    row.category:ClearAllPoints()
    row.category:SetPoint("TOPLEFT", row, "TOPLEFT", icon and 27 or 10, -6)
    row.category:SetPoint("RIGHT", row, "RIGHT", actionButtonTextOffset, 0)
    row.category:SetText(TaskSourceLabel(step))
    SetColor(row.category, ACCENT)
    row.title:ClearAllPoints()
    row.title:SetPoint("TOPLEFT", row.category, "BOTTOMLEFT", 0, -1)
    row.title:SetPoint("RIGHT", row, "RIGHT", actionButtonTextOffset, 0)
    row.title:SetHeight(28)
    row.title:SetText(tostring(step.questTitle))
    SetColor(row.title, active and ACCENT or TEXT)
    row.detail:ClearAllPoints()
    row.detail:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -2)
    row.detail:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row.detail:SetHeight(40)
    local objective = step.kind == "turnin"
      and (step.futureTurnIn and "Complete objectives, then turn in this quest"
        or "Turn in this quest")
      or tostring(step.objectiveText)
    if step.progressText then objective = objective .. " (" .. step.progressText .. ")" end
    local detailLines = { string.format("%02d. %s", index, objective) }
    for _, detail in ipairs(step.details or {}) do
      detailLines[#detailLines + 1] = "   - " .. tostring(detail)
    end
    detailLines[#detailLines + 1] =
      ToDo.RouteOrdering.TaskEstimateDescription(step)
    detailLines[#detailLines + 1] = "Location: " .. StepLocation(step)
    row.detail:SetHeight(math.max(40, #detailLines * 14))
    row.detail:SetText(table.concat(detailLines, "\n"))
    SetColor(row.detail, MUTED)
    local rowHeight = math.max(94, 54 + row.detail:GetHeight())
    local blacklistItemID = step.kind == "availableQuest" and tonumber(step.questID)
      or step.kind == "classSkill" and tonumber(step.spellID)
    local blacklistButtonVisible = Number(blacklistItemID)
      and blacklistItemID > 0 and blacklistItemID == math.floor(blacklistItemID)
    if blacklistButtonVisible then rowHeight = rowHeight + 24 end
    row:SetSize(width, rowHeight)
    row.blacklistButton:SetEnabled(not frame.buildingRoute)
    if blacklistButtonVisible then
      row.blacklistButton:ClearAllPoints()
      row.blacklistButton:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -6, 4)
      row.blacklistButton:Show()
    else
      row.blacklistButton:Hide()
    end
    row.bg:SetColorTexture(active and 0.1 or 0.07, active and 0.18 or 0.09,
      active and 0.18 or 0.12, active and 0.82 or 0.72)
    row:Show()
    y = y + rowHeight + 4
    while displaySteps[displayStepIndex]
      and displaySteps[displayStepIndex].type == "unmappedTask"
      and displaySteps[displayStepIndex].stepIndex == index do
      local displayStep = displaySteps[displayStepIndex]
      displayStepIndex = displayStepIndex + 1
      local item = displayStep.item or {}
      local followUp = type(item.task) == "table" and item.task or {}
      usedAfterEntryRows = usedAfterEntryRows + 1
      local followUpRow = frame.dungeonFollowUpRows[usedAfterEntryRows]
      if not followUpRow then
        followUpRow = NewTaskRow(frame.content)
        frame.dungeonFollowUpRows[usedAfterEntryRows] = followUpRow
      end
      followUpRow.step = followUp
      followUpRow.stepIndex = nil
      followUpRow.navButton:SetEnabled(false)
      followUpRow.navButton:Hide()
      local questButtonVisible = ToDo.QuestOpening.QuestIDForStep(followUp) ~= nil
      followUpRow.questButton:SetEnabled(not frame.buildingRoute)
      followUpRow.questButton:ClearAllPoints()
      if questButtonVisible then
        followUpRow.questButton:SetPoint("TOPRIGHT", followUpRow, "TOPRIGHT", -6, -5)
        followUpRow.questButton:Show()
      else
        followUpRow.questButton:Hide()
      end
      followUpRow.blacklistButton:SetEnabled(false)
      followUpRow.blacklistButton:Hide()
      followUpRow:ClearAllPoints()
      followUpRow:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 8, -y)
      local followUpWidth = math.max(160, width - 8)
      followUpRow:SetWidth(followUpWidth)
      local rightOffset = questButtonVisible and -58 or -8
      followUpRow.kindIcon:ClearAllPoints()
      followUpRow.kindIcon:SetPoint("TOPLEFT", followUpRow, "TOPLEFT", 8, -8)
      followUpRow.kindIcon:SetTexture(TaskSourceIcon(followUp)
        or "Interface\\Icons\\INV_Misc_QuestionMark")
      followUpRow.kindIcon:Show()
      followUpRow.category:ClearAllPoints()
      followUpRow.category:SetPoint("TOPLEFT", followUpRow, "TOPLEFT", 29, -6)
      followUpRow.category:SetPoint("RIGHT", followUpRow, "RIGHT", rightOffset, 0)
      followUpRow.category:SetHeight(14)
      followUpRow.category:SetText("UNMAPPED OBJECTIVE - AFTER ENTRY")
      SetColor(followUpRow.category, ACCENT)
      followUpRow.title:ClearAllPoints()
      followUpRow.title:SetPoint("TOPLEFT", followUpRow.category, "BOTTOMLEFT", 0, -2)
      followUpRow.title:SetPoint("RIGHT", followUpRow, "RIGHT", rightOffset, 0)
      followUpRow.title:SetHeight(28)
      followUpRow.title:SetText(tostring(followUp.questTitle or item.title or "Unmapped objective"))
      SetColor(followUpRow.title, TEXT)
      local titleHeight = math.max(18, Number(followUpRow.title:GetStringHeight())
        and followUpRow.title:GetStringHeight() or 0)
      followUpRow.title:SetHeight(titleHeight)
      followUpRow.detail:ClearAllPoints()
      followUpRow.detail:SetPoint("TOPLEFT", followUpRow.title, "BOTTOMLEFT", 0, -3)
      followUpRow.detail:SetPoint("RIGHT", followUpRow, "RIGHT", -8, 0)
      SetColor(followUpRow.detail, MUTED)
      local detailLines = {}
      if type(followUp.objectiveText) == "string" and followUp.objectiveText ~= "" then
        detailLines[#detailLines + 1] = "Objective: " .. followUp.objectiveText
      end
      if type(followUp.progressText) == "string" and followUp.progressText ~= "" then
        detailLines[#detailLines + 1] = "Progress: " .. followUp.progressText
      end
      for _, detail in ipairs(followUp.details or {}) do
        detailLines[#detailLines + 1] = "   - " .. tostring(detail)
      end
      detailLines[#detailLines + 1] = "Why: " .. tostring(item.reason or "No location was resolved.")
      followUpRow.detail:SetHeight(#detailLines * 14)
      followUpRow.detail:SetText(table.concat(detailLines, "\n"))
      local detailHeight = math.max(14, Number(followUpRow.detail:GetStringHeight())
        and followUpRow.detail:GetStringHeight() or 0)
      followUpRow.detail:SetHeight(detailHeight)
      local followUpHeight = math.max(94, 54 + detailHeight)
      followUpRow:SetSize(followUpWidth, followUpHeight)
      followUpRow.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
      followUpRow:Show()
      y = y + followUpHeight + 4
    end
    local nextIndex = nextVisibleStepIndex[index]
    if nextIndex then
      usedGapRows = usedGapRows + 1
      local gap = routeGapRows[usedGapRows]
      if not gap then
        gap = NewRouteGapRow(frame.content)
        routeGapRows[usedGapRows] = gap
      end
      local nextStep = routeSteps[nextIndex]
      local edge = ToDo.RouteOrdering.TaskEdges
        and ToDo.RouteOrdering.TaskEdges[nextIndex]
      local text, lineCount = ToDo.RouteGapText(step, nextStep, edge)
      local gapHeight = math.max(20, lineCount * 14 + 6)
      gap:ClearAllPoints()
      gap:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
      gap:SetSize(width, gapHeight)
      gap.label:SetText(text)
      if not ToDo.Ports.InCombat() then
        local useHearthstone = nextStep.hearthstoneBefore
          and not frame.buildingRoute
        local button = gap.useHearthstone
        if not button.hearthstoneAction then
          button:SetAttribute("type", "item")
          button:SetAttribute("item", "item:6948")
          button.hearthstoneAction = true
        end
        gap.label:ClearAllPoints()
        gap.label:SetPoint("TOPLEFT", gap, "TOPLEFT", 12, -3)
        gap.label:SetPoint("RIGHT", useHearthstone and button or gap,
          useHearthstone and "LEFT" or "RIGHT", useHearthstone and -6 or -8, 0)
        if useHearthstone then button:Show() else button:Hide() end
      end
      gap:Show()
      y = y + gapHeight + 4
    end
    end
  end
  for index = usedTravelRows + 1, #routeTravelRows do routeTravelRows[index]:Hide() end
  for index = usedAfterEntryRows + 1, #frame.dungeonFollowUpRows do
    frame.dungeonFollowUpRows[index]:Hide()
  end
  for index = #routeSteps + 1, #rows do rows[index]:Hide() end
  for index = usedGapRows + 1, #routeGapRows do routeGapRows[index]:Hide() end
  frame.content:SetWidth(width)
  frame.content:SetHeight(math.max(y, frame.scroll:GetHeight()))
  if frame.scroll.UpdateScrollChildRect then frame.scroll:UpdateScrollChildRect() end
end

local function CreateWindow()
  local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
  frame = CreateFrame("Frame", "ToDoTrackerFrame", UIParent, template)
  frame:SetSize(600, 560)
  frame:SetFrameStrata("DIALOG")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  if type(frame.SetResizable) == "function" then frame:SetResizable(true) end
  if type(frame.SetResizeBounds) == "function" then
    frame:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
  else
    if type(frame.SetMinResize) == "function" then frame:SetMinResize(MIN_WIDTH, MIN_HEIGHT) end
    if type(frame.SetMaxResize) == "function" then frame:SetMaxResize(MAX_WIDTH, MAX_HEIGHT) end
  end
  frame:EnableMouse(true)
  CreateBackdrop(frame)
  PlaceWindow()

  frame.header = CreateFrame("Frame", nil, frame)
  frame.header:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -8)
  frame.header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -8)
  frame.header:SetHeight(40)
  frame.header:EnableMouse(true)
  frame.header:RegisterForDrag("LeftButton")
  frame.header:SetScript("OnDragStart", function() frame:StartMoving() end)
  frame.header:SetScript("OnDragStop", function()
    frame:StopMovingOrSizing()
    SaveWindowPosition()
  end)
  frame.header.bg = frame.header:CreateTexture(nil, "BACKGROUND")
  frame.header.bg:SetAllPoints()
  frame.header.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
  frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  frame.title:SetPoint("LEFT", frame.header, "LEFT", 12, 0)
  frame.title:SetText("ToDo Tracker")
  SetColor(frame.title, ACCENT)
  frame.close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -3, -3)
  frame.settingsButton = CreateFrame("Button", nil, frame.header)
  frame.settingsButton:SetSize(22, 22)
  frame.settingsButton:SetPoint("RIGHT", frame.close, "LEFT", -2, 0)
  frame.settingsButton:SetNormalTexture("Interface\\Icons\\INV_Misc_Gear_01")
  frame.settingsButton:SetPushedTexture("Interface\\Icons\\INV_Misc_Gear_01")
  frame.settingsButton:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
  frame.settingsButton:SetScript("OnClick", OpenSettingsWindow)
  frame.settingsButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Settings", 1, 1, 1)
    GameTooltip:AddLine("Open task sources and navigation settings.", 0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  frame.settingsButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.goalsButton = CreateFrame("Button", nil, frame.header, "UIPanelButtonTemplate")
  frame.goalsButton:SetSize(58, 22)
  frame.goalsButton:SetPoint("RIGHT", frame.settingsButton, "LEFT", -2, 0)
  frame.goalsButton:SetText("Goals")
  frame.goalsButton:SetScript("OnClick", function()
    if ToDo.GoalUI.Toggle then ToDo.GoalUI.Toggle() end
  end)
  frame.goalsButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Goals", 1, 1, 1)
    GameTooltip:AddLine("Choose character outcomes and route toward them.", 0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  frame.goalsButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.explorerButton = CreateFrame("Button", nil, frame.header, "UIPanelButtonTemplate")
  frame.explorerButton:SetSize(62, 22)
  frame.explorerButton:SetPoint("RIGHT", frame.goalsButton, "LEFT", -2, 0)
  frame.explorerButton:SetText("State")
  frame.explorerButton:SetScript("OnClick", function()
    if ToDo.TaskExplorer and type(ToDo.TaskExplorer.Open) == "function" then
      ToDo.TaskExplorer.Open()
    else
      ToDo.LogDiagnostic("Task Explorer", "Task Explorer is unavailable.")
    end
  end)
  frame.explorerButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Task Explorer", 1, 1, 1)
    GameTooltip:AddLine("Inspect current flight, quest, book, and skill state.", 0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  frame.explorerButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.progress = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.progress:SetPoint("TOPLEFT", frame.header, "BOTTOMLEFT", 10, -6)
  frame.progress:SetPoint("RIGHT", frame.header, "BOTTOMRIGHT", -10, -6)
  frame.progress:SetJustifyH("LEFT")
  SetColor(frame.progress, MUTED)
  frame.refinementProgress = CreateFrame("StatusBar", nil, frame)
  frame.refinementProgress:SetPoint("TOPLEFT", frame.progress, "BOTTOMLEFT", 0, -3)
  frame.refinementProgress:SetPoint("RIGHT", frame.progress, "RIGHT", 0, 0)
  frame.refinementProgress:SetHeight(4)
  frame.refinementProgress:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
  frame.refinementProgress:SetStatusBarColor(ACCENT[1], ACCENT[2], ACCENT[3], 0.9)
  frame.refinementProgress:SetMinMaxValues(0, 1)
  frame.refinementProgress:SetValue(0)
  frame.refinementProgress.bg = frame.refinementProgress:CreateTexture(nil, "BACKGROUND")
  frame.refinementProgress.bg:SetAllPoints()
  frame.refinementProgress.bg:SetColorTexture(0.07, 0.09, 0.12, 0.9)
  frame.refinementProgress:Hide()

  frame.routeHeading = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  frame.routeHeading:SetText("ROUTE TASKS")
  SetColor(frame.routeHeading, ACCENT)

  frame.scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -96)
  frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -30, 42)
  frame.content = CreateFrame("Frame", nil, frame.scroll)
  frame.content:SetSize(320, 1)
  frame.scroll:SetScrollChild(frame.content)
  frame.unmappedGroupHeaders = {}
  frame.unmappedTaskRows = {}
  frame.dungeonFollowUpRows = {}
  frame.emptyTasks = frame.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.emptyTasks:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 8, -10)
  frame.emptyTasks:SetPoint("RIGHT", frame.content, "RIGHT", -8, 0)
  frame.emptyTasks:SetJustifyH("LEFT")
  frame.emptyTasks:SetWordWrap(true)
  SetColor(frame.emptyTasks, MUTED)
  frame.unmappedHeader = CreateFrame("Button", nil, frame.content)
  frame.unmappedHeader:SetHeight(24)
  frame.unmappedHeader.bg = frame.unmappedHeader:CreateTexture(nil, "BACKGROUND")
  frame.unmappedHeader.bg:SetAllPoints()
  frame.unmappedHeader.bg:SetColorTexture(0.1, 0.12, 0.15, 0.9)
  frame.unmappedHeader.highlight = frame.unmappedHeader:CreateTexture(nil, "HIGHLIGHT")
  frame.unmappedHeader.highlight:SetAllPoints()
  frame.unmappedHeader.highlight:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.12)
  frame.unmappedHeader:SetHighlightTexture(frame.unmappedHeader.highlight)
  frame.unmappedHeader.label = frame.unmappedHeader:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  frame.unmappedHeader.label:SetPoint("LEFT", frame.unmappedHeader, "LEFT", 8, 0)
  frame.unmappedHeader.label:SetJustifyH("LEFT")
  SetColor(frame.unmappedHeader.label, ACCENT)
  frame.unmappedHeader:SetScript("OnClick", function()
    if frame.buildingRoute then return end
    unmappedExpanded = not unmappedExpanded
    frame:Render()
  end)
  frame.unmappedHeader:Hide()
  frame.status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.status:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 10)
  frame.status:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
  frame.status:SetJustifyH("LEFT")
  frame.status:SetWordWrap(true)
  frame.status:SetText("Quest objectives are ordered by ToDo Tracker.")
  SetColor(frame.status, MUTED)
  frame.resizeGrip = CreateFrame("Button", nil, frame)
  frame.resizeGrip:SetSize(16, 16)
  frame.resizeGrip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -7, 7)
  frame.resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
  frame.resizeGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
  frame.resizeGrip:RegisterForDrag("LeftButton")
  frame.resizeGrip:SetScript("OnDragStart", function() frame:StartSizing("BOTTOMRIGHT") end)
  frame.resizeGrip:SetScript("OnDragStop", function()
    frame:StopMovingOrSizing()
    SaveWindowPosition()
    Render()
  end)
  frame.Render = Render
  frame:SetScript("OnSizeChanged", Render)
  frame:SetScript("OnUpdate", function(self, elapsed)
    if not self:IsShown() or #routeSteps == 0 then return end
    routeStartGapElapsed = routeStartGapElapsed + elapsed
    if routeStartGapElapsed < 0.5 then return end
    routeStartGapElapsed = 0
    if not routeStartGapRow or not routeStartGapRow:IsShown() then return end

    local nextStep = routeSteps[activeStepIndex] or routeSteps[1]
    if not nextStep then return end
    local text, lineCount = ToDo.RouteStartGapText(nextStep)
    if not text then return end
    routeStartGapRow.label:SetText(text)
    local gapHeight = math.max(20, lineCount * 14 + 6)
    if math.abs(routeStartGapRow:GetHeight() - gapHeight) > 0.1 then Render() end
  end)
  frame:Hide()
  UISpecialFrames = UISpecialFrames or {}
  UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerFrame"
  Render()
end

CreateSettingsWindow = function()
  if settingsFrame then return end
  if not frame then CreateWindow() end

  local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
  settingsFrame = CreateFrame("Frame", "ToDoTrackerSettingsFrame", UIParent, template)
  settingsFrame:SetSize(SETTINGS_WIDTH, SETTINGS_HEIGHT)
  settingsFrame:SetFrameStrata("DIALOG")
  settingsFrame:SetClampedToScreen(true)
  settingsFrame:SetMovable(true)
  settingsFrame:EnableMouse(true)
  CreateBackdrop(settingsFrame)
  PlaceSettingsWindow()

  settingsFrame.header = CreateFrame("Frame", nil, settingsFrame)
  settingsFrame.header:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 8, -8)
  settingsFrame.header:SetPoint("TOPRIGHT", settingsFrame, "TOPRIGHT", -8, -8)
  settingsFrame.header:SetHeight(40)
  settingsFrame.header:EnableMouse(true)
  settingsFrame.header:RegisterForDrag("LeftButton")
  settingsFrame.header:SetScript("OnDragStart", function() settingsFrame:StartMoving() end)
  settingsFrame.header:SetScript("OnDragStop", function()
    settingsFrame:StopMovingOrSizing()
    SaveSettingsWindowPosition()
  end)
  settingsFrame.header.bg = settingsFrame.header:CreateTexture(nil, "BACKGROUND")
  settingsFrame.header.bg:SetAllPoints()
  settingsFrame.header.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
  settingsFrame.title = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  settingsFrame.title:SetPoint("LEFT", settingsFrame.header, "LEFT", 12, 0)
  settingsFrame.title:SetText("ToDo Tracker Settings")
  SetColor(settingsFrame.title, ACCENT)
  settingsFrame.close = CreateFrame("Button", nil, settingsFrame, "UIPanelCloseButton")
  settingsFrame.close:SetPoint("TOPRIGHT", settingsFrame, "TOPRIGHT", -3, -3)

  settingsFrame.navigationHeading = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  settingsFrame.navigationHeading:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 12, -58)
  settingsFrame.navigationHeading:SetText("ROUTE NAVIGATION")
  SetColor(settingsFrame.navigationHeading, ACCENT)

  settingsFrame.routeDisplayToggles = {}
  local routeDisplayOptions = {
    { id = "blizzardWaypoint", label = "Blizzard", help = "Set the Blizzard user waypoint and supertrack it immediately. MapWise may manage this same waypoint while its route is active.", x = 12, width = 105 },
    { id = "mapWiseRoute", label = "MapWise", help = "Calculate and display this task's route in MapWise. ToDo Tracker clears only the MapWise route it created.", x = 132, width = 105 },
    { id = "tomTomArrow", label = "TomTom", help = "Show a temporary TomTom waypoint for the current task; it is removed when this option is turned off or the route changes.", x = 252, width = 110 },
  }
  for _, option in ipairs(routeDisplayOptions) do
    local displayID, displayLabel, displayHelp = option.id, option.label, option.help
    local toggle = CreateFrame("CheckButton", nil, settingsFrame, "UICheckButtonTemplate")
    toggle:SetSize(22, 22)
    toggle:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", option.x, -76)
    toggle.label = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    toggle.label:SetPoint("LEFT", toggle, "RIGHT", 1, 0)
    toggle.label:SetText(displayLabel)
    SetColor(toggle.label, TEXT)
    if toggle.SetHitRectInsets then toggle:SetHitRectInsets(0, -option.width, 0, 0) end
    toggle:SetScript("OnClick", function(self)
      if frame.buildingRoute then
        self:SetChecked(db.routeDisplays[displayID] == true)
        return
      end
      ToggleRouteDisplay(displayID, self:GetChecked() == true)
    end)
    toggle:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine(displayLabel, 1, 1, 1)
      GameTooltip:AddLine(displayHelp, 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    toggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
    settingsFrame.routeDisplayToggles[option.id] = toggle
  end

  settingsFrame.autoOpenToggle = CreateFrame("CheckButton", nil, settingsFrame, "UICheckButtonTemplate")
  settingsFrame.autoOpenToggle:SetSize(22, 22)
  settingsFrame.autoOpenToggle:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 12, -104)
  settingsFrame.autoOpenToggle.label = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.autoOpenToggle.label:SetPoint("LEFT", settingsFrame.autoOpenToggle, "RIGHT", 1, 0)
  settingsFrame.autoOpenToggle.label:SetText("Open route tasks on login")
  SetColor(settingsFrame.autoOpenToggle.label, TEXT)
  if settingsFrame.autoOpenToggle.SetHitRectInsets then
    settingsFrame.autoOpenToggle:SetHitRectInsets(0, -180, 0, 0)
  end
  settingsFrame.autoOpenToggle:SetScript("OnClick", function(self)
    if frame.buildingRoute then
      self:SetChecked(db.openOnLogin == true)
      return
    end
    db.openOnLogin = self:GetChecked() == true
    SetStatus(db.openOnLogin
      and "Route tasks will open, build, and activate navigation on login/reload."
      or "Route tasks will not open or build automatically on login/reload.")
  end)
  settingsFrame.autoOpenToggle:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Open route tasks on login", 1, 1, 1)
    GameTooltip:AddLine("When enabled, ToDo Tracker opens the task window, builds a route, and applies the saved navigation options after the player enters the world.", 0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  settingsFrame.autoOpenToggle:SetScript("OnLeave", function() GameTooltip:Hide() end)

  settingsFrame.autoLoadCatalogsToggle = CreateFrame(
    "CheckButton", nil, settingsFrame, "UICheckButtonTemplate")
  settingsFrame.autoLoadCatalogsToggle:SetSize(22, 22)
  settingsFrame.autoLoadCatalogsToggle:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 12, -132)
  settingsFrame.autoLoadCatalogsToggle.label = settingsFrame:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.autoLoadCatalogsToggle.label:SetPoint(
    "LEFT", settingsFrame.autoLoadCatalogsToggle, "RIGHT", 1, 0)
  settingsFrame.autoLoadCatalogsToggle.label:SetText("Load catalogs automatically")
  SetColor(settingsFrame.autoLoadCatalogsToggle.label, TEXT)
  if settingsFrame.autoLoadCatalogsToggle.SetHitRectInsets then
    settingsFrame.autoLoadCatalogsToggle:SetHitRectInsets(0, -180, 0, 0)
  end
  settingsFrame.autoLoadCatalogsToggle:SetScript("OnClick", function(self)
    if frame.buildingRoute then
      self:SetChecked(db.autoLoadCatalogs == true)
      return
    end
    db.autoLoadCatalogs = self:GetChecked() == true
    if db.autoLoadCatalogs then
      local catalog = ToDo.MasterDataCatalog
      if type(catalog) ~= "table" or type(catalog.Initialize) ~= "function" then
        SetStatus("Catalog auto-load is enabled, but the catalog loader is unavailable.")
        return
      end
      local loaded, reason = catalog.Initialize()
      if not loaded then
        SetStatus("Catalog load failed: " .. tostring(reason))
        return
      end
      SetStatus("Catalog auto-load is enabled.")
    else
      SetStatus("Catalog auto-load is disabled; use Load all in Task Explorer.")
    end
  end)
  settingsFrame.autoLoadCatalogsToggle:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Load catalogs automatically", 1, 1, 1)
    GameTooltip:AddLine(
      "When disabled, master catalogs are loaded only from Task Explorer's Load all button.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  settingsFrame.autoLoadCatalogsToggle:SetScript(
    "OnLeave", function() GameTooltip:Hide() end)

  settingsFrame.sourceHeading = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  settingsFrame.sourceHeading:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 12, -132)
  settingsFrame.sourceHeading:SetText("TASK SOURCES")
  SetColor(settingsFrame.sourceHeading, ACCENT)
  settingsFrame.sourceScroll = CreateFrame("ScrollFrame", nil, settingsFrame, "UIPanelScrollFrameTemplate")
  settingsFrame.sourceContent = CreateFrame("Frame", nil, settingsFrame.sourceScroll)
  settingsFrame.sourceContent:SetSize(320, 1)
  settingsFrame.sourceScroll:SetScrollChild(settingsFrame.sourceContent)
  settingsFrame.routeObjectiveHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  SetColor(settingsFrame.routeObjectiveHeading, ACCENT)
  settingsFrame.routeObjectiveRadios = {}
  for _, option in ipairs(ToDo.SettingsUI.RouteObjectiveOptions) do
    local value = option.value
    local radio = ToDo.SettingsUI.NewRadio(
      settingsFrame.sourceContent, option.label, 320, function()
      if frame and frame.buildingRoute then return end
      if ToDo.RouteObjective.Normalize(db.routeObjective) == value then return end
      db.routeObjective = value
      RenderSettings()
      BuildRoute(false, nil, "Route objective changed")
    end)
    radio:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Route objective", 1, 1, 1)
      GameTooltip:AddLine(
        "XP mode maximizes projected Questie turn-in XP per estimated completion time: travel plus 20 minutes per dungeon and 1 minute per remaining enemy or item. Missing counts fall back to 1 minute per task and are flagged approximate; interactions take no estimated time.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    radio:SetScript("OnLeave", function() GameTooltip:Hide() end)
    settingsFrame.routeObjectiveRadios[value] = radio
  end
  settingsFrame.routeObjectiveDescription =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.routeObjectiveDescription:SetJustifyH("LEFT")
  settingsFrame.routeObjectiveDescription:SetWordWrap(true)
  settingsFrame.routeObjectiveDescription:SetText(
    "XP mode uses travel plus activity estimates (20 min/dungeon; 1 min per remaining enemy/item; interactions 0).")
  SetColor(settingsFrame.routeObjectiveDescription, MUTED)
  settingsFrame.questFallbackHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  SetColor(settingsFrame.questFallbackHeading, ACCENT)
  settingsFrame.questFallbackButton =
    CreateFrame("Button", nil, settingsFrame.sourceContent, "UIPanelButtonTemplate")
  settingsFrame.questFallbackButton:SetScript("OnClick", CycleQuestObjectiveFallback)
  settingsFrame.questFallbackButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Quest item source alternatives", 1, 1, 1)
    GameTooltip:AddLine("Click to cycle extra item sources considered alongside Questie and MapWise markers.", 0.75, 0.8, 0.82, true)
    GameTooltip:AddLine("All alternatives includes Auction Houses, known mob drops, and crafting options.", 0.75, 0.8, 0.82, true)
    GameTooltip:AddLine("When QuestieDB lists a quest-item mob drop, mob locations take priority; Auction House and crafting alternatives are skipped.", 0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  settingsFrame.questFallbackButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

  settingsFrame.optionalRadiusHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  SetColor(settingsFrame.optionalRadiusHeading, ACCENT)
  settingsFrame.optionalRadiusLabel =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  SetColor(settingsFrame.optionalRadiusLabel, MUTED)
  settingsFrame.optionalRadiusInput = CreateFrame("EditBox", nil, settingsFrame.sourceContent,
    "InputBoxTemplate")
  settingsFrame.optionalRadiusInput:SetSize(42, 18)
  settingsFrame.optionalRadiusInput:SetAutoFocus(false)
  settingsFrame.optionalRadiusInput:SetNumeric(true)
  settingsFrame.optionalRadiusInput:SetMaxLetters(4)
  settingsFrame.optionalRadiusInput:SetScript("OnEnterPressed", ToDo.AvailableQuest.ApplyRadius)
  settingsFrame.optionalRadiusInput:SetScript("OnEditFocusLost", ToDo.AvailableQuest.ApplyRadius)
  settingsFrame.optionalRadiusInput:SetScript("OnEscapePressed", function(edit)
    edit:SetText(tostring(db.optionalTaskRadius))
    edit:ClearFocus()
  end)
  settingsFrame.optionalRadiusInput:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Optional task distance")
    GameTooltip:AddLine("Optional tasks must be within this many yards of your current position or any required task. Optional tasks do not expand the range. Range: 0-5000 yd.",
      1, 1, 1, true)
    GameTooltip:Show()
  end)
  settingsFrame.optionalRadiusInput:SetScript("OnLeave", function() GameTooltip:Hide() end)
  settingsFrame.optionalRadiusSuffix =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.optionalRadiusSuffix:SetText("yards")
  SetColor(settingsFrame.optionalRadiusSuffix, MUTED)

  settingsFrame.questObjectiveClusterHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  SetColor(settingsFrame.questObjectiveClusterHeading, ACCENT)
  settingsFrame.questObjectiveClusterLabel =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  SetColor(settingsFrame.questObjectiveClusterLabel, MUTED)
  settingsFrame.questObjectiveClusterInput = CreateFrame("EditBox", nil,
    settingsFrame.sourceContent, "InputBoxTemplate")
  settingsFrame.questObjectiveClusterInput:SetSize(42, 18)
  settingsFrame.questObjectiveClusterInput:SetAutoFocus(false)
  settingsFrame.questObjectiveClusterInput:SetNumeric(true)
  settingsFrame.questObjectiveClusterInput:SetMaxLetters(4)
  settingsFrame.questObjectiveClusterInput:SetScript(
    "OnEnterPressed", ToDo.QuestObjectiveProgress.ApplyClusterRadius)
  settingsFrame.questObjectiveClusterInput:SetScript(
    "OnEditFocusLost", ToDo.QuestObjectiveProgress.ApplyClusterRadius)
  settingsFrame.questObjectiveClusterInput:SetScript("OnEscapePressed", function(edit)
    edit:SetText(tostring(db.questObjectiveClusterRadius))
    edit:ClearFocus()
  end)
  settingsFrame.questObjectiveClusterInput:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Quest objective location clustering", 1, 1, 1)
    GameTooltip:AddLine(
      "Groups objective locations within this distance into one representative route point. Set to 0 to disable. Range: 0-1000 yd. Default: 50.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  settingsFrame.questObjectiveClusterInput:SetScript(
    "OnLeave", function() GameTooltip:Hide() end)
  settingsFrame.questObjectiveClusterSuffix =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.questObjectiveClusterSuffix:SetText("yards")
  SetColor(settingsFrame.questObjectiveClusterSuffix, MUTED)

  settingsFrame.availableQuestDebugButton =
    CreateFrame("Button", nil, settingsFrame.sourceContent, "UIPanelButtonTemplate")
  settingsFrame.availableQuestDebugButton:SetScript("OnClick", function()
    if frame.buildingRoute or sourceTaskCountRefreshRunning then return end
    InvalidateSourceTaskCounts()
    ToDo.AvailableQuest.diagnosticsRequested = true
    ToDo.AvailableQuest.OpenDiagnostics("Collecting available quest diagnostics...")
    SetStatus("Collecting available quest diagnostics...")
    StartSourceTaskCountRefresh()
    RenderOpenWindows()
  end)
  settingsFrame.availableQuestDebugButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Available quest diagnostics", 1, 1, 1)
    GameTooltip:AddLine("Collects a copyable log of Questie starter records and why their coordinates could not be used.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  settingsFrame.availableQuestDebugButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

  settingsFrame.fakeWoWStateHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  settingsFrame.fakeWoWStateHeading:SetText("FAKEWOW TEST STATE")
  SetColor(settingsFrame.fakeWoWStateHeading, ACCENT)
  settingsFrame.fakeWoWStateDescription =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.fakeWoWStateDescription:SetJustifyH("LEFT")
  settingsFrame.fakeWoWStateDescription:SetWordWrap(true)
  SetColor(settingsFrame.fakeWoWStateDescription, MUTED)
  settingsFrame.fakeWoWStateButton =
    CreateFrame("Button", nil, settingsFrame.sourceContent, "UIPanelButtonTemplate")
  settingsFrame.fakeWoWStateButton:SetText("Capture FakeWoW state")
  settingsFrame.fakeWoWStateButton:SetScript("OnClick", function()
    if frame.buildingRoute then return end
    local snapshot, captureError = ToDo.FakeWoWState.Capture()
    if not snapshot then
      SetStatus("FakeWoW state export failed: " .. tostring(captureError))
      return
    end
    local encoded, encodeError = ToDo.FakeWoWState.Encode(snapshot)
    if not encoded then
      SetStatus("FakeWoW state export failed: " .. tostring(encodeError))
      return
    end
    settingsFrame.fakeWoWStateEditBox.lastText = encoded
    settingsFrame.fakeWoWStateEditBox:SetText(encoded)
    settingsFrame.fakeWoWStateEditBox:SetFocus()
    settingsFrame.fakeWoWStateEditBox:HighlightText()
    if settingsFrame.sourceScroll.SetVerticalScroll then
      settingsFrame.sourceScroll:SetVerticalScroll(
        settingsFrame.sourceScroll:GetVerticalScrollRange())
    end
    SetStatus("FakeWoW state captured. Copy the selected text into a file for offline tests.")
  end)
  settingsFrame.fakeWoWStateEditBox =
    CreateFrame("EditBox", nil, settingsFrame.sourceContent, "InputBoxTemplate")
  settingsFrame.fakeWoWStateEditBox:SetMultiLine(true)
  settingsFrame.fakeWoWStateEditBox:SetAutoFocus(false)
  settingsFrame.fakeWoWStateEditBox:SetFontObject(ChatFontNormal)
  settingsFrame.fakeWoWStateEditBox:SetMaxLetters(0)
  settingsFrame.fakeWoWStateEditBox:SetJustifyH("LEFT")
  settingsFrame.fakeWoWStateEditBox:SetJustifyV("TOP")
  settingsFrame.fakeWoWStateEditBox:SetTextInsets(6, 6, 6, 6)
  settingsFrame.fakeWoWStateEditBox:SetText("No state export captured.")
  settingsFrame.fakeWoWStateEditBox.lastText = "No state export captured."
  settingsFrame.fakeWoWStateEditBox:SetScript("OnEscapePressed",
    function(editBox) editBox:ClearFocus() end)
  settingsFrame.fakeWoWStateEditBox:SetScript("OnTextChanged", function(editBox, userInput)
    if userInput then
      editBox:SetText(editBox.lastText)
      editBox:HighlightText()
    end
  end)
  settingsFrame.fakeWoWStateEditBox:SetScript("OnEditFocusGained",
    function(editBox) editBox:HighlightText() end)
  settingsFrame.fakeWoWStateEditBox:SetScript("OnMouseUp",
    function(editBox) editBox:HighlightText() end)

  settingsFrame.availableQuestBlacklistHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  SetColor(settingsFrame.availableQuestBlacklistHeading, ACCENT)
  settingsFrame.availableQuestBlacklistEmpty =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.availableQuestBlacklistEmpty:SetJustifyH("LEFT")
  settingsFrame.availableQuestBlacklistEmpty:SetWordWrap(true)
  SetColor(settingsFrame.availableQuestBlacklistEmpty, MUTED)
  settingsFrame.availableQuestBlacklistRows = {}
  settingsFrame.classSkillBlacklistHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  SetColor(settingsFrame.classSkillBlacklistHeading, ACCENT)
  settingsFrame.classSkillBlacklistEmpty =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.classSkillBlacklistEmpty:SetJustifyH("LEFT")
  settingsFrame.classSkillBlacklistEmpty:SetWordWrap(true)
  SetColor(settingsFrame.classSkillBlacklistEmpty, MUTED)
  settingsFrame.classSkillBlacklistRows = {}

  settingsFrame.walkRefinementHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  SetColor(settingsFrame.walkRefinementHeading, ACCENT)
  settingsFrame.walkRefinementToggle =
    CreateFrame("CheckButton", nil, settingsFrame.sourceContent, "UICheckButtonTemplate")
  settingsFrame.walkRefinementToggle:SetSize(22, 22)
  settingsFrame.walkRefinementToggle.settingKey = "enabled"
  settingsFrame.walkRefinementToggle.label =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.walkRefinementToggle.label:SetText("Refine estimates with MapWise walking paths")
  SetColor(settingsFrame.walkRefinementToggle.label, TEXT)
  if settingsFrame.walkRefinementToggle.SetHitRectInsets then
    settingsFrame.walkRefinementToggle:SetHitRectInsets(0, -300, 0, 0)
  end
  settingsFrame.walkRefinementToggle:SetScript("OnClick", function(self)
    if frame.buildingRoute then
      self:SetChecked(db.experimentalWalkRefinement.enabled == true)
      return
    end
    ToDo.WalkRouteRefinement.ApplySettings(self)
  end)
  settingsFrame.walkRefinementToggle:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Experimental MapWise walking refinement", 1, 1, 1)
    GameTooltip:AddLine("Uses isolated, walking-only MapWise calculations to refine optimizer edge costs. It does not update MapWise's displayed route or navigation.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  settingsFrame.walkRefinementToggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
  settingsFrame.walkRefinementDescription =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.walkRefinementDescription:SetJustifyH("LEFT")
  settingsFrame.walkRefinementDescription:SetWordWrap(true)
  settingsFrame.walkRefinementDescription:SetText(
    "Clusters nearby task points and processes every eligible walking edge in the background. Results are cached for later route builds.")
  SetColor(settingsFrame.walkRefinementDescription, MUTED)
  settingsFrame.walkRefinementInputs = {}
  for _, setting in ipairs({
    { key = "minDistance", label = "Minimum edge distance (yd)", tooltip = "Skip edges shorter than this direct distance in yards." },
    { key = "maxDistance", label = "Maximum edge distance (yd)", tooltip = "Skip edges longer than this direct distance in yards." },
    { key = "clusterRadius", label = "Cluster radius (yd)", tooltip = "Group nearby task points within this radius and query between representative points." },
  }) do
    local key, label, tooltip = setting.key, setting.label, setting.tooltip
    local input = CreateFrame("EditBox", nil, settingsFrame.sourceContent, "InputBoxTemplate")
    input:SetSize(52, 18)
    input:SetAutoFocus(false)
    input:SetNumeric(true)
    input:SetMaxLetters(5)
    input.settingKey = key
    input.label = settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY",
      "GameFontHighlightSmall")
    input.label:SetText(label)
    SetColor(input.label, TEXT)
    input:SetScript("OnEnterPressed", ToDo.WalkRouteRefinement.ApplySettings)
    input:SetScript("OnEditFocusLost", ToDo.WalkRouteRefinement.ApplySettings)
    input:SetScript("OnEscapePressed", function(edit)
      edit:SetText(tostring(db.experimentalWalkRefinement[edit.settingKey]))
      edit:ClearFocus()
    end)
    input:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine(label, 1, 1, 1)
      GameTooltip:AddLine(tooltip, 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    input:SetScript("OnLeave", function() GameTooltip:Hide() end)
    settingsFrame.walkRefinementInputs[key] = input
  end

  settingsFrame.routeButton = CreateFrame("Button", nil, settingsFrame, "UIPanelButtonTemplate")
  settingsFrame.routeButton:SetSize(160, 28)
  settingsFrame.routeButton:SetText("Build route")
  settingsFrame.routeButton:SetScript("OnClick", function()
    frame:Show()
    frame:Raise()
    BuildRoute(false, nil, "Manual build")
  end)
  settingsFrame.autoRebuildToggle = CreateFrame("CheckButton", nil, settingsFrame,
    "UICheckButtonTemplate")
  settingsFrame.autoRebuildToggle:SetSize(22, 22)
  settingsFrame.autoRebuildToggle.label =
    settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.autoRebuildToggle.label:SetPoint("LEFT",
    settingsFrame.autoRebuildToggle, "RIGHT", 1, 0)
  settingsFrame.autoRebuildToggle.label:SetText("Auto")
  SetColor(settingsFrame.autoRebuildToggle.label, TEXT)
  if settingsFrame.autoRebuildToggle.SetHitRectInsets then
    settingsFrame.autoRebuildToggle:SetHitRectInsets(0, -34, 0, 0)
  end
  settingsFrame.autoRebuildToggle:SetScript("OnClick", function(self)
    if not ToDo.RouteAutoRebuild.SetEnabled(self:GetChecked() == true) then
      self:SetChecked(false)
      return
    end
    SetStatus(ToDo.RouteAutoRebuild.IsEnabled()
      and "Automatic route rebuilds are enabled."
      or "Automatic route rebuilds are off. Game events will not rebuild the route; click Build route to refresh it.")
  end)
  settingsFrame.autoRebuildToggle:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Automatic route rebuilds", 1, 1, 1)
    GameTooltip:AddLine("The route order stays fixed after it is built. Game events update objective progress and hide completed tasks; this setting controls whether other task-source changes trigger an automatic refresh.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  settingsFrame.autoRebuildToggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
  settingsFrame.status = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.status:SetPoint("BOTTOMLEFT", settingsFrame, "BOTTOMLEFT", 14, 8)
  settingsFrame.status:SetPoint("RIGHT", settingsFrame, "RIGHT", -14, 0)
  settingsFrame.status:SetHeight(28)
  settingsFrame.status:SetJustifyH("LEFT")
  settingsFrame.status:SetWordWrap(true)
  settingsFrame.status:SetText(frame.status and frame.status:GetText() or "")
  SetColor(settingsFrame.status, MUTED)
  settingsFrame.refinementProgress = CreateFrame("StatusBar", nil, settingsFrame)
  settingsFrame.refinementProgress:SetPoint("BOTTOMLEFT", settingsFrame, "BOTTOMLEFT", 12, 40)
  settingsFrame.refinementProgress:SetPoint("BOTTOMRIGHT", settingsFrame, "BOTTOMRIGHT", -12, 40)
  settingsFrame.refinementProgress:SetHeight(4)
  settingsFrame.refinementProgress:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
  settingsFrame.refinementProgress:SetStatusBarColor(ACCENT[1], ACCENT[2], ACCENT[3], 0.9)
  settingsFrame.refinementProgress:SetMinMaxValues(0, 1)
  settingsFrame.refinementProgress:SetValue(0)
  settingsFrame.refinementProgress.bg = settingsFrame.refinementProgress:CreateTexture(
    nil, "BACKGROUND")
  settingsFrame.refinementProgress.bg:SetAllPoints()
  settingsFrame.refinementProgress.bg:SetColorTexture(0.07, 0.09, 0.12, 0.9)
  settingsFrame.refinementProgress:Hide()
  if ToDo.RouteProgress.active then
    ToDo.RouteProgress.SetRefinement(
      ToDo.RouteProgress.completed, ToDo.RouteProgress.total)
  end

  settingsFrame.Render = RenderSettings
  settingsFrame:SetScript("OnSizeChanged", RenderSettings)
  settingsFrame:Hide()
  UISpecialFrames = UISpecialFrames or {}
  UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerSettingsFrame"
  RenderSettings()
end

ToDo.GoalUI.Create = function()
  if ToDo.GoalUI.frame then return end
  if not frame then CreateWindow() end

  local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
  local goalsFrame = CreateFrame("Frame", "ToDoTrackerGoalsFrame", UIParent, template)
  ToDo.GoalUI.frame = goalsFrame
  goalsFrame:SetSize(430, 590)
  goalsFrame:SetFrameStrata("DIALOG")
  goalsFrame:SetClampedToScreen(true)
  goalsFrame:SetMovable(true)
  goalsFrame:EnableMouse(true)
  CreateBackdrop(goalsFrame)
  goalsFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)

  goalsFrame.header = CreateFrame("Frame", nil, goalsFrame)
  goalsFrame.header:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 8, -8)
  goalsFrame.header:SetPoint("TOPRIGHT", goalsFrame, "TOPRIGHT", -8, -8)
  goalsFrame.header:SetHeight(40)
  goalsFrame.header:EnableMouse(true)
  goalsFrame.header:RegisterForDrag("LeftButton")
  goalsFrame.header:SetScript("OnDragStart", function() goalsFrame:StartMoving() end)
  goalsFrame.header:SetScript("OnDragStop", function() goalsFrame:StopMovingOrSizing() end)
  goalsFrame.header.bg = goalsFrame.header:CreateTexture(nil, "BACKGROUND")
  goalsFrame.header.bg:SetAllPoints()
  goalsFrame.header.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
  goalsFrame.title = goalsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  goalsFrame.title:SetPoint("LEFT", goalsFrame.header, "LEFT", 12, 0)
  goalsFrame.title:SetText("Goals")
  SetColor(goalsFrame.title, ACCENT)
  goalsFrame.close = CreateFrame("Button", nil, goalsFrame, "UIPanelCloseButton")
  goalsFrame.close:SetPoint("TOPRIGHT", goalsFrame, "TOPRIGHT", -3, -3)

  goalsFrame.modeHeading = goalsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  goalsFrame.modeHeading:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 12, -58)
  goalsFrame.modeHeading:SetText("STOP WHEN")
  SetColor(goalsFrame.modeHeading, ACCENT)
  goalsFrame.modeRadios = {}
  for _, option in ipairs({
    { value = ToDo.GoalModel.MODE_ALL, label = "All goals are reached", x = 12, width = 190 },
    { value = ToDo.GoalModel.MODE_ANY, label = "Any goal is reached", x = 218, width = 190 },
  }) do
    local value = option.value
    local radio = ToDo.SettingsUI.NewRadio(goalsFrame, option.label, option.width, function()
      if frame and frame.buildingRoute then return end
      local updated, err = ToDo.GoalModel.SetMode(db.goalPlan, value)
      if not updated then
        goalsFrame.feedback:SetText(err)
        SetColor(goalsFrame.feedback, { 1, 0.3, 0.3 })
        return
      end
      db.goalPlan = updated
      ToDo.GoalUI.Render()
      BuildRoute(false, nil, "Goal mode changed")
    end)
    radio:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", option.x, -76)
    goalsFrame.modeRadios[value] = radio
  end
  goalsFrame.constraintHeading = goalsFrame:CreateFontString(
    nil, "OVERLAY", "GameFontNormalSmall")
  goalsFrame.constraintHeading:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 12, -112)
  goalsFrame.constraintHeading:SetText("PATH CONSTRAINTS")
  SetColor(goalsFrame.constraintHeading, ACCENT)
  goalsFrame.questGapLabel = goalsFrame:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  goalsFrame.questGapLabel:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 14, -132)
  goalsFrame.questGapLabel:SetWidth(280)
  goalsFrame.questGapLabel:SetJustifyH("LEFT")
  goalsFrame.questGapLabel:SetText("Exclude quests at or above player level +")
  SetColor(goalsFrame.questGapLabel, TEXT)
  goalsFrame.questGapInput = CreateFrame("EditBox", nil, goalsFrame, "InputBoxTemplate")
  goalsFrame.questGapInput:SetAutoFocus(false)
  goalsFrame.questGapInput:SetNumeric(true)
  goalsFrame.questGapInput:SetMaxLetters(2)
  goalsFrame.questGapInput:SetSize(38, 22)
  goalsFrame.questGapInput:SetPoint("LEFT", goalsFrame.questGapLabel, "RIGHT", 4, 0)
  goalsFrame.questGapInput:SetScript("OnEnterPressed", function(edit)
    local current = db.goalPlan.constraints.questLevelGap
    local updated, reason = ToDo.GoalModel.SetQuestLevelGap(
      db.goalPlan, tonumber(edit:GetText()))
    if not updated then
      edit:SetText(tostring(current))
      goalsFrame.feedback:SetText(tostring(reason))
      SetColor(goalsFrame.feedback, { 1, 0.3, 0.3 })
      edit:ClearFocus()
      return
    end
    db.goalPlan = updated
    edit:SetText(tostring(updated.constraints.questLevelGap))
    edit:ClearFocus()
    goalsFrame.feedback:SetText("")
    ToDo.GoalUI.Render()
    BuildRoute(false, nil, "Quest level constraint changed")
  end)
  goalsFrame.questGapInput:SetScript("OnEditFocusLost", function(edit)
    if tonumber(edit:GetText()) == db.goalPlan.constraints.questLevelGap then return end
    local apply = edit:GetScript("OnEnterPressed")
    if type(apply) == "function" then apply(edit) end
  end)
  goalsFrame.questGapInput:SetScript("OnEscapePressed", function(edit)
    edit:SetText(tostring(db.goalPlan.constraints.questLevelGap))
    edit:ClearFocus()
  end)
  goalsFrame.questGapInput:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Quest level gap constraint", 1, 1, 1)
    GameTooltip:AddLine(
      "A quest becomes eligible only when it is fewer than this many levels above the simulated player level. The planner reevaluates it after each simulated level-up. Set to 0 to disable.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  goalsFrame.questGapInput:SetScript("OnLeave", function() GameTooltip:Hide() end)
  goalsFrame.progressHeading = goalsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  goalsFrame.progressHeading:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 12, -160)
  goalsFrame.progressHeading:SetText("GOAL PROGRESS")
  SetColor(goalsFrame.progressHeading, ACCENT)
  goalsFrame.note = goalsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  goalsFrame.note:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 12, -180)
  goalsFrame.note:SetPoint("RIGHT", goalsFrame, "RIGHT", -12, 0)
  goalsFrame.note:SetHeight(32)
  goalsFrame.note:SetJustifyH("LEFT")
  goalsFrame.note:SetWordWrap(true)
  SetColor(goalsFrame.note, MUTED)

  goalsFrame.scroll = CreateFrame("ScrollFrame", nil, goalsFrame, "UIPanelScrollFrameTemplate")
  goalsFrame.scroll:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 12, -216)
  goalsFrame.scroll:SetPoint("BOTTOMRIGHT", goalsFrame, "BOTTOMRIGHT", -30, 215)
  goalsFrame.content = CreateFrame("Frame", nil, goalsFrame.scroll)
  goalsFrame.content:SetSize(360, 1)
  goalsFrame.scroll:SetScrollChild(goalsFrame.content)
  goalsFrame.empty = goalsFrame.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  goalsFrame.empty:SetPoint("TOPLEFT", goalsFrame.content, "TOPLEFT", 5, -8)
  goalsFrame.empty:SetPoint("RIGHT", goalsFrame.content, "RIGHT", -5, 0)
  goalsFrame.empty:SetText("No goals yet. Add one below.")
  goalsFrame.empty:SetJustifyH("LEFT")
  SetColor(goalsFrame.empty, MUTED)
  goalsFrame.goalRows = {}

  goalsFrame.addHeading = goalsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  goalsFrame.addHeading:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 12, -390)
  goalsFrame.addHeading:SetText("ADD A GOAL")
  SetColor(goalsFrame.addHeading, ACCENT)
  goalsFrame.feedback = goalsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  goalsFrame.feedback:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 12, -555)
  goalsFrame.feedback:SetPoint("RIGHT", goalsFrame, "RIGHT", -12, 0)
  goalsFrame.feedback:SetHeight(24)
  goalsFrame.feedback:SetJustifyH("LEFT")
  goalsFrame.feedback:SetWordWrap(true)
  SetColor(goalsFrame.feedback, MUTED)

  local function addInputRow(y, label, buttonText, goalType)
    local labelText = goalsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    labelText:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 14, -y - 4)
    labelText:SetWidth(102)
    labelText:SetJustifyH("LEFT")
    labelText:SetText(label)
    SetColor(labelText, TEXT)

    local input = CreateFrame("EditBox", nil, goalsFrame, "InputBoxTemplate")
    input:SetAutoFocus(false)
    input:SetNumeric(true)
    input:SetMaxLetters(10)
    input:SetSize(88, 22)
    input:SetPoint("TOPLEFT", goalsFrame, "TOPLEFT", 122, -y)

    local addButton = CreateFrame("Button", nil, goalsFrame, "UIPanelButtonTemplate")
    addButton:SetSize(92, 22)
    addButton:SetPoint("LEFT", input, "RIGHT", 12, 0)
    addButton:SetText(buttonText)
    addButton:SetScript("OnClick", function()
      if frame and frame.buildingRoute then return end
      local updated, added = ToDo.GoalModel.Add(db.goalPlan, goalType, input:GetText())
      if not updated then
        goalsFrame.feedback:SetText(added)
        SetColor(goalsFrame.feedback, { 1, 0.3, 0.3 })
        return
      end
      db.goalPlan = updated
      input:SetText("")
      goalsFrame.feedback:SetText("")
      ToDo.GoalUI.Render()
      BuildRoute(false, nil, "Goal added")
    end)
    return input, addButton
  end
  goalsFrame.levelInput, goalsFrame.levelAddButton =
    addInputRow(416, "Reach level", "Add level", ToDo.GoalModel.TYPE_LEVEL)
  goalsFrame.questInput, goalsFrame.questAddButton =
    addInputRow(448, "Complete quest ID", "Add quest", ToDo.GoalModel.TYPE_QUEST)
  goalsFrame.booksInput, goalsFrame.booksAddButton =
    addInputRow(480, "Hand in books", "Add books", ToDo.GoalModel.TYPE_BOOKS)

  goalsFrame:SetScript("OnShow", function() ToDo.GoalUI.Render() end)
  goalsFrame:Hide()
  UISpecialFrames = UISpecialFrames or {}
  UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerGoalsFrame"
  ToDo.GoalUI.Render()
end

ToDo.GoalUI.Render = function()
  local goalsFrame = ToDo.GoalUI.frame
  if not goalsFrame or not db then return end
  local plan = ToDo.GoalModel.NormalizePlan(db.goalPlan)
  db.goalPlan = plan
  local state = ToDo.GoalPlanner.CaptureState(plan)
  local evaluation = ToDo.GoalModel.EvaluatePlan(plan, state)
  goalsFrame.modeRadios[plan.mode]:SetChecked(true)
  if not goalsFrame.questGapInput:HasFocus() then
    goalsFrame.questGapInput:SetText(tostring(plan.constraints.questLevelGap))
  end
  for mode, radio in pairs(goalsFrame.modeRadios) do
    radio:SetChecked(mode == plan.mode)
    if frame and frame.buildingRoute then radio:Disable() else radio:Enable() end
  end
  local note = evaluation.complete and "The selected goal plan is complete."
    or "Goal routes use bounded search; with Available Quests enabled, newly eligible "
      .. "Questie quests are added after simulated hand-ins and level-ups."
  if state.captureWarning then note = note .. " " .. state.captureWarning end
  goalsFrame.note:SetText(note)
  goalsFrame.empty:SetShown(#evaluation.goals == 0)
  local width = math.max(300, goalsFrame.scroll:GetWidth() - 24)
  goalsFrame.content:SetWidth(width)
  local y = 0
  for index, result in ipairs(evaluation.goals) do
    local row = goalsFrame.goalRows[index]
    if not row then
      row = CreateFrame("Frame", nil, goalsFrame.content)
      row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      row.label:SetPoint("TOPLEFT", row, "TOPLEFT", 5, -3)
      row.label:SetPoint("RIGHT", row, "RIGHT", -54, 0)
      row.label:SetJustifyH("LEFT")
      row.progress = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      row.progress:SetPoint("TOPLEFT", row.label, "BOTTOMLEFT", 0, -2)
      row.progress:SetPoint("RIGHT", row, "RIGHT", -54, 0)
      row.progress:SetJustifyH("LEFT")
      row.remove = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
      row.remove:SetSize(48, 20)
      row.remove:SetPoint("RIGHT", row, "RIGHT", -2, -7)
      row.remove:SetText("Remove")
      goalsFrame.goalRows[index] = row
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", goalsFrame.content, "TOPLEFT", 0, -y)
    row:SetSize(width, 38)
    row.label:SetText(result.description)
    SetColor(row.label, result.complete and ACCENT or TEXT)
    row.progress:SetText(result.progress)
    row.remove:SetScript("OnClick", function()
      if frame and frame.buildingRoute then return end
      local updated, removed = ToDo.GoalModel.Remove(db.goalPlan, result.id)
      if not removed then
        goalsFrame.feedback:SetText("The selected goal could not be removed.")
        SetColor(goalsFrame.feedback, { 1, 0.3, 0.3 })
        return
      end
      db.goalPlan = updated
      goalsFrame.feedback:SetText("")
      ToDo.GoalUI.Render()
      BuildRoute(false, nil, "Goal removed")
    end)
    if frame and frame.buildingRoute then row.remove:Disable()
    else row.remove:Enable() end
    y = y + 40
  end
  for index = #evaluation.goals + 1, #goalsFrame.goalRows do
    goalsFrame.goalRows[index]:Hide()
  end
  for index = 1, #evaluation.goals do goalsFrame.goalRows[index]:Show() end
  goalsFrame.content:SetHeight(math.max(y, goalsFrame.scroll:GetHeight()))
  local controlsDisabled = frame and frame.buildingRoute
  for _, control in ipairs({
    goalsFrame.questGapInput,
    goalsFrame.levelInput, goalsFrame.levelAddButton,
    goalsFrame.questInput, goalsFrame.questAddButton,
    goalsFrame.booksInput, goalsFrame.booksAddButton,
  }) do
    if controlsDisabled then control:Disable() else control:Enable() end
  end
end

ToDo.GoalUI.Toggle = function()
  if not frame then CreateWindow() end
  if not ToDo.GoalUI.frame then ToDo.GoalUI.Create() end
  local goalsFrame = ToDo.GoalUI.frame
  if goalsFrame:IsShown() then
    goalsFrame:Hide()
  else
    goalsFrame:Show()
    goalsFrame:Raise()
    ToDo.GoalUI.Render()
  end
end

OpenSettingsWindow = function()
  if not frame then CreateWindow() end
  if not settingsFrame then CreateSettingsWindow() end
  settingsFrame:Show()
  settingsFrame:Raise()
  RenderSettings()
end

ToggleSettingsWindow = function()
  if settingsFrame and settingsFrame:IsShown() then
    settingsFrame:Hide()
  else
    OpenSettingsWindow()
  end
end

local function SaveLauncherPosition()
  if not (launcher and db) then return end
  local left, bottom = launcher:GetLeft(), launcher:GetBottom()
  if Number(left) and Number(bottom) then db.launcher = { left = left, bottom = bottom } end
end

local function PlaceLauncher()
  launcher:ClearAllPoints()
  local saved = db and db.launcher
  if type(saved) == "table" and Number(saved.left) and Number(saved.bottom) then
    launcher:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", saved.left, saved.bottom)
  elseif Minimap then
    launcher:SetPoint("TOPRIGHT", Minimap, "BOTTOMRIGHT", -4, -4)
  else
    launcher:SetPoint("CENTER", UIParent, "CENTER", 220, 0)
  end
end

local function ToggleWindow()
  if not frame then CreateWindow() end
  if frame:IsShown() then
    frame:Hide()
  else
    frame:Show()
    frame:Raise()
    Render()
  end
end

local function CreateLauncher()
  launcher = CreateFrame("Button", "ToDoTrackerMinimapButton", UIParent)
  launcher:SetSize(28, 28)
  launcher:SetFrameStrata("MEDIUM")
  launcher:SetClampedToScreen(true)
  launcher:SetMovable(true)
  launcher:RegisterForClicks("LeftButtonUp")
  launcher:RegisterForDrag("RightButton")
  launcher:SetScript("OnClick", function()
    if type(IsShiftKeyDown) == "function" and IsShiftKeyDown() then
      ToggleSettingsWindow()
    else
      ToggleWindow()
    end
  end)
  launcher:SetScript("OnDragStart", function(self) self:StartMoving() end)
  launcher:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SaveLauncherPosition(); PlaceLauncher() end)
  launcher.bg = launcher:CreateTexture(nil, "BACKGROUND")
  launcher.bg:SetTexture("Interface\\Buttons\\UI-Quickslot2")
  launcher.bg:SetAllPoints()
  launcher.icon = launcher:CreateTexture(nil, "ARTWORK")
  launcher.icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")
  launcher.icon:SetSize(18, 18)
  launcher.icon:SetPoint("CENTER")
  launcher.highlight = launcher:CreateTexture(nil, "HIGHLIGHT")
  launcher.highlight:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
  launcher.highlight:SetAllPoints()
  launcher:SetHighlightTexture(launcher.highlight)
  launcher:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("ToDo Tracker", 1, 1, 1)
    GameTooltip:AddLine("Click to toggle route tasks; Shift-click to toggle settings; right-drag to move.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  launcher:SetScript("OnLeave", function() GameTooltip:Hide() end)
  PlaceLauncher()
end

ToDo.Ports.Get("wow").SLASH_TODOTRACKER1 = "/todotracker"
ToDo.Ports.Get("wow").SLASH_TODOTRACKER2 = "/todo"
ToDo.Ports.Get("wow").SLASH_TODOTRACKER3 = "/flowplanner"
ToDo.Ports.Get("wow").SLASH_TODOTRACKER4 = "/flowtasks"
assert(type(ToDo.Ports.Get("wow").SlashCmdList) == "table",
  "WoW SlashCmdList API is unavailable")
local function OpenRouteLogChat(selectFrame, createIfMissing)
  if selectFrame == nil then selectFrame = true end
  if createIfMissing == nil then createIfMissing = true end
  local wow = ToDo.Ports.Get("wow")
  local chatFrame
  if type(wow) == "table" and type(wow.FCF_GetChatWindowInfo) == "function" then
    for index = 1, tonumber(wow.NUM_CHAT_WINDOWS) or 10 do
      local ok, windowName = pcall(wow.FCF_GetChatWindowInfo, index)
      if ok and windowName == "ToDoTracker Log" then
        chatFrame = wow["ChatFrame" .. index]
        break
      end
    end
  end
  chatFrame = chatFrame or diagnosticChatFrame
  if not chatFrame and type(wow) == "table"
    and type(wow.FCF_OpenNewWindow) == "function" then
    local canOpen = true
    if type(wow.FCF_CanOpenNewWindow) == "function" then
      local ok, allowed = pcall(wow.FCF_CanOpenNewWindow)
      canOpen = ok and allowed ~= false
    end
    if canOpen then
      local ok, opened = pcall(wow.FCF_OpenNewWindow, "ToDoTracker Log")
      if ok then chatFrame = opened end
    end
  end
  if not chatFrame or type(chatFrame.AddMessage) ~= "function" then
    if createIfMissing then
      ToDo.LogDiagnostic("Diagnostics chat", "Could not open ToDoTracker Log.")
    end
    return false
  end
  diagnosticChatFrame = chatFrame
  if type(wow.ChatFrame_RemoveAllMessageGroups) == "function" then
    wow.ChatFrame_RemoveAllMessageGroups(chatFrame)
  end
  if type(wow.ChatFrame_RemoveAllChannels) == "function" then
    wow.ChatFrame_RemoveAllChannels(chatFrame)
  end
  if selectFrame and type(wow.FCF_SelectDockFrame) == "function" then
    wow.FCF_SelectDockFrame(chatFrame)
  end
  if type(chatFrame.Clear) == "function" then chatFrame:Clear() end
  local log = db and db.routeBuildLog or {}
  if #log == 0 then
    chatFrame:AddMessage("ToDoTracker route log: no rebuild events yet.")
  else
    chatFrame:AddMessage(string.format(
      "ToDoTracker route log: latest %d of %d events:", math.min(15, #log), #log))
    for index = math.max(1, #log - 14), #log do
      chatFrame:AddMessage("|cff66ccffToDoTracker|r " .. tostring(log[index]))
    end
  end
  return true
end

local function OpenEventLogChat()
  local opened, reason = ToDo.AddonEventLog.Open()
  if not opened then
    ToDo.LogDiagnostic("Event logger", tostring(reason))
  else
    ToDo.LogDiagnostic("Event logger", "Opened the separate ToDoTracker Events tab.")
  end
  return opened
end

ToDo.Ports.Get("wow").SlashCmdList.TODOTRACKER = function(message)
  local command = type(message) == "string" and message:lower():match("^%s*(.-)%s*$") or ""
  if command == "log clear" then
    if db then
      db.routeBuildLog = {}
      db.flightPathLog = {}
      if diagnosticChatFrame and type(diagnosticChatFrame.Clear) == "function" then
        diagnosticChatFrame:Clear()
      end
      ToDo.LogDiagnostic("Log", "ToDoTracker Log cleared.")
    end
    return
  end
  if command == "log" or command == "log open" then
    if OpenRouteLogChat() then
      ToDo.LogDiagnostic("Log", "Opened the ToDoTracker Log tab.")
      ToDo.LogDiagnostic("Log", "Saved log data is written to SavedVariables on reload or logout.")
    end
    return
  end
  if command == "events" or command == "events open" then
    OpenEventLogChat()
    return
  end
  if command == "events clear" then
    if ToDo.AddonEventLog.Clear() then
      ToDo.LogDiagnostic("Event logger", "ToDoTracker Events buffer cleared.")
    end
    return
  end
  if command == "explorer" or command == "state" then
    if ToDo.TaskExplorer and type(ToDo.TaskExplorer.Open) == "function" then
      ToDo.TaskExplorer.Open()
    else
      ToDo.LogDiagnostic("Task Explorer", "Task Explorer is unavailable.")
    end
    return
  end
  if command == "reset" then
    if db then
      db.window, db.settingsWindow, db.launcher = nil, nil, nil
    end
    if frame then PlaceWindow() end
    if settingsFrame then PlaceSettingsWindow() end
    if launcher then PlaceLauncher() end
    return
  end
  ToggleWindow()
end

ToDo.ScheduleTaxiDialogCapture = function(trigger, routeEventTrace, eventInfo)
  taxiCaptureGeneration = taxiCaptureGeneration + 1
  local generation = taxiCaptureGeneration
  local routeSignatureBeforeCapture = ToDo.RouteEventTraceState.RouteSignature(routeSteps)
  local traceFinished = false
  if routeEventTrace then
    routeEventTrace.sources = ToDo.RouteEventDiagnostics.SourceNames(
      ToDo.RouteEventPolicy.SourcesToRefresh(
        trigger, routeRefreshCoordinator.enabled()))
  end
  FlightPathLog("taxi-event", {
    name = trigger,
    uiMapSystem = type(eventInfo) == "table" and eventInfo.uiMapSystem,
    nodeID = type(eventInfo) == "table" and eventInfo.nodeID,
    flightPathsEnabled = db and db.taskFilters and FlightPathsEnabled(),
    autoRouteEnabled = autoRouteEnabled,
    autoRebuildOnEvents = ToDo.RouteAutoRebuild.IsEnabled(),
  })
  local finalCaptureScheduled = false
  local function capture(delay)
    if generation ~= taxiCaptureGeneration then
      ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic("TODOTRACKER_TAXI_CAPTURE_SKIPPED", {
        trigger = trigger, delay = delay, reason = "superseded by a newer taxi event",
      })
      return
    end
    if not db then
      ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic("TODOTRACKER_TAXI_CAPTURE_SKIPPED", {
        trigger = trigger, delay = delay, reason = "addon saved variables are not initialized",
      })
      return
    end
    local step = routeSteps[activeStepIndex or 1]
    local expected = ToDo.RouteActionConfirmation.ExpectedAction(step)
    local previousStatus
    if expected and (expected.type == "learnFlightPath"
      or expected.type == "inspectFlightPath") then
      local profile = FlightPathProfile()
      local node = profile.nodes and profile.nodes[tostring(expected.flightPathID)]
      previousStatus = type(node) == "table" and node.status or nil
    end
    local changed, nativeTaxiAPI, snapshots, _, currentNodeIDs =
      CaptureFlightPathDialog(nil, trigger, eventInfo)
    FlightPathLog("taxi-capture-attempt", {
      trigger = trigger, delay = delay, statusChanged = changed,
      nativeTaxiAPI = nativeTaxiAPI, snapshots = snapshots,
      currentNodeIDs = table.concat(currentNodeIDs or {}, ","),
    })
    if ToDo.RouteActionIntegration.ReconcileFlight(
      trigger, previousStatus, type(eventInfo) == "table" and eventInfo.nodeID) then
      if changed then
        ToDo.RouteSourceCache.Queue({ flightPaths = true })
      end
      UpdateHeader()
      if routeEventTrace and not traceFinished then
        traceFinished = true
        routeEventTrace.waitMs = math.max(0,
          ToDo.RouteEventTraceState.NowMilliseconds()
            - routeEventTrace.receivedAt - routeEventTrace.handlerMs)
        ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(routeEventTrace,
          ToDo.RouteEventTraceState.RouteSignature(routeSteps) ~= routeSignatureBeforeCapture
            and "changed" or "unchanged")
      end
      return
    end
    if changed then
      UpdateHeader()
      if ToDo.RouteAutoRebuild.CanRun() then
        if frame then SetStatus("Flight-master data captured. Updating the route...") end
        if routeEventTrace and not traceFinished then
          traceFinished = true
          ToDo.RouteEventTraceState.QueueRouteEventTrace(routeEventTrace)
        end
        ScheduleRouteRefresh(true, trigger)
      else
        InvalidateSourceTaskCounts()
        RenderOpenWindows()
        if routeEventTrace and not traceFinished then
          traceFinished = true
          routeEventTrace.waitMs = math.max(0,
            ToDo.RouteEventTraceState.NowMilliseconds()
              - routeEventTrace.receivedAt - routeEventTrace.handlerMs)
          ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(routeEventTrace,
            ToDo.RouteEventTraceState.RouteSignature(routeSteps) ~= routeSignatureBeforeCapture
              and "changed" or "unchanged")
        end
        FlightPathLog("auto-refresh-skipped", {
          trigger = trigger,
          reason = not ToDo.RouteAutoRebuild.IsEnabled() and "automatic route rebuilds are off"
            or not autoRouteEnabled and "auto route is not active"
            or "no route sources enabled",
        })
      end
    elseif delay >= 0.6 or not finalCaptureScheduled then
      if routeEventTrace and not traceFinished then
        traceFinished = true
        routeEventTrace.sources = {}
        routeEventTrace.waitMs = math.max(0,
          ToDo.RouteEventTraceState.NowMilliseconds()
            - routeEventTrace.receivedAt - routeEventTrace.handlerMs)
        ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(routeEventTrace,
          ToDo.RouteEventTraceState.RouteSignature(routeSteps) ~= routeSignatureBeforeCapture
            and "changed" or "unchanged")
      end
      FlightPathLog("auto-refresh-skipped", {
        trigger = trigger,
        reason = "flight-path data did not change",
      })
    end
  end
  local firstCaptureScheduled = ToDo.Ports.After(0.15, function() capture(0.15) end)
  if not firstCaptureScheduled then
    finalCaptureScheduled = false
    capture(0)
  else
    finalCaptureScheduled = ToDo.Ports.After(0.6, function() capture(0.6) end) == true
  end
  ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic("TODOTRACKER_TAXI_CAPTURE_SCHEDULED", {
    trigger = trigger,
    eventInfo = eventInfo,
    firstCaptureScheduled = firstCaptureScheduled == true,
    finalCaptureScheduled = finalCaptureScheduled,
    savedVariablesReady = db ~= nil,
  })
end

local MAX_AUTO_BUILD_READINESS_ATTEMPTS = 30

ToDo.AutoBuildReadiness = function()
  if not QuestieReadyForSelectedSources() then
    return false, false, "Questie is still initializing."
  end

  local api = ToDo.Ports.Get("mapwise")
  local planner = type(api) == "table" and api.RoutePlanner
  if type(planner) ~= "table" or type(planner.Data) ~= "function" then
    return false, false, "MapWise transit data is still initializing."
  end

  local data = ToDo.FlightPathKnowledge.GetRouteData(api)
  if type(data) ~= "table" or type(data.nodes) ~= "table" then
    return false, false, "MapWise route data is not ready."
  end

  if HasQuestSources() then
    local questsOK, objectives, _, reason = pcall(SelectedQuestIDs)
    if not questsOK then return false, false, "Quest log lookup failed: " .. tostring(objectives) end
    if type(objectives) ~= "table" then
      return false, false, tostring(reason or "WoW cannot read the quest log yet.")
    end
  end

  local playerOK, playerPoint = pcall(RouteGeometry.Player)
  if not playerOK or not HasWorldPoint(playerPoint) then
    return true, false, "Waiting for the client to determine the player position."
  end
  return true, true
end

ToDo.StartAutoBuildOnLogin = function()
  if not db or not db.openOnLogin then return end
  if not frame then CreateWindow() end
  frame:Show()
  frame:Raise()

  local attempt = 0
  local function tryBuild()
    if not db or not db.openOnLogin or not frame or not frame:IsShown() then return end
    attempt = attempt + 1
    local coreReady, playerReady, reason = ToDo.AutoBuildReadiness()
    if coreReady and (playerReady or attempt >= MAX_AUTO_BUILD_READINESS_ATTEMPTS
      or not ToDo.Ports.HasTimer()) then
      if not playerReady then
        FlightPathLog("auto-route-position-timeout", { attempts = attempt, reason = reason })
      end
      if not frame.buildingRoute and (not autoRouteEnabled or #routeSteps == 0) then
        BuildRoute(false, nil, "Login auto-build")
      end
      return
    end

    if attempt >= MAX_AUTO_BUILD_READINESS_ATTEMPTS then
      FlightPathLog("auto-route-readiness-failed", { attempts = attempt, reason = reason })
      SetStatus("Automatic route build could not start: " .. tostring(reason)
        .. " Open Settings and build the route again when ready.")
      return
    end

    SetStatus(tostring(reason or "Waiting for game data before building the route."))
    ToDo.Ports.After(0.5, tryBuild)
  end

  local questie = ToDo.Ports.Get("questie")
  local questieAPI = type(questie) == "table" and questie.API
  if not QuestieReadyForSelectedSources() and type(questieAPI) == "table"
    and type(questieAPI.RegisterOnReady) == "function" then
    questieAPI.RegisterOnReady(function()
      if not db or not db.openOnLogin or not frame or not frame:IsShown() then return end
      attempt = 0
      tryBuild()
    end)
  end

  if not ToDo.Ports.After(0.5, tryBuild) then
    tryBuild()
  end
end

ToDo.HandleAddonEvent = function(event, ...)
  local name, castGUID, spellID = ...
  local taxiEventInfo
  if event == "TAXIMAP_OPENED" then
    taxiEventInfo = { uiMapSystem = name }
    ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic("TODOTRACKER_TAXIMAP_OPENED", {
      eventInfo = taxiEventInfo,
    })
  elseif event == "TAXI_NODE_STATUS_CHANGED" then
    taxiEventInfo = { nodeID = name, status = castGUID }
    ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic("TODOTRACKER_TAXI_STATUS_CHANGED", {
      eventInfo = taxiEventInfo,
    })
  end
  local eventStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
  local routeSignatureBeforeEvent = ToDo.RouteEventTraceState.RouteSignature(routeSteps)
  if event == "ADDON_LOADED" and name == ADDON then
    ToDo.RouteAnalysis.InitializeSavedVariables()
    local masterCatalog = ToDo.MasterDataCatalog
    if type(masterCatalog) == "table" and type(masterCatalog.Initialize) == "function" then
      if type(masterCatalog.SetReadyCallback) == "function" then
        masterCatalog.SetReadyCallback(function()
          if ScheduleRouteRefresh and #routeSteps == 0 then
            ScheduleRouteRefresh(false, "Master provider catalogs loaded")
          end
        end)
      end
      if db and db.autoLoadCatalogs then
        local loaded, reason = masterCatalog.Initialize()
        if not loaded then
          SetStatus("Master catalog load failed: " .. tostring(reason))
        end
      end
    end
    local game = ToDo.Ports.Get("wow")
    if type(game) == "table" and type(game.GetEventRegistration) == "function" then
      local taxiRegistered, taxiListeners, taxiAttempted, taxiError, lastAttempt,
        lastAttemptError =
        game:GetEventRegistration("TAXIMAP_OPENED")
      ToDo.LogDiagnostic("Taxi dispatch", "TAXIMAP_OPENED registered="
        .. tostring(taxiRegistered) .. " listeners=" .. tostring(taxiListeners)
        .. " attempted=" .. tostring(taxiAttempted)
        .. " lastAttempt=" .. tostring(lastAttempt)
        .. (taxiError and " taxiError=" .. tostring(taxiError) or "")
        .. (lastAttemptError and " lastError=" .. tostring(lastAttemptError) or ""))
    else
      ToDo.LogDiagnostic("Taxi dispatch", "TAXIMAP_OPENED registration status unavailable")
    end
    for _, failure in ipairs(ToDo.EventRegistrationFailures or {}) do
      ToDo.LogDiagnostic("Event registration", tostring(failure.eventName)
        .. " unavailable: " .. tostring(failure.error))
    end
    RouteBuildLog("Addon loaded", "Route not rebuilt")
    RecordQuestLogState("Quest log state", true)
    FlightPathLog("addon-loaded", {
      flightPathsEnabled = FlightPathsEnabled(),
      retainedEntries = db.flightPathLog and #db.flightPathLog or 0,
    })
    CreateLauncher()
    OpenRouteLogChat(false, false)
    ToDo.AddonEventLog.AttachExisting()
    ToDo.Ports.Off("ADDON_LOADED", ToDo.HandleAddonEvent)
  elseif event ~= "ADDON_LOADED" then
    if event == "PLAYER_ENTERING_WORLD" then
      OpenRouteLogChat(false, false)
      ToDo.AddonEventLog.AttachExisting()
      local masterCatalog = ToDo.MasterDataCatalog
      if type(masterCatalog) == "table" and type(masterCatalog.Initialize) == "function" then
        masterCatalog.Initialize()
      end
    end
    local hearthstoneUsed = event == "UNIT_SPELLCAST_SUCCEEDED"
      and name == "player" and tonumber(spellID) == 8690
    local questLogStateChanged, questLogDiff
    local routeActionHandled = false
    local routeActionNeedsRefresh = false
    local hearthstoneDestinationChanged = false
    local inventoryChanges, inventoryError
    local bookPushNeeded, bookPushError = false, nil
    local bookPushedItemID
    if event == "BAG_UPDATE_DELAYED"
      and type(ToDo.RouteActionIntegration) == "table"
      and type(ToDo.RouteActionIntegration.ReconcileBagItemObjectives) == "function" then
      routeActionHandled = ToDo.RouteActionIntegration.ReconcileBagItemObjectives(event)
    end
    if event == "PLAYER_LEVEL_UP" or event == "SPELLS_CHANGED"
      or event == "SKILL_LINES_CHANGED" or event == "NEW_RECIPE_LEARNED"
      or event == "TRAINER_SHOW" or event == "TRAINER_UPDATE" then
      routeActionHandled =
        ToDo.RouteActionIntegration.ReconcileSkillObjectives(event) or routeActionHandled
    end
    if event == "PLAYER_LEVEL_UP" and Number(tonumber(name)) then
      routeActionHandled =
        ToDo.RouteActionIntegration.ReconcileAvailableQuestCoverage(event, {
          { type = "levelUp", level = tonumber(name) },
        }) or routeActionHandled
    end
    local availabilityProjection = ToDo.AvailableQuest.projection
    if (event == "ZONE_CHANGED_NEW_AREA" or event == "PLAYER_ENTERING_WORLD"
      or hearthstoneUsed) and type(availabilityProjection) == "table"
      and type(availabilityProjection.provider) == "table" then
      local position, positionError =
        ToDo.RouteActionIntegration.CurrentSimulationPosition()
      if position then
        routeActionHandled =
          ToDo.RouteActionIntegration.ReconcileAvailableQuestCoverage(event, {
            { type = "move", position = position },
          }) or routeActionHandled
      else
        RouteBuildLog(event, "Could not verify available quest coverage after movement: "
          .. tostring(positionError))
      end
    end
    if event == "ITEM_PUSH" then
      local bookSources = ToDo.BookSources
      if type(bookSources) == "table"
        and type(bookSources.IsNeededItemPush) == "function" then
        local needed, detail = bookSources.IsNeededItemPush(name, castGUID)
        if needed == nil then
          bookPushError = detail
        else
          bookPushNeeded = needed == true
          bookPushedItemID = bookPushNeeded and tonumber(detail) or nil
        end
      else
        bookPushError = "Book item-push detection is unavailable."
      end
      if bookPushError then
        ToDo.LogDiagnostic("Book item push", bookPushError
          .. " No book refresh was scheduled.")
      end
    end
    if event == "ITEM_PUSH" and bookPushNeeded and bookPushedItemID
      and type(ToDo.RouteActionIntegration) == "table"
      and type(ToDo.RouteActionIntegration.ReconcileBookPickup) == "function" then
      local bookPickupHandled = ToDo.RouteActionIntegration.ReconcileBookPickup(
        bookPushedItemID, event)
      routeActionHandled = bookPickupHandled or routeActionHandled
      if not bookPickupHandled then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          "book item #" .. tostring(bookPushedItemID),
          "The book was acquired but no matching pickup task was present in the initial plan.")
      end
    end
    if event == "QUEST_LOG_UPDATE" or event == "QUEST_WATCH_UPDATE"
      or event == "QUEST_ACCEPTED" or event == "QUEST_REMOVED"
      or event == "QUEST_TURNED_IN" then
      questLogStateChanged, questLogDiff = RecordQuestLogState(event, false, event, name)
    end
    if questLogDiff then
      routeActionHandled, routeActionNeedsRefresh = ToDo.RouteActionIntegration.ReconcileQuest(
        event, name, questLogDiff)
    end
    if event == "QUEST_TURNED_IN" and routeActionHandled and not routeActionNeedsRefresh
      and routeRefreshCoordinator
      and type(routeRefreshCoordinator.CancelPendingRefresh) == "function" then
      routeRefreshCoordinator:CancelPendingRefresh(event)
    end
    if event == "HEARTHSTONE_BOUND" then
      local game = ToDo.Ports.Get("wow")
      local bindName
      if type(game) == "table" and type(game.GetBindLocation) == "function" then
        local bindOK, value = pcall(game.GetBindLocation)
        if bindOK and type(value) == "string" and value ~= "" then bindName = value end
      end
      local positionOK, point = false, nil
      local failure
      if type(RouteGeometry) == "table" and type(RouteGeometry.Player) == "function" then
        positionOK, point = pcall(RouteGeometry.Player)
      else
        failure = "ToDo Tracker player coordinates are unavailable."
      end
      if positionOK and HasWorldPoint(point) and db then
        local destination = {
          c = point.c, x = point.x, y = point.y,
          n = bindName or point.n or "Hearthstone bind",
        }
        local previous = db.hearthstoneDestination
        hearthstoneDestinationChanged = type(previous) ~= "table"
          or previous.c ~= destination.c
          or previous.x ~= destination.x
          or previous.y ~= destination.y
        db.hearthstoneDestination = destination
        RouteBuildLog(event, hearthstoneDestinationChanged
          and ("Recorded changed destination: " .. tostring(destination.n) .. ".")
          or ("Destination unchanged: " .. tostring(destination.n) .. "."))
      else
        if positionOK then
          failure = "ToDo Tracker did not return valid world coordinates."
        elseif not failure then
          failure = "ToDo Tracker player lookup failed: " .. tostring(point)
        end
        RouteBuildLog(event, "Destination was not recorded: " .. tostring(failure))
      end
    end
    if event == "PLAYER_REGEN_ENABLED" then
      if frame then
        if frame.routeBuildPausedForCombat and type(frame.routeBuildResume) == "function" then
          frame.routeBuildResume()
        end
        if frame.routeBuildPendingForCombat then
          local forceRebuild = frame.routeBuildPendingForce == true
          local trigger = frame.routeBuildPendingTrigger
          frame.routeBuildPendingForCombat = nil
          frame.routeBuildPendingForce = nil
          frame.routeBuildPendingTrigger = nil
          if frame.routeBuildPendingManual then
            frame.routeBuildPendingManual = nil
            BuildRoute(false, nil, trigger or "Manual build")
          elseif ToDo.RouteAutoRebuild.CanRun() then
            BuildRoute(true, forceRebuild, trigger)
          elseif trigger then
            RouteBuildLog(trigger, "Route not rebuilt (automatic updates are off)")
          end
        end
      end
      local refinement = ToDo.WalkRouteRefinement
      if type(refinement) == "table" and type(refinement.ResumeBackground) == "function" then
        refinement.ResumeBackground()
      end
      RenderOpenWindows()
    end
    if event == "PLAYER_ENTERING_WORLD" and not autoOpenOnLoginHandled then
      autoOpenOnLoginHandled = true
      if db and db.openOnLogin then
        ToDo.StartAutoBuildOnLogin()
      end
    end
    local eventRefreshEnabled = routeRefreshCoordinator
      and routeRefreshCoordinator.enabled() or {}
    local eventStateChanged = questLogStateChanged
    if event == "ITEM_PUSH" then
      eventStateChanged = bookPushNeeded
    elseif event == "HEARTHSTONE_BOUND" then
      eventStateChanged = hearthstoneDestinationChanged
    end
    local eventDecision = ToDo.RouteEventPolicy.Decide(
      event, eventRefreshEnabled, eventStateChanged, questLogDiff)
    local eventRefreshSources = eventDecision.sourceRefreshes
    local eventRefreshAllowed = eventDecision.needsEvaluation
    if eventRefreshAllowed then
      ToDo.RouteSourceCache.Queue(eventRefreshSources)
    end
    local eventRefreshScheduled = (not routeActionHandled or routeActionNeedsRefresh)
      and frame and routeRefreshCoordinator
      and routeRefreshCoordinator:OnEvent(event,
        false, event, eventStateChanged,
        questLogDiff, eventDecision) or false

    local traceSources = eventRefreshAllowed and eventRefreshSources or {}
    if hearthstoneUsed then traceSources = {} end
    if routeActionHandled and not routeActionNeedsRefresh then traceSources = {} end
    local trace = ToDo.RouteEventTraceState.NewRouteEventTrace(event, eventStartedAt,
      eventStateChanged,
      questLogDiff, inventoryChanges, inventoryError, spellID, traceSources)
    local trainerReviewPending = event == "TRAINER_SHOW" or event == "TRAINER_UPDATE"
    local taxiCapturePending =
      event == "TAXIMAP_OPENED" or event == "TAXI_NODE_STATUS_CHANGED"
    local routeEventTraceRelevant =
      ToDo.RouteEventDiagnostics.ShouldTraceEvent(
        event, hearthstoneUsed, bookPushNeeded)

    local sourceRefreshRequested = (not routeActionHandled or routeActionNeedsRefresh)
      and (eventRefreshAllowed
        and (type(eventRefreshSources) ~= "table"
          or next(eventRefreshSources) ~= nil))
    if event == "QUEST_LOG_UPDATE" or event == "QUEST_WATCH_UPDATE"
      or event == "QUEST_ACCEPTED" or event == "QUEST_REMOVED"
      or event == "QUEST_TURNED_IN" or event == "BAG_UPDATE_DELAYED"
      or (event == "ITEM_PUSH" and bookPushNeeded)
      or routeActionHandled or eventRefreshAllowed or eventRefreshScheduled or hearthstoneUsed then
      local eventRefreshSourceNames = {}
      for source, refresh in pairs(type(eventRefreshSources) == "table" and eventRefreshSources or {}) do
        if refresh == true then eventRefreshSourceNames[#eventRefreshSourceNames + 1] = source end
      end
      table.sort(eventRefreshSourceNames)
      RouteBuildLog("Route event response", string.format(
        "event=%s stateChanged=%s actionHandled=%s sourceCheckAllowed=%s evaluationScheduled=%s sourceRefreshRequested=%s sourceCandidates=%s",
        tostring(event), tostring(eventStateChanged), tostring(routeActionHandled),
        tostring(eventRefreshAllowed), tostring(eventRefreshScheduled),
        tostring(sourceRefreshRequested), table.concat(eventRefreshSourceNames, ",")))
    end
    if sourceRefreshRequested and not eventRefreshScheduled then
      InvalidateSourceTaskCounts()
    end

    if frame then UpdateHeader() end
    if sourceRefreshRequested and not eventRefreshScheduled then RenderOpenWindows() end
    if frame then
      if eventRefreshScheduled then
        SetStatus(hearthstoneUsed
          and "Hearthstone used. Checking route inputs..."
          or "Checking task sources and route inputs...")
      elseif hearthstoneUsed then
        if activeStepIndex then
          local routed, message = RouteToStep(activeStepIndex)
          SetStatus(routed and "Hearthstone used. Route order unchanged."
            or ("Hearthstone used; navigation could not be updated: " .. tostring(message)))
        else
          SetStatus("Hearthstone used. Route order unchanged.")
        end
      end
      if event == "TRAINER_SHOW" or event == "TRAINER_UPDATE" then
        local function recordTrainerReview()
          local sources = ToDo and ToDo.QuestieSources
          local reviewChanged = type(sources) == "table"
            and type(sources.MarkTrainerReview) == "function"
            and sources.MarkTrainerReview(db) == true
          if trace then
            trace.waitMs = math.max(0, ToDo.RouteEventTraceState.NowMilliseconds()
              - trace.receivedAt - trace.handlerMs)
            trace.action = ToDo.RouteEventDiagnostics.DescribeAction(event, reviewChanged)
            trace.sources = {}
          end
          if reviewChanged then
            ToDo.RouteActionIntegration.ReconcileSkillObjectives(event)
            RouteBuildLog(event,
              "Trainer review updated; existing route order was preserved.")
            InvalidateSourceTaskCounts()
            RenderOpenWindows()
          end
          if trace then
            ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(trace,
              ToDo.RouteEventTraceState.RouteSignature(routeSteps) ~= routeSignatureBeforeEvent
                and "changed" or "unchanged")
          end
        end
        trace.handlerMs = math.max(0,
          ToDo.RouteEventTraceState.NowMilliseconds() - eventStartedAt)
        if not ToDo.Ports.After(0.25, recordTrainerReview) then
          recordTrainerReview()
        end
      end
    end
    if taxiCapturePending then
      trace.handlerMs = math.max(0,
        ToDo.RouteEventTraceState.NowMilliseconds() - eventStartedAt)
      if event == "TAXIMAP_OPENED" then
        local currentNodes, queryError, destinations =
          ToDo.FlightPathKnowledge.ReadCurrentTaxiNodes()
        taxiEventInfo.currentNodes = currentNodes
        ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic(
          "TODOTRACKER_TAXI_CURRENT_NODE_QUERY", {
            eventInfo = taxiEventInfo,
            currentNodes = currentNodes,
            error = queryError,
          })
        for _, currentNode in ipairs(currentNodes or {}) do
          ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic(
            "TODOTRACKER_TAXI_CURRENT_NODE", currentNode)
        end
        for _, destination in ipairs(destinations or {}) do
          ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic(
            "TODOTRACKER_TAXI_DESTINATION", destination)
        end
      end
      ToDo.FlightPathKnowledge.LogTaxiCaptureDiagnostic("TODOTRACKER_TAXI_EVENT_HANDLER", {
        trigger = event,
        eventInfo = taxiEventInfo,
      })
      ToDo.ScheduleTaxiDialogCapture(event, trace, taxiEventInfo)
    elseif not trainerReviewPending and routeEventTraceRelevant then
      trace.handlerMs = math.max(0,
        ToDo.RouteEventTraceState.NowMilliseconds() - eventStartedAt)
      if eventRefreshScheduled then
        ToDo.RouteEventTraceState.QueueRouteEventTrace(trace)
      else
        ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(trace,
          ToDo.RouteEventTraceState.RouteSignature(routeSteps) ~= routeSignatureBeforeEvent
            and "changed" or "unchanged")
      end
    elseif not frame then
      trace.handlerMs = math.max(0,
        ToDo.RouteEventTraceState.NowMilliseconds() - eventStartedAt)
      trace.action = "Trainer offerings unchanged"
      ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(trace, "unchanged")
    end
  end
end

ToDo.EventRegistrationFailures = ToDo.Ports.RegisterEvents({
  "ADDON_LOADED",
  "QUEST_LOG_UPDATE", "QUEST_WATCH_UPDATE",
  "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN",
  "PLAYER_LEVEL_UP", "SPELLS_CHANGED", "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED",
  "TRAINER_SHOW", "TRAINER_UPDATE", "TAXIMAP_OPENED", "TAXI_NODE_STATUS_CHANGED",
  "BAG_UPDATE_DELAYED", "ITEM_PUSH", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED",
  "ZONE_CHANGED_NEW_AREA", "HEARTHSTONE_BOUND",
  "UNIT_SPELLCAST_SUCCEEDED",
}, ToDo.HandleAddonEvent)
