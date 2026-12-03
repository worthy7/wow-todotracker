local _, ToDo = ...
ToDo = ToDo or {}

local Confirmation = {}
ToDo.RouteActionConfirmation = Confirmation

local flightEvents = {
  TAXIMAP_OPENED = true,
  TAXI_NODE_STATUS_CHANGED = true,
}

local function applyTaskWorkBreakdown(task, bagItems, learnedOverride)
  local resolver = ToDo.TaskWorkBreakdown
  if type(resolver) ~= "table"
    or type(resolver.ApplyTaskProgress) ~= "function" then
    return nil, "Task work-breakdown resolution is unavailable."
  end

  local state = {
    inventory = { bags = type(bagItems) == "table" and bagItems or {} },
    progress = {},
    completedActions = {},
  }
  for actionID, completed in pairs(type(task.completedActions) == "table"
      and task.completedActions or {}) do
    state.completedActions[actionID] = completed == true
  end
  local learned = task.recipeLearned == true
  if learnedOverride ~= nil then learned = learnedOverride == true end
  if not learned and tonumber(task.recipeID) then
    local catalog = ToDo.RecipeCatalog
    learned = type(catalog) == "table"
      and type(catalog.IsKnown) == "function"
      and catalog.IsKnown(task.recipeID) == true
  end
  local itemID = tonumber(task.recipeItemID or task.objectiveItemID)
  local rawItemCount = itemID and type(bagItems) == "table"
    and (bagItems[itemID] or bagItems[tostring(itemID)])
  local itemInBags = task.recipeItemInBags == true
    or tonumber(rawItemCount) ~= nil and tonumber(rawItemCount) > 0

  local function collect(node)
    if type(node) ~= "table" then return end
    if node.kind == "quantity" and type(node.progressID) == "string" then
      state.progress[node.progressID] =
        tonumber(task.objectiveCurrent) or tonumber(node.current) or 0
    elseif node.kind == "action" then
      local actionID = node.actionID
      if state.completedActions[actionID] == nil then
        local completed = task.objectiveSatisfied == true
          and actionID == task.routeKey
        if actionID == task.recipeAcquisitionRouteKey
          or ((task.kind == "recipeAcquisition"
            or task.kind == "recipeBankRetrieve") and actionID == task.routeKey) then
          completed = itemInBags or learned
        elseif actionID == task.recipeLearnRouteKey
          or (task.kind == "recipeLearn" and actionID == task.routeKey) then
          completed = learned
        end
        state.completedActions[actionID] = completed == true
      end
    end
    for _, child in ipairs(type(node.children) == "table" and node.children or {}) do
      collect(child)
    end
  end
  collect(task.workBreakdown)
  return resolver.ApplyTaskProgress(task, state)
end

function Confirmation.ExpectedAction(step)
  if type(step) ~= "table" then return nil end
  if step.preQuestCollectible == true then return nil end
  local questID = tonumber(step.questID)
  if step.kind == "objective" and questID and step.questObjectiveIndex then
    return {
      type = "completeQuestObjective",
      questID = questID,
      objectiveID = step.questObjectiveIndex,
      required = step.objectiveRequired,
      event = "QUEST_LOG_UPDATE",
    }
  end
  if step.kind == "turnin" and questID then
    return { type = "turnInQuest", questID = questID, event = "QUEST_TURNED_IN" }
  end
  if step.kind == "availableQuest" and questID then
    return { type = "acceptQuest", questID = questID, event = "QUEST_ACCEPTED" }
  end
  if step.kind == "flightPath" then
    local point = step.point or (type(step.points) == "table" and step.points[1])
    local nodeID = type(point) == "table" and tonumber(point.nodeID)
    if nodeID then
      return {
        type = step.flightPathStatus == "undiscovered"
          and "learnFlightPath" or "inspectFlightPath",
        flightPathID = nodeID,
        event = "TAXI_NODE_STATUS_CHANGED",
      }
    end
  end
end

function Confirmation.BuildPlannedQuestTaskIndex(steps, unmappedGroups,
    plannerInputs, taskListSourceTasks)
  local index = {
    objectives = {},
    accepts = {},
    turnIns = {},
    quests = {},
  }
  local function record(task)
    if type(task) ~= "table" then return end
    local questID = tonumber(task.questID)
    local plannedQuestID = tonumber(task.plannedForAvailableQuestID)
    if questID then index.quests[questID] = true end
    if plannedQuestID then index.quests[plannedQuestID] = true end
    if plannedQuestID then index.accepts[plannedQuestID] = true end
    local objectiveID = tonumber(task.questObjectiveIndex)
    if task.kind == "objective" and questID and objectiveID then
      index.objectives[questID] = index.objectives[questID] or {}
      index.objectives[questID][objectiveID] = true
    elseif task.kind == "availableQuest" and questID then
      index.accepts[questID] = true
    elseif task.kind == "turnin" and questID then
      index.turnIns[questID] = true
    end
    for _, alias in ipairs(type(task.parentQuestObjectiveAliases) == "table"
        and task.parentQuestObjectiveAliases or {}) do
      local parentQuestID = type(alias) == "table" and tonumber(alias.questID)
      local parentObjectiveID = type(alias) == "table"
        and tonumber(alias.objectiveIndex)
      if parentQuestID then index.quests[parentQuestID] = true end
      if parentQuestID and parentObjectiveID then
        index.objectives[parentQuestID] = index.objectives[parentQuestID] or {}
        index.objectives[parentQuestID][parentObjectiveID] = true
      end
    end
  end
  local function recordTasks(tasks)
    for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
      record(task)
    end
  end

  recordTasks(steps)
  for _, group in ipairs(type(unmappedGroups) == "table" and unmappedGroups or {}) do
    for _, row in ipairs(group.items or {}) do
      record(row.task)
    end
  end

  recordTasks(taskListSourceTasks)

  if type(plannerInputs) == "table" then
    recordTasks(plannerInputs.tasks)
    recordTasks(plannerInputs.optionalTasks)
    recordTasks(plannerInputs.conditionalTasks)
    recordTasks(plannerInputs.taskListSeedTasks)
    local context = plannerInputs.planningContext
    if type(context) == "table" then
      recordTasks(context.conditionalTasks)
      recordTasks(context.taskListSeedTasks)
      for _, row in ipairs(context.unmappedRows or {}) do
        record(row.task)
      end
    end
  end
  return index
end

local objectiveTextChangesOnlyWithProgress

function Confirmation.IsExpectedPlannerQuestChange(
    snapshot, eventName, eventQuestID, diff, taskListSourceTasks)
  if type(snapshot) ~= "table" or type(diff) ~= "table" then return false end
  local planned = Confirmation.BuildPlannedQuestTaskIndex(
    nil, nil, snapshot, taskListSourceTasks)
  local covered = {}
  for rawID in pairs(diff.addedQuestIDs or {}) do
    local id = tonumber(rawID)
    if not id or not planned.accepts[id] then return false end
    covered[id] = true
  end
  for rawID in pairs(diff.removedQuestIDs or {}) do
    local id = tonumber(rawID)
    local confirmed = type(diff.confirmedTurnInQuestIDs) == "table"
      and (diff.confirmedTurnInQuestIDs[rawID] or diff.confirmedTurnInQuestIDs[id])
    if not id or not planned.turnIns[id]
      or not (confirmed or eventName == "QUEST_TURNED_IN" and tonumber(eventQuestID) == id) then
      return false
    end
    covered[id] = true
  end
  for _, change in ipairs(diff.objectives or {}) do
    local id, objectiveID = tonumber(change.questID), tonumber(change.objectiveID)
    if not id or not objectiveID then return false end
    local added = diff.addedQuestIDs or {}
    if not added[id] and not added[tostring(id)] then
      local previous, current = change.previous, change.current
      local before = type(previous) == "table" and tonumber(previous.numFulfilled)
      local after = type(current) == "table" and tonumber(current.numFulfilled)
      local required = type(current) == "table" and tonumber(current.numRequired)
      if not (planned.objectives[id] and planned.objectives[id][objectiveID])
        or type(previous) ~= "table" or type(current) ~= "table"
        or previous.type ~= current.type
        or not required or required <= 0 or tonumber(previous.numRequired) ~= required
        or not before or not after or after < before or after > required
        or not objectiveTextChangesOnlyWithProgress(
          previous.text, current.text, before, after, required) then return false end
    end
    covered[id] = true
  end
  for rawID, change in pairs(diff.quests or {}) do
    local id = tonumber(rawID)
    local current = type(change) == "table" and change.current
    local previous = type(change) == "table" and change.previous
    if id and not covered[id] and type(current) == "table"
      and type(previous) == "table" and not previous.complete
      and current.complete == true and planned.turnIns[id] then
      covered[id] = true
    end
  end
  for rawID in pairs(diff.changedQuestIDs or {}) do
    if not covered[tonumber(rawID)] then return false end
  end
  return next(covered) ~= nil
end

function Confirmation.IsPendingPlannerTurnInProgress(
    snapshot, diff, pendingTurnIns, taskListSourceTasks)
  if type(snapshot) ~= "table" or type(diff) ~= "table"
    or type(pendingTurnIns) ~= "table" or #(diff.objectives or {}) == 0
    or next(diff.addedQuestIDs or {}) or next(diff.removedQuestIDs or {}) then
    return false
  end
  local planned = Confirmation.BuildPlannedQuestTaskIndex(
    nil, nil, snapshot, taskListSourceTasks)
  local state = snapshot.planningContext and snapshot.planningContext.goalState
  local covered = {}
  for _, change in ipairs(diff.objectives) do
    local id = tonumber(change.questID)
    local previous, current = change.previous, change.current
    if not id or not pendingTurnIns[id] or not planned.turnIns[id]
      or type(state) ~= "table" or type(state.activeQuests) ~= "table"
      or not (state.activeQuests[id] or state.activeQuests[tostring(id)])
      or type(previous) ~= "table" or type(current) ~= "table"
      or previous.type ~= current.type then
      return false
    end
    covered[id] = true
  end
  for rawID, change in pairs(diff.quests or {}) do
    local id = tonumber(rawID)
    if not id or not covered[id] or type(change.current) ~= "table"
      or change.current.failed == true then return false end
  end
  for rawID in pairs(diff.changedQuestIDs or {}) do
    if not covered[tonumber(rawID)] then return false end
  end
  return true
end

local function copyFields(value)
  local copy = {}
  for key, item in pairs(type(value) == "table" and value or {}) do
    copy[key] = item
  end
  return copy
end

local function replaceFields(target, source)
  for key in pairs(target) do
    if source[key] == nil then target[key] = nil end
  end
  for key, value in pairs(source) do target[key] = value end
end

function Confirmation.ApplyQuestEventToPlannerInputs(snapshot, eventName,
    questID, eventTasks)
  questID = tonumber(questID)
  if type(snapshot) ~= "table" or type(snapshot.tasks) ~= "table"
    or not questID or questID <= 0 or questID ~= math.floor(questID)
    or (eventName ~= "QUEST_ACCEPTED" and eventName ~= "QUEST_TURNED_IN") then
    return snapshot, false
  end

  local updated = copyFields(snapshot)
  local changed = false
  local fulfilledKey = (eventName == "QUEST_ACCEPTED" and "quest-accept:"
    or "quest-turnin:") .. tostring(questID)
  local hasEventTasks = eventName == "QUEST_ACCEPTED"
    and type(eventTasks) == "table"
  local eventTaskKeys = {}
  for _, task in ipairs(hasEventTasks and eventTasks or {}) do
    if type(task) == "table" and type(task.routeKey) == "string" then
      eventTaskKeys[task.routeKey] = true
    end
  end
  local function matches(task)
    if type(task) ~= "table" then return false end
    local taskQuestID = tonumber(task.questID)
    return taskQuestID == questID
      or tonumber(task.plannedForAvailableQuestID) == questID
  end
  local function taskList(items, conditional)
    local kept, activated = {}, {}
    for _, task in ipairs(type(items) == "table" and items or {}) do
      local plannedForQuest = type(task) == "table"
        and tonumber(task.plannedForAvailableQuestID) == questID
      local acceptedPickup = type(task) == "table"
        and task.kind == "availableQuest" and tonumber(task.questID) == questID
      local replaceAcceptedTask = hasEventTasks
        and type(task) == "table" and tonumber(task.questID) == questID
        and type(task.routeKey) == "string" and eventTaskKeys[task.routeKey]
      local remove = eventName == "QUEST_TURNED_IN" and matches(task)
        or eventName == "QUEST_ACCEPTED"
          and (plannedForQuest or acceptedPickup or replaceAcceptedTask)
      if remove then
        changed = true
        if eventName == "QUEST_ACCEPTED" and plannedForQuest and not replaceAcceptedTask then
          local active = copyFields(task)
          active.futureUntilAccepted = nil
          active.futureQuestStage = nil
          active.plannedForAvailableQuestID = nil
          if type(active.requiredStopKeys) == "table" then
            local required = {}
            for _, key in ipairs(active.requiredStopKeys) do
              if key ~= fulfilledKey then required[#required + 1] = key end
            end
            active.requiredStopKeys = #required > 0 and required or nil
          end
          activated[#activated + 1] = active
        end
      else
        local replacement = task
        if type(task) == "table" and type(task.requiredStopKeys) == "table" then
          local required = {}
          for _, key in ipairs(task.requiredStopKeys) do
            if key ~= fulfilledKey then required[#required + 1] = key end
          end
          if #required ~= #task.requiredStopKeys then
            replacement = copyFields(task)
            replacement.requiredStopKeys = #required > 0 and required or nil
            changed = true
          end
        end
        kept[#kept + 1] = replacement
      end
    end
    return kept, activated
  end

  local taskListResult, fallbackTasks = taskList(snapshot.tasks, false)
  local conditionalResult, fallbackConditional =
    taskList(snapshot.conditionalTasks, true)
  updated.tasks = taskListResult
  updated.conditionalTasks = conditionalResult
  local optionalActivated
  updated.optionalTasks, optionalActivated = taskList(snapshot.optionalTasks, false)
  for _, task in ipairs(optionalActivated) do
    updated.optionalTasks[#updated.optionalTasks + 1] = task
  end
  if type(snapshot.planningContext) == "table" then
    local context = copyFields(snapshot.planningContext)
    local contextActivated
    context.conditionalTasks, contextActivated =
      taskList(snapshot.planningContext.conditionalTasks, true)
    for _, task in ipairs(contextActivated) do
      taskListResult[#taskListResult + 1] = task
    end
    local rows = {}
    for _, row in ipairs(snapshot.planningContext.unmappedRows or {}) do
      local retained, activated = taskList({ row.task }, false)
      if #retained == 0 and #activated > 0 then retained = activated end
      if #retained > 0 then
        local updatedRow = copyFields(row)
        updatedRow.task = retained[1]
        rows[#rows + 1] = updatedRow
      end
    end
    context.unmappedRows = rows
    updated.planningContext = context
  end
  for _, task in ipairs(fallbackConditional) do
    taskListResult[#taskListResult + 1] = task
  end
  for _, task in ipairs(fallbackTasks) do
    taskListResult[#taskListResult + 1] = task
  end

  if hasEventTasks then
    local seen = {}
    for _, task in ipairs(taskListResult) do
      if type(task) == "table" and type(task.routeKey) == "string" then
        seen[task.routeKey] = true
      end
    end
    for _, task in ipairs(eventTasks) do
      if type(task) == "table" and task.kind ~= "availableQuest"
        and matches(task) then
        local routeKey = task.routeKey
        if type(routeKey) ~= "string" or not seen[routeKey] then
          local active = copyFields(task)
          active.futureUntilAccepted = nil
          active.futureQuestStage = nil
          active.plannedForAvailableQuestID = nil
          if type(active.requiredStopKeys) == "table" then
            local required = {}
            for _, key in ipairs(active.requiredStopKeys) do
              if key ~= fulfilledKey then required[#required + 1] = key end
            end
            active.requiredStopKeys = #required > 0 and required or nil
          end
          taskListResult[#taskListResult + 1] = active
          if type(routeKey) == "string" then seen[routeKey] = true end
          changed = true
        end
      end
    end
  end

  return updated, changed
end

function Confirmation.ApplyTurnedInQuestToTaskList(tasks, orderedSteps, questID)
  questID = tonumber(questID)
  if type(tasks) ~= "table" or type(orderedSteps) ~= "table"
    or not questID or questID <= 0
    or questID ~= math.floor(questID) then
    return tasks, 0
  end

  local fulfilledKey = "quest-turnin:" .. tostring(questID)
  local removedTasks = {}
  local changedCount = 0
  local function matches(task)
    return type(task) == "table"
      and (tonumber(task.questID) == questID
        or tonumber(task.plannedForAvailableQuestID) == questID)
  end
  for index = #tasks, 1, -1 do
    local task = tasks[index]
    if matches(task) then
      removedTasks[task] = true
      table.remove(tasks, index)
      changedCount = changedCount + 1
    end
  end
  for index = #orderedSteps, 1, -1 do
    local task = orderedSteps[index]
    if matches(task) or removedTasks[task] then
      table.remove(orderedSteps, index)
    end
  end

  for _, task in ipairs(tasks) do
    local requiredStopKeys = type(task) == "table" and task.requiredStopKeys
    if type(requiredStopKeys) == "table" then
      local retained, removed = {}, false
      for _, key in ipairs(requiredStopKeys) do
        if key == fulfilledKey then
          removed = true
        else
          retained[#retained + 1] = key
        end
      end
      if removed then
        task.requiredStopKeys = #retained > 0 and retained or nil
        changedCount = changedCount + 1
      end
    end
  end

  return tasks, changedCount
end

function Confirmation.FindUnexpectedAvailableQuestIDs(previousAvailability,
    currentAvailability, steps)
  local previous = type(previousAvailability) == "table"
    and previousAvailability.available or {}
  local current = type(currentAvailability) == "table"
    and currentAvailability.available or {}
  local planned = {}
  for _, step in ipairs(type(steps) == "table" and steps or {}) do
    local questID = step.kind == "availableQuest" and tonumber(step.questID)
    if questID then planned[questID] = true end
    local futureQuestID = step.futureQuestStage == true
      and tonumber(step.plannedForAvailableQuestID)
    if futureQuestID then planned[futureQuestID] = true end
  end

  local unexpected = {}
  for rawQuestID, available in pairs(current) do
    local questID = tonumber(rawQuestID)
    if available == true and questID and previous[questID] ~= true
      and previous[tostring(questID)] ~= true and not planned[questID] then
      unexpected[questID] = true
    end
  end
  return unexpected
end

function Confirmation.ApplyBagItemProgress(
    steps, bagItems, selectedIndices, completedObjectiveKeys)
  if type(steps) ~= "table" or type(bagItems) ~= "table" then
    return steps, 0, false
  end
  local updated = type(selectedIndices) == "table" and steps or copyFields(steps)
  local changedCount, thresholdChanged = 0, false
  local function sameItems(left, right)
    if left == right then return true end
    if type(left) ~= "table" or type(right) ~= "table"
      or #left ~= #right then
      return false
    end
    for itemIndex, item in ipairs(left) do
      if item ~= right[itemIndex] then return false end
    end
    return true
  end
  local function copyStep(step)
    local copy = {}
    for field, value in pairs(step) do copy[field] = value end
    return copy
  end
  local function bagCount(itemID)
    itemID = tonumber(itemID)
    return itemID and (tonumber(bagItems[itemID] or bagItems[tostring(itemID)]) or 0) or 0
  end
  if type(completedObjectiveKeys) ~= "table" then
    completedObjectiveKeys = {}
    for _, step in ipairs(steps) do
      if type(step) == "table" and step.kind == "objective"
        and type(step.routeKey) == "string" and step.objectiveSatisfied == true
        and step.inventoryTracked ~= true then
        completedObjectiveKeys[step.routeKey] = true
      end
    end
  end
  local indices = selectedIndices
  if type(indices) ~= "table" then
    indices = {}
    for index in ipairs(steps) do indices[#indices + 1] = index end
  end
  for _, index in ipairs(indices) do
    local step = steps[index]
    local replacement = step
    local changed = false
    local isCraftTask = type(step) == "table"
      and (step.kind == "craft" or step.kind == "craftReagent")
    local craftGoalItemID = isCraftTask and tonumber(step.craftGoalItemID)
    local craftGoalRequired = isCraftTask and tonumber(step.craftGoalRequired)
    local craftChainObsolete = isCraftTask and (
      completedObjectiveKeys[step.craftObjectiveKey] == true
      or craftGoalItemID and craftGoalRequired and craftGoalRequired > 0
        and bagCount(craftGoalItemID) >= craftGoalRequired) or false
    local progressStep = step
    if craftChainObsolete then
      if step.craftChainObsolete ~= true or step.objectiveSatisfied ~= true then
        replacement = copyStep(step)
        replacement.craftChainObsolete = true
        replacement.objectiveSatisfied = true
        changed = true
        thresholdChanged = true
      end
    else
      if isCraftTask and step.craftChainObsolete == true then
        progressStep = copyStep(step)
        progressStep.craftChainObsolete = nil
        progressStep.objectiveSatisfied = nil
        replacement = progressStep
        changed = true
        thresholdChanged = true
      end
    end

    if not craftChainObsolete and type(progressStep) == "table"
      and (progressStep.kind == "recipeVendorReminder"
        or progressStep.kind == "recipeLearn"
        or progressStep.kind == "recipeAcquisition"
        or progressStep.kind == "recipeBankRetrieve"
        or progressStep.kind == "recipeUse") then
      local itemID = tonumber(progressStep.recipeItemID or progressStep.objectiveItemID)
      local count = itemID and bagCount(itemID)
      if itemID and count and count >= 0 then
        local recipeCatalog = ToDo.RecipeCatalog
        local learned = progressStep.recipeLearned == true
          or type(recipeCatalog) == "table"
            and type(recipeCatalog.IsKnown) == "function"
            and recipeCatalog.IsKnown(progressStep.recipeID) == true
        local itemInBags = count > 0
        local itemName = tostring(progressStep.recipeItemName or "recipe item")
        local recipeName = tostring(progressStep.recipeName or progressStep.questTitle or "recipe")
        local objectiveText, progressText, objectiveSatisfied, point, points
        if progressStep.kind == "recipeAcquisition" then
          objectiveText = "Have " .. itemName .. " in your bags."
          progressText = itemInBags and "In your bags." or "Find the recipe item."
          objectiveSatisfied = learned or itemInBags
          local sourcePoints = progressStep.recipeSourceCandidates
            or progressStep.itemSourceDisplayCandidates
            or progressStep.routeCandidates or {}
          points = (itemInBags or learned) and {} or sourcePoints
          point = not itemInBags and not learned and sourcePoints[1] or nil
        elseif progressStep.kind == "recipeBankRetrieve" then
          objectiveText = "Take " .. itemName .. " out of your bank."
          progressText = learned and "Recipe learned."
            or itemInBags and "In your bags."
            or "Stored in your bank."
          objectiveSatisfied = learned or itemInBags
          local sourcePoints = progressStep.recipeSourceCandidates
            or progressStep.routeCandidates or {}
          points = (itemInBags or learned) and {} or sourcePoints
          point = not itemInBags and not learned and sourcePoints[1] or nil
        elseif progressStep.kind == "recipeUse" then
          objectiveText = "Use " .. itemName .. " to learn " .. recipeName .. "."
          progressText = learned and "Recipe learned."
            or itemInBags and "Use the item from your bags."
            or "Available after you get the recipe item."
          objectiveSatisfied = learned
          points, point = {}, nil
        elseif progressStep.kind == "recipeLearn" then
          objectiveText = learned and ("Learned " .. recipeName .. ".")
            or itemInBags and ("Use " .. itemName .. " from your bags to learn "
              .. recipeName .. ".")
            or progressStep.recipeResolution == "bank"
              and ("Take " .. itemName .. " from your bank and use it to learn "
                .. recipeName .. ".")
              or ("Get " .. itemName .. " to learn " .. recipeName .. ".")
          progressText = learned and "Recipe learned."
            or itemInBags and "Use the item from your bags."
            or progressStep.recipeResolution == "bank"
              and "Take the recipe item from your bank to continue."
              or "Get the recipe item to continue."
          objectiveSatisfied = learned
          local sourcePoints = progressStep.routeCandidates or {}
          points = (itemInBags or learned) and {} or sourcePoints
          point = not itemInBags and not learned and sourcePoints[1] or nil
        else
          objectiveText = learned and ("Learned " .. recipeName .. ".")
            or itemInBags and ("Use " .. itemName .. " from your bags to learn " .. recipeName .. ".")
            or ("Get " .. itemName .. " to learn " .. recipeName .. ".")
          progressText = learned and "Recipe learned."
            or itemInBags and "Use the item from your bags."
            or "Get the recipe item to continue."
          objectiveSatisfied = learned
          local vendorPoints = progressStep.vendorRouteCandidates
            or progressStep.routeCandidates or {}
          points = (itemInBags or learned) and {} or vendorPoints
          point = not itemInBags and not learned
            and (progressStep.vendorPoint or vendorPoints[1]) or nil
        end
        if progressStep.objectiveCurrent ~= count
          or progressStep.objectiveCurrentKnown ~= true
          or progressStep.inventoryCurrent ~= count
          or progressStep.recipeItemInBags ~= itemInBags
          or progressStep.recipeUseLocked
            ~= (progressStep.kind == "recipeUse" and not itemInBags and not learned)
          or progressStep.recipeLearned ~= learned
          or progressStep.objectiveSatisfied ~= objectiveSatisfied
          or progressStep.objectiveText ~= objectiveText
          or progressStep.progressText ~= progressText
          or progressStep.point ~= point
          or not sameItems(progressStep.routeCandidates, points)
          or not sameItems(progressStep.points, points) then
          if replacement == step then replacement = copyStep(progressStep) end
          replacement.objectiveCurrent = count
          replacement.objectiveCurrentKnown = true
          replacement.inventoryCurrent = count
          replacement.recipeItemInBags = itemInBags
          replacement.recipeUseLocked = progressStep.kind == "recipeUse"
            and not itemInBags and not learned or false
          replacement.recipeLearned = learned
          replacement.objectiveSatisfied = objectiveSatisfied
          replacement.objectiveText = objectiveText
          replacement.progressText = progressText
          replacement.point = point
          replacement.points = points
          replacement.routeCandidates = points
          changed = true
          if (progressStep.objectiveSatisfied == true) ~= objectiveSatisfied then
            thresholdChanged = true
          end
        end
      end
    elseif not craftChainObsolete and type(progressStep) == "table"
      and progressStep.kind == "availableQuest"
      and type(progressStep.precollectItemRequirements) == "table" then
      local requirements, requirementsChanged = {}, false
      for requirementIndex, requirement in ipairs(progressStep.precollectItemRequirements) do
        local itemID = type(requirement) == "table" and tonumber(requirement.itemID)
        local required = type(requirement) == "table" and tonumber(requirement.required)
        local count = itemID and bagCount(itemID)
        if itemID and required and required > 0 and count and count >= 0 then
          local previousCount = tonumber(requirement.current) or 0
          if count ~= previousCount then
            requirementsChanged = true
            if (previousCount >= required) ~= (count >= required) then
              thresholdChanged = true
            end
          end
          local updatedRequirement = {}
          for field, value in pairs(requirement) do updatedRequirement[field] = value end
          updatedRequirement.current = count
          requirements[requirementIndex] = updatedRequirement
        else
          requirements[requirementIndex] = requirement
        end
      end
      if requirementsChanged then
        replacement = copyStep(progressStep)
        replacement.precollectItemRequirements = requirements
        changed = true
      end
    elseif not craftChainObsolete and type(progressStep) == "table"
      and progressStep.inventoryTracked == true then
      local itemID = tonumber(progressStep.objectiveItemID)
      local required = tonumber(progressStep.objectiveRequired)
      local count = itemID and bagCount(itemID)
      if itemID and required and required > 0 and count and count >= 0 then
        local current = math.min(count, required)
        local inventoryRequired = tonumber(progressStep.inventoryRequired) or required
        local satisfied = count >= inventoryRequired
        local previous = tonumber(progressStep.objectiveCurrent) or 0
        if current ~= previous or progressStep.objectiveSatisfied ~= satisfied
          or progressStep.precollectSatisfied ~= satisfied
          or progressStep.inventoryRequired and progressStep.inventoryCurrent ~= count then
          if replacement == step then replacement = copyStep(progressStep) end
          replacement.objectiveCurrent = current
          if progressStep.inventoryRequired then replacement.inventoryCurrent = count end
          replacement.objectiveCurrentKnown = true
          replacement.objectiveSatisfied = satisfied
          if progressStep.preQuestCollectible == true then
            replacement.precollectSatisfied = satisfied
          end
          replacement.progressText = progressStep.inventoryRequired
            and string.format("%d/%d items reserved for quests", math.min(count, inventoryRequired),
              inventoryRequired)
            or string.format("%d/%d", current, required)
          changed = true
          if (progressStep.objectiveSatisfied == true) ~= satisfied
            or (progressStep.preQuestCollectible == true
              and (progressStep.precollectSatisfied == true) ~= satisfied) then
            thresholdChanged = true
          end
        end
      end
    end
    if type(replacement) == "table"
      and type(replacement.workBreakdown) == "table"
      and (changed or type(step.workBreakdownProgress) ~= "table") then
      local resolved, progressError =
        applyTaskWorkBreakdown(replacement, bagItems)
      if not resolved then error(progressError, 0) end
      if step.objectiveSatisfied ~= resolved.objectiveSatisfied then
        thresholdChanged = true
      end
      if not changed then changed = true end
      replacement = resolved
    end
    if changed then changedCount = changedCount + 1 end
    if replacement ~= step then
      if type(selectedIndices) == "table" then
        replaceFields(step, replacement)
      else
        updated[index] = replacement
      end
    elseif type(selectedIndices) ~= "table" then
      updated[index] = replacement
    end
  end
  return updated, changedCount, thresholdChanged
end

function Confirmation.ApplyRecipeLearned(steps, recipeID)
  if type(steps) ~= "table" then return steps, 0 end
  recipeID = tonumber(recipeID)
  if not recipeID then return steps, 0 end
  local changedCount = 0
  for _, step in ipairs(steps) do
    if type(step) == "table"
      and (step.kind == "recipeVendorReminder"
        or step.kind == "recipeLearn"
        or step.kind == "recipeAcquisition"
        or step.kind == "recipeBankRetrieve"
        or step.kind == "recipeUse")
      and tonumber(step.recipeID) == recipeID then
      local recipeName = tostring(step.recipeName or step.questTitle or "recipe")
      local replacement = {}
      for field, value in pairs(step) do replacement[field] = value end
      replacement.recipeLearned = true
      replacement.objectiveSatisfied = true
      if step.kind == "recipeAcquisition" then
        replacement.objectiveText = "Have "
          .. tostring(step.recipeItemName or "the recipe item") .. " in your bags."
      elseif step.kind == "recipeBankRetrieve" then
        replacement.objectiveText = "Take "
          .. tostring(step.recipeItemName or "the recipe item")
          .. " out of your bank."
      elseif step.kind == "recipeUse" then
        replacement.objectiveText = "Use "
          .. tostring(step.recipeItemName or "the recipe item")
          .. " to learn " .. recipeName .. "."
      elseif step.kind == "recipeLearn" then
        replacement.objectiveText = "Learned " .. recipeName .. "."
      else
        replacement.objectiveText = "Learned " .. recipeName .. "."
      end
      replacement.progressText = "Recipe learned."
      replacement.point = nil
      replacement.points = {}
      replacement.routeCandidates = {}
      replacement.recipeLearned = true
      replacement.recipeItemInBags = step.recipeItemInBags == true
        or step.kind == "recipeAcquisition"
      replacement.recipeUseLocked = false
      if type(replacement.workBreakdown) == "table" then
        local resolved, progressError =
          applyTaskWorkBreakdown(replacement, {}, true)
        if not resolved then error(progressError, 0) end
        replacement = resolved
      end
      local changed = step.recipeLearned ~= true
        or step.objectiveSatisfied ~= true
        or step.objectiveText ~= replacement.objectiveText
        or step.progressText ~= replacement.progressText
        or step.point ~= nil
        or type(step.routeCandidates) ~= "table"
        or #step.routeCandidates > 0
        or type(step.points) ~= "table" or #step.points > 0
      if changed then
        replaceFields(step, replacement)
        changedCount = changedCount + 1
      end
    end
  end
  return steps, changedCount
end

function Confirmation.ApplyQuestProgressToPlannerInputs(snapshot, diff, questLog, routeSteps)
  local context = type(snapshot) == "table" and snapshot.planningContext
  local state = type(context) == "table" and context.goalState
  if type(state) ~= "table" or type(diff) ~= "table"
    or type(diff.quests) ~= "table" or type(questLog) ~= "table" then
    return nil, "quest progress state is unavailable."
  end
  local changes, completed, changedQuests, removedObjectives = {}, {}, {}, {}
  for questID, change in pairs(diff.quests) do
    local id = tonumber(questID)
    local current = type(change) == "table" and change.current
    if not id or type(current) ~= "table" or not questLog[id] then
      return nil, "the quest log does not confirm the changed quest."
    end
    if current.failed == true then
      return nil, "quest #" .. tostring(questID) .. " failed."
    end
    if current.complete then completed[id] = true end
    changedQuests[id] = true
  end
  for _, change in ipairs(diff.objectives or {}) do
    local questID, objectiveID = tonumber(change.questID), tonumber(change.objectiveID)
    local current = change.current
    if not questID or not objectiveID then
      return nil, "a changed objective could not be reconciled."
    end
    local quest = questLog[questID]
    if type(quest) ~= "table" or quest.failed == true then
      return nil, "the quest log does not confirm the changed objective."
    end
    changedQuests[questID] = true
    if quest.complete then completed[questID] = true end
    if type(current) == "table" then
      changes[questID] = changes[questID] or {}
      changes[questID][objectiveID] = current
    elseif current == nil then
      removedObjectives[questID] = removedObjectives[questID] or {}
      removedObjectives[questID][objectiveID] = true
    else
      return nil, "the changed objective data is invalid."
    end
  end
  local removedKeys, reservedByKey = {}, {}
  for _, step in ipairs(type(routeSteps) == "table" and routeSteps or {}) do
    if type(step.routeKey) == "string" and step.inventoryRequired then
      reservedByKey[step.routeKey] = step
    end
  end
  local function updateList(items)
    local result = {}
    for _, task in ipairs(type(items) == "table" and items or {}) do
      local reserved = type(task.routeKey) == "string" and reservedByKey[task.routeKey]
      if reserved then
        task = copyFields(task)
        task.inventoryRequired = reserved.inventoryRequired
        task.inventoryReservations = reserved.inventoryReservations
        task.inventoryCurrent = reserved.inventoryCurrent
        task.objectiveSatisfied = reserved.objectiveSatisfied
        task.progressText = reserved.progressText
      end
      local questID = tonumber(task.questID)
      local objectiveID = tonumber(task.questObjectiveIndex)
      local change = changes[questID] and changes[questID][objectiveID]
      local current = type(change) == "table" and tonumber(change.numFulfilled)
      local required = type(change) == "table" and tonumber(change.numRequired)
      local awaitingReservedItems = task.inventoryRequired
        and (tonumber(task.inventoryCurrent) or 0) < task.inventoryRequired
      local objectiveRemoved = removedObjectives[questID]
        and removedObjectives[questID][objectiveID] == true
      if task.kind == "objective" and not awaitingReservedItems and (completed[questID]
        or objectiveRemoved
        or type(change) == "table" and (change.finished == true
          or current and required and required > 0 and current >= required)) then
        if type(task.routeKey) == "string" then removedKeys[task.routeKey] = true end
      elseif task.kind == "objective" and type(change) == "table" then
        if not current or not required or required <= 0 then
          return nil, "objective counts are unavailable for quest #" .. tostring(questID) .. "."
        end
        local replacements, _, applied = Confirmation.ApplyToRoute({ task }, 1, {
          status = "progress",
          expected = { type = "completeQuestObjective" },
          actual = { current = current, required = required, text = change.text },
        })
        local replacement = applied and replacements[1] or copyFields(task)
        replacement.objectiveCurrent = current
        replacement.objectiveCurrentKnown = true
        replacement.objectiveRequired = required
        result[#result + 1] = replacement
      elseif task.kind == "turnin" and completed[questID] then
        local replacement = copyFields(task)
        replacement.futureTurnIn = nil
        result[#result + 1] = replacement
      else
        result[#result + 1] = task
      end
    end
    return result
  end
  local updated = copyFields(snapshot)
  local updatedContext = copyFields(context)
  local lists = {
    { source = snapshot.tasks, target = updated, key = "tasks" },
    { source = snapshot.optionalTasks, target = updated, key = "optionalTasks" },
    { source = snapshot.conditionalTasks, target = updated, key = "conditionalTasks" },
    { source = context.conditionalTasks, target = updatedContext, key = "conditionalTasks" },
  }
  for _, entry in ipairs(lists) do
    local list, reason = updateList(entry.source)
    if not list then return nil, reason end
    entry.target[entry.key] = list
  end
  local rows = {}
  for _, row in ipairs(context.unmappedRows or {}) do
    local list, reason = updateList({ row.task })
    if not list then return nil, reason end
    if list[1] then
      local replacement = copyFields(row)
      replacement.task = list[1]
      rows[#rows + 1] = replacement
    end
  end
  updatedContext.unmappedRows = rows
  local function clearCompletedDependencies(task)
    if type(task.requiredStopKeys) ~= "table" then return task end
    local required = {}
    for _, key in ipairs(task.requiredStopKeys) do
      if not removedKeys[key] then required[#required + 1] = key end
    end
    if #required == #task.requiredStopKeys then return task end
    local replacement = copyFields(task)
    replacement.requiredStopKeys = #required > 0 and required or nil
    return replacement
  end
  for _, entry in ipairs(lists) do
    for index, task in ipairs(entry.target[entry.key]) do
      entry.target[entry.key][index] = clearCompletedDependencies(task)
    end
  end
  for _, row in ipairs(rows) do row.task = clearCompletedDependencies(row.task) end
  local nextState = copyFields(state)
  nextState.activeQuests = copyFields(state.activeQuests)
  nextState.questObjectives = copyFields(state.questObjectives)
  nextState.questReadyToTurnIn = copyFields(state.questReadyToTurnIn)
  for questID in pairs(changedQuests) do
    local quest = questLog[questID]
    nextState.activeQuests[questID] = { active = true, complete = quest.complete == true }
    nextState.questObjectives[questID] = quest.objectives
    nextState.questReadyToTurnIn[questID] = quest.complete == true or nil
  end
  updatedContext.goalState = nextState
  updated.planningContext = updatedContext
  return updated
end

local function ApplyAcceptedQuestToRoute(steps, index, result, replacements)
  local questID = type(result.expected) == "table"
    and tonumber(result.expected.questID)
  if not questID or steps[index].kind ~= "availableQuest"
    or tonumber(steps[index].questID) ~= questID then
    return steps, index, false, false
  end

  local replacementsByKey, usedReplacementKeys = {}, {}
  for _, replacement in ipairs(replacements or {}) do
    if type(replacement) == "table" and type(replacement.routeKey) == "string" then
      replacementsByKey[replacement.routeKey] = replacement
    end
  end

  local questComplete = type(result.actual) == "table"
    and result.actual.questComplete == true
  local reservedKeys = {}
  for _, step in ipairs(steps) do
    if step.kind == "objective" and tonumber(step.plannedForAvailableQuestID) == questID
      and step.inventoryRequired and step.objectiveSatisfied ~= true
      and type(step.routeKey) == "string" then
      reservedKeys[step.routeKey] = true
    end
  end
  local hasPlannedStages, allStagesMatched, allReplacementsMatched = false, true, true
  local nextSteps = {}
  for key, value in pairs(steps) do
    if type(key) ~= "number" then nextSteps[key] = value end
  end
  for stepIndex, step in ipairs(steps) do
    local plannedQuestID = tonumber(step.plannedForAvailableQuestID)
    if step.futureQuestStage == true and plannedQuestID == questID then
      hasPlannedStages = true
      local replacement = type(step.routeKey) == "string"
        and replacementsByKey[step.routeKey]
      if replacement then usedReplacementKeys[step.routeKey] = true
      elseif not (step.inventoryRequired and step.objectiveSatisfied ~= true) then
        allStagesMatched = false
      end
      if not (questComplete and (replacement or step).kind == "objective"
        and not (step.inventoryRequired and step.objectiveSatisfied ~= true)) then
        local activated = {}
        for key, value in pairs(replacement or step) do activated[key] = value end
        if step.inventoryRequired then
          activated.inventoryRequired = step.inventoryRequired
          activated.inventoryReservations = step.inventoryReservations
          activated.inventoryCurrent = step.inventoryCurrent
          activated.objectiveSatisfied = step.objectiveSatisfied
          activated.progressText = step.progressText
        end
        activated.futureUntilAccepted = nil
        activated.futureQuestStage = nil
        activated.plannedForAvailableQuestID = nil
        if type(activated.requiredStopKeys) == "table" then
          local required = {}
          for _, key in ipairs(activated.requiredStopKeys) do
            if key ~= steps[index].routeKey then required[#required + 1] = key end
          end
          activated.requiredStopKeys = #required > 0 and required or nil
        end
        if questComplete and activated.kind == "turnin" then
          activated.futureTurnIn = nil
          local required = {}
          for _, key in ipairs(activated.requiredStopKeys or {}) do
            if reservedKeys[key] then required[#required + 1] = key end
          end
          activated.requiredStopKeys = #required > 0 and required or nil
        end
        nextSteps[#nextSteps + 1] = activated
      end
    elseif stepIndex ~= index then
      nextSteps[#nextSteps + 1] = step
    end
  end

  for _, replacement in ipairs(replacements or {}) do
    local key = type(replacement) == "table" and replacement.routeKey
    if not (type(key) == "string" and usedReplacementKeys[key]) then
      allReplacementsMatched = false
    end
  end

  local reconciled = hasPlannedStages and allStagesMatched and allReplacementsMatched
  return nextSteps, math.min(index, #nextSteps), true, reconciled
end

function Confirmation.ApplyToRoute(steps, index, result, replacements)
  if type(steps) ~= "table" or type(index) ~= "number"
    or index < 1 or index ~= math.floor(index) or type(result) ~= "table" then
    return nil, nil, false
  end
  if not steps[index] or result.status == "mismatch" then
    return steps, index, false
  end
  if result.status == "confirmed" and type(result.expected) == "table"
    and result.expected.type == "acceptQuest" then
    return ApplyAcceptedQuestToRoute(steps, index, result, replacements)
  end
  if result.status == "confirmed" and type(result.expected) == "table"
    and result.expected.type == "turnInQuest" then
    local questID = tonumber(result.expected.questID)
    if not questID then return steps, index, false end
    local questTaskKinds = {
      availableQuest = true,
      objective = true,
      turnin = true,
    }
    local nextSteps, removed = {}, false
    for key, value in pairs(steps) do
      if type(key) ~= "number" then nextSteps[key] = value end
    end
    for _, step in ipairs(steps) do
      local taskQuestID = tonumber(step.questID)
      local plannedQuestID = tonumber(step.plannedForAvailableQuestID)
      if questTaskKinds[step.kind]
        and (taskQuestID == questID or plannedQuestID == questID) then
        removed = true
      else
        local replacement = step
        if type(step.inventoryReservations) == "table"
          and step.inventoryReservations[questID] then
          replacement = copyFields(step)
          replacement.inventoryReservations = copyFields(step.inventoryReservations)
          replacement.inventoryReservations[questID] = nil
          local total = tonumber(step.objectiveRequired) or 0
          for _, count in pairs(replacement.inventoryReservations) do
            total = total + (tonumber(count) or 0)
          end
          replacement.inventoryRequired = total
          replacement.objectiveSatisfied = (tonumber(step.inventoryCurrent) or 0) >= total
          if step.preQuestCollectible then
            replacement.precollectSatisfied = replacement.objectiveSatisfied
          end
        end
        if type(step.requiredStopKeys) == "table" then
          local required = {}
          local fulfilledKey = "quest-turnin:" .. tostring(questID)
          for _, key in ipairs(step.requiredStopKeys) do
            if key ~= fulfilledKey then required[#required + 1] = key end
          end
          if #required ~= #step.requiredStopKeys then
            if replacement == step then replacement = copyFields(step) end
            replacement.requiredStopKeys = #required > 0 and required or nil
          end
        end
        nextSteps[#nextSteps + 1] = replacement
      end
    end
    if not removed then return steps, index, false end
    local nextIndex = #nextSteps > 0 and math.min(index, #nextSteps) or nil
    return nextSteps, nextIndex, true, false
  end

  local replaceTurnIns = {}
  local unplannedReplacement = false
  local completedQuestID
  if result.status == "confirmed" and type(result.expected) == "table"
    and result.expected.type == "completeQuestObjective" then
    completedQuestID = tonumber(result.expected.questID)
    for _, replacement in ipairs(replacements or {}) do
      local questID = replacement.kind == "turnin" and tonumber(replacement.questID)
      if questID then
        local found = false
        for stepIndex, step in ipairs(steps) do
          if stepIndex ~= index and step.kind == "turnin"
            and tonumber(step.questID) == questID then
            replaceTurnIns[questID] = replacement
            found = true
            break
          end
        end
        if not found then unplannedReplacement = true end
      end
    end
  end

  local nextSteps = {}
  for key, value in pairs(steps) do
    if type(key) ~= "number" then nextSteps[key] = value end
  end
  for stepIndex, step in ipairs(steps) do
    if stepIndex ~= index then
      local questID = step.kind == "turnin" and tonumber(step.questID)
      local replacement = questID and replaceTurnIns[questID]
      if replacement then
        nextSteps[#nextSteps + 1] = replacement
      elseif questID and questID == completedQuestID
        and result.actual and result.actual.questComplete == true then
        local activated = {}
        for key, value in pairs(step) do activated[key] = value end
        activated.futureTurnIn = nil
        activated.futureUntilAccepted = nil
        activated.futureQuestStage = nil
        activated.plannedForAvailableQuestID = nil
        local requiredStopKeys = {}
        for _, requiredKey in ipairs(step.requiredStopKeys or {}) do
          if requiredKey ~= steps[index].routeKey then
            requiredStopKeys[#requiredStopKeys + 1] = requiredKey
          end
        end
        activated.requiredStopKeys =
          #requiredStopKeys > 0 and requiredStopKeys or nil
        nextSteps[#nextSteps + 1] = activated
      else
        nextSteps[#nextSteps + 1] = step
      end
    elseif result.status == "progress" then
      local updated = {}
      for key, value in pairs(step) do updated[key] = value end
      if result.expected.type == "completeQuestObjective" then
        updated.objectiveCurrent = result.actual.current or updated.objectiveCurrent
        updated.objectiveRequired = result.actual.required or updated.objectiveRequired
        if type(result.actual.text) == "string" then
          updated.objectiveText = result.actual.text
        end
        if updated.objectiveRequired and updated.objectiveCurrent then
          local objectiveText = updated.objectiveText
          local replacements = 0
          if type(objectiveText) == "string" then
            objectiveText, replacements = objectiveText:gsub(
              "(%d+)(%s*/%s*)(%d+)", function(_, separator)
                return tostring(updated.objectiveCurrent) .. separator
                  .. tostring(updated.objectiveRequired)
              end, 1)
          end
          if updated.inventoryRequired then
            updated.objectiveText = objectiveText
            updated.progressText = string.format("%d/%d items reserved for quests",
              math.min(tonumber(updated.inventoryCurrent) or 0, updated.inventoryRequired),
              updated.inventoryRequired)
          elseif replacements > 0 then
            updated.objectiveText = objectiveText
            updated.progressText = nil
          else
            updated.progressText = string.format("%s/%s",
              tostring(updated.objectiveCurrent), tostring(updated.objectiveRequired))
          end
        end
        if tonumber(updated.objectiveCurrent) == tonumber(step.objectiveCurrent)
          and tonumber(updated.objectiveRequired) == tonumber(step.objectiveRequired)
          and updated.objectiveText == step.objectiveText
          and updated.progressText == step.progressText then
          return steps, index, false
        end
      end
      nextSteps[#nextSteps + 1] = updated
      index = #nextSteps
    else
      for _, replacement in ipairs(replacements or {}) do
        local questID = replacement.kind == "turnin" and tonumber(replacement.questID)
        if not (questID and replaceTurnIns[questID]) then
          unplannedReplacement = true
        end
      end
    end
  end
  local nextIndex = #nextSteps > 0 and math.min(index, #nextSteps) or nil
  return nextSteps, nextIndex, true, unplannedReplacement
end

function Confirmation.ApplyClassSkillProgress(steps, knownSpells, selectedIndices, mutateInPlace)
  if type(steps) ~= "table" then return steps, 0, 0 end
  knownSpells = type(knownSpells) == "table" and knownSpells or {}

  local updated = mutateInPlace == true and steps or copyFields(steps)
  local changedCount, newlySatisfied = 0, 0
  local indices = selectedIndices
  if type(indices) ~= "table" then
    indices = {}
    for index in ipairs(steps) do indices[#indices + 1] = index end
  end
  for _, index in ipairs(indices) do
    local step = steps[index]
    local replacement = step
    if type(step) == "table" and step.kind == "classSkill" then
      local spellID = tonumber(step.spellID)
      local learnedSpell = spellID and knownSpells[spellID]
      if spellID and learnedSpell == nil then
        learnedSpell = knownSpells[tostring(spellID)]
      end

      if learnedSpell == true and step.objectiveSatisfied ~= true then
        replacement = {}
        for field, value in pairs(step) do replacement[field] = value end
        replacement.objectiveSatisfied = true
        newlySatisfied = newlySatisfied + 1
      end
      if replacement ~= step then changedCount = changedCount + 1 end
    end
    if replacement ~= step then
      if mutateInPlace == true then
        replaceFields(step, replacement)
      else
        updated[index] = replacement
      end
    end
  end
  return updated, changedCount, newlySatisfied
end

-- Removes matching steps plus steps that require a removed step's route key,
-- keeping the remaining order. A dungeon entrance that only removed steps
-- needed goes too. Gaps are the new indices of the first step after each
-- removed run, so callers can remap only the legs around a removal.
function Confirmation.RemoveRouteTasks(steps, shouldRemove)
  if type(steps) ~= "table" or type(shouldRemove) ~= "function" then
    return steps, {}, {}
  end
  local removed, removedKeys = {}, {}
  local changed = true
  while changed do
    changed = false
    for index, step in ipairs(steps) do
      if not removed[index] then
        local drop = shouldRemove(step) == true
        for _, key in ipairs(not drop and type(step.requiredStopKeys) == "table"
            and step.requiredStopKeys or {}) do
          if removedKeys[key] then drop = true break end
        end
        if drop then
          removed[index] = true
          if type(step.routeKey) == "string" then removedKeys[step.routeKey] = true end
          changed = true
        end
      end
    end
  end
  local neededByRemoved, neededByKept = {}, {}
  for index, step in ipairs(steps) do
    local needed = removed[index] and neededByRemoved or neededByKept
    for _, key in ipairs(type(step.requiredStopKeys) == "table"
        and step.requiredStopKeys or {}) do
      needed[key] = true
    end
  end
  for index, step in ipairs(steps) do
    if not removed[index] and step.kind == "dungeonEntry"
      and neededByRemoved[step.routeKey] and not neededByKept[step.routeKey] then
      removed[index] = true
    end
  end

  local nextSteps, removedSteps, gaps = {}, {}, {}
  for key, value in pairs(steps) do
    if type(key) ~= "number" then nextSteps[key] = value end
  end
  local inGap = false
  for index, step in ipairs(steps) do
    if removed[index] then
      removedSteps[#removedSteps + 1] = { index = index, step = step }
      inGap = true
    else
      nextSteps[#nextSteps + 1] = step
      if inGap then gaps[#gaps + 1] = #nextSteps end
      inGap = false
    end
  end
  if #removedSteps == 0 then return steps, {}, {} end
  return nextSteps, removedSteps, gaps
end

-- Moves the steps of the given quests, plus the steps they require, to the
-- front of the route. Relative order is kept on both sides, so a valid order
-- stays valid. Returns the steps and whether the order changed.
function Confirmation.PinQuestSteps(steps, questIDs)
  if type(steps) ~= "table" or type(questIDs) ~= "table" or next(questIDs) == nil then
    return steps, false
  end
  local indexByKey = {}
  for index, step in ipairs(steps) do
    if type(step.routeKey) == "string" and not indexByKey[step.routeKey] then
      indexByKey[step.routeKey] = index
    end
  end
  local pinned = {}
  local function pin(index)
    if pinned[index] then return end
    pinned[index] = true
    local required = steps[index].requiredStopKeys
    for _, key in ipairs(type(required) == "table" and required or {}) do
      if indexByKey[key] then pin(indexByKey[key]) end
    end
  end
  for index, step in ipairs(steps) do
    if questIDs[tonumber(step.questID)] then pin(index) end
  end
  local hasDungeonTransitions = false
  for _, step in ipairs(steps) do
    if step.kind == "dungeonExit" then hasDungeonTransitions = true; break end
  end
  if hasDungeonTransitions then
    local reordered, changed, segment = {}, false, {}
    local function flush()
      local first, rest = {}, {}
      for _, index in ipairs(segment) do
        if pinned[index] then
          first[#first + 1] = steps[index]
          if #rest > 0 then changed = true end
        else
          rest[#rest + 1] = steps[index]
        end
      end
      for _, step in ipairs(first) do reordered[#reordered + 1] = step end
      for _, step in ipairs(rest) do reordered[#reordered + 1] = step end
      segment = {}
    end
    for index, step in ipairs(steps) do
      if step.kind == "dungeonEntry" or step.kind == "dungeonExit" then
        flush()
        reordered[#reordered + 1] = step
      else
        segment[#segment + 1] = index
      end
    end
    flush()
    if not changed then return steps, false end
    for key, value in pairs(steps) do
      if type(key) ~= "number" then reordered[key] = value end
    end
    return reordered, true
  end
  local front, back, changed = {}, {}, false
  for index, step in ipairs(steps) do
    if pinned[index] then
      front[#front + 1] = step
      changed = changed or #back > 0
    else
      back[#back + 1] = step
    end
  end
  if not changed then return steps, false end
  for key, value in pairs(steps) do
    if type(key) ~= "number" then front[key] = value end
  end
  for _, step in ipairs(back) do front[#front + 1] = step end
  return front, true
end

objectiveTextChangesOnlyWithProgress = function(previous, current,
    previousCount, currentCount, required)
  if previous == current then return true end
  if type(previous) ~= "string" or type(current) ~= "string" then return false end

  local function normalize(text, expectedCount)
    local matched = false
    local normalized, replacements = text:gsub(
      "(%d+)(%s*/%s*)(%d+)", function(count, separator, total)
        if not matched and tonumber(count) == expectedCount
          and tonumber(total) == required then
          matched = true
          return "{current}" .. separator .. "{required}"
        end
        return count .. separator .. total
      end, 1)
    return normalized, replacements > 0 and matched
  end

  local previousText, previousMatched = normalize(previous, previousCount)
  local currentText, currentMatched = normalize(current, currentCount)
  if previousMatched and currentMatched then
    return previousText == currentText
  end

  local function normalizeCount(text, expectedCount)
    local token = string.format("%d", expectedCount)
    local matches = 0
    local normalized = text:gsub("(%f[%d])" .. token .. "(%f[%D])",
      function(before, after)
        matches = matches + 1
        return before .. "{current}" .. after
      end)
    return normalized, matches > 0
  end

  previousText, previousMatched = normalizeCount(previous, previousCount)
  currentText, currentMatched = normalizeCount(current, currentCount)
  return previousMatched and currentMatched and previousText == currentText
end

function Confirmation.ApplyPartialObjectiveProgress(steps, diff)
  if type(steps) ~= "table" or type(diff) ~= "table"
    or type(diff.addedQuestIDs) ~= "table"
    or type(diff.removedQuestIDs) ~= "table"
    or type(diff.quests) ~= "table"
    or type(diff.objectives) ~= "table"
    or next(diff.addedQuestIDs) ~= nil
    or next(diff.removedQuestIDs) ~= nil
    or #diff.objectives == 0 then
    return steps, 0, false
  end

  for _, questChange in pairs(diff.quests) do
    local previous, current = questChange.previous, questChange.current
    if type(previous) ~= "table" or type(current) ~= "table"
      or previous.complete ~= current.complete then
      return steps, 0, false
    end
  end

  local changes = {}
  local changedObjectives = {}
  for _, change in ipairs(diff.objectives) do
    if type(change) ~= "table" then return steps, 0, false end
    local questID, objectiveID = tonumber(change.questID), tonumber(change.objectiveID)
    local previous, current = change.previous, change.current
    if not questID or not objectiveID or objectiveID < 1
      or objectiveID ~= math.floor(objectiveID)
      or type(previous) ~= "table" or type(current) ~= "table"
      or previous.type ~= current.type
      or previous.finished == true or current.finished == true
      or tonumber(previous.numRequired) ~= tonumber(current.numRequired) then
      return steps, 0, false
    end

    local required = tonumber(current.numRequired)
    local previousCount = tonumber(previous.numFulfilled)
    local currentCount = tonumber(current.numFulfilled)
    if not required or required <= 0 or not previousCount or not currentCount
      or previousCount == currentCount
      or previousCount >= required or currentCount >= required
      or not objectiveTextChangesOnlyWithProgress(
        previous.text, current.text, previousCount, currentCount, required) then
      return steps, 0, false
    end

    local questChanges = changedObjectives[questID]
    if not questChanges then
      questChanges = {}
      changedObjectives[questID] = questChanges
    end
    if questChanges[objectiveID] then return steps, 0, false end
    questChanges[objectiveID] = true

    local indices = {}
    for index, step in ipairs(steps) do
      if step.kind == "objective"
        and tonumber(step.questID) == questID
        and tonumber(step.questObjectiveIndex) == objectiveID then
        indices[#indices + 1] = index
      end
    end
    if #indices == 0 then return steps, 0, false end
    changes[#changes + 1] = {
      indices = indices,
      current = currentCount,
      required = required,
      text = current.text,
    }
  end

  local updatedSteps = steps
  local updatedTaskCount = 0
  for _, change in ipairs(changes) do
    local result = {
      status = "progress",
      expected = { type = "completeQuestObjective" },
      actual = {
        current = change.current,
        required = change.required,
        text = change.text,
      },
    }
    for _, index in ipairs(change.indices) do
      local nextSteps, _, applied =
        Confirmation.ApplyToRoute(updatedSteps, index, result)
      if not applied then return steps, 0, false end
      updatedSteps = nextSteps
      updatedTaskCount = updatedTaskCount + 1
    end
  end
  return updatedSteps, updatedTaskCount, updatedTaskCount > 0
end

function Confirmation.ApplyQuestProgressToTaskList(steps, diff, selectedIndices)
  if type(steps) ~= "table" or type(diff) ~= "table"
    or type(diff.objectives) ~= "table" or type(diff.quests) ~= "table"
    or diff.removedQuestIDs ~= nil and type(diff.removedQuestIDs) ~= "table" then
    return steps, 0
  end

  local removedQuests = {}
  for rawQuestID in pairs(type(diff.removedQuestIDs) == "table"
      and diff.removedQuestIDs or {}) do
    local questID = tonumber(rawQuestID)
    if questID then removedQuests[questID] = true end
  end
  local completedQuests, objectiveChanges = {}, {}
  for rawQuestID, change in pairs(diff.quests) do
    local questID = tonumber(rawQuestID)
    local current = type(change) == "table" and change.current
    if questID and type(current) == "table" and current.complete == true then
      completedQuests[questID] = true
    end
  end
  for _, change in ipairs(diff.objectives) do
    local questID = type(change) == "table" and tonumber(change.questID)
    local objectiveID = type(change) == "table" and tonumber(change.objectiveID)
    local current = type(change) == "table" and type(change.current) == "table"
      and change.current
    if questID and objectiveID and objectiveID > 0
      and objectiveID == math.floor(objectiveID) and type(current) == "table" then
      objectiveChanges[questID] = objectiveChanges[questID] or {}
      objectiveChanges[questID][objectiveID] = current
    end
  end

  local updated = type(selectedIndices) == "table" and steps or copyFields(steps)
  local changedCount = 0
  local indices = selectedIndices
  if type(indices) ~= "table" then
    indices = {}
    for index in ipairs(steps) do indices[#indices + 1] = index end
  end
  for _, index in ipairs(indices) do
    local step = steps[index]
    if type(step) == "table" then
    local replacement = step
    if type(step) == "table" and step.kind == "objective" then
      local questID, objectiveID = tonumber(step.questID),
        tonumber(step.questObjectiveIndex)
      local current = questID and objectiveID
        and objectiveChanges[questID] and objectiveChanges[questID][objectiveID]
      local questComplete = questID and completedQuests[questID] == true
      if questID and not removedQuests[questID] and (current or questComplete) then
        local currentCount = type(current) == "table" and tonumber(current.numFulfilled)
        local required = type(current) == "table" and tonumber(current.numRequired)
        local inventoryRequired = tonumber(step.inventoryRequired)
        local awaitingReservedItems = inventoryRequired
          and (tonumber(step.inventoryCurrent) or 0) < inventoryRequired
        local completed = questComplete or type(current) == "table"
          and (current.finished == true
            or currentCount and required and required > 0 and currentCount >= required)
        local nextStep = copyFields(step)
        if currentCount and required and required > 0 then
          local progressed, _, applied = Confirmation.ApplyToRoute({ step }, 1, {
            status = "progress",
            expected = { type = "completeQuestObjective" },
            actual = {
              current = currentCount,
              required = required,
              text = current.text,
            },
          })
          if applied then nextStep = progressed[1] end
          nextStep.objectiveCurrent = currentCount
          nextStep.objectiveRequired = required
          nextStep.objectiveCurrentKnown = true
        elseif questComplete and tonumber(nextStep.objectiveRequired) then
          nextStep.objectiveCurrent = tonumber(nextStep.objectiveRequired)
          nextStep.objectiveCurrentKnown = true
        end
        if type(current) == "table" and type(current.text) == "string" then
          nextStep.objectiveText = current.text
        end
        if completed then
          nextStep.objectiveSatisfied = not awaitingReservedItems
        end
        if nextStep.objectiveCurrent ~= step.objectiveCurrent
          or nextStep.objectiveRequired ~= step.objectiveRequired
          or nextStep.objectiveText ~= step.objectiveText
          or nextStep.objectiveSatisfied ~= step.objectiveSatisfied
          or nextStep.progressText ~= step.progressText then
          replacement = nextStep
          changedCount = changedCount + 1
        end
      end
    elseif type(step) == "table" and step.kind == "turnin"
      and completedQuests[tonumber(step.questID)] == true
      and (step.futureTurnIn ~= nil or step.futureUntilAccepted ~= nil
        or step.futureQuestStage ~= nil
        or step.plannedForAvailableQuestID ~= nil) then
      replacement = copyFields(step)
      replacement.futureTurnIn = nil
      replacement.futureUntilAccepted = nil
      replacement.futureQuestStage = nil
      replacement.plannedForAvailableQuestID = nil
      changedCount = changedCount + 1
    end
    if replacement ~= step then
      if type(selectedIndices) == "table" then
        replaceFields(step, replacement)
      else
        updated[index] = replacement
      end
    elseif type(selectedIndices) ~= "table" then
      updated[index] = replacement
    end
    end
  end
  return updated, changedCount
end

local function findObjectiveChange(diff, questID, objectiveID)
  for _, change in ipairs(type(diff) == "table" and diff.objectives or {}) do
    if tonumber(change.questID) == questID
      and tonumber(change.objectiveID) == objectiveID then
      return change
    end
  end
end

function Confirmation.ObserveQuest(step, eventName, eventQuestID, diff, snapshot)
  local expected = Confirmation.ExpectedAction(step)
  if not expected or expected.type == "learnFlightPath"
    or expected.type == "inspectFlightPath" then
    return nil
  end

  local questID = expected.questID
  local changed = type(diff) == "table" and diff.changedQuestIDs
    and diff.changedQuestIDs[questID] == true
  local actualQuest = type(snapshot) == "table" and snapshot[questID]
  if expected.type == "completeQuestObjective" then
    if step.inventoryRequired and step.objectiveSatisfied ~= true then return nil end
    if eventName ~= "QUEST_LOG_UPDATE" and eventName ~= "QUEST_WATCH_UPDATE" then
      return nil
    end
    local objectiveChange = findObjectiveChange(diff, questID, expected.objectiveID)
    if not objectiveChange and not changed then return nil end
    if not objectiveChange or type(actualQuest) ~= "table"
      or type(objectiveChange.current) ~= "table" then
      return {
        status = "mismatch",
        expected = expected,
        actual = {
          questID = questID,
          changed = true,
          active = actualQuest ~= nil,
        },
      }
    end
    local actualObjective = objectiveChange.current
    local current = type(actualObjective) == "table"
      and tonumber(actualObjective.numFulfilled) or step.objectiveCurrent
    local required = type(actualObjective) == "table"
      and tonumber(actualObjective.numRequired) or expected.required
    local complete = type(actualObjective) == "table"
      and actualObjective.finished == true
    if required and current and current >= required then complete = true end
    return {
      status = complete and "confirmed" or "progress",
      expected = expected,
      actual = {
        questID = questID,
        objectiveID = expected.objectiveID,
        previous = type(objectiveChange.previous) == "table"
          and tonumber(objectiveChange.previous.numFulfilled) or nil,
        current = current,
        required = required,
        complete = complete,
      },
    }
  end

  if expected.type == "turnInQuest" then
    if eventName ~= "QUEST_TURNED_IN" or tonumber(eventQuestID) ~= questID then return nil end
    if type(diff) ~= "table" or type(diff.removedQuestIDs) ~= "table"
      or diff.removedQuestIDs[questID] ~= true or actualQuest ~= nil then
      return nil
    end
    return {
      status = "confirmed",
      expected = expected,
      actual = {
        questID = questID,
        questLogStillActive = actualQuest ~= nil,
      },
    }
  end

  if expected.type == "acceptQuest" then
    if eventName ~= "QUEST_ACCEPTED" and eventName ~= "QUEST_LOG_UPDATE" then
      return nil
    end
    if eventName == "QUEST_ACCEPTED" and tonumber(eventQuestID) ~= questID then
      return nil
    end
    local added = type(diff) == "table" and diff.addedQuestIDs
      and diff.addedQuestIDs[questID] == true
    if added and actualQuest ~= nil then
      return {
        status = "confirmed",
        expected = expected,
        actual = {
          questID = questID,
          active = true,
          -- Precollected items can complete a quest the moment it is accepted.
          questComplete = type(actualQuest) == "table"
            and actualQuest.complete == true or nil,
        },
      }
    end
    if changed then
      return {
        status = "mismatch",
        expected = expected,
        actual = { questID = questID, active = false },
      }
    end
  end
end

function Confirmation.ObserveFlightPath(step, eventName, status)
  local expected = Confirmation.ExpectedAction(step)
  if not expected or (expected.type ~= "learnFlightPath"
    and expected.type ~= "inspectFlightPath") or not flightEvents[eventName] then
    return nil
  end
  if expected.type == "learnFlightPath" and status == "notDiscovered" then
    return {
      status = "progress",
      expected = expected,
      actual = { flightPathID = expected.flightPathID, status = status },
    }
  end
  if status == "discovered" or (expected.type == "inspectFlightPath"
    and status == "notDiscovered") then
    return {
      status = "confirmed",
      expected = expected,
      actual = { flightPathID = expected.flightPathID, status = status },
    }
  end
  return {
    status = "mismatch",
    expected = expected,
    actual = { flightPathID = expected.flightPathID, status = status or "unknown" },
  }
end

return Confirmation
