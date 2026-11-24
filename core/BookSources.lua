local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local BookSources = {}
ToDo.BookSources = BookSources
local catalogProvider
local catalogDefinitions
local catalogByQuest, catalogByItem

-- OneForAll documents the faction librarians but does not expose a runtime location API.
local defaultLibrarians = {
  Alliance = { name = "Garion Wendell", mapID = 1453, x = 37.6, y = 80.8 },
  Horde = { name = "Owen Thadd", mapID = 1458, x = 73.4, y = 33.0 },
}

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function addWarning(warnings, seen, text)
  if text and not seen[text] then
    seen[text] = true
    warnings[#warnings + 1] = text
  end
end

local function addUnmapped(unmapped, stats, source, title, reason, task)
  unmapped[#unmapped + 1] = {
    source = source,
    title = title or "Library book",
    reason = reason,
    task = type(task) == "table" and task or nil,
  }
  if source == "Book pickups" then
    stats.pickupUnmapped = stats.pickupUnmapped + 1
  elseif source == "Book turn-ins" then
    stats.turnInUnmapped = stats.turnInUnmapped + 1
  end
end

local function unmappedBookTask(source, questID, title, objectiveText)
  return {
    kind = source == "Book turn-ins" and "bookTurnIn" or "bookPickup",
    questID = tonumber(questID),
    questTitle = title,
    objectiveText = objectiveText,
  }
end

local function displayName(oneForAll, book)
  if type(oneForAll.ItemName) == "function" then
    local ok, name = pcall(oneForAll.ItemName, book.itemId, book.name)
    if ok and type(name) == "string" and name ~= "" then return name end
  end
  return book.name or ("Book #" .. tostring(book.itemId or "?"))
end

local function integration(name)
  local ports = ToDo.Ports
  if type(ports) == "table" and type(ports.Get) == "function" then
    return ports.Get(name)
  end
end

local function bookDefinitions(oneForAll)
  if type(oneForAll) ~= "table" or type(oneForAll.BOOKS) ~= "table" then
    return nil, "OneForAll book definitions are unavailable."
  end
  if catalogProvider ~= oneForAll then
    catalogProvider = oneForAll
    catalogDefinitions = {}
    catalogByQuest, catalogByItem = {}, {}
    for _, book in ipairs(oneForAll.BOOKS) do
      if type(book) == "table" then
        local definition = {}
        for key, value in pairs(book) do definition[key] = value end
        catalogDefinitions[#catalogDefinitions + 1] = definition
        if definition.status ~= "not-in-forever" then
          local questID, itemID = tonumber(definition.questId), tonumber(definition.itemId)
          if questID then catalogByQuest[questID] = definition end
          if itemID then catalogByItem[itemID] = definition end
        end
      end
    end
  end
  return catalogDefinitions
end

local function runtimeBookDefinitions(oneForAll)
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) == "table" and type(catalog.GetBookDefinitions) == "function" then
    local definitions, reason = catalog.GetBookDefinitions()
    if type(definitions) == "table" then return definitions end
    if type(catalog.GetSnapshot) == "function" then
      local snapshot = catalog.GetSnapshot()
      if type(snapshot) == "table" and snapshot.status ~= "notStarted"
        and snapshot.status ~= "loading" then
        return nil, reason or "The initialized book catalog is unavailable."
      end
    end
  end
  return bookDefinitions(oneForAll)
end

function BookSources.FindByQuest(questID)
  local books = bookDefinitions(integration("oneForAll"))
  return books and catalogByQuest[tonumber(questID)] or nil
end

function BookSources.FindByItem(itemID)
  local books = bookDefinitions(integration("oneForAll"))
  return books and catalogByItem[tonumber(itemID)] or nil
end

local function idSet(values)
  local set, any = {}, false
  for _, value in pairs(type(values) == "table" and values or {}) do
    local id = tonumber(value)
    if id then set[id], any = true, true end
  end
  return any and set or nil
end

-- A book hand-in quest is listed in QuestieDB as started by the book object
-- and its finisher NPC, with that book as the only objective. The NPC offers
-- it only while the book is in bags and completes it at once, so the quest is
-- never accepted. Book evidence comes from the OneForAll catalog (matching
-- item) or a known librarian starter; the shape alone also fits normal quests.
function BookSources.IsBookHandInQuest(questID, quest)
  questID = tonumber(questID)
  if not questID then return false end
  if type(quest) ~= "table" or type(quest.Starts) ~= "table" then
    local questieData = ToDo.QuestieData
    local database = type(questieData) == "table"
      and type(questieData.Database) == "function" and questieData.Database()
    quest = type(database) == "table" and database.GetQuest(questID) or nil
  end
  if type(quest) ~= "table" or type(quest.Starts) ~= "table" then return false end
  local starters, finishers = quest.Starts, quest.Finisher or {}
  local starterNPCs, finisherNPCs = idSet(starters.NPC), idSet(finishers.NPC)
  if not idSet(starters.GameObject) or not starterNPCs or not finisherNPCs
    or idSet(starters.Item) or idSet(finishers.GameObject) then
    return false
  end
  for npcID in pairs(finisherNPCs) do
    if not starterNPCs[npcID] then return false end
  end
  local objectives = type(quest.ObjectiveData) == "table" and quest.ObjectiveData or {}
  local objective = objectives[1]
  if #objectives ~= 1 or type(objective) ~= "table" or objective.Type ~= "item" then
    return false
  end
  local book = BookSources.FindByQuest(questID)
  if book then return tonumber(book.itemId) == tonumber(objective.Id) end
  local catalog = ToDo.TaskGoalCatalog
  return type(catalog) == "table" and type(catalog.IsLibrarianStarted) == "function"
    and catalog.IsLibrarianStarted(starters.NPC) == true
end

function BookSources.GetCatalog()
  local oneForAll = integration("oneForAll")
  local books, reason = bookDefinitions(oneForAll)
  if not books then return nil, reason end
  local snapshot = {}
  for index, book in ipairs(catalogDefinitions) do
    local definition = {}
    for key, value in pairs(book) do definition[key] = value end
    snapshot[index] = definition
  end
  return snapshot
end

function BookSources.IsNeededItemPush(bagSlot, iconFileID)
  bagSlot = tonumber(bagSlot)
  iconFileID = tonumber(iconFileID)
  if not number(bagSlot) or bagSlot ~= math.floor(bagSlot)
    or not number(iconFileID) or iconFileID <= 0
    or iconFileID ~= math.floor(iconFileID) then
    return nil, "ITEM_PUSH did not provide a valid bag slot and icon file ID."
  end

  local oneForAll = integration("oneForAll")
  if type(oneForAll) ~= "table" or type(oneForAll.GetBookState) ~= "function" then
    return nil, "OneForAll book data is unavailable."
  end
  local books, catalogError = runtimeBookDefinitions(oneForAll)
  if not books then return nil, catalogError end
  local game = integration("wow")
  if type(game) ~= "table" then return nil, "The WoW client is unavailable." end

  local itemAPI = game.C_Item
  local getItemIcon = type(itemAPI) == "table" and itemAPI.GetItemIconByID
  if type(getItemIcon) ~= "function" then
    return nil, "The client does not expose item icon file IDs."
  end

  if type(game.GetBagItemCounts) ~= "function" then
    return nil, "The client does not expose bag item counts."
  end
  local bagCountsOK, bagCounts, bagCountsError =
    pcall(game.GetBagItemCounts, game)
  if not bagCountsOK then
    return nil, "Could not read bag item counts: " .. tostring(bagCounts)
  end
  if type(bagCounts) ~= "table" then
    return nil, tostring(bagCountsError or "Could not read bag item counts.")
  end

  for _, book in ipairs(books) do
    local itemID = type(book) == "table" and tonumber(book.itemId)
    if number(itemID) and itemID > 0 and book.status ~= "not-in-forever" then
      local count = tonumber(bagCounts[itemID] or bagCounts[tostring(itemID)]) or 0
      if count > 0 then
        local iconOK, itemIconFileID = pcall(getItemIcon, itemID)
        if not iconOK then
          return nil, "Could not read icon file ID for book item " .. tostring(itemID) .. "."
        end
        if tonumber(itemIconFileID) == iconFileID then
          local stateOK, state = pcall(oneForAll.GetBookState, oneForAll, book)
          if not stateOK then
            return nil, "Could not read book state for item " .. tostring(itemID) .. "."
          end
          if state ~= "done" and state ~= "manual" and state ~= "questflag" then
            return true, itemID
          end
        end
      end
    end
  end
  return false
end

local function projectedBookState(oneForAll, book, projection)
  local projected = type(projection) == "table" and projection
  if not projected then return nil end
  local completed = type(projected.completedQuests) == "table"
    and (projected.completedQuests[book.questId]
      or projected.completedQuests[tostring(book.questId)])
  local manual = type(projected.manualBooks) == "table"
    and (projected.manualBooks[book.itemId] or projected.manualBooks[tostring(book.itemId)])
  if manual then return "manual" end
  local confirmed = type(projected.completedBooks) == "table"
    and (projected.completedBooks[book.itemId]
      or projected.completedBooks[tostring(book.itemId)])
  if confirmed or completed then return "done" end
  local bags = type(projected.bagItems) == "table" and projected.bagItems or {}
  local bank = type(projected.bankItems) == "table" and projected.bankItems or {}
  local bagCount = tonumber(bags[book.itemId] or bags[tostring(book.itemId)]) or 0
  local bankCount = tonumber(bank[book.itemId] or bank[tostring(book.itemId)]) or 0
  if bagCount > 0 then return "bag" end
  if bankCount > 0 then return "bank" end
  local oneForAllStateOK, oneForAllState =
    pcall(oneForAll.GetBookState, oneForAll, book)
  if not oneForAllStateOK then return nil, tostring(oneForAllState) end
  if oneForAllState == "manual" or oneForAllState == "done"
    or oneForAllState == "questflag" then
    return oneForAllState
  end
  return "missing"
end

local function bookState(oneForAll, book, projection)
  if projection then return projectedBookState(oneForAll, book, projection) end
  local stateOK, state = pcall(oneForAll.GetBookState, oneForAll, book)
  if not stateOK then return nil, tostring(state) end

  local wow = integration("wow")
  local getItemCount = type(wow) == "table" and type(wow.GetItemCount) == "function"
    and wow.GetItemCount
    or type(wow) == "table" and type(wow.C_Item) == "table"
      and wow.C_Item.GetItemCount
  if type(getItemCount) == "function" then
    local countOK, count = pcall(getItemCount, book.itemId, false)
    if not countOK then
      return nil, "Could not read the bag item count: " .. tostring(count)
    end
    count = tonumber(count)
    if not number(count) then return nil, "The bag item count was unavailable." end
    if state ~= "done" and state ~= "manual" then
      if count > 0 then return "bag" end
      if state == "bag" then return "missing" end
    end
  elseif type(oneForAll.ScanBags) == "function" then
    local scanOK, scanError = pcall(oneForAll.ScanBags, oneForAll)
    if not scanOK then return nil, "Could not refresh bag contents: " .. tostring(scanError) end
    stateOK, state = pcall(oneForAll.GetBookState, oneForAll, book)
    if not stateOK then return nil, tostring(state) end
  else
    return nil, "The client does not expose a reliable bag inventory check."
  end
  return state
end

function BookSources.GetBookStates()
  local oneForAll = integration("oneForAll")
  if type(oneForAll) ~= "table" or type(oneForAll.GetBookState) ~= "function" then
    return nil, "OneForAll book data is unavailable."
  end

  local books, catalogError = runtimeBookDefinitions(oneForAll)
  if not books then return nil, catalogError end
  local rows, warnings = {}, {}
  for _, book in ipairs(books) do
    if type(book) == "table" and book.status ~= "not-in-forever" then
      local name = displayName(oneForAll, book)
      local state, stateError = bookState(oneForAll, book)
      if not state then
        stateError = stateError or "No book ownership state was returned."
        warnings[#warnings + 1] = name .. ": " .. tostring(stateError)
      end
      rows[#rows + 1] = {
        name = name,
        state = state,
        error = stateError,
        itemID = book.itemId,
        questID = book.questId,
        masterData = name .. " | Item " .. tostring(book.itemId or "?")
          .. " | Quest " .. tostring(book.questId or "?"),
        characterState = state and tostring(state) or "Unavailable",
      }
    end
  end
  return rows, #warnings > 0 and table.concat(warnings, " ") or nil
end

local function mapIDFor(oneForAll, zone)
  local mapIDs = oneForAll.MAP_IDS
  local mapID = type(mapIDs) == "table" and tonumber(mapIDs[zone])
  if number(mapID) and mapID > 0 then return mapID end
  if type(oneForAll.FindMapID) == "function" then
    local ok, found = pcall(oneForAll.FindMapID, oneForAll, zone)
    found = ok and tonumber(found)
    if number(found) and found > 0 then return found end
  end
end

local function zoneLevel(oneForAll, zone, index)
  local mapID = mapIDFor(oneForAll, zone)
  local zoneLevels = oneForAll.ZONE_LEVELS
  local range = type(zoneLevels) == "table" and mapID
    and (zoneLevels[mapID] or zoneLevels[tostring(mapID)])
  local level = type(range) == "table" and tonumber(range[index])
  if number(level) and level >= 0 then return level end
end

local function zoneMinimumLevel(oneForAll, zone)
  return zoneLevel(oneForAll, zone, 1)
end

local function zoneMaximumLevel(oneForAll, zone)
  return zoneLevel(oneForAll, zone, 2)
end

local function currentPlayerLevel(projection)
  local projectedLevel = type(projection) == "table" and tonumber(projection.level)
  if number(projectedLevel) and projectedLevel > 0 then return projectedLevel end

  local wow = integration("wow")
  if type(wow) ~= "table" or type(wow.UnitLevel) ~= "function" then
    return nil, "The client does not expose the player's level."
  end
  local ok, level = pcall(wow.UnitLevel, "player")
  level = ok and tonumber(level)
  if not number(level) or level <= 0 then
    return nil, "The client's player level is unavailable."
  end
  return level
end

local function nearestEnemyLevelsForBooks(books, projection)
  local sources = ToDo.QuestieSources
  if type(sources) ~= "table"
    or type(sources.NearestEnemyNPCLevels) ~= "function" then
    return nil, nil, "Questie nearby enemy NPC-level lookup is unavailable."
  end

  local locations, bookIndexes = {}, {}
  for index, book in ipairs(books) do
    if type(book) == "table" then
      local mapID = mapIDFor(integration("oneForAll"), book.zone)
      local x, y = tonumber(book.x), tonumber(book.y)
      if number(mapID) and mapID > 0 and number(x) and x >= 0 and x <= 100
        and number(y) and y >= 0 and y <= 100 then
        locations[#locations + 1] = { mapID = mapID, x = x, y = y }
        bookIndexes[#bookIndexes + 1] = index
      end
    end
  end
  if #locations == 0 then return {}, {} end

  local faction = type(projection) == "table" and projection.faction
  if faction ~= "Alliance" and faction ~= "Horde" then
    local wow = integration("wow")
    if type(wow) == "table" and type(wow.UnitFactionGroup) == "function" then
      local factionOK, currentFaction = pcall(wow.UnitFactionGroup, "player")
      if factionOK then faction = currentFaction end
    end
  end
  local ok, levels, reasons =
    pcall(sources.NearestEnemyNPCLevels, locations, faction)
  if not ok then
    return nil, nil, "Questie nearby enemy NPC-level lookup failed: " .. tostring(levels)
  end
  if type(levels) ~= "table" then
    return nil, nil, tostring(reasons or "Questie could not resolve nearby enemy NPC levels.")
  end

  local bookLevels, bookReasons = {}, {}
  for index, bookIndex in ipairs(bookIndexes) do
    bookLevels[bookIndex] = levels[index]
    bookReasons[bookIndex] = type(reasons) == "table" and reasons[index] or nil
  end
  return bookLevels, bookReasons
end

local function makePoint(oneForAll, zone, x, y, name, explicitMapID)
  local geometry = ToDo.WorldContext
  if type(geometry) ~= "table" or type(geometry.World) ~= "function" then
    return nil, "ToDo Tracker world-coordinate conversion is unavailable."
  end
  local mapID = tonumber(explicitMapID)
  if not number(mapID) or mapID <= 0 then mapID = mapIDFor(oneForAll, zone) end
  if not mapID then return nil, "OneForAll has no map ID for " .. tostring(zone) .. "." end
  x, y = tonumber(x), tonumber(y)
  if not number(x) or not number(y) or x < 0 or x > 100 or y < 0 or y > 100 then
    return nil, "The book location has invalid coordinates."
  end
  local point, pointError = geometry.World(mapID, x / 100, y / 100, name)
  if not point then return nil, pointError end
  if type(point) ~= "table" or not number(point.c) or not number(point.x) or not number(point.y) then
    return nil, "ToDo Tracker could not resolve the book location to a world point."
  end
  return point
end

function BookSources.GetBookPoint(book)
  if type(book) ~= "table" then return nil, "A book definition is required." end
  local oneForAll = integration("oneForAll")
  if type(oneForAll) ~= "table" then return nil, "OneForAll book data is unavailable." end
  local point, reason = makePoint(oneForAll, book.zone, book.x, book.y,
    book.container or book.subzone or book.zone or book.name)
  if point then point.locationSource = "OneForAll book catalog" end
  return point, reason
end

function BookSources.CollectStops(api, includePickups, includeTurnIns, projection,
    onlySafeLevelZones)
  local pickupStops, turnInStops, unmapped, warnings, warningsSeen =
    {}, {}, {}, {}, {}
  local stats = {
    dataAvailable = false,
    pickupUnmapped = 0,
    turnInUnmapped = 0,
    banked = 0,
    ambiguous = 0,
    pickupCount = 0,
    turnInCount = 0,
    safeZoneFiltered = 0,
    safeZoneUnknownRanges = 0,
  }
  includePickups = includePickups == true
  includeTurnIns = includeTurnIns == true
  onlySafeLevelZones = onlySafeLevelZones == true
  local unavailableSource = includePickups and "Book pickups"
    or includeTurnIns and "Book turn-ins" or "Book pickups"

  local oneForAll = integration("oneForAll")
  if type(oneForAll) ~= "table" or type(oneForAll.GetBookState) ~= "function" then
    local warning = "OneForAll book data is unavailable; enable OneForAll to route library books."
    addWarning(warnings, warningsSeen, warning)
    addUnmapped(unmapped, stats, unavailableSource, "Book catalog", warning,
      unmappedBookTask(unavailableSource, nil, "Book catalog", "Review the book catalog"))
    return pickupStops, turnInStops, stats, table.concat(warnings, " "), unmapped
  end

  local books, catalogError = runtimeBookDefinitions(oneForAll)
  if not books then
    addWarning(warnings, warningsSeen, tostring(catalogError))
    addUnmapped(unmapped, stats, unavailableSource, "Book catalog",
      tostring(catalogError), unmappedBookTask(unavailableSource, nil,
        "Book catalog", "Review the book catalog"))
    return pickupStops, turnInStops, stats, table.concat(warnings, " "), unmapped
  end

  stats.dataAvailable = true
  local safePlayerLevel, safePlayerLevelError
  if includePickups and onlySafeLevelZones then
    safePlayerLevel, safePlayerLevelError = currentPlayerLevel(projection)
  end
  local heldBooks, heldBookIDs, futureBooks = {}, {}, {}
  local enemyLevelsByBook, enemyLevelReasonsByBook, enemyLevelsError = {}, {}, nil
  if includePickups then
    local levels, reasons, lookupError =
      nearestEnemyLevelsForBooks(books, projection)
    enemyLevelsByBook = type(levels) == "table" and levels or {}
    enemyLevelReasonsByBook = type(reasons) == "table" and reasons or {}
    enemyLevelsError = lookupError
  end
  local usedZoneLevelFallback = false
  local function addFutureTurnInUnmapped(book, name, pickupRouteKey, turnInRouteKey, reason)
    local itemID = tonumber(book.itemId or book.itemID)
    local questID = tonumber(book.questId or book.questID)
    local task = unmappedBookTask(
      "Book turn-ins", questID, name, "Turn in this book after pickup")
    task.bookItemID = itemID
    task.routeKey = turnInRouteKey
    task.requiredStopKeys = { pickupRouteKey }
    task.futureBookTurnIn = true
    addUnmapped(unmapped, stats, "Book turn-ins", name, reason, task)
  end
  local function addUnmappedPickup(book, name, reason, bookLevel)
    local itemID = tonumber(book.itemId or book.itemID)
    local questID = tonumber(book.questId or book.questID)
    local pickupRouteKey = "book-pickup:" .. tostring(itemID)
    local turnInRouteKey = "book-turn-in:" .. tostring(itemID)
    local task = unmappedBookTask(
      "Book pickups", questID, name, "Pick up this book")
    task.bookItemID = itemID
    task.routeKey = pickupRouteKey
    task.taskLevel = bookLevel
    addUnmapped(unmapped, stats, "Book pickups", name, reason, task)
    if includeTurnIns then
      addFutureTurnInUnmapped(book, name, pickupRouteKey, turnInRouteKey,
        "The book pickup has no routeable location, so its hand-in cannot be ordered.")
    end
    addWarning(warnings, warningsSeen,
      "Some missing books have no routeable pickup task; see Unmapped Tasks.")
  end
  local function addHeldBook(book, name)
    if not includeTurnIns or heldBookIDs[book.itemId] then return end
    heldBookIDs[book.itemId] = true
    heldBooks[#heldBooks + 1] = {
      itemID = book.itemId,
      questID = book.questId,
      name = name,
      held = true,
    }
  end

  for bookIndex, book in ipairs(books) do
    if type(book) == "table" and book.status ~= "not-in-forever" then
      local name = displayName(oneForAll, book)
      if not number(tonumber(book.itemId)) or not number(tonumber(book.questId)) then
        addUnmapped(unmapped, stats, unavailableSource, name,
          "OneForAll returned a book without a valid item or quest ID.",
          unmappedBookTask(unavailableSource, book.questId, name, "Review this book"))
      else
        local state, stateError = bookState(oneForAll, book, projection)
        if not state then
          addWarning(warnings, warningsSeen,
            "OneForAll could not read book ownership: " .. tostring(stateError))
          addUnmapped(unmapped, stats, unavailableSource, name,
            "OneForAll could not determine whether this book is missing or owned.",
            unmappedBookTask(unavailableSource, book.questId, name, "Review this book"))
        elseif state == "missing" then
          if includePickups then
            local safeZone = true
            if onlySafeLevelZones then
              local minimumLevel = zoneMinimumLevel(oneForAll, book.zone)
              if not safePlayerLevel then
                safeZone = false
              elseif not minimumLevel then
                safeZone = false
                stats.safeZoneUnknownRanges = stats.safeZoneUnknownRanges + 1
              elseif safePlayerLevel < minimumLevel then
                safeZone = false
              end
              if not safeZone then
                stats.safeZoneFiltered = stats.safeZoneFiltered + 1
              end
            end
            if safeZone then
              local point, pointError = makePoint(oneForAll, book.zone,
                book.x, book.y, book.subzone or book.zone or name)
              if point then
                local nearbyEnemyLevel = enemyLevelsByBook[bookIndex]
                local bookLevel = nearbyEnemyLevel
                if bookLevel == nil then
                  bookLevel = zoneMaximumLevel(oneForAll, book.zone)
                  if bookLevel ~= nil then usedZoneLevelFallback = true end
                end
                if not number(bookLevel) or bookLevel < 0 or bookLevel > 60 then
                  addUnmappedPickup(book, name,
                    enemyLevelReasonsByBook[bookIndex] or enemyLevelsError
                      or "No nearby enemy NPC level or zone maximum is available for this book.")
                else
                  local details = {
                    "Object: " .. tostring(book.container or "Unknown"),
                  }
                  if nearbyEnemyLevel ~= nil then
                    details[#details + 1] = nearbyEnemyLevel > 0
                      and string.format("Nearest hostile NPC level: %d.", nearbyEnemyLevel)
                      or "No known hostile NPC was found nearby."
                  else
                    details[#details + 1] = string.format(
                      "Nearby hostile NPC level unavailable; using zone maximum level %d.",
                      bookLevel)
                  end
                  if book.zone then
                    details[#details + 1] = string.format("Zone: %s (%.1f, %.1f)",
                      tostring(book.zone), tonumber(book.x) or 0, tonumber(book.y) or 0)
                  end
                  if book.note then details[#details + 1] = tostring(book.note) end
                  if book.status == "unknown" then
                    details[#details + 1] = "OneForAll marks this book location as unconfirmed."
                  elseif book.status == "reported" then
                    details[#details + 1] = "This book location is based on a player report."
                  end
                  local itemID, questID = tonumber(book.itemId), tonumber(book.questId)
                  local pickupRouteKey = "book-pickup:" .. tostring(itemID)
                  local turnInRouteKey = "book-turn-in:" .. tostring(itemID)
                  pickupStops[#pickupStops + 1] = {
                    kind = "bookPickup",
                    sourceKind = "bookPickup",
                    routeKey = pickupRouteKey,
                    followupStopKeys = includeTurnIns and { turnInRouteKey } or nil,
                    questTitle = name,
                    objectiveText = "Pick up this book",
                    details = details,
                    points = { point },
                    taskLevel = bookLevel,
                    bookItemID = itemID,
                    bookQuestID = questID,
                    bookName = name,
                  }
                  if includeTurnIns then
                    futureBooks[#futureBooks + 1] = {
                      itemID = itemID,
                      questID = questID,
                      name = name,
                      pickupRouteKey = pickupRouteKey,
                      turnInRouteKey = turnInRouteKey,
                    }
                  end
                  stats.pickupCount = stats.pickupCount + 1
                end
              else
                addUnmappedPickup(book, name, pointError)
              end
            end
          end
        elseif state == "bag" then
          addHeldBook(book, name)
        elseif state == "bank" then
          stats.banked = stats.banked + 1
        elseif state == "questflag" then
          stats.ambiguous = stats.ambiguous + 1
        elseif state ~= "done" and state ~= "manual" then
          addWarning(warnings, warningsSeen,
            "OneForAll returned an unknown ownership state for " .. name .. ".")
          addUnmapped(unmapped, stats, unavailableSource, name,
            "OneForAll returned an unrecognized book ownership state.",
            unmappedBookTask(unavailableSource, book.questId, name, "Review this book"))
        end
      end
    end
  end

  if usedZoneLevelFallback then
    addWarning(warnings, warningsSeen,
      "Nearby hostile NPC levels were unavailable for some books; zone maximum levels are used.")
  end

  if includeTurnIns and (#heldBooks > 0 or #futureBooks > 0) then
    local wow = integration("wow")
    local faction = type(wow) == "table" and type(wow.UnitFactionGroup) == "function"
      and wow.UnitFactionGroup("player")
    local librarians = oneForAll.BOOK_LIBRARIANS
    local librarian = type(librarians) == "table" and librarians[faction]
    local fallback = defaultLibrarians[faction]
    if type(librarian) ~= "table" then librarian = fallback end
    if type(librarian) ~= "table" then
      local warning = "OneForAll has no turn-in location for the player's faction."
      addWarning(warnings, warningsSeen, warning)
      for _, book in ipairs(heldBooks) do
        addUnmapped(unmapped, stats, "Book turn-ins", book.name, warning,
          unmappedBookTask("Book turn-ins", book.questID, book.name, "Turn in this book"))
      end
      for _, book in ipairs(futureBooks) do
        addFutureTurnInUnmapped(book, book.name, book.pickupRouteKey,
          book.turnInRouteKey, warning)
      end
    else
      local point, pointError = makePoint(oneForAll, librarian.zone,
        librarian.x, librarian.y, librarian.name or "Library book turn-in", librarian.mapID)
      if not point and librarian ~= fallback and type(fallback) == "table" then
        point, pointError = makePoint(oneForAll, fallback.zone,
          fallback.x, fallback.y, fallback.name, fallback.mapID)
        if point then librarian = fallback end
      end
      if not point then
        addWarning(warnings, warningsSeen,
          "The faction librarian has no usable world location; see Unmapped Tasks.")
        for _, book in ipairs(heldBooks) do
          addUnmapped(unmapped, stats, "Book turn-ins", book.name, pointError,
            unmappedBookTask("Book turn-ins", book.questID, book.name, "Turn in this book"))
        end
        for _, book in ipairs(futureBooks) do
          addFutureTurnInUnmapped(book, book.name, book.pickupRouteKey,
            book.turnInRouteKey, pointError)
        end
      else
        for _, book in ipairs(heldBooks) do
          turnInStops[#turnInStops + 1] = {
            kind = "bookTurnIn",
            sourceKind = "bookTurnIn",
            routeKey = "book-turn-in:" .. tostring(book.itemID),
            bookItemID = book.itemID,
            bookQuestID = book.questID,
            bookName = book.name,
            questTitle = "Turn in " .. book.name,
            objectiveText = "Turn in this book at " .. tostring(librarian.name),
            details = { "In your bags: " .. book.name },
            points = { point },
            bookTasks = { book },
            librarianName = librarian.name,
          }
          stats.turnInCount = stats.turnInCount + 1
        end
        for _, book in ipairs(futureBooks) do
          turnInStops[#turnInStops + 1] = {
            kind = "bookTurnIn",
            sourceKind = "bookTurnIn",
            routeKey = book.turnInRouteKey,
            requiredStopKeys = { book.pickupRouteKey },
            futureBookTurnIn = true,
            bookItemID = book.itemID,
            bookQuestID = book.questID,
            bookName = book.name,
            questTitle = "Turn in " .. book.name,
            objectiveText = "Turn in this book after pickup at "
              .. tostring(librarian.name),
            details = {
              "Future hand-in; navigate only after picking up this book.",
            },
            points = { point },
            bookTasks = {{
              itemID = book.itemID,
              questID = book.questID,
              name = book.name,
              held = false,
              future = true,
            }},
            librarianName = librarian.name,
          }
          stats.turnInCount = stats.turnInCount + 1
        end
      end
    end
  end

  if stats.safeZoneFiltered > 0 then
    local warning = string.format(
      "%d book pickup%s excluded by the safe level-zone filter.",
      stats.safeZoneFiltered, stats.safeZoneFiltered == 1 and "" or "s")
    if safePlayerLevelError then
      warning = warning .. " " .. tostring(safePlayerLevelError)
    end
    addWarning(warnings, warningsSeen, warning)
  end
  if stats.safeZoneUnknownRanges > 0 then
    addWarning(warnings, warningsSeen, string.format(
      "%d book zone%s have no level range and were hidden.",
      stats.safeZoneUnknownRanges, stats.safeZoneUnknownRanges == 1 and "" or "s"))
  end
  if stats.banked > 0 then
    addWarning(warnings, warningsSeen,
      string.format("%d owned book%s in the bank are omitted until moved to your bags.",
        stats.banked, stats.banked == 1 and "" or "s"))
  end
  if stats.ambiguous > 0 then
    addWarning(warnings, warningsSeen,
      string.format("%d books have unverified server quest-completion flags and were omitted.",
        stats.ambiguous))
  end

  return pickupStops, turnInStops, stats,
    #warnings > 0 and table.concat(warnings, " ") or nil, unmapped
end
