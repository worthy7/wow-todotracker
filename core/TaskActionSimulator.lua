local _, ToDo = ...
ToDo = ToDo or {}

local TaskActionSimulator = {}
ToDo.TaskActionSimulator = TaskActionSimulator

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function lookup(values, id)
  if type(values) ~= "table" then return nil end
  local value = values[id]
  if value == nil then value = values[tostring(id)] end
  return value
end

local function hasQuest(values, questID)
  local value = lookup(values, questID)
  return value == true or value == 1 or type(value) == "table"
end

function TaskActionSimulator.BuildObjectiveCatalog(tasks)
  local catalog = {}
  for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
    local questID = tonumber(task.questID)
    local objectiveID = tonumber(task.questObjectiveIndex)
    local required = tonumber(task.objectiveRequired)
    if task.kind == "objective" and questID and objectiveID and required
      and questID > 0 and objectiveID > 0 and required > 0 then
      catalog[questID] = catalog[questID] or {}
      local current = tonumber(task.objectiveCurrent) or 0
      local previous = catalog[questID][objectiveID]
      if not previous or required > previous.required then
        catalog[questID][objectiveID] = {
          text = task.objectiveText,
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

function TaskActionSimulator.ItemInventoryTarget(state, task, catalog)
  local itemID, required = tonumber(task.objectiveItemID), tonumber(task.objectiveRequired)
  if task.inventoryTracked ~= true or not number(itemID) or not number(required)
    or required <= 0 then return nil end
  local reservations, total = {}, required
  local questID = tonumber(task.questID)
  for reservedQuestID, items in pairs(state.plannedItemReservations or {}) do
    local otherID = tonumber(reservedQuestID)
    local count = tonumber(lookup(items, itemID))
    if otherID and otherID ~= questID and count and count > 0 then
      reservations[otherID] = count
    end
  end
  for reservedQuestID, count in pairs(task.inventoryReservations or {}) do
    local otherID, amount = tonumber(reservedQuestID), tonumber(count)
    if otherID and otherID ~= questID and amount and amount > 0
      and not hasQuest(state.completedQuests, otherID) then
      reservations[otherID] = math.max(reservations[otherID] or 0, amount)
    end
  end
  for activeID in pairs(state.activeQuests or {}) do
    local otherID = tonumber(activeID)
    if otherID and otherID ~= questID then
      local objectives = lookup(state.questObjectives, otherID)
      local definitions = type(catalog) == "table" and lookup(catalog, otherID)
      local reserved = 0
      for objectiveID, progress in pairs(type(objectives) == "table" and objectives or {}) do
        local definition = lookup(definitions, objectiveID)
        local otherItem = type(progress) == "table" and tonumber(progress.itemID)
          or type(definition) == "table" and tonumber(definition.itemID)
        local count = type(progress) == "table" and tonumber(progress.required)
        -- Active quests are allocated first: they keep the items they hold.
        if count and type(progress) == "table" and progress.complete ~= true then
          count = math.min(count, math.max(0, tonumber(progress.current) or 0))
        end
        if otherItem == itemID and count and count > 0 then
          reserved = reserved + count
        end
      end
      if reserved > 0 then
        reservations[otherID] = math.max(reservations[otherID] or 0, reserved)
      end
    end
  end
  for _, count in pairs(reservations) do total = total + count end
  return total, reservations
end

function TaskActionSimulator.Apply(state, task, catalog, options, actionTrace)
  if type(state) ~= "table" or type(task) ~= "table" then
    return nil, nil, "A simulation state and task are required."
  end
  options = type(options) == "table" and options or {}
  local strictAvailability = options.strictAvailability == true
  local createState = options.copyOnWrite == true
    and ToDo.ActionState.Fork or ToDo.ActionState.Create
  local copied, nextState = pcall(createState, state)
  if not copied then
    return nil, nil, "Could not initialize task simulation state: " .. tostring(nextState)
  end

  local captureActions = options.captureActions ~= false
  local actions = captureActions and {} or nil
  local function recordAction(action)
    if actions then actions[#actions + 1] = action end
    if type(actionTrace) ~= "table" then return end
    local summary = {}
    for _, key in ipairs({
      "type", "questID", "objectiveID", "itemID", "count", "current",
      "required", "xpReward", "moneyReward", "level", "spellID", "flightPathID",
      "npcID", "kills",
    }) do
      if action[key] ~= nil then summary[key] = action[key] end
    end
    actionTrace[#actionTrace + 1] = summary
  end
  local function apply(action)
    local result, reason = reduceAction(nextState, action)
    if not result then
      return nil, "Could not simulate " .. tostring(task.questTitle or task.kind)
        .. ": " .. tostring(reason)
    end
    nextState = result
    recordAction(action)
    return true
  end

  local questID = tonumber(task.questID)
  -- Accepts the quest, seeding item objectives already satisfied by bag items.
  local function acceptQuest(ignoreQuestLogCapacity)
    local requiredLevel = tonumber(task.requiredPlayerLevel)
    if requiredLevel and nextState.level < requiredLevel then
      return nil, string.format("Quest requires level %d.", requiredLevel)
    end
    local objectives = type(catalog) == "table"
      and lookup(catalog, questID) or nil
    local requirements = task.precollectItemRequirements
    if type(requirements) == "table" and #requirements > 0 then
      local seededObjectives = {}
      for objectiveID, progress in pairs(type(objectives) == "table" and objectives or {}) do
        local copy = {}
        if type(progress) == "table" then
          for key, value in pairs(progress) do copy[key] = value end
        end
        seededObjectives[objectiveID] = copy
      end
      for _, requirement in ipairs(requirements) do
        if type(requirement) ~= "table" then
          return nil, "A pre-quest item requirement is invalid."
        end
        local objectiveID = tonumber(requirement.objectiveID)
        local itemID = tonumber(requirement.itemID)
        local required = tonumber(requirement.required)
        if not number(objectiveID) or objectiveID <= 0
          or objectiveID ~= math.floor(objectiveID)
          or not number(itemID) or itemID <= 0 or itemID ~= math.floor(itemID)
          or not number(required) or required <= 0 or required ~= math.floor(required) then
          return nil, "A pre-quest item requirement is missing valid IDs or counts."
        end
        local progress = seededObjectives[objectiveID] or {}
        local target = TaskActionSimulator.ItemInventoryTarget(nextState, {
          inventoryTracked = true, questID = questID,
          objectiveItemID = itemID, objectiveRequired = required,
        }, catalog) or required
        local owned = tonumber(nextState.bagItems[itemID]) or 0
        progress.itemID = itemID
        progress.current = math.min(math.max(0, owned - (target - required)), required)
        progress.required = required
        progress.complete = progress.current >= required
        seededObjectives[objectiveID] = progress
      end
      objectives = seededObjectives
    end
    return apply({
      type = "acceptQuest",
      questID = questID,
      quest = task.quest,
      objectives = objectives,
      ignoreQuestLogCapacity = ignoreQuestLogCapacity,
    })
  end

  if task.kind == "availableQuest" and questID then
    if hasQuest(nextState.activeQuests, questID)
      or hasQuest(nextState.completedQuests, questID) then
      if strictAvailability then
        return nil, nil, "Quest is already active or complete."
      end
      return nextState, actions
    end
    local ok, reason = acceptQuest(options.ignoreQuestLogCapacity == true)
    if not ok then return nil, nil, reason end
  elseif task.kind == "objective" and questID then
    local objectiveID = tonumber(task.questObjectiveIndex)
    local inventoryCollectible = task.preQuestCollectible == true
      or task.inventoryTracked == true
    local questIsActive = hasQuest(nextState.activeQuests, questID)
    if not questIsActive and task.preQuestCollectible ~= true then
      return nil, nil, "Quest is not active."
    end
    if not inventoryCollectible and not objectiveID then
      return nil, nil, "Quest objective ID is unavailable."
    end
    if inventoryCollectible then
      local itemID = tonumber(task.objectiveItemID)
      local required = tonumber(task.objectiveRequired)
      if not number(itemID) or itemID <= 0 or itemID ~= math.floor(itemID)
        or not number(required) or required <= 0 or required ~= math.floor(required) then
        return nil, nil, "Pre-quest item objective is missing a valid item ID or requirement."
      end
      if questIsActive and not objectiveID then
        return nil, nil, "Quest objective ID is unavailable."
      end
      local owned = tonumber(nextState.bagItems[itemID]) or 0
      local target = TaskActionSimulator.ItemInventoryTarget(nextState, task, catalog) or required
      local missing = math.max(0, target - owned)
      if missing > 0 and task.requiresHeldItem == true then
        return nil, nil, "The objective item must be crafted before this objective completes."
      end
      if missing > 0 then
        local ok, reason = apply({
          type = "lootItem",
          itemID = itemID,
          count = missing,
        })
        if not ok then return nil, nil, reason end
      end
      if questIsActive then
        local current = math.min(
          math.max(0, (tonumber(nextState.bagItems[itemID]) or 0) - (target - required)),
          required)
        local ok, reason = apply({
          type = "completeQuestObjective",
          questID = questID,
          objectiveID = objectiveID,
          current = current,
          required = required,
        })
        if not ok then return nil, nil, reason end
      end
      local reserved, reserveError = apply({
        type = "reserveQuestItem", questID = questID, itemID = itemID, count = required,
      })
      if not reserved then return nil, nil, reserveError end
    else
      local progress = lookup(lookup(nextState.questObjectives, questID), objectiveID)
      if strictAvailability and type(progress) == "table" and progress.complete == true then
        return nil, nil, "Quest objective is already complete."
      end
      local required = tonumber(task.objectiveRequired)
      local ok, reason = apply({
        type = "completeQuestObjective",
        questID = questID,
        objectiveID = objectiveID,
        current = required,
        required = required,
      })
      if not ok then return nil, nil, reason end
    end
  elseif task.kind == "turnin" and questID then
    -- A hand-in-only quest is accepted and completed in the same step, so it
    -- never holds a quest-log slot.
    if task.handInOnly == true and not hasQuest(nextState.activeQuests, questID)
      and not hasQuest(nextState.completedQuests, questID) then
      local ok, reason = acceptQuest(true)
      if not ok then return nil, nil, reason end
    end
    if not hasQuest(nextState.activeQuests, questID) then
      return nil, nil, "Quest is not active."
    end
    if strictAvailability and lookup(nextState.questReadyToTurnIn, questID) ~= true then
      return nil, nil, "Quest objectives are not complete."
    end
    local requirements = task.assumedConsumedItems
    if type(requirements) ~= "table" then
      requirements = type(catalog) == "table" and lookup(catalog, questID) or nil
    end
    local counts, allOwned = {}, {}
    for _, requirement in pairs(type(requirements) == "table" and requirements or {}) do
      local itemID = type(requirement) == "table" and tonumber(requirement.itemID)
      local count = type(requirement) == "table" and tonumber(requirement.required)
      if not count and type(requirement) == "table" and requirement.objectiveID then
        local progress = lookup(lookup(nextState.questObjectives, questID), requirement.objectiveID)
        local definition = type(catalog) == "table"
          and lookup(lookup(catalog, questID), requirement.objectiveID)
        count = type(progress) == "table" and tonumber(progress.required)
          or type(definition) == "table" and tonumber(definition.required)
      end
      if number(itemID) and itemID > 0 and itemID == math.floor(itemID) then
        if number(count) and count > 0 and count == math.floor(count) then
          counts[itemID] = (counts[itemID] or 0) + count
        else
          allOwned[itemID] = true
          counts[itemID] = counts[itemID] or 0
        end
      end
    end
    local consumeItems = {}
    for itemID, count in pairs(counts) do
      local owned = tonumber(nextState.bagItems[itemID]) or 0
      if strictAvailability and not allOwned[itemID] and owned < count
        and type(nextState.captureAvailability) == "table"
        and nextState.captureAvailability.bagItems == true then
        return nil, nil, string.format(
          "Quest hand-in assumes %d of item %d, but only %d are in bags.",
          count, itemID, owned)
      end
      count = allOwned[itemID] and owned or math.min(count, owned)
      if count > 0 then consumeItems[#consumeItems + 1] = { itemID = itemID, count = count } end
    end
    local ok, reason = apply({
      type = "turnInQuest",
      questID = questID,
      xpReward = tonumber(options.xpReward) or 0,
      consumeItems = consumeItems,
    })
    if not ok then return nil, nil, reason end
    for activeID in pairs(nextState.activeQuests) do
      local objectives = lookup(nextState.questObjectives, activeID)
      local definitions = type(catalog) == "table" and lookup(catalog, activeID)
      for objectiveID, progress in pairs(type(objectives) == "table" and objectives or {}) do
        local definition = lookup(definitions, objectiveID)
        local itemID = type(progress) == "table" and tonumber(progress.itemID)
          or type(definition) == "table" and tonumber(definition.itemID)
        local required = type(progress) == "table" and tonumber(progress.required)
        local current = type(progress) == "table" and tonumber(progress.current)
        if itemID and counts[itemID] and required and current then
          local remaining = math.min(tonumber(nextState.bagItems[itemID]) or 0, required)
          if current > remaining then
            local updated, updateError = apply({
              type = "completeQuestObjective", questID = tonumber(activeID),
              objectiveID = tonumber(objectiveID), current = remaining, required = required,
            })
            if not updated then return nil, nil, updateError end
          end
        end
      end
    end
  elseif task.kind == "bookPickup" then
    local itemID = tonumber(task.bookItemID)
    if not itemID then return nil, nil, "Book item ID is unavailable." end
    if (tonumber(nextState.bagItems[itemID]) or 0) > 0
      or (tonumber(nextState.bankItems[itemID]) or 0) > 0
      or lookup(nextState.completedBooks, itemID) == true then
      if strictAvailability then
        return nil, nil, "Book is already held, banked, or handed in."
      end
      return nextState, actions
    end
    local ok, reason = apply({ type = "lootItem", itemID = itemID })
    if not ok then return nil, nil, reason end
  elseif task.kind == "bookTurnIn" then
    local books = type(task.bookTasks) == "table" and task.bookTasks or {}
    if #books == 0 then
      books = { { itemID = task.bookItemID, questID = task.bookQuestID } }
    end
    local seen = {}
    for _, book in ipairs(books) do
      local itemID = tonumber(book.itemID or task.bookItemID)
      if not itemID then return nil, nil, "Book item ID is unavailable." end
      if not seen[itemID] and lookup(nextState.completedBooks, itemID) ~= true then
        seen[itemID] = true
        local ok, reason = apply({
          type = "handInBook",
          itemID = itemID,
          questID = tonumber(book.questID or task.bookQuestID),
        })
        if not ok then return nil, nil, reason end
      end
    end
  elseif task.kind == "flightPath" then
    local flightPathID = tonumber(task.flightPathID or task.nodeID)
    if not flightPathID then return nil, nil, "Flight-path ID is unavailable." end
    if lookup(nextState.knownFlightPaths, flightPathID) == true
      or lookup(nextState.flightPathStatuses, flightPathID) == "discovered" then
      return nil, nil, "Flight path is already discovered."
    end
    local ok, reason = apply({
      type = "learnFlightPath",
      flightPathID = flightPathID,
    })
    if not ok then return nil, nil, reason end
  elseif task.kind == "classSkill" then
    local spellID = tonumber(task.spellID)
    if not spellID then return nil, nil, "Class-skill spell ID is unavailable." end
    if lookup(nextState.knownSpells, spellID) == true then
      return nil, nil, "Class skill is already learned."
    end
    local requiredLevel = tonumber(task.requiredPlayerLevel)
    if requiredLevel and nextState.level < requiredLevel then
      return nil, nil, string.format("Class skill requires level %d.", requiredLevel)
    end
    local ok, reason = apply({ type = "learnSpell", spellID = spellID })
    if not ok then return nil, nil, reason end
  elseif task.kind == "craftReagent" then
    local itemID, required = tonumber(task.objectiveItemID), tonumber(task.objectiveRequired)
    if not number(itemID) or itemID <= 0 or not number(required) or required <= 0 then
      return nil, nil, "Crafting reagent task is missing a valid item ID or count."
    end
    local missing = required - (tonumber(nextState.bagItems[itemID]) or 0)
    if missing > 0 then
      local ok, reason = apply({ type = "lootItem", itemID = itemID, count = missing })
      if not ok then return nil, nil, reason end
    end
  elseif task.kind == "craft" then
    local outputItemID = tonumber(task.craftOutputItemID)
    local outputCount = tonumber(task.craftOutputCount)
    if not number(outputItemID) or outputItemID <= 0
      or not number(outputCount) or outputCount <= 0 then
      return nil, nil, "Craft task is missing a valid output item."
    end
    for _, reagent in ipairs(type(task.craftReagents) == "table" and task.craftReagents or {}) do
      local itemID, count = tonumber(reagent.itemID), tonumber(reagent.count)
      if (tonumber(nextState.bagItems[itemID]) or 0) < (count or 0) then
        return nil, nil, "Craft reagents are not in bags."
      end
      local ok, reason = apply({ type = "consumeItem", itemID = itemID, count = count })
      if not ok then return nil, nil, reason end
    end
    local ok, reason = apply({ type = "lootItem", itemID = outputItemID, count = outputCount })
    if not ok then return nil, nil, reason end
  elseif task.kind == "dungeonEntry" or task.kind == "dungeonExit" then
    return nextState, actions
  elseif task.kind == "xpGrind" then
    local npcID = type(task.point) == "table"
      and tonumber(task.point.recordID)
    local xpReward = tonumber(options.xpReward)
    if not number(npcID) or npcID <= 0 or not number(xpReward) or xpReward <= 0 then
      return nil, nil, "The XP-grind task has no valid enemy or XP reward."
    end
    recordAction({
      type = "grindForXP",
      npcID = npcID,
      kills = tonumber(task.estimatedKills),
      xpReward = xpReward,
    })
  else
    return nil, nil, "Task kind is not currently simulated: "
      .. tostring(task.kind or "unknown")
  end

  return nextState, actions
end

return TaskActionSimulator
