-- Stateless planner service around the shared Lua core.
--
-- Every operation takes a TTFW state export and returns results that include
-- the resulting state export. The service holds no session, task history, or
-- undo stack. A Runtime is a performance cache only: it loads QuestieDB and
-- MapWise master data once and re-seeds the FakeWoW player state whenever a
-- request's state export or settings differ from the previously seeded ones.
local Service = {}

Service.GOAL_FILTER_IDS = {
  quests = true,
  turnIns = true,
  availableQuests = true,
  availableQuestNPC = true,
  availableQuestMobDrops = true,
  availableQuestOther = true,
  pvpQuests = true,
  includeDungeons = true,
  bookQuests = true,
  classSkills = true,
}

local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local offlineDir = source:match("^(.*)\\[^\\]+$") or "offline"
local addonDir = offlineDir:match("^(.*)\\[^\\]+$") or "."
local addonsDir = addonDir .. "\\.."
local questieDBDir = addonsDir .. "\\QuestieDB"
local mapwiseDir = addonsDir .. "\\MapWise"
local questieDir = addonsDir .. "\\Questie"
local support = dofile(offlineDir .. "\\questie_db_support.lua")
local routeStateDeltas = dofile(offlineDir .. "\\route_state_deltas.lua")

local function fail(message)
  error(message, 0)
end

local function validateStateExport(stateExport)
  if type(stateExport) ~= "string" or stateExport:match("^%s*$") then
    fail("FakeWoW state export must be a non-empty string.")
  end
  stateExport = stateExport:match("^%s*(.-)%s*$")
  if not stateExport:match("^TTFW[12]:") then
    fail("FakeWoW state export must use the TTFW1 or TTFW2 format.")
  end
  return stateExport
end

local function validateSettings(settings)
  if settings ~= nil and type(settings) ~= "table" then
    fail("Planner settings must be a JSON object.")
  end
  return settings
end

local function validateActions(actions)
  actions = actions or {}
  if type(actions) ~= "table" then fail("Simulation actions must be a JSON array.") end
  for index, action in ipairs(actions) do
    if type(action) ~= "table" or type(action.type) ~= "string" then
      fail("Simulation action " .. index .. " must have a string type.")
    end
  end
  return actions
end

local function validateCandidatePrefix(candidatePrefix)
  if candidatePrefix == nil then return {} end
  if type(candidatePrefix) ~= "table" then fail("Candidate prefix must be a JSON array.") end
  for index, choice in ipairs(candidatePrefix) do
    if type(choice) ~= "table" or type(choice.routeKey) ~= "string"
      or choice.routeKey == "" or type(choice.hearthstone) ~= "boolean" then
      fail("Candidate prefix choice " .. index
        .. " needs a route key and boolean hearthstone.")
    end
  end
  return candidatePrefix
end

local function validateGoalFilters(filters)
  if filters == nil then return nil end
  if type(filters) ~= "table" then fail("Goal filters must be a JSON object.") end
  for key, enabled in pairs(filters) do
    if not Service.GOAL_FILTER_IDS[key] or type(enabled) ~= "boolean" then
      fail("Goal filters must contain known IDs with boolean values.")
    end
  end
  return filters
end

local function validateGoalIDs(goalIDs, required)
  if goalIDs == nil then
    if required then fail("Goal IDs must be an array of non-empty strings.") end
    return nil
  end
  if type(goalIDs) ~= "table" then fail("Goal IDs must be an array of non-empty strings.") end
  for _, goalID in ipairs(goalIDs) do
    if type(goalID) ~= "string" or goalID:match("^%s*$") then
      fail("Goal IDs must be an array of non-empty strings.")
    end
  end
  return goalIDs
end

local function isArray(value)
  if type(value) ~= "table" then return false end
  local count, maximum = 0, 0
  for key in pairs(value) do
    if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
      return false
    end
    count = count + 1
    if key > maximum then maximum = key end
  end
  return count == maximum
end

local function stateSnapshot(value)
  if type(value) ~= "table" or type(value.state) ~= "table"
    or type(value.stateExport) ~= "string" then
    fail("The FakeWoW API returned an invalid state snapshot.")
  end
  return {
    state = value.state,
    stateExport = value.stateExport,
    questLog = value.questLog,
    itemNames = value.itemNames,
  }
end

-- Deterministic settings fingerprint so a request with identical settings can
-- reuse the seeded runtime state.
local function settingsKey(value, seen)
  if type(value) ~= "table" then
    return type(value) .. ":" .. tostring(value)
  end
  seen = seen or {}
  if seen[value] then fail("Planner settings must not contain cycles.") end
  seen[value] = true
  local keys = {}
  for key in pairs(value) do keys[#keys + 1] = tostring(key) end
  table.sort(keys)
  local parts = {}
  for _, key in ipairs(keys) do
    local entry = value[key]
    if entry == nil then entry = value[tonumber(key)] end
    parts[#parts + 1] = key .. "=" .. settingsKey(entry, seen)
  end
  seen[value] = nil
  return "{" .. table.concat(parts, ",") .. "}"
end

local function readNamedStates()
  local path = offlineDir .. "\\states.json"
  local file, openError = io.open(path, "rb")
  if not file then fail("Could not read named FakeWoW states: " .. tostring(openError)) end
  local contents = file:read("*a")
  file:close()
  local json = require("json")
  local ok, states = pcall(json.decode, contents)
  if not ok then fail("Named FakeWoW states are invalid JSON: " .. tostring(states)) end
  if type(states) ~= "table" then fail("Named FakeWoW states must be a JSON object.") end
  for name, state in pairs(states) do
    if type(name) ~= "string" or type(state) ~= "string" then
      fail("Named FakeWoW states must contain string names and exports.")
    end
  end
  return states
end

local function newEnvironment(fields)
  local environment = setmetatable({}, { __index = _G })
  environment._G = environment
  environment.OFFLINE_DIR = offlineDir
  environment.ADDON_DIR = addonDir
  environment.QUESTIE_DB_DIR = questieDBDir
  environment.MAPWISE_DIR = mapwiseDir
  environment.ONEFORALL_DIR = addonsDir .. "\\OneForAll"
  for key, value in pairs(fields or {}) do
    environment[key] = value
  end
  local chunk, loadError = loadfile(offlineDir .. "\\planner_harness.lua")
  if not chunk then fail("Could not load planner harness: " .. tostring(loadError)) end
  setfenv(chunk, environment)
  local ok, result = pcall(chunk)
  if not ok then fail("Could not initialize the FakeWoW runtime: " .. tostring(result)) end
  return environment
end

-- Replays raw simulation actions on a fake client without loading master
-- data. Cheap and fully stateless.
function Service.PreviewActions(stateExport, actions)
  stateExport = validateStateExport(stateExport)
  actions = validateActions(actions)
  local environment = newEnvironment({
    ROUTE_PREVIEW_ONLY = true,
    ROUTE_STATE_EXPORT = stateExport,
    ROUTE_ACTIONS = actions,
  })
  local session = environment.ROUTE_ANALYSIS_SESSION
  if type(session) ~= "table" then
    fail("Lua did not initialize the FakeWoW preview session.")
  end
  local decodedState = session.GetInputState()
  local simulation = session.GetActionTrace()
  return {
    formatVersion = 1,
    input = {
      format = stateExport:match("^(TTFW[12]):"),
      state = decodedState,
    },
    simulation = simulation,
    finalState = session.GetState(),
    stateSnapshot = stateSnapshot(session.GetStateSnapshot()),
    summary = { status = "preview", actionCount = #simulation },
  }
end

local Runtime = {}
Runtime.__index = Runtime

function Runtime:_ensureEnvironment()
  if self._runtime then return end
  local questieToc = questieDBDir .. "\\QuestieDB_Forever.toc"
  local mapwiseToc = mapwiseDir .. "\\MapWise.toc"
  local questieFile = io.open(questieToc, "r")
  if not questieFile then
    fail("QuestieDB data is unavailable: " .. questieToc)
  end
  questieFile:close()
  local mapwiseFile = io.open(mapwiseToc, "r")
  if not mapwiseFile then
    fail("MapWise data is unavailable: " .. mapwiseDir)
  end
  mapwiseFile:close()

  local metadata = support.ReadMetadata(questieToc)
  local libDeflatePath = questieDir .. "\\Libs\\LibDeflate\\LibDeflate.lua"
  local libDeflate = support.LoadLibDeflate(libDeflatePath)
  local environment = newEnvironment({
    QUESTIE_DB_METADATA = metadata,
    questie_db_decode_base64 = support.DecodeBase64,
    questie_db_decompress = function(value, method)
      return support.Decompress(libDeflate, value, method)
    end,
    questie_db_deserialize = support.DeserializeCBOR,
  })
  if type(environment.ROUTE_RUNTIME) ~= "table" then
    fail("Lua did not initialize the FakeWoW runtime.")
  end
  self._environment = environment
  self._runtime = environment.ROUTE_RUNTIME
end

function Runtime:_requireIdle()
  if self._activeBuild then
    fail("A plan build job is running; wait for it or cancel it first.")
  end
end

function Runtime:get_world_catalog(
    minLevel, maxLevel, includeUnknown, includePvP, state, useSharedQuestPlan)
  self:_requireIdle()
  self:_ensureEnvironment()
  return self._runtime.WorldCatalog(
    minLevel, maxLevel, includeUnknown, includePvP, false, state,
    useSharedQuestPlan)
end

function Runtime:get_world_geometry()
  self:_ensureEnvironment()
  return self._runtime.WorldGeometry()
end

function Runtime:get_world_transport()
  if not self._runtime or type(self._runtime.WorldTransport) ~= "function" then
    return nil, "World transport data is unavailable."
  end
  return self._runtime.WorldTransport()
end

function Runtime:_seed(stateExport, settings)
  self:_requireIdle()
  stateExport = validateStateExport(stateExport)
  settings = validateSettings(settings)
  self:_ensureEnvironment()
  local key = settingsKey(settings or {})
  if self._seededExport == stateExport and self._seededSettingsKey == key then
    return stateExport
  end
  self._seededExport = nil
  local snapshot = self._runtime.SeedState(stateExport, settings)
  stateSnapshot(snapshot)
  self._seededExport = stateExport
  self._seededSettingsKey = key
  return stateExport
end

function Runtime:get_state(stateExport, options)
  options = options or {}
  local actions = validateActions(options.actions)
  self:_seed(stateExport, options.settings)
  if #actions > 0 then self._seededExport = nil end
  for _, action in ipairs(actions) do
    self._runtime.ApplyAction(action)
  end
  local snapshot = self._runtime.GetStateSnapshot()
  stateSnapshot(snapshot)
  snapshot.simulation = self._runtime.GetActionTrace()
  return snapshot
end

function Runtime:get_goals(stateExport, options)
  options = options or {}
  validateGoalFilters(options.goalFilters)
  self:_seed(stateExport, options.settings)
  local result = self._runtime.GetGoalSnapshot(options.goalFilters)
  if type(result) ~= "table" or type(result.goals) ~= "table" then
    fail("Lua returned invalid FakeWoW goal data.")
  end
  return result
end

function Runtime:get_objectives(stateExport, goalIDs, options)
  options = options or {}
  validateGoalIDs(goalIDs, true)
  validateGoalFilters(options.goalFilters)
  self:_seed(stateExport, options.settings)
  local result = self._runtime.GetObjectiveSnapshot(goalIDs, options.goalFilters)
  if type(result) ~= "table" or type(result.objectives) ~= "table" then
    fail("Lua returned invalid FakeWoW objective data.")
  end
  return result
end

function Runtime:get_tasks(stateExport, options)
  options = options or {}
  validateGoalFilters(options.goalFilters)
  validateGoalIDs(options.goalIDs, false)
  self:_seed(stateExport, options.settings)
  local result = self._runtime.GetTaskSnapshot(options.goalFilters, options.goalIDs)
  if type(result) ~= "table" or type(result.tasks) ~= "table" then
    fail("Lua returned invalid available-task data.")
  end
  return result
end

function Runtime:get_quest_tasks(stateExport, questIDs, options)
  options = options or {}
  if type(questIDs) ~= "table" or #questIDs == 0 then
    fail("At least one quest ID is required.")
  end
  self:_seed(stateExport, options.settings)
  return self._runtime.GetQuestTasks(questIDs, options.maximumQuestLevel)
end

function Runtime:apply_task(stateExport, taskID, options)
  options = options or {}
  if type(taskID) ~= "string" or taskID:match("^%s*$") then
    fail("A task ID is required.")
  end
  validateGoalFilters(options.goalFilters)
  validateGoalIDs(options.goalIDs, false)
  self:_seed(stateExport, options.settings)
  self._seededExport = nil
  local result = self._runtime.ApplyTask(taskID, options.goalFilters, options.goalIDs)
  stateSnapshot(result)
  return result
end

function Runtime:get_candidates(stateExport, options)
  options = options or {}
  local prefix = validateCandidatePrefix(options.prefix)
  self:_seed(stateExport, options.settings)
  local result = self._runtime.GetCandidatePreview(prefix)
  if type(result) ~= "table" then fail("Lua returned invalid candidate-preview data.") end
  if type(result.stateSnapshot) ~= "table" then
    fail(result.error or "Lua returned no state snapshot for candidate preview.")
  end
  return result
end

function Runtime:apply_candidate(stateExport, routeKey, hearthstone, options)
  options = options or {}
  local prefix = validateCandidatePrefix(options.prefix)
  if type(routeKey) ~= "string" or routeKey:match("^%s*$") then
    fail("A candidate route key is required.")
  end
  if type(hearthstone) ~= "boolean" then
    fail("Candidate hearthstone choice must be a boolean.")
  end
  self:_seed(stateExport, options.settings)
  self._seededExport = nil
  local result = self._runtime.ApplyCandidate(routeKey, hearthstone, prefix)
  stateSnapshot(result)
  return result
end

-- Build options become harness globals that the SearchRoute wrapper reads.
local SEARCH_ENVIRONMENT_KEYS = {
  "ROUTE_CAPTURE_SEARCH_TREE", "ROUTE_SEARCH_MAX_EXPANSIONS",
  "ROUTE_SEARCH_ALGORITHM", "ROUTE_SEARCH_MAX_QUEUED_STATES",
  "ROUTE_FIRST_SOLUTION_ONLY", "ROUTE_SEED_WITH_GREEDY",
  "ROUTE_MINIMUM_IMPROVEMENT_SECONDS", "ROUTE_SEARCH_ORDER",
  "ROUTE_READY_QUEST_DELAY_PENALTY_WEIGHT",
}

local function validateBuildOptions(options)
  options = options or {}
  local captureTree = options.captureSearchTree == true
  local maxExpansions = options.maxExpansions
  local searchAlgorithm = options.searchAlgorithm
  local maxQueuedStates = options.maxQueuedStates
  local seedWithGreedy = options.seedWithGreedy
  local minimumImprovementSeconds = options.minimumImprovementSeconds
  local searchOrder = options.searchOrder
  local readyQuestDelayPenaltyWeight = options.readyQuestDelayPenaltyWeight
  if maxExpansions ~= nil and (type(maxExpansions) ~= "number"
    or maxExpansions ~= math.floor(maxExpansions)
    or maxExpansions < 1 or maxExpansions > 1000000) then
    fail("The diagnostic expansion limit must be a whole number from 1 to 1,000,000.")
  end
  if searchAlgorithm ~= nil and searchAlgorithm ~= "depthFirst"
    and searchAlgorithm ~= "aStar" and searchAlgorithm ~= "dijkstra" then
    fail("The search algorithm must be depthFirst, aStar, or dijkstra.")
  end
  if searchOrder ~= nil and searchOrder ~= "nearest" and searchOrder ~= "input" then
    fail("Candidate order must be nearest or input.")
  end
  if maxQueuedStates ~= nil and (type(maxQueuedStates) ~= "number"
    or maxQueuedStates ~= math.floor(maxQueuedStates)
    or maxQueuedStates < 1 or maxQueuedStates > 1000000) then
    fail("The diagnostic queue limit must be a whole number from 1 to 1,000,000.")
  end
  if seedWithGreedy ~= nil and type(seedWithGreedy) ~= "boolean" then
    fail("Greedy seeding must be a boolean.")
  end
  if minimumImprovementSeconds ~= nil
    and (type(minimumImprovementSeconds) ~= "number"
      or minimumImprovementSeconds ~= minimumImprovementSeconds
      or minimumImprovementSeconds == math.huge
      or minimumImprovementSeconds < 0) then
    fail("Minimum improvement must be a non-negative number of seconds.")
  end
  if readyQuestDelayPenaltyWeight ~= nil
    and (type(readyQuestDelayPenaltyWeight) ~= "number"
      or readyQuestDelayPenaltyWeight ~= readyQuestDelayPenaltyWeight
      or readyQuestDelayPenaltyWeight == math.huge
      or readyQuestDelayPenaltyWeight < 0
      or readyQuestDelayPenaltyWeight > 1) then
    fail("Ready-quest delay penalty must be between 0 and 1.")
  end
  return {
    ROUTE_CAPTURE_SEARCH_TREE = captureTree,
    ROUTE_SEARCH_MAX_EXPANSIONS = maxExpansions,
    ROUTE_SEARCH_ALGORITHM = searchAlgorithm,
    ROUTE_SEARCH_MAX_QUEUED_STATES = maxQueuedStates,
    ROUTE_FIRST_SOLUTION_ONLY = options.firstSolutionOnly == true,
    ROUTE_SEED_WITH_GREEDY = seedWithGreedy == true,
    ROUTE_MINIMUM_IMPROVEMENT_SECONDS = minimumImprovementSeconds,
    ROUTE_SEARCH_ORDER = searchOrder,
    ROUTE_READY_QUEST_DELAY_PENALTY_WEIGHT = readyQuestDelayPenaltyWeight,
  }
end

local function applySearchEnvironment(environment, values)
  local previous = {}
  for _, key in ipairs(SEARCH_ENVIRONMENT_KEYS) do
    previous[key] = environment[key]
    environment[key] = values and values[key]
  end
  return previous
end

local function validatePlanSnapshot(result)
  if type(result) ~= "table" then fail("Lua returned invalid route snapshot data.") end
  if result.status == "failed" then
    fail(result.message or "The route build failed.")
  end
  local route, snapshots = result.route, result.stateSnapshots
  if type(route) ~= "table" or type(snapshots) ~= "table"
    or #snapshots ~= #route + 1 then
    fail("Lua returned incomplete state snapshots for the optimized route.")
  end
  stateSnapshot(snapshots[1])
  for index = 2, #snapshots do
    if not routeStateDeltas.IsDeltaEntry(snapshots[index], index) then
      fail("Lua returned an invalid state delta for optimized route step "
        .. (index - 1) .. ".")
    end
  end
  return result
end

-- Synchronous full-plan build.
function Runtime:build_plan(stateExport, options)
  options = options or {}
  local searchEnvironment = validateBuildOptions(options)
  self:_seed(stateExport, options.settings)
  local previous = applySearchEnvironment(self._environment, searchEnvironment)
  local ok, result = pcall(self._runtime.BuildSnapshot)
  applySearchEnvironment(self._environment, previous)
  if not ok then fail("Could not build FakeWoW route snapshot: " .. tostring(result)) end
  return validatePlanSnapshot(result)
end

-- Stepped full-plan build for async jobs. Returns a stepper whose Step()
-- yields {done=false, progress=...} until the build finishes with
-- {done=true, snapshot=...} or fails/cancels. While a build is active, all
-- other runtime operations are rejected.
function Runtime:begin_plan(stateExport, options)
  options = options or {}
  self:_requireIdle()
  stateExport = validateStateExport(stateExport)
  local settings = validateSettings(options.settings)
  local searchEnvironment = validateBuildOptions(options)
  local job, stepper, environment = {}, nil, nil
  local cancelled, finishRequested, finished = false, false, false
  self._activeBuild = job
  local function finish()
    self._activeBuild = nil
    finished = true
    if environment then
      applySearchEnvironment(environment, nil)
    end
    if self._runtime and type(self._runtime.SetSearchEventCallback) == "function" then
      self._runtime.SetSearchEventCallback(nil)
    end
    if self._runtime and type(self._runtime.SetSearchFinishCallback) == "function" then
      self._runtime.SetSearchFinishCallback(nil)
    end
  end
  function job.Cancel()
    if finished then return end
    cancelled = true
    if stepper then stepper.Cancel() end
  end
  function job.Finish()
    if not finished then finishRequested = true end
  end
  function job.Step()
    if finished then return { done = true, error = "The plan build already finished." } end
    if not stepper then
      if cancelled then
        finish()
        return { done = true, cancelled = true }
      end
      self._activeBuild = nil
      local ok, initialized = pcall(function()
        self:_seed(stateExport, settings)
        environment = self._environment
        applySearchEnvironment(environment, searchEnvironment)
        local finishSet, finishError = self._runtime.SetSearchFinishCallback(
          function() return finishRequested end)
        if not finishSet then
          error(finishError or "Could not configure search finish callback.", 0)
        end
        local callbackSet, callbackError =
          self._runtime.SetSearchEventCallback(options.onSearchEvent)
        if not callbackSet then
          error(callbackError or "Could not configure search event capture.", 0)
        end
        return self._runtime.BeginBuild()
      end)
      if not ok then
        finish()
        return { done = true, error = tostring(initialized) }
      end
      stepper = initialized
      self._activeBuild = job
      return { done = false, progress = "Character state loaded. Building the plan..." }
    end
    local result = stepper.Step()
    if result.done then
      finish()
      if result.snapshot then
        local ok, validated = pcall(validatePlanSnapshot, result.snapshot)
        if not ok then
          return { done = true, error = tostring(validated) }
        end
        result.snapshot = validated
      end
    end
    return result
  end
  return job
end

function Runtime:is_busy()
  return self._activeBuild ~= nil
end

function Service.NewRuntime()
  return setmetatable({}, Runtime)
end

function Service.LoadNamedStates()
  return readNamedStates()
end

-- One-shot full analysis used by tests and scripted runs.
function Service.RunRouteAnalysis(stateExport, options)
  options = options or {}
  if options.previewOnly == true then
    return Service.PreviewActions(stateExport, options.actions)
  end
  local runtime = Service.NewRuntime()
  local snapshot = runtime:build_plan(stateExport, { settings = options.settings })
  local result = {
    formatVersion = 1,
    summary = snapshot.summary,
    tasks = snapshot.route,
    unmapped = snapshot.unmapped,
    settings = snapshot.settings,
  }
  local unmappedTasks = {}
  for _, group in ipairs(result.unmapped or {}) do
    for _, item in ipairs(group.items or {}) do
      if item.task ~= nil then
        unmappedTasks[#unmappedTasks + 1] = {
          source = group.title,
          reason = item.reason,
          task = item.task,
        }
      end
    end
  end
  result.unmappedTasks = unmappedTasks
  result.summary.status = snapshot.status
  result.summary.statusMessage = snapshot.message
  result.summary.unmappedTaskCount = #unmappedTasks
  return result
end

function Service.IsArray(value)
  return isArray(value)
end

function Service.StateSnapshot(value)
  return stateSnapshot(value)
end

-- Rebuilds full per-step snapshots from a plan's delta-encoded stateSnapshots.
Service.ExpandStateSnapshots = routeStateDeltas.Expand

return Service
