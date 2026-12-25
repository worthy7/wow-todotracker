local _, ToDo = ...
ToDo = ToDo or {}

local Disposition = {}
ToDo.MaterialDisposition = Disposition

local AUCTION_HOUSE_CUT = 0.05
Disposition.AuctionHouseCut = AUCTION_HOUSE_CUT

local function finiteNumber(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function positiveInteger(value)
  value = tonumber(value)
  if finiteNumber(value) and value > 0 and value == math.floor(value) then
    return value
  end
end

local function itemID(value)
  return positiveInteger(value)
end

local function recipeID(recipe, key)
  return positiveInteger(type(recipe) == "table" and recipe.recipeID or key)
end

local function mapValue(map, id)
  if type(map) ~= "table" then return nil end
  return map[id] ~= nil and map[id] or map[tostring(id)]
end

local function count(map, id)
  local value = tonumber(mapValue(map, id))
  if not finiteNumber(value) or value < 0 then return 0 end
  return math.floor(value)
end

local function normalizedName(value)
  return type(value) == "string" and value:match("^%s*(.-)%s*$"):lower() or nil
end

function Disposition.IsBlacksmithingRecipe(recipe)
  if type(recipe) ~= "table" then return false end
  return tonumber(recipe.professionID) == 164
    or normalizedName(recipe.professionName) == "blacksmithing"
end

local function isKnown(recipe, id, knownRecipes)
  return recipe.known == true
    or knownRecipes[id] == true
    or knownRecipes[tostring(id)] == true
end

local function materialIDs(recipes)
  local ids = {}
  for _, recipe in pairs(type(recipes) == "table" and recipes or {}) do
    if Disposition.IsBlacksmithingRecipe(recipe) then
      for _, reagent in ipairs(type(recipe.reagents) == "table" and recipe.reagents or {}) do
        local id = type(reagent) == "table" and itemID(reagent.itemID)
        if id then ids[id] = true end
      end
    end
  end
  return ids
end

function Disposition.ItemIDs(recipes, knownRecipes)
  local ids = materialIDs(recipes)
  knownRecipes = type(knownRecipes) == "table" and knownRecipes or {}
  for key, recipe in pairs(type(recipes) == "table" and recipes or {}) do
    if Disposition.IsBlacksmithingRecipe(recipe) then
      local id = recipeID(recipe, key)
      local outputItemID = type(recipe) == "table" and itemID(recipe.outputItemID)
      if id and outputItemID and isKnown(recipe, id, knownRecipes) then
        ids[outputItemID] = true
      end
    end
  end
  local result = {}
  for id in pairs(ids) do result[#result + 1] = id end
  table.sort(result)
  return result
end

local function saleValues(prices, id)
  local entry = mapValue(prices, id)
  if type(entry) ~= "table" then return nil end
  local auction = tonumber(entry.auction)
  if not finiteNumber(auction) or auction <= 0 then auction = nil end
  local auctionNet = auction and math.floor(auction * (1 - AUCTION_HOUSE_CUT) + 0.5)
    or nil
  local vendor = tonumber(entry.vendor)
  if not finiteNumber(vendor) or vendor < 0 then vendor = nil end
  local best, source
  if vendor ~= nil and (auctionNet == nil or vendor >= auctionNet) then
    best, source = vendor, "vendor"
  elseif auctionNet ~= nil then
    best, source = auctionNet, "auctionHouse"
  end
  return {
    auction = auction,
    auctionNet = auctionNet,
    vendor = vendor,
    best = best,
    source = source,
  }
end

local function recipeReagents(recipe)
  local totals = {}
  for _, reagent in ipairs(type(recipe.reagents) == "table" and recipe.reagents or {}) do
    local id = type(reagent) == "table" and itemID(reagent.itemID)
    local quantity = type(reagent) == "table" and positiveInteger(reagent.count)
    if not id or not quantity then return nil end
    totals[id] = (totals[id] or 0) + quantity
  end
  local result = {}
  for id, quantity in pairs(totals) do
    result[#result + 1] = { itemID = id, count = quantity }
  end
  table.sort(result, function(left, right) return left.itemID < right.itemID end)
  return #result > 0 and result or nil
end

local function itemName(names, id)
  local name = mapValue(names, id)
  return type(name) == "string" and name ~= "" and name
    or ("Item #" .. tostring(id))
end

function Disposition.Build(data)
  if type(data) ~= "table" or type(data.bagItems) ~= "table" then
    return nil, "A bag inventory snapshot is required."
  end
  local recipes = type(data.recipes) == "table" and data.recipes or {}
  local knownRecipes = type(data.knownRecipes) == "table" and data.knownRecipes or {}
  local prices = type(data.prices) == "table" and data.prices or {}
  local names = type(data.itemNames) == "table" and data.itemNames or {}
  local reserved = type(data.reserved) == "table" and data.reserved or {}
  local bankKnown = type(data.bankItems) == "table"
  local materialSet = materialIDs(recipes)
  local surplusByItem, rows = {}, {}

  for id in pairs(materialSet) do
    local bags = count(data.bagItems, id)
    local bank = bankKnown and count(data.bankItems, id) or nil
    local reservedCount = count(reserved, id)
    local owned = bankKnown and bags + bank or nil
    if bags > 0 or bank and bank > 0 then
      local surplus = bankKnown and math.max(0, owned - reservedCount) or nil
      local value = saleValues(prices, id)
      local row = {
        itemID = id,
        name = itemName(names, id),
        bagCount = bags,
        bankCount = bank,
        ownedCount = owned,
        reservedCount = reservedCount,
        reserveShortfall = bankKnown and math.max(0, reservedCount - owned) or nil,
        surplusCount = surplus,
        auctionUnitCopper = value and value.auction or nil,
        auctionNetUnitCopper = value and value.auctionNet or nil,
        auctionNetTotalCopper = surplus and value and value.auctionNet
          and surplus * value.auctionNet or nil,
        vendorUnitCopper = value and value.vendor or nil,
        vendorTotalCopper = surplus and value and value.vendor ~= nil
          and surplus * value.vendor or nil,
        bestDirectSource = value and value.source or nil,
        bestDirectUnitCopper = value and value.best or nil,
      }
      row.bestDirectTotalCopper = surplus and value and value.best ~= nil
        and surplus * value.best or nil
      rows[#rows + 1] = row
      surplusByItem[id] = surplus or 0
    end
  end

  table.sort(rows, function(left, right)
    local leftValue = left.bestDirectTotalCopper or -1
    local rightValue = right.bestDirectTotalCopper or -1
    if leftValue ~= rightValue then return leftValue > rightValue end
    local leftName, rightName = left.name:lower(), right.name:lower()
    if leftName ~= rightName then return leftName < rightName end
    return left.itemID < right.itemID
  end)

  local craftOptions, seenRecipes = {}, {}
  if bankKnown then
    for key, recipe in pairs(recipes) do
      local id = recipeID(recipe, key)
      if id and Disposition.IsBlacksmithingRecipe(recipe)
        and isKnown(recipe, id, knownRecipes) and not seenRecipes[id] then
        seenRecipes[id] = true
        local outputItemID = itemID(recipe.outputItemID)
        local outputQuantity = positiveInteger(recipe.outputQuantity) or 1
        local reagents = recipeReagents(recipe)
        local outputValue = outputItemID and saleValues(prices, outputItemID)
        local maxCrafts, ingredientValue = math.huge, 0
        local requirements, valid = {}, outputValue and outputValue.best ~= nil
          and reagents ~= nil
        if valid then
          for _, reagent in ipairs(reagents) do
            if reagent.itemID == outputItemID then
              valid = false
              break
            end
            local available = surplusByItem[reagent.itemID] or 0
            maxCrafts = math.min(maxCrafts, math.floor(available / reagent.count))
            local reagentValue = saleValues(prices, reagent.itemID)
            if not reagentValue or reagentValue.best == nil then
              valid = false
              break
            end
            ingredientValue = ingredientValue
              + reagentValue.best * reagent.count
            requirements[#requirements + 1] = {
              itemID = reagent.itemID,
              name = itemName(names, reagent.itemID),
              count = reagent.count,
              unitCopper = reagentValue.best,
              source = reagentValue.source,
            }
          end
        end
        local outputNet = valid and outputValue.best * outputQuantity or nil
        local gainPerCraft = outputNet and outputNet - ingredientValue or nil
        if valid and maxCrafts >= 1 and maxCrafts < math.huge
          and gainPerCraft and gainPerCraft > 0 then
          craftOptions[#craftOptions + 1] = {
            recipeID = id,
            recipeName = type(recipe.name) == "string" and recipe.name
              or ("Recipe #" .. tostring(id)),
            outputItemID = outputItemID,
            outputName = itemName(names, outputItemID),
            outputQuantity = outputQuantity,
            saleSource = outputValue.source,
            outputNetCopper = outputNet,
            ingredientValueCopper = ingredientValue,
            gainPerCraftCopper = gainPerCraft,
            maxCrafts = maxCrafts,
            totalGainCopper = gainPerCraft * maxCrafts,
            requirements = requirements,
          }
        end
      end
    end
  end

  table.sort(craftOptions, function(left, right)
    if left.totalGainCopper ~= right.totalGainCopper then
      return left.totalGainCopper > right.totalGainCopper
    end
    if left.gainPerCraftCopper ~= right.gainPerCraftCopper then
      return left.gainPerCraftCopper > right.gainPerCraftCopper
    end
    if left.recipeName ~= right.recipeName then
      return left.recipeName < right.recipeName
    end
    return left.recipeID < right.recipeID
  end)

  return {
    rows = rows,
    craftOptions = craftOptions,
    bankKnown = bankKnown,
    materialCount = #rows,
  }
end

return Disposition
