-- Unbounded all-quest search on the fixed level-one human fixture.
-- Usage: lua tests\benchmark_optimal.lua LABEL [history.jsonl]
local label = arg[1]
if type(label) ~= "string" or label:match("^%s*$") or label:match("^%-%-") then
  error("Usage: lua tests\\benchmark_optimal.lua LABEL [history.jsonl]", 0)
end
if arg[3] then error("Unexpected benchmark argument: " .. tostring(arg[3]), 0) end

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
    availableQuestNPC = true, availableQuestMobDrops = true,
    availableQuestOther = true, pvpQuests = false, includeDungeons = false,
    bookQuests = false, classSkills = false, flightPathsUndiscovered = false,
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
  settings = settings, searchAlgorithm = "depthFirst",
})
print("Benchmark " .. runID .. ": no expansion or depth limit; history: " .. historyPath)
io.stdout:flush()

local runtime = service.NewRuntime()
runtime:get_state(state, { settings = settings })
local addon = runtime._runtime.Addon()
local previousSearch = addon.GoalPlanner.SearchRoute
local metrics, searchStart, searchEnd, searchInfo
addon.GoalPlanner.SearchRoute = function(route, plan, player, origin, travel, options)
  if metrics then error("The benchmark unexpectedly restarted the goal search.", 0) end
  if not options.requireAllTasks or options.taskGrouping ~= "off"
    or options.maxDepth ~= nil or options.maxExpansions ~= nil then
    error("The benchmark requires an unbounded, ungrouped all-task search.", 0)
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
  record({ type = "failed", error = tostring(snapshot) })
  history:close()
  error(snapshot, 0)
end
if not metrics or not searchEnd or type(searchInfo) ~= "table" then
  record({ type = "failed", error = "The goal search did not run." })
  history:close()
  error("The goal search did not run.", 0)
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
