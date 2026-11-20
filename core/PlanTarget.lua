local _, ToDo = ...
ToDo = ToDo or {}

local PlanTarget = {}
ToDo.PlanTarget = PlanTarget

PlanTarget.ALL_TASKS = "allTasks"
PlanTarget.REACH_LEVEL = "reachLevel"
PlanTarget.DEFAULT_LEVEL = 60
local MAX_LEVEL = 60

local function integer(value, minimum, maximum)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
    and value == math.floor(value) and value >= minimum and value <= maximum
end

function PlanTarget.Normalize(value)
  if value == nil then return { mode = PlanTarget.ALL_TASKS, level = PlanTarget.DEFAULT_LEVEL } end
  if type(value) ~= "table" then
    return { mode = PlanTarget.ALL_TASKS, level = PlanTarget.DEFAULT_LEVEL },
      "An invalid saved plan target was reset to all tasks."
  end
  local level = tonumber(value.level or value.targetLevel)
  if value.mode == PlanTarget.REACH_LEVEL then
    if not integer(level, 1, MAX_LEVEL) then
      return { mode = PlanTarget.ALL_TASKS, level = PlanTarget.DEFAULT_LEVEL },
        "An invalid saved level target was reset to all tasks."
    end
    return { mode = PlanTarget.REACH_LEVEL, level = level }
  end
  if value.mode == PlanTarget.ALL_TASKS then
    return { mode = PlanTarget.ALL_TASKS, level = PlanTarget.DEFAULT_LEVEL }
  end
  return { mode = PlanTarget.ALL_TASKS, level = PlanTarget.DEFAULT_LEVEL },
    "An unknown saved plan target was reset to all tasks."
end

function PlanTarget.SetMode(value, mode)
  if mode ~= PlanTarget.ALL_TASKS and mode ~= PlanTarget.REACH_LEVEL then
    return nil, "The plan target must be all tasks or a level target."
  end
  local updated = PlanTarget.Normalize(value)
  updated.mode = mode
  return updated
end

function PlanTarget.SetLevel(value, level)
  level = tonumber(level)
  if not integer(level, 1, MAX_LEVEL) then
    return nil, "The target level must be a whole number from 1 to 60."
  end
  local updated = PlanTarget.Normalize(value)
  updated.level = level
  return updated
end

function PlanTarget.BuildRuntimeGoalPlan(value, constraints)
  local target = PlanTarget.Normalize(value)
  local normalizedConstraints = ToDo.RouteConstraints.Normalize(constraints)
  local goals = {}
  if target.mode == PlanTarget.REACH_LEVEL then
    goals[1] = {
      id = 1,
      type = ToDo.GoalModel.TYPE_LEVEL,
      target = target.level,
    }
  end
  return ToDo.GoalModel.NormalizePlan({
    goals = goals,
    planningHorizonLevels = normalizedConstraints.planningHorizonLevels,
    constraints = {
      questLevelGap = normalizedConstraints.questLevelGap,
      eliteQuestLevelLead = normalizedConstraints.eliteQuestLevelLead,
    },
  })
end

return PlanTarget
