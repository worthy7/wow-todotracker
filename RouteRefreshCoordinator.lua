local _, ToDo = ...
ToDo = ToDo or {}

local Coordinator = {}
ToDo.RouteRefreshCoordinator = Coordinator

local Instance = {}
Instance.__index = Instance

local function log(instance, trigger, outcome)
  if type(instance.log) == "function" then instance.log(trigger, outcome) end
end

function Coordinator.New(options)
  options = type(options) == "table" and options or {}
  assert(type(options.lifecycle) == "table", "route lifecycle is required")
  assert(type(options.policy) == "table"
    and type(options.policy.ShouldRefresh) == "function",
    "route event policy is required")
  assert(type(options.enabled) == "function", "route source-state reader is required")
  assert(type(options.canRun) == "function", "route readiness check is required")
  assert(type(options.isBuilding) == "function", "route build-state reader is required")
  assert(type(options.build) == "function", "route build callback is required")
  return setmetatable({
    lifecycle = options.lifecycle,
    policy = options.policy,
    enabled = options.enabled,
    canRun = options.canRun,
    isBuilding = options.isBuilding,
    build = options.build,
    after = options.after,
    beforeSchedule = options.beforeSchedule,
    nowMilliseconds = options.nowMilliseconds,
    log = options.log,
    delay = tonumber(options.delay) or 0,
    maxDelay = tonumber(options.maxDelay) or 0,
    debounceStartedAt = nil,
    scheduledGeneration = nil,
  }, Instance)
end

function Instance:Schedule(forceRebuild, trigger)
  trigger = type(trigger) == "string" and trigger ~= "" and trigger or "Automatic refresh"
  if type(self.beforeSchedule) == "function" then self.beforeSchedule(trigger) end
  local generation = self.lifecycle:ScheduleRefresh()
  if self.isBuilding() then
    self.scheduledGeneration = nil
    self.debounceStartedAt = nil
    self.lifecycle:QueueRefresh(forceRebuild, trigger)
    log(self, trigger, "Source refresh queued behind the current route evaluation.")
    return "queued"
  end
  self.scheduledGeneration = generation

  local scheduledAt = type(self.nowMilliseconds) == "function"
    and self.nowMilliseconds() or nil
  local scheduledDelay = self.delay
  if type(scheduledAt) == "number" then
    if type(self.debounceStartedAt) ~= "number" then
      self.debounceStartedAt = scheduledAt
    end
    if self.maxDelay > 0 then
      local elapsed = math.max(0, scheduledAt - self.debounceStartedAt) / 1000
      scheduledDelay = math.min(scheduledDelay, math.max(0, self.maxDelay - elapsed))
    end
  end
  log(self, trigger, string.format("Refresh scheduled with %.0f ms debounce.",
    scheduledDelay * 1000))

  local function run()
    if scheduledAt and type(self.nowMilliseconds) == "function" then
      local elapsed = math.max(0, self.nowMilliseconds() - scheduledAt)
      log(self, trigger, string.format("Refresh timer fired after %.0f ms.", elapsed))
    else
      log(self, trigger, "Refresh timer fired.")
    end
    if self.scheduledGeneration == generation then
      self.scheduledGeneration = nil
    end
    if not self.lifecycle:IsRefreshCurrent(generation) then
      log(self, trigger, "Task-source evaluation skipped (superseded by a later event)")
      return
    end
    self.debounceStartedAt = nil
    if not self.canRun() then
      log(self, trigger, "Task-source evaluation skipped (automatic updates are off)")
      return
    end
    self.build(forceRebuild == true, trigger)
  end

  if type(self.after) ~= "function" or self.after(scheduledDelay, run) == false then
    run()
  end
  return "scheduled"
end

function Instance:CancelPendingRefresh(trigger)
  local pending = self.lifecycle:TakePendingRefresh()
  local cancelled = self.scheduledGeneration ~= nil or pending ~= nil
  self.scheduledGeneration = nil
  self.debounceStartedAt = nil
  if cancelled then
    self.lifecycle:InvalidateRefresh()
    log(self, trigger or "Route action reconciliation",
      "Pending source refresh cancelled after the route was updated in place.")
  end
  return cancelled
end

function Instance:OnEvent(eventName, forceRebuild, trigger, eventStateChanged,
    questDiff, decision)
  if type(decision) ~= "table" then
    local enabled = self.enabled()
    if type(self.policy.Decide) == "function" then
      decision = self.policy.Decide(eventName, enabled, eventStateChanged, questDiff)
    else
      decision = {
        needsEvaluation = self.policy.ShouldRefresh(
          eventName, enabled, eventStateChanged, questDiff),
      }
    end
  end
  if decision.needsEvaluation ~= true then
    return false
  end
  if not self.canRun() then
    log(self, trigger or eventName,
      "Task-source evaluation skipped (automatic updates are off)")
    return false
  end
  self:Schedule(forceRebuild, trigger or eventName)
  return true
end

function Instance:AfterBuild()
  local pending = self.lifecycle:TakePendingRefresh()
  if not pending then return false end
  if not self.canRun() then
    log(self, pending.trigger or "Automatic refresh",
      "Queued route refresh was not run (automatic updates are off)")
    return false
  end
  self:Schedule(pending.forceRebuild, pending.trigger)
  return true
end
