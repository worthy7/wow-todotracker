local Comparison = {}

local function copyPoint(point)
  if type(point) ~= "table" then return nil end
  return { c = point.c, x = point.x, y = point.y }
end

local function copyRoute(route)
  local result = {}
  for index, stop in ipairs(route or {}) do
    result[index] = {
      routeKey = stop.routeKey,
      kind = stop.kind,
      questID = stop.questID,
      questTitle = stop.questTitle,
      objectiveText = stop.objectiveText,
      name = stop.name,
      point = copyPoint(stop.point),
    }
  end
  return result
end

function Comparison.New()
  local trace = { solutions = {}, actionCandidates = {} }
  trace.onSolution = function(route, info)
    trace.solutions[#trace.solutions + 1] = {
      route = copyRoute(route),
      cost = tonumber(info.estimatedSeconds),
      expandedStates = info.expandedStates,
    }
  end
  trace.onActionCandidate = function(candidate)
    local prefix = {}
    for index, step in ipairs(candidate.prefix or {}) do
      prefix[index] = step.routeKey
    end
    trace.actionCandidates[#trace.actionCandidates + 1] = {
      expandedStates = candidate.expandedStates,
      prefix = prefix,
      candidateOrderPosition = candidate.candidateOrderPosition,
      candidateOrderCount = candidate.candidateOrderCount,
      routeKey = candidate.routeKey,
      kind = candidate.kind,
      task = candidate.task,
      currentPoint = copyPoint(candidate.currentPoint),
      point = copyPoint(candidate.point),
      estimatedTravelSeconds = candidate.estimatedTravelSeconds,
      estimatedTaskSeconds = candidate.estimatedTaskSeconds,
      travelEstimateError = candidate.travelEstimateError,
    }
  end
  return trace
end

function Comparison.FirstOptimal(trace, optimalRoute)
  if type(trace) ~= "table" or type(optimalRoute) ~= "table" then return nil end
  local optimalCost = tonumber(optimalRoute.estimatedTotalSeconds
    or optimalRoute.estimatedSeconds
    or type(optimalRoute.goalSearch) == "table"
      and optimalRoute.goalSearch.estimatedSeconds)
  if not optimalCost then return nil end
  for _, solution in ipairs(trace.solutions or {}) do
    if solution.cost and math.abs(solution.cost - optimalCost) < 0.000001 then
      return solution
    end
  end
end

local function samePrefix(candidatePrefix, route, prefixLength)
  if #candidatePrefix ~= prefixLength then return false end
  for index = 1, prefixLength do
    if candidatePrefix[index] ~= route[index].routeKey then return false end
  end
  return true
end

local function stopLabel(stop)
  if not stop then return "" end
  local title = stop.task or stop.questTitle or stop.objectiveText or stop.name
    or stop.routeKey or tostring(stop.questID or "task")
  local point = stop.point
  local location = type(point) == "table" and type(point.x) == "number"
    and string.format("@(%.0f,%.0f)", point.x, point.y or 0)
    or "@unlocated"
  return string.format("%s %s %s", tostring(stop.kind or "action"),
    tostring(title), location)
end

local function pointLabel(point)
  if type(point) ~= "table" or type(point.x) ~= "number" then
    return "unknown position"
  end
  return string.format("(%.0f,%.0f)", point.x, point.y or 0)
end

local function commonPrefixLength(first, optimal)
  local common = 0
  while first[common + 1] and optimal[common + 1]
    and first[common + 1].routeKey == optimal[common + 1].routeKey do
    common = common + 1
  end
  return common
end

function Comparison.Format(trace, optimalRoute)
  local first = trace and trace.solutions and trace.solutions[1]
  local optimal = copyRoute(optimalRoute)
  local output = {}
  local function line(value) output[#output + 1] = value end
  if not first or #optimal == 0 then
    return "Route comparison unavailable: no captured first and optimal paths."
  end

  local firstOptimal = Comparison.FirstOptimal(trace, optimalRoute)
  local optimalCost = tonumber(optimalRoute.estimatedTotalSeconds
    or optimalRoute.estimatedSeconds
    or type(optimalRoute.goalSearch) == "table"
      and optimalRoute.goalSearch.estimatedSeconds) or -1
  line(string.format(
    "First solution: %.0fs at expansion %d; optimum: %.0fs, first found at expansion %s.",
    first.cost or -1, first.expandedStates or -1, optimalCost,
    firstOptimal and tostring(firstOptimal.expandedStates) or "not captured"))

  local common = commonPrefixLength(first.route, optimal)
  local firstChoice, optimalChoice = first.route[common + 1], optimal[common + 1]
  if firstChoice and optimalChoice then
    local candidates = {}
    for _, candidate in ipairs(trace.actionCandidates or {}) do
      if samePrefix(candidate.prefix, first.route, common) then
        candidates[#candidates + 1] = candidate
      end
    end
    table.sort(candidates, function(left, right)
      return left.candidateOrderPosition < right.candidateOrderPosition
    end)
    line(string.format(
      "First split after %d shared actions at %s: first chooses %s; optimum chooses %s.",
      common, pointLabel(candidates[1] and candidates[1].currentPoint
        or firstChoice.point),
      stopLabel(firstChoice), stopLabel(optimalChoice)))
    if #candidates > 0 then
      line("Applicable actions in planner order at that split:")
      for _, candidate in ipairs(candidates) do
        line(string.format(
          "  #%d/%d %s; current leg %.0fs%s",
          candidate.candidateOrderPosition,
          candidate.candidateOrderCount,
          stopLabel(candidate),
          candidate.estimatedTravelSeconds or -1,
          candidate.routeKey == firstChoice.routeKey and " [first path]"
            or candidate.routeKey == optimalChoice.routeKey
              and " [optimal path]" or ""))
      end
    else
      line("No applicable-action trace was captured for the split prefix.")
    end
  else
    line("The first solution and optimal route have no differing action.")
  end

  line("Step | First solution                         | Optimal route")
  for index = 1, math.max(#first.route, #optimal) do
    line(string.format(" %3d | %-40s | %s", index,
      stopLabel(first.route[index]), stopLabel(optimal[index])))
  end
  return table.concat(output, "\n")
end

return Comparison
