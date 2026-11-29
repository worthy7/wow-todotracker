-- Compare search heuristics on the fixed Human level-one Warrior state.
-- Usage: lua tests\benchmark_search_heuristics.lua first|budget|prune|penalty|ttc|lookahead|hotspot|travel|memo|frames|actions|branches|region|long [run-limit] [history.jsonl] [expansion-budget] [weights] [travel]
local mode, limit = arg[1], tonumber(arg[2])
if mode ~= "first" and mode ~= "budget" and mode ~= "prune" and mode ~= "penalty"
  and mode ~= "ttc" and mode ~= "lookahead" and mode ~= "hotspot"
  and mode ~= "travel" and mode ~= "memo" and mode ~= "frames"
  and mode ~= "actions" and mode ~= "branches" and mode ~= "region"
  and mode ~= "long" then
  error("Usage: lua tests\\benchmark_search_heuristics.lua first|budget|prune|penalty|ttc|lookahead|hotspot|travel|memo|frames|actions|branches|region|long [run-limit] [history.jsonl] [expansion-budget] [weights] [travel]", 0)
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
local frameReuseModes = mode == "frames"
  and { false, true, true, false } or { false }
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

local historyPath = arg[3] and arg[3] ~= "" and arg[3]
  or "tests\\benchmark_search_heuristics_history.jsonl"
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
local activeRun

local function readPreviousBest()
  local file = io.open("game\\BestRouteData.lua", "rb")
  if not file then return nil end
  file:close()
  local chunk, loadError = loadfile("game\\BestRouteData.lua")
  if not chunk then
    error("Cannot load the existing best-route artifact: "
      .. tostring(loadError), 0)
  end
  local namespace = {}
  chunk("ToDoTracker", namespace)
  return namespace.BestRouteData
end

local previousBestArtifact = readPreviousBest()

local function luaLiteral(value, depth)
  local valueType = type(value)
  if valueType == "nil" then return "nil" end
  if valueType == "boolean" then return tostring(value) end
  if valueType == "number" then
    if value ~= value or value == math.huge or value == -math.huge then
      error("Route artifacts cannot contain non-finite numbers.", 0)
    end
    return string.format("%.17g", value)
  end
  if valueType == "string" then return string.format("%q", value) end
  if valueType ~= "table" then
    error("Route artifacts cannot contain " .. valueType .. " values.", 0)
  end

  local keys = {}
  for key in pairs(value) do
    if type(key) ~= "string" and type(key) ~= "number" then
      error("Route artifact table keys must be strings or numbers.", 0)
    end
    keys[#keys + 1] = key
  end
  table.sort(keys, function(left, right)
    if type(left) ~= type(right) then return type(left) < type(right) end
    return left < right
  end)
  local indent = string.rep("  ", depth or 0)
  local childIndent = indent .. "  "
  local entries = { "{" }
  for _, key in ipairs(keys) do
    entries[#entries + 1] = childIndent .. "[" .. luaLiteral(key, 0)
      .. "] = " .. luaLiteral(value[key], (depth or 0) + 1) .. ","
  end
  entries[#entries + 1] = indent .. "}"
  return table.concat(entries, "\n")
end

local function writeTextAtomic(path, contents)
  local temporaryPath = path .. ".tmp"
  local backupPath = path .. ".bak"
  local file, openError = io.open(temporaryPath, "wb")
  if not file then
    error("Cannot open temporary route artifact " .. temporaryPath
      .. ": " .. tostring(openError), 0)
  end
  local wrote, writeError = file:write(contents)
  if not wrote then
    file:close()
    os.remove(temporaryPath)
    error("Cannot write route artifact " .. temporaryPath
      .. ": " .. tostring(writeError), 0)
  end
  local flushed, flushError = file:flush()
  local closed, closeError = file:close()
  if not flushed or not closed then
    os.remove(temporaryPath)
    error("Cannot flush route artifact " .. temporaryPath
      .. ": " .. tostring(flushError or closeError), 0)
  end

  local existing = io.open(path, "rb")
  local backedUp = existing ~= nil
  if existing then existing:close() end
  if backedUp then
    os.remove(backupPath)
    local moved, moveError = os.rename(path, backupPath)
    if not moved then
      os.remove(temporaryPath)
      error("Cannot replace route artifact " .. path .. ": "
        .. tostring(moveError), 0)
    end
  end
  local moved, moveError = os.rename(temporaryPath, path)
  if not moved then
    if backedUp then os.rename(backupPath, path) end
    os.remove(temporaryPath)
    error("Cannot publish route artifact " .. path .. ": "
      .. tostring(moveError), 0)
  end
  if backedUp then os.remove(backupPath) end
end

local function stateChecksum(value)
  local a, b = 1, 0
  for index = 1, #value do
    a = (a + value:byte(index)) % 65521
    b = (b + a) % 65521
  end
  return string.format("%08x", b * 65536 + a)
end

local function persistBestRoute(result, info, solution, configuration)
  local routeKeys, steps = {}, {}
  for _, stop in ipairs(result or {}) do
    local routeKey = stop.routeKey
    if type(routeKey) ~= "string" or routeKey == "" then
      error("A best route step has no stable route key.", 0)
    end
    routeKeys[#routeKeys + 1] = routeKey
    local step = {
      routeKey = routeKey,
      kind = stop.kind,
      questID = stop.questID,
      questObjectiveIndex = stop.questObjectiveIndex,
      objectiveID = stop.objectiveID,
      hearthstoneBefore = stop.hearthstoneBefore == true,
      estimatedTravelSeconds = tonumber(stop.estimatedTravelSeconds),
      estimatedTaskSeconds = tonumber(stop.estimatedTaskSeconds),
    }
    if type(stop.point) == "table" then
      local point = {}
      for _, key in ipairs({
        "c", "x", "y", "zone", "recordID", "itemSourceCategory",
        "targetName", "name",
      }) do
        if stop.point[key] ~= nil then point[key] = stop.point[key] end
      end
      step.point = point
    end
    steps[#steps + 1] = step
  end
  if #routeKeys == 0 then error("Cannot persist an empty best route.", 0) end

  local artifact = {
    schemaVersion = 1,
    source = {
      fixture = "lvl1human",
      stateFile = "tests/benchmark_lvl1human.txt",
      stateChecksum = stateChecksum(state),
      race = "Human",
      class = "WARRIOR",
      faction = "Alliance",
      level = 1,
      planningHorizonLevels = 1,
      costModel = "taskAndTravel",
      generatedAtUtc = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    },
    best = {
      costSeconds = tonumber(info.bestEstimatedSeconds)
        or solution.costSeconds,
      expandedStates = tonumber(info.totalExpandedStates or info.expandedStates)
        or solution.expandedStates,
      exact = info.exact == true,
      routeKeys = routeKeys,
      steps = steps,
    },
    search = {
      algorithm = configuration.searchAlgorithm,
      order = configuration.searchOrder,
      expansionBudget = configuration.maxExpansions,
      improvements = activeRun.metrics.improvements,
      status = info.status,
    },
  }
  local incumbentHistory = {
    runID = activeRun.runID,
    savedAtUtc = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    best = artifact.best,
    source = artifact.source,
    search = artifact.search,
  }
  local encoded = json.Encode(incumbentHistory)
  local historyFile, historyError = io.open(
    "tests\\best_route_incumbents.jsonl", "ab")
  if not historyFile then
    error("Cannot append best-route incumbent history: "
      .. tostring(historyError), 0)
  end
  local wrote, writeError = historyFile:write(encoded, "\n")
  local flushed, flushError = historyFile:flush()
  local closed, closeError = historyFile:close()
  if not wrote or not flushed or not closed then
    error("Could not persist best-route incumbent history: "
      .. tostring(writeError or flushError or closeError), 0)
  end
  local previousCost = previousBestArtifact and previousBestArtifact.best
    and tonumber(previousBestArtifact.best.costSeconds)
  if not previousCost or artifact.best.costSeconds < previousCost then
    writeTextAtomic("tests\\best_route_latest.json", json.Encode(artifact) .. "\n")
    writeTextAtomic("game\\BestRouteData.lua",
      "local _, ToDo = ...\nToDo = ToDo or {}\nToDo.BestRouteData = "
        .. luaLiteral(artifact, 0) .. "\n")
    previousBestArtifact = artifact
    activeRun.publishedBestArtifacts =
      (activeRun.publishedBestArtifacts or 0) + 1
  end
  activeRun.persistedIncumbents = (activeRun.persistedIncumbents or 0) + 1
end

local settings = {
  planTarget = { mode = "allTasks" },
  constraints = { planningHorizonLevels = 1 },
  includeDungeons = false,
  goalFilters = {
    quests = true, turnIns = true, availableQuests = true,
    availableQuestNPC = true, availableQuestMobDrops = false,
    availableQuestOther = true, pvpQuests = false, includeDungeons = false,
    bookQuests = false, classSkills = true, flightPathsUndiscovered = false,
  },
}

local algorithms = (mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "travel"
    or mode == "memo" or mode == "frames" or mode == "actions"
    or mode == "branches" or mode == "region" or mode == "long")
  and { "depthFirst" }
  or { "depthFirst", "aStar", "dijkstra" }
local searchOrders = (mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "travel"
    or mode == "memo" or mode == "frames" or mode == "actions"
    or mode == "branches" or mode == "region" or mode == "long")
  and { "nearest" }
  or { "nearest", "input" }
local delayWeights = (mode == "penalty" or mode == "hotspot")
  and penaltyWeights or { 0 }
local candidateOrders = mode == "ttc" and { "nearest", "questCompletion" }
  or mode == "lookahead" and { "nearest", "lookahead" }
  or mode == "hotspot" and { "nearest", "hotspot" }
  or { "nearest" }
local improvementThresholds = mode == "prune"
  and { 0, 60, 120, 180, 240, 300, 600, 1200 }
  or mode == "budget" and { 0, 60 } or { 0 }
local configurations = {}
for _, memoLimit in ipairs(memoLimits) do
  for _, algorithm in ipairs(algorithms) do
    local seedModes = algorithm == "depthFirst" and { false } or { false, true }
    for _, searchOrder in ipairs(searchOrders) do
      for _, delayWeight in ipairs(delayWeights) do
        for _, candidateOrder in ipairs(candidateOrders) do
          for _, seedWithGreedy in ipairs(seedModes) do
            for _, minimumImprovementSeconds in ipairs(improvementThresholds) do
              for _, reuseDFSNodeFrames in ipairs(frameReuseModes) do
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
                      or mode == "travel" or mode == "memo" or mode == "frames"
                      or mode == "actions" or mode == "branches"
                      or mode == "region" or mode == "long")
                    and expansionBudget or nil,
                  maxMemoizedStates = memoLimit or nil,
                  reuseDFSNodeFrames = reuseDFSNodeFrames,
                  regionGateMode = mode == "region"
                    and "stayWithinRegion" or nil,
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
  if activeRun.configuration.regionGateMode then
    options.regionGateMode = activeRun.configuration.regionGateMode
  end
  options.reuseDFSNodeFrames =
    activeRun.configuration.reuseDFSNodeFrames == true
  local previousSolution = options and options.onSolution
  local previousActionCandidate = options and options.onActionCandidate
  local previousActionExpansion = options and options.onActionExpansion
  if options then
    options.onSolution = function(result, info)
      local elapsed = os.clock() - activeRun.startedAt
      local solution = activeRun.metrics:Observe(info, elapsed)
      if activeRun.actionCandidateCounts then
        activeRun.actionCandidateCounts:ObserveSolution(info)
      end
      solution.routeKeys = {}
      for _, stop in ipairs(result or {}) do
        solution.routeKeys[#solution.routeKeys + 1] = stop.routeKey
      end
      if mode == "long" then
        persistBestRoute(result, info, solution, activeRun.configuration)
      end
      if previousSolution then previousSolution(result, info) end
    end
    if mode == "actions" then
      activeRun.actionCandidateCounts = Metrics.NewActionCandidateCounts()
      options.onActionCandidate = function(candidate)
        activeRun.actionCandidateCounts:ObserveCandidate(candidate)
        if previousActionCandidate then previousActionCandidate(candidate) end
      end
    elseif mode == "branches" or mode == "region" then
      activeRun.actionExpansionCounts = Metrics.NewActionExpansionCounts()
      options.onActionExpansion = function(expansion)
        activeRun.actionExpansionCounts:ObserveExpansion(expansion)
        if previousActionExpansion then previousActionExpansion(expansion) end
      end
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
  or mode == "frames"
    and string.format("%d DFS frame-reuse configurations on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "actions"
    and string.format("%d eligible-action-count trace on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "branches"
    and string.format("%d expanded-action-branch trace on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "region"
    and string.format("%d stay-within-region gate configuration on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "long"
    and string.format("%d durable-incumbent run on lvl1human with a %d-expansion budget.",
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
  activeRun = {
    configuration = configuration,
    runID = os.date("!%Y%m%dT%H%M%SZ") .. "-" .. tostring(os.time()),
  }
  local buildStartedAt = os.clock()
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
  local elapsed = activeRun.finishedAt - activeRun.startedAt
  local outcome = activeRun.metrics:Finish(info, elapsed)
  outcome.buildElapsedSeconds = buildElapsedSeconds
  outcome.firstSolutionOnly = configuration.firstSolutionOnly
  outcome.minimumImprovementSeconds = configuration.minimumImprovementSeconds
  outcome.expansionBudget = configuration.maxExpansions
  outcome.seedExpandedStates = tonumber(info.seedExpandedStates) or 0
  outcome.reuseDFSNodeFrames = info.reuseDFSNodeFrames
  outcome.dfsNodeFrameCount = info.dfsNodeFrameCount
  outcome.dfsNodeFrameReuseCount = info.dfsNodeFrameReuseCount
  outcome.memoizedStates = info.memoizedStates
  outcome.memoizationResets = info.memoizationResets
  outcome.memoizedStatePrunes = info.memoizedStatePrunes
  outcome.lowerBoundPrunes = info.lowerBoundPrunes
  outcome.regionGateMode = info.regionGateMode
  outcome.regionGateSkippedCandidates = info.regionGateSkippedCandidates
  outcome.persistedIncumbents = activeRun.persistedIncumbents or 0
  outcome.publishedBestArtifacts = activeRun.publishedBestArtifacts or 0
  outcome.averageLowerBoundGapSeconds = info.averageLowerBoundGapSeconds
  outcome.maximumLowerBoundGapSeconds = info.maximumLowerBoundGapSeconds
  outcome.parameters = configuration
  if activeRun.actionCandidateCounts then
    outcome.actionCandidateCounts = activeRun.actionCandidateCounts:Finish()
  end
  if activeRun.actionExpansionCounts then
    outcome.actionExpansionCounts = activeRun.actionExpansionCounts:Finish()
  end
  if mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "travel"
    or mode == "memo" or mode == "frames" or mode == "actions"
    or mode == "branches" or mode == "region" or mode == "long" then
    if not outcome.best then
      history:close()
      error("The benchmark did not find a complete route.", 0)
    end
    outcome.measure = "bestWithinBudget"
    outcome.costModel = travelOnly and "travelOnly" or "taskAndTravel"
    outcome.first = nil
    outcome.firstOptimal = nil
  end
  if mode == "actions" then
    outcome.measure = "actionCandidateCounts"
  elseif mode == "branches" then
    outcome.measure = "actionExpansionCounts"
  elseif mode == "region" then
    outcome.measure = "regionGatedBestWithinBudget"
  elseif mode == "long" then
    outcome.measure = "persistedBestWithinBudget"
  end
  local record = json.Encode({ mode = mode, run = index, result = outcome })
  assert(history:write(record, "\n"))
  assert(history:flush())
  print(record)
  io.stdout:flush()
  activeRun = nil
end

history:close()
