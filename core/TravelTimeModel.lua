local _, ToDo = ...

local UNREACHABLE_TRAVEL_TIME = 1000000000
local NEARBY_PLAYER_STRAIGHT_WALK_YARDS = 400
local HUB_TRAVEL_MODEL_MESSAGE =
  "Calculating walking, flight, ship, and tram travel times..."
local ROUTE_ORDER_MESSAGE = "Optimizing route order and travel times..."
local TravelTimeModel = {}
ToDo.TravelTimeModel = TravelTimeModel
TravelTimeModel.UNREACHABLE_TRAVEL_TIME = UNREACHABLE_TRAVEL_TIME
TravelTimeModel.NEARBY_PLAYER_STRAIGHT_WALK_YARDS =
  NEARBY_PLAYER_STRAIGHT_WALK_YARDS

local function Number(value)
  return type(value) == "number" and value - value == 0
end

local function FlightHeapPush(heap, entry)
  local index = #heap + 1
  while index > 1 do
    local parent = math.floor(index / 2)
    if heap[parent].seconds <= entry.seconds then break end
    heap[index] = heap[parent]
    index = parent
  end
  heap[index] = entry
end

local function FlightHeapPop(heap)
  local first = heap[1]
  local last = table.remove(heap)
  if #heap > 0 then
    local index = 1
    while true do
      local left, right = index * 2, index * 2 + 1
      if left > #heap then break end
      local child = left
      if right <= #heap and heap[right].seconds < heap[left].seconds then
        child = right
      end
      if last.seconds <= heap[child].seconds then break end
      heap[index] = heap[child]
      index = child
    end
    heap[index] = last
  end
  return first
end

local function HasWorldPoint(point)
  return type(point) == "table" and Number(point.c)
    and Number(point.x) and Number(point.y)
end

function TravelTimeModel.ValidateStops(stops, origin, travelTime, options)
  options = type(options) == "table" and options or {}
  if type(stops) ~= "table" or not HasWorldPoint(origin)
    or type(travelTime) ~= "function" then
    return nil, "Travel preflight requires tasks, a valid origin, and a travel model."
  end
  local state = { knownFlightPaths = {}, flightPathStatuses = {} }
  for _, field in ipairs({ "knownFlightPaths", "flightPathStatuses" }) do
    for key, value in pairs(type(options.state) == "table"
      and type(options.state[field]) == "table" and options.state[field] or {}) do
      state[field][key] = value
    end
  end
  local groups, byKey = {}, {}
  for _, list in ipairs({ stops, options.potentialStops or {} }) do
    for _, stop in ipairs(list) do
      local key = type(stop.routeKey) == "string" and stop.routeKey or stop
      local group = byKey[key]
      if not group then
        group = { stop = stop, alternatives = {} }
        byKey[key] = group
        groups[#groups + 1] = group
      end
      group.alternatives[#group.alternatives + 1] = stop
    end
  end
  local function canReach(point)
    if not HasWorldPoint(point) then return false end
    for _, from in ipairs({ origin, options.hearthstoneAvailable
      and options.hearthstoneDestination or false }) do
      if HasWorldPoint(from) then
        if options.checkpoint then options.checkpoint() end
        local seconds
        if type(options.travelTimeForState) == "function" then
          seconds = options.travelTimeForState(from, point, state)
        else
          seconds = travelTime(from, point)
        end
        if Number(seconds) and seconds >= 0 and seconds < UNREACHABLE_TRAVEL_TIME then
          return true
        end
      end
    end
    return false
  end
  local function reachableStop(stop)
    if stop.noLocation == true then return true end
    if options.fixedPoints and HasWorldPoint(stop.point) then
      if canReach(stop.point) then return true, stop.point end
      return false
    end
    if canReach(stop.point) then return true, stop.point end
    for _, point in ipairs(type(stop.points) == "table" and stop.points or {}) do
      if canReach(point) then return true, point end
    end
    return false
  end
  local function projectFlightPath(stop)
    if stop.kind ~= "flightPath" then return end
    local id = tonumber(stop.flightPathID or stop.nodeID)
    if not id or id <= 0 or id ~= math.floor(id) then return end
    state.knownFlightPaths[id] = true
    state.flightPathStatuses[id] = "discovered"
  end
  local missing = {}
  for _, group in ipairs(groups) do
    if options.checkpoint then options.checkpoint() end
    local groupReachable = false
    for _, stop in ipairs(group.alternatives) do
      local stopReachable, reachablePoint = reachableStop(stop)
      if stopReachable then
        groupReachable = true
        if reachablePoint then projectFlightPath(stop) end
      end
    end
    if not groupReachable then
      local stop = group.stop
      local title = stop.questTitle or stop.name or stop.objectiveText or stop.routeKey or stop.kind or "Task"
      if stop.questID then title = title .. " (quest #" .. tostring(stop.questID) .. ")" end
      if stop.kind then title = title .. " [" .. tostring(stop.kind) .. "]" end
      local point = stop.point or type(stop.points) == "table" and stop.points[1]
      if HasWorldPoint(point) then title = title .. " (world " .. tostring(point.c) .. ")" end
      missing[#missing + 1] = title
    end
  end
  if #missing > 0 then
    return nil, string.format(
      "Travel preflight failed: %d task(s) have no modeled walking or transport connection: %s. "
        .. "The network may be incomplete; this does not prove they are unreachable in game.",
      #missing, table.concat(missing, "; ")), missing
  end
  return true
end

function TravelTimeModel.Build(options)
  options = type(options) == "table" and options or {}
  local geometry = options.geometry or ToDo.WorldGeometry
  local setProgress = type(options.setProgress) == "function"
    and options.setProgress or function() end
  local clearProgress = type(options.clearProgress) == "function"
    and options.clearProgress or function() end
  local yieldProgress = type(options.yield) == "function"
    and options.yield or function() end
  local writeLog = options.log
  local nowMilliseconds = options.nowMilliseconds
  if type(nowMilliseconds) ~= "function" then
    nowMilliseconds = function() return 0 end
  end
  local eventNowMilliseconds = options.eventNowMilliseconds
  if type(eventNowMilliseconds) ~= "function" then
    eventNowMilliseconds = nowMilliseconds
  end
  if type(geometry) ~= "table" or type(geometry.Distance) ~= "function"
    or type(geometry.WalkingDistance) ~= "function"
    or type(geometry.WalkTime) ~= "function" then
    return nil, "ToDo Tracker's local travel-time functions are unavailable."
  end
  local walkingDistance = geometry.WalkingDistance

  local data = options.mapWiseData
  if type(data) ~= "table" then
    return nil, "A cached MapWise transport snapshot is required for travel estimates."
  elseif type(data.nodes) ~= "table" then
    return nil, "Cached MapWise route data is missing its nodes table."
  end

  local movement = options.movement
  if type(movement) ~= "table" then
    return nil, "A captured movement snapshot is required for walking estimates."
  end
  local hasMovementSpeed = false
  for _, option in ipairs(movement) do
    if type(option) == "table" and Number(option.speed) and option.speed > 0 then
      hasMovementSpeed = true
      break
    end
  end
  if not hasMovementSpeed then
    return nil, "ToDo Tracker returned no usable movement speeds for walking estimates."
  end

  local playerFaction = options.playerFaction
  if playerFaction ~= "Alliance" and playerFaction ~= "Horde" then
    return nil, "A valid player faction is required for travel estimates."
  end

  local canYieldSetup = coroutine.running() ~= nil
    and type(options.yield) == "function"
  local setupWorkSinceClockCheck = 0
  local setupWorkSliceStartedAt = canYieldSetup and nowMilliseconds() or 0
  local function CheckpointSetupWork(workUnits)
    if not canYieldSetup then return end
    setupWorkSinceClockCheck = setupWorkSinceClockCheck
      + (Number(workUnits) and workUnits or 1)
    if setupWorkSinceClockCheck < 64 then return end
    setupWorkSinceClockCheck = 0
    if nowMilliseconds() - setupWorkSliceStartedAt < 5 then return end
    yieldProgress(HUB_TRAVEL_MODEL_MESSAGE)
    setupWorkSliceStartedAt = nowMilliseconds()
  end

  local faction = playerFaction == "Horde" and "H" or "A"
  local hubs, hubByKey, taxiByID, taxiByIDString = {}, {}, {}, {}
  local taxiPointsByID, taxiIDByString, initialTaxiIDs, transitEdges,
    flightEdges, flightRideGraph = {}, {}, {}, {}, {}, {}
  local function AddHub(key, point)
    if not HasWorldPoint(point) then return nil end
    local existing = hubByKey[key]
    if existing then return existing end
    local index = #hubs + 1
    hubs[index] = point
    hubByKey[key] = index
    return index
  end
  local function AddTransitEdge(from, to, seconds, transit)
    if from and to and Number(seconds) and seconds >= 0 then
      transitEdges[#transitEdges + 1] = {
        from = from,
        to = to,
        seconds = seconds,
        transit = transit,
      }
    end
  end
  local function IsFactionAllowed(point)
    return type(point.f) ~= "string" or point.f:find(faction, 1, true) ~= nil
  end

  local flightPathProfile = options.flightPathProfile
  if type(flightPathProfile) ~= "table" then
    return nil, "Flight-path knowledge is unavailable for travel estimates."
  end
  local flightPathNodes = type(flightPathProfile.nodes) == "table"
    and flightPathProfile.nodes or {}
  local knownFlightPaths = type(flightPathProfile.knownFlightPaths) == "table"
    and flightPathProfile.knownFlightPaths or {}
  local assumeAllFlightPathsDiscovered =
    options.assumeAllFlightPathsDiscovered == true
  for id, point in pairs(data.nodes) do
    if point.z and HasWorldPoint(point) and IsFactionAllowed(point) then
      local key = tostring(id)
      taxiPointsByID[key] = point
      taxiIDByString[key] = id
      local knowledge = flightPathNodes[key] or flightPathNodes[id]
        or knownFlightPaths[key] or knownFlightPaths[id]
      if assumeAllFlightPathsDiscovered
        or knowledge == true or knowledge == "discovered"
        or type(knowledge) == "table" and knowledge.status == "discovered" then
        local hub = AddHub("taxi:" .. key, point)
        if hub then
          taxiByID[id] = hub
          taxiByIDString[key] = hub
          initialTaxiIDs[key] = true
        end
      end
    end
    CheckpointSetupWork()
  end

  for fromID, destinations in pairs(data.flights or {}) do
    local fromKey = tostring(fromID)
    for toID, flight in pairs(destinations) do
      local toKey = tostring(toID)
      if taxiPointsByID[fromKey] and taxiPointsByID[toKey]
        and type(flight) == "table" and Number(flight.s) and flight.s >= 0 then
        local fromPoint, toPoint = taxiPointsByID[fromKey], taxiPointsByID[toKey]
        if fromPoint.c == toPoint.c then
          local outgoing = flightRideGraph[fromKey]
          if not outgoing then
            outgoing = {}
            flightRideGraph[fromKey] = outgoing
          end
          outgoing[#outgoing + 1] = { toID = toKey, ride = flight.s }
        else
          local edge = {
            fromID = fromKey,
            toID = toKey,
            seconds = flight.s + 10,
            transit = {
              kind = "flight",
              wait = 10,
              ride = flight.s,
              fromTaxi = fromID,
              toTaxi = toID,
            },
          }
          flightEdges[#flightEdges + 1] = edge
          local from = taxiByID[fromID] or taxiByIDString[fromKey]
          local to = taxiByID[toID] or taxiByIDString[toKey]
          if from and to then
            AddTransitEdge(from, to, edge.seconds, edge.transit)
          end
        end
      end
      CheckpointSetupWork()
    end
  end

  local flightRideProfiles = {}
  local function FlightRideTimesFrom(sourceID, checkpoint)
    local cached = flightRideProfiles[sourceID]
    if cached then return cached end

    local distances, queue = { [sourceID] = 0 }, {}
    FlightHeapPush(queue, { id = sourceID, seconds = 0 })
    while #queue > 0 do
      local current = FlightHeapPop(queue)
      if current.seconds == distances[current.id] then
        for _, edge in ipairs(flightRideGraph[current.id] or {}) do
          local estimate = current.seconds + edge.ride
          local previous = distances[edge.toID]
          if not previous or estimate < previous then
            distances[edge.toID] = estimate
            FlightHeapPush(queue, { id = edge.toID, seconds = estimate })
          end
          if checkpoint then checkpoint() end
        end
      end
      if checkpoint then checkpoint() end
    end
    flightRideProfiles[sourceID] = distances
    return distances
  end

  for fromKey, fromHub in pairs(taxiByIDString) do
    local fromPoint = taxiPointsByID[fromKey]
    local rideTimes = FlightRideTimesFrom(fromKey, CheckpointSetupWork)
    for toKey, toHub in pairs(taxiByIDString) do
      local toPoint = taxiPointsByID[toKey]
      local ride = rideTimes[toKey]
      if fromKey ~= toKey and fromPoint.c == toPoint.c and Number(ride) then
        local transit = {
          kind = "flight",
          wait = 10,
          ride = ride,
          fromTaxi = taxiIDByString[fromKey],
          toTaxi = taxiIDByString[toKey],
        }
        AddTransitEdge(fromHub, toHub, ride + transit.wait, transit)
      end
      CheckpointSetupWork()
    end
  end

  for shipIndex, ship in ipairs(data.ships or {}) do
    local stops = type(ship.stops) == "table" and ship.stops or {}
    local shipKey = tostring(ship.id or shipIndex)
    local stopIndexes = {}
    for stopIndex, rawPoint in ipairs(stops) do
      if IsFactionAllowed(rawPoint) then
        local point = rawPoint
        local approaches = data.boardingApproaches
        local binding = type(approaches) == "table" and approaches[ship.id]
          and approaches[ship.id][stopIndex]
        if type(binding) == "table" and binding.c == rawPoint.c
          and Number(binding.x) and Number(binding.y)
          and Number(binding.shipX) and Number(binding.shipY) then
          local shipPosition = { c = rawPoint.c, x = binding.shipX, y = binding.shipY }
          local recordedDistance = geometry.Distance(rawPoint, shipPosition)
          if Number(recordedDistance) and recordedDistance < 0.01 then
            point = {}
            for key, value in pairs(rawPoint) do point[key] = value end
            point.c, point.x, point.y = binding.c, binding.x, binding.y
          end
        end
        stopIndexes[stopIndex] = AddHub("ship:" .. shipKey .. ":" .. stopIndex, point)
      end
      CheckpointSetupWork()
    end

    for startIndex = 1, #stops do
      if stopIndexes[startIndex] then
        local total = 0
        for step = 1, #stops - 1 do
          local currentIndex = (startIndex + step - 2) % #stops + 1
          local nextIndex = currentIndex % #stops + 1
          local from, to = stopIndexes[currentIndex], stopIndexes[nextIndex]
          local ride = ship.s and ship.s[currentIndex]
          local wait = step == 1 and ship.w or (ship.d and ship.d[currentIndex] or 60)
          if not from or not to or not Number(ride) or not Number(wait) then break end
          total = total + wait + ride
          local initialWait = Number(ship.w) and ship.w or 0
          AddTransitEdge(stopIndexes[startIndex], to, total, {
            kind = ship.k,
            wait = initialWait,
            ride = math.max(0, total - initialWait),
            onboard = step > 1,
          })
          CheckpointSetupWork()
        end
      end
    end
  end

  if faction == "A" and type(data.tram) == "table" then
    local a = AddHub("tram:stormwind", data.tram.a)
    local b = AddHub("tram:ironforge", data.tram.b)
    local seconds = data.tram.s
    if not Number(seconds) and Number(data.tram.wait) and Number(data.tram.ride) then
      seconds = data.tram.wait + data.tram.ride
    end
    AddTransitEdge(a, b, seconds, { kind = "tram", wait = 0, ride = seconds })
    AddTransitEdge(b, a, seconds, { kind = "tram", wait = 0, ride = seconds })
  end

  local maximumTravelSpeed = 0
  local localDistanceBoundSafe, transitDataSafe = true, true
  local fastestCrossContinentTransitSeconds
  for _, option in ipairs(movement) do
    if type(option) == "table" and Number(option.speed) and option.speed > 0
      and option.speed > maximumTravelSpeed then
      maximumTravelSpeed = option.speed
    end
  end
  local function includeTransitSpeed(from, to, seconds)
    if not HasWorldPoint(from) or not HasWorldPoint(to) then
      localDistanceBoundSafe, transitDataSafe = false, false
      return
    end
    if from.c ~= to.c then
      if not Number(seconds) or seconds < 0 then
        transitDataSafe = false
      elseif not fastestCrossContinentTransitSeconds
        or seconds < fastestCrossContinentTransitSeconds then
        fastestCrossContinentTransitSeconds = seconds
      end
      return
    end
    local distance = geometry.Distance(from, to)
    if not Number(distance) or distance < 0 then
      localDistanceBoundSafe, transitDataSafe = false, false
    elseif distance > 0 then
      if not Number(seconds) or seconds <= 0 then
        localDistanceBoundSafe = false
      else
        maximumTravelSpeed = math.max(maximumTravelSpeed, distance / seconds)
      end
    end
  end
  for _, edge in ipairs(transitEdges) do
    includeTransitSpeed(hubs[edge.from], hubs[edge.to], edge.seconds)
    CheckpointSetupWork()
  end
  for fromID, outgoing in pairs(flightRideGraph) do
    for _, edge in ipairs(outgoing) do
      includeTransitSpeed(taxiPointsByID[fromID],
        taxiPointsByID[edge.toID], edge.ride)
      CheckpointSetupWork()
    end
  end
  for _, edge in ipairs(flightEdges) do
    includeTransitSpeed(taxiPointsByID[edge.fromID],
      taxiPointsByID[edge.toID], edge.seconds)
    CheckpointSetupWork()
  end
  local distanceSpeedCeiling =
    localDistanceBoundSafe and transitDataSafe and maximumTravelSpeed > 0
    and maximumTravelSpeed * 1.01 or nil
  if not transitDataSafe then fastestCrossContinentTransitSeconds = nil end

  -- Walking yards never fall below the straight line, and every transit trip
  -- starts and ends with a walk to a transport node, so the straight line to
  -- the nearest node at the fastest movement speed bounds that walk.
  local walkSpeedCeiling, castsSafe = 0, true
  for _, option in ipairs(movement) do
    if type(option) == "table" and Number(option.speed) and option.speed > 0 then
      walkSpeedCeiling = math.max(walkSpeedCeiling, option.speed)
      if option.cast ~= nil and not (Number(option.cast) and option.cast >= 0) then
        castsSafe = false
      end
    end
  end
  walkSpeedCeiling = castsSafe and walkSpeedCeiling > 0
    and walkSpeedCeiling * 1.01 or nil
  local transportNodesByContinent = {}
  local function addTransportNode(point)
    if not HasWorldPoint(point) then return end
    local nodes = transportNodesByContinent[point.c]
    if not nodes then
      nodes = {}
      transportNodesByContinent[point.c] = nodes
    end
    nodes[#nodes + 1] = point
  end
  for _, hub in ipairs(hubs) do
    addTransportNode(hub)
    CheckpointSetupWork()
  end
  for _, point in pairs(taxiPointsByID) do
    addTransportNode(point)
    CheckpointSetupWork()
  end
  local transportAccessCache = setmetatable({}, { __mode = "k" })
  -- Seconds to walk from a point to its nearest transport node, or nil when
  -- its continent has none or the bound is unsafe.
  local function TransportAccessSeconds(point)
    if not walkSpeedCeiling or not HasWorldPoint(point) then return nil end
    local cached = transportAccessCache[point]
    if cached ~= nil then return cached or nil end
    local best
    for _, node in ipairs(transportNodesByContinent[point.c] or {}) do
      local dx, dy = point.x - node.x, point.y - node.y
      local distanceSquared = dx * dx + dy * dy
      if not best or distanceSquared < best then best = distanceSquared end
    end
    local seconds = best and math.sqrt(best) / walkSpeedCeiling or false
    transportAccessCache[point] = seconds
    return seconds or nil
  end

  local hubCount = #hubs
  local modelProgressTotal = hubCount * (hubCount - 1) + #transitEdges + hubCount ^ 3
  local modelProgressCompleted, workSinceClockCheck = 0, 0
  local modelProgressActive = options.showProgress == true and modelProgressTotal > 0
  local buildingHubMatrix = true
  local workSliceStartedAt = nowMilliseconds()
  local canYieldWork = coroutine.running() ~= nil
    and type(options.yield) == "function"
  local function CheckpointWork(workUnits)
    workSinceClockCheck = workSinceClockCheck + (Number(workUnits) and workUnits or 1)
    if not canYieldWork then return end
    if workSinceClockCheck < 64 then return end
    workSinceClockCheck = 0
    if nowMilliseconds() - workSliceStartedAt < 5 then return end
    -- The model outlives its build and may later be queried from an event
    -- handler, where yielding would raise an error.
    if coroutine.running() == nil then
      workSliceStartedAt = nowMilliseconds()
      return
    end
    if modelProgressActive and buildingHubMatrix then
      setProgress(modelProgressCompleted, modelProgressTotal)
    end
    -- Later lookups run inside other build phases, so they keep that phase's
    -- status text.
    yieldProgress(buildingHubMatrix and HUB_TRAVEL_MODEL_MESSAGE or nil)
    workSliceStartedAt = nowMilliseconds()
  end
  local function AdvanceModelProgress(workUnits)
    if buildingHubMatrix then
      modelProgressCompleted = math.min(
        modelProgressTotal, modelProgressCompleted + workUnits)
    end
    CheckpointWork(workUnits)
  end
  if modelProgressActive then
    setProgress(0, modelProgressTotal)
    if canYieldWork then
      yieldProgress(HUB_TRAVEL_MODEL_MESSAGE)
    end
    workSliceStartedAt = nowMilliseconds()
  end

  local walkCache = {}
  local function WalkTimeBetween(a, b, deferCheckpoint)
    -- Only validated pairs are cached, so a hit needs no point checks.
    local row = a ~= nil and walkCache[a]
    local cached = row and b ~= nil and row[b]
    if cached then return cached end
    if cached == false then return nil end
    if not HasWorldPoint(a) or not HasWorldPoint(b) or a.c ~= b.c then return nil end

    local seconds
    local distance = walkingDistance(a, b)
    if Number(distance) and distance >= 0 then
      if distance < 0.01 then
        seconds = 0
      else
        local estimate = geometry.WalkTime(distance, movement)
        if Number(estimate) and estimate >= 0 then seconds = estimate end
      end
    end
    row = row or {}
    walkCache[a] = row
    row[b] = seconds or false
    local reverse = walkCache[b] or {}
    walkCache[b] = reverse
    reverse[a] = seconds or false
    if not buildingHubMatrix and not deferCheckpoint then CheckpointWork() end
    return seconds
  end

  local function NearbyPlayerStraightTime(a, b, playerOrigin)
    if not HasWorldPoint(playerOrigin) or not HasWorldPoint(a)
      or not HasWorldPoint(b) or a.c ~= b.c or a.c ~= playerOrigin.c then
      return nil
    end
    local destination
    if a.x == playerOrigin.x and a.y == playerOrigin.y then
      destination = b
    elseif b.x == playerOrigin.x and b.y == playerOrigin.y then
      destination = a
    else
      return nil
    end
    local distance = geometry.Distance(playerOrigin, destination)
    if not Number(distance) or distance > NEARBY_PLAYER_STRAIGHT_WALK_YARDS then
      return nil
    end
    local seconds = geometry.WalkTime(distance, movement)
    return Number(seconds) and seconds >= 0 and seconds or nil
  end

  local hubMatrixStartedAt = eventNowMilliseconds()
  local networkCache = options.networkCache
  local networkKey
  if type(networkCache) == "table" then
    local parts = {}
    local function append(value)
      parts[#parts + 1] = type(value) == "number"
        and string.format("%.17g", value) or tostring(value)
    end
    for _, option in ipairs(movement) do
      if type(option) == "table" then
        append(option.speed)
        append(option.cast)
        CheckpointSetupWork()
      end
    end
    parts[#parts + 1] = "hubs"
    for _, point in ipairs(hubs) do
      append(point.c)
      append(point.x)
      append(point.y)
      CheckpointSetupWork()
    end
    parts[#parts + 1] = "edges"
    for _, edge in ipairs(transitEdges) do
      append(edge.from)
      append(edge.to)
      append(edge.seconds)
      CheckpointSetupWork()
    end
    networkKey = table.concat(parts, "|")
  end
  local cachedNetwork = networkKey and networkCache.key == networkKey
    and networkCache.data == data
    and networkCache.distance == walkingDistance
    and networkCache.walkTime == geometry.WalkTime and networkCache
  local hubDistances, hubNext, hubTransit
  if cachedNetwork then
    hubDistances, hubNext, hubTransit =
      cachedNetwork.distances, cachedNetwork.next, cachedNetwork.transit
  else
    hubDistances, hubNext, hubTransit = {}, {}, {}
    for i, from in ipairs(hubs) do
      local row, nextRow, transitRow = {}, {}, {}
      hubDistances[i], hubNext[i], hubTransit[i] = row, nextRow, transitRow
      row[i] = 0
      nextRow[i] = i
      for j, to in ipairs(hubs) do
        if i ~= j then
          local seconds = WalkTimeBetween(from, to)
          if seconds then
            row[j] = seconds
            nextRow[j] = j
          end
          AdvanceModelProgress(1)
        end
      end
    end
    for _, edge in ipairs(transitEdges) do
      local row = hubDistances[edge.from]
      if row and (not row[edge.to] or edge.seconds < row[edge.to]) then
        row[edge.to] = edge.seconds
        hubNext[edge.from][edge.to] = edge.to
        hubTransit[edge.from][edge.to] = edge
      end
      AdvanceModelProgress(1)
    end

    for via = 1, #hubs do
      local viaRow = hubDistances[via]
      for from = 1, #hubs do
        local row = hubDistances[from]
        local toVia = row[via]
        if toVia then
          for to = 1, #hubs do
            local fromVia = viaRow[to]
            if fromVia then
              local estimate = toVia + fromVia
              if not row[to] or estimate < row[to] then
                row[to] = estimate
                hubNext[from][to] = hubNext[from][via]
              end
            end
            AdvanceModelProgress(1)
          end
        else
          AdvanceModelProgress(#hubs)
        end
      end
    end
    if networkKey then
      networkCache.key = networkKey
      networkCache.data = data
      networkCache.distance = walkingDistance
      networkCache.walkTime = geometry.WalkTime
      networkCache.distances = hubDistances
      networkCache.next = hubNext
      networkCache.transit = hubTransit
    end
  end
  local hubMatrixMs = math.max(0,
    eventNowMilliseconds() - hubMatrixStartedAt)
  if type(writeLog) == "function" then
    writeLog("Hub-to-hub model", string.format(
      "Built the hub-to-hub cost matrix in %.1f ms (%d hubs, %d transit edges).",
      hubMatrixMs, #hubs, #transitEdges))
  end
  buildingHubMatrix = false
  if modelProgressActive then
    setProgress(modelProgressTotal, modelProgressTotal)
    if canYieldWork then
      yieldProgress(HUB_TRAVEL_MODEL_MESSAGE)
    end
    clearProgress()
    if canYieldWork then
      yieldProgress(ROUTE_ORDER_MESSAGE)
    end
  end

  local accessCache, profileCache, routeCostCache = {}, {}, {}
  local routeCostByCoordinate = {}
  -- Planner points are often equal-coordinate copies, so identity-cache misses
  -- fall back to a coordinate key before rebuilding hub access.
  local accessByCoordinate, profileByCoordinate = {}, {}
  local function CoordinateKey(point)
    if not HasWorldPoint(point) then return nil end
    return string.format("%.17g:%.17g:%.17g", point.c, point.x, point.y)
  end
  local function AccessCosts(point)
    local cached = accessCache[point]
    if cached then return cached end
    local key = CoordinateKey(point)
    cached = key and accessByCoordinate[key]
    if cached then
      accessCache[point] = cached
      return cached
    end
    local access = {}
    for index, hub in ipairs(hubs) do
      access[index] = WalkTimeBetween(point, hub, true)
    end
    if #hubs > 0 then CheckpointWork(#hubs) end
    accessCache[point] = access
    if key then accessByCoordinate[key] = access end
    return access
  end
  local function TravelProfile(point)
    local cached = profileCache[point]
    if cached then return cached end
    local key = CoordinateKey(point)
    cached = key and profileByCoordinate[key]
    if cached then
      profileCache[point] = cached
      return cached
    end
    local access, profile = AccessCosts(point), {}
    local ordered = {}
    for destination = 1, #hubs do
      local best
      for origin = 1, #hubs do
        local approach = access[origin]
        local between = hubDistances[origin][destination]
        if approach and between then
          local estimate = approach + between
          if not best or estimate < best then best = estimate end
        end
      end
      CheckpointWork(#hubs)
      profile[destination] = best
      if best then
        ordered[#ordered + 1] = { hub = destination, seconds = best }
      end
    end
    table.sort(ordered, function(left, right)
      if left.seconds == right.seconds then return left.hub < right.hub end
      return left.seconds < right.seconds
    end)
    profile.ordered = ordered
    profileCache[point] = profile
    if key then profileByCoordinate[key] = profile end
    return profile
  end
  local stopAccessCache, directPointTreeCache = {}, {}
  local DIRECT_POINT_TREE_MIN_POINTS = 16
  local function BuildDirectPointTree(entries, axis)
    if #entries == 0 then return nil end
    table.sort(entries, function(left, right)
      local leftValue, rightValue = left.point[axis], right.point[axis]
      if leftValue == rightValue then return left.index < right.index end
      return leftValue < rightValue
    end)
    local middle = math.floor((#entries + 1) / 2)
    local median = entries[middle]
    local leftEntries, rightEntries = {}, {}
    for index = 1, middle - 1 do
      leftEntries[#leftEntries + 1] = entries[index]
    end
    for index = middle + 1, #entries do
      rightEntries[#rightEntries + 1] = entries[index]
    end
    return {
      point = median.point,
      index = median.index,
      axis = axis,
      left = BuildDirectPointTree(leftEntries, axis == "x" and "y" or "x"),
      right = BuildDirectPointTree(rightEntries, axis == "x" and "y" or "x"),
    }
  end
  local function BuildDirectPointTrees(points)
    local entriesByContinent = {}
    for index, candidate in ipairs(points) do
      if HasWorldPoint(candidate) then
        local entries = entriesByContinent[candidate.c]
        if not entries then
          entries = {}
          entriesByContinent[candidate.c] = entries
        end
        entries[#entries + 1] = { point = candidate, index = index }
      end
    end
    local trees = {}
    for continent, entries in pairs(entriesByContinent) do
      trees[continent] = BuildDirectPointTree(entries, "x")
    end
    return trees
  end
  local function FindNearestDirectPoint(tree, point, best)
    if not tree then return best end
    local dx, dy = point.x - tree.point.x, point.y - tree.point.y
    local distanceSquared = dx * dx + dy * dy
    if not best.distanceSquared or distanceSquared < best.distanceSquared
      or (distanceSquared == best.distanceSquared and tree.index < best.index) then
      best.point = tree.point
      best.index = tree.index
      best.distanceSquared = distanceSquared
    end
    local axisDistance = tree.axis == "x" and dx or dy
    local near, far
    if axisDistance <= 0 then
      near, far = tree.left, tree.right
    else
      near, far = tree.right, tree.left
    end
    FindNearestDirectPoint(near, point, best)
    if not best.distanceSquared or axisDistance * axisDistance <= best.distanceSquared then
      FindNearestDirectPoint(far, point, best)
    end
    return best
  end
  local function ClosestStopPoint(stop, point, checkpoint, playerOrigin)
    if stop.noLocation then return point, 0 end
    local points = stop.points or {}
    if #points == 0 then return nil, nil end

    local bestPoint, bestSeconds, bestIndex
    local directPoint, directDistanceSquared, directIndex
    if HasWorldPoint(point) and type(geometry.DistanceSquared) == "function" then
      local trees = directPointTreeCache[stop]
      if trees == nil then
        trees = #points >= DIRECT_POINT_TREE_MIN_POINTS
          and BuildDirectPointTrees(points) or false
        directPointTreeCache[stop] = trees
      end
      local tree = type(trees) == "table" and trees[point.c]
      if tree then
        local nearest = FindNearestDirectPoint(tree, point, {})
        directPoint, directDistanceSquared, directIndex =
          nearest.point, nearest.distanceSquared, nearest.index
      elseif type(trees) ~= "table" then
        for index, candidate in ipairs(points) do
          if checkpoint then checkpoint("Choosing route task locations...") end
          if HasWorldPoint(candidate) and candidate.c == point.c then
            local distanceSquared = geometry.DistanceSquared(point, candidate)
            if Number(distanceSquared) and distanceSquared >= 0
              and (not directDistanceSquared or distanceSquared < directDistanceSquared
                or (distanceSquared == directDistanceSquared and index < directIndex)) then
              directPoint, directDistanceSquared, directIndex =
                candidate, distanceSquared, index
            end
          end
        end
      end
      if directPoint then
        local directSeconds = NearbyPlayerStraightTime(
          point, directPoint, playerOrigin) or WalkTimeBetween(point, directPoint)
        if Number(directSeconds) then
          bestPoint, bestSeconds, bestIndex =
            directPoint, directSeconds, directIndex
        end
        for index, candidate in ipairs(points) do
          if checkpoint then checkpoint("Choosing route task locations...") end
          if index ~= directIndex and HasWorldPoint(candidate) and candidate.c == point.c then
            local squared = geometry.DistanceSquared(point, candidate)
            if Number(squared) and (not bestSeconds or not walkSpeedCeiling
              or squared <= (bestSeconds * walkSpeedCeiling) ^ 2) then
              local seconds = NearbyPlayerStraightTime(
                point, candidate, playerOrigin) or WalkTimeBetween(point, candidate)
              if Number(seconds) and (not bestSeconds or seconds < bestSeconds
                or seconds == bestSeconds and index < bestIndex) then
                bestPoint, bestSeconds, bestIndex = candidate, seconds, index
              end
            end
          end
        end
      end
    else
      for index, candidate in ipairs(points) do
        if checkpoint then checkpoint("Choosing route task locations...") end
        local directSeconds = NearbyPlayerStraightTime(
          point, candidate, playerOrigin) or WalkTimeBetween(point, candidate)
        if Number(directSeconds)
          and (not bestSeconds or directSeconds < bestSeconds
            or (directSeconds == bestSeconds and index < bestIndex)) then
          bestPoint, bestSeconds, bestIndex =
            candidate, directSeconds, index
        end
      end
    end

    local access = stopAccessCache[stop]
    if not access then
      access = { seconds = {}, points = {}, indexes = {} }
      for index, candidate in ipairs(points) do
        if checkpoint then checkpoint("Preparing task access to transport hubs...") end
        if HasWorldPoint(candidate) then
          local candidateAccess = AccessCosts(candidate)
          for hub = 1, #hubs do
            local seconds = candidateAccess[hub]
            if Number(seconds)
              and (not access.seconds[hub] or seconds < access.seconds[hub]) then
              access.seconds[hub] = seconds
              access.points[hub] = candidate
              access.indexes[hub] = index
            end
          end
        end
      end
      access.ordered = {}
      for hub = 1, #hubs do
        local seconds = access.seconds[hub]
        if Number(seconds) then
          access.ordered[#access.ordered + 1] = {
            hub = hub,
            seconds = seconds,
            point = access.points[hub],
            index = access.indexes[hub],
          }
        end
      end
      table.sort(access.ordered, function(left, right)
        if left.seconds == right.seconds then return left.hub < right.hub end
        return left.seconds < right.seconds
      end)
      stopAccessCache[stop] = access
    end

    local profile = TravelProfile(point)
    for _, exit in ipairs(access.ordered) do
      if bestSeconds and exit.seconds > bestSeconds then break end
      local approach = profile[exit.hub]
      if approach then
        local estimate = approach + exit.seconds
        local index = exit.index
        if not bestSeconds or estimate < bestSeconds
          or (estimate == bestSeconds and index < bestIndex) then
          bestPoint, bestSeconds, bestIndex = exit.point, estimate, index
        end
      end
    end
    if bestPoint then return bestPoint, bestSeconds end
    return points[1], UNREACHABLE_TRAVEL_TIME
  end
  local function TravelTime(a, b, playerOrigin)
    local nearbySeconds = NearbyPlayerStraightTime(a, b, playerOrigin)
    if nearbySeconds ~= nil then return nearbySeconds end
    if a == b then return 0 end
    local row = routeCostCache[a]
    if row and row[b] ~= nil then return row[b] end
    local fromKey, toKey = CoordinateKey(a), CoordinateKey(b)
    local coordinateRow = fromKey and routeCostByCoordinate[fromKey]
    local coordinateCached = coordinateRow and toKey and coordinateRow[toKey]
    if coordinateCached ~= nil then return coordinateCached end

    local best = WalkTimeBetween(a, b)
    local profile = TravelProfile(a)
    for _, approach in ipairs(profile.ordered or {}) do
      if best and approach.seconds >= best then break end
      local fromHub = WalkTimeBetween(hubs[approach.hub], b, true)
      if fromHub then
        local estimate = approach.seconds + fromHub
        if not best or estimate < best then best = estimate end
      end
    end
    CheckpointWork(#hubs)
    best = best or UNREACHABLE_TRAVEL_TIME
    row = row or {}
    routeCostCache[a] = row
    row[b] = best
    if fromKey and toKey then
      coordinateRow = coordinateRow or {}
      routeCostByCoordinate[fromKey] = coordinateRow
      coordinateRow[toKey] = best
    end
    return best
  end

  local dynamicTravelContexts = {}
  local dynamicStateContexts = setmetatable({}, { __mode = "k" })
  local function flightPathKnown(value)
    return value == true or value == "discovered"
      or type(value) == "table" and value.status == "discovered"
  end

  local function extraFlightPathIDs(state)
    if type(state) ~= "table" then return "", {} end
    local known = {}
    local function addKnown(values)
      for id, value in pairs(type(values) == "table" and values or {}) do
        local key = tostring(id)
        if flightPathKnown(value) and taxiPointsByID[key]
          and not initialTaxiIDs[key] then
          known[key] = true
        end
      end
    end
    addKnown(state.knownFlightPaths)
    addKnown(state.flightPathStatuses)

    local ids = {}
    for id in pairs(known) do ids[#ids + 1] = id end
    table.sort(ids)
    return table.concat(ids, ","), ids
  end

  local function dynamicContext(state)
    if type(state) == "table" then
      local stateCached = dynamicStateContexts[state]
      if stateCached ~= nil then return stateCached or nil end
    end
    local signature, extraIDs = extraFlightPathIDs(state)
    if signature == "" then
      if type(state) == "table" then dynamicStateContexts[state] = false end
      return nil
    end
    local cached = dynamicTravelContexts[signature]
    if cached ~= nil then
      if type(state) == "table" then dynamicStateContexts[state] = cached end
      return cached or nil
    end

    local activeIDs = {}
    for id in pairs(initialTaxiIDs) do activeIDs[id] = true end
    for _, id in ipairs(extraIDs) do activeIDs[id] = true end
    local points, taxiIndexes, activeFlightEdges = {}, {}, {}
    local function getTaxiIndex(id)
      local index = taxiIndexes[id]
      if not index then
        index = #points + 1
        points[index] = taxiPointsByID[id]
        taxiIndexes[id] = index
      end
      return index
    end
    for fromID in pairs(activeIDs) do
      local rideTimes = FlightRideTimesFrom(fromID, CheckpointWork)
      for toID in pairs(activeIDs) do
        if fromID ~= toID and (not initialTaxiIDs[fromID] or not initialTaxiIDs[toID])
          and taxiPointsByID[fromID].c == taxiPointsByID[toID].c then
          local ride = rideTimes[toID]
          if Number(ride) then
            local from = getTaxiIndex(fromID)
            local to = getTaxiIndex(toID)
            local outgoing = activeFlightEdges[from]
            if not outgoing then
              outgoing = {}
              activeFlightEdges[from] = outgoing
            end
            outgoing[#outgoing + 1] = { to = to, seconds = ride + 10 }
          end
        end
      end
    end
    for _, edge in ipairs(flightEdges) do
      if activeIDs[edge.fromID] and activeIDs[edge.toID]
        and (not initialTaxiIDs[edge.fromID] or not initialTaxiIDs[edge.toID]) then
        local from = getTaxiIndex(edge.fromID)
        local to = getTaxiIndex(edge.toID)
        local outgoing = activeFlightEdges[from]
        if not outgoing then
          outgoing = {}
          activeFlightEdges[from] = outgoing
        end
        outgoing[#outgoing + 1] = { to = to, seconds = edge.seconds }
      end
    end

    if #points == 0 then
      dynamicTravelContexts[signature] = false
      if type(state) == "table" then dynamicStateContexts[state] = false end
      return nil
    end

    local baseDistances = {}
    for from = 1, #points do
      local row = {}
      baseDistances[from] = row
      for to = 1, #points do
        if from == to then
          row[to] = 0
        else
          local seconds = TravelTime(points[from], points[to])
          if Number(seconds) and seconds < UNREACHABLE_TRAVEL_TIME then
            row[to] = seconds
          end
        end
      end
    end

    cached = {
      points = points,
      baseDistances = baseDistances,
      flightEdges = activeFlightEdges,
      profiles = {},
      routeCosts = {},
    }
    dynamicTravelContexts[signature] = cached
    if type(state) == "table" then dynamicStateContexts[state] = cached end
    return cached
  end

  local function DynamicTravelProfile(point, context)
    local cached = context.profiles[point]
    if cached then return cached end

    local distances, visited = {}, {}
    for index, hub in ipairs(context.points) do
      local seconds = TravelTime(point, hub)
      if Number(seconds) and seconds < UNREACHABLE_TRAVEL_TIME then
        distances[index] = seconds
      end
    end

    for _ = 1, #context.points do
      local current, currentSeconds
      for index, seconds in pairs(distances) do
        if not visited[index]
          and (not currentSeconds or seconds < currentSeconds) then
          current, currentSeconds = index, seconds
        end
      end
      if not current then break end
      visited[current] = true

      local baseRow = context.baseDistances[current]
      for destination, between in pairs(baseRow) do
        if not visited[destination] then
          local estimate = currentSeconds + between
          if Number(estimate)
            and estimate < (distances[destination] or UNREACHABLE_TRAVEL_TIME) then
            distances[destination] = estimate
          end
        end
      end
      for _, edge in ipairs(context.flightEdges[current] or {}) do
        if not visited[edge.to] then
          local estimate = currentSeconds + edge.seconds
          if estimate < (distances[edge.to] or UNREACHABLE_TRAVEL_TIME) then
            distances[edge.to] = estimate
          end
        end
      end
    end

    context.profiles[point] = distances
    return distances
  end

  local function TravelTimeForState(a, b, state, playerOrigin)
    local nearbySeconds = NearbyPlayerStraightTime(a, b, playerOrigin)
    if nearbySeconds ~= nil then return nearbySeconds end
    if a == b then return 0 end
    local context = dynamicContext(state)
    if not context then return TravelTime(a, b, playerOrigin) end

    local row = context.routeCosts[a]
    if row and row[b] ~= nil then return row[b] end
    local best = TravelTime(a, b)
    if not Number(best) or best >= UNREACHABLE_TRAVEL_TIME then best = nil end
    local profile = DynamicTravelProfile(a, context)
    for index, hub in ipairs(context.points) do
      local toHub = profile[index]
      if toHub then
        local fromHub = TravelTime(hub, b)
        if Number(fromHub) and fromHub < UNREACHABLE_TRAVEL_TIME then
          local estimate = toHub + fromHub
          if not best or estimate < best then best = estimate end
        end
      end
    end
    best = best or UNREACHABLE_TRAVEL_TIME
    row = row or {}
    context.routeCosts[a] = row
    row[b] = best
    return best
  end

  local function ClosestStopPointForState(
      stop, point, state, checkpoint, playerOrigin)
    local context = dynamicContext(state)
    if not context then
      return ClosestStopPoint(stop, point, checkpoint, playerOrigin)
    end
    if stop.noLocation then return point, 0 end

    local points = stop.points or {}
    if #points == 0 then return nil, nil end
    local bestPoint, bestSeconds, bestIndex
    for index, candidate in ipairs(points) do
      if checkpoint then checkpoint("Choosing route task locations...") end
      local seconds = TravelTimeForState(point, candidate, state, playerOrigin)
      if Number(seconds) and seconds < UNREACHABLE_TRAVEL_TIME
        and (not bestSeconds or seconds < bestSeconds
          or (seconds == bestSeconds and index < bestIndex)) then
        bestPoint, bestSeconds, bestIndex = candidate, seconds, index
      end
    end
    if bestPoint then return bestPoint, bestSeconds end
    return points[1], UNREACHABLE_TRAVEL_TIME
  end

  local function TravelPath(a, b)
    local legs = {}
    if not HasWorldPoint(a) or not HasWorldPoint(b) or a == b then return legs end

    local best = WalkTimeBetween(a, b)
    local firstHub, lastHub
    for fromIndex, fromHub in ipairs(hubs) do
      local approach = WalkTimeBetween(a, fromHub)
      if approach then
        for toIndex, toHub in ipairs(hubs) do
          local between = hubDistances[fromIndex][toIndex]
          local exit = WalkTimeBetween(toHub, b)
          if between and exit then
            local estimate = approach + between + exit
            if not best or estimate < best then
              best, firstHub, lastHub = estimate, fromIndex, toIndex
            end
          end
        end
      end
    end
    if not firstHub or not lastHub then return legs end

    local current = firstHub
    for _ = 1, #hubs do
      if current == lastHub then break end
      local nextRow = hubNext[current]
      local nextHub = nextRow and nextRow[lastHub]
      if not nextHub or nextHub == current then return {} end

      local transitRow = hubTransit[current]
      local transitEdge = transitRow and transitRow[nextHub]
      local transit = type(transitEdge) == "table" and transitEdge.transit
      if type(transit) == "table" then
        legs[#legs + 1] = {
          k = transit.kind,
          a = hubs[current],
          b = hubs[nextHub],
          s = transitEdge.seconds,
          wait = transit.wait,
          ride = transit.ride,
          onboard = transit.onboard,
          fromTaxi = transit.fromTaxi,
          toTaxi = transit.toTaxi,
        }
      end
      current = nextHub
    end
    if current ~= lastHub then return {} end
    return legs
  end

  return {
    travelTime = TravelTime,
    walkingTime = WalkTimeBetween,
    travelPath = TravelPath,
    hubMatrixMs = hubMatrixMs,
    closestStopPoint = ClosestStopPoint,
    travelTimeForState = TravelTimeForState,
    closestStopPointForState = ClosestStopPointForState,
    distanceSpeedCeiling = distanceSpeedCeiling,
    fastestCrossContinentTransitSeconds = fastestCrossContinentTransitSeconds,
    walkTravelBound = walkSpeedCeiling and {
      speed = walkSpeedCeiling,
      access = TransportAccessSeconds,
    } or nil,
  }
end
