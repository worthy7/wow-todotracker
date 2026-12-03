local _, ToDo = ...

local Settings = {}
ToDo.RouteSettings = Settings
Settings.OFFLINE_QUEST_ROUTE_PROFILE = "northshire-human-quest-level-travel-v1"

local sourceDefaults = {
  quests = true,
  availableQuests = true,
  availableQuestNPC = true,
  availableQuestMobDrops = true,
  availableQuestOther = true,
  bookQuests = true,
  turnIns = true,
  pvpQuests = true,
  classSkills = false,
}
local alwaysEnabledGoalFilters = {
  quests = true,
  availableQuestNPC = true,
  availableQuestMobDrops = true,
  availableQuestOther = true,
  bookQuests = true,
  turnIns = true,
  pvpQuests = true,
}
local taskListAvailableFilterModes = {
  { id = "npc", label = "NPC", legacy = "availableQuestNPC" },
  { id = "mobDrops", label = "Mob drops", legacy = "availableQuestMobDrops" },
  { id = "pvp", label = "PvP", legacy = "pvpQuests" },
  { id = "bookQuests", label = "Bookgiver", legacy = "bookQuests" },
  { id = "dungeons", label = "Dungeons", legacy = "includeDungeons" },
  { id = "other", label = "Other", legacy = "availableQuestOther" },
}
local routeDisplayDefaults = {
  blizzardWaypoint = true,
  mapWiseRoute = false,
  tomTomArrow = false,
}
local QUEST_OBJECTIVE_SOURCE_MODES = {
  { id = "auctionHouse", label = "AH" },
  { id = "farming", label = "Mob" },
  { id = "crafting", label = "Craft" },
  { id = "vendor", label = "Vendor" },
}
local SEARCH_ALGORITHM_MODES = {
  { id = "depthFirst", label = "Greedy + B&B" },
  { id = "aStar", label = "A* + B&B" },
  { id = "dijkstra", label = "Dijkstra + B&B" },
}
local SEARCH_ORDER_MODES = {
  { id = "nearest", label = "Nearest first" },
  { id = "input", label = "Input order" },
}
local DEFAULT_QUEST_PICKUP_WINDOW_LEVELS = 2
local MAX_QUEST_PICKUP_WINDOW_LEVELS = 10
local QUEST_PICKUP_WINDOW_MODES = {}
for level = 1, MAX_QUEST_PICKUP_WINDOW_LEVELS do
  QUEST_PICKUP_WINDOW_MODES[#QUEST_PICKUP_WINDOW_MODES + 1] = {
    id = level,
    label = tostring(level),
  }
end
local SEARCH_EFFORT_MODES = {
  { minutes = 0, label = "Unlimited" },
}
local TASK_LIST_ORDERING_MODES = {
  {
    id = "nearest",
    label = "Fastest objective completion",
    description = "Orders by estimated travel plus work for the fastest available way to complete "
      .. "the next objective, including partial bank stock and source-specific drop rates. "
      .. "With Include activity off, source ranking is travel only.",
  },
  {
    id = "travel",
    label = "Nearest",
    description = "Orders by the shortest estimated travel time to the next task location, "
      .. "ignoring objective work and activity time.",
  },
  {
    id = "level",
    label = "By level",
    description = "Orders tasks by level, lowest first, then by current travel time. Tasks without a known level appear last.",
  },
  {
    id = "path",
    label = "Current route plan",
    description = "Orders by the latest route plan generated from the Route tab. Selecting this sort "
      .. "never starts a search or reloads tasks; build or rebuild the plan separately.",
  },
  {
    id = "time",
    label = "Time to complete",
    description = "Orders by estimated time remaining to finish each quest, including travel and estimated "
      .. "work through objectives and hand-in. Completed parts are excluded; estimates update as you move.",
  },
  {
    id = "chain",
    label = "Time to complete quest chain",
    description = "Orders by estimated time from each quest through the final linked quest, including travel "
      .. "from each hand-in to the next pickup. Per-quest completion routes are reused when available.",
  },
}
local BAKED_ORDER_HEADER = "TDT-ORDER-V1"
local BAKED_ORDER_MAX_PROFILES = 20
local BAKED_ORDER_MAX_KEYS = 10000
local BAKED_ORDER_ID_PATTERN = "^[a-z0-9][a-z0-9-]*$"
local TASK_LIST_GROUP_MODES = {
  { id = "zone", label = "Zone" },
  { id = "requiredLevel", label = "Level" },
  { id = "status", label = "Status" },
}
local DEFAULT_TASK_LIST_GROUP_ORDER = { "zone", "requiredLevel", "status" }
local READY_QUEST_DELAY_PENALTY_MODES = {
  { id = 0, label = "Off" },
  { id = 0.1, label = "10%" },
  { id = 0.25, label = "25%" },
}
local IMPROVEMENT_MODES = {
  { seconds = 0, label = "Exact" },
  { seconds = 60, label = "Ignore under 1 minute" },
}
local MOB_DIFFICULTY_MODES = {
  { id = "normal", label = "Normal", doublingInterval = 1, minimumMultiplier = 0.25 },
  { id = "flat", label = "Flat", doublingInterval = 1000000, minimumMultiplier = 1 },
  { id = "hard", label = "Hard", doublingInterval = 0.5, minimumMultiplier = 0.25 },
}

ToDo.RouteObjective = ToDo.RouteObjective or {}
ToDo.RouteObjective.TRAVEL_TIME = "travelTime"
ToDo.RouteObjective.XP_PER_TRAVEL_TIME = "xpPerTravelTime"
ToDo.RouteObjective.Normalize = function()
  return ToDo.RouteObjective.TRAVEL_TIME
end

function Settings.NormalizeQuestObjectiveSources(value)
  local selected = {}
  if type(value) == "table" then
    for _, mode in ipairs(QUEST_OBJECTIVE_SOURCE_MODES) do
      local enabled = value[mode.id] == true
      if not enabled then
        for _, source in ipairs(value) do
          if source == mode.id then
            enabled = true
            break
          end
        end
      end
      selected[mode.id] = enabled
    end
    return selected
  end

  local legacySelections = {
    all = { auctionHouse = true, farming = true, crafting = true, vendor = true },
    auction_house = { auctionHouse = true, vendor = true },
    farming = { farming = true, vendor = true },
    crafting = { crafting = true, vendor = true },
    none = { farming = true, vendor = true },
  }
  local legacy = legacySelections[value] or legacySelections.all
  for _, mode in ipairs(QUEST_OBJECTIVE_SOURCE_MODES) do
    selected[mode.id] = legacy[mode.id] == true
  end
  return selected
end

function Settings.QuestObjectiveSourceCategories(value)
  local selected = Settings.NormalizeQuestObjectiveSources(value)
  local categories = {}
  for _, mode in ipairs(QUEST_OBJECTIVE_SOURCE_MODES) do
    if selected[mode.id] then categories[#categories + 1] = mode.id end
  end
  return categories
end

local function itemSourceCategory(point)
  local category = type(point) == "table" and point.itemSourceCategory
  if category == "questData" then return "farming" end
  return category
end

local function expectedFarmingKills(task, point)
  task = type(task) == "table" and task or {}
  point = type(point) == "table" and point or {}
  local required = tonumber(task.inventoryRequired or task.objectiveRequired) or 1
  local current = tonumber(task.inventoryCurrent or task.objectiveCurrent) or 0
  local deficit = math.max(0, required - current)
  if deficit == 0 then return 0 end

  local rate = tonumber(point.dropRatePercent)
  local npcID = tonumber(point.dropNPCID or point.targetID)
  if not rate and npcID then
    for _, target in ipairs(type(task.mobXPTargets) == "table"
        and task.mobXPTargets or {}) do
      if type(target) == "table" and tonumber(target.npcID) == npcID then
        rate = tonumber(target.dropRatePercent)
        break
      end
    end
  end
  if not rate or rate <= 0 or rate > 100 then return nil end
  return deficit * 100 / rate
end

local function selectItemSourceCandidates(
    candidates, selected, allowAuctionFallback, task, maxFarmingExpectedKills)
  local selectedPoints, selectedNonAuction, auctionPoints = {}, 0, {}
  for _, point in ipairs(type(candidates) == "table" and candidates or {}) do
    local category = itemSourceCategory(point)
    if category == "auctionHouse" then
      auctionPoints[#auctionPoints + 1] = point
      if selected.auctionHouse then selectedPoints[#selectedPoints + 1] = point end
    elseif not category or selected[category] then
      selectedPoints[#selectedPoints + 1] = point
      selectedNonAuction = selectedNonAuction + 1
    end
  end
  if allowAuctionFallback and selectedNonAuction == 0
    and not selected.auctionHouse then
    for _, point in ipairs(auctionPoints) do
      selectedPoints[#selectedPoints + 1] = point
    end
  end
  if type(maxFarmingExpectedKills) == "number"
    and maxFarmingExpectedKills > 0 then
    local hasAlternative = false
    for _, point in ipairs(selectedPoints) do
      local category = itemSourceCategory(point)
      if category == "auctionHouse" or category == "vendor" then
        hasAlternative = true
        break
      end
    end
    if hasAlternative then
      local affordablePoints = {}
      for _, point in ipairs(selectedPoints) do
        local expectedKills = itemSourceCategory(point) == "farming"
          and expectedFarmingKills(task, point) or nil
        if expectedKills == nil
          or expectedKills < maxFarmingExpectedKills then
          affordablePoints[#affordablePoints + 1] = point
        end
      end
      selectedPoints = affordablePoints
    end
  end
  return selectedPoints
end

function Settings.ApplyQuestObjectiveSourceSelection(stops, value, options)
  if type(stops) ~= "table" then
    return nil, "Quest objective tasks are unavailable."
  end
  options = type(options) == "table" and options or {}
  local maxFarmingExpectedKills =
    tonumber(options.maxFarmingExpectedKills)
  if maxFarmingExpectedKills and (maxFarmingExpectedKills <= 0
      or maxFarmingExpectedKills ~= math.floor(maxFarmingExpectedKills)) then
    return nil, "The farming kill limit must be a positive whole number."
  end
  local selected = Settings.NormalizeQuestObjectiveSources(value)
  local craftObjectives, retained = {}, {}
  for _, stop in ipairs(stops) do
    if type(stop) == "table" then
      if stop.kind == "craft" or stop.kind == "craftReagent" then
        if selected.crafting then
          retained[#retained + 1] = stop
          if type(stop.craftObjectiveKey) == "string" then
            craftObjectives[stop.craftObjectiveKey] = true
          end
        end
      else
        retained[#retained + 1] = stop
      end
    end
  end

  for _, stop in ipairs(retained) do
    local candidates
    local allowAuctionFallback = true
    stop.hasSelectedCraftSource = nil
    if stop.kind == "objective" and tonumber(stop.itemSourceItemID) then
      candidates = type(stop.itemSourceDisplayCandidates) == "table"
        and stop.itemSourceDisplayCandidates or stop.routeCandidates or {}
      stop.itemSourceDisplayCandidates = candidates
      allowAuctionFallback = not craftObjectives[stop.routeKey]
      stop.hasSelectedCraftSource = craftObjectives[stop.routeKey] == true or nil
    elseif stop.kind == "craftReagent" then
      candidates = type(stop.itemSourceDisplayCandidates) == "table"
        and stop.itemSourceDisplayCandidates or stop.routeCandidates or {}
      stop.itemSourceDisplayCandidates = candidates
    end
    if candidates then
      local selectedCandidates = selectItemSourceCandidates(
        candidates, selected, allowAuctionFallback, stop,
        maxFarmingExpectedKills)
      stop.routeCandidates = selectedCandidates
      stop.points = selectedCandidates
      if #selectedCandidates == 0 then
        stop.noLocation = true
        stop.requiresHeldItem = true
      else
        stop.noLocation = nil
        stop.requiresHeldItem = nil
      end
    end
  end
  return retained
end

Settings.SourceDefaults = sourceDefaults
Settings.AlwaysEnabledGoalFilters = alwaysEnabledGoalFilters
Settings.TaskListAvailableFilterModes = taskListAvailableFilterModes
Settings.QuestObjectiveSourceModes = QUEST_OBJECTIVE_SOURCE_MODES
Settings.SearchAlgorithmModes = SEARCH_ALGORITHM_MODES
Settings.SearchOrderModes = SEARCH_ORDER_MODES
Settings.QuestPickupWindowModes = QUEST_PICKUP_WINDOW_MODES
Settings.SearchEffortModes = SEARCH_EFFORT_MODES
Settings.TaskListOrderingModes = TASK_LIST_ORDERING_MODES
Settings.TaskListGroupModes = TASK_LIST_GROUP_MODES
Settings.ReadyQuestDelayPenaltyModes = READY_QUEST_DELAY_PENALTY_MODES
Settings.ImprovementModes = IMPROVEMENT_MODES
Settings.MobDifficultyModes = MOB_DIFFICULTY_MODES

local BEST_PLANNER_OPTIONS = {
  searchAlgorithm = "depthFirst",
  searchOrder = "nearest",
  seedWithGreedy = false,
  readyQuestDelayPenaltyWeight = 0,
  minimumImprovementSeconds = 0,
  mobDifficulty = "normal",
}

function Settings.GetBestPlannerOptions()
  local options = {}
  for key, value in pairs(BEST_PLANNER_OPTIONS) do
    options[key] = value
  end
  return options
end

function Settings.ApplyBestPlannerSettings(db)
  if type(db) ~= "table" then return nil end
  for key, value in pairs(BEST_PLANNER_OPTIONS) do
    db[key] = value
  end
  return db
end

function Settings.NormalizeSearchAlgorithm(value)
  for _, option in ipairs(SEARCH_ALGORITHM_MODES) do
    if option.id == value then return value end
  end
  return SEARCH_ALGORITHM_MODES[1].id
end

function Settings.NormalizeSearchOrder(value)
  for _, option in ipairs(SEARCH_ORDER_MODES) do
    if option.id == value then return value end
  end
  return SEARCH_ORDER_MODES[1].id
end

function Settings.NormalizeQuestPickupLevelGates(value)
  return value ~= false
end

function Settings.NormalizeQuestPickupWindowLevels(value)
  value = tonumber(value)
  if type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
    and value == math.floor(value)
    and value >= 1 and value <= MAX_QUEST_PICKUP_WINDOW_LEVELS then
    return value
  end
  return DEFAULT_QUEST_PICKUP_WINDOW_LEVELS
end

function Settings.NormalizeTaskListOrdering(value)
  for _, option in ipairs(TASK_LIST_ORDERING_MODES) do
    if option.id == value then return value end
  end
  if Settings.TaskOrderProfileID(value) then return value end
  return TASK_LIST_ORDERING_MODES[1].id
end

local function validTaskOrderProfile(profile)
  if type(profile) ~= "table"
    or type(profile.id) ~= "string"
    or #profile.id > 48
    or not profile.id:match(BAKED_ORDER_ID_PATTERN)
    or type(profile.name) ~= "string"
    or profile.name:match("^%s*$")
    or #profile.name > 80
    or profile.name:find("[%z\1-\31\127]")
    or type(profile.routeKeys) ~= "table"
    or #profile.routeKeys < 1
    or #profile.routeKeys > BAKED_ORDER_MAX_KEYS then
    return nil, "The baked order profile has invalid metadata or task IDs."
  end
  local seen = {}
  for index, key in ipairs(profile.routeKeys) do
    if type(key) ~= "string" or key == ""
      or #key > 512 or key:find("[%z\1-\31\127]") or seen[key] then
      return nil, "The baked order profile has an invalid or duplicate task ID at row "
        .. tostring(index) .. "."
    end
    seen[key] = true
  end
  return {
    version = 1,
    id = profile.id,
    name = profile.name,
    routeKeys = profile.routeKeys,
  }
end

local function taskOrderChecksum(routeKeys)
  local a, b = 1, 0
  local data = table.concat(routeKeys, "\n")
  for index = 1, #data do
    a = (a + data:byte(index)) % 65521
    b = (b + a) % 65521
  end
  return b * 65536 + a
end

function Settings.ParseTaskOrderProfile(text)
  if type(text) ~= "string" or text == "" or #text > 600000 then
    return nil, "Paste a baked order profile under 600 KB."
  end
  local lines = {}
  for line in (text .. "\n"):gmatch("(.-)\r?\n") do
    lines[#lines + 1] = line
  end
  if lines[1] ~= BAKED_ORDER_HEADER then
    return nil, "The profile must start with " .. BAKED_ORDER_HEADER .. "."
  end
  local profile = {
    version = 1,
    id = lines[2],
    name = lines[3],
    routeKeys = {},
  }
  local expectedCount = type(lines[4]) == "string"
    and tonumber(lines[4]:match("^count=(%d+)$"))
  local expectedChecksum = type(lines[5]) == "string"
    and tonumber(lines[5]:match("^checksum=(%d+)$"))
  if not expectedCount or expectedCount < 1
    or expectedCount > BAKED_ORDER_MAX_KEYS
    or expectedCount ~= math.floor(expectedCount)
    or not expectedChecksum then
    return nil, "The baked order profile is missing valid count/checksum metadata."
  end
  for index = 6, #lines do
    if lines[index] ~= "" then
      profile.routeKeys[#profile.routeKeys + 1] = lines[index]
    end
  end
  local valid, validationError = validTaskOrderProfile(profile)
  if not valid then return nil, validationError end
  if #valid.routeKeys ~= expectedCount then
    return nil, "The baked order profile row count does not match its header."
  end
  if taskOrderChecksum(valid.routeKeys) ~= expectedChecksum then
    return nil, "The baked order profile checksum does not match its task IDs."
  end
  return valid
end

function Settings.EncodeTaskOrderProfile(profile)
  local valid, reason = validTaskOrderProfile(profile)
  if not valid then return nil, reason end
  local lines = {
    BAKED_ORDER_HEADER,
    valid.id,
    valid.name,
    "count=" .. tostring(#valid.routeKeys),
    "checksum=" .. tostring(taskOrderChecksum(valid.routeKeys)),
  }
  for _, key in ipairs(valid.routeKeys) do
    lines[#lines + 1] = key
  end
  return table.concat(lines, "\n")
end

function Settings.ImportTaskOrderProfile(profiles, text)
  local profile, reason = Settings.ParseTaskOrderProfile(text)
  if not profile then return nil, reason end
  local updated, count = {}, 0
  for id, stored in pairs(type(profiles) == "table" and profiles or {}) do
    if id ~= profile.id then
      local valid, validationError = validTaskOrderProfile(stored)
      if not valid or id ~= valid.id then
        return nil, "Saved baked order profile is invalid: "
          .. tostring(validationError or "profile ID mismatch.")
      end
      updated[id] = valid
      count = count + 1
    end
  end
  if count >= BAKED_ORDER_MAX_PROFILES then
    return nil, "At most " .. tostring(BAKED_ORDER_MAX_PROFILES)
      .. " baked order profiles can be stored."
  end
  updated[profile.id] = profile
  return updated, profile, type(profiles) == "table"
    and type(profiles[profile.id]) == "table"
end

function Settings.TaskOrderProfileID(ordering)
  if type(ordering) ~= "string" then return nil end
  local id = ordering:match("^baked:([a-z0-9][a-z0-9-]*)$")
  return id and #id <= 48 and id or nil
end

function Settings.TaskOrderOrderingID(profileID)
  if type(profileID) ~= "string" or #profileID > 48
    or not profileID:match(BAKED_ORDER_ID_PATTERN) then
    return nil, "A valid baked order profile ID is required."
  end
  return "baked:" .. profileID
end

function Settings.GetTaskOrderProfile(profiles, ordering)
  local profileID = Settings.TaskOrderProfileID(ordering)
  local profile = profileID and type(profiles) == "table"
    and profiles[profileID]
  if type(profile) ~= "table" then return nil end
  local valid = validTaskOrderProfile(profile)
  return valid and valid.id == profileID and valid or nil
end

function Settings.GetTaskListOrderingModes(profiles)
  local modes = {}
  for _, mode in ipairs(TASK_LIST_ORDERING_MODES) do
    modes[#modes + 1] = mode
  end
  local profilesByID = {}
  for id, profile in pairs(type(profiles) == "table" and profiles or {}) do
    local valid = validTaskOrderProfile(profile)
    if valid and id == valid.id then profilesByID[#profilesByID + 1] = valid end
  end
  table.sort(profilesByID, function(first, second)
    return first.name == second.name and first.id < second.id
      or first.name < second.name
  end)
  for _, profile in ipairs(profilesByID) do
    modes[#modes + 1] = {
      id = "baked:" .. profile.id,
      label = "Baked: " .. profile.name,
      description = "Orders only the live tasks whose task IDs occur in this baked profile. "
        .. "Tasks missing from the profile are hidden; live progress and task data remain authoritative.",
    }
  end
  return modes
end

function Settings.IsTravelTaskListOrdering(value)
  return value == "nearest" or value == "travel"
end

function Settings.IsTaskListSnapshotOrdering(value)
  for _, option in ipairs(TASK_LIST_ORDERING_MODES) do
    if option.id == value then return value ~= "path" end
  end
  return Settings.TaskOrderProfileID(value) ~= nil
end

function Settings.GetTaskListOrderingLabel(value)
  for _, mode in ipairs(TASK_LIST_ORDERING_MODES) do
    if mode.id == value then return mode.label end
  end
  local profileID = Settings.TaskOrderProfileID(value)
  local profile = profileID and type(FlowUpPlannerDB) == "table"
    and Settings.GetTaskOrderProfile(
      FlowUpPlannerDB.taskOrderProfiles, value)
  if profile then return "Baked: " .. profile.name end
  if profileID then return "Baked order" end
  return "Source order"
end

Settings.OFFLINE_HUMAN_STARTER_PROFILE = "human-starter-1-5-v1"

function Settings.IsOfflineQuestRouteProfile(profileID)
  return profileID == Settings.OFFLINE_QUEST_ROUTE_PROFILE
    or profileID == Settings.OFFLINE_HUMAN_STARTER_PROFILE
end

function Settings.IsGenericHumanStarterProfile(profileID)
  return profileID == Settings.OFFLINE_HUMAN_STARTER_PROFILE
end

function Settings.NormalizeTaskListGroupOrder(value)
  local order, seen = {}, {}
  if type(value) == "table" then
    for _, id in ipairs(value) do
      for _, mode in ipairs(TASK_LIST_GROUP_MODES) do
        if id == mode.id and not seen[id] then
          order[#order + 1] = id
          seen[id] = true
          break
        end
      end
    end
  end
  for _, id in ipairs(DEFAULT_TASK_LIST_GROUP_ORDER) do
    if not seen[id] then
      order[#order + 1] = id
      seen[id] = true
    end
  end
  return order
end

function Settings.NormalizeTaskListGroupBy(value)
  local groupBy = type(value) == "table" and value or {}
  local normalized = {}
  for _, mode in ipairs(TASK_LIST_GROUP_MODES) do
    normalized[mode.id] = groupBy[mode.id] == true
  end
  return normalized
end

function Settings.NormalizeReadyQuestDelayPenaltyWeight(value)
  value = tonumber(value)
  for _, mode in ipairs(READY_QUEST_DELAY_PENALTY_MODES) do
    if value == mode.id then return mode.id end
  end
  return READY_QUEST_DELAY_PENALTY_MODES[1].id
end

function Settings.NormalizeMinimumImprovementSeconds(value)
  value = tonumber(value)
  for _, mode in ipairs(IMPROVEMENT_MODES) do
    if value == mode.seconds then return mode.seconds end
  end
  return value and value > 0 and IMPROVEMENT_MODES[2].seconds
    or IMPROVEMENT_MODES[1].seconds
end

function Settings.NormalizeMobDifficulty(value)
  for _, mode in ipairs(MOB_DIFFICULTY_MODES) do
    if mode.id == value then return value end
  end
  return MOB_DIFFICULTY_MODES[1].id
end

Settings.DEFAULT_NEARBY_TASK_RADIUS_YARDS = 200
Settings.MAX_NEARBY_TASK_RADIUS_YARDS = 1000

-- Whole yards from 1 to the maximum; nil leaves the default.
function Settings.NormalizeNearbyTaskRadiusYards(value)
  value = tonumber(value)
  if not value or value ~= value or value < 1 then return nil end
  return math.min(Settings.MAX_NEARBY_TASK_RADIUS_YARDS, math.floor(value))
end

Settings.DEFAULT_TASK_LIST_ORDERING_WORK_BUDGET_MS = 30
Settings.MIN_TASK_LIST_ORDERING_WORK_BUDGET_MS = 1
Settings.MAX_TASK_LIST_ORDERING_WORK_BUDGET_MS = 100
Settings.DEFAULT_TASK_LIST_ORDERING_TIMER_DELAY_MS = 0
Settings.MIN_TASK_LIST_ORDERING_TIMER_DELAY_MS = 0
Settings.MAX_TASK_LIST_ORDERING_TIMER_DELAY_MS = 1000

local function normalizeMilliseconds(value, default, minimum, maximum)
  value = tonumber(value)
  if not value or value ~= value or value == math.huge or value == -math.huge then
    return default
  end
  return math.max(minimum, math.min(maximum, math.floor(value + 0.5)))
end

function Settings.NormalizeTaskListOrderingWorkBudgetMS(value)
  return normalizeMilliseconds(
    value,
    Settings.DEFAULT_TASK_LIST_ORDERING_WORK_BUDGET_MS,
    Settings.MIN_TASK_LIST_ORDERING_WORK_BUDGET_MS,
    Settings.MAX_TASK_LIST_ORDERING_WORK_BUDGET_MS)
end

function Settings.NormalizeTaskListOrderingTimerDelayMS(value)
  return normalizeMilliseconds(
    value,
    Settings.DEFAULT_TASK_LIST_ORDERING_TIMER_DELAY_MS,
    Settings.MIN_TASK_LIST_ORDERING_TIMER_DELAY_MS,
    Settings.MAX_TASK_LIST_ORDERING_TIMER_DELAY_MS)
end

Settings.NormalizeIncrementalWorkBudgetMS =
  Settings.NormalizeTaskListOrderingWorkBudgetMS
Settings.NormalizeIncrementalWorkTimerDelayMS =
  Settings.NormalizeTaskListOrderingTimerDelayMS

Settings.DEFAULT_GOAL_SEARCH_MINUTES = 0
Settings.DEFAULT_DANGER_RADIUS_YARDS = 110
Settings.MAX_DANGER_RADIUS_YARDS = 1000

-- Whole yards; 0 turns danger levels off.
function Settings.NormalizeDangerRadiusYards(value)
  value = tonumber(value)
  if not value or value ~= value or value < 0 then
    return Settings.DEFAULT_DANGER_RADIUS_YARDS
  end
  return math.min(Settings.MAX_DANGER_RADIUS_YARDS, math.floor(value))
end

-- Kept for saved-setting compatibility; route search is always unlimited.
function Settings.NormalizeGoalSearchMinutes(value)
  return Settings.DEFAULT_GOAL_SEARCH_MINUTES
end

function Settings.EffectiveGoalFilters(planTarget, filters, includeDungeons)
  filters = type(filters) == "table" and filters or {}
  local effective = {}
  for id in pairs(sourceDefaults) do
    effective[id] = filters[id] == nil
      and sourceDefaults[id] or filters[id] == true
  end
  effective.includeDungeons = includeDungeons ~= false
  return effective
end

function Settings.IsAvailableQuestCategoriesVisible(categories, filters)
  filters = type(filters) == "table" and filters or {}
  local anyEnabled, hasClassification = false, false
  for _, option in ipairs(taskListAvailableFilterModes) do
    if filters[option.id] ~= false then anyEnabled = true end
    if type(categories) == "table" and categories[option.id] == true then
      hasClassification = true
    end
  end
  if not anyEnabled then return false end
  if type(categories) ~= "table" or not hasClassification then
    return filters.other ~= false
  end
  for _, option in ipairs(taskListAvailableFilterModes) do
    if filters[option.id] ~= false and categories[option.id] == true then
      return true
    end
  end
  return false
end

function Settings.IsAvailableQuestVisible(task, filters)
  if type(task) ~= "table" or task.kind ~= "availableQuest" then return true end
  return Settings.IsAvailableQuestCategoriesVisible(
    task.availableQuestCategories, filters)
end

local function normalizeRecipeGoalIDs(value)
  if type(value) ~= "table" then return {}, value ~= nil end
  local selected, invalid = {}, false
  for key, entry in pairs(value) do
    local recipeID
    if entry == true then
      recipeID = tonumber(key)
    elseif entry == false then
      recipeID = nil
    else
      recipeID = tonumber(entry)
    end
    if recipeID ~= nil and recipeID > 0 and recipeID == math.floor(recipeID) then
      selected[recipeID] = true
    elseif entry ~= false then
      invalid = true
    end
  end
  return selected, invalid
end

-- The caller owns this table (working settings or the addon's saved variables).
function Settings.NormalizeInPlace(db)
  local recipeGoalWarning
  db.eventLog = nil
  local legacySources = type(db.sources) == "table" and db.sources or {}
  local legacyGoalFilters = type(db.goalFilters) == "table" and db.goalFilters
    or type(db.taskFilters) == "table" and db.taskFilters or {}
  db.goalFilters = legacyGoalFilters
  for id, default in pairs(sourceDefaults) do
    if type(db.goalFilters[id]) ~= "boolean" then
      local legacy = legacyGoalFilters[id]
      if legacy == nil then legacy = legacySources[id] end
      if type(legacy) == "boolean" then
        db.goalFilters[id] = legacy
      elseif legacy == "required" or legacy == "optional" then
        db.goalFilters[id] = true
      elseif legacy == "off" then
        db.goalFilters[id] = false
      else
        db.goalFilters[id] = default
      end
    end
  end
  local availableFilters = type(db.taskListAvailableFilters) == "table"
    and db.taskListAvailableFilters or {}
  for _, option in ipairs(taskListAvailableFilterModes) do
    if type(availableFilters[option.id]) ~= "boolean" then
      local legacyValue
      if option.legacy == "includeDungeons" then
        legacyValue = db.includeDungeons
      else
        legacyValue = db.goalFilters[option.legacy]
      end
      if type(legacyValue) == "boolean" then
        availableFilters[option.id] = legacyValue
      else
        availableFilters[option.id] = true
      end
    end
  end
  db.taskListAvailableFilters = availableFilters
  for id in pairs(alwaysEnabledGoalFilters) do
    db.goalFilters[id] = true
  end
  db.includeDungeons = true
  db.goalFilters.flightPathsUndiscovered = nil
  db.goalFilters.flightPaths = nil
  db.goalFilters.flightPathsUnconfirmed = nil
  for _, id in ipairs({
      "skillUpgrades", "firstAidSkill", "firstAidRecipes",
      "cookingSkill", "cookingRecipes", "fishingSkill", "fishingRecipes",
      "profession1Skill", "profession1Recipes", "profession2Skill",
      "profession2Recipes",
    }) do
    db.goalFilters[id] = nil
  end
  db.includeFutureSkillTargets = nil
  db.trainerChecks = nil
  db.sources = nil
  db.taskFilters = nil
  db.routeDisplays = type(db.routeDisplays) == "table" and db.routeDisplays or {}
  db.routeDisplays.minimapRoute = nil
  db.availableQuestBlacklist = type(db.availableQuestBlacklist) == "table"
    and db.availableQuestBlacklist or {}
  db.classSkillBlacklist = type(db.classSkillBlacklist) == "table"
    and db.classSkillBlacklist or {}
  db.exclusiveQuestChoices = type(db.exclusiveQuestChoices) == "table"
    and db.exclusiveQuestChoices or {}
  local legacyGoalPlan = type(db.goalPlan) == "table" and db.goalPlan or {}
  local savedConstraints = type(db.constraints) == "table" and db.constraints
    or type(legacyGoalPlan.constraints) == "table" and legacyGoalPlan.constraints or {}
  db.constraints = ToDo.RouteConstraints.Normalize({
    planningHorizonLevels = savedConstraints.planningHorizonLevels
      or legacyGoalPlan.planningHorizonLevels,
    minimumQuestXPPercent = savedConstraints.minimumQuestXPPercent,
    applyQuestFiltersToQuestLog = savedConstraints.applyQuestFiltersToQuestLog,
  })
  if db.recipeGoalMode ~= "all" and db.recipeGoalMode ~= "selected" then
    if db.recipeGoalMode ~= nil then
      recipeGoalWarning = "Invalid recipe goal mode was reset to all recipes."
    end
    db.recipeGoalMode = "all"
  end
  local selectedRecipeIDs, invalidRecipeIDs =
    normalizeRecipeGoalIDs(db.selectedRecipeIDs)
  db.selectedRecipeIDs = selectedRecipeIDs
  if invalidRecipeIDs then
    recipeGoalWarning = (recipeGoalWarning and (recipeGoalWarning .. " ") or "")
      .. "Invalid selected recipe IDs were ignored."
  end
  if type(db.allowEarlyRecipeAcquisition) ~= "boolean" then
    db.allowEarlyRecipeAcquisition = false
  end
  local planTarget, planTargetWarning
  if db.planTarget ~= nil then
    planTarget, planTargetWarning = ToDo.PlanTarget.Normalize(db.planTarget)
  else
    local legacyGoals = type(legacyGoalPlan.goals) == "table"
      and legacyGoalPlan.goals or {}
    if #legacyGoals == 1 and type(legacyGoals[1]) == "table"
      and legacyGoals[1].type == ToDo.GoalModel.TYPE_LEVEL then
      planTarget, planTargetWarning = ToDo.PlanTarget.Normalize({
        mode = ToDo.PlanTarget.REACH_LEVEL,
        level = legacyGoals[1].target,
      })
    else
      planTarget = ToDo.PlanTarget.Normalize(nil)
      if #legacyGoals > 0 then
        planTargetWarning =
          "Legacy custom goals were replaced with the all-tasks plan target."
      end
    end
  end
  db.planTarget = planTarget
  db.goalPlan = nil
  db.experimentalWalkRefinement = nil
  db.autoRebuildOnEvents = nil
  db.autoTarget = nil
  db.autoTargetNearby = nil
  if type(db.openOnLogin) ~= "boolean" then db.openOnLogin = true end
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
  db.questObjectiveClusterRadius = ToDo.QuestObjectiveRules.NormalizeClusterRadius(
    db.questObjectiveClusterRadius)
  if type(db.includeDungeons) ~= "boolean" then db.includeDungeons = true end
  local legacyItemSources = db.questObjectiveSources
  if type(legacyItemSources) ~= "table" then
    legacyItemSources = db.questObjectiveFallback
  end
  db.routeQuestItemSources = Settings.NormalizeQuestObjectiveSources(
    db.routeQuestItemSources or legacyItemSources)
  db.taskListItemSourceFilters = Settings.NormalizeQuestObjectiveSources(
    db.taskListItemSourceFilters or legacyItemSources)
  db.questObjectiveSources = nil
  db.questObjectiveFallback = nil
  db.taskGrouping = nil
  db.autoOptimize = true
  db.searchAlgorithm = Settings.NormalizeSearchAlgorithm(db.searchAlgorithm)
  db.searchOrder = Settings.NormalizeSearchOrder(db.searchOrder)
  db.questPickupLevelGates =
    Settings.NormalizeQuestPickupLevelGates(db.questPickupLevelGates)
  db.questPickupWindowLevels =
    Settings.NormalizeQuestPickupWindowLevels(db.questPickupWindowLevels)
  db.taskListOrdering = Settings.NormalizeTaskListOrdering(db.taskListOrdering)
  db.taskListGroupOrder = Settings.NormalizeTaskListGroupOrder(db.taskListGroupOrder)
  db.taskListGroupBy = Settings.NormalizeTaskListGroupBy(db.taskListGroupBy)
  if type(db.nearestHideCompleted) ~= "boolean" then db.nearestHideCompleted = true end
  if type(db.nearestHideFuture) ~= "boolean" then db.nearestHideFuture = true end
  if type(db.nearestHideOtherOptions) ~= "boolean" then
    db.nearestHideOtherOptions = true
  end
  if type(db.taskListThisZoneOnly) ~= "boolean" then
    db.taskListThisZoneOnly = false
  end
  if type(db.taskListOnlyReadyZones) ~= "boolean" then
    db.taskListOnlyReadyZones = false
  end
  if type(db.taskListEstimateActivityTime) ~= "boolean" then
    db.taskListEstimateActivityTime = true
  end
  if type(db.taskListRecalculateTravelAfterMovement) ~= "boolean" then
    db.taskListRecalculateTravelAfterMovement =
      type(db.taskListResortAfterMovement) == "boolean"
        and db.taskListResortAfterMovement or false
  end
  db.taskListResortAfterMovement = nil
  db.taskListOrderingWorkBudgetMS =
    Settings.NormalizeTaskListOrderingWorkBudgetMS(db.taskListOrderingWorkBudgetMS)
  db.taskListOrderingTimerDelayMS =
    Settings.NormalizeTaskListOrderingTimerDelayMS(db.taskListOrderingTimerDelayMS)
  if type(db.seedWithGreedy) ~= "boolean" then db.seedWithGreedy = false end
  db.readyQuestDelayPenaltyWeight =
    Settings.NormalizeReadyQuestDelayPenaltyWeight(db.readyQuestDelayPenaltyWeight)
  db.minimumImprovementSeconds =
    Settings.NormalizeMinimumImprovementSeconds(db.minimumImprovementSeconds)
  db.nearTermFocusHours = nil
  db.mobDifficulty = Settings.NormalizeMobDifficulty(db.mobDifficulty)
  db.nearbyTaskRadiusYards = Settings.NormalizeNearbyTaskRadiusYards(
    db.nearbyTaskRadiusYards or db.areaSweepYards)
  db.areaSweepYards = nil
  db.goalSearchMinutes = Settings.NormalizeGoalSearchMinutes(db.goalSearchMinutes)
  db.dangerRadiusYards = Settings.NormalizeDangerRadiusYards(db.dangerRadiusYards)
  db.routeBuildLog = type(db.routeBuildLog) == "table" and db.routeBuildLog or {}
  if recipeGoalWarning then
    planTargetWarning = (planTargetWarning and (planTargetWarning .. " ") or "")
      .. recipeGoalWarning
  end
  return db, planTargetWarning
end
