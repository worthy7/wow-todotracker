local ADDON, ToDo = ...
ToDo = ToDo or {}

local estimatesByTask = setmetatable({}, { __mode = "k" })
local TaskListEstimates = {}

function TaskListEstimates.Get(task, field)
  if type(task) ~= "table" then return nil end
  local estimate = estimatesByTask[task]
  if type(estimate) == "table" and estimate.fields[field] then
    return estimate.values[field]
  end
  return task[field]
end

function TaskListEstimates.GetCurrent(task, field)
  if type(task) ~= "table" then return nil end
  local ordering = type(ToDo.RouteAnalysis) == "table"
    and type(ToDo.RouteAnalysis.GetTaskListOrdering) == "function"
    and ToDo.RouteAnalysis.GetTaskListOrdering()
  if ToDo._taskListMode and ordering == "path" then
    if field == "point" then return task[field] end
    if field == "estimatedTravelSeconds" then
      local estimate = estimatesByTask[task]
      if type(estimate) == "table" and estimate.fields[field] then
        return estimate.values[field]
      end
      return nil
    end
    return TaskListEstimates.Get(task, field)
  end
  if ToDo._taskListMode then
    return TaskListEstimates.Get(task, field)
  end
  return task[field]
end

function TaskListEstimates.GetAll(task)
  if type(task) ~= "table" then return nil end
  local estimate = estimatesByTask[task]
  return type(estimate) == "table" and estimate.values or nil
end

function TaskListEstimates.Set(task, values)
  if type(task) ~= "table" or type(values) ~= "table" then return false end
  local estimate = estimatesByTask[task]
  if type(estimate) ~= "table" then
    estimate = { values = {}, fields = {} }
    estimatesByTask[task] = estimate
  end
  for field, value in pairs(values) do
    estimate.values[field] = value
    estimate.fields[field] = true
  end
  return true
end

function TaskListEstimates.Update(task, values, fields)
  if type(task) ~= "table" or type(values) ~= "table"
    or type(fields) ~= "table" then
    return false
  end
  local estimate = estimatesByTask[task]
  if type(estimate) ~= "table" then
    estimate = { values = {}, fields = {} }
    estimatesByTask[task] = estimate
  end
  for _, field in ipairs(fields) do
    estimate.values[field] = values[field]
    estimate.fields[field] = true
  end
  return true
end

function TaskListEstimates.Replace(task, values, fields)
  if type(task) ~= "table" or type(values) ~= "table" then return false end
  local estimate = { values = {}, fields = {} }
  for field, value in pairs(values) do
    estimate.values[field] = value
    estimate.fields[field] = true
  end
  for _, field in ipairs(fields or {}) do
    estimate.fields[field] = true
  end
  estimatesByTask[task] = estimate
  return true
end

function TaskListEstimates.Clear(task)
  if type(task) ~= "table" then return false end
  estimatesByTask[task] = nil
  return true
end

function TaskListEstimates.Reset()
  estimatesByTask = setmetatable({}, { __mode = "k" })
  ToDo._taskListQuestCompletionCache = nil
end

local function includeActivityTime()
  local analysis = ToDo.RouteAnalysis
  return type(analysis) ~= "table"
    or type(analysis.GetTaskListEstimateActivityTime) ~= "function"
    or analysis.GetTaskListEstimateActivityTime() ~= false
end

local function validPoint(point)
  return type(point) == "table" and type(point.c) == "number"
    and point.c == point.c and type(point.x) == "number"
    and point.x == point.x and type(point.y) == "number"
    and point.y == point.y
end

function TaskListEstimates.SaveQuestCompletionCache(
    sourceTasks, origin, travelTime, completionByQuest, completionRoutes)
  if type(sourceTasks) ~= "table" or not validPoint(origin)
    or type(travelTime) ~= "function" or type(completionByQuest) ~= "table" then
    ToDo._taskListQuestCompletionCache = nil
    return
  end
  local originSnapshot = {}
  for key, value in pairs(origin) do originSnapshot[key] = value end
  ToDo._taskListQuestCompletionCache = {
    sourceTasks = sourceTasks,
    origin = originSnapshot,
    travelTime = travelTime,
    includeActivityTime = includeActivityTime(),
    completionByQuest = completionByQuest,
    completionRoutes = type(completionRoutes) == "table" and completionRoutes or {},
  }
end

function TaskListEstimates.GetQuestCompletionCache(sourceTasks, travelTime)
  local cache = ToDo._taskListQuestCompletionCache
  if type(cache) ~= "table" or cache.sourceTasks ~= sourceTasks
    or cache.travelTime ~= travelTime
    or cache.includeActivityTime ~= includeActivityTime() then
    return nil
  end
  return cache
end

function TaskListEstimates.SameOrigin(cachedOrigin, origin)
  if type(cachedOrigin) ~= "table" or type(origin) ~= "table" then return false end
  for key, value in pairs(cachedOrigin) do
    if origin[key] ~= value then return false end
  end
  for key, value in pairs(origin) do
    if cachedOrigin[key] ~= value then return false end
  end
  return true
end

function TaskListEstimates.StopQuestCompletionJob()
  local job = ToDo._taskListQuestCompletionJob
  if type(job) ~= "table" then return end
  job.cancelRequested = true
  job.completed = true
  ToDo._taskListQuestCompletionJob = nil
end

function TaskListEstimates.StopRefresh()
  local state = ToDo._nearestTaskListState
  if type(state) ~= "table" then return end
  local job = state.estimateRefreshJob
  if job then
    job.cancelRequested = true
    job.completed = true
    state.estimateRefreshJob = nil
  end
  state.estimateRefreshScheduled = false
  state.estimateRefreshToken = (state.estimateRefreshToken or 0) + 1
  state.travelEstimateRetryScheduled = false
  state.travelEstimateRetryToken = (state.travelEstimateRetryToken or 0) + 1
  state.progressiveEstimateActive = false
  state.progressiveEstimateOrigins = nil
  state.progressiveEstimateSourceTasks = nil
  state.progressiveEstimateOrdering = nil
end

function TaskListEstimates.Run(job, worker, onComplete, onError, label)
  if type(job) ~= "table" or type(worker) ~= "thread"
    or type(onComplete) ~= "function" or type(onError) ~= "function"
    or type(ToDo.Ports) ~= "table" or type(ToDo.Ports.After) ~= "function" then
    return false, "The task-list estimate job inputs are unavailable."
  end
  local function resume()
    if job.completed then return end
    local success, first, second, third, fourth, fifth, sixth =
      coroutine.resume(worker, job.cancelRequested == true)
    if not success then
      onError(first)
    elseif coroutine.status(worker) == "dead" then
      onComplete(first, second, third, fourth, fifth, sixth)
    elseif not ToDo.Ports.After(0, resume, label) then
      onError("The client timer API is unavailable.")
    end
  end
  if not ToDo.Ports.After(0, resume, label) then
    onError("The client timer API is unavailable.")
    return false, "The client timer API is unavailable."
  end
  return true
end

ToDo.TaskListEstimates = TaskListEstimates
ToDo.SameTaskListOrigin = TaskListEstimates.SameOrigin
ToDo.SaveTaskListQuestCompletionCache = TaskListEstimates.SaveQuestCompletionCache
ToDo.GetTaskListQuestCompletionCache = TaskListEstimates.GetQuestCompletionCache
ToDo.StopTaskListQuestCompletionEstimate = TaskListEstimates.StopQuestCompletionJob
ToDo.StopNearestTaskListEstimateRefresh = TaskListEstimates.StopRefresh
