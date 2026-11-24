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
  local fallbackOption = sources.itemFallback
  local itemProgress = sources.itemProgress or QuestObjectiveRules.ItemProgress
  local function cluster(points)
    return QuestObjectiveRules.ClusterPoints(points, sources.clusterRadius)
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
    if questID then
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
  local satisfiedFutureObjectivesByQuest = {}

  -- Aggregate parent objectives may be rewards from child quests, not lootable items.
  local function childRewardObjectiveStops(parentQuestID, rewardItemID, parentTitle,
      fallbackOption, progressCallback)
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
                  pageGoal.id, progressCallback, fallbackOption.categories,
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
                sources.itemCandidates(
                  itemSources, fallbackOption.categories, pageGoalPoints)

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
                  objectiveTaskType = "collect",
                  questTitle = childTitle,
                  objectiveText = label,
                  mobTargetNames = #fallbackOption.categories > 0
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
    stops[#stops + 1] = stop
  end
  -- Each learned recipe for an objective item is an optional chain: gather
  -- every reagent, then craft at the recipe's station. Holding the crafted
  -- item completes the objective without visiting its own locations.
  local function AddCraftChain(objectiveStop, crafts, itemID, required, current)
    local missingCount = math.max(0, (required or 1) - (current or 0))
    if missingCount <= 0 or not objectiveStop.routeKey then return 0 end
    local added = 0
    for _, craft in ipairs(crafts) do
      local recipe = craft.recipe
      local craftCount = math.ceil(missingCount / recipe.outputQuantity)
      local craftKey = "craft:" .. objectiveStop.routeKey .. ":" .. tostring(recipe.recipeID)
      local reagentTotals, reagentStops, obtainable = {}, {}, true
      for _, reagent in ipairs(recipe.reagents) do
        local total = reagent.count * craftCount
        local owned = sources.bagCount and sources.bagCount(reagent.itemID) or 0
        local reagentName = sources.getItemName and sources.getItemName(reagent.itemID)
          or sources.getItemField and sources.getItemField(reagent.itemID, "name")
          or ("item #" .. tostring(reagent.itemID))
        reagentTotals[#reagentTotals + 1] = { itemID = reagent.itemID, count = total }
        if owned < total then
          local reagentSources = sources.itemSources and sources.itemSources(
            reagent.itemID, progress, fallbackOption.categories, false)
          local points = reagentSources and sources.itemCandidates(
            reagentSources, fallbackOption.categories, {}) or {}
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
          reagentStops[#reagentStops + 1] = {
            kind = "craftReagent",
            questID = objectiveStop.questID,
            questTitle = objectiveStop.questTitle,
            questLevel = objectiveStop.questLevel,
            goalOptional = true,
            objectiveText = string.format("Gather %s x%d for %s", reagentName, total,
              tostring(recipe.name)),
            objectiveTaskType = "collect",
            objectiveItemID = reagent.itemID,
            inventoryTracked = true,
            objectiveRequired = total,
            objectiveCurrent = owned,
            objectiveCurrentKnown = true,
            progressText = string.format("%d/%d", owned, total),
            mobTargetNames = reagentSources.questieMobDropNames,
            mobXPTargets = mobXPTargets,
            mobXPRequireTargetID = true,
            routeCandidates = points,
            points = cluster(points),
            craftObjectiveKey = objectiveStop.routeKey,
            craftGoalItemID = itemID,
            craftGoalRequired = required,
            details = { "Optional crafting step for " .. tostring(objectiveStop.questTitle) .. "." },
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
  local dungeonEntriesByKey = {}
  -- Adds (once per dungeon) the entry stop for a quest whose work is inside a
  -- dungeon. OneForAll's quest mapping wins; QuestieDB entrance points from an
  -- in-dungeon NPC/object are the fallback.
  local function EnsureDungeonEntry(questID, questTitle, questieEntrancePoints)
    local entry = {}
    if sources.dungeonEntrancePoints then
      entry.points, entry.reason, entry.detail = sources.dungeonEntrancePoints(questID)
    end
    if type(entry.points) == "table" and #entry.points > 0 then
      local entrance = entry.points[1]
      entry.name = entrance.dungeonName or entrance.name or entrance.n
      entry.key = entrance.dungeonKey
    else
      entry.points = {}
      for _, point in ipairs(questieEntrancePoints or {}) do
        if point.questieDungeonEntrance == true and point.questieDungeonID ~= nil then
          entry.points[#entry.points + 1] = point
        end
      end
      if #entry.points == 0 then return entry end
      entry.name = entry.points[1].questieDungeonName
      entry.key = entry.points[1].dungeonKey
        or "questie:" .. tostring(entry.points[1].questieDungeonID)
      entry.detail = "QuestieDB places this quest's NPC inside "
        .. tostring(entry.name or "a dungeon") .. "; routing to its entrance."
    end
    entry.routeKey = "dungeon-entry:" .. tostring(entry.key or entry.name or questID)
    if not dungeonEntriesByKey[entry.routeKey] then
      stops[#stops + 1] = {
        kind = "dungeonEntry",
        sourceKind = "dungeonEntry",
        routeKey = entry.routeKey,
        dungeonKey = entry.key,
        prerequisiteOnly = true,
        questID = questID,
        questTitle = questTitle,
        dungeonName = entry.name,
        objectiveText = "Enter " .. tostring(entry.name or "the dungeon"),
        details = { entry.detail },
        routeCandidates = entry.points,
        points = cluster(entry.points),
      }
      dungeonEntriesByKey[entry.routeKey] = true
    end
    return entry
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
      local matches, matchedObjectives = MatchQuestGoals(
        goals, objectives, nil, questieObjectiveData, sources.getItemName)
      local unresolvedGoals = 0
      local allFutureObjectivesSatisfied = futureQuest and hasTaskPlan or false
      local clientFallbackObjectiveCount = 0
      local dungeonEntry = {}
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
        dungeonEntry = EnsureDungeonEntry(questID, questTitle)
      end
      for goalIndex, goal in ipairs(goals) do
        local objectiveIndex = matches[goalIndex]
        local objective = objectiveIndex and objectives[objectiveIndex]
        local itemSources
        if goal.kind == "item" and Number(tonumber(goal.id))
          and sources.itemSources then
          itemSources = sources.itemSources(
            goal.id, progress, fallbackOption.categories,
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
        if type(goal) == "table" and not objectiveFinished and not itemSatisfied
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
            and (sources.itemFallbackIncludes(fallbackOption, "farming")
              or fallbackOption.id == "none")
            and QuestObjectiveRules.ItemMobDetails(itemSources)
          local objectiveTitle = label
            .. (itemMobDetails and (" - " .. itemMobDetails) or "")
          local objectiveDetails = {}
          local mobXPTargets, mobXPReason
          local mobTargetIDs = QuestObjectiveRules.MobTargetIDs(
            goal, objectiveData, itemSources)
          if #mobTargetIDs > 0 and (isMobObjective or goal.kind == "item")
            and (goal.kind ~= "item"
              or sources.itemFallbackIncludes(fallbackOption, "farming")
              or fallbackOption.id == "none")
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
            for _, point in ipairs(type(plan.extraObjectivePoints) == "table"
              and plan.extraObjectivePoints or {}) do
              extraFarmingPoints[#extraFarmingPoints + 1] = point
            end
            points, itemSourceDetailsByCategory = sources.itemCandidates(
              itemSources, fallbackOption.categories, extraFarmingPoints)
            if itemSources and type(itemSources.crafts) == "table"
              and (not futureQuest or itemSources.precollectable == true) then
              crafts = itemSources.crafts
            end
            if #points == 0 and itemSources then
              for _, category in ipairs(fallbackOption.categories) do
                local details = itemSources.fallbackDetails
                  and itemSources.fallbackDetails[category]
                for _, detail in ipairs(type(details) == "table" and details or {}) do
                  objectiveDetails[#objectiveDetails + 1] = detail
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
          if #points > 0 and dungeonEntry.routeKey then
            objectiveDetails[#objectiveDetails + 1] = "This objective is inside "
              .. tostring(dungeonEntry.name) .. "; travel via the dungeon entrance."
          end
          local craftOnly = #points == 0 and #crafts > 0
          local childPageTasks, childPageUnmapped, childPageHandled = {}, {}, false
          if #points == 0 and not craftOnly and goal.kind == "item"
            and Number(tonumber(goal.id)) then
            childPageTasks, childPageUnmapped, childPageHandled =
              childRewardObjectiveStops(questID, tonumber(goal.id),
                questTitle, fallbackOption, progress)
          end
          local assumedQuestHandIn
          if not childPageHandled and #points == 0 and not craftOnly
            and not dungeonEntry.routeKey then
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
            if #points > 0 then
              assumedQuestHandIn = true
              objectiveDetails[#objectiveDetails + 1] =
                "Objective location unavailable; assuming the quest hand-in location."
            else
              objectiveDetails[#objectiveDetails + 1] =
                "Objective location unavailable, and no quest hand-in location is available to assume."
            end
          end
          local heldOnly = not childPageHandled and #points == 0 and not craftOnly
            and heldCoversFutureItem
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
                  questTitle = childTitle,
                  objectiveText = childUnmapped.objectiveText,
                afterRouteKey = dungeonEntry.routeKey,
                })
            end
            matchedObjectives[objectiveIndex] = true
          elseif #points > 0 or craftOnly or heldOnly then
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
                and (sources.itemFallbackIncludes(fallbackOption, "farming")
                  or fallbackOption.id == "none")
                and itemSources and itemSources.questieMobDropNames or extraObjectiveNames,
              mobXPTargets = mobXPTargets,
              mobXPRequireTargetID = goal.kind == "item",
              progressText = progressText,
              details = #objectiveDetails > 0 and objectiveDetails or nil,
              itemSourceBaseDetails = itemSourceDetailsByCategory
                and objectiveDetails or nil,
              itemSourceDetailsByCategory = itemSourceDetailsByCategory,
              itemSourceItemID = itemSourceDetailsByCategory and tonumber(goal.id) or nil,
              requiredStopKeys = dungeonEntry.routeKey and { dungeonEntry.routeKey } or nil,
              routeCandidates = points,
              points = cluster(points),
              objectiveRouteIdentity = "goal:" .. tostring(goalIndex),
              assumedQuestHandIn = assumedQuestHandIn,
              noLocation = (craftOnly or heldOnly) or nil,
            }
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
          elseif dungeonEntry.routeKey then
            objectiveDetails[#objectiveDetails + 1] = "No in-dungeon coordinates are known; "
              .. "enter " .. tostring(dungeonEntry.name)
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
              requiredStopKeys = { dungeonEntry.routeKey },
              requiredDungeonKey = dungeonEntry.key or dungeonEntry.routeKey,
              requiredZoneName = dungeonEntry.name,
              noLocation = true,
              points = {},
              objectiveRouteIdentity = "goal:" .. tostring(goalIndex),
            }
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
            if goal.kind == "item" and #fallbackOption.categories == 0 then
              reason = "QuestieDB has no objective markers, and item-source fallbacks are disabled."
            end
            if trackerReason then reason = reason .. " " .. trackerReason end
            if extraObjectiveReason then reason = reason .. " " .. extraObjectiveReason end
            if #objectiveDetails > 0 then
              reason = reason .. " " .. table.concat(objectiveDetails, " ")
            end
            if dungeonEntry.routeKey then
              reason = reason .. " This objective is inside " .. tostring(dungeonEntry.name)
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
              afterRouteKey = dungeonEntry.routeKey,
              objectiveRouteIdentity = "goal:" .. tostring(goalIndex),
            }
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
                details = dungeonEntry.routeKey and {
                  "This objective is inside " .. tostring(dungeonEntry.name)
                    .. "; travel via the dungeon entrance.",
                } or nil,
                requiredStopKeys = dungeonEntry.routeKey and { dungeonEntry.routeKey } or nil,
                points = { target.point },
              }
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
        if not matchedObjectives[objectiveIndex] and not QuestObjectiveRules.IsComplete(objective) then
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
                extraObjectiveNames and
                  "Using QuestieDB extra-objective mob references and NPC spawn locations."
                  or trackerReason
                  or                   "Using Questie's tracker map markers; no matching QuestieDB source goal was identified.",
                dungeonEntry.routeKey and ("This objective is inside "
                  .. tostring(dungeonEntry.name)
                  .. "; travel via the dungeon entrance.") or nil,
              },
              requiredStopKeys = dungeonEntry.routeKey and { dungeonEntry.routeKey } or nil,
              routeCandidates = trackerPoints,
              points = cluster(trackerPoints),
            }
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
            if dungeonEntry.routeKey then
              reason = reason .. " This objective is inside " .. tostring(dungeonEntry.name)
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
              afterRouteKey = dungeonEntry.routeKey,
            }
            applyTaskMetadata(task, nil,
              type(questieObjectiveData) == "table"
                and questieObjectiveData[tonumber(objective.index) or objectiveIndex],
              objective, goals, matches, objectiveIndex)
            AddUnmapped(unmapped, "Quest objectives",
              string.format("%s — %s", questTitle, label), reason, task)
          end
        end
      end
      local siblingLocations = {}
      local needsSibling = #unmapped >= firstQuestUnmappedIndex
      for stopIndex = firstQuestStopIndex, #stops do
        local stop = stops[stopIndex]
        if stop.kind == "objective" and tonumber(stop.questID) == questID
          and (stop.assumedQuestHandIn or stop.noLocation and not stop.requiresHeldItem) then
          needsSibling = true
        end
        if stop.kind == "objective" and tonumber(stop.questID) == questID
          and stop.questObjectiveIndex and not stop.assumedQuestHandIn
          and not stop.noLocation and type(stop.points) == "table" then
          siblingLocations[#siblingLocations + 1] = {
            index = stop.questObjectiveIndex,
            points = stop.routeCandidates or stop.points,
          }
        end
      end
      for goalIndex, goal in ipairs(goals) do
        local objectiveIndex = matches[goalIndex] or tonumber(goal.objectiveIndex)
        local objective = objectiveIndex and objectives[objectiveIndex]
        if needsSibling and objectiveIndex
          and (not objective or QuestObjectiveRules.IsComplete(objective)) then
          local points = {}
          for _, candidate in ipairs(type(goal.points) == "table" and goal.points or {}) do
            local point = sources.candidatePoint(candidate, goal.label)
            if point then points[#points + 1] = point end
          end
          if goal.kind == "item" and sources.itemSources and sources.itemCandidates then
            local itemSources = sources.itemSources(
              goal.id, progress, fallbackOption.categories,
              sources.pvpQuestStatus(questID) == true)
            points = sources.itemCandidates(itemSources, fallbackOption.categories, points)
          end
          local extra = type(plan.extraObjectiveLocationsByIndex) == "table"
            and plan.extraObjectiveLocationsByIndex[
              objective and tonumber(objective.index) or objectiveIndex]
          for _, point in ipairs(type(extra) == "table" and extra.points or {}) do
            points[#points + 1] = point
          end
          if objective then
            for _, point in ipairs(clientObjectivePoints(snapshot, objective.key, false)) do
              points[#points + 1] = point
            end
          end
          siblingLocations[#siblingLocations + 1] = {
            index = objective and tonumber(objective.index) or objectiveIndex, points = points,
          }
        end
      end
      local function assumeSiblingLocation(stop)
        local points = QuestObjectiveRules.SiblingObjectivePoints(
          siblingLocations, stop.questObjectiveIndex)
        if #points == 0 then return false end
        stop.routeCandidates = points
        stop.points = cluster(points)
        stop.assumedQuestHandIn = nil
        stop.assumedSiblingObjective = true
        stop.noLocation = nil
        stop.details = stop.details or {}
        for index = #stop.details, 1, -1 do
          if stop.details[index] == "Objective location unavailable; assuming the quest hand-in location." then
            table.remove(stop.details, index)
          end
        end
        stop.details[#stop.details + 1] =
          "Objective location unavailable; assuming it is near another objective of this quest."
        return true
      end
      for stopIndex = firstQuestStopIndex, #stops do
        local stop = stops[stopIndex]
        if stop.kind == "objective" and tonumber(stop.questID) == questID
          and stop.questObjectiveIndex and not stop.requiresHeldItem
          and (stop.assumedQuestHandIn or stop.noLocation) then
          assumeSiblingLocation(stop)
        end
      end
      for index = #unmapped, firstQuestUnmappedIndex, -1 do
        local row, task = unmapped[index], unmapped[index].task
        if type(task) == "table" and task.kind == "objective"
          and tonumber(task.questID) == questID and task.questObjectiveIndex
          and assumeSiblingLocation(task) then
          if task.afterRouteKey then
            task.requiredStopKeys = { task.afterRouteKey }
            task.afterRouteKey = nil
          end
          AddObjectiveStop(task)
          addedForQuest = addedForQuest + 1
          missing = missing - 1
          table.remove(unmapped, index)
        end
      end
      if #unmapped < firstQuestUnmappedIndex then
        unmappedObjectivesByQuest[questID] = nil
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
        -- A dungeon entry is shared by every quest inside; it is not a stage
        -- of whichever quest happened to create it.
        if stop.kind ~= "dungeonEntry" then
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
    if turnIn.alsoReady and type(snapshot) == "table"
      and snapshot.onQuest == true and snapshot.complete == true then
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
    local handInDungeonEntry = #points > 0 and usedDungeonEntrance
      and not futurePrerequisiteMissing
      and EnsureDungeonEntry(questID, turnInTitle, points) or {}
    local requiredStopKeys = futureTurnIn and objectiveRouteKeys or nil
    if handInDungeonEntry.routeKey then
      requiredStopKeys = { handInDungeonEntry.routeKey }
      for _, key in ipairs(futureTurnIn and objectiveRouteKeys or {}) do
        if key ~= handInDungeonEntry.routeKey then
          requiredStopKeys[#requiredStopKeys + 1] = key
        end
      end
    end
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
        requiredDungeonKey = handInDungeonEntry.key or handInDungeonEntry.routeKey,
        requiredZoneName = handInDungeonEntry.name,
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
        questXPBase = questXPBase,
        questXPLevel = questXPLevel,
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
  for _, stop in ipairs(stops) do
    local questID = tonumber(stop.questID)
    if questID and stop.questLevel == nil then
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
      if questLevel ~= false then stop.questLevel = questLevel end
    end
  end
  -- A pickup whose starter (or starter item's source) is inside a dungeon can
  -- only happen after entering it.
  for _, pickup in ipairs(options.dungeonStarterPickups or {}) do
    local entry = EnsureDungeonEntry(tonumber(pickup.questID), pickup.questTitle, pickup.points)
    if entry.routeKey then
      local keys = pickup.requiredStopKeys or {}
      local present = false
      for _, key in ipairs(keys) do present = present or key == entry.routeKey end
      if not present then keys[#keys + 1] = entry.routeKey end
      pickup.requiredStopKeys = keys
      pickup.requiredDungeonKey = entry.key or entry.routeKey
      pickup.requiredZoneName = entry.name
    end
  end
  if type(sources.isEliteQuest) == "function" then
    local eliteStatusByQuestID = {}
    for _, stop in ipairs(stops) do
      local questID = tonumber(stop.questID)
      if questID and stop.isEliteQuest == nil then
        local isEliteQuest = eliteStatusByQuestID[questID]
        if isEliteQuest == nil then
          isEliteQuest = sources.isEliteQuest(questID)
          if type(isEliteQuest) == "boolean" then
            eliteStatusByQuestID[questID] = isEliteQuest
          end
        end
        if type(isEliteQuest) == "boolean" then
          stop.isEliteQuest = isEliteQuest
        end
      end
    end
  end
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
      elseif not (stop.kind == "objective" and stop.preQuestCollectible)
        and stop.kind ~= "dungeonEntry" then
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
  -- A book hand-in quest can never be accepted, so when it cannot become a
  -- hand-in-only task it is withdrawn rather than offered as a pickup.
  local withdrawn = {}
  for _, stop in ipairs(pickups) do
    local questID = tonumber(stop.questID)
    if stop.bookHandIn == true and not merged[stop] and questID then
      merged[stop] = true
      withdrawn[questID] = true
      if type(unmapped) == "table" then
        unmapped[#unmapped + 1] = {
          title = stop.questTitle or ("Quest #" .. tostring(questID)),
          reason = "This book hand-in quest is only offered while the book is in bags, "
            .. "but the book has no routeable location.",
          objectiveText = "Collect the book, then hand it in",
          task = { kind = "turnin", questID = questID, questTitle = stop.questTitle },
        }
      end
    end
  end
  return merged, withdrawn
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
