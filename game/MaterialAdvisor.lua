local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local Model = ToDo.MaterialDisposition
if type(Model) ~= "table" then
  error("The material disposition model is unavailable.")
end

local Advisor = {}
ToDo.MaterialAdvisor = Advisor

local REFRESH_DELAY = 0.35
local REFRESH_EVENTS = {
  "BAG_UPDATE_DELAYED",
  "BANKFRAME_OPENED",
  "BANKFRAME_CLOSED",
  "PLAYERBANKSLOTS_CHANGED",
  "TRADE_SKILL_SHOW",
  "TRADE_SKILL_LIST_UPDATE",
  "NEW_RECIPE_LEARNED",
  "AUCTION_HOUSE_CLOSED",
  "GET_ITEM_INFO_RECEIVED",
}
local REFRESH_EVENT_SET = {}
for _, eventName in ipairs(REFRESH_EVENTS) do
  REFRESH_EVENT_SET[eventName] = true
end

local frame
local materialRows, craftRows = {}, {}
local dirty = true

local function finiteNumber(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function moneyText(value)
  if not finiteNumber(value) then return "—" end
  local copper = math.max(0, math.floor(value + 0.5))
  if copper >= 10000 then return string.format("%.2fg", copper / 10000) end
  if copper >= 100 then return string.format("%.2fs", copper / 100) end
  return tostring(copper) .. "c"
end

local function callOptional(game, methodName, ...)
  local method = type(game) == "table" and game[methodName]
  if type(method) ~= "function" then return nil end
  local ok, value = pcall(method, ...)
  if ok then return value end
end

local function characterKey(game)
  local guid = callOptional(game, "UnitGUID", "player")
  if type(guid) == "string" and guid ~= "" then return guid end
  local realm = callOptional(game, "GetRealmName") or ""
  local name = callOptional(game, "UnitName", "player") or "player"
  return tostring(realm) .. ":" .. tostring(name)
end

local function reservationTable(game)
  local database = FlowUpPlannerDB
  if type(database) ~= "table" then
    return nil, "FlowUpPlannerDB is unavailable; reserves cannot be saved."
  end
  database.materialAdvisorReservations =
    type(database.materialAdvisorReservations) == "table"
      and database.materialAdvisorReservations or {}
  local key = characterKey(game)
  if not key or key == ":" then
    return nil, "The current character could not be identified for saved reserves."
  end
  local allCharacters = database.materialAdvisorReservations
  allCharacters[key] = type(allCharacters[key]) == "table" and allCharacters[key] or {}
  return allCharacters[key]
end

local function readItemInfo(game, id)
  local lookup = type(game) == "table" and game.GetItemInfo
  if type(lookup) ~= "function" then
    local itemAPI = type(game) == "table" and game.C_Item
    lookup = type(itemAPI) == "table" and itemAPI.GetItemInfo
  end
  if type(lookup) ~= "function" then return nil, nil end
  local result = { pcall(lookup, id) }
  if not result[1] then
    return nil, nil, tostring(result[2])
  end

  local name, vendorPrice
  if type(result[2]) == "table" then
    local info = result[2]
    name = info.itemName or info.name
    vendorPrice = tonumber(info.sellPrice or info.sellPriceCopper)
  else
    name = result[2]
    vendorPrice = tonumber(result[12])
  end
  if type(name) ~= "string" or name == "" then name = nil end
  if not finiteNumber(vendorPrice) or vendorPrice < 0 then vendorPrice = nil end
  return name, vendorPrice
end

local function blacksmithingRecipeCount(recipes)
  local count = 0
  for _, recipe in pairs(type(recipes) == "table" and recipes or {}) do
    if Model.IsBlacksmithingRecipe(recipe) then count = count + 1 end
  end
  return count
end

local function captureData()
  local game = ToDo.Ports.Get("wow")
  if type(game) ~= "table" then
    return nil, "The WoW client is unavailable."
  end

  local catalog = ToDo.RecipeCatalog
  if type(catalog) ~= "table" or type(catalog.Get) ~= "function"
    or type(catalog.IsKnown) ~= "function" then
    return nil, "The character's recipe catalog is unavailable."
  end
  local recipes = catalog.Get()
  if type(recipes) ~= "table" then
    return nil, "The character's recipe catalog could not be read."
  end
  local knownRecipes = {}
  for key, recipe in pairs(recipes) do
    local id = type(recipe) == "table" and tonumber(recipe.recipeID) or tonumber(key)
    if id and catalog.IsKnown(id) then knownRecipes[id] = true end
  end

  local itemIDs = Model.ItemIDs(recipes, knownRecipes)
  local bags, bagError = ToDo.CharacterSnapshot.ReadBagItems(game, itemIDs)
  if type(bags) ~= "table" then
    return nil, "Could not read bag inventory: " .. tostring(bagError)
  end
  local reserves, reserveError = reservationTable(game)
  if type(reserves) ~= "table" then return nil, reserveError end

  local auctionator = ToDo.Ports.Get("auctionator")
  local auctionLookup = type(auctionator) == "table"
    and auctionator.GetAuctionPriceByItemID
  local prices, itemNames = {}, {}
  local missingAuctionPrices, missingItemInfo, itemInfoErrors = 0, 0, 0
  for _, id in ipairs(itemIDs) do
    local name, vendorPrice, infoError = readItemInfo(game, id)
    if name then itemNames[id] = name end
    if infoError then itemInfoErrors = itemInfoErrors + 1 end
    if not name or vendorPrice == nil then missingItemInfo = missingItemInfo + 1 end

    local auctionPrice
    if type(auctionLookup) == "function" then
      local ok, value = pcall(auctionLookup, "ToDoTracker", id)
      value = ok and tonumber(value) or nil
      if finiteNumber(value) and value > 0 then
        auctionPrice = value
      else
        missingAuctionPrices = missingAuctionPrices + 1
      end
    end
    prices[id] = { auction = auctionPrice, vendor = vendorPrice }
  end

  local bank = type(ToDo.BankSnapshot) == "function" and ToDo.BankSnapshot() or nil
  local bankItems = type(bank) == "table" and type(bank.items) == "table"
    and bank.items or nil
  local warnings = {}
  if blacksmithingRecipeCount(recipes) == 0 then
    warnings[#warnings + 1] = "Open Blacksmithing once to capture its recipe data."
  end
  if type(bankItems) ~= "table" then
    warnings[#warnings + 1] = "Open the bank to scan stock; estimates are withheld until then."
  else
    local scannedAt = tonumber(bank.scannedAt)
    if scannedAt and scannedAt > 0 then
      local timestamp = tostring(scannedAt)
      if type(date) == "function" then
        local ok, formatted = pcall(date, "%Y-%m-%d %H:%M", scannedAt)
        if ok and type(formatted) == "string" then timestamp = formatted end
      end
      warnings[#warnings + 1] = "Bank snapshot: " .. timestamp
        .. " (open the bank to refresh it)."
    else
      warnings[#warnings + 1] = "Bank snapshot is available; open the bank to refresh it."
    end
  end
  if type(auctionLookup) ~= "function" then
    warnings[#warnings + 1] = "Auctionator prices are unavailable."
  elseif missingAuctionPrices > 0 then
    warnings[#warnings + 1] = "AH prices are missing for " .. missingAuctionPrices
      .. " item(s); estimates may be incomplete."
  end
  if missingItemInfo > 0 then
    warnings[#warnings + 1] = "Item info is still missing for " .. missingItemInfo
      .. " item(s)."
  end
  if itemInfoErrors > 0 then
    warnings[#warnings + 1] = "Some item info lookups failed."
  end

  return {
    recipes = recipes,
    knownRecipes = knownRecipes,
    bagItems = bags,
    bankItems = bankItems,
    reserved = reserves,
    prices = prices,
    itemNames = itemNames,
    bankSnapshot = bank,
    warnings = warnings,
  }
end

local function setBackdrop(window)
  if type(BackdropTemplateMixin) == "table" and type(window.SetBackdrop) == "function" then
    window:SetBackdrop({
      bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 14,
      insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    window:SetBackdropColor(0.035, 0.045, 0.06, 0.96)
    window:SetBackdropBorderColor(0.3, 0.52, 0.52, 0.95)
    return
  end
  window.bg = window:CreateTexture(nil, "BACKGROUND")
  window.bg:SetAllPoints()
  window.bg:SetColorTexture(0.035, 0.045, 0.06, 0.96)
  window.edge = {}
  for _, side in ipairs({ "top", "bottom", "left", "right" }) do
    local edge = window:CreateTexture(nil, "BORDER")
    edge:SetTexture("Interface\\Buttons\\WHITE8X8")
    edge:SetColorTexture(0.3, 0.52, 0.52, 0.95)
    window.edge[side] = edge
  end
  window.edge.top:SetPoint("TOPLEFT")
  window.edge.top:SetPoint("TOPRIGHT")
  window.edge.top:SetHeight(1)
  window.edge.bottom:SetPoint("BOTTOMLEFT")
  window.edge.bottom:SetPoint("BOTTOMRIGHT")
  window.edge.bottom:SetHeight(1)
  window.edge.left:SetPoint("TOPLEFT")
  window.edge.left:SetPoint("BOTTOMLEFT")
  window.edge.left:SetWidth(1)
  window.edge.right:SetPoint("TOPRIGHT")
  window.edge.right:SetPoint("BOTTOMRIGHT")
  window.edge.right:SetWidth(1)
end

local function newLabel(parent, x, width, font, align)
  local label = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
  label:SetPoint("LEFT", parent, "LEFT", x, 0)
  label:SetWidth(width)
  label:SetJustifyH(align or "LEFT")
  label:SetWordWrap(false)
  return label
end

local function showItemTooltip(owner, id, name)
  if type(GameTooltip) ~= "table" then return end
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  if type(GameTooltip.SetItemByID) == "function" then
    GameTooltip:SetItemByID(id)
  else
    GameTooltip:AddLine(name or ("Item #" .. tostring(id)), 1, 1, 1)
  end
  GameTooltip:Show()
end

local function itemTooltip(row)
  local data = row.data
  if not data then return end
  showItemTooltip(row, data.itemID, data.name)
  GameTooltip:AddLine(" ")
  GameTooltip:AddLine("Bags: " .. data.bagCount
    .. "  Bank: " .. (data.bankCount == nil and "unknown" or data.bankCount))
  GameTooltip:AddLine("Manual plan reserve: " .. data.reservedCount)
  if data.surplusCount ~= nil then
    GameTooltip:AddLine("Unreserved surplus: " .. data.surplusCount)
  end
  if data.auctionUnitCopper then
    GameTooltip:AddLine("AH per item: " .. moneyText(data.auctionUnitCopper)
      .. " gross; " .. moneyText(data.auctionNetUnitCopper) .. " after 5% cut.")
  end
  if data.vendorUnitCopper ~= nil then
    GameTooltip:AddLine("Vendor per item: " .. moneyText(data.vendorUnitCopper))
  end
  GameTooltip:Show()
end

local function craftTooltip(row)
  local craft = row.data
  if not craft then return end
  GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
  GameTooltip:AddLine(craft.recipeName, 1, 1, 1, true)
  GameTooltip:AddLine("Craft up to " .. craft.maxCrafts
    .. " using unreserved stock.", 0.85, 0.85, 0.85, true)
  GameTooltip:AddLine("Output sale: " .. moneyText(craft.outputNetCopper)
    .. " via " .. (craft.saleSource == "auctionHouse"
      and "AH after 5% cut" or "vendor"), 0.7, 0.9, 0.8, true)
  GameTooltip:AddLine("Inputs' direct-sale value: "
    .. moneyText(craft.ingredientValueCopper) .. " per craft.", 0.85, 0.85, 0.85, true)
  GameTooltip:AddLine("Estimated gain: " .. moneyText(craft.gainPerCraftCopper)
    .. " each; " .. moneyText(craft.totalGainCopper)
    .. " total. Other craft rows may use the same stock.", 1, 0.82, 0.35, true)
  GameTooltip:AddLine(" ")
  for _, reagent in ipairs(craft.requirements) do
    GameTooltip:AddLine(reagent.count .. " x " .. reagent.name
      .. " (" .. moneyText(reagent.unitCopper) .. " each)", 0.85, 0.85, 0.85, true)
  end
  GameTooltip:Show()
end

local function currentReserve(id)
  local game = ToDo.Ports.Get("wow")
  local reserves = type(game) == "table" and reservationTable(game)
  if type(reserves) ~= "table" then return 0 end
  return tonumber(reserves[id] or reserves[tostring(id)]) or 0
end

local function saveReserve(id, value)
  local game = ToDo.Ports.Get("wow")
  local reserves, reason
  if type(game) == "table" then
    reserves, reason = reservationTable(game)
  end
  if type(reserves) ~= "table" then
    return false, reason or "The current character's reserves could not be saved."
  end
  if value > 0 then reserves[id] = value else reserves[id] = nil end
  return true
end

local function commitReserve(editBox)
  local id = editBox.itemID
  if not id then return end
  local value = math.max(0, math.floor(tonumber(editBox:GetText()) or 0))
  local previous = currentReserve(id)
  if value == previous then return end
  local saved, reason = saveReserve(id, value)
  if not saved then
    if frame and frame.status then frame.status:SetText(tostring(reason)) end
    editBox:SetText(tostring(previous))
    return
  end
  if frame then Advisor.Refresh() end
end

local function createMaterialRow(parent)
  local row = CreateFrame("Frame", nil, parent)
  row:SetSize(610, 28)
  row:EnableMouse(true)
  row.name = newLabel(row, 8, 188)
  row.bags = newLabel(row, 202, 38, "GameFontHighlightSmall", "CENTER")
  row.bank = newLabel(row, 242, 38, "GameFontHighlightSmall", "CENTER")
  row.surplus = newLabel(row, 345, 48, "GameFontHighlightSmall", "CENTER")
  row.ah = newLabel(row, 402, 72, "GameFontHighlightSmall", "RIGHT")
  row.vendor = newLabel(row, 480, 72, "GameFontHighlightSmall", "RIGHT")
  row.reserve = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
  row.reserve:SetSize(48, 20)
  row.reserve:SetPoint("LEFT", row, "LEFT", 286, 0)
  row.reserve:SetAutoFocus(false)
  row.reserve:SetNumeric(true)
  row.reserve:SetMaxLetters(9)
  row.reserve:SetJustifyH("CENTER")
  row.reserve:SetScript("OnEnterPressed", function(self)
    commitReserve(self)
    self:ClearFocus()
  end)
  row.reserve:SetScript("OnEditFocusLost", commitReserve)
  row:SetScript("OnEnter", function(self) itemTooltip(self) end)
  row:SetScript("OnLeave", function()
    if type(GameTooltip) == "table" then GameTooltip:Hide() end
  end)
  return row
end

local function createCraftRow(parent)
  local row = CreateFrame("Frame", nil, parent)
  row:SetSize(350, 30)
  row:EnableMouse(true)
  row.name = newLabel(row, 8, 205)
  row.crafts = newLabel(row, 216, 48, "GameFontHighlightSmall", "CENTER")
  row.gain = newLabel(row, 270, 72, "GameFontHighlightSmall", "RIGHT")
  row:SetScript("OnEnter", function(self) craftTooltip(self) end)
  row:SetScript("OnLeave", function()
    if type(GameTooltip) == "table" then GameTooltip:Hide() end
  end)
  return row
end

local function renderMaterials(rows, bankKnown)
  for _, row in ipairs(materialRows) do row:Hide() end
  for index, data in ipairs(rows) do
    local row = materialRows[index]
    if not row then
      row = createMaterialRow(frame.materialContent)
      materialRows[index] = row
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", frame.materialContent, "TOPLEFT", 0, -((index - 1) * 28))
    row.itemID, row.data = data.itemID, data
    row.name:SetText(data.name)
    row.bags:SetText(tostring(data.bagCount))
    row.bank:SetText(bankKnown and tostring(data.bankCount) or "?")
    row.surplus:SetText(bankKnown and tostring(data.surplusCount) or "?")
    row.ah:SetText(data.auctionNetTotalCopper ~= nil
      and moneyText(data.auctionNetTotalCopper) or "—")
    row.vendor:SetText(data.vendorTotalCopper ~= nil
      and moneyText(data.vendorTotalCopper) or "—")
    if type(row.reserve.HasFocus) ~= "function" or not row.reserve:HasFocus() then
      row.reserve:SetText(tostring(data.reservedCount))
    end
    if data.reserveShortfall and data.reserveShortfall > 0 then
      row.surplus:SetTextColor(1, 0.35, 0.35)
    elseif data.surplusCount and data.surplusCount > 0 then
      row.surplus:SetTextColor(0.55, 1, 0.6)
    else
      row.surplus:SetTextColor(1, 1, 1)
    end
    row:Show()
  end
  frame.materialEmpty:SetText(bankKnown
    and "No stored Blacksmithing materials found."
    or "No matching bag stock; the bank has not been scanned.")
  frame.materialEmpty:SetShown(#rows == 0)
  frame.materialContent:SetHeight(math.max(1, #rows * 28))
  frame.materialScroll:SetVerticalScroll(0)
end

local function renderCrafts(crafts, bankKnown)
  for _, row in ipairs(craftRows) do row:Hide() end
  for index, data in ipairs(crafts) do
    local row = craftRows[index]
    if not row then
      row = createCraftRow(frame.craftContent)
      craftRows[index] = row
    end
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", frame.craftContent, "TOPLEFT", 0, -((index - 1) * 30))
    row.data = data
    row.name:SetText(data.recipeName)
    row.crafts:SetText(tostring(data.maxCrafts))
    row.gain:SetText(moneyText(data.totalGainCopper))
    row:Show()
  end
  frame.craftEmpty:SetText(bankKnown
    and "No profitable craft fits current unreserved stock."
    or "Scan the bank to evaluate craft opportunities.")
  frame.craftEmpty:SetShown(#crafts == 0)
  frame.craftContent:SetHeight(math.max(1, #crafts * 30))
  frame.craftScroll:SetVerticalScroll(0)
end

function Advisor.Refresh()
  if not frame then return false, "The Materials window has not been created." end
  local input, reason = captureData()
  if not input then
    dirty = true
    renderMaterials({}, false)
    renderCrafts({}, false)
    frame.status:SetText(tostring(reason))
    frame.status:SetTextColor(1, 0.45, 0.35)
    if type(ToDo.LogDiagnostic) == "function" then
      ToDo.LogDiagnostic("Materials advisor", tostring(reason))
    end
    return false, reason
  end
  local result, buildError = Model.Build(input)
  if type(result) ~= "table" then
    dirty = true
    renderMaterials({}, false)
    renderCrafts({}, false)
    frame.status:SetText(tostring(buildError))
    frame.status:SetTextColor(1, 0.45, 0.35)
    return false, buildError
  end

  renderMaterials(result.rows, result.bankKnown)
  renderCrafts(result.craftOptions, result.bankKnown)
  frame.status:SetText(table.concat(input.warnings, "\n"))
  frame.status:SetTextColor(#input.warnings > 0 and 1 or 0.55,
    #input.warnings > 0 and 0.82 or 1,
    #input.warnings > 0 and 0.35 or 0.6)
  dirty = false
  return true
end

local function createWindow()
  if frame then return frame end
  local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
  if template then
    frame = CreateFrame("Frame", "ToDoTrackerMaterialAdvisor", UIParent, template)
  else
    frame = CreateFrame("Frame", "ToDoTrackerMaterialAdvisor", UIParent)
  end
  frame:SetSize(1040, 650)
  frame:SetPoint("CENTER", UIParent, "CENTER")
  frame:SetFrameStrata("DIALOG")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  setBackdrop(frame)

  frame.header = CreateFrame("Frame", nil, frame)
  frame.header:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -8)
  frame.header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -8, -8)
  frame.header:SetHeight(38)
  frame.header:EnableMouse(true)
  frame.header:RegisterForDrag("LeftButton")
  frame.header:SetScript("OnDragStart", function() frame:StartMoving() end)
  frame.header:SetScript("OnDragStop", function() frame:StopMovingOrSizing() end)
  frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  frame.title:SetPoint("LEFT", frame.header, "LEFT", 10, 0)
  frame.title:SetText("Blacksmithing Materials")
  frame.title:SetTextColor(0.45, 0.9, 0.8)
  frame.close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -3, -3)
  frame.refresh = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
  frame.refresh:SetSize(82, 22)
  frame.refresh:SetPoint("RIGHT", frame.close, "LEFT", -3, 0)
  frame.refresh:SetText("Refresh")
  frame.refresh:SetScript("OnClick", Advisor.Refresh)

  frame.description = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.description:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -50)
  frame.description:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
  frame.description:SetJustifyH("LEFT")
  frame.description:SetText(
    "Set Reserve to protect OneForAll plan materials. AH totals include the 5% cut; craft gains compare output sale with selling inputs directly.")
  frame.description:SetTextColor(0.8, 0.84, 0.88)
  frame.status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.status:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -72)
  frame.status:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
  frame.status:SetHeight(42)
  frame.status:SetJustifyH("LEFT")
  frame.status:SetJustifyV("TOP")
  frame.status:SetWordWrap(true)

  frame.materialHeading = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.materialHeading:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -120)
  frame.materialHeading:SetText("Material stock")
  frame.materialHeading:SetTextColor(0.45, 0.9, 0.8)
  frame.craftHeading = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.craftHeading:SetPoint("TOPLEFT", frame, "TOPLEFT", 662, -120)
  frame.craftHeading:SetText("Profitable known recipes")
  frame.craftHeading:SetTextColor(0.45, 0.9, 0.8)

  local columnHeaders = {
    { "Material", 22, 188, "LEFT" },
    { "Bags", 216, 38, "CENTER" },
    { "Bank", 256, 38, "CENTER" },
    { "Reserve", 299, 48, "CENTER" },
    { "Surplus", 357, 48, "CENTER" },
    { "AH net", 416, 72, "RIGHT" },
    { "Vendor", 494, 72, "RIGHT" },
  }
  for _, item in ipairs(columnHeaders) do
    local label = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", frame, "TOPLEFT", item[2], -140)
    label:SetWidth(item[3])
    label:SetJustifyH(item[4])
    label:SetText(item[1])
    label:SetTextColor(0.72, 0.78, 0.82)
  end
  local craftHeaders = {
    { "Recipe", 670, 196, "LEFT" },
    { "Crafts", 882, 48, "CENTER" },
    { "Est. gain", 938, 72, "RIGHT" },
  }
  for _, item in ipairs(craftHeaders) do
    local label = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", frame, "TOPLEFT", item[2], -140)
    label:SetWidth(item[3])
    label:SetJustifyH(item[4])
    label:SetText(item[1])
    label:SetTextColor(0.72, 0.78, 0.82)
  end

  frame.materialScroll = CreateFrame(
    "ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  frame.materialScroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -154)
  frame.materialScroll:SetSize(620, 474)
  frame.materialContent = CreateFrame("Frame", nil, frame.materialScroll)
  frame.materialContent:SetSize(610, 1)
  frame.materialScroll:SetScrollChild(frame.materialContent)
  frame.materialEmpty = frame.materialContent:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  frame.materialEmpty:SetPoint("TOPLEFT", frame.materialContent, "TOPLEFT", 8, -8)
  frame.materialEmpty:SetText("No stored Blacksmithing materials found.")
  frame.materialEmpty:SetTextColor(0.7, 0.75, 0.8)

  frame.craftScroll = CreateFrame(
    "ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
  frame.craftScroll:SetPoint("TOPLEFT", frame, "TOPLEFT", 658, -154)
  frame.craftScroll:SetSize(364, 474)
  frame.craftContent = CreateFrame("Frame", nil, frame.craftScroll)
  frame.craftContent:SetSize(350, 1)
  frame.craftScroll:SetScrollChild(frame.craftContent)
  frame.craftEmpty = frame.craftContent:CreateFontString(
    nil, "OVERLAY", "GameFontHighlightSmall")
  frame.craftEmpty:SetPoint("TOPLEFT", frame.craftContent, "TOPLEFT", 8, -8)
  frame.craftEmpty:SetWidth(330)
  frame.craftEmpty:SetWordWrap(true)
  frame.craftEmpty:SetText("No profitable craft fits current unreserved stock.")
  frame.craftEmpty:SetTextColor(0.7, 0.75, 0.8)
  frame:SetScript("OnShow", function()
    if dirty then Advisor.Refresh() end
  end)
  frame:SetScript("OnHide", function() dirty = true end)
  frame:Hide()
  UISpecialFrames = UISpecialFrames or {}
  UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerMaterialAdvisor"
  return frame
end

function Advisor.Open()
  local window = createWindow()
  window:Show()
  window:Raise()
end

function Advisor.Toggle()
  local window = createWindow()
  if window:IsShown() then
    window:Hide()
  else
    window:Show()
    window:Raise()
  end
end

function Advisor.CreateRefreshEventHandler(schedule, isOpen, refresh, markDirty)
  assert(type(schedule) == "function", "schedule must be a function")
  assert(type(isOpen) == "function", "isOpen must be a function")
  assert(type(refresh) == "function", "refresh must be a function")
  assert(type(markDirty) == "function", "markDirty must be a function")
  local pending = false
  return function(eventName)
    if not REFRESH_EVENT_SET[eventName] then return false end
    if not isOpen() then
      markDirty(eventName)
      return true
    end
    if pending then return true end
    pending = true
    local function run()
      pending = false
      if isOpen() then refresh(eventName) else markDirty(eventName) end
    end
    local scheduled = schedule(REFRESH_DELAY, run, "materials advisor refresh")
    if scheduled == false then run() end
    return true
  end
end

local function isOpen()
  return frame ~= nil and frame:IsShown()
end

local function refreshEvent(eventName)
  if isOpen() then
    Advisor.Refresh()
  else
    dirty = true
  end
end

local refreshEventHandler

local function handleEvent(eventName)
  return refreshEventHandler(eventName)
end

local function markDirty()
  dirty = true
end

refreshEventHandler = Advisor.CreateRefreshEventHandler(
  function(delay, callback, label) return ToDo.Ports.After(delay, callback, label) end,
  isOpen,
  refreshEvent,
  markDirty)

Advisor.HandleEvent = handleEvent
Advisor.RefreshEvents = REFRESH_EVENTS

if type(ToDo.Ports) == "table" and type(ToDo.Ports.RegisterEvents) == "function" then
  local failures = ToDo.Ports.RegisterEvents(REFRESH_EVENTS, handleEvent)
  Advisor.EventRegistrationFailures = failures
  if #failures > 0 and type(ToDo.LogDiagnostic) == "function" then
    for _, failure in ipairs(failures) do
      ToDo.LogDiagnostic("Materials advisor",
        "Could not register " .. tostring(failure.eventName)
          .. ": " .. tostring(failure.error))
    end
  end
end

return Advisor
