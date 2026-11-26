-- Unbounded all-quest search on the fixed level-one human fixture.
-- Usage: lua tests\benchmark_optimal.lua LABEL [history.jsonl] [sample-depth]
local label = arg[1]
if type(label) ~= "string" or label:match("^%s*$") or label:match("^%-%-") then
  error("Usage: lua tests\\benchmark_optimal.lua LABEL [history.jsonl] [sample-depth]", 0)
end
local sampleDepth = arg[3] and tonumber(arg[3]) or nil
if arg[3] and (not sampleDepth or sampleDepth < 1
    or sampleDepth ~= math.floor(sampleDepth)) then
  error("The optional sample depth must be a positive integer.", 0)
end
if arg[4] then error("Unexpected benchmark argument: " .. tostring(arg[4]), 0) end

local historyPath = arg[2] or "tests\\benchmark_history.jsonl"
local service = require("offline.planner_service")
local json = require("offline.json_output")
local Metrics = dofile("tests\\benchmark_search_metrics.lua")

local function readFile(path)
  local file, reason = io.open(path, "rb")
  if not file then error("Cannot read " .. path .. ": " .. tostring(reason), 0) end
  local contents = file:read("*a")
  file:close()
  return contents
end

local function gitLine(command)
  local handle = assert(io.popen("git --no-pager " .. command, "r"))
  local result = handle:read("*l")
  handle:close()
  return result
end

local function checksum(value)
  local a, b = 1, 0
  for index = 1, #value do
    a = (a + value:byte(index)) % 65521
    b = (b + a) % 65521
  end
  return string.format("%08x", b * 65536 + a)
end

local function sourceFingerprint()
  local handle = assert(io.popen(
    "git --no-pager ls-files --cached --others --exclude-standard -- core game WoW Taxi offline", "r"))
  local paths = {}
  for path in handle:lines() do
    if path:match("%.lua$") then paths[#paths + 1] = path:gsub("/", "\\") end
  end
  handle:close()
  table.sort(paths)
  paths[#paths + 1] = "tests\\benchmark_optimal.lua"
  paths[#paths + 1] = "tests\\benchmark_search_metrics.lua"
  local parts = {}
  for _, path in ipairs(paths) do
    parts[#parts + 1] = path .. ":" .. checksum(readFile(path))
  end
  return checksum(table.concat(parts, "\n"))
end

local state = readFile("tests\\benchmark_lvl1human.txt"):match("^%s*(.-)%s*$")
local settings = {
  planTarget = { mode = "allTasks" },
  constraints = { planningHorizonLevels = 1 },
  taskGrouping = "off",
  includeDungeons = false,
  goalFilters = {
    quests = true, turnIns = true, availableQuests = true,
    availableQuestNPC = true, availableQuestMobDrops = false,
    availableQuestOther = true, pvpQuests = false, includeDungeons = false,
    bookQuests = false, classSkills = true, flightPathsUndiscovered = false,
  },
}
local commit = gitLine("rev-parse --verify HEAD")
if not commit then error("Cannot determine the benchmark's Git revision.", 0) end
local runID = os.date("!%Y%m%dT%H%M%SZ") .. "-" .. tostring({}):gsub("^table: ", "")
local history, historyError = io.open(historyPath, "a")
if not history then error("Cannot open benchmark history: " .. tostring(historyError), 0) end
local function record(event)
  event.runID = runID
  event.timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ")
  assert(history:write(json.Encode(event), "\n"))
  assert(history:flush())
end

record({
  type = "started", label = label, commit = commit,
  dirty = gitLine("status --porcelain --untracked-files=normal") ~= nil,
  sourceChecksum = sourceFingerprint(), stateChecksum = checksum(state),
  questieTocChecksum = checksum(readFile("..\\QuestieDB\\QuestieDB_Forever.toc")),
  mapwiseTocChecksum = checksum(readFile("..\\MapWise\\MapWise.toc")),
  settings = settings, searchAlgorithm = "depthFirst", searchOrder = "nearest",
  taskGrouping = "off", seedWithGreedy = false,
  minimumImprovementSeconds = 0, readyQuestDelayPenaltyWeight = 0,
  sampleDepth = sampleDepth,
})
local searchDescription = sampleDepth
  and string.format("first depth-%d path sample", sampleDepth)
  or "no expansion or depth limit"
print("Benchmark " .. runID .. ": " .. searchDescription .. "; history: " .. historyPath)
io.stdout:flush()

local runtime = service.NewRuntime()
runtime:get_state(state, { settings = settings })
local addon = runtime._runtime.Addon()
local previousSearch = addon.GoalPlanner.SearchRoute
local metrics, searchStart, searchEnd, searchInfo, plannedTasksRecorded
local sampleRecorded = false
addon.GoalPlanner.SearchRoute = function(route, plan, player, origin, travel, options)
  if type(options) == "table" and options.candidatePreview then
    return previousSearch(route, plan, player, origin, travel, options)
  end
  if metrics then error("The benchmark unexpectedly restarted the goal search.", 0) end
  options = options or {}
  options.searchAlgorithm = "depthFirst"
  options.searchOrder = "nearest"
  options.taskGrouping = "off"
  options.firstSolutionOnly = false
  options.seedWithGreedy = false
  options.minimumImprovementSeconds = 0
  options.readyQuestDelayPenaltyWeight = 0
  if not options.requireAllTasks or (options.taskGrouping or "off") ~= "off"
    or options.maxDepth ~= nil or options.maxExpansions ~= nil then
    error(string.format(
      "The benchmark requires an unbounded, ungrouped all-task search "
        .. "(requireAllTasks=%s, taskGrouping=%s, maxDepth=%s, maxExpansions=%s).",
      tostring(options.requireAllTasks), tostring(options.taskGrouping),
      tostring(options.maxDepth), tostring(options.maxExpansions)), 0)
  end
  if sampleDepth then
    local previousActionCandidate = options.onActionCandidate
    local previousShouldCancel = options.shouldCancel
    options.onActionCandidate = function(candidate)
      if not sampleRecorded and #(candidate.prefix or {}) >= sampleDepth then
        local sample = {
          depth = #candidate.prefix, expandedStates = candidate.expandedStates,
          path = candidate.prefix,
          task = {
            routeKey = candidate.routeKey, kind = candidate.kind,
            title = candidate.task,
          },
        }
        record({ type = "depth_sample", sample = sample })
        print(string.format("At depth %d after %s expansions, considering: %s (%s).",
          sample.depth, tostring(sample.expandedStates or "?"),
          tostring(candidate.task or candidate.routeKey),
          tostring(candidate.routeKey)))
        io.stdout:flush()
        sampleRecorded = true
      end
      if previousActionCandidate then previousActionCandidate(candidate) end
    end
    options.shouldCancel = function()
      if sampleRecorded then return true end
      return type(previousShouldCancel) == "function" and previousShouldCancel() == true
    end
  end
  if not plannedTasksRecorded then
    local questsByID, taskKinds = {}, {}
    for _, stop in ipairs(route or {}) do
      local kind = tostring(stop.kind or "unknown")
      taskKinds[kind] = (taskKinds[kind] or 0) + 1
      local questID = tonumber(
        stop.questID or stop.ownerQuestID or stop.plannedForAvailableQuestID)
      if questID then
        questsByID[questID] = stop.questTitle or stop.objectiveText or stop.name
      end
    end
    local quests = {}
    for questID, title in pairs(questsByID) do
      quests[#quests + 1] = { questID = questID, title = title }
    end
    table.sort(quests, function(left, right) return left.questID < right.questID end)
    plannedTasksRecorded = true
    record({
      type = "planned", plannerTaskCount = #(route or {}),
      questCount = #quests, quests = quests, taskKinds = taskKinds,
      classSkillCount = taskKinds.classSkill or 0,
    })
    print(string.format("Planning %d task stops across %d quests (%d class skills).",
      #(route or {}), #quests, taskKinds.classSkill or 0))
    io.stdout:flush()
  end
  local function checkLevels(stops)
    for _, stop in ipairs(stops or {}) do
      local questLevel = tonumber(stop.questLevel)
      if stop.questID and questLevel and questLevel > 2 then
        error("Quest " .. tostring(stop.questID)
          .. " exceeds the benchmark's level-2 quest horizon.", 0)
      end
    end
  end
  checkLevels(route)
  checkLevels(options.potentialStops)
  if type(options.discoverStops) == "function" then
    local discover = options.discoverStops
    options.discoverStops = function(...)
      local stops, availability, reason, warning = discover(...)
      checkLevels(stops)
      return stops, availability, reason, warning
    end
  end
  metrics = Metrics.New()
  searchStart = os.clock()
  local previousSolution = options.onSolution
  options.onSolution = function(result, info)
    local solution = metrics:Observe(info, os.clock() - searchStart)
    solution.routeKeys = {}
    for _, stop in ipairs(result or {}) do
      solution.routeKeys[#solution.routeKeys + 1] = stop.routeKey
    end
    record({ type = "solution", number = metrics.improvements, solution = solution })
    print(string.format("Solution %d: %d states, %.3f elapsed seconds, %.3f route seconds",
      metrics.improvements, solution.expandedStates, solution.elapsedSeconds, solution.costSeconds))
    io.stdout:flush()
    if previousSolution then previousSolution(result, info) end
  end
  local result, info, failure = previousSearch(route, plan, player, origin, travel, options)
  searchEnd, searchInfo = os.clock(), info
  return result, info, failure
end

local ok, snapshot = pcall(runtime.build_plan, runtime, state, { settings = settings })
if not ok then
  if sampleDepth and sampleRecorded
      and tostring(snapshot):find("The plan build was cancelled.", 1, true) then
    record({ type = "depth_sample_stopped", targetDepth = sampleDepth })
    history:close()
    return
  end
  record({ type = "failed", error = tostring(snapshot) })
  history:close()
  error(snapshot, 0)
end
if not metrics or not searchEnd or type(searchInfo) ~= "table" then
  record({ type = "failed", error = "The goal search did not run." })
  history:close()
  error("The goal search did not run.", 0)
end
if sampleDepth then
  if not sampleRecorded then
    record({ type = "depth_sample_missing", targetDepth = sampleDepth })
    history:close()
    error("The search ended before reaching the requested sample depth.", 0)
  end
  record({ type = "depth_sample_stopped", targetDepth = sampleDepth })
  history:close()
  return
end
local outcome = metrics:Finish(searchInfo, searchEnd - searchStart)
local final = snapshot.summary and snapshot.summary.goalSearch
if type(final) ~= "table" or final.exact ~= true then
  outcome.exact, outcome.firstOptimal = false, nil
  outcome.proofExpandedStates, outcome.proofElapsedSeconds = nil, nil
end
record({ type = "finished", result = outcome, message = snapshot.message })
history:close()
print(json.Encode(outcome))
if not outcome.exact then
  error("Search ended without proving optimality: " .. tostring(snapshot.message or outcome.status), 0)
end
