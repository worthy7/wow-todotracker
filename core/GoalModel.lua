local _, ToDo = ...
ToDo = ToDo or {}

local GoalModel = {}
ToDo.GoalModel = GoalModel

GoalModel.TYPE_LEVEL = "reachLevel"
GoalModel.TYPE_QUEST = "completeQuest"

local MAX_LEVEL = 60

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function integer(value, minimum, maximum)
  return number(value) and value == math.floor(value)
    and value >= minimum and value <= maximum
end

local function questComplete(completed, questID)
  if type(completed) ~= "table" then return nil end
  return completed[questID] == true or completed[tostring(questID)] == true
end

function GoalModel.NormalizePlan(value)
  value = type(value) == "table" and value or {}
  local constraints = type(value.constraints) == "table" and value.constraints or {}
  local rawPlanningHorizon =
    tonumber(value.planningHorizonLevels or constraints.planningHorizonLevels)
  local rawMinimumQuestXP =
    tonumber(value.minimumQuestXPPercent or constraints.minimumQuestXPPercent)
  local rawApplyQuestFiltersToQuestLog = value.applyQuestFiltersToQuestLog
  if rawApplyQuestFiltersToQuestLog == nil then
    rawApplyQuestFiltersToQuestLog = constraints.applyQuestFiltersToQuestLog
  end
  local normalizedConstraints = ToDo.RouteConstraints.Normalize({
    planningHorizonLevels = rawPlanningHorizon,
    minimumQuestXPPercent = rawMinimumQuestXP,
    applyQuestFiltersToQuestLog = rawApplyQuestFiltersToQuestLog,
  })
  local planningHorizonValid =
    ToDo.RouteConstraints.IsValidPlanningHorizon(rawPlanningHorizon)
  local plan = {
    goals = {},
    nextID = 1,
    planningHorizonLevels = normalizedConstraints.planningHorizonLevels,
    minimumQuestXPPercent = normalizedConstraints.minimumQuestXPPercent,
    applyQuestFiltersToQuestLog = normalizedConstraints.applyQuestFiltersToQuestLog,
  }
  local seen, warnings, maximumID = {}, {}, 0
  if value.planningHorizonLevels ~= nil and not planningHorizonValid then
    warnings[#warnings + 1] = "An invalid saved planning horizon was reset to 0 levels."
  end
  for _, goal in ipairs(type(value.goals) == "table" and value.goals or {}) do
    if type(goal) == "table" then
      local id = tonumber(goal.id)
      local goalType = goal.type
      local target = tonumber(goal.target)
      local valid = integer(id, 1, 2147483647)
        and not seen[id]
        and ((goalType == GoalModel.TYPE_LEVEL and integer(target, 1, MAX_LEVEL))
          or (goalType == GoalModel.TYPE_QUEST and integer(target, 1, 2147483647)))
      if valid then
        local normalized = { id = id, type = goalType, target = target }
        if goalType == GoalModel.TYPE_QUEST
          and type(goal.title) == "string" and goal.title ~= "" then
          normalized.title = goal.title
        end
        plan.goals[#plan.goals + 1] = normalized
        seen[id] = true
        maximumID = math.max(maximumID, id)
      else
        warnings[#warnings + 1] = "An invalid or duplicate saved goal was ignored."
      end
    else
      warnings[#warnings + 1] = "A malformed saved goal was ignored."
    end
  end
  local nextID = tonumber(value.nextID)
  plan.nextID = integer(nextID, 1, 2147483647)
      and math.max(nextID, maximumID + 1) or maximumID + 1
  if plan.nextID > 2147483647 then
    plan.nextID = 2147483647
  end
  return plan, #warnings > 0 and table.concat(warnings, " ") or nil
end

function GoalModel.Add(plan, goalType, target, title)
  plan = GoalModel.NormalizePlan(plan)
  target = tonumber(target)
  local valid = (goalType == GoalModel.TYPE_LEVEL and integer(target, 1, MAX_LEVEL))
    or (goalType == GoalModel.TYPE_QUEST and integer(target, 1, 2147483647))
  if not valid then
    return nil, "The goal type or target value is invalid."
  end
  if plan.nextID >= 2147483647 then
    return nil, "The goal list has reached its ID limit."
  end
  local goal = { id = plan.nextID, type = goalType, target = target }
  if goalType == GoalModel.TYPE_QUEST and type(title) == "string" and title ~= "" then
    goal.title = title
  end
  plan.goals[#plan.goals + 1] = goal
  plan.nextID = plan.nextID + 1
  return plan, goal
end

function GoalModel.Remove(plan, goalID)
  plan = GoalModel.NormalizePlan(plan)
  goalID = tonumber(goalID)
  if not integer(goalID, 1, 2147483647) then
    return plan, false
  end
  for index, goal in ipairs(plan.goals) do
    if goal.id == goalID then
      table.remove(plan.goals, index)
      return plan, true
    end
  end
  return plan, false
end

function GoalModel.SetPlanningHorizonLevels(plan, value)
  plan = GoalModel.NormalizePlan(plan)
  local constraints, reason =
    ToDo.RouteConstraints.SetPlanningHorizonLevels({
      planningHorizonLevels = plan.planningHorizonLevels,
      minimumQuestXPPercent = plan.minimumQuestXPPercent,
      applyQuestFiltersToQuestLog = plan.applyQuestFiltersToQuestLog,
    }, value)
  if not constraints then return nil, reason end
  plan.planningHorizonLevels = constraints.planningHorizonLevels
  plan.minimumQuestXPPercent = constraints.minimumQuestXPPercent
  return plan
end

function GoalModel.SetMinimumQuestXPPercent(plan, value)
  plan = GoalModel.NormalizePlan(plan)
  local constraints, reason =
    ToDo.RouteConstraints.SetMinimumQuestXPPercent({
      planningHorizonLevels = plan.planningHorizonLevels,
      minimumQuestXPPercent = plan.minimumQuestXPPercent,
      applyQuestFiltersToQuestLog = plan.applyQuestFiltersToQuestLog,
    }, value)
  if not constraints then return nil, reason end
  plan.minimumQuestXPPercent = constraints.minimumQuestXPPercent
  return plan
end

function GoalModel.SetApplyQuestFiltersToQuestLog(plan, value)
  plan = GoalModel.NormalizePlan(plan)
  local constraints, reason =
    ToDo.RouteConstraints.SetApplyQuestFiltersToQuestLog({
      planningHorizonLevels = plan.planningHorizonLevels,
      minimumQuestXPPercent = plan.minimumQuestXPPercent,
      applyQuestFiltersToQuestLog = plan.applyQuestFiltersToQuestLog,
    }, value)
  if not constraints then return nil, reason end
  plan.applyQuestFiltersToQuestLog = constraints.applyQuestFiltersToQuestLog
  return plan
end

function GoalModel.PlanningLevelCeiling(plan, realPlayerLevel)
  plan = GoalModel.NormalizePlan(plan)
  local configuredCeiling, levelError = ToDo.RouteConstraints.PlanningLevelCeiling({
    planningHorizonLevels = plan.planningHorizonLevels,
  }, realPlayerLevel)
  if not configuredCeiling then return nil, levelError end

  local currentLevel = type(realPlayerLevel) == "table"
    and tonumber(realPlayerLevel.level) or tonumber(realPlayerLevel)
  for _, goal in ipairs(plan.goals) do
    if goal.type == GoalModel.TYPE_LEVEL then
      return math.max(currentLevel, goal.target)
    end
  end
  return configuredCeiling
end

function GoalModel.Describe(goal)
  if type(goal) ~= "table" then return "Invalid goal" end
  if goal.type == GoalModel.TYPE_LEVEL then
    return "Reach level " .. tostring(goal.target)
  elseif goal.type == GoalModel.TYPE_QUEST then
    local title = type(goal.title) == "string" and goal.title ~= ""
      and goal.title or ("Quest #" .. tostring(goal.target))
    return "Complete " .. title
  end
  return "Unknown goal"
end

function GoalModel.Evaluate(goal, state)
  state = type(state) == "table" and state or {}
  local captureAvailability = type(state.captureAvailability) == "table"
    and state.captureAvailability or nil
  local result = {
    id = type(goal) == "table" and goal.id or nil,
    type = type(goal) == "table" and goal.type or nil,
    target = type(goal) == "table" and goal.target or nil,
    description = GoalModel.Describe(goal),
    complete = false,
    known = true,
  }
  if type(goal) ~= "table" then
    result.known = false
    result.status = "unknown"
    result.progress = "Invalid goal"
  elseif goal.type == GoalModel.TYPE_LEVEL then
    local level = tonumber(state.level)
    if captureAvailability and captureAvailability.level == false
      or not integer(level, 1, MAX_LEVEL) then
      result.known = false
      result.status = "unknown"
      result.progress = "Current level unavailable"
    else
      result.complete = level >= goal.target
      result.status = result.complete and "complete" or "inProgress"
      result.progress = string.format("Level %d / %d", math.min(level, goal.target), goal.target)
    end
  elseif goal.type == GoalModel.TYPE_QUEST then
    local complete = questComplete(state.completedQuests, goal.target)
    if captureAvailability and captureAvailability.completedQuests == false
      or complete == nil then
      result.known = false
      result.status = "unknown"
      result.progress = "Completed quest state unavailable"
    else
      result.complete = complete
      result.status = complete and "complete" or "inProgress"
      result.progress = complete and "Completed" or "Not completed"
    end
  else
    result.known = false
    result.status = "unknown"
    result.progress = "Unsupported goal type"
  end
  return result
end

function GoalModel.EvaluatePlan(plan, state)
  plan = GoalModel.NormalizePlan(plan)
  local results, completeCount, unknownCount = {}, 0, 0
  for _, goal in ipairs(plan.goals) do
    local result = GoalModel.Evaluate(goal, state)
    results[#results + 1] = result
    if result.complete then
      completeCount = completeCount + 1
    elseif not result.known then
      unknownCount = unknownCount + 1
    end
  end

  local active = #results > 0
  local complete = active and completeCount == #results
  local status
  if not active then
    status = "inactive"
  elseif complete then
    status = "complete"
  elseif unknownCount > 0 and completeCount + unknownCount == #results then
    status = "unknown"
  else
    status = "inProgress"
  end
  return {
    plan = plan,
    goals = results,
    active = active,
    complete = complete,
    status = status,
    completeCount = completeCount,
    unknownCount = unknownCount,
    totalCount = #results,
  }
end

return GoalModel
