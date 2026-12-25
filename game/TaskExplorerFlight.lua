local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local Flight = {}
ToDo.TaskExplorerFlight = Flight

local function wow()
  return type(ToDo.Ports) == "table" and ToDo.Ports.Get("wow")
end

local FLIGHT_CONTINENTS = {
  { id = 1414, name = "Kalimdor" },
  { id = 1415, name = "Eastern Kingdoms" },
}
local FLIGHT_STATUS_TEXTURES = {
  discovered = "Interface\\RAIDFRAME\\ReadyCheck-Ready",
}
local STATUS_LABELS = {
  discovered = "Discovered",
  notDiscovered = "Not discovered",
  unknown = "Unknown",
  known = "Known",
  notKnown = "Not known",
  missing = "Missing",
  blacklisted = "Blacklisted",
}

local FLIGHT_MAP_CANDIDATES = { 1414, 1415, 1463, 1464 }
local FLIGHT_MAP_NAMES = {
  [1414] = "Kalimdor",
  [1415] = "Eastern Kingdoms",
  [1463] = "Eastern Kingdoms",
  [1464] = "Kalimdor",
}

local function isFlightMapCandidate(mapID)
  mapID = tonumber(mapID)
  for _, candidate in ipairs(FLIGHT_MAP_CANDIDATES) do
    if candidate == mapID then return true end
  end
  return false
end

local function continentHasMasters(continentData)
  return type(continentData) == "table"
    and type(continentData.masters) == "table"
    and next(continentData.masters) ~= nil
end

local function mapName(mapID)
  local game = wow()
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapAPI) == "table" and type(mapAPI.GetMapInfo) == "function" then
    local ok, info = pcall(mapAPI.GetMapInfo, tonumber(mapID))
    if ok and type(info) == "table" and type(info.name) == "string"
      and info.name ~= "" then
      return info.name
    end
  end
  return FLIGHT_MAP_NAMES[tonumber(mapID)]
end

local function flightRowFactionAllowed(row)
  if type(row) ~= "table" or row.faction == nil then return true end
  local game = wow()
  if type(game) ~= "table" or type(game.UnitFactionGroup) ~= "function" then
    return true
  end
  local factionOK, playerFaction = pcall(game.UnitFactionGroup, "player")
  if not factionOK or (playerFaction ~= "Alliance" and playerFaction ~= "Horde") then
    return true
  end

  local factionEnum = type(game.Enum) == "table" and game.Enum.FlightPathFaction or nil
  local neutralID = type(factionEnum) == "table" and factionEnum.Neutral or 0
  local allianceID = type(factionEnum) == "table" and factionEnum.Alliance or 2
  local hordeID = type(factionEnum) == "table" and factionEnum.Horde or 1
  local nodeFaction = tonumber(row.faction) or row.faction
  if nodeFaction == neutralID or nodeFaction == "Neutral" then return true end
  if playerFaction == "Alliance" and nodeFaction == allianceID then return true end
  if playerFaction == "Horde" and nodeFaction == hordeID then return true end
  if type(nodeFaction) ~= "string" then return false end
  nodeFaction = nodeFaction:upper()
  if nodeFaction == "NEUTRAL" or nodeFaction == "N" then return true end
  if playerFaction == "Alliance" then
    return nodeFaction == "A" or nodeFaction == "ALLIANCE"
  end
  return nodeFaction == "H" or nodeFaction == "HORDE"
end

local function flightContinentDefinitions(profile)
  local definitions = {}
  for index, continent in ipairs(FLIGHT_CONTINENTS) do
    definitions[index] = {
      id = continent.id,
      name = continent.name,
      hasMasters = false,
    }
  end

  local function consider(mapID, continentData)
    mapID = tonumber(mapID)
    if not mapID then return end
    local name = mapName(mapID)
    for index, continent in ipairs(definitions) do
      if name == continent.name then
        if not continent.hasMasters or continentHasMasters(continentData) then
          continent.id = mapID
          continent.hasMasters = continentHasMasters(continentData)
        end
        return
      end
    end
  end

  if type(profile) == "table" and type(profile.continents) == "table" then
    for mapID, continentData in pairs(profile.continents) do
      if isFlightMapCandidate(mapID) then consider(mapID, continentData) end
    end
  end
  for _, mapID in ipairs(FLIGHT_MAP_CANDIDATES) do
    consider(mapID)
  end
  if not definitions[1].hasMasters or not definitions[2].hasMasters then
    for mapID, continentData in pairs(type(profile) == "table"
      and profile.continents or {}) do
      if not isFlightMapCandidate(mapID) then consider(mapID, continentData) end
    end
  end
  return definitions
end

local function profileFlightRows(profile)
  if type(profile) ~= "table" or type(profile.continents) ~= "table" then return {} end
  local game = wow()
  local stateEnum = type(game) == "table" and type(game.Enum) == "table"
    and game.Enum.FlightPathState or {}
  local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
  local reachableState = type(stateEnum) == "table" and stateEnum.Reachable or 1
  local unreachableState = type(stateEnum) == "table" and stateEnum.Unreachable or 2
  local rows, byID = {}, {}
  for continentID, continentData in pairs(profile.continents) do
    for _, snapshot in pairs(type(continentData) == "table"
      and continentData.masters or {}) do
      local nodeIDs = {}
      for nodeID in pairs(type(snapshot) == "table" and snapshot.states or {}) do
        nodeIDs[tostring(nodeID)] = nodeID
      end
      for nodeID in pairs(type(snapshot) == "table" and snapshot.nodes or {}) do
        nodeIDs[tostring(nodeID)] = nodeID
      end
      for key, nodeID in pairs(nodeIDs) do
        local metadata = type(snapshot) == "table" and type(snapshot.nodes) == "table"
          and (snapshot.nodes[key] or snapshot.nodes[nodeID]) or {}
        local saved = type(profile.nodes) == "table"
          and (profile.nodes[key] or profile.nodes[nodeID])
        local status = type(saved) == "table" and saved.status
        local state = type(snapshot.states) == "table"
          and (snapshot.states[key] or snapshot.states[nodeID])
        if status ~= "discovered" and status ~= "notDiscovered" then
          if state == currentState or state == reachableState then
            status = "discovered"
          elseif state == unreachableState then
            status = "notDiscovered"
          else
            status = "unknown"
          end
        end
        local row = byID[tostring(nodeID)]
        if not row then
          row = {
            id = tonumber(nodeID) or nodeID,
            continentID = tonumber(continentID),
            name = type(metadata) == "table" and metadata.name or nil,
            location = type(metadata) == "table" and metadata.name
              or ("Flight path #" .. tostring(nodeID)),
            faction = type(metadata) == "table" and metadata.faction or nil,
            status = status,
            storedStatus = status,
            source = type(saved) == "table" and saved.source or "taxiMap",
            locations = type(metadata) == "table" and metadata.locations or {},
          }
          byID[tostring(nodeID)] = row
          rows[#rows + 1] = row
        elseif row.status ~= "discovered" and status == "discovered" then
          row.status = status
          row.storedStatus = status
        end
      end
    end
  end
  return rows
end

local function activeSavedFlightProfile()
  if type(FlowUpPlannerDB) ~= "table"
    or type(FlowUpPlannerDB.flightPathKnowledge) ~= "table" then
    return nil
  end
  local game = wow()
  local key
  if type(game) == "table" and type(game.UnitGUID) == "function" then
    local ok, guid = pcall(game.UnitGUID, "player")
    if ok and type(guid) == "string" and guid ~= "" then key = guid end
  end
  if not key then return nil end
  local profile = FlowUpPlannerDB.flightPathKnowledge[key]
  return type(profile) == "table" and profile or nil
end

local function profileNodeContinents(profile)
  local result = {}
  if type(profile) ~= "table" or type(profile.continents) ~= "table" then return result end
  local function collect(onlyCandidates)
    for continentID, continentData in pairs(profile.continents) do
      local numericID = tonumber(continentID)
      if numericID and (not onlyCandidates or isFlightMapCandidate(numericID)) then
        for _, snapshot in pairs(type(continentData) == "table"
          and continentData.masters or {}) do
          for nodeID in pairs(type(snapshot) == "table" and snapshot.states or {}) do
            if onlyCandidates or not result[tostring(nodeID)] then
              result[tostring(nodeID)] = numericID
            end
          end
          for nodeID in pairs(type(snapshot) == "table" and snapshot.nodes or {}) do
            if onlyCandidates or not result[tostring(nodeID)] then
              result[tostring(nodeID)] = numericID
            end
          end
        end
      end
    end
  end
  collect(true)
  collect(false)
  return result
end


Flight.Continents = FLIGHT_CONTINENTS
Flight.StatusTextures = FLIGHT_STATUS_TEXTURES
Flight.StatusLabels = STATUS_LABELS
Flight.ContinentHasMasters = continentHasMasters
Flight.ActiveSavedProfile = activeSavedFlightProfile
function Flight.GroupRows(candidateRows, nodeContinents, continentDefinitions)
  local grouped = {}
  local groupedKeys = {}
  local function markerKey(row)
    local point = type(row) == "table" and type(row.locations) == "table"
      and row.locations[1]
    local mapID = tonumber(point and point.mapID)
    local x = tonumber(point and point.x)
    local y = tonumber(point and point.y)
    if mapID and x and y then
      return string.format("%d:%.6f:%.6f", mapID, x, y)
    end
    return "id:" .. tostring(row.id)
  end
  local function preferredRow(candidate, existing)
    local candidateLegacy = tostring(candidate.name or ""):lower():match("^zzold") ~= nil
    local existingLegacy = tostring(existing.name or ""):lower():match("^zzold") ~= nil
    if candidateLegacy ~= existingLegacy then return not candidateLegacy end
    local statusRank = { notDiscovered = 1, unknown = 2, discovered = 3 }
    local candidateRank = statusRank[candidate.status] or 0
    local existingRank = statusRank[existing.status] or 0
    if candidateRank ~= existingRank then return candidateRank > existingRank end
    return tostring(candidate.name or "") < tostring(existing.name or "")
  end
  for _, row in ipairs(candidateRows) do
    if flightRowFactionAllowed(row) then
      local continentID = tonumber(row.continentID)
      local capturedContinentID = nodeContinents[tostring(row.id)]
      if capturedContinentID then continentID = capturedContinentID end
      if continentID then
        local targetID = continentID
        local rowContinentName = mapName(continentID)
        for _, continent in ipairs(continentDefinitions) do
          if rowContinentName == continent.name then
            targetID = continent.id
            break
          end
        end
        grouped[targetID] = grouped[targetID] or {}
        groupedKeys[targetID] = groupedKeys[targetID] or {}
        local key = markerKey(row)
        local existingIndex = groupedKeys[targetID][key]
        if existingIndex then
          local existing = grouped[targetID][existingIndex]
          if preferredRow(row, existing) then
            grouped[targetID][existingIndex] = row
          end
        else
          groupedKeys[targetID][key] = #grouped[targetID] + 1
          grouped[targetID][#grouped[targetID] + 1] = row
        end
      end
    end
  end
  return grouped
end

function Flight.GetDisplayData(profile, rows)
  rows = type(rows) == "table" and rows or {}
  if #rows == 0 then rows = profileFlightRows(profile) end
  local continents = type(profile) == "table" and profile.continents or {}
  local continentDefinitions = flightContinentDefinitions(profile)
  local nodeContinents = profileNodeContinents(profile)
  local byContinent = Flight.GroupRows(rows, nodeContinents, continentDefinitions)
  local visibleRows = false
  for _, continent in ipairs(continentDefinitions) do
    if type(byContinent[continent.id]) == "table"
      and #byContinent[continent.id] > 0 then
      visibleRows = true
      break
    end
  end
  if not visibleRows then
    local fallbackRows = profileFlightRows(profile)
    if #fallbackRows > 0 then
      rows = fallbackRows
      byContinent = Flight.GroupRows(rows, nodeContinents, continentDefinitions)
    end
  end
  return rows, byContinent, continentDefinitions, continents
end

return Flight
