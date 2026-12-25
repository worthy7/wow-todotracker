local _, ToDo = ...
ToDo = ToDo or {}

local Catalog = {}
ToDo.TaskGoalCatalog = Catalog

local function hasID(values, id)
  return type(values) == "table"
    and (values[id] == true or values[tostring(id)] == true
      or type(values[id] or values[tostring(id)]) == "table")
end

local function hasValues(values)
  if type(values) ~= "table" then return false end
  return next(values) ~= nil
end

local function integration(name)
  local ports = ToDo.Ports
  return type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get(name) or nil
end

local function questieDatabase()
  return ToDo.QuestieData.Database()
end

local function tagStatus(database, questID, tagName)
  if type(database) ~= "table" or type(database.GetQuestTagInfo) ~= "function" then
    return nil
  end
  local ok, tagID, name = pcall(database.GetQuestTagInfo, questID)
  if ok and (tagID ~= nil or name ~= nil) then
    local tagIDs = type(database.questTagIds) == "table" and database.questTagIds or {}
    local expectedID = tonumber(tagIDs[tagName])
    local expectedName = tagName:lower()
    return tonumber(tagID) == (expectedID or -1)
      or type(name) == "string" and name:lower() == expectedName
  end
end

local starterCategoryCache = {}
local BOOK_QUEST_NPCS = {
  [211033] = true,
  [211022] = true,
}

local function matchingBookQuestStarter(npcIDs)
  for _, npcID in pairs(type(npcIDs) == "table" and npcIDs or {}) do
    if BOOK_QUEST_NPCS[tonumber(npcID)] then return true end
  end
  return false
end
function Catalog.IsBookQuest(questID, record, database)
  local starters = type(record) == "table" and (record.startedBy or record.Starts)
  local npcIDs = type(starters) == "table" and (starters[1] or starters.NPC)
  if type(npcIDs) == "table" then
    return matchingBookQuestStarter(npcIDs)
  end
  if type(starters) == "table"
    and (type(starters[2] or starters.GameObject) == "table"
      or type(starters[3] or starters.Item) == "table") then
    return false
  end

  questID = tonumber(questID)
  database = database or integration("questieDB")
  local quest = type(database) == "table" and database.Quest
  if not questID or type(quest) ~= "table" or type(quest.Get) ~= "function" then
    return nil, "QuestieDB quest starter data is unavailable."
  end
  local ok, relation = pcall(quest.Get, questID, "startedBy")
  if not ok or type(relation) ~= "table" then
    return nil, "QuestieDB could not read quest starter data."
  end
  npcIDs = relation[1] or relation.NPC
  if type(npcIDs) ~= "table"
    and (type(relation[2] or relation.GameObject) == "table"
      or type(relation[3] or relation.Item) == "table") then
    return false
  end
  if type(npcIDs) ~= "table" then
    return nil, "QuestieDB returned no NPC starter list."
  end
  return matchingBookQuestStarter(npcIDs)
end

local function itemStarterCategory(itemID, questID)
  local lib = integration("questieDB")
  if type(lib) ~= "table" or type(lib.Item) ~= "table"
    or type(lib.Item.GetAll) ~= "function" then
    return nil
  end
  local cache
  for _, candidate in ipairs(starterCategoryCache) do
    if candidate.lib == lib then cache = candidate; break end
  end
  if not cache then
    cache = { lib = lib, items = {} }
    starterCategoryCache[#starterCategoryCache + 1] = cache
  end
  local id = tonumber(itemID)
  if not id then return nil end
  local cached = cache.items[id]
  if cached ~= nil then
    if cached == false then return nil end
    if cached.startQuest == nil then return nil end
    if cached.startQuest ~= tonumber(questID) then return nil, false end
    return cached.category, true
  end
  local ok, fields = pcall(lib.Item.GetAll, id, { "startQuest", "npcDrops" })
  if not ok or type(fields) ~= "table" then
    cache.items[id] = false
    return nil, nil
  end
  local category = hasValues(fields[2]) and "availableQuestMobDrops"
    or "availableQuestOther"
  cache.items[id] = { startQuest = tonumber(fields[1]), category = category }
  if tonumber(fields[1]) == tonumber(questID) then return category, true end
  if fields[1] == nil then return nil end
  return nil, false
end

local function starterCategories(record, questID)
  local categories, unknown = {}, false
  local starters = type(record) == "table" and record.startedBy
  if type(starters) ~= "table" then return categories, true end

  local hasNonNPCStarter = false
  if hasValues(starters[2] or starters.GameObject) then
    categories.availableQuestOther = true
    hasNonNPCStarter = true
  end
  local itemIDs = starters[3] or starters.Item
  if type(itemIDs) == "table" then
    for _, itemID in pairs(itemIDs) do
      local category, isStarter = itemStarterCategory(itemID, questID)
      if isStarter then
        categories[category] = true
        hasNonNPCStarter = true
      elseif isStarter == nil then
        unknown = true
        hasNonNPCStarter = true
      else
        -- QuestieDB lists some objective items beside NPC starters. The item
        -- record's startQuest field distinguishes those from quest starters.
      end
    end
  end
  if not hasNonNPCStarter and hasValues(starters[1] or starters.NPC) then
    categories.availableQuestNPC = true
  end
  if not next(categories) then unknown = true end
  return categories, unknown
end

local function isBlacklistedQuest(questID)
  local availableQuest = ToDo.AvailableQuest
  return type(availableQuest) == "table"
    and type(availableQuest.IsBlacklisted) == "function"
    and availableQuest.IsBlacklisted(questID) == true
end

local function isBlacklistedGoal(goal, questID)
  if type(goal) ~= "table" then return false end
  return goal.blacklisted == true or isBlacklistedQuest(questID)
end

function Catalog.DiscoverQuestGoals(provider, playerState)
  if type(provider) ~= "table" or type(provider.EvaluatePotential) ~= "function" then
    return nil, "Quest availability provider is unavailable."
  end
  if type(playerState) ~= "table" then
    return nil, "Player state is required to discover quest goals."
  end
  local ok, evaluation = pcall(provider.EvaluatePotential, provider, playerState)
  if not ok or type(evaluation) ~= "table" then
    return nil, "Could not evaluate potential quests: " .. tostring(evaluation)
  end

  local goals = {}
  for _, rawQuestID in ipairs(evaluation.questIDs or {}) do
    local questID = tonumber(rawQuestID)
    if questID and not isBlacklistedQuest(questID) then
      local record = evaluation.records and evaluation.records[questID]
      goals[#goals + 1] = {
        id = questID,
        questID = questID,
        title = type(record) == "table" and record.name or nil,
        record = record,
        active = hasID(playerState.activeQuests, questID),
        turnIn = hasID(playerState.questReadyToTurnIn, questID),
      }
    end
  end
  return goals, evaluation
end

local function enabled(filters, id)
  return type(filters) ~= "table" or filters[id] ~= false
end

local function hasQuestFilters(filters)
  if type(filters) ~= "table" then return false end
  for _, id in ipairs({
    "quests", "turnIns", "availableQuests", "availableQuestNPC",
    "availableQuestMobDrops", "availableQuestOther", "bookQuests",
    "pvpQuests", "includeDungeons",
  }) do
    if filters[id] ~= nil then return true end
  end
  return false
end

local function isPvPQuest(database, questID)
  return tagStatus(database, questID, "PVP")
end

function Catalog.IsPvPQuest(questID, database)
  return isPvPQuest(database or questieDatabase(), questID)
end

function Catalog.IsEliteQuest(questID, database)
  return tagStatus(database or questieDatabase(), questID, "ELITE")
end

local function isDungeonQuest(database, questID)
  local tagged = tagStatus(database, questID, "DUNGEON")
  if tagged ~= nil then return tagged end
  local game = integration("wow")
  local questLog = type(game) == "table" and game.C_QuestLog
  if type(questLog) == "table" and type(questLog.GetQuestTagInfo) == "function" then
    local ok, info = pcall(questLog.GetQuestTagInfo, questID)
    if ok and type(info) == "table" then
      local tagIDs = type(database) == "table" and database.questTagIds or {}
      local expectedID = tonumber(type(tagIDs) == "table" and tagIDs.DUNGEON) or 81
      return tonumber(info.tagID) == expectedID
        or type(info.tagName) == "string" and info.tagName:lower() == "dungeon"
    end
  end
end

local function needsPvPClassification(goal, filters)
  if filters.pvpQuests == nil then return false end
  if filters.pvpQuests == false then return true end
  if goal.active then
    return filters.quests == false or filters.turnIns == false
  end
  return filters.availableQuestNPC == false
    or filters.availableQuestMobDrops == false
    or filters.availableQuestOther == false
end

local function goalAllowed(goal, filters, database, metadata)
  local questID = tonumber(goal.questID or goal.id)
  if not questID then return false end

  local isBookQuest = Catalog.IsBookQuest(questID, goal.record, database)
  if isBookQuest == nil then
    metadata.unclassifiedBookQuests = metadata.unclassifiedBookQuests + 1
  elseif isBookQuest and not enabled(filters, "bookQuests") then
    return false
  end

  local source
  if goal.active then
    source = goal.turnIn and "turnIns" or "quests"
    if not enabled(filters, source) and not enabled(filters, "pvpQuests") then
      return false
    end
  else
    if not enabled(filters, "availableQuests") then return false end
    local anyCategoryEnabled = enabled(filters, "pvpQuests")
      or enabled(filters, "availableQuestNPC")
      or enabled(filters, "availableQuestMobDrops")
      or enabled(filters, "availableQuestOther")
      or enabled(filters, "bookQuests")
    if not anyCategoryEnabled then return false end
  end

  if filters.includeDungeons == false then
    local dungeon = isDungeonQuest(database, questID)
    if dungeon == true then return false end
    if dungeon == nil then
      metadata.unclassifiedDungeons = metadata.unclassifiedDungeons + 1
      return false
    end
  end

  if goal.active then
    local pvp
    local classifyPvP = needsPvPClassification(goal, filters)
    if classifyPvP then
      pvp = isPvPQuest(database, questID)
    end
    if pvp == true then return enabled(filters, "pvpQuests") end
    if classifyPvP and pvp == nil then
      metadata.unclassifiedPvP = metadata.unclassifiedPvP + 1
      return false
    end
    return enabled(filters, source)
  end

  local pvp
  local classifyPvP = needsPvPClassification(goal, filters)
  if classifyPvP then
    pvp = isPvPQuest(database, questID)
  end
  if pvp == true then return enabled(filters, "pvpQuests") end
  if classifyPvP and pvp == nil then
    metadata.unclassifiedPvP = metadata.unclassifiedPvP + 1
    return false
  end

  if isBookQuest then return enabled(filters, "bookQuests") end

  local categoryFilters = {
    "availableQuestNPC", "availableQuestMobDrops", "availableQuestOther",
  }
  local categoriesRestricted = false
  for _, id in ipairs(categoryFilters) do
    if not enabled(filters, id) then
      categoriesRestricted = true
      break
    end
  end
  if not categoriesRestricted then return true end

  local categories, unknown = starterCategories(goal.record, questID)
  goal.sourceCategories = categories

  for _, id in ipairs(categoryFilters) do
    if enabled(filters, id) then
      if categories[id] then return true end
    end
  end
  if unknown then
    metadata.unclassifiedStarters = metadata.unclassifiedStarters + 1
    return false
  end
  return false
end

function Catalog.FilterQuestGoals(goals, filters, maximumQuestLevel)
  if type(goals) ~= "table" then return nil, "Quest goals must be a table." end
  local applySourceFilters = hasQuestFilters(filters)
  if not applySourceFilters and not maximumQuestLevel then
    local selected = {}
    for _, goal in ipairs(goals) do
      local questID = type(goal) == "table"
        and tonumber(goal.questID or goal.id)
      if not isBlacklistedGoal(goal, questID) then
        selected[#selected + 1] = goal
      end
    end
    return selected, {}
  end

  local selected, metadata = {}, {
    unclassifiedDungeons = 0,
    unclassifiedPvP = 0,
    unclassifiedStarters = 0,
    unclassifiedBookQuests = 0,
  }
  local database = questieDatabase()
  for _, goal in ipairs(goals) do
    if type(goal) == "table" then
      local questID = tonumber(goal.questID or goal.id)
      local record = goal.record
      if not isBlacklistedGoal(goal, questID) then
        if questID then
          local eliteStatus = Catalog.IsEliteQuest(questID, database)
          if type(eliteStatus) == "boolean" then
            goal.isEliteQuest = eliteStatus
          end
        end
        local level = type(record) == "table" and (record.questLevel or record.level)
        if (not maximumQuestLevel
            or ToDo.RouteConstraints.WithinPlanningWindow(level, maximumQuestLevel) ~= false)
          and (not applySourceFilters or goalAllowed(goal, filters, database, metadata)) then
          selected[#selected + 1] = goal
        end
      end
    end
  end
  return selected, metadata
end

function Catalog.GetQuestGoals(provider, playerState, filters, maximumQuestLevel)
  local goals, evaluation = Catalog.DiscoverQuestGoals(provider, playerState)
  if not goals then return nil, evaluation end
  local selected, metadata = Catalog.FilterQuestGoals(goals, filters, maximumQuestLevel)
  if not selected then return nil, metadata end
  metadata = type(metadata) == "table" and metadata or {}
  metadata.evaluation = evaluation
  return selected, metadata
end
