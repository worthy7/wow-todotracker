local _, ToDo = ...
ToDo = ToDo or {}

local GoalActionProvider = {}
ToDo.GoalActionProvider = GoalActionProvider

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
      }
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
    requiredStopKeys = stop.requiredStopKeys or {},
    noLocation = stop.noLocation == true,
  }
end

local function actionIsDone(options, index)
  if type(options.done) == "string" then
    local bitValue = 2 ^ ((index - 1) % 8)
    local byte = string.byte(options.done, math.floor((index - 1) / 8) + 1)
    return byte ~= nil and byte % (bitValue * 2) >= bitValue
  end
  return options.isDone(index)
end

-- Every held quest occupies a log slot, so pickups wait until hand-ins (or
-- the player's abandons) free one. States copy activeQuests on write, so the
-- table identifies the count.
local function questLogCount(context, activeQuests)
  local count = context.questLogCounts[activeQuests]
  if count then return count end
  count = 0
  for _ in pairs(activeQuests) do count = count + 1 end
  context.questLogCounts[activeQuests] = count
  return count
end

local function stopSatisfiedByState(stop, state)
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

function GoalActionProvider.CreateContext(route)
  local context = {
    routeKeyIndices = {},
    actions = {},
    blockedDependencies = {},
    questLogCounts = setmetatable({}, { __mode = "k" }),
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
end

function GoalActionProvider.GetApplicableAction(stop, index, node, _plan, context, options)
  options = type(options) == "table" and options or {}
  if type(options.isDone) ~= "function" and type(options.done) ~= "string" then
    return nil, "Goal action eligibility requires a completed-action snapshot."
  end
  local action = context and context.actions and context.actions[index]
  if type(action) ~= "table" or action.stop ~= stop then
    action = actionDefinition(stop, index)
  end
  if actionIsDone(options, index) then return nil end
  if stop.kind == "availableQuest" and context and context.questLogCounts
    and type(node.state.activeQuests) == "table"
    and questLogCount(context, node.state.activeQuests)
      >= ToDo.ActionState.MAX_QUEST_LOG_SIZE then
    return nil
  end

  local availabilityQuestID = action.availabilityQuestID
  if availabilityQuestID
    and not (node.availability
      and node.availability.available[availabilityQuestID] == true) then
    return nil
  end

  for _, key in ipairs(action.requiredStopKeys) do
    local dependencyIndex = context.routeKeyIndices[key]
    local dependency = dependencyIndex and context.actions[dependencyIndex]
    if type(dependency) ~= "table" then
      context.blockedDependencies[index] = { key = key, missing = true }
      return nil
    end
    if not actionIsDone(options, dependencyIndex)
      and not stopSatisfiedByState(dependency.stop, node.state) then
      local questID = tonumber(dependency.stop.questID)
      if questID and type(node.state.activeQuests) == "table"
        and type(node.state.completedQuests) == "table"
        and type(node.state.questObjectives) == "table" then
        context.blockedDependencies[index] = {
          key = key, index = dependencyIndex, questID = questID,
          active = node.state.activeQuests[questID],
          completed = node.state.completedQuests[questID],
          objectives = node.state.questObjectives[questID],
        }
      end
      return nil
    end
  end
  context.blockedDependencies[index] = nil

  local requiredLevel = action.requiredPlayerLevel
  if requiredLevel and (tonumber(node.state.level) or 0) < requiredLevel then
    return nil, nil, "levelBlocked"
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
  return {
    index = index,
    stop = stop,
    state = nextState,
    xpState = nextXPState,
    projectedXP = projectedXP,
    actions = actions,
    noLocation = action.noLocation,
  }
end
