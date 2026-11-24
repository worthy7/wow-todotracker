local _, ToDo = ...
ToDo = ToDo or {}

local PlayerStateProvider = {}
ToDo.PlayerStateProvider = PlayerStateProvider

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function hasUnmetLevelGoal(plan, evaluation)
  for index, goal in ipairs(plan.goals or {}) do
    local result = evaluation.goals[index]
    if goal.type == ToDo.GoalModel.TYPE_LEVEL
      and not (result and result.complete) then
      return true
    end
  end
  return false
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

function PlayerStateProvider.NormalizeQuestObjectives(quests)
  local normalized = {}
  for questID, objectives in pairs(quests or {}) do
    if type(objectives) == "table" then
      local entries = {}
      for objectiveID, objective in pairs(objectives) do
        if type(objective) == "table" then
          local entry = {}
          for key, value in pairs(objective) do entry[key] = value end
          local current = tonumber(objective.current) or tonumber(objective.numFulfilled)
          local required = tonumber(objective.required) or tonumber(objective.numRequired)
          entry.current = current
          entry.required = required
          entry.complete = objective.complete == true or objective.finished == true
            or current ~= nil and required ~= nil and required > 0 and current >= required
          entries[objectiveID] = entry
        else
          entries[objectiveID] = objective
        end
      end
      normalized[questID] = entries
    else
      normalized[questID] = objectives
    end
  end
  return normalized
end

function PlayerStateProvider.FromSnapshot(snapshot, progress, xpState, extraWarnings)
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
  local worldPosition = snapshot and snapshot.worldPosition
  local worldPositionKnown = type(worldPosition) == "table"
    and number(worldPosition.c) and number(worldPosition.x) and number(worldPosition.y)
  if not positionKnown and not worldPositionKnown and snapshot then
    appendWarning(warnings, "Character position is unavailable in the planner state.")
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
    questObjectives = PlayerStateProvider.NormalizeQuestObjectives(
      copyNumericMap(snapshot and snapshot.questObjectives, "quest objective", warnings)),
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
    return nil, "The simulation-state module is unavailable."
  end
  local ok, state = pcall(actionState.Create, seed)
  if not ok then
    return nil, "Could not initialize the simulation state: " .. tostring(state)
  end

  state.captureAvailability = {
    level = levelKnown,
    completedQuests = not (snapshot and snapshot.completedQuestsKnown == false)
      and (type(snapshot and snapshot.completedQuests) == "table"
        or type(progress.completedQuests) == "table"),
    activeQuests = type(snapshotQuests) == "table",
    bagItems = type(snapshot and snapshot.bags) == "table",
    bankItems = type(snapshot and snapshot.bank) == "table",
    position = positionKnown,
    booksHandedIn = number(tonumber(progress.booksHandedIn)),
  }
  state.mapPosition = mapPosition
  state.worldPosition = worldPosition
  state.xpState = xpState
  state.simulationReady = snapshot ~= nil
  state.simulationRequested = true
  state.captureWarning = #warnings > 0 and table.concat(warnings, " ") or nil
  return state
end

function PlayerStateProvider.CaptureForPlan(plan, includeSimulation,
    includeXPProjection, captureSnapshot)
  plan = ToDo.GoalModel.NormalizePlan(plan)
  local progress = captureGoalProgress(plan)
  if includeSimulation ~= true then return progress end

  local warnings = {}
  local snapshot
  if type(captureSnapshot) == "function" then
    local ok, result, reason = pcall(captureSnapshot)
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
  if includeXPProjection == true or hasUnmetLevelGoal(plan, evaluation) then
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

  local state, stateError =
    PlayerStateProvider.FromSnapshot(snapshot, progress, xpState, warnings)
  if not state then
    return {
      simulationRequested = true,
      simulationReady = false,
      captureAvailability = {},
      captureWarning = stateError or "Could not initialize the simulation state.",
    }
  end
  return state
end

function PlayerStateProvider.CaptureRealPlayerLevel()
  local ports = ToDo.Ports
  local game = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow")
  if type(game) ~= "table" or type(game.UnitLevel) ~= "function" then
    return nil, "The WoW player level API is unavailable."
  end
  local ok, level = pcall(game.UnitLevel, "player")
  level = ok and tonumber(level) or nil
  if not ok or not number(level) or level ~= math.floor(level)
    or level < 1 or level > 60 then
    return nil, "Could not read a valid real player level."
  end
  return level
end
