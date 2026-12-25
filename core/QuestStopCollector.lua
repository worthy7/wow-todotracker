local _, ToDo = ...

local type, tonumber, tostring = type, tonumber, tostring
local pairs, ipairs, pcall = pairs, ipairs, pcall
local math, string, table = math, string, table
local Collector = {}
ToDo.QuestStopCollector = Collector
local QuestObjectiveRules = ToDo.QuestObjectiveRules

local function Number(value)
  return type(value) == "number" and value - value == 0
end

local function QuestStartPointsFromPlan(plan, sources)
  local points, seen = {}, {}
  if type(plan) ~= "table" or type(sources) ~= "table" then return points end
  for _, record in ipairs(type(plan.starts) == "table" and plan.starts or {}) do
    local label = type(record.name) == "string" and record.name or "Quest start"
    for _, candidate in ipairs(record.positions or record.points or {}) do
      local point
      if type(sources.candidatePoint) == "function" then
        point = sources.candidatePoint(candidate, label)
      else
        point = candidate
      end
      if type(point) == "table" and Number(tonumber(point.c))
        and Number(tonumber(point.x)) and Number(tonumber(point.y)) then
        local key = tostring(point.c) .. ":" .. tostring(point.x)
          .. ":" .. tostring(point.y)
        if not seen[key] then
          seen[key] = true
          points[#points + 1] = point
        end
      end
    end
  end
  return points
end

local function AddUnmapped(rows, source, title, reason, task)
  rows[#rows + 1] = {
    source = source,
    title = type(title) == "string" and title ~= "" and title or "Unlabeled task",
    reason = type(reason) == "string" and reason ~= "" and reason or "No location was resolved.",
    task = type(task) == "table" and task or nil,
  }
end

Collector.AddUnmapped = AddUnmapped

local function FindItemObjectiveIndex(goal, objectives, getItemName)
  local itemName = type(goal) == "table" and goal.record and goal.record.name
  if type(itemName) ~= "string" or itemName == "" then
    itemName = type(goal) == "table" and goal.label
    if type(itemName) == "string" then
      itemName = itemName:gsub("^%s*%d+%s*[xX×]%s*", "")
    end
  end
  if (type(itemName) ~= "string" or itemName == "")
    and getItemName then
    local ok, name = pcall(getItemName, goal and goal.id)
    if ok then itemName = name end
  end
  local itemLabel = QuestObjectiveRules.NormalizeLabel(itemName)
  if #itemLabel < 3 then return end
  local found
  for index, objective in ipairs(objectives) do
    local text = QuestObjectiveRules.NormalizeLabel(objective.text)
    if text:find(itemLabel, 1, true) then
      if found then return end
      found = index
    end
  end
  return found
end

local function GoalTypeMatchesObjective(goal, objective)
  if type(goal) ~= "table" or type(objective) ~= "table" then return false end
  local kind = QuestObjectiveRules.NormalizeLabel(objective.kind)
  if kind == "" then return true end
  if goal.kind == "npc" then
    return kind == "monster" or kind == "npc" or kind == "kill" or kind == "killcredit"
  elseif goal.kind == "item" then
    return kind == "item"
  elseif goal.kind == "object" then
    return kind == "object" or kind == "gameobject"
  elseif goal.kind == "spell" then
    return kind == "spell" or kind == "object"
  elseif goal.kind == "event" then
    return kind == "event" or kind == "object"
  elseif goal.kind == "reputation" then
    return kind == "reputation"
  end
  return false
end

local function GoalCountMatchesObjective(goal, objective)
  local count = type(goal) == "table" and tonumber(goal.count)
  local required = type(objective) == "table" and tonumber(objective.required)
  return not count or not required or count == required
end

-- Questie builds ObjectiveData in native quest-log row order and includes target IDs.
local function QuestieObjectiveMatchesGoal(goal, objectiveData)
  if type(goal) ~= "table" or type(objectiveData) ~= "table" then return false end
  local goalID = tonumber(goal.id)
  local objectiveType = type(objectiveData.Type) == "string" and objectiveData.Type:lower()
  if goal.kind == "npc" then
    if objectiveType == "monster" then return goalID ~= nil and goalID == tonumber(objectiveData.Id) end
    if objectiveType ~= "killcredit" or not goalID then return false end
    if goalID == tonumber(objectiveData.RootId) then return true end
    for _, npcID in pairs(type(objectiveData.IdList) == "table" and objectiveData.IdList or {}) do
      if goalID == tonumber(npcID) then return true end
    end
    return false
  elseif goal.kind == "object" then
    return objectiveType == "object" and goalID ~= nil and goalID == tonumber(objectiveData.Id)
  elseif goal.kind == "item" then
    return objectiveType == "item" and goalID ~= nil and goalID == tonumber(objectiveData.Id)
  elseif goal.kind == "spell" then
    return objectiveType == "spell" and goalID ~= nil and goalID == tonumber(objectiveData.Id)
  elseif goal.kind == "event" then
    return objectiveType == "event"
  elseif goal.kind == "reputation" then
    return objectiveType == "reputation"
  end
  return false
end

local function NameMatchesObjective(name, objectiveText)
  local normalizedName = QuestObjectiveRules.NormalizeLabel(name)
  local normalizedText = QuestObjectiveRules.NormalizeLabel(objectiveText)
  if normalizedName == "" or normalizedText == "" then return false end
  if normalizedText:find(normalizedName, 1, true) then return true end

  local nameWords, textWords = {}, {}
  for word in normalizedName:gmatch("%S+") do nameWords[#nameWords + 1] = word end
  for word in normalizedText:gmatch("%S+") do textWords[#textWords + 1] = word end
  if #nameWords == 0 or #nameWords > #textWords then return false end
  local function wordMatches(expected, actual)
    if expected == actual or actual == expected .. "s" or actual == expected .. "es" then return true end
    if expected:sub(-1) == "y" and actual == expected:sub(1, -2) .. "ies" then return true end
    if expected:sub(-1) == "f" and actual == expected:sub(1, -2) .. "ves" then return true end
    if expected:sub(-2) == "fe" and actual == expected:sub(1, -3) .. "ves" then return true end
    return false
  end
  for start = 1, #textWords - #nameWords + 1 do
    local matches = true
    for offset, expected in ipairs(nameWords) do
      if not wordMatches(expected, textWords[start + offset - 1]) then
        matches = false
        break
      end
    end
    if matches then return true end
  end
  return false
end

local function GoalNameMatchesObjective(goal, objective)
  if not GoalTypeMatchesObjective(goal, objective) then return false end
  if type(goal.record) == "table" and NameMatchesObjective(goal.record.name, objective.text) then
    return true
  end
  local label = type(goal.label) == "string"
    and goal.label:gsub("^%s*%d+%s*[xX×]%s*", "") or nil
  return NameMatchesObjective(label, objective.text)
end

local function MatchQuestGoals(goals, objectives, initialMatches, questieObjectiveData, getItemName)
  local goalToObjective, objectiveToGoal = {}, {}
  if type(questieObjectiveData) == "table" then
    local byGoal, byObjective = {}, {}
    for objectiveIndex, objective in ipairs(objectives) do
      local rowIndex = type(objective) == "table" and tonumber(objective.index) or objectiveIndex
      local objectiveData = rowIndex and questieObjectiveData[rowIndex]
      if type(objectiveData) == "table" then
        for goalIndex, goal in ipairs(goals) do
          if type(goal) == "table" and GoalTypeMatchesObjective(goal, objective)
            and (tonumber(goal.objectiveIndex) == nil
              or tonumber(goal.objectiveIndex) == rowIndex)
            and QuestieObjectiveMatchesGoal(goal, objectiveData) then
            byGoal[goalIndex] = byGoal[goalIndex] or {}
            byGoal[goalIndex][#byGoal[goalIndex] + 1] = objectiveIndex
            byObjective[objectiveIndex] = byObjective[objectiveIndex] or {}
            byObjective[objectiveIndex][#byObjective[objectiveIndex] + 1] = goalIndex
          end
        end
      end
    end
    for goalIndex, candidates in pairs(byGoal) do
      if #candidates == 1 then
        local objectiveIndex = candidates[1]
        if #byObjective[objectiveIndex] == 1 then
          goalToObjective[goalIndex] = objectiveIndex
          objectiveToGoal[objectiveIndex] = goalIndex
        end
      end
    end
  end

  for goalIndex, objectiveIndex in pairs(type(initialMatches) == "table" and initialMatches or {}) do
    if type(goalIndex) == "number" and type(objectiveIndex) == "number"
      and goals[goalIndex] and objectives[objectiveIndex]
      and not goalToObjective[goalIndex] and not objectiveToGoal[objectiveIndex]
      and GoalTypeMatchesObjective(goals[goalIndex], objectives[objectiveIndex]) then
      goalToObjective[goalIndex] = objectiveIndex
      objectiveToGoal[objectiveIndex] = goalIndex
    end
  end

  for goalIndex, goal in ipairs(goals) do
    if not goalToObjective[goalIndex] and type(goal) == "table" and goal.kind == "item" then
      local objectiveIndex = FindItemObjectiveIndex(goal, objectives, getItemName)
      if objectiveIndex and not objectiveToGoal[objectiveIndex]
        and GoalTypeMatchesObjective(goal, objectives[objectiveIndex]) then
        goalToObjective[goalIndex] = objectiveIndex
        objectiveToGoal[objectiveIndex] = goalIndex
      end
    end
  end

  local function assignUniquePairs(predicate)
    local byGoal, byObjective = {}, {}
    for goalIndex, goal in ipairs(goals) do
      if not goalToObjective[goalIndex] then
        for objectiveIndex, objective in ipairs(objectives) do
          if not objectiveToGoal[objectiveIndex] and predicate(goal, objective) then
            byGoal[goalIndex] = byGoal[goalIndex] or {}
            byGoal[goalIndex][#byGoal[goalIndex] + 1] = objectiveIndex
            byObjective[objectiveIndex] = byObjective[objectiveIndex] or {}
            byObjective[objectiveIndex][#byObjective[objectiveIndex] + 1] = goalIndex
          end
        end
      end
    end
    for goalIndex, candidates in pairs(byGoal) do
      if #candidates == 1 then
        local objectiveIndex = candidates[1]
        if #byObjective[objectiveIndex] == 1 then
          goalToObjective[goalIndex] = objectiveIndex
          objectiveToGoal[objectiveIndex] = goalIndex
        end
      end
    end
  end

  assignUniquePairs(GoalNameMatchesObjective)
  assignUniquePairs(function(goal, objective)
    local kind = type(objective) == "table" and QuestObjectiveRules.NormalizeLabel(objective.kind)
    return kind ~= "" and GoalTypeMatchesObjective(goal, objective)
      and GoalCountMatchesObjective(goal, objective)
  end)

  local pendingGoals, pendingObjectives, pendingKind = {}, {}, nil
  local homogeneousGoals, homogeneousObjectives = true, true
  for goalIndex, goal in ipairs(goals) do
    if not goalToObjective[goalIndex] then
      if type(goal) ~= "table" or not ({ npc = true, item = true, object = true })[goal.kind]
        or pendingKind and pendingKind ~= goal.kind then
        homogeneousGoals = false
        break
      end
      pendingKind = goal.kind
      pendingGoals[#pendingGoals + 1] = goalIndex
    end
  end
  if homogeneousGoals and pendingKind then
    for objectiveIndex, objective in ipairs(objectives) do
      if not objectiveToGoal[objectiveIndex] then
        local kind = type(objective) == "table" and QuestObjectiveRules.NormalizeLabel(objective.kind)
        if kind == "" or not GoalTypeMatchesObjective({ kind = pendingKind }, objective) then
          homogeneousObjectives = false
          break
        end
        pendingObjectives[#pendingObjectives + 1] = objectiveIndex
      end
    end
  end
  if homogeneousGoals and homogeneousObjectives and #pendingGoals > 0
    and #pendingGoals == #pendingObjectives then
    for index, goalIndex in ipairs(pendingGoals) do
      local objectiveIndex = pendingObjectives[index]
      goalToObjective[goalIndex] = objectiveIndex
      objectiveToGoal[objectiveIndex] = goalIndex
    end
  end
  return goalToObjective, objectiveToGoal
end

function Collector.Collect(objectiveIDs, turnInIDs, sources, options)
  local progress = sources.progress or function() end
  local getTaskData = sources.getQuestTaskData
  if type(getTaskData) ~= "function" then
    return nil, 0, "The Questie-backed quest task catalog is unavailable."
  end
  options = options or {}
  local precollectRequirements = options.precollectRequirements or {}
  local objectiveFreeQuestIDs = options.objectiveFreeQuestIDs or {}
  local itemSourceSelection = type(sources.itemSourceSelection) == "table"
    and sources.itemSourceSelection or nil
  local itemSourceCategories = itemSourceSelection
    and type(itemSourceSelection.categories) == "table"
    and itemSourceSelection.categories
    or { "auctionHouse", "farming", "crafting", "vendor" }
  local function itemSourceEnabled(category)
    for _, selected in ipairs(itemSourceCategories) do
      if selected == category then return true end
    end
    return false
  end
  local itemProgress = sources.itemProgress or QuestObjectiveRules.ItemProgress
  local workSinceYield = 0
  local checkpointWorkInterval = 2048
  local function checkpoint(detail)
    workSinceYield = workSinceYield + 1
    if workSinceYield >= checkpointWorkInterval then
      workSinceYield = 0
      progress(detail)
    end
  end
  local function cluster(points)
    return QuestObjectiveRules.ClusterPoints(points, sources.clusterRadius, checkpoint)
  end
  local function itemCandidates(itemSources, categories, extraFarmingPoints)
    return sources.itemCandidates(itemSources, categories, extraFarmingPoints, checkpoint)
  end
  local function craftStationPoints(crafts)
    local points, seen = {}, {}
    for _, craft in ipairs(crafts) do
      for _, point in ipairs(type(craft.stationPoints) == "table"
        and craft.stationPoints or {}) do
        if type(point) == "table" and Number(tonumber(point.c))
          and Number(tonumber(point.x)) and Number(tonumber(point.y)) then
          local key = table.concat({
            tostring(tonumber(point.c)),
            tostring(tonumber(point.x)),
            tostring(tonumber(point.y)),
          }, ":")
          if not seen[key] then
            seen[key] = true
            points[#points + 1] = point
          end
        end
      end
    end
    return points
  end
  local function applyTaskMetadata(stop, goal, objectiveData, objective, goals, matches, index)
    QuestObjectiveRules.ApplyTaskMetadata(stop, goal, objectiveData,
      objective, goals, matches, index, itemProgress)
  end
  local function clientObjectivePoints(snapshot, objectiveKey, allowUnkeyed)
    local points = {}
    local targetRows = type(snapshot) == "table" and type(snapshot.targets) == "table"
      and snapshot.targets or {}
    for _, target in ipairs(targetRows) do
      if type(target) == "table" and target.role == "objective"
        and target.source == "client" and type(target.point) == "table"
        and (target.goalKey == objectiveKey
          or (target.goalKey == nil and allowUnkeyed)) then
        points[#points + 1] = target.point
      end
    end
    return points
  end

  local representedQuestIDs = {}
  for _, questID in ipairs(objectiveIDs) do representedQuestIDs[tonumber(questID)] = true end
  for _, questID in ipairs(turnInIDs) do representedQuestIDs[tonumber(questID)] = true end
  local objectiveWork, representedObjectives = {}, {}
  for _, questID in ipairs(objectiveIDs) do
    questID = tonumber(questID)
    if questID and not representedObjectives[questID] then
      objectiveWork[#objectiveWork + 1] = { questID = questID }
      representedObjectives[questID] = true
    end
  end
  for _, questID in ipairs(options.futureQuestIDs or {}) do
    questID = tonumber(questID)
    if questID and not representedObjectives[questID] then
      objectiveWork[#objectiveWork + 1] = { questID = questID, future = true }
      representedQuestIDs[questID] = true
    end
  end
  local childQuestPrerequisitesByQuest = {}
  local childObjectiveAliasesByQuest = {}
  local satisfiedFutureObjectivesByQuest = {}

  local function rememberChildObjectiveAlias(childQuestID, parentQuestID, objectiveIndex)
    childQuestID, parentQuestID, objectiveIndex =
      tonumber(childQuestID), tonumber(parentQuestID), tonumber(objectiveIndex)
    if not childQuestID or not parentQuestID or not objectiveIndex then return end
    local aliases = childObjectiveAliasesByQuest[childQuestID]
    if not aliases then
      aliases = {}
      childObjectiveAliasesByQuest[childQuestID] = aliases
    end
    for _, alias in ipairs(aliases) do
      if alias.questID == parentQuestID and alias.objectiveIndex == objectiveIndex then
        return
      end
    end
    aliases[#aliases + 1] = {
      questID = parentQuestID,
      objectiveIndex = objectiveIndex,
    }
  end

  local function applyChildObjectiveAliases(task, childQuestID)
    if type(task) ~= "table" then return end
    local aliases = childObjectiveAliasesByQuest[tonumber(childQuestID)] or {}
    if #aliases == 0 then return end
    task.parentQuestObjectiveAliases = task.parentQuestObjectiveAliases or {}
    for _, alias in ipairs(aliases) do
      local found = false
      for _, existing in ipairs(task.parentQuestObjectiveAliases) do
        if existing.questID == alias.questID
          and existing.objectiveIndex == alias.objectiveIndex then
          found = true
          break
        end
      end
      if not found then
        task.parentQuestObjectiveAliases[#task.parentQuestObjectiveAliases + 1] = {
          questID = alias.questID,
          objectiveIndex = alias.objectiveIndex,
        }
      end
    end
  end

  -- Aggregate parent objectives may be rewards from child quests, not lootable items.
  local function childRewardObjectiveStops(parentQuestID, rewardItemID, parentTitle,
      progressCallback, parentObjectiveIndex)
    if not sources.getQuestField or not sources.getItemField then
      return {}, {}, false
    end
    local childSet = {}
    local rawChildren = sources.getQuestField(parentQuestID, "childQuests")
    local rawRewards = sources.getItemField(rewardItemID, "questRewards")
    for _, childID in ipairs(rawChildren or {}) do
      childID = tonumber(childID)
      if Number(childID) and childID > 0 then childSet[childID] = true end
    end
    local rewardChildren, seenChildren = {}, {}
    for _, childID in ipairs(rawRewards or {}) do
      childID = tonumber(childID)
      if Number(childID) and childID > 0 and childSet[childID] and not seenChildren[childID]
        and tonumber(sources.getQuestField(childID, "parentQuest")) == parentQuestID then
        rewardChildren[#rewardChildren + 1] = childID
        seenChildren[childID] = true
      end
    end
    if #rewardChildren == 0 then return {}, {}, false end

    local tasks, unmapped = {}, {}
    local representedChildren = childQuestPrerequisitesByQuest[parentQuestID]
    if not representedChildren then
      representedChildren = {}
      childQuestPrerequisitesByQuest[parentQuestID] = representedChildren
    end
    for _, childID in ipairs(rewardChildren) do
      rememberChildObjectiveAlias(childID, parentQuestID, parentObjectiveIndex)
      if representedQuestIDs[childID] then
        representedChildren[childID] = true
      else
        local childTitle = sources.getQuestField(childID, "name")
          or string.format("Quest #%d", childID)
        local plan = getTaskData(childID)
        local goals = type(plan) == "table" and type(plan.goals) == "table"
          and plan.goals or {}
        if #goals == 0 then
          unmapped[#unmapped + 1] = {
            title = childTitle,
            reason = "QuestieDB links this chapter to the parent quest, but has no page objectives for it.",
            parentQuestObjectiveAliases = {
              { questID = parentQuestID, objectiveIndex = parentObjectiveIndex },
            },
          }
        end

        for goalIndex, pageGoal in ipairs(goals) do
          if type(pageGoal) ~= "table" or pageGoal.kind ~= "item"
            or not Number(tonumber(pageGoal.id)) then
            local objectiveText = tostring(pageGoal and pageGoal.label or "chapter objective")
            unmapped[#unmapped + 1] = {
              title = childTitle .. " — " .. objectiveText,
              reason = "The child chapter objective is not a resolvable page item.",
              objectiveText = objectiveText,
              questObjectiveIndex = goalIndex,
              parentQuestObjectiveAliases = {
                { questID = parentQuestID, objectiveIndex = parentObjectiveIndex },
              },
            }
          else
            local current, required, satisfied = itemProgress(pageGoal, nil)
            current = Number(current) and current or 0
            required = Number(required) and required
              or Number(pageGoal.count) and pageGoal.count > 0 and pageGoal.count or 1
            if not satisfied and current < required then
              local itemSources
              if sources.itemSources then
                itemSources = sources.itemSources(
                  pageGoal.id, progressCallback, itemSourceCategories,
                  sources.pvpQuestStatus(parentQuestID) == true)
              end

              local label = pageGoal.label or itemSources and itemSources.questieMobDropNames
                and itemSources.questieMobDropNames[1] or ("Page item #" .. tostring(pageGoal.id))
              local pageGoalPoints = {}
              for _, candidate in ipairs(pageGoal.points or {}) do
                local point = sources.candidatePoint(candidate, label)
                if point then pageGoalPoints[#pageGoalPoints + 1] = point end
              end
              local points, itemSourceDetailsByCategory =
                itemCandidates(
                  itemSources, itemSourceCategories, pageGoalPoints)

              if #points > 0 then
                local pageDetails = {
                  string.format("Collect this page to complete the chapter rewarded to %s.",
                    parentTitle),
                }
                tasks[#tasks + 1] = {
                  kind = "objective",
                  questID = childID,
                  questObjectiveIndex = goalIndex,
                  objectiveCurrent = current,
                  objectiveCurrentKnown = Number(current),
                  objectiveRequired = required,
                  parentQuestObjectiveAliases = {
                    { questID = parentQuestID, objectiveIndex = parentObjectiveIndex },
                  },
                  objectiveTaskType = "collect",
                  questTitle = childTitle,
                  objectiveText = label,
                  mobTargetNames = itemSourceEnabled("farming")
                    and itemSources and itemSources.questieMobDropNames or nil,
                  progressText = string.format("%d/%d", current, required),
                  details = pageDetails,
                  itemSourceBaseDetails = pageDetails,
                  itemSourceDetailsByCategory = itemSourceDetailsByCategory,
                  routeCandidates = points,
                  points = cluster(points),
                }
              else
                unmapped[#unmapped + 1] = {
                  title = childTitle .. " — " .. tostring(label),
                  reason = "The chapter page has no QuestieDB drop coordinates.",
                  objectiveText = label,
                  questObjectiveIndex = goalIndex,
                  parentQuestObjectiveAliases = {
                    { questID = parentQuestID, objectiveIndex = parentObjectiveIndex },
                  },
                }
              end
            end
          end
        end
      end
    end
    return tasks, unmapped, true
  end

  local stops, missing, unmapped = {}, 0, {}
  local objectiveRouteKeysByQuest, objectiveRouteKeyCounts = {}, {}
  local unmappedObjectivesByQuest = {}
  local routeableTurnInByQuestID = {}
  local objectiveStartPointsByQuestID = {}
  local function AddObjectiveStop(stop, prerequisiteQuestID, goalIndex)
    local ownerQuestID = tonumber(prerequisiteQuestID) or tonumber(stop.questID)
    local stopQuestID = tonumber(stop.questID) or ownerQuestID
    local objectiveIndex = tonumber(stop.questObjectiveIndex)
    local keyBase = "quest-objective:" .. tostring(stopQuestID) .. ":"
      .. tostring(stop.objectiveRouteIdentity
        or (goalIndex and ("goal:" .. tostring(goalIndex)))
        or (objectiveIndex and ("objective:" .. tostring(objectiveIndex)))
        or "unindexed")
    local sequence = (objectiveRouteKeyCounts[keyBase] or 0) + 1
    objectiveRouteKeyCounts[keyBase] = sequence
    stop.routeKey = keyBase .. ":" .. tostring(sequence)
    if ownerQuestID then
      objectiveRouteKeysByQuest[ownerQuestID] =
        objectiveRouteKeysByQuest[ownerQuestID] or {}
      local keys = objectiveRouteKeysByQuest[ownerQuestID]
      keys[#keys + 1] = stop.routeKey
    end
    if stop.kind == "objective" and stopQuestID then
      local startPoints = objectiveStartPointsByQuestID[stopQuestID]
      if startPoints == nil then
        local startPlan = type(getTaskData) == "function"
          and getTaskData(stopQuestID) or nil
        startPoints = QuestStartPointsFromPlan(startPlan, sources)
        objectiveStartPointsByQuestID[stopQuestID] = startPoints
      end
      if #startPoints > 0 then stop.questStartPoints = startPoints end
    end
    stops[#stops + 1] = stop
  end
  local function appendQuestHandInPoints(plan, points)
    local turnInRecords = type(plan) == "table"
      and type(plan.turnIns) == "table" and plan.turnIns or {}
    for _, record in ipairs(turnInRecords) do
      local recordName = type(record.name) == "string" and record.name or nil
      for _, candidate in ipairs(record.positions or record.points or {}) do
        local point = sources.candidatePoint(
          candidate, recordName or "Quest hand-in")
        if point then
          point.targetName = point.targetName or recordName
          points[#points + 1] = point
        end
      end
    end
    return #points > 0
  end
  local function AddCompletedObjectiveStop(questID, questTitle, objective,
      objectiveIndex, identity)
    local label, progressText = QuestObjectiveRules.Details(objective)
    local required = tonumber(objective.numRequired or objective.required)
    local current = tonumber(objective.numFulfilled or objective.current)
    if required and (not current or current < required) then current = required end
    AddObjectiveStop({
      kind = "objective",
      questID = questID,
      questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
      objectiveCurrent = current,
      objectiveCurrentKnown = current ~= nil,
      objectiveRequired = required,
      objectiveSatisfied = true,
      questTitle = questTitle,
      objectiveText = label,
      progressText = progressText,
      noLocation = true,
      points = {},
      routeCandidates = {},
      details = { "Completed objective retained for Task List history." },
      objectiveRouteIdentity = identity,
    }, nil, nil)
  end
  -- Each learned recipe for an objective item is an optional chain: gather
  -- every reagent, then craft at the recipe's station. Holding the crafted
  -- item completes the objective without visiting its own locations.
  local function AddCraftChain(objectiveStop, crafts, itemID, required, current)
    local missingCount = math.max(0, (required or 1) - (current or 0))
    if missingCount <= 0 or not objectiveStop.routeKey then return 0 end
    local added = 0
    local preQuestCollectible = objectiveStop.preQuestCollectible or nil
    for _, craft in ipairs(crafts) do
      local recipe = craft.recipe
      local craftCount = math.ceil(missingCount / recipe.outputQuantity)
      local craftKey = "craft:" .. objectiveStop.routeKey .. ":" .. tostring(recipe.recipeID)
      local reagentTotals, reagentStops, obtainable = {}, {}, true
      for _, reagent in ipairs(recipe.reagents) do
        local total = reagent.count * craftCount
        local owned, bagCountError
        if sources.bagCount then
          owned, bagCountError = sources.bagCount(reagent.itemID)
        else
          bagCountError = "The bag inventory snapshot is unavailable."
        end
        owned = tonumber(owned)
        local bagCountKnown = owned ~= nil and owned == owned
          and owned >= 0 and owned < math.huge
        if not bagCountKnown then owned = 0 end
        local reagentName = sources.getItemName and sources.getItemName(reagent.itemID)
          or sources.getItemField and sources.getItemField(reagent.itemID, "name")
          or ("item #" .. tostring(reagent.itemID))
        reagentTotals[#reagentTotals + 1] = { itemID = reagent.itemID, count = total }
        if owned < total then
          local reagentSources = sources.itemSources and sources.itemSources(
            reagent.itemID, progress, itemSourceCategories, false)
          local points = reagentSources and itemCandidates(
              reagentSources, itemSourceCategories, {}) or {}
          if #points == 0 then
            obtainable = false
            break
          end
          local mobXPTargets
          local mobIDs = QuestObjectiveRules.MobTargetIDs(
            { kind = "item", id = reagent.itemID }, nil, reagentSources)
          if #mobIDs > 0 and sources.mobExperienceInfo then
            mobXPTargets = sources.mobExperienceInfo(mobIDs, reagent.itemID)
          end
          local details = {
            "Optional crafting step for " .. tostring(objectiveStop.questTitle) .. ".",
          }
          if not bagCountKnown then
            details[#details + 1] = "Could not read bag count: "
              .. tostring(bagCountError or "unknown bag inventory error")
          end
          reagentStops[#reagentStops + 1] = {
            kind = "craftReagent",
            questID = objectiveStop.questID,
            questTitle = objectiveStop.questTitle,
            questLevel = objectiveStop.questLevel,
            preQuestCollectible = preQuestCollectible,
            goalOptional = true,
            objectiveText = string.format("Gather %s x%d for %s", reagentName, total,
              tostring(recipe.name)),
            objectiveTaskType = "collect",
            objectiveItemID = reagent.itemID,
            inventoryTracked = true,
            objectiveRequired = total,
            objectiveCurrent = owned,
            objectiveCurrentKnown = bagCountKnown,
            progressText = bagCountKnown and string.format("%d/%d", owned, total)
              or "Bag inventory unavailable",
            mobTargetNames = reagentSources.questieMobDropNames,
            mobXPTargets = mobXPTargets,
            mobXPRequireTargetID = true,
            routeCandidates = points,
            points = cluster(points),
            parentRouteKey = craftKey,
            craftObjectiveKey = objectiveStop.routeKey,
            craftGoalItemID = itemID,
            craftGoalRequired = required,
            details = details,
            routeKey = craftKey .. ":reagent:" .. tostring(reagent.itemID),
          }
        end
      end
      if obtainable then
        for _, reagentStop in ipairs(reagentStops) do stops[#stops + 1] = reagentStop end
        local stationPoints = craft.stationPoints
        stops[#stops + 1] = {
          kind = "craft",
          questID = objectiveStop.questID,
          questTitle = objectiveStop.questTitle,
          questLevel = objectiveStop.questLevel,
          preQuestCollectible = preQuestCollectible,
          goalOptional = true,
          objectiveText = string.format("Craft %s x%d%s", tostring(recipe.name), craftCount,
            #recipe.tools > 0 and (" at a " .. table.concat(recipe.tools, " or ")) or ""),
          craftRecipeID = recipe.recipeID,
          craftReagents = reagentTotals,
          craftOutputItemID = itemID,
          craftOutputCount = craftCount * recipe.outputQuantity,
          objectiveItemID = itemID,
          objectiveRequired = required,
          objectiveCurrent = current or 0,
          objectiveCurrentKnown = true,
          inventoryTracked = true,
          craftObjectiveKey = objectiveStop.routeKey,
          craftGoalItemID = itemID,
          craftGoalRequired = required,
          parentRouteKey = objectiveStop.routeKey,
          estimatedTaskSeconds = 5 * craftCount,
          noLocation = stationPoints == nil or nil,
          routeCandidates = stationPoints,
          points = stationPoints and cluster(stationPoints) or {},
          details = { "Optional crafting step for " .. tostring(objectiveStop.questTitle) .. "." },
          routeKey = craftKey,
        }
        added = added + 1
      end
    end
    return added
  end
  local function MarkUnmappedObjective(questID)
    questID = tonumber(questID)
    if questID then unmappedObjectivesByQuest[questID] = true end
  end
  local dungeonRegionsByKey = {}
  local dungeonEntrancePointsByQuestID = {}
  -- Resolve dungeon identity and outdoor entrance anchors without creating a task.
  local function ResolveDungeonRegion(questID, questieEntrancePoints)
    questID = tonumber(questID)
    if not questID then return nil end
    local entry = {}
    if sources.dungeonEntrancePoints then
      local cached = dungeonEntrancePointsByQuestID[questID]
      if not cached then
        local points, reason, detail = sources.dungeonEntrancePoints(questID)
        cached = { points = points, reason = reason, detail = detail }
        dungeonEntrancePointsByQuestID[questID] = cached
      end
      entry.points, entry.reason, entry.detail =
        cached.points, cached.reason, cached.detail
    end
    if type(entry.points) == "table" and #entry.points > 0 then
      local entrance = entry.points[1]
      entry.name = entrance.dungeonName or entrance.name or entrance.n
      entry.key = entrance.dungeonKey
    else
      entry.points = {}
      for _, point in ipairs(questieEntrancePoints or {}) do
        if point.questieDungeonEntrance == true or type(point.dungeonKey) == "string" then
          entry.points[#entry.points + 1] = point
        end
      end
      if #entry.points == 0 then return nil end
      entry.name = entry.points[1].questieDungeonName
        or entry.points[1].dungeonName
      entry.key = entry.points[1].dungeonKey
        or (entry.points[1].questieDungeonID
          and "questie:" .. tostring(entry.points[1].questieDungeonID))
      entry.detail = "QuestieDB places this quest's NPC inside "
        .. tostring(entry.name or "a dungeon") .. "; routing to its entrance."
    end
    local regionKey = "dungeon:" .. tostring(entry.key or entry.name or questID)
    local region = dungeonRegionsByKey[regionKey]
    if not region then
      region = {
        regionKey = regionKey,
        dungeonKey = entry.key,
        dungeonName = entry.name,
        entrancePoints = entry.points,
        detail = entry.detail,
      }
      dungeonRegionsByKey[regionKey] = region
    end
    return region
  end
  local function HasDungeonPoint(points)
    for _, point in ipairs(type(points) == "table" and points or {}) do
      if type(point) == "table" and (point.questieDungeonEntrance == true
        or type(point.dungeonKey) == "string"
        or type(point.questieDungeonName) == "string"
        or type(point.dungeonName) == "string"
        or type(point.dungeonRegionKey) == "string") then
        return true
      end
    end
    return false
  end
  local function ResolveObjectiveDungeonRegion(questID, points, questRegion)
    if type(points) ~= "table" or #points == 0 then return questRegion end
    if not HasDungeonPoint(points) then return nil end
    return questRegion or ResolveDungeonRegion(questID, points)
  end
  local function ApplyDungeonRegion(stop, region)
    if type(stop) ~= "table" or type(region) ~= "table" then return end
    stop.dungeonRegion = region
    stop.requiredDungeonKey = region.dungeonKey or region.regionKey
    stop.requiredZoneName = region.dungeonName
  end
  local totalQuests = #objectiveWork + #turnInIDs
  for questIndex, work in ipairs(objectiveWork) do
    local questID, futureQuest = work.questID, work.future == true
    local firstQuestStopIndex = #stops + 1
    local firstQuestUnmappedIndex = #unmapped + 1
    local plan, planError = getTaskData(questID)
    local hasTaskPlan = type(plan) == "table"
    if futureQuest and hasTaskPlan and type(plan.goals) == "table"
      and next(plan.goals) == nil and tonumber(plan.missing) == 0 then
      objectiveFreeQuestIDs[questID] = true
    end
    local snapshot, snapshotError = sources.getQuestSnapshot(questID, plan)
    plan = type(plan) == "table" and plan or { questID = questID, goals = {} }
    objectiveStartPointsByQuestID[questID] =
      QuestStartPointsFromPlan(plan, sources)
    local questTitle = sources.displayTitle(questID, snapshot, plan)
    if futureQuest then
      local plannedObjectives = {}
      local goals = type(plan) == "table" and type(plan.goals) == "table" and plan.goals or {}
      local objectiveKinds = {
        npc = "monster",
        object = "object",
        item = "item",
        spell = "spell",
        event = "event",
        reputation = "reputation",
      }
      for goalIndex, goal in ipairs(goals) do
        if type(goal) == "table" then
          local required = tonumber(goal.count)
          if not Number(required) or required <= 0 then required = 1 end
          local label = type(goal.label) == "string" and goal.label or "Quest objective"
          label = label:gsub("^%s*%d+%s*[xX×]%s*", "")
          plannedObjectives[#plannedObjectives + 1] = {
            key = "planned:" .. tostring(goalIndex),
            index = goalIndex,
            kind = objectiveKinds[goal.kind] or goal.kind,
            text = label,
            current = 0,
            required = required,
            numFulfilled = 0,
            numRequired = required,
            finished = false,
          }
        end
      end
      local projected = {}
      for key, value in pairs(type(snapshot) == "table" and snapshot or {}) do
        projected[key] = value
      end
      projected.onQuest = true
      projected.complete = false
      projected.objectives = plannedObjectives
      projected.targets = {}
      snapshot = projected
    end
    local addedForQuest = 0
    if type(snapshot) == "table" and snapshot.onQuest == true then
      local objectives = type(snapshot.objectives) == "table" and snapshot.objectives or {}
      local goals = type(plan) == "table" and type(plan.goals) == "table" and plan.goals or {}
      local questieObjectiveData = sources.getObjectiveData(questID)
      local matches, matchedObjectives
      if futureQuest then
        matches, matchedObjectives = {}, {}
        for goalIndex, goal in ipairs(goals) do
          if type(goal) == "table" and type(objectives[goalIndex]) == "table" then
            matches[goalIndex] = goalIndex
            matchedObjectives[goalIndex] = goalIndex
          end
        end
      else
        matches, matchedObjectives = MatchQuestGoals(
          goals, objectives, nil, questieObjectiveData, sources.getItemName)
      end
      local unresolvedGoals = 0
      local allFutureObjectivesSatisfied = futureQuest and hasTaskPlan or false
      local clientFallbackObjectiveCount = 0
      local dungeonRegion
      for objectiveIndex, objective in ipairs(objectives) do
        if not QuestObjectiveRules.IsComplete(objective) then
          local itemSatisfied = false
          for goalIndex, matchedIndex in pairs(matches) do
            if matchedIndex == objectiveIndex then
              local _, _, satisfied = itemProgress(goals[goalIndex], objective)
              if futureQuest then satisfied = false end
              itemSatisfied = satisfied
              break
            end
          end
          if not itemSatisfied then
            clientFallbackObjectiveCount = clientFallbackObjectiveCount + 1
          end
        end
      end
      if clientFallbackObjectiveCount > 0 then
        dungeonRegion = ResolveDungeonRegion(questID)
      end
      for goalIndex, goal in ipairs(goals) do
        local objectiveIndex = matches[goalIndex]
        local objective = objectiveIndex and objectives[objectiveIndex]
        local itemSources
        if goal.kind == "item" and Number(tonumber(goal.id))
          and sources.itemSources then
          itemSources = sources.itemSources(
            goal.id, progress, itemSourceCategories,
            sources.pvpQuestStatus(questID) == true)
        end
        local itemCount, itemRequired, itemSatisfied = itemProgress(goal, objective)
        local heldCoversFutureItem = false
        if futureQuest then
          itemRequired = tonumber(objective and objective.numRequired)
            or tonumber(goal.count) or itemRequired
          local canPrecollect = goal.kind == "item"
            and itemSources and itemSources.precollectable == true
          if canPrecollect then
            itemCount = itemCount or 0
            -- Plan the whole quest: held items are allocated during simulation
            -- (active quests first), so the collection step always exists and
            -- costs nothing while unreserved bag items cover it.
            heldCoversFutureItem = itemRequired ~= nil and itemCount >= itemRequired
            itemSatisfied = false
            if itemRequired then
              local requirements = precollectRequirements[questID]
              if not requirements then
                requirements = {}
                precollectRequirements[questID] = requirements
              end
              requirements[#requirements + 1] = {
                itemID = tonumber(goal.id),
                objectiveID = tonumber(objective.index) or objectiveIndex,
                required = itemRequired,
                current = itemCount,
              }
            end
          else
            itemCount = 0
            itemSatisfied = false
          end
        end
        local objectiveFinished = QuestObjectiveRules.IsComplete(objective)
        if futureQuest and (not objective
          or (not objectiveFinished and not itemSatisfied)) then
          allFutureObjectivesSatisfied = false
        end
        if type(goal) == "table" and objective
          and (objectiveFinished or itemSatisfied) then
          AddCompletedObjectiveStop(questID, questTitle, objective, objectiveIndex,
            "goal:" .. tostring(goalIndex))
          matchedObjectives[objectiveIndex] = true
          addedForQuest = addedForQuest + 1
        elseif type(goal) == "table" and not objectiveFinished and not itemSatisfied
          and objective then
          unresolvedGoals = unresolvedGoals + 1
          local mobTargetName, objectiveData, isMobObjective
          if goal.kind == "npc" then
            local objectiveDataIndex = tonumber(objective.index) or objectiveIndex
            objectiveData = type(questieObjectiveData) == "table"
              and questieObjectiveData[objectiveDataIndex]
            local objectiveType = type(objectiveData) == "table"
              and type(objectiveData.Type) == "string" and objectiveData.Type:lower() or ""
            local objectiveKind = QuestObjectiveRules.NormalizeLabel(objective.kind)
            isMobObjective = objectiveType == "monster" or objectiveType == "killcredit"
              or objectiveKind == "monster" or objectiveKind == "kill"
              or objectiveKind == "killcredit"
            if isMobObjective then
              local recordName = type(goal.record) == "table" and goal.record.name
              if NameMatchesObjective(recordName, objective.text) then
                mobTargetName = recordName
              elseif NameMatchesObjective(goal.label, objective.text) then
                mobTargetName = goal.label
              end
            end
          end
          local fallback = goal.label or (goal.record and goal.record.name)
          local label, progressText = QuestObjectiveRules.Details(objective, fallback)
          if goal.kind == "item" and itemRequired and itemCount then
            if label:match("%d+%s*/%s*%d+") then
              label = label:gsub("(%d+)(%s*/%s*)(%d+)", function(_, separator)
                return tostring(itemCount) .. separator .. tostring(itemRequired)
              end, 1)
              progressText = nil
            else
              progressText = string.format("%d/%d", itemCount, itemRequired)
            end
          end
          local itemMobDetails = goal.kind == "item"
            and itemSourceEnabled("farming")
            and QuestObjectiveRules.ItemMobDetails(itemSources)
          local objectiveTitle = label
            .. (itemMobDetails and (" - " .. itemMobDetails) or "")
          local objectiveDetails = {}
          local mobXPTargets, mobXPReason
          local mobTargetIDs = QuestObjectiveRules.MobTargetIDs(
            goal, objectiveData, itemSources)
          if #mobTargetIDs > 0 and (isMobObjective or goal.kind == "item")
            and (goal.kind ~= "item"
              or itemSourceEnabled("farming"))
            and sources.mobExperienceInfo then
            mobXPTargets, mobXPReason = sources.mobExperienceInfo(
              mobTargetIDs, goal.kind == "item" and goal.id or nil)
            if mobXPReason then
              objectiveDetails[#objectiveDetails + 1] =
                "Mob XP estimate: " .. tostring(mobXPReason)
            end
          end
          local catalogPoints = {}
          for _, candidate in ipairs(type(goal.points) == "table" and goal.points or {}) do
            local point = sources.candidatePoint(candidate, label)
            if point then catalogPoints[#catalogPoints + 1] = point end
          end
          if #catalogPoints > 0 and type(goal.locationDetail) == "string" then
            objectiveDetails[#objectiveDetails + 1] = goal.locationDetail
          end
          local trackerPoints, trackerReason = {}, nil
          if sources.trackerPoints then
            trackerPoints, trackerReason = sources.trackerPoints(
              questID, objective.index or objectiveIndex, label)
          end
          local extraObjectivePoints, extraObjectiveReason, extraObjectiveNames = {}, nil, nil
          local points, itemSourceDetailsByCategory
          local crafts = {}
          if goal.kind == "item" then
            local clientPoints = clientObjectivePoints(
              snapshot, objective.key, clientFallbackObjectiveCount == 1)
            local extraFarmingPoints = {}
            for _, point in ipairs(catalogPoints) do
              extraFarmingPoints[#extraFarmingPoints + 1] = point
            end
            for _, point in ipairs(trackerPoints or {}) do
              extraFarmingPoints[#extraFarmingPoints + 1] = point
            end
            for _, point in ipairs(clientPoints) do
              extraFarmingPoints[#extraFarmingPoints + 1] = point
            end
            for _, point in ipairs(type(goal.extraObjectivePoints) == "table"
              and goal.extraObjectivePoints or {}) do
              extraFarmingPoints[#extraFarmingPoints + 1] = point
            end
            for _, point in ipairs(type(plan.extraObjectivePoints) == "table"
              and plan.extraObjectivePoints or {}) do
              extraFarmingPoints[#extraFarmingPoints + 1] = point
            end
            points, itemSourceDetailsByCategory = itemCandidates(
              itemSources, itemSourceCategories, extraFarmingPoints)
            if itemSourceEnabled("crafting")
              and itemSources and type(itemSources.crafts) == "table"
              and (not futureQuest or itemSources.precollectable == true) then
              crafts = itemSources.crafts
            end
            if itemSources then
              for _, category in ipairs(itemSourceCategories) do
                if #points == 0 or category == "crafting" and #crafts == 0 then
                  local details = itemSources.fallbackDetails
                    and itemSources.fallbackDetails[category]
                  for _, detail in ipairs(type(details) == "table" and details or {}) do
                    objectiveDetails[#objectiveDetails + 1] = detail
                  end
                end
              end
            end
          else
            if #(trackerPoints or {}) > 0 then
              points = trackerPoints
              objectiveDetails[#objectiveDetails + 1] = trackerReason
                or "Using Questie's tracker map markers for this objective."
            else
              points = catalogPoints
            end
          end
          if #points == 0 and goal.kind ~= "event"
            and type(plan.extraObjectivePoints) == "table" then
            extraObjectivePoints = plan.extraObjectivePoints
            extraObjectiveReason = plan.extraObjectivePointError
            extraObjectiveNames = plan.extraObjectiveNames
            if goal.kind ~= "item" and #extraObjectivePoints > 0 then
              points = extraObjectivePoints
              objectiveDetails[#objectiveDetails + 1] =
                "Using QuestieDB extra-objective mob references and NPC spawn locations."
            end
          end
          if goal.kind ~= "item" and #points == 0 then
            local clientPoints = clientObjectivePoints(
              snapshot, objective.key, clientFallbackObjectiveCount == 1)
            if #clientPoints > 0 then
              points = clientPoints
              objectiveDetails[#objectiveDetails + 1] =
                "Using the WoW client quest-map marker as a final location fallback."
            end
          end
          local objectiveDungeonRegion =
            ResolveObjectiveDungeonRegion(questID, points, dungeonRegion)
          local craftOnly = #points == 0 and #crafts > 0
          local stations = craftOnly and craftStationPoints(crafts) or nil
          local hasCraftStation = stations and #stations > 0
          local childPageTasks, childPageUnmapped, childPageHandled = {}, {}, false
          if #points == 0 and not craftOnly and goal.kind == "item"
            and Number(tonumber(goal.id)) then
            childPageTasks, childPageUnmapped, childPageHandled =
              childRewardObjectiveStops(questID, tonumber(goal.id),
                questTitle, progress, goalIndex)
          end
          local heldOnly = not childPageHandled and #points == 0 and not craftOnly
            and heldCoversFutureItem
          local assumedQuestHandIn
          if not childPageHandled and #points == 0 and not craftOnly and not heldOnly
            and not objectiveDungeonRegion then
            if appendQuestHandInPoints(plan, points) then
              assumedQuestHandIn = true
              objectiveDetails[#objectiveDetails + 1] =
                goal.kind == "item"
                  and "Item source unavailable; route location assumed at the quest hand-in."
                  or "Objective location unavailable; assuming the quest hand-in location."
            else
              objectiveDetails[#objectiveDetails + 1] =
                "Objective location unavailable, and no quest hand-in location is available to assume."
            end
          end
          if not objectiveDungeonRegion then
            objectiveDungeonRegion =
              ResolveObjectiveDungeonRegion(questID, points, dungeonRegion)
          end
          if #points > 0 and objectiveDungeonRegion then
            objectiveDetails[#objectiveDetails + 1] = "This objective is inside "
              .. tostring(objectiveDungeonRegion.dungeonName)
              .. "; travel via the dungeon entrance."
          end
          if heldOnly then
            objectiveDetails[#objectiveDetails + 1] =
              "No source location is known; this uses the item already in your bags."
          end
          if childPageHandled then
            for _, childTask in ipairs(childPageTasks) do
              AddObjectiveStop(childTask, questID, goalIndex)
              addedForQuest = addedForQuest + 1
            end
            for _, childUnmapped in ipairs(childPageUnmapped) do
              MarkUnmappedObjective(questID)
              missing = missing + 1
              AddUnmapped(unmapped, "Quest objectives", childUnmapped.title,
                childUnmapped.reason, {
                  kind = "objective",
                  questID = childID,
                  questObjectiveIndex = childUnmapped.questObjectiveIndex,
                  questTitle = childTitle,
                  objectiveText = childUnmapped.objectiveText,
                  parentQuestObjectiveAliases =
                    childUnmapped.parentQuestObjectiveAliases,
                })
            end
            matchedObjectives[objectiveIndex] = true
          elseif #points > 0 or craftOnly or heldOnly then
            local mobTargetPoints, mobTargetPointSeen = {}, {}
            local function addMobTargetPoints(candidates)
              for _, point in ipairs(type(candidates) == "table" and candidates or {}) do
                if type(point) == "table" and point.locationEntityType == "enemy" then
                  local key = table.concat({
                    tostring(point.c or ""), tostring(point.x or ""),
                    tostring(point.y or ""), tostring(point.recordID or ""),
                    tostring(point.targetName or point.name or ""),
                  }, ":")
                  if not mobTargetPointSeen[key] then
                    mobTargetPointSeen[key] = true
                    mobTargetPoints[#mobTargetPoints + 1] = point
                  end
                end
              end
            end
            if goal.kind == "item" then
              if itemSourceEnabled("farming") then addMobTargetPoints(points) end
            else
              addMobTargetPoints(catalogPoints)
              addMobTargetPoints(points)
            end
            local objectiveStop = {
              kind = "objective",
              questID = questID,
              questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
              objectiveCurrent = tonumber(objective.numFulfilled) or 0,
              objectiveRequired = tonumber(objective.numRequired),
              questTitle = questTitle,
              objectiveText = objectiveTitle,
              mobTargetName = mobTargetName,
              mobTargetNames = goal.kind == "item"
                 and itemSourceEnabled("farming")
                 and itemSources and itemSources.questieMobDropNames
                 or goal.kind ~= "item" and extraObjectiveNames,
              mobXPTargets = mobXPTargets,
              mobXPRequireTargetID = goal.kind == "item",
              progressText = progressText,
              details = #objectiveDetails > 0 and objectiveDetails or nil,
              itemSourceBaseDetails = itemSourceDetailsByCategory
                and objectiveDetails or nil,
              itemSourceDetailsByCategory = itemSourceDetailsByCategory,
              itemSourceItemID = itemSourceDetailsByCategory and tonumber(goal.id) or nil,
              dungeonRegion = objectiveDungeonRegion,
              mobTargetPoints = #mobTargetPoints > 0 and mobTargetPoints or nil,
              routeCandidates = points,
              points = craftOnly and stations or cluster(points),
              objectiveRouteIdentity = "goal:" .. tostring(goalIndex),
              assumedQuestHandIn = assumedQuestHandIn or nil,
              noLocation = ((craftOnly and not hasCraftStation) or heldOnly) or nil,
            }
            ApplyDungeonRegion(objectiveStop, objectiveDungeonRegion)
            applyTaskMetadata(objectiveStop, goal,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective)
            if futureQuest then
              objectiveStop.objectiveCurrent = itemCount or 0
              objectiveStop.objectiveCurrentKnown = true
              objectiveStop.objectiveRequired = itemRequired
              if goal.kind == "item" and itemSources
                and itemSources.precollectable == true then
                objectiveStop.preQuestCollectible = true
                objectiveStop.objectiveItemID = tonumber(goal.id)
                objectiveStop.inventoryTracked = true
                objectiveStop.heldItemCompletes = heldCoversFutureItem or nil
                if heldOnly then
                  objectiveStop.requiresHeldItem = true
                  objectiveStop.mobXPTargets = nil
                  objectiveStop.routeCandidates = nil
                end
              end
              objectiveStop.progressText = itemRequired
                and string.format("%d/%d", itemCount or 0, itemRequired)
                or objectiveStop.progressText
            end
            if #crafts > 0 then
              objectiveStop.objectiveItemID = tonumber(goal.id)
              objectiveStop.inventoryTracked = true
              objectiveStop.heldItemCompletes = true
              if craftOnly then
                objectiveStop.requiresHeldItem = true
                objectiveStop.mobXPTargets = nil
                objectiveStop.routeCandidates = nil
              end
            end
            AddObjectiveStop(objectiveStop, nil, goalIndex)
            addedForQuest = addedForQuest + 1
            if #crafts > 0 then
              local itemCurrent = futureQuest and (itemCount or 0)
                or (sources.bagCount and sources.bagCount(tonumber(goal.id)))
                or objectiveStop.objectiveCurrent
              AddCraftChain(objectiveStop, crafts, tonumber(goal.id),
                objectiveStop.objectiveRequired, itemCurrent)
            end
          elseif objectiveDungeonRegion then
            objectiveDetails[#objectiveDetails + 1] = "No in-dungeon coordinates are known; "
              .. "enter " .. tostring(objectiveDungeonRegion.dungeonName)
              .. " before completing this objective."
            local objectiveStop = {
              kind = "objective",
              questID = questID,
              questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
              objectiveCurrent = tonumber(objective.numFulfilled) or 0,
              objectiveRequired = tonumber(objective.numRequired),
              questTitle = questTitle,
              objectiveText = objectiveTitle,
              mobTargetName = mobTargetName,
              mobTargetNames = extraObjectiveNames
                or (itemSources and itemSources.questieMobDropNames),
              mobXPTargets = mobXPTargets,
              mobXPRequireTargetID = goal.kind == "item",
              progressText = progressText,
              details = objectiveDetails,
              dungeonRegion = objectiveDungeonRegion,
              noLocation = true,
              points = {},
              objectiveRouteIdentity = "goal:" .. tostring(goalIndex),
            }
            ApplyDungeonRegion(objectiveStop, objectiveDungeonRegion)
            applyTaskMetadata(objectiveStop, goal,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective)
            if futureQuest then
              objectiveStop.objectiveCurrent = itemCount or 0
              objectiveStop.objectiveCurrentKnown = true
              objectiveStop.objectiveRequired = itemRequired
              if goal.kind == "item" and itemSources
                and itemSources.precollectable == true then
                objectiveStop.preQuestCollectible = true
                objectiveStop.objectiveItemID = tonumber(goal.id)
                objectiveStop.inventoryTracked = true
                objectiveStop.heldItemCompletes = heldCoversFutureItem or nil
              end
              objectiveStop.progressText = itemRequired
                and string.format("%d/%d", itemCount or 0, itemRequired)
                or objectiveStop.progressText
            end
            AddObjectiveStop(objectiveStop, nil, goalIndex)
            addedForQuest = addedForQuest + 1
          else
            MarkUnmappedObjective(questID)
            missing = missing + 1
            local reason = "QuestieDB has no route coordinates for this objective."
            if goal.kind == "item" and #itemSourceCategories == 0 then
              reason = "QuestieDB has no objective markers, and item-source fallbacks are disabled."
            end
            if trackerReason then reason = reason .. " " .. trackerReason end
            if extraObjectiveReason then reason = reason .. " " .. extraObjectiveReason end
            if #objectiveDetails > 0 then
              reason = reason .. " " .. table.concat(objectiveDetails, " ")
            end
            if objectiveDungeonRegion then
              reason = reason .. " This objective is inside "
                .. tostring(objectiveDungeonRegion.dungeonName)
                .. ". Use the dungeon entrance, but no in-dungeon coordinates are available."
            end
            local task = {
              kind = "objective",
              questID = questID,
              questTitle = questTitle,
              questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
              objectiveCurrent = tonumber(objective.numFulfilled) or 0,
              objectiveRequired = tonumber(objective.numRequired),
              objectiveText = label,
              progressText = progressText,
              dungeonRegion = objectiveDungeonRegion,
              objectiveRouteIdentity = "goal:" .. tostring(goalIndex),
            }
            ApplyDungeonRegion(task, objectiveDungeonRegion)
            applyTaskMetadata(task, goal,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective)
            AddUnmapped(unmapped, "Quest objectives",
              string.format("%s — %s", questTitle, label),
              reason, task)
          end
        end
      end
      if futureQuest and allFutureObjectivesSatisfied then
        satisfiedFutureObjectivesByQuest[questID] = true
      end

      if addedForQuest == 0 and (#goals == 0 or unresolvedGoals > 0) then
        for _, target in ipairs(snapshot.targets or {}) do
          if target.role == "objective" and target.point then
            local objective, objectiveIndex
            for candidateIndex, candidate in pairs(objectives) do
              if target.goalKey and candidate.key == target.goalKey then
                objective, objectiveIndex = candidate, candidateIndex
                break
              end
            end
            local targetSatisfied = objectiveIndex and QuestObjectiveRules.IsComplete(objective)
            if not targetSatisfied and objectiveIndex then
              for goalIndex, matchedIndex in pairs(matches) do
                if matchedIndex == objectiveIndex then
                  local _, _, itemSatisfied = itemProgress(goals[goalIndex], objective)
                  if futureQuest then itemSatisfied = false end
                  if itemSatisfied then targetSatisfied = true end
                  break
                end
              end
            end
            if objectiveIndex and not targetSatisfied then
              local objectiveDungeonRegion =
                ResolveObjectiveDungeonRegion(questID, { target.point }, dungeonRegion)
              local label, progressText = QuestObjectiveRules.Details(objective, target.label)
              local objectiveDataIndex = tonumber(objective.index) or objectiveIndex
              local objectiveData = type(questieObjectiveData) == "table"
                and questieObjectiveData[objectiveDataIndex]
              local objectiveType = type(objectiveData) == "table"
                and type(objectiveData.Type) == "string" and objectiveData.Type:lower() or ""
              local objectiveKind = QuestObjectiveRules.NormalizeLabel(objective.kind)
              local isMobObjective = objectiveType == "monster" or objectiveType == "killcredit"
                or objectiveKind == "monster" or objectiveKind == "kill"
                or objectiveKind == "killcredit"
              local mobTargetName = isMobObjective
                and NameMatchesObjective(target.label, objective.text) and target.label or nil
              local objectiveStop = {
                kind = "objective",
                questID = questID,
                questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
                objectiveCurrent = tonumber(objective.numFulfilled) or 0,
                objectiveRequired = tonumber(objective.numRequired),
                questTitle = questTitle,
                objectiveText = label,
                mobTargetName = mobTargetName,
                progressText = progressText,
                details = objectiveDungeonRegion and {
                  "This objective is inside "
                    .. tostring(objectiveDungeonRegion.dungeonName)
                    .. "; travel via the dungeon entrance.",
                } or nil,
                dungeonRegion = objectiveDungeonRegion,
                points = { target.point },
              }
              ApplyDungeonRegion(objectiveStop, objectiveDungeonRegion)
              applyTaskMetadata(objectiveStop, nil,
                type(questieObjectiveData) == "table"
                  and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
                objective, goals, matches, objectiveIndex)
              local matchedGoalIndex
              for goalIndex, matchedIndex in pairs(matches) do
                if matchedIndex == objectiveIndex then
                  matchedGoalIndex = goalIndex
                  objectiveStop.objectiveRouteIdentity = "goal:" .. tostring(goalIndex)
                  break
                end
              end
              AddObjectiveStop(objectiveStop, nil, matchedGoalIndex)
              addedForQuest = addedForQuest + 1
              matchedObjectives[objectiveIndex] = true
            end
          end
        end
      end
      for objectiveIndex, objective in ipairs(objectives) do
        if not matchedObjectives[objectiveIndex]
          and QuestObjectiveRules.IsComplete(objective) then
          AddCompletedObjectiveStop(questID, questTitle, objective, objectiveIndex,
            "objective:" .. tostring(objectiveIndex))
          matchedObjectives[objectiveIndex] = true
          addedForQuest = addedForQuest + 1
        end
      end
      for objectiveIndex, objective in ipairs(objectives) do
        if not matchedObjectives[objectiveIndex] then
          local label, progressText = QuestObjectiveRules.Details(objective)
          local trackerPoints, trackerReason = {}, nil
          if sources.trackerPoints then
            trackerPoints, trackerReason = sources.trackerPoints(
              questID, objective.index or objectiveIndex, label)
          end
          local extraLocation = type(plan.extraObjectiveLocationsByIndex) == "table"
            and plan.extraObjectiveLocationsByIndex[
              tonumber(objective.index) or objectiveIndex]
          if #(trackerPoints or {}) == 0 and type(extraLocation) == "table"
            and type(extraLocation.points) == "table" then
            trackerPoints = extraLocation.points
            trackerReason = "Using QuestieDB's indexed hidden-objective locations."
          end
          local extraObjectiveNames
          if #(trackerPoints or {}) == 0
            and QuestObjectiveRules.NormalizeLabel(objective.kind) ~= "event"
            and QuestObjectiveRules.NormalizeLabel(objective.kind) ~= "explore"
            and type(plan.extraObjectivePoints) == "table" then
            trackerPoints = plan.extraObjectivePoints
            extraObjectiveNames = plan.extraObjectiveNames
            local extraObjectiveReason = plan.extraObjectivePointError
            if #trackerPoints == 0 and extraObjectiveReason then
              trackerReason = trackerReason and (trackerReason .. " " .. extraObjectiveReason)
                or extraObjectiveReason
            end
          end
          if #(trackerPoints or {}) == 0 and clientFallbackObjectiveCount == 1 then
            trackerPoints = clientObjectivePoints(snapshot, nil, true)
            if #trackerPoints > 0 then
              trackerReason =
                "Using the WoW client quest-map marker as a final location fallback."
            end
          end
          local assumedQuestHandIn
          if #(trackerPoints or {}) == 0
            and QuestObjectiveRules.NormalizeLabel(objective.kind) == "item"
            and not dungeonRegion then
            trackerPoints = {}
            assumedQuestHandIn = appendQuestHandInPoints(plan, trackerPoints)
          end
          local objectiveDungeonRegion =
            ResolveObjectiveDungeonRegion(questID, trackerPoints, dungeonRegion)
          if #(trackerPoints or {}) > 0 then
            local objectiveStop = {
              kind = "objective",
              questID = questID,
              questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
              objectiveCurrent = tonumber(objective.numFulfilled) or 0,
              objectiveRequired = tonumber(objective.numRequired),
              questTitle = questTitle,
              objectiveText = label,
              mobTargetNames = extraObjectiveNames,
              progressText = progressText,
              details = {
                assumedQuestHandIn
                  and "Item source unavailable; route location assumed at the quest hand-in."
                  or extraObjectiveNames
                    and "Using QuestieDB extra-objective mob references and NPC spawn locations."
                    or trackerReason
                    or "Using Questie's tracker map markers; no matching QuestieDB source goal was identified.",
                objectiveDungeonRegion and ("This objective is inside "
                  .. tostring(objectiveDungeonRegion.dungeonName)
                  .. "; travel via the dungeon entrance.") or nil,
              },
              dungeonRegion = objectiveDungeonRegion,
              routeCandidates = trackerPoints,
              points = cluster(trackerPoints),
              assumedQuestHandIn = assumedQuestHandIn or nil,
            }
            ApplyDungeonRegion(objectiveStop, objectiveDungeonRegion)
            applyTaskMetadata(objectiveStop, nil,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective, goals, matches, objectiveIndex)
            AddObjectiveStop(objectiveStop)
            addedForQuest = addedForQuest + 1
            matchedObjectives[objectiveIndex] = true
          else
            MarkUnmappedObjective(questID)
            missing = missing + 1
            local reason =
              "WoW reports this active objective, but no matching QuestieDB source goal was identified."
            if trackerReason then reason = reason .. " " .. trackerReason end
            if objectiveDungeonRegion then
              reason = reason .. " This objective is inside "
                .. tostring(objectiveDungeonRegion.dungeonName)
                .. ". Use the dungeon entrance, but no in-dungeon coordinates are available."
            end
            local task = {
              kind = "objective",
              questID = questID,
              questTitle = questTitle,
              questObjectiveIndex = tonumber(objective.index) or objectiveIndex,
              objectiveCurrent = tonumber(objective.numFulfilled) or 0,
              objectiveRequired = tonumber(objective.numRequired),
              objectiveText = label,
              progressText = progressText,
              dungeonRegion = objectiveDungeonRegion,
            }
            ApplyDungeonRegion(task, objectiveDungeonRegion)
            applyTaskMetadata(task, nil,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective, goals, matches, objectiveIndex)
            AddUnmapped(unmapped, "Quest objectives",
              string.format("%s — %s", questTitle, label), reason, task)
          end
        end
      end
    else
      MarkUnmappedObjective(questID)
      missing = missing + 1
      AddUnmapped(unmapped, "Quest objectives",
        questTitle,
        type(snapshot) == "table" and (snapshot.reason or "The quest is not available in the active quest log.")
          or snapshotError or planError or "WoW did not return a quest objective snapshot.", {
            kind = "objective",
            questID = questID,
            questTitle = questTitle,
          })
    end
    if futureQuest then
      local pickupRouteKey = type(options.pickupRouteKeys) == "table"
          and options.pickupRouteKeys[questID]
        or "quest-accept:" .. tostring(questID)
      for stopIndex = firstQuestStopIndex, #stops do
        local stop = stops[stopIndex]
        stop.futureQuestStage = true
        stop.plannedForAvailableQuestID = questID
        if not stop.preQuestCollectible then
          stop.futureUntilAccepted = true
          if type(pickupRouteKey) == "string" then
            stop.requiredStopKeys = stop.requiredStopKeys or {}
            stop.requiredStopKeys[#stop.requiredStopKeys + 1] = pickupRouteKey
          end
        end
      end
      for unmappedIndex = firstQuestUnmappedIndex, #unmapped do
        local row = unmapped[unmappedIndex]
        row.task = type(row.task) == "table" and row.task or { questID = questID }
        row.task.plannedForAvailableQuestID = questID
        row.task.afterRouteKey = pickupRouteKey
      end
    end
    progress(string.format("Resolving quest objectives (%d/%d)...",
      questIndex, totalQuests))
  end

  for _, stop in ipairs(stops) do
    applyChildObjectiveAliases(stop, stop.questID)
  end
  for _, row in ipairs(unmapped) do
    local task = type(row) == "table" and row.task
    if type(task) == "table" then
      applyChildObjectiveAliases(task, task.questID)
    end
  end

  local turnInWork, turnInWorkByQuest = {}, {}
  for _, work in ipairs(objectiveWork) do
    if not turnInWorkByQuest[work.questID] then
      local entry = {
        questID = work.questID,
        future = true,
        futureUntilAccepted = work.future == true,
      }
      turnInWork[#turnInWork + 1] = entry
      turnInWorkByQuest[work.questID] = entry
    end
  end
  for _, rawQuestID in ipairs(turnInIDs) do
    local questID = tonumber(rawQuestID)
    if questID then
      local entry = turnInWorkByQuest[questID]
      if entry then
        entry.alsoReady = true
      else
        entry = { questID = questID }
        turnInWork[#turnInWork + 1] = entry
        turnInWorkByQuest[questID] = entry
      end
    end
  end
  for turnInIndex, turnIn in ipairs(turnInWork) do
    local questID, futureTurnIn = turnIn.questID, turnIn.future == true
    local turnInPlan, turnInPlanError = getTaskData(questID)
    local snapshot, snapshotError = sources.getQuestSnapshot(questID, turnInPlan)
    local questReadyToHandIn = type(snapshot) == "table"
      and snapshot.onQuest == true and snapshot.complete == true
    if questReadyToHandIn then
      futureTurnIn = false
      turnIn.futureUntilAccepted = nil
    end
    local turnInTitle = sources.displayTitle(questID, snapshot, turnInPlan)
    local assumedConsumedItems = {}
    local turnInGoals = type(turnInPlan) == "table"
      and type(turnInPlan.goals) == "table" and turnInPlan.goals or {}
    local turnInObjectives = type(snapshot) == "table"
      and type(snapshot.objectives) == "table" and snapshot.objectives or {}
    local itemMatches = MatchQuestGoals(
      turnInGoals, turnInObjectives, nil, sources.getObjectiveData(questID), sources.getItemName)
    if questReadyToHandIn then
      local goalByObjective = {}
      for goalIndex, objectiveIndex in pairs(itemMatches) do
        goalByObjective[objectiveIndex] = goalIndex
      end
      for objectiveIndex, objective in ipairs(turnInObjectives) do
        if QuestObjectiveRules.IsComplete(objective) then
          local goalIndex = goalByObjective[objectiveIndex]
          AddCompletedObjectiveStop(questID, turnInTitle, objective, objectiveIndex,
            goalIndex and ("goal:" .. tostring(goalIndex))
              or ("objective:" .. tostring(objectiveIndex)))
        end
      end
    end
    for goalIndex, goal in ipairs(turnInGoals) do
      local itemID = type(goal) == "table" and tonumber(goal.id)
      local objectiveIndex = itemMatches[goalIndex]
      local objective = objectiveIndex and turnInObjectives[objectiveIndex]
      local count = tonumber(type(objective) == "table" and objective.numRequired)
        or tonumber(type(goal) == "table" and goal.count)
      if type(goal) == "table" and goal.kind == "item" and Number(itemID)
        and itemID > 0 and itemID == math.floor(itemID) then
        assumedConsumedItems[#assumedConsumedItems + 1] = {
          itemID = itemID,
          required = Number(count) and count > 0 and count == math.floor(count)
            and count or nil,
          objectiveID = type(objective) == "table"
            and (tonumber(objective.index) or objectiveIndex)
            or turnIn.futureUntilAccepted and goalIndex or nil,
        }
      end
    end
    local turnInRecords = type(turnInPlan) == "table"
      and type(turnInPlan.turnIns) == "table" and turnInPlan.turnIns or {}
    local points = {}
    local usedDungeonEntrance = type(turnInPlan) == "table"
      and turnInPlan.turnInUsesDungeonEntrance == true
    local targetName
    local turnInSource = "QuestieDB"
    if futureTurnIn or type(snapshot) == "table"
      and snapshot.onQuest == true and snapshot.complete == true then
      for _, record in ipairs(turnInRecords) do
        local recordName = type(record.name) == "string" and record.name or nil
        if type(record.locationSource) == "string" then turnInSource = record.locationSource end
        for _, candidate in ipairs(record.positions or record.points or {}) do
          local point = sources.candidatePoint(candidate, recordName or "Quest hand-in")
          if point then
            point.targetName = point.targetName or recordName
            points[#points + 1] = point
            targetName = targetName or recordName or point.targetName
            usedDungeonEntrance = usedDungeonEntrance
              or point.questieDungeonEntrance == true
          end
        end
        if #points == 0 then
          for _, target in ipairs(type(snapshot) == "table" and snapshot.targets or {}) do
            if target.role == "turnin" and type(target.point) == "table" then
              points[#points + 1] = target.point
            end
          end
        end
      end
    end
    local assumedStarterHandIn = false
    if #points == 0 and futureTurnIn and type(turnInPlan) == "table" then
      for _, record in ipairs(turnInPlan.starts or {}) do
        local recordName = type(record.name) == "string" and record.name or nil
        for _, candidate in ipairs(record.positions or record.points or {}) do
          local point = sources.candidatePoint(
            candidate, recordName or "Assumed quest hand-in")
          if point then
            point.targetName = point.targetName or recordName
            points[#points + 1] = point
            targetName = targetName or recordName or point.targetName
          end
        end
      end
      assumedStarterHandIn = #points > 0
    end
    local finisherDetails = #points > 0 and (usedDungeonEntrance
      and "Questie's finisher is inside a dungeon; routing to its known entrance."
      or assumedStarterHandIn
        and "QuestieDB has no hand-in location; assuming the quest starter is also the hand-in location."
      or "Using " .. turnInSource .. " quest hand-in locations.") or nil
    local questXPBase, questXPLevel, _, questXPSource =
      sources.questXPReward(questID)
    local objectiveRouteKeys = objectiveRouteKeysByQuest[questID] or {}
    local futurePrerequisiteMissing = futureTurnIn
      and (unmappedObjectivesByQuest[questID]
        or (#objectiveRouteKeys == 0 and not satisfiedFutureObjectivesByQuest[questID]))
    local handInDungeonRegion = #points > 0 and usedDungeonEntrance
      and not futurePrerequisiteMissing
      and ResolveDungeonRegion(questID, points) or nil
    local requiredStopKeys = futureTurnIn and objectiveRouteKeys or nil
    if #points > 0 and not futurePrerequisiteMissing then
      local turnInStop = {
        kind = "turnin",
        questID = questID,
        questTitle = turnInTitle,
        objectiveText = "Quest hand-in",
        futureTurnIn = futureTurnIn or nil,
        futureUntilAccepted = turnIn.futureUntilAccepted or nil,
        futureQuestStage = turnIn.futureUntilAccepted or nil,
        plannedForAvailableQuestID = turnIn.futureUntilAccepted and questID or nil,
        routeKey = "quest-turnin:" .. tostring(questID),
        requiredStopKeys = requiredStopKeys,
        dungeonRegion = handInDungeonRegion,
        requiredDungeonKey = handInDungeonRegion
          and (handInDungeonRegion.dungeonKey or handInDungeonRegion.regionKey) or nil,
        requiredZoneName = handInDungeonRegion and handInDungeonRegion.dungeonName or nil,
        targetName = targetName,
        questXPBase = questXPBase,
        questXPLevel = questXPLevel,
        questXPAssumed = questXPSource == "ToDoTracker fallback" or nil,
        finisherDetails = finisherDetails,
        assumedStarterHandIn = assumedStarterHandIn or nil,
        assumedConsumedItems = #assumedConsumedItems > 0 and assumedConsumedItems or nil,
        details = futureTurnIn and {
          "Future hand-in; navigate only after all quest objectives are complete.",
          finisherDetails,
          sources.questXPDetail(questID),
        } or finisherDetails and {
          finisherDetails,
          sources.questXPDetail(questID),
        } or { sources.questXPDetail(questID) },
        points = points,
      }
      ApplyDungeonRegion(turnInStop, handInDungeonRegion)
      if turnInStop.assumedConsumedItems then
        turnInStop.details[#turnInStop.details + 1] =
          "Planning assumes quest objective items are consumed at hand-in; this is unverified."
      end
      if turnIn.futureUntilAccepted then
        turnInStop.requiredStopKeys = turnInStop.requiredStopKeys or {}
        turnInStop.requiredStopKeys[#turnInStop.requiredStopKeys + 1] =
          type(options.pickupRouteKeys) == "table" and options.pickupRouteKeys[questID]
            or "quest-accept:" .. tostring(questID)
      end
      stops[#stops + 1] = turnInStop
      routeableTurnInByQuestID[questID] = turnInStop
    else
      missing = missing + 1
      local reason = type(snapshot) == "table"
        and (snapshot.reason or "No hand-in location was resolved.")
        or snapshotError or "WoW did not return a quest hand-in snapshot."
      if turnInPlanError then reason = reason .. " " .. turnInPlanError end
      if futurePrerequisiteMissing then
        reason = "The hand-in is planned after the quest objectives, but at least one unfinished objective has no routeable task."
      end
      local turnInTask = {
        kind = "turnin",
        questID = questID,
        questTitle = turnInTitle,
        objectiveText = "Quest hand-in",
        futureTurnIn = futureTurnIn or nil,
        futureUntilAccepted = turnIn.futureUntilAccepted or nil,
        futureQuestStage = turnIn.futureUntilAccepted or nil,
        plannedForAvailableQuestID = turnIn.futureUntilAccepted and questID or nil,
        routeKey = "quest-turnin:" .. tostring(questID),
        requiredStopKeys = requiredStopKeys,
        targetName = targetName,
        questXPBase = questXPBase,
        questXPLevel = questXPLevel,
        points = #points > 0 and points or nil,
        details = futureTurnIn and {
          "Future hand-in; this task becomes routeable after every unfinished objective has a routeable task.",
          sources.questXPDetail(questID, sources.playerLevel),
        } or { sources.questXPDetail(questID, sources.playerLevel) },
      }
      if turnIn.futureUntilAccepted then
        turnInTask.afterRouteKey =
          type(options.pickupRouteKeys) == "table" and options.pickupRouteKeys[questID]
          or "quest-accept:" .. tostring(questID)
      end
      AddUnmapped(unmapped, "Quest turn-ins",
        turnInTitle,
        reason, turnInTask)
    end
    progress(string.format("Resolving quest hand-ins (%d/%d)...",
      turnInIndex, totalQuests))
  end
  for parentQuestID, childQuestIDs in pairs(childQuestPrerequisitesByQuest) do
    local parentTurnIn = routeableTurnInByQuestID[parentQuestID]
    if parentTurnIn and parentTurnIn.futureTurnIn then
      local blockedChildID
      for childQuestID in pairs(childQuestIDs) do
        local childTurnIn = routeableTurnInByQuestID[childQuestID]
        if childTurnIn then
          parentTurnIn.requiredStopKeys[#parentTurnIn.requiredStopKeys + 1] =
            childTurnIn.routeKey
        else
          blockedChildID = childQuestID
          break
        end
      end
      if blockedChildID then
        for index = #stops, 1, -1 do
          if stops[index] == parentTurnIn then
            table.remove(stops, index)
            break
          end
        end
        routeableTurnInByQuestID[parentQuestID] = nil
        missing = missing + 1
        AddUnmapped(unmapped, "Quest turn-ins", parentTurnIn.questTitle,
          string.format(
            "The future hand-in also depends on child quest #%d, which has no routeable hand-in task.",
            blockedChildID), {
            kind = "turnin",
            questID = parentQuestID,
            questTitle = parentTurnIn.questTitle,
            objectiveText = "Quest hand-in",
            futureTurnIn = true,
            questXPBase = parentTurnIn.questXPBase,
            questXPLevel = parentTurnIn.questXPLevel,
            details = parentTurnIn.details,
          })
      end
    end
  end
  local questLevelByID = {}
  local questLevelProvider = sources.getQuestLevelProvider and sources.getQuestLevelProvider()
  local function applyQuestLevel(task)
    if type(task) ~= "table" then return end
    local questID = tonumber(task.questID)
    if not questID or task.questLevel ~= nil then return end
    local questLevel = questLevelByID[questID]
    if questLevel == nil then
      if questLevelProvider then
        local questOK, quest = pcall(
          questLevelProvider.GetQuest, questLevelProvider, questID)
        if questOK and type(quest) == "table" then
          local level = tonumber(quest.questLevel or quest.level)
          if Number(level) and level >= 0 then questLevel = level end
        end
      end
      if not Number(questLevel) and sources.questXPReward then
        local rewardOK, _, level = pcall(sources.questXPReward, questID)
        if rewardOK and Number(tonumber(level)) then
          questLevel = tonumber(level)
        end
      end
      questLevelByID[questID] = Number(questLevel) and questLevel or false
    end
    if questLevel ~= false then task.questLevel = questLevel end
  end
  for _, stop in ipairs(stops) do applyQuestLevel(stop) end
  for _, row in ipairs(unmapped) do
    applyQuestLevel(type(row) == "table" and row.task)
  end
  -- A pickup whose starter is inside a dungeon carries its region directly.
  for _, pickup in ipairs(options.dungeonStarterPickups or {}) do
    local region = ResolveDungeonRegion(tonumber(pickup.questID), pickup.points)
    ApplyDungeonRegion(pickup, region)
  end
  local function applyQuestStatus(fieldName, getStatus)
    if type(getStatus) ~= "function" then return end
    local statusByQuestID = {}
    for _, stop in ipairs(stops) do
      local questID = tonumber(stop.questID)
      if questID and stop[fieldName] == nil then
        local status = statusByQuestID[questID]
        if status == nil then
          status = getStatus(questID)
          if type(status) == "boolean" then
            statusByQuestID[questID] = status
          end
        end
        if type(status) == "boolean" then
          stop[fieldName] = status
        end
      end
    end
  end
  applyQuestStatus("isEliteQuest", sources.isEliteQuest)
  applyQuestStatus("isDungeonQuest", sources.isDungeonQuest)
  return stops, missing, nil, unmapped
end

-- Fully precollectable same-giver quests wait for their items, then accept
-- and hand in together. Actual hand-in-only quests still omit acceptance.
-- Returns only the pickups removed for hand-in-only quests.
function Collector.PrepareSameGiverQuests(pickups, futureStops, unmapped,
    precollectRequirements, objectiveFreeQuestIDs, dungeonStarterPickups)
  local merged, candidates = {}, {}
  for _, stop in ipairs(dungeonStarterPickups or {}) do merged[stop] = false end
  for _, stop in ipairs(pickups) do
    stop.pairedTurnInKey = nil
    stop.pairedRequiredStopKeys = nil
    local questID = tonumber(stop.questID)
    if questID and (stop.sameGiver == true or stop.handInAtStarter == true)
      and merged[stop] == nil
      and (precollectRequirements[questID] or objectiveFreeQuestIDs[questID]) then
      candidates[questID] = { pickup = stop }
    end
  end
  for _, row in ipairs(unmapped or {}) do
    local task = type(row) == "table" and row.task
    local questID = type(task) == "table"
      and tonumber(task.plannedForAvailableQuestID or task.questID)
    if questID then candidates[questID] = nil end
  end
  for _, stop in ipairs(futureStops) do
    local candidate = candidates[tonumber(stop.questID)]
    if candidate then
      if stop.kind == "turnin" and stop.futureUntilAccepted then
        candidate.turnIn = stop
      elseif not (stop.kind == "objective" and stop.preQuestCollectible) then
        candidates[tonumber(stop.questID)] = nil
      end
    end
  end
  for questID, candidate in pairs(candidates) do
    local pickup, turnIn = candidate.pickup, candidate.turnIn
    if turnIn and pickup.handInAtStarter ~= true then
      pickup.pairedTurnInKey = turnIn.routeKey
      local requiredStopKeys, seen = {}, {}
      for _, stop in ipairs({ pickup, turnIn }) do
        for _, key in ipairs(stop.requiredStopKeys or {}) do
          if key ~= pickup.routeKey and not seen[key] then
            requiredStopKeys[#requiredStopKeys + 1] = key
            seen[key] = true
          end
        end
      end
      pickup.pairedRequiredStopKeys = #requiredStopKeys > 0 and requiredStopKeys or nil
    elseif turnIn then
      merged[pickup] = true
      local requiredStopKeys = {}
      for _, key in ipairs(turnIn.requiredStopKeys or {}) do
        if key ~= pickup.routeKey then requiredStopKeys[#requiredStopKeys + 1] = key end
      end
      for _, key in ipairs(pickup.requiredStopKeys or {}) do
        requiredStopKeys[#requiredStopKeys + 1] = key
      end
      turnIn.requiredStopKeys = #requiredStopKeys > 0 and requiredStopKeys or nil
      turnIn.handInOnly = true
      turnIn.futureTurnIn = nil
      turnIn.futureUntilAccepted = nil
      turnIn.precollectItemRequirements = precollectRequirements[questID]
      turnIn.objectiveFree = objectiveFreeQuestIDs[questID] or nil
      turnIn.requiredPlayerLevel = turnIn.requiredPlayerLevel or pickup.requiredPlayerLevel
      turnIn.isEliteQuest = turnIn.isEliteQuest or pickup.isEliteQuest
      turnIn.objectiveText = "Hand in quest (no pickup needed)"
      local details = { "The giver takes the quest items directly; the quest never enters the quest log." }
      for _, detail in ipairs(turnIn.details or {}) do
        if detail ~= "Future hand-in; navigate only after all quest objectives are complete." then
          details[#details + 1] = detail
        end
      end
      turnIn.details = details
    end
  end
  for stop, value in pairs(merged) do
    if value ~= true then merged[stop] = nil end
  end
  return merged, {}
end

function Collector.AttachFutureStages(availableStops, projection, baseStops, sources)
  local questIDs, pickupRouteKeys, seen = {}, {}, {}
  local pickups, roots, rootSeen = {}, {}, {}
  local existingPickups, routeableTurnIns = {}, {}

  local function addRoot(questID)
    if not rootSeen[questID] then
      roots[#roots + 1] = questID
      rootSeen[questID] = true
    end
  end

  local function stateHasQuest(state, field, questID)
    local quests = type(state) == "table" and state[field]
    if type(quests) ~= "table" then return false end
    local value = quests[questID]
    if value == nil then value = quests[tostring(questID)] end
    return value == true or value == 1 or type(value) == "table"
  end

  local function addRequiredStopKey(stop, routeKey)
    if type(routeKey) ~= "string" then return end
    stop.requiredStopKeys = stop.requiredStopKeys or {}
    for _, existingKey in ipairs(stop.requiredStopKeys) do
      if existingKey == routeKey then return end
    end
    stop.requiredStopKeys[#stop.requiredStopKeys + 1] = routeKey
  end

  for _, stop in ipairs(baseStops or {}) do
    local questID = tonumber(stop.questID)
    if questID and stop.kind == "availableQuest" then
      existingPickups[questID] = existingPickups[questID] or stop
    elseif questID and stop.kind == "turnin" then
      routeableTurnIns[questID] = true
      addRoot(questID)
    end
  end
  for _, stop in ipairs(availableStops or {}) do
    local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
    if questID then
      stop.routeKey = stop.routeKey or ("quest-accept:" .. tostring(questID))
      existingPickups[questID] = stop
      pickups[#pickups + 1] = stop
      addRoot(questID)
      if not seen[questID] then
        questIDs[#questIDs + 1] = questID
        pickupRouteKeys[questID] = stop.routeKey
        seen[questID] = true
      end
    end
  end

  local chainQuestIDs, chainQuestSeen, predecessorByQuestID = {}, {}, {}
  local plannedTurnIns = {}
  for questID in pairs(routeableTurnIns) do plannedTurnIns[questID] = true end
  for questID in pairs(existingPickups) do
    if not stateHasQuest(projection and projection.state, "completedQuests", questID) then
      plannedTurnIns[questID] = true
    end
  end
  local provider = type(projection) == "table" and projection.provider
  local projectedState = type(projection) == "table" and projection.state
  local chainWarning
  if type(provider) == "table" and type(provider.GetQuest) == "function"
    and type(projectedState) == "table" then
    local function getQuest(questID)
      local ok, quest = pcall(provider.GetQuest, provider, questID)
      if not ok then
        chainWarning = "Quest-chain data could not be read: " .. tostring(quest)
        return nil
      end
      return type(quest) == "table" and quest or nil
    end
    for _, rootQuestID in ipairs(roots) do
      local currentQuestID = rootQuestID
      local currentQuest = getQuest(currentQuestID)
      local pathSeen = { [currentQuestID] = true }
      -- Out-of-window chain quests are collected only when a later chain
      -- quest depends on them.
      local pendingOutside = {}
      local function collectPending()
        for _, chainQuestID in ipairs(pendingOutside) do
          if not chainQuestSeen[chainQuestID] then
            chainQuestIDs[#chainQuestIDs + 1] = chainQuestID
            chainQuestSeen[chainQuestID] = true
          end
        end
        pendingOutside = {}
      end
      while currentQuest do
        local nextQuestID = tonumber(currentQuest.nextQuestInChain)
        if not Number(nextQuestID) or nextQuestID <= 0
          or nextQuestID ~= math.floor(nextQuestID) or pathSeen[nextQuestID] then
          break
        end
        pathSeen[nextQuestID] = true
        local predecessorQuestID = currentQuestID
        if not predecessorByQuestID[nextQuestID] then
          predecessorByQuestID[nextQuestID] = predecessorQuestID
        end
        if stateHasQuest(projectedState, "completedQuests", nextQuestID) then
          plannedTurnIns[nextQuestID] = false
          pendingOutside = {}
        elseif stateHasQuest(projectedState, "activeQuests", nextQuestID) then
          plannedTurnIns[nextQuestID] = routeableTurnIns[nextQuestID] == true
          pendingOutside = {}
        elseif existingPickups[nextQuestID] then
          plannedTurnIns[nextQuestID] = routeableTurnIns[nextQuestID] == true
            or seen[nextQuestID] == true
          collectPending()
        else
          local outsideWindow = false
          if sources.maximumQuestLevel then
            local nextQuest = getQuest(nextQuestID)
            local questLevel = nextQuest and (nextQuest.questLevel or nextQuest.level)
            outsideWindow = ToDo.RouteConstraints.WithinPlanningWindow(
              questLevel, sources.maximumQuestLevel) == false
          end
          -- Keep the dependency even when its pickup is outside the window.
          plannedTurnIns[nextQuestID] = true
          pendingOutside[#pendingOutside + 1] = nextQuestID
          if not outsideWindow then collectPending() end
        end
        currentQuestID = nextQuestID
        currentQuest = getQuest(currentQuestID)
        if chainWarning then break end
      end
      if chainWarning then break end
    end
  end

  if chainWarning then return nil, 0, chainWarning, {} end
  if #chainQuestIDs > 0 then
    local chainStops, collectionWarning = sources.collectStarters(projectedState, chainQuestIDs)
    if type(chainStops) ~= "table" then
      return nil, 0, collectionWarning or "Quest-chain pickup data is unavailable.", {}
    end
    chainWarning = collectionWarning
    local chainPickupsByQuestID = {}
    for _, stop in ipairs(chainStops) do
      local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
      if questID then chainPickupsByQuestID[questID] = stop end
    end
    for _, questID in ipairs(chainQuestIDs) do
      local stop = chainPickupsByQuestID[questID]
      local predecessorQuestID = predecessorByQuestID[questID]
      local predecessorComplete = predecessorQuestID
        and stateHasQuest(projectedState, "completedQuests", predecessorQuestID)
      local predecessorRouteable = not predecessorQuestID or predecessorComplete
        or plannedTurnIns[predecessorQuestID] == true
      local predecessorPickupMissing = predecessorQuestID
        and chainQuestSeen[predecessorQuestID]
        and not chainPickupsByQuestID[predecessorQuestID]
      if stop and predecessorRouteable and not predecessorPickupMissing then
        stop.routeKey = "quest-accept:" .. tostring(questID)
        stop.futureQuestStage = true
        if plannedTurnIns[predecessorQuestID] then
          addRequiredStopKey(stop, "quest-turnin:" .. tostring(predecessorQuestID))
        end
        pickups[#pickups + 1] = stop
        existingPickups[questID] = stop
        plannedTurnIns[questID] = true
        if not seen[questID] then
          questIDs[#questIDs + 1] = questID
          pickupRouteKeys[questID] = stop.routeKey
          seen[questID] = true
        end
      else
        plannedTurnIns[questID] = false
        if not stop then
          chainWarning = chainWarning or string.format(
            "Quest-chain pickup for quest #%d has no routeable starter location.",
            questID)
        end
      end
    end
  end

  for questID, stop in pairs(existingPickups) do
    local predecessorQuestID = predecessorByQuestID[questID]
    if predecessorQuestID and plannedTurnIns[predecessorQuestID] then
      stop.questChainPredecessorID = predecessorQuestID
      addRequiredStopKey(stop, "quest-turnin:" .. tostring(predecessorQuestID))
    end
  end

  if #questIDs == 0 then return availableStops or {}, 0, chainWarning, {} end

  local dungeonStarterPickups = {}
  for _, stop in ipairs(pickups) do
    for _, point in ipairs(type(stop.points) == "table" and stop.points or {}) do
      if type(point) == "table" and point.questieDungeonEntrance == true then
        dungeonStarterPickups[#dungeonStarterPickups + 1] = stop
        break
      end
    end
  end
  local precollectRequirements, objectiveFreeQuestIDs = {}, {}
  local futureStops, missing, reason, unmapped = sources.collectFutureStops({
      futureQuestIDs = questIDs,
      pickupRouteKeys = pickupRouteKeys,
      dungeonStarterPickups = dungeonStarterPickups,
      precollectRequirements = precollectRequirements,
      objectiveFreeQuestIDs = objectiveFreeQuestIDs,
    })
  if type(futureStops) ~= "table" then
    return nil, missing, reason, unmapped
  end
  local precollectRouteKeysByQuest = {}
  for _, stop in ipairs(futureStops) do
    local questID = stop.kind == "objective"
      and stop.preQuestCollectible == true
      and tonumber(stop.plannedForAvailableQuestID or stop.questID)
    if questID and type(stop.routeKey) == "string" then
      local routeKeys = precollectRouteKeysByQuest[questID]
      if not routeKeys then
        routeKeys = {}
        precollectRouteKeysByQuest[questID] = routeKeys
      end
      routeKeys[#routeKeys + 1] = stop.routeKey
    end
  end
  for _, pickup in ipairs(pickups) do
    local questID = tonumber(pickup.questID)
    for _, routeKey in ipairs(precollectRouteKeysByQuest[questID] or {}) do
      addRequiredStopKey(pickup, routeKey)
    end
  end
  local handInOnlyPickups, withdrawnQuestIDs = Collector.PrepareSameGiverQuests(
    pickups, futureStops, unmapped, precollectRequirements,
    objectiveFreeQuestIDs, dungeonStarterPickups)
  local combined = {}
  for _, stop in ipairs(pickups) do
    local questID = stop.kind == "availableQuest" and tonumber(stop.questID)
    if questID and objectiveFreeQuestIDs[questID] then
      stop.objectiveFree = true
    end
    if questID and precollectRequirements[questID] then
      stop.precollectItemRequirements = precollectRequirements[questID]
    end
    if not handInOnlyPickups[stop] then combined[#combined + 1] = stop end
  end
  for _, stop in ipairs(futureStops) do
    if not withdrawnQuestIDs[tonumber(stop.questID)] then
      combined[#combined + 1] = stop
    end
  end
  return combined, missing, chainWarning, unmapped
end
