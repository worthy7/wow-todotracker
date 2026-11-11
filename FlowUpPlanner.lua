local ADDON, ToDo = ...
ToDo = ToDo or {}
ToDo.SourceModes = ToDo.SourceModes or {}
ToDo.SourceModes.OFF = "off"
ToDo.SourceModes.REQUIRED = "required"
ToDo.SourceModes.OPTIONAL = "optional"

local MIN_WIDTH, MIN_HEIGHT = 340, 420
local MAX_WIDTH, MAX_HEIGHT = 620, 820
local SETTINGS_WIDTH, SETTINGS_HEIGHT = 390, 640
local ROUTE_REFRESH_DEBOUNCE = 2
local ACCENT = { 0.56, 0.74, 0.72 }
local TEXT = { 0.93, 0.94, 0.95 }
local MUTED = { 0.62, 0.67, 0.71 }
ToDo.AvailableQuest = ToDo.AvailableQuest or {}
ToDo.AvailableQuest.DEFAULT_RADIUS = 500
ToDo.AvailableQuest.MAX_RADIUS = 5000
local sources = {
  { id = "quests", title = "Pending quest objectives", detail = "Route unfinished quest objectives through MapWise." },
  { id = "availableQuests", title = "Available quests", detail = "Choose which Questie starter types to include, then route them as required tasks or nearby optional tasks. Available quests do not expand the optional search area. Ignore an individual quest to blacklist it until removed in Settings." },
  { id = "availableQuestNPC", title = "NPCs", detail = "Include quests offered directly by NPC quest givers.", parent = "availableQuests", compact = true },
  { id = "availableQuestMobDrops", title = "Mob drops", detail = "Include quests started by items dropped by NPCs.", parent = "availableQuests", compact = true },
  { id = "availableQuestOther", title = "Other starters", detail = "Include game objects, items from objects, and faction-available item vendors.", parent = "availableQuests", compact = true },
  { id = "turnIns", title = "Completed quest turn-ins", detail = "Route completed quests to their hand-in locations.", },
  { id = "pvpQuests", title = "PvP quests", detail = "Route unfinished objectives and completed turn-ins tagged as PvP by QuestieDB." },
  { id = "includeDungeons", title = "Include dungeons", detail = "Include dungeon quests across all quest sources." },
  { id = "flightPaths", title = "Untaken flight paths", detail = "Configure undiscovered and unconfirmed flight paths independently.", group = true },
  { id = "flightPathsUndiscovered", title = "Undiscovered", detail = "Route flight paths confirmed as not learned.", parent = "flightPaths", compact = true, master = true },
  { id = "flightPathsUnconfirmed", title = "Unconfirmed", detail = "Route flight masters whose path status has not been checked. These are not confirmed as untaken.", parent = "flightPaths", compact = true, master = true },
  { id = "skillUpgrades", title = "Skill upgrades", detail = "Choose class skills and profession cap unlocks or recipes.", master = true },
  { id = "classSkills", title = "Class skills", detail = "Spells your class can currently learn at a trainer.", parent = "skillUpgrades" },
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
  { id = "bookTurnIns", title = "Turn in books", detail = "Turn in carried books and books planned for pickup. The grouped librarian stop follows all planned book pickups.", parent = "books", compact = true },
}
local sourceDefaults = {
  quests = "required",
  availableQuests = "off",
  availableQuestNPC = true,
  availableQuestMobDrops = true,
  availableQuestOther = true,
  turnIns = "required",
  pvpQuests = "required",
  flightPathsUndiscovered = "off",
  flightPathsUnconfirmed = "off",
  skillUpgrades = "off",
  books = "off",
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
  mapWiseRoute = true,
  tomTomArrow = false,
}
local routeRefreshEvents = {
  QUEST_WATCH_UPDATE = "quest",
  QUEST_ACCEPTED = "quest",
  QUEST_REMOVED = "quest",
  QUEST_TURNED_IN = "quest",
  PLAYER_LEVEL_UP = "level",
  SPELLS_CHANGED = "skill",
  SKILL_LINES_CHANGED = "skill",
  TRADE_SKILL_UPDATE = "skill",
  TRAINER_SHOW = "trainer",
  TRAINER_UPDATE = "trainer",
  TAXIMAP_OPENED = "taxi",
  TAXI_NODE_STATUS_CHANGED = "taxi",
  MAP_EXPLORATION_UPDATED = "flightPaths",
  PLAYER_ENTERING_WORLD = "location",
  ZONE_CHANGED_NEW_AREA = "location",
  HEARTHSTONE_BOUND = "hearthstone",
}
local DEFAULT_QUEST_LEVEL_GAP = 2
local DEFAULT_AVAILABLE_QUEST_LEVEL_GAP = 5
local MAX_QUEST_LEVEL_GAP = 60
local QUEST_OBJECTIVE_FALLBACKS = {
  { id = "all", label = "All alternatives", categories = { "auctionHouse", "farming", "crafting" } },
  { id = "auction_house", label = "AH fallback", categories = { "auctionHouse" } },
  { id = "farming", label = "Drop fallback", categories = { "farming" } },
  { id = "none", label = "No fallback", categories = {} },
}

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
local routeBreakdown
local routeBreakdownGeneration = 0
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
local routeRefreshGeneration = 0
local taxiCaptureGeneration = 0
local autoOpenOnLoginHandled = false
local routeStartGapElapsed = 0
local sourceTaskCounts = {}
local sourceTaskCountWarnings = {}
local sourceTaskCountsDirty = true
local sourceTaskCountGeneration = 0
local sourceTaskCountRefreshRunning = false
local InvalidateSourceTaskCounts
local StartSourceTaskCountRefresh
local MAX_FLIGHT_PATH_LOG_ENTRIES = 120
local MAX_FLIGHT_PATH_LOG_LINE_LENGTH = 1400

local function Number(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

ToDo.SourceModes.Get = function(id)
  local mode = db and db.sources and db.sources[id]
  if mode == ToDo.SourceModes.REQUIRED or mode == ToDo.SourceModes.OPTIONAL then return mode end
  return ToDo.SourceModes.OFF
end
ToDo.SourceModes.IsEnabled = function(id)
  return ToDo.SourceModes.Get(id) ~= ToDo.SourceModes.OFF
end
ToDo.SourceModes.IsRequired = function(id)
  return ToDo.SourceModes.Get(id) == ToDo.SourceModes.REQUIRED
end
local function FlightPathsEnabled()
  return ToDo.SourceModes.IsEnabled("flightPathsUndiscovered")
    or ToDo.SourceModes.IsEnabled("flightPathsUnconfirmed")
end
local function SourceGroupEnabled(id)
  return id == "flightPaths" or ToDo.SourceModes.IsEnabled(id)
end
local function FlightPathSourceID(stop)
  if stop.flightPathStatus == "undiscovered" then return "flightPathsUndiscovered" end
  if stop.flightPathStatus == "unconfirmed" then return "flightPathsUnconfirmed" end
end
ToDo.SourceModes.HasAvailableQuestCategories = function()
  return db and db.sources and (db.sources.availableQuestNPC == true
    or db.sources.availableQuestMobDrops == true or db.sources.availableQuestOther == true) or false
end
ToDo.AvailableQuest.SelectedCategories = function()
  local selected = db and db.sources or {}
  return {
    npc = selected.availableQuestNPC == true,
    mobDrops = selected.availableQuestMobDrops == true,
    other = selected.availableQuestOther == true,
  }
end
ToDo.SourceModes.Next = function(id)
  local mode = ToDo.SourceModes.Get(id)
  if mode == ToDo.SourceModes.OFF then return ToDo.SourceModes.REQUIRED end
  if mode == ToDo.SourceModes.REQUIRED then return ToDo.SourceModes.OPTIONAL end
  return ToDo.SourceModes.OFF
end
ToDo.SourceModes.AddStop = function(requiredStops, optionalStops, stop, id)
  if ToDo.SourceModes.IsRequired(id) then
    requiredStops[#requiredStops + 1] = stop
  elseif ToDo.SourceModes.Get(id) == ToDo.SourceModes.OPTIONAL then
    optionalStops[#optionalStops + 1] = stop
  end
end
ToDo.SourceModes.HasOptional = function()
  for _, id in ipairs({ "quests", "turnIns", "pvpQuests" }) do
    if ToDo.SourceModes.Get(id) == ToDo.SourceModes.OPTIONAL then return true end
  end
  if ToDo.SourceModes.Get("availableQuests") == ToDo.SourceModes.OPTIONAL
    and ToDo.SourceModes.HasAvailableQuestCategories() then return true end
  if ToDo.SourceModes.Get("flightPathsUndiscovered") == ToDo.SourceModes.OPTIONAL
    or ToDo.SourceModes.Get("flightPathsUnconfirmed") == ToDo.SourceModes.OPTIONAL then
    return true
  end
  if ToDo.SourceModes.Get("skillUpgrades") == ToDo.SourceModes.OPTIONAL then
    for _, source in ipairs(sources) do
      if source.parent == "skillUpgrades" and db.sources[source.id] then return true end
    end
  end
  if ToDo.SourceModes.Get("books") == ToDo.SourceModes.OPTIONAL
    and (db.sources.bookPickups or db.sources.bookTurnIns) then return true end
  return false
end
ToDo.SourceModes.FilterOptional = function(optionalStops, requiredStops, api)
  local planner = type(api) == "table" and api.RoutePlanner
  if type(planner) ~= "table" or type(planner.Distance) ~= "function" then
    return {}, 0, "MapWise distance calculation is unavailable for optional tasks."
  end
  local function hasWorldPoint(point)
    return type(point) == "table" and Number(point.c) and Number(point.x) and Number(point.y)
  end
  local anchors = {}
  local function addAnchor(point)
    if not hasWorldPoint(point) then return false end
    for _, anchor in ipairs(anchors) do
      if point.c == anchor.c and point.x == anchor.x and point.y == anchor.y then
        return true
      end
    end
    anchors[#anchors + 1] = point
    return true
  end
  for _, stop in ipairs(requiredStops or {}) do
    if hasWorldPoint(stop.point) then
      addAnchor(stop.point)
    else
      for _, point in ipairs(stop.points or {}) do
        addAnchor(point)
      end
    end
  end
  local playerWarning
  if type(planner.Player) == "function" then
    local ok, point = pcall(planner.Player, planner)
    if ok and addAnchor(point) then
      playerWarning = nil
    elseif not ok then
      playerWarning = "Could not read the player location for optional tasks: " .. tostring(point)
    else
      playerWarning = "MapWise did not provide a usable player location for optional tasks."
    end
  else
    playerWarning = "MapWise player location is unavailable for optional tasks."
  end
  if #anchors == 0 then
    return {}, 0, playerWarning or "No required task or player location is available to anchor optional tasks."
  end

  local radius = db.optionalTaskRadius
  local filtered = {}
  for _, stop in ipairs(optionalStops or {}) do
    local candidates = stop.points
    if type(candidates) ~= "table" then candidates = { stop.point } end
    local nearby = {}
    for _, point in ipairs(candidates) do
      if hasWorldPoint(point) then
        for _, anchor in ipairs(anchors) do
          if point.c == anchor.c then
            local ok, distance = pcall(planner.Distance, point, anchor)
            if ok and Number(distance) and distance <= radius then
              nearby[#nearby + 1] = point
              break
            end
          end
        end
      end
    end
    if #nearby > 0 then
      local filteredStop = {}
      for key, value in pairs(stop) do filteredStop[key] = value end
      filteredStop.points = nearby
      filtered[#filtered + 1] = filteredStop
    end
  end
  return filtered, #anchors, playerWarning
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
  for _, option in ipairs(QUEST_OBJECTIVE_FALLBACKS) do
    if option.id == value then return value end
  end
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
  if type(GetProfessions) ~= "function" or type(GetProfessionInfo) ~= "function" then return fallback end
  local first, second = GetProfessions()
  local index = slot == 1 and first or second
  if type(index) ~= "number" then return fallback end
  local name = GetProfessionInfo(index)
  return type(name) == "string" and name ~= "" and name or fallback
end

local function SourceTitle(source)
  local title = source.professionSlot and ProfessionTitle(source.professionSlot) or source.title
  if source.mode then title = title .. (source.mode == "skill" and " - skill" or " - recipes") end
  return title
end

local function QuestieDatabase()
  local questieDB = type(_G) == "table" and _G.QuestieDB
  if type(questieDB) == "table" then return questieDB end
  local loader = type(_G) == "table" and _G.QuestieLoader
  if type(loader) ~= "table" or type(loader.ImportModule) ~= "function" then return nil end
  questieDB = loader:ImportModule("QuestieDB")
  return type(questieDB) == "table" and questieDB or nil
end

ToDo.AvailableQuest.QuestieModules = function()
  local loader = type(_G) == "table" and _G.QuestieLoader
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
  local dungeonTagID = 81
  if type(questieDB) == "table" and type(questieDB.questTagIds) == "table"
    and Number(questieDB.questTagIds.DUNGEON) then
    dungeonTagID = questieDB.questTagIds.DUNGEON
  end

  local nativeAvailable = false
  if C_QuestLog and type(C_QuestLog.GetQuestTagInfo) == "function" then
    local ok, info = pcall(C_QuestLog.GetQuestTagInfo, questID)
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
  return ToDo.SourceModes.IsEnabled("quests") or ToDo.SourceModes.IsEnabled("turnIns")
    or ToDo.SourceModes.IsEnabled("pvpQuests")
end

local function SelectedQuestIDs(includeDisabledSources, pvpOnly)
  local api = MapWiseAPI
  local targets = type(api) == "table" and api.QuestTargets
  if type(targets) ~= "table" or type(targets.List) ~= "function" then
    return nil, nil, "MapWise quest routing is unavailable."
  end

  local questRows, meta = targets:List()
  if type(questRows) ~= "table" or type(meta) ~= "table" or meta.available ~= true
    or type(meta.count) ~= "number" then
    return nil, nil, "MapWise cannot read the current quest log."
  end

  local objectiveIDs, turnInIDs = {}, {}
  local playerLevel = type(UnitLevel) == "function" and UnitLevel("player") or nil
  local gap = db and db.questLevelGap or DEFAULT_QUEST_LEVEL_GAP
  local excluded, excludedDungeons, dungeonUnknown, pvpUnclassified = 0, 0, 0, 0
  for _, quest in ipairs(questRows) do
    local selected = false
    if type(quest) == "table" and type(quest.id) == "number"
      and (quest.complete == false or quest.complete == true) then
      local isPvP = PvPQuestStatus(quest.id)
      if isPvP == nil and pvpOnly ~= true then pvpUnclassified = pvpUnclassified + 1 end
      local groupMatches = pvpOnly == nil
        or (pvpOnly == true and isPvP == true)
        or (pvpOnly == false and isPvP ~= true)
      local sourceEnabled
      if isPvP == true then
        sourceEnabled = includeDisabledSources or ToDo.SourceModes.IsEnabled("pvpQuests")
      elseif quest.complete == false then
        sourceEnabled = includeDisabledSources or ToDo.SourceModes.IsEnabled("quests")
      else
        sourceEnabled = includeDisabledSources or ToDo.SourceModes.IsEnabled("turnIns")
      end
      selected = groupMatches and sourceEnabled
    end
    if selected then
      local isDungeon, classified = false, true
      if db.includeDungeons == false then
        isDungeon, classified = DungeonQuestStatus(quest.id)
        if not classified then dungeonUnknown = dungeonUnknown + 1 end
      end
      if isDungeon then
        excludedDungeons = excludedDungeons + 1
      elseif quest.complete == false and gap > 0 and Number(playerLevel) and Number(quest.level)
        and quest.level - playerLevel >= gap then
        excluded = excluded + 1
      elseif quest.complete == false then
        objectiveIDs[#objectiveIDs + 1] = quest.id
      else
        turnInIDs[#turnInIDs + 1] = quest.id
      end
    end
  end
  return objectiveIDs, turnInIDs, nil, meta.ready ~= true and meta.count > 0,
    excluded, excludedDungeons, dungeonUnknown, pvpUnclassified
end

local function QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown, pvpUnclassified)
  local notes = {}
  if excluded > 0 then
    notes[#notes + 1] = string.format("%d quests excluded by the level filter.", excluded)
  end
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
  if not ToDo.SourceModes.IsEnabled("skillUpgrades") then return false end
  for _, source in ipairs(sources) do
    if source.parent == "skillUpgrades" and db.sources[source.id] == true then return true end
  end
  return false
end

local function QuestieReadyForSelectedSources()
  if not HasQuestSources()
    and not (ToDo.SourceModes.IsEnabled("availableQuests")
      and ToDo.SourceModes.HasAvailableQuestCategories())
    and not SkillSourcesEnabled() then
    return true
  end
  local questie = type(_G) == "table" and _G.Questie
  local questieAPI = type(questie) == "table" and questie.API
  return type(questieAPI) ~= "table" or type(questieAPI.isReady) ~= "boolean"
    or questieAPI.isReady
end

local function HasRouteSources()
  return HasQuestSources()
    or ToDo.SourceModes.IsEnabled("availableQuests")
      and ToDo.SourceModes.HasAvailableQuestCategories()
    or FlightPathsEnabled()
    or SkillSourcesEnabled()
    or ToDo.SourceModes.IsEnabled("books")
      and (db.sources.bookPickups or db.sources.bookTurnIns)
end

local function ShouldRefreshRouteForEvent(event)
  local eventType = routeRefreshEvents[event]
  if eventType == "quest" then
    return HasQuestSources() or (ToDo.SourceModes.IsEnabled("availableQuests")
      and ToDo.SourceModes.HasAvailableQuestCategories())
      or (event == "QUEST_TURNED_IN"
        and ToDo.SourceModes.IsEnabled("books")
        and db and db.sources and db.sources.bookTurnIns == true)
  end
  if eventType == "skill" then
    return SkillSourcesEnabled()
  end
  if eventType == "level" then
    return HasQuestSources()
      or (ToDo.SourceModes.IsEnabled("availableQuests")
        and ToDo.SourceModes.HasAvailableQuestCategories())
      or SkillSourcesEnabled()
  end
  if eventType == "flightPaths" then
    return FlightPathsEnabled()
  end
  if eventType == "location" then
    return HasRouteSources()
  end
  if eventType == "hearthstone" then
    return HasRouteSources()
  end
  return false
end

local function SetStatus(message)
  if frame and frame.status then frame.status:SetText(message or "") end
  if settingsFrame and settingsFrame.status then settingsFrame.status:SetText(message or "") end
end

local function RenderOpenWindows()
  if frame and frame:IsShown() and frame.Render then frame:Render() end
  if settingsFrame and settingsFrame:IsShown() and settingsFrame.Render then settingsFrame:Render() end
end

local function AddUnmapped(rows, source, title, reason)
  rows[#rows + 1] = {
    source = source,
    title = type(title) == "string" and title ~= "" and title or "Unlabeled task",
    reason = type(reason) == "string" and reason ~= "" and reason or "No location was resolved.",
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
  SetStatus(message)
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
  local api = MapWiseAPI
  local routeUI = type(api) == "table" and api.RouteUI
  if type(routeUI) == "table" and type(routeUI.PointLabel) == "function" then
    local label = routeUI:PointLabel(point)
    if not IsGenericPointLabel(label) then return label end
  end
  if not IsGenericPointLabel(point.n) then return point.n end
  local zoneID = tonumber(point.zone)
  if zoneID and C_Map and type(C_Map.GetMapInfo) == "function" then
    local ok, info = pcall(C_Map.GetMapInfo, zoneID)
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
  local labels = {
    objective = "QUEST OBJECTIVE",
    availableQuest = "AVAILABLE QUEST",
    turnin = "QUEST COMPLETION",
    flightPath = "FLIGHT PATH",
    bookPickup = "BOOK PICKUP",
    bookTurnIn = "BOOK TURN-IN",
    classSkill = "CLASS SKILL",
    professionSkill = "PROFESSION SKILL",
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
    availableQuest = "Interface\\GossipFrame\\AvailableQuestIcon",
    turnin = "Interface\\GossipFrame\\ActiveQuestIcon",
    flightPath = "Interface\\MINIMAP\\TRACKING\\FlightMaster",
    bookPickup = "Interface\\Icons\\INV_Misc_Book_09",
    bookTurnIn = "Interface\\Icons\\INV_Misc_Book_09",
    classSkill = "Interface\\GossipFrame\\TrainerGossipIcon",
    professionSkill = "Interface\\GossipFrame\\TrainerGossipIcon",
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
    and objective.required > 0 and not label:match("%d+%s*/%s*%d+") then
    progressText = string.format("%d/%d", objective.current, objective.required)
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
  if (type(itemName) ~= "string" or itemName == "") and type(GetItemInfo) == "function" then
    local ok, name = pcall(GetItemInfo, goal.id)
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
  if type(goal) ~= "table" or goal.kind ~= "item" or not Number(goal.id)
    or type(GetItemCount) ~= "function" then
    return nil, nil, false
  end
  local ok, count = pcall(GetItemCount, goal.id)
  if not ok or not Number(count) then count = nil end
  local required = type(objective) == "table" and Number(objective.required)
      and objective.required > 0 and objective.required
    or Number(goal.count) and goal.count > 0 and goal.count or nil
  if type(objective) == "table" and Number(objective.current) then
    count = math.max(count or 0, objective.current)
  end
  if not count then return nil, required, false end
  return count, required, required ~= nil and count >= required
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
  local questieDB = QuestieDatabase()
  if type(questieDB) ~= "table" or type(questieDB.GetQuest) ~= "function" then return end
  local quest = questieDB.GetQuest(questID)
  return type(quest) == "table" and type(quest.ObjectiveData) == "table"
    and quest.ObjectiveData or nil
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

local function CollectQuestStops(api, objectiveIDs, turnInIDs, progress)
  progress = type(progress) == "function" and progress or YieldRouteBuild
  local targets = type(api) == "table" and api.QuestTargets
  if type(targets) ~= "table" or type(targets.Snapshot) ~= "function"
    or type(targets.Plan) ~= "function" or type(targets.MatchGoals) ~= "function"
    or type(targets.Point) ~= "function" then
    return nil, 0, "MapWise objective data is unavailable."
  end

  local stops, missing, unmapped = {}, 0, {}
  local totalQuests = #objectiveIDs + #turnInIDs
  for questIndex, questID in ipairs(objectiveIDs) do
    local snapshot = targets:Snapshot(questID, "objective")
    local plan = targets:Plan(questID)
    local addedForQuest = 0
    if type(snapshot) == "table" and snapshot.onQuest == true then
      local objectives = type(snapshot.objectives) == "table" and snapshot.objectives or {}
      local goals = type(plan) == "table" and type(plan.goals) == "table" and plan.goals or {}
      local questieObjectiveData = QuestieObjectiveDataFor(questID)
      local matches, matchedObjectives = MatchQuestGoals(
        goals, objectives, targets:MatchGoals(goals, objectives), questieObjectiveData)
      local unresolvedGoals = 0
      for goalIndex, goal in ipairs(goals) do
        local objectiveIndex = matches[goalIndex]
        local objective = objectiveIndex and objectives[objectiveIndex]
        local itemCount, itemRequired, itemSatisfied = ItemObjectiveProgress(goal, objective)
        local objectiveFinished = ObjectiveComplete(objective)
        if type(goal) == "table" and not objectiveFinished and not itemSatisfied
          and objective then
          unresolvedGoals = unresolvedGoals + 1
          local mobTargetName
          if goal.kind == "npc" then
            local objectiveDataIndex = tonumber(objective.index) or objectiveIndex
            local objectiveData = type(questieObjectiveData) == "table"
              and questieObjectiveData[objectiveDataIndex]
            local objectiveType = type(objectiveData) == "table"
              and type(objectiveData.Type) == "string" and objectiveData.Type:lower() or ""
            local objectiveKind = NormalizeObjectiveLabel(objective.kind)
            local isMobObjective = objectiveType == "monster" or objectiveType == "killcredit"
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
          if goal.kind == "item" and itemRequired and itemCount
            and not label:match("%d+%s*/%s*%d+") then
            progressText = string.format("%d/%d", itemCount, itemRequired)
          end
          local fallbackOption = QuestObjectiveFallbackOption()
          local itemSources
          local questieSources = ToDo and ToDo.QuestieSources
          if goal.kind == "item" and Number(tonumber(goal.id))
            and type(questieSources) == "table"
            and type(questieSources.ItemObjectiveSources) == "function" then
            itemSources = questieSources.ItemObjectiveSources(
              api, goal.id, progress, fallbackOption.categories)
          end
          local objectiveDetails = {}
          local mapWisePoints = {}
          local mapWisePointCount = 0
          for _, candidate in ipairs(type(goal.points) == "table" and goal.points or {}) do
            if type(candidate) == "table" then
              local point = targets:Point(tonumber(candidate.zone), candidate.x, candidate.y, label)
              if point then
                mapWisePoints[#mapWisePoints + 1] = point
                mapWisePointCount = mapWisePointCount + 1
              end
            end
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
          local points
          if #questieMobDropPoints > 0 then
            points = questieMobDropPoints
            objectiveDetails[#objectiveDetails + 1] =
              "Using QuestieDB mob-drop locations; Auction House and crafting alternatives are skipped."
          elseif questieMobDropKnown and #fallbackMobPoints > 0 then
            points = fallbackMobPoints
            objectiveDetails[#objectiveDetails + 1] =
              "QuestieDB identifies this as a mob-drop item; using available mob locations."
          elseif #(trackerPoints or {}) > 0 then
            points = trackerPoints
            objectiveDetails[#objectiveDetails + 1] = trackerReason
              or "Using Questie's tracker map markers for this objective."
          else
            points = mapWisePoints
          end
          if not questieMobDropKnown and itemSources and mapWisePointCount > 0
            and #(trackerPoints or {}) == 0 then
            objectiveDetails[#objectiveDetails + 1] =
              "MapWise objective coordinates and item-source markers are included as route alternatives."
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
          if #points > 0 then
            stops[#stops + 1] = {
              kind = "objective",
              questID = questID,
              questTitle = snapshot.title or ("Quest #" .. questID),
              objectiveText = label,
              mobTargetName = mobTargetName,
              progressText = progressText,
              details = #objectiveDetails > 0 and objectiveDetails or nil,
              points = points,
            }
            addedForQuest = addedForQuest + 1
          else
            missing = missing + 1
            local reason = "MapWise has no route coordinates for this objective."
            if goal.kind == "item" and #fallbackOption.categories == 0 then
              reason = "Questie and MapWise have no objective markers, and item-source fallbacks are disabled."
            end
            if trackerReason then reason = reason .. " " .. trackerReason end
            if #objectiveDetails > 0 then
              reason = reason .. " " .. table.concat(objectiveDetails, " ")
            end
            AddUnmapped(unmapped, "Quest objectives",
              string.format("%s — %s", snapshot.title or ("Quest #" .. questID), label),
              reason)
          end
        end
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
              stops[#stops + 1] = {
                kind = "objective",
                questID = questID,
                questTitle = snapshot.title or ("Quest #" .. questID),
                objectiveText = label,
                mobTargetName = mobTargetName,
                progressText = progressText,
                points = { target.point },
              }
              addedForQuest = addedForQuest + 1
              matchedObjectives[objectiveIndex] = true
            end
          end
        end
      end
      for objectiveIndex, objective in ipairs(objectives) do
        if not matchedObjectives[objectiveIndex] and not ObjectiveComplete(objective) then
          local label = QuestObjectiveDetails(objective)
          local questieSources = ToDo and ToDo.QuestieSources
          local trackerPoints, trackerReason = {}, nil
          if type(questieSources) == "table"
            and type(questieSources.TrackerObjectivePoints) == "function" then
            trackerPoints, trackerReason = questieSources.TrackerObjectivePoints(
              api, questID, objective.index or objectiveIndex, label)
          end
          if #(trackerPoints or {}) > 0 then
            local objectiveLabel, progressText = QuestObjectiveDetails(objective)
            stops[#stops + 1] = {
              kind = "objective",
              questID = questID,
              questTitle = snapshot.title or ("Quest #" .. questID),
              objectiveText = objectiveLabel,
              progressText = progressText,
              details = {
                trackerReason
                  or "Using Questie's tracker map markers; no matching QuestieDB/MapWise source goal was identified.",
              },
              points = trackerPoints,
            }
            addedForQuest = addedForQuest + 1
            matchedObjectives[objectiveIndex] = true
          else
            missing = missing + 1
            local reason =
              "WoW reports this active objective, but no matching QuestieDB/MapWise source goal was identified."
            if trackerReason then reason = reason .. " " .. trackerReason end
            AddUnmapped(unmapped, "Quest objectives",
              string.format("%s — %s", snapshot.title or ("Quest #" .. questID), label), reason)
          end
        end
      end
    else
      missing = missing + 1
      AddUnmapped(unmapped, "Quest objectives",
        type(snapshot) == "table" and snapshot.title or ("Quest #" .. questID),
        type(snapshot) == "table" and (snapshot.reason or "The quest is not available in the active quest log.")
          or "MapWise did not return a quest objective snapshot.")
    end
    progress(string.format("Resolving quest objectives (%d/%d)...",
      questIndex, totalQuests))
  end

  for turnInIndex, questID in ipairs(turnInIDs) do
    local snapshot = targets:Snapshot(questID, "turnin")
    local turnInPlan = targets:Plan(questID)
    local targetNamesByID = {}
    local turnInRecords = type(turnInPlan) == "table"
      and type(turnInPlan.turnIns) == "table" and turnInPlan.turnIns or {}
    for _, record in ipairs(turnInRecords) do
      if type(record) == "table" and record.id ~= nil
        and type(record.name) == "string" and record.name ~= "" then
        targetNamesByID[tostring(record.id)] = record.name
      end
    end
    local points = {}
    local targetName
    if type(snapshot) == "table" and snapshot.onQuest == true and snapshot.complete == true then
      for _, target in ipairs(snapshot.targets or {}) do
        if target.role == "turnin" and target.point then
          points[#points + 1] = target.point
          local recordID = target.point.recordID
          if target.source == "database" and recordID ~= nil then
            local npcName = targetNamesByID[tostring(recordID)]
            if npcName then
              target.point.targetName = npcName
              targetName = targetName or npcName
            end
          end
        end
      end
    end
    if #points > 0 then
      stops[#stops + 1] = {
        kind = "turnin",
        questID = questID,
        questTitle = snapshot.title or ("Quest #" .. questID),
        objectiveText = "Quest hand-in",
        targetName = targetName,
        points = points,
      }
    else
      missing = missing + 1
      AddUnmapped(unmapped, "Quest turn-ins",
        type(snapshot) == "table" and snapshot.title or ("Quest #" .. questID),
        type(snapshot) == "table" and (snapshot.reason or "No hand-in location was resolved.")
          or "MapWise did not return a quest hand-in snapshot.")
    end
    progress(string.format("Resolving quest hand-ins (%d/%d)...",
      #objectiveIDs + turnInIndex, totalQuests))
  end
  return stops, missing, nil, unmapped
end

local function RealmIsPvP()
  if type(GetRealmPVPType) ~= "function" then return nil end
  local ok, realmType = pcall(GetRealmPVPType)
  if not ok then return nil end
  if type(realmType) == "boolean" then return realmType end
  if type(realmType) ~= "string" then return nil end
  realmType = realmType:lower():gsub("[%s_%-]", "")
  if realmType == "pvp" or realmType == "rppvp" then return true end
  if realmType == "normal" or realmType == "pve" or realmType == "rp" then return false end
  return nil
end

local function TaxiFactionAllowed(nodeFaction, playerFaction, isPvPRealm)
  local factionEnum = type(Enum) == "table" and Enum.FlightPathFaction or nil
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
  if type(UnitGUID) == "function" then
    local ok, guid = pcall(UnitGUID, "player")
    if ok and type(guid) == "string" and guid ~= "" then return guid end
  end
  local realm = type(GetRealmName) == "function" and GetRealmName() or ""
  local name = type(UnitName) == "function" and UnitName("player") or "player"
  return tostring(realm) .. ":" .. tostring(name)
end

local function FlightPathProfile()
  db.flightPathKnowledge = type(db.flightPathKnowledge) == "table" and db.flightPathKnowledge or {}
  local key = FlightPathCharacterKey()
  local profile = db.flightPathKnowledge[key]
  if type(profile) ~= "table" then
    profile = { nodes = {}, continents = {} }
    db.flightPathKnowledge[key] = profile
  end
  profile.nodes = type(profile.nodes) == "table" and profile.nodes or {}
  profile.continents = type(profile.continents) == "table" and profile.continents or {}
  profile.mapExploration = type(profile.mapExploration) == "table" and profile.mapExploration or {}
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
    TRADE_SKILL_UPDATE = "Trade skill changed",
    TRAINER_SHOW = "Trainer opened",
    TRAINER_UPDATE = "Trainer updated",
    TAXIMAP_OPENED = "Flight map opened",
    TAXI_NODE_STATUS_CHANGED = "Flight path status changed",
    MAP_EXPLORATION_UPDATED = "Map exploration changed",
    BAG_UPDATE_DELAYED = "Bag contents changed",
    ["Quest objectives and turn-ins"] = "Quest objectives and turn-ins",
    ["PvP quests"] = "PvP quests",
    ["Flight paths"] = "Flight paths",
    ["Skill upgrades"] = "Skill upgrades",
    ["Available quests"] = "Available quests",
    ["Optional task filtering"] = "Optional task filtering",
  }
  local event = labels[trigger] or tostring(trigger or "Unknown event")
    :gsub("_", " "):gsub("%-", " "):lower()
    :gsub("(%a)([%w]*)", function(first, rest) return first:upper() .. rest end)
  local line = date("%Y-%m-%d %H:%M:%S") .. " | " .. event .. " | " .. tostring(outcome)
  local log = db.routeBuildLog
  log[#log + 1] = line
  while #log > MAX_FLIGHT_PATH_LOG_ENTRIES do
    table.remove(log, 1)
  end
  if diagnosticChatFrame and type(diagnosticChatFrame.AddMessage) == "function" then
    diagnosticChatFrame:AddMessage("|cff66ccffToDoTracker|r " .. line)
  end
end

local function RouteSourceStart(source)
  RouteBuildLog(source, "Recalculating")
  return debugprofilestop and debugprofilestop() or GetTime() * 1000
end

local function RouteSourceFinish(source, startedAt, result)
  local finishedAt = debugprofilestop and debugprofilestop() or GetTime() * 1000
  RouteBuildLog(source, string.format("Finished in %.0f ms (%s)",
    math.max(0, finishedAt - startedAt), tostring(result)))
end

local function FlightPathLogSample(samples, value, limit)
  if #samples >= (limit or 12) then return end
  samples[#samples + 1] = tostring(value)
end

local function FlightPathMapExplored(profile, nodeID)
  local record = profile.mapExploration[tostring(nodeID)]
  for _, observation in pairs(type(record) == "table" and record.maps or {}) do
    if type(observation) == "table" and observation.explored == true then return true end
  end
  return false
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
  if oldStatus == "discovered" and status == "notDiscovered" and source == "taxiMap" then
    FlightPathLog("taxi-map-corrected-native", {
      node = nodeID, previousSource = oldSource or "unknown",
      previousStatus = oldStatus, status = status,
    })
  end
  profile.nodes[key] = { status = status, source = source, at = FlightPathTimestamp() }
  return true
end

local function TaxiMapIDs()
  local maps, seenMaps = {}, {}
  local function add(mapID)
    if Number(mapID) and not seenMaps[mapID] then
      seenMaps[mapID] = true
      maps[#maps + 1] = mapID
    end
  end
  if type(GetTaxiMapID) == "function" then
    local ok, mapID = pcall(GetTaxiMapID)
    if ok then add(mapID) end
  end
  add(1414)
  add(1415)
  if type(C_Map) == "table" and type(C_Map.GetBestMapForUnit) == "function" then
    local ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
    if ok then add(mapID) end
  end
  return maps
end

local function UpdateFlightPathStatusFromWorldMaps(profile)
  if not C_TaxiMap or type(C_TaxiMap.GetTaxiNodesForMap) ~= "function" then
    FlightPathLog("native-map-api-missing", { api = "C_TaxiMap.GetTaxiNodesForMap" })
    return false, false, false, 0
  end
  local resetCount, resetSamples = 0, {}
  for nodeID, knowledge in pairs(profile.nodes) do
    if type(knowledge) == "table" and knowledge.status == "discovered"
      and knowledge.source == "nativeMap" then
      profile.nodes[nodeID] = {
        status = "unknown",
        source = "nativeFalseIgnored",
        at = FlightPathTimestamp(),
      }
      resetCount = resetCount + 1
      FlightPathLogSample(resetSamples, nodeID)
    end
  end
  if resetCount > 0 then
    FlightPathLog("native-false-discarded", {
      count = resetCount, sample = table.concat(resetSamples, ","),
    })
  end
  local observed, hasStatus, queryFailed = {}, false, false
  local rowsWithStatus, rowsUndiscovered, rowsNotUndiscovered = 0, 0, 0
  local mapExplorationAPI = type(C_MapExplorationInfo) == "table"
    and type(C_MapExplorationInfo.GetExploredAreaIDsAtPosition) == "function"
  local exploredNodeIDs = {}
  if not mapExplorationAPI then
    FlightPathLog("map-exploration-api-missing", { api = "C_MapExplorationInfo.GetExploredAreaIDsAtPosition" })
  end
  for _, mapID in ipairs(TaxiMapIDs()) do
    local ok, rows = pcall(C_TaxiMap.GetTaxiNodesForMap, mapID)
    if not ok then
      queryFailed = true
      FlightPathLog("native-map-scan", { map = mapID, error = rows })
    elseif type(rows) == "table" then
      local withStatus, undiscovered, notUndiscovered = 0, 0, 0
      local positionCount, exploredRows, explorationErrors = 0, 0, 0
      local mapExploredCount, mapExploredNodeIDs = 0, {}
      local samples, explorationSamples = {}, {}
      for _, node in ipairs(rows) do
        if type(node) == "table" and node.nodeID and not node.isMapLayerTransition then
          if type(node.isUndiscovered) == "boolean" then
            hasStatus = true
            withStatus = withStatus + 1
            rowsWithStatus = rowsWithStatus + 1
            if node.isUndiscovered then
              undiscovered = undiscovered + 1
              rowsUndiscovered = rowsUndiscovered + 1
            else
              notUndiscovered = notUndiscovered + 1
              rowsNotUndiscovered = rowsNotUndiscovered + 1
            end
            FlightPathLogSample(samples, tostring(node.nodeID) .. ":" ..
              tostring(node.name or "?") .. ":f=" .. tostring(node.faction or "?") ..
              ":isUndiscovered=" .. tostring(node.isUndiscovered))
            if node.isUndiscovered then
              observed[node.nodeID] = { status = "notDiscovered" }
            end
          end
          if mapExplorationAPI and node.position ~= nil then
            positionCount = positionCount + 1
            local exploredOK, areaIDs = pcall(
              C_MapExplorationInfo.GetExploredAreaIDsAtPosition, mapID, node.position)
            if not exploredOK then
              explorationErrors = explorationErrors + 1
            elseif type(areaIDs) == "table" and #areaIDs > 0 then
              exploredRows = exploredRows + 1
              local nodeKey = tostring(node.nodeID)
              exploredNodeIDs[nodeKey] = true
              if not mapExploredNodeIDs[nodeKey] then
                mapExploredNodeIDs[nodeKey] = true
                mapExploredCount = mapExploredCount + 1
              end
              local record = profile.mapExploration[nodeKey]
              if type(record) ~= "table" then
                record = { maps = {} }
                profile.mapExploration[nodeKey] = record
              end
              record.maps = type(record.maps) == "table" and record.maps or {}
              local mapKey = tostring(mapID)
              if type(record.maps[mapKey]) ~= "table" then
                local savedAreaIDs = {}
                for _, areaID in ipairs(areaIDs) do savedAreaIDs[#savedAreaIDs + 1] = areaID end
                record.maps[mapKey] = {
                  explored = true,
                  areaIDs = savedAreaIDs,
                  at = FlightPathTimestamp(),
                }
              end
              FlightPathLogSample(explorationSamples, nodeKey .. ":" ..
                tostring(node.name or "?") .. ":areas=" .. table.concat(areaIDs, "+"))
            end
          end
        end
      end
      FlightPathLog("native-map-scan", {
        map = mapID, rows = #rows, withStatus = withStatus,
        undiscovered = undiscovered, isUndiscoveredFalse = notUndiscovered,
        sample = table.concat(samples, ","),
      })
      if mapExplorationAPI then
        FlightPathLog("map-exploration-scan", {
          map = mapID, rows = #rows, positions = positionCount,
          exploredRows = exploredRows, exploredNodes = mapExploredCount,
          errors = explorationErrors, sample = table.concat(explorationSamples, ","),
        })
      end
    else
      FlightPathLog("native-map-scan", { map = mapID, resultType = type(rows) })
    end
  end
  local changed = false
  for nodeID, entry in pairs(observed) do
    changed = SetFlightPathStatus(profile, nodeID, entry.status, "nativeMap") or changed
  end
  local exploredCount = 0
  for _ in pairs(exploredNodeIDs) do exploredCount = exploredCount + 1 end
  return hasStatus, queryFailed, changed, rowsWithStatus, rowsUndiscovered, rowsNotUndiscovered, exploredCount
end

local function CaptureTaxiMapSnapshot(profile, data)
  if not C_TaxiMap or type(C_TaxiMap.GetAllTaxiNodes) ~= "function" then
    FlightPathLog("taxi-map-api-missing", { api = "C_TaxiMap.GetAllTaxiNodes" })
    return false, 0, 0
  end
  local stateEnum = type(Enum) == "table" and Enum.FlightPathState or nil
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local changed = false
  local seenOrigins = {}
  local mapScans, snapshots, originSamples = 0, 0, {}

  for _, mapID in ipairs(TaxiMapIDs()) do
    local ok, rows = pcall(C_TaxiMap.GetAllTaxiNodes, mapID)
    if not ok then
      FlightPathLog("taxi-map-scan", { map = mapID, error = rows })
    elseif type(rows) == "table" then
      mapScans = mapScans + 1
      local originID
      local stateCounts, samples = {}, {}
      local directEdges, nodeRows = 0, 0
      for _, node in ipairs(rows) do
        if type(node) == "table" and node.nodeID and not node.isMapLayerTransition then
          nodeRows = nodeRows + 1
          if Number(node.state) then
            local stateKey = tostring(node.state)
            stateCounts[stateKey] = (stateCounts[stateKey] or 0) + 1
          end
          if node.state == currentState then originID = originID or node.nodeID end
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
        FlightPathLogSample(originSamples, tostring(originID))
        local originData = data and type(data.nodes) == "table"
          and (data.nodes[originID] or data.nodes[tonumber(originID)])
        local continent = type(originData) == "table" and Number(originData.c) and originData.c or mapID
        local continentKey = tostring(continent)
        local continentData = profile.continents[continentKey]
        if type(continentData) ~= "table" then
          continentData = { masters = {} }
          profile.continents[continentKey] = continentData
        end
        continentData.masters = type(continentData.masters) == "table" and continentData.masters or {}
        local masterKey = tostring(originID)
        local snapshot = { states = {}, updatedAt = FlightPathTimestamp() }
        for _, node in ipairs(rows) do
          if type(node) == "table" and node.nodeID and Number(node.state) and not node.isMapLayerTransition then
            snapshot.states[tostring(node.nodeID)] = node.state
            local targets = data and type(data.flights) == "table"
              and (data.flights[originID] or data.flights[tostring(originID)])
            local isDirectCandidate = type(targets) == "table"
              and (targets[node.nodeID] or targets[tostring(node.nodeID)]) ~= nil
            if isDirectCandidate then directEdges = directEdges + 1 end
            local mapWiseNode = data and type(data.nodes) == "table"
              and (data.nodes[node.nodeID] or data.nodes[tonumber(node.nodeID)])
            FlightPathLogSample(samples, tostring(node.nodeID) .. ":" ..
              tostring(node.name or (type(mapWiseNode) == "table" and mapWiseNode.n) or "?") ..
              ":state=" .. tostring(node.state) ..
              ":f=" .. tostring(type(mapWiseNode) == "table" and mapWiseNode.f or "?") ..
              (isDirectCandidate and ":directEdge" or ""))
          end
        end
        continentData.masters[masterKey] = snapshot
        changed = true
      end
      FlightPathLog("taxi-map-scan", {
        map = mapID, rows = nodeRows, origin = originID or "none",
        states = table.concat(stateParts, ","), directEdges = directEdges,
        sample = table.concat(samples, ","),
      })
    else
      FlightPathLog("taxi-map-scan", { map = mapID, resultType = type(rows) })
    end
  end
  FlightPathLog("taxi-map-snapshot", {
    maps = mapScans, origins = snapshots, originIDs = table.concat(originSamples, ","),
  })
  return changed, mapScans, snapshots
end

local function ApplyTaxiMapSnapshots(profile, data)
  if type(data) ~= "table" or type(data.nodes) ~= "table" or type(data.flights) ~= "table" then
    FlightPathLog("taxi-snapshot-apply-skipped", { reason = "MapWise nodes or flights unavailable" })
    return false, 0, 0, 0
  end
  local stateEnum = type(Enum) == "table" and Enum.FlightPathState or nil
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local reachableState = type(stateEnum) == "table" and stateEnum.Reachable or 1
  local unreachableState = type(stateEnum) == "table" and stateEnum.Unreachable or 2
  local changed, snapshots, reachable, inferred = false, 0, 0, 0

  for _, continentData in pairs(profile.continents) do
    for masterKey, snapshot in pairs(type(continentData) == "table" and continentData.masters or {}) do
      snapshots = snapshots + 1
      local masterID = tonumber(masterKey) or masterKey
      local destinations = data.flights[masterID] or data.flights[tostring(masterID)]
      for nodeKey, state in pairs(type(snapshot) == "table" and snapshot.states or {}) do
        local nodeID = tonumber(nodeKey) or nodeKey
        if state == currentState or state == reachableState then
          reachable = reachable + 1
          changed = SetFlightPathStatus(profile, nodeID, "discovered", "taxiMap") or changed
        elseif state == unreachableState and type(destinations) == "table"
          and (destinations[nodeID] or destinations[tostring(nodeID)]) then
          inferred = inferred + 1
          changed = SetFlightPathStatus(profile, nodeID, "notDiscovered", "taxiMap") or changed
        end
      end
    end
  end
  FlightPathLog("taxi-snapshot-apply", {
    snapshots = snapshots, reachable = reachable, inferred = inferred,
    changed = changed, stateValues = currentState .. "," .. reachableState .. "," .. unreachableState,
  })
  return changed, snapshots, reachable, inferred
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

local function CollectFlightPathStops(api, includeDisabled, includeAllStatuses)
  if not includeDisabled and not FlightPathsEnabled() then
    FlightPathLog("flightpath-build-skipped", { reason = "source disabled" })
    return {}, 0, nil, {}
  end
  local planner = type(api) == "table" and api.RoutePlanner
  if type(planner) ~= "table" or type(planner.Data) ~= "function" then
    FlightPathLog("flightpath-build-failed", { reason = "MapWise RoutePlanner.Data unavailable" })
    return {}, 0, "MapWise's flight-master list is unavailable.", {}, false
  end
  local ok, data = pcall(planner.Data, planner)
  if not ok or type(data) ~= "table" or type(data.nodes) ~= "table" then
    FlightPathLog("flightpath-build-failed", { reason = ok and "MapWise node data missing" or data })
    return {}, 0, "MapWise could not provide the flight-master list.", {}, false
  end

  local profile = FlightPathProfile()
  local nativeStatusAvailable, queryFailed, nativeChanged, nativeRows, nativeUndiscovered, nativeNotUndiscovered,
    mapExploredNodes =
    UpdateFlightPathStatusFromWorldMaps(profile)
  local _, taxiMaps, taxiSnapshots = CaptureTaxiMapSnapshot(profile, data)
  local _, appliedSnapshots, taxiReachable, taxiInferred = ApplyTaxiMapSnapshots(profile, data)
  local playerFactionName = type(UnitFactionGroup) == "function" and UnitFactionGroup("player")
  local playerFaction = playerFactionName == "Horde" and "H" or playerFactionName == "Alliance" and "A" or nil
  if not playerFaction then
    FlightPathLog("flightpath-build-failed", { reason = "player faction unavailable" })
    return {}, 0, "Could not determine the player's faction for flight-path filtering.", {}, false
  end
  local isPvPRealm = RealmIsPvP()
  local includeUndiscovered = includeAllStatuses
    or ToDo.SourceModes.IsEnabled("flightPathsUndiscovered")
  local includeUnconfirmed = includeAllStatuses
    or ToDo.SourceModes.IsEnabled("flightPathsUnconfirmed")
  local stops, missing, unmapped, warnings = {}, 0, {}, {}
  local candidateCount, eligibleCount = 0, 0
  local unknownCount, discoveredCount, notDiscoveredCount, assumedVisitedCount = 0, 0, 0, 0
  local factionExcluded, missingFaction, unknownRealmWithOpposingNodes = 0, false, false
  local unknownSamples, taskSamples, visitedSamples = {}, {}, {}
  for nodeID, node in pairs(data.nodes) do
    if type(node) == "table" and node.z then
      candidateCount = candidateCount + 1
      local allowed, opposingFaction, factionKnown = TaxiFactionAllowed(node.f, playerFaction, isPvPRealm)
      if not factionKnown then missingFaction = true end
      if opposingFaction and isPvPRealm == nil then unknownRealmWithOpposingNodes = true end
      if allowed then
        eligibleCount = eligibleCount + 1
        local key = tostring(nodeID)
        local knowledge = profile.nodes[key]
        if type(knowledge) ~= "table" then
          knowledge = { status = "unknown" }
          profile.nodes[key] = knowledge
        end
        if FlightPathMapExplored(profile, nodeID) then
          discoveredCount = discoveredCount + 1
          assumedVisitedCount = assumedVisitedCount + 1
          FlightPathLogSample(visitedSamples, tostring(nodeID) .. ":" .. tostring(node.n or "?"))
        elseif knowledge.status == "notDiscovered" then
          notDiscoveredCount = notDiscoveredCount + 1
          if includeUndiscovered then
            if Number(node.c) and Number(node.x) and Number(node.y) then
              local details = knowledge.source == "nativeMap"
                and "WoW reports this taxi node as undiscovered."
                or "A flight-master taxi map confirmed no available direct route to this node."
              stops[#stops + 1] = {
                kind = "flightPath",
                sourceKind = "flightPath",
                flightPathStatus = "undiscovered",
                questTitle = node.n or "Flight path",
                objectiveText = "Discover flight path",
                details = { details },
                points = { {
                  c = node.c, x = node.x, y = node.y, n = node.n, zone = node.z,
                  nodeID = tonumber(nodeID) or nodeID,
                } },
              }
              FlightPathLogSample(taskSamples, tostring(nodeID) .. ":" .. tostring(node.n or "?") ..
                ":" .. tostring(knowledge.source))
            else
              missing = missing + 1
              AddUnmapped(unmapped, "Flight paths", node.n or ("Flight path #" .. tostring(nodeID)),
                "The confirmed taxi node is missing map coordinates.")
            end
          end
        elseif knowledge.status == "discovered" then
          discoveredCount = discoveredCount + 1
        else
          unknownCount = unknownCount + 1
          FlightPathLogSample(unknownSamples, tostring(nodeID) .. ":" .. tostring(node.n or "?") ..
            ":f=" .. tostring(node.f or "?") .. ":src=" .. tostring(knowledge.source or "none"))
          if includeUnconfirmed then
            if Number(node.c) and Number(node.x) and Number(node.y) then
              stops[#stops + 1] = {
                kind = "flightPath",
                sourceKind = "flightPath",
                flightPathStatus = "unconfirmed",
                questTitle = node.n or "Flight master",
                objectiveText = "Check whether this flight path is known",
                details = {
                  "This flight master has not yet been classified as discovered or undiscovered.",
                  "Open its taxi map to record availability.",
                },
                points = { {
                  c = node.c, x = node.x, y = node.y, n = node.n, zone = node.z,
                  nodeID = tonumber(nodeID) or nodeID,
                } },
              }
              FlightPathLogSample(taskSamples, tostring(nodeID) .. ":" .. tostring(node.n or "?") ..
                ":unconfirmed")
            else
              missing = missing + 1
              AddUnmapped(unmapped, "Flight paths", node.n or ("Flight master #" .. tostring(nodeID)),
                "The unconfirmed taxi node is missing map coordinates.")
            end
          end
        end
      else
        factionExcluded = factionExcluded + 1
      end
    end
  end

  if queryFailed then warnings[#warnings + 1] = "Some native taxi maps could not be read." end
  if unknownCount > 0 and not includeUnconfirmed then
    if FlightPathScanCount(profile) == 0 and not nativeStatusAvailable then
      warnings[#warnings + 1] = "Flight paths are unknown until you speak to a flight master and open its taxi map."
    else
      warnings[#warnings + 1] = string.format(
        "%d flight paths remain unknown; inspect more flight-master taxi maps to classify them.", unknownCount)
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
    mapwiseNodes = candidateCount, eligible = eligibleCount, factionExcluded = factionExcluded,
    nativeStatus = nativeStatusAvailable, nativeRows = nativeRows,
    nativeUndiscovered = nativeUndiscovered, nativeNotUndiscovered = nativeNotUndiscovered,
    nativeChanged = nativeChanged, queryFailed = queryFailed,
    mapExploredNodes = mapExploredNodes, assumedVisited = assumedVisitedCount,
    taxiMaps = taxiMaps, taxiSnapshots = taxiSnapshots, appliedSnapshots = appliedSnapshots,
    taxiReachable = taxiReachable, taxiInferred = taxiInferred,
    pvpRealm = isPvPRealm == nil and "unknown" or isPvPRealm,
    faction = playerFaction, unknown = unknownCount, discovered = discoveredCount,
    notDiscovered = notDiscoveredCount, tasks = #stops, missingCoordinates = missing,
    unknownSample = table.concat(unknownSamples, ";"),
    taskSample = table.concat(taskSamples, ";"),
    visitedSample = table.concat(visitedSamples, ";"),
    warning = #warnings > 0 and table.concat(warnings, " ") or "none",
  })
  return stops, missing, #warnings > 0 and table.concat(warnings, " ") or nil,
    unmapped, true, statusDetails
end

local function CaptureFlightPathDialog()
  if not db then return false, false, 0 end
  local api = MapWiseAPI
  local planner = type(api) == "table" and api.RoutePlanner
  local data
  if type(planner) == "table" and type(planner.Data) == "function" then
    local ok, result = pcall(planner.Data, planner)
    if ok and type(result) == "table" then data = result end
  end
  local profile = FlightPathProfile()
  local _, _, nativeStatusChanged, _, _, _, mapExploredNodes =
    UpdateFlightPathStatusFromWorldMaps(profile)
  local _, maps, snapshots = CaptureTaxiMapSnapshot(profile, data)
  local appliedStatusChanged = ApplyTaxiMapSnapshots(profile, data)
  local changed = nativeStatusChanged or appliedStatusChanged
  FlightPathLog("taxi-capture", {
    mapWiseData = type(data) == "table" and type(data.nodes) == "table",
    maps = maps, snapshots = snapshots, statusChanged = changed,
    mapExploredNodes = mapExploredNodes,
  })
  return changed, type(data) == "table" and type(data.nodes) == "table", snapshots, mapExploredNodes
end

local function CollectSkillStops(api, progress, sourceDB)
  local questieSources = ToDo.QuestieSources
  if type(questieSources) ~= "table" or type(questieSources.CollectSkillStops) ~= "function" then
    return {}, 0, "QuestieDB trainer search is unavailable.", {}
  end
  return questieSources.CollectSkillStops(api, sourceDB or db,
    type(progress) == "function" and progress or YieldRouteBuild)
end

ToDo.AvailableQuest.CollectStops = function(api, baseStops, progress, requiredMode,
  includeDiagnostics, selectedCategories, profileLabel)
  local profiling = type(profileLabel) == "string" and profileLabel ~= ""
  local function profileClock()
    return debugprofilestop and debugprofilestop() or GetTime() * 1000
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
    levelGap = db.availableQuestLevelGap,
    excludedByLevel = 0,
    locationsChecked = false,
    radius = db.optionalTaskRadius,
    requiredMode = requiredMode == true,
    diagnostics = includeDiagnostics and {} or nil,
    diagnosticsOmitted = 0,
    mode = requiredMode and "Required" or "Optional-distance preview",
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
  local planner = type(api) == "table" and api.RoutePlanner
  if type(planner) ~= "table" or type(planner.World) ~= "function"
    or type(planner.Distance) ~= "function" then
    return {}, stats,
      "MapWise world coordinates are unavailable for nearby quest checks."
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
    if type(planner.Player) == "function" then
      local ok, point = pcall(planner.Player, planner)
      if ok and addAnchor(point, "your current position") then
        playerWarning = nil
      elseif not ok then
        playerWarning = "Could not read the player location for available-quest proximity checks: "
          .. tostring(point)
      else
        playerWarning = "MapWise did not provide a usable player location for available-quest proximity checks."
      end
    else
      playerWarning = "MapWise player location is unavailable for available-quest proximity checks."
    end
  end
  stats.anchorCount = #anchorPoints

  local distanceSquaredFunction = type(planner.DistanceSquared) == "function"
    and planner.DistanceSquared
  local anchorsByMap, anchorGridByMap, noAnchors = {}, {}, {}
  local proximityGridSize = math.max(stats.radius, 1)
  local radiusSquared = stats.radius * stats.radius
  for _, anchor in ipairs(anchorPoints) do
    local point = anchor.point
    local mapAnchors = anchorsByMap[point.c]
    if not mapAnchors then
      mapAnchors = {}
      anchorsByMap[point.c] = mapAnchors
    end
    mapAnchors[#mapAnchors + 1] = anchor
    if not requiredMode then
      local mapGrid = anchorGridByMap[point.c]
      if not mapGrid then
        mapGrid = {}
        anchorGridByMap[point.c] = mapGrid
      end
      local cellX, cellY = math.floor(point.x / proximityGridSize),
        math.floor(point.y / proximityGridSize)
      local column = mapGrid[cellX]
      if not column then
        column = {}
        mapGrid[cellX] = column
      end
      local cell = column[cellY]
      if not cell then
        cell = {}
        column[cellY] = cell
      end
      cell[#cell + 1] = anchor
    end
  end

  local availableModule, zoneDB, questieDB = ToDo.AvailableQuest.QuestieModules()
  -- Use Questie's filtered set so its prerequisite, level, and availability rules stay authoritative.
  local availableIDs = type(availableModule) == "table" and availableModule.__availableQuests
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
    if available == true and Number(questID) and questID > 0
      and not (db and type(db.availableQuestBlacklist) == "table"
        and db.availableQuestBlacklist[math.floor(questID)]) then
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

  local playerFaction = type(UnitFactionGroup) == "function" and UnitFactionGroup("player")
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
      if type(C_Map) == "table" and type(C_Map.GetMapInfo) == "function" then
        local infoOK, info = pcall(C_Map.GetMapInfo, areaID)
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
    local ok, point = pcall(planner.World, planner, mapID, x / 100, y / 100, starterName)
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
      addReason(diagnostic, string.format("%s: MapWise rejected map %s at %.2f,%.2f%s",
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
  local playerLevel = type(UnitLevel) == "function" and UnitLevel("player") or nil
  for index, questID in ipairs(questIDs) do
    local questStartedAt = profiling and profileClock() or nil
    local quest, questMissing = getQuest(questID)
    local questLevel = quest and tonumber(quest.level)
    if quest and stats.levelGap > 0 and Number(playerLevel) and Number(questLevel)
      and questLevel - playerLevel >= stats.levelGap then
      stats.excludedByLevel = stats.excludedByLevel + 1
      quest, questMissing = nil, false
    end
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
        local candidateAnchors = anchorsByMap[candidate.point.c] or noAnchors
        if not requiredMode then
          candidateAnchors = {}
          local mapGrid = anchorGridByMap[candidate.point.c]
          if mapGrid then
            local cellX, cellY = math.floor(candidate.point.x / proximityGridSize),
              math.floor(candidate.point.y / proximityGridSize)
            for offsetX = -1, 1 do
              local column = mapGrid[cellX + offsetX]
              if column then
                for offsetY = -1, 1 do
                  local cell = column[cellY + offsetY]
                  if cell then
                    for _, anchor in ipairs(cell) do
                      candidateAnchors[#candidateAnchors + 1] = anchor
                    end
                  end
                end
              end
            end
          end
        end
        for _, anchor in ipairs(candidateAnchors) do
          if profiling then distanceCheckCount = distanceCheckCount + 1 end
          local ok, distanceSquared
          if distanceSquaredFunction then
            ok, distanceSquared = pcall(distanceSquaredFunction, candidate.point, anchor.point)
          else
            ok, distanceSquared = pcall(planner.Distance, candidate.point, anchor.point)
            if ok and Number(distanceSquared) then
              distanceSquared = distanceSquared * distanceSquared
            end
          end
          if not ok then
            addReason(diagnostic, "MapWise distance calculation failed: " .. tostring(distanceSquared))
          elseif not Number(distanceSquared) or distanceSquared < 0 then
            addReason(diagnostic, "MapWise returned an invalid distance")
          elseif requiredMode or distanceSquared <= radiusSquared then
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
  preview.sources = {}
  for key, value in pairs(db.sources) do preview.sources[key] = value end
  preview.sources.skillUpgrades = true
  for _, source in ipairs(sources) do
    if source.parent == "skillUpgrades" then preview.sources[source.id] = true end
  end
  return preview
end

local function EnumerateSourceTaskCounts(progress)
  local counts, warnings = {}, {}
  local details = {}
  local anchorStops, optionalSourceStops, anchorWarnings = {}, {}, {}
  local api = MapWiseAPI
  local objectiveIDs, turnInIDs, questError, _, _, _, _, pvpUnclassified =
    SelectedQuestIDs(true, false)
  local pvpObjectiveIDs, pvpTurnInIDs, pvpQuestError = SelectedQuestIDs(true, true)
  if objectiveIDs and pvpObjectiveIDs then
    counts.turnIns = #turnInIDs
    local questStops, _, collectError, questUnmapped =
      CollectQuestStops(api, objectiveIDs, turnInIDs, progress)
    if questStops then
      counts.quests = CountStopsOfKind(questStops, "objective")
        + CountUnmappedSource(questUnmapped, "Quest objectives")
      for _, stop in ipairs(questStops) do
        ToDo.SourceModes.AddStop(anchorStops, optionalSourceStops, stop,
          stop.kind == "objective" and "quests" or "turnIns")
      end
    else
      warnings.quests = collectError
      if ToDo.SourceModes.IsEnabled("quests") or ToDo.SourceModes.IsEnabled("turnIns") then
        anchorWarnings[#anchorWarnings + 1] = collectError or "Selected quest tasks could not be used as proximity anchors."
      end
    end
    local pvpStops, _, pvpCollectError, pvpUnmapped =
      CollectQuestStops(api, pvpObjectiveIDs, pvpTurnInIDs, progress)
    if pvpStops then
      counts.pvpQuests = #pvpTurnInIDs + CountStopsOfKind(pvpStops, "objective")
        + CountUnmappedSource(pvpUnmapped, "Quest objectives")
      for _, stop in ipairs(pvpStops) do
        ToDo.SourceModes.AddStop(anchorStops, optionalSourceStops, stop, "pvpQuests")
      end
      details.pvpQuests = {
        objectives = CountStopsOfKind(pvpStops, "objective")
          + CountUnmappedSource(pvpUnmapped, "Quest objectives"),
        turnIns = #pvpTurnInIDs,
      }
    else
      warnings.pvpQuests = pvpCollectError
      if ToDo.SourceModes.IsEnabled("pvpQuests") then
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
    if ToDo.SourceModes.IsEnabled("quests") or ToDo.SourceModes.IsEnabled("turnIns")
      or ToDo.SourceModes.IsEnabled("pvpQuests") then
      anchorWarnings[#anchorWarnings + 1] = questError or pvpQuestError
        or "Selected quest tasks could not be used as proximity anchors."
    end
  end

  local flightStops, _, flightWarning, _, flightDataAvailable, flightStatusDetails =
    CollectFlightPathStops(api, true, true)
  if flightDataAvailable then
    counts.flightPathsUndiscovered = flightStatusDetails.undiscovered
    counts.flightPathsUnconfirmed = flightStatusDetails.unchecked
    counts.flightPaths =
      (ToDo.SourceModes.IsEnabled("flightPathsUndiscovered")
        and counts.flightPathsUndiscovered or 0)
      + (ToDo.SourceModes.IsEnabled("flightPathsUnconfirmed")
        and counts.flightPathsUnconfirmed or 0)
    details.flightPaths = flightStatusDetails
    if FlightPathsEnabled() then
      for _, stop in ipairs(flightStops) do
        local sourceID = FlightPathSourceID(stop)
        if sourceID then
          ToDo.SourceModes.AddStop(anchorStops, optionalSourceStops, stop, sourceID)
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
    local bookPickups, bookTurnIn, bookStats, bookWarning =
      bookSources.CollectStops(api, true, true)
    if type(bookStats) == "table" then
      local pickupCount = #bookPickups
      local turnInCount = bookTurnIn and #(bookTurnIn.bookTasks or {}) or 0
      details.bookPickups = {
        routeable = pickupCount,
        unmapped = bookStats.pickupUnmapped or 0,
      }
      details.bookTurnIns = {
        routeable = turnInCount,
        unmapped = bookStats.turnInUnmapped or 0,
        batched = turnInCount > 0,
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
      if ToDo.SourceModes.IsEnabled("books")
        and (db.sources.bookPickups or db.sources.bookTurnIns) then
        for _, stop in ipairs(bookPickups) do
          ToDo.SourceModes.AddStop(anchorStops, optionalSourceStops, stop, "books")
        end
        if bookTurnIn then
          ToDo.SourceModes.AddStop(anchorStops, optionalSourceStops, bookTurnIn, "books")
        end
        if bookWarning then anchorWarnings[#anchorWarnings + 1] = bookWarning end
      end
      if bookWarning then warnings.books = bookWarning end
    else
      warnings.books = bookWarning or "OneForAll returned invalid book source data."
      if ToDo.SourceModes.IsEnabled("books") then
        anchorWarnings[#anchorWarnings + 1] = warnings.books
      end
    end
  else
    warnings.books = "ToDo Tracker's OneForAll book source is unavailable."
    if ToDo.SourceModes.IsEnabled("books") then
      anchorWarnings[#anchorWarnings + 1] = warnings.books
    end
  end

  if ToDo.SourceModes.IsEnabled("skillUpgrades") then
    local selectedSkillStops, _, selectedSkillWarning = CollectSkillStops(api, progress)
    if selectedSkillStops then
      for _, stop in ipairs(selectedSkillStops) do
        ToDo.SourceModes.AddStop(anchorStops, optionalSourceStops, stop, "skillUpgrades")
      end
    elseif selectedSkillWarning then
      anchorWarnings[#anchorWarnings + 1] = selectedSkillWarning
    end
  end

  local availableStops, availableDetails, availableWarning =
    ToDo.AvailableQuest.CollectStops(api, anchorStops, progress,
      ToDo.SourceModes.IsRequired("availableQuests"),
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
  lines[#lines + 1] = string.format("ToDo level cutoff: +%d | excluded: %d",
    details.levelGap or 0, details.excludedByLevel or 0)
  local categoryCounts = details.categoryCounts or {}
  lines[#lines + 1] = string.format(
    "Starter types (may overlap): NPC %d | mob drops %d | other %d",
    categoryCounts.npc or 0, categoryCounts.mobDrops or 0, categoryCounts.other or 0)
  lines[#lines + 1] = string.format("Anchors: %d | optional radius: %d yd",
    details.anchorCount or 0, details.radius or 0)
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
  local windowOpen = (frame and frame:IsShown()) or (settingsFrame and settingsFrame:IsShown())
    or (diagnosticsWindow and diagnosticsWindow:IsShown())
  if not db or not windowOpen or (frame and frame.buildingRoute)
    or not sourceTaskCountsDirty or sourceTaskCountRefreshRunning then
    return
  end
  sourceTaskCountsDirty = false
  sourceTaskCountRefreshRunning = true
  sourceTaskCountGeneration = sourceTaskCountGeneration + 1
  local generation = sourceTaskCountGeneration
  local worker = coroutine.create(function()
    return EnumerateSourceTaskCounts(function() coroutine.yield() end)
  end)

  local function resume()
    if generation ~= sourceTaskCountGeneration then return end
    local diagnosticsWindow = ToDo.AvailableQuest.diagnosticsWindow
    local windowVisible = (frame and frame:IsShown()) or (settingsFrame and settingsFrame:IsShown())
      or (diagnosticsWindow and diagnosticsWindow:IsShown())
    if not windowVisible then
      sourceTaskCountsDirty = true
      sourceTaskCountRefreshRunning = false
      ToDo.AvailableQuest.diagnosticsRequested = false
      return
    end
    if frame and frame.buildingRoute then
      sourceTaskCountsDirty = true
      sourceTaskCountRefreshRunning = false
      return
    end
    local ok, counts, warnings, details = coroutine.resume(worker)
    if not ok then
      sourceTaskCounts = {}
      sourceTaskCountWarnings = { all = "Could not enumerate task-source counts: " .. tostring(counts) }
      sourceTaskCountDetails = {}
      sourceTaskCountRefreshRunning = false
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
      if ToDo.AvailableQuest.diagnosticsRequested then
        ToDo.AvailableQuest.diagnosticsRequested = false
        ToDo.AvailableQuest.UpdateDiagnosticsWindow()
      end
      RenderOpenWindows()
    elseif C_Timer and type(C_Timer.After) == "function" then
      C_Timer.After(0, resume)
    else
      resume()
    end
  end

  if C_Timer and type(C_Timer.After) == "function" then
    C_Timer.After(0, resume)
  else
    resume()
  end
end

local UNREACHABLE_TRAVEL_TIME = 1000000000
local TWO_OPT_STOP_LIMIT = 160
local TWO_OPT_MAX_PASSES = 6

local function HasWorldPoint(point)
  return type(point) == "table" and Number(point.c) and Number(point.x) and Number(point.y)
end

local function BuildTravelTimeModel(planner)
  local missingFunctions = {}
  for _, name in ipairs({ "Data", "Character", "Movement", "WalkTime", "Distance" }) do
    if type(planner[name]) ~= "function" then
      missingFunctions[#missingFunctions + 1] = name
    end
  end
  if #missingFunctions > 0 then
    return nil, "MapWise RoutePlanner is missing required travel-time functions: "
      .. table.concat(missingFunctions, ", ") .. "."
  end

  local dataOK, data = pcall(planner.Data, planner)
  if not dataOK then
    return nil, "MapWise RoutePlanner:Data() failed: " .. tostring(data)
  elseif type(data) ~= "table" then
    return nil, "MapWise RoutePlanner:Data() did not return a data table."
  elseif type(data.nodes) ~= "table" then
    return nil, "MapWise route data is missing its nodes table."
  end

  local characterOK, character = pcall(planner.Character, planner)
  if not characterOK then
    return nil, "MapWise RoutePlanner:Character() failed: " .. tostring(character)
  elseif type(character) ~= "table" then
    return nil, "MapWise RoutePlanner:Character() did not return character data."
  elseif type(character.known) ~= "table" then
    return nil, "MapWise character data is missing its known-flight-path table."
  end

  local movementOK, movement = pcall(planner.Movement, planner)
  if not movementOK then
    return nil, "MapWise RoutePlanner:Movement() failed: " .. tostring(movement)
  elseif type(movement) ~= "table" then
    return nil, "MapWise RoutePlanner:Movement() did not return movement options."
  end
  local hasMovementSpeed = false
  for _, option in ipairs(movement) do
    if type(option) == "table" and Number(option.speed) and option.speed > 0 then
      hasMovementSpeed = true
      break
    end
  end
  if not hasMovementSpeed then
    return nil, "MapWise returned no usable movement speeds for walking estimates."
  end

  if type(UnitFactionGroup) ~= "function" then
    return nil, "The player faction is unavailable for filtering travel hubs."
  end
  local factionOK, playerFaction = pcall(UnitFactionGroup, "player")
  if not factionOK then
    return nil, "Could not read the player faction: " .. tostring(playerFaction)
  elseif playerFaction ~= "Alliance" and playerFaction ~= "Horde" then
    return nil, "MapWise did not return a valid player faction for travel estimates."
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
  local function AddTransitEdge(from, to, seconds)
    if from and to and Number(seconds) and seconds >= 0 then
      transitEdges[#transitEdges + 1] = { from = from, to = to, seconds = seconds }
    end
  end
  local function IsFactionAllowed(point)
    return type(point.f) ~= "string" or point.f:find(faction, 1, true) ~= nil
  end

  local flightPathProfile = FlightPathProfile()
  for id, point in pairs(data.nodes) do
    local knowledge = flightPathProfile.nodes[tostring(id)]
    if point.z and IsFactionAllowed(point) and character.known[id] == true
      and not (type(knowledge) == "table" and knowledge.status == "notDiscovered") then
      taxiByID[id] = AddHub("taxi:" .. tostring(id), point)
    end
  end

  for fromID, destinations in pairs(data.flights or {}) do
    local from = taxiByID[fromID]
    if from then
      for toID, flight in pairs(destinations) do
        local to = taxiByID[toID]
        if to and type(flight) == "table" and Number(flight.s) then
          AddTransitEdge(from, to, flight.s + 10)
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
          local shipPosition = { x = binding.shipX, y = binding.shipY }
          local recordedDistance = planner.Distance(rawPoint, shipPosition)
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
          AddTransitEdge(stopIndexes[startIndex], to, total)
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
    AddTransitEdge(a, b, seconds)
    AddTransitEdge(b, a, seconds)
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
    local distance = planner.Distance(a, b)
    if Number(distance) and distance >= 0 then
      if distance < 0.01 then
        seconds = 0
      else
        local estimate = planner:WalkTime(distance, movement)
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

  local hubDistances = {}
  for i, from in ipairs(hubs) do
    local row = {}
    hubDistances[i] = row
    row[i] = 0
    for j, to in ipairs(hubs) do
      if i ~= j then row[j] = WalkTimeBetween(from, to) end
    end
  end
  for _, edge in ipairs(transitEdges) do
    local row = hubDistances[edge.from]
    if row and (not row[edge.to] or edge.seconds < row[edge.to]) then
      row[edge.to] = edge.seconds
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
            if not row[to] or estimate < row[to] then row[to] = estimate end
          end
          CheckpointWork()
        end
      end
    end
    if via % 16 == 0 then
      YieldRouteBuild(string.format("Calculating transport connections (%d/%d)...", via, #hubs))
    end
  end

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

  return TravelTime, nil, WalkTimeBetween
end

local function ClosestPoint(stop, current, travelTime)
  local best, bestTime
  for _, point in ipairs(stop.points) do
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

local function ImproveOrder(stops, start, travelTime)
  if #stops < 3 or #stops > TWO_OPT_STOP_LIMIT then return false end
  local improved = false
  for _ = 1, TWO_OPT_MAX_PASSES do
    local reverseDifference, prefixDifference = {}, { [0] = 0 }
    for edge = 1, #stops - 1 do
      local from, to = stops[edge].point, stops[edge + 1].point
      reverseDifference[edge] = travelTime(to, from) - travelTime(from, to)
      prefixDifference[edge] = prefixDifference[edge - 1] + reverseDifference[edge]
    end
    local bestFirst, bestLast, bestSaving
    for first = 1, #stops - 1 do
      local before = first == 1 and start or stops[first - 1].point
      local oldEntry = travelTime(before, stops[first].point)
      for last = first + 1, #stops do
        local after = last < #stops and stops[last + 1].point or nil
        local oldExit = after and travelTime(stops[last].point, after) or 0
        local newEntry = travelTime(before, stops[last].point)
        local newExit = after and travelTime(stops[first].point, after) or 0
        local reversedEdges = prefixDifference[last - 1] - prefixDifference[first - 1]
        local saving = oldEntry + oldExit - newEntry - newExit - reversedEdges
        if saving > 0.001 and (not bestSaving or saving > bestSaving) then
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

local function RefineStopPoints(stops, start, travelTime)
  local changed = false
  for index, stop in ipairs(stops) do
    local before = index == 1 and start or stops[index - 1].point
    local after = index < #stops and stops[index + 1].point or nil
    local bestPoint, bestTime
    for _, point in ipairs(stop.points) do
      local estimate = travelTime(before, point) + (after and travelTime(point, after) or 0)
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
    skipProgress, skipHearthstone)
  if not skipProgress then
    YieldRouteBuild("Building the transport-aware travel-time model...")
  end
  if not HasWorldPoint(current) then
    return nil, false, nil,
      "MapWise did not provide valid world coordinates for the current player position."
  end
  local travelTime, modelError, walkingTime
  if travelTimeOverride ~= nil then
    if type(travelTimeOverride) ~= "function" then
      return nil, false, nil, "The supplied travel-time model is invalid."
    end
    travelTime = travelTimeOverride
    walkingTime = walkingTimeOverride
  else
    travelTime, modelError, walkingTime = BuildTravelTimeModel(planner)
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

  local origin = current
  local remaining, ordered = {}, {}
  for _, stop in ipairs(stops) do remaining[#remaining + 1] = stop end
  while #remaining > 0 do
    local bestIndex, bestPoint, bestTime
    for index, stop in ipairs(remaining) do
      local point, estimate = ClosestPoint(stop, current, travelTime)
      if not bestIndex or estimate < bestTime then
        bestIndex, bestPoint, bestTime = index, point, estimate
      end
    end
    local stop = table.remove(remaining, bestIndex)
    SetStopPoint(stop, bestPoint)
    ordered[#ordered + 1] = stop
    current = bestPoint
  end

  local improved = false
  for _ = 1, 2 do
    improved = ImproveOrder(ordered, origin, travelTime) or improved
    if not RefineStopPoints(ordered, origin, travelTime) then break end
  end
  local lastBookPickup, bookTurnInIndex
  for index, stop in ipairs(ordered) do
    if stop.kind == "bookPickup" then lastBookPickup = index
    elseif stop.kind == "bookTurnIn" then bookTurnInIndex = index end
  end
  if lastBookPickup and bookTurnInIndex then
    local bookTurnIn = table.remove(ordered, bookTurnInIndex)
    if bookTurnInIndex < lastBookPickup then lastBookPickup = lastBookPickup - 1 end
    local bestIndex, bestCost
    -- Preserve the dependency: all planned book pickups must precede the librarian stop.
    for index = lastBookPickup + 1, #ordered + 1 do
      local before = ordered[index - 1]
      local after = ordered[index]
      local cost = travelTime(before.point, bookTurnIn.point)
        + (after and travelTime(bookTurnIn.point, after.point) or 0)
        - (after and travelTime(before.point, after.point) or 0)
      if not bestCost or cost < bestCost then
        bestIndex, bestCost = index, cost
      end
    end
    table.insert(ordered, bestIndex, bookTurnIn)
  end

  local previous = origin
  local routeCost = 0
  for _, stop in ipairs(ordered) do
    local estimatedSeconds = travelTime(previous, stop.point)
    if not Number(estimatedSeconds) or estimatedSeconds >= UNREACHABLE_TRAVEL_TIME then
      local fromName = type(previous.n) == "string" and previous.n
        or string.format("continent %s (%.0f, %.0f)",
          tostring(previous.c), previous.x, previous.y)
      local toName = type(stop.point.n) == "string" and stop.point.n
        or string.format("continent %s (%.0f, %.0f)",
          tostring(stop.point.c), stop.point.x, stop.point.y)
      return nil, false, nil, string.format(
        "The travel-time model found no walking or known-transit connection from %s to %s. Check discovered flight paths and MapWise transport data.",
        fromName, toName)
    end
    routeCost = routeCost + estimatedSeconds
    previous = stop.point
  end

  if skipHearthstone then
    return ordered, improved, travelTime, nil, walkingTime
  end
  local bindPoint = db and db.hearthstoneDestination
  local hearthstoneReady, hearthstoneReason = false, nil
  if not HasWorldPoint(bindPoint) then
    hearthstoneReason = "bind destination not recorded; bind once to save its location"
  elseif type(GetItemCount) ~= "function" then
    hearthstoneReason = "item inventory API is unavailable"
  else
    local countOK, count = pcall(GetItemCount, 6948)
    if not countOK then
      hearthstoneReason = "item inventory lookup failed: " .. tostring(count)
    elseif not Number(count) or count < 1 then
      hearthstoneReason = "Hearthstone is not in the player's bags"
    else
      local cooldownFunction = type(C_Item) == "table" and C_Item.GetItemCooldown
      if type(cooldownFunction) ~= "function" then cooldownFunction = GetItemCooldown end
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
            if type(GetTime) ~= "function" then
              hearthstoneReason = "game time API is unavailable for cooldown checks"
            else
              local timeOK, now = pcall(GetTime)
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
  return ordered, improved, travelTime, nil, walkingTime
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
    if generation ~= routeRefreshGeneration then return false end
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
    local ordered, _, refinedTravelTime, orderingError = OrderStops(
      remaining, startPoint, planner, baselineTravelTime, currentWalkingModel, true, true)
    if generation ~= routeRefreshGeneration or activeStepIndex ~= currentActiveIndex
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
    routeUpdates = routeUpdates + 1
    if orderChanged then
      orderChanges = orderChanges + 1
      if frame then frame:Render() end
    end
    SetStatus(string.format(
      "MapWise refined %d of %d walking edges; route order %s.",
      stats.refinedPairs, stats.candidates,
      orderChanged and "updated" or "unchanged"))
    return true
  end

  local function report(completed, total)
    if generation == routeRefreshGeneration then
      SetStatus(string.format(
        "Route is ready; MapWise is refining walking edges (%d/%d queries)...",
        completed, total))
    end
  end

  local function finish(success, _, stats, failure)
    if generation ~= routeRefreshGeneration then return end
    if not success then
      RouteBuildLog("Experimental MapWise walk refinement",
        "Background worker failed: " .. tostring(failure))
      SetStatus("Route is ready, but background MapWise refinement failed. See the ToDo Tracker log.")
      return
    end

    if stats then
      local outcome = string.format(
        "Finished: %d/%d edge candidates refined; %d new queries, %d cached paths, %d failed queries, %d cached failures; %d incremental route passes (%d order changes).",
        stats.refinedPairs, stats.candidates, stats.queries, stats.cacheHits,
        stats.failedQueries, stats.cachedFailures, routeUpdates, orderChanges)
      if failure then outcome = outcome .. " " .. tostring(failure) end
      if reorderFailures > 0 then
        outcome = outcome .. string.format(
          " %d re-optimizations failed; last error: %s.",
          reorderFailures, tostring(lastReorderError))
      end
      RouteBuildLog("Experimental MapWise walk refinement", outcome)
      if stats.refinedPairs > 0 then
        SetStatus(string.format(
          "MapWise walking refinement complete: %d of %d edges refined; %d route updates (%d order changes).",
          stats.refinedPairs, stats.candidates, routeUpdates, orderChanges))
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
    RouteBuildLog("Experimental MapWise walk refinement",
      "Skipped: " .. tostring(reason))
    return false, reason
  end
  RouteBuildLog("Experimental MapWise walk refinement", string.format(
    "Started in background for %d stops (edge range %d-%d yd, cluster radius %d yd, query cap %d).",
    #stops, settings.minDistance, settings.maxDistance,
    settings.clusterRadius, settings.maxQueries))
  return true
end

local function CancelBackgroundWalkRefinement()
  local refinement = ToDo.WalkRouteRefinement
  if type(refinement) == "table" and type(refinement.CancelBackground) == "function" then
    refinement.CancelBackground()
  end
end

local function DurationText(seconds)
  if not Number(seconds) or seconds < 0 then return end
  local minutes, remaining = math.floor(seconds / 60), math.floor(seconds % 60)
  if minutes > 0 then return string.format("%dm %02ds", minutes, remaining) end
  return string.format("%ds", remaining)
end

local function RouteLegText(leg, index)
  local labels = {
    walk = "Walk",
    flight = "Flight",
    boat = "Boat",
    zeppelin = "Zeppelin",
    tram = "Tram",
    tunnel = "Tunnel",
    lift = "Lift",
    portal = "Portal",
    city_access = "City access",
  }
  local kind = leg.directionOnly and "Direction"
    or leg.direct and "Direct connection"
    or labels[leg.k] or tostring(leg.k or "Travel")
  local destination = leg.b and StepLocation({ point = leg.b }) or "next point"
  local line = string.format("%d. %s to %s", index, kind, destination)
  local duration = DurationText(leg.s)
  if duration then line = line .. " (" .. duration .. ")" end
  if Number(leg.wait) and leg.wait > 0 then
    local wait = DurationText(leg.wait)
    if wait then line = line .. "; wait " .. wait end
  end
  if leg.estimated or leg.directionOnly or leg.direct then line = line .. " (estimated)" end
  return line
end

ToDo.ActiveRouteBreakdown = function(index, step)
  if index ~= activeStepIndex or not db or not db.routeDisplays
    or db.routeDisplays.mapWiseRoute ~= true
    or not routeBreakdown or routeBreakdown.index ~= index
    or routeBreakdown.point ~= step.point then
    return
  end
  local api = MapWiseAPI
  local routeUI = type(api) == "table" and api.RouteUI
  if type(routeUI) ~= "table" or routeUI.goal ~= step.point then return end
  return routeBreakdown
end

ToDo.FlightLegUnavailable = function(itineraryLeg, route)
  if type(itineraryLeg) ~= "table" then return false end
  local rawLegs = type(route) == "table" and route.legs
  if type(rawLegs) ~= "table" or not Number(itineraryLeg.first)
    or not Number(itineraryLeg.last) then return false end
  local profile = FlightPathProfile()
  local stateEnum = type(Enum) == "table" and Enum.FlightPathState
  local unreachableState = type(stateEnum) == "table" and stateEnum.Unreachable or 2
  for index = itineraryLeg.first, itineraryLeg.last do
    local leg = rawLegs[index]
    if type(leg) == "table" and leg.k == "flight"
      and leg.fromTaxi ~= nil and leg.toTaxi ~= nil then
      local destinationKnowledge = profile.nodes[tostring(leg.toTaxi)]
      if type(destinationKnowledge) == "table"
        and destinationKnowledge.status == "notDiscovered" then
        return true
      end
      for _, continentData in pairs(profile.continents) do
        local masters = type(continentData) == "table" and continentData.masters
        local snapshot = type(masters) == "table"
          and (masters[tostring(leg.fromTaxi)] or masters[leg.fromTaxi])
        local states = type(snapshot) == "table" and snapshot.states
        local state = type(states) == "table"
          and (states[tostring(leg.toTaxi)] or states[leg.toTaxi])
        if state == unreachableState then return true end
      end
    end
  end
  return false
end

local function IsAccessible(value)
  local api = MapWiseAPI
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
  local api = MapWiseAPI
  if type(C_Map) ~= "table" or type(C_Map.GetUserWaypoint) ~= "function"
    or type(api) ~= "table" or type(api.VectorXY) ~= "function" then
    return nil, false
  end
  local ok, native = pcall(C_Map.GetUserWaypoint)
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
  if type(C_SuperTrack) ~= "table"
    or type(C_SuperTrack.IsSuperTrackingUserWaypoint) ~= "function"
    or type(C_SuperTrack.IsSuperTrackingQuest) ~= "function"
    or type(C_SuperTrack.GetSuperTrackedQuestID) ~= "function" then
    return nil, "The client cannot safely preserve its current map tracking state."
  end
  local previous, readable = NativeWaypointPosition()
  if not readable then return nil, "The current map waypoint could not be read safely." end
  local userOK, previousUser = pcall(C_SuperTrack.IsSuperTrackingUserWaypoint)
  local questOK, previousQuest = pcall(C_SuperTrack.IsSuperTrackingQuest)
  local questIDOK, previousQuestID = pcall(C_SuperTrack.GetSuperTrackedQuestID)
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
  if state.previous then
    local created, point = pcall(UiMapPoint.CreateFromCoordinates,
      state.previous.map, state.previous.x, state.previous.y, state.previous.z)
    if not created or not point then return false, "Could not recreate the previous map waypoint." end
    local set = pcall(C_Map.SetUserWaypoint, point)
    local restored, readable = NativeWaypointPosition()
    if not set or not readable or not SameWaypoint(restored, state.previous) then
      return false, "Could not restore the previous map waypoint."
    end
  else
    local cleared = pcall(C_Map.ClearUserWaypoint)
    if not cleared then return false, "Could not clear the temporary map waypoint." end
  end

  if state.previousUser then
    local restored = pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, true)
    if not restored then return false, "Could not restore user-waypoint tracking." end
  elseif state.previousQuest then
    local active
    if C_QuestLog and type(C_QuestLog.IsOnQuest) == "function" then
      local checked, result = pcall(C_QuestLog.IsOnQuest, state.previousQuestID)
      if checked then active = result end
    end
    if active ~= false then
      local restored = pcall(C_SuperTrack.SetSuperTrackedQuestID, state.previousQuestID)
      if not restored then return false, "Could not restore quest tracking." end
    end
  else
    local restored = pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, false)
    if not restored then return false, "Could not restore map tracking." end
  end
  return true
end

local function PlaceImmediateWaypoint(point)
  local api = MapWiseAPI
  local worldNavigation = type(api) == "table" and api.RouteWorldNavigation
  if type(worldNavigation) ~= "table" or type(worldNavigation.Project) ~= "function"
    or not C_Map or type(C_Map.SetUserWaypoint) ~= "function"
    or not C_SuperTrack or type(C_SuperTrack.SetSuperTrackedUserWaypoint) ~= "function"
    or not UiMapPoint or type(UiMapPoint.CreateFromCoordinates) ~= "function" then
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
  local pointOK, nativePoint = pcall(UiMapPoint.CreateFromCoordinates,
    projected.map, projected.x, projected.y, projected.z)
  if not pointOK or not nativePoint then
    return nil, "The client could not create an early map pin."
  end
  local setOK, setError = pcall(C_Map.SetUserWaypoint, nativePoint)
  local trackedOK = pcall(C_SuperTrack.SetSuperTrackedUserWaypoint, true)
  local target, targetReadable = NativeWaypointPosition()
  local isTrackedOK, isTracked = pcall(C_SuperTrack.IsSuperTrackingUserWaypoint)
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
  return state
end

local function AdoptImmediateWaypoint(state, route)
  if not state or immediateWaypointHandoff ~= state then return true end
  local api = MapWiseAPI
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
  local trackedOK, tracked = false, nil
  if C_SuperTrack and type(C_SuperTrack.IsSuperTrackingUserWaypoint) == "function" then
    trackedOK, tracked = pcall(C_SuperTrack.IsSuperTrackingUserWaypoint)
  end
  if not readable or not trackedOK then
    return false, "Could not verify the ToDo Tracker waypoint before restoring it."
  end
  if not SameWaypoint(current, state.target) or tracked ~= true then
    immediateWaypointHandoff = nil
    return true, "The map waypoint changed outside ToDo Tracker; it was left unchanged."
  end
  local restored, message = RestoreWaypointState(state)
  if restored then immediateWaypointHandoff = nil end
  return restored, message
end

local function TomTomMapPoint(point)
  if type(point) ~= "table" then return end
  local map, x, y = tonumber(point and point.zone), point and point.mx, point and point.my
  if map and Number(x) and Number(y) and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
    return map, x, y
  end
  local api = MapWiseAPI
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
  return true
end

local function SetMapWiseNativeWaypoint(route, enabled)
  local api = MapWiseAPI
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
  return true, restoreMessage
end

local function ScheduleMapWiseNativeWaypoint(generation, index, point, route, attempt)
  local function apply()
    if generation ~= routeBreakdownGeneration or not frame or activeStepIndex ~= index
      or not mapwiseRouteOwned or mapwiseRouteGoal ~= point then return end
    local api = MapWiseAPI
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
    if C_Timer and type(C_Timer.After) == "function" then
      C_Timer.After(0.1, function()
        ScheduleMapWiseNativeWaypoint(generation, index, point, route, attempt + 1)
      end)
    end
  end
  apply()
end

local function StartRouteBreakdown(index, point)
  routeBreakdownGeneration = routeBreakdownGeneration + 1
  local generation = routeBreakdownGeneration
  routeBreakdown = { index = index, point = point, pending = true }
  if frame then frame:Render() end

  local function poll(attempt)
    if generation ~= routeBreakdownGeneration or not frame or activeStepIndex ~= index then return end
    local api = MapWiseAPI
    local routeUI = type(api) == "table" and api.RouteUI
    if type(routeUI) ~= "table" or routeUI.goal ~= point then return end

    if type(routeUI.activeRoute) == "table" and type(routeUI.Itinerary) == "function" then
      local calculatedRoute = routeUI.activeRoute
      local legs = routeUI:Itinerary(calculatedRoute)
      if type(legs) == "table" then
        routeBreakdown = {
          index = index, point = point, legs = legs,
          seconds = Number(calculatedRoute.seconds) and calculatedRoute.seconds or nil,
          route = calculatedRoute,
        }
        frame:Render()
        if mapwiseRouteOwned and mapwiseRouteGoal == point then
          mapwiseRouteActiveRoute = calculatedRoute
          ScheduleMapWiseNativeWaypoint(generation, index, point, calculatedRoute, 0)
        end
        return
      end
    end

    if routeUI.loading == false then
      local planner = type(api) == "table" and api.RoutePlanner
      local selected = type(planner) == "table" and planner.routes
        and planner.routes[routeUI.selectedIndex or 4]
      routeBreakdown = {
        index = index, point = point,
        error = selected and selected.error or routeUI.fullStatus or "MapWise could not calculate this leg.",
      }
      frame:Render()
      return
    end

    if attempt >= 120 then
      routeBreakdown = {
        index = index, point = point,
        error = "MapWise is still calculating this leg. Its breakdown will appear after calculation finishes.",
      }
      frame:Render()
      return
    end
    if C_Timer and type(C_Timer.After) == "function" then
      C_Timer.After(0.5, function() poll(attempt + 1) end)
    end
  end

  if C_Timer and type(C_Timer.After) == "function" then
    C_Timer.After(0.25, function() poll(1) end)
  else
    routeBreakdown = {
      index = index, point = point,
      error = "MapWise route details are unavailable on this client.",
    }
    if frame then frame:Render() end
  end
end

local function SameWorldPoint(a, b)
  return type(a) == "table" and type(b) == "table"
    and Number(a.c) and Number(b.c) and a.c == b.c
    and Number(a.x) and Number(b.x) and math.abs(a.x - b.x) < 0.001
    and Number(a.y) and Number(b.y) and math.abs(a.y - b.y) < 0.001
end

local function ForgetOwnedMapWiseRoute()
  mapwiseRouteOwned = false
  mapwiseRouteGoal = nil
  mapwiseRouteActiveRoute = nil
end

local function StopOwnedMapWiseRoute()
  if not mapwiseRouteOwned then return true end
  local api = MapWiseAPI
  local routeUI = type(api) == "table" and api.RouteUI
  if type(routeUI) ~= "table" or routeUI.goal ~= mapwiseRouteGoal then
    ForgetOwnedMapWiseRoute()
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
  return true, table.concat(warnings, " ")
end

local function ClearToDoRouteDisplays()
  routeBreakdownGeneration = routeBreakdownGeneration + 1
  routeBreakdown = nil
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
  routeBreakdownGeneration = routeBreakdownGeneration + 1
  routeBreakdown = nil
  local _, displayWarning = ClearToDoRouteDisplays()
  if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
  SetStatus(message)
end

local function RouteToStep(index, navigationPoint, navigationTitle)
  if not Number(index) or index < 1 or index > #routeSteps or index ~= math.floor(index) then
    return false, "The selected task is no longer in the route."
  end
  local step = routeSteps[index]
  if not step then return false, "The selected task is no longer in the route." end
  local targetPoint = navigationPoint or step.point
  if not HasWorldPoint(targetPoint) then
    return false, "The selected navigation point has no valid MapWise world coordinates."
  end
  activeStepIndex = index
  local api = MapWiseAPI
  local routeUI = type(api) == "table" and api.RouteUI
  routeBreakdownGeneration = routeBreakdownGeneration + 1
  routeBreakdown = nil
  local useMapWise = db and db.routeDisplays and db.routeDisplays.mapWiseRoute == true
  local sameMapWiseRoute = useMapWise and type(routeUI) == "table"
    and SameWorldPoint(routeUI.goal, targetPoint) and (routeUI.activeRoute or routeUI.loading)
  local stopMessage
  if mapwiseRouteOwned and (not useMapWise or not sameMapWiseRoute) then
    local _, warning = StopOwnedMapWiseRoute()
    stopMessage = warning
  end
  if sameMapWiseRoute then
    targetPoint = routeUI.goal
    if not navigationPoint then step.point = routeUI.goal end
  end

  local nativeEnabled = db and db.routeDisplays and db.routeDisplays.blizzardWaypoint == true
  local tomTomEnabled = db and db.routeDisplays and db.routeDisplays.tomTomArrow == true
  local nativeMessage
  local ownedRoute
  if mapwiseRouteOwned and type(routeUI) == "table" and routeUI.goal == mapwiseRouteGoal
    and type(routeUI.activeRoute) == "table" then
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
      if mapwiseRouteOwned and type(routeUI.activeRoute) == "table" then
        mapwiseRouteActiveRoute = routeUI.activeRoute
      end
      StartRouteBreakdown(index, targetPoint)
      mapWiseMessage = "Keeping the existing MapWise route."
    else
      local modernUI = type(api) == "table" and api.ModernUI
      if type(modernUI) == "table" and type(modernUI.Activate) == "function" then
        modernUI:Activate("route")
      end
      if routeUI:RouteTo(targetPoint, true) then
        mapwiseRouteOwned = true
        mapwiseRouteGoal = routeUI.goal
        mapwiseRouteActiveRoute = nil
        StartRouteBreakdown(index, targetPoint)
        mapWiseMessage = string.format("MapWise is routing to step %d.", index)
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
  return true, table.concat(messages, " ")
end

local function ToggleRouteDisplay(id, enabled)
  if not db then return end
  db.routeDisplays[id] = enabled == true
  if #routeSteps == 0 then
    SetStatus("Route display preference saved. Build a route to apply it.")
    RenderOpenWindows()
    return
  end
  local _, message = RouteToStep(activeStepIndex or 1)
  SetStatus("Route display updated. " .. tostring(message))
  RenderOpenWindows()
end

local BuildRoute

local function BuildRouteNow(forceRebuild)
  local previousRouteSteps = routeSteps
  routeRefreshGeneration = routeRefreshGeneration + 1
  autoRouteEnabled = HasRouteSources()
  unmappedGroups = {}
  if frame then frame:Render() end
  if not HasRouteSources() then
    SetNoRouteStatus("Enable a task source before building a route.")
    return "cleared-no-sources"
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
      and not (ToDo.SourceModes.IsEnabled("availableQuests")
        and ToDo.SourceModes.HasAvailableQuestCategories())
      and not (ToDo.SourceModes.IsEnabled("books")
        and (db.sources.bookPickups or db.sources.bookTurnIns)) then
      SetNoRouteStatus("MapWise could not identify quest IDs. Expand collapsed quest-log sections and try again.")
      return "failed"
    end
    if questObjectiveCount == 0 and questTurnInCount == 0
      and (excluded > 0 or excludedDungeons > 0) and not SkillSourcesEnabled()
      and not FlightPathsEnabled()
      and not (ToDo.SourceModes.IsEnabled("availableQuests")
        and ToDo.SourceModes.HasAvailableQuestCategories())
      and not (ToDo.SourceModes.IsEnabled("books")
        and (db.sources.bookPickups or db.sources.bookTurnIns)) then
      SetNoRouteStatus("No eligible quests. "
        .. QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown, pvpUnclassified))
      return "cleared"
    end
  end

  local api = MapWiseAPI
  local planner = type(api) == "table" and api.RoutePlanner
  if type(planner) ~= "table" or type(planner.Distance) ~= "function"
    or type(planner.Player) ~= "function" then
    SetNoRouteStatus("MapWise route planning is unavailable.")
    return "failed"
  end

  local unmappedRows = {}
  local stops, optionalStops = {}, {}
  local sourceStartedAt
  sourceStartedAt = nil
  if ToDo.SourceModes.IsEnabled("quests") or ToDo.SourceModes.IsEnabled("turnIns") then
    sourceStartedAt = RouteSourceStart("Quest objectives and turn-ins")
  end
  local questStops, missing, reason, questUnmapped = CollectQuestStops(api, objectiveIDs, turnInIDs)
  if sourceStartedAt then
    RouteSourceFinish("Quest objectives and turn-ins", sourceStartedAt,
      questStops and string.format("%d stops", #questStops) or "failed")
  end
  if not questStops then
    SetNoRouteStatus(reason)
    return "failed"
  end
  for _, row in ipairs(questUnmapped or {}) do unmappedRows[#unmappedRows + 1] = row end
  for _, stop in ipairs(questStops) do
    ToDo.SourceModes.AddStop(stops, optionalStops, stop,
      stop.kind == "objective" and "quests" or "turnIns")
  end
  sourceStartedAt = nil
  if ToDo.SourceModes.IsEnabled("pvpQuests") then
    sourceStartedAt = RouteSourceStart("PvP quests")
  end
  local pvpStops, pvpMissing, pvpReason, pvpUnmapped =
    CollectQuestStops(api, pvpObjectiveIDs, pvpTurnInIDs)
  if sourceStartedAt then
    RouteSourceFinish("PvP quests", sourceStartedAt,
      pvpStops and string.format("%d stops", #pvpStops) or "failed")
  end
  if not pvpStops then
    SetNoRouteStatus(pvpReason)
    return "failed"
  end
  for _, stop in ipairs(pvpStops) do
    ToDo.SourceModes.AddStop(stops, optionalStops, stop, "pvpQuests")
  end
  missing = missing + pvpMissing
  for _, row in ipairs(pvpUnmapped or {}) do unmappedRows[#unmappedRows + 1] = row end
  sourceStartedAt = nil
  if FlightPathsEnabled() then
    sourceStartedAt = RouteSourceStart("Flight paths")
  end
  local flightStops, flightMissing, flightWarning, flightUnmapped = CollectFlightPathStops(api)
  if sourceStartedAt then
    RouteSourceFinish("Flight paths", sourceStartedAt,
      string.format("%d stops", #(flightStops or {})))
  end
  for _, stop in ipairs(flightStops) do
    local sourceID = FlightPathSourceID(stop)
    if sourceID then ToDo.SourceModes.AddStop(stops, optionalStops, stop, sourceID) end
  end
  missing = missing + flightMissing
  for _, row in ipairs(flightUnmapped or {}) do unmappedRows[#unmappedRows + 1] = row end
  if flightWarning then
    AddUnmapped(unmappedRows, "Flight paths", "Flight-path source", flightWarning)
  end
  sourceStartedAt = nil
  if SkillSourcesEnabled() then
    sourceStartedAt = RouteSourceStart("Skill upgrades")
  end
  local skillStops, skillMissing, skillWarning, skillUnmapped = CollectSkillStops(api)
  if sourceStartedAt then
    RouteSourceFinish("Skill upgrades", sourceStartedAt,
      string.format("%d stops", #(skillStops or {})))
  end
  for _, stop in ipairs(skillStops) do
    ToDo.SourceModes.AddStop(stops, optionalStops, stop, "skillUpgrades")
  end
  missing = missing + skillMissing
  for _, row in ipairs(skillUnmapped or {}) do unmappedRows[#unmappedRows + 1] = row end
  if skillWarning and #(skillUnmapped or {}) == 0 then
    AddUnmapped(unmappedRows, "Skill tasks", "Skill source", skillWarning)
  end
  local bookTurnIn, bookWarning
  if ToDo.SourceModes.IsEnabled("books")
    and (db.sources.bookPickups or db.sources.bookTurnIns) then
    local bookSources = ToDo.BookSources
    if type(bookSources) == "table" and type(bookSources.CollectStops) == "function" then
      sourceStartedAt = RouteSourceStart("Books")
      local bookPickups, turnIn, _, warning, bookUnmapped = bookSources.CollectStops(api,
        db.sources.bookPickups == true, db.sources.bookTurnIns == true)
      RouteSourceFinish("Books", sourceStartedAt,
        string.format("%d pickup stops, %d turn-in tasks", #(bookPickups or {}),
          turnIn and #(turnIn.bookTasks or {}) or 0))
      bookTurnIn, bookWarning = turnIn, warning
      for _, row in ipairs(bookUnmapped or {}) do
        AddUnmapped(unmappedRows, row.source or "Books",
          row.title or "Library book", row.reason or "The book task could not be mapped.")
      end
      if db.sources.bookPickups then
        for _, stop in ipairs(bookPickups or {}) do
          ToDo.SourceModes.AddStop(stops, optionalStops, stop, "books")
        end
      end
      if bookTurnIn then
        ToDo.SourceModes.AddStop(stops, optionalStops, bookTurnIn, "books")
      end
    else
      bookWarning = "ToDo Tracker's OneForAll book source is unavailable."
      AddUnmapped(unmappedRows, "Books", "Book source", bookWarning)
    end
  end
  local availableQuestWarning
  if ToDo.SourceModes.IsEnabled("availableQuests")
    and ToDo.SourceModes.HasAvailableQuestCategories() then
    sourceStartedAt = RouteSourceStart("Available quests")
    local availableStops, _, warning = ToDo.AvailableQuest.CollectStops(api, stops, nil,
      ToDo.SourceModes.IsRequired("availableQuests"),
      false, ToDo.AvailableQuest.SelectedCategories(), "Available quests")
    RouteSourceFinish("Available quests", sourceStartedAt,
      string.format("%d stops", #(availableStops or {})))
    for _, stop in ipairs(availableStops) do
      ToDo.SourceModes.AddStop(stops, optionalStops, stop, "availableQuests")
    end
    availableQuestWarning = warning
    if warning then
      AddUnmapped(unmappedRows, "Available quests", "Available quest source", warning)
    end
  end
  local optionalStopsWarning
  if #optionalStops > 0 then
    sourceStartedAt = RouteSourceStart("Optional task filtering")
    local nearbyOptionalStops, _, warning =
      ToDo.SourceModes.FilterOptional(optionalStops, stops, api)
    RouteSourceFinish("Optional task filtering", sourceStartedAt,
      string.format("%d of %d stops retained", #nearbyOptionalStops, #optionalStops))
    for _, stop in ipairs(nearbyOptionalStops) do stops[#stops + 1] = stop end
    optionalStopsWarning = warning
  end
  if bookTurnIn then
    local turnInIndex
    for index, stop in ipairs(stops) do
      if stop == bookTurnIn then turnInIndex = index; break end
    end
    if not turnInIndex then
      for _, stop in ipairs(stops) do
        if stop.kind == "bookPickup" then
          stops[#stops + 1] = bookTurnIn
          turnInIndex = #stops
          break
        end
      end
    end
    if turnInIndex then
      local bookSources = ToDo.BookSources
      local finalized = type(bookSources) == "table"
        and type(bookSources.FinalizeTurnIn) == "function"
        and bookSources.FinalizeTurnIn(bookTurnIn, stops)
      if not finalized then table.remove(stops, turnInIndex) end
    end
  end
  for index = #unmappedRows + 1, missing do
    AddUnmapped(unmappedRows, "Other tasks", "Unmapped source task",
      "The source returned no more specific task name or mapping reason.")
  end
  unmappedGroups = GroupUnmappedRows(unmappedRows)
  local unmappedCount = CountUnmappedRows(unmappedGroups)
  local previousBookOrderInvalid = false
  local sawPreviousBookTurnIn = false
  for _, step in ipairs(previousRouteSteps) do
    if step.kind == "bookTurnIn" then
      sawPreviousBookTurnIn = true
    elseif step.kind == "bookPickup" and sawPreviousBookTurnIn then
      previousBookOrderInvalid = true
      break
    end
  end
  if not forceRebuild and not previousBookOrderInvalid
    and #previousRouteSteps > 0 and #stops == #previousRouteSteps then
    local function routeItemKey(stop)
      local fields = {
        tostring(stop.kind or ""),
        tostring(stop.sourceKind or ""),
        tostring(stop.questID or ""),
        tostring(stop.questID and "" or stop.questTitle or ""),
        tostring(stop.objectiveText or ""),
        tostring(stop.mobTargetName or ""),
        tostring(stop.targetName or ""),
        tostring(stop.flightPathStatus or ""),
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

    local previousKeys, candidateKeys, candidatesByKey = {}, {}, {}
    for _, step in ipairs(previousRouteSteps) do
      previousKeys[#previousKeys + 1] = routeItemKey(step)
    end
    for _, stop in ipairs(stops) do
      local key = routeItemKey(stop)
      candidateKeys[#candidateKeys + 1] = key
      local matches = candidatesByKey[key]
      if not matches then
        matches = {}
        candidatesByKey[key] = matches
      end
      matches[#matches + 1] = stop
    end
    table.sort(previousKeys)
    table.sort(candidateKeys)
    local unchanged = true
    for index, key in ipairs(previousKeys) do
      if key ~= candidateKeys[index] then
        unchanged = false
        break
      end
    end
    if unchanged then
      local refreshedSteps = {}
      for _, previousStep in ipairs(previousRouteSteps) do
        local matches = candidatesByKey[routeItemKey(previousStep)]
        local refreshedStep = matches and table.remove(matches, 1)
        if refreshedStep then
          refreshedStep.point = previousStep.point
          refreshedSteps[#refreshedSteps + 1] = refreshedStep
        end
      end
      routeSteps = refreshedSteps
      if frame then frame:Render() end
      SetStatus("Route items are unchanged. Keeping the current route.")
      return "unchanged"
    end
  end
  routeSteps = {}
  activeStepIndex = nil
  routeTravelTime = nil
  routeBreakdownGeneration = routeBreakdownGeneration + 1
  routeBreakdown = nil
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
      message = "No selected required tasks or in-range optional tasks were found."
    end
    local filterSummary = QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown, pvpUnclassified)
    if filterSummary ~= "" then message = message .. " " .. filterSummary end
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    SetStatus(message)
    return "cleared"
  end

  local playerPositionOK, playerPoint = pcall(planner.Player, planner)
  if not playerPositionOK then
    SetNoRouteStatus("Route ordering requires MapWise player coordinates, but Player() failed: "
      .. tostring(playerPoint))
    return "failed"
  elseif not HasWorldPoint(playerPoint) then
    SetNoRouteStatus("Route ordering requires valid MapWise world coordinates for the current player position.")
    return "failed"
  end
  YieldRouteBuild(string.format("Optimizing order for %d route stops...", #stops))
  local usedTwoOpt, orderingError, routeWalkingTime
  routeSteps, usedTwoOpt, routeTravelTime, orderingError, routeWalkingTime =
    OrderStops(stops, playerPoint, planner)
  if not routeSteps then
    SetNoRouteStatus("Route ordering failed: " .. tostring(orderingError))
    return "failed"
  end
  local refinementSettings = db and db.experimentalWalkRefinement
  frame:Render()
  YieldRouteBuild("Activating route displays for the first task...")
  local started, message = RouteToStep(1)
  local objectiveCount, turnInCount, flightCount, availableQuestCount, skillCount = 0, 0, 0, 0, 0
  local bookPickupCount, bookTurnInCount = 0, 0
  for _, step in ipairs(routeSteps) do
    if step.kind == "turnin" then turnInCount = turnInCount + 1
    elseif step.kind == "objective" then objectiveCount = objectiveCount + 1
    elseif step.kind == "flightPath" then flightCount = flightCount + 1
    elseif step.kind == "availableQuest" then availableQuestCount = availableQuestCount + 1
    elseif step.kind == "bookPickup" then bookPickupCount = bookPickupCount + 1
    elseif step.kind == "bookTurnIn" then bookTurnInCount = bookTurnInCount + #(step.bookTasks or {})
    else skillCount = skillCount + 1 end
  end
  if not started then message = message .. " The ordered objective list is still available below." end
  if started then
    local ordering = usedTwoOpt and "2-opt improved the estimated travel-time order."
      or #routeSteps > TWO_OPT_STOP_LIMIT and "Large list; using greedy travel-time order without 2-opt."
      or "Using greedy travel-time order."
    message = string.format("Built %d steps (%d objectives, %d turn-ins, %d flight paths, %d available quests, %d book pickups, %d book turn-ins, %d skill tasks). %s %s Use Nav to route to a task.",
      #routeSteps, objectiveCount, turnInCount, flightCount, availableQuestCount,
      bookPickupCount, bookTurnInCount, skillCount, ordering, message)
  end
  if partial then
    message = message .. " Some quests may be omitted; expand collapsed quest-log sections."
  end
  if unmappedCount > 0 then
    message = message .. string.format(" %d tasks could not be mapped. Expand Unmapped Tasks for details.", unmappedCount)
  end
  local filterSummary = QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown, pvpUnclassified)
  if filterSummary ~= "" then message = message .. " " .. filterSummary end
  if skillWarning then message = message .. " " .. skillWarning end
  if bookWarning then message = message .. " " .. bookWarning end
  if flightWarning then message = message .. " " .. flightWarning end
  if availableQuestWarning then message = message .. " " .. availableQuestWarning end
  if optionalStopsWarning then message = message .. " " .. optionalStopsWarning end
  if refinementSettings and refinementSettings.enabled == true then
    local started, refinementError = StartBackgroundWalkRefinement(
      routeSteps, playerPoint, planner, routeTravelTime, routeWalkingTime,
      refinementSettings, routeRefreshGeneration)
    if started then
      message = message .. " Experimental MapWise walking refinement is running in the background."
    else
      message = message .. " Experimental MapWise walking refinement was skipped: "
        .. tostring(refinementError)
    end
  end
  SetStatus(message)
  return "rebuilt"
end

BuildRoute = function(fromRefresh, forceRebuild, trigger)
  if forceRebuild == nil then forceRebuild = fromRefresh ~= true end
  trigger = type(trigger) == "string" and trigger ~= "" and trigger
    or fromRefresh == true and "Automatic refresh" or "Manual build"
  CancelBackgroundWalkRefinement()
  if frame.buildingRoute then
    if fromRefresh then
      frame.routeRefreshPending = true
      if forceRebuild then frame.routeRefreshPendingForce = true end
      frame.routeRefreshPendingTrigger = trigger
    end
    return
  end

  if type(InCombatLockdown) == "function" and InCombatLockdown() then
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

  InvalidateSourceTaskCounts()
  frame.buildingRoute = true
  if settingsFrame and settingsFrame.routeButton then
    settingsFrame.routeButton:Disable()
    settingsFrame.routeButton:SetText("Building...")
  end
  RenderOpenWindows()
  SetStatus("Reading quest log and preparing route...")

  local worker = coroutine.create(function() return BuildRouteNow(forceRebuild == true) end)
  local function finish(success, result)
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
      unmappedGroups = {}
      local _, displayWarning = ClearToDoRouteDisplays()
      local errorText = tostring(result)
      local failureStatus = "Route build failed: " .. errorText
      if displayWarning and displayWarning ~= "" then
        failureStatus = failureStatus .. " " .. displayWarning
      end
      SetStatus(failureStatus)
      local message = errorText
      if type(debug) == "table" and type(debug.traceback) == "function" then
        message = debug.traceback(worker, message)
      end
      if type(geterrorhandler) == "function" then
        geterrorhandler()(message)
      elseif DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("ToDo Tracker: " .. message)
      end
      RouteBuildLog(trigger, "Route not rebuilt (build error)")
    elseif result == "unchanged" then
      RouteBuildLog(trigger, "Route unchanged (same tasks)")
    elseif result == "cleared-no-sources" then
      RouteBuildLog(trigger, "Route cleared (no task sources enabled)")
    elseif result == "cleared" then
      RouteBuildLog(trigger, "Route cleared (no eligible tasks)")
    elseif result == "failed" then
      RouteBuildLog(trigger, "Route not rebuilt (route data unavailable)")
    else
      RouteBuildLog(trigger, "Route rebuilt")
    end
    RenderOpenWindows()

    local refreshPending = frame.routeRefreshPending
    local refreshPendingForce = frame.routeRefreshPendingForce == true
    local refreshPendingTrigger = frame.routeRefreshPendingTrigger
    frame.routeRefreshPending = nil
    frame.routeRefreshPendingForce = nil
    frame.routeRefreshPendingTrigger = nil
    if refreshPending and autoRouteEnabled and db and HasRouteSources() then
      local refresh = function()
        if autoRouteEnabled and db and HasRouteSources() then
          BuildRoute(true, refreshPendingForce, refreshPendingTrigger)
        end
      end
      if C_Timer and type(C_Timer.After) == "function" then
        C_Timer.After(ROUTE_REFRESH_DEBOUNCE, refresh)
      else
        refresh()
      end
    elseif refreshPending then
      RouteBuildLog(refreshPendingTrigger or "Automatic refresh",
        "Route not rebuilt (automatic updates are off)")
    end
  end

  local function resume()
    if type(InCombatLockdown) == "function" and InCombatLockdown() then
      frame.routeBuildPausedForCombat = true
      SetStatus("Route rebuild paused until combat ends.")
      return
    end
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
    elseif C_Timer and type(C_Timer.After) == "function" then
      C_Timer.After(0, resume)
    else
      resume()
    end
  end

  frame.routeBuildResume = resume
  if C_Timer and type(C_Timer.After) == "function" then
    C_Timer.After(0, resume)
  else
    resume()
  end
end

local function ScheduleRouteRefresh(forceRebuild, trigger)
  trigger = type(trigger) == "string" and trigger or "Automatic refresh"
  CancelBackgroundWalkRefinement()
  routeRefreshGeneration = routeRefreshGeneration + 1
  local generation = routeRefreshGeneration
  local function refresh()
    if generation ~= routeRefreshGeneration then
      RouteBuildLog(trigger, "Route not rebuilt (superseded by a later event)")
      return
    end
    if autoRouteEnabled and db and HasRouteSources() then
      BuildRoute(true, forceRebuild, trigger)
    else
      RouteBuildLog(trigger, "Route not rebuilt (automatic updates are off)")
    end
  end
  if C_Timer and type(C_Timer.After) == "function" then
    C_Timer.After(ROUTE_REFRESH_DEBOUNCE, refresh)
  else
    refresh()
  end
end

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
  if autoRouteEnabled and HasQuestSources() then
    SetStatus("Quest fallback changed. Updating the route...")
    ScheduleRouteRefresh(false, "Quest objective fallback changed")
  else
    SetStatus("Quest fallback changed. Build the route again to apply it.")
  end
end

local function ApplyQuestLevelGap(edit, settingKey)
  settingKey = settingKey or "questLevelGap"
  local defaultValue = settingKey == "availableQuestLevelGap"
    and DEFAULT_AVAILABLE_QUEST_LEVEL_GAP or DEFAULT_QUEST_LEVEL_GAP
  local parsed = tonumber(edit:GetText())
  local current = db[settingKey]
  local value = Number(parsed) and NormalizeQuestLevelGap(parsed, defaultValue) or current
  local changed = value ~= current
  db[settingKey] = value
  edit:SetText(tostring(value))
  edit:ClearFocus()
  if changed then InvalidateSourceTaskCounts() end
  UpdateHeader()
  if changed then RenderOpenWindows() end
  local affectedSourceEnabled
  if settingKey == "availableQuestLevelGap" then
    affectedSourceEnabled = ToDo.SourceModes.IsEnabled("availableQuests")
      and ToDo.SourceModes.HasAvailableQuestCategories()
  else
    affectedSourceEnabled = HasQuestSources()
  end
  if changed and autoRouteEnabled and affectedSourceEnabled then
    SetStatus("Level filter changed. Updating the route...")
    ScheduleRouteRefresh(false, "Quest level filter changed")
  end
end

ToDo.AvailableQuest.ApplyRadius = function(edit)
  local parsed = tonumber(edit:GetText())
  local value = Number(parsed) and ToDo.AvailableQuest.NormalizeRadius(parsed) or db.optionalTaskRadius
  local changed = value ~= db.optionalTaskRadius
  db.optionalTaskRadius = value
  edit:SetText(tostring(value))
  edit:ClearFocus()
  if changed then
    InvalidateSourceTaskCounts()
    UpdateHeader()
    RenderOpenWindows()
    if autoRouteEnabled and ToDo.SourceModes.HasOptional() then
      SetStatus("Optional-task radius changed. Updating the route...")
      ScheduleRouteRefresh(false, "Optional-task radius changed")
    elseif autoRouteEnabled then
      SetStatus("Optional-task radius saved. Build a route with optional sources to apply it.")
    end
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
  if autoRouteEnabled and HasRouteSources() then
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

local function ToggleSource(source)
  if frame and frame.buildingRoute then return end
  if source.group then return end
  if source.id == "includeDungeons" then
    db.includeDungeons = not db.includeDungeons
    InvalidateSourceTaskCounts()
    UpdateHeader()
    if autoRouteEnabled and HasQuestSources() then
      SetStatus("Dungeon filter changed. Updating the route...")
      ScheduleRouteRefresh(false, "Dungeon filter changed")
    elseif HasQuestSources() then
      SetStatus("Dungeon filter changed. Build the route again to apply it.")
    else
      SetStatus("Dungeon filter changed; it only affects quest tasks.")
    end
    RenderOpenWindows()
    return
  end
  if source.parent and not SourceGroupEnabled(source.parent) then return end
  if source.master or not source.parent then
    db.sources[source.id] = ToDo.SourceModes.Next(source.id)
  else
    db.sources[source.id] = not db.sources[source.id]
  end
  InvalidateSourceTaskCounts()
  if source.id == "skillUpgrades" and ToDo.SourceModes.IsEnabled("skillUpgrades") then
    local selected = false
    for _, child in ipairs(sources) do
      if child.parent == "skillUpgrades" and db.sources[child.id] then selected = true end
    end
    if not selected then
      for _, child in ipairs(sources) do
        if child.parent == "skillUpgrades" then db.sources[child.id] = true end
      end
    end
  end
  if source.id == "availableQuests" and ToDo.SourceModes.IsEnabled("availableQuests")
    and not ToDo.SourceModes.HasAvailableQuestCategories() then
    db.sources.availableQuestNPC = true
    db.sources.availableQuestMobDrops = true
    db.sources.availableQuestOther = true
  end
  if source.id == "books" and ToDo.SourceModes.IsEnabled("books")
    and not db.sources.bookPickups and not db.sources.bookTurnIns then
    db.sources.bookPickups = true
    db.sources.bookTurnIns = true
  end
  routeSteps = {}
  activeStepIndex = nil
  routeTravelTime = nil
  routeBreakdownGeneration = routeBreakdownGeneration + 1
  routeBreakdown = nil
  unmappedGroups = {}
  autoRouteEnabled = false
  routeRefreshGeneration = routeRefreshGeneration + 1
  RenderOpenWindows()
  SetStatus("Sources changed. Build the route again to refresh its steps.")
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
  row.modeLabel = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.modeLabel:SetJustifyH("RIGHT")
  row:SetScript("OnClick", function() ToggleSource(source) end)
  row:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(SourceTitle(source), 1, 1, 1)
    GameTooltip:AddLine(source.detail, 0.75, 0.8, 0.82, true)
    if not source.group
      and (source.master or not source.parent and source.id ~= "includeDungeons") then
      GameTooltip:AddLine("Click to cycle: Off → Required → Optional.", ACCENT[1], ACCENT[2], ACCENT[3], true)
      GameTooltip:AddLine("Optional tasks are included within the shared distance of your position or any required task. Optional tasks do not expand the range.",
        0.75, 0.8, 0.82, true)
    end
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
        if source.id == "bookTurnIns" and countDetail.batched then
          GameTooltip:AddLine("Each book remains a separate turn-in task, grouped into one librarian stop after the planned pickups.",
            0.75, 0.8, 0.82, true)
        end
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
        GameTooltip:AddLine(string.format(
          "ToDo cutoff: +%d levels; excluded %d candidates (0 disables).",
          availableDetail.levelGap or db.availableQuestLevelGap,
          availableDetail.excludedByLevel or 0), 0.75, 0.8, 0.82, true)
        if ToDo.SourceModes.IsRequired("availableQuests") then
          GameTooltip:AddLine("Required mode includes eligible starter locations regardless of optional distance.",
            0.75, 0.8, 0.82, true)
        else
          GameTooltip:AddLine(string.format(
            "Checked %d locations within %d yd of required tasks or your position.",
            availableDetail.anchorCount, availableDetail.radius),
            0.75, 0.8, 0.82, true)
        end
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
      local questie = type(_G) == "table" and _G.Questie
      local profile = type(questie) == "table" and type(questie.db) == "table"
        and type(questie.db.profile) == "table" and questie.db.profile
      if profile then
        local style = profile.lowLevelStyle
        local playerLevel = type(UnitLevel) == "function" and UnitLevel("player") or nil
        local levelMode, lowLevelMode, levelRange
        if questie.LOWLEVEL_NONE ~= nil and style == questie.LOWLEVEL_NONE then
          levelMode, lowLevelMode = "XP-granting quests only", "excluded"
          if Number(playerLevel) and type(GetQuestGreenRange) == "function" then
            local ok, greenRange = pcall(GetQuestGreenRange, "player")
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
          name = name .. (step.flightPathStatus == "unconfirmed"
            and " (unconfirmed)" or " (undiscovered)")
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
    row.levelGapLabel:SetPoint("TOPLEFT", row, "TOPLEFT", 7, -30)
    row.levelGapLabel:SetText("Exclude at +")
    SetColor(row.levelGapLabel, MUTED)
    row.levelGapInput = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
    row.levelGapInput:SetSize(30, 18)
    row.levelGapInput:SetPoint("TOPLEFT", row, "TOPLEFT", 72, -27)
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

local function StepTargetName(step)
  if type(step) ~= "table" then return nil end
  local pointTargetName = type(step.point) == "table" and step.point.targetName
  return pointTargetName or step.mobTargetName or step.targetName or step.librarianName
end

local function NewTaskRow(parent)
  local row = CreateFrame("Frame", nil, parent)
  row:EnableMouse(false)
  row:SetHeight(58)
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
  row.breakdown = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.breakdown:SetJustifyH("LEFT")
  row.breakdown:SetJustifyV("TOP")
  row.breakdown:SetWordWrap(true)
  row.navButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.navButton:SetSize(42, 18)
  row.navButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -5)
  row.navButton:SetText("Nav")
  row.navButton:SetScript("OnClick", function(self)
    if frame.buildingRoute then return end
    local taskRow = self:GetParent()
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
    GameTooltip:AddLine("Navigate to this task", 1, 1, 1)
    GameTooltip:AddLine("Updates the enabled route displays to this task.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  row.navButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  row.targetButton = CreateFrame("Button", nil, row, "SecureActionButtonTemplate")
  row.targetButton:SetSize(48, 18)
  row.targetButton:SetPoint("RIGHT", row.navButton, "LEFT", -4, 0)
  row.targetButton:RegisterForClicks("LeftButtonUp")
  row.targetButton.bg = row.targetButton:CreateTexture(nil, "BACKGROUND")
  row.targetButton.bg:SetAllPoints(row.targetButton)
  row.targetButton.bg:SetColorTexture(0.12, 0.18, 0.24, 0.95)
  row.targetButton.highlight = row.targetButton:CreateTexture(nil, "HIGHLIGHT")
  row.targetButton.highlight:SetAllPoints(row.targetButton)
  row.targetButton.highlight:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.2)
  row.targetButton:SetHighlightTexture(row.targetButton.highlight)
  row.targetButton.label = row.targetButton:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.targetButton.label:SetAllPoints(row.targetButton)
  row.targetButton.label:SetJustifyH("CENTER")
  row.targetButton.label:SetText("Target")
  row.targetButton:SetScript("PostClick", function(self)
    local taskRow = self:GetParent()
    local targetName = StepTargetName(taskRow.step)
    SetStatus("Target action issued for " .. tostring(targetName) .. ".")
  end)
  row.targetButton:SetScript("OnEnter", function(self)
    local taskRow = self:GetParent()
    local targetName = StepTargetName(taskRow.step)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Target NPC by name", 1, 1, 1)
    GameTooltip:AddLine(tostring(targetName or ""), ACCENT[1], ACCENT[2], ACCENT[3], true)
    GameTooltip:AddLine("Click to target this NPC.",
      0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  row.targetButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
  row.targetButton:Hide()
  row.blacklistButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
  row.blacklistButton:SetSize(64, 18)
  row.blacklistButton:SetText("Ignore")
  row.blacklistButton:SetScript("OnClick", function(self)
    if frame.buildingRoute or not db then return end
    local step = self:GetParent().step
    local questID = type(step) == "table" and tonumber(step.questID)
    if type(step) ~= "table" or step.kind ~= "availableQuest"
      or not Number(questID) or questID <= 0 then
      SetStatus("This available quest has no valid ID to blacklist.")
      return
    end
    questID = math.floor(questID)
    local title = type(step.questTitle) == "string" and step.questTitle ~= ""
      and step.questTitle or ("Quest #" .. tostring(questID))
    db.availableQuestBlacklist = type(db.availableQuestBlacklist) == "table"
      and db.availableQuestBlacklist or {}
    db.availableQuestBlacklist[questID] = title
    InvalidateSourceTaskCounts()
    BuildRoute(false, nil, "Available quest blacklisted")
  end)
  row.blacklistButton:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Ignore this available quest", 1, 1, 1)
    GameTooltip:AddLine("It will stay blacklisted until removed in Settings.",
      0.75, 0.8, 0.82, true)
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
  if not InCombatLockdown() then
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
    local title = leg.k == "boat" and "Boat dock at " .. boardingName
      or "Flight master at " .. boardingName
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
    GameTooltip:AddLine(leg and leg.k == "boat"
      and "Navigate to the boat dock" or "Navigate to the boarding flight master", 1, 1, 1)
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

  if not HasWorldPoint(from) or not HasWorldPoint(to) or from.c ~= to.c
    or type(planner) ~= "table" or type(planner.Movement) ~= "function"
    or type(planner.WalkTime) ~= "function" or type(planner.Distance) ~= "function" then
    return
  end
  local distanceOK, distance = pcall(planner.Distance, from, to)
  if not distanceOK or not Number(distance) or distance < 0 then return end
  local movementOK, movement = pcall(planner.Movement, planner)
  if not movementOK or type(movement) ~= "table" then return end
  local ok, seconds = pcall(planner.WalkTime, planner, distance, movement)
  return ok and Number(seconds) and seconds >= 0 and seconds or nil
end

ToDo.RouteGapSummary = function(distance, seconds)
  local distanceText = Number(distance) and distance >= 0
    and string.format("%.0f yd", math.floor(distance + 0.5)) or "— yd"
  local duration = DurationText(seconds)
  return distanceText .. " · " .. (duration and ("~" .. duration) or "time unavailable"), 1
end

ToDo.RouteGapText = function(current, nextStep)
  local from = nextStep.hearthstoneBefore and db and db.hearthstoneDestination
    or current.point
  local to = nextStep.point
  local planner = type(MapWiseAPI) == "table" and MapWiseAPI.RoutePlanner
  local distance
  if nextStep.hearthstoneBefore and HasWorldPoint(from) then
    if HasWorldPoint(to) and from.c == to.c and type(planner) == "table"
      and type(planner.Distance) == "function" then
      local ok, value = pcall(planner.Distance, from, to)
      if ok and Number(value) and value >= 0 then distance = value end
    end
    local summary, lines = ToDo.RouteGapSummary(distance,
      ToDo.RouteTravelSeconds(from, to, planner, true))
    return "Use Hearthstone to " .. tostring(from.n or "your bind location")
      .. " · then " .. summary, lines + 1
  end
  if HasWorldPoint(from) and HasWorldPoint(to) and from.c == to.c
    and type(planner) == "table" and type(planner.Distance) == "function" then
    local ok, value = pcall(planner.Distance, from, to)
    if ok and Number(value) and value >= 0 then distance = value end
  end
  return ToDo.RouteGapSummary(distance, ToDo.RouteTravelSeconds(from, to, planner, true))
end

ToDo.RouteStartGapText = function(nextStep)
  local api = MapWiseAPI
  local planner = type(api) == "table" and api.RoutePlanner
  if nextStep.hearthstoneBefore and db and HasWorldPoint(db.hearthstoneDestination) then
    return ToDo.RouteGapText({ point = db.hearthstoneDestination }, nextStep)
  end
  local playerPoint
  if type(planner) == "table" and type(planner.Player) == "function" then
    local ok, point = pcall(planner.Player, planner)
    if ok and HasWorldPoint(point) then playerPoint = point end
  end

  local distance
  if HasWorldPoint(playerPoint) and HasWorldPoint(nextStep.point)
    and playerPoint.c == nextStep.point.c
    and type(planner) == "table" and type(planner.Distance) == "function" then
    local ok, value = pcall(planner.Distance, playerPoint, nextStep.point)
    if ok and Number(value) and value >= 0 then distance = value end
  end
  local seconds
  local currentBreakdown = activeStepIndex and ToDo.ActiveRouteBreakdown(activeStepIndex, nextStep)
    and Number(routeBreakdown.seconds) and routeBreakdown
  if currentBreakdown then
    seconds = currentBreakdown.seconds
  elseif playerPoint then
    seconds = ToDo.RouteTravelSeconds(playerPoint, nextStep.point, planner, false)
  end
  return ToDo.RouteGapSummary(distance, seconds)
end

RenderSettings = function()
  if not settingsFrame then return end
  StartSourceTaskCountRefresh()
  if ToDo.AvailableQuest.UpdateDiagnosticsWindow then
    ToDo.AvailableQuest.UpdateDiagnosticsWindow()
  end
  for id, toggle in pairs(settingsFrame.routeDisplayToggles or {}) do
    toggle:SetChecked(db and db.routeDisplays and db.routeDisplays[id] == true)
    if frame.buildingRoute then toggle:Disable() else toggle:Enable() end
  end
  settingsFrame.autoOpenToggle:SetChecked(db and db.openOnLogin == true)
  if frame.buildingRoute then settingsFrame.autoOpenToggle:Disable()
  else settingsFrame.autoOpenToggle:Enable() end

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
    local rowHeight = (source.id == "quests" or source.id == "availableQuests")
      and 52 or source.compact and 21 or 26
    local locked = source.parent and not SourceGroupEnabled(source.parent)
    local selected, mode
    if source.id == "includeDungeons" then
      selected = db.includeDungeons == true
    elseif source.group then
      selected = false
    elseif source.master or not source.parent then
      mode = ToDo.SourceModes.Get(source.id)
      selected = mode ~= ToDo.SourceModes.OFF
    else
      selected = db.sources[source.id] == true
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", settingsFrame.sourceContent, "TOPLEFT", 0, -sourceY)
    row:SetSize(sourceWidth, rowHeight)
    if locked then row:Disable() else row:Enable() end
    row:SetAlpha(locked and 0.55 or 1)
    row.check:ClearAllPoints()
    row.check:SetPoint("TOPLEFT", row, "TOPLEFT", source.parent and 15 or 5, -7)
    if source.group then
      row.check:Hide()
    else
      row.check:SetTexture(selected and "Interface\\Buttons\\UI-CheckBox-Check"
        or "Interface\\Buttons\\UI-CheckBox-Up")
      row.check:SetAlpha(locked and 0.55 or mode == ToDo.SourceModes.OPTIONAL and 0.65 or 1)
      row.check:Show()
    end
    if mode then
      row.modeLabel:ClearAllPoints()
      row.modeLabel:SetPoint("RIGHT", row, "RIGHT", -7, 0)
      row.modeLabel:SetWidth(58)
      row.modeLabel:SetText(mode:upper())
      SetColor(row.modeLabel, mode == ToDo.SourceModes.REQUIRED and ACCENT
        or mode == ToDo.SourceModes.OPTIONAL and TEXT or MUTED)
      if locked then row.modeLabel:SetAlpha(0.55) else row.modeLabel:SetAlpha(1) end
      row.modeLabel:Show()
    else
      row.modeLabel:Hide()
    end
    row.label:ClearAllPoints()
    row.label:SetPoint("LEFT", row.check, "RIGHT", 5, 0)
    row.label:SetPoint("RIGHT", row, "RIGHT", mode and -70 or -4, 0)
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
  for _, key in ipairs({ "minDistance", "maxDistance", "clusterRadius", "maxQueries" }) do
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
  settingsFrame.sourceContent:SetHeight(math.max(sourceY, 1))
  if settingsFrame.sourceScroll.UpdateScrollChildRect then
    settingsFrame.sourceScroll:UpdateScrollChildRect()
  end
  settingsFrame.routeButton:ClearAllPoints()
  settingsFrame.routeButton:SetPoint("BOTTOMLEFT", settingsFrame, "BOTTOMLEFT", 12, 48)
  settingsFrame.routeButton:SetWidth(sourceWidth)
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
  if not frame then return end
  UpdateHeader()
  StartSourceTaskCountRefresh()
  frame.routeHeading:ClearAllPoints()
  frame.routeHeading:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -78)
  local activeStep = activeStepIndex and routeSteps[activeStepIndex]
  local activeBreakdown = activeStep and ToDo.ActiveRouteBreakdown(activeStepIndex, activeStep)
  local activeTravelLegs = {}
  if activeBreakdown and not activeBreakdown.pending and not activeBreakdown.error then
    for _, leg in ipairs(activeBreakdown.legs or {}) do
      if (leg.k == "flight" or leg.k == "boat" and not leg.onboard)
        and type(leg.a) == "table" and type(leg.b) == "table" then
        activeTravelLegs[#activeTravelLegs + 1] = {
          leg = leg,
          unavailable = leg.k == "flight"
            and ToDo.FlightLegUnavailable(leg, activeBreakdown.route) or false,
        }
      end
    end
  end
  frame.routeHeading:SetText(string.format("ROUTE TASKS (%d)", #routeSteps + #activeTravelLegs))
  frame.scroll:ClearAllPoints()
  frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -96)
  frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -30, 42)

  local width = math.max(180, frame.scroll:GetWidth() - 24)
  frame.content:SetWidth(width)
  local unmappedCount = CountUnmappedRows(unmappedGroups)
  local y = 0
  frame.emptyTasks:ClearAllPoints()
  frame.emptyTasks:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 8, -10)
  frame.emptyTasks:SetPoint("RIGHT", frame.content, "RIGHT", -8, 0)
  frame.emptyTasks:SetHeight(36)
  frame.emptyTasks:SetShown(#routeSteps == 0 and unmappedCount == 0)
  if #routeSteps == 0 and unmappedCount == 0 then
    frame.emptyTasks:SetText(frame.buildingRoute
      and "Building the route. Progress appears below."
      or "Build a route to see its tasks here.")
    y = 42
  end
  if unmappedCount > 0 then
    frame.unmappedHeader:ClearAllPoints()
    frame.unmappedHeader:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
    frame.unmappedHeader:SetSize(width, 24)
    frame.unmappedHeader.label:SetText(string.format("%s UNMAPPED TASKS (%d)",
      unmappedExpanded and "[-]" or "[+]", unmappedCount))
    frame.unmappedHeader:Show()
    y = y + 28
    if unmappedExpanded then
      local lines = {}
      for _, group in ipairs(unmappedGroups) do
        lines[#lines + 1] = string.format("%s (%d)", string.upper(group.title), #group.items)
        for _, item in ipairs(group.items) do
          lines[#lines + 1] = " - " .. item.title
          lines[#lines + 1] = "   Why: " .. item.reason
        end
      end
      frame.unmappedBody:ClearAllPoints()
      frame.unmappedBody:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 10, -y)
      frame.unmappedBody:SetPoint("RIGHT", frame.content, "RIGHT", -8, 0)
      frame.unmappedBody:SetText(table.concat(lines, "\n"))
      local bodyHeight = frame.unmappedBody:GetStringHeight()
      frame.unmappedBody:SetHeight(math.max(18, Number(bodyHeight) and bodyHeight or 0))
      frame.unmappedBody:Show()
      y = y + frame.unmappedBody:GetHeight() + 8
    else
      frame.unmappedBody:Hide()
    end
  else
    frame.unmappedHeader:Hide()
    frame.unmappedBody:Hide()
  end
  local startGapText, startGapLines
  local nextStep = routeSteps[activeStepIndex] or routeSteps[1]
  if nextStep then startGapText, startGapLines = ToDo.RouteStartGapText(nextStep) end
  if startGapText then
    if not routeStartGapRow then routeStartGapRow = NewRouteGapRow(frame.content) end
    local gapHeight = math.max(20, startGapLines * 14 + 6)
    routeStartGapRow:ClearAllPoints()
    routeStartGapRow:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
    routeStartGapRow:SetSize(width, gapHeight)
    routeStartGapRow.label:SetText(startGapText)
    if not InCombatLockdown() then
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
  local usedTravelRows = 0
  for index, step in ipairs(routeSteps) do
    if index == activeStepIndex and activeBreakdown and #activeTravelLegs > 0 then
      for _, leg in ipairs(activeTravelLegs) do
        usedTravelRows = usedTravelRows + 1
        local travelRow = routeTravelRows[usedTravelRows]
        if not travelRow then
          travelRow = NewTravelTaskRow(frame.content)
          routeTravelRows[usedTravelRows] = travelRow
        end
        local travel = leg.leg
        local isBoat = travel.k == "boat"
        travelRow.stepIndex = index
        travelRow.leg = travel
        travelRow.unavailable = leg.unavailable
        travelRow.kindIcon:SetTexture(isBoat and "Interface\\Icons\\INV_Misc_Boat_01"
          or "Interface\\MINIMAP\\TRACKING\\FlightMaster")
        travelRow.navButton:SetEnabled(not frame.buildingRoute)
        travelRow:ClearAllPoints()
        travelRow:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
        travelRow:SetSize(width, 38)
        travelRow.category:SetText(leg.unavailable and "FLIGHT UNAVAILABLE"
          or isBoat and "BOAT TASK" or "TRAVEL TASK")
        SetColor(travelRow.category, leg.unavailable and { 1, 0.65, 0.3 } or ACCENT)
        travelRow.title:SetText((leg.unavailable and "Unavailable flight to "
          or isBoat and "Take boat to " or "Take flight to ")
          .. StepLocation({ point = travel.b }))
        local travelDetails = leg.unavailable
          and { "Not available on the last taxi map." }
          or { "Board at " .. StepLocation({ point = travel.a }) }
        local travelDuration = not leg.unavailable
          and DurationText(isBoat and travel.ride or travel.s)
        if travelDuration then travelDetails[#travelDetails + 1] = "~" .. travelDuration end
        if not leg.unavailable and Number(travel.wait) and travel.wait > 0 then
          local waitDuration = DurationText(travel.wait)
          if waitDuration then travelDetails[#travelDetails + 1] = "wait " .. waitDuration end
        end
        travelRow.detail:SetText(table.concat(travelDetails, " · "))
        travelRow:Show()
        y = y + 42
      end
    end
    local row = rows[index]
    row.step = step
    row.stepIndex = index
    local targetName = StepTargetName(step)
    if frame.buildingRoute then targetName = nil end
    if type(targetName) ~= "string" or targetName == "" or targetName:find("[;\r\n]") then
      targetName = nil
    end
    if not InCombatLockdown() then
      local targetButton = row.targetButton
      if targetButton.targetName ~= targetName or targetButton.targetAction ~= true then
        if targetName then
          targetButton:SetAttribute("type", "target")
          targetButton:SetAttribute("unit", targetName)
        else
          targetButton:SetAttribute("type", nil)
          targetButton:SetAttribute("unit", nil)
        end
        targetButton:SetAttribute("macrotext", nil)
        targetButton.targetName = targetName
        targetButton.targetAction = targetName and true or nil
      end
      if targetName then
        targetButton:Show()
      else
        targetButton:Hide()
      end
    end
    local targetButtonVisible = row.targetButton:IsShown()
    row.navButton:SetEnabled(not frame.buildingRoute)
    local actionButtonTextOffset = targetButtonVisible and -104 or -52
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
    local routeUI = type(MapWiseAPI) == "table" and MapWiseAPI.RouteUI
    local mapWiseGoalActive = db.routeDisplays.mapWiseRoute == true
      and type(routeUI) == "table" and routeUI.goal == step.point
    local alternateDisplayActive = db.routeDisplays.blizzardWaypoint == true
      or db.routeDisplays.tomTomArrow == true
    local active = index == activeStepIndex and (mapWiseGoalActive or alternateDisplayActive)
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
    local objective = step.kind == "turnin" and "Turn in this quest"
      or tostring(step.objectiveText)
    if step.progressText then objective = objective .. " (" .. step.progressText .. ")" end
    local detailLines = { string.format("%02d. %s", index, objective) }
    for _, detail in ipairs(step.details or {}) do
      detailLines[#detailLines + 1] = "   - " .. tostring(detail)
    end
    detailLines[#detailLines + 1] = "Location: " .. StepLocation(step)
    row.detail:SetHeight(math.max(40, #detailLines * 14))
    row.detail:SetText(table.concat(detailLines, "\n"))
    SetColor(row.detail, MUTED)
    local breakdownLines = {}
    local breakdown = index == activeStepIndex and activeBreakdown
    if breakdown then
      if breakdown.pending then
        breakdownLines[1] = "Calculating MapWise route..."
      elseif breakdown.error then
        breakdownLines[1] = "MapWise: " .. tostring(breakdown.error)
      else
        for _, leg in ipairs(breakdown.legs or {}) do
          if leg.k ~= "flight" and leg.k ~= "boat" then
            breakdownLines[#breakdownLines + 1] =
              RouteLegText(leg, #breakdownLines + 1)
          end
        end
        if #breakdownLines == 0 and #activeTravelLegs == 0 then
          breakdownLines[1] = "MapWise returned no route steps for this leg."
        end
      end
    end
    if #breakdownLines > 0 then
      row.breakdown:ClearAllPoints()
      row.breakdown:SetPoint("TOPLEFT", row.detail, "BOTTOMLEFT", 12, -2)
      row.breakdown:SetPoint("RIGHT", row, "RIGHT", -8, 0)
      row.breakdown:SetHeight(#breakdownLines * 16)
      row.breakdown:SetText(table.concat(breakdownLines, "\n"))
      row.breakdown:Show()
    else
      row.breakdown:Hide()
    end
    local rowHeight = math.max(94, 54 + row.detail:GetHeight())
      + (#breakdownLines > 0 and 4 or 0) + #breakdownLines * 16
    local blacklistButtonVisible = step.kind == "availableQuest"
      and Number(step.questID) and step.questID > 0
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
    if index < #routeSteps then
      local gap = routeGapRows[index]
      if not gap then
        gap = NewRouteGapRow(frame.content)
        routeGapRows[index] = gap
      end
      local text, lineCount = ToDo.RouteGapText(step, routeSteps[index + 1])
      local gapHeight = math.max(20, lineCount * 14 + 6)
      gap:ClearAllPoints()
      gap:SetPoint("TOPLEFT", frame.content, "TOPLEFT", 0, -y)
      gap:SetSize(width, gapHeight)
      gap.label:SetText(text)
      if not InCombatLockdown() then
        local useHearthstone = routeSteps[index + 1].hearthstoneBefore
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
  for index = usedTravelRows + 1, #routeTravelRows do routeTravelRows[index]:Hide() end
  for index = #routeSteps + 1, #rows do rows[index]:Hide() end
  local usedGapRows = math.max(0, #routeSteps - 1)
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
  frame.settingsButton = CreateFrame("Button", nil, frame)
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
  frame.progress = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.progress:SetPoint("TOPLEFT", frame.header, "BOTTOMLEFT", 10, -6)
  frame.progress:SetPoint("RIGHT", frame.header, "BOTTOMRIGHT", -10, -6)
  frame.progress:SetJustifyH("LEFT")
  SetColor(frame.progress, MUTED)

  frame.routeHeading = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  frame.routeHeading:SetText("ROUTE TASKS")
  SetColor(frame.routeHeading, ACCENT)

  frame.scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  frame.scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -96)
  frame.scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -30, 42)
  frame.content = CreateFrame("Frame", nil, frame.scroll)
  frame.content:SetSize(320, 1)
  frame.scroll:SetScrollChild(frame.content)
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
  frame.unmappedBody = frame.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.unmappedBody:SetJustifyH("LEFT")
  frame.unmappedBody:SetJustifyV("TOP")
  frame.unmappedBody:SetWordWrap(true)
  SetColor(frame.unmappedBody, MUTED)
  frame.unmappedHeader:Hide()
  frame.unmappedBody:Hide()
  frame.status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.status:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 10)
  frame.status:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
  frame.status:SetJustifyH("LEFT")
  frame.status:SetWordWrap(true)
  frame.status:SetText("Quest objectives route through MapWise.")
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
      or "Automatic route building is off; build a route manually when needed.")
  end)
  settingsFrame.autoOpenToggle:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine("Open route tasks on login", 1, 1, 1)
    GameTooltip:AddLine("When enabled, ToDo Tracker opens the task window, builds a route, and applies the saved navigation options after the player enters the world.", 0.75, 0.8, 0.82, true)
    GameTooltip:Show()
  end)
  settingsFrame.autoOpenToggle:SetScript("OnLeave", function() GameTooltip:Hide() end)

  settingsFrame.sourceHeading = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  settingsFrame.sourceHeading:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 12, -132)
  settingsFrame.sourceHeading:SetText("TASK SOURCES")
  SetColor(settingsFrame.sourceHeading, ACCENT)
  settingsFrame.sourceScroll = CreateFrame("ScrollFrame", nil, settingsFrame, "UIPanelScrollFrameTemplate")
  settingsFrame.sourceContent = CreateFrame("Frame", nil, settingsFrame.sourceScroll)
  settingsFrame.sourceContent:SetSize(320, 1)
  settingsFrame.sourceScroll:SetScrollChild(settingsFrame.sourceContent)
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

  settingsFrame.availableQuestBlacklistHeading =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  SetColor(settingsFrame.availableQuestBlacklistHeading, ACCENT)
  settingsFrame.availableQuestBlacklistEmpty =
    settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.availableQuestBlacklistEmpty:SetJustifyH("LEFT")
  settingsFrame.availableQuestBlacklistEmpty:SetWordWrap(true)
  SetColor(settingsFrame.availableQuestBlacklistEmpty, MUTED)
  settingsFrame.availableQuestBlacklistRows = {}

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
    "Clusters nearby task points and caches eligible walking estimates for later route builds.")
  SetColor(settingsFrame.walkRefinementDescription, MUTED)
  settingsFrame.walkRefinementInputs = {}
  for _, setting in ipairs({
    { key = "minDistance", label = "Minimum edge distance (yd)", tooltip = "Skip edges shorter than this direct distance in yards." },
    { key = "maxDistance", label = "Maximum edge distance (yd)", tooltip = "Skip edges longer than this direct distance in yards." },
    { key = "clusterRadius", label = "Cluster radius (yd)", tooltip = "Group nearby task points within this radius and query between representative points." },
    { key = "maxQueries", label = "Maximum queries per build", tooltip = "Bound the number of new MapWise walking calculations in one route build." },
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
  settingsFrame.status = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  settingsFrame.status:SetPoint("BOTTOMLEFT", settingsFrame, "BOTTOMLEFT", 14, 8)
  settingsFrame.status:SetPoint("RIGHT", settingsFrame, "RIGHT", -14, 0)
  settingsFrame.status:SetHeight(28)
  settingsFrame.status:SetJustifyH("LEFT")
  settingsFrame.status:SetWordWrap(true)
  settingsFrame.status:SetText(frame.status and frame.status:GetText() or "")
  SetColor(settingsFrame.status, MUTED)

  settingsFrame.Render = RenderSettings
  settingsFrame:SetScript("OnSizeChanged", RenderSettings)
  settingsFrame:Hide()
  UISpecialFrames = UISpecialFrames or {}
  UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerSettingsFrame"
  RenderSettings()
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

SLASH_TODOTRACKER1 = "/todotracker"
SLASH_TODOTRACKER2 = "/todo"
SLASH_TODOTRACKER3 = "/flowplanner"
SLASH_TODOTRACKER4 = "/flowtasks"
local function OpenRouteLogChat()
  local chatFrame = diagnosticChatFrame
  if not chatFrame and type(FCF_GetChatWindowInfo) == "function" then
    for index = 1, tonumber(NUM_CHAT_WINDOWS) or 10 do
      local windowName = FCF_GetChatWindowInfo(index)
      if windowName == "ToDoTracker Log" then
        chatFrame = _G["ChatFrame" .. index]
        break
      end
    end
  end
  if not chatFrame and type(FCF_OpenNewWindow) == "function"
    and (type(FCF_CanOpenNewWindow) ~= "function" or FCF_CanOpenNewWindow()) then
    chatFrame = FCF_OpenNewWindow("ToDoTracker Log")
  end
  diagnosticChatFrame = chatFrame
  if not chatFrame or type(chatFrame.AddMessage) ~= "function" then
    DEFAULT_CHAT_FRAME:AddMessage("ToDo Tracker: could not open the diagnostics chat window.")
    return false
  end
  if type(ChatFrame_RemoveAllMessageGroups) == "function" then
    ChatFrame_RemoveAllMessageGroups(chatFrame)
  end
  if type(ChatFrame_RemoveAllChannels) == "function" then
    ChatFrame_RemoveAllChannels(chatFrame)
  end
  if type(FCF_SelectDockFrame) == "function" then
    FCF_SelectDockFrame(chatFrame)
  end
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

SlashCmdList.TODOTRACKER = function(message)
  local command = type(message) == "string" and message:lower():match("^%s*(.-)%s*$") or ""
  if command == "log clear" then
    if db then
      db.routeBuildLog = {}
      if diagnosticChatFrame and type(diagnosticChatFrame.Clear) == "function" then
        diagnosticChatFrame:Clear()
      end
      DEFAULT_CHAT_FRAME:AddMessage("ToDo Tracker: route rebuild log cleared.")
    end
    return
  end
  if command == "log" or command == "log open" then
    if OpenRouteLogChat() then
      DEFAULT_CHAT_FRAME:AddMessage("Route rebuild events are shown in the ToDoTracker Log tab.")
    end
    DEFAULT_CHAT_FRAME:AddMessage("Saved to WTF\\Account\\<account>\\SavedVariables\\ToDoTracker.lua after /reload or logout.")
    return
  end
  if command == "reset" then
    if db then db.window, db.settingsWindow, db.launcher = nil, nil, nil end
    if frame then PlaceWindow() end
    if settingsFrame then PlaceSettingsWindow() end
    if launcher then PlaceLauncher() end
    return
  end
  ToggleWindow()
end

local addonLoaded = CreateFrame("Frame")
addonLoaded:RegisterEvent("ADDON_LOADED")
for _, event in ipairs({
  "QUEST_LOG_UPDATE", "QUEST_POI_UPDATE", "QUEST_WATCH_UPDATE",
  "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN",
  "PLAYER_LEVEL_UP", "SPELLS_CHANGED", "SKILL_LINES_CHANGED", "TRADE_SKILL_UPDATE",
  "TRAINER_SHOW", "TRAINER_UPDATE", "TAXIMAP_OPENED", "TAXI_NODE_STATUS_CHANGED",
  "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED",
  "MAP_EXPLORATION_UPDATED", "ZONE_CHANGED_NEW_AREA", "HEARTHSTONE_BOUND",
  "UNIT_SPELLCAST_SUCCEEDED",
}) do
  pcall(addonLoaded.RegisterEvent, addonLoaded, event)
end

ToDo.ScheduleTaxiDialogCapture = function(trigger)
  taxiCaptureGeneration = taxiCaptureGeneration + 1
  local generation = taxiCaptureGeneration
  FlightPathLog("taxi-event", {
    name = trigger,
    flightPathsEnabled = db and db.sources and FlightPathsEnabled(),
    autoRouteEnabled = autoRouteEnabled,
  })
  local function capture(delay)
    if generation ~= taxiCaptureGeneration or not db then return end
    local changed, mapWiseData, snapshots = CaptureFlightPathDialog()
    FlightPathLog("taxi-capture-attempt", {
      trigger = trigger, delay = delay, statusChanged = changed,
      mapWiseData = mapWiseData, snapshots = snapshots,
    })
    if changed then
      InvalidateSourceTaskCounts()
      UpdateHeader()
      RenderOpenWindows()
      if autoRouteEnabled and HasRouteSources() then
        if frame then SetStatus("Flight-master data captured. Updating the route...") end
        ScheduleRouteRefresh(true, trigger)
      else
        FlightPathLog("auto-refresh-skipped", {
          trigger = trigger,
          reason = autoRouteEnabled and "no route sources enabled" or "auto route is not active",
        })
      end
    else
      FlightPathLog("auto-refresh-skipped", {
        trigger = trigger,
        reason = "flight-path data did not change",
      })
    end
  end
  if C_Timer and type(C_Timer.After) == "function" then
    C_Timer.After(0.15, function() capture(0.15) end)
    C_Timer.After(0.6, function() capture(0.6) end)
  else
    capture(0)
  end
end

local MAX_AUTO_BUILD_READINESS_ATTEMPTS = 30

ToDo.AutoBuildReadiness = function()
  if not QuestieReadyForSelectedSources() then
    return false, false, "Questie is still initializing."
  end

  local api = MapWiseAPI
  local planner = type(api) == "table" and api.RoutePlanner
  if type(planner) ~= "table" or type(planner.Data) ~= "function"
    or type(planner.Player) ~= "function" or type(planner.Distance) ~= "function" then
    return false, false, "MapWise route planning is still initializing."
  end

  local dataOK, data = pcall(planner.Data, planner)
  if not dataOK or type(data) ~= "table" or type(data.nodes) ~= "table" then
    return false, false, "MapWise route data is not ready."
  end

  if HasQuestSources() then
    local questsOK, objectives, _, reason = pcall(SelectedQuestIDs)
    if not questsOK then return false, false, "Quest log lookup failed: " .. tostring(objectives) end
    if type(objectives) ~= "table" then
      return false, false, tostring(reason or "MapWise cannot read the quest log yet.")
    end
  end

  local playerOK, playerPoint = pcall(planner.Player, planner)
  if not playerOK or not HasWorldPoint(playerPoint) then
    return true, false, "Waiting for MapWise to determine the player position."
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
      or not (C_Timer and type(C_Timer.After) == "function")) then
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
    if C_Timer and type(C_Timer.After) == "function" then
      C_Timer.After(0.5, tryBuild)
    end
  end

  local questie = type(_G) == "table" and _G.Questie
  local questieAPI = type(questie) == "table" and questie.API
  if not QuestieReadyForSelectedSources() and type(questieAPI) == "table"
    and type(questieAPI.RegisterOnReady) == "function" then
    questieAPI.RegisterOnReady(function()
      if not db or not db.openOnLogin or not frame or not frame:IsShown() then return end
      attempt = 0
      tryBuild()
    end)
  end

  if C_Timer and type(C_Timer.After) == "function" then
    C_Timer.After(0.5, tryBuild)
  else
    tryBuild()
  end
end

addonLoaded:SetScript("OnEvent", function(_, event, ...)
  local name, castGUID, spellID = ...
  if event == "ADDON_LOADED" and name == ADDON then
    FlowUpPlannerDB = type(FlowUpPlannerDB) == "table" and FlowUpPlannerDB or {}
    db = FlowUpPlannerDB
    db.sources = type(db.sources) == "table" and db.sources or {}
    db.routeDisplays = type(db.routeDisplays) == "table" and db.routeDisplays or {}
    db.availableQuestBlacklist = type(db.availableQuestBlacklist) == "table"
      and db.availableQuestBlacklist or {}
    db.experimentalWalkRefinement = ToDo.WalkRouteRefinement.NormalizeSettings(
      db.experimentalWalkRefinement)
    if type(db.openOnLogin) ~= "boolean" then db.openOnLogin = true end
    for id, enabled in pairs(routeDisplayDefaults) do
      if type(db.routeDisplays[id]) ~= "boolean" then db.routeDisplays[id] = enabled end
    end
    db.questLevelGap = NormalizeQuestLevelGap(db.questLevelGap)
    db.availableQuestLevelGap = NormalizeQuestLevelGap(
      db.availableQuestLevelGap, DEFAULT_AVAILABLE_QUEST_LEVEL_GAP)
    db.optionalTaskRadius = ToDo.AvailableQuest.NormalizeRadius(db.optionalTaskRadius)
    if type(db.includeDungeons) ~= "boolean" then db.includeDungeons = true end
    db.questObjectiveFallback = NormalizeQuestObjectiveFallback(db.questObjectiveFallback)
    local legacyFlightPathMode = db.sources.flightPaths
    if legacyFlightPathMode ~= ToDo.SourceModes.REQUIRED
      and legacyFlightPathMode ~= ToDo.SourceModes.OPTIONAL then
      legacyFlightPathMode = ToDo.SourceModes.OFF
    end
    for _, id in ipairs({ "flightPathsUndiscovered", "flightPathsUnconfirmed" }) do
      if type(db.sources[id]) == "boolean" then
        db.sources[id] = db.sources[id] and legacyFlightPathMode or ToDo.SourceModes.OFF
      end
    end
    db.sources.flightPaths = nil
    for id, default in pairs(sourceDefaults) do
      if type(default) == "string" then
        local mode = db.sources[id]
        if mode ~= ToDo.SourceModes.OFF and mode ~= ToDo.SourceModes.REQUIRED
          and mode ~= ToDo.SourceModes.OPTIONAL then
          db.sources[id] = default
        end
      elseif type(db.sources[id]) ~= "boolean" then
        db.sources[id] = default
      end
    end
    db.routeBuildLog = type(db.routeBuildLog) == "table" and db.routeBuildLog or {}
    RouteBuildLog("Addon loaded", "Route not rebuilt")
    FlightPathLog("addon-loaded", {
      flightPathsEnabled = FlightPathsEnabled(),
      retainedEntries = db.flightPathLog and #db.flightPathLog or 0,
    })
    CreateLauncher()
    if C_Timer and type(C_Timer.After) == "function" then
      C_Timer.After(1, OpenRouteLogChat)
    else
      OpenRouteLogChat()
    end
    addonLoaded:UnregisterEvent("ADDON_LOADED")
  elseif event ~= "ADDON_LOADED" then
    local hearthstoneUsed = event == "UNIT_SPELLCAST_SUCCEEDED"
      and name == "player" and tonumber(spellID) == 8690
    if event == "HEARTHSTONE_BOUND" then
      local bindName
      if type(GetBindLocation) == "function" then
        local bindOK, value = pcall(GetBindLocation)
        if bindOK and type(value) == "string" and value ~= "" then bindName = value end
      end
      local api = MapWiseAPI
      local planner = type(api) == "table" and api.RoutePlanner
      local positionOK, point = false, nil
      local failure
      if type(planner) == "table" and type(planner.Player) == "function" then
        positionOK, point = pcall(planner.Player, planner)
      else
        failure = "MapWise player coordinates are unavailable."
      end
      if positionOK and HasWorldPoint(point) and db then
        db.hearthstoneDestination = {
          c = point.c, x = point.x, y = point.y,
          n = bindName or point.n or "Hearthstone bind",
        }
        RouteBuildLog(event, "Recorded destination: "
          .. tostring(db.hearthstoneDestination.n) .. ".")
      else
        if positionOK then
          failure = "MapWise did not return valid world coordinates."
        elseif not failure then
          failure = "MapWise player lookup failed: " .. tostring(point)
        end
        RouteBuildLog(event, "Destination was not recorded: " .. tostring(failure))
      end
    end
    if event == "PLAYER_REGEN_ENABLED" and frame then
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
        elseif autoRouteEnabled and db and HasRouteSources() then
          BuildRoute(true, forceRebuild, trigger)
        elseif trigger then
          RouteBuildLog(trigger, "Route not rebuilt (automatic updates are off)")
        end
      end
      local refinement = ToDo.WalkRouteRefinement
      if type(refinement) == "table" and type(refinement.ResumeBackground) == "function" then
        refinement.ResumeBackground()
      end
    end
    if event == "PLAYER_ENTERING_WORLD" and not autoOpenOnLoginHandled then
      autoOpenOnLoginHandled = true
      if db and db.openOnLogin then
        ToDo.StartAutoBuildOnLogin()
      end
    end
    if event == "TAXIMAP_OPENED" or event == "TAXI_NODE_STATUS_CHANGED" then
      ToDo.ScheduleTaxiDialogCapture(event)
    end

    local taskDataChanged = (routeRefreshEvents[event] ~= "hearthstone"
      and routeRefreshEvents[event]) or event == "BAG_UPDATE_DELAYED"
    local bookInventoryRouteChanged = event == "BAG_UPDATE_DELAYED"
      and ToDo.SourceModes.IsEnabled("books")
      and (db.sources.bookPickups or db.sources.bookTurnIns)
    if taskDataChanged and event ~= "TAXIMAP_OPENED" and event ~= "TAXI_NODE_STATUS_CHANGED" then
      InvalidateSourceTaskCounts()
    end

    if frame then UpdateHeader() end
    if taskDataChanged and event ~= "TAXIMAP_OPENED" and event ~= "TAXI_NODE_STATUS_CHANGED" then
      RenderOpenWindows()
    end
    if frame then
      if (ShouldRefreshRouteForEvent(event) or bookInventoryRouteChanged or hearthstoneUsed)
        and autoRouteEnabled and HasRouteSources() then
        SetStatus(hearthstoneUsed
          and "Hearthstone used. Updating the route..."
          or "Task progress changed. Updating the route...")
        ScheduleRouteRefresh(routeRefreshEvents[event] == "location",
          hearthstoneUsed and "Hearthstone used" or event)
      end
      if event == "TRAINER_SHOW" or event == "TRAINER_UPDATE" then
        local function recordTrainerReview()
          local sources = ToDo and ToDo.QuestieSources
          if type(sources) == "table" and type(sources.MarkTrainerReview) == "function"
            and sources.MarkTrainerReview(db) then
            InvalidateSourceTaskCounts()
            RenderOpenWindows()
            if autoRouteEnabled and SkillSourcesEnabled() then
              SetStatus("Trainer checked. Updating remaining tasks...")
              ScheduleRouteRefresh(false, event)
            end
          end
        end
        if C_Timer and type(C_Timer.After) == "function" then
          C_Timer.After(0.25, recordTrainerReview)
        else
          recordTrainerReview()
        end
      end
    end
  end
end)
