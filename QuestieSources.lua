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
local trainerCache, trainerByName, areaMapCache, recipeItemCache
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

local function addUnmapped(rows, source, title, reason, sourceKind)
  rows[#rows + 1] = {
    source = source,
    title = type(title) == "string" and title ~= "" and title or "Unlabeled task",
    reason = type(reason) == "string" and reason ~= "" and reason or "No location was resolved.",
    sourceKind = sourceKind,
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
    trainerCache, trainerByName, areaMapCache, recipeItemCache = nil, nil, nil, nil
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

local function npcInfo(lib, id)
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

local function npcPoints(lib, areaMap, info, includeHostile, projectedState)
  if not info or (not includeHostile and not friendlyToPlayer(info, projectedState))
    or type(info.spawns) ~= "table" then return {} end
  local points, seen = {}, {}
  for area, spawns in pairs(info.spawns) do
    local areaID = tonumber(area)
    local mapID = areaID and (areaMap[areaID] or areaMap[tostring(areaID)])
    if number(mapID) and mapID > 0 and type(spawns) == "table" then
      for _, spawn in ipairs(spawns) do
        local x, y = type(spawn) == "table" and tonumber(spawn[1]), type(spawn) == "table" and tonumber(spawn[2])
        if number(x) and number(y) and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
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
  return points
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
    add(key, db.sources[sources.skill], db.sources[sources.recipes])
  end

  local indexes = type(api.GetProfessions) == "function" and { api.GetProfessions() } or {}
  for slot = 1, 2 do
    local skillEnabled = db.sources["profession" .. slot .. "Skill"] == true
    local recipesEnabled = db.sources["profession" .. slot .. "Recipes"] == true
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
  if recipeItemCache then return recipeItemCache end
  local ids = lib.Item.GetAllIds()
  if type(ids) ~= "table" then return nil, "QuestieDB could not enumerate recipe items." end
  local rows = {}
  for index, id in ipairs(ids) do
    local item = lib.Item.GetAll(id, ITEM_FIELDS)
    if type(item) == "table" and item[2] == 9 and number(item[3])
      and type(item[5]) == "table" and #item[5] > 0 then
      rows[#rows + 1] = {
        id = id, name = item[1], recipeClass = item[2], subClass = item[3],
        teachesSpell = item[4], vendors = item[5], requiredLevel = item[6],
      }
    end
    if progress and index % 500 == 0 then
      progress(string.format("Searching QuestieDB recipe items (%d/%d)...", index, #ids))
    end
  end
  recipeItemCache = rows
  return rows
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
  local rows, errorMessage = loadRecipeItems(lib, progress)
  if not rows then
    return {}, 0, errorMessage, {
      { source = "Skill tasks", title = "Profession items", reason = errorMessage },
    }
  end
  local stops, missing, warnings, unmapped = {}, 0, {}, {}
  local game = wow(projectedState)
  local level = type(game.UnitLevel) == "function" and game.UnitLevel("player") or nil

  for _, spec in ipairs(selected) do
    spec.nextTier = spec.skillEnabled and nextProfessionTier(spec.state, level) or nil
    spec.skillTaskFound = false
  end

  for index, item in ipairs(rows) do
    local owned = type(game.GetItemCount) == "function" and game.GetItemCount(item.id) or 0
    local levelOK = not number(item.requiredLevel) or not number(level) or level >= item.requiredLevel
    for _, spec in ipairs(selected) do
      local definition = spec.definition
      if definition and definition.recipeSubClass == item.subClass then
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
    end
    if progress and index % 500 == 0 then
      progress(string.format("Matching QuestieDB profession items (%d/%d)...", index, #rows))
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

local function questExtraObjectivePoints(api, questID, objectiveText)
  local lib, reason = questieDB()
  if not lib then return {}, reason end
  if type(lib.Quest) ~= "table" or type(lib.Quest.Get) ~= "function" then
    return {}, "QuestieDB quest data is unavailable."
  end
  local extraObjectives = lib.Quest.Get(tonumber(questID), "extraObjectives")
  if type(extraObjectives) ~= "table" then
    return {}, "QuestieDB has no extra-objective references for this quest."
  end

  local provider = type(api) == "table" and api.Provider
  local targets = type(api) == "table" and api.QuestTargets
  if type(provider) ~= "table" or type(provider.Positions) ~= "function"
    or type(targets) ~= "table" or type(targets.Point) ~= "function" then
    return {}, "MapWise NPC positions are unavailable."
  end

  local points, seen, names, nameSeen = {}, {}, {}, {}
  for _, extra in ipairs(extraObjectives) do
    local references = type(extra) == "table" and extra[5]
    for _, reference in ipairs(type(references) == "table" and references or {}) do
      local npcID = type(reference) == "table" and reference[1] == "monster"
        and tonumber(reference[2])
      if number(npcID) then
        local npc = npcInfo(lib, npcID)
        local name = npc and type(npc.name) == "string" and npc.name or nil
        if name and not nameSeen[name] then
          names[#names + 1] = name
          nameSeen[name] = true
        end
        local spawnPoints = provider:Positions("Npc", npcID)
        for _, spawn in ipairs(type(spawnPoints) == "table" and spawnPoints or {}) do
          local mapID = tonumber(spawn.zone)
          local x, y = tonumber(spawn.x), tonumber(spawn.y)
          if number(mapID) and number(x) and number(y) then
            local label = name
              or (type(objectiveText) == "string" and objectiveText ~= "" and objectiveText)
              or "Quest objective target"
            local point = targets:Point(mapID, x, y, label)
            if point then
              point.recordID = npcID
              point.targetName = name
              addUniquePoint(points, seen, point)
            end
          end
        end
      end
    end
  end

  if #points == 0 then
    return {}, "QuestieDB extra-objective mob references have no routeable MapWise spawn points."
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
  local function dungeonLocations(areaID)
    local dungeon = dungeons[areaID] or dungeons[tostring(areaID)]
    if dungeon then return dungeon[4] end
    for _, candidate in pairs(dungeons) do
      for _, relatedAreaID in ipairs(
        type(candidate) == "table" and candidate[2] or {}) do
        if tonumber(relatedAreaID) == areaID then return candidate[4] end
      end
    end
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
            for _, entrance in ipairs(dungeonLocations(areaID) or {}) do
              if type(entrance) == "table"
                and addPoint(entrance[1], entrance[2], entrance[3], npcID, name) then
                usedDungeonEntrance = true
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
    auctionHousePoints = {},
    farmingPoints = {},
    craftingPoints = {},
    questieMobDropPoints = {},
    questieMobDropNames = {},
    questieMobDropKnown = false,
    details = {},
    fallbackDetails = { auctionHouse = {}, farming = {}, crafting = {} },
  }
  itemID = tonumber(itemID)
  if not number(itemID) then return result end
  local lib = questieDB()
  local areaMap = lib and questieAreaMap(lib)
  local pointSeen = {}
  local categorySeen = {
    auctionHouse = {},
    farming = {},
    crafting = {},
  }
  local questieDropSeen = {}
  local questieDropNameSeen = {}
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
        result.questieMobDropKnown = true
        local canReadNPC = type(lib.Npc) == "table" and type(lib.Npc.GetAll) == "function"
        local npc = canReadNPC and npcInfo(lib, npcID)
        if type(npc) == "table" and type(npc.name) == "string" and npc.name ~= ""
          and not questieDropNameSeen[npc.name] then
          questieDropNameSeen[npc.name] = true
          result.questieMobDropNames[#result.questieMobDropNames + 1] = npc.name
        end
        if areaMap and canReadNPC then
          for _, point in ipairs(npc and npcPoints(lib, areaMap, npc, true) or {}) do
            addUniquePoint(result.questieMobDropPoints, questieDropSeen, point)
          end
        end
      end
    end
  end
  table.sort(result.questieMobDropNames)
  if #result.questieMobDropPoints > 0 then
    result.details[1] = "QuestieDB mob-drop locations take priority for this quest item."
    return result
  end
  if result.questieMobDropKnown then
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
  if result.questieMobDropKnown then
    selectedCategories.auctionHouse = false
    selectedCategories.farming = true
    selectedCategories.crafting = false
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
            addPoint("farming", point)
            dropCount = dropCount + 1
          elseif lib and areaMap then
            local info = npcInfo(lib, npcID)
            for _, fallbackPoint in ipairs(npcPoints(lib, areaMap, info, true)) do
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
  local lib, errorMessage = questieDB()
  if not lib then
    return {}, 0, errorMessage, {
      { source = "Skill tasks", title = "QuestieDB sources", reason = errorMessage },
    }
  end
  local areaMap, mapError = questieAreaMap(lib)
  if not areaMap then
    return {}, 0, mapError, {
      { source = "Skill tasks", title = "Trainer and vendor locations", reason = mapError },
    }
  end
  local trainers, trainerError = collectTrainerNPCs(lib, progress)
  if not trainers then
    return {}, 0, trainerError, {
      { source = "Skill tasks", title = "Trainer locations", reason = trainerError },
    }
  end
  if type(ToDo.RouteGeometry) ~= "table"
    or type(ToDo.RouteGeometry.World) ~= "function" then
    local reason = "ToDo Tracker world-coordinate conversion is unavailable."
    return {}, 0, reason, {
      { source = "Skill tasks", title = "World-coordinate conversion", reason = reason },
    }
  end

  local professionStates = currentProfessionStates(projectedState)
  local selected = selectedProfessions(db, professionStates, projectedState)
  local stops, missing, warnings, unmapped = {}, 0, {}, {}
  local checks
  if type(projectedState) == "table" then
    checks = type(projectedState.trainerChecks) == "table"
      and projectedState.trainerChecks or {}
  else
    local _
    _, checks = trainerCheckState(db)
  end

  if db.sources.classSkills then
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
            addUnmapped(unmapped, "Class skills", "Class trainer spell",
              "OneForAll returned an incomplete class-trainer spell record.", "classSkill")
          elseif #points == 0 then
            missing = missing + 1
            noTrainerWarning = noTrainerWarning or "QuestieDB has no located class trainer for your class."
            addUnmapped(unmapped, "Class skills", spellName,
              noTrainerWarning, "classSkill")
          else
            local taskName = spellName .. (rank > 0 and (" (Rank " .. rank .. ")") or "")
            local spellPoints = {}
            for index, point in ipairs(points) do spellPoints[index] = point end
            stops[#stops + 1] = {
              kind = "classSkill", sourceKind = "classSkill",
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

Q.CollectSkillStops = collectQuestieSkillStops
Q.MarkTrainerReview = markTrainerReview
Q.ItemObjectiveSources = itemObjectiveSources
Q.TrackerObjectivePoints = trackerObjectivePoints
Q.QuestExtraObjectivePoints = questExtraObjectivePoints
Q.QuestFinisherPoints = questFinisherPoints
