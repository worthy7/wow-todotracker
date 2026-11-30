local _, ToDo = ...
ToDo = ToDo or {}

local BestRouteTemplate = {}
ToDo.BestRouteTemplate = BestRouteTemplate

local MAX_ROUTE_STEPS = 10000

local function finiteNumber(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function validateArray(value, name)
  if type(value) ~= "table" then
    return nil, name .. " must be a table."
  end
  local count, maximumIndex = 0, 0
  for key in pairs(value) do
    if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
      return nil, name .. " must be a dense array."
    end
    count = count + 1
    if key > maximumIndex then maximumIndex = key end
  end
  if count ~= maximumIndex then
    return nil, name .. " must not contain holes."
  end
  return count
end

function BestRouteTemplate.Validate(data)
  if data == nil then return nil end
  if type(data) ~= "table" then return "The best-route artifact must be a table." end
  if data.schemaVersion ~= 1 then
    return "Unsupported best-route artifact schema version."
  end
  if data.best == nil then return nil end
  if type(data.best) ~= "table" then
    return "The best-route artifact is missing its best-route record."
  end

  local best = data.best
  if not finiteNumber(best.costSeconds) or best.costSeconds < 0 then
    return "The best-route cost must be a finite nonnegative number."
  end
  local routeCount, routeError = validateArray(best.routeKeys, "Route keys")
  if not routeCount then return routeError end
  local stepCount, stepError = validateArray(best.steps, "Route steps")
  if not stepCount then return stepError end
  if routeCount == 0 or routeCount > MAX_ROUTE_STEPS then
    return "The best route must contain between 1 and "
      .. tostring(MAX_ROUTE_STEPS) .. " steps."
  end
  if stepCount ~= routeCount then
    return "The best-route keys and steps must have matching lengths."
  end

  for index = 1, routeCount do
    local routeKey, step = best.routeKeys[index], best.steps[index]
    if type(routeKey) ~= "string" or routeKey == "" then
      return "Every best-route key must be a nonempty string."
    end
    if type(step) ~= "table" or step.routeKey ~= routeKey then
      return "Every best-route step must match its route key."
    end
    if step.point ~= nil then
      local point = step.point
      if type(point) ~= "table" or not finiteNumber(point.c)
        or not finiteNumber(point.x) or not finiteNumber(point.y) then
        return "A saved route point must have finite map and coordinate values."
      end
    end
  end
  return nil
end

local function copyPoint(point)
  local copy = {}
  for key, value in pairs(point) do copy[key] = value end
  return copy
end

local function copyStop(stop, savedStep)
  local copy = {}
  for key, value in pairs(stop) do copy[key] = value end
  if type(savedStep.point) == "table" then
    copy.point = copyPoint(savedStep.point)
  end
  if savedStep.hearthstoneBefore ~= nil then
    copy.hearthstoneBefore = savedStep.hearthstoneBefore == true
  end
  return copy
end

function BestRouteTemplate.Reconcile(data, currentRoute)
  local validationError = BestRouteTemplate.Validate(data)
  if validationError then return nil, nil, validationError end
  if type(currentRoute) ~= "table" then
    return nil, nil, "The current route must be a table."
  end
  if type(data) ~= "table" or type(data.best) ~= "table" then
    return nil, { available = false }, nil
  end

  local currentByKey = {}
  for _, stop in ipairs(currentRoute) do
    if type(stop) == "table" and type(stop.routeKey) == "string"
      and currentByKey[stop.routeKey] == nil then
      currentByKey[stop.routeKey] = stop
    end
  end

  local candidate, stats = {}, {
    available = true,
    savedSteps = #data.best.steps,
    matchedSteps = 0,
    missingSavedSteps = 0,
    currentOnlySteps = 0,
    missingSelectedPointSteps = 0,
  }
  for key, value in pairs(currentRoute) do
    if type(key) ~= "number" then candidate[key] = value end
  end

  local savedKeys = {}
  for _, savedStep in ipairs(data.best.steps) do
    savedKeys[savedStep.routeKey] = true
    local current = currentByKey[savedStep.routeKey]
    if current then
      candidate[#candidate + 1] = copyStop(current, savedStep)
      stats.matchedSteps = stats.matchedSteps + 1
    else
      stats.missingSavedSteps = stats.missingSavedSteps + 1
    end
  end

  for index, stop in ipairs(currentRoute) do
    if type(stop) == "table"
      and (type(stop.routeKey) ~= "string" or not savedKeys[stop.routeKey]) then
      candidate[#candidate + 1] = copyStop(stop, {})
      stats.currentOnlySteps = stats.currentOnlySteps + 1
    end
  end

  for _, stop in ipairs(candidate) do
    local point = stop.point
    if stop.noLocation ~= true
      and not (type(point) == "table" and finiteNumber(point.c)
        and finiteNumber(point.x) and finiteNumber(point.y)) then
      stats.missingSelectedPointSteps = stats.missingSelectedPointSteps + 1
    end
  end

  if stats.matchedSteps == 0 then return nil, stats, nil end
  return candidate, stats, nil
end
