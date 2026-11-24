local _, ToDo = ...

local Settings = {}
ToDo.RouteSettings = Settings

local sourceDefaults = {
  quests = true,
  availableQuests = true,
  availableQuestNPC = true,
  availableQuestMobDrops = true,
  availableQuestOther = true,
  bookQuests = true,
  turnIns = true,
  pvpQuests = true,
  flightPathsUndiscovered = false,
  classSkills = false,
}
local routeDisplayDefaults = {
  blizzardWaypoint = true,
  mapWiseRoute = false,
  tomTomArrow = false,
}
local QUEST_OBJECTIVE_FALLBACKS = {
  { id = "all", label = "All sources (nearest)", categories = { "auctionHouse", "farming", "crafting" } },
  { id = "auction_house", label = "Auction House only", categories = { "auctionHouse" } },
  { id = "farming", label = "Mob/object drops only", categories = { "farming" } },
  { id = "crafting", label = "Crafting only", categories = { "crafting" } },
  { id = "none", label = "Questie sources only", categories = {} },
}
local TASK_GROUPING_MODES = {
  { id = "replace", label = "Clustered" },
  { id = "off", label = "Off" },
}

ToDo.RouteObjective = ToDo.RouteObjective or {}
ToDo.RouteObjective.TRAVEL_TIME = "travelTime"
ToDo.RouteObjective.XP_PER_TRAVEL_TIME = "xpPerTravelTime"
ToDo.RouteObjective.Normalize = function()
  return ToDo.RouteObjective.TRAVEL_TIME
end

function Settings.NormalizeQuestObjectiveFallback(value)
  for _, option in ipairs(QUEST_OBJECTIVE_FALLBACKS) do
    if option.id == value then return value end
  end
  return "all"
end

Settings.SourceDefaults = sourceDefaults
Settings.QuestObjectiveFallbacks = QUEST_OBJECTIVE_FALLBACKS
Settings.TaskGroupingModes = TASK_GROUPING_MODES

function Settings.NormalizeTaskGrouping(value)
  for _, option in ipairs(TASK_GROUPING_MODES) do
    if option.id == value then return value end
  end
  return TASK_GROUPING_MODES[1].id
end

Settings.MAX_AREA_SWEEP_YARDS = 1000

-- Whole yards from 1 to the maximum; nil leaves the planner's default.
function Settings.NormalizeAreaSweepYards(value)
  value = tonumber(value)
  if not value or value ~= value or value < 1 then return nil end
  return math.min(Settings.MAX_AREA_SWEEP_YARDS, math.floor(value))
end

Settings.DEFAULT_GOAL_SEARCH_MINUTES = 10
Settings.MAX_GOAL_SEARCH_MINUTES = 999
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

-- In-game goal-search time budget in whole minutes; 0 means no time limit.
function Settings.NormalizeGoalSearchMinutes(value)
  value = tonumber(value)
  if not value or value ~= value or value < 0 then
    return Settings.DEFAULT_GOAL_SEARCH_MINUTES
  end
  return math.min(Settings.MAX_GOAL_SEARCH_MINUTES, math.floor(value))
end

function Settings.EffectiveGoalFilters(planTarget, filters, includeDungeons)
  filters = type(filters) == "table" and filters or {}
  local target = ToDo.PlanTarget.Normalize(planTarget)
  local includeAllSources = target.mode == ToDo.PlanTarget.REACH_LEVEL
  local effective = {}
  for id in pairs(sourceDefaults) do
    effective[id] = includeAllSources or filters[id] == nil
      and sourceDefaults[id] or filters[id] == true
  end
  effective.includeDungeons = includeAllSources or includeDungeons ~= false
  return effective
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
  local legacyFlightMode = legacyGoalFilters.flightPaths
  if legacyFlightMode == nil then legacyFlightMode = legacySources.flightPaths end
  local legacyFlightEnabled = legacyGoalFilters.flightPathsUndiscovered
  if type(legacyFlightEnabled) ~= "boolean" then
    legacyFlightEnabled = legacySources.flightPathsUndiscovered == true
  end
  if legacyFlightMode == "off" then
    db.goalFilters.flightPathsUndiscovered = false
  elseif legacyFlightMode == "required" or legacyFlightMode == "optional" then
    db.goalFilters.flightPathsUndiscovered = legacyFlightEnabled
  end
  db.goalFilters.flightPaths = nil
  db.goalFilters.flightPathsUnconfirmed = nil
  for _, id in ipairs({
      "skillUpgrades", "firstAidSkill", "firstAidRecipes",
      "cookingSkill", "cookingRecipes", "fishingSkill", "fishingRecipes",
      "profession1Skill", "profession1Recipes", "profession2Skill",
      "profession2Recipes",
      "books", "bookPickups", "bookTurnIns",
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
  db.questObjectiveFallback = Settings.NormalizeQuestObjectiveFallback(db.questObjectiveFallback)
  db.taskGrouping = Settings.NormalizeTaskGrouping(db.taskGrouping)
  if type(db.autoOptimize) ~= "boolean" then
    db.autoOptimize = db.searchAlgorithm ~= "greedy"
  end
  db.searchAlgorithm = nil
  db.areaSweepYards = Settings.NormalizeAreaSweepYards(db.areaSweepYards)
  db.goalSearchMinutes = Settings.NormalizeGoalSearchMinutes(db.goalSearchMinutes)
  db.dangerRadiusYards = Settings.NormalizeDangerRadiusYards(db.dangerRadiusYards)
  db.routeBuildLog = type(db.routeBuildLog) == "table" and db.routeBuildLog or {}
  return db, planTargetWarning
end
