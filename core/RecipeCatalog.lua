local _, ToDo = ...

-- Master recipe definitions captured from the client's trade-skill window,
-- kept separate from the character's learned recipes and profession skills.
local Catalog = {}
ToDo.RecipeCatalog = Catalog

local master, byOutput = {}, {}
local character = { known = {}, professions = nil }

local function positiveInteger(value)
  value = tonumber(value)
  if value and value == value and value > 0 and value == math.floor(value) then
    return value
  end
end

local function normalizeRecipe(recipeID, raw)
  recipeID = positiveInteger(recipeID)
  if not recipeID or type(raw) ~= "table" then return nil end
  local outputItemID = positiveInteger(raw.outputItemID)
  if not outputItemID then return nil end
  local reagents = {}
  for _, reagent in ipairs(type(raw.reagents) == "table" and raw.reagents or {}) do
    local itemID = type(reagent) == "table" and positiveInteger(reagent.itemID)
    local count = type(reagent) == "table" and positiveInteger(reagent.count)
    if not itemID or not count then return nil end
    reagents[#reagents + 1] = { itemID = itemID, count = count }
  end
  if #reagents == 0 then return nil end
  local tools = {}
  for _, tool in ipairs(type(raw.tools) == "table" and raw.tools or {}) do
    if type(tool) == "string" and tool ~= "" then tools[#tools + 1] = tool end
  end
  return recipeID, {
    recipeID = recipeID,
    name = type(raw.name) == "string" and raw.name or nil,
    professionID = positiveInteger(raw.professionID),
    professionName = type(raw.professionName) == "string" and raw.professionName or nil,
    requiredSkill = positiveInteger(raw.requiredSkill),
    outputItemID = outputItemID,
    outputQuantity = positiveInteger(raw.outputQuantity) or 1,
    reagents = reagents,
    tools = tools,
  }
end

function Catalog.Normalize(raw)
  local result = {}
  for recipeID, recipe in pairs(type(raw) == "table" and raw or {}) do
    local id, entry = normalizeRecipe(recipeID, recipe)
    if id then result[id] = entry end
  end
  return result
end

function Catalog.Merge(base, captured)
  local result = Catalog.Normalize(base)
  for recipeID, entry in pairs(Catalog.Normalize(captured)) do
    local previous = result[recipeID]
    if previous and entry.requiredSkill == nil then
      entry.requiredSkill = previous.requiredSkill
    end
    result[recipeID] = entry
  end
  return result
end

function Catalog.Set(raw)
  master, byOutput = Catalog.Normalize(raw), {}
  for recipeID, entry in pairs(master) do
    local list = byOutput[entry.outputItemID] or {}
    byOutput[entry.outputItemID] = list
    list[#list + 1] = recipeID
  end
  for _, list in pairs(byOutput) do table.sort(list) end
end

function Catalog.Get()
  return master
end

-- Compact identity of a normalized recipe's craft-relevant fields.
function Catalog.Signature(entry)
  if type(entry) ~= "table" then return "" end
  local parts = { tostring(entry.outputItemID), tostring(entry.outputQuantity) }
  parts[#parts + 1] = tostring(entry.requiredSkill or "")
  for _, reagent in ipairs(entry.reagents or {}) do
    parts[#parts + 1] = reagent.itemID .. "x" .. reagent.count
  end
  parts[#parts + 1] = table.concat(entry.tools or {}, "|")
  return table.concat(parts, ";")
end

function Catalog.SetCharacter(state)
  state = type(state) == "table" and state or {}
  local known = {}
  for recipeID, learned in pairs(type(state.knownRecipes) == "table" and state.knownRecipes or {}) do
    recipeID = positiveInteger(recipeID)
    if recipeID and learned == true then known[recipeID] = true end
  end
  character = {
    known = known,
    professions = type(state.professions) == "table" and state.professions or nil,
  }
end

-- Returns the character's profession table when the host supplied one; nil
-- means the caller should read professions from the live client instead.
function Catalog.CharacterProfessions()
  return character.professions
end

function Catalog.IsKnown(recipeID)
  return character.known[positiveInteger(recipeID) or 0] == true
end

function Catalog.RecipesForItem(itemID)
  local result = {}
  for _, recipeID in ipairs(byOutput[positiveInteger(itemID) or 0] or {}) do
    result[#result + 1] = { recipe = master[recipeID], learned = Catalog.IsKnown(recipeID) }
  end
  return result
end

-- Reads the currently open trade-skill window. Only one profession is visible
-- at a time, so callers merge the result into the saved master catalog.
function Catalog.ReadOpenTradeSkill(api)
  local tradeSkill = type(api) == "table" and api.C_TradeSkillUI
  if type(tradeSkill) ~= "table" or type(tradeSkill.GetAllRecipeIDs) ~= "function"
    or type(tradeSkill.GetRecipeSchematic) ~= "function" then
    return nil, "The client does not expose trade-skill recipes."
  end
  if type(tradeSkill.IsTradeSkillReady) == "function" and not tradeSkill.IsTradeSkillReady() then
    return nil, "The trade-skill window is not ready."
  end
  local profession = type(tradeSkill.GetBaseProfessionInfo) == "function"
    and tradeSkill.GetBaseProfessionInfo() or {}
  local recipeIDs = tradeSkill.GetAllRecipeIDs()
  if type(recipeIDs) ~= "table" then
    return nil, "The trade-skill window returned no recipe list."
  end
  local recipes, known = {}, {}
  for _, recipeID in ipairs(recipeIDs) do
    local info = type(tradeSkill.GetRecipeInfo) == "function"
      and tradeSkill.GetRecipeInfo(recipeID) or {}
    local schematic = tradeSkill.GetRecipeSchematic(recipeID, false)
    if type(schematic) == "table" then
      local reagents = {}
      for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
        local reagent = type(slot.reagents) == "table" and slot.reagents[1]
        if type(reagent) == "table" then
          reagents[#reagents + 1] = { itemID = reagent.itemID, count = slot.quantityRequired }
        end
      end
      local tools = {}
      if type(tradeSkill.GetRecipeRequirements) == "function" then
        for _, requirement in ipairs(tradeSkill.GetRecipeRequirements(recipeID) or {}) do
          if type(requirement) == "table" and type(requirement.name) == "string" then
            tools[#tools + 1] = requirement.name
          end
        end
      end
      local id, entry = normalizeRecipe(recipeID, {
        name = info.name,
        professionID = profession.professionID,
        professionName = profession.professionName,
        outputItemID = schematic.outputItemID,
        outputQuantity = schematic.quantityMin,
        reagents = reagents,
        tools = tools,
      })
      if id then
        recipes[id] = entry
        known[id] = info.learned == true
      end
    end
  end
  return {
    professionID = positiveInteger(profession.professionID),
    professionName = profession.professionName,
    recipes = recipes,
    known = known,
  }
end
