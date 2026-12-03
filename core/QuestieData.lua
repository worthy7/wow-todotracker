local _, ToDo = ...
ToDo = ToDo or {}

-- QuestieDB-shaped master data built only from LibQuestieDB plus Questie's
-- static policy tables (quest blacklist, quest-tag corrections, drop rates).
-- The live addon and the offline planner both use this adapter, so neither
-- depends on Questie's runtime caches, user settings, or the current player.
local QuestieData = {}
ToDo.QuestieData = QuestieData

local QUEST_TAG_IDS = {
  ELITE = 1,
  CLASS = 21,
  PVP = 41,
  RAID = 62,
  DUNGEON = 81,
  WORLD_EVENT = 82,
  LEGENDARY = 83,
  ESCORT = 84,
  HEROIC = 85,
  RAID_10 = 88,
  RAID_25 = 89,
}

local QUEST_FIELDS = {
  "name", "startedBy", "finishedBy", "requiredLevel", "questLevel",
  "requiredMaxLevel", "objectivesText", "objectives", "triggerEnd",
  "specialFlags", "requiredSourceItems", "requiredRaces", "requiredClasses",
}
local NPC_FIELDS = { "name", "spawns", "friendlyToFaction", "subName", "npcFlags" }
local OBJECT_FIELDS = { "name", "spawns" }
local ITEM_FIELDS = { "name", "startQuest", "npcDrops", "objectDrops", "vendors" }

local databases = {}
local zoneDatabases = {}
local policies = {}

local function getEntity(entity, id, fields)
  id = tonumber(id)
  if not id or type(entity) ~= "table" or type(entity.GetAll) ~= "function" then
    return nil
  end
  local values = entity.GetAll(id, fields)
  if type(values) ~= "table" then return nil end
  local record = {}
  for index, field in ipairs(fields) do record[field] = values[index] end
  return record
end

local function insertObjective(list, objective, first)
  if first then
    table.insert(list, 1, objective)
  else
    list[#list + 1] = objective
  end
end

local function nonZero(value)
  return value ~= 0 and value or nil
end

function QuestieData.EffectiveQuestLevel(quest, playerLevel)
  if type(quest) ~= "table" then return nil end
  local questLevel = tonumber(quest.questLevel or quest.level)
  if questLevel ~= -1 then return questLevel end
  local requiredLevel = tonumber(quest.requiredLevel)
  playerLevel = tonumber(playerLevel)
  if requiredLevel == nil or playerLevel == nil then return nil end
  return math.max(requiredLevel, playerLevel)
end

-- Mirrors Questie's QuestieDB.GetQuest ObjectiveData: database objectives in
-- quest-log order, with LibQuestieDB's per-quest ordering exceptions.
local function objectiveData(lib, questID, objectives, triggerEnd)
  local first = type(lib.ObjectiveFirst) == "table" and lib.ObjectiveFirst or {}
  local function isFirst(name)
    return type(first[name]) == "table" and first[name][questID] ~= nil
  end
  local data = {}
  if type(objectives) == "table" then
    for _, row in pairs(type(objectives[1]) == "table" and objectives[1] or {}) do
      if type(row) == "table" then
        data[#data + 1] = { Type = "monster", Id = row[1], Text = row[2], Icon = nonZero(row[3]) }
      end
    end
    for _, row in pairs(type(objectives[2]) == "table" and objectives[2] or {}) do
      if type(row) == "table" then
        insertObjective(data, { Type = "object", Id = row[1], Text = row[2],
          Icon = nonZero(row[3]) }, isFirst("objectObjectiveFirst"))
      end
    end
    for _, row in pairs(type(objectives[3]) == "table" and objectives[3] or {}) do
      if type(row) == "table" then
        insertObjective(data, { Type = "item", Id = row[1], Text = row[2],
          Icon = nonZero(row[3]) }, isFirst("itemObjectiveFirst"))
      end
    end
    if type(objectives[4]) == "table" then
      data[#data + 1] = { Type = "reputation", Id = objectives[4][1],
        RequiredRepValue = objectives[4][2] }
    end
    for _, row in pairs(type(objectives[5]) == "table" and objectives[5] or {}) do
      if type(row) == "table" then
        insertObjective(data, { Type = "killcredit", IdList = row[1], RootId = row[2],
          Text = row[3], Icon = nonZero(row[4]) }, isFirst("killCreditObjectiveFirst"))
      end
    end
    for _, row in pairs(type(objectives[6]) == "table" and objectives[6] or {}) do
      if type(row) == "table" then
        insertObjective(data, { Type = "spell", Id = row[1], Text = row[2],
          ItemSourceId = row[3] }, isFirst("spellObjectiveFirst"))
      end
    end
  end
  if type(triggerEnd) == "table" then
    insertObjective(data, { Type = "event", Text = triggerEnd[1],
      Coordinates = triggerEnd[2] }, isFirst("eventObjectiveFirst"))
  end
  return data
end

function QuestieData.New(lib, policy)
  assert(type(lib) == "table" and type(lib.Quest) == "table",
    "LibQuestieDB quest data is required")
  policy = type(policy) == "table" and policy or {}
  local hiddenQuests = type(policy.hiddenQuests) == "table" and policy.hiddenQuests or {}
  local tagCorrections = type(policy.questTagCorrections) == "table"
    and policy.questTagCorrections or {}
  local dropDB = policy.dropDB
  local questCache = {}
  local vendorRecipeItems

  local database = { questTagIds = QUEST_TAG_IDS }

  function database.GetQuest(id)
    id = tonumber(id)
    if not id then return nil end
    local cached = questCache[id]
    if cached ~= nil then return cached or nil end
    local quest = getEntity(lib.Quest, id, QUEST_FIELDS)
    if not quest then
      questCache[id] = false
      return nil
    end
    local starters = type(quest.startedBy) == "table" and quest.startedBy or {}
    local finishers = type(quest.finishedBy) == "table" and quest.finishedBy or {}
    quest.Id = id
    quest.level = tonumber(quest.questLevel)
    quest.isHidden = database.IsHidden(id)
    quest.IsRepeatable = database.IsRepeatable(id)
    quest.Starts = { NPC = starters[1], GameObject = starters[2], Item = starters[3] }
    quest.Finisher = { NPC = finishers[1], GameObject = finishers[2] }
    quest.ObjectiveData = objectiveData(lib, id, quest.objectives, quest.triggerEnd)
    questCache[id] = quest
    return quest
  end

  function database.GetEffectiveQuestLevel(id, playerLevel)
    return QuestieData.EffectiveQuestLevel(database.GetQuest(id), playerLevel)
  end

  function database.IsHidden(id)
    return hiddenQuests[tonumber(id)] == true
  end

  function database.IsRepeatable(id)
    local flags = type(lib.Quest.Get) == "function"
      and tonumber(lib.Quest.Get(tonumber(id), "specialFlags")) or nil
    return flags ~= nil and flags % 2 == 1
  end

  function database.GetQuestTagInfo(id)
    local correction = tagCorrections[tonumber(id)]
    if type(correction) == "table" then return correction[1], correction[2] end
  end

  function database:GetNPC(id)
    local npc = getEntity(lib.Npc, id, NPC_FIELDS)
    if npc then npc.id = tonumber(id) end
    return npc
  end

  function database:GetObject(id)
    local object = getEntity(lib.Object, id, OBJECT_FIELDS)
    if object then object.id = tonumber(id) end
    return object
  end

  function database:GetItem(id)
    local item = getEntity(lib.Item, id, ITEM_FIELDS)
    if not item then return nil end
    item.Id = tonumber(id)
    local sources = {}
    for _, npcID in ipairs(type(item.vendors) == "table" and item.vendors or {}) do
      sources[#sources + 1] = { Vendor = true, Id = npcID }
    end
    item.Sources = sources
    return item
  end

  function database:GetVendorRecipeItems()
    if vendorRecipeItems then return vendorRecipeItems end
    if type(lib.Item) ~= "table" or type(lib.Item.GetAllIds) ~= "function"
      or type(lib.Item.GetAll) ~= "function" then
      return nil, "QuestieDB cannot enumerate item names and vendors."
    end
    local itemIDs = lib.Item.GetAllIds()
    if type(itemIDs) ~= "table" then
      return nil, "QuestieDB returned no item ID list."
    end
    local itemClasses = type(lib.Enum) == "table" and lib.Enum.itemClasses
    local recipeClassID = tonumber(type(itemClasses) == "table" and itemClasses.RECIPE) or 9
    local items = {}
    for _, itemID in ipairs(itemIDs) do
      local item = getEntity(lib.Item, itemID, { "name", "class", "vendors" })
      if item and tonumber(item.class) == recipeClassID and type(item.name) == "string"
        and (item.name:find(": ", 1, true) or item.name:find("：", 1, true))
        and type(item.vendors) == "table" and next(item.vendors) then
        local vendorNPCIDs = {}
        for _, npcID in ipairs(item.vendors) do
          local numericNPCID = tonumber(npcID)
          if numericNPCID then vendorNPCIDs[#vendorNPCIDs + 1] = numericNPCID end
        end
        items[#items + 1] = {
          itemID = tonumber(itemID),
          name = item.name,
          vendorNPCIDs = vendorNPCIDs,
        }
      end
    end
    table.sort(items, function(first, second) return first.itemID < second.itemID end)
    vendorRecipeItems = items
    return vendorRecipeItems
  end

  if type(dropDB) == "table" and type(dropDB.GetItemDroprate) == "function" then
    function database.GetItemDroprate(itemID, npcID)
      return dropDB.GetItemDroprate(itemID, npcID)
    end
  end
  return database
end

local function decodeTable(value, label)
  if type(value) == "table" then return value end
  if type(value) ~= "string" then return nil end
  local loader = loadstring or load
  if type(loader) ~= "function" then return nil end
  local chunk = loader(value, "@QuestieDB:" .. label)
  if not chunk then return nil end
  if type(setfenv) == "function" then setfenv(chunk, {}) end
  local ok, result = pcall(chunk)
  return ok and type(result) == "table" and result or nil
end

local function mergedTable(private, name)
  local base = decodeTable(private[name], name)
  if not base then return nil end
  local merged = {}
  for key, value in pairs(base) do merged[key] = value end
  for key, value in pairs(decodeTable(private[name .. "Override"], name .. "Override") or {}) do
    merged[key] = value
  end
  return merged
end

-- Mirrors Questie's ZoneDB lookups; dungeon locations also return their
-- primary area ID and name for callers that need to preserve instance identity.
function QuestieData.NewZoneDB(lib)
  local support = type(lib) == "table" and type(lib.Support) == "table"
    and type(lib.Support.Get) == "function" and lib.Support.Get("ZoneDB")
  local private = type(support) == "table" and support.private
  if type(private) ~= "table" then
    return nil, "QuestieDB zone mapping is unavailable."
  end
  local areaMap = mergedTable(private, "areaIdToUiMapId")
  if not areaMap then return nil, "QuestieDB AreaID-to-map data is unavailable." end
  local parents = mergedTable(private, "subZoneToParentZone") or {}
  local dungeons = type(private.dungeons) == "table" and private.dungeons or {}
  local alternatives = {}
  for areaID, dungeon in pairs(dungeons) do
    for _, alternativeID in ipairs(type(dungeon) == "table"
        and type(dungeon[2]) == "table" and dungeon[2] or {}) do
      alternatives[alternativeID] = tonumber(areaID) or areaID
    end
  end

  local zoneDB = { areaMap = areaMap, dungeons = dungeons }
  function zoneDB:GetUiMapIdByAreaId(areaID)
    return areaMap[areaID] or areaMap[tonumber(areaID)]
  end
  function zoneDB:GetParentZoneId(areaID)
    return alternatives[areaID] or parents[areaID] or parents[tostring(areaID)]
  end
  function zoneDB:GetDungeonLocation(areaID)
    local requestedID = tonumber(areaID) or areaID
    local primaryID = alternatives[requestedID]
      or alternatives[tostring(requestedID)] or requestedID
    local dungeon = dungeons[primaryID] or dungeons[tostring(primaryID)]
    if type(dungeon) ~= "table" then return nil end
    return type(dungeon[4]) == "table" and dungeon[4] or nil,
      tonumber(primaryID) or primaryID,
      type(dungeon[1]) == "string" and dungeon[1] or nil
  end
  return zoneDB
end

-- Reads Questie's static policy modules without its runtime-mutated copies,
-- so holiday toggles and user-hidden quests do not change planning.
function QuestieData.Policy(loader)
  if type(loader) ~= "table" or type(loader.ImportModule) ~= "function" then
    return {}
  end
  local function import(name)
    local ok, module = pcall(loader.ImportModule, loader, name)
    return ok and type(module) == "table" and module or nil
  end
  local blacklist = import("QuestieQuestBlacklist")
  local questieDB = import("QuestieDB")
  local dropDB = import("DropDB")
  local private = questieDB and type(questieDB.private) == "table" and questieDB.private
  local tagCorrections = private and type(private.questTagCorrections) == "table"
    and private.questTagCorrections or nil
  -- The live loader endpoint is rebuilt per lookup; its modules are stable.
  for _, cached in ipairs(policies) do
    if cached.blacklist == blacklist and cached.tagCorrections == tagCorrections
      and cached.dropDB == dropDB then
      return cached.policy
    end
  end
  local policy = { questTagCorrections = tagCorrections, dropDB = dropDB }
  if blacklist and type(blacklist.Load) == "function" then
    local ok, hidden = pcall(blacklist.Load, blacklist)
    policy.hiddenQuests = ok and type(hidden) == "table" and hidden or nil
  end
  if blacklist then
    -- QuestieDB.IsDoable's static event gates: the Scourge Invasion and the
    -- one-time AQ War Effort are inactive outside their flavors.
    local phases, expansions = import("ContentPhases"), import("Expansions")
    local invasionActive = phases and type(phases.IsInvasionActive) == "table"
      and expansions and phases.IsInvasionActive[expansions.Current] == true
    local hidden = policy.hiddenQuests or {}
    local function hideAll(list)
      for questID in pairs(type(list) == "table" and list or {}) do hidden[questID] = true end
    end
    if not invasionActive then hideAll(blacklist.InvasionQuests) end
    if loader.IsSoD ~= true then hideAll(blacklist.AQWarEffortQuests) end
    policy.hiddenQuests = hidden
  end
  policies[#policies + 1] = {
    blacklist = blacklist,
    tagCorrections = tagCorrections,
    dropDB = dropDB,
    policy = policy,
  }
  return policy
end

local function ports()
  local portsModule = ToDo.Ports
  if type(portsModule) ~= "table" or type(portsModule.Get) ~= "function" then return nil end
  return portsModule
end

function QuestieData.Database()
  local portsModule = ports()
  if not portsModule then return nil, "Questie integration ports are unavailable." end
  local lib = portsModule.Get("questieDB")
  if type(lib) ~= "table" or type(lib.Quest) ~= "table" then
    return nil, "LibQuestieDB is unavailable."
  end
  local policy = QuestieData.Policy(portsModule.Get("questie"))
  for _, cached in ipairs(databases) do
    if cached.lib == lib and cached.policy == policy then return cached.database end
  end
  local database = QuestieData.New(lib, policy)
  databases[#databases + 1] = { lib = lib, policy = policy, database = database }
  return database
end

function QuestieData.ZoneDB()
  local portsModule = ports()
  if not portsModule then return nil, "Questie integration ports are unavailable." end
  local lib = portsModule.Get("questieDB")
  if type(lib) ~= "table" then return nil, "LibQuestieDB is unavailable." end
  for _, cached in ipairs(zoneDatabases) do
    if cached.lib == lib then return cached.zoneDB end
  end
  local zoneDB, reason = QuestieData.NewZoneDB(lib)
  if not zoneDB then return nil, reason end
  zoneDatabases[#zoneDatabases + 1] = { lib = lib, zoneDB = zoneDB }
  return zoneDB
end
