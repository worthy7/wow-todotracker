local FakeQuestie = {}

local function recordFor(records, id)
  if type(records) ~= "table" then return nil end
  return records[id] or records[tostring(id)]
end

local function sortedIDs(records)
  local ids = {}
  for id in pairs(type(records) == "table" and records or {}) do
    local numericID = tonumber(id)
    if numericID and numericID > 0 and numericID == math.floor(numericID) then
      ids[#ids + 1] = numericID
    end
  end
  table.sort(ids)
  return ids
end

local function packFields(record, fields)
  local packed = {}
  if type(record) ~= "table" then return packed end
  for index, field in ipairs(type(fields) == "table" and fields or {}) do
    packed[index] = record[field]
  end
  return packed
end

local function entityAPI(records)
  local api = {}
  function api.Get(id, field)
    local record = recordFor(records, id)
    if field ~= nil then return type(record) == "table" and record[field] or nil end
    return record
  end
  function api.GetAllIds()
    return sortedIDs(records)
  end
  function api.GetAll(id, fields)
    local record = recordFor(records, id)
    if type(record) ~= "table" then return nil end
    return packFields(record, fields)
  end
  return api
end

local function questieQuest(record, id)
  if type(record) ~= "table" then return nil end
  local result = {}
  for key, value in pairs(record) do result[key] = value end
  result.id = tonumber(result.id) or tonumber(id)
  result.ObjectiveData = result.ObjectiveData or result.objectiveData
  result.isHidden = result.isHidden == true or result.hidden == true
  return result
end

function FakeQuestie.new(definitions)
  assert(type(definitions) == "table", "FakeQuestie definitions must be a table")

  local quests = definitions.quests or {}
  local npcs = definitions.npcs or {}
  local items = definitions.items or {}
  local objects = definitions.objects or {}
  local supportData = definitions.support or {}
  local questieDB = {}

  function questieDB.GetQuest(id)
    return questieQuest(recordFor(quests, id), id)
  end
  function questieDB.GetNPC(id)
    return recordFor(npcs, id)
  end
  function questieDB.GetObject(id)
    return recordFor(objects, id)
  end
  function questieDB.GetItem(id)
    return recordFor(items, id)
  end

  local modules = {
    QuestieDB = questieDB,
    ZoneDB = definitions.zoneDB,
    AvailableQuests = definitions.availableQuests,
    TrackerData = definitions.trackerData,
    Phasing = definitions.phasing,
    QuestXP = definitions.questXP,
  }
  for name, module in pairs(type(definitions.modules) == "table" and definitions.modules or {}) do
    modules[name] = module
  end

  local questie = {
    API = definitions.api or { isReady = true },
    db = definitions.db,
    LOWLEVEL_NONE = definitions.LOWLEVEL_NONE,
    LOWLEVEL_ALL = definitions.LOWLEVEL_ALL,
    LOWLEVEL_OFFSET = definitions.LOWLEVEL_OFFSET,
  }
  function questie:ImportModule(name)
    return modules[name]
  end

  local libQuestieDB = {
    Enum = definitions.enums or {
      factionRaceMasks = { Alliance = 1, Horde = 2 },
      npcFlags = { TRAINER = 16 },
    },
    RequireContract = function(version)
      return version == (definitions.contractVersion or 4)
    end,
    Quest = entityAPI(quests),
    Npc = entityAPI(npcs),
    Item = entityAPI(items),
    Object = entityAPI(objects),
    Support = {
      Get = function(name)
        return supportData[name]
      end,
    },
  }

  return {
    data = definitions,
    modules = modules,
    questie = questie,
    questieDB = questieDB,
    libQuestieDB = libQuestieDB,
  }
end

return FakeQuestie
