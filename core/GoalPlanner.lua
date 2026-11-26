local _, ToDo = ...
ToDo = ToDo or {}

local GoalPlanner = {}
ToDo.GoalPlanner = GoalPlanner
-- Task grouping chains stops this close together into one area sweep.
GoalPlanner.DEFAULT_AREA_SWEEP_YARDS = 200
GoalPlanner.OBJECTIVE_CLUSTER_LEVEL_GAP = 5
local GoalActionModel = ToDo.GoalActionModel
local GoalActionProvider = ToDo.GoalActionProvider
local GoalActionCost = ToDo.GoalActionCost
local GoalSearchOrder = ToDo.GoalSearchOrder
local INELIGIBLE_ACTION = {}

local function heapPush(heap, node)
  local index = #heap + 1
  while index > 1 do
    local parent = math.floor(index / 2)
    local parentNode = heap[parent]
    if parentNode.priority < node.priority
      or parentNode.priority == node.priority
        and (parentNode.cost < node.cost
          or parentNode.cost == node.cost
            and parentNode.queueOrder < node.queueOrder) then
      break
    end
    heap[index] = parentNode
    index = parent
  end
  heap[index] = node
end

local function heapPop(heap)
  local first = heap[1]
  local last = table.remove(heap)
  if #heap > 0 then
    local index = 1
    while true do
      local left, right = index * 2, index * 2 + 1
      if left > #heap then break end
      local child = left
      if right <= #heap then
        local leftNode, rightNode = heap[left], heap[right]
        if rightNode.priority < leftNode.priority
          or rightNode.priority == leftNode.priority
            and (rightNode.cost < leftNode.cost
              or rightNode.cost == leftNode.cost
                and rightNode.queueOrder < leftNode.queueOrder) then
          child = right
        end
      end
      local childNode = heap[child]
      if last.priority < childNode.priority
        or last.priority == childNode.priority
          and (last.cost < childNode.cost
            or last.cost == childNode.cost
              and last.queueOrder < childNode.queueOrder) then
        break
      end
      heap[index] = childNode
      index = child
    end
    heap[index] = last
  end
  return first
end

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function isInsideDungeon(context, stop)
  return stop.dungeonRegionKey ~= nil
end

local function taskDurationCurve(context, stop)
  local curve = context.curves[stop]
  if curve then return curve end
  if curve == false then return nil, context.curveErrors[stop] end
  local projection = ToDo.QuestXPProjection
  if type(projection) ~= "table"
    or type(projection.EstimateTaskSecondsByPlayerLevel) ~= "function" then
    return nil
  end
  local estimateError
  curve, estimateError =
    projection.EstimateTaskSecondsByPlayerLevel(stop,
      isInsideDungeon(context, stop))
  local minimum = math.huge
  for _, seconds in pairs(type(curve) == "table" and curve or {}) do
    if number(seconds) and seconds >= 0 then
      minimum = math.min(minimum, seconds)
    end
  end
  if type(curve) == "table" and minimum == math.huge then
    estimateError = "The task-duration curve contains no usable level estimates."
  end
  if type(curve) ~= "table" or minimum == math.huge then
    context.curves[stop] = false
    context.curveErrors[stop] = estimateError
    return nil, estimateError
  end
  context.curves[stop] = curve
  context.minimums[stop] = minimum
  return curve
end

local function durationStop(context, stop, point)
  if type(point) ~= "table" or stop.point == point or stop.displayPointBorrowed then
    return stop
  end
  local projection = ToDo.QuestXPProjection
  local instant = stop.objectiveTaskType == "collect"
    and type(projection) == "table"
    and type(projection.IsInstantItemSource) == "function"
    and projection.IsInstantItemSource(point)
  local targetID = tonumber(point.recordID)
    or (stop.objectiveTaskType == "collect" and tonumber(point.dropNPCID))
  local key = instant and "instant" or targetID and ("mob:" .. targetID) or "other"
  local variants = context.variants[stop]
  if not variants then
    variants = {}
    context.variants[stop] = variants
  end
  if not variants[key] then
    local resolved = {}
    for field, value in pairs(stop) do resolved[field] = value end
    resolved.point = point
    variants[key] = resolved
  end
  return variants[key]
end

local function taskSecondsForState(context, stop, playerLevel, point)
  local level = tonumber(playerLevel)
  if not number(level) or level < 1 or level > 60
    or level ~= math.floor(level) then
    return tonumber(stop.estimatedTaskSeconds) or 0
  end
  local curve, estimateError = taskDurationCurve(context, durationStop(context, stop, point))
  if not curve then return nil, estimateError end
  local seconds = curve[level]
  if not number(seconds) or seconds < 0 then
    return nil, "The task-duration curve has no estimate for player level "
      .. tostring(level) .. "."
  end
  return seconds
end

local function hasInstantItemSource(stop)
  local projection = ToDo.QuestXPProjection
  if stop.objectiveTaskType ~= "collect" or type(projection) ~= "table"
    or type(projection.IsInstantItemSource) ~= "function" then
    return false
  end
  if projection.IsInstantItemSource(stop.point) then return true end
  for _, point in ipairs(stop.points or {}) do
    if projection.IsInstantItemSource(point) then return true end
  end
  return false
end

local function hasUnresolvedMobSource(stop)
  local point = stop.point
  local hasPoint = type(point) == "table" and number(point.c)
    and number(point.x) and number(point.y)
  return not hasPoint and not stop.displayPointBorrowed and stop.noLocation ~= true
    and type(stop.mobXPTargets) == "table" and #stop.mobXPTargets > 0
end

local function minimumTaskSeconds(context, stop)
  if hasInstantItemSource(stop) or stop.heldItemCompletes == true then return 0 end
  if context.boundMinimums[stop] ~= nil then return context.boundMinimums[stop] end
  local function include(candidate, minimum)
    local curve, estimateError = taskDurationCurve(context, candidate)
    if curve then return math.min(minimum, context.minimums[candidate]) end
    if estimateError then return nil, estimateError end
    return math.min(minimum, tonumber(candidate.estimatedTaskSeconds) or 0)
  end
  local minimum, estimateError = include(stop, math.huge)
  if minimum == nil then return nil, estimateError end
  if hasUnresolvedMobSource(stop) then
    -- Include an unmatched source as well as every mob: a resolver can select
    -- an unclassified point, whose fallback may be cheaper than any known mob.
    local candidates = { { recordID = -1 } }
    for _, target in ipairs(stop.mobXPTargets) do
      if type(target) == "table" and tonumber(target.npcID) then
        candidates[#candidates + 1] = { recordID = tonumber(target.npcID) }
      end
    end
    for _, point in ipairs(candidates) do
      minimum, estimateError = include(durationStop(context, stop, point), minimum)
      if minimum == nil then return nil, estimateError end
    end
  end
  context.boundMinimums[stop] = minimum
  return minimum
end

local function createTaskDurationEstimator(route)
  local context = {
    route = route,
    curves = setmetatable({}, { __mode = "k" }),
    curveErrors = setmetatable({}, { __mode = "k" }),
    minimums = setmetatable({}, { __mode = "k" }),
    boundMinimums = setmetatable({}, { __mode = "k" }),
    variants = setmetatable({}, { __mode = "k" }),
  }
  context.forState = function(stop, playerLevel, point)
    return taskSecondsForState(context, stop, playerLevel, point)
  end
  context.minimum = function(stop)
    return minimumTaskSeconds(context, stop)
  end
  return context
end

local function goalQuestID(goal)
  return goal.type == ToDo.GoalModel.TYPE_QUEST and tonumber(goal.target)
end

local function hasLevelGoal(plan, evaluation)
  for index, goal in ipairs(plan.goals or {}) do
    local result = evaluation.goals[index]
    if goal.type == ToDo.GoalModel.TYPE_LEVEL
      and not (result and result.complete) then
      return true
    end
  end
  return false
end

local function addDependencies(selected, stopsByKey, stop)
  for _, key in ipairs(stop.requiredStopKeys or {}) do
    local dependency = stopsByKey[key]
    if dependency and not selected[dependency] then
      selected[dependency] = true
      addDependencies(selected, stopsByKey, dependency)
    end
  end
end

function GoalPlanner.HasLevelGoal(plan, evaluation)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  evaluation = evaluation or ToDo.GoalModel.EvaluatePlan(plan, {})
  return hasLevelGoal(plan, evaluation)
end

function GoalPlanner.FilterStops(stops, plan, state, relevantQuestIDs)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  local minimumQuestXPLevel = ToDo.RouteConstraints.MinimumQuestLevel(plan, state)
  if minimumQuestXPLevel ~= nil then
    local minimumFiltered = {}
    for _, stop in ipairs(stops or {}) do
      if stop.kind ~= "availableQuest" then
        minimumFiltered[#minimumFiltered + 1] = stop
      else
        local questLevel = tonumber(stop.questXPLevel) or tonumber(stop.questLevel)
        if questLevel ~= nil and questLevel >= minimumQuestXPLevel then
          minimumFiltered[#minimumFiltered + 1] = stop
        end
      end
    end
    stops = minimumFiltered
  end
  local evaluation = ToDo.GoalModel.EvaluatePlan(plan, state)
  if not evaluation.active then return stops or {}, evaluation end
  if evaluation.complete then return {}, evaluation end

  local availableStages = {}
  for _, stop in ipairs(stops or {}) do
    if stop.futureQuestStage and tonumber(stop.plannedForAvailableQuestID) then
      availableStages[tonumber(stop.plannedForAvailableQuestID)] = true
    end
  end

  local selected, stopsByKey = {}, {}
  for _, stop in ipairs(stops or {}) do
    if type(stop.routeKey) == "string" then stopsByKey[stop.routeKey] = stop end
  end
  for index, goal in ipairs(plan.goals) do
    local status = evaluation.goals[index]
    if not (status and status.complete) then
      for _, stop in ipairs(stops or {}) do
        local matches = false
        if goal.type == ToDo.GoalModel.TYPE_LEVEL then
          matches = stop.kind == "turnin"
            or stop.kind == "objective" and type(stop.mobXPTargets) == "table"
              and #stop.mobXPTargets > 0
            or stop.kind == "availableQuest"
              and availableStages[tonumber(stop.questID)] == true
        elseif goal.type == ToDo.GoalModel.TYPE_QUEST then
          local questID = goalQuestID(goal)
          local stopQuestID = tonumber(stop.questID)
          local plannedQuestID = tonumber(stop.plannedForAvailableQuestID)
          if type(relevantQuestIDs) == "table" then
            matches = stopQuestID ~= nil and relevantQuestIDs[stopQuestID] == true
              or plannedQuestID ~= nil and relevantQuestIDs[plannedQuestID] == true
          else
            matches = questID ~= nil and (stopQuestID == questID
              or plannedQuestID == questID)
          end
          if not matches and type(state) == "table"
            and type(state.activeQuests) == "table" then
            matches = stopQuestID ~= nil and state.activeQuests[stopQuestID] ~= nil
          end
        elseif goal.type == ToDo.GoalModel.TYPE_BOOKS then
          matches = stop.kind == "bookPickup" or stop.kind == "bookTurnIn"
        end
        if matches then selected[stop] = true end
      end
    end
  end

  -- addDependencies inserts into selected, so expand from a fixed root list.
  local roots = {}
  for _, stop in ipairs(stops or {}) do
    if selected[stop] then roots[#roots + 1] = stop end
  end
  for _, stop in ipairs(roots) do addDependencies(selected, stopsByKey, stop) end
  local filtered = {}
  for _, stop in ipairs(stops or {}) do
    if selected[stop] then filtered[#filtered + 1] = stop end
  end
  return filtered, evaluation
end

function GoalPlanner.FilterStopsByPlanningHorizon(stops, plan, realPlayerLevel)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  local maximumQuestLevel, levelError =
    ToDo.GoalModel.PlanningLevelCeiling(plan, realPlayerLevel)
  if not maximumQuestLevel then return nil, nil, levelError end
  local minimumQuestXPLevel = ToDo.RouteConstraints.MinimumQuestLevel(
    { minimumQuestXPPercent = plan.minimumQuestXPPercent }, realPlayerLevel)

  local filtered, excluded = {}, {}
  local outsideByQuest, kept, reasons = {}, {}, {}
  for _, stop in ipairs(stops or {}) do
    local questStage = stop.kind == "availableQuest"
      or stop.kind == "objective" or stop.kind == "turnin"
    local dangerLevel = tonumber(stop.questDangerLevel or stop.dangerLevel)
    if stop.kind == "dungeonEntry"
      or not questStage and stop.questLevel == nil and dangerLevel == nil then
      kept[stop] = true
    else
      local questLevel = tonumber(stop.questLevel)
      local planningLevel = questLevel
      if dangerLevel and (not questStage or questLevel)
        and dangerLevel > (questLevel or 0) then
        planningLevel = dangerLevel
      end
      local withinWindow = ToDo.RouteConstraints.WithinPlanningWindow(planningLevel, maximumQuestLevel)
      -- Questie normally supplies the level from its XP record. If that
      -- record is missing, the quest's regular level is the best available
      -- input for the level-based XP threshold; the reward remains unknown.
      local questXPLevel = tonumber(stop.questXPLevel) or questLevel
      local belowMinimumXP = stop.kind == "availableQuest"
        and minimumQuestXPLevel ~= nil
        and (questXPLevel == nil or questXPLevel < minimumQuestXPLevel)
      if belowMinimumXP then withinWindow = false end
      if withinWindow == nil then
        reasons[stop] = "The quest level is unavailable for the planning window."
      elseif not withinWindow then
        reasons[stop] = belowMinimumXP and questXPLevel == nil
          and "Quest XP level is unknown; excluded by the minimum XP threshold."
          or belowMinimumXP and string.format(
            "Quest XP level %d is below the minimum XP threshold (through level %d).",
            questXPLevel, minimumQuestXPLevel)
          or planningLevel ~= questLevel
          and string.format(
            "Danger level %d (quest level %s) is beyond the planning window (through %d).",
            planningLevel, tostring(questLevel or "none"), maximumQuestLevel)
          or string.format(
            "Quest level %d is beyond the planning window (through %d).",
            questLevel, maximumQuestLevel)
        local questKey = tostring(stop.questID or stop)
        outsideByQuest[questKey] = outsideByQuest[questKey] or {}
        table.insert(outsideByQuest[questKey], stop)
      else
        kept[stop] = true
      end
    end
  end
  -- A quest beyond the window stays when a kept stop requires one of its
  -- stops, e.g. a high-level chain predecessor of an in-window quest.
  local outsideByKey = {}
  for _, group in pairs(outsideByQuest) do
    for _, stop in ipairs(group) do
      if stop.routeKey then outsideByKey[stop.routeKey] = group end
    end
  end
  local pending = {}
  for stop in pairs(kept) do pending[#pending + 1] = stop end
  while #pending > 0 do
    local stop = table.remove(pending)
    for _, key in ipairs(stop.requiredStopKeys or {}) do
      local group = outsideByKey[key]
      if group and not kept[group[1]] then
        for _, member in ipairs(group) do
          kept[member] = true
          pending[#pending + 1] = member
        end
      end
    end
  end
  for _, stop in ipairs(stops or {}) do
    if kept[stop] then
      filtered[#filtered + 1] = stop
    elseif reasons[stop] then
      excluded[#excluded + 1] = { stop = stop, reason = reasons[stop] }
    end
  end
  return filtered, excluded, maximumQuestLevel
end

local function copyRouteMetadata(route, count)
  local result = {}
  for key, value in pairs(route) do
    if type(key) ~= "number" then result[key] = value end
  end
  for index = 1, count do result[index] = route[index] end
  return result
end

local function updateRouteTotals(route, xpFinalState)
  local travelSeconds, taskSeconds = 0, 0
  local questXP, mobXP = 0, 0
  local hasTravel, hasTask = true, true
  for _, stop in ipairs(route) do
    if number(stop.estimatedTravelSeconds) and stop.estimatedTravelSeconds >= 0 then
      travelSeconds = travelSeconds + stop.estimatedTravelSeconds
    else
      hasTravel = false
    end
    if number(stop.estimatedTaskSeconds) and stop.estimatedTaskSeconds >= 0 then
      taskSeconds = taskSeconds + stop.estimatedTaskSeconds
    else
      hasTask = false
    end
    if number(stop.projectedXP) then
      if stop.kind == "objective" then mobXP = mobXP + stop.projectedXP
      else questXP = questXP + stop.projectedXP end
    end
  end
  route.estimatedTravelSeconds = hasTravel and travelSeconds or nil
  route.estimatedTaskSeconds = hasTask and taskSeconds or nil
  route.estimatedTotalSeconds = hasTravel and hasTask and travelSeconds + taskSeconds or nil
  local projection = ToDo.QuestXPProjection
  if type(projection) == "table" and type(projection.EstimateTaskSeconds) == "function" then
    local _, approximateCount = projection.EstimateTaskSeconds(route, false)
    route.approximateTaskCounts = approximateCount
  else
    route.approximateTaskCounts = nil
  end
  route.projectedQuestXP = questXP
  route.projectedMobXP = mobXP
  route.projectedRouteXP = questXP + mobXP
  route.projectedPlayerLevelAfter = xpFinalState and xpFinalState.level
    or route[#route] and route[#route].projectedPlayerLevelAfter
  route.xpPerEstimatedHour = number(route.estimatedTotalSeconds)
      and route.estimatedTotalSeconds > 0
    and route.projectedRouteXP * 3600 / route.estimatedTotalSeconds or nil
end

GoalPlanner.ApplyStop = GoalActionModel.ApplyStop

local function isDone(done, index)
  local bitValue = 2 ^ ((index - 1) % 8)
  local byte = string.byte(done, math.floor((index - 1) / 8) + 1)
  return byte ~= nil and byte % (bitValue * 2) >= bitValue
end

local function markDone(done, index)
  local byteIndex = math.floor((index - 1) / 8) + 1
  local bitValue = 2 ^ ((index - 1) % 8)
  local byte = string.byte(done, byteIndex) or 0
  if byte % (bitValue * 2) >= bitValue then return done end
  local prefix = string.sub(done, 1, byteIndex - 1)
  if #prefix < byteIndex - 1 then
    prefix = prefix .. string.rep("\0", byteIndex - 1 - #prefix)
  end
  return prefix .. string.char(byte + bitValue) .. string.sub(done, byteIndex + 1)
end

local function candidateDone(done, route, index)
  return isDone(done, index)
end

local function allTasksDone(done, route, requiredTaskCount)
  for index = 1, requiredTaskCount do
    local stop = route[index]
    if stop.goalOptional ~= true and not isDone(done, index) then return false end
  end
  return true
end

local function searchStateKey(done, availabilityKey,
    state, xpState, pointKey, hearthstoneUsed, inventoryKey, objectivesKey, reservationKey)
  local xpLevel = xpState and xpState.level or ""
  local xp = xpState and xpState.xp or ""
  local books = tonumber(state.booksHandedIn) or ""
  return tostring(#done) .. ":" .. done .. "|"
    .. tostring(availabilityKey or "")
    .. "|" .. tostring(state.level) .. "|" .. tostring(xpLevel) .. "|"
    .. tostring(xp) .. "|" .. tostring(books) .. "|" .. pointKey
    .. "|" .. tostring(hearthstoneUsed == true)
    .. "|" .. inventoryKey .. "|" .. objectivesKey .. "|" .. reservationKey
end

local function questAvailabilityChanged(before, after)
  return before.level ~= after.level
    or before.activeQuests ~= after.activeQuests
    or before.completedQuests ~= after.completedQuests
    or before.knownSpells ~= after.knownSpells
    or before.knownRecipes ~= after.knownRecipes
    or before.reputation ~= after.reputation
    or before.professions ~= after.professions
    or before.skills ~= after.skills
end

local function hasRoutePoint(point)
  return type(point) == "table" and number(point.c)
    and number(point.x) and number(point.y)
end

local function routeStopPoints(stop)
  if type(stop.points) == "table" and #stop.points > 0 then return stop.points end
  return hasRoutePoint(stop.point) and { stop.point } or {}
end

local function objectiveClusterLevelAllowed(stop, playerLevel)
  local questLevel, level = tonumber(stop.questLevel), tonumber(playerLevel)
  return not questLevel or not level
    or questLevel <= level + GoalPlanner.OBJECTIVE_CLUSTER_LEVEL_GAP
end

local function stopWithPoint(stop, point)
  if not hasRoutePoint(point) or stop.point == point then return stop end
  local resolved = {}
  for key, value in pairs(stop) do resolved[key] = value end
  resolved.point = point
  if resolved.targetName == nil and point.targetName ~= nil then
    resolved.targetName = point.targetName
  end
  return resolved
end

local function previewStop(stop)
  local summary = {}
  for _, key in ipairs({
    "routeKey", "kind", "questID", "questTitle", "questLevel", "taskLevel",
    "requiredPlayerLevel", "objectiveText", "objectiveTaskType",
    "objectiveItemID", "objectiveRequired", "bookItemID", "bookName",
    "bookQuestID", "questObjectiveTexts", "targetName", "name",
    "estimatedTaskSeconds", "futureQuestStage", "futureUntilAccepted", "futureTurnIn",
  }) do
    if stop[key] ~= nil then summary[key] = stop[key] end
  end
  if type(stop.point) == "table" then
    summary.point = {
      c = stop.point.c,
      x = stop.point.x,
      y = stop.point.y,
    }
  end
  if stop.noLocation then
    summary.noLocation = true
  elseif not hasRoutePoint(stop.point) then
    summary.locationUnavailable = true
  end
  return summary
end

local function previewPath(node, searchEvent)
  local path, cursor = {}, node.path
  while cursor do
    if searchEvent then
      path[#path + 1] = {
        routeKey = cursor.stop.routeKey,
        task = cursor.stop.questTitle or cursor.stop.objectiveText
          or cursor.stop.name or cursor.stop.routeKey,
        hearthstone = cursor.hearthstone == true,
        estimatedTravelSeconds = cursor.travelSeconds,
        estimatedTaskSeconds = cursor.taskSeconds,
        point = not cursor.stop.noLocation and hasRoutePoint(cursor.stop.point)
          and { c = cursor.stop.point.c, x = cursor.stop.point.x, y = cursor.stop.point.y } or nil,
        noLocation = cursor.stop.noLocation == true,
      }
    else
      path[#path + 1] = {
        routeKey = cursor.stop.routeKey,
        hearthstone = cursor.hearthstone == true,
        stop = previewStop(cursor.stop),
        estimatedTravelSeconds = cursor.travelSeconds,
        estimatedTaskSeconds = cursor.taskSeconds,
        travelEstimateError = cursor.travelEstimateError,
      }
    end
    cursor = cursor.previous
  end
  for index = 1, math.floor(#path / 2) do
    local opposite = #path - index + 1
    path[index], path[opposite] = path[opposite], path[index]
  end
  return path
end

local function searchMapLocations(stops, first)
  local tasks = {}
  for index = first or 1, #stops do
    local stop = stops[index]
    local points, seen = {}, {}
    local function add(point)
      if not hasRoutePoint(point) then return end
      local key = tostring(point.c) .. ":" .. tostring(point.x) .. ":" .. tostring(point.y)
      if seen[key] then
        if seen[key].targetName == nil then seen[key].targetName = point.targetName end
        return
      end
      local compact = { c = point.c, x = point.x, y = point.y,
        targetName = point.targetName }
      seen[key] = compact
      points[#points + 1] = compact
    end
    if not stop.noLocation then
      add(stop.point)
      for _, point in ipairs(type(stop.points) == "table" and stop.points or {}) do add(point) end
    end
    tasks[#tasks + 1] = { routeKey = stop.routeKey,
      task = stop.questTitle or stop.objectiveText or stop.name or stop.routeKey or stop.kind,
      kind = stop.kind, questID = stop.questID, objectiveText = stop.objectiveText,
      targetName = stop.targetName, progressText = stop.progressText,
      points = points, noLocation = stop.noLocation == true }
  end
  return tasks
end

local BLOCKED_TASK_REASONS = {
  dependencyIncomplete = "waits for %s",
  missingDependency = "needs %s, which is not a planned task",
  levelBlocked = "requires level %s",
  questLogFull = "quest log is full (%s quests)",
  questLogReserved = "would fill the last of %s quest-log slots another pickup needs",
  questUnavailable = "quest %s is not available",
  itemsMissing = "needs item %s",
  craftNotNeeded = "item %s is already held or its objective is done",
  pairedTurnInPending = "paired hand-in %s must come first",
  simulationFailed = "simulation failed: %s",
  noBranch = "eligible but produced no branch: %s",
}
local DEAD_END_SUMMARY_TASKS = 5

function GoalPlanner.FormatBlockedTask(entry)
  local pattern = BLOCKED_TASK_REASONS[entry.reason]
  local reason = pattern and string.format(pattern, tostring(entry.detail or "?"))
    or tostring(entry.reason)
  return string.format("%s [%s]: %s", tostring(entry.task),
    tostring(entry.routeKey), reason)
end

-- A dead end means no remaining task has a modelled way forward. That is a
-- planner/data defect, so the search fails with every remaining task's reason.
-- Tasks waiting only on another remaining task are listed after root causes.
local function explainDeadEnd(node, route, plan, context, eligibility, transitionError)
  local blocked, reasonCounts = {}, {}
  eligibility.done = node.done
  eligibility.captureActions = false
  eligibility.gatesOnly = nil
  for index, stop in ipairs(route) do
    if not candidateDone(node.done, route, index) then
      local action, actionError, reason, detail =
        GoalActionProvider.GetApplicableAction(stop, index, node, plan,
          context, eligibility)
      if action then
        reason, detail = "noBranch", transitionError or "no travel estimate"
      elseif actionError then
        reason, detail = "simulationFailed", actionError
      end
      reason = reason or "notApplicable"
      reasonCounts[reason] = (reasonCounts[reason] or 0) + 1
      blocked[#blocked + 1] = {
        index = index, routeKey = stop.routeKey, kind = stop.kind,
        questID = stop.questID, reason = reason, detail = detail,
        task = stop.questTitle or stop.objectiveText or stop.name
          or stop.routeKey or stop.kind,
      }
    end
  end
  table.sort(blocked, function(left, right)
    local leftRoot = left.reason ~= "dependencyIncomplete"
    if leftRoot ~= (right.reason ~= "dependencyIncomplete") then return leftRoot end
    return left.index < right.index
  end)
  local counts = {}
  for reason, count in pairs(reasonCounts) do
    counts[#counts + 1] = reason .. "=" .. count
  end
  table.sort(counts)
  local examples = {}
  for position = 1, math.min(DEAD_END_SUMMARY_TASKS, #blocked) do
    examples[#examples + 1] = GoalPlanner.FormatBlockedTask(blocked[position])
  end
  local lastRouteKey = node.lastStop and node.lastStop.routeKey
  return {
    depth = node.depth,
    level = node.state.level,
    lastRouteKey = lastRouteKey,
    blockedTasks = blocked,
    reasonCounts = reasonCounts,
    message = string.format(
      "Goal search dead end after %d step(s) (level %s, last %s): %d remaining task(s) cannot be done (%s). %s",
      node.depth, tostring(node.state.level), tostring(lastRouteKey or "start"),
      #blocked, table.concat(counts, ", "), table.concat(examples, "; ")),
  }
end

function GoalPlanner.SearchRoute(route, plan, state, origin, travelTime, options)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  options = type(options) == "table" and options or {}
  local requireAllTasks = options.requireAllTasks == true
  local searchAlgorithm = options.searchAlgorithm or "depthFirst"
  local searchOrder = options.searchOrder or "nearest"
  local nearestActionFirst = requireAllTasks and searchOrder ~= "input"
  local readyQuestDelayPenaltyWeight = options.readyQuestDelayPenaltyWeight
  if readyQuestDelayPenaltyWeight == nil then readyQuestDelayPenaltyWeight = 0 end
  local searchTimingClock = type(options.searchTimingClock) == "function"
    and options.searchTimingClock or nil
  local searchTimingActive = false
  local candidateOrderingSeconds, candidateSortSeconds = 0, 0
  local searchElapsedSeconds
  local getXPGrindAction = type(options.getXPGrindAction) == "function"
    and options.getXPGrindAction or nil
  if type(GoalActionModel) ~= "table"
    or type(GoalActionProvider) ~= "table"
    or type(GoalActionCost) ~= "table"
    or type(GoalSearchOrder) ~= "table" then
    return nil, { status = "missingModule" },
      "Goal planning action modules are unavailable."
  end
  local candidatePreview = options.candidatePreview == true
  local captureSearchTree = options.captureSearchTree == true
  local seedWithGreedy = options.seedWithGreedy == true
  local searchTreeLimit = 1000
  if searchAlgorithm ~= "depthFirst" and searchAlgorithm ~= "aStar"
    and searchAlgorithm ~= "dijkstra" then
    return nil, { status = "invalidInput" },
      "Goal search algorithm must be depthFirst, aStar, or dijkstra."
  end
  if searchAlgorithm ~= "depthFirst"
    and (not requireAllTasks or candidatePreview) then
    return nil, { status = "invalidInput" },
      "A* and Dijkstra ordering are only available for all-task searches."
  end
  if searchOrder ~= "nearest" and searchOrder ~= "input" then
    return nil, { status = "invalidInput" },
      "Goal search candidate order must be nearest or input."
  end
  if options.candidateOrder ~= nil
    and options.candidateOrder ~= "nearest"
    and options.candidateOrder ~= "questCompletion"
    and options.candidateOrder ~= "lookahead"
    and options.candidateOrder ~= "hotspot" then
    return nil, { status = "invalidInput" },
      "Goal candidate order must be nearest, questCompletion, lookahead, or hotspot."
  end
  if not number(readyQuestDelayPenaltyWeight)
    or readyQuestDelayPenaltyWeight < 0 or readyQuestDelayPenaltyWeight > 1 then
    return nil, { status = "invalidInput" },
      "The ready-quest delay penalty must be between 0 and 1."
  end
  local bestFirstSearch = searchAlgorithm == "aStar" or searchAlgorithm == "dijkstra"
  local candidatePreviewPrefix = options.candidatePreviewPrefix or {}
  if candidatePreview and type(candidatePreviewPrefix) ~= "table" then
    return nil, { status = "invalidInput" },
      "Goal candidate preview prefix must be a list."
  end
  if candidatePreview then
    for index, choice in ipairs(candidatePreviewPrefix) do
      if type(choice) ~= "table" or type(choice.routeKey) ~= "string"
        or choice.routeKey == "" or type(choice.hearthstone) ~= "boolean" then
        return nil, { status = "invalidInput" },
          "Goal candidate preview choice " .. tostring(index) .. " is invalid."
      end
    end
  end
  local evaluation = ToDo.GoalModel.EvaluatePlan(plan, state)
  local maxExpansions = tonumber(options.maxExpansions)
  local expansionBudget = maxExpansions
  local seedMaxExpansions = tonumber(options.seedMaxExpansions)
  local maxDepth = options.maxDepth ~= nil and tonumber(options.maxDepth) or nil
  local partialEveryDepth = options.partialEveryDepth ~= nil
    and tonumber(options.partialEveryDepth) or nil
  local rankingTravelWeight = options.rankingTravelWeight == nil and 1
    or tonumber(options.rankingTravelWeight)
  -- "replace": nearby-stop clusters replace their individual actions.
  -- "objectives": only objective stops are combined into radius-bounded clusters.
  -- "off" disables area sweeps, not mandatory pickup/hand-in pairs.
  -- The addon setting defaults to "replace".
  local taskGrouping = options.taskGrouping == nil and "off" or options.taskGrouping
  local areaSweepYards = options.areaSweepYards == nil
    and GoalPlanner.DEFAULT_AREA_SWEEP_YARDS or tonumber(options.areaSweepYards)
  local levelEvaluations = #plan.goals == 1
    and plan.goals[1].type == ToDo.GoalModel.TYPE_LEVEL and {} or nil
  local function evaluateNode(state)
    if not levelEvaluations then return ToDo.GoalModel.EvaluatePlan(plan, state) end
    -- Keep unavailable levels separate. XP within a level does not affect completion.
    local availability = state.captureAvailability
    local level = not (type(availability) == "table" and availability.level == false)
      and tonumber(state.level)
    local key = number(level) and level or false
    local cached = levelEvaluations[key]
    if cached then return cached end
    local result = ToDo.GoalModel.EvaluatePlan(plan, state)
    levelEvaluations[key] = result
    return result
  end
  local maxMemoizedStates = tonumber(options.maxMemoizedStates) or 50000
  local maxQueuedStates = tonumber(options.maxQueuedStates) or maxMemoizedStates
  if not evaluation.active and not requireAllTasks then
    return nil, { status = "inactive" }, "No active goal plan was supplied."
  end
  if evaluation.complete and not requireAllTasks then
    local empty = copyRouteMetadata(type(route) == "table" and route or {}, 0)
    return empty, {
      status = "alreadyComplete",
      candidateCount = 0,
      expandedStates = 0,
      exact = true,
    }
  end
  if type(state) ~= "table" or state.simulationReady ~= true then
    return nil, { status = "invalidState" },
      "Goal-directed search requires a successfully hydrated character state."
  end
  if type(route) ~= "table" or type(travelTime) ~= "function"
    or type(origin) ~= "table" then
    return nil, { status = "invalidInput" },
      "Goal-directed search requires route tasks, an origin, and a travel-time model."
  end
  if options.maxExpansions ~= nil and (not number(maxExpansions)
    or maxExpansions < 1 or maxExpansions ~= math.floor(maxExpansions)) then
    return nil, { status = "invalidBounds" },
      "The goal search expansion limit must be a positive integer."
  end
  if options.seedMaxExpansions ~= nil and (not number(seedMaxExpansions)
    or seedMaxExpansions < 1 or seedMaxExpansions ~= math.floor(seedMaxExpansions)) then
    return nil, { status = "invalidBounds" },
      "The greedy-seed expansion limit must be a positive integer."
  end
  if options.maxDepth ~= nil and (not number(maxDepth) or maxDepth < 1
      or maxDepth ~= math.floor(maxDepth)) then
    return nil, { status = "invalidBounds" },
      "The goal search depth limit must be a positive integer."
  end
  if options.partialEveryDepth ~= nil and (not number(partialEveryDepth)
      or partialEveryDepth < 1 or partialEveryDepth ~= math.floor(partialEveryDepth)) then
    return nil, { status = "invalidBounds" },
      "The partial-route interval must be a positive integer."
  end
  if not number(rankingTravelWeight) or rankingTravelWeight <= 0 then
    return nil, { status = "invalidBounds" },
      "The candidate travel weight must be a positive number."
  end
  if taskGrouping ~= "replace" and taskGrouping ~= "objectives"
    and taskGrouping ~= "off" then
    return nil, { status = "invalidInput" },
      "Task grouping must be replace, objectives, or off."
  end
  if not number(areaSweepYards) or areaSweepYards <= 0 then
    return nil, { status = "invalidBounds" },
      "The area sweep size must be a positive number of yards."
  end
  if options.hotspotRadiusYards ~= nil
    and (not number(tonumber(options.hotspotRadiusYards))
      or tonumber(options.hotspotRadiusYards) <= 0) then
    return nil, { status = "invalidBounds" },
      "The hotspot radius must be a positive number of yards."
  end
  if options.hotspotPenaltySeconds ~= nil
    and (not number(tonumber(options.hotspotPenaltySeconds))
      or tonumber(options.hotspotPenaltySeconds) < 0) then
    return nil, { status = "invalidBounds" },
      "The hotspot penalty must not be negative."
  end
  if options.maxMemoizedStates ~= nil and (not number(maxMemoizedStates)
      or maxMemoizedStates < 1 or maxMemoizedStates ~= math.floor(maxMemoizedStates)) then
    return nil, { status = "invalidBounds" },
      "The goal search memoization limit must be a positive integer."
  end
  if options.maxQueuedStates ~= nil and (not number(maxQueuedStates)
      or maxQueuedStates < 1 or maxQueuedStates ~= math.floor(maxQueuedStates)) then
    return nil, { status = "invalidBounds" },
      "The goal search queue limit must be a positive integer."
  end
  local preparationError, regions
  route, preparationError, regions = ToDo.DungeonTravel.Prepare(route)
  if not route then return nil, { status = "invalidInput" }, preparationError end
  local potentialStops = options.potentialStops
  if type(potentialStops) == "table" then
    potentialStops, preparationError = ToDo.DungeonTravel.Prepare(potentialStops, regions)
    if not potentialStops then return nil, { status = "invalidInput" }, preparationError end
  end
  origin = ToDo.DungeonTravel.Origin(origin, regions, route)
  travelTime = ToDo.DungeonTravel.Wrap(travelTime)
  route = copyRouteMetadata(route, #route)
  local requiredTaskCount = #route
  if not number(origin.c) or not number(origin.x) or not number(origin.y) then
    return nil, { status = "invalidInput", candidateCount = #route },
      "Goal-directed search received an invalid route origin."
  end
  if hasLevelGoal(plan, evaluation) and type(state.xpState) ~= "table"
    and type(options.initialXPState) ~= "table" then
    return nil, { status = "invalidState", candidateCount = #route },
      "Current XP is unavailable for the level goal."
  end
  local copiedState, stateError = pcall(ToDo.ActionState.Create, state)
  if not copiedState then
    return nil, { status = "invalidState", candidateCount = #route },
      "Could not initialize goal search state: " .. tostring(stateError)
  end
  local initialState = stateError
  local xpState = state.xpState or options.initialXPState
  if xpState then
    local copiedXP, copyError = ToDo.QuestXPProjection.CopyState(xpState)
    if not copiedXP then
      return nil, { status = "invalidState", candidateCount = #route }, copyError
    end
    xpState = copiedXP
  end

  local initialAvailability = options.initialAvailability
  local discoverStops = type(options.discoverStops) == "function"
    and options.discoverStops or nil
  if discoverStops and (type(initialAvailability) ~= "table"
    or type(initialAvailability.available) ~= "table") then
    return nil, { status = "invalidInput", candidateCount = #route },
      "Dynamic quest discovery requires an initial availability snapshot."
  end

  local hearthstoneDestination = options.hearthstoneDestination
  local hearthstoneAvailable = options.hearthstoneAvailable == true
    and type(hearthstoneDestination) == "table"
    and number(hearthstoneDestination.c)
    and number(hearthstoneDestination.x)
    and number(hearthstoneDestination.y)
  local closestStopPoint = type(options.closestStopPoint) == "function"
    and options.closestStopPoint or nil
  local travelTimeForState = ToDo.DungeonTravel.Wrap(options.travelTimeForState)
  local closestStopPointForState =
    type(options.closestStopPointForState) == "function"
    and options.closestStopPointForState or nil

  if not candidatePreview then
    local travelVerified, travelError, missing = ToDo.TravelTimeModel.ValidateStops(
      route, origin, travelTime, {
        state = initialState,
        fixedPoints = true,
        potentialStops = potentialStops,
        travelTimeForState = travelTimeForState,
        hearthstoneAvailable = hearthstoneAvailable,
        hearthstoneDestination = hearthstoneDestination,
        checkpoint = options.onSearchWork,
      })
    if not travelVerified then
      return nil, { status = "travelPreflightFailed", candidateCount = #route,
        expandedStates = 0, unverifiedTravelTasks = missing }, travelError
    end
  end

  local actionContext = GoalActionProvider.CreateContext(route)
  local actionEligibilityOptions = {
    taskDurationEstimator = createTaskDurationEstimator(route),
    -- Only an all-task route must still find a slot for every pickup.
    reserveQuestLogSlot = requireAllTasks,
  }
  local function estimateOptions(node, allowHearthstone)
    local state = node and node.state or initialState
    return {
      taskSecondsForState = actionEligibilityOptions.taskDurationEstimator.forState,
      playerLevel = state.level,
      hearthstoneAvailable = hearthstoneAvailable and allowHearthstone ~= false,
      hearthstoneDestination = hearthstoneDestination,
      hearthstoneUsed = node and node.hearthstoneUsed,
      closestStopPoint = closestStopPoint,
      travelTimeForState = travelTimeForState,
      closestStopPointForState = closestStopPointForState,
      flightPathState = state,
    }
  end
  local function fastestTravelSeconds(estimate)
    local fastest
    for _, choice in ipairs(type(estimate) == "table"
        and estimate.travelChoices or {}) do
      if number(choice.seconds) and choice.seconds >= 0
        and (not fastest or choice.seconds < fastest) then
        fastest = choice.seconds
      end
    end
    return fastest
  end
  local function readyQuestDelayPenalty(stop, node, travelSeconds, taskSeconds)
    if readyQuestDelayPenaltyWeight == 0 or not node
      or type(node.state.questReadyToTurnIn) ~= "table" then
      return 0
    end
    local handInQuestID = stop.kind == "turnin" and tonumber(stop.questID)
    local delayedQuests = 0
    for questID, ready in pairs(node.state.questReadyToTurnIn) do
      if ready == true and tonumber(questID) ~= handInQuestID then
        delayedQuests = delayedQuests + 1
      end
    end
    return (travelSeconds + taskSeconds) * delayedQuests
      * readyQuestDelayPenaltyWeight
  end
  local function estimateActionSeconds(stop, node)
    local estimate = GoalActionCost.Estimate(stop,
      node and node.point or origin, travelTime, estimateOptions(node))
    local travelSeconds = fastestTravelSeconds(estimate)
    if not travelSeconds
      or not number(estimate.taskSeconds) or estimate.taskSeconds < 0 then
      return nil
    end
    return travelSeconds + estimate.taskSeconds
  end
  local function orderCandidates(node, score)
    score = score or function(stop) return estimateActionSeconds(stop, node) end
    if requireAllTasks then
      if not nearestActionFirst or not node then
        local indices = {}
        for index = 1, #route do
          indices[index] = index
        end
        return indices
      end
      local orderStartedAt = searchTimingActive and searchTimingClock
        and searchTimingClock()
      local ranked = {}
      for index = 1, #route do
        local seconds = score(route[index], index) or math.huge
        ranked[index] = { index = index, seconds = seconds }
      end
      local sortStartedAt = orderStartedAt and searchTimingClock()
      table.sort(ranked, function(left, right)
        if left.seconds == right.seconds then return left.index < right.index end
        return left.seconds < right.seconds
      end)
      if sortStartedAt then
        candidateSortSeconds = candidateSortSeconds
          + searchTimingClock() - sortStartedAt
      end
      local indices = {}
      for position, candidate in ipairs(ranked) do
        indices[position] = candidate.index
      end
      if orderStartedAt then
        candidateOrderingSeconds = candidateOrderingSeconds
          + searchTimingClock() - orderStartedAt
      end
      return indices
    end
    return GoalSearchOrder.Order(route, plan, score)
  end
  -- Lets an in-game client draw frames during long single-node computations.
  local searchPace = type(options.onSearchWork) == "function"
    and options.onSearchWork or nil
  local boundWork = 0
  local function checkpointBound()
    if not searchPace then return end
    boundWork = boundWork + 1
    if boundWork >= 64 then
      boundWork = 0
      searchPace()
    end
  end
  local function remainingTaskSeconds(done)
    local remaining = 0
    for index = 1, requiredTaskCount do
      checkpointBound()
      local stop = route[index]
      if stop.goalOptional ~= true and not isDone(done, index) then
        local seconds, estimateError =
          actionEligibilityOptions.taskDurationEstimator.minimum(stop)
        if seconds == nil then return nil, estimateError end
        if number(seconds) and seconds > 0 then remaining = remaining + seconds end
      end
    end
    return remaining
  end
  local geometry = ToDo.WorldGeometry
  local distanceSpeedCeiling = tonumber(options.distanceSpeedCeiling)
  if not number(distanceSpeedCeiling) or distanceSpeedCeiling <= 0 then
    distanceSpeedCeiling = nil
  end
  local fastestCrossContinentTransitSeconds =
    tonumber(options.fastestCrossContinentTransitSeconds)
  if not number(fastestCrossContinentTransitSeconds)
    or fastestCrossContinentTransitSeconds < 0 then
    fastestCrossContinentTransitSeconds = nil
  end
  local walkTravelBound = type(options.walkTravelBound) == "table"
    and number(options.walkTravelBound.speed) and options.walkTravelBound.speed > 0
    and type(options.walkTravelBound.access) == "function"
    and options.walkTravelBound or nil
  local function lowerBoundTravelEdge(from, to)
    if not hasRoutePoint(from) or not hasRoutePoint(to) then return 0 end
    local seconds
    if from.c ~= to.c then
      seconds = fastestCrossContinentTransitSeconds or 0
    elseif distanceSpeedCeiling
      and type(geometry) == "table" and type(geometry.Distance) == "function" then
      local distance = geometry.Distance(from, to)
      seconds = number(distance) and distance >= 0
        and distance / distanceSpeedCeiling or 0
      if fastestCrossContinentTransitSeconds then
        seconds = math.min(seconds, 2 * fastestCrossContinentTransitSeconds)
      end
    else
      seconds = 0
    end
    return seconds
  end
  local function stopPointOptions(stop)
    if stop.noLocation == true or stop.heldItemCompletes == true then return nil end
    if hasRoutePoint(stop.point) then return { stop.point } end
    if type(stop.points) ~= "table" then return nil end
    local points = {}
    for _, point in ipairs(stop.points) do
      if hasRoutePoint(point) then points[#points + 1] = point end
    end
    return #points > 0 and points or nil
  end
  local requiredPointOptions, locatedTasks = {}, {}
  local useTravelBound = requireAllTasks and (not candidatePreview or captureSearchTree)
    and (distanceSpeedCeiling or fastestCrossContinentTransitSeconds
      and fastestCrossContinentTransitSeconds > 0)
  if useTravelBound then
    for index = 1, requiredTaskCount do
      local stop = route[index]
      local points = stop.goalOptional ~= true and stopPointOptions(stop)
      if points then
        locatedTasks[#locatedTasks + 1] = index
        requiredPointOptions[index] = points
      end
    end
  end
  local function pointGroupTravelBound(leftPoints, rightPoints)
    if type(leftPoints) ~= "table" or type(rightPoints) ~= "table" then return 0 end
    local best = math.huge
    for _, left in ipairs(leftPoints) do
      for _, right in ipairs(rightPoints) do
        checkpointBound()
        best = math.min(best, lowerBoundTravelEdge(left, right))
      end
    end
    return best < math.huge and best or 0
  end
  -- Task-to-task bounds are built a row at a time on first use: the full
  -- table is quadratic in the task count and would delay the first dive,
  -- which does not need the lower bound.
  local pairwiseTravelBounds = {}
  local function pairwiseBoundsFor(left)
    if pairwiseTravelBounds[left] then return pairwiseTravelBounds[left] end
    local row = {}
    for _, right in ipairs(locatedTasks) do
      checkpointBound()
      local mirrored = pairwiseTravelBounds[right]
      row[right] = mirrored and mirrored[left] or pointGroupTravelBound(
        requiredPointOptions[left], requiredPointOptions[right])
    end
    pairwiseTravelBounds[left] = row
    return row
  end
  local pointToTaskBounds = setmetatable({}, { __mode = "k" })
  local function boundsFromPoint(point)
    local bounds = pointToTaskBounds[point]
    if bounds then return bounds end
    bounds = {}
    local from = { point }
    for _, index in ipairs(locatedTasks) do
      checkpointBound()
      bounds[index] = pointGroupTravelBound(from, requiredPointOptions[index])
    end
    pointToTaskBounds[point] = bounds
    return bounds
  end
  local function spanningTreeSeconds(included, bestEdges)
    local total = 0
    for _ = 1, #included do
      local selected, selectedCost = nil, math.huge
      for _, index in ipairs(included) do
        checkpointBound()
        local edge = bestEdges[index]
        if edge and edge < selectedCost then
          selected, selectedCost = index, edge
        end
      end
      total = total + selectedCost
      bestEdges[selected] = nil
      local edges = pairwiseBoundsFor(selected)
      for _, index in ipairs(included) do
        checkpointBound()
        local previous = bestEdges[index]
        if previous and edges[index] < previous then bestEdges[index] = edges[index] end
      end
    end
    return total
  end
  local requiredSubsetCache, requiredSubsetCount = {}, 0
  local function remainingTravelSeconds(done, point, hearthstoneUsed)
    if not useTravelBound then return 0 end
    local subset = requiredSubsetCache[done]
    if not subset then
      local included, edges = {}, {}
      for _, index in ipairs(locatedTasks) do
        checkpointBound()
        if not isDone(done, index) then
          included[#included + 1] = index
          edges[index] = index == included[1] and 0 or math.huge
        end
      end
      subset = { included = included, tree = spanningTreeSeconds(included, edges) }
      if requiredSubsetCount < maxMemoizedStates then
        requiredSubsetCache[done] = subset
        requiredSubsetCount = requiredSubsetCount + 1
      end
    end
    local included = subset.included
    if #included == 0 then return 0 end
    local fromPoint = boundsFromPoint(point)
    local fromHearth = hearthstoneAvailable and not hearthstoneUsed
      and boundsFromPoint(hearthstoneDestination) or nil
    local first, furthest = math.huge, 0
    local hearthEdges = fromHearth and {} or nil
    for _, index in ipairs(included) do
      checkpointBound()
      local edge = fromPoint[index]
      first = math.min(first, edge)
      furthest = math.max(furthest,
        fromHearth and math.min(edge, 10 + fromHearth[index]) or edge)
      if hearthEdges then hearthEdges[index] = math.min(edge, fromHearth[index]) end
    end

    -- Without a teleport the origin has only one outgoing path edge.
    -- With one teleport, contracting origin and home connects the two
    -- walking/transit portions; the relaxed tree still needs one cast.
    local travel = first + subset.tree
    if hearthEdges then
      travel = math.min(travel, 10 + spanningTreeSeconds(included, hearthEdges))
    end
    return math.max(furthest, travel)
  end
  local lookahead = {
    order = options.candidateOrder == "lookahead",
    hotspotOrder = options.candidateOrder == "hotspot",
    points = {}, edges = {}, cache = {}, hotspotNeighbors = {},
    hotspotCache = {},
  }
  if lookahead.order or lookahead.hotspotOrder then
    for index, stop in ipairs(route) do
      if stop.goalOptional ~= true then
        local points = stopPointOptions(stop)
        if points then lookahead.points[index] = points end
      end
    end
  end
  lookahead.buildHotspotNeighbors = function(points, radius)
    local neighborsByIndex, radiusSquared = {}, radius * radius
    for leftIndex, leftPoints in pairs(points) do
      local neighbors = {}
      for rightIndex, rightPoints in pairs(points) do
        if leftIndex ~= rightIndex then
          local nearby
          for _, left in ipairs(leftPoints) do
            for _, right in ipairs(rightPoints) do
              if left.c == right.c then
                local distanceSquared = geometry.DistanceSquared(left, right)
                if number(distanceSquared) and distanceSquared <= radiusSquared then
                  nearby = true
                  break
                end
              end
            end
            if nearby then break end
          end
          if nearby then neighbors[#neighbors + 1] = rightIndex end
        end
      end
      neighborsByIndex[leftIndex] = neighbors
    end
    return neighborsByIndex
  end
  if lookahead.hotspotOrder then
    lookahead.hotspotNeighbors = lookahead.buildHotspotNeighbors(
      lookahead.points, tonumber(options.hotspotRadiusYards) or 200)
  end
  lookahead.hotspotCount = function(done, index)
    if not lookahead.hotspotOrder then return 0 end
    local cacheByIndex = lookahead.hotspotCache[done]
    if cacheByIndex and cacheByIndex[index] ~= nil then
      return cacheByIndex[index]
    end
    local count = 0
    for _, neighborIndex in ipairs(lookahead.hotspotNeighbors[index] or {}) do
      if not isDone(done, neighborIndex) then count = count + 1 end
    end
    cacheByIndex = cacheByIndex or {}
    lookahead.hotspotCache[done] = cacheByIndex
    cacheByIndex[index] = count
    return count
  end
  lookahead.edgeSeconds = function(leftIndex, rightIndex)
    local row = lookahead.edges[leftIndex]
    if not row then row = {}; lookahead.edges[leftIndex] = row end
    if row[rightIndex] ~= nil then return row[rightIndex] end
    local leftPoints, rightPoints = lookahead.points[leftIndex],
      lookahead.points[rightIndex]
    local best = math.huge
    if leftPoints and rightPoints then
      for _, left in ipairs(leftPoints) do
        for _, right in ipairs(rightPoints) do
          local seconds = travelTime(left, right)
          if number(seconds) and seconds >= 0 and seconds < math.huge
            and seconds < best then
            best = seconds
          end
        end
      end
    end
    row[rightIndex] = best
    return best
  end
  lookahead.remainingTravel = function(done, point)
    if not lookahead.order or not hasRoutePoint(point) then return 0 end
    local cacheByPoint = lookahead.cache[done]
    if cacheByPoint and cacheByPoint[point] ~= nil then
      return cacheByPoint[point]
    end
    local included = {}
    for index, points in pairs(lookahead.points) do
      if points and not isDone(done, index) then included[#included + 1] = index end
    end
    if #included == 0 then return 0 end
    local first, firstIndex = math.huge, nil
    local edges = {}
    for _, index in ipairs(included) do
      local best = math.huge
      for _, target in ipairs(lookahead.points[index]) do
        local seconds = travelTime(point, target)
        if number(seconds) and seconds >= 0 and seconds < best then best = seconds end
      end
      edges[index] = best
      if best < first then first, firstIndex = best, index end
    end
    if not firstIndex then return 0 end
    local total, selected = first, { [firstIndex] = true }
    for _ = 2, #included do
      local nextIndex, nextSeconds = nil, math.huge
      for _, index in ipairs(included) do
        if not selected[index] then
          local best = math.huge
          for selectedIndex in pairs(selected) do
            local forward = lookahead.edgeSeconds(selectedIndex, index)
            local reverse = lookahead.edgeSeconds(index, selectedIndex)
            if forward < best then best = forward end
            if reverse < best then best = reverse end
          end
          if best < nextSeconds then nextIndex, nextSeconds = index, best end
        end
      end
      if not nextIndex or nextSeconds == math.huge then return 0 end
      selected[nextIndex] = true
      total = total + nextSeconds
    end
    cacheByPoint = cacheByPoint or {}
    lookahead.cache[done] = cacheByPoint
    cacheByPoint[point] = total
    return total
  end
  -- Level goals: an optimistic (fractional-knapsack) bound on the activity
  -- time still needed to earn the remaining XP. Each objective is an item
  -- worth its mob XP plus a cost-proportional share of its quest's turn-in XP;
  -- XP is valued at the node's level (rewards only fall as the player levels)
  -- and costs at the cheapest level up to the target. Travel, pickups,
  -- prerequisites, and dungeon entries are ignored. Dynamic discovery is only
  -- covered when its prepared stops are supplied as options.potentialStops.
  local xpBoundTargetLevel
  if not requireAllTasks and not candidatePreview
    and (not discoverStops or type(options.potentialStops) == "table") then
    for index, goal in ipairs(plan.goals) do
      local result = evaluation.goals[index]
      if goal.type == ToDo.GoalModel.TYPE_LEVEL and not (result and result.complete)
        and number(goal.target) then
        xpBoundTargetLevel = math.max(xpBoundTargetLevel or 0, goal.target)
      end
    end
  end
  local xpProjection = ToDo.QuestXPProjection
  local xpBoundEntries, xpBoundKeys, xpBoundScanned = {}, {}, 0
  local function addXPBoundStop(stop)
    if type(stop) ~= "table" or (stop.kind ~= "objective" and stop.kind ~= "turnin")
      or stop.goalOptional == true then return end
    local questID = tonumber(stop.questID)
    if not questID then return end
    local key = type(stop.routeKey) == "string" and stop.routeKey or stop
    if xpBoundKeys[key] then return end
    xpBoundKeys[key] = true
    local objectiveIndex = tonumber(stop.questObjectiveIndex)
    xpBoundEntries[#xpBoundEntries + 1] = {
      stop = stop,
      questID = questID,
      objectiveIndex = objectiveIndex,
      routeKey = type(stop.routeKey) == "string" and stop.routeKey or nil,
      groupKey = objectiveIndex and (questID .. ":" .. objectiveIndex)
        or tostring(key),
      xpByLevel = {},
      costByLevel = {},
    }
  end
  if xpBoundTargetLevel then
    for _, stop in ipairs(potentialStops or {}) do addXPBoundStop(stop) end
  end
  local function xpBoundStopXP(entry, level, maxLevel)
    local xp = entry.xpByLevel[level]
    if xp then return xp end
    local _, _, byStop = xpProjection.ProjectRoute({ entry.stop },
      { level = level, xp = 0, maxLevel = maxLevel })
    xp = type(byStop) == "table" and byStop[entry.stop]
      and tonumber(byStop[entry.stop].reward) or 0
    entry.xpByLevel[level] = xp
    return xp
  end
  local function xpBoundStopCost(entry, level)
    local cost = entry.costByLevel[level]
    if cost then return cost end
    cost = math.huge
    if hasInstantItemSource(entry.stop) or entry.stop.heldItemCompletes == true then
      cost = 0
    end
    for playerLevel = level, xpBoundTargetLevel - 1 do
      if cost <= 0 then break end
      local seconds = actionEligibilityOptions.taskDurationEstimator.forState(
        entry.stop, playerLevel)
      cost = math.min(cost, number(seconds) and seconds > 0 and seconds or 0)
    end
    if hasUnresolvedMobSource(entry.stop) then
      local sourceMinimum =
        actionEligibilityOptions.taskDurationEstimator.minimum(entry.stop)
      cost = math.min(cost, number(sourceMinimum) and sourceMinimum or 0)
    end
    if cost == math.huge then cost = 0 end
    entry.costByLevel[level] = cost
    return cost
  end
  local grindRateByLevel = {}
  local function grindXPPerSecond(level)
    local best = 0
    for playerLevel = level, xpBoundTargetLevel - 1 do
      local rate = grindRateByLevel[playerLevel]
      if not rate then
        rate = 0
        for mobLevel = math.max(1, playerLevel - 20), playerLevel + 15 do
          local xp = xpProjection.MobKillXP(mobLevel, playerLevel)
          if number(xp) and xp > 0 then
            local seconds = 60 * xpProjection.MobLevelTimeScale(mobLevel, playerLevel)
            rate = math.max(rate, xp / seconds)
          end
        end
        grindRateByLevel[playerLevel] = rate
      end
      best = math.max(best, rate)
    end
    return best
  end
  local function xpBoundEntryDone(node, entry)
    local index = entry.routeKey and actionContext.routeKeyIndices[entry.routeKey]
    return index ~= nil and isDone(node.done, index)
  end
  local function objectiveSatisfied(state, entry)
    local objectives = type(state.questObjectives) == "table"
      and state.questObjectives[entry.questID]
    local progress = entry.objectiveIndex and type(objectives) == "table"
      and objectives[entry.objectiveIndex]
    if type(progress) ~= "table" then return false end
    local required = tonumber(entry.stop.objectiveRequired or progress.required)
    return progress.complete == true
      or (required and required > 0 and (tonumber(progress.current) or 0) >= required)
      or false
  end
  local function xpLowerBoundSeconds(node)
    local xpState, state = node.xpState, node.state
    if type(xpState) ~= "table" or type(state) ~= "table"
      or not number(xpState.level) or xpState.level >= xpBoundTargetLevel then
      return 0
    end
    local level = xpState.level
    local needed = -(tonumber(xpState.xp) or 0)
    for playerLevel = level, xpBoundTargetLevel - 1 do
      needed = needed + (xpProjection.XPToNextLevel(playerLevel) or 0)
    end
    if needed <= 0 then return 0 end
    for index = xpBoundScanned + 1, #route do addXPBoundStop(route[index]) end
    xpBoundScanned = #route

    local completed = type(state.completedQuests) == "table"
      and state.completedQuests or {}
    local turnInXP, questCost, groups, groupList = {}, {}, {}, {}
    for position, entry in ipairs(xpBoundEntries) do
      if searchPace and position % 64 == 0 then searchPace() end
      local questID = entry.questID
      if not completed[questID] and not xpBoundEntryDone(node, entry) then
        if entry.stop.kind == "turnin" then
          turnInXP[questID] = math.max(turnInXP[questID] or 0,
            xpBoundStopXP(entry, level, xpState.maxLevel))
        elseif not objectiveSatisfied(state, entry) then
          local cost = xpBoundStopCost(entry, level)
          local xp = xpBoundStopXP(entry, level, xpState.maxLevel)
          local group = groups[entry.groupKey]
          if not group then
            group = { questID = questID, cost = cost, xp = xp }
            groups[entry.groupKey] = group
            groupList[#groupList + 1] = group
          else
            -- Alternatives for one objective: cheapest cost, best XP.
            group.cost = math.min(group.cost, cost)
            group.xp = math.max(group.xp, xp)
          end
        end
      end
    end
    for _, group in ipairs(groupList) do
      questCost[group.questID] = (questCost[group.questID] or 0) + group.cost
    end
    local freeXP, items = 0, {}
    for questID, xp in pairs(turnInXP) do
      if (questCost[questID] or 0) <= 0 then freeXP = freeXP + xp end
    end
    for _, group in ipairs(groupList) do
      local value = group.xp
      local total = questCost[group.questID]
      if turnInXP[group.questID] and total > 0 then
        value = value + turnInXP[group.questID] * group.cost / total
      end
      if group.cost <= 0 then
        freeXP = freeXP + value
      elseif value > 0 then
        items[#items + 1] = { cost = group.cost, value = value,
          ratio = value / group.cost }
      end
    end
    needed = needed - freeXP
    if needed <= 0 then return 0 end
    table.sort(items, function(left, right) return left.ratio > right.ratio end)
    local grindRate = getXPGrindAction and grindXPPerSecond(level) or 0
    local seconds = 0
    for _, item in ipairs(items) do
      if item.ratio <= grindRate then break end
      if item.value >= needed then return seconds + needed / item.ratio end
      seconds, needed = seconds + item.cost, needed - item.value
    end
    if grindRate > 0 then return seconds + needed / grindRate end
    return math.huge
  end
  local lowerBoundCache, lowerBoundCacheSize = {}, 0
  local function lowerBoundSeconds(node)
    if not requireAllTasks then
      if not xpBoundTargetLevel then return node.cost, 0, 0 end
      local seconds = xpLowerBoundSeconds(node)
      return node.cost + seconds, seconds, 0
    end
    local cacheByDone = lowerBoundCache[node.done]
    if cacheByDone then
      local cacheByPoint = cacheByDone[node.point]
      local cached = cacheByPoint
        and cacheByPoint[node.hearthstoneUsed == true]
      if cached then
        return node.cost + cached.taskSeconds + cached.travelSeconds,
          cached.taskSeconds, cached.travelSeconds
      end
    end
    local taskSeconds = remainingTaskSeconds(node.done)
    local travelSeconds = remainingTravelSeconds(node.done, node.point,
      node.hearthstoneUsed)
    if lowerBoundCacheSize < maxMemoizedStates then
      cacheByDone = cacheByDone or {}
      lowerBoundCache[node.done] = cacheByDone
      local cacheByPoint = cacheByDone[node.point] or {}
      cacheByDone[node.point] = cacheByPoint
      cacheByPoint[node.hearthstoneUsed == true] = {
        taskSeconds = taskSeconds,
        travelSeconds = travelSeconds,
      }
      lowerBoundCacheSize = lowerBoundCacheSize + 1
    end
    return node.cost + taskSeconds + travelSeconds, taskSeconds, travelSeconds
  end
  local pointKeys = setmetatable({}, { __mode = "k" })
  local function getPointKey(point)
    local key = pointKeys[point]
    if not key then
      key = string.format("%.17g,%.17g,%.17g|%s", point.c, point.x, point.y,
        tostring(point.dungeonRegionKey or ""))
      pointKeys[point] = key
    end
    return key
  end
  -- Equal availability contents share one compact ID so transposed action
  -- orders that reach the same quest availability merge in the memo.
  local availabilityKeys = setmetatable({}, { __mode = "k" })
  local availabilityContentIDs, nextAvailabilityID = {}, 0
  local inventoryKeys = setmetatable({}, { __mode = "k" })
  local objectiveKeys = setmetatable({}, { __mode = "k" })
  local reservationKeys = setmetatable({}, { __mode = "k" })
  local function reservationKey(quests)
    if type(quests) ~= "table" then return "" end
    local key = reservationKeys[quests]
    if not key then
      local values = {}
      for questID, items in pairs(quests) do
        for itemID, count in pairs(type(items) == "table" and items or {}) do
          values[#values + 1] = tostring(questID) .. ":" .. tostring(itemID) .. ":" .. tostring(count)
        end
      end
      table.sort(values)
      key = table.concat(values, ",")
      reservationKeys[quests] = key
    end
    return key
  end
  local function inventoryKey(items)
    if type(items) ~= "table" then return "" end
    local key = inventoryKeys[items]
    if not key then
      local values = {}
      for itemID, count in pairs(items) do
        values[#values + 1] = tostring(itemID) .. ":" .. tostring(count)
      end
      table.sort(values)
      key = table.concat(values, ",")
      inventoryKeys[items] = key
    end
    return key
  end
  local function objectivesKey(quests)
    if type(quests) ~= "table" then return "" end
    local key = objectiveKeys[quests]
    if not key then
      local values = {}
      for questID, objectives in pairs(quests) do
        for objectiveID, progress in pairs(type(objectives) == "table" and objectives or {}) do
          if type(progress) == "table" then
            values[#values + 1] = table.concat({
              tostring(questID), tostring(objectiveID), tostring(progress.current or ""),
              tostring(progress.required or ""), tostring(progress.complete == true),
              tostring(progress.itemID or ""),
            }, ":")
          end
        end
      end
      table.sort(values)
      key = table.concat(values, ",")
      objectiveKeys[quests] = key
    end
    return key
  end
  local function availabilityKey(availability)
    if not discoverStops or type(availability) ~= "table" then return nil end
    local key = availabilityKeys[availability]
    if not key then
      local ids = {}
      for questID, available in pairs(type(availability.available) == "table"
          and availability.available or {}) do
        if available then ids[#ids + 1] = tostring(questID) end
      end
      table.sort(ids)
      local content = table.concat(ids, ",")
      key = availabilityContentIDs[content]
      if not key then
        nextAvailabilityID = nextAvailabilityID + 1
        key = nextAvailabilityID
        availabilityContentIDs[content] = key
      end
      availabilityKeys[availability] = key
    end
    return key
  end
  local function childStateKey(done, state, nextXPState, point,
      hearthstoneUsed, availability, availabilityDirty)
    -- Discovery is a function of the projected state, so a node awaiting it
    -- is keyed by that state rather than by its parent's stale availability.
    local availabilityPart = availabilityDirty and discoverStops and "dirty"
      or availabilityKey(availability)
    return searchStateKey(done, availabilityPart, state, nextXPState,
      getPointKey(point), hearthstoneUsed, inventoryKey(state.bagItems),
      objectivesKey(state.questObjectives), reservationKey(state.plannedItemReservations))
  end
  -- Cheap admissible bound on a stop's ranking seconds: straight-line travel
  -- over the fastest transport (to the stop's bounding box when it has
  -- several locations) plus its task time, which instant item sources can
  -- reduce to zero.
  local stopBoxes = setmetatable({}, { __mode = "k" })
  local function stopBoxesFor(stop)
    local boxes = stopBoxes[stop]
    if boxes then return boxes end
    boxes = {}
    local points = hasRoutePoint(stop.point) and { stop.point }
      or type(stop.points) == "table" and stop.points or {}
    for _, point in ipairs(points) do
      if hasRoutePoint(point) then
        local box = boxes[point.c]
        if not box then
          box = { point.x, point.x, point.y, point.y }
          boxes[point.c] = box
        else
          if point.x < box[1] then box[1] = point.x end
          if point.x > box[2] then box[2] = point.x end
          if point.y < box[3] then box[3] = point.y end
          if point.y > box[4] then box[4] = point.y end
        end
        -- box[5]: the walk from the stop's nearest point to transport.
        local access = walkTravelBound and walkTravelBound.access(point)
        if not number(access) or access < 0 then
          box.noAccess = true
        elseif not box[5] or access < box[5] then
          box[5] = access
        end
      end
    end
    for _, box in pairs(boxes) do
      if box.noAccess then box[5] = nil end
    end
    stopBoxes[stop] = boxes
    return boxes
  end
  -- Admissible on two counts: no trip beats the fastest transport over the
  -- straight line, and a trip either walks there directly or walks to and
  -- from transport nodes.
  local function lowerBoundTravelToStop(from, stop)
    -- Candidate preview is a one-off diagnostic that does no geometry work.
    if candidatePreview or not hasRoutePoint(from) then return 0 end
    local fromAccess = walkTravelBound and walkTravelBound.access(from)
    if not number(fromAccess) or fromAccess < 0 then fromAccess = nil end
    local best
    for c, box in pairs(stopBoxesFor(stop)) do
      local seconds = 0
      local access = fromAccess and box[5] and fromAccess + box[5]
      if c ~= from.c then
        seconds = (fastestCrossContinentTransitSeconds or 0) + (access or 0)
      else
        local dx = from.x - math.min(math.max(from.x, box[1]), box[2])
        local dy = from.y - math.min(math.max(from.y, box[3]), box[4])
        local distance = math.sqrt(dx * dx + dy * dy)
        if distanceSpeedCeiling then
          seconds = distance / distanceSpeedCeiling
          if fastestCrossContinentTransitSeconds then
            seconds = math.min(seconds, 2 * fastestCrossContinentTransitSeconds)
          end
        end
        if walkTravelBound then
          local walk = distance / walkTravelBound.speed
          if access and access < walk then walk = access end
          if walk > seconds then seconds = walk end
        end
      end
      if not best or seconds < best then best = seconds end
    end
    return best or 0
  end
  local function lowerBoundActionSeconds(stop, node)
    if GoalActionCost.HeldItemCompletes(stop, node.state) then return 0 end
    local task = 0
    if stop.objectiveTaskType ~= "collect" then
      task = tonumber((actionEligibilityOptions.taskDurationEstimator.forState(
        stop, tonumber(node.state.level)))) or 0
      if not number(task) or task < 0 then task = 0 end
    end
    if stop.noLocation == true then return task end
    local travel = lowerBoundTravelToStop(node.point, stop)
    if hearthstoneAvailable and node.hearthstoneUsed ~= true then
      travel = math.min(travel,
        lowerBoundTravelToStop(hearthstoneDestination, stop) + 10)
    end
    return task + travel * rankingTravelWeight
  end
  -- Opt-in "questCompletion" ranking adds the rest of the stop's quest after
  -- it: a standalone route from the stop's location through the quest's
  -- pending objectives (one stop per objective) to its hand-in. A pickup then
  -- carries the work it commits to. Small objective sets use the shortest
  -- ordering; larger sets use a bounded greedy fallback. The tail depends
  -- only on the quest's pending stops and player level, so it is cached.
  -- Objective-only grouping uses the same tail slot for a bulk estimate:
  -- entering an objective cluster is ranked by its full internal route cost.
  local questCompletionOrder = options.candidateOrder == "questCompletion"
  local questStopIndices, questStopsScanned = {}, 0
  local questTailCache, questTailCacheSize = {}, 0
  local function representativePoint(stop)
    if hasRoutePoint(stop.point) then return stop.point end
    for _, point in ipairs(routeStopPoints(stop)) do
      if hasRoutePoint(point) then return point end
    end
  end
  local function questTailSeconds(stop, index, node, memo)
    if taskGrouping == "objectives" and stop.kind == "objective" then
      if not objectiveClusterLevelAllowed(stop, node.state.level) then
        return 0, nil
      end
      local anchorPoint = representativePoint(stop)
      if not hasRoutePoint(anchorPoint) then return 0, nil end
      local members = { stop }
      for memberIndex, member in ipairs(route) do
        if memberIndex ~= index and member.kind == "objective"
          and not candidateDone(node.done, route, memberIndex)
          and objectiveClusterLevelAllowed(member, node.state.level) then
          local eligible = memo and type(memo[memberIndex]) == "table"
            and memo[memberIndex].eligible
          if eligible == nil then
            actionEligibilityOptions.done = node.done
            actionEligibilityOptions.captureActions = false
            actionEligibilityOptions.gatesOnly = true
            eligible = GoalActionProvider.GetApplicableAction(member,
              memberIndex, node, plan, actionContext, actionEligibilityOptions)
              ~= nil
            actionEligibilityOptions.gatesOnly = nil
          end
          if eligible then
            for _, point in ipairs(routeStopPoints(member)) do
              if hasRoutePoint(point) and point.c == anchorPoint.c
                and ToDo.WorldGeometry.Distance(point, anchorPoint)
                  <= areaSweepYards then
                members[#members + 1] = member
                break
              end
            end
          end
        end
      end
      if #members < 2 then return 0, nil end

      local costOptions = estimateOptions(node, false)
      local function legSeconds(from, target)
        local estimate = GoalActionCost.Estimate(target, from, travelTime, costOptions)
        local travel = fastestTravelSeconds(estimate)
        if not travel or not number(estimate.taskSeconds) then return nil end
        return travel + math.max(0, estimate.taskSeconds),
          estimate.point or representativePoint(target)
      end
      local total, from = legSeconds(node.point, members[1])
      if not total then return 0, nil end
      local remaining = {}
      for memberIndex = 2, #members do
        remaining[#remaining + 1] = members[memberIndex]
      end
      if #remaining <= 10 then
        local all = 2 ^ #remaining - 1
        local tailMemo = {}
        local function shortestTail(point, mask)
          local pointKey = hasRoutePoint(point) and getPointKey(point) or "none"
          local memoKey = tostring(mask) .. ":" .. pointKey
          local cached = tailMemo[memoKey]
          if cached ~= nil then return cached end
          if mask == all then
            cached = 0
          else
            cached = math.huge
            for memberIndex, candidate in ipairs(remaining) do
              local bit = 2 ^ (memberIndex - 1)
              if math.floor(mask / bit) % 2 < 1 then
                local seconds, nextPoint = legSeconds(point, candidate)
                if seconds then
                  local remainder = shortestTail(nextPoint or point, mask + bit)
                  cached = math.min(cached, seconds + remainder)
                end
              end
            end
          end
          tailMemo[memoKey] = cached
          return cached
        end
        total = total + shortestTail(from, 0)
      else
        local covered = {}
        while true do
          local bestSeconds, bestPoint, bestIndex
          for memberIndex, candidate in ipairs(remaining) do
            if not covered[memberIndex] then
              local seconds, point = legSeconds(from, candidate)
              if seconds and (not bestSeconds or seconds < bestSeconds) then
                bestSeconds, bestPoint, bestIndex =
                  seconds, point, memberIndex
              end
            end
          end
          if not bestIndex then break end
          total = total + bestSeconds
          from = bestPoint or from
          covered[bestIndex] = true
        end
      end
      return 0, total
    end
    if not questCompletionOrder
      or (stop.kind ~= "availableQuest" and stop.kind ~= "objective") then
      return 0
    end
    local questID = tonumber(stop.questID)
    if not questID then return 0 end
    for scanned = questStopsScanned + 1, #route do
      local candidate = route[scanned]
      local candidateQuestID = tonumber(candidate.questID)
      if candidateQuestID
        and (candidate.kind == "objective" or candidate.kind == "turnin") then
        local list = questStopIndices[candidateQuestID] or {}
        questStopIndices[candidateQuestID] = list
        list[#list + 1] = scanned
      end
    end
    questStopsScanned = #route
    local pending, keyParts = {}, { index }
    for _, stopIndex in ipairs(questStopIndices[questID] or {}) do
      if stopIndex ~= index and not isDone(node.done, stopIndex) then
        pending[#pending + 1] = stopIndex
        keyParts[#keyParts + 1] = stopIndex
      end
    end
    if #pending == 0 then return 0 end
    local cacheKey = table.concat(keyParts, ",") .. ":"
      .. tostring(tonumber(node.state.level) or "")
    local cached = questTailCache[cacheKey]
    if cached then return cached end

    local costOptions = estimateOptions(node, false)
    local function legSeconds(from, target)
      if from then
        local estimate = GoalActionCost.Estimate(target, from, travelTime, costOptions)
        local travel = fastestTravelSeconds(estimate)
        if travel and number(estimate.taskSeconds) then
          return travel + math.max(0, estimate.taskSeconds),
            estimate.point or representativePoint(target)
        end
      end
      local task = actionEligibilityOptions.taskDurationEstimator.forState(
        target, tonumber(node.state.level))
      return number(task) and task > 0 and task or 0, representativePoint(target)
    end
    local from = representativePoint(stop)
    local objectives, objectiveIDs = {}, {}
    local turnIn
    for _, stopIndex in ipairs(pending) do
      local candidate = route[stopIndex]
      if candidate.kind == "turnin" then
        turnIn = candidate
      else
        local objectiveID = tonumber(candidate.questObjectiveIndex)
          or "index:" .. tostring(stopIndex)
        if not objectiveIDs[objectiveID] then
          objectiveIDs[objectiveID] = true
          objectives[#objectives + 1] = candidate
        end
      end
    end
    local function finishSeconds(point)
      if not turnIn then return 0 end
      local seconds = legSeconds(point, turnIn)
      return seconds or math.huge
    end
    local total
    if #objectives <= 10 then
      local allObjectives = 2 ^ #objectives - 1
      local tailMemo = {}
      local function shortestTail(point, mask)
        local pointKey = hasRoutePoint(point) and getPointKey(point) or "none"
        local memoKey = tostring(mask) .. ":" .. pointKey
        local cachedTail = tailMemo[memoKey]
        if cachedTail ~= nil then return cachedTail end
        if mask == allObjectives then
          cachedTail = finishSeconds(point)
        else
          cachedTail = math.huge
          for objectiveIndex, candidate in ipairs(objectives) do
            local bit = 2 ^ (objectiveIndex - 1)
            if math.floor(mask / bit) % 2 < 1 then
              local seconds, nextPoint = legSeconds(point, candidate)
              if seconds then
                local remainder = shortestTail(nextPoint or point, mask + bit)
                if seconds + remainder < cachedTail then
                  cachedTail = seconds + remainder
                end
              end
            end
          end
        end
        tailMemo[memoKey] = cachedTail
        return cachedTail
      end
      total = shortestTail(from, 0)
    else
      -- Keep ranking bounded for unusually large objective sets.
      local covered = {}
      total = 0
      while true do
        local bestSeconds, bestPoint, bestIndex
        for objectiveIndex, candidate in ipairs(objectives) do
          if not covered[objectiveIndex] then
            local seconds, point = legSeconds(from, candidate)
            if seconds and (not bestSeconds or seconds < bestSeconds) then
              bestSeconds, bestPoint, bestIndex =
                seconds, point, objectiveIndex
            end
          end
        end
        if not bestIndex then break end
        total = total + bestSeconds
        covered[bestIndex] = true
        from = bestPoint or from
      end
      total = total + finishSeconds(from)
    end
    if questTailCacheSize < maxMemoizedStates then
      questTailCache[cacheKey] = total
      questTailCacheSize = questTailCacheSize + 1
    end
    return total
  end
  -- Ranks a node's candidates lazily: done or inapplicable stops sort last
  -- without a travel estimate. Eligible stops are taken in lower-bound order
  -- and a stop's exact estimate is emitted once it beats every remaining
  -- bound, so the order matches a full sort while a deep dive (which almost
  -- always takes the first candidate) estimates only a few siblings. Ranking
  -- checks only the eligibility gates; a candidate is simulated when the
  -- loop reaches it. Estimates are kept for the candidate loop.
  local function getNodeCandidateOrder(node)
    local count = #route
    if not nearestActionFirst and requireAllTasks then
      local order = orderCandidates()
      return order, nil, count, function(position) return order[position] end
    end
    local memo, pending, unranked = {}, {}, {}
    local rankingPlan = not requireAllTasks and plan or nil
    for index = 1, count do
      if searchPace and index % 64 == 0 then searchPace() end
      local stop = route[index]
      if candidateDone(node.done, route, index) then
        unranked[#unranked + 1] = index
      else
        actionEligibilityOptions.done = node.done
        actionEligibilityOptions.captureActions = false
        actionEligibilityOptions.gatesOnly = true
        local candidate, candidateError, ineligibility
        if options.incrementalEligibility == false
          or not GoalActionProvider.HasUnchangedBlockedDependency(
          index, node, actionContext, actionEligibilityOptions) then
          candidate, candidateError, ineligibility =
            GoalActionProvider.GetApplicableAction(stop, index, node, plan,
            actionContext, actionEligibilityOptions)
        end
        actionEligibilityOptions.gatesOnly = nil
        if candidate then
          local entry = { eligible = true }
          memo[index] = entry
          entry.tail, entry.bulk = questTailSeconds(stop, index, node, memo)
          pending[#pending + 1] = {
            index = index,
            bound = lowerBoundActionSeconds(stop, node) + entry.tail,
          }
        else
          memo[index] = (candidateError or ineligibility == "levelBlocked")
            and { candidateError = candidateError, ineligibility = ineligibility }
            or INELIGIBLE_ACTION
          unranked[#unranked + 1] = index
        end
      end
    end
    table.sort(pending, function(left, right)
      if left.bound ~= right.bound then return left.bound < right.bound end
      return left.index < right.index
    end)
    local compare = rankingPlan and options.firstSolutionOnly
      and GoalSearchOrder.CompareGoalPriority
      or GoalSearchOrder.ComparePriority
    local estimated, nextPending, emitted = {}, 1, 0
    local unrankedSorted = false
    local order = {}
    local function evaluate(index)
      -- Ranking can estimate many siblings at once; let the client draw a frame.
      if searchPace then searchPace() end
      local stop, entry = route[index], memo[index]
      entry.estimate, entry.costError, entry.availableTaskSeconds,
        entry.resolvedPoint = GoalActionCost.Estimate(stop, node.point,
          travelTime, estimateOptions(node))
      local travelSeconds = fastestTravelSeconds(entry.estimate)
      local priority
      if travelSeconds and number(entry.estimate.taskSeconds)
        and entry.estimate.taskSeconds >= 0 then
        -- Charge only actions that leave a ready quest waiting to be handed in.
        local delayPenalty = readyQuestDelayPenalty(stop, node, travelSeconds,
          entry.estimate.taskSeconds)
        local rankedDone = (lookahead.order or lookahead.hotspotOrder)
          and markDone(node.done, index) or nil
        local lookaheadSeconds = lookahead.remainingTravel(
          rankedDone, entry.resolvedPoint or node.point)
        local hotspotSeconds = lookahead.hotspotCount(rankedDone, index)
          * (tonumber(options.hotspotPenaltySeconds) or 30)
        local bulkSeconds = entry.bulk
        priority = GoalSearchOrder.Priority(route, rankingPlan, index,
          (bulkSeconds or (travelSeconds * rankingTravelWeight
            + entry.estimate.taskSeconds))
            + entry.tail + delayPenalty + lookaheadSeconds + hotspotSeconds)
      end
      if priority then
        estimated[#estimated + 1] = priority
      else
        unranked[#unranked + 1] = index
      end
    end
    local function nextIndex()
      while true do
        local bestPosition
        for position, priority in ipairs(estimated) do
          if not bestPosition or compare(priority, estimated[bestPosition]) then
            bestPosition = position
          end
        end
        local bound = pending[nextPending] and pending[nextPending].bound
        if bestPosition and (not bound or estimated[bestPosition].seconds < bound) then
          return table.remove(estimated, bestPosition).index
        end
        if not bound then break end
        nextPending = nextPending + 1
        evaluate(pending[nextPending - 1].index)
      end
      if not unrankedSorted then
        table.sort(unranked)
        unrankedSorted = true
      end
      return unranked[emitted - (count - #unranked)]
    end
    -- A plain function rather than an __index metamethod, so the ranking can
    -- yield to the client between estimates.
    local function candidateAt(position)
      if position > count then return nil end
      while emitted < position do
        emitted = emitted + 1
        order[emitted] = nextIndex()
      end
      return order[position]
    end
    if captureSearchTree then candidateAt(count) end
    return order, memo, count, candidateAt
  end
  local xpProjectionCache = {}
  -- Memoized so the XP projection cache, keyed by stop, sees one table per point.
  local resolvedStops = {}
  local pointResolution = {}
  function pointResolution.stop(stop, point)
    if not hasRoutePoint(point) or stop.point == point then return stop end
    local byPoint = resolvedStops[stop]
    if not byPoint then
      byPoint = {}
      resolvedStops[stop] = byPoint
    end
    local resolved = byPoint[point]
    if not resolved then
      resolved = stopWithPoint(stop, point)
      byPoint[point] = resolved
    end
    return resolved
  end
  local function recordIDOf(point)
    return type(point) == "table" and tonumber(point.recordID) or nil
  end
  -- Mob XP depends on the target selected by the stop's point, so an action
  -- simulated before its point was chosen is re-simulated on the resolved stop
  -- to match route replay.
  function pointResolution.action(candidate, stop, actionStop, node)
    if actionStop == stop then return candidate end
    if type(stop.mobXPTargets) ~= "table"
      or #stop.mobXPTargets == 0
      or recordIDOf(actionStop.point) == recordIDOf(stop.point) then
      return candidate
    end
    local nextState, nextXPState, projectedXP, transitionError =
      GoalActionModel.ApplyStop(node.state, actionStop, node.xpState,
        actionContext.catalog, true, xpProjectionCache, nil, {
          copyOnWrite = true,
          captureActions = false,
        })
    if not nextState then return nil, transitionError end
    local resolved = {}
    for key, value in pairs(candidate) do resolved[key] = value end
    resolved.state = nextState
    resolved.xpState = nextXPState
    resolved.projectedXP = projectedXP
    return resolved
  end
  local searchTree = captureSearchTree and {} or nil
  local searchTreeOmittedNodes = 0
  local searchTreeSequence = 0
  local function recordSearchTreeNode(node, status, lowerBoundSeconds,
      remainingTaskSeconds, remainingTravelSeconds)
    if not searchTree then return nil end
    if #searchTree >= searchTreeLimit then
      searchTreeOmittedNodes = searchTreeOmittedNodes + 1
      return nil
    end
    searchTreeSequence = searchTreeSequence + 1
    local path = node.path
    local stop = type(path) == "table" and path.stop or nil
    local entry = {
      id = searchTreeSequence,
      parentID = node.parentSearchTreeID,
      depth = node.depth,
      status = status,
      task = type(stop) == "table"
        and (stop.questTitle or stop.objectiveText or stop.name or stop.routeKey)
        or "Start",
      taskKind = type(stop) == "table" and stop.kind or nil,
      routeKey = type(stop) == "table" and stop.routeKey or nil,
      costSeconds = node.cost,
      lowerBoundSeconds = lowerBoundSeconds,
      remainingTaskSeconds = remainingTaskSeconds,
      remainingTravelSeconds = remainingTravelSeconds,
      taskSeconds = type(path) == "table" and path.taskSeconds or nil,
      travelSeconds = type(path) == "table" and path.travelSeconds or nil,
      hearthstone = type(path) == "table" and path.hearthstone or nil,
    }
    searchTree[#searchTree + 1] = entry
    node.searchTreeID = entry.id
    return entry
  end
  actionEligibilityOptions.captureActions = false
  actionEligibilityOptions.xpProjectionCache = xpProjectionCache
  local startDone = ""
  local startKey = searchStateKey(startDone,
    availabilityKey(initialAvailability), initialState, xpState, getPointKey(origin),
    false, inventoryKey(initialState.bagItems), objectivesKey(initialState.questObjectives),
    reservationKey(initialState.plannedItemReservations))
  local bestCosts, memoizedStateCount = {}, 0
  local memoizationResets = 0
  local startNode = {
    cost = 0,
    depth = 0,
    key = startKey,
    state = initialState,
    xpState = xpState,
    point = origin,
    done = startDone,
    lastIndex = nil,
    path = nil,
    hearthstoneUsed = false,
    availability = initialAvailability,
    availabilityDirty = false,
  }

  local expanded, firstTransitionError = 0, nil
  local seedExpandedStates = 0
  local unestimatedCandidateCount = 0
  local groupedCandidateSkips = 0
  local visitedStates, activeStates, peakActiveStates = 0, 0, 0
  local queuedStates, peakQueuedStates = 0, 0
  local rootBranchesCompleted, rootBranchCount = 0, 0
  local bestRoute, bestInfo, bestCost, bestHearthstoneUsed =
    nil, nil, math.huge, false
  if bestFirstSearch and seedWithGreedy and requireAllTasks then
    local seedOptions = {}
    for key, value in pairs(options) do seedOptions[key] = value end
    seedOptions.searchAlgorithm = "depthFirst"
    seedOptions.seedWithGreedy = false
    seedOptions.firstSolutionOnly = true
    seedOptions.captureSearchTree = false
    seedOptions.maxExpansions = options.seedMaxExpansions
      or options.maxExpansions
    seedOptions.maxQueuedStates = nil
    seedOptions.onProgress = nil
    seedOptions.onSearchEvent = nil
    seedOptions.onSolution = nil
    seedOptions.onPartialSolution = nil
    seedOptions.onDeadEnd = nil
    seedOptions.onSearchWork = nil
    seedOptions.shouldCancel = nil
    local seedExpansionLimit = seedMaxExpansions or expansionBudget
    if expansionBudget and seedExpansionLimit then
      seedExpansionLimit = math.min(seedExpansionLimit, expansionBudget)
    end
    seedOptions.maxExpansions = seedExpansionLimit
    local seededRoute, seededInfo = GoalPlanner.SearchRoute(
      route, plan, state, origin, travelTime, seedOptions)
    seedExpandedStates = type(seededInfo) == "table"
      and tonumber(seededInfo.expandedStates) or 0
    if expansionBudget then
      maxExpansions = math.max(0, expansionBudget - seedExpandedStates)
    end
    local seededCost = type(seededInfo) == "table"
      and tonumber(seededInfo.bestEstimatedSeconds or seededInfo.estimatedSeconds)
    if seededRoute and seededCost and seededCost < math.huge then
      bestRoute, bestInfo, bestCost = seededRoute, seededInfo, seededCost
      bestHearthstoneUsed = seededInfo.hearthstoneUsed == true
    end
  end
  local candidatePreviewResult
  local interruption = {
    memoizedStatePrunes = 0,
    lowerBoundPrunes = 0,
    incumbentBranchPrunes = 0,
    minimumImprovementSeconds = tonumber(options.minimumImprovementSeconds),
    lowerBoundGapSamples = 0,
    lowerBoundGapSeconds = 0,
    maximumLowerBoundGapSeconds = 0,
  }
  if not number(interruption.minimumImprovementSeconds)
    or interruption.minimumImprovementSeconds < 0 then
    interruption.minimumImprovementSeconds = 0
  end
  local originalProgress = type(options.onProgress) == "function"
    and options.onProgress or nil
  local searchEventCallback = type(options.onSearchEvent) == "function"
    and options.onSearchEvent or nil
  if searchEventCallback then
    local locations = searchMapLocations(route)
    for _, task in ipairs(searchMapLocations(potentialStops or {})) do
      locations[#locations + 1] = task
    end
    searchEventCallback({ type = "mapLocations", reset = true, tasks = locations,
      origin = { c = origin.c, x = origin.x, y = origin.y },
      hearthstone = hearthstoneAvailable and { c = hearthstoneDestination.c,
        x = hearthstoneDestination.x, y = hearthstoneDestination.y } or nil })
  end
  local reportProgress
  if originalProgress or searchEventCallback then
    reportProgress = function(expandedStates, metrics)
      if originalProgress and not metrics.searchEventType then
        originalProgress(expandedStates, metrics)
      end
      if searchEventCallback then
        searchEventCallback({
          type = metrics.searchEventType or "progress",
          expandedStates = expandedStates,
          path = metrics.path or metrics.currentPath,
          currentBranchDepth = metrics.currentBranchDepth,
          currentBranchTaskCount = metrics.currentBranchTaskCount,
          bestEstimatedSeconds = metrics.bestEstimatedSeconds,
          memoizedStates = metrics.memoizedStates,
          memoizedStatePrunes = metrics.memoizedStatePrunes,
          lowerBoundPrunes = metrics.lowerBoundPrunes,
          incumbentBranchPrunes = metrics.incumbentBranchPrunes,
          queuedStates = metrics.queuedStates,
          peakQueuedStates = metrics.peakQueuedStates,
          searchAlgorithm = metrics.searchAlgorithm,
        })
      end
    end
  end
  local limitReached, searchFailure
  local function interruptedBranchSnapshot(node)
    if type(node) ~= "table" then return nil end
    local lowerBound, remainingTasks, remainingTravel = lowerBoundSeconds(node)
    local branch = {
      depth = node.depth,
      costSeconds = node.cost,
      lowerBoundSeconds = lowerBound,
      remainingTaskSeconds = remainingTasks,
      remainingTravelSeconds = remainingTravel,
      phase = interruption.phase,
      actions = previewPath(node),
    }
    local cursor = interruption.cursor or node.searchCursor
    if cursor then
      local remainingCandidates = {}
      local firstPosition = cursor.phase == "candidateCheck"
        and cursor.candidatePosition or cursor.candidatePosition + 1
      for position = firstPosition, #cursor.candidateOrder do
        local candidate = route[cursor.candidateOrder[position]]
        if candidate then
          remainingCandidates[#remainingCandidates + 1] = {
            routeKey = candidate.routeKey,
            kind = candidate.kind,
            task = candidate.questTitle or candidate.objectiveText
              or candidate.name or candidate.routeKey,
          }
        end
      end
      local remainingTravelChoices = {}
      for position = (cursor.travelChoicePosition or 0) + 1,
          #(cursor.travelChoices or {}) do
        local choice = cursor.travelChoices[position]
        remainingTravelChoices[#remainingTravelChoices + 1] = {
          hearthstone = choice.hearthstone == true,
        }
      end
      branch.choiceCursor = {
        phase = cursor.phase,
        candidatePosition = cursor.candidatePosition,
        currentRouteKey = cursor.currentRouteKey,
        remainingCandidates = remainingCandidates,
        remainingTravelChoices = remainingTravelChoices,
      }
    end
    return branch
  end
  local function searchMetrics(node, nodeEvaluation)
    local metrics = {
      candidateCount = #route,
      expandedStates = expanded,
      seedExpandedStates = seedExpandedStates,
      totalExpandedStates = expanded + seedExpandedStates,
      visitedStates = visitedStates,
      bestEstimatedSeconds = bestCost < math.huge and bestCost or nil,
      queuedStates = queuedStates,
      peakQueuedStates = peakQueuedStates,
      activeStates = activeStates,
      peakActiveStates = peakActiveStates,
      memoizedStates = memoizedStateCount,
      memoizationResets = memoizationResets,
      memoizedStatePrunes = interruption.memoizedStatePrunes or 0,
      lowerBoundPrunes = interruption.lowerBoundPrunes or 0,
      incumbentBranchPrunes = interruption.incumbentBranchPrunes or 0,
      unestimatedCandidateCount = unestimatedCandidateCount,
      maxExpansions = expansionBudget,
      maxDepth = maxDepth,
      taskGrouping = taskGrouping,
      areaSweepYards = areaSweepYards,
      searchOrder = searchOrder,
      candidateOrder = options.candidateOrder or "nearest",
      seedWithGreedy = seedWithGreedy,
      minimumImprovementSeconds = interruption.minimumImprovementSeconds,
      readyQuestDelayPenaltyWeight = readyQuestDelayPenaltyWeight,
      lowerBoundGapSamples = interruption.lowerBoundGapSamples,
      averageLowerBoundGapSeconds = interruption.lowerBoundGapSamples > 0
        and interruption.lowerBoundGapSeconds
          / interruption.lowerBoundGapSamples or nil,
      maximumLowerBoundGapSeconds = interruption.maximumLowerBoundGapSeconds,
      groupedCandidateSkips = groupedCandidateSkips,
      maxMemoizedStates = maxMemoizedStates,
      maxQueuedStates = maxQueuedStates,
      searchAlgorithm = searchAlgorithm,
      rootBranchesCompleted = rootBranchesCompleted,
      rootBranchCount = rootBranchCount,
    }
    if type(node) == "table" then
      local completedGoals = 0
      for _, goal in ipairs(nodeEvaluation and nodeEvaluation.goals or {}) do
        if goal.complete then completedGoals = completedGoals + 1 end
      end
      metrics.currentBranchDepth = node.depth
      metrics.currentBranchTaskCount = #route
      metrics.completedGoals = completedGoals
      metrics.goalCount = #plan.goals
      if searchEventCallback then
        metrics.currentPath = previewPath(node, true)
      end
    end
    return metrics
  end
  local discoveredQuestIDs = {}
  local discoveryWarnings = {}
  local discoveryWarningSet = {}
  local function discoveredQuestCount()
    local count = 0
    for _ in pairs(discoveredQuestIDs) do count = count + 1 end
    return count
  end
  local function addDiscoveryWarning(warning)
    if type(warning) == "string" and warning ~= ""
      and not discoveryWarningSet[warning] then
      discoveryWarningSet[warning] = true
      discoveryWarnings[#discoveryWarnings + 1] = warning
    end
  end
  addDiscoveryWarning(options.initialDiscoveryWarning)
  local function discoveryWarningText()
    return #discoveryWarnings > 0 and table.concat(discoveryWarnings, " ") or nil
  end
  local function searchInfo(status, exact)
    local metrics = searchMetrics()
    metrics.status = status
    metrics.exact = exact == true
    metrics.discoveredQuestCount = discoveredQuestCount()
    metrics.discoveryWarning = discoveryWarningText()
    metrics.taskSearch = requireAllTasks
    if interruption.reason then
      metrics.terminationReason = interruption.reason
      metrics.terminationMessage = interruption.message
      if captureSearchTree and interruption.node then
        metrics.activeBranch = interruptedBranchSnapshot(interruption.node)
      end
    end
    if unestimatedCandidateCount > 0 then
      metrics.unestimatedCandidateWarning = string.format(
        "%d applicable action transition(s) could not be costed.",
        unestimatedCandidateCount)
    end
    if searchTree then
      metrics.searchTree = searchTree
      metrics.searchTreeLimit = searchTreeLimit
      metrics.searchTreeOmittedNodes = searchTreeOmittedNodes
    end
    if searchElapsedSeconds then
      local orderingSeconds = candidateOrderingSeconds
      local sortSeconds = candidateSortSeconds
      local rankingSeconds = math.max(0, orderingSeconds - sortSeconds)
      local navigationSeconds = math.max(0,
        searchElapsedSeconds - orderingSeconds)
      local elapsedSeconds = searchElapsedSeconds
      metrics.searchTiming = {
        elapsedSeconds = elapsedSeconds,
        candidateOrderingSeconds = orderingSeconds,
        candidateSortSeconds = sortSeconds,
        candidateRankingSeconds = rankingSeconds,
        searchNavigationSeconds = navigationSeconds,
        candidateOrderingRatio = elapsedSeconds > 0
          and orderingSeconds / elapsedSeconds or 0,
        candidateSortRatio = elapsedSeconds > 0
          and sortSeconds / elapsedSeconds or 0,
        candidateRankingRatio = elapsedSeconds > 0
          and rankingSeconds / elapsedSeconds or 0,
        searchNavigationRatio = elapsedSeconds > 0
          and navigationSeconds / elapsedSeconds or 0,
      }
    end
    return metrics
  end
  local function limitError()
    if interruption.reason == "maxQueuedStates"
      or interruption.reason == "maxDepth" then
      return interruption.message
    end
    return expansionBudget and string.format(
      "Goal search reached its %d-expansion diagnostic limit.", expansionBudget)
      or nil
  end
  local function appendDiscoveredStops(stops, node)
    local preparationError
    stops, preparationError = ToDo.DungeonTravel.Prepare(stops, regions)
    if not stops then return nil, preparationError end
    if not candidatePreview and #stops > 0 then
      local verified, travelError, missing = ToDo.TravelTimeModel.ValidateStops(
        stops, node.point, travelTime, {
          state = node.state,
          fixedPoints = true,
          projectedFlightStops = route,
          travelTimeForState = travelTimeForState,
          hearthstoneAvailable = hearthstoneAvailable and not node.hearthstoneUsed,
          hearthstoneDestination = hearthstoneDestination,
          checkpoint = options.onSearchWork,
        })
      if not verified then return nil, travelError, missing end
    end
    local previousCount = #route
    local appended, appendError, newQuestIDs =
      GoalActionProvider.AppendDiscoveredStops(route, actionContext, stops)
    if not appended then return nil, appendError end
    if searchEventCallback and appended > 0 then
      searchEventCallback({ type = "mapLocations", tasks = searchMapLocations(route, previousCount + 1) })
    end
    for questID in pairs(newQuestIDs or {}) do
      discoveredQuestIDs[questID] = true
    end
    return appended
  end

  local function nodeComplete(node, nodeEvaluation)
    if requireAllTasks then
      return allTasksDone(node.done, route, requiredTaskCount)
    end
    return nodeEvaluation.complete
  end

  -- Area sweeps: one search action that, from the anchor task, keeps doing
  -- the nearest eligible pickup, objective or hand-in within the sweep size of
  -- the previous one (and within four sweep sizes of the anchor), replacing
  -- the anchor-only branch. Objective-only grouping instead consumes eligible
  -- objectives within the radius of the anchor. Order inside an area is a
  -- short walk that the search need not branch on; it branches only between
  -- areas.
  local sweepNeighbourCache = {}

  local function sweepable(stop)
    if taskGrouping == "objectives" then
      return not stop.noLocation and not stop.pairedTurnInKey
        and stop.kind == "objective"
    end
    return not stop.noLocation and not stop.pairedTurnInKey
      and (stop.kind == "availableQuest"
      or stop.kind == "turnin" or stop.kind == "objective")
  end

  local function stopPoints(stop)
    return routeStopPoints(stop)
  end

  -- Sweepable stops by grid cell of their points; a cell spans the sweep
  -- size, so any stop within it of a point has a point in one of the 3x3
  -- cells around that point. Extended as discovery appends stops.
  local sweepGrid, sweepGridScanned = {}, 0
  local function sweepCellKey(c, x, y)
    return c .. ":" .. math.floor(x / areaSweepYards) .. ":"
      .. math.floor(y / areaSweepYards)
  end
  local function extendSweepGrid()
    for index = sweepGridScanned + 1, #route do
      local stop = route[index]
      if sweepable(stop) then
        local entries = {}
        for _, point in ipairs(stopPoints(stop)) do
          if hasRoutePoint(point) then
            local key = sweepCellKey(point.c, point.x, point.y)
            local cellEntry = entries[key]
            if not cellEntry then
              cellEntry = { index = index }
              entries[key] = cellEntry
              local list = sweepGrid[key]
              if not list then
                list = {}
                sweepGrid[key] = list
              end
              list[#list + 1] = cellEntry
            end
            cellEntry[#cellEntry + 1] = point
          end
        end
      end
    end
    sweepGridScanned = #route
  end

  -- Sweepable stops within the sweep size of a point; extended as discovery
  -- appends stops.
  local function sweepNeighbours(point)
    local pointKey = string.format("%s:%d:%d", tostring(point.c),
      math.floor(point.x), math.floor(point.y))
    local entry = sweepNeighbourCache[pointKey]
    if not entry then
      entry = { scanned = 0, list = {} }
      sweepNeighbourCache[pointKey] = entry
    end
    if entry.scanned < #route then
      if sweepGridScanned < #route then extendSweepGrid() end
      local cellX = math.floor(point.x / areaSweepYards)
      local cellY = math.floor(point.y / areaSweepYards)
      local nearest, found = {}, {}
      for dx = -1, 1 do
        for dy = -1, 1 do
          for _, cellEntry in ipairs(sweepGrid[point.c .. ":" .. (cellX + dx) .. ":"
            .. (cellY + dy)] or {}) do
            local index = cellEntry.index
            if index > entry.scanned
              and not (requireAllTasks and route[index].goalOptional == true) then
              local best = nearest[index]
              for _, candidate in ipairs(cellEntry) do
                local px, py = point.x - candidate.x, point.y - candidate.y
                local distanceSquared = px * px + py * py
                if not best or distanceSquared < best then best = distanceSquared end
              end
              if not nearest[index] then found[#found + 1] = index end
              nearest[index] = best
            end
          end
        end
      end
      local radiusSquared = areaSweepYards * areaSweepYards
      for _, index in ipairs(found) do
        if nearest[index] <= radiusSquared then
          entry.list[#entry.list + 1] = index
        end
      end
      entry.scanned = #route
    end
    return entry.list
  end

  local function nearestPointDistance(stop, point)
    local best = math.huge
    for _, candidate in ipairs(stopPoints(stop)) do
      if hasRoutePoint(candidate) and candidate.c == point.c then
        local distanceSquared = ToDo.WorldGeometry.DistanceSquared(point, candidate)
        if distanceSquared and distanceSquared < best then best = distanceSquared end
      end
    end
    return best
  end

  -- Returns the sweep child, or nil plus whether members were eligible (a
  -- sweep that formed but was pruned still replaces the anchor-only branch).
  local function buildSweepChild(base, anchorStop)
    local anchorPoint = base.point
    if candidatePreview or taskGrouping == "off" or not sweepable(anchorStop)
      or taskGrouping == "objectives"
        and not objectiveClusterLevelAllowed(anchorStop, base.state.level)
      or (discoverStops and base.availabilityDirty)
      or not hasRoutePoint(anchorPoint) then
      return nil
    end
    local current = {
      state = base.state,
      xpState = base.xpState,
      done = base.done,
      point = base.point,
      availability = base.availability,
      hearthstoneUsed = base.hearthstoneUsed,
    }
    local cost, path = base.cost, base.path
    local availabilityDirty = base.availabilityDirty
    local lastIndex, lastStop, added = base.lastIndex, base.lastStop, 0
    local members = {}
    local picked = true
    while picked and cost < bestCost - interruption.minimumImprovementSeconds do
      picked = false
      -- Rank eligible members by straight-line distance and estimate them in
      -- that order, so each step costs one travel estimate instead of one per
      -- neighbour.
      local eligible = {}
      local neighbourPoint = taskGrouping == "objectives"
        and anchorPoint or current.point
      for _, index in ipairs(sweepNeighbours(neighbourPoint)) do
        local stop = route[index]
        if not isDone(current.done, index)
          and not (taskGrouping == "objectives"
            and not objectiveClusterLevelAllowed(stop, current.state.level)) then
          actionEligibilityOptions.done = current.done
          actionEligibilityOptions.captureActions = false
          local candidate = GoalActionProvider.GetApplicableAction(stop, index,
            current, plan, actionContext, actionEligibilityOptions)
          if candidate and not candidate.noLocation then
            eligible[#eligible + 1] = {
              index = index,
              stop = stop,
              candidate = candidate,
              distance = nearestPointDistance(stop, current.point),
            }
          end
        end
      end
      table.sort(eligible, function(first, second)
        if first.distance ~= second.distance then
          return first.distance < second.distance
        end
        return first.index < second.index
      end)
      local best
      for _, member in ipairs(eligible) do
        local estimate = GoalActionCost.Estimate(member.stop, current.point,
          travelTime, estimateOptions(current, false))
        local travelSeconds = fastestTravelSeconds(estimate)
        local point = estimate and estimate.point
        if travelSeconds and hasRoutePoint(point) and point.c == anchorPoint.c
          then
          local withinSweep = taskGrouping == "objectives"
            and ToDo.WorldGeometry.Distance(point, anchorPoint) <= areaSweepYards
            or ToDo.WorldGeometry.Distance(point, current.point) <= areaSweepYards
          local withinAnchor = taskGrouping == "objectives"
            and withinSweep
            or ToDo.WorldGeometry.Distance(point, anchorPoint) <= areaSweepYards * 4
          if withinAnchor and withinSweep and number(estimate.taskSeconds) then
            member.point = point
            member.travelSeconds = travelSeconds
            member.taskSeconds = estimate.taskSeconds
            best = member
            break
          end
        end
      end
      if best then
        local actionStop = pointResolution.stop(best.stop, best.point)
        best.candidate = pointResolution.action(best.candidate, best.stop, actionStop,
          current)
      end
      if best and best.candidate then
        cost = cost + best.travelSeconds + best.taskSeconds
        path = {
          previous = path,
          stop = pointResolution.stop(best.stop, best.point),
          projectedXP = best.candidate.projectedXP,
          hearthstone = false,
          travelSeconds = best.travelSeconds,
          taskSeconds = best.taskSeconds,
          inventoryRequired = best.candidate.inventoryRequired,
          inventoryReservations = best.candidate.inventoryReservations,
          inventoryCurrent = best.candidate.inventoryCurrent,
        }
        availabilityDirty = availabilityDirty
          or questAvailabilityChanged(current.state, best.candidate.state)
        current = {
          state = best.candidate.state,
          xpState = best.candidate.xpState,
          done = markDone(current.done, best.index),
          point = best.point,
          availability = current.availability,
          hearthstoneUsed = current.hearthstoneUsed,
        }
        lastIndex, lastStop, added = best.index, best.stop, added + 1
        members[added] = best.index
        picked = true
      end
      if picked and (requireAllTasks
        and allTasksDone(current.done, route, requiredTaskCount)
        or not requireAllTasks and evaluateNode(current.state).complete) then
        break
      end
      if picked and discoverStops and availabilityDirty then break end
    end
    if added == 0 or cost >= bestCost - interruption.minimumImprovementSeconds then
      return nil, added > 0
    end
    return {
      cost = cost,
      depth = base.depth,
      key = childStateKey(current.done, current.state, current.xpState,
        current.point, current.hearthstoneUsed, current.availability,
        availabilityDirty),
      state = current.state,
      xpState = current.xpState,
      point = current.point,
      done = current.done,
      lastIndex = lastIndex,
      path = path,
      hearthstoneUsed = current.hearthstoneUsed,
      availability = current.availability,
      availabilityDirty = availabilityDirty,
      lastStop = lastStop,
      parentSearchTreeID = base.parentSearchTreeID,
      sweepMembers = members,
    }
  end
  local function materialize(node, searchInfo, partial)
    local result = copyRouteMetadata(route, 0)
    local sequence = {}
    local path = node.path
    while path do
      sequence[#sequence + 1] = path
      path = path.previous
    end
    for index = 1, math.floor(#sequence / 2) do
      local opposite = #sequence - index + 1
      sequence[index], sequence[opposite] =
        sequence[opposite], sequence[index]
    end
    local previousPoint = origin
    local travelSeconds, taskSeconds = 0, 0
    for index, pathStep in ipairs(sequence) do
      local sourceStop = pathStep.stop
      local stop = {}
      for key, value in pairs(sourceStop) do stop[key] = value end
      if pathStep.hearthstone then
        stop.hearthstoneBefore = true
      else
        stop.hearthstoneBefore = nil
      end
      stop.estimatedTravelSeconds = pathStep.travelSeconds
      stop.estimatedTaskSeconds = pathStep.taskSeconds
      if pathStep.inventoryRequired and pathStep.inventoryRequired > (stop.objectiveRequired or 0) then
        stop.inventoryRequired = pathStep.inventoryRequired
        stop.inventoryReservations = pathStep.inventoryReservations
        stop.inventoryCurrent = pathStep.inventoryCurrent or 0
        stop.progressText = string.format("%d/%d items reserved for quests",
          math.min(stop.inventoryCurrent, stop.inventoryRequired), stop.inventoryRequired)
        stop.objectiveSatisfied = false
      end
      -- Bag items already cover this collection; the route list hides it
      -- until bag reconciliation finds the items missing again.
      if pathStep.heldItems then
        stop.objectiveSatisfied = true
        stop.heldItemsCovered = true
        if stop.preQuestCollectible then stop.precollectSatisfied = true end
      end
      stop.goalAvailabilityQuestID = nil
      travelSeconds = travelSeconds + pathStep.travelSeconds
      taskSeconds = taskSeconds + pathStep.taskSeconds
      if pathStep.projectedXP ~= nil then stop.projectedXP = pathStep.projectedXP end
      -- A display-only point must not change later XP projections or replay.
      if stop.noLocation then
        stop.simulationPoint = stop.point
        stop.displayPointBorrowed = true
        stop.point = previousPoint
      else
        previousPoint = stop.point
      end
      result[index] = stop
    end
    local finalEvaluation = not requireAllTasks
      and ToDo.GoalModel.EvaluatePlan(plan, node.state) or nil
    if not partial and ((requireAllTasks
      and not allTasksDone(node.done, route, requiredTaskCount))
      or (not requireAllTasks and not finalEvaluation.complete)) then
      return nil, "The selected search path did not satisfy the goal."
    end
    searchInfo.estimatedSeconds = travelSeconds + taskSeconds
    result.goalSearch = searchInfo
    result.estimatedTravelSeconds = travelSeconds
    result.estimatedTaskSeconds = taskSeconds
    result.estimatedTotalSeconds = travelSeconds + taskSeconds
    return result
  end

  local reportCallbacks = {
    -- Tests that only need a feasible route stop at the first one rather
    -- than running branch-and-bound to completion.
    firstSolutionOnly = options.firstSolutionOnly == true,
    onSolution = type(options.onSolution) == "function"
      and options.onSolution or nil,
    onPartialSolution = type(options.onPartialSolution) == "function"
      and options.onPartialSolution or nil,
    onActionCandidate = type(options.onActionCandidate) == "function"
      and options.onActionCandidate or nil,
    onDeadEnd = type(options.onDeadEnd) == "function" and options.onDeadEnd or nil,
  }
  local shouldCancel = type(options.shouldCancel) == "function"
    and options.shouldCancel or nil
  local onSearchWork = type(options.onSearchWork) == "function"
    and options.onSearchWork or nil
  local workSinceYield = 0
  local function markInterrupted(reason, node, message, phase, cursor)
    if interruption.reason then return end
    interruption.reason = reason
    interruption.message = message
    interruption.node = node
    interruption.phase = phase
    interruption.cursor = cursor
  end
  local function stopSearch(reason, node, message, phase, cursor)
    markInterrupted(reason, node, message, phase, cursor)
    limitReached = true
  end
  -- Keep the deepest simulated prefix until a goal-complete route is found.
  local function reportPartial(node, reason)
    if bestRoute then return end
    local partialDepth = reportCallbacks.partialDepth
    if partialDepth and (node.depth < partialDepth
      or node.depth == partialDepth and node.cost >= reportCallbacks.partialCost) then
      return
    end
    local info = searchInfo("partial", false)
    info.partial = true
    info.depthLimitReached = reason == "depthLimit" or nil
    info.bestEstimatedSeconds = node.cost
    info.hearthstoneUsed = node.hearthstoneUsed
    local result, materializeError = materialize(node, info, true)
    if not result then
      searchFailure = { status = "materializeFailed", message = materializeError }
      markInterrupted("materializeFailed", node, materializeError, "nodeProcessing")
      return
    end
    reportCallbacks.partialRoute = result
    reportCallbacks.partialCost = node.cost
    reportCallbacks.partialDepth = node.depth
    if reportCallbacks.onPartialSolution then
      reportCallbacks.onPartialSolution(result, info)
    end
  end
  function reportCallbacks.atDepthLimit(node)
    if candidatePreview or not maxDepth or node.depth < maxDepth then return false end
    reportCallbacks.depthLimitReached = true
    reportPartial(node, "depthLimit")
    return true
  end
  function reportCallbacks.atDeadEnd(node, levelBlocked, applicableActionCount)
    if candidatePreview then return end
    local deadEnd = explainDeadEnd(node, route, plan, actionContext,
      actionEligibilityOptions, firstTransitionError)
    deadEnd.expandedStates = expanded
    deadEnd.applicableActions = applicableActionCount
    deadEnd.levelBlocked = levelBlocked
    if reportCallbacks.onDeadEnd then reportCallbacks.onDeadEnd(deadEnd) end
    searchFailure = { status = "deadEnd", message = deadEnd.message, deadEnd = deadEnd }
    markInterrupted("deadEnd", node, deadEnd.message, "deadEnd")
  end
  function reportCallbacks.atProgress(node)
    if not candidatePreview and partialEveryDepth and node.depth > 0
      and (not reportCallbacks.partialDepth
        or node.depth % partialEveryDepth == 0) then
      reportPartial(node, "progress")
    end
  end
  local function searchCheckpoint(force, node, cursor)
    if shouldCancel and shouldCancel() then
      stopSearch("cancelled", node, nil,
        force and "beforeExpansion" or "candidateScan", cursor)
      return true
    end
    workSinceYield = workSinceYield + 1
    if onSearchWork and (force or workSinceYield >= 8) then
      workSinceYield = 0
      if onSearchWork() == true then
        stopSearch("searchWorkStopped", node, nil,
          force and "beforeExpansion" or "candidateScan", cursor)
        return true
      end
      if shouldCancel and shouldCancel() then
        stopSearch("cancelled", node, nil,
          force and "beforeExpansion" or "candidateScan", cursor)
        return true
      end
    end
    return false
  end
  local function rememberState(node, nodeLowerBound)
    local previousCost = bestCosts[node.key]
    if previousCost ~= nil and previousCost <= node.cost then
      interruption.memoizedStatePrunes =
        interruption.memoizedStatePrunes + 1
      return false, "memoized", nodeLowerBound
    end
    if bestCost < math.huge then
      nodeLowerBound = nodeLowerBound or lowerBoundSeconds(node)
      if nodeLowerBound >= bestCost - interruption.minimumImprovementSeconds then
        interruption.lowerBoundPrunes = interruption.lowerBoundPrunes + 1
        return false, "lowerBound", nodeLowerBound
      end
    end
    if previousCost == nil then
      if memoizedStateCount >= maxMemoizedStates then
        bestCosts = {}
        memoizedStateCount = 0
        memoizationResets = memoizationResets + 1
      end
      memoizedStateCount = memoizedStateCount + 1
      visitedStates = visitedStates + 1
    end
    bestCosts[node.key] = node.cost
    return true, nil, nodeLowerBound
  end

  -- Append the hand-in before queueing so both playable steps are one decision.
  local function completePairedPickup(child)
    local pairKey = child.lastStop.pairedTurnInKey
    local index = actionContext.routeKeyIndices[pairKey]
    local stop = index and route[index]
    if not stop then
      searchFailure = { status = "invalidInput",
        message = "The paired quest hand-in is missing: " .. tostring(pairKey) .. "." }
      return
    end
    actionEligibilityOptions.done = child.done
    actionEligibilityOptions.captureActions = false
    local candidate, candidateError = GoalActionProvider.GetApplicableAction(
      stop, index, child, plan, actionContext, actionEligibilityOptions)
    if not candidate then
      searchFailure = { status = "invalidInput",
        message = candidateError or "The paired quest hand-in is not ready." }
      return
    end
    local actionStop = pointResolution.stop(stop, child.point)
    local estimate, estimateError = GoalActionCost.Estimate(actionStop,
      child.point, travelTime, estimateOptions(child, false))
    local travelSeconds = fastestTravelSeconds(estimate)
    if not travelSeconds then
      searchFailure = { status = "invalidInput",
        message = estimateError or "The paired quest hand-in cannot be estimated." }
      return
    end
    child.cost = child.cost + travelSeconds + estimate.taskSeconds
    child.path = {
      previous = child.path,
      stop = actionStop,
      projectedXP = candidate.projectedXP,
      hearthstone = false,
      travelSeconds = travelSeconds,
      taskSeconds = estimate.taskSeconds,
      heldItems = estimate.heldItems,
    }
    child.availabilityDirty = child.availabilityDirty
      or questAvailabilityChanged(child.state, candidate.state)
    child.state, child.xpState = candidate.state, candidate.xpState
    child.done = markDone(child.done, index)
    child.lastIndex, child.lastStop = index, stop
    child.key = childStateKey(child.done, child.state, child.xpState,
      child.point, child.hearthstoneUsed, child.availability,
      child.availabilityDirty)
    return child
  end

  local scheduleNode
  local function explore(node, scheduleChild)
    if limitReached or searchFailure then return end
    if searchCheckpoint(true, node, node.searchCursor) then return end
    if maxExpansions and expanded >= maxExpansions then
      if not interruption.reason then
        interruption.reason = "maxExpansions"
        interruption.message = limitError()
        interruption.node = node
        interruption.phase = "beforeExpansion"
        interruption.cursor = node.searchCursor
      end
      limitReached = true
      return
    end

    expanded = expanded + 1
    activeStates = activeStates + 1
    if activeStates > peakActiveStates then peakActiveStates = activeStates end
    local nodeEvaluation
    if not requireAllTasks or #plan.goals > 0 then
      nodeEvaluation = evaluateNode(node.state)
    end
    local nodeLowerBound, remainingTasks, remainingTravel
    if searchTree then
      nodeLowerBound, remainingTasks, remainingTravel = lowerBoundSeconds(node)
    end
    if nodeLowerBound and bestCost < math.huge then
      local gap = bestCost - nodeLowerBound
      interruption.lowerBoundGapSamples =
        interruption.lowerBoundGapSamples + 1
      interruption.lowerBoundGapSeconds =
        interruption.lowerBoundGapSeconds + gap
      interruption.maximumLowerBoundGapSeconds =
        math.max(interruption.maximumLowerBoundGapSeconds, gap)
    end
    local treeNode = recordSearchTreeNode(node, "exploring", nodeLowerBound,
      remainingTasks, remainingTravel)
    if reportProgress and expanded % 10 == 0 then
      reportProgress(expanded, searchMetrics(node, nodeEvaluation))
    end

    if nodeComplete(node, nodeEvaluation) then
      if candidatePreview and node.depth == #candidatePreviewPrefix then
        candidatePreviewResult = {
          complete = true,
          state = node.state,
          xpState = node.xpState,
          point = node.point,
          selectedPath = previewPath(node),
          candidates = {},
        }
      end
      if candidatePreview then
        if treeNode then treeNode.status = "candidatePreviewComplete" end
        activeStates = activeStates - 1
        return
      end
      if node.cost < bestCost - interruption.minimumImprovementSeconds then
        local info = searchInfo("bestFound", false)
        info.bestEstimatedSeconds = node.cost
        local result, materializeError = materialize(node, info)
        if not result then
          searchFailure = {
            status = "materializeFailed",
            message = materializeError,
          }
          if not interruption.reason then
            interruption.reason = "materializeFailed"
            interruption.message = materializeError
            interruption.node = node
            interruption.phase = "nodeProcessing"
          end
        else
          bestCost, bestRoute, bestInfo, bestHearthstoneUsed =
            node.cost, result, info, node.hearthstoneUsed
          if treeNode then treeNode.status = "incumbent" end
          if reportCallbacks.onSolution then
            reportCallbacks.onSolution(result, info)
          end
          if reportCallbacks.firstSolutionOnly then
            reportCallbacks.firstSolutionStopped = true
            limitReached = true
          end
          if reportProgress then
            reportProgress(expanded, {
              searchEventType = "incumbent",
              expandedStates = expanded,
              bestEstimatedSeconds = bestCost,
              path = previewPath(node, true),
            })
          end
        end
      end
      if treeNode and treeNode.status == "exploring" then
        treeNode.status = "goal"
      end
      activeStates = activeStates - 1
      return
    end

    if reportCallbacks.atDepthLimit(node) then
      if treeNode then treeNode.status = "depthLimit" end
      activeStates = activeStates - 1
      return
    end
    local remembered, pruneReason =
      rememberState(node, nodeLowerBound)
    if not remembered then
      if treeNode then treeNode.status = "pruned" .. pruneReason end
      activeStates = activeStates - 1
      return
    end
    reportCallbacks.atProgress(node)
    if searchFailure then
      activeStates = activeStates - 1
      return
    end

    if node.availabilityDirty and discoverStops then
      local newStops, availability, discoveryError, discoveryWarning =
        discoverStops(node.state, node.availability, node.lastStop)
      if discoveryError then
        searchFailure = {
          status = "discoveryFailed",
          message = tostring(discoveryError),
        }
        if not interruption.reason then
          interruption.reason = "discoveryFailed"
          interruption.message = tostring(discoveryError)
          interruption.node = node
          interruption.phase = "nodeProcessing"
        end
        if treeNode then treeNode.status = "discoveryFailed" end
        activeStates = activeStates - 1
        return
      end
      if type(availability) ~= "table" or type(availability.available) ~= "table" then
        searchFailure = {
          status = "discoveryFailed",
          message = "Dynamic quest discovery returned an invalid availability snapshot.",
        }
        if not interruption.reason then
          interruption.reason = "discoveryFailed"
          interruption.message = searchFailure.message
          interruption.node = node
          interruption.phase = "nodeProcessing"
        end
        if treeNode then treeNode.status = "discoveryFailed" end
        activeStates = activeStates - 1
        return
      end
      addDiscoveryWarning(discoveryWarning)
      local appended, appendError, travelFailure = appendDiscoveredStops(newStops, node)
      if not appended then
        searchFailure = { status = travelFailure and "travelPreflightFailed"
          or "discoveryFailed", message = appendError, unverifiedTravelTasks = travelFailure }
        if not interruption.reason then
          interruption.reason = searchFailure.status
          interruption.message = appendError
          interruption.node = node
          interruption.phase = "nodeProcessing"
        end
        if treeNode then treeNode.status = "discoveryFailed" end
        activeStates = activeStates - 1
        return
      end
      node.availability = availability
      node.availabilityDirty = false
    end

    local captureCandidates = candidatePreview
      and node.depth == #candidatePreviewPrefix
    local levelGoalIncomplete = hasLevelGoal(plan, nodeEvaluation)
    if captureCandidates then
      candidatePreviewResult = {
        complete = false,
        state = node.state,
        xpState = node.xpState,
        point = node.point,
        selectedPath = previewPath(node),
        candidates = {},
      }
    end
    local forcedChoice = candidatePreview
      and candidatePreviewPrefix[node.depth + 1] or nil
    local nodeCandidateOrder, nodeCandidateMemo, nodeCandidateCount,
      nodeCandidateAt = getNodeCandidateOrder(node)
    if captureCandidates then nodeCandidateMemo = nil end
    if node.depth == 0 and not node.bestFirstSearch then
      rootBranchCount = nodeCandidateCount
      if reportProgress then
        reportProgress(expanded, searchMetrics(node, nodeEvaluation))
      end
    end
    local hasActionCandidate, levelBlocked = false, false
    local sweptIndices = {}
    local applicableActionCount, generatedBranchCount, incumbentPruneCount = 0, 0, 0
    local rootXPGrindBranchPending = false
    local lastCheckedBestCost = bestCost
    local orderPosition = 1
    while orderPosition <= nodeCandidateCount do
      if (requireAllTasks or xpBoundTargetLevel) and bestCost < lastCheckedBestCost then
        lastCheckedBestCost = bestCost
        -- A child may have found a route as cheap as this entire subtree.
        if (nodeLowerBound or lowerBoundSeconds(node))
          >= bestCost - interruption.minimumImprovementSeconds then
          interruption.lowerBoundPrunes =
            interruption.lowerBoundPrunes + 1
          if node.depth == 0 and not node.bestFirstSearch then
            if reportProgress then
              for count = rootBranchesCompleted + 1, rootBranchCount do
                rootBranchesCompleted = count
                reportProgress(expanded, searchMetrics(node, nodeEvaluation))
              end
            else
              rootBranchesCompleted = rootBranchCount
            end
          end
          break
        end
      end
      local index = nodeCandidateAt(orderPosition)
      local stop = route[index]
      local cursor = captureSearchTree and {
        phase = "candidateCheck",
        candidatePosition = orderPosition,
        candidateOrder = nodeCandidateOrder,
        currentRouteKey = stop.routeKey,
      } or nil
      if searchCheckpoint(false, node, cursor) then break end
      local selectedCandidate = not candidatePreview or captureCandidates
        or forcedChoice and stop.routeKey == forcedChoice.routeKey
      if sweptIndices[index] and not candidateDone(node.done, route, index) then
        groupedCandidateSkips = groupedCandidateSkips + 1
      elseif selectedCandidate and not candidateDone(node.done, route, index) then
        local memo = nodeCandidateMemo and nodeCandidateMemo[index]
        local actionCandidate, candidateError, ineligibility
        if memo and not memo.eligible then
          candidateError, ineligibility = memo.candidateError, memo.ineligibility
        else
          actionEligibilityOptions.done = node.done
          actionEligibilityOptions.captureActions = captureCandidates
          actionCandidate, candidateError, ineligibility =
            GoalActionProvider.GetApplicableAction(stop, index, node, plan,
              actionContext, actionEligibilityOptions)
        end
        if ineligibility == "levelBlocked" then levelBlocked = true end
        if candidateError and not firstTransitionError then
          firstTransitionError = candidateError
        end
        if actionCandidate then
          hasActionCandidate = true
          applicableActionCount = applicableActionCount + 1
          local costEstimate, costError, availableTaskSeconds, resolvedPoint
          if memo then
            costEstimate, costError, availableTaskSeconds, resolvedPoint =
              memo.estimate, memo.costError, memo.availableTaskSeconds,
              memo.resolvedPoint
          else
            costEstimate, costError, availableTaskSeconds, resolvedPoint =
              GoalActionCost.Estimate(stop, node.point, travelTime,
                estimateOptions(node))
          end
          local actionStop = pointResolution.stop(stop,
            costEstimate and costEstimate.point or resolvedPoint)
          if reportCallbacks.onActionCandidate then
            local estimatedTravelSeconds = fastestTravelSeconds(costEstimate)
            reportCallbacks.onActionCandidate({
              expandedStates = expanded,
              prefix = previewPath(node),
              candidateOrderPosition = orderPosition,
              candidateOrderCount = nodeCandidateCount,
              routeKey = stop.routeKey,
              kind = stop.kind,
              task = stop.questTitle or stop.objectiveText
                or stop.name or stop.routeKey,
              currentPoint = {
                c = node.point.c,
                x = node.point.x,
                y = node.point.y,
              },
              point = actionStop.point and {
                c = actionStop.point.c,
                x = actionStop.point.x,
                y = actionStop.point.y,
              } or nil,
              estimatedTravelSeconds = estimatedTravelSeconds,
              estimatedTaskSeconds = costEstimate
                and costEstimate.taskSeconds or availableTaskSeconds,
              travelEstimateError = costError,
            })
          end
          local pointError
          actionCandidate, pointError = pointResolution.action(actionCandidate, stop,
            actionStop, node)
          if not actionCandidate then
            if not firstTransitionError then firstTransitionError = pointError end
          elseif not costEstimate then
            unestimatedCandidateCount = unestimatedCandidateCount + 1
            if not firstTransitionError then firstTransitionError = costError end
            if candidatePreview then
              local previewCandidate = {
                routeKey = stop.routeKey,
                stop = previewStop(actionStop),
                actions = actionCandidate.actions,
                state = actionCandidate.state,
                xpState = actionCandidate.xpState,
                point = node.point,
                hearthstone = false,
                estimatedTaskSeconds = availableTaskSeconds,
                travelEstimateError = costError,
              }
              if captureCandidates then
                candidatePreviewResult.candidates[
                  #candidatePreviewResult.candidates + 1
                ] = previewCandidate
              elseif forcedChoice.hearthstone == false then
                local done = markDone(node.done, index)
                local availabilityDirty =
                  questAvailabilityChanged(node.state, actionCandidate.state)
                local key = childStateKey(done,
                  actionCandidate.state, actionCandidate.xpState, node.point,
                  node.hearthstoneUsed, node.availability, availabilityDirty)
                local child = {
                  cost = node.cost,
                  depth = node.depth + 1,
                  key = key,
                  state = actionCandidate.state,
                  xpState = actionCandidate.xpState,
                  point = node.point,
                  done = done,
                  lastIndex = index,
                  path = {
                    previous = node.path,
                    stop = actionStop,
                    projectedXP = actionCandidate.projectedXP,
                    hearthstone = false,
                    travelSeconds = nil,
                    taskSeconds = availableTaskSeconds,
                    inventoryRequired = actionCandidate.inventoryRequired,
                    inventoryReservations = actionCandidate.inventoryReservations,
                    inventoryCurrent = actionCandidate.inventoryCurrent,
                    travelEstimateError = costError,
                  },
                  hearthstoneUsed = node.hearthstoneUsed,
                  availability = node.availability,
                  availabilityDirty = availabilityDirty,
                  lastStop = stop,
                }
                child.searchCursor = captureSearchTree and {
                  phase = "afterBranch",
                  candidatePosition = orderPosition,
                  candidateOrder = nodeCandidateOrder,
                  currentRouteKey = stop.routeKey,
                } or nil
                scheduleChild(child)
              end
            end
          else
            local travelChoices = costEstimate.travelChoices
            if candidatePreview and not captureCandidates then
              for choiceIndex = #travelChoices, 1, -1 do
                if travelChoices[choiceIndex].hearthstone
                  ~= forcedChoice.hearthstone then
                  table.remove(travelChoices, choiceIndex)
                end
              end
            end
            for travelChoicePosition, travelChoice in ipairs(travelChoices) do
              local cost = node.cost + travelChoice.seconds
                + costEstimate.taskSeconds
              if cost < bestCost - interruption.minimumImprovementSeconds then
                generatedBranchCount = generatedBranchCount + 1
                local done = markDone(node.done, index)
                local hearthstoneUsed =
                  node.hearthstoneUsed or travelChoice.hearthstone
                local nextPoint = actionCandidate.noLocation
                  and node.point or costEstimate.point
                local availabilityDirty =
                  questAvailabilityChanged(node.state, actionCandidate.state)
                local key = childStateKey(done,
                  actionCandidate.state, actionCandidate.xpState, nextPoint,
                  hearthstoneUsed, node.availability, availabilityDirty)
                local child = {
                  cost = cost,
                  depth = node.depth + 1,
                  key = key,
                  state = actionCandidate.state,
                  xpState = actionCandidate.xpState,
                  point = nextPoint,
                  done = done,
                  lastIndex = index,
                  path = {
                    previous = node.path,
                    stop = actionStop,
                    projectedXP = actionCandidate.projectedXP,
                    hearthstone = travelChoice.hearthstone,
                    travelSeconds = travelChoice.seconds,
                    taskSeconds = costEstimate.taskSeconds,
                    heldItems = costEstimate.heldItems,
                    inventoryRequired = actionCandidate.inventoryRequired,
                    inventoryReservations = actionCandidate.inventoryReservations,
                    inventoryCurrent = actionCandidate.inventoryCurrent,
                  },
                  hearthstoneUsed = hearthstoneUsed,
                  availability = node.availability,
                  availabilityDirty = availabilityDirty,
                  lastStop = stop,
                  parentSearchTreeID = treeNode and treeNode.id
                    or node.searchTreeID,
                }
                child.searchCursor = captureSearchTree and {
                  phase = "afterBranch",
                  candidatePosition = orderPosition,
                  candidateOrder = nodeCandidateOrder,
                  currentRouteKey = stop.routeKey,
                  travelChoices = travelChoices,
                  travelChoicePosition = travelChoicePosition,
                } or nil
                if captureCandidates then
                  candidatePreviewResult.candidates[
                    #candidatePreviewResult.candidates + 1
                  ] = {
                    routeKey = stop.routeKey,
                    stop = previewStop(actionStop),
                    actions = actionCandidate.actions,
                    state = actionCandidate.state,
                    xpState = actionCandidate.xpState,
                    point = child.point,
                    hearthstone = travelChoice.hearthstone,
                    estimatedTaskSeconds = costEstimate.taskSeconds,
                    estimatedTravelSeconds = travelChoice.seconds,
                  }
                else
                  local sweep, sweepFormed = buildSweepChild(child, stop)
                  if sweep then
                    generatedBranchCount = generatedBranchCount + 1
                    sweep.searchCursor = child.searchCursor
                    for _, member in ipairs(sweep.sweepMembers) do
                      sweptIndices[member] = true
                    end
                    scheduleChild(sweep)
                  elseif not sweepFormed
                    and child.cost < bestCost - interruption.minimumImprovementSeconds then
                    scheduleChild(child)
                  end
                end
                if limitReached or searchFailure then break end
              else
                incumbentPruneCount = incumbentPruneCount + 1
                interruption.incumbentBranchPrunes =
                  interruption.incumbentBranchPrunes + 1
                if treeNode then
                  recordSearchTreeNode({
                    depth = node.depth + 1,
                    cost = cost,
                    path = {
                      stop = actionStop,
                      taskSeconds = costEstimate.taskSeconds,
                      travelSeconds = travelChoice.seconds,
                      hearthstone = travelChoice.hearthstone,
                    },
                    parentSearchTreeID = treeNode.id,
                  }, "prunedByIncumbentBranch", cost)
                end
              end
            end
          end
        end
      end
      if limitReached or searchFailure then break end
      if node.depth == 0 and not node.bestFirstSearch then
        if orderPosition == nodeCandidateCount and requireAllTasks
          and getXPGrindAction and not hasActionCandidate and levelBlocked then
          rootBranchCount = rootBranchCount + 1
          rootXPGrindBranchPending = true
        end
        rootBranchesCompleted = rootBranchesCompleted + 1
        if reportProgress then
          reportProgress(expanded, searchMetrics(node, nodeEvaluation))
        end
      end
      orderPosition = orderPosition + 1
    end

    local canUseXPGrind = requireAllTasks or levelGoalIncomplete
    local forcedXPGrind = canUseXPGrind and candidatePreview
      and not captureCandidates and forcedChoice
      and type(forcedChoice.routeKey) == "string"
      and forcedChoice.routeKey:match("^xp-grind:")
    if canUseXPGrind and getXPGrindAction and not hasActionCandidate
      and (levelBlocked or levelGoalIncomplete or forcedXPGrind) then
      local grindOK, grindStop, grindError = pcall(getXPGrindAction,
        node.state, node.xpState, node.point, plan)
      if not grindOK then
        grindError = "XP-grind action creation failed: " .. tostring(grindStop)
        grindStop = nil
      end
      if type(grindStop) ~= "table" or grindStop.kind ~= "xpGrind" then
        if not firstTransitionError then
          firstTransitionError = tostring(grindError
            or "The XP-grind action could not be created.")
        end
      elseif not forcedChoice or forcedXPGrind
          and forcedChoice.routeKey == grindStop.routeKey then
        local grindActions = captureCandidates and {} or nil
        local actionState, actionXPState, grindXP, transitionError =
          GoalActionModel.ApplyStop(node.state, grindStop, node.xpState,
            actionContext.catalog, true, xpProjectionCache, grindActions, {
              copyOnWrite = true,
              captureActions = captureCandidates,
            })
        if not actionState then
          if not firstTransitionError then
            firstTransitionError = transitionError
              or "The XP-grind action could not be simulated."
          end
        elseif actionState.level <= node.state.level then
          if not firstTransitionError then
            firstTransitionError =
              "The XP-grind action did not project a player level-up."
          end
        else
          local costEstimate, costError, availableTaskSeconds, resolvedPoint =
            GoalActionCost.Estimate(grindStop, node.point, travelTime,
              estimateOptions(node))
          local actionStop = pointResolution.stop(grindStop,
            costEstimate and costEstimate.point or resolvedPoint)
          if not costEstimate then
            unestimatedCandidateCount = unestimatedCandidateCount + 1
            if not firstTransitionError then firstTransitionError = costError end
            if captureCandidates then
              candidatePreviewResult.candidates[
                #candidatePreviewResult.candidates + 1
              ] = {
                routeKey = grindStop.routeKey,
                stop = previewStop(actionStop),
                actions = grindActions,
                state = actionState,
                xpState = actionXPState,
                point = node.point,
                hearthstone = false,
                estimatedTaskSeconds = availableTaskSeconds,
                travelEstimateError = costError,
              }
            elseif forcedXPGrind and forcedChoice.hearthstone == false then
              local key = childStateKey(node.done, actionState,
                actionXPState, node.point, node.hearthstoneUsed,
                node.availability, true)
              local child = {
                cost = node.cost,
                depth = node.depth + 1,
                key = key,
                state = actionState,
                xpState = actionXPState,
                point = node.point,
                done = node.done,
                lastIndex = node.lastIndex,
                path = {
                  previous = node.path,
                  stop = actionStop,
                  projectedXP = grindXP,
                  hearthstone = false,
                  travelSeconds = nil,
                  taskSeconds = availableTaskSeconds,
                  travelEstimateError = costError,
                },
                hearthstoneUsed = node.hearthstoneUsed,
                availability = node.availability,
                availabilityDirty = true,
                lastStop = grindStop,
              }
              child.searchCursor = captureSearchTree and {
                phase = "afterBranch",
                candidatePosition = nodeCandidateCount,
                candidateOrder = nodeCandidateOrder,
                currentRouteKey = grindStop.routeKey,
              } or nil
              scheduleChild(child)
            end
          else
            local travelChoices = costEstimate.travelChoices
            if candidatePreview and not captureCandidates then
              for choiceIndex = #travelChoices, 1, -1 do
                if travelChoices[choiceIndex].hearthstone
                  ~= forcedChoice.hearthstone then
                  table.remove(travelChoices, choiceIndex)
                end
              end
            end
            for travelChoicePosition, travelChoice in ipairs(travelChoices) do
              local cost = node.cost + travelChoice.seconds
                + costEstimate.taskSeconds
              if cost < bestCost - interruption.minimumImprovementSeconds then
                generatedBranchCount = generatedBranchCount + 1
                local hearthstoneUsed =
                  node.hearthstoneUsed or travelChoice.hearthstone
                local nextPoint = costEstimate.point
                local key = childStateKey(node.done, actionState,
                  actionXPState, nextPoint, hearthstoneUsed, node.availability,
                  true)
                local child = {
                  cost = cost,
                  depth = node.depth + 1,
                  key = key,
                  state = actionState,
                  xpState = actionXPState,
                  point = nextPoint,
                  done = node.done,
                  lastIndex = node.lastIndex,
                  path = {
                    previous = node.path,
                    stop = actionStop,
                    projectedXP = grindXP,
                    hearthstone = travelChoice.hearthstone,
                    travelSeconds = travelChoice.seconds,
                    taskSeconds = costEstimate.taskSeconds,
                  },
                  hearthstoneUsed = hearthstoneUsed,
                  availability = node.availability,
                  availabilityDirty = true,
                  lastStop = grindStop,
                  parentSearchTreeID = treeNode and treeNode.id
                    or node.searchTreeID,
                }
                child.searchCursor = captureSearchTree and {
                  phase = "afterBranch",
                  candidatePosition = nodeCandidateCount,
                  candidateOrder = nodeCandidateOrder,
                  currentRouteKey = grindStop.routeKey,
                  travelChoices = travelChoices,
                  travelChoicePosition = travelChoicePosition,
                } or nil
                if captureCandidates then
                  candidatePreviewResult.candidates[
                    #candidatePreviewResult.candidates + 1
                  ] = {
                    routeKey = grindStop.routeKey,
                    stop = previewStop(actionStop),
                    actions = grindActions,
                    state = actionState,
                    xpState = actionXPState,
                    point = child.point,
                    hearthstone = travelChoice.hearthstone,
                    estimatedTaskSeconds = costEstimate.taskSeconds,
                    estimatedTravelSeconds = travelChoice.seconds,
                  }
                else
                  scheduleChild(child)
                end
                if limitReached or searchFailure then break end
              else
                incumbentPruneCount = incumbentPruneCount + 1
                interruption.incumbentBranchPrunes =
                  interruption.incumbentBranchPrunes + 1
                if treeNode then
                  recordSearchTreeNode({
                    depth = node.depth + 1,
                    cost = cost,
                    path = {
                      stop = actionStop,
                      taskSeconds = costEstimate.taskSeconds,
                      travelSeconds = travelChoice.seconds,
                      hearthstone = travelChoice.hearthstone,
                    },
                    parentSearchTreeID = treeNode.id,
                  }, "prunedByIncumbentBranch", cost)
                end
              end
            end
          end
        end
      end
    end

    if rootXPGrindBranchPending and not node.bestFirstSearch
      and not limitReached and not searchFailure then
      rootBranchesCompleted = rootBranchesCompleted + 1
      if reportProgress then
        reportProgress(expanded, searchMetrics(node, nodeEvaluation))
      end
    end
    if generatedBranchCount == 0 and incumbentPruneCount == 0
      and not limitReached and not searchFailure then
      reportCallbacks.atDeadEnd(node, levelBlocked, applicableActionCount)
    end

    if treeNode then
      treeNode.candidateCount = nodeCandidateCount
      treeNode.applicableActionCount = applicableActionCount
      treeNode.generatedBranchCount = generatedBranchCount
      treeNode.incumbentPruneCount = incumbentPruneCount
      treeNode.status = limitReached and "interrupted"
        or searchFailure and "interrupted"
        or generatedBranchCount == 0 and incumbentPruneCount > 0
          and "prunedByIncumbent"
        or generatedBranchCount == 0 and "deadEnd"
        or "expanded"
      if treeNode.status == "interrupted" then
        treeNode.interruptionReason = interruption.reason
      end
    end
    activeStates = activeStates - 1
  end

  local frontier, bestQueuedCosts = {}, {}
  local queueOrder = 0
  scheduleNode = function(node)
    if limitReached or searchFailure then return end
    if not candidatePreview and node.lastStop and node.lastStop.pairedTurnInKey then
      node = completePairedPickup(node)
      if not node then return end
    end
    if maxDepth or candidatePreview then
      node.key = node.key .. ":" .. tostring(node.depth)
    end
    if not bestFirstSearch then
      explore(node, scheduleNode)
      return
    end
    local queuedCost = bestQueuedCosts[node.key]
    local exploredCost = bestCosts[node.key]
    if queuedCost ~= nil and queuedCost <= node.cost
      or exploredCost ~= nil and exploredCost <= node.cost then
      interruption.memoizedStatePrunes =
        interruption.memoizedStatePrunes + 1
      return
    end
    local lowerBound = lowerBoundSeconds(node)
    if bestCost < math.huge
      and lowerBound >= bestCost - interruption.minimumImprovementSeconds then
      interruption.lowerBoundPrunes = interruption.lowerBoundPrunes + 1
      return
    end
    if queuedStates >= maxQueuedStates then
      stopSearch("maxQueuedStates", node, string.format(
        "Goal search reached its %d-state queue limit.", maxQueuedStates),
        "queueInsertion", node.searchCursor)
      return
    end
    queueOrder = queueOrder + 1
    node.bestFirstSearch = true
    node.priority = searchAlgorithm == "aStar" and lowerBound or node.cost
    node.queueOrder = queueOrder
    bestQueuedCosts[node.key] = node.cost
    heapPush(frontier, node)
    queuedStates = #frontier
    peakQueuedStates = math.max(peakQueuedStates, queuedStates)
  end

  local searchStartedAt = searchTimingClock and searchTimingClock()
  searchTimingActive = searchStartedAt ~= nil
  scheduleNode(startNode)
  if bestFirstSearch then
    while #frontier > 0 and not limitReached and not searchFailure do
      local node = heapPop(frontier)
      queuedStates = #frontier
      if bestQueuedCosts[node.key] == node.cost then
        bestQueuedCosts[node.key] = nil
        local exploredCost = bestCosts[node.key]
        if exploredCost ~= nil and exploredCost <= node.cost then
          interruption.memoizedStatePrunes =
            interruption.memoizedStatePrunes + 1
        elseif searchAlgorithm == "aStar" and bestCost < math.huge
          and node.priority >= bestCost - interruption.minimumImprovementSeconds then
          interruption.lowerBoundPrunes =
            interruption.lowerBoundPrunes + queuedStates + 1
          frontier = {}
          queuedStates = 0
        else
          explore(node, scheduleNode)
        end
      end
    end
  end
  searchTimingActive = false
  if searchStartedAt then
    searchElapsedSeconds = math.max(0, searchTimingClock() - searchStartedAt)
  end
  if candidatePreview then
    local info = searchInfo(candidatePreviewResult
      and "candidatePreview" or "candidatePreviewUnavailable", false)
    info.candidatePreview = candidatePreviewResult
    if candidatePreviewResult then return nil, info end
    local step = #candidatePreviewPrefix + 1
    return nil, info, "The selected task path is no longer available at step "
      .. tostring(step) .. "."
  end
  local info
  if shouldCancel and shouldCancel() then
    local retained = bestRoute or reportCallbacks.partialRoute
    info = searchInfo(bestRoute and "bestFound" or retained and "partial" or "cancelled", false)
    info.partial = not bestRoute and retained and true or nil
    info.depthLimitReached = reportCallbacks.depthLimitReached
    info.bestEstimatedSeconds = bestRoute and bestCost or reportCallbacks.partialCost
    info.hearthstoneUsed = bestRoute and bestHearthstoneUsed
      or retained and retained.goalSearch.hearthstoneUsed
    info.cancelled = true
    if retained then
      retained.goalSearch = info
      return retained, info, "Goal search was cancelled for a fresh route build."
    end
    return nil, info, "Goal search was cancelled for a fresh route build."
  end
  if searchFailure then
    info = searchInfo(searchFailure.status, false)
    info.unverifiedTravelTasks = searchFailure.unverifiedTravelTasks
    info.deadEnd = searchFailure.deadEnd
    info.bestEstimatedSeconds = bestCost < math.huge and bestCost or nil
    info.hearthstoneUsed = bestHearthstoneUsed
    if bestRoute and searchFailure.status ~= "travelPreflightFailed" then
      return bestRoute, info, searchFailure.message
    end
    return nil, info, searchFailure.message
  end
  if bestRoute then
    local exact = not limitReached and not reportCallbacks.depthLimitReached
      and interruption.minimumImprovementSeconds == 0
      and unestimatedCandidateCount == 0 and groupedCandidateSkips == 0
    info = searchInfo(exact and "optimalWithinCandidates" or "bestFound", exact)
    info.depthLimitReached = reportCallbacks.depthLimitReached
    info.bestEstimatedSeconds = bestCost
    info.estimatedSeconds = bestCost
    info.hearthstoneUsed = bestHearthstoneUsed
    info.firstSolutionOnly = reportCallbacks.firstSolutionStopped or nil
    bestRoute.goalSearch = info
    return bestRoute, info, limitReached
      and not reportCallbacks.firstSolutionStopped and limitError() or nil
  end
  if reportCallbacks.partialRoute then
    if not limitReached then
      if reportCallbacks.partialRoute.goalSearch.depthLimitReached then
        markInterrupted("maxDepth", nil, string.format(
          "Goal search reached its %d-action depth limit.", maxDepth), "depthLimit")
      else
        markInterrupted("searchExhausted", nil,
          "No goal-complete route was found.", "searchExhausted")
      end
    end
    info = searchInfo("partial", false)
    info.partial = true
    info.depthLimitReached = reportCallbacks.depthLimitReached
    info.bestEstimatedSeconds = reportCallbacks.partialCost
    info.estimatedSeconds = reportCallbacks.partialCost
    info.hearthstoneUsed = reportCallbacks.partialRoute.goalSearch.hearthstoneUsed
    reportCallbacks.partialRoute.goalSearch = info
    return reportCallbacks.partialRoute, info, limitReached and limitError() or nil
  end
  if limitReached then
    return nil, searchInfo("limit", false), limitError()
  end

  local message = "No feasible sequence of currently collected tasks reaches the selected goals."
  if firstTransitionError then message = message .. " " .. tostring(firstTransitionError) end
  return nil, searchInfo("unreachable", unestimatedCandidateCount == 0), message
end

-- Runs SearchRoute over the stops left by options.removeExcluded(stops). When
-- options.exclusionRevision() changes mid-search (a task was blacklisted), the
-- run is abandoned, including its incumbent and cost bound, and the search
-- restarts over the remaining stops. options.createDiscoverStops supplies a
-- fresh discovery function for each run.
function GoalPlanner.SearchRouteWithExclusions(
    route, plan, state, origin, travelTime, options)
  options = options or {}
  local removeExcluded = options.removeExcluded
  local exclusionRevision = options.exclusionRevision
  if type(removeExcluded) ~= "function" or type(exclusionRevision) ~= "function" then
    return GoalPlanner.SearchRoute(route, plan, state, origin, travelTime, options)
  end
  local restarts = 0
  while true do
    local revision = exclusionRevision()
    local runOptions = {}
    for key, value in pairs(options) do runOptions[key] = value end
    if type(options.potentialStops) == "table" then
      runOptions.potentialStops = removeExcluded(options.potentialStops)
    end
    local discover = type(options.createDiscoverStops) == "function"
      and options.createDiscoverStops() or options.discoverStops
    if type(discover) == "function" then
      runOptions.discoverStops = function(...)
        local stops, availability, reason = discover(...)
        if type(stops) == "table" then stops = removeExcluded(stops) end
        return stops, availability, reason
      end
    end
    local excludedMidSearch = false
    runOptions.shouldCancel = function()
      if exclusionRevision() ~= revision then
        excludedMidSearch = true
        return true
      end
      return type(options.shouldCancel) == "function" and options.shouldCancel() == true
    end
    local result, info, failure = GoalPlanner.SearchRoute(
      removeExcluded(route), plan, state, origin, travelTime, runOptions)
    if exclusionRevision() ~= revision then excludedMidSearch = true end
    if not excludedMidSearch then
      if type(info) == "table" and restarts > 0 then info.exclusionRestarts = restarts end
      return result, info, failure
    end
    restarts = restarts + 1
    if type(options.onExclusionRestart) == "function" then
      options.onExclusionRestart(restarts)
    end
  end
end

-- Replays a published candidate against a newer character snapshot. Unlike
-- search memoization, this checks every dependency and availability gate.
function GoalPlanner.ValidateRoute(route, plan, state, origin, travelTime, options)
  options = options or {}
  if type(route) ~= "table" or type(state) ~= "table"
    or type(origin) ~= "table" or type(travelTime) ~= "function" then
    return nil, "A route, character state, origin and travel model are required."
  end
  if state.simulationReady ~= true then
    return nil, "The current character state is not ready for route validation."
  end
  if options.requireAllTasks and type(options.tasks) ~= "table" then
    return nil, "The selected tasks are required to validate an all-task route."
  end
  local tasks, preparationError, regions = ToDo.DungeonTravel.Prepare(options.tasks or route)
  if not tasks then return nil, preparationError end
  local conditionalTasks
  conditionalTasks, preparationError = ToDo.DungeonTravel.Prepare(
    options.conditionalTasks or {}, regions)
  if not conditionalTasks then return nil, preparationError end
  origin = ToDo.DungeonTravel.Origin(origin, regions, tasks)
  travelTime = ToDo.DungeonTravel.Wrap(travelTime)
  local travelTimeForState = ToDo.DungeonTravel.Wrap(options.travelTimeForState)
  local ok, current = pcall(ToDo.ActionState.Create, state)
  if not ok then return nil, "Could not initialize route validation: " .. tostring(current) end
  local xpState = current.xpState or options.initialXPState
  if xpState then
    local reason
    xpState, reason = ToDo.QuestXPProjection.CopyState(xpState)
    if not xpState then return nil, reason end
  end
  local function taskIdentity(stop)
    if type(stop) ~= "table" then return nil end
    if type(stop.routeKey) == "string" and stop.routeKey ~= "" then
      return "route:" .. stop.routeKey
    end
    local id = stop.kind == "flightPath" and tonumber(stop.flightPathID or stop.nodeID)
      or stop.kind == "classSkill" and tonumber(stop.spellID)
    if number(id) and id > 0 and id == math.floor(id) then
      return stop.kind .. ":" .. tostring(id)
    end
  end
  local sources, byKey = {}, {}
  local function addSource(stop)
    local key = taskIdentity(stop)
    if key and not byKey[key] then
      byKey[key] = stop
      sources[#sources + 1] = stop
    end
  end
  for _, stop in ipairs(tasks) do addSource(stop) end
  for _, stop in ipairs(conditionalTasks) do addSource(stop) end
  local candidate, seen = {}, {}
  for index, stop in ipairs(route) do
    local key = taskIdentity(stop)
    if not key then
      return nil, "Route step " .. tostring(index) .. " has a missing identity (kind: "
        .. tostring(type(stop) == "table" and stop.kind or "unknown") .. ")."
    end
    if seen[key] then
      return nil, "Route step " .. tostring(index) .. " has a duplicate identity: " .. key .. "."
    end
    seen[key] = true
    local copy = {}
    for field, value in pairs(stop) do copy[field] = value end
    local fresh = byKey[key]
    if fresh then
      for _, field in ipairs({
        "objectiveCurrent", "objectiveCurrentKnown", "objectiveRequired",
        "objectiveText", "progressText", "estimatedTaskSeconds",
        "goalAvailabilityQuestID",
      }) do
        copy[field] = fresh[field]
      end
    end
    candidate[#candidate + 1] = copy
    if not fresh then addSource(copy) end
  end
  -- The candidate's selected points and refreshed objective progress must be
  -- used by both eligibility checks and transition simulation.
  local actionStops = {}
  for _, stop in ipairs(candidate) do actionStops[#actionStops + 1] = stop end
  for _, stop in ipairs(sources) do
    if not seen[taskIdentity(stop)] then actionStops[#actionStops + 1] = stop end
  end
  local context = GoalActionProvider.CreateContext(actionStops)
  local done = {}
  local eligibility = {
    isDone = function(index) return done[index] == true end,
    xpProjectionCache = {},
  }
  local duration = createTaskDurationEstimator(actionStops)
  local availability = options.initialAvailability
  local discover = options.discoverStops
  if discover and (type(availability) ~= "table"
    or type(availability.available) ~= "table") then
    return nil, "Current quest availability is unavailable."
  end
  local result = copyRouteMetadata(route, 0)
  local point, hearthstoneUsed = origin, false
  local goalPlan = ToDo.GoalModel.NormalizePlan(plan)
  local evaluation = ToDo.GoalModel.EvaluatePlan(goalPlan, current)
  local goalReached = not options.requireAllTasks and evaluation.complete
  for index, stop in ipairs(candidate) do
    if goalReached then break end
    if type(options.onWork) == "function" then
      local valid, reason = options.onWork(index)
      if valid == false then return nil, reason or "Character state changed during validation." end
    end
    local node = { state = current, xpState = xpState, point = point,
      availability = availability }
    local action, actionError, ineligibility =
      GoalActionProvider.GetApplicableAction(stop, index, node, goalPlan, context, eligibility)
    if not action then
      return nil, "Route step " .. tostring(index) .. " is no longer eligible: "
        .. tostring(actionError or ineligibility or stop.routeKey)
    end
    local travelOrigin = point
    if stop.hearthstoneBefore then
      if hearthstoneUsed or options.hearthstoneAvailable ~= true
        or not hasRoutePoint(options.hearthstoneDestination) then
        return nil, "The planned hearthstone use is no longer available."
      end
      travelOrigin = options.hearthstoneDestination
      hearthstoneUsed = true
    end
    local estimate, estimateError = GoalActionCost.Estimate(stop, travelOrigin, travelTime, {
      taskSecondsForState = duration.forState,
      playerLevel = current.level,
      travelTimeForState = travelTimeForState,
      flightPathState = current,
    })
    if not estimate or not estimate.travelChoices[1] then
      return nil, "Route step " .. tostring(index) .. " has no usable cost: "
        .. tostring(estimateError)
    end
    stop.estimatedTravelSeconds = estimate.travelChoices[1].seconds
      + (stop.hearthstoneBefore and 10 or 0)
    stop.estimatedTaskSeconds = estimate.taskSeconds
    stop.projectedXP = action.projectedXP
    if action.inventoryRequired and action.inventoryRequired > (stop.objectiveRequired or 0) then
      stop.inventoryRequired = action.inventoryRequired
      stop.inventoryReservations = action.inventoryReservations
      stop.inventoryCurrent = action.inventoryCurrent or 0
      stop.objectiveSatisfied = stop.inventoryCurrent >= stop.inventoryRequired
      stop.progressText = string.format("%d/%d items reserved for quests",
        math.min(stop.inventoryCurrent, stop.inventoryRequired), stop.inventoryRequired)
    else
      stop.inventoryRequired, stop.inventoryReservations, stop.inventoryCurrent = nil, nil, nil
    end
    done[index] = true
    result[#result + 1] = stop
    local previousState = current
    current, xpState = action.state, action.xpState
    if stop.noLocation ~= true then point = estimate.point end
    if discover and questAvailabilityChanged(previousState, current) then
      local newStops, nextAvailability, discoveryError =
        discover(current, availability, stop)
      if discoveryError or type(newStops) ~= "table"
        or type(nextAvailability) ~= "table"
        or type(nextAvailability.available) ~= "table" then
        return nil, "Quest availability could not be validated: "
          .. tostring(discoveryError or "incomplete discovery result")
      end
      newStops, preparationError = ToDo.DungeonTravel.Prepare(newStops, regions)
      if not newStops then return nil, tostring(preparationError) end
      local appended, appendError =
        GoalActionProvider.AppendDiscoveredStops(actionStops, context, newStops)
      if appended == nil then return nil, tostring(appendError) end
      availability = nextAvailability
    end
    evaluation = ToDo.GoalModel.EvaluatePlan(goalPlan, current)
    goalReached = not options.requireAllTasks and evaluation.complete
  end
  if not options.partial then
    if options.requireAllTasks then
      for _, stop in ipairs(tasks) do
        local key = taskIdentity(stop)
        if stop.goalOptional ~= true and (not key or not seen[key]) then
          return nil, "The route no longer contains required task "
            .. tostring(key or stop.routeKey or stop.kind) .. "."
        end
      end
    elseif not goalReached then
      return nil, "The route no longer reaches the selected goal."
    end
  end
  updateRouteTotals(result, xpState)
  return result, nil, evaluation, goalReached
end

function GoalPlanner.ReplayRoutePrefix(
  route, state, initialXPState, completedSteps, collectStates)
  if type(route) ~= "table" or type(state) ~= "table"
    or not number(completedSteps) or completedSteps < 0
    or completedSteps ~= math.floor(completedSteps)
    or completedSteps > #route then
    return nil, nil, nil,
      "A valid route, state, and completed-step count are required."
  end

  local copied, currentState = pcall(ToDo.ActionState.Create, state)
  if not copied then
    return nil, nil, nil, "Could not initialize route replay: "
      .. tostring(currentState)
  end
  local xpState
  if initialXPState ~= nil then
    local copyError
    xpState, copyError = ToDo.QuestXPProjection.CopyState(initialXPState)
    if not xpState then return nil, nil, nil, copyError end
  end

  local catalog = GoalActionProvider.CreateContext(route).catalog
  local xpProjectionCache = {}
  local point
  local stateEntries
  if collectStates == true then
    stateEntries = { { state = currentState, xpState = xpState } }
  end
  for index = 1, completedSteps do
    local stop = route[index]
    if type(stop) ~= "table" then
      return nil, nil, nil, "Route step " .. tostring(index) .. " is invalid."
    end
    local nextState, nextXPState, _, transitionError = GoalActionModel.ApplyStop(
      currentState,
      stop,
      xpState,
      catalog,
      true,
      xpProjectionCache
    )
    if not nextState then
      return nil, nil, nil, "Could not replay route step " .. tostring(index)
        .. ": " .. tostring(transitionError or "task simulation failed.")
    end
    currentState = nextState
    if nextXPState ~= nil then xpState = nextXPState end
    if type(stop.point) == "table" then point = stop.point end
    if stateEntries then
      stateEntries[index + 1] = {
        state = currentState,
        xpState = xpState,
        point = point,
      }
    end
  end
  return currentState, xpState, point, nil, stateEntries
end

function GoalPlanner.TrimRoute(route, plan, state, initialXPState)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  local evaluation = ToDo.GoalModel.EvaluatePlan(plan, state)
  if not evaluation.active then return route, evaluation end
  if evaluation.complete then
    local empty = copyRouteMetadata(route, 0)
    updateRouteTotals(empty)
    return empty, evaluation
  end

  if state and state.simulationRequested and not state.simulationReady then
    return route, evaluation,
      state.captureWarning or "The hydrated character state is unavailable."
  end
  local simulateTransitions = state and state.simulationRequested == true
  local current = {
    level = tonumber(state and state.level),
    completedQuests = {},
    booksHandedIn = tonumber(state and state.booksHandedIn),
  }
  for questID, complete in pairs(type(state) == "table"
      and type(state.completedQuests) == "table" and state.completedQuests or {}) do
    if complete == true then current.completedQuests[questID] = true end
  end
  local xpState
  if hasLevelGoal(plan, evaluation) then
    local selectedXPState = simulateTransitions and state.xpState or initialXPState
    if type(selectedXPState) ~= "table" then
      return route, evaluation, "Current XP is unavailable for the level goal."
    end
    local copied, copyError = ToDo.QuestXPProjection.CopyState(selectedXPState)
    if not copied then return route, evaluation, copyError end
    xpState = copied
    current.level = xpState.level
  end
  local transitionState
  local catalog
  if simulateTransitions then
    local ok, copiedState = pcall(ToDo.ActionState.Create, state)
    if not ok then
      return route, evaluation, "Could not initialize route simulation: "
        .. tostring(copiedState)
    end
    transitionState = copiedState
    catalog = GoalActionProvider.CreateContext(route).catalog
  end
  local handedIn = current.booksHandedIn
  local seenBooks = {}

  local retainedXPState
  for index, stop in ipairs(route or {}) do
    if simulateTransitions then
      local nextState, nextXPState, _, simulationError =
        GoalActionModel.ApplyStop(transitionState, stop, xpState, catalog)
      if not nextState then
        return route, evaluation, simulationError
          or "A route action could not be simulated."
      end
      transitionState = nextState
      if nextXPState then
        xpState = nextXPState
        retainedXPState = xpState
      end
      current = transitionState
    elseif xpState then
      local total, projected, _, projectionError =
        GoalActionModel.ProjectRouteXP({ stop }, xpState)
      if total == nil then return route, evaluation, projectionError end
      xpState = projected
      retainedXPState = xpState
      current.level = xpState.level
      stop.projectedXP = total
    end
    if not simulateTransitions and stop.kind == "turnin" and tonumber(stop.questID) then
      current.completedQuests[tonumber(stop.questID)] = true
    elseif not simulateTransitions and stop.kind == "bookTurnIn" and number(handedIn) then
      local tasks = type(stop.bookTasks) == "table" and stop.bookTasks or {}
      if #tasks == 0 then tasks = { { itemID = stop.bookItemID } } end
      for _, task in ipairs(tasks) do
        local itemID = tonumber(task.itemID or stop.bookItemID)
        local key = itemID or task
        if not seenBooks[key] then
          seenBooks[key] = true
          handedIn = handedIn + 1
        end
      end
      current.booksHandedIn = handedIn
    end
    evaluation = ToDo.GoalModel.EvaluatePlan(plan,
      simulateTransitions and transitionState or current)
    if evaluation.complete then
      local trimmed = copyRouteMetadata(route, index)
      updateRouteTotals(trimmed, retainedXPState)
      return trimmed, evaluation
    end
  end

  return route, evaluation
end

function GoalPlanner.RecommendedRouteObjective(plan, currentObjective, state)
  return ToDo.RouteObjective.TRAVEL_TIME
end

return GoalPlanner
