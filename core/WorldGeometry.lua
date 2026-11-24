local _, ToDo = ...

local Geometry = {}
ToDo.WorldGeometry = Geometry

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function validPoint(point)
  return type(point) == "table" and number(point.c)
    and number(point.x) and number(point.y)
end

function Geometry.DistanceSquared(first, second)
  if type(first) ~= "table" or type(second) ~= "table" then return nil end
  local fx, fy, sx, sy = first.x, first.y, second.x, second.y
  if type(fx) ~= "number" or fx - fx ~= 0 or type(fy) ~= "number" or fy - fy ~= 0
    or type(sx) ~= "number" or sx - sx ~= 0 or type(sy) ~= "number" or sy - sy ~= 0
    or not number(first.c) or not number(second.c) then
    return nil
  end
  local dx, dy = fx - sx, fy - sy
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
  if first.c == second.c and first.x == second.x and first.y == second.y then
    return 0
  end
  return nil, "The walking network is unavailable."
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
