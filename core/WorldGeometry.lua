local _, ToDo = ...

local Geometry = {}
ToDo.WorldGeometry = Geometry

local function number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function validPoint(point)
  return type(point) == "table" and number(point.c)
    and number(point.x) and number(point.y)
end

function Geometry.DistanceSquared(first, second)
  if not validPoint(first) or not validPoint(second) then return nil end
  local dx, dy = first.x - second.x, first.y - second.y
  return dx * dx + dy * dy
end

function Geometry.Distance(first, second)
  local distanceSquared = Geometry.DistanceSquared(first, second)
  return distanceSquared and math.sqrt(distanceSquared)
end

-- Terrain-aware walking yards from the precomputed walking network.
function Geometry.WalkingDistance(first, second)
  if not validPoint(first) or not validPoint(second) then return nil end
  local network = ToDo.WalkNetwork
  if type(network) == "table" and type(network.Yards) == "function" then
    return network.Yards(first, second)
  end
  return Geometry.Distance(first, second)
end

function Geometry.WalkTime(distance, movement)
  if not number(distance) or distance < 0 or type(movement) ~= "table" then return nil end
  local best, bestName = math.huge, "Walk"
  for _, option in ipairs(movement) do
    if type(option) == "table" and number(option.speed) and option.speed > 0 then
      local seconds = distance / option.speed + (number(option.cast) and option.cast or 0)
      if seconds < best then best, bestName = seconds, option.name or bestName end
    end
  end
  if best == math.huge then return nil end
  return best, bestName
end

return Geometry
