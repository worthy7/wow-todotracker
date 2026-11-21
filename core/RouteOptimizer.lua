local _, ToDo = ...

local Optimizer = {}
ToDo.RouteOptimizer = Optimizer

local UNREACHABLE_TRAVEL_TIME = ToDo.TravelTimeModel.UNREACHABLE_TRAVEL_TIME
local TRAVEL_TIME = "travelTime"
local XP_PER_TRAVEL_TIME = "xpPerTravelTime"
local TWO_OPT_STOP_LIMIT = 160
local TWO_OPT_MAX_PASSES = 6
local EXACT_ORDER_STOP_LIMIT = 12
local EXACT_ORDER_MAX_STATES = 100000
Optimizer.TWO_OPT_STOP_LIMIT = TWO_OPT_STOP_LIMIT
Optimizer.EXACT_ORDER_STOP_LIMIT = EXACT_ORDER_STOP_LIMIT
Optimizer.EXACT_ORDER_MAX_STATES = EXACT_ORDER_MAX_STATES

local function Number(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function HasWorldPoint(point)
  return type(point) == "table" and Number(point.c) and Number(point.x) and Number(point.y)
end

local function ClosestPoint(stop, current, travelTime, checkpoint, closestStopPoint)
  if stop.noLocation then return current, 0 end
  if type(closestStopPoint) == "function" then
    return closestStopPoint(stop, current, checkpoint)
  end
  local best, bestTime
  for _, point in ipairs(stop.points) do
    if checkpoint then checkpoint("Choosing route task locations...") end
    local estimate = travelTime(current, point)
    if not bestTime or estimate < bestTime then
      best, bestTime = point, estimate
    end
  end
  return best, bestTime
end

local function ReverseStops(stops, first, last)
  while first < last do
    stops[first], stops[last] = stops[last], stops[first]
    first, last = first + 1, last - 1
  end
end

local function ExactTravelOrder(stops, start, travelTime, initialQuestLogCount, checkpoint)
  local count = #stops
  if count < 2 or count > EXACT_ORDER_STOP_LIMIT then return nil end
  local workSinceCheckpoint = 0
  local function CheckpointWork(message)
    if not checkpoint then return end
    workSinceCheckpoint = workSinceCheckpoint + 1
    if workSinceCheckpoint >= 512 then
      workSinceCheckpoint = 0
      checkpoint(message)
    end
  end
  local keyIndices, requiredIndices = {}, {}
  for index, stop in ipairs(stops) do
    if stop.noLocation or not HasWorldPoint(stop.point) then return nil end
    if stop.routeKey then
      if keyIndices[stop.routeKey] then return nil end
      keyIndices[stop.routeKey] = index
    end
  end
  for index, stop in ipairs(stops) do
    requiredIndices[index] = {}
    for _, key in ipairs(stop.requiredStopKeys or {}) do
      local requiredIndex = keyIndices[key]
      if requiredIndex then
        requiredIndices[index][#requiredIndices[index] + 1] = requiredIndex
      end
    end
  end

  local points = { [0] = start }
  for index, stop in ipairs(stops) do points[index] = stop.point end
  local travel = {}
  for fromIndex = 0, count do
    travel[fromIndex] = {}
    for toIndex = 1, count do
      if fromIndex ~= toIndex then
        CheckpointWork("Preparing exact route costs...")
        local seconds = travelTime(points[fromIndex], points[toIndex])
        if not Number(seconds) or seconds < 0
          or seconds >= UNREACHABLE_TRAVEL_TIME then
          return nil
        end
        travel[fromIndex][toIndex] = seconds
      end
    end
  end

  local hasQuestCapacity = initialQuestLogCount ~= nil
  local initialCount = initialQuestLogCount or 0
  local maxQuestCount = hasQuestCapacity
    and ToDo.ActionState.MAX_QUEST_LOG_SIZE or 0
  local layers = { [0] = { [0] = {
    [initialCount] = { cost = 0, orderKey = "" },
  } } }
  local stateCount, transitionCount = 1, 0
  local fullMask = 2 ^ count - 1
  for mask = 0, fullMask do
    local layer = layers[mask]
    if layer then
      for lastIndex = 0, count do
        local statesByQuestCount = layer[lastIndex]
        if statesByQuestCount then
          for questCount = 0, maxQuestCount do
            local current = statesByQuestCount[questCount]
            if current then
              CheckpointWork("Searching exact route order...")
              for nextIndex, stop in ipairs(stops) do
                local bit = 2 ^ (nextIndex - 1)
                if math.floor(mask / bit) % 2 == 0 then
                  local dependenciesReady = true
                  for _, requiredIndex in ipairs(requiredIndices[nextIndex]) do
                    local requiredBit = 2 ^ (requiredIndex - 1)
                    if math.floor(mask / requiredBit) % 2 == 0 then
                      dependenciesReady = false
                      break
                    end
                  end
                  if dependenciesReady then
                    local nextQuestCount = questCount
                    if hasQuestCapacity and stop.kind == "availableQuest" then
                      if questCount >= maxQuestCount then
                        nextQuestCount = nil
                      else
                        nextQuestCount = questCount + 1
                      end
                    elseif stop.kind == "turnin" then
                      nextQuestCount = math.max(0, questCount - 1)
                    end
                    if nextQuestCount ~= nil then
                      transitionCount = transitionCount + 1
                      CheckpointWork("Searching exact route order...")
                      local nextMask = mask + bit
                      local nextCost = current.cost + travel[lastIndex][nextIndex]
                      local nextLayer = layers[nextMask]
                      if not nextLayer then
                        nextLayer = {}
                        layers[nextMask] = nextLayer
                      end
                      local nextStates = nextLayer[nextIndex]
                      if not nextStates then
                        nextStates = {}
                        nextLayer[nextIndex] = nextStates
                      end
                      local previous = nextStates[nextQuestCount]
                      local orderKey = (current.orderKey or "")
                        .. string.char(64 + nextIndex)
                      if not previous or nextCost < previous.cost - 0.000001
                        or math.abs(nextCost - previous.cost) <= 0.000001
                          and orderKey < previous.orderKey then
                        if not previous then
                          stateCount = stateCount + 1
                          if stateCount > EXACT_ORDER_MAX_STATES then
                            return nil, {
                              stateCount = stateCount,
                              transitionCount = transitionCount,
                              limitReached = true,
                            }
                          end
                        end
                        nextStates[nextQuestCount] = {
                          cost = nextCost,
                          orderKey = orderKey,
                          previousMask = mask,
                          previousIndex = lastIndex,
                          previousQuestCount = questCount,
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

  local finalLayer = layers[fullMask]
  if not finalLayer then
    return nil, {
      stateCount = stateCount,
      transitionCount = transitionCount,
    }
  end
  local bestIndex, bestQuestCount, bestCost
  for lastIndex = 1, count do
    local statesByQuestCount = finalLayer[lastIndex]
    if statesByQuestCount then
      for questCount = 0, maxQuestCount do
        local state = statesByQuestCount[questCount]
        if state and (not bestCost or state.cost < bestCost - 0.000001
          or math.abs(state.cost - bestCost) <= 0.000001
            and state.orderKey < finalLayer[bestIndex][bestQuestCount].orderKey) then
          bestIndex, bestQuestCount, bestCost =
            lastIndex, questCount, state.cost
        end
      end
    end
  end
  if not bestIndex then
    return nil, {
      stateCount = stateCount,
      transitionCount = transitionCount,
    }
  end

  local ordered, mask = {}, fullMask
  local lastIndex, questCount = bestIndex, bestQuestCount
  while mask ~= 0 do
    ordered[#ordered + 1] = stops[lastIndex]
    local state = layers[mask][lastIndex][questCount]
    mask, lastIndex, questCount = state.previousMask,
      state.previousIndex, state.previousQuestCount
  end
  for index = 1, math.floor(#ordered / 2) do
    local opposite = #ordered - index + 1
    ordered[index], ordered[opposite] = ordered[opposite], ordered[index]
  end
  return ordered, {
    stateCount = stateCount,
    transitionCount = transitionCount,
    travelSeconds = bestCost,
  }
end

local function ImproveOrder(stops, start, travelTime, initialQuestLogCount,
    routeObjective, xpState, checkpoint)
  if routeObjective == XP_PER_TRAVEL_TIME then
    if #stops < 2 or #stops > TWO_OPT_STOP_LIMIT then return false end
  elseif #stops < 3 or #stops > TWO_OPT_STOP_LIMIT then
    return false
  end
  local improved = false
  local function EvaluateXPRoute(routeStops)
    local projection = ToDo.QuestXPProjection
    if type(projection) ~= "table" or type(projection.ProjectRoute) ~= "function"
      or type(projection.EstimateTaskSeconds) ~= "function" then
      return nil, nil, nil, "The quest XP projection module is unavailable."
    end
    local hasXPProjectionInput = false
    for _, stop in ipairs(routeStops) do
      if checkpoint then checkpoint("Scoring route order...") end
      if stop.kind == "turnin"
        or (stop.kind == "objective"
          and (stop.objectiveTaskType == "kill" or stop.objectiveTaskType == "collect")
          and type(stop.mobXPTargets) == "table" and #stop.mobXPTargets > 0) then
        hasXPProjectionInput = true
        break
      end
    end
    local totalXP, projectedByStop = 0, nil
    if hasXPProjectionInput then
      local finalState, projectionError
      totalXP, finalState, projectedByStop, projectionError =
        projection.ProjectRoute(routeStops, xpState)
      if totalXP == nil then return nil, nil, nil, projectionError end
    end
    local travelSeconds, previous = 0, start
    for _, stop in ipairs(routeStops) do
      if checkpoint then checkpoint("Scoring route travel time...") end
      local leg = travelTime(previous, stop.point)
      if not Number(leg) or leg < 0 or leg >= UNREACHABLE_TRAVEL_TIME then
        return nil, nil, nil, "The route contains a leg without a valid travel-time estimate."
      end
      travelSeconds = travelSeconds + leg
      previous = stop.point
    end
    local taskSeconds =
      projection.EstimateTaskSeconds(routeStops, false, projectedByStop)
    local estimatedSeconds = travelSeconds + taskSeconds
    return totalXP / math.max(1, estimatedSeconds), estimatedSeconds, totalXP
  end
  local function ReversalPreservesRequirements(first, last)
    local positions, proposed = {}, {}
    for index, stop in ipairs(stops) do
      if checkpoint then checkpoint("Checking route task dependencies...") end
      local position = index >= first and index <= last and first + last - index or index
      proposed[position] = stop
      if stop.routeKey then
        local previous = positions[stop.routeKey]
        if not previous or position < previous then positions[stop.routeKey] = position end
      end
    end
    local questLogCount = initialQuestLogCount
    for position, stop in ipairs(proposed) do
      if checkpoint then checkpoint("Checking route task dependencies...") end
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        local requiredPosition = positions[key]
        if not requiredPosition or requiredPosition >= position then return false end
      end
      if questLogCount ~= nil then
        if stop.kind == "availableQuest" then
          if questLogCount >= ToDo.ActionState.MAX_QUEST_LOG_SIZE then return false end
          questLogCount = questLogCount + 1
        elseif stop.kind == "turnin" then
          questLogCount = math.max(0, questLogCount - 1)
        end
      end
    end
    return true
  end
  if routeObjective == XP_PER_TRAVEL_TIME then
    for _ = 1, TWO_OPT_MAX_PASSES do
      local bestScore, bestTravelSeconds = EvaluateXPRoute(stops)
      local bestFirst, bestLast
      for first = 1, #stops - 1 do
        for last = first + 1, #stops do
          if checkpoint then checkpoint("Improving XP-per-time route order...") end
          if ReversalPreservesRequirements(first, last) then
            ReverseStops(stops, first, last)
            local score, travelSeconds = EvaluateXPRoute(stops)
            if score and (score > bestScore + 0.0001
              or (math.abs(score - bestScore) <= 0.0001
                and travelSeconds < bestTravelSeconds - 0.001)) then
              bestScore, bestTravelSeconds = score, travelSeconds
              bestFirst, bestLast = first, last
            end
            ReverseStops(stops, first, last)
          end
        end
      end
      if not bestFirst then break end
      ReverseStops(stops, bestFirst, bestLast)
      improved = true
    end
    return improved
  end
  for _ = 1, TWO_OPT_MAX_PASSES do
    local reverseDifference, prefixDifference = {}, { [0] = 0 }
    for edge = 1, #stops - 1 do
      if checkpoint then checkpoint("Improving route order...") end
      local from, to = stops[edge].point, stops[edge + 1].point
      reverseDifference[edge] = travelTime(to, from) - travelTime(from, to)
      prefixDifference[edge] = prefixDifference[edge - 1] + reverseDifference[edge]
    end
    local bestFirst, bestLast, bestSaving
    for first = 1, #stops - 1 do
      local before = first == 1 and start or stops[first - 1].point
      local oldEntry = travelTime(before, stops[first].point)
      for last = first + 1, #stops do
        if checkpoint then checkpoint("Improving route order...") end
        local after = last < #stops and stops[last + 1].point or nil
        local oldExit = after and travelTime(stops[last].point, after) or 0
        local newEntry = travelTime(before, stops[last].point)
        local newExit = after and travelTime(stops[first].point, after) or 0
        local reversedEdges = prefixDifference[last - 1] - prefixDifference[first - 1]
        local saving = oldEntry + oldExit - newEntry - newExit - reversedEdges
        if saving > 0.001 and ReversalPreservesRequirements(first, last)
          and (not bestSaving or saving > bestSaving) then
          bestFirst, bestLast, bestSaving = first, last, saving
        end
      end
    end
    if not bestFirst then break end
    ReverseStops(stops, bestFirst, bestLast)
    improved = true
  end
  return improved
end

function Optimizer.SetStopPoint(stop, point)
  stop.point = point
  local detailsByCategory = stop.itemSourceDetailsByCategory
  if type(detailsByCategory) == "table" then
    local details = {}
    for _, detail in ipairs(stop.itemSourceBaseDetails or {}) do
      details[#details + 1] = detail
    end
    local category = type(point) == "table" and point.itemSourceCategory
    for _, detail in ipairs(detailsByCategory[category] or {}) do
      details[#details + 1] = detail
    end
    stop.details = #details > 0 and details or nil
    stop.itemSourceCategory = category
  end
  if stop.kind == "availableQuest" then
    stop.targetName = point.targetName
  end
  if point.questID then
    stop.questID = point.questID
    stop.questTitle = point.questTitle or stop.questTitle
  end
end

local function RefineStopPoints(stops, start, travelTime, checkpoint)
  local changed = false
  for index, stop in ipairs(stops) do
    local before = index == 1 and start or stops[index - 1].point
    local after = index < #stops and stops[index + 1].point or nil
    local bestPoint, bestTime
    for _, point in ipairs(stop.routeCandidates or stop.points) do
      if checkpoint then checkpoint("Selecting route task locations...") end
      local estimate = travelTime(before, point)
      if not stop.routeCandidates and after then
        estimate = estimate + travelTime(point, after)
      end
      if not bestTime or estimate < bestTime - 0.001 then
        bestPoint, bestTime = point, estimate
      end
    end
    if bestPoint and bestPoint ~= stop.point then
      Optimizer.SetStopPoint(stop, bestPoint)
      changed = true
    end
  end
  return changed
end

-- Stops are a caller-owned working set; chosen points and estimates are written in place.
function Optimizer.OrderStops(stops, current, options)
  local routeObjective = options.routeObjective
  if routeObjective == nil then routeObjective = TRAVEL_TIME end
  if routeObjective ~= TRAVEL_TIME and routeObjective ~= XP_PER_TRAVEL_TIME then
    return nil, false, nil, "The selected route objective is invalid."
  end
  local onIncumbent = options.onIncumbent
  local report = options.reportProgress
  local setOrderingProgress = options.setOrderingProgress or function() end
  local clearOrderingProgress = options.clearOrderingProgress or function() end
  local now = options.nowMilliseconds
  local timingNow = options.timingNowMilliseconds
  local log = options.log or function() end
  local hasTurnIn, hasMobXPObjective, hasNoLocationStops = false, false, false
  local greedyDependencyScanBound, greedyPointScanBound = 0, 0
  local refinementPointCount, maxRefinementPoints = 0, 0
  for _, stop in ipairs(stops) do
    greedyDependencyScanBound = greedyDependencyScanBound
      + #(stop.requiredStopKeys or {})
    greedyPointScanBound = greedyPointScanBound + #(stop.points or {})
    local candidatePoints = stop.routeCandidates or stop.points or {}
    refinementPointCount = refinementPointCount + #candidatePoints
    maxRefinementPoints = math.max(maxRefinementPoints, #candidatePoints)
    if stop.noLocation then hasNoLocationStops = true end
    if stop.kind == "turnin" then
      hasTurnIn = true
    elseif stop.kind == "objective"
      and (stop.objectiveTaskType == "kill" or stop.objectiveTaskType == "collect")
      and type(stop.mobXPTargets) == "table" and #stop.mobXPTargets > 0 then
      hasMobXPObjective = true
    end
  end
  local hasXPProjectionInput = hasTurnIn or hasMobXPObjective
  local xpState, xpStateError = options.xpState, nil
  local xpProjection = ToDo.QuestXPProjection
  if hasXPProjectionInput and not xpState and options.readXPState then
    xpState, xpStateError = options.readXPState()
  end
  if routeObjective == XP_PER_TRAVEL_TIME
    and hasXPProjectionInput and not xpState then
    return nil, false, nil, xpStateError
      or "The current player XP state is unavailable for XP-per-estimated-time routing."
  end
  if xpState and type(xpProjection) == "table"
    and type(xpProjection.QuestieMultiplier) == "function" then
    for _, stop in ipairs(stops) do
      if stop.kind == "turnin" and Number(stop.questXPBase)
        and Number(stop.questXPLevel) then
        stop.questXPMultiplier = xpProjection.QuestieMultiplier(
          stop.questID, stop.questXPBase, stop.questXPLevel,
          xpState.level, xpState.maxLevel)
      end
    end
  end
  local timingEnabled = timingNow ~= nil
  local timingStartedAt = timingEnabled and timingNow()
  local canYieldOptimization = report and now and coroutine.running() ~= nil
  local optimizerSliceStartedAt = canYieldOptimization
    and now() or 0
  local optimizerProgressTotal = #stops * (#stops + 1) / 2
    + #stops * (greedyDependencyScanBound + greedyPointScanBound)
  local optimizerProgressCompleted = 0
  local optimizerWorkSinceClockCheck = 0
  local optimizerProgressActive = canYieldOptimization and optimizerProgressTotal > 0
  local optimizerProgressMessage = options.initialProgressLabel
    and string.format("%s (%d tasks)...", options.initialProgressLabel, #stops)
    or string.format(
      "Building the initial route order and travel-time estimates (%d tasks)...",
      #stops)
  if timingEnabled then
    log("Route ordering input", string.format(
      "Starting with %d stops, %d greedy location candidates, and %d refinement location candidates (maximum %d on one stop).",
      #stops, greedyPointScanBound, refinementPointCount, maxRefinementPoints))
  end
  local function OptimizerCheckpoint()
    if optimizerProgressActive then
      optimizerProgressCompleted = math.min(
        optimizerProgressTotal, optimizerProgressCompleted + 1)
    end
    if not canYieldOptimization then return end
    optimizerWorkSinceClockCheck = optimizerWorkSinceClockCheck + 1
    if optimizerWorkSinceClockCheck < 32 then return end
    optimizerWorkSinceClockCheck = 0
    local currentTime = now()
    if currentTime - optimizerSliceStartedAt < 5 then return end
    if optimizerProgressActive then
      setOrderingProgress(
        optimizerProgressCompleted, optimizerProgressTotal)
    end
    report(optimizerProgressMessage)
    optimizerSliceStartedAt = now()
  end
  if optimizerProgressActive then
    setOrderingProgress(0, optimizerProgressTotal)
    report(optimizerProgressMessage)
    optimizerSliceStartedAt = now()
  end
  local hubMatrixMs, travelTimeQueryMs, travelTimeQueryCount = nil, 0, 0
  local greedyMs, improveMs, routeCostMs, hearthstoneMs = 0, 0, 0, 0
  local greedyStartedAt
  local function LogOrderTiming()
    if not timingStartedAt then return end
    local totalMs = math.max(0,
      timingNow() - timingStartedAt)
    local matrixMs = Number(hubMatrixMs) and hubMatrixMs or 0
    local otherMs = math.max(0,
      totalMs - matrixMs - greedyMs - improveMs - routeCostMs - hearthstoneMs)
    log("Route ordering timing", string.format(
      "OrderStops for %d stops took %.1f ms: hub matrix %.1f ms; travel-time queries %.1f ms across %d calls (included in phase times); greedy %.1f ms; 2-opt/point refinement %.1f ms; route validation %.1f ms; Hearthstone analysis %.1f ms; setup/other %.1f ms.",
      #stops, totalMs, matrixMs, travelTimeQueryMs, travelTimeQueryCount,
      greedyMs, improveMs, routeCostMs, hearthstoneMs, otherMs))
  end

  local hasAvailableQuest = false
  for _, stop in ipairs(stops) do
    if stop.kind == "availableQuest" then
      hasAvailableQuest = true
      break
    end
  end
  local questLogCount, deferredQuestStops = options.questLogCount, {}
  if hasAvailableQuest then
    if questLogCount == nil then
      local readCount = options.readQuestLogCount
      if type(readCount) ~= "function" then
        return nil, false, nil, "The quest-log capacity reader is unavailable."
      end
      local countError
      questLogCount, countError = readCount()
      if questLogCount == nil then
        return nil, false, nil, "Could not determine quest-log occupancy: "
          .. tostring(countError)
      end
    end
    if type(questLogCount) ~= "number" or questLogCount < 0
      or questLogCount ~= math.floor(questLogCount) then
      return nil, false, nil, "The current quest-log occupancy is invalid."
    end
  end
  local initialRouteQuestLogCount = questLogCount

  if report then
    report("Building the transport-aware travel-time model...")
  end
  if not HasWorldPoint(current) then
    return nil, false, nil,
      "MapWise did not provide valid world coordinates for the current player position."
  end
  local travelTime, modelError, walkingTime, travelPath, closestStopPoint,
    travelTimeForState, closestStopPointForState, distanceSpeedCeiling,
    fastestCrossContinentTransitSeconds
  local travelTimeOverride, walkingTimeOverride = options.travelTime, options.walkingTime
  if travelTimeOverride ~= nil then
    if type(travelTimeOverride) ~= "function" then
      return nil, false, nil, "The supplied travel-time model is invalid."
    end
    travelTime = travelTimeOverride
    walkingTime = walkingTimeOverride
  elseif options.buildTravelModel then
    travelTime, modelError, walkingTime, travelPath, hubMatrixMs,
      closestStopPoint, travelTimeForState, closestStopPointForState,
      distanceSpeedCeiling, fastestCrossContinentTransitSeconds =
      options.buildTravelModel()
  else
    return nil, false, nil, "A travel-time model is required for route ordering."
  end
  if not travelTime then
    return nil, false, nil,
      modelError or "MapWise could not build the transport-aware travel-time model."
  end
  if walkingTimeOverride then
    if type(walkingTimeOverride) ~= "function" then
      return nil, false, nil, "The supplied walking-time model is invalid."
    end
    local baselineTravelTime = travelTime
    travelTime = function(from, to)
      return baselineTravelTime(from, to, walkingTimeOverride)
    end
    walkingTime = walkingTimeOverride
    closestStopPoint = nil
    travelTimeForState = nil
    closestStopPointForState = nil
    distanceSpeedCeiling = nil
    fastestCrossContinentTransitSeconds = nil
  end
  if timingEnabled then
    local unmeasuredTravelTime = travelTime
    travelTime = function(from, to, override)
      local queryStartedAt = timingNow()
      local estimate = unmeasuredTravelTime(from, to, override)
      travelTimeQueryMs = travelTimeQueryMs + math.max(0,
        timingNow() - queryStartedAt)
      travelTimeQueryCount = travelTimeQueryCount + 1
      return estimate
    end
  end

  greedyStartedAt = timingEnabled and timingNow()
  local origin = current
  local remaining, ordered, orderedRouteKeys = {}, {}, {}
  local function PublishIncumbent()
    if type(onIncumbent) ~= "function" then return end
    local previous, travelSeconds = origin, 0
    for _, stop in ipairs(ordered) do
      OptimizerCheckpoint("Validating the current complete route...")
      local estimatedSeconds = travelTime(previous, stop.point)
      if not Number(estimatedSeconds)
        or estimatedSeconds >= UNREACHABLE_TRAVEL_TIME then
        return
      end
      stop.estimatedTravelSeconds = estimatedSeconds
      if Number(stop.estimatedTaskSeconds) then
        stop.estimatedTotalSeconds =
          estimatedSeconds + stop.estimatedTaskSeconds
      end
      travelSeconds = travelSeconds + estimatedSeconds
      previous = stop.point
    end
    ordered.routeObjective = routeObjective
    local taskSeconds, approximateTaskCounts = 0, 0
    if type(xpProjection) == "table"
      and type(xpProjection.EstimateTaskSeconds) == "function" then
      local playerLevelsByStop
      if xpState and hasXPProjectionInput
        and type(xpProjection.ProjectRoute) == "function" then
        local projectedXP, _, projectedStops =
          xpProjection.ProjectRoute(ordered, xpState)
        if projectedXP ~= nil then playerLevelsByStop = projectedStops end
      end
      taskSeconds, approximateTaskCounts =
        xpProjection.EstimateTaskSeconds(ordered, true,
          playerLevelsByStop or xpState and xpState.level)
    end
    ordered.estimatedTravelSeconds = travelSeconds
    ordered.estimatedTaskSeconds = taskSeconds
    ordered.estimatedTotalSeconds = travelSeconds + taskSeconds
    ordered.approximateTaskCounts = approximateTaskCounts
    local progressMessage = onIncumbent(ordered)
    if type(progressMessage) == "string" and progressMessage ~= "" then
      optimizerProgressMessage = progressMessage
    end
  end
  for _, stop in ipairs(stops) do remaining[#remaining + 1] = stop end
  while #remaining > 0 do
    local bestIndex, bestPoint, bestTime
    local capacityBlocked = false
    for index, stop in ipairs(remaining) do
      OptimizerCheckpoint("Ordering route stops...")
      local ready = true
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        OptimizerCheckpoint("Checking route task dependencies...")
        if not orderedRouteKeys[key] then ready = false; break end
      end
      if ready and stop.kind == "availableQuest"
        and questLogCount >= ToDo.ActionState.MAX_QUEST_LOG_SIZE then
        capacityBlocked = true
      elseif ready then
        local point, estimate = ClosestPoint(
          stop, current, travelTime, OptimizerCheckpoint, closestStopPoint)
        if not bestIndex or estimate < bestTime then
          bestIndex, bestPoint, bestTime = index, point, estimate
        end
      end
    end
    if not bestIndex then
      if capacityBlocked then
        local deferredQuestIDs, retained = {}, {}
        for _, stop in ipairs(remaining) do
          if stop.kind == "availableQuest"
            and questLogCount >= ToDo.ActionState.MAX_QUEST_LOG_SIZE then
            deferredQuestStops[#deferredQuestStops + 1] = stop
            local questID = tonumber(stop.questID)
            if questID then deferredQuestIDs[questID] = true end
          end
        end
        if next(deferredQuestIDs) then
          for _, stop in ipairs(remaining) do
            local deferredPickup = stop.kind == "availableQuest"
              and deferredQuestIDs[tonumber(stop.questID)]
            local deferredFutureStage = stop.futureQuestStage
              and deferredQuestIDs[tonumber(stop.plannedForAvailableQuestID)]
            if not deferredPickup and not deferredFutureStage then
              retained[#retained + 1] = stop
            end
          end
          remaining = retained
          if #remaining == 0 then break end
        else
          LogOrderTiming()
          return nil, false, nil, "The route contains tasks with unsatisfied ordering prerequisites."
        end
      else
        LogOrderTiming()
        return nil, false, nil, "The route contains tasks with unsatisfied ordering prerequisites."
      end
    end
    if not bestIndex then
      if #remaining == 0 then break end
    else
      local stop = table.remove(remaining, bestIndex)
      Optimizer.SetStopPoint(stop, bestPoint)
      ordered[#ordered + 1] = stop
      if stop.routeKey then orderedRouteKeys[stop.routeKey] = true end
      if questLogCount ~= nil then
        if stop.kind == "availableQuest" then
          questLogCount = questLogCount + 1
        elseif stop.kind == "turnin" then
          questLogCount = math.max(0, questLogCount - 1)
        end
      end
      current = bestPoint
    end
  end
  if timingEnabled then
    greedyMs = math.max(0,
      timingNow() - greedyStartedAt)
    log("Greedy route ordering", string.format(
      "Completed the greedy ordering scan for %d stops in %.1f ms.",
      #ordered, greedyMs))
  end
  if optimizerProgressActive then
    setOrderingProgress(optimizerProgressTotal, optimizerProgressTotal)
    report(optimizerProgressMessage)
    clearOrderingProgress()
    optimizerProgressActive = false
    optimizerProgressTotal = 0
  end

  local improveStartedAt = timingEnabled and timingNow()
  local improved = false
  if routeObjective == XP_PER_TRAVEL_TIME then
    if hasXPProjectionInput then
      local totalXP, projectedState, byStop, projectionError =
        xpProjection.ProjectRoute(ordered, xpState)
      if totalXP == nil then
        LogOrderTiming()
        return nil, false, nil, projectionError
      end
    end
  end
  PublishIncumbent()
  local exactOrderStats
  if routeObjective == TRAVEL_TIME and not hasNoLocationStops then
    local exactOrder
    exactOrder, exactOrderStats = ExactTravelOrder(ordered, origin,
      travelTime, initialRouteQuestLogCount, OptimizerCheckpoint)
    if exactOrderStats then
      log("Exact route ordering", string.format(
        "Checked %d states and %d transitions for %d stops%s.",
        exactOrderStats.stateCount, exactOrderStats.transitionCount,
        #ordered, exactOrderStats.limitReached
          and " (state limit reached; retained the incumbent order)" or ""))
    end
    if exactOrder then
      local orderChanged = false
      for index, stop in ipairs(exactOrder) do
        if ordered[index] ~= stop then
          orderChanged = true
          break
        end
      end
      ordered = exactOrder
      if orderChanged then
        improved = true
        PublishIncumbent()
      end
    end
  end
  if not hasNoLocationStops then
    for pass = 1, 2 do
      if timingEnabled then
        log("Route refinement", string.format(
          "Pass %d/2: starting dependency-safe 2-opt for %d stops.",
          pass, #ordered))
      end
      local twoOptStartedAt = timingEnabled
        and timingNow()
      local orderImproved = ImproveOrder(ordered, origin, travelTime,
        initialRouteQuestLogCount, routeObjective, xpState, OptimizerCheckpoint)
      improved = orderImproved or improved
      if timingEnabled then
        log("Route refinement", string.format(
          "Pass %d/2: 2-opt finished in %.1f ms (improved=%s).",
          pass,
          math.max(0, timingNow() - twoOptStartedAt),
          tostring(orderImproved)))
        log("Route refinement", string.format(
          "Pass %d/2: starting location refinement across %d candidates.",
          pass, refinementPointCount))
      end
      if orderImproved then PublishIncumbent() end
      local pointRefinementStartedAt = timingEnabled
        and timingNow()
      local pointsRefined = RefineStopPoints(
        ordered, origin, travelTime, OptimizerCheckpoint)
      if timingEnabled then
        log("Route refinement", string.format(
          "Pass %d/2: location refinement finished in %.1f ms (changed=%s).",
          pass,
          math.max(0, timingNow()
            - pointRefinementStartedAt),
          tostring(pointsRefined)))
      end
      if pointsRefined then
        PublishIncumbent()
      else
        break
      end
    end
  end
  if timingEnabled then
    improveMs = math.max(0,
      timingNow() - improveStartedAt)
  end
  local routeCostStartedAt = timingEnabled and timingNow()
  local previous = origin
  local routeCost = 0
  for _, stop in ipairs(ordered) do
    OptimizerCheckpoint("Validating route travel times...")
    local estimatedSeconds = travelTime(previous, stop.point)
    if not Number(estimatedSeconds) or estimatedSeconds >= UNREACHABLE_TRAVEL_TIME then
      local fromName = type(previous.n) == "string" and previous.n
        or string.format("continent %s (%.0f, %.0f)",
          tostring(previous.c), previous.x, previous.y)
      local toName = type(stop.point.n) == "string" and stop.point.n
        or string.format("continent %s (%.0f, %.0f)",
          tostring(stop.point.c), stop.point.x, stop.point.y)
      if timingEnabled then
        routeCostMs = math.max(0,
          timingNow() - routeCostStartedAt)
        LogOrderTiming()
      end
      return nil, false, nil, string.format(
        "The travel-time model found no walking or known-transit connection from %s to %s. Check discovered flight paths and MapWise transport data.",
        fromName, toName)
    end
    stop.estimatedTravelSeconds = estimatedSeconds
    routeCost = routeCost + estimatedSeconds
    previous = stop.point
  end
  ordered.routeObjective = routeObjective
  local totalXP, finalXPState, xpByStop
  if xpState and hasXPProjectionInput and type(xpProjection) == "table"
    and type(xpProjection.ProjectRoute) == "function" then
    local projectionError
    totalXP, finalXPState, xpByStop, projectionError =
      xpProjection.ProjectRoute(ordered, xpState)
    if totalXP == nil and routeObjective == XP_PER_TRAVEL_TIME then
      if timingEnabled then
        routeCostMs = math.max(0, timingNow() - routeCostStartedAt)
        LogOrderTiming()
      end
      return nil, false, nil, projectionError
    end
  end
  local estimatedTaskSeconds, approximateTaskCounts = 0, 0
  if type(xpProjection) == "table"
    and type(xpProjection.EstimateTaskSeconds) == "function" then
    estimatedTaskSeconds, approximateTaskCounts =
      xpProjection.EstimateTaskSeconds(ordered, true,
        xpByStop or xpState and xpState.level)
  end
  for _, stop in ipairs(ordered) do
    if Number(stop.estimatedTravelSeconds) and Number(stop.estimatedTaskSeconds) then
      stop.estimatedTotalSeconds =
        stop.estimatedTravelSeconds + stop.estimatedTaskSeconds
    end
  end
  ordered.estimatedTravelSeconds = routeCost
  ordered.estimatedTaskSeconds = estimatedTaskSeconds
  ordered.estimatedTotalSeconds = routeCost + estimatedTaskSeconds
  ordered.approximateTaskCounts = approximateTaskCounts
  if totalXP ~= nil then
    local projectedMobXP = 0
    for stop, projected in pairs(xpByStop or {}) do
      local detail
      if projected.kind == "mob" then
        detail = xpProjection.FormatMobXPDetail(projected)
        projectedMobXP = projectedMobXP + projected.reward
        local details = {}
        for _, existing in ipairs(stop.details or {}) do
          details[#details + 1] = existing
        end
        details[#details + 1] = detail
        stop.details = details
      else
        detail = xpProjection.FormatDetail(
          stop.questXPBase, stop.questXPLevel, projected.level,
          projected.reward, projected.levelAfter, stop.questXPAssumed)
        stop.details = stop.finisherDetails
          and { stop.finisherDetails, detail } or { detail }
      end
      stop.projectedXP = projected.reward
      stop.projectedPlayerLevel = projected.level
      stop.projectedPlayerLevelAfter = projected.levelAfter
    end
    ordered.projectedQuestXP = totalXP - projectedMobXP
    ordered.projectedMobXP = projectedMobXP
    ordered.projectedRouteXP = totalXP
    ordered.projectedPlayerLevel = xpState.level
    ordered.projectedPlayerLevelAfter = finalXPState.level
    ordered.xpPerEstimatedHour = ordered.estimatedTotalSeconds > 0
      and totalXP * 3600 / ordered.estimatedTotalSeconds or 0
    ordered.routeObjective = routeObjective
  end
  if timingEnabled then
    routeCostMs = math.max(0,
      timingNow() - routeCostStartedAt)
  end

  if not options.readHearthstone then
    return ordered, improved, travelTime, nil, walkingTime, travelPath,
      deferredQuestStops, travelTimeForState, closestStopPointForState,
      distanceSpeedCeiling, fastestCrossContinentTransitSeconds
  end
  local hearthstoneStartedAt = timingEnabled and timingNow()
  local bindPoint, hearthstoneReady, hearthstoneReason = options.readHearthstone()

  if hearthstoneReady and #ordered > 0 then
    local bestCost, bestPrefix
    local prefixCost = 0
    for prefixCount = 0, #ordered - 1 do
      if prefixCount > 0 then
        local before = prefixCount == 1 and origin or ordered[prefixCount - 1].point
        prefixCost = prefixCost + travelTime(before, ordered[prefixCount].point)
      end
      local nextIndex = prefixCount + 1
      local candidateCost = prefixCost + 10
        + travelTime(bindPoint, ordered[nextIndex].point)
      local routePoint = ordered[nextIndex].point
      for index = nextIndex + 1, #ordered do
        candidateCost = candidateCost + travelTime(routePoint, ordered[index].point)
        routePoint = ordered[index].point
      end
      if not bestCost or candidateCost < bestCost then
        bestCost, bestPrefix = candidateCost, prefixCount
      end
    end
    if bestCost and bestCost < routeCost then
      ordered[bestPrefix + 1].hearthstoneBefore = true
      local after = bestPrefix > 0 and tostring(ordered[bestPrefix].questTitle)
        or "the route start"
      log("Hearthstone routing", string.format(
        "Included one use after %s to %s (estimated %d seconds saved).",
        after, tostring(bindPoint.n or "your bind location"),
        math.floor(routeCost - bestCost + 0.5)))
    else
      log("Hearthstone routing",
        "Ready, but one use would not improve the estimated route.")
    end
  else
    log("Hearthstone routing", "Skipped: " .. tostring(
      hearthstoneReason or "no route stops are available"))
  end
  ordered.hearthstoneAvailable = hearthstoneReady
  ordered.hearthstoneDestination = hearthstoneReady and bindPoint or nil
  if timingEnabled then
    hearthstoneMs = math.max(0,
      timingNow() - hearthstoneStartedAt)
    LogOrderTiming()
  end
  return ordered, improved, travelTime, nil, walkingTime, travelPath, nil,
    travelTimeForState, closestStopPointForState, distanceSpeedCeiling,
    fastestCrossContinentTransitSeconds
end

function Optimizer.PruneBlockedPrerequisiteStops(stops)
  local resolvedStops, resolvedKeys, availableKeys = {}, {}, {}
  for _, stop in ipairs(stops or {}) do
    if type(stop.routeKey) == "string" then availableKeys[stop.routeKey] = true end
  end

  local changed = true
  while changed do
    changed = false
    for _, stop in ipairs(stops or {}) do
      if not resolvedStops[stop] then
        local ready = true
        for _, key in ipairs(stop.requiredStopKeys or {}) do
          if not resolvedKeys[key] then ready = false; break end
        end
        if ready then
          resolvedStops[stop] = true
          if type(stop.routeKey) == "string" then resolvedKeys[stop.routeKey] = true end
          changed = true
        end
      end
    end
  end

  local retained, blocked = {}, {}
  for _, stop in ipairs(stops or {}) do
    if resolvedStops[stop] then
      retained[#retained + 1] = stop
    else
      local missingKeys, blockedKeys = {}, {}
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        if not resolvedKeys[key] then
          local target = availableKeys[key] and blockedKeys or missingKeys
          target[#target + 1] = key
        end
      end
      blocked[#blocked + 1] = {
        stop = stop,
        missingKeys = missingKeys,
        blockedKeys = blockedKeys,
      }
    end
  end
  return retained, blocked
end
