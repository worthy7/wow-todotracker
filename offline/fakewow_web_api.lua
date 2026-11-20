-- Stateless HTTP API around the planner service.
--
-- Every POST carries the TTFW state export it operates on and receives the
-- resulting state export back; the browser owns its own undo history. The
-- only server-side mutable slot is the single active plan-build job, which
-- the server loop advances between requests.
local API = {}

API.MAX_REQUEST_BYTES = 4 * 1024 * 1024
API.MAX_STATE_LENGTH = 2 * 1024 * 1024 + 8
API.MAX_ACTIONS = 500

local service = dofile((debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
  :match("^(.*)\\[^\\]+$") or "offline") .. "\\planner_service.lua")
local json = require("json")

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
    for _, setting in ipairs({
      { "questLevelGap", 0, 60, "Quest-level gap" },
      { "planningHorizonLevels", 1, 60, "Planning horizon" },
    }) do
      local entry = constraints[setting[1]]
      if entry ~= nil and (type(entry) ~= "number" or entry ~= math.floor(entry)
        or entry < setting[2] or entry > setting[3]) then
        badRequest(setting[4] .. " must be a whole number from "
          .. setting[2] .. " to " .. setting[3] .. ".")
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
  return status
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

  if not isObject(payload) then badRequest("Request body must be a JSON object.") end

  if path == "/api/plan/cancel" then
    if not job.active then
      return nil, { status = 404, error = "No plan build job is running." }
    end
    job.active.stepper.Cancel()
    job.active.cancelRequested = true
    job.active.status = "running"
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
    return { formatVersion = 1, job = jobStatus(job.active) }
  end

  requireNoActiveJob()

  if path == "/api/plan" then
    local state = validateState(payload)
    local settings = validateSettings(payload)
    local capture = payload.captureSearchTree or false
    if type(capture) ~= "boolean" then badRequest("Search-tree capture must be a boolean.") end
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
    })
    local record = {
      id = job.nextID,
      status = "running",
      progress = "Starting the plan build...",
      startedAt = os.clock(),
      stepper = stepper,
    }
    job.nextID = job.nextID + 1
    job.active = record
    job.latest = record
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
  local ok, result, errorResponse = pcall(execute, path, payload, runtime)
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
      job.active = nil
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
      job.active = nil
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
