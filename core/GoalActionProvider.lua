local _, ToDo = ...
ToDo = ToDo or {}

local GoalActionProvider = {}
ToDo.GoalActionProvider = GoalActionProvider
local NUMERIC_DONE_BITS = {}
for index = 1, 32 do
  NUMERIC_DONE_BITS[index] = 2 ^ (index - 1)
end

local function addObjectiveCatalogEntry(catalog, stop)
  local questID = tonumber(stop.questID)
  local objectiveID = tonumber(stop.questObjectiveIndex)
  local required = tonumber(stop.objectiveRequired)
  if (stop.kind == "availableQuest" or stop.handInOnly == true)
    and stop.objectiveFree == true and questID and questID > 0 then
    catalog[questID] = catalog[questID] or {}
  elseif stop.kind == "objective" and questID and objectiveID and required
    and questID > 0 and objectiveID > 0 and required > 0 then
    catalog[questID] = catalog[questID] or {}
    local current = tonumber(stop.objectiveCurrent) or 0
    local previous = catalog[questID][objectiveID]
    if not previous or required > previous.required then
      catalog[questID][objectiveID] = {
        text = stop.objectiveText,
        current = current,
        required = required,
        complete = current >= required,
        itemID = stop.inventoryTracked == true and tonumber(stop.objectiveItemID) or nil,
      }
    end
  end
  if stop.kind == "turnin" and questID and questID > 0 then
    for _, item in ipairs(type(stop.assumedConsumedItems) == "table"
        and stop.assumedConsumedItems or {}) do
      local id, count = tonumber(item.objectiveID), tonumber(item.required)
      if id and id > 0 and count and count > 0 then
        catalog[questID] = catalog[questID] or {}
        local objective = catalog[questID][id]
        if not objective then
          objective = { current = 0, required = count, complete = false }
          catalog[questID][id] = objective
        end
        objective.itemID = tonumber(item.itemID)
      end
    end
  end
end

local function objectiveCatalog(route)
  local catalog = {}
  for _, stop in ipairs(route or {}) do
    addObjectiveCatalogEntry(catalog, stop)
  end
  return catalog
end

local function actionDefinition(stop, index)
  return {
    index = index,
    stop = stop,
    requiredPlayerLevel = tonumber(stop.requiredPlayerLevel),
    availabilityQuestID = tonumber(stop.goalAvailabilityQuestID),
    requiredStopKeys = stop.pairedRequiredStopKeys or stop.requiredStopKeys or {},
    noLocation = stop.noLocation == true,
  }
end

local function actionIsDone(options, index)
  if type(options.done) == "number" then
    local bitValue = NUMERIC_DONE_BITS[index]
    if not bitValue then error("numeric done mask exceeds 32 tasks", 2) end
    return math.floor(options.done / bitValue) % 2 == 1
  end
  if type(options.done) == "string" then
    local bitValue = 2 ^ ((index - 1) % 8)
    local byte = string.byte(options.done, math.floor((index - 1) / 8) + 1)
    return byte ~= nil and byte % (bitValue * 2) >= bitValue
  end
  return options.isDone(index)
end

-- Every held quest occupies a log slot, so pickups wait until hand-ins free
-- one. States copy activeQuests on write, so the
-- table identifies the count.
local function questLogCount(context, activeQuests)
  local count = context.questLogCounts[activeQuests]
  if count then return count end
  count = 0
  for _ in pairs(activeQuests) do count = count + 1 end
  context.questLogCounts[activeQuests] = count
  return count
end

local function stopSatisfiedByState(stop, state, catalog)
  if type(stop) ~= "table" or type(state) ~= "table" then return false end
  local questID = tonumber(stop.questID)
  if not questID then return false end
  local completed = type(state.completedQuests) == "table"
    and state.completedQuests[questID] == true
  if stop.kind == "availableQuest" then
    return completed or type(state.activeQuests) == "table"
      and state.activeQuests[questID] ~= nil
  end
  if stop.kind == "objective" then
    if completed then return true end
    if stop.inventoryRequired then
      local target = ToDo.TaskActionSimulator.ItemInventoryTarget(state, stop, catalog)
      local itemID = tonumber(stop.objectiveItemID)
      local owned = itemID and tonumber(state.bagItems[itemID]) or 0
      if target and owned < target then return false end
    end
    local objectiveID = tonumber(stop.questObjectiveIndex)
    local questObjectives = type(state.questObjectives) == "table"
      and state.questObjectives[questID]
    local progress = objectiveID and type(questObjectives) == "table"
      and questObjectives[objectiveID]
    if type(progress) ~= "table" then return false end
    local required = tonumber(stop.objectiveRequired or progress.required)
    local current = tonumber(progress.current) or 0
    return progress.complete == true
      or required and required > 0 and current >= required or false
  end
  if stop.kind == "turnin" then return completed end
  return false
end

function GoalActionProvider.IsStopSatisfied(stop, state, context)
  return stopSatisfiedByState(stop, state, context and context.catalog)
end

-- Indexes the tasks that take or release a quest-log slot.
local function indexQuestLogStop(context, stop, index)
  if stop.kind == "availableQuest" and stop.goalOptional ~= true then
    context.requiredPickups[#context.requiredPickups + 1] = index
  end
  local released = {}
  if stop.kind == "turnin" then
    released[1] = tonumber(stop.questID)
  end
  for _, questID in ipairs(released) do
    context.questLogReleases[questID] = context.questLogReleases[questID] or {}
    table.insert(context.questLogReleases[questID], index)
  end
end

local function canLeaveQuestLog(context, options, questID)
  for _, index in ipairs(context.questLogReleases[tonumber(questID)] or {}) do
    if not actionIsDone(options, index) then return true end
  end
  return false
end

-- Accepting a quest that no remaining task hands in keeps its slot for the
-- rest of the route. Refuse it when that would leave every slot held by such
-- quests while another required pickup still needs one.
local function questLogSlotTrapped(stop, index, node, context, options)
  if stop.handInAtStarter then return false end
  local questID = tonumber(stop.questID)
  local pending = false
  for _, pickupIndex in ipairs(context.requiredPickups) do
    if pickupIndex ~= index and not actionIsDone(options, pickupIndex)
      and tonumber(context.actions[pickupIndex].stop.questID) ~= questID then
      pending = true
      break
    end
  end
  if not pending then return false end
  local held = canLeaveQuestLog(context, options, questID) and 0 or 1
  for activeID in pairs(node.state.activeQuests) do
    if not canLeaveQuestLog(context, options, activeID) then held = held + 1 end
  end
  return held >= ToDo.ActionState.MAX_QUEST_LOG_SIZE
end

function GoalActionProvider.CreateContext(route)
  local context = {
    routeKeyIndices = {},
    actions = {},
    blockedDependencies = {},
    questLogCounts = setmetatable({}, { __mode = "k" }),
    requiredPickups = {},
    questLogReleases = {},
    catalog = objectiveCatalog(route),
  }
  for index, stop in ipairs(route or {}) do
    if type(stop.routeKey) == "string" then
      context.routeKeyIndices[stop.routeKey] =
        context.routeKeyIndices[stop.routeKey] or index
    end
  end
  for index, stop in ipairs(route or {}) do
    context.actions[index] = actionDefinition(stop, index)
    indexQuestLogStop(context, stop, index)
  end
  return context
end

function GoalActionProvider.AppendDiscoveredStops(route, context, stops)
  if type(stops) ~= "table" then
    return nil, "Dynamic quest discovery did not return a stop list."
  end
  local appended, discoveredQuestIDs, addedIndices = 0, {}, {}
  for _, stop in ipairs(stops) do
    if type(stop) ~= "table" or type(stop.routeKey) ~= "string"
      or stop.routeKey == "" then
      return nil, "A dynamically discovered quest task has no route key."
    end
    if not context.routeKeyIndices[stop.routeKey] then
      route[#route + 1] = stop
      context.routeKeyIndices[stop.routeKey] = #route
      addedIndices[#addedIndices + 1] = #route
      addObjectiveCatalogEntry(context.catalog, stop)
      local questID = tonumber(stop.goalAvailabilityQuestID)
      if questID then discoveredQuestIDs[questID] = true end
      appended = appended + 1
    end
  end
  for _, index in ipairs(addedIndices) do
    context.actions[index] = actionDefinition(route[index], index)
    if context.requiredPickups then indexQuestLogStop(context, route[index], index) end
  end
  return appended, nil, discoveredQuestIDs
end

-- A blocked prerequisite remains blocked while its done bit and the relevant
-- quest snapshot are unchanged. Reducer transitions copy quest snapshots.
function GoalActionProvider.HasUnchangedBlockedDependency(index, node, context, options)
  local blocked = context.blockedDependencies[index]
  if not blocked then return false end
  local dependencyIndex = context.routeKeyIndices[blocked.key]
  if blocked.missing then return dependencyIndex == nil end
  if dependencyIndex ~= blocked.index then return false end
  if actionIsDone(options, dependencyIndex) then return false end
  local state, questID = node.state, blocked.questID
  return type(state.activeQuests) == "table"
    and type(state.completedQuests) == "table"
    and type(state.questObjectives) == "table"
    and state.activeQuests[questID] == blocked.active
    and state.completedQuests[questID] == blocked.completed
    and state.questObjectives[questID] == blocked.objectives
    and (not blocked.inventoryTracked
      or state.bagItems == blocked.bags and state.activeQuests == blocked.activeQuests
        and state.questObjectives == blocked.questObjectives
        and state.plannedItemReservations == blocked.plannedItemReservations)
end

function GoalActionProvider.GetApplicableAction(stop, index, node, _plan, context, options)
  options = type(options) == "table" and options or {}
  if type(options.isDone) ~= "function" and type(options.done) ~= "string"
    and type(options.done) ~= "number" then
    return nil, "Goal action eligibility requires a completed-action snapshot."
  end
  local action = context and context.actions and context.actions[index]
  if type(action) ~= "table" or action.stop ~= stop then
    action = actionDefinition(stop, index)
  end
  if actionIsDone(options, index) then return nil end
  local pairedTurnInKey = node.lastStop and node.lastStop.pairedTurnInKey
  if pairedTurnInKey and stop.routeKey ~= pairedTurnInKey then
    return nil, nil, "pairedTurnInPending", pairedTurnInKey
  end
  if stop.kind == "availableQuest" and context and context.questLogCounts
    and type(node.state.activeQuests) == "table" then
    local held = questLogCount(context, node.state.activeQuests)
    local size = ToDo.ActionState.MAX_QUEST_LOG_SIZE
    if held >= size then return nil, nil, "questLogFull", size end
    if options.reserveQuestLogSlot and context.requiredPickups and held + 1 >= size
      and questLogSlotTrapped(stop, index, node, context, options) then
      return nil, nil, "questLogReserved", size
    end
  end

  local availabilityQuestID = action.availabilityQuestID
  if availabilityQuestID
    and not (node.availability
      and node.availability.available[availabilityQuestID] == true) then
    return nil, nil, "questUnavailable", availabilityQuestID
  end

  if stop.kind == "availableQuest"
    and type(options.questPickupGate) == "function" then
    local blocked, blockerQuestID = options.questPickupGate(stop, node)
    if blocked then
      return nil, nil, "questPickupLevelGate", blockerQuestID
    end
  end

  for _, key in ipairs(action.requiredStopKeys) do
    local dependencyIndex = context.routeKeyIndices[key]
    local dependency = dependencyIndex and context.actions[dependencyIndex]
    if type(dependency) ~= "table" then
      context.blockedDependencies[index] = { key = key, missing = true }
      return nil, nil, "missingDependency", key
    end
    if not actionIsDone(options, dependencyIndex)
      and not stopSatisfiedByState(dependency.stop, node.state, context.catalog) then
      local questID = tonumber(dependency.stop.questID)
      if questID and type(node.state.activeQuests) == "table"
        and type(node.state.completedQuests) == "table"
        and type(node.state.questObjectives) == "table" then
        context.blockedDependencies[index] = {
          key = key, index = dependencyIndex, questID = questID,
          active = node.state.activeQuests[questID],
          completed = node.state.completedQuests[questID],
          objectives = node.state.questObjectives[questID],
          inventoryTracked = dependency.stop.inventoryRequired ~= nil,
          bags = node.state.bagItems,
          activeQuests = node.state.activeQuests,
          questObjectives = node.state.questObjectives,
          plannedItemReservations = node.state.plannedItemReservations,
        }
      end
      return nil, nil, "dependencyIncomplete", key
    end
  end
  context.blockedDependencies[index] = nil

  local requiredLevel = action.requiredPlayerLevel
  if requiredLevel and (tonumber(node.state.level) or 0) < requiredLevel then
    return nil, nil, "levelBlocked", requiredLevel
  end
  if stop.pairedTurnInKey then
    for _, requirement in ipairs(stop.precollectItemRequirements or {}) do
      local target = ToDo.TaskActionSimulator.ItemInventoryTarget(node.state, {
        inventoryTracked = true,
        questID = stop.questID,
        objectiveItemID = requirement.itemID,
        objectiveRequired = requirement.required,
      }, context.catalog)
      local owned = tonumber(node.state.bagItems[requirement.itemID]) or 0
      if owned < (target or requirement.required) then
        return nil, nil, "itemsMissing", requirement.itemID
      end
    end
  end
  local bagItems = type(node.state.bagItems) == "table" and node.state.bagItems or {}
  local function held(itemID)
    itemID = tonumber(itemID)
    return itemID and (tonumber(bagItems[itemID]) or 0) or 0
  end
  if stop.kind == "craftReagent" or stop.kind == "craft" then
    local objectiveIndex = stop.craftObjectiveKey
      and context.routeKeyIndices[stop.craftObjectiveKey]
    local goalItemID = tonumber(stop.craftGoalItemID)
    if objectiveIndex and actionIsDone(options, objectiveIndex)
      or goalItemID and held(goalItemID) >= (tonumber(stop.craftGoalRequired) or 1) then
      return nil, nil, "craftNotNeeded", goalItemID
    end
    if stop.kind == "craftReagent"
      and held(stop.objectiveItemID) >= (tonumber(stop.objectiveRequired) or 1) then
      return nil, nil, "craftNotNeeded", stop.objectiveItemID
    end
    if stop.kind == "craftReagent" and stop.requiresHeldItem == true then
      return nil, nil, "itemsMissing", stop.objectiveItemID
    end
    for _, reagent in ipairs(stop.kind == "craft" and stop.craftReagents or {}) do
      if held(reagent.itemID) < (tonumber(reagent.count) or 1) then
        return nil, nil, "itemsMissing", reagent.itemID
      end
    end
  elseif stop.requiresHeldItem == true
    and held(stop.objectiveItemID) < (tonumber(stop.objectiveRequired) or 1) then
    return nil, nil, "itemsMissing", stop.objectiveItemID
  end
  -- Candidate ranking only needs the gates; the chosen action is simulated
  -- when it is expanded.
  if options.gatesOnly == true then return true end

  local actionModel = ToDo.GoalActionModel
  if type(actionModel) ~= "table" or type(actionModel.ApplyStop) ~= "function" then
    return nil, "The goal action simulation module is unavailable."
  end
  local actions = options.captureActions == true and {} or nil
  local nextState, nextXPState, projectedXP, transitionError =
    actionModel.ApplyStop(node.state, stop, node.xpState, context.catalog, true,
      options.xpProjectionCache, actions, {
        copyOnWrite = true,
        captureActions = options.captureActions == true,
      })
  if not nextState then
    return nil, transitionError or "The candidate action could not be simulated."
  end
  local inventoryRequired, inventoryReservations =
    ToDo.TaskActionSimulator.ItemInventoryTarget(node.state, stop, context.catalog)
  return {
    index = index,
    stop = stop,
    state = nextState,
    xpState = nextXPState,
    projectedXP = projectedXP,
    actions = actions,
    inventoryRequired = inventoryRequired,
    inventoryReservations = inventoryReservations,
    inventoryCurrent = inventoryRequired and
      (tonumber(node.state.bagItems[tonumber(stop.objectiveItemID)]) or 0) or nil,
    noLocation = action.noLocation,
  }
end
