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

return Metrics
