local _, ToDo = ...
ToDo = ToDo or {}

local Runner = {}
ToDo.RouteBuildRunner = Runner

function Runner.Start(options)
  options = type(options) == "table" and options or {}
  assert(type(options.frame) == "table", "route build frame is required")
  assert(type(options.worker) == "thread", "route build worker is required")
  assert(type(options.state) == "table", "route build runner state is required")
  assert(type(options.lifecycle) == "table"
    and type(options.lifecycle.ResumeBuild) == "function",
    "route build lifecycle is required")
  assert(type(options.finish) == "function", "route build finish callback is required")
  assert(type(options.setStatus) == "function", "route status callback is required")
  assert(type(options.render) == "function", "route render callback is required")
  assert(type(options.after) == "function", "route timer callback is required")
  assert(type(options.inCombat) == "function", "combat-state reader is required")
  assert(type(options.nowMilliseconds) == "function", "route clock is required")
  assert(type(options.delaySeconds) == "function", "route delay reader is required")
  assert(type(options.log) == "function", "route build logger is required")

  local frame = options.frame
  local worker = options.worker
  local state = options.state
  local resume

  local function scheduleResume(delay)
    state.resumeGeneration = state.resumeGeneration + 1
    local generation = state.resumeGeneration
    local function callback()
      if generation ~= state.resumeGeneration or state.buildFinished then return end
      resume()
    end
    if not options.after(delay, callback) then
      callback()
    end
  end

  resume = function()
    if state.buildFinished or state.resumeInProgress then return end
    if coroutine.status(worker) == "dead" then return end
    state.resumeGeneration = state.resumeGeneration + 1
    state.resumeInProgress = true
    if frame.routeBuildPauseRequested then
      frame.routeBuildPauseRequested = false
      frame.routeBuildPaused = true
      frame.routeBuildPausedAt = options.nowMilliseconds()
      options.setStatus("Route build paused. The best route is preserved.")
      options.render()
      state.resumeInProgress = false
      return
    end
    if frame.routeBuildPaused then
      state.resumeInProgress = false
      return
    end
    if options.inCombat() then
      frame.routeBuildPausedForCombat = true
      options.setStatus("Route rebuild paused until combat ends.")
      state.resumeInProgress = false
      return
    end
    options.lifecycle:ResumeBuild()
    frame.routeBuildPausedForCombat = nil
    local resumeStartedAt = options.nowMilliseconds()
    frame.routeBuildSliceStartedAt = resumeStartedAt
    local timing = frame.goalSearchTiming
    if timing then
      if timing.yieldedAt then
        timing.waitMs = timing.waitMs + math.max(0, resumeStartedAt - timing.yieldedAt)
      end
      timing.sliceStartedAt = resumeStartedAt
    end
    local ok, result = coroutine.resume(worker)
    local resumedUntil = options.nowMilliseconds()
    timing = frame.goalSearchTiming
    if timing then
      local sliceMs = math.max(0, (timing.finishedAt or resumedUntil)
        - math.max(resumeStartedAt, timing.startedAt))
      timing.activeMs = timing.activeMs + sliceMs
      timing.maxSliceMs = math.max(timing.maxSliceMs, sliceMs)
      local finished = timing.finishedAt or not ok or coroutine.status(worker) == "dead"
      if not finished then
        timing.yields = timing.yields + 1
        timing.yieldedAt = resumedUntil
      end
      if finished or resumedUntil - timing.lastReportAt >= 10000 then
        options.log("Goal search timing", string.format(
          "%s: states=%d; active=%.0f ms (search/other=%.0f ms, publication=%.0f ms in %d); wait=%.0f ms; yields=%d; max slice=%.0f ms%s.",
          finished and "Final" or "Progress", timing.expandedStates,
          timing.activeMs, math.max(0, timing.activeMs - timing.publishMs),
          timing.publishMs, timing.publications, timing.waitMs, timing.yields,
          timing.maxSliceMs, finished and (timing.outcomeSummary or "") or ""))
        timing.lastReportAt = resumedUntil
      end
      if finished then frame.goalSearchTiming = nil end
    end
    state.resumeInProgress = false
    if not ok then
      if result == options.cancelledToken then
        options.finish(true, "cancelled")
      else
        options.finish(false, result)
      end
    elseif coroutine.status(worker) == "dead" then
      options.finish(true, result)
    else
      scheduleResume(options.delaySeconds())
    end
  end

  frame.routeBuildResume = resume
  frame.routeBuildReschedule = function()
    if state.buildFinished or state.resumeInProgress or frame.routeBuildPaused
      or frame.routeBuildPauseRequested then
      return
    end
    scheduleResume(options.delaySeconds())
  end
  scheduleResume(0)
end

return Runner
