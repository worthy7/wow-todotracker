local _, ToDo = ...
ToDo = ToDo or {}

local Lifecycle = {}
ToDo.RouteBuildLifecycle = Lifecycle

local State = {}
State.__index = State

function Lifecycle.New()
  return setmetatable({
    refreshGeneration = 0,
    buildGeneration = 0,
  }, State)
end

function State:ScheduleRefresh()
  self.refreshGeneration = self.refreshGeneration + 1
  return self.refreshGeneration
end

function State:InvalidateRefresh()
  self.refreshGeneration = self.refreshGeneration + 1
  return self.refreshGeneration
end

function State:IsRefreshCurrent(generation)
  return generation == self.refreshGeneration
end

function State:BeginBuild(fromRefresh)
  if fromRefresh ~= true then self:InvalidateRefresh() end
  self.buildGeneration = self.buildGeneration + 1
  return self.buildGeneration
end

function State:ResumeBuild()
  return self.buildGeneration
end

function State:CurrentBuildGeneration()
  return self.buildGeneration
end

function State:IsBuildCurrent(generation)
  return generation == self.buildGeneration
end

function State:MarkRouteChangedDuringBuild(frame, previousSignature,
    currentSignature)
  if type(frame) ~= "table" or frame.buildingRoute ~= true
    or previousSignature == currentSignature then
    return false
  end
  frame.routeBuildStateChangedDuringBuild = true
  return true
end

function State:ShouldRestorePreviousRoute(result, hasIncumbent, routeChanged)
  return (result == "cancelled" or result == "stale")
    and hasIncumbent ~= true and routeChanged ~= true
end

function State:ShouldRestoreVisibleRoute(result, currentRoute, visibleRoute)
  return result == "stale"
    and type(currentRoute) == "table" and #currentRoute == 0
    and type(visibleRoute) == "table" and #visibleRoute > 0
end

function State:ShouldRestoreReconciledRoute(result, stateChanged, routeState)
  return result == "stale" and stateChanged == true
    and type(routeState) == "table"
end

Lifecycle.ROUTE_PROGRESS_FIELDS = {
  "objectiveCurrent",
  "objectiveRequired",
  "objectiveText",
  "objectiveSatisfied",
}

function Lifecycle.CopyRouteProgress(step, liveStep)
  if type(liveStep) ~= "table" then return end
  for _, field in ipairs(Lifecycle.ROUTE_PROGRESS_FIELDS) do
    if liveStep[field] ~= nil then step[field] = liveStep[field] end
  end
end

-- A cancelled build may have been showing its nearest-first draft, which events
-- then edited in place. Returns the previous goal route without the draft tasks
-- those events removed or completed, carrying the draft's live progress, or nil
-- when the visible route is not such a draft. previousRoute is modified.
function Lifecycle.ReconcileGoalRoute(previousRoute, previousActiveIndex,
    visibleRoute, draftKeys, routeKey)
  if type(draftKeys) ~= "table" or type(visibleRoute) ~= "table"
    or visibleRoute.routeBuildGoalUnverified ~= true
    or type(previousRoute) ~= "table" or #previousRoute == 0
    or type(previousRoute.goalSearch) ~= "table" then
    return nil
  end
  local liveByKey = {}
  for _, step in ipairs(visibleRoute) do
    local key = routeKey(step)
    if key then liveByKey[key] = step end
  end
  local activeKey = routeKey(previousRoute[previousActiveIndex])
  local route, activeIndex = {}, nil
  for key, value in pairs(previousRoute) do
    if type(key) ~= "number" then route[key] = value end
  end
  for _, step in ipairs(previousRoute) do
    local key = routeKey(step)
    local liveStep = key and liveByKey[key]
    local removed = key and draftKeys[key] and not liveStep
    if not removed and not (liveStep and liveStep.objectiveSatisfied == true
      and liveStep.heldItemsCovered ~= true) then
      Lifecycle.CopyRouteProgress(step, liveStep)
      route[#route + 1] = step
      if key and key == activeKey then activeIndex = #route end
    end
  end
  return route, activeIndex or (#route > 0 and 1 or nil)
end

function State:QueueRefresh(forceRebuild, trigger)
  local pending = self.pendingRefresh
  if not pending then
    pending = { forceRebuild = false }
    self.pendingRefresh = pending
  end
  pending.forceRebuild = pending.forceRebuild or forceRebuild == true
  if type(trigger) == "string" and trigger ~= "" then
    pending.trigger = trigger
  end
  return pending
end

function State:TakePendingRefresh()
  local pending = self.pendingRefresh
  self.pendingRefresh = nil
  return pending
end
