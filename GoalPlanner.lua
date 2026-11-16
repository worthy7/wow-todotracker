local _, ToDo = ...
ToDo = ToDo or {}

local GoalPlanner = {}
ToDo.GoalPlanner = GoalPlanner

local function number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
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

local function captureGoalProgress(plan)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  local state, warnings = {}, {}
  if not #plan.goals then return state end

  local ports = ToDo.Ports
  local wow = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow")
  local questGoals, needsBooks, needsLevel = {}, false, false
  for _, goal in ipairs(plan.goals) do
    if goal.type == ToDo.GoalModel.TYPE_QUEST then
      questGoals[tonumber(goal.target)] = true
    elseif goal.type == ToDo.GoalModel.TYPE_BOOKS then
      needsBooks = true
    elseif goal.type == ToDo.GoalModel.TYPE_LEVEL then
      needsLevel = true
    end
  end
  if needsLevel then
    if type(wow) == "table" and type(wow.UnitLevel) == "function" then
      local ok, level = pcall(wow.UnitLevel, "player")
      if ok and number(tonumber(level)) then
        state.level = tonumber(level)
      else
        warnings[#warnings + 1] = "Could not read the current player level."
      end
    else
      warnings[#warnings + 1] = "The player level API is unavailable."
    end
  end
  if next(questGoals) then
    local completedQuests
    local questLog = type(wow) == "table" and wow.C_QuestLog
    local getCompleted = type(questLog) == "table"
      and questLog.GetAllCompletedQuestIDs
    if type(getCompleted) == "function" then
      local ok, completed = pcall(getCompleted)
      if ok and type(completed) == "table" then
        completedQuests = {}
        for _, questID in ipairs(completed) do
          questID = tonumber(questID)
          if number(questID) and questID > 0 then completedQuests[questID] = true end
        end
        for questID in pairs(questGoals) do
          if completedQuests[questID] ~= true then completedQuests[questID] = false end
        end
      end
    end
    if not completedQuests then
      completedQuests = {}
      local checker = type(questLog) == "table" and questLog.IsQuestFlaggedCompleted
        or type(wow) == "table" and wow.IsQuestFlaggedCompleted
      local allKnown = type(checker) == "function"
      if allKnown then
        for questID in pairs(questGoals) do
          local ok, complete = pcall(checker, questID)
          if not ok or type(complete) ~= "boolean" then
            allKnown = false
            break
          end
          completedQuests[questID] = complete
        end
      end
      if not allKnown then
        completedQuests = nil
        warnings[#warnings + 1] = "Completed quest state is unavailable."
      end
    end
    state.completedQuests = completedQuests
  else
    state.completedQuests = {}
  end

  if needsBooks then
    local bookSources = ToDo.BookSources
    local rows, warning
    if type(bookSources) == "table" and type(bookSources.GetBookStates) == "function" then
      local ok, result, resultWarning = pcall(bookSources.GetBookStates)
      if ok then
        rows, warning = result, resultWarning
      else
        warning = "Could not read OneForAll book states: " .. tostring(result)
      end
    end
    if type(rows) == "table" then
      local count, known = 0, true
      state.completedBooks = {}
      for _, row in ipairs(rows) do
        if type(row) ~= "table" or type(row.state) ~= "string" then
          known = false
        elseif row.state == "done" or row.state == "manual" or row.state == "questflag" then
          count = count + 1
          local itemID = tonumber(row.itemID)
          if number(itemID) and itemID > 0 then state.completedBooks[itemID] = true end
        end
      end
      if known then
        state.booksHandedIn = count
      else
        warnings[#warnings + 1] = "One or more book hand-in states are unavailable."
      end
    else
      warnings[#warnings + 1] = warning or "OneForAll book hand-in state is unavailable."
    end
  end
  state.captureWarning = #warnings > 0 and table.concat(warnings, " ") or nil
  return state
end

local function copyNumericMap(source, warningLabel, warnings)
  local result = {}
  if type(source) ~= "table" then return result end
  for key, value in pairs(source) do
    local id = tonumber(key)
    if number(id) and id > 0 and id == math.floor(id) then
      result[id] = value
    else
      warnings[#warnings + 1] = "Ignored an invalid " .. warningLabel .. " ID."
    end
  end
  return result
end

local function appendWarning(warnings, warning)
  if type(warning) == "string" and warning ~= "" then
    warnings[#warnings + 1] = warning
  end
end

function GoalPlanner.HydrateState(snapshot, progress, xpState, extraWarnings)
  progress = type(progress) == "table" and progress or {}
  snapshot = type(snapshot) == "table" and snapshot or nil
  local warnings = {}
  appendWarning(warnings, progress.captureWarning)
  for _, warning in ipairs(type(extraWarnings) == "table" and extraWarnings or {}) do
    appendWarning(warnings, warning)
  end

  local snapshotQuests = snapshot and snapshot.quests
  local completedQuests = copyNumericMap(snapshot and snapshot.completedQuests,
    "completed quest", warnings)
  local progressCompleted = copyNumericMap(progress.completedQuests,
    "completed quest", warnings)
  for questID, complete in pairs(progressCompleted) do
    if completedQuests[questID] == nil then completedQuests[questID] = complete end
  end
  local level = tonumber(snapshot and snapshot.level or progress.level)
  local levelKnown = number(level) and level >= 1 and level == math.floor(level)
  if not levelKnown then
    level = 1
    appendWarning(warnings, "Current level is unavailable in the planner state.")
  end

  local activeQuests = {}
  for questID, quest in pairs(copyNumericMap(snapshotQuests, "active quest", warnings)) do
    if type(quest) ~= "table" or quest.active ~= false then
      activeQuests[questID] = quest
    end
  end
  local mapPosition = snapshot and snapshot.mapPosition
  local positionKnown = type(mapPosition) == "table"
    and number(tonumber(mapPosition.mapID))
    and number(tonumber(mapPosition.x)) and number(tonumber(mapPosition.y))
  local position = positionKnown and {
    mapID = tonumber(mapPosition.mapID),
    x = tonumber(mapPosition.x),
    y = tonumber(mapPosition.y),
    zone = mapPosition.zone,
  } or { mapID = 0, x = 0, y = 0, zone = "Unknown" }
  if not positionKnown and snapshot then
    appendWarning(warnings, "Map-local character position is unavailable in the planner state.")
  end

  local seed = {
    level = level,
    faction = snapshot and snapshot.faction or "Unknown",
    class = snapshot and snapshot.class,
    race = snapshot and snapshot.race,
    inCombat = snapshot and snapshot.inCombat,
    position = position,
    activeQuests = activeQuests,
    completedQuests = completedQuests,
    questObjectives = copyNumericMap(snapshot and snapshot.questObjectives,
      "quest objective", warnings),
    questReadyToTurnIn = copyNumericMap(snapshot and snapshot.questReadyToTurnIn,
      "ready-to-turn-in quest", warnings),
    bagItems = copyNumericMap(snapshot and snapshot.bags, "bag item", warnings),
    bankItems = copyNumericMap(snapshot and snapshot.bank, "bank item", warnings),
    knownFlightPaths = copyNumericMap(snapshot and snapshot.knownFlightPaths,
      "flight path", warnings),
    flightPathStatuses = copyNumericMap(snapshot and snapshot.flightPathStatuses,
      "flight-path status", warnings),
    skills = copyNumericMap(snapshot and snapshot.skills, "skill", warnings),
    knownSpells = copyNumericMap(snapshot and snapshot.knownSpells, "known spell", warnings),
    knownRecipes = copyNumericMap(snapshot and snapshot.knownRecipes, "known recipe", warnings),
    professions = snapshot and snapshot.professions,
    professionSlots = snapshot and snapshot.professionSlots,
    classTrainerSpellsDue = snapshot and snapshot.classTrainerSpellsDue,
    booksHandedIn = tonumber(progress.booksHandedIn),
    completedBooks = copyNumericMap(progress.completedBooks, "completed book", warnings),
  }
  local actionState = ToDo.ActionState
  if type(actionState) ~= "table" or type(actionState.Create) ~= "function" then
    return nil, "The action-state simulation module is unavailable."
  end
  local ok, state = pcall(actionState.Create, seed)
  if not ok then
    return nil, "Could not hydrate the planner state: " .. tostring(state)
  end

  state.captureAvailability = {
    level = levelKnown,
    completedQuests = type(snapshot and snapshot.completedQuests) == "table"
      or type(progress.completedQuests) == "table",
    activeQuests = type(snapshotQuests) == "table",
    bagItems = type(snapshot and snapshot.bags) == "table",
    bankItems = type(snapshot and snapshot.bank) == "table",
    position = positionKnown,
    booksHandedIn = number(tonumber(progress.booksHandedIn)),
  }
  state.mapPosition = mapPosition
  state.worldPosition = snapshot and snapshot.worldPosition
  state.xpState = xpState
  state.simulationReady = snapshot ~= nil
  state.simulationRequested = true
  state.captureWarning = #warnings > 0 and table.concat(warnings, " ") or nil
  return state
end

function GoalPlanner.CaptureState(plan, includeSimulation)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  local progress = captureGoalProgress(plan)
  if includeSimulation ~= true or #plan.goals == 0 then return progress end

  local warnings = {}
  local snapshot
  local fakeState = ToDo.FakeWoWState
  if type(fakeState) == "table" and type(fakeState.Capture) == "function" then
    local ok, result, reason = pcall(fakeState.Capture)
    if ok and type(result) == "table" then
      snapshot = result
      appendWarning(warnings, reason)
    else
      appendWarning(warnings, ok and reason
        or "Could not capture character state: " .. tostring(result))
    end
  else
    appendWarning(warnings, "The live character-state capture is unavailable.")
  end

  local evaluation = ToDo.GoalModel.EvaluatePlan(plan, progress)
  local xpState
  if hasLevelGoal(plan, evaluation) then
    local projection = ToDo.QuestXPProjection
    local ports = ToDo.Ports
    local wow = type(ports) == "table" and type(ports.Get) == "function"
      and ports.Get("wow")
    if type(projection) == "table" and type(projection.FromClient) == "function" then
      local ok, result, reason = pcall(projection.FromClient, wow)
      if ok then
        xpState = result
        appendWarning(warnings, reason)
      else
        appendWarning(warnings, "Could not capture XP state: " .. tostring(result))
      end
    else
      appendWarning(warnings, "The XP projection module is unavailable.")
    end
  end

  local state, stateError = GoalPlanner.HydrateState(snapshot, progress, xpState, warnings)
  if not state then
    return {
      simulationRequested = true,
      simulationReady = false,
      captureAvailability = {},
      captureWarning = stateError or "Could not hydrate planner state.",
    }
  end
  state.simulationRequested = true
  return state
end

function GoalPlanner.FilterStops(stops, plan, state, relevantQuestIDs)
  plan = ToDo.GoalModel.NormalizePlan(plan)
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
        if stop.kind == "skillTarget" or stop.skillCapTarget ~= nil then
          matches = goal.type == ToDo.GoalModel.TYPE_QUEST
        elseif goal.type == ToDo.GoalModel.TYPE_LEVEL then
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

  for stop in pairs(selected) do addDependencies(selected, stopsByKey, stop) end
  local filtered = {}
  for _, stop in ipairs(stops or {}) do
    if selected[stop] then filtered[#filtered + 1] = stop end
  end
  return filtered, evaluation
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

local function projectedRouteXP(route, xpState)
  local projection = ToDo.QuestXPProjection
  if type(projection) ~= "table" or type(projection.ProjectRoute) ~= "function" then
    return nil, nil, nil, "The quest XP projection module is unavailable."
  end
  return projection.ProjectRoute(route, xpState)
end

local function objectiveCatalog(route)
  local catalog = {}
  for _, stop in ipairs(route or {}) do
    local questID = tonumber(stop.questID)
    local objectiveID = tonumber(stop.questObjectiveIndex)
    local required = tonumber(stop.objectiveRequired)
    if stop.kind == "objective" and questID and objectiveID and required
      and questID > 0 and objectiveID > 0 and required > 0 then
      catalog[questID] = catalog[questID] or {}
      local current = tonumber(stop.objectiveCurrent) or 0
      local previous = catalog[questID][objectiveID]
      if not previous or required > previous.required then
        catalog[questID][objectiveID] = {
          current = current,
          required = required,
          complete = current >= required,
        }
      end
    end
  end
  return catalog
end

local function reduceAction(state, action)
  local reducer = ToDo.ActionState
  if type(reducer) ~= "table" or type(reducer.Reduce) ~= "function" then
    return nil, "The action-state simulation module is unavailable."
  end
  local ok, nextState = pcall(reducer.Reduce, state, action)
  if not ok then return nil, tostring(nextState) end
  return nextState
end

function GoalPlanner.ApplyStop(state, stop, xpState, catalog, suppressStopMutation)
  if type(state) ~= "table" or type(stop) ~= "table" then
    return nil, nil, nil, "A planner state and route stop are required."
  end
  local nextState = state
  local projectedState, projectedXP, xpReward
  if xpState then
    local total, result, byStop, projectionError =
      projectedRouteXP({ stop }, xpState)
    if total == nil then return nil, nil, nil, projectionError end
    projectedXP = result
    projectedState = result
    xpReward = type(byStop) == "table" and byStop[stop]
      and byStop[stop].reward or 0
    if not suppressStopMutation then stop.projectedXP = total end
  end

  local questID = tonumber(stop.questID)
  local function apply(action)
    local result, reason = reduceAction(nextState, action)
    if not result then
      return nil, "Could not simulate " .. tostring(stop.questTitle or stop.kind)
        .. ": " .. tostring(reason)
    end
    nextState = result
    return true
  end

  if stop.kind == "availableQuest" and questID then
    if not nextState.activeQuests[questID] and not nextState.completedQuests[questID] then
      local objectives = type(catalog) == "table" and catalog[questID] or nil
      local requirements = stop.precollectItemRequirements
      if type(requirements) == "table" and #requirements > 0 then
        local seededObjectives = {}
        for objectiveID, progress in pairs(type(objectives) == "table" and objectives or {}) do
          if type(progress) == "table" then
            local copy = {}
            for key, value in pairs(progress) do copy[key] = value end
            seededObjectives[objectiveID] = copy
          else
            seededObjectives[objectiveID] = progress
          end
        end
        for _, requirement in ipairs(requirements) do
          if type(requirement) ~= "table" then
            return nil, nil, nil, "A pre-quest item requirement is invalid."
          end
          local objectiveID = tonumber(requirement.objectiveID)
          local itemID = tonumber(requirement.itemID)
          local required = tonumber(requirement.required)
          if not number(objectiveID) or objectiveID <= 0
            or objectiveID ~= math.floor(objectiveID)
            or not number(itemID) or itemID <= 0 or itemID ~= math.floor(itemID)
            or not number(required) or required <= 0 or required ~= math.floor(required) then
            return nil, nil, nil, "A pre-quest item requirement is missing valid IDs or counts."
          end
          local progress = seededObjectives[objectiveID]
          if type(progress) ~= "table" then progress = {} end
          local owned = tonumber(nextState.bagItems[itemID]) or 0
          progress.itemID = itemID
          progress.current = math.min(owned, required)
          progress.required = required
          progress.complete = progress.current >= required
          seededObjectives[objectiveID] = progress
        end
        objectives = seededObjectives
      end
      local ok, reason = apply({
        type = "acceptQuest",
        questID = questID,
        quest = stop.quest,
        objectives = objectives,
      })
      if not ok then return nil, nil, nil, reason end
    end
  elseif stop.kind == "objective" and questID then
    local objectiveID = tonumber(stop.questObjectiveIndex)
    local inventoryCollectible = stop.preQuestCollectible == true
      or stop.inventoryTracked == true
    local questIsActive = nextState.activeQuests[questID] ~= nil
    if not questIsActive and stop.preQuestCollectible ~= true then
      return nil, nil, nil, "Quest " .. tostring(questID)
        .. " is not active when its objective is simulated."
    end
    if not inventoryCollectible and not objectiveID then
      return nil, nil, nil, "Quest objective ID is unavailable for "
        .. tostring(stop.questTitle or questID) .. "."
    end
    if inventoryCollectible then
      local itemID = tonumber(stop.objectiveItemID)
      local required = tonumber(stop.objectiveRequired)
      if not number(itemID) or itemID <= 0 or itemID ~= math.floor(itemID)
        or not number(required) or required <= 0 or required ~= math.floor(required) then
        return nil, nil, nil, "Pre-quest item objective is missing a valid item ID or requirement."
      end
      if questIsActive and not objectiveID then
        return nil, nil, nil, "Quest objective ID is unavailable for "
          .. tostring(stop.questTitle or questID) .. "."
      end
      local owned = tonumber(nextState.bagItems[itemID]) or 0
      local missing = math.max(0, required - owned)
      if missing > 0 then
        local ok, reason = apply({
          type = "lootItem",
          itemID = itemID,
          count = missing,
        })
        if not ok then return nil, nil, nil, reason end
      end
      if questIsActive then
        local current = math.min(tonumber(nextState.bagItems[itemID]) or 0, required)
        local ok, reason = apply({
          type = "completeQuestObjective",
          questID = questID,
          objectiveID = objectiveID,
          current = current,
          required = required,
        })
        if not ok then return nil, nil, nil, reason end
      end
    else
      local ok, reason = apply({
        type = "completeQuestObjective",
        questID = questID,
        objectiveID = objectiveID,
        current = tonumber(stop.objectiveRequired),
        required = tonumber(stop.objectiveRequired),
      })
      if not ok then return nil, nil, nil, reason end
    end
  elseif stop.kind == "turnin" and questID then
    if not nextState.activeQuests[questID] then
      return nil, nil, nil, "Quest " .. tostring(questID)
        .. " is not active when its hand-in is simulated."
    end
    local ok, reason = apply({
      type = "turnInQuest",
      questID = questID,
      xpReward = xpReward,
    })
    if not ok then return nil, nil, nil, reason end
  elseif stop.kind == "bookPickup" then
    local itemID = tonumber(stop.bookItemID)
    if not itemID then
      return nil, nil, nil, "Book item ID is unavailable for "
        .. tostring(stop.bookName or stop.questTitle or "book pickup") .. "."
    end
    local ok, reason = apply({ type = "lootItem", itemID = itemID })
    if not ok then return nil, nil, nil, reason end
  elseif stop.kind == "bookTurnIn" then
    local tasks = type(stop.bookTasks) == "table" and stop.bookTasks or {}
    if #tasks == 0 then
      tasks = { { itemID = stop.bookItemID, questID = stop.bookQuestID } }
    end
    local seen = {}
    for _, task in ipairs(tasks) do
      local itemID = tonumber(task.itemID or stop.bookItemID)
      if not itemID then
        return nil, nil, nil, "Book item ID is unavailable for "
          .. tostring(task.name or stop.bookName or "book hand-in") .. "."
      end
      if not seen[itemID] and nextState.completedBooks[itemID] ~= true then
        seen[itemID] = true
        local ok, reason = apply({
          type = "handInBook",
          itemID = itemID,
          questID = tonumber(task.questID or stop.bookQuestID),
        })
        if not ok then return nil, nil, nil, reason end
      end
    end
  elseif stop.skillCapTarget ~= nil then
    local skillID = tonumber(stop.skillID)
    local target = tonumber(stop.skillCapTarget)
    if not number(skillID) or skillID <= 0 or skillID ~= math.floor(skillID)
      or not number(target) or target <= 0 or target ~= math.floor(target) then
      return nil, nil, nil, "A profession skill cap is missing a valid skill ID or target."
    end
    local profession = type(stop.profession) == "string" and stop.profession or nil
    local professions = type(nextState.professions) == "table"
      and nextState.professions or {}
    local skills = type(nextState.skills) == "table" and nextState.skills or {}
    local professionState = profession and professions[profession]
    local skillState = skills[skillID]
    local currentSkill = math.max(
      tonumber(type(professionState) == "table"
        and (professionState.skill or professionState.value)) or 0,
      tonumber(type(skillState) == "table"
        and (skillState.value or skillState.skill)) or tonumber(skillState) or 0)
    local currentMaxSkill = math.max(
      tonumber(type(professionState) == "table"
        and (professionState.maxSkill or professionState.maxValue)) or 0,
      tonumber(type(skillState) == "table"
        and (skillState.maxSkill or skillState.maxValue)) or 0)
    local ok, reason = apply({
      type = "train",
      skillID = skillID,
      profession = profession,
      professionSkillLine = tonumber(stop.professionSkillLine) or skillID,
      value = currentSkill,
      maxValue = math.max(currentMaxSkill, target),
    })
    if not ok then return nil, nil, nil, reason end
  elseif stop.kind == "skillTarget" then
    local skillID = tonumber(stop.skillID)
    local target = tonumber(stop.skillTarget)
    if not number(skillID) or skillID <= 0 or skillID ~= math.floor(skillID)
      or not number(target) or target < 0 then
      return nil, nil, nil, "A profession skill target is missing a valid skill ID or target."
    end
    local profession = type(stop.profession) == "string" and stop.profession or nil
    local professions = type(nextState.professions) == "table"
      and nextState.professions or {}
    local skills = type(nextState.skills) == "table" and nextState.skills or {}
    local professionState = profession and professions[profession]
    local skillState = skills[skillID]
    local currentSkill = math.max(
      tonumber(type(professionState) == "table"
        and (professionState.skill or professionState.value)) or 0,
      tonumber(type(skillState) == "table"
        and (skillState.value or skillState.skill)) or tonumber(skillState) or 0)
    local currentMaxSkill = math.max(
      tonumber(type(professionState) == "table"
        and (professionState.maxSkill or professionState.maxValue)) or 0,
      tonumber(type(skillState) == "table"
        and (skillState.maxSkill or skillState.maxValue)) or 0)
    local ok, reason = apply({
      type = "train",
      skillID = skillID,
      profession = profession,
      professionSkillLine = tonumber(stop.professionSkillLine) or skillID,
      value = math.max(currentSkill, target),
      maxValue = math.max(currentMaxSkill, target),
    })
    if not ok then return nil, nil, nil, reason end
  end

  if projectedState and projectedState.level > nextState.level then
    local leveled, reason = reduceAction(nextState, {
      type = "levelUp",
      level = projectedState.level,
    })
    if not leveled then
      return nil, nil, nil, "Could not project the player level: " .. tostring(reason)
    end
    nextState = leveled
  end
  if projectedXP then nextState.xpState = projectedXP end
  return nextState, projectedXP, xpReward
end

local function searchLess(left, right)
  if left.cost ~= right.cost then return left.cost < right.cost end
  if left.depth ~= right.depth then return left.depth < right.depth end
  return left.order < right.order
end

local function heapPush(heap, value)
  local index = #heap + 1
  while index > 1 do
    local parent = math.floor(index / 2)
    if not searchLess(value, heap[parent]) then break end
    heap[index] = heap[parent]
    index = parent
  end
  heap[index] = value
end

local function heapPop(heap)
  local first = heap[1]
  local last = table.remove(heap)
  if #heap > 0 then
    local index = 1
    while true do
      local left = index * 2
      if left > #heap then break end
      local right = left + 1
      local child = right <= #heap and searchLess(heap[right], heap[left])
        and right or left
      if not searchLess(heap[child], last) then break end
      heap[index] = heap[child]
      index = child
    end
    heap[index] = last
  end
  return first
end

local function copyDoneSet(done)
  local result = {}
  for index, value in pairs(done) do
    if value then result[index] = true end
  end
  return result
end

local function searchStateKey(done, stopCount, lastIndex, state, xpState, hearthstoneUsed)
  local doneIndices = {}
  for index = 1, stopCount do
    if done[index] then doneIndices[#doneIndices + 1] = tostring(index) end
  end
  local xpLevel = xpState and xpState.level or ""
  local xp = xpState and xpState.xp or ""
  local books = tonumber(state.booksHandedIn) or ""
  local skillStates = {}
  for skillID, skill in pairs(type(state.skills) == "table" and state.skills or {}) do
    local value = type(skill) == "table" and (skill.value or skill.skill) or skill
    local maximum = type(skill) == "table"
      and (skill.maxValue or skill.maxSkill) or nil
    skillStates[#skillStates + 1] = table.concat({
      tostring(skillID), tostring(value or ""), tostring(maximum or ""),
    }, ":")
  end
  for name, profession in pairs(
      type(state.professions) == "table" and state.professions or {}) do
    if type(profession) == "table" then
      skillStates[#skillStates + 1] = table.concat({
        tostring(name), tostring(profession.skill or profession.value or ""),
        tostring(profession.maxSkill or profession.maxValue or ""),
      }, ":")
    end
  end
  table.sort(skillStates)
  return table.concat(doneIndices, ",") .. "|" .. tostring(lastIndex or 0)
    .. "|" .. tostring(state.level) .. "|" .. tostring(xpLevel) .. "|"
    .. tostring(xp) .. "|" .. tostring(books) .. "|" .. tostring(hearthstoneUsed == true)
    .. "|" .. table.concat(skillStates, ",")
end

function GoalPlanner.SearchRoute(route, plan, state, origin, travelTime, options)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  options = type(options) == "table" and options or {}
  local evaluation = ToDo.GoalModel.EvaluatePlan(plan, state)
  local maxStops = tonumber(options.maxStops) or 96
  local maxExpansions = tonumber(options.maxExpansions)
  if not evaluation.active then
    return nil, { status = "inactive" }, "No active goal plan was supplied."
  end
  if evaluation.complete then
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
  if not number(maxStops) or maxStops < 1 or maxStops ~= math.floor(maxStops)
    or maxExpansions ~= nil and (not number(maxExpansions) or maxExpansions < 1
      or maxExpansions ~= math.floor(maxExpansions)) then
    return nil, { status = "invalidBounds" },
      "Goal search task bounds and any explicit expansion limit must be positive integers."
  end
  if #route > maxStops then
    return nil, {
      status = "limit",
      candidateCount = #route,
      maxStops = maxStops,
      expandedStates = 0,
      maxExpansions = maxExpansions,
    }, string.format("Goal search has %d candidate tasks; its current limit is %d.",
      #route, maxStops)
  end
  route = copyRouteMetadata(route, #route)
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

  local function skillValue(state, stop)
    local skillID = tonumber(stop.skillID)
    local professions = type(state.professions) == "table" and state.professions or {}
    local skills = type(state.skills) == "table" and state.skills or {}
    local profession = type(stop.profession) == "string"
      and professions[stop.profession] or nil
    local skill = skillID and skills[skillID]
    local professionValue = tonumber(type(profession) == "table"
      and (profession.skill or profession.value)) or 0
    local skillValue = tonumber(type(skill) == "table"
      and (skill.value or skill.skill)) or tonumber(skill) or 0
    return math.max(professionValue, skillValue, tonumber(stop.skillStart) or 0)
  end

  local function skillCapValue(state, stop)
    local skillID = tonumber(stop.skillID)
    local professions = type(state.professions) == "table" and state.professions or {}
    local skills = type(state.skills) == "table" and state.skills or {}
    local profession = type(stop.profession) == "string"
      and professions[stop.profession] or nil
    local skill = skillID and skills[skillID]
    local professionCap = tonumber(type(profession) == "table"
      and (profession.maxSkill or profession.maxValue)) or 0
    local skillCap = tonumber(type(skill) == "table"
      and (skill.maxValue or skill.maxSkill)) or 0
    return math.max(professionCap, skillCap)
  end

  local function skillTargetCapReady(state, stop)
    if stop.kind ~= "skillTarget" then return true end
    local target = tonumber(stop.skillTarget)
    if not number(target) then return false end
    if skillCapValue(state, stop) >= target then return true end
    local skillID = tonumber(stop.skillID)
    for _, candidate in ipairs(route) do
      if (tonumber(candidate.skillCapTarget) or 0) >= target
        and tonumber(candidate.skillID) == skillID
        and candidate.profession == stop.profession then
        return false
      end
    end
    return true
  end

  local function skillTargetSatisfied(state, stop)
    local target = tonumber(stop.skillTarget)
    return stop.kind == "skillTarget" and target ~= nil
      and skillValue(state, stop) >= target
  end

  local function markSatisfiedSkillTargets(done, state)
    for index, stop in ipairs(route) do
      if skillTargetSatisfied(state, stop) then done[index] = true end
    end
  end

  local catalog = objectiveCatalog(route)
  local routeKeyIndices = {}
  for index, stop in ipairs(route) do
    if type(stop.routeKey) == "string" then
      routeKeyIndices[stop.routeKey] = routeKeyIndices[stop.routeKey] or index
    end
  end
  local startDone = {}
  markSatisfiedSkillTargets(startDone, initialState)
  local startKey = searchStateKey(startDone, #route, nil, initialState, xpState, false)
  local queue, bestCosts, insertionOrder = {}, { [startKey] = 0 }, 1
  local startNode = {
    cost = 0,
    depth = 0,
    order = insertionOrder,
    key = startKey,
    state = initialState,
    xpState = xpState,
    point = origin,
    done = startDone,
    sequence = {},
    sequenceHearthstone = {},
    hearthstoneUsed = false,
    availability = initialAvailability,
    availabilityDirty = false,
  }
  heapPush(queue, startNode)

  local expanded, firstTransitionError = 0, nil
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
  local reportProgress = type(options.onProgress) == "function"
    and options.onProgress or nil
  local function dependenciesReady(node, stop)
    for _, key in ipairs(stop.requiredStopKeys or {}) do
      local dependencyIndex = routeKeyIndices[key]
      if not dependencyIndex or not node.done[dependencyIndex] then return false end
    end
    return true
  end

  local function candidateTaskSeconds(stop, state)
    if stop.kind == "skillTarget" then
      local target = tonumber(stop.skillTarget)
      local rate = tonumber(stop.skillSecondsPerPoint)
      if not number(target) or not number(rate) or rate < 0 then return nil end
      return math.max(0, target - skillValue(state, stop)) * rate
    end
    local seconds = stop.estimatedTaskSeconds
    if seconds == nil then return 0 end
    seconds = tonumber(seconds)
    if not number(seconds) or seconds < 0 then return nil end
    return seconds
  end

  local function appendDiscoveredStops(stops)
    if type(stops) ~= "table" then
      return nil, "Dynamic quest discovery did not return a stop list."
    end
    local appended = 0
    for _, stop in ipairs(stops) do
      if type(stop) ~= "table" or type(stop.routeKey) ~= "string"
        or stop.routeKey == "" then
        return nil, "A dynamically discovered quest task has no route key."
      end
      if not routeKeyIndices[stop.routeKey] then
        if #route >= maxStops then
          return nil, "limit"
        end
        route[#route + 1] = stop
        routeKeyIndices[stop.routeKey] = #route
        local questID = tonumber(stop.goalAvailabilityQuestID)
        if questID then discoveredQuestIDs[questID] = true end
        appended = appended + 1
      end
    end
    if appended > 0 then catalog = objectiveCatalog(route) end
    return appended
  end

  local function materialize(node, searchInfo)
    local result = copyRouteMetadata(route, 0)
    local currentState = initialState
    local currentXPState = xpState
    local previousPoint = origin
    local travelSeconds, taskSeconds = 0, 0
    for index, stop in ipairs(node.sequence) do
      local useHearthstone = node.sequenceHearthstone[index] == true
      local fromPoint = useHearthstone and hearthstoneDestination or previousPoint
      local seconds = 0
      if stop.noLocation then
        stop.point = previousPoint
      else
        local ok
        ok, seconds = pcall(travelTime, fromPoint, stop.point)
        if not ok or not number(seconds) or seconds < 0 or seconds >= 1000000000 then
          return nil, "Could not validate estimated travel time for "
            .. tostring(stop.questTitle or stop.kind) .. ": "
            .. tostring(ok and seconds or seconds)
        end
      end
      if useHearthstone then
        seconds = seconds + 10
        stop.hearthstoneBefore = true
      else
        stop.hearthstoneBefore = nil
      end
      local activity = candidateTaskSeconds(stop, currentState)
      if activity == nil then
        return nil, "The estimated task duration is invalid for "
          .. tostring(stop.questTitle or stop.kind) .. "."
      end
      stop.estimatedTravelSeconds = seconds
      stop.estimatedTaskSeconds = activity
      stop.goalAvailabilityQuestID = nil
      travelSeconds = travelSeconds + seconds
      taskSeconds = taskSeconds + activity
      local nextState, nextXPState, _, transitionError =
        GoalPlanner.ApplyStop(currentState, stop, currentXPState, catalog)
      if not nextState then
        return nil, transitionError or "A selected goal action could not be simulated."
      end
      currentState = nextState
      if nextXPState then currentXPState = nextXPState end
      result[index] = stop
      if not stop.noLocation then previousPoint = stop.point end
    end
    local finalEvaluation = ToDo.GoalModel.EvaluatePlan(plan, currentState)
    if not finalEvaluation.complete then
      return nil, "The selected search path did not satisfy the goal after replay."
    end
    searchInfo.estimatedSeconds = travelSeconds + taskSeconds
    result.goalSearch = searchInfo
    result.estimatedTravelSeconds = travelSeconds
    result.estimatedTaskSeconds = taskSeconds
    result.estimatedTotalSeconds = travelSeconds + taskSeconds
    return result
  end

  local canUseOrderedFallback = #plan.goals == 1
    and plan.goals[1].type == ToDo.GoalModel.TYPE_LEVEL
  local bestProgressNode
  local function availableQuestCount(node)
    local count = 0
    for _, available in pairs(type(node.availability) == "table"
        and type(node.availability.available) == "table"
        and node.availability.available or {}) do
      if available == true then count = count + 1 end
    end
    return count
  end
  local function recordProgressNode(node)
    if not canUseOrderedFallback or type(node.xpState) ~= "table" then return end
    local best = bestProgressNode
    local nodeAvailableCount = availableQuestCount(node)
    local bestAvailableCount = best and availableQuestCount(best) or 0
    if not best or node.xpState.level > best.xpState.level
      or node.xpState.level == best.xpState.level
        and (node.xpState.xp > best.xpState.xp
          or node.xpState.xp == best.xpState.xp
            and (nodeAvailableCount > bestAvailableCount
              or nodeAvailableCount == bestAvailableCount
                and (node.cost < best.cost
                  or node.cost == best.cost and node.depth < best.depth))) then
      bestProgressNode = node
    end
  end

  local function orderedFallback(seed)
    local fallback = {
      state = seed.state,
      xpState = seed.xpState,
      point = seed.point,
      done = copyDoneSet(seed.done),
      sequence = {},
      sequenceHearthstone = {},
      hearthstoneUsed = seed.hearthstoneUsed,
      availability = seed.availability,
    }
    for index, stop in ipairs(seed.sequence) do
      fallback.sequence[index] = stop
      fallback.sequenceHearthstone[index] = seed.sequenceHearthstone[index]
    end

    local fallbackDone = copyDoneSet(seed.done)
    markSatisfiedSkillTargets(fallbackDone, seed.state)
    local rejected, lastTransitionError = {}, nil
    while #fallback.sequence < maxStops do
      local fallbackEvaluation = ToDo.GoalModel.EvaluatePlan(plan, fallback.state)
      if fallbackEvaluation.complete then
        local info = {
          status = "verifiedFallback",
          fallback = true,
          exact = false,
          candidateCount = #route,
          expandedStates = expanded,
          maxExpansions = maxExpansions,
          maxStops = maxStops,
          hearthstoneUsed = fallback.hearthstoneUsed,
          discoveredQuestCount = discoveredQuestCount(),
          discoveryWarning = discoveryWarningText(),
        }
        local result, materializeError = materialize(fallback, info)
        if result then return result, info end
        return nil, materializeError
      end

      local selectedIndex
      for index, stop in ipairs(route) do
        local withinQuestLevelConstraint = not stop.questLevel
          or ToDo.GoalModel.AllowsQuestLevel(plan, fallback.state, stop.questLevel)
        local requiredLevel = tonumber(stop.requiredPlayerLevel)
        local levelReady = not requiredLevel
          or (tonumber(fallback.state.level) or 0) >= requiredLevel
        if not fallback.done[index] and not fallbackDone[index] and not rejected[index]
          and levelReady
          and skillTargetCapReady(fallback.state, stop)
          and withinQuestLevelConstraint then
          local availabilityQuestID = tonumber(stop.goalAvailabilityQuestID)
          local stopAvailable = not availabilityQuestID
            or fallback.availability
              and fallback.availability.available[availabilityQuestID] == true
          if stopAvailable and dependenciesReady(fallback, stop) then
            selectedIndex = index
            break
          end
        end
      end
      if not selectedIndex then
        local remaining, availableCount, dependencyBlocked = 0, 0, 0
        for index, stop in ipairs(route) do
          if not fallback.done[index] then
            remaining = remaining + 1
            local availabilityQuestID = tonumber(stop.goalAvailabilityQuestID)
            local stopAvailable = not availabilityQuestID
              or fallback.availability
                and fallback.availability.available[availabilityQuestID] == true
            if stopAvailable then
              availableCount = availableCount + 1
              if not dependenciesReady(fallback, stop) then
                dependencyBlocked = dependencyBlocked + 1
              end
            end
          end
        end
        local doneCount = 0
        for _ in pairs(fallback.done) do doneCount = doneCount + 1 end
        if remaining == 0 then
          local targetLevel = tonumber(plan.goals[1].target)
          local xpState = fallback.xpState
          local remainingXP = 0
          if type(xpState) == "table" and targetLevel then
            for level = xpState.level, targetLevel - 1 do
              remainingXP = remainingXP
                + (ToDo.QuestXPProjection.XPToNextLevel(level) or 0)
            end
            remainingXP = math.max(0, remainingXP - (tonumber(xpState.xp) or 0))
          end
          return nil, string.format(
            "The ordered fallback exhausted all %d collected and unlocked tasks at level %d; "
              .. "reaching level %d still requires %d XP.",
            #route, tonumber(xpState and xpState.level) or 0, targetLevel or 0, remainingXP),
            true, tonumber(xpState and xpState.level)
        end
        local targetLevel = tonumber(plan.goals[1].target)
        local xpState = fallback.xpState
        local remainingXP = 0
        if type(xpState) == "table" and targetLevel then
          for level = xpState.level, targetLevel - 1 do
            remainingXP = remainingXP
              + (ToDo.QuestXPProjection.XPToNextLevel(level) or 0)
          end
          remainingXP = math.max(0, remainingXP - (tonumber(xpState.xp) or 0))
        end
        return nil, string.format(
          "The ordered fallback could not continue at level %d; reaching level %d still requires %d XP. "
            .. "(%d route tasks, %d done, %d remaining, %d available, %d dependency-blocked).",
          tonumber(xpState and xpState.level) or 0, targetLevel or 0, remainingXP,
          #route, doneCount, remaining, availableCount, dependencyBlocked)
          .. (lastTransitionError and (" " .. tostring(lastTransitionError)) or ""),
          true, tonumber(xpState and xpState.level), remainingXP, true
      end

      local stop = route[selectedIndex]
      local taskSeconds = candidateTaskSeconds(stop, fallback.state)
      local withinQuestLevelConstraint = not stop.questLevel
        or ToDo.GoalModel.AllowsQuestLevel(plan, fallback.state, stop.questLevel)
      local travelOK, travelSeconds = true, 0
      if not stop.noLocation then
        travelOK, travelSeconds = pcall(travelTime, fallback.point, stop.point)
      end
      if not withinQuestLevelConstraint then
        rejected[selectedIndex] = true
        lastTransitionError = "The quest is outside the configured level constraint."
      elseif not taskSeconds or not travelOK or not number(travelSeconds)
        or travelSeconds < 0 or travelSeconds >= 1000000000 then
        rejected[selectedIndex] = true
        lastTransitionError = not taskSeconds
          and "A candidate task has an invalid estimated duration."
          or "A candidate task has no usable travel-time connection."
      else
        local travelChoice = { seconds = travelSeconds, hearthstone = false }
        if not stop.noLocation and hearthstoneAvailable and not fallback.hearthstoneUsed then
          local hearthstoneOK, hearthstoneTravel =
            pcall(travelTime, hearthstoneDestination, stop.point)
          if hearthstoneOK and number(hearthstoneTravel)
            and hearthstoneTravel >= 0 and hearthstoneTravel < 1000000000
            and hearthstoneTravel + 10 < travelChoice.seconds then
            travelChoice = {
              seconds = hearthstoneTravel + 10,
              hearthstone = true,
            }
          end
        end

        local nextState, nextXPState, _, transitionError =
          GoalPlanner.ApplyStop(fallback.state, stop, fallback.xpState, catalog, true)
        if not nextState then
          rejected[selectedIndex] = true
          lastTransitionError = transitionError
        else
          local previousLevel = fallback.state.level
          fallback.done[selectedIndex] = true
          fallbackDone[selectedIndex] = true
          fallback.sequence[#fallback.sequence + 1] = stop
          fallback.sequenceHearthstone[#fallback.sequenceHearthstone + 1] =
            travelChoice.hearthstone
          fallback.state = nextState
          fallback.xpState = nextXPState or fallback.xpState
          if not stop.noLocation then fallback.point = stop.point end
          markSatisfiedSkillTargets(fallbackDone, fallback.state)
          fallback.hearthstoneUsed =
            fallback.hearthstoneUsed or travelChoice.hearthstone
          rejected = {}

          if discoverStops and (stop.kind == "turnin" or stop.kind == "skillTarget"
            or nextState.level ~= previousLevel) then
            local newStops, availability, discoveryError, discoveryWarning =
              discoverStops(fallback.state, fallback.availability, stop)
            if discoveryError then
              return nil, "Dynamic quest discovery failed during the ordered fallback: "
                .. tostring(discoveryError)
            end
            if type(availability) ~= "table"
              or type(availability.available) ~= "table" then
              return nil, "Dynamic quest discovery returned an invalid fallback availability snapshot."
            end
            addDiscoveryWarning(discoveryWarning)
            local appended, appendError = appendDiscoveredStops(newStops)
            if not appended then
              return nil, "Dynamic quest discovery could not extend the ordered fallback: "
                .. tostring(appendError)
            end
            fallback.availability = availability
          end
        end
      end
    end

    return nil, string.format(
      "The ordered fallback reached its %d-task limit before satisfying the level goal.",
      maxStops)
  end

  local preflightFallback, preflightFallbackInfo
  if canUseOrderedFallback then
    local fallback, fallbackError, exhausted, finalLevel = orderedFallback(startNode)
    if fallback then
      preflightFallback = fallback
      preflightFallbackInfo = fallback.goalSearch
    end
    local discoveryWarning = discoveryWarningText()
    if not fallback and exhausted
      and (discoveryWarning or finalLevel == xpState.level) then
      return nil, {
        status = discoveryWarning and "discoveryFailed" or "unreachable",
        candidateCount = #route,
        expandedStates = 0,
        maxExpansions = maxExpansions,
        maxStops = maxStops,
        discoveredQuestCount = discoveredQuestCount(),
        discoveryWarning = discoveryWarning,
      }, fallbackError
    end
  end

  while #queue > 0 do
    if maxExpansions and expanded >= maxExpansions then
      if bestProgressNode then
        local fallback, fallbackInfoOrError = orderedFallback(bestProgressNode)
        if fallback then return fallback, fallbackInfoOrError end
        firstTransitionError = fallbackInfoOrError or firstTransitionError
      end
      if preflightFallback then
        return preflightFallback, preflightFallbackInfo
      end
      if canUseOrderedFallback then
        local fallback, fallbackInfoOrError, exhausted = orderedFallback(startNode)
        if fallback then return fallback, fallbackInfoOrError end
        if exhausted then
          return nil, {
            status = "unreachable",
            candidateCount = #route,
            expandedStates = expanded,
            maxExpansions = maxExpansions,
            maxStops = maxStops,
            discoveredQuestCount = discoveredQuestCount(),
            discoveryWarning = discoveryWarningText(),
          }, fallbackInfoOrError
        end
        firstTransitionError = fallbackInfoOrError or firstTransitionError
      end
      return nil, {
        status = "limit",
        candidateCount = #route,
        expandedStates = expanded,
        maxExpansions = maxExpansions,
        maxStops = maxStops,
      }, string.format("Goal search reached its %d-state expansion limit.%s",
        maxExpansions, firstTransitionError and (" " .. tostring(firstTransitionError)) or "")
    end
    local node = heapPop(queue)
    if node.cost <= (bestCosts[node.key] or math.huge) then
      expanded = expanded + 1
      if reportProgress and expanded % 50 == 0 then
        reportProgress(expanded)
      end
      local nodeEvaluation = ToDo.GoalModel.EvaluatePlan(plan, node.state)
      if nodeEvaluation.complete then
        local info = {
          status = "optimalWithinCandidates",
          exact = true,
          candidateCount = #route,
          expandedStates = expanded,
          maxExpansions = maxExpansions,
          maxStops = maxStops,
          hearthstoneUsed = node.hearthstoneUsed,
          discoveredQuestCount = discoveredQuestCount(),
          discoveryWarning = discoveryWarningText(),
        }
        local result, materializeError = materialize(node, info)
        if not result then
          return nil, info, materializeError
        end
        return result, info
      end

      if node.availabilityDirty and discoverStops then
        local newStops, availability, discoveryError, discoveryWarning =
          discoverStops(node.state, node.availability, node.lastStop)
        if discoveryError then
          return nil, {
            status = "discoveryFailed",
            candidateCount = #route,
            expandedStates = expanded,
            discoveredQuestCount = discoveredQuestCount(),
          }, tostring(discoveryError)
        end
        if type(availability) ~= "table" or type(availability.available) ~= "table" then
          return nil, {
            status = "discoveryFailed",
            candidateCount = #route,
            expandedStates = expanded,
          }, "Dynamic quest discovery returned an invalid availability snapshot."
        end
        addDiscoveryWarning(discoveryWarning)
        local appended, appendError = appendDiscoveredStops(newStops)
        if not appended then
          if appendError == "limit" then
            return nil, {
              status = "limit",
              candidateCount = #route,
              expandedStates = expanded,
              maxExpansions = maxExpansions,
              maxStops = maxStops,
            }, string.format(
              "Goal search reached its %d-candidate task limit while discovering quests.",
              maxStops)
          end
          return nil, {
            status = "discoveryFailed",
            candidateCount = #route,
            expandedStates = expanded,
          }, appendError
        end
        node.availability = availability
        node.availabilityDirty = false
      end

      recordProgressNode(node)

      for index, stop in ipairs(route) do
        local availabilityQuestID = tonumber(stop.goalAvailabilityQuestID)
        local stopAvailable = not availabilityQuestID
          or node.availability and node.availability.available[availabilityQuestID] == true
        local requiredLevel = tonumber(stop.requiredPlayerLevel)
        local levelReady = not requiredLevel
          or (tonumber(node.state.level) or 0) >= requiredLevel
        local withinQuestLevelConstraint = not stop.questLevel
          or ToDo.GoalModel.AllowsQuestLevel(plan, node.state, stop.questLevel)
        if not node.done[index] and stopAvailable and levelReady and withinQuestLevelConstraint
          and skillTargetCapReady(node.state, stop)
          and dependenciesReady(node, stop) then
          local taskSeconds = candidateTaskSeconds(stop, node.state)
          if taskSeconds then
            local travelOK, travelSeconds = true, 0
            if not stop.noLocation then
              travelOK, travelSeconds = pcall(travelTime, node.point, stop.point)
            end
            if travelOK and number(travelSeconds) and travelSeconds >= 0
              and travelSeconds < 1000000000 then
              local nextState, nextXPState, _, transitionError =
                GoalPlanner.ApplyStop(node.state, stop, node.xpState, catalog, true)
              if nextState then
                local travelChoices = {
                  { seconds = travelSeconds, hearthstone = false },
                }
                if not stop.noLocation and hearthstoneAvailable and not node.hearthstoneUsed then
                  local hearthstoneOK, hearthstoneTravel =
                    pcall(travelTime, hearthstoneDestination, stop.point)
                  if hearthstoneOK and number(hearthstoneTravel)
                    and hearthstoneTravel >= 0 and hearthstoneTravel < 1000000000 then
                    local totalHearthstoneTravel = hearthstoneTravel + 10
                    if totalHearthstoneTravel < travelSeconds then
                      travelChoices[#travelChoices + 1] = {
                        seconds = totalHearthstoneTravel,
                        hearthstone = true,
                      }
                    end
                  end
                end
                for _, travelChoice in ipairs(travelChoices) do
                  local cost = node.cost + travelChoice.seconds + taskSeconds
                  local done = copyDoneSet(node.done)
                  done[index] = true
                  markSatisfiedSkillTargets(done, nextState)
                  local hearthstoneUsed = node.hearthstoneUsed or travelChoice.hearthstone
                  local key = searchStateKey(done, #route, index, nextState,
                    nextXPState, hearthstoneUsed)
                  if bestCosts[key] == nil or cost < bestCosts[key] then
                    bestCosts[key] = cost
                    insertionOrder = insertionOrder + 1
                    local sequence, sequenceHearthstone = {}, {}
                    for sequenceIndex, sequenceStop in ipairs(node.sequence) do
                      sequence[sequenceIndex] = sequenceStop
                      sequenceHearthstone[sequenceIndex] =
                        node.sequenceHearthstone[sequenceIndex]
                    end
                    sequence[#sequence + 1] = stop
                    sequenceHearthstone[#sequenceHearthstone + 1] =
                      travelChoice.hearthstone
                    heapPush(queue, {
                      cost = cost,
                      depth = #sequence,
                      order = insertionOrder,
                      key = key,
                      state = nextState,
                      xpState = nextXPState,
                      point = stop.noLocation and node.point or stop.point,
                      done = done,
                      sequence = sequence,
                      sequenceHearthstone = sequenceHearthstone,
                      hearthstoneUsed = hearthstoneUsed,
                      availability = node.availability,
                      availabilityDirty = stop.kind == "turnin"
                        or stop.kind == "skillTarget"
                        or nextState.level ~= node.state.level,
                      lastStop = stop,
                    })
                  end
                end
              elseif not firstTransitionError then
                firstTransitionError = transitionError
              end
            elseif not firstTransitionError then
              firstTransitionError = travelOK
                and "A candidate task has no usable travel-time connection."
                or tostring(travelSeconds)
            end
          elseif not firstTransitionError then
            firstTransitionError = "A candidate task has an invalid estimated duration."
          end
        end
      end
    end
  end

  local message = "No feasible sequence of currently collected tasks reaches the selected goals."
  if firstTransitionError then message = message .. " " .. tostring(firstTransitionError) end
  return nil, {
    status = "unreachable",
    candidateCount = #route,
    expandedStates = expanded,
    maxExpansions = maxExpansions,
    maxStops = maxStops,
    discoveredQuestCount = discoveredQuestCount(),
    discoveryWarning = discoveryWarningText(),
  }, message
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
    catalog = objectiveCatalog(route)
  end
  local handedIn = current.booksHandedIn
  local seenBooks = {}

  local retainedXPState
  for index, stop in ipairs(route or {}) do
    if simulateTransitions then
      local nextState, nextXPState, _, simulationError =
        GoalPlanner.ApplyStop(transitionState, stop, xpState, catalog)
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
      local total, projected, _, projectionError = projectedRouteXP({ stop }, xpState)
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
