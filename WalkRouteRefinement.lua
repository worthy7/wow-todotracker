local _, ToDo = ...
ToDo.WalkRouteRefinement = ToDo.WalkRouteRefinement or {}

local Refinement = ToDo.WalkRouteRefinement
local cache = {}
local cacheCount = 0
local cacheClock = 0
local cacheAPI
local cacheMovementProfile
local activeWorker
local backgroundGeneration = 0
local backgroundResume
local MAX_CACHE_ENTRIES = 768
local PROGRESS_BATCH_SIZE = 16

local function port(name)
  local ports = ToDo.Ports
  if type(ports) == "table" and type(ports.Get) == "function" then
    return ports.Get(name)
  end
end

local function IsNumber(value)
  return type(value) == "number" and value == value and value > -math.huge
    and value < math.huge
end

local function Clamp(value, minimum, maximum, fallback)
  value = tonumber(value)
  if not IsNumber(value) then value = fallback end
  return math.floor(math.max(minimum, math.min(maximum, value)) + 0.5)
end

local function Clock()
  local api = port("wow")
  return type(api) == "table" and type(api.debugprofilestop) == "function"
      and api.debugprofilestop()
    or type(api) == "table" and type(api.GetTime) == "function"
      and api.GetTime() * 1000 or 0
end

local function HasWorldPoint(point)
  return type(point) == "table" and IsNumber(point.c)
    and IsNumber(point.x) and IsNumber(point.y)
end

local function PairKey(fromID, toID)
  return tostring(fromID) .. ">" .. tostring(toID)
end

local function ReadCache(key)
  local entry = cache[key]
  if not entry then return false, nil end
  cacheClock = cacheClock + 1
  entry.used = cacheClock
  return true, entry.value
end

local function TrimCache(limit)
  while cacheCount > limit do
    local oldestKey, oldestUse
    for existingKey, entry in pairs(cache) do
      if not oldestUse or entry.used < oldestUse then
        oldestKey, oldestUse = existingKey, entry.used
      end
    end
    if not oldestKey then break end
    cache[oldestKey] = nil
    cacheCount = cacheCount - 1
  end
end

local function WriteCache(key, value, limit)
  cacheClock = cacheClock + 1
  if not cache[key] then cacheCount = cacheCount + 1 end
  cache[key] = { value = value, used = cacheClock }
  TrimCache(math.max(MAX_CACHE_ENTRIES, tonumber(limit) or MAX_CACHE_ENTRIES))
end

function Refinement.NormalizeSettings(settings)
  settings = type(settings) == "table" and settings or {}
  local minimum = Clamp(settings.minDistance, 0, 5000, 200)
  local maximum = Clamp(settings.maxDistance, 0, 10000, 2000)
  if maximum < minimum then maximum = minimum end
  return {
    enabled = settings.enabled == true,
    minDistance = minimum,
    maxDistance = maximum,
    clusterRadius = Clamp(settings.clusterRadius, 0, 1000, 250),
  }
end

local function BuildContext(planner)
  local dataOK, data = pcall(planner.Data, planner)
  if not dataOK then
    return nil, nil, nil, "MapWise RoutePlanner:Data() failed: " .. tostring(data)
  end
  if type(data) ~= "table" or type(data.nodes) ~= "table" then
    return nil, nil, nil, "MapWise route data is unavailable for walking refinement."
  end

  local characterOK, character = pcall(planner.Character, planner)
  if not characterOK then
    return nil, nil, nil, "MapWise RoutePlanner:Character() failed: " .. tostring(character)
  end
  if type(character) ~= "table" or type(character.known) ~= "table" then
    return nil, nil, nil, "MapWise character flight-path data is unavailable."
  end

  local movementOK, movement = pcall(planner.Movement, planner)
  if not movementOK then
    return nil, nil, nil, "MapWise RoutePlanner:Movement() failed: " .. tostring(movement)
  end
  if type(movement) ~= "table" then
    return nil, nil, nil, "MapWise movement options are unavailable."
  end

  local game = port("wow")
  if type(game) ~= "table" or type(game.UnitFactionGroup) ~= "function" then
    return nil, nil, nil, "The player faction is unavailable for walking refinement."
  end
  local factionOK, playerFaction = pcall(game.UnitFactionGroup, "player")
  if not factionOK or (playerFaction ~= "Alliance" and playerFaction ~= "Horde") then
    return nil, nil, nil, "MapWise could not determine the player faction for walking refinement."
  end

  local known = {}
  for id, value in pairs(character.known) do known[id] = value end
  local context = {
    fac = playerFaction == "Horde" and "H" or "A",
    known = known,
    quotes = type(character.quotes) == "table" and character.quotes or {},
    movement = movement,
  }
  local movementParts = { context.fac }
  for _, option in ipairs(movement) do
    if type(option) == "table" and IsNumber(option.speed) and option.speed > 0 then
      movementParts[#movementParts + 1] = string.format("%s:%.3f:%.3f",
        tostring(option.name or ""), option.speed,
        IsNumber(option.cast) and option.cast or 0)
    end
  end
  if #movementParts == 1 then
    return nil, nil, nil, "MapWise returned no usable movement speeds for walking refinement."
  end
  return data, context, table.concat(movementParts, "|")
end

local function ClusterGroupKey(point, worker, api)
  local layer
  local survey = api.RouteCitySurvey
  if type(survey) == "table" and type(survey.Layer) == "function" then
    local ok, value = pcall(survey.Layer, survey, point)
    if ok then layer = value end
  end
  local role = type(worker.EndpointRoleKey) == "function"
    and worker:EndpointRoleKey(point) or ""
  return table.concat({
    tostring(point.c),
    tostring(point.zone),
    tostring(layer),
    tostring(role),
  }, ":")
end

local function MakeClusters(points, radius, worker, api)
  local clusters, groups, pointCluster = {}, {}, {}
  for _, point in ipairs(points) do
    local key = ClusterGroupKey(point, worker, api)
    local group = groups[key]
    if not group then
      group = {}
      groups[key] = group
    end
    local match
    for _, cluster in ipairs(group) do
      if worker.Distance(point, cluster.anchor) <= radius then
        match = cluster
        break
      end
    end
    if not match then
      match = { id = #clusters + 1, anchor = point, points = {} }
      clusters[#clusters + 1] = match
      group[#group + 1] = match
    end
    match.points[#match.points + 1] = point
    pointCluster[point] = match
  end

  for _, cluster in ipairs(clusters) do
    local sumX, sumY = 0, 0
    for _, point in ipairs(cluster.points) do
      sumX, sumY = sumX + point.x, sumY + point.y
    end
    local centerX, centerY = sumX / #cluster.points, sumY / #cluster.points
    local bestDistance
    for _, point in ipairs(cluster.points) do
      local dx, dy = point.x - centerX, point.y - centerY
      local distanceSquared = dx * dx + dy * dy
      if not bestDistance or distanceSquared < bestDistance then
        cluster.center = point
        bestDistance = distanceSquared
      end
    end
  end
  return clusters, pointCluster
end

local function CacheKey(profile, worker, from, to)
  return profile .. "|" .. worker:WalkKey(from, to)
end

function Refinement.BuildWalkingTimeModel(stops, origin, baselineWalkingTime, settings, report, onUpdate)
  settings = Refinement.NormalizeSettings(settings)
  if type(baselineWalkingTime) ~= "function" then
    return nil, nil, "The baseline walking-time model is unavailable."
  end

  local api = port("mapwise")
  local planner = type(api) == "table" and api.RoutePlanner
  if type(planner) ~= "table" then
    return nil, nil, "MapWise RoutePlanner is unavailable; walking refinement was skipped."
  end
  for _, name in ipairs({
    "Data", "Character", "Movement", "Distance", "WalkTime", "WalkKey", "PlanMode",
  }) do
    if type(planner[name]) ~= "function" then
      return nil, nil, "MapWise RoutePlanner does not expose " .. name
        .. "(); walking refinement was skipped."
    end
  end
  if not HasWorldPoint(origin) then
    return nil, nil, "MapWise did not provide a valid origin for walking refinement."
  end

  local data, context, movementProfile, contextError = BuildContext(planner)
  if not data then return nil, nil, contextError end
  local cacheResetReason
  if cacheAPI ~= api then
    if cacheCount > 0 then cacheResetReason = "MapWise endpoint changed" end
    cache = {}
    cacheCount = 0
    cacheMovementProfile = nil
    cacheAPI = api
  end
  if cacheMovementProfile and cacheMovementProfile ~= movementProfile and cacheCount > 0 then
    cache = {}
    cacheCount = 0
    cacheResetReason = cacheResetReason or "walking movement profile changed"
  end
  cacheMovementProfile = movementProfile
  local profile = movementProfile
  local worker = setmetatable({
    data = data,
    walkCache = {},
    accessCache = {},
    progress = {},
    terrain = {},
    roads = nil,
    quantum = 2,
    slice = Clock(),
  }, { __index = planner })

  local points, seenPoints = { origin }, { [origin] = true }
  for _, stop in ipairs(stops or {}) do
    if HasWorldPoint(stop.point) and not seenPoints[stop.point] then
      points[#points + 1] = stop.point
      seenPoints[stop.point] = true
    end
  end
  local clusters, pointCluster = MakeClusters(points, settings.clusterRadius, worker, api)
  local routeEdges = {}
  local previous = pointCluster[origin]
  for _, stop in ipairs(stops or {}) do
    local destination = pointCluster[stop.point]
    if previous and destination and previous ~= destination then
      routeEdges[PairKey(previous.id, destination.id)] = true
    end
    previous = destination or previous
  end

  local candidates = {}
  for _, from in ipairs(clusters) do
    for _, to in ipairs(clusters) do
      if from ~= to and from.center.c == to.center.c then
        local distance = worker.Distance(from.center, to.center)
        if IsNumber(distance) and distance >= settings.minDistance
          and distance <= settings.maxDistance then
          local key = PairKey(from.id, to.id)
          candidates[#candidates + 1] = {
            from = from,
            to = to,
            key = key,
            routeEdge = routeEdges[key] == true,
            crossZone = tostring(from.center.zone) ~= tostring(to.center.zone),
            distance = distance,
          }
        end
      end
    end
  end
  table.sort(candidates, function(left, right)
    if left.routeEdge ~= right.routeEdge then return left.routeEdge end
    if left.crossZone ~= right.crossZone then return left.crossZone end
    if left.distance ~= right.distance then return left.distance < right.distance end
    if left.from.id ~= right.from.id then return left.from.id < right.from.id end
    return left.to.id < right.to.id
  end)
  local cacheLimit = #candidates + MAX_CACHE_ENTRIES

  local routeCosts = {}
  local stats = {
    queries = 0,
    processedPairs = 0,
    cacheHits = 0,
    cachedFailures = 0,
    failedQueries = 0,
    candidates = #candidates,
    refinedPairs = 0,
    cacheResetReason = cacheResetReason,
  }
  local function walkingTimeModel(from, to)
    local fromCluster, toCluster = pointCluster[from], pointCluster[to]
    if not fromCluster or not toCluster or fromCluster == toCluster then
      return baselineWalkingTime(from, to)
    end
    local seconds = routeCosts[PairKey(fromCluster.id, toCluster.id)]
    if not IsNumber(seconds) then return baselineWalkingTime(from, to) end
    local fromOffset = planner:WalkTime(
      planner.Distance(from, fromCluster.center), context.movement)
    local toOffset = planner:WalkTime(
      planner.Distance(toCluster.center, to), context.movement)
    if not IsNumber(fromOffset) or not IsNumber(toOffset) then
      return baselineWalkingTime(from, to)
    end
    return fromOffset + seconds + toOffset
  end
  local updatePending
  local lastNotifiedQueries, lastNotifiedRefinedPairs = 0, 0
  local function NotifyUpdate(force)
    if type(onUpdate) == "function" and stats.refinedPairs > lastNotifiedRefinedPairs
      and (force == true or stats.queries - lastNotifiedQueries >= PROGRESS_BATCH_SIZE) then
      lastNotifiedQueries = stats.queries
      lastNotifiedRefinedPairs = stats.refinedPairs
      updatePending = onUpdate(walkingTimeModel, stats) == false
    end
  end

  local uncachedCandidates = {}
  activeWorker = worker
  for _, candidate in ipairs(candidates) do
    local key = CacheKey(profile, worker, candidate.from.center, candidate.to.center)
    local found, seconds = ReadCache(key)
    if found then
      stats.processedPairs = stats.processedPairs + 1
      if type(seconds) == "number" then
        stats.cacheHits = stats.cacheHits + 1
        stats.refinedPairs = stats.refinedPairs + 1
      else
        stats.cachedFailures = stats.cachedFailures + 1
      end
      routeCosts[candidate.key] = seconds
    else
      candidate.cacheKey = key
      uncachedCandidates[#uncachedCandidates + 1] = candidate
    end
  end
  NotifyUpdate(true)
  local lastReportedPairs = stats.processedPairs
  if type(report) == "function" and #candidates > 0 then
    report(stats.processedPairs, stats.candidates, stats.cacheHits, cacheResetReason)
  end
  TrimCache(math.max(MAX_CACHE_ENTRIES, cacheLimit - #uncachedCandidates))

  for _, candidate in ipairs(uncachedCandidates) do
    stats.queries = stats.queries + 1
    worker.slice = Clock()
    worker.quantum = 2
    local route = worker:PlanMode(candidate.from.center, candidate.to.center, "walk", context)
    if type(route) == "table" and not route.error and not route.pending
      and not route.directionOnly and IsNumber(route.seconds) and route.seconds >= 0 then
      seconds = route.seconds
    else
      seconds = false
      stats.failedQueries = stats.failedQueries + 1
    end
    WriteCache(candidate.cacheKey, seconds, cacheLimit)
    routeCosts[candidate.key] = seconds
    stats.processedPairs = stats.processedPairs + 1
    if type(seconds) == "number" then
      stats.refinedPairs = stats.refinedPairs + 1
      NotifyUpdate(false)
    end
    if type(report) == "function"
      and stats.processedPairs - lastReportedPairs >= PROGRESS_BATCH_SIZE then
      lastReportedPairs = stats.processedPairs
      report(stats.processedPairs, stats.candidates, stats.cacheHits, cacheResetReason)
    end
  end
  NotifyUpdate(true)
  if type(report) == "function" and lastReportedPairs < stats.processedPairs then
    report(stats.processedPairs, stats.candidates, stats.cacheHits, cacheResetReason)
  end
  if updatePending then
    updatePending = false
    if type(onUpdate) == "function" and stats.refinedPairs > 0 then
      updatePending = onUpdate(walkingTimeModel, stats) == false
    end
  end
  activeWorker = nil
  worker.quantum = nil
  worker.walkCache = nil
  worker.accessCache = nil
  worker.progress = nil
  worker.terrain = nil
  worker.roads = nil
  worker.data = nil

  if #candidates == 0 then
    return nil, stats, "No walking edges are within the configured distance limits."
  end
  if stats.refinedPairs == 0 then
    return nil, stats, "No usable MapWise walking paths were found for the selected edge range."
  end

  return walkingTimeModel, stats
end

function Refinement.CancelBackground()
  backgroundGeneration = backgroundGeneration + 1
  backgroundResume = nil
  activeWorker = nil
end

function Refinement.ResumeBackground()
  if backgroundResume then backgroundResume() end
end

function Refinement.StartBackground(stops, origin, baselineWalkingTime, settings, report,
    onUpdate, onFinish)
  local client = port("wow")
  if type(client) ~= "table" or type(client.After) ~= "function" then
    return false, "The game timer API is unavailable."
  end

  Refinement.CancelBackground()
  local generation = backgroundGeneration
  local worker = coroutine.create(function()
    return Refinement.BuildWalkingTimeModel(
      stops, origin, baselineWalkingTime, settings, report, onUpdate)
  end)
  local timerGeneration = 0
  local resume

  local function complete(success, model, stats, failure)
    if generation ~= backgroundGeneration then return end
    backgroundResume = nil
    Refinement.FinishRouteBuild()
    worker = nil
    if type(onFinish) == "function" then
      onFinish(success, model, stats, failure)
    end
  end

  local function scheduleResume()
    timerGeneration = timerGeneration + 1
    local scheduledGeneration = timerGeneration
    client:After(0, function()
      if scheduledGeneration == timerGeneration then resume() end
    end)
  end

  resume = function()
    if generation ~= backgroundGeneration then return end
    timerGeneration = timerGeneration + 1
    if ToDo.Ports.InCombat() then return end

    Refinement.BeforeRouteBuildResume()
    local ok, model, stats, failure = coroutine.resume(worker)
    if not ok then
      complete(false, nil, nil, model)
    elseif coroutine.status(worker) == "dead" then
      complete(true, model, stats, failure)
    else
      scheduleResume()
    end
  end

  backgroundResume = resume
  scheduleResume()
  return true
end

function Refinement.BeforeRouteBuildResume()
  if activeWorker then
    activeWorker.slice = Clock()
    activeWorker.quantum = 2
  end
end

function Refinement.FinishRouteBuild()
  activeWorker = nil
end
