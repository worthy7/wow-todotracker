local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

ToDo.CreateFlightPathKnowledge = function(dependencies)
  local Number = dependencies.Number
  local CharacterKey = dependencies.CharacterKey
  local FlightPathsEnabled = dependencies.FlightPathsEnabled
  local AddUnmapped = dependencies.AddUnmapped
  local GetProfileDB = dependencies.GetProfileDB
  local GetLogDB = dependencies.GetLogDB
  local MAX_FLIGHT_PATH_LOG_ENTRIES = dependencies.MaxLogEntries
  local MAX_FLIGHT_PATH_LOG_LINE_LENGTH = 1400
  local FlightPathKnowledge = type(ToDo.FlightPathKnowledge) == "table"
    and ToDo.FlightPathKnowledge or {}

  local function RealmIsPvP()
    local game = ToDo.Ports.Get("wow")
    if type(game) ~= "table" or type(game.GetRealmPVPType) ~= "function" then return nil end
    local ok, realmType = pcall(game.GetRealmPVPType)
    if not ok then return nil end
    if type(realmType) == "boolean" then return realmType end
    if type(realmType) ~= "string" then return nil end
    realmType = realmType:lower():gsub("[%s_%-]", "")
    if realmType == "pvp" or realmType == "rppvp" then return true end
    if realmType == "normal" or realmType == "pve" or realmType == "rp" then return false end
    return nil
  end

  local function TaxiFactionAllowed(nodeFaction, playerFaction, isPvPRealm)
    local game = ToDo.Ports.Get("wow")
    local factionEnum = type(game) == "table" and type(game.Enum) == "table"
      and game.Enum.FlightPathFaction or nil
    local neutralID = type(factionEnum) == "table" and factionEnum.Neutral or 0
    local allianceID = type(factionEnum) == "table" and factionEnum.Alliance or 2
    local hordeID = type(factionEnum) == "table" and factionEnum.Horde or 1
    if nodeFaction == neutralID or nodeFaction == "Neutral" then return true, false, true end
    local nodeSide
    if nodeFaction == allianceID then
      nodeSide = "A"
    elseif nodeFaction == hordeID then
      nodeSide = "H"
    elseif type(nodeFaction) == "string" then
      local value = nodeFaction:upper()
      if value == "NEUTRAL" or value == "N" then return true, false, true end
      local alliance = value == "A" or value == "ALLIANCE" or value:find("A", 1, true) ~= nil
      local horde = value == "H" or value == "HORDE" or value:find("H", 1, true) ~= nil
      if alliance and horde then return true, false, true end
      if alliance then nodeSide = "A" elseif horde then nodeSide = "H" end
    end
    if not nodeSide then return false, false, false end
    if nodeSide == playerFaction then return true, false, true end
    return isPvPRealm == false, true, true
  end

  local function FlightPathProfile()
    local storedDB = GetProfileDB()
    local profileDB = type(storedDB) == "table" and storedDB or {}
    profileDB.flightPathKnowledge = type(profileDB.flightPathKnowledge) == "table"
      and profileDB.flightPathKnowledge or {}
    local key = CharacterKey()
    local profile = profileDB.flightPathKnowledge[key]
    if type(profile) ~= "table" then
      profile = { nodes = {}, continents = {} }
      profileDB.flightPathKnowledge[key] = profile
    end
    profile.nodes = type(profile.nodes) == "table" and profile.nodes or {}
    profile.continents = type(profile.continents) == "table" and profile.continents or {}
    if (tonumber(profile.dataVersion) or 0) < 2 then
      for nodeID, knowledge in pairs(profile.nodes) do
        if type(knowledge) == "table" and knowledge.source == "nativeMap" then
          profile.nodes[nodeID] = nil
        end
      end
      profile.mapExploration = nil
      profile.dataVersion = 2
    end
    return profile
  end

  local function FlightPathTimestamp()
    return type(time) == "function" and time() or 0
  end

  local function FlightPathLog(event, fields)
    local db = GetLogDB()
    if type(db) ~= "table" then return end
    db.flightPathLog = type(db.flightPathLog) == "table" and db.flightPathLog or {}
    local parts = { date("%Y-%m-%d %H:%M:%S"), tostring(event) }
    local keys = {}
    for key, value in pairs(type(fields) == "table" and fields or {}) do
      if type(value) == "string" or type(value) == "number" or type(value) == "boolean" then
        keys[#keys + 1] = key
      end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
      local value = tostring(fields[key]):gsub("[%c|]", " ")
      if #value > 400 then value = value:sub(1, 397) .. "..." end
      parts[#parts + 1] = tostring(key) .. "=" .. value
    end
    local line = table.concat(parts, " ")
    if #line > MAX_FLIGHT_PATH_LOG_LINE_LENGTH then
      line = line:sub(1, MAX_FLIGHT_PATH_LOG_LINE_LENGTH - 3) .. "..."
    end
    local log = db.flightPathLog
    log[#log + 1] = line
    while #log > MAX_FLIGHT_PATH_LOG_ENTRIES do
      table.remove(log, 1)
    end
  end
  FlightPathKnowledge.GetProfile = FlightPathProfile
  FlightPathKnowledge.Timestamp = FlightPathTimestamp
  FlightPathKnowledge.Log = FlightPathLog

  local function FlightPathLogSample(samples, value, limit)
    if #samples >= (limit or 12) then return end
    samples[#samples + 1] = tostring(value)
  end


  function FlightPathKnowledge.GetRouteData(api)
    api = api or ToDo.Ports.Get("mapwise")
    local catalog = ToDo.MasterDataCatalog
    if type(catalog) == "table" and type(catalog.GetMapWiseData) == "function" then
      local data = catalog.GetMapWiseData(api)
      if type(data) == "table" and type(data.nodes) == "table" then return data end
    end
    local planner = type(api) == "table" and api.RoutePlanner
    if type(planner) ~= "table" or type(planner.Data) ~= "function" then
      return nil, "MapWise RoutePlanner.Data() is unavailable."
    end
    local dataOK, data = pcall(planner.Data, planner)
    if not dataOK then
      return nil, "MapWise RoutePlanner.Data() failed: " .. tostring(data)
    elseif type(data) ~= "table" or type(data.nodes) ~= "table" then
      return nil, "MapWise route data is missing its flight-node list."
    end
    return data
  end

  local function FlightPathStateStatus(state)
    local game = ToDo.Ports.Get("wow")
    local stateEnum = type(game) == "table" and type(game.Enum) == "table"
      and game.Enum.FlightPathState or {}
    local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
    local reachableState = type(stateEnum) == "table" and stateEnum.Reachable or 1
    local unreachableState = type(stateEnum) == "table" and stateEnum.Unreachable or 2
    if state == currentState or state == reachableState then return "discovered" end
    if state == unreachableState then return "notDiscovered" end
  end

  local function CapturedTaxiNodes(profile, mapWiseNodes)
    profile = type(profile) == "table" and profile or {}
    local captured = {}
    local function getNode(nodeID)
      local key = tostring(nodeID)
      local node = captured[key]
      if not node then
        node = {
          nodeID = tonumber(nodeID) or nodeID,
          key = key,
          states = {},
          locations = {},
        }
        captured[key] = node
      end
      return node
    end
    for continentID, continentData in pairs(type(profile.continents) == "table"
      and profile.continents or {}) do
      local mapID = tonumber(continentID)
      for _, snapshot in pairs(type(continentData) == "table"
        and continentData.masters or {}) do
        if type(snapshot) == "table" then
          local ids = {}
          for nodeID in pairs(type(snapshot.states) == "table" and snapshot.states or {}) do
            ids[tostring(nodeID)] = nodeID
          end
          for nodeID in pairs(type(snapshot.nodes) == "table" and snapshot.nodes or {}) do
            ids[tostring(nodeID)] = nodeID
          end
          for key, nodeID in pairs(ids) do
            local node = getNode(nodeID)
            node.continentID = node.continentID or mapID
            local state = type(snapshot.states) == "table"
              and (snapshot.states[key] or snapshot.states[nodeID])
            if state ~= nil then node.states[#node.states + 1] = state end
            local metadata = type(snapshot.nodes) == "table"
              and (snapshot.nodes[key] or snapshot.nodes[nodeID])
            if type(metadata) == "table" then
              node.name = node.name or metadata.name
              node.faction = node.faction or metadata.faction
              node.atlasName = node.atlasName or metadata.atlasName
              for _, location in ipairs(type(metadata.locations) == "table"
                and metadata.locations or {}) do
                local x, y = tonumber(location.x), tonumber(location.y)
                local locationMapID = tonumber(location.mapID)
                if locationMapID and x and y then
                  local locationKey = table.concat({
                    tostring(locationMapID), tostring(x), tostring(y),
                  }, ":")
                  if not node.locationKeys then node.locationKeys = {} end
                  if not node.locationKeys[locationKey] then
                    node.locationKeys[locationKey] = true
                    node.locations[#node.locations + 1] = {
                      mapID = locationMapID,
                      mapName = location.mapName,
                      x = x,
                      y = y,
                    }
                  end
                end
              end
            end
          end
        end
      end
    end

    local nodes, byID = {}, {}
    for key, node in pairs(captured) do
      local record = type(profile.nodes) == "table"
        and (profile.nodes[key] or profile.nodes[node.nodeID])
      local savedStatus = type(record) == "table" and record.source ~= "nativeMap"
        and (record.status == "discovered" or record.status == "notDiscovered")
        and record.status
      local snapshotStatus
      for _, state in ipairs(node.states) do
        local stateStatus = FlightPathStateStatus(state)
        if stateStatus == "discovered" then
          snapshotStatus = stateStatus
          break
        elseif stateStatus == "notDiscovered" then
          snapshotStatus = stateStatus
        end
      end
      if savedStatus == "discovered" or snapshotStatus == "discovered" then
        node.status = "discovered"
      elseif savedStatus == "notDiscovered" or snapshotStatus == "notDiscovered" then
        node.status = "notDiscovered"
      else
        node.status = "unknown"
      end
      if savedStatus then
        node.source = type(record.source) == "string" and record.source or "taxiMap"
        node.at = Number(record.at) and record.at or nil
      else
        node.source = "taxiMap"
      end
      local mapWiseNode = type(mapWiseNodes) == "table"
        and (mapWiseNodes[key] or mapWiseNodes[node.nodeID])
      if type(mapWiseNode) == "table" then
        node.name = node.name or mapWiseNode.n or mapWiseNode.name
        node.zone = mapWiseNode.z or mapWiseNode.zone
        node.faction = node.faction or mapWiseNode.f
      end
      node.location = type(node.name) == "string" and node.name ~= ""
        and node.name or ("Flight path #" .. tostring(node.nodeID))
      table.sort(node.locations, function(first, second)
        if first.mapID ~= second.mapID then return first.mapID < second.mapID end
        if first.x ~= second.x then return first.x < second.x end
        return first.y < second.y
      end)
      nodes[#nodes + 1] = node
      byID[key] = node
    end
    table.sort(nodes, function(first, second)
      local firstName, secondName = first.location:lower(), second.location:lower()
      if firstName == secondName then return tostring(first.nodeID) < tostring(second.nodeID) end
      return firstName < secondName
    end)
    return nodes, byID
  end

  function FlightPathKnowledge.BuildSnapshot(profile, data)
    local mapWiseNodes = type(data) == "table" and data.nodes
    local nodes = CapturedTaxiNodes(profile, mapWiseNodes)
    local taskLevels, taskLevelErrors = {}, {}
    local flightPaths = FlightPathKnowledge
    if type(flightPaths.ReconcileTaskLevels) == "function" then
      taskLevels, taskLevelErrors =
        flightPaths.ReconcileTaskLevels(profile, nodes)
    end
    local rows = {}
    for _, node in ipairs(nodes) do
      local statusLabel = node.status == "discovered" and "Discovered"
        or node.status == "notDiscovered" and "Not discovered" or "Unknown"
      local row = {
        id = node.nodeID,
        continentID = node.continentID,
        name = node.name,
        zone = node.zone,
        location = node.location,
        status = node.status,
        storedStatus = node.status,
        source = node.source,
        at = node.at,
        faction = node.faction,
        locations = node.locations,
        masterData = "Flight path #" .. tostring(node.nodeID) .. " | " .. node.location,
        characterState = statusLabel,
      }
      if node.status == "notDiscovered" then
        local key = tostring(node.nodeID)
        row.taskLevel = taskLevels[key]
        row.taskLevelError = taskLevelErrors[key]
        row.characterState = row.taskLevel ~= nil
          and string.format("%s | Danger level %d", statusLabel, row.taskLevel)
          or statusLabel .. " | Danger level unavailable"
      end
      rows[#rows + 1] = row
    end
    return rows
  end

  function FlightPathKnowledge.RefreshCapturedTaxiFactions(profile)
    if type(profile) ~= "table" or type(profile.continents) ~= "table" then return end
    local game = ToDo.Ports.Get("wow")
    local taxiMap = type(game) == "table" and game.C_TaxiMap
    if type(taxiMap) ~= "table" or type(taxiMap.GetTaxiNodesForMap) ~= "function" then
      return
    end

    local captured = {}
    local mapIDs = {}
    for continentID, continentData in pairs(profile.continents) do
      local mapID = tonumber(continentID)
      if mapID then mapIDs[mapID] = true end
      for _, snapshot in pairs(type(continentData) == "table"
        and continentData.masters or {}) do
        if type(snapshot) == "table" then
          for nodeID in pairs(type(snapshot.states) == "table" and snapshot.states or {}) do
            captured[tostring(nodeID)] = true
          end
          for nodeID in pairs(type(snapshot.nodes) == "table" and snapshot.nodes or {}) do
            captured[tostring(nodeID)] = true
          end
        end
      end
    end

    local factions = {}
    for mapID in pairs(mapIDs) do
      local ok, rows = pcall(taxiMap.GetTaxiNodesForMap, mapID)
      if ok and type(rows) == "table" then
        for _, row in ipairs(rows) do
          if type(row) == "table" and row.nodeID ~= nil
            and captured[tostring(row.nodeID)] and row.faction ~= nil then
            factions[tostring(row.nodeID)] = row.faction
          end
        end
      end
    end

    for _, continentData in pairs(profile.continents) do
      for _, snapshot in pairs(type(continentData) == "table"
        and continentData.masters or {}) do
        if type(snapshot) == "table" then
          snapshot.nodes = type(snapshot.nodes) == "table" and snapshot.nodes or {}
          for nodeKey in pairs(type(snapshot.states) == "table" and snapshot.states or {}) do
            local faction = factions[tostring(nodeKey)]
            if faction ~= nil then
              local metadata = type(snapshot.nodes[nodeKey]) == "table"
                and snapshot.nodes[nodeKey] or { locations = {} }
              metadata.faction = faction
              snapshot.nodes[nodeKey] = metadata
            end
          end
        end
      end
    end
  end

  function FlightPathKnowledge.GetSnapshot()
    local profile = FlightPathProfile()
    FlightPathKnowledge.RefreshCapturedTaxiFactions(profile)
    local rows, snapshotError = FlightPathKnowledge.BuildSnapshot(profile)
    if not rows then return nil, snapshotError end
    return rows
  end

  local function SetFlightPathStatus(profile, nodeID, status, source)
    if nodeID == nil or (status ~= "discovered" and status ~= "notDiscovered") then return false end
    local key = tostring(nodeID)
    local old = profile.nodes[key]
    local oldStatus = type(old) == "table" and old.status or "unknown"
    local oldSource = type(old) == "table" and old.source or nil
    if oldStatus == "discovered" and status == "notDiscovered" and oldSource == "taxiMap" then
      return false
    end
    if oldStatus == status then
      if source ~= "taxiMap" or oldSource == "taxiMap" then return false end
      profile.nodes[key] = { status = status, source = source, at = FlightPathTimestamp() }
      return true
    end
    profile.nodes[key] = { status = status, source = source, at = FlightPathTimestamp() }
    return true
  end

  local function TaxiMapIDs()
    local game = ToDo.Ports.Get("wow")
    local maps, seenMaps = {}, {}
    local function add(mapID)
      if Number(mapID) and not seenMaps[mapID] then
        seenMaps[mapID] = true
        maps[#maps + 1] = mapID
      end
    end
    if type(game.GetTaxiMapID) == "function" then
      local ok, mapID = pcall(game.GetTaxiMapID)
      if ok then add(mapID) end
    end
    add(1414)
    add(1415)
    if type(game.C_Map) == "table" and type(game.C_Map.GetBestMapForUnit) == "function" then
      local ok, mapID = pcall(game.C_Map.GetBestMapForUnit, "player")
      if ok then add(mapID) end
    end
    return maps
  end

  function FlightPathKnowledge.EnsureSharedMapVectors(game)
    local callerEnvironment = type(getfenv) == "function" and getfenv(1) or nil
    local function readVectorMixin()
      local mixin = type(game) == "table" and game.Vector2DMixin
      if type(mixin) ~= "table" then mixin = Vector2DMixin end
      return mixin
    end
    local mixin = readVectorMixin()
    local mixinBefore = type(mixin) == "table"
    local mixinCallerEnvBefore = type(callerEnvironment) == "table"
      and type(rawget(callerEnvironment, "Vector2DMixin")) == "table"
    local addons = type(game) == "table" and type(game.C_AddOns) == "table"
      and game.C_AddOns or C_AddOns
    local isAddOnLoaded = type(addons) == "table" and addons.IsAddOnLoaded
    if type(isAddOnLoaded) ~= "function" then
      isAddOnLoaded = type(game) == "table" and game.IsAddOnLoaded or IsAddOnLoaded
    end
    local function readLoadedState()
      if type(isAddOnLoaded) ~= "function" then return "unavailable" end
      local ok, loaded = pcall(isAddOnLoaded, "Blizzard_SharedXML")
      return ok and tostring(loaded) or ("error:" .. tostring(loaded))
    end
    local loadedBefore = readLoadedState()
    local loadAddOn = type(addons) == "table" and addons.LoadAddOn
    if type(loadAddOn) ~= "function" then
      loadAddOn = type(game) == "table" and game.LoadAddOn or LoadAddOn
    end
    local loadAttempted = not mixinBefore and type(loadAddOn) == "function"
    local loadCallOK, loadResult, loadReason
    if mixinBefore then
      loadCallOK, loadResult, loadReason = "not-needed", "already-available", "mixin-present"
    elseif loadAttempted then
      loadCallOK, loadResult, loadReason = pcall(loadAddOn, "Blizzard_SharedXML")
    else
      loadCallOK, loadResult, loadReason = false, "LoadAddOn API unavailable", "no-loader"
    end
    mixin = readVectorMixin()
    local mixinAvailable = type(mixin) == "table"
    local mixinCopiedToCallerEnv = false
    if mixinAvailable and type(callerEnvironment) == "table"
      and type(rawget(callerEnvironment, "Vector2DMixin")) ~= "table" then
      rawset(callerEnvironment, "Vector2DMixin", mixin)
      mixinCopiedToCallerEnv = true
    end
    local mixinCallerEnvAfter = type(callerEnvironment) == "table"
      and type(rawget(callerEnvironment, "Vector2DMixin")) == "table"
    local dependencyError
    if not mixinAvailable then
      dependencyError = "Vector2DMixin is still unavailable after LoadAddOn"
    elseif type(callerEnvironment) ~= "table" or not mixinCallerEnvAfter then
      dependencyError = "Vector2DMixin is unavailable in the caller environment"
    end
    return mixinAvailable
  end

  FlightPathKnowledge.CurrentTaxiMapSlot = function()
    local game = ToDo.Ports.Get("wow")
    if type(game) ~= "table" then return nil, nil end

    local mapID
    if type(game.GetTaxiMapID) == "function" then
      local ok, value = pcall(game.GetTaxiMapID)
      if ok and Number(value) then mapID = value end
    end
    if not mapID or type(game.NumTaxiNodes) ~= "function"
      or type(game.TaxiNodeGetType) ~= "function" then
      return mapID, nil
    end

    local countOK, count = pcall(game.NumTaxiNodes)
    if not countOK or not Number(count) then return mapID, nil end
    for slot = 1, count do
      local typeOK, nodeType = pcall(game.TaxiNodeGetType, slot)
      if typeOK and nodeType == "CURRENT" then return mapID, slot end
    end
    return mapID, nil
  end

  local function FindMapWiseLocationForCapturedNode(nodeID, capturedNode)
    local api = ToDo.Ports.Get("mapwise")
    local routeData = FlightPathKnowledge.GetRouteData(api)
    if type(routeData) ~= "table" then return nil, "MapWise route nodes are unavailable." end
    local routeNode = routeData.nodes[nodeID] or routeData.nodes[tonumber(nodeID)]
    local name = type(capturedNode) == "table" and capturedNode.name
    if type(routeNode) == "table" and type(routeNode.n) == "string" then
      name = routeNode.n
    end
    if type(name) ~= "string" or name == "" then
      return nil, "MapWise has no name for captured taxi node " .. tostring(nodeID) .. "."
    end
    local catalog = type(api.Data) == "table" and api.Data.records
    if type(catalog) ~= "table" then
      return nil, "MapWise's mapped-place catalog is unavailable."
    end

    local wantedFull = name:lower():gsub("[^%w]", "")
    local baseName = name:match("^(.-),") or name
    local wantedName = baseName:lower():gsub("[^%w]", "")
    for _, record in ipairs(catalog) do
      if type(record) == "table" and type(record.services) == "table" then
        local flightMaster = false
        for _, service in ipairs(record.services) do
          if service == "flightmaster" then flightMaster = true; break end
        end
        if flightMaster then
          local recordName = tostring(record.en or record.name or ""):lower()
            :gsub("[^%w]", "")
          local matches = recordName == wantedName or recordName == wantedFull
          if not matches and type(record.exactText) == "string" then
            for alias in record.exactText:gmatch("[^|]+") do
              alias = alias:lower():gsub("[^%w]", "")
              if alias == wantedName or alias == wantedFull then
                matches = true
                break
              end
            end
          end
          if matches and type(record.positions) == "table" then
            for _, point in ipairs(record.positions) do
              local mapID = type(point) == "table" and tonumber(point.zone)
              local x = type(point) == "table" and tonumber(point.x)
              local y = type(point) == "table" and tonumber(point.y)
              if Number(mapID) and Number(x) and Number(y)
                and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
                return { mapID = mapID, x = x, y = y, source = "MapWise" }
              end
            end
          end
        end
      end
    end
    return nil, "MapWise has no mapped flight-master position for " .. name .. "."
  end

  function FlightPathKnowledge.FindMapLocation(nodeID, profileOverride)
    if nodeID == nil then return nil, "A taxi node ID is required." end

    local profile = type(profileOverride) == "table" and profileOverride or FlightPathProfile()
    local routeData = FlightPathKnowledge.GetRouteData()
    local _, capturedNodes = CapturedTaxiNodes(profile,
      type(routeData) == "table" and routeData.nodes)
    local captured = capturedNodes[tostring(nodeID)]
    if type(captured) ~= "table" then
      return nil, "Taxi node was not captured from a flight master."
    end
    for _, location in ipairs(type(captured) == "table"
      and type(captured.locations) == "table" and captured.locations or {}) do
      local x, y = tonumber(location.x), tonumber(location.y)
      if Number(location.mapID) and Number(x) and Number(y)
        and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
        return {
          mapID = location.mapID,
          x = x,
          y = y,
          source = "Flight master",
        }
      end
    end

    local mapped, mappedError =
      FindMapWiseLocationForCapturedNode(nodeID, captured)
    if mapped then return mapped end
    return nil, "No captured flight-master location is available. MapWise fallback failed: "
      .. tostring(mappedError)
  end

  local function CaptureTaxiMapSnapshot(profile)
    profile.nodes = type(profile.nodes) == "table" and profile.nodes or {}
    profile.continents = type(profile.continents) == "table" and profile.continents or {}
    local game = ToDo.Ports.Get("wow")
    local taxiMap = type(game) == "table" and game.C_TaxiMap
    if type(taxiMap) ~= "table" or type(taxiMap.GetAllTaxiNodes) ~= "function" then
      FlightPathLog("taxi-map-api-missing", { api = "C_TaxiMap.GetAllTaxiNodes" })
      return false, 0, 0, false, {}, {}
    end
    local stateEnum = type(game.Enum) == "table" and game.Enum.FlightPathState or nil
    local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
    local changed, masterStatusChanged = false, false
    local seenOrigins = {}
    local mapScans, snapshots, originSamples, addedNodeIDs = 0, 0, {}, {}
    local knownNodeIDs = {}
    for nodeID in pairs(profile.nodes) do
      knownNodeIDs[tostring(nodeID)] = true
    end
    for _, continentData in pairs(profile.continents) do
      for _, snapshot in pairs(type(continentData) == "table"
          and continentData.masters or {}) do
        for nodeID in pairs(type(snapshot) == "table" and snapshot.nodes or {}) do
          knownNodeIDs[tostring(nodeID)] = true
        end
      end
    end
    local currentTaxiMapID, currentTaxiSlot = FlightPathKnowledge.CurrentTaxiMapSlot()
    -- The client builds row positions from Vector2DMixin in this file's
    -- environment; without it every map with rows fails.
    if type(getfenv) ~= "function"
      or type(rawget(getfenv(1), "Vector2DMixin")) ~= "table" then
      FlightPathKnowledge.EnsureSharedMapVectors(game)
    end

    for _, mapID in ipairs(TaxiMapIDs()) do
      local ok, rows = pcall(taxiMap.GetAllTaxiNodes, mapID)
      if not ok then
        FlightPathLog("taxi-map-scan", { map = mapID, error = rows })
      elseif type(rows) == "table" then
        mapScans = mapScans + 1
        local originID
        local originDetection
        local stateCounts, samples = {}, {}
        local nodeRows = 0
        for _, node in ipairs(rows) do
          if type(node) == "table" and node.nodeID and not node.isMapLayerTransition then
            nodeRows = nodeRows + 1
            if Number(node.state) then
              local stateKey = tostring(node.state)
              stateCounts[stateKey] = (stateCounts[stateKey] or 0) + 1
            end
            local currentByState = node.state == currentState
            local currentBySlot = mapID == currentTaxiMapID and currentTaxiSlot ~= nil
              and tonumber(node.slotIndex) == currentTaxiSlot
            if currentByState or currentBySlot then
              originID = originID or node.nodeID
              originDetection = currentByState and "state" or "legacySlot"
            end
          end
        end
        local stateParts = {}
        for state, count in pairs(stateCounts) do
          stateParts[#stateParts + 1] = state .. ":" .. count
        end
        table.sort(stateParts)
        if originID and not seenOrigins[originID] then
          seenOrigins[originID] = true
          snapshots = snapshots + 1
          masterStatusChanged = SetFlightPathStatus(
            profile, originID, "discovered", "taxiMap") or masterStatusChanged
          FlightPathLogSample(originSamples, tostring(originID))
          local continentKey = tostring(mapID)
          local continentData = profile.continents[continentKey]
          if type(continentData) ~= "table" then
            continentData = { masters = {} }
            profile.continents[continentKey] = continentData
          end
          continentData.masters = type(continentData.masters) == "table" and continentData.masters or {}
          local masterKey = tostring(originID)
          local snapshot = { states = {}, nodes = {}, updatedAt = FlightPathTimestamp() }
          for _, node in ipairs(rows) do
            if type(node) == "table" and node.nodeID and not node.isMapLayerTransition then
              local nodeKey = tostring(node.nodeID)
              if not knownNodeIDs[nodeKey] then
                addedNodeIDs[#addedNodeIDs + 1] = node.nodeID
                knownNodeIDs[nodeKey] = true
              end
              snapshot.states[nodeKey] = Number(node.state) and node.state or "unknown"
              local metadata = {
                name = type(node.name) == "string" and node.name or nil,
                faction = node.faction,
                atlasName = type(node.atlasName) == "string" and node.atlasName or nil,
                locations = {},
              }
              local position = node.position
              local positionOK, x, y = pcall(function()
                if type(position) ~= "table" then return nil, nil end
                local positionX, positionY = tonumber(position.x), tonumber(position.y)
                if (not positionX or not positionY) and type(position.GetXY) == "function" then
                  positionX, positionY = position:GetXY()
                  positionX, positionY = tonumber(positionX), tonumber(positionY)
                end
                return positionX, positionY
              end)
              if positionOK and Number(x) and Number(y)
                and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
                metadata.locations[1] = {
                  mapID = mapID,
                  x = x,
                  y = y,
                }
              end
              snapshot.nodes[nodeKey] = metadata
              FlightPathLogSample(samples, tostring(node.nodeID) .. ":" ..
                tostring(node.name or "?") ..
                ":state=" .. tostring(node.state) ..
                ":f=" .. tostring(node.faction or "?"))
            end
          end
          continentData.masters[masterKey] = snapshot
          changed = true
        end
        FlightPathLog("taxi-map-scan", {
          map = mapID, rows = nodeRows, origin = originID or "none",
          originDetection = originDetection or "none",
          states = table.concat(stateParts, ","),
          sample = table.concat(samples, ","),
        })
      else
        FlightPathLog("taxi-map-scan", { map = mapID, resultType = type(rows) })
      end
    end
    FlightPathLog("taxi-map-snapshot", {
      maps = mapScans, origins = snapshots, originIDs = table.concat(originSamples, ","),
      newNodeCount = #addedNodeIDs,
    })
    return changed, mapScans, snapshots, masterStatusChanged, originSamples, addedNodeIDs
  end

  FlightPathKnowledge.CaptureTaxiMapSnapshot = CaptureTaxiMapSnapshot

  local function ApplyTaxiMapSnapshots(profile)
    local game = ToDo.Ports.Get("wow")
    local stateEnum = type(game) == "table" and type(game.Enum) == "table"
      and game.Enum.FlightPathState or nil
    local currentState = type(stateEnum) == "table" and stateEnum.Current or 0
    local reachableState = type(stateEnum) == "table" and stateEnum.Reachable or 1
    local unreachableState = type(stateEnum) == "table" and stateEnum.Unreachable or 2
    local changed, snapshots, reachable, unreachable = false, 0, 0, 0

    for _, continentData in pairs(profile.continents) do
      for masterKey, snapshot in pairs(type(continentData) == "table" and continentData.masters or {}) do
        snapshots = snapshots + 1
        for nodeKey, state in pairs(type(snapshot) == "table" and snapshot.states or {}) do
          local nodeID = tonumber(nodeKey) or nodeKey
          if state == currentState or state == reachableState then
            reachable = reachable + 1
            changed = SetFlightPathStatus(profile, nodeID, "discovered", "taxiMap") or changed
          elseif state == unreachableState then
            unreachable = unreachable + 1
            changed = SetFlightPathStatus(profile, nodeID, "notDiscovered", "taxiMap") or changed
          end
        end
      end
    end
    FlightPathLog("taxi-snapshot-apply", {
      snapshots = snapshots, reachable = reachable, unreachable = unreachable,
      changed = changed, stateValues = currentState .. "," .. reachableState .. "," .. unreachableState,
    })
    return changed, snapshots, reachable, unreachable
  end

  local function FlightPathScanCount(profile)
    local count = 0
    for _, continentData in pairs(profile.continents) do
      for _ in pairs(type(continentData) == "table" and continentData.masters or {}) do
        count = count + 1
      end
    end
    return count
  end

  local function NativeTaxiTaskPoint(nodeID, node)
    local locations = type(node) == "table" and node.locations
    if type(locations) ~= "table" or #locations == 0 then
      return nil, "No captured map location is available."
    end

    local game = ToDo.Ports.Get("wow")
    local mapAPI = type(game) == "table" and game.C_Map
    if type(mapAPI) ~= "table" or type(mapAPI.GetMapInfoAtPosition) ~= "function" then
      return nil, "WoW could not validate the taxi-node map coordinates."
    end
    local geometry = ToDo.WorldContext
    if type(geometry) ~= "table" or type(geometry.World) ~= "function" then
      return nil, "The native map-to-route coordinate converter is unavailable."
    end

    local mapTypes = type(game.Enum) == "table" and game.Enum.UIMapType or {}
    local candidates = {}
    for _, location in ipairs(locations) do
      local x, y = tonumber(location.x), tonumber(location.y)
      if Number(location.mapID) and Number(x) and Number(y)
        and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
        local mapInfo
        if type(mapAPI.GetMapInfo) == "function" then
          local ok, result = pcall(mapAPI.GetMapInfo, location.mapID)
          if ok and type(result) == "table" then mapInfo = result end
        end
        local rank = 10
        if mapInfo and mapInfo.mapType == (mapTypes.Continent or 2) then
          rank = 1
        elseif mapInfo and mapInfo.mapType == (mapTypes.World or 1) then
          rank = 2
        end
        if mapInfo then
          candidates[#candidates + 1] = {
            location = location,
            rank = rank,
          }
        end
      end
    end
    table.sort(candidates, function(left, right)
      if left.rank ~= right.rank then return left.rank < right.rank end
      return tonumber(left.location.mapID) < tonumber(right.location.mapID)
    end)

    for _, candidate in ipairs(candidates) do
      local location = candidate.location
      local ok, areaInfo = pcall(mapAPI.GetMapInfoAtPosition,
        location.mapID, location.x, location.y)
      if ok and type(areaInfo) == "table" then
        local point, pointError = geometry.World(
          location.mapID, location.x, location.y, node.name)
        if type(point) == "table" and point.source == "WoW"
          and Number(point.c) and Number(point.x) and Number(point.y) then
          point.zone = type(areaInfo.name) == "string" and areaInfo.name
            or location.mapName or point.zone
          point.n = node.name
          point.nodeID = tonumber(nodeID) or nodeID
          return point
        elseif pointError then
          return nil, pointError
        end
      end
    end
    return nil, "WoW could not resolve a captured taxi-node position on a world map."
  end

  FlightPathKnowledge.ReconcileTaskLevels = function(profile, nodes)
    if type(nodes) ~= "table" then
      local routeData = FlightPathKnowledge.GetRouteData()
      nodes = CapturedTaxiNodes(type(profile) == "table" and profile
        or FlightPathProfile(), type(routeData) == "table" and routeData.nodes)
    end
    local taskLevels, taskLevelErrors = {}, {}
    local locations, nodeKeys = {}, {}
    for _, node in ipairs(nodes or {}) do
      if type(node) == "table" and node.status == "notDiscovered" then
        local key = tostring(node.nodeID)
        local locationOK, location, locationError = pcall(
          FlightPathKnowledge.FindMapLocation, node.nodeID, profile)
        if not locationOK then
          taskLevelErrors[key] =
            "Could not resolve a captured flight-master location: " .. tostring(location)
        elseif type(location) ~= "table" then
          taskLevelErrors[key] = tostring(locationError
            or "No captured location is available for the flight master.")
        else
          local mapID = tonumber(location.mapID)
          local x, y = tonumber(location.x), tonumber(location.y)
          if not Number(mapID) or mapID <= 0 or not Number(x) or x < 0 or x > 1
            or not Number(y) or y < 0 or y > 1 then
            taskLevelErrors[key] =
              "MapWise returned invalid coordinates for the flight master."
          else
            locations[#locations + 1] = {
              mapID = mapID,
              x = x * 100,
              y = y * 100,
            }
            nodeKeys[#nodeKeys + 1] = key
          end
        end
      end
    end
    if #locations == 0 then return taskLevels, taskLevelErrors end

    local game = ToDo.Ports.Get("wow")
    local faction
    if type(game) == "table" and type(game.UnitFactionGroup) == "function" then
      local factionOK, currentFaction = pcall(game.UnitFactionGroup, "player")
      if factionOK then faction = currentFaction end
    end
    if faction ~= "Alliance" and faction ~= "Horde" then
      for _, key in ipairs(nodeKeys) do
        taskLevelErrors[key] =
          "The player's faction is unavailable for flight-master danger-level lookup."
      end
      return taskLevels, taskLevelErrors
    end

    local sources = ToDo.QuestieSources
    if type(sources) ~= "table"
      or type(sources.NearestEnemyNPCLevels) ~= "function" then
      for _, key in ipairs(nodeKeys) do
        taskLevelErrors[key] =
          "Questie nearby enemy NPC-level lookup is unavailable."
      end
      return taskLevels, taskLevelErrors
    end

    local lookupOK, levels, reasons =
      pcall(sources.NearestEnemyNPCLevels, locations, faction)
    if not lookupOK or type(levels) ~= "table" then
      local reason = lookupOK and reasons
        or "Questie nearby enemy NPC-level lookup failed: " .. tostring(levels)
      for _, key in ipairs(nodeKeys) do
        taskLevelErrors[key] = tostring(reason
          or "Questie could not resolve nearby enemy NPC levels.")
      end
      return taskLevels, taskLevelErrors
    end

    for index, key in ipairs(nodeKeys) do
      local level = tonumber(levels[index])
      if Number(level) and level >= 0 and level <= 60 then
        taskLevels[key] = level
      else
        taskLevelErrors[key] = type(reasons) == "table" and reasons[index]
          or "Questie could not resolve a nearby enemy NPC level for this flight master."
      end
    end
    return taskLevels, taskLevelErrors
  end

  local function CollectFlightPathStops(_, includeDisabled, includeAllStatuses, profileOverride)
    if not includeDisabled and not FlightPathsEnabled() then
      FlightPathLog("flightpath-build-skipped", { reason = "source disabled" })
      return {}, 0, nil, {}
    end

    local profile = type(profileOverride) == "table" and profileOverride or FlightPathProfile()
    local _, appliedSnapshots, taxiReachable, taxiUnreachable = ApplyTaxiMapSnapshots(profile)
    local routeData = FlightPathKnowledge.GetRouteData()
    local taxiNodes = CapturedTaxiNodes(profile,
      type(routeData) == "table" and routeData.nodes)
    local taskLevels, taskLevelErrors =
      FlightPathKnowledge.ReconcileTaskLevels(profile, taxiNodes)
    local game = ToDo.Ports.Get("wow")
    local playerFactionName = type(game) == "table" and type(game.UnitFactionGroup) == "function"
      and game.UnitFactionGroup("player")
    local playerFaction = playerFactionName == "Horde" and "H" or playerFactionName == "Alliance" and "A" or nil
    if not playerFaction then
      FlightPathLog("flightpath-build-failed", { reason = "player faction unavailable" })
      return {}, 0, "Could not determine the player's faction for flight-path filtering.", {}, false
    end
    local isPvPRealm = RealmIsPvP()
    local includeUndiscovered = includeAllStatuses
      or ToDo.GoalFilters.IsEnabled("flightPathsUndiscovered")
    local stops, missing, unmapped, warnings = {}, 0, {}, {}
    local candidateCount, eligibleCount = 0, 0
    local unknownCount, discoveredCount, notDiscoveredCount = 0, 0, 0
    local factionExcluded, missingFaction, unknownRealmWithOpposingNodes = 0, false, false
    local unknownSamples, taskSamples = {}, {}
    for _, node in ipairs(taxiNodes) do
      local nodeID = type(node) == "table" and tonumber(node.nodeID)
      if nodeID and type(node) == "table" then
        candidateCount = candidateCount + 1
        local allowed, opposingFaction, factionKnown =
          TaxiFactionAllowed(node.faction, playerFaction, isPvPRealm)
        if not factionKnown then missingFaction = true end
        if opposingFaction and isPvPRealm == nil then unknownRealmWithOpposingNodes = true end
        if allowed then
          eligibleCount = eligibleCount + 1
          if node.status == "notDiscovered" then
            notDiscoveredCount = notDiscoveredCount + 1
            if includeUndiscovered then
              local point, pointError = NativeTaxiTaskPoint(nodeID, node)
              if point then
                local key = tostring(nodeID)
                local taskLevel = taskLevels[key]
                if taskLevel ~= nil then
                  stops[#stops + 1] = {
                    kind = "flightPath",
                    sourceKind = "flightPath",
                    flightPathID = nodeID,
                    flightPathStatus = "undiscovered",
                    questTitle = node.name or "Flight path",
                    objectiveText = "Discover flight path",
                    details = {
                      "A captured flight-master snapshot reports this node as unreachable.",
                      string.format("Nearest hostile NPC maximum level: %d.", taskLevel),
                    },
                    points = { point },
                    taskLevel = taskLevel,
                  }
                  FlightPathLogSample(taskSamples, tostring(nodeID) .. ":" .. tostring(node.name or "?") ..
                    ":" .. tostring(node.source))
                else
                  missing = missing + 1
                  AddUnmapped(unmapped, "Flight paths",
                    node.name or ("Flight path #" .. tostring(nodeID)),
                    taskLevelErrors[key]
                      or "The flight master's danger level could not be resolved.", {
                      kind = "flightPath",
                      flightPathID = nodeID,
                      flightPathStatus = "undiscovered",
                      questTitle = node.name or "Flight path",
                      objectiveText = "Discover flight path",
                    })
                end
              else
                missing = missing + 1
                AddUnmapped(unmapped, "Flight paths", node.name or ("Flight path #" .. tostring(nodeID)),
                  pointError or "WoW did not provide a verified map location for this taxi node.")
              end
            end
          elseif node.status == "discovered" then
            discoveredCount = discoveredCount + 1
          else
            unknownCount = unknownCount + 1
            FlightPathLogSample(unknownSamples, tostring(nodeID) .. ":" .. tostring(node.name or "?") ..
              ":f=" .. tostring(node.faction or "?") .. ":src=" .. tostring(node.source or "none"))
          end
        else
          factionExcluded = factionExcluded + 1
        end
      end
    end

    if unknownCount > 0 then
      if FlightPathScanCount(profile) == 0 then
        warnings[#warnings + 1] =
          "No flight-master snapshot has been captured; visit a flight master to populate this list."
      else
        warnings[#warnings + 1] = string.format(
          "%d captured flight paths have unknown status and are not routed.",
          unknownCount)
      end
    end
    if missingFaction then warnings[#warnings + 1] = "Some taxi nodes had no usable faction data and were skipped." end
    if unknownRealmWithOpposingNodes then
      warnings[#warnings + 1] = "Could not determine whether this realm is PvP; opposing-faction flight paths were omitted."
    end
    local statusDetails = {
      discovered = discoveredCount,
      undiscovered = notDiscoveredCount,
      unchecked = unknownCount,
      eligible = eligibleCount,
      factionExcluded = factionExcluded,
      realmUnknown = isPvPRealm == nil,
    }
    FlightPathLog("flightpath-build", {
      capturedNodes = candidateCount, eligible = eligibleCount, factionExcluded = factionExcluded,
      appliedSnapshots = appliedSnapshots,
      taxiReachable = taxiReachable, taxiUnreachable = taxiUnreachable,
      pvpRealm = isPvPRealm == nil and "unknown" or isPvPRealm,
      faction = playerFaction, unknown = unknownCount, discovered = discoveredCount,
      notDiscovered = notDiscoveredCount, tasks = #stops, missingCoordinates = missing,
      unknownSample = table.concat(unknownSamples, ";"),
      taskSample = table.concat(taskSamples, ";"),
      warning = #warnings > 0 and table.concat(warnings, " ") or "none",
    })
    return stops, missing, #warnings > 0 and table.concat(warnings, " ") or nil,
      unmapped, true, statusDetails
  end

  FlightPathKnowledge.CollectStopsForProfile = function(api, profile)
    return CollectFlightPathStops(api, true, true, profile)
  end

  local function CaptureFlightPathDialog(profileOverride, trigger, eventInfo)
    if not GetLogDB() and type(profileOverride) ~= "table" then
      return false, false, 0, 0, {}, {}
    end
    local profile = type(profileOverride) == "table" and profileOverride or FlightPathProfile()
    local function saveCurrentTaxiNode(node)
      local nodeID = type(node) == "table" and node.nodeID
      if nodeID == nil then return false end
      local game = ToDo.Ports.Get("wow")
      local mapID = tonumber(node.mapID)
      if not mapID then mapID = select(1, FlightPathKnowledge.CurrentTaxiMapSlot()) end
      if not mapID and type(game) == "table" and type(game.GetTaxiMapID) == "function" then
        local ok, value = pcall(game.GetTaxiMapID)
        if ok then mapID = tonumber(value) end
      end
      if not mapID then mapID = 0 end

      local continentKey, masterKey, nodeKey =
        tostring(mapID), tostring(nodeID), tostring(nodeID)
      local continentData = profile.continents[continentKey]
      if type(continentData) ~= "table" then
        continentData = { masters = {} }
        profile.continents[continentKey] = continentData
      end
      continentData.masters = type(continentData.masters) == "table"
        and continentData.masters or {}
      local snapshot = continentData.masters[masterKey]
      if type(snapshot) ~= "table" then
        snapshot = { states = {}, nodes = {} }
        continentData.masters[masterKey] = snapshot
      end
      snapshot.states = type(snapshot.states) == "table" and snapshot.states or {}
      snapshot.nodes = type(snapshot.nodes) == "table" and snapshot.nodes or {}
      snapshot.states[nodeKey] = type(game) == "table" and type(game.Enum) == "table"
        and type(game.Enum.FlightPathState) == "table"
        and game.Enum.FlightPathState.Current or 0
      local metadata = snapshot.nodes[nodeKey]
      metadata = type(metadata) == "table" and metadata or { locations = {} }
      metadata.name = type(node.name) == "string" and node.name or metadata.name
      metadata.faction = node.faction ~= nil and node.faction or metadata.faction
      metadata.locations = type(metadata.locations) == "table" and metadata.locations or {}
      snapshot.nodes[nodeKey] = metadata
      snapshot.updatedAt = FlightPathTimestamp()
      return true
    end
    local _, maps, snapshots, masterStatusChanged, currentNodeIDs, addedNodeIDs =
      CaptureTaxiMapSnapshot(profile)
    local appliedStatusChanged = ApplyTaxiMapSnapshots(profile)
    currentNodeIDs = type(currentNodeIDs) == "table" and currentNodeIDs or {}
    addedNodeIDs = type(addedNodeIDs) == "table" and addedNodeIDs or {}
    local seenCurrentNodeIDs = {}
    for _, nodeID in ipairs(currentNodeIDs) do
      seenCurrentNodeIDs[tostring(nodeID)] = true
    end
    for _, node in ipairs(type(eventInfo) == "table" and eventInfo.currentNodes or {}) do
      if type(node) == "table" and node.nodeID ~= nil then
        local nodeID = tostring(node.nodeID)
        saveCurrentTaxiNode(node)
        masterStatusChanged = SetFlightPathStatus(
          profile, node.nodeID, "discovered", "taxiMap") or masterStatusChanged
        if not seenCurrentNodeIDs[nodeID] then
          currentNodeIDs[#currentNodeIDs + 1] = nodeID
          seenCurrentNodeIDs[nodeID] = true
        end
      end
    end
    local changed = masterStatusChanged or appliedStatusChanged
    local game = ToDo.Ports.Get("wow")
    local taxiMap = type(game) == "table" and game.C_TaxiMap
    local taxiMapAPI = type(taxiMap) == "table"
      and type(taxiMap.GetAllTaxiNodes) == "function"
    FlightPathLog("taxi-capture", {
      nativeTaxiAPI = taxiMapAPI,
      maps = maps, snapshots = snapshots, statusChanged = changed,
      masterStatusChanged = masterStatusChanged,
      currentNodeIDs = table.concat(currentNodeIDs or {}, ","),
      newNodeCount = #addedNodeIDs,
    })
    -- Task Explorer displays a snapshot and does not subscribe to route events.
    local explorer = ToDo.TaskExplorer
    if (changed or #addedNodeIDs > 0) and type(explorer) == "table"
      and type(explorer.Refresh) == "function" then
      explorer.Refresh()
    end
    return changed, taxiMapAPI, snapshots, 0, currentNodeIDs, addedNodeIDs
  end

  FlightPathKnowledge.CaptureForProfile = function(profile, trigger, eventInfo)
    return CaptureFlightPathDialog(profile, trigger, eventInfo)
  end
  return FlightPathKnowledge
end
