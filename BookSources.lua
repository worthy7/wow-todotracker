local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local BookSources = {}
ToDo.BookSources = BookSources

-- OneForAll documents the faction librarians but does not expose a runtime location API.
local defaultLibrarians = {
  Alliance = { name = "Garion Wendell", mapID = 1453, x = 37.6, y = 80.8 },
  Horde = { name = "Owen Thadd", mapID = 1458, x = 73.4, y = 33.0 },
}

local function number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function addWarning(warnings, seen, text)
  if text and not seen[text] then
    seen[text] = true
    warnings[#warnings + 1] = text
  end
end

local function addUnmapped(unmapped, stats, source, title, reason)
  unmapped[#unmapped + 1] = {
    source = source,
    title = title or "Library book",
    reason = reason,
  }
  if source == "Book pickups" then
    stats.pickupUnmapped = stats.pickupUnmapped + 1
  elseif source == "Book turn-ins" then
    stats.turnInUnmapped = stats.turnInUnmapped + 1
  end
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
  if type(oneForAll) ~= "table" or type(oneForAll.BOOKS) ~= "table"
    or type(oneForAll.GetBookState) ~= "function" then
    return nil, "OneForAll book data is unavailable."
  end

  local rows, warnings = {}, {}
  for _, book in ipairs(oneForAll.BOOKS) do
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

local function zoneMinimumLevel(oneForAll, zone)
  local mapID = mapIDFor(oneForAll, zone)
  local zoneLevels = oneForAll.ZONE_LEVELS
  local range = type(zoneLevels) == "table" and mapID
    and (zoneLevels[mapID] or zoneLevels[tostring(mapID)])
  local minimum = type(range) == "table" and tonumber(range[1])
  if number(minimum) and minimum >= 0 then return minimum end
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

local function makePoint(oneForAll, zone, x, y, name, explicitMapID)
  local geometry = ToDo.RouteGeometry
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

function BookSources.CollectStops(api, includePickups, includeTurnIns, projection,
    onlySafeLevelZones)
  local pickupStops, unmapped, warnings, warningsSeen = {}, {}, {}, {}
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
  if type(oneForAll) ~= "table" or type(oneForAll.BOOKS) ~= "table"
    or type(oneForAll.GetBookState) ~= "function" then
    local warning = "OneForAll book data is unavailable; enable OneForAll to route library books."
    addWarning(warnings, warningsSeen, warning)
    addUnmapped(unmapped, stats, unavailableSource, "Book catalog", warning)
    return pickupStops, nil, stats, table.concat(warnings, " "), unmapped
  end

  stats.dataAvailable = true
  local safePlayerLevel, safePlayerLevelError
  if includePickups and onlySafeLevelZones then
    safePlayerLevel, safePlayerLevelError = currentPlayerLevel(projection)
  end
  local heldBooks, heldBookIDs = {}, {}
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

  for _, book in ipairs(oneForAll.BOOKS) do
    if type(book) == "table" and book.status ~= "not-in-forever" then
      local name = displayName(oneForAll, book)
      if not number(tonumber(book.itemId)) or not number(tonumber(book.questId)) then
        addUnmapped(unmapped, stats, unavailableSource, name,
          "OneForAll returned a book without a valid item or quest ID.")
      else
        local state, stateError = bookState(oneForAll, book, projection)
        if not state then
          addWarning(warnings, warningsSeen,
            "OneForAll could not read book ownership: " .. tostring(stateError))
          addUnmapped(unmapped, stats, unavailableSource, name,
            "OneForAll could not determine whether this book is missing or owned.")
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
                local details = {
                  "Object: " .. tostring(book.container or "Unknown"),
                }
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
                pickupStops[#pickupStops + 1] = {
                  kind = "bookPickup",
                  sourceKind = "bookPickup",
                  questTitle = name,
                  objectiveText = "Pick up this book",
                  details = details,
                  points = { point },
                  bookItemID = tonumber(book.itemId),
                  bookQuestID = tonumber(book.questId),
                  bookName = name,
                }
                stats.pickupCount = stats.pickupCount + 1
              else
                addUnmapped(unmapped, stats, "Book pickups", name, pointError)
                addWarning(warnings, warningsSeen,
                  "Some missing books have no usable pickup coordinates; see Unmapped Tasks.")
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
            "OneForAll returned an unrecognized book ownership state.")
        end
      end
    end
  end

  local turnInStop
  if includeTurnIns and #heldBooks > 0 then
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
        addUnmapped(unmapped, stats, "Book turn-ins", book.name, warning)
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
          addUnmapped(unmapped, stats, "Book turn-ins", book.name, pointError)
        end
      else
        local title = string.format("Turn in %d library book%s",
          #heldBooks, #heldBooks == 1 and "" or "s")
        local details = {}
        for _, book in ipairs(heldBooks) do
          details[#details + 1] = "In your bags: " .. book.name
        end
        turnInStop = {
          kind = "bookTurnIn",
          sourceKind = "bookTurnIn",
          questTitle = title,
          objectiveText = "Complete each carried book's separate turn-in at "
            .. tostring(librarian.name),
          details = details,
          points = { point },
          bookTasks = heldBooks,
          librarianName = librarian.name,
        }
        stats.turnInCount = #heldBooks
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

  return pickupStops, turnInStop, stats,
    #warnings > 0 and table.concat(warnings, " ") or nil, unmapped
end
