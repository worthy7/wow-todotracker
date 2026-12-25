local _, ToDo = ...
ToDo = ToDo or {}

local type, tonumber, tostring = type, tonumber, tostring
local pairs, ipairs = pairs, ipairs
local math, table = math, table

local QuestAvailability = {}
ToDo.QuestAvailability = QuestAvailability
local questMasterDataCache = {}

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function lookup(values, id)
  if type(values) ~= "table" then return nil end
  local value = values[id]
  if value == nil then value = values[tostring(id)] end
  return value
end

local function hasID(values, id)
  local value = lookup(values, id)
  return value == true or type(value) == "table" or value == 1
end

local function copyArray(values)
  local result = {}
  for _, value in ipairs(type(values) == "table" and values or {}) do
    result[#result + 1] = value
  end
  return result
end

local function bitContains(mask, bit)
  if not number(mask) or not number(bit) or mask <= 0 or bit <= 0 then return false end
  return mask % (bit * 2) >= bit
end

local function factionAllowed(requiredFaction, faction)
  if requiredFaction == nil or requiredFaction == "" then return true end
  local required = type(requiredFaction) == "string" and requiredFaction:upper()
  local actual = type(faction) == "string" and faction:upper()
  if required == "AH" or required == "ALL" or required == "NEUTRAL" then return true end
  if required == "A" then required = "ALLIANCE" end
  if required == "H" then required = "HORDE" end
  if actual == "A" then actual = "ALLIANCE" end
  if actual == "H" then actual = "HORDE" end
  return required == actual
end

local function active(state, questID)
  return hasID(state.activeQuests, questID)
end

local function completed(state, questID)
  return hasID(state.completedQuests, questID)
end

function QuestAvailability.IsRepeatableQuest(quest, repeatableFlag)
  if type(quest) ~= "table" then return false end
  repeatableFlag = tonumber(repeatableFlag) or 1
  return quest.repeatable == true or quest.IsRepeatable == true
    or bitContains(tonumber(quest.specialFlags), repeatableFlag)
end

-- Groups the given quests that exclude each other through Questie's
-- exclusiveTo (in either direction, transitively). Only groups with two or
-- more of the given quests are returned, each sorted by quest ID.
function QuestAvailability.ExclusiveGroups(questIDs, getQuest)
  local parent, order = {}, {}
  for _, questID in ipairs(type(questIDs) == "table" and questIDs or {}) do
    questID = tonumber(questID)
    if questID and not parent[questID] then
      parent[questID] = questID
      order[#order + 1] = questID
    end
  end
  local function root(questID)
    while parent[questID] ~= questID do questID = parent[questID] end
    return questID
  end
  for _, questID in ipairs(order) do
    local quest = getQuest(questID)
    for _, otherID in ipairs(type(quest) == "table" and type(quest.exclusiveTo) == "table"
        and quest.exclusiveTo or {}) do
      otherID = tonumber(otherID)
      if otherID and parent[otherID] then
        local first, second = root(questID), root(otherID)
        if first ~= second then parent[math.max(first, second)] = math.min(first, second) end
      end
    end
  end
  local byRoot, groups = {}, {}
  for _, questID in ipairs(order) do
    local key = root(questID)
    byRoot[key] = byRoot[key] or {}
    table.insert(byRoot[key], questID)
  end
  for _, members in pairs(byRoot) do
    if #members > 1 then
      table.sort(members)
      groups[#groups + 1] = members
    end
  end
  table.sort(groups, function(first, second) return first[1] < second[1] end)
  return groups
end

-- True when Questie's starters and finishers are the same NPCs/objects (and no
-- item starts the quest): startedBy = { npcs, objects, items },
-- finishedBy = { npcs, objects }.
function QuestAvailability.StartsAndEndsAtSameGiver(quest)
  local starters = type(quest) == "table" and quest.startedBy
  local finishers = type(quest) == "table" and quest.finishedBy
  if type(starters) ~= "table" or type(finishers) ~= "table" then return false end
  if type(starters[3]) == "table" and next(starters[3]) ~= nil then return false end
  local any = false
  for index = 1, 2 do
    local started, finished = {}, {}
    for _, id in ipairs(type(starters[index]) == "table" and starters[index] or {}) do
      started[tonumber(id) or id] = true
    end
    for _, id in ipairs(type(finishers[index]) == "table" and finishers[index] or {}) do
      id = tonumber(id) or id
      if not started[id] then return false end
      finished[id] = true
      any = true
    end
    for id in pairs(started) do
      if not finished[id] then return false end
    end
  end
  return any
end

function QuestAvailability.SharedNPCGiverIDs(starterNPCs, finisherNPCs)
  local finishers = {}
  for _, rawID in pairs(type(finisherNPCs) == "table" and finisherNPCs or {}) do
    local id = tonumber(rawID)
    if id then finishers[id] = true end
  end

  local shared, seen = {}, {}
  for _, rawID in pairs(type(starterNPCs) == "table" and starterNPCs or {}) do
    local id = tonumber(rawID)
    if id and finishers[id] and not seen[id] then
      shared[#shared + 1] = id
      seen[id] = true
    end
  end
  table.sort(shared)
  return shared
end

local function repeatable(provider, quest)
  return QuestAvailability.IsRepeatableQuest(quest, provider.options.repeatableFlag)
end

local function identityAllowed(provider, state, quest, allowUnknown)
  local requiredFaction = quest.requiredFaction or quest.faction
  if (not allowUnknown or state.faction ~= nil)
    and not factionAllowed(requiredFaction, state.faction) then
    return false, "faction"
  end

  local requiredRaces = tonumber(quest.requiredRaces)
  if requiredRaces and requiredRaces ~= 0 then
    local masks = provider.options.factionRaceMasks or {}
    if state.faction ~= nil
      and (requiredRaces == masks.Alliance and state.faction ~= "Alliance"
        or requiredRaces == masks.Horde and state.faction ~= "Horde") then
      return false, "faction"
    end
    local raceMask = tonumber(state.raceMask)
    if (not allowUnknown or number(raceMask) and raceMask > 0)
      and not bitContains(requiredRaces, raceMask) then
      return false, "race"
    end
  end

  local requiredClasses = tonumber(quest.requiredClasses)
  local classMask = tonumber(state.classMask)
  if requiredClasses and requiredClasses ~= 0
    and provider.options.excludeClassGatedQuests == true then
    return false, "class"
  end
  if requiredClasses and requiredClasses ~= 0
    and (not allowUnknown or number(classMask) and classMask > 0)
    and not bitContains(requiredClasses, classMask) then
    return false, "class"
  end
  return true
end

local function anyCompleted(state, ids)
  for _, questID in ipairs(type(ids) == "table" and ids or {}) do
    if completed(state, math.abs(questID)) then return true end
  end
  return false
end

local function anyActiveOrCompleted(state, ids)
  for _, questID in ipairs(type(ids) == "table" and ids or {}) do
    if active(state, questID) or completed(state, questID) then return true end
  end
  return false
end

local function breadcrumbTargetUnavailable(state, quest)
  local targetQuestID = tonumber(type(quest) == "table" and quest.breadcrumbForQuestId)
  return targetQuestID and targetQuestID ~= 0
    and (active(state, targetQuestID) or completed(state, targetQuestID)) or false
end

local function singlePrerequisiteBlocked(provider, state, quest)
  local prerequisites = type(quest) == "table" and quest.preQuestSingle
  if type(prerequisites) ~= "table" or #prerequisites ~= 1 then return false end
  local prerequisiteID = tonumber(prerequisites[1])
  if not number(prerequisiteID) or prerequisiteID == 0 then return false end
  prerequisiteID = math.abs(prerequisiteID)
  if completed(state, prerequisiteID) then return false end
  local prerequisite = provider:GetQuest(prerequisiteID)
  return type(prerequisite) == "table"
    and anyActiveOrCompleted(state, prerequisite.exclusiveTo) or false
end

local function prerequisiteGroupSatisfied(provider, state, group)
  for _, prerequisiteID in ipairs(type(group) == "table" and group or {}) do
    local id = math.abs(prerequisiteID)
    if prerequisiteID < 0 then
      if not completed(state, id) then return false end
    elseif not completed(state, id) then
      local prerequisite = provider:GetQuest(id)
      local alternatives = prerequisite and prerequisite.exclusiveTo
      if not anyCompleted(state, alternatives) then return false end
    end
  end
  return true
end

local function professionSkill(state, skillID)
  local direct = lookup(state.professions, skillID)
  if type(direct) == "table" then return tonumber(direct.value or direct.skill) end
  for _, profession in pairs(state.professions or {}) do
    if type(profession) == "table" and tonumber(profession.skillLine) == skillID then
      return tonumber(profession.value or profession.skill)
    end
  end
end

local function requiredSkillUnavailable(state, quest)
  local requiredSkill = type(quest) == "table" and quest.requiredSkill
  if type(requiredSkill) ~= "table" then return false end
  local skillID, value = tonumber(requiredSkill[1]), tonumber(requiredSkill[2])
  if not skillID or not value then return false end
  local currentSkill = professionSkill(state, skillID)
  return not currentSkill or currentSkill < value
end

local function chainPredecessors(provider)
  if provider.chainPredecessors then return provider.chainPredecessors end
  local byQuest, seen = {}, {}
  for _, rawID in ipairs(provider:GetQuestIDs()) do
    local questID = tonumber(rawID)
    if number(questID) and questID > 0 and questID == math.floor(questID)
      and not seen[questID] then
      seen[questID] = true
      local quest = provider:GetQuest(questID)
      local nextQuestID = tonumber(quest and quest.nextQuestInChain)
      if number(nextQuestID) and nextQuestID > 0
        and nextQuestID == math.floor(nextQuestID) then
        byQuest[nextQuestID] = byQuest[nextQuestID] or {}
        byQuest[nextQuestID][#byQuest[nextQuestID] + 1] = questID
      end
    end
  end
  provider.chainPredecessors = byQuest
  return byQuest
end

local function chainPredecessorPending(provider, state, questID)
  local predecessors = chainPredecessors(provider)[questID]
  if type(predecessors) ~= "table" then return false end
  for _, predecessorID in ipairs(predecessors) do
    if completed(state, predecessorID) then return false end
  end
  local level = tonumber(state.level)
  for _, predecessorID in ipairs(predecessors) do
    local predecessor = provider:GetQuest(predecessorID)
    local maximumLevel = tonumber(predecessor and predecessor.requiredMaxLevel)
    if type(predecessor) == "table"
      and not repeatable(provider, predecessor)
      and predecessor.hidden ~= true and predecessor.isHidden ~= true
      and not predecessor.incompletePickup
      and (provider.options.ignoreRequiredMaxLevel == true
        or not maximumLevel or maximumLevel <= 0 or not level or level <= maximumLevel) then
      local identityOK = identityAllowed(provider, state, predecessor, true)
      if identityOK then return true end
    end
  end
  return false
end

local function eligible(provider, state, quest, options)
  if type(quest) ~= "table" then return false, "missing_master_record" end
  local questID = tonumber(quest.id)
  if not number(questID) then return false, "invalid_quest_id" end
  local allowRepeatable = type(options) == "table"
    and hasID(options.allowRepeatableQuestIDs, questID)
  if repeatable(provider, quest) and not allowRepeatable then return false, "repeatable" end
  if quest.hidden == true or quest.isHidden == true then return false, "hidden" end
  if completed(state, questID) or active(state, questID) then return false, "already_active_or_complete" end
  if quest.incompletePickup then return false, "incomplete_pickup" end

  local identityOK, identityReason = identityAllowed(provider, state, quest, false)
  if not identityOK then return false, identityReason end

  local level = tonumber(state.level)
  local requiredLevel = tonumber(quest.requiredLevel)
  if requiredLevel and level and level < requiredLevel then return false, "level" end
  if provider.options.ignoreRequiredMaxLevel ~= true then
    local requiredMaxLevel = tonumber(quest.requiredMaxLevel)
    if requiredMaxLevel and requiredMaxLevel > 0 and level and level > requiredMaxLevel then
      return false, "max_level"
    end
  end

  if not (type(options) == "table" and options.ignorePrerequisites == true) then
    local single = quest.preQuestSingle
    if type(single) == "table" and next(single) ~= nil then
      if not anyCompleted(state, single) then
        if singlePrerequisiteBlocked(provider, state, quest) then
          return false, "pre_quest_exclusive"
        end
        return false, "pre_quest_single"
      end
    elseif type(quest.preQuestGroup) == "table" and next(quest.preQuestGroup) ~= nil then
      if not prerequisiteGroupSatisfied(provider, state, quest.preQuestGroup) then
        return false, "pre_quest_group"
      end
    end
    if provider.options.enforceQuestChainOrder == true
      and chainPredecessorPending(provider, state, questID) then
      return false, "pre_quest_chain"
    end
  end

  local parentQuest = tonumber(quest.parentQuest)
  if parentQuest and parentQuest ~= 0 and not active(state, parentQuest) then
    return false, "parent_quest"
  end

  local nextQuestInChain = tonumber(quest.nextQuestInChain)
  if nextQuestInChain and nextQuestInChain ~= 0
    and (active(state, nextQuestInChain) or completed(state, nextQuestInChain)) then
    return false, "later_quest_active_or_complete"
  end

  if anyActiveOrCompleted(state, quest.exclusiveTo) then return false, "exclusive_quest" end

  local availableStartingWith = tonumber(quest.availableStartingWith)
  if availableStartingWith and availableStartingWith ~= 0
    and not (active(state, availableStartingWith) or completed(state, availableStartingWith)) then
    return false, "available_starting_with"
  end

  local availableUntilCompleted = tonumber(quest.availableUntilCompleted)
  if availableUntilCompleted and availableUntilCompleted ~= 0
    and completed(state, availableUntilCompleted) then
    return false, "available_until_completed"
  end

  local disabledByQuest = tonumber(quest.disabledByQuest)
  if disabledByQuest and disabledByQuest ~= 0 and active(state, disabledByQuest) then
    return false, "disabled_by_quest"
  end

  if breadcrumbTargetUnavailable(state, quest) then return false, "breadcrumb_target" end
  for _, breadcrumbID in ipairs(type(quest.breadcrumbs) == "table" and quest.breadcrumbs or {}) do
    if active(state, breadcrumbID) then return false, "active_breadcrumb" end
  end

  local requiredSpell = tonumber(quest.requiredSpell)
  if requiredSpell and requiredSpell ~= 0 then
    local knows = hasID(state.knownSpells, math.abs(requiredSpell))
      or hasID(state.knownRecipes, math.abs(requiredSpell))
    if requiredSpell > 0 and not knows then return false, "required_spell" end
    if requiredSpell < 0 and knows then return false, "forbidden_spell" end
  end

  if requiredSkillUnavailable(state, quest) then return false, "required_skill" end

  local minimumRep = quest.requiredMinRep
  if type(minimumRep) == "table" then
    local factionID, value = tonumber(minimumRep[1]), tonumber(minimumRep[2])
    if factionID and value
      and (tonumber(lookup(state.reputation, factionID)) or 0) < value then
      return false, "required_reputation"
    end
  end
  local maximumRep = quest.requiredMaxRep
  if type(maximumRep) == "table" then
    local factionID, value = tonumber(maximumRep[1]), tonumber(maximumRep[2])
    if factionID and value
      and (tonumber(lookup(state.reputation, factionID)) or 0) > value then
      return false, "maximum_reputation"
    end
  end

  return true
end

-- Quest IDs whose active or completed status eligible() reads for a quest,
-- including the quest itself. Its other inputs are the player's level,
-- identity, skills, spells, and reputation.
function QuestAvailability:StateInputIDs(questID)
  self.stateInputs = self.stateInputs or {}
  local cached = self.stateInputs[questID]
  if cached then return cached end
  local ids, seen = {}, {}
  local function add(id)
    id = tonumber(id)
    if not number(id) or id == 0 then return end
    id = math.abs(id)
    if not seen[id] then
      seen[id] = true
      ids[#ids + 1] = id
    end
  end
  local function addAll(values)
    for _, id in ipairs(type(values) == "table" and values or {}) do add(id) end
  end
  add(questID)
  local quest = self:GetQuest(questID)
  if type(quest) == "table" then
    addAll(quest.preQuestSingle)
    for _, id in ipairs(type(quest.preQuestGroup) == "table"
        and quest.preQuestGroup or {}) do
      add(id)
      local prerequisite = tonumber(id) and self:GetQuest(math.abs(tonumber(id)))
      addAll(prerequisite and prerequisite.exclusiveTo)
    end
    for _, id in ipairs(type(quest.preQuestSingle) == "table"
        and quest.preQuestSingle or {}) do
      local prerequisiteID = tonumber(id)
      local prerequisite = prerequisiteID and prerequisiteID ~= 0
        and self:GetQuest(math.abs(prerequisiteID))
      addAll(prerequisite and prerequisite.exclusiveTo)
    end
    addAll(quest.exclusiveTo)
    add(quest.parentQuest)
    add(quest.nextQuestInChain)
    add(quest.availableStartingWith)
    add(quest.availableUntilCompleted)
    add(quest.disabledByQuest)
    add(quest.breadcrumbForQuestId)
    addAll(quest.breadcrumbs)
  end
  if self.options.enforceQuestChainOrder == true then
    for _, predecessorID in ipairs(chainPredecessors(self)[questID] or {}) do
      add(predecessorID)
    end
  end
  self.stateInputs[questID] = ids
  return ids
end

function QuestAvailability.New(masterData, options)
  if type(masterData) ~= "table"
    or type(masterData.GetQuestIDs) ~= "function"
    or type(masterData.GetQuest) ~= "function" then
    error("Quest master data must expose GetQuestIDs() and GetQuest(id)", 2)
  end
  return setmetatable({
    masterData = masterData,
    options = type(options) == "table" and options or {},
    cache = {},
  }, { __index = QuestAvailability })
end

function QuestAvailability.FromQuestie(questieDB, libQuestieDB, options)
  if type(libQuestieDB) ~= "table" or type(libQuestieDB.Quest) ~= "table"
    or type(libQuestieDB.Quest.GetAllIds) ~= "function"
    or type(libQuestieDB.Quest.GetAll) ~= "function" then
    error("LibQuestieDB Quest data must expose GetAllIds() and GetAll(id, fields)", 2)
  end

  local fields = {
    "name",
    "startedBy",
    "specialFlags",
    "requiredLevel",
    "questLevel",
    "requiredRaces",
    "requiredClasses",
    "preQuestGroup",
    "preQuestSingle",
    "exclusiveTo",
    "nextQuestInChain",
    "parentQuest",
    "childQuests",
    "breadcrumbForQuestId",
    "breadcrumbs",
    "requiredMaxLevel",
    "availableUntilCompleted",
    "availableStartingWith",
    "requiredSpell",
    "requiredSkill",
    "requiredMinRep",
    "requiredMaxRep",
    "disabledByQuest",
  }
  local repeatableFlag = 1
  local specialFlags = type(libQuestieDB.Enum) == "table"
    and libQuestieDB.Enum.specialFlags
  if type(specialFlags) == "table"
    and number(tonumber(specialFlags.REPEATABLE))
    and tonumber(specialFlags.REPEATABLE) > 0 then
    repeatableFlag = tonumber(specialFlags.REPEATABLE)
  end
  local fieldIndex = {}
  for index, name in ipairs(fields) do fieldIndex[name] = index end

  local masterData
  for _, cached in ipairs(questMasterDataCache) do
    if cached.questieDB == questieDB and cached.libQuestieDB == libQuestieDB then
      masterData = cached.masterData
      break
    end
  end
  if not masterData then
    masterData = {}
    local cachedQuestIDs
    local cachedQuestRecords = {}
    function masterData:GetQuestIDs()
      if not cachedQuestIDs then
        local ids = libQuestieDB.Quest.GetAllIds()
        if type(ids) ~= "table" then error("LibQuestieDB returned no quest ID list", 2) end
        cachedQuestIDs = copyArray(ids)
      end
      return copyArray(cachedQuestIDs)
    end
    function masterData:GetQuest(id)
      id = tonumber(id)
      if not number(id) then return nil end
      if cachedQuestRecords[id] ~= nil then
        return cachedQuestRecords[id] or nil
      end
      local packed = libQuestieDB.Quest.GetAll(id, fields)
      if type(packed) ~= "table" then
        cachedQuestRecords[id] = false
        return nil
      end
      local quest = { id = id }
      for _, name in ipairs(fields) do
        quest[name] = packed[fieldIndex[name]]
      end
      quest.level = quest.questLevel
      -- Some placeholder records have a starter but explicitly empty quest data.
      if tonumber(quest.questLevel) == 0 and tonumber(quest.requiredLevel) == 0 then
        local stages = libQuestieDB.Quest.GetAll(id, { "finishedBy", "objectives" })
        if type(stages) == "table" then
          local finishers, objectives = stages[1], stages[2]
          quest.incompletePickup = type(finishers) == "table" and next(finishers) == nil
            and type(objectives) == "table" and next(objectives) == nil or nil
        end
      end
      if type(questieDB) == "table" and type(questieDB.IsHidden) == "function" then
        quest.hidden = questieDB.IsHidden(id) == true
      end
      cachedQuestRecords[id] = quest
      return quest
    end
    questMasterDataCache[#questMasterDataCache + 1] = {
      questieDB = questieDB,
      libQuestieDB = libQuestieDB,
      masterData = masterData,
    }
  end
  local providerOptions = {}
  for key, value in pairs(type(options) == "table" and options or {}) do
    providerOptions[key] = value
  end
  if providerOptions.factionRaceMasks == nil and type(libQuestieDB.Enum) == "table" then
    providerOptions.factionRaceMasks = libQuestieDB.Enum.factionRaceMasks
  end
  if providerOptions.repeatableFlag == nil then
    providerOptions.repeatableFlag = repeatableFlag
  end
  return QuestAvailability.New(masterData, providerOptions)
end

function QuestAvailability.FromPorts(options)
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) == "table"
    and type(catalog.GetQuestAvailabilityProvider) == "function" then
    return catalog.GetQuestAvailabilityProvider(options)
  end

  local ports = ToDo.Ports
  if type(ports) ~= "table" or type(ports.Get) ~= "function" then
    error("Quest availability integration ports are unavailable", 2)
  end
  local questieDB, databaseError = ToDo.QuestieData.Database()
  if not questieDB then error(databaseError, 2) end
  return QuestAvailability.FromQuestie(questieDB, ports.Get("questieDB"), options)
end

function QuestAvailability:GetQuest(questID)
  questID = tonumber(questID)
  if not number(questID) then return nil end
  if self.cache[questID] ~= nil then return self.cache[questID] or nil end
  local quest = self.masterData:GetQuest(questID)
  if type(quest) == "table" then
    local copy = {}
    for key, value in pairs(quest) do copy[key] = value end
    copy.id = tonumber(copy.id) or questID
    self.cache[questID] = copy
    return copy
  end
  self.cache[questID] = false
end

function QuestAvailability:GetQuestIDs()
  local ids = self.masterData:GetQuestIDs()
  if type(ids) ~= "table" then error("Quest master data returned no quest ID list", 2) end
  return ids
end

local function evaluate(provider, state, rawIDs, sortIDs, options)
  if type(state) ~= "table" then error("projected player state must be a table", 2) end
  local ids, seen = {}, {}
  for _, rawID in ipairs(rawIDs) do
    local questID = tonumber(rawID)
    if number(questID) and questID > 0 and questID == math.floor(questID)
      and not seen[questID] then
      ids[#ids + 1] = questID
      seen[questID] = true
    end
  end
  if sortIDs then table.sort(ids) end

  local result = {
    questIDs = {},
    available = {},
    records = {},
    excluded = {},
    missingRecords = {},
  }
  for _, questID in ipairs(ids) do
    local quest = provider:GetQuest(questID)
    result.records[questID] = quest
    result.available[questID] = false
    if not quest then
      result.missingRecords[questID] = true
    else
      local allowed, reason = eligible(provider, state, quest, options)
      if allowed then
        result.available[questID] = true
        result.questIDs[#result.questIDs + 1] = questID
      else
        result.excluded[questID] = reason
      end
    end
  end
  return result
end

function QuestAvailability:Evaluate(state, options)
  return evaluate(self, state, self:GetQuestIDs(), true, options)
end

function QuestAvailability:EvaluateQuestIDs(state, questIDs, options)
  if type(questIDs) ~= "table" then
    error("Quest availability evaluation requires a quest ID list", 2)
  end
  return evaluate(self, state, questIDs, false, options)
end

function QuestAvailability:PrerequisiteBlockedQuestIDs(state, availability)
  if type(state) ~= "table" then error("projected player state must be a table", 2) end
  if type(availability) ~= "table" or type(availability.excluded) ~= "table" then
    error("strict quest availability is required", 2)
  end
  local questIDs = {}
  for questID, reason in pairs(availability.excluded) do
    questID = tonumber(questID)
    if number(questID) and (reason == "pre_quest_single" or reason == "pre_quest_group"
        or reason == "pre_quest_chain") then
      local quest = availability.records and availability.records[questID]
        or self:GetQuest(questID)
        local allowed = not singlePrerequisiteBlocked(self, state, quest)
          and eligible(self, state, quest, { ignorePrerequisites = true })
      if allowed then questIDs[#questIDs + 1] = questID end
    end
  end
  table.sort(questIDs)
  return questIDs
end

function QuestAvailability:EvaluatePotential(state, options)
  if type(state) ~= "table" then error("projected player state must be a table", 2) end
  local enforceRequiredSkill = type(options) == "table"
    and options.enforceRequiredSkill == true
  local rawIDs = self:GetQuestIDs()
  local ids, seen = {}, {}
  for _, rawID in ipairs(rawIDs) do
    local questID = tonumber(rawID)
    if number(questID) and questID > 0 and questID == math.floor(questID)
      and not seen[questID] then
      ids[#ids + 1] = questID
      seen[questID] = true
    end
  end
  table.sort(ids)

  local result = {
    questIDs = {},
    potential = {},
    records = {},
    excluded = {},
    missingRecords = {},
  }
  for _, questID in ipairs(ids) do
    local quest = self:GetQuest(questID)
    result.records[questID] = quest
    if not quest then result.missingRecords[questID] = true end

    local allowRepeatable = type(options) == "table"
      and hasID(options.allowRepeatableQuestIDs, questID)
    local allowed, reason
    if quest and repeatable(self, quest) and not allowRepeatable then
      reason = "repeatable"
    elseif completed(state, questID) then
      reason = "completed"
    elseif active(state, questID) or not quest then
      allowed = true
    elseif anyActiveOrCompleted(state, quest.exclusiveTo) then
      reason = "exclusive_quest"
    elseif singlePrerequisiteBlocked(self, state, quest) then
      reason = "pre_quest_exclusive"
    elseif breadcrumbTargetUnavailable(state, quest) then
      reason = "breadcrumb_target"
    elseif quest.hidden == true or quest.isHidden == true then
      reason = "hidden"
    elseif quest.incompletePickup then
      reason = "incomplete_pickup"
    else
      allowed, reason = identityAllowed(self, state, quest, true)
      if allowed and enforceRequiredSkill and requiredSkillUnavailable(state, quest) then
        allowed, reason = false, "required_skill"
      end
    end
    if allowed then
      result.potential[questID] = true
      result.questIDs[#result.questIDs + 1] = questID
    else
      result.potential[questID] = false
      result.excluded[questID] = reason
    end
  end
  return result
end

function QuestAvailability:Compare(state, liveAvailableIDs)
  local projected = self:Evaluate(state)
  local live = {}
  for questID, available in pairs(type(liveAvailableIDs) == "table" and liveAvailableIDs or {}) do
    local id = tonumber(questID)
    if available == true and number(id) and id > 0 then live[id] = true end
  end
  local onlyProjected, onlyLive, matched = {}, {}, {}
  local seen = {}
  for questID, available in pairs(projected.available) do
    if available == true then seen[questID] = true end
  end
  for questID in pairs(live) do seen[questID] = true end
  for questID in pairs(seen) do
    if projected.available[questID] and live[questID] then
      matched[#matched + 1] = questID
    elseif projected.available[questID] then
      onlyProjected[#onlyProjected + 1] = questID
    else
      onlyLive[#onlyLive + 1] = questID
    end
  end
  table.sort(onlyProjected)
  table.sort(onlyLive)
  table.sort(matched)
  return {
    projected = projected,
    matched = matched,
    onlyProjected = onlyProjected,
    onlyLive = onlyLive,
    inParity = #onlyProjected == 0 and #onlyLive == 0,
  }
end
