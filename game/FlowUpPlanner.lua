local ADDON, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end
ToDo.GoalFilters = ToDo.GoalFilters or {}

local ROUTE_REFRESH_DEBOUNCE = 3
local DEAD_END_LOGGED_TASKS = 25
ToDo.AvailableQuest = ToDo.AvailableQuest or {}
local sourceDefaults = ToDo.RouteSettings.SourceDefaults
local sourceTaskKinds = {
  classSkills = "classSkill",
}
local windows = {}
local routeSteps = {}
ToDo._routeBuildCancelledToken = ToDo._routeBuildCancelledToken or {}
local activeStepIndex
local routeTravelTime
ToDo.AvailableQuest.projection = ToDo.AvailableQuest.projection or {}
local mapWiseRouteGeneration = 0
local sourceTaskCountDetails = {}
local unmappedGroups = {}
local immediateWaypointHandoff
local tomTomWaypointUID
local walkNavigation
local mapwiseRouteOwned = false
local mapwiseRouteGoal
local mapwiseRouteActiveRoute
local db
local diagnosticChatFrame
local searchEventCallback
local autoRouteEnabled = false
local questLogTaskCount = 0
local routeBuildLifecycle = ToDo.RouteBuildLifecycle.New()
local routeRefreshCoordinator
local questLogStateTracker = ToDo.RouteEventPolicy.NewQuestLogTracker()
local taxiCaptureGeneration = 0
local autoOpenOnLoginHandled = false
local ScheduleTaskSourceRefresh
local sourceTaskCounts = {}
local sourceTaskCountWarnings = {}
local sourceTaskCountsDirty = true
local sourceTaskCountGeneration = 0
local sourceTaskCountRefreshRunning = false
local InvalidateSourceTaskCounts
local StartSourceTaskCountRefresh
local SetStatus
local RenderOpenWindows
local activePlannerInputSnapshotJob
ToDo._taskListLoadJob = nil
ToDo._nearestTaskListState = ToDo._nearestTaskListState or {}
ToDo.RouteEventTraceState = ToDo.RouteEventTraceState or { pending = {} }
local MAX_FLIGHT_PATH_LOG_ENTRIES = 120
local MAX_FLIGHT_PATH_LOG_LINE_LENGTH = 1400

local function RememberRouteForBuildRecovery(stateChanged)
  local frame = windows.frame
  if not frame or not frame.buildingRoute
    or type(routeSteps) ~= "table"
    or (#routeSteps == 0 and stateChanged ~= true) then
    return false
  end
  frame.routeBuildLastVisibleRouteState = {
    routeSteps = ToDo.RouteSourceCache.CloneRoute(routeSteps),
    activeStepIndex = activeStepIndex,
    routeTravelTime = routeTravelTime,
    unmappedGroups = ToDo.RouteSourceCache.CloneRoute(unmappedGroups),
  }
  if stateChanged then frame.routeBuildStateUpdatedDuringBuild = true end
  return true
end

local function Number(value)
  return type(value) == "number" and value - value == 0
end

local function PlannerSettingsSnapshot(settings)
  local snapshot = ToDo.RouteSourceCache.Clone(
    type(settings) == "table" and settings or {})
  snapshot.flightPathKnowledge = nil
  snapshot.flightPathLog = nil
  snapshot.bankSnapshots = nil
  snapshot.recipeCatalog = nil
  snapshot.characterRecipes = nil
  snapshot.routeBuildLog = nil
  snapshot.routeDisplays = nil
  snapshot.goalSearchMinutes = nil
  snapshot.planTarget = nil
  snapshot.autoOptimize = nil
  snapshot.searchAlgorithm = nil
  snapshot.searchOrder = nil
  snapshot.questPickupLevelGates = nil
  snapshot.questPickupWindowLevels = nil
  snapshot.seedWithGreedy = nil
  snapshot.readyQuestDelayPenaltyWeight = nil
  snapshot.minimumImprovementSeconds = nil
  snapshot.mobDifficulty = nil
  snapshot.routeQuestItemSources = nil
  snapshot.taskListOrdering = nil
  snapshot.taskListRecalculateTravelAfterMovement = nil
  snapshot.taskListResortAfterMovement = nil
  snapshot.taskListOrderingWorkBudgetMS = nil
  snapshot.taskListOrderingTimerDelayMS = nil
  snapshot.window = nil
  snapshot.settingsWindow = nil
  snapshot.launcher = nil
  return snapshot
end

local WorldGeometry = ToDo.WorldGeometry

local function effectiveGoalFilters()
  return ToDo.RouteSettings.EffectiveGoalFilters(
    db and db.planTarget, db and db.goalFilters, db and db.includeDungeons)
end

ToDo.GoalFilters.IsEnabled = function(id)
  if id == "flightPaths" then id = "flightPathsUndiscovered" end
  local selected = db and db.goalFilters
  if id == "includeDungeons" then return db and db.includeDungeons == true or false end
  return type(selected) == "table" and selected[id] == true or false
end
ToDo.GoalFilters.GetExplorerOptions = function(tabID)
  local options = {
    quests = {
      { id = "availableQuests", label = "Available quests" },
    },
    flight = {
      { id = "flightPathsUndiscovered", label = "Undiscovered flight paths" },
    },
    skills = {
      { id = "classSkills", label = "Class skills" },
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
local function MarkBlacklistInputsDirty(reason, trigger)
  if activePlannerInputSnapshotJob then
    activePlannerInputSnapshotJob.cancelRequested = true
  end
  local explorer = ToDo.TaskExplorer
  if type(explorer) == "table"
    and type(explorer.MarkPlannerInputsDirty) == "function" then
    explorer.MarkPlannerInputsDirty(reason)
  elseif type(ToDo.RouteStaleness) == "table" then
    ToDo.RouteStaleness.MarkForCurrentRoute(reason, trigger)
  end
end
-- A shared dungeon entrance is never blacklisted by itself; RemoveRouteTasks
-- drops it once no remaining task needs it.
local function BlacklistedTask(task)
  if type(task) ~= "table" or task.kind == "dungeonEntry" then return false end
  if task.kind == "classSkill" then
    local spellID = tonumber(task.spellID)
    local list = db and db.classSkillBlacklist
    return spellID ~= nil and type(list) == "table"
      and (list[spellID] ~= nil or list[tostring(spellID)] ~= nil)
  end
  local isBlacklisted = ToDo.AvailableQuest.IsBlacklisted
  if isBlacklisted(task.questID)
    or isBlacklisted(task.plannedForAvailableQuestID) then
    return true
  end
  for _, alias in ipairs(type(task.parentQuestObjectiveAliases) == "table"
      and task.parentQuestObjectiveAliases or {}) do
    if type(alias) == "table" and isBlacklisted(alias.questID) then return true end
  end
  return false
end
-- Running goal searches restart without blacklisted tasks when this changes.
local blacklistRevision = 0
-- Blacklisting only removes work, so the current route and Target Goals drop
-- the tasks in place, and a running build keeps going without them.
-- Un-blacklisting adds work that still needs planning.
local function removeBlacklistedTasks(trigger, description, dirtyReason)
  if InvalidateSourceTaskCounts then InvalidateSourceTaskCounts() end
  local integration = ToDo.RouteActionIntegration
  local canRemoveTasks = type(integration) == "table"
    and type(integration.RemoveTasks) == "function"
  if activePlannerInputSnapshotJob then
    MarkBlacklistInputsDirty(dirtyReason, trigger)
  end
  if not canRemoveTasks then
    if not activePlannerInputSnapshotJob then
      MarkBlacklistInputsDirty(dirtyReason, trigger)
    end
    return
  end
  blacklistRevision = blacklistRevision + 1
  integration.RemoveTasks(BlacklistedTask, trigger, description)
end
local function questBlacklistChanged(questID, added)
  if type(ToDo.RouteSourceCache) == "table" then
    ToDo.RouteSourceCache.Queue({
      questObjectives = true, pvpQuests = true, availableQuests = true,
    })
  end
  local reason = "Quest blacklist changed. Reload tasks, then build a new route."
  if not added then
    if InvalidateSourceTaskCounts then InvalidateSourceTaskCounts() end
    MarkBlacklistInputsDirty(reason, "Quest blacklist changed")
    return
  end
  removeBlacklistedTasks("Quest blacklisted",
    "Quest #" .. tostring(questID) .. " blacklisted", reason)
end
ToDo.AvailableQuest.AddClassSkillBlacklist = function(spellID, title)
  spellID = tonumber(spellID)
  if not db or not Number(spellID) or spellID <= 0 or spellID ~= math.floor(spellID) then
    return false, "A valid class skill spell ID is required."
  end
  db.classSkillBlacklist = type(db.classSkillBlacklist) == "table"
    and db.classSkillBlacklist or {}
  db.classSkillBlacklist[spellID] = type(title) == "string" and title ~= ""
    and title or ("Class skill #" .. tostring(spellID))
  removeBlacklistedTasks("Class skill blacklisted",
    "Class skill #" .. tostring(spellID) .. " blacklisted",
    "Class skill blacklist changed. Reload tasks, then build a new route.")
  return true
end
ToDo.AvailableQuest.AddBlacklist = function(questID, title)
  questID = tonumber(questID)
  if not db or not Number(questID) or questID <= 0 or questID ~= math.floor(questID) then
    return false, "A valid quest ID is required."
  end
  if ToDo.AvailableQuest.IsBlacklisted(questID) then
    return false, "This quest is already blacklisted."
  end
  db.availableQuestBlacklist = type(db.availableQuestBlacklist) == "table"
    and db.availableQuestBlacklist or {}
  db.availableQuestBlacklist[questID] = type(title) == "string" and title ~= ""
    and title or ("Quest #" .. tostring(questID))
  questBlacklistChanged(questID, true)
  return true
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
  if existed then questBlacklistChanged(questID, false) end
  return existed
end
local function FlightPathsEnabled()
  return ToDo.GoalFilters.IsEnabled("flightPathsUndiscovered")
end
local function FlightPathSourceID(stop)
  if stop.flightPathStatus == "undiscovered" then return "flightPathsUndiscovered" end
end
ToDo.GoalFilters.HasAvailableQuestCategories = function()
  return ToDo.GoalFilters.IsEnabled("availableQuests")
end
ToDo.AvailableQuest.SelectedCategories = function()
  return {
    npc = true,
    mobDrops = true,
    other = true,
    bookQuests = true,
  }
end
ToDo.GoalFilters.SetEnabled = function(id, enabled)
  if type(id) ~= "string" or type(enabled) ~= "boolean" then
    return nil, "A task filter ID and boolean state are required."
  end
  local alwaysEnabledFilters = ToDo.RouteSettings.AlwaysEnabledGoalFilters
  if id == "includeDungeons"
    or type(alwaysEnabledFilters) == "table" and alwaysEnabledFilters[id] then
    return nil, "Quest tasks and types are always loaded; use Task List filters to hide them."
  end
  if not db or type(db.goalFilters) ~= "table" then
    return nil, "Task filters are not initialized."
  end
  local changed = false
  if id == "includeDungeons" then
    if db.includeDungeons == enabled then return false end
    db.includeDungeons = enabled
  elseif sourceDefaults[id] ~= nil then
    if db.goalFilters[id] == enabled then return false end
    db.goalFilters[id] = enabled
    changed = true
    if enabled and (id == "availableQuestNPC"
      or id == "availableQuestMobDrops" or id == "availableQuestOther"
      or id == "bookQuests") then
      db.goalFilters.availableQuests = true
    end
  else
    return nil, "Unknown task filter: " .. id
  end

  if id == "includeDungeons" then changed = true end
  if not changed then return false end

  if InvalidateSourceTaskCounts then InvalidateSourceTaskCounts() end
  local refresh = {}
  if id == "quests" or id == "turnIns" or id == "pvpQuests"
    or id == "includeDungeons" then
    refresh.questObjectives = true
    refresh.pvpQuests = true
  end
  if id == "availableQuests" or id == "availableQuestNPC"
    or id == "availableQuestMobDrops" or id == "availableQuestOther"
    or id == "bookQuests"
    or id == "includeDungeons" or id == "pvpQuests" then
    refresh.availableQuests = true
  end
  if id == "classSkills" then refresh.classSkills = true end
  if id == "flightPathsUndiscovered" then refresh.flightPaths = true end
  if next(refresh) then ToDo.RouteSourceCache.Queue(refresh) end

  routeSteps = {}
  activeStepIndex = nil
  routeTravelTime = nil
  autoRouteEnabled = false
  routeBuildLifecycle:InvalidateRefresh()
  RenderOpenWindows()
  if ToDo._taskListMode then
    ScheduleTaskSourceRefresh("Task filters changed")
  else
    SetStatus("Task filters changed. Build the route to apply them.")
  end
  return true
end


local function QuestObjectiveSourceOption()
  return {
    categories = { "auctionHouse", "farming", "crafting", "vendor" },
  }
end

ToDo.QuestItemSourceIncludes = function(option, category)
  for _, selected in ipairs(option and option.categories or {}) do
    if selected == category then return true end
  end
  return false
end

ToDo.ItemObjectiveSourceCandidates = ToDo.QuestObjectiveRules.ItemSourceCandidates

local function QuestieDatabase()
  return ToDo.QuestieData.Database()
end

ToDo.AvailableQuest.QuestieModules = function()
  return ToDo.QuestieData.ZoneDB(), QuestieDatabase()
end

-- Returns whether the quest carries the tag, or nil when neither Questie's tag
-- corrections nor WoW's quest-log tag lookup can classify it. WoW returning no
-- tag for a quest means the quest is untagged.
local function QuestTagStatus(questID, tagKey, defaultTagID)
  local questieDB = QuestieDatabase()
  local tagIDs = type(questieDB) == "table" and type(questieDB.questTagIds) == "table"
    and questieDB.questTagIds or {}
  local expectedID = Number(tagIDs[tagKey]) and tagIDs[tagKey] or defaultTagID
  local expectedName = tagKey:lower()
  local function matches(tagID, tagName)
    return tonumber(tagID) == expectedID
      or type(tagName) == "string" and tagName:lower() == expectedName
  end

  local nativeAvailable = false
  local game = ToDo.Ports.Get("wow")
  if type(game) == "table" and type(game.C_QuestLog) == "table"
    and type(game.C_QuestLog.GetQuestTagInfo) == "function" then
    local ok, info = pcall(game.C_QuestLog.GetQuestTagInfo, questID)
    if ok then
      nativeAvailable = true
      if type(info) == "table" and matches(info.tagID, info.tagName) then return true end
    end
  end

  if type(questieDB) == "table" and type(questieDB.GetQuestTagInfo) == "function" then
    local ok, tagID, tagName = pcall(questieDB.GetQuestTagInfo, questID)
    if ok and (tagID ~= nil or tagName ~= nil) then return matches(tagID, tagName) end
  end

  if nativeAvailable then return false end
  return nil
end

local function DungeonQuestStatus(questID)
  local isDungeon = QuestTagStatus(questID, "DUNGEON", 81)
  return isDungeon, isDungeon ~= nil
end

local function PvPQuestStatus(questID)
  return QuestTagStatus(questID, "PVP", 41)
end

local function EliteQuestStatus(questID, database)
  local catalog = ToDo.TaskGoalCatalog
  if type(catalog) == "table" and type(catalog.IsEliteQuest) == "function" then
    return catalog.IsEliteQuest(questID, database or QuestieDatabase())
  end
end

local function HasQuestSources()
  return ToDo.GoalFilters.IsEnabled("quests") or ToDo.GoalFilters.IsEnabled("turnIns")
    or ToDo.GoalFilters.IsEnabled("pvpQuests")
end

ToDo.QuestRoute = ToDo.QuestRoute or {}
ToDo.QuestRoute.ReadQuestLogRows = function(game)
  local questLog = type(game) == "table" and game.C_QuestLog
  local getInfo = type(questLog) == "table" and questLog.GetInfo
  local getCount = type(questLog) == "table" and questLog.GetNumQuestLogEntries
  local isComplete = type(questLog) == "table" and questLog.IsComplete
  local isFailed = type(questLog) == "table" and questLog.IsFailed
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
          local failedOK, failed = false, nil
          if type(isFailed) == "function" then failedOK, failed = pcall(isFailed, questID) end
          rows[#rows + 1] = {
            id = questID,
            title = info.title,
            level = tonumber(info.level),
            complete = complete,
            failed = failedOK and failed == true or nil,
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

-- Seconds left on each running quest timer, keyed by quest ID. The Forever
-- client's C_QuestLog.GetQuestTimers rows carry questID and questTimer.
ToDo.QuestRoute.ReadQuestTimers = function(game)
  local questLog = type(game) == "table" and game.C_QuestLog
  local getTimers = type(questLog) == "table" and questLog.GetQuestTimers
  local timers = {}
  if type(getTimers) ~= "function" then return timers end
  local ok, rows = pcall(getTimers)
  for _, row in ipairs(ok and type(rows) == "table" and rows or {}) do
    local questID = type(row) == "table" and tonumber(row.questID)
    local seconds = type(row) == "table" and tonumber(row.questTimer)
    if questID and questID > 0 and Number(seconds) and seconds > 0 then
      timers[questID] = seconds
    end
  end
  return timers
end

ToDo.QuestRoute.FailedQuestAbandons = function(game)
  local abandons = {}
  local rows = ToDo.QuestRoute.ReadQuestLogRows(game)
  for _, row in ipairs(type(rows) == "table" and rows or {}) do
    if row.failed == true then
      abandons[#abandons + 1] = {
        questID = row.id,
        title = row.title or ("Quest #" .. row.id),
        reason = "Quest failed (its timer ran out). Abandon it; it can be picked up again.",
      }
    end
  end
  return abandons
end

local function SelectedQuestIDs(includeDisabledSources, pvpOnly, includeQuestLogRegardless)
  local game = ToDo.Ports.Get("wow")
  local questRows, meta, logError = ToDo.QuestRoute.ReadQuestLogRows(game)
  if type(questRows) ~= "table" or type(meta) ~= "table" then
    if includeQuestLogRegardless == true then questLogTaskCount = 0 end
    return nil, nil, logError or "WoW cannot read the current quest log."
  end
  local filters = effectiveGoalFilters()
  local objectiveIDs, turnInIDs, selectionStats = ToDo.QuestSelection.Select(questRows, {
    goalFilters = filters,
    questBlacklist = db and db.availableQuestBlacklist,
    includeDisabledSources = includeDisabledSources == true,
    includeDungeons = filters.includeDungeons,
    pvpOnly = pvpOnly,
    pvpStatus = PvPQuestStatus,
    dungeonStatus = DungeonQuestStatus,
    bookQuests = filters.bookQuests,
    bookQuestStatus = function(questID)
      local catalog = ToDo.TaskGoalCatalog
      if type(catalog) == "table" and type(catalog.IsBookQuest) == "function" then
        return catalog.IsBookQuest(questID)
      end
    end,
    includeQuestLogRegardless = includeQuestLogRegardless == true,
  })
  if includeQuestLogRegardless == true then
    questLogTaskCount = #objectiveIDs + #turnInIDs
  end
  return objectiveIDs, turnInIDs, nil, meta.ready ~= true and meta.count > 0,
    0, selectionStats.excludedDungeons,
    selectionStats.dungeonUnknown, selectionStats.pvpUnclassified,
    selectionStats.unclassifiedBookQuests
end

local function QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown,
    pvpUnclassified, unclassifiedBookQuests)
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
  if (unclassifiedBookQuests or 0) > 0 then
    notes[#notes + 1] = string.format(
      "Book-giver status was unavailable for %d active quests; they were retained.",
      unclassifiedBookQuests)
  end
  return table.concat(notes, " ")
end

local function ClassSkillsEnabled()
  return ToDo.GoalFilters.IsEnabled("classSkills")
end

local function QuestieReadyForSelectedSources()
  if not HasQuestSources()
    and not (ToDo.GoalFilters.IsEnabled("availableQuests")
      and ToDo.GoalFilters.HasAvailableQuestCategories())
    and not ClassSkillsEnabled() then
    return true
  end
  local questie = ToDo.Ports.Get("questie")
  local questieAPI = type(questie) == "table" and questie.API
  return type(questieAPI) ~= "table" or type(questieAPI.isReady) ~= "boolean"
    or questieAPI.isReady
end

local function HasRouteSources()
  return questLogTaskCount > 0 or HasQuestSources()
    or ToDo.GoalFilters.IsEnabled("availableQuests")
      and ToDo.GoalFilters.HasAvailableQuestCategories()
    or FlightPathsEnabled()
    or ClassSkillsEnabled()
end

SetStatus = function(message)
  message = message or ""
  if windows.frame then
    if windows.frame.buildingRoute or windows.frame.routeBuildStatusActive then
      windows.frame.routeBuildProgressStatus = message
      local progress = ToDo.RouteProgress
      if type(progress) == "table"
        and type(progress.SetBuildStatus) == "function" then
        progress.SetBuildStatus(message)
      end
      return
    end
    if windows.frame.routeBuildProgressStatus and message ~= windows.frame.routeBuildProgressStatus then
      windows.frame.routeBuildProgressStatus = nil
    end
    if windows.frame.status then windows.frame.status:SetText(message) end
  end
  if windows.settingsFrame and windows.settingsFrame.status then windows.settingsFrame.status:SetText(message or "") end
end

ToDo.RouteProgress = ToDo.RouteProgress or {}
function ToDo.RouteProgress.FormatGoalSearchStatus(
    expanded, metrics, hasIncumbent, incumbentBestSeconds, partial)
  metrics = type(metrics) == "table" and metrics or {}
  local bestSeconds = tonumber(metrics.bestEstimatedSeconds)
    or tonumber(incumbentBestSeconds)
  local bestSummary = bestSeconds and string.format(
    partial and "partial estimate %.1f min" or "current best %.1f min",
    bestSeconds / 60) or "no solution yet"
  local phaseMessage = partial and "Extending the partial route"
    or hasIncumbent
    and "Improving the verified goal route"
    or "Searching for first goal-complete solution"
  local depth = tonumber(metrics.currentBranchDepth) or 0
  local maximumDepth = tonumber(metrics.maximumBranchDepth)
  local depthSummary
  if metrics.taskSearch == true and tonumber(metrics.requiredTaskCount) then
    depthSummary = string.format(
      "required tasks %d/%d; branch depth %d",
      tonumber(metrics.completedRequiredTaskCount) or 0,
      tonumber(metrics.requiredTaskCount), depth)
  else
    depthSummary = maximumDepth
      and string.format("branch depth %d/%d actions", depth, maximumDepth)
      or string.format("branch depth %d actions", depth)
  end
  return string.format(
    "%s... (%d states explored; %s; %d memoized; %s)",
    phaseMessage, tonumber(expanded) or 0, depthSummary,
    tonumber(metrics.memoizedStates) or 0, bestSummary)
end

function ToDo.RouteProgress.Render()
  local explorer = ToDo.TaskExplorer
  if type(explorer) == "table"
    and type(explorer.UpdateRouteProgress) == "function" then
    explorer.UpdateRouteProgress()
  end
end

function ToDo.RouteProgress.SetBuildStatus(message)
  ToDo.RouteProgress.buildStatus = type(message) == "string" and message or ""
  ToDo.RouteProgress.Render()
end

function ToDo.RouteProgress.GetBuildStatus()
  return ToDo.RouteProgress.buildStatus or ""
end

function ToDo.RouteProgress.ClearBuildStatus()
  ToDo.RouteProgress.buildStatus = ""
  ToDo.RouteProgress.Render()
end

function ToDo.RouteProgress.SetTravelModel(completed, total)
  ToDo.RouteProgress.travelModelActive = Number(total) and total > 0 or false
  ToDo.RouteProgress.travelModelCompleted = completed
  ToDo.RouteProgress.travelModelTotal = total
  ToDo.RouteProgress.SetStageProgress("travel", completed, total)
  ToDo.RouteProgress.Render()
end

function ToDo.RouteProgress.ClearTravelModel()
  ToDo.RouteProgress.travelModelActive = false
  ToDo.RouteProgress.travelModelCompleted = nil
  ToDo.RouteProgress.travelModelTotal = nil
  ToDo.RouteProgress.Render()
end

function ToDo.RouteProgress.SetOrdering(completed, total)
  ToDo.RouteProgress.orderingActive = Number(total) and total > 0 or false
  ToDo.RouteProgress.orderingCompleted = completed
  ToDo.RouteProgress.orderingTotal = total
  ToDo.RouteProgress.SetStageProgress("order", completed, total)
  ToDo.RouteProgress.Render()
end

function ToDo.RouteProgress.ClearOrdering()
  ToDo.RouteProgress.orderingActive = false
  ToDo.RouteProgress.orderingCompleted = nil
  ToDo.RouteProgress.orderingTotal = nil
  local stage = ToDo.RouteProgress.RunningStage and ToDo.RouteProgress.RunningStage("order")
  if stage then
    ToDo.RouteProgress.SetStageProgress("order", 1, 1, "refining the order")
  end
  ToDo.RouteProgress.Render()
end

function ToDo.RouteProgress.SetGoalSearch(metrics)
  metrics = type(metrics) == "table" and metrics or {}
  ToDo.RouteProgress.goalSearchActive = true
  ToDo.RouteProgress.goalSearchDepth = tonumber(metrics.currentBranchDepth) or 0
  ToDo.RouteProgress.goalSearchMaximumDepth = tonumber(metrics.maximumBranchDepth)
  ToDo.RouteProgress.goalSearchCompletedGoals = tonumber(metrics.completedGoals) or 0
  ToDo.RouteProgress.goalSearchGoalCount = tonumber(metrics.goalCount) or 0
  ToDo.RouteProgress.goalSearchExpandedStates =
    tonumber(metrics.expandedStates) or 0
  ToDo.RouteProgress.goalSearchRootBranchesCompleted =
    tonumber(metrics.rootBranchesCompleted) or 0
  ToDo.RouteProgress.goalSearchRootBranchCount =
    tonumber(metrics.rootBranchCount) or 0
  local pruningCount =
    (tonumber(metrics.memoizedStatePrunes) or 0)
    + (tonumber(metrics.lowerBoundPrunes) or 0)
    + (tonumber(metrics.incumbentBranchPrunes) or 0)
  local progressText
  if metrics.taskSearch == true and tonumber(metrics.requiredTaskCount) then
    progressText = string.format(
      "tasks %d/%d · depth %d · %d states · %d pruned",
      tonumber(metrics.completedRequiredTaskCount) or 0,
      tonumber(metrics.requiredTaskCount), ToDo.RouteProgress.goalSearchDepth,
      ToDo.RouteProgress.goalSearchExpandedStates, pruningCount)
  else
    progressText = string.format(
      "goals %d/%d · depth %d · %d states · %d pruned",
      ToDo.RouteProgress.goalSearchCompletedGoals, ToDo.RouteProgress.goalSearchGoalCount,
      ToDo.RouteProgress.goalSearchDepth, ToDo.RouteProgress.goalSearchExpandedStates,
      pruningCount)
  end
  ToDo.RouteProgress.SetStageProgress("search", nil, nil, progressText)
  ToDo.RouteProgress.Render()
end

function ToDo.RouteProgress.ClearGoalSearch()
  ToDo.RouteProgress.goalSearchActive = false
  ToDo.RouteProgress.goalSearchDepth = nil
  ToDo.RouteProgress.goalSearchMaximumDepth = nil
  ToDo.RouteProgress.goalSearchCompletedGoals = nil
  ToDo.RouteProgress.goalSearchGoalCount = nil
  ToDo.RouteProgress.goalSearchExpandedStates = nil
  ToDo.RouteProgress.goalSearchRootBranchesCompleted = nil
  ToDo.RouteProgress.goalSearchRootBranchCount = nil
  ToDo.RouteProgress.Render()
end

-- Build stages shown until the first search result is published.
local BUILD_STAGES = {
  { id = "collect", label = "Collecting tasks" },
  { id = "travel", label = "Travel-time model" },
  { id = "order", label = "Route ordering" },
  { id = "search", label = "Goal search" },
}

local function UpdateBuildStageRows()
  ToDo.RouteProgress.Render()
end

local function FindBuildStage(id)
  for index, stage in ipairs(ToDo.RouteProgress.stages or {}) do
    if stage.id == id then return stage, index end
  end
end

function ToDo.RouteProgress.RunningStage(id)
  local stage = FindBuildStage(id)
  if stage and stage.startedAt and not stage.finishedAt then return stage end
end

function ToDo.RouteProgress.BeginStages(visible, includeSearch)
  local stages = {}
  for _, definition in ipairs(BUILD_STAGES) do
    if includeSearch == nil
      or definition.id ~= (includeSearch and "order" or "search") then
      stages[#stages + 1] = { id = definition.id, label = definition.label }
    end
  end
  ToDo.RouteProgress.stages = stages
  ToDo.RouteProgress.stagesVisible = visible == true
  ToDo.RouteProgress.StartStage("collect")
end

-- Called once the build commits to a new route.
function ToDo.RouteProgress.ShowStages(includeSearch)
  local stages = ToDo.RouteProgress.stages
  if not stages then return end
  local _, index = FindBuildStage(includeSearch and "order" or "search")
  if index then table.remove(stages, index) end
  local wanted = includeSearch and "search" or "order"
  if not FindBuildStage(wanted) then
    for _, definition in ipairs(BUILD_STAGES) do
      if definition.id == wanted then
        stages[#stages + 1] = { id = definition.id, label = definition.label }
        break
      end
    end
  end
  ToDo.RouteProgress.stagesVisible = true
end

function ToDo.RouteProgress.StartStage(id)
  local stage, index = FindBuildStage(id)
  if not stage or stage.startedAt then return end
  local now = ToDo.Ports.NowMilliseconds()
  for earlier = 1, index - 1 do
    local previous = ToDo.RouteProgress.stages[earlier]
    if not previous.finishedAt then
      previous.finishedAt = now
      previous.skipped = previous.startedAt == nil
    end
  end
  stage.startedAt = now
  UpdateBuildStageRows()
end

function ToDo.RouteProgress.SetStageProgress(id, completed, total, detail)
  local stage = FindBuildStage(id)
  if not stage then return end
  ToDo.RouteProgress.StartStage(id)
  if Number(total) and total > 0 then
    stage.fraction = math.max(0, math.min(1, (Number(completed) and completed or 0) / total))
  end
  if detail ~= nil then stage.detail = detail end
  UpdateBuildStageRows()
end

-- Ends stage tracking and hides the rows.
function ToDo.RouteProgress.FinishStages()
  ToDo.RouteProgress.stages = nil
  ToDo.RouteProgress.stagesVisible = false
  UpdateBuildStageRows()
end

local function FormatStageSeconds(milliseconds)
  local seconds = math.max(0, milliseconds / 1000)
  if seconds < 60 then return string.format("%.1f s", seconds) end
  return string.format("%dm %02ds", math.floor(seconds / 60), math.floor(seconds % 60))
end

-- Rows for display, or nil when no stage list should be shown.
function ToDo.RouteProgress.StageRows()
  local stages = ToDo.RouteProgress.stages
  if not (stages and ToDo.RouteProgress.stagesVisible) then return nil end
  local now = ToDo.Ports.NowMilliseconds()
  local rows = {}
  for _, stage in ipairs(stages) do
    local row = { id = stage.id, label = stage.label, detail = stage.detail }
    if stage.finishedAt then
      row.done = true
      row.status = stage.skipped and "skipped" or "done"
      if not stage.skipped then
        row.time = FormatStageSeconds(stage.finishedAt - stage.startedAt)
      end
    elseif stage.startedAt then
      row.status = stage.fraction and string.format("%d%%", math.floor(stage.fraction * 100))
        or "running"
      row.time = FormatStageSeconds(now - stage.startedAt)
    else
      row.status = "waiting"
    end
    rows[#rows + 1] = row
  end
  return rows
end

-- An event handler can update the route several times (one per confirmed
-- task); it renders once when the handler finishes.
local renderBatch = { depth = 0, pending = false }
local renderingOpenWindows = false

local function syncTaskListRoutePlan()
  if ToDo._taskListMode ~= true
    or ToDo.RouteSettings.NormalizeTaskListOrdering(
      db and db.taskListOrdering) ~= "path" then
    return false
  end
  local routeAnalysis = ToDo.RouteAnalysis
  local plan, planError
  if type(routeAnalysis) == "table"
    and type(routeAnalysis.GetCurrentPlan) == "function" then
    plan, planError = routeAnalysis.GetCurrentPlan()
  else
    planError = "No route plan has been generated."
  end
  if type(plan) == "table" and type(plan.steps) == "table" then
    ToDo._taskListPathActive = true
    local supplementalTasks = ToDo._taskListSupplementalTasks
    if type(supplementalTasks) == "table" and #supplementalTasks > 0 then
      local steps = {}
      for index, step in ipairs(plan.steps) do
        steps[index] = step
      end
      for _, step in ipairs(supplementalTasks) do
        steps[#steps + 1] = step
      end
      ToDo._taskListSteps = steps
    else
      ToDo._taskListSteps = plan.steps
    end
    ToDo._taskListEdges = ToDo.RouteOrdering.TaskEdges or {}
    return true
  end
  ToDo._taskListPathActive = false
  ToDo._taskListSteps = ToDo._taskListSourceTasks or {}
  ToDo._taskListEdges = {}
  activeStepIndex = nil
  return false, planError
end

local function RenderOpenWindowsNow()
  renderBatch.pending = false
  local wasRenderingOpenWindows = renderingOpenWindows
  renderingOpenWindows = true
  local ok, failure = xpcall(function()
    syncTaskListRoutePlan()
    local targeting = ToDo.Targeting
    if windows.frame and windows.frame:IsShown() and windows.frame.Render then
      windows.frame:Render()
    else
      -- A hidden route window is rendered when shown; keep its other effects.
      if type(targeting) == "table" and type(targeting.UpdateSavedMacro) == "function" then
        targeting.UpdateSavedMacro()
      end
      StartSourceTaskCountRefresh()
    end
    if windows.settingsFrame and windows.settingsFrame:IsShown()
      and windows.settingsFrame.Render then
      windows.settingsFrame:Render()
    end
    local explorer = ToDo.TaskExplorer
    if type(explorer) == "table"
      and type(explorer.UpdateRouteStatus) == "function" then
      explorer.UpdateRouteStatus()
    end
  end, function(message)
    local traceback = type(debug) == "table" and debug.traceback
    return type(traceback) == "function"
      and traceback(tostring(message), 2) or message
  end)
  renderingOpenWindows = wasRenderingOpenWindows
  if not ok then error(failure, 0) end
end

RenderOpenWindows = function()
  if renderBatch.depth > 0 then
    renderBatch.pending = true
    return
  end
  RenderOpenWindowsNow()
end

-- Returns the milliseconds spent rendering, or nil when nothing was pending.
local function FlushBatchedRender()
  if not renderBatch.pending then return nil end
  local startedAt = ToDo.Ports.NowMilliseconds()
  RenderOpenWindowsNow()
  return math.max(0, ToDo.Ports.NowMilliseconds() - startedAt)
end

local function WithBatchedRender(handler, ...)
  local args = { n = select("#", ...), ... }
  renderBatch.depth = renderBatch.depth + 1
  local ok, failure = xpcall(function() handler(unpack(args, 1, args.n)) end,
    function(message)
      local traceback = type(debug) == "table" and debug.traceback
      return type(traceback) == "function" and traceback(tostring(message), 2) or message
    end)
  renderBatch.depth = renderBatch.depth - 1
  if renderBatch.depth == 0 then FlushBatchedRender() end
  if not ok then error(failure, 0) end
end

local AddUnmapped = ToDo.QuestStopCollector.AddUnmapped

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
  for _, group in ipairs(groups or {}) do
    for _, item in ipairs(group.items or {}) do
      if type(item.task) == "table" then count = count + 1 end
    end
  end
  return count
end

local function YieldRouteBuild(message, forceHeadless)
  local frame = windows.frame
  local isRouteBuildWorker = frame
    and frame.routeBuildWorker == coroutine.running()
  if renderingOpenWindows then
    if frame and frame.buildingRoute and message then
      frame.routeBuildProgressStatus = message
    end
    return
  end
  local yieldMessage = message or ToDo._headlessRouteBuildProgress
  local yieldTrace
  if isRouteBuildWorker and not forceHeadless and not ToDo._headlessRouteBuild
    and not frame.routeBuildCancelRequested and not frame.routeBuildPauseRequested then
    local sliceStartedAt = frame.routeBuildSliceStartedAt
    local now = ToDo.Ports.NowMilliseconds()
    if Number(sliceStartedAt) and Number(now) and now >= sliceStartedAt
      and now - sliceStartedAt
        < ToDo.RouteSettings.NormalizeIncrementalWorkBudgetMS(
          db and db.taskListOrderingWorkBudgetMS) then
      if message then
        frame.routeBuildProgressStatus = message
        SetStatus(message)
      end
      return
    end
  end
  if frame and frame.buildingRoute then
    frame.routeBuildYieldMessage = yieldMessage
    frame.routeBuildYieldWorkerMatched = isRouteBuildWorker == true
    local traceLabel = "Route-build yield site: "
      .. tostring(yieldMessage or "progress")
    if type(debugstack) == "function" then
      local traceOK, trace = pcall(debugstack, 2, 20, 20)
      if traceOK and type(trace) == "string" then
        yieldTrace = traceLabel .. "\n" .. trace
      end
    end
    if not yieldTrace and type(debug) == "table"
      and type(debug.traceback) == "function" then
      yieldTrace = debug.traceback(traceLabel, 2)
    end
    if not yieldTrace then
      yieldTrace = traceLabel .. "\nStack trace API unavailable."
    end
    frame.routeBuildYieldTrace = yieldTrace
  end
  if forceHeadless or ToDo._headlessRouteBuild then
    if message then ToDo._headlessRouteBuildProgress = message end
    if coroutine.yield(ToDo._headlessRouteBuildProgress) then
      error(ToDo._routeBuildCancelledToken, 0)
    end
    if frame and frame.routeBuildYieldTrace == yieldTrace then
      frame.routeBuildYieldMessage = nil
      frame.routeBuildYieldTrace = nil
    end
    return
  end
  if message then
    if windows.frame then windows.frame.routeBuildProgressStatus = message end
    SetStatus(message)
  end
  local now = ToDo.Ports.NowMilliseconds()
  if ToDo.RouteProgress.stagesVisible
    and now - (ToDo.RouteProgress.stageRowsUpdatedAt or 0) >= 100 then
    ToDo.RouteProgress.stageRowsUpdatedAt = now
    UpdateBuildStageRows()
  end
  if windows.frame and (windows.frame.routeBuildCancelRequested
    or windows.frame.goalSearchRestartTrigger) then
    error(ToDo._routeBuildCancelledToken, 0)
  end
  coroutine.yield()
  if frame and frame.routeBuildYieldTrace == yieldTrace then
    frame.routeBuildYieldMessage = nil
    frame.routeBuildYieldTrace = nil
  end
  if windows.frame and (windows.frame.routeBuildCancelRequested
    or windows.frame.goalSearchRestartTrigger) then
    error(ToDo._routeBuildCancelledToken, 0)
  end
end

local function IsGenericPointLabel(label)
  if type(label) ~= "string" or label == "" then return true end
  local prefix = label:match("^(.-) · ") or label
  prefix = prefix:lower():gsub("^%s+", ""):gsub("%s+$", "")
  return prefix == "map point" or prefix == "map marker" or prefix == "map location" or prefix == "location"
    or prefix == "kartenpunkt" or prefix == "kartenmarker" or prefix == "ort"
end

local function MapName(zone)
  local zoneID = tonumber(zone)
  local game = ToDo.Ports.Get("wow")
  if zoneID and type(game) == "table" and type(game.C_Map) == "table"
    and type(game.C_Map.GetMapInfo) == "function" then
    local ok, info = pcall(game.C_Map.GetMapInfo, zoneID)
    if ok and type(info) == "table" and type(info.name) == "string" and info.name ~= "" then
      return info.name
    end
  end
  return nil
end

local function StepLocation(step)
  local point = ToDo.TaskListEstimates.GetCurrent(step, "point")
  local api = ToDo.Ports.Get("mapwise")
  local routeUI = type(api) == "table" and api.RouteUI
  if type(routeUI) == "table" and type(routeUI.PointLabel) == "function" then
    local label = routeUI:PointLabel(point)
    if not IsGenericPointLabel(label) then return label end
  end
  if not IsGenericPointLabel(point.n) then return point.n end
  local mapName = MapName(point.zone)
  if mapName then
    if Number(point.mx) and Number(point.my) then
      return string.format("%s (%.1f%%, %.1f%%)", mapName, point.mx * 100, point.my * 100)
    end
    return mapName
  end
  if Number(point.mx) and Number(point.my) then
    return string.format("Map point (%.1f%%, %.1f%%)", point.mx * 100, point.my * 100)
  end
  if Number(point.c) and Number(point.x) and Number(point.y) then
    return string.format("World map %d (%.1f, %.1f)", point.c, point.x, point.y)
  end
  return "Unknown map location"
end

ToDo.QuestRoute.DisplayTitle = function(questID, snapshot, plan)
  local title = type(snapshot) == "table" and snapshot.title
  if type(title) == "string" and title ~= "" then return title end
  title = type(plan) == "table" and plan.title
  if type(title) == "string" and title ~= "" then return title end
  return "Quest #" .. tostring(questID)
end

local function TaskSourceIcon(step)
  if type(step) ~= "table" then return nil end
  local icons = {
    objective = "Interface\\Icons\\INV_Misc_Map_01",
    objectiveKill = "Interface\\Icons\\INV_Sword_04",
    objectiveCollect = "Interface\\Icons\\INV_Misc_Bag_08",
    dungeonEntry = "Interface\\Icons\\Achievement_Dungeon_ClassicDungeonMaster",
    dungeonExit = "Interface\\Icons\\Achievement_Dungeon_ClassicDungeonMaster",
    availableQuest = "Interface\\GossipFrame\\AvailableQuestIcon",
    turnin = "Interface\\GossipFrame\\ActiveQuestIcon",
    flightPath = "Interface\\MINIMAP\\TRACKING\\FlightMaster",
    classSkill = "Interface\\GossipFrame\\TrainerGossipIcon",
    recipeLearn = "Interface\\Icons\\INV_Scroll_03",
    recipeAcquisition = "Interface\\Icons\\INV_Misc_Bag_08",
    recipeBankRetrieve = "Interface\\Icons\\INV_Misc_Bag_08",
    recipeUse = "Interface\\Icons\\INV_Scroll_03",
    recipeVendorReminder = "Interface\\Icons\\INV_Scroll_03",
    craftReagent = "Interface\\Icons\\INV_Misc_Bag_08",
    craft = "Interface\\Icons\\Trade_BlackSmithing",
  }
  if step.kind == "objective" then
    return step.objectiveTaskType == "kill" and icons.objectiveKill
      or step.objectiveTaskType == "collect" and icons.objectiveCollect
      or icons.objective
  end
  return icons[step.kind]
end

ToDo.QuestRoute.IconForStep = TaskSourceIcon

local QuestObjectiveRules = ToDo.QuestObjectiveRules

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
  return QuestObjectiveRules.ItemProgress(goal, objective, count)
end

ToDo.QuestObjectiveProgress = ToDo.QuestObjectiveProgress or {}
ToDo.QuestObjectiveProgress.IsComplete = QuestObjectiveRules.IsComplete
ToDo.QuestObjectiveProgress.Details = QuestObjectiveRules.Details
ToDo.QuestObjectiveProgress.ItemProgress = ItemObjectiveProgress
ToDo.QuestObjectiveProgress.MobTargetIDs = QuestObjectiveRules.MobTargetIDs
ToDo.QuestObjectiveProgress.ApplyTaskMetadata = function(stop, goal, objectiveData,
    objective, goals, matches, objectiveIndex)
  return QuestObjectiveRules.ApplyTaskMetadata(stop, goal, objectiveData,
    objective, goals, matches, objectiveIndex, ItemObjectiveProgress)
end
ToDo.QuestObjectiveProgress.NormalizeClusterRadius = QuestObjectiveRules.NormalizeClusterRadius
ToDo.QuestObjectiveProgress.ClusterPoints = function(points, radius)
  if radius == nil then radius = db and db.questObjectiveClusterRadius end
  return QuestObjectiveRules.ClusterPoints(points, radius)
end

local function QuestieObjectiveDataFor(questID)
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) == "table" and type(catalog.GetQuestObjectiveData) == "function" then
    return catalog.GetQuestObjectiveData(questID)
  end
end

ToDo.QuestRoute.QuestLogSnapshot = function(questID, plan, withoutTargets)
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
  if withoutTargets then return snapshot end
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
  if type(getQuestsOnMap) == "function" and type(ToDo.WorldContext) == "table"
    and type(ToDo.WorldContext.World) == "function" then
    for _, mapID in ipairs(mapIDs) do
      local rowsOK, rows = pcall(getQuestsOnMap, mapID)
      if rowsOK and type(rows) == "table" then
        for _, row in ipairs(rows) do
          if type(row) == "table" and tonumber(row.questID) == questID
            and row.isQuestStart ~= true then
            local x, y = tonumber(row.x), tonumber(row.y)
            local point = x and y and ToDo.WorldContext.World(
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
  if type(candidate) == "table" and not (Number(tonumber(candidate.c))
      and Number(tonumber(candidate.x)) and Number(tonumber(candidate.y))) then
    return ToDo.WorldContext.World(tonumber(candidate.mapID or candidate.zone),
      tonumber(candidate.mx or candidate.x), tonumber(candidate.my or candidate.y), label)
  end

  ToDo.QuestRoute.XPGrindAction = function(state, xpState, currentPoint, plan)
    local targets, reason = ToDo.QuestieSources.NearbyEnemyLocations(currentPoint, state)
    if not targets then return nil, reason end
    return ToDo.GoalXPGrind.CreateAction(state, xpState, targets, plan)
  end
  return QuestObjectiveRules.CandidatePoint(candidate, label)
end

local function CollectQuestStops(_, objectiveIDs, turnInIDs, progress, options)
  local game = ToDo.Ports.Get("wow")
  local catalog, questie = ToDo.MasterDataCatalog, ToDo.QuestieSources or {}
  local bagItems, bagItemsRead, bagItemsError
  local function bagCount(itemID)
    if not bagItemsRead then
      bagItemsRead = true
      local snapshot = ToDo.CharacterSnapshot
      if type(snapshot) == "table" and type(snapshot.ReadBagItems) == "function" then
        bagItems, bagItemsError = snapshot.ReadBagItems(game)
      else
        bagItemsError = "The character bag snapshot reader is unavailable."
      end
    end
    if type(bagItems) ~= "table" then
      return nil, tostring(bagItemsError or "The bag inventory is unavailable.")
    end
    itemID = tonumber(itemID)
    if not itemID then return nil, "The reagent item ID is invalid." end
    return tonumber(bagItems[itemID] or bagItems[tostring(itemID)]) or 0
  end
  local playerLevel
  if type(game) == "table" and type(game.UnitLevel) == "function" then
    local ok, level = pcall(game.UnitLevel, "player")
    if ok and Number(level) then playerLevel = level end
  end
  local lib = ToDo.Ports.Get("questieDB")
  local function fieldReader(entity)
    if type(entity) ~= "table" or type(entity.Get) ~= "function" then return nil end
    return function(id, key)
      local ok, value = pcall(entity.Get, id, key)
      return ok and value or nil
    end
  end
  local function withClient(read)
    if type(read) ~= "function" then return nil end
    return function(...) return read(game, ...) end
  end
  return ToDo.QuestStopCollector.Collect(objectiveIDs, turnInIDs, {
    progress = type(progress) == "function" and progress or YieldRouteBuild,
    getQuestTaskData = catalog and catalog.GetQuestTaskData,
    getQuestSnapshot = ToDo.QuestRoute.QuestLogSnapshot,
    displayTitle = ToDo.QuestRoute.DisplayTitle,
    candidatePoint = ToDo.QuestRoute.CandidatePoint,
    getObjectiveData = QuestieObjectiveDataFor,
    getItemName = type(game) == "table" and (type(game.GetItemInfo) == "function"
      and game.GetItemInfo or type(game.C_Item) == "table"
      and type(game.C_Item.GetItemInfo) == "function" and game.C_Item.GetItemInfo)
      or nil,
    getQuestField = fieldReader(type(lib) == "table" and lib.Quest),
    getItemField = fieldReader(type(lib) == "table" and lib.Item),
    playerLevel = playerLevel,
    itemProgress = ItemObjectiveProgress,
    itemSourceSelection = QuestObjectiveSourceOption(),
    clusterRadius = db and db.questObjectiveClusterRadius,
    itemCandidates = ToDo.ItemObjectiveSourceCandidates,
    itemSourceIncludes = ToDo.QuestItemSourceIncludes,
    pvpQuestStatus = PvPQuestStatus,
    itemSources = withClient(questie.ItemObjectiveSources),
    bagCount = bagCount,
    dungeonEntrancePoints = withClient(questie.QuestDungeonEntrancePoints),
    trackerPoints = withClient(questie.TrackerObjectivePoints),
    mobExperienceInfo = questie.MobExperienceInfo,
    questXPReward = questie.QuestXPReward,
    questXPDetail = questie.QuestXPDetail,
    isDungeonQuest = DungeonQuestStatus,
    getQuestLevelProvider = function()
      local availability = ToDo.QuestAvailability
      if type(availability) == "table" and type(availability.FromPorts) == "function" then
        local ok, provider = pcall(availability.FromPorts)
        if ok and type(provider) == "table" and type(provider.GetQuest) == "function" then
          return provider
        end
      end
    end,
    isEliteQuest = EliteQuestStatus,
  }, options)
end
ToDo.QuestObjectiveProgress.CollectStops = CollectQuestStops

ToDo.AvailableQuest = ToDo.AvailableQuest or {}
ToDo.AvailableQuest.AttachFutureStages = function(api, availableStops, progress,
    projection, baseStops, maximumQuestLevel)
  return ToDo.QuestStopCollector.AttachFutureStages(availableStops, projection, baseStops, {
    maximumQuestLevel = maximumQuestLevel,
    collectStarters = function(state, questIDs)
      local categories = type(db) == "table" and ToDo.AvailableQuest.SelectedCategories() or nil
      local stops, _, warning = ToDo.AvailableQuest.CollectStops(
        api, progress, false, categories, nil, db,
        { state = state, availability = { questIDs = questIDs } }, maximumQuestLevel)
      return stops, warning
    end,
    collectFutureStops = function(options)
      return CollectQuestStops(api, {}, {}, progress, options)
    end,
  })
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

local function CharacterKey()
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

-- Last bank contents seen by this character (nil until the bank is opened).
local function BankSnapshot()
  local snapshots = type(db) == "table" and type(db.bankSnapshots) == "table"
    and db.bankSnapshots
  local snapshot = snapshots and snapshots[CharacterKey()]
  if type(snapshot) == "table" and type(snapshot.items) == "table" then return snapshot end
end
ToDo.BankSnapshot = BankSnapshot

ToDo.IsBankWorldPoint = function(point)
  return type(point) == "table" and Number(point.c)
    and Number(point.x) and Number(point.y)
end

ToDo.BankLocationKey = function(point)
  return tostring(point.c) .. ":" .. tostring(math.floor(point.x * 10000 + 0.5))
    .. ":" .. tostring(math.floor(point.y * 10000 + 0.5))
end

ToDo.BankLocationSnapshot = function(previous, scannedAt)
  local locations = {}
  for key, point in pairs(type(previous) == "table"
      and type(previous.locations) == "table" and previous.locations or {}) do
    if ToDo.IsBankWorldPoint(point) then
      locations[key] = { c = point.c, x = point.x, y = point.y,
        scannedAt = tonumber(point.scannedAt) or 0 }
    end
  end
  local playerPosition = type(ToDo.WorldContext) == "table"
    and ToDo.WorldContext.Player
  local positionOK, position = false, nil
  if type(playerPosition) == "function" then
    positionOK, position = pcall(playerPosition)
  end
  if positionOK and ToDo.IsBankWorldPoint(position) then
    local key = ToDo.BankLocationKey(position)
    local wasKnown = locations[key] ~= nil
    locations[key] = {
      c = position.c,
      x = position.x,
      y = position.y,
      scannedAt = scannedAt,
    }
    return locations, not wasKnown
  end
  return locations, false
end

-- The client never flags repeatable (including auto-complete) quests as
-- completed, so a hand-in seen through QUEST_TURNED_IN is saved per
-- character and counts as completed for prerequisites such as 310's
-- repeatable children 308 and 403.
local function ObservedTurnIns()
  if type(db) ~= "table" then return {} end
  db.observedTurnIns = type(db.observedTurnIns) == "table" and db.observedTurnIns or {}
  local key = CharacterKey()
  if type(db.observedTurnIns[key]) ~= "table" then db.observedTurnIns[key] = {} end
  return db.observedTurnIns[key]
end

local function RecordObservedTurnIn(questID)
  questID = tonumber(questID)
  if not questID or questID <= 0 or questID ~= math.floor(questID) then return end
  local questieDB = ToDo.Ports.Get("questieDB")
  local repeatable = false
  if type(questieDB) == "table" and type(questieDB.IsRepeatable) == "function" then
    local ok, result = pcall(questieDB.IsRepeatable, questID)
    repeatable = ok and result == true
  end
  if not repeatable and type(questieDB) == "table" and type(questieDB.GetQuest) == "function"
    and type(ToDo.QuestAvailability) == "table" then
    local ok, quest = pcall(questieDB.GetQuest, questID)
    repeatable = ok and type(quest) == "table"
      and ToDo.QuestAvailability.IsRepeatableQuest(quest) == true
  end
  if not repeatable then return end
  local game = ToDo.Ports.Get("wow")
  local questLog = type(game) == "table" and game.C_QuestLog
  local isFlagged = type(questLog) == "table" and questLog.IsQuestFlaggedCompleted
  if type(isFlagged) == "function" then
    local ok, flagged = pcall(isFlagged, questID)
    if ok and flagged == true then return end
  end
  ObservedTurnIns()[questID] = true
end
ToDo.ObservedTurnIns = ObservedTurnIns

-- Recipe definitions are shared by every character on this client; learned
-- recipes are saved per character. Both come from opened profession windows.
local function ApplyRecipeState()
  local recipes = ToDo.RecipeCatalog
  if type(recipes) ~= "table" or type(db) ~= "table" then
    return
  end
  recipes.Set(type(db.recipeCatalog) == "table" and db.recipeCatalog or {})
  local saved = type(db.characterRecipes) == "table" and db.characterRecipes[CharacterKey()]
  recipes.SetCharacter({ knownRecipes = type(saved) == "table" and saved.known or nil })
end

local function CaptureOpenTradeSkill(trigger)
  local recipes, game = ToDo.RecipeCatalog, ToDo.Ports.Get("wow")
  if type(db) ~= "table" or type(recipes) ~= "table" then return false end
  local captured, reason = recipes.ReadOpenTradeSkill(game)
  if type(captured) ~= "table" then
    ToDo.LogDiagnostic("Recipe capture", tostring(trigger) .. ": " .. tostring(reason))
    return false
  end
  local previous = recipes.Normalize(db.recipeCatalog)
  db.recipeCatalog = recipes.Merge(db.recipeCatalog, captured.recipes)
  db.characterRecipes = type(db.characterRecipes) == "table" and db.characterRecipes or {}
  local key = CharacterKey()
  local saved = type(db.characterRecipes[key]) == "table" and db.characterRecipes[key] or {}
  saved.known = type(saved.known) == "table" and saved.known or {}
  db.characterRecipes[key] = saved
  local changedItems, changedCount = {}, 0
  for recipeID, recipe in pairs(recipes.Normalize(captured.recipes)) do
    local learned = captured.known[recipeID] == true or nil
    local before = previous[recipeID]
    if saved.known[recipeID] ~= learned or not before
      or recipes.Signature(before) ~= recipes.Signature(recipe) then
      if not changedItems[recipe.outputItemID] then changedCount = changedCount + 1 end
      changedItems[recipe.outputItemID] = true
    end
    saved.known[recipeID] = learned
  end
  ApplyRecipeState()
  if changedCount == 0 then return false end
  local snapshot = ToDo.RoutePlannerInputSnapshot.Get()
  local routeChanged = ToDo.RouteActionIntegration.ReferencesChangedItems(changedItems, snapshot)
  ToDo.LogDiagnostic("Recipe capture", string.format(
    "%s: %s recipes changed for %d item(s)%s.", tostring(trigger),
    tostring(captured.professionName or "profession"), changedCount,
    routeChanged and "; loaded tasks use these items" or "; route unchanged"))
  if routeChanged then
    for _, sourceKey in ipairs({ "questObjectives", "pvpQuests", "availableQuests" }) do
      ToDo.RouteSourceCache.values[sourceKey] = nil
    end
    ToDo.RouteStaleness.MarkForCurrentRoute(
      "Recipes for items used by loaded tasks changed.", trigger)
  end
  return true
end
ToDo.CaptureOpenTradeSkill = CaptureOpenTradeSkill

local function FlightPathProfile()
  local profileDB = type(FlowUpPlannerDB) == "table" and FlowUpPlannerDB
    or type(db) == "table" and db or {}
  profileDB.flightPathKnowledge = type(profileDB.flightPathKnowledge) == "table"
    and profileDB.flightPathKnowledge or {}
  local key = CharacterKey()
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
    or message:match("^Refresh timer fired") then
    return
  end
  if ToDo.RouteEventTraceState.active and trigger ~= "Route trace"
    and not (trigger == "Route rebuild" and message:match("^Started %("))
    and not (trigger == "Route evaluation" and message:match("^Started "))
    and trigger ~= "Route build error"
    and not tostring(trigger):lower():find("error", 1, true)
    and not message:match("^Route not rebuilt %(route data unavailable%)")
    and trigger ~= "Route incumbent"
    and trigger ~= "Hub-to-hub model"
    and trigger ~= "Route ordering timing"
    and trigger ~= "Task list ordering"
    and trigger ~= "Route display timing"
    and trigger ~= "Goal search timing"
    and trigger ~= "Goal search dead end"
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
    TAXIMAP_OPENED = "Flight map opened",
    TAXI_NODE_STATUS_CHANGED = "Flight path status changed",
    BAG_UPDATE_DELAYED = "Bag contents changed",
    QUEST_LOG_UPDATE = "Quest log changed",
    ["Quest objectives and turn-ins"] = "Quest objectives and turn-ins",
    ["PvP quests"] = "PvP quests",
    ["Flight paths"] = "Flight paths",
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
    for messageLine in (line .. "\n"):gmatch("(.-)\n") do
      diagnosticChatFrame:AddMessage("|cff66ccffToDoTracker|r " .. messageLine)
    end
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

function ToDo.RouteEventTraceState.CaptureBagInventory(itemIDs)
  return ToDo.CharacterSnapshot.ReadBagItems(ToDo.Ports.Get("wow"), itemIDs)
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
    taskListRefresh = trace.taskListRefresh,
    phases = trace.phases,
    sourceTimings = {},
    timings = {
      event = eventDuration,
      render = trace.renderMs,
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
  return changed, diff, reason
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

function ToDo.RouteSourceCache.CopyFields(value)
  if type(value) ~= "table" then return value end
  local copy = {}
  for key, item in pairs(value) do copy[key] = item end
  return copy
end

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

-- Source location lists are built once during collection and never mutated by
-- route state, so route copies share them instead of deep-copying thousands of
-- spawn points on every route publication.
local STATIC_ROUTE_FIELDS = {
  points = true,
  routeCandidates = true,
  mobXPTargets = true,
}

function ToDo.RouteSourceCache.CloneRoute(value, seen)
  if type(value) ~= "table" then return value end
  if Number(value.c) and Number(value.x) and Number(value.y) then return value end
  seen = seen or {}
  if seen[value] then return seen[value] end
  local copy = {}
  seen[value] = copy
  for key, item in pairs(value) do
    copy[key] = STATIC_ROUTE_FIELDS[key] and item
      or ToDo.RouteSourceCache.CloneRoute(item, seen)
  end
  return copy
end

ToDo.RoutePlannerInputSnapshot = type(ToDo.RoutePlannerInputSnapshot) == "table"
  and ToDo.RoutePlannerInputSnapshot or {}

function ToDo.EnsureTaskListMovementEvents()
  local state = ToDo._nearestTaskListState
  if type(state) ~= "table" then
    state = {}
    ToDo._nearestTaskListState = state
  end
  if state.movementEventsRegistered then return true end
  local failures = ToDo.Ports.RegisterEvents({
    "PLAYER_STARTED_MOVING", "PLAYER_STOPPED_MOVING",
  }, ToDo.HandleAddonEvent)
  if #failures > 0 then
    local reason = tostring(failures[1].error or "Movement event registration failed.")
    if type(ToDo.LogDiagnostic) == "function" then
      ToDo.LogDiagnostic("Event registration",
        "Task-list movement events unavailable: " .. reason)
    end
    return false, reason
  end
  state.movementEventsRegistered = true
  return true
end

function ToDo.RoutePlannerInputSnapshot.EnsureBagUpdateEventRegistered()
  local service = ToDo.RoutePlannerInputSnapshot
  if service.bagUpdateEventRegistered then return true end
  if type(ToDo.Ports) ~= "table" or type(ToDo.Ports.RegisterEvents) ~= "function"
    or type(ToDo.HandleAddonEvent) ~= "function" then
    local reason = "The bag update event cannot be registered yet."
    if type(ToDo.LogDiagnostic) == "function" then
      ToDo.LogDiagnostic("Event registration", reason)
    end
    return false, reason
  end
  local failures = ToDo.Ports.RegisterEvents(
    { "BAG_UPDATE_DELAYED" }, ToDo.HandleAddonEvent)
  if #failures > 0 then
    local failure = failures[1]
    local reason = tostring(failure.error or "The bag update event was rejected.")
    if type(ToDo.LogDiagnostic) == "function" then
      ToDo.LogDiagnostic("Event registration",
        "BAG_UPDATE_DELAYED unavailable: " .. reason)
    end
    return false, reason
  end
  service.bagUpdateEventRegistered = true
  return true
end

function ToDo.RoutePlannerInputSnapshot.Set(snapshot, notify, timings)
  if type(snapshot) ~= "table" or type(snapshot.tasks) ~= "table" then
    return nil, "A planner input snapshot with a task list is required."
  end
  local publishStartedAt = type(timings) == "table"
    and ToDo.RouteEventTraceState.NowMilliseconds()
  -- Set takes ownership. Callers must publish a new root and never mutate it afterward.
  local current = snapshot
  ToDo.RoutePlannerInputSnapshot.current = current
  if type(timings) == "table" then
    timings.publishMs = ToDo.RouteEventTraceState.NowMilliseconds() - publishStartedAt
  end
  ToDo.RoutePlannerInputSnapshot.revision =
    (ToDo.RoutePlannerInputSnapshot.revision or 0) + 1
  ToDo.RoutePlannerInputSnapshot.staleReason = nil
  if type(ToDo.QuestItemKeepIndex) == "function" then
    ToDo.QuestItemKeepIndex()
  end
  if not activePlannerInputSnapshotJob then
    ToDo.RoutePlannerInputSnapshot.EnsureBagUpdateEventRegistered()
  end
  if notify == true then
    local explorer = ToDo.TaskExplorer
    if type(explorer) == "table"
      and type(explorer.UsePlannerInputSnapshot) == "function" then
      local renderStartedAt = type(timings) == "table"
        and ToDo.RouteEventTraceState.NowMilliseconds()
      explorer.UsePlannerInputSnapshot(current, timings)
      if type(timings) == "table" then
        timings.explorerMs =
          ToDo.RouteEventTraceState.NowMilliseconds() - renderStartedAt
      end
    end
  end
  return current
end

function ToDo.RoutePlannerInputSnapshot.Get()
  return ToDo.RoutePlannerInputSnapshot.current
end

function ToDo.RoutePlannerInputSnapshot.Invalidate(reason)
  ToDo.RoutePlannerInputSnapshot.current = nil
  ToDo.RoutePlannerInputSnapshot.reason = reason
end

function ToDo.RoutePlannerInputSnapshot.MarkStale(reason)
  if type(ToDo.RoutePlannerInputSnapshot.current) ~= "table"
    or ToDo.RoutePlannerInputSnapshot.staleReason then
    return false
  end
  ToDo.RoutePlannerInputSnapshot.staleReason =
    type(reason) == "string" and reason ~= "" and reason
      or "Planner inputs changed. Reload Target Goals."
  return true
end

function ToDo.RouteSourceCache.Get(key, refreshSources, source, collect, summarize, variant)
  local values = ToDo.RouteSourceCache.values
  local refresh = values[key] == nil or values[key].variant ~= variant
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
    data.variant = variant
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
ToDo.FlightPathKnowledge.GetProfile = FlightPathProfile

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
          node.continentID = node.continentID or mapID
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
  local taskLevels, taskLevelErrors = {}, {}
  local flightPaths = ToDo.FlightPathKnowledge
  if type(flightPaths.ReconcileTaskLevels) == "function" then
    taskLevels, taskLevelErrors =
      flightPaths.ReconcileTaskLevels(profile, nodes)
  end
  local rows = {}
  for _, node in ipairs(nodes) do
    local statusLabel = node.status == "discovered" and "Discovered"
      or node.status == "notDiscovered" and "Not discovered" or "Unknown"
    local row = {
      id = node.nodeID,
      continentID = node.continentID,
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
    if node.status == "notDiscovered" then
      local key = tostring(node.nodeID)
      row.taskLevel = taskLevels[key]
      row.taskLevelError = taskLevelErrors[key]
      row.characterState = row.taskLevel ~= nil
        and string.format("%s | Danger level %d", statusLabel, row.taskLevel)
        or statusLabel .. " | Danger level unavailable"
    end
    rows[#rows + 1] = row
  end
  return rows
end

function ToDo.FlightPathKnowledge.RefreshCapturedTaxiFactions(profile)
  if type(profile) ~= "table" or type(profile.continents) ~= "table" then return end
  local game = ToDo.Ports.Get("wow")
  local taxiMap = type(game) == "table" and game.C_TaxiMap
  if type(taxiMap) ~= "table" or type(taxiMap.GetTaxiNodesForMap) ~= "function" then
    return
  end

  local captured = {}
  local mapIDs = {}
  for continentID, continentData in pairs(profile.continents) do
    local mapID = tonumber(continentID)
    if mapID then mapIDs[mapID] = true end
    for _, snapshot in pairs(type(continentData) == "table"
      and continentData.masters or {}) do
      if type(snapshot) == "table" then
        for nodeID in pairs(type(snapshot.states) == "table" and snapshot.states or {}) do
          captured[tostring(nodeID)] = true
        end
        for nodeID in pairs(type(snapshot.nodes) == "table" and snapshot.nodes or {}) do
          captured[tostring(nodeID)] = true
        end
      end
    end
  end

  local factions = {}
  for mapID in pairs(mapIDs) do
    local ok, rows = pcall(taxiMap.GetTaxiNodesForMap, mapID)
    if ok and type(rows) == "table" then
      for _, row in ipairs(rows) do
        if type(row) == "table" and row.nodeID ~= nil
          and captured[tostring(row.nodeID)] and row.faction ~= nil then
          factions[tostring(row.nodeID)] = row.faction
        end
      end
    end
  end

  for _, continentData in pairs(profile.continents) do
    for _, snapshot in pairs(type(continentData) == "table"
      and continentData.masters or {}) do
      if type(snapshot) == "table" then
        snapshot.nodes = type(snapshot.nodes) == "table" and snapshot.nodes or {}
        for nodeKey in pairs(type(snapshot.states) == "table" and snapshot.states or {}) do
          local faction = factions[tostring(nodeKey)]
          if faction ~= nil then
            local metadata = type(snapshot.nodes[nodeKey]) == "table"
              and snapshot.nodes[nodeKey] or { locations = {} }
            metadata.faction = faction
            snapshot.nodes[nodeKey] = metadata
          end
        end
      end
    end
  end
end

function ToDo.FlightPathKnowledge.GetSnapshot()
  local profile = FlightPathProfile()
  ToDo.FlightPathKnowledge.RefreshCapturedTaxiFactions(profile)
  local rows, snapshotError = ToDo.FlightPathKnowledge.BuildSnapshot(profile)
  if not rows then return nil, snapshotError end
  return rows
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

local function FindMapWiseLocationForCapturedNode(nodeID, capturedNode)
  local api = ToDo.Ports.Get("mapwise")
  local routeData = ToDo.FlightPathKnowledge.GetRouteData(api)
  if type(routeData) ~= "table" then return nil, "MapWise route nodes are unavailable." end
  local routeNode = routeData.nodes[nodeID] or routeData.nodes[tonumber(nodeID)]
  local name = type(capturedNode) == "table" and capturedNode.name
  if type(routeNode) == "table" and type(routeNode.n) == "string" then
    name = routeNode.n
  end
  if type(name) ~= "string" or name == "" then
    return nil, "MapWise has no name for captured taxi node " .. tostring(nodeID) .. "."
  end
  local catalog = type(api.Data) == "table" and api.Data.records
  if type(catalog) ~= "table" then
    return nil, "MapWise's mapped-place catalog is unavailable."
  end

  local wantedFull = name:lower():gsub("[^%w]", "")
  local baseName = name:match("^(.-),") or name
  local wantedName = baseName:lower():gsub("[^%w]", "")
  for _, record in ipairs(catalog) do
    if type(record) == "table" and type(record.services) == "table" then
      local flightMaster = false
      for _, service in ipairs(record.services) do
        if service == "flightmaster" then flightMaster = true; break end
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
  return nil, "MapWise has no mapped flight-master position for " .. name .. "."
end

function ToDo.FlightPathKnowledge.FindMapLocation(nodeID, profileOverride)
  if nodeID == nil then return nil, "A taxi node ID is required." end

  local profile = type(profileOverride) == "table" and profileOverride or FlightPathProfile()
  local routeData = ToDo.FlightPathKnowledge.GetRouteData()
  local _, capturedNodes = CapturedTaxiNodes(profile,
    type(routeData) == "table" and routeData.nodes)
  local captured = capturedNodes[tostring(nodeID)]
  if type(captured) ~= "table" then
    return nil, "Taxi node was not captured from a flight master."
  end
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

  local mapped, mappedError =
    FindMapWiseLocationForCapturedNode(nodeID, captured)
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
    return false, 0, 0, false, {}, {}
  end
  local stateEnum = type(game.Enum) == "table" and game.Enum.FlightPathState or nil
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local changed, masterStatusChanged = false, false
  local seenOrigins = {}
  local mapScans, snapshots, originSamples, addedNodeIDs = 0, 0, {}, {}
  local knownNodeIDs = {}
  for nodeID in pairs(profile.nodes) do
    knownNodeIDs[tostring(nodeID)] = true
  end
  for _, continentData in pairs(profile.continents) do
    for _, snapshot in pairs(type(continentData) == "table"
        and continentData.masters or {}) do
      for nodeID in pairs(type(snapshot) == "table" and snapshot.nodes or {}) do
        knownNodeIDs[tostring(nodeID)] = true
      end
    end
  end
  local currentTaxiMapID, currentTaxiSlot = ToDo.FlightPathKnowledge.CurrentTaxiMapSlot()
  -- The client builds row positions from Vector2DMixin in this file's
  -- environment; without it every map with rows fails.
  if type(getfenv) ~= "function"
    or type(rawget(getfenv(1), "Vector2DMixin")) ~= "table" then
    ToDo.FlightPathKnowledge.EnsureSharedMapVectors(game)
  end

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
            if not knownNodeIDs[nodeKey] then
              addedNodeIDs[#addedNodeIDs + 1] = node.nodeID
              knownNodeIDs[nodeKey] = true
            end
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
    newNodeCount = #addedNodeIDs,
  })
  return changed, mapScans, snapshots, masterStatusChanged, originSamples, addedNodeIDs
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
    return nil, "No captured map location is available."
  end

  local game = ToDo.Ports.Get("wow")
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapAPI) ~= "table" or type(mapAPI.GetMapInfoAtPosition) ~= "function" then
    return nil, "WoW could not validate the taxi-node map coordinates."
  end
  local geometry = ToDo.WorldContext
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

ToDo.FlightPathKnowledge.ReconcileTaskLevels = function(profile, nodes)
  if type(nodes) ~= "table" then
    local routeData = ToDo.FlightPathKnowledge.GetRouteData()
    nodes = CapturedTaxiNodes(type(profile) == "table" and profile
      or FlightPathProfile(), type(routeData) == "table" and routeData.nodes)
  end
  local taskLevels, taskLevelErrors = {}, {}
  local locations, nodeKeys = {}, {}
  for _, node in ipairs(nodes or {}) do
    if type(node) == "table" and node.status == "notDiscovered" then
      local key = tostring(node.nodeID)
      local locationOK, location, locationError = pcall(
        ToDo.FlightPathKnowledge.FindMapLocation, node.nodeID, profile)
      if not locationOK then
        taskLevelErrors[key] =
          "Could not resolve a captured flight-master location: " .. tostring(location)
      elseif type(location) ~= "table" then
        taskLevelErrors[key] = tostring(locationError
          or "No captured location is available for the flight master.")
      else
        local mapID = tonumber(location.mapID)
        local x, y = tonumber(location.x), tonumber(location.y)
        if not Number(mapID) or mapID <= 0 or not Number(x) or x < 0 or x > 1
          or not Number(y) or y < 0 or y > 1 then
          taskLevelErrors[key] =
            "MapWise returned invalid coordinates for the flight master."
        else
          locations[#locations + 1] = {
            mapID = mapID,
            x = x * 100,
            y = y * 100,
          }
          nodeKeys[#nodeKeys + 1] = key
        end
      end
    end
  end
  if #locations == 0 then return taskLevels, taskLevelErrors end

  local game = ToDo.Ports.Get("wow")
  local faction
  if type(game) == "table" and type(game.UnitFactionGroup) == "function" then
    local factionOK, currentFaction = pcall(game.UnitFactionGroup, "player")
    if factionOK then faction = currentFaction end
  end
  if faction ~= "Alliance" and faction ~= "Horde" then
    for _, key in ipairs(nodeKeys) do
      taskLevelErrors[key] =
        "The player's faction is unavailable for flight-master danger-level lookup."
    end
    return taskLevels, taskLevelErrors
  end

  local sources = ToDo.QuestieSources
  if type(sources) ~= "table"
    or type(sources.NearestEnemyNPCLevels) ~= "function" then
    for _, key in ipairs(nodeKeys) do
      taskLevelErrors[key] =
        "Questie nearby enemy NPC-level lookup is unavailable."
    end
    return taskLevels, taskLevelErrors
  end

  local lookupOK, levels, reasons =
    pcall(sources.NearestEnemyNPCLevels, locations, faction)
  if not lookupOK or type(levels) ~= "table" then
    local reason = lookupOK and reasons
      or "Questie nearby enemy NPC-level lookup failed: " .. tostring(levels)
    for _, key in ipairs(nodeKeys) do
      taskLevelErrors[key] = tostring(reason
        or "Questie could not resolve nearby enemy NPC levels.")
    end
    return taskLevels, taskLevelErrors
  end

  for index, key in ipairs(nodeKeys) do
    local level = tonumber(levels[index])
    if Number(level) and level >= 0 and level <= 60 then
      taskLevels[key] = level
    else
      taskLevelErrors[key] = type(reasons) == "table" and reasons[index]
        or "Questie could not resolve a nearby enemy NPC level for this flight master."
    end
  end
  return taskLevels, taskLevelErrors
end

local function CollectFlightPathStops(_, includeDisabled, includeAllStatuses, profileOverride)
  if not includeDisabled and not FlightPathsEnabled() then
    FlightPathLog("flightpath-build-skipped", { reason = "source disabled" })
    return {}, 0, nil, {}
  end

  local profile = type(profileOverride) == "table" and profileOverride or FlightPathProfile()
  local _, appliedSnapshots, taxiReachable, taxiUnreachable = ApplyTaxiMapSnapshots(profile)
  local routeData = ToDo.FlightPathKnowledge.GetRouteData()
  local taxiNodes = CapturedTaxiNodes(profile,
    type(routeData) == "table" and routeData.nodes)
  local taskLevels, taskLevelErrors =
    ToDo.FlightPathKnowledge.ReconcileTaskLevels(profile, taxiNodes)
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
    or ToDo.GoalFilters.IsEnabled("flightPathsUndiscovered")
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
              local key = tostring(nodeID)
              local taskLevel = taskLevels[key]
              if taskLevel ~= nil then
                stops[#stops + 1] = {
                  kind = "flightPath",
                  sourceKind = "flightPath",
                  flightPathID = nodeID,
                  flightPathStatus = "undiscovered",
                  questTitle = node.name or "Flight path",
                  objectiveText = "Discover flight path",
                  details = {
                    "A captured flight-master snapshot reports this node as unreachable.",
                    string.format("Nearest hostile NPC maximum level: %d.", taskLevel),
                  },
                  points = { point },
                  taskLevel = taskLevel,
                }
                FlightPathLogSample(taskSamples, tostring(nodeID) .. ":" .. tostring(node.name or "?") ..
                  ":" .. tostring(node.source))
              else
                missing = missing + 1
                AddUnmapped(unmapped, "Flight paths",
                  node.name or ("Flight path #" .. tostring(nodeID)),
                  taskLevelErrors[key]
                    or "The flight master's danger level could not be resolved.", {
                    kind = "flightPath",
                    flightPathID = nodeID,
                    flightPathStatus = "undiscovered",
                    questTitle = node.name or "Flight path",
                    objectiveText = "Discover flight path",
                  })
              end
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
  if not db and type(profileOverride) ~= "table" then
    return false, false, 0, 0, {}, {}
  end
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
  local _, maps, snapshots, masterStatusChanged, currentNodeIDs, addedNodeIDs =
    CaptureTaxiMapSnapshot(profile)
  local appliedStatusChanged = ApplyTaxiMapSnapshots(profile)
  currentNodeIDs = type(currentNodeIDs) == "table" and currentNodeIDs or {}
  addedNodeIDs = type(addedNodeIDs) == "table" and addedNodeIDs or {}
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
    newNodeCount = #addedNodeIDs,
  })
  -- Task Explorer displays a snapshot and does not subscribe to route events.
  local explorer = ToDo.TaskExplorer
  if (changed or #addedNodeIDs > 0) and type(explorer) == "table"
    and type(explorer.Refresh) == "function" then
    explorer.Refresh()
  end
  return changed, taxiMapAPI, snapshots, 0, currentNodeIDs, addedNodeIDs
end

ToDo.FlightPathKnowledge.CaptureForProfile = function(profile, trigger, eventInfo)
  return CaptureFlightPathDialog(profile, trigger, eventInfo)
end

local function CollectClassSkillStops(api, progress, sourceDB, projectedState)
  local questieSources = ToDo.QuestieSources
  if type(questieSources) ~= "table"
    or type(questieSources.CollectClassSkillStops) ~= "function" then
    return {}, 0, "QuestieDB class-trainer search is unavailable.", {}
  end
  return questieSources.CollectClassSkillStops(api, sourceDB or db,
    type(progress) == "function" and progress or YieldRouteBuild, projectedState)
end

-- Choices among mutually exclusive quests are saved per character as
-- questID -> sequence number; the latest choice in a group wins.
local function ExclusiveQuestChoices(settings, create)
  if type(settings) ~= "table" then return nil end
  if create and type(settings.exclusiveQuestChoices) ~= "table" then
    settings.exclusiveQuestChoices = {}
  end
  local all = settings.exclusiveQuestChoices
  if type(all) ~= "table" then return nil end
  local key = CharacterKey()
  if create and type(all[key]) ~= "table" then all[key] = {} end
  return type(all[key]) == "table" and all[key] or nil
end

ToDo.AvailableQuest.ChooseExclusiveQuest = function(questID)
  questID = tonumber(questID)
  if not db or not Number(questID) or questID <= 0 or questID ~= math.floor(questID) then
    return false, "A valid quest ID is required."
  end
  local choices = ExclusiveQuestChoices(db, true)
  local latest = 0
  for _, sequence in pairs(choices) do latest = math.max(latest, tonumber(sequence) or 0) end
  choices[tostring(questID)] = nil
  choices[questID] = latest + 1
  if type(ToDo.RouteSourceCache) == "table" then
    ToDo.RouteSourceCache.Queue({ availableQuests = true })
  end
  if InvalidateSourceTaskCounts then InvalidateSourceTaskCounts() end
  MarkBlacklistInputsDirty("Quest choice changed. Reload tasks, then build a new route.",
    "Exclusive quest chosen")
  return true
end

-- Mutually exclusive quests cannot all be done, so each group keeps one
-- pickup: the character's latest choice, else the starter nearest the player.
-- The kept pickup lists the others so the choice can be switched.
local function ApplyExclusiveQuestChoices(stops, getQuest, settings)
  local byQuest, questIDs = {}, {}
  for _, stop in ipairs(stops) do
    if not byQuest[stop.questID] then
      byQuest[stop.questID] = stop
      questIDs[#questIDs + 1] = stop.questID
    end
  end
  local groups = ToDo.QuestAvailability.ExclusiveGroups(questIDs, getQuest)
  if #groups == 0 then return stops, nil, {} end
  local choices = ExclusiveQuestChoices(settings) or {}
  local origin
  local world = ToDo.WorldContext
  local originSource = type(world) == "table" and (world.RouteOrigin or world.Player)
  if type(originSource) == "function" then
    local ok, point = pcall(originSource)
    origin = ok and type(point) == "table" and Number(point.c) and point or nil
  end
  local function distance(stop)
    local best = math.huge
    for _, point in ipairs(origin and stop.points or {}) do
      if point.c == origin.c and Number(point.x) and Number(point.y) then
        best = math.min(best, math.sqrt((point.x - origin.x) ^ 2 + (point.y - origin.y) ^ 2))
      end
    end
    return best, true
  end
  local dropped, notes, alternativeStops = {}, {}, {}
  for _, group in ipairs(groups) do
    local chosen, chosenSequence
    for _, questID in ipairs(group) do
      local sequence = tonumber(choices[questID] or choices[tostring(questID)])
      if sequence and (not chosenSequence or sequence > chosenSequence) then
        chosen, chosenSequence = questID, sequence
      end
    end
    if not chosen then
      local nearest
      for _, questID in ipairs(group) do
        local questDistance = distance(byQuest[questID])
        if not chosen or questDistance < nearest then chosen, nearest = questID, questDistance end
      end
    end
    local stop = byQuest[chosen]
    stop.exclusiveAutoPicked = chosenSequence == nil or nil
    stop.exclusiveAlternatives = {}
    local others = {}
    for _, questID in ipairs(group) do
      if questID ~= chosen then
        dropped[questID] = true
        local alternative = byQuest[questID]
        alternative.exclusiveAlternative = true
        alternative.exclusiveWithQuestID = chosen
        alternative.exclusiveAlternatives = {
          { questID = chosen, questTitle = stop.questTitle },
        }
        alternativeStops[#alternativeStops + 1] = alternative
        stop.exclusiveAlternatives[#stop.exclusiveAlternatives + 1] = {
          questID = questID, questTitle = byQuest[questID].questTitle,
        }
        others[#others + 1] = tostring(byQuest[questID].questTitle) .. " #" .. tostring(questID)
      end
    end
    if #notes < 3 then
      notes[#notes + 1] = string.format("%s #%d (%s) over %s", tostring(stop.questTitle), chosen,
        chosenSequence and "your choice" or "nearest", table.concat(others, ", "))
    end
  end
  local kept = {}
  for _, stop in ipairs(stops) do
    if not dropped[stop.questID] then kept[#kept + 1] = stop end
  end
  return kept, string.format(
    "Planning one quest from each of %d mutually exclusive group(s): %s%s."
      .. " Right-click a quest pickup to do another instead.",
    #groups, table.concat(notes, "; "), #groups > #notes and "; ..." or ""),
    alternativeStops
end
ToDo.AvailableQuest.ApplyExclusiveQuestChoices = ApplyExclusiveQuestChoices

ToDo.AvailableQuest.CollectStops = function(api, progress, includeDiagnostics,
  selectedCategories, profileLabel, routeSettings, projection, maximumQuestLevel)
  routeSettings = routeSettings or db
  if type(routeSettings) ~= "table" then
    return {}, {}, "Available-quest settings are unavailable."
  end
  if projection == nil then
    -- ToDo Tracker's own availability, never Questie's settings-filtered list.
    local _, capturedState, capturedAvailability, captureError =
      ToDo.AvailableQuest.CaptureProjection()
    if not capturedState then return {}, {}, captureError end
    projection = { state = capturedState, availability = capturedAvailability }
  end
  local projectedState = type(projection) == "table" and projection.state
  local projectedAvailability = type(projection) == "table" and projection.availability
  if type(projectedState) ~= "table"
    or type(projectedAvailability) ~= "table"
    or type(projectedAvailability.questIDs) ~= "table" then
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
    located = 0,
    unlocated = 0,
    withoutStarter = 0,
    candidateCount = 0,
    categoryCounts = { npc = 0, mobDrops = 0, other = 0, bookQuests = 0 },
    excludedByLevel = 0,
    unclassifiedBookQuests = 0,
    excludedBookQuests = 0,
    locationsChecked = false,
    diagnostics = includeDiagnostics and {} or nil,
    diagnosticsOmitted = 0,
    mode = "Task candidates",
    exclusiveAlternativeStops = {},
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
  local geometry = ToDo.WorldContext
  if type(geometry) ~= "table" or type(geometry.World) ~= "function" then
    return {}, stats,
      "ToDo Tracker world coordinates are unavailable for available quest starters."
  end

  local zoneDB, questieDB = ToDo.AvailableQuest.QuestieModules()
  if type(zoneDB) ~= "table"
    or type(questieDB) ~= "table" or type(questieDB.GetQuest) ~= "function"
    or type(questieDB.GetNPC) ~= "function" or type(questieDB.GetObject) ~= "function"
    or type(questieDB.GetItem) ~= "function" then
    return {}, stats, "QuestieDB available-quest starter data is unavailable."
  end
  local function isRepeatableQuest(questID)
    if type(questieDB.IsRepeatable) == "function" then
      local isRepeatable = questieDB.IsRepeatable(questID)
      if isRepeatable ~= nil then return isRepeatable == true end
    end
    return ToDo.QuestAvailability.IsRepeatableQuest(questieDB.GetQuest(questID))
  end

  local candidateListStartedAt = profiling and profileClock() or nil
  local candidateListMs = 0
  local questIDs, seenQuestIDs = {}, {}
  local blacklist = routeSettings.availableQuestBlacklist
  for _, questID in ipairs(projectedAvailability.questIDs) do
    questID = tonumber(questID)
    questID = Number(questID) and questID > 0 and math.floor(questID) or nil
    -- Goal discovery's IDs already passed the repeatable rule, including its
    -- allowance for required (often repeatable) child quests.
    if questID and not seenQuestIDs[questID]
      and (projection.repeatableChecked or not isRepeatableQuest(questID))
      and not (type(blacklist) == "table"
        and (blacklist[questID] or blacklist[tostring(questID)])) then
      seenQuestIDs[questID] = true
      questIDs[#questIDs + 1] = questID
    end
  end
  table.sort(questIDs)
  if candidateListStartedAt then
    candidateListMs = profileClock() - candidateListStartedAt
  end
  stats.candidateCount = #questIDs
  reportProfile("Candidate ID scan and sort", candidateListMs,
    string.format("%d candidate quests", #questIDs))

  local playerFaction = type(projectedState) == "table" and projectedState.faction
  if not playerFaction and type(game.UnitFactionGroup) == "function" then
    playerFaction = game.UnitFactionGroup("player")
  end
  local function addWorldPoint(points, category, areaID, x, y, starterName, diagnostic,
    sourceLabel, targetName, entityType, starterItemID)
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
      point.locationEntityType = entityType
      if type(targetName) == "string" and targetName ~= "" then
        point.targetName = targetName
      end
      if starterItemID then point.questStarterItemID = starterItemID end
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
    category, isNPC, entityType, starterItemID)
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
                    local before = #points
                    addWorldPoint(points, category, location[1], location[2], location[3], starterName,
                      diagnostic, sourceLabel, targetName, entityType, starterItemID)
                    if #points > before then
                      -- The starter (or the mob dropping its item) is inside
                      -- the dungeon; this is only its entrance.
                      ToDo.QuestieSources.MarkDungeonEntrance(points[#points].point, areaID)
                    end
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
              diagnostic, sourceLabel, targetName, entityType, starterItemID)
          end
        end
      end
    end
    if not hadCoordinates then
      addReason(diagnostic, sourceLabel .. ": starter record has no coordinates")
    end
    return hadCoordinates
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

  local pickupProvider
  local function incompletePickup(questID, questLevel)
    if questLevel ~= 0 then return false end
    if pickupProvider == nil then
      local lib = ToDo.Ports.Get("questieDB")
      local quests = type(lib) == "table" and lib.Quest
      pickupProvider = type(quests) == "table"
        and type(quests.GetAllIds) == "function" and type(quests.GetAll) == "function"
        and ToDo.QuestAvailability.FromQuestie(questieDB, lib) or false
    end
    local record = pickupProvider and pickupProvider:GetQuest(questID)
    return record and record.incompletePickup == true
  end

  local starterResolutionMs, checkpointWaitMs = 0, 0
  local checkpointCount = 0
  local function checkpoint(index)
    if index % 24 ~= 0 then return end
    if type(progress) == "function" then
      progress()
    else
      local waitStartedAt = profiling and profileClock() or nil
      YieldRouteBuild("Finding available quests...")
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
    local questLevel = quest and tonumber(quest.questLevel or quest.level)
    local diagnostic = includeDiagnostics and {
      questID = questID,
      sources = {},
      reasons = {},
      availableQuestCategories = {},
    } or nil
    local function addSource(source)
      if diagnostic and #diagnostic.sources < 12 then
        diagnostic.sources[#diagnostic.sources + 1] = source
      end
    end
    if quest and quest.isHidden == true then
      -- Hidden quests may be present in projected chain IDs; never plan their pickup.
    elseif quest and incompletePickup(questID, questLevel) then
      -- Do not plan a pickup for a placeholder quest.
    elseif quest and maximumQuestLevel
      and ToDo.RouteConstraints.WithinPlanningWindow(questLevel, maximumQuestLevel) == false then
      stats.excludedByLevel = stats.excludedByLevel + 1
    elseif quest then
      local isBookQuest
      local goalCatalog = ToDo.TaskGoalCatalog
      if type(goalCatalog) == "table" and type(goalCatalog.IsBookQuest) == "function" then
        isBookQuest = goalCatalog.IsBookQuest(questID, quest, questieDB)
      end
      if isBookQuest and not categoryEnabled("bookQuests") then
        stats.excludedBookQuests = stats.excludedBookQuests + 1
      end
      local function questStarterCategory(category)
        return isBookQuest == true and "bookQuests" or category
      end
      local points, hadStarter, missingRecord, hadCoordinates = {}, false, false, false
      local starts = type(quest.Starts) == "table" and quest.Starts or {}
      local starterItemIDs, itemStarterUnknown, hasNonNPCStarter = {}, false, false
      if diagnostic then diagnostic.questTitle = quest.name end
      local function addNPC(id, direct, sourceType, category, entityType, starterItemID)
        hadStarter = true
        local sourceLabel = string.format("%s NPC #%s", sourceType, tostring(id))
        addSource(sourceLabel)
        category = questStarterCategory(category)
        if diagnostic and type(category) == "string" then
          diagnostic.availableQuestCategories[category] = true
        end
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
        if npc then
          hadCoordinates = addStarterSpawns(points, npc, direct, diagnostic, sourceLabel,
            category, true, entityType, starterItemID) or hadCoordinates
        end
      end
      local function addObject(id, sourceType, category, starterItemID)
        hadStarter = true
        local sourceLabel = string.format("%s object #%s", sourceType, tostring(id))
        addSource(sourceLabel)
        category = questStarterCategory(category)
        if diagnostic and type(category) == "string" then
          diagnostic.availableQuestCategories[category] = true
        end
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
        if object then
          hadCoordinates = addStarterSpawns(points, object, false, diagnostic, sourceLabel,
            category, false, "object", starterItemID) or hadCoordinates
        end
      end

      for _, itemID in pairs(type(starts.Item) == "table" and starts.Item or {}) do
        local itemSource = "starter item #" .. tostring(itemID)
        local numericID = tonumber(itemID)
        if not Number(numericID) or numericID <= 0 then
          hadStarter = true
          addSource(itemSource)
          addReason(diagnostic, itemSource .. ": invalid item ID")
        else
          local item, failed = getRecord(questieDB.GetItem, numericID)
          if failed then
            hadStarter = true
            itemStarterUnknown = true
            addSource(itemSource)
            missingRecord = true
            addReason(diagnostic, itemSource .. ": QuestieDB record unavailable")
          end
          if item and tonumber(item.startQuest) == questID then
            hadStarter = true
            hasNonNPCStarter = true
            starterItemIDs[#starterItemIDs + 1] = numericID
            addSource(itemSource)
            local hasDropSources = false
            for _, npcID in pairs(type(item.npcDrops) == "table" and item.npcDrops or {}) do
              hasDropSources = true
              addNPC(npcID, false, itemSource .. " drop", "mobDrops", "enemy", numericID)
            end
            for _, objectID in pairs(type(item.objectDrops) == "table" and item.objectDrops or {}) do
              hasDropSources = true
              addObject(objectID, itemSource .. " drop", "other", numericID)
            end
            local hasVendorSources = false
            for _, itemSourceData in pairs(type(item.Sources) == "table" and item.Sources or {}) do
              if type(itemSourceData) == "table" and itemSourceData.Vendor == true then
                hasVendorSources = true
                addNPC(itemSourceData.Id, false, itemSource .. " vendor", "other", "npc",
                  numericID)
              end
            end
            if not hasDropSources and not hasVendorSources then
              addReason(diagnostic, itemSource .. ": no NPC/object drop or faction-available vendor sources in QuestieDB")
            end
          elseif item and item.startQuest == nil then
            hadStarter = true
            itemStarterUnknown = true
            addSource(itemSource)
            addReason(diagnostic, itemSource .. ": item quest-start metadata is unavailable")
          end
        end
      end
      local sharedNPCGivers =
        ToDo.QuestAvailability.SharedNPCGiverIDs(
          starts.NPC, type(quest.Finisher) == "table" and quest.Finisher.NPC)
      local useSharedNPCGiver = #sharedNPCGivers > 0
        and not hasNonNPCStarter and not itemStarterUnknown
      if useSharedNPCGiver then
        for _, npcID in ipairs(sharedNPCGivers) do
          addNPC(npcID, true, "direct", "npc", "npc")
        end
      else
        local objectStarters =
          type(starts.GameObject) == "table" and starts.GameObject or {}
        for _, objectID in pairs(objectStarters) do
          hasNonNPCStarter = true
          addObject(objectID, "direct", "other")
        end
        if not hasNonNPCStarter and not itemStarterUnknown then
          for _, npcID in pairs(type(starts.NPC) == "table" and starts.NPC or {}) do
            addNPC(npcID, true, "direct", "npc", "npc")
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
      local selectedPoints, selectedCategoriesForQuest = {}, {}
      for _, candidate in ipairs(points) do
        local category = candidate.category
        if stats.categoryCounts[category] ~= nil and categoryEnabled(category) then
          selectedPoints[#selectedPoints + 1] = candidate.point
          selectedCategoriesForQuest[category] = true
        end
      end
      for category in pairs(selectedCategoriesForQuest) do
        stats.categoryCounts[category] = stats.categoryCounts[category] + 1
      end
      if isBookQuest == true then selectedCategoriesForQuest.bookQuests = true end
      if PvPQuestStatus(questID) == true then selectedCategoriesForQuest.pvp = true end
      if DungeonQuestStatus(questID) == true then
        selectedCategoriesForQuest.dungeons = true
      end

      if #selectedPoints > 0 then
        if isBookQuest == nil then
          stats.unclassifiedBookQuests = stats.unclassifiedBookQuests + 1
        end
        local questXPBase, questXPLevel
        local questieSources = ToDo.QuestieSources
        if type(questieSources) == "table"
          and type(questieSources.QuestXPReward) == "function" then
          questXPBase, questXPLevel = questieSources.QuestXPReward(questID)
          if not Number(questXPBase) or questXPBase < 0
            or questXPBase ~= math.floor(questXPBase) then
            questXPBase = nil
          end
          if not Number(questXPLevel) or questXPLevel < 1 or questXPLevel > 100
            or questXPLevel ~= math.floor(questXPLevel) then
            questXPLevel = nil
          end
        end
        local questTitle = type(quest.name) == "string" and quest.name ~= ""
          and quest.name or ("Quest #" .. tostring(questID))
        local questObjectiveTexts = type(quest.objectivesText) == "table"
          and quest.objectivesText or nil
        local sameGiver = useSharedNPCGiver
          or not hasNonNPCStarter and not itemStarterUnknown
            and ToDo.QuestAvailability.StartsAndEndsAtSameGiver(quest)
        stops[#stops + 1] = {
          kind = "availableQuest",
          questID = questID,
          questLevel = questLevel,
          questRequiredLevel = tonumber(quest.requiredLevel),
          questXPBase = questXPBase,
          questXPLevel = questXPLevel,
          isDungeonQuest = DungeonQuestStatus(questID),
          isEliteQuest = EliteQuestStatus(questID, questieDB),
          questTitle = questTitle,
          questObjectiveTexts = questObjectiveTexts,
          availableQuestCategories = selectedCategoriesForQuest,
          objectiveText = #starterItemIDs > 0
            and "Collect and use the quest starter item" or "Pick up this quest",
          questStarterItemIDs = #starterItemIDs > 0 and starterItemIDs or nil,
          points = selectedPoints,
          details = { "Quest starter location" },
          sameGiver = sameGiver or nil,
          handInAtStarter = not hasNonNPCStarter and not itemStarterUnknown
            and isRepeatableQuest(questID)
            and sameGiver or nil,
        }
      end

      if diagnostic then
        if PvPQuestStatus(questID) == true then
          diagnostic.availableQuestCategories.pvp = true
        end
        if DungeonQuestStatus(questID) == true then
          diagnostic.availableQuestCategories.dungeons = true
        end
        if not hadStarter then
          diagnostic.status = "NO_STARTER_RECORDS"
        elseif #points == 0 then
          diagnostic.status = missingRecord and "STARTER_RECORD_MISSING"
            or hadCoordinates and "NO_USABLE_COORDINATES" or "NO_STARTER_COORDINATES"
        elseif #selectedPoints == 0 then
          diagnostic.status = "STARTER_CATEGORIES_FILTERED"
          addReason(diagnostic, "All starter categories with usable coordinates are disabled.")
        elseif #selectedPoints > 0 and missingRecord then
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
    local otherElapsed = totalElapsed - candidateListMs - starterResolutionMs - checkpointWaitMs
    reportProfile("Starter lookups and coordinate conversion", starterResolutionMs,
      string.format("%d candidate quests", #questIDs))
    reportProfile("Coroutine checkpoint waits", checkpointWaitMs,
      string.format("%d yields", checkpointCount))
    reportProfile("Other setup and loop overhead", otherElapsed, "remaining collector time")
  end

  local warnings = {}
  local exclusiveProvider = type(projection.provider) == "table" and projection.provider
  if not exclusiveProvider then
    local providerOK, provider = pcall(ToDo.QuestAvailability.FromPorts)
    exclusiveProvider = providerOK and type(provider) == "table" and provider or nil
  end
  if exclusiveProvider then
    stops, warnings[1], stats.exclusiveAlternativeStops =
      ApplyExclusiveQuestChoices(stops, function(questID)
      return exclusiveProvider:GetQuest(questID)
    end, routeSettings)
  else
    warnings[1] = "Quest availability data is unavailable; mutually exclusive quests were not checked."
  end
  stats.locationsChecked = true
  stats.routeable = #stops
  stats.missingRecords = missingRecords
  stats.diagnosticCount = stats.diagnostics and #stats.diagnostics or nil
  if missingRecords > 0 then
    warnings[#warnings + 1] = string.format(
      "Questie could not load starter records for %d available quests.", missingRecords)
  end
  if stats.unclassifiedBookQuests > 0 then
    warnings[#warnings + 1] = string.format(
      "Book-giver status was unavailable for %d available quests; their usual starter filters were applied.",
      stats.unclassifiedBookQuests)
  end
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

local function ClassSkillPreviewDatabase()
  local preview = {}
  for key, value in pairs(db) do preview[key] = value end
  preview.goalFilters = effectiveGoalFilters()
  preview.includeDungeons = preview.goalFilters.includeDungeons
  preview.goalFilters.classSkills = true
  return preview
end

ToDo.ClassSkillTaskCatalog = ToDo.ClassSkillTaskCatalog or {}
ToDo.ClassSkillTaskCatalog.GetCurrentTasks = function()
  if not db then return nil, "Task settings are not initialized." end
  local stops, missing, warning, unmapped =
    CollectClassSkillStops(ToDo.Ports.Get("wow"), function() end,
      ClassSkillPreviewDatabase())
  if type(stops) ~= "table" then
    return nil, warning or "Class-skill task catalog is unavailable."
  end
  return stops, warning, missing, unmapped
end

local function EnumerateSourceTaskCounts(progress)
  local counts, warnings = {}, {}
  local details = {}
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
    else
      warnings.quests = collectError
    end
    local pvpStops, _, pvpCollectError, pvpUnmapped =
      CollectQuestStops(api, pvpObjectiveIDs, pvpTurnInIDs, progress)
    if pvpStops then
      counts.pvpQuests = CountStopsOfKind(pvpStops, "turnin")
        + CountStopsOfKind(pvpStops, "objective")
        + CountStopsOfKind(pvpStops, "dungeonEntry")
        + CountUnmappedSource(pvpUnmapped, "Quest objectives")
        + CountUnmappedSource(pvpUnmapped, "Quest turn-ins")
      details.pvpQuests = {
        objectives = CountStopsOfKind(pvpStops, "objective")
          + CountUnmappedSource(pvpUnmapped, "Quest objectives"),
        dungeonEntries = CountStopsOfKind(pvpStops, "dungeonEntry"),
        turnIns = CountStopsOfKind(pvpStops, "turnin")
          + CountUnmappedSource(pvpUnmapped, "Quest turn-ins"),
      }
    else
      warnings.pvpQuests = pvpCollectError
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
  end

  local flightStops, _, flightWarning, _, flightDataAvailable, flightStatusDetails =
    CollectFlightPathStops(api, true, true)
  if flightDataAvailable then
    counts.flightPathsUndiscovered = flightStatusDetails.undiscovered
    counts.flightPaths = ToDo.GoalFilters.IsEnabled("flightPathsUndiscovered")
      and counts.flightPathsUndiscovered or 0
    details.flightPaths = flightStatusDetails
  end
  if flightWarning then warnings.flightPaths = flightWarning end

  local classSkillStops, classSkillMissing, classSkillWarning, classSkillUnmapped =
    CollectClassSkillStops(api, progress, ClassSkillPreviewDatabase())
  if classSkillStops and not (classSkillWarning
    and #classSkillStops == 0 and classSkillMissing == 0) then
    local count, routeable, unmappedCount =
      CountTaskSourceKind(classSkillStops, classSkillUnmapped, "classSkills")
    counts.classSkills = count
    details.classSkills = { routeable = routeable, unmapped = unmappedCount }
  end
  if classSkillWarning then warnings.classSkills = classSkillWarning end

  local availableStops, availableDetails, availableWarning =
    ToDo.AvailableQuest.CollectStops(api, progress,
      ToDo.AvailableQuest.diagnosticsRequested == true,
      ToDo.AvailableQuest.SelectedCategories())
  counts.availableQuests = #availableStops
  details.availableQuests = availableDetails
  local categoryCounts = availableDetails.categoryCounts or {}
  counts.availableQuestNPC = categoryCounts.npc or 0
  counts.availableQuestMobDrops = categoryCounts.mobDrops or 0
  counts.availableQuestOther = categoryCounts.other or 0
  counts.bookQuests = categoryCounts.bookQuests or 0
  details.availableQuestNPC = { routeable = counts.availableQuestNPC }
  details.availableQuestMobDrops = { routeable = counts.availableQuestMobDrops }
  details.availableQuestOther = { routeable = counts.availableQuestOther }
  details.bookQuests = { routeable = counts.bookQuests }
  if availableWarning then warnings.availableQuests = availableWarning end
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
  local windowOpen = (windows.settingsFrame and windows.settingsFrame:IsShown())
    or (diagnosticsWindow and diagnosticsWindow:IsShown())
  if not db or not windowOpen or (windows.frame and windows.frame.buildingRoute)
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
    local windowVisible = (windows.settingsFrame and windows.settingsFrame:IsShown())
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
    if windows.frame and windows.frame.buildingRoute then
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

local UNREACHABLE_TRAVEL_TIME = ToDo.TravelTimeModel.UNREACHABLE_TRAVEL_TIME
ToDo.RouteProgress.hubTravelModelMessage =
  "Calculating walking, flight, ship, and tram travel times..."
ToDo.RouteProgress.routeOrderMessage = "Building the initial route order and travel-time estimates..."

local function HasWorldPoint(point)
  return type(point) == "table" and Number(point.c) and Number(point.x) and Number(point.y)
end

local function BuildRouteTravelTimeModel(flightPathProfile, forceYield)
  local inputs, captureError = ToDo.WorldContext.CaptureTravel(flightPathProfile)
  if not inputs then return nil, captureError end
  inputs.assumeAllFlightPathsDiscovered = ToDo._headlessRouteBuild == true
    and db and ToDo.RouteSettings.IsOfflineQuestRouteProfile(
      db.offlineQuestPlanProfile)
  inputs.networkCache = ToDo._headlessRouteBuild and ToDo.RouteAnalysis.travelNetworkCache or nil
  inputs.showProgress = not ToDo._headlessRouteBuild
  inputs.setProgress = ToDo.RouteProgress.SetTravelModel
  inputs.clearProgress = ToDo.RouteProgress.ClearTravelModel
  inputs.yield = function(message)
    if not forceYield then
      local timing = windows.frame and windows.frame.goalSearchTiming
      if timing and not timing.finishedAt
        and ToDo.Ports.NowMilliseconds() - timing.sliceStartedAt
          < ToDo.RouteSettings.NormalizeIncrementalWorkBudgetMS(
            db and db.taskListOrderingWorkBudgetMS) then
        return
      end
    end
    YieldRouteBuild(message, forceYield)
  end
  inputs.log = RouteBuildLog
  inputs.nowMilliseconds = ToDo.Ports.NowMilliseconds
  inputs.eventNowMilliseconds = ToDo.RouteEventTraceState.NowMilliseconds
  local model, modelError = ToDo.TravelTimeModel.Build(inputs)
  if not model then return nil, modelError end
  return model.travelTime, nil, model.walkingTime, model.travelPath,
    model.hubMatrixMs, model.closestStopPoint, model.travelTimeForState,
    model.closestStopPointForState, model.distanceSpeedCeiling,
    model.fastestCrossContinentTransitSeconds, model.walkTravelBound
end

ToDo._startTaskListTravelModel = function(snapshot, onStarted, onComplete)
  local context = type(snapshot) == "table" and snapshot.planningContext
  local goalState = type(context) == "table" and context.goalState
  local flightProfile = type(goalState) == "table" and {
    nodes = goalState.flightPathStatuses,
    knownFlightPaths = goalState.knownFlightPaths,
    source = "task-list",
  } or nil
  local job = { completed = false, cancelRequested = false }
  local previousHeadless = ToDo._headlessRouteBuild
  local previousProgress = ToDo._headlessRouteBuildProgress
  ToDo._headlessRouteBuild = true
  local worker = coroutine.create(function()
    return BuildRouteTravelTimeModel(flightProfile, true)
  end)
  local scheduled, resume
  local function finish(travelTime, modelError, walkingTime, travelPath)
    if job.completed then return end
    job.completed = true
    if ToDo._taskListTravelModelJob == job then
      ToDo._taskListTravelModelJob = nil
    end
    ToDo._headlessRouteBuild = previousHeadless
    ToDo._headlessRouteBuildProgress = previousProgress
    onComplete(job, travelTime, modelError, walkingTime, travelPath)
  end
  local function schedule(delay)
    if scheduled or job.completed then return end
    scheduled = true
    local function callback()
      scheduled = false
      resume()
    end
    if ToDo.Ports.After(delay, callback, "task-list travel estimates") == false then
      scheduled = false
      finish(nil, "The client timer API is unavailable.", nil, nil)
    end
  end
  resume = function()
    if job.completed then return end
    local cancelRequested = job.cancelRequested
    local success, travelTime, modelError, walkingTime, travelPath =
      coroutine.resume(worker, cancelRequested)
    if cancelRequested then job.cancelled = true end
    job.cancelRequested = false
    if not success then
      finish(nil, tostring(travelTime), nil, nil)
    elseif coroutine.status(worker) == "dead" then
      finish(travelTime, modelError, walkingTime, travelPath)
    else
      schedule(0.01)
    end
  end
  ToDo._taskListTravelModelJob = job
  if type(onStarted) == "function" then onStarted(job) end
  schedule(0)
  return job
end

-- The third, fifth, and eighth arguments are retired slots kept for positional callers.
local function OrderStops(stops, current, _, travelTimeOverride, _,
    skipProgress, skipHearthstone, _, routeObjective, initialXPState,
    onIncumbent, flightPathProfile, initialProgressLabel)
  routeObjective = routeObjective == nil and db and db.routeObjective or routeObjective
  local normalizedObjective = ToDo.RouteObjective.Normalize(routeObjective)
  if routeObjective ~= nil and normalizedObjective ~= routeObjective then
    return nil, false, nil, "The selected route objective is invalid."
  end
  local projection = ToDo.QuestXPProjection
  local options = {
    routeObjective = normalizedObjective,
    xpState = initialXPState,
    travelTime = travelTimeOverride,
    onIncumbent = onIncumbent,
    initialProgressLabel = initialProgressLabel,
    nowMilliseconds = ToDo.Ports.NowMilliseconds,
    log = RouteBuildLog,
    buildTravelModel = function() return BuildRouteTravelTimeModel(flightPathProfile) end,
  }
  if type(projection) == "table" and type(projection.FromClient) == "function" then
    options.readXPState = function() return projection.FromClient(ToDo.Ports.Get("wow")) end
  end
  if not skipProgress then
    options.timingNowMilliseconds = ToDo.RouteEventTraceState.NowMilliseconds
    options.reportProgress = YieldRouteBuild
    options.setOrderingProgress = ToDo.RouteProgress.SetOrdering
    options.clearOrderingProgress = ToDo.RouteProgress.ClearOrdering
  end
  if not skipHearthstone then
    options.readHearthstone = function()
      local point = db and db.hearthstoneDestination
      local ready, reason = ToDo.HearthstoneAvailability.IsReady(point)
      return point, ready, reason
    end
  end
  return ToDo.RouteOptimizer.OrderStops(stops, current, options)
end

ToDo.RouteOrdering = ToDo.RouteOrdering or {}
ToDo.RouteOrdering.BuildTaskDependencyGraph = function(tasks, isSatisfied)
  local graph = { entries = {}, localRouteKeys = {} }
  local sourceTasks = type(tasks) == "table" and tasks or {}
  isSatisfied = type(isSatisfied) == "function" and isSatisfied
    or function() return false end
  for index, task in ipairs(sourceTasks) do
    if type(task) == "table" and not isSatisfied(task) then
      local entry = { task = task, sourceIndex = index, dependencies = {} }
      graph.entries[#graph.entries + 1] = entry
      if type(task.routeKey) == "string" then
        graph.localRouteKeys[task.routeKey] = true
      end
    end
  end
  for _, entry in ipairs(graph.entries) do
    local seen = {}
    for _, key in ipairs(entry.task.requiredStopKeys or {}) do
      if graph.localRouteKeys[key] and not seen[key] then
        entry.dependencies[#entry.dependencies + 1] = key
        seen[key] = true
      end
    end
  end
  return graph
end

ToDo.RouteOrdering.SortTaskListByEstimate = function(tasks, ordering)
  local rows = type(tasks) == "table" and tasks or {}
  local graph = ToDo.RouteOrdering.BuildTaskDependencyGraph(
    rows, function() return false end)
  local dependentsByRouteKey, dependencyCounts, heap = {}, {}, {}
  local function rank(task)
    local field = ordering == "travel"
      and "estimatedTravelSeconds" or "estimatedTotalSeconds"
    local seconds = tonumber(ToDo.TaskListEstimates.Get(task, field))
    return Number(seconds) and seconds >= 0
      and seconds < UNREACHABLE_TRAVEL_TIME and seconds or math.huge
  end
  local function before(first, second)
    local firstRank, secondRank = rank(first.task), rank(second.task)
    if firstRank ~= secondRank then return firstRank < secondRank end
    local firstIndex = tonumber(ToDo.TaskListEstimates.Get(
      first.task, "_taskListSourceIndex")) or first.sourceIndex
    local secondIndex = tonumber(ToDo.TaskListEstimates.Get(
      second.task, "_taskListSourceIndex")) or second.sourceIndex
    return firstIndex < secondIndex
  end
  local function push(entry)
    local index = #heap + 1
    while index > 1 do
      local parent = math.floor(index / 2)
      if not before(entry, heap[parent]) then break end
      heap[index] = heap[parent]
      index = parent
    end
    heap[index] = entry
  end
  local function pop()
    if #heap == 0 then return nil end
    local first, last = heap[1], table.remove(heap)
    if #heap > 0 then
      local index = 1
      while index * 2 <= #heap do
        local child = index * 2
        if child + 1 <= #heap and before(heap[child + 1], heap[child]) then
          child = child + 1
        end
        if not before(heap[child], last) then break end
        heap[index] = heap[child]
        index = child
      end
      heap[index] = last
    end
    return first
  end
  for _, entry in ipairs(graph.entries) do
    dependencyCounts[entry] = #entry.dependencies
    for _, key in ipairs(entry.dependencies) do
      dependentsByRouteKey[key] = dependentsByRouteKey[key] or {}
      dependentsByRouteKey[key][#dependentsByRouteKey[key] + 1] = entry
    end
    if #entry.dependencies == 0 then push(entry) end
  end
  local ordered, orderedRouteKeys = {}, {}
  while #heap > 0 do
    local entry = pop()
    ordered[#ordered + 1] = entry.task
    local routeKey = entry.task.routeKey
    if type(routeKey) == "string" and not orderedRouteKeys[routeKey] then
      orderedRouteKeys[routeKey] = true
      for _, dependent in ipairs(dependentsByRouteKey[routeKey] or {}) do
        dependencyCounts[dependent] = dependencyCounts[dependent] - 1
        if dependencyCounts[dependent] == 0 then push(dependent) end
      end
    end
  end
  if #ordered ~= #graph.entries then
    return nil, "The task list contains tasks with unsatisfied ordering prerequisites."
  end
  return ordered
end

ToDo.RouteOrdering.CallTravelTime = function(travelTime, from, to)
  if coroutine.running() then
    return true, travelTime(from, to)
  end
  return pcall(travelTime, from, to)
end

local TASK_LIST_NEAREST_POINT_CLUSTER_RADIUS = 500

ToDo.RouteOrdering.EstimateTaskPoint = function(
    task, from, travelTime, onWork, useRepresentativePoints, scorePoint,
    diagnostics)
  if type(task) == "table" and task.noLocation == true then
    local score = type(scorePoint) == "function" and scorePoint(task, from, 0) or 0
    return from, 0, true, score
  end
  local points = {}
  local taskPoint = ToDo.TaskListEstimates.GetCurrent(task, "point")
  if type(taskPoint) == "table" then
    points[#points + 1] = taskPoint
  end
  local candidatePoints
  if type(task) == "table" and useRepresentativePoints == true
    and type(task.points) == "table" and #task.points > 0 then
    candidatePoints = task.points
  else
    candidatePoints = type(task) == "table"
      and (type(task.routeCandidates) == "table"
        and task.routeCandidates or task.points or {}) or {}
  end
  local rawCandidatePointCount = #candidatePoints
  local clusterStartedAt = type(diagnostics) == "table"
    and type(ToDo.Ports) == "table"
    and type(ToDo.Ports.NowMilliseconds) == "function"
    and ToDo.Ports.NowMilliseconds() or nil
  if useRepresentativePoints == true and type(candidatePoints) == "table"
    and #candidatePoints > 1 then
    local keepGoing
    candidatePoints, keepGoing = ToDo.QuestObjectiveProgress.ClusterPoints(
      candidatePoints, TASK_LIST_NEAREST_POINT_CLUSTER_RADIUS, onWork)
    if keepGoing == false then return nil, nil, false end
  end
  if type(diagnostics) == "table" then
    diagnostics.rawCandidatePointCount = rawCandidatePointCount
    diagnostics.representativePointCount = #candidatePoints
    if Number(clusterStartedAt) then
      local clusterFinishedAt = ToDo.Ports.NowMilliseconds()
      diagnostics.clusterMs = math.max(0, clusterFinishedAt - clusterStartedAt)
    end
  end
  for _, point in ipairs(candidatePoints) do
    if type(point) == "table" then points[#points + 1] = point end
  end
  local selectedPoint, seconds, selectedScore
  for _, point in ipairs(points) do
    local ok, candidateSeconds
    if type(travelTime) == "function" and HasWorldPoint(from)
      and HasWorldPoint(point) then
      ok, candidateSeconds = ToDo.RouteOrdering.CallTravelTime(
        travelTime, from, point)
    end
    local keepGoing = type(onWork) ~= "function" or onWork() ~= false
    if not keepGoing then return nil, nil, false end
    local valid = ok and Number(candidateSeconds) and candidateSeconds >= 0
    candidateSeconds = valid and candidateSeconds or math.huge
    local candidateScore = candidateSeconds
    if valid and type(scorePoint) == "function" then
      candidateScore = scorePoint(task, point, candidateSeconds)
      if not Number(candidateScore) or candidateScore < 0 then
        candidateScore = math.huge
      end
    end
    if not selectedPoint or candidateScore < selectedScore
      or candidateScore == selectedScore and candidateSeconds < seconds then
      selectedPoint, seconds, selectedScore =
        point, candidateSeconds, candidateScore
    end
  end
  return selectedPoint, seconds or math.huge, true, selectedScore
end

ToDo.RouteOrdering.InsertCompletedTaskListRow = function(ordered, task, sourceIndex, rank)
  local insertAt = #ordered + 1
  local validRank = Number(rank) and rank >= 0 and rank < UNREACHABLE_TRAVEL_TIME
  local questID = type(task) == "table" and tonumber(task.questID)
  local nearestIndex, nearestDistance, nearestSourceIndex
  if questID then
    for index, existing in ipairs(ordered) do
      if tonumber(existing.questID) == questID then
        local existingSourceIndex = tonumber(existing._taskListSourceIndex)
        local distance = existingSourceIndex and Number(sourceIndex)
          and math.abs(existingSourceIndex - sourceIndex) or math.huge
        if not nearestIndex or distance < nearestDistance then
          nearestIndex, nearestDistance, nearestSourceIndex =
            index, distance, existingSourceIndex
        end
      end
    end
  end
  if nearestIndex then
    insertAt = nearestIndex
    if Number(sourceIndex) and Number(nearestSourceIndex)
      and sourceIndex > nearestSourceIndex then
      insertAt = nearestIndex + 1
    end
  elseif validRank then
    for index, existing in ipairs(ordered) do
      local existingRank = tonumber(
        ToDo.TaskListEstimates.Get(existing, "estimatedTotalSeconds"))
      if not Number(existingRank) or existingRank < 0
        or existingRank >= UNREACHABLE_TRAVEL_TIME then
        existingRank = math.huge
      end
      local existingSourceIndex =
        tonumber(existing._taskListSourceIndex) or math.huge
      if rank < existingRank
        or rank == existingRank and sourceIndex < existingSourceIndex then
        insertAt = index
        break
      end
    end
  end
  table.insert(ordered, insertAt, task)
  return insertAt
end

ToDo.RouteOrdering.BuildNearestTaskList = function(
    tasks, origin, travelTime, ordering, yieldWork, nearestOptions)
  local entries = {}
  local workCount = 0
  local workSliceStartedAt = type(ToDo.Ports) == "table"
      and type(ToDo.Ports.NowMilliseconds) == "function"
      and ToDo.Ports.NowMilliseconds() or nil
  local performanceMetrics = type(nearestOptions) == "table"
    and nearestOptions.performanceMetrics or nil
  local function metricNow()
    if type(performanceMetrics) ~= "table"
      or type(ToDo.Ports) ~= "table"
      or type(ToDo.Ports.NowMilliseconds) ~= "function" then
      return nil
    end
    local now = ToDo.Ports.NowMilliseconds()
    return Number(now) and now or nil
  end
  local function addMetricElapsed(name, startedAt)
    local finishedAt = metricNow()
    if not Number(startedAt) or not Number(finishedAt) then return end
    performanceMetrics[name] = (performanceMetrics[name] or 0)
      + math.max(0, finishedAt - startedAt)
  end
  local function incrementMetric(name, amount)
    if type(performanceMetrics) == "table" then
      performanceMetrics[name] = (performanceMetrics[name] or 0)
        + (amount or 1)
    end
  end
  local sourceTasks = type(tasks) == "table" and tasks or {}
  local orderingTasks = sourceTasks
  local isCompletionOrdering = ordering == "time" or ordering == "chain"
  local isLevelOrdering = ordering == "level"
  local isTravelOrdering =
    ToDo.RouteSettings.IsTravelTaskListOrdering(ordering)
  local isTravelOnlyOrdering = ordering == "travel"
  local includeCompletedRows = isCompletionOrdering
    and type(nearestOptions) == "table"
    and nearestOptions.includeCompletedRows == true
  local hideCompleted = not isTravelOrdering
    or type(nearestOptions) ~= "table" or nearestOptions.hideCompleted ~= false
  local hideFuture = not isTravelOrdering
    or type(nearestOptions) ~= "table" or nearestOptions.hideFuture ~= false
  local nearestBlockedTasks = {}
  local completionByQuest, completionRoutes = {}, {}
  local completionCancelled = false
  local progressReporter = type(nearestOptions) == "table"
    and type(nearestOptions.reportProgress) == "function"
    and nearestOptions.reportProgress or nil
  local progressPhase, progressCompleted, progressTotal, progressDetail =
    "quest-time-estimates", 0, 0, nil
  local function setProgress(phase, completed, total, detail)
    progressPhase, progressCompleted, progressTotal, progressDetail =
      phase, completed, total, detail
    if progressReporter then
      progressReporter(phase, completed, total, detail)
    end
  end
  local function continueWork(forceCheck)
    if type(yieldWork) ~= "function" then return true end
    workCount = workCount + 1
    if not forceCheck and workCount % 8 ~= 0 then return true end
    local now = type(ToDo.Ports) == "table"
        and type(ToDo.Ports.NowMilliseconds) == "function"
        and ToDo.Ports.NowMilliseconds() or nil
    if Number(now) and Number(workSliceStartedAt)
      and now - workSliceStartedAt < 5 then
      return true
    end
    workSliceStartedAt = now
    if progressReporter then
      progressReporter(progressPhase, progressCompleted, progressTotal, progressDetail)
    end
    return yieldWork() ~= false
  end
  local function taskIsComplete(task)
    if type(task) ~= "table" then return true end
    if task.objectiveSatisfied == true or task.heldItemsCovered == true then return true end
    if task.objectiveCurrentKnown == false then return false end
    local current = tonumber(task.inventoryCurrent or task.objectiveCurrent)
    local required = tonumber(task.inventoryRequired or task.objectiveRequired)
    return required and required > 0 and current and current >= required
  end
  local function taskAlreadySatisfied(task)
    return hideCompleted and taskIsComplete(task)
  end
  if isTravelOrdering then
    local unsatisfiedRouteKeys = {}
    for _, task in ipairs(sourceTasks) do
      if type(task) == "table" and not taskIsComplete(task)
        and type(task.routeKey) == "string" then
        unsatisfiedRouteKeys[task.routeKey] = true
      end
    end
    orderingTasks = {}
    for _, task in ipairs(sourceTasks) do
      local actionable = type(task) == "table"
        and not taskAlreadySatisfied(task)
      local blockedByLocalPrerequisite = false
      if actionable and not hideFuture then
        for _, dependencyKey in ipairs(task.requiredStopKeys or {}) do
          if unsatisfiedRouteKeys[dependencyKey] then
            blockedByLocalPrerequisite = true
            break
          end
        end
      end
      if actionable and hideFuture then
        actionable = (task.futureQuestStage ~= true
            or task.preQuestCollectible == true)
          and task.futureTurnIn ~= true
          and (task.futureUntilAccepted ~= true or task.preQuestCollectible == true)
      end
      if actionable and hideFuture then
        for _, dependencyKey in ipairs(task.requiredStopKeys or {}) do
          if unsatisfiedRouteKeys[dependencyKey] then
            actionable = false
            break
          end
        end
      end
      if actionable then orderingTasks[#orderingTasks + 1] = task end
      if actionable and blockedByLocalPrerequisite then
        nearestBlockedTasks[task] = true
      end
    end
  end
  local function taskQuestKey(task)
    if type(task) ~= "table" then return nil end
    local questID = tonumber(task.questID)
    if not questID then return nil end
    return tostring(questID)
  end
  local function taskSeconds(task)
    local seconds = tonumber(
      ToDo.TaskListEstimates.Get(task, "estimatedTaskSeconds"))
    return Number(seconds) and seconds >= 0 and seconds or 0
  end
  local includeActivityTime = not isTravelOnlyOrdering
    and (type(nearestOptions) ~= "table"
    or nearestOptions.includeActivityTime ~= false
    )
  local activityPlayerLevel = type(nearestOptions) == "table"
    and tonumber(nearestOptions.playerLevel) or nil
  if includeActivityTime and not activityPlayerLevel then
    local projection = ToDo.QuestXPProjection
    if type(projection) == "table" and type(projection.FromClient) == "function"
      and type(ToDo.Ports) == "table" and type(ToDo.Ports.Get) == "function" then
      local xpState = projection.FromClient(ToDo.Ports.Get("wow"))
      activityPlayerLevel = type(xpState) == "table" and tonumber(xpState.level)
    end
  end
  local function completionTaskSeconds(task, point)
    if not includeActivityTime then return 0 end
    local projection = ToDo.QuestXPProjection
    if type(projection) == "table"
      and type(projection.EstimateStopTaskSeconds) == "function" then
      local estimateTask = task
      if type(point) == "table"
        and ToDo.TaskListEstimates.GetCurrent(task, "point") ~= point then
        estimateTask = {}
        for key, value in pairs(task) do estimateTask[key] = value end
        estimateTask.point = point
      end
      local seconds = projection.EstimateStopTaskSeconds(
        estimateTask, activityPlayerLevel)
      seconds = tonumber(seconds)
      if Number(seconds) and seconds >= 0 then return seconds end
    end
    return taskSeconds(task)
  end
  local itemCandidatePoints = {}
  local function cachedItemCandidatePoints(task, reportWork)
    local points = itemCandidatePoints[task]
    if not points then
      local keepGoing
      points, keepGoing = ToDo.RouteOrdering.ItemSourceCandidatePoints(
        task, reportWork or continueWork)
      if keepGoing == false then return nil, false end
      itemCandidatePoints[task] = points
    end
    return points, true
  end
  local craftTasksByObjective, craftReagentsByParent = {}, {}
  for _, sourceTask in ipairs(sourceTasks) do
    if type(sourceTask) == "table" and sourceTask.kind == "craft"
      and type(sourceTask.craftObjectiveKey) == "string" then
      local crafts = craftTasksByObjective[sourceTask.craftObjectiveKey]
      if not crafts then
        crafts = {}
        craftTasksByObjective[sourceTask.craftObjectiveKey] = crafts
      end
      crafts[#crafts + 1] = sourceTask
    elseif type(sourceTask) == "table" and sourceTask.kind == "craftReagent"
      and type(sourceTask.parentRouteKey) == "string" then
      local reagents = craftReagentsByParent[sourceTask.parentRouteKey]
      if not reagents then
        reagents = {}
        craftReagentsByParent[sourceTask.parentRouteKey] = reagents
      end
      reagents[#reagents + 1] = sourceTask
    end
  end
  local function estimateCraftSourcePlans(
      objectiveTask, from, estimateTravelTime, reportWork)
    local function yieldWork(detail)
      if type(reportWork) == "function" then return reportWork(detail) end
      return continueWork()
    end
    local plans = {}
    if type(objectiveTask.routeKey) ~= "string" then return plans, true end
    local craftTasks = craftTasksByObjective[objectiveTask.routeKey] or {}
    for craftIndex, craftTask in ipairs(craftTasks) do
      if not yieldWork(string.format(
          "checking craft alternative %d/%d", craftIndex, #craftTasks)) then
        return nil, false
      end
      local reagents = {}
      local sourceReagents = craftReagentsByParent[craftTask.routeKey] or {}
      for reagentIndex, reagentTask in ipairs(sourceReagents) do
        if not yieldWork(string.format(
            "collecting craft reagents %d/%d", reagentIndex, #sourceReagents)) then
          return nil, false
        end
        reagents[#reagents + 1] = reagentTask
      end
      local current, travelTotal, activityTotal = from, 0, 0
      local firstPoint, steps
      local reagentsReachable = true
      steps = {}
      while #reagents > 0 do
        local selectedIndex, selectedPlan, selectedTask
        for index, reagentTask in ipairs(reagents) do
          if not yieldWork(string.format(
              "estimating reagent %d/%d", index, #reagents)) then
            return nil, false
          end
          local estimateTask = {}
          for key, value in pairs(reagentTask) do estimateTask[key] = value end
          estimateTask.itemSourceItemID = estimateTask.itemSourceItemID
            or estimateTask.objectiveItemID
          local candidatePoints, keepGoing =
            cachedItemCandidatePoints(reagentTask, reportWork)
          if keepGoing == false then return nil, false end
          local plan, planKeepGoing =
            ToDo.RouteOrdering.EstimateItemCompletionPlan(
            estimateTask, current, estimateTravelTime, activityPlayerLevel,
            candidatePoints, includeActivityTime, reportWork or continueWork)
          if planKeepGoing == false then return nil, false end
          if plan and (not selectedPlan
            or plan.totalSeconds < selectedPlan.totalSeconds) then
            selectedIndex, selectedPlan, selectedTask = index, plan, reagentTask
          end
        end
        if not selectedPlan then
          reagentsReachable = false
          break
        end
        table.remove(reagents, selectedIndex)
        travelTotal = travelTotal + selectedPlan.travelSeconds
        activityTotal = activityTotal + selectedPlan.activitySeconds
        firstPoint = firstPoint or selectedPlan.point
        for _, sourceStep in ipairs(selectedPlan.steps or {}) do
          if not yieldWork("assembling craft steps") then return nil, false end
          local step = {}
          for key, value in pairs(sourceStep) do step[key] = value end
          step.label = selectedTask.objectiveText
          steps[#steps + 1] = step
        end
        local lastStep = selectedPlan.steps
          and selectedPlan.steps[#selectedPlan.steps]
        current = lastStep and lastStep.point or selectedPlan.point or current
      end
      local stationPoint, stationTravel, keepGoing =
        ToDo.RouteOrdering.EstimateTaskPoint(
        craftTask, current, estimateTravelTime,
        function()
          return yieldWork("estimating crafting station")
        end, true,
          function(_, point, seconds)
            return seconds + completionTaskSeconds(craftTask, point)
          end)
      if reagentsReachable and keepGoing
        and (craftTask.noLocation == true or HasWorldPoint(stationPoint))
        and Number(stationTravel) and stationTravel >= 0
        and stationTravel < UNREACHABLE_TRAVEL_TIME then
        firstPoint = firstPoint or stationPoint
        travelTotal = travelTotal + stationTravel
        local craftActivity = completionTaskSeconds(craftTask, stationPoint)
        activityTotal = activityTotal + craftActivity
        steps[#steps + 1] = {
          category = "crafting",
          point = stationPoint,
          count = tonumber(craftTask.craftOutputCount),
          label = craftTask.objectiveText,
        }
        plans[#plans + 1] = {
          category = "crafting",
          title = craftTask.objectiveText,
          point = firstPoint,
          travelSeconds = travelTotal,
          activitySeconds = activityTotal,
          totalSeconds = travelTotal + activityTotal,
          steps = steps,
          craftRouteKey = craftTask.routeKey,
        }
      end
    end
    return plans, true
  end
  local function itemCompletionPlan(
      task, from, estimateTravelTime, reportWork, travelOnly)
    local candidatePoints, keepGoing =
      cachedItemCandidatePoints(task, reportWork)
    if keepGoing == false then return nil, false end
    local direct, directKeepGoing =
      ToDo.RouteOrdering.EstimateItemCompletionPlan(
      task, from, estimateTravelTime, activityPlayerLevel,
      candidatePoints, not travelOnly and includeActivityTime,
      reportWork or continueWork)
    if directKeepGoing == false then return nil, false end
    local options = direct and direct.options or {}
    if travelOnly then
      if #options == 0 then return nil, true end
      table.sort(options, function(left, right)
        if left.travelSeconds ~= right.travelSeconds then
          return left.travelSeconds < right.travelSeconds
        end
        return tostring(left.category) < tostring(right.category)
      end)
      for index, option in ipairs(options) do
        option.planned = index == 1
      end
      local best = options[1]
      best.options = options
      return best, true
    end
    local craftPlans
    craftPlans, keepGoing = estimateCraftSourcePlans(
      task, from, estimateTravelTime, reportWork)
    if keepGoing == false then return nil, false end
    for _, plan in ipairs(craftPlans) do
      if type(reportWork) == "function" then
        if not reportWork("comparing craft alternatives") then return nil, false end
      elseif not continueWork() then
        return nil, false
      end
      options[#options + 1] = plan
    end
    if #options == 0 then return nil, true end
    table.sort(options, function(left, right)
      if left.totalSeconds ~= right.totalSeconds then
        return left.totalSeconds < right.totalSeconds
      end
      return tostring(left.category) < tostring(right.category)
    end)
    for index, option in ipairs(options) do
      option.planned = index == 1
    end
    local best = options[1]
    best.options = options
    return best, true
  end
  local function questTaskIsStarted(task)
    if type(task) ~= "table" then return false end
    return (task.kind == "objective" or task.kind == "turnin")
      and task.futureUntilAccepted ~= true
      and task.futureQuestStage ~= true
  end
  local function calculateQuestCompletion(group, questKey)
    local current = origin
    local total = 0
    local firstTask, firstPoint, firstTravelSeconds
    local pickups, objectives, turnIns = {}, {}, {}
    local started = false
    for _, task in ipairs(group) do
      if questTaskIsStarted(task) then started = true end
      if task.kind == "availableQuest" then
        pickups[#pickups + 1] = task
      elseif task.kind == "turnin" then
        turnIns[#turnIns + 1] = task
      else
        objectives[#objectives + 1] = task
      end
    end
    local function visit(task, point, seconds)
      if not point or not Number(seconds) or seconds < 0
        or seconds >= UNREACHABLE_TRAVEL_TIME then
        return false
      end
      total = total + seconds + completionTaskSeconds(task, point)
      if not firstTask then
        firstTask, firstPoint, firstTravelSeconds = task, point, seconds
      end
      current = point
      return true
    end
    local function visitNearest(taskList)
      local selectedIndex, selectedPoint, selectedSeconds
      for index, task in ipairs(taskList) do
        progressDetail = string.format(
          "quest %s: checking candidate %d of %d",
          tostring(questKey), index, #taskList)
        local point, seconds, keepGoing =
          ToDo.RouteOrdering.EstimateTaskPoint(
            task, current, travelTime, continueWork, true)
        if not keepGoing then
          completionCancelled = true
          return false
        end
        if not selectedPoint or seconds < selectedSeconds then
          selectedIndex, selectedPoint, selectedSeconds = index, point, seconds
        end
      end
      if not selectedIndex then return true end
      local selectedTask = taskList[selectedIndex]
      table.remove(taskList, selectedIndex)
      return visit(selectedTask, selectedPoint, selectedSeconds)
    end
    local includesPickup = not started and #pickups > 0
    if includesPickup and not visitNearest(pickups) then
      return nil
    end
    while #objectives > 0 do
      if not visitNearest(objectives) then return nil end
    end
    for _, task in ipairs(turnIns) do
      progressDetail = "quest " .. tostring(questKey) .. ": estimating hand-in"
      local point, seconds, keepGoing =
        ToDo.RouteOrdering.EstimateTaskPoint(
          task, current, travelTime, continueWork, true)
      if not keepGoing then
        completionCancelled = true
        return nil
      end
      if not visit(task, point, seconds) then return nil end
    end
    local route
    if firstTask and firstTask.noLocation ~= true and HasWorldPoint(firstPoint)
      and Number(firstTravelSeconds) and firstTravelSeconds >= 0
      and firstTravelSeconds < UNREACHABLE_TRAVEL_TIME
      and Number(total) and total >= 0 and total < UNREACHABLE_TRAVEL_TIME then
      route = {
        firstPoint = firstPoint,
        remainingSeconds = math.max(0, total - firstTravelSeconds),
        lastPoint = current,
      }
    end
    return total, route
  end
  local completionGroups = {}
  local cachedCompletionCache = type(nearestOptions) == "table"
    and nearestOptions.completionCache or nil
  local cachedCompletionByQuest = type(cachedCompletionCache) == "table"
    and type(cachedCompletionCache.completionByQuest) == "table"
    and cachedCompletionCache.completionByQuest or nil
  local cachedCompletionRoutes = type(cachedCompletionCache) == "table"
    and type(cachedCompletionCache.completionRoutes) == "table"
    and cachedCompletionCache.completionRoutes or nil
  local cachedOriginMatches = type(cachedCompletionCache) == "table"
    and type(ToDo.SameTaskListOrigin) == "function"
    and ToDo.SameTaskListOrigin(cachedCompletionCache.origin, origin)
  local skipQuestCompletion = isLevelOrdering or isTravelOnlyOrdering
    or isTravelOrdering and type(nearestOptions) == "table"
      and nearestOptions.skipQuestCompletion == true
  if skipQuestCompletion then
    completionByQuest = cachedCompletionByQuest or completionByQuest
    completionRoutes = cachedCompletionRoutes or completionRoutes
  else
    for _, task in ipairs(sourceTasks) do
      if type(task) == "table" and not taskIsComplete(task) then
        local key = taskQuestKey(task)
        if key then
          completionGroups[key] = completionGroups[key] or {}
          completionGroups[key][#completionGroups[key] + 1] = task
        end
      end
    end
    local completionGroupCount = 0
    for _ in pairs(completionGroups) do
      completionGroupCount = completionGroupCount + 1
    end
    local cacheProgressDetail
    if cachedOriginMatches then
      cacheProgressDetail = "reusing cached quest completion estimates"
    elseif cachedCompletionRoutes and HasWorldPoint(origin) then
      cacheProgressDetail = "reusing quest routes and refreshing their start legs"
    end
    setProgress("quest-time-estimates", 0, completionGroupCount, cacheProgressDetail)
    local completedGroups = 0
    for key, group in pairs(completionGroups) do
      local cachedSeconds = cachedCompletionByQuest and cachedCompletionByQuest[key]
      local cachedRoute = cachedCompletionRoutes and cachedCompletionRoutes[key]
      if cachedOriginMatches and cachedSeconds ~= nil then
        completionByQuest[key] = cachedSeconds
        completionRoutes[key] = cachedRoute
      elseif type(cachedRoute) == "table" and HasWorldPoint(origin)
        and Number(cachedRoute.remainingSeconds)
        and cachedRoute.remainingSeconds >= 0
        and cachedRoute.remainingSeconds < UNREACHABLE_TRAVEL_TIME
        and HasWorldPoint(cachedRoute.firstPoint) then
        progressDetail = "quest " .. tostring(key) .. ": refreshing cached route start leg"
        local _, seconds, keepGoing = ToDo.RouteOrdering.EstimateTaskPoint(
          { point = cachedRoute.firstPoint }, origin, travelTime, continueWork)
        if not keepGoing then return nil, "cancelled" end
        completionByQuest[key] = Number(seconds) and seconds >= 0
          and seconds < UNREACHABLE_TRAVEL_TIME
          and (seconds + cachedRoute.remainingSeconds) or math.huge
        completionRoutes[key] = cachedRoute
      else
        progressDetail = "quest " .. tostring(key) .. ": estimating remaining route"
        local seconds, route = calculateQuestCompletion(group, key)
        completionByQuest[key] = seconds or math.huge
        completionRoutes[key] = route
        if completionCancelled then return nil, "cancelled" end
      end
      completedGroups = completedGroups + 1
      setProgress("quest-time-estimates", completedGroups, completionGroupCount,
        (cachedOriginMatches and cachedSeconds ~= nil and "reused quest "
          or cachedRoute and "updated cached quest "
          or "finished quest ") .. tostring(key))
    end
  end
  local chainCompletionByQuest
  if ordering == "chain" then
    local chainError
    chainCompletionByQuest, chainError =
      ToDo.RouteOrdering.BuildQuestChainCompletionEstimates(
        sourceTasks, travelTime, completionByQuest, completionRoutes,
        continueWork, function(completed, total, detail)
          setProgress("quest-chain-estimates", completed, total, detail)
        end)
    if not chainCompletionByQuest then return nil, chainError end
  end
  if type(nearestOptions) == "table"
    and nearestOptions.completionOnly == true then
    return {}, nil, completionByQuest, completionRoutes
  end
  local function copyEntry(task, sourceIndex, from, candidateWork)
    local startedAt = metricNow()
    local candidatePointChecks = 0
    local entryMetrics = type(performanceMetrics) == "table" and {
      travelCalls = 0,
      travelTimeMs = 0,
      maxTravelCallMs = 0,
      itemPlanMs = 0,
      pointDiagnostics = {},
    } or nil
    local estimateTravelTime = travelTime
    if type(travelTime) == "function"
      and HasWorldPoint(from) and HasWorldPoint(origin)
      and from.c == origin.c and from.x == origin.x and from.y == origin.y then
      local playerOrigin = origin
      local nearbyRadius = ToDo.TravelTimeModel.NEARBY_PLAYER_STRAIGHT_WALK_YARDS
      local nearbyRadiusSquared = nearbyRadius * nearbyRadius
      estimateTravelTime = function(fromPoint, toPoint)
        if fromPoint == playerOrigin and HasWorldPoint(toPoint)
          and toPoint.c == playerOrigin.c then
          local dx, dy = toPoint.x - playerOrigin.x, toPoint.y - playerOrigin.y
          if dx * dx + dy * dy <= nearbyRadiusSquared then
            return travelTime(fromPoint, toPoint, playerOrigin)
          end
        end
        return travelTime(fromPoint, toPoint)
      end
    end
    if entryMetrics and type(travelTime) == "function" then
      local unmeasuredEstimateTravelTime = estimateTravelTime
      estimateTravelTime = function(fromPoint, toPoint)
        local callStartedAt = metricNow()
        local seconds = unmeasuredEstimateTravelTime(fromPoint, toPoint)
        if Number(callStartedAt) then
          local callElapsed = math.max(0, metricNow() - callStartedAt)
          entryMetrics.travelCalls = entryMetrics.travelCalls + 1
          entryMetrics.travelTimeMs = entryMetrics.travelTimeMs + callElapsed
          performanceMetrics.travelCalls = (performanceMetrics.travelCalls or 0) + 1
          performanceMetrics.travelTimeMs =
            (performanceMetrics.travelTimeMs or 0) + callElapsed
          if not Number(performanceMetrics.maxTravelCallMs)
            or callElapsed > performanceMetrics.maxTravelCallMs then
            performanceMetrics.maxTravelCallMs = callElapsed
            performanceMetrics.maxTravelCallSourceIndex = sourceIndex
            performanceMetrics.maxTravelCallRouteKey = task.routeKey
            performanceMetrics.maxTravelCallQuestID = task.questID
          end
          if callElapsed > entryMetrics.maxTravelCallMs then
            entryMetrics.maxTravelCallMs = callElapsed
          end
        end
        return seconds
      end
    end
    local questKey = taskQuestKey(task)
    local questCompletionSeconds = completionByQuest[questKey]
    local hasQuestCompletion = Number(questCompletionSeconds)
      and questCompletionSeconds >= 0
      and questCompletionSeconds < UNREACHABLE_TRAVEL_TIME
    local precomputedLocations = type(nearestOptions) == "table"
      and nearestOptions.precomputedTaskLocations
    local cachedLocation = type(precomputedLocations) == "table"
      and precomputedLocations[task]
    local reuseCachedLocation = isCompletionOrdering and hasQuestCompletion
      and type(cachedLocation) == "table"
      and (task.noLocation == true or HasWorldPoint(cachedLocation.point))
    local estimateTask = task
    if reuseCachedLocation then
      incrementMetric("reusedTaskLocations")
      if task.noLocation ~= true then
        estimateTask = { point = cachedLocation.point }
      end
    end
    local function scoreCandidate(_, point, travelSeconds)
      return travelSeconds + completionTaskSeconds(task, point)
    end
    local function yieldCandidateWork(detail)
      if type(candidateWork) == "function" then
        return candidateWork(detail)
      end
      return continueWork()
    end
    local selectedSourcePlan
    if isTravelOrdering and Number(tonumber(task.itemSourceItemID))
      and type(ToDo.RouteOrdering.EstimateItemCompletionPlan) == "function" then
      local itemPlanStartedAt = entryMetrics and metricNow()
      local keepGoing
      selectedSourcePlan, keepGoing =
        itemCompletionPlan(task, from, estimateTravelTime, yieldCandidateWork,
          isTravelOnlyOrdering)
      if not keepGoing then return nil, false end
      if entryMetrics and Number(itemPlanStartedAt) then
        entryMetrics.itemPlanMs = math.max(0, metricNow() - itemPlanStartedAt)
      end
    end
      local selectedPoint, seconds, keepGoing, pointScore
      if selectedSourcePlan then
        selectedPoint = selectedSourcePlan.point
        seconds = selectedSourcePlan.travelSeconds
        pointScore = selectedSourcePlan.totalSeconds
        keepGoing = true
      else
        selectedPoint, seconds, keepGoing, pointScore =
          ToDo.RouteOrdering.EstimateTaskPoint(
        estimateTask, from, estimateTravelTime, function()
          candidatePointChecks = candidatePointChecks + 1
          return yieldCandidateWork(string.format(
            "checking candidate point %d", candidatePointChecks))
        end, isTravelOrdering,
        ordering == "nearest" and scoreCandidate or nil,
        entryMetrics and entryMetrics.pointDiagnostics or nil)
      end
    local entryElapsed = entryMetrics and Number(startedAt)
      and math.max(0, metricNow() - startedAt) or nil
    addMetricElapsed("candidateScoringMs", startedAt)
    incrementMetric("scoredEntries")
    incrementMetric("candidatePointChecks", candidatePointChecks)
    if type(performanceMetrics) == "table" and Number(entryElapsed)
      and (not Number(performanceMetrics.slowestCandidateEstimateMs)
        or entryElapsed > performanceMetrics.slowestCandidateEstimateMs) then
      performanceMetrics.slowestCandidateEstimateMs = entryElapsed
      performanceMetrics.slowestCandidateSourceIndex = sourceIndex
      performanceMetrics.slowestCandidateRouteKey = task.routeKey
      performanceMetrics.slowestCandidateQuestID = task.questID
      performanceMetrics.slowestCandidatePointChecks = candidatePointChecks
      performanceMetrics.slowestCandidateRawPoints =
        entryMetrics.pointDiagnostics.rawCandidatePointCount or 0
      performanceMetrics.slowestCandidateRepresentativePoints =
        entryMetrics.pointDiagnostics.representativePointCount or 0
      performanceMetrics.slowestCandidateClusterMs =
        entryMetrics.pointDiagnostics.clusterMs or 0
      performanceMetrics.slowestCandidateItemPlanMs = entryMetrics.itemPlanMs
      performanceMetrics.slowestCandidateTravelCalls = entryMetrics.travelCalls
      performanceMetrics.slowestCandidateTravelTimeMs = entryMetrics.travelTimeMs
      performanceMetrics.slowestCandidateMaxTravelCallMs =
        entryMetrics.maxTravelCallMs
    end
    if not keepGoing then return nil, false end
    local copy = ToDo.RouteSourceCache.CloneRoute(task)
    copy.point = selectedPoint
    copy._taskListSourceTask = task
    copy._taskListSourceIndex = sourceIndex
    copy._taskListTravelTime = travelTime
    if selectedSourcePlan then
      copy.nearestSourcePlan = selectedSourcePlan
      copy.estimatedTaskSeconds = selectedSourcePlan.activitySeconds
    end
    if isTravelOrdering and nearestBlockedTasks[task] then
      copy.nearestBlocked = true
    end
    if Number(questCompletionSeconds) and questCompletionSeconds >= 0
      and questCompletionSeconds < UNREACHABLE_TRAVEL_TIME then
      copy.estimatedQuestCompletionSeconds = questCompletionSeconds
    end
    local questChainCompletionSeconds = chainCompletionByQuest
      and chainCompletionByQuest[questKey]
    if Number(questChainCompletionSeconds) and questChainCompletionSeconds >= 0
      and questChainCompletionSeconds < UNREACHABLE_TRAVEL_TIME then
      copy.estimatedQuestChainCompletionSeconds = questChainCompletionSeconds
    end
    local localTotal = isTravelOrdering and Number(pointScore)
      and pointScore >= 0 and pointScore
      or Number(seconds) and seconds >= 0
        and seconds + taskSeconds(task) or seconds
    local totalSeconds = ordering == "time"
      and (completionByQuest[taskQuestKey(task)] or localTotal)
      or ordering == "chain"
        and (questChainCompletionSeconds or localTotal)
      or localTotal
    if ordering ~= "path" and Number(seconds) and seconds >= 0 then
      copy.estimatedTravelSeconds = selectedSourcePlan
        and selectedSourcePlan.travelSeconds or seconds
      copy.estimatedTotalSeconds = totalSeconds
    end
    return {
      task = copy,
      distance = seconds or math.huge,
      total = totalSeconds or math.huge,
      sourceIndex = sourceIndex,
    }, true
  end
  local estimateOnlyTask = type(nearestOptions) == "table"
    and nearestOptions.estimateOnlyTask
  if type(estimateOnlyTask) == "table" then
    for sourceIndex, task in ipairs(sourceTasks) do
      if task == estimateOnlyTask then
        local candidate, keepGoing = copyEntry(task, sourceIndex, origin)
        if not keepGoing then return nil, "cancelled" end
        return { candidate.task }, nil, completionByQuest, completionRoutes
      end
    end
    return nil, "The task to estimate is not in the canonical task records."
  end
  if ToDo.RouteSettings.TaskOrderProfileID(ordering) then
    local routeKeys = type(nearestOptions) == "table"
      and nearestOptions.taskOrderKeys
    if type(routeKeys) ~= "table" then
      return nil, "The baked task order is unavailable."
    end
    local rankByRouteKey = {}
    for index, routeKey in ipairs(routeKeys) do
      rankByRouteKey[routeKey] = index
    end
    local orderedRows = {}
    for sourceIndex, task in ipairs(sourceTasks) do
      local rank = type(task) == "table"
        and rankByRouteKey[task.routeKey]
      if rank and not taskAlreadySatisfied(task) then
        local row = ToDo.RouteSourceCache.CloneRoute(task)
        row._taskListSourceTask = task
        row._taskListSourceIndex = sourceIndex
        row._bakedTaskOrderRank = rank
        orderedRows[#orderedRows + 1] = row
      end
    end
    table.sort(orderedRows, function(first, second)
      if first._bakedTaskOrderRank ~= second._bakedTaskOrderRank then
        return first._bakedTaskOrderRank < second._bakedTaskOrderRank
      end
      return first._taskListSourceIndex < second._taskListSourceIndex
    end)
    for _, row in ipairs(orderedRows) do row._bakedTaskOrderRank = nil end
    return orderedRows, nil, completionByQuest, completionRoutes
  end
  if ordering == "path" or isTravelOrdering or isCompletionOrdering then
    local dependencyGraphStartedAt = metricNow()
    local dependencyGraph = ToDo.RouteOrdering.BuildTaskDependencyGraph(
      orderingTasks, taskAlreadySatisfied)
    addMetricElapsed("dependencyGraphMs", dependencyGraphStartedAt)
    local remaining = dependencyGraph.entries
    local totalTaskCount = #remaining
    if type(performanceMetrics) == "table" then
      performanceMetrics.dependencyNodes = #remaining
    end
    setProgress("task-ordering", 0, totalTaskCount, nil)
    if ordering == "path" then
      local orderedRouteKeys = {}
      local current = origin
      while #remaining > 0 do
        local selectedIndex, selectedEntry
        for index, entry in ipairs(remaining) do
          progressDetail = string.format("scanning candidate %d of %d",
            index, #remaining)
          if not continueWork() then return nil, "cancelled" end
          local ready = true
          for _, key in ipairs(entry.dependencies) do
            if not orderedRouteKeys[key] then
              ready = false
              break
            end
          end
          if ready then
            local candidate, keepGoing =
              copyEntry(entry.task, entry.sourceIndex, current)
            if not keepGoing then return nil, "cancelled" end
            local candidateRank = candidate.distance
            local selectedRank = selectedEntry and selectedEntry.distance
            if not selectedEntry or candidateRank < selectedRank
              or candidateRank == selectedRank
                and candidate.sourceIndex < selectedEntry.sourceIndex then
              selectedIndex, selectedEntry = index, candidate
            end
          end
        end
        if not selectedIndex then
          return nil, "The task list contains tasks with unsatisfied ordering prerequisites."
        end
        remaining[selectedIndex] = remaining[#remaining]
        remaining[#remaining] = nil
        entries[#entries + 1] = selectedEntry
        if selectedEntry.task.routeKey then
          orderedRouteKeys[selectedEntry.task.routeKey] = true
        end
        current = selectedEntry.task.point or current
        setProgress("task-ordering", #entries, totalTaskCount, nil)
      end
    else
      local heap, dependentsByRouteKey, dependencyCounts = {}, {}, {}
      local function candidateBefore(first, second)
        incrementMetric("heapComparisons")
        local useTotalRank = ordering == "nearest" or isCompletionOrdering
        local firstRank = useTotalRank and first.total or first.distance
        local secondRank = useTotalRank and second.total or second.distance
        if firstRank ~= secondRank then return firstRank < secondRank end
        return first.sourceIndex < second.sourceIndex
      end
      local function heapPush(candidate)
        local index = #heap + 1
        while index > 1 do
          local parent = math.floor(index / 2)
          if not candidateBefore(candidate, heap[parent]) then break end
          heap[index] = heap[parent]
          index = parent
        end
        heap[index] = candidate
      end
      local function heapPop()
        if #heap == 0 then return nil end
        local first = heap[1]
        local last = table.remove(heap)
        if #heap > 0 then
          local index = 1
          while index * 2 <= #heap do
            local child = index * 2
            if child + 1 <= #heap
              and candidateBefore(heap[child + 1], heap[child]) then
              child = child + 1
            end
            if not candidateBefore(heap[child], last) then break end
            heap[index] = heap[child]
            index = child
          end
          heap[index] = last
        end
        return first
      end
      local function taskProgressIdentity(task)
        task = type(task) == "table" and task or {}
        local points = type(task.routeCandidates) == "table"
          and task.routeCandidates or task.points
        return string.format(
          "quest=%s route=%s kind=%s item=%s points=%d",
          tostring(task.questID or "-"), tostring(task.routeKey or "-"),
          tostring(task.kind or "-"),
          tostring(task.itemSourceItemID or task.objectiveItemID or "-"),
          type(points) == "table" and #points or 0)
      end
      local function queueReadyEntry(entry)
        local taskIdentity = string.format(
          "estimating task %d of %d; %s",
          entry.sourceIndex, #sourceTasks, taskProgressIdentity(entry.task))
        progressDetail = taskIdentity
        local function candidateWork(detail)
          if type(detail) == "string" and detail ~= "" then
            progressDetail = taskIdentity .. "; " .. detail
          end
          return continueWork()
        end
        local candidate, keepGoing =
          copyEntry(entry.task, entry.sourceIndex, origin, candidateWork)
        if not keepGoing then return false end
        local heapStartedAt = metricNow()
        heapPush(candidate)
        addMetricElapsed("heapMs", heapStartedAt)
        incrementMetric("heapPushes")
        return true
      end
      local dependencyIndexStartedAt = metricNow()
      local dependencyIndexWork = 0
      local function continueDependencyIndex()
        dependencyIndexWork = dependencyIndexWork + 1
        if dependencyIndexWork % 128 ~= 0 then return true end
        return continueWork(true)
      end
      for _, entry in ipairs(remaining) do
        if not continueDependencyIndex() then return nil, "cancelled" end
        dependencyCounts[entry] = #entry.dependencies
        for _, key in ipairs(entry.dependencies) do
          incrementMetric("dependencyLinks")
          dependentsByRouteKey[key] = dependentsByRouteKey[key] or {}
          dependentsByRouteKey[key][#dependentsByRouteKey[key] + 1] = entry
          if not continueDependencyIndex() then return nil, "cancelled" end
        end
      end
      addMetricElapsed("dependencyIndexMs", dependencyIndexStartedAt)
      for _, entry in ipairs(remaining) do
        if dependencyCounts[entry] == 0 and not queueReadyEntry(entry) then
          return nil, "cancelled"
        end
      end
      local orderedRouteKeys = {}
      while #heap > 0 do
        local heapStartedAt = metricNow()
        local selectedEntry = heapPop()
        addMetricElapsed("heapMs", heapStartedAt)
        incrementMetric("heapPops")
        entries[#entries + 1] = selectedEntry
        local routeKey = selectedEntry.task.routeKey
        if type(routeKey) == "string" and not orderedRouteKeys[routeKey] then
          orderedRouteKeys[routeKey] = true
          for _, dependent in ipairs(dependentsByRouteKey[routeKey] or {}) do
            dependencyCounts[dependent] = dependencyCounts[dependent] - 1
            if dependencyCounts[dependent] == 0
              and not queueReadyEntry(dependent) then
              return nil, "cancelled"
            end
          end
        end
        setProgress("task-ordering", #entries, totalTaskCount, nil)
      end
      if #entries ~= totalTaskCount then
        return nil, "The task list contains tasks with unsatisfied ordering prerequisites."
      end
    end
  else
    for index, task in ipairs(sourceTasks) do
      if type(task) == "table" and not taskAlreadySatisfied(task) then
        local entry, keepGoing = copyEntry(task, index, origin)
        if not keepGoing then return nil, "cancelled" end
        entries[#entries + 1] = entry
      end
    end
    table.sort(entries, function(first, second)
      local firstRank, secondRank
      if isLevelOrdering then
        local firstLevel = tonumber(first.task.questLevel)
        local secondLevel = tonumber(second.task.questLevel)
        firstRank = Number(firstLevel) and firstLevel >= 0 and firstLevel or math.huge
        secondRank = Number(secondLevel) and secondLevel >= 0
          and secondLevel or math.huge
      else
        firstRank = isCompletionOrdering and first.total or first.distance
        secondRank = isCompletionOrdering and second.total or second.distance
      end
      if firstRank ~= secondRank then return firstRank < secondRank end
      if isLevelOrdering and first.distance ~= second.distance then
        return first.distance < second.distance
      end
      return first.sourceIndex < second.sourceIndex
    end)
  end
  local ordered = {}
  for _, entry in ipairs(entries) do ordered[#ordered + 1] = entry.task end
  if includeCompletedRows then
    for sourceIndex, task in ipairs(sourceTasks) do
      if type(task) == "table" and taskIsComplete(task) then
        local copy = ToDo.RouteSourceCache.CloneRoute(task)
        copy._taskListSourceTask = task
        copy._taskListSourceIndex = sourceIndex
        local questKey = taskQuestKey(task)
        local questCompletionSeconds = completionByQuest[questKey]
        local chainCompletionSeconds = chainCompletionByQuest
          and chainCompletionByQuest[questKey]
        local rank = ordering == "time"
          and questCompletionSeconds or chainCompletionSeconds
        local validRank = Number(rank) and rank >= 0
          and rank < UNREACHABLE_TRAVEL_TIME
        if validRank then
          copy.estimatedTotalSeconds = rank
          if ordering == "time" then
            copy.estimatedQuestCompletionSeconds = rank
          else
            copy.estimatedQuestChainCompletionSeconds = rank
          end
        end
        ToDo.RouteOrdering.InsertCompletedTaskListRow(
          ordered, copy, sourceIndex, rank)
      end
    end
  end
  return ordered, nil, completionByQuest, completionRoutes
end

ToDo.RouteOrdering.CommitTaskListOrder = function(ordered, sourceTasks)
  if type(ordered) ~= "table" or type(sourceTasks) ~= "table" then
    return nil, "The task order or canonical task records are unavailable."
  end

  local sourceIndexByTask, sourceByRouteKey = {}, {}
  for index, task in ipairs(sourceTasks) do
    if type(task) == "table" then
      sourceIndexByTask[task] = index
      if type(task.routeKey) == "string" then
        sourceByRouteKey[task.routeKey] = task
      end
    end
  end

  local orderedTasks, projections = {}, {}
  for _, projection in ipairs(ordered) do
    local sourceTask = type(projection) == "table"
      and projection._taskListSourceTask
    if not sourceIndexByTask[sourceTask] then
      local sourceIndex = type(projection) == "table"
        and tonumber(projection._taskListSourceIndex)
      sourceTask = sourceIndex and sourceTasks[sourceIndex]
    end
    if not sourceIndexByTask[sourceTask] and type(projection) == "table"
      and type(projection.routeKey) == "string" then
      sourceTask = sourceByRouteKey[projection.routeKey]
    end
    if not sourceIndexByTask[sourceTask] then
      return nil, "An ordered task does not belong to the canonical task records."
    end
    orderedTasks[#orderedTasks + 1] = sourceTask
    projections[#projections + 1] = projection
  end

  local derivedFields = {
    point = true,
    nearestSourcePlan = true,
    nearestBlocked = true,
    estimatedTaskSeconds = true,
    estimatedQuestCompletionSeconds = true,
    estimatedQuestChainCompletionSeconds = true,
    estimatedTravelSeconds = true,
    estimatedTotalSeconds = true,
  }
  for index, task in ipairs(orderedTasks) do
    local projection = projections[index]
    local estimate = { _taskListSourceIndex = sourceIndexByTask[task] }
    local estimateFields = { "_taskListSourceIndex" }
    for field in pairs(derivedFields) do estimate[field] = projection[field] end
    for field in pairs(derivedFields) do estimateFields[#estimateFields + 1] = field end
    ToDo.TaskListEstimates.Replace(task, estimate, estimateFields)
  end
  return orderedTasks
end

ToDo.RouteOrdering.BuildQuestChainCompletionEstimates = function(
    tasks, travelTime, completionByQuest, completionRoutes,
    continueWork, reportProgress)
  if type(tasks) ~= "table" or type(travelTime) ~= "function"
    or type(completionByQuest) ~= "table"
    or type(completionRoutes) ~= "table" then
    return nil, "Quest-chain completion inputs are unavailable."
  end
  local function validDuration(seconds)
    return Number(seconds) and seconds >= 0
      and seconds < UNREACHABLE_TRAVEL_TIME
  end
  local nextQuestByQuest = {}
  for _, task in ipairs(tasks) do
    if type(task) == "table" and task.kind == "availableQuest"
      and task.futureQuestStage == true then
      local questID = tonumber(task.questID)
      local predecessorID = tonumber(task.questChainPredecessorID)
      local questKey = questID and tostring(questID)
      local predecessorKey = predecessorID and tostring(predecessorID)
      if questKey and predecessorKey and questKey ~= predecessorKey
        and completionByQuest[questKey] ~= nil
        and completionByQuest[predecessorKey] ~= nil then
        nextQuestByQuest[predecessorKey] = questKey
      end
    end
  end

  local linkCount = 0
  for _ in pairs(nextQuestByQuest) do linkCount = linkCount + 1 end
  local linkSecondsByQuest = {}
  if linkCount > 0 and type(reportProgress) == "function" then
    reportProgress(0, linkCount, nil)
  end
  local completedLinks = 0
  for predecessorKey, questKey in pairs(nextQuestByQuest) do
    if type(continueWork) == "function" and not continueWork() then
      return nil, "cancelled"
    end
    local predecessorRoute = completionRoutes[predecessorKey]
    local cachedLinks = type(predecessorRoute) == "table"
      and predecessorRoute.nextQuestTravelSecondsByQuest
    local travelSeconds
    if type(cachedLinks) == "table" then
      travelSeconds = cachedLinks[questKey]
    end
    if travelSeconds ~= false and not validDuration(travelSeconds) then
      local questRoute = completionRoutes[questKey]
      if type(predecessorRoute) == "table"
        and HasWorldPoint(predecessorRoute.lastPoint)
        and type(questRoute) == "table"
        and HasWorldPoint(questRoute.firstPoint) then
        local _, estimatedSeconds, keepGoing = ToDo.RouteOrdering.EstimateTaskPoint(
          { point = questRoute.firstPoint }, predecessorRoute.lastPoint,
          travelTime, function()
            return type(continueWork) ~= "function" or continueWork()
          end)
        if not keepGoing then return nil, "cancelled" end
        if validDuration(estimatedSeconds) then
          travelSeconds = estimatedSeconds
        else
          travelSeconds = false
        end
        if type(predecessorRoute) == "table" then
          predecessorRoute.nextQuestTravelSecondsByQuest =
            predecessorRoute.nextQuestTravelSecondsByQuest or {}
          predecessorRoute.nextQuestTravelSecondsByQuest[questKey] = travelSeconds
        end
      else
        travelSeconds = false
      end
    end
    if validDuration(travelSeconds) then
      linkSecondsByQuest[predecessorKey] = travelSeconds
    end
    completedLinks = completedLinks + 1
    if type(reportProgress) == "function" then
      reportProgress(completedLinks, linkCount,
        "estimated travel to quest " .. questKey)
    end
  end

  local tailByQuest, visiting = {}, {}
  local function chainTailSeconds(questKey)
    if tailByQuest[questKey] ~= nil then return tailByQuest[questKey] end
    if visiting[questKey] then return math.huge end
    visiting[questKey] = true
    local route = completionRoutes[questKey]
    local tail = math.huge
    if type(route) == "table" and validDuration(route.remainingSeconds) then
      local nextQuestKey = nextQuestByQuest[questKey]
      if not nextQuestKey then
        tail = route.remainingSeconds
      elseif HasWorldPoint(route.lastPoint) then
        local childTail = chainTailSeconds(nextQuestKey)
        local linkSeconds = linkSecondsByQuest[questKey]
        if validDuration(linkSeconds) and validDuration(childTail) then
          tail = route.remainingSeconds + linkSeconds + childTail
          if not validDuration(tail) then tail = math.huge end
        end
      end
    end
    visiting[questKey] = nil
    tailByQuest[questKey] = tail
    return tail
  end

  local chainCompletionByQuest = {}
  for questKey, seconds in pairs(completionByQuest) do
    chainCompletionByQuest[questKey] = seconds
    if nextQuestByQuest[questKey] then
      local route = completionRoutes[questKey]
      local tail = chainTailSeconds(questKey)
      if type(route) == "table" and validDuration(seconds)
        and validDuration(route.remainingSeconds) and validDuration(tail) then
        local startLeg = math.max(0, seconds - route.remainingSeconds)
        chainCompletionByQuest[questKey] = startLeg + tail
      else
        chainCompletionByQuest[questKey] = math.huge
      end
    end
  end
  return chainCompletionByQuest
end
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
        unplanned = group.unplanned,
      }
    end
  end
  return afterRouteKey, visibleGroups
end
ToDo.RouteOrdering.OrderStops = OrderStops
ToDo.RouteOrdering.PruneBlockedPrerequisiteStops = ToDo.RouteOptimizer.PruneBlockedPrerequisiteStops
ToDo.RouteOrdering.TaskEstimateDescription = function(step)
  if type(step) ~= "table" then return "Estimated time unavailable; XP estimate unavailable." end
  local timeDescription = "Estimated time unavailable"
  local travelSeconds = ToDo.TaskListEstimates.GetCurrent(
    step, "estimatedTravelSeconds")
  local activitySeconds = ToDo.TaskListEstimates.GetCurrent(
    step, "estimatedTaskSeconds")
  local totalSeconds = ToDo.TaskListEstimates.GetCurrent(
    step, "estimatedTotalSeconds")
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
ToDo.RouteOrdering.TaskObjectiveLabels = function(step, location)
  if type(step) ~= "table" then return "Planner task", "Complete task" end
  local taskText
  if step.kind == "unknownSource" then
    taskText = step.objectiveText or "Unknown source"
  elseif step.kind == "availableQuest" then
    taskText = "Pick up quest"
  elseif step.kind == "turnin" then
    taskText = step.handInOnly and "Hand in quest (no pickup needed)" or "Hand in quest"
  elseif step.kind == "flightPath" then
    taskText = step.objectiveText or "Discover flight path"
  elseif step.kind == "objective" then
    taskText = step.taskListUnmapped and "Unmapped quest objective"
      or step.objectiveText or step.targetName or "Complete objective"
  else
    taskText = step.objectiveText or step.title or step.name or "Complete task"
  end
  taskText = tostring(taskText)
  local details = {}
  local progressText = type(step.progressText) == "string"
    and step.progressText ~= "" and step.progressText or nil
  local itemID = step.kind == "objective" and tonumber(step.objectiveItemID)
  local bankCount = 0
  if Number(itemID) and itemID > 0 and type(ToDo.BankItemCount) == "function" then
    local count = ToDo.BankItemCount(itemID)
    bankCount = tonumber(count) or 0
  end
  local bankText = bankCount > 0
    and string.format("[%d in bank]", math.floor(bankCount)) or nil
  if progressText and not taskText:find(progressText, 1, true) then
    details[#details + 1] = progressText
      .. (bankText and (" " .. bankText) or "")
  elseif bankText then
    details[#details + 1] = bankText
  end
  if step.recipeUseLocked or step.preQuestCollectible ~= true
    and (step.futureTurnIn or step.futureUntilAccepted
      or (step.futureQuestStage and step.kind ~= "dungeonEntry")) then
    taskText = "Future: " .. taskText
  end
  if step.assumedQuestHandIn == true then
    details[#details + 1] =
      "Unmapped source; route location assumed at quest hand-in"
  end
  if type(location) == "string" and location ~= "" then
    details[#details + 1] = location
  end
  if step.taskListUnmapped == true then
    details[#details + 1] = "Not routeable; hover for details."
  end
  return taskText, table.concat(details, " · ")
end

ToDo.RouteOrdering.TaskLabels = function(step, location)
  if type(step) ~= "table" then return "Planner task", "Complete task" end
  local questID = tonumber(step.questID)
  local questLevel = tonumber(step.questLevel)
  local questTitle = step.questTitle
  if step.kind == "unknownSource" then
    questTitle = step.title or "Unknown source"
  elseif type(questTitle) ~= "string" or questTitle == "" then
    questTitle = questID and ("Quest #" .. tostring(questID))
      or step.title or step.name or "Planner task"
  end
  questTitle = tostring(questTitle)
  local levelPrefix
  if step.questLevelUnknown == true and not Number(questLevel) then
    levelPrefix = "[?] "
  elseif Number(questLevel) and questLevel > 0
    and questLevel == math.floor(questLevel) then
    local suffix = step.isEliteQuest == true and "+"
      or step.isDungeonQuest == true and "D"
      or ""
    levelPrefix = "[" .. tostring(questLevel) .. suffix .. "] "
  end
  local timedExpiresAt = tonumber(step.timedQuestExpiresAt)
  if timedExpiresAt then
    local secondsLeft = math.max(0,
      math.floor((timedExpiresAt - ToDo.Ports.NowMilliseconds()) / 1000))
    questTitle = string.format("TIMED ~%d:%02d left · %s",
      math.floor(secondsLeft / 60), secondsLeft % 60, questTitle)
  end
  if levelPrefix then questTitle = levelPrefix .. questTitle end
  local taskText, detailText = ToDo.RouteOrdering.TaskObjectiveLabels(step, location)
  return questTitle, detailText ~= "" and (taskText .. " · " .. detailText) or taskText
end
ToDo.RouteOrdering.FormatRouteHeader = function(route, displayStepCount)
  route = type(route) == "table" and route or {}
  local heading = string.format("ROUTE TASKS (%d)",
    math.max(0, math.floor(tonumber(displayStepCount) or 0)))
  if route.routeBuildProvisional then
    if route.routeBuildPhase == "improvingPartial" then
      heading = heading .. " - IMPROVING PARTIAL ROUTE (GOAL NOT REACHED)"
    elseif route.routeBuildPhase == "firstSolution" then
      heading = heading .. " - NEAREST-FIRST DRAFT (SEARCHING FOR GOAL ROUTE)"
    elseif route.routeBuildPhase == "improving" then
      heading = heading .. " - FINDING A BETTER SOLUTION"
    else
      heading = heading .. (route.routeBuildGoalUnverified
        and " - NEAREST-FIRST DRAFT (GOALS NOT CHECKED)"
        or " - ROUTE ORDERING")
    end
  else
    local search = route.goalSearch
    if type(search) == "table"
      and (search.status == "partial" or search.partial == true) then
      heading = heading .. " - PARTIAL ROUTE (GOAL NOT REACHED)"
    elseif type(search) == "table"
      and (search.status == "optimalWithinCandidates" or search.status == "bestFound") then
      heading = heading .. " - BEST ROUTE"
      if search.exact then
        heading = heading .. " (OPTIMAL)"
      else
        heading = heading .. " (NOT PROVEN OPTIMAL)"
      end
    end
  end

  local estimates = {}
  local seconds = route.estimatedTravelSeconds
  if Number(seconds) and seconds >= 0 then
    seconds = math.floor(seconds)
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    local remainingSeconds = seconds % 60
    local duration
    if hours > 0 then
      duration = string.format("%dh %02dm", hours, minutes)
    else
      duration = string.format("%dm %02ds", minutes, remainingSeconds)
    end
    estimates[#estimates + 1] = "Estimated total travel: " .. duration
  end
  if Number(route.projectedRouteXP) and route.projectedRouteXP >= 0
    and Number(route.projectedPlayerLevelAfter) then
    estimates[#estimates + 1] = string.format("Projected path XP: %d",
      math.floor(route.projectedRouteXP + 0.5))
  elseif #route > 0 then
    estimates[#estimates + 1] = "Projected path XP unavailable"
  end
  return heading, #estimates > 0 and table.concat(estimates, " · ") or nil
end

local function SearchStopReason(search)
  if search.cancelled then return "you stopped the search" end
  if Number(search.timeBudgetMinutes) then
    return string.format("%d-min time limit", search.timeBudgetMinutes)
  end
  local reason = search.terminationReason
  if reason == "maxExpansions" and Number(search.maxExpansions) then
    return string.format("%d-state search limit", search.maxExpansions)
  end
  if reason == "maxQueuedStates" and Number(search.maxQueuedStates) then
    return string.format("%d-state queue limit", search.maxQueuedStates)
  end
  if (reason == "maxDepth" or search.depthLimitReached) and Number(search.maxDepth) then
    return string.format("%d-action depth limit", search.maxDepth)
  end
end

-- What the displayed route is and why its search stopped, for the window header.
ToDo.RouteOrdering.SearchOutcome = function(route, building, hasIncumbent, paused)
  route = type(route) == "table" and route or {}
  if building and paused then
    return {
      label = "Paused",
      tone = "info",
      detail = "The search is retained. Resume to continue looking for a faster route.",
    }
  end
  if building then
    if type(route.goalSearch) == "table" and route.goalSearch.validationPending then
      return {
        label = "Searching · progress awaiting validation",
        tone = "warn",
        detail = "Character progress changed; the displayed route has not yet been revalidated.",
      }
    end
    if #route > 0 and hasIncumbent == false then
      return {
        label = "Searching · showing previous route",
        tone = "info",
        detail = "The previous route remains visible until the new search finds a route.",
      }
    end
    if type(route.goalSearch) == "table" and route.goalSearch.approximate then
      return {
        label = "Searching · validated, approximate",
        tone = "warn",
        detail = "The displayed route was replayed against current progress. The search continues from its earlier snapshot, so optimality is not proven.",
      }
    end
    if #route > 0 and route.routeBuildGoalUnverified then
      return {
        label = "Draft · nearest-first order, goals not checked",
        tone = "warn",
        detail = "This list is the quick nearest-first draft. The goal search is still looking for its first route that reaches the selected goals.",
      }
    end
    return {
      label = #route > 0 and "Searching · showing best so far" or "Searching",
      tone = "info",
      detail = "The search is still running; the list updates when it finds a better route.",
    }
  end
  if #route == 0 then return nil end
  local search = route.goalSearch
  if type(search) ~= "table" then
    return {
      label = "Travel-time order · no goal search",
      tone = "info",
      detail = "No goal search ran; tasks are ordered by estimated travel time without an optimality proof.",
    }
  end
  local stopped = SearchStopReason(search)
  local stoppedText = stopped and ("stopped: " .. stopped)
  if search.status == "rechecking" then
    return {
      label = "Rechecking · optimization restarting",
      tone = "info",
      detail = "Character progress was applied to the prepared inputs; the previous route remains visible while optimization restarts.",
    }
  end
  if search.snapshotChanged or search.status == "stale" then
    return {
      label = "Outdated · progress changed during search",
      tone = "warn",
      detail = "Your character changed while searching; this is the best route found before that. Rebuild to update it.",
    }
  end
  if search.approximate and not search.validationPending then
    return {
      label = search.partial and "Partial route · validated, approximate"
        or "Validated route · approximate",
      tone = "warn",
      detail = "The search used an earlier character snapshot. This route was replayed against current progress, but its optimality is not proven. Rebuild to search from current state.",
    }
  end
  if search.unverified then
    return {
      label = "Unverified preview · " .. (stoppedText or "no goal route found"),
      tone = "warn",
      detail = tostring(search.limitMessage or "The search stopped before verifying a goal route.")
        .. " The list is the travel-time ordering preview, not a verified goal route.",
    }
  end
  if search.status == "deadEnd" then
    return {
      label = "Search error · dead end",
      tone = "warn",
      detail = tostring(search.deadEnd and search.deadEnd.message
        or "The search reached a state where no remaining task can be done.")
        .. " This is a planner or task-data defect; see the route build log.",
    }
  end
  if search.partial or search.status == "partial" then
    return {
      label = "Partial route · " .. (stoppedText or "goal not reached"),
      tone = "warn",
      detail = "The goal is not reached by this simulated route. Complete these steps and rebuild for the rest.",
    }
  end
  local scope = string.format("%d candidate tasks, %d states explored.",
    Number(search.candidateCount) and search.candidateCount or 0,
    Number(search.expandedStates) and search.expandedStates or 0)
  if search.exact then
    return {
      label = "Optimal route · search complete",
      tone = "good",
      detail = "Proven shortest estimated time for the selected goals: " .. scope,
    }
  end
  local unproven = stoppedText
    or (Number(search.unestimatedCandidateCount) and search.unestimatedCandidateCount > 0
      and "search complete, some costs unestimated")
    or "not proven optimal"
  return {
    label = "Best found · " .. unproven,
    tone = "warn",
    detail = "Best verified route found, but not proven optimal: " .. scope,
  }
end
ToDo.RouteOrdering.ReorderAfterAction = function(stops, current, planner, delta,
    travelTimeOverride)
  if type(delta) ~= "table" or delta.status ~= "confirmed" then
    return nil, false, nil, "A confirmed action delta is required to reorder the route."
  end
  return OrderStops(stops, current, planner, travelTimeOverride,
    nil, true, false)
end

local function DurationText(seconds)
  if not Number(seconds) or seconds < 0
    or seconds == math.huge or seconds == -math.huge then
    return
  end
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

local function ClearTomTomWaypoint()
  if not tomTomWaypointUID then return true end
  if type(TomTom) ~= "table" or type(TomTom.RemoveWaypoint) ~= "function" then
    return false, "TomTom is unavailable; its current waypoint could not be removed."
  end
  local removed, message = pcall(TomTom.RemoveWaypoint, TomTom, tomTomWaypointUID)
  if not removed then return false, "TomTom could not remove its current waypoint: " .. tostring(message) end
  tomTomWaypointUID = nil
  return true
end

local function RemoveTomTomWaypoint()
  local hadWaypoint = tomTomWaypointUID ~= nil
  local removed, message = ClearTomTomWaypoint()
  if removed and hadWaypoint then
    ToDo.LogDiagnostic("Route navigation", "Removed ToDo Tracker's temporary TomTom waypoint.")
  end
  return removed, message
end

-- The arrow points straight at the place to walk to now.
local function AddTomTomWaypoint(point, title)
  local removed, removeMessage = RemoveTomTomWaypoint()
  if not removed then return false, removeMessage end
  if type(TomTom) ~= "table" or type(TomTom.AddWaypoint) ~= "function" then
    return false, "TomTom is not loaded; its arrow could not be enabled."
  end
  local map, x, y = TomTomMapPoint(point)
  if not map then return false, "MapWise could not convert this task to TomTom map coordinates." end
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
  ToDo.LogDiagnostic("Route navigation", "Added a temporary TomTom waypoint: " .. tostring(title))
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
  -- Checkpoints off: MapWise's waypoint targets the route's destination (the
  -- place to walk to now) instead of points along its walking path.
  local stored, storeMessage = pcall(worldNavigation.StoreEnabled, worldNavigation, false)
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
    if generation ~= mapWiseRouteGeneration or not windows.frame or activeStepIndex ~= index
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
    if generation ~= mapWiseRouteGeneration or not windows.frame or activeStepIndex ~= index then return end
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
  local travelPath
  if ToDo._taskListMode == true
    and type(ToDo._taskListTravelPath) == "function" then
    travelPath = ToDo._taskListTravelPath
  else
    travelPath = type(routeOrdering) == "table" and routeOrdering.TravelPath
  end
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

  local pairKey = string.format("%.17g:%.17g:%.17g:%s>%.17g:%.17g:%.17g:%s",
    origin.c, origin.x, origin.y, tostring(origin.dungeonRegionKey or ""),
    destination.c, destination.x, destination.y,
    tostring(destination.dungeonRegionKey or ""))
  local cachedLegs = cache.legsByPair[pairKey]
  if cachedLegs then return cachedLegs end

  local legs = {}
  local fromRegion, toRegion = origin.dungeonRegionKey, destination.dungeonRegionKey
  if fromRegion ~= toRegion then
    if fromRegion then
      legs[#legs + 1] = { k = "dungeonExit", dungeonName = origin.dungeonName }
    end
    local worldLegs = travelPath(origin, destination)
    for _, leg in ipairs(type(worldLegs) == "table" and worldLegs or {}) do
      legs[#legs + 1] = leg
    end
    if toRegion then
      legs[#legs + 1] = { k = "dungeonEntry", a = destination,
        dungeonName = destination.dungeonName, s = 2400 }
    end
  elseif not fromRegion then
    local worldLegs = travelPath(origin, destination)
    legs = type(worldLegs) == "table" and worldLegs or {}
  end
  cache.legsByPair[pairKey] = legs
  return legs
end

local TRAVEL_VERBS = {
  flight = "Fly",
  boat = "Boat",
  zeppelin = "Zeppelin",
  tram = "Tram",
}

-- One label per transport leg, shared by travel rows and waypoint titles.
ToDo.RouteOrdering.TravelLegLabel = function(leg)
  if leg.k == "dungeonEntry" then
    return "Enter " .. tostring(leg.dungeonName or "the dungeon")
  elseif leg.k == "dungeonExit" then
    return "Leave " .. tostring(leg.dungeonName or "the dungeon")
  end
  return string.format("%s: %s -> %s", TRAVEL_VERBS[leg.k] or "Travel",
    StepLocation({ point = leg.a }), StepLocation({ point = leg.b }))
end

ToDo.RouteOrdering.TravelBreakdownPoint = function(point)
  if type(point) ~= "table" then return "unknown point" end
  local name = point.targetName or point.name or point.n
  local coordinates = string.format("c%s %.1f, %.1f",
    tostring(point.c), tonumber(point.x) or 0, tonumber(point.y) or 0)
  return type(name) == "string" and name ~= ""
    and (name .. " (" .. coordinates .. ")") or coordinates
end

ToDo.RouteOrdering.TravelBreakdownSeconds = function(seconds)
  return type(seconds) == "number" and seconds >= 0
    and string.format("%.1fs (%.1fm)", seconds, seconds / 60) or "n/a"
end

ToDo.RouteOrdering.PointZoneName = function(point, zoneOverride)
  local zone = zoneOverride
  if zone == nil or zone == "" then
    zone = type(point) == "table"
      and (point.zoneName or point.zone or point.zoneID or point.mapID) or nil
  end
  if type(zone) == "string" and zone ~= "" and not tonumber(zone) then
    return zone
  end
  local mapID = tonumber(zone)
  if mapID and mapID > 0 then return MapName(mapID) or ("Map " .. tostring(mapID)) end
end

ToDo.RouteOrdering.PrintTravelBreakdown = function(questID)
  questID = tonumber(questID)
  if not questID then
    print("|cff66ccffToDoTracker|r Usage: /todotravel <questID>")
    return false
  end

  local steps = ToDo._taskListMode and ToDo._taskListSteps or routeSteps
  local step
  for _, candidate in ipairs(type(steps) == "table" and steps or {}) do
    if tonumber(candidate.questID) == questID then
      step = candidate
      break
    end
  end
  if not step then
    print("|cff66ccffToDoTracker|r Quest " .. tostring(questID)
      .. " is not present in the current task list or route.")
    return false
  end
  local stepPoint = ToDo.TaskListEstimates.GetCurrent(step, "point")
  if not HasWorldPoint(stepPoint) then
    print("|cff66ccffToDoTracker|r Quest " .. tostring(questID)
      .. " is present, but its route step has no valid world point (kind="
      .. tostring(step.kind or "unknown") .. ", routeKey="
      .. tostring(step.routeKey or "unknown") .. ", noLocation="
      .. tostring(step.noLocation == true) .. ").")
    return false
  end

  local playerOK, origin = pcall(ToDo.WorldContext.Player)
  if not playerOK or not HasWorldPoint(origin) then
    print("|cff66ccffToDoTracker|r The current player world position is unavailable.")
    return false
  end
  local travelTime = ToDo._taskListMode and ToDo._taskListTravelTime or routeTravelTime
  if type(travelTime) ~= "function" then
    print("|cff66ccffToDoTracker|r The travel-time model is unavailable.")
    return false
  end
  local totalOK, total = pcall(travelTime, origin, stepPoint)
  if not totalOK or type(total) ~= "number" or total < 0
    or total >= UNREACHABLE_TRAVEL_TIME then
    print("|cff66ccffToDoTracker|r Travel time could not be calculated for Quest "
      .. tostring(questID) .. ".")
    return false
  end

  local walkingTime = ToDo._taskListMode and ToDo._taskListWalkingTime
  local travelPath = ToDo.RouteOrdering.TravelPath
  local legs = type(travelPath) == "function"
    and travelPath(origin, stepPoint) or {}
  print("|cff66ccffToDoTracker|r Quest " .. tostring(questID) .. ": "
    .. ToDo.RouteOrdering.TravelBreakdownPoint(origin) .. " -> "
    .. ToDo.RouteOrdering.TravelBreakdownPoint(stepPoint))
  print("|cff66ccffToDoTracker|r Model total: "
    .. ToDo.RouteOrdering.TravelBreakdownSeconds(total))

  if type(walkingTime) ~= "function" then
    print("|cff66ccffToDoTracker|r Walking breakdown is unavailable for this model.")
    return true
  end

  local movementOK, movement = pcall(ToDo.WorldContext.Movement)
  if movementOK and type(movement) == "table" then
    for _, option in ipairs(movement) do
      if type(option) == "table" then
        print("|cff66ccffToDoTracker|r Movement option: "
          .. tostring(option.name or "unnamed") .. " "
          .. tostring(option.speed or "?") .. " yd/s, cast "
          .. tostring(option.cast or 0) .. "s")
      end
    end
  else
    movement = nil
    print("|cff66ccffToDoTracker|r Movement options are unavailable.")
  end

  local function walkingDetail(from, to)
    local geometry = ToDo.WorldGeometry
    if type(geometry) ~= "table"
      or type(geometry.WalkingDistance) ~= "function"
      or type(geometry.WalkTime) ~= "function"
      or type(movement) ~= "table" then
      return "distance/speed unavailable"
    end
    local distance = geometry.WalkingDistance(from, to)
    local recomputed, speedName = geometry.WalkTime(distance, movement)
    if type(distance) ~= "number" or type(recomputed) ~= "number" then
      return "distance/speed unavailable"
    end
    return string.format("%.1f yd via %s; recomputed %s",
      distance, tostring(speedName or "unknown"),
      ToDo.RouteOrdering.TravelBreakdownSeconds(recomputed))
  end

  local current, breakdown = origin, 0
  for _, leg in ipairs(legs) do
    local walkOK, walkSeconds = pcall(walkingTime, current, leg.a)
    if walkOK and type(walkSeconds) == "number" and walkSeconds >= 0 then
      breakdown = breakdown + walkSeconds
      print("|cff66ccffToDoTracker|r Walk to "
        .. ToDo.RouteOrdering.TravelBreakdownPoint(leg.a) .. ": "
        .. ToDo.RouteOrdering.TravelBreakdownSeconds(walkSeconds) .. " ("
        .. walkingDetail(current, leg.a) .. ")")
    else
      print("|cff66ccffToDoTracker|r Walk to "
        .. ToDo.RouteOrdering.TravelBreakdownPoint(leg.a) .. ": n/a")
    end
    local transitSeconds = tonumber(leg.s)
    if transitSeconds and transitSeconds >= 0 then
      breakdown = breakdown + transitSeconds
      print("|cff66ccffToDoTracker|r "
        .. ToDo.RouteOrdering.TravelLegLabel(leg) .. ": "
        .. ToDo.RouteOrdering.TravelBreakdownSeconds(transitSeconds))
    end
    current = leg.b or current
  end

  local walkOK, walkSeconds = pcall(walkingTime, current, stepPoint)
  if walkOK and type(walkSeconds) == "number" and walkSeconds >= 0 then
    breakdown = breakdown + walkSeconds
    print("|cff66ccffToDoTracker|r Walk to "
      .. ToDo.RouteOrdering.TravelBreakdownPoint(stepPoint) .. ": "
      .. ToDo.RouteOrdering.TravelBreakdownSeconds(walkSeconds) .. " ("
      .. walkingDetail(current, stepPoint) .. ")")
  else
    print("|cff66ccffToDoTracker|r Walk to "
      .. ToDo.RouteOrdering.TravelBreakdownPoint(stepPoint) .. ": n/a")
  end
  print("|cff66ccffToDoTracker|r Breakdown total: "
    .. ToDo.RouteOrdering.TravelBreakdownSeconds(breakdown))
  return true
end

ToDo.RouteOrdering.PrintTravelStatus = function(questID)
  local state = ToDo._nearestTaskListState or {}
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db and db.taskListOrdering)
  local steps = ToDo._taskListMode and ToDo._taskListSteps or routeSteps
  print("|cff66ccffToDoTracker|r Travel status:")
  print("|cff66ccffToDoTracker|r Task list mode=" .. tostring(ToDo._taskListMode == true)
    .. " ordering=" .. tostring(ordering)
    .. " pathActive=" .. tostring(ToDo._taskListPathActive == true)
    .. " moving=" .. tostring(state.moving == true)
    .. " movementCheck=" .. tostring(state.movementResortCheckScheduled == true))
  local planSearch = type(steps) == "table" and type(steps.goalSearch) == "table"
    and steps.goalSearch or {}
  print("|cff66ccffToDoTracker|r Route plan steps="
    .. tostring(type(steps) == "table" and #steps or 0)
    .. " provisional=" .. tostring(type(steps) == "table"
      and steps.routeBuildProvisional == true)
    .. " searchStatus=" .. tostring(planSearch.status or "unavailable")
    .. " templatePreserved=" .. tostring(planSearch.publishedBestRoutePreserved == true))
  print("|cff66ccffToDoTracker|r refreshPending="
    .. tostring(state.refreshPending == true)
    .. " refreshTimer=" .. tostring(state.refreshScheduled == true)
    .. " snapshotJob=" .. tostring(activePlannerInputSnapshotJob ~= nil)
    .. " travelModelJob=" .. tostring(ToDo._taskListTravelModelJob ~= nil)
    .. " orderingJob=" .. tostring(ToDo._taskListOrderingJob ~= nil)
    .. " questCompletionJob=" .. tostring(ToDo._taskListQuestCompletionJob ~= nil))

  local playerOK, origin, originError = pcall(ToDo.WorldContext.Player)
  if not playerOK or not HasWorldPoint(origin) then
    print("|cff66ccffToDoTracker|r Current origin: unavailable ("
      .. tostring(playerOK and originError or origin) .. ")")
    return false
  end
  print("|cff66ccffToDoTracker|r Current origin: "
    .. ToDo.RouteOrdering.TravelBreakdownPoint(origin))

  local target
  for _, candidate in ipairs(type(steps) == "table" and steps or {}) do
    if not questID or tonumber(candidate.questID) == tonumber(questID) then
      target = candidate
      break
    end
  end
  if not target then
    print("|cff66ccffToDoTracker|r No matching task row was found.")
    return false
  end
  local cachedTravel = tonumber(ToDo.TaskListEstimates.GetCurrent(
    target, "estimatedTravelSeconds"))
  local cachedTotal = tonumber(ToDo.TaskListEstimates.GetCurrent(
    target, "estimatedTotalSeconds"))
  print("|cff66ccffToDoTracker|r Row "
    .. tostring(target.questID or target.routeKey or "unknown")
    .. " cached travel=" .. ToDo.RouteOrdering.TravelBreakdownSeconds(cachedTravel)
    .. " total=" .. ToDo.RouteOrdering.TravelBreakdownSeconds(cachedTotal))

  local travelTime = ToDo._taskListMode and ToDo._taskListTravelTime or routeTravelTime
  local targetPoint = ToDo.TaskListEstimates.GetCurrent(target, "point")
  local pointState = type(targetPoint) ~= "table" and "missing"
    or HasWorldPoint(targetPoint) and "valid" or "invalid"
  local rawZone = target.zoneName or type(targetPoint) == "table"
    and (targetPoint.zoneName or targetPoint.zone or targetPoint.zoneID or targetPoint.mapID)
  local zoneName = ToDo.RouteOrdering.PointZoneName(targetPoint, target.zoneName)
  local routeCandidateCount = type(target.routeCandidates) == "table"
    and #target.routeCandidates or 0
  local pointCandidateCount = type(target.points) == "table" and #target.points or 0
  local candidates = type(target.routeCandidates) == "table"
      and #target.routeCandidates > 0 and target.routeCandidates
    or type(target.points) == "table" and target.points or {}
  local firstCandidate = candidates[1]
  local firstCandidateState = not firstCandidate and "missing"
    or HasWorldPoint(firstCandidate) and "valid" or "invalid"
  local firstCandidateCoordinates = HasWorldPoint(firstCandidate)
    and (tostring(firstCandidate.c) .. ":" .. tostring(firstCandidate.x)
      .. "," .. tostring(firstCandidate.y)) or "n/a"
  local firstCandidateZone = ToDo.RouteOrdering.PointZoneName(firstCandidate)
  print("|cff66ccffToDoTracker|r Task context kind="
    .. tostring(target.kind or "unknown")
    .. " routeKey=" .. tostring(target.routeKey or "unknown")
    .. " point=" .. pointState
    .. " noLocation=" .. tostring(target.noLocation == true)
    .. " dungeonRegion=" .. tostring(target.dungeonRegionKey or "none")
    .. " routeCandidates=" .. tostring(routeCandidateCount)
    .. " points=" .. tostring(pointCandidateCount)
    .. " zone=" .. tostring(zoneName or rawZone or "unavailable")
    .. " candidatePoint=" .. firstCandidateState
    .. " candidateCoords=" .. firstCandidateCoordinates
    .. " candidateZone=" .. tostring(firstCandidateZone or "unavailable"))
  if type(travelTime) ~= "function" then
    print("|cff66ccffToDoTracker|r Fresh comparison unavailable: travel model is not built for this ordering.")
    return true
  end
  if not HasWorldPoint(targetPoint) then
    print("|cff66ccffToDoTracker|r Fresh comparison unavailable: selected route point is missing or invalid.")
    return true
  end
  local liveOK, liveTravel = pcall(travelTime, origin, targetPoint)
  print("|cff66ccffToDoTracker|r Fresh travel="
    .. (liveOK and ToDo.RouteOrdering.TravelBreakdownSeconds(liveTravel) or "n/a"))
  return true
end

if type(SlashCmdList) == "table" then
  SLASH_TODOTRAVEL1 = "/todotravel"
  SlashCmdList.TODOTRAVEL = function(message)
    local command = type(message) == "string" and message:lower():match("^%s*(.-)%s*$") or ""
    local statusID = command:match("^status%s*(%d*)$")
    if command == "status" or statusID then
      ToDo.RouteOrdering.PrintTravelStatus(tonumber(statusID))
    else
      ToDo.RouteOrdering.PrintTravelBreakdown(message)
    end
  end
end

local function CurrentTravelPath()
  if ToDo._taskListMode == true
    and type(ToDo._taskListTravelPath) == "function" then
    return ToDo._taskListTravelPath
  end
  return ToDo.RouteOrdering.TravelPath
end

-- Walk to the first boarding point, but describe a contiguous same-continent
-- flight chain by its direct destination instead of its intermediate hubs.
ToDo.RouteOrdering.WalkTarget = function(step)
  local travelPath = CurrentTravelPath()
  local context = ToDo.WorldContext
  if type(travelPath) == "function" and type(context) == "table"
    and type(context.Player) == "function" then
    local playerOK, player = pcall(context.Player)
    if playerOK and HasWorldPoint(player) then
      local stepPoint = ToDo.TaskListEstimates.GetCurrent(step, "point")
      local legsOK, legs = pcall(travelPath, player, stepPoint)
      local first = legsOK and type(legs) == "table" and legs[1]
      if type(first) == "table" and HasWorldPoint(first.a) then
        local displayedLeg = first
        if first.k == "flight" and HasWorldPoint(first.b)
          and first.a.c == first.b.c then
          local destination = first.b
          for index = 2, #legs do
            local leg = legs[index]
            if type(leg) ~= "table" or leg.k ~= "flight"
              or not SameWorldPoint(destination, leg.a)
              or leg.a.c ~= first.a.c or leg.b.c ~= first.a.c then
              break
            end
            destination = leg.b
          end
          if destination ~= first.b then
            displayedLeg = { k = "flight", a = first.a, b = destination }
          end
        end
        return first.a, "ToDo Tracker: "
          .. ToDo.RouteOrdering.TravelLegLabel(displayedLeg)
      end
    end
  end
  local title = "ToDo Tracker: " .. tostring(step.questTitle or "Task")
  if step.objectiveText then
    title = title .. " - " .. tostring(step.objectiveText)
  elseif step.kind == "turnin" then
    title = title .. " - turn in"
  end
  return ToDo.TaskListEstimates.GetCurrent(step, "point"), title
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
      local stepPoint = ToDo.TaskListEstimates.GetCurrent(step, "point")
      for _, leg in ipairs(ToDo.RouteOrdering.GetTravelLegs(origin, stepPoint)) do
        if leg.k == "flight" or leg.k == "boat"
          or leg.k == "zeppelin" or leg.k == "tram"
          or leg.k == "dungeonEntry" or leg.k == "dungeonExit" then
          stepLegs[#stepLegs + 1] = { leg = leg }
          legCount = legCount + 1
        end
      end
      legsByStep[index] = stepLegs
      if HasWorldPoint(stepPoint) then origin = stepPoint end
    end
  end
  return legsByStep, legCount
end

local function StepDungeonName(step, dungeonNames)
  if type(step) ~= "table" or step.kind == "dungeonEntry" then return nil end
  local region = type(step.dungeonRegion) == "table" and step.dungeonRegion
  local name = region and region.dungeonName
  if type(name) == "string" and name ~= "" then return name end
  dungeonNames = type(dungeonNames) == "table" and dungeonNames or {}
  for _, key in ipairs(step.requiredStopKeys or {}) do
    name = dungeonNames[key]
    if type(name) == "string" and name ~= "" then return name end
  end
  name = step.requiredZoneName or step.dungeonName
  if type(name) == "string" and name ~= "" then return name end
  local point = ToDo.TaskListEstimates.GetCurrent(step, "point")
  if type(point) == "table" then
    name = point.dungeonName or point.questieDungeonName
    if type(name) == "string" and name ~= "" then return name end
  end
  return nil
end

ToDo.RouteOrdering.DungeonNameForTask = StepDungeonName

-- Dungeon tasks get an explicit label; entrance stops stay in the outdoor zone.
local function StepZoneName(step, dungeonNames)
  local dungeonName = StepDungeonName(step, dungeonNames)
  if dungeonName then return "Dungeon: " .. dungeonName end
  local point = ToDo.TaskListEstimates.GetCurrent(step, "point")
  return ToDo.RouteOrdering.PointZoneName(point, type(step) == "table" and step.zoneName)
end

ToDo.RouteOrdering.BuildDisplaySteps = function(routeStops, travelLegsByStep,
  unmappedAfterRouteKey, displayOptions)
  local displaySteps = {}
  local dungeonNames = {}
  local visibleSteps = type(displayOptions) == "table"
    and displayOptions.visibleSteps or nil
  local showSatisfied = type(displayOptions) == "table"
    and displayOptions.showSatisfied == true
  for _, step in ipairs(routeStops or {}) do
    if step.kind == "dungeonEntry" and step.routeKey and step.dungeonName then
      dungeonNames[step.routeKey] = step.dungeonName
    end
  end
  local currentZone
  for index, step in ipairs(routeStops or {}) do
    local visible = type(visibleSteps) ~= "table"
      or visibleSteps[index] == true
    if visible and (showSatisfied or step.objectiveSatisfied ~= true) then
      for _, travel in ipairs(travelLegsByStep[index] or {}) do
        displaySteps[#displaySteps + 1] = {
          type = "travel",
          stepIndex = index,
          leg = travel.leg or travel,
        }
      end
      local zone = StepZoneName(step, dungeonNames)
      if zone ~= currentZone then
        if zone then
          displaySteps[#displaySteps + 1] = { type = "zone", stepIndex = index, name = zone }
        end
        currentZone = zone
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

-- Travel legs need a full path search per edge, so resolve them on first read.
local lazyTaskEdgeLegs = {
  __index = function(edge, key)
    if key ~= "legs" then return nil end
    local legs = ToDo.RouteOrdering.GetTravelLegs(edge.from, edge.to)
    rawset(edge, "legs", legs)
    return legs
  end,
}

ToDo.RouteOrdering.BuildTaskEdges = function(stops, travelTime, bindPoint)
  local edges = {}
  local previousPoint = stops and stops[1] and stops[1].point
  for index = 2, #(stops or {}) do
    local step = stops[index]
    local from = previousPoint
    if step.hearthstoneBefore and HasWorldPoint(bindPoint) then
      from = bindPoint
    end
    local to = step.point
    if step.noLocation == true and not HasWorldPoint(to) then to = from end
    local missingLocation = not HasWorldPoint(from) or not HasWorldPoint(to)
    local seconds = not missingLocation and type(travelTime) == "function"
      and travelTime(from, to) or nil
    local distance
    if HasWorldPoint(from) and HasWorldPoint(to) and from.c == to.c
      and type(WorldGeometry) == "table" and type(WorldGeometry.Distance) == "function" then
      local measured, value = pcall(WorldGeometry.Distance, from, to)
      if measured and Number(value) and value >= 0 then distance = value end
    end
    edges[index] = {
      from = from,
      to = to,
      seconds = seconds,
      distance = distance,
      missingLocation = missingLocation,
      hearthstone = step.hearthstoneBefore == true and from == bindPoint,
    }
    setmetatable(edges[index], lazyTaskEdgeLegs)
    previousPoint = to
  end
  -- Item source alternatives cost a travel estimate per candidate, so they are
  -- resolved only for rows that are drawn. `false` means no alternatives.
  edges.sourceOptions = setmetatable({}, {
    __index = function(options, index)
      local step = type(index) == "number" and stops and stops[index]
      if not step then return nil end
      local origin = edges[index] and edges[index].from
      local value = ToDo.RouteOrdering.ItemSourceOptions(step, origin, travelTime)
      value = #value > 0 and value or false
      rawset(options, index, value)
      return value
    end,
  })
  return edges
end

ToDo.RouteOrdering.BindTaskListEdgeSources = function(edges, stops, travelTime)
  if type(edges) ~= "table" or type(stops) ~= "table" then
    return nil, "Task-list edges or ordered task records are unavailable."
  end
  edges.sourceOptions = setmetatable({}, {
    __index = function(options, index)
      local step = type(index) == "number" and stops[index]
      if not step then return nil end
      local originPoint = edges[index] and edges[index].from
      local value = ToDo.RouteOrdering.ItemSourceOptions(
        step, originPoint, travelTime)
      value = #value > 0 and value or false
      rawset(options, index, value)
      return value
    end,
  })
  return edges
end

ToDo.RouteOrdering.BuildTaskListEdges = function(stops, origin, travelTime, ordering)
  local edges = {}
  local current = origin
  for index, step in ipairs(stops or {}) do
    local point = ToDo.TaskListEstimates.GetCurrent(step, "point")
    local from = ordering == "path" and current or origin
    edges[index] = {
      from = from,
      to = type(step) == "table" and point or nil,
    }
    if ordering == "path" and type(step) == "table" and HasWorldPoint(point) then
      current = point
    end
  end
  return ToDo.RouteOrdering.BindTaskListEdgeSources(edges, stops, travelTime)
end

local SOURCE_OPTION_LABELS = {
  auctionHouse = "Auction House",
  auctionHouseAndbank = "Auction House + Bank",
  bankAndauctionHouse = "Bank + Auction House",
  bankAndfarming = "Bank + Farm",
  bankAndvendor = "Bank + Vendor",
  bankAndcrafting = "Bank + Craft",
  bank = "Bank",
  craftingAndbank = "Craft + Bank",
  vendor = "Vendor",
  vendorAndbank = "Vendor + Bank",
  farming = "Farm",
  farmingAndbank = "Farm + Bank",
  crafting = "Craft",
}

local function MoneyText(copper)
  copper = math.floor(copper + 0.5)
  local parts = {}
  local gold, silver = math.floor(copper / 10000), math.floor(copper / 100) % 100
  if gold > 0 then parts[#parts + 1] = gold .. "g" end
  if silver > 0 then parts[#parts + 1] = silver .. "s" end
  if copper % 100 > 0 or #parts == 0 then parts[#parts + 1] = copper % 100 .. "c" end
  return table.concat(parts, " ")
end

local function AgeText(seconds)
  if not Number(seconds) or seconds < 3600 then return "<1h" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. "h" end
  return math.floor(seconds / 86400) .. "d"
end

local function BankItemCount(itemID)
  local snapshot = Number(itemID) and BankSnapshot()
  return snapshot and (tonumber(snapshot.items[itemID]
    or snapshot.items[tostring(itemID)]) or 0) or 0, snapshot
end
ToDo.BankItemCount = BankItemCount

ToDo.RouteOrdering.BankSourceOptions = function(itemID, origin, travelTime, onWork)
  local stored, snapshot = BankItemCount(itemID)
  if stored <= 0 then return {} end
  local function continueWork(detail)
    return type(onWork) ~= "function" or onWork(detail) ~= false
  end
  local game = type(ToDo.Ports) == "table" and ToDo.Ports.Get("wow")
  local playerFaction
  if type(game) == "table" and type(game.UnitFactionGroup) == "function" then
    local ok, faction = pcall(game.UnitFactionGroup, "player")
    if ok and (faction == "Alliance" or faction == "Horde") then
      playerFaction = faction
    end
  end
  local function factionCompatible(point)
    local faction = point.bankFaction
    return not playerFaction
      or faction ~= "Alliance" and faction ~= "Horde"
      or faction == playerFaction
  end
  local function locationKey(point)
    if not HasWorldPoint(point) then return nil end
    return table.concat({
      tostring(point.c), string.format("%.5f", point.x),
      string.format("%.5f", point.y),
    }, ":")
  end
  local locations, seen = {}, {}
  local snapshotIndex = 0
  for key, point in pairs(type(snapshot.locations) == "table"
      and snapshot.locations or {}) do
    snapshotIndex = snapshotIndex + 1
    if not continueWork(string.format(
        "reading stored bank location %d", snapshotIndex)) then
      return nil, false
    end
    locations[#locations + 1] = { key = tostring(key), point = point }
    local pointKey = locationKey(point)
    if pointKey then seen[pointKey] = true end
  end
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) == "table" and type(catalog.GetBankerPoints) == "function" then
    local points, catalogError = catalog.GetBankerPoints()
    if type(points) == "table" then
      for index, point in ipairs(points) do
        if not continueWork(string.format(
            "checking catalog bank location %d/%d", index, #points)) then
          return nil, false
        end
        local key = locationKey(point)
        if key and not seen[key] then
          seen[key] = true
          locations[#locations + 1] = { key = "MapWise:" .. tostring(index), point = point }
        end
      end
    elseif catalogError and not ToDo.RouteOrdering._reportedBankCatalogError
      and type(ToDo.LogDiagnostic) == "function" then
      ToDo.RouteOrdering._reportedBankCatalogError = true
      ToDo.LogDiagnostic("Bank locations", tostring(catalogError))
    end
  end
  local function travelSeconds(point)
    if HasWorldPoint(origin) and type(travelTime) == "function" then
      local ok, value = pcall(travelTime, origin, point)
      if ok and Number(value) and value >= 0
        and value < UNREACHABLE_TRAVEL_TIME then
        return value
      end
    end
  end
  local options = {}
  for index, location in ipairs(locations) do
    if not continueWork(string.format(
        "estimating bank location %d/%d", index, #locations)) then
      return nil, false
    end
    local point = location.point
    if HasWorldPoint(point) and factionCompatible(point) then
      options[#options + 1] = {
        category = "bank",
        point = point,
        seconds = travelSeconds(point),
        stored = stored,
        scannedAt = tonumber(snapshot.scannedAt) or 0,
      }
    end
  end
  table.sort(options, function(left, right)
    local leftSeconds, rightSeconds = left.seconds or math.huge, right.seconds or math.huge
    if leftSeconds ~= rightSeconds then return leftSeconds < rightSeconds end
    local leftName, rightName = tostring(left.point.name or left.point.n or ""),
      tostring(right.point.name or right.point.n or "")
    if leftName ~= rightName then return leftName < rightName end
    if left.point.c ~= right.point.c then return left.point.c < right.point.c end
    if left.point.x ~= right.point.x then return left.point.x < right.point.x end
    return left.point.y < right.point.y
  end)
  return options
end

ToDo.RouteOrdering.BankSourceOption = function(itemID, origin, travelTime)
  local options = ToDo.RouteOrdering.BankSourceOptions(itemID, origin, travelTime)
  if #options == 0 then return nil end
  return options[1]
end

ToDo.RouteOrdering.ItemSourceCandidatePoints = function(task, onWork)
  local candidates, groups, seen = {}, {}, {}
  local function continueWork(detail)
    return type(onWork) ~= "function" or onWork(detail) ~= false
  end
  local sourcePoints = type(task) == "table" and type(task.routeCandidates) == "table"
      and task.routeCandidates or type(task) == "table" and task.points or {}
  local function add(point)
    local category = type(point) == "table" and point.itemSourceCategory
    if not category or category == "bank" or not HasWorldPoint(point) then return end
    local target = category == "farming" and point.dropNPCID
        or point.targetID or point.targetName or ""
    local key = table.concat({
      category, tostring(target), tostring(point.c),
      string.format("%.5f", point.x), string.format("%.5f", point.y),
    }, ":")
    if seen[key] then return end
    seen[key] = true
    local groupKey = category .. ":" .. tostring(target)
    groups[groupKey] = groups[groupKey] or {}
    groups[groupKey][#groups[groupKey] + 1] = point
  end
  for index, point in ipairs(sourcePoints) do
    if not continueWork(string.format(
        "collecting source point %d/%d", index, #sourcePoints)) then
      return nil, false
    end
    add(point)
  end
  if not continueWork("checking task point") then return nil, false end
  if type(task) == "table" then add(task.point) end
  local groupIndex, groupCount = 0, 0
  for _ in pairs(groups) do
    if not continueWork("counting item-source groups") then return nil, false end
    groupCount = groupCount + 1
  end
  for _, group in pairs(groups) do
    groupIndex = groupIndex + 1
    if not continueWork(string.format(
        "grouping item-source type %d/%d", groupIndex, groupCount)) then
      return nil, false
    end
    local representatives = group
    if #group > 1 then
      local keepGoing
      representatives, keepGoing = ToDo.QuestObjectiveProgress.ClusterPoints(
        group, TASK_LIST_NEAREST_POINT_CLUSTER_RADIUS, onWork)
      if keepGoing == false then return nil, false end
    end
    for index, point in ipairs(representatives) do
      if not continueWork(string.format(
          "adding representative point %d/%d", index, #representatives)) then
        return nil, false
      end
      candidates[#candidates + 1] = point
    end
  end
  return candidates, true
end

ToDo.RouteOrdering.EstimateItemCompletionPlan = function(
    task, origin, travelTime, playerLevel, candidatePoints, includeActivityTime,
    onWork)
  if type(task) ~= "table" or not Number(tonumber(task.itemSourceItemID))
    or type(travelTime) ~= "function" then
    return nil
  end
  local function continueWork(detail)
    return type(onWork) ~= "function" or onWork(detail) ~= false
  end
  local required = tonumber(task.inventoryRequired or task.objectiveRequired)
  local current = tonumber(task.inventoryCurrent or task.objectiveCurrent)
  local hasCount = required and required > 0 and current and current >= 0
  local deficit = hasCount and math.max(0, required - current) or 1
  if deficit <= 0 then
    return {
      category = "complete",
      point = task.point,
      travelSeconds = 0,
      activitySeconds = 0,
      totalSeconds = 0,
      options = {},
    }
  end

  local projection = ToDo.QuestXPProjection
  local function activitySeconds(point, count)
    if includeActivityTime == false then return 0 end
    if not projection or type(projection.EstimateStopTaskSeconds) ~= "function" then
      return tonumber(ToDo.TaskListEstimates.GetCurrent(
        task, "estimatedTaskSeconds")) or 0
    end
    local estimate = {}
    for key, value in pairs(task) do estimate[key] = value end
    estimate.point = point
    estimate.objectiveTaskType = estimate.objectiveTaskType or "collect"
    if hasCount then
      local adjustedCurrent = math.max(0, required - count)
      estimate.objectiveCurrent = adjustedCurrent
      estimate.inventoryCurrent = adjustedCurrent
      estimate.objectiveCurrentKnown = true
    end
    local seconds = projection.EstimateStopTaskSeconds(estimate, playerLevel)
    return Number(seconds) and seconds >= 0 and seconds or nil
  end
  local function legSeconds(from, point)
    if not HasWorldPoint(from) or not HasWorldPoint(point) then return nil end
    local ok, seconds = ToDo.RouteOrdering.CallTravelTime(travelTime, from, point)
    return ok and Number(seconds) and seconds >= 0
      and seconds < UNREACHABLE_TRAVEL_TIME and seconds or nil
  end
  local candidates = type(candidatePoints) == "table" and candidatePoints
    or ToDo.RouteOrdering.ItemSourceCandidatePoints(task)

  local dropRateByNPCID
  local function dropRateForNPCID(npcID)
    if not dropRateByNPCID then
      dropRateByNPCID = {}
      local targets = type(task.mobXPTargets) == "table" and task.mobXPTargets or {}
      for targetIndex, target in ipairs(targets) do
        if not continueWork(string.format(
            "indexing drop target %d/%d", targetIndex, #targets)) then
          return nil, false
        end
        local targetNPCID = type(target) == "table" and tonumber(target.npcID)
        local rate = type(target) == "table" and tonumber(target.dropRatePercent)
        if targetNPCID and Number(rate) and rate > 0 and rate <= 100
          and dropRateByNPCID[targetNPCID] == nil then
          dropRateByNPCID[targetNPCID] = rate
        end
      end
    end
    return dropRateByNPCID[npcID], true
  end

  local options = {}
  for index, point in ipairs(candidates) do
    if not continueWork(string.format(
        "estimating item source %d/%d travel", index, #candidates)) then
      return nil, false
    end
    local travel = legSeconds(origin, point)
    if not continueWork(string.format(
        "estimating item source %d/%d activity", index, #candidates)) then
      return nil, false
    end
    local activity = activitySeconds(point, deficit)
    if travel and activity then
      local option = {
        category = point.itemSourceCategory or "farming",
        point = point,
        travelSeconds = travel,
        activitySeconds = activity,
        totalSeconds = travel + activity,
        steps = {
          { category = point.itemSourceCategory or "farming",
            point = point, count = deficit },
        },
      }
      local targetID = tonumber(point.dropNPCID)
      if targetID then
        local rate, keepGoing = dropRateForNPCID(targetID)
        if not keepGoing then return nil, false end
        option.dropRatePercent = rate
      end
      options[#options + 1] = option
    end
  end

  local bankOptions, bankKeepGoing = ToDo.RouteOrdering.BankSourceOptions(
    task.itemSourceItemID, origin, travelTime, onWork)
  if bankKeepGoing == false then return nil, false end
  local stored = bankOptions[1] and bankOptions[1].stored or 0
  if hasCount and stored > 0 then
    local bankCount = math.min(deficit, stored)
    local remaining = deficit - bankCount
    for bankIndex, bank in ipairs(bankOptions) do
      if not continueWork(string.format(
          "estimating bank alternative %d/%d", bankIndex, #bankOptions)) then
        return nil, false
      end
      local bankLeg = legSeconds(origin, bank.point)
      if bankLeg and remaining == 0 then
        options[#options + 1] = {
          category = "bank",
          point = bank.point,
          travelSeconds = bankLeg,
          activitySeconds = 0,
          totalSeconds = bankLeg,
          stored = stored,
          steps = { { category = "bank", point = bank.point, count = bankCount } },
        }
      elseif bankLeg and remaining > 0 then
        for pointIndex, point in ipairs(candidates) do
          if not continueWork(string.format(
              "estimating bank/source combination %d/%d", pointIndex, #candidates)) then
            return nil, false
          end
          local secondLeg = legSeconds(bank.point, point)
          local activity = activitySeconds(point, remaining)
          if secondLeg and activity then
            options[#options + 1] = {
              category = "bankAnd" .. tostring(point.itemSourceCategory or "farm"),
              point = bank.point,
              travelSeconds = bankLeg + secondLeg,
              activitySeconds = activity,
              totalSeconds = bankLeg + secondLeg + activity,
              stored = stored,
              steps = {
                { category = "bank", point = bank.point, count = bankCount },
                { category = point.itemSourceCategory or "farming",
                  point = point, count = remaining },
              },
            }
          end
          local firstLeg = legSeconds(origin, point)
          local lastLeg = legSeconds(point, bank.point)
          if firstLeg and lastLeg and activity then
            options[#options + 1] = {
              category = tostring(point.itemSourceCategory or "farming") .. "Andbank",
              point = point,
              travelSeconds = firstLeg + lastLeg,
              activitySeconds = activity,
              totalSeconds = firstLeg + lastLeg + activity,
              stored = stored,
              steps = {
                { category = point.itemSourceCategory or "farming",
                  point = point, count = remaining },
                { category = "bank", point = bank.point, count = bankCount },
              },
            }
          end
        end
      end
    end
  end
  local bestByCategory = {}
  for index, option in ipairs(options) do
    if not continueWork(string.format(
        "selecting item-source option %d/%d", index, #options)) then
      return nil, false
    end
    local currentOption = bestByCategory[option.category]
    if not currentOption or option.totalSeconds < currentOption.totalSeconds then
      bestByCategory[option.category] = option
    end
  end
  options = {}
  local optionIndex, optionCount = 0, 0
  for _ in pairs(bestByCategory) do
    if not continueWork("counting item-source alternatives") then
      return nil, false
    end
    optionCount = optionCount + 1
  end
  for _, option in pairs(bestByCategory) do
    optionIndex = optionIndex + 1
    if not continueWork(string.format(
        "keeping item-source option %d/%d", optionIndex, optionCount)) then
      return nil, false
    end
    options[#options + 1] = option
  end
  table.sort(options, function(left, right)
    if left.totalSeconds ~= right.totalSeconds then
      return left.totalSeconds < right.totalSeconds
    end
    if tostring(left.category) ~= tostring(right.category) then
      return tostring(left.category) < tostring(right.category)
    end
    if left.point.c ~= right.point.c then return left.point.c < right.point.c end
    if left.point.x ~= right.point.x then return left.point.x < right.point.x end
    return left.point.y < right.point.y
  end)
  local best = options[1]
  if not best then return nil end
  for index, option in ipairs(options) do
    option.planned = index == 1
  end
  best.options = options
  return best
end

ToDo.RouteOrdering.ItemSourceOptions = function(step, origin, travelTime)
  local nearestPlan = type(step) == "table"
    and ToDo.TaskListEstimates.GetCurrent(step, "nearestSourcePlan")
  if type(nearestPlan) == "table"
    and type(nearestPlan.options) == "table" then
    return nearestPlan.options
  end
  local plan = type(step) == "table"
    and ToDo.RouteOrdering.EstimateItemCompletionPlan(
      step, origin, travelTime, nil, nil,
      not (db and db.taskListEstimateActivityTime == false))
  if plan and type(plan.options) == "table" and #plan.options > 0 then
    local options = plan.options
    local required = tonumber(step.inventoryRequired or step.objectiveRequired)
    local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
    if not (required and required > 0 and current ~= nil) then
      local bankOption = ToDo.RouteOrdering.BankSourceOption(
        step.itemSourceItemID, origin, travelTime)
      if bankOption then options[#options + 1] = bankOption end
    end
    return options, true
  end
  local bankOption = type(step) == "table"
    and ToDo.RouteOrdering.BankSourceOption(
      step.itemSourceItemID, origin, travelTime)
  local options = ToDo.QuestObjectiveRules.ItemSourceOptions(
    step, origin, travelTime, bankOption ~= nil
      or type(step) == "table" and step.recipeAcquisition == true)
  if bankOption then options[#options + 1] = bankOption end
  table.sort(options, function(left, right)
    if left.planned ~= right.planned then return left.planned == true end
    local leftSeconds, rightSeconds = left.seconds or math.huge, right.seconds or math.huge
    if leftSeconds ~= rightSeconds then return leftSeconds < rightSeconds end
    return left.category < right.category
  end)
  return options
end

local SOURCE_OPTION_ICONS = {
  auctionHouse = "Interface\\Icons\\INV_Misc_Coin_01",
  vendor = "Interface\\GossipFrame\\VendorGossipIcon",
  farming = "Interface\\Icons\\INV_Sword_04",
  crafting = "Interface\\Icons\\Trade_BlackSmithing",
  bank = "Interface\\Icons\\INV_Misc_Bag_10",
}

ToDo.RouteOrdering.HasSourceOptions = function(step)
  return type(step) == "table" and (ToDo.QuestObjectiveRules.HasItemSourceOptions(step)
    or BankItemCount(tonumber(step.itemSourceItemID)) > 0)
end

-- One mini card per item source option: where (title), price (Auctionator) or
-- drop chance and travel time from the previous task (detail), and the point
-- to navigate to. Banked copies are listed last and have no location.
ToDo.RouteOrdering.ItemSourceOptionCards = function(options, itemID)
  local auctionator = ToDo.Ports.Get("auctionator")
  local now = type(time) == "function" and time() or 0
  local function price(method)
    local lookup = type(auctionator) == "table" and auctionator[method]
    if type(lookup) ~= "function" or not Number(itemID) then return nil end
    local ok, value = pcall(lookup, "ToDoTracker", itemID)
    return ok and Number(value) and value > 0 and value or nil
  end
  local cards, hasBankOption = {}, false
  for _, option in ipairs(options or {}) do
    if option.category == "bank" then hasBankOption = true end
    local point = option.point
    local title = option.title
      or SOURCE_OPTION_LABELS[option.category] or tostring(option.category)
    if option.category == "farming" and point.dropNPCID then title = "Drop" end
    local name = point.targetName
    if option.category ~= "auctionHouse" and type(name) == "string" and name ~= "" then
      title = title .. ": " .. name
    end
    local parts = {}
    local cost = option.category == "auctionHouse" and price("GetAuctionPriceByItemID")
      or option.category == "vendor" and price("GetVendorPriceByItemID")
    if cost then parts[#parts + 1] = MoneyText(cost) end
    if option.category == "bank" then
      local banked, snapshot = BankItemCount(itemID)
      if banked > 0 then
        parts[#parts + 1] = banked .. " stored · last seen "
          .. AgeText(now - (tonumber(snapshot.scannedAt) or 0)) .. " ago"
      end
    end
    if option.dropRatePercent then
      parts[#parts + 1] = (string.format("%.1f", option.dropRatePercent)
        :gsub("%.0$", "")) .. "% drop"
    end
    local durationSeconds = tonumber(option.totalSeconds or option.seconds)
    local duration = Number(durationSeconds) and DurationText(durationSeconds)
    if duration then
      parts[#parts + 1] = "~" .. duration
        .. (option.totalSeconds and " to complete" or " away")
    end
    if type(option.steps) == "table" and #option.steps > 1 then
      local breakdown = {}
      for _, step in ipairs(option.steps) do
        local label = step.label
          or SOURCE_OPTION_LABELS[step.category] or step.category
        breakdown[#breakdown + 1] = label .. (not step.label
          and tonumber(step.count) and (" x" .. tostring(step.count)) or "")
      end
      parts[#parts + 1] = table.concat(breakdown, " + ")
    end
    local displaySteps
    if type(option.steps) == "table" then
      displaySteps = {}
      for stepIndex, step in ipairs(option.steps) do
        local displayStep = {}
        for key, value in pairs(step) do displayStep[key] = value end
        displayStep.label = displayStep.label
          or SOURCE_OPTION_LABELS[displayStep.category]
          or tostring(displayStep.category or "Subtask")
        displaySteps[stepIndex] = displayStep
      end
    end
    cards[#cards + 1] = {
      badge = option.planned and "Planned" or "Or",
      planned = option.planned == true,
      category = option.category,
      steps = displaySteps,
      title = title,
      detail = table.concat(parts, " · "),
      icon = SOURCE_OPTION_ICONS[option.category],
      point = HasWorldPoint(point) and point or nil,
    }
  end
  local banked, snapshot = BankItemCount(itemID)
  if banked > 0 and not hasBankOption and #(options or {}) == 0 then
    local bankOption = ToDo.RouteOrdering.BankSourceOption(itemID)
    cards[#cards + 1] = {
      badge = "Or",
      title = "Bank",
      detail = banked .. " stored · last seen "
        .. AgeText(now - (tonumber(snapshot.scannedAt) or 0)) .. " ago",
      icon = SOURCE_OPTION_ICONS.bank,
      point = bankOption and bankOption.point or nil,
    }
  end
  return cards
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

-- Points TomTom at the place to walk to now. Returns its warning, if any.
local function ShowTomTomArrow(point, title)
  if db and db.routeDisplays and db.routeDisplays.tomTomArrow == true then
    local added, warning = AddTomTomWaypoint(point, title)
    if not added then return warning end
  else
    local removed, warning = RemoveTomTomWaypoint()
    if not removed then return warning end
  end
end

local function ClearToDoRouteDisplays()
  mapWiseRouteGeneration = mapWiseRouteGeneration + 1
  walkNavigation = nil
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
  local navigationSteps = (ToDo._taskListMode and ToDo._taskListSteps) or routeSteps
    or {}
  if not Number(index) or index < 1 or index > #navigationSteps
    or index ~= math.floor(index) then
    return false, "The selected task is no longer in the route."
  end
  local step = navigationSteps[index]
  if not step then return false, "The selected task is no longer in the route." end
  if step.preQuestCollectible and step.precollectSatisfied then
    return false, "The required items are already in your bags."
  end
  if step.futureUntilAccepted then
    return false, "This task is available after the quest is accepted."
  end
  if step.futureTurnIn then
    local quest = questLogStateTracker.snapshot
      and questLogStateTracker.snapshot[tonumber(step.questID)]
    if type(quest) == "table" and quest.complete == true then
      step.futureTurnIn = nil
      step.requiredStopKeys = nil
    else
      return false, "This hand-in is unavailable until all quest objectives are complete."
    end
  end
  if step.kind == "dungeonExit" then
    local _, displayWarning = ClearToDoRouteDisplays()
    activeStepIndex = index
    local message = "The dungeon exit is not mapped. Leave manually, then select the next task."
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    if ToDo._headlessRouteBuild then ToDo._headlessRouteBuildStatus = message
    else SetStatus(message) end
    return true, message
  end
  if not navigationPoint and not step.hearthstoneBefore
    and type(ToDo.WorldContext.RouteOrigin) == "function" then
    local ok, origin = pcall(ToDo.WorldContext.RouteOrigin)
    if ok and type(origin) == "table" and origin.dungeonKey then
      origin = ToDo.DungeonTravel.Origin(origin, nil, navigationSteps)
      activeStepIndex = index
      local _, warning = ClearToDoRouteDisplays()
      local message = origin.dungeonRegionKey == step.dungeonRegionKey
        and "You are inside the dungeon; the task's interior location is not mapped."
        or "Leave the dungeon manually, then select this task again."
      if warning and warning ~= "" then message = message .. " " .. warning end
      if ToDo._headlessRouteBuild then ToDo._headlessRouteBuildStatus = message
      else SetStatus(message) end
      return true, message
    end
  end
  if step.noLocation and not navigationPoint then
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
  local walkPoint, walkTitle
  if navigationPoint then
    walkPoint = navigationPoint
    walkTitle = "ToDo Tracker: " .. tostring(navigationTitle or "Flight master")
  else
    walkPoint, walkTitle = ToDo.RouteOrdering.WalkTarget(step)
  end
  if not HasWorldPoint(walkPoint) then
    return false, "The selected navigation point has no valid MapWise world coordinates."
  end
  activeStepIndex = index
  walkNavigation = {
    stepIndex = index,
    routeKey = step.routeKey,
    point = walkPoint,
    taskList = ToDo._taskListMode == true,
    navigationOverride = navigationPoint ~= nil,
    navigationTitle = navigationTitle,
    manualSourceCategory = ToDo.Navigation.manualSourceCategory,
    manualSourceStepIndex = ToDo.Navigation.manualSourceStepIndex,
  }
  -- Every display, MapWise included, targets the place to walk to now.
  local targetPoint = walkPoint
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
      local waypointState, warning = PlaceImmediateWaypoint(walkPoint)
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

  local tomTomMessage = ShowTomTomArrow(walkPoint, walkTitle)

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
      -- MapWise can raise errors (e.g. comparing secret unit-speed values);
      -- keep them from aborting the click's other waypoint providers.
      local routedOK, routed = pcall(routeUI.RouteTo, routeUI, targetPoint, true)
      if routedOK and routed then
        mapwiseRouteOwned = true
        mapwiseRouteGoal = routeUI.goal
        mapwiseRouteActiveRoute = nil
        local selectedWalkingRoute, selectionMessage =
          ToDo.MapWiseNavigation.SelectWalkingRoute(routeUI)
        if selectedWalkingRoute then
          StartMapWiseRouteNavigation(index, targetPoint)
          mapWiseMessage = string.format("MapWise is walking to step %d's walk-now point.", index)
        else
          mapWiseMessage = selectionMessage
        end
      elseif not routedOK then
        mapWiseMessage = "MapWise failed to plan this route: " .. tostring(routed)
      else
        mapWiseMessage = "MapWise could not start routing to this objective."
      end
    end
  else
    mapWiseMessage = "MapWise route is off."
    if windows.frame then windows.frame:Render() end
  end

  if windows.frame then windows.frame:Render() end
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

-- Landing, zone changes, and loading screens can carry the player past a
-- boarding point; retarget every navigation display without touching the route.
local function RefreshWalkNavigation(event)
  local current = walkNavigation
  local navigationSteps = current and current.taskList and ToDo._taskListSteps or routeSteps
  local stepIndex = current and (current.taskList
    and ToDo.Navigation.FindStepIndex(current.routeKey, navigationSteps)
    or current.stepIndex)
  local step = current and navigationSteps[stepIndex]
  local stepPoint = ToDo.TaskListEstimates.GetCurrent(step, "point")
  if not step or not HasWorldPoint(stepPoint)
    and not current.navigationOverride then return false end
  local point, title
  if current.navigationOverride then
    point, title = current.point, current.navigationTitle
  else
    point, title = ToDo.RouteOrdering.WalkTarget(step)
  end
  if SameWorldPoint(point, current.point) then return false end
  local _, message = RouteToStep(stepIndex,
    current.navigationOverride and current.point or nil,
    current.navigationTitle)
  ToDo.LogDiagnostic("Route navigation", string.format(
    "%s: retargeted step %d navigation to %s; route unchanged. %s",
    tostring(event), stepIndex, title, tostring(message or "")))
  return true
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

ToDo.RouteStaleness = type(ToDo.RouteStaleness) == "table"
  and ToDo.RouteStaleness or {}
ToDo.RouteStaleness.reason = type(ToDo.RouteStaleness.reason) == "string"
  and ToDo.RouteStaleness.reason or nil

function ToDo.RouteStaleness.GetReason()
  return ToDo.RouteStaleness.reason
end

function ToDo.RouteStaleness.Mark(reason, plannerInputsChanged)
  if type(reason) ~= "string" or not reason:match("%S") then return false end
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  if plannerInputsChanged ~= false
    and type(plannerInputs) == "table"
    and type(plannerInputs.MarkStale) == "function" then
    plannerInputs.MarkStale(reason)
  end
  local frame = windows.frame
  if frame and frame.buildingRoute
    and (frame.routeBuildPaused or frame.routeBuildPauseRequested) then
    local wasPaused = frame.routeBuildPaused == true
    frame.routeBuildPaused = false
    frame.routeBuildPauseRequested = false
    frame.routeBuildCancelRequested = true
    frame.goalSearchSnapshotChanged = true
    frame.goalSearchUserCancelled = false
    if wasPaused and type(frame.routeBuildResume) == "function" then
      frame.routeBuildResume()
    end
  end
  if ToDo.RouteStaleness.reason then
    return false
  end
  ToDo.RouteStaleness.reason = reason
  return true
end

function ToDo.RouteStaleness.Clear()
  if not ToDo.RouteStaleness.reason then return false end
  ToDo.RouteStaleness.reason = nil
  return true
end

function ToDo.RouteStaleness.UpdateTaskExplorer()
  local explorer = ToDo.TaskExplorer
  if type(explorer) == "table" and type(explorer.UpdateRouteStatus) == "function" then
    explorer.UpdateRouteStatus()
  end
end

function ToDo.RouteStaleness.MarkForCurrentRoute(reason, trigger, plannerInputsChanged)
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  if plannerInputsChanged ~= false and type(plannerInputs) == "table"
    and type(plannerInputs.MarkStale) == "function" then
    plannerInputs.MarkStale(reason)
  end
  if #routeSteps == 0 then
    ToDo.RouteStaleness.UpdateTaskExplorer()
    return false
  end
  local marked = ToDo.RouteStaleness.Mark(reason, plannerInputsChanged)
  if not marked then return false end
  local message = "Plan may be outdated: " .. reason
  RouteBuildLog(trigger or "Plan stale", message)
  ToDo.LogDiagnostic("Stale plan", message)
  SetStatus(message .. " Open Task Explorer to rebuild.")
  ToDo.RouteStaleness.UpdateTaskExplorer()
  return true
end

function ToDo.RouteStaleness.ClearCurrentRoute(trigger)
  if not ToDo.RouteStaleness.Clear() then return false end
  RouteBuildLog(trigger or "Route evaluation", "Stale-plan warning cleared.")
  ToDo.RouteStaleness.UpdateTaskExplorer()
  return true
end

function ToDo.RouteActionIntegration.ReportUnplannedEventTask(
  trigger, eventName, taskIdentity, reason, surfacedTaskCount, questStateWillBeUpdated)
  local surfacedCount = tonumber(surfacedTaskCount) or 0
  local routeMessage = surfacedCount > 0
  and string.format("Surfaced %d task(s) above the current route without changing its order.",
    surfacedCount)
  or "Route order was preserved; no task could be surfaced."
  local message = string.format(
    "WARNING: %s revealed unplanned task %s. %s %s",
    tostring(eventName or trigger or "Gameplay event"),
    tostring(taskIdentity or "with unknown identity"),
    routeMessage,
    tostring(reason or "Investigate why this task was not present in the initial plan."))
  RouteBuildLog(trigger or eventName, message)
  ToDo.LogDiagnostic("Unplanned event task", message)
  SetStatus(message)
  if questStateWillBeUpdated ~= true then
    ToDo.RoutePlannerInputSnapshot.MarkStale(
      tostring(taskIdentity or "An unplanned task")
        .. " needs a Target Goals refresh before the next build.")
    ToDo.RouteStaleness.UpdateTaskExplorer()
  end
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
      "The quest became available after a player-state change and was not in the initial plan.",
      0)
  end
  return #unexpectedIDs > 0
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

function ToDo.RouteActionIntegration.RefreshRouteEstimates()
  local estimatedTravelSeconds, previousPoint
  if #routeSteps > 0 and type(routeTravelTime) == "function" then
    local playerOK, playerPoint =
      pcall(ToDo.WorldContext.RouteOrigin or ToDo.WorldContext.Player)
    if playerOK and HasWorldPoint(playerPoint) then
      previousPoint = ToDo.DungeonTravel.Origin(playerPoint, nil, routeSteps)
      estimatedTravelSeconds = 0
      for _, step in ipairs(routeSteps) do
        local estimateOK, seconds = false, nil
        local hearthstoneSeconds = 0
        if step.hearthstoneBefore and HasWorldPoint(db and db.hearthstoneDestination) then
          previousPoint = db.hearthstoneDestination
          hearthstoneSeconds = 10
        end
        if step.kind == "dungeonExit" then
          seconds = step.estimatedTravelSeconds
          estimateOK = true
        elseif HasWorldPoint(step.point) then
          estimateOK, seconds = pcall(routeTravelTime, previousPoint, step.point)
        end
        if not estimateOK or not Number(seconds) or seconds < 0
          or seconds >= UNREACHABLE_TRAVEL_TIME then
          estimatedTravelSeconds = nil
          break
        end
        seconds = seconds + hearthstoneSeconds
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
      routeSteps.estimatedTravelSeconds + (tonumber(routeSteps.estimatedTaskSeconds) or 0)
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
end

-- A running quest timer cannot wait for the planned order, so that quest's
-- steps (and the steps they need) go first. Returns true when the order changed.
function ToDo.RouteActionIntegration.PinTimedQuestSteps()
  local timers = ToDo.QuestRoute.ReadQuestTimers(ToDo.Ports.Get("wow"))
  local now = ToDo.Ports.NowMilliseconds()
  local pinnedSteps, changed =
    ToDo.RouteActionConfirmation.PinQuestSteps(routeSteps, timers)
  for _, step in ipairs(type(pinnedSteps) == "table" and pinnedSteps or {}) do
    local seconds = timers[tonumber(step.questID)]
    step.timedQuestExpiresAt = seconds and now + seconds * 1000 or nil
  end
  if not changed then return false end
  routeSteps = pinnedSteps
  activeStepIndex = nil
  for index, step in ipairs(routeSteps) do
    if step.objectiveSatisfied ~= true then activeStepIndex = index break end
  end
  ToDo.RouteActionIntegration.RefreshRouteEstimates()
  return true
end

function ToDo.RouteActionIntegration.FilterBlacklistedPlannerInputs(snapshot, predicate)
  if type(snapshot) ~= "table" or type(snapshot.tasks) ~= "table" then
    return snapshot, false, nil, 0
  end
  local confirmation = ToDo.RouteActionConfirmation
  if type(confirmation) ~= "table"
    or type(confirmation.RemoveRouteTasks) ~= "function" then
    return nil, false, "Route task filtering is unavailable.", 0
  end
  local shouldRemove = type(predicate) == "function" and predicate or BlacklistedTask
  local function removeTaskRows(rows)
    if type(rows) ~= "table" then return rows, 0 end
    local tasks = {}
    for _, row in ipairs(rows) do
      if type(row) == "table" and type(row.task) == "table" then
        tasks[#tasks + 1] = row.task
      end
    end
    local retainedTasks = confirmation.RemoveRouteTasks(tasks, shouldRemove)
    local retainedCounts = {}
    for _, task in ipairs(retainedTasks) do
      retainedCounts[task] = (retainedCounts[task] or 0) + 1
    end
    local retainedRows, removedCount = {}, 0
    for _, row in ipairs(rows) do
      local task = type(row) == "table" and row.task
      if type(task) ~= "table" then
        retainedRows[#retainedRows + 1] = row
      elseif (retainedCounts[task] or 0) > 0 then
        retainedCounts[task] = retainedCounts[task] - 1
        retainedRows[#retainedRows + 1] = row
      else
        removedCount = removedCount + 1
      end
    end
    return retainedRows, removedCount
  end

  local tasks, removedTasks =
    confirmation.RemoveRouteTasks(snapshot.tasks, shouldRemove)
  local taskListSeed, removedTaskListSeed = confirmation.RemoveRouteTasks(
    snapshot.taskListSeedTasks or snapshot.tasks, shouldRemove)
  local optionalTasks, removedOptional = confirmation.RemoveRouteTasks(
    snapshot.optionalTasks, shouldRemove)
  local conditional, removedConditional = confirmation.RemoveRouteTasks(
    snapshot.conditionalTasks, shouldRemove)
  local context = snapshot.planningContext
  local discovery = type(context) == "table" and context.discovery
  local contextConditional, removedContextConditional =
    confirmation.RemoveRouteTasks(type(context) == "table"
      and (context.conditionalTasks
        or type(discovery) == "table" and discovery.conditionalStops)
      or nil, shouldRemove)
  local contextUnmapped, removedContextUnmapped = removeTaskRows(
    type(context) == "table" and context.unmappedRows or nil)
  local contextRecovery, removedContextRecovery = confirmation.RemoveRouteTasks(
    type(discovery) == "table"
      and (discovery.recoveryStops or discovery.conditionalStops) or nil,
    shouldRemove)
  local filteredUnmappedByQuest, removedUnmappedQuest
  if type(discovery) == "table" and type(discovery.unmappedByQuest) == "table" then
    filteredUnmappedByQuest, removedUnmappedQuest = {}, false
    for questID, value in pairs(discovery.unmappedByQuest) do
      if ToDo.AvailableQuest.IsBlacklisted(questID) then
        removedUnmappedQuest = true
      else
        filteredUnmappedByQuest[questID] = value
      end
    end
  end
  local filteredUnplannableQuests, removedUnplannableQuest
  if type(discovery) == "table" and type(discovery.unplannableQuests) == "table" then
    filteredUnplannableQuests, removedUnplannableQuest = {}, false
    for _, entry in ipairs(discovery.unplannableQuests) do
      if type(entry) == "table"
        and ToDo.AvailableQuest.IsBlacklisted(entry.questID) then
        removedUnplannableQuest = true
      else
        filteredUnplannableQuests[#filteredUnplannableQuests + 1] = entry
      end
    end
  end
  local changed = #removedTasks > 0 or #(removedTaskListSeed or {}) > 0
    or #(removedOptional or {}) > 0 or #(removedConditional or {}) > 0
    or #(removedContextConditional or {}) > 0 or removedContextUnmapped > 0
    or #(removedContextRecovery or {}) > 0 or removedUnmappedQuest
    or removedUnplannableQuest
  if not changed then return snapshot, false, nil, 0 end

  local updated = {}
  for key, value in pairs(snapshot) do updated[key] = value end
  updated.tasks = tasks
  updated.taskListSeedTasks = taskListSeed
  updated.optionalTasks = optionalTasks
  updated.conditionalTasks = conditional
  if type(context) == "table" then
    local updatedContext = {}
    for key, value in pairs(context) do updatedContext[key] = value end
    if type(context.settings) == "table" then
      local settings = {}
      for key, value in pairs(context.settings) do settings[key] = value end
      settings.availableQuestBlacklist = db and db.availableQuestBlacklist
      settings.classSkillBlacklist = db and db.classSkillBlacklist
      updatedContext.settings = settings
    end
    updatedContext.conditionalTasks = contextConditional
    updatedContext.unmappedRows = contextUnmapped
    if type(discovery) == "table" then
      updatedContext.discovery = ToDo.RouteSourceCache.CopyFields(discovery)
      updatedContext.discovery.conditionalStops = contextConditional
      updatedContext.discovery.recoveryStops = contextRecovery
      if filteredUnmappedByQuest then
        updatedContext.discovery.unmappedByQuest = filteredUnmappedByQuest
      end
      if filteredUnplannableQuests then
        updatedContext.discovery.unplannableQuests = filteredUnplannableQuests
      end
    end
    updated.planningContext = updatedContext
  end
  return updated, true, nil, removedContextUnmapped
end

-- Takes tasks out of the current route in place: dependent steps go with them,
-- the step after each gap re-picks its location for its new neighbours, and
-- travel estimates are refreshed. The remaining order is kept, so no rebuild.
function ToDo.RouteActionIntegration.RemoveTasks(shouldRemove, trigger, description)
  local confirmation = ToDo.RouteActionConfirmation
  local taskListChanged = false
  if ToDo._taskListMode then
    local sourceTasks = ToDo._taskListSourceTasks
    if type(sourceTasks) == "table" then
      local updatedSource, removedSource =
        confirmation.RemoveRouteTasks(sourceTasks, shouldRemove)
      if #removedSource > 0 then
        ToDo._taskListSourceTasks = updatedSource
        taskListChanged = true
      end
    end

    local taskListSteps = ToDo._taskListSteps
    if type(taskListSteps) == "table" then
      local updatedTaskListSteps, removedTaskListSteps =
        confirmation.RemoveRouteTasks(taskListSteps, shouldRemove)
      if #removedTaskListSteps > 0 then
        local oldActiveIndex = activeStepIndex
        local previousActiveStep = oldActiveIndex and taskListSteps[oldActiveIndex]
        local removedBeforeActive = 0
        for _, entry in ipairs(removedTaskListSteps) do
          if oldActiveIndex and entry.index < oldActiveIndex then
            removedBeforeActive = removedBeforeActive + 1
          end
        end
        ToDo._taskListSteps = updatedTaskListSteps
        activeStepIndex = nil
        if oldActiveIndex then
          for index, step in ipairs(updatedTaskListSteps) do
            if step == previousActiveStep then activeStepIndex = index break end
          end
          activeStepIndex = activeStepIndex or (oldActiveIndex - removedBeforeActive)
          if activeStepIndex < 1 or activeStepIndex > #updatedTaskListSteps then
            activeStepIndex = nil
          end
        end
        taskListChanged = true
      end
    end

    if taskListChanged then
      local orderingJob = ToDo._taskListOrderingJob
      if type(orderingJob) == "table" then
        orderingJob.cancelRequested = true
        orderingJob.completed = true
        ToDo._taskListOrderingJob = nil
      end
      ToDo._taskListQuestCompletionCache = nil
      ToDo._taskListQuestProgressIndex = nil
      ToDo.TaskListQuestProgressIndices({})
      if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
        ToDo.StopNearestTaskListEstimateRefresh()
      end
      local playerOK, playerPoint = pcall(ToDo.WorldContext.Player)
      local origin = playerOK and HasWorldPoint(playerPoint) and playerPoint or nil
      ToDo._taskListEdges = ToDo.RouteOrdering.BuildTaskListEdges(
        ToDo._taskListSteps, origin, ToDo._taskListTravelTime,
        ToDo.RouteSettings.NormalizeTaskListOrdering(db and db.taskListOrdering))
    end
  end

  local updatedSteps, removed, gaps =
    confirmation.RemoveRouteTasks(routeSteps, shouldRemove)

  local removedUnmapped = 0
  for groupIndex = #(unmappedGroups or {}), 1, -1 do
    local group = unmappedGroups[groupIndex]
    local filtered, changed, filterError, removedItems =
      ToDo.RouteActionIntegration.FilterBlacklistedPlannerInputs({
        tasks = {}, taskListSeedTasks = {},
        planningContext = { unmappedRows = group.items },
      }, shouldRemove)
    if not filtered then
      RouteBuildLog("Task blacklist", "Could not filter unmapped task rows: "
        .. tostring(filterError or "task filtering failed."))
    else
      group.items = filtered.planningContext.unmappedRows
      removedUnmapped = removedUnmapped + removedItems
    end
    if #(group.items or {}) == 0 then table.remove(unmappedGroups, groupIndex) end
  end

  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  local current = type(plannerInputs) == "table"
    and type(plannerInputs.Get) == "function" and plannerInputs.Get()
  if type(current) == "table" and type(current.tasks) == "table" then
    local updated, changed, filterError =
      ToDo.RouteActionIntegration.FilterBlacklistedPlannerInputs(current)
    if not updated then
      local detail = "Could not remove blacklisted tasks from planner inputs: "
        .. tostring(filterError or "task filtering failed.")
      RouteBuildLog("Task blacklist", detail)
      SetStatus(detail)
    elseif changed then
      local previousReason = plannerInputs.staleReason
      local saved, saveError = plannerInputs.Set(updated, true)
      if not saved then
        local detail = "Could not update planner inputs after removing blacklisted tasks: "
          .. tostring(saveError or "snapshot publishing failed.")
        RouteBuildLog("Task blacklist", detail)
        SetStatus(detail)
      elseif previousReason then
        plannerInputs.MarkStale(previousReason)
      end
    end
  end

  if #removed == 0 then
    if removedUnmapped > 0 or taskListChanged then
      InvalidateSourceTaskCounts()
      RenderOpenWindows()
      if taskListChanged
        and type(ToDo.StartNearestTaskListEstimateRefresh) == "function" then
        ToDo.StartNearestTaskListEstimateRefresh()
      end
    end
    return 0, removedUnmapped
  end

  local oldActiveIndex = activeStepIndex
  local previousActiveStep = oldActiveIndex and routeSteps[oldActiveIndex]
  local removedTaskSeconds, removedBeforeActive = 0, 0
  for _, entry in ipairs(removed) do
    removedTaskSeconds = removedTaskSeconds + (tonumber(entry.step.estimatedTaskSeconds) or 0)
    if oldActiveIndex and entry.index < oldActiveIndex then
      removedBeforeActive = removedBeforeActive + 1
    end
  end
  routeSteps = updatedSteps
  if Number(routeSteps.estimatedTaskSeconds) then
    routeSteps.estimatedTaskSeconds =
      math.max(0, routeSteps.estimatedTaskSeconds - removedTaskSeconds)
  end
  activeStepIndex = nil
  if oldActiveIndex then
    for index, step in ipairs(routeSteps) do
      if step == previousActiveStep then activeStepIndex = index break end
    end
    activeStepIndex = activeStepIndex or (oldActiveIndex - removedBeforeActive)
    if activeStepIndex < 1 or activeStepIndex > #routeSteps then activeStepIndex = nil end
  end

  ToDo.RouteOrdering.TaskEdges = nil
  local remapped = 0
  if type(routeTravelTime) == "function" then
    for _, gapIndex in ipairs(gaps) do
      local before = routeSteps[gapIndex - 1] and routeSteps[gapIndex - 1].point
      if not before then
        local playerOK, playerPoint = pcall(ToDo.WorldContext.Player)
        before = playerOK and HasWorldPoint(playerPoint) and playerPoint or nil
      end
      local after = routeSteps[gapIndex + 1] and routeSteps[gapIndex + 1].point
      if ToDo.RouteOptimizer.ReselectStopPoint(
          routeSteps[gapIndex], before, after, routeTravelTime) then
        remapped = remapped + 1
      end
    end
  end
  ToDo.RouteActionIntegration.RefreshRouteEstimates()
  if #routeSteps > 0 and not ToDo.RouteOrdering.TaskEdges then
    ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
      routeSteps, routeTravelTime, db and db.hearthstoneDestination)
  end

  local message = string.format(
    "%s: removed %d route task%s%s; remapped %d neighbouring leg%s without a rebuild.",
    tostring(description or "Route tasks removed"), #removed, #removed == 1 and "" or "s",
    removedUnmapped > 0 and string.format(" and %d unmapped task%s", removedUnmapped,
      removedUnmapped == 1 and "" or "s") or "",
    #gaps, #gaps == 1 and "" or "s")
  RouteBuildLog(trigger or "Route tasks removed", message)
  if remapped > 0 then
    RouteBuildLog(trigger or "Route tasks removed", string.format(
      "Re-picked %d task location%s for the new neighbouring steps.",
      remapped, remapped == 1 and "" or "s"))
  end
  InvalidateSourceTaskCounts()
  if #routeSteps == 0 then
    activeStepIndex = nil
    local _, warning = ClearToDoRouteDisplays()
    SetStatus(warning and warning ~= "" and warning or (message .. " No route tasks remain."))
  elseif oldActiveIndex and activeStepIndex then
    local routed, navigationError = ToDo.Navigation.NavigateToTrackedTask()
    SetStatus(routed and message
      or (message .. " Navigation could not be updated: " .. tostring(navigationError)))
  else
    SetStatus(message)
  end
  RememberRouteForBuildRecovery(true)
  RenderOpenWindows()
  if taskListChanged
    and type(ToDo.StartNearestTaskListEstimateRefresh) == "function" then
    ToDo.StartNearestTaskListEstimateRefresh()
  end
  return #removed, removedUnmapped
end

function ToDo.RouteActionIntegration.RemoveQuestTasks(questID, trigger, description)
  questID = tonumber(questID)
  if not questID then return 0, 0 end
  return ToDo.RouteActionIntegration.RemoveTasks(function(task)
    return type(task) == "table" and (tonumber(task.questID) == questID
      or tonumber(task.plannedForAvailableQuestID) == questID)
  end, trigger, description)
end

function ToDo.RouteActionIntegration.ApplyConfirmation(index, result, trigger)
  if type(result) ~= "table" then return false end
  local actionDescription = ToDo.RouteActionIntegration.DescribeRouteAction(result)
  RouteBuildLog(trigger, actionDescription)
  if result.status == "mismatch" then
    ToDo.RouteStaleness.MarkForCurrentRoute("Observed state did not match a planned action: "
      .. actionDescription, trigger)
    return false
  end

  local step = routeSteps[index]
  if not step then return false end
  local expected = type(result.expected) == "table" and result.expected
  local actual = type(result.actual) == "table" and result.actual
  if result.status == "confirmed" and expected
    and expected.type == "completeQuestObjective" and actual
    and actual.complete == true then
    local previous = tonumber(actual.previous)
    local current, required = tonumber(actual.current), tonumber(actual.required)
    if previous and current and required and previous < required and current >= required then
      local frame = windows.frame
      if frame and frame.buildingRoute
        and (frame.goalSearchActive or frame.goalRouteBuild) then
        frame.goalSearchSnapshotChanged = true
        frame.routeBuildRestartAfterReconciliation = true
      end
    end
  end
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
    RenderOpenWindows()
    return true
  end

  local replacements = {}
  local reconciliationWarnings = {}
  local action = result.expected.type
  if action == "completeQuestObjective" then
    local quest = questLogStateTracker.snapshot
      and questLogStateTracker.snapshot[result.expected.questID]
    if type(quest) == "table" and quest.complete then
      result.actual.questComplete = true
    end
  elseif action == "acceptQuest" then
    local questID = tonumber(result.expected.questID)
    for _, candidate in ipairs(routeSteps) do
      if candidate.futureQuestStage == true
        and tonumber(candidate.plannedForAvailableQuestID) == questID then
        replacements[#replacements + 1] = candidate
      end
    end
  end

  local hasLoadedTurnIn = false
  if action == "completeQuestObjective" and result.actual.questComplete == true then
    for _, candidate in ipairs(routeSteps) do
      if candidate.kind == "turnin"
        and tonumber(candidate.questID) == tonumber(result.expected.questID) then
        hasLoadedTurnIn = true
        break
      end
    end
  end

  if not ToDo.RouteActionIntegration.PrepareRouteSteps(replacements) then
    reconciliationWarnings[#reconciliationWarnings + 1] =
      "Cached task data lacked valid coordinates; the existing planned task was retained."
    replacements = {}
  end

  local wasNavigating = activeStepIndex ~= nil
  local previousActiveStep = routeSteps[activeStepIndex]
  local updatedSteps, nextRouteIndex, applied, actionState =
    ToDo.RouteActionConfirmation.ApplyToRoute(routeSteps, index, result, replacements)
  if not applied then return false end
  routeSteps = updatedSteps
  local projection = ToDo.AvailableQuest.projection
  if action == "turnInQuest" and type(projection) == "table" then
    if type(projection.state) == "table" then
      local reducedOK, nextState = pcall(ToDo.ActionState.Reduce,
        projection.state, {
          type = "turnInQuest",
          questID = result.expected.questID,
        })
      if reducedOK then
        projection.state = nextState
      else
        projection.provider = nil
        projection.state = nil
        RouteBuildLog(trigger, "Projected availability state was discarded: "
          .. tostring(nextState))
      end
    end
    projection.availability = nil
  elseif type(projection) == "table" and projection.provider and projection.state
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
    elseif action == "completeQuestObjective" and result.actual.questComplete == true
      and not hasLoadedTurnIn then
      ToDo.RouteActionIntegration.ReportUnplannedEventTask(trigger, trigger,
        "turn-in for quest #" .. tostring(result.expected.questID),
        "The completed quest has no matching hand-in in the loaded route.")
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
    ToDo.RouteActionIntegration.RefreshRouteEstimates()
    ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.TaskEdges
      or ToDo.RouteOrdering.BuildTaskEdges(
        routeSteps, routeTravelTime, db and db.hearthstoneDestination)
    if activeStepIndex then
      local routed, message = ToDo.Navigation.NavigateToTrackedTask()
      SetStatus(routed and ("Route advanced. "
        .. ToDo.RouteActionIntegration.DescribeRouteAction(result))
        or ("Route advanced, but navigation could not be updated: " .. tostring(message)))
    else
      SetStatus("Route advanced. " .. ToDo.RouteActionIntegration.DescribeRouteAction(result))
    end
  end
  RememberRouteForBuildRecovery(true)
  RenderOpenWindows()
  return true, false
end

ToDo._pendingQuestProgressUpdate = nil
ToDo._questProgressUpdateScheduled = false

ToDo.MergeQuestProgressChange = function(target, key, change)
  local existing = target[key]
  if existing then
    existing.current = change.current
  else
    target[key] = {
      previous = change.previous,
      current = change.current,
      questID = change.questID,
      objectiveID = change.objectiveID,
    }
  end
end

ToDo.ScheduleQuestProgressPlannerUpdate = function(event, diff, questLog, continueSearch)
  local batch = ToDo._pendingQuestProgressUpdate
  if not batch then
    batch = {
      events = {},
      quests = {},
      objectives = {},
      questLog = questLog,
      continueSearch = continueSearch == true,
      queuedAt = ToDo.RouteEventTraceState.NowMilliseconds(),
    }
    ToDo._pendingQuestProgressUpdate = batch
  end
  batch.events[tostring(event or "unknown")] = true
  batch.questLog = questLog
  batch.continueSearch = batch.continueSearch and continueSearch == true
  for questID, change in pairs(type(diff.quests) == "table" and diff.quests or {}) do
    ToDo.MergeQuestProgressChange(batch.quests, questID, change)
  end
  for _, change in ipairs(type(diff.objectives) == "table" and diff.objectives or {}) do
    local key = tostring(change.questID) .. ":" .. tostring(change.objectiveID)
    ToDo.MergeQuestProgressChange(batch.objectives, key, change)
  end
  if ToDo._questProgressUpdateScheduled then return true end

  ToDo._questProgressUpdateScheduled = true
  local function reconcile()
    ToDo._questProgressUpdateScheduled = false
    local currentBatch = ToDo._pendingQuestProgressUpdate
    ToDo._pendingQuestProgressUpdate = nil
    if type(currentBatch) ~= "table" then return end

    local queuedDiff = {
      addedQuestIDs = {},
      removedQuestIDs = {},
      changedQuestIDs = {},
      quests = currentBatch.quests,
      objectives = {},
    }
    for questID in pairs(currentBatch.quests) do
      queuedDiff.changedQuestIDs[tonumber(questID) or questID] = true
    end
    for _, change in pairs(currentBatch.objectives) do
      queuedDiff.changedQuestIDs[tonumber(change.questID) or change.questID] = true
      queuedDiff.objectives[#queuedDiff.objectives + 1] = change
    end
    table.sort(queuedDiff.objectives, function(first, second)
      if tonumber(first.questID) ~= tonumber(second.questID) then
        return tonumber(first.questID) < tonumber(second.questID)
      end
      return tonumber(first.objectiveID) < tonumber(second.objectiveID)
    end)

    local plannerInputs = ToDo.RoutePlannerInputSnapshot
    local snapshot = type(plannerInputs) == "table"
      and not plannerInputs.staleReason and plannerInputs.Get()
    if type(snapshot) ~= "table" then
      return
    end
    local confirmedQuestLog = currentBatch.questLog
    if type(confirmedQuestLog) ~= "table" then
      plannerInputs.MarkStale(
        "Quest progress could not be reconciled: the confirmed quest snapshot is unavailable.")
      return
    end
    local updated, reason = ToDo.RouteActionConfirmation.ApplyQuestProgressToPlannerInputs(
      snapshot, queuedDiff, confirmedQuestLog, routeSteps)
    if updated then
      local context = updated.planningContext
      context.goalState.questObjectives =
        ToDo.PlayerStateProvider.NormalizeQuestObjectives(context.goalState.questObjectives)
      updated.goalEvaluation = ToDo.GoalModel.EvaluatePlan(context.goalPlan, context.goalState)
      if type(context.availableQuestProjection) == "table" then
        context.availableQuestProjection =
          ToDo.RouteSourceCache.CopyFields(context.availableQuestProjection)
        context.availableQuestProjection.state = context.goalState
      end
      if type(context.discovery) == "table" then
        context.discovery = ToDo.RouteSourceCache.CopyFields(context.discovery)
        context.discovery.conditionalStops = context.conditionalTasks
      end
      local completedQuestIDs = {}
      for rawQuestID, change in pairs(currentBatch.quests) do
        if type(change.current) == "table" and change.current.complete == true then
          local changedQuestID = tonumber(rawQuestID)
          if changedQuestID then completedQuestIDs[changedQuestID] = true end
        end
      end
      if next(completedQuestIDs) and type(ToDo.QuestXPProjection) == "table"
        and type(ToDo.QuestXPProjection.EstimateTaskSeconds) == "function" then
        for _, tasks in ipairs({ updated.tasks, updated.optionalTasks, context.conditionalTasks }) do
          local affectedTasks = {}
          for index, task in ipairs(tasks) do
            local taskQuestID = type(task) == "table"
              and tonumber(task.plannedForAvailableQuestID or task.questID)
            if taskQuestID and completedQuestIDs[taskQuestID] then
              local copy = ToDo.RouteSourceCache.CopyFields(task)
              if type(task.details) == "table" then
                copy.details = ToDo.RouteSourceCache.CopyFields(task.details)
              end
              tasks[index] = copy
              affectedTasks[#affectedTasks + 1] = copy
            end
          end
          if #affectedTasks > 0 then
            ToDo.QuestXPProjection.EstimateTaskSeconds(
              affectedTasks, true, context.goalState.level)
          end
        end
      end
      local saved, saveError = plannerInputs.Set(updated, true)
      if not saved then reason = tostring(saveError) end
      if saved and currentBatch.continueSearch then
        local frame = windows.frame
        if frame and frame.buildingRoute
          and (frame.goalSearchActive or frame.goalRouteBuild) then
          local completedTask = false
          for _, change in pairs(currentBatch.objectives) do
            local current = type(change) == "table" and change.current
            local fulfilled = type(current) == "table" and tonumber(current.numFulfilled)
            local required = type(current) == "table" and tonumber(current.numRequired)
            if type(current) == "table" and (current.finished == true
              or fulfilled and required and required > 0 and fulfilled >= required) then
              completedTask = true
              break
            end
          end
          if not completedTask then
            for _, change in pairs(currentBatch.quests) do
              local current = type(change) == "table" and change.current
              if type(current) == "table" and current.complete == true then
                completedTask = true
                break
              end
            end
          end
          if completedTask then
            frame.goalSearchLiveInputs = updated
            frame.goalSearchSnapshotChanged = true
            frame.routeBuildRestartAfterReconciliation = true
          elseif type(ToDo.RouteActionIntegration.MarkSearchLiveProgress) == "function" then
            ToDo.RouteActionIntegration.MarkSearchLiveProgress(frame, updated)
          end
        end
      end
    end
    if reason then
      plannerInputs.MarkStale("Quest progress could not be reconciled: "
        .. tostring(reason) .. " Reload Target Goals.")
      RouteBuildLog("Quest progress reconciliation", tostring(reason))
    end
    ToDo.RouteStaleness.UpdateTaskExplorer()
    if type(ToDo.LogDiagnostic) == "function" then
      local eventNames = {}
      for name in pairs(currentBatch.events) do eventNames[#eventNames + 1] = name end
      table.sort(eventNames)
      ToDo.LogDiagnostic("Quest progress reconciliation", string.format(
        "Deferred planner update finished for %s in %.1f ms.",
        table.concat(eventNames, ","),
        math.max(0, ToDo.RouteEventTraceState.NowMilliseconds() - currentBatch.queuedAt)))
    end
    if ToDo._pendingQuestProgressUpdate and not ToDo._questProgressUpdateScheduled then
      ToDo.ScheduleQuestProgressPlannerUpdate("coalesced", {
        quests = {}, objectives = {},
      }, currentBatch.questLog)
    end
  end

  if continueSearch then
    reconcile()
  elseif not ToDo.Ports.After(0, reconcile, "quest progress planner update") then
    ToDo._questProgressUpdateScheduled = false
    ToDo._pendingQuestProgressUpdate = nil
    local message = "Quest progress was shown, but deferred planner synchronization could not be scheduled."
    ToDo.RoutePlannerInputSnapshot.MarkStale(message .. " Reload Target Goals.")
    RouteBuildLog("Quest progress reconciliation", message)
  end
  return true
end

ToDo.ApplyQuestProgressToVisibleRoute = function(event, diff, objectiveTasks, unmappedTaskRows)
  local confirmation = ToDo.RouteActionConfirmation
  if event == "QUEST_TURNED_IN" or #objectiveTasks == 0
    or type(confirmation) ~= "table"
    or type(confirmation.ApplyPartialObjectiveProgress) ~= "function" then
    return false, 0
  end
  local updatedSteps, updatedTaskCount, progressApplied =
    confirmation.ApplyPartialObjectiveProgress(objectiveTasks, diff)
  if not progressApplied then return false, 0 end

  local routeStepCount = #routeSteps
  local visibleSteps = {}
  for key, value in pairs(routeSteps) do
    if type(key) ~= "number" then visibleSteps[key] = value end
  end
  for index = 1, routeStepCount do
    local step = updatedSteps[index]
    if not (step.kind == "objective" and step.objectiveSatisfied == true
      and step.inventoryTracked ~= true) then
      visibleSteps[#visibleSteps + 1] = step
    end
  end
  routeSteps = visibleSteps
  for index = routeStepCount + 1, #updatedSteps do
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
  RememberRouteForBuildRecovery(true)
  return true, updatedTaskCount
end

ToDo.TaskListQuestProgressIndices = function(diff)
  local sourceTasks = ToDo._taskListSourceTasks
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(plannerInputs) == "table" and plannerInputs.Get()
  local snapshotTasks = type(snapshot) == "table" and snapshot.tasks
  local index = ToDo._taskListQuestProgressIndex
  if type(index) ~= "table" then index = {} end
  local function buildIndexes(tasks, includeQuest, includeSpell, includeItem, includeRouteKey)
    local indexes = {
      byQuest = {},
      bySpell = {},
      byItem = {},
      byRouteKey = {},
    }
    local function addTasks(items)
      local function addItem(itemID, taskIndex)
        itemID = tonumber(itemID)
        if itemID and includeItem then
          indexes.byItem[itemID] = indexes.byItem[itemID] or {}
          indexes.byItem[itemID][#indexes.byItem[itemID] + 1] = taskIndex
        end
      end
      for taskIndex, task in ipairs(type(items) == "table" and items or {}) do
        if type(task) == "table" then
          if items == sourceTasks then
            task._taskListSourceIndex = taskIndex
          end
          if includeQuest then
            local questIDs = {
              tonumber(task.questID),
              tonumber(task.plannedForAvailableQuestID),
            }
            local seen = {}
            for _, id in ipairs(questIDs) do
              if id and not seen[id] then
                seen[id] = true
                indexes.byQuest[id] = indexes.byQuest[id] or {}
                indexes.byQuest[id][#indexes.byQuest[id] + 1] = taskIndex
              end
            end
          end
          local spellID = task.kind == "classSkill" and tonumber(task.spellID)
          if spellID and includeSpell then
            indexes.bySpell[spellID] = indexes.bySpell[spellID] or {}
            indexes.bySpell[spellID][#indexes.bySpell[spellID] + 1] = taskIndex
          end
          if includeItem and (task.inventoryTracked == true or task.kind == "craft"
            or task.kind == "craftReagent" or task.kind == "unknownSource") then
            addItem(task.objectiveItemID, taskIndex)
          end
          if includeItem then
            addItem(task.craftGoalItemID, taskIndex)
            for _, requirement in ipairs(task.precollectItemRequirements or {}) do
              if type(requirement) == "table" then addItem(requirement.itemID, taskIndex) end
            end
          end
          if includeRouteKey and type(task.routeKey) == "string" then
            indexes.byRouteKey[task.routeKey] = task
          end
        end
      end
    end
    addTasks(tasks)
    return indexes
  end
  if index.sourceTasks ~= sourceTasks or type(index.sourceByQuest) ~= "table" then
    local source = buildIndexes(sourceTasks, true, true, true, true)
    index.sourceTasks = sourceTasks
    index.sourceByQuest = source.byQuest
    index.sourceBySpell = source.bySpell
    index.sourceByItem = source.byItem
    index.sourceByRouteKey = source.byRouteKey
  end
  if index.snapshotTasks ~= snapshotTasks or type(index.snapshotBySpell) ~= "table" then
    local snapshotIndexes = buildIndexes(snapshotTasks, false, true, false, false)
    index.snapshotTasks = snapshotTasks
    index.snapshotBySpell = snapshotIndexes.bySpell
  end
  ToDo._taskListQuestProgressIndex = index

  local changedQuests, sourceIndices = {}, {}
  local function addQuestIDs(values)
    for rawID, value in pairs(type(values) == "table" and values or {}) do
      local id = value == true and tonumber(rawID) or tonumber(value)
      if id then changedQuests[id] = true end
    end
  end
  addQuestIDs(diff and diff.addedQuestIDs)
  addQuestIDs(diff and diff.removedQuestIDs)
  addQuestIDs(diff and diff.changedQuestIDs)
  for rawID in pairs(type(diff) == "table" and diff.quests or {}) do
    local id = tonumber(rawID)
    if id then changedQuests[id] = true end
  end
  for _, change in ipairs(type(diff) == "table" and diff.objectives or {}) do
    local id = type(change) == "table" and tonumber(change.questID)
    if id then changedQuests[id] = true end
  end
  local function appendIndexed(indices, destination, seen)
    for _, taskIndex in ipairs(indices or {}) do
      if not seen[taskIndex] then
        seen[taskIndex] = true
        destination[#destination + 1] = taskIndex
      end
    end
  end
  local seenSource = {}
  for id in pairs(changedQuests) do
    appendIndexed(index.sourceByQuest[id], sourceIndices, seenSource)
  end
  return sourceIndices
end

ToDo.TaskListSkillProgressIndices = function(spellIDs)
  ToDo.TaskListQuestProgressIndices({})
  local index = ToDo._taskListQuestProgressIndex
  local sourceIndices, snapshotIndices = {}, {}
  local seenSource, seenSnapshot = {}, {}
  for rawID, value in pairs(type(spellIDs) == "table" and spellIDs or {}) do
    local id = value == true and tonumber(rawID) or tonumber(value)
    for _, taskIndex in ipairs(id and index.sourceBySpell[id] or {}) do
      if not seenSource[taskIndex] then
        seenSource[taskIndex] = true
        sourceIndices[#sourceIndices + 1] = taskIndex
      end
    end
    for _, taskIndex in ipairs(id and index.snapshotBySpell[id] or {}) do
      if not seenSnapshot[taskIndex] then
        seenSnapshot[taskIndex] = true
        snapshotIndices[#snapshotIndices + 1] = taskIndex
      end
    end
  end
  return sourceIndices, snapshotIndices
end

ToDo.TaskListBagProgressIndices = function(itemIDs)
  ToDo.TaskListQuestProgressIndices({})
  local index = ToDo._taskListQuestProgressIndex
  local sourceIndices, completedObjectiveKeys = {}, {}
  local seenSource, seenItems = {}, {}
  local function addItem(itemID)
    itemID = tonumber(itemID)
    if not itemID or seenItems[itemID] then return end
    seenItems[itemID] = true
    for _, taskIndex in ipairs(index.sourceByItem[itemID] or {}) do
      if not seenSource[taskIndex] then
        seenSource[taskIndex] = true
        sourceIndices[#sourceIndices + 1] = taskIndex
      end
    end
  end
  if type(itemIDs) == "table" then
    for _, itemID in ipairs(itemIDs) do addItem(itemID) end
  else
    for itemID in pairs(index.sourceByItem) do addItem(itemID) end
  end
  for _, taskIndex in ipairs(sourceIndices) do
    local task = index.sourceTasks[taskIndex]
    local key = type(task) == "table" and task.routeKey
    if type(key) == "string" and task.kind == "objective"
      and task.objectiveSatisfied == true and task.inventoryTracked ~= true then
      completedObjectiveKeys[key] = true
    end
    local objectiveKey = type(task) == "table" and task.craftObjectiveKey
    local objective = type(objectiveKey) == "string"
      and index.sourceByRouteKey[objectiveKey]
    if type(objective) == "table" and objective.objectiveSatisfied == true then
      completedObjectiveKeys[objectiveKey] = true
    end
  end
  return sourceIndices, completedObjectiveKeys
end

function ToDo.RouteActionIntegration.ReconcileQuest(event, questID, diff)
  local confirmation = ToDo.RouteActionConfirmation
  local objectiveTasks, unmappedTaskRows = {}, {}
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  local plannerInputSnapshot = type(plannerInputs) == "table"
    and not plannerInputs.staleReason and plannerInputs.Get()
  local taskListSourceTasks
  if ToDo._taskListMode == true
    and type(ToDo._taskListSourceTasks) == "table" then
    taskListSourceTasks = {}
    for index, task in ipairs(ToDo._taskListSourceTasks) do
      taskListSourceTasks[index] = task
    end
  end
  local taskListProgressApplied = false
  if ToDo._taskListMode == true
    and type(confirmation) == "table"
    and type(confirmation.ApplyQuestProgressToTaskList) == "function" then
    local sourceIndices = ToDo.TaskListQuestProgressIndices(diff)
    local sourceTasks = ToDo._taskListSourceTasks
    if type(sourceTasks) == "table" then
      local updatedTasks, changedCount =
        confirmation.ApplyQuestProgressToTaskList(sourceTasks, diff, sourceIndices)
      if changedCount > 0 then
        ToDo._taskListSourceTasks = updatedTasks
        ToDo._taskListQuestCompletionCache = nil
        taskListProgressApplied = true
      end
    end
  end
  if ToDo._taskListMode == true and ToDo._taskListPathActive ~= true
    and type(diff) == "table" and next(diff.addedQuestIDs or {})
    and type(ToDo.ActivateTaskListQuests) == "function" then
    local activated, activationError =
      ToDo.ActivateTaskListQuests(diff.addedQuestIDs)
    if activated then
      taskListProgressApplied = true
    elseif activationError
      ~= "The accepted quest is not represented in the loaded task list."
      and activationError
      ~= "The accepted quest stages are not in the loaded task list." then
      RouteBuildLog(event, "Could not activate accepted quest tasks: "
        .. tostring(activationError))
      ToDo.LogDiagnostic("Task List quest activation", tostring(activationError))
    end
  end
  local turnedInQuestID = tonumber(questID)
  local removedQuestIDs = type(diff) == "table" and diff.removedQuestIDs
  local confirmedTurnInIDs = type(diff) == "table"
    and diff.confirmedTurnInQuestIDs
  local confirmedTurnIn = event == "QUEST_TURNED_IN"
    and turnedInQuestID
    and ((type(removedQuestIDs) == "table"
        and (removedQuestIDs[turnedInQuestID] == true
          or removedQuestIDs[tostring(turnedInQuestID)] == true))
      or (type(confirmedTurnInIDs) == "table"
        and (confirmedTurnInIDs[turnedInQuestID] == true
          or confirmedTurnInIDs[tostring(turnedInQuestID)] == true)))
  if confirmedTurnIn and ToDo._taskListMode == true
    and ToDo._taskListPathActive ~= true
    and type(confirmation.ApplyTurnedInQuestToTaskList) == "function" then
    local sourceTasks = ToDo._taskListSourceTasks
    local taskListSteps = ToDo._taskListSteps
    local previousTop = type(taskListSteps) == "table" and taskListSteps[1]
    local _, changedCount = confirmation.ApplyTurnedInQuestToTaskList(
      sourceTasks, taskListSteps, turnedInQuestID)
    if changedCount > 0 then
      local orderingJob = ToDo._taskListOrderingJob
      if type(orderingJob) == "table" then
        orderingJob.cancelRequested = true
        orderingJob.completed = true
        ToDo._taskListOrderingJob = nil
      end
      if type(ToDo.StopTaskListQuestCompletionEstimate) == "function" then
        ToDo.StopTaskListQuestCompletionEstimate()
      end
      ToDo._taskListQuestCompletionCache = nil
      ToDo._taskListQuestProgressIndex = nil
      ToDo.TaskListQuestProgressIndices({})
      local playerOK, playerPoint = pcall(ToDo.WorldContext.Player)
      local origin = playerOK and HasWorldPoint(playerPoint) and playerPoint or nil
      local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
        db and db.taskListOrdering)
      ToDo._taskListEdges = ToDo.RouteOrdering.BuildTaskListEdges(
        ToDo._taskListSteps or {}, origin, ToDo._taskListTravelTime, ordering)
      activeStepIndex = nil
      for index, step in ipairs(ToDo._taskListSteps or {}) do
        local complete = type(step) == "table"
          and (step.objectiveSatisfied == true or step.heldItemsCovered == true)
        if not complete and type(step) == "table"
          and step.objectiveCurrentKnown ~= false then
          local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
          local required = tonumber(step.inventoryRequired or step.objectiveRequired)
          complete = required and required > 0 and current and current >= required
        end
        if not complete then
          activeStepIndex = index
          break
        end
      end
      taskListProgressApplied = true
      ToDo.AutoTrackTaskListTop(previousTop, ToDo._taskListSteps[1])
      RenderOpenWindows()
    end
  end
  for _, step in ipairs(routeSteps or {}) do
    objectiveTasks[#objectiveTasks + 1] = step
    unmappedTaskRows[#objectiveTasks] = false
  end
  for _, group in ipairs(unmappedGroups or {}) do
    for _, row in ipairs(group.items or {}) do
      if type(row.task) == "table" then
        objectiveTasks[#objectiveTasks + 1] = row.task
        unmappedTaskRows[#objectiveTasks] = row
      end
    end
  end
  local pureQuestProgress = type(diff) == "table"
    and not next(diff.addedQuestIDs or {})
    and not next(diff.removedQuestIDs or {})
    and type(diff.quests) == "table"
    and (next(diff.quests) or #(diff.objectives or {}) > 0)
    and event ~= "QUEST_TURNED_IN"
  local taskProgressCompleted = false
  for _, change in ipairs(type(diff) == "table" and diff.objectives or {}) do
    local current = type(change) == "table" and change.current
    local fulfilled = type(current) == "table" and tonumber(current.numFulfilled)
    local required = type(current) == "table" and tonumber(current.numRequired)
    if type(current) == "table" and (current.finished == true
      or fulfilled and required and required > 0 and fulfilled >= required) then
      taskProgressCompleted = true
      break
    end
  end
  if not taskProgressCompleted then
    for _, change in pairs(type(diff) == "table" and diff.quests or {}) do
      local previous = type(change) == "table" and change.previous
      local current = type(change) == "table" and change.current
      if type(current) == "table" and current.complete == true
        and (type(previous) ~= "table" or previous.complete ~= true) then
        taskProgressCompleted = true
        break
      end
    end
  end
  local routeProgressApplied = false
  local updatedObjectiveCount
  if type(diff) == "table" then
    routeProgressApplied, updatedObjectiveCount =
      ToDo.ApplyQuestProgressToVisibleRoute(event, diff, objectiveTasks, unmappedTaskRows)
  end
  if routeProgressApplied then
    RenderOpenWindows()
    FlushBatchedRender()
  end
  if pureQuestProgress and type(plannerInputSnapshot) == "table" then
    local frame = windows.frame
    local expectedChange = type(confirmation.IsExpectedPlannerQuestChange) == "function"
      and confirmation.IsExpectedPlannerQuestChange(
        plannerInputSnapshot, event, questID, diff, taskListSourceTasks)
    local pendingTurnIn = type(confirmation.IsPendingPlannerTurnInProgress) == "function"
      and confirmation.IsPendingPlannerTurnInProgress(
        plannerInputSnapshot, diff, questLogStateTracker.pendingTurnIns,
        taskListSourceTasks)
    local canContinueSearch = frame and frame.buildingRoute
      and (frame.goalSearchActive or frame.goalRouteBuild)
      and frame.goalSearchRevalidationReady == true
      and (expectedChange or pendingTurnIn)
    if routeProgressApplied or taskListProgressApplied then
      if not routeProgressApplied then
        RouteBuildLog(event, string.format(
          "Updated progress for %d task-list objective row(s) in place; ordering unchanged.",
          updatedObjectiveCount or 0))
      end
      if not routeProgressApplied then
        RenderOpenWindows()
        FlushBatchedRender()
      end
      ToDo.ScheduleQuestProgressPlannerUpdate(
        event, diff, questLogStateTracker.snapshot, canContinueSearch)
      if not taskProgressCompleted then
        return true, false, { tasks = {}, unmappedTaskCount = 0, questIDs = {} },
          taskListProgressApplied
      end
    else
      ToDo.ScheduleQuestProgressPlannerUpdate(
        event, diff, questLogStateTracker.snapshot, canContinueSearch)
    end
  end
  local plannedTasks = confirmation.BuildPlannedQuestTaskIndex(
    routeSteps, unmappedGroups, plannerInputSnapshot, taskListSourceTasks)
  local plannedObjectives = plannedTasks.objectives
  local plannedAccepts = plannedTasks.accepts
  local plannedTurnIns = plannedTasks.turnIns
  local handled = false
  local reconciliationSummary = {
    tasks = {},
    unmappedTaskCount = 0,
    questIDs = {},
  }
  local reportedUnexpectedQuestIDs = {}
  if event == "QUEST_TURNED_IN" then
    local turnedInQuestID = tonumber(questID)
    if turnedInQuestID then
      local questTaskKinds = {
        availableQuest = true,
        objective = true,
        dungeonEntry = true,
        turnin = true,
      }
      local routeTaskIndex
      for index, step in ipairs(routeSteps or {}) do
        local taskQuestID = tonumber(step.questID)
        local plannedQuestID = tonumber(step.plannedForAvailableQuestID)
        if questTaskKinds[step.kind]
          and (taskQuestID == turnedInQuestID or plannedQuestID == turnedInQuestID) then
          routeTaskIndex = index
          break
        end
      end
      if routeTaskIndex then
        local confirmedTurnIn = {
          status = "confirmed",
          expected = { type = "turnInQuest", questID = turnedInQuestID },
          actual = { questID = turnedInQuestID },
        }
        handled = ToDo.RouteActionIntegration.ApplyConfirmation(
          routeTaskIndex, confirmedTurnIn, event) or handled
      end

      local removedUnmappedTask = false
      for groupIndex = #(unmappedGroups or {}), 1, -1 do
        local group = unmappedGroups[groupIndex]
        for rowIndex = #(group.items or {}), 1, -1 do
          local task = group.items[rowIndex].task
          local taskQuestID = type(task) == "table" and tonumber(task.questID)
          local plannedQuestID =
            type(task) == "table" and tonumber(task.plannedForAvailableQuestID)
          if type(task) == "table" and questTaskKinds[task.kind]
            and (taskQuestID == turnedInQuestID or plannedQuestID == turnedInQuestID) then
            table.remove(group.items, rowIndex)
            removedUnmappedTask = true
          end
        end
        if #group.items == 0 then table.remove(unmappedGroups, groupIndex) end
      end
      if removedUnmappedTask then
        handled = true
        RenderOpenWindows()
      end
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
    local step = routeSteps[index]
    local result = ToDo.RouteActionConfirmation.ObserveQuest(
        step, event, questID, diff, questLogStateTracker.snapshot)
    if result and result.status ~= "mismatch" then
      local applied = ToDo.RouteActionIntegration.ApplyConfirmation(index, result, event)
      handled = applied or handled
    end
  end

  if type(diff) == "table" then
    local addedQuestIDs = {}
    for rawQuestID in pairs(diff.addedQuestIDs or {}) do
      local addedQuestID = tonumber(rawQuestID)
      if addedQuestID and not plannedAccepts[addedQuestID]
        and not ToDo.AvailableQuest.IsBlacklisted(addedQuestID) then
        addedQuestIDs[#addedQuestIDs + 1] = addedQuestID
      end
    end
    table.sort(addedQuestIDs)
    for _, addedQuestID in ipairs(addedQuestIDs) do
      reportedUnexpectedQuestIDs[addedQuestID] = true
      local frame = windows.frame
      if frame and frame.buildingRoute and not frame.routeBuildPlannerInputs then
        local message = "Quest #" .. tostring(addedQuestID)
          .. " was accepted while planner inputs were still being prepared; planned coverage is not yet known."
        RouteBuildLog(event, message)
        SetStatus(message)
      elseif not plannedTasks.quests[addedQuestID] then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          "quest #" .. tostring(addedQuestID),
          "The accepted quest was not in the loaded tasks; task sources were left unchanged.",
          0, false)
      end
    end

    for _, change in ipairs(diff.objectives or {}) do
      local changedQuestID, objectiveID =
        tonumber(change.questID), tonumber(change.objectiveID)
      local questChange = changedQuestID and type(diff.quests) == "table"
        and (diff.quests[changedQuestID] or diff.quests[tostring(changedQuestID)])
      local questCurrent = type(questChange) == "table" and questChange.current
      local completedQuestHasPlannedTurnIn = changedQuestID
        and plannedTurnIns[changedQuestID]
        and type(questCurrent) == "table" and questCurrent.complete == true
      if changedQuestID and objectiveID
        and not ToDo.AvailableQuest.IsBlacklisted(changedQuestID)
        and not (plannedTurnIns[changedQuestID]
          and (completedQuestHasPlannedTurnIn
            or questLogStateTracker.pendingTurnIns
              and questLogStateTracker.pendingTurnIns[changedQuestID]
              and type(change.previous) == "table"
              and type(change.current) == "table"))
        and not (plannedObjectives[changedQuestID]
          and plannedObjectives[changedQuestID][objectiveID]) then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          string.format("quest #%d objective #%d", changedQuestID, objectiveID),
          "The changed objective was not part of the current route or loaded task set.")
      end
    end
    for rawQuestID in pairs(diff.addedQuestIDs or {}) do
      local addedQuestID = tonumber(rawQuestID)
      if addedQuestID and not plannedAccepts[addedQuestID]
        and not plannedTasks.quests[addedQuestID]
        and not ToDo.AvailableQuest.IsBlacklisted(addedQuestID)
        and not reportedUnexpectedQuestIDs[addedQuestID] then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          "quest #" .. tostring(addedQuestID),
          "The quest was accepted without a corresponding planned quest task.")
      end
    end
    for rawQuestID, change in pairs(diff.quests or {}) do
      local changedQuestID = tonumber(rawQuestID)
      local current = type(change) == "table" and change.current
      if changedQuestID and not ToDo.AvailableQuest.IsBlacklisted(changedQuestID)
        and type(current) == "table" and current.complete == true
        and not plannedTurnIns[changedQuestID]
        and not plannedTasks.quests[changedQuestID] then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          "quest #" .. tostring(changedQuestID) .. " hand-in",
          "The quest became complete without a planned hand-in task.")
      end
    end
    if event == "QUEST_TURNED_IN" then
      local turnedInQuestID = tonumber(questID)
      if turnedInQuestID and not ToDo.AvailableQuest.IsBlacklisted(turnedInQuestID)
        and not plannedTurnIns[turnedInQuestID]
        and not plannedTasks.quests[turnedInQuestID] then
        ToDo.RouteActionIntegration.ReportUnplannedEventTask(event, event,
          "quest #" .. tostring(turnedInQuestID) .. " hand-in",
          "The quest had no planned hand-in task.")
      end
    end
  end

  local function activeQuestTasks(questID)
    local tasks = {}
    local function add(task)
      if type(task) ~= "table" then return end
      local taskQuestID = tonumber(task.questID)
      local plannedQuestID = tonumber(task.plannedForAvailableQuestID)
      if taskQuestID == questID or plannedQuestID == questID then
        if task.kind ~= "availableQuest" then tasks[#tasks + 1] = task end
      end
    end
    for _, step in ipairs(routeSteps or {}) do add(step) end
    for _, group in ipairs(unmappedGroups or {}) do
      for _, row in ipairs(group.items or {}) do add(row.task) end
    end
    return tasks
  end
  local function updatePlannerQuestTasks(operation, changedQuestID)
    if operation == "QUEST_ACCEPTED"
      and ToDo.AvailableQuest.IsBlacklisted(changedQuestID)
      and type(questLogStateTracker.snapshot) ~= "table" then
      return false
    end
    local plannerInputs = ToDo.RoutePlannerInputSnapshot
    local current = type(plannerInputs) == "table"
      and type(plannerInputs.Get) == "function" and plannerInputs.Get()
    local activeTasks = operation == "QUEST_ACCEPTED"
      and activeQuestTasks(changedQuestID) or nil
    if type(activeTasks) == "table" and #activeTasks == 0 then activeTasks = nil end
    local updated, changed = confirmation.ApplyQuestEventToPlannerInputs(
      current, operation, changedQuestID, activeTasks)
    if type(current) == "table" then
      local reconciled, reconcileError, routeConflict =
        ToDo.RouteActionIntegration.ReconcilePlannerQuestState(
          updated, operation, changedQuestID)
      if reconciled then
        updated = reconciled
      else
        local reason = "Target Goals need a reload: " .. tostring(reconcileError)
        plannerInputs.MarkStale(reason)
        RouteBuildLog(event, reason)
        ToDo.LogDiagnostic("Target Goals event update", reason)
      end
      if routeConflict then
        ToDo.RouteStaleness.MarkForCurrentRoute(routeConflict, event, false)
      end
      local previousReason = plannerInputs.staleReason
      local saved, saveError = plannerInputs.Set(updated, true)
      if not saved then
        local message = "Could not update Target Goals after "
          .. tostring(operation) .. ": " .. tostring(saveError)
        RouteBuildLog(event, message)
        ToDo.LogDiagnostic("Target Goals event update", message)
        plannerInputs.MarkStale(message)
      elseif previousReason then
        plannerInputs.MarkStale(previousReason)
      end
      ToDo.RouteStaleness.UpdateTaskExplorer()
    end
    if type(questLogStateTracker.snapshot) == "table" and #routeSteps > 0 then
      local overflow, _, issue = ToDo.ActionState.ValidateQuestLogCapacity(
        questLogStateTracker.snapshot, routeSteps)
      if issue then
        ToDo.RouteStaleness.MarkForCurrentRoute(issue.message, event, false)
      elseif overflow then
        local step = routeSteps[overflow]
        ToDo.RouteStaleness.MarkForCurrentRoute(string.format(
          "Quest log capacity blocks route stop %d (quest #%s).",
          overflow, tostring(step.questID or "?")), event, false)
      end
    end
    return changed or handled
  end

  local acceptedQuestIDs = {}
  for rawQuestID in pairs(type(diff) == "table" and diff.addedQuestIDs or {}) do
    local addedQuestID = tonumber(rawQuestID)
    if addedQuestID then acceptedQuestIDs[#acceptedQuestIDs + 1] = addedQuestID end
  end
  table.sort(acceptedQuestIDs)
  for _, acceptedQuestID in ipairs(acceptedQuestIDs) do
    handled = updatePlannerQuestTasks("QUEST_ACCEPTED", acceptedQuestID) or handled
  end
  if event == "QUEST_TURNED_IN" and tonumber(questID) then
    handled = updatePlannerQuestTasks("QUEST_TURNED_IN", tonumber(questID)) or handled
  end
  if event ~= "QUEST_TURNED_IN" and type(diff) == "table" then
    local removedQuestIDs = {}
    for rawQuestID in pairs(diff.removedQuestIDs or {}) do
      local removedQuestID = tonumber(rawQuestID)
      if removedQuestID then removedQuestIDs[#removedQuestIDs + 1] = removedQuestID end
    end
    table.sort(removedQuestIDs)
    if #removedQuestIDs > 0 then
      local inputs = ToDo.RoutePlannerInputSnapshot
      local current = not inputs.staleReason and inputs.Get()
      local candidates = {}
      for _, id in ipairs(removedQuestIDs) do candidates[#candidates + 1] = { questID = id } end
      local updated, accepted, rejected
      if current then
        updated, accepted, rejected = ToDo.GoalQuestDiscovery.ProjectAbandons(
          current, candidates, { allowLocked = true })
      end
      local errorReason
      if not updated or #accepted ~= #candidates then
        errorReason = not updated and accepted
          or rejected and rejected[1] and rejected[1].reason
          or "cached quest stages are unavailable"
      else
        for _, id in ipairs(removedQuestIDs) do
          local reconciled, reason = ToDo.RouteActionIntegration.ReconcilePlannerQuestState(
            updated, "QUEST_REMOVED", id)
          if not reconciled then errorReason = reason; break end
          updated = reconciled
        end
      end
      if not errorReason then
        local saved, saveError = inputs.Set(updated, true)
        if not saved then errorReason = saveError end
      end
      if errorReason then
        local reason = "Quest removal could not be reconciled: " .. tostring(errorReason)
          .. " Reload Target Goals."
        inputs.MarkStale(reason)
        RouteBuildLog(event, reason)
        ToDo.LogDiagnostic("Target Goals event update", reason)
        ToDo.RouteStaleness.MarkForCurrentRoute(reason, event, false)
      else
        if #routeSteps > 0 then
          ToDo.RouteStaleness.MarkForCurrentRoute(
            "A quest was abandoned and Target Goals were updated; rebuild the route.", event, false)
        end
        RouteBuildLog(event, "Confirmed quest removal and updated Target Goals.")
        RenderOpenWindows()
      end
      ToDo.RouteStaleness.UpdateTaskExplorer()
      handled = true
    end
  end
  return handled, false, reconciliationSummary, taskListProgressApplied
end

function ToDo.RouteActionIntegration.ReconcileLearnedRecipe(event, recipeID)
  recipeID = tonumber(recipeID)
  if not Number(recipeID) or recipeID <= 0 or recipeID ~= math.floor(recipeID) then
    local message = "A recipe-learning event did not include a valid recipe ID."
    ToDo.LogDiagnostic("Recipe progress", message)
    return false, message
  end
  if type(db) ~= "table" then
    local message = "Saved recipe state is unavailable."
    ToDo.LogDiagnostic("Recipe progress", message)
    return false, message
  end

  local recipes = ToDo.RecipeCatalog
  local wasKnown = type(recipes) == "table"
    and type(recipes.IsKnown) == "function" and recipes.IsKnown(recipeID) == true
  db.characterRecipes = type(db.characterRecipes) == "table"
    and db.characterRecipes or {}
  local key = CharacterKey()
  local saved = type(db.characterRecipes[key]) == "table"
    and db.characterRecipes[key] or {}
  saved.known = type(saved.known) == "table" and saved.known or {}
  local savedKnown = saved.known[recipeID] == true
    or saved.known[tostring(recipeID)] == true
  saved.known[recipeID] = true
  db.characterRecipes[key] = saved
  ApplyRecipeState()

  local taskListChanged = 0
  local taskListActive = ToDo._taskListMode == true
    and type(ToDo._taskListSourceTasks) == "table"
  if taskListActive then
    local steps = ToDo.Navigation.Steps()
    local index = ToDo.Navigation.AutomaticStepIndex(steps)
    local previousTop = index and steps[index]
    local confirmation = ToDo.RouteActionConfirmation
    if type(confirmation) == "table"
      and type(confirmation.ApplyRecipeLearned) == "function" then
      local _, changedCount = confirmation.ApplyRecipeLearned(
        ToDo._taskListSourceTasks, recipeID)
      taskListChanged = changedCount
    end
    if taskListChanged > 0 then
      ToDo._taskListQuestCompletionCache = nil
      ToDo.TaskListQuestProgressIndices({})
      ToDo.AutoTrackTaskListTop(previousTop, nil)
      RenderOpenWindows()
    end
  end

  local routeChanged = false
  local recipe = type(recipes) == "table" and type(recipes.Get) == "function"
    and recipes.Get()[recipeID]
  local outputItemID = type(recipe) == "table" and tonumber(recipe.outputItemID)
  if not wasKnown and not savedKnown and outputItemID then
    local changedItems = { [outputItemID] = true }
    local snapshot = ToDo.RoutePlannerInputSnapshot.Get()
    routeChanged = ToDo.RouteActionIntegration.ReferencesChangedItems(
      changedItems, snapshot)
    if routeChanged then
      for _, sourceKey in ipairs({ "questObjectives", "pvpQuests", "availableQuests" }) do
        ToDo.RouteSourceCache.values[sourceKey] = nil
      end
      ToDo.RouteStaleness.MarkForCurrentRoute(
        "A recipe used by loaded tasks was learned.", event)
    end
  end

  if not wasKnown or not savedKnown or taskListChanged > 0 then
    ToDo.LogDiagnostic("Recipe progress", string.format(
      "%s: recipe #%d learned%s%s.", tostring(event), recipeID,
      taskListChanged > 0 and "; Task List row updated" or "",
      routeChanged and "; loaded tasks use its output" or ""))
    return true
  end
  return false
end

function ToDo.RouteActionIntegration.ReconcileBagItemObjectives(event, changedItemIDs)
  local itemIDs, seenItemIDs = {}, {}
  local function trackItem(itemID)
    itemID = tonumber(itemID)
    if Number(itemID) and itemID > 0 and itemID == math.floor(itemID)
      and not seenItemIDs[itemID] then
      itemIDs[#itemIDs + 1] = itemID
      seenItemIDs[itemID] = true
    end
  end
  local hasChangedItemDelta = type(changedItemIDs) == "table"
  local changedItems = {}
  for _, itemID in ipairs(hasChangedItemDelta and changedItemIDs or {}) do
    itemID = tonumber(type(itemID) == "table" and itemID.itemID or itemID)
    if Number(itemID) and itemID > 0 and itemID == math.floor(itemID) then
      changedItems[itemID] = true
    end
  end
  local routeStepIndices, routeStepSet = {}, {}
  local function trackRouteItem(itemID, stepIndex)
    itemID = tonumber(itemID)
    if Number(itemID) and itemID > 0 and itemID == math.floor(itemID)
      and (not hasChangedItemDelta or changedItems[itemID]) then
      trackItem(itemID)
      if not routeStepSet[stepIndex] then
        routeStepSet[stepIndex] = true
        routeStepIndices[#routeStepIndices + 1] = stepIndex
      end
    end
  end
  for stepIndex, step in ipairs(routeSteps or {}) do
    if type(step) == "table" then
      if step.inventoryTracked == true then
        trackRouteItem(step.objectiveItemID, stepIndex)
      end
      for _, requirement in ipairs(
        type(step.precollectItemRequirements) == "table"
          and step.precollectItemRequirements or {}) do
        if type(requirement) == "table" then
          trackRouteItem(requirement.itemID, stepIndex)
        end
      end
    end
  end
  local taskListActive = ToDo._taskListMode == true
    and type(ToDo._taskListSourceTasks) == "table"
  local previousTaskListTop
  if taskListActive then
    local steps = ToDo.Navigation.Steps()
    local index = ToDo.Navigation.AutomaticStepIndex(steps)
    previousTaskListTop = index and steps[index]
    ToDo.TaskListQuestProgressIndices({})
    local index = ToDo._taskListQuestProgressIndex
    if hasChangedItemDelta then
      for itemID in pairs(changedItems) do
        if #(index.sourceByItem[itemID] or {}) > 0 then
          trackItem(itemID)
        end
      end
    else
      for itemID in pairs(index.sourceByItem or {}) do trackItem(itemID) end
    end
  end
  if #itemIDs == 0 then return false end

  table.sort(routeStepIndices)
  local bagItems, inventoryError =
    ToDo.RouteEventTraceState.CaptureBagInventory(itemIDs)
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
    confirmation.ApplyBagItemProgress(routeSteps, bagItems,
      hasChangedItemDelta and routeStepIndices or nil)
  if updatedCount > 0 then routeSteps = updatedSteps end
  local taskListUpdatedCount, taskListThresholdChanged = 0, false
  local taskListSourceIndices, completedObjectiveKeys
  if taskListActive then
    taskListSourceIndices, completedObjectiveKeys =
      ToDo.TaskListBagProgressIndices(itemIDs)
    local sourceTasks = ToDo._taskListSourceTasks
    local updatedSource, sourceCount, sourceThreshold = confirmation.ApplyBagItemProgress(
      sourceTasks, bagItems, taskListSourceIndices,
      completedObjectiveKeys)
    if sourceCount > 0 then
      ToDo._taskListSourceTasks = updatedSource
    end
    taskListUpdatedCount = sourceCount
    taskListThresholdChanged = sourceThreshold
  end
  local recipeWorkflowChanged = taskListActive
    and type(ToDo.RefreshRecipeTaskListWorkflows) == "function"
    and ToDo.RefreshRecipeTaskListWorkflows(
      hasChangedItemDelta and changedItems or nil, bagItems, itemIDs) == true
  if updatedCount == 0 and taskListUpdatedCount == 0
    and not recipeWorkflowChanged then
    return false, false
  end
  if recipeWorkflowChanged then taskListThresholdChanged = true end
  thresholdChanged = thresholdChanged or taskListThresholdChanged
  if thresholdChanged then
    RouteBuildLog(event, string.format(
      "Updated bag-backed progress for %d route and %d task-list row(s).",
      updatedCount, taskListUpdatedCount))
  end

  if recipeWorkflowChanged then
    -- The focused workflow refresh already replaced and reordered the rows.
  elseif taskListThresholdChanged and ToDo._taskListPathActive == true then
    ToDo.TaskListQuestProgressIndices({})
    ToDo.AutoTrackTaskListTop(previousTaskListTop, nil)
    RenderOpenWindows()
  elseif taskListThresholdChanged then
    local orderingJob = ToDo._taskListOrderingJob
    if type(orderingJob) == "table" then
      orderingJob.cancelRequested = true
      orderingJob.completed = true
      ToDo._taskListOrderingJob = nil
    end
    local actionableSteps = {}
    for _, step in ipairs(ToDo._taskListSteps or {}) do
      if step.objectiveSatisfied ~= true and step.craftChainObsolete ~= true then
        actionableSteps[#actionableSteps + 1] = step
      end
    end
    ToDo._taskListSteps = actionableSteps
    ToDo.TaskListQuestProgressIndices({})
    ToDo.AutoTrackTaskListTop(previousTaskListTop, ToDo._taskListSteps[1])
    local playerOK, taskListOrigin = pcall(ToDo.WorldContext.Player)
    ToDo._taskListEdges = ToDo.RouteOrdering.BuildTaskListEdges(
      actionableSteps, playerOK and taskListOrigin or nil,
      ToDo._taskListTravelTime, "nearest")
    activeStepIndex = nil
    for stepIndex, step in ipairs(actionableSteps) do
      if step.objectiveSatisfied ~= true and step.craftChainObsolete ~= true then
        activeStepIndex = stepIndex
        break
      end
    end
    RenderOpenWindows()
  elseif taskListUpdatedCount > 0 then
    for _, task in ipairs(ToDo._taskListSourceTasks or {}) do
      if type(task) == "table"
        and (task.kind == "recipeVendorReminder"
          or task.kind == "recipeAcquisition")
        and task.recipeItemInBags == true
        and ToDo.Navigation.manualRouteKey == task.routeKey then
        ToDo.Navigation.manualRouteKey = nil
        ToDo.Navigation.manualSourceCategory = nil
        ToDo.Navigation.manualSourceStepIndex = nil
        break
      end
    end
    ToDo.AutoTrackTaskListTop(previousTaskListTop, ToDo._taskListSteps[1])
    RenderOpenWindows()
  end

  if updatedCount > 0 and thresholdChanged and activeStepIndex then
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
        local routed, navigationError = ToDo.Navigation.NavigateToTrackedTask()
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

  if updatedCount > 0 then RememberRouteForBuildRecovery(true) end
  if thresholdChanged then
    SetStatus("Item objective state updated from your bags.")
    RenderOpenWindows()
  elseif windows.frame
    and type(windows.frame.UpdateItemProgress) == "function" then
    windows.frame:UpdateItemProgress(routeSteps)
  end
  return true, thresholdChanged
end

-- Let the bank scan publish before resolving bag-to-bank recipe transitions.
local BAG_ITEM_PROGRESS_DEBOUNCE_SECONDS = 0.25
local bagItemProgressUpdatePending = false

local function ScheduleBagItemProgressReconciliation(receivedAt, itemChanges)
  local pendingItemIDs = ToDo._pendingBagItemProgressIDs
  if type(pendingItemIDs) ~= "table" then
    pendingItemIDs = {}
    ToDo._pendingBagItemProgressIDs = pendingItemIDs
  end
  if type(itemChanges) == "table" then
    for _, change in ipairs(itemChanges) do
      local itemID = tonumber(type(change) == "table" and change.itemID or change)
      if Number(itemID) and itemID > 0 and itemID == math.floor(itemID) then
        pendingItemIDs[itemID] = true
      end
    end
  else
    ToDo._pendingBagItemProgressDeltaUnknown = true
  end
  if bagItemProgressUpdatePending then return end
  if not ToDo._pendingBagItemProgressDeltaUnknown and not next(pendingItemIDs) then
    return
  end
  bagItemProgressUpdatePending = true
  local function reconcile()
    bagItemProgressUpdatePending = false
    local changedIDs
    if not ToDo._pendingBagItemProgressDeltaUnknown then
      changedIDs = {}
      for itemID in pairs(pendingItemIDs) do
        changedIDs[#changedIDs + 1] = itemID
      end
      table.sort(changedIDs)
    end
    for itemID in pairs(pendingItemIDs) do pendingItemIDs[itemID] = nil end
    ToDo._pendingBagItemProgressDeltaUnknown = nil
    local integration = ToDo.RouteActionIntegration
    if type(integration) ~= "table"
      or type(integration.ReconcileBagItemObjectives) ~= "function" then
      return
    end
    local startedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    local handled, thresholdChanged =
      integration.ReconcileBagItemObjectives("BAG_UPDATE_DELAYED", changedIDs)
    if thresholdChanged and windows.frame then windows.UpdateHeader() end
    local completedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    if handled and thresholdChanged then
      local trace = ToDo.RouteEventTraceState.NewRouteEventTrace(
        "BAG_UPDATE_DELAYED", receivedAt, false)
      trace.handlerMs = math.max(0, completedAt - startedAt)
      trace.waitMs = math.max(0, startedAt - receivedAt)
      ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(
        trace, "unchanged", completedAt)
    end
  end
  if not ToDo.Ports.After(BAG_ITEM_PROGRESS_DEBOUNCE_SECONDS, reconcile,
      "bag item reconciliation") then
    reconcile()
  end
end

-- Bank contents are character state captured while the bank frame is open.
local BANK_SCAN_DEBOUNCE_SECONDS = 0.2
local bankFrameOpen, bankScanPending = false, false
local tradeSkillScanPending = false

function ToDo.RouteActionIntegration.ChangedItemCounts(previous, current)
  local changed = {}
  previous = type(previous) == "table" and previous or {}
  current = type(current) == "table" and current or {}
  for id, count in pairs(current) do
    local key = tonumber(id) or id
    if (tonumber(previous[key] or previous[tostring(key)]) or 0) ~= tonumber(count) then
      changed[key] = true
    end
  end
  for id, count in pairs(previous) do
    local key = tonumber(id) or id
    if (tonumber(current[key] or current[tostring(key)]) or 0) ~= tonumber(count) then
      changed[key] = true
    end
  end
  return changed
end

function ToDo.RouteActionIntegration.ReferencesChangedItems(changedItems, snapshot)
  local function matches(step)
    if changedItems[tonumber(step.itemSourceItemID)]
      or changedItems[tonumber(step.objectiveItemID)] then return true end
    for _, item in ipairs(type(step.precollectItemRequirements) == "table"
        and step.precollectItemRequirements or {}) do
      if type(item) == "table" and changedItems[tonumber(item.itemID)] then return true end
    end
    return false
  end
  local context = type(snapshot) == "table" and snapshot.planningContext
  local discovery = type(context) == "table" and context.discovery
  for _, tasks in ipairs({ routeSteps, type(snapshot) == "table" and snapshot.tasks or {},
    type(snapshot) == "table" and snapshot.optionalTasks or {},
    type(context) == "table" and context.conditionalTasks or {},
    type(discovery) == "table" and discovery.recoveryStops or {} }) do
    for _, step in ipairs(type(tasks) == "table" and tasks or {}) do
      if type(step) == "table" and matches(step) then return true end
    end
  end
  return false
end

function ToDo.RouteActionIntegration.InvalidateActiveSearch(reason, trigger)
  ToDo.RouteStaleness.MarkForCurrentRoute(reason, trigger)
  if activePlannerInputSnapshotJob then activePlannerInputSnapshotJob.cancelRequested = true end
  local frame = windows.frame
  if frame and frame.buildingRoute and (frame.goalSearchActive or frame.goalRouteBuild) then
    frame.goalSearchSnapshotChanged = true
    frame.routeBuildRestartAfterReconciliation = false
  end
end

local function SaveBankSnapshot(trigger)
  local game = ToDo.Ports.Get("wow")
  if type(db) ~= "table" or type(game) ~= "table"
    or type(game.GetBankItemCounts) ~= "function" then
    return false
  end
  local ok, items, reason = pcall(game.GetBankItemCounts, game)
  if not ok or type(items) ~= "table" then
    ToDo.LogDiagnostic("Bank snapshot", "Scan failed after " .. tostring(trigger)
      .. ": " .. tostring(ok and reason or items))
    return false
  end
  local previous = BankSnapshot()
  local previousItems = previous and previous.items or {}
  local changedItems = ToDo.RouteActionIntegration.ChangedItemCounts(previousItems, items)
  local changedCount = 0
  for _ in pairs(changedItems) do changedCount = changedCount + 1 end
  local scannedAt = type(time) == "function" and time() or 0
  local locations, newLocation = ToDo.BankLocationSnapshot(previous, scannedAt)
  db.bankSnapshots = type(db.bankSnapshots) == "table" and db.bankSnapshots or {}
  db.bankSnapshots[CharacterKey()] = {
    items = items,
    scannedAt = scannedAt,
    locations = locations,
  }
  if previous and changedCount == 0 then
    if newLocation then
      if type(ToDo.RefreshRecipeTaskListWorkflows) == "function" then
        ToDo.RefreshRecipeTaskListWorkflows(nil, nil, nil, true)
      end
      RenderOpenWindows()
      return true
    end
    return false
  end

  local inputs = ToDo.RoutePlannerInputSnapshot
  local snapshot = inputs.Get()
  local routeChanged = ToDo.RouteActionIntegration.ReferencesChangedItems(changedItems, snapshot)
  ToDo.LogDiagnostic("Bank snapshot", tostring(changedCount)
    .. " item type(s) changed after " .. tostring(trigger)
    .. (routeChanged and "; no simulated bank dependency" or "; route unchanged"))
  local frame = windows.frame
  local context = type(snapshot) == "table" and snapshot.planningContext
  if type(context) == "table" and type(context.goalState) == "table"
    and not inputs.staleReason then
    local updated = ToDo.RouteSourceCache.CopyFields(snapshot)
    updated.planningContext = ToDo.RouteSourceCache.CopyFields(context)
    updated.planningContext.goalState =
      ToDo.RouteSourceCache.CopyFields(context.goalState)
    updated.planningContext.goalState.bankItems = items
    if type(context.goalState.captureAvailability) == "table" then
      updated.planningContext.goalState.captureAvailability =
        ToDo.RouteSourceCache.CopyFields(context.goalState.captureAvailability)
      updated.planningContext.goalState.captureAvailability.bankItems = true
    end
    local saved, saveError = inputs.Set(updated, true)
    if not saved then
      ToDo.RouteActionIntegration.InvalidateActiveSearch(
        "Could not update bank state: " .. tostring(saveError), trigger)
    elseif frame then
      if frame.routeBuildPlannerInputs == snapshot then frame.routeBuildPlannerInputs = saved end
      if frame.goalSearchLiveInputs == snapshot then frame.goalSearchLiveInputs = saved end
    end
  end
  RenderOpenWindows()
  return true
end
ToDo.SaveBankSnapshot = SaveBankSnapshot

local function HandleBankEvent(event)
  if event == "BANKFRAME_CLOSED" then
    bankFrameOpen = false
    return
  end
  if event == "BANKFRAME_OPENED" then bankFrameOpen = true end
  if not bankFrameOpen or bankScanPending then return end
  bankScanPending = true
  local function scan()
    bankScanPending = false
    if bankFrameOpen then SaveBankSnapshot(event) end
  end
  if not ToDo.Ports.After(BANK_SCAN_DEBOUNCE_SECONDS, scan,
      "bank scan") then scan() end
end

-- The item index follows quest task inputs, not inventory-only snapshot copies.
ToDo._questItemKeepIndexState = type(ToDo._questItemKeepIndexState) == "table"
  and ToDo._questItemKeepIndexState or {}

local function StartQuestItemKeepIndexBuild(tasks, getQuestTaskData)
  local state = ToDo._questItemKeepIndexState
  local job = { completed = false, cancelRequested = false }
  state.job = job
  local snapshot = {
    taskListSeedTasks = tasks.taskList,
    tasks = tasks.planner,
    optionalTasks = tasks.optional,
    conditionalTasks = tasks.conditional,
    planningContext = { conditionalTasks = tasks.contextConditional },
  }
  local worker = coroutine.create(function()
    local workCount = 0
    local sliceStartedAt = ToDo.Ports.NowMilliseconds()
    return ToDo.QuestItemKeep.BuildIndex(snapshot, getQuestTaskData, function()
      if job.cancelRequested then return false end
      workCount = workCount + 1
      local now = ToDo.Ports.NowMilliseconds()
      if workCount < 24 and now - sliceStartedAt < 5 then return true end
      workCount = 0
      sliceStartedAt = now
      return coroutine.yield() ~= true
    end)
  end)

  local function finish(index, buildError)
    if job.completed or state.job ~= job then return end
    job.completed = true
    state.job = nil
    if job.cancelRequested then return end
    if type(index) ~= "table" then
      state.error = tostring(buildError or "The item index could not be built.")
      if type(ToDo.LogDiagnostic) == "function" then
        ToDo.LogDiagnostic("Quest item index", state.error)
      end
      return
    end
    state.index = index
    state.error = nil
    local tooltipGuard = ToDo.QuestItemKeepGuard
    if type(tooltipGuard) == "table"
      and type(tooltipGuard.RefreshTooltip) == "function" then
      tooltipGuard.RefreshTooltip()
    end
  end

  local resume
  local function schedule()
    if ToDo.Ports.After(0, resume, "quest item index") == false then
      finish(nil, "The client timer API is unavailable.")
    end
  end
  resume = function()
    if job.completed or state.job ~= job then return end
    local success, index, buildError = coroutine.resume(worker, job.cancelRequested)
    if not success then
      finish(nil, index)
    elseif coroutine.status(worker) == "dead" then
      finish(index, buildError)
    else
      schedule()
    end
  end
  schedule()
end

local function sameQuestItemTaskList(first, second)
  if first == second then return true end
  if type(first) ~= "table" or type(second) ~= "table"
    or #first ~= #second then
    return false
  end
  local function sameNumber(left, right)
    return tonumber(left) == tonumber(right)
  end
  for index, task in ipairs(first) do
    local other = second[index]
    if type(task) ~= type(other) then return false end
    if type(task) == "table" then
      if not sameNumber(task.plannedForAvailableQuestID or task.questID,
          other.plannedForAvailableQuestID or other.questID)
        or task.questTitle ~= other.questTitle
        or task.kind ~= other.kind
        or task.futureQuestStage ~= other.futureQuestStage
        or not sameNumber(task.objectiveItemID, other.objectiveItemID)
        or not sameNumber(task.objectiveRequired, other.objectiveRequired) then
        return false
      end
      local requirements = type(task.precollectItemRequirements) == "table"
        and task.precollectItemRequirements or {}
      local otherRequirements = type(other.precollectItemRequirements) == "table"
        and other.precollectItemRequirements or {}
      if #requirements ~= #otherRequirements then return false end
      for requirementIndex, requirement in ipairs(requirements) do
        local otherRequirement = otherRequirements[requirementIndex]
        if type(requirement) ~= "table" or type(otherRequirement) ~= "table"
          or not sameNumber(requirement.itemID, otherRequirement.itemID)
          or not sameNumber(requirement.required, otherRequirement.required) then
          return false
        end
      end
    end
  end
  return true
end

function ToDo.QuestItemKeepIndex()
  local snapshot = ToDo.RoutePlannerInputSnapshot.Get()
  local hasSnapshot = type(snapshot) == "table"
  local taskSource = hasSnapshot
    and (type(snapshot.taskListSeedTasks) == "table"
      and snapshot.taskListSeedTasks or snapshot.tasks)
  local plannerTaskSource = hasSnapshot and snapshot.tasks
  local optionalTaskSource = hasSnapshot and snapshot.optionalTasks
  local conditionalTaskSource = hasSnapshot and snapshot.conditionalTasks
  local context = hasSnapshot and type(snapshot.planningContext) == "table"
    and snapshot.planningContext
  local contextConditionalTaskSource = context and context.conditionalTasks
  local state = ToDo._questItemKeepIndexState
  local optionalTasksChanged = not sameQuestItemTaskList(
    state and state.optionalTaskSource, optionalTaskSource)
  local conditionalTasksChanged = not sameQuestItemTaskList(
    state and state.conditionalTaskSource, conditionalTaskSource)
    or not sameQuestItemTaskList(
      state and state.contextConditionalTaskSource, contextConditionalTaskSource)
  local catalog = ToDo.MasterDataCatalog
  local getQuestTaskData = type(catalog) == "table"
    and catalog.GetQuestTaskData or nil
  if not state.initialized or state.hasSnapshot ~= hasSnapshot
    or not sameQuestItemTaskList(state.taskSource, taskSource)
    or not sameQuestItemTaskList(state.plannerTaskSource, plannerTaskSource)
    or optionalTasksChanged
    or conditionalTasksChanged
    or state.catalog ~= catalog
    or state.getQuestTaskData ~= getQuestTaskData then
    if state.job then
      state.job.cancelRequested = true
      state.job.completed = true
    end
    state.job = nil
    state.initialized = true
    state.hasSnapshot = hasSnapshot
    state.taskSource = taskSource
    state.plannerTaskSource = plannerTaskSource
    state.optionalTaskSource = optionalTaskSource
    state.conditionalTaskSource = conditionalTaskSource
    state.contextConditionalTaskSource = contextConditionalTaskSource
    state.catalog = catalog
    state.getQuestTaskData = getQuestTaskData
    state.index = nil
    state.error = nil
    if hasSnapshot then
      StartQuestItemKeepIndexBuild({
        taskList = taskSource,
        planner = plannerTaskSource,
        optional = optionalTaskSource,
        conditional = conditionalTaskSource,
        contextConditional = contextConditionalTaskSource,
      }, getQuestTaskData)
    end
  end
  return state.index, state.job ~= nil, state.error
end

local questItemKeep = ToDo.QuestItemKeep.New(ToDo.QuestItemKeepIndex, {
  game = function() return ToDo.Ports.Get("wow") end,
  after = function(delay, callback, label)
    return ToDo.Ports.After(delay, callback, label or "quest-item check")
  end,
  print = function(message)
    local game = ToDo.Ports.Get("wow")
    local chat = type(game) == "table" and game.DEFAULT_CHAT_FRAME
    if type(chat) == "table" and type(chat.AddMessage) == "function" then
      chat:AddMessage("|cff66ccffToDoTracker|r " .. message)
    elseif type(game) == "table" and type(game.print) == "function" then
      game.print("ToDoTracker " .. message)
    end
  end,
})
ToDo.QuestItemKeepGuard = questItemKeep

function ToDo.RouteActionIntegration.ReadTrackedSpell(spellID)
  local game = ToDo.Ports.Get("wow")
  local known, failed
  for _, query in ipairs({ type(game) == "table" and game.IsPlayerSpell or false,
      type(game) == "table" and game.IsSpellKnown or false }) do
    if type(query) == "function" then
      local ok, value = pcall(query, spellID)
      if ok and (value == true or value == 1) then return true end
      if ok and (value == false or value == 0) then known = false end
      if not ok or (value ~= true and value ~= 1 and value ~= false and value ~= 0) then
        failed = true
      end
    end
  end
  if known == nil or failed then
    return nil, "Could not read spell #" .. tostring(spellID) .. "."
  end
  return known
end

function ToDo.RouteActionIntegration.MovementSignature()
  local world = ToDo.WorldContext
  if type(world) ~= "table" or type(world.Movement) ~= "function" then
    return nil, "Movement options are unavailable."
  end
  local ok, movement = pcall(world.Movement)
  if not ok or type(movement) ~= "table" then
    return nil, "Could not read movement options: " .. tostring(movement)
  end
  local parts = {}
  for _, option in ipairs(movement) do
    if type(option) ~= "table" or type(option.name) ~= "string"
      or not Number(option.speed) or not Number(option.cast) then
      return nil, "A movement option is invalid."
    end
    if option.name ~= "Current mount" then
      parts[#parts + 1] = option.name .. ":" .. option.speed .. ":" .. option.cast
    end
  end
  table.sort(parts)
  return table.concat(parts, "|")
end

function ToDo.RouteActionIntegration.TrackSearchSpellInputs(frame, snapshot)
  frame.goalSearchSpellInputError = nil
  local ids, questIDs = {}, {}
  local function addSpell(value)
    local id = tonumber(value)
    if id and id ~= 0 then ids[math.abs(id)] = true end
  end
  local context = type(snapshot) == "table" and snapshot.planningContext
  local discovery = type(context) == "table" and context.discovery
  for _, tasks in ipairs({ type(snapshot) == "table" and snapshot.tasks or {},
    type(snapshot) == "table" and snapshot.optionalTasks or {},
    type(context) == "table" and context.conditionalTasks or {},
    type(discovery) == "table" and discovery.recoveryStops or {} }) do
    for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
      if type(task) == "table" then
        if task.kind == "classSkill" then addSpell(task.spellID) end
        local questID = tonumber(task.questID or task.plannedForAvailableQuestID)
        if questID then questIDs[questID] = true end
      end
    end
  end
  local projection = type(context) == "table" and context.availableQuestProjection
  local availability = type(projection) == "table" and projection.availability
  local records = type(availability) == "table" and availability.records
  if type(records) == "table" then
    for id in pairs(questIDs) do
      local record = records[id] or records[tostring(id)]
      if type(record) == "table" then addSpell(record.requiredSpell) end
    end
    for id, reason in pairs(type(availability.excluded) == "table"
        and availability.excluded or {}) do
      if reason == "required_spell" or reason == "forbidden_spell" then
        local record = records[id]
        if type(record) == "table" then addSpell(record.requiredSpell) end
      end
    end
  end
  local statuses = {}
  for id in pairs(ids) do
    local known, reason = ToDo.RouteActionIntegration.ReadTrackedSpell(id)
    if known == nil then
      frame.goalSearchSpellInputError = reason
      RouteBuildLog("Spell inputs", reason)
    else
      statuses[id] = known
    end
  end
  frame.goalSearchSpellInputs = statuses
  local movement, reason = ToDo.RouteActionIntegration.MovementSignature()
  frame.goalSearchMovementInput = movement
  if not movement then
    frame.goalSearchSpellInputError = reason
    RouteBuildLog("Spell inputs", reason)
  end
end

function ToDo.RouteActionIntegration.SearchSpellInputsChanged(frame)
  if frame.goalSearchSpellInputError then return nil, frame.goalSearchSpellInputError end
  if type(frame.goalSearchSpellInputs) ~= "table" then
    return nil, "Relevant spell inputs have not been captured."
  end
  for id, previous in pairs(frame.goalSearchSpellInputs) do
    local known, reason = ToDo.RouteActionIntegration.ReadTrackedSpell(id)
    if known == nil then return nil, reason end
    if known ~= previous then return true end
  end
  local movement, reason = ToDo.RouteActionIntegration.MovementSignature()
  if not movement then return nil, reason end
  return movement ~= frame.goalSearchMovementInput
end

function ToDo.RouteActionIntegration.ReconcileClassSkillObjectives(event)
  local confirmation = ToDo.RouteActionConfirmation
  if type(confirmation) ~= "table"
    or type(confirmation.ApplyClassSkillProgress) ~= "function" then
    return false
  end

  local taskListMode = ToDo._taskListMode == true
  local trackedSpells, sourceIndices, snapshotIndices = {}, {}, {}
  if taskListMode then
    ToDo.TaskListQuestProgressIndices({})
    local progressIndex = ToDo._taskListQuestProgressIndex
    for spellID in pairs(progressIndex.sourceBySpell or {}) do
      trackedSpells[spellID] = true
    end
  end

  for _, task in ipairs(type(routeSteps) == "table" and routeSteps or {}) do
    local spellID = type(task) == "table" and task.kind == "classSkill"
      and tonumber(task.spellID)
    if spellID then trackedSpells[spellID] = true end
  end
  local knownSpells = {}
  local game = ToDo.Ports.Get("wow")
  for spellID in pairs(trackedSpells) do
    local known
    if type(game) == "table" then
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

  local updatedSteps, routeUpdatedCount, newlySatisfied =
    confirmation.ApplyClassSkillProgress(routeSteps, knownSpells)
  if routeUpdatedCount > 0 then routeSteps = updatedSteps end

  local taskListUpdatedCount = 0
  if taskListMode and ToDo._taskListPathActive ~= true then
    local inputs = ToDo.RoutePlannerInputSnapshot
    local snapshot = type(inputs) == "table" and inputs.Get()
    sourceIndices, snapshotIndices =
      ToDo.TaskListSkillProgressIndices(knownSpells)
    local updatedSnapshotTasks, snapshotChangedCount
    if type(snapshot) == "table" and not inputs.staleReason then
      updatedSnapshotTasks, snapshotChangedCount =
        confirmation.ApplyClassSkillProgress(snapshot.tasks, knownSpells, snapshotIndices)
    end
    local sourceTasks = ToDo._taskListSourceTasks
    local updatedSource, sourceChangedCount
    if type(sourceTasks) == "table" then
      updatedSource, sourceChangedCount =
        confirmation.ApplyClassSkillProgress(
          sourceTasks, knownSpells, sourceIndices, true)
    end
    if (sourceChangedCount or 0) > 0 then
      ToDo._taskListSourceTasks = updatedSource
      taskListUpdatedCount = sourceChangedCount
    end
    if type(snapshot) == "table" and not inputs.staleReason
      and (snapshotChangedCount or 0) > 0 then
      local updatedSnapshot = ToDo.RouteSourceCache.CopyFields(snapshot)
      updatedSnapshot.tasks = updatedSnapshotTasks
      local saved, saveError = inputs.Set(updatedSnapshot, true)
      if saved then
        taskListUpdatedCount = taskListUpdatedCount + snapshotChangedCount
      else
        RouteBuildLog(event, "Could not update learned skills in the planner snapshot: "
          .. tostring(saveError))
      end
    end
    if next(knownSpells) and type(ToDo._taskListSteps) == "table" then
      local retained = {}
      local removed = false
      for _, step in ipairs(ToDo._taskListSteps) do
        local spellID = type(step) == "table" and step.kind == "classSkill"
          and tonumber(step.spellID)
        if spellID and knownSpells[spellID] == true then
          removed = true
        else
          retained[#retained + 1] = step
        end
      end
      if removed then
        local orderingJob = ToDo._taskListOrderingJob
        if type(orderingJob) == "table" then
          orderingJob.cancelRequested = true
          orderingJob.completed = true
          ToDo._taskListOrderingJob = nil
        end
        if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
          ToDo.StopNearestTaskListEstimateRefresh()
        end
        ToDo._taskListSteps = retained
        local playerOK, origin = pcall(ToDo.WorldContext.Player)
        ToDo._taskListEdges = ToDo.RouteOrdering.BuildTaskListEdges(
          retained, playerOK and origin or nil, ToDo._taskListTravelTime,
          ToDo.RouteSettings.NormalizeTaskListOrdering(db and db.taskListOrdering))
        activeStepIndex = nil
        for stepIndex, step in ipairs(retained) do
          if step.objectiveSatisfied ~= true then
            activeStepIndex = stepIndex
            break
          end
        end
        ToDo.TaskListQuestProgressIndices({})
      end
    end
  end
  if routeUpdatedCount == 0 and taskListUpdatedCount == 0 then
    return false
  end

  if routeUpdatedCount > 0 then
    local oldActiveStep = routeSteps[activeStepIndex]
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
    ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
      routeSteps, routeTravelTime, db and db.hearthstoneDestination)
  end

  if routeUpdatedCount > 0 then
    RouteBuildLog(event, string.format(
      "Updated %d planned class-skill task(s) in place; %d completed. Route order unchanged.",
      routeUpdatedCount, newlySatisfied))
  elseif taskListUpdatedCount > 0 then
    RouteBuildLog(event, "Updated learned class-skill progress in the current task list.")
  end
  if routeUpdatedCount > 0 then
    if activeStepIndex then
      local routed, message = ToDo.Navigation.NavigateToTrackedTask()
      if not routed then
        RouteBuildLog(event, "Could not update navigation after class-skill progress: "
          .. tostring(message))
      end
    elseif newlySatisfied > 0 then
      ClearToDoRouteDisplays()
    end
  end
  SetStatus(taskListMode and routeUpdatedCount == 0
    and "Task-list skill progress updated from player state."
    or "Class-skill objectives updated from player state.")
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
  local navigationSteps = ToDo.Navigation.Steps()
  if #navigationSteps == 0 then
    ToDo.LogDiagnostic("Route navigation", string.format(
      "Saved %s preference as %s; no task is loaded, so navigation displays were not changed.",
      displayName, preference))
    SetStatus(ToDo._taskListMode
      and "Route display preference saved. Load tasks to apply it."
      or "Route display preference saved. Build a route to apply it.")
    RenderOpenWindows()
    return
  end
  local routeIndex = ToDo.Navigation.FindStepIndex(
    ToDo.Navigation.manualRouteKey, navigationSteps)
    or ToDo.Navigation.AutomaticStepIndex(navigationSteps) or 1
  ToDo.LogDiagnostic("Route navigation", string.format(
    "Saved %s preference as %s; reapplying navigation displays to step %d%s.",
    displayName, preference, routeIndex,
    ToDo.Navigation.manualRouteKey and "" or " (automatic top-task tracking)"))
  local routed, message = ToDo.Navigation.NavigateToTrackedTask()
  if not routed then
    ToDo.LogDiagnostic("Route navigation",
      "Could not reapply navigation displays: " .. tostring(message))
  end
  SetStatus("Route display updated. " .. tostring(message))
  RenderOpenWindows()
end

local BuildRoute

local function RouteItemKey(stop, includeCandidatePoints)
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
  }
  local pointKeys = {}
  local candidatePoints = includeCandidatePoints and stop.points or {}
  local routeCandidates = includeCandidatePoints and stop.routeCandidates or {}
  for _, point in ipairs(candidatePoints) do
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
  for _, point in ipairs(routeCandidates) do
    if type(point) == "table" then
      pointKeys[#pointKeys + 1] = "route:" .. table.concat({
        tostring(point.c or ""), tostring(point.x or ""), tostring(point.y or ""),
        tostring(point.n or ""), tostring(point.questID or ""), tostring(point.id or ""),
      }, ":")
    else
      pointKeys[#pointKeys + 1] = "route:" .. tostring(point)
    end
  end
  for _, point in ipairs(includeCandidatePoints
      and stop.questStartPoints or {}) do
    if type(point) == "table" then
      pointKeys[#pointKeys + 1] = "start:" .. table.concat({
        tostring(point.c or ""), tostring(point.x or ""), tostring(point.y or ""),
      }, ":")
    end
  end
  table.sort(pointKeys)
  fields[#fields + 1] = table.concat(pointKeys, ",")
  return table.concat(fields, "\31")
end

function ToDo.RouteEventTraceState.RouteItemKey(stop)
  return RouteItemKey(stop, true)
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

-- Route order and selected locations only; candidate point lists are static
-- per task and would make this per-event comparison scale with spawn data.
function ToDo.RouteEventTraceState.RouteSignature(steps)
  local keys = {}
  for _, step in ipairs(steps or {}) do
    keys[#keys + 1] = RouteItemKey(step, false)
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
ToDo.RouteAnalysis.GetTargetGoalOptions = function()
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  return {
    planTarget = ToDo.PlanTarget.Normalize(db.planTarget),
    constraints = ToDo.RouteConstraints.Normalize(db.constraints),
    searchAlgorithm = ToDo.RouteSettings.NormalizeSearchAlgorithm(db.searchAlgorithm),
    searchOrder = ToDo.RouteSettings.NormalizeSearchOrder(db.searchOrder),
    questPickupLevelGates =
      ToDo.RouteSettings.NormalizeQuestPickupLevelGates(db.questPickupLevelGates),
    questPickupWindowLevels =
      ToDo.RouteSettings.NormalizeQuestPickupWindowLevels(
        db.questPickupWindowLevels),
    seedWithGreedy = db.seedWithGreedy == true,
    readyQuestDelayPenaltyWeight =
      ToDo.RouteSettings.NormalizeReadyQuestDelayPenaltyWeight(
        db.readyQuestDelayPenaltyWeight),
    minimumImprovementSeconds =
      ToDo.RouteSettings.NormalizeMinimumImprovementSeconds(
        db.minimumImprovementSeconds),
    goalSearchMinutes =
      ToDo.RouteSettings.NormalizeGoalSearchMinutes(db.goalSearchMinutes),
    mobDifficulty = ToDo.RouteSettings.NormalizeMobDifficulty(db.mobDifficulty),
    autoOptimize = db.autoOptimize == true,
    routeQuestItemSources = ToDo.RouteSettings.NormalizeQuestObjectiveSources(
      db.routeQuestItemSources),
  }
end
ToDo.RouteAnalysis.GetTaskListOrderingTimingSettings = function()
  return ToDo.RouteAnalysis.GetIncrementalWorkTimingSettings()
end
ToDo.RouteAnalysis.GetIncrementalWorkTimingSettings = function()
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  return {
    workBudgetMS = ToDo.RouteSettings.NormalizeIncrementalWorkBudgetMS(
      db.taskListOrderingWorkBudgetMS),
    timerDelayMS = ToDo.RouteSettings.NormalizeIncrementalWorkTimerDelayMS(
      db.taskListOrderingTimerDelayMS),
  }
end
local function setTaskListOrderingTimingSetting(field, value, minimum, maximum, label)
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  value = tonumber(value)
  if not value or value ~= value or value == math.huge or value == -math.huge
    or value ~= math.floor(value) or value < minimum or value > maximum then
    return nil, label .. " must be a whole number from "
      .. tostring(minimum) .. " to " .. tostring(maximum) .. " ms."
  end
  local changed = db[field] ~= value
  db[field] = value
  if changed then ToDo.RouteAnalysis.RescheduleIncrementalWork() end
  return true, value
end
ToDo.RouteAnalysis.RescheduleIncrementalWork = function()
  local orderingJob = ToDo._taskListOrderingJob
  if type(orderingJob) == "table" and type(orderingJob.reschedule) == "function" then
    orderingJob.reschedule()
  end
  local snapshotJob = activePlannerInputSnapshotJob
  if type(snapshotJob) == "table" and type(snapshotJob.reschedule) == "function" then
    snapshotJob.reschedule()
  end
  local frame = windows.frame
  if frame and type(frame.routeBuildReschedule) == "function" then
    frame.routeBuildReschedule()
  end
end
ToDo.RouteAnalysis.SetIncrementalWorkBudgetMS = function(value)
  return setTaskListOrderingTimingSetting(
    "taskListOrderingWorkBudgetMS",
    value,
    ToDo.RouteSettings.MIN_TASK_LIST_ORDERING_WORK_BUDGET_MS,
    ToDo.RouteSettings.MAX_TASK_LIST_ORDERING_WORK_BUDGET_MS,
    "The incremental work budget")
end
ToDo.RouteAnalysis.SetIncrementalWorkTimerDelayMS = function(value)
  return setTaskListOrderingTimingSetting(
    "taskListOrderingTimerDelayMS",
    value,
    ToDo.RouteSettings.MIN_TASK_LIST_ORDERING_TIMER_DELAY_MS,
    ToDo.RouteSettings.MAX_TASK_LIST_ORDERING_TIMER_DELAY_MS,
    "The incremental work timer delay")
end
ToDo.RouteAnalysis.SetTaskListOrderingWorkBudgetMS =
  ToDo.RouteAnalysis.SetIncrementalWorkBudgetMS
ToDo.RouteAnalysis.SetTaskListOrderingTimerDelayMS =
  ToDo.RouteAnalysis.SetIncrementalWorkTimerDelayMS
ToDo.RouteAnalysis.SetPlannerOption = function(field, value, normalize)
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  db[field] = normalize(value)
  return true
end
ToDo.RouteAnalysis.SetRouteQuestItemSources = function(value)
  return ToDo.RouteAnalysis.SetPlannerOption("routeQuestItemSources", value,
    ToDo.RouteSettings.NormalizeQuestObjectiveSources)
end
ToDo.RouteAnalysis.SetSearchAlgorithm = function(value)
  return ToDo.RouteAnalysis.SetPlannerOption("searchAlgorithm", value,
    ToDo.RouteSettings.NormalizeSearchAlgorithm)
end
ToDo.RouteAnalysis.SetSearchOrder = function(value)
  return ToDo.RouteAnalysis.SetPlannerOption("searchOrder", value,
    ToDo.RouteSettings.NormalizeSearchOrder)
end
ToDo.RouteAnalysis.SetQuestPickupLevelGates = function(value)
  if type(value) ~= "boolean" then
    return nil, "Quest-pickup level gates must be a boolean."
  end
  return ToDo.RouteAnalysis.SetPlannerOption("questPickupLevelGates", value,
    ToDo.RouteSettings.NormalizeQuestPickupLevelGates)
end
ToDo.RouteAnalysis.SetQuestPickupWindowLevels = function(value)
  value = tonumber(value)
  if not value or value ~= value or value == math.huge or value == -math.huge
    or value ~= math.floor(value) or value < 1 or value > 10 then
    return nil, "The quest-pickup window must be a whole number from 1 to 10."
  end
  return ToDo.RouteAnalysis.SetPlannerOption(
    "questPickupWindowLevels", value,
    ToDo.RouteSettings.NormalizeQuestPickupWindowLevels)
end
ToDo.RouteAnalysis.SetSeedWithGreedy = function(value)
  if type(value) ~= "boolean" then
    return nil, "Greedy seeding must be a boolean."
  end
  return ToDo.RouteAnalysis.SetPlannerOption("seedWithGreedy", value,
    function(setting) return setting == true end)
end
ToDo.RouteAnalysis.SetReadyQuestDelayPenalty = function(value)
  return ToDo.RouteAnalysis.SetPlannerOption("readyQuestDelayPenaltyWeight", value,
    ToDo.RouteSettings.NormalizeReadyQuestDelayPenaltyWeight)
end
ToDo.RouteAnalysis.SetMinimumImprovement = function(value)
  return ToDo.RouteAnalysis.SetPlannerOption("minimumImprovementSeconds", value,
    ToDo.RouteSettings.NormalizeMinimumImprovementSeconds)
end
ToDo.RouteAnalysis.SetGoalSearchMinutes = function(value)
  return ToDo.RouteAnalysis.SetPlannerOption("goalSearchMinutes", value,
    ToDo.RouteSettings.NormalizeGoalSearchMinutes)
end
ToDo.RouteAnalysis.SetPlannerDefaults = function()
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  ToDo.RouteSettings.ApplyBestPlannerSettings(db)
  db.autoOptimize = true
  for _, mode in ipairs(ToDo.RouteSettings.MobDifficultyModes) do
    if mode.id == db.mobDifficulty then
      return ToDo.QuestXPProjection.SetDifficultyScaling(
        mode.doublingInterval, mode.minimumMultiplier)
    end
  end
  return true
end
ToDo.RouteAnalysis.SetMobDifficulty = function(value)
  local ok, errorMessage = ToDo.RouteAnalysis.SetPlannerOption("mobDifficulty", value,
    ToDo.RouteSettings.NormalizeMobDifficulty)
  if not ok then return nil, errorMessage end
  for _, mode in ipairs(ToDo.RouteSettings.MobDifficultyModes) do
    if mode.id == db.mobDifficulty then
      return ToDo.QuestXPProjection.SetDifficultyScaling(
        mode.doublingInterval, mode.minimumMultiplier)
    end
  end
  return true
end
ToDo.RouteAnalysis.CycleSearchAlgorithm = function()
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  local modes = ToDo.RouteSettings.SearchAlgorithmModes
  local current = ToDo.RouteSettings.NormalizeSearchAlgorithm(db.searchAlgorithm)
  for index, mode in ipairs(modes) do
    if mode.id == current then
      db.searchAlgorithm = modes[index % #modes + 1].id
      return true
    end
  end
  db.searchAlgorithm = modes[1].id
  return true
end
ToDo.RouteAnalysis.CycleMobDifficulty = function()
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  local modes = ToDo.RouteSettings.MobDifficultyModes
  local current = ToDo.RouteSettings.NormalizeMobDifficulty(db.mobDifficulty)
  for index, mode in ipairs(modes) do
    if mode.id == current then
      db.mobDifficulty = modes[index % #modes + 1].id
      local selected = modes[index % #modes + 1]
      if type(ToDo.QuestXPProjection.SetDifficultyScaling) == "function" then
        ToDo.QuestXPProjection.SetDifficultyScaling(
          selected.doublingInterval, selected.minimumMultiplier)
      end
      return true
    end
  end
  db.mobDifficulty = modes[1].id
  return true
end
ToDo.RouteAnalysis.CycleMinimumImprovement = function()
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  local modes = ToDo.RouteSettings.ImprovementModes
  local current = ToDo.RouteSettings.NormalizeMinimumImprovementSeconds(
    db.minimumImprovementSeconds)
  for index, mode in ipairs(modes) do
    if mode.seconds == current then
      db.minimumImprovementSeconds = modes[index % #modes + 1].seconds
      return true
    end
  end
  db.minimumImprovementSeconds = modes[1].seconds
  return true
end
ToDo.RouteAnalysis.SetAutoOptimize = function(enabled)
  if type(enabled) ~= "boolean" then return nil, "Auto optimize must be a boolean." end
  if not enabled then return nil, "Route searches always optimize until stopped." end
  return false
end
ToDo.RouteAnalysis.SetPlanTarget = function(mode, level)
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  local current = ToDo.PlanTarget.Normalize(db.planTarget)
  local updated, reason = ToDo.PlanTarget.SetMode(current, mode)
  if not updated then return nil, reason end
  if mode == ToDo.PlanTarget.REACH_LEVEL and level ~= nil then
    updated, reason = ToDo.PlanTarget.SetLevel(updated, level)
    if not updated then return nil, reason end
  end
  if current.mode == updated.mode and current.level == updated.level then
    return false
  end
  db.planTarget = updated
  return true
end
ToDo.RouteAnalysis.SetPlanningHorizonLevels = function(value)
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  local current = ToDo.RouteConstraints.Normalize(db.constraints)
  local updated, reason =
    ToDo.RouteConstraints.SetPlanningHorizonLevels(current, value)
  if not updated then return nil, reason end
  if current.planningHorizonLevels == updated.planningHorizonLevels then
    return false
  end
  db.constraints = updated
  return true
end
ToDo.RouteAnalysis.SetMinimumQuestXPPercent = function(value)
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  local current = ToDo.RouteConstraints.Normalize(db.constraints)
  local updated, reason =
    ToDo.RouteConstraints.SetMinimumQuestXPPercent(current, value)
  if not updated then return nil, reason end
  if current.minimumQuestXPPercent == updated.minimumQuestXPPercent then
    return false
  end
  db.constraints = updated
  return true
end
ToDo.RouteAnalysis.SetApplyQuestFiltersToQuestLog = function(value)
  if type(db) ~= "table" then
    return nil, "Planner settings are not initialized."
  end
  local current = ToDo.RouteConstraints.Normalize(db.constraints)
  local updated, reason =
    ToDo.RouteConstraints.SetApplyQuestFiltersToQuestLog(current, value)
  if not updated then return nil, reason end
  if current.applyQuestFiltersToQuestLog == updated.applyQuestFiltersToQuestLog then
    return false
  end
  db.constraints = updated
  return true
end
ToDo.RouteAnalysis.SetSearchEventCallback = function(callback)
  if callback ~= nil and type(callback) ~= "function" then
    return false, "Search event callback must be a function or nil."
  end
  searchEventCallback = callback
  return true
end
ToDo.RouteAnalysis.SetSearchFinishCallback = function(callback)
  if callback ~= nil and type(callback) ~= "function" then
    return false, "Search finish callback must be a function or nil."
  end
  ToDo.RouteAnalysis.searchFinishCallback = callback
  return true
end
ToDo.RouteAnalysis.LocationEntityTypeLabels = {
  enemy = "Enemy",
  flightmaster = "Flight master",
  item = "Item",
  npc = "NPC",
  object = "Object",
}
ToDo.RouteAnalysis.DescribeTaskLocation = function(task, point)
  if type(task) ~= "table" then return nil end
  point = type(point) == "table" and point or task.point
  if not HasWorldPoint(point) then return nil end

  if task.dungeonRegionKey then
    return "Dungeon entrance · " .. StepLocation({ point = point })
  end

  local entityType = point.locationEntityType or task.locationEntityType
  if type(entityType) ~= "string" or entityType == "" then
    if task.objectiveTaskType == "kill" then
      entityType = "enemy"
    elseif task.objectiveTaskType == "collect" then
      entityType = "item"
    elseif task.kind == "flightPath" then
      entityType = "flightmaster"
    end
  end
  local labels = ToDo.RouteAnalysis.LocationEntityTypeLabels
  local label = labels[type(entityType) == "string" and entityType:lower() or ""]
    or "Unknown entity"
  local location = label .. " · " .. StepLocation({ point = point })
  local source = type(point.locationSource) == "string"
    and point.locationSource ~= "" and point.locationSource
  return source and (location .. " [" .. source .. "]") or location
end
ToDo.RouteAnalysis.TaskZoneName = function(point)
  return ToDo.RouteOrdering.PointZoneName(point)
end
ToDo.RouteAnalysis.DescribePlannerTaskLocations = function(task)
  if type(task) ~= "table" then return nil, false end
  local locations, seen = {}, {}
  local function addCandidates(candidates)
    for _, point in ipairs(type(candidates) == "table" and candidates or {}) do
      if HasWorldPoint(point) then
        local label = ToDo.RouteAnalysis.DescribeTaskLocation(task, point)
        if type(label) == "string" and label ~= "" and not seen[label] then
          seen[label] = true
          locations[#locations + 1] = label
        end
      end
    end
  end
  addCandidates(task.routeCandidates)
  if #locations == 0 then addCandidates(task.points) end
  if #locations == 0 and HasWorldPoint(task.point) then
    addCandidates({ task.point })
  end
  return #locations > 0 and table.concat(locations, "; ") or nil, #locations > 0
end

ToDo.RouteAnalysis.PreflightQuestIsRelevant = function(questID, options)
  if options.goalSearchEnabled == false then return false end
  if options.allTasksTarget == true then return true end
  local relevantQuestIDs = options.relevantQuestIDs
  questID = tonumber(questID)
  if not questID or type(relevantQuestIDs) ~= "table" then return true end
  return relevantQuestIDs[questID] == true
    or relevantQuestIDs[tostring(questID)] == true
end

ToDo.RouteAnalysis.BuildMappingPreflight = function(stops, groups, options)
  options = type(options) == "table" and options or {}
  local unmappedTaskCount = CountUnmappedRows(groups)
  local unmappedBySource, sources = {}, {}
  local blockers = {}
  for _, group in ipairs(groups or {}) do
    local count = CountUnmappedRows({ group })
    if count > 0 then
      unmappedBySource[group.title] = count
      sources[#sources + 1] = string.format("%s: %d", group.title, count)
    end
    for _, item in ipairs(group.items or {}) do
      local task = item.task
      if type(task) == "table" and task.unknownSourceFallback ~= true
        and task.routeFallbackAvailable ~= true
        and ToDo.RouteAnalysis.PreflightQuestIsRelevant(
          task.plannedForAvailableQuestID or task.questID, options) then
        blockers[#blockers + 1] = string.format("%s: %s%s",
          group.title or "Unmapped task",
          item.title or task.questTitle or task.objectiveText or task.routeKey
            or task.kind or "Task",
          item.reason and (": " .. item.reason) or "")
      end
    end
  end
  local unplannableQuestCount = 0
  for _, quest in ipairs(options.unplannableQuests or {}) do
    if type(quest) == "table"
      and ToDo.RouteAnalysis.PreflightQuestIsRelevant(quest.questID, options) then
      unplannableQuestCount = unplannableQuestCount + 1
      blockers[#blockers + 1] = string.format("%s (#%s): required task %s is unavailable",
        quest.questTitle or "Quest", tostring(quest.questID or "?"),
        tostring(quest.blockedKey or "unknown"))
    end
  end

  local summary = {
    status = #blockers > 0 and "blocked"
      or unmappedTaskCount == 0 and "ready" or "unresolved",
    mappedTaskCount = #(stops or {}),
    unmappedTaskCount = unmappedTaskCount,
    unmappedBySource = unmappedBySource,
    blockingCount = #blockers,
    blockingTasks = blockers,
    unplannableQuestCount = unplannableQuestCount,
  }
  local message
  if #blockers > 0 then
    local details = {}
    for index = 1, math.min(#blockers, 5) do
      details[#details + 1] = blockers[index]
    end
    if #blockers > #details then
      details[#details + 1] = string.format("and %d more", #blockers - #details)
    end
    message = string.format(
      "Route preflight blocked: %d required task(s) have unresolved inputs. "
        .. "Search will not start. %s",
      #blockers, table.concat(details, "; "))
  elseif unmappedTaskCount == 0 then
    message = string.format(
      "Mapping preflight complete: %d route task(s) mapped. Starting route ordering.",
      summary.mappedTaskCount)
  else
    message = string.format(
      "Mapping preflight: %d route task(s) mapped; %d task(s) unresolved (%s). "
        .. "Starting route ordering; see Unmapped Tasks for details.",
      summary.mappedTaskCount, unmappedTaskCount, table.concat(sources, ", "))
  end
  return summary, message
end

ToDo.RouteAnalysis.PrepareUnmappedQuestRouteFallbacks = function(stops, unmappedRows)
  local function copyFields(source)
    local result = {}
    for key, value in pairs(type(source) == "table" and source or {}) do
      result[key] = value
    end
    return result
  end
  local function copyPoints(points)
    local result = {}
    for _, point in ipairs(type(points) == "table" and points or {}) do
      if HasWorldPoint(point) then result[#result + 1] = copyFields(point) end
    end
    return result
  end
  local function taskPoints(task)
    local points = copyPoints(task.points)
    if #points == 0 then points = copyPoints(task.routeCandidates) end
    if #points == 0 and HasWorldPoint(task.point) then
      points[1] = copyFields(task.point)
    end
    return points
  end
  local function usableDungeonRegion(region)
    if type(region) ~= "table" then return nil end
    if HasWorldPoint(region.point) then return region end
    for _, point in ipairs(region.entrancePoints or region.points or {}) do
      if HasWorldPoint(point) then return region end
    end
  end
  local function appendDetail(task, detail)
    task.details = copyFields(task.details)
    if type(task.details) ~= "table" then task.details = {} end
    task.details[#task.details + 1] = detail
  end
  local function appendReason(row, detail)
    local reason = type(row.reason) == "string" and row.reason or ""
    if not reason:find(detail, 1, true) then
      row.reason = reason ~= "" and (reason .. " " .. detail) or detail
    end
  end
  local routeKeys, handInsByQuest, objectiveRowsByQuest = {}, {}, {}
  local fallbackKeysByQuest, questOrder = {}, {}
  local function rememberHandIn(task)
    local questID = type(task) == "table" and task.kind == "turnin"
      and tonumber(task.questID)
    if not questID then return end
    local points = taskPoints(task)
    local region = usableDungeonRegion(task.dungeonRegion)
    if #points == 0 and not region then return end
    local existing = handInsByQuest[questID]
    if not existing then
      handInsByQuest[questID] = { points = points, region = region }
    elseif not existing.region and region then
      existing.region = region
      existing.points = points
    elseif #existing.points == 0 and #points > 0 then
      existing.points = points
    end
  end
  for _, stop in ipairs(stops or {}) do
    if type(stop.routeKey) == "string" then routeKeys[stop.routeKey] = stop end
    rememberHandIn(stop)
    if stop.kind == "objective" and stop.routeOnlyFallback == true then
      local questID = tonumber(stop.questID)
      if questID then
        fallbackKeysByQuest[questID] = fallbackKeysByQuest[questID] or {}
        fallbackKeysByQuest[questID][#fallbackKeysByQuest[questID] + 1] = stop.routeKey
      end
    end
  end
  for _, row in ipairs(unmappedRows or {}) do
    local task = type(row) == "table" and row.task
    if type(task) == "table" then
      rememberHandIn(task)
      local questID = task.kind == "objective" and tonumber(task.questID)
      if questID then
        if not objectiveRowsByQuest[questID] then
          objectiveRowsByQuest[questID] = {}
          questOrder[#questOrder + 1] = questID
        end
        objectiveRowsByQuest[questID][#objectiveRowsByQuest[questID] + 1] = row
      end
    end
  end
  local function addFallbackKey(questID, routeKey)
    if type(routeKey) ~= "string" then return end
    local keys = fallbackKeysByQuest[questID]
    if not keys then
      keys = {}
      fallbackKeysByQuest[questID] = keys
    end
    for _, key in ipairs(keys) do
      if key == routeKey then return end
    end
    keys[#keys + 1] = routeKey
  end
  local function hasRouteFallback(task)
    return type(task.routeFallbackRouteKey) == "string"
      and routeKeys[task.routeFallbackRouteKey] ~= nil
  end
  local added = 0
  for rowIndex, row in ipairs(unmappedRows or {}) do
    local task = type(row) == "table" and row.task
    local questID = type(task) == "table" and task.kind == "objective"
      and tonumber(task.questID)
    if questID then
      local routeKey = task.routeFallbackRouteKey
      if task.routeFallbackAvailable == true and hasRouteFallback(task) then
        addFallbackKey(questID, routeKey)
      else
        local region = usableDungeonRegion(task.dungeonRegion)
        local handIn = handInsByQuest[questID]
        local points, source
        if region then
          source = "dungeonEntrance"
        elseif handIn and handIn.region then
          region = handIn.region
          source = "dungeonEntrance"
        elseif handIn and #handIn.points > 0 then
          points = handIn.points
          source = "questHandIn"
        end
        if source then
          routeKey = routeKey or string.format(
            "quest-route-fallback:objective:%d:%s:%d",
            questID, tostring(task.questObjectiveIndex or "unknown"), rowIndex)
          if not routeKeys[routeKey] then
            local fallback = copyFields(task)
            fallback.routeKey = routeKey
            fallback.routeOnlyFallback = true
            fallback.routeFallbackSource = source
            fallback.noLocation = nil
            if region then
              fallback.dungeonRegion = region
              fallback.requiredDungeonKey = region.dungeonKey or region.regionKey
              fallback.requiredZoneName = region.dungeonName
              fallback.points, fallback.routeCandidates, fallback.point = {}, {}, nil
            else
              fallback.dungeonRegion = nil
              fallback.dungeonRegionKey = nil
              fallback.dungeonName = nil
              fallback.requiredDungeonKey = nil
              fallback.requiredZoneName = nil
              fallback.points = copyPoints(points)
              fallback.routeCandidates = copyPoints(points)
              fallback.point = #fallback.points == 1 and fallback.points[1] or nil
            end
            appendDetail(fallback, source == "dungeonEntrance"
              and "Route-only approximation: using the known dungeon entrance; the objective's interior location remains unresolved."
              or "Route-only assumption: using the quest hand-in location for this objective until QuestieDB provides a source location.")
            stops[#stops + 1] = fallback
            routeKeys[routeKey] = fallback
            added = added + 1
          end
          task.routeFallbackAvailable = true
          task.routeFallbackRouteKey = routeKey
          task.routeFallbackSource = source
          appendReason(row, source == "dungeonEntrance"
            and "Route generation uses the known dungeon entrance as an approximate fallback; the objective remains unresolved."
            or "Route generation assumes this objective is at the quest hand-in location; the objective remains unresolved.")
          addFallbackKey(questID, routeKey)
        end
      end
    end
  end

  local function allObjectivesHaveFallback(questID)
    local rows = objectiveRowsByQuest[questID]
    if type(rows) ~= "table" or #rows == 0 then return false end
    for _, row in ipairs(rows) do
      local task = row.task
      if type(task) ~= "table" or task.routeFallbackAvailable ~= true
        or not hasRouteFallback(task) then
        return false
      end
    end
    return true
  end
  local function addRequiredKeys(task, keys)
    local required, seen = {}, {}
    for _, key in ipairs(task.requiredStopKeys or {}) do
      if type(key) == "string" and not seen[key] then
        required[#required + 1] = key
        seen[key] = true
      end
    end
    for _, key in ipairs(keys or {}) do
      if type(key) == "string" and not seen[key] then
        required[#required + 1] = key
        seen[key] = true
      end
    end
    task.requiredStopKeys = #required > 0 and required or nil
  end
  for _, questID in ipairs(questOrder) do
    local keys = fallbackKeysByQuest[questID] or {}
    if #keys > 0 and allObjectivesHaveFallback(questID) then
      for _, stop in ipairs(stops) do
        if stop.kind == "turnin" and tonumber(stop.questID) == questID then
          addRequiredKeys(stop, keys)
        end
      end
      for _, row in ipairs(unmappedRows or {}) do
        local task = type(row) == "table" and row.task
        if type(task) == "table" and task.kind == "turnin"
          and tonumber(task.questID) == questID then
          local routeKey = task.routeKey
          if type(routeKey) == "string" and routeKeys[routeKey] then
            addRequiredKeys(routeKeys[routeKey], keys)
            task.routeFallbackAvailable = true
            task.routeFallbackRouteKey = routeKey
          else
            local points = taskPoints(task)
            local region = usableDungeonRegion(task.dungeonRegion)
            if #points > 0 or region then
              routeKey = routeKey or ("quest-route-fallback:turnin:" .. tostring(questID))
              if not routeKeys[routeKey] then
                local fallback = copyFields(task)
                fallback.routeKey = routeKey
                fallback.routeOnlyFallback = true
                fallback.routeFallbackSource = region and "dungeonEntrance" or "knownHandIn"
                fallback.noLocation = nil
                fallback.points = points
                fallback.routeCandidates = copyPoints(points)
                fallback.point = #points == 1 and points[1] or nil
                addRequiredKeys(fallback, keys)
                appendDetail(fallback,
                  "Route-only inclusion: this known hand-in follows the explicitly approximate objective locations.")
                stops[#stops + 1] = fallback
                routeKeys[routeKey] = fallback
                added = added + 1
              else
                addRequiredKeys(routeKeys[routeKey], keys)
              end
              task.routeFallbackAvailable = true
              task.routeFallbackRouteKey = routeKey
              appendReason(row,
                "Route generation includes the known hand-in after the route-only objective fallback; the hand-in remains unresolved in the task list.")
            end
          end
        end
      end
    end
  end
  return added
end

function ToDo.RouteAnalysis.InitializeSavedVariables(settings)
  if settings ~= nil then
    if type(settings) ~= "table" then
      return nil, "Route settings must be a table."
    end
    FlowUpPlannerDB = settings
  end
  FlowUpPlannerDB = type(FlowUpPlannerDB) == "table" and FlowUpPlannerDB or {}
  db = FlowUpPlannerDB
  local _, warning = ToDo.RouteSettings.NormalizeInPlace(db)
  local difficulty
  for _, mode in ipairs(ToDo.RouteSettings.MobDifficultyModes) do
    if mode.id == db.mobDifficulty then difficulty = mode end
  end
  if difficulty and type(ToDo.QuestXPProjection.SetDifficultyScaling) == "function" then
    ToDo.QuestXPProjection.SetDifficultyScaling(
      difficulty.doublingInterval, difficulty.minimumMultiplier)
  end
  if warning and type(ToDo.LogDiagnostic) == "function" then
    ToDo.LogDiagnostic("Plan target", warning)
  end
  return db
end

ToDo.RouteAnalysis.GetSettings = function() return db end

local function CaptureCharacterSnapshot()
  local projection = ToDo.QuestXPProjection
  return ToDo.CharacterSnapshot.Capture(ToDo.Ports.Get("wow"), {
    worldPosition = ToDo.WorldContext and ToDo.WorldContext.Player,
    questLog = ToDo.RouteEventPolicy.ReadQuestLogSnapshot,
    flightNodes = function() return FlightPathProfile().nodes end,
    observedTurnIns = ObservedTurnIns,
    xpState = projection and projection.FromClient,
    bank = function()
      local snapshot = BankSnapshot()
      return snapshot and snapshot.items
    end,
    recipes = function()
      local professions = {}
      local readStates = ToDo.QuestieSources and ToDo.QuestieSources.CurrentProfessionStates
      local ok, states = pcall(readStates or function() return {} end)
      for key, state in pairs(ok and type(states) == "table" and states or {}) do
        professions[state.skillLine or key] = {
          name = state.name, skill = state.skill, maxSkill = state.maxSkill,
          skillLine = state.skillLine,
        }
      end
      local saved = type(db) == "table" and type(db.characterRecipes) == "table"
        and db.characterRecipes[CharacterKey()]
      return {
        knownRecipes = ToDo.RouteSourceCache.Clone(type(saved) == "table" and saved.known or {}),
        professions = professions,
      }
    end,
  })
end

function ToDo.RouteActionIntegration.ReconcilePlannerQuestState(snapshot, event, questID)
  local context = type(snapshot) == "table" and snapshot.planningContext
  local previous = type(context) == "table" and context.goalState
  if type(previous) ~= "table" or previous.simulationReady ~= true then
    return nil, "the prepared character state is unavailable."
  end
  local game = ToDo.Ports.Get("wow")
  local questLog = type(game) == "table" and game.C_QuestLog
  if type(questLog) ~= "table"
    or type(questLog.GetAllCompletedQuestIDs) ~= "function" then
    return nil, "completed quest state is unavailable."
  end
  local character, captureError = CaptureCharacterSnapshot()
  if type(character) ~= "table" then
    return nil, "could not capture the character: " .. tostring(captureError)
  end
  local active = character.quests and character.quests[questID]
  if event == "QUEST_ACCEPTED" and not active
    or (event == "QUEST_TURNED_IN" or event == "QUEST_REMOVED") and active then
    return nil, "the quest log has not confirmed quest #" .. tostring(questID) .. "."
  end
  if event == "QUEST_TURNED_IN"
    and character.completedQuests[questID] ~= true then
    return nil, "the completed-quest state has not confirmed quest #"
      .. tostring(questID) .. "."
  end
  if event == "QUEST_REMOVED" and character.completedQuests[questID] == true then
    return nil, "quest #" .. tostring(questID) .. " was completed, not abandoned."
  end
  if tonumber(character.level) ~= tonumber(previous.level) then
    return nil, "the player level changed and the planning window must be refreshed."
  end
  if type(context.initialXPState) == "table" and type(character.xpState) ~= "table" then
    return nil, "current XP is unavailable."
  end
  local state = ToDo.RouteSourceCache.CopyFields(previous)
  state.activeQuests = ToDo.RouteSourceCache.CopyFields(character.quests)
  state.completedQuests = ToDo.RouteSourceCache.CopyFields(character.completedQuests)
  state.questObjectives =
    ToDo.PlayerStateProvider.NormalizeQuestObjectives(character.questObjectives)
  state.questReadyToTurnIn =
    ToDo.RouteSourceCache.CopyFields(character.questReadyToTurnIn)
  state.bagItems = ToDo.RouteSourceCache.CopyFields(character.bags)
  state.xpState = ToDo.RouteSourceCache.CopyFields(character.xpState)
  local projection = context.availableQuestProjection
  local availability
  local provider
  local routeConflict
  if type(projection) == "table" and projection.provider then
    local availabilityModule = ToDo.QuestAvailability
    if type(availabilityModule) ~= "table"
      or type(availabilityModule.FromPorts) ~= "function" then
      return nil, "quest availability cannot be evaluated."
    end
    local providerOK
    providerOK, provider = pcall(availabilityModule.FromPorts)
    if not providerOK or type(provider) ~= "table"
      or type(provider.EvaluateQuestIDs) ~= "function" then
      return nil, "quest availability provider could not be initialized: "
        .. tostring(provider)
    end
    local oldAvailability = projection.availability
    if type(oldAvailability) ~= "table" or type(oldAvailability.available) ~= "table" then
      return nil, "the previous quest availability snapshot is unavailable."
    end
    local affected, seen = { questID }, { [questID] = true }
    local discovery = context.discovery
    if type(discovery) == "table" and type(discovery.affectedQuestIDs) == "function" then
      local affectedOK, ids = pcall(discovery.affectedQuestIDs, questID)
      if not affectedOK then return nil, "quest dependencies could not be checked: " .. tostring(ids) end
      for _, id in ipairs(type(ids) == "table" and ids or {}) do
        if not seen[id] then seen[id] = true; affected[#affected + 1] = id end
      end
    else
      if type(provider.StateInputIDs) ~= "function" then
        return nil, "quest dependencies cannot be checked."
      end
      for rawID in pairs(oldAvailability.available) do
        local id = tonumber(rawID)
        if id and not seen[id] then
          local inputsOK, inputs = pcall(provider.StateInputIDs, provider, id)
          if not inputsOK or type(inputs) ~= "table" then
            return nil, "quest dependencies could not be checked: " .. tostring(inputs)
          end
          for _, inputID in ipairs(inputs) do
            if tonumber(inputID) == questID then
              seen[id] = true
              affected[#affected + 1] = id
              break
            end
          end
        end
      end
    end
    local options = type(discovery) == "table" and {
      allowRepeatableQuestIDs = discovery.requiredChildQuestIDs,
    } or nil
    local ok, result = pcall(provider.EvaluateQuestIDs, provider, state, affected, options)
    if not ok or type(result) ~= "table" or type(result.available) ~= "table" then
      return nil, "quest availability could not be updated: " .. tostring(result)
    end
    availability = ToDo.RouteSourceCache.CopyFields(oldAvailability)
    availability.available =
      ToDo.RouteSourceCache.CopyFields(oldAvailability.available)
    if type(oldAvailability.excluded) == "table" then
      availability.excluded =
        ToDo.RouteSourceCache.CopyFields(oldAvailability.excluded)
    end
    for _, id in ipairs(affected) do
      if result.available[id] == nil then
        return nil, "quest availability is missing for quest #" .. tostring(id) .. "."
      end
      availability.available[id] = result.available[id]
      if type(availability.excluded) == "table" and type(result.excluded) == "table" then
        availability.excluded[id] = result.excluded[id]
      end
    end
    availability.questIDs = {}
    for rawID, available in pairs(availability.available) do
      local id = tonumber(rawID)
      if available == true and id then availability.questIDs[#availability.questIDs + 1] = id end
    end
    table.sort(availability.questIDs)
    if type(provider.GetQuest) ~= "function" then
      return nil, "quest dependencies cannot be checked."
    end
    for index, step in ipairs(event ~= "QUEST_REMOVED" and routeSteps or {}) do
      if step.kind == "availableQuest" and tonumber(step.questID) then
        local okRecord, record = pcall(provider.GetQuest, provider, tonumber(step.questID))
        if not okRecord or type(record) ~= "table" then
          return nil, "could not check dependencies for route quest #"
            .. tostring(step.questID) .. "."
        end
        local conflict = tonumber(record.nextQuestInChain) == questID
          or event == "QUEST_ACCEPTED" and tonumber(record.disabledByQuest) == questID
          or event == "QUEST_TURNED_IN"
            and (tonumber(record.availableUntilCompleted) == questID
              or tonumber(record.parentQuest) == questID)
        for _, exclusiveID in ipairs(type(record.exclusiveTo) == "table"
            and record.exclusiveTo or {}) do
          if tonumber(exclusiveID) == questID then conflict = true end
        end
        if conflict then
          routeConflict = string.format(
            "Quest #%d conflicts with planned pickup #%s at route stop %d.",
            questID, tostring(step.questID), index)
          break
        end
      end
    end
  elseif type(context.discovery) == "table" then
    return nil, "the quest availability provider is unavailable."
  end

  local nextContext = {}
  for key, value in pairs(context) do nextContext[key] = value end
  nextContext.goalState = state
  nextContext.initialXPState = ToDo.RouteSourceCache.CopyFields(character.xpState)
  nextContext.conditionalTasks = ToDo.RouteActionConfirmation.ApplyBagItemProgress(
    context.conditionalTasks, state.bagItems)
  if type(projection) == "table" then
    local nextProjection = {}
    for key, value in pairs(projection) do nextProjection[key] = value end
    nextProjection.provider = provider
    nextProjection.state = state
    nextProjection.availability = availability
    nextContext.availableQuestProjection = nextProjection
    ToDo.AvailableQuest.projection = nextProjection
  end
  if type(context.discovery) == "table" then
    local oldDiscovery = context.discovery
    local discovery = {}
    for key, value in pairs(oldDiscovery) do discovery[key] = value end
    local factory = oldDiscovery.reconciledFactory or oldDiscovery.createDiscoverStops
    if type(factory) ~= "function" then
      return nil, "the prepared quest-discovery factory is unavailable."
    end
    local events = {}
    for _, prior in ipairs(oldDiscovery.reconciledQuestEvents or {}) do
      if event ~= "QUEST_REMOVED" or prior.questID ~= questID then
        events[#events + 1] = prior
      end
    end
    if event ~= "QUEST_REMOVED" then
      events[#events + 1] = { event = event, questID = questID }
    end
    discovery.reconciledFactory = factory
    discovery.reconciledQuestEvents = events
    discovery.initialAvailability = {
      questIDs = availability.questIDs,
      available = availability.available,
    }
    discovery.conditionalStops = nextContext.conditionalTasks
    discovery.recoveryStops = ToDo.RouteActionConfirmation.ApplyBagItemProgress(
      oldDiscovery.recoveryStops, state.bagItems)
    discovery.createDiscoverStops = function()
      local discover = factory(state, discovery.initialAvailability)
      return function(...)
        local stops, result, reason = discover(...)
        if type(stops) == "table" then
          for _, applied in ipairs(events) do
            local filtered = ToDo.RouteActionConfirmation.ApplyQuestEventToPlannerInputs(
              { tasks = stops }, applied.event, applied.questID)
            stops = filtered.tasks
          end
          stops = ToDo.RouteActionConfirmation.ApplyBagItemProgress(stops, state.bagItems)
        end
        return stops, result, reason
      end
    end
    nextContext.discovery = discovery
  end
  local updated = {}
  for key, value in pairs(snapshot) do updated[key] = value end
  updated.tasks = ToDo.RouteActionConfirmation.ApplyBagItemProgress(snapshot.tasks, state.bagItems)
  updated.optionalTasks = ToDo.RouteActionConfirmation.ApplyBagItemProgress(
    snapshot.optionalTasks, state.bagItems)
  updated.planningContext = nextContext
  updated.goalEvaluation = ToDo.GoalModel.EvaluatePlan(nextContext.goalPlan, state)
  if event == "QUEST_ACCEPTED" then
    local quest = questLogStateTracker.snapshot and questLogStateTracker.snapshot[questID]
    if type(quest) ~= "table" then
      return nil, "the accepted quest's objectives are unavailable."
    end
    local objectives = {}
    for objectiveID, objective in ipairs(quest.objectives or {}) do
      objectives[#objectives + 1] = {
        questID = questID, objectiveID = objectiveID,
        previous = objective, current = objective,
      }
    end
    local finished, finishError =
      ToDo.RouteActionConfirmation.ApplyQuestProgressToPlannerInputs(updated, {
        quests = { [questID] = { current = quest } }, objectives = objectives,
      }, questLogStateTracker.snapshot, routeSteps)
    if not finished then return nil, finishError end
    updated = finished
    local reconciledState = updated.planningContext.goalState
    reconciledState.activeQuests[questID] = state.activeQuests[questID]
    reconciledState.questObjectives =
      ToDo.PlayerStateProvider.NormalizeQuestObjectives(reconciledState.questObjectives)
    updated.goalEvaluation = ToDo.GoalModel.EvaluatePlan(
      nextContext.goalPlan, reconciledState)
    if type(updated.planningContext.availableQuestProjection) == "table" then
      updated.planningContext.availableQuestProjection.state =
        updated.planningContext.goalState
    end
    if type(updated.planningContext.discovery) == "table" then
      updated.planningContext.discovery.conditionalStops =
        updated.planningContext.conditionalTasks
    end
  end
  return updated, nil, routeConflict
end

function ToDo.RouteActionIntegration.RefreshPlannerCharacterInput(kind, notify)
  local service = ToDo.RoutePlannerInputSnapshot
  local current = service.Get()
  local context = type(current) == "table" and current.planningContext
  local oldState = type(context) == "table" and context.goalState
  if type(oldState) ~= "table" or service.staleReason then
    return nil, service.staleReason or "The prepared character state is unavailable."
  end
  local reason, relevant = nil, true
  local itemChanges, bags, changedItems
  local timings = kind == "bags" and {}
  local timingStartedAt = timings and ToDo.RouteEventTraceState.NowMilliseconds()
  if kind == "bags" then
    local stageStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    bags, reason = ToDo.CharacterSnapshot.ReadBagItems(ToDo.Ports.Get("wow"))
    timings.captureMs = ToDo.RouteEventTraceState.NowMilliseconds() - stageStartedAt
    if type(bags) ~= "table" then
      reason = "Could not update bag inventory: " .. tostring(reason)
    else
      stageStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
      changedItems = ToDo.RouteActionIntegration.ChangedItemCounts(oldState.bagItems, bags)
      itemChanges = {}
      for itemID in pairs(changedItems) do
        local oldCount = tonumber(oldState.bagItems[itemID]
          or oldState.bagItems[tostring(itemID)]) or 0
        local newCount = tonumber(bags[itemID] or bags[tostring(itemID)]) or 0
        itemChanges[#itemChanges + 1] = {
          itemID = tonumber(itemID) or itemID,
          delta = newCount - oldCount,
          count = newCount,
        }
      end
      table.sort(itemChanges, function(first, second)
        return tostring(first.itemID) < tostring(second.itemID)
      end)
      timings.deltaMs = ToDo.RouteEventTraceState.NowMilliseconds() - stageStartedAt
      if not next(changedItems) then
        timings.totalMs = ToDo.RouteEventTraceState.NowMilliseconds() - timingStartedAt
        return false, nil, relevant, itemChanges, timings
      end
      stageStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
      relevant = ToDo.RouteActionIntegration.ReferencesChangedItems(changedItems, current)
      timings.referenceMs = ToDo.RouteEventTraceState.NowMilliseconds() - stageStartedAt
    end
    if reason then
      service.MarkStale(reason .. " Reload Target Goals.")
      RouteBuildLog("Character state", reason)
      ToDo.RouteStaleness.UpdateTaskExplorer()
      timings.totalMs = ToDo.RouteEventTraceState.NowMilliseconds() - timingStartedAt
      return nil, reason, relevant, itemChanges, timings
    end
  elseif kind ~= "xp" then
    return false, nil, relevant, nil
  end

  local updated, state
  if kind == "bags" then
    updated = ToDo.RouteSourceCache.CopyFields(current)
    updated.planningContext = ToDo.RouteSourceCache.CopyFields(context)
    updated.planningContext.goalState = ToDo.RouteSourceCache.CopyFields(oldState)
    state = updated.planningContext.goalState
    state.bagItems = bags
  else
    updated = ToDo.RouteSourceCache.CopyFields(current)
    updated.planningContext = ToDo.RouteSourceCache.CopyFields(context)
    updated.planningContext.goalState = ToDo.RouteSourceCache.CopyFields(oldState)
    state = updated.planningContext.goalState
  end
  if kind == "xp" and type(context.initialXPState) == "table" then
    local xp, xpError = ToDo.QuestXPProjection.FromClient(ToDo.Ports.Get("wow"))
    if type(xp) ~= "table" then
      reason = "Could not update XP: " .. tostring(xpError)
    elseif not Number(xp.level) or not Number(xp.xp) or not Number(xp.maxLevel)
      or xp.level < (tonumber(oldState.level) or xp.level)
      or xp.maxLevel ~= tonumber(context.initialXPState.maxLevel) then
      reason = "The XP state moved backwards or its level cap changed."
    else
      local oldXP = context.initialXPState
      if xp.level == oldXP.level       and xp.xp == oldXP.xp
      and xp.maxLevel == oldXP.maxLevel then return false end
      state.level = xp.level
      state.xpState = xp
      updated.planningContext.initialXPState = xp
      updated.goalEvaluation = ToDo.GoalModel.EvaluatePlan(context.goalPlan, state)
    end
  elseif kind == "bags" then
    if relevant then
      local stageStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
      local confirmation = ToDo.RouteActionConfirmation
      updated.tasks = confirmation.ApplyBagItemProgress(updated.tasks, bags)
      updated.optionalTasks = confirmation.ApplyBagItemProgress(updated.optionalTasks, bags)
      updated.planningContext.conditionalTasks = confirmation.ApplyBagItemProgress(
        updated.planningContext.conditionalTasks, bags)
      local oldDiscovery = updated.planningContext.discovery
      if type(oldDiscovery) == "table" and type(oldDiscovery.createDiscoverStops) == "function" then
        local discovery = {}
        for key, value in pairs(oldDiscovery) do discovery[key] = value end
        updated.planningContext.discovery = discovery
        discovery.conditionalStops = updated.planningContext.conditionalTasks
        discovery.recoveryStops = confirmation.ApplyBagItemProgress(
          discovery.recoveryStops, bags)
        local factory = discovery.createDiscoverStops
        discovery.createDiscoverStops = function(...)
          local discover = factory(...)
          return function(...)
            local stops, availability, warning = discover(...)
            if type(stops) == "table" then
              stops = confirmation.ApplyBagItemProgress(stops, bags)
            end
            return stops, availability, warning
          end
        end
      end
      timings.applyMs = ToDo.RouteEventTraceState.NowMilliseconds() - stageStartedAt
    end
  end
  if reason then
    service.MarkStale(reason .. " Reload Target Goals.")
    RouteBuildLog("Character state", reason)
    ToDo.RouteStaleness.UpdateTaskExplorer()
    return nil, reason, relevant, itemChanges, timings
  end
  local saved, saveError = service.Set(updated, notify ~= false, timings)
  if not saved then
    service.MarkStale("Could not update character state: " .. tostring(saveError))
    ToDo.RouteStaleness.UpdateTaskExplorer()
    return nil, tostring(saveError), relevant, itemChanges, timings
  end
  if timings then
    timings.totalMs = ToDo.RouteEventTraceState.NowMilliseconds() - timingStartedAt
  end
  return true, nil, relevant, itemChanges, timings
end

function ToDo.RouteActionIntegration.UpdateQuestCapacityAdvice(steps)
  local readQuestLogCount = ToDo.RouteEventPolicy
    and ToDo.RouteEventPolicy.ReadQuestLogEntryCount
  local game = ToDo.Ports.Get("wow")
  local questLogCount = readQuestLogCount and readQuestLogCount(game) or nil
  local maxQuestLog = ToDo.ActionState.MAX_QUEST_LOG_SIZE
  local overflowIndex, peakQuestCount = ToDo.ActionState.QuestLogOverflow(questLogCount, steps)
  local abandons = ToDo.QuestRoute.FailedQuestAbandons(game)
  steps.recommendedAbandons = #abandons > 0 and abandons or nil
  if overflowIndex or (tonumber(questLogCount) or 0) >= maxQuestLog then
    local advice = " See Target Goals for nearby pickup suggestions."
    if overflowIndex then
      return string.format(
        "The route holds up to %d quests at once (log limit %d), first at step %d (%s). Abandon or turn in quests before then.%s",
        peakQuestCount, maxQuestLog, overflowIndex,
        tostring(steps[overflowIndex].questTitle or "quest pickup"), advice)
    end
    return string.format(
      "Your quest log is full (%d/%d); new pickups wait until quests are turned in or abandoned.%s",
      questLogCount, maxQuestLog, advice)
  end
end

function ToDo.AvailableQuest.CaptureProjection(state)
  local projectedState = state
  if type(projectedState) ~= "table" or projectedState.simulationReady ~= true then
    local snapshot, captureError = CaptureCharacterSnapshot()
    if type(snapshot) ~= "table" then
      return nil, nil, nil, "Could not capture quest availability state: "
        .. tostring(captureError)
    end
    local progress = {
      level = snapshot.level,
      completedQuests = snapshot.completedQuests,
    }
    local hydrated, stateError = ToDo.PlayerStateProvider.FromSnapshot(snapshot, progress)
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

local function PlayerFaction(state)
  local faction = type(state) == "table" and state.faction
  if faction == "Alliance" or faction == "Horde" then return faction end
  local game = ToDo.Ports.Get("wow")
  if type(game) == "table" and type(game.UnitFactionGroup) == "function" then
    local factionOK, currentFaction = pcall(game.UnitFactionGroup, "player")
    if factionOK then return currentFaction end
  end
end

-- A failed lookup leaves stops without danger levels; it never blocks a build.
local function ApplyDangerLevels(stops, state)
  local applied, dangerError = ToDo.RouteInputs.ApplyDangerLevels(stops,
    PlayerFaction(state), ToDo.RouteSettings.NormalizeDangerRadiusYards(
      db and db.dangerRadiusYards))
  if not applied then
    RouteBuildLog("Danger levels", "Could not resolve danger levels: "
      .. tostring(dangerError))
  end
end

-- Runs the build's quest pickup + future-stage collection for only the given
-- quest IDs, with every starter category enabled. Quests the projection does
-- not consider available are reported instead of collected.
function ToDo.AvailableQuest.CollectQuestTasks(questIDs, maximumQuestLevel)
  local provider, projectedState, availability, projectionError =
    ToDo.AvailableQuest.CaptureProjection()
  if not provider then return nil, projectionError end
  local availableIDs = {}
  for _, questID in ipairs(availability.questIDs) do
    availableIDs[tonumber(questID)] = true
  end
  local scopedIDs, unavailable = {}, {}
  for _, questID in ipairs(questIDs) do
    questID = tonumber(questID)
    if availableIDs[questID] then
      scopedIDs[#scopedIDs + 1] = questID
    else
      unavailable[#unavailable + 1] = questID
    end
  end
  local api = ToDo.Ports.Get("mapwise")
  local function progress() end
  local projection = { provider = provider, state = projectedState, availability = availability }
  -- Same input assembly as the route build, so pickups replaced by
  -- hand-in-only turn-ins are dropped exactly as they are in a real build.
  local inputs, inputError = ToDo.RouteInputs.Collect({ {
    id = "availableQuests", enabled = true,
    collect = function()
      local pickups, stats, warning = ToDo.AvailableQuest.CollectStops(
        api, progress, false, nil, nil, db,
        { state = projectedState, availability = { questIDs = scopedIDs },
          repeatableChecked = true },
        maximumQuestLevel)
      return pickups, 0, warning, ToDo.RouteInputs.UnmappedQuestStarters(
        type(stats) == "table" and stats.diagnostics or nil),
        type(stats) == "table" and stats.exclusiveAlternativeStops or nil
    end,
  } }, function(_, _, collect) return collect() end, function() return true end,
  function(pickups, stops)
    return ToDo.AvailableQuest.AttachFutureStages(api, pickups, progress,
      projection, stops, maximumQuestLevel)
  end)
  if not inputs then return nil, inputError end
  ApplyDangerLevels(inputs.stops, projectedState)
  return {
    stops = inputs.stops,
    alternativeStops = inputs.alternativeStops,
    missing = inputs.missing,
    unmapped = inputs.unmapped,
    unavailableQuestIDs = unavailable,
    warnings = inputs.warnings,
  }
end

function ToDo.AvailableQuest.CollectPrerequisiteBlockedTasks(
    questIDs, maximumQuestLevel, projection, selectedCategories, progressCallback)
  if questIDs ~= nil and type(questIDs) ~= "table" then
    return nil, "Prerequisite-blocked quest IDs must be a list."
  end
  local provider = type(projection) == "table" and projection.provider
  local projectedState = type(projection) == "table" and projection.state
  local availability = type(projection) == "table" and projection.availability
  if type(provider) ~= "table" or type(projectedState) ~= "table"
    or type(availability) ~= "table" then
    local projectionError
    provider, projectedState, availability, projectionError =
      ToDo.AvailableQuest.CaptureProjection()
    if not provider then return nil, projectionError end
  end

  local blockedIDs = provider:PrerequisiteBlockedQuestIDs(projectedState, availability)
  local requested = {}
  if questIDs then
    for _, questID in ipairs(questIDs) do
      questID = tonumber(questID)
      if not Number(questID) or questID <= 0 or questID ~= math.floor(questID) then
        return nil, "Prerequisite-blocked quest IDs must be positive integers."
      end
      requested[questID] = true
    end
  end
  local scopedIDs = {}
  for _, questID in ipairs(blockedIDs) do
    if not questIDs or requested[questID] then scopedIDs[#scopedIDs + 1] = questID end
  end
  if #scopedIDs == 0 then
    return { stops = {}, unmapped = {}, missing = 0, warnings = {} }
  end

  local api = ToDo.Ports.Get("mapwise")
  local progress = type(progressCallback) == "function"
    and progressCallback or function() end
  local candidateProjection = {
    provider = provider,
    state = projectedState,
    availability = { questIDs = scopedIDs },
    repeatableChecked = true,
  }
  local categories = selectedCategories
  if categories == nil then categories = ToDo.AvailableQuest.SelectedCategories() end
  local inputs, inputError = ToDo.RouteInputs.Collect({ {
    id = "availableQuests", title = "Prerequisite-blocked future quests",
    enabled = true, filterUnmapped = true,
    collect = function()
      local pickups, stats, warning = ToDo.AvailableQuest.CollectStops(
        api, progress, true, categories, nil, db, candidateProjection, maximumQuestLevel)
      if type(stats) == "table" and (stats.diagnosticsOmitted or 0) > 0 then
        warning = warning and (warning .. " ") or ""
        warning = warning .. string.format(
          "Starter diagnostics were capped; %d additional results were not recorded.",
          stats.diagnosticsOmitted)
      end
      return pickups, 0, warning, ToDo.RouteInputs.UnmappedQuestStarters(
        type(stats) == "table" and stats.diagnostics or nil),
        type(stats) == "table" and stats.exclusiveAlternativeStops or nil
    end,
    filter = function(stop)
      if type(stop) == "table" and ToDo.AvailableQuest.IsBlacklisted(stop.questID) then
        return nil
      end
      return "availableQuests"
    end,
  } }, function(_, _, collect) return collect() end, function() return true end,
  function(pickups, stops)
    return ToDo.AvailableQuest.AttachFutureStages(
      api, pickups, progress, candidateProjection, stops, maximumQuestLevel)
  end)
  if not inputs then return nil, inputError end
  ApplyDangerLevels(inputs.stops, projectedState)

  local function markFuture(task)
    if type(task) ~= "table" then return end
    local questID = tonumber(task.plannedForAvailableQuestID or task.questID)
    if not questID then return end
    task.plannedForAvailableQuestID = questID
    task.futureQuestStage = true
    if task.kind == "availableQuest" then task.futureUntilAccepted = true end
  end
  for _, stop in ipairs(inputs.stops) do markFuture(stop) end
  for _, row in ipairs(inputs.unmapped) do markFuture(row.task) end
  return {
    stops = inputs.stops,
    unmapped = inputs.unmapped,
    missing = inputs.missing,
    warnings = inputs.warnings,
  }
end

function ToDo.GoalQuestDiscovery.Configure(api, routeStops, goalState, goalPlan,
    questAvailabilityProjection, planningMaxQuestLevel,
    includeAllNewQuestsForAllTasks, ignoreQuestRequiredMaxLevel,
    excludeClassGatedQuests)
  if not ToDo.GoalFilters.IsEnabled("availableQuests")
    or not ToDo.GoalFilters.HasAvailableQuestCategories() then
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
  local enforceQuestChainOrder = includeAllNewQuestsForAllTasks == true
  if not enforceQuestChainOrder and ignoreQuestRequiredMaxLevel ~= true
    and excludeClassGatedQuests ~= true
    and type(questAvailabilityProjection) == "table"
    and questAvailabilityProjection.state == goalState
    and type(questAvailabilityProjection.provider) == "table"
    and type(questAvailabilityProjection.availability) == "table" then
    provider = questAvailabilityProjection.provider
    initialAvailability = questAvailabilityProjection.availability
  else
    local providerOK
    local providerOptions
    if enforceQuestChainOrder or ignoreQuestRequiredMaxLevel == true
      or excludeClassGatedQuests == true then
      providerOptions = {
        enforceQuestChainOrder = enforceQuestChainOrder,
        ignoreRequiredMaxLevel = ignoreQuestRequiredMaxLevel == true,
        excludeClassGatedQuests = excludeClassGatedQuests == true,
      }
    end
    providerOK, provider = pcall(availabilityModule.FromPorts, providerOptions)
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

  if enforceQuestChainOrder then
    for _, stop in ipairs(routeStops or {}) do
      local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
      if questID and initialAvailability.excluded[questID] == "pre_quest_chain" then
        stop.goalAvailabilityQuestID = questID
      end
    end
  end

  return ToDo.GoalQuestDiscovery.ForBuild(routeStops, goalState, goalPlan,
    provider, initialAvailability, planningMaxQuestLevel,
    includeAllNewQuestsForAllTasks, {
      collectStarters = function(state, questIDs)
        local stops, _, warning = ToDo.AvailableQuest.CollectStops(
          api, function() YieldRouteBuild("Collecting newly unlocked quests...") end,
          false, ToDo.AvailableQuest.SelectedCategories(), "Goal quest discovery", db,
          { state = state, availability = { questIDs = questIDs }, repeatableChecked = true },
          planningMaxQuestLevel)
        return stops, warning
      end,
      attachFutureStages = function(stops)
        local planned, missingCount, warning, unmapped =
          ToDo.AvailableQuest.AttachFutureStages(api, stops, YieldRouteBuild,
            nil, nil, planningMaxQuestLevel)
        if type(planned) == "table" then ApplyDangerLevels(planned, goalState) end
        return planned, missingCount, warning, unmapped
      end,
    })
end

local function RouteProgressKey(step)
  if type(step) ~= "table" then return nil end
  if type(step.routeKey) == "string" then return step.routeKey end
  return ToDo.RouteEventTraceState.RouteItemKey(step)
end

ToDo.AvailableQuest.AvailableQuestIDs = function(stops)
  local questIDs = {}
  for _, stop in ipairs(stops or {}) do
    local questID = type(stop) == "table" and stop.kind == "availableQuest"
      and tonumber(stop.questID)
    if questID then questIDs[questID] = true end
  end
  return questIDs
end

ToDo.AvailableQuest.FilterPrerequisiteFutureTasks =
  function(collected, goalPlan, goalState)
  local candidates = {}
  local questLevelByID = {}
  for _, stop in ipairs(collected.stops or {}) do
    candidates[#candidates + 1] = stop
    local questID = tonumber(stop.questID)
    if stop.kind == "availableQuest" and questID then
      questLevelByID[questID] = {
        questLevel = stop.questLevel,
        questXPLevel = stop.questXPLevel,
        questXPBase = stop.questXPBase,
      }
    end
  end
  for _, row in ipairs(collected.unmapped or {}) do
    local task = type(row) == "table" and row.task
    if type(task) == "table" then
      candidates[#candidates + 1] = task
      local questID = tonumber(task.plannedForAvailableQuestID or task.questID)
      if task.kind == "availableQuest" and questID then
        questLevelByID[questID] = {
          questLevel = task.questLevel,
          questXPLevel = task.questXPLevel,
          questXPBase = task.questXPBase,
        }
      end
    end
  end
  for _, task in ipairs(candidates) do
    local questID = tonumber(task.plannedForAvailableQuestID or task.questID)
    local root = questID and questLevelByID[questID]
    if root then
      for _, field in ipairs({ "questLevel", "questXPLevel", "questXPBase" }) do
        if task[field] == nil then task[field] = root[field] end
      end
    end
  end

  local inWindow, unusedExclusions, windowError =
    ToDo.GoalPlanner.FilterStopsByPlanningHorizon(
    candidates, goalPlan, goalState)
  if type(inWindow) ~= "table" then
    return nil, tostring(windowError or "The planning window is unavailable.")
  end
  local filtered = ToDo.GoalPlanner.FilterStops(inWindow, goalPlan, goalState)
  local allowedQuestIDs = ToDo.AvailableQuest.AvailableQuestIDs(filtered)
  local included = {}
  for _, task in ipairs(filtered) do
    local questID = tonumber(task.plannedForAvailableQuestID or task.questID)
    if task.kind == "availableQuest" and questID
      or questID and allowedQuestIDs[questID] then
      included[task] = true
    end
  end

  local stops, unmapped = {}, {}
  for _, stop in ipairs(collected.stops or {}) do
    if included[stop] then stops[#stops + 1] = stop end
  end
  for _, row in ipairs(collected.unmapped or {}) do
    if type(row) == "table" and included[row.task] then
      unmapped[#unmapped + 1] = row
    end
  end
  return { stops = stops, unmapped = unmapped, questIDs = allowedQuestIDs }
end

ToDo.AvailableQuest.AppendFutureUnmappedTaskListRows =
  function(tasks, rows, allowedQuestIDs)
  local seen = {}
  allowedQuestIDs = type(allowedQuestIDs) == "table" and allowedQuestIDs or {}
  for _, task in ipairs(tasks) do
    if type(task.routeKey) == "string" then seen[task.routeKey] = true end
  end
  local added = 0
  for index, row in ipairs(rows or {}) do
    local task = type(row) == "table" and row.task
    local questID = type(task) == "table"
      and tonumber(task.plannedForAvailableQuestID or task.questID)
    local future = type(task) == "table" and (task.futureQuestStage == true
      or task.futureTurnIn == true or task.futureUntilAccepted == true)
    local plannedQuestID = type(task) == "table"
      and tonumber(task.plannedForAvailableQuestID)
    if future and questID and (not plannedQuestID or allowedQuestIDs[plannedQuestID]) then
      local copy = ToDo.RouteSourceCache.CloneRoute(task)
      copy.plannedForAvailableQuestID = plannedQuestID or questID
      copy.futureQuestStage = true
      copy.taskListUnmapped = true
      copy.unmappedReason = row.reason
      copy.unmappedSource = row.source
      copy.unmappedTitle = row.title
      if type(copy.routeKey) ~= "string" then
        if copy.kind == "turnin" then
          copy.routeKey = "quest-turnin:" .. tostring(questID)
        elseif copy.kind == "availableQuest" then
          copy.routeKey = "quest-accept:" .. tostring(questID)
        elseif copy.kind == "objective" then
          copy.routeKey = "quest-objective:" .. tostring(questID) .. ":"
            .. tostring(copy.objectiveRouteIdentity
              or (copy.questObjectiveIndex and ("objective:" .. copy.questObjectiveIndex))
              or ("unmapped:" .. index))
        end
      end
      if type(copy.routeKey) ~= "string" or not seen[copy.routeKey] then
        tasks[#tasks + 1] = copy
        if type(copy.routeKey) == "string" then seen[copy.routeKey] = true end
        added = added + 1
      end
    end
  end
  return added
end
ToDo.RouteAnalysis.ResolveMissingQuestLevel = function(stop, nearestHostileLevel, lookupError)
  if type(stop) ~= "table" or stop.kind ~= "availableQuest" then return false end
  local currentLevel = tonumber(stop.questLevel)
  if Number(currentLevel) and currentLevel == math.floor(currentLevel)
    and currentLevel >= 0 and currentLevel <= 60 then
    return false
  end
  local level = tonumber(nearestHostileLevel)
  local source, detail
  if Number(level) and level == math.floor(level) and level > 0 and level <= 60 then
    source = "nearestHostileNPC"
    detail = string.format(
      "QuestieDB has no quest level; using the nearest hostile NPC level (%d) near the starter.",
      level)
  else
    level = tonumber(stop.questRequiredLevel)
    if Number(level) and level == math.floor(level) and level >= 0 and level <= 60 then
      source = "requiredPlayerLevel"
      detail = string.format(
        "QuestieDB has no quest level or nearby hostile estimate; using the required player level (%d).",
        level)
    else
      level = nil
      stop.questLevelUnknown = true
      stop.questLevelSource = "unknown"
      detail = "Quest level, nearby hostile level, and required player level are unavailable; "
        .. "the task remains visible with an unknown level but is excluded from route planning."
    end
  end
  stop.questLevel = level
  stop.questLevelSource = source or stop.questLevelSource
  stop.details = type(stop.details) == "table" and stop.details or {}
  stop.details[#stop.details + 1] = detail
  if type(lookupError) == "string" and lookupError ~= "" then
    stop.details[#stop.details + 1] = "Nearby hostile-NPC lookup: " .. lookupError
  end
  return true
end

ToDo.RouteAnalysis.AppendUnknownQuestLevelTaskListStops = function(taskListStops, stops)
  if type(taskListStops) ~= "table" or type(stops) ~= "table" then return 0 end
  local added = 0
  for _, stop in ipairs(stops) do
    if type(stop) == "table" and stop.kind == "availableQuest"
      and stop.questLevelUnknown == true then
      for _, candidate in ipairs(stops) do
        local candidateQuestID = type(candidate) == "table"
          and tonumber(candidate.plannedForAvailableQuestID or candidate.questID)
        if candidate == stop or type(candidate) == "table"
          and candidate.futureQuestStage == true
          and candidateQuestID == tonumber(stop.questID) then
          candidate.questLevel = nil
          candidate.questLevelUnknown = true
          candidate.taskListOnlyUnknownLevel = true
          local alreadyIncluded = false
          for _, existing in ipairs(taskListStops) do
            if existing == candidate
              or type(candidate.routeKey) == "string"
                and existing.routeKey == candidate.routeKey then
              alreadyIncluded = true
              break
            end
          end
          if not alreadyIncluded then
            taskListStops[#taskListStops + 1] = candidate
            added = added + 1
          end
        end
      end
    end
  end
  return added
end

local function BuildRouteNow(forceRebuild, buildGeneration, sourceRefreshes, headless, trigger,
    capturePlannerInputs, preparedPlannerInputs)
  local previousRouteSteps = routeSteps
  autoRouteEnabled = HasRouteSources()
  ToDo._routeBuildDiagnostics = {}
  local actualPreparedInputs = preparedPlannerInputs
  local preparedContext = type(preparedPlannerInputs) == "table"
    and type(preparedPlannerInputs.planningContext) == "table"
    and preparedPlannerInputs.planningContext or nil
  local planTarget = ToDo.PlanTarget.Normalize(db and db.planTarget)
  local selectedGoalPlan =
    ToDo.PlanTarget.BuildRuntimeGoalPlan(db and db.planTarget, db and db.constraints)
  local collectingPlannerInputs = capturePlannerInputs == true
  local allTasksTarget = collectingPlannerInputs
    or planTarget.mode == ToDo.PlanTarget.ALL_TASKS
  local offlineQuestRoute = headless and db
    and ToDo.RouteSettings.IsOfflineQuestRouteProfile(
      db.offlineQuestPlanProfile)
  local goalPlan = collectingPlannerInputs
    and ToDo.PlanTarget.BuildRuntimeGoalPlan(
      ToDo.PlanTarget.ALL_TASKS, db and db.constraints)
    or selectedGoalPlan
  local routeGoalPlan = ToDo.GoalModel.NormalizePlan(goalPlan)
  routeGoalPlan.applyQuestFiltersToQuestLog = false
  local provideXPGrind = allTasksTarget
    or ToDo.GoalPlanner.HasLevelGoal(goalPlan)
  local goalState = preparedContext and preparedContext.goalState
    and ToDo.RouteSourceCache.CopyFields(preparedContext.goalState)
    or ToDo.PlayerStateProvider.CaptureForPlan(selectedGoalPlan,
      #selectedGoalPlan.goals > 0 or planTarget.mode == ToDo.PlanTarget.ALL_TASKS,
      planTarget.mode == ToDo.PlanTarget.ALL_TASKS, CaptureCharacterSnapshot)
  if headless and db
    and ToDo.RouteSettings.IsGenericHumanStarterProfile(
      db.offlineQuestPlanProfile) then
    goalState.classMask = 0
    goalState.raceMask = 1
  end
  local captureAvailability = goalState.captureAvailability
  local playerLevelIsUsable = Number(goalState.level)
    and goalState.level == math.floor(goalState.level)
    and goalState.level >= 1 and goalState.level <= 60
    and not (type(captureAvailability) == "table"
      and captureAvailability.level == false)
  if not playerLevelIsUsable then
    if preparedContext then
      SetNoRouteStatus("The Target Goals snapshot is missing a usable player level. Reload Target Goals.")
      return "failed"
    end
    local realPlayerLevel, levelError =
      ToDo.PlayerStateProvider.CaptureRealPlayerLevel()
    if not realPlayerLevel then
      SetNoRouteStatus("Could not read the real player level for the planning window: "
        .. tostring(levelError))
      return "failed"
    end
    goalState.level = realPlayerLevel
    goalState.captureAvailability = type(captureAvailability) == "table"
      and captureAvailability or {}
    goalState.captureAvailability.level = true
  end
  local goalEvaluation = ToDo.GoalModel.EvaluatePlan(goalPlan, goalState)
  local goalSearchEnabled = goalEvaluation.active or allTasksTarget
  if not headless and capturePlannerInputs ~= true and windows.frame then
    windows.frame.goalRouteBuild = goalSearchEnabled
    if preparedContext and actualPreparedInputs == ToDo.RoutePlannerInputSnapshot.Get()
      and not ToDo.RoutePlannerInputSnapshot.staleReason then
      windows.frame.routeBuildPlannerInputs = actualPreparedInputs
      ToDo.RouteActionIntegration.TrackSearchSpellInputs(windows.frame, actualPreparedInputs)
    end
  end
  local candidateUnmappedGroups
  local function goalSearchFailed(message)
    if type(candidateUnmappedGroups) == "table" then
      unmappedGroups = candidateUnmappedGroups
    end
    if not headless and #routeSteps > 0 then
      SetStatus(message .. " The previous route was kept.")
    else
      SetNoRouteStatus(message)
    end
    return "failed"
  end
  local function plannerSettingsSnapshot()
    return PlannerSettingsSnapshot(db)
  end
  local function buildPlannerInputSnapshot(tasks, optionalTasks, warnings, context,
      taskListSeedTasks)
    local sourceFilters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(ToDo.GoalFilters.GetExplorerOptions(tabID) or {}) do
        sourceFilters[option.id] = ToDo.GoalFilters.IsEnabled(option.id) == true
      end
    end
    return {
      tasks = tasks,
      taskListSeedTasks = taskListSeedTasks or tasks,
      optionalTasks = optionalTasks,
      goals = goalPlan.goals,
      goalEvaluation = goalEvaluation,
      filters = sourceFilters,
      warnings = warnings or {},
      planningContext = context,
    }
  end
  local function storePlannerInputSnapshot(snapshot)
    if capturePlannerInputs == true then
      ToDo._routePlannerInputSnapshot = ToDo.RouteSourceCache.Clone(snapshot)
      return true
    end
    return ToDo.RoutePlannerInputSnapshot.Set(snapshot, not headless)
  end
  local function publishEmptyPlannerInputs(message)
    local snapshot = buildPlannerInputSnapshot({}, {}, { message }, {
      goalPlan = goalPlan,
      goalState = goalState,
      goalSearchEnabled = goalSearchEnabled,
      allTasksTarget = allTasksTarget,
      initialXPState = goalState.xpState,
      conditionalTasks = {},
      settings = plannerSettingsSnapshot(),
    })
    local stored, storeError = storePlannerInputSnapshot(snapshot)
    if not stored then
      SetNoRouteStatus("Could not publish planner input tasks: " .. tostring(storeError))
      return false
    end
    return true
  end
  if not headless and windows.frame then windows.frame:Render() end
  if goalEvaluation.active and goalEvaluation.complete then
    if not preparedContext
      and not publishEmptyPlannerInputs("The level target is already reached.") then
      return "failed"
    end
    routeSteps = {}
    activeStepIndex = nil
    routeTravelTime = nil
    ToDo.RouteOrdering.TravelPath = nil
    ToDo.RouteOrdering.TravelLegCache = nil
    ToDo.RouteOrdering.TaskEdges = nil
    mapWiseRouteGeneration = mapWiseRouteGeneration + 1
    local displayWarning
    if not headless then
      local _, warning = ClearToDoRouteDisplays()
      displayWarning = warning
      if windows.frame then windows.frame:Render() end
    end
    local message = "The level target is already reached."
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    if headless then ToDo._headlessRouteBuildStatus = message
    else SetStatus(message) end
    if not headless and ToDo.TaskExplorer
      and type(ToDo.TaskExplorer.UpdateRouteStatus) == "function" then
      ToDo.TaskExplorer.UpdateRouteStatus()
    end
    return "cleared-goals"
  end
  local api, stops, unmappedRows, missing
  local plannerOnlyQuestStopKeys, plannerOnlyQuestStopRefs = {}, {}
  local plannerQuestTaskWarning
  local taskListAlternativeStops = {}
  local flightWarning, skillWarning, availableQuestWarning
  local planningMaxQuestLevel, outsideWindowCount, missingQuestLevelCount
  local optionalStops, goalQuestDiscovery
  local playerPoint, routePlanningInputSignature, initialXPState
  local partial, excluded, excludedDungeons, dungeonUnknown, pvpUnclassified,
    bookQuestUnclassified = false, 0, 0, 0, 0, 0
  local questCapacityWarning
  if preparedContext then
    api = ToDo.Ports.Get("mapwise")
    stops = ToDo.RouteSourceCache.Clone(preparedPlannerInputs.tasks)
    optionalStops = ToDo.RouteSourceCache.Clone(preparedPlannerInputs.optionalTasks or {})
    unmappedRows = ToDo.RouteSourceCache.Clone(preparedContext.unmappedRows or {})
    missing = ToDo.RouteSourceCache.Clone(preparedContext.missing or {})
    planningMaxQuestLevel = preparedContext.planningMaxQuestLevel
    outsideWindowCount = preparedContext.outsideWindowCount or 0
    missingQuestLevelCount = preparedContext.missingQuestLevelCount or 0
    partial = preparedContext.partial == true
    excluded = preparedContext.excluded or 0
    excludedDungeons = preparedContext.excludedDungeons or 0
    dungeonUnknown = preparedContext.dungeonUnknown or 0
    pvpUnclassified = preparedContext.pvpUnclassified or 0
    bookQuestUnclassified = preparedContext.bookQuestUnclassified or 0
    goalQuestDiscovery = preparedContext.discovery
    ToDo.AvailableQuest.projection =
      ToDo.RouteSourceCache.Clone(preparedContext.availableQuestProjection or {})
    playerPoint = ToDo.RouteSourceCache.Clone(preparedContext.origin)
    local playerPositionOK, currentPlayerPoint = pcall(ToDo.WorldContext.Player)
    if playerPositionOK and HasWorldPoint(currentPlayerPoint) then
      playerPoint = ToDo.RouteSourceCache.Clone(currentPlayerPoint)
    end
    initialXPState = ToDo.RouteSourceCache.Clone(preparedContext.initialXPState)
    flightWarning = preparedContext.flightWarning
    skillWarning = preparedContext.skillWarning
    availableQuestWarning = preparedContext.availableQuestWarning
  else
  ToDo.AvailableQuest.projection = {}
  if ToDo.GoalFilters.IsEnabled("availableQuests")
    and ToDo.GoalFilters.HasAvailableQuestCategories() then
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
  local plannerQuestObjectiveIDs, plannerQuestTurnInIDs, plannerQuestError =
    SelectedQuestIDs(false, nil, true)
  if not plannerQuestObjectiveIDs then
    SetNoRouteStatus(plannerQuestError or "The current quest list is unavailable.")
    return "failed"
  end
  autoRouteEnabled = HasRouteSources()
  if not preparedContext and not HasRouteSources() then
    if not publishEmptyPlannerInputs("Enable a task source before building a route.") then
      return "failed"
    end
    SetNoRouteStatus("Enable a task source before building a route.")
    return "cleared-no-sources"
  end
  if HasQuestSources() then
    local reason, pvpReason
    local regularPartial, regularExcluded, regularExcludedDungeons, regularDungeonUnknown
    local regularBookQuestUnclassified, pvpBookQuestUnclassified, _
    objectiveIDs, turnInIDs, reason, regularPartial, regularExcluded,
      regularExcludedDungeons, regularDungeonUnknown, pvpUnclassified,
      regularBookQuestUnclassified = SelectedQuestIDs(false, false)
    pvpObjectiveIDs, pvpTurnInIDs, pvpReason, partial, excluded,
      excludedDungeons, dungeonUnknown, _, pvpBookQuestUnclassified =
        SelectedQuestIDs(false, true)
    if not objectiveIDs or not pvpObjectiveIDs then
      SetNoRouteStatus(reason or pvpReason)
      return "failed"
    end
    partial = partial or regularPartial
    excluded = excluded + (regularExcluded or 0)
    excludedDungeons = excludedDungeons + (regularExcludedDungeons or 0)
    dungeonUnknown = dungeonUnknown + (regularDungeonUnknown or 0)
    bookQuestUnclassified = (regularBookQuestUnclassified or 0)
      + (pvpBookQuestUnclassified or 0)
    local questObjectiveCount = #objectiveIDs + #pvpObjectiveIDs
    local questTurnInCount = #turnInIDs + #pvpTurnInIDs
    if questObjectiveCount == 0 and questTurnInCount == 0 and partial
      and not ClassSkillsEnabled() and not FlightPathsEnabled()
      and not (ToDo.GoalFilters.IsEnabled("availableQuests")
        and ToDo.GoalFilters.HasAvailableQuestCategories())
      and #plannerQuestObjectiveIDs == 0 and #plannerQuestTurnInIDs == 0 then
      SetNoRouteStatus("WoW could not identify quest IDs. Expand collapsed quest-log sections and try again.")
      return "failed"
    end
    if questObjectiveCount == 0 and questTurnInCount == 0
      and not ClassSkillsEnabled()
      and not FlightPathsEnabled()
      and not (ToDo.GoalFilters.IsEnabled("availableQuests")
        and ToDo.GoalFilters.HasAvailableQuestCategories())
      and #plannerQuestObjectiveIDs == 0 and #plannerQuestTurnInIDs == 0 then
      local message
      if excluded > 0 or excludedDungeons > 0 then
        message = "No eligible quests. "
          .. QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown,
            pvpUnclassified, bookQuestUnclassified)
      else
        message = "No active quest tasks or other enabled task sources."
      end
      if not publishEmptyPlannerInputs(message) then return "failed" end
      SetNoRouteStatus(message)
      return "cleared"
    end
  end

  api = ToDo.Ports.Get("mapwise")
  local planner = type(api) == "table" and api.RoutePlanner
  if type(ToDo.WorldContext) ~= "table" or type(ToDo.WorldContext.Player) ~= "function"
    or type(planner) ~= "table" or type(planner.Data) ~= "function" then
    SetNoRouteStatus("ToDo Tracker's local geometry or MapWise transit data is unavailable.")
    return "failed"
  end

  local filters = ToDo.GoalFilters
  local maximumQuestLevel, windowError = ToDo.GoalModel.PlanningLevelCeiling(goalPlan, goalState)
  if not maximumQuestLevel then
    SetNoRouteStatus(windowError)
    return "failed"
  end
  local inputs, sourceError = ToDo.RouteInputs.Collect({
    {
      id = "questObjectives", title = "Quest objectives and turn-ins",
      enabled = filters.IsEnabled("quests") or filters.IsEnabled("turnIns"),
      collect = function() return CollectQuestStops(api, objectiveIDs, turnInIDs) end,
      filter = function(stop)
        return (stop.kind == "objective" or stop.kind == "dungeonEntry"
          or stop.futureTurnIn == true) and "quests" or "turnIns"
      end,
    }, {
      id = "pvpQuests", title = "PvP quests", enabled = filters.IsEnabled("pvpQuests"),
      collect = function() return CollectQuestStops(api, pvpObjectiveIDs, pvpTurnInIDs) end,
    }, {
      id = "flightPaths", title = "Flight paths", enabled = FlightPathsEnabled(),
      unavailable = "Flight-path source data is unavailable.", warningLabel = "Flight-path source",
      collect = function() return CollectFlightPathStops(api) end,
      filter = FlightPathSourceID,
    }, {
      id = "classSkills", title = "Class skills", enabled = ClassSkillsEnabled(),
      unavailable = "Class-skill source data is unavailable.", warningLabel = "Class-skill source",
      warnOnlyWithoutRows = true,
      collect = function() return CollectClassSkillStops(api) end,
      filterUnmapped = true,
      filter = function(stop)
        local spellID = type(stop) == "table" and tonumber(stop.spellID)
        local blacklist = db and db.classSkillBlacklist
        if spellID and type(blacklist) == "table"
          and (blacklist[spellID] ~= nil or blacklist[tostring(spellID)] ~= nil) then
          return nil
        end
        return "classSkills"
      end,
    }, {
      id = "availableQuests", title = "Available quests",
      enabled = filters.IsEnabled("availableQuests") and filters.HasAvailableQuestCategories(),
      unavailable = "Available-quest source data is unavailable.", warningOnly = true,
      filterUnmapped = true,
      collect = function()
        local current = ToDo.AvailableQuest.projection
        local stops, stats, warning = ToDo.AvailableQuest.CollectStops(
          api, nil, true, ToDo.AvailableQuest.SelectedCategories(), "Available quests",
          nil, type(current) == "table" and current.availability and current or nil,
          maximumQuestLevel)
        if (stats.diagnosticsOmitted or 0) > 0 then
          local note = string.format("Starter diagnostics were capped; %d additional results were not recorded.",
            stats.diagnosticsOmitted)
          warning = warning and (warning .. " " .. note) or note
        end
        return stops, 0, warning, ToDo.RouteInputs.UnmappedQuestStarters(stats.diagnostics),
          stats.exclusiveAlternativeStops
      end,
      filter = function(stop)
        if type(stop) == "table" and ToDo.AvailableQuest.IsBlacklisted(stop.questID) then
          return nil
        end
        return "availableQuests"
      end,
    },
  }, function(id, title, collect, summarize)
    return ToDo.RouteSourceCache.Get(id, sourceRefreshes, title, collect, summarize,
      id == "availableQuests" and maximumQuestLevel or nil)
  end, filters.IsEnabled, function(pickups, stops)
    return ToDo.AvailableQuest.AttachFutureStages(api, pickups, YieldRouteBuild,
      ToDo.AvailableQuest.projection, stops, maximumQuestLevel)
  end)
  if not inputs then
    SetNoRouteStatus(sourceError)
    return "failed"
  end
  stops, unmappedRows, missing = inputs.stops, inputs.unmapped, inputs.missing
  if #plannerQuestObjectiveIDs > 0 or #plannerQuestTurnInIDs > 0 then
    local allQuestStops, activeQuestMissing, activeQuestError, activeQuestUnmapped =
      CollectQuestStops(api, plannerQuestObjectiveIDs, plannerQuestTurnInIDs)
    if type(allQuestStops) ~= "table" then
      SetNoRouteStatus("Could not load current quest-log tasks: "
        .. tostring(activeQuestError or "the quest task collector returned no tasks."))
      return "failed"
    end
    local visibleRouteKeys = {}
    for _, stop in ipairs(stops) do
      if type(stop.routeKey) == "string" then visibleRouteKeys[stop.routeKey] = true end
    end
    for _, stop in ipairs(allQuestStops) do
      local routeKey = type(stop) == "table" and stop.routeKey
      if type(routeKey) == "string" and visibleRouteKeys[routeKey] then
        -- The normal source collection already supplied this visible task.
      else
        if type(routeKey) == "string" then
          plannerOnlyQuestStopKeys[routeKey] = true
        else
          plannerOnlyQuestStopRefs[stop] = true
        end
        stops[#stops + 1] = stop
      end
    end

    local seenUnmapped = {}
    local function unmappedKey(row)
      local task = type(row) == "table" and row.task
      if type(task) ~= "table" then return nil end
      return table.concat({
        tostring(row.source or ""), tostring(row.title or ""),
        tostring(task.questID or ""), tostring(task.kind or ""),
        tostring(task.questObjectiveIndex or ""),
        tostring(task.objectiveTaskType or ""),
        tostring(task.objectiveItemID or ""),
      }, "|")
    end
    for _, row in ipairs(unmappedRows or {}) do
      local key = unmappedKey(row)
      if key then seenUnmapped[key] = true end
    end
    local duplicateUnmapped = 0
    for _, row in ipairs(activeQuestUnmapped or {}) do
      local key = unmappedKey(row)
      if key and seenUnmapped[key] then
        duplicateUnmapped = duplicateUnmapped + 1
      else
        unmappedRows[#unmappedRows + 1] = row
        if key then seenUnmapped[key] = true end
      end
    end
    local additionalMissing = math.max(
      #((activeQuestUnmapped or {})), tonumber(activeQuestMissing) or 0)
      - duplicateUnmapped
    if additionalMissing > 0 then
      missing = (tonumber(missing) or 0) + additionalMissing
      plannerQuestTaskWarning = string.format(
        "%d current quest task(s) could not be mapped to a route location.",
        additionalMissing)
    end
  end
  ToDo.RouteAnalysis.PrepareUnmappedQuestRouteFallbacks(stops, unmappedRows)
  autoRouteEnabled = HasRouteSources()
  taskListAlternativeStops = inputs.alternativeStops or {}
  flightWarning, skillWarning, availableQuestWarning =
    inputs.warnings.flightPaths, inputs.warnings.classSkills, inputs.warnings.availableQuests
  questCapacityWarning = nil
  do
    if offlineQuestRoute then
      local database = QuestieDatabase()
      for _, stop in ipairs(stops) do
        local questID = tonumber(stop.plannedForAvailableQuestID or stop.questID)
        local quest = questID and database.GetQuest(questID)
        if type(quest) == "table"
          and tonumber(quest.questLevel or quest.level) == -1 then
          local effectiveLevel =
            database.GetEffectiveQuestLevel(questID, goalState.level)
          if Number(effectiveLevel) and effectiveLevel == math.floor(effectiveLevel)
            and effectiveLevel >= 0 and effectiveLevel <= 60 then
            stop.questLevel = effectiveLevel
            stop.questLevelDynamic = true
            stop.questLevelSource = "questieScaling"
          end
        end
      end
    end
    local locations, locationStops = {}, {}
    for _, stop in ipairs(stops) do
      local questLevel = tonumber(stop.questLevel)
      local validLevel = Number(questLevel) and questLevel == math.floor(questLevel)
        and questLevel >= 0 and questLevel <= 60
      if stop.kind == "availableQuest" and not validLevel and not offlineQuestRoute then
        local point = type(stop.points) == "table" and stop.points[1]
        local mapID = type(point) == "table" and tonumber(point.zone)
        local x = type(point) == "table" and tonumber(point.mx)
        local y = type(point) == "table" and tonumber(point.my)
        if Number(mapID) and mapID > 0 and Number(x) and x >= 0 and x <= 1
          and Number(y) and y >= 0 and y <= 1 then
          locations[#locations + 1] = {
            mapID = mapID,
            x = x * 100,
            y = y * 100,
          }
          locationStops[#locations] = stop
        else
          stop.details = stop.details or {}
          stop.details[#stop.details + 1] =
            "QuestieDB has no quest level and the starter has no usable map coordinates for a danger estimate."
        end
      end
    end
    if #locations > 0 then
      local faction = PlayerFaction(goalState)
      local questSources = ToDo.QuestieSources
      local levels, levelError
      if type(questSources) == "table"
        and type(questSources.NearestEnemyNPCLevels) == "function" then
        local lookupOK
        lookupOK, levels, levelError =
          pcall(questSources.NearestEnemyNPCLevels, locations, faction)
        if not lookupOK then
          levelError = tostring(levels)
          levels = nil
        end
      else
        levelError = "Questie's nearby hostile-NPC level lookup is unavailable."
      end
      for index, stop in ipairs(locationStops) do
        local questLevel = type(levels) == "table" and tonumber(levels[index])
        ToDo.RouteAnalysis.ResolveMissingQuestLevel(stop, questLevel, levelError)
      end
    end
    for _, stop in ipairs(stops) do
      if stop.kind == "availableQuest" and stop.questLevelUnknown ~= true then
        ToDo.RouteAnalysis.ResolveMissingQuestLevel(stop)
      end
    end
    local availableQuestLevels = {}
    for _, stop in ipairs(stops) do
      local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
      local questLevel = tonumber(stop.questLevel)
      if questID and Number(questLevel) and questLevel == math.floor(questLevel)
        and questLevel >= 0 and questLevel <= 60 then
        availableQuestLevels[questID] = questLevel
      end
    end
    for _, stop in ipairs(stops) do
      if stop.futureQuestStage then
        local questID = tonumber(stop.plannedForAvailableQuestID or stop.questID)
        local questLevel = questID and availableQuestLevels[questID]
        if questLevel ~= nil then
          stop.questLevel = questLevel
          stop.questLevelSource = "availableQuestStarter"
        end
      end
    end
    ToDo.RouteAnalysis.AppendUnknownQuestLevelTaskListStops(
      taskListAlternativeStops, stops)
  end
  ApplyDangerLevels(stops, goalState)
  local planningStops
  planningStops, planningMaxQuestLevel, outsideWindowCount, missingQuestLevelCount =
    ToDo.RouteInputs.ApplyPlanningWindow(stops, unmappedRows, routeGoalPlan, goalState)
  if not planningStops then
    SetNoRouteStatus("Could not apply the planning window: "
      .. tostring(planningMaxQuestLevel))
    return "failed"
  end
  stops = planningStops
  if outsideWindowCount > 0 or missingQuestLevelCount > 0 then
    RouteBuildLog("Planning window", string.format(
      "Candidate pool includes quest levels through %d; excluded %d out-of-window stops and %d stops with unavailable quest levels.",
      planningMaxQuestLevel, outsideWindowCount, missingQuestLevelCount))
  end
  if #stops > 0 then
    local originOK, origin, originError =
      pcall(ToDo.WorldContext.RouteOrigin or ToDo.WorldContext.Player)
    if not originOK then
      SetNoRouteStatus("Route ordering could not read local player coordinates: "
        .. tostring(origin))
      return "failed"
    elseif not HasWorldPoint(origin) and capturePlannerInputs ~= true then
      SetNoRouteStatus("Route ordering requires valid world coordinates for the current player position: "
        .. tostring(originError or "position unavailable"))
      return "failed"
    end
    playerPoint = HasWorldPoint(origin) and origin or nil
  end
  if goalSearchEnabled then
    local discovery, discoveryError =
      ToDo.GoalQuestDiscovery.Configure(api, stops, goalState, routeGoalPlan,
        ToDo.AvailableQuest.projection, planningMaxQuestLevel, allTasksTarget,
        headless and db
          and ToDo.RouteSettings.IsOfflineQuestRouteProfile(
            db.offlineQuestPlanProfile),
        headless and db
          and ToDo.RouteSettings.IsGenericHumanStarterProfile(
            db.offlineQuestPlanProfile))
    if discoveryError then
      SetNoRouteStatus("Goal-directed quest discovery could not initialize: "
        .. tostring(discoveryError))
      return "failed"
    end
    goalQuestDiscovery = discovery
    if goalQuestDiscovery and availableQuestWarning then
      local warning = goalQuestDiscovery.initialWarning
      goalQuestDiscovery.initialWarning = warning
        and (availableQuestWarning .. " " .. warning) or availableQuestWarning
    end
  end
  if goalSearchEnabled then
    stops, goalEvaluation = ToDo.GoalPlanner.FilterStops(stops, routeGoalPlan,
      goalState, goalQuestDiscovery and goalQuestDiscovery.relevantQuestIDs)
  end
  stops, optionalStops = ToDo.RouteInputs.ResolvePrerequisites(stops, unmappedRows, missing,
    goalQuestDiscovery and goalQuestDiscovery.conditionalStops)
  end
  local dungeonRegions, dungeonPreparationError
  stops, dungeonPreparationError, dungeonRegions = ToDo.DungeonTravel.Prepare(stops)
  if not stops then
    SetNoRouteStatus("Could not prepare dungeon travel: " .. tostring(dungeonPreparationError))
    return "failed"
  end
  optionalStops, dungeonPreparationError =
    ToDo.DungeonTravel.Prepare(optionalStops, dungeonRegions)
  if not optionalStops then
    SetNoRouteStatus("Could not prepare dungeon travel: " .. tostring(dungeonPreparationError))
    return "failed"
  end
  playerPoint = ToDo.DungeonTravel.Origin(playerPoint, dungeonRegions, stops)
  candidateUnmappedGroups = GroupUnmappedRows(unmappedRows)
  if not goalSearchEnabled or headless then unmappedGroups = candidateUnmappedGroups end
  local unmappedCount = CountUnmappedRows(candidateUnmappedGroups)
  ToDo._routeBuildDiagnostics = {
    collectedTaskCount = #stops,
    planningWindowMaximumQuestLevel = planningMaxQuestLevel,
    planningWindowExcludedTaskCount = outsideWindowCount,
    planningWindowMissingQuestLevelCount = missingQuestLevelCount,
    collectedObjectiveTaskCount = CountStopsOfKind(stops, "objective")
      + CountStopsOfKind(stops, "dungeonEntry"),
    unmappedTaskCount = unmappedCount,
    unmappedObjectiveTaskCount = 0,
    unmappedBySource = {},
    blockedPrerequisiteTaskCount = #optionalStops,
  }
  for _, group in ipairs(candidateUnmappedGroups) do
    local sourceTaskCount = CountUnmappedRows({ group })
    if sourceTaskCount > 0 then
      ToDo._routeBuildDiagnostics.unmappedBySource[group.title] = sourceTaskCount
    end
    for _, row in ipairs(group.items or {}) do
      if type(row.task) == "table" and row.task.kind == "objective" then
        ToDo._routeBuildDiagnostics.unmappedObjectiveTaskCount =
          ToDo._routeBuildDiagnostics.unmappedObjectiveTaskCount + 1
      end
    end
  end
  local mappingPreflight, mappingPreflightMessage =
    ToDo.RouteAnalysis.BuildMappingPreflight(stops, candidateUnmappedGroups, {
      goalSearchEnabled = goalSearchEnabled,
      allTasksTarget = allTasksTarget,
      relevantQuestIDs = goalQuestDiscovery
        and goalQuestDiscovery.relevantQuestIDs,
      unplannableQuests = goalQuestDiscovery
        and goalQuestDiscovery.unplannableQuests,
    })
  ToDo._routeBuildDiagnostics.mappingPreflight = mappingPreflight

  local effectiveRouteObjective = ToDo.GoalPlanner.RecommendedRouteObjective(
    goalPlan, db and db.routeObjective, goalState)
  initialXPState = initialXPState
    or goalSearchEnabled and goalState.xpState or nil
  if #stops > 0 and not preparedContext then
    if ToDo.RouteObjective.Normalize(effectiveRouteObjective)
      == ToDo.RouteObjective.XP_PER_TRAVEL_TIME
      and type(ToDo.QuestXPProjection) == "table"
      and type(ToDo.QuestXPProjection.FromClient) == "function" then
      initialXPState = goalState.xpState
        or ToDo.QuestXPProjection.FromClient(ToDo.Ports.Get("wow"))
    end
    if goalQuestDiscovery and not initialXPState and not preparedContext then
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
    if goalQuestDiscovery and not initialXPState then
      SetNoRouteStatus("The Target Goals snapshot has no XP state for quest discovery. Reload Target Goals.")
      return "failed"
    end
  end
  local plannerInputWarnings = {}
  if preparedContext then
    plannerInputWarnings = ToDo.RouteSourceCache.Clone(preparedPlannerInputs.warnings or {})
  else
    for _, warning in ipairs({
      skillWarning or false,
      flightWarning or false,
      availableQuestWarning or false,
      plannerQuestTaskWarning or false,
    }) do
      if type(warning) == "string" and warning ~= "" then
        plannerInputWarnings[#plannerInputWarnings + 1] = warning
      end
    end
  end
  if type(playerPoint) == "table" and playerPoint.approximate == true then
    plannerInputWarnings[#plannerInputWarnings + 1] =
      "The player map position is unavailable in this instance; route estimates start from the recorded "
      .. tostring(playerPoint.dungeonName or "dungeon")
      .. " entrance. The entrance coordinates are "
      .. (playerPoint.entranceCoordinatesUnverified == true and "unverified." or "approximate.")
  end
  local taskListTasks = {}
  for _, stop in ipairs(stops) do
    local routeKey = type(stop) == "table" and stop.routeKey
    if type(stop) == "table" and stop.routeOnlyFallback ~= true
      and not (type(routeKey) == "string" and plannerOnlyQuestStopKeys[routeKey])
      and not plannerOnlyQuestStopRefs[stop] then
      taskListTasks[#taskListTasks + 1] = stop
    end
  end
  for _, stop in ipairs(taskListAlternativeStops) do
    taskListTasks[#taskListTasks + 1] = stop
  end
  local taskListFutureTasksIncluded = false
  if capturePlannerInputs == true then
    local allowedQuestIDs = ToDo.AvailableQuest.AvailableQuestIDs(stops)
    for questID in pairs(
        ToDo.AvailableQuest.AvailableQuestIDs(taskListAlternativeStops)) do
      allowedQuestIDs[questID] = true
    end
    local prerequisiteUnmappedRows = {}
    if not preparedContext and not ToDo.GoalFilters.IsEnabled("availableQuests")
      or not preparedContext
        and not ToDo.GoalFilters.HasAvailableQuestCategories() then
      taskListFutureTasksIncluded = true
    elseif not preparedContext then
      local prerequisiteTasks, collectionError =
        ToDo.AvailableQuest.CollectPrerequisiteBlockedTasks(nil,
          planningMaxQuestLevel, ToDo.AvailableQuest.projection,
          ToDo.AvailableQuest.SelectedCategories())
      if prerequisiteTasks then
        local filteredTasks, filterError =
          ToDo.AvailableQuest.FilterPrerequisiteFutureTasks(
            prerequisiteTasks, goalPlan, goalState)
        if filteredTasks then
          ToDo.RouteInputs.AppendUniqueTasksByRouteKey(
            taskListTasks, filteredTasks.stops)
          prerequisiteUnmappedRows = filteredTasks.unmapped
          for questID in pairs(filteredTasks.questIDs) do
            allowedQuestIDs[questID] = true
          end
          taskListFutureTasksIncluded = true
          local sourceWarning = prerequisiteTasks.warnings
            and prerequisiteTasks.warnings.availableQuests
          if type(sourceWarning) == "string" and sourceWarning ~= "" then
            plannerInputWarnings[#plannerInputWarnings + 1] = sourceWarning
          end
        else
          local warning = "Future prerequisite quest tasks were filtered out: "
            .. tostring(filterError)
          plannerInputWarnings[#plannerInputWarnings + 1] = warning
          RouteBuildLog("Task List future quests", warning)
        end
      else
        local warning = "Future prerequisite quest tasks could not be collected: "
          .. tostring(collectionError)
        plannerInputWarnings[#plannerInputWarnings + 1] = warning
        RouteBuildLog("Task List future quests", warning)
      end
    end
    ToDo.AvailableQuest.AppendFutureUnmappedTaskListRows(
      taskListTasks, unmappedRows, allowedQuestIDs)
    ToDo.AvailableQuest.AppendFutureUnmappedTaskListRows(
      taskListTasks, prerequisiteUnmappedRows, allowedQuestIDs)
  end
  if goalPlan.applyQuestFiltersToQuestLog == true then
    local displayStops, _, displayWindowError =
      ToDo.GoalPlanner.FilterStopsByPlanningHorizon(taskListTasks, goalPlan, goalState)
    if type(displayStops) ~= "table" then
      SetNoRouteStatus("Could not apply quest-log display filters: "
        .. tostring(displayWindowError or "the planning window is unavailable."))
      return "failed"
    end
    taskListTasks = ToDo.GoalPlanner.FilterStops(displayStops, goalPlan, goalState,
      goalQuestDiscovery and goalQuestDiscovery.relevantQuestIDs)
  end
  taskListTasks, dungeonPreparationError =
    ToDo.DungeonTravel.Prepare(taskListTasks, dungeonRegions)
  if not taskListTasks then
    SetNoRouteStatus("Could not prepare Task List dungeon travel: "
      .. tostring(dungeonPreparationError))
    return "failed"
  end
  playerPoint = ToDo.DungeonTravel.Origin(playerPoint, dungeonRegions, taskListTasks)
  local plannerInputSnapshot = preparedContext
    and ToDo.RouteSourceCache.Clone(preparedPlannerInputs)
    or buildPlannerInputSnapshot(stops, optionalStops, plannerInputWarnings, {
      goalPlan = goalPlan,
      goalState = goalState,
      goalSearchEnabled = goalSearchEnabled,
      allTasksTarget = allTasksTarget,
      initialXPState = initialXPState,
      origin = playerPoint,
      planningMaxQuestLevel = planningMaxQuestLevel,
      taskListFutureTasksIncluded = taskListFutureTasksIncluded,
      outsideWindowCount = outsideWindowCount,
      missingQuestLevelCount = missingQuestLevelCount,
      partial = partial,
      excluded = excluded,
      excludedDungeons = excludedDungeons,
      dungeonUnknown = dungeonUnknown,
      pvpUnclassified = pvpUnclassified,
      bookQuestUnclassified = bookQuestUnclassified,
      unmappedRows = unmappedRows,
      missing = missing,
      discovery = goalQuestDiscovery,
      conditionalTasks = goalQuestDiscovery
        and goalQuestDiscovery.conditionalStops or {},
      availableQuestProjection = ToDo.AvailableQuest.projection,
      flightWarning = flightWarning,
      skillWarning = skillWarning,
      availableQuestWarning = availableQuestWarning,
      settings = plannerSettingsSnapshot(),
    }, taskListTasks)
  if type(plannerInputSnapshot.taskListSeedTasks) ~= "table" then
    plannerInputSnapshot.taskListSeedTasks = plannerInputSnapshot.tasks
  end
  if preparedContext and type(playerPoint) == "table"
    and playerPoint.approximate == true then
    plannerInputSnapshot.warnings = plannerInputWarnings
  end
  local sharedPlannerInput, snapshotError
  if preparedContext then
    sharedPlannerInput = actualPreparedInputs
  else
    sharedPlannerInput, snapshotError = storePlannerInputSnapshot(plannerInputSnapshot)
  end
  if not sharedPlannerInput then
    SetNoRouteStatus("Could not publish planner input tasks: " .. tostring(snapshotError))
    return "failed"
  end
  if not headless and windows.frame
    and sharedPlannerInput == ToDo.RoutePlannerInputSnapshot.Get()
    and not ToDo.RoutePlannerInputSnapshot.staleReason then
    windows.frame.routeBuildPlannerInputs = sharedPlannerInput
    if not windows.frame.goalSearchSpellInputs then
      ToDo.RouteActionIntegration.TrackSearchSpellInputs(windows.frame, sharedPlannerInput)
    end
  end
  if capturePlannerInputs == true then
    ToDo._headlessRouteBuildStatus = "Planner inputs ready."
    return "planner-inputs-ready"
  end
  stops = ToDo.RouteSourceCache.Clone(
    preparedContext and preparedPlannerInputs.tasks or sharedPlannerInput.tasks)
  local function applyRouteItemSources(tasks)
    return ToDo.RouteSettings.ApplyQuestObjectiveSourceSelection(
      tasks, db and db.routeQuestItemSources,
      db and ToDo.RouteSettings.IsGenericHumanStarterProfile(
        db.offlineQuestPlanProfile)
        and { maxFarmingExpectedKills = 50 } or nil)
  end
  local selectedStops, itemSourceError = applyRouteItemSources(stops)
  if not selectedStops then
    SetNoRouteStatus("Could not apply route item-source settings: "
      .. tostring(itemSourceError))
    return "failed"
  end
  stops = selectedStops
  local selectedOptionalStops
  selectedOptionalStops, itemSourceError =
    applyRouteItemSources(optionalStops or {})
  if not selectedOptionalStops then
    SetNoRouteStatus("Could not apply optional route item-source settings: "
      .. tostring(itemSourceError))
    return "failed"
  end
  optionalStops = selectedOptionalStops
  if type(goalQuestDiscovery) == "table" then
    local conditionalStops
    conditionalStops, itemSourceError =
      applyRouteItemSources(goalQuestDiscovery.conditionalStops or {})
    if not conditionalStops then
      SetNoRouteStatus("Could not apply conditional route item-source settings: "
        .. tostring(itemSourceError))
      return "failed"
    end
    goalQuestDiscovery.conditionalStops = conditionalStops
    local createDiscoverStops = goalQuestDiscovery.createDiscoverStops
    if type(createDiscoverStops) == "function" then
      goalQuestDiscovery.createDiscoverStops = function()
        local discoverStops = createDiscoverStops()
        if type(discoverStops) ~= "function" then return discoverStops end
        return function(...)
          local discovered, availability, reason = discoverStops(...)
          if type(discovered) == "table" then
            discovered, reason = applyRouteItemSources(discovered)
            if not discovered then return nil, availability, reason end
          end
          return discovered, availability, reason
        end
      end
    end
  end

  if goalSearchEnabled and mappingPreflight.status == "blocked" then
    if headless then
      ToDo._headlessRouteBuildStatus = mappingPreflightMessage
    else
      RouteBuildLog("Route preflight", mappingPreflightMessage)
      SetStatus(mappingPreflightMessage)
    end
    return "failed"
  end

  if headless and type(ToDo._routeCandidatePreview) == "table" then
    local preview = ToDo._routeCandidatePreview
    local previewResult = { candidates = {}, selectedPath = {} }
    if not goalSearchEnabled then
      previewResult.error = "An active goal plan is required to preview planner branches."
    elseif not goalState.simulationReady then
      previewResult.error = goalState.captureWarning
        or "The current player state could not be hydrated for goal simulation."
    elseif goalEvaluation.complete then
      previewResult.complete = true
      previewResult.state = ToDo.ActionState.Create(goalState)
    else
      local origin = playerPoint
      if not origin then
        local positionOK, position = pcall(ToDo.WorldContext.Player)
        if not positionOK or not HasWorldPoint(position) then
          previewResult.error = "Could not read the player's route position: "
            .. tostring(positionOK and position or position)
        else
          origin = position
        end
      end
      if origin then
        local previewTravelTime, travelError, unusedWalkingTime,
          unusedTravelPath, unusedHubMatrixMs, closestStopPoint,
          travelTimeForState, closestStopPointForState,
          distanceSpeedCeiling, fastestCrossContinentTransitSeconds,
          walkTravelBound =
          BuildRouteTravelTimeModel(type(goalState) == "table" and {
            nodes = goalState.flightPathStatuses,
            knownFlightPaths = goalState.knownFlightPaths,
          } or nil)
        if not previewTravelTime then
          previewResult.travelModelError = tostring(
            travelError or "the travel model is unavailable.")
          previewTravelTime = function()
            return UNREACHABLE_TRAVEL_TIME
          end
        end
        local hearthstoneAvailable = ToDo.HearthstoneAvailability.IsReady(
          db and db.hearthstoneDestination)
        local _, searchInfo, searchError = ToDo.GoalPlanner.SearchRoute(
          ToDo.RouteSourceCache.Clone(stops), goalPlan, goalState, origin,
          previewTravelTime, {
            candidatePreview = true,
            candidatePreviewPrefix = preview.prefix or {},
            rankingTravelWeight = 1.1,
                searchAlgorithm = "depthFirst",
            initialXPState = initialXPState,
            initialDiscoveryWarning = goalQuestDiscovery
              and goalQuestDiscovery.initialWarning,
            initialAvailability = goalQuestDiscovery
              and goalQuestDiscovery.initialAvailability,
            discoverStops = goalQuestDiscovery
              and goalQuestDiscovery.createDiscoverStops
              and goalQuestDiscovery.createDiscoverStops(),
            hearthstoneAvailable = hearthstoneAvailable,
            hearthstoneDestination = db and db.hearthstoneDestination,
            closestStopPoint = closestStopPoint,
            travelTimeForState = travelTimeForState,
            closestStopPointForState = closestStopPointForState,
            distanceSpeedCeiling = distanceSpeedCeiling,
            fastestCrossContinentTransitSeconds =
              fastestCrossContinentTransitSeconds,
            walkTravelBound = walkTravelBound,
            requireAllTasks = allTasksTarget,
            getXPGrindAction = provideXPGrind
              and ToDo.GoalXPGrind and ToDo.QuestRoute.XPGrindAction or nil,
          })
        if searchInfo and type(searchInfo.candidatePreview) == "table" then
          local travelModelError = previewResult.travelModelError
          previewResult = searchInfo.candidatePreview
          previewResult.travelModelError = travelModelError
          previewResult.searchInfo = {
            expandedStates = searchInfo.expandedStates,
            candidateCount = searchInfo.candidateCount,
            discoveredQuestCount = searchInfo.discoveredQuestCount,
            discoveryWarning = searchInfo.discoveryWarning,
            unestimatedCandidateCount = searchInfo.unestimatedCandidateCount,
            unestimatedCandidateWarning = searchInfo.unestimatedCandidateWarning,
          }
        else
          previewResult.error = searchError
            or "The goal planner could not produce the requested candidate preview."
        end
      end
    end
    ToDo._routeCandidatePreviewResult = previewResult
    ToDo._headlessRouteBuildStatus = previewResult.error or "Planner candidates ready."
    return "candidate-preview"
  end
  if #stops > 0 then
    routePlanningInputSignature =
      ToDo.RouteEventTraceState.RoutePlanningInputSignature({
        origin = playerPoint,
        routeObjective = ToDo.RouteObjective.Normalize(effectiveRouteObjective),
        hearthstoneDestination = db and db.hearthstoneDestination,
        xpState = initialXPState,
      })
  end
  local comparisonStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
  local routeDecision, routeDecisionReason
  if goalSearchEnabled then
    routeDecision, routeDecisionReason = "rebuild",
      allTasksTarget and "all selected tasks" or "active goal plan"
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
    if windows.frame then windows.frame:Render() end
    SetStatus("Task sources and route inputs are unchanged. Keeping the current route.")
    return "unchanged"
  end
  ToDo.RouteEventTraceState.RecordBuildTiming("compareMs", comparisonStartedAt)
  if #stops == 0 then
    unmappedGroups = candidateUnmappedGroups
    routeSteps = {}
    activeStepIndex = nil
    routeTravelTime = nil
    ToDo.RouteOrdering.TravelPath = nil
    ToDo.RouteOrdering.TravelLegCache = nil
    ToDo.RouteOrdering.TaskEdges = nil
    mapWiseRouteGeneration = mapWiseRouteGeneration + 1
    local displayWarning
    if not headless then
      if windows.frame then windows.frame:Render() end
      local _, warning = ClearToDoRouteDisplays()
      displayWarning = warning
    end
    local message
    if skillWarning or flightWarning or availableQuestWarning then
      local warnings = {}
      if skillWarning then warnings[#warnings + 1] = skillWarning end
      if flightWarning then warnings[#warnings + 1] = flightWarning end
      if availableQuestWarning then warnings[#warnings + 1] = availableQuestWarning end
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
      message = "No currently available route tasks support the level target. "
        .. "Enable the matching goal filters; newly eligible quests are discovered "
        .. "after simulated hand-ins and level-ups."
    end
    if goalState.captureWarning then
      message = message .. " Plan-target state warning: " .. goalState.captureWarning
    end
    local filterSummary = QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown,
      pvpUnclassified, bookQuestUnclassified)
    if filterSummary ~= "" then message = message .. " " .. filterSummary end
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    if headless then ToDo._headlessRouteBuildStatus = message
    else SetStatus(message) end
    return "cleared"
  end

  mapWiseRouteGeneration = mapWiseRouteGeneration + 1
  if not headless then
    ToDo.RouteProgress.ShowStages(goalSearchEnabled)
    if windows.frame then windows.frame:Render() end
    YieldRouteBuild(mappingPreflightMessage)
  end

  if not headless then
    RouteBuildLog("Route rebuild", string.format(
      "Started (reason=%s; trigger=%s; generation=%d).",
      tostring(routeDecisionReason), tostring(trigger or "Manual build"), buildGeneration))
  end
  local usedTwoOpt, orderingError, routeWalkingTime, localTravelPath
  local routeProgressKey = RouteProgressKey
  local function preserveRouteProgress(candidate, selectFirst)
    local currentByKey = {}
    for _, step in ipairs(routeSteps or {}) do
      local key = routeProgressKey(step)
      if key then currentByKey[key] = step end
    end
    local previousActiveKey = routeProgressKey(routeSteps[activeStepIndex])
    local nextActiveIndex
    for index, step in ipairs(candidate) do
      local key = routeProgressKey(step)
      ToDo.RouteBuildLifecycle.CopyRouteProgress(step, key and currentByKey[key])
      if previousActiveKey and key == previousActiveKey then
        nextActiveIndex = index
      end
    end
    if not nextActiveIndex and selectFirst and #candidate > 0 then
      nextActiveIndex = 1
    end
    return candidate, nextActiveIndex
  end
  local function publishRouteIncumbent(candidate)
    if headless then return end
    local candidateCopy = ToDo.RouteSourceCache.CloneRoute(candidate)
    routeSteps, activeStepIndex = preserveRouteProgress(candidateCopy, true)
    routeSteps.routePlanningInputSignature = routePlanningInputSignature
    routeSteps.routeBuildProvisional = true
    routeSteps.routeBuildPhase = "ordering"
    local estimatedSeconds = Number(candidate.estimatedTotalSeconds)
      and candidate.estimatedTotalSeconds or candidate.estimatedTravelSeconds
    local estimateText = Number(estimatedSeconds)
      and string.format(" (estimated %.0f seconds total)", estimatedSeconds) or ""
    RouteBuildLog("Route incumbent", string.format(
      "ROUTE ORDERING PREVIEW: complete route for %d tasks%s; route refinement continues.",
      #candidate, estimateText))
    local status = string.format(
      "ROUTE ORDERING: %d tasks; refining the route order...", #routeSteps)
    RememberRouteForBuildRecovery()
    RenderOpenWindows()
    SetStatus(status)
    return status
  end
  local routeDistanceSpeedCeiling
  local routeFastestCrossContinentTransitSeconds
  local routeWalkTravelBound
  local routeTravelTimeForState, routeClosestStopPoint, routeClosestStopPointForState
  local searchTravelTime
  local flightProfile = type(goalState) == "table" and {
      nodes = goalState.flightPathStatuses,
      knownFlightPaths = goalState.knownFlightPaths,
    } or nil
  if goalSearchEnabled then
    YieldRouteBuild("Building the transport-aware travel-time model...")
    local hubMatrixMs
    searchTravelTime, orderingError, routeWalkingTime, localTravelPath,
      hubMatrixMs, routeClosestStopPoint, routeTravelTimeForState,
      routeClosestStopPointForState, routeDistanceSpeedCeiling,
      routeFastestCrossContinentTransitSeconds, routeWalkTravelBound =
      BuildRouteTravelTimeModel(flightProfile)
    if not searchTravelTime then
      return goalSearchFailed("Travel-time model failed: " .. tostring(orderingError))
    end
    searchTravelTime = ToDo.DungeonTravel.Wrap(searchTravelTime)
    routeTravelTimeForState = ToDo.DungeonTravel.Wrap(routeTravelTimeForState)
  else
    YieldRouteBuild(string.format("Optimizing order for %d route stops...", #stops))
    local orderStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    local orderedRoute
    orderedRoute, usedTwoOpt, routeTravelTime, orderingError, routeWalkingTime, localTravelPath,
      routeTravelTimeForState, routeClosestStopPointForState,
      routeDistanceSpeedCeiling, routeFastestCrossContinentTransitSeconds,
      routeWalkTravelBound =
      OrderStops(stops, playerPoint, nil, nil, nil, nil, nil, nil,
        effectiveRouteObjective, initialXPState,
        not headless and publishRouteIncumbent or nil, flightProfile)
    if orderedRoute then
      routeSteps, activeStepIndex = preserveRouteProgress(orderedRoute, false)
      if not headless then ToDo.RouteActionIntegration.PinTimedQuestSteps() end
    else
      SetNoRouteStatus("Route ordering failed: " .. tostring(orderingError))
      return "failed"
    end
    ToDo.RouteEventTraceState.RecordBuildTiming("orderMs", orderStartedAt)
    ToDo.RouteOrdering.TravelPath = localTravelPath
    ToDo.RouteOrdering.TravelLegCache = nil
    ToDo._routeBuildDiagnostics.orderedTaskCount = #routeSteps
    ToDo._routeBuildDiagnostics.orderedObjectiveTaskCount =
      CountStopsOfKind(routeSteps, "objective") + CountStopsOfKind(routeSteps, "dungeonEntry")
  end
  local goalSearchInfo
  if goalSearchEnabled then
    local confirmation = ToDo.RouteActionConfirmation
    local removeBlacklisted = type(confirmation) == "table"
      and confirmation.RemoveRouteTasks or function(steps) return steps end
    -- A quest can be blacklisted while the inputs are being prepared.
    local searchRoute = ToDo.RouteSourceCache.Clone(removeBlacklisted(stops, BlacklistedTask))
    searchRoute.hearthstoneAvailable = ToDo.HearthstoneAvailability.IsReady(
      db and db.hearthstoneDestination) == true
    searchRoute.hearthstoneDestination = searchRoute.hearthstoneAvailable
      and db.hearthstoneDestination or nil
    local completedSearchRouteKeys = {}
    local goalRoutePublished = false
    local goalSearchBestEstimatedSeconds
    local goalPublishedBestSeconds
    local function markSearchSnapshotChanged(searchInfo)
      local staleInfo = {}
      for key, value in pairs(searchInfo or {}) do staleInfo[key] = value end
      staleInfo.status = "stale"
      staleInfo.exact = false
      staleInfo.snapshotChanged = true
      goalSearchInfo = staleInfo
      routeSteps.goalSearch = staleInfo
      routeSteps.goalSearchSnapshotChanged = true
      goalRoutePublished = true
    end
    -- Publishing clones and re-renders the whole route, so improvements found
    -- mid-search are shown at most once per interval. The first route, the
    -- first goal-complete route and the final route are shown immediately.
    local GOAL_PUBLISH_INTERVAL_MS = 5000
    local goalPublishedAt, goalPublishedPartial, pendingGoalCandidate
    local goalSearchPublicationYieldRequested = false
    local function publishGoalCandidate(
        candidate, searchInfo, final, keepPending, deferRouteBuildYield)
      if not keepPending then pendingGoalCandidate = nil end
      if headless or windows.frame.goalSearchSnapshotChanged then return false end
      local liveContext, liveEvaluation
      if windows.frame.goalSearchLiveProgress then
        local inputs = ToDo.RoutePlannerInputSnapshot
        local snapshot = inputs.Get()
        liveContext = type(snapshot) == "table" and snapshot.planningContext
        local liveState = type(liveContext) == "table" and liveContext.goalState
        if inputs.staleReason or snapshot ~= windows.frame.goalSearchLiveInputs
          or type(liveState) ~= "table" then
          return false, "The current planner snapshot is unavailable."
        end
        local positionOK, currentPoint = pcall(ToDo.WorldContext.Player)
        if not positionOK or not HasWorldPoint(currentPoint) then
          return false, "The current player position is unavailable."
        end
        local freshByKey = {}
        for _, list in ipairs({ snapshot.tasks or {}, snapshot.optionalTasks or {},
          liveContext.conditionalTasks or {} }) do
          for _, task in ipairs(list) do
            if task.routeKey and not freshByKey[task.routeKey] then
              freshByKey[task.routeKey] = task
            end
          end
        end
        local currentTasks = removeBlacklisted(snapshot.tasks or {}, BlacklistedTask)
        local currentConditional = removeBlacklisted(
          liveContext.conditionalTasks or {}, BlacklistedTask)
        local catalogTasks = {}
        for _, task in ipairs(currentTasks) do catalogTasks[#catalogTasks + 1] = task end
        for _, task in ipairs(currentConditional) do catalogTasks[#catalogTasks + 1] = task end
        for _, task in ipairs(candidate) do catalogTasks[#catalogTasks + 1] = task end
        local actionContext = ToDo.GoalActionProvider.CreateContext(catalogTasks)
        local remaining = {}
        for key, value in pairs(candidate) do
          if type(key) ~= "number" then remaining[key] = value end
        end
        for _, task in ipairs(candidate) do
          local fresh = freshByKey[task.routeKey]
          local satisfied = ToDo.GoalActionProvider.IsStopSatisfied(
            fresh or task, liveState, actionContext)
          if satisfied and task.inventoryRequired then
            satisfied = ToDo.GoalActionProvider.IsStopSatisfied(task, liveState, actionContext)
          end
          if not satisfied then
            if not fresh and (task.kind == "availableQuest"
              or task.kind == "objective" or task.kind == "turnin") then
              return false, "Quest task " .. tostring(task.routeKey)
                .. " is not present in the current planning inputs."
            end
            local copy = {}
            for key, value in pairs(fresh or task) do copy[key] = value end
            if fresh and fresh.noLocation ~= true and type(task.point) == "table" then
              local chosen
              local choices = {
                fresh.routeCandidates or {},
                fresh.points or {},
              }
              if fresh.point then choices[#choices + 1] = { fresh.point } end
              for _, pointList in ipairs(choices) do
                for _, point in ipairs(pointList) do
                  if type(point) == "table"
                    and point.c == task.point.c and point.x == task.point.x
                    and point.y == task.point.y
                    and point.recordID == task.point.recordID
                    and point.itemSourceCategory == task.point.itemSourceCategory then
                    chosen = point
                    break
                  end
                end
                if chosen then break end
              end
              if not chosen then
                return false, "The selected location for " .. tostring(task.routeKey)
                  .. " is not present in the current planning inputs."
              end
              copy.point = chosen
            else
              copy.point = task.point
            end
            copy.hearthstoneBefore = task.hearthstoneBefore
            remaining[#remaining + 1] = copy
          end
        end
        candidate = remaining
        local discovery = liveContext.discovery
        local availability = discovery and discovery.initialAvailability
        local discover = discovery and type(discovery.createDiscoverStops) == "function"
          and discovery.createDiscoverStops(liveState, availability) or nil
        local revision = inputs.revision
        local validationSliceAt = ToDo.Ports.NowMilliseconds()
        local validated, validationError, evaluation, goalReached =
          ToDo.GoalPlanner.ValidateRoute(candidate, goalPlan, liveState, currentPoint,
            searchTravelTime, {
              tasks = currentTasks,
              conditionalTasks = currentConditional,
              initialXPState = liveContext.initialXPState,
              initialAvailability = availability,
              discoverStops = discover,
              requireAllTasks = allTasksTarget,
              questPickupLevelGates =
                ToDo.RouteSettings.NormalizeQuestPickupLevelGates(
                  db and db.questPickupLevelGates),
              questPickupWindowLevels =
                ToDo.RouteSettings.NormalizeQuestPickupWindowLevels(
                  db and db.questPickupWindowLevels),
              partial = searchInfo and searchInfo.partial == true,
              hearthstoneAvailable = searchRoute.hearthstoneAvailable,
              hearthstoneDestination = searchRoute.hearthstoneDestination,
              travelTimeForState = routeTravelTimeForState,
              onWork = function()
                if ToDo.Ports.NowMilliseconds() - validationSliceAt
                  >= ToDo.RouteSettings.NormalizeIncrementalWorkBudgetMS(
                    db and db.taskListOrderingWorkBudgetMS) then
                  if not deferRouteBuildYield then
                    YieldRouteBuild("Validating route against current progress...")
                  end
                  validationSliceAt = ToDo.Ports.NowMilliseconds()
                end
                if inputs.revision ~= revision or inputs.staleReason
                  or windows.frame.goalSearchSnapshotChanged
                  or windows.frame.routeBuildCancelRequested
                  or windows.frame.goalSearchCancelRequested then
                  return false, "Character state changed during route validation."
                end
                return true
              end,
            })
        if not validated then
          RouteBuildLog("Route validation", tostring(validationError))
          return false, validationError
        end
        candidate, liveEvaluation = validated, evaluation
        local updatedInfo = {}
        for key, value in pairs(searchInfo or {}) do updatedInfo[key] = value end
        updatedInfo.exact = false
        updatedInfo.approximate = true
        updatedInfo.validationPending = nil
        if goalReached then updatedInfo.partial = nil end
        updatedInfo.status = updatedInfo.partial and "partial" or "bestFound"
        updatedInfo.bestEstimatedSeconds = validated.estimatedTotalSeconds
        updatedInfo.estimatedSeconds = validated.estimatedTotalSeconds
        searchInfo = updatedInfo
      end
      local candidateSeconds = tonumber(searchInfo
        and searchInfo.bestEstimatedSeconds)
      if goalPublishedBestSeconds and not keepPending
        and (searchInfo and searchInfo.partial == true
          or not candidateSeconds or candidateSeconds >= goalPublishedBestSeconds) then
        if final then
          local retainedInfo = {}
          for key, value in pairs(routeSteps.goalSearch or {}) do
            retainedInfo[key] = value
          end
          retainedInfo.publishedBestRoutePreserved = true
          retainedInfo.searchFinished = true
          retainedInfo.searchStatus = searchInfo and searchInfo.status
          retainedInfo.searchExact = searchInfo and searchInfo.exact == true
          retainedInfo.searchBestEstimatedSeconds = candidateSeconds
          retainedInfo.status = "bestFound"
          retainedInfo.exact = false
          retainedInfo.partial = nil
          retainedInfo.bestEstimatedSeconds = goalPublishedBestSeconds
          retainedInfo.estimatedSeconds = goalPublishedBestSeconds
          routeSteps.goalSearch = retainedInfo
          routeSteps.goalReached = true
          routeSteps.routeBuildPhase = nil
          routeSteps.routeBuildProvisional = nil
          routeSteps.routeBuildGoalUnverified = nil
          goalSearchInfo = retainedInfo
          searchInfo = retainedInfo
          RouteBuildLog("Route incumbent", string.format(
            "Kept the validated best route (%.1f estimated minutes); search found no improvement.",
            goalPublishedBestSeconds / 60))
          SetStatus(string.format(
            "Kept the validated best route (%.1f estimated minutes); search found no improvement.",
            goalPublishedBestSeconds / 60))
          RenderOpenWindows()
        end
        return true
      end
      local publishStartedAt = ToDo.Ports.NowMilliseconds()
      ToDo.RouteProgress.FinishStages()
      goalPublishedAt = ToDo.Ports.NowMilliseconds()
      local isPartial = searchInfo and searchInfo.partial == true
      goalPublishedPartial = isPartial
      local estimatedSeconds = tonumber(searchInfo
        and searchInfo.bestEstimatedSeconds)

      local currentByKey = {}
      for _, step in ipairs(routeSteps) do
        local key = routeProgressKey(step)
        if key then currentByKey[key] = step end
      end
      local function completedLive(step)
        return step.objectiveSatisfied == true and step.heldItemsCovered ~= true
      end
      for key, step in pairs(currentByKey) do
        if completedLive(step) then
          completedSearchRouteKeys[key] = true
        end
      end

      local previousActiveStep = routeSteps[activeStepIndex]
      local previousActiveKey = routeProgressKey(previousActiveStep)
      local candidateCopy = ToDo.RouteSourceCache.CloneRoute(candidate)
      local refreshed = {}
      for key, value in pairs(candidateCopy) do
        if type(key) ~= "number" then refreshed[key] = value end
      end
      for _, step in ipairs(candidateCopy) do
        local key = routeProgressKey(step)
        local liveStep = key and currentByKey[key]
        if liveStep and completedLive(liveStep) then
          completedSearchRouteKeys[key] = true
        end
        if not (key and completedSearchRouteKeys[key]) then
          ToDo.RouteBuildLifecycle.CopyRouteProgress(step, liveStep)
          refreshed[#refreshed + 1] = step
        end
      end
      routeSteps = refreshed
      routeSteps.goalSearch = searchInfo
      goalSearchBestEstimatedSeconds = estimatedSeconds
        or goalSearchBestEstimatedSeconds
      if goalPublishedBestSeconds and estimatedSeconds then
        goalPublishedBestSeconds = estimatedSeconds
      end
      routeSteps.goalEvaluation = liveEvaluation or goalEvaluation
      routeSteps.goalReached = not isPartial
      routeSteps.goalCaptureWarning = goalState.captureWarning
      routeSteps.routePlanningInputSignature = routePlanningInputSignature
      routeSteps.routeBuildProvisional = not final
      routeSteps.routeBuildGoalUnverified = nil
      unmappedGroups = candidateUnmappedGroups
      routeTravelTime = searchTravelTime
      ToDo.RouteOrdering.TravelPath = localTravelPath
      ToDo.RouteOrdering.TravelLegCache = nil
      if final then
        routeSteps.routeBuildPhase = nil
      else
        routeSteps.routeBuildPhase = isPartial and "improvingPartial" or "improving"
      end
      goalRoutePublished = true

      activeStepIndex = nil
      if previousActiveKey then
        for index, step in ipairs(routeSteps) do
          if routeProgressKey(step) == previousActiveKey then
            activeStepIndex = index
            break
          end
        end
      end
      if not activeStepIndex and #routeSteps > 0 then activeStepIndex = 1 end
      ToDo.RouteActionIntegration.PinTimedQuestSteps()
      ToDo.RouteActionIntegration.UpdateQuestCapacityAdvice(routeSteps)
      local recoveryState = RememberRouteForBuildRecovery()
        and windows.frame.routeBuildLastVisibleRouteState
      ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
        routeSteps, routeTravelTime, db and db.hearthstoneDestination)
      if windows.frame then
        windows.frame.goalSearchHasIncumbent = true
        -- Both recovery snapshots are read-only until a restore clones them.
        windows.frame.goalSearchLastVerifiedRoute = recoveryState
          and recoveryState.routeSteps
          or ToDo.RouteSourceCache.CloneRoute(routeSteps)
        windows.frame.goalSearchLastVerifiedUnmappedGroups = recoveryState
          and recoveryState.unmappedGroups
          or ToDo.RouteSourceCache.CloneRoute(unmappedGroups)
        windows.frame.goalSearchLastVerifiedActiveStepIndex = activeStepIndex
        windows.frame.goalSearchLastVerifiedTravelTime = routeTravelTime
      end
      RenderOpenWindows()
      if final and liveContext then
        goalState = liveContext.goalState
        initialXPState = liveContext.initialXPState
        goalEvaluation = liveEvaluation
      end
      if not final then
        RouteBuildLog("Route incumbent", string.format(
          "BEST SO FAR: %s route for %s (estimated %.1f minutes); search continues.",
          isPartial and "simulated partial" or "verified goal",
          not isPartial and searchInfo.taskSearch == true
              and tonumber(searchInfo.requiredTaskCount)
            and (tostring(searchInfo.requiredTaskCount) .. " required tasks")
            or (tostring(#routeSteps) .. " tasks"),
          (tonumber(searchInfo.bestEstimatedSeconds) or 0) / 60))
      end
      local status
      if isPartial then
        status = string.format(final
          and "Partial route ready (%.1f estimated minutes); the goal is not reached."
          or "Partial route found; searching for a goal-complete route. Estimated time: %.1f minutes.",
          (tonumber(searchInfo.bestEstimatedSeconds) or 0) / 60)
      elseif final and searchInfo.exact then
        status = string.format(
          "Found best solution: proven optimal (%.1f estimated minutes total).",
          (tonumber(searchInfo.bestEstimatedSeconds) or 0) / 60)
      elseif final then
        status = string.format(
          "Found best solution (%.1f estimated minutes total); optimality was not proven.",
          (tonumber(searchInfo.bestEstimatedSeconds) or 0) / 60)
      else
        status = string.format(
          "Goal-complete route found; searching for a faster route. Current best: %.1f estimated minutes.",
          (tonumber(searchInfo.bestEstimatedSeconds) or 0) / 60)
      end
      if searchInfo and searchInfo.approximate then
        status = status .. " Validated against current progress; optimization is approximate."
      end
      SetStatus(status)
      local timing = windows.frame.goalSearchTiming
      if timing and not timing.finishedAt then
        timing.publishMs = timing.publishMs
          + math.max(0, ToDo.Ports.NowMilliseconds() - publishStartedAt)
        timing.publications = timing.publications + 1
      end
      if not final and not isPartial and not windows.frame.routeBuildFirstSolutionFound then
        windows.frame.routeBuildFirstSolutionFound = true
      end
      if not final and not deferRouteBuildYield then YieldRouteBuild(status) end
      return true
    end
    if not headless then
      local maximumBranchDepth = ToDo.GoalPlanner.MaximumBranchDepth(
        searchRoute,
        goalQuestDiscovery and goalQuestDiscovery.conditionalStops,
        initialXPState,
        provideXPGrind and ToDo.GoalXPGrind
          and ToDo.QuestRoute.XPGrindAction,
        goalQuestDiscovery
          and type(goalQuestDiscovery.createDiscoverStops) == "function",
        nil)
      ToDo.RouteProgress.SetGoalSearch({
        currentBranchDepth = 0,
        maximumBranchDepth = maximumBranchDepth,
        completedGoals = 0,
        goalCount = #(goalPlan.goals or {}),
        expandedStates = 0,
      })
      RenderOpenWindows()
      YieldRouteBuild("Searching for a goal-complete route...")
    end
    local goalSearchStartedAt =
      not headless and ToDo.Ports.NowMilliseconds() or 0
    if not headless then
      windows.frame.goalSearchTiming = {
        startedAt = goalSearchStartedAt, sliceStartedAt = goalSearchStartedAt,
        lastReportAt = goalSearchStartedAt,
        activeMs = 0, waitMs = 0, pausedMs = 0, publishMs = 0, maxSliceMs = 0,
        yields = 0, publications = 0, expandedStates = 0,
      }
    end
    local headlessSearchWork = 0
    local goalSearchProgressMessage = "Searching for a goal-complete route..."
    local function goalCandidateReadyToPublish(now)
      local pending = pendingGoalCandidate
      if not pending then return false end
      local searchInfo = pending[2]
      local reachesGoal = goalPublishedPartial
        and not (searchInfo and searchInfo.partial == true)
      return not goalPublishedAt or reachesGoal
        or now - goalPublishedAt >= GOAL_PUBLISH_INTERVAL_MS
    end
    local function offerGoalCandidate(candidate, searchInfo)
      if headless then return false end
      pendingGoalCandidate = { candidate, searchInfo }
      if goalCandidateReadyToPublish(ToDo.Ports.NowMilliseconds()) then
        local published = publishGoalCandidate(
          candidate, searchInfo, false, false, true)
        if published then
          goalSearchPublicationYieldRequested = true
          return true
        end
      end
      return false
    end
    local function flushGoalCandidate(deferRouteBuildYield, force)
      local pending = pendingGoalCandidate
      if pending and (force or goalCandidateReadyToPublish(
          ToDo.Ports.NowMilliseconds())) then
        publishGoalCandidate(
          pending[1], pending[2], false, false, deferRouteBuildYield)
      end
    end
    local preferredRouteKeys
    if not headless and allTasksTarget
      and type(ToDo.BestRouteTemplate) == "table" then
      local templateCandidate, templateStats, templateError =
        ToDo.BestRouteTemplate.Reconcile(ToDo.BestRouteData, searchRoute)
      if templateError then
        RouteBuildLog("Best-route template", templateError)
      elseif templateCandidate then
        preferredRouteKeys = {}
        for _, task in ipairs(templateCandidate) do
          if type(task.routeKey) == "string" then
            preferredRouteKeys[#preferredRouteKeys + 1] = task.routeKey
          end
        end
        if templateStats.missingSelectedPointSteps > 0 then
          RouteBuildLog("Best-route template", string.format(
            "Saved order will guide search, but its incumbent was not published: "
              .. "%d location-required step(s) lack a selected route point.",
            templateStats.missingSelectedPointSteps))
        else
          local savedBest = ToDo.BestRouteData.best
          local published, publishError = publishGoalCandidate(templateCandidate, {
            status = "bestFound",
            exact = false,
            bestEstimatedSeconds = savedBest.costSeconds,
          }, false)
          if published then
            goalPublishedBestSeconds = goalSearchBestEstimatedSeconds
            RouteBuildLog("Best-route template", string.format(
              "Validated %d of %d saved steps against current tasks; appended %d current-only steps.",
              templateStats.matchedSteps, templateStats.savedSteps,
              templateStats.currentOnlySteps))
          elseif publishError then
            RouteBuildLog("Best-route template",
              "Candidate was not published: " .. tostring(publishError))
          end
        end
      end
    end
    if not headless then windows.frame.goalSearchRevalidationReady = true end
    local searched, searchInfo, searchError = ToDo.GoalPlanner.SearchRouteWithExclusions(
      searchRoute, goalPlan, goalState, playerPoint, searchTravelTime,
      {
        allowUnknownSourceFallback = true,
        initialXPState = initialXPState,
        maxMemoizedStates = 50000,
        partialEveryDepth = 5,
        rankingTravelWeight = 1.1,
        searchAlgorithm = allTasksTarget
          and ToDo.RouteSettings.NormalizeSearchAlgorithm(db.searchAlgorithm)
          or "depthFirst",
        searchOrder = ToDo.RouteSettings.NormalizeSearchOrder(db.searchOrder),
        preferredRouteKeys = preferredRouteKeys,
        seedWithGreedy = allTasksTarget and db.seedWithGreedy == true,
        minimumImprovementSeconds = allTasksTarget
          and ToDo.RouteSettings.NormalizeMinimumImprovementSeconds(
            db.minimumImprovementSeconds) or 0,
        readyQuestDelayPenaltyWeight =
          ToDo.RouteSettings.NormalizeReadyQuestDelayPenaltyWeight(
            db.readyQuestDelayPenaltyWeight),
        requireAllTasks = allTasksTarget,
        taskTimeWeight = offlineQuestRoute and 0 or nil,
        strictQuestLevelTiers = offlineQuestRoute and allTasksTarget,
        questPickupLevelGates = allTasksTarget
          and ToDo.RouteSettings.NormalizeQuestPickupLevelGates(
            db.questPickupLevelGates) or false,
        questPickupWindowLevels =
          ToDo.RouteSettings.NormalizeQuestPickupWindowLevels(
            db.questPickupWindowLevels),
        initialIncumbent = offlineQuestRoute
          and db.offlineQuestPlanIncumbent or nil,
        questLevelForStop = offlineQuestRoute and function(stop, node)
          local questID = tonumber(stop.questID
            or stop.plannedForAvailableQuestID)
          if not questID then return nil end
          local playerLevel = type(node) == "table"
            and type(node.state) == "table" and node.state.level
            or goalState.level
          return QuestieDatabase().GetEffectiveQuestLevel(questID, playerLevel)
        end or nil,
        getXPGrindAction = not offlineQuestRoute and provideXPGrind
          and ToDo.GoalXPGrind and ToDo.QuestRoute.XPGrindAction or nil,
        initialDiscoveryWarning = goalQuestDiscovery
          and goalQuestDiscovery.initialWarning,
        potentialStops = goalQuestDiscovery
          and goalQuestDiscovery.conditionalStops,
        hearthstoneAvailable = searchRoute.hearthstoneAvailable,
        hearthstoneDestination = searchRoute.hearthstoneDestination,
        closestStopPoint = routeClosestStopPoint,
        travelTimeForState = routeTravelTimeForState,
        closestStopPointForState = routeClosestStopPointForState,
        distanceSpeedCeiling = routeDistanceSpeedCeiling,
        fastestCrossContinentTransitSeconds =
          routeFastestCrossContinentTransitSeconds,
        walkTravelBound = routeWalkTravelBound,
        initialAvailability = goalQuestDiscovery
          and goalQuestDiscovery.initialAvailability,
        createDiscoverStops = goalQuestDiscovery
          and goalQuestDiscovery.createDiscoverStops,
        removeExcluded = function(stops)
          return (removeBlacklisted(stops, BlacklistedTask))
        end,
        exclusionRevision = function() return blacklistRevision end,
        onExclusionRestart = function()
          goalSearchStartedAt = not headless and ToDo.Ports.NowMilliseconds() or 0
          goalSearchBestEstimatedSeconds = nil
          goalPublishedBestSeconds = nil
          goalPublishedAt, pendingGoalCandidate = nil, nil
          goalSearchProgressMessage =
            "Blacklist changed; searching again without the blacklisted tasks..."
          if not headless then
            windows.frame.routeBuildFirstSolutionFound = false
            SetStatus(goalSearchProgressMessage)
          end
        end,
        onSearchEvent = searchEventCallback,
        onProgress = function(expanded, metrics)
          if not headless then
            windows.frame.goalSearchTiming.expandedStates = expanded
            ToDo.RouteProgress.SetGoalSearch(metrics)
          end
          local hasIncumbent = goalRoutePublished
            or (windows.frame and windows.frame.goalSearchHasIncumbent == true)
            or routeSteps.routeBuildPhase == "improving"
          goalSearchProgressMessage =
            ToDo.RouteProgress.FormatGoalSearchStatus(
              expanded, metrics, hasIncumbent,
              goalSearchBestEstimatedSeconds,
              routeSteps.goalSearch and routeSteps.goalSearch.partial)
          if not headless then SetStatus(goalSearchProgressMessage) end
        end,
        onDeadEnd = not headless and function(deadEnd)
          local blocked = deadEnd.blockedTasks
          local fallbackEligible = false
          for _, task in ipairs(blocked) do
            if task.unknownSourceFallback == true then
              fallbackEligible = true
              break
            end
          end
          RouteBuildLog("Goal search dead end",
            (fallbackEligible
              and "WARNING: retrying with explicit unknown-source tasks. "
              or "ERROR: ") .. deadEnd.message)
          for position = 1, math.min(#blocked, DEAD_END_LOGGED_TASKS) do
            RouteBuildLog("Goal search dead end", string.format("%d/%d %s",
              position, #blocked, ToDo.GoalPlanner.FormatBlockedTask(blocked[position])))
          end
        end or nil,
        onUnknownSourceFallback = function(stops, attempt)
          if headless then return end
          local labels = {}
          for _, stop in ipairs(stops) do
            labels[#labels + 1] = stop.title
          end
          RouteBuildLog("Unknown source fallback", string.format(
            "Retry %d assumes acquisition for %s. These zero-travel steps are warnings, not verified sources.",
            attempt, table.concat(labels, "; ")))
        end,
        onSearchWork = function()
          if headless then
            if type(ToDo.RouteAnalysis.searchFinishCallback) == "function"
              and ToDo.RouteAnalysis.searchFinishCallback() then return true end
            headlessSearchWork = headlessSearchWork + 1
            if headlessSearchWork >= 50 then
              headlessSearchWork = 0
              return false, true
            end
            return false
          end
          if windows.frame.routeBuildCancelRequested then return true end
          local routeCandidatePublished = false
          if windows.frame.goalSearchNeedsRouteValidation then
            windows.frame.goalSearchNeedsRouteValidation = false
            if type(routeSteps.goalSearch) == "table" and #routeSteps > 0 then
              local validated, reason = publishGoalCandidate(
                routeSteps, routeSteps.goalSearch, false, true, true)
              routeCandidatePublished = validated == true
              if not validated and reason then
                RouteBuildLog("Route validation",
                  "The current route is awaiting a usable candidate: " .. tostring(reason))
              end
            end
          end
          if windows.frame.goalSearchStopRequested then return true end
          if windows.frame.routeBuildPauseRequested
            or goalSearchPublicationYieldRequested then
            goalSearchPublicationYieldRequested = false
            return false, true
          end
          local now = ToDo.Ports.NowMilliseconds()
          if routeCandidatePublished
            or now - windows.frame.goalSearchTiming.sliceStartedAt
              >= ToDo.RouteSettings.NormalizeIncrementalWorkBudgetMS(
                db and db.taskListOrderingWorkBudgetMS) then
            return false, true
          end
          return false
        end,
        onSearchYield = function()
          flushGoalCandidate(true)
          YieldRouteBuild(goalSearchProgressMessage)
        end,
        onSolution = offerGoalCandidate,
        onPartialSolution = offerGoalCandidate,
        shouldCancel = function()
          return not headless and windows.frame
            and (windows.frame.goalSearchCancelRequested == true
              or windows.frame.goalSearchSnapshotChanged == true
              or windows.frame.routeBuildCancelRequested == true)
        end,
      })
    if not headless then
      local timing = windows.frame.goalSearchTiming
      timing.finishedAt = ToDo.Ports.NowMilliseconds()
      if searchInfo and tonumber(searchInfo.totalExpandedStates
          or searchInfo.expandedStates) then
        timing.expandedStates = searchInfo.totalExpandedStates
          or searchInfo.expandedStates
      end
      if type(searchInfo) == "table" then
        local stopReason = searchInfo.terminationReason
          or searchInfo.firstSolutionOnly and "firstSolutionOnly"
          or searchInfo.exact and "searchSpaceExhausted"
          or "completedWithoutProof"
        timing.outcomeSummary = string.format(
          "; outcome=%s, exact=%s, candidates=%s, stop=%s",
          tostring(searchInfo.status or "unknown"),
          tostring(searchInfo.exact == true),
          tostring(searchInfo.candidateCount or "n/a"),
          tostring(stopReason))
      end
    end
    if not (searched and not (searchInfo and searchInfo.cancelled)) then
      flushGoalCandidate(false, true)
    end
    if searchInfo and searchInfo.cancelled then
      if headless then error(ToDo._routeBuildCancelledToken, 0) end
      if windows.frame.goalSearchRestartTrigger then return "cancelled" end
      if windows.frame.goalSearchSnapshotChanged then
        if windows.frame.goalSearchHasIncumbent then
          markSearchSnapshotChanged(searchInfo)
          return "stale"
        end
        SetStatus(
          "Your progress changed before the new route was ready. The current route was kept and will be updated shortly.")
        return "stale"
      end
      if windows.frame.goalSearchUserCancelled then
        if windows.frame.goalSearchHasIncumbent then
          if windows.frame.goalSearchLiveProgress
            and type(routeSteps.goalSearch) == "table" then
            routeSteps.goalSearch.exact = false
            routeSteps.goalSearch.cancelled = true
          else
            routeSteps.goalSearch = searchInfo
          end
          routeSteps.routeBuildProvisional = nil
          routeSteps.routeBuildGoalUnverified = nil
          routeSteps.routeBuildPhase = nil
        else
          SetStatus(
            "Goal search stopped before a goal-complete route was found.")
        end
      end
      return "cancelled"
    elseif searched then
      if not headless and (windows.frame.goalSearchHasIncumbent
        or windows.frame.goalSearchLiveProgress) then
        local published, validationError = publishGoalCandidate(searched, searchInfo, true)
        if not published and windows.frame.goalSearchLiveProgress then
          if windows.frame.goalSearchSnapshotChanged then
            return "stale"
          end
          if windows.frame.goalSearchCancelRequested
            or windows.frame.routeBuildCancelRequested then
            return "cancelled"
          end
          RouteBuildLog("Route validation",
            "The previous search could not produce a current route: "
              .. tostring(validationError or "the character changed during validation")
              .. ". Searching again from reconciled progress.")
          windows.frame.goalSearchSnapshotChanged = true
          windows.frame.routeBuildRestartAfterReconciliation = true
          return "stale"
        end
        local completedSearchInfo = searchInfo
        searchInfo = routeSteps.goalSearch or searchInfo
        if type(searchInfo) == "table" and type(completedSearchInfo) == "table" then
          for _, key in ipairs({
              "terminationReason", "terminationMessage",
              "expandedStates", "totalExpandedStates", "maxExpansions",
            }) do
            if completedSearchInfo[key] ~= nil then
              searchInfo[key] = completedSearchInfo[key]
            end
          end
        end
        if published and windows.frame.goalSearchLiveProgress
          and searchInfo and searchInfo.partial then
          RouteBuildLog("Route validation",
            "The previous search finished with a partial route; continuing from reconciled inputs.")
          windows.frame.goalSearchSnapshotChanged = true
          windows.frame.routeBuildRestartAfterReconciliation = true
          return "stale"
        end
      else
        routeSteps = searched
        unmappedGroups = candidateUnmappedGroups
        routeTravelTime = searchTravelTime
        ToDo.RouteOrdering.TravelPath = localTravelPath
        ToDo.RouteOrdering.TravelLegCache = nil
        if searchInfo and searchInfo.partial then
          routeSteps.routeBuildProvisional = nil
          routeSteps.routeBuildGoalUnverified = nil
          routeSteps.routeBuildPhase = nil
        end
      end
      if not headless and windows.frame.routeBuildStateUpdatedDuringBuild
        and type(searchInfo) == "table" then
        searchInfo.exact = false
        searchInfo.approximate = true
      end
      goalSearchInfo = searchInfo
    elseif searchInfo and searchInfo.status == "travelPreflightFailed" then
      local missing = searchInfo.unverifiedTravelTasks or {}
      for first = 1, #missing, 10 do
        local names = {}
        for index = first, math.min(first + 9, #missing) do
          names[#names + 1] = missing[index]
        end
        RouteBuildLog("Travel preflight", string.format(
          "Route not rebuilt (route data unavailable): unverified tasks %d-%d of %d: %s",
          first, first + #names - 1, #missing, table.concat(names, "; ")))
      end
      if goalRoutePublished then
        SetNoRouteStatus(tostring(searchError))
        return "failed"
      end
      return goalSearchFailed(tostring(searchError))
    elseif searchInfo and searchInfo.status == "deadEnd" then
      local failed = goalSearchFailed(tostring(searchError))
      if headless then routeSteps.goalSearch = searchInfo end
      return failed
    elseif not headless and windows.frame.goalSearchLiveProgress
      and not windows.frame.goalSearchSnapshotChanged
      and not windows.frame.goalSearchCancelRequested
      and not windows.frame.routeBuildCancelRequested then
      RouteBuildLog("Route validation",
        "The previous search found no route for current progress; searching again from reconciled inputs.")
      windows.frame.goalSearchSnapshotChanged = true
      windows.frame.routeBuildRestartAfterReconciliation = true
      return "stale"
    elseif searchInfo and searchInfo.status == "limit" then
      local limitMessage = tostring(searchError
        or "Goal-directed search reached its diagnostic limit.")
      return goalSearchFailed(limitMessage
        .. (searchInfo.discoveryWarning and (" " .. searchInfo.discoveryWarning) or ""))
    elseif searchInfo and searchInfo.status == "discoveryFailed" then
      return goalSearchFailed("Goal-directed quest discovery could not verify the level goal: "
        .. tostring(searchError or "Quest availability data is incomplete.")
        .. (searchInfo.discoveryWarning and (" " .. searchInfo.discoveryWarning) or ""))
    else
      return goalSearchFailed("Goal-directed search failed: "
        .. tostring(searchError or "No feasible task sequence was found.")
        .. (searchInfo and searchInfo.discoveryWarning
          and (" " .. searchInfo.discoveryWarning) or ""))
    end
  end
  -- Published search routes are trimmed too: publishing does not re-evaluate
  -- the goal, so this supplies the final goal evaluation.
  if goalSearchEnabled and not (goalSearchInfo and goalSearchInfo.unverified) then
    if allTasksTarget then
      routeSteps.goalReached = not (goalSearchInfo and goalSearchInfo.partial)
      routeSteps.goalSearch = goalSearchInfo or routeSteps.goalSearch
    else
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
  elseif goalSearchEnabled then
    routeSteps.goalSearch = goalSearchInfo or routeSteps.goalSearch
  end
  if not headless then ToDo.RouteActionIntegration.PinTimedQuestSteps() end
  routeSteps.routePlanningInputSignature = routePlanningInputSignature
  questCapacityWarning =
    ToDo.RouteActionIntegration.UpdateQuestCapacityAdvice(routeSteps)
  if #routeSteps == 0 then
    routeTravelTime = nil
    ToDo.RouteOrdering.TravelPath = nil
    local displayWarning
    if not headless then
      local _, warning = ClearToDoRouteDisplays()
      displayWarning = warning
      if windows.frame then windows.frame:Render() end
    end
    local message = "No routeable tasks were found."
    if unmappedCount > 0 then
      message = message .. string.format(
        " %d tasks remain unmapped; expand Unmapped Tasks for details.",
        unmappedCount)
    end
    for _, warning in ipairs({
      skillWarning, flightWarning, availableQuestWarning,
    }) do
      if warning then message = message .. " " .. warning end
    end
    if displayWarning and displayWarning ~= "" then message = message .. " " .. displayWarning end
    if headless then ToDo._headlessRouteBuildStatus = message
    else SetStatus(message) end
    return "cleared"
  end
  ToDo._routeBuildDiagnostics.finalRouteTaskCount = #routeSteps
  ToDo._routeBuildDiagnostics.finalRouteObjectiveTaskCount =
    CountStopsOfKind(routeSteps, "objective") + CountStopsOfKind(routeSteps, "dungeonEntry")
  ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
    routeSteps, routeTravelTime, db and db.hearthstoneDestination)
  local started, message = true, ""
  if not headless then
    windows.frame:Render()
    YieldRouteBuild("Activating route displays for the first task...")
    local routeDisplayStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    started, message = ToDo.Navigation.NavigateToTrackedTask()
    RouteBuildLog("Route display timing", string.format(
      "Initial navigation setup took %.1f ms (activated=%s).",
      math.max(0, ToDo.RouteEventTraceState.NowMilliseconds() - routeDisplayStartedAt),
      tostring(started == true)))
  end
  local objectiveCount, dungeonEntryCount, turnInCount, flightCount,
    availableQuestCount, classSkillCount = 0, 0, 0, 0, 0, 0
  local xpGrindCount = 0
  for _, step in ipairs(routeSteps) do
    if step.kind == "turnin" then turnInCount = turnInCount + 1
    elseif step.kind == "objective" then objectiveCount = objectiveCount + 1
    elseif step.kind == "dungeonEntry" then dungeonEntryCount = dungeonEntryCount + 1
    elseif step.kind == "flightPath" then flightCount = flightCount + 1
    elseif step.kind == "availableQuest" then availableQuestCount = availableQuestCount + 1
    elseif step.kind == "classSkill" then classSkillCount = classSkillCount + 1
    elseif step.kind == "xpGrind" then xpGrindCount = xpGrindCount + 1 end
  end
  if not started then message = message .. " The ordered objective list is still available below." end
  if started then
    local xpObjective = routeSteps.routeObjective
      == ToDo.RouteObjective.XP_PER_TRAVEL_TIME
    local ordering = usedTwoOpt and (xpObjective
        and "2-opt improved the estimated XP-per-time order."
        or "2-opt improved the estimated travel-time order.")
      or #routeSteps > ToDo.RouteOptimizer.TWO_OPT_STOP_LIMIT and (xpObjective
        and "Large list; using greedy order without XP-per-time improvement."
        or "Large list; using greedy travel-time order without 2-opt.")
      or xpObjective and "Using greedy order with XP-per-time improvement."
      or "Using greedy travel-time order."
    if goalSearchInfo then
      ordering = goalSearchInfo.unverified
        and "Showing the greedy ordering preview; goal search did not verify a route."
        or goalSearchInfo.partial
        and "Using a simulated partial route; the goal is not yet reached."
        or goalSearchInfo.exact
        and "Using exact branch-and-bound task planning."
        or "Using the best verified branch-and-bound task route found."
    end
    message = string.format("Built %d steps (%d objectives, %d dungeon entries, %d turn-ins, %d flight paths, %d available quests, %d class-skill tasks, %d XP-grind actions). %s %s Use Nav to route to a task.",
      #routeSteps, objectiveCount, dungeonEntryCount, turnInCount, flightCount, availableQuestCount,
      classSkillCount, xpGrindCount, ordering, message)
    if goalSearchInfo then
      if goalSearchInfo.approximate then
        message = message .. " Validated against current progress; optimization used an earlier snapshot and is approximate."
      end
      if goalSearchInfo.exact then
        message = message .. string.format(
          " Planner search proved the shortest estimated-time sequence among %d candidate tasks after exploring %d states.",
          goalSearchInfo.candidateCount or 0, goalSearchInfo.expandedStates or 0)
      elseif not goalSearchInfo.partial and not goalSearchInfo.unverified then
        message = message .. string.format(
          " Planner search found a verified sequence among %d candidate tasks after exploring %d states; optimality was not proven.",
          goalSearchInfo.candidateCount or 0, goalSearchInfo.expandedStates or 0)
      end
      if not goalSearchInfo.exact and (goalSearchInfo.discoveredQuestCount or 0) > 0 then
        message = message .. string.format(" It discovered %d newly eligible Questie quests.",
          goalSearchInfo.discoveredQuestCount)
      end
      if not goalSearchInfo.exact and not headless and goalSearchInfo.discoveryWarning then
        message = message .. " Questie discovery warning: "
          .. goalSearchInfo.discoveryWarning
      end
      if (goalSearchInfo.unestimatedCandidateCount or 0) > 0 then
        message = message .. string.format(
          " %d applicable action transition(s) lacked a usable cost estimate; optimality is not established.",
          goalSearchInfo.unestimatedCandidateCount)
      end
      if goalSearchInfo.limitMessage then
        message = message .. " " .. goalSearchInfo.limitMessage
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
  if goalSearchInfo and goalSearchInfo.partial then
    message = message .. " The goal is not reached by this partial route. Complete these steps and rebuild for the remaining tasks; optimality was not proven."
  end
  if partial then
    message = message .. " Some quests may be omitted; expand collapsed quest-log sections."
  end
  if unmappedCount > 0 then
    message = message .. string.format(
      " %d tasks remain unmapped; dungeon objectives appear after their entry steps in the route, and other details are under Unmapped Tasks.",
      unmappedCount)
  end
  if questCapacityWarning then message = message .. " " .. questCapacityWarning end
  if goalSearchInfo then
    for _, step in ipairs(routeSteps) do
      if step.kind == "turnin" and type(step.assumedConsumedItems) == "table"
        and #step.assumedConsumedItems > 0 then
        message = message .. " Planning assumes quest objective items are consumed at hand-in; actual consumption is unverified."
        break
      end
    end
  end
  local filterSummary = QuestFilterSummary(excluded, excludedDungeons, dungeonUnknown,
    pvpUnclassified, bookQuestUnclassified)
  if filterSummary ~= "" then message = message .. " " .. filterSummary end
  if skillWarning then message = message .. " " .. skillWarning end
  if flightWarning then message = message .. " " .. flightWarning end
  if availableQuestWarning and not (headless and goalSearchInfo and goalSearchInfo.discoveryWarning) then
    message = message .. " " .. availableQuestWarning
  end
  if headless then ToDo._headlessRouteBuildStatus = message
  else SetStatus(message) end
  if not headless and ToDo.TaskExplorer
    and type(ToDo.TaskExplorer.UpdateRouteStatus) == "function" then
    ToDo.TaskExplorer.UpdateRouteStatus()
  end
  return "rebuilt"
end

function ToDo.RouteAnalysis.BuildSnapshot(settings, candidatePreview, capturePlannerInputs,
    onProgress, yieldBetweenProgress, preparedPlannerInputs)
  local selectedSettings = settings
  if selectedSettings == nil then selectedSettings = FlowUpPlannerDB end
  if selectedSettings ~= nil and type(selectedSettings) ~= "table" then
    return nil, "Route settings must be a table."
  end
  local workingSettings = ToDo.RouteSourceCache.Clone(selectedSettings or {})
  local _, warning = ToDo.RouteSettings.NormalizeInPlace(workingSettings)
  local function captureState()
    return {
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
      headlessRouteBuildProgress = ToDo._headlessRouteBuildProgress,
      routeCandidatePreview = ToDo._routeCandidatePreview,
      routeCandidatePreviewResult = ToDo._routeCandidatePreviewResult,
      routePlannerInputSnapshot = ToDo._routePlannerInputSnapshot,
      plannerInputSnapshotCurrent = ToDo.RoutePlannerInputSnapshot.current,
      plannerInputSnapshotRevision = ToDo.RoutePlannerInputSnapshot.revision,
      plannerInputSnapshotReason = ToDo.RoutePlannerInputSnapshot.reason,
      plannerInputSnapshotStaleReason = ToDo.RoutePlannerInputSnapshot.staleReason,
    }
  end
  local function applyState(state)
    db = state.db
    routeSteps = state.routeSteps
    activeStepIndex = state.activeStepIndex
    routeTravelTime = state.routeTravelTime
    ToDo.AvailableQuest.projection = state.availableQuestProjection
    unmappedGroups = state.unmappedGroups
    ToDo._routeBuildDiagnostics = state.routeBuildDiagnostics
    autoRouteEnabled = state.autoRouteEnabled
    mapWiseRouteGeneration = state.mapWiseRouteGeneration
    ToDo.RouteSourceCache.values = state.sourceCacheValues
    ToDo.RouteSourceCache.pending = state.sourceCachePending
    ToDo.RouteOrdering.TravelPath = state.travelPath
    ToDo.RouteOrdering.TravelLegCache = state.travelLegCache
    ToDo.RouteOrdering.TaskEdges = state.taskEdges
    ToDo._headlessRouteBuild = state.headlessRouteBuild
    ToDo._headlessRouteBuildStatus = state.headlessRouteBuildStatus
    ToDo._headlessRouteBuildProgress = state.headlessRouteBuildProgress
    ToDo._routeCandidatePreview = state.routeCandidatePreview
    ToDo._routeCandidatePreviewResult = state.routeCandidatePreviewResult
    ToDo._routePlannerInputSnapshot = state.routePlannerInputSnapshot
    ToDo.RoutePlannerInputSnapshot.current = state.plannerInputSnapshotCurrent
    ToDo.RoutePlannerInputSnapshot.revision = state.plannerInputSnapshotRevision
    ToDo.RoutePlannerInputSnapshot.reason = state.plannerInputSnapshotReason
    ToDo.RoutePlannerInputSnapshot.staleReason = state.plannerInputSnapshotStaleReason
  end
  local previousState = captureState()
  db = workingSettings
  if warning and type(ToDo.LogDiagnostic) == "function" then
    ToDo.LogDiagnostic("Plan target", warning)
  end

  local function restorePreviousState()
    applyState(previousState)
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
  ToDo._headlessRouteBuildProgress = nil
  ToDo._routeCandidatePreview =
    type(candidatePreview) == "table" and candidatePreview or nil
  ToDo._routeCandidatePreviewResult = nil
  ToDo._routePlannerInputSnapshot = nil

  -- Prepared planner inputs (from a capturePlannerInputs build of the same state
  -- and settings) skip source collection and quest discovery.
  local worker = coroutine.create(function()
    return BuildRouteNow(true, 0, nil, true, nil, capturePlannerInputs == true,
      type(preparedPlannerInputs) == "table" and preparedPlannerInputs or nil)
  end)
  local status, cancelled
  while true do
    local success, result = coroutine.resume(worker, cancelled)
    if not success then
      restorePreviousState()
      if result == ToDo._routeBuildCancelledToken then return nil, "The plan build was cancelled." end
      return nil, tostring(result)
    end
    if coroutine.status(worker) == "dead" then
      status = result
      break
    end
    local cancelFromProgress = false
    if onProgress then
      local progressOK, shouldCancel = pcall(onProgress, result)
      if not progressOK then
        restorePreviousState()
        return nil, tostring(shouldCancel)
      end
      cancelFromProgress = shouldCancel == true
    end
    if yieldBetweenProgress == true then
      if not coroutine.running() then
        restorePreviousState()
        return nil, "Asynchronous planner input preparation requires a coroutine."
      end
      local temporaryState = captureState()
      restorePreviousState()
      local cancelFromCaller = coroutine.yield(result)
      previousState = captureState()
      applyState(temporaryState)
      cancelled = cancelFromProgress or cancelFromCaller == true
    else
      cancelled = cancelFromProgress
    end
  end

  local route = {}
  for _, step in ipairs(routeSteps) do
    route[#route + 1] = ToDo.RouteSourceCache.Clone(step)
  end
  route.replayObjectiveCatalog =
    ToDo.RouteSourceCache.Clone(routeSteps.replayObjectiveCatalog)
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
    mappingPreflight = ToDo.RouteSourceCache.Clone(
      ToDo._routeBuildDiagnostics.mappingPreflight),
    routeObjective = routeSteps.routeObjective or db.routeObjective,
    goalSearch = ToDo.RouteSourceCache.Clone(routeSteps.goalSearch),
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
    candidatePreview = ToDo.RouteSourceCache.Clone(
      ToDo._routeCandidatePreviewResult),
    plannerInputs = ToDo.RouteSourceCache.Clone(ToDo._routePlannerInputSnapshot),
  }
  restorePreviousState()
  return snapshot
end

function ToDo.RouteAnalysis.BuildPlannerInputSnapshot(settings, onProgress,
    yieldBetweenProgress, sourceRefreshes)
  local built, buildError =
    ToDo.RouteAnalysis.BuildSnapshot(settings, sourceRefreshes, true, onProgress,
      yieldBetweenProgress)
  if type(built) ~= "table" then
    ToDo.RoutePlannerInputSnapshot.Invalidate(buildError)
    return nil, buildError
  end
  local plannerInputs = built.plannerInputs
  if type(plannerInputs) ~= "table" then
    if built.status == "cleared-goals" or built.status == "cleared-no-sources"
      or built.status == "cleared" then
      plannerInputs = {
        tasks = {},
        optionalTasks = {},
        goals = {},
        warnings = { built.message or "No planner tasks match the current settings." },
      }
    else
      ToDo.RoutePlannerInputSnapshot.Invalidate(
        built.message or "Could not prepare route planner inputs.")
      return nil, built.message or "Could not prepare route planner inputs."
    end
  end
  local staleDuringLoad = yieldBetweenProgress == true
    and ToDo.RoutePlannerInputSnapshot.staleReason or nil
  local snapshot = ToDo.RoutePlannerInputSnapshot.Set(plannerInputs, false)
  if snapshot and staleDuringLoad then
    ToDo.RoutePlannerInputSnapshot.MarkStale(staleDuringLoad)
  end
  return snapshot
end

function ToDo.RouteAnalysis.BeginBuildPlannerInputSnapshot(
    onProgress, onComplete, settings, sourceRefreshes)
  if type(onComplete) ~= "function" then
    return false, "A planner input completion callback is required."
  end
  if activePlannerInputSnapshotJob then
    return false, "Target Goals are already loading."
  end
  if windows.frame and windows.frame.buildingRoute then
    return false, "Wait for the route build to finish before reloading Target Goals."
  end

  local service = ToDo.RoutePlannerInputSnapshot
  local previousStaleReason = service.staleReason
  service.staleReason = nil
  local selectedSettings = settings
  if selectedSettings == nil then
    selectedSettings = ToDo.RouteSourceCache.Clone(db or {})
  end
  local job = {
    completed = false,
    cancelRequested = false,
    workerStarted = false,
    lastXP = ToDo.QuestXPProjection.FromClient(ToDo.Ports.Get("wow")),
  }
  local worker = coroutine.create(function()
    return ToDo.RouteAnalysis.BuildPlannerInputSnapshot(
      selectedSettings,
      function(progress)
        if type(onProgress) == "function" then return onProgress(progress) end
      end,
      true,
      sourceRefreshes)
  end)

  local function finish(snapshot, buildError)
    if job.completed then return end
    job.completed = true
    if activePlannerInputSnapshotJob == job then
      activePlannerInputSnapshotJob = nil
    end
    if type(snapshot) == "table" and job.xpChanged and not service.staleReason then
      local context = snapshot.planningContext
      if type(context) ~= "table" or type(context.initialXPState) ~= "table" then
        service.MarkStale("Current XP could not be applied to Target Goals. Reload tasks.")
      else
        local changed = ToDo.RouteActionIntegration.RefreshPlannerCharacterInput("xp", false)
        if changed ~= nil then snapshot = service.Get() end
      end
    end
    if type(snapshot) == "table" then
      service.EnsureBagUpdateEventRegistered()
      if not service.staleReason then
        local changed, reason =
          ToDo.RouteActionIntegration.RefreshPlannerCharacterInput("bags", false)
        if changed == nil and reason and not service.staleReason then
          local message = "Could not reconcile bag inventory after Target Goals loading: "
            .. tostring(reason)
          service.MarkStale(message .. " Reload Target Goals.")
          RouteBuildLog("Character state", message)
        end
      end
      local current = service.Get()
      if type(current) == "table" then snapshot = current end
    end
    if type(snapshot) ~= "table" and previousStaleReason
      and not service.staleReason then
      service.staleReason = previousStaleReason
    end
    onComplete(snapshot, buildError)
    if routeRefreshCoordinator then routeRefreshCoordinator:AfterBuild() end
  end

  local scheduleGeneration = 0
  local resume
  local function schedule(delay)
    if job.completed or job.resuming then return end
    scheduleGeneration = scheduleGeneration + 1
    local generation = scheduleGeneration
    local function callback()
      if generation ~= scheduleGeneration or job.completed then return end
      resume()
    end
    if ToDo.Ports.After(delay, callback, "task-list input loading") == false then
      if generation == scheduleGeneration then
        finish(nil, "The client timer API is unavailable for asynchronous Target Goals loading.")
      end
    end
  end
  job.reschedule = function()
    if job.completed or job.resuming then return end
    schedule(ToDo.RouteSettings.NormalizeIncrementalWorkTimerDelayMS(
      db and db.taskListOrderingTimerDelayMS) / 1000)
  end
  resume = function()
    if job.completed then return end
    if job.cancelRequested and not job.workerStarted then
      finish(nil, "load cancelled")
      return
    end
    job.resuming = true
    local sliceStartedAt = ToDo.Ports.NowMilliseconds()
    local resumes = 0
    while true do
      local success, snapshot, buildError = coroutine.resume(worker, job.cancelRequested)
      job.workerStarted = true
      if not success then
        job.resuming = false
        finish(nil, tostring(snapshot))
        return
      elseif coroutine.status(worker) == "dead" then
        job.resuming = false
        finish(snapshot, buildError)
        return
      end
      resumes = resumes + 1
      local now = ToDo.Ports.NowMilliseconds()
      local workBudgetMS = ToDo.RouteSettings.NormalizeIncrementalWorkBudgetMS(
        db and db.taskListOrderingWorkBudgetMS)
      if resumes >= 256
        or not Number(sliceStartedAt) or not Number(now)
        or now < sliceStartedAt
        or now - sliceStartedAt >= workBudgetMS then
        break
      end
    end
    job.resuming = false
    schedule(ToDo.RouteSettings.NormalizeIncrementalWorkTimerDelayMS(
      db and db.taskListOrderingTimerDelayMS) / 1000)
  end

  activePlannerInputSnapshotJob = job
  schedule(0)
  return true, job
end

BuildRoute = function(fromRefresh, forceRebuild, trigger, preparedPlannerInputs)
  if ToDo._taskListLoadJob then
    ToDo._taskListLoadJob.superseded = true
    if ToDo._taskListLoadJob.snapshotJob then
      ToDo._taskListLoadJob.snapshotJob.cancelRequested = true
    end
    if ToDo._taskListTravelModelJob
      and ToDo._taskListTravelModelJob == ToDo._taskListLoadJob.travelJob then
      ToDo._taskListLoadJob.travelJob.cancelled = true
    end
    ToDo._taskListLoadJob = nil
  end
  if ToDo._taskListTravelModelJob then
    ToDo._taskListTravelModelJob.cancelRequested = true
    ToDo._taskListTravelModelJob.cancelled = true
  end
  if ToDo._taskListOrderingJob then
    ToDo._taskListOrderingJob.cancelRequested = true
    ToDo._taskListOrderingJob.completed = true
    ToDo._taskListOrderingJob = nil
  end
  if type(ToDo.StopTaskListQuestCompletionEstimate) == "function" then
    ToDo.StopTaskListQuestCompletionEstimate()
  end
  if forceRebuild == nil then forceRebuild = fromRefresh ~= true end
  trigger = type(trigger) == "string" and trigger ~= "" and trigger
    or fromRefresh == true and "Automatic refresh" or "Manual build"
  if activePlannerInputSnapshotJob then
    if fromRefresh then
      routeBuildLifecycle:QueueRefresh(forceRebuild, trigger)
      SetStatus("Route refresh queued until Target Goals finish loading.")
    else
      SetStatus("Target Goals are loading. Wait for them to finish before building a route.")
    end
    return
  end
  if trigger ~= "Task Explorer" and trigger ~= "Manual build"
    and trigger ~= "Login auto-build" then
    ToDo.RouteStaleness.MarkForCurrentRoute("Route inputs changed (" .. trigger
      .. "); the installed route is being checked against the current state.", trigger)
  end
  if windows.frame.buildingRoute then
    if fromRefresh then
      routeBuildLifecycle:QueueRefresh(forceRebuild, trigger)
    else
      windows.frame.goalSearchRestartTrigger = trigger
      windows.frame.routeBuildCancelRequested = true
      SetStatus("Applying the updated planning settings...")
    end
    return
  end

  if ToDo.Ports.InCombat() then
    windows.frame.routeBuildPendingForCombat = true
    if fromRefresh ~= true then
      windows.frame.routeBuildPendingManual = true
      windows.frame.routeBuildPendingPlannerInputs = preparedPlannerInputs
    elseif forceRebuild then
      windows.frame.routeBuildPendingForce = true
    end
    windows.frame.routeBuildPendingTrigger = trigger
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
  local previousRouteState = {
    routeSteps = routeSteps,
    activeStepIndex = activeStepIndex,
    routeTravelTime = routeTravelTime,
    unmappedGroups = unmappedGroups,
    travelPath = ToDo.RouteOrdering.TravelPath,
    travelLegCache = ToDo.RouteOrdering.TravelLegCache,
    taskEdges = ToDo.RouteOrdering.TaskEdges,
  }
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
  db.taskListOrdering = "path"
  if type(ToDo.SetTaskListOrdering) == "function" then
    ToDo.SetTaskListOrdering("path", true)
  end
  local startDetails = ToDo.RouteEventDiagnostics.FormatBuildStart(
    trigger, fromRefresh == true, forceRebuild, sourceRefreshes)
    :gsub("^Started %(", ""):gsub("%)$", "")
  RouteBuildLog("Route evaluation", string.format(
    "Started source refresh and route-state comparison (%s; generation=%d).",
    startDetails, buildGeneration))
  if sourceRefreshes == nil or next(sourceRefreshes) ~= nil then
    InvalidateSourceTaskCounts()
  end
  windows.frame.buildingRoute = true
  windows.frame.routeBuildStatusActive = true
  local planTarget = ToDo.PlanTarget.Normalize(db and db.planTarget)
  ToDo.RouteProgress.BeginStages(forceRebuild == true
    or type(routeSteps) ~= "table" or #routeSteps == 0, true)
  windows.frame.routeBuildLastVisibleRouteState = nil
  windows.frame.routeBuildYieldMessage = nil
  windows.frame.routeBuildYieldTrace = nil
  windows.frame.routeBuildYieldWorkerMatched = nil
  windows.frame.routeBuildReschedule = nil
  windows.frame.routeBuildSliceStartedAt = nil
  windows.frame.routeBuildDraftKeys = nil
  windows.frame.routeBuildStateUpdatedDuringBuild = false
  windows.frame.goalRouteBuild = nil
  windows.frame.goalSearchTiming = nil
  windows.frame.routeBuildPlannerInputs = nil
  windows.frame.routeBuildRestartAfterReconciliation = false
  windows.frame.goalSearchRevalidationReady = false
  windows.frame.goalSearchLiveInputs = nil
  windows.frame.goalSearchLiveProgress = false
  windows.frame.goalSearchNeedsRouteValidation = false
  windows.frame.goalSearchSpellInputs = nil
  windows.frame.goalSearchSpellInputError = nil
  windows.frame.goalSearchMovementInput = nil
  RememberRouteForBuildRecovery()
  windows.frame.goalSearchHasIncumbent = false
  windows.frame.goalSearchLastVerifiedRoute = nil
  windows.frame.goalSearchLastVerifiedUnmappedGroups = nil
  windows.frame.goalSearchLastVerifiedActiveStepIndex = nil
  windows.frame.goalSearchLastVerifiedTravelTime = nil
  windows.frame.goalSearchActive = planTarget.mode == ToDo.PlanTarget.REACH_LEVEL
  windows.frame.goalSearchSnapshotChanged = false
  windows.frame.goalSearchCancelRequested = false
  windows.frame.goalSearchStopRequested = false
  windows.frame.routeBuildCancelRequested = false
  windows.frame.routeBuildPauseRequested = false
  windows.frame.routeBuildPaused = false
  windows.frame.routeBuildPausedAt = nil
  windows.frame.routeBuildFirstSolutionFound = false
  windows.frame.goalSearchUserCancelled = false
  windows.frame.goalSearchRestartTrigger = nil
  windows.frame.routeBuildInvalidatedBySettings = false
  windows.frame.routeBuildInvalidationStatus = nil
  ToDo.RouteProgress.ClearBuildStatus()
  RenderOpenWindows()
  SetStatus("Refreshing task sources and comparing route state...")

  local worker = coroutine.create(function()
    return BuildRouteNow(forceRebuild == true, buildGeneration, sourceRefreshes, false,
      trigger, false, preparedPlannerInputs)
  end)
  windows.frame.routeBuildWorker = worker
  local resumeGeneration = 0
  local resumeInProgress = false
  local buildFinished = false
  local function finish(success, result)
    if buildFinished then return end
    buildFinished = true
    windows.frame.routeBuildWorker = nil
    windows.frame.routeBuildReschedule = nil
    windows.frame.routeBuildSliceStartedAt = nil
    resumeGeneration = resumeGeneration + 1
    local finalStatus = windows.frame.routeBuildProgressStatus
      or windows.frame.status and type(windows.frame.status.GetText) == "function"
        and windows.frame.status:GetText() or nil
    local restartTrigger = windows.frame.goalSearchRestartTrigger
    local goalSearchUserCancelled = windows.frame.goalSearchUserCancelled == true
    local goalSearchStoppedByUser = windows.frame.goalSearchStopRequested == true
    local settingsChangedDuringBuild =
      windows.frame.routeBuildInvalidatedBySettings == true
    local settingsChangeStatus = windows.frame.routeBuildInvalidationStatus
    local lastVisibleRouteState = windows.frame.routeBuildLastVisibleRouteState
    local routeStateUpdatedDuringBuild =
      windows.frame.routeBuildStateUpdatedDuringBuild == true
    local goalSearchHadIncumbent = windows.frame.goalSearchHasIncumbent == true
    local goalRouteBuild = windows.frame.goalRouteBuild == true
    local restartAfterReconciliation =
      windows.frame.routeBuildRestartAfterReconciliation == true
    local lastVerifiedGoalRoute = windows.frame.goalSearchLastVerifiedRoute
    local goalSearchWasActive = windows.frame.goalSearchActive == true or goalRouteBuild
    local questStateChangedDuringBuild =
      windows.frame.routeBuildCancelledForQuestChange == true
    local routeStateChangedDuringBuild =
      windows.frame.routeBuildStateChangedDuringBuild == true
    local progressAwaitingValidation = windows.frame.goalSearchLiveProgress
      and type(routeSteps.goalSearch) == "table"
      and routeSteps.goalSearch.validationPending == true
    if progressAwaitingValidation then
      routeSteps.goalSearch.validationPending = nil
      routeSteps.goalSearch.status = "stale"
      routeSteps.goalSearch.snapshotChanged = true
      routeSteps.goalSearch.exact = false
    end
    if questStateChangedDuringBuild and result == "cancelled" then
      result = "stale"
    end
    if success and routeBuildLifecycle:ShouldRestorePreviousRoute(
        result, goalSearchHadIncumbent, routeStateChangedDuringBuild) then
      routeSteps = previousRouteState.routeSteps
      activeStepIndex = previousRouteState.activeStepIndex
      routeTravelTime = previousRouteState.routeTravelTime
      unmappedGroups = previousRouteState.unmappedGroups
      ToDo.RouteOrdering.TravelPath = previousRouteState.travelPath
      ToDo.RouteOrdering.TravelLegCache = previousRouteState.travelLegCache
      ToDo.RouteOrdering.TaskEdges = previousRouteState.taskEdges
    end
    if success and routeBuildLifecycle:ShouldRestoreVisibleRoute(
        result, routeSteps, lastVerifiedGoalRoute) then
      local staleSearch = routeSteps.goalSearch
      routeSteps = ToDo.RouteSourceCache.Clone(lastVerifiedGoalRoute)
      activeStepIndex = windows.frame.goalSearchLastVerifiedActiveStepIndex
      routeTravelTime = windows.frame.goalSearchLastVerifiedTravelTime
      unmappedGroups = ToDo.RouteSourceCache.Clone(
        windows.frame.goalSearchLastVerifiedUnmappedGroups or {})
      routeSteps.routeBuildProvisional = nil
      routeSteps.routeBuildPhase = nil
      routeSteps.goalSearchSnapshotChanged = true
      if type(staleSearch) == "table" then
        routeSteps.goalSearch = ToDo.RouteSourceCache.Clone(staleSearch)
        routeSteps.goalSearch.status = "stale"
        routeSteps.goalSearch.exact = false
        routeSteps.goalSearch.snapshotChanged = true
      end
      ToDo.RouteOrdering.TravelPath = nil
      ToDo.RouteOrdering.TravelLegCache = nil
      ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
        routeSteps, routeTravelTime, db and db.hearthstoneDestination)
    end
    local restoredVisibleRoute = false
    local function restoreVisibleRouteState(state)
      local goalRoute, goalActiveIndex = ToDo.RouteBuildLifecycle.ReconcileGoalRoute(
        ToDo.RouteSourceCache.CloneRoute(previousRouteState.routeSteps),
        previousRouteState.activeStepIndex, state.routeSteps,
        windows.frame.routeBuildDraftKeys, RouteProgressKey)
      local staleSearch = routeSteps.goalSearch
        or goalRoute and goalRoute.goalSearch
        or state.routeSteps.goalSearch
      routeSteps = goalRoute or ToDo.RouteSourceCache.Clone(state.routeSteps)
      activeStepIndex = goalRoute and goalActiveIndex or state.activeStepIndex
      routeTravelTime = state.routeTravelTime
      unmappedGroups = ToDo.RouteSourceCache.Clone(state.unmappedGroups or {})
      routeSteps.routeBuildProvisional = nil
      routeSteps.routeBuildPhase = nil
      routeSteps.routeBuildGoalUnverified = nil
      routeSteps.goalSearchSnapshotChanged = true
      if type(staleSearch) == "table" then
        routeSteps.goalSearch = ToDo.RouteSourceCache.Clone(staleSearch)
        routeSteps.goalSearch.status = "stale"
        routeSteps.goalSearch.exact = false
        routeSteps.goalSearch.snapshotChanged = true
      end
      ToDo.RouteOrdering.TravelPath = nil
      ToDo.RouteOrdering.TravelLegCache = nil
      ToDo.RouteOrdering.TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(
        routeSteps, routeTravelTime, db and db.hearthstoneDestination)
    end
    if success and routeBuildLifecycle:ShouldRestoreReconciledRoute(
        result, routeStateUpdatedDuringBuild, lastVisibleRouteState) then
      restoreVisibleRouteState(lastVisibleRouteState)
      restoredVisibleRoute = #routeSteps > 0
    elseif success and type(lastVisibleRouteState) == "table"
      and routeBuildLifecycle:ShouldRestoreVisibleRoute(
        result, routeSteps, lastVisibleRouteState.routeSteps) then
      restoreVisibleRouteState(lastVisibleRouteState)
      restoredVisibleRoute = true
    end
    if progressAwaitingValidation and type(routeSteps.goalSearch) == "table" then
      routeSteps.goalSearch.validationPending = nil
      routeSteps.goalSearch.status = "stale"
      routeSteps.goalSearch.snapshotChanged = true
      routeSteps.goalSearch.exact = false
    end
    if success and goalSearchStoppedByUser
      and type(routeSteps.goalSearch) == "table" then
      routeSteps.goalSearch.terminationReason =
        routeSteps.goalSearch.terminationReason or "searchWorkStopped"
      routeSteps.goalSearch.exact = false
    end
    ToDo.RouteProgress.ClearOrdering()
    ToDo.RouteProgress.ClearTravelModel()
    ToDo.RouteProgress.ClearGoalSearch()
    ToDo.RouteProgress.FinishStages()
    ToDo.RouteSourceCache.Finish(sourceRefreshes,
      success and result ~= "failed" and result ~= "cleared"
        and result ~= "cancelled" and result ~= "stale")
    windows.frame.buildingRoute = false
    ToDo.RouteProgress.ClearBuildStatus()
    windows.frame.routeBuildResume = nil
    windows.frame.routeBuildPausedForCombat = nil
    windows.frame.routeBuildPauseRequested = false
    windows.frame.routeBuildPaused = false
    windows.frame.routeBuildCancelledForQuestChange = false
    windows.frame.routeBuildStateChangedDuringBuild = false
    windows.frame.goalSearchHasIncumbent = false
    windows.frame.goalSearchLastVerifiedRoute = nil
    windows.frame.goalSearchLastVerifiedUnmappedGroups = nil
    windows.frame.goalSearchLastVerifiedActiveStepIndex = nil
    windows.frame.goalSearchLastVerifiedTravelTime = nil
    windows.frame.goalSearchActive = false
    windows.frame.goalRouteBuild = nil
    windows.frame.routeBuildPlannerInputs = nil
    windows.frame.routeBuildRestartAfterReconciliation = false
    windows.frame.goalSearchRevalidationReady = false
    windows.frame.goalSearchLiveInputs = nil
    windows.frame.goalSearchLiveProgress = false
    windows.frame.goalSearchNeedsRouteValidation = false
    windows.frame.goalSearchSpellInputs = nil
    windows.frame.goalSearchSpellInputError = nil
    windows.frame.goalSearchMovementInput = nil
    windows.frame.goalSearchSnapshotChanged = false
    windows.frame.goalSearchCancelRequested = false
    windows.frame.goalSearchStopRequested = false
    windows.frame.routeBuildCancelRequested = false
    windows.frame.routeBuildCancelledForQuestChange = false
    windows.frame.routeBuildStateChangedDuringBuild = false
    windows.frame.goalSearchUserCancelled = false
    windows.frame.goalSearchRestartTrigger = nil
    windows.frame.routeBuildInvalidatedBySettings = false
    windows.frame.routeBuildInvalidationStatus = nil
    windows.frame.routeBuildLastVisibleRouteState = nil
    windows.frame.routeBuildDraftKeys = nil
    windows.frame.routeBuildStateUpdatedDuringBuild = false
    if success and (result == "rebuilt" or result == "unchanged"
      or result == "cleared" or result == "cleared-goals"
      or result == "cleared-no-sources") then
      ToDo.RouteStaleness.ClearCurrentRoute(trigger)
    elseif success and result == "stale" and not settingsChangedDuringBuild
      and not restartAfterReconciliation then
      ToDo.RouteStaleness.MarkForCurrentRoute(
        "The character changed during route optimization; route optimality is unknown.",
        trigger)
    elseif success and result == "stale" and restartAfterReconciliation
      and not ToDo.RouteStaleness.GetReason() and type(routeSteps.goalSearch) == "table" then
      routeSteps.goalSearch.status = "rechecking"
      routeSteps.goalSearch.snapshotChanged = nil
      routeSteps.goalSearchSnapshotChanged = nil
    end
    if not success then
      local displayWarning
      if goalRouteBuild and #routeSteps > 0 then
        SetStatus("Couldn't finish building the route. The current route was kept; check the log for details.")
      else
        routeSteps = {}
        activeStepIndex = nil
        routeTravelTime = nil
        ToDo.RouteOrdering.TravelPath = nil
        ToDo.RouteOrdering.TravelLegCache = nil
        ToDo.RouteOrdering.TaskEdges = nil
        unmappedGroups = {}
        local _, warning = ClearToDoRouteDisplays()
        displayWarning = warning
        SetStatus("Couldn't finish building the route. Please try again.")
      end
      local errorText = tostring(result)
      local yieldMessage = windows.frame.routeBuildYieldMessage
      if type(yieldMessage) == "string" and yieldMessage ~= "" then
        errorText = errorText .. " [route-build yield: " .. yieldMessage .. "]"
      end
      local message = errorText
      if type(debug) == "table" and type(debug.traceback) == "function" then
        message = debug.traceback(worker, message)
      end
      local yieldTrace = windows.frame.routeBuildYieldTrace
      if type(yieldTrace) == "string" then
        message = message .. "\n" .. yieldTrace
        if type(yieldMessage) == "string" and yieldMessage ~= "" then
          message = message .. "\nYield progress: " .. yieldMessage
        end
      end
      local yieldWorkerMatched = windows.frame.routeBuildYieldWorkerMatched
      if type(yieldWorkerMatched) == "boolean" then
        message = message .. "\nRoute-build yield worker matched: "
          .. tostring(yieldWorkerMatched)
      end
      ToDo.LogDiagnostic("Route build error", message
        .. (displayWarning and displayWarning ~= "" and "\n" .. displayWarning or ""))
      if type(geterrorhandler) == "function" then
        geterrorhandler()(
          "ToDoTracker couldn't finish building the route. Check the ToDoTracker Log for details.")
      end
      RouteBuildLog(trigger, "Route not rebuilt (build error)")
    elseif result == "unchanged" then
      RouteBuildLog(trigger, "Route unchanged (task sources and route inputs match)")
    elseif result == "cleared-no-sources" then
      RouteBuildLog(trigger, "Route cleared (no task sources enabled)")
    elseif result == "cleared" then
      RouteBuildLog(trigger, "Route cleared (no eligible tasks)")
    elseif result == "failed" then
      local failureDetail = type(finalStatus) == "string"
        and finalStatus:gsub("[%c|]", " ") or ""
      RouteBuildLog(trigger, "Route not rebuilt (route data unavailable)"
        .. (failureDetail ~= "" and (": " .. failureDetail) or ""))
    elseif result == "revalidationFailed" then
      RouteBuildLog(trigger, "Goal route was not published because validation failed")
    elseif result == "cancelled" then
      RouteBuildLog(trigger, goalSearchUserCancelled
        and "Route scan stopped by the user"
        or "Route scan stopped for a rebuild")
    elseif goalSearchStoppedByUser then
      RouteBuildLog(trigger, "Goal search stopped by the user; retained the best verified route")
    elseif result == "stale" then
      RouteBuildLog(trigger, "Goal optimization stopped because the character state changed")
    else
      RouteBuildLog(trigger, "Route rebuilt")
    end
    local progressStatus = windows.frame.routeBuildProgressStatus
    windows.frame.routeBuildProgressStatus = nil
    local transientProgressStatus = progressStatus and finalStatus == progressStatus
      or type(finalStatus) == "string"
        and finalStatus:match("^Optimizing route order and travel times")
    if transientProgressStatus then
      finalStatus = nil
    end
    if success then
      if settingsChangedDuringBuild
        and (result == "cancelled" or result == "stale") then
        SetStatus(settingsChangeStatus
          or "Settings changed. The current build stopped; build a new route to apply them.")
      elseif goalSearchStoppedByUser and result ~= "stale" then
        SetStatus(routeSteps.goalSearch and routeSteps.goalSearch.partial
          and "Search stopped; kept the best near-term route found. Later tasks require a rebuild; optimality is not proven."
          or "Search stopped; kept the best verified route found. Optimality is not proven.")
      elseif result == "cancelled" then
        if goalSearchUserCancelled then
          if progressAwaitingValidation then
            SetStatus("Search stopped before the displayed route could be validated against current progress. Rebuild to update it.")
          elseif goalSearchWasActive and goalSearchHadIncumbent then
            SetStatus(routeSteps.goalSearch and routeSteps.goalSearch.partial
              and "Search stopped; keeping the partial route. The goal is not reached and optimality is not proven."
              or "Search stopped; keeping the verified goal route. Optimality is not proven.")
          elseif goalSearchWasActive then
            SetStatus("Search stopped before a verified goal route was found; the previous route was kept.")
          else
            SetStatus(#routeSteps > 0
              and "Route scan stopped; the previous route was kept."
              or "Route scan stopped; no new route was published.")
          end
        else
          SetStatus("Route scan stopped; rebuilding from the current state...")
        end
      elseif result == "stale" then
        if routeStateUpdatedDuringBuild and #routeSteps == 0 then
          SetStatus("Completed objectives were removed. Build again to plan the remaining work.")
        elseif routeStateUpdatedDuringBuild then
          SetStatus("Your progress is reflected in the route. Build again to update the remaining plan.")
        elseif goalSearchHadIncumbent then
          SetStatus("The best route found so far is still shown. Your progress changed during planning; build again to update it.")
        elseif restoredVisibleRoute then
          SetStatus("The route you were viewing is still shown. Your progress changed during the search; build again to update it.")
        elseif #routeSteps > 0 then
          SetStatus("Your current route is still shown. Your progress changed during planning; build again to update it.")
        else
          SetStatus("Your progress changed before the new route was ready. Build again to plan from where you are now.")
        end
      elseif progressAwaitingValidation then
        SetStatus("Character progress changed after route validation. The displayed route is outdated; rebuild to update it.")
      elseif transientProgressStatus then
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
    windows.frame.routeBuildStatusActive = false
    local finalRouteStatus = windows.frame.routeBuildProgressStatus
    if type(finalRouteStatus) == "string" then
      if windows.frame.status then windows.frame.status:SetText(finalRouteStatus) end
      if windows.settingsFrame and windows.settingsFrame.status then
        windows.settingsFrame.status:SetText(finalRouteStatus)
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

    if settingsChangedDuringBuild and routeRefreshCoordinator then
      routeRefreshCoordinator:CancelPendingRefresh("Planning settings changed")
    elseif result == "cancelled" and restartTrigger then
      if routeRefreshCoordinator then
        routeRefreshCoordinator:CancelPendingRefresh("Manual rebuild")
      end
      local restart = function()
        BuildRoute(false, true, restartTrigger)
      end
      if not ToDo.Ports.After(0, restart) then restart() end
    elseif success and result == "stale" and restartAfterReconciliation then
      if routeRefreshCoordinator then
        routeRefreshCoordinator:CancelPendingRefresh("Reconciled character progress")
      end
      local function restart()
        local inputs = ToDo.RoutePlannerInputSnapshot
        local snapshot = inputs.Get()
        local function restartFailed(message)
          if type(routeSteps.goalSearch) == "table" then
            routeSteps.goalSearch.status = "stale"
            routeSteps.goalSearch.snapshotChanged = true
            routeSteps.goalSearchSnapshotChanged = true
          end
          RouteBuildLog("Character progress", message)
          ToDo.RouteStaleness.MarkForCurrentRoute(message, "Character progress", false)
          SetStatus(message)
          RenderOpenWindows()
        end
        if inputs.staleReason or type(snapshot) ~= "table" then
          local message = "Character progress was reconciled, but Target Goals changed before search could restart: "
            .. tostring(inputs.staleReason or "the prepared snapshot is unavailable.")
          restartFailed(message)
          return
        end
        if windows.frame.buildingRoute then return end
        local started, reason = ToDo.RouteAnalysis.BuildRoute(snapshot)
        if not started then
          local message = "Could not restart after character progress: " .. tostring(reason)
          restartFailed(message)
        end
      end
      RouteBuildLog("Character progress",
        "Restarting goal search from the reconciled Target Goals without reloading task sources.")
      if not ToDo.Ports.After(0, restart) then restart() end
    elseif result == "stale" and routeRefreshCoordinator then
      -- Evaluate the changed character once the events settle; a refresh
      -- queued behind this build is folded into this one.
      routeRefreshCoordinator:CancelPendingRefresh("Goal search state changed")
      routeRefreshCoordinator:Schedule(false, "Progress changed during route search")
    elseif routeRefreshCoordinator then
      routeRefreshCoordinator:AfterBuild()
    end
  end

  local resume
  local function scheduleResume(delay)
    resumeGeneration = resumeGeneration + 1
    local generation = resumeGeneration
    local function callback()
      if generation ~= resumeGeneration or buildFinished then return end
      resume()
    end
    if not ToDo.Ports.After(delay, callback) then
      callback()
    end
  end

  resume = function()
    if buildFinished or resumeInProgress then return end
    if coroutine.status(worker) == "dead" then return end
    resumeGeneration = resumeGeneration + 1
    resumeInProgress = true
    if windows.frame.routeBuildPauseRequested then
      windows.frame.routeBuildPauseRequested = false
      windows.frame.routeBuildPaused = true
      windows.frame.routeBuildPausedAt = ToDo.Ports.NowMilliseconds()
      SetStatus("Route build paused. The best route is preserved.")
      RenderOpenWindows()
      resumeInProgress = false
      return
    end
    if windows.frame.routeBuildPaused then
      resumeInProgress = false
      return
    end
    if ToDo.Ports.InCombat() then
      windows.frame.routeBuildPausedForCombat = true
      SetStatus("Route rebuild paused until combat ends.")
      resumeInProgress = false
      return
    end
    routeBuildLifecycle:ResumeBuild()
    windows.frame.routeBuildPausedForCombat = nil
    local resumeStartedAt = ToDo.Ports.NowMilliseconds()
    windows.frame.routeBuildSliceStartedAt = resumeStartedAt
    local timing = windows.frame.goalSearchTiming
    if timing then
      if timing.yieldedAt then
        timing.waitMs = timing.waitMs + math.max(0, resumeStartedAt - timing.yieldedAt)
      end
      timing.sliceStartedAt = resumeStartedAt
    end
    local ok, result = coroutine.resume(worker)
    local resumedUntil = ToDo.Ports.NowMilliseconds()
    timing = windows.frame.goalSearchTiming
    if timing then
      local sliceMs = math.max(0, (timing.finishedAt or resumedUntil)
        - math.max(resumeStartedAt, timing.startedAt))
      timing.activeMs = timing.activeMs + sliceMs
      timing.maxSliceMs = math.max(timing.maxSliceMs, sliceMs)
      local finished = timing.finishedAt or not ok or coroutine.status(worker) == "dead"
      if not finished then
        timing.yields = timing.yields + 1
        timing.yieldedAt = resumedUntil
      end
      if finished or resumedUntil - timing.lastReportAt >= 10000 then
        RouteBuildLog("Goal search timing", string.format(
          "%s: states=%d; active=%.0f ms (search/other=%.0f ms, publication=%.0f ms in %d); wait=%.0f ms; yields=%d; max slice=%.0f ms%s.",
          finished and "Final" or "Progress", timing.expandedStates,
          timing.activeMs, math.max(0, timing.activeMs - timing.publishMs),
          timing.publishMs, timing.publications, timing.waitMs, timing.yields,
          timing.maxSliceMs, finished and (timing.outcomeSummary or "") or ""))
        timing.lastReportAt = resumedUntil
      end
      if finished then windows.frame.goalSearchTiming = nil end
    end
    resumeInProgress = false
    if not ok then
      if result == ToDo._routeBuildCancelledToken then
        finish(true, "cancelled")
      else
        finish(false, result)
      end
    elseif coroutine.status(worker) == "dead" then
      finish(true, result)
    else
      scheduleResume(ToDo.RouteSettings.NormalizeIncrementalWorkTimerDelayMS(
        db and db.taskListOrderingTimerDelayMS) / 1000)
    end
  end

  windows.frame.routeBuildResume = resume
  windows.frame.routeBuildReschedule = function()
    if buildFinished or resumeInProgress or windows.frame.routeBuildPaused
      or windows.frame.routeBuildPauseRequested then
      return
    end
    scheduleResume(ToDo.RouteSettings.NormalizeIncrementalWorkTimerDelayMS(
      db and db.taskListOrderingTimerDelayMS) / 1000)
  end
  scheduleResume(0)
end

ToDo.RouteAnalysis.GetBuildState = function()
  local frame = windows.frame
  return {
    active = frame and frame.buildingRoute == true or false,
    searching = frame and frame.goalRouteBuild == true or false,
    paused = frame and frame.routeBuildPaused == true or false,
    pauseRequested = frame and frame.routeBuildPauseRequested == true or false,
    cancelRequested = frame and frame.routeBuildCancelRequested == true or false,
    stopRequested = frame and frame.goalSearchStopRequested == true or false,
  }
end

ToDo.RouteAnalysis.CancelBuildForSettingsChange = function(message)
  local frame = windows.frame
  if not frame or not frame.buildingRoute then return false end
  frame.routeBuildInvalidatedBySettings = true
  frame.routeBuildInvalidationStatus = message
  frame.goalSearchRestartTrigger = nil
  frame.goalSearchSnapshotChanged = true
  frame.routeBuildCancelRequested = true
  frame.routeBuildPauseRequested = false
  frame.routeBuildPaused = false
  SetStatus("Stopping the current build because settings changed...")
  RenderOpenWindows()
  if type(frame.routeBuildResume) == "function" then
    frame.routeBuildResume()
  end
  return true
end

ToDo.RouteAnalysis.PauseBuild = function()
  local frame = windows.frame
  if not frame or not frame.buildingRoute then
    return false, "No route build is running."
  end
  if frame.routeBuildPaused or frame.routeBuildPauseRequested then return true end
  frame.routeBuildPauseRequested = true
  SetStatus("Pausing route build...")
  RenderOpenWindows()
  return true
end

ToDo.RouteAnalysis.StopBuild = function()
  local frame = windows.frame
  if not frame or not frame.buildingRoute or not frame.goalRouteBuild then
    return false, "No goal search is running."
  end
  if frame.goalSearchStopRequested then return true end
  frame.goalSearchStopRequested = true
  frame.routeBuildPauseRequested = false
  if frame.routeBuildPausedAt and frame.goalSearchTiming then
    frame.goalSearchTiming.pausedMs = frame.goalSearchTiming.pausedMs
      + math.max(0, ToDo.Ports.NowMilliseconds() - frame.routeBuildPausedAt)
  end
  frame.routeBuildPausedAt = nil
  frame.routeBuildPaused = false
  SetStatus("Stopping optimization and keeping the best route found...")
  RenderOpenWindows()
  if type(frame.routeBuildResume) == "function" then frame.routeBuildResume() end
  return true
end

ToDo.RouteAnalysis.ResumeBuild = function()
  local frame = windows.frame
  if not frame or not frame.buildingRoute or not frame.routeBuildPaused then
    return false, "No paused route build is available to resume."
  end
  local plannerInputs = ToDo.RoutePlannerInputSnapshot
  if type(plannerInputs) == "table"
    and type(plannerInputs.staleReason) == "string"
    and plannerInputs.staleReason ~= "" then
    frame.routeBuildPaused = false
    frame.routeBuildCancelRequested = true
    frame.goalSearchSnapshotChanged = true
    frame.goalSearchUserCancelled = false
    if type(frame.routeBuildResume) == "function" then
      frame.routeBuildResume()
    end
    return false, "Target Goals changed. Reload tasks before starting another build."
  end
  local timing = frame.goalSearchTiming
  if timing and frame.routeBuildPausedAt then
    timing.pausedMs = timing.pausedMs
      + math.max(0, ToDo.Ports.NowMilliseconds() - frame.routeBuildPausedAt)
  end
  frame.routeBuildPausedAt = nil
  frame.routeBuildPaused = false
  SetStatus("Resuming route build...")
  RenderOpenWindows()
  if type(frame.routeBuildResume) == "function" then
    frame.routeBuildResume()
  end
  return true
end

ScheduleTaskSourceRefresh = function(trigger)
  if not routeRefreshCoordinator then
    error("Route refresh coordinator is unavailable.", 2)
  end
  ToDo.RouteStaleness.MarkForCurrentRoute(
    "Route inputs changed (" .. tostring(trigger or "task-source update")
    .. "); the installed task selection or route order may be outdated.", trigger)
  local refreshSources = ToDo.RouteEventPolicy.SourcesToRefresh(
    trigger, routeRefreshCoordinator.enabled())
  if type(refreshSources) == "table" then
    ToDo.RouteSourceCache.Queue(refreshSources)
  end
  return routeRefreshCoordinator:Schedule(false, trigger)
end

routeRefreshCoordinator = ToDo.RouteRefreshCoordinator.New({
  lifecycle = routeBuildLifecycle,
  policy = ToDo.RouteEventPolicy,
  enabled = function()
    return {
      questSources = HasQuestSources(),
      questObjectives = ToDo.GoalFilters.IsEnabled("quests")
        or ToDo.GoalFilters.IsEnabled("turnIns"),
      pvpQuests = ToDo.GoalFilters.IsEnabled("pvpQuests"),
      availableQuests = ToDo.GoalFilters.IsEnabled("availableQuests")
        and ToDo.GoalFilters.HasAvailableQuestCategories(),
      classSkills = ClassSkillsEnabled(),
      flightPaths = FlightPathsEnabled(),
      hasRouteSources = HasRouteSources(),
    }
  end,
  canRun = function()
    return windows.frame ~= nil and HasRouteSources()
  end,
  isBuilding = function() return windows.frame and windows.frame.buildingRoute == true end,
  build = function(_, trigger)
    if ToDo._taskListMode then
      local fullRefreshRequested = ToDo.RouteSourceCache.pending == nil
      local refreshSources = ToDo.RouteSourceCache.Take()
      if not fullRefreshRequested
        and (type(refreshSources) ~= "table" or next(refreshSources) == nil) then
        local selectedSources = ToDo.RouteEventPolicy.SourcesToRefresh(
          trigger, routeRefreshCoordinator.enabled())
        if type(selectedSources) == "table" then
          refreshSources = selectedSources
        end
      end
      if type(refreshSources) == "table" and next(refreshSources) ~= nil then
        ToDo.LoadTaskList(refreshSources)
      else
        ToDo.LoadTaskList()
      end
    elseif trigger then
      RouteBuildLog(trigger,
        "Current route order preserved; source changes will be used by the next manual build.")
      if #routeSteps > 0 then
        SetStatus("Task sources changed. Current route order is unchanged; build the route to include them.")
      end
    end
  end,
  after = function(delay, callback, label)
    return ToDo.Ports.After(delay, callback, label or "route refresh")
  end,
  log = RouteBuildLog,
  delay = ROUTE_REFRESH_DEBOUNCE,
  nowMilliseconds = function() return ToDo.Ports.NowMilliseconds() end,
})

local function plannerValuesEqual(first, second, seen)
  if type(first) ~= type(second) then return false end
  if type(first) ~= "table" then return first == second end
  seen = seen or {}
  if seen[first] then return seen[first] == second end
  seen[first] = second
  for key, value in pairs(first) do
    if not plannerValuesEqual(value, second[key], seen) then return false end
  end
  for key in pairs(second) do
    if first[key] == nil then return false end
  end
  return true
end

ToDo.RoutePlannerInputSnapshot.ComparableSettingsSnapshot = function(settings)
  local snapshot = PlannerSettingsSnapshot(settings)
  snapshot.nearestHideCompleted = nil
  snapshot.nearestHideFuture = nil
  snapshot.nearestHideOtherOptions = nil
  snapshot.taskListThisZoneOnly = nil
  snapshot.taskListOnlyReadyZones = nil
  snapshot.taskListAvailableFilters = nil
  return snapshot
end

ToDo.RoutePlannerInputSnapshot.MatchesSettings = function(context, settings)
  return type(context) == "table" and type(context.settings) == "table"
    and plannerValuesEqual(
      ToDo.RoutePlannerInputSnapshot.ComparableSettingsSnapshot(context.settings),
      ToDo.RoutePlannerInputSnapshot.ComparableSettingsSnapshot(settings))
end

local function currentPlannerFilters()
  local filters = {}
  for _, tabID in ipairs({ "quests", "flight", "skills" }) do
    for _, option in ipairs(ToDo.GoalFilters.GetExplorerOptions(tabID) or {}) do
      filters[option.id] = ToDo.GoalFilters.IsEnabled(option.id) == true
    end
  end
  return filters
end

ToDo.RouteAnalysis.BuildRoute = function(preparedPlannerInputs)
  if type(BuildRoute) ~= "function" then
    return false, "Route building is unavailable."
  end
  local service = ToDo.RoutePlannerInputSnapshot
  if type(preparedPlannerInputs) ~= "table"
    or type(preparedPlannerInputs.planningContext) ~= "table" then
    return false, "Load Target Goals before building from its prepared snapshot."
  end
  if type(service) ~= "table" or service.Get() ~= preparedPlannerInputs then
    return false, "The Target Goals snapshot is no longer current. Reload Target Goals."
  end
  if service.staleReason then
    return false, "The Target Goals snapshot is stale: "
      .. tostring(service.staleReason) .. " Reload Target Goals."
  end
  local context = preparedPlannerInputs.planningContext
  local currentFilters = currentPlannerFilters()
  if not service.MatchesSettings(context, db)
    or not plannerValuesEqual(preparedPlannerInputs.filters, currentFilters) then
    local differences = {}
    local function collectDifferences(prefix, loaded, current)
      if type(loaded) ~= "table" or type(current) ~= "table" then
        differences[#differences + 1] = prefix
        return
      end
      local keys = {}
      for key in pairs(loaded) do keys[key] = true end
      for key in pairs(current) do keys[key] = true end
      for key in pairs(keys) do
        if not plannerValuesEqual(loaded[key], current[key]) then
          differences[#differences + 1] = prefix .. "." .. tostring(key)
        end
      end
    end
    collectDifferences("settings",
      ToDo.RoutePlannerInputSnapshot.ComparableSettingsSnapshot(context.settings),
      ToDo.RoutePlannerInputSnapshot.ComparableSettingsSnapshot(db))
    collectDifferences("filters", preparedPlannerInputs.filters, currentFilters)
    table.sort(differences)
    local detail = #differences > 0 and table.concat(differences, ", ")
      or "shared settings structure"
    RouteBuildLog("Planner input mismatch", "Changed fields: " .. detail .. ".")
    return false, "Planner settings changed after Target Goals was loaded. Reload Target Goals."
  end
  BuildRoute(false, nil, "Task Explorer", preparedPlannerInputs)
  return true
end

ToDo.RouteAnalysis.GetCurrentPlan = function()
  if type(routeSteps) ~= "table" or #routeSteps == 0 then
    return nil, "No route plan has been generated."
  end
  if routeSteps.routeBuildGoalUnverified == true
    or routeSteps.goalSearchSnapshotChanged == true
    or type(routeSteps.goalSearch) == "table"
      and routeSteps.goalSearch.status == "stale" then
    return nil, "The latest route plan is still being validated."
  end
  local staleReason = ToDo.RouteStaleness.GetReason()
  if type(staleReason) == "string" and staleReason ~= "" then
    return nil, staleReason
  end
  local service = ToDo.RoutePlannerInputSnapshot
  if type(service) == "table" and type(service.staleReason) == "string"
    and service.staleReason ~= "" then
    return nil, service.staleReason
  end
  local search = type(routeSteps.goalSearch) == "table"
    and routeSteps.goalSearch or {}
  return {
    steps = routeSteps,
    partial = search.partial == true or search.goalReached == false,
    provisional = routeSteps.routeBuildProvisional == true,
    status = search.status,
  }
end

ToDo.RouteAnalysis.ClearCurrentPlan = function()
  local buildState = ToDo.RouteAnalysis.GetBuildState()
  if buildState.active then
    return false, "Wait for the route build to finish before clearing the plan."
  end
  if type(routeSteps) ~= "table" or #routeSteps == 0 then
    return false, "No current route plan to clear."
  end

  if routeRefreshCoordinator then
    routeRefreshCoordinator:CancelPendingRefresh("Current route cleared")
  else
    routeBuildLifecycle:InvalidateRefresh()
    routeBuildLifecycle:TakePendingRefresh()
  end
  if windows.frame and windows.frame.routeBuildPendingForCombat then
    windows.frame.routeBuildPendingForCombat = nil
    windows.frame.routeBuildPendingForce = nil
    windows.frame.routeBuildPendingTrigger = nil
    windows.frame.routeBuildPendingManual = nil
  end

  routeSteps = {}
  activeStepIndex = nil
  routeTravelTime = nil
  unmappedGroups = {}
  ToDo.RouteOrdering.TravelPath = nil
  ToDo.RouteOrdering.TravelLegCache = nil
  ToDo.RouteOrdering.TaskEdges = nil
  ToDo.RouteStaleness.Clear()

  local _, displayWarning = ClearToDoRouteDisplays()
  local message = "Current route plan cleared."
  if displayWarning and displayWarning ~= "" then
    message = message .. " " .. displayWarning
  end
  RouteBuildLog("Task Explorer", "Current route plan cleared.")
  RenderOpenWindows()
  SetStatus(message)
  return true, message
end

ToDo.RouteAnalysis.GetTaskListOrdering = function()
  return db and db.taskListOrdering
end

ToDo.RouteAnalysis.GetTaskListEstimateActivityTime = function()
  return not (db and db.taskListEstimateActivityTime == false)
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
  local buildState = ToDo.RouteAnalysis.GetBuildState()
  if buildState.active then
    local reason =
      "Quest objective grouping changed. Reload tasks, then build a new route."
    local explorer = ToDo.TaskExplorer
    if type(explorer) == "table"
      and type(explorer.MarkPlannerInputsDirty) == "function" then
      explorer.MarkPlannerInputsDirty(reason)
    else
      ToDo.RouteAnalysis.CancelBuildForSettingsChange(reason)
    end
    RenderOpenWindows()
    return
  end
  RenderOpenWindows()
  local objectiveSourcesEnabled = ToDo.GoalFilters.IsEnabled("quests")
    or ToDo.GoalFilters.IsEnabled("pvpQuests")
  if objectiveSourcesEnabled then
    SetStatus("Objective cluster radius changed. Refreshing task sources...")
    ScheduleTaskSourceRefresh("Objective cluster radius changed")
  end
end

local MAX_TARGET_MACRO_LENGTH = 255
local TARGET_RADIUS = 400

local function SafeTargetName(name)
  return type(name) == "string" and name ~= "" and not name:find("[;%c]")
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
  local point = ToDo.TaskListEstimates.GetCurrent(step, "point")
  add(type(point) == "table" and point.targetName)
  for _, name in ipairs(type(step.mobTargetNames) == "table" and step.mobTargetNames or {}) do
    add(name)
  end
  add(step.mobTargetName)
  add(step.targetName)
  local function addEnemyCandidates(candidates)
    for _, candidate in ipairs(type(candidates) == "table" and candidates or {}) do
      if type(candidate) == "table" and candidate.locationEntityType == "enemy" then
        add(candidate.targetName)
      end
    end
  end
  addEnemyCandidates(step.routeCandidates)
  addEnemyCandidates(step.points)
  return names
end

local function RouteTargetNames(steps, stepIndex, buildingRoute, playerPoint,
    projection, questSnapshot)
  if type(steps) ~= "table"
    or buildingRoute == true and steps.routeBuildProvisional ~= true then
    return {}, false
  end
  local snapshots = {}
  local function snapshotFor(questID)
    if type(questSnapshot) ~= "function" then return nil end
    if snapshots[questID] == nil then
      snapshots[questID] = questSnapshot(questID) or false
    end
    return snapshots[questID] ~= false and snapshots[questID] or nil
  end
  local function objectiveTargetActionable(candidate, snapshot)
    local state = type(projection) == "table" and projection.state
    local completed = type(state) == "table"
      and type(state.completedQuests) == "table"
      and (state.completedQuests[tonumber(candidate.questID)]
        or state.completedQuests[tostring(candidate.questID)])
    local actionable = type(snapshot) == "table" and (
      snapshot.onQuest == true and snapshot.complete ~= true
      or candidate.preQuestCollectible == true and snapshot.onQuest == false
        and type(state) == "table" and type(state.completedQuests) == "table"
        and not completed)
    if not actionable then return false end

    local objectiveIndex = tonumber(candidate.questObjectiveIndex)
    local objective = objectiveIndex and type(snapshot.objectives) == "table"
      and snapshot.objectives[objectiveIndex]
    if objectiveIndex and type(objective) ~= "table" then return false end
    if type(objective) == "table" then
      if objective.finished == true then return false end
      local current = tonumber(objective.numFulfilled) or tonumber(objective.current)
      local required = tonumber(objective.numRequired) or tonumber(objective.required)
      if current and required and required > 0 and current >= required then
        return false
      end
    end
    return true
  end
  local function targetStepActionable(candidate)
    if type(candidate) ~= "table" or candidate.objectiveSatisfied == true
      or candidate.futureQuestStage == true
      or candidate.futureUntilAccepted == true or candidate.futureTurnIn == true then
      return false
    end
    local questID = tonumber(candidate.questID)
    if not questID then return false end
    local snapshot = snapshotFor(questID)
    if candidate.kind == "objective" then
      return objectiveTargetActionable(candidate, snapshot)
    elseif candidate.kind == "availableQuest" then
      local available = type(projection) == "table" and projection.availability
      local state = type(projection) == "table" and projection.state
      if type(available) ~= "table" or type(available.available) ~= "table"
        or available.available[questID] ~= true
        or type(state) ~= "table" or type(state.activeQuests) ~= "table"
        or state.activeQuests[questID] or state.activeQuests[tostring(questID)]
        or type(snapshot) ~= "table" or snapshot.onQuest ~= false then
        return false
      end
      local count = 0
      for _ in pairs(state.activeQuests) do count = count + 1 end
      return count < ToDo.ActionState.MAX_QUEST_LOG_SIZE
    elseif candidate.kind == "turnin" then
      return type(snapshot) == "table" and snapshot.onQuest == true
        and snapshot.complete == true
    end
    return false
  end
  if buildingRoute == true then
    local provisionalStep = steps[tonumber(stepIndex) or 1] or steps[1]
    local genericStep = type(provisionalStep) == "table"
      and not provisionalStep.kind and not tonumber(provisionalStep.questID)
      and provisionalStep.objectiveSatisfied ~= true
      and provisionalStep.futureQuestStage ~= true
      and provisionalStep.futureUntilAccepted ~= true
      and provisionalStep.futureTurnIn ~= true
    if genericStep or targetStepActionable(provisionalStep) then
      return StepTargetNames(provisionalStep), false
    end
    return {}, false
  end
  local pending = {}
  for _, candidate in ipairs(steps) do
    if type(candidate) == "table" and candidate.routeKey
      and candidate.objectiveSatisfied ~= true then
      pending[candidate.routeKey] = true
    end
  end
  local function blockedByPrerequisite(candidate)
    for _, key in ipairs(candidate.requiredStopKeys or {}) do
      if pending[key] then return true end
    end
    return false
  end
  if not HasWorldPoint(playerPoint) then
    return {}, true
  end

  local nearby = {}
  for index, candidate in ipairs(steps) do
    local kind = type(candidate) == "table" and candidate.kind
    local questID = type(candidate) == "table" and tonumber(candidate.questID)
    local targetableKind = kind == "objective" or kind == "availableQuest"
      or kind == "turnin"
    if questID and targetableKind and not blockedByPrerequisite(candidate) then
      local localTargets = {}
      local function addNearbyPoint(point)
        if HasWorldPoint(point) and point.c == playerPoint.c then
          local distance = WorldGeometry.Distance(playerPoint, point)
          local entityType = point.locationEntityType
          if Number(distance) and distance <= TARGET_RADIUS
            and not point.questieDungeonEntrance
            and (kind == "objective" and entityType == "enemy"
              or kind == "availableQuest" and (entityType == "npc" or entityType == "enemy")
              or kind == "turnin" and entityType == "npc")
            and SafeTargetName(point.targetName) then
            localTargets[#localTargets + 1] = {
              distance = distance, index = index, name = point.targetName,
            }
          end
        end
      end
      addNearbyPoint(candidate.point)
      for _, point in ipairs(candidate.routeCandidates or {}) do addNearbyPoint(point) end
      for _, point in ipairs(candidate.points or {}) do addNearbyPoint(point) end
      if #localTargets > 0 and targetStepActionable(candidate) then
        for _, target in ipairs(localTargets) do nearby[#nearby + 1] = target end
      end
    end
  end
  table.sort(nearby, function(first, second)
    if first.distance ~= second.distance then return first.distance < second.distance end
    return first.index < second.index
  end)
  local names, seen = {}, {}
  for _, candidate in ipairs(nearby) do
    local name = candidate.name
    if not seen[name] then
      seen[name] = true
      names[#names + 1] = name
    end
  end
  return names, true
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
ToDo.Targeting.manualTaskRouteKey = nil
ToDo.Targeting.CurrentSteps = function()
  if ToDo._taskListMode == true then
    return type(ToDo._taskListSteps) == "table" and ToDo._taskListSteps or {}
  end
  return routeSteps
end
ToDo.Navigation = ToDo.Navigation or {}
ToDo.Navigation.manualRouteKey = type(ToDo.Navigation.manualRouteKey) == "string"
  and ToDo.Navigation.manualRouteKey or nil
ToDo.Navigation.manualSourceCategory =
  type(ToDo.Navigation.manualSourceCategory) == "string"
    and ToDo.Navigation.manualSourceCategory or nil
ToDo.Navigation.manualSourceStepIndex =
  tonumber(ToDo.Navigation.manualSourceStepIndex)
    and math.floor(tonumber(ToDo.Navigation.manualSourceStepIndex)) or nil

ToDo.Navigation.Steps = function()
  if ToDo._taskListMode == true then
    return type(ToDo._taskListSteps) == "table" and ToDo._taskListSteps or {}
  end
  return routeSteps
end

ToDo.Navigation.FindStepIndex = function(routeKey, steps)
  if type(routeKey) ~= "string" or routeKey == "" then return nil end
  for index, step in ipairs(steps or {}) do
    if type(step) == "table" and step.routeKey == routeKey then
      return index
    end
  end
end

ToDo.Navigation.IsTaskListStepFuture = function(step)
  if type(step) ~= "table" then return false end
  if step.status == "future" then return true end
  return step.recipeUseLocked == true
    or step.futureTurnIn == true
    or ToDo.TaskListEstimates.GetCurrent(step, "nearestBlocked") == true
    or (step.preQuestCollectible ~= true
      and (step.futureUntilAccepted == true
        or (step.futureQuestStage == true and step.kind ~= "dungeonEntry")))
end

ToDo.Navigation.IsTaskListStepVisible = function(
    step, settings, availableQuestCategoriesByID)
  if type(step) ~= "table" or step.craftChainObsolete == true then return false end
  settings = type(settings) == "table" and settings or db or {}
  availableQuestCategoriesByID =
    type(availableQuestCategoriesByID) == "table"
      and availableQuestCategoriesByID or {}
  local complete = ToDo.Navigation.IsTaskListStepComplete(step)
  if settings.nearestHideCompleted ~= false and complete then return false end
  if settings.nearestHideFuture ~= false
    and ToDo.Navigation.IsTaskListStepFuture(step) then return false end
  if settings.nearestHideOtherOptions == false
    and (step.kind == "craft" or step.kind == "craftReagent") then
    return false
  end
  local filters = settings.taskListAvailableFilters
  local routeSettings = ToDo.RouteSettings
  if step.kind == "availableQuest"
    and type(routeSettings.IsAvailableQuestVisible) == "function" then
    return routeSettings.IsAvailableQuestVisible(step, filters)
  end
  local plannedQuestID = tonumber(step.plannedForAvailableQuestID)
  if plannedQuestID
    and type(routeSettings.IsAvailableQuestCategoriesVisible) == "function" then
    local categories = step.availableQuestCategories
      or availableQuestCategoriesByID[plannedQuestID]
    return routeSettings.IsAvailableQuestCategoriesVisible(categories, filters)
  end
  return true
end

ToDo.Navigation.IsTaskListStepComplete = function(step)
  if type(step) ~= "table" then return false end
  if step.kind == "recipeVendorReminder" then
    local recipeCatalog = ToDo.RecipeCatalog
    local recipeID = tonumber(step.recipeID)
    if recipeID and type(recipeCatalog) == "table"
      and type(recipeCatalog.IsKnown) == "function"
      and recipeCatalog.IsKnown(recipeID) then
      return true
    end
  end
  if step.objectiveSatisfied == true or step.heldItemsCovered == true then return true end
  if step.objectiveCurrentKnown == false then return false end
  local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
  local required = tonumber(step.inventoryRequired or step.objectiveRequired)
  return required and required > 0 and current and current >= required or false
end

ToDo.Navigation.AutomaticStepIndex = function(steps)
  steps = steps or ToDo.Navigation.Steps()
  if ToDo._taskListMode == true then
    local availableQuestCategoriesByID = {}
    for _, candidate in ipairs(steps) do
      if type(candidate) == "table" and candidate.kind == "availableQuest" then
        local questID = tonumber(candidate.questID)
        if questID then
          availableQuestCategoriesByID[questID] =
            candidate.availableQuestCategories
        end
      end
    end
    for index, step in ipairs(steps) do
      local recipeWorkflowOnly = type(step) == "table"
        and (step.kind == "recipeLearn" or step.kind == "recipeUse"
          or step.kind == "recipeVendorReminder"
            and (step.recipeItemInBags == true
              or ToDo.Navigation.IsTaskListStepComplete(step))
          or step.kind == "recipeAcquisition"
            and ToDo.Navigation.IsTaskListStepComplete(step)
          or step.kind == "recipeBankRetrieve"
            and ToDo.Navigation.IsTaskListStepComplete(step))
      if not recipeWorkflowOnly
        and not ToDo.Navigation.IsTaskListStepFuture(step)
        and ToDo.Navigation.IsTaskListStepVisible(
          step, db, availableQuestCategoriesByID) then
        return index
      end
    end
    return nil
  end
  for index, step in ipairs(steps) do
    if type(step) == "table" and step.objectiveSatisfied ~= true then
      return index
    end
  end
end

ToDo.Navigation.ToggleManualTask = function(step)
  local routeKey = type(step) == "table" and step.routeKey
  if type(routeKey) ~= "string" or routeKey == "" then
    return false, nil
  end
  if ToDo.Navigation.manualRouteKey == routeKey then
    if ToDo.Navigation.manualSourceCategory then
      ToDo.Navigation.manualSourceCategory = nil
      ToDo.Navigation.manualSourceStepIndex = nil
      return true, true
    end
    ToDo.Navigation.manualRouteKey = nil
    ToDo.Navigation.manualSourceStepIndex = nil
    return true, false
  end
  ToDo.Navigation.manualRouteKey = routeKey
  ToDo.Navigation.manualSourceCategory = nil
  ToDo.Navigation.manualSourceStepIndex = nil
  return true, true
end
ToDo.Navigation.IsManualTaskSelected = function(step)
  local routeKey = type(step) == "table" and step.routeKey
  if type(routeKey) ~= "string" or not ToDo.Navigation.manualRouteKey then
    return false
  end
  local steps = ToDo.Navigation.Steps()
  local selectedIndex = ToDo.Navigation.FindStepIndex(
    ToDo.Navigation.manualRouteKey, steps)
  local visited = {}
  while selectedIndex and not visited[selectedIndex] do
    visited[selectedIndex] = true
    local selected = steps[selectedIndex]
    if selected.routeKey == routeKey then return true end
    selectedIndex = ToDo.Navigation.FindStepIndex(selected.parentRouteKey, steps)
  end
  return false
end
ToDo.Navigation.IsManualSourceSelected = function(step, category, sourceStepIndex)
  return type(step) == "table"
    and step.routeKey == ToDo.Navigation.manualRouteKey
    and category == ToDo.Navigation.manualSourceCategory
    and (sourceStepIndex == nil
      or tonumber(sourceStepIndex) == ToDo.Navigation.manualSourceStepIndex)
end

ToDo.Navigation.TaskListSourceOptions = function(index)
  local edges = ToDo._taskListMode == true
    and ToDo._taskListEdges or ToDo.RouteOrdering.TaskEdges
  local options = type(edges) == "table" and type(edges.sourceOptions) == "table"
    and edges.sourceOptions[index]
  return type(options) == "table" and options or {}
end

ToDo.Navigation.SelectedManualSourceTarget = function(step, index)
  local category = ToDo.Navigation.manualSourceCategory
  if type(category) ~= "string" then return nil end
  local selectedOption
  for _, option in ipairs(ToDo.Navigation.TaskListSourceOptions(index)) do
    if type(option) == "table" and option.category == category then
      selectedOption = option
      break
    end
  end
  if not selectedOption then
    return nil, nil, "The selected source alternative is no longer available."
  end

  local selectedStep
  local sourceStepIndex = ToDo.Navigation.manualSourceStepIndex
  if sourceStepIndex then
    selectedStep = type(selectedOption.steps) == "table"
      and selectedOption.steps[sourceStepIndex]
    if not selectedStep then
      return nil, nil, "The selected source step is no longer available."
    end
  end
  local point = selectedStep and selectedStep.point or nil
  if not selectedStep then point = selectedOption.point end
  if not selectedStep and not point and type(selectedOption.steps) == "table" then
    point = selectedOption.steps[1]
      and selectedOption.steps[1].point
  end
  if not HasWorldPoint(point) then
    return nil, nil, selectedStep
      and "This item source step has no mapped location."
      or "This item source has no mapped location."
  end
  return point, selectedStep and (selectedStep.label or selectedStep.category)
    or selectedOption.title or category
end

ToDo.Navigation.PreserveManualSelectionWithoutLocation = function(index, reason)
  local step = ToDo.Navigation.Steps()[index]
  local _, warning = ClearToDoRouteDisplays()
  activeStepIndex = index
  walkNavigation = {
    stepIndex = index,
    routeKey = step.routeKey,
    point = nil,
    taskList = true,
    manualSourceCategory = ToDo.Navigation.manualSourceCategory,
    manualSourceStepIndex = ToDo.Navigation.manualSourceStepIndex,
  }
  if warning and warning ~= "" then reason = reason .. " " .. warning end
  return true, reason
end

ToDo.Navigation.NavigateToTrackedTask = function()
  local steps = ToDo.Navigation.Steps()
  local index, navigationPoint, navigationTitle
  if ToDo.Navigation.manualRouteKey then
    index = ToDo.Navigation.FindStepIndex(ToDo.Navigation.manualRouteKey, steps)
    if not index or steps[index].objectiveSatisfied == true then
      ToDo.Navigation.manualRouteKey = nil
      ToDo.Navigation.manualSourceCategory = nil
      ToDo.Navigation.manualSourceStepIndex = nil
      index = nil
    elseif ToDo.Navigation.manualSourceCategory then
      local reason
      navigationPoint, navigationTitle, reason =
        ToDo.Navigation.SelectedManualSourceTarget(steps[index], index)
      if not navigationPoint then
        if reason == "This item source has no mapped location."
          or reason == "This item source step has no mapped location." then
          return ToDo.Navigation.PreserveManualSelectionWithoutLocation(index,
            reason .. " Continue this part manually.")
        end
        return false, reason
      end
    elseif ToDo._taskListMode == true then
      local point = ToDo.RouteOrdering.WalkTarget(steps[index])
      if not HasWorldPoint(point) then
        return ToDo.Navigation.PreserveManualSelectionWithoutLocation(index,
          "This task has no mapped location. Continue it manually.")
      end
    end
  end
  index = index or ToDo.Navigation.AutomaticStepIndex(steps)
  if not index then
    ClearToDoRouteDisplays()
    return false, "There is no task to navigate to."
  end
  return RouteToStep(index, navigationPoint, navigationTitle)
end

ToDo.Navigation.ToggleTask = function(step, index)
  local routeKey = type(step) == "table" and step.routeKey
  local previousRouteKey = ToDo.Navigation.manualRouteKey
  local previousSourceCategory = ToDo.Navigation.manualSourceCategory
  local previousSourceStepIndex = ToDo.Navigation.manualSourceStepIndex
  local selected, manual = ToDo.Navigation.ToggleManualTask(step)
  if not selected then return false, nil, "The selected task has no stable route key." end
  local steps = ToDo.Navigation.Steps()
  local targetIndex
  if manual then
    targetIndex = ToDo.Navigation.FindStepIndex(routeKey, steps)
    if not targetIndex and type(steps[index]) == "table"
      and steps[index].routeKey == routeKey then
      targetIndex = index
    end
  else
    targetIndex = ToDo.Navigation.AutomaticStepIndex(steps)
  end
  if not targetIndex then
    if not manual then
      local _, clearWarning = ClearToDoRouteDisplays()
      if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
      local message = "There is no task to navigate to."
      if clearWarning and clearWarning ~= "" then
        message = message .. " " .. tostring(clearWarning)
      end
      return true, false, message
    end
    ToDo.Navigation.manualRouteKey = previousRouteKey
    ToDo.Navigation.manualSourceCategory = previousSourceCategory
    ToDo.Navigation.manualSourceStepIndex = previousSourceStepIndex
    return false, nil, "There is no task to navigate to."
  end
  local routed, message
  if manual and ToDo._taskListMode == true then
    routed, message = ToDo.Navigation.NavigateToTrackedTask()
  else
    routed, message = RouteToStep(targetIndex)
  end
  if not routed then
    if not manual then
      local _, clearWarning = ClearToDoRouteDisplays()
      if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
      if clearWarning and clearWarning ~= "" then
        message = tostring(message) .. " " .. tostring(clearWarning)
      end
      return true, false, message
    end
    ToDo.Navigation.manualRouteKey = previousRouteKey
    ToDo.Navigation.manualSourceCategory = previousSourceCategory
    ToDo.Navigation.manualSourceStepIndex = previousSourceStepIndex
    return false, nil, message
  end
  if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
  return true, manual, message
end
ToDo.Navigation.ToggleSourceOption = function(step, index, option, sourceStepIndex)
  local routeKey = type(step) == "table" and step.routeKey
  local category = type(option) == "table" and option.category
  if type(routeKey) ~= "string" or routeKey == ""
    or type(category) ~= "string" or category == "" then
    return false, nil, "The selected source option has no stable identity."
  end

  local previousRouteKey = ToDo.Navigation.manualRouteKey
  local previousCategory = ToDo.Navigation.manualSourceCategory
  local previousSourceStepIndex = ToDo.Navigation.manualSourceStepIndex
  local sameSelection = previousRouteKey == routeKey
    and previousCategory == category
    and previousSourceStepIndex == sourceStepIndex
  if sameSelection then
    ToDo.Navigation.manualRouteKey = nil
    ToDo.Navigation.manualSourceCategory = nil
    ToDo.Navigation.manualSourceStepIndex = nil
  else
    ToDo.Navigation.manualRouteKey = routeKey
    ToDo.Navigation.manualSourceCategory = category
    ToDo.Navigation.manualSourceStepIndex = sourceStepIndex
  end

  local routed, message = ToDo.Navigation.NavigateToTrackedTask()
  if not routed then
    if sameSelection then
      local _, clearWarning = ClearToDoRouteDisplays()
      if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
      local autoMessage = "Auto-tracking the top task."
      if clearWarning and clearWarning ~= "" then
        autoMessage = autoMessage .. " " .. tostring(clearWarning)
      end
      return true, false, autoMessage
    end
    ToDo.Navigation.manualRouteKey = previousRouteKey
    ToDo.Navigation.manualSourceCategory = previousCategory
    ToDo.Navigation.manualSourceStepIndex = previousSourceStepIndex
    return false, nil, message
  end
  if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
  return true, not sameSelection, message
end
ToDo.Targeting.NamesForStep = StepTargetNames
ToDo.Targeting.NamesForRoute = RouteTargetNames
ToDo.Targeting.MacroText = TargetMacroText
ToDo.Targeting.OnUpdate = function(self, elapsed)
  self.targetElapsed = (self.targetElapsed or 0) + elapsed
  if self.targetElapsed < 1 then return end
  self.targetElapsed = 0
  if ToDo.Ports.InCombat() or #ToDo.Targeting.CurrentSteps() == 0 then return end
  local point, reason = ToDo.WorldContext.Player()
  local previous = self.targetPosition
  if not HasWorldPoint(point) then
    reason = reason or "The player position is invalid."
    if ToDo.Targeting.lastPositionError ~= reason then
      ToDo.LogDiagnostic("Target button", "Nearby targets unavailable: " .. tostring(reason))
      ToDo.Targeting.lastPositionError = reason
    end
    self.targetPosition = nil
    ToDo.Targeting.UpdateSavedMacro()
    return
  end
  ToDo.Targeting.lastPositionError = nil
  if not HasWorldPoint(previous) or point.c ~= previous.c
    or point.x ~= previous.x or point.y ~= previous.y then
    self.targetPosition = { c = point.c, x = point.x, y = point.y }
    ToDo.Targeting.UpdateSavedMacro(point)
  end
end
ToDo.Targeting.UpdateSavedMacro = function(playerPoint)
  if ToDo.Ports.InCombat() then return end
  if type(ToDo.Targeting.InitializeButton) ~= "function"
    or type(ToDo.Targeting.SyncButton) ~= "function" then
    if not ToDo.Targeting.reportedMissingButtonModule then
      ToDo.LogDiagnostic("Target button", "Target button synchronization is unavailable.")
      ToDo.Targeting.reportedMissingButtonModule = true
    end
    return
  end
  ToDo.Targeting.reportedMissingButtonModule = nil
  local taskListMode = ToDo._taskListMode == true
  local targetSteps = ToDo.Targeting.CurrentSteps()
  local routeHasSteps = #targetSteps > 0
  if not ToDo.Targeting.button then
    local initialized, reason = ToDo.Targeting.InitializeButton(
      ToDo.Ports.Get("wow"), ToDo.Targeting.OnUpdate, false, routeHasSteps)
    if not initialized then
      if ToDo.Targeting.lastButtonError ~= reason then
        ToDo.LogDiagnostic("Target button", tostring(reason))
        ToDo.Targeting.lastButtonError = reason
      end
      return
    end
    ToDo.Targeting.lastButtonError = nil
  end
  if type(ToDo.Targeting.SetWatcherActive) == "function" then
    local watcherUpdated, watcherReason =
      ToDo.Targeting.SetWatcherActive(routeHasSteps)
    if not watcherUpdated then
      local reason = tostring(watcherReason or "Target watcher could not be updated.")
      if ToDo.Targeting.lastWatcherError ~= reason then
        ToDo.LogDiagnostic("Target button", reason)
      end
      ToDo.Targeting.lastWatcherError = reason
    else
      ToDo.Targeting.lastWatcherError = nil
    end
  end
  if not HasWorldPoint(playerPoint) then
    local reason
    playerPoint, reason = ToDo.WorldContext.Player()
    reason = reason or "The player position is invalid."
    if not HasWorldPoint(playerPoint) and ToDo.Targeting.lastPositionError ~= reason then
      ToDo.LogDiagnostic("Target button", "Nearby targets unavailable: " .. tostring(reason))
      ToDo.Targeting.lastPositionError = reason
    elseif HasWorldPoint(playerPoint) then
      ToDo.Targeting.lastPositionError = nil
    end
  end
  local projection = ToDo.AvailableQuest.projection
  local inputService = ToDo.RoutePlannerInputSnapshot
  local currentInputs = type(inputService) == "table"
    and type(inputService.Get) == "function" and inputService.Get()
  local inputContext = type(currentInputs) == "table" and currentInputs.planningContext
  local inputProjection = type(inputContext) == "table"
    and inputContext.availableQuestProjection
  if type(inputProjection) == "table" then projection = inputProjection end
  local availability = type(projection) == "table" and projection.availability
  local state = type(projection) == "table" and projection.state
  local missingProjection = type(availability) ~= "table"
    or type(availability.available) ~= "table" or type(state) ~= "table"
    or type(state.activeQuests) ~= "table"
  if missingProjection and not ToDo.Targeting.reportedMissingProjection then
    for _, step in ipairs(targetSteps) do
      if type(step) == "table" and step.kind == "availableQuest" then
        ToDo.LogDiagnostic("Target button",
          "Nearby quest pickups are unavailable: quest availability state is missing.")
        ToDo.Targeting.reportedMissingProjection = true
        break
      end
    end
  elseif not missingProjection then
    ToDo.Targeting.reportedMissingProjection = nil
  end
  local function targetQuestSnapshot(questID)
    local snapshot, reason = ToDo.QuestRoute.QuestLogSnapshot(questID, nil, true)
    if not snapshot then
      local message = "Cannot check quest #" .. tostring(questID) .. ": "
        .. tostring(reason or "Quest-log snapshot unavailable.")
      if ToDo.Targeting.lastQuestError ~= message then
        ToDo.LogDiagnostic("Target button", message)
        ToDo.Targeting.lastQuestError = message
      end
    end
    return snapshot
  end
  local targetNames = RouteTargetNames(targetSteps, activeStepIndex,
    not taskListMode and windows.frame and windows.frame.buildingRoute == true,
    playerPoint, projection, targetQuestSnapshot)
  local targetMacro, selectedTargetNames = TargetMacroText(targetNames)
  local macroBody = targetMacro or "/stopmacro"
  local buttonOK, buttonReason = ToDo.Targeting.SyncButton(macroBody, false)
  if not buttonOK then
    ToDo.LogDiagnostic("Target button", tostring(buttonReason))
    return
  end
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
      "Updated macro \"tar\" (index %d) for route targets: %s.",
      macroIndex, #selectedTargetNames > 0
        and table.concat(selectedTargetNames, ", ") or "no NPC target; macro disabled"))
  end
end

ToDo.QuestOpening = ToDo.QuestOpening or {}
ToDo.QuestOpening.QuestIDForStep = function(step)
  if type(step) ~= "table" then return nil end
  local questID = tonumber(step.questID)
  if Number(questID) and questID > 0 and questID == math.floor(questID) then
    return questID
  end
end
ToDo.QuestOpening.IsCurrentQuest = function(questID)
  questID = tonumber(questID)
  if not Number(questID) or questID <= 0 or questID ~= math.floor(questID) then
    return false
  end
  local game = ToDo.Ports.Get("wow")
  local questLog = type(game) == "table" and game.C_QuestLog
  local getIndex = type(questLog) == "table"
    and questLog.GetLogIndexForQuestID
  if type(getIndex) ~= "function" then
    getIndex = type(game) == "table" and game.GetQuestLogIndexByID
      or GetQuestLogIndexByID
  end
  if type(getIndex) ~= "function" then
    return false, "Quest-log lookup is unavailable."
  end
  local checked, index = pcall(getIndex, questID)
  if not checked then
    return false, "Could not check the quest log: " .. tostring(index)
  end
  index = tonumber(index)
  return Number(index) and index > 0 or false
end

ToDo.QuestOpening.ShowStepTooltip = function(owner, step, questEstimate)
  if type(step) ~= "table" then return false end
  local questID = ToDo.QuestOpening.QuestIDForStep(step)
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  if type(GameTooltip.ClearLines) == "function" then GameTooltip:ClearLines() end
  if questID then
    GameTooltip:AddLine("Quest ID: " .. tostring(questID), 0.75, 0.8, 0.82, true)
  end
  local recipeID = tonumber(step.recipeID)
  if Number(recipeID) and recipeID > 0 and recipeID == math.floor(recipeID) then
    GameTooltip:AddLine("Recipe ID: " .. tostring(recipeID), 0.75, 0.8, 0.82, true)
  end
  local recipeItemID = tonumber(step.recipeItemID)
  if Number(recipeItemID) and recipeItemID > 0 and recipeItemID == math.floor(recipeItemID) then
    GameTooltip:AddLine("Recipe item ID: " .. tostring(recipeItemID), 0.75, 0.8, 0.82, true)
  end
  if type(step.kind) == "string" then
    local taskType = step.kind:gsub("(%l)(%u)", "%1 %2")
    taskType = taskType:sub(1, 1):upper() .. taskType:sub(2)
    if step.recipeUseLocked or step.futureTurnIn or step.futureUntilAccepted
      or (step.kind == "objective" and step.futureQuestStage) then
      taskType = taskType .. " (future)"
    end
    GameTooltip:AddLine("Task: " .. taskType, 0.75, 0.8, 0.82, true)
  end
  local title = step.unmappedTitle or step.title or step.objectiveText
    or step.questTitle or step.name
  if type(title) == "string" and title ~= "" then
    GameTooltip:AddLine(title, 1, 1, 1, true)
  end
  if type(step.questTitle) == "string" and step.questTitle ~= ""
    and step.questTitle ~= title then
    GameTooltip:AddLine("Quest: " .. step.questTitle, 0.85, 0.85, 0.85, true)
  end
  if type(step.objectiveText) == "string" and step.objectiveText ~= ""
    and step.objectiveText ~= title then
    GameTooltip:AddLine("Objective: " .. step.objectiveText, 0.85, 0.85, 0.85, true)
  end
  local progressText = type(step.progressText) == "string"
    and step.progressText ~= "" and step.progressText or nil
  local bankCount = 0
  local itemID = step.kind == "objective" and tonumber(step.objectiveItemID)
  if Number(itemID) and itemID > 0 and type(ToDo.BankItemCount) == "function" then
    local count = ToDo.BankItemCount(itemID)
    bankCount = tonumber(count) or 0
  end
  if bankCount > 0 then
    if not progressText then
      local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
      local required = tonumber(step.inventoryRequired or step.objectiveRequired)
      if current and required then
        progressText = string.format("%s/%s", tostring(current), tostring(required))
      end
    end
    local bankText = string.format("[%d in bank]", math.floor(bankCount))
    progressText = progressText and (progressText .. " " .. bankText) or bankText
  end
  if progressText then
    GameTooltip:AddLine("Progress: " .. progressText, 0.75, 0.8, 0.82, true)
  end
  local stepPoint = ToDo.TaskListEstimates.GetCurrent(step, "point")
  local point = type(stepPoint) == "table" and stepPoint or {}
  local location = step.targetName or point.targetName or point.n or point.name
  if type(location) == "string" and location ~= "" then
    GameTooltip:AddLine("Location: " .. location, 0.75, 0.8, 0.82, true)
  end
  local zone = StepZoneName(step)
  if type(zone) == "string" and zone ~= "" then
    GameTooltip:AddLine("Zone: " .. zone, 0.75, 0.8, 0.82, true)
  end
  if type(step.unmappedSource) == "string" and step.unmappedSource ~= "" then
    GameTooltip:AddLine("Source: " .. step.unmappedSource, 0.75, 0.8, 0.82, true)
  end
  if type(step.unmappedReason) == "string" and step.unmappedReason ~= "" then
    GameTooltip:AddLine("Why: " .. step.unmappedReason, 0.9, 0.65, 0.5, true)
  end
  for index, detail in ipairs(type(step.details) == "table" and step.details or {}) do
    if index > 5 then break end
    if type(detail) == "string" and detail ~= "" then
      GameTooltip:AddLine(detail, 0.75, 0.8, 0.82, true)
    end
  end
  if type(questEstimate) == "table" then
    if type(questEstimate.completionTime) == "string" then
      GameTooltip:AddLine("Estimated remaining time: "
        .. questEstimate.completionTime, 0.75, 0.8, 0.82, true)
    end
    if Number(questEstimate.reward) and questEstimate.reward >= 0 then
      GameTooltip:AddLine("Quest XP: "
        .. tostring(math.floor(questEstimate.reward + 0.5)) .. " XP",
        0.75, 0.8, 0.82, true)
      if Number(questEstimate.rewardPerHour) and questEstimate.rewardPerHour >= 0 then
        GameTooltip:AddLine("XP/time: ~"
          .. tostring(math.floor(questEstimate.rewardPerHour + 0.5)) .. " XP/hour",
          0.65, 0.7, 0.72, true)
      end
    end
  end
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

ToDo.RouteTravelSeconds = function(from, to, planner, transportAware)
  if transportAware and HasWorldPoint(from) and HasWorldPoint(to)
    and type(routeTravelTime) == "function" then
    local ok, seconds = pcall(routeTravelTime, from, to)
    if ok and Number(seconds) and seconds >= 0 and seconds < UNREACHABLE_TRAVEL_TIME then
      return seconds
    end
  end

  local geometry = WorldGeometry
  if not HasWorldPoint(from) or not HasWorldPoint(to) or from.c ~= to.c
    or type(geometry) ~= "table" or type(ToDo.WorldContext) ~= "table"
    or type(ToDo.WorldContext.Movement) ~= "function"
    or type(geometry.WalkTime) ~= "function" or type(geometry.Distance) ~= "function" then
    return
  end
  local distanceOK, distance = pcall(geometry.Distance, from, to)
  if not distanceOK or not Number(distance) or distance < 0 then return end
  local movementOK, movement = pcall(ToDo.WorldContext.Movement)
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
  if type(edge) == "table" and edge.missingLocation then
    local message = "Location unavailable · time unavailable"
    if usesHearthstone then
      return "Use Hearthstone to " .. tostring(from.n or "your bind location")
        .. " · then " .. message, 2
    end
    return message, 1
  end
  if type(edge) ~= "table" then
    local geometry = WorldGeometry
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
  if type(ToDo.WorldContext) == "table" and type(ToDo.WorldContext.Player) == "function" then
    local ok, point = pcall(ToDo.WorldContext.Player)
    if ok and HasWorldPoint(point) then playerPoint = point end
  end

  local distance
  if HasWorldPoint(playerPoint) and HasWorldPoint(nextStep.point)
    and playerPoint.c == nextStep.point.c
    and type(WorldGeometry) == "table" and type(WorldGeometry.Distance) == "function" then
    local ok, value = pcall(WorldGeometry.Distance, playerPoint, nextStep.point)
    if ok and Number(value) and value >= 0 then distance = value end
  end
  local seconds = playerPoint
    and ToDo.RouteTravelSeconds(playerPoint, nextStep.point, nil, true)
  return ToDo.RouteGapSummary(distance, seconds)
end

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
      for messageLine in (tostring(log[index]) .. "\n"):gmatch("(.-)\n") do
        chatFrame:AddMessage("|cff66ccffToDoTracker|r " .. messageLine)
      end
    end
  end
  return true
end

ToDo.HandlePlannerCommand = function(message)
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
    local opened, reason = ToDo.AddonEventLog.Open()
    if not opened then
      ToDo.LogDiagnostic("Event logger", tostring(reason))
    else
      ToDo.LogDiagnostic("Event logger", "Opened the separate ToDoTracker Events tab.")
    end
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
    if windows.frame then windows.PlaceWindow() end
    if windows.settingsFrame then windows.PlaceSettingsWindow() end
    if windows.launcher then windows.PlaceLauncher() end
    return
  end
  windows.ToggleWindow()
end

ToDo.ScheduleTaxiDialogCapture = function(trigger, routeEventTrace, eventInfo)
  taxiCaptureGeneration = taxiCaptureGeneration + 1
  local generation = taxiCaptureGeneration
  local routeSignatureBeforeCapture = ToDo.RouteEventTraceState.RouteSignature(routeSteps)
  local traceFinished = false
  local captureComplete = false
  if routeEventTrace then
    routeEventTrace.sources = ToDo.RouteEventDiagnostics.SourceNames(
      ToDo.RouteEventPolicy.SourcesToRefresh(
        trigger, routeRefreshCoordinator.enabled()))
  end
  FlightPathLog("taxi-event", {
    name = trigger,
    uiMapSystem = type(eventInfo) == "table" and eventInfo.uiMapSystem,
    nodeID = type(eventInfo) == "table" and eventInfo.nodeID,
    flightPathsEnabled = db and db.goalFilters and FlightPathsEnabled(),
    autoRouteEnabled = autoRouteEnabled,
  })
  local finalCaptureScheduled = false
  local function capture(delay)
    if captureComplete then return end
    if generation ~= taxiCaptureGeneration then
      return
    end
    if not db then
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
    local changed, nativeTaxiAPI, snapshots, _, currentNodeIDs, addedNodeIDs =
      CaptureFlightPathDialog(nil, trigger, eventInfo)
    addedNodeIDs = type(addedNodeIDs) == "table" and addedNodeIDs or {}
    captureComplete = #addedNodeIDs > 0 or snapshots > 0 or delay >= 0.6
      or not finalCaptureScheduled
    local newNodeCount = #addedNodeIDs
    FlightPathLog("taxi-capture-attempt", {
      trigger = trigger, delay = delay, statusChanged = changed,
      nativeTaxiAPI = nativeTaxiAPI, snapshots = snapshots,
      currentNodeIDs = table.concat(currentNodeIDs or {}, ","),
      newNodeCount = newNodeCount,
    })
    local flightActionHandled = ToDo.RouteActionIntegration.ReconcileFlight(
      trigger, previousStatus, type(eventInfo) == "table" and eventInfo.nodeID)
    if changed or newNodeCount > 0 or flightActionHandled then
      ToDo.RouteActionIntegration.InvalidateActiveSearch(
        "Flight-master data changed; reload tasks to update Target Goals and the planned route.",
        trigger)
      windows.UpdateHeader()
      if windows.frame then
        SetStatus("Flight-master data changed. Reload tasks to update Target Goals; the route was not rebuilt.")
      end
      RenderOpenWindows()
    end
    if newNodeCount > 0 then
      captureComplete = true
      if routeEventTrace and not traceFinished then
        traceFinished = true
        routeEventTrace.waitMs = math.max(0,
          ToDo.RouteEventTraceState.NowMilliseconds()
            - routeEventTrace.receivedAt - routeEventTrace.handlerMs)
        ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(routeEventTrace,
          ToDo.RouteEventTraceState.RouteSignature(routeSteps) ~= routeSignatureBeforeCapture
            and "changed" or "unchanged")
      end
      FlightPathLog("task-reload-required", {
        trigger = trigger,
        reason = "flight-master data changed; task sources are not refreshed automatically",
      })
      return
    end
    if flightActionHandled then
      captureComplete = true
      windows.UpdateHeader()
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
    if snapshots > 0 or delay >= 0.6 or not finalCaptureScheduled then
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
        reason = changed and "flight-path statuses changed without adding taxi nodes"
          or "flight-path data did not change",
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

  local playerOK, playerPoint = pcall(ToDo.WorldContext.Player)
  if not playerOK or not HasWorldPoint(playerPoint) then
    return true, false, "Waiting for the client to determine the player position."
  end
  return true, true
end

function ToDo.QueueTaskListReload(loadRequest, refreshSources)
  loadRequest.reloadRequested = true
  if type(refreshSources) ~= "table" then
    loadRequest.reloadAllSources = true
    loadRequest.reloadSourceRefreshes = nil
  elseif not loadRequest.reloadAllSources then
    local queued = loadRequest.reloadSourceRefreshes or {}
    for key, refresh in pairs(refreshSources) do
      if refresh == true then queued[key] = true end
    end
    loadRequest.reloadSourceRefreshes = queued
  end
end

function ToDo.RestartTaskListLoad(loadRequest)
  ToDo._taskListLoadJob = nil
  local refreshSources
  if not loadRequest.reloadAllSources then
    refreshSources = loadRequest.reloadSourceRefreshes
  end
  return ToDo.LoadTaskList(refreshSources)
end

ToDo.LoadTaskList = function(refreshSources)
  if ToDo._taskListLoadJob then
    ToDo.QueueTaskListReload(ToDo._taskListLoadJob, refreshSources)
    if ToDo._taskListLoadJob.stage == "snapshot"
      and ToDo._taskListLoadJob.snapshotJob then
      ToDo._taskListLoadJob.snapshotJob.cancelRequested = true
      SetStatus("Refreshing task settings...")
      return true
    end
    if ToDo._taskListTravelModelJob
      and ToDo._taskListTravelModelJob == ToDo._taskListLoadJob.travelJob then
      local job = ToDo._taskListLoadJob.travelJob
      job.cancelled = true
      job.cancelRequested = true
      SetStatus("Refreshing task settings...")
      return true
    end
    return true
  end
  if activePlannerInputSnapshotJob then
    ToDo.RouteSourceCache.Queue(refreshSources)
    SetStatus("Tasks are already loading.")
    return false, "Tasks are already loading."
  end
  if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
    ToDo.StopNearestTaskListEstimateRefresh()
  end
  if type(ToDo.StopTaskListQuestCompletionEstimate) == "function" then
    ToDo.StopTaskListQuestCompletionEstimate()
  end
  if ToDo._taskListTravelModelJob then
    ToDo.RouteSourceCache.Queue(refreshSources)
    SetStatus("Travel estimates are already loading.")
    return false, "Travel estimates are already loading."
  end
  if ToDo._taskListOrderingJob then
    ToDo._taskListOrderingJob.cancelRequested = true
    ToDo._taskListOrderingJob.completed = true
    ToDo._taskListOrderingJob = nil
  end
  if windows.frame and windows.frame.buildingRoute then
    ToDo.RouteSourceCache.Queue(refreshSources)
    SetStatus("Wait for the route build to finish before loading tasks.")
    return false, "A route build is active."
  end
  local futureTasksJob = ToDo._taskListFutureTasksJob
  if type(futureTasksJob) == "table" then
    futureTasksJob.completed = true
    futureTasksJob.cancelRequested = true
  end
  ToDo._taskListFutureTasksJob = nil
  ToDo._taskListFutureTasksCache = nil
  local loadRequest = { stage = "snapshot" }
  ToDo._taskListLoadJob = loadRequest
  ToDo._taskListMode = true
  ToDo._taskListPathActive = false
  ToDo._taskListSteps = {}
  ToDo._taskListOrderTravelTime = nil
  ToDo._taskListEdges = nil
  ToDo._taskListSourceTasks = nil
  ToDo._taskListSupplementalTasks = {}
  ToDo._taskListTravelTime = nil
  ToDo._taskListTravelPath = nil
  ToDo.TaskListEstimates.Reset()
  ToDo._taskListWalkingTime = nil
  ToDo._taskListQuestCompletionCache = nil
  SetStatus("Loading nearby tasks...")
  if windows.frame and windows.frame:IsShown() then
    RenderOpenWindows()
  end
  local function recipeVendorTasks(snapshot)
    local explorer = ToDo.TaskExplorer
    if type(explorer) ~= "table"
      or type(explorer.GetRecipeVendorTasks) ~= "function" then
      return {}, nil
    end
    local tasks, warning = explorer.GetRecipeVendorTasks(snapshot)
    if type(tasks) ~= "table" then
      return {}, warning or "Recipe vendor reminders could not be loaded."
    end
    return tasks, warning
  end
  local function publishPath(snapshot, travelTime, modelError,
      walkingTime, travelPath)
    local taskListSeed = type(snapshot.taskListSeedTasks) == "table"
      and snapshot.taskListSeedTasks or snapshot.tasks
    local pathTasks = {}
    for index, task in ipairs(type(taskListSeed) == "table" and taskListSeed or {}) do
      pathTasks[index] = type(task) == "table"
        and ToDo.RouteSourceCache.CopyFields(task) or task
    end
    local recipeTasks, recipeWarning = recipeVendorTasks(snapshot)
    ToDo._taskListSupplementalTasks = recipeTasks
    for _, task in ipairs(recipeTasks) do
      pathTasks[#pathTasks + 1] = task
    end
    ToDo._taskListSourceTasks = pathTasks
    local explorer = ToDo.TaskExplorer
    if type(explorer) == "table"
      and type(explorer.UsePlannerInputSnapshot) == "function" then
      local updated, updateError = explorer.UsePlannerInputSnapshot(snapshot)
      if updated ~= true then
        ToDo._taskListLoadJob = nil
        SetStatus("Could not update Settings from the loaded task snapshot.")
        if type(ToDo.LogDiagnostic) == "function" then
          ToDo.LogDiagnostic("Task list path error",
            tostring(updateError or "The settings snapshot could not be updated."))
        end
        return
      end
    end
    local context = type(snapshot) == "table" and snapshot.planningContext
    unmappedGroups = GroupUnmappedRows(
      type(context) == "table" and context.unmappedRows or {})
    ToDo._taskListLoadJob = nil
    ToDo._taskListTravelTime = travelTime
    ToDo._taskListWalkingTime = walkingTime
    ToDo._taskListTravelPath =
      type(travelPath) == "function" and travelPath or nil
    ToDo.RouteOrdering.TravelPath =
      type(travelPath) == "function" and travelPath or nil
    ToDo.RouteOrdering.TravelLegCache = nil
    ToDo.RouteOrdering.TaskEdges = nil
    ToDo.SetTaskListOrdering("path", false, {
      initialLoad = true, recipeWarning = recipeWarning,
    })
    if type(travelPath) ~= "function" then
      local detail = tostring(modelError
        or "The travel model did not provide navigation legs.")
      local logged = type(ToDo.LogDiagnostic) == "function"
        and ToDo.LogDiagnostic("Task list travel estimate error", detail) ~= false
      local status = logged
        and "Transport-aware navigation is unavailable. See /todotracker log."
        or "Transport-aware navigation is unavailable; diagnostic logging is unavailable."
      if recipeWarning then
        status = status .. " Recipe reminder note: " .. tostring(recipeWarning)
      end
      SetStatus(status)
    end
  end
  local function publish(snapshot, origin, travelTime, modelError,
      walkingTime, travelPath)
    if ToDo._taskListLoadJob ~= loadRequest then return end
    if loadRequest.reloadRequested then
      ToDo.RestartTaskListLoad(loadRequest)
      return
    end
    local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
      db and db.taskListOrdering)
    if ordering == "path" then
      loadRequest.stage = "path"
      publishPath(snapshot, travelTime, modelError, walkingTime, travelPath)
      return
    end
    ToDo._taskListLoadJob = nil
    if not ToDo._taskListMode then return end
    local taskListSeed = type(snapshot.taskListSeedTasks) == "table"
      and snapshot.taskListSeedTasks or snapshot.tasks
    local taskListTasks = {}
    for index, task in ipairs(type(taskListSeed) == "table" and taskListSeed or {}) do
      taskListTasks[index] = type(task) == "table"
        and ToDo.RouteSourceCache.CopyFields(task) or task
    end
    local recipeTasks, recipeWarning = recipeVendorTasks(snapshot)
    ToDo._taskListSupplementalTasks = recipeTasks
    for _, task in ipairs(recipeTasks) do
      taskListTasks[#taskListTasks + 1] = task
    end
    local context = type(snapshot) == "table" and snapshot.planningContext
    unmappedGroups = GroupUnmappedRows(
      type(context) == "table" and context.unmappedRows or {})
    ToDo._taskListSourceTasks = taskListTasks
    ToDo._taskListTravelTime = travelTime
    ToDo._taskListWalkingTime = walkingTime
    ToDo._taskListTravelPath =
      type(travelPath) == "function" and travelPath or nil
    ToDo._taskListPathActive = false
    ToDo.RouteOrdering.TravelPath =
      type(travelPath) == "function" and travelPath or nil
    ToDo.RouteOrdering.TravelLegCache = nil
    ToDo.RouteOrdering.TaskEdges = nil
    autoRouteEnabled = false
    routeTravelTime = nil
    local initialLoad = {
      modelError = modelError,
      recipeWarning = recipeWarning,
    }
    local explorer = ToDo.TaskExplorer
    if type(explorer) == "table"
      and type(explorer.UsePlannerInputSnapshot) == "function" then
      local updated, updateError = explorer.UsePlannerInputSnapshot(snapshot)
      if updated ~= true then
        initialLoad.explorerError = "Target Goals could not be updated: "
          .. tostring(updateError or "unknown error") .. "."
      end
    end
    local started, orderingError =
      ToDo.SetTaskListOrdering(ordering, false, initialLoad)
    if started ~= true then
      local detail = tostring(orderingError or "The task list could not be ordered.")
      local logged = type(ToDo.LogDiagnostic) == "function"
        and ToDo.LogDiagnostic("Task list ordering error", detail) ~= false
      SetStatus(logged and "Could not order tasks. See /todotracker log."
        or "Could not order tasks; diagnostic logging is unavailable.")
    end
  end

  local function startTravelModel(snapshot, origin)
    loadRequest.stage = "travel"
    loadRequest.snapshot = snapshot
    ToDo._startTaskListTravelModel(snapshot, function(job)
      loadRequest.travelJob = job
    end, function(job, travelTime, modelError, walkingTime, travelPath)
      if loadRequest.travelJob == job then loadRequest.travelJob = nil end
      if ToDo._taskListLoadJob ~= loadRequest then return end
      if loadRequest.reloadRequested then
        ToDo.RestartTaskListLoad(loadRequest)
        return
      end
      if job.cancelled then
        if loadRequest.superseded then
          ToDo._taskListLoadJob = nil
        else
          startTravelModel(snapshot, origin)
        end
        return
      end
      if not ToDo._taskListMode then
        ToDo._taskListLoadJob = nil
        return
      end
      if type(travelTime) == "function"
        and type(ToDo.DungeonTravel) == "table"
        and type(ToDo.DungeonTravel.Wrap) == "function" then
        travelTime = ToDo.DungeonTravel.Wrap(travelTime)
      end
      publish(snapshot, origin, travelTime, modelError, walkingTime, travelPath)
    end)
  end

  local started, reason = ToDo.RouteAnalysis.BeginBuildPlannerInputSnapshot(
    nil, function(snapshot, loadError)
      if ToDo._taskListLoadJob ~= loadRequest then return end
      loadRequest.snapshotJob = nil
      if loadRequest.reloadRequested then
        ToDo.RestartTaskListLoad(loadRequest)
        return
      end
      if type(snapshot) ~= "table" then
        ToDo._taskListLoadJob = nil
        ToDo.RouteSourceCache.Queue(refreshSources)
        local detail = tostring(loadError or "Planner inputs are unavailable.")
        local logged = type(ToDo.LogDiagnostic) == "function"
          and ToDo.LogDiagnostic("Task list load error", detail) ~= false
        SetStatus(logged and "Could not load the task list. See /todotracker log."
          or "Could not load the task list; diagnostic logging is unavailable.")
        return
      end
      local hasBlacklist = false
      for _, blacklist in ipairs({
        type(db and db.availableQuestBlacklist) == "table"
          and db.availableQuestBlacklist or {},
        type(db and db.classSkillBlacklist) == "table"
          and db.classSkillBlacklist or {},
      }) do
        if next(blacklist) ~= nil then hasBlacklist = true break end
      end
      local filteredSnapshot, changed, filterError = snapshot, false, nil
      if hasBlacklist then
        filteredSnapshot, changed, filterError =
          ToDo.RouteActionIntegration.FilterBlacklistedPlannerInputs(snapshot)
      end
      if not filteredSnapshot then
        ToDo._taskListLoadJob = nil
        local detail = "Could not filter blacklisted tasks from loaded inputs: "
          .. tostring(filterError or "task filtering failed.")
        local logged = type(ToDo.LogDiagnostic) == "function"
          and ToDo.LogDiagnostic("Task list load error", detail) ~= false
        SetStatus(logged and "Could not load the task list. See /todotracker log."
          or "Could not load the task list; diagnostic logging is unavailable.")
        return
      end
      if changed then
        local saved, saveError =
          ToDo.RoutePlannerInputSnapshot.Set(filteredSnapshot, false)
        if not saved then
          ToDo._taskListLoadJob = nil
          local detail = "Could not publish filtered task-list inputs: "
            .. tostring(saveError or "snapshot publishing failed.")
          local logged = type(ToDo.LogDiagnostic) == "function"
            and ToDo.LogDiagnostic("Task list load error", detail) ~= false
          SetStatus(logged and "Could not load the task list. See /todotracker log."
            or "Could not load the task list; diagnostic logging is unavailable.")
          return
        end
        snapshot = saved
      else
        snapshot = filteredSnapshot
      end
      loadRequest.snapshot = snapshot
      local playerOK, playerPoint, playerError = pcall(ToDo.WorldContext.Player)
      local origin = playerOK and HasWorldPoint(playerPoint) and playerPoint or nil
      local originError = playerOK
        and (playerError or "Could not read a routeable player position.")
        or ("Could not read a routeable player position: " .. tostring(playerPoint))
      if not origin then
        publish(snapshot, nil, nil, originError)
      elseif type(snapshot.planningContext) ~= "table" then
        publish(snapshot, origin)
      else
        SetStatus("Preparing Task List travel data...")
        startTravelModel(snapshot, origin)
      end
    end, nil, refreshSources)
  if started and ToDo._taskListLoadJob == loadRequest and loadRequest.stage == "snapshot" then
    loadRequest.snapshotJob = reason
  end
  if not started then
    if ToDo._taskListLoadJob == loadRequest then ToDo._taskListLoadJob = nil end
    ToDo.RouteSourceCache.Queue(refreshSources)
    local detail = tostring(reason or "The planner input loader did not start.")
    local logged = type(ToDo.LogDiagnostic) == "function"
      and ToDo.LogDiagnostic("Task list load error", detail) ~= false
    SetStatus(logged and "Could not load the task list. See /todotracker log."
      or "Could not load the task list; diagnostic logging is unavailable.")
  end
  return started, reason
end

ToDo.RecipeWorkflowKinds = {
  recipeLearn = true,
  recipeAcquisition = true,
  recipeBankRetrieve = true,
  recipeUse = true,
  recipeVendorReminder = true,
}

ToDo.RecipeWorkflowSignature = function(tasks)
  local signature = {}
  for _, step in ipairs(type(tasks) == "table" and tasks or {}) do
    if type(step) == "table" and ToDo.RecipeWorkflowKinds[step.kind] then
      local point = step.point
      local fields = {}
      local function add(value)
        fields[#fields + 1] = tostring(value or "")
      end
      add(step.routeKey)
      add(step.kind)
      add(step.recipeResolution)
      add(step.recipeItemInBags)
      add(step.recipeItemInBank)
      add(step.recipeUseLocked)
      add(step.objectiveSatisfied)
      add(step.noLocation)
      add(step.objectiveText)
      add(step.progressText)
      add(point and point.c)
      add(point and point.x)
      add(point and point.y)
      add(point and (point.mapID or point.zone))
      add(point and (point.targetName or point.name or point.n))
      local candidates = type(step.routeCandidates) == "table"
        and step.routeCandidates or {}
      for _, candidate in ipairs(candidates) do
        add(candidate.c)
        add(candidate.x)
        add(candidate.y)
        add(candidate.mapID or candidate.zone)
        add(candidate.targetName or candidate.name or candidate.n)
      end
      signature[#signature + 1] = table.concat(fields, "\31")
    end
  end
  return table.concat(signature, "\30")
end

ToDo.RefreshRecipeTaskListWorkflows = function(changedItems, bagItems, bagItemIDs, force)
  if ToDo._taskListMode ~= true
    or type(ToDo._taskListSourceTasks) ~= "table" then
    return false
  end
  local oldSupplemental = ToDo._taskListSupplementalTasks or {}
  local hasLearnParent = false
  for _, task in ipairs(oldSupplemental) do
    if type(task) == "table" and task.kind == "recipeLearn" then
      hasLearnParent = true
      break
    end
  end
  if not hasLearnParent and force ~= true then return false end
  local hasMatchingItem = type(changedItems) ~= "table"
  if force == true then hasMatchingItem = true end
  if not hasMatchingItem then
    for _, task in ipairs(oldSupplemental) do
      local itemID = type(task) == "table" and tonumber(task.recipeItemID)
      if itemID and (changedItems[itemID] == true
        or changedItems[tostring(itemID)] == true) then
        hasMatchingItem = true
        break
      end
    end
  end
  if not hasMatchingItem then return false end

  local loadJob = ToDo._taskListLoadJob
  if type(loadJob) == "table" then
    ToDo.QueueTaskListReload(loadJob, {})
    return true
  end

  local service = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(service) == "table" and service.Get()
  if type(snapshot) ~= "table" then
    local detail = "The current planner snapshot is unavailable."
    ToDo.LogDiagnostic("Recipe workflow refresh", detail)
    SetStatus("Could not refresh recipe tasks: " .. detail)
    return false
  end
  local recipeSnapshot = snapshot
  local mergedBagItems
  if type(bagItems) == "table" then
    local context = type(snapshot.planningContext) == "table"
      and snapshot.planningContext or {}
    local goalState = type(context.goalState) == "table"
      and context.goalState or {}
    recipeSnapshot = ToDo.RouteSourceCache.CopyFields(snapshot)
    recipeSnapshot.planningContext = ToDo.RouteSourceCache.CopyFields(context)
    recipeSnapshot.planningContext.goalState =
      ToDo.RouteSourceCache.CopyFields(goalState)
    mergedBagItems = ToDo.RouteSourceCache.CopyFields(goalState.bagItems or {})
    for _, itemID in ipairs(type(bagItemIDs) == "table" and bagItemIDs or {}) do
      itemID = tonumber(itemID)
      if itemID then
        mergedBagItems[itemID] =
          tonumber(bagItems[itemID] or bagItems[tostring(itemID)]) or 0
      end
    end
    recipeSnapshot.planningContext.goalState.bagItems = mergedBagItems
  end
  local explorer = ToDo.TaskExplorer
  if type(explorer) ~= "table"
    or type(explorer.GetRecipeVendorTasks) ~= "function" then
    local detail = "Recipe workflow generation is unavailable."
    ToDo.LogDiagnostic("Recipe workflow refresh", detail)
    SetStatus("Could not refresh recipe tasks: " .. detail)
    return false
  end
  local newSupplemental, warning =
    explorer.GetRecipeVendorTasks(recipeSnapshot, mergedBagItems)
  if type(newSupplemental) ~= "table"
    or warning and #newSupplemental == 0 and #oldSupplemental > 0 then
    local detail = tostring(warning
      or "Recipe workflow generation returned invalid task data.")
    ToDo.LogDiagnostic("Recipe workflow refresh", detail)
    SetStatus("Could not refresh recipe tasks: " .. detail)
    return false
  end
  if warning then ToDo.LogDiagnostic("Recipe workflow refresh", warning) end
  if ToDo.RecipeWorkflowSignature(oldSupplemental)
    == ToDo.RecipeWorkflowSignature(newSupplemental) then
    return false
  end

  local previousSteps = ToDo.Navigation.Steps()
  local previousIndex = ToDo.Navigation.AutomaticStepIndex(previousSteps)
  local previousTop = previousIndex and previousSteps[previousIndex]
  local oldSourceTasks = ToDo._taskListSourceTasks
  local oldManualRouteKey = ToDo.Navigation.manualRouteKey
  local oldManualSourceCategory = ToDo.Navigation.manualSourceCategory
  local oldManualSourceStepIndex = ToDo.Navigation.manualSourceStepIndex
  local sourceTasks = {}
  for _, task in ipairs(oldSourceTasks) do
    if type(task) ~= "table" or not ToDo.RecipeWorkflowKinds[task.kind] then
      sourceTasks[#sourceTasks + 1] = task
    end
  end
  for _, task in ipairs(newSupplemental) do
    sourceTasks[#sourceTasks + 1] = task
  end

  ToDo._taskListSourceTasks = sourceTasks
  ToDo._taskListSupplementalTasks = newSupplemental
  ToDo._taskListQuestCompletionCache = nil
  local futureTasksJob = ToDo._taskListFutureTasksJob
  if type(futureTasksJob) == "table" then
    futureTasksJob.completed = true
    futureTasksJob.cancelRequested = true
    ToDo._taskListFutureTasksJob = nil
  end
  ToDo._taskListFutureTasksCache = nil
  ToDo.TaskListQuestProgressIndices({})
  local manualRouteKey = ToDo.Navigation.manualRouteKey
  if manualRouteKey then
    local routeKeyStillExists = false
    for _, task in ipairs(sourceTasks) do
      if type(task) == "table" and task.routeKey == manualRouteKey then
        routeKeyStillExists = true
        break
      end
    end
    if not routeKeyStillExists then
      ToDo.Navigation.manualRouteKey = nil
      ToDo.Navigation.manualSourceCategory = nil
      ToDo.Navigation.manualSourceStepIndex = nil
    end
  end

  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db and db.taskListOrdering)
  local started, orderingError = ToDo.SetTaskListOrdering(
    ordering, true, nil, {
      trigger = "recipe-inventory",
      preserveSnapshot = true,
    })
  if started ~= true then
    ToDo._taskListSourceTasks = oldSourceTasks
    ToDo._taskListSupplementalTasks = oldSupplemental
    ToDo.Navigation.manualRouteKey = oldManualRouteKey
    ToDo.Navigation.manualSourceCategory = oldManualSourceCategory
    ToDo.Navigation.manualSourceStepIndex = oldManualSourceStepIndex
    ToDo.TaskListQuestProgressIndices({})
    local detail = tostring(orderingError
      or "The recipe workflow could not be reordered.")
    ToDo.LogDiagnostic("Recipe workflow refresh", detail)
    SetStatus("Could not refresh recipe tasks: " .. detail)
    return false
  end
  if ordering == "path" then
    ToDo.AutoTrackTaskListTop(previousTop, ToDo._taskListSteps[1])
  end
  return true
end

ToDo.ApplyCachedTaskListFutureTasks = function(cache)
  local service = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(service) == "table" and service.Get()
  local sourceTasks = ToDo._taskListSourceTasks
  if type(cache) ~= "table" or cache.applied == true then return true end
  if type(sourceTasks) ~= "table" or cache.sourceTasks ~= sourceTasks
    or cache.snapshot ~= snapshot then
    ToDo._taskListFutureTasksCache = nil
    return false, "The task list changed while future tasks were loading."
  end
  if #cache.tasks == 0 then
    cache.applied = true
    return true
  end

  local mergedTasks = ToDo.RouteSourceCache.CopyFields(sourceTasks)
  local seenRouteKeys = {}
  for _, task in ipairs(mergedTasks) do
    if type(task.routeKey) == "string" then seenRouteKeys[task.routeKey] = true end
  end
  for _, task in ipairs(cache.tasks) do
    local routeKey = type(task) == "table" and task.routeKey
    if type(routeKey) ~= "string" or not seenRouteKeys[routeKey] then
      mergedTasks[#mergedTasks + 1] = ToDo.RouteSourceCache.CopyFields(task)
      if type(routeKey) == "string" then seenRouteKeys[routeKey] = true end
    end
  end

  ToDo._taskListSourceTasks = mergedTasks
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db and db.taskListOrdering)
  local started, orderingError = ToDo.SetTaskListOrdering(ordering, true)
  if started ~= true then
    ToDo._taskListSourceTasks = sourceTasks
    return false, orderingError
  end
  cache.sourceTasks = mergedTasks
  cache.snapshot = snapshot
  cache.applied = true
  return true
end

ToDo.EnsureTaskListFutureTasks = function()
  if not ToDo._taskListMode then
    return false, "The Task List is not active."
  end
  if ToDo._taskListLoadJob then
    SetStatus("Future tasks will load when the task list is ready.")
    return true
  end

  local sourceTasks = ToDo._taskListSourceTasks
  if type(sourceTasks) ~= "table" then
    return false, "Task list sources are not ready."
  end
  local service = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(service) == "table" and service.Get()
  if type(snapshot) ~= "table" or type(snapshot.planningContext) ~= "table" then
    return false, "The current planner snapshot is unavailable."
  end
  if service.staleReason then
    return false, "The current planner snapshot is stale: "
      .. tostring(service.staleReason)
  end

  local cache = ToDo._taskListFutureTasksCache
  if type(cache) == "table"
    and (cache.snapshot ~= snapshot or cache.sourceTasks ~= sourceTasks) then
    ToDo._taskListFutureTasksCache = nil
    cache = nil
  end
  if type(cache) == "table" then
    if cache.applied then return true end
    local applied, applyError = ToDo.ApplyCachedTaskListFutureTasks(cache)
    if applied ~= true then
      return false, applyError or "Future tasks could not be added to the task list."
    end
    return true
  end

  local context = snapshot.planningContext
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db.taskListOrdering)
  if context.taskListFutureTasksIncluded == true then
    ToDo._taskListFutureTasksCache = {
      snapshot = snapshot,
      sourceTasks = sourceTasks,
      tasks = {},
      applied = true,
    }
    return true
  end
  if type(context.goalPlan) ~= "table" or type(context.goalState) ~= "table" then
    return false, "The current planner goals are unavailable."
  end
  if type(service.MatchesSettings) ~= "function"
    or not service.MatchesSettings(context, db)
    or not plannerValuesEqual(snapshot.filters, currentPlannerFilters()) then
    return false, "Task List settings changed; reload the task list before showing Future."
  end

  local job = { snapshot = snapshot, sourceTasks = sourceTasks }
  ToDo._taskListFutureTasksJob = job
  SetStatus("Loading future tasks...")
  local worker = coroutine.create(function()
    if not ToDo.GoalFilters.IsEnabled("availableQuests")
      or not ToDo.GoalFilters.HasAvailableQuestCategories() then
      return {}
    end
    local futureState = ToDo.RouteSourceCache.CloneRoute(context.goalState)
    local provider, projectedState, availability, projectionError =
      ToDo.AvailableQuest.CaptureProjection(futureState)
    if not provider then return nil, projectionError end
    local projection = {
      provider = provider,
      state = projectedState,
      availability = availability,
    }
    local function yieldProgress(message)
      coroutine.yield(message)
    end
    local collected, collectError =
      ToDo.AvailableQuest.CollectPrerequisiteBlockedTasks(nil,
        context.planningMaxQuestLevel, projection,
        ToDo.AvailableQuest.SelectedCategories(), yieldProgress)
    if type(collected) ~= "table" then return nil, collectError end
    local filtered, filterError =
      ToDo.AvailableQuest.FilterPrerequisiteFutureTasks(
        collected, context.goalPlan, projectedState)
    if type(filtered) ~= "table" then return nil, filterError end
    local sourceWarning = collected.warnings
      and collected.warnings.availableQuests
    if type(sourceWarning) == "string" and sourceWarning ~= "" then
      RouteBuildLog("Task List future quests", sourceWarning)
    end

    local futureTasks = {}
    for _, task in ipairs(filtered.stops or {}) do
      futureTasks[#futureTasks + 1] = task
    end
    local allowedQuestIDs =
      ToDo.AvailableQuest.AvailableQuestIDs(sourceTasks)
    for questID in pairs(filtered.questIDs or {}) do
      allowedQuestIDs[questID] = true
    end
    ToDo.AvailableQuest.AppendFutureUnmappedTaskListRows(
      futureTasks, context.unmappedRows, allowedQuestIDs)
    ToDo.AvailableQuest.AppendFutureUnmappedTaskListRows(
      futureTasks, filtered.unmapped, allowedQuestIDs)
    return futureTasks
  end)

  local function finish(futureTasks, loadError)
    if job.completed or ToDo._taskListFutureTasksJob ~= job then return end
    job.completed = true
    ToDo._taskListFutureTasksJob = nil
    if job.cancelRequested then return end
    if ToDo._taskListSourceTasks ~= sourceTasks
      or service.Get() ~= snapshot or service.staleReason
      or not service.MatchesSettings(snapshot.planningContext, db)
      or not plannerValuesEqual(snapshot.filters, currentPlannerFilters()) then
      if ToDo._taskListMode then
        ToDo.EnsureTaskListFutureTasks()
      end
      return
    end
    if type(futureTasks) ~= "table" then
      local detail = tostring(loadError or "The future-task collector returned no tasks.")
      local logged = type(ToDo.LogDiagnostic) == "function"
        and ToDo.LogDiagnostic("Task List future tasks", detail) ~= false
      SetStatus(logged and "Could not load Future tasks. See /todotracker log."
        or "Could not load Future tasks; diagnostic logging is unavailable.")
      return
    end

    cache = {
      snapshot = snapshot,
      sourceTasks = sourceTasks,
      tasks = futureTasks,
      applied = false,
    }
    ToDo._taskListFutureTasksCache = cache
    local applied, applyError = ToDo.ApplyCachedTaskListFutureTasks(cache)
    if applied ~= true then
      local detail = tostring(applyError
        or "Future tasks could not be added to the task list.")
      local logged = type(ToDo.LogDiagnostic) == "function"
        and ToDo.LogDiagnostic("Task List future tasks", detail) ~= false
      SetStatus(logged and "Could not prepare Future tasks. See /todotracker log."
        or "Could not prepare Future tasks; diagnostic logging is unavailable.")
    end
  end

  local function resume()
    if job.completed or ToDo._taskListFutureTasksJob ~= job then return end
    local success, futureTasks, loadError = coroutine.resume(worker)
    if not success then
      finish(nil, futureTasks)
    elseif coroutine.status(worker) == "dead" then
      finish(futureTasks, loadError)
    elseif not ToDo.Ports.After(0, resume, "task-list future tasks") then
      finish(nil, "The client timer API is unavailable.")
    end
  end
  if not ToDo.Ports.After(0, resume, "task-list future tasks") then
    finish(nil, "The client timer API is unavailable.")
  end
  return true
end

ToDo.RouteOrdering.TaskListOrderingMaxResumesPerCallback = 64

ToDo.AutoTrackTaskListTop = function(previousTop, nextTop)
  if not ToDo._taskListMode then
    return false
  end
  local steps = ToDo.Navigation.Steps()
  local automaticIndex = ToDo.Navigation.AutomaticStepIndex(steps)
  local automaticTop = automaticIndex and steps[automaticIndex]
  if type(automaticTop) ~= "table" then
    ToDo.Navigation.manualRouteKey = nil
    ToDo.Navigation.manualSourceCategory = nil
    ToDo.Navigation.manualSourceStepIndex = nil
    ClearToDoRouteDisplays()
    return true
  end
  local manualRouteKey = ToDo.Navigation.manualRouteKey
  local manualIndex = ToDo.Navigation.FindStepIndex(manualRouteKey, steps)
  if manualIndex and steps[manualIndex].objectiveSatisfied ~= true then
    local manualStep = steps[manualIndex]
    local expectedPoint
    if ToDo.Navigation.manualSourceCategory then
      expectedPoint = ToDo.Navigation.SelectedManualSourceTarget(
        manualStep, manualIndex)
    else
      expectedPoint = ToDo.RouteOrdering.WalkTarget(manualStep)
    end
    local sameManualSelection = walkNavigation
      and walkNavigation.taskList == true
      and walkNavigation.routeKey == manualRouteKey
      and walkNavigation.manualSourceCategory
        == ToDo.Navigation.manualSourceCategory
      and walkNavigation.manualSourceStepIndex
        == ToDo.Navigation.manualSourceStepIndex
    if sameManualSelection then
      if HasWorldPoint(expectedPoint)
        and SameWorldPoint(walkNavigation.point, expectedPoint) then
        return false
      elseif not HasWorldPoint(expectedPoint)
        and not HasWorldPoint(walkNavigation.point) then
        return false
      end
    end
    local routed, message = ToDo.Navigation.NavigateToTrackedTask()
    if not routed then
      local detail = "Could not update manual task tracking: "
        .. tostring(message or "navigation failed.")
      local logged = type(ToDo.LogDiagnostic) == "function"
        and ToDo.LogDiagnostic("Task List navigation", detail) ~= false
      SetStatus(logged and detail .. " See /todotracker log." or detail)
      return false
    end
    SetStatus("Manually tracking " .. tostring(manualStep.questTitle or "task")
      .. ". " .. tostring(message or ""))
    return true
  end
  local manualCleared = manualRouteKey ~= nil
  if manualCleared then
    ToDo.Navigation.manualRouteKey = nil
    ToDo.Navigation.manualSourceCategory = nil
    ToDo.Navigation.manualSourceStepIndex = nil
  end
  if not manualCleared and walkNavigation
    and walkNavigation.taskList == true
    and walkNavigation.navigationOverride ~= true
    and walkNavigation.routeKey == automaticTop.routeKey then
    local expectedPoint = ToDo.RouteOrdering.WalkTarget(automaticTop)
    if SameWorldPoint(walkNavigation.point, expectedPoint) then return false end
  end

  local routed, message = ToDo.Navigation.NavigateToTrackedTask()
  if not routed then
    local detail = "Could not auto-track the top task: "
      .. tostring(message or "navigation failed.")
    local logged = type(ToDo.LogDiagnostic) == "function"
      and ToDo.LogDiagnostic("Task List navigation", detail) ~= false
    SetStatus(logged and detail .. " See /todotracker log." or detail)
    return false
  end
  SetStatus("Auto-tracking the top task. " .. tostring(message or ""))
  return true
end

ToDo.SetTaskListOrdering = function(value, quiet, initialLoad, refreshTrace)
  local requestedOrdering = ToDo.RouteSettings.NormalizeTaskListOrdering(value)
  local bakedOrderProfile
  if ToDo.RouteSettings.TaskOrderProfileID(requestedOrdering) then
    bakedOrderProfile = ToDo.RouteSettings.GetTaskOrderProfile(
      db and db.taskOrderProfiles, requestedOrdering)
    if not bakedOrderProfile then
      return false, "The selected baked order profile is missing or invalid."
    end
  end
  initialLoad = type(initialLoad) == "table" and initialLoad or nil
  if ToDo._taskListMode and ToDo._taskListLoadJob then
    db.taskListOrdering = requestedOrdering
    return true
  end
  local pendingTravelModelJob = ToDo._taskListTravelModelJob
  if type(pendingTravelModelJob) == "table" and not bakedOrderProfile
    and pendingTravelModelJob.forTaskListOrdering == true then
    pendingTravelModelJob.requestedOrdering = requestedOrdering
    pendingTravelModelJob.quiet = quiet
    if requestedOrdering ~= "path" then
      db.taskListOrdering = requestedOrdering
      return true
    end
  end
  if not ToDo._taskListMode or type(ToDo._taskListSourceTasks) ~= "table" then
    return false, "The task list is not ready."
  end
  if requestedOrdering == "path" then
    if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
      ToDo.StopNearestTaskListEstimateRefresh()
    end
    if ToDo._taskListOrderingJob then
      ToDo._taskListOrderingJob.cancelRequested = true
      ToDo._taskListOrderingJob.completed = true
      ToDo._taskListOrderingJob = nil
    end
    if type(ToDo.StopTaskListQuestCompletionEstimate) == "function" then
      ToDo.StopTaskListQuestCompletionEstimate()
    end
    ToDo.TaskListEstimates.Reset()
    db.taskListOrdering = "path"
    ToDo._taskListOrderTravelTime = nil
    local hasPlan, planError = syncTaskListRoutePlan()
    if not quiet then
      local recipeWarning = initialLoad and initialLoad.recipeWarning
      local warningSuffix = recipeWarning
        and (" Recipe reminder note: " .. tostring(recipeWarning))
        or ""
      if hasPlan then
        SetStatus("Task List is using the current route plan." .. warningSuffix)
      else
        SetStatus(tostring(planError or "No route plan is available.")
          .. " Build one from the Route tab." .. warningSuffix)
      end
    end
    if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
    return true
  end
  local service = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(service) == "table" and service.Get()
  if not initialLoad and type(snapshot) == "table"
    and not bakedOrderProfile
    and not (type(refreshTrace) == "table"
      and refreshTrace.preserveSnapshot == true)
    and (service.staleReason
      or type(service.MatchesSettings) ~= "function"
      or not service.MatchesSettings(snapshot.planningContext, db)
      or not plannerValuesEqual(snapshot.filters, currentPlannerFilters())) then
    local previousOrdering = db.taskListOrdering
    db.taskListOrdering = requestedOrdering
    local loaded, loadError = ToDo.LoadTaskList()
    if loaded == false then
      db.taskListOrdering = previousOrdering
      return false, tostring(loadError or "Reload tasks before changing ordering.")
    end
    return true
  end
  local isCompletionOrdering = requestedOrdering == "time"
    or requestedOrdering == "chain"
  local playerOK, playerPoint = pcall(ToDo.WorldContext.Player)
  local origin = playerOK and HasWorldPoint(playerPoint) and playerPoint or nil
  local travelTime = ToDo._taskListTravelTime
  if ToDo.RouteSettings.IsTravelTaskListOrdering(requestedOrdering)
    or isCompletionOrdering or requestedOrdering == "level" then
    if not initialLoad and not origin then
      return false, "The current player position is unavailable."
    end
    if not initialLoad and type(travelTime) ~= "function" then
      if type(snapshot) ~= "table" or type(snapshot.planningContext) ~= "table"
        or service.staleReason
          and not (type(refreshTrace) == "table"
            and refreshTrace.preserveSnapshot == true) then
        return false, "The loaded planner snapshot is unavailable or stale."
      end
      local sourceTasks = ToDo._taskListSourceTasks
      db.taskListOrdering = requestedOrdering
      local function finishTravelModel(job, builtTravelTime, modelError,
          walkingTime, travelPath)
        if job.cancelled then return end
        if not ToDo._taskListMode
          or ToDo._taskListSourceTasks ~= sourceTasks
          or service.Get() ~= snapshot or service.staleReason then
          SetStatus("Task List inputs changed while calculating travel estimates; choose the order again.")
          return
        end
        if type(builtTravelTime) ~= "function" then
          local detail = tostring(modelError or "The travel network could not be calculated.")
          local logged = type(ToDo.LogDiagnostic) == "function"
            and ToDo.LogDiagnostic("Task list travel estimate error", detail) ~= false
          SetStatus(logged
            and "Could not calculate Task List travel estimates. See /todotracker log."
            or "Could not calculate Task List travel estimates; diagnostic logging is unavailable.")
          return
        end
        if type(ToDo.DungeonTravel) == "table"
          and type(ToDo.DungeonTravel.Wrap) == "function" then
          builtTravelTime = ToDo.DungeonTravel.Wrap(builtTravelTime)
        end
        ToDo._taskListTravelTime = builtTravelTime
        ToDo._taskListWalkingTime = walkingTime
        ToDo._taskListTravelPath =
          type(travelPath) == "function" and travelPath or nil
        ToDo.RouteOrdering.TravelPath =
          type(travelPath) == "function" and travelPath or nil
        ToDo.RouteOrdering.TravelLegCache = nil
        ToDo.RouteOrdering.TaskEdges = nil
        local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
          db and db.taskListOrdering)
        if ordering ~= "path" then
          local started, orderError = ToDo.SetTaskListOrdering(ordering, job.quiet)
          if started ~= true then
            SetStatus(tostring(orderError or "Could not reorder the loaded tasks."))
          end
        end
      end
      ToDo._startTaskListTravelModel(snapshot, function(job)
        job.forTaskListOrdering = true
        job.requestedOrdering = requestedOrdering
        job.quiet = quiet
        job.sourceTasks = sourceTasks
        job.snapshot = snapshot
      end, finishTravelModel)
      if not quiet then SetStatus("Calculating travel estimates for the loaded tasks...") end
      if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
      return true
    end
  end
  if not initialLoad and #ToDo._taskListSourceTasks > 0 then
    ToDo.EnsureTaskListMovementEvents()
  end
  local sourceTasks = ToDo._taskListSourceTasks
  local includeActivityTime = not (db and db.taskListEstimateActivityTime == false)
  local activeQuestCompletionJob = ToDo._taskListQuestCompletionJob
  if type(activeQuestCompletionJob) == "table"
    and (requestedOrdering ~= "nearest"
      or activeQuestCompletionJob.sourceTasks ~= sourceTasks
      or activeQuestCompletionJob.travelTime ~= travelTime
      or activeQuestCompletionJob.includeActivityTime ~= includeActivityTime) then
    ToDo.StopTaskListQuestCompletionEstimate()
  end
  if ToDo._taskListOrderingJob then
    ToDo._taskListOrderingJob.cancelRequested = true
    ToDo._taskListOrderingJob.completed = true
    ToDo._taskListOrderingJob = nil
  end
  if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
    ToDo.StopNearestTaskListEstimateRefresh()
  end
  ToDo._taskListPathActive = false
  db.taskListOrdering = requestedOrdering
  local ordering = db.taskListOrdering
  local previousSteps = ToDo._taskListSteps
  local cachedCompletionCache = ToDo.GetTaskListQuestCompletionCache(
    sourceTasks, travelTime)
  local reuseQuestCompletionCache = ordering == "nearest"
    and type(cachedCompletionCache) == "table"
  local precomputedTaskLocations
  if isCompletionOrdering and type(previousSteps) == "table" then
    local locations = {}
    for _, step in ipairs(previousSteps) do
      local point = type(step) == "table"
        and ToDo.TaskListEstimates.GetCurrent(step, "point")
      if type(step) == "table"
        and ToDo._taskListOrderTravelTime == travelTime
        and (step.noLocation == true or HasWorldPoint(point)) then
        locations[step] = { point = point }
      end
    end
    if next(locations) then precomputedTaskLocations = locations end
  end
  local startedAt = ToDo.Ports.NowMilliseconds()
  if type(refreshTrace) == "table" then
    refreshTrace.orderingStartedAt = startedAt
  end
  local firstWorkAt
  local currentPhase, phaseStartedAt, lastProgressAt
  local phaseTimes = {}
  local orderingMetrics = {
    candidateScoringMs = 0,
    scoredEntries = 0,
    candidatePointChecks = 0,
    reusedTaskLocations = 0,
    dependencyGraphMs = 0,
    dependencyNodes = 0,
    dependencyIndexMs = 0,
    dependencyLinks = 0,
    heapMs = 0,
    heapPushes = 0,
    heapPops = 0,
    heapComparisons = 0,
  }
  local function logOrdering(message)
    if type(ToDo.LogDiagnostic) ~= "function" then return false end
    return ToDo.LogDiagnostic("Task list ordering", message) ~= false
  end
  local function phaseLabel(phase)
    if phase == "quest-time-estimates" then return "estimating quest completion times" end
    if phase == "quest-chain-estimates" then
      return "estimating quest-chain completion times"
    end
    if phase == "task-ordering" then return "ordering eligible tasks" end
    if phase == "task-list-edges" then return "building task-list edges" end
    return tostring(phase)
  end
  local function progressText(phase, completed, total, detail)
    local text = phaseLabel(phase)
    if Number(completed) and Number(total) and total > 0 then
      text = text .. string.format(" (%d/%d)", completed, total)
    end
    if type(detail) == "string" and detail ~= "" then
      text = text .. "; " .. detail
    end
    return text
  end
  local function reportProgress(phase, completed, total, detail)
    local now = ToDo.Ports.NowMilliseconds()
    if not firstWorkAt then firstWorkAt = now end
    local summary = progressText(phase, completed, total, detail)
    if phase ~= currentPhase then
      if currentPhase then
        local elapsed = math.max(0, now - phaseStartedAt)
        phaseTimes[currentPhase] = (phaseTimes[currentPhase] or 0) + elapsed
        logOrdering(string.format("Finished %s in %.0f ms.",
          phaseLabel(currentPhase), elapsed))
      end
      currentPhase, phaseStartedAt, lastProgressAt = phase, now, now
      logOrdering("Started " .. summary .. ".")
      if not quiet then SetStatus("Reordering tasks: " .. progressText(phase, completed, total) .. "...") end
    elseif now - lastProgressAt >= 10000 then
      local totalElapsed = math.max(0, now - startedAt)
      local phaseElapsed = math.max(0, now - phaseStartedAt)
      logOrdering(string.format("Still %s; phase elapsed=%.0f ms, total elapsed=%.0f ms.",
        summary, phaseElapsed, totalElapsed))
      if not quiet then SetStatus("Reordering tasks: " .. progressText(phase, completed, total) .. "...") end
      lastProgressAt = now
    end
  end
  local refreshTriggerText
  if type(refreshTrace) == "table" then
    refreshTriggerText = type(refreshTrace.triggers) == "table"
      and table.concat(refreshTrace.triggers, ",") or tostring(refreshTrace.trigger or "unknown")
  end
  logOrdering(string.format("Started mode=%s with %d source tasks%s.",
    ordering, #sourceTasks,
    refreshTriggerText and ("; refresh trigger=" .. refreshTriggerText) or ""))
  local job = {
    cancelRequested = false,
    completed = false,
    refreshTrace = refreshTrace,
    origin = HasWorldPoint(origin) and {
      c = origin.c, x = origin.x, y = origin.y,
    } or nil,
  }
  if job.origin and type(ToDo._nearestTaskListState) == "table" then
    ToDo._nearestTaskListState.movementResortOrigin = {
      c = job.origin.c, x = job.origin.x, y = job.origin.y,
    }
  end
  local worker = coroutine.create(function()
    local ordered, orderError, completionByQuest, completionRoutes =
      ToDo.RouteOrdering.BuildNearestTaskList(
      sourceTasks, origin, travelTime, ordering, function()
        return coroutine.yield() ~= true
      end, {
        hideCompleted = true,
        hideFuture = false,
        includeCompletedRows = true,
        includeActivityTime = includeActivityTime,
        completionCache = ordering == "nearest" and cachedCompletionCache or nil,
        skipQuestCompletion =
          ToDo.RouteSettings.IsTravelTaskListOrdering(ordering),
        precomputedTaskLocations = precomputedTaskLocations,
        performanceMetrics = orderingMetrics,
        reportProgress = reportProgress,
        taskOrderKeys = bakedOrderProfile and bakedOrderProfile.routeKeys or nil,
      })
    if not ordered then return nil, nil, nil, orderError end
    reportProgress("task-list-edges", 0, 1, nil)
    local edges = ToDo.RouteOrdering.BuildTaskListEdges(
      ordered, origin, travelTime, ordering)
    reportProgress("task-list-edges", 1, 1, nil)
    return ordered, edges, completionByQuest, completionRoutes
  end)
  ToDo._taskListOrderingJob = job
  if not quiet then
    SetStatus("Reordering tasks by " .. (ordering == "path" and "path"
      or ordering == "chain" and "time to complete quest chain"
      or ordering == "time" and "time to complete"
      or ToDo.RouteSettings.GetTaskListOrderingLabel(ordering):lower()) .. "...")
  end
  local function startQuestCompletionEstimateJob()
    if ordering ~= "nearest" or type(cachedCompletionCache) == "table"
      or not HasWorldPoint(origin) or type(travelTime) ~= "function" then
      return
    end
    local hasQuestTasks = false
    for _, task in ipairs(sourceTasks) do
      if type(task) == "table" and tonumber(task.questID) then
        hasQuestTasks = true
        break
      end
    end
    if not hasQuestTasks then return end
    local activeJob = ToDo._taskListQuestCompletionJob
    if type(activeJob) == "table" and activeJob.sourceTasks == sourceTasks
      and activeJob.travelTime == travelTime
      and activeJob.includeActivityTime == includeActivityTime then
      return
    end
    if type(activeJob) == "table" then
      ToDo.StopTaskListQuestCompletionEstimate()
    end

    local estimateOrigin = {}
    for key, value in pairs(origin) do estimateOrigin[key] = value end
    local estimateStartedAt = ToDo.Ports.NowMilliseconds()
    local lastEstimateProgressAt = estimateStartedAt
    local estimateJob = {
      cancelRequested = false,
      completed = false,
      sourceTasks = sourceTasks,
      travelTime = travelTime,
      includeActivityTime = includeActivityTime,
      origin = estimateOrigin,
    }
    ToDo._taskListQuestCompletionJob = estimateJob
    logOrdering(string.format(
      "Started background quest completion estimates for %d source tasks.",
      #sourceTasks))
    local function reportEstimateProgress(phase, completed, total, detail)
      local now = ToDo.Ports.NowMilliseconds()
      if now - lastEstimateProgressAt < 10000 then return end
      logOrdering(string.format(
        "Background %s; elapsed=%.0f ms.",
        progressText(phase, completed, total, detail),
        math.max(0, now - estimateStartedAt)))
      lastEstimateProgressAt = now
    end
    local estimateWorker = coroutine.create(function()
      return ToDo.RouteOrdering.BuildNearestTaskList(
        sourceTasks, estimateOrigin, travelTime, "nearest", function()
          return coroutine.yield() ~= true
        end, {
          hideCompleted = true,
          hideFuture = false,
          includeCompletedRows = true,
          includeActivityTime = includeActivityTime,
          completionOnly = true,
          reportProgress = reportEstimateProgress,
        })
    end)
    local function finishEstimate(
        orderedEstimates, estimateError, completionByQuest, completionRoutes,
        workerError)
      if estimateJob.completed
        or ToDo._taskListQuestCompletionJob ~= estimateJob then
        return
      end
      estimateJob.completed = true
      ToDo._taskListQuestCompletionJob = nil
      if estimateJob.cancelRequested then return end
      local finishedAt = ToDo.Ports.NowMilliseconds()
      if type(orderedEstimates) ~= "table"
        or type(completionByQuest) ~= "table" then
        logOrdering(string.format(
          "Background quest completion estimates failed after %.0f ms: %s",
          math.max(0, finishedAt - estimateStartedAt),
          tostring(workerError or estimateError
            or "the estimate worker returned invalid results.")))
        return
      end
      if not ToDo._taskListMode or ToDo._taskListSourceTasks ~= sourceTasks
        or ToDo._taskListTravelTime ~= travelTime
        or ToDo.RouteSettings.NormalizeTaskListOrdering(db and db.taskListOrdering)
          ~= "nearest"
        or (not (db and db.taskListEstimateActivityTime == false))
          ~= includeActivityTime then
        return
      end
      ToDo.SaveTaskListQuestCompletionCache(
        sourceTasks, estimateOrigin, travelTime, completionByQuest, completionRoutes)
      local estimatesChanged = false
      for _, step in ipairs(ToDo._taskListSteps or {}) do
        local questID = type(step) == "table" and tonumber(step.questID)
        if questID then
          local estimate = tonumber(completionByQuest[tostring(questID)])
          if not Number(estimate) or estimate < 0
            or estimate >= UNREACHABLE_TRAVEL_TIME then
            estimate = nil
          end
          if ToDo.TaskListEstimates.GetCurrent(
              step, "estimatedQuestCompletionSeconds") ~= estimate then
            ToDo.TaskListEstimates.Update(step, {
              estimatedQuestCompletionSeconds = estimate,
            }, { "estimatedQuestCompletionSeconds" })
            estimatesChanged = true
          end
        end
      end
      if estimatesChanged and type(RenderOpenWindows) == "function" then
        RenderOpenWindows()
      end
      logOrdering(string.format(
        "Completed background quest completion estimates in %.0f ms (%d quests).",
        math.max(0, finishedAt - estimateStartedAt),
        (function()
          local count = 0
          for _ in pairs(completionByQuest) do count = count + 1 end
          return count
        end)()))
    end
    ToDo.TaskListEstimates.Run(estimateJob, estimateWorker,
      function(orderedEstimates, estimateError, completionByQuest,
          completionRoutes)
        finishEstimate(orderedEstimates, estimateError,
          completionByQuest, completionRoutes)
      end,
      function(workerError)
        finishEstimate(nil, nil, nil, nil, workerError)
      end, "task-list quest completion estimates")
  end
  local function finish(
      ordered, edges, completionByQuest, completionRoutes, errorMessage)
    if job.completed or ToDo._taskListOrderingJob ~= job then return end
    job.completed = true
    ToDo._taskListOrderingJob = nil
    if job.cancelRequested then return end
    local finishedAt = ToDo.Ports.NowMilliseconds()
    local function logRefreshTiming(outcome)
      local trace = job.refreshTrace
      if type(trace) ~= "table" then return end
      local requestedAt = tonumber(trace.requestedAt) or startedAt
      local callbackStartedAt = tonumber(trace.callbackStartedAt) or startedAt
      local workStartedAt = tonumber(trace.orderingStartedAt) or startedAt
      local triggers = type(trace.triggers) == "table"
        and table.concat(trace.triggers, ",") or tostring(trace.trigger or "unknown")
      logOrdering(string.format(
        "Event-driven task-list refresh %s: trigger=%s queue=%.0f ms prepare=%.0f ms startupWait=%.0f ms ordering=%.0f ms endToEnd=%.0f ms.",
        outcome, triggers,
        math.max(0, callbackStartedAt - requestedAt),
        math.max(0, workStartedAt - callbackStartedAt),
        math.max(0, (firstWorkAt or workStartedAt) - workStartedAt),
        math.max(0, finishedAt - workStartedAt),
        math.max(0, finishedAt - requestedAt)))
    end
    if currentPhase then
      local elapsed = math.max(0, finishedAt - phaseStartedAt)
      phaseTimes[currentPhase] = (phaseTimes[currentPhase] or 0) + elapsed
      logOrdering(string.format("Finished %s in %.0f ms.",
        phaseLabel(currentPhase), elapsed))
      currentPhase = nil
    end
    if type(ordered) ~= "table" then
      logRefreshTiming("failed")
      local logged = logOrdering(string.format(
        "Failed mode=%s after %.0f ms: %s", ordering,
        math.max(0, finishedAt - startedAt),
        tostring(errorMessage or "the task ordering calculation was cancelled.")))
      SetStatus(logged and "Could not reorder tasks. See /todotracker log."
        or "Could not reorder tasks; diagnostic logging is unavailable.")
      return
    end
    local hasQuestCompletionEstimates =
      not ToDo.RouteSettings.IsTravelTaskListOrdering(ordering)
      or type(completionByQuest) == "table" and next(completionByQuest) ~= nil
      or type(completionRoutes) == "table" and next(completionRoutes) ~= nil
    if not reuseQuestCompletionCache and hasQuestCompletionEstimates then
      ToDo.SaveTaskListQuestCompletionCache(
        sourceTasks, origin, travelTime, completionByQuest, completionRoutes)
    end
    logOrdering(string.format(
      "Completed mode=%s in %.0f ms (source tasks=%d, ordered tasks=%d; quest estimates=%.0f ms, chain estimates=%.0f ms, ordering=%.0f ms, edges=%.0f ms).",
      ordering, math.max(0, finishedAt - startedAt), #sourceTasks, #ordered,
      phaseTimes["quest-time-estimates"] or 0,
      phaseTimes["quest-chain-estimates"] or 0,
      phaseTimes["task-ordering"] or 0,
      phaseTimes["task-list-edges"] or 0))
    logRefreshTiming("completed")
    local orderingMs = phaseTimes["task-ordering"] or 0
    local accountedOrderingMs = orderingMetrics.candidateScoringMs
      + orderingMetrics.dependencyIndexMs + orderingMetrics.heapMs
    logOrdering(string.format(
      "Breakdown mode=%s: candidate scoring=%.0f ms wall (%d entries, %d point checks, %d reused locations); dependency graph=%.0f ms (%d nodes, %d links; index=%.0f ms); heap=%.1f ms (%d pushes, %d pops, %d comparisons); other ordering=%.0f ms.",
      ordering, orderingMetrics.candidateScoringMs,
      orderingMetrics.scoredEntries, orderingMetrics.candidatePointChecks,
      orderingMetrics.reusedTaskLocations,
      orderingMetrics.dependencyGraphMs, orderingMetrics.dependencyNodes,
      orderingMetrics.dependencyLinks, orderingMetrics.dependencyIndexMs,
      orderingMetrics.heapMs, orderingMetrics.heapPushes,
      orderingMetrics.heapPops, orderingMetrics.heapComparisons,
      math.max(0, orderingMs - accountedOrderingMs)))
    if Number(orderingMetrics.slowestCandidateEstimateMs) then
      logOrdering(string.format(
        "Slowest candidate estimate: source=%s route=%s quest=%s wall=%.1f ms; points=%d->%d cluster=%.1f ms; item plan=%.1f ms; travel calls=%d total=%.1f ms max=%.1f ms.",
        tostring(orderingMetrics.slowestCandidateSourceIndex or "?"),
        tostring(orderingMetrics.slowestCandidateRouteKey or "?"),
        tostring(orderingMetrics.slowestCandidateQuestID or "?"),
        orderingMetrics.slowestCandidateEstimateMs,
        orderingMetrics.slowestCandidateRawPoints or 0,
        orderingMetrics.slowestCandidateRepresentativePoints or 0,
        orderingMetrics.slowestCandidateClusterMs or 0,
        orderingMetrics.slowestCandidateItemPlanMs or 0,
        orderingMetrics.slowestCandidateTravelCalls or 0,
        orderingMetrics.slowestCandidateTravelTimeMs or 0,
        orderingMetrics.slowestCandidateMaxTravelCallMs or 0))
    end
    if Number(orderingMetrics.maxTravelCallMs) then
      logOrdering(string.format(
        "Slowest travel-time call: source=%s route=%s quest=%s elapsed=%.1f ms (calls=%d total=%.1f ms).",
        tostring(orderingMetrics.maxTravelCallSourceIndex or "?"),
        tostring(orderingMetrics.maxTravelCallRouteKey or "?"),
        tostring(orderingMetrics.maxTravelCallQuestID or "?"),
        orderingMetrics.maxTravelCallMs,
        orderingMetrics.travelCalls or 0,
        orderingMetrics.travelTimeMs or 0))
    end
    if quiet and (ToDo.RouteSettings.IsTravelTaskListOrdering(ordering)
      or isCompletionOrdering)
      and type(previousSteps) == "table" then
      local previousEstimated, refreshedEstimated = 0, 0
      for _, step in ipairs(previousSteps) do
        local seconds = tonumber(ToDo.TaskListEstimates.GetCurrent(
          step, "estimatedTotalSeconds")
          or ToDo.TaskListEstimates.GetCurrent(step, "estimatedTravelSeconds"))
        if Number(seconds) and seconds >= 0 and seconds < UNREACHABLE_TRAVEL_TIME then
          previousEstimated = previousEstimated + 1
        end
      end
      for _, step in ipairs(ordered) do
        local seconds = tonumber(ToDo.TaskListEstimates.GetCurrent(
          step, "estimatedTotalSeconds")
          or ToDo.TaskListEstimates.GetCurrent(step, "estimatedTravelSeconds"))
        if Number(seconds) and seconds >= 0 and seconds < UNREACHABLE_TRAVEL_TIME then
          refreshedEstimated = refreshedEstimated + 1
        end
      end
      if previousEstimated > 0 and refreshedEstimated == 0 then return end
    end
    local orderedTasks, orderError =
      ToDo.RouteOrdering.CommitTaskListOrder(ordered, sourceTasks)
    if type(orderedTasks) ~= "table" then
      local logged = logOrdering(
        "Could not publish task order: " .. tostring(orderError))
      SetStatus(logged and "Could not publish the task order. See /todotracker log."
        or "Could not publish the task order; diagnostic logging is unavailable.")
      return
    end
    local boundEdges, bindError = ToDo.RouteOrdering.BindTaskListEdgeSources(
      edges, orderedTasks, travelTime)
    if type(boundEdges) ~= "table" then
      local logged = logOrdering(
        "Could not bind task-list edge lookups: " .. tostring(bindError))
      SetStatus(logged and "Could not publish task details. See /todotracker log."
        or "Could not publish task details; diagnostic logging is unavailable.")
      return
    end
    ToDo._taskListSteps = orderedTasks
    ToDo._taskListOrderTravelTime = travelTime
    ToDo._taskListEdges = boundEdges
    if job.origin then
      local orderedOrigin = {
        c = job.origin.c, x = job.origin.x, y = job.origin.y,
      }
      ToDo._nearestTaskListState.lastOrderedOrigin = orderedOrigin
      ToDo._nearestTaskListState.movementResortOrigin =
        { c = orderedOrigin.c, x = orderedOrigin.x, y = orderedOrigin.y }
    end
    ToDo.TaskListQuestProgressIndices({})
    activeStepIndex = nil
    local function stepIsComplete(step)
      if type(step) ~= "table" then return true end
      if step.objectiveSatisfied == true or step.heldItemsCovered == true then return true end
      if step.objectiveCurrentKnown == false then return false end
      local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
      local required = tonumber(step.inventoryRequired or step.objectiveRequired)
      return required and required > 0 and current and current >= required
    end
    for index, step in ipairs(orderedTasks) do
      if not stepIsComplete(step) then
        activeStepIndex = index
        break
      end
    end
    if not quiet then
      if initialLoad then
        local function setInitialLoadStatus(message)
          if initialLoad.recipeWarning then
            message = message .. " Recipe reminder note: "
              .. tostring(initialLoad.recipeWarning)
          end
          SetStatus(message)
        end
        if initialLoad.explorerError then
          setInitialLoadStatus("Could not update Target Goals. See /todotracker log.")
        elseif #ordered == 0 then
          setInitialLoadStatus("No tasks match the enabled task sources.")
        elseif type(travelTime) == "function" then
          local orderText =
            ToDo.RouteSettings.GetTaskListOrderingLabel(ordering):lower()
          setInitialLoadStatus("Tasks loaded in " .. orderText
            .. " order. Build a route from Target Goals when ready.")
        else
          local detail = tostring(initialLoad.modelError
            or "The travel network could not be calculated.")
          local logged = type(ToDo.LogDiagnostic) == "function"
            and ToDo.LogDiagnostic("Task list travel estimate error", detail) ~= false
          local orderText = ToDo.RouteSettings.GetTaskListOrderingLabel(ordering):lower()
          if ToDo.RouteSettings.IsTravelTaskListOrdering(ordering) then
            orderText = "source"
          end
          setInitialLoadStatus(logged
            and "Tasks loaded in " .. orderText .. " order; travel estimates unavailable. See /todotracker log."
            or "Tasks loaded in " .. orderText .. " order; travel estimates unavailable and diagnostic logging is unavailable.")
        end
      else
        SetStatus("Tasks reordered by " .. (ordering == "path" and "path."
          or ordering == "chain" and "time to complete quest chain."
          or ordering == "time" and "time to complete."
          or ToDo.RouteSettings.GetTaskListOrderingLabel(ordering):lower() .. "."))
      end
    end
    if initialLoad and #ToDo._taskListSteps > 0 then
      ToDo.EnsureTaskListMovementEvents()
    end
    if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
    if initialLoad
      and not (type(snapshot) == "table"
        and type(snapshot.planningContext) == "table"
        and snapshot.planningContext.taskListFutureTasksIncluded == true) then
      local loaded, loadError = ToDo.EnsureTaskListFutureTasks()
      if loaded == false then
        SetStatus(loadError or "Future tasks could not be prepared.")
      end
    end
    ToDo.AutoTrackTaskListTop(
      type(previousSteps) == "table" and previousSteps[1],
      ToDo._taskListSteps[1])
    if ordering == "nearest" and not reuseQuestCompletionCache then
      startQuestCompletionEstimateJob()
    end
    if type(ToDo.CheckTaskListMovementResort) == "function" then
      ToDo.CheckTaskListMovementResort()
    end
  end
  local resume
  job.resumeGeneration = 0
  job.resuming = false
  local function scheduleResume(delayMS)
    job.resumeGeneration = job.resumeGeneration + 1
    local generation = job.resumeGeneration
    local function callback()
      if generation ~= job.resumeGeneration
        or job.completed or ToDo._taskListOrderingJob ~= job then
        return
      end
      resume()
    end
    if not ToDo.Ports.After(delayMS / 1000, callback, "task-list ordering") then
      finish(nil, nil, nil, nil, "The client timer API is unavailable.")
    end
  end
  job.reschedule = function()
    if job.completed or job.resuming or ToDo._taskListOrderingJob ~= job then return end
    scheduleResume(ToDo.RouteSettings.NormalizeIncrementalWorkTimerDelayMS(
      db and db.taskListOrderingTimerDelayMS))
  end
  resume = function()
    if job.completed or ToDo._taskListOrderingJob ~= job then return end
    job.resumeGeneration = job.resumeGeneration + 1
    job.resuming = true
    local sliceStartedAt = ToDo.Ports.NowMilliseconds()
    local resumes = 0
    while true do
      local success, ordered, edges, completionByQuest, completionRoutes, errorMessage =
        coroutine.resume(worker, job.cancelRequested)
      resumes = resumes + 1
      if not success then
        job.resuming = false
        finish(nil, nil, nil, nil, ordered)
        return
      end
      if coroutine.status(worker) == "dead" then
        job.resuming = false
        finish(ordered, edges, completionByQuest, completionRoutes, errorMessage)
        return
      end
      local now = ToDo.Ports.NowMilliseconds()
      local workBudgetMS =
        ToDo.RouteSettings.NormalizeIncrementalWorkBudgetMS(
          db and db.taskListOrderingWorkBudgetMS)
      if resumes >= ToDo.RouteOrdering.TaskListOrderingMaxResumesPerCallback
        or not Number(sliceStartedAt) or not Number(now)
        or now < sliceStartedAt
        or now - sliceStartedAt >= workBudgetMS then
        break
      end
    end
    job.resuming = false
    scheduleResume(ToDo.RouteSettings.NormalizeIncrementalWorkTimerDelayMS(
      db and db.taskListOrderingTimerDelayMS))
  end
  scheduleResume(0)
  return true
end

ToDo.RouteOrdering.TaskListEstimateRefreshSeconds = 0.75
ToDo.RouteOrdering.TaskListMovementResortDistanceYards = 20
ToDo.RouteOrdering.TaskListMovementCheckSeconds = 0.5

ToDo.RouteOrdering.CopyTaskListMovementPoint = function(point)
  return { c = point.c, x = point.x, y = point.y }
end

ToDo.RouteOrdering.IsTaskListMovementOrdering = function(ordering)
  return ToDo.RouteSettings.IsTravelTaskListOrdering(ordering)
    or ordering == "time" or ordering == "chain" or ordering == "level"
end

ToDo.RouteOrdering.ScheduleTaskListMovementCheck = function(state)
  if state.movementResortCheckScheduled or not state.moving then return true end
  state.movementResortCheckToken = (state.movementResortCheckToken or 0) + 1
  local token = state.movementResortCheckToken
  state.movementResortCheckScheduled = true
  if ToDo.Ports.After(ToDo.RouteOrdering.TaskListMovementCheckSeconds,
      function()
        if token ~= state.movementResortCheckToken then return end
        state.movementResortCheckScheduled = false
        ToDo.CheckTaskListMovementResort()
      end, "task-list movement resort check") == false then
    state.movementResortCheckScheduled = false
    local message = "Could not schedule automatic Task List movement checks."
    if type(ToDo.LogDiagnostic) == "function" then
      ToDo.LogDiagnostic("Task-list movement resort", message)
    end
    SetStatus(message)
    return false
  end
  return true
end

ToDo.StopTaskListMovementResortCheck = function()
  local state = ToDo._nearestTaskListState
  if type(state) ~= "table" then return end
  state.movementResortCheckToken = (state.movementResortCheckToken or 0) + 1
  state.movementResortCheckScheduled = false
end

ToDo.CheckTaskListMovementResort = function(resetOrigin, forceRefresh)
  local state = ToDo._nearestTaskListState
  if type(state) ~= "table" then return false end
  if not (db and db.taskListRecalculateTravelAfterMovement == true)
    or not ToDo._taskListMode
    or type(ToDo._taskListSteps) ~= "table"
    or type(ToDo._taskListSourceTasks) ~= "table" then
    ToDo.StopTaskListMovementResortCheck()
    return false
  end
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db and db.taskListOrdering)
  if ordering ~= "path"
    and not ToDo.RouteSettings.IsTaskListSnapshotOrdering(ordering) then
    ToDo.StopTaskListMovementResortCheck()
    return false
  end
  local playerOK, origin = pcall(ToDo.WorldContext.Player)
  if not playerOK or not HasWorldPoint(origin) then
    if state.moving then
      ToDo.RouteOrdering.ScheduleTaskListMovementCheck(state)
    end
    return false
  end
  local anchor = state.movementResortOrigin or state.lastOrderedOrigin
  local refreshRequested = forceRefresh == true
  if resetOrigin or not HasWorldPoint(anchor) then
    state.movementResortOrigin =
      ToDo.RouteOrdering.CopyTaskListMovementPoint(origin)
  else
    local distance
    if origin.c ~= anchor.c then
      distance = math.huge
    elseif type(WorldGeometry) == "table"
      and type(WorldGeometry.Distance) == "function" then
      local distanceOK, measured = pcall(WorldGeometry.Distance, origin, anchor)
      if distanceOK and Number(measured) and measured >= 0 then
        distance = measured
      end
    end
    if distance and distance >= ToDo.RouteOrdering.TaskListMovementResortDistanceYards then
      refreshRequested = true
    end
  end
  if refreshRequested then
      local shouldResort =
        ToDo.RouteOrdering.IsTaskListMovementOrdering(ordering)
      local preserveOrder = ordering == "path" or not shouldResort
      local refreshAlreadyRunning = preserveOrder
        and type(state.estimateRefreshJob) == "table"
      local started, reason
      if shouldResort then
        started, reason = ToDo.SetTaskListOrdering(ordering, true)
      else
        started, reason =
          ToDo.StartNearestTaskListEstimateRefresh(false, true, true)
      end
      if started == true then
        if not refreshAlreadyRunning then
          state.movementResortOrigin =
            ToDo.RouteOrdering.CopyTaskListMovementPoint(origin)
        end
        state.movementResortError = nil
      else
        local message = (shouldResort
          and "Automatic Task List re-sort could not start: "
          or "Automatic Task List estimate refresh could not start: ")
          .. tostring(reason or "the ordering could not be started.")
        if state.movementResortError ~= message then
          state.movementResortError = message
          if type(ToDo.LogDiagnostic) == "function" then
            ToDo.LogDiagnostic("Task-list movement resort", message)
          end
          SetStatus(message)
        end
      end
  end
  if state.moving then ToDo.RouteOrdering.ScheduleTaskListMovementCheck(state) end
  return true
end

ToDo.RouteOrdering.TaskActivitySeconds = function(task)
  local seconds = tonumber(ToDo.TaskListEstimates.GetCurrent(
    task, "estimatedTaskSeconds"))
  return Number(seconds) and seconds >= 0 and seconds or 0
end

ToDo.StartProgressiveTaskListEstimateRefresh = function(origin)
  local PROGRESSIVE_ESTIMATE_RENDER_INTERVAL_MS = 1000
  local state = ToDo._nearestTaskListState
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db and db.taskListOrdering)
  local sourceTasks = ToDo._taskListSourceTasks
  local steps = ToDo._taskListSteps
  local travelTime = ToDo._taskListTravelTime
  if type(state) ~= "table" or not HasWorldPoint(origin)
    or not ToDo.RouteSettings.IsTravelTaskListOrdering(ordering)
    or not ToDo._taskListMode or type(sourceTasks) ~= "table"
    or type(steps) ~= "table" or type(travelTime) ~= "function" then
    return false, "The progressive Task List estimate inputs are unavailable."
  end
  local function sameOrigin(first, second)
    return HasWorldPoint(first) and HasWorldPoint(second)
      and first.c == second.c and first.x == second.x and first.y == second.y
  end
  local function copyOrigin(point)
    return { c = point.c, x = point.x, y = point.y }
  end
  local function logRefresh(message)
    if type(ToDo.LogDiagnostic) ~= "function" then return false end
    return ToDo.LogDiagnostic("Task-list estimate refresh", message) ~= false
  end
  local function nowMilliseconds()
    local now = ToDo.Ports.NowMilliseconds()
    return Number(now) and now or nil
  end
  local function elapsedMilliseconds(startedAt)
    local finishedAt = nowMilliseconds()
    return Number(startedAt) and Number(finishedAt)
      and math.max(0, finishedAt - startedAt) or 0
  end
  local function addTiming(summary, key, value)
    summary[key] = (summary[key] or 0) + (value or 0)
    local maxKey = "max" .. key:sub(1, 1):upper() .. key:sub(2)
    summary[maxKey] = math.max(summary[maxKey] or 0, value or 0)
  end
  local function recordTiming(job, finishedAt, windowShown)
    local summary = state.progressiveEstimateTimingSummary
    if type(summary) ~= "table" or summary.mode ~= ordering then
      summary = {
        startedAt = job.startedAt,
        mode = ordering,
        count = 0,
      }
      state.progressiveEstimateTimingSummary = summary
    end
    summary.count = summary.count + 1
    summary.lastRouteKey = job.step and job.step.routeKey
    addTiming(summary, "estimateWorkMs", job.estimateWorkMs)
    addTiming(summary, "estimateElapsedMs", job.estimateElapsedMs)
    addTiming(summary, "commitMs", job.commitMs)
    addTiming(summary, "sortMs", job.sortMs)
    addTiming(summary, "edgeMs", job.edgeMs)
    addTiming(summary, "indexMs", job.indexMs)
    addTiming(summary, "renderMs", job.renderMs)
    if job.renderDeferred then
      summary.coalescedRenderCount = (summary.coalescedRenderCount or 0) + 1
    end
    summary.maxEstimateSliceMs = math.max(
      summary.maxEstimateSliceMs or 0, job.maxEstimateSliceMs or 0)
    summary.maxPublishMs = math.max(
      summary.maxPublishMs or 0, job.publishMs or 0)
    summary.lastSortRows = job.sortRows or 0
    local span = Number(finishedAt) and Number(summary.startedAt)
      and math.max(0, finishedAt - summary.startedAt) or 0
    local slow = (job.maxEstimateSliceMs or 0) >= 16
      or (job.sortMs or 0) >= 16 or (job.edgeMs or 0) >= 16
      or (job.indexMs or 0) >= 16 or (job.renderMs or 0) >= 16
      or (job.publishMs or 0) >= 16
    if span >= 10000 or slow then
      logRefresh(string.format(
        "Progressive timing mode=%s rows=%d over %.0fms (last route=%s): estimate work=%.1fms max-task=%.1fms elapsed=%.1fms max-slice=%.1fms; commit=%.1f/%.1fms sort=%.1f/%.1fms (full rows %d) edges=%.1f/%.1fms indices=%.1f/%.1fms render=%.1f/%.1fms (total/max, window %s; %d estimates coalesced); publish max=%.1fms.",
        ordering, summary.count, span, tostring(summary.lastRouteKey or "?"),
        summary.estimateWorkMs, summary.maxEstimateWorkMs,
        summary.estimateElapsedMs, summary.maxEstimateSliceMs,
        summary.commitMs, summary.maxCommitMs,
        summary.sortMs, summary.maxSortMs,
        summary.lastSortRows,
        summary.edgeMs, summary.maxEdgeMs,
        summary.indexMs, summary.maxIndexMs,
        summary.renderMs, summary.maxRenderMs,
        windowShown and "open" or "closed",
        summary.coalescedRenderCount or 0, summary.maxPublishMs))
      state.progressiveEstimateTimingSummary = nil
    end
  end
  local function renderProgressiveEstimate()
    local frame = windows.frame
    local windowShown = frame and frame.IsShown
      and frame:IsShown() or false
    local explorer = ToDo.TaskExplorer
    local canUpdateExplorer = type(explorer) == "table"
      and type(explorer.UpdateRouteStatus) == "function"
    if not windowShown and not canUpdateExplorer then
      return 0, false, false
    end

    state.progressiveEstimateRenderUpdateCount =
      (state.progressiveEstimateRenderUpdateCount or 0) + 1
    local function draw(deferred)
      local coalescedUpdates =
        state.progressiveEstimateRenderUpdateCount or 1
      state.progressiveEstimateRenderScheduled = false
      state.progressiveEstimateRenderUpdateCount = 0
      local startedAt = nowMilliseconds()
      local currentFrame = windows.frame
      local currentWindowShown = currentFrame and currentFrame.IsShown
        and currentFrame:IsShown() or false
      local windowRenderStartedAt = nowMilliseconds()
      if currentWindowShown and type(currentFrame.Render) == "function" then
        currentFrame:Render()
      end
      local windowRenderMs = elapsedMilliseconds(windowRenderStartedAt)
      local currentExplorer = ToDo.TaskExplorer
      local explorerRenderStartedAt = nowMilliseconds()
      if type(currentExplorer) == "table"
        and type(currentExplorer.UpdateRouteStatus) == "function" then
        currentExplorer.UpdateRouteStatus()
      end
      local explorerRenderMs = elapsedMilliseconds(explorerRenderStartedAt)
      local renderMs = elapsedMilliseconds(startedAt)
      state.progressiveEstimateLastRenderAt = nowMilliseconds()
      if deferred then
        local metrics = currentWindowShown and currentFrame.routeRenderMetrics
        if type(metrics) == "table" then
          logRefresh(string.format(
            "Coalesced Task List render completed in %.1fms after %d estimate update(s): window/explorer=%.1f/%.1fms; filled %.0f viewport rows (task %.0f, objective %.0f, zone %.0f, other %.0f) from %.0f layout items across %.0f route tasks; prepare/fill/map=%.1f/%.1f/%.1fms.",
            renderMs, coalescedUpdates, windowRenderMs, explorerRenderMs,
            tonumber(metrics.visibleRowWidgets) or 0,
            tonumber(metrics.visibleTaskRows) or 0,
            tonumber(metrics.visibleObjectiveRows) or 0,
            tonumber(metrics.visibleZoneRows) or 0,
            tonumber(metrics.visibleOtherRows) or 0,
            tonumber(metrics.layoutItemCount) or 0,
            tonumber(metrics.routeTaskCount) or 0,
            tonumber(metrics.layoutPreparationMs) or 0,
            tonumber(metrics.widgetFillMs) or 0,
            tonumber(metrics.routeMapMs) or 0))
        else
          logRefresh(string.format(
            "Coalesced Task List render completed in %.1fms after %d estimate update(s).",
            renderMs, coalescedUpdates))
        end
      end
      return renderMs, currentWindowShown, deferred == true
    end

    local now = nowMilliseconds()
    local lastRender = tonumber(state.progressiveEstimateLastRenderAt)
    local remainingMs = Number(now) and Number(lastRender)
      and PROGRESSIVE_ESTIMATE_RENDER_INTERVAL_MS - (now - lastRender) or 0
    if remainingMs <= 0 then return draw(false) end
    if state.progressiveEstimateRenderScheduled then
      return 0, windowShown, true
    end

    state.progressiveEstimateRenderScheduled = true
    if ToDo.Ports.After(remainingMs / 1000, function()
        draw(true)
      end, "coalesced Task List estimate render") == false then
      state.progressiveEstimateRenderScheduled = false
      logRefresh("Could not schedule a coalesced Task List render; rendering the latest order immediately.")
      return draw(false)
    end
    return 0, windowShown, true
  end
  local function scheduleNext(delay)
    if state.estimateRefreshScheduled then return true end
    state.estimateRefreshToken = (state.estimateRefreshToken or 0) + 1
    local token = state.estimateRefreshToken
    state.estimateRefreshScheduled = true
    if ToDo.Ports.After(delay, function()
        if token ~= state.estimateRefreshToken then return end
        state.estimateRefreshScheduled = false
        if state.progressiveEstimateActive then
          ToDo.StartNearestTaskListEstimateRefresh(false)
        end
      end, "nearest task-list estimate refresh") == false then
      state.estimateRefreshScheduled = false
      state.progressiveEstimateActive = false
      logRefresh("Could not schedule the next progressive estimate; the client timer API is unavailable.")
      return false
    end
    return true
  end

  local activeJob = state.estimateRefreshJob
  if type(activeJob) == "table" then
    if activeJob.manualRun == true then return true end
    if activeJob.progressive == true
      and activeJob.sourceTasks == sourceTasks
      and activeJob.steps == steps
      and activeJob.ordering == ordering
      and sameOrigin(activeJob.origin, origin) then
      return true
    end
    activeJob.cancelRequested = true
    activeJob.completed = true
    state.estimateRefreshJob = nil
  end
  state.estimateRefreshToken = (state.estimateRefreshToken or 0) + 1
  state.estimateRefreshScheduled = false
  if state.progressiveEstimateSourceTasks ~= sourceTasks
    or state.progressiveEstimateOrdering ~= ordering then
    state.progressiveEstimateSourceTasks = sourceTasks
    state.progressiveEstimateOrdering = ordering
    state.progressiveEstimateOrigins = setmetatable({}, { __mode = "k" })
  end
  local estimatedOrigins = state.progressiveEstimateOrigins
  if type(estimatedOrigins) ~= "table" then
    estimatedOrigins = setmetatable({}, { __mode = "k" })
    state.progressiveEstimateOrigins = estimatedOrigins
  end
  state.progressiveEstimateActive = true
  local nextStep
  for _, step in ipairs(steps) do
    if not sameOrigin(estimatedOrigins[step], origin) then
      nextStep = step
      break
    end
  end
  if not nextStep then
    state.progressiveEstimateActive = false
    return true
  end

  local job = {
    cancelRequested = false,
    completed = false,
    progressive = true,
    manualRun = false,
    origin = copyOrigin(origin),
    startedAt = nowMilliseconds(),
    estimateWorkMs = 0,
    maxEstimateSliceMs = 0,
    resumeCount = 0,
    lastProgressAt = nowMilliseconds(),
    ordering = ordering,
    sourceTasks = sourceTasks,
    steps = steps,
    step = nextStep,
  }
  local worker = coroutine.create(function()
    return ToDo.RouteOrdering.BuildNearestTaskList(
      sourceTasks, job.origin, travelTime, ordering,
      function()
        if job.cancelRequested then return false end
        return coroutine.yield() ~= true
      end, {
        estimateOnlyTask = nextStep,
        hideCompleted = true,
        hideFuture = false,
        includeCompletedRows = false,
        includeActivityTime = ordering ~= "travel"
          and not (db and db.taskListEstimateActivityTime == false),
        skipQuestCompletion = true,
        reportProgress = function(phase, completed, total, detail)
          job.progressPhase = phase
          job.progressCompleted = completed
          job.progressTotal = total
          job.progressDetail = detail
        end,
      })
  end)
  state.estimateRefreshJob = job

  local function finish(ordered, errorMessage)
    if job.completed or state.estimateRefreshJob ~= job then return end
    job.completed = true
    state.estimateRefreshJob = nil
    if job.cancelRequested or not state.progressiveEstimateActive
      or not ToDo._taskListMode
      or ToDo._taskListSteps ~= steps
      or ToDo._taskListSourceTasks ~= sourceTasks
      or ToDo._taskListTravelTime ~= travelTime
      or ToDo.RouteSettings.NormalizeTaskListOrdering(db and db.taskListOrdering)
        ~= ordering then
      return
    end
    job.estimateElapsedMs = elapsedMilliseconds(job.startedAt)
    if type(ordered) ~= "table" or #ordered ~= 1 then
      logRefresh("Progressive estimate failed for route "
        .. tostring(nextStep.routeKey or "?") .. ": "
        .. tostring(errorMessage or "the task estimate returned no result."))
      state.progressiveEstimateActive = false
      return
    end
    local publishStartedAt = nowMilliseconds()
    local commitStartedAt = nowMilliseconds()
    local committed, commitError =
      ToDo.RouteOrdering.CommitTaskListOrder(ordered, sourceTasks)
    job.commitMs = elapsedMilliseconds(commitStartedAt)
    if type(committed) ~= "table" then
      logRefresh("Could not publish progressive estimate: "
        .. tostring(commitError or "the task estimate is invalid."))
      state.progressiveEstimateActive = false
      return
    end
    estimatedOrigins[nextStep] = copyOrigin(job.origin)
    local previousTop = steps[1]
    local sortStartedAt = nowMilliseconds()
    local sorted, sortError =
      ToDo.RouteOrdering.SortTaskListByEstimate(steps, ordering)
    job.sortMs = elapsedMilliseconds(sortStartedAt)
    if type(sorted) ~= "table" then
      logRefresh("Could not sort progressive estimates: "
        .. tostring(sortError or "the updated task order is invalid."))
      state.progressiveEstimateActive = false
      return
    end
    job.sortRows = #steps
    for index, step in ipairs(sorted) do steps[index] = step end
    for index = #sorted + 1, #steps do steps[index] = nil end
    local edgeStartedAt = nowMilliseconds()
    local edges, edgeError = ToDo.RouteOrdering.BuildTaskListEdges(
      steps, job.origin, travelTime, ordering)
    job.edgeMs = elapsedMilliseconds(edgeStartedAt)
    if type(edges) ~= "table" then
      logRefresh("Could not refresh Task List edge data: "
        .. tostring(edgeError or "the edge data is invalid."))
      state.progressiveEstimateActive = false
      return
    end
    ToDo._taskListEdges = edges
    ToDo._taskListOrderTravelTime = travelTime
    ToDo._nearestTaskListState.lastOrderedOrigin = copyOrigin(job.origin)
    ToDo._nearestTaskListState.movementResortOrigin = copyOrigin(job.origin)
    local indexStartedAt = nowMilliseconds()
    ToDo.TaskListQuestProgressIndices({})
    activeStepIndex = nil
    for index, step in ipairs(steps) do
      local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
      local required = tonumber(step.inventoryRequired or step.objectiveRequired)
      local complete = step.objectiveSatisfied == true
        or step.heldItemsCovered == true
        or step.objectiveCurrentKnown ~= false and required and required > 0
          and current and current >= required
      if not complete then activeStepIndex = index; break end
    end
    job.indexMs = elapsedMilliseconds(indexStartedAt)
    local windowShown
    job.renderMs, windowShown, job.renderDeferred =
      renderProgressiveEstimate()
    ToDo.AutoTrackTaskListTop(previousTop, steps[1])
    job.publishMs = elapsedMilliseconds(publishStartedAt)
    local now = ToDo.Ports.NowMilliseconds()
    recordTiming(job, now, windowShown)
    scheduleNext(ToDo.RouteOrdering.TaskListEstimateRefreshSeconds)
  end
  local function resume()
    if job.completed or state.estimateRefreshJob ~= job then return end
    local callbackStartedAt = nowMilliseconds()
    local success, ordered, errorMessage = coroutine.resume(
      worker, job.cancelRequested)
    local callbackMs = elapsedMilliseconds(callbackStartedAt)
    job.resumeCount = job.resumeCount + 1
    job.estimateWorkMs = job.estimateWorkMs + callbackMs
    job.maxEstimateSliceMs = math.max(job.maxEstimateSliceMs, callbackMs)
    if not success then
      finish(nil, ordered)
    elseif coroutine.status(worker) == "dead" then
      finish(ordered, errorMessage)
    else
      local now = nowMilliseconds()
      if Number(now) and Number(job.startedAt) and Number(job.lastProgressAt)
        and now - job.lastProgressAt >= 10000 then
        logRefresh(string.format(
          "Progressive estimate still running mode=%s route=%s elapsed=%.0fms work=%.1fms callbacks=%d max-slice=%.1fms; phase=%s detail=%s.",
          ordering, tostring(nextStep.routeKey or "?"),
          now - job.startedAt, job.estimateWorkMs, job.resumeCount,
          job.maxEstimateSliceMs, tostring(job.progressPhase or "?"),
          tostring(job.progressDetail or "not reported")))
        job.lastProgressAt = now
      end
      if not ToDo.Ports.After(0, resume, "nearest task-list estimate refresh") then
        finish(nil, "The client timer API is unavailable.")
      end
    end
  end
  if not ToDo.Ports.After(0, resume, "nearest task-list estimate refresh") then
    finish(nil, "The client timer API is unavailable.")
    return false, "The client timer API is unavailable."
  end
  return true
end

ToDo.StartNearestTaskListEstimateRefresh = function(
    manualRun, allowStationary, preserveOrder)
  manualRun = manualRun == true
  allowStationary = allowStationary == true
  preserveOrder = preserveOrder == true
  local state = ToDo._nearestTaskListState
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db and db.taskListOrdering)
  local isCompletionOrdering = ordering == "time" or ordering == "chain"
  if type(state) ~= "table" then
    return false, manualRun and "Task List estimate state is unavailable." or nil
  end
  local progressive = not manualRun and not preserveOrder
    and ToDo.RouteSettings.IsTravelTaskListOrdering(ordering)
  if not manualRun and not state.moving
    and not state.progressiveEstimateActive and not progressive
    and not allowStationary then
    return false
  end
  if not ToDo._taskListMode
    or type(ToDo._taskListSteps) ~= "table"
    or type(ToDo._taskListSourceTasks) ~= "table" then
    return false, manualRun
      and "Load the Task List before re-estimating."
      or nil
  end
  if type(ToDo._taskListTravelTime) ~= "function" then
    local snapshotService = ToDo.RoutePlannerInputSnapshot
    local snapshot = type(snapshotService) == "table"
      and type(snapshotService.Get) == "function" and snapshotService.Get()
    if type(snapshot) ~= "table" or type(snapshot.planningContext) ~= "table"
      or snapshotService.staleReason then
      return false, manualRun
        and "The loaded planner snapshot is unavailable or stale." or nil
    end
    local sourceTasks, steps = ToDo._taskListSourceTasks, ToDo._taskListSteps
    local function retryAfterTravelModel()
      if state.travelEstimateRetryScheduled then return true end
      state.travelEstimateRetryToken = (state.travelEstimateRetryToken or 0) + 1
      local token = state.travelEstimateRetryToken
      state.travelEstimateRetryScheduled = true
      if not ToDo.Ports.After(0.5, function()
          if token ~= state.travelEstimateRetryToken then return end
          state.travelEstimateRetryScheduled = false
          if ToDo._taskListMode and ToDo._taskListSteps == steps
            and ToDo._taskListSourceTasks == sourceTasks
            and ToDo.RouteSettings.NormalizeTaskListOrdering(
              db and db.taskListOrdering) == ordering then
            local started, retryError =
              ToDo.StartNearestTaskListEstimateRefresh(
                manualRun, true, preserveOrder)
            if started ~= true and retryError then
              SetStatus(tostring(retryError))
            end
          end
        end, "Task List travel estimate retry") then
        state.travelEstimateRetryScheduled = false
        return false, "The client timer API is unavailable."
      end
      return true
    end
    if type(ToDo._taskListTravelModelJob) == "table" then
      return retryAfterTravelModel()
    end
    if type(ToDo._startTaskListTravelModel) ~= "function" then
      return false, "The Task List travel model builder is unavailable."
    end
    ToDo._startTaskListTravelModel(snapshot, nil,
      function(job, travelTime, modelError, walkingTime, travelPath)
        if job.cancelled or not ToDo._taskListMode
          or ToDo._taskListSteps ~= steps
          or ToDo._taskListSourceTasks ~= sourceTasks
          or ToDo.RouteSettings.NormalizeTaskListOrdering(
            db and db.taskListOrdering) ~= ordering
          or snapshotService.Get() ~= snapshot or snapshotService.staleReason then
          return
        end
        if type(travelTime) ~= "function" then
          local detail = tostring(modelError
            or "The Task List travel model could not be calculated.")
          local logged = type(ToDo.LogDiagnostic) == "function"
            and ToDo.LogDiagnostic("Task-list estimate refresh", detail) ~= false
          SetStatus(logged
            and "Could not calculate Task List travel estimates. See /todotracker log."
            or "Could not calculate Task List travel estimates; diagnostic logging is unavailable.")
          return
        end
        if type(ToDo.DungeonTravel) == "table"
          and type(ToDo.DungeonTravel.Wrap) == "function" then
          travelTime = ToDo.DungeonTravel.Wrap(travelTime)
        end
        ToDo._taskListTravelTime = travelTime
        ToDo._taskListWalkingTime = walkingTime
        ToDo._taskListTravelPath =
          type(travelPath) == "function" and travelPath or nil
        local started, estimateError =
          ToDo.StartNearestTaskListEstimateRefresh(
            manualRun, true, preserveOrder)
        if started ~= true and estimateError then
          SetStatus(tostring(estimateError))
        end
      end)
    return true
  end
  if not progressive and (state.estimateRefreshJob
    or state.estimateRefreshScheduled) then
    if manualRun then
      return false, "A Task List estimate refresh is already running or scheduled."
    end
    return true
  end

  local playerOK, origin = pcall(ToDo.WorldContext.Player)
  if not playerOK or not HasWorldPoint(origin) then
    return false, manualRun and "The current player position is unavailable." or nil
  end
  if progressive then
    return ToDo.StartProgressiveTaskListEstimateRefresh(origin)
  end
  local steps = ToDo._taskListSteps
  local sourceTasks = ToDo._taskListSourceTasks
  local travelTime = ToDo._taskListTravelTime
  local cachedCompletionCache = ToDo.GetTaskListQuestCompletionCache(
    sourceTasks, travelTime)
  local startedAt = ToDo.Ports.NowMilliseconds()
  local function logRefresh(message)
    if type(ToDo.LogDiagnostic) ~= "function" then return false end
    return ToDo.LogDiagnostic("Task-list estimate refresh", message) ~= false
  end
  if manualRun then
    logRefresh(string.format(
      "Manual one-shot re-estimate started for %d displayed tasks in %s mode; row order will be preserved.",
      #steps, ordering))
  end
  local job = {
    cancelRequested = false,
    completed = false,
    manualRun = manualRun,
  }
  local worker = coroutine.create(function()
    local workCount, taskPointChecks, routeStartChecks = 0, 0, 0
    local lastProgressAt = startedAt
    local function checkpoint()
      workCount = workCount + 1
      if job.cancelRequested then return false end
      if workCount % 8 == 0 then
        local now = ToDo.Ports.NowMilliseconds()
        if Number(now) and Number(lastProgressAt) and now - lastProgressAt >= 10000 then
          logRefresh(string.format(
            "Still mode=%s after %.0f ms (visible tasks=%d, candidate points=%d, cached route starts=%d).",
            ordering, now - startedAt, #steps, taskPointChecks, routeStartChecks))
          lastProgressAt = now
        end
        return coroutine.yield() ~= true
      end
      return true
    end
    local function estimatePoint(task, isRouteStart)
      return ToDo.RouteOrdering.EstimateTaskPoint(
        task, origin, travelTime, function()
          if isRouteStart then
            routeStartChecks = routeStartChecks + 1
          else
            taskPointChecks = taskPointChecks + 1
          end
          return checkpoint()
        end, ToDo.RouteSettings.IsTravelTaskListOrdering(ordering))
    end
    local completionByQuest, completionRoutes
    if isCompletionOrdering then
      local canReuseCompletionCache = type(cachedCompletionCache) == "table"
        and type(cachedCompletionCache.completionByQuest) == "table"
        and type(cachedCompletionCache.completionRoutes) == "table"
      if canReuseCompletionCache then
        completionByQuest, completionRoutes = {}, {}
        for key, seconds in pairs(cachedCompletionCache.completionByQuest) do
          completionByQuest[key] = seconds
        end
        for key, route in pairs(cachedCompletionCache.completionRoutes) do
          completionRoutes[key] = route
        end
        for key, route in pairs(completionRoutes) do
          if type(route) == "table" and HasWorldPoint(route.firstPoint)
            and Number(route.remainingSeconds) and route.remainingSeconds >= 0
            and route.remainingSeconds < UNREACHABLE_TRAVEL_TIME then
            local _, seconds, keepGoing = estimatePoint(
              { point = route.firstPoint }, true)
            if not keepGoing then
              return nil, nil, nil, nil, nil, "cancelled"
            end
            completionByQuest[key] = Number(seconds) and seconds >= 0
              and seconds < UNREACHABLE_TRAVEL_TIME
              and (seconds + route.remainingSeconds) or math.huge
          end
          if not checkpoint() then
            return nil, nil, nil, nil, nil, "cancelled"
          end
        end
      else
        local refreshed, errorMessage, estimates, routes =
          ToDo.RouteOrdering.BuildNearestTaskList(
          sourceTasks, origin, travelTime, ordering, checkpoint, {
            hideCompleted = true,
            hideFuture = false,
            includeCompletedRows = true,
            includeActivityTime = not (db and db.taskListEstimateActivityTime == false),
          })
        if type(refreshed) ~= "table" then
          return nil, nil, nil, nil, nil, errorMessage
        end
        completionByQuest, completionRoutes = estimates or {}, routes or {}
      end
    end
    local chainCompletionByQuest
    if ordering == "chain" then
      local chainError
      chainCompletionByQuest, chainError =
        ToDo.RouteOrdering.BuildQuestChainCompletionEstimates(
          sourceTasks, travelTime, completionByQuest, completionRoutes,
          checkpoint)
      if not chainCompletionByQuest then
        return nil, nil, nil, nil, nil, chainError
      end
    end

    local updates = {}
    for _, step in ipairs(steps) do
      local point, travelSeconds, keepGoing = estimatePoint(step, false)
      if not keepGoing then
        return nil, nil, nil, nil, nil, "cancelled"
      end
      local validTravel = Number(travelSeconds) and travelSeconds >= 0
        and travelSeconds < UNREACHABLE_TRAVEL_TIME
      local localTotal = validTravel and (travelSeconds
        + (ordering == "travel" and 0
          or ToDo.RouteOrdering.TaskActivitySeconds(step))) or travelSeconds
      local completionSeconds =
        ToDo.TaskListEstimates.GetCurrent(
          step, "estimatedQuestCompletionSeconds")
      if ordering == "time" then
        local questID = tonumber(step.questID)
        completionSeconds = questID and completionByQuest[tostring(questID)]
          or nil
      elseif ordering == "chain" then
        local questID = tonumber(step.questID)
        completionSeconds = questID and completionByQuest[tostring(questID)]
          or nil
      end
      local chainCompletionSeconds
      if ordering == "chain" then
        local questID = tonumber(step.questID)
        chainCompletionSeconds = questID
          and chainCompletionByQuest[tostring(questID)] or nil
      end
      local totalSeconds = ordering == "time" and (completionSeconds or localTotal)
        or ordering == "chain" and (chainCompletionSeconds or localTotal)
        or localTotal
      updates[#updates + 1] = {
        step = step,
        point = point,
        travelSeconds = validTravel and travelSeconds or nil,
        totalSeconds = totalSeconds,
        completionSeconds = completionSeconds,
        chainCompletionSeconds = chainCompletionSeconds,
      }
      if not checkpoint() then
        return nil, nil, nil, nil, nil, "cancelled"
      end
    end
    return updates, completionByQuest, completionRoutes,
      taskPointChecks, routeStartChecks
  end)
  state.estimateRefreshJob = job

  local function finish(updates, completionByQuest, completionRoutes,
      taskPointChecks, routeStartChecks, errorMessage)
    if job.completed or state.estimateRefreshJob ~= job then return end
    job.completed = true
    state.estimateRefreshJob = nil
    if job.cancelRequested
      or not manualRun and not allowStationary and not state.moving
      or not ToDo._taskListMode or ToDo._taskListSteps ~= steps
      or ToDo._taskListSourceTasks ~= sourceTasks
      or ToDo.RouteSettings.NormalizeTaskListOrdering(db and db.taskListOrdering)
          ~= ordering then
      return
    end
    if type(updates) ~= "table" then
      logRefresh("Failed: "
        .. tostring(errorMessage or "travel estimates could not be refreshed."))
      return
    end
    if isCompletionOrdering then
      ToDo.SaveTaskListQuestCompletionCache(
        sourceTasks, origin, travelTime, completionByQuest, completionRoutes)
    end
    local finishedAt = ToDo.Ports.NowMilliseconds()
    local elapsed = math.max(0, finishedAt - startedAt)
    local lastLogAt = state.lastEstimateRefreshLogAt
    if manualRun or not Number(lastLogAt) or elapsed >= 10000
      or finishedAt - lastLogAt >= 10000 then
      logRefresh(string.format(
        "%s mode=%s in %.1f ms (visible tasks=%d, candidate points=%d, cached route starts=%d; row order unchanged).",
        manualRun and "Manual one-shot re-estimate completed" or "Completed",
        ordering, elapsed, #steps, taskPointChecks or 0, routeStartChecks or 0))
      state.lastEstimateRefreshLogAt = finishedAt
    end
    for _, update in ipairs(updates) do
      local step = update.step
      local travelSeconds = tonumber(update.travelSeconds)
      local totalSeconds = tonumber(update.totalSeconds)
      local completionSeconds = tonumber(update.completionSeconds)
      local chainCompletionSeconds = tonumber(update.chainCompletionSeconds)
      ToDo.TaskListEstimates.Update(step, {
        estimatedTravelSeconds = Number(travelSeconds)
          and travelSeconds >= 0 and travelSeconds < UNREACHABLE_TRAVEL_TIME
          and travelSeconds or nil,
        estimatedTotalSeconds = Number(totalSeconds) and totalSeconds >= 0
          and totalSeconds < UNREACHABLE_TRAVEL_TIME and totalSeconds or nil,
        estimatedQuestCompletionSeconds =
          Number(completionSeconds) and completionSeconds >= 0
            and completionSeconds < UNREACHABLE_TRAVEL_TIME
            and completionSeconds or nil,
        estimatedQuestChainCompletionSeconds =
          Number(chainCompletionSeconds) and chainCompletionSeconds >= 0
            and chainCompletionSeconds < UNREACHABLE_TRAVEL_TIME
            and chainCompletionSeconds or nil,
        point = update.point,
      }, {
        "estimatedTravelSeconds",
        "estimatedTotalSeconds",
        "estimatedQuestCompletionSeconds",
        "estimatedQuestChainCompletionSeconds",
      })
      if update.point and ordering ~= "path" then
        ToDo.TaskListEstimates.Set(step, { point = update.point })
      end
    end
    RenderOpenWindows()
    if preserveOrder and not manualRun then
      ToDo.CheckTaskListMovementResort()
    end
  end

  local started, scheduleError = ToDo.TaskListEstimates.Run(
    job, worker, function(updates, completionByQuest, completionRoutes,
        taskPointChecks, routeStartChecks, errorMessage)
      finish(updates, completionByQuest, completionRoutes,
        taskPointChecks, routeStartChecks, errorMessage)
    end, function(workerError)
      finish(nil, nil, nil, nil, nil, workerError)
    end, "nearest task-list estimate refresh")
  if not started then return false, scheduleError end
  return true
end

ToDo.RepositionTaskListQuests = function(questIDs)
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(db and db.taskListOrdering)
  if not ToDo._taskListMode or ToDo._taskListPathActive == true
    or not ToDo.RouteSettings.IsTravelTaskListOrdering(ordering) then
    return false, "Localized quest ordering requires nearest Task List mode."
  end
  local sourceTasks, oldSteps = ToDo._taskListSourceTasks, ToDo._taskListSteps
  local travelTime = ToDo._taskListTravelTime
  if type(sourceTasks) ~= "table" or type(oldSteps) ~= "table"
    or type(travelTime) ~= "function" then
    return false, "The loaded task list or travel model is unavailable."
  end
  local orderingJob = ToDo._taskListOrderingJob
  if type(orderingJob) == "table" then
    orderingJob.cancelRequested = true
    orderingJob.completed = true
    ToDo._taskListOrderingJob = nil
  end

  ToDo.TaskListQuestProgressIndices({})
  local index = ToDo._taskListQuestProgressIndex
  local affected = {}
  for rawID, value in pairs(type(questIDs) == "table" and questIDs or {}) do
    local id = value == true and tonumber(rawID) or tonumber(value)
    if id then affected[id] = true end
  end
  if not next(affected) then return true end

  local tasks, sourceIndices, localKeys = {}, {}, {}
  for questID in pairs(affected) do
    for _, taskIndex in ipairs(index.sourceByQuest[questID] or {}) do
      if not sourceIndices[taskIndex] then
        sourceIndices[taskIndex] = true
        local task = sourceTasks[taskIndex]
        tasks[#tasks + 1] = task
        if type(task) == "table" and type(task.routeKey) == "string" then
          localKeys[task.routeKey] = true
        end
      end
    end
  end
  local playerOK, origin = pcall(ToDo.WorldContext.Player)
  if not playerOK or not HasWorldPoint(origin) then
    return false, "The current player position is unavailable."
  end

  local currentKeys = {}
  for _, step in ipairs(oldSteps) do
    if type(step) == "table" and type(step.routeKey) == "string" then
      currentKeys[step.routeKey] = true
    end
  end
  local eligible = {}
  for _, task in ipairs(tasks) do
    local externallyBlocked = false
    for _, dependencyKey in ipairs(type(task) == "table"
        and task.requiredStopKeys or {}) do
      if not localKeys[dependencyKey] and not currentKeys[dependencyKey] then
        local dependency = index.sourceByRouteKey[dependencyKey]
        if type(dependency) == "table" and dependency.objectiveSatisfied ~= true
          and dependency.heldItemsCovered ~= true then
          local current = tonumber(dependency.inventoryCurrent
            or dependency.objectiveCurrent)
          local required = tonumber(dependency.inventoryRequired
            or dependency.objectiveRequired)
          if dependency.objectiveCurrentKnown == false
            or not (required and required > 0 and current and current >= required) then
            externallyBlocked = true
            break
          end
        end
      end
    end
    if not externallyBlocked then eligible[#eligible + 1] = task end
  end

  local questSteps, orderError = ToDo.RouteOrdering.BuildNearestTaskList(
    eligible, origin, travelTime, ordering, nil, {
      hideCompleted = true,
      hideFuture = false,
      includeCompletedRows = false,
      includeActivityTime = ordering ~= "travel"
        and not (db and db.taskListEstimateActivityTime == false),
      skipQuestCompletion = true,
    })
  if type(questSteps) ~= "table" then
    return false, tostring(orderError or "The affected quest could not be ordered.")
  end
  local orderedQuestTasks, commitError =
    ToDo.RouteOrdering.CommitTaskListOrder(questSteps, sourceTasks)
  if type(orderedQuestTasks) ~= "table" then
    return false, tostring(commitError or "The affected task order is invalid.")
  end

  local updated = {}
  for _, step in ipairs(oldSteps) do
    local questID = type(step) == "table"
      and tonumber(step.plannedForAvailableQuestID or step.questID)
    if not questID or not affected[questID] then updated[#updated + 1] = step end
  end
  local function rank(step)
    local seconds = type(step) == "table"
      and tonumber(ToDo.TaskListEstimates.GetCurrent(step, "estimatedTravelSeconds")
        or ToDo.TaskListEstimates.GetCurrent(step, "estimatedTotalSeconds"))
    return Number(seconds) and seconds >= 0
      and seconds < UNREACHABLE_TRAVEL_TIME and seconds or math.huge
  end
  local function positionOf(routeKey)
    if type(routeKey) ~= "string" then return nil end
    for position, step in ipairs(updated) do
      if step.routeKey == routeKey then return position end
    end
  end
  for _, step in ipairs(orderedQuestTasks) do
    local insertAt = #updated + 1
    for position, existing in ipairs(updated) do
      if rank(existing) > rank(step) then insertAt = position; break end
    end
    for _, dependencyKey in ipairs(step.requiredStopKeys or {}) do
      local dependencyPosition = positionOf(dependencyKey)
      if dependencyPosition then
        insertAt = math.max(insertAt, dependencyPosition + 1)
      end
    end
    if type(step.routeKey) == "string" then
      for position, existing in ipairs(updated) do
        for _, dependencyKey in ipairs(existing.requiredStopKeys or {}) do
          if dependencyKey == step.routeKey then
            insertAt = math.min(insertAt, position)
            break
          end
        end
      end
    end
    table.insert(updated, insertAt, step)
  end

  ToDo._taskListSteps = updated
  ToDo._taskListOrderTravelTime = travelTime
  ToDo._taskListEdges = ToDo.RouteOrdering.BuildTaskListEdges(
    updated, origin, travelTime, ordering)
  activeStepIndex = nil
  for stepIndex, step in ipairs(updated) do
    local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
    local required = tonumber(step.inventoryRequired or step.objectiveRequired)
    local complete = step.objectiveSatisfied == true or step.heldItemsCovered == true
      or step.objectiveCurrentKnown ~= false and required and required > 0
        and current and current >= required
    if not complete then activeStepIndex = stepIndex; break end
  end
  ToDo.TaskListQuestProgressIndices({})
  RenderOpenWindows()
  return true
end

ToDo.TaskListQuestIDsAffectedByRefresh = function(questIDs, context)
  local affected = {}
  local discovery = type(context) == "table" and context.discovery
  for rawID, value in pairs(type(questIDs) == "table" and questIDs or {}) do
    local questID = value == true and tonumber(rawID) or tonumber(value)
    if questID then
      affected[questID] = true
      if type(discovery) == "table"
        and type(discovery.affectedQuestIDs) == "function" then
        local ok, dependents = pcall(discovery.affectedQuestIDs, questID)
        if not ok or type(dependents) ~= "table" then
          return nil, "Could not check dependencies for quest #"
            .. tostring(questID) .. ": " .. tostring(dependents)
        end
        for _, dependent in ipairs(dependents) do
          dependent = tonumber(dependent)
          if dependent then affected[dependent] = true end
        end
      end
    end
  end
  return affected
end

ToDo.RefreshLoadedTaskListQuestState = function(
    tasks, context, refreshedQuestIDs, affectedQuestIDs)
  local projection = type(context) == "table" and context.availableQuestProjection
  local availability = type(projection) == "table" and projection.availability
  local availableQuestIDs = type(availability) == "table" and availability.available
  local activeQuestIDs = type(context) == "table"
    and type(context.goalState) == "table"
    and context.goalState.activeQuests
  local completedQuestIDs = type(context) == "table"
    and type(context.goalState) == "table"
    and context.goalState.completedQuests
  local updated, activated = {}, {}
  local function hasQuest(values, questID)
    if type(values) ~= "table" then return false end
    local value = values[questID]
    if value == nil then value = values[tostring(questID)] end
    return value == true or value == 1 or type(value) == "table"
  end
  for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
    if type(task) ~= "table" then
      updated[#updated + 1] = task
    else
      local replacement
      local requiredStopKeys = task.requiredStopKeys
      if type(requiredStopKeys) == "table" then
        local retained = {}
        for _, key in ipairs(requiredStopKeys) do
          local completedID = type(key) == "string"
            and tonumber(key:match("^quest%-turnin:(%d+)$"))
          if not completedID or not refreshedQuestIDs
            or refreshedQuestIDs[completedID] ~= true
            or not (completedQuestIDs and (completedQuestIDs[completedID] == true
              or completedQuestIDs[tostring(completedID)] == true)) then
            retained[#retained + 1] = key
          else
            replacement = replacement or ToDo.RouteSourceCache.CopyFields(task)
          end
        end
        if replacement then
          replacement.requiredStopKeys = #retained > 0 and retained or nil
        end
      end

      local questID = task.kind == "availableQuest" and tonumber(task.questID)
      local isAvailable = questID and availableQuestIDs
        and (availableQuestIDs[questID] == true
          or availableQuestIDs[tostring(questID)] == true)
        and affectedQuestIDs and affectedQuestIDs[questID] == true
      if task.futureUntilAccepted == true and isAvailable then
        replacement = replacement or ToDo.RouteSourceCache.CopyFields(task)
        replacement.futureUntilAccepted = nil
        replacement.futureQuestStage = nil
        replacement.plannedForAvailableQuestID = nil
        activated[questID] = true
      end
      local isUnavailable = questID and availableQuestIDs
        and affectedQuestIDs and affectedQuestIDs[questID] == true
        and (availableQuestIDs[questID] == false
          or availableQuestIDs[tostring(questID)] == false)
      local isActive = questID and hasQuest(activeQuestIDs, questID)
      local isCompleted = questID and hasQuest(completedQuestIDs, questID)
      if not (task.kind == "availableQuest" and isUnavailable
          and task.futureUntilAccepted ~= true and task.futureQuestStage ~= true
          and not isActive and not isCompleted) then
        updated[#updated + 1] = replacement or task
      end
    end
  end
  return updated, activated
end

ToDo.RefreshNearestTaskListQuestSources = function(questIDs, acceptedQuestIDs)
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(db and db.taskListOrdering)
  if not ToDo._taskListMode or ToDo._taskListPathActive == true
    or not ToDo.RouteSettings.IsTaskListSnapshotOrdering(ordering) then
    return false, "Localized quest-source refresh requires a snapshot-based Task List ordering."
  end
  if type(ToDo._taskListSourceTasks) ~= "table" then
    return false, "The loaded task-list source is unavailable."
  end

  local affected = {}
  for rawID, value in pairs(type(questIDs) == "table" and questIDs or {}) do
    local id = value == true and tonumber(rawID) or tonumber(value)
    if id then affected[id] = true end
  end
  if not next(affected) then return true end
  local accepted = {}
  for rawID, value in pairs(type(acceptedQuestIDs) == "table"
      and acceptedQuestIDs or {}) do
    local id = value == true and tonumber(rawID) or tonumber(value)
    if id and id > 0 and id == math.floor(id) then accepted[id] = true end
  end

  local objectiveIDs, turnInIDs, questError = SelectedQuestIDs(false, false)
  if not objectiveIDs then
    return false, tostring(questError or "The current quest list is unavailable.")
  end
  local pvpObjectiveIDs, pvpTurnInIDs, pvpQuestError = SelectedQuestIDs(false, true)
  if not pvpObjectiveIDs then
    return false, tostring(pvpQuestError or "The current PvP quest list is unavailable.")
  end

  local function changedIDs(ids)
    local selected = {}
    for _, id in ipairs(ids or {}) do
      id = tonumber(id)
      if id and affected[id] then selected[#selected + 1] = id end
    end
    return selected
  end
  local regularObjectives, regularTurnIns =
    changedIDs(objectiveIDs), changedIDs(turnInIDs)
  local pvpObjectives, pvpTurnIns =
    changedIDs(pvpObjectiveIDs), changedIDs(pvpTurnInIDs)
  local collector = ToDo.QuestObjectiveProgress
  if type(collector) ~= "table" or type(collector.CollectStops) ~= "function" then
    return false, "The quest objective task collector is unavailable."
  end

  local replacements, unmappedRows = {}, {}
  local function collect(objectives, turnIns)
    if #objectives == 0 and #turnIns == 0 then return true end
    local stops, _, collectError, unmapped = collector.CollectStops(
      ToDo.Ports.Get("mapwise"), objectives, turnIns, function() end)
    if type(stops) ~= "table" then
      return false, tostring(collectError or "Quest task collection failed.")
    end
    for _, stop in ipairs(stops) do
      if type(stop) == "table" then replacements[#replacements + 1] = stop end
    end
    for _, row in ipairs(type(unmapped) == "table" and unmapped or {}) do
      if type(row) == "table" then unmappedRows[#unmappedRows + 1] = row end
    end
    return true
  end
  local collected, collectError = collect(regularObjectives, regularTurnIns)
  if not collected then return false, collectError end
  collected, collectError = collect(pvpObjectives, pvpTurnIns)
  if not collected then return false, collectError end

  local previousSourceTasks = ToDo._taskListSourceTasks
  local inputs = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(inputs) == "table" and inputs.Get()
  local dungeonRegions = {}
  local function rememberDungeonRegions(tasks)
    for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
      if type(task) == "table" then
        if task.kind == "dungeonEntry" and type(task.routeKey) == "string" then
          dungeonRegions[task.routeKey] = task
        end
        local region = type(task.dungeonRegion) == "table" and task.dungeonRegion
        local key = region and (region.regionKey or region.routeKey)
        if type(key) == "string" then dungeonRegions[key] = region end
      end
    end
  end
  rememberDungeonRegions(previousSourceTasks)
  if type(snapshot) == "table" then
    rememberDungeonRegions(snapshot.tasks)
    rememberDungeonRegions(snapshot.taskListSeedTasks)
  end
  local preparedReplacements, prepareError =
    ToDo.DungeonTravel.Prepare(replacements, dungeonRegions)
  if type(preparedReplacements) ~= "table" then
    return false, tostring(prepareError or "The changed quest tasks could not be prepared.")
  end
  replacements = preparedReplacements

  local function isAffectedSourceTask(task)
    if type(task) ~= "table" then return false end
    local plannedForQuestID = tonumber(task.plannedForAvailableQuestID)
    if plannedForQuestID and accepted[plannedForQuestID] then
      return task.kind ~= "availableQuest"
    end
    if task.plannedForAvailableQuestID ~= nil then return false end
    local kind = task.kind
    return (kind == "objective" or kind == "turnin" or kind == "dungeonEntry"
      or kind == "craft" or kind == "craftReagent" or kind == "unknownSource")
      and affected[tonumber(task.questID)] == true
  end
  local function copyReplacement(task)
    local replacement = ToDo.RouteSourceCache.CopyFields(task)
    if type(replacement) == "table" and replacement.kind == "availableQuest"
      and accepted[tonumber(replacement.questID)] then
      replacement.objectiveSatisfied = true
    end
    return replacement
  end
  local function retainTask(task)
    if type(task) == "table" and task.kind == "availableQuest"
      and accepted[tonumber(task.questID)] then
      return copyReplacement(task)
    end
    return task
  end
  local function replaceTasks(tasks)
    local nextTasks, replacementByRouteKey, inserted, insertedKeys = {}, {}, {}, {}
    for _, task in ipairs(replacements) do
      if type(task.routeKey) == "string" then
        replacementByRouteKey[task.routeKey] = task
      end
    end
    for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
      local replacement = type(task) == "table"
        and type(task.routeKey) == "string"
        and replacementByRouteKey[task.routeKey]
      if isAffectedSourceTask(task) then
        -- The current quest's objective or turn-in is replaced below.
      elseif replacement then
        nextTasks[#nextTasks + 1] = copyReplacement(replacement)
        inserted[replacement] = true
        if type(replacement.routeKey) == "string" then
          insertedKeys[replacement.routeKey] = true
        end
      else
        nextTasks[#nextTasks + 1] = retainTask(task)
      end
    end
    for _, task in ipairs(replacements) do
      if not inserted[task] and not (task.routeKey and insertedKeys[task.routeKey]) then
        nextTasks[#nextTasks + 1] = copyReplacement(task)
        if type(task.routeKey) == "string" then insertedKeys[task.routeKey] = true end
      end
    end
    return nextTasks
  end

  local function removeAffectedTasks(tasks)
    local retained = {}
    for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
      if not isAffectedSourceTask(task) then retained[#retained + 1] = task end
    end
    return retained
  end

  if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
    ToDo.StopNearestTaskListEstimateRefresh()
  end
  if type(ToDo.StopTaskListQuestCompletionEstimate) == "function" then
    ToDo.StopTaskListQuestCompletionEstimate()
  end
  local refreshQuestIDs = ToDo.RouteSourceCache.CopyFields(affected)
  local affectedTaskQuestIDs, affectedError =
    ToDo.TaskListQuestIDsAffectedByRefresh(refreshQuestIDs,
      type(snapshot) == "table" and snapshot.planningContext)
  if not affectedTaskQuestIDs then return false, affectedError end
  local sourceTasks, activatedQuestIDs = ToDo.RefreshLoadedTaskListQuestState(
    replaceTasks(previousSourceTasks),
    type(snapshot) == "table" and snapshot.planningContext,
    refreshQuestIDs, affectedTaskQuestIDs)
  for questID in pairs(activatedQuestIDs) do affected[questID] = true end
  ToDo._taskListSourceTasks = sourceTasks
  ToDo._taskListFutureTasksCache = nil
  ToDo._taskListQuestProgressIndex = nil
  ToDo._taskListQuestCompletionCache = nil
  if ToDo.RouteSettings.IsTravelTaskListOrdering(ordering) then
    local repositioned, repositionError = ToDo.RepositionTaskListQuests(affected)
    if not repositioned then
      ToDo._taskListSourceTasks = previousSourceTasks
      ToDo._taskListQuestProgressIndex = nil
      return false, tostring(repositionError
        or "The refreshed quest tasks could not be repositioned.")
    end
  end

  if type(snapshot) == "table" and type(snapshot.tasks) == "table"
    and type(inputs) == "table" and type(inputs.Set) == "function" then
    local updated = ToDo.RouteSourceCache.CopyFields(snapshot)
    updated.tasks = ToDo.RefreshLoadedTaskListQuestState(
      replaceTasks(snapshot.tasks), snapshot.planningContext,
      refreshQuestIDs, affectedTaskQuestIDs)
    updated.taskListSeedTasks = ToDo.RefreshLoadedTaskListQuestState(
      replaceTasks(snapshot.taskListSeedTasks or snapshot.tasks),
      snapshot.planningContext, refreshQuestIDs, affectedTaskQuestIDs)
    updated.optionalTasks = ToDo.RefreshLoadedTaskListQuestState(
      removeAffectedTasks(snapshot.optionalTasks), snapshot.planningContext,
      refreshQuestIDs, affectedTaskQuestIDs)
    local context = type(snapshot.planningContext) == "table"
      and ToDo.RouteSourceCache.CopyFields(snapshot.planningContext)
    if context then
      context.conditionalTasks = ToDo.RefreshLoadedTaskListQuestState(
        removeAffectedTasks(context.conditionalTasks), context,
        refreshQuestIDs, affectedTaskQuestIDs)
      local retainedRows = {}
      for _, row in ipairs(context.unmappedRows or {}) do
        if not isAffectedSourceTask(type(row) == "table" and row.task) then
          if type(row) == "table" then
            local updatedRow = ToDo.RouteSourceCache.CopyFields(row)
            updatedRow.task =
              ToDo.RefreshLoadedTaskListQuestState(
                { row.task }, context, refreshQuestIDs, affectedTaskQuestIDs)[1]
            retainedRows[#retainedRows + 1] = updatedRow
          else
            retainedRows[#retainedRows + 1] = row
          end
        end
      end
      for _, row in ipairs(unmappedRows) do retainedRows[#retainedRows + 1] = row end
      context.unmappedRows = retainedRows
      if type(context.discovery) == "table" then
        context.discovery = ToDo.RouteSourceCache.CopyFields(context.discovery)
        context.discovery.conditionalStops = context.conditionalTasks
      end
      updated.planningContext = context
      if type(context.goalPlan) == "table" and type(context.goalState) == "table"
        and type(ToDo.GoalPlanner.FilterStops) == "function" then
        local discovery = context.discovery
        local filtered, evaluation = ToDo.GoalPlanner.FilterStops(
          updated.tasks, context.goalPlan, context.goalState,
          type(discovery) == "table" and discovery.relevantQuestIDs or nil)
        updated.tasks = filtered
        updated.goalEvaluation = evaluation
      end
    end
    local previousReason = inputs.staleReason
    local stored, storeError = inputs.Set(updated, true)
    if not stored then
      local detail = "Quest tasks were updated, but planner inputs could not be synchronized: "
        .. tostring(storeError)
      RouteBuildLog("Task List quest source", detail)
      SetStatus(detail)
    elseif previousReason then
      inputs.MarkStale(previousReason)
      if type(ToDo.RouteStaleness) == "table"
        and type(ToDo.RouteStaleness.UpdateTaskExplorer) == "function" then
        ToDo.RouteStaleness.UpdateTaskExplorer()
      end
    end
  end
  if not ToDo.RouteSettings.IsTravelTaskListOrdering(ordering) then
    local ordered, orderError = ToDo.SetTaskListOrdering(ordering, true)
    if ordered ~= true then
      return false, tostring(orderError or "The refreshed tasks could not be reordered.")
    end
  end

  local refreshedCount = 0
  for _ in pairs(affected) do refreshedCount = refreshedCount + 1 end
  RouteBuildLog("Task List quest source", string.format(
    "Refreshed %d changed quest(s) without recollecting other task sources.",
    refreshedCount))
  return true
end

ToDo.ActivateTaskListQuests = function(acceptedQuestIDs)
  local accepted = {}
  for rawID, value in pairs(type(acceptedQuestIDs) == "table"
      and acceptedQuestIDs or {}) do
    local id = value == true and tonumber(rawID) or tonumber(value)
    if id then accepted[id] = true end
  end
  if not next(accepted) then return false, "No accepted quest IDs were provided." end
  if not ToDo._taskListMode or ToDo._taskListPathActive == true then
    return false, "Quest activation requires a snapshot-based Task List."
  end
  local sourceTasks = ToDo._taskListSourceTasks
  if type(sourceTasks) ~= "table" then
    return false, "The loaded task list is unavailable."
  end
  ToDo.TaskListQuestProgressIndices({})
  local index = ToDo._taskListQuestProgressIndex
  local affected = {}
  for questID in pairs(accepted) do
    affected[questID] = true
    for _, taskIndex in ipairs(index.sourceByQuest[questID] or {}) do
      local task = sourceTasks[taskIndex]
      if type(task) == "table" then
        for _, alternative in ipairs(task.exclusiveAlternatives or {}) do
          local alternativeID = type(alternative) == "table"
            and tonumber(alternative.questID)
          if alternativeID then affected[alternativeID] = true end
        end
        local chosenQuestID = task.exclusiveAlternative
          and tonumber(task.exclusiveWithQuestID)
        if chosenQuestID then affected[chosenQuestID] = true end
      end
    end
  end

  local foundAcceptedTask, foundAcceptedStage = false, false
  for questID in pairs(accepted) do
    for _, taskIndex in ipairs(index.sourceByQuest[questID] or {}) do
      local task = sourceTasks[taskIndex]
      if type(task) == "table" then
        local plannedQuestID = tonumber(task.plannedForAvailableQuestID or task.questID)
        if plannedQuestID and accepted[plannedQuestID] then
          foundAcceptedTask = true
          if task.kind == "objective" or task.kind == "turnin" then
            foundAcceptedStage = true
          end
        end
      end
    end
  end
  if not foundAcceptedTask then
    return false, "The accepted quest is not represented in the loaded task list."
  end
  if not foundAcceptedStage then
    return false, "The accepted quest stages are not in the loaded task list."
  end

  local orderingJob = ToDo._taskListOrderingJob
  if type(orderingJob) == "table" then
    orderingJob.cancelRequested = true
    orderingJob.completed = true
    ToDo._taskListOrderingJob = nil
  end
  if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
    ToDo.StopNearestTaskListEstimateRefresh()
  end
  for questID in pairs(accepted) do
    for _, taskIndex in ipairs(index.sourceByQuest[questID] or {}) do
      local task = sourceTasks[taskIndex]
      local plannedQuestID = type(task) == "table"
        and tonumber(task.plannedForAvailableQuestID or task.questID)
      if plannedQuestID and accepted[plannedQuestID] then
        task.futureUntilAccepted = nil
        task.futureQuestStage = nil
        task.plannedForAvailableQuestID = nil
        task.exclusiveAlternative = nil
        task.exclusiveWithQuestID = nil
        task.exclusiveAlternatives = nil
        if task.kind == "availableQuest" then task.objectiveSatisfied = true end
        if type(task.requiredStopKeys) == "table" then
          local required = {}
          for _, key in ipairs(task.requiredStopKeys) do
            if key ~= "quest-accept:" .. tostring(plannedQuestID) then
              required[#required + 1] = key
            end
          end
          task.requiredStopKeys = #required > 0 and required or nil
        end
      end
    end
  end

  for taskIndex = #sourceTasks, 1, -1 do
    local task = sourceTasks[taskIndex]
    local taskQuestID = type(task) == "table"
      and tonumber(task.plannedForAvailableQuestID or task.questID)
    if taskQuestID and affected[taskQuestID] and not accepted[taskQuestID] then
      table.remove(sourceTasks, taskIndex)
    end
  end
  ToDo._taskListQuestProgressIndex = nil
  ToDo._taskListQuestCompletionCache = nil
  local remainingTasks, remainingSteps, seenSteps = {}, {}, {}
  for _, task in ipairs(sourceTasks) do remainingTasks[task] = true end
  for _, step in ipairs(ToDo._taskListSteps or {}) do
    if remainingTasks[step] then
      remainingSteps[#remainingSteps + 1] = step
      seenSteps[step] = true
    end
  end
  for _, task in ipairs(sourceTasks) do
    local questID = type(task) == "table"
      and tonumber(task.plannedForAvailableQuestID or task.questID)
    if questID and accepted[questID] and task.kind ~= "availableQuest"
      and not task.futureUntilAccepted and not task.futureQuestStage
      and not task.futureTurnIn and not seenSteps[task] then
      local current = tonumber(task.inventoryCurrent or task.objectiveCurrent)
      local required = tonumber(task.inventoryRequired or task.objectiveRequired)
      local complete = task.objectiveSatisfied == true or task.heldItemsCovered == true
        or task.objectiveCurrentKnown ~= false and required and required > 0
          and current and current >= required
      if not complete then
        remainingSteps[#remainingSteps + 1] = task
        seenSteps[task] = true
      end
    end
  end
  ToDo._taskListSteps = remainingSteps
  ToDo._taskListQuestCompletionCache = nil
  ToDo._taskListQuestProgressIndex = nil
  ToDo.TaskListQuestProgressIndices({})
  local playerOK, playerPoint = pcall(ToDo.WorldContext.Player)
  local origin = playerOK and HasWorldPoint(playerPoint) and playerPoint or nil
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(db and db.taskListOrdering)
  ToDo._taskListEdges = ToDo.RouteOrdering.BuildTaskListEdges(
    remainingSteps, origin, ToDo._taskListTravelTime, ordering)
  activeStepIndex = nil
  for index, step in ipairs(remainingSteps) do
    if type(step) == "table" then
      local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
      local required = tonumber(step.inventoryRequired or step.objectiveRequired)
      local complete = step.objectiveSatisfied == true or step.heldItemsCovered == true
        or step.objectiveCurrentKnown ~= false and required and required > 0
          and current and current >= required
      if not complete then
        activeStepIndex = index
        break
      end
    end
  end
  if type(ToDo.RefreshRecipeTaskListWorkflows) == "function" then
    ToDo.RefreshRecipeTaskListWorkflows(changedItems, nil, nil, newLocation)
  end
  RenderOpenWindows()
  return true
end

ToDo.RefreshNearestTaskListFromLoadedSources =
  function(completedQuestIDs, refreshTrace, refreshQuestIDs)
  if not ToDo._taskListMode or ToDo._taskListPathActive == true then
    return false, "The nearest task list is not active."
  end
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db and db.taskListOrdering)
  if not ToDo.RouteSettings.IsTaskListSnapshotOrdering(ordering) then
    return false, "The current task-list ordering cannot be refreshed from a snapshot."
  end
  local inputs = ToDo.RoutePlannerInputSnapshot
  local snapshot = type(inputs) == "table" and inputs.Get()
  if type(snapshot) ~= "table" or type(snapshot.tasks) ~= "table" then
    return false, "The current planner task snapshot is unavailable."
  end
  if inputs.staleReason then
    return false, tostring(inputs.staleReason)
  end
  if type(inputs.MatchesSettings) ~= "function"
    or not inputs.MatchesSettings(snapshot.planningContext, db) then
    return false, "The loaded planner snapshot no longer matches current settings."
  end
  if not plannerValuesEqual(snapshot.filters, currentPlannerFilters()) then
    return false, "The loaded planner snapshot no longer matches current task filters."
  end
  if ToDo.RouteSettings.IsTravelTaskListOrdering(ordering)
    and type(completedQuestIDs) == "table"
    and next(completedQuestIDs) then
    local activated, activationError = ToDo.ActivateTaskListQuests(
      completedQuestIDs)
    if activated then return true end
    if type(ToDo.LogDiagnostic) == "function" then
      ToDo.LogDiagnostic("Task list quest activation",
        tostring(activationError or "Localized activation was unavailable."))
    end
  end

  local previousSourceTasks = ToDo._taskListSourceTasks
  if type(previousSourceTasks) ~= "table" then
    return false, "The loaded task-list source is unavailable."
  end
  local sourceTasks = previousSourceTasks
  local orderingJob = ToDo._taskListOrderingJob
  if type(orderingJob) == "table" then
    orderingJob.cancelRequested = true
    orderingJob.completed = true
    ToDo._taskListOrderingJob = nil
  end
  if type(ToDo.StopNearestTaskListEstimateRefresh) == "function" then
    ToDo.StopNearestTaskListEstimateRefresh()
  end
  local previousTaskReferences = {}
  for index, task in ipairs(previousSourceTasks) do
    previousTaskReferences[index] = task
  end
  local accepted = {}
  for rawID, value in pairs(type(completedQuestIDs) == "table"
      and completedQuestIDs or {}) do
    local questID = value == true and tonumber(rawID) or tonumber(value)
    if questID and questID > 0 then accepted[questID] = true end
  end
  local unavailableExclusiveQuestIDs = {}
  for _, task in ipairs(sourceTasks) do
    local questID = type(task) == "table" and tonumber(task.questID)
    if questID and accepted[questID] then
      if type(task.exclusiveAlternatives) == "table" then
        for _, alternative in ipairs(task.exclusiveAlternatives) do
          local alternativeID = type(alternative) == "table"
            and tonumber(alternative.questID)
          if alternativeID then unavailableExclusiveQuestIDs[alternativeID] = true end
        end
      end
      local chosenQuestID = task.exclusiveAlternative
        and tonumber(task.exclusiveWithQuestID)
      if chosenQuestID then unavailableExclusiveQuestIDs[chosenQuestID] = true end
    end
  end
  if next(unavailableExclusiveQuestIDs) then
    local retainedTasks = {}
    for _, task in ipairs(sourceTasks) do
      local questID = type(task) == "table"
        and tonumber(task.plannedForAvailableQuestID or task.questID)
      if not questID or not unavailableExclusiveQuestIDs[questID] then
        retainedTasks[#retainedTasks + 1] = task
      end
    end
    sourceTasks = retainedTasks
  end
  local seenPickups, sourceIndexByRouteKey = {}, {}
  for index, task in ipairs(sourceTasks) do
    local routeKey = type(task) == "table" and task.routeKey
    if type(routeKey) == "string" then
      sourceIndexByRouteKey[routeKey] = index
    end
    if type(task) == "table" then
      local questID = tonumber(task.plannedForAvailableQuestID or task.questID)
      if questID and accepted[questID] then
        task.futureUntilAccepted = nil
        task.futureQuestStage = nil
        task.plannedForAvailableQuestID = nil
        task.exclusiveAlternative = nil
        task.exclusiveWithQuestID = nil
        task.exclusiveAlternatives = nil
        if type(task.requiredStopKeys) == "table" then
          local required = {}
          for _, key in ipairs(task.requiredStopKeys) do
            if key ~= "quest-accept:" .. tostring(questID) then
              required[#required + 1] = key
            end
          end
          task.requiredStopKeys = #required > 0 and required or nil
        end
      end
      if task.kind == "availableQuest" then
        local pickupQuestID = tonumber(task.questID)
        if pickupQuestID then
          seenPickups[pickupQuestID] = true
          if accepted[pickupQuestID] then task.objectiveSatisfied = true end
        end
      end
    end
  end
  local function isCompletedTask(task)
    if type(task) ~= "table" then return false end
    if task.objectiveSatisfied == true or task.heldItemsCovered == true then return true end
    if task.objectiveCurrentKnown == false then return false end
    local current = tonumber(task.inventoryCurrent or task.objectiveCurrent)
    local required = tonumber(task.inventoryRequired or task.objectiveRequired)
    return required and required > 0 and current and current >= required
  end
  for previousIndex, task in ipairs(previousTaskReferences) do
    local questID = type(task) == "table" and tonumber(task.questID)
    local acceptedPickup = type(task) == "table" and task.kind == "availableQuest"
      and questID and accepted[questID] and not seenPickups[questID]
    local routeKey = type(task) == "table" and task.routeKey
    local plannedQuestID = type(task) == "table"
      and tonumber(task.plannedForAvailableQuestID or task.questID)
    if (acceptedPickup or isCompletedTask(task))
      and not (plannedQuestID and unavailableExclusiveQuestIDs[plannedQuestID]) then
      if acceptedPickup then
        task.objectiveSatisfied = true
        seenPickups[questID] = true
      end
      local existingIndex = type(routeKey) == "string"
        and sourceIndexByRouteKey[routeKey]
      if existingIndex then
        sourceTasks[existingIndex] = task
      elseif type(routeKey) ~= "string" or not sourceIndexByRouteKey[routeKey] then
        local insertIndex = #sourceTasks + 1
        if type(routeKey) == "string" then
          for nextIndex = previousIndex + 1, #previousSourceTasks do
            local nextTask = previousTaskReferences[nextIndex]
            local nextKey = type(nextTask) == "table" and nextTask.routeKey
            local currentIndex = type(nextKey) == "string"
              and sourceIndexByRouteKey[nextKey]
            if currentIndex then
              insertIndex = currentIndex
              break
            end
          end
          if insertIndex == #sourceTasks + 1 then
            for priorIndex = previousIndex - 1, 1, -1 do
              local priorTask = previousTaskReferences[priorIndex]
              local priorKey = type(priorTask) == "table" and priorTask.routeKey
              local currentIndex = type(priorKey) == "string"
                and sourceIndexByRouteKey[priorKey]
              if currentIndex then
                insertIndex = currentIndex + 1
                break
              end
            end
          end
        end
        table.insert(sourceTasks, insertIndex, task)
        for key, index in pairs(sourceIndexByRouteKey) do
          if index >= insertIndex then sourceIndexByRouteKey[key] = index + 1 end
        end
        if type(routeKey) == "string" then
          sourceIndexByRouteKey[routeKey] = insertIndex
        end
      end
    end
  end

  local affectedQuestIDs, affectedError =
    ToDo.TaskListQuestIDsAffectedByRefresh(
      refreshQuestIDs, snapshot.planningContext)
  if not affectedQuestIDs then return false, affectedError end
  sourceTasks = ToDo.RefreshLoadedTaskListQuestState(
    sourceTasks, snapshot.planningContext, refreshQuestIDs, affectedQuestIDs)
  local previousSteps = ToDo._taskListSteps
  ToDo._taskListSourceTasks = sourceTasks
  ToDo._taskListFutureTasksCache = nil
  ToDo._taskListQuestCompletionCache = nil
  ToDo._taskListQuestProgressIndex = nil
  ToDo.TaskListQuestProgressIndices({})
  if type(previousSteps) == "table" and next(accepted) then
    local sourceByRouteKey, pendingAcceptedTasks = {}, {}
    for _, task in ipairs(sourceTasks) do
      if type(task) == "table" and type(task.routeKey) == "string" then
        sourceByRouteKey[task.routeKey] = task
      end
      local questID = type(task) == "table"
        and tonumber(task.plannedForAvailableQuestID or task.questID)
      if questID and accepted[questID] then
        pendingAcceptedTasks[questID] = pendingAcceptedTasks[questID] or {}
        pendingAcceptedTasks[questID][#pendingAcceptedTasks[questID] + 1] = {
          task = task,
        }
      end
    end
    local steps, seenRouteKeys, insertedQuestTasks = {}, {}, {}
    local function appendAcceptedTasks(questID)
      if not questID or insertedQuestTasks[questID] then return end
      insertedQuestTasks[questID] = true
      for _, row in ipairs(pendingAcceptedTasks[questID] or {}) do
        local task = row.task
        if type(task.routeKey) ~= "string" or not seenRouteKeys[task.routeKey] then
          steps[#steps + 1] = task
          if type(task.routeKey) == "string" then
            seenRouteKeys[task.routeKey] = true
          end
        end
      end
    end
    for _, oldStep in ipairs(previousSteps) do
      if type(oldStep) == "table" then
        local routeKey = oldStep.routeKey
        local task = type(routeKey) == "string" and sourceByRouteKey[routeKey]
        if task then
          steps[#steps + 1] = task
          seenRouteKeys[routeKey] = true
        end
        local questID = type(task) == "table"
          and tonumber(task.plannedForAvailableQuestID or task.questID)
          or tonumber(oldStep.plannedForAvailableQuestID or oldStep.questID)
        if questID and accepted[questID] then appendAcceptedTasks(questID) end
      end
    end
    for questID in pairs(pendingAcceptedTasks) do appendAcceptedTasks(questID) end
    ToDo._taskListSteps = steps
    ToDo._taskListOrderTravelTime = ToDo._taskListTravelTime
    local playerOK, playerPoint = pcall(ToDo.WorldContext.Player)
    local origin = playerOK and HasWorldPoint(playerPoint) and playerPoint or nil
    ToDo._taskListEdges = ToDo.RouteOrdering.BuildTaskListEdges(
      steps, origin, ToDo._taskListTravelTime, ordering)
    activeStepIndex = nil
    for index, step in ipairs(steps) do
      local complete = step.objectiveSatisfied == true or step.heldItemsCovered == true
      if not complete and step.objectiveCurrentKnown ~= false then
        local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
        local required = tonumber(step.inventoryRequired or step.objectiveRequired)
        complete = required and required > 0 and current and current >= required
      end
      if not complete then
        activeStepIndex = index
        break
      end
    end
    if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
  end

  local started, reason = ToDo.SetTaskListOrdering(ordering, true, nil, refreshTrace)
  if started ~= true then
    if type(RenderOpenWindows) == "function" then RenderOpenWindows() end
    return false, reason
  end
  return true
end

ToDo.RequestNearestTaskListRefresh = function(
    trigger, reloadSources, completedQuestIDs, refreshQuestIDs)
  local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
    db and db.taskListOrdering)
  if not ToDo._taskListMode
    or windows.frame and windows.frame.buildingRoute
    or not ToDo.RouteSettings.IsTaskListSnapshotOrdering(ordering) then
    return false
  end
  local state = ToDo._nearestTaskListState
  if not state.refreshPending then
    state.refreshReloadSources = reloadSources ~= false
    state.refreshCompletedQuestIDs = nil
    state.refreshQuestIDs = nil
    state.refreshDiagnostic = {
      requestedAt = ToDo.RouteEventTraceState.NowMilliseconds(),
      triggers = {},
    }
  elseif reloadSources ~= false then
    state.refreshReloadSources = true
  end
  local refreshDiagnostic = state.refreshDiagnostic
  if type(refreshDiagnostic) == "table" then
    local triggerText = tostring(trigger or "unknown")
    local seenTrigger = false
    for _, existingTrigger in ipairs(refreshDiagnostic.triggers) do
      if existingTrigger == triggerText then
        seenTrigger = true
        break
      end
    end
    if not seenTrigger then
      refreshDiagnostic.triggers[#refreshDiagnostic.triggers + 1] = triggerText
    end
  end
  if type(completedQuestIDs) == "table" then
    state.refreshCompletedQuestIDs = type(state.refreshCompletedQuestIDs) == "table"
      and state.refreshCompletedQuestIDs or {}
    for rawID, value in pairs(completedQuestIDs) do
      state.refreshCompletedQuestIDs[rawID] = value
    end
  end
  if type(refreshQuestIDs) == "table" then
    state.refreshQuestIDs = type(state.refreshQuestIDs) == "table"
      and state.refreshQuestIDs or {}
    for rawID, value in pairs(refreshQuestIDs) do
      local id = value == true and tonumber(rawID) or tonumber(value)
      if id then state.refreshQuestIDs[id] = true end
    end
  end
  state.refreshPending = true
  if state.refreshScheduled then return true end
  state.refreshScheduled = true
  local function attempt()
    state.refreshScheduled = false
    if not state.refreshPending or not ToDo._taskListMode then return end
    local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
      db and db.taskListOrdering)
    if not ToDo.RouteSettings.IsTaskListSnapshotOrdering(ordering) then
      state.refreshPending = false
      state.refreshReloadSources = nil
      state.refreshCompletedQuestIDs = nil
      state.refreshQuestIDs = nil
      state.refreshDiagnostic = nil
      return
    end
    if activePlannerInputSnapshotJob or ToDo._taskListTravelModelJob
      or ToDo._questProgressUpdateScheduled then
      state.refreshScheduled = true
      if ToDo.Ports.After(0.1, attempt, "nearest task-list refresh retry") == false then
        state.refreshScheduled = false
      end
      return
    end
    local shouldReloadSources = state.refreshReloadSources ~= false
    local acceptedQuestIDs = state.refreshCompletedQuestIDs
    local refreshIDs = state.refreshQuestIDs
    local trace = state.refreshDiagnostic
    state.refreshPending = false
    state.refreshReloadSources = nil
    state.refreshCompletedQuestIDs = nil
    state.refreshQuestIDs = nil
    state.refreshDiagnostic = nil
    if type(trace) == "table" then
      trace.callbackStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    end
    local started, reason
    if shouldReloadSources then
      started, reason = ToDo.LoadTaskList()
    elseif type(refreshIDs) == "table" and next(refreshIDs) then
      started, reason = ToDo.RefreshNearestTaskListQuestSources(
        refreshIDs, acceptedQuestIDs)
      if started == false then
        local detail = tostring(reason or "The changed quest tasks could not be refreshed.")
        if type(ToDo.LogDiagnostic) == "function" then
          ToDo.LogDiagnostic("Task List quest source", detail)
        end
        RouteBuildLog(trigger, "Could not refresh changed quest tasks: "
          .. detail .. "; other task sources were not reloaded.")
        SetStatus("Quest task refresh failed: " .. detail
          .. ". Other task sources were not reloaded.")
        return
      end
    else
      started, reason =
        ToDo.RefreshNearestTaskListFromLoadedSources(
          acceptedQuestIDs, trace, refreshIDs)
      if started == false then
        if type(trace) == "table" and type(ToDo.LogDiagnostic) == "function" then
          local failedAt = ToDo.RouteEventTraceState.NowMilliseconds()
          ToDo.LogDiagnostic("Task list ordering", string.format(
            "Event-driven task-list refresh failed before ordering: trigger=%s queue=%.0f ms refresh=%.0f ms endToEnd=%.0f ms (%s).",
            table.concat(trace.triggers or {}, ","),
            math.max(0, (trace.callbackStartedAt or failedAt) - (trace.requestedAt or failedAt)),
            math.max(0, failedAt - (trace.callbackStartedAt or failedAt)),
            math.max(0, failedAt - (trace.requestedAt or failedAt)),
            tostring(reason)))
        end
        RouteBuildLog(trigger, "Could not update the nearest task list from loaded inputs: "
          .. tostring(reason) .. "; task sources were not reloaded.")
        SetStatus("Task list was not refreshed from loaded data: " .. tostring(reason)
          .. ". Reload it manually to refresh task sources.")
        return
      end
    end
    if started == false and not (type(refreshIDs) == "table" and next(refreshIDs)) then
      state.refreshPending = true
      state.refreshReloadSources = true
      state.refreshDiagnostic = trace
      state.refreshScheduled = true
      if ToDo.Ports.After(0.1, attempt, "nearest task-list refresh retry") == false then
        state.refreshScheduled = false
      end
    end
  end
  if ToDo.Ports.After(0, attempt, "nearest task-list refresh") == false then
    attempt()
  end
  return true
end

ToDo.StartAutoBuildOnLogin = function()
  if not db or not db.openOnLogin then return end
  if not windows.frame then windows.CreateWindow() end
  windows.frame:Show()
  windows.frame:Raise()

  local attempt = 0
  local function tryBuild()
    if not db or not db.openOnLogin or not windows.frame or not windows.frame:IsShown() then return end
    attempt = attempt + 1
    local coreReady, playerReady, reason = ToDo.AutoBuildReadiness()
    if coreReady and (playerReady or attempt >= MAX_AUTO_BUILD_READINESS_ATTEMPTS
      or not ToDo.Ports.HasTimer()) then
      if not playerReady then
        FlightPathLog("auto-route-position-timeout", { attempts = attempt, reason = reason })
      end
      if not windows.frame.buildingRoute and (not autoRouteEnabled or #routeSteps == 0)
        and not ToDo._taskListMode then
        ToDo.LoadTaskList()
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
      if not db or not db.openOnLogin or not windows.frame or not windows.frame:IsShown() then return end
      attempt = 0
      tryBuild()
    end)
  end

  if not ToDo.Ports.After(0.5, tryBuild) then
    tryBuild()
  end
end

local function CancelRouteBuildForQuestStateChange(event)
  if activePlannerInputSnapshotJob then
    activePlannerInputSnapshotJob.cancelRequested = true
  end
  local coordinator = routeRefreshCoordinator
  if coordinator and type(coordinator.CancelPendingRefresh) == "function" then
    coordinator:CancelPendingRefresh(event)
  end
  local frame = windows.frame
  if not frame or not frame.buildingRoute then return end
  frame.routeBuildCancelRequested = true
  frame.goalSearchSnapshotChanged = true
  frame.goalSearchUserCancelled = false
  frame.routeBuildCancelledForQuestChange = true
  frame.routeBuildPauseRequested = false
  frame.routeBuildPaused = false
  return frame
end

function ToDo.RouteActionIntegration.MarkSearchLiveProgress(frame, snapshot)
  frame.goalSearchLiveInputs = snapshot
  frame.goalSearchLiveProgress = true
  frame.goalSearchReconciledProgress = true
  if type(routeSteps.goalSearch) == "table" then
    frame.goalSearchNeedsRouteValidation = true
    local alreadyPending = routeSteps.goalSearch.validationPending == true
    routeSteps.goalSearch.exact = false
    routeSteps.goalSearch.approximate = true
    routeSteps.goalSearch.validationPending = true
    if not alreadyPending then RenderOpenWindows() end
  end
end

function ToDo.RouteActionIntegration.ObservePlannerCharacterInput(kind)
  if kind == "bags" and activePlannerInputSnapshotJob then
    return false, nil, false, {}, nil
  end
  if kind == "xp" and activePlannerInputSnapshotJob then
    local job = activePlannerInputSnapshotJob
    local xp, reason = ToDo.QuestXPProjection.FromClient(ToDo.Ports.Get("wow"))
    local previous = job.lastXP
    if type(xp) ~= "table" or type(previous) ~= "table"
      or xp.level ~= previous.level or xp.maxLevel ~= previous.maxLevel
      or xp.xp < previous.xp then
      job.cancelRequested = true
      if reason then RouteBuildLog("Character state", tostring(reason)) end
    else
      if xp.xp ~= previous.xp then job.xpChanged = true end
      job.lastXP = xp
    end
    return
  end
  local inputs = ToDo.RoutePlannerInputSnapshot
  local previous = inputs.Get()
  local changed, reason, relevant, itemChanges, timings =
    ToDo.RouteActionIntegration.RefreshPlannerCharacterInput(kind)
  if changed ~= false and activePlannerInputSnapshotJob then
    activePlannerInputSnapshotJob.cancelRequested = true
  end
  local frame = windows.frame
  if changed ~= false and frame and frame.buildingRoute
    and (frame.goalSearchActive or frame.goalRouteBuild) then
    local oldContext = type(previous) == "table" and previous.planningContext
    local updated = inputs.Get()
    local newContext = type(updated) == "table" and updated.planningContext
    local oldXP = type(oldContext) == "table" and oldContext.initialXPState
    local newXP = type(newContext) == "table" and newContext.initialXPState
    if kind == "bags" and changed == true and relevant == false and not inputs.staleReason then
      if frame.routeBuildPlannerInputs == previous then frame.routeBuildPlannerInputs = updated end
      if frame.goalSearchLiveInputs == previous then frame.goalSearchLiveInputs = updated end
      return changed, reason, relevant, itemChanges, timings
    end
    if kind == "bags" and changed == true and not inputs.staleReason
      and frame.goalSearchRevalidationReady
      and (frame.routeBuildPlannerInputs == previous or frame.goalSearchLiveInputs == previous)
      and type(oldContext) == "table" and type(newContext) == "table" then
      local oldBags = oldContext.goalState and oldContext.goalState.bagItems or {}
      local newBags = newContext.goalState and newContext.goalState.bagItems or {}
      local decreases = false
      for id, count in pairs(oldBags) do
        local key = tonumber(id) or id
        if (tonumber(newBags[key] or newBags[tostring(key)]) or 0) < (tonumber(count) or 0) then
          decreases = true
          break
        end
      end
      if not decreases then
        ToDo.RouteActionIntegration.MarkSearchLiveProgress(frame, updated)
        return changed, reason, relevant, itemChanges, timings
      end
    end
    if kind == "xp" and changed == true and not inputs.staleReason
      and type(oldXP) == "table" and type(newXP) == "table"
      and Number(oldXP.xp) and Number(newXP.xp)
      and Number(oldXP.level) and Number(newXP.level)
      and (newXP.level > oldXP.level
        or newXP.level == oldXP.level and newXP.xp > oldXP.xp)
      and newXP.maxLevel == oldXP.maxLevel
      and (frame.routeBuildPlannerInputs == previous
        or frame.goalSearchLiveInputs == previous) then
      ToDo.RouteActionIntegration.MarkSearchLiveProgress(frame, updated)
      return changed, reason, relevant, itemChanges, timings
    end
    frame.goalSearchSnapshotChanged = true
    if changed == true and not inputs.staleReason
      and (frame.routeBuildPlannerInputs == previous
        or frame.goalSearchLiveInputs == previous
        or frame.routeBuildRestartAfterReconciliation) then
      frame.routeBuildRestartAfterReconciliation = true
    else
      frame.routeBuildRestartAfterReconciliation = false
      if reason then RouteBuildLog("Character state", tostring(reason)) end
    end
    return changed, reason, relevant, itemChanges, timings
  end
  return changed, reason, relevant, itemChanges, timings
end

ToDo.HandleAddonEventNow = function(event, ...)
  local hookTrace = type(ToDo.AddonEventLog) == "table"
    and type(ToDo.AddonEventLog.BeginHook) == "function"
    and ToDo.AddonEventLog.BeginHook(event, ...)
  local function finishHook(message)
    if hookTrace and type(ToDo.AddonEventLog.FinishHook) == "function" then
      ToDo.AddonEventLog.FinishHook(hookTrace, message)
    end
  end
  local function interpretHook(message)
    if hookTrace and type(ToDo.AddonEventLog.InterpretHook) == "function" then
      ToDo.AddonEventLog.InterpretHook(hookTrace, message)
    end
  end
  local name, castGUID, spellID = ...
  local hearthstoneUsed = event == "UNIT_SPELLCAST_SUCCEEDED"
    and name == "player" and tonumber(spellID) == 8690
  if event == "UNIT_SPELLCAST_SUCCEEDED" and not hearthstoneUsed then
    interpretHook("ignored non-hearthstone spell cast")
    finishHook("ignored non-hearthstone spell cast")
    return
  end
  if event == "QUEST_TURNED_IN" then RecordObservedTurnIn(name) end
  if event == "PLAYER_CONTROL_GAINED" or event == "ZONE_CHANGED_NEW_AREA"
    or event == "PLAYER_ENTERING_WORLD" then
    RefreshWalkNavigation(event)
    if event == "PLAYER_ENTERING_WORLD" then
        ToDo.RequestNearestTaskListRefresh(event, event ~= "ZONE_CHANGED_NEW_AREA")
    elseif db and db.taskListRecalculateTravelAfterMovement == true then
      ToDo.CheckTaskListMovementResort(true, true)
    end
    if event == "PLAYER_CONTROL_GAINED" then
      interpretHook("player control restored; walk navigation refreshed")
      finishHook("walk navigation refreshed")
      return
    end
  end
  if event == "BANKFRAME_OPENED" or event == "BANKFRAME_CLOSED"
    or event == "PLAYERBANKSLOTS_CHANGED" then
    HandleBankEvent(event)
    interpretHook("bank state changed")
    finishHook("bank state refreshed")
    return
  end
  if event == "MERCHANT_SHOW" or event == "MERCHANT_CLOSED" then
    questItemKeep.HandleEvent(event)
    interpretHook(event == "MERCHANT_SHOW"
      and "merchant opened" or "merchant closed")
    finishHook("merchant item protection updated")
    return
  end
  if event == "TRADE_SKILL_SHOW" or event == "TRADE_SKILL_LIST_UPDATE" then
    if not tradeSkillScanPending then
      tradeSkillScanPending = true
      local function scan()
        tradeSkillScanPending = false
        CaptureOpenTradeSkill(event)
      end
      if not ToDo.Ports.After(BANK_SCAN_DEBOUNCE_SECONDS, scan, "trade skill scan") then scan() end
    end
    interpretHook("trade-skill data changed")
    finishHook("trade-skill scan scheduled")
    return
  end
  if event == "NEW_RECIPE_LEARNED" then
    local updated, reason =
      ToDo.RouteActionIntegration.ReconcileLearnedRecipe(event, name)
    interpretHook(updated and "learned recipe reconciled"
      or reason or "recipe was already known")
    finishHook(updated and "recipe progress reconciled"
      or reason or "no recipe state changed")
    return
  end
  if event == "BAG_UPDATE_DELAYED" then
    HandleBankEvent(event)
    questItemKeep.HandleEvent(event)
    if activePlannerInputSnapshotJob then
      interpretHook("bag refresh deferred until Target Goals finish loading")
      finishHook("bag state will refresh when Target Goals loading completes")
      return
    end
    local observerStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
    local _, _, _, itemChanges, refreshTimings =
      ToDo.RouteActionIntegration.ObservePlannerCharacterInput("bags")
    local observerMs = ToDo.RouteEventTraceState.NowMilliseconds() - observerStartedAt
    ScheduleBagItemProgressReconciliation(
      ToDo.RouteEventTraceState.NowMilliseconds(), itemChanges)
    local changes = {}
    for _, change in ipairs(type(itemChanges) == "table" and itemChanges or {}) do
      if #changes == 3 then break end
      local direction = change.delta > 0 and "added"
        or change.delta < 0 and "removed" or "changed"
      changes[#changes + 1] = string.format("item #%s %s",
        tostring(change.itemID), direction)
    end
    local message = #changes > 0 and table.concat(changes, ", ")
      or "bag contents changed"
    if type(refreshTimings) == "table" then
      message = message .. string.format(
        " [bag ms observer=%.1f capture=%.1f delta=%.1f refs=%.1f apply=%.1f publish=%.1f explorer=%.1f rows=%.1f render=%.1f]",
        observerMs,
        refreshTimings.captureMs or 0,
        refreshTimings.deltaMs or 0,
        refreshTimings.referenceMs or 0,
        refreshTimings.applyMs or 0,
        refreshTimings.publishMs or 0,
        refreshTimings.explorerMs or 0,
        refreshTimings.explorerRowsMs or 0,
        refreshTimings.explorerRenderMs or 0)
    end
    interpretHook(message)
    finishHook("bag state interpreted; item-progress reconciliation scheduled")
    return
  end
  if event == "PLAYER_XP_UPDATE" then
    if name == nil or name == "player" then
      ToDo.RouteActionIntegration.ObservePlannerCharacterInput("xp")
    end
    interpretHook("experience state changed")
    finishHook("experience state interpreted")
    return
  end
  if event == "ZONE_CHANGED_NEW_AREA" then
    interpretHook("zone changed")
    finishHook("zone change interpreted; route position refreshed")
    return
  end
  if event == "PLAYER_STARTED_MOVING" then
    ToDo._nearestTaskListState.moving = true
    ToDo.CheckTaskListMovementResort()
  elseif event == "PLAYER_STOPPED_MOVING" then
    ToDo._nearestTaskListState.moving = false
    ToDo.StopTaskListMovementResortCheck()
    ToDo.CheckTaskListMovementResort()
  end
  local eventStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
  local eventPhaseTimings = {}
  local function recordEventPhase(name, startedAt)
    local elapsed = math.max(0,
      ToDo.RouteEventTraceState.NowMilliseconds() - startedAt)
    eventPhaseTimings[name] = (eventPhaseTimings[name] or 0) + elapsed
  end
  if hearthstoneUsed and windows.frame and windows.frame.buildingRoute
    and (windows.frame.goalSearchActive or windows.frame.goalRouteBuild) then
    windows.frame.goalSearchSnapshotChanged = true
    windows.frame.routeBuildRestartAfterReconciliation = false
  end
  local taxiEventInfo
  if event == "TAXIMAP_OPENED" then
    taxiEventInfo = { uiMapSystem = name }
  elseif event == "TAXI_NODE_STATUS_CHANGED" then
    taxiEventInfo = { nodeID = name, status = castGUID }
  end
  local taxiCapturePending =
    event == "TAXIMAP_OPENED" or event == "TAXI_NODE_STATUS_CHANGED"
  local routeSignatureBeforeEvent
  if event == "ADDON_LOADED" and name == ADDON then
    ToDo.RouteAnalysis.InitializeSavedVariables()
    local game = ToDo.Ports.Get("wow") or {}
    local installed, tooltipError = questItemKeep.InstallTooltip(
      game.GameTooltip, game.hooksecurefunc)
    if not installed then
      ToDo.LogDiagnostic("Quest item keep tooltip", tostring(tooltipError))
    end
    local masterCatalog = ToDo.MasterDataCatalog
    if type(masterCatalog) == "table" and type(masterCatalog.Initialize) == "function" then
      if type(masterCatalog.SetReadyCallback) == "function" then
        masterCatalog.SetReadyCallback(function()
          if ScheduleTaskSourceRefresh and #routeSteps == 0 then
            ScheduleTaskSourceRefresh("Master provider catalogs loaded")
          end
        end)
      end
      if db and db.autoLoadCatalogs then
        -- Flight-master danger levels are reconciled during route input
        -- collection. Avoid doing that expensive scan while the addon loads.
        local loaded, reason = masterCatalog.Initialize(true)
        if not loaded then
          local logged = type(ToDo.LogDiagnostic) == "function"
            and ToDo.LogDiagnostic("Master catalog load error", tostring(reason)) ~= false
          SetStatus(logged and "Master catalog load failed. See /todotracker log."
            or "Master catalog load failed; diagnostic logging is unavailable.")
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
    windows.CreateLauncher()
    OpenRouteLogChat(false, false)
    ToDo.AddonEventLog.AttachExisting()
    ToDo.Ports.Off("ADDON_LOADED", ToDo.HandleAddonEvent)
    interpretHook("addon loaded; launcher created")
    finishHook("addon initialization complete")
  elseif event ~= "ADDON_LOADED" then
    if event == "PLAYER_ENTERING_WORLD" then
      ApplyRecipeState()
      OpenRouteLogChat(false, false)
      ToDo.AddonEventLog.AttachExisting()
      local masterCatalog = ToDo.MasterDataCatalog
      if type(masterCatalog) == "table" and type(masterCatalog.Initialize) == "function" then
        local loaded, reason = masterCatalog.Initialize()
        if not loaded then
          local logged = type(ToDo.LogDiagnostic) == "function"
            and ToDo.LogDiagnostic("Master catalog load error", tostring(reason)) ~= false
          SetStatus(logged and "Master catalog load failed. See /todotracker log."
            or "Master catalog load failed; diagnostic logging is unavailable.")
        end
      end
    end
    local questLogStateChanged, questLogDiff
    local routeActionHandled = false
    local routeActionNeedsRefresh = false
    local taskListProgressUpdated = false
    local hearthstoneDestinationChanged = false
    local inventoryChanges, inventoryError
    if event == "BAG_UPDATE_DELAYED"
      and type(ToDo.RouteActionIntegration) == "table"
      and type(ToDo.RouteActionIntegration.ReconcileBagItemObjectives) == "function" then
      routeActionHandled = ToDo.RouteActionIntegration.ReconcileBagItemObjectives(event)
    end
    local checkingWorld = event == "PLAYER_ENTERING_WORLD" and windows.frame
      and windows.frame.buildingRoute
      and (windows.frame.goalSearchActive or windows.frame.goalRouteBuild)
    local levelChanged, currentLevel = false, nil
    if event == "PLAYER_LEVEL_UP" or checkingWorld then
      local snapshot = ToDo.RoutePlannerInputSnapshot.Get()
      local state = type(snapshot) == "table" and snapshot.planningContext
        and snapshot.planningContext.goalState
      local game = ToDo.Ports.Get("wow")
      local ok, level = false, nil
      if type(game) == "table" and type(game.UnitLevel) == "function" then
        ok, level = pcall(game.UnitLevel, "player")
      end
      if type(snapshot) == "table" then
        if not ok or not Number(level) or type(state) ~= "table"
          or not Number(tonumber(state.level)) then
          ToDo.RouteActionIntegration.InvalidateActiveSearch(
            "Could not verify the player level after a level event; reload tasks.", event)
        else
          currentLevel = level
          levelChanged = level ~= tonumber(state.level)
        end
      end
    end
    if levelChanged or event == "SPELLS_CHANGED" then
      routeActionHandled =
        ToDo.RouteActionIntegration.ReconcileClassSkillObjectives(event) or routeActionHandled
    end
    if (event == "SPELLS_CHANGED" or checkingWorld)
      and windows.frame and windows.frame.buildingRoute
      and (windows.frame.goalSearchActive or windows.frame.goalRouteBuild) then
      local changed, reason =
        ToDo.RouteActionIntegration.SearchSpellInputsChanged(windows.frame)
      if changed ~= false or routeActionHandled then
        ToDo.RouteActionIntegration.InvalidateActiveSearch(
          changed == nil and ("Could not verify spell inputs: " .. tostring(reason))
            or "Spells affecting loaded tasks or travel changed; reload tasks to update the plan.",
          event)
      end
    end
    if levelChanged then
      local frame = windows.frame
      local continued = frame and frame.buildingRoute
        and (frame.goalSearchActive or frame.goalRouteBuild)
        and ToDo.RouteActionIntegration.ObservePlannerCharacterInput("xp") == true
        and frame.goalSearchLiveInputs == ToDo.RoutePlannerInputSnapshot.Get()
        and not frame.goalSearchSnapshotChanged
      if not continued then
        ToDo.RouteActionIntegration.InvalidateActiveSearch(
          "The player level changed; reload Target Goals to refresh the planning window.", event)
      end
      ToDo.RouteStaleness.UpdateTaskExplorer()
      routeActionHandled =
        ToDo.RouteActionIntegration.ReconcileAvailableQuestCoverage(event, {
          { type = "levelUp", level = currentLevel },
        }) or routeActionHandled
    end
    if checkingWorld then
      ToDo.RouteActionIntegration.ObservePlannerCharacterInput("bags")
      ToDo.RouteActionIntegration.ObservePlannerCharacterInput("xp")
    end
    if event == "QUEST_LOG_UPDATE" or event == "QUEST_WATCH_UPDATE"
      or event == "QUEST_ACCEPTED" or event == "QUEST_TURNED_IN"
      or checkingWorld then
      local questError
      local questStateStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
      questLogStateChanged, questLogDiff, questError = RecordQuestLogState(event, false, event, name)
      recordEventPhase("questState", questStateStartedAt)
      if event == "PLAYER_ENTERING_WORLD" and questError then
        ToDo.RouteActionIntegration.InvalidateActiveSearch(
          "Could not compare the quest log after entering the world: " .. tostring(questError), event)
      end
    end
    if event == "QUEST_TURNED_IN" and not questLogStateChanged and tonumber(name)
      and type(questLogStateTracker.snapshot) == "table"
      and not questLogStateTracker.snapshot[tonumber(name)] then
      local questID = tonumber(name)
      local inputs = ToDo.RoutePlannerInputSnapshot.Get()
      local context = type(inputs) == "table" and inputs.planningContext
      local state = type(context) == "table" and context.goalState
      local game = ToDo.Ports.Get("wow")
      local questLog = type(game) == "table" and game.C_QuestLog
      local getCompleted = type(questLog) == "table" and questLog.GetAllCompletedQuestIDs
      local wasComplete = type(state) == "table" and type(state.completedQuests) == "table"
        and (state.completedQuests[questID] or state.completedQuests[tostring(questID)])
      local handInOnly = false
      for _, step in ipairs(routeSteps) do
        if step.handInOnly == true and tonumber(step.questID) == questID then
          handInOnly = true
          break
        end
      end
      if handInOnly and not ToDo.RoutePlannerInputSnapshot.staleReason
        and type(state) == "table"
        and type(state.captureAvailability) == "table"
        and state.captureAvailability.completedQuests == true
        and type(state.completedQuests) == "table"
        and not wasComplete and type(getCompleted) == "function" then
        local ok, completed = pcall(getCompleted)
        if ok and type(completed) == "table" then
          for _, id in ipairs(completed) do
            if tonumber(id) == questID then
              questLogStateChanged = true
              questLogDiff = {
                addedQuestIDs = {}, removedQuestIDs = { [questID] = true },
                changedQuestIDs = { [questID] = true }, quests = {}, objectives = {},
              }
              break
            end
          end
        end
      end
    end
    if event == "QUEST_TURNED_IN" and tonumber(name) and not questLogStateChanged
      and not (questLogStateTracker.snapshot
        and questLogStateTracker.snapshot[tonumber(name)]) then
      for _, step in ipairs(routeSteps) do
        if step.kind == "turnin"
          and tonumber(step.questID) == tonumber(name) then
          local message = "Quest #" .. tostring(name)
            .. " turn-in could not be confirmed from the quest log."
          ToDo.RoutePlannerInputSnapshot.MarkStale(message .. " Reload Target Goals.")
          RouteBuildLog(event, message)
          SetStatus(message .. " Its route task was retained.")
          ToDo.RouteStaleness.UpdateTaskExplorer()
          break
        end
      end
    end
    interpretHook(ToDo.RouteEventDiagnostics.DescribeAction(event,
      questLogStateChanged, questLogDiff, inventoryChanges, inventoryError, spellID))
    local cancelledQuestBuild, questRevision, expectedQuestChange, continuingProgress
    local expectedAbandons = {}
    if questLogStateChanged then
      local frame, inputs = windows.frame, ToDo.RoutePlannerInputSnapshot
      local snapshot = inputs.Get()
      if frame and frame.buildingRoute and frame.goalRouteBuild
        and (frame.routeBuildPlannerInputs == snapshot
          or frame.goalSearchLiveInputs == snapshot
          or frame.routeBuildRestartAfterReconciliation)
        and type(snapshot) == "table" and not inputs.staleReason then
        local confirmation = ToDo.RouteActionConfirmation
        local taskListSourceTasks = ToDo._taskListMode == true
          and ToDo._taskListSourceTasks or nil
        local expected = confirmation.IsExpectedPlannerQuestChange(
          snapshot, event, name, questLogDiff, taskListSourceTasks)
        if not expected and event ~= "QUEST_TURNED_IN"
          and not next(questLogDiff.addedQuestIDs or {})
          and next(questLogDiff.removedQuestIDs or {}) then
          local candidates, consistent = {}, true
          for rawID in pairs(questLogDiff.removedQuestIDs) do
            local id = tonumber(rawID)
            if not id or questLogDiff.confirmedTurnInQuestIDs
              and (questLogDiff.confirmedTurnInQuestIDs[id]
                or questLogDiff.confirmedTurnInQuestIDs[rawID]) then
              consistent = false
              break
            end
            expectedAbandons[id] = true
            candidates[#candidates + 1] = { questID = id }
          end
          for rawID in pairs(questLogDiff.changedQuestIDs or {}) do
            if not expectedAbandons[tonumber(rawID)] then consistent = false end
          end
          for _, change in ipairs(questLogDiff.objectives or {}) do
            if not expectedAbandons[tonumber(change.questID)] then consistent = false end
          end
          if consistent then
            local projected, accepted = ToDo.GoalQuestDiscovery.ProjectAbandons(
              snapshot, candidates, { allowLocked = true })
            expected = projected and #accepted == #candidates
          end
        end
        local pendingTurnIn = confirmation.IsPendingPlannerTurnInProgress(
          snapshot, questLogDiff, questLogStateTracker.pendingTurnIns,
          taskListSourceTasks)
        if expected or pendingTurnIn then
          questRevision, expectedQuestChange = inputs.revision or 0, questLogDiff
          continuingProgress = frame.goalSearchRevalidationReady
        end
      end
      if not continuingProgress then
        cancelledQuestBuild = CancelRouteBuildForQuestStateChange(event)
      end
    end
    routeSignatureBeforeEvent = not taxiCapturePending
      and ToDo.RouteEventTraceState.RouteSignature(routeSteps) or nil
    if questLogStateChanged and questLogDiff then
      local questReconcileStartedAt = ToDo.RouteEventTraceState.NowMilliseconds()
      local confirmed = event ~= "QUEST_TURNED_IN"
        and questLogDiff.confirmedTurnInQuestIDs
      if type(confirmed) == "table" and next(confirmed) then
        local remainingDiff = {}
        for key, value in pairs(questLogDiff) do remainingDiff[key] = value end
        remainingDiff.removedQuestIDs, remainingDiff.changedQuestIDs, remainingDiff.quests = {}, {}, {}
        remainingDiff.confirmedTurnInQuestIDs = confirmed
        for id, value in pairs(questLogDiff.removedQuestIDs or {}) do
          if not confirmed[id] then remainingDiff.removedQuestIDs[id] = value end
        end
        for id, value in pairs(questLogDiff.changedQuestIDs or {}) do
          if not confirmed[id] then remainingDiff.changedQuestIDs[id] = value end
        end
        for id, value in pairs(questLogDiff.quests or {}) do
          if not confirmed[id] then remainingDiff.quests[id] = value end
        end
        for questID in pairs(confirmed) do
          local turnInDiff = {
            addedQuestIDs = {}, removedQuestIDs = { [questID] = true },
            changedQuestIDs = { [questID] = true },
            quests = { [questID] = questLogDiff.quests[questID] }, objectives = {},
          }
          local handled, needsRefresh, _, taskListUpdated =
            ToDo.RouteActionIntegration.ReconcileQuest(
            "QUEST_TURNED_IN", questID, turnInDiff)
          routeActionHandled = handled or routeActionHandled
          routeActionNeedsRefresh = needsRefresh or routeActionNeedsRefresh
          taskListProgressUpdated = taskListUpdated == true or taskListProgressUpdated
        end
        questLogDiff = remainingDiff
      end
      local handled, needsRefresh, _, taskListUpdated =
        ToDo.RouteActionIntegration.ReconcileQuest(event, name, questLogDiff)
      routeActionHandled = handled or routeActionHandled
      routeActionNeedsRefresh = needsRefresh or routeActionNeedsRefresh
      taskListProgressUpdated = taskListUpdated == true or taskListProgressUpdated
      local routeChangedDuringBuild = routeBuildLifecycle:MarkRouteChangedDuringBuild(windows.frame,
        routeSignatureBeforeEvent, ToDo.RouteEventTraceState.RouteSignature(routeSteps))
      if routeActionHandled or routeChangedDuringBuild then
        RememberRouteForBuildRecovery(true)
      end
      recordEventPhase("questReconcile", questReconcileStartedAt)
    end
    if continuingProgress or cancelledQuestBuild and cancelledQuestBuild.buildingRoute then
      local inputs = ToDo.RoutePlannerInputSnapshot
      local snapshot = inputs.Get()
      local state = type(snapshot) == "table" and snapshot.planningContext
        and snapshot.planningContext.goalState
      local reconciled = questRevision and not inputs.staleReason
        and (inputs.revision or 0) > questRevision
        and type(state) == "table" and type(state.activeQuests) == "table"
      if reconciled then
        for rawID in pairs(expectedQuestChange.addedQuestIDs or {}) do
          local id = tonumber(rawID)
          if not state.activeQuests[id] and not state.activeQuests[tostring(id)] then
            reconciled = false
            break
          end
        end
      end
      if reconciled then
        for rawID in pairs(expectedQuestChange.removedQuestIDs or {}) do
          local id = tonumber(rawID)
          if state.activeQuests[id] or state.activeQuests[tostring(id)]
            or not expectedAbandons[id] and not (state.completedQuests
              and (state.completedQuests[id] or state.completedQuests[tostring(id)])) then
            reconciled = false
            break
          end
        end
      end
      if continuingProgress and ToDo._questProgressUpdateScheduled then
        -- Deferred snapshot reconciliation will resume the live search.
      elseif continuingProgress and reconciled and windows.frame.buildingRoute then
        ToDo.RouteActionIntegration.MarkSearchLiveProgress(windows.frame, snapshot)
      else
        if continuingProgress then cancelledQuestBuild = CancelRouteBuildForQuestStateChange(event) end
        if cancelledQuestBuild and cancelledQuestBuild.buildingRoute then
          cancelledQuestBuild.routeBuildRestartAfterReconciliation = reconciled == true
          if type(cancelledQuestBuild.routeBuildResume) == "function" then
            cancelledQuestBuild.routeBuildResume()
          end
        end
      end
    end
    if event == "QUEST_TURNED_IN" and not routeActionHandled then
      RenderOpenWindows()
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
      if type(ToDo.WorldContext) == "table" and type(ToDo.WorldContext.Player) == "function" then
        positionOK, point = pcall(ToDo.WorldContext.Player)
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
        if hearthstoneDestinationChanged then
          ToDo.RouteActionIntegration.InvalidateActiveSearch(
            "The hearthstone bind location changed; route travel estimates may be outdated.",
            event)
        end
      else
        if positionOK then
          failure = "ToDo Tracker did not return valid world coordinates."
        elseif not failure then
          failure = "ToDo Tracker player lookup failed: " .. tostring(point)
        end
        RouteBuildLog(event, "Destination was not recorded: " .. tostring(failure))
        ToDo.RouteActionIntegration.InvalidateActiveSearch(
          "Could not verify the hearthstone destination: " .. tostring(failure), event)
      end
    end
    if event == "PLAYER_REGEN_ENABLED" then
      local combatWorkDeferred = false
      if windows.frame then
        local frame = windows.frame
        local hasCombatWork = frame.routeBuildPausedForCombat
          and type(frame.routeBuildResume) == "function"
          or frame.routeBuildPendingForCombat == true
        if hasCombatWork then
          combatWorkDeferred = true
          if not frame.routeBuildCombatWorkPending then
            frame.routeBuildCombatWorkPending = true
            local function resumeCombatWork()
              frame.routeBuildCombatWorkPending = nil
              if frame.routeBuildPausedForCombat
                and type(frame.routeBuildResume) == "function" then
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
                  local inputs = frame.routeBuildPendingPlannerInputs
                  frame.routeBuildPendingPlannerInputs = nil
                  if inputs then
                    local started, reason = ToDo.RouteAnalysis.BuildRoute(inputs)
                    if not started then SetStatus(tostring(reason)) end
                  else
                    BuildRoute(false, nil, trigger or "Manual build")
                  end
                end
              end
              RenderOpenWindows()
            end
            if not ToDo.Ports.After(0, resumeCombatWork, "combat-end route work") then
              resumeCombatWork()
            end
          end
        end
      end
      if not combatWorkDeferred then RenderOpenWindows() end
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
    if event == "HEARTHSTONE_BOUND" then
      eventStateChanged = hearthstoneDestinationChanged
    end
    local eventDecision = ToDo.RouteEventPolicy.Decide(
      event, eventRefreshEnabled, eventStateChanged, questLogDiff,
      routeActionHandled and not routeActionNeedsRefresh)
    local eventSourceRefreshes = eventDecision.sourceRefreshes
    local eventRefreshSources = eventDecision.sourceRefreshes
    local eventRefreshAllowed = eventDecision.needsEvaluation
    if eventRefreshAllowed then
      ToDo.RouteSourceCache.Queue(eventRefreshSources)
    end
    local eventRefreshScheduled = (not routeActionHandled or routeActionNeedsRefresh)
      and windows.frame and routeRefreshCoordinator
      and routeRefreshCoordinator:OnEvent(event,
        false, event, eventStateChanged,
        questLogDiff, eventDecision) or false

    local traceSources = eventRefreshAllowed and eventRefreshSources or {}
    if hearthstoneUsed then traceSources = {} end
    if routeActionHandled and not routeActionNeedsRefresh then traceSources = {} end
    local trace =     ToDo.RouteEventTraceState.NewRouteEventTrace(event, eventStartedAt,
      eventStateChanged,
      questLogDiff, inventoryChanges, inventoryError, spellID, traceSources)
    trace.taskListRefresh = false
    trace.taskListAction = taskListProgressUpdated and "progress updated in place" or nil
    trace.phases = eventPhaseTimings
    local routeEventTraceRelevant =
      ToDo.RouteEventDiagnostics.ShouldTraceEvent(
        event, hearthstoneUsed)

    local sourceRefreshRequested = (not routeActionHandled or routeActionNeedsRefresh)
      and (eventRefreshAllowed
        and (type(eventRefreshSources) ~= "table"
          or next(eventRefreshSources) ~= nil))
    if event == "QUEST_LOG_UPDATE" or event == "QUEST_WATCH_UPDATE"
      or event == "QUEST_ACCEPTED" or event == "QUEST_TURNED_IN"
      or event == "BAG_UPDATE_DELAYED"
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

    if windows.frame then windows.UpdateHeader() end
    if sourceRefreshRequested and not eventRefreshScheduled then RenderOpenWindows() end
    if windows.frame then
      if eventRefreshScheduled then
        SetStatus(hearthstoneUsed
          and "Hearthstone used. Checking route inputs..."
          or "Checking task sources and route inputs...")
      elseif hearthstoneUsed then
        if activeStepIndex then
          local routed, message = ToDo.Navigation.NavigateToTrackedTask()
          SetStatus(routed and "Hearthstone used. Route order unchanged."
            or ("Hearthstone used; navigation could not be updated: " .. tostring(message)))
        else
          SetStatus("Hearthstone used. Route order unchanged.")
        end
      end
    end
    if taxiCapturePending then
      FlushBatchedRender()
      trace.handlerMs = math.max(0,
        ToDo.RouteEventTraceState.NowMilliseconds() - eventStartedAt)
      ToDo.ScheduleTaxiDialogCapture(event, trace, taxiEventInfo)
    elseif routeEventTraceRelevant then
      trace.renderMs = FlushBatchedRender()
      trace.handlerMs = math.max(0,
        ToDo.RouteEventTraceState.NowMilliseconds() - eventStartedAt)
      if eventRefreshScheduled then
        ToDo.RouteEventTraceState.QueueRouteEventTrace(trace)
      else
        ToDo.RouteEventTraceState.LogRouteEventWithoutBuild(trace,
          ToDo.RouteEventTraceState.RouteSignature(routeSteps) ~= routeSignatureBeforeEvent
            and "changed" or "unchanged")
      end
    end
    finishHook(eventRefreshScheduled and "reaction scheduled"
      or "reaction complete")
  end
end

ToDo.HandleAddonEvent = function(...)
  WithBatchedRender(ToDo.HandleAddonEventNow, ...)
end

if ToDo.AttachPlannerWindows then
  ToDo.AttachPlannerWindows(windows, {
    Settings = function() return db end,
    Route = function() return routeSteps end,
    TaskList = function() return ToDo._taskListSteps or {} end,
    TaskListEdges = function() return ToDo._taskListEdges end,
    IsTaskListMode = function() return ToDo._taskListMode == true end,
    ActiveStep = function() return activeStepIndex end,
    Unmapped = function() return unmappedGroups end,
    SourceDetails = function() return sourceTaskCountDetails end,
    SourceWarnings = function() return sourceTaskCountWarnings end,
    IsSourceRefreshRunning = function() return sourceTaskCountRefreshRunning end,
  }, {
    Number = Number,
    SelectedQuestIDs = SelectedQuestIDs,
    RouteToStep = RouteToStep,
    SetStatus = SetStatus,
    InvalidateSourceTaskCounts = InvalidateSourceTaskCounts,
    BuildRoute = BuildRoute,
    LoadTaskList = ToDo.LoadTaskList,
    SetTaskListOrdering = ToDo.SetTaskListOrdering,
    StartTaskListEstimateRefresh = ToDo.StartNearestTaskListEstimateRefresh,
    StepLocation = StepLocation,
    RenderOpenWindows = RenderOpenWindows,
    StartSourceTaskCountRefresh = StartSourceTaskCountRefresh,
    HasWorldPoint = HasWorldPoint,
    CountUnmappedRows = CountUnmappedRows,
    TaskSourceIcon = TaskSourceIcon,
    DurationText = DurationText,
    ToggleRouteDisplay = ToggleRouteDisplay,
    CaptureCharacterSnapshot = CaptureCharacterSnapshot,
  })
end
