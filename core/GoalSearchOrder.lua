local _, ToDo = ...
ToDo = ToDo or {}

local GoalSearchOrder = {}
ToDo.GoalSearchOrder = GoalSearchOrder

local function goalMatchCount(stop, plan)
  local goalMatch = 0
  for _, goal in ipairs(plan.goals or {}) do
    if goal.type == ToDo.GoalModel.TYPE_QUEST
      and tonumber(stop.questID) == tonumber(goal.target) then
      goalMatch = goalMatch + 1
    end
  end
  return goalMatch
end

local function comparePriority(left, right)
  if left.seconds ~= right.seconds then return left.seconds < right.seconds end
  if left.preferredRank or right.preferredRank then
    local leftPreferredRank = left.preferredRank or math.huge
    local rightPreferredRank = right.preferredRank or math.huge
    if leftPreferredRank ~= rightPreferredRank then
      return leftPreferredRank < rightPreferredRank
    end
  end
  if left.goalMatch ~= right.goalMatch then
    return left.goalMatch > right.goalMatch
  end
  if left.xp ~= right.xp then return left.xp > right.xp end
  return left.index < right.index
end
GoalSearchOrder.ComparePriority = comparePriority

local function compareGoalPriority(left, right)
  if left.goalMatch ~= right.goalMatch then
    return left.goalMatch > right.goalMatch
  end
  return comparePriority(left, right)
end
GoalSearchOrder.CompareGoalPriority = compareGoalPriority

-- Returns the ranking entry for a usable estimate, or nil when the stop
-- keeps route order after the ranked stops.
function GoalSearchOrder.Priority(route, plan, index, seconds, preferredRanks)
  if type(seconds) ~= "number" or seconds < 0 or seconds >= math.huge then
    return nil
  end
  local stop = route[index]
  local preferredRank = type(preferredRanks) == "table"
    and preferredRanks[stop and stop.routeKey] or nil
  if not plan then
    return {
      index = index,
      seconds = seconds,
      goalMatch = 0,
      xp = 0,
      preferredRank = preferredRank,
    }
  end
  return {
    index = index,
    seconds = seconds,
    goalMatch = goalMatchCount(stop, plan),
    xp = math.max(0, tonumber(stop.projectedXP)
      or tonumber(stop.questXPBase) or 0),
    preferredRank = preferredRank,
  }
end

-- Stops without a usable estimate keep route order after the ranked ones.
function GoalSearchOrder.Order(route, plan, estimateActionSeconds)
  local ranked, unranked = {}, {}
  for index, stop in ipairs(route or {}) do
    local seconds = type(estimateActionSeconds) == "function"
      and estimateActionSeconds(stop, index) or nil
    local priority = GoalSearchOrder.Priority(route, plan or {}, index, seconds)
    if priority then
      ranked[#ranked + 1] = priority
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
