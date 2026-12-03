local _, ToDo = ...
ToDo = ToDo or {}

local Context = {}
ToDo.WorldContext = Context

local BASE_WALK_SPEED = 7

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

function Context.World(mapID, x, y, name)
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
    return nil, "The client map-coordinate API is unavailable."
  end

  local vectorOK, position = pcall(createVector, x, y)
  if not vectorOK or not position then
    return nil, "The client could not create map coordinates."
  end
  local converted, continent, worldPosition =
    pcall(map.GetWorldPosFromMapPos, mapID, position)
  if not converted then
    return nil, "The client map-coordinate conversion failed: " .. tostring(continent)
  end
  local worldX, worldY = vectorXY(worldPosition)
  if not number(continent) or not worldX or not worldY then
    return nil, "The client could not resolve the map coordinates to a world point."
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
    source = "WoW",
  }
end

function Context.Player()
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
    return nil, "The client player-map APIs are unavailable."
  end

  local mapOK, mapID = pcall(map.GetBestMapForUnit, "player")
  mapID = mapOK and tonumber(mapID)
  if not number(mapID) or mapID <= 0 then
    return nil, "The client could not determine the player's map."
  end
  local positionOK, position = pcall(map.GetPlayerMapPosition, mapID, "player")
  if not positionOK then
    return nil, "The client could not read the player's map position: " .. tostring(position)
  end
  local x, y = vectorXY(position)
  if not x or not y then
    return nil, "The player's map position is not available."
  end
  local point, reason = Context.World(mapID, x, y, "Your current position")
  if point then return point end
  return nil, reason
end

local function dungeonEntranceAnchor(game)
  if type(game) ~= "table" or type(game.IsInInstance) ~= "function"
    or type(game.GetInstanceInfo) ~= "function" then
    return nil, "The client instance APIs are unavailable."
  end

  local inInstanceOK, inInstance = pcall(game.IsInInstance)
  if not inInstanceOK then
    return nil, "Could not read the current instance state: " .. tostring(inInstance)
  end
  if inInstance ~= true then
    return nil
  end
  local info = { pcall(game.GetInstanceInfo) }
  if not info[1] then
    return nil, "Could not read the current instance: " .. tostring(info[2])
  end

  local instanceName = type(info[2]) == "string" and info[2] or nil
  local instanceID = tonumber(info[9])
  local ports = ToDo.Ports
  local oneForAll = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("oneForAll")
  local dungeons = type(oneForAll) == "table" and oneForAll.DUNGEONS
  if type(dungeons) ~= "table" then
    return nil, "OneForAll dungeon entrance data is unavailable."
  end

  local function normalizedName(value)
    return type(value) == "string" and value:lower():gsub("^%s+", "")
      :gsub("%s+$", ""):gsub("^the%s+", "")
  end
  local nameMatch, idMatch
  for _, dungeon in ipairs(dungeons) do
    if type(dungeon) == "table" then
      if instanceName and normalizedName(dungeon.name) == normalizedName(instanceName) then
        if nameMatch ~= nil then
          nameMatch = false
        else
          nameMatch = dungeon
        end
      end
      if instanceID and tonumber(dungeon.instanceID) == instanceID then
        if idMatch ~= nil then
          idMatch = false
        else
          idMatch = dungeon
        end
      end
    end
  end
  local dungeon = (nameMatch ~= false and nameMatch) or (idMatch ~= false and idMatch)
  if type(dungeon) ~= "table" then
    return nil, "No known dungeon entrance matches " .. tostring(instanceName or instanceID) .. "."
  end

  local mapZone = dungeon.mapZone
  local mapIDs = oneForAll.MAP_IDS
  local mapID = type(mapIDs) == "table" and tonumber(mapIDs[mapZone])
  if (not number(mapID) or mapID <= 0)
    and type(oneForAll.FindMapID) == "function" then
    local mapOK, found = pcall(oneForAll.FindMapID, oneForAll, mapZone)
    mapID = mapOK and tonumber(found) or nil
  end
  local x, y = tonumber(dungeon.mapX), tonumber(dungeon.mapY)
  if not number(mapID) or mapID <= 0 or not number(x) or not number(y) then
    return nil, "The matched dungeon has no usable recorded entrance coordinates."
  end

  local point, reason = Context.World(mapID, x / 100, y / 100,
    tostring(dungeon.name or instanceName) .. " entrance (approximate)")
  if not point then return nil, reason end
  point.approximate = true
  point.dungeonName = dungeon.name or instanceName
  point.dungeonKey = type(dungeon.key) == "string" and dungeon.key or nil
  point.positionSource = "OneForAll recorded dungeon entrance"
  point.entranceCoordinatesUnverified = dungeon.coordsUnverified == true
  return point
end

function Context.RouteOrigin()
  local game = worldAPI()
  if type(game) == "table" and type(game.IsInInstance) == "function" then
    local ok, inside = pcall(game.IsInInstance)
    if not ok then
      return nil, "Could not read the current instance state: " .. tostring(inside)
    end
    if inside == true then return dungeonEntranceAnchor(game) end
  end
  local point, playerError = Context.Player()
  if point then return point end
  local anchor, anchorError = dungeonEntranceAnchor(game)
  if anchor then return anchor end
  return nil, anchorError or playerError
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

local function hasCollectedMount(game)
  local journal = game.C_MountJournal
  if type(journal) ~= "table" or type(journal.GetMountIDs) ~= "function"
    or type(journal.GetMountInfoByID) ~= "function" then
    return false
  end

  local idsOK, mountIDs = pcall(journal.GetMountIDs)
  if not idsOK or type(mountIDs) ~= "table" then return false end

  for _, mountID in ipairs(mountIDs) do
    local ok, _, _, _, _, _, _, isCollected =
      pcall(journal.GetMountInfoByID, mountID)
    if ok and (isCollected == true or isCollected == 1) then return true end
  end
  return false
end

function Context.Movement()
  local game = worldAPI()
  if type(game) ~= "table" then
    return { { name = "Walk", speed = BASE_WALK_SPEED, cast = 0 } }
  end

  local options = { { name = "Walk", speed = BASE_WALK_SPEED, cast = 0 } }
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

  if hasCollectedMount(game) then
    options[#options + 1] = {
      name = "Mount",
      speed = BASE_WALK_SPEED * 1.6,
      cast = 3,
      estimated = true,
    }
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
    -- Clients with secret values reject addon comparisons of a secret speed.
    if speedOK and type(game.issecretvalue) == "function"
      and game.issecretvalue(runSpeed) then
      speedOK = false
    end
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

function Context.CaptureTravel(flightPathProfile)
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) ~= "table" or type(catalog.GetMapWiseData) ~= "function" then
    return nil, "The cached MapWise route catalog is unavailable."
  end
  local ports = ToDo.Ports
  local mapwise = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("mapwise") or nil
  local data, dataError = catalog.GetMapWiseData(mapwise)
  if type(data) ~= "table" then
    return nil, "Cached MapWise route data is unavailable: " .. tostring(dataError)
  end

  local game = worldAPI()
  if type(game) ~= "table" or type(game.UnitFactionGroup) ~= "function" then
    return nil, "The player faction is unavailable for filtering travel hubs."
  end
  local factionOK, playerFaction = pcall(game.UnitFactionGroup, "player")
  if not factionOK then
    return nil, "Could not read the player faction: " .. tostring(playerFaction)
  end
  if playerFaction ~= "Alliance" and playerFaction ~= "Horde" then
    return nil, "The client did not return a valid player faction for travel estimates."
  end

  if flightPathProfile == nil then
    local knowledge = ToDo.FlightPathKnowledge
    if type(knowledge) == "table" and type(knowledge.GetProfile) == "function" then
      flightPathProfile = knowledge.GetProfile()
    end
  end
  if type(flightPathProfile) ~= "table" then
    return nil, "Flight-path knowledge is unavailable for travel estimates."
  end
  return {
    mapWiseData = data,
    playerFaction = playerFaction,
    movement = Context.Movement(),
    flightPathProfile = flightPathProfile,
  }
end

return Context
