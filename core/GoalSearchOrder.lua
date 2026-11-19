local _, ToDo = ...
ToDo = ToDo or {}

local GoalSearchOrder = {}
ToDo.GoalSearchOrder = GoalSearchOrder

function GoalSearchOrder.Order(route, plan, estimateActionSeconds)
  local priorities = {}
  for index, stop in ipairs(route or {}) do
    local goalMatch = 0
    for _, goal in ipairs(plan.goals or {}) do
      if (goal.type == ToDo.GoalModel.TYPE_QUEST
          and tonumber(stop.questID) == tonumber(goal.target))
        or (goal.type == ToDo.GoalModel.TYPE_BOOKS
          and stop.kind == "bookTurnIn") then
        goalMatch = goalMatch + 1
      end
    end
    priorities[#priorities + 1] = {
      index = index,
      estimatedSeconds = type(estimateActionSeconds) == "function"
        and estimateActionSeconds(stop, index) or nil,
      goalMatch = goalMatch,
      xp = math.max(0, tonumber(stop.projectedXP)
        or tonumber(stop.questXPBase) or 0),
    }
  end
  table.sort(priorities, function(left, right)
    local leftSeconds = type(left.estimatedSeconds) == "number"
      and left.estimatedSeconds >= 0 and left.estimatedSeconds or math.huge
    local rightSeconds = type(right.estimatedSeconds) == "number"
      and right.estimatedSeconds >= 0 and right.estimatedSeconds or math.huge
    if leftSeconds ~= rightSeconds then return leftSeconds < rightSeconds end
    if left.goalMatch ~= right.goalMatch then
      return left.goalMatch > right.goalMatch
    end
    if left.xp ~= right.xp then return left.xp > right.xp end
    return left.index < right.index
  end)

  local orderedIndices = {}
  for _, priority in ipairs(priorities) do
    orderedIndices[#orderedIndices + 1] = priority.index
  end
  return orderedIndices
end
