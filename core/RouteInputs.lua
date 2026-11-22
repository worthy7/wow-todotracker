local _, ToDo = ...

local Inputs = {}
ToDo.RouteInputs = Inputs

local function stopCount(data)
  return string.format("%d stops", #data.stops)
end

local function futureStageSource(stop)
  if stop.kind == "availableQuest" or stop.handInOnly == true then return "availableQuests" end
  if stop.kind == "objective" or stop.kind == "dungeonEntry"
    or stop.futureTurnIn == true then
    return "quests"
  end
  if stop.kind == "turnin" then return "turnIns" end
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
        { kind = "availableQuest", questID = diagnostic.questID })
      rows[#rows].diagnostics = diagnostic
    end
  end
  return rows
end

function Inputs.Collect(sources, readSource, isEnabled, attachFutureStages)
  local stops, unmapped, warnings = {}, {}, {}
  local missing = 0
  local addUnmapped = ToDo.QuestStopCollector.AddUnmapped
  for _, source in ipairs(sources) do
    if source.enabled then
      local data, reason = readSource(source.id, source.title, function()
        local collected, count, warning, rows = source.collect()
        if type(collected) ~= "table" then return nil, warning or source.unavailable end
        return { stops = collected, missing = count or 0, warning = warning,
          unmapped = rows or {} }
      end, stopCount)
      if not data and not source.warningOnly then return nil, reason end
      if data then
        for _, stop in ipairs(data.stops) do
          local filter = source.id
          if source.filter then filter = source.filter(stop) end
          if filter and isEnabled(filter) then stops[#stops + 1] = stop end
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
  local stages, _, warning, stageUnmapped = attachFutureStages(pickups, stops)
  if type(stages) == "table" then
    local entryKeys = {}
    for _, stop in ipairs(stops) do
      if stop.kind == "dungeonEntry" then entryKeys[stop.routeKey] = true end
    end
    for _, stop in ipairs(stages) do
      -- Shared dungeon entries are not quest stages, but future stages inside
      -- the dungeon still require them.
      local newEntry = stop.kind == "dungeonEntry" and not entryKeys[stop.routeKey]
      if newEntry then entryKeys[stop.routeKey] = true end
      if stop.futureQuestStage or newEntry then
        local filter = futureStageSource(stop)
        if not filter or isEnabled(filter) then stops[#stops + 1] = stop end
      end
    end
    for _, row in ipairs(stageUnmapped or {}) do unmapped[#unmapped + 1] = row end
  end
  if warning then
    local earlier = warnings.availableQuests
    warnings.availableQuests = earlier and (earlier .. " " .. warning) or warning
  end
  return { stops = stops, unmapped = unmapped, missing = missing, warnings = warnings }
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

function Inputs.RemoveEnteredDungeonStops(stops, dungeonKey)
  if type(stops) ~= "table" or type(dungeonKey) ~= "string"
    or dungeonKey == "" then
    return stops or {}, {}
  end

  local entryRouteKey = "dungeon-entry:" .. dungeonKey
  local removedKeys = {}
  local function isEnteredDungeonEntry(stop)
    if type(stop) ~= "table" or stop.kind ~= "dungeonEntry" then return false end
    return stop.dungeonKey == dungeonKey or stop.routeKey == entryRouteKey
  end
  for _, stop in ipairs(stops) do
    if isEnteredDungeonEntry(stop) and type(stop.routeKey) == "string" then
      removedKeys[stop.routeKey] = true
    end
  end

  local retained = {}
  for _, stop in ipairs(stops) do
    if not isEnteredDungeonEntry(stop) then
      local retainedStop = stop
      if type(stop.requiredStopKeys) == "table" then
        local required = {}
        local changed = false
        for _, key in ipairs(stop.requiredStopKeys) do
          if removedKeys[key] then
            changed = true
          else
            required[#required + 1] = key
          end
        end
        if changed then
          retainedStop = {}
          for key, value in pairs(stop) do retainedStop[key] = value end
          retainedStop.requiredStopKeys = #required > 0 and required or nil
        end
      end
      retained[#retained + 1] = retainedStop
    end
  end
  return retained, removedKeys
end
