local _, ToDo = ...
ToDo = ToDo or {}

local Geometry = {}
ToDo.RouteGeometry = Geometry

local function number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function worldAPI()
  local ports = ToDo.Ports
  local game = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow")
  return type(game) == "table" and game or nil
end

local function vectorXY(value)
  if type(value) == "table" and number(value.x) and number(value.y) then
    return value.x, value.y
  end
  if value ~= nil then
    local ok, x, y = pcall(function() return value:GetXY() end)
    if ok and number(x) and number(y) then return x, y end
  end
end

local function validPoint(point)
  return type(point) == "table" and number(point.c)
    and number(point.x) and number(point.y)
end

local function mapWisePlanner()
  local ports = ToDo.Ports
  local api = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("mapwise")
  return type(api) == "table" and api.RoutePlanner
end

local function mapWiseWorldFallback(mapID, x, y, name, reason)
  local planner = mapWisePlanner()
  if type(planner) == "table" and type(planner.World) == "function" then
    local ok, point = pcall(planner.World, planner, mapID, x, y, name)
    if ok and validPoint(point) then return point end
    reason = reason .. " MapWise's backup conversion failed."
  else
    reason = reason .. " MapWise's backup conversion is unavailable."
  end
  return nil, reason
end

local function mapWisePlayerFallback(reason)
  local planner = mapWisePlanner()
  if type(planner) == "table" and type(planner.Player) == "function" then
    local ok, point = pcall(planner.Player, planner)
    if ok and validPoint(point) then return point end
  end
  return nil, reason .. " MapWise backup is unavailable."
end

function Geometry.World(mapID, x, y, name)
  mapID, x, y = tonumber(mapID), tonumber(x), tonumber(y)
  if not number(mapID) or mapID <= 0 or not number(x) or not number(y)
    or x < 0 or x > 1 or y < 0 or y > 1 then
    return nil, "Invalid map coordinates."
  end

  local game = worldAPI()
  local map = type(game) == "table" and game.C_Map
  local createVector = type(game) == "table" and game.CreateVector2D
  if type(createVector) ~= "function" then createVector = CreateVector2D end
  if type(map) ~= "table" or type(map.GetWorldPosFromMapPos) ~= "function"
    or type(createVector) ~= "function" then
    return mapWiseWorldFallback(mapID, x, y, name,
      "The client map-coordinate API is unavailable.")
  end

  local vectorOK, position = pcall(createVector, x, y)
  if not vectorOK or not position then
    return mapWiseWorldFallback(mapID, x, y, name,
      "The client could not create map coordinates.")
  end
  local converted, continent, worldPosition =
    pcall(map.GetWorldPosFromMapPos, mapID, position)
  if not converted then
    return mapWiseWorldFallback(mapID, x, y, name,
      "The client map-coordinate conversion failed: " .. tostring(continent))
  end
  local worldX, worldY = vectorXY(worldPosition)
  if not number(continent) or not worldX or not worldY then
    return mapWiseWorldFallback(mapID, x, y, name,
      "The client could not resolve the map coordinates to a world point.")
  end

  return {
    c = continent,
    x = worldX,
    y = worldY,
    zone = tostring(mapID),
    mx = x,
    my = y,
    name = name,
    n = name,
  }
end

function Geometry.Player()
  local game = worldAPI()
  if type(game) == "table" and type(game.GetRouteWorldPosition) == "function" then
    local worldOK, worldPosition = pcall(game.GetRouteWorldPosition, game)
    if not worldOK then
      return nil, "The client route-world position lookup failed: "
        .. tostring(worldPosition)
    end
    if worldPosition ~= nil then
      if validPoint(worldPosition) then return worldPosition end
      return nil, "The client returned invalid route-world coordinates."
    end
  end
  local map = type(game) == "table" and game.C_Map
  if type(map) ~= "table" or type(map.GetBestMapForUnit) ~= "function"
    or type(map.GetPlayerMapPosition) ~= "function" then
    return mapWisePlayerFallback("The client player-map APIs are unavailable.")
  end

  local mapOK, mapID = pcall(map.GetBestMapForUnit, "player")
  mapID = mapOK and tonumber(mapID)
  if not number(mapID) or mapID <= 0 then
    return mapWisePlayerFallback("The client could not determine the player's map.")
  end
  local positionOK, position = pcall(map.GetPlayerMapPosition, mapID, "player")
  if not positionOK then
    return mapWisePlayerFallback(
      "The client could not read the player's map position: " .. tostring(position))
  end
  local x, y = vectorXY(position)
  if not x or not y then
    return mapWisePlayerFallback("The player's map position is not available.")
  end
  local point, reason = Geometry.World(mapID, x, y, "Your current position")
  if point then return point end
  return mapWisePlayerFallback(reason)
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

local function spellKnown(game, spellID)
  for _, name in ipairs({ "IsPlayerSpell", "IsSpellKnown" }) do
    local query = game[name]
    if type(query) == "function" then
      local ok, known = pcall(query, spellID)
      if ok and (known == true or known == 1) then return true end
    end
  end
  return false
end

local function spellSpeedPercent(game, spellID, fallback)
  local spells = game.C_Spell
  local getDescription = type(spells) == "table" and spells.GetSpellDescription
  if type(getDescription) ~= "function" then return fallback end
  local ok, description = pcall(getDescription, spellID)
  if not ok or type(description) ~= "string" then return fallback end
  local percent = tonumber(description:match("(%d+)%s*%%"))
  if number(percent) and percent >= 10 and percent <= 100 then return percent end
  return fallback
end

function Geometry.Movement()
  local game = worldAPI()
  if type(game) ~= "table" then return { { name = "Walk", speed = 7, cast = 0 } } end

  local options = { { name = "Walk", speed = 7, cast = 0 } }
  for _, spell in ipairs({
    { 783, "Travel Form", 40, 0 },
    { 2645, "Ghost Wolf", 40, 3 },
    { 5118, "Aspect of the Cheetah", 30, 0 },
  }) do
    if spellKnown(game, spell[1]) then
      local percent = spellSpeedPercent(game, spell[1], spell[3])
      options[#options + 1] = {
        name = spell[2],
        speed = 7 * (1 + percent / 100),
        cast = spell[4],
        estimated = true,
      }
    end
  end

  if type(game.UnitRace) == "function" then
    local ok, _, race = pcall(game.UnitRace, "player")
    if ok and race == "Tauren" then
      options[#options + 1] = {
        name = "Plainsrunning (+30%, no buildup)",
        speed = 9.1,
        cast = 0,
        estimated = true,
      }
    end
  end

  if type(game.IsMounted) == "function" and type(game.GetUnitSpeed) == "function" then
    local mountedOK, mounted = pcall(game.IsMounted)
    local speedOK, _, runSpeed = pcall(game.GetUnitSpeed, "player")
    if mountedOK and (mounted == true or mounted == 1)
      and speedOK and number(runSpeed) and runSpeed > 7 and runSpeed <= 28 then
      options[#options + 1] = {
        name = "Current mount",
        speed = runSpeed,
        cast = 3,
        estimated = true,
      }
    end
  end

  return options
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
