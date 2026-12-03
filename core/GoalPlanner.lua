local _, ToDo = ...
ToDo = ToDo or {}

local GoalPlanner = {}
ToDo.GoalPlanner = GoalPlanner
local GoalActionModel = ToDo.GoalActionModel
local GoalActionProvider = ToDo.GoalActionProvider
local GoalActionCost = ToDo.GoalActionCost
local GoalSearchOrder = ToDo.GoalSearchOrder
local INELIGIBLE_ACTION = {}
local NUMERIC_DONE_MASK_LIMIT = 32
local NUMERIC_DONE_BITS = {}
for index = 1, NUMERIC_DONE_MASK_LIMIT do
  NUMERIC_DONE_BITS[index] = 2 ^ (index - 1)
end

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
  curve, estimateError = projection.EstimateTaskSecondsByPlayerLevel(stop)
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

local function isCurrentQuestLogTask(stop, state)
  if type(stop) ~= "table"
    or (stop.kind ~= "objective" and stop.kind ~= "turnin")
    or type(state) ~= "table" or type(state.activeQuests) ~= "table" then
    return false
  end
  local questID = tonumber(stop.questID)
  if not questID then return false end
  local quest = state.activeQuests[questID]
    or state.activeQuests[tostring(questID)]
  return quest ~= nil and quest ~= false
    and (type(quest) ~= "table" or quest.active ~= false)
end

local function appliesMinimumQuestXP(stop, plan, state)
  return stop.kind == "availableQuest"
    or plan.applyQuestFiltersToQuestLog == true
      and isCurrentQuestLogTask(stop, state)
end

local function appliesPlanningWindow(stop, plan, state)
  if isCurrentQuestLogTask(stop, state) then
    return plan.applyQuestFiltersToQuestLog == true
  end
  return stop.kind == "availableQuest" or stop.futureQuestStage == true
end

function GoalPlanner.FilterStops(stops, plan, state, relevantQuestIDs)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  local minimumQuestXPLevel = ToDo.RouteConstraints.MinimumQuestLevel(plan, state)
  if minimumQuestXPLevel ~= nil then
    local minimumFiltered = {}
    for _, stop in ipairs(stops or {}) do
      if not appliesMinimumQuestXP(stop, plan, state) then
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
    local filterByWindow = appliesPlanningWindow(stop, plan, realPlayerLevel)
    local dangerLevel = tonumber(stop.questDangerLevel or stop.dangerLevel)
    if not filterByWindow then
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
      local belowMinimumXP = appliesMinimumQuestXP(stop, plan, realPlayerLevel)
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
  if type(done) == "number" then
    local bitValue = NUMERIC_DONE_BITS[index]
    if not bitValue then error("numeric done mask exceeds 32 tasks", 2) end
    return math.floor(done / bitValue) % 2 == 1
  end
  local bitValue = 2 ^ ((index - 1) % 8)
  local byte = string.byte(done, math.floor((index - 1) / 8) + 1)
  return byte ~= nil and byte % (bitValue * 2) >= bitValue
end

local function markDone(done, index)
  if type(done) == "number" then
    local bitValue = NUMERIC_DONE_BITS[index]
    if not bitValue then error("numeric done mask exceeds 32 tasks", 2) end
    if math.floor(done / bitValue) % 2 == 1 then return done end
    return done + bitValue
  end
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
  local doneKey = type(done) == "number"
    and ("n:" .. tostring(done))
    or ("s:" .. tostring(#done) .. ":" .. done)
  return doneKey .. "|"
    .. tostring(availabilityKey or "")
    .. "|" .. tostring(state.level) .. "|" .. tostring(xpLevel) .. "|"
    .. tostring(xp) .. "|" .. pointKey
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

local function mapRegionFor(stop, preferredPoint)
  if type(preferredPoint) == "table" and preferredPoint.zone ~= nil then
    return tostring(preferredPoint.zone)
  end
  if type(stop.point) == "table" and stop.point.zone ~= nil then
    return tostring(stop.point.zone)
  end
  for _, point in ipairs(routeStopPoints(stop)) do
    if type(point) == "table" and point.zone ~= nil then
      return tostring(point.zone)
    end
  end
end

-- Benchmark hierarchy over source-map IDs; these are not canonical zones.
local function mapBatchSummary(route, potentialStops)
  local summary = { work = {}, maxWork = 0, regionCount = 0 }
  local seenStops = {}
  local function add(stops)
    for _, stop in ipairs(stops or {}) do
      local workKey = type(stop.routeKey) == "string" and stop.routeKey or stop
      if not seenStops[workKey] then
        seenStops[workKey] = true
        local region = mapRegionFor(stop)
        if region then
          summary.work[region] = (summary.work[region] or 0) + 1
        end
      end
    end
  end
  add(route)
  add(potentialStops)
  for _, work in pairs(summary.work) do
    summary.regionCount = summary.regionCount + 1
    summary.maxWork = math.max(summary.maxWork, work)
  end
  return summary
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
    "objectiveItemID", "objectiveRequired", "questObjectiveTexts",
    "targetName", "name",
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

local function previewPath(node, searchEvent, route)
  local path = {}
  if type(route) == "table" then
    for _, stop in ipairs(route) do
      path[#path + 1] = {
        routeKey = stop.routeKey,
        task = stop.questTitle or stop.objectiveText or stop.name or stop.routeKey,
        kind = stop.kind,
        questID = tonumber(stop.questID),
        questLevel = tonumber(stop.questLevel),
        objectiveText = stop.objectiveText,
        targetName = stop.targetName,
        hearthstone = stop.hearthstoneBefore == true,
        estimatedTravelSeconds = stop.estimatedTravelSeconds,
        estimatedTaskSeconds = stop.estimatedTaskSeconds,
        point = not stop.noLocation and hasRoutePoint(stop.point)
          and { c = stop.point.c, x = stop.point.x, y = stop.point.y } or nil,
        noLocation = stop.noLocation == true,
        playerLevelBefore = stop.playerLevelBefore,
        playerXPBefore = stop.playerXPBefore,
        playerXPToNextLevelBefore = stop.playerXPToNextLevelBefore,
        playerLevelAfter = stop.playerLevelAfter,
        playerXPAfter = stop.playerXPAfter,
        playerXPToNextLevelAfter = stop.playerXPToNextLevelAfter,
        projectedXP = stop.projectedXP,
      }
    end
    return path
  end
  local cursor = node.path
  while cursor do
    if searchEvent then
      path[#path + 1] = {
        routeKey = cursor.stop.routeKey,
        task = cursor.stop.questTitle or cursor.stop.objectiveText
          or cursor.stop.name or cursor.stop.routeKey,
        kind = cursor.stop.kind,
        questID = tonumber(cursor.stop.questID),
        questLevel = tonumber(cursor.stop.questLevel),
        objectiveText = cursor.stop.objectiveText,
        targetName = cursor.stop.targetName,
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

local function attachProjectedXPTrace(stops, initialXPState)
  if type(initialXPState) ~= "table" then return true end
  local projection = ToDo.QuestXPProjection
  if type(projection) ~= "table" or type(projection.ProjectRoute) ~= "function" then
    return nil, "The quest XP projection module is unavailable."
  end
  local totalXP, projectedState, projectedByStop, projectionError, traceByStop =
    projection.ProjectRoute(stops, initialXPState)
  if totalXP == nil then return nil, projectionError end
  for _, stop in ipairs(stops) do
    local trace = traceByStop and traceByStop[stop]
    if type(trace) ~= "table" then
      return nil, "The XP projection omitted a route step."
    end
    stop.playerLevelBefore = trace.level
    stop.playerXPBefore = trace.xp
    stop.playerXPToNextLevelBefore = trace.xpToNextLevel
    stop.playerLevelAfter = trace.levelAfter
    stop.playerXPAfter = trace.xpAfter
    stop.playerXPToNextLevelAfter = trace.xpToNextLevelAfter
    stop.projectedXP = trace.reward
  end
  return true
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
local function explainDeadEnd(node, route, plan, context, eligibility,
    candidateMemo, travelTime, estimateOptions, strictQuestLevelTiers,
    activeQuestLevel, stopQuestLevel)
  local blocked, reasonCounts = {}, {}
  eligibility.done = node.done
  eligibility.captureActions = false
  eligibility.gatesOnly = nil
  for index, stop in ipairs(route) do
    if not candidateDone(node.done, route, index) then
      local questLevel = stopQuestLevel(stop, node)
      local tierBlocked = strictQuestLevelTiers and activeQuestLevel ~= nil
        and (questLevel == nil or questLevel > activeQuestLevel)
      local action, actionError, reason, detail
      if tierBlocked then
        reason = questLevel == nil
          and "unknownQuestLevelDeferred" or "strictQuestLevelBlocked"
        detail = questLevel == nil
          and "Quest level is unknown and is deferred until known tiers are complete."
          or string.format("Quest level %s is above the required tier %s.",
            tostring(questLevel), tostring(activeQuestLevel))
      else
        action, actionError, reason, detail =
          GoalActionProvider.GetApplicableAction(stop, index, node, plan,
            context, eligibility)
        if action then
          local memo = candidateMemo and candidateMemo[index]
          local _, costError
          if memo then
            costError = memo.costError
          else
            _, costError = GoalActionCost.Estimate(stop, node.point,
              travelTime, estimateOptions(node))
          end
          reason, detail = "noBranch", costError
            or "Applicable action produced no search branch."
        end
      end
      if actionError then
        reason, detail = "simulationFailed", actionError
      end
      reason = reason or "notApplicable"
      reasonCounts[reason] = (reasonCounts[reason] or 0) + 1
      local blockedTask = {
        index = index, routeKey = stop.routeKey, kind = stop.kind,
        questID = stop.questID, questLevel = questLevel,
        reason = reason, detail = detail,
        task = stop.questTitle or stop.objectiveText or stop.name
          or stop.routeKey or stop.kind,
      }
      if reason == "itemsMissing" and stop.noLocation == true
        and stop.requiresHeldItem == true
        and (stop.kind == "objective" and stop.hasSelectedCraftSource ~= true
          or stop.kind == "craftReagent") then
        local itemID = tonumber(stop.objectiveItemID)
        local required = tonumber(stop.objectiveRequired)
        local target = itemID and ToDo.TaskActionSimulator.ItemInventoryTarget(
          node.state, stop, context.catalog) or nil
        required = math.max(required or 0, target or 0)
        if itemID and itemID > 0 and itemID == math.floor(itemID)
          and required > 0 and required == math.floor(required) then
          blockedTask.unknownSourceFallback = true
          blockedTask.fallbackItemID = itemID
          blockedTask.fallbackItemCount = required
        end
      end
      blocked[#blocked + 1] = blockedTask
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
    activeQuestLevel = activeQuestLevel,
    strictQuestLevelTiers = strictQuestLevelTiers == true,
    currentPoint = type(node.point) == "table" and {
      c = node.point.c, x = node.point.x, y = node.point.y,
      zone = node.point.zone,
    } or nil,
    blockedTasks = blocked,
    reasonCounts = reasonCounts,
    message = string.format(
      "Goal search dead end after %d step(s) (level %s, last %s): %d remaining task(s) cannot be done (%s). %s",
      node.depth, tostring(node.state.level), tostring(lastRouteKey or "start"),
      #blocked, table.concat(counts, ", "), table.concat(examples, "; ")),
  }
end

function GoalPlanner.MaximumBranchDepth(
    route, potentialStops, xpState, canGrindForXP, hasDynamicDiscovery, maxDepth)
  local maximumDepth = type(route) == "table" and #route or 0
  if type(potentialStops) == "table" then
    maximumDepth = maximumDepth + #potentialStops
  elseif hasDynamicDiscovery then
    return number(maxDepth) and maxDepth or nil
  end
  if canGrindForXP then
    if type(xpState) ~= "table" or not number(xpState.level)
      or not number(xpState.maxLevel) then
      return number(maxDepth) and maxDepth or nil
    end
    maximumDepth = maximumDepth
      + math.max(0, math.ceil(xpState.maxLevel - xpState.level))
  end
  if number(maxDepth) then maximumDepth = math.min(maximumDepth, maxDepth) end
  return maximumDepth
end

local function resolvedQuestLevel(stop, resolver, node)
  local level = tonumber(type(stop) == "table" and stop.questLevel)
  local dynamic = type(stop) == "table" and stop.questLevelDynamic == true
    or level == -1
  if dynamic or level == nil then
    local resolved = type(resolver) == "function"
      and tonumber(resolver(stop, node)) or nil
    if number(resolved) and resolved >= 0 then return resolved end
    if dynamic then return nil end
  end
  if not number(level) or level < 0 then return nil end
  return level, questID
end

local function questPickupLevel(stop, resolver, node)
  if type(stop) ~= "table" then return nil end
  local level = tonumber(stop.questLevel)
  local dynamic = stop.questLevelDynamic == true or level == -1
  if dynamic or level == nil then
    local resolved = type(resolver) == "function"
      and tonumber(resolver(stop, node)) or nil
    if number(resolved) and resolved >= 0 and resolved <= 60 then
      return resolved
    end
  end
  if number(level) and level >= 0 and level <= 60 then return level end
  local requiredLevel = tonumber(
    stop.questRequiredLevel or stop.requiredPlayerLevel or stop.requiredLevel)
  if number(requiredLevel) and requiredLevel >= 0 and requiredLevel <= 60 then
    return requiredLevel
  end
end

local DEFAULT_QUEST_PICKUP_WINDOW_LEVELS = 2
local MAX_QUEST_PICKUP_WINDOW_LEVELS = 10

local function validQuestPickupWindowLevels(value)
  return number(value) and value == math.floor(value)
    and value >= 1 and value <= MAX_QUEST_PICKUP_WINDOW_LEVELS
end

local function createQuestPickupLevelGate(route, potentialStops, resolver,
    windowLevels, initialPlayerLevel)
  if windowLevels == nil then
    windowLevels = DEFAULT_QUEST_PICKUP_WINDOW_LEVELS
  end
  local roster, rosterByID = {}, {}
  local sourceStops, turnInQuestIDs = {}, {}
  local function addSource(stop)
    if type(stop) ~= "table" then return end
    sourceStops[#sourceStops + 1] = stop
    if stop.kind == "turnin" then
      local questID = tonumber(stop.plannedForAvailableQuestID
        or stop.goalAvailabilityQuestID or stop.questID)
      if number(questID) and questID > 0 and questID == math.floor(questID) then
        turnInQuestIDs[questID] = true
      end
    end
  end
  for _, stop in ipairs(route or {}) do addSource(stop) end
  for _, stop in ipairs(potentialStops or {}) do addSource(stop) end

  local function add(stop)
    local questID = tonumber(stop.plannedForAvailableQuestID
      or stop.goalAvailabilityQuestID or stop.questID)
    if not number(questID) or questID <= 0 or questID ~= math.floor(questID)
      or not turnInQuestIDs[questID] then
      return
    end
    local existing = rosterByID[questID]
    local level = tonumber(stop.questLevel)
    local requiredLevel = tonumber(
      stop.questRequiredLevel or stop.requiredPlayerLevel or stop.requiredLevel)
    local quality = number(level) and level >= 0 and level <= 60 and 3
      or level == -1 and 2
      or number(requiredLevel) and requiredLevel >= 0 and requiredLevel <= 60 and 1
      or 0
    if existing and existing.quality >= quality then return end
    local entry = {
      questID = questID,
      questLevel = level,
      questLevelDynamic = stop.questLevelDynamic == true or level == -1,
      questRequiredLevel = requiredLevel,
      requiredPlayerLevel = stop.requiredPlayerLevel,
      requiredLevel = stop.requiredLevel,
      quality = quality,
    }
    if existing then
      for index, value in ipairs(roster) do
        if value == existing then
          roster[index] = entry
          break
        end
      end
    else
      roster[#roster + 1] = entry
    end
    rosterByID[questID] = entry
  end
  for _, stop in ipairs(sourceStops) do add(stop) end

  local byPlayerLevel, frontierCache = {}, setmetatable({}, { __mode = "k" })
  local pickupLevelCache = setmetatable({}, { __mode = "k" })
  local function levelFor(stop, node)
    local stateLevel = tonumber(type(node) == "table"
      and type(node.state) == "table" and node.state.level)
    local key = number(stateLevel) and stateLevel or -1
    local byLevel = pickupLevelCache[stop]
    if not byLevel then
      byLevel = {}
      pickupLevelCache[stop] = byLevel
    end
    local cached = byLevel[key]
    if cached ~= nil then return cached ~= false and cached or nil end
    local level = questPickupLevel(stop, resolver, node)
    byLevel[key] = level or false
    return level
  end
  local function blockersByLevel(node)
    local stateLevel = tonumber(type(node) == "table"
      and type(node.state) == "table" and node.state.level)
    local key = number(stateLevel) and stateLevel or -1
    local levels = byPlayerLevel[key]
    if levels then return levels end
    levels = {}
    for _, stop in ipairs(roster) do
      local level = levelFor(stop, node)
      if number(level) and level == math.floor(level) then
        local blockers = levels[level]
        if not blockers then
          blockers = {}
          levels[level] = blockers
        end
        blockers[stop.questID] = true
      end
    end
    byPlayerLevel[key] = levels
    return levels
  end
  local function nextUnfinishedLevel(node)
    local state = type(node) == "table" and node.state
    local availability = type(node) == "table" and node.availability
    local cacheByAvailability = type(state) == "table"
      and frontierCache[state] or nil
    if not cacheByAvailability and type(state) == "table" then
      cacheByAvailability = {}
      frontierCache[state] = cacheByAvailability
    end
    local availabilityKey = type(availability) == "table" and availability or false
    local cached = cacheByAvailability and cacheByAvailability[availabilityKey]
    if cached then return cached.level, cached.questID end

    local levels = blockersByLevel(node)
    local completed = type(state) == "table" and state.completedQuests
    local active = type(state) == "table" and state.activeQuests
    local available = type(availability) == "table"
      and type(availability.available) == "table" and availability.available
    local firstLevel = number(initialPlayerLevel)
      and math.max(1, math.floor(initialPlayerLevel)) or 1
    for level = firstLevel, 60 do
      local blockers = levels[level]
      for questID in pairs(blockers or {}) do
        local status = type(completed) == "table"
          and (completed[questID] or completed[tostring(questID)])
        if status ~= true and status ~= 1 and type(status) ~= "table" then
          local isActive = type(active) == "table"
            and (active[questID] == true or active[tostring(questID)] == true)
          local isAvailable = type(available) == "table"
            and (available[questID] == true
              or available[tostring(questID)] == true)
          if type(available) ~= "table" or isActive or isAvailable then
            local result = { level = level, questID = questID }
            if cacheByAvailability then
              cacheByAvailability[availabilityKey] = result
            end
            return result.level, result.questID
          end
        end
      end
    end
    if cacheByAvailability then
      cacheByAvailability[availabilityKey] = { level = false }
    end
  end
  return function(stop, node)
    if type(stop) ~= "table" or stop.kind ~= "availableQuest" then return false end
    local level = levelFor(stop, node)
    if not number(level) or level ~= math.floor(level) then return false end
    local startLevel, blockerQuestID = nextUnfinishedLevel(node)
    if not startLevel then return false end
    return level > math.min(60, startLevel + windowLevels - 1),
      blockerQuestID
  end
end

function GoalPlanner.SearchRoute(route, plan, state, origin, travelTime, options)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  options = type(options) == "table" and options or {}
  if options.objectiveLocationPolicy ~= nil
    and options.objectiveLocationPolicy ~= "questStart"
    and options.objectiveLocationPolicy ~= "dynamic" then
    return nil, { status = "invalidInput" },
      "Objective location policy must be questStart or dynamic."
  end
  local requireAllTasks = options.requireAllTasks == true
  if requireAllTasks and options.questPickupLevelGates == true
    and options.questPickupWindowLevels ~= nil
    and not validQuestPickupWindowLevels(options.questPickupWindowLevels) then
    return nil, { status = "invalidInput" },
      "The quest-pickup window must be a whole number from 1 to 10."
  end
  local taskTimeWeight = options.taskTimeWeight
  if taskTimeWeight == nil then taskTimeWeight = 1 end
  local strictQuestLevelTiers = options.strictQuestLevelTiers == true
  local questLevelForStop = options.questLevelForStop
  local initialIncumbent = options.initialIncumbent
  local searchAlgorithm = options.searchAlgorithm or "depthFirst"
  local searchOrder = options.searchOrder or "nearest"
  if not number(taskTimeWeight) or taskTimeWeight < 0 or taskTimeWeight > 1 then
    return nil, { status = "invalidInput" },
      "The task-time weight must be between 0 and 1."
  end
  if strictQuestLevelTiers and not requireAllTasks then
    return nil, { status = "invalidInput" },
      "Strict quest-level tiers are only available to all-task searches."
  end
  if questLevelForStop ~= nil and type(questLevelForStop) ~= "function" then
    return nil, { status = "invalidInput" },
      "The quest-level resolver must be a function."
  end
  if initialIncumbent ~= nil then
    if type(initialIncumbent) ~= "table" then
      return nil, { status = "invalidInput" },
        "An initial incumbent must be a route satisfying the selected plan."
    end
    for index, choice in ipairs(initialIncumbent) do
      if type(choice) ~= "table" or type(choice.routeKey) ~= "string"
        or choice.routeKey == "" or type(choice.hearthstone) ~= "boolean" then
        return nil, { status = "invalidInput" },
          "Initial incumbent choice " .. tostring(index)
            .. " needs a route key and boolean hearthstone."
      end
    end
  end
  local searchProfile = {
    taskTimeWeight = taskTimeWeight,
    strictQuestLevelTiers = strictQuestLevelTiers,
  }
  local regionGate = { mode = options.regionGateMode, skippedCandidates = 0 }
  local regionGateMode = regionGate.mode
  local preferredRouteRank
  if options.preferredRouteKeys ~= nil then
    if type(options.preferredRouteKeys) ~= "table" then
      return nil, { status = "invalidInput" },
        "Preferred route keys must be an array."
    end
    preferredRouteRank = {}
    for index, routeKey in ipairs(options.preferredRouteKeys) do
      if type(routeKey) ~= "string" or routeKey == "" then
        return nil, { status = "invalidInput" },
          "Preferred route keys must be nonempty strings."
      end
      if preferredRouteRank[routeKey] == nil then
        preferredRouteRank[routeKey] = index
      end
    end
  end
  local nearestActionFirst = requireAllTasks and searchOrder ~= "input"
  local questLevelCache = setmetatable({}, { __mode = "k" })
  searchProfile.stopQuestLevel = function(stop, node)
    local rawLevel = tonumber(stop.questLevel)
    local dynamic = stop.questLevelDynamic == true or rawLevel == -1
    if not dynamic and questLevelCache[stop] ~= nil then
      return questLevelCache[stop] ~= false and questLevelCache[stop] or nil
    end
    local level = resolvedQuestLevel(stop, questLevelForStop, node)
    if not dynamic then questLevelCache[stop] = level or false end
    return level
  end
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
  if options.reuseDFSNodeFrames ~= nil
    and type(options.reuseDFSNodeFrames) ~= "boolean" then
    return nil, { status = "invalidInput" },
      "DFS node-frame reuse must be a boolean."
  end
  if options.reuseSolvedStateSuffixes ~= nil
    and type(options.reuseSolvedStateSuffixes) ~= "boolean" then
    return nil, { status = "invalidInput" },
      "Solved-state suffix reuse must be a boolean."
  end
  if options.reuseDFSNodeFrames == true and searchAlgorithm ~= "depthFirst" then
    return nil, { status = "invalidInput" },
      "DFS node-frame reuse is only available to depth-first search."
  end
  if searchOrder ~= "nearest" and searchOrder ~= "input" then
    return nil, { status = "invalidInput" },
      "Goal search candidate order must be nearest or input."
  end
  if regionGateMode ~= nil and regionGateMode ~= "stayWithinRegion" then
    return nil, { status = "invalidInput" },
      "Goal search region gate must be stayWithinRegion."
  end
  if regionGateMode ~= nil and (not requireAllTasks or not nearestActionFirst
    or options.candidatePreview == true) then
    return nil, { status = "invalidInput" },
      "The region gate is only available to nearest-first all-task searches."
  end
  if options.candidateOrder ~= nil
    and options.candidateOrder ~= "nearest"
    and options.candidateOrder ~= "questCompletion"
    and options.candidateOrder ~= "lookahead"
    and options.candidateOrder ~= "hotspot"
    and options.candidateOrder ~= "sameMapFirst"
    and options.candidateOrder ~= "mapBatchFirst" then
    return nil, { status = "invalidInput" },
      "Goal candidate order must be nearest, questCompletion, lookahead, hotspot, sameMapFirst, or mapBatchFirst."
  end
  -- Benchmark-only bias: point.zone is a source map ID, not a zone hierarchy.
  if options.candidateOrder == "sameMapFirst"
    and (not requireAllTasks or not number(options.sameMapPreferenceSeconds)
      or options.sameMapPreferenceSeconds <= 0) then
    return nil, { status = "invalidInput" },
      "Same-map-first ordering requires an all-task search and a positive preference."
  end
  if options.candidateOrder == "mapBatchFirst"
    and (not requireAllTasks or not number(options.mapBatchPreferenceSeconds)
      or options.mapBatchPreferenceSeconds <= 0) then
    return nil, { status = "invalidInput" },
      "Map-batch ordering requires an all-task search and a positive preference."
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
  if options.reuseSolvedStateSuffixes == true
    and (bestFirstSearch or not requireAllTasks or maxDepth
      or candidatePreview) then
    return nil, { status = "invalidInput" },
      "Solved-state suffix reuse requires an unbounded depth-first all-task search."
  end
  local partialEveryDepth = options.partialEveryDepth ~= nil
    and tonumber(options.partialEveryDepth) or nil
  local rankingTravelWeight = options.rankingTravelWeight == nil and 1
    or tonumber(options.rankingTravelWeight)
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
  if options.candidateOrder == "mapBatchFirst" then
    regionGate.mapBatch = mapBatchSummary(route, potentialStops)
  end
  local requiredTaskCount = #route
  if options.objectiveLocationPolicy ~= "dynamic" then
    route, preparationError =
      ToDo.GoalActionCost.PrepareQuestStartObjectivePoints(route, travelTime)
    if not route then
      return nil, { status = "invalidInput", candidateCount = requiredTaskCount },
        preparationError
    end
    if type(potentialStops) == "table" then
      potentialStops, preparationError =
        ToDo.GoalActionCost.PrepareQuestStartObjectivePoints(potentialStops, travelTime)
      if not potentialStops then
        return nil, { status = "invalidInput", candidateCount = requiredTaskCount },
          preparationError
      end
    end
  end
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
  if requireAllTasks and options.questPickupLevelGates == true then
    actionEligibilityOptions.questPickupGate =
      createQuestPickupLevelGate(route, potentialStops, questLevelForStop,
        options.questPickupWindowLevels, initialState.level)
  end
  searchProfile.nextRequiredQuestLevel = function(node, candidateMemo)
    local minimum
    actionEligibilityOptions.done = node.done
    actionEligibilityOptions.captureActions = false
    actionEligibilityOptions.gatesOnly = true
    for index, stop in ipairs(route) do
      if stop.goalOptional ~= true
        and not candidateDone(node.done, route, index) then
        local memo = candidateMemo and candidateMemo[index]
        local actionable
        if memo then
          actionable = memo.eligible == true
        else
          actionable = GoalActionProvider.GetApplicableAction(stop, index,
            node, plan, actionContext, actionEligibilityOptions) ~= nil
        end
        if actionable then
          local level = searchProfile.stopQuestLevel(stop, node)
          if level ~= nil and (minimum == nil or level < minimum) then
            minimum = level
          end
        end
      end
    end
    actionEligibilityOptions.gatesOnly = nil
    return minimum
  end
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
    return (travelSeconds + taskSeconds * taskTimeWeight) * delayedQuests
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
    return travelSeconds + estimate.taskSeconds * taskTimeWeight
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
    local searchWork = {
      callback = type(options.onSearchWork) == "function"
        and options.onSearchWork or nil,
      yield = type(options.onSearchYield) == "function"
        and options.onSearchYield or nil,
    }
    searchWork.poll = function()
      local stopped, yieldRequested = searchWork.callback()
      if stopped == true then searchWork.stopped = true end
      if yieldRequested == true then searchWork.yieldRequested = true end
    end
    local searchPace = searchWork.callback and searchWork.poll or nil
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
    if taskTimeWeight == 0 then return 0 end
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
    return remaining * taskTimeWeight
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
  -- Bound the caches whose rows scale with both search depth and task count.
  local travelBoundVectorCache = {
    maxEntries = math.min(maxMemoizedStates, 256),
    pointEntries = 0,
  }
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
    if travelBoundVectorCache.pointEntries < travelBoundVectorCache.maxEntries then
      pointToTaskBounds[point] = bounds
      travelBoundVectorCache.pointEntries = travelBoundVectorCache.pointEntries + 1
    end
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
      if requiredSubsetCount < travelBoundVectorCache.maxEntries then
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
    cost = cost * taskTimeWeight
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
    task = task * taskTimeWeight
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
          return travel + math.max(0, estimate.taskSeconds) * taskTimeWeight,
            estimate.point or representativePoint(target)
        end
      end
      local task = actionEligibilityOptions.taskDurationEstimator.forState(
        target, tonumber(node.state.level))
      return number(task) and task > 0 and task * taskTimeWeight or 0,
        representativePoint(target)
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
  regionGate.stopHasRegion = function(stop, region)
    if stop.noLocation == true then return true end
    local hasPoints = false
    local function pointMatches(point)
      if type(point) ~= "table" then return false end
      hasPoints = true
      if point.zone == nil then return true end
      return tostring(point.zone) == region
    end
    if pointMatches(stop.point) then return true end
    for _, point in ipairs(type(stop.points) == "table" and stop.points or {}) do
      if pointMatches(point) then return true end
    end
    return not hasPoints
  end

  local function getNodeCandidateOrder(node)
    local count = #route
    if not nearestActionFirst and requireAllTasks then
      local order = orderCandidates()
      return order, nil, count, function(position) return order[position] end
    end
    local orderingStartedAt = searchTimingActive and searchTimingClock
      and searchTimingClock()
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
    local sortStartedAt = orderingStartedAt and searchTimingClock()
    table.sort(pending, function(left, right)
      if left.bound ~= right.bound then return left.bound < right.bound end
      return left.index < right.index
    end)
    if sortStartedAt then
      candidateSortSeconds = candidateSortSeconds
        + searchTimingClock() - sortStartedAt
    end
    if orderingStartedAt then
      candidateOrderingSeconds = candidateOrderingSeconds
        + searchTimingClock() - orderingStartedAt
    end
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
        local mapPreferenceSeconds = 0
        if options.candidateOrder == "sameMapFirst"
          and type(node.point) == "table" and node.point.zone ~= nil then
          local selectedPoint = entry.resolvedPoint
          if type(selectedPoint) ~= "table" or selectedPoint.zone == nil then
            selectedPoint = type(stop.point) == "table" and stop.point or nil
          end
          if selectedPoint and selectedPoint.zone ~= nil
            and tostring(selectedPoint.zone) ~= tostring(node.point.zone) then
            mapPreferenceSeconds = options.sameMapPreferenceSeconds
          end
        end
        local mapBatchPenaltySeconds = 0
        if regionGate.mapBatch and regionGate.mapBatch.maxWork > 0 then
          local region = mapRegionFor(stop, entry.resolvedPoint)
          local regionWork = region and regionGate.mapBatch.work[region] or nil
          if regionWork then
            mapBatchPenaltySeconds = options.mapBatchPreferenceSeconds
              * math.log((regionGate.mapBatch.maxWork + 1) / (regionWork + 1))
          end
        end
        priority = GoalSearchOrder.Priority(route, rankingPlan, index,
          (bulkSeconds or (travelSeconds * rankingTravelWeight
            + entry.estimate.taskSeconds * taskTimeWeight))
            + entry.tail + delayPenalty + lookaheadSeconds + hotspotSeconds
            + mapPreferenceSeconds + mapBatchPenaltySeconds,
          preferredRouteRank)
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
        local unrankedSortStartedAt = searchTimingActive and searchTimingClock
          and searchTimingClock()
        table.sort(unranked)
        if unrankedSortStartedAt then
          candidateSortSeconds = candidateSortSeconds
            + searchTimingClock() - unrankedSortStartedAt
        end
        unrankedSorted = true
      end
      return unranked[emitted - (count - #unranked)]
    end
    -- A plain function rather than an __index metamethod, so the ranking can
    -- yield to the client between estimates.
    local function candidateAt(position)
      if position > count then return nil end
      local orderingStartedAt = searchTimingActive and searchTimingClock
        and searchTimingClock()
      while emitted < position do
        emitted = emitted + 1
        order[emitted] = nextIndex()
      end
      if orderingStartedAt then
        candidateOrderingSeconds = candidateOrderingSeconds
          + searchTimingClock() - orderingStartedAt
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
  -- Prepared potential stops bound dynamic growth; otherwise retain the byte-string mask.
  local startDone = #route
      + (type(potentialStops) == "table" and #potentialStops or 0)
      <= NUMERIC_DONE_MASK_LIMIT
      and (not discoverStops or type(potentialStops) == "table") and 0
    or ""
  for index, stop in ipairs(route) do
    if GoalActionProvider.IsStopSatisfied(stop, initialState, actionContext) then
      startDone = markDone(startDone, index)
    end
  end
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
  local visitedStates, activeStates, peakActiveStates = 0, 0, 0
  local queuedStates, peakQueuedStates = 0, 0
  local rootBranchesCompleted, rootBranchCount = 0, 0
  local bestRoute, bestInfo, bestCost, bestHearthstoneUsed =
    nil, nil, math.huge, false
  local initialIncumbentUsed, initialIncumbentError = false, nil
  if initialIncumbent then
    local stopsByRouteKey = {}
    for _, stop in ipairs(route) do
      if type(stop.routeKey) == "string" then
        stopsByRouteKey[stop.routeKey] = stopsByRouteKey[stop.routeKey] or stop
      end
    end
    for _, stop in ipairs(potentialStops or {}) do
      if type(stop.routeKey) == "string" then
        stopsByRouteKey[stop.routeKey] = stopsByRouteKey[stop.routeKey] or stop
      end
    end
    local candidate = {}
    local valid = true
    for index, choice in ipairs(initialIncumbent) do
      local sourceStop = stopsByRouteKey[choice.routeKey]
      if not sourceStop then
        initialIncumbentError = "Saved route step " .. tostring(index)
          .. " is no longer a known task: " .. choice.routeKey .. "."
        valid = false
        break
      end
      local stop = {}
      for key, value in pairs(sourceStop) do stop[key] = value end
      stop.hearthstoneBefore = choice.hearthstone or nil
      stop.savedIncumbentTravelSeconds = choice.estimatedTravelSeconds
      stop.savedIncumbentTaskSeconds = choice.estimatedTaskSeconds
      candidate[#candidate + 1] = stop
    end
    if valid then
      local validated, validationError = GoalPlanner.ValidateRoute(
        candidate, plan, state, origin, travelTime, {
          requireAllTasks = requireAllTasks,
          tasks = route,
          conditionalTasks = potentialStops,
          initialXPState = xpState,
          initialAvailability = initialAvailability,
          allowSavedIncumbentCosts = true,
          strictQuestLevelTiers = strictQuestLevelTiers,
          questPickupLevelGates = options.questPickupLevelGates == true,
          questPickupWindowLevels = options.questPickupWindowLevels,
          questLevelForStop = questLevelForStop,
          discoverStops = discoverStops,
          hearthstoneAvailable = hearthstoneAvailable,
          hearthstoneDestination = hearthstoneDestination,
          travelTimeForState = travelTimeForState,
        })
      if validated then
        local travelSeconds = tonumber(validated.estimatedTravelSeconds) or 0
        local taskSeconds = tonumber(validated.estimatedTaskSeconds) or 0
        local incumbentCost = travelSeconds + taskSeconds * taskTimeWeight
        if number(incumbentCost) and incumbentCost >= 0 then
          bestRoute = validated
          bestCost = incumbentCost
          bestInfo = {
            status = "bestFound",
            exact = false,
            bestEstimatedSeconds = incumbentCost,
            initialIncumbentUsed = true,
          }
          bestRoute.goalSearch = bestInfo
          for _, choice in ipairs(initialIncumbent) do
            if choice.hearthstone then bestHearthstoneUsed = true; break end
          end
          initialIncumbentUsed = true
        end
      else
        initialIncumbentError = { message = validationError }
        if attachProjectedXPTrace(candidate, xpState) then
          initialIncumbentError.tracePath = previewPath(nil, true, candidate)
        end
      end
    end
  end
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
    seedOptions.onActionExpansion = nil
    seedOptions.onPartialSolution = nil
    seedOptions.onDeadEnd = nil
    seedOptions.onSearchWork = nil
    seedOptions.onSearchYield = nil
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
    maximumBranchDepth = GoalPlanner.MaximumBranchDepth(
      route, potentialStops, xpState, getXPGrindAction ~= nil,
      discoverStops ~= nil, maxDepth),
    memoizedStatePrunes = 0,
    lowerBoundPrunes = 0,
    incumbentBranchPrunes = 0,
    minimumImprovementSeconds = tonumber(options.minimumImprovementSeconds),
    lowerBoundGapSamples = 0,
    lowerBoundGapSeconds = 0,
    maximumLowerBoundGapSeconds = 0,
  }
  interruption.suffixCache = {
    enabled = options.reuseSolvedStateSuffixes == true,
    known = {},
    solved = {},
    knownCount = 0,
    solvedCount = 0,
    hits = 0,
    avoidedExpansions = 0,
    knownHits = 0,
    knownImprovements = 0,
    resets = 0,
    routeVersion = 0,
    rootIncomplete = false,
  }
  interruption.searchProfile = searchProfile
  if requireAllTasks then
    interruption.requiredTaskCount = 0
    for index = 1, requiredTaskCount do
      if route[index].goalOptional ~= true then
        interruption.requiredTaskCount = interruption.requiredTaskCount + 1
      end
    end
  end
  if options.reuseDFSNodeFrames == true then
    interruption.dfsNodeFrames = { frames = {}, count = 0, reuseCount = 0 }
    function interruption.dfsNodeFrames.acquire(frameIndex)
      local frames = interruption.dfsNodeFrames.frames
      local frame = frames[frameIndex]
      if frame then
        interruption.dfsNodeFrames.reuseCount =
          interruption.dfsNodeFrames.reuseCount + 1
        frame.cost = nil
        frame.depth = nil
        frame.key = nil
        frame.state = nil
        frame.xpState = nil
        frame.point = nil
        frame.done = nil
        frame.lastIndex = nil
        frame.path = nil
        frame.hearthstoneUsed = nil
        frame.availability = nil
        frame.availabilityDirty = nil
        frame.lastStop = nil
        frame.parentSearchTreeID = nil
        frame.searchCursor = nil
        frame.searchTreeID = nil
        frame.bestFirstSearch = nil
        frame.priority = nil
        frame.queueOrder = nil
        return frame
      end
      frame = {}
      frames[frameIndex] = frame
      interruption.dfsNodeFrames.count =
        interruption.dfsNodeFrames.count + 1
      return frame
    end
  end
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
        x = hearthstoneDestination.x, y = hearthstoneDestination.y } or nil,
      initialIncumbentUsed = initialIncumbentUsed or nil,
      initialIncumbentError = type(initialIncumbentError) == "table"
        and initialIncumbentError.message or initialIncumbentError,
      initialIncumbentTracePath = type(initialIncumbentError) == "table"
        and initialIncumbentError.tracePath or nil })
    if initialIncumbentUsed and bestRoute then
      searchEventCallback({
        type = "incumbent",
        initialIncumbent = true,
        expandedStates = expanded,
        bestEstimatedSeconds = bestCost,
        path = previewPath(nil, true, bestRoute),
      })
    end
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
          taskSearch = metrics.taskSearch,
          completedRequiredTaskCount = metrics.completedRequiredTaskCount,
          requiredTaskCount = metrics.requiredTaskCount,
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
      maximumBranchDepth = interruption.maximumBranchDepth,
      taskSearch = requireAllTasks,
      requiredTaskCount = interruption.requiredTaskCount,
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
      solvedStateSuffixCacheEnabled = interruption.suffixCache.enabled,
      solvedStateSuffixCacheHits = interruption.suffixCache.hits,
      solvedStateSuffixCacheAvoidedExpansions =
        interruption.suffixCache.avoidedExpansions,
      knownStateSuffixCandidates = interruption.suffixCache.knownHits,
      knownStateSuffixCandidateImprovements =
        interruption.suffixCache.knownImprovements,
      solvedStateSuffixCacheStates = interruption.suffixCache.solvedCount,
      solvedStateSuffixCacheResets = interruption.suffixCache.resets,
      lowerBoundPrunes = interruption.lowerBoundPrunes or 0,
      incumbentBranchPrunes = interruption.incumbentBranchPrunes or 0,
      unestimatedCandidateCount = unestimatedCandidateCount,
      maxExpansions = expansionBudget,
      maxDepth = maxDepth,
      searchOrder = searchOrder,
      candidateOrder = options.candidateOrder or "nearest",
      objectiveLocationPolicy = options.objectiveLocationPolicy == "dynamic"
        and "dynamic" or "questStart",
      seedWithGreedy = seedWithGreedy,
      minimumImprovementSeconds = interruption.minimumImprovementSeconds,
      readyQuestDelayPenaltyWeight = readyQuestDelayPenaltyWeight,
      lowerBoundGapSamples = interruption.lowerBoundGapSamples,
      averageLowerBoundGapSeconds = interruption.lowerBoundGapSamples > 0
        and interruption.lowerBoundGapSeconds
          / interruption.lowerBoundGapSamples or nil,
      maximumLowerBoundGapSeconds = interruption.maximumLowerBoundGapSeconds,
      maxMemoizedStates = maxMemoizedStates,
      maxQueuedStates = maxQueuedStates,
      searchAlgorithm = searchAlgorithm,
      reuseDFSNodeFrames = interruption.dfsNodeFrames ~= nil,
      dfsNodeFrameCount = interruption.dfsNodeFrames
        and interruption.dfsNodeFrames.count or 0,
      dfsNodeFrameReuseCount = interruption.dfsNodeFrames
        and interruption.dfsNodeFrames.reuseCount or 0,
      rootBranchesCompleted = rootBranchesCompleted,
      rootBranchCount = rootBranchCount,
    }
    if regionGateMode then
      metrics.regionGateMode = regionGateMode
      metrics.regionGateSkippedCandidates = regionGate.skippedCandidates
    end
    if regionGate.mapBatch then
      metrics.mapBatchRegionCount = regionGate.mapBatch.regionCount
      metrics.mapBatchMaxWork = regionGate.mapBatch.maxWork
      metrics.mapBatchPreferenceSeconds = options.mapBatchPreferenceSeconds
    end
    if type(node) == "table" then
      local completedGoals = 0
      for _, goal in ipairs(nodeEvaluation and nodeEvaluation.goals or {}) do
        if goal.complete then completedGoals = completedGoals + 1 end
      end
      metrics.currentBranchDepth = node.depth
      metrics.currentBranchTaskCount = #route
      metrics.completedGoals = completedGoals
      metrics.goalCount = #plan.goals
      if requireAllTasks then
        local completedRequiredTaskCount = 0
        for index = 1, requiredTaskCount do
          if route[index].goalOptional ~= true and isDone(node.done, index) then
            completedRequiredTaskCount = completedRequiredTaskCount + 1
          end
        end
        metrics.completedRequiredTaskCount = completedRequiredTaskCount
      end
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
    metrics.taskTimeWeight = taskTimeWeight
    metrics.initialIncumbentUsed = initialIncumbentUsed or nil
    metrics.initialIncumbentError = type(initialIncumbentError) == "table"
      and initialIncumbentError.message or initialIncumbentError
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
    if interruption.reason == "searchWorkStopped" then return nil end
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
    if options.objectiveLocationPolicy ~= "dynamic" then
      stops, preparationError =
        ToDo.GoalActionCost.PrepareQuestStartObjectivePoints(stops, travelTime)
      if not stops then return nil, preparationError end
    end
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
    local traced, traceError = attachProjectedXPTrace(result, xpState)
    if not traced then
      return nil, "Could not record player XP by route step: " .. tostring(traceError)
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
    onActionExpansion = type(options.onActionExpansion) == "function"
      and options.onActionExpansion or nil,
    onDeadEnd = type(options.onDeadEnd) == "function" and options.onDeadEnd or nil,
  }
  local shouldCancel = type(options.shouldCancel) == "function"
    and options.shouldCancel or nil
  local workSinceYield = 0
  local searchCheckpoint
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
      local yieldRequested =
        reportCallbacks.onPartialSolution(result, info) == true
      if yieldRequested and searchCheckpoint then
        searchCheckpoint(true, node, node.searchCursor, true)
      end
    end
  end
  function reportCallbacks.atDepthLimit(node)
    if candidatePreview or not maxDepth or node.depth < maxDepth then return false end
    reportCallbacks.depthLimitReached = true
    reportPartial(node, "depthLimit")
    return true
  end
  function reportCallbacks.atDeadEnd(
      node, levelBlocked, applicableActionCount, candidateMemo,
      activeQuestLevel, tierBlockedCount)
    if candidatePreview then return end
    local deadEnd = explainDeadEnd(node, route, plan, actionContext,
      actionEligibilityOptions, candidateMemo, travelTime, estimateOptions,
      strictQuestLevelTiers, activeQuestLevel,
      interruption.searchProfile.stopQuestLevel)
    deadEnd.expandedStates = expanded
    deadEnd.applicableActions = applicableActionCount
    deadEnd.levelBlocked = levelBlocked
    deadEnd.tierBlockedTasks = tierBlockedCount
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
  searchCheckpoint = function(force, node, cursor, deferYield)
    if shouldCancel and shouldCancel() then
      stopSearch("cancelled", node, nil,
        force and "beforeExpansion" or "candidateScan", cursor)
      return true
    end
    workSinceYield = workSinceYield + 1
    if searchWork.callback and (force or workSinceYield >= 8) then
      workSinceYield = 0
      searchWork.poll()
      if shouldCancel and shouldCancel() then
        stopSearch("cancelled", node, nil,
          force and "beforeExpansion" or "candidateScan", cursor)
        return true
      end
    end
    if searchWork.yieldRequested and not deferYield then
      searchWork.yieldRequested = false
      if searchWork.yield then searchWork.yield() end
      if shouldCancel and shouldCancel() then
        stopSearch("cancelled", node, nil,
          force and "beforeExpansion" or "candidateScan", cursor)
        return true
      end
    end
    if searchWork.stopped then
      stopSearch("searchWorkStopped", node, nil,
        force and "beforeExpansion" or "candidateScan", cursor)
      return true
    end
    return false
  end
  interruption.suffixCache.clear = function()
    if not interruption.suffixCache.enabled then return end
    interruption.suffixCache.known = {}
    interruption.suffixCache.solved = {}
    interruption.suffixCache.knownCount = 0
    interruption.suffixCache.solvedCount = 0
    interruption.suffixCache.resets = interruption.suffixCache.resets + 1
  end
  interruption.suffixCache.markIncomplete = function(path)
    if not interruption.suffixCache.enabled then return end
    while path do
      path.suffixSearchIncomplete = true
      path = path.previous
    end
    interruption.suffixCache.rootIncomplete = true
  end
  interruption.suffixCache.rememberKnown = function(key, prefixPath, prefixCost,
      prefixDepth, goalNode)
    if not key then return end
    local suffixCost = goalNode.cost - prefixCost
    if suffixCost < 0 and suffixCost > -0.000001 then suffixCost = 0 end
    if suffixCost < 0 then return end
    local previous = interruption.suffixCache.known[key]
    if previous and previous.suffixCost <= suffixCost then return end
    if not previous then
      if interruption.suffixCache.knownCount >= maxMemoizedStates then
        interruption.suffixCache.clear()
      end
      interruption.suffixCache.knownCount =
        interruption.suffixCache.knownCount + 1
    end
    interruption.suffixCache.known[key] = {
      goalPath = goalNode.path,
      prefixPath = prefixPath,
      goalNode = goalNode,
      suffixCost = suffixCost,
      suffixDepth = goalNode.depth - prefixDepth,
    }
  end
  interruption.suffixCache.rememberGoal = function(node)
    if not interruption.suffixCache.enabled then return end
    local goalNode = {}
    for key, value in pairs(node) do goalNode[key] = value end
    local path = node.path
    if node.availabilityDirty ~= true
      and ((path and path.suffixStateCacheable
          and path.suffixRouteVersion == interruption.suffixCache.routeVersion)
        or (not path and interruption.suffixCache.routeVersion == 0)) then
      interruption.suffixCache.rememberKnown(
        node.key, path, node.cost, node.depth, goalNode)
    end
    while path do
      path = path.previous
      if path then
        if path.suffixStateCacheable
          and path.suffixRouteVersion == interruption.suffixCache.routeVersion then
          interruption.suffixCache.rememberKnown(path.suffixStateKey, path,
            path.suffixStateCost, path.suffixStateDepth, goalNode)
        end
      elseif interruption.suffixCache.routeVersion == 0 then
        interruption.suffixCache.rememberKnown(startNode.key, nil,
          startNode.cost, startNode.depth, goalNode)
      end
    end
  end
  interruption.suffixCache.finalize = function(node)
    if not interruption.suffixCache.enabled
      or discoverStops and node.availabilityDirty then return end
    if node.path and (node.path.suffixSearchIncomplete
      or not node.path.suffixStateCacheable
      or node.path.suffixRouteVersion ~= interruption.suffixCache.routeVersion) then
      return
    end
    if not node.path and (interruption.suffixCache.rootIncomplete
      or interruption.suffixCache.routeVersion ~= 0) then return end
    if interruption.suffixCache.solved[node.key] then return end
    local suffix = interruption.suffixCache.known[node.key]
    if interruption.suffixCache.solvedCount >= maxMemoizedStates then
      interruption.suffixCache.clear()
      if suffix then
        interruption.suffixCache.known[node.key] = suffix
        interruption.suffixCache.knownCount = 1
      end
    end
    interruption.suffixCache.solved[node.key] = suffix or { deadEnd = true }
    interruption.suffixCache.solvedCount =
      interruption.suffixCache.solvedCount + 1
  end
  interruption.suffixCache.buildGoal = function(node, suffix)
    if suffix.deadEnd then return nil end
    local pathSteps = {}
    local path = suffix.goalPath
    while path ~= suffix.prefixPath do
      if not path then return nil end
      pathSteps[#pathSteps + 1] = path
      path = path.previous
    end
    local combinedPath = node.path
    for index = #pathSteps, 1, -1 do
      local oldStep = pathSteps[index]
      local step = {}
      for key, value in pairs(oldStep) do
        if key ~= "previous" then step[key] = value end
      end
      step.previous = combinedPath
      combinedPath = step
    end
    local goalNode = {}
    for key, value in pairs(suffix.goalNode) do goalNode[key] = value end
    goalNode.path = combinedPath
    goalNode.cost = node.cost + suffix.suffixCost
    goalNode.depth = node.depth + suffix.suffixDepth
    goalNode.searchCursor = node.searchCursor
    return goalNode
  end
  interruption.suffixCache.publish = function(node, treeNode)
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
      return
    end
    bestCost, bestRoute, bestInfo, bestHearthstoneUsed =
      node.cost, result, info, node.hearthstoneUsed
    if treeNode then treeNode.status = "incumbent" end
    if reportCallbacks.onSolution then
      local yieldRequested =
        reportCallbacks.onSolution(result, info) == true
      if yieldRequested then
        searchCheckpoint(true, node, node.searchCursor)
      end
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
        path = previewPath(nil, true, result),
      })
    end
  end
  interruption.suffixCache.reuse = function(node, treeNode)
    if not interruption.suffixCache.enabled
      or discoverStops and node.availabilityDirty then
      return false
    end
    local suffix = interruption.suffixCache.solved[node.key]
    if not suffix then return false end
    local previousCost = bestCosts[node.key]
    interruption.suffixCache.hits = interruption.suffixCache.hits + 1
    if previousCost ~= nil and previousCost <= node.cost then
      if treeNode then treeNode.status = "solvedSuffixCacheHit" end
      return true
    end
    interruption.suffixCache.avoidedExpansions =
      interruption.suffixCache.avoidedExpansions + 1
    if previousCost == nil then
      if memoizedStateCount >= maxMemoizedStates then
        bestCosts = {}
        memoizedStateCount = 0
        memoizationResets = memoizationResets + 1
        interruption.suffixCache.clear()
      end
      memoizedStateCount = memoizedStateCount + 1
      visitedStates = visitedStates + 1
    end
    bestCosts[node.key] = node.cost

    if suffix.deadEnd then
      if treeNode then treeNode.status = "solvedSuffixCacheHit" end
      return true
    end
    local goalNode = interruption.suffixCache.buildGoal(node, suffix)
    if not goalNode
      or not allTasksDone(goalNode.done, route, requiredTaskCount) then
      interruption.suffixCache.solved[node.key] = nil
      interruption.suffixCache.markIncomplete(node.path)
      return false
    end
    if goalNode.cost < bestCost - interruption.minimumImprovementSeconds then
      interruption.suffixCache.publish(goalNode, treeNode)
    elseif treeNode then
      treeNode.status = "solvedSuffixCacheHit"
    end
    return true
  end
  interruption.suffixCache.tryKnownCandidate = function(node, treeNode)
    if not interruption.suffixCache.enabled
      or discoverStops and node.availabilityDirty then
      return false
    end
    local suffix = interruption.suffixCache.known[node.key]
    if not suffix then return false end
    local goalNode = interruption.suffixCache.buildGoal(node, suffix)
    if not goalNode
      or not allTasksDone(goalNode.done, route, requiredTaskCount) then
      interruption.suffixCache.known[node.key] = nil
      return false
    end
    interruption.suffixCache.knownHits =
      interruption.suffixCache.knownHits + 1
    if goalNode.cost >= bestCost - interruption.minimumImprovementSeconds then
      return false
    end
    interruption.suffixCache.knownImprovements =
      interruption.suffixCache.knownImprovements + 1
    interruption.suffixCache.publish(goalNode, treeNode)
    return true
  end
  local function rememberState(node, nodeLowerBound)
    local previousCost = bestCosts[node.key]
    if previousCost ~= nil and previousCost <= node.cost then
      interruption.memoizedStatePrunes =
        interruption.memoizedStatePrunes + 1
      interruption.suffixCache.markIncomplete(node.path)
      return false, "memoized", nodeLowerBound
    end
    if bestCost < math.huge then
      nodeLowerBound = nodeLowerBound or lowerBoundSeconds(node)
      if nodeLowerBound >= bestCost - interruption.minimumImprovementSeconds then
        interruption.lowerBoundPrunes = interruption.lowerBoundPrunes + 1
        interruption.suffixCache.markIncomplete(node.path)
        return false, "lowerBound", nodeLowerBound
      end
    end
    if previousCost == nil then
      if memoizedStateCount >= maxMemoizedStates then
        bestCosts = {}
        memoizedStateCount = 0
        memoizationResets = memoizationResets + 1
        interruption.suffixCache.clear()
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
    child.cost = child.cost + travelSeconds + estimate.taskSeconds * taskTimeWeight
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

  local function reportActionExpansion(node)
    local path = node.path
    if not path or type(path.stop) ~= "table"
      or type(path.stop.routeKey) ~= "string" then
      return
    end

    local function pathZone(pathNode)
      while pathNode do
        local stop = pathNode.stop
        local point = type(stop) == "table" and stop.point
        if type(point) == "table" and point.zone ~= nil then
          return tostring(point.zone)
        end
        pathNode = pathNode.previous
      end
      local point = startNode.point
      return type(point) == "table" and point.zone ~= nil
        and tostring(point.zone) or nil
    end

    local previousPath = path.previous
    local point = path.stop.point
    local toZone = type(point) == "table" and point.zone
      or type(node.point) == "table" and node.point.zone
      or pathZone(path)
    local previousStop = previousPath and previousPath.stop
    reportCallbacks.onActionExpansion({
      routeKey = path.stop.routeKey,
      kind = path.stop.kind or "unknown",
      task = path.stop.questTitle or path.stop.title or path.stop.name,
      predecessorRouteKey = type(previousStop) == "table"
        and previousStop.routeKey or nil,
      fromZone = pathZone(previousPath),
      toZone = toZone ~= nil and tostring(toZone) or nil,
      depth = node.depth,
      expandedStates = expanded,
      travelSeconds = path.travelSeconds,
    })
  end

  local scheduleNode
  local function explore(node, scheduleChild)
    if limitReached or searchFailure then return end
    if searchCheckpoint(true, node, node.searchCursor) then
      interruption.suffixCache.markIncomplete(node.path)
      return
    end
    if maxExpansions and expanded >= maxExpansions then
      interruption.suffixCache.markIncomplete(node.path)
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
    if reportCallbacks.onActionExpansion then
      reportActionExpansion(node)
    end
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
      if interruption.suffixCache.enabled then
        interruption.suffixCache.rememberGoal(node)
      end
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
        interruption.suffixCache.publish(node, treeNode)
      end
      if treeNode and treeNode.status == "exploring" then
        treeNode.status = "goal"
      end
      if interruption.suffixCache.enabled then
        interruption.suffixCache.finalize(node)
      end
      activeStates = activeStates - 1
      return
    end

    if reportCallbacks.atDepthLimit(node) then
      interruption.suffixCache.markIncomplete(node.path)
      if treeNode then treeNode.status = "depthLimit" end
      activeStates = activeStates - 1
      return
    end
    if interruption.suffixCache.enabled
      and interruption.suffixCache.reuse(node, treeNode) then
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
      interruption.suffixCache.markIncomplete(node.path)
      activeStates = activeStates - 1
      return
    end
    if limitReached or searchFailure then
      interruption.suffixCache.markIncomplete(node.path)
      activeStates = activeStates - 1
      return
    end
    if interruption.suffixCache.enabled
      and interruption.suffixCache.tryKnownCandidate(node, treeNode) then
      if limitReached or searchFailure then
        interruption.suffixCache.markIncomplete(node.path)
        activeStates = activeStates - 1
        return
      end
      local updatedLowerBound = nodeLowerBound or lowerBoundSeconds(node)
      if updatedLowerBound >= bestCost
        - interruption.minimumImprovementSeconds then
        interruption.lowerBoundPrunes = interruption.lowerBoundPrunes + 1
        interruption.suffixCache.markIncomplete(node.path)
        if treeNode then treeNode.status = "prunedLowerBound" end
        activeStates = activeStates - 1
        return
      end
    end

    if node.availabilityDirty and discoverStops then
      interruption.suffixCache.markIncomplete(node.path)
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
        interruption.suffixCache.markIncomplete(node.path)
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
        interruption.suffixCache.markIncomplete(node.path)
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
        interruption.suffixCache.markIncomplete(node.path)
        activeStates = activeStates - 1
        return
      end
      if appended > 0 then
        interruption.suffixCache.routeVersion =
          interruption.suffixCache.routeVersion + 1
        interruption.suffixCache.clear()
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
    local currentRegion = regionGate.mode and type(node.point) == "table"
      and node.point.zone ~= nil and tostring(node.point.zone) or nil
    local hasLocalCandidate = false
    if currentRegion and nodeCandidateMemo then
      for index = 1, #route do
        local memo = nodeCandidateMemo[index]
        if not candidateDone(node.done, route, index)
          and memo and memo.eligible
          and regionGate.stopHasRegion(route[index], currentRegion) then
          hasLocalCandidate = true
          break
        end
      end
    end
    if node.depth == 0 and not node.bestFirstSearch then
      rootBranchCount = nodeCandidateCount
      if reportProgress then
        reportProgress(expanded, searchMetrics(node, nodeEvaluation))
      end
    end
    local hasActionCandidate, levelBlocked = false, false
    local applicableActionCount, generatedBranchCount, incumbentPruneCount = 0, 0, 0
    local tierBlockedCount = 0
    local rootXPGrindBranchPending = false
    local lastCheckedBestCost = bestCost
    local activeQuestLevel = interruption.searchProfile.strictQuestLevelTiers
      and interruption.searchProfile.nextRequiredQuestLevel(
        node, nodeCandidateMemo) or nil
    local orderPosition = 1
    while orderPosition <= nodeCandidateCount do
      if (requireAllTasks or xpBoundTargetLevel) and bestCost < lastCheckedBestCost then
        lastCheckedBestCost = bestCost
        -- A child may have found a route as cheap as this entire subtree.
        if (nodeLowerBound or lowerBoundSeconds(node))
          >= bestCost - interruption.minimumImprovementSeconds then
          interruption.lowerBoundPrunes =
            interruption.lowerBoundPrunes + 1
          interruption.suffixCache.markIncomplete(node.path)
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
      if searchCheckpoint(false, node, cursor) then
        interruption.suffixCache.markIncomplete(node.path)
        break
      end
      local selectedCandidate = not candidatePreview or captureCandidates
        or forcedChoice and stop.routeKey == forcedChoice.routeKey
      local candidatePending = not candidateDone(node.done, route, index)
      local candidateQuestLevel = interruption.searchProfile.strictQuestLevelTiers
        and interruption.searchProfile.stopQuestLevel(stop, node) or nil
      local tierBlocked = interruption.searchProfile.strictQuestLevelTiers
        and candidatePending
        and activeQuestLevel ~= nil
        and (candidateQuestLevel == nil or candidateQuestLevel > activeQuestLevel)
      if candidatePending and tierBlocked then
        tierBlockedCount = tierBlockedCount + 1
      end
      local regionGateBlocked = currentRegion and hasLocalCandidate
        and not regionGate.stopHasRegion(stop, currentRegion)
      local memo = nodeCandidateMemo and nodeCandidateMemo[index]
      if selectedCandidate and candidatePending and regionGateBlocked
        and memo and memo.eligible then
        regionGate.skippedCandidates = regionGate.skippedCandidates + 1
      end
      if selectedCandidate and candidatePending and not regionGateBlocked
        and not tierBlocked then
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
                local child = interruption.dfsNodeFrames
                  and interruption.dfsNodeFrames.acquire(activeStates + 1) or {}
                child.cost = node.cost
                child.depth = node.depth + 1
                child.key = key
                child.state = actionCandidate.state
                child.xpState = actionCandidate.xpState
                child.point = node.point
                child.done = done
                child.lastIndex = index
                child.path = {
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
                }
                child.hearthstoneUsed = node.hearthstoneUsed
                child.availability = node.availability
                child.availabilityDirty = availabilityDirty
                child.lastStop = stop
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
                  * interruption.searchProfile.taskTimeWeight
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
                local child = interruption.dfsNodeFrames
                  and interruption.dfsNodeFrames.acquire(activeStates + 1) or {}
                child.cost = cost
                child.depth = node.depth + 1
                child.key = key
                child.state = actionCandidate.state
                child.xpState = actionCandidate.xpState
                child.point = nextPoint
                child.done = done
                child.lastIndex = index
                child.path = {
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
                }
                child.hearthstoneUsed = hearthstoneUsed
                child.availability = node.availability
                child.availabilityDirty = availabilityDirty
                child.lastStop = stop
                child.parentSearchTreeID = treeNode and treeNode.id
                  or node.searchTreeID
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
              local child = interruption.dfsNodeFrames
                and interruption.dfsNodeFrames.acquire(activeStates + 1) or {}
              child.cost = node.cost
              child.depth = node.depth + 1
              child.key = key
              child.state = actionState
              child.xpState = actionXPState
              child.point = node.point
              child.done = node.done
              child.lastIndex = node.lastIndex
              child.path = {
                previous = node.path,
                stop = actionStop,
                projectedXP = grindXP,
                hearthstone = false,
                travelSeconds = nil,
                taskSeconds = availableTaskSeconds,
                travelEstimateError = costError,
              }
              child.hearthstoneUsed = node.hearthstoneUsed
              child.availability = node.availability
              child.availabilityDirty = true
              child.lastStop = grindStop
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
                  * interruption.searchProfile.taskTimeWeight
              if cost < bestCost - interruption.minimumImprovementSeconds then
                generatedBranchCount = generatedBranchCount + 1
                local hearthstoneUsed =
                  node.hearthstoneUsed or travelChoice.hearthstone
                local nextPoint = costEstimate.point
                local key = childStateKey(node.done, actionState,
                  actionXPState, nextPoint, hearthstoneUsed, node.availability,
                  true)
                local child = interruption.dfsNodeFrames
                  and interruption.dfsNodeFrames.acquire(activeStates + 1) or {}
                child.cost = cost
                child.depth = node.depth + 1
                child.key = key
                child.state = actionState
                child.xpState = actionXPState
                child.point = nextPoint
                child.done = node.done
                child.lastIndex = node.lastIndex
                child.path = {
                  previous = node.path,
                  stop = actionStop,
                  projectedXP = grindXP,
                  hearthstone = travelChoice.hearthstone,
                  travelSeconds = travelChoice.seconds,
                  taskSeconds = costEstimate.taskSeconds,
                }
                child.hearthstoneUsed = hearthstoneUsed
                child.availability = node.availability
                child.availabilityDirty = true
                child.lastStop = grindStop
                child.parentSearchTreeID = treeNode and treeNode.id
                  or node.searchTreeID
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
    if incumbentPruneCount > 0 or limitReached or searchFailure then
      interruption.suffixCache.markIncomplete(node.path)
    end
    if generatedBranchCount == 0 and incumbentPruneCount == 0
      and not limitReached and not searchFailure then
      reportCallbacks.atDeadEnd(
        node, levelBlocked, applicableActionCount, nodeCandidateMemo,
        activeQuestLevel, tierBlockedCount)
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
    if interruption.suffixCache.enabled then
      interruption.suffixCache.finalize(node)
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
    if interruption.suffixCache.enabled and node.path then
      node.path.suffixStateKey = node.key
      node.path.suffixStateCost = node.cost
      node.path.suffixStateDepth = node.depth
      node.path.suffixStateCacheable =
        not (discoverStops and node.availabilityDirty == true)
      node.path.suffixRouteVersion = interruption.suffixCache.routeVersion
    end
    if not bestFirstSearch then
      if interruption.dfsNodeFrames then
        -- Sweep transitions can keep logical node.depth unchanged.
        local frameIndex = activeStates + 1
        local frame = interruption.dfsNodeFrames.frames[frameIndex]
        if not frame then
          frame = interruption.dfsNodeFrames.acquire(frameIndex)
        elseif node ~= frame then
          interruption.dfsNodeFrames.reuseCount =
            interruption.dfsNodeFrames.reuseCount + 1
          for key in pairs(frame) do frame[key] = nil end
        end
        if node ~= frame then
          for key, value in pairs(node) do frame[key] = value end
          node = frame
        end
      end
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
    local exact = not regionGate.mode and not limitReached
      and not reportCallbacks.depthLimitReached
      and interruption.minimumImprovementSeconds == 0
      and unestimatedCandidateCount == 0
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
      or "Goal search stopped before a route was found."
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
    if options.allowUnknownSourceFallback ~= true then
      return GoalPlanner.SearchRoute(route, plan, state, origin, travelTime, options)
    end
    removeExcluded = function(stops) return stops end
    exclusionRevision = function() return 0 end
  end
  local restarts = 0
  local routeWithFallbacks = route
  local fallbackStops, fallbackKeys = {}, {}
  local fallbackAttempts = 0
  local fallbackDeadEnd
  local fallbackExpandedStates = 0
  local function addUnknownSourceFallbacks(deadEnd)
    local additions = {}
    for _, blocked in ipairs(type(deadEnd) == "table"
        and type(deadEnd.blockedTasks) == "table" and deadEnd.blockedTasks or {}) do
      local itemID = tonumber(blocked.fallbackItemID)
      local count = tonumber(blocked.fallbackItemCount)
      local key = type(blocked.routeKey) == "string"
        and blocked.routeKey .. ":" .. tostring(itemID) or nil
      if blocked.unknownSourceFallback == true and key and not fallbackKeys[key]
        and itemID and itemID > 0 and itemID == math.floor(itemID)
        and count and count > 0 and count == math.floor(count) then
        fallbackKeys[key] = true
        additions[#additions + 1] = {
          kind = "unknownSource",
          routeKey = "unknown-source:" .. blocked.routeKey,
          questID = tonumber(blocked.questID),
          name = "Unknown source",
          title = string.format("Unknown source: item #%d x%d", itemID, count),
          objectiveText = string.format(
            "Assume item #%d x%d acquired; no known source or location",
            itemID, count),
          objectiveItemID = itemID,
          objectiveRequired = count,
          objectiveCurrent = 0,
          objectiveCurrentKnown = true,
          inventoryTracked = true,
          unknownSourceFallback = true,
          noLocation = true,
          estimatedTravelSeconds = 0,
          estimatedTaskSeconds = 0,
          details = {
            "WARNING: item acquisition is assumed because no selected source or Auction House location was available.",
          },
        }
      end
    end
    if #additions == 0 then return false end
    if routeWithFallbacks == route then
      routeWithFallbacks = {}
      for key, value in pairs(route or {}) do routeWithFallbacks[key] = value end
    end
    for _, stop in ipairs(additions) do
      fallbackStops[#fallbackStops + 1] = stop
      routeWithFallbacks[#routeWithFallbacks + 1] = stop
    end
    fallbackAttempts = fallbackAttempts + 1
    fallbackDeadEnd = fallbackDeadEnd or deadEnd
    if type(options.onUnknownSourceFallback) == "function" then
      options.onUnknownSourceFallback(additions, fallbackAttempts)
    end
    return true
  end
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
      removeExcluded(routeWithFallbacks), plan, state, origin, travelTime, runOptions)
    if exclusionRevision() ~= revision then excludedMidSearch = true end
    if not excludedMidSearch then
      local retryWithFallback = not result and type(info) == "table"
        and info.status == "deadEnd"
        and options.allowUnknownSourceFallback == true
        and addUnknownSourceFallbacks(info.deadEnd)
      if not retryWithFallback then
        if #fallbackStops > 0 and type(info) == "table" then
          info.exact = false
          info.approximate = true
          info.totalExpandedStates = fallbackExpandedStates
            + (tonumber(info.expandedStates) or 0)
          info.unknownSourceFallback = true
          info.unknownSourceFallbackAttempts = fallbackAttempts
          info.unknownSourceFallbackStops = fallbackStops
          info.fallbackDeadEnd = fallbackDeadEnd
          if type(result) == "table" and type(result.goalSearch) == "table" then
            result.goalSearch = info
          end
        end
        if type(info) == "table" and restarts > 0 then
          info.exclusionRestarts = restarts
        end
        return result, info, failure
      end
      fallbackExpandedStates = fallbackExpandedStates
        + (type(info) == "table" and tonumber(info.expandedStates) or 0)
    else
      restarts = restarts + 1
      if type(options.onExclusionRestart) == "function" then
        options.onExclusionRestart(restarts)
      end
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
  if options.requireAllTasks == true and options.questPickupLevelGates == true
    and options.questPickupWindowLevels ~= nil
    and not validQuestPickupWindowLevels(options.questPickupWindowLevels) then
    return nil, "The quest-pickup window must be a whole number from 1 to 10."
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
  local initialXPState = xpState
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
  local lastQuestLevel, sawUnknownQuestLevel = nil, false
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
  if options.requireAllTasks == true and options.questPickupLevelGates == true then
    eligibility.questPickupGate = createQuestPickupLevelGate(
      actionStops, conditionalTasks, options.questLevelForStop,
      options.questPickupWindowLevels, current.level)
  end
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
    if options.strictQuestLevelTiers then
      local level = resolvedQuestLevel(stop, options.questLevelForStop, node)
      if level == nil then
        sawUnknownQuestLevel = true
      elseif sawUnknownQuestLevel
        or lastQuestLevel ~= nil and level < lastQuestLevel then
        return nil, "The saved route does not follow strict Questie quest-level tiers."
      else
        lastQuestLevel = level
      end
    end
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
    -- A resumed route may retain measured leg costs when current travel data is incomplete.
    if options.allowSavedIncumbentCosts == true
      and (not estimate or not estimate.travelChoices[1])
      and type(estimateError) == "string"
      and (estimateError:find("route leg cannot be estimated", 1, true)
        or estimateError:find("No usable travel-time estimate", 1, true)) then
      local savedTravel = tonumber(stop.savedIncumbentTravelSeconds)
      local savedTask = tonumber(stop.savedIncumbentTaskSeconds)
      local hearthstoneSurcharge = stop.hearthstoneBefore and 10 or 0
      if number(savedTravel) and savedTravel >= hearthstoneSurcharge
        and number(savedTask) and savedTask >= 0 then
        estimate = {
          taskSeconds = savedTask,
          travelChoices = {
            { seconds = savedTravel - hearthstoneSurcharge, hearthstone = false },
          },
          point = hasRoutePoint(stop.point) and stop.point or point,
        }
      end
    end
    if not estimate or not estimate.travelChoices[1] then
      return nil, "Route step " .. tostring(index) .. " has no usable cost: "
        .. tostring(estimateError)
    end
    if stop.noLocation ~= true and hasRoutePoint(estimate.point) then
      stop = stopWithPoint(stop, estimate.point)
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
  local traced, traceError = attachProjectedXPTrace(result, initialXPState)
  if not traced then
    return nil, "Could not record player XP by route step: " .. tostring(traceError)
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

  local catalog = route.replayObjectiveCatalog
    or GoalActionProvider.CreateContext(route).catalog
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
