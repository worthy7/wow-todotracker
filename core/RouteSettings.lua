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

local function selectItemSourceCandidates(candidates, selected, allowAuctionFallback)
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
  return selectedPoints
end

function Settings.ApplyQuestObjectiveSourceSelection(stops, value)
  if type(stops) ~= "table" then
    return nil, "Quest objective tasks are unavailable."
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
        candidates, selected, allowAuctionFallback)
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
  return TASK_LIST_ORDERING_MODES[1].id
end

function Settings.IsTravelTaskListOrdering(value)
  return value == "nearest" or value == "travel"
end

function Settings.GetTaskListOrderingLabel(value)
  for _, mode in ipairs(TASK_LIST_ORDERING_MODES) do
    if mode.id == value then return mode.label end
  end
  return "Source order"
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

-- The caller owns this table (working settings or the addon's saved variables).
function Settings.NormalizeInPlace(db)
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
  if type(db.openOnLogin) ~= "boolean" then db.openOnLogin = true end
  if type(db.autoRebuildOnEvents) ~= "boolean" then db.autoRebuildOnEvents = true end
  if type(db.autoTarget) ~= "boolean" then db.autoTarget = false end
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
  if type(db.taskListEstimateActivityTime) ~= "boolean" then
    db.taskListEstimateActivityTime = true
  end
  if type(db.taskListResortAfterMovement) ~= "boolean" then
    db.taskListResortAfterMovement = false
  end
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
  return db, planTargetWarning
end
