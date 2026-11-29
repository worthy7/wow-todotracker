local _, ToDo = ...
ToDo = ToDo or {}

local Constraints = {}
ToDo.RouteConstraints = Constraints

local MAX_LEVEL = 60
local DEFAULT_PLANNING_HORIZON_LEVELS = 0
local MIN_PLANNING_HORIZON_LEVELS = -5
local MAX_PLANNING_HORIZON_LEVELS = 5
local DEFAULT_MINIMUM_QUEST_XP_PERCENT = 0
local QUEST_XP_PERCENT_STEPS = { 0, 10, 20, 40, 60, 80, 100 }
Constraints.MinimumQuestXPPercentages = QUEST_XP_PERCENT_STEPS
Constraints.PLANNING_HORIZON_ERROR =
  "Planning horizon must be a whole number from -5 to 5."
Constraints.MINIMUM_QUEST_XP_ERROR =
  "Minimum quest XP must be one of: 0, 10, 20, 40, 60, 80, or 100 percent."

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function integer(value, minimum, maximum)
  return number(value) and value == math.floor(value)
    and value >= minimum and value <= maximum
end

function Constraints.IsValidPlanningHorizon(value)
  return integer(value, MIN_PLANNING_HORIZON_LEVELS, MAX_LEVEL)
end

function Constraints.Normalize(value)
  value = type(value) == "table" and value or {}
  local planningHorizonLevels = tonumber(value.planningHorizonLevels)
  local minimumQuestXPPercent = tonumber(value.minimumQuestXPPercent)
  local validMinimumQuestXP = false
  for _, percent in ipairs(QUEST_XP_PERCENT_STEPS) do
    if minimumQuestXPPercent == percent then
      validMinimumQuestXP = true
      break
    end
  end
  return {
    planningHorizonLevels = Constraints.IsValidPlanningHorizon(planningHorizonLevels)
      and planningHorizonLevels or DEFAULT_PLANNING_HORIZON_LEVELS,
    minimumQuestXPPercent = validMinimumQuestXP
      and minimumQuestXPPercent or DEFAULT_MINIMUM_QUEST_XP_PERCENT,
    applyQuestFiltersToQuestLog = value.applyQuestFiltersToQuestLog == true,
  }
end

function Constraints.SetPlanningHorizonLevels(value, planningHorizonLevels)
  local updated = Constraints.Normalize(value)
  planningHorizonLevels = tonumber(planningHorizonLevels)
  if not Constraints.IsValidPlanningHorizon(planningHorizonLevels) then
    return nil, Constraints.PLANNING_HORIZON_ERROR
  end
  updated.planningHorizonLevels = planningHorizonLevels
  return updated
end

function Constraints.IsValidMinimumQuestXPPercent(value)
  value = tonumber(value)
  for _, percent in ipairs(QUEST_XP_PERCENT_STEPS) do
    if value == percent then return true end
  end
  return false
end

function Constraints.SetMinimumQuestXPPercent(value, minimumQuestXPPercent)
  local updated = Constraints.Normalize(value)
  minimumQuestXPPercent = tonumber(minimumQuestXPPercent)
  if not Constraints.IsValidMinimumQuestXPPercent(minimumQuestXPPercent) then
    return nil, Constraints.MINIMUM_QUEST_XP_ERROR
  end
  updated.minimumQuestXPPercent = minimumQuestXPPercent
  return updated
end

function Constraints.SetApplyQuestFiltersToQuestLog(value, apply)
  if type(apply) ~= "boolean" then
    return nil, "Quest-log filter scope must be a boolean."
  end
  local updated = Constraints.Normalize(value)
  updated.applyQuestFiltersToQuestLog = apply
  return updated
end

function Constraints.MinimumQuestLevel(value, realPlayerLevel)
  local normalized = Constraints.Normalize(value)
  realPlayerLevel = type(realPlayerLevel) == "table"
    and realPlayerLevel.level or realPlayerLevel
  realPlayerLevel = tonumber(realPlayerLevel)
  if not integer(realPlayerLevel, 1, MAX_LEVEL) then return nil end
  local percent = normalized.minimumQuestXPPercent
  if percent == 0 then return nil end
  local levelDifference = math.ceil(10 - percent / 20)
  return math.max(0, realPlayerLevel - levelDifference)
end

function Constraints.PlanningLevelCeiling(value, realPlayerLevel)
  local normalized = Constraints.Normalize(value)
  if type(realPlayerLevel) == "table" then
    local availability = realPlayerLevel.captureAvailability
    if type(availability) == "table" and availability.level == false then
      return nil, "The real player level is unavailable for the planning window."
    end
    realPlayerLevel = realPlayerLevel.level
  end
  realPlayerLevel = tonumber(realPlayerLevel)
  if not integer(realPlayerLevel, 1, MAX_LEVEL) then
    return nil, "The real player level is unavailable for the planning window."
  end
  return math.max(0, math.min(MAX_LEVEL,
    realPlayerLevel + normalized.planningHorizonLevels))
end

function Constraints.WithinPlanningWindow(questLevel, maximumQuestLevel)
  questLevel = tonumber(questLevel)
  if integer(questLevel, 0, MAX_LEVEL) then
    return questLevel <= maximumQuestLevel
  end
end

return Constraints
