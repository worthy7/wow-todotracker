local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local RecipeTasks = {}
ToDo.TaskExplorerRecipes = RecipeTasks

local function finiteNumber(value)
  return type(value) == "number" and value - value == 0
end

local function normalizeRecipeName(name)
  return type(name) == "string" and name:match("^%s*(.-)%s*$"):lower() or nil
end

local function recipeNameFromItemName(name)
  if type(name) ~= "string" then return nil end
  local colon, separatorLength = name:find(": ", 1, true), 2
  if not colon then
    colon, separatorLength = name:find("：", 1, true), 3
  end
  if not colon then return nil end
  local suffix = name:sub(colon + separatorLength):match("^%s*(.-)%s*$")
  return suffix ~= "" and suffix or nil
end

local function professionForRecipe(professions, recipe)
  local professionID = tonumber(recipe.professionID)
  if not professionID then return nil end
  local professionName = normalizeRecipeName(recipe.professionName)
  for key, profession in pairs(professions) do
    if type(profession) == "table" then
      if tonumber(key) == professionID or tonumber(profession.skillLine) == professionID
        or professionName and normalizeRecipeName(profession.name) == professionName then
        return profession
      end
    elseif tonumber(key) == professionID then
      return {}
    end
  end
end

local function professionIsAvailable(professions, recipe)
  return professionForRecipe(professions, recipe) ~= nil
end

local function normalizeRecipeGoalSelection(value)
  if value == nil then return nil end
  if type(value) ~= "table" then
    return nil, "Recipe goal selection must be a table of recipe IDs."
  end
  local selected = {}
  for key, valueOrSelected in pairs(value) do
    local recipeID
    if valueOrSelected == true then
      recipeID = tonumber(key)
    elseif valueOrSelected == false then
      recipeID = nil
    else
      recipeID = tonumber(valueOrSelected)
    end
    if recipeID ~= nil then
      if not finiteNumber(recipeID) or recipeID <= 0 or recipeID ~= math.floor(recipeID) then
        return nil, "Recipe goal selection contains an invalid recipe ID."
      end
      selected[recipeID] = true
    elseif valueOrSelected ~= false then
      return nil, "Recipe goal selection contains an invalid recipe ID."
    end
  end
  return selected
end

local function selectedRecipe(selected, recipeID)
  return selected == nil or selected[recipeID] == true
    or selected[tostring(recipeID)] == true
end

local function isBlacklistedRecipe(recipeID)
  local blacklist = ToDo.RecipeBlacklist
  return type(blacklist) == "table"
    and type(blacklist.IsBlacklisted) == "function"
    and blacklist.IsBlacklisted(recipeID) == true
end

local function recipeWorkBreakdown(
    itemID, acquisitionRouteKey, learnRouteKey, itemInBags, itemInBank,
    routeCandidates, blockedBy)
  local acquisition
  if itemInBags then
    acquisition = {
      kind = "any",
      children = {
        {
          kind = "quantity",
          itemID = itemID,
          required = 1,
          sources = { "bags" },
        },
        { kind = "action", actionID = learnRouteKey },
      },
    }
  elseif itemInBank then
    acquisition = {
      kind = "any",
      children = {
        { kind = "action", actionID = acquisitionRouteKey, source = "bank" },
        { kind = "action", actionID = learnRouteKey },
      },
    }
  else
    local alternatives = {}
    for index, candidate in ipairs(routeCandidates) do
      alternatives[index] = {
        kind = "action",
        actionID = acquisitionRouteKey,
        source = candidate.itemSourceCategory or "vendor",
        location = candidate,
      }
    end
    alternatives[#alternatives + 1] = {
      kind = "action",
      actionID = learnRouteKey,
    }
    acquisition = { kind = "any", children = alternatives }
  end
  acquisition.blockedBy = blockedBy
  return {
    kind = "all",
    children = {
      acquisition,
      { kind = "action", actionID = learnRouteKey },
    },
  }
end

local function itemVendorPrice(data, item, itemID, candidates)
  local prices = type(data.vendorPricesByItem) == "table" and data.vendorPricesByItem
  local price = prices and (prices[itemID] or prices[tostring(itemID)])
  price = finiteNumber(price) and price or tonumber(item.vendorPriceCopper)
  if finiteNumber(price) and price >= 0 then return price end
  local minimum, allKnown
  allKnown = #candidates > 0
  for _, candidate in ipairs(candidates) do
    local candidatePrice = tonumber(candidate.vendorPriceCopper or candidate.priceCopper)
    if not finiteNumber(candidatePrice) or candidatePrice < 0 then
      allKnown = false
    elseif minimum == nil or candidatePrice < minimum then
      minimum = candidatePrice
    end
  end
  return allKnown and minimum or nil
end

local function eventVendorUnavailable(data, point)
  local npcID = type(point) == "table" and tonumber(point.vendorNPCID)
  local unavailable = type(data) == "table"
    and data.eventUnavailableVendorNPCIDs
  return npcID ~= nil and type(unavailable) == "table"
    and (unavailable[npcID] == true or unavailable[tostring(npcID)] == true)
end

local function availableVendorPoints(data, points)
  local available, excludedCount = {}, 0
  for _, point in ipairs(type(points) == "table" and points or {}) do
    if eventVendorUnavailable(data, point) then
      excludedCount = excludedCount + 1
    else
      available[#available + 1] = point
    end
  end
  return available, excludedCount
end

local function allItemVendorsEventUnavailable(data, item)
  local npcIDs = type(item) == "table" and item.vendorNPCIDs
  local unavailable = type(data) == "table"
    and data.eventUnavailableVendorNPCIDs
  if type(npcIDs) ~= "table" or #npcIDs == 0 or type(unavailable) ~= "table" then
    return false
  end
  for _, rawNPCID in ipairs(npcIDs) do
    local npcID = tonumber(rawNPCID)
    if not npcID or (unavailable[npcID] ~= true
      and unavailable[tostring(npcID)] ~= true) then
      return false
    end
  end
  return true
end

function RecipeTasks.BuildRecipeVendorRows(data, taskZoneName)
  local rows, zones = {}, {}
  if type(data) ~= "table" then return rows, zones end
  local selectedRecipeIDs, selectionError =
    normalizeRecipeGoalSelection(data.selectedRecipeIDs)
  if selectionError then return rows, zones, selectionError end
  local recipes = type(data.recipes) == "table" and data.recipes or {}
  local known = type(data.knownRecipes) == "table" and data.knownRecipes or {}
  local professions = type(data.professions) == "table" and data.professions or {}
  local recipesByName = {}
  for key, recipe in pairs(recipes) do
    if type(recipe) == "table" then
      local recipeID = tonumber(recipe.recipeID or key)
      local name = normalizeRecipeName(recipe.name)
      if recipeID and name and known[recipeID] ~= true and known[tostring(recipeID)] ~= true
        and not isBlacklistedRecipe(recipeID)
        and selectedRecipe(selectedRecipeIDs, recipeID)
        and professionIsAvailable(professions, recipe) then
        local matches = recipesByName[name] or {}
        recipesByName[name] = matches
        matches[#matches + 1] = { recipeID = recipeID, recipe = recipe }
      end
    end
  end

  local seen, seenRoutePoints = {}, {}
  for _, item in ipairs(type(data.items) == "table" and data.items or {}) do
    local itemID = type(item) == "table" and tonumber(item.itemID or item.id)
    local recipeName = type(item) == "table" and recipeNameFromItemName(item.name)
    local matches = recipeName and recipesByName[normalizeRecipeName(recipeName)]
    if itemID and type(matches) == "table" then
      local vendorPoints = type(data.vendorPointsForItem) == "function"
        and data.vendorPointsForItem(itemID)
        or type(data.vendorPointsByItem) == "table" and data.vendorPointsByItem[itemID]
        or {}
      local availablePoints = availableVendorPoints(data, vendorPoints)
      for _, point in ipairs(availablePoints) do
        if type(point) == "table" then
          local rawZone = point.mapID or point.zone
          local numericZone = tonumber(rawZone)
          local zoneID, zoneName
          if finiteNumber(numericZone) and numericZone >= 0
            and numericZone == math.floor(numericZone) then
            zoneID = tostring(numericZone)
            zoneName = type(taskZoneName) == "function"
              and taskZoneName({ zone = numericZone }) or nil
            zoneName = type(zoneName) == "string" and zoneName ~= ""
              and zoneName or "Unknown zone"
          elseif type(rawZone) == "string" and rawZone ~= "" then
            zoneID, zoneName = "name:" .. rawZone, rawZone
          end
          if zoneID then
            zones[zoneID] = zoneName
            local vendorName = point.targetName or point.name or "Vendor"
            for _, match in ipairs(matches) do
              local uniqueKey = table.concat({
                zoneID, tostring(match.recipeID), tostring(itemID), tostring(vendorName),
              }, "|")
              local row = seen[uniqueKey]
              if not row then
                local professionName = match.recipe.professionName or "profession"
                row = {
                  taskID = uniqueKey,
                  zoneID = zoneID,
                  zone = zoneName,
                  phase = "Buy recipe",
                  quest = item.name,
                  taskKind = "recipeVendorReminder",
                  statusText = "Not learned",
                  location = vendorName,
                  hasLocation = true,
                  requirements = professionName,
                  plannerDetails = "Learn this recipe to craft " .. tostring(match.recipe.name) .. ".",
                  recipeID = match.recipeID,
                  recipeName = match.recipe.name,
                  recipeItemID = itemID,
                  vendorName = vendorName,
                  routeCandidates = {},
                }
                seen[uniqueKey] = row
                seenRoutePoints[uniqueKey] = {}
                rows[#rows + 1] = row
              end
              if finiteNumber(point.c) and finiteNumber(point.x) and finiteNumber(point.y) then
                local pointKey = table.concat({
                  tostring(point.c), tostring(point.x), tostring(point.y),
                  tostring(point.mapID or point.zone or ""),
                }, "|")
                if not seenRoutePoints[uniqueKey][pointKey] then
                  seenRoutePoints[uniqueKey][pointKey] = true
                  row.routeCandidates[#row.routeCandidates + 1] = point
                end
              end
            end
          end
        end
      end
    end
  end
  return rows, zones
end

function RecipeTasks.BuildRecipeGoalRows(data)
  local rows = {}
  if type(data) ~= "table" then return rows end
  local selectedRecipeIDs, selectionError =
    normalizeRecipeGoalSelection(data.selectedRecipeIDs)
  if selectionError then return nil, selectionError end
  local recipes = type(data.recipes) == "table" and data.recipes or {}
  local known = type(data.knownRecipes) == "table" and data.knownRecipes or {}
  local professions = type(data.professions) == "table" and data.professions or {}
  local allowEarlyAcquisition = data.allowEarlyRecipeAcquisition == true
  rows[#rows + 1] = {
    taskID = "recipe-goal-setting:early-acquisition",
    recipeName = "Early acquisition",
    professionName = "All recipes",
    skillText = "Before skill requirement",
    statusText = allowEarlyAcquisition and "On" or "Off",
    recipeGoalAction = "early",
    recipeGoalActionLabel = allowEarlyAcquisition and "Disable" or "Allow",
    selected = allowEarlyAcquisition,
    plannerDetails = "Allow recipe acquisition before the profession skill requirement is met.",
  }
  local recipesByName = {}
  for key, recipe in pairs(recipes) do
    if type(recipe) == "table" then
      local recipeID = tonumber(recipe.recipeID or key)
      local name = normalizeRecipeName(recipe.name)
      if recipeID and name and known[recipeID] ~= true and known[tostring(recipeID)] ~= true
        and not isBlacklistedRecipe(recipeID)
        and professionIsAvailable(professions, recipe) then
        local matches = recipesByName[name] or {}
        recipesByName[name] = matches
        matches[#matches + 1] = { recipeID = recipeID, recipe = recipe }
      end
    end
  end

  local seen = {}
  for _, item in ipairs(type(data.items) == "table" and data.items or {}) do
    local itemID = type(item) == "table" and tonumber(item.itemID or item.id)
    local recipeName = type(item) == "table" and recipeNameFromItemName(item.name)
    local matches = recipeName and recipesByName[normalizeRecipeName(recipeName)]
    if itemID and type(matches) == "table" then
      for _, match in ipairs(matches) do
        local key = tostring(match.recipeID) .. ":" .. tostring(itemID)
        if not seen[key] then
          seen[key] = true
          local recipe = match.recipe
          local profession = professionForRecipe(professions, recipe) or {}
          local requiredSkill = tonumber(recipe.requiredSkill)
          local currentSkill = tonumber(profession.skill or profession.value)
          local included = selectedRecipe(selectedRecipeIDs, match.recipeID)
          local skillText = requiredSkill
            and (tostring(currentSkill or "Unknown") .. " / " .. tostring(requiredSkill))
            or "Requirement unavailable"
          rows[#rows + 1] = {
            taskID = "recipe-goal:" .. key,
            recipeID = match.recipeID,
            recipeName = recipe.name,
            itemID = itemID,
            itemName = item.name,
            professionName = recipe.professionName or "Profession",
            skillText = skillText,
            statusText = selectedRecipeIDs == nil and "Included · all"
              or included and "Selected" or "Not selected",
            recipeGoalAction = selectedRecipeIDs == nil and "only" or "toggle",
            recipeGoalActionLabel = selectedRecipeIDs == nil and "Select only"
              or included and "Remove" or "Add",
            selected = included,
            plannerDetails = "Choose whether this unlearned vendor recipe is a Task List goal.",
          }
        end
      end
    end
  end
  table.sort(rows, function(first, second)
    if (first.recipeGoalAction == "early") ~= (second.recipeGoalAction == "early") then
      return first.recipeGoalAction == "early"
    end
    local firstName = tostring(first.recipeName or ""):lower()
    local secondName = tostring(second.recipeName or ""):lower()
    if firstName == secondName then return first.recipeID < second.recipeID end
    return firstName < secondName
  end)
  return rows
end

local function changeRecipeGoalSelection(recipeID, action)
  local routeAnalysis = ToDo.RouteAnalysis
  local settings = type(routeAnalysis) == "table"
    and type(routeAnalysis.GetSettings) == "function"
    and routeAnalysis.GetSettings() or nil
  if type(settings) ~= "table" then
    return false, "Saved recipe goal settings are unavailable."
  end

  if action == "all" then
    settings.recipeGoalMode = "all"
    settings.selectedRecipeIDs = {}
  elseif action == "early" then
    settings.allowEarlyRecipeAcquisition = settings.allowEarlyRecipeAcquisition ~= true
  else
    recipeID = tonumber(recipeID)
    if not recipeID or recipeID <= 0 or recipeID ~= math.floor(recipeID) then
      return false, "The selected recipe ID is invalid."
    end
    local selected = {}
    for id, enabled in pairs(type(settings.selectedRecipeIDs) == "table"
        and settings.selectedRecipeIDs or {}) do
      if enabled == true then selected[tonumber(id) or id] = true end
    end
    if action == "only" or settings.recipeGoalMode ~= "selected" then
      selected = { [recipeID] = true }
    elseif selected[recipeID] then
      selected[recipeID] = nil
    else
      selected[recipeID] = true
    end
    settings.recipeGoalMode = "selected"
    settings.selectedRecipeIDs = selected
  end

  if type(ToDo.RouteSettings) ~= "table"
    or type(ToDo.RouteSettings.NormalizeInPlace) ~= "function" then
    return false, "Recipe goal settings cannot be normalized."
  end
  local _, warning = ToDo.RouteSettings.NormalizeInPlace(settings)
  if warning and type(ToDo.LogDiagnostic) == "function" then
    ToDo.LogDiagnostic("Recipe goal selection", warning)
  end
  if type(ToDo.RefreshRecipeTaskListWorkflows) == "function" then
    ToDo.RefreshRecipeTaskListWorkflows(nil, nil, nil, true)
  end
  local taskExplorer = ToDo.TaskExplorer
  if type(taskExplorer) == "table" and type(taskExplorer.Refresh) == "function" then
    taskExplorer.Refresh()
  end
  return true
end

RecipeTasks.ChangeRecipeGoalSelection = changeRecipeGoalSelection

function RecipeTasks.BuildRecipeVendorTasks(data, taskZoneName, bagItems, bankItems)
  local tasks, workflows, unrouteableCount = {}, {}, 0
  if type(data) ~= "table" then return tasks end
  local selectedRecipeIDs, selectionError =
    normalizeRecipeGoalSelection(data.selectedRecipeIDs)
  if selectionError then return tasks, selectionError end
  local locationModel = ToDo.TaskLocation
  if type(locationModel) ~= "table" then
    return tasks, "Shared task location support is unavailable."
  end
  local currentLocation = locationModel.Current()
  local currentRouteFields, currentRouteError =
    locationModel.RouteFields(currentLocation)
  if not currentRouteFields then return tasks, currentRouteError end
  local recipeDefinitions = type(data.recipes) == "table" and data.recipes or {}
  local knownRecipes = type(data.knownRecipes) == "table" and data.knownRecipes or {}
  local professions = type(data.professions) == "table" and data.professions or {}
  local recipesByName = {}
  for key, recipe in pairs(recipeDefinitions) do
    if type(recipe) == "table" then
      local recipeID = tonumber(recipe.recipeID or key)
      local normalizedName = normalizeRecipeName(recipe.name)
      if recipeID and normalizedName
        and knownRecipes[recipeID] ~= true and knownRecipes[tostring(recipeID)] ~= true
        and not isBlacklistedRecipe(recipeID)
        and selectedRecipe(selectedRecipeIDs, recipeID)
        and professionIsAvailable(professions, recipe) then
        local matches = recipesByName[normalizedName] or {}
        recipesByName[normalizedName] = matches
        matches[#matches + 1] = { recipeID = recipeID, recipe = recipe }
      end
    end
  end

  local function sourceCandidates(itemID)
    local sourceData = type(data.itemSourcesForItem) == "function"
      and data.itemSourcesForItem(itemID)
      or type(data.itemSourcesByItem) == "table" and data.itemSourcesByItem[itemID]
    local rules = ToDo.QuestObjectiveRules
    if type(sourceData) == "table" and type(rules) == "table"
      and type(rules.ItemSourceCandidates) == "function" then
      local candidates, details = rules.ItemSourceCandidates(
        sourceData, { "auctionHouse", "vendor" })
      if type(candidates) == "table" then
        local routeCandidates, shoppingCandidates = {}, {}
        local routeDetails, shoppingDetails = {}, {}
        for _, point in ipairs(candidates) do
          local target = point.itemSourceCategory == "auctionHouse"
            and shoppingCandidates or routeCandidates
          target[#target + 1] = point
        end
        for category, rows in pairs(type(details) == "table" and details or {}) do
          local target = category == "auctionHouse" and shoppingDetails or routeDetails
          target[category] = rows
        end
        return routeCandidates, shoppingCandidates, routeDetails, shoppingDetails
      end
    end

    local vendorPoints = type(data.vendorPointsForItem) == "function"
      and data.vendorPointsForItem(itemID)
      or type(data.vendorPointsByItem) == "table" and data.vendorPointsByItem[itemID]
      or {}
    local candidates = {}
    for _, point in ipairs(type(vendorPoints) == "table" and vendorPoints or {}) do
      if type(point) == "table" and finiteNumber(point.c)
        and finiteNumber(point.x) and finiteNumber(point.y) then
        local candidate = {}
        for field, value in pairs(point) do candidate[field] = value end
        candidate.itemSourceCategory = "vendor"
        candidates[#candidates + 1] = candidate
      end
    end
    return candidates, {}, { vendor = {} }, {}
  end

  for _, item in ipairs(type(data.items) == "table" and data.items or {}) do
    local itemID = type(item) == "table" and tonumber(item.itemID or item.id)
    local recipeName = type(item) == "table" and recipeNameFromItemName(item.name)
    local matches = recipeName and recipesByName[normalizeRecipeName(recipeName)]
    if itemID and type(matches) == "table" then
      for _, match in ipairs(matches) do
        local recipe = match.recipe
        local profession = professionForRecipe(professions, recipe) or {}
        local requiredSkill = tonumber(recipe.requiredSkill)
        if requiredSkill ~= nil
          and (not finiteNumber(requiredSkill) or requiredSkill <= 0
            or requiredSkill ~= math.floor(requiredSkill)) then
          return nil, "Recipe " .. tostring(match.recipeID)
            .. " has an invalid profession skill requirement."
        end
        local currentSkill = tonumber(profession.skill or profession.value)
        local skillBlocked = requiredSkill ~= nil
          and (not finiteNumber(currentSkill) or currentSkill < requiredSkill)
        local allowEarlyAcquisition = data.allowEarlyRecipeAcquisition == true
        local acquisitionSkillBlocked = skillBlocked and not allowEarlyAcquisition
        local workflowKey = tostring(match.recipeID) .. ":" .. tostring(itemID)
        if not workflows[workflowKey] then
          local itemName = tostring(item.name or "Recipe")
          local recipeTitle = tostring(recipe.name or recipeName)
          local professionName = tostring(recipe.professionName
            or recipe.profession or recipe.skillName or "Profession")
          local parentRouteKey = "recipe-learn:" .. workflowKey
          local itemCount = type(bagItems) == "table"
            and tonumber(bagItems[itemID] or bagItems[tostring(itemID)]) or nil
          local itemInBags = itemCount ~= nil and itemCount > 0 or false
          local bankCount
          if type(bankItems) == "table" then
            bankCount = tonumber(bankItems[itemID] or bankItems[tostring(itemID)]) or 0
          elseif type(ToDo.BankItemCount) == "function" then
            bankCount = tonumber(ToDo.BankItemCount(itemID)) or 0
          else
            bankCount = 0
          end
          local itemInBank = not itemInBags and bankCount > 0
          local resolution = itemInBags and "bags"
            or itemInBank and "bank" or "external"
          local learningObjectiveText = itemInBags
            and ("Use " .. itemName .. " from your bags to learn " .. recipeTitle .. ".")
            or itemInBank
              and ("Take " .. itemName .. " from your bank and use it to learn "
                .. recipeTitle .. ".")
              or ("Get " .. itemName .. " to learn " .. recipeTitle .. ".")
          local learningProgressText = itemInBags
            and "Use the item from your bags."
            or itemInBank and "Take the recipe item from your bank to continue."
            or "Get the recipe item to continue."
          local routeCandidates, shoppingCandidates = {}, {}
          local sourceDetails, shoppingDetails = {}, {}
          local bankPoint
          if resolution == "external" then
            routeCandidates, shoppingCandidates, sourceDetails, shoppingDetails =
              sourceCandidates(itemID)
            local excludedVendorCount
            routeCandidates, excludedVendorCount =
              availableVendorPoints(data, routeCandidates)
            if excludedVendorCount > 0 then sourceDetails.vendor = nil end
          elseif resolution == "bank" then
            local routeOrdering = ToDo.RouteOrdering
            if type(routeOrdering) == "table"
              and type(routeOrdering.BankSourceOption) == "function" then
              local origin
              local worldContext = ToDo.WorldContext
              if type(worldContext) == "table"
                and type(worldContext.Player) == "function" then
                local playerOK, playerPoint = pcall(worldContext.Player)
                if playerOK then origin = playerPoint end
              end
              local option = routeOrdering.BankSourceOption(
                itemID, origin, ToDo._taskListTravelTime)
              local point = type(option) == "table" and option.point
              if type(point) == "table" and finiteNumber(point.c)
                and finiteNumber(point.x) and finiteNumber(point.y) then
                bankPoint = {}
                for field, value in pairs(point) do bankPoint[field] = value end
                bankPoint.itemSourceCategory = "bank"
              end
            end
            if bankPoint then routeCandidates = { bankPoint } end
          end
          local eventAvailabilityBlocked = resolution == "external"
            and allItemVendorsEventUnavailable(data, item)
            and #routeCandidates == 0
            and #shoppingCandidates == 0
          local workCandidates = routeCandidates
          local vendorPriceCopper = not itemInBags and not itemInBank
            and itemVendorPrice(data, item, itemID, routeCandidates) or nil
          local playerMoneyCopper = tonumber(data.playerMoneyCopper)
          local moneyBlocked = vendorPriceCopper ~= nil and vendorPriceCopper > 0
            and #routeCandidates > 0
            and (not finiteNumber(playerMoneyCopper)
              or playerMoneyCopper < vendorPriceCopper)
          local acquisitionBlockedBy = acquisitionSkillBlocked and "skill"
            or moneyBlocked and "money"
            or eventAvailabilityBlocked and "event" or nil
          if acquisitionBlockedBy then routeCandidates = {} end
          local taskLocation = currentLocation
          if not itemInBags or acquisitionBlockedBy then
            local locationError
            taskLocation, locationError =
              locationModel.FromCandidates(routeCandidates)
            if not taskLocation then return nil, locationError end
          end
          local routeFields, routeError = locationModel.RouteFields(taskLocation)
          if not routeFields then return nil, routeError end
          local acquisitionRouteKey = "recipe-acquire:" .. workflowKey
          local progressResolver = ToDo.TaskWorkBreakdown
          if type(progressResolver) ~= "table"
            or type(progressResolver.ApplyTaskProgress) ~= "function" then
            return nil, "Task work-breakdown resolution is unavailable."
          end
          local workBreakdown = recipeWorkBreakdown(
            itemID, acquisitionRouteKey, parentRouteKey, itemInBags, itemInBank,
            workCandidates, acquisitionBlockedBy)
          local parent = {
            routeKey = parentRouteKey,
            kind = "recipeLearn",
            questTitle = "Learn " .. professionName .. ": " .. recipeTitle,
            title = "Learn " .. professionName .. ": " .. recipeTitle,
            name = "Learn " .. professionName .. ": " .. recipeTitle,
            objectiveText = learningObjectiveText,
            progressText = learningProgressText,
            recipeID = match.recipeID,
            recipeName = recipeTitle,
            recipeItemID = itemID,
            recipeItemInBags = itemInBags,
            recipeItemInBank = itemInBank,
            recipeResolution = resolution,
            professionName = professionName,
            requiredSkill = requiredSkill,
            currentSkill = currentSkill,
            status = (not itemInBags or acquisitionSkillBlocked
              or eventAvailabilityBlocked or skillBlocked) and "future"
              or moneyBlocked and "blocked" or "available",
            blockedBy = acquisitionBlockedBy or (skillBlocked and "skill" or nil),
            blockReason = acquisitionSkillBlocked
              and ("Requires " .. professionName .. " skill " .. tostring(requiredSkill)
                .. "; current skill is " .. tostring(currentSkill or "unknown") .. ".")
              or moneyBlocked and ("Requires " .. tostring(vendorPriceCopper)
                .. " copper; current money is " .. tostring(playerMoneyCopper or "unknown") .. ".")
                or eventAvailabilityBlocked
                  and "These vendors are available only during their event."
              or nil,
            objectiveSatisfied = false,
            location = taskLocation,
            noLocation = routeFields.noLocation,
            point = routeFields.point,
            points = routeFields.points,
            routeCandidates = routeFields.routeCandidates,
            workBreakdown = workBreakdown,
            recipeAcquisitionRouteKey = acquisitionRouteKey,
          }
          local resolvedParent, progressError = progressResolver.ApplyTaskProgress(
            parent, {
              inventory = { bags = bagItems },
              completedActions = {
                [acquisitionRouteKey] = itemInBags,
                [parentRouteKey] = false,
              },
            })
          if not resolvedParent then return nil, progressError end
          parent = resolvedParent
          local acquisition
          if not itemInBags and not acquisitionSkillBlocked then
            local fromBank = itemInBank
            local acquisitionLocation, acquisitionRouteFields =
              taskLocation, routeFields
            if moneyBlocked then
              acquisitionLocation =
                locationModel.FromCandidates({})
              acquisitionRouteFields, routeError =
                locationModel.RouteFields(acquisitionLocation)
              if not acquisitionRouteFields then return nil, routeError end
            end
            acquisition = {
              routeKey = acquisitionRouteKey,
              parentRouteKey = parentRouteKey,
              kind = fromBank and "recipeBankRetrieve" or "recipeAcquisition",
              questTitle = parent.questTitle,
              title = fromBank and ("Take from bank: " .. itemName)
                or ("Get recipe: " .. itemName),
              name = fromBank and ("Take from bank: " .. itemName)
                or ("Get recipe: " .. itemName),
              objectiveText = fromBank and ("Take " .. itemName .. " out of your bank.")
                or ("Have " .. itemName .. " in your bags."),
              progressText = fromBank and "Stored in your bank."
                or "Find the recipe item.",
              status = moneyBlocked and "blocked"
                or eventAvailabilityBlocked and "future" or "available",
              blockedBy = moneyBlocked and "money"
                or eventAvailabilityBlocked and "event" or nil,
              blockReason = (moneyBlocked or eventAvailabilityBlocked)
                and parent.blockReason or nil,
              vendorPriceCopper = vendorPriceCopper,
              playerMoneyCopper = playerMoneyCopper,
              objectiveSatisfied = false,
              objectiveCurrent = itemCount or 0,
              objectiveCurrentKnown = itemCount ~= nil,
              objectiveRequired = 1,
              inventoryCurrent = itemCount or 0,
              inventoryRequired = 1,
              inventoryTracked = true,
              objectiveItemID = itemID,
              itemSourceItemID = itemID,
              itemSourceDisplayCandidates = fromBank and {} or workCandidates,
              itemSourceDetailsByCategory = fromBank and {} or sourceDetails,
              itemSourceCategory = "recipe",
              shoppingCandidates = fromBank and {} or shoppingCandidates,
              shoppingDetailsByCategory = fromBank and {} or shoppingDetails,
              recipeAcquisition = true,
              recipeAcquireFromBank = fromBank,
              recipeSourceCandidates = workCandidates,
              recipeID = match.recipeID,
              recipeName = recipeTitle,
              recipeItemID = itemID,
              recipeItemName = itemName,
              recipeItemInBags = false,
              recipeItemInBank = itemInBank,
              recipeResolution = resolution,
              professionName = professionName,
              recipeLearnRouteKey = parentRouteKey,
              workBreakdown = {
                kind = "any",
                children = {
                  {
                    kind = "quantity",
                    itemID = itemID,
                    required = 1,
                    sources = { "bags" },
                  },
                  { kind = "action", actionID = parentRouteKey },
                },
              },
              location = acquisitionLocation,
              point = acquisitionRouteFields.point,
              points = acquisitionRouteFields.points,
              routeCandidates = acquisitionRouteFields.routeCandidates,
              noLocation = acquisitionRouteFields.noLocation,
            }
            local resolvedAcquisition, acquisitionProgressError =
              progressResolver.ApplyTaskProgress(acquisition, {
                inventory = { bags = bagItems },
                completedActions = { [parentRouteKey] = false },
              })
            if not resolvedAcquisition then return nil, acquisitionProgressError end
            acquisition = resolvedAcquisition
          end
          workflows[workflowKey] = true
          tasks[#tasks + 1] = parent
          if acquisition then tasks[#tasks + 1] = acquisition end
          if not acquisitionBlockedBy
            and (resolution == "external" and #routeCandidates == 0
              or resolution == "bank" and not bankPoint) then
            unrouteableCount = unrouteableCount + 1
          end
        end
      end
    end
  end
  local warning = unrouteableCount > 0
    and (tostring(unrouteableCount)
      .. " recipe acquisition steps have no mapped source location; they remain listed without a waypoint.")
    or nil
  return tasks, warning
end

function RecipeTasks.BuildRecipeShoppingRows(tasks)
  local rows, byItem = {}, {}
  for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
    local itemID = type(task) == "table" and tonumber(task.recipeItemID)
    if type(task) == "table" and task.kind == "recipeAcquisition"
      and task.recipeResolution == "external"
      and itemID and type(task.shoppingCandidates) == "table"
      and #task.shoppingCandidates > 0 then
      local row = byItem[itemID]
      if not row then
        row = {
          taskID = "recipe-shopping:" .. tostring(itemID),
          itemID = itemID,
          itemName = tostring(task.recipeItemName or task.title or "Recipe item"),
          taskKind = "Recipe item",
          statusText = "To buy",
          location = "Auction House",
          progress = "1 needed",
          recipes = {},
          shoppingCandidates = {},
          _recipeNames = {},
          _candidateKeys = {},
        }
        byItem[itemID] = row
        rows[#rows + 1] = row
      end
      local recipeName = type(task.recipeName) == "string" and task.recipeName
        or type(task.questTitle) == "string" and task.questTitle
      if recipeName and not row._recipeNames[recipeName] then
        row._recipeNames[recipeName] = true
        row.recipes[#row.recipes + 1] = recipeName
      end
      for _, point in ipairs(task.shoppingCandidates) do
        if type(point) == "table" and point.itemSourceCategory == "auctionHouse" then
          local key = table.concat({
            tostring(point.c), tostring(point.x), tostring(point.y),
            tostring(point.targetID or point.targetName or ""),
          }, ":")
          if not row._candidateKeys[key] then
            row._candidateKeys[key] = true
            row.shoppingCandidates[#row.shoppingCandidates + 1] = point
          end
        end
      end
    end
  end
  for _, row in ipairs(rows) do
    row._recipeNames, row._candidateKeys = nil, nil
    table.sort(row.recipes, function(first, second)
      return first:lower() < second:lower()
    end)
    row.requirements = table.concat(row.recipes, ", ")
    row.plannerDetails =
      "Check current stock and price at the Auction House; this item is not auto-routed."
  end
  table.sort(rows, function(first, second)
    local firstName, secondName = first.itemName:lower(), second.itemName:lower()
    if firstName == secondName then return first.itemID < second.itemID end
    return firstName < secondName
  end)
  return rows
end

local recipeItemSourceCache = {}

function RecipeTasks.CaptureRecipeData()
  local recipes = ToDo.RecipeCatalog
  if type(recipes) ~= "table" or type(recipes.Get) ~= "function"
    or type(recipes.IsKnown) ~= "function" then
    return nil, "Recipe catalog is unavailable."
  end
  local sources = ToDo.QuestieSources
  if type(sources) ~= "table" or type(sources.CurrentProfessionStates) ~= "function"
    or type(sources.ItemObjectiveSources) ~= "function" then
    return nil, "Questie recipe source data is unavailable."
  end
  local professions = sources.CurrentProfessionStates()
  if type(professions) ~= "table" or next(professions) == nil then
    return { recipes = {}, professions = {}, knownRecipes = {}, items = {} }
  end
  local recipeDefinitions = recipes.Get()
  if type(recipeDefinitions) ~= "table" or next(recipeDefinitions) == nil then
    return nil, "Open a profession window to record its recipe names."
  end
  local knownRecipes, hasProfessionRecipes, hasUnlearnedRecipes = {}, false, false
  for key, recipe in pairs(recipeDefinitions) do
    if type(recipe) == "table" and professionIsAvailable(professions, recipe) then
      hasProfessionRecipes = true
      local recipeID = tonumber(recipe.recipeID or key)
      if recipeID then
        if recipes.IsKnown(recipeID) then
          knownRecipes[recipeID] = true
        else
          hasUnlearnedRecipes = true
        end
      end
    end
  end
  if not hasProfessionRecipes then
    return nil, "Open each profession window once to record its recipes."
  end
  if not hasUnlearnedRecipes then
    return {
      recipes = recipeDefinitions,
      knownRecipes = knownRecipes,
      professions = professions,
      items = {},
    }
  end

  local questieData = ToDo.QuestieData
  if type(questieData) ~= "table" or type(questieData.Database) ~= "function" then
    return nil, "Questie item data is unavailable."
  end
  local database, databaseError = questieData.Database()
  if type(database) ~= "table" then
    return nil, tostring(databaseError or "Questie item data is unavailable.")
  end
  if type(database.GetVendorRecipeItems) ~= "function" then
    return nil, "Questie cannot enumerate vendor recipe items."
  end
  local items, itemError = database:GetVendorRecipeItems()
  if type(items) ~= "table" then
    return nil, tostring(itemError or "Questie vendor recipe items are unavailable.")
  end
  local ports = ToDo.Ports
  local game = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow") or nil
  local routeAnalysis = ToDo.RouteAnalysis
  local settings = type(routeAnalysis) == "table"
    and type(routeAnalysis.GetSettings) == "function"
    and routeAnalysis.GetSettings() or nil
  local selectedRecipeIDs = type(settings) == "table"
    and settings.recipeGoalMode == "selected"
    and settings.selectedRecipeIDs or nil
  local playerMoneyCopper = type(game) == "table"
    and type(game.GetMoney) == "function" and game.GetMoney() or nil
  local eventUnavailableVendorNPCIDs, eventAvailabilityError
  if type(sources.EventUnavailableNPCs) == "function" then
    eventUnavailableVendorNPCIDs, eventAvailabilityError =
      sources.EventUnavailableNPCs()
  else
    eventAvailabilityError = "Questie event NPC policy is unavailable."
  end
  local eventAvailabilityWarning
  if type(eventUnavailableVendorNPCIDs) ~= "table" then
    eventUnavailableVendorNPCIDs = nil
    eventAvailabilityWarning =
      "Recipe vendor event availability could not be verified; catalog vendor "
      .. "locations remain possible. " .. tostring(eventAvailabilityError)
  end
  return {
    recipes = recipeDefinitions,
    knownRecipes = knownRecipes,
    professions = professions,
    items = items,
    eventUnavailableVendorNPCIDs = eventUnavailableVendorNPCIDs,
    eventAvailabilityWarning = eventAvailabilityWarning,
    selectedRecipeIDs = selectedRecipeIDs,
    allowEarlyRecipeAcquisition =
      type(settings) == "table" and settings.allowEarlyRecipeAcquisition == true,
    playerMoneyCopper = playerMoneyCopper,
    itemSourcesForItem = function(itemID)
      local cached = recipeItemSourceCache[itemID]
      if cached then return cached end
      local itemSources = sources.ItemObjectiveSources(
        game, itemID, nil, { "auctionHouse", "vendor" })
      if type(itemSources) == "table" then
        recipeItemSourceCache[itemID] = itemSources
      end
      return itemSources
    end,
    vendorPointsForItem = function(itemID)
      local itemSources = recipeItemSourceCache[itemID]
        or sources.ItemObjectiveSources(game, itemID, nil, { "auctionHouse", "vendor" })
      local points = type(itemSources) == "table"
        and type(itemSources.vendorPoints) == "table" and itemSources.vendorPoints or {}
      return points
    end,
  }
end

function RecipeTasks.GetRecipeVendorTasks(snapshot, bagItemsOverride)
  local recipeData, warning = RecipeTasks.CaptureRecipeData()
  if type(recipeData) ~= "table" then return {}, warning, nil end
  local routeAnalysis = ToDo.RouteAnalysis
  local taskZoneName = type(routeAnalysis) == "table"
    and routeAnalysis.TaskZoneName or nil
  local context = type(snapshot) == "table" and snapshot.planningContext
  local goalState = type(context) == "table" and context.goalState
  local bagItems = type(bagItemsOverride) == "table" and bagItemsOverride
    or type(goalState) == "table" and goalState.bagItems or nil
  local bankSnapshot = type(ToDo.BankSnapshot) == "function"
    and ToDo.BankSnapshot() or nil
  local bankItems = type(bankSnapshot) == "table" and bankSnapshot.items
    or type(goalState) == "table" and goalState.bankItems or nil
  local tasks, locationWarning =
    RecipeTasks.BuildRecipeVendorTasks(recipeData, taskZoneName, bagItems, bankItems)
  local taskWarning = locationWarning or warning
  if recipeData.eventAvailabilityWarning then
    taskWarning = taskWarning and (taskWarning .. " "
      .. recipeData.eventAvailabilityWarning)
      or recipeData.eventAvailabilityWarning
  end
  return tasks, taskWarning, recipeData
end


return RecipeTasks
