local Metrics = {}
Metrics.__index = Metrics

function Metrics.New()
  return setmetatable({ improvements = 0 }, Metrics)
end

function Metrics:Observe(info, elapsedSeconds)
  local cost = info and tonumber(info.bestEstimatedSeconds or info.estimatedSeconds)
  local expanded = info and tonumber(info.totalExpandedStates or info.expandedStates)
  if not cost or not expanded or type(elapsedSeconds) ~= "number" then
    error("A solution requires its cost, expansion count, and elapsed time.", 0)
  end
  local solution = { costSeconds = cost, expandedStates = expanded, elapsedSeconds = elapsedSeconds }
  if self.best and cost >= self.best.costSeconds then
    error("A solution callback did not improve the previous best cost.", 0)
  end
  self.first = self.first or solution
  self.best = solution
  self.improvements = self.improvements + 1
  return solution
end

function Metrics:Finish(info, elapsedSeconds)
  local expanded = type(info) == "table"
    and tonumber(info.totalExpandedStates or info.expandedStates)
  if type(info) ~= "table" or not expanded or type(elapsedSeconds) ~= "number" then
    error("The completed search requires its expansion count and elapsed time.", 0)
  end
  local proven = info.exact == true and self.best ~= nil
  if proven and (type(info.bestEstimatedSeconds) ~= "number"
    or math.abs(info.bestEstimatedSeconds - self.best.costSeconds) > 0.000001) then
    error("The proven result does not match the recorded best solution.", 0)
  end
  return {
    status = info.status,
    exact = proven,
    first = self.first,
    best = self.best,
    firstOptimal = proven and self.best or nil,
    proofExpandedStates = proven and expanded or nil,
    proofElapsedSeconds = proven and elapsedSeconds or nil,
    searchedExpandedStates = expanded,
    searchedElapsedSeconds = elapsedSeconds,
    improvements = self.improvements,
  }
end

local ActionCandidateCounts = {}
ActionCandidateCounts.__index = ActionCandidateCounts

local function sortByCount(entries, countField, keyField)
  table.sort(entries, function(left, right)
    if left[countField] ~= right[countField] then
      return left[countField] > right[countField]
    end
    return left[keyField] < right[keyField]
  end)
end

function Metrics.NewActionCandidateCounts()
  return setmetatable({
    actions = {},
    totalCandidates = 0,
    beforeFirstSolution = 0,
    afterFirstSolution = 0,
    afterLastImprovement = 0,
    solutionImprovements = 0,
  }, ActionCandidateCounts)
end

function ActionCandidateCounts:ObserveCandidate(candidate)
  if type(candidate) ~= "table" or type(candidate.routeKey) ~= "string" then
    error("An action candidate requires a stable route key.", 0)
  end
  local action = self.actions[candidate.routeKey]
  if not action then
    action = {
      routeKey = candidate.routeKey,
      kind = candidate.kind or "unknown",
      task = candidate.task or candidate.routeKey,
      total = 0,
      beforeFirstSolution = 0,
      afterFirstSolution = 0,
      afterLastImprovement = 0,
    }
    self.actions[candidate.routeKey] = action
  end

  action.total = action.total + 1
  self.totalCandidates = self.totalCandidates + 1
  if self.solutionImprovements == 0 then
    action.beforeFirstSolution = action.beforeFirstSolution + 1
    self.beforeFirstSolution = self.beforeFirstSolution + 1
  else
    action.afterFirstSolution = action.afterFirstSolution + 1
    self.afterFirstSolution = self.afterFirstSolution + 1
  end
  action.afterLastImprovement = action.afterLastImprovement + 1
  self.afterLastImprovement = self.afterLastImprovement + 1
end

function ActionCandidateCounts:ObserveSolution(info)
  local expanded = type(info) == "table"
    and tonumber(info.totalExpandedStates or info.expandedStates)
  if not expanded then
    error("An incumbent update requires its expansion count.", 0)
  end
  self.solutionImprovements = self.solutionImprovements + 1
  self.firstSolutionExpandedStates = self.firstSolutionExpandedStates or expanded
  self.lastImprovementExpandedStates = expanded
  self.afterLastImprovement = 0
  for _, action in pairs(self.actions) do
    action.afterLastImprovement = 0
  end
end

function ActionCandidateCounts:Finish()
  local actions, kinds = {}, {}
  for _, action in pairs(self.actions) do
    actions[#actions + 1] = action
    local kind = kinds[action.kind]
    if not kind then
      kind = {
        kind = action.kind,
        total = 0,
        beforeFirstSolution = 0,
        afterFirstSolution = 0,
        afterLastImprovement = 0,
      }
      kinds[action.kind] = kind
    end
    kind.total = kind.total + action.total
    kind.beforeFirstSolution = kind.beforeFirstSolution + action.beforeFirstSolution
    kind.afterFirstSolution = kind.afterFirstSolution + action.afterFirstSolution
    kind.afterLastImprovement =
      kind.afterLastImprovement + action.afterLastImprovement
  end

  local kindList = {}
  for _, kind in pairs(kinds) do
    kindList[#kindList + 1] = kind
  end
  sortByCount(actions, "total", "routeKey")
  sortByCount(kindList, "total", "kind")
  return {
    metric = "eligibleActionCandidates",
    totalCandidates = self.totalCandidates,
    beforeFirstSolution = self.beforeFirstSolution,
    afterFirstSolution = self.afterFirstSolution,
    afterLastImprovement = self.afterLastImprovement,
    solutionImprovements = self.solutionImprovements,
    firstSolutionExpandedStates = self.firstSolutionExpandedStates,
    lastImprovementExpandedStates = self.lastImprovementExpandedStates,
    actions = actions,
    kinds = kindList,
  }
end

local ActionExpansionCounts = {}
ActionExpansionCounts.__index = ActionExpansionCounts

function Metrics.NewActionExpansionCounts()
  return setmetatable({
    actions = {},
    totalExpandedBranches = 0,
  }, ActionExpansionCounts)
end

function ActionExpansionCounts:ObserveExpansion(expansion)
  if type(expansion) ~= "table" or type(expansion.routeKey) ~= "string"
    or type(tonumber(expansion.expandedStates)) ~= "number" then
    error("An expanded action requires a stable route key and expansion count.", 0)
  end

  local action = self.actions[expansion.routeKey]
  if not action then
    action = {
      routeKey = expansion.routeKey,
      kind = expansion.kind or "unknown",
      task = expansion.task or expansion.routeKey,
      total = 0,
      transitions = {},
    }
    self.actions[expansion.routeKey] = action
  end

  local fromZone = expansion.fromZone ~= nil
    and tostring(expansion.fromZone) or "unknown"
  local toZone = expansion.toZone ~= nil
    and tostring(expansion.toZone) or "unknown"
  local predecessorRouteKey = expansion.predecessorRouteKey
    or "origin"
  local transitionKey = table.concat({
    fromZone, toZone, predecessorRouteKey,
  }, "\31")
  local transition = action.transitions[transitionKey]
  if not transition then
    transition = {
      fromZone = fromZone,
      toZone = toZone,
      predecessorRouteKey = predecessorRouteKey,
      count = 0,
      firstExpandedState = tonumber(expansion.expandedStates),
    }
    action.transitions[transitionKey] = transition
  end

  transition.count = transition.count + 1
  transition.lastExpandedState = tonumber(expansion.expandedStates)
  action.total = action.total + 1
  self.totalExpandedBranches = self.totalExpandedBranches + 1
end

function ActionExpansionCounts:Finish()
  local actions = {}
  for _, action in pairs(self.actions) do
    local transitions = {}
    for _, transition in pairs(action.transitions) do
      transitions[#transitions + 1] = transition
    end
    table.sort(transitions, function(left, right)
      if left.count ~= right.count then return left.count > right.count end
      if left.fromZone ~= right.fromZone then
        return left.fromZone < right.fromZone
      end
      if left.toZone ~= right.toZone then
        return left.toZone < right.toZone
      end
      return left.predecessorRouteKey < right.predecessorRouteKey
    end)
    action.transitions = transitions
    actions[#actions + 1] = action
  end
  sortByCount(actions, "total", "routeKey")
  return {
    metric = "expandedActionBranches",
    totalExpandedBranches = self.totalExpandedBranches,
    actions = actions,
  }
end

return Metrics
