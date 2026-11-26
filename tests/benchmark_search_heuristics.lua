-- Compare search heuristics on the fixed Human level-one Warrior state.
-- Usage: lua tests\benchmark_search_heuristics.lua first|budget|prune|penalty|ttc|lookahead|hotspot|objectives|travel|memo [run-limit] [history.jsonl] [expansion-budget] [weights] [travel]
local mode, limit = arg[1], tonumber(arg[2])
if mode ~= "first" and mode ~= "budget" and mode ~= "prune" and mode ~= "penalty"
  and mode ~= "ttc" and mode ~= "lookahead" and mode ~= "hotspot"
  and mode ~= "objectives" and mode ~= "travel" and mode ~= "memo" then
  error("Usage: lua tests\\benchmark_search_heuristics.lua first|budget|prune|penalty|ttc|lookahead|hotspot|objectives|travel|memo [run-limit] [history.jsonl] [expansion-budget] [weights] [travel]", 0)
end
if limit and (limit ~= math.floor(limit) or limit < 1) then
  error("The run limit must be a positive whole number.", 0)
end
local expansionBudget = 10000
if arg[4] ~= nil then
  expansionBudget = tonumber(arg[4])
  if not expansionBudget then
    error("The expansion budget must be a whole number from 1 to 1,000,000.", 0)
  end
end
if expansionBudget ~= math.floor(expansionBudget)
  or expansionBudget < 1 or expansionBudget > 1000000 then
  error("The expansion budget must be a whole number from 1 to 1,000,000.", 0)
end
local penaltyWeights
local travelOnly = mode == "travel"
local memoLimits = mode == "memo" and { 10000, 50000, 100000 } or { false }
if mode == "penalty" or mode == "hotspot" then
  penaltyWeights = {}
  local penaltyText = arg[5]
    or (mode == "hotspot" and "0,15,30,60" or "0,5,10,15,20,25")
  for value in string.gmatch(penaltyText, "[^,]+") do
    local percent = tonumber(value)
    if not percent or percent < 0
      or (mode == "penalty" and percent > 100) then
      error(mode == "hotspot"
        and "Hotspot penalties must be comma-separated nonnegative seconds."
        or "Penalty percentages must be comma-separated numbers from 0 to 100.", 0)
    end
    penaltyWeights[#penaltyWeights + 1] = mode == "hotspot" and percent or percent / 100
  end
  if #penaltyWeights == 0 then
    error("At least one penalty weight is required.", 0)
  end
elseif arg[5] == "travel" then
  travelOnly = true
elseif arg[5] then
  error("Unexpected benchmark argument: " .. tostring(arg[5]), 0)
end
if arg[6] ~= nil then
  if arg[6] ~= "travel" then
    error("The optional sixth argument must be 'travel'.", 0)
  end
  travelOnly = true
end

local historyPath = arg[3] or "tests\\benchmark_search_heuristics_history.jsonl"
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

local algorithms = (mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "objectives" or mode == "travel"
    or mode == "memo")
  and { "depthFirst" }
  or { "depthFirst", "aStar", "dijkstra" }
local searchOrders = (mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "objectives" or mode == "travel"
    or mode == "memo")
  and { "nearest" }
  or { "nearest", "input" }
local delayWeights = (mode == "penalty" or mode == "hotspot")
  and penaltyWeights or { 0 }
local candidateOrders = mode == "ttc" and { "nearest", "questCompletion" }
  or mode == "lookahead" and { "nearest", "lookahead" }
  or mode == "hotspot" and { "nearest", "hotspot" }
  or { "nearest" }
local improvementThresholds = mode == "prune" and { 0, 60, 300, 600 }
  or mode == "budget" and { 0, 60 } or { 0 }
local taskGroupings = (mode == "objectives" or mode == "travel")
  and { "off", "objectives" }
  or { "off" }
local configurations = {}
for _, memoLimit in ipairs(memoLimits) do
  for _, algorithm in ipairs(algorithms) do
    local seedModes = algorithm == "depthFirst" and { false } or { false, true }
    for _, searchOrder in ipairs(searchOrders) do
      for _, delayWeight in ipairs(delayWeights) do
        for _, candidateOrder in ipairs(candidateOrders) do
          for _, seedWithGreedy in ipairs(seedModes) do
            for _, minimumImprovementSeconds in ipairs(improvementThresholds) do
              for _, taskGrouping in ipairs(taskGroupings) do
                configurations[#configurations + 1] = {
                  searchAlgorithm = algorithm,
                  searchOrder = searchOrder,
                  candidateOrder = candidateOrder,
                  hotspotPenaltySeconds = mode == "hotspot" and delayWeight or nil,
                  seedWithGreedy = seedWithGreedy,
                  readyQuestDelayPenaltyWeight = mode == "penalty" and delayWeight or 0,
                  minimumImprovementSeconds = minimumImprovementSeconds,
                  firstSolutionOnly = mode == "first",
                  maxExpansions = (mode == "budget" or mode == "prune" or mode == "penalty"
                      or mode == "ttc" or mode == "lookahead" or mode == "hotspot"
                      or mode == "objectives" or mode == "travel" or mode == "memo")
                    and expansionBudget or nil,
                  maxMemoizedStates = memoLimit or nil,
                  taskGrouping = taskGrouping,
                }
              end
            end
          end
        end
      end
    end
  end
end
if limit and #configurations > limit then
  while #configurations > limit do configurations[#configurations] = nil end
end

local history, historyError = io.open(historyPath, "a")
if not history then error("Cannot open benchmark history: " .. tostring(historyError), 0) end

local runtime = service.NewRuntime()
runtime:get_candidates(state, { settings = settings })
local addon = runtime._runtime.Addon()
local previousSearch = addon.GoalPlanner.SearchRoute
local previousCostEstimate = addon.GoalActionCost.Estimate
if travelOnly then
  addon.GoalActionCost.Estimate = function(...)
    local estimate, errorMessage, _, point = previousCostEstimate(...)
    if estimate then estimate.taskSeconds = 0 end
    return estimate, errorMessage, 0, point
  end
end
local activeRun
addon.GoalPlanner.SearchRoute = function(route, plan, player, origin, travel, options)
  if activeRun and activeRun.searchStarted then
    local greedySeed = options and options.searchAlgorithm == "depthFirst"
      and options.firstSolutionOnly == true and options.onSolution == nil
    local result, info, failure =
      previousSearch(route, plan, player, origin, travel, options)
    if greedySeed and result and activeRun.metrics.first == nil then
      local solution = activeRun.metrics:Observe(info,
        os.clock() - activeRun.startedAt)
      solution.routeKeys = {}
      for _, stop in ipairs(result) do
        solution.routeKeys[#solution.routeKeys + 1] = stop.routeKey
      end
    end
    return result, info, failure
  end
  if not activeRun then
    return previousSearch(route, plan, player, origin, travel, options)
  end
  activeRun.searchStarted = true
  activeRun.startedAt = os.clock()
  activeRun.metrics = Metrics.New()
  options = options or {}
  options.taskGrouping = activeRun.configuration.taskGrouping
  if activeRun.configuration.candidateOrder == "questCompletion"
    or activeRun.configuration.candidateOrder == "lookahead"
    or activeRun.configuration.candidateOrder == "hotspot" then
    options.candidateOrder = activeRun.configuration.candidateOrder
    options.hotspotPenaltySeconds = activeRun.configuration.hotspotPenaltySeconds
  end
  if activeRun.configuration.maxMemoizedStates then
    options = options or {}
    options.maxMemoizedStates = activeRun.configuration.maxMemoizedStates
  end
  local previousSolution = options and options.onSolution
  if options then
    options.onSolution = function(result, info)
      local elapsed = os.clock() - activeRun.startedAt
      local solution = activeRun.metrics:Observe(info, elapsed)
      solution.routeKeys = {}
      for _, stop in ipairs(result or {}) do
        solution.routeKeys[#solution.routeKeys + 1] = stop.routeKey
      end
      if previousSolution then previousSolution(result, info) end
    end
  end
  local result, info, failure =
    previousSearch(route, plan, player, origin, travel, options)
  activeRun.finishedAt = os.clock()
  activeRun.info = info
  activeRun.failure = failure
  return result, info, failure
end

local runDescription = mode == "budget"
  and string.format("%d %s configurations on lvl1human with a %d-expansion budget.",
    #configurations, mode, expansionBudget)
  or mode == "prune"
    and string.format("%d minimum-improvement thresholds on lvl1human with depth-first nearest ordering and a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "penalty"
    and string.format("%d penalty percentages on lvl1human with the current best search configuration and a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "ttc"
    and string.format("%d TTC candidate-order configurations on lvl1human with the current best search configuration and a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "lookahead"
    and string.format("%d lookahead candidate-order configurations on lvl1human with the current best search configuration and a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "hotspot"
    and string.format("%d hotspot-penalty configurations on lvl1human with the current best search configuration and a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "memo"
    and string.format("%d memo-cap configurations on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or travelOnly
    and string.format("%d %s configurations on lvl1human with task time forced to zero and a %d-expansion budget.",
      #configurations, mode, expansionBudget)
  or mode == "travel"
    and string.format("%d travel-only cost configurations on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or string.format("%d %s configurations on lvl1human.", #configurations, mode)
print("Running " .. runDescription)
io.stdout:flush()
for index, configuration in ipairs(configurations) do
  collectgarbage("collect")
  activeRun = { configuration = configuration }
  local buildStartedAt = os.clock()
  settings.taskGrouping = configuration.taskGrouping
  local ok, snapshot = pcall(runtime.build_plan, runtime, state, {
    settings = settings,
    searchAlgorithm = configuration.searchAlgorithm,
    searchOrder = configuration.searchOrder,
    seedWithGreedy = configuration.seedWithGreedy,
    readyQuestDelayPenaltyWeight = configuration.readyQuestDelayPenaltyWeight,
    minimumImprovementSeconds = configuration.minimumImprovementSeconds,
    hotspotPenaltySeconds = configuration.hotspotPenaltySeconds,
    firstSolutionOnly = configuration.firstSolutionOnly,
    captureSearchTree = configuration.maxExpansions ~= nil,
    maxExpansions = configuration.maxExpansions,
  })
  local buildElapsedSeconds = os.clock() - buildStartedAt
  if not ok then
    history:write(json.Encode({
      mode = mode, run = index, parameters = configuration,
      error = tostring(snapshot),
    }), "\n")
    history:flush()
    history:close()
    error(snapshot, 0)
  end
  local info = type(snapshot.summary) == "table"
    and snapshot.summary.goalSearch or activeRun.info
  if type(info) ~= "table" or not activeRun.metrics
    or not activeRun.finishedAt then
    history:close()
    error("The goal search did not produce benchmark metrics.", 0)
  end
  if info.taskGrouping ~= activeRun.configuration.taskGrouping then
    history:close()
    error("The goal search did not use the requested task grouping.", 0)
  end
  local elapsed = activeRun.finishedAt - activeRun.startedAt
  local outcome = activeRun.metrics:Finish(info, elapsed)
  outcome.buildElapsedSeconds = buildElapsedSeconds
  outcome.firstSolutionOnly = configuration.firstSolutionOnly
  outcome.minimumImprovementSeconds = configuration.minimumImprovementSeconds
  outcome.expansionBudget = configuration.maxExpansions
  outcome.seedExpandedStates = tonumber(info.seedExpandedStates) or 0
  outcome.memoizedStates = info.memoizedStates
  outcome.memoizationResets = info.memoizationResets
  outcome.memoizedStatePrunes = info.memoizedStatePrunes
  outcome.lowerBoundPrunes = info.lowerBoundPrunes
  outcome.taskGrouping = info.taskGrouping
  outcome.groupedCandidateSkips = info.groupedCandidateSkips
  outcome.averageLowerBoundGapSeconds = info.averageLowerBoundGapSeconds
  outcome.maximumLowerBoundGapSeconds = info.maximumLowerBoundGapSeconds
  outcome.parameters = configuration
  if mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "objectives" or mode == "travel"
    or mode == "memo" then
    if not outcome.best then
      history:close()
      error("The benchmark did not find a complete route.", 0)
    end
    outcome.measure = "bestWithinBudget"
    outcome.costModel = travelOnly and "travelOnly" or "taskAndTravel"
    outcome.first = nil
    outcome.firstOptimal = nil
  end
  local record = json.Encode({ mode = mode, run = index, result = outcome })
  assert(history:write(record, "\n"))
  assert(history:flush())
  print(record)
  io.stdout:flush()
  activeRun = nil
end

history:close()
