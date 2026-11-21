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
