local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end
ToDo.QuestieSources = {}

local Q = ToDo.QuestieSources
local NPC_FIELDS = { "name", "subName", "friendlyToFaction", "npcFlags", "spawns" }
local ITEM_FIELDS = { "name", "class", "subClass", "teachesSpell", "vendors", "requiredLevel" }
local QUEST_SKILL_FIELDS = { "requiredSkill" }
local QUEST_START_FIELDS = { "name", "startedBy" }
local trainerCache, trainerByName, areaMapCache, recipeItemCache, recipeItemsBySubclassCache
local auctioneerPointCache, auctioneerPointCacheBuilt
local npcCache = {}
local professionDefinitionsCache
local skillUnlockQuestCache
local questieDBSource

local function port(name)
  local ports = ToDo.Ports
  if type(ports) == "table" and type(ports.Get) == "function" then
    return ports.Get(name)
  end
end

local function wow(projectedState)
  local api = port("wow")
  api = type(api) == "table" and api or _G
  if type(projectedState) ~= "table" then return api end

  local projected = setmetatable({}, { __index = api })
  projected.UnitLevel = function() return projectedState.level end
  projected.UnitFactionGroup = function() return projectedState.faction end
  projected.GetItemCount = function(itemID, includeBank)
    local bags = projectedState.bagItems or {}
    local count = tonumber(bags[itemID] or bags[tostring(itemID)]) or 0
    if includeBank then
      local bank = projectedState.bankItems or {}
      count = count + (tonumber(bank[itemID] or bank[tostring(itemID)]) or 0)
    end
    return count
  end
  projected.IsPlayerSpell = function(spellID)
    return projectedState.knownSpells and projectedState.knownSpells[spellID] == true
  end
  projected.IsSpellKnown = projected.IsPlayerSpell
  projected.GetProfessions = function()
    local slots = projectedState.professionSlots or {}
    return slots[1] and 1 or nil, slots[2] and 2 or nil
  end
  projected.GetProfessionInfo = function(index)
    local slots = projectedState.professionSlots or {}
    local profession = slots[index]
    if type(profession) == "table" then
      local name = profession.name or profession.profession
      return name, nil, profession.skill or profession.value,
        profession.maxSkill or profession.maxValue, nil, nil, profession.skillLine
    end
    local name = type(profession) == "string" and profession
    if not name then return end
    local state = projectedState.professions and projectedState.professions[name] or {}
    return name, nil, state.skill or state.value, state.maxSkill or state.maxValue,
      nil, nil, state.skillLine
  end
  return projected
end

local function worldPoint(mapID, x, y, name)
  local geometry = ToDo.RouteGeometry
  if type(geometry) ~= "table" or type(geometry.World) ~= "function" then return nil end
  return geometry.World(mapID, x, y, name)
end

local function playerWorldPoint(projectedState)
  local geometry = ToDo.RouteGeometry
  if type(geometry) ~= "table" then return nil end
  local position = projectedState and projectedState.position
  if type(position) == "table" and number(position.mapID)
    and number(position.x) and number(position.y) then
    return geometry.World(position.mapID, position.x, position.y, "Your current position")
  end
  if type(geometry.Player) == "function" then return geometry.Player() end
end

local CLASS_NAMES = {
  [1] = "Warrior", [2] = "Paladin", [3] = "Hunter", [4] = "Rogue",
  [5] = "Priest", [7] = "Shaman", [8] = "Mage", [9] = "Warlock", [11] = "Druid",
}
local PROFESSION_DATA = {
  Alchemy = { skillLine = 171, spell = 2259, recipeClass = 9, recipeSubClass = 6, aliases = { "alchemist" } },
  Blacksmithing = { skillLine = 164, spell = 2018, recipeClass = 9, recipeSubClass = 4, aliases = { "blacksmith", "smith" } },
  Enchanting = { skillLine = 333, spell = 7411, recipeClass = 9, recipeSubClass = 8, aliases = { "enchanter" } },
  Engineering = { skillLine = 202, spell = 4036, recipeClass = 9, recipeSubClass = 3, aliases = { "engineer" } },
  Herbalism = { skillLine = 182, spell = 2366, aliases = { "herbalist" } },
  Leatherworking = { skillLine = 165, spell = 2108, recipeClass = 9, recipeSubClass = 1, aliases = { "leatherworker" } },
  Mining = { skillLine = 186, spell = 2575, aliases = { "miner" } },
  Skinning = { skillLine = 393, spell = 8613, aliases = { "skinner" } },
  Tailoring = { skillLine = 197, spell = 3908, recipeClass = 9, recipeSubClass = 2, aliases = { "tailor" } },
  Cooking = { skillLine = 185, spell = 2550, recipeClass = 9, recipeSubClass = 5, aliases = { "cook" } },
  ["First Aid"] = { skillLine = 129, spell = 3273, recipeClass = 9, recipeSubClass = 7,
    aliases = { "first aid", "firstaid", "physician", "surgeon" } },
  Fishing = { skillLine = 356, spell = 7620, recipeClass = 9, recipeSubClass = 9,
    aliases = { "fisherman", "fisher", "angler" } },
}
local SHARED_PROFESSION_SOURCES = {
  ["First Aid"] = { skill = "firstAidSkill", recipes = "firstAidRecipes" },
  Cooking = { skill = "cookingSkill", recipes = "cookingRecipes" },
  Fishing = { skill = "fishingSkill", recipes = "fishingRecipes" },
}
local SHARED_PROFESSION_ORDER = { "First Aid", "Cooking", "Fishing" }
local PROFESSION_TASK_KINDS = {
  ["First Aid"] = { skill = "firstAidSkill", recipe = "firstAidRecipe" },
  Cooking = { skill = "cookingSkill", recipe = "cookingRecipe" },
  Fishing = { skill = "fishingSkill", recipe = "fishingRecipe" },
}
local PROFESSION_CAPS = {
  { cap = 75, level = 1, title = "Apprentice", trainerAliases = { "apprentice" } },
  { cap = 150, level = 10, title = "Journeyman", trainerAliases = { "journeyman" } },
  { cap = 225, level = 20, title = "Expert", trainerAliases = { "expert", "superior" } },
  { cap = 300, level = 35, title = "Artisan", trainerAliases = { "artisan", "master" }, questSkillRequirement = 225 },
}
local SKILL_SECONDS_PER_POINT = 120

local function number(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function maxProfessionCap(playerLevel)
  local cap = 0
  for _, tier in ipairs(PROFESSION_CAPS) do
    if number(playerLevel) and playerLevel >= tier.level then cap = tier.cap end
  end
  return cap
end

local function nextProfessionTier(state, playerLevel)
  local skill = state and state.skill or 0
  local maxSkill = state and state.maxSkill or 0
  if skill < maxSkill then return nil end
  local availableCap = maxProfessionCap(playerLevel)
  for _, tier in ipairs(PROFESSION_CAPS) do
    if tier.cap > maxSkill and tier.cap <= availableCap then return tier end
  end
end

local function lower(value)
  return type(value) == "string" and value:lower() or ""
end

local function addUnmapped(rows, source, title, reason, sourceKind, task)
  rows[#rows + 1] = {
    source = source,
    title = type(title) == "string" and title ~= "" and title or "Unlabeled task",
    reason = type(reason) == "string" and reason ~= "" and reason or "No location was resolved.",
    sourceKind = sourceKind,
    task = type(task) == "table" and task or nil,
  }
end

local function playerClass(projectedState)
  local api = wow(projectedState)
  if type(projectedState) == "table" and type(projectedState.class) == "string" then
    local className = projectedState.localizedClass or projectedState.class
    local classID = tonumber(projectedState.classID)
    if not classID then
      for id, knownClassName in pairs(CLASS_NAMES) do
        if knownClassName:lower() == projectedState.class:lower() then
          classID = id
          break
        end
      end
    end
    return className, projectedState.class, classID
  end
  if type(api.UnitClass) == "function" then return api.UnitClass("player") end
end

local function characterKey()
  local api = wow()
  local guid = type(api.UnitGUID) == "function" and api.UnitGUID("player")
  if type(guid) == "string" and guid ~= "" then return guid end
  local name = type(api.UnitName) == "function" and api.UnitName("player")
  local realm = type(api.GetRealmName) == "function" and api.GetRealmName()
  if type(name) == "string" and type(realm) == "string" then return realm .. ":" .. name end
end

local function trainerCheckState(db)
  local key = characterKey()
  if not key then return nil, {} end
  db.trainerChecks = type(db.trainerChecks) == "table" and db.trainerChecks or {}
  db.trainerChecks[key] = type(db.trainerChecks[key]) == "table" and db.trainerChecks[key] or {}
  return key, db.trainerChecks[key]
end

local function questieDB()
  local lib = port("questieDB")
  if lib ~= questieDBSource then
    questieDBSource = lib
    trainerCache, trainerByName, areaMapCache, recipeItemCache, recipeItemsBySubclassCache =
      nil, nil, nil, nil, nil
    auctioneerPointCache, auctioneerPointCacheBuilt = nil, nil
    npcCache = {}
    professionDefinitionsCache = nil
    skillUnlockQuestCache = nil
  end
  if type(lib) ~= "table" or type(lib.Npc) ~= "table" or type(lib.Item) ~= "table" then
    return nil, "QuestieDB is unavailable. Enable the QuestieDB addon to discover trainer and recipe sources."
  end
  if type(lib.RequireContract) == "function" then
    local compatible, reason = lib.RequireContract(4)
    if not compatible then return nil, reason end
  end
  return lib
end

Q.QuestXPReward = function(questID)
  local id = tonumber(questID)
  if not number(id) or id <= 0 or id ~= math.floor(id) then
    return nil, nil, "The quest ID is invalid."
  end
  local lib, libError = questieDB()
  if not lib then return nil, nil, libError end
  local support = type(lib.Support) == "table" and type(lib.Support.Get) == "function"
    and lib.Support.Get("QuestXP")
  local xpData = support and support.db
  if type(xpData) ~= "table" then
    return nil, nil, "QuestieDB quest XP data is unavailable."
  end
  local record = xpData[id]
  if type(record) ~= "table" then
    return nil, nil, "QuestieDB has no XP record for this quest."
  end
  local level, xp = tonumber(record[1]), tonumber(record[2])
  if not number(xp) or xp < 0 or xp ~= math.floor(xp) then
    return nil, nil, "QuestieDB XP data for this quest is invalid."
  end
  return xp, number(level) and level or nil
end

Q.QuestXPDetail = function(questID, playerLevel)
  local xp, level, reason = Q.QuestXPReward(questID)
  if xp == nil then return "Quest XP unavailable: " .. tostring(reason) end
  local projection = ToDo.QuestXPProjection
  local ports = ToDo.Ports
  if number(playerLevel) and number(level) and level > 0
    and type(projection) == "table"
    and type(projection.AdjustReward) == "function"
    and type(projection.QuestieMultiplier) == "function"
    and type(projection.FormatDetail) == "function"
    and type(ports) == "table" and type(ports.Get) == "function" then
    local game = ports.Get("wow")
    local getMaxPlayerLevel = type(game) == "table" and game.GetMaxPlayerLevel
    if type(getMaxPlayerLevel) == "function" then
      local maxOK, maxLevel = pcall(getMaxPlayerLevel)
      if maxOK and number(maxLevel) then
        local multiplier = projection.QuestieMultiplier(
          questID, xp, level, playerLevel, maxLevel)
        local reward = projection.AdjustReward(
          xp, level, playerLevel, maxLevel, multiplier)
        if number(reward) then
          return projection.FormatDetail(xp, level, playerLevel, reward, playerLevel)
        end
      end
    end
  end
  if number(level) and level > 0 then
    return string.format("QuestieDB XP reward: %d base XP at quest level %d.", xp, level)
  end
  return string.format("QuestieDB XP reward: %d base XP.", xp)
end

local npcInfo

local function objectiveTextCount(texts, names)
  local function countBefore(text, name)
    local normalizedText, normalizedName = lower(text), lower(name)
    local variants = { normalizedName }
    local finalTwo, finalOne = normalizedName:sub(-2), normalizedName:sub(-1)
    if finalTwo == "fe" then
      variants[#variants + 1] = normalizedName:sub(1, -3) .. "ves"
    elseif finalOne == "f" then
      variants[#variants + 1] = normalizedName:sub(1, -2) .. "ves"
    elseif finalOne == "y" and not normalizedName:sub(-2, -2):match("[aeiou]") then
      variants[#variants + 1] = normalizedName:sub(1, -2) .. "ies"
    elseif finalTwo == "ch" or finalTwo == "sh"
      or finalOne == "s" or finalOne == "x" or finalOne == "z" then
      variants[#variants + 1] = normalizedName .. "es"
    else
      variants[#variants + 1] = normalizedName .. "s"
    end

    local start = 1
    while true do
      local earliestPosition, earliestVariant
      for _, variant in ipairs(variants) do
        local position = normalizedText:find(variant, start, true)
        if position and (not earliestPosition or position < earliestPosition) then
          earliestPosition, earliestVariant = position, variant
        end
      end
      if not earliestPosition then break end
      local prefix = normalizedText:sub(1, earliestPosition - 1)
      local count = tonumber(prefix:match("(%d+)%s*$"))
      if count and count > 0 then return count end
      start = earliestPosition + #earliestVariant
    end
  end

  for _, name in ipairs(names) do
    if type(name) == "string" and name ~= "" then
      for _, text in ipairs(texts) do
        if type(text) == "string" then
          local count = countBefore(text, name)
          if count then return count end
        end
      end
    end
  end
end

Q.QuestMobObjectives = function(questID)
  local id = tonumber(questID)
  if not number(id) or id <= 0 or id ~= math.floor(id) then
    return nil, "The quest ID is invalid."
  end
  local lib, libError = questieDB()
  if not lib then return nil, libError end
  local quest = lib.Quest
  if type(quest) ~= "table" or type(quest.Get) ~= "function" then
    return nil, "QuestieDB quest objectives are unavailable."
  end

  local ok, raw = pcall(quest.Get, id, "objectives")
  if not ok then
    return nil, "Could not read QuestieDB quest objectives: " .. tostring(raw)
  end
  if type(raw) ~= "table" then
    return nil, "QuestieDB has no objective record for this quest."
  end

  local textOK, rawTexts = pcall(quest.Get, id, "objectivesText")
  local objectiveTexts = {}
  if textOK and type(rawTexts) == "table" then
    for _, text in pairs(rawTexts) do
      if type(text) == "string" then objectiveTexts[#objectiveTexts + 1] = text end
    end
  end
  local objectives = {}
  local function add(kind, rawIDs, rootID, itemID, text)
    local ids, seen = {}, {}
    local function addID(value)
      local npcID = tonumber(value)
      if number(npcID) and npcID > 0 and npcID == math.floor(npcID)
        and not seen[npcID] then
        seen[npcID] = true
          ids[#ids + 1] = npcID
      end
    end
    if kind ~= "item" then addID(rootID) end
    for _, value in pairs(type(rawIDs) == "table" and rawIDs or {}) do
      addID(value)
    end
    if #ids > 0 then
      local names = {}
      if kind == "item" then
          local itemDB = lib.Item
          if type(itemDB) == "table" and type(itemDB.Get) == "function" then
            local itemOK, name = pcall(itemDB.Get, tonumber(itemID), "name")
            if itemOK and type(name) == "string" then names[1] = name end
          end
      else
          for _, npcID in ipairs(ids) do
            local info = npcInfo(lib, npcID)
            if info and type(info.name) == "string" then names[#names + 1] = info.name end
          end
      end
      local texts = {}
      if type(text) == "string" then texts[#texts + 1] = text end
      for _, objectiveText in ipairs(objectiveTexts) do
          texts[#texts + 1] = objectiveText
      end
      objectives[#objectives + 1] = {
        kind = kind,
        npcIDs = ids,
        rootID = tonumber(rootID),
          count = objectiveTextCount(texts, names),
          itemID = tonumber(itemID),
      }
    end
  end

  for _, entry in pairs(type(raw[1] or raw.npcs) == "table" and (raw[1] or raw.npcs) or {}) do
    if type(entry) == "table" then
      add("monster", { entry[1] }, entry[1], nil, entry[2])
    end
  end
  for _, entry in pairs(type(raw[5] or raw.killCredits) == "table"
      and (raw[5] or raw.killCredits) or {}) do
    if type(entry) == "table" then
      add("killcredit", entry[1], entry[2], nil, entry[3])
    end
  end
  for _, entry in pairs(type(raw[3] or raw.items) == "table"
      and (raw[3] or raw.items) or {}) do
    if type(entry) == "table" then
      local itemID = tonumber(entry[1])
      local npcDrops
      if number(itemID) and type(lib.Item) == "table"
        and type(lib.Item.GetAll) == "function" then
        local itemOK, itemFields = pcall(lib.Item.GetAll, itemID, { "npcDrops" })
        if itemOK and type(itemFields) == "table" then npcDrops = itemFields[1] end
      end
      add("item", npcDrops, nil, itemID, entry[2])
    end
  end
  return objectives
end

local function decodeTable(value, label)
  if type(value) == "table" then return value end
  if type(value) ~= "string" then return nil, "QuestieDB did not provide " .. label .. " data." end
  local loader = loadstring or load
  if type(loader) ~= "function" then return nil, "This client cannot read QuestieDB " .. label .. " data." end
  local chunk, compileError = loader(value, "@QuestieDB:" .. label)
  if not chunk then return nil, tostring(compileError) end
  local ok, result = pcall(chunk)
  if not ok or type(result) ~= "table" then
    return nil, "QuestieDB " .. label .. " data could not be decoded."
  end
  return result
end

local function questieAreaMap(lib)
  if areaMapCache then return areaMapCache end
  local support = lib.Support and type(lib.Support.Get) == "function"
    and lib.Support.Get("ZoneDB")
  local private = support and support.private
  if type(private) ~= "table" then return nil, "QuestieDB zone mapping is unavailable." end
  local map, reason = decodeTable(private.areaIdToUiMapId, "AreaID-to-map")
  if not map then return nil, reason end
  local overrides = decodeTable(private.areaIdToUiMapIdOverride, "AreaID map overrides")
  if overrides then
    for area, mapID in pairs(overrides) do map[area] = mapID end
  end
  areaMapCache = map
  return map
end

npcInfo = function(lib, id)
  id = tonumber(id)
  if not number(id) then return end
  if npcCache and npcCache[id] then return npcCache[id] end
  local packed = lib.Npc.GetAll(id, NPC_FIELDS)
  if type(packed) ~= "table" then return end
  local result = {
    id = id, name = packed[1], title = packed[2],
    friendly = packed[3], flags = packed[4], spawns = packed[5],
  }
  if npcCache then npcCache[id] = result end
  return result
end

Q.MobExperienceInfo = function(npcIDs, itemID)
  local lib, reason = questieDB()
  if not lib then return nil, reason end
  if type(lib.Npc.GetAll) ~= "function" then
    return nil, "QuestieDB NPC level data is unavailable."
  end
  if type(npcIDs) ~= "table" then
    return nil, "QuestieDB mob IDs are unavailable."
  end

  itemID = tonumber(itemID)
  local getDropRate
  if itemID then
    local questie = port("questie")
    local importModule = type(questie) == "table" and questie.ImportModule
    if type(importModule) == "function" then
      local importOK, questieDBModule = pcall(importModule, questie, "QuestieDB")
      if importOK and type(questieDBModule) == "table" then
        getDropRate = questieDBModule.GetItemDroprate
      end
    end
    if type(getDropRate) ~= "function" then
      getDropRate = lib.GetItemDroprate
    end
  end

  local targets, seen = {}, {}
  local missingLevels, missingRates = 0, 0
  for _, rawID in pairs(npcIDs) do
    local id = tonumber(rawID)
    if number(id) and id > 0 and id == math.floor(id) and not seen[id] then
      seen[id] = true
      local info = npcInfo(lib, id)
      if not info then
        info = { id = id }
        npcCache[id] = info
      end
      if not info.experienceLoaded then
        local packed = lib.Npc.GetAll(id, { "minLevel", "maxLevel" })
        if type(packed) == "table" then
          info.minLevel = tonumber(packed[1])
          info.maxLevel = tonumber(packed[2])
        end
        info.experienceLoaded = true
      end
      local target = {
        npcID = id,
        minLevel = info.minLevel,
        maxLevel = info.maxLevel,
      }
      if not number(target.minLevel) or target.minLevel <= 0
        or not number(target.maxLevel) or target.maxLevel <= 0 then
        missingLevels = missingLevels + 1
      end
      if itemID then
        if type(getDropRate) == "function" then
          local dropOK, dropData = pcall(getDropRate, itemID, id)
          if dropOK and type(dropData) == "table" then
            target.dropRatePercent = tonumber(
              dropData.dropRatePercent or dropData[1])
            target.dropRateSource = dropData.source or dropData[2]
          elseif not dropOK then
            target.dropRateReason = "Questie drop-rate lookup failed."
          end
        end
        if not number(target.dropRatePercent) or target.dropRatePercent <= 0
          or target.dropRatePercent > 100 then
          missingRates = missingRates + 1
        end
      end
      targets[#targets + 1] = target
    end
  end
  if #targets == 0 then return nil, "QuestieDB has no valid mob records for this objective." end
  table.sort(targets, function(first, second)
    return first.npcID < second.npcID
  end)

  local warnings = {}
  if missingLevels > 0 then
    warnings[#warnings + 1] = string.format(
      "QuestieDB has no usable level range for %d possible mob%s.",
      missingLevels, missingLevels == 1 and "" or "s")
  end
  if itemID and missingRates > 0 then
    warnings[#warnings + 1] = string.format(
      "Questie has no usable drop rate for %d possible mob/item pair%s; XP uses only known rates.",
      missingRates, missingRates == 1 and "" or "s")
  end
  return targets, #warnings > 0 and table.concat(warnings, " ") or nil
end

local function hasFlag(value, mask)
  if not number(value) or not number(mask) or mask <= 0 then return false end
  if bit and type(bit.band) == "function" then return bit.band(value, mask) ~= 0 end
  if bit32 and type(bit32.band) == "function" then return bit32.band(value, mask) ~= 0 end
  return math.floor(value / mask) % 2 == 1
end

local function hasTrainerTitle(title)
  local text = lower(title)
  for _, marker in ipairs({ "trainer", "teacher", "instructor", "lehrer", "ausbilder", "maitre" }) do
    if text:find(marker, 1, true) then return true end
  end
  return false
end

local function playerSide(projectedState)
  local api = wow(projectedState)
  local faction = type(api.UnitFactionGroup) == "function"
    and api.UnitFactionGroup("player")
  return faction == "Alliance" and "A" or faction == "Horde" and "H" or nil
end

local function friendlyToPlayer(info, projectedState)
  local side = playerSide(projectedState)
  if not info.friendly then return false end
  if not side then return true end
  return info.friendly == "AH" or info.friendly:find(side, 1, true) ~= nil
end

local function pointKey(point)
  return string.format("%s:%.2f:%.2f", tostring(point.c), point.x, point.y)
end

local function dungeonLocations(lib, areaID, cachedDungeons)
  local dungeons = cachedDungeons
  if type(dungeons) ~= "table" then
    local support = type(lib) == "table" and type(lib.Support) == "table"
      and type(lib.Support.Get) == "function" and lib.Support.Get("ZoneDB")
    local private = type(support) == "table" and support.private
    dungeons = type(private) == "table" and private.dungeons
  end
  if type(dungeons) ~= "table" then return {} end
  local dungeon = dungeons[areaID] or dungeons[tostring(areaID)]
  if type(dungeon) == "table" then return dungeon[4] or {} end
  for _, candidate in pairs(dungeons) do
    for _, relatedAreaID in ipairs(
        type(candidate) == "table" and type(candidate[2]) == "table" and candidate[2] or {}) do
      if tonumber(relatedAreaID) == areaID then
        return type(candidate[4]) == "table" and candidate[4] or {}
      end
    end
  end
  return {}
end

local function npcPoints(lib, areaMap, info, includeHostile, projectedState,
    includeDungeonEntrances, cachedDungeons)
  if not info or (not includeHostile and not friendlyToPlayer(info, projectedState))
    or type(info.spawns) ~= "table" then return {} end
  local points, seen, usedDungeonEntrance = {}, {}, false
  for area, spawns in pairs(info.spawns) do
    local areaID = tonumber(area)
    local mapID = areaID and (areaMap[areaID] or areaMap[tostring(areaID)])
    if type(spawns) == "table" then
      for _, spawn in ipairs(spawns) do
        local x, y = type(spawn) == "table" and tonumber(spawn[1]), type(spawn) == "table" and tonumber(spawn[2])
        if includeDungeonEntrances and (x == -1 or y == -1) then
          for _, entrance in ipairs(dungeonLocations(lib, areaID, cachedDungeons)) do
            local entranceMap = type(entrance) == "table" and tonumber(entrance[1])
            local entranceX = type(entrance) == "table" and tonumber(entrance[2])
            local entranceY = type(entrance) == "table" and tonumber(entrance[3])
            if number(entranceMap) and number(entranceX) and number(entranceY) then
              local point = worldPoint(entranceMap,
                entranceX / 100, entranceY / 100, info.name)
              if point then
                point.targetName = info.name
                point.recordID = info.id
                local key = pointKey(point)
                if not seen[key] then
                  seen[key] = true
                  points[#points + 1] = point
                end
                usedDungeonEntrance = true
              end
            end
          end
        elseif number(mapID) and mapID > 0
          and number(x) and number(y) and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
          local point = worldPoint(mapID, x / 100, y / 100, info.name)
          if point then
            if type(info.name) == "string" and info.name ~= "" then
              point.targetName = info.name
            end
            local key = pointKey(point)
            if not seen[key] then seen[key] = true; points[#points + 1] = point end
          end
        end
      end
    end
  end
  return points, usedDungeonEntrance
end

local function professionDefinitions()
  if professionDefinitionsCache then return professionDefinitionsCache end
  local out = {}
  for name, info in pairs(PROFESSION_DATA) do
    local aliases = { name }
    for _, alias in ipairs(info.aliases or {}) do aliases[#aliases + 1] = alias end
    local spellName
    local spellID = info.spell
    if spellID then
      local api = wow()
      if type(api.C_Spell) == "table" and type(api.C_Spell.GetSpellName) == "function" then
        local ok, value = pcall(api.C_Spell.GetSpellName, spellID)
        if ok and type(value) == "string" then spellName = value end
      elseif type(api.GetSpellInfo) == "function" then
        local ok, value = pcall(api.GetSpellInfo, spellID)
        if ok and type(value) == "string" then spellName = value end
      end
    end
    if spellName then aliases[#aliases + 1] = spellName end
    out[#out + 1] = { key = name, info = info, aliases = aliases }
  end
  professionDefinitionsCache = out
  return professionDefinitionsCache
end

local function titleMatches(text, aliases)
  text = lower(text)
  for _, alias in ipairs(aliases or {}) do
    local candidate = lower(alias)
    if candidate ~= "" and text:find(candidate, 1, true) then return true end
  end
  return false
end

local function classMatches(title, canonical, localized)
  return titleMatches(title, { canonical, localized })
end

local function professionMatches(title, spec)
  local aliases = { spec.key, spec.state and spec.state.name }
  for _, definition in ipairs(professionDefinitions()) do
    if definition.key == spec.key then
      for _, alias in ipairs(definition.aliases) do aliases[#aliases + 1] = alias end
      break
    end
  end
  return titleMatches(title, aliases)
end

local function currentProfessionKey(name, skillLine)
  local bySkillLine = skillLine and PROFESSION_DATA
  if bySkillLine then
    for key, info in pairs(PROFESSION_DATA) do
      if info.skillLine == skillLine then return key end
    end
  end
  for _, definition in ipairs(professionDefinitions()) do
    if titleMatches(name, definition.aliases) then return definition.key end
  end
end

local function currentProfessionStates(projectedState)
  local result = {}
  local api = wow(projectedState)
  local function add(name, skill, maxSkill, skillLine)
    local key = currentProfessionKey(name, skillLine)
    if key then
      result[key] = {
        key = key, name = name or key,
        skill = number(skill) and skill or nil,
        maxSkill = number(maxSkill) and maxSkill or nil,
        skillLine = number(skillLine) and skillLine or nil,
      }
    end
  end
  if type(projectedState) == "table" then
    for key, state in pairs(projectedState.professions or {}) do
      if type(state) == "table" then
        add(state.name or state.profession or key, state.skill or state.value,
          state.maxSkill or state.maxValue, state.skillLine)
      end
    end
    for slot = 1, 2 do
      local selected = projectedState.professionSlots and projectedState.professionSlots[slot]
      if type(selected) == "table" then
        add(selected.name or selected.profession, selected.skill or selected.value,
          selected.maxSkill or selected.maxValue, selected.skillLine)
      elseif type(selected) == "string" then
        local state = projectedState.professions and projectedState.professions[selected] or {}
        add(selected, state.skill or state.value, state.maxSkill or state.maxValue,
          state.skillLine)
      end
    end
    return result
  end
  if type(api.GetProfessions) == "function" and type(api.GetProfessionInfo) == "function" then
    local indexes = { api.GetProfessions() }
    for slot = 1, 6 do
      local index = indexes[slot]
      if type(index) == "number" then
        local ok, name, _, skill, maxSkill, _, _, skillLine =
          pcall(api.GetProfessionInfo, index)
        if ok then add(name, skill, maxSkill, skillLine) end
      end
    end
  end
  if type(api.GetNumSkillLines) == "function" and type(api.GetSkillLineInfo) == "function" then
    local count = api.GetNumSkillLines()
    if number(count) then
      for index = 1, count do
        local ok, name, isHeader, _, skill, _, _, maxSkill =
          pcall(api.GetSkillLineInfo, index)
        if ok and isHeader ~= true then add(name, skill, maxSkill) end
      end
    end
  end
  return result
end

local function selectedProfessions(db, states, projectedState)
  local api = wow(projectedState)
  local selected, byKey = {}, {}
  local function add(key, skillEnabled, recipesEnabled)
    if type(key) ~= "string" or not skillEnabled and not recipesEnabled then return end
    local spec = byKey[key]
    if not spec then
      local state = states[key] or { key = key, name = key, skill = 0, maxSkill = 0 }
      local kinds = PROFESSION_TASK_KINDS[key]
        or { skill = "professionSkill", recipe = "professionRecipe" }
      spec = {
        key = key, state = state, definition = PROFESSION_DATA[key],
        skillKind = kinds.skill, recipeKind = kinds.recipe,
        skillEnabled = false, recipesEnabled = false,
      }
      byKey[key] = spec
      selected[#selected + 1] = spec
    end
    spec.skillEnabled = spec.skillEnabled or skillEnabled == true
    spec.recipesEnabled = spec.recipesEnabled or recipesEnabled == true
  end

  for _, key in ipairs(SHARED_PROFESSION_ORDER) do
    local sources = SHARED_PROFESSION_SOURCES[key]
    add(key, db.taskFilters[sources.skill], db.taskFilters[sources.recipes])
  end

  local indexes = type(api.GetProfessions) == "function" and { api.GetProfessions() } or {}
  for slot = 1, 2 do
    local skillEnabled = db.taskFilters["profession" .. slot .. "Skill"] == true
    local recipesEnabled = db.taskFilters["profession" .. slot .. "Recipes"] == true
    local index = indexes[slot]
    if (skillEnabled or recipesEnabled) and type(index) == "number"
      and type(api.GetProfessionInfo) == "function" then
      local ok, name, _, skill, maxSkill, _, _, skillLine =
        pcall(api.GetProfessionInfo, index)
      if ok then
        local key = currentProfessionKey(name, skillLine)
        if key then
          states[key] = { key = key, name = name or key, skill = skill, maxSkill = maxSkill }
          add(key, skillEnabled, recipesEnabled)
        end
      end
    end
  end
  return selected
end

local function professionSkillTargetStops(selected, playerLevel, includeFuture)
  local stops = {}
  for _, spec in ipairs(selected) do
    if spec.skillEnabled then
      local skillID = tonumber(spec.state.skillLine
        or spec.definition and spec.definition.skillLine)
      local currentSkill = tonumber(spec.state.skill) or 0
      local profession = spec.state.name or spec.key
      if skillID then
        for _, tier in ipairs(PROFESSION_CAPS) do
          if tier.cap > currentSkill
            and (includeFuture or not number(playerLevel) or playerLevel >= tier.level) then
            local pointsNeeded = tier.cap - currentSkill
            stops[#stops + 1] = {
              kind = "skillTarget",
              sourceKind = spec.skillKind,
              routeKey = "skill-target:" .. tostring(skillID) .. ":" .. tostring(tier.cap),
              questTitle = "Get " .. profession .. " to " .. tostring(tier.cap),
              objectiveText = string.format("Raise skill from %d to %d",
                currentSkill, tier.cap),
              details = {
                string.format("%d skill points at 2 minutes per point.",
                  pointsNeeded),
                "No travel location; this task can be completed anywhere.",
              },
              noLocation = true,
              skillID = skillID,
              profession = profession,
              professionSkillLine = skillID,
              skillTarget = tier.cap,
              requiredPlayerLevel = tier.level,
              skillSecondsPerPoint = SKILL_SECONDS_PER_POINT,
              estimatedTaskSeconds = pointsNeeded * SKILL_SECONDS_PER_POINT,
            }
          end
        end
      end
    end
  end
  return stops
end

local function recipeLearned(spellID, projectedState)
  if not number(spellID) then return false end
  local api = wow(projectedState)
  if type(api.IsPlayerSpell) == "function" then
    local ok, learned = pcall(api.IsPlayerSpell, spellID)
    if ok and learned then return true end
  end
  if type(api.IsSpellKnown) == "function" then
    local ok, learned = pcall(api.IsSpellKnown, spellID)
    if ok and learned then return true end
  end
  local trade = api.C_TradeSkillUI
  if type(trade) == "table" and type(trade.GetRecipeInfo) == "function" then
    local ok, info = pcall(trade.GetRecipeInfo, spellID)
    if ok and type(info) == "table" and info.learned == true then return true end
  end
  return false
end

local function loadRecipeItems(lib, progress)
  if recipeItemCache then return recipeItemCache, nil, recipeItemsBySubclassCache end
  local ids = lib.Item.GetAllIds()
  if type(ids) ~= "table" then return nil, "QuestieDB could not enumerate recipe items." end
  local rows, rowsBySubclass = {}, {}
  for index, id in ipairs(ids) do
    local item = lib.Item.GetAll(id, ITEM_FIELDS)
    if type(item) == "table" and item[2] == 9 and number(item[3])
      and type(item[5]) == "table" and #item[5] > 0 then
      local row = {
        id = id, name = item[1], recipeClass = item[2], subClass = item[3],
        teachesSpell = item[4], vendors = item[5], requiredLevel = item[6], order = index,
      }
      rows[#rows + 1] = row
      rowsBySubclass[row.subClass] = rowsBySubclass[row.subClass] or {}
      rowsBySubclass[row.subClass][#rowsBySubclass[row.subClass] + 1] = row
    end
    if progress and index % 500 == 0 then
      progress(string.format("Searching QuestieDB recipe items (%d/%d)...", index, #ids))
    end
  end
  recipeItemCache = rows
  recipeItemsBySubclassCache = rowsBySubclass
  return rows, nil, rowsBySubclass
end

local function professionTierForItem(itemName, spec)
  if type(itemName) ~= "string" or not professionMatches(itemName, spec) then return nil end
  for _, tier in ipairs(PROFESSION_CAPS) do
    if titleMatches(itemName, tier.trainerAliases or { tier.title }) then return tier end
  end
end

local function professionTrainerMatches(npc, spec)
  local text = table.concat({ npc.name or "", npc.title or "" }, " ")
  local lib = port("questieDB")
  local mask = type(lib) == "table" and lib.Enum and lib.Enum.npcFlags
    and lib.Enum.npcFlags.TRAINER or 16
  return professionMatches(text, spec)
    and (hasFlag(npc.flags, mask) or hasTrainerTitle(npc.title) or hasTrainerTitle(npc.name))
end

local function trainerMatchesTier(npc, spec, tier)
  if not professionTrainerMatches(npc, spec) then return false end
  if tier.cap == PROFESSION_CAPS[1].cap then
    return true
  end
  local text = table.concat({ npc.name or "", npc.title or "" }, " ")
  return titleMatches(text, tier.trainerAliases or { tier.title })
end

local function loadSkillUnlockQuests(lib, progress)
  if skillUnlockQuestCache then return skillUnlockQuestCache end
  local questDB = lib.Quest
  if type(questDB) ~= "table" or type(questDB.GetAllIds) ~= "function"
    or type(questDB.GetAll) ~= "function" then
    return nil, "QuestieDB quest skill requirements are unavailable."
  end
  local ids = questDB.GetAllIds()
  if type(ids) ~= "table" then return nil, "QuestieDB could not enumerate skill-unlock quests." end
  local rows = {}
  for index, id in ipairs(ids) do
    local required = questDB.GetAll(id, QUEST_SKILL_FIELDS)
    local pair = type(required) == "table" and required[1]
    if type(pair) == "table" and number(pair[1]) and number(pair[2]) and pair[2] >= 225 then
      local details = questDB.GetAll(id, QUEST_START_FIELDS)
      local startedBy = type(details) == "table" and details[2]
      if type(startedBy) == "table" then
        rows[#rows + 1] = {
          id = id, name = details[1], skillLine = pair[1], skill = pair[2],
          npcIDs = startedBy[1],
        }
      end
    end
    if progress and index % 500 == 0 then
      progress(string.format("Searching QuestieDB skill-unlock quests (%d/%d)...", index, #ids))
    end
  end
  skillUnlockQuestCache = rows
  return rows
end

local function professionSourceStops(api, lib, areaMap, selected, trainers, checks, progress,
    projectedState)
  if #selected == 0 then return {}, 0, nil, {} end
  local stops, missing, warnings, unmapped = {}, 0, {}, {}
  local game = wow(projectedState)
  local level = type(game.UnitLevel) == "function" and game.UnitLevel("player") or nil
  local specsBySubclass, selectedSubclasses = {}, {}
  local seenSubclasses = {}

  for _, spec in ipairs(selected) do
    spec.nextTier = spec.skillEnabled and nextProfessionTier(spec.state, level) or nil
    spec.skillTaskFound = false
    local definition = spec.definition
    local subclass = definition and definition.recipeSubClass
    if number(subclass) then
      if not specsBySubclass[subclass] then specsBySubclass[subclass] = {} end
      specsBySubclass[subclass][#specsBySubclass[subclass] + 1] = spec
      if not seenSubclasses[subclass] then
        seenSubclasses[subclass] = true
        selectedSubclasses[#selectedSubclasses + 1] = subclass
      end
    end
  end

  local matchingRows = {}
  if #selectedSubclasses > 0 then
    local rows, errorMessage, rowsBySubclass = loadRecipeItems(lib, progress)
    if not rows then
      return {}, 0, errorMessage, {
        { source = "Skill tasks", title = "Profession items", reason = errorMessage },
      }
    end
    for _, subclass in ipairs(selectedSubclasses) do
      for _, item in ipairs(rowsBySubclass[subclass] or {}) do
        matchingRows[#matchingRows + 1] = item
      end
    end
    table.sort(matchingRows, function(first, second) return first.order < second.order end)
  end

  for index, item in ipairs(matchingRows) do
    local owned = type(game.GetItemCount) == "function" and game.GetItemCount(item.id) or 0
    local levelOK = not number(item.requiredLevel) or not number(level) or level >= item.requiredLevel
    for _, spec in ipairs(specsBySubclass[item.subClass] or {}) do
        local manualTier = (not number(item.teachesSpell) or item.teachesSpell <= 0)
          and professionTierForItem(item.name, spec)
        if manualTier then
          if spec.skillEnabled and spec.nextTier and manualTier.cap == spec.nextTier.cap and levelOK then
            local points, seen = {}, {}
            if number(owned) and owned > 0 then
              local player = playerWorldPoint(projectedState)
              if player then points[1] = player end
            else
              for _, vendorID in ipairs(item.vendors) do
                local npc = npcInfo(lib, vendorID)
                for _, point in ipairs(npc and npcPoints(
                    lib, areaMap, npc, false, projectedState) or {}) do
                  local key = pointKey(point)
                  if not seen[key] then seen[key] = true; points[#points + 1] = point end
                end
              end
            end
            if #points > 0 then
              local useItem = number(owned) and owned > 0
              stops[#stops + 1] = {
                kind = spec.skillKind, sourceKind = spec.skillKind,
                questTitle = spec.state.name .. " skill cap",
                objectiveText = useItem and "Use the skill manual from your inventory"
                  or "Unlock the " .. manualTier.cap .. " skill cap",
                skillID = tonumber(spec.state.skillLine
                  or spec.definition and spec.definition.skillLine),
                profession = spec.state.name or spec.key,
                professionSkillLine = tonumber(spec.state.skillLine
                  or spec.definition and spec.definition.skillLine),
                skillCapTarget = manualTier.cap,
                details = {
                  tostring(item.name or "Skill manual"),
                  string.format("Current skill: %d/%d; next cap: %d",
                    spec.state.skill or 0, spec.state.maxSkill or 0, manualTier.cap),
                },
                points = points,
              }
              spec.skillTaskFound = true
            else
              missing = missing + 1
              addUnmapped(unmapped, "Skill tasks", item.name or (spec.state.name .. " skill manual"),
                number(owned) and owned > 0 and "Your manual is in inventory, but ToDo Tracker could not resolve your current position."
                  or "QuestieDB did not provide a friendly vendor location for this skill manual.",
                spec.skillKind)
            end
          end
        elseif spec.recipesEnabled and number(item.teachesSpell) and item.teachesSpell > 0
          and not recipeLearned(item.teachesSpell) and not (number(owned) and owned > 0) and levelOK then
          local points, seen = {}, {}
          for _, vendorID in ipairs(item.vendors) do
            local npc = npcInfo(lib, vendorID)
            for _, point in ipairs(npc and npcPoints(
                lib, areaMap, npc, false, projectedState) or {}) do
              local key = pointKey(point)
              if not seen[key] then seen[key] = true; points[#points + 1] = point end
            end
          end
          if #points > 0 then
            local spellName
            if type(game.C_Spell) == "table"
              and type(game.C_Spell.GetSpellName) == "function" then
              local ok, value = pcall(game.C_Spell.GetSpellName, item.teachesSpell)
              if ok then spellName = value end
            elseif type(game.GetSpellInfo) == "function" then
              local ok, value = pcall(game.GetSpellInfo, item.teachesSpell)
              if ok then spellName = value end
            end
            stops[#stops + 1] = {
              kind = spec.recipeKind, sourceKind = spec.recipeKind,
              teachesSpell = item.teachesSpell,
              questTitle = spec.state.name .. " recipe",
              objectiveText = "Get recipe item",
              details = { tostring(item.name or "Recipe"), spellName and ("Teaches " .. spellName) or nil },
              points = points,
            }
          else
            missing = missing + 1
            addUnmapped(unmapped, "Recipes", item.name or (spec.state.name .. " recipe"),
              "QuestieDB did not provide a friendly vendor location with usable map coordinates.",
              spec.recipeKind)
          end
        end
    end
    if progress and index % 50 == 0 then
      progress(string.format("Matching QuestieDB profession items (%d/%d)...", index, #matchingRows))
    end
  end

  local questRows
  local needsSkillUnlockQuests = false
  for _, spec in ipairs(selected) do
    if SHARED_PROFESSION_SOURCES[spec.key] and spec.skillEnabled
      and spec.nextTier and spec.nextTier.questSkillRequirement
      and not spec.skillTaskFound then
      needsSkillUnlockQuests = true
      break
    end
  end
  if needsSkillUnlockQuests then
    local questError
    questRows, questError = loadSkillUnlockQuests(lib, progress)
    if not questRows then warnings[#warnings + 1] = questError end
  end

  if questRows then
    for _, spec in ipairs(selected) do
      if SHARED_PROFESSION_SOURCES[spec.key] and spec.skillEnabled
        and spec.nextTier and spec.nextTier.questSkillRequirement then
        local points, seenPoints, seenQuests, questNames = {}, {}, {}, {}
        for _, quest in ipairs(questRows) do
          if quest.skillLine == spec.definition.skillLine
            and quest.skill == spec.nextTier.questSkillRequirement then
            local hasFriendlyStarter, hasMappedStarter = false, false
            for _, npcID in ipairs(quest.npcIDs or {}) do
              local npc = npcInfo(lib, npcID)
              if npc and professionTrainerMatches(npc, spec)
                and friendlyToPlayer(npc, projectedState) then
                hasFriendlyStarter = true
                local npcLocations = npcPoints(lib, areaMap, npc, false, projectedState)
                if #npcLocations > 0 then hasMappedStarter = true end
                for _, point in ipairs(npcLocations) do
                  local key = pointKey(point)
                  if not seenPoints[key] then
                    seenPoints[key] = true
                    local questPoint = {}
                    for field, value in pairs(point) do questPoint[field] = value end
                    questPoint.questID = quest.id
                    questPoint.questTitle = quest.name
                    points[#points + 1] = questPoint
                  end
                end
              end
            end
            if hasFriendlyStarter and not seenQuests[quest.id] and quest.name then
              seenQuests[quest.id] = true
              questNames[#questNames + 1] = quest.name
            end
            if hasFriendlyStarter and not hasMappedStarter then
              missing = missing + 1
              addUnmapped(unmapped, "Skill tasks", quest.name or (spec.state.name .. " skill quest"),
                "The quest starter is friendly, but QuestieDB has no usable map coordinates.",
                spec.skillKind)
            end
          end
        end
        if #points > 0 then
          stops[#stops + 1] = {
            kind = spec.skillKind, sourceKind = spec.skillKind,
            questStart = true,
            questTitle = spec.state.name .. " skill cap",
            objectiveText = "Start a quest to unlock the " .. spec.nextTier.cap .. " skill cap",
            skillID = tonumber(spec.state.skillLine
              or spec.definition and spec.definition.skillLine),
            profession = spec.state.name or spec.key,
            professionSkillLine = tonumber(spec.state.skillLine
              or spec.definition and spec.definition.skillLine),
            skillCapTarget = spec.nextTier.cap,
            details = {
              string.format("Requires %d %s skill", spec.nextTier.questSkillRequirement, spec.state.name),
              #questNames > 0 and ("Available quests: " .. table.concat(questNames, ", ")) or nil,
            },
            points = points,
          }
          spec.skillTaskFound = true
        end
      end
    end
  end

  for _, spec in ipairs(selected) do
    if spec.skillEnabled and spec.nextTier and not spec.skillTaskFound then
      local skill = spec.state.skill or 0
      local maxSkill = spec.state.maxSkill or 0
      local game = wow(projectedState)
      local level = type(game.UnitLevel) == "function" and game.UnitLevel("player") or 0
      local signature = table.concat({
        tostring(skill), tostring(maxSkill), tostring(level), tostring(spec.nextTier.cap),
      }, ":")
      local checkKey = "professionBarrier:" .. spec.key
      if checks[checkKey] ~= signature then
        local points = {}
        for _, npc in ipairs(trainers) do
          if trainerMatchesTier(npc, spec, spec.nextTier)
            and friendlyToPlayer(npc, projectedState) then
            for _, point in ipairs(npcPoints(
                lib, areaMap, npc, false, projectedState)) do
              points[#points + 1] = point
            end
          end
        end
        if #points > 0 then
          stops[#stops + 1] = {
            kind = spec.skillKind, sourceKind = spec.skillKind,
            questTitle = spec.state.name .. " skill trainer",
            objectiveText = "Unlock the " .. spec.nextTier.cap .. " skill cap",
            skillID = tonumber(spec.state.skillLine
              or spec.definition and spec.definition.skillLine),
            profession = spec.state.name or spec.key,
            professionSkillLine = tonumber(spec.state.skillLine
              or spec.definition and spec.definition.skillLine),
            skillCapTarget = spec.nextTier.cap,
            details = {
              string.format("Current skill: %d/%d; next cap: %d",
                skill, maxSkill, spec.nextTier.cap),
              "QuestieDB matched a trainer explicitly labeled for the next rank.",
            },
            points = points,
          }
        else
          missing = missing + 1
          local warning = string.format(
            "QuestieDB has no rank-specific source for the next %s skill cap.", spec.state.name)
          warnings[#warnings + 1] = warning
          addUnmapped(unmapped, "Skill tasks",
            spec.state.name .. " skill cap " .. tostring(spec.nextTier.cap), warning, spec.skillKind)
        end
      end
    end
  end
  return stops, missing, #warnings > 0 and table.concat(warnings, " ") or nil, unmapped
end

local function collectTrainerNPCs(lib, progress)
  if trainerCache then return trainerCache end
  local ids = lib.Npc.GetAllIds()
  if type(ids) ~= "table" then return nil, "QuestieDB could not enumerate NPCs." end
  local npcFlags = lib.Enum and lib.Enum.npcFlags
  local trainerMask = npcFlags and npcFlags.TRAINER or 16
  local rows, byName = {}, {}
  for index, id in ipairs(ids) do
    local npc = npcInfo(lib, id)
    if npc and (hasFlag(npc.flags, trainerMask) or hasTrainerTitle(npc.title)) then
      rows[#rows + 1] = npc
      local key = lower(npc.name)
      if key ~= "" then
        byName[key] = byName[key] or {}
        byName[key][#byName[key] + 1] = npc
      end
    end
    if progress and index % 500 == 0 then
      progress(string.format("Searching QuestieDB trainer NPCs (%d/%d)...", index, #ids))
    end
  end
  trainerCache, trainerByName = rows, byName
  return rows
end

local function addUniquePoint(points, seen, point)
  if type(point) ~= "table" or not number(point.x) or not number(point.y) then return end
  local key = pointKey(point)
  if seen[key] then return end
  seen[key] = true
  points[#points + 1] = point
end

local function questExtraObjectivePoints(questID, objectiveText)
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) ~= "table"
    or type(catalog.GetQuestExtraObjectiveData) ~= "function" then
    return {}, "Questie extra-objective catalog is unavailable."
  end
  local data, reason = catalog.GetQuestExtraObjectiveData(questID)
  if type(data) ~= "table" then return {}, reason end

  local points, seen, names, nameSeen = {}, {}, {}, {}
  for _, npc in ipairs(data.npcs or {}) do
    local npcID = npc.id
    local name = npc and type(npc.name) == "string" and npc.name or nil
    if name and not nameSeen[name] then
      names[#names + 1] = name
      nameSeen[name] = true
    end
    for _, point in ipairs(npcPoints(
        nil, data.areaMap, npc, true, nil, true, data.dungeons)) do
      point.recordID = npcID
      if name then
        point.targetName = name
      elseif type(objectiveText) == "string" and objectiveText ~= "" then
        point.name = objectiveText
      end
      addUniquePoint(points, seen, point)
    end
  end

  if #points == 0 then
    return {}, "QuestieDB extra-objective mob references have no routeable Questie spawn points."
  end
  return points, nil, names
end

local function questFinisherPoints(_, questID)
  local lib, reason = questieDB()
  if not lib then return {}, reason end
  if type(lib.Quest) ~= "table" or type(lib.Quest.Get) ~= "function" then
    return {}, "QuestieDB quest data is unavailable."
  end
  local finishers = lib.Quest.Get(tonumber(questID), "finishedBy")
  local npcIDs = type(finishers) == "table" and finishers[1]
  if type(npcIDs) ~= "table" or #npcIDs == 0 then
    return {}, "QuestieDB has no NPC finisher records."
  end

  local areaMap, areaMapReason = questieAreaMap(lib)
  if type(areaMap) ~= "table" then
    return {}, areaMapReason or "QuestieDB area-to-map conversion is unavailable."
  end
  local support = type(lib.Support) == "table" and type(lib.Support.Get) == "function"
    and lib.Support.Get("ZoneDB")
  local zoneData = type(support) == "table" and support.private
  local dungeons = type(zoneData) == "table" and zoneData.dungeons
  if type(dungeons) ~= "table" then
    return {}, "QuestieDB dungeon entrance data is unavailable."
  end

  local points, seen, names, nameSeen = {}, {}, {}, {}
  local usedDungeonEntrance = false
  local function addPoint(areaID, x, y, npcID, name)
    areaID, x, y = tonumber(areaID), tonumber(x), tonumber(y)
    local mapID = areaID and tonumber(areaMap[areaID] or areaMap[tostring(areaID)])
    if not number(mapID) or not number(x) or not number(y)
      or x < 0 or x > 100 or y < 0 or y > 100 then
      return false
    end
    local point = worldPoint(mapID, x / 100, y / 100, name or "Quest finisher")
    if not point then return false end
    point.recordID = npcID
    point.targetName = name
    addUniquePoint(points, seen, point)
    return true
  end
  for _, npcID in ipairs(npcIDs) do
    npcID = tonumber(npcID)
    local npc = npcInfo(lib, npcID)
    local name = npc and type(npc.name) == "string" and npc.name or nil
    if name and not nameSeen[name] then
      names[#names + 1] = name
      nameSeen[name] = true
    end
    for rawAreaID, spawns in pairs(type(npc) == "table" and npc.spawns or {}) do
      local areaID = tonumber(rawAreaID)
      for _, spawn in ipairs(type(spawns) == "table" and spawns or {}) do
        local x, y = type(spawn) == "table" and tonumber(spawn[1]),
          type(spawn) == "table" and tonumber(spawn[2])
        if number(x) and number(y) then
          if x == -1 or y == -1 then
            for _, entrance in ipairs(dungeonLocations(lib, areaID)) do
              local before = #points
              if type(entrance) == "table"
                and addPoint(entrance[1], entrance[2], entrance[3], npcID, name) then
                usedDungeonEntrance = true
                if #points > before then
                  points[#points].questieDungeonEntrance = true
                end
              end
            end
          else
            addPoint(areaID, x, y, npcID, name)
          end
        end
      end
    end
  end

  if #points == 0 then
    return {}, "QuestieDB finisher NPCs have no routeable coordinates or known dungeon entrances."
  end
  return points, nil, names, usedDungeonEntrance
end

local function questDungeonEntrancePoints(_, questID)
  local oneForAll = port("oneForAll")
  local dungeons = type(oneForAll) == "table" and oneForAll.DUNGEONS
  if type(dungeons) ~= "table" then
    return {}, "OneForAll dungeon quest data is unavailable."
  end
  if type(ToDo.RouteGeometry) ~= "table"
    or type(ToDo.RouteGeometry.World) ~= "function" then
    return {}, "ToDo Tracker cannot convert OneForAll dungeon entrances."
  end

  local points, seen, details, matchedQuest = {}, {}, {}, false
  for _, dungeon in ipairs(dungeons) do
    local containsQuest = false
    for _, quest in ipairs(type(dungeon) == "table" and dungeon.quests or {}) do
      if tonumber(quest.id) == tonumber(questID) then
        containsQuest = true
        break
      end
    end
    if containsQuest then
      matchedQuest = true
      local zone = dungeon.mapZone
      local mapIDs = oneForAll.MAP_IDS
      local mapID = type(mapIDs) == "table" and tonumber(mapIDs[zone])
      if (not number(mapID) or mapID <= 0)
        and type(oneForAll.FindMapID) == "function" then
        local mapOK, found = pcall(oneForAll.FindMapID, oneForAll, zone)
        mapID = mapOK and tonumber(found)
      end
      local x, y = tonumber(dungeon.mapX), tonumber(dungeon.mapY)
      if number(mapID) and mapID > 0
        and number(x) and x >= 0 and x <= 100
        and number(y) and y >= 0 and y <= 100 then
        local point = ToDo.RouteGeometry.World(mapID, x / 100, y / 100, dungeon.name)
        if point then
          point.dungeonName = dungeon.name
          point.dungeonKey = tostring(dungeon.key or dungeon.name)
          point.dungeonCoordsUnverified = dungeon.coordsUnverified == true
          addUniquePoint(points, seen, point)
          details[#details + 1] = "OneForAll lists this quest in " .. tostring(dungeon.name)
            .. "; the entrance coordinates are "
            .. (dungeon.coordsUnverified == true and "unverified." or "recorded.")
          break
        end
      end
    end
  end

  if #points == 0 then
    return {}, matchedQuest
      and "OneForAll lists this quest in a dungeon but has no usable entrance coordinates."
      or "OneForAll has no dungeon mapping for this quest."
  end
  return points, nil, table.concat(details, " ")
end

local function trackerObjectivePoints(api, questID, objectiveIndex, label)
  if type(ToDo.RouteGeometry) ~= "table"
    or type(ToDo.RouteGeometry.World) ~= "function" then
    return {}, "ToDo Tracker cannot convert Questie tracker locations."
  end
  local loader = port("questie")
  if type(loader) ~= "table" or type(loader.ImportModule) ~= "function" then
    return {}, "Questie's tracker data is unavailable."
  end
  local trackerData = loader:ImportModule("TrackerData")
  if type(trackerData) ~= "table" then return {}, "Questie's tracker data is unavailable." end
  local quest = type(trackerData.GetQuest) == "function" and trackerData.GetQuest(questID)
  if type(quest) ~= "table" and type(trackerData.RefreshQuest) == "function" then
    quest = trackerData.RefreshQuest(questID)
  end
  if type(quest) ~= "table" or type(quest.Objectives) ~= "table" then
    return {}, "Questie's tracker has no current objective data for this quest."
  end

  local nativeIndex = tonumber(objectiveIndex)
  local objective
  if nativeIndex then
    for _, candidate in pairs(quest.Objectives) do
      if type(candidate) == "table" and tonumber(candidate.NativeIndex) == nativeIndex then
        objective = candidate
        break
      end
    end
    objective = objective or quest.Objectives[nativeIndex]
  end
  if type(objective) ~= "table" then
    return {}, "Questie's tracker has no objective at the matching quest-log index."
  end
  if objective.Completed == true then
    return {}, "Questie's tracker reports this objective as complete."
  end

  local enrichment = type(objective.enrichment) == "table" and objective.enrichment or objective
  local spawnList = enrichment.spawnList or objective.spawnList
  if type(spawnList) ~= "table" then spawnList = {} end
  local zoneDB = loader:ImportModule("ZoneDB")
  if type(zoneDB) ~= "table" or type(zoneDB.GetUiMapIdByAreaId) ~= "function" then
    return {}, "Questie's area-to-map conversion is unavailable."
  end
  local game = wow()
  local phasing = loader:ImportModule("Phasing")
  local points, seen, unmappableAreas = {}, {}, {}
  local mapIDCache, usedDungeonEntrance = {}, false
  local function mapIDFor(areaID)
    if mapIDCache[areaID] == nil then
      local mapOK, mapID = pcall(zoneDB.GetUiMapIdByAreaId, zoneDB, areaID)
      mapID = mapOK and tonumber(mapID)
      if not number(mapID) or mapID <= 0 then
        local parentAreaID
        local mapAPI = type(game) == "table" and game.C_Map
        if type(mapAPI) == "table" and type(mapAPI.GetMapInfo) == "function" then
          local infoOK, info = pcall(mapAPI.GetMapInfo, areaID)
          if infoOK and type(info) == "table" then
            parentAreaID = tonumber(info.parentMapID)
          end
        end
        if (not number(parentAreaID) or parentAreaID <= 0)
          and type(zoneDB.GetParentZoneId) == "function" then
          local parentOK, parent = pcall(zoneDB.GetParentZoneId, zoneDB, areaID)
          if parentOK then parentAreaID = tonumber(parent) end
        end
        if number(parentAreaID) and parentAreaID > 0 then
          local parentMapOK, parentMapID =
            pcall(zoneDB.GetUiMapIdByAreaId, zoneDB, parentAreaID)
          mapID = parentMapOK and tonumber(parentMapID)
        end
      end
      mapIDCache[areaID] = number(mapID) and mapID > 0 and mapID or false
    end
    local mapID = mapIDCache[areaID]
    return mapID ~= false and mapID or nil
  end
  local function addSpawn(areaID, spawn, name)
    if not number(areaID) or type(spawn) ~= "table" then return false end
    local x, y = tonumber(spawn[1]), tonumber(spawn[2])
    if not number(x) or not number(y) then return false end
    if type(phasing) == "table" and type(phasing.IsSpawnVisible) == "function"
      and not phasing.IsSpawnVisible(spawn[3]) then
      return false
    end
    local mapID = mapIDFor(areaID)
    if number(mapID) and mapID > 0 and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
      local point = worldPoint(mapID, x / 100, y / 100, name or label)
      if point then
        addUniquePoint(points, seen, point)
        return true
      end
    end
    return false
  end
  local function addDungeonEntrances(areaID)
    if not number(areaID) or type(zoneDB.GetDungeonLocation) ~= "function" then return end
    for _, location in ipairs(zoneDB:GetDungeonLocation(areaID) or {}) do
      if type(location) == "table"
        and addSpawn(tonumber(location[1]), { location[2], location[3] }, label) then
        usedDungeonEntrance = true
      end
    end
  end

  for _, spawnData in pairs(spawnList) do
    local spawns = type(spawnData) == "table" and spawnData.Spawns
    if type(spawns) == "table" then
      for rawAreaID, areaSpawns in pairs(spawns) do
        local areaID = tonumber(rawAreaID)
        if areaID and type(areaSpawns) == "table" then
          for _, spawn in pairs(areaSpawns) do
            if type(spawn) == "table" then
              if tonumber(spawn[1]) == -1 or tonumber(spawn[2]) == -1
                or not addSpawn(areaID, spawn, spawnData.Name) then
                unmappableAreas[areaID] = true
              end
            end
          end
        end
      end
    end
  end
  if #points == 0 then
    local questArea = tonumber(quest.zoneOrSort)
    if (not number(questArea) or questArea <= 0) and type(quest.enrichment) == "table" then
      questArea = tonumber(quest.enrichment.zoneOrSort)
    end
    if number(questArea) and questArea > 0 then unmappableAreas[questArea] = true end
    local areas = {}
    for areaID in pairs(unmappableAreas) do areas[#areas + 1] = areaID end
    table.sort(areas)
    for _, areaID in ipairs(areas) do addDungeonEntrances(areaID) end
  end
  if #points == 0 then return points, "Questie's tracker markers have no usable map coordinates." end
  if usedDungeonEntrance then
    return points, "Questie has no usable objective coordinates; routed to the known dungeon entrance."
  end
  return points
end

local function collectAuctioneerPoints(api, lib, areaMap, progress)
  if auctioneerPointCacheBuilt then return auctioneerPointCache or {} end
  if type(ToDo.RouteGeometry) ~= "table"
    or type(ToDo.RouteGeometry.World) ~= "function" then
    return {}, "ToDo Tracker cannot convert auction-house locations."
  end
  local ids = type(lib.Npc.GetAllIds) == "function" and lib.Npc.GetAllIds()
  if type(ids) ~= "table" then return {}, "QuestieDB could not enumerate auctioneer NPCs." end
  local flags = lib.Enum and lib.Enum.npcFlags
  local auctioneerMask = flags and flags.AUCTIONEER or 4096
  local points, seen = {}, {}
  for index, id in ipairs(ids) do
    local npc = npcInfo(lib, id)
    if npc and hasFlag(npc.flags, auctioneerMask) then
      for _, point in ipairs(npcPoints(lib, areaMap, npc)) do
        addUniquePoint(points, seen, point)
      end
    end
    if progress and index % 500 == 0 then
      progress(string.format("Searching QuestieDB auctioneers (%d/%d)...", index, #ids))
    end
  end
  auctioneerPointCache, auctioneerPointCacheBuilt = points, true
  return points
end

local function itemName(lib, itemID)
  if lib and lib.Item and type(lib.Item.GetAll) == "function" then
    local packed = lib.Item.GetAll(itemID, { "name" })
    if type(packed) == "table" and type(packed[1]) == "string" then return packed[1] end
  end
  local api = wow()
  if type(api.GetItemInfo) == "function" then
    local ok, name = pcall(api.GetItemInfo, itemID)
    if ok and type(name) == "string" then return name end
  end
  return "Item #" .. tostring(itemID)
end

local function itemCanBePrecollected(lib, itemID)
  local itemClass, flags
  if lib and lib.Item and type(lib.Item.GetAll) == "function" then
    local packed = lib.Item.GetAll(itemID, { "class", "flags" })
    if type(packed) == "table" then itemClass, flags = packed[1], packed[2] end
  end
  local api = wow()
  local enum = lib and lib.Enum
  local questClass = enum and enum.itemClasses and enum.itemClasses.QUEST or 12
  local itemFlags = (enum and enum.itemFlags) or (api.Enum and api.Enum.ItemFlags)
  local questFlag = type(itemFlags) == "table"
    and (itemFlags.QUEST_ITEM or itemFlags.QuestItem)
  if hasFlag(flags, questFlag) then return false end
  if number(tonumber(itemClass)) then
    return tonumber(itemClass) ~= tonumber(questClass)
  end
  if number(flags) and number(questFlag) then return true end

  if type(api.GetItemInfo) == "function" then
    local info = { pcall(api.GetItemInfo, itemID) }
    local clientClass = info[1] and tonumber(info[13])
    if number(clientClass) then return clientClass ~= tonumber(questClass) end
  end
  return false
end

local function itemAuctionable(lib, itemID)
  local api = wow()
  local itemClass, flags
  if lib and lib.Item and type(lib.Item.GetAll) == "function" then
    local packed = lib.Item.GetAll(itemID, { "class", "flags" })
    if type(packed) == "table" then itemClass, flags = packed[1], packed[2] end
  end
  local enum = lib and lib.Enum
  local questClass = enum and enum.itemClasses and enum.itemClasses.QUEST or 12
  if tonumber(itemClass) == tonumber(questClass) then return false end
  local itemFlags = (enum and enum.itemFlags) or (api.Enum and api.Enum.ItemFlags)
  local questFlag = type(itemFlags) == "table"
    and (itemFlags.QUEST_ITEM or itemFlags.QuestItem)
  local noAuctionFlag = type(itemFlags) == "table"
    and (itemFlags.NO_AUCTION or itemFlags.NoAuction)
  if hasFlag(flags, questFlag) or hasFlag(flags, noAuctionFlag) then return false end

  if type(api.GetItemInfo) == "function" then
    local info = { pcall(api.GetItemInfo, itemID) }
    if info[1] and info[2] then
      local clientClass = tonumber(info[13])
      local bindType = tonumber(info[15])
      if clientClass == tonumber(questClass) or bindType == 1 or bindType == 4 then return false end
      if bindType ~= nil then return true, true end
    end
  end
  if type(api.C_Item) == "table" and type(api.C_Item.RequestLoadItemDataByID) == "function" then
    pcall(api.C_Item.RequestLoadItemDataByID, itemID)
  end
  return true, false
end

local function currentProfessionRecipe(itemID, projectedState)
  local states = currentProfessionStates(projectedState)
  if not next(states) then return nil end
  local oneForAll = port("oneForAll")
  local professionData = type(oneForAll) == "table"
    and (oneForAll.PROFESSION_RECIPES or oneForAll.PROFESSION_DATA)
  if type(professionData) ~= "table" then return nil end

  local professions = {}
  for key in pairs(states) do professions[#professions + 1] = key end
  table.sort(professions)
  local best
  for _, profession in ipairs(professions) do
    local recipes = professionData[profession]
    if type(recipes) == "table" then
      local entries = {}
      for key, recipe in pairs(recipes) do
        if type(recipe) == "table" then
          entries[#entries + 1] = { key = key, recipe = recipe }
        end
      end
      table.sort(entries, function(a, b)
        return tostring(a.recipe.n or a.recipe.name or a.key)
          < tostring(b.recipe.n or b.recipe.name or b.key)
      end)
      for _, entry in ipairs(entries) do
        local recipe = entry.recipe
        if tonumber(recipe.i or recipe.craftedItemID) == tonumber(itemID) then
          local state = states[profession]
          local requiredSkill = tonumber(recipe.req or recipe.requiredSkill)
          local spellID = tonumber(recipe.s or recipe.spellID)
          local reagents = recipe.reagents
          if type(reagents) ~= "table" and type(recipe.r) == "table" then
            reagents = {}
            for _, reagent in ipairs(recipe.r) do
              local reagentID = type(reagent) == "table" and tonumber(reagent[1])
              local count = type(reagent) == "table" and tonumber(reagent[2])
              if reagentID and count then reagents[reagentID] = count end
            end
          end
          local known = recipeLearned(spellID, projectedState)
          local skillMet = known or not requiredSkill
            or (number(state.skill) and state.skill >= requiredSkill)
          local candidate = {
            profession = profession, state = state,
            name = recipe.n or recipe.name or tostring(entry.key),
            recipeItemID = tonumber(recipe.ri or recipe.recipeItemID),
            reagents = reagents, known = known, skillMet = skillMet,
            requiredSkill = requiredSkill,
          }
          local score = (known and 100000 or 0) + (skillMet and 10000 or 0)
            - (requiredSkill or 0)
          if not best or score > best.score then
            candidate.score = score
            best = candidate
          end
        end
      end
    end
  end
  return best
end

local function reagentSummary(lib, reagents)
  if type(reagents) ~= "table" then return nil, nil, false end
  local rows, missing = {}, {}
  local allOwned = true
  local api = wow()
  local ids = {}
  for id in pairs(reagents) do
    local numericID = tonumber(id)
    if numericID then ids[#ids + 1] = numericID end
  end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local required = tonumber(reagents[id])
    if not required then
      for rawID, count in pairs(reagents) do
        if tonumber(rawID) == id then required = tonumber(count); break end
      end
    end
    if required and required > 0 then
      local owned = 0
      if type(api.GetItemCount) == "function" then
        local ok, count = pcall(api.GetItemCount, id)
        if ok and number(count) then owned = count end
      end
      local name = itemName(lib, id)
      rows[#rows + 1] = string.format("%s x%d", name, required)
      if owned < required then
        allOwned = false
        missing[#missing + 1] = string.format("%s x%d (have %d)", name, required - owned, owned)
      end
    end
  end
  return #rows > 0 and table.concat(rows, ", ") or nil,
    #missing > 0 and table.concat(missing, ", ") or nil, allOwned
end

local function recipeVendorPoints(api, lib, areaMap, itemID)
  local points, seen = {}, {}
  if type(lib.Item.GetAll) ~= "function" then return points end
  local packed = lib.Item.GetAll(itemID, { "vendors" })
  local vendors = type(packed) == "table" and packed[1]
  if type(vendors) ~= "table" then return points end
  for _, vendorID in ipairs(vendors) do
    local npc = npcInfo(lib, vendorID)
    for _, point in ipairs(npc and npcPoints(lib, areaMap, npc) or {}) do
      addUniquePoint(points, seen, point)
    end
  end
  return points
end

local function professionTrainerPoints(api, lib, areaMap, profession, state, progress)
  local trainers = collectTrainerNPCs(lib, progress)
  local points, seen = {}, {}
  for _, npc in ipairs(trainers or {}) do
    if professionTrainerMatches(npc, { key = profession, state = state }) then
      for _, point in ipairs(npcPoints(lib, areaMap, npc)) do
        addUniquePoint(points, seen, point)
      end
    end
  end
  return points
end

local function itemObjectiveSources(api, itemID, progress, categories)
  local result = {
    points = {},
    precollectable = false,
    auctionHousePoints = {},
    farmingPoints = {},
    craftingPoints = {},
    questieMobDropPoints = {},
    questieMobDropNames = {},
    questieMobDropIDs = {},
    questieMobDropKnown = false,
    questieMobDropUsesDungeonEntrance = false,
    farmingMobIDs = {},
    details = {},
    fallbackDetails = { auctionHouse = {}, farming = {}, crafting = {} },
  }
  itemID = tonumber(itemID)
  if not number(itemID) then return result end
  local lib = questieDB()
  result.precollectable = itemCanBePrecollected(lib, itemID)
  local areaMap = lib and questieAreaMap(lib)
  local pointSeen = {}
  local categorySeen = {
    auctionHouse = {},
    farming = {},
    crafting = {},
  }
  local questieDropSeen = {}
  local questieDropNameSeen = {}
  local questieDropIDSeen = {}
  local farmingMobIDSeen = {}
  local function addPoint(category, point)
    if category == "auctionHouse" then
      addUniquePoint(result.auctionHousePoints, categorySeen.auctionHouse, point)
    elseif category == "farming" then
      addUniquePoint(result.farmingPoints, categorySeen.farming, point)
    else
      addUniquePoint(result.craftingPoints, categorySeen.crafting, point)
    end
    addUniquePoint(result.points, pointSeen, point)
  end
  local function addDetail(category, text)
    result.fallbackDetails[category][#result.fallbackDetails[category] + 1] = text
  end
  if lib and type(lib.Item.GetAll) == "function" then
    local itemFields = lib.Item.GetAll(itemID, { "npcDrops" })
    local npcDrops = type(itemFields) == "table" and itemFields[1]
    for _, npcID in pairs(type(npcDrops) == "table" and npcDrops or {}) do
      if number(tonumber(npcID)) then
        local numericNPCID = tonumber(npcID)
        result.questieMobDropKnown = true
        if not questieDropIDSeen[numericNPCID] then
          questieDropIDSeen[numericNPCID] = true
          result.questieMobDropIDs[#result.questieMobDropIDs + 1] = numericNPCID
        end
        local canReadNPC = type(lib.Npc) == "table" and type(lib.Npc.GetAll) == "function"
        local npc = canReadNPC and npcInfo(lib, npcID)
        if type(npc) == "table" and type(npc.name) == "string" and npc.name ~= ""
          and not questieDropNameSeen[npc.name] then
          questieDropNameSeen[npc.name] = true
          result.questieMobDropNames[#result.questieMobDropNames + 1] = npc.name
        end
        if areaMap and canReadNPC then
          local mobPoints, usedDungeonEntrance = {}, false
          if npc then
            mobPoints, usedDungeonEntrance = npcPoints(
              lib, areaMap, npc, true, nil, true)
          end
          if usedDungeonEntrance then
            result.questieMobDropUsesDungeonEntrance = true
          end
          for _, point in ipairs(mobPoints) do
            addUniquePoint(result.questieMobDropPoints, questieDropSeen, point)
          end
        end
      end
    end
  end
  table.sort(result.questieMobDropNames)
  table.sort(result.questieMobDropIDs)
  table.sort(result.farmingMobIDs)
  if #result.questieMobDropPoints > 0 then
    result.details[1] = result.questieMobDropUsesDungeonEntrance
      and "QuestieDB mob drops include known dungeon entrances."
      or "QuestieDB mob-drop locations are included as one item-source option."
  elseif result.questieMobDropKnown then
    result.details[1] = "QuestieDB lists mob drops, but no Questie mob coordinates are available."
  end

  local selectedCategories = { auctionHouse = false, farming = false, crafting = false }
  if type(categories) == "table" then
    for _, category in ipairs(categories) do
      if selectedCategories[category] ~= nil then selectedCategories[category] = true end
    end
  else
    for category in pairs(selectedCategories) do selectedCategories[category] = true end
  end
  if selectedCategories.auctionHouse then
    local auctionable, auctionabilityConfirmed = itemAuctionable(lib, itemID)
    if not auctionable then
      addDetail("auctionHouse", "QuestieDB metadata does not mark this item as auctionable.")
    elseif lib and areaMap then
      local points = collectAuctioneerPoints(api, lib, areaMap, progress)
      for _, point in ipairs(points) do addPoint("auctionHouse", point) end
      if #points > 0 then
        addDetail("auctionHouse",
          "Auction House: buy the finished item or missing materials if listed."
        )
        if not auctionabilityConfirmed then
          addDetail("auctionHouse",
            "Auction eligibility is assumed because binding data is unavailable."
          )
        end
      else
        addDetail("auctionHouse",
          "This item is auctionable, but QuestieDB has no friendly Auction House coordinates."
        )
      end
    else
      addDetail("auctionHouse",
        "This item is auctionable, but QuestieDB location data is unavailable for routing to an Auction House."
      )
    end
  end

  if selectedCategories.farming then
    for _, point in ipairs(result.questieMobDropPoints) do
      addPoint("farming", point)
    end
    local oneForAll = port("oneForAll")
    local reagentSources = type(oneForAll) == "table" and oneForAll.REAGENT_SOURCES
    local reagentMobs = type(oneForAll) == "table" and oneForAll.REAGENT_MOBS
    local reagent = type(reagentSources) == "table" and reagentSources[itemID]
    local dropIDs = type(reagent) == "table" and reagent.d
    if type(dropIDs) == "table" and #dropIDs > 0 then
      local dropCount = 0
      if type(ToDo.RouteGeometry) == "table"
        and type(ToDo.RouteGeometry.World) == "function" then
        for index, npcID in ipairs(dropIDs) do
          local numericNPCID = tonumber(npcID)
          if number(numericNPCID) and numericNPCID > 0
            and numericNPCID == math.floor(numericNPCID)
            and not farmingMobIDSeen[numericNPCID] then
            farmingMobIDSeen[numericNPCID] = true
            result.farmingMobIDs[#result.farmingMobIDs + 1] = numericNPCID
          end
          local mob = type(reagentMobs) == "table" and reagentMobs[npcID]
          local mapID = type(mob) == "table" and tonumber(mob[2])
          local x = type(mob) == "table" and tonumber(mob[3])
          local y = type(mob) == "table" and tonumber(mob[4])
          local point
          if number(mapID) and mapID > 0 and number(x) and number(y)
            and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
            point = worldPoint(mapID, x / 100, y / 100, mob[1])
          end
          if point then
            point.recordID = numericNPCID
            if type(mob[1]) == "string" then point.targetName = mob[1] end
            addPoint("farming", point)
            dropCount = dropCount + 1
          elseif lib and areaMap then
            local info = npcInfo(lib, npcID)
            for _, fallbackPoint in ipairs(npcPoints(lib, areaMap, info, true)) do
              fallbackPoint.recordID = numericNPCID
              addPoint("farming", fallbackPoint)
              dropCount = dropCount + 1
            end
          end
          if progress and index % 20 == 0 then
            progress(string.format("Resolving known drop locations (%d/%d)...", index, #dropIDs))
          end
        end
      end
      if dropCount > 0 then
        addDetail("farming", "Known mob drops from OneForAll are included as route alternatives.")
      else
        addDetail("farming",
          "OneForAll lists mob drops for this item, but no usable route coordinates were available.")
      end
    elseif type(reagentSources) == "table" then
      addDetail("farming", "OneForAll has no known mob-drop locations for this item.")
    else
      addDetail("farming", "OneForAll mob-drop data is unavailable.")
    end
  end

  if selectedCategories.crafting then
    local craft = currentProfessionRecipe(itemID)
    if craft then
      local recipeName = itemName(lib, itemID)
      local ingredients, missing, allOwned = reagentSummary(lib, craft.reagents)
      if not craft.skillMet then
        addDetail("crafting", string.format(
          "Crafting option: %s requires %d skill (current %s).",
          craft.profession, craft.requiredSkill or 0, tostring(craft.state.skill or "unknown"))
        )
      elseif craft.known then
        addDetail("crafting", string.format(
          "Crafting option: make %s with %s%s.",
          recipeName, craft.profession, ingredients and ("; materials: " .. ingredients) or "")
        )
        if missing then
          addDetail("crafting", "Missing materials: " .. missing .. ".")
        elseif allOwned then
          local player = playerWorldPoint()
          if player then addPoint("crafting", player) end
          addDetail("crafting",
            "You know this recipe and have its materials in your bags; you can craft it now."
          )
        end
      else
        addDetail("crafting", string.format(
          "Crafting option: learn the %s recipe for %s%s.",
          craft.profession, recipeName,
          ingredients and ("; materials: " .. ingredients) or "")
        )
        local recipeItemID = craft.recipeItemID
        local recipePoints = {}
        if lib and areaMap and recipeItemID then
          recipePoints = recipeVendorPoints(api, lib, areaMap, recipeItemID)
        end
        if #recipePoints == 0 and lib and areaMap then
          recipePoints = professionTrainerPoints(api, lib, areaMap, craft.profession, craft.state, progress)
        end
        for _, point in ipairs(recipePoints) do addPoint("crafting", point) end
        if recipeItemID and #recipePoints > 0 then
          addDetail("crafting",
            "Friendly QuestieDB recipe sellers are included as route options."
          )
        elseif #recipePoints > 0 then
          addDetail("crafting",
            "Friendly profession trainers are included as places to check for the recipe."
          )
        else
          addDetail("crafting",
            "QuestieDB did not provide a friendly recipe or trainer location for this craft."
          )
        end
      end
    else
      addDetail("crafting", "No craft or recipe alternative was found for your current professions.")
    end
  end
  for _, category in ipairs({ "auctionHouse", "farming", "crafting" }) do
    for _, detail in ipairs(result.fallbackDetails[category]) do
      result.details[#result.details + 1] = detail
    end
  end
  return result
end

local function collectQuestieSkillStops(api, db, progress, projectedState)
  if type(db) ~= "table" or type(db.taskFilters) ~= "table" then
    return nil, 0, "Skill task filters are not initialized.", {}
  end
  local professionStates = currentProfessionStates(projectedState)
  local selected = selectedProfessions(db, professionStates, projectedState)
  local game = wow(projectedState)
  local playerLevel = type(game.UnitLevel) == "function"
    and game.UnitLevel("player") or nil
  local skillTargets = professionSkillTargetStops(
    selected, playerLevel, db.includeFutureSkillTargets == true)
  local lib, errorMessage = questieDB()
  if not lib then
    return skillTargets, 0, errorMessage, {
      { source = "Skill tasks", title = "QuestieDB sources", reason = errorMessage },
    }
  end
  local areaMap, mapError = questieAreaMap(lib)
  if not areaMap then
    return skillTargets, 0, mapError, {
      { source = "Skill tasks", title = "Trainer and vendor locations", reason = mapError },
    }
  end
  local trainers, trainerError = collectTrainerNPCs(lib, progress)
  if not trainers then
    return skillTargets, 0, trainerError, {
      { source = "Skill tasks", title = "Trainer locations", reason = trainerError },
    }
  end
  if type(ToDo.RouteGeometry) ~= "table"
    or type(ToDo.RouteGeometry.World) ~= "function" then
    local reason = "ToDo Tracker world-coordinate conversion is unavailable."
    return skillTargets, 0, reason, {
      { source = "Skill tasks", title = "World-coordinate conversion", reason = reason },
    }
  end

  local stops, missing, warnings, unmapped = skillTargets, 0, {}, {}
  local classSkillBlacklist = type(db.classSkillBlacklist) == "table"
    and db.classSkillBlacklist or {}
  local checks
  if type(projectedState) == "table" then
    checks = type(projectedState.trainerChecks) == "table"
      and projectedState.trainerChecks or {}
  else
    local _
    _, checks = trainerCheckState(db)
  end

  if db.taskFilters.classSkills then
    local localizedClass, classToken, classID = playerClass(projectedState)
    classID = tonumber(classID)
    local className = CLASS_NAMES[classID]
    local classLabel = className or localizedClass or classToken or "Class"
    local oneForAll = port("oneForAll")
    if type(projectedState) == "table"
      and type(projectedState.classTrainerSpellsDue) ~= "table" then
      local warning = "Projected class-skill state has no trainer-spell snapshot."
      warnings[#warnings + 1] = warning
      missing = missing + 1
      addUnmapped(unmapped, "Class skills", classLabel .. " trainer spells",
        warning, "classSkill")
    elseif type(projectedState) ~= "table"
      and (type(oneForAll) ~= "table" or type(oneForAll.TrainerSpellsDue) ~= "function") then
      local warning = "OneForAll class-trainer spell data is unavailable; enable OneForAll to list individual missing class skills."
      warnings[#warnings + 1] = warning
      missing = missing + 1
      addUnmapped(unmapped, "Class skills", classLabel .. " trainer spells", warning, "classSkill")
    else
      local ok, dueCount, dueSpells
      if type(projectedState) == "table" then
        dueSpells = projectedState.classTrainerSpellsDue
        dueCount = #dueSpells
        ok = true
      else
        ok, dueCount, dueSpells = pcall(oneForAll.TrainerSpellsDue)
      end
      if not ok or not number(dueCount) or type(dueSpells) ~= "table" or dueCount ~= #dueSpells then
        local warning = "OneForAll returned an invalid current class-trainer spell list."
        if not ok then warning = "OneForAll could not provide the current class-trainer spell list: " .. tostring(dueCount) end
        warnings[#warnings + 1] = warning
        missing = missing + 1
        addUnmapped(unmapped, "Class skills", classLabel .. " trainer spells", warning, "classSkill")
      elseif #dueSpells > 0 then
        local points, seen = {}, {}
        for _, npc in ipairs(trainers) do
          if className and classMatches(npc.title, className, localizedClass)
            and friendlyToPlayer(npc, projectedState) then
            for _, point in ipairs(npcPoints(
                lib, areaMap, npc, false, projectedState)) do
              addUniquePoint(points, seen, point)
            end
          end
        end
        local noTrainerWarning
        for _, spell in ipairs(dueSpells) do
          local spellLevel = type(spell) == "table" and tonumber(spell[1])
          local spellID = type(spell) == "table" and tonumber(spell[2])
          local spellName = type(spell) == "table" and type(spell[3]) == "string" and spell[3]
          local rank = type(spell) == "table" and tonumber(spell[4]) or 0
          if not spellLevel or not spellID or not spellName or spellName == "" then
            missing = missing + 1
            local incompleteSpellID = type(spell) == "table" and tonumber(spell[2])
            addUnmapped(unmapped, "Class skills", "Class trainer spell",
              "OneForAll returned an incomplete class-trainer spell record.", "classSkill",
              number(incompleteSpellID) and incompleteSpellID > 0 and {
                kind = "classSkill",
                spellID = incompleteSpellID,
                questTitle = "Class trainer spell #" .. tostring(incompleteSpellID),
              } or nil)
          elseif classSkillBlacklist[spellID] or classSkillBlacklist[tostring(spellID)] then
            -- Omit only the explicitly ignored spell.
          elseif #points == 0 then
            missing = missing + 1
            noTrainerWarning = noTrainerWarning or "QuestieDB has no located class trainer for your class."
            local taskName = spellName .. (rank > 0 and (" (Rank " .. rank .. ")") or "")
            addUnmapped(unmapped, "Class skills", spellName,
              noTrainerWarning, "classSkill", {
                kind = "classSkill",
                spellID = spellID,
                questTitle = "Learn " .. taskName,
                objectiveText = "Train at a class trainer",
              })
          else
            local taskName = spellName .. (rank > 0 and (" (Rank " .. rank .. ")") or "")
            local spellPoints = {}
            for index, point in ipairs(points) do spellPoints[index] = point end
            stops[#stops + 1] = {
              kind = "classSkill", sourceKind = "classSkill",
              spellID = spellID,
              questTitle = "Learn " .. taskName,
              objectiveText = "Train at a class trainer",
              details = {
                string.format("Available at level %d.", spellLevel),
                string.format("Class spell ID: %d.", spellID),
                "Questie-listed friendly class trainers are route candidates; spell data does not identify a specific NPC.",
              },
              points = spellPoints,
            }
          end
        end
        if noTrainerWarning then warnings[#warnings + 1] = noTrainerWarning end
      end
    end
    if progress then progress("Checking QuestieDB class trainers...") end
  end

  for specIndex, spec in ipairs(selected) do
    if progress then
      progress(string.format("Checking QuestieDB %s sources (%d/%d)...",
        spec.state.name, specIndex, #selected))
    end
  end

  local professionStops, professionMissing, professionWarning, professionUnmapped =
    professionSourceStops(api, lib, areaMap, selected, trainers, checks, progress,
      projectedState)
  for _, stop in ipairs(professionStops) do stops[#stops + 1] = stop end
  missing = missing + professionMissing
  if professionWarning then warnings[#warnings + 1] = professionWarning end
  for _, row in ipairs(professionUnmapped or {}) do unmapped[#unmapped + 1] = row end
  return stops, missing, #warnings > 0 and table.concat(warnings, " ") or nil, unmapped
end

local function markTrainerReview(db)
  local lib = questieDB()
  if not lib then return false end
  local api = wow()
  local id
  for _, unit in ipairs({ "target", "npc", "mouseover" }) do
    local guid = type(api.UnitGUID) == "function" and api.UnitGUID(unit)
    if type(guid) == "string" then
      id = tonumber(guid:match("%-(%d+)%-[^%-]+$"))
      if id then break end
    end
  end
  if not id and trainerByName then
    local targetName = lower(type(api.UnitName) == "function" and api.UnitName("target"))
    local matches = trainerByName[targetName]
    if type(matches) == "table" and #matches == 1 then id = matches[1].id end
  end
  if not id then return false end
  local npc = npcInfo(lib, id)
  if not npc then return false end
  local mask = lib.Enum and lib.Enum.npcFlags and lib.Enum.npcFlags.TRAINER or 16
  if not (hasFlag(npc.flags, mask) or hasTrainerTitle(npc.title)) then return false end

  local count = type(api.GetNumTrainerServices) == "function"
    and api.GetNumTrainerServices()
  if not number(count) or count <= 0 or type(api.GetTrainerServiceInfo) ~= "function" then return false end
  local hasService, hasAvailable, hasUnknown = false, false, false
  for index = 1, count do
    local name, _, category = api.GetTrainerServiceInfo(index)
    if name and category ~= "header" then
      hasService = true
      if category == "available" then hasAvailable = true
      elseif category ~= "unavailable" and category ~= "used" then hasUnknown = true end
    end
  end
  if not hasService or hasAvailable or hasUnknown then return false end

  local _, checks = trainerCheckState(db)
  local changed = false
  local level = type(api.UnitLevel) == "function" and api.UnitLevel("player") or 0
  local states = currentProfessionStates()
  for profession in pairs(PROFESSION_DATA) do
    local state = states[profession] or { key = profession, name = profession, skill = 0, maxSkill = 0 }
    local spec = { key = profession, state = state }
    local tier = nextProfessionTier(state, level)
    if tier and trainerMatchesTier(npc, spec, tier) then
      local signature = table.concat({
        tostring(state.skill or 0), tostring(state.maxSkill or 0), tostring(level), tostring(tier.cap),
      }, ":")
      local checkKey = "professionBarrier:" .. profession
      if checks[checkKey] ~= signature then checks[checkKey] = signature; changed = true end
    end
  end
  return changed
end

local function questEntityPoints(kind, ids, label)
  local lib, libError = questieDB()
  if not lib then return {}, libError end
  local areaMap, areaError = questieAreaMap(lib)
  if type(areaMap) ~= "table" then return {}, areaError end

  local points, seen, names, nameSeen = {}, {}, {}, {}
  local function addName(name)
    if type(name) == "string" and name ~= "" and not nameSeen[name] then
      names[#names + 1] = name
      nameSeen[name] = true
    end
  end
  for _, rawID in ipairs(type(ids) == "table" and ids or {}) do
    local id = tonumber(rawID)
    if number(id) and id > 0 and id == math.floor(id) then
      local name, entityPoints
      if kind == "npc" then
        local info = npcInfo(lib, id)
        name = info and info.name
        entityPoints = npcPoints(lib, areaMap, info, true, nil, true)
      elseif kind == "object" and type(lib.Object) == "table"
        and type(lib.Object.GetAll) == "function" then
        local ok, fields = pcall(lib.Object.GetAll, id, { "name", "spawns" })
        if ok and type(fields) == "table" then
          name = fields[1]
          entityPoints = {}
          for rawAreaID, spawns in pairs(type(fields[2]) == "table" and fields[2] or {}) do
            local mapID = tonumber(areaMap[rawAreaID] or areaMap[tostring(rawAreaID)])
            for _, spawn in ipairs(type(spawns) == "table" and spawns or {}) do
              local x = type(spawn) == "table" and tonumber(spawn[1])
              local y = type(spawn) == "table" and tonumber(spawn[2])
              if number(mapID) and mapID > 0 and number(x) and number(y)
                and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
                local point = worldPoint(mapID, x / 100, y / 100, name or label)
                if point then
                  point.recordID = id
                  point.targetName = name
                  entityPoints[#entityPoints + 1] = point
                end
              end
            end
          end
        end
      end
      addName(name)
      for _, point in ipairs(entityPoints or {}) do
        point.recordID = point.recordID or id
        point.targetName = point.targetName or name
        addUniquePoint(points, seen, point)
      end
    end
  end
  return points, nil, names
end

local function questRelationPoints(api, questID, relationName)
  local lib, reason = questieDB()
  if not lib then return {}, reason end
  if type(lib.Quest) ~= "table" or type(lib.Quest.Get) ~= "function" then
    return {}, "QuestieDB quest relations are unavailable."
  end
  local ok, relation = pcall(lib.Quest.Get, tonumber(questID), relationName)
  if not ok then return {}, "Could not read QuestieDB quest locations." end
  if type(relation) ~= "table" then return {}, "QuestieDB has no quest location records." end

  local points, names, usedDungeonEntrance = {}, {}, false
  if relationName == "finishedBy" then
    local npcPoints, _, npcNames, usedEntrance = questFinisherPoints(api, questID)
    for _, point in ipairs(npcPoints or {}) do points[#points + 1] = point end
    for _, name in ipairs(npcNames or {}) do names[#names + 1] = name end
    usedDungeonEntrance = usedEntrance == true
  else
    local npcPoints, _, npcNames = questEntityPoints("npc", relation[1])
    for _, point in ipairs(npcPoints or {}) do points[#points + 1] = point end
    for _, name in ipairs(npcNames or {}) do names[#names + 1] = name end
  end
  local objectPoints, _, objectNames = questEntityPoints("object", relation[2])
  for _, point in ipairs(objectPoints or {}) do points[#points + 1] = point end
  for _, name in ipairs(objectNames or {}) do names[#names + 1] = name end

  if relationName == "startedBy" then
    for _, itemID in ipairs(type(relation[3]) == "table" and relation[3] or {}) do
      local sources = itemObjectiveSources(api, itemID, nil, { "farming" })
      local candidates = type(sources) == "table" and sources.points or {}
      for _, point in ipairs(candidates) do points[#points + 1] = point end
    end
  end
  return points, nil, names, usedDungeonEntrance
end

local function questTaskPlan(questID)
  questID = tonumber(questID)
  if not number(questID) or questID <= 0 or questID ~= math.floor(questID) then
    return nil, "The quest ID is invalid."
  end
  local lib, reason = questieDB()
  if not lib then return nil, reason end
  if type(lib.Quest) ~= "table" or type(lib.Quest.Get) ~= "function" then
    return nil, "QuestieDB quest objectives are unavailable."
  end
  local objectivesOK, raw = pcall(lib.Quest.Get, questID, "objectives")
  if not objectivesOK then return nil, "Could not read QuestieDB quest objectives." end
  if type(raw) ~= "table" then return nil, "QuestieDB has no objective record for this quest." end

  local textOK, rawTexts = pcall(lib.Quest.Get, questID, "objectivesText")
  local objectiveTexts = {}
  for _, value in pairs(textOK and type(rawTexts) == "table" and rawTexts or {}) do
    if type(value) == "string" then objectiveTexts[#objectiveTexts + 1] = value end
  end
  local mobObjectives = Q.QuestMobObjectives(questID) or {}
  local plan = { questID = questID, goals = {}, starts = {}, turnIns = {}, missing = 0 }

  local function labelFor(kind, id, text)
    if type(text) == "string" and text ~= "" then return text end
    if kind == "npc" then
      local info = npcInfo(lib, id)
      if info and type(info.name) == "string" then return info.name end
    elseif kind == "item" then
      return itemName(lib, id)
    elseif kind == "object" and type(lib.Object) == "table"
      and type(lib.Object.GetAll) == "function" then
      local ok, values = pcall(lib.Object.GetAll, id, { "name" })
      if ok and type(values) == "table" and type(values[1]) == "string" then
        return values[1]
      end
    end
    return string.format("%s #%s", kind, tostring(id))
  end

  local function countFor(kind, id, npcIDs, label)
    for _, objective in ipairs(mobObjectives) do
      local matches = kind == "item" and objective.kind == "item"
        and tonumber(objective.itemID) == tonumber(id)
      if kind == "npc" and objective.kind ~= "item" then
        matches = tonumber(objective.rootID) == tonumber(id)
        for _, npcID in ipairs(npcIDs or {}) do
          for _, objectiveNPCID in ipairs(objective.npcIDs or {}) do
            if tonumber(npcID) == tonumber(objectiveNPCID) then matches = true end
          end
        end
      end
      if matches and number(tonumber(objective.count)) then
        return tonumber(objective.count)
      end
    end
    return objectiveTextCount(objectiveTexts, { label })
  end

  local function eventPoints(spawns, label)
    local areaMap = questieAreaMap(lib)
    if type(areaMap) ~= "table" then return {} end
    local points, seen = {}, {}
    for rawAreaID, rows in pairs(type(spawns) == "table" and spawns or {}) do
      local mapID = tonumber(areaMap[rawAreaID] or areaMap[tostring(rawAreaID)])
      for _, spawn in ipairs(type(rows) == "table" and rows or {}) do
        local x = type(spawn) == "table" and tonumber(spawn[1])
        local y = type(spawn) == "table" and tonumber(spawn[2])
        if number(mapID) and mapID > 0 and number(x) and number(y)
          and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
          addUniquePoint(points, seen, worldPoint(mapID, x / 100, y / 100, label))
        end
      end
    end
    return points
  end

  local function addEventGoal(label, spawns, key)
    label = type(label) == "string" and label ~= "" and label or "Quest event"
    local points = eventPoints(spawns, label)
    plan.goals[#plan.goals + 1] = {
      kind = "event",
      id = tonumber(key),
      label = label,
      count = 1,
      points = points,
      sources = {},
      record = { id = "quest-event:" .. tostring(questID) .. ":" .. tostring(key),
        kind = "event", name = label },
    }
    if #points == 0 then plan.missing = plan.missing + 1 end
  end

  local function addGoal(kind, id, text, npcIDs, rootID, relatedItemID)
    id = tonumber(id)
    if not number(id) or id <= 0 or id ~= math.floor(id) then return end
    local label = labelFor(kind, id, text)
    local goal = {
      kind = kind,
      id = id,
      rootID = tonumber(rootID),
      npcIDs = npcIDs or {},
      itemID = kind == "item" and id or tonumber(relatedItemID),
      label = label,
      count = countFor(kind, id, npcIDs, label),
      record = { id = kind .. ":" .. tostring(id), gameId = id, kind = kind, name = label },
      points = {},
      sources = {},
    }
    if kind == "npc" then
      local ids, seen = {}, {}
      for _, npcID in ipairs(npcIDs or { id }) do
        npcID = tonumber(npcID)
        if number(npcID) and npcID > 0 and not seen[npcID] then
          seen[npcID] = true
          ids[#ids + 1] = npcID
        end
      end
      if #ids == 0 then ids[1] = id end
      goal.npcIDs = ids
      goal.points = questEntityPoints("npc", ids, label)
    elseif kind == "object" then
      goal.points = questEntityPoints("object", { id }, label)
    elseif kind == "item" then
      local itemSources = itemObjectiveSources(wow(), id, nil, { "farming" })
      goal.itemSources = itemSources
      local candidates = itemSources.questieMobDropPoints
      if type(candidates) ~= "table" or #candidates == 0 then
        candidates = itemSources.farmingPoints
      end
      for _, point in ipairs(type(candidates) == "table" and candidates or {}) do
        goal.points[#goal.points + 1] = point
      end
      goal.sources = itemSources
      goal.npcIDs = itemSources.questieMobDropIDs or {}
    elseif kind == "spell" and tonumber(relatedItemID) then
      local itemSources = itemObjectiveSources(wow(), relatedItemID, nil, { "farming" })
      goal.itemSources = itemSources
      goal.points = itemSources.questieMobDropPoints
      if type(goal.points) ~= "table" or #goal.points == 0 then
        goal.points = itemSources.farmingPoints or {}
      end
    end
    if #goal.points == 0 then plan.missing = plan.missing + 1 end
    plan.goals[#plan.goals + 1] = goal
  end

  local function objectiveGroup(groupIndex, kind)
    local entries = raw[groupIndex]
    if type(entries) ~= "table" then
      entries = raw[kind == "npc" and "npcs" or kind == "object" and "objects" or "items"]
    end
    for _, entry in ipairs(type(entries) == "table" and entries or {}) do
      if type(entry) == "table" then
        addGoal(kind, entry[1] or entry.id, entry[2] or entry.text,
          kind == "npc" and { tonumber(entry[1] or entry.id) } or nil)
      end
    end
  end
  objectiveGroup(1, "npc")
  objectiveGroup(2, "object")
  objectiveGroup(3, "item")
  for _, entry in ipairs(type(raw[5]) == "table" and raw[5] or {}) do
    if type(entry) == "table" then
      local ids, seen = {}, {}
      for _, npcID in pairs(type(entry[1]) == "table" and entry[1] or {}) do
        npcID = tonumber(npcID)
        if number(npcID) and npcID > 0 and not seen[npcID] then
          seen[npcID] = true
          ids[#ids + 1] = npcID
        end
      end
      local rootID = tonumber(entry[2])
      if rootID and not seen[rootID] then ids[#ids + 1] = rootID end
      addGoal("npc", rootID or ids[1], entry[3], ids, rootID)
    end
  end
  for _, entry in ipairs(type(raw[6]) == "table" and raw[6] or {}) do
    if type(entry) == "table" then
      addGoal("spell", entry[1], entry[2], nil, nil, entry[3])
    end
  end
  local reputation = raw[4]
  if type(reputation) == "table" then
    plan.goals[#plan.goals + 1] = {
      kind = "reputation",
      label = "Reputation: " .. tostring(reputation.value or reputation[2] or "unknown"),
      points = {},
      sources = {},
      mapless = true,
    }
  end
  local triggerOK, triggerEnd = pcall(lib.Quest.Get, questID, "triggerEnd")
  if triggerOK and type(triggerEnd) == "table" then
    addEventGoal(triggerEnd[1], triggerEnd[2], "triggerEnd")
  end
  plan.extraObjectiveLocationsByIndex = {}
  local extrasOK, extraObjectives = pcall(lib.Quest.Get, questID, "extraObjectives")
  local extraLocationSeen = {}
  for _, extra in ipairs(extrasOK and type(extraObjectives) == "table"
      and extraObjectives or {}) do
    local objectiveIndex = type(extra) == "table" and tonumber(extra[4])
    if objectiveIndex and objectiveIndex > 0 and objectiveIndex == math.floor(objectiveIndex)
      and type(extra[1]) == "table" then
      local points = eventPoints(extra[1], extra[3])
      if #points > 0 then
        local location = plan.extraObjectiveLocationsByIndex[objectiveIndex]
        if not location then
          location = {
            label = extra[3],
            points = {},
          }
          plan.extraObjectiveLocationsByIndex[objectiveIndex] = location
          extraLocationSeen[objectiveIndex] = {}
        end
        for _, point in ipairs(points) do
          addUniquePoint(location.points, extraLocationSeen[objectiveIndex], point)
        end
      end
    end
  end

  for _, relationName in ipairs({ "startedBy", "finishedBy" }) do
    local points, locationError, names, usedDungeonEntrance =
      questRelationPoints(wow(), questID, relationName)
    if #points > 0 then
      local records, byKey = {}, {}
      for pointIndex, point in ipairs(points) do
        if type(point) == "table" then
          local id = point.recordID
          local name = point.targetName or point.name
            or names and names[pointIndex]
          local key = id ~= nil and ("id:" .. tostring(id))
            or name ~= nil and ("name:" .. tostring(name))
            or ("point:" .. tostring(pointIndex))
          local record = byKey[key]
          if not record then
            record = {
              id = id or (tostring(relationName) .. ":" .. tostring(#records + 1)),
              name = name,
              positions = {},
            }
            byKey[key] = record
            records[#records + 1] = record
          end
          record.positions[#record.positions + 1] = point
        end
      end
      local target = relationName == "startedBy" and "starts" or "turnIns"
      plan[target] = records
      if relationName == "finishedBy" then
        plan.turnInUsesDungeonEntrance = usedDungeonEntrance == true
      end
    elseif locationError then
      plan[relationName == "startedBy" and "startReason" or "turnInReason"] = locationError
    end
  end
  return plan
end

Q.QuestEntityPoints = questEntityPoints
Q.QuestStarterPoints = function(api, questID)
  return questRelationPoints(api, questID, "startedBy")
end
Q.QuestTaskPlan = questTaskPlan
Q.CollectSkillStops = collectQuestieSkillStops
Q.CurrentProfessionStates = currentProfessionStates
Q.IsRecipeLearned = recipeLearned
Q.MarkTrainerReview = markTrainerReview
Q.ItemObjectiveSources = itemObjectiveSources
Q.IsPrecollectableItem = function(itemID)
  itemID = tonumber(itemID)
  if not number(itemID) then return false end
  return itemCanBePrecollected(questieDB(), itemID)
end
Q.TrackerObjectivePoints = trackerObjectivePoints
Q.QuestExtraObjectivePoints = questExtraObjectivePoints
Q.QuestDungeonEntrancePoints = questDungeonEntrancePoints
Q.QuestFinisherPoints = questFinisherPoints
