local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end
ToDo.QuestieSources = {}

local type, tonumber, tostring = type, tonumber, tostring
local pairs, ipairs, pcall = pairs, ipairs, pcall
local math, string, table = math, string, table
local Q = ToDo.QuestieSources
local NPC_FIELDS = { "name", "subName", "friendlyToFaction", "npcFlags", "spawns" }
local trainerCache, areaMapCache, questEntityPoints
local auctioneerPointCache, auctioneerPointCacheBuilt
local npcCache = {}
local enemyNPCLevelCache = {}
local enemyNPCSpawnCache = {}
local dangerSpawnsByFaction, dangerLevelCache = {}, {}
local mapYardScaleCache = {}
local professionDefinitionsCache
local questieDBSource
local itemDropCache, itemDropWorld = {}, nil
local NO_CONFIRMED_HOSTILE_TARGETS =
  "QuestieDB has no confirmed hostile creature records for this objective."
-- Failed reads or map conversions must not publish incomplete definitions.
local definitionFailures = 0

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
  local geometry = ToDo.WorldContext
  local point, reason
  if type(geometry) == "table" and type(geometry.World) == "function" then
    point, reason = geometry.World(mapID, x, y, name)
  end
  if not point then definitionFailures = definitionFailures + 1 end
  return point, reason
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
local function number(value)
  return type(value) == "number" and value - value == 0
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

local function questieDB()
  local lib = port("questieDB")
  if lib ~= questieDBSource then
    questieDBSource = lib
    trainerCache, areaMapCache = nil, nil
    auctioneerPointCache, auctioneerPointCacheBuilt = nil, nil
    npcCache = {}
    enemyNPCLevelCache = {}
    dangerSpawnsByFaction, dangerLevelCache = {}, {}
    professionDefinitionsCache = nil
    itemDropCache = {}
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
  local function unavailable(reason)
    return 0, nil, reason, "ToDoTracker fallback"
  end
  local lib, libError = questieDB()
  if not lib then return unavailable(libError) end
  local support = type(lib.Support) == "table" and type(lib.Support.Get) == "function"
    and lib.Support.Get("QuestXP")
  local xpData = support and support.db
  if type(xpData) ~= "table" then
    return unavailable("QuestieDB quest XP data is unavailable.")
  end
  local record = xpData[id]
  if type(record) ~= "table" then
    return unavailable("QuestieDB has no XP record for this quest.")
  end
  local level, xp = tonumber(record[1]), tonumber(record[2])
  if not number(xp) or xp < 0 or xp ~= math.floor(xp) then
    return nil, nil, "QuestieDB XP data for this quest is invalid."
  end
  return xp, number(level) and level or nil
end

Q.QuestXPDetail = function(questID, playerLevel)
  local xp, level, reason, source = Q.QuestXPReward(questID)
  if xp == nil then return "Quest XP unavailable: " .. tostring(reason) end
  if source == "ToDoTracker fallback" then
    return string.format(
      "ToDoTracker assumption: %d base XP (QuestieDB reward unavailable: %s).",
      xp, tostring(reason or "no XP record"))
  end
  local projection = ToDo.QuestXPProjection
  local ports = ToDo.Ports
  if number(playerLevel) and number(level) and level > 0
    and type(projection) == "table"
    and type(projection.AdjustReward) == "function"
    and type(projection.FormatDetail) == "function"
    and type(ports) == "table" and type(ports.Get) == "function" then
    local game = ports.Get("wow")
    local getMaxPlayerLevel = type(game) == "table" and game.GetMaxPlayerLevel
    if type(getMaxPlayerLevel) == "function" then
      local maxOK, maxLevel = pcall(getMaxPlayerLevel)
      if maxOK and number(maxLevel) then
        local reward = projection.AdjustReward(xp, level, playerLevel, maxLevel)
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
      local count = tonumber(prefix:match("(%d+)%s*$")
        or prefix:match("(%d+)%s+pieces?%s+of%s+$"))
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

Q.ObjectiveTextCount = objectiveTextCount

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

local function isHostileToFaction(info, enemyFaction)
  return type(info) == "table" and info.friendly == enemyFaction
end

local function isHostileObjectiveTarget(info, enemyFaction)
  if type(info) ~= "table" or type(info.name) ~= "string"
    or not info.name:match("%S") or info.name:lower():match("^%s*credit%s*$") then
    return false
  end
  -- QuestieDB uses nil for NPCs hostile to both factions.
  return info.friendly == nil or info.friendly == enemyFaction
end

local function loadNPCLevels(lib, id, info)
  if info.experienceLoaded then return true end
  local ok, packed = pcall(lib.Npc.GetAll, id, { "minLevel", "maxLevel", "rank" })
  if not ok then
    return nil, "QuestieDB could not read NPC levels for #" .. tostring(id)
      .. ": " .. tostring(packed)
  end
  if type(packed) == "table" then
    info.minLevel = tonumber(packed[1])
    info.maxLevel = tonumber(packed[2])
    info.rank = tonumber(packed[3])
  end
  info.experienceLoaded = true
  return true
end

function Q.NearestEnemyNPCLevels(locations, faction)
  if type(locations) ~= "table" then
    return nil, "Quest objective locations are unavailable for nearby NPC-level lookup."
  end
  local enemyFaction = faction == "Alliance" and "H"
    or faction == "Horde" and "A"
  if not enemyFaction then
    return nil, "The player's faction is unavailable for nearby NPC-level lookup."
  end

  local pending, targetsByMap, levels = {}, {}, {}
  for index, location in ipairs(locations) do
    local mapID = type(location) == "table" and tonumber(location.mapID)
    local x = type(location) == "table" and tonumber(location.x)
    local y = type(location) == "table" and tonumber(location.y)
    if number(mapID) and mapID > 0 and number(x) and x >= 0 and x <= 100
      and number(y) and y >= 0 and y <= 100 then
      local key = table.concat({
        tostring(mapID), string.format("%.6f", x), string.format("%.6f", y), faction,
      }, ":")
      local cached = enemyNPCLevelCache[key]
      if cached ~= nil then
        levels[index] = cached.level ~= false and cached.level or nil
      else
        local target = { index = index, mapID = mapID, x = x, y = y, key = key }
        pending[#pending + 1] = target
        targetsByMap[mapID] = targetsByMap[mapID] or {}
        targetsByMap[mapID][#targetsByMap[mapID] + 1] = target
      end
    end
  end
  if #pending == 0 then return levels end
  local lib, libError = questieDB()
  if not lib then return nil, libError end
  if type(lib.Npc) ~= "table" or type(lib.Npc.GetAllIds) ~= "function"
    or type(lib.Npc.GetAll) ~= "function" then
    return nil, "QuestieDB cannot enumerate nearby NPC levels and spawns."
  end
  local areaMap, areaError = questieAreaMap(lib)
  if type(areaMap) ~= "table" then
    return nil, areaError or "QuestieDB area-to-map data is unavailable."
  end
  local idsOK, ids = pcall(lib.Npc.GetAllIds)
  if not idsOK or type(ids) ~= "table" then
    return nil, "QuestieDB could not enumerate NPCs for objective danger levels: "
      .. tostring(ids)
  end

  local nearestByLocation = {}
  for _, rawID in ipairs(ids) do
    local id = tonumber(rawID)
    if number(id) and id > 0 and id == math.floor(id) then
      local infoOK, info = pcall(npcInfo, lib, id)
      if not infoOK then
        return nil, "QuestieDB could not read NPC #" .. tostring(id)
          .. " for objective danger levels: " .. tostring(info)
      end
      if isHostileToFaction(info, enemyFaction) then
        local matchingSpawns = {}
        for rawAreaID, rows in pairs(type(info.spawns) == "table" and info.spawns or {}) do
          local mapID = tonumber(areaMap[rawAreaID] or areaMap[tostring(rawAreaID)])
          local targets = targetsByMap[mapID]
          if targets then
            for _, spawn in pairs(type(rows) == "table" and rows or {}) do
              local x = type(spawn) == "table" and tonumber(spawn[1])
              local y = type(spawn) == "table" and tonumber(spawn[2])
              if number(x) and x >= 0 and x <= 100
                and number(y) and y >= 0 and y <= 100 then
                matchingSpawns[#matchingSpawns + 1] = {
                  x = x,
                  y = y,
                  targets = targets,
                }
              end
            end
          end
        end
        if #matchingSpawns > 0 then
          local levelsOK, levelsError = loadNPCLevels(lib, id, info)
          if not levelsOK then return nil, levelsError end
          local npcLevel = tonumber(info.maxLevel)
          if not number(npcLevel) or npcLevel <= 0 then
            npcLevel = tonumber(info.minLevel)
          end
          if number(npcLevel) and npcLevel > 0 then
            npcLevel = math.min(60, math.ceil(npcLevel))
          else
            npcLevel = nil
          end
          for _, spawn in ipairs(matchingSpawns) do
            for _, target in ipairs(spawn.targets) do
              local dx, dy = target.x - spawn.x, target.y - spawn.y
              local distance = dx * dx + dy * dy
              local best = nearestByLocation[target.index]
              if not best or distance < best.distance - 0.000001 then
                nearestByLocation[target.index] = {
                  distance = distance,
                  level = npcLevel,
                  unknownLevel = npcLevel == nil,
                }
              elseif math.abs(distance - best.distance) <= 0.000001 then
                if npcLevel == nil then
                  best.unknownLevel = true
                elseif not best.level or npcLevel > best.level then
                  best.level = npcLevel
                end
              end
            end
          end
        end
      end
    end
  end

  for _, target in ipairs(pending) do
    local nearest = nearestByLocation[target.index]
    local level = nearest and not nearest.unknownLevel and nearest.level
      or not nearest and 0 or nil
    enemyNPCLevelCache[target.key] = { level = level or false }
    levels[target.index] = level
  end
  return levels
end

-- Yards per map-percent along each map axis, from the world positions of the
-- map's corners. Maps are linear in world space, so one scale fits the map.
local function mapYardScale(mapID)
  local cached = mapYardScaleCache[mapID]
  if cached ~= nil then return cached or nil end
  local geometry = ToDo.WorldContext
  if type(geometry) ~= "table" or type(geometry.World) ~= "function" then return nil end
  local origin = geometry.World(mapID, 0, 0)
  local right = geometry.World(mapID, 1, 0)
  local down = geometry.World(mapID, 0, 1)
  local scale = false
  if type(origin) == "table" and type(right) == "table" and type(down) == "table"
    and origin.c == right.c and origin.c == down.c then
    local width = ToDo.WorldGeometry.Distance(origin, right)
    local height = ToDo.WorldGeometry.Distance(origin, down)
    if number(width) and width > 0 and number(height) and height > 0 then
      scale = { x = width / 100, y = height / 100 }
    end
  end
  mapYardScaleCache[mapID] = scale
  return scale or nil
end

-- NPC spawns explicitly marked hostile to the player faction, with known
-- levels on the requested maps. Built once per faction and map from the
-- static NPC catalog. Levels above any real creature's (QuestieDB records
-- "??" event bosses such as Season of Discovery's Alondrius as 9999) are
-- placeholders, not dangers.
local MAX_DANGER_NPC_LEVEL = 63

local function dangerSpawns(lib, enemyFaction, mapIDs)
  local byMap = dangerSpawnsByFaction[enemyFaction] or {}
  dangerSpawnsByFaction[enemyFaction] = byMap
  local missing, anyMissing = {}, false
  for mapID in pairs(mapIDs) do
    if byMap[mapID] == nil then missing[mapID], anyMissing = {}, true end
  end
  if not anyMissing then return byMap end
  if type(lib.Npc) ~= "table" or type(lib.Npc.GetAllIds) ~= "function"
    or type(lib.Npc.GetAll) ~= "function" then
    return nil, "QuestieDB cannot enumerate nearby NPC levels and spawns."
  end
  local areaMap, areaError = questieAreaMap(lib)
  if type(areaMap) ~= "table" then
    return nil, areaError or "QuestieDB area-to-map data is unavailable."
  end
  local idsOK, ids = pcall(lib.Npc.GetAllIds)
  if not idsOK or type(ids) ~= "table" then
    return nil, "QuestieDB could not enumerate NPCs for danger levels: " .. tostring(ids)
  end
  for _, rawID in ipairs(ids) do
    local id = tonumber(rawID)
    if number(id) and id > 0 and id == math.floor(id) then
      local infoOK, info = pcall(npcInfo, lib, id)
      if not infoOK then
        return nil, "QuestieDB could not read NPC #" .. tostring(id)
          .. " for danger levels: " .. tostring(info)
      end
      if isHostileToFaction(info, enemyFaction) then
        local level
        for rawAreaID, rows in pairs(type(info.spawns) == "table" and info.spawns or {}) do
          local mapID = tonumber(areaMap[rawAreaID] or areaMap[tostring(rawAreaID)])
          local spawns = missing[mapID]
          if spawns and type(rows) == "table" then
            if level == nil then
              local levelsOK, levelsError = loadNPCLevels(lib, id, info)
              if not levelsOK then return nil, levelsError end
              level = tonumber(info.maxLevel)
              if not number(level) or level <= 0 then level = tonumber(info.minLevel) end
              level = number(level) and level > 0 and level <= MAX_DANGER_NPC_LEVEL
                and math.min(60, math.ceil(level)) or false
            end
            if not level then break end
            for _, spawn in pairs(rows) do
              local x = type(spawn) == "table" and tonumber(spawn[1])
              local y = type(spawn) == "table" and tonumber(spawn[2])
              if number(x) and x >= 0 and x <= 100 and number(y) and y >= 0 and y <= 100 then
                spawns[#spawns + 1] = {
                  x = x, y = y, level = level, npcID = id,
                  name = info.name, elite = (tonumber(info.rank) or 0) > 0,
                }
              end
            end
          end
        end
      end
    end
  end
  for mapID, spawns in pairs(missing) do byMap[mapID] = spawns end
  return byMap
end

-- For each { mapID, x, y } location (0-100 map percent), the highest-level
-- NPC explicitly marked hostile to the player faction within radiusYards on
-- the same map, or false when none is in range.
function Q.EnemyDangerLevels(locations, faction, radiusYards)
  if type(locations) ~= "table" then
    return nil, "Locations are unavailable for the danger-level lookup."
  end
  local enemyFaction = faction == "Alliance" and "H"
    or faction == "Horde" and "A"
  if not enemyFaction then
    return nil, "The player's faction is unavailable for the danger-level lookup."
  end
  radiusYards = tonumber(radiusYards)
  if not number(radiusYards) or radiusYards <= 0 then
    return nil, "The danger radius must be a positive number of yards."
  end
  local results, pending, mapIDs = {}, {}, {}
  for index, location in ipairs(locations) do
    local mapID = type(location) == "table" and tonumber(location.mapID)
    local x = type(location) == "table" and tonumber(location.x)
    local y = type(location) == "table" and tonumber(location.y)
    if number(mapID) and mapID > 0 and number(x) and x >= 0 and x <= 100
      and number(y) and y >= 0 and y <= 100 then
      local key = string.format("%s:%d:%.4f:%.4f:%g", enemyFaction, mapID, x, y, radiusYards)
      local cached = dangerLevelCache[key]
      if cached ~= nil then
        results[index] = cached
      else
        pending[#pending + 1] = { index = index, mapID = mapID, x = x, y = y, key = key }
        mapIDs[mapID] = true
      end
    end
  end
  if #pending == 0 then return results end
  local lib, libError = questieDB()
  if not lib then return nil, libError end
  local byMap, spawnError = dangerSpawns(lib, enemyFaction, mapIDs)
  if not byMap then return nil, spawnError end
  local radiusSquared = radiusYards * radiusYards
  for _, target in ipairs(pending) do
    local scale = mapYardScale(target.mapID)
    local best = false
    if scale then
      for _, spawn in ipairs(byMap[target.mapID] or {}) do
        local dx = (spawn.x - target.x) * scale.x
        local dy = (spawn.y - target.y) * scale.y
        local distanceSquared = dx * dx + dy * dy
        if distanceSquared <= radiusSquared and (not best or spawn.level > best.level
          or spawn.level == best.level and distanceSquared < best.distanceSquared) then
          best = {
            level = spawn.level, npcID = spawn.npcID, name = spawn.name,
            elite = spawn.elite, distanceSquared = distanceSquared,
          }
        end
      end
      if best then best.distance = math.sqrt(best.distanceSquared) end
      dangerLevelCache[target.key] = best
    end
    results[target.index] = scale and best or nil
  end
  return results
end

function Q.NearestEnemyNPCSpawns(locations, faction)
  if type(locations) ~= "table" then
    return nil, "The player locations are unavailable for nearby NPC lookup."
  end
  local enemyFaction = faction == "Alliance" and "H"
    or faction == "Horde" and "A"
  if not enemyFaction then
    return nil, "The player's faction is unavailable for nearby NPC lookup."
  end

  local pending, targetsByMap, candidatesByLocation = {}, {}, {}
  local results = {}
  for index, location in ipairs(locations) do
    local mapID = type(location) == "table" and tonumber(location.mapID)
    local x = type(location) == "table" and tonumber(location.x)
    local y = type(location) == "table" and tonumber(location.y)
    if number(mapID) and mapID > 0 and number(x) and x >= 0 and x <= 100
      and number(y) and y >= 0 and y <= 100 then
      local key = table.concat({
        tostring(mapID), string.format("%.6f", x), string.format("%.6f", y), faction,
      }, ":")
      local cached = enemyNPCSpawnCache[key]
      if cached then
        results[index] = cached
      else
        local target = { index = index, mapID = mapID, x = x, y = y, key = key }
        pending[#pending + 1] = target
        targetsByMap[mapID] = targetsByMap[mapID] or {}
        targetsByMap[mapID][#targetsByMap[mapID] + 1] = target
        candidatesByLocation[index] = {}
      end
    else
      results[index] = {}
    end
  end
  if #pending == 0 then return results end

  local lib, libError = questieDB()
  if not lib then return nil, libError end
  if type(lib.Npc) ~= "table" or type(lib.Npc.GetAllIds) ~= "function"
    or type(lib.Npc.GetAll) ~= "function" then
    return nil, "QuestieDB cannot enumerate nearby NPC spawns."
  end
  local areaMap, areaError = questieAreaMap(lib)
  if type(areaMap) ~= "table" then
    return nil, areaError or "QuestieDB area-to-map data is unavailable."
  end
  local idsOK, ids = pcall(lib.Npc.GetAllIds)
  if not idsOK or type(ids) ~= "table" then
    return nil, "QuestieDB could not enumerate NPCs for XP grinding: "
      .. tostring(ids)
  end

  for _, rawID in ipairs(ids) do
    local id = tonumber(rawID)
    if number(id) and id > 0 and id == math.floor(id) then
      local infoOK, info = pcall(npcInfo, lib, id)
      if not infoOK then
        return nil, "QuestieDB could not read NPC #" .. tostring(id)
          .. " for XP grinding: " .. tostring(info)
      end
      if isHostileToFaction(info, enemyFaction) then
        local matchingSpawns = {}
        for rawAreaID, rows in pairs(type(info.spawns) == "table" and info.spawns or {}) do
          local mapID = tonumber(areaMap[rawAreaID] or areaMap[tostring(rawAreaID)])
          local targets = targetsByMap[mapID]
          if targets then
            for _, spawn in pairs(type(rows) == "table" and rows or {}) do
              local x = type(spawn) == "table" and tonumber(spawn[1])
              local y = type(spawn) == "table" and tonumber(spawn[2])
              if number(x) and x >= 0 and x <= 100
                and number(y) and y >= 0 and y <= 100 then
                matchingSpawns[#matchingSpawns + 1] = {
                  mapID = mapID,
                  x = x,
                  y = y,
                  targets = targets,
                }
              end
            end
          end
        end
        if #matchingSpawns > 0 then
          local levelsOK, levelsError = loadNPCLevels(lib, id, info)
          if not levelsOK then return nil, levelsError end
          for _, spawn in ipairs(matchingSpawns) do
            for _, target in ipairs(spawn.targets) do
              local dx, dy = target.x - spawn.x, target.y - spawn.y
              local candidates = candidatesByLocation[target.index]
              candidates[#candidates + 1] = {
                npcID = id,
                name = type(info.name) == "string" and info.name ~= ""
                  and info.name or ("NPC #" .. tostring(id)),
                minLevel = info.minLevel,
                maxLevel = info.maxLevel,
                mapID = spawn.mapID,
                x = spawn.x,
                y = spawn.y,
                distanceSquared = dx * dx + dy * dy,
              }
            end
          end
        end
      end
    end
  end

  for _, target in ipairs(pending) do
    local candidates = candidatesByLocation[target.index] or {}
    table.sort(candidates, function(left, right)
      if left.distanceSquared ~= right.distanceSquared then
        return left.distanceSquared < right.distanceSquared
      end
      if left.npcID ~= right.npcID then return left.npcID < right.npcID end
      if left.x ~= right.x then return left.x < right.x end
      return left.y < right.y
    end)

    local unique, seen = {}, {}
    for _, candidate in ipairs(candidates) do
      local key = table.concat({
        tostring(candidate.npcID),
        string.format("%.6f", candidate.x),
        string.format("%.6f", candidate.y),
      }, ":")
      if not seen[key] then
        seen[key] = true
        unique[#unique + 1] = candidate
      end
    end
    enemyNPCSpawnCache[target.key] = unique
    results[target.index] = unique
  end
  return results
end

Q.NearbyEnemyLocations = function(point, state)
  if type(state) ~= "table" then
    return nil, "A character snapshot is required to locate nearby enemies."
  end
  local mapID = type(point) == "table"
    and (tonumber(point.zone) or tonumber(point.mapID))
  local x = type(point) == "table" and tonumber(point.mx or point.mapX)
  local y = type(point) == "table" and tonumber(point.my or point.mapY)
  if mapID and mapID > 0 and x and y then
    if x > 1 then x = x / 100 end
    if y > 1 then y = y / 100 end
  end
  if not (mapID and mapID > 0 and x and y
      and x >= 0 and x <= 1 and y >= 0 and y <= 1) then
    local position = type(state) == "table" and state.position
    mapID = type(position) == "table" and tonumber(position.mapID)
    x = type(position) == "table" and tonumber(position.x)
    y = type(position) == "table" and tonumber(position.y)
    if x and x > 1 then x = x / 100 end
    if y and y > 1 then y = y / 100 end
  end
  if not (mapID and mapID > 0 and x and y
      and x >= 0 and x <= 1 and y >= 0 and y <= 1) then
    return nil, "The current map-local position is unavailable for XP grinding."
  end
  local ok, candidates, reason = pcall(Q.NearestEnemyNPCSpawns,
    { { mapID = mapID, x = x * 100, y = y * 100 } }, state.faction)
  if not ok then
    return nil, "Questie nearby enemy lookup failed: " .. tostring(candidates)
  end
  if type(candidates) ~= "table" or type(candidates[1]) ~= "table" then
    return nil, tostring(reason or "Questie returned an invalid nearby enemy list.")
  end
  local resolved = {}
  for _, target in ipairs(candidates[1]) do
    local candidate = {}
    for key, value in pairs(target) do candidate[key] = value end
    candidate.point, candidate.locationError = worldPoint(
      target.mapID, target.x / 100, target.y / 100, target.name)
    resolved[#resolved + 1] = candidate
  end
  return resolved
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
  local enemyFaction
  if not itemID then
    local game = wow()
    if type(game.UnitFactionGroup) == "function" then
      local factionOK, playerFaction = pcall(game.UnitFactionGroup, "player")
      if factionOK then
        enemyFaction = playerFaction == "Alliance" and "H"
          or playerFaction == "Horde" and "A"
      end
    end
    if not enemyFaction then
      return nil, "The player's faction is unavailable; mob XP requires a confirmed hostile target."
    end
  end
  local getDropRate
  if itemID then
    local database = ToDo.QuestieData.Database()
    getDropRate = type(database) == "table" and database.GetItemDroprate or nil
  end

  local targets, seen = {}, {}
  local missingLevels, missingRates, excludedTargets = 0, 0, 0
  for _, rawID in pairs(npcIDs) do
    local id = tonumber(rawID)
    if number(id) and id > 0 and id == math.floor(id) and not seen[id] then
      seen[id] = true
      local info = npcInfo(lib, id)
      if itemID and not info then
        info = { id = id }
        npcCache[id] = info
      end
      -- "Credit" NPC rows are quest-location markers, not creatures to fight.
      if not itemID and not isHostileObjectiveTarget(info, enemyFaction) then
        excludedTargets = excludedTargets + 1
      else
        loadNPCLevels(lib, id, info)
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
              target.dropRatePercent = tonumber(dropData[1])
              target.dropRateSource = dropData[2]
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
  end
  if #targets == 0 then
    if not itemID and excludedTargets > 0 then
      return {}, NO_CONFIRMED_HOSTILE_TARGETS
    end
    return nil, "QuestieDB has no valid mob records for this objective."
  end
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
  if excludedTargets > 0 then
    warnings[#warnings + 1] = string.format(
      "Excluded %d non-hostile or placeholder target%s from the combat XP estimate.",
      excludedTargets, excludedTargets == 1 and "" or "s")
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

-- Returns the dungeon's entrances plus its ZoneDB id and name.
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
  local dungeonID = areaID
  if type(dungeon) ~= "table" then
    dungeon = nil
    for candidateID, candidate in pairs(dungeons) do
      for _, relatedAreaID in ipairs(
          type(candidate) == "table" and type(candidate[2]) == "table" and candidate[2] or {}) do
        if tonumber(relatedAreaID) == areaID then
          dungeon, dungeonID = candidate, tonumber(candidateID) or candidateID
          break
        end
      end
      if dungeon then break end
    end
  end
  if type(dungeon) ~= "table" then return {} end
  return type(dungeon[4]) == "table" and dungeon[4] or {}, dungeonID,
    type(dungeon[1]) == "string" and dungeon[1] or nil
end

-- QuestieDB area IDs and OneForAll instance IDs differ; the dungeon name is
-- their shared identity, so both sources yield one entry stop per dungeon.
local function dungeonNameIdentity(name)
  return type(name) == "string" and name:lower():gsub("^the ", "") or nil
end

local function oneForAllDungeonKey(dungeonName)
  local oneForAll = port("oneForAll")
  local dungeons = type(oneForAll) == "table" and oneForAll.DUNGEONS
  local identity = dungeonNameIdentity(dungeonName)
  if not identity or type(dungeons) ~= "table" then return nil end
  for _, dungeon in ipairs(dungeons) do
    if type(dungeon) == "table" and dungeon.key
      and dungeonNameIdentity(dungeon.name) == identity then
      return tostring(dungeon.key)
    end
  end
end

local function markDungeonEntrance(point, dungeonID, dungeonName)
  point.questieDungeonEntrance = true
  point.questieDungeonID = dungeonID
  point.questieDungeonName = dungeonName
  point.dungeonKey = oneForAllDungeonKey(dungeonName)
  return point
end

-- ZoneDB entrances are { areaID, x, y }; the area must map to a UI map.
local function dungeonEntrancePoint(areaMap, entrance, name)
  if type(entrance) ~= "table" then return nil end
  local areaID, x, y = tonumber(entrance[1]), tonumber(entrance[2]), tonumber(entrance[3])
  local mapID = areaID and tonumber(areaMap[areaID] or areaMap[tostring(areaID)])
  if not number(mapID) or not number(x) or not number(y)
    or x < 0 or x > 100 or y < 0 or y > 100 then
    return nil
  end
  return worldPoint(mapID, x / 100, y / 100, name)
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
          local entrances, dungeonID, dungeonName =
            dungeonLocations(lib, areaID, cachedDungeons)
          for _, entrance in ipairs(entrances) do
            local point = dungeonEntrancePoint(areaMap, entrance, info.name)
            if point then
              markDungeonEntrance(point, dungeonID, dungeonName)
              point.targetName = info.name
              point.recordID = info.id
              point.locationEntityType = "npc"
              local key = pointKey(point)
              if not seen[key] then
                seen[key] = true
                points[#points + 1] = point
              end
              usedDungeonEntrance = true
            end
          end
        elseif number(mapID) and mapID > 0
          and number(x) and number(y) and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
          local point = worldPoint(mapID, x / 100, y / 100, info.name)
          if point then
            if type(info.name) == "string" and info.name ~= "" then
              point.targetName = info.name
            end
            point.locationEntityType = "npc"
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
      local previous = result[key] or {}
      result[key] = {
        key = key, name = name or previous.name or key,
        skill = number(skill) and skill or previous.skill,
        maxSkill = number(maxSkill) and maxSkill or previous.maxSkill,
        skillLine = number(skillLine) and skillLine or previous.skillLine,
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

local function collectTrainerNPCs(lib, progress)
  if trainerCache then return trainerCache end
  local ids = lib.Npc.GetAllIds()
  if type(ids) ~= "table" then return nil, "QuestieDB could not enumerate NPCs." end
  local npcFlags = lib.Enum and lib.Enum.npcFlags
  local trainerMask = npcFlags and npcFlags.TRAINER or 16
  local rows = {}
  for index, id in ipairs(ids) do
    local npc = npcInfo(lib, id)
    if npc and (hasFlag(npc.flags, trainerMask) or hasTrainerTitle(npc.title)) then
      rows[#rows + 1] = npc
    end
    if progress and index % 500 == 0 then
      progress(string.format("Searching QuestieDB trainer NPCs (%d/%d)...", index, #ids))
    end
  end
  trainerCache = rows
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
      point.locationEntityType = "enemy"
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
    point.locationEntityType = "npc"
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
            local entrances, dungeonID, dungeonName = dungeonLocations(lib, areaID)
            for _, entrance in ipairs(entrances) do
              local before = #points
              if type(entrance) == "table"
                and addPoint(entrance[1], entrance[2], entrance[3], npcID, name) then
                usedDungeonEntrance = true
                if #points > before then
                  markDungeonEntrance(points[#points], dungeonID, dungeonName)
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

-- OneForAll lists these under a dungeon, but its notes place their objectives
-- outside the instance (confirmed in game), so they need no entry.
local OUTSIDE_INSTANCE_QUESTS = {
  [167] = true, -- Oh Brother. . .: Foreman Thistlenettle is in the tunnel outside.
  [168] = true, -- Collecting Memories: the miners walk the side tunnel outside.
}

local function questDungeonEntrancePoints(_, questID)
  if OUTSIDE_INSTANCE_QUESTS[tonumber(questID)] then
    return {}, "OneForAll notes this quest's objectives are outside the instance."
  end
  local oneForAll = port("oneForAll")
  local dungeons = type(oneForAll) == "table" and oneForAll.DUNGEONS
  if type(dungeons) ~= "table" then
    return {}, "OneForAll dungeon quest data is unavailable."
  end
  if type(ToDo.WorldContext) ~= "table"
    or type(ToDo.WorldContext.World) ~= "function" then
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
        local point = ToDo.WorldContext.World(mapID, x / 100, y / 100, dungeon.name)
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

local function trackerObjective(questID, objectiveIndex)
  local loader = port("questie")
  if type(loader) ~= "table" or type(loader.ImportModule) ~= "function" then
    return nil, "Questie's tracker data is unavailable."
  end
  local trackerData = loader:ImportModule("TrackerData")
  if type(trackerData) ~= "table" then
    return nil, "Questie's tracker data is unavailable."
  end
  local quest = type(trackerData.GetQuest) == "function" and trackerData.GetQuest(questID)
  if type(quest) ~= "table" and type(trackerData.RefreshQuest) == "function" then
    quest = trackerData.RefreshQuest(questID)
  end
  if type(quest) ~= "table" or type(quest.Objectives) ~= "table" then
    return nil, "Questie's tracker has no current objective data for this quest."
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
    return nil, "Questie's tracker has no objective at the matching quest-log index."
  end
  return objective, nil, quest
end

local function trackerObjectivePoints(api, questID, objectiveIndex, label)
  if type(ToDo.WorldContext) ~= "table"
    or type(ToDo.WorldContext.World) ~= "function" then
    return {}, "ToDo Tracker cannot convert Questie tracker locations."
  end
  local loader = port("questie")
  local objective, objectiveError, quest =
    trackerObjective(questID, objectiveIndex)
  if type(objective) ~= "table" then return {}, objectiveError end
  if objective.Completed == true then
    return {}, "Questie's tracker reports this objective as complete."
  end

  local enrichment = type(objective.enrichment) == "table" and objective.enrichment or objective
  local spawnList = enrichment.spawnList or objective.spawnList
  if type(spawnList) ~= "table" then spawnList = {} end
  local zoneDB = ToDo.QuestieData.ZoneDB()
  if type(zoneDB) ~= "table" or type(zoneDB.GetUiMapIdByAreaId) ~= "function" then
    return {}, "QuestieDB area-to-map conversion is unavailable."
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
      local targetName = type(name) == "string" and name ~= "" and name or nil
      local point = worldPoint(mapID, x / 100, y / 100, targetName or label)
      if point then
        if targetName then point.targetName = targetName end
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

local function collectAuctioneerPoints(lib, areaMap, progress)
  if auctioneerPointCacheBuilt then return auctioneerPointCache or {} end
  if type(ToDo.WorldContext) ~= "table"
    or type(ToDo.WorldContext.World) ~= "function" then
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
  return "Item #" .. tostring(itemID)
end

-- cmangos ITEM_FLAG_MULTI_DROP (party loot). QuestieDB sets it on quest-specific
-- drops such as Ryedol's Lucky Pick that only drop while the quest is active.
local MULTI_DROP_FLAG = 0x800
local GEAR_CLASSES = { [2] = true, [4] = true }

local function itemRecord(lib, itemID)
  if lib and lib.Item and type(lib.Item.GetAll) == "function" then
    local packed = lib.Item.GetAll(itemID, { "class", "flags", "vendors",
      "npcDrops", "objectDrops", "itemDrops", "subClass" })
    if type(packed) == "table" then return packed end
  end
  return {}
end

local function hasEntries(value)
  return type(value) == "table" and next(value) ~= nil
end

local TRADE_CLASSES = { [5] = true, [7] = true }
-- Looted only from objects, and not a trade good/reagent (ore, cloth, herbs,
-- clams). QuestieDB often mislabels these quest objects' loot as consumables.
local function objectLootOnly(record)
  return hasEntries(record[5]) and not hasEntries(record[3])
    and not hasEntries(record[4]) and not hasEntries(record[6])
    and not TRADE_CLASSES[tonumber(record[1])]
end

-- Quest drops that cannot be collected before the quest: party-loot drops and
-- dropped weapons/armor (quest-bound or bind-on-pickup; crafted objective gear
-- has no drop source). Object-only sources are classified by item class and
-- quest flags below, since ordinary items can be collected from them beforehand.
local function questOnlyDrop(record)
  if hasEntries(record[3]) then return false end
  if hasFlag(record[2], MULTI_DROP_FLAG) then return true end
  return GEAR_CLASSES[tonumber(record[1])] == true
    and (hasEntries(record[4]) or hasEntries(record[5]))
end

local function itemCanBePrecollected(lib, itemID)
  local record = itemRecord(lib, itemID)
  if questOnlyDrop(record) then return false end
  local itemClass, flags = record[1], record[2]
  local enum = lib and lib.Enum
  local questClass = enum and enum.itemClasses and enum.itemClasses.QUEST or 12
  local itemFlags = enum and enum.itemFlags
  local questFlag = type(itemFlags) == "table"
    and (itemFlags.QUEST_ITEM or itemFlags.QuestItem)
  if hasFlag(flags, questFlag) then return false end
  if number(tonumber(itemClass)) then
    return tonumber(itemClass) ~= tonumber(questClass)
  end
  if number(flags) and number(questFlag) then return true end
  return false
end

local function itemAuctionable(lib, itemID)
  local record = itemRecord(lib, itemID)
  if questOnlyDrop(record) or objectLootOnly(record) then return false, true end
  local itemClass, flags = record[1], record[2]
  local enum = lib and lib.Enum
  local questClass = enum and enum.itemClasses and enum.itemClasses.QUEST or 12
  if tonumber(itemClass) == tonumber(questClass) then return false, true end
  local itemFlags = enum and enum.itemFlags
  local questFlag = type(itemFlags) == "table"
    and (itemFlags.QUEST_ITEM or itemFlags.QuestItem)
  local noAuctionFlag = type(itemFlags) == "table"
    and (itemFlags.NO_AUCTION or itemFlags.NoAuction)
  if hasFlag(flags, questFlag) or hasFlag(flags, noAuctionFlag) then return false, true end
  return true, true
end

local function itemVendorPoints(lib, areaMap, itemID)
  local points, seen = {}, {}
  if type(lib.Item.GetAll) ~= "function" then return points end
  local packed = lib.Item.GetAll(itemID, { "vendors" })
  local vendors = type(packed) == "table" and packed[1]
  if type(vendors) ~= "table" then return points end
  for _, vendorID in ipairs(vendors) do
    local npc = npcInfo(lib, vendorID)
    for _, point in ipairs(npc and npcPoints(lib, areaMap, npc) or {}) do
      point.vendorNPCID = tonumber(vendorID)
      local key = pointKey(point) .. ":" .. tostring(point.vendorNPCID)
      if not seen[key] then
        seen[key] = true
        points[#points + 1] = point
      end
    end
  end
  return points
end

local function copyDefinition(value)
  if type(value) ~= "table" then return value end
  local copy = {}
  for key, field in pairs(value) do
    copy[key] = type(field) == "table" and copyDefinition(field) or field
  end
  return copy
end

-- Generic random-loot containers drop an item only by chance (QuestieDB lists
-- thousands of items for Solid Chest), so they are never an item objective
-- source. Quest-specific chests that always hold their item are kept.
local RANDOM_LOOT_CHEST_NAMES = {
  ["Solid Chest"] = true,
  ["Large Solid Chest"] = true,
  ["Battered Chest"] = true,
  ["Large Battered Chest"] = true,
  ["Tattered Chest"] = true,
  ["Dented Chest"] = true,
  ["Large Iron Bound Chest"] = true,
  ["Mithril Bound Chest"] = true,
  ["Large Mithril Bound Chest"] = true,
  ["Large Darkwood Chest"] = true,
  ["Old Treasure Chest"] = true,
  ["Arena Treasure Chest"] = true,
  ["Alliance Chest"] = true,
  ["Horde Chest"] = true,
  ["Fel Iron Chest"] = true,
  ["Heavy Fel Iron Chest"] = true,
  ["Solid Fel Iron Chest"] = true,
  ["Adamantite Bound Chest"] = true,
  ["Felsteel Chest"] = true,
}

function ToDo.QuestieSources.IsRandomLootChestName(name)
  return RANDOM_LOOT_CHEST_NAMES[name] == true
end

local function isRandomLootChest(lib, objectID)
  local ok, values = pcall(lib.Object.GetAll, objectID, { "name" })
  return ok and type(values) == "table"
    and RANDOM_LOOT_CHEST_NAMES[values[1]] == true
end

local function itemDropSources(lib, itemID, areaMap)
  local world = ToDo.WorldContext and ToDo.WorldContext.World
  if world ~= itemDropWorld then
    itemDropCache, itemDropWorld = {}, world
  end
  local cached = itemDropCache[itemID]
  if cached then return copyDefinition(cached) end
  local failuresBefore = definitionFailures
  local complete = true
  local result = {
    questieMobDropPoints = {},
    questieMobDropNames = {},
    questieMobDropIDs = {},
    questieMobDropDetails = {},
    questieMobDropKnown = false,
    questieMobDropUsesDungeonEntrance = false,
    questieObjectDropPoints = {},
    questieObjectDropNames = {},
    questieObjectDropIDs = {},
    questieObjectDropKnown = false,
    questieObjectDropUsesDungeonEntrance = false,
    details = {},
    fallbackDetails = { auctionHouse = {}, farming = {}, crafting = {}, vendor = {} },
  }
  if not number(itemID) then return result end
  local questieDropSeen = {}
  local questieDropNameSeen = {}
  local questieDropIDSeen = {}
  local function addDetail(category, text)
    result.fallbackDetails[category][#result.fallbackDetails[category] + 1] = text
  end
  if lib and type(lib.Item.GetAll) == "function" then
    local itemFields = lib.Item.GetAll(itemID, { "npcDrops", "objectDrops" })
    if type(itemFields) ~= "table" then complete = false end
    local npcDrops = type(itemFields) == "table" and itemFields[1]
    local objectDrops = type(itemFields) == "table" and itemFields[2]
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
        if not npc then complete = false end
        if npc then
          local levelsOK = loadNPCLevels(lib, numericNPCID, npc)
          if not levelsOK then complete = false end
          if type(npc.name) == "string" and npc.name ~= "" then
            result.questieMobDropDetails[#result.questieMobDropDetails + 1] = {
              npcID = numericNPCID,
              name = npc.name,
              minLevel = npc.minLevel,
              maxLevel = npc.maxLevel,
              rank = npc.rank,
            }
          end
        end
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
            point.locationEntityType = "enemy"
            point.locationSource = "QuestieDB"
            -- Display-only: recordID would change XP projection target matching.
            point.dropNPCID = numericNPCID
            addUniquePoint(result.questieMobDropPoints, questieDropSeen, point)
          end
        end
      end
      end
      local objectSeen = {}
      local canReadObject = type(lib.Object) == "table"
        and type(lib.Object.GetAll) == "function"
      for _, objectID in pairs(type(objectDrops) == "table" and objectDrops or {}) do
        local numericObjectID = tonumber(objectID)
        if number(numericObjectID) and numericObjectID > 0
          and numericObjectID == math.floor(numericObjectID)
          and not objectSeen[numericObjectID] then
          objectSeen[numericObjectID] = true
          if not (canReadObject and isRandomLootChest(lib, numericObjectID)) then
            result.questieObjectDropIDs[#result.questieObjectDropIDs + 1] = numericObjectID
          end
        end
      end
      table.sort(result.questieObjectDropIDs)
      result.questieObjectDropKnown = #result.questieObjectDropIDs > 0
      if result.questieObjectDropKnown
        and (type(lib.Object) ~= "table" or type(lib.Object.GetAll) ~= "function") then
        complete = false
      end
      if result.questieObjectDropKnown and type(questEntityPoints) == "function" then
        local names = lib.Item.GetAll(itemID, { "name" })
        local label = type(names) == "table" and names[1]
        if type(label) ~= "string" then
          complete = false
          label = itemName(lib, itemID)
        end
        local objectPoints, _, objectNames, usedDungeonEntrance =
          questEntityPoints("object", result.questieObjectDropIDs, label)
        result.questieObjectDropUsesDungeonEntrance = usedDungeonEntrance == true
        local objectPointSeen = {}
        for _, point in ipairs(objectPoints or {}) do
          point.locationSource = "QuestieDB"
          addUniquePoint(result.questieObjectDropPoints, objectPointSeen, point)
        end
        for _, name in ipairs(objectNames or {}) do
          if type(name) == "string" and name ~= "" then
            result.questieObjectDropNames[#result.questieObjectDropNames + 1] = name
          end
        end
        table.sort(result.questieObjectDropNames)
      end
  end
  table.sort(result.questieMobDropNames)
  table.sort(result.questieMobDropIDs)
  table.sort(result.questieMobDropDetails, function(left, right)
    return left.npcID < right.npcID
  end)
  if lib and areaMap and type(world) == "function" and complete
    and definitionFailures == failuresBefore then
    itemDropCache[itemID] = copyDefinition(result)
  end
  return result
end

-- Mining skill needed to gather each ore node. Questie lists these nodes as
-- object drops; they become gathering locations only when the character's
-- Mining skill can open them.
local MINING_NODE_SKILL = {
  ["Copper Vein"] = 1, ["Tin Vein"] = 65, ["Incendicite Mineral Vein"] = 65,
  ["Silver Vein"] = 75, ["Lesser Bloodstone Deposit"] = 75, ["Iron Deposit"] = 125,
  ["Indurium Mineral Vein"] = 150, ["Gold Vein"] = 155, ["Mithril Deposit"] = 175,
  ["Truesilver Deposit"] = 230, ["Dark Iron Deposit"] = 230,
  ["Small Thorium Vein"] = 245, ["Rich Thorium Vein"] = 275,
}

local function miningNodeSkill(name)
  if type(name) ~= "string" then return nil end
  return MINING_NODE_SKILL[name:gsub("^Ooze Covered ", "")]
end

local function characterProfessionSkill(key)
  local catalog = ToDo.RecipeCatalog
  local professions = type(catalog) == "table" and catalog.CharacterProfessions()
  local states = currentProfessionStates(professions and { professions = professions } or nil)
  local state = states[key]
  return state and state.skill
end

local stationPointCache = {}
local function craftStationPoints(lib, tools)
  local points, seen = {}, {}
  for _, tool in ipairs(tools or {}) do
    local cached = stationPointCache[tool]
    if not cached then
      local ids = type(lib) == "table" and type(lib.Object) == "table"
        and type(lib.Object.IdsByName) == "function" and lib.Object.IdsByName(tool) or {}
      cached = {}
      local found = #ids > 0 and questEntityPoints("object", ids, tool) or {}
      for _, point in ipairs(found) do
        if point.questieDungeonEntrance ~= true then
          point.locationSource = "QuestieDB crafting station"
          cached[#cached + 1] = point
        end
      end
      stationPointCache[tool] = cached
    end
    for _, point in ipairs(cached) do addUniquePoint(points, seen, point) end
  end
  return points
end

local function itemObjectiveSources(_, itemID, progress, categories)
  itemID = tonumber(itemID)
  local lib = questieDB()
  local areaMap = lib and questieAreaMap(lib)
  local result = itemDropSources(lib, itemID, areaMap)
  result.points, result.auctionHousePoints = {}, {}
  result.farmingPoints, result.gatheringPoints, result.farmingMobIDs = {}, {}, {}
  result.vendorPoints = {}
  result.crafts = {}
  result.precollectable = false
  if not number(itemID) then return result end
  result.precollectable = itemCanBePrecollected(lib, itemID)
  local selectedCategories = {
    auctionHouse = false, farming = false, crafting = false, vendor = false,
  }
  if type(categories) == "table" then
    for _, category in ipairs(categories) do
      if selectedCategories[category] ~= nil then selectedCategories[category] = true end
    end
  else
    for category in pairs(selectedCategories) do selectedCategories[category] = true end
  end
  if selectedCategories.vendor then
    result.vendorPoints = lib and areaMap and itemVendorPoints(lib, areaMap, itemID) or {}
  end
  local vendorNames, vendorNameSeen = {}, {}
  for _, point in ipairs(result.vendorPoints) do
    point.locationSource = "QuestieDB vendor"
    local name = point.targetName
    if type(name) == "string" and not vendorNameSeen[name] then
      vendorNameSeen[name] = true
      vendorNames[#vendorNames + 1] = name
    end
  end
  table.sort(vendorNames)
  if #vendorNames > 0 then
    result.fallbackDetails.vendor = {
      "Vendor: buy it from " .. table.concat(vendorNames, ", ") .. ".",
    }
  end
  local pointSeen, farmingMobIDSeen = {}, {}
  local categorySeen = { auctionHouse = {}, farming = {} }
  local function addPoint(category, point)
    local points = category == "auctionHouse" and result.auctionHousePoints
      or result.farmingPoints
    addUniquePoint(points, categorySeen[category], point)
    addUniquePoint(result.points, pointSeen, point)
  end
  local function addDetail(category, text)
    local details = result.fallbackDetails[category]
    details[#details + 1] = text
  end
  if selectedCategories.auctionHouse then
    if not itemAuctionable(lib, itemID) then
      addDetail("auctionHouse",
        "QuestieDB item/drop data marks this item as non-auctionable.")
    else
      if lib and areaMap then
        local points = collectAuctioneerPoints(lib, areaMap, progress)
        for _, point in ipairs(points) do addPoint("auctionHouse", point) end
        if #points > 0 then
          addDetail("auctionHouse",
            "Auction House: assume the finished item or missing materials can be bought if listed.")
        else
          addDetail("auctionHouse",
            "This item is treated as auctionable, but QuestieDB has no friendly Auction House coordinates.")
        end
      else
        addDetail("auctionHouse",
          "This item is treated as auctionable, but QuestieDB location data is unavailable for routing to an Auction House.")
      end
    end
  end

  if selectedCategories.farming then
    for _, point in ipairs(result.questieMobDropPoints) do
      addPoint("farming", point)
    end
    local miningSkill, gatherSeen, skippedNodes = nil, {}, {}
    for _, point in ipairs(result.questieObjectDropPoints) do
      local required = miningNodeSkill(point.targetName)
      if required then
        miningSkill = miningSkill or characterProfessionSkill("Mining") or -1
        if miningSkill >= required then
          addUniquePoint(result.gatheringPoints, gatherSeen, point)
          addUniquePoint(result.points, pointSeen, point)
        else
          skippedNodes[point.targetName] = required
        end
      end
    end
    if #result.gatheringPoints > 0 then
      addDetail("farming", "Mining: gather it from ore nodes your Mining skill can open.")
    end
    local skippedNames = {}
    for name, required in pairs(skippedNodes) do
      skippedNames[#skippedNames + 1] = string.format("%s (Mining %d)", name, required)
    end
    table.sort(skippedNames)
    if #skippedNames > 0 then
      addDetail("farming", "Mining nodes skipped for skill: "
        .. table.concat(skippedNames, ", ") .. ".")
    end
    local oneForAll = port("oneForAll")
    local reagentSources = type(oneForAll) == "table" and oneForAll.REAGENT_SOURCES
    local reagentMobs = type(oneForAll) == "table" and oneForAll.REAGENT_MOBS
    local reagent = type(reagentSources) == "table" and reagentSources[itemID]
    local dropIDs = type(reagent) == "table" and reagent.d
    if type(dropIDs) == "table" and #dropIDs > 0 then
      if type(ToDo.WorldContext) == "table"
        and type(ToDo.WorldContext.World) == "function" then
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
            point.locationEntityType = "enemy"
            point.locationSource = "OneForAll"
            if type(mob[1]) == "string" then point.targetName = mob[1] end
            addPoint("farming", point)
          elseif lib and areaMap then
            local info = npcInfo(lib, npcID)
            for _, fallbackPoint in ipairs(npcPoints(lib, areaMap, info, true)) do
              fallbackPoint.recordID = numericNPCID
              fallbackPoint.locationEntityType = "enemy"
              fallbackPoint.locationSource = "OneForAll + QuestieDB"
              addPoint("farming", fallbackPoint)
            end
          end
          if progress and index % 20 == 0 then
            progress(string.format("Resolving known drop locations (%d/%d)...", index, #dropIDs))
          end
        end
      end
    end
  end

  if selectedCategories.crafting then
    local catalog = ToDo.RecipeCatalog
    local recipes = type(catalog) == "table" and catalog.RecipesForItem(itemID) or {}
    for _, entry in ipairs(recipes) do
      local recipe = entry.recipe
      local reagentNames = {}
      for _, reagent in ipairs(recipe.reagents) do
        reagentNames[#reagentNames + 1] = string.format("%s x%d",
          itemName(lib, reagent.itemID), reagent.count)
      end
      local station = #recipe.tools > 0
        and (" at a " .. table.concat(recipe.tools, " or ")) or ""
      if entry.learned then
        local stationPoints = #recipe.tools > 0 and craftStationPoints(lib, recipe.tools) or nil
        if stationPoints and #stationPoints == 0 then
          addDetail("crafting", string.format(
            "Crafting option: %s needs a %s, but QuestieDB has no location for one.",
            tostring(recipe.name), table.concat(recipe.tools, " or ")))
        else
          result.crafts[#result.crafts + 1] = { recipe = recipe, stationPoints = stationPoints }
          addDetail("crafting", string.format("Crafting option: %s (%s) from %s%s.",
            tostring(recipe.name), tostring(recipe.professionName or "profession"),
            table.concat(reagentNames, ", "), station))
        end
      else
        addDetail("crafting", string.format(
          "Crafting option: %s (%s) is not learned on this character.",
          tostring(recipe.name), tostring(recipe.professionName or "profession")))
      end
    end
    if #recipes == 0 then
      addDetail("crafting",
        "No recorded recipe makes this item. Open each profession window once so ToDo Tracker can record its recipes.")
    end
  end
  for _, category in ipairs({ "auctionHouse", "farming", "crafting", "vendor" }) do
    for _, detail in ipairs(result.fallbackDetails[category]) do
      result.details[#result.details + 1] = detail
    end
  end
  return result
end

local function collectClassSkillStops(api, db, progress, projectedState)
  if type(db) ~= "table" or type(db.goalFilters) ~= "table" then
    return nil, 0, "Class-skill task filters are not initialized.", {}
  end
  if not db.goalFilters.classSkills then return {}, 0, nil, {} end
  local lib, errorMessage = questieDB()
  if not lib then
    return {}, 0, errorMessage, {
      { source = "Class skills", title = "QuestieDB sources", reason = errorMessage },
    }
  end
  local areaMap, mapError = questieAreaMap(lib)
  if not areaMap then
    return {}, 0, mapError, {
      { source = "Class skills", title = "Trainer locations", reason = mapError },
    }
  end
  local trainers, trainerError = collectTrainerNPCs(lib, progress)
  if not trainers then
    return {}, 0, trainerError, {
      { source = "Class skills", title = "Trainer locations", reason = trainerError },
    }
  end
  if type(ToDo.WorldContext) ~= "table"
    or type(ToDo.WorldContext.World) ~= "function" then
    local reason = "ToDo Tracker world-coordinate conversion is unavailable."
    return {}, 0, reason, {
      { source = "Class skills", title = "World-coordinate conversion", reason = reason },
    }
  end

  local stops, missing, warnings, unmapped = {}, 0, {}, {}
  local classSkillBlacklist = type(db.classSkillBlacklist) == "table"
    and db.classSkillBlacklist or {}
  do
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

  return stops, missing, #warnings > 0 and table.concat(warnings, " ") or nil, unmapped
end

questEntityPoints = function(kind, ids, label)
  local lib, libError = questieDB()
  if not lib then return {}, libError end
  local areaMap, areaError = questieAreaMap(lib)
  if type(areaMap) ~= "table" then return {}, areaError end

  local points, seen, names, nameSeen = {}, {}, {}, {}
  local usedDungeonEntrance = false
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
        local usedEntrance
        entityPoints, usedEntrance = npcPoints(lib, areaMap, info, true, nil, true)
        usedDungeonEntrance = usedDungeonEntrance or usedEntrance == true
      elseif kind == "object" and type(lib.Object) == "table"
        and type(lib.Object.GetAll) == "function" then
        local ok, fields = pcall(lib.Object.GetAll, id, { "name", "spawns" })
        if ok and type(fields) == "table" then
          name = fields[1]
          entityPoints = {}
          for rawAreaID, spawns in pairs(type(fields[2]) == "table" and fields[2] or {}) do
            local areaID = tonumber(rawAreaID)
            local mapID = tonumber(areaMap[rawAreaID] or areaMap[tostring(rawAreaID)])
            for _, spawn in ipairs(type(spawns) == "table" and spawns or {}) do
              local x = type(spawn) == "table" and tonumber(spawn[1])
              local y = type(spawn) == "table" and tonumber(spawn[2])
              if (x == -1 or y == -1) and number(areaID) then
                local entrances, dungeonID, dungeonName = dungeonLocations(lib, areaID)
                for _, entrance in ipairs(entrances) do
                  local point = dungeonEntrancePoint(areaMap, entrance, name or label)
                  if point then
                    point.recordID = id
                    point.targetName = name
                    point.locationEntityType = "object"
                    markDungeonEntrance(point, dungeonID, dungeonName)
                    entityPoints[#entityPoints + 1] = point
                    usedDungeonEntrance = true
                  end
                end
              elseif number(mapID) and mapID > 0 and number(x) and number(y)
                and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
                local point = worldPoint(mapID, x / 100, y / 100, name or label)
                if point then
                  point.recordID = id
                  point.targetName = name
                  point.locationEntityType = "object"
                  entityPoints[#entityPoints + 1] = point
                end
              end
            end
          end
        else
          definitionFailures = definitionFailures + 1
        end
      end
      addName(name)
      for _, point in ipairs(entityPoints or {}) do
        point.recordID = point.recordID or id
        point.targetName = point.targetName or name
        point.locationEntityType = kind == "npc" and "npc" or "object"
        addUniquePoint(points, seen, point)
      end
    end
  end
  return points, nil, names, usedDungeonEntrance
end

local function questRelationPoints(api, questID, relationName, excludeItemSources)
  local lib, reason = questieDB()
  if not lib then return {}, reason end
  if type(lib.Quest) ~= "table" or type(lib.Quest.Get) ~= "function" then
    return {}, "QuestieDB quest relations are unavailable."
  end
  local ok, relation = pcall(lib.Quest.Get, tonumber(questID), relationName)
  if not ok then return {}, "Could not read QuestieDB quest locations." end
  if type(relation) ~= "table" then return {}, "QuestieDB has no quest location records." end

  local points, names, usedDungeonEntrance = {}, {}, false
  if relationName == "startedBy" then
    local hasNonNPCStarter, unknownItemStarter = false, false
    local itemIDs = type(relation[3]) == "table" and relation[3] or {}
    if type(lib.Item) == "table" and type(lib.Item.GetAll) == "function" then
      for _, itemID in pairs(itemIDs) do
        local itemOK, itemFields = pcall(lib.Item.GetAll, tonumber(itemID), { "startQuest" })
        local startQuest = type(itemFields) == "table" and tonumber(itemFields[1])
        if not itemOK or not startQuest then
          unknownItemStarter = true
        elseif startQuest == tonumber(questID) then
          hasNonNPCStarter = true
          if not excludeItemSources then
            local sources = itemObjectiveSources(api, itemID, nil, { "farming" })
            local candidates = type(sources) == "table" and sources.points or {}
            for _, point in ipairs(candidates) do points[#points + 1] = point end
          end
        end
      end
    end
    local objectIDs = type(relation[2]) == "table" and relation[2] or {}
    local sharedNPCGivers = {}
    local questAvailability = ToDo.QuestAvailability
    if not hasNonNPCStarter and not unknownItemStarter
      and type(questAvailability) == "table"
      and type(questAvailability.SharedNPCGiverIDs) == "function" then
      local finishOK, finishers =
        pcall(lib.Quest.Get, tonumber(questID), "finishedBy")
      if finishOK and type(finishers) == "table" then
        sharedNPCGivers = questAvailability.SharedNPCGiverIDs(
          relation[1], finishers[1])
      end
    end
    if #sharedNPCGivers > 0 then
      local npcPoints, _, npcNames = questEntityPoints("npc", sharedNPCGivers)
      for _, point in ipairs(npcPoints or {}) do points[#points + 1] = point end
      for _, name in ipairs(npcNames or {}) do names[#names + 1] = name end
    else
      if next(objectIDs) ~= nil then hasNonNPCStarter = true end
      if not hasNonNPCStarter and not unknownItemStarter then
        local npcPoints, _, npcNames = questEntityPoints("npc", relation[1])
        for _, point in ipairs(npcPoints or {}) do points[#points + 1] = point end
        for _, name in ipairs(npcNames or {}) do names[#names + 1] = name end
      end
      local objectPoints, _, objectNames, objectEntrance =
        questEntityPoints("object", relation[2])
      for _, point in ipairs(objectPoints or {}) do points[#points + 1] = point end
      for _, name in ipairs(objectNames or {}) do names[#names + 1] = name end
      usedDungeonEntrance = objectEntrance == true
    end
  elseif relationName == "finishedBy" then
    local npcIDs = type(relation[1]) == "table" and relation[1] or {}
    local objectIDs = type(relation[2]) == "table" and relation[2] or {}
    local locationError
    if #npcIDs > 0 then
      local npcPoints, npcError, npcNames, usedEntrance =
        questFinisherPoints(api, questID)
      for _, point in ipairs(npcPoints or {}) do points[#points + 1] = point end
      for _, name in ipairs(npcNames or {}) do names[#names + 1] = name end
      usedDungeonEntrance = usedEntrance == true
      locationError = npcError
    end
    if #objectIDs > 0 then
      local objectPoints, objectError, objectNames, usedEntrance =
        questEntityPoints("object", objectIDs)
      for _, point in ipairs(objectPoints or {}) do points[#points + 1] = point end
      for _, name in ipairs(objectNames or {}) do names[#names + 1] = name end
      usedDungeonEntrance = usedDungeonEntrance or usedEntrance == true
      locationError = locationError or objectError
    end
    if #points == 0 then
      return points, locationError
        or "QuestieDB finishers have no routeable NPC or object locations.",
        names, usedDungeonEntrance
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
  local titleOK, title = pcall(lib.Quest.Get, questID, "name")
  if not titleOK or type(title) ~= "string" or title == "" then title = nil end
  local mobObjectives = Q.QuestMobObjectives(questID) or {}
  local plan = {
    questID = questID,
    title = title,
    goals = {},
    starts = {},
    turnIns = {},
    missing = 0,
  }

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
      for _, point in ipairs(goal.points or {}) do
        point.locationEntityType = "enemy"
      end
    elseif kind == "object" then
      goal.points = questEntityPoints("object", { id }, label)
    elseif kind == "item" then
      local itemSources = itemObjectiveSources(wow(), id, nil, { "farming" })
      goal.itemSources = itemSources
      local candidates, candidateSeen = {}, {}
      for _, field in ipairs({ "questieMobDropPoints", "questieObjectDropPoints" }) do
        for _, point in ipairs(itemSources[field] or {}) do
          addUniquePoint(candidates, candidateSeen, point)
        end
      end
      if #candidates == 0 then
        candidates = itemSources.farmingPoints or {}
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
    local vendorPoints = goal.itemSources and goal.itemSources.vendorPoints
    if #goal.points == 0 and not (type(vendorPoints) == "table" and #vendorPoints > 0) then
      plan.missing = plan.missing + 1
    end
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
  local sourceGoalCount, soleItemGoal = 0, nil
  for _, goal in ipairs(plan.goals) do
    if goal.kind == "npc" or goal.kind == "object"
      or goal.kind == "item" or goal.kind == "spell" then
      sourceGoalCount = sourceGoalCount + 1
      if goal.kind == "item" then soleItemGoal = goal end
    end
  end
  if sourceGoalCount ~= 1 then soleItemGoal = nil end
  local extraItemPointSeen = {}
  for _, extra in ipairs(extrasOK and type(extraObjectives) == "table"
      and extraObjectives or {}) do
    local objectiveIndex = type(extra) == "table" and tonumber(extra[4])
    if objectiveIndex and objectiveIndex >= 0 and objectiveIndex == math.floor(objectiveIndex)
      and type(extra[1]) == "table" then
      local points = eventPoints(extra[1], extra[3])
      if #points > 0 then
        if objectiveIndex == 0 and soleItemGoal then
          soleItemGoal.extraObjectivePoints = soleItemGoal.extraObjectivePoints or {}
          for _, point in ipairs(points) do
            addUniquePoint(soleItemGoal.extraObjectivePoints, extraItemPointSeen, point)
          end
        elseif objectiveIndex > 0 then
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
Q.QuestStarterPoints = function(api, questID, excludeItemSources)
  return questRelationPoints(api, questID, "startedBy", excludeItemSources)
end
Q.QuestTaskPlan = questTaskPlan
Q.CollectClassSkillStops = collectClassSkillStops
Q.CurrentProfessionStates = currentProfessionStates
Q.ItemObjectiveSources = itemObjectiveSources
Q.EventUnavailableNPCs = function()
  local questie = port("questie")
  if type(questie) ~= "table" or type(questie.ImportModule) ~= "function" then
    return nil, "Questie module loader is unavailable."
  end

  local function importModule(name)
    local ok, module = pcall(questie.ImportModule, questie, name)
    if not ok then
      return nil, "Could not import Questie " .. name .. ": " .. tostring(module)
    end
    if type(module) ~= "table" then
      return nil, "Questie " .. name .. " is unavailable."
    end
    return module
  end

  local corrections, correctionsError = importModule("QuestieCorrections")
  if not corrections then return nil, correctionsError end
  local staticBlacklist, blacklistError = importModule("QuestieNPCBlacklist")
  if not staticBlacklist then return nil, blacklistError end
  if type(corrections.questNPCBlacklist) ~= "table" then
    return nil, "Questie's runtime NPC blacklist is not initialized."
  end
  if type(staticBlacklist.Load) ~= "function" then
    return nil, "Questie's static NPC blacklist cannot be loaded."
  end

  local ok, baseline = pcall(staticBlacklist.Load, staticBlacklist)
  if not ok then
    return nil, "Could not load Questie's static NPC blacklist: " .. tostring(baseline)
  end
  if type(baseline) ~= "table" then
    return nil, "Questie's static NPC blacklist is unavailable."
  end

  local eventUnavailable = {}
  for npcID, hidden in pairs(corrections.questNPCBlacklist) do
    npcID = tonumber(npcID)
    if npcID and hidden == true
      and baseline[npcID] ~= true and baseline[tostring(npcID)] ~= true then
      eventUnavailable[npcID] = true
    end
  end
  return eventUnavailable
end
Q.IsPrecollectableItem = function(itemID)
  itemID = tonumber(itemID)
  if not number(itemID) then return false end
  return itemCanBePrecollected(questieDB(), itemID)
end
Q.TrackerObjective = trackerObjective
Q.TrackerObjectivePoints = trackerObjectivePoints
Q.QuestExtraObjectivePoints = questExtraObjectivePoints
Q.QuestDungeonEntrancePoints = questDungeonEntrancePoints
Q.MarkDungeonEntrance = function(point, areaID)
  local _, dungeonID, dungeonName = dungeonLocations(port("questieDB"), tonumber(areaID))
  return markDungeonEntrance(point, dungeonID or tonumber(areaID) or areaID, dungeonName)
end
Q.QuestFinisherPoints = questFinisherPoints
