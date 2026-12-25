local _, ToDo = ...

local Inputs = {}
ToDo.RouteInputs = Inputs

local function stopCount(data)
  return string.format("%d stops", #data.stops)
end

local function finiteNumber(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function questieDungeonZone(point)
  if type(point) ~= "table" or point.questieDungeonEntrance ~= true then return end
  local dungeonID = tonumber(point.questieDungeonID)
  local dungeonName = point.questieDungeonName
  if not finiteNumber(dungeonID) or dungeonID <= 0
    or type(dungeonName) ~= "string" or dungeonName == "" then
    return
  end
  local dungeonKey = point.dungeonKey
  if type(dungeonKey) ~= "string" or dungeonKey == "" then
    dungeonKey = "questie:" .. tostring(dungeonID)
  end
  return "dungeon:" .. dungeonKey, dungeonName
end

local function mapZoneID(rawZone, taskZoneName)
  local numericZone = tonumber(rawZone)
  if finiteNumber(numericZone) and numericZone >= 0
    and numericZone == math.floor(numericZone) then
    local zoneName = type(taskZoneName) == "function"
      and taskZoneName({ zone = numericZone }) or nil
    return tostring(numericZone),
      type(zoneName) == "string" and zoneName ~= "" and zoneName
        or tostring(rawZone)
  end
  if type(rawZone) == "string" and rawZone ~= "" then
    return "name:" .. rawZone, rawZone
  end
end

function Inputs.GetTaskZones(task, taskZoneName)
  local taskZones = {}
  local taskRegionKey, taskRegionName
  if type(task) == "table" then
    local region = task.dungeonRegion
    taskRegionKey = task.dungeonRegionKey
    taskRegionName = task.dungeonName
    if type(region) == "table" then
      taskRegionKey = taskRegionKey or region.regionKey or region.routeKey
      taskRegionName = taskRegionName or region.dungeonName or region.name
    end
    if type(taskRegionKey) == "string" and taskRegionKey ~= ""
      and type(taskRegionName) == "string" and taskRegionName ~= "" then
      taskZones[taskRegionKey] = taskRegionName
      return taskZones
    end
  end

  local function addCandidates(candidates)
    for _, candidate in ipairs(type(candidates) == "table" and candidates or {}) do
      local point = type(candidate) == "table" and candidate.point or candidate
      if type(point) == "table" then
        local region = point.dungeonRegion
        local regionKey = point.dungeonRegionKey
          or type(region) == "table" and (region.regionKey or region.routeKey)
          or taskRegionKey
        local regionName = point.dungeonName
          or type(region) == "table" and (region.dungeonName or region.name)
          or taskRegionName
        if type(regionKey) ~= "string" or regionKey == ""
          or type(regionName) ~= "string" or regionName == "" then
          regionKey, regionName = questieDungeonZone(point)
        end
        local zoneID, zoneName
        if type(regionKey) == "string" and regionKey ~= ""
          and type(regionName) == "string" and regionName ~= "" then
          zoneID, zoneName = regionKey, regionName
        else
          zoneID, zoneName = mapZoneID(point.mapID or point.zone, taskZoneName)
        end
        if zoneID and not taskZones[zoneID] then
          taskZones[zoneID] = zoneName
        end
      end
    end
  end

  if type(task) == "table" then
    addCandidates(task.routeCandidates)
    if next(taskZones) == nil then addCandidates(task.points) end
    if next(taskZones) == nil and task.point then
      addCandidates({ task.point })
    end
    if next(taskZones) == nil then
      local zoneID, zoneName = mapZoneID(task.locationRegionID, taskZoneName)
      if zoneID then taskZones[zoneID] = zoneName end
    end
  end
  return taskZones
end

local function candidateInZone(candidate, task, zoneID, taskZoneName)
  local point = type(candidate) == "table" and candidate.point or candidate
  if type(point) ~= "table" then return false end
  local zones = Inputs.GetTaskZones({
    dungeonRegion = task.dungeonRegion,
    dungeonRegionKey = task.dungeonRegionKey,
    dungeonName = task.dungeonName,
    locationRegionID = task.locationRegionID,
    points = { point },
  }, taskZoneName)
  return zones[zoneID] == true or zones[zoneID] ~= nil
end

local function filterCandidates(candidates, task, zoneID, taskZoneName)
  local filtered = {}
  for _, candidate in ipairs(type(candidates) == "table" and candidates or {}) do
    if candidateInZone(candidate, task, zoneID, taskZoneName) then
      filtered[#filtered + 1] = candidate
    end
  end
  return filtered
end

function Inputs.FilterTasksByZone(tasks, zoneID, taskZoneName)
  if zoneID == nil or zoneID == "all" then
    return tasks, { excludedTaskCount = 0, unlocatedTaskCount = 0 }
  end
  zoneID = tostring(zoneID)
  local filtered = {}
  local stats = { excludedTaskCount = 0, unlocatedTaskCount = 0 }
  for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
    if type(task) == "table" then
      local zones = Inputs.GetTaskZones(task, taskZoneName)
      if zones[zoneID] then
        local copy = {}
        for key, value in pairs(task) do copy[key] = value end
        copy.points = filterCandidates(task.points, task, zoneID, taskZoneName)
        copy.routeCandidates = filterCandidates(
          task.routeCandidates, task, zoneID, taskZoneName)
        copy.questStartPoints = filterCandidates(
          task.questStartPoints, task, zoneID, taskZoneName)
        if task.point and candidateInZone(task.point, task, zoneID, taskZoneName) then
          copy.point = task.point
        else
          copy.point = nil
        end
        filtered[#filtered + 1] = copy
      else
        stats.excludedTaskCount = stats.excludedTaskCount + 1
        if next(zones) == nil then
          stats.unlocatedTaskCount = stats.unlocatedTaskCount + 1
        end
      end
    end
  end
  return filtered, stats
end

function Inputs.FilterUnmappedRowsByZone(rows, zoneID, taskZoneName)
  if zoneID == nil or zoneID == "all" then
    return rows, { excludedTaskCount = 0, unlocatedTaskCount = 0 }
  end
  zoneID = tostring(zoneID)
  local filtered = {}
  local stats = { excludedTaskCount = 0, unlocatedTaskCount = 0 }
  for _, row in ipairs(type(rows) == "table" and rows or {}) do
    local task = type(row) == "table" and row.task
    if type(task) ~= "table" then
      filtered[#filtered + 1] = row
    else
      local zones = Inputs.GetTaskZones(task, taskZoneName)
      if zones[zoneID] or next(zones) == nil then
        filtered[#filtered + 1] = row
        if next(zones) == nil then
          stats.unlocatedTaskCount = stats.unlocatedTaskCount + 1
        end
      else
        stats.excludedTaskCount = stats.excludedTaskCount + 1
      end
    end
  end
  return filtered, stats
end

local function futureStageSource(stop)
  if stop.futureQuestStage == true
    or stop.kind == "availableQuest" or stop.handInOnly == true then
    return "availableQuests"
  end
  if stop.kind == "objective" or stop.kind == "dungeonEntry"
    or stop.futureTurnIn == true then
    return "quests"
  end
  if stop.kind == "turnin" then return "turnIns" end
end

function Inputs.AppendUniqueTasksByRouteKey(tasks, additions)
  local seenRouteKeys = {}
  for _, task in ipairs(tasks) do
    if type(task.routeKey) == "string" then
      seenRouteKeys[task.routeKey] = true
    end
  end

  local added = 0
  for _, task in ipairs(additions) do
    local routeKey = type(task) == "table" and task.routeKey
    if type(routeKey) ~= "string" or not seenRouteKeys[routeKey] then
      tasks[#tasks + 1] = task
      if type(routeKey) == "string" then seenRouteKeys[routeKey] = true end
      added = added + 1
    end
  end
  return added
end

function Inputs.UnmappedQuestStarters(diagnostics)
  local rows = {}
  local messages = {
    NO_USABLE_COORDINATES = "No usable starter coordinates were found.",
    STARTER_RECORD_MISSING = "A quest starter record could not be loaded.",
    QUEST_RECORD_MISSING = "The quest record could not be loaded.",
  }
  for _, diagnostic in ipairs(diagnostics or {}) do
    local reason = messages[diagnostic.status]
    if reason then
      ToDo.QuestStopCollector.AddUnmapped(rows, "Available quests",
        diagnostic.questTitle or ("Quest #" .. tostring(diagnostic.questID)), reason,
        {
          kind = "availableQuest",
          questID = diagnostic.questID,
          availableQuestCategories = diagnostic.availableQuestCategories,
        })
      rows[#rows].diagnostics = diagnostic
    end
  end
  return rows
end

function Inputs.Collect(sources, readSource, isEnabled, attachFutureStages)
  local stops, unmapped, warnings = {}, {}, {}
  local alternativePickups = {}
  local missing = 0
  local addUnmapped = ToDo.QuestStopCollector.AddUnmapped
  for _, source in ipairs(sources) do
    if source.enabled then
      local data, reason = readSource(source.id, source.title, function()
        local collected, count, warning, rows, alternatives = source.collect()
        if type(collected) ~= "table" then
          return nil, type(count) == "string" and count or warning or source.unavailable
        end
        if source.id == "availableQuests" and alternatives ~= nil
          and type(alternatives) ~= "table" then
          return nil, "Available-quest alternative tasks are malformed."
        end
        return { stops = collected, missing = count or 0, warning = warning,
          unmapped = rows or {},
          alternatives = source.id == "availableQuests" and alternatives or {} }
      end, stopCount)
      if not data and not source.warningOnly then return nil, reason end
      if data then
        for _, stop in ipairs(data.stops) do
          local filter = source.id
          if source.filter then filter = source.filter(stop) end
          if filter and isEnabled(filter) then
            stops[#stops + 1] = stop
          end
        end
        local filteredRows = 0
        for _, row in ipairs(data.unmapped) do
          local filter = source.id
          if source.filter and source.filterUnmapped == true
            and type(row.task) == "table" then
            filter = source.filter(row.task)
          end
          if filter and isEnabled(filter) then
            unmapped[#unmapped + 1] = row
          else
            filteredRows = filteredRows + 1
          end
        end
        for _, stop in ipairs(data.alternatives) do
          local filter = source.id
          if source.filter then filter = source.filter(stop) end
          if type(stop) == "table" and stop.kind == "availableQuest"
            and filter and isEnabled(filter) then
            alternativePickups[#alternativePickups + 1] = stop
          end
        end
        -- Filtered-out unmapped tasks are excluded, not missing.
        missing = missing + math.max(0, data.missing - filteredRows)
        warnings[source.id] = data.warning
        if data.warning and source.warningLabel
          and (not source.warnOnlyWithoutRows or #data.unmapped == 0) then
          addUnmapped(unmapped, source.title, source.warningLabel, data.warning)
        end
      else
        warnings[source.id] = reason or source.unavailable
      end
    end
  end

  local pickups = {}
  for _, stop in ipairs(stops) do
    if stop.kind == "availableQuest" then pickups[#pickups + 1] = stop end
  end
  local allPickups = {}
  for _, stop in ipairs(pickups) do allPickups[#allPickups + 1] = stop end
  for _, stop in ipairs(alternativePickups) do allPickups[#allPickups + 1] = stop end
  local stages, _, warning, stageUnmapped = attachFutureStages(allPickups, stops)
  local alternativeQuestChoices = {}
  for _, stop in ipairs(alternativePickups) do
    local questID = tonumber(stop.questID)
    local chosenQuestID = tonumber(stop.exclusiveWithQuestID)
    if questID and chosenQuestID then
      alternativeQuestChoices[questID] = chosenQuestID
    end
  end
  local alternativeStages, seenAlternativeStops, seenAlternativeRouteKeys = {}, {}, {}
  local function addAlternativeStage(stop)
    if type(stop) ~= "table" then return end
    if seenAlternativeStops[stop] then return end
    local routeKey = stop.routeKey
    if type(routeKey) == "string" and seenAlternativeRouteKeys[routeKey] then return end
    seenAlternativeStops[stop] = true
    if type(routeKey) == "string" then seenAlternativeRouteKeys[routeKey] = true end
    alternativeStages[#alternativeStages + 1] = stop
  end
  if type(stages) == "table" then
    -- Pickups omitted from the staged result became hand-in-only turn-ins or
    -- were withdrawn, so they must not stay in the route as separate accepts.
    local keptPickups = {}
    for _, stop in ipairs(stages) do
      if stop.kind == "availableQuest" then keptPickups[stop] = true end
    end
    local kept = {}
    for _, stop in ipairs(stops) do
      if stop.kind ~= "availableQuest" or keptPickups[stop] then kept[#kept + 1] = stop end
    end
    stops = kept
    local entryKeys = {}
    for _, stop in ipairs(stops) do
      if stop.kind == "dungeonEntry" then entryKeys[stop.routeKey] = true end
    end
    for _, stop in ipairs(stages) do
      -- Shared dungeon entries are not quest stages, but future stages inside
      -- the dungeon still require them.
      local newEntry = stop.kind == "dungeonEntry" and not entryKeys[stop.routeKey]
      if newEntry then entryKeys[stop.routeKey] = true end
      local alternativeQuestID =
        tonumber(stop.plannedForAvailableQuestID or stop.questID)
      local chosenQuestID = alternativeQuestChoices[alternativeQuestID]
      if chosenQuestID then
        stop.exclusiveAlternative = true
        stop.exclusiveWithQuestID = chosenQuestID
        addAlternativeStage(stop)
      elseif stop.futureQuestStage or newEntry then
        local filter = newEntry and "availableQuests" or futureStageSource(stop)
        if newEntry or not filter or isEnabled(filter) then stops[#stops + 1] = stop end
      end
    end
    for _, row in ipairs(stageUnmapped or {}) do unmapped[#unmapped + 1] = row end
  end
  if warning then
    local earlier = warnings.availableQuests
    warnings.availableQuests = earlier and (earlier .. " " .. warning) or warning
  end
  for _, stop in ipairs(alternativePickups) do
    addAlternativeStage(stop)
  end
  return {
    stops = stops,
    alternativeStops = alternativeStages,
    unmapped = unmapped,
    missing = missing,
    warnings = warnings,
  }
end

local DANGER_DETAIL_PREFIX = "Danger level"

-- Map locations of a stop that is only object places (chests,
-- interactable objects); stops with any NPC or enemy point are fought or
-- talked to, and their own levels already describe them.
local function objectPlaceLocations(stop)
  local points = type(stop.points) == "table" and stop.points or {}
  if #points == 0 then return nil end
  if stop.kind ~= "availableQuest" and stop.kind ~= "objective" then
    return nil
  end
  local locations = {}
  for _, point in ipairs(points) do
    if type(point) ~= "table" then return nil end
    if point.locationEntityType ~= "object" then return nil end
    local mapID, x, y = tonumber(point.zone), tonumber(point.mx), tonumber(point.my)
    if mapID and x and y then
      locations[#locations + 1] = { mapID = mapID, x = x * 100, y = y * 100 }
    end
  end
  return #locations > 0 and locations or nil
end

local function questKey(stop)
  local questID = tonumber(stop.plannedForAvailableQuestID or stop.questID)
  return questID and ("quest:" .. questID) or nil
end

-- Raises object-place stops to the level of the strongest hostile NPC within
-- radiusYards (the safest of a stop's points counts), and gives every stop of
-- the same quest that level as its planning level. Quest levels used for XP
-- are left unchanged. Safe to re-run on cached stops.
function Inputs.ApplyDangerLevels(stops, faction, radiusYards)
  local locations, owners = {}, {}
  for _, stop in ipairs(stops or {}) do
    stop.dangerLevel, stop.dangerSource, stop.questDangerLevel = nil, nil, nil
    if type(stop.details) == "table" then
      for index = #stop.details, 1, -1 do
        local detail = stop.details[index]
        if type(detail) == "string"
          and detail:sub(1, #DANGER_DETAIL_PREFIX) == DANGER_DETAIL_PREFIX then
          table.remove(stop.details, index)
        end
      end
    end
    local stopLocations = (tonumber(radiusYards) or 0) > 0 and objectPlaceLocations(stop)
    for _, location in ipairs(stopLocations or {}) do
      locations[#locations + 1] = location
      owners[#locations] = stop
    end
  end
  if #locations == 0 then return true end
  local sources = ToDo.QuestieSources
  if type(sources) ~= "table" or type(sources.EnemyDangerLevels) ~= "function" then
    return nil, "The QuestieDB danger-level lookup is unavailable."
  end
  local ok, results, lookupError =
    pcall(sources.EnemyDangerLevels, locations, faction, radiusYards)
  if not ok then return nil, tostring(results) end
  if type(results) ~= "table" then return nil, lookupError end

  local safest, unresolved = {}, {}
  for index, stop in ipairs(owners) do
    local result = results[index]
    if result == nil then
      unresolved[stop] = true
    else
      local current = safest[stop]
      local level = result and result.level or 0
      if current == nil or level < (current and current.level or 0) then
        safest[stop] = result
      end
    end
  end
  local questDanger = {}
  for stop, result in pairs(safest) do
    if result and not unresolved[stop] then
      stop.dangerLevel = result.level
      stop.dangerSource = {
        npcID = result.npcID, name = result.name, level = result.level,
        elite = result.elite, distance = result.distance,
      }
      stop.details = type(stop.details) == "table" and stop.details or {}
      stop.details[#stop.details + 1] = string.format(
        "%s %d: %s (level %d%s) %d yd away.", DANGER_DETAIL_PREFIX, result.level,
        tostring(result.name or ("NPC #" .. tostring(result.npcID))), result.level,
        result.elite and " elite" or "", math.floor(result.distance + 0.5))
      local key = questKey(stop)
      if key and (questDanger[key] or 0) < result.level then
        questDanger[key] = result.level
      end
    end
  end
  for _, stop in ipairs(stops) do
    local key = questKey(stop)
    stop.questDangerLevel = key and questDanger[key] or stop.dangerLevel
  end
  return true
end

function Inputs.ApplyPlanningWindow(stops, unmapped, plan, player)
  local filtered, exclusions, maximum = ToDo.GoalPlanner.FilterStopsByPlanningHorizon(
    stops, plan, player)
  if not filtered then return nil, maximum end
  local outsideCount, missingCount, reported = 0, 0, {}
  for _, exclusion in ipairs(exclusions or {}) do
    local stop = exclusion.stop
    if exclusion.reason == "The quest level is unavailable for the planning window." then
      missingCount = missingCount + 1
      local key = tostring(stop.questID or stop.routeKey or stop)
      if not reported[key] then
        reported[key] = true
        ToDo.QuestStopCollector.AddUnmapped(unmapped, "Planning window",
          stop.questTitle or stop.objectiveText or stop.name
            or ("Quest #" .. tostring(stop.questID or "unknown")),
          exclusion.reason, stop)
      end
    else
      outsideCount = outsideCount + 1
    end
  end
  return filtered, maximum, outsideCount, missingCount
end

function Inputs.ResolvePrerequisites(stops, unmapped, missing, conditionalStops)
  local addUnmapped = ToDo.QuestStopCollector.AddUnmapped
  for _ = #unmapped + 1, missing do
    addUnmapped(unmapped, "Other tasks", "Unmapped source task",
      "The source returned no more specific task name or mapping reason.")
  end
  local retained, blocked = ToDo.RouteOptimizer.PruneBlockedPrerequisiteStops(
    stops, conditionalStops)
  for _, row in ipairs(blocked) do
    local stop = row.stop
    addUnmapped(unmapped, "Ordering prerequisites",
      stop.questTitle or stop.objectiveText or stop.name or stop.routeKey or "Blocked route task",
      "This task was omitted because required route task(s) are unavailable: "
        .. (#row.missingKeys > 0 and table.concat(row.missingKeys, ", ") or "none")
        .. "; blocked by unresolved prerequisites: "
        .. (#row.blockedKeys > 0 and table.concat(row.blockedKeys, ", ") or "none")
        .. ".",
      stop)
  end
  return retained, blocked
end
