local _, ToDo = ...
ToDo = ToDo or {}

local Constraints = {}
ToDo.RouteConstraints = Constraints

local MAX_LEVEL = 60
local DEFAULT_PLANNING_HORIZON_LEVELS = 4
-- Zero or negative horizons limit quests to the player's level or below.
local MIN_PLANNING_HORIZON_LEVELS = -MAX_LEVEL
Constraints.PLANNING_HORIZON_ERROR =
  "Planning horizon must be a whole number from -60 to 60."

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
  return {
    planningHorizonLevels = Constraints.IsValidPlanningHorizon(planningHorizonLevels)
      and planningHorizonLevels or DEFAULT_PLANNING_HORIZON_LEVELS,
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
