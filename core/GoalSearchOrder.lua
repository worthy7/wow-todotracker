local _, ToDo = ...
ToDo = ToDo or {}

local GoalSearchOrder = {}
ToDo.GoalSearchOrder = GoalSearchOrder

local function goalMatchCount(stop, plan)
  local goalMatch = 0
  for _, goal in ipairs(plan.goals or {}) do
    if (goal.type == ToDo.GoalModel.TYPE_QUEST
        and tonumber(stop.questID) == tonumber(goal.target))
      or (goal.type == ToDo.GoalModel.TYPE_BOOKS
        and stop.kind == "bookTurnIn") then
      goalMatch = goalMatch + 1
    end
  end
  return goalMatch
end

local function comparePriority(left, right)
  if left.seconds ~= right.seconds then return left.seconds < right.seconds end
  if left.goalMatch ~= right.goalMatch then
    return left.goalMatch > right.goalMatch
  end
  if left.xp ~= right.xp then return left.xp > right.xp end
  return left.index < right.index
end

-- Stops without a usable estimate keep route order after the ranked ones.
function GoalSearchOrder.Order(route, plan, estimateActionSeconds)
  local ranked, unranked = {}, {}
  for index, stop in ipairs(route or {}) do
    local seconds = type(estimateActionSeconds) == "function"
      and estimateActionSeconds(stop, index) or nil
    if type(seconds) == "number" and seconds >= 0 and seconds < math.huge then
      ranked[#ranked + 1] = {
        index = index,
        seconds = seconds,
        goalMatch = goalMatchCount(stop, plan),
        xp = math.max(0, tonumber(stop.projectedXP)
          or tonumber(stop.questXPBase) or 0),
      }
    else
      unranked[#unranked + 1] = index
    end
  end
  table.sort(ranked, comparePriority)

  local orderedIndices = {}
  for position, priority in ipairs(ranked) do
    orderedIndices[position] = priority.index
  end
  for _, index in ipairs(unranked) do
    orderedIndices[#orderedIndices + 1] = index
  end
  return orderedIndices
end
