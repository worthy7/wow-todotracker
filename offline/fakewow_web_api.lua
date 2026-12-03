-- Stateless HTTP API around the planner service.
--
-- Every POST carries the TTFW state export it operates on and receives the
-- resulting state export back; the browser owns its own undo history. The
-- only server-side mutable slot is the single active plan-build job, which
-- the server loop advances between requests. While it runs, independent
-- scenario requests use a separate runtime so they cannot reseed its state.
local API = {}

API.MAX_REQUEST_BYTES = 4 * 1024 * 1024
API.MAX_STATE_LENGTH = 2 * 1024 * 1024 + 8
API.MAX_ACTIONS = 500

local service = dofile((debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
  :match("^(.*)\\[^\\]+$") or "offline") .. "\\planner_service.lua")
local json = require("json")
local MAX_SEARCH_EVENTS = 20000
local MAX_SEARCH_EVENT_BATCH = 1000

local function badRequest(message)
  error({ status = 400, message = message }, 0)
end

local function conflict(message)
  error({ status = 409, message = message }, 0)
end

local function isArray(value)
  return type(value) == "table" and json.util.IsArray(value) == true
end

local function isObject(value)
  return type(value) == "table" and not isArray(value)
end

local function validateGoalFilters(value)
  if value == nil then return nil end
  if not isObject(value) then badRequest("Goal filters must be a JSON object.") end
  for key, enabled in pairs(value) do
    if not service.GOAL_FILTER_IDS[key] or type(enabled) ~= "boolean" then
      badRequest("Goal filters must contain known IDs with boolean values.")
    end
  end
  return value
end

local function validateGoalIDs(value, required)
  if value == nil and not required then return nil end
  if not isArray(value) then badRequest("Goal IDs must be an array of non-empty strings.") end
  for _, goalID in ipairs(value) do
    if type(goalID) ~= "string" or goalID:match("^%s*$") then
      badRequest("Goal IDs must be an array of non-empty strings.")
    end
  end
  return value
end

local function validateCandidatePrefix(value)
  if value == nil then return json.util.InitArray({}) end
  if not isArray(value) then badRequest("Candidate prefix must be a JSON array.") end
  if #value > API.MAX_ACTIONS then
    badRequest("At most 500 candidate choices may be replayed at once.")
  end
  for index, choice in ipairs(value) do
    if not isObject(choice) or type(choice.routeKey) ~= "string"
      or choice.routeKey:match("^%s*$") or type(choice.hearthstone) ~= "boolean" then
      badRequest("Candidate choice " .. index
        .. " needs a route key and boolean hearthstone.")
    end
  end
  return value
end

local function validateState(value)
  local state = value.state
  if type(state) ~= "string" then
    badRequest("Choose or paste a TTFW1/TTFW2 FakeWoW state export.")
  end
  state = state:match("^%s*(.-)%s*$")
  if not state:match("^TTFW[12]:") then
    badRequest("Choose or paste a TTFW1/TTFW2 FakeWoW state export.")
  end
  if #state > API.MAX_STATE_LENGTH then
    badRequest("FakeWoW state export exceeds the 2 MB size limit.")
  end
  return state
end

local function validateSettings(value)
  local settings = value.settings
  if settings ~= nil and not isObject(settings) then
    badRequest("Planner settings override must be a JSON object.")
  end
  if settings and settings.constraints ~= nil then
    local constraints = settings.constraints
    if not isObject(constraints) then
      badRequest("Planner path constraints must be a JSON object.")
    end
    local planningHorizon = constraints.planningHorizonLevels
    if planningHorizon ~= nil
      and (type(planningHorizon) ~= "number"
        or planningHorizon ~= math.floor(planningHorizon)
        or planningHorizon < -5 or planningHorizon > 5) then
      badRequest("Planning horizon must be a whole number from -5 to 5.")
    end
    local minimumQuestXP = constraints.minimumQuestXPPercent
    if minimumQuestXP ~= nil then
      local valid = type(minimumQuestXP) == "number"
        and minimumQuestXP == math.floor(minimumQuestXP)
        and (minimumQuestXP == 0 or minimumQuestXP == 10
          or minimumQuestXP == 20 or minimumQuestXP == 40
          or minimumQuestXP == 60 or minimumQuestXP == 80
          or minimumQuestXP == 100)
      if not valid then
        badRequest("Minimum quest XP must be one of: 0, 10, 20, 40, 60, 80, or 100 percent.")
      end
    end
  end
  return settings
end

local function validateRequest(value)
  if not isObject(value) then badRequest("Request body must be a JSON object.") end
  local state = validateState(value)
  local actions = value.actions
  if actions == nil then actions = json.util.InitArray({}) end
  if not isArray(actions) then badRequest("Actions must be a JSON array.") end
  if #actions > API.MAX_ACTIONS then
    badRequest("At most 500 actions may be replayed at once.")
  end
  for index, action in ipairs(actions) do
    if not isObject(action) or type(action.type) ~= "string" then
      badRequest("Action " .. index .. " must be an object with a string type.")
    end
  end
  return state, actions, validateSettings(value)
end

-- Single plan-build job slot. The web server advances it between requests.
local job = {
  nextID = 1,
  active = nil,
  latest = nil,
  interactionRuntime = nil,
}

local function jobStatus(record)
  local now = record.status == "paused" and record.pausedAt
    or record.finishedAt or os.clock()
  local status = {
    id = record.id,
    status = record.status,
    progress = record.progress,
    elapsedSeconds = math.max(0,
      now - record.startedAt - (record.pausedSeconds or 0)),
  }
  if record.status == "done" then status.planSnapshot = record.snapshot end
  if record.error then status.error = record.error end
  status.latestEventSequence = record.nextEventSequence or 0
  return status
end

local function appendSearchEvent(record, event)
  if type(event) ~= "table" then return end
  if event.type == "mapLocations" then
    if event.reset or not record.map then
      record.map = { tasks = {}, origin = event.origin, hearthstone = event.hearthstone }
      record.mapIndex = {}
    end
    for _, task in ipairs(event.tasks or {}) do
      local key = type(task.routeKey) == "string" and task.routeKey
        or ("anonymous:" .. tostring(#record.map.tasks + 1))
      local entry = record.mapIndex[key]
      if not entry then
        entry = { task = { routeKey = task.routeKey, task = task.task, kind = task.kind,
          questID = task.questID, objectiveText = task.objectiveText,
          targetName = task.targetName, progressText = task.progressText,
          points = {}, noLocation = task.noLocation }, seen = {} }
        record.mapIndex[key] = entry
        record.map.tasks[#record.map.tasks + 1] = entry.task
      end
      for _, field in ipairs({ "task", "kind", "questID", "objectiveText", "targetName", "progressText" }) do
        if entry.task[field] == nil then entry.task[field] = task[field] end
      end
      for _, point in ipairs(task.points or {}) do
        local pointKey = tostring(point.c) .. ":" .. tostring(point.x) .. ":" .. tostring(point.y)
        local existing = entry.seen[pointKey]
        if not existing then
          entry.seen[pointKey] = point
          entry.task.points[#entry.task.points + 1] = point
        elseif existing.targetName == nil then
          existing.targetName = point.targetName
        end
      end
    end
    record.mapRevision = (record.mapRevision or 0) + 1
    return
  end
  local sequence = (record.nextEventSequence or 0) + 1
  record.nextEventSequence = sequence
  event = {
    sequence = sequence,
    type = event.type,
    status = event.status,
    error = event.error,
    expandedStates = event.expandedStates,
    path = event.path,
    currentBranchDepth = event.currentBranchDepth,
    currentBranchTaskCount = event.currentBranchTaskCount,
    bestEstimatedSeconds = event.bestEstimatedSeconds,
    memoizedStates = event.memoizedStates,
    memoizedStatePrunes = event.memoizedStatePrunes,
    lowerBoundPrunes = event.lowerBoundPrunes,
    incumbentBranchPrunes = event.incumbentBranchPrunes,
  }
  if event.type == "incumbent" then
    record.bestEvent = event
    record.mapRevision = (record.mapRevision or 0) + 1
  end
  local slot = (sequence - 1) % MAX_SEARCH_EVENTS + 1
  record.searchEvents[slot] = event
  record.droppedThroughSequence = math.max(0, sequence - MAX_SEARCH_EVENTS)
end

local function requireNoActiveJob()
  if job.active then
    conflict("A plan build job is active; resume it or wait for it to finish.")
  end
end

local function execute(path, payload, runtime)
  if path == "/api/plan/job" then
    local record = job.active or job.latest
    if not record then
      return nil, { status = 404, error = "No plan build job exists." }
    end
    return { formatVersion = 1, job = jobStatus(record) }
  end

  if path == "/api/plan/events" then
    local after = isObject(payload) and payload.after or 0
    if type(after) ~= "number" or after < 0 or after ~= math.floor(after) then
      badRequest("Search event cursor must be a non-negative integer.")
    end
    local record = job.active or job.latest
    if not record then
      return {
        formatVersion = 1,
        jobID = nil,
        status = "idle",
        events = {},
        latestSequence = 0,
        droppedThroughSequence = 0,
      }
    end
    local events = {}
    local first = math.max(after + 1, (record.droppedThroughSequence or 0) + 1)
    local last = math.min(record.nextEventSequence or 0,
      first + MAX_SEARCH_EVENT_BATCH - 1)
    for sequence = first, last do
      local slot = (sequence - 1) % MAX_SEARCH_EVENTS + 1
      local event = record.searchEvents[slot]
      if event and event.sequence == sequence then
        events[#events + 1] = event
      end
    end
    local goalSearch = record.snapshot and record.snapshot.summary
      and record.snapshot.summary.goalSearch
    local exact
    if type(goalSearch) == "table" then exact = goalSearch.exact end
    return {
      formatVersion = 1,
      jobID = record.id,
      status = record.status,
      exact = exact,
      captureSearchEvents = record.captureSearchEvents,
      events = events,
      latestSequence = record.nextEventSequence or 0,
      droppedThroughSequence = record.droppedThroughSequence or 0,
      mapRevision = record.mapRevision or 0,
    }
  end

  if path == "/api/world-geometry" then
    local maps = runtime:get_world_geometry()
    if type(maps) ~= "table" then error("World geometry is unavailable.", 0) end
    return { status = "ready", maps = maps }
  end

  if path == "/api/plan/map" then
    local record = job.active or job.latest
    if not record then return { jobID = nil, status = "idle" } end
    if not record.map then return { jobID = record.id, status = "waiting" } end
    local maps = runtime:get_world_geometry()
    if not maps then return { jobID = record.id, status = "waiting" } end
    return { jobID = record.id, status = "ready", revision = record.mapRevision,
      maps = maps, tasks = record.map.tasks, origin = record.map.origin,
      hearthstone = record.map.hearthstone, bestPath = record.bestEvent and record.bestEvent.path }
  end

  if not isObject(payload) then badRequest("Request body must be a JSON object.") end

  if path == "/api/world" then
    local minLevel, maxLevel = payload.minLevel, payload.maxLevel
    if type(minLevel) ~= "number" or type(maxLevel) ~= "number"
      or minLevel ~= math.floor(minLevel) or maxLevel ~= math.floor(maxLevel)
      or minLevel < 1 or maxLevel > 100 or minLevel > maxLevel then
      badRequest("Quest level range must be whole numbers from 1 to 100, lowest first.")
    end
    if type(payload.includeUnknown) ~= "boolean" then
      badRequest("includeUnknown must be a boolean.")
    end
    if payload.includePvP ~= nil and type(payload.includePvP) ~= "boolean" then
      badRequest("includePvP must be a boolean.")
    end
    if payload.state ~= nil and not isObject(payload.state) then
      badRequest("state must be a JSON object.")
    end
    return runtime:get_world_catalog(minLevel, maxLevel, payload.includeUnknown,
      payload.includePvP == true, payload.state)
  end

  if path == "/api/plan/cancel" then
    if not job.active then
      return nil, { status = 404, error = "No plan build job is running." }
    end
    job.active.stepper.Cancel()
    job.active.cancelRequested = true
    job.active.status = "running"
    appendSearchEvent(job.active, { type = "cancelRequested" })
    return { formatVersion = 1, job = jobStatus(job.active) }
  end
  if path == "/api/plan/finish" then
    if not job.active then
      return nil, { status = 404, error = "No plan build job is running." }
    end
    job.active.stepper.Finish()
    if job.active.status == "paused" then
      job.active.pausedSeconds = (job.active.pausedSeconds or 0)
        + os.clock() - job.active.pausedAt
      job.active.pausedAt = nil
    end
    job.active.status = "running"
    job.active.progress = "Finishing the best route found..."
    appendSearchEvent(job.active, { type = "finishRequested" })
    return { formatVersion = 1, job = jobStatus(job.active) }
  end
  if path == "/api/plan/pause" then
    if not job.active then
      return nil, { status = 404, error = "No plan build job is running." }
    end
    if job.active.status == "paused" then
      return { formatVersion = 1, job = jobStatus(job.active) }
    end
    if job.active.status ~= "running" then
      conflict("The plan build job is not running and cannot be paused.")
    end
    job.active.status = "paused"
    job.active.pausedAt = os.clock()
    job.active.progress = "Plan build paused."
    appendSearchEvent(job.active, { type = "paused" })
    return { formatVersion = 1, job = jobStatus(job.active) }
  end
  if path == "/api/plan/resume" then
    if not job.active then
      return nil, { status = 404, error = "No plan build job is running." }
    end
    if job.active.status == "running" then
      return { formatVersion = 1, job = jobStatus(job.active) }
    end
    if job.active.status ~= "paused" then
      conflict("The plan build job is not paused and cannot be resumed.")
    end
    job.active.pausedSeconds = (job.active.pausedSeconds or 0)
      + os.clock() - job.active.pausedAt
    job.active.pausedAt = nil
    job.active.status = "running"
    job.active.progress = "Resuming plan build..."
    appendSearchEvent(job.active, { type = "resumed" })
    return { formatVersion = 1, job = jobStatus(job.active) }
  end

  if path == "/api/plan" then
    requireNoActiveJob()
    local state = validateState(payload)
    local settings = validateSettings(payload)
    local capture = payload.captureSearchTree or false
    if type(capture) ~= "boolean" then badRequest("Search-tree capture must be a boolean.") end
    local captureEvents = payload.captureSearchEvents or false
    if type(captureEvents) ~= "boolean" then
      badRequest("Search-event capture must be a boolean.")
    end
    local searchAlgorithm = payload.searchAlgorithm or "depthFirst"
    if searchAlgorithm ~= "depthFirst" and searchAlgorithm ~= "aStar"
      and searchAlgorithm ~= "dijkstra" then
      badRequest("Search algorithm must be depthFirst, aStar, or dijkstra.")
    end
    local searchOrder = payload.searchOrder or "nearest"
    if searchOrder ~= "nearest" and searchOrder ~= "input" then
      badRequest("Candidate order must be nearest or input.")
    end
    local seedWithGreedy = payload.seedWithGreedy
    if seedWithGreedy == nil then seedWithGreedy = searchAlgorithm == "aStar" end
    if type(seedWithGreedy) ~= "boolean" then
      badRequest("Greedy seeding must be a boolean.")
    end
    local readyQuestDelayPenaltyWeight = payload.readyQuestDelayPenaltyWeight
    if readyQuestDelayPenaltyWeight == nil then readyQuestDelayPenaltyWeight = 0 end
    if type(readyQuestDelayPenaltyWeight) ~= "number"
      or readyQuestDelayPenaltyWeight ~= readyQuestDelayPenaltyWeight
      or readyQuestDelayPenaltyWeight == math.huge
      or readyQuestDelayPenaltyWeight < 0 or readyQuestDelayPenaltyWeight > 1 then
      badRequest("Ready-quest delay penalty must be between 0 and 1.")
    end
    local minimumImprovementSeconds = payload.minimumImprovementSeconds
    if minimumImprovementSeconds == nil then minimumImprovementSeconds = 0 end
    if type(minimumImprovementSeconds) ~= "number"
      or minimumImprovementSeconds ~= minimumImprovementSeconds
      or minimumImprovementSeconds == math.huge or minimumImprovementSeconds < 0 then
      badRequest("Minimum improvement must be a non-negative number of seconds.")
    end
    local limit = payload.maxExpansions
    if limit ~= nil and (type(limit) ~= "number" or limit ~= math.floor(limit)
      or limit < 1 or limit > 1000000) then
      badRequest("The diagnostic expansion limit must be a whole number from 1 to 1,000,000.")
    end
    if limit ~= nil and not capture then
      badRequest("An expansion limit requires search-tree capture.")
    end
    local stepper = runtime:begin_plan(state, {
      settings = settings,
      captureSearchTree = capture,
      maxExpansions = limit,
      searchAlgorithm = searchAlgorithm,
      searchOrder = searchOrder,
      seedWithGreedy = seedWithGreedy,
      readyQuestDelayPenaltyWeight = readyQuestDelayPenaltyWeight,
      minimumImprovementSeconds = minimumImprovementSeconds,
      onSearchEvent = captureEvents and function(event)
        appendSearchEvent(job.active or job.latest, event)
      end or nil,
    })
    local record = {
      id = job.nextID,
      status = "running",
      progress = "Starting the plan build...",
      captureSearchEvents = captureEvents,
      startedAt = os.clock(),
      stepper = stepper,
      searchEvents = {},
      nextEventSequence = 0,
      droppedThroughSequence = 0,
    }
    job.nextID = job.nextID + 1
    job.active = record
    job.latest = record
    appendSearchEvent(record, { type = "started" })
    return { formatVersion = 1, job = jobStatus(record) }
  end

  local state, actions, settings = validateRequest(payload)
  local filters = validateGoalFilters(payload.goalFilters)
  local goalIDs = validateGoalIDs(payload.goalIDs, path == "/api/objectives")

  if path == "/api/state" then
    local snapshot = runtime:get_state(state, {
      settings = settings,
      actions = actions,
    })
    return {
      formatVersion = 1,
      stateSnapshot = service.StateSnapshot(snapshot),
      simulation = snapshot.simulation,
    }
  elseif path == "/api/goals" then
    local snapshot = runtime:get_goals(state, {
      settings = settings,
      goalFilters = filters,
    })
    return {
      formatVersion = 1,
      stateSnapshot = service.StateSnapshot(snapshot),
      goalSnapshot = snapshot,
    }
  elseif path == "/api/objectives" then
    local snapshot = runtime:get_objectives(state, goalIDs, {
      settings = settings,
      goalFilters = filters,
    })
    return {
      formatVersion = 1,
      stateSnapshot = service.StateSnapshot(snapshot),
      objectiveSnapshot = snapshot,
    }
  elseif path == "/api/tasks" then
    local snapshot = runtime:get_tasks(state, {
      settings = settings,
      goalFilters = filters,
      goalIDs = goalIDs,
    })
    return {
      formatVersion = 1,
      stateSnapshot = service.StateSnapshot(snapshot),
      taskSnapshot = snapshot,
    }
  elseif path == "/api/task/apply" then
    if type(payload.taskID) ~= "string" or payload.taskID:match("^%s*$") then
      badRequest("A task ID is required.")
    end
    local applied = runtime:apply_task(state, payload.taskID, {
      settings = settings,
      goalFilters = filters,
      goalIDs = goalIDs,
    })
    local newState = applied.stateExport
    local goals = runtime:get_goals(newState, {
      settings = settings,
      goalFilters = filters,
    })
    local goalList = {}
    for index, goal in ipairs(goals.goals) do goalList[index] = goal.id end
    return {
      formatVersion = 1,
      applied = applied,
      stateSnapshot = service.StateSnapshot(applied),
      goalSnapshot = goals,
      objectiveSnapshot = runtime:get_objectives(newState, goalList, {
        settings = settings,
        goalFilters = filters,
      }),
      taskSnapshot = runtime:get_tasks(newState, {
        settings = settings,
        goalFilters = filters,
        goalIDs = goalIDs,
      }),
    }
  elseif path == "/api/candidates" then
    local prefix = validateCandidatePrefix(payload.prefix)
    local preview = runtime:get_candidates(state, {
      settings = settings,
      prefix = prefix,
    })
    local candidateState = preview.stateSnapshot
    preview.stateSnapshot = nil
    return {
      formatVersion = 1,
      stateSnapshot = service.StateSnapshot(candidateState),
      candidatePreview = preview,
    }
  elseif path == "/api/candidate/apply" then
    if type(payload.routeKey) ~= "string" or payload.routeKey:match("^%s*$") then
      badRequest("A candidate route key is required.")
    end
    if type(payload.hearthstone) ~= "boolean" then
      badRequest("Candidate hearthstone choice must be a boolean.")
    end
    local prefix = validateCandidatePrefix(payload.prefix)
    local applied = runtime:apply_candidate(state, payload.routeKey,
      payload.hearthstone, { settings = settings, prefix = prefix })
    return {
      formatVersion = 1,
      applied = applied.task,
      stateSnapshot = service.StateSnapshot(applied),
      actions = applied.actions or {},
      candidate = applied.candidate,
    }
  end

  return nil, { status = 404, error = "Not found." }
end

function API.ValidateRequest(value)
  return validateRequest(value)
end

function API.Handle(path, payload, runtime)
  local requestRuntime = runtime
  if job.active and path ~= "/api/plan" and path ~= "/api/plan/job"
    and path ~= "/api/plan/events" and path ~= "/api/plan/map"
    and path ~= "/api/world-geometry" and path ~= "/api/plan/cancel"
    and path ~= "/api/plan/pause" and path ~= "/api/plan/resume"
    and path ~= "/api/plan/finish" then
    if not job.interactionRuntime then
      job.interactionRuntime = service.NewRuntime()
    end
    requestRuntime = job.interactionRuntime
  end
  local ok, result, errorResponse = pcall(execute, path, payload, requestRuntime)
  if ok then
    if result then return 200, result end
    return errorResponse.status, errorResponse
  end
  if type(result) == "table" and result.status then
    return result.status, { error = result.message }
  end
  return 500, { error = tostring(result) }
end

function API.HasActiveJob()
  return job.active ~= nil
end

-- Advances the active plan job for roughly sliceSeconds. The server calls
-- this between requests so polling stays responsive during long builds.
function API.StepJob(sliceSeconds)
  local record = job.active
  if not record or record.status ~= "running" then return end
  local deadline = os.clock() + (sliceSeconds or 0.1)
  while true do
    local ok, result = pcall(record.stepper.Step)
    if not ok then
      record.status = "failed"
      record.error = tostring(result)
      record.finishedAt = os.clock()
      appendSearchEvent(record, { type = "finished", status = "failed" })
      job.active = nil
      job.interactionRuntime = nil
      return
    end
    if result.done then
      record.finishedAt = os.clock()
      if result.snapshot then
        record.status = "done"
        record.snapshot = result.snapshot
        record.progress = "Plan build complete."
      elseif result.cancelled or record.cancelRequested then
        record.status = "cancelled"
        record.progress = "Plan build cancelled."
      else
        record.status = "failed"
        record.error = result.error or "The plan build failed."
      end
      appendSearchEvent(record, {
        type = "finished",
        status = record.status,
        error = record.error,
      })
      job.active = nil
      job.interactionRuntime = nil
      return
    end
    if result.progress then record.progress = result.progress end
    if os.clock() >= deadline then return end
  end
end

function API.GetStates()
  local states = service.LoadNamedStates()
  local result = {}
  for name, state in pairs(states) do
    result[#result + 1] = { name = name, export = state }
  end
  table.sort(result, function(left, right) return left.name < right.name end)
  return { states = result }
end

function API.IsArray(value)
  return isArray(value)
end

function API.NewRuntime()
  return service.NewRuntime()
end

return API
