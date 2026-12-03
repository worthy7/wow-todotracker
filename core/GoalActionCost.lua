local _, ToDo = ...
ToDo = ToDo or {}

local GoalActionCost = {}
ToDo.GoalActionCost = GoalActionCost

local UNREACHABLE_TRAVEL_TIME = 1000000000

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function hasWorldPoint(point)
  return type(point) == "table" and number(point.c)
    and number(point.x) and number(point.y)
end

local function taskSeconds(stop, options, point)
  if type(options.taskSecondsForState) == "function" then
    local seconds, estimateError =
      options.taskSecondsForState(stop, tonumber(options.playerLevel), point)
    if seconds == nil then return nil, estimateError end
    return tonumber(seconds)
  end
  local seconds = stop.estimatedTaskSeconds
  if seconds == nil then return 0 end
  return tonumber(seconds)
end

local function estimateTravel(travelTime, fromPoint, toPoint, title, options)
  local seconds
  if type(options.travelTimeForState) == "function" then
    seconds = options.travelTimeForState(fromPoint, toPoint,
      options.flightPathState)
  else
    seconds = travelTime(fromPoint, toPoint)
  end
  if not number(seconds) or seconds < 0 or seconds >= UNREACHABLE_TRAVEL_TIME then
    return nil, "No usable travel-time estimate is available for "
      .. tostring(title) .. "."
  end
  return seconds
end

function GoalActionCost.HeldItemCompletes(stop, state)
  if type(stop) ~= "table" or stop.heldItemCompletes ~= true then return false end
  local bags = type(state) == "table" and state.bagItems
  local itemID, required = tonumber(stop.objectiveItemID), tonumber(stop.objectiveRequired)
  if type(bags) ~= "table" or itemID == nil or required == nil then return false end
  local simulator = ToDo.TaskActionSimulator
  local target = type(simulator) == "table"
    and type(simulator.ItemInventoryTarget) == "function"
    and simulator.ItemInventoryTarget(state, stop) or required
  return (tonumber(bags[itemID]) or 0) >= target
end

function GoalActionCost.PrepareQuestStartObjectivePoints(route, travelTime)
  if type(route) ~= "table" then
    return nil, "A route is required to select objective locations."
  end
  local prepared = {}
  for key, value in pairs(route) do
    if type(key) ~= "number" then prepared[key] = value end
  end
  for index, stop in ipairs(route) do
    if type(stop) == "table" and stop.kind == "objective"
      and stop.noLocation ~= true
      and type(stop.questStartPoints) == "table"
      and #stop.questStartPoints > 0 then
      local points = type(stop.points) == "table" and stop.points or {}
      if #points == 0 and type(stop.routeCandidates) == "table" then
        points = stop.routeCandidates
      end
      local bestPoint, bestSeconds
      local startPoints = stop.questStartPoints
      if type(startPoints) == "table" and type(travelTime) == "function" then
        for _, candidate in ipairs(points) do
          if hasWorldPoint(candidate) then
            for _, startPoint in ipairs(startPoints) do
              if hasWorldPoint(startPoint) then
                local seconds = travelTime(startPoint, candidate)
                if number(seconds) and seconds >= 0
                  and seconds < UNREACHABLE_TRAVEL_TIME
                  and (bestSeconds == nil or seconds < bestSeconds) then
                  bestPoint, bestSeconds = candidate, seconds
                end
              end
            end
          end
        end
      end
      local selectedPoint = bestPoint
      if not selectedPoint then
        for _, candidate in ipairs(points) do
          if hasWorldPoint(candidate) then
            selectedPoint = candidate
            break
          end
        end
      end
      selectedPoint = selectedPoint or
        (hasWorldPoint(stop.point) and stop.point or nil)
      if selectedPoint and selectedPoint ~= stop.point then
        local copy = {}
        for key, value in pairs(stop) do copy[key] = value end
        copy.point = selectedPoint
        prepared[index] = copy
      else
        prepared[index] = stop
      end
    else
      prepared[index] = stop
    end
  end
  return prepared
end

function GoalActionCost.Estimate(stop, fromPoint, travelTime, options)
  options = type(options) == "table" and options or {}
  if type(stop) ~= "table" then
    return nil, "A task action is required to estimate its cost."
  end
  if GoalActionCost.HeldItemCompletes(stop, options.flightPathState) then
    return {
      taskSeconds = 0,
      travelChoices = { { seconds = 0, hearthstone = false } },
      point = hasWorldPoint(fromPoint) and fromPoint or nil,
      heldItems = true,
    }
  end

  local destination = stop.point
  if stop.noLocation ~= true and not hasWorldPoint(destination)
    and (type(options.closestStopPointForState) == "function"
      or type(options.closestStopPoint) == "function") then
    local resolvedPoint
    if type(options.closestStopPointForState) == "function" then
      resolvedPoint = options.closestStopPointForState(stop,
        fromPoint, options.flightPathState)
    else
      resolvedPoint = options.closestStopPoint(stop, fromPoint)
    end
    destination = resolvedPoint
  end
  if stop.noLocation ~= true and not hasWorldPoint(destination)
    and stop.dungeonRegionKey then
    local bestSeconds
    for _, point in ipairs(stop.points or {}) do
      if hasWorldPoint(point) then
        local seconds = estimateTravel(travelTime, fromPoint, point,
          stop.questTitle or stop.kind, options)
        if seconds and (not bestSeconds or seconds < bestSeconds) then
          destination, bestSeconds = point, seconds
        end
      end
    end
  end
  local taskEstimate, taskEstimateError = taskSeconds(stop, options, destination)
  if taskEstimate == nil then
    return nil, taskEstimateError or "The estimated task duration is invalid for "
      .. tostring(stop.questTitle or stop.kind) .. ".", nil
  end
  if not number(taskEstimate) or taskEstimate < 0 then
    return nil, "The estimated task duration is invalid for "
      .. tostring(stop.questTitle or stop.kind) .. ".", nil
  end
  local projection = ToDo.QuestXPProjection
  local isInstant = stop.objectiveTaskType == "collect"
    and type(projection) == "table"
    and type(projection.IsInstantItemSource) == "function"
    and projection.IsInstantItemSource or nil
  if isInstant and isInstant(destination) then taskEstimate = 0 end

  local travelSeconds = 0
  if stop.noLocation ~= true then
    if type(travelTime) ~= "function" or not hasWorldPoint(fromPoint)
      or not hasWorldPoint(destination) then
      return nil, "A route leg cannot be estimated for "
        .. tostring(stop.questTitle or stop.kind) .. ".", taskEstimate,
        hasWorldPoint(destination) and destination or nil
    end
    local estimate, travelError =
      estimateTravel(travelTime, fromPoint, destination,
        stop.questTitle or stop.kind, options)
    if estimate == nil then
      return nil, travelError, taskEstimate, destination
    end
    travelSeconds = estimate
    -- Candidate selection is travel-only, so a nearby farm can hide a
    -- slightly farther Auction House whose purchase takes no activity time.
    if isInstant and taskEstimate > 0 and not hasWorldPoint(stop.point) then
      for _, candidate in ipairs(stop.points or {}) do
        if candidate ~= destination and isInstant(candidate)
          and hasWorldPoint(candidate) then
          local candidateTravel = estimateTravel(travelTime, fromPoint,
            candidate, stop.questTitle or stop.kind, options)
          if candidateTravel and candidateTravel < travelSeconds + taskEstimate then
            destination, travelSeconds, taskEstimate = candidate, candidateTravel, 0
          end
        end
      end
    end
  end

  local travelChoices = {
    { seconds = travelSeconds, hearthstone = false },
  }
  local hearthstoneDestination = options.hearthstoneDestination
  if stop.noLocation ~= true and options.hearthstoneAvailable == true
    and options.hearthstoneUsed ~= true
    and hasWorldPoint(hearthstoneDestination) then
    local hearthstoneTravel =
      estimateTravel(travelTime, hearthstoneDestination, destination,
        stop.questTitle or stop.kind, options)
    if hearthstoneTravel ~= nil then
      local totalHearthstoneTravel = hearthstoneTravel + 10
      if totalHearthstoneTravel < travelSeconds then
        travelChoices[#travelChoices + 1] = {
          seconds = totalHearthstoneTravel,
          hearthstone = true,
        }
      end
    end
  end

  return {
    taskSeconds = taskEstimate,
    travelChoices = travelChoices,
    point = hasWorldPoint(destination) and destination or nil,
  }
end
