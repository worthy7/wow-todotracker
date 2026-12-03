local _, ToDo = ...

local Discovery = {}
ToDo.GoalQuestDiscovery = Discovery

local function Number(value)
  return type(value) == "number" and value - value == 0
end

function Discovery.IdentityMasks(state, game, libQuestieDB)
  local enum = type(libQuestieDB) == "table" and libQuestieDB.Enum
  local classKeys = type(enum) == "table" and enum.classKeys
  if type(state.classMask) ~= "number" then
    local classToken = type(state.class) == "string" and state.class
    if type(game) == "table" and type(game.UnitClass) == "function" then
      local ok, _, token = pcall(game.UnitClass, "player")
      if ok and type(token) == "string" then classToken = token end
    end
    local normalized = type(classToken) == "string"
      and classToken:upper():gsub("[^A-Z0-9]", "")
    for key, mask in pairs(type(classKeys) == "table" and classKeys or {}) do
      if type(key) == "string"
        and key:upper():gsub("[^A-Z0-9]", "") == normalized
        and Number(mask) then
        state.classMask = mask
        break
      end
    end
  end

  if type(state.raceMask) ~= "number" then
    local raceMaskByID = type(enum) == "table" and enum.raceMaskById
    local raceToken = type(state.race) == "string" and state.race
    local raceID
    if type(game) == "table" and type(game.UnitRace) == "function" then
      local ok, _, englishRace, id = pcall(game.UnitRace, "player")
      if ok and type(englishRace) == "string" then raceToken = englishRace end
      if ok then raceID = tonumber(id) end
    end
    if raceID then
      local mask = type(raceMaskByID) == "table"
        and raceMaskByID[raceID]
      if Number(mask) then state.raceMask = mask end
    end
    if type(state.raceMask) ~= "number" and type(raceToken) == "string"
      and type(enum) == "table" and type(enum.byExpansion) == "table"
      and type(libQuestieDB.flavor) == "table" then
      local expansion = enum.byExpansion[libQuestieDB.flavor.expansion]
      local raceKeys = type(expansion) == "table" and expansion.raceKeys
      local normalized = raceToken:upper():gsub("[^A-Z0-9]", "")
      for key, mask in pairs(type(raceKeys) == "table" and raceKeys or {}) do
        if type(key) == "string"
          and key:upper():gsub("[^A-Z0-9]", "") == normalized
          and Number(mask) then
          state.raceMask = mask
          break
        end
      end
    end
  end
  if type(state.classMask) ~= "number" or type(state.raceMask) ~= "number" then
    return nil, "The player's class or race mask is unavailable for projected quest eligibility."
  end
  return true
end

local function lookup(values, id)
  if type(values) ~= "table" then return nil end
  local value = values[id]
  if value == nil then value = values[tostring(id)] end
  return value
end

local function questLevelFromRecord(quest, playerLevel)
  local rawLevel = tonumber(type(quest) == "table"
    and (quest.questLevel or quest.level))
  if rawLevel == -1 then
    local questieData = ToDo.QuestieData
    local level = type(questieData) == "table"
      and type(questieData.EffectiveQuestLevel) == "function"
      and questieData.EffectiveQuestLevel(quest, playerLevel)
    return tonumber(level), true
  end
  return rawLevel, false
end

-- Child quests a parent requires. Questie-hidden children are never shown in
-- game and are not treated as requirements of their parent.
function Discovery.RequiredChildQuestIDs(provider, parent)
  local ids = {}
  if type(parent) ~= "table" or type(parent.childQuests) ~= "table" then return ids end
  for _, childQuestID in ipairs(parent.childQuests) do
    childQuestID = tonumber(childQuestID)
    local child = childQuestID and childQuestID > 0 and provider:GetQuest(childQuestID)
    if childQuestID and childQuestID > 0
      and not (type(child) == "table" and (child.hidden == true or child.isHidden == true)) then
      ids[#ids + 1] = childQuestID
    end
  end
  return ids
end

-- Route keys whose stop can eventually run: every key it requires is itself
-- reachable. Keys with no stop, and keys only provided through a dependency
-- cycle, stay unreachable. Ignores travel, levels, and inventory.
function Discovery.ReachableRouteKeys(routeStops, preparedStops)
  local pending = {}
  local function add(stop)
    if type(stop) == "table" and type(stop.routeKey) == "string" then
      pending[#pending + 1] = stop
    end
  end
  for _, stop in ipairs(routeStops or {}) do add(stop) end
  for _, stops in pairs(preparedStops or {}) do
    for _, stop in ipairs(stops) do add(stop) end
  end
  local reachable = {}
  repeat
    local remaining, progressed = {}, false
    for _, stop in ipairs(pending) do
      local ready = true
      for _, key in ipairs(stop.pairedRequiredStopKeys or stop.requiredStopKeys or {}) do
        if not reachable[key] then ready = false break end
      end
      if ready then
        reachable[stop.routeKey] = true
        progressed = true
      else
        remaining[#remaining + 1] = stop
      end
    end
    pending = remaining
  until not progressed or #pending == 0
  return reachable, pending
end

function Discovery.RelevantQuestIDs(goalPlan, goalState,
  initialAvailability, provider, includeAllNewQuestsForAllTasks)
  local relevantQuestIDs, pendingQuestIDs, requiredChildQuestIDs = {}, {}, {}
  local includeAllNewQuests = includeAllNewQuestsForAllTasks == true
  local function addRelevantQuest(questID)
    questID = math.abs(tonumber(questID) or 0)
    if questID > 0 and not relevantQuestIDs[questID] then
      relevantQuestIDs[questID] = true
      pendingQuestIDs[#pendingQuestIDs + 1] = questID
    end
  end
  local normalizedPlan = ToDo.GoalModel.NormalizePlan(goalPlan)
  local planEvaluation = ToDo.GoalModel.EvaluatePlan(normalizedPlan, goalState)
  for index, goal in ipairs(normalizedPlan.goals) do
    if goal.type == ToDo.GoalModel.TYPE_QUEST then
      addRelevantQuest(goal.target)
    elseif goal.type == ToDo.GoalModel.TYPE_LEVEL
      and not (planEvaluation.goals[index] and planEvaluation.goals[index].complete) then
      includeAllNewQuests = true
    end
  end

  local chainPredecessors = {}
  for questID, record in pairs(initialAvailability.records or {}) do
    local nextQuestID = type(record) == "table" and tonumber(record.nextQuestInChain)
    if nextQuestID and nextQuestID > 0 then
      chainPredecessors[nextQuestID] = chainPredecessors[nextQuestID] or {}
      chainPredecessors[nextQuestID][#chainPredecessors[nextQuestID] + 1] =
        tonumber(questID)
    end
  end
  local pendingIndex = 1
  while pendingIndex <= #pendingQuestIDs do
    local questID = pendingQuestIDs[pendingIndex]
    pendingIndex = pendingIndex + 1
    local quest = provider:GetQuest(questID)
    if type(quest) == "table" then
      for _, prerequisiteID in ipairs(type(quest.preQuestSingle) == "table"
          and quest.preQuestSingle or {}) do
        addRelevantQuest(prerequisiteID)
      end
      local function addGroupPrerequisite(prerequisiteID)
        addRelevantQuest(prerequisiteID)
        local numericID = tonumber(prerequisiteID)
        if numericID and numericID > 0 then
          local prerequisite = provider:GetQuest(numericID)
          for _, alternativeID in ipairs(type(prerequisite) == "table"
              and prerequisite.exclusiveTo or {}) do
            addRelevantQuest(alternativeID)
          end
        end
      end
      for _, prerequisiteID in ipairs(type(quest.preQuestGroup) == "table"
          and quest.preQuestGroup or {}) do
        if type(prerequisiteID) == "table" then
          for _, nestedID in ipairs(prerequisiteID) do
            addGroupPrerequisite(nestedID)
          end
        else
          addGroupPrerequisite(prerequisiteID)
        end
      end
      addRelevantQuest(quest.parentQuest)
      addRelevantQuest(quest.availableStartingWith)
      for _, childQuestID in ipairs(Discovery.RequiredChildQuestIDs(provider, quest)) do
        requiredChildQuestIDs[childQuestID] = true
        addRelevantQuest(childQuestID)
      end
    end
    for _, predecessorID in ipairs(chainPredecessors[questID] or {}) do
      addRelevantQuest(predecessorID)
    end
  end
  return relevantQuestIDs, includeAllNewQuests, requiredChildQuestIDs
end

function Discovery.ProjectAbandons(snapshot, recommendations, options)
  local context = type(snapshot) == "table" and snapshot.planningContext
  local state = type(context) == "table" and context.goalState
  local discovery = type(context) == "table" and context.discovery
  local projection = type(context) == "table" and context.availableQuestProjection
  local provider = type(projection) == "table" and projection.provider
  local availability = type(projection) == "table" and projection.availability
  local evaluate = type(discovery) == "table" and discovery.evaluateQuestIDs
  if type(evaluate) ~= "function" and type(provider) == "table"
    and type(provider.EvaluateQuestIDs) == "function" then
    evaluate = function(value, ids)
      return provider:EvaluateQuestIDs(value, ids, {
        allowRepeatableQuestIDs = discovery.requiredChildQuestIDs,
      })
    end
  end
  local recoveryStops = type(discovery) == "table"
    and (discovery.recoveryStops or discovery.conditionalStops)
  if type(state) ~= "table" or type(state.activeQuests) ~= "table"
    or type(discovery) ~= "table" or type(recoveryStops) ~= "table"
    or type(evaluate) ~= "function"
    or type(discovery.affectedQuestIDs) ~= "function"
    or type(discovery.createDiscoverStops) ~= "function"
    or type(availability) ~= "table" or type(availability.available) ~= "table" then
    return nil, "Cached quest stages or availability are unavailable."
  end
  local function copy(value)
    local result = {}
    for key, item in pairs(type(value) == "table" and value or {}) do
      result[key] = item
    end
    return result
  end
  local stages, stageKeys, pickup = {}, {}, {}
  for _, task in ipairs(recoveryStops) do
    local id = tonumber(task.conditionalAvailabilityQuestID)
    if id then
      stages[id] = stages[id] or {}
      stages[id][#stages[id] + 1] = task
      stageKeys[id] = stageKeys[id] or {}
      if type(task.routeKey) == "string" then stageKeys[id][task.routeKey] = true end
      if task.kind == "availableQuest" or task.handInOnly == true then pickup[id] = true end
    end
  end
  local selected, rejected = {}, {}
  local blacklist = type(context.settings) == "table"
    and context.settings.availableQuestBlacklist or {}
  for _, recommendation in ipairs(recommendations or {}) do
    local id = tonumber(recommendation.questID)
    local reason
    if not id or not lookup(state.activeQuests, id) then
      reason = "The quest is not in the captured quest log."
    elseif type(blacklist) == "table" and (blacklist[id] or blacklist[tostring(id)]) then
      reason = "The quest pickup is blacklisted."
    elseif not pickup[id] or discovery.unmappedByQuest and discovery.unmappedByQuest[id] then
      reason = "The cached pickup, objectives, or hand-in are incomplete."
    else
      if type(recommendation.starterPoint) == "table" then
        local starter, found = recommendation.starterPoint, false
        for _, task in ipairs(stages[id]) do
          if task.kind == "availableQuest" or task.handInOnly == true then
            for _, point in ipairs(task.routeCandidates or task.points or {}) do
              if point.c == starter.c and Number(point.x) and Number(point.y)
                and Number(starter.x) and Number(starter.y)
                and math.abs(point.x - starter.x) < 1
                and math.abs(point.y - starter.y) < 1 then
                found = true
                break
              end
            end
          end
        end
        if not found then reason = "The nearby pickup is not enabled in the cached quest stages." end
      end
      for _, row in ipairs(context.unmappedRows or {}) do
        local task = type(row) == "table" and row.task
        if type(task) == "table" and tonumber(task.questID) == id then
          reason = "The current quest has unmapped tasks."
          break
        end
      end
      for _, task in ipairs(snapshot.tasks or {}) do
        if tonumber(task.questID) == id and task.kind ~= "dungeonEntry"
          and (type(task.routeKey) ~= "string" or not stageKeys[id][task.routeKey]) then
          reason = "The cached quest stages do not cover the current tasks."
          break
        end
      end
    end
    if reason then
      rejected[#rejected + 1] = { questID = id, reason = reason }
    else
      selected[id] = recommendation
    end
  end
  local projectedState, projectedAvailability
  while next(selected) do
    projectedState = copy(state)
    projectedState.activeQuests = copy(state.activeQuests)
    projectedState.questObjectives = copy(state.questObjectives)
    projectedState.questReadyToTurnIn = copy(state.questReadyToTurnIn)
    local affected, seen = {}, {}
    local function add(id)
      id = tonumber(id)
      if id and not seen[id] then seen[id] = true; affected[#affected + 1] = id end
    end
    for id in pairs(selected) do
      projectedState.activeQuests[id] = nil
      projectedState.activeQuests[tostring(id)] = nil
      projectedState.questObjectives[id] = nil
      projectedState.questObjectives[tostring(id)] = nil
      projectedState.questReadyToTurnIn[id] = nil
      projectedState.questReadyToTurnIn[tostring(id)] = nil
      add(id)
      local ok, dependents = pcall(discovery.affectedQuestIDs, id)
      if not ok or type(dependents) ~= "table" then
        return nil, "Could not check dependencies for quest #" .. tostring(id)
          .. ": " .. tostring(dependents)
      end
      for _, dependent in ipairs(dependents) do add(dependent) end
    end
    local ok, evaluated = pcall(evaluate, projectedState, affected)
    if not ok or type(evaluated) ~= "table" or type(evaluated.available) ~= "table" then
      return nil, "Could not evaluate quest availability after assumed abandons: "
        .. tostring(evaluated)
    end
    projectedAvailability = copy(availability)
    projectedAvailability.available = copy(availability.available)
    projectedAvailability.excluded = copy(availability.excluded)
    local changed
    for _, id in ipairs(affected) do
      if evaluated.available[id] == nil then
        return nil, "Quest availability is missing for quest #" .. tostring(id) .. "."
      end
      projectedAvailability.available[id] = evaluated.available[id]
      projectedAvailability.excluded[id] =
        type(evaluated.excluded) == "table" and evaluated.excluded[id] or nil
      if selected[id] and evaluated.available[id] ~= true
        and not (type(options) == "table" and options.allowLocked == true) then
        selected[id] = nil
        rejected[#rejected + 1] = { questID = id,
          reason = "Quest prerequisites do not currently allow reacceptance." }
        changed = true
      end
    end
    if not changed then break end
  end
  if not next(selected) then return snapshot, {}, rejected end
  projectedAvailability.questIDs = {}
  for id, available in pairs(projectedAvailability.available) do
    if available == true and tonumber(id) then
      projectedAvailability.questIDs[#projectedAvailability.questIDs + 1] = tonumber(id)
    end
  end
  table.sort(projectedAvailability.questIDs)
  local tasks, seenKeys = {}, {}
  local function append(task)
    local key = task.routeKey
    if type(key) ~= "string" or not seenKeys[key] then
      tasks[#tasks + 1] = task
      if type(key) == "string" then seenKeys[key] = true end
    end
  end
  for _, task in ipairs(snapshot.tasks or {}) do
    if task.kind == "dungeonEntry" or not selected[tonumber(task.questID)] then
      append(task)
    end
  end
  local accepted = {}
  for _, recommendation in ipairs(recommendations or {}) do
    local id = tonumber(recommendation.questID)
    if selected[id] then
      accepted[#accepted + 1] = recommendation
      for _, task in ipairs(stages[id]) do
        local activated = copy(task)
        activated.conditional = nil
        activated.conditionalAvailabilityQuestID = nil
        append(activated)
      end
    end
  end
  for _, id in ipairs(projectedAvailability.questIDs) do
    if not selected[id] and availability.available[id] ~= true
      and not (type(blacklist) == "table" and (blacklist[id] or blacklist[tostring(id)])) then
      for _, task in ipairs(stages[id] or {}) do
        local activated = copy(task)
        activated.conditional = nil
        activated.conditionalAvailabilityQuestID = nil
        append(activated)
      end
    end
  end
  local nextContext, nextProjection, nextDiscovery = copy(context), copy(projection), copy(discovery)
  nextContext.goalState = projectedState
  nextProjection.state = projectedState
  nextProjection.availability = projectedAvailability
  nextContext.availableQuestProjection = nextProjection
  nextDiscovery.initialAvailability = {
    questIDs = projectedAvailability.questIDs,
    available = projectedAvailability.available,
  }
  local factory = discovery.createDiscoverStops
  nextDiscovery.createDiscoverStops = function(baseState, baseAvailability)
    return factory(baseState or projectedState, baseAvailability or nextDiscovery.initialAvailability)
  end
  nextContext.discovery = nextDiscovery
  local result = copy(snapshot)
  result.tasks = tasks
  result.planningContext = nextContext
  return result, accepted, rejected
end

-- Keep eligibility and discovered-starter caches local to a single goal search.
function Discovery.ForBuild(routeStops, goalState, goalPlan, provider, initialAvailability,
    planningMaxQuestLevel, includeAllNewQuestsForAllTasks, sources)
  local relevantQuestIDs, includeAllNewQuests, requiredChildQuestIDs =
    Discovery.RelevantQuestIDs(
      goalPlan, goalState, initialAvailability, provider,
      includeAllNewQuestsForAllTasks)
  -- Any parent may be routed, including one discovered mid-search, and gains
  -- child hand-in prerequisites below; its children (often repeatable) must be
  -- discoverable too. They only become available while the parent is active.
  for _, rawQuestID in ipairs(provider:GetQuestIDs()) do
    for _, childQuestID in ipairs(Discovery.RequiredChildQuestIDs(
        provider, provider:GetQuest(rawQuestID))) do
      requiredChildQuestIDs[childQuestID] = true
    end
  end
  for _, stop in ipairs(routeStops or {}) do
    local parent = tonumber(stop.questID) and provider:GetQuest(stop.questID)
    for _, childQuestID in ipairs(Discovery.RequiredChildQuestIDs(provider, parent)) do
      relevantQuestIDs[childQuestID] = true
    end
  end
  if not Number(tonumber(planningMaxQuestLevel)) then
    local levelError
    planningMaxQuestLevel, levelError =
      ToDo.GoalModel.PlanningLevelCeiling(goalPlan, goalState)
    if not planningMaxQuestLevel then return nil, levelError end
  end
  planningMaxQuestLevel = tonumber(planningMaxQuestLevel)
  if not Number(planningMaxQuestLevel)
    or planningMaxQuestLevel ~= math.floor(planningMaxQuestLevel)
    or planningMaxQuestLevel < 1 or planningMaxQuestLevel > 60 then
    return nil, "The planning window has an invalid maximum quest level."
  end
  local missingWindowQuestLevels = {}
  local routeQuestLevels = {}
  local routeQuestLevelDynamic = {}
  local discoveryQuestLevels = {}
  local discoveryQuestLevelDynamic = {}
  local knownQuestIDs = {}
  for rawQuestID, active in pairs(
      type(goalState.activeQuests) == "table" and goalState.activeQuests or {}) do
    local questID = tonumber(rawQuestID)
    local isActive = active == true or active == 1
      or type(active) == "table" and active.active ~= false
    if questID and isActive then knownQuestIDs[questID] = true end
  end
  for _, stop in ipairs(routeStops or {}) do
    local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
    local questLevel = tonumber(stop.questLevel)
    local dynamic = stop.questLevelDynamic == true or questLevel == -1
    if questID then knownQuestIDs[questID] = true end
    if questID and dynamic then
      local quest = provider:GetQuest(questID)
      questLevel = questLevelFromRecord(quest, goalState.level)
    end
    if questID and Number(questLevel) and questLevel == math.floor(questLevel)
      and questLevel >= 0 and questLevel <= 60 then
      routeQuestLevels[questID] = questLevel
      routeQuestLevelDynamic[questID] = dynamic
    end
  end
  local function compactAvailability(snapshot)
    local available = {}
    for _, questID in ipairs(snapshot.questIDs or {}) do
      available[questID] = true
    end
    return {
      questIDs = snapshot.questIDs,
      available = available,
    }
  end

  local initialSnapshot = compactAvailability(initialAvailability)

  local questIDs
  if type(provider.EvaluatePotential) == "function" then
    questIDs = provider:EvaluatePotential(goalState, {
      allowRepeatableQuestIDs = requiredChildQuestIDs,
    }).questIDs
  else
    questIDs = provider:GetQuestIDs()
  end
  local discoveryQuests, seenDiscoveryQuestIDs, prepareIDs = {}, {}, {}
  for _, rawQuestID in ipairs(questIDs) do
    local questID = tonumber(rawQuestID)
    if Number(questID) and questID > 0 and questID == math.floor(questID)
      and not seenDiscoveryQuestIDs[questID]
      and (includeAllNewQuests or relevantQuestIDs[questID]) then
      seenDiscoveryQuestIDs[questID] = true
      local records = initialAvailability.records
      local quest = type(records) == "table"
        and (records[questID] or records[tostring(questID)])
        or provider:GetQuest(questID)
      local questLevel = routeQuestLevels[questID]
      local questLevelDynamic = routeQuestLevelDynamic[questID] == true
      if questLevel == nil then
        questLevel, questLevelDynamic = questLevelFromRecord(quest, goalState.level)
      end
      if requiredChildQuestIDs[questID] and type(quest) == "table" then
        local parentQuestID = tonumber(quest.parentQuest)
        local parent = parentQuestID and provider:GetQuest(parentQuestID)
        local parentQuestLevel = routeQuestLevels[parentQuestID]
        local parentLevelDynamic = routeQuestLevelDynamic[parentQuestID] == true
        if parentQuestLevel == nil then
          parentQuestLevel, parentLevelDynamic =
            questLevelFromRecord(parent, goalState.level)
        end
        if parentQuestLevel ~= nil then
          questLevel, questLevelDynamic = parentQuestLevel, parentLevelDynamic
        elseif questLevel == nil then
          questLevel = tonumber(type(parent) == "table" and parent.requiredLevel)
        end
      end
      local withinWindow = ToDo.RouteConstraints.WithinPlanningWindow(questLevel, planningMaxQuestLevel)
      if withinWindow == nil then
        missingWindowQuestLevels[questID] = true
      elseif withinWindow then
        discoveryQuestLevels[questID] = questLevel
        discoveryQuestLevelDynamic[questID] = questLevelDynamic
        local requiredLevel = tonumber(type(quest) == "table" and quest.requiredLevel)
        discoveryQuests[#discoveryQuests + 1] = {
          id = questID,
          requiredLevel = Number(requiredLevel) and requiredLevel or -math.huge,
        }
        if not knownQuestIDs[questID] and not initialSnapshot.available[questID] then
          prepareIDs[#prepareIDs + 1] = questID
        end
      end
    end
  end

  local preparedStops, unmappedByQuest, warning = {}, {}, nil
  if #prepareIDs > 0 then
    table.sort(prepareIDs)
    local availableStops, collectWarning = sources.collectStarters(goalState, prepareIDs)
    if type(availableStops) ~= "table" then
      return nil, collectWarning or "Questie could not prepare future quest starters."
    end
    warning = collectWarning
    if #availableStops > 0 then
      local plannedStops, stageMissing, stageWarning, unmapped =
        sources.attachFutureStages(availableStops)
      if type(plannedStops) ~= "table" then
        return nil, stageWarning or "Could not prepare future quest objectives and hand-ins."
      end
      local unassignedMissing = false
      for _, row in ipairs(type(unmapped) == "table" and unmapped or {}) do
        local task = type(row) == "table" and row.task
        local questID = type(task) == "table"
          and tonumber(task.plannedForAvailableQuestID or task.questID)
        if questID then
          unmappedByQuest[questID] = true
        else
          unassignedMissing = true
        end
      end
      local missingCount = tonumber(stageMissing)
      if unassignedMissing
        or missingCount and missingCount > #(type(unmapped) == "table" and unmapped or {}) then
        for _, questID in ipairs(prepareIDs) do unmappedByQuest[questID] = true end
      end
      if stageWarning then warning = warning and (warning .. " " .. stageWarning) or stageWarning end
      for _, stop in ipairs(plannedStops) do
        local questID = tonumber(stop.questID)
        if questID and discoveryQuestLevels[questID] ~= nil then
          stop.questLevel = discoveryQuestLevels[questID]
          if discoveryQuestLevelDynamic[questID] then
            stop.questLevelDynamic = true
          end
        end
      end
      local filtered, excluded, filterError =
        ToDo.GoalPlanner.FilterStopsByPlanningHorizon(plannedStops, goalPlan, goalState)
      if not filtered then return nil, filterError end
      for _, row in ipairs(excluded or {}) do
        local questID = tonumber(row.stop.questID)
        if questID and row.reason == "The quest level is unavailable for the planning window." then
          missingWindowQuestLevels[questID] = true
        end
      end
      for _, stop in ipairs(filtered) do
        local questID = tonumber(stop.questID)
        if questID then
          if stop.kind == "availableQuest" or stop.handInOnly == true then
            stop.goalAvailabilityQuestID = questID
          end
          local bucket = preparedStops[questID] or {}
          preparedStops[questID] = bucket
          bucket[#bucket + 1] = stop
        end
      end
    end
  end
  local missingIDs = {}
  for questID in pairs(missingWindowQuestLevels) do missingIDs[#missingIDs + 1] = questID end
  table.sort(missingIDs)
  if #missingIDs > 0 then
    local message = ("Quest levels unavailable for planning horizon (quest IDs: %s).")
      :format(table.concat(missingIDs, ", "))
    warning = warning and (warning .. " " .. message) or message
  end
  local routeableQuests = {}
  for _, quest in ipairs(discoveryQuests) do
    if knownQuestIDs[quest.id] or preparedStops[quest.id] then
      routeableQuests[#routeableQuests + 1] = quest
    end
  end
  table.sort(routeableQuests, function(a, b)
    if a.requiredLevel ~= b.requiredLevel then return a.requiredLevel < b.requiredLevel end
    return a.id < b.id
  end)

  local discoveryIDsByLevel = {}
  local function discoveryIDsAtLevel(level)
    level = tonumber(level)
    -- If the player level is unknown, let the evaluator handle all quests.
    level = Number(level) and level or math.huge
    local ids = discoveryIDsByLevel[level]
    if not ids then
      ids = {}
      for _, quest in ipairs(routeableQuests) do
        if quest.requiredLevel > level then break end
        ids[#ids + 1] = quest.id
      end
      table.sort(ids)
      discoveryIDsByLevel[level] = ids
    end
    return ids
  end

  -- Routeable quests whose eligibility reads each quest ID's status.
  local stateDependents
  local function dependentsOf(questID)
    if not stateDependents then
      stateDependents = {}
      for _, quest in ipairs(routeableQuests) do
        for _, inputID in ipairs(provider:StateInputIDs(quest.id)) do
          local list = stateDependents[inputID]
          if not list then
            list = {}
            stateDependents[inputID] = list
          end
          list[#list + 1] = quest.id
        end
      end
    end
    return stateDependents[questID] or {}
  end

  -- Returns the cache key, the key of the non-quest inputs, and the active
  -- and completed quest ID sets.
  local function availabilityStateKey(state)
    local function ids(values)
      local result, set = {}, {}
      for key, value in pairs(type(values) == "table" and values or {}) do
        if value == true or value == 1 or type(value) == "table" then
          local id = tonumber(key)
          if id then
            result[#result + 1] = id
            set[id] = true
          end
        end
      end
      table.sort(result)
      for index, id in ipairs(result) do result[index] = tostring(id) end
      return table.concat(result, ","), set
    end
    local function numericValues(values)
      local result = {}
      for key, value in pairs(type(values) == "table" and values or {}) do
        if tonumber(key) and tonumber(value) then
          result[#result + 1] = tostring(tonumber(key)) .. ":" .. tostring(tonumber(value))
        end
      end
      table.sort(result)
      return table.concat(result, ",")
    end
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
          tostring(name), tostring(profession.skillLine or ""),
          tostring(profession.skill or profession.value or ""),
          tostring(profession.maxSkill or profession.maxValue or ""),
        }, ":")
      elseif tonumber(profession) then
        skillStates[#skillStates + 1] = tostring(name) .. ":" .. tostring(profession)
      end
    end
    table.sort(skillStates)
    local activeKey, activeSet = ids(state.activeQuests)
    local completedKey, completedSet = ids(state.completedQuests)
    local spellsKey = ids(state.knownSpells)
    local recipesKey = ids(state.knownRecipes)
    local contextKey = table.concat({
      tostring(state.level),
      tostring(state.faction),
      tostring(state.classMask),
      tostring(state.raceMask),
      table.concat(skillStates, ","),
      spellsKey,
      recipesKey,
      numericValues(state.reputation),
    }, "|")
    return table.concat({
      contextKey,
      activeKey,
      completedKey,
    }, "|"), contextKey, activeSet, completedSet
  end

  local function addRequiredStopKey(stop, routeKey)
    if type(routeKey) ~= "string" then return end
    stop.requiredStopKeys = stop.requiredStopKeys or {}
    for _, key in ipairs(stop.requiredStopKeys) do
      if key == routeKey then return end
    end
    stop.requiredStopKeys[#stop.requiredStopKeys + 1] = routeKey
  end
  local function addChildQuestPrerequisites(stops)
    for _, stop in ipairs(stops or {}) do
      local parentQuestID = tonumber(stop.questID)
      if parentQuestID and (stop.kind == "objective" or stop.kind == "turnin") then
        for _, childQuestID in ipairs(Discovery.RequiredChildQuestIDs(
            provider, provider:GetQuest(parentQuestID))) do
          local childState = lookup(goalState.completedQuests, childQuestID)
          local childCompleted = childState == true or childState == 1
            or type(childState) == "table"
          if not childCompleted then
            addRequiredStopKey(stop, "quest-turnin:" .. tostring(childQuestID))
          end
        end
      end
    end
  end
  addChildQuestPrerequisites(routeStops)
  for _, stops in pairs(preparedStops) do
    addChildQuestPrerequisites(stops)
  end

  -- A discovered quest whose stops need a route key that no stop provides, or
  -- that only a dependency cycle provides, can never finish and would dead-end
  -- the search. A static reachability pass finds both without searching.
  local unplannable, unplannableQuests = {}, {}
  local reachable = Discovery.ReachableRouteKeys(routeStops, preparedStops)
  for questID, stops in pairs(preparedStops) do
    local blockedKey
    for _, stop in ipairs(stops) do
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        if not reachable[key] then blockedKey = key break end
      end
      if blockedKey then break end
    end
    if blockedKey then
      preparedStops[questID] = nil
      unmappedByQuest[questID] = true
      unplannable[#unplannable + 1] = ("#%d (needs %s)"):format(questID, blockedKey)
      local first = stops[1]
      unplannableQuests[#unplannableQuests + 1] = {
        questID = questID,
        questTitle = type(first) == "table" and first.questTitle or nil,
        blockedKey = blockedKey,
      }
    end
  end
  table.sort(unplannableQuests, function(a, b) return a.questID < b.questID end)
  if #unplannable > 0 then
    table.sort(unplannable)
    local message = ("Quests excluded before planning because a required task cannot be planned: %s.")
      :format(table.concat(unplannable, ", "))
    warning = warning and (warning .. " " .. message) or message
  end

  local conditionalStops = {}
  for questID, stops in pairs(preparedStops) do
    for _, stop in ipairs(stops) do
      local conditional = {}
      for key, value in pairs(stop) do conditional[key] = value end
      conditional.conditional = true
      conditional.conditionalAvailabilityQuestID = questID
      conditionalStops[#conditionalStops + 1] = conditional
    end
  end
  table.sort(conditionalStops, function(first, second)
    return tostring(first.routeKey or "") < tostring(second.routeKey or "")
  end)

  local function createDiscoverStops(baseState, baseAvailability)
    local remainingStops = {}
    for questID, stops in pairs(preparedStops) do
      remainingStops[questID] = stops
    end
    local availabilityCache = {
      [availabilityStateKey(baseState or goalState)] = baseAvailability or initialSnapshot,
    }
    local incremental = type(provider.EvaluateQuestIDs) == "function"
      and type(provider.StateInputIDs) == "function"
    -- The last full or incremental evaluation and the inputs it used.
    local base
    local function changedIDs(previous, current, into)
      for id in pairs(previous) do
        if not current[id] then into[id] = true end
      end
      for id in pairs(current) do
        if not previous[id] then into[id] = true end
      end
    end
    local function evaluateIncrementally(state, contextKey, activeSet, completedSet)
      if not base or base.contextKey ~= contextKey
        or not rawequal(base.knownSpells, state.knownSpells)
        or not rawequal(base.knownRecipes, state.knownRecipes)
        or not rawequal(base.reputation, state.reputation) then
        return nil
      end
      local changed = {}
      changedIDs(base.activeSet, activeSet, changed)
      changedIDs(base.completedSet, completedSet, changed)
      local levelIDs = discoveryIDsAtLevel(state.level)
      local affected, seen = {}, {}
      for id in pairs(changed) do
        for _, questID in ipairs(dependentsOf(id) or {}) do
          if not seen[questID] and base.available[questID] ~= nil then
            seen[questID] = true
            affected[#affected + 1] = questID
          end
        end
      end
      local evaluated = provider:EvaluateQuestIDs(state, affected, {
        allowRepeatableQuestIDs = requiredChildQuestIDs,
      })
      local available = {}
      for questID, value in pairs(base.available) do available[questID] = value end
      for _, questID in ipairs(affected) do
        available[questID] = evaluated.available[questID] == true
      end
      local questIDs = {}
      for _, questID in ipairs(levelIDs) do
        if available[questID] then questIDs[#questIDs + 1] = questID end
      end
      return { questIDs = questIDs, available = available }
    end
    return function(state)
      local key, contextKey, activeSet, completedSet = availabilityStateKey(state)
      local availability = availabilityCache[key]
      if not availability then
        local evaluateIDs = provider.EvaluateQuestIDs
        local ok, evaluated
        if incremental then
          ok, evaluated = pcall(evaluateIncrementally, state, contextKey,
            activeSet, completedSet)
        end
        if not ok or not evaluated then
          if type(evaluateIDs) == "function" then
            ok, evaluated = pcall(evaluateIDs, provider, state,
              discoveryIDsAtLevel(state.level), {
                allowRepeatableQuestIDs = requiredChildQuestIDs,
              })
          else
            ok, evaluated = pcall(provider.Evaluate, provider, state, {
              allowRepeatableQuestIDs = requiredChildQuestIDs,
            })
          end
        end
        if not ok or type(evaluated) ~= "table" then
          return nil, nil, "Could not evaluate projected Questie availability: "
            .. tostring(evaluated)
        end
        if incremental then
          local levelAvailable = {}
          for _, questID in ipairs(discoveryIDsAtLevel(state.level)) do
            levelAvailable[questID] = evaluated.available[questID] == true
          end
          base = {
            contextKey = contextKey,
            activeSet = activeSet,
            completedSet = completedSet,
            knownSpells = state.knownSpells,
            knownRecipes = state.knownRecipes,
            reputation = state.reputation,
            available = levelAvailable,
          }
        end
        availability = compactAvailability(evaluated)
        availabilityCache[key] = availability
      end
      local stops = {}
      for _, questID in ipairs(availability.questIDs or {}) do
        local prepared = remainingStops[questID]
        if prepared then
          for _, stop in ipairs(prepared) do stops[#stops + 1] = stop end
          remainingStops[questID] = nil
        end
      end
      return stops, availability
    end
  end

  return {
    initialAvailability = initialSnapshot,
    initialWarning = warning,
    affectedQuestIDs = dependentsOf,
    evaluateQuestIDs = function(state, ids)
      return provider:EvaluateQuestIDs(state, ids, {
        allowRepeatableQuestIDs = requiredChildQuestIDs,
      })
    end,
    requiredChildQuestIDs = requiredChildQuestIDs,
    createDiscoverStops = createDiscoverStops,
    discoverStops = createDiscoverStops(),
    conditionalStops = conditionalStops,
    recoveryStops = conditionalStops,
    unmappedByQuest = unmappedByQuest,
    unplannableQuests = unplannableQuests,
    relevantQuestIDs = relevantQuestIDs,
    includeAllNewQuests = includeAllNewQuests,
  }
end
