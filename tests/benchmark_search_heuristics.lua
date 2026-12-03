-- Compare search heuristics on fixed quest-state fixtures.
-- Usage: lua tests\benchmark_search_heuristics.lua first|budget|prune|penalty|ttc|lookahead|hotspot|same-map|map-batch|quest-range|pickup-window|incremental-window|travel|memo|frames|suffix-cache|suffix-cache-lvl50-log|actions|branches|region|objective-location|long [run-limit] [history.jsonl] [expansion-budget] [mode-specific-option] [travel-or-pickup-level-range]
local mode, limit = arg[1], tonumber(arg[2])
local suffixCacheLvl50Log = mode == "suffix-cache-lvl50-log"
local suffixCacheBenchmark = mode == "suffix-cache" or suffixCacheLvl50Log
if mode ~= "first" and mode ~= "budget" and mode ~= "prune" and mode ~= "penalty"
  and mode ~= "ttc" and mode ~= "lookahead" and mode ~= "hotspot"
  and mode ~= "same-map" and mode ~= "map-batch"
  and mode ~= "quest-range" and mode ~= "pickup-window"
  and mode ~= "incremental-window"
  and mode ~= "travel" and mode ~= "memo" and mode ~= "frames"
  and not suffixCacheBenchmark
  and mode ~= "actions" and mode ~= "branches" and mode ~= "region"
  and mode ~= "objective-location"
  and mode ~= "long" then
  error("Usage: lua tests\\benchmark_search_heuristics.lua first|budget|prune|penalty|ttc|lookahead|hotspot|same-map|map-batch|quest-range|pickup-window|incremental-window|travel|memo|frames|suffix-cache|suffix-cache-lvl50-log|actions|branches|region|objective-location|long [run-limit] [history.jsonl] [expansion-budget] [mode-specific-option] [travel-or-pickup-level-range]", 0)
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
local sameMapPreferenceSeconds
local mapBatchPreferenceSeconds
local questLevelMin, questLevelMax
local questPickupWindowLevels
local travelOnly = mode == "travel"
local memoLimits = mode == "memo" and { 10000, 50000, 100000 } or { false }
local frameReuseModes = mode == "frames"
  and { false, true, true, false } or { false }
local suffixCacheModes = suffixCacheBenchmark
  and { false, true, true, false } or { false }
local pickupGateModes = mode == "pickup-window"
  and { false, true, true, false } or { false }
local objectiveLocationPolicies = mode == "objective-location"
  and { "dynamic", "questStart", "questStart", "dynamic" } or { false }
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
elseif arg[5] == "travel" and mode ~= "map-batch"
  and mode ~= "quest-range" then
  travelOnly = true
elseif mode == "same-map" then
  sameMapPreferenceSeconds = arg[5] and tonumber(arg[5]) or 300
  if not sameMapPreferenceSeconds or sameMapPreferenceSeconds <= 0 then
    error("The same-map preference must be positive seconds.", 0)
  end
elseif mode == "map-batch" then
  mapBatchPreferenceSeconds = arg[5] and tonumber(arg[5]) or 300
  if not mapBatchPreferenceSeconds or mapBatchPreferenceSeconds <= 0 then
    error("The map-batch preference must be positive seconds.", 0)
  end
  questLevelMin, questLevelMax = 0, 10
elseif mode == "quest-range" then
  local rangeText = arg[5] and arg[5] ~= "" and arg[5] or "0,10"
  local minimumText, maximumText =
    rangeText:match("^(%d+),(%d+)$")
  questLevelMin, questLevelMax =
    tonumber(minimumText), tonumber(maximumText)
  if not questLevelMin or not questLevelMax
    or questLevelMin > questLevelMax or questLevelMax > 60 then
    error("Quest level range must be two whole levels from 0 to 60, min,max.", 0)
  end
elseif mode == "pickup-window" then
  local rangeText = arg[6] and arg[6] ~= "travel" and arg[6] or "1,10"
  local minimumText, maximumText = rangeText:match("^(%d+),(%d+)$")
  questLevelMin, questLevelMax =
    tonumber(minimumText), tonumber(maximumText)
  if not questLevelMin or not questLevelMax
    or questLevelMin < 1 or questLevelMin > questLevelMax
    or questLevelMax > 60 then
    error("Pickup quest range must be two whole levels from 1 to 60, min,max.", 0)
  end
  if arg[5] and arg[5] ~= "" then
    questPickupWindowLevels = tonumber(arg[5])
  else
    questPickupWindowLevels = 2
  end
  if not questPickupWindowLevels
    or questPickupWindowLevels ~= math.floor(questPickupWindowLevels)
    or questPickupWindowLevels < 1 or questPickupWindowLevels > 10 then
    error("The quest-pickup window must be a whole number from 1 to 10.", 0)
  end
elseif mode == "incremental-window" then
  questLevelMin, questLevelMax = 1, 10
elseif arg[5] then
  error("Unexpected benchmark argument: " .. tostring(arg[5]), 0)
end
if arg[6] ~= nil then
  if arg[6] == "travel" then
    travelOnly = true
  elseif mode ~= "pickup-window" then
    error("The optional sixth argument must be 'travel'.", 0)
  end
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

local state = suffixCacheLvl50Log
  and service.LoadNamedStates().lvl50
  or readFile("tests\\benchmark_lvl1human.txt"):match("^%s*(.-)%s*$")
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
  includeDungeons = suffixCacheLvl50Log,
  goalFilters = {
    quests = true, turnIns = true,
    availableQuests = not suffixCacheLvl50Log,
    availableQuestNPC = not suffixCacheLvl50Log,
    availableQuestMobDrops = false,
    availableQuestOther = not suffixCacheLvl50Log,
    pvpQuests = suffixCacheLvl50Log,
    includeDungeons = suffixCacheLvl50Log,
    bookQuests = suffixCacheLvl50Log,
    classSkills = not suffixCacheLvl50Log,
    flightPathsUndiscovered = false,
  },
}
if mode == "quest-range" or mode == "map-batch" or mode == "pickup-window"
  or mode == "incremental-window" then
  settings.constraints = {
    planningHorizonLevels = questLevelMax - 1,
    minimumQuestXPPercent = 0,
  }
  settings.goalFilters.classSkills = false
end

local algorithms = (mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "same-map" or mode == "map-batch"
    or mode == "quest-range" or mode == "pickup-window"
    or mode == "incremental-window"
    or mode == "travel"
    or mode == "memo" or mode == "frames" or suffixCacheBenchmark
    or mode == "objective-location"
    or mode == "actions"
    or mode == "branches" or mode == "region" or mode == "long")
  and { "depthFirst" }
  or { "depthFirst", "aStar", "dijkstra" }
local searchOrders = (mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "same-map" or mode == "map-batch"
    or mode == "quest-range" or mode == "pickup-window"
    or mode == "incremental-window"
    or mode == "travel"
    or mode == "memo" or mode == "frames" or suffixCacheBenchmark
    or mode == "objective-location"
    or mode == "actions"
    or mode == "branches" or mode == "region" or mode == "long")
  and { "nearest" }
  or { "nearest", "input" }
local delayWeights = (mode == "penalty" or mode == "hotspot")
  and penaltyWeights or { 0 }
local candidateOrders = mode == "ttc" and { "nearest", "questCompletion" }
  or mode == "lookahead" and { "nearest", "lookahead" }
  or mode == "hotspot" and { "nearest", "hotspot" }
  or mode == "same-map"
    and { "nearest", "sameMapFirst", "sameMapFirst", "nearest" }
  or mode == "map-batch"
    and { "nearest", "mapBatchFirst", "mapBatchFirst", "nearest" }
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
                for _, reuseSolvedStateSuffixes in ipairs(suffixCacheModes) do
                for _, questPickupLevelGates in ipairs(pickupGateModes) do
                for _, objectiveLocationPolicy in ipairs(objectiveLocationPolicies) do
                configurations[#configurations + 1] = {
                  searchAlgorithm = algorithm,
                  searchOrder = searchOrder,
                  candidateOrder = candidateOrder,
                  hotspotPenaltySeconds = mode == "hotspot" and delayWeight or nil,
                  sameMapPreferenceSeconds = candidateOrder == "sameMapFirst"
                    and sameMapPreferenceSeconds or nil,
                  mapBatchPreferenceSeconds = candidateOrder == "mapBatchFirst"
                    and mapBatchPreferenceSeconds or nil,
                  questLevelMin = (mode == "quest-range" or mode == "map-batch"
                    or mode == "pickup-window" or mode == "incremental-window")
                    and questLevelMin or nil,
                  questLevelMax = (mode == "quest-range" or mode == "map-batch"
                    or mode == "pickup-window" or mode == "incremental-window")
                    and questLevelMax or nil,
                  planningHorizonLevels = (mode == "quest-range" or mode == "map-batch"
                    or mode == "pickup-window" or mode == "incremental-window")
                    and questLevelMax - 1 or nil,
                  questPickupLevelGates = questPickupLevelGates,
                  questPickupWindowLevels = questPickupWindowLevels,
                  objectiveLocationPolicy = objectiveLocationPolicy or nil,
                  seedWithGreedy = seedWithGreedy,
                  readyQuestDelayPenaltyWeight = mode == "penalty" and delayWeight or 0,
                  minimumImprovementSeconds = minimumImprovementSeconds,
                  firstSolutionOnly = mode == "first",
                  maxExpansions = (mode == "budget" or mode == "prune" or mode == "penalty"
                      or mode == "ttc" or mode == "lookahead" or mode == "hotspot"
                      or mode == "travel" or mode == "memo" or mode == "frames"
                      or suffixCacheBenchmark
                      or mode == "objective-location"
                      or mode == "actions" or mode == "branches"
                      or mode == "region" or mode == "same-map"
                      or mode == "map-batch" or mode == "quest-range"
                      or mode == "pickup-window"
                      or mode == "incremental-window" or mode == "long")
                    and expansionBudget or nil,
                  maxMemoizedStates = memoLimit or nil,
                  reuseDFSNodeFrames = reuseDFSNodeFrames,
                  reuseSolvedStateSuffixes = reuseSolvedStateSuffixes,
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
    end
  end
end
if mode == "incremental-window" then
  local template = configurations[1]
  configurations = {}
  for _, strategy in ipairs({ "single", "staged", "staged", "single" }) do
    local configuration = {}
    for key, value in pairs(template) do configuration[key] = value end
    configuration.incrementalStrategy = strategy
    configurations[#configurations + 1] = configuration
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
local function collectQuestIDsInRange(
    stops, minimumLevel, maximumLevel, eligible, unknown, observedLevels)
  for _, stop in ipairs(stops or {}) do
    local questID = tonumber(stop.questID)
    if questID then
      local questLevel = tonumber(stop.questLevel)
      if questLevel then
        observedLevels[questID] = questLevel
        if questLevel >= minimumLevel and questLevel <= maximumLevel then
          eligible[questID] = true
        end
      else
        unknown[questID] = true
      end
    end
  end
end
local function keepQuestIDsInRange(stops, eligible)
  local filtered = {}
  for _, stop in ipairs(stops or {}) do
    local questID = tonumber(stop.questID)
    if not questID or eligible[questID] then
      filtered[#filtered + 1] = stop
    end
  end
  return filtered
end
local function IncrementalIncumbent(previousRoute, currentRoute)
  if type(previousRoute) ~= "table" or #previousRoute == 0 then return nil end
  local currentByKey, choices, seen = {}, {}, {}
  for _, stop in ipairs(currentRoute or {}) do
    if type(stop) == "table" and type(stop.routeKey) == "string" then
      currentByKey[stop.routeKey] = stop
    end
  end
  local function add(stop)
    local routeKey = type(stop) == "table" and stop.routeKey
    if type(routeKey) == "string" and currentByKey[routeKey] and not seen[routeKey] then
      seen[routeKey] = true
      choices[#choices + 1] = {
        routeKey = routeKey,
        hearthstone = stop.hearthstoneBefore == true,
        estimatedTravelSeconds = tonumber(stop.estimatedTravelSeconds),
        estimatedTaskSeconds = tonumber(stop.estimatedTaskSeconds),
      }
    end
  end
  for _, stop in ipairs(previousRoute) do add(stop) end
  for _, stop in ipairs(currentRoute or {}) do add(stop) end
  return #choices > 0 and choices or nil
end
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
  options.questPickupLevelGates =
    activeRun.configuration.questPickupLevelGates == true
  options.questPickupWindowLevels =
    activeRun.configuration.questPickupWindowLevels
  if suffixCacheLvl50Log and not activeRun.logbookSummary then
    local questIDs, taskKinds = {}, {}
    for _, stop in ipairs(route or {}) do
      local questID = tonumber(stop.questID or stop.ownerQuestID)
      if questID then questIDs[questID] = true end
      local kind = tostring(stop.kind or "unknown")
      taskKinds[kind] = (taskKinds[kind] or 0) + 1
    end
    local questCount = 0
    for _ in pairs(questIDs) do questCount = questCount + 1 end
    activeRun.logbookSummary = true
    print(string.format(
      "lvl50 quest-log-only inputs: %d route stops across %d quest IDs.",
      #route, questCount))
    for kind, count in pairs(taskKinds) do
      print(string.format("  %s: %d", kind, count))
    end
    io.stdout:flush()
  end
  if activeRun.configuration.questLevelMin ~= nil then
    local minimumLevel = activeRun.configuration.questLevelMin
    local maximumLevel = activeRun.configuration.questLevelMax
    local eligibleQuestIDs, unknownQuestIDs, observedQuestLevels = {}, {}, {}
    local routeStopsBefore = #route
    local potentialStopsBefore = type(options.potentialStops) == "table"
      and #options.potentialStops or 0
    collectQuestIDsInRange(route, minimumLevel, maximumLevel,
      eligibleQuestIDs, unknownQuestIDs, observedQuestLevels)
    collectQuestIDsInRange(options.potentialStops, minimumLevel, maximumLevel,
      eligibleQuestIDs, unknownQuestIDs, observedQuestLevels)
    route = keepQuestIDsInRange(route, eligibleQuestIDs)
    if type(options.potentialStops) == "table" then
      options.potentialStops =
        keepQuestIDsInRange(options.potentialStops, eligibleQuestIDs)
    end
    if mode == "incremental-window" then
      options.initialIncumbent = IncrementalIncumbent(
        activeRun.previousRoute, route)
      activeRun.initialIncumbentProvided = options.initialIncumbent ~= nil
    end
    activeRun.questRangeStats = {
      minimumLevel = minimumLevel,
      maximumLevel = maximumLevel,
      routeStopsBefore = routeStopsBefore,
      routeStopsAfter = #route,
      potentialStopsBefore = potentialStopsBefore,
      potentialStopsAfter = type(options.potentialStops) == "table"
        and #options.potentialStops or 0,
      discoveredStopsBefore = 0,
      discoveredStopsAfter = 0,
      unknownQuestLevels = 0,
    }
    activeRun.questRangeEligibleQuestIDs = eligibleQuestIDs
    activeRun.questRangeUnknownQuestIDs = unknownQuestIDs
    activeRun.questRangeObservedQuestLevels = observedQuestLevels
    local discoverStops = options.discoverStops
    if type(discoverStops) == "function" then
      options.discoverStops = function(...)
        local stops, availability, reason, warning = discoverStops(...)
        if type(stops) == "table" then
          activeRun.questRangeStats.discoveredStopsBefore =
            activeRun.questRangeStats.discoveredStopsBefore + #stops
          collectQuestIDsInRange(stops, minimumLevel, maximumLevel,
            eligibleQuestIDs, unknownQuestIDs, observedQuestLevels)
          stops = keepQuestIDsInRange(stops, eligibleQuestIDs)
          activeRun.questRangeStats.discoveredStopsAfter =
            activeRun.questRangeStats.discoveredStopsAfter + #stops
        end
        return stops, availability, reason, warning
      end
    end
  end
  if activeRun.configuration.candidateOrder == "questCompletion"
    or activeRun.configuration.candidateOrder == "lookahead"
    or activeRun.configuration.candidateOrder == "hotspot"
    or activeRun.configuration.candidateOrder == "sameMapFirst"
    or activeRun.configuration.candidateOrder == "mapBatchFirst" then
    options.candidateOrder = activeRun.configuration.candidateOrder
    options.hotspotPenaltySeconds = activeRun.configuration.hotspotPenaltySeconds
    options.sameMapPreferenceSeconds =
      activeRun.configuration.sameMapPreferenceSeconds
    options.mapBatchPreferenceSeconds =
      activeRun.configuration.mapBatchPreferenceSeconds
  end
  if activeRun.configuration.maxMemoizedStates then
    options = options or {}
    options.maxMemoizedStates = activeRun.configuration.maxMemoizedStates
  end
  if activeRun.configuration.reuseSolvedStateSuffixes ~= nil then
    options.reuseSolvedStateSuffixes =
      activeRun.configuration.reuseSolvedStateSuffixes
  end
  if activeRun.configuration.regionGateMode then
    options.regionGateMode = activeRun.configuration.regionGateMode
  end
  if activeRun.configuration.objectiveLocationPolicy then
    options.objectiveLocationPolicy =
      activeRun.configuration.objectiveLocationPolicy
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
      if mode == "pickup-window" then
        local components, travelSeconds, taskSeconds = {}, 0, 0
        for _, stop in ipairs(result or {}) do
          local stopTravel = tonumber(stop.estimatedTravelSeconds) or 0
          local stopTask = tonumber(stop.estimatedTaskSeconds) or 0
          travelSeconds = travelSeconds + stopTravel
          taskSeconds = taskSeconds + stopTask
          components[#components + 1] = {
            routeKey = stop.routeKey,
            task = stop.questTitle or stop.objectiveText or stop.name or stop.kind,
            activity = stop.objectiveTaskType,
            required = stop.objectiveRequired,
            current = stop.objectiveCurrent,
            playerLevel = stop.playerLevelBefore,
            pointRecordID = type(stop.point) == "table" and stop.point.recordID,
            mobTargets = stop.mobXPTargets,
            travelSeconds = stopTravel,
            taskSeconds = stopTask,
            totalSeconds = stopTravel + stopTask,
          }
        end
        table.sort(components, function(left, right)
          return left.totalSeconds > right.totalSeconds
        end)
        print(string.format(
          "PICKUP_WINDOW_COST gate=%s improvement=%d cost=%.3f travel=%.3f task=%.3f stops=%d",
          tostring(activeRun.configuration.questPickupLevelGates),
          activeRun.metrics.improvements, solution.costSeconds,
          travelSeconds, taskSeconds, #components))
        for index = 1, math.min(3, #components) do
          local component = components[index]
          print(string.format(
            "  PICKUP_WINDOW_LARGEST routeKey=%s task=%s activity=%s required=%s current=%s playerLevel=%s pointRecordID=%s travel=%.3f taskSeconds=%.3f total=%.3f",
            tostring(component.routeKey), tostring(component.task),
            tostring(component.activity), tostring(component.required),
            tostring(component.current), tostring(component.playerLevel),
            tostring(component.pointRecordID),
            component.travelSeconds, component.taskSeconds,
            component.totalSeconds))
          for _, target in ipairs(component.mobTargets or {}) do
            print(string.format(
              "    PICKUP_WINDOW_TARGET npcID=%s minLevel=%s maxLevel=%s dropRatePercent=%s",
              tostring(target.npcID), tostring(target.minLevel),
              tostring(target.maxLevel), tostring(target.dropRatePercent)))
          end
        end
        io.stdout:flush()
      end
      if suffixCacheLvl50Log then
        activeRun.incumbents[#activeRun.incumbents + 1] = {
          costSeconds = solution.costSeconds,
          expandedStates = solution.expandedStates,
          elapsedSeconds = solution.elapsedSeconds,
        }
        print(string.format(
          "lvl50 incumbent %d: expanded=%d elapsed=%.3fs cost=%.3fs",
          activeRun.metrics.improvements, solution.expandedStates,
          solution.elapsedSeconds, solution.costSeconds))
        io.stdout:flush()
      end
      if activeRun.actionCandidateCounts then
        activeRun.actionCandidateCounts:ObserveSolution(info)
      end
      solution.routeKeys = {}
      local sourceMapSequence, sourceMapTransitions = {}, 0
      local previousSourceMap
      for _, stop in ipairs(result or {}) do
        solution.routeKeys[#solution.routeKeys + 1] = stop.routeKey
        if mode == "same-map" then
          local point = type(stop.point) == "table" and stop.point
          local sourceMap = point and point.zone
          if sourceMap == nil then
            previousSourceMap = nil
          else
            sourceMap = tostring(sourceMap)
            if previousSourceMap and previousSourceMap ~= sourceMap then
              sourceMapTransitions = sourceMapTransitions + 1
            end
            if previousSourceMap ~= sourceMap then
              sourceMapSequence[#sourceMapSequence + 1] = sourceMap
            end
            previousSourceMap = sourceMap
          end
        end
      end
      if mode == "same-map" then
        solution.sourceMapSequence = sourceMapSequence
        solution.sourceMapTransitions = sourceMapTransitions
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
  if activeRun.questRangeStats then
    for questID in pairs(activeRun.questRangeUnknownQuestIDs) do
      if not activeRun.questRangeEligibleQuestIDs[questID] then
        activeRun.questRangeStats.unknownQuestLevels =
          activeRun.questRangeStats.unknownQuestLevels + 1
      end
    end
    local questCountsByLevel = {}
    local eligibleQuestCount, excludedQuestCount = 0, 0
    for questID, questLevel in pairs(activeRun.questRangeObservedQuestLevels) do
      if activeRun.questRangeEligibleQuestIDs[questID] then
        eligibleQuestCount = eligibleQuestCount + 1
        local levelKey = tostring(questLevel)
        questCountsByLevel[levelKey] = (questCountsByLevel[levelKey] or 0) + 1
      else
        excludedQuestCount = excludedQuestCount + 1
      end
    end
    activeRun.questRangeStats.eligibleQuestCount = eligibleQuestCount
    activeRun.questRangeStats.excludedQuestCount = excludedQuestCount
    activeRun.questRangeStats.questCountsByLevel = questCountsByLevel
  end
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
  or mode == "same-map"
    and string.format("%d A-B-B-A same-map-order configurations on lvl1human with a %d-second preference and a %d-expansion budget.",
      #configurations, sameMapPreferenceSeconds, expansionBudget)
  or mode == "map-batch"
    and string.format("%d A-B-B-A map-batch-order configurations on lvl1human, quest levels 0-10, with a %d-second preference and a %d-expansion budget.",
      #configurations, mapBatchPreferenceSeconds, expansionBudget)
  or mode == "quest-range"
    and string.format("%d quest-level %d-%d configurations on lvl1human with a %d-expansion budget.",
      #configurations, questLevelMin, questLevelMax, expansionBudget)
  or mode == "pickup-window"
    and string.format("%d A-B-B-A rolling pickup-window configurations on lvl1human, quest levels %d-%d, source horizon %d, window %d, with a %d-expansion budget.",
      #configurations, questLevelMin, questLevelMax, questLevelMax - 1,
      questPickupWindowLevels, expansionBudget)
  or mode == "memo"
    and string.format("%d memo-cap configurations on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "frames"
    and string.format("%d DFS frame-reuse configurations on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or mode == "suffix-cache"
    and string.format("%d DFS solved-suffix-cache A-B-B-A configurations on lvl1human with a %d-expansion budget.",
      #configurations, expansionBudget)
  or suffixCacheLvl50Log
    and string.format("%d DFS solved-suffix-cache A-B-B-A configurations using only the lvl50 quest log, with a %d-expansion budget.",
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
  or mode == "incremental-window"
    and string.format("%d A-B-B-A single-versus-incremental quest-level 1-10 searches; staged windows start at 1-5 and add one level per search, with a %d-expansion budget per window.",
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
  if mode == "incremental-window" then
    local stageMaxLevels = configuration.incrementalStrategy == "single"
      and { 10 } or { 5, 6, 7, 8, 9, 10 }
    local stages, previousRoute = {}, nil
    local runWallStartedAt, runCpuStartedAt = os.time(), os.clock()
    print(string.format("incremental-window run %d/%d: strategy=%s",
      index, #configurations, configuration.incrementalStrategy))
    io.stdout:flush()
    for stageIndex, maximumLevel in ipairs(stageMaxLevels) do
      collectgarbage("collect")
      configuration.questLevelMin = 1
      configuration.questLevelMax = maximumLevel
      configuration.planningHorizonLevels = maximumLevel - 1
      local stageSettings = {}
      for key, value in pairs(settings) do stageSettings[key] = value end
      stageSettings.constraints = {}
      for key, value in pairs(settings.constraints or {}) do
        stageSettings.constraints[key] = value
      end
      stageSettings.constraints.planningHorizonLevels = maximumLevel - 1
      stageSettings.constraints.minimumQuestXPPercent = 0

      activeRun = {
        configuration = configuration,
        runID = os.date("!%Y%m%dT%H%M%SZ") .. "-" .. tostring(os.time()),
        incumbents = {},
        previousRoute = previousRoute,
        stageIndex = stageIndex,
      }
      local stageWallStartedAt, stageCpuStartedAt = os.time(), os.clock()
      local stageWallTimestamp = os.date("!%Y-%m-%dT%H:%M:%SZ")
      print(string.format(
        "  window %d: quest levels 1-%d, budget=%d expansions%s",
        stageIndex, maximumLevel, configuration.maxExpansions,
        previousRoute and ", prior route supplied as incumbent seed" or ""))
      io.stdout:flush()
      local buildStartedAt = os.clock()
      local ok, snapshot = pcall(runtime.build_plan, runtime, state, {
        settings = stageSettings,
        searchAlgorithm = configuration.searchAlgorithm,
        searchOrder = configuration.searchOrder,
        seedWithGreedy = configuration.seedWithGreedy,
        readyQuestDelayPenaltyWeight =
          configuration.readyQuestDelayPenaltyWeight,
        minimumImprovementSeconds = configuration.minimumImprovementSeconds,
        firstSolutionOnly = false,
        captureSearchTree = true,
        maxExpansions = configuration.maxExpansions,
      })
      local buildElapsedSeconds = os.clock() - buildStartedAt
      local stageWallElapsedSeconds = os.difftime(os.time(), stageWallStartedAt)
      local failedSearchError = not ok and tostring(snapshot) or nil
      if not ok and (type(activeRun.info) ~= "table"
        or not activeRun.metrics or not activeRun.startedAt
        or not activeRun.finishedAt) then
        history:write(json.Encode({
          mode = mode, run = index, stage = stageIndex,
          parameters = configuration, error = tostring(snapshot),
        }), "\n")
        history:flush()
        history:close()
        error(snapshot, 0)
      end
      local info = failedSearchError and activeRun.info
        or type(snapshot.summary) == "table"
        and snapshot.summary.goalSearch or activeRun.info
      if type(info) ~= "table" or not activeRun.metrics
        or not activeRun.finishedAt then
        history:close()
        error("The incremental-window stage did not produce search metrics.", 0)
      end
      local searchElapsedSeconds = activeRun.finishedAt - activeRun.startedAt
      local route = not failedSearchError and type(snapshot.route) == "table"
        and snapshot.route or {}
      if not activeRun.metrics.best and #route > 0
        and tonumber(info.bestEstimatedSeconds) then
        activeRun.metrics:Observe(info, searchElapsedSeconds)
      end
      local stageOutcome = activeRun.metrics:Finish(info, searchElapsedSeconds)
      local routeKeys = {}
      for _, stop in ipairs(route) do
        if type(stop) == "table" and type(stop.routeKey) == "string" then
          routeKeys[#routeKeys + 1] = stop.routeKey
        end
      end
      local routePartial = info.partial == true
        or (type(route.goalSearch) == "table"
          and route.goalSearch.partial == true)
      local hasCompleteRoute = #route > 0 and not routePartial
      local stage = {
        questLevelMin = 1,
        questLevelMax = maximumLevel,
        planningHorizonLevels = maximumLevel - 1,
        buildElapsedSeconds = buildElapsedSeconds,
        searchElapsedSeconds = searchElapsedSeconds,
        wallStartedAtUtc = stageWallTimestamp,
        wallElapsedSeconds = stageWallElapsedSeconds,
        expandedStates = stageOutcome.searchedExpandedStates,
        exact = stageOutcome.exact,
        status = stageOutcome.status,
        error = failedSearchError,
        bestCostSeconds = stageOutcome.best
          and stageOutcome.best.costSeconds or tonumber(info.bestEstimatedSeconds),
        bestRouteStopCount = #route,
        bestExpandedStates = stageOutcome.best
          and stageOutcome.best.expandedStates or nil,
        improvements = stageOutcome.improvements,
        partialRoute = routePartial,
        partialRouteEligibleForPublication = stageIndex == 1
          and stageOutcome.exact and hasCompleteRoute,
        initialIncumbentProvided = activeRun.initialIncumbentProvided == true,
        initialIncumbentUsed = info.initialIncumbentUsed == true,
        initialIncumbentError = info.initialIncumbentError,
        routeKeys = routeKeys,
        questLevelRange = activeRun.questRangeStats,
      }
      stages[#stages + 1] = stage
      previousRoute = hasCompleteRoute and route or nil
      print(string.format(
        "  result: status=%s exact=%s expanded=%d search=%.3fs wall=%ds cost=%s stops=%d incumbent=%s%s",
        tostring(stage.status), tostring(stage.exact),
        tonumber(stage.expandedStates) or 0, stage.searchElapsedSeconds,
        stage.wallElapsedSeconds,
        stage.bestCostSeconds and string.format("%.3f", stage.bestCostSeconds)
          or "none",
        stage.bestRouteStopCount,
        tostring(stage.initialIncumbentUsed),
        failedSearchError and "; error="
          .. string.sub(string.gsub(failedSearchError, "%s+", " "), 1, 180)
          or ""))
      io.stdout:flush()
      activeRun = nil
    end
    configuration.questLevelMin = 1
    configuration.questLevelMax = 10
    configuration.planningHorizonLevels = 9
    local finalStage = stages[#stages]
    local totalExpandedStates, totalSearchElapsedSeconds = 0, 0
    local totalBuildElapsedSeconds = 0
    for _, stage in ipairs(stages) do
      totalExpandedStates = totalExpandedStates + (stage.expandedStates or 0)
      totalSearchElapsedSeconds =
        totalSearchElapsedSeconds + (stage.searchElapsedSeconds or 0)
      totalBuildElapsedSeconds =
        totalBuildElapsedSeconds + (stage.buildElapsedSeconds or 0)
    end
    local result = {
      strategy = configuration.incrementalStrategy,
      measure = "incrementalQuestLevelWindowSearch",
      fixture = "lvl1human",
      questLevelRange = { minimum = 1, maximum = 10 },
      windowLevels = configuration.incrementalStrategy == "staged" and 5 or nil,
      expansionBudgetPerWindow = configuration.maxExpansions,
      maximumTotalExpansionBudget =
        configuration.maxExpansions * #stageMaxLevels,
      stages = stages,
      totalExpandedStates = totalExpandedStates,
      totalSearchElapsedSeconds = totalSearchElapsedSeconds,
      totalBuildElapsedSeconds = totalBuildElapsedSeconds,
      totalWallElapsedSeconds = os.difftime(os.time(), runWallStartedAt),
      exactForLevels1To10 = finalStage and finalStage.exact or false,
      finalBestCostSeconds = finalStage and finalStage.bestCostSeconds or nil,
      finalBestRouteStopCount = finalStage and finalStage.bestRouteStopCount or 0,
      finalRouteKeys = finalStage and finalStage.routeKeys or {},
      firstWindowPartialRouteEligibleForPublication =
        stages[1] and stages[1].partialRouteEligibleForPublication or false,
      costModel = "taskAndTravel",
      searchAlgorithm = configuration.searchAlgorithm,
      searchOrder = configuration.searchOrder,
      seedWithGreedy = configuration.seedWithGreedy,
      firstSolutionOnly = false,
      runCpuElapsedSeconds = os.clock() - runCpuStartedAt,
      parameters = configuration,
    }
    local record = json.Encode({ mode = mode, run = index, result = result })
    assert(history:write(record, "\n"))
    assert(history:flush())
    print(record)
    io.stdout:flush()
  else
  collectgarbage("collect")
  activeRun = {
    configuration = configuration,
    runID = os.date("!%Y%m%dT%H%M%SZ") .. "-" .. tostring(os.time()),
    incumbents = {},
  }
  if suffixCacheLvl50Log then
    print(string.format("lvl50 run %d/%d: reuseSolvedStateSuffixes=%s",
      index, #configurations, tostring(configuration.reuseSolvedStateSuffixes)))
    io.stdout:flush()
  elseif mode == "pickup-window" then
    print(string.format(
      "pickup-window run %d/%d: enabled=%s window=%d",
      index, #configurations, tostring(configuration.questPickupLevelGates),
      configuration.questPickupWindowLevels))
    io.stdout:flush()
  elseif mode == "objective-location" then
    print(string.format("objective-location run %d/%d: policy=%s",
      index, #configurations, configuration.objectiveLocationPolicy))
    io.stdout:flush()
  end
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
  outcome.questPickupLevelGates = configuration.questPickupLevelGates
  outcome.questPickupWindowLevels = configuration.questPickupWindowLevels
  outcome.objectiveLocationPolicy = configuration.objectiveLocationPolicy
  outcome.seedExpandedStates = tonumber(info.seedExpandedStates) or 0
  outcome.reuseDFSNodeFrames = info.reuseDFSNodeFrames
  outcome.dfsNodeFrameCount = info.dfsNodeFrameCount
  outcome.dfsNodeFrameReuseCount = info.dfsNodeFrameReuseCount
  outcome.memoizedStates = info.memoizedStates
  outcome.memoizationResets = info.memoizationResets
  outcome.memoizedStatePrunes = info.memoizedStatePrunes
  outcome.solvedStateSuffixCacheHits = info.solvedStateSuffixCacheHits
  outcome.solvedStateSuffixCacheAvoidedExpansions =
    info.solvedStateSuffixCacheAvoidedExpansions
  outcome.solvedStateSuffixCacheStates = info.solvedStateSuffixCacheStates
  outcome.solvedStateSuffixCacheResets = info.solvedStateSuffixCacheResets
  outcome.knownStateSuffixCandidates = info.knownStateSuffixCandidates
  outcome.knownStateSuffixCandidateImprovements =
    info.knownStateSuffixCandidateImprovements
  outcome.lowerBoundPrunes = info.lowerBoundPrunes
  outcome.regionGateMode = info.regionGateMode
  outcome.regionGateSkippedCandidates = info.regionGateSkippedCandidates
  outcome.mapBatchRegionCount = info.mapBatchRegionCount
  outcome.mapBatchMaxWork = info.mapBatchMaxWork
  outcome.mapBatchPreferenceSeconds = info.mapBatchPreferenceSeconds
  outcome.persistedIncumbents = activeRun.persistedIncumbents or 0
  outcome.publishedBestArtifacts = activeRun.publishedBestArtifacts or 0
  outcome.averageLowerBoundGapSeconds = info.averageLowerBoundGapSeconds
  outcome.maximumLowerBoundGapSeconds = info.maximumLowerBoundGapSeconds
  outcome.parameters = configuration
  outcome.incumbents = suffixCacheLvl50Log and activeRun.incumbents or nil
  outcome.questLevelRange = activeRun.questRangeStats
  if activeRun.actionCandidateCounts then
    outcome.actionCandidateCounts = activeRun.actionCandidateCounts:Finish()
  end
  if activeRun.actionExpansionCounts then
    outcome.actionExpansionCounts = activeRun.actionExpansionCounts:Finish()
  end
  if mode == "prune" or mode == "penalty" or mode == "ttc" or mode == "lookahead"
    or mode == "hotspot" or mode == "travel"
    or mode == "same-map"
    or mode == "map-batch"
    or mode == "quest-range" or mode == "pickup-window"
    or mode == "memo" or mode == "frames" or suffixCacheBenchmark
    or mode == "actions"
    or mode == "branches" or mode == "region"
    or mode == "objective-location" or mode == "long" then
    if not outcome.best then
      history:close()
      error("The benchmark did not find a complete route.", 0)
    end
    outcome.measure = "bestWithinBudget"
    outcome.costModel = travelOnly and "travelOnly" or "taskAndTravel"
    if not suffixCacheLvl50Log and mode ~= "pickup-window" then
      outcome.first = nil
    end
    outcome.firstOptimal = nil
  end
  if mode == "actions" then
    outcome.measure = "actionCandidateCounts"
  elseif mode == "branches" then
    outcome.measure = "actionExpansionCounts"
  elseif mode == "region" then
    outcome.measure = "regionGatedBestWithinBudget"
  elseif mode == "same-map" then
    outcome.measure = "sameMapOrderedBestWithinBudget"
  elseif mode == "map-batch" then
    outcome.measure = "mapBatchOrderedBestWithinBudget"
  elseif mode == "quest-range" then
    outcome.measure = "questLevelRangeBestWithinBudget"
  elseif mode == "pickup-window" then
    outcome.measure = "rollingPickupWindowBestWithinBudget"
  elseif mode == "objective-location" then
    outcome.measure = "objectiveLocationSelectionBestWithinBudget"
  elseif suffixCacheBenchmark then
    outcome.measure = "solvedStateSuffixCacheBestWithinBudget"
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
end

history:close()
