local _, ToDo = ...
ToDo = ToDo or {}

local ActionState = {}
ToDo.ActionState = ActionState
ActionState.MAX_QUEST_LOG_SIZE = 40

local unpackValues = unpack or table.unpack

local function finiteNumber(value)
  return type(value) == "number" and value - value == 0
end

local function positiveID(value, label)
  local id = tonumber(value)
  if not finiteNumber(id) or id <= 0 or id ~= math.floor(id) then
    error((label or "ID") .. " must be a positive integer", 3)
  end
  return id
end

local function positiveCount(value, label)
  local count = tonumber(value)
  if not finiteNumber(count) or count <= 0 or count ~= math.floor(count) then
    error((label or "count") .. " must be a positive integer", 3)
  end
  return count
end

local function nonnegativeCount(value, label)
  local count = tonumber(value)
  if not finiteNumber(count) or count < 0 or count ~= math.floor(count) then
    error((label or "count") .. " must be a nonnegative integer", 3)
  end
  return count
end

local function clone(value, seen)
  if type(value) ~= "table" then return value end
  seen = seen or {}
  if seen[value] then error("simulation state must not contain cycles", 3) end
  seen[value] = true
  local result = {}
  for key, entry in pairs(value) do
    result[clone(key, seen)] = clone(entry, seen)
  end
  seen[value] = nil
  return result
end

local function shallowCopy(value)
  local copy = {}
  for key, entry in pairs(value or {}) do
    copy[key] = entry
  end
  return copy
end

local function ensureTable(state, key)
  if type(state[key]) ~= "table" then state[key] = {} end
  return state[key]
end

local function countActiveQuests(quests)
  local count = 0
  for _, quest in pairs(quests or {}) do
    if quest == true or quest == 1 or type(quest) == "table" then
      count = count + 1
    end
  end
  return count
end

local function event(name, fields, ...)
  local args = { ... }
  args.n = select("#", ...)
  return {
    name = name,
    fields = fields or {},
    args = args,
  }
end

local function inventoryChange(events, itemID)
  events[#events + 1] = event("BAG_UPDATE_DELAYED", { itemID = itemID })
end

-- Accepts simulated progress and raw WoW quest-log objectives (finished,
-- numFulfilled/numRequired) captured in a character snapshot.
local function objectiveComplete(progress)
  if type(progress) ~= "table" then return false end
  if progress.complete == true or progress.finished == true then return true end
  local current = tonumber(progress.current or progress.numFulfilled)
  local required = tonumber(progress.required or progress.numRequired)
  return current ~= nil and required ~= nil and required > 0 and current >= required
end

local function normalizeState(state)
  state.level = state.level == nil and 1 or tonumber(state.level)
  if not finiteNumber(state.level) or state.level < 1 or state.level ~= math.floor(state.level) then
    error("simulation level must be a positive integer", 2)
  end
  state.faction = type(state.faction) == "string" and state.faction or "Unknown"
  state.inCombat = state.inCombat == true
  state.position = type(state.position) == "table" and state.position or {
    continent = 0,
    mapID = 0,
    x = 0,
    y = 0,
    zone = "Unknown",
  }
  local mapID, x, y = tonumber(state.position.mapID),
    tonumber(state.position.x), tonumber(state.position.y)
  if not finiteNumber(mapID) or not finiteNumber(x) or not finiteNumber(y) then
    error("simulation position must contain finite mapID, x, and y coordinates", 2)
  end
  state.position.mapID, state.position.x, state.position.y = mapID, x, y
  ensureTable(state, "activeQuests")
  ensureTable(state, "completedQuests")
  ensureTable(state, "completedBooks")
  ensureTable(state, "questObjectives")
  ensureTable(state, "questReadyToTurnIn")
  ensureTable(state, "plannedItemReservations")
  ensureTable(state, "bagItems")
  ensureTable(state, "bankItems")
  ensureTable(state, "skills")
  ensureTable(state, "knownSpells")
  ensureTable(state, "knownRecipes")
  ensureTable(state, "knownFlightPaths")
  ensureTable(state, "flightPathStatuses")
  ensureTable(state, "reputation")
  ensureTable(state, "professions")
  ensureTable(state, "professionSlots")
  ensureTable(state, "classTrainerSpellsDue")
  if state.booksHandedIn ~= nil then
    state.booksHandedIn = nonnegativeCount(state.booksHandedIn, "books handed in")
  end
  return state
end

function ActionState.Create(seed)
  if seed ~= nil and type(seed) ~= "table" then
    error("simulation seed must be a table", 2)
  end
  return normalizeState(clone(seed or {}))
end

function ActionState.Fork(seed)
  if type(seed) ~= "table" then
    error("simulation state must be a table", 2)
  end
  local state = shallowCopy(seed)
  if type(state.position) == "table" then
    state.position = shallowCopy(state.position)
  end
  return normalizeState(state)
end

function ActionState.Reduce(current, action)
  if type(current) ~= "table" then error("current simulation state must be a table", 2) end
  if type(action) ~= "table" or type(action.type) ~= "string" then
    error("simulation action must have a string type", 2)
  end

  local nextState = shallowCopy(current)
  local events = {}
  local actionType = action.type
  local delta = {
    actionType = actionType,
    fields = {},
    quests = {},
    objectives = {},
    items = {},
    books = {},
    flightPaths = {},
    invalidatedSources = {},
  }
  local function changed(field)
    delta.fields[field] = true
  end
  local function invalidate(source)
    delta.invalidatedSources[source] = true
  end

  if actionType == "acceptQuest" then
    local questID = positiveID(action.questID, "questID")
    if nextState.activeQuests[questID] or nextState.completedQuests[questID] then
      error("quest " .. tostring(questID) .. " is already active or complete", 2)
    end
    local activeQuestCount = countActiveQuests(nextState.activeQuests)
    -- Planner simulation may exceed the client cap; routes warn the player instead.
    if action.ignoreQuestLogCapacity ~= true
      and activeQuestCount >= ActionState.MAX_QUEST_LOG_SIZE then
      error(string.format("quest log is full (%d/%d)",
        activeQuestCount, ActionState.MAX_QUEST_LOG_SIZE), 2)
    end
    nextState.activeQuests = shallowCopy(nextState.activeQuests)
    nextState.activeQuests[questID] = type(action.quest) == "table"
      and clone(action.quest) or true
    if type(action.objectives) == "table" then
      nextState.questObjectives = shallowCopy(nextState.questObjectives)
      nextState.questObjectives[questID] = clone(action.objectives)
      local readyToTurnIn = true
      for _, progress in pairs(action.objectives) do
        if not objectiveComplete(progress) then
          readyToTurnIn = false
          break
        end
      end
      nextState.questReadyToTurnIn = shallowCopy(nextState.questReadyToTurnIn)
      nextState.questReadyToTurnIn[questID] = readyToTurnIn
      changed("questObjectives")
      changed("questReadyToTurnIn")
    end
    delta.quests[questID] = { active = true }
    changed("activeQuests")
    invalidate("questObjectives")
    invalidate("availableQuests")
    events[#events + 1] = event("QUEST_ACCEPTED", { questID = questID }, questID)
    events[#events + 1] = event("QUEST_LOG_UPDATE", { questID = questID })
  elseif actionType == "turnInQuest" then
    local questID = positiveID(action.questID, "questID")
    if not nextState.activeQuests[questID] then
      error("quest " .. tostring(questID) .. " is not active", 2)
    end
    local previousObjectiveState = nextState.questObjectives[questID]
    local consumedItems = {}
    for _, item in ipairs(action.consumeItems or {}) do
      local itemID = positiveID(item.itemID, "itemID")
      local count = positiveCount(item.count or 1, "item count")
      local owned = nextState.bagItems[itemID] or 0
      if owned < count then
        error(string.format("cannot turn in quest %d: need %d of item %d, have %d",
          questID, count, itemID, owned), 2)
      end
      if nextState.bagItems == current.bagItems then
        nextState.bagItems = shallowCopy(nextState.bagItems)
      end
      nextState.bagItems[itemID] = owned > count and owned - count or nil
      consumedItems[#consumedItems + 1] = itemID
    end
    nextState.activeQuests = shallowCopy(nextState.activeQuests)
    nextState.activeQuests[questID] = nil
    nextState.completedQuests = shallowCopy(nextState.completedQuests)
    nextState.completedQuests[questID] = true
    nextState.questObjectives = shallowCopy(nextState.questObjectives)
    nextState.questObjectives[questID] = nil
    nextState.questReadyToTurnIn = shallowCopy(nextState.questReadyToTurnIn)
    nextState.questReadyToTurnIn[questID] = nil
    nextState.plannedItemReservations = shallowCopy(nextState.plannedItemReservations)
    nextState.plannedItemReservations[questID] = nil
    delta.quests[questID] = { active = false, completed = true }
    delta.objectives[questID] = previousObjectiveState or {}
    changed("activeQuests")
    changed("completedQuests")
    changed("questObjectives")
    changed("questReadyToTurnIn")
    invalidate("questObjectives")
    invalidate("availableQuests")
    invalidate("books")
    for _, itemID in ipairs(consumedItems) do
      delta.items[itemID] = { bags = true }
      changed("bagItems")
      invalidate("questObjectives")
      invalidate("books")
      inventoryChange(events, itemID)
    end
    events[#events + 1] = event("QUEST_REMOVED", {
      questID = questID,
    }, questID)
    events[#events + 1] = event("QUEST_TURNED_IN", {
      questID = questID,
      xpReward = tonumber(action.xpReward) or 0,
      moneyReward = tonumber(action.moneyReward) or 0,
    }, questID, tonumber(action.xpReward) or 0, tonumber(action.moneyReward) or 0)
    events[#events + 1] = event("QUEST_LOG_UPDATE", { questID = questID })
  elseif actionType == "handInBook" then
    local itemID = positiveID(action.itemID, "itemID")
    local count = positiveCount(action.count or 1, "book count")
    local handedIn = nonnegativeCount(nextState.booksHandedIn, "books handed in")
    if nextState.completedBooks[itemID] then
      error("book item " .. tostring(itemID) .. " is already handed in", 2)
    end
    local owned = nextState.bagItems[itemID] or 0
    if owned < count then
      error(string.format("cannot hand in book item %d: need %d, have %d",
        itemID, count, owned), 2)
    end
    nextState.bagItems = shallowCopy(nextState.bagItems)
    nextState.bagItems[itemID] = owned > count and owned - count or nil
    nextState.completedBooks = shallowCopy(nextState.completedBooks)
    nextState.completedBooks[itemID] = true
    nextState.booksHandedIn = handedIn + count
    delta.items[itemID] = { bags = true }
    delta.books[itemID] = { handedIn = true }
    changed("bagItems")
    changed("completedBooks")
    changed("booksHandedIn")
    invalidate("books")
    invalidate("availableQuests")
    inventoryChange(events, itemID)
    local questID = action.questID ~= nil
      and positiveID(action.questID, "questID") or nil
    if questID then
      nextState.activeQuests = shallowCopy(nextState.activeQuests)
      nextState.activeQuests[questID] = nil
      nextState.completedQuests = shallowCopy(nextState.completedQuests)
      nextState.completedQuests[questID] = true
      nextState.questObjectives = shallowCopy(nextState.questObjectives)
      nextState.questObjectives[questID] = nil
      nextState.questReadyToTurnIn = shallowCopy(nextState.questReadyToTurnIn)
      nextState.questReadyToTurnIn[questID] = nil
      delta.quests[questID] = { active = false, completed = true }
      changed("activeQuests")
      changed("completedQuests")
      changed("questObjectives")
      changed("questReadyToTurnIn")
      invalidate("questObjectives")
      events[#events + 1] = event("QUEST_LOG_UPDATE", { questID = questID })
      events[#events + 1] = event("QUEST_TURNED_IN", {
        questID = questID,
        bookItemID = itemID,
      }, questID, 0, 0)
    end
    events[#events + 1] = event("BOOK_TURNED_IN", {
      itemID = itemID,
      count = count,
      questID = questID,
    }, itemID, count, questID)
  elseif actionType == "reserveQuestItem" then
    local questID = positiveID(action.questID, "questID")
    local itemID = positiveID(action.itemID, "itemID")
    local count = positiveCount(action.count, "item count")
    nextState.plannedItemReservations = shallowCopy(nextState.plannedItemReservations)
    local reserved = shallowCopy(nextState.plannedItemReservations[questID])
    reserved[itemID] = math.max(tonumber(reserved[itemID]) or 0, count)
    nextState.plannedItemReservations[questID] = reserved
    changed("plannedItemReservations")
  elseif actionType == "lootItem" then
    local itemID = positiveID(action.itemID, "itemID")
    local count = positiveCount(action.count or 1, "item count")
    nextState.bagItems = shallowCopy(nextState.bagItems)
    nextState.bagItems[itemID] = (nextState.bagItems[itemID] or 0) + count
    delta.items[itemID] = { bags = true }
    changed("bagItems")
    invalidate("questObjectives")
    invalidate("books")
    inventoryChange(events, itemID)
  elseif actionType == "setBagCount" then
    local itemID = positiveID(action.itemID, "itemID")
    local count = nonnegativeCount(action.count, "item count")
    nextState.bagItems = shallowCopy(nextState.bagItems)
    nextState.bagItems[itemID] = count > 0 and count or nil
    delta.items[itemID] = { bags = true }
    changed("bagItems")
    invalidate("questObjectives")
    invalidate("books")
    inventoryChange(events, itemID)
  elseif actionType == "moveToBank" then
    local itemID = positiveID(action.itemID, "itemID")
    local owned = nextState.bagItems[itemID] or 0
    local count = action.count == nil
      and owned or nonnegativeCount(action.count, "item count")
    if owned < count then
      error(string.format("cannot move %d of item %d to the bank: only %d in bags",
        count, itemID, owned), 2)
    end
    nextState.bagItems = shallowCopy(nextState.bagItems)
    local remaining = owned - count
    nextState.bagItems[itemID] = remaining > 0 and remaining or nil
    nextState.bankItems = shallowCopy(nextState.bankItems)
    local bankCount = (nextState.bankItems[itemID] or 0) + count
    nextState.bankItems[itemID] = bankCount > 0 and bankCount or nil
    delta.items[itemID] = { bags = true, bank = true }
    changed("bagItems")
    changed("bankItems")
    invalidate("questObjectives")
    invalidate("books")
    inventoryChange(events, itemID)
  elseif actionType == "consumeItem" then
    local itemID = positiveID(action.itemID, "itemID")
    local count = positiveCount(action.count or 1, "item count")
    local owned = nextState.bagItems[itemID] or 0
    if owned < count then
      error(string.format("cannot consume item %d: need %d, have %d", itemID, count, owned), 2)
    end
    nextState.bagItems = shallowCopy(nextState.bagItems)
    nextState.bagItems[itemID] = owned > count and owned - count or nil
    delta.items[itemID] = { bags = true }
    changed("bagItems")
    invalidate("questObjectives")
    invalidate("books")
    inventoryChange(events, itemID)
  elseif actionType == "completeQuestObjective" then
    local questID = positiveID(action.questID, "questID")
    if not nextState.activeQuests[questID] then
      error("quest " .. tostring(questID) .. " is not active", 2)
    end
    local objectiveID = positiveID(action.objectiveID, "objectiveID")
    local oldQuestObjectives = nextState.questObjectives[questID] or {}
    local oldObjective = oldQuestObjectives[objectiveID] or {}
    local required = positiveCount(action.required or oldObjective.required or 1,
      "objective requirement")
    local currentCount = action.current == nil and required
      or nonnegativeCount(action.current, "objective progress")
    if currentCount > required then
      error("objective progress cannot exceed its requirement", 2)
    end
    local objective = shallowCopy(oldObjective)
    objective.current = currentCount
    objective.required = required
    objective.complete = currentCount >= required
    local questObjectives = shallowCopy(oldQuestObjectives)
    questObjectives[objectiveID] = objective
    nextState.questObjectives = shallowCopy(nextState.questObjectives)
    nextState.questObjectives[questID] = questObjectives
    local readyToTurnIn = true
    for _, progress in pairs(questObjectives) do
      if not objectiveComplete(progress) then
        readyToTurnIn = false
        break
      end
    end
    nextState.questReadyToTurnIn = shallowCopy(nextState.questReadyToTurnIn)
    nextState.questReadyToTurnIn[questID] = readyToTurnIn
    delta.objectives[questID] = {
      [objectiveID] = {
        previous = oldObjective,
        current = objective,
      },
    }
    delta.quests[questID] = { readyToTurnIn = readyToTurnIn }
    changed("questObjectives")
    changed("questReadyToTurnIn")
    invalidate("questObjectives")
    invalidate("availableQuests")
    events[#events + 1] = event("QUEST_WATCH_UPDATE", { questID = questID }, questID)
    events[#events + 1] = event("QUEST_LOG_UPDATE", { questID = questID })
  elseif actionType == "levelUp" then
    local level = tonumber(action.level)
    if not finiteNumber(level) or level <= nextState.level or level ~= math.floor(level) then
      error("new level must be an integer greater than the current level", 2)
    end
    nextState.level = level
    delta.fields.level = { previous = current.level, current = level }
    invalidate("questObjectives")
    invalidate("availableQuests")
    invalidate("classSkills")
    invalidate("books")
    events[#events + 1] = event("PLAYER_LEVEL_UP", { level = level }, level, 0, 0, 0)
  elseif actionType == "setCombat" then
    if type(action.inCombat) ~= "boolean" then
      error("combat action requires a boolean inCombat value", 2)
    end
    nextState.inCombat = action.inCombat
    delta.fields.inCombat = { previous = current.inCombat, current = action.inCombat }
    events[#events + 1] = event(
      action.inCombat and "PLAYER_REGEN_DISABLED" or "PLAYER_REGEN_ENABLED"
    )
  elseif actionType == "move" then
    local position = action.position
    if type(position) ~= "table" or not finiteNumber(position.x)
      or not finiteNumber(position.y) or not finiteNumber(position.mapID) then
      error("move action requires finite mapID, x, and y coordinates", 2)
    end
    local previous = nextState.position
    nextState.position = clone(position)
    delta.fields.position = { previous = previous, current = nextState.position }
    invalidate("availableQuests")
    invalidate("routeOrigin")
    events[#events + 1] = event("SIMULATION_PLAYER_MOVED", {
      previous = previous,
      position = clone(position),
    })
    if previous.mapID ~= position.mapID or previous.zone ~= position.zone then
      events[#events + 1] = event("ZONE_CHANGED_NEW_AREA", {
        mapID = position.mapID,
        zone = position.zone,
      })
    end
  elseif actionType == "train" then
    local skillID = positiveID(action.skillID, "skillID")
    local value = tonumber(action.value)
    local maxValue = tonumber(action.maxValue)
    if not finiteNumber(value) or value < 0
      or not finiteNumber(maxValue) or maxValue < value then
      error("training requires a nonnegative skill value not above maxValue", 2)
    end
    nextState.skills = shallowCopy(nextState.skills)
    nextState.skills[skillID] = {
      value = value,
      maxValue = maxValue,
    }
    if type(action.profession) == "string" and action.profession ~= "" then
      nextState.professions = shallowCopy(nextState.professions)
      local old = nextState.professions[action.profession] or {}
      nextState.professions[action.profession] = {
        name = action.profession,
        skillLine = tonumber(action.professionSkillLine or old.skillLine) or skillID,
        skill = value,
        maxSkill = maxValue,
      }
      local slot = tonumber(action.professionSlot)
      if slot and slot >= 1 and slot <= 2 and slot == math.floor(slot) then
        nextState.professionSlots = shallowCopy(nextState.professionSlots)
        nextState.professionSlots[slot] = action.profession
      end
    end
    delta.fields.skills = { [skillID] = true }
    changed("skills")
    invalidate("availableQuests")
    events[#events + 1] = event("SKILL_LINES_CHANGED", {
      skillID = skillID,
      value = value,
      maxValue = maxValue,
    })
    if action.spellID ~= nil then
      local spellID = positiveID(action.spellID, "spellID")
      nextState.knownSpells = shallowCopy(nextState.knownSpells)
      nextState.knownSpells[spellID] = true
      nextState.classTrainerSpellsDue = {}
      local remainingTrainerSpells = {}
      for _, spell in ipairs(nextState.classTrainerSpellsDue) do
        if type(spell) ~= "table" or tonumber(spell[2]) ~= spellID then
          remainingTrainerSpells[#remainingTrainerSpells + 1] = spell
        end
      end
      nextState.classTrainerSpellsDue = remainingTrainerSpells
      delta.fields.knownSpells = { [spellID] = true }
      changed("knownSpells")
      changed("classTrainerSpellsDue")
      invalidate("classSkills")
      invalidate("availableQuests")
      events[#events + 1] = event("SPELLS_CHANGED", { spellID = spellID })
    end
    if action.recipeID ~= nil then
      local recipeID = positiveID(action.recipeID, "recipeID")
      nextState.knownRecipes = shallowCopy(nextState.knownRecipes)
      nextState.knownRecipes[recipeID] = true
      delta.fields.knownRecipes = { [recipeID] = true }
      changed("knownRecipes")
      invalidate("availableQuests")
      events[#events + 1] = event("NEW_RECIPE_LEARNED", { recipeID = recipeID },
        recipeID, nil, nil)
    end
  elseif actionType == "learnFlightPath" then
    local flightPathID = positiveID(action.flightPathID, "flightPathID")
    nextState.knownFlightPaths = shallowCopy(nextState.knownFlightPaths)
    nextState.knownFlightPaths[flightPathID] = true
    nextState.flightPathStatuses = shallowCopy(nextState.flightPathStatuses)
    nextState.flightPathStatuses[flightPathID] = "discovered"
    delta.flightPaths[flightPathID] = {
      previous = current.flightPathStatuses[flightPathID] or "unknown",
      current = "discovered",
    }
    changed("knownFlightPaths")
    changed("flightPathStatuses")
    invalidate("flightPaths")
    invalidate("availableQuests")
    invalidate("transportCosts")
    events[#events + 1] = event("TAXI_NODE_STATUS_CHANGED", {
      flightPathID = flightPathID,
      status = "discovered",
    }, flightPathID, "discovered")
  elseif actionType == "learnSpell" then
    local spellID = positiveID(action.spellID, "spellID")
    if nextState.knownSpells[spellID] then
      error("spell " .. tostring(spellID) .. " is already learned", 2)
    end
    nextState.knownSpells = shallowCopy(nextState.knownSpells)
    nextState.knownSpells[spellID] = true
    nextState.classTrainerSpellsDue = {}
    for _, spell in ipairs(current.classTrainerSpellsDue or {}) do
      if type(spell) ~= "table" or tonumber(spell[2]) ~= spellID then
        nextState.classTrainerSpellsDue[#nextState.classTrainerSpellsDue + 1] = spell
      end
    end
    delta.fields.knownSpells = { [spellID] = true }
    changed("knownSpells")
    changed("classTrainerSpellsDue")
    invalidate("classSkills")
    events[#events + 1] = event("SPELLS_CHANGED", { spellID = spellID })
  else
    error("unsupported simulation action: " .. actionType, 2)
  end

  return nextState, events, delta
end

ActionState.Apply = ActionState.Reduce

-- Returns the first route index whose pickup exceeds the quest log and the
-- route's peak quest count, starting from the current log occupancy.
function ActionState.QuestLogOverflow(initialCount, stops)
  local count = tonumber(initialCount) or 0
  local peak, firstIndex = count, nil
  for index, stop in ipairs(stops or {}) do
    if stop.kind == "availableQuest" then
      count = count + 1
      if count > ActionState.MAX_QUEST_LOG_SIZE and not firstIndex then
        firstIndex = index
      end
      peak = math.max(peak, count)
    elseif stop.kind == "turnin" and stop.handInOnly ~= true then
      count = math.max(0, count - 1)
    end
  end
  return firstIndex, peak
end

-- Validates capacity using quest identity so only held quests can free a slot.
-- Returns the first overflowing pickup index, peak occupancy, and the first
-- inconsistent route issue (if any).
function ActionState.ValidateQuestLogCapacity(activeQuestIDs, stops)
  local held, count = {}, 0
  for key, value in pairs(type(activeQuestIDs) == "table" and activeQuestIDs or {}) do
    local questID
    if value == true or value == 1 or type(value) == "table" then
      questID = tonumber(key)
    elseif type(value) == "number" or type(value) == "string" then
      questID = tonumber(value)
    end
    if finiteNumber(questID) and questID > 0 and questID == math.floor(questID)
      and not held[questID] then
      held[questID] = true
      count = count + 1
    end
  end

  local peak, firstOverflowIndex, issue = count, nil, nil
  for index, stop in ipairs(type(stops) == "table" and stops or {}) do
    if type(stop) == "table" and stop.kind == "availableQuest" then
      local questID = tonumber(stop.questID)
      if not finiteNumber(questID) or questID <= 0 or questID ~= math.floor(questID) then
        issue = issue or {
          code = "invalidPickupQuestID",
          index = index,
          message = string.format("Pickup at route stop %d has no valid quest ID.", index),
        }
      elseif held[questID] then
        issue = issue or {
          code = "duplicatePickup",
          index = index,
          questID = questID,
          message = string.format(
            "Pickup for quest %d is inconsistent because the quest is already held.", questID),
        }
      else
        held[questID] = true
        count = count + 1
        if count > ActionState.MAX_QUEST_LOG_SIZE and not firstOverflowIndex then
          firstOverflowIndex = index
        end
        peak = math.max(peak, count)
      end
    elseif type(stop) == "table" and stop.handInOnly ~= true
      and (stop.kind == "turnin" or stop.kind == "bookTurnIn") then
      local function release(rawQuestID)
        local questID = tonumber(rawQuestID)
        if finiteNumber(questID) and held[questID] then
          held[questID] = nil
          count = count - 1
        end
      end
      release(stop.questID or stop.bookQuestID)
      for _, book in ipairs(type(stop.bookTasks) == "table" and stop.bookTasks or {}) do
        if type(book) == "table" then release(book.questID or book.bookQuestID) end
      end
    end
  end
  return firstOverflowIndex, peak, issue
end

function ActionState.Emit(events, eventBus)
  if eventBus == nil then return end
  if type(eventBus) ~= "table" or type(eventBus.Emit) ~= "function" then
    error("simulation event sink must expose Emit(eventName, ...)", 2)
  end
  for _, queued in ipairs(events or {}) do
    eventBus:Emit(queued.name, unpackValues(queued.args or {}))
  end
end
