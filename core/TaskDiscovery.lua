local _, ToDo = ...

local Discovery = {}
ToDo.TaskDiscovery = Discovery
local QuestObjectiveRules = ToDo.QuestObjectiveRules

local GOAL_FILTER_IDS = {
  "quests",
  "turnIns",
  "availableQuests",
  "availableQuestNPC",
  "availableQuestMobDrops",
  "availableQuestOther",
  "bookQuests",
  "pvpQuests",
  "includeDungeons",
  "classSkills",
  "flightPathsUndiscovered",
}

local function normalizeGoalFilters(overrides)
  if overrides ~= nil and type(overrides) ~= "table" then
    return nil, "Goal filters must be a table."
  end
  local accepted = {}
  for _, id in ipairs(GOAL_FILTER_IDS) do accepted[id] = true end
  for id, enabled in pairs(overrides or {}) do
    if not accepted[id] or type(enabled) ~= "boolean" then
      return nil, "Goal filters must contain known IDs with boolean values."
    end
  end

  local filters = {}
  for _, id in ipairs(GOAL_FILTER_IDS) do
    local override = overrides and overrides[id]
    if type(override) == "boolean" then
      filters[id] = override
    else
      filters[id] = true
    end
  end
  return filters
end

local function lookup(values, id)
  if type(values) ~= "table" then return nil end
  local value = values[id]
  if value == nil then value = values[tostring(id)] end
  return value
end

local function locationSummaries(records)
  local result = {}
  for _, record in ipairs(type(records) == "table" and records or {}) do
    if type(record) == "table" then
      local name = record.name or record.title or record.label
      local mapID = tonumber(record.mapID or record.zone)
      local x, y = tonumber(record.x or record.mx), tonumber(record.y or record.my)
      if (type(name) == "string" and name ~= "") or (mapID and x and y) then
        result[#result + 1] = {
          name = type(name) == "string" and name ~= "" and name or "Unknown location",
          mapID = mapID,
          x = x,
          y = y,
        }
      end
    end
  end
  return result
end

local function normalizeGoalIDs(goalIDs)
  if goalIDs == nil then return nil end
  if type(goalIDs) ~= "table" then
    return nil, "Goal IDs must be an array."
  end
  local selected = {}
  for _, goalID in ipairs(goalIDs) do
    if type(goalID) ~= "string" or goalID == "" then
      return nil, "Goal IDs must contain non-empty strings."
    end
    selected[goalID] = true
  end
  return selected
end

local function readQuestGoals(sources, filters)
  if type(sources.captureProjection) ~= "function" then
    return nil, "Quest availability state capture is unavailable."
  end
  local provider, playerState, availability, captureError = sources.captureProjection()
  if type(provider) ~= "table" or type(playerState) ~= "table"
    or type(availability) ~= "table" or type(availability.available) ~= "table" then
    return nil, captureError or "Could not capture current quest availability."
  end
  if type(sources.getQuestGoals) ~= "function" then
    return nil, "Quest goal discovery and filtering are unavailable."
  end
  local goals, metadata = sources.getQuestGoals(provider, playerState, filters)
  if type(goals) ~= "table" or type(metadata) ~= "table" then
    return nil, type(metadata) == "string" and metadata
      or "Could not discover and filter quest goals."
  end
  local warnings = {}
  local unclassified = (metadata.unclassifiedDungeons or 0)
    + (metadata.unclassifiedPvP or 0)
    + (metadata.unclassifiedStarters or 0)
    + (metadata.unclassifiedBookQuests or 0)
  if unclassified > 0 then
    warnings[1] = string.format(
      "%d quest goals were omitted because a requested source filter could not be verified.",
      unclassified)
  end
  return { goals = goals, player = playerState, available = availability.available,
    warnings = warnings }
end

local function readOptionalRows(read, warnings, unavailable, unreadable)
  local rows, warning
  if type(read) == "function" then
    rows, warning = read()
  else
    warning = unavailable
  end
  if type(rows) ~= "table" then
    warnings[#warnings + 1] = warning or unreadable
    return {}
  end
  if warning then warnings[#warnings + 1] = warning end
  return rows
end

local function appendOtherSources(result, sources, filters, warnings, includeActions)
  local category = includeActions and "tasks" or "goals"
  if filters.classSkills then
    local tasks = readOptionalRows(sources.getSkillTasks, warnings,
      "ToDo Tracker's class-skill task catalog is unavailable.",
      "Could not read class-skill " .. category .. ".")
    for _, task in ipairs(tasks) do
      local spellID = tonumber(task.spellID)
      if spellID then
        result[#result + 1] = {
          id = "skill:" .. tostring(spellID),
          kind = "classSkill",
          title = task.questTitle or task.objectiveText or "Class skill",
          status = "available",
          selectable = true,
          details = task.details,
          action = includeActions and task or nil,
        }
      end
    end
  end
  if filters.flightPathsUndiscovered then
    local rows = readOptionalRows(sources.getFlightPaths, warnings,
      "ToDo Tracker flight-path state is unavailable.",
      "Could not read flight-path " .. category .. ".")
    for _, row in ipairs(rows) do
      local id = tonumber(row.id or row.nodeID)
      if row.status == "notDiscovered" and id then
        local resolved = row.taskLevel ~= nil
        result[#result + 1] = {
          id = "flight:" .. tostring(id),
          kind = "flightPath",
          title = "Discover flight path: " .. tostring(row.name or row.location),
          status = resolved and "available" or "unmapped",
          selectable = resolved,
          details = {
            name = row.name,
            location = row.location,
            locations = row.locations,
            taskLevel = row.taskLevel,
            taskLevelError = row.taskLevelError,
          },
          action = includeActions and {
            kind = "flightPath",
            flightPathID = id,
            questTitle = row.name or row.location,
            taskLevel = row.taskLevel,
          } or nil,
        }
      end
    end
  end
end

local function sortByTitle(rows)
  table.sort(rows, function(first, second)
    if first.title == second.title then return first.id < second.id end
    return first.title:lower() < second.title:lower()
  end)
end

local function buildGoalSnapshot(sources, filters, snapshot)
  local goals = {}
  for _, goal in ipairs(snapshot.goals) do
    local questID = tonumber(goal.questID or goal.id)
    local completed = questID and lookup(snapshot.player.completedQuests, questID) == true
    if questID and not completed then
      local record = type(goal.record) == "table" and goal.record or {}
      local id = "quest:" .. tostring(questID)
      local currentlyAvailable = goal.active == true
        or lookup(snapshot.available, questID) == true
      local status = goal.blacklisted == true and "blacklisted"
        or goal.active and (goal.turnIn and "readyToTurnIn" or "active")
        or currentlyAvailable and "available" or "notCurrentlyAvailable"
      goals[#goals + 1] = {
        id = id,
        kind = "quest",
        title = goal.title or record.name or ("Quest #" .. tostring(questID)),
        status = status,
        selectable = goal.blacklisted ~= true,
        details = {
          questID = questID,
          questLevel = tonumber(record.level or record.questLevel),
          isEliteQuest = goal.isEliteQuest,
          requiredPlayerLevel = tonumber(record.requiredLevel),
          sourceCategories = goal.sourceCategories,
        },
      }
    end
  end

  appendOtherSources(goals, sources, filters, snapshot.warnings, false)
  sortByTitle(goals)
  return { goals = goals, filters = filters, warnings = snapshot.warnings }
end

function Discovery.GetAvailableGoals(sources, filterOverrides)
  local filters, filterError = normalizeGoalFilters(filterOverrides)
  if not filters then return nil, filterError end
  local snapshot, readError = readQuestGoals(sources, filters)
  if not snapshot then return nil, readError end
  return buildGoalSnapshot(sources, filters, snapshot)
end

function Discovery.GetAvailableTasks(sources, filterOverrides, goalIDs)
  local filters, filterError = normalizeGoalFilters(filterOverrides)
  if not filters then return nil, filterError end
  local selectedGoalIDs, goalIDError = normalizeGoalIDs(goalIDs)
  if goalIDError then return nil, goalIDError end

  local snapshot, readError = readQuestGoals(sources, filters)
  if not snapshot then return nil, readError end
  local playerState = snapshot.player
  local tasks, objectiveTasks = {}, {}
  local currentGoals, currentGoalByID = {}, {}
  for _, goal in ipairs(snapshot.goals) do
    local questID = tonumber(goal.questID or goal.id)
    local completed = questID and lookup(playerState.completedQuests, questID) == true
    if questID and not completed
      and (goal.active == true or lookup(snapshot.available, questID) == true) then
      currentGoals[#currentGoals + 1] = goal
      currentGoalByID[questID] = goal
    end
  end

  if type(sources.reconcileQuestGoals) ~= "function" then
    return nil, "Quest task reconciliation is unavailable."
  end
  local reconciled, reconcileError = sources.reconcileQuestGoals(currentGoals)
  if type(reconciled) ~= "table" then
    return nil, reconcileError or "Could not reconcile currently available quests."
  end

  for _, quest in ipairs(reconciled) do
    local questID = quest.questID
    local goal = currentGoalByID[questID]
    local isEliteQuest = type(goal) == "table" and goal.isEliteQuest == true
    local record = type(quest.plan) == "table" and quest.plan or {}
    local questObjectives, seenObjectives, questActions = {}, {}, {}
    for _, objective in ipairs(type(record.goals) == "table" and record.goals or {}) do
      if type(objective) == "table" then
        local objectiveID = tonumber(objective.objectiveIndex)
        local required = tonumber(objective.count) or 1
        if objectiveID and objectiveID > 0 and objectiveID == math.floor(objectiveID)
          and required > 0 and not seenObjectives[objectiveID] then
          seenObjectives[objectiveID] = true
          local progress = lookup(lookup(playerState.questObjectives, questID), objectiveID)
          local current = type(progress) == "table"
            and (tonumber(progress.current or progress.numFulfilled) or 0) or 0
          local itemID = objective.kind == "item"
            and tonumber(objective.itemID or objective.id) or nil
          if itemID then
            current = tonumber(lookup(playerState.bagItems, itemID)) or current
          end
          local task = {
            kind = "objective",
            questID = questID,
            questTitle = quest.title,
            questObjectiveIndex = objectiveID,
            objectiveCurrent = current,
            objectiveRequired = required,
            objectiveText = objective.label or ("Objective " .. tostring(objectiveID)),
            objectiveItemID = itemID,
            inventoryTracked = itemID ~= nil,
            isEliteQuest = isEliteQuest,
          }
          task.enemyDetails = objective.kind == "item"
            and type(QuestObjectiveRules) == "table"
            and QuestObjectiveRules.ItemMobDetails(objective.itemSources) or nil
          task.title = task.questTitle .. ": " .. task.objectiveText
            .. (task.enemyDetails and (" - " .. task.enemyDetails) or "")
          objectiveTasks[#objectiveTasks + 1] = task
          questActions[#questActions + 1] = task
          questObjectives[#questObjectives + 1] = {
            objectiveIndex = objectiveID,
            text = task.objectiveText,
            current = current,
            required = required,
          }
        end
      end
    end

    local blacklisted = quest.selectable == false
    local questLevel = tonumber(type(goal) == "table" and goal.record
      and (goal.record.level or goal.record.questLevel))
    local requiredLevel = tonumber(type(goal) == "table" and goal.record
      and goal.record.requiredLevel)
    local locations = type(quest.locations) == "table" and quest.locations or {}
    local details = {
      questID = questID,
      questLevel = questLevel,
      isEliteQuest = isEliteQuest,
      requiredPlayerLevel = requiredLevel,
      objectives = questObjectives,
      starts = locationSummaries(locations.starts),
      turnIns = locationSummaries(locations.turnIns),
      prerequisites = quest.prerequisites,
    }

    if goal and goal.active then
      if goal.turnIn then
        tasks[#tasks + 1] = {
          id = "quest:" .. tostring(questID) .. ":turnin",
          kind = "turnin",
          title = "Turn in: " .. quest.title,
          questTitle = quest.title,
          questID = questID,
          status = blacklisted and "blacklisted" or "available",
          selectable = not blacklisted,
          details = details,
          action = {
            kind = "turnin",
            questID = questID,
            questTitle = quest.title,
            isEliteQuest = isEliteQuest,
          },
        }
      else
        for _, task in ipairs(questActions) do
          local progress = lookup(lookup(playerState.questObjectives, questID),
            task.questObjectiveIndex)
          local completed = type(progress) == "table"
            and (progress.complete == true
              or (tonumber(progress.current or progress.numFulfilled) or 0)
                >= task.objectiveRequired)
          if not completed then
            tasks[#tasks + 1] = {
              id = "quest:" .. tostring(questID) .. ":objective:"
                .. tostring(task.questObjectiveIndex),
              kind = "objective",
              title = task.title,
              questTitle = task.questTitle,
              questID = questID,
              status = blacklisted and "blacklisted" or "available",
              selectable = not blacklisted,
              details = details,
              action = task,
            }
          end
        end
      end
    elseif goal then
      tasks[#tasks + 1] = {
        id = "quest:" .. tostring(questID) .. ":accept",
        kind = "availableQuest",
        title = "Accept: " .. quest.title,
        questTitle = quest.title,
        questID = questID,
        status = blacklisted and "blacklisted" or "available",
        selectable = not blacklisted,
        details = details,
        action = {
          kind = "availableQuest",
          questID = questID,
          questTitle = quest.title,
          requiredPlayerLevel = requiredLevel,
          quest = { title = quest.title },
          isEliteQuest = isEliteQuest,
        },
      }
    end
  end

  local objectiveCatalog = ToDo.TaskActionSimulator.BuildObjectiveCatalog(objectiveTasks)
  for _, quest in ipairs(reconciled) do
    local plan = quest.plan
    local turnIns = type(quest.locations) == "table" and quest.locations.turnIns
    if type(plan) == "table" and type(plan.goals) == "table"
      and next(plan.goals) == nil
      and type(turnIns) == "table" and #turnIns > 0 then
      -- A known objective-free quest with a hand-in is ready as soon as accepted.
      objectiveCatalog[quest.questID] = {}
    end
  end
  appendOtherSources(tasks, sources, filters, snapshot.warnings, true)

  local selectedTasks = {}
  for _, task in ipairs(tasks) do
    if task.questID then
      task.objectiveID = "quest:" .. tostring(task.questID)
    elseif task.kind == "classSkill" or task.kind == "flightPath" then
      task.objectiveID = task.id
    end
    if not selectedGoalIDs or not task.objectiveID
      or selectedGoalIDs[task.objectiveID] then
      selectedTasks[#selectedTasks + 1] = task
    end
  end
  tasks = selectedTasks

  sortByTitle(tasks)
  return {
    tasks = tasks,
    filters = filters,
    warnings = snapshot.warnings,
    objectiveCatalog = objectiveCatalog,
  }
end

function Discovery.GetAvailableObjectives(sources, goalIDs, filterOverrides)
  local selected, goalIDError = normalizeGoalIDs(goalIDs)
  if not selected then return nil, goalIDError or "Goal IDs are required." end
  local filters, filterError = normalizeGoalFilters(filterOverrides)
  if not filters then return nil, filterError end
  local snapshot, readError = readQuestGoals(sources, filters)
  if not snapshot then return nil, readError end
  local goalSnapshot = buildGoalSnapshot(sources, filters, snapshot)

  local goalByID = {}
  for _, goal in ipairs(goalSnapshot.goals) do
    if selected[goal.id] then goalByID[goal.id] = goal end
  end
  for goalID in pairs(selected) do
    if not goalByID[goalID] then
      return nil, "A selected goal is no longer available with the current filters."
    end
  end
  local selectedQuestIDs, questGoals = {}, {}
  local selectedObjectives = {}
  for goalID, goal in pairs(goalByID) do
    if goal.kind == "quest" then
      local questID = tonumber(goal.details and goal.details.questID)
      if questID then selectedQuestIDs[questID] = true end
    else
      selectedObjectives[#selectedObjectives + 1] = {
        id = goalID,
        goalID = goalID,
        kind = goal.kind,
        title = goal.title,
        status = goal.status,
        selectable = goal.selectable,
        details = goal.details,
      }
    end
  end

  if next(selectedQuestIDs) then
    for _, goal in ipairs(snapshot.goals) do
      local questID = tonumber(goal.questID or goal.id)
      if questID and selectedQuestIDs[questID] then
        questGoals[#questGoals + 1] = goal
      end
    end
    if type(sources.reconcileQuestGoals) ~= "function" then
      return nil, "Quest objective reconciler is not initialized."
    end
    local reconciled, reconcileError = sources.reconcileQuestGoals(questGoals)
    if type(reconciled) ~= "table" then
      return nil, reconcileError or "Could not derive quest objectives."
    end
    for _, quest in ipairs(reconciled) do
      local goalID = "quest:" .. tostring(quest.questID)
      local goal = goalByID[goalID]
      local objectiveSummaries = {}
      for _, objective in ipairs(type(quest.objectives) == "table"
        and quest.objectives or {}) do
        if type(objective) == "table" then
          local summary = {}
          for _, field in ipairs({
            "index", "objectiveIndex", "kind", "label", "text",
            "count", "required", "current",
          }) do
            local value = objective[field]
            local valueType = type(value)
            if valueType == "string" or valueType == "number"
              or valueType == "boolean" then
              summary[field] = value
            end
          end
          if next(summary) then objectiveSummaries[#objectiveSummaries + 1] = summary end
        end
      end
      selectedObjectives[#selectedObjectives + 1] = {
        id = goalID,
        goalID = goalID,
        kind = "quest",
        title = goal and goal.title or quest.title,
        status = goal and goal.status or "available",
        selectable = goal and goal.selectable ~= false
          and quest.selectable ~= false,
        details = {
          questID = quest.questID,
          prerequisites = quest.prerequisites,
          objectives = objectiveSummaries,
        },
      }
    end
  end
  table.sort(selectedObjectives, function(first, second)
    return first.id < second.id
  end)
  return {
    objectives = selectedObjectives,
    filters = goalSnapshot.filters,
    warnings = goalSnapshot.warnings,
  }
end
