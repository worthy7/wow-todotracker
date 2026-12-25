local _, ToDo = ...
ToDo = ToDo or {}

local TaskListOrdering = {}
ToDo.TaskListOrdering = TaskListOrdering

local UNREACHABLE_TRAVEL_TIME = ToDo.TravelTimeModel.UNREACHABLE_TRAVEL_TIME
local TASK_LIST_NEAREST_POINT_CLUSTER_RADIUS = 500
local LOWEST_LEVEL_QUEST_LIMIT = 40

local function Number(value)
  return type(value) == "number" and value - value == 0
end

local function ValidZonePlanRank(value)
  return Number(value) and value >= 1 and value <= 2147483647
    and value == math.floor(value)
end

local function HasWorldPoint(point)
  return type(point) == "table" and Number(point.c)
    and Number(point.x) and Number(point.y)
end

local function taskIsComplete(task)
  if type(task) ~= "table" then return true end
  if task.objectiveSatisfied == true or task.heldItemsCovered == true then return true end
  if task.objectiveCurrentKnown == false then return false end
  local current = tonumber(task.inventoryCurrent or task.objectiveCurrent)
  local required = tonumber(task.inventoryRequired or task.objectiveRequired)
  return required and required > 0 and current and current >= required or false
end
TaskListOrdering.IsTaskComplete = taskIsComplete

local function tasksBlockedByLocalPrerequisite(tasks)
  local blockedTasks, unsatisfiedRouteKeys = {}, {}
  for _, task in ipairs(tasks) do
    if type(task) == "table" and not taskIsComplete(task)
      and type(task.routeKey) == "string" then
      unsatisfiedRouteKeys[task.routeKey] = true
    end
  end
  for _, task in ipairs(tasks) do
    if type(task) == "table" and not taskIsComplete(task) then
      for _, dependencyKey in ipairs(task.requiredStopKeys or {}) do
        if unsatisfiedRouteKeys[dependencyKey] then
          blockedTasks[task] = true
          break
        end
      end
    end
  end
  return blockedTasks
end

TaskListOrdering.RefreshTaskListBlockedStatus = function(tasks)
  if type(tasks) ~= "table" then
    return false, "The canonical task records are unavailable."
  end
  local estimates = ToDo.TaskListEstimates
  if type(estimates) ~= "table" or type(estimates.Update) ~= "function" then
    return false, "The task-list estimate cache is unavailable."
  end
  local blockedTasks = tasksBlockedByLocalPrerequisite(tasks)
  for _, task in ipairs(tasks) do
    if type(task) == "table" then
      estimates.Update(task, {
        nearestBlocked = blockedTasks[task] and true or nil,
      }, { "nearestBlocked" })
    end
  end
  return true
end

local function questIDForTask(task)
  if type(task) ~= "table" then return nil end
  local questID = tonumber(task.questID)
  if not Number(questID) or questID <= 0 then
    questID = tonumber(task.plannedForAvailableQuestID)
  end
  return Number(questID) and questID > 0 and questID or nil
end

TaskListOrdering.LowestLevelQuestLimit = LOWEST_LEVEL_QUEST_LIMIT
TaskListOrdering.QuestIDForTask = questIDForTask

TaskListOrdering.QuestCompletionCounts = function(tasks, completedQuests, additionalTasks)
  local completedIDs, allIDs = {}, {}
  local function addID(ids, rawID)
    local questID = tonumber(rawID)
    if Number(questID) and questID > 0 and questID == math.floor(questID) then
      ids[questID] = true
    end
  end
  for questID, complete in pairs(
      type(completedQuests) == "table" and completedQuests or {}) do
    if complete == true then
      addID(completedIDs, questID)
      addID(allIDs, questID)
    end
  end
  local function collect(sourceTasks)
    for _, task in ipairs(type(sourceTasks) == "table" and sourceTasks or {}) do
      addID(allIDs, questIDForTask(task))
    end
  end
  collect(tasks)
  collect(additionalTasks)

  local completedCount, totalCount = 0, 0
  for _ in pairs(completedIDs) do completedCount = completedCount + 1 end
  for _ in pairs(allIDs) do totalCount = totalCount + 1 end
  return { completed = completedCount, total = totalCount }
end

TaskListOrdering.SelectLowestLevelQuestIDs = function(
    tasks, additionalTasks, options)
  options = type(options) == "table" and options or {}
  local activeQuestIDs = type(options.activeQuestIDs) == "table"
    and options.activeQuestIDs or {}
  local isTaskEligible = type(options.isTaskEligible) == "function"
    and options.isTaskEligible or nil
  local selectedQuestIDs, candidateQuestIDs, questsByID = {}, {}, {}
  local activeSet, activeIDs = {}, {}
  for questID, active in pairs(activeQuestIDs) do
    questID = tonumber(questID)
    if active == true and Number(questID) and questID > 0 then
      activeSet[questID] = true
    end
  end
  for questID in pairs(activeSet) do activeIDs[#activeIDs + 1] = questID end
  table.sort(activeIDs)
  for _, questID in ipairs(activeIDs) do candidateQuestIDs[questID] = true end
  for index = 1, math.min(LOWEST_LEVEL_QUEST_LIMIT, #activeIDs) do
    local questID = activeIDs[index]
    selectedQuestIDs[questID] = true
  end

  local sourceIndex = 0
  local function collect(sourceTasks)
    for _, task in ipairs(type(sourceTasks) == "table" and sourceTasks or {}) do
      sourceIndex = sourceIndex + 1
      local questID = questIDForTask(task)
      if questID then
        local isActive = activeSet[questID] == true
        if isActive or not isTaskEligible or isTaskEligible(task) then
          candidateQuestIDs[questID] = true
          if not isActive then
            local quest = questsByID[questID]
            if not quest then
              quest = { questID = questID, firstIndex = sourceIndex }
              questsByID[questID] = quest
            end
            local level = type(task) == "table" and tonumber(task.questLevel)
            if Number(level) and level >= 0
              and (quest.level == nil or level < quest.level) then
              quest.level = level
            end
          end
        end
      end
    end
  end
  collect(tasks)
  collect(additionalTasks)

  local quests = {}
  for _, quest in pairs(questsByID) do
    quests[#quests + 1] = quest
  end
  table.sort(quests, function(first, second)
    if first.level == nil and second.level ~= nil then return false end
    if second.level == nil and first.level ~= nil then return true end
    if first.level ~= second.level then
      return first.level < second.level
    end
    if first.firstIndex ~= second.firstIndex then
      return first.firstIndex < second.firstIndex
    end
    return first.questID < second.questID
  end)

  local selectedCount = math.min(LOWEST_LEVEL_QUEST_LIMIT, #activeIDs)
  for index = 1, math.min(LOWEST_LEVEL_QUEST_LIMIT - selectedCount, #quests) do
    local questID = quests[index].questID
    selectedQuestIDs[questID] = true
    selectedCount = selectedCount + 1
  end
  local candidateCount = 0
  for _ in pairs(candidateQuestIDs) do candidateCount = candidateCount + 1 end
  return selectedQuestIDs, candidateCount
end

TaskListOrdering.IsTaskInQuestSelection = function(task, selectedQuestIDs)
  local questID = questIDForTask(task)
  return questID == nil
    or type(selectedQuestIDs) == "table"
      and selectedQuestIDs[questID] == true
end

TaskListOrdering.FilterTasksByQuestIDs = function(tasks, selectedQuestIDs)
  local filtered = {}
  for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
    if TaskListOrdering.IsTaskInQuestSelection(task, selectedQuestIDs) then
      filtered[#filtered + 1] = task
    end
  end
  return filtered
end

TaskListOrdering.FilterLowestLevelQuestTasks = function(tasks)
  local selectedQuestIDs, questCount =
    TaskListOrdering.SelectLowestLevelQuestIDs(tasks)
  return TaskListOrdering.FilterTasksByQuestIDs(tasks, selectedQuestIDs),
    selectedQuestIDs, questCount
end

TaskListOrdering.BuildTaskDependencyGraph = function(tasks, isSatisfied)
  local graph = { entries = {}, localRouteKeys = {} }
  local sourceTasks = type(tasks) == "table" and tasks or {}
  isSatisfied = type(isSatisfied) == "function" and isSatisfied
    or function() return false end
  for index, task in ipairs(sourceTasks) do
    if type(task) == "table" and not isSatisfied(task) then
      local entry = { task = task, sourceIndex = index, dependencies = {} }
      graph.entries[#graph.entries + 1] = entry
      if type(task.routeKey) == "string" then
        graph.localRouteKeys[task.routeKey] = true
      end
    end
  end
  for _, entry in ipairs(graph.entries) do
    local seen = {}
    for _, key in ipairs(entry.task.requiredStopKeys or {}) do
      if graph.localRouteKeys[key] and not seen[key] then
        entry.dependencies[#entry.dependencies + 1] = key
        seen[key] = true
      end
    end
  end
  return graph
end

local function normalizedZoneName(value)
  if type(value) ~= "string" then return nil end
  local normalized = value:lower():gsub("%s+", " ")
    :gsub("^%s+", ""):gsub("%s+$", "")
  return normalized ~= "" and normalized or nil
end

local function zonePlanAreaMedianLevels()
  local mediansByArea, ambiguousNames = {}, {}
  local zoneLevelData = ToDo.ZoneQuestLevelData
  local zones = type(zoneLevelData) == "table" and zoneLevelData.zones
  if type(zones) ~= "table" then return mediansByArea end
  for mapID, stats in pairs(zones) do
    if type(stats) == "table" then
      local median = tonumber(stats.medianLevel)
      if Number(median) and median >= 0 then
        mediansByArea["map:" .. tostring(mapID)] = median
        local normalizedName = normalizedZoneName(stats.name)
        local nameKey = normalizedName and ("name:" .. normalizedName)
        if nameKey and not ambiguousNames[nameKey] then
          local previous = mediansByArea[nameKey]
          if previous == nil then
            mediansByArea[nameKey] = median
          elseif previous ~= median then
            mediansByArea[nameKey] = nil
            ambiguousNames[nameKey] = true
          end
        end
      end
    end
  end
  return mediansByArea
end

TaskListOrdering.ZonePlanAreaMedianLevels = zonePlanAreaMedianLevels

TaskListOrdering.ZonePlanAreaKeyForTask = function(task, dungeonNamesByRouteKey)
  if type(task) ~= "table" then return nil end
  local routeOrdering = ToDo.RouteOrdering
  local dungeonName = type(routeOrdering) == "table"
    and type(routeOrdering.DungeonNameForTask) == "function"
    and routeOrdering.DungeonNameForTask(task, dungeonNamesByRouteKey)
  local normalizedDungeonName = normalizedZoneName(dungeonName)
  if normalizedDungeonName then return "dungeon:" .. normalizedDungeonName end

  local estimates = ToDo.TaskListEstimates
  local point = type(estimates) == "table"
    and type(estimates.GetCurrent) == "function"
    and estimates.GetCurrent(task, "point")
  local zone = task.zoneName
    or type(point) == "table" and (point.zoneName or point.zone or point.zoneID)
  local zoneID = tonumber(zone)
  if zoneID then return "map:" .. tostring(zoneID) end
  local normalizedName = normalizedZoneName(zone)
  return normalizedName and ("name:" .. normalizedName) or nil
end

TaskListOrdering.ZonePlanRankForTask = function(task, ranks)
  if type(task) ~= "table" or type(ranks) ~= "table" then
    return math.huge
  end
  local routeKey = task.routeKey
  local exactRank = type(routeKey) == "string" and ranks[routeKey]
  if tonumber(exactRank) then return tonumber(exactRank) end
  if task.kind ~= "objective" then return math.huge end
  local questID = tonumber(task.questID)
  if not questID then return math.huge end
  local identity = task.objectiveRouteIdentity
  if type(identity) ~= "string" and type(routeKey) == "string" then
    local routeQuestID, routeIdentity =
      routeKey:match("^quest%-objective:(%d+):(.+):%d+$")
    if tonumber(routeQuestID) == questID then identity = routeIdentity end
  end
  local key = type(identity) == "string"
    and ("quest-objective:" .. tostring(questID) .. ":" .. identity)
  local value = key and ranks[key]
  if tonumber(value) then return tonumber(value) end
  local objectiveIndex = tonumber(task.questObjectiveIndex)
  if objectiveIndex then
    value = ranks["quest-objective:" .. tostring(questID)
      .. ":objective:" .. tostring(objectiveIndex)]
    if tonumber(value) then return tonumber(value) end
  end
  return math.huge
end

TaskListOrdering.SortTaskListByZonePlan = function(
    tasks, actionRanks, isSatisfied, onWork, actionRanksByArea, currentAreaKey)
  if type(actionRanks) ~= "table" then
    return nil, "The current zone plan is unavailable."
  end
  local sourceTasks = type(tasks) == "table" and tasks or {}
  local dungeonNamesByRouteKey = {}
  for _, task in ipairs(sourceTasks) do
    if type(task) == "table" and task.kind == "dungeonEntry"
      and type(task.routeKey) == "string"
      and type(task.dungeonName) == "string" then
      dungeonNamesByRouteKey[task.routeKey] = task.dungeonName
    end
  end
  actionRanksByArea = type(actionRanksByArea) == "table"
    and actionRanksByArea or {}
  local medianLevelsByArea = zonePlanAreaMedianLevels()
  local graph = TaskListOrdering.BuildTaskDependencyGraph(sourceTasks, isSatisfied)
  local dependentsByRouteKey, dependencyCounts, heap = {}, {}, {}
  local function assignTaskRank(entry)
    local areaKey = TaskListOrdering.ZonePlanAreaKeyForTask(
      entry.task, dungeonNamesByRouteKey)
    entry.zonePlanAreaMedianLevel = areaKey
      and medianLevelsByArea[areaKey] or math.huge
    local areaRanks = areaKey and actionRanksByArea[areaKey]
    if type(areaRanks) == "table" then
      entry.zonePlanAreaKey = areaKey
      entry.zonePlanRank =
        TaskListOrdering.ZonePlanRankForTask(entry.task, areaRanks)
    elseif areaKey == nil or areaKey == currentAreaKey then
      entry.zonePlanAreaKey = currentAreaKey
      entry.zonePlanRank =
        TaskListOrdering.ZonePlanRankForTask(entry.task, actionRanks)
    else
      entry.zonePlanAreaKey = areaKey
      entry.zonePlanRank = math.huge
    end
  end
  local function before(first, second)
    local firstArea, firstRank = first.zonePlanAreaKey, first.zonePlanRank
    local secondArea, secondRank = second.zonePlanAreaKey, second.zonePlanRank
    if firstArea ~= secondArea then
      if firstArea == currentAreaKey then return true end
      if secondArea == currentAreaKey then return false end
      if firstArea == nil then return false end
      if secondArea == nil then return true end
      local firstMedian = first.zonePlanAreaMedianLevel
      local secondMedian = second.zonePlanAreaMedianLevel
      if firstMedian ~= secondMedian then return firstMedian < secondMedian end
      return firstArea < secondArea
    end
    if firstRank ~= secondRank then return firstRank < secondRank end
    return first.sourceIndex < second.sourceIndex
  end
  local function push(entry)
    local index = #heap + 1
    while index > 1 do
      local parent = math.floor(index / 2)
      if not before(entry, heap[parent]) then break end
      heap[index] = heap[parent]
      index = parent
    end
    heap[index] = entry
  end
  local function pop()
    if #heap == 0 then return nil end
    local first, last = heap[1], table.remove(heap)
    if #heap > 0 then
      local index = 1
      while index * 2 <= #heap do
        local child = index * 2
        if child + 1 <= #heap and before(heap[child + 1], heap[child]) then
          child = child + 1
        end
        if not before(heap[child], last) then break end
        heap[index] = heap[child]
        index = child
      end
      heap[index] = last
    end
    return first
  end
  for _, entry in ipairs(graph.entries) do
    assignTaskRank(entry)
    dependencyCounts[entry] = #entry.dependencies
    for _, key in ipairs(entry.dependencies) do
      dependentsByRouteKey[key] = dependentsByRouteKey[key] or {}
      dependentsByRouteKey[key][#dependentsByRouteKey[key] + 1] = entry
    end
    if #entry.dependencies == 0 then push(entry) end
  end

  local ordered, orderedRouteKeys = {}, {}
  local processed = 0
  while #heap > 0 do
    processed = processed + 1
    if type(onWork) == "function" and processed % 8 == 0
      and onWork() == false then
      return nil, "cancelled"
    end
    local entry = pop()
    local row = ToDo.RouteSourceCache.CloneRoute(entry.task)
    row._taskListSourceTask = entry.task
    row._taskListSourceIndex = entry.sourceIndex
    row._taskListZonePlanRank = ValidZonePlanRank(entry.zonePlanRank)
      and entry.zonePlanRank or nil
    ordered[#ordered + 1] = row
    local routeKey = entry.task.routeKey
    if type(routeKey) == "string" and not orderedRouteKeys[routeKey] then
      orderedRouteKeys[routeKey] = true
      for _, dependent in ipairs(dependentsByRouteKey[routeKey] or {}) do
        dependencyCounts[dependent] = dependencyCounts[dependent] - 1
        if dependencyCounts[dependent] == 0 then push(dependent) end
      end
    end
  end
  if #ordered ~= #graph.entries then
    return nil, "The task list contains tasks with unsatisfied ordering prerequisites."
  end
  return ordered
end

TaskListOrdering.SortTaskListByEstimate = function(tasks, ordering)
  local rows = type(tasks) == "table" and tasks or {}
  local graph = TaskListOrdering.BuildTaskDependencyGraph(
    rows, function() return false end)
  local dependentsByRouteKey, dependencyCounts, heap = {}, {}, {}
  local function rank(task)
    local field = ordering == "travel"
      and "estimatedTravelSeconds" or "estimatedTotalSeconds"
    local seconds = tonumber(ToDo.TaskListEstimates.Get(task, field))
    return Number(seconds) and seconds >= 0
      and seconds < UNREACHABLE_TRAVEL_TIME and seconds or math.huge
  end
  local function before(first, second)
    local firstRank, secondRank = rank(first.task), rank(second.task)
    if firstRank ~= secondRank then return firstRank < secondRank end
    local firstIndex = tonumber(ToDo.TaskListEstimates.Get(
      first.task, "_taskListSourceIndex")) or first.sourceIndex
    local secondIndex = tonumber(ToDo.TaskListEstimates.Get(
      second.task, "_taskListSourceIndex")) or second.sourceIndex
    return firstIndex < secondIndex
  end
  local function push(entry)
    local index = #heap + 1
    while index > 1 do
      local parent = math.floor(index / 2)
      if not before(entry, heap[parent]) then break end
      heap[index] = heap[parent]
      index = parent
    end
    heap[index] = entry
  end
  local function pop()
    if #heap == 0 then return nil end
    local first, last = heap[1], table.remove(heap)
    if #heap > 0 then
      local index = 1
      while index * 2 <= #heap do
        local child = index * 2
        if child + 1 <= #heap and before(heap[child + 1], heap[child]) then
          child = child + 1
        end
        if not before(heap[child], last) then break end
        heap[index] = heap[child]
        index = child
      end
      heap[index] = last
    end
    return first
  end
  for _, entry in ipairs(graph.entries) do
    dependencyCounts[entry] = #entry.dependencies
    for _, key in ipairs(entry.dependencies) do
      dependentsByRouteKey[key] = dependentsByRouteKey[key] or {}
      dependentsByRouteKey[key][#dependentsByRouteKey[key] + 1] = entry
    end
    if #entry.dependencies == 0 then push(entry) end
  end
  local ordered, orderedRouteKeys = {}, {}
  while #heap > 0 do
    local entry = pop()
    ordered[#ordered + 1] = entry.task
    local routeKey = entry.task.routeKey
    if type(routeKey) == "string" and not orderedRouteKeys[routeKey] then
      orderedRouteKeys[routeKey] = true
      for _, dependent in ipairs(dependentsByRouteKey[routeKey] or {}) do
        dependencyCounts[dependent] = dependencyCounts[dependent] - 1
        if dependencyCounts[dependent] == 0 then push(dependent) end
      end
    end
  end
  if #ordered ~= #graph.entries then
    return nil, "The task list contains tasks with unsatisfied ordering prerequisites."
  end
  return ordered
end

TaskListOrdering.CallTravelTime = function(travelTime, from, to)
  if coroutine.running() then
    return true, travelTime(from, to)
  end
  return pcall(travelTime, from, to)
end

local TASK_LIST_NEAREST_POINT_CLUSTER_RADIUS = 500

TaskListOrdering.EstimateTaskPoint = function(
    task, from, travelTime, onWork, useRepresentativePoints, scorePoint,
    diagnostics)
  if type(task) == "table" and task.noLocation == true then
    local score = type(scorePoint) == "function" and scorePoint(task, from, 0) or 0
    return from, 0, true, score
  end
  local points = {}
  local taskPoint = ToDo.TaskListEstimates.GetCurrent(task, "point")
  if type(taskPoint) == "table" then
    points[#points + 1] = taskPoint
  end
  local candidatePoints
  if type(task) == "table" and useRepresentativePoints == true
    and type(task.points) == "table" and #task.points > 0 then
    candidatePoints = task.points
  else
    candidatePoints = type(task) == "table"
      and (type(task.routeCandidates) == "table"
        and task.routeCandidates or task.points or {}) or {}
  end
  local rawCandidatePointCount = #candidatePoints
  local clusterStartedAt = type(diagnostics) == "table"
    and type(ToDo.Ports) == "table"
    and type(ToDo.Ports.NowMilliseconds) == "function"
    and ToDo.Ports.NowMilliseconds() or nil
  if useRepresentativePoints == true and type(candidatePoints) == "table"
    and #candidatePoints > 1 then
    local keepGoing
    candidatePoints, keepGoing = ToDo.QuestObjectiveProgress.ClusterPoints(
      candidatePoints, TASK_LIST_NEAREST_POINT_CLUSTER_RADIUS, onWork)
    if keepGoing == false then return nil, nil, false end
  end
  if type(diagnostics) == "table" then
    diagnostics.rawCandidatePointCount = rawCandidatePointCount
    diagnostics.representativePointCount = #candidatePoints
    if Number(clusterStartedAt) then
      local clusterFinishedAt = ToDo.Ports.NowMilliseconds()
      diagnostics.clusterMs = math.max(0, clusterFinishedAt - clusterStartedAt)
    end
  end
  for _, point in ipairs(candidatePoints) do
    if type(point) == "table" then points[#points + 1] = point end
  end
  local selectedPoint, seconds, selectedScore
  for _, point in ipairs(points) do
    local ok, candidateSeconds
    if type(travelTime) == "function" and HasWorldPoint(from)
      and HasWorldPoint(point) then
      ok, candidateSeconds = TaskListOrdering.CallTravelTime(
        travelTime, from, point)
    end
    local keepGoing = type(onWork) ~= "function" or onWork() ~= false
    if not keepGoing then return nil, nil, false end
    local valid = ok and Number(candidateSeconds) and candidateSeconds >= 0
    candidateSeconds = valid and candidateSeconds or math.huge
    local candidateScore = candidateSeconds
    if valid and type(scorePoint) == "function" then
      candidateScore = scorePoint(task, point, candidateSeconds)
      if not Number(candidateScore) or candidateScore < 0 then
        candidateScore = math.huge
      end
    end
    if not selectedPoint or candidateScore < selectedScore
      or candidateScore == selectedScore and candidateSeconds < seconds then
      selectedPoint, seconds, selectedScore =
        point, candidateSeconds, candidateScore
    end
  end
  return selectedPoint, seconds or math.huge, true, selectedScore
end

TaskListOrdering.InsertCompletedTaskListRow = function(ordered, task, sourceIndex, rank)
  local insertAt = #ordered + 1
  local validRank = Number(rank) and rank >= 0 and rank < UNREACHABLE_TRAVEL_TIME
  local questID = type(task) == "table" and tonumber(task.questID)
  local nearestIndex, nearestDistance, nearestSourceIndex
  if questID then
    for index, existing in ipairs(ordered) do
      if tonumber(existing.questID) == questID then
        local existingSourceIndex = tonumber(existing._taskListSourceIndex)
        local distance = existingSourceIndex and Number(sourceIndex)
          and math.abs(existingSourceIndex - sourceIndex) or math.huge
        if not nearestIndex or distance < nearestDistance then
          nearestIndex, nearestDistance, nearestSourceIndex =
            index, distance, existingSourceIndex
        end
      end
    end
  end
  if nearestIndex then
    insertAt = nearestIndex
    if Number(sourceIndex) and Number(nearestSourceIndex)
      and sourceIndex > nearestSourceIndex then
      insertAt = nearestIndex + 1
    end
  elseif validRank then
    for index, existing in ipairs(ordered) do
      local existingRank = tonumber(
        ToDo.TaskListEstimates.Get(existing, "estimatedTotalSeconds"))
      if not Number(existingRank) or existingRank < 0
        or existingRank >= UNREACHABLE_TRAVEL_TIME then
        existingRank = math.huge
      end
      local existingSourceIndex =
        tonumber(existing._taskListSourceIndex) or math.huge
      if rank < existingRank
        or rank == existingRank and sourceIndex < existingSourceIndex then
        insertAt = index
        break
      end
    end
  end
  table.insert(ordered, insertAt, task)
  return insertAt
end

TaskListOrdering.BuildNearestTaskList = function(
    tasks, origin, travelTime, ordering, yieldWork, nearestOptions)
  local entries = {}
  local workCount = 0
  local workSliceStartedAt = type(ToDo.Ports) == "table"
      and type(ToDo.Ports.NowMilliseconds) == "function"
      and ToDo.Ports.NowMilliseconds() or nil
  local performanceMetrics = type(nearestOptions) == "table"
    and nearestOptions.performanceMetrics or nil
  local function metricNow()
    if type(performanceMetrics) ~= "table"
      or type(ToDo.Ports) ~= "table"
      or type(ToDo.Ports.NowMilliseconds) ~= "function" then
      return nil
    end
    local now = ToDo.Ports.NowMilliseconds()
    return Number(now) and now or nil
  end
  local function addMetricElapsed(name, startedAt)
    local finishedAt = metricNow()
    if not Number(startedAt) or not Number(finishedAt) then return end
    performanceMetrics[name] = (performanceMetrics[name] or 0)
      + math.max(0, finishedAt - startedAt)
  end
  local function incrementMetric(name, amount)
    if type(performanceMetrics) == "table" then
      performanceMetrics[name] = (performanceMetrics[name] or 0)
        + (amount or 1)
    end
  end
  local sourceTasks = type(tasks) == "table" and tasks or {}
  local orderingTasks = sourceTasks
  local isCompletionOrdering = ordering == "time" or ordering == "chain"
  local isLevelOrdering = ordering == "level"
  local isTravelOrdering =
    ToDo.RouteSettings.IsTravelTaskListOrdering(ordering)
  local isTravelOnlyOrdering = ordering == "travel"
  local includeCompletedRows = isCompletionOrdering
    and type(nearestOptions) == "table"
    and nearestOptions.includeCompletedRows == true
  local hideCompleted = not isTravelOrdering
    or type(nearestOptions) ~= "table" or nearestOptions.hideCompleted ~= false
  local hideFuture = not isTravelOrdering
    or type(nearestOptions) ~= "table" or nearestOptions.hideFuture ~= false
  local nearestBlockedTasks = tasksBlockedByLocalPrerequisite(sourceTasks)
  local completionByQuest, completionRoutes = {}, {}
  local completionCancelled = false
  local progressReporter = type(nearestOptions) == "table"
    and type(nearestOptions.reportProgress) == "function"
    and nearestOptions.reportProgress or nil
  local progressPhase, progressCompleted, progressTotal, progressDetail =
    "quest-time-estimates", 0, 0, nil
  local function setProgress(phase, completed, total, detail)
    progressPhase, progressCompleted, progressTotal, progressDetail =
      phase, completed, total, detail
    if progressReporter then
      progressReporter(phase, completed, total, detail)
    end
  end
  local function continueWork(forceCheck)
    if type(yieldWork) ~= "function" then return true end
    workCount = workCount + 1
    if not forceCheck and workCount % 8 ~= 0 then return true end
    local now = type(ToDo.Ports) == "table"
        and type(ToDo.Ports.NowMilliseconds) == "function"
        and ToDo.Ports.NowMilliseconds() or nil
    if Number(now) and Number(workSliceStartedAt)
      and now - workSliceStartedAt < 5 then
      return true
    end
    workSliceStartedAt = now
    if progressReporter then
      progressReporter(progressPhase, progressCompleted, progressTotal, progressDetail)
    end
    return yieldWork() ~= false
  end
  local function taskAlreadySatisfied(task)
    return hideCompleted and taskIsComplete(task)
  end
  if isTravelOrdering then
    orderingTasks = {}
    for _, task in ipairs(sourceTasks) do
      local actionable = type(task) == "table"
        and not taskAlreadySatisfied(task)
      local blockedByLocalPrerequisite =
        actionable and nearestBlockedTasks[task] == true
      if actionable and hideFuture then
        actionable = (task.futureQuestStage ~= true
            or task.preQuestCollectible == true)
          and task.futureTurnIn ~= true
          and (task.futureUntilAccepted ~= true or task.preQuestCollectible == true)
      end
      if actionable and hideFuture and blockedByLocalPrerequisite then
        actionable = false
      end
      if actionable then orderingTasks[#orderingTasks + 1] = task end
      if actionable and blockedByLocalPrerequisite then
        nearestBlockedTasks[task] = true
      end
    end
  end
  local function taskQuestKey(task)
    if type(task) ~= "table" then return nil end
    local questID = tonumber(task.questID)
    if not questID then return nil end
    return tostring(questID)
  end
  local function taskSeconds(task)
    local seconds = tonumber(
      ToDo.TaskListEstimates.Get(task, "estimatedTaskSeconds"))
    return Number(seconds) and seconds >= 0 and seconds or 0
  end
  local includeActivityTime = not isTravelOnlyOrdering
    and (type(nearestOptions) ~= "table"
    or nearestOptions.includeActivityTime ~= false
    )
  local activityPlayerLevel = type(nearestOptions) == "table"
    and tonumber(nearestOptions.playerLevel) or nil
  if includeActivityTime and not activityPlayerLevel then
    local projection = ToDo.QuestXPProjection
    if type(projection) == "table" and type(projection.FromClient) == "function"
      and type(ToDo.Ports) == "table" and type(ToDo.Ports.Get) == "function" then
      local xpState = projection.FromClient(ToDo.Ports.Get("wow"))
      activityPlayerLevel = type(xpState) == "table" and tonumber(xpState.level)
    end
  end
  local function completionTaskSeconds(task, point)
    if not includeActivityTime then return 0 end
    local projection = ToDo.QuestXPProjection
    if type(projection) == "table"
      and type(projection.EstimateStopTaskSeconds) == "function" then
      local estimateTask = task
      if type(point) == "table"
        and ToDo.TaskListEstimates.GetCurrent(task, "point") ~= point then
        estimateTask = {}
        for key, value in pairs(task) do estimateTask[key] = value end
        estimateTask.point = point
      end
      local seconds = projection.EstimateStopTaskSeconds(
        estimateTask, activityPlayerLevel)
      seconds = tonumber(seconds)
      if Number(seconds) and seconds >= 0 then return seconds end
    end
    return taskSeconds(task)
  end
  local itemCandidatePoints = {}
  local function cachedItemCandidatePoints(task, reportWork)
    local points = itemCandidatePoints[task]
    if not points then
      local keepGoing
      points, keepGoing = ToDo.RouteOrdering.ItemSourceCandidatePoints(
        task, reportWork or continueWork)
      if keepGoing == false then return nil, false end
      itemCandidatePoints[task] = points
    end
    return points, true
  end
  local craftTasksByObjective, craftReagentsByParent = {}, {}
  for _, sourceTask in ipairs(sourceTasks) do
    if type(sourceTask) == "table" and sourceTask.kind == "craft"
      and type(sourceTask.craftObjectiveKey) == "string" then
      local crafts = craftTasksByObjective[sourceTask.craftObjectiveKey]
      if not crafts then
        crafts = {}
        craftTasksByObjective[sourceTask.craftObjectiveKey] = crafts
      end
      crafts[#crafts + 1] = sourceTask
    elseif type(sourceTask) == "table" and sourceTask.kind == "craftReagent"
      and type(sourceTask.parentRouteKey) == "string" then
      local reagents = craftReagentsByParent[sourceTask.parentRouteKey]
      if not reagents then
        reagents = {}
        craftReagentsByParent[sourceTask.parentRouteKey] = reagents
      end
      reagents[#reagents + 1] = sourceTask
    end
  end
  local function estimateCraftSourcePlans(
      objectiveTask, from, estimateTravelTime, reportWork)
    local function yieldWork(detail)
      if type(reportWork) == "function" then return reportWork(detail) end
      return continueWork()
    end
    local plans = {}
    if type(objectiveTask.routeKey) ~= "string" then return plans, true end
    local craftTasks = craftTasksByObjective[objectiveTask.routeKey] or {}
    for craftIndex, craftTask in ipairs(craftTasks) do
      if not yieldWork(string.format(
          "checking craft alternative %d/%d", craftIndex, #craftTasks)) then
        return nil, false
      end
      local reagents = {}
      local sourceReagents = craftReagentsByParent[craftTask.routeKey] or {}
      for reagentIndex, reagentTask in ipairs(sourceReagents) do
        if not yieldWork(string.format(
            "collecting craft reagents %d/%d", reagentIndex, #sourceReagents)) then
          return nil, false
        end
        reagents[#reagents + 1] = reagentTask
      end
      local current, travelTotal, activityTotal = from, 0, 0
      local firstPoint, steps
      local reagentsReachable = true
      steps = {}
      while #reagents > 0 do
        local selectedIndex, selectedPlan, selectedTask
        for index, reagentTask in ipairs(reagents) do
          if not yieldWork(string.format(
              "estimating reagent %d/%d", index, #reagents)) then
            return nil, false
          end
          local estimateTask = {}
          for key, value in pairs(reagentTask) do estimateTask[key] = value end
          estimateTask.itemSourceItemID = estimateTask.itemSourceItemID
            or estimateTask.objectiveItemID
          local candidatePoints, keepGoing =
            cachedItemCandidatePoints(reagentTask, reportWork)
          if keepGoing == false then return nil, false end
          local plan, planKeepGoing =
            ToDo.RouteOrdering.EstimateItemCompletionPlan(
            estimateTask, current, estimateTravelTime, activityPlayerLevel,
            candidatePoints, includeActivityTime, reportWork or continueWork)
          if planKeepGoing == false then return nil, false end
          if plan and (not selectedPlan
            or plan.totalSeconds < selectedPlan.totalSeconds) then
            selectedIndex, selectedPlan, selectedTask = index, plan, reagentTask
          end
        end
        if not selectedPlan then
          reagentsReachable = false
          break
        end
        table.remove(reagents, selectedIndex)
        travelTotal = travelTotal + selectedPlan.travelSeconds
        activityTotal = activityTotal + selectedPlan.activitySeconds
        firstPoint = firstPoint or selectedPlan.point
        for _, sourceStep in ipairs(selectedPlan.steps or {}) do
          if not yieldWork("assembling craft steps") then return nil, false end
          local step = {}
          for key, value in pairs(sourceStep) do step[key] = value end
          step.label = selectedTask.objectiveText
          steps[#steps + 1] = step
        end
        local lastStep = selectedPlan.steps
          and selectedPlan.steps[#selectedPlan.steps]
        current = lastStep and lastStep.point or selectedPlan.point or current
      end
      local stationPoint, stationTravel, keepGoing =
        TaskListOrdering.EstimateTaskPoint(
        craftTask, current, estimateTravelTime,
        function()
          return yieldWork("estimating crafting station")
        end, true,
          function(_, point, seconds)
            return seconds + completionTaskSeconds(craftTask, point)
          end)
      if reagentsReachable and keepGoing
        and (craftTask.noLocation == true or HasWorldPoint(stationPoint))
        and Number(stationTravel) and stationTravel >= 0
        and stationTravel < UNREACHABLE_TRAVEL_TIME then
        firstPoint = firstPoint or stationPoint
        travelTotal = travelTotal + stationTravel
        local craftActivity = completionTaskSeconds(craftTask, stationPoint)
        activityTotal = activityTotal + craftActivity
        steps[#steps + 1] = {
          category = "crafting",
          point = stationPoint,
          count = tonumber(craftTask.craftOutputCount),
          label = craftTask.objectiveText,
        }
        plans[#plans + 1] = {
          category = "crafting",
          title = craftTask.objectiveText,
          point = firstPoint,
          travelSeconds = travelTotal,
          activitySeconds = activityTotal,
          totalSeconds = travelTotal + activityTotal,
          steps = steps,
          craftRouteKey = craftTask.routeKey,
        }
      end
    end
    return plans, true
  end
  local function itemCompletionPlan(
      task, from, estimateTravelTime, reportWork, travelOnly)
    local candidatePoints, keepGoing =
      cachedItemCandidatePoints(task, reportWork)
    if keepGoing == false then return nil, false end
    local direct, directKeepGoing =
      ToDo.RouteOrdering.EstimateItemCompletionPlan(
      task, from, estimateTravelTime, activityPlayerLevel,
      candidatePoints, not travelOnly and includeActivityTime,
      reportWork or continueWork)
    if directKeepGoing == false then return nil, false end
    local options = direct and direct.options or {}
    if travelOnly then
      if #options == 0 then return nil, true end
      table.sort(options, function(left, right)
        if left.travelSeconds ~= right.travelSeconds then
          return left.travelSeconds < right.travelSeconds
        end
        return tostring(left.category) < tostring(right.category)
      end)
      for index, option in ipairs(options) do
        option.planned = index == 1
      end
      local best = options[1]
      best.options = options
      return best, true
    end
    local craftPlans
    craftPlans, keepGoing = estimateCraftSourcePlans(
      task, from, estimateTravelTime, reportWork)
    if keepGoing == false then return nil, false end
    for _, plan in ipairs(craftPlans) do
      if type(reportWork) == "function" then
        if not reportWork("comparing craft alternatives") then return nil, false end
      elseif not continueWork() then
        return nil, false
      end
      options[#options + 1] = plan
    end
    if #options == 0 then return nil, true end
    table.sort(options, function(left, right)
      if left.totalSeconds ~= right.totalSeconds then
        return left.totalSeconds < right.totalSeconds
      end
      return tostring(left.category) < tostring(right.category)
    end)
    for index, option in ipairs(options) do
      option.planned = index == 1
    end
    local best = options[1]
    best.options = options
    return best, true
  end
  local function questTaskIsStarted(task)
    if type(task) ~= "table" then return false end
    return (task.kind == "objective" or task.kind == "turnin")
      and task.futureUntilAccepted ~= true
      and task.futureQuestStage ~= true
  end
  local function calculateQuestCompletion(group, questKey)
    local current = origin
    local total = 0
    local firstTask, firstPoint, firstTravelSeconds
    local pickups, objectives, turnIns = {}, {}, {}
    local started = false
    for _, task in ipairs(group) do
      if questTaskIsStarted(task) then started = true end
      if task.kind == "availableQuest" then
        pickups[#pickups + 1] = task
      elseif task.kind == "turnin" then
        turnIns[#turnIns + 1] = task
      else
        objectives[#objectives + 1] = task
      end
    end
    local function visit(task, point, seconds)
      if not point or not Number(seconds) or seconds < 0
        or seconds >= UNREACHABLE_TRAVEL_TIME then
        return false
      end
      total = total + seconds + completionTaskSeconds(task, point)
      if not firstTask then
        firstTask, firstPoint, firstTravelSeconds = task, point, seconds
      end
      current = point
      return true
    end
    local function visitNearest(taskList)
      local selectedIndex, selectedPoint, selectedSeconds
      for index, task in ipairs(taskList) do
        progressDetail = string.format(
          "quest %s: checking candidate %d of %d",
          tostring(questKey), index, #taskList)
        local point, seconds, keepGoing =
          TaskListOrdering.EstimateTaskPoint(
            task, current, travelTime, continueWork, true)
        if not keepGoing then
          completionCancelled = true
          return false
        end
        if not selectedPoint or seconds < selectedSeconds then
          selectedIndex, selectedPoint, selectedSeconds = index, point, seconds
        end
      end
      if not selectedIndex then return true end
      local selectedTask = taskList[selectedIndex]
      table.remove(taskList, selectedIndex)
      return visit(selectedTask, selectedPoint, selectedSeconds)
    end
    local includesPickup = not started and #pickups > 0
    if includesPickup and not visitNearest(pickups) then
      return nil
    end
    while #objectives > 0 do
      if not visitNearest(objectives) then return nil end
    end
    for _, task in ipairs(turnIns) do
      progressDetail = "quest " .. tostring(questKey) .. ": estimating hand-in"
      local point, seconds, keepGoing =
        TaskListOrdering.EstimateTaskPoint(
          task, current, travelTime, continueWork, true)
      if not keepGoing then
        completionCancelled = true
        return nil
      end
      if not visit(task, point, seconds) then return nil end
    end
    local route
    if firstTask and firstTask.noLocation ~= true and HasWorldPoint(firstPoint)
      and Number(firstTravelSeconds) and firstTravelSeconds >= 0
      and firstTravelSeconds < UNREACHABLE_TRAVEL_TIME
      and Number(total) and total >= 0 and total < UNREACHABLE_TRAVEL_TIME then
      route = {
        firstPoint = firstPoint,
        remainingSeconds = math.max(0, total - firstTravelSeconds),
        lastPoint = current,
      }
    end
    return total, route
  end
  local completionGroups = {}
  local cachedCompletionCache = type(nearestOptions) == "table"
    and nearestOptions.completionCache or nil
  local cachedCompletionByQuest = type(cachedCompletionCache) == "table"
    and type(cachedCompletionCache.completionByQuest) == "table"
    and cachedCompletionCache.completionByQuest or nil
  local cachedCompletionRoutes = type(cachedCompletionCache) == "table"
    and type(cachedCompletionCache.completionRoutes) == "table"
    and cachedCompletionCache.completionRoutes or nil
  local cachedOriginMatches = type(cachedCompletionCache) == "table"
    and type(ToDo.SameTaskListOrigin) == "function"
    and ToDo.SameTaskListOrigin(cachedCompletionCache.origin, origin)
  local skipQuestCompletion = isLevelOrdering or isTravelOnlyOrdering
    or ordering == "zonePlan"
    or isTravelOrdering and type(nearestOptions) == "table"
      and nearestOptions.skipQuestCompletion == true
  if skipQuestCompletion then
    completionByQuest = cachedCompletionByQuest or completionByQuest
    completionRoutes = cachedCompletionRoutes or completionRoutes
  else
    for _, task in ipairs(sourceTasks) do
      if type(task) == "table" and not taskIsComplete(task) then
        local key = taskQuestKey(task)
        if key then
          completionGroups[key] = completionGroups[key] or {}
          completionGroups[key][#completionGroups[key] + 1] = task
        end
      end
    end
    local completionGroupCount = 0
    for _ in pairs(completionGroups) do
      completionGroupCount = completionGroupCount + 1
    end
    local cacheProgressDetail
    if cachedOriginMatches then
      cacheProgressDetail = "reusing cached quest completion estimates"
    elseif cachedCompletionRoutes and HasWorldPoint(origin) then
      cacheProgressDetail = "reusing quest routes and refreshing their start legs"
    end
    setProgress("quest-time-estimates", 0, completionGroupCount, cacheProgressDetail)
    local completedGroups = 0
    for key, group in pairs(completionGroups) do
      local cachedSeconds = cachedCompletionByQuest and cachedCompletionByQuest[key]
      local cachedRoute = cachedCompletionRoutes and cachedCompletionRoutes[key]
      if cachedOriginMatches and cachedSeconds ~= nil then
        completionByQuest[key] = cachedSeconds
        completionRoutes[key] = cachedRoute
      elseif type(cachedRoute) == "table" and HasWorldPoint(origin)
        and Number(cachedRoute.remainingSeconds)
        and cachedRoute.remainingSeconds >= 0
        and cachedRoute.remainingSeconds < UNREACHABLE_TRAVEL_TIME
        and HasWorldPoint(cachedRoute.firstPoint) then
        progressDetail = "quest " .. tostring(key) .. ": refreshing cached route start leg"
        local _, seconds, keepGoing = TaskListOrdering.EstimateTaskPoint(
          { point = cachedRoute.firstPoint }, origin, travelTime, continueWork)
        if not keepGoing then return nil, "cancelled" end
        completionByQuest[key] = Number(seconds) and seconds >= 0
          and seconds < UNREACHABLE_TRAVEL_TIME
          and (seconds + cachedRoute.remainingSeconds) or math.huge
        completionRoutes[key] = cachedRoute
      else
        progressDetail = "quest " .. tostring(key) .. ": estimating remaining route"
        local seconds, route = calculateQuestCompletion(group, key)
        completionByQuest[key] = seconds or math.huge
        completionRoutes[key] = route
        if completionCancelled then return nil, "cancelled" end
      end
      completedGroups = completedGroups + 1
      setProgress("quest-time-estimates", completedGroups, completionGroupCount,
        (cachedOriginMatches and cachedSeconds ~= nil and "reused quest "
          or cachedRoute and "updated cached quest "
          or "finished quest ") .. tostring(key))
    end
  end
  local chainCompletionByQuest
  if ordering == "chain" then
    local chainError
    chainCompletionByQuest, chainError =
      TaskListOrdering.BuildQuestChainCompletionEstimates(
        sourceTasks, travelTime, completionByQuest, completionRoutes,
        continueWork, function(completed, total, detail)
          setProgress("quest-chain-estimates", completed, total, detail)
        end)
    if not chainCompletionByQuest then return nil, chainError end
  end
  if type(nearestOptions) == "table"
    and nearestOptions.completionOnly == true then
    return {}, nil, completionByQuest, completionRoutes
  end
  local function copyEntry(task, sourceIndex, from, candidateWork)
    local startedAt = metricNow()
    local candidatePointChecks = 0
    local entryMetrics = type(performanceMetrics) == "table" and {
      travelCalls = 0,
      travelTimeMs = 0,
      maxTravelCallMs = 0,
      itemPlanMs = 0,
      pointDiagnostics = {},
    } or nil
    local estimateTravelTime = travelTime
    if type(travelTime) == "function"
      and HasWorldPoint(from) and HasWorldPoint(origin)
      and from.c == origin.c and from.x == origin.x and from.y == origin.y then
      local playerOrigin = origin
      local nearbyRadius = ToDo.TravelTimeModel.NEARBY_PLAYER_STRAIGHT_WALK_YARDS
      local nearbyRadiusSquared = nearbyRadius * nearbyRadius
      estimateTravelTime = function(fromPoint, toPoint)
        if fromPoint == playerOrigin and HasWorldPoint(toPoint)
          and toPoint.c == playerOrigin.c then
          local dx, dy = toPoint.x - playerOrigin.x, toPoint.y - playerOrigin.y
          if dx * dx + dy * dy <= nearbyRadiusSquared then
            return travelTime(fromPoint, toPoint, playerOrigin)
          end
        end
        return travelTime(fromPoint, toPoint)
      end
    end
    if entryMetrics and type(travelTime) == "function" then
      local unmeasuredEstimateTravelTime = estimateTravelTime
      estimateTravelTime = function(fromPoint, toPoint)
        local callStartedAt = metricNow()
        local seconds = unmeasuredEstimateTravelTime(fromPoint, toPoint)
        if Number(callStartedAt) then
          local callElapsed = math.max(0, metricNow() - callStartedAt)
          entryMetrics.travelCalls = entryMetrics.travelCalls + 1
          entryMetrics.travelTimeMs = entryMetrics.travelTimeMs + callElapsed
          performanceMetrics.travelCalls = (performanceMetrics.travelCalls or 0) + 1
          performanceMetrics.travelTimeMs =
            (performanceMetrics.travelTimeMs or 0) + callElapsed
          if not Number(performanceMetrics.maxTravelCallMs)
            or callElapsed > performanceMetrics.maxTravelCallMs then
            performanceMetrics.maxTravelCallMs = callElapsed
            performanceMetrics.maxTravelCallSourceIndex = sourceIndex
            performanceMetrics.maxTravelCallRouteKey = task.routeKey
            performanceMetrics.maxTravelCallQuestID = task.questID
          end
          if callElapsed > entryMetrics.maxTravelCallMs then
            entryMetrics.maxTravelCallMs = callElapsed
          end
        end
        return seconds
      end
    end
    local questKey = taskQuestKey(task)
    local questCompletionSeconds = completionByQuest[questKey]
    local hasQuestCompletion = Number(questCompletionSeconds)
      and questCompletionSeconds >= 0
      and questCompletionSeconds < UNREACHABLE_TRAVEL_TIME
    local precomputedLocations = type(nearestOptions) == "table"
      and nearestOptions.precomputedTaskLocations
    local cachedLocation = type(precomputedLocations) == "table"
      and precomputedLocations[task]
    local reuseCachedLocation = isCompletionOrdering and hasQuestCompletion
      and type(cachedLocation) == "table"
      and (task.noLocation == true or HasWorldPoint(cachedLocation.point))
    local estimateTask = task
    if reuseCachedLocation then
      incrementMetric("reusedTaskLocations")
      if task.noLocation ~= true then
        estimateTask = { point = cachedLocation.point }
      end
    end
    local function scoreCandidate(_, point, travelSeconds)
      return travelSeconds + completionTaskSeconds(task, point)
    end
    local function yieldCandidateWork(detail)
      if type(candidateWork) == "function" then
        return candidateWork(detail)
      end
      return continueWork()
    end
    local selectedSourcePlan
    if isTravelOrdering and Number(tonumber(task.itemSourceItemID))
      and type(ToDo.RouteOrdering.EstimateItemCompletionPlan) == "function" then
      local itemPlanStartedAt = entryMetrics and metricNow()
      local keepGoing
      selectedSourcePlan, keepGoing =
        itemCompletionPlan(task, from, estimateTravelTime, yieldCandidateWork,
          isTravelOnlyOrdering)
      if not keepGoing then return nil, false end
      if entryMetrics and Number(itemPlanStartedAt) then
        entryMetrics.itemPlanMs = math.max(0, metricNow() - itemPlanStartedAt)
      end
    end
      local selectedPoint, seconds, keepGoing, pointScore
      if selectedSourcePlan then
        selectedPoint = selectedSourcePlan.point
        seconds = selectedSourcePlan.travelSeconds
        pointScore = selectedSourcePlan.totalSeconds
        keepGoing = true
      else
        selectedPoint, seconds, keepGoing, pointScore =
          TaskListOrdering.EstimateTaskPoint(
        estimateTask, from, estimateTravelTime, function()
          candidatePointChecks = candidatePointChecks + 1
          return yieldCandidateWork(string.format(
            "checking candidate point %d", candidatePointChecks))
        end, isTravelOrdering,
        ordering == "nearest" and scoreCandidate or nil,
        entryMetrics and entryMetrics.pointDiagnostics or nil)
      end
    local entryElapsed = entryMetrics and Number(startedAt)
      and math.max(0, metricNow() - startedAt) or nil
    addMetricElapsed("candidateScoringMs", startedAt)
    incrementMetric("scoredEntries")
    incrementMetric("candidatePointChecks", candidatePointChecks)
    if type(performanceMetrics) == "table" and Number(entryElapsed)
      and (not Number(performanceMetrics.slowestCandidateEstimateMs)
        or entryElapsed > performanceMetrics.slowestCandidateEstimateMs) then
      performanceMetrics.slowestCandidateEstimateMs = entryElapsed
      performanceMetrics.slowestCandidateSourceIndex = sourceIndex
      performanceMetrics.slowestCandidateRouteKey = task.routeKey
      performanceMetrics.slowestCandidateQuestID = task.questID
      performanceMetrics.slowestCandidatePointChecks = candidatePointChecks
      performanceMetrics.slowestCandidateRawPoints =
        entryMetrics.pointDiagnostics.rawCandidatePointCount or 0
      performanceMetrics.slowestCandidateRepresentativePoints =
        entryMetrics.pointDiagnostics.representativePointCount or 0
      performanceMetrics.slowestCandidateClusterMs =
        entryMetrics.pointDiagnostics.clusterMs or 0
      performanceMetrics.slowestCandidateItemPlanMs = entryMetrics.itemPlanMs
      performanceMetrics.slowestCandidateTravelCalls = entryMetrics.travelCalls
      performanceMetrics.slowestCandidateTravelTimeMs = entryMetrics.travelTimeMs
      performanceMetrics.slowestCandidateMaxTravelCallMs =
        entryMetrics.maxTravelCallMs
    end
    if not keepGoing then return nil, false end
    local copy = ToDo.RouteSourceCache.CloneRoute(task)
    copy.point = selectedPoint
    copy._taskListSourceTask = task
    copy._taskListSourceIndex = sourceIndex
    copy._taskListTravelTime = travelTime
    if selectedSourcePlan then
      copy.nearestSourcePlan = selectedSourcePlan
      copy.estimatedTaskSeconds = selectedSourcePlan.activitySeconds
    end
    if nearestBlockedTasks[task] then
      copy.nearestBlocked = true
    end
    if Number(questCompletionSeconds) and questCompletionSeconds >= 0
      and questCompletionSeconds < UNREACHABLE_TRAVEL_TIME then
      copy.estimatedQuestCompletionSeconds = questCompletionSeconds
    end
    local questChainCompletionSeconds = chainCompletionByQuest
      and chainCompletionByQuest[questKey]
    if Number(questChainCompletionSeconds) and questChainCompletionSeconds >= 0
      and questChainCompletionSeconds < UNREACHABLE_TRAVEL_TIME then
      copy.estimatedQuestChainCompletionSeconds = questChainCompletionSeconds
    end
    local localTotal = isTravelOrdering and Number(pointScore)
      and pointScore >= 0 and pointScore
      or Number(seconds) and seconds >= 0
        and seconds + taskSeconds(task) or seconds
    local totalSeconds = ordering == "time"
      and (completionByQuest[taskQuestKey(task)] or localTotal)
      or ordering == "chain"
        and (questChainCompletionSeconds or localTotal)
      or localTotal
    if ordering ~= "path" and Number(seconds) and seconds >= 0 then
      copy.estimatedTravelSeconds = selectedSourcePlan
        and selectedSourcePlan.travelSeconds or seconds
      copy.estimatedTotalSeconds = totalSeconds
    end
    return {
      task = copy,
      distance = seconds or math.huge,
      total = totalSeconds or math.huge,
      sourceIndex = sourceIndex,
    }, true
  end
  local estimateOnlyTask = type(nearestOptions) == "table"
    and nearestOptions.estimateOnlyTask
  if type(estimateOnlyTask) == "table" then
    for sourceIndex, task in ipairs(sourceTasks) do
      if task == estimateOnlyTask then
        local candidate, keepGoing = copyEntry(task, sourceIndex, origin)
        if not keepGoing then return nil, "cancelled" end
        return { candidate.task }, nil, completionByQuest, completionRoutes
      end
    end
    return nil, "The task to estimate is not in the canonical task records."
  end
  if ToDo.RouteSettings.TaskOrderProfileID(ordering) then
    local routeKeys = type(nearestOptions) == "table"
      and nearestOptions.taskOrderKeys
    if type(routeKeys) ~= "table" then
      return nil, "The baked task order is unavailable."
    end
    local rankByRouteKey = {}
    for index, routeKey in ipairs(routeKeys) do
      rankByRouteKey[routeKey] = index
    end
    local orderedRows = {}
    for sourceIndex, task in ipairs(sourceTasks) do
      local rank = type(task) == "table"
        and rankByRouteKey[task.routeKey]
      if rank and not taskAlreadySatisfied(task) then
        local row = ToDo.RouteSourceCache.CloneRoute(task)
        row._taskListSourceTask = task
        row._taskListSourceIndex = sourceIndex
        row._bakedTaskOrderRank = rank
        orderedRows[#orderedRows + 1] = row
      end
    end
    table.sort(orderedRows, function(first, second)
      if first._bakedTaskOrderRank ~= second._bakedTaskOrderRank then
        return first._bakedTaskOrderRank < second._bakedTaskOrderRank
      end
      return first._taskListSourceIndex < second._taskListSourceIndex
    end)
    for _, row in ipairs(orderedRows) do row._bakedTaskOrderRank = nil end
    return orderedRows, nil, completionByQuest, completionRoutes
  end
  if ordering == "zonePlan" then
    local ordered, orderError = TaskListOrdering.SortTaskListByZonePlan(
      sourceTasks,
      type(nearestOptions) == "table" and       nearestOptions.zonePlanActions,
      taskAlreadySatisfied,
      continueWork,
      nearestOptions.zonePlanActionsByArea,
      nearestOptions.currentZonePlanAreaKey)
    if not ordered then return nil, orderError end
    for index, projection in ipairs(ordered) do
      local sourceTask = projection._taskListSourceTask
      local point = ToDo.TaskListEstimates.GetCurrent(sourceTask, "point")
      if HasWorldPoint(point) then
        projection.point = point
      else
        local resolved, keepGoing = copyEntry(
          sourceTask, projection._taskListSourceIndex, origin)
        if not keepGoing then return nil, "cancelled" end
        local rank = projection._taskListZonePlanRank
        resolved.task._taskListZonePlanRank =
          ValidZonePlanRank(rank) and rank or nil
        projection = resolved.task
      end
      ordered[index] = projection
    end
    return ordered, nil, completionByQuest, completionRoutes
  end
  if ordering == "path" or isTravelOrdering or isCompletionOrdering
    or isLevelOrdering then
    local dependencyGraphStartedAt = metricNow()
    local dependencyGraph = TaskListOrdering.BuildTaskDependencyGraph(
      orderingTasks, taskAlreadySatisfied)
    addMetricElapsed("dependencyGraphMs", dependencyGraphStartedAt)
    local remaining = dependencyGraph.entries
    local totalTaskCount = #remaining
    if type(performanceMetrics) == "table" then
      performanceMetrics.dependencyNodes = #remaining
    end
    setProgress("task-ordering", 0, totalTaskCount, nil)
    if ordering == "path" then
      local orderedRouteKeys = {}
      local current = origin
      while #remaining > 0 do
        local selectedIndex, selectedEntry
        for index, entry in ipairs(remaining) do
          progressDetail = string.format("scanning candidate %d of %d",
            index, #remaining)
          if not continueWork() then return nil, "cancelled" end
          local ready = true
          for _, key in ipairs(entry.dependencies) do
            if not orderedRouteKeys[key] then
              ready = false
              break
            end
          end
          if ready then
            local candidate, keepGoing =
              copyEntry(entry.task, entry.sourceIndex, current)
            if not keepGoing then return nil, "cancelled" end
            local candidateRank = candidate.distance
            local selectedRank = selectedEntry and selectedEntry.distance
            if not selectedEntry or candidateRank < selectedRank
              or candidateRank == selectedRank
                and candidate.sourceIndex < selectedEntry.sourceIndex then
              selectedIndex, selectedEntry = index, candidate
            end
          end
        end
        if not selectedIndex then
          return nil, "The task list contains tasks with unsatisfied ordering prerequisites."
        end
        remaining[selectedIndex] = remaining[#remaining]
        remaining[#remaining] = nil
        entries[#entries + 1] = selectedEntry
        if selectedEntry.task.routeKey then
          orderedRouteKeys[selectedEntry.task.routeKey] = true
        end
        current = selectedEntry.task.point or current
        setProgress("task-ordering", #entries, totalTaskCount, nil)
      end
    else
      local heap, dependentsByRouteKey, dependencyCounts = {}, {}, {}
      local function candidateBefore(first, second)
        incrementMetric("heapComparisons")
        if isLevelOrdering then
          local firstLevel = tonumber(first.task.questLevel)
          local secondLevel = tonumber(second.task.questLevel)
          firstLevel = Number(firstLevel) and firstLevel >= 0
            and firstLevel or math.huge
          secondLevel = Number(secondLevel) and secondLevel >= 0
            and secondLevel or math.huge
          if firstLevel ~= secondLevel then return firstLevel < secondLevel end
          if first.distance ~= second.distance then
            return first.distance < second.distance
          end
          return first.sourceIndex < second.sourceIndex
        end
        local useTotalRank = ordering == "nearest" or isCompletionOrdering
        local firstRank = useTotalRank and first.total or first.distance
        local secondRank = useTotalRank and second.total or second.distance
        if firstRank ~= secondRank then return firstRank < secondRank end
        return first.sourceIndex < second.sourceIndex
      end
      local function heapPush(candidate)
        local index = #heap + 1
        while index > 1 do
          local parent = math.floor(index / 2)
          if not candidateBefore(candidate, heap[parent]) then break end
          heap[index] = heap[parent]
          index = parent
        end
        heap[index] = candidate
      end
      local function heapPop()
        if #heap == 0 then return nil end
        local first = heap[1]
        local last = table.remove(heap)
        if #heap > 0 then
          local index = 1
          while index * 2 <= #heap do
            local child = index * 2
            if child + 1 <= #heap
              and candidateBefore(heap[child + 1], heap[child]) then
              child = child + 1
            end
            if not candidateBefore(heap[child], last) then break end
            heap[index] = heap[child]
            index = child
          end
          heap[index] = last
        end
        return first
      end
      local function taskProgressIdentity(task)
        task = type(task) == "table" and task or {}
        local points = type(task.routeCandidates) == "table"
          and task.routeCandidates or task.points
        return string.format(
          "quest=%s route=%s kind=%s item=%s points=%d",
          tostring(task.questID or "-"), tostring(task.routeKey or "-"),
          tostring(task.kind or "-"),
          tostring(task.itemSourceItemID or task.objectiveItemID or "-"),
          type(points) == "table" and #points or 0)
      end
      local function queueReadyEntry(entry)
        local taskIdentity = string.format(
          "estimating task %d of %d; %s",
          entry.sourceIndex, #sourceTasks, taskProgressIdentity(entry.task))
        progressDetail = taskIdentity
        local function candidateWork(detail)
          if type(detail) == "string" and detail ~= "" then
            progressDetail = taskIdentity .. "; " .. detail
          end
          return continueWork()
        end
        local candidate, keepGoing =
          copyEntry(entry.task, entry.sourceIndex, origin, candidateWork)
        if not keepGoing then return false end
        local heapStartedAt = metricNow()
        heapPush(candidate)
        addMetricElapsed("heapMs", heapStartedAt)
        incrementMetric("heapPushes")
        return true
      end
      local dependencyIndexStartedAt = metricNow()
      local dependencyIndexWork = 0
      local function continueDependencyIndex()
        dependencyIndexWork = dependencyIndexWork + 1
        if dependencyIndexWork % 128 ~= 0 then return true end
        return continueWork(true)
      end
      for _, entry in ipairs(remaining) do
        if not continueDependencyIndex() then return nil, "cancelled" end
        dependencyCounts[entry] = #entry.dependencies
        for _, key in ipairs(entry.dependencies) do
          incrementMetric("dependencyLinks")
          dependentsByRouteKey[key] = dependentsByRouteKey[key] or {}
          dependentsByRouteKey[key][#dependentsByRouteKey[key] + 1] = entry
          if not continueDependencyIndex() then return nil, "cancelled" end
        end
      end
      addMetricElapsed("dependencyIndexMs", dependencyIndexStartedAt)
      for _, entry in ipairs(remaining) do
        if dependencyCounts[entry] == 0 and not queueReadyEntry(entry) then
          return nil, "cancelled"
        end
      end
      local orderedRouteKeys = {}
      while #heap > 0 do
        local heapStartedAt = metricNow()
        local selectedEntry = heapPop()
        addMetricElapsed("heapMs", heapStartedAt)
        incrementMetric("heapPops")
        entries[#entries + 1] = selectedEntry
        local routeKey = selectedEntry.task.routeKey
        if type(routeKey) == "string" and not orderedRouteKeys[routeKey] then
          orderedRouteKeys[routeKey] = true
          for _, dependent in ipairs(dependentsByRouteKey[routeKey] or {}) do
            dependencyCounts[dependent] = dependencyCounts[dependent] - 1
            if dependencyCounts[dependent] == 0
              and not queueReadyEntry(dependent) then
              return nil, "cancelled"
            end
          end
        end
        setProgress("task-ordering", #entries, totalTaskCount, nil)
      end
      if #entries ~= totalTaskCount then
        return nil, "The task list contains tasks with unsatisfied ordering prerequisites."
      end
    end
  else
    for index, task in ipairs(sourceTasks) do
      if type(task) == "table" and not taskAlreadySatisfied(task) then
        local entry, keepGoing = copyEntry(task, index, origin)
        if not keepGoing then return nil, "cancelled" end
        entries[#entries + 1] = entry
      end
    end
    table.sort(entries, function(first, second)
      local firstRank, secondRank
      if isLevelOrdering then
        local firstLevel = tonumber(first.task.questLevel)
        local secondLevel = tonumber(second.task.questLevel)
        firstRank = Number(firstLevel) and firstLevel >= 0 and firstLevel or math.huge
        secondRank = Number(secondLevel) and secondLevel >= 0
          and secondLevel or math.huge
      else
        firstRank = isCompletionOrdering and first.total or first.distance
        secondRank = isCompletionOrdering and second.total or second.distance
      end
      if firstRank ~= secondRank then return firstRank < secondRank end
      if isLevelOrdering and first.distance ~= second.distance then
        return first.distance < second.distance
      end
      return first.sourceIndex < second.sourceIndex
    end)
  end
  local ordered = {}
  for _, entry in ipairs(entries) do ordered[#ordered + 1] = entry.task end
  if includeCompletedRows then
    for sourceIndex, task in ipairs(sourceTasks) do
      if type(task) == "table" and taskIsComplete(task) then
        local copy = ToDo.RouteSourceCache.CloneRoute(task)
        copy._taskListSourceTask = task
        copy._taskListSourceIndex = sourceIndex
        local questKey = taskQuestKey(task)
        local questCompletionSeconds = completionByQuest[questKey]
        local chainCompletionSeconds = chainCompletionByQuest
          and chainCompletionByQuest[questKey]
        local rank = ordering == "time"
          and questCompletionSeconds or chainCompletionSeconds
        local validRank = Number(rank) and rank >= 0
          and rank < UNREACHABLE_TRAVEL_TIME
        if validRank then
          copy.estimatedTotalSeconds = rank
          if ordering == "time" then
            copy.estimatedQuestCompletionSeconds = rank
          else
            copy.estimatedQuestChainCompletionSeconds = rank
          end
        end
        TaskListOrdering.InsertCompletedTaskListRow(
          ordered, copy, sourceIndex, rank)
      end
    end
  end
  return ordered, nil, completionByQuest, completionRoutes
end

TaskListOrdering.CommitTaskListOrder = function(ordered, sourceTasks)
  if type(ordered) ~= "table" or type(sourceTasks) ~= "table" then
    return nil, "The task order or canonical task records are unavailable."
  end

  local sourceIndexByTask, sourceByRouteKey = {}, {}
  for index, task in ipairs(sourceTasks) do
    if type(task) == "table" then
      sourceIndexByTask[task] = index
      if type(task.routeKey) == "string" then
        sourceByRouteKey[task.routeKey] = task
      end
    end
  end

  local orderedTasks, projections = {}, {}
  for _, projection in ipairs(ordered) do
    local sourceTask = type(projection) == "table"
      and projection._taskListSourceTask
    if not sourceIndexByTask[sourceTask] then
      local sourceIndex = type(projection) == "table"
        and tonumber(projection._taskListSourceIndex)
      sourceTask = sourceIndex and sourceTasks[sourceIndex]
    end
    if not sourceIndexByTask[sourceTask] and type(projection) == "table"
      and type(projection.routeKey) == "string" then
      sourceTask = sourceByRouteKey[projection.routeKey]
    end
    if not sourceIndexByTask[sourceTask] then
      return nil, "An ordered task does not belong to the canonical task records."
    end
    orderedTasks[#orderedTasks + 1] = sourceTask
    projections[#projections + 1] = projection
  end

  local derivedFields = {
    point = true,
    nearestSourcePlan = true,
    nearestBlocked = true,
    estimatedTaskSeconds = true,
    estimatedQuestCompletionSeconds = true,
    estimatedQuestChainCompletionSeconds = true,
    estimatedTravelSeconds = true,
    estimatedTotalSeconds = true,
  }
  for index, task in ipairs(orderedTasks) do
    local projection = projections[index]
    local rank = projection._taskListZonePlanRank
    task._taskListZonePlanRank = ValidZonePlanRank(rank) and rank or nil
    local estimate = { _taskListSourceIndex = sourceIndexByTask[task] }
    local estimateFields = { "_taskListSourceIndex" }
    for field in pairs(derivedFields) do estimate[field] = projection[field] end
    for field in pairs(derivedFields) do estimateFields[#estimateFields + 1] = field end
    ToDo.TaskListEstimates.Replace(task, estimate, estimateFields)
  end
  return orderedTasks
end

TaskListOrdering.BuildQuestChainCompletionEstimates = function(
    tasks, travelTime, completionByQuest, completionRoutes,
    continueWork, reportProgress)
  if type(tasks) ~= "table" or type(travelTime) ~= "function"
    or type(completionByQuest) ~= "table"
    or type(completionRoutes) ~= "table" then
    return nil, "Quest-chain completion inputs are unavailable."
  end
  local function validDuration(seconds)
    return Number(seconds) and seconds >= 0
      and seconds < UNREACHABLE_TRAVEL_TIME
  end
  local nextQuestByQuest = {}
  for _, task in ipairs(tasks) do
    if type(task) == "table" and task.kind == "availableQuest"
      and task.futureQuestStage == true then
      local questID = tonumber(task.questID)
      local predecessorID = tonumber(task.questChainPredecessorID)
      local questKey = questID and tostring(questID)
      local predecessorKey = predecessorID and tostring(predecessorID)
      if questKey and predecessorKey and questKey ~= predecessorKey
        and completionByQuest[questKey] ~= nil
        and completionByQuest[predecessorKey] ~= nil then
        nextQuestByQuest[predecessorKey] = questKey
      end
    end
  end

  local linkCount = 0
  for _ in pairs(nextQuestByQuest) do linkCount = linkCount + 1 end
  local linkSecondsByQuest = {}
  if linkCount > 0 and type(reportProgress) == "function" then
    reportProgress(0, linkCount, nil)
  end
  local completedLinks = 0
  for predecessorKey, questKey in pairs(nextQuestByQuest) do
    if type(continueWork) == "function" and not continueWork() then
      return nil, "cancelled"
    end
    local predecessorRoute = completionRoutes[predecessorKey]
    local cachedLinks = type(predecessorRoute) == "table"
      and predecessorRoute.nextQuestTravelSecondsByQuest
    local travelSeconds
    if type(cachedLinks) == "table" then
      travelSeconds = cachedLinks[questKey]
    end
    if travelSeconds ~= false and not validDuration(travelSeconds) then
      local questRoute = completionRoutes[questKey]
      if type(predecessorRoute) == "table"
        and HasWorldPoint(predecessorRoute.lastPoint)
        and type(questRoute) == "table"
        and HasWorldPoint(questRoute.firstPoint) then
        local _, estimatedSeconds, keepGoing = TaskListOrdering.EstimateTaskPoint(
          { point = questRoute.firstPoint }, predecessorRoute.lastPoint,
          travelTime, function()
            return type(continueWork) ~= "function" or continueWork()
          end)
        if not keepGoing then return nil, "cancelled" end
        if validDuration(estimatedSeconds) then
          travelSeconds = estimatedSeconds
        else
          travelSeconds = false
        end
        if type(predecessorRoute) == "table" then
          predecessorRoute.nextQuestTravelSecondsByQuest =
            predecessorRoute.nextQuestTravelSecondsByQuest or {}
          predecessorRoute.nextQuestTravelSecondsByQuest[questKey] = travelSeconds
        end
      else
        travelSeconds = false
      end
    end
    if validDuration(travelSeconds) then
      linkSecondsByQuest[predecessorKey] = travelSeconds
    end
    completedLinks = completedLinks + 1
    if type(reportProgress) == "function" then
      reportProgress(completedLinks, linkCount,
        "estimated travel to quest " .. questKey)
    end
  end

  local tailByQuest, visiting = {}, {}
  local function chainTailSeconds(questKey)
    if tailByQuest[questKey] ~= nil then return tailByQuest[questKey] end
    if visiting[questKey] then return math.huge end
    visiting[questKey] = true
    local route = completionRoutes[questKey]
    local tail = math.huge
    if type(route) == "table" and validDuration(route.remainingSeconds) then
      local nextQuestKey = nextQuestByQuest[questKey]
      if not nextQuestKey then
        tail = route.remainingSeconds
      elseif HasWorldPoint(route.lastPoint) then
        local childTail = chainTailSeconds(nextQuestKey)
        local linkSeconds = linkSecondsByQuest[questKey]
        if validDuration(linkSeconds) and validDuration(childTail) then
          tail = route.remainingSeconds + linkSeconds + childTail
          if not validDuration(tail) then tail = math.huge end
        end
      end
    end
    visiting[questKey] = nil
    tailByQuest[questKey] = tail
    return tail
  end

  local chainCompletionByQuest = {}
  for questKey, seconds in pairs(completionByQuest) do
    chainCompletionByQuest[questKey] = seconds
    if nextQuestByQuest[questKey] then
      local route = completionRoutes[questKey]
      local tail = chainTailSeconds(questKey)
      if type(route) == "table" and validDuration(seconds)
        and validDuration(route.remainingSeconds) and validDuration(tail) then
        local startLeg = math.max(0, seconds - route.remainingSeconds)
        chainCompletionByQuest[questKey] = startLeg + tail
      else
        chainCompletionByQuest[questKey] = math.huge
      end
    end
  end
  return chainCompletionByQuest
end
TaskListOrdering.PartitionUnmappedRows = function(groups, routeStops)
  local routeKeys, afterRouteKey, visibleGroups = {}, {}, {}
  for _, step in ipairs(routeStops or {}) do
    if type(step.routeKey) == "string" then routeKeys[step.routeKey] = true end
  end
  for _, group in ipairs(groups or {}) do
    local visibleItems = {}
    for _, item in ipairs(group.items or {}) do
      local task = item.task
      local routeKey = type(task) == "table" and task.afterRouteKey
      if type(routeKey) == "string" and routeKeys[routeKey] then
        afterRouteKey[routeKey] = afterRouteKey[routeKey] or {}
        afterRouteKey[routeKey][#afterRouteKey[routeKey] + 1] = item
      else
        visibleItems[#visibleItems + 1] = item
      end
    end
    if #visibleItems > 0 then
      visibleGroups[#visibleGroups + 1] = {
        title = group.title,
        items = visibleItems,
        unplanned = group.unplanned,
      }
    end
  end
  return afterRouteKey, visibleGroups
end

return TaskListOrdering
