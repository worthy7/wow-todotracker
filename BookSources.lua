local _, ToDo = ...
ToDo = ToDo or {}

local BookSources = {}
ToDo.BookSources = BookSources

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

local function bookState(oneForAll, book)
  local stateOK, state = pcall(oneForAll.GetBookState, oneForAll, book)
  if not stateOK then return nil, tostring(state) end

  local getItemCount = type(GetItemCount) == "function" and GetItemCount
    or type(C_Item) == "table" and C_Item.GetItemCount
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

local function makePoint(planner, oneForAll, zone, x, y, name)
  if type(planner) ~= "table" or type(planner.World) ~= "function" then
    return nil, "MapWise world-point routing is unavailable."
  end
  local mapID = mapIDFor(oneForAll, zone)
  if not mapID then return nil, "OneForAll has no map ID for " .. tostring(zone) .. "." end
  x, y = tonumber(x), tonumber(y)
  if not number(x) or not number(y) or x < 0 or x > 100 or y < 0 or y > 100 then
    return nil, "The book location has invalid coordinates."
  end
  local ok, point = pcall(planner.World, planner, mapID, x / 100, y / 100, name)
  if not ok then return nil, "MapWise could not map this location: " .. tostring(point) end
  if type(point) ~= "table" or not number(point.c) or not number(point.x) or not number(point.y) then
    return nil, "MapWise did not return a usable world point."
  end
  return point
end

function BookSources.CollectStops(api, includePickups, includeTurnIns)
  local pickupStops, unmapped, warnings, warningsSeen = {}, {}, {}, {}
  local stats = {
    dataAvailable = false,
    pickupUnmapped = 0,
    turnInUnmapped = 0,
    banked = 0,
    ambiguous = 0,
    pickupCount = 0,
    turnInCount = 0,
  }
  includePickups = includePickups == true
  includeTurnIns = includeTurnIns == true
  local unavailableSource = includePickups and "Book pickups"
    or includeTurnIns and "Book turn-ins" or "Book pickups"

  local oneForAll = type(_G) == "table" and _G.OneForAll
  if type(oneForAll) ~= "table" or type(oneForAll.BOOKS) ~= "table"
    or type(oneForAll.GetBookState) ~= "function" then
    local warning = "OneForAll book data is unavailable; enable OneForAll to route library books."
    addWarning(warnings, warningsSeen, warning)
    addUnmapped(unmapped, stats, unavailableSource, "Book catalog", warning)
    return pickupStops, nil, stats, table.concat(warnings, " "), unmapped
  end

  stats.dataAvailable = true
  local planner = type(api) == "table" and api.RoutePlanner
  local candidates, candidateIDs = {}, {}
  local function addCandidate(book, name, held)
    if not includeTurnIns or candidateIDs[book.itemId] then return end
    candidateIDs[book.itemId] = true
    candidates[#candidates + 1] = {
      itemID = book.itemId,
      questID = book.questId,
      name = name,
      held = held == true,
    }
  end

  for _, book in ipairs(oneForAll.BOOKS) do
    if type(book) == "table" and book.status ~= "not-in-forever" then
      local name = displayName(oneForAll, book)
      if not number(tonumber(book.itemId)) or not number(tonumber(book.questId)) then
        addUnmapped(unmapped, stats, unavailableSource, name,
          "OneForAll returned a book without a valid item or quest ID.")
      else
        local state, stateError = bookState(oneForAll, book)
        if not state then
          addWarning(warnings, warningsSeen,
            "OneForAll could not read book ownership: " .. tostring(stateError))
          addUnmapped(unmapped, stats, unavailableSource, name,
            "OneForAll could not determine whether this book is missing or owned.")
        elseif state == "missing" then
          if includePickups then
            local point, pointError = makePoint(planner, oneForAll, book.zone,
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
              addCandidate(book, name, false)
            else
              addUnmapped(unmapped, stats, "Book pickups", name, pointError)
              addWarning(warnings, warningsSeen,
                "Some missing books have no usable pickup coordinates; see Unmapped Tasks.")
            end
          end
        elseif state == "bag" then
          addCandidate(book, name, true)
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
  if includeTurnIns and #candidates > 0 then
    local faction = type(UnitFactionGroup) == "function" and UnitFactionGroup("player")
    local librarians = oneForAll.BOOK_LIBRARIANS
    local librarian = type(librarians) == "table" and librarians[faction]
    if type(librarian) ~= "table" then
      local warning = "OneForAll has no turn-in location for the player's faction."
      addWarning(warnings, warningsSeen, warning)
      for _, book in ipairs(candidates) do
        addUnmapped(unmapped, stats, "Book turn-ins", book.name, warning)
      end
    else
      local point, pointError = makePoint(planner, oneForAll, librarian.zone,
        librarian.x, librarian.y, librarian.name or "Library book turn-in")
      if not point then
        addWarning(warnings, warningsSeen,
          "The faction librarian has no usable MapWise location; see Unmapped Tasks.")
        for _, book in ipairs(candidates) do
          addUnmapped(unmapped, stats, "Book turn-ins", book.name, pointError)
        end
      else
        turnInStop = {
          kind = "bookTurnIn",
          sourceKind = "bookTurnIn",
          objectiveText = "Complete each book's separate turn-in at " .. tostring(librarian.name),
          points = { point },
          bookCandidates = candidates,
          bookTasks = candidates,
          librarianName = librarian.name,
        }
        stats.turnInCount = #candidates
      end
    end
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

function BookSources.FinalizeTurnIn(stop, routeStops)
  if type(stop) ~= "table" or stop.kind ~= "bookTurnIn" then return false end
  local selectedPickupIDs = {}
  for _, routeStop in ipairs(routeStops or {}) do
    if routeStop.kind == "bookPickup" and routeStop.bookItemID then
      selectedPickupIDs[routeStop.bookItemID] = true
    end
  end

  local tasks, plannedPickupCount = {}, 0
  for _, book in ipairs(stop.bookCandidates or {}) do
    if book.held or selectedPickupIDs[book.itemID] then
      tasks[#tasks + 1] = book
      if not book.held then plannedPickupCount = plannedPickupCount + 1 end
    end
  end
  if #tasks == 0 then return false end

  stop.bookTasks = tasks
  stop.questTitle = string.format("Turn in %d library book%s%s",
    #tasks, #tasks == 1 and "" or "s",
    plannedPickupCount > 0 and " after pickup" or "")
  if plannedPickupCount > 0 then
    stop.objectiveText = string.format(
      "After picking up %d book%s, turn them in at %s",
      plannedPickupCount, plannedPickupCount == 1 and "" or "s",
      tostring(stop.librarianName or "the librarian"))
  end
  stop.details = {}
  for _, book in ipairs(tasks) do
    stop.details[#stop.details + 1] = (book.held and "In your bags: " or "After pickup: ")
      .. book.name
  end
  return true
end
