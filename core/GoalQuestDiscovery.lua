local _, ToDo = ...

local Discovery = {}
ToDo.GoalQuestDiscovery = Discovery

local function Number(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

function Discovery.RelevantQuestIDs(goalPlan, goalState,
  initialAvailability, provider, includeAllNewQuestsForAllTasks)
  local relevantQuestIDs, pendingQuestIDs = {}, {}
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
    end
    for _, predecessorID in ipairs(chainPredecessors[questID] or {}) do
      addRelevantQuest(predecessorID)
    end
  end
  return relevantQuestIDs, includeAllNewQuests
end

-- Keep eligibility and discovered-starter caches local to a single goal search.
function Discovery.ForBuild(routeStops, goalState, goalPlan, provider, initialAvailability,
    planningMaxQuestLevel, includeAllNewQuestsForAllTasks, sources)
  local relevantQuestIDs, includeAllNewQuests =
    Discovery.RelevantQuestIDs(
      goalPlan, goalState, initialAvailability, provider,
      includeAllNewQuestsForAllTasks)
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
  local knownQuestIDs = {}
  for _, stop in ipairs(routeStops or {}) do
    local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
    local questLevel = tonumber(stop.questLevel)
    if questID then knownQuestIDs[questID] = true end
    if questID and Number(questLevel) and questLevel == math.floor(questLevel)
      and questLevel >= 0 and questLevel <= 60 then
      routeQuestLevels[questID] = questLevel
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
    questIDs = provider:EvaluatePotential(goalState).questIDs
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
        or tonumber(type(quest) == "table" and (quest.questLevel or quest.level))
      local withinWindow = ToDo.RouteConstraints.WithinPlanningWindow(questLevel, planningMaxQuestLevel)
      if withinWindow == nil then
        missingWindowQuestLevels[questID] = true
      elseif withinWindow then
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

  local preparedStops, warning = {}, nil
  if #prepareIDs > 0 then
    table.sort(prepareIDs)
    local availableStops, collectWarning = sources.collectStarters(goalState, prepareIDs)
    if type(availableStops) ~= "table" then
      return nil, collectWarning or "Questie could not prepare future quest starters."
    end
    warning = collectWarning
    if #availableStops > 0 then
      local plannedStops, _, stageWarning = sources.attachFutureStages(availableStops)
      if type(plannedStops) ~= "table" then
        return nil, stageWarning or "Could not prepare future quest objectives and hand-ins."
      end
      if stageWarning then warning = warning and (warning .. " " .. stageWarning) or stageWarning end
      local filtered, excluded, filterError =
        ToDo.GoalPlanner.FilterStopsByPlanningHorizon(plannedStops, goalPlan, goalState)
      if not filtered then return nil, filterError end
      for _, row in ipairs(excluded or {}) do
        local questID = tonumber(row.stop.questID)
        if questID and row.reason == "The quest level is unavailable for the planning window." then
          missingWindowQuestLevels[questID] = true
        end
      end
      local dungeonEntries = {}
      for _, stop in ipairs(filtered) do
        if stop.kind == "dungeonEntry" and stop.routeKey then
          dungeonEntries[stop.routeKey] = stop
        end
      end
      for _, stop in ipairs(filtered) do
        local questID = tonumber(stop.questID)
        if questID then
          if stop.kind == "availableQuest" then stop.goalAvailabilityQuestID = questID end
          local bucket = preparedStops[questID] or {}
          preparedStops[questID] = bucket
          -- A shared dungeon entrance must be present even if its owning quest is locked.
          for _, key in ipairs(stop.requiredStopKeys or {}) do
            local entrance = dungeonEntries[key]
            if entrance and tonumber(entrance.questID) ~= questID and not bucket[key] then
              bucket[key] = true
              bucket[#bucket + 1] = entrance
            end
          end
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

  local function availabilityStateKey(state)
    local function ids(values)
      local result = {}
      for key, value in pairs(type(values) == "table" and values or {}) do
        if value == true or value == 1 or type(value) == "table" then
          local id = tonumber(key)
          if id then result[#result + 1] = id end
        end
      end
      table.sort(result)
      for index, id in ipairs(result) do result[index] = tostring(id) end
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
          tostring(name), tostring(profession.skill or profession.value or ""),
          tostring(profession.maxSkill or profession.maxValue or ""),
        }, ":")
      end
    end
    table.sort(skillStates)
    return table.concat({
      tostring(state.level),
      tostring(state.faction),
      tostring(state.classMask),
      tostring(state.raceMask),
      ids(state.activeQuests),
      ids(state.completedQuests),
      table.concat(skillStates, ","),
    }, "|")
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

  local function createDiscoverStops()
    local remainingStops = {}
    for questID, stops in pairs(preparedStops) do
      remainingStops[questID] = stops
    end
    local availabilityCache = {
      [availabilityStateKey(goalState)] = initialSnapshot,
    }
    return function(state)
      local key = availabilityStateKey(state)
      local availability = availabilityCache[key]
      if not availability then
        local evaluateIDs = provider.EvaluateQuestIDs
        local ok, evaluated
        if type(evaluateIDs) == "function" then
          ok, evaluated = pcall(evaluateIDs, provider, state, discoveryIDsAtLevel(state.level))
        else
          ok, evaluated = pcall(provider.Evaluate, provider, state)
        end
        if not ok or type(evaluated) ~= "table" then
          return nil, nil, "Could not evaluate projected Questie availability: "
            .. tostring(evaluated)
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
    createDiscoverStops = createDiscoverStops,
    discoverStops = createDiscoverStops(),
    conditionalStops = conditionalStops,
    relevantQuestIDs = relevantQuestIDs,
    includeAllNewQuests = includeAllNewQuests,
  }
end
