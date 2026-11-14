return function(Harness, fixtures, ToDo, loadAddonChunk, portNames)
  local specs = {}

  local function add(name, callback)
    specs[#specs + 1] = {
      name = name,
      callback = callback,
    }
  end

  local function makeBook(itemID, questID, fields)
    local book = {
      itemId = itemID,
      questId = questID,
      name = "Library book " .. tostring(itemID),
      status = "verified",
      zone = "Test Zone",
      subzone = "Test Shelf",
      x = 25,
      y = 65,
      container = "Test bookcase",
    }
    for key, value in pairs(fields or {}) do
      book[key] = value
    end
    return book
  end

  local function makeContext(options)
    options = options or {}
    local player = fixtures.FakeWoWClient.new({
      level = options.level or 20,
      faction = options.faction or "Alliance",
      quests = options.quests,
      completedQuests = options.completedQuests,
      position = options.position,
      bags = options.bags,
      bank = options.bank,
    })
    if options.worldPointMissing then
      player.C_Map.GetWorldPosFromMapPos = function() return nil end
    elseif options.worldPointThrows then
      player.C_Map.GetWorldPosFromMapPos = function()
        error("simulated client map conversion failure")
      end
    end

    local mapwise = {}
    mapwise.World = function(first, second, third, fourth, fifth)
      local mapID, x, y, name
      if first == mapwise then
        mapID, x, y, name = second, third, fourth, fifth
      else
        mapID, x, y, name = first, second, third, fourth
      end

      if options.mapwiseThrows then
        error("simulated MapWise lookup failure")
      end
      if options.mapwiseMissing then
        return nil
      end
      return {
        c = mapID,
        x = x,
        y = y,
        name = name,
      }
    end
    mapwise.RoutePlanner = mapwise

    local oneForAll = {
      BOOKS = options.books or {},
      MAP_IDS = options.mapIDs or {
        ["Test Zone"] = 101,
      },
      ZONE_LEVELS = options.zoneLevels,
      BOOK_LIBRARIANS = options.bookLibrarians,
    }

    function oneForAll:GetBookState(book)
      local override = (options.stateOverrides or {})[book.itemId]
      if override then return override end
      if player.completedQuests[book.questId] then return "done" end
      if player:GetBagCount(book.itemId) > 0 then return "bag" end
      if player:GetBankCount(book.itemId) > 0 then return "bank" end
      return "missing"
    end

    oneForAll.ItemName = function(first, second, third)
      local itemID, fallback
      if first == oneForAll then
        itemID, fallback = second, third
      else
        itemID, fallback = first, second
      end
      for _, book in ipairs(oneForAll.BOOKS) do
        if book.itemId == itemID then
          return book.name or fallback
        end
      end
      return fallback
    end

    function oneForAll:FindMapID(zone)
      return self.MAP_IDS[zone]
    end

    local endpoints = {
      wow = player,
      events = player,
      questie = {},
      questieDB = {},
      mapwise = mapwise,
      oneForAll = oneForAll,
      timer = {},
    }
    local ports = ToDo.Ports
    ports.Reset()
    for _, name in ipairs(portNames) do
      ports.Set(name, endpoints[name])
    end

    -- Addon chunks receive the standard WoW (..., ToDo) arguments.
    loadAddonChunk("BookSources.lua", ToDo)
    if type(ToDo.BookSources) ~= "table" then
      error("BookSources.lua did not expose ToDo.BookSources")
    end

    return {
      api = { RoutePlanner = mapwise },
      bookSources = ToDo.BookSources,
      events = player,
      mapwise = mapwise,
      oneForAll = oneForAll,
      player = player,
    }
  end

  local function findPickup(stops, itemID)
    for _, stop in ipairs(stops or {}) do
      if stop.kind == "bookPickup" and stop.bookItemID == itemID then
        return stop
      end
    end
  end

  local function hasBookTask(tasks, itemID)
    for _, task in ipairs(tasks or {}) do
      if task.itemID == itemID then return true end
    end
    return false
  end

  local function hasUnmappedTitle(unmapped, title)
    for _, item in ipairs(unmapped or {}) do
      if item.title == title then return true end
    end
    return false
  end

  add("BookSources creates a pickup for a missing book", function()
    local book = makeBook(1001, 2001)
    local context = makeContext({ books = { book } })
    local pickups, turnIn, stats = context.bookSources.CollectStops(
      context.api,
      true,
      false
    )

    Harness.assertEqual(1, #pickups)
    Harness.assertEqual("bookPickup", pickups[1].kind)
    Harness.assertEqual(1001, pickups[1].bookItemID)
    Harness.assertEqual(2001, pickups[1].bookQuestID)
    Harness.assertNil(turnIn)
    Harness.assertEqual(1, stats.pickupCount)
  end)

  add("picking up a book changes bag ownership and yields a turn-in", function()
    local book = makeBook(1002, 2002)
    local context = makeContext({ books = { book } })
    local initialPickups = context.bookSources.CollectStops(
      context.api,
      true,
      false
    )
    Harness.assertNotNil(findPickup(initialPickups, book.itemId))
    Harness.assertEqual("missing", context.oneForAll:GetBookState(book))

    local bagUpdateObserved = false
    context.events:On("BAG_UPDATE_DELAYED", function(eventName)
      Harness.assertEqual("BAG_UPDATE_DELAYED", eventName)
      Harness.assertEqual(1, context.player:GetBagCount(book.itemId))
      bagUpdateObserved = true
    end)

    context.player:PickUpBook(book.itemId)
    Harness.assertTrue(bagUpdateObserved)
    Harness.assertEqual("bag", context.oneForAll:GetBookState(book))

    local pickups, turnIn = context.bookSources.CollectStops(
      context.api,
      true,
      true
    )
    Harness.assertEqual(0, #pickups)
    Harness.assertNotNil(turnIn)
    Harness.assertEqual("bookTurnIn", turnIn.kind)
    Harness.assertEqual(1, #turnIn.bookTasks)
    Harness.assertEqual(book.itemId, turnIn.bookTasks[1].itemID)
    Harness.assertEqual("Turn in 1 library book", turnIn.questTitle)
  end)

  add("turning in a book removes the turn-in", function()
    local book = makeBook(1003, 2003)
    local context = makeContext({
      books = { book },
      quests = { [book.questId] = { active = true } },
    })
    context.player:PickUpBook(book.itemId)

    local _, turnIn = context.bookSources.CollectStops(context.api, false, true)
    Harness.assertNotNil(turnIn)
    Harness.assertEqual(1, #turnIn.bookTasks)

    local bagUpdateObserved = false
    local questTurnInObserved = false
    context.events:On("BAG_UPDATE_DELAYED", function()
      Harness.assertEqual(0, context.player:GetBagCount(book.itemId))
      Harness.assertEqual(true, context.player.completedQuests[book.questId])
      bagUpdateObserved = true
    end)
    context.events:On("QUEST_TURNED_IN", function(eventName, questID)
      Harness.assertEqual("QUEST_TURNED_IN", eventName)
      Harness.assertEqual(book.questId, questID)
      Harness.assertEqual(nil, context.player.quests[book.questId])
      Harness.assertEqual(true, context.player.completedQuests[book.questId])
      Harness.assertEqual(0, context.player:GetBagCount(book.itemId))
      questTurnInObserved = true
    end)

    context.player:TurnInQuest(book.questId, book.itemId, 120, 25)
    Harness.assertTrue(bagUpdateObserved)
    Harness.assertTrue(questTurnInObserved)
    Harness.assertEqual("done", context.oneForAll:GetBookState(book))

    local pickups, remainingTurnIn, stats = context.bookSources.CollectStops(
      context.api,
      true,
      true
    )
    Harness.assertEqual(0, #pickups)
    Harness.assertNil(remainingTurnIn)
    Harness.assertEqual(0, stats.pickupCount)
    Harness.assertEqual(0, stats.turnInCount)
  end)

  add("missing books schedule pickup without a future turn-in", function()
    local book = makeBook(1005, 2005)
    local context = makeContext({ books = { book } })

    local pickups, turnIn, stats =
      context.bookSources.CollectStops(context.api, true, true)

    Harness.assertEqual(1, #pickups)
    Harness.assertNil(turnIn)
    Harness.assertEqual(0, stats.turnInCount)
  end)

  add("banked, ambiguous, done, and manual books are omitted", function()
    local banked = makeBook(1101, 2101)
    local ambiguous = makeBook(1102, 2102)
    local done = makeBook(1103, 2103)
    local manual = makeBook(1104, 2104)
    local context = makeContext({
      books = { banked, ambiguous, done, manual },
      bank = { [banked.itemId] = 1 },
      stateOverrides = {
        [ambiguous.itemId] = "questflag",
        [done.itemId] = "done",
        [manual.itemId] = "manual",
      },
    })

    local pickups, turnIn, stats, warning, unmapped =
      context.bookSources.CollectStops(context.api, true, true)

    Harness.assertEqual(0, #pickups)
    Harness.assertNil(turnIn)
    Harness.assertEqual(1, stats.banked)
    Harness.assertEqual(1, stats.ambiguous)
    Harness.assertEqual(0, stats.pickupCount)
    Harness.assertEqual(0, stats.turnInCount)
    Harness.assertEqual(0, #unmapped)
    Harness.assertStringContains(warning, "bank")
    Harness.assertStringContains(warning, "quest-completion")
  end)

  add("book turn-in includes only books currently in the bags", function()
    local first = makeBook(1201, 2201)
    local selected = makeBook(1202, 2202)
    local unselected = makeBook(1203, 2203)
    local held = makeBook(1204, 2204)
    local context = makeContext({
      books = { first, selected, unselected, held },
      bags = { [held.itemId] = 1 },
    })

    local pickups, turnIn = context.bookSources.CollectStops(
      context.api,
      true,
      true
    )
    Harness.assertEqual(3, #pickups)
    Harness.assertNotNil(turnIn)
    Harness.assertEqual(1, #turnIn.bookTasks)
    Harness.assertNotNil(findPickup(pickups, first.itemId))
    Harness.assertNotNil(findPickup(pickups, selected.itemId))
    Harness.assertNotNil(findPickup(pickups, unselected.itemId))
    Harness.assertEqual(held.itemId, turnIn.bookTasks[1].itemID)
    Harness.assertEqual(true, turnIn.bookTasks[1].held)
    Harness.assertEqual("Turn in 1 library book", turnIn.questTitle)
    Harness.assertFalse(hasBookTask(turnIn.bookTasks, first.itemId))
    Harness.assertFalse(hasBookTask(turnIn.bookTasks, selected.itemId))
    Harness.assertFalse(hasBookTask(turnIn.bookTasks, unselected.itemId))
  end)

  add("held books use the Alliance librarian without unmapped turn-in tasks", function()
    local book = makeBook(1251, 2251)
    local context = makeContext({
      books = { book },
      faction = "Alliance",
      bags = { [book.itemId] = 1 },
    })

    local pickups, turnIn, stats, _, unmapped =
      context.bookSources.CollectStops(context.api, true, true)

    Harness.assertEqual(0, #pickups)
    Harness.assertNotNil(turnIn)
    Harness.assertEqual(0, stats.turnInUnmapped)
    Harness.assertEqual(1, stats.turnInCount)
    Harness.assertEqual(0, #unmapped)
    Harness.assertEqual(1, #turnIn.bookTasks)
    Harness.assertEqual(book.itemId, turnIn.bookTasks[1].itemID)
    Harness.assertEqual(1453, turnIn.points[1].c)
    Harness.assertTrue(math.abs(turnIn.points[1].x - 0.376) < 0.000001)
    Harness.assertTrue(math.abs(turnIn.points[1].y - 0.808) < 0.000001)
    Harness.assertEqual("Garion Wendell", turnIn.points[1].name)
  end)

  add("book coordinates use local map conversion before MapWise fallback", function()
    local book = makeBook(1253, 2253)
    local context = makeContext({ books = { book } })
    context.mapwise.World = function()
      error("MapWise coordinate fallback should not be used")
    end

    local pickups = context.bookSources.CollectStops(context.api, true, false)
    Harness.assertEqual(1, #pickups)
    Harness.assertEqual(101, pickups[1].points[1].c)
  end)

  add("MapWise world conversion remains a fallback when local conversion is unavailable", function()
    local book = makeBook(1254, 2254)
    local context = makeContext({
      books = { book },
      worldPointMissing = true,
    })

    local pickups = context.bookSources.CollectStops(context.api, true, false)
    Harness.assertEqual(1, #pickups)
    Harness.assertEqual(101, pickups[1].points[1].c)
    Harness.assertEqual(0.25, pickups[1].points[1].x)
    Harness.assertEqual(0.65, pickups[1].points[1].y)
  end)

  add("safe book-zone filter hides underlevelled and unknown zones", function()
    local safeBook = makeBook(1010, 2010, { zone = "Safe Zone" })
    local underlevelledBook = makeBook(1011, 2011, { zone = "High Zone" })
    local unknownZoneBook = makeBook(1012, 2012, { zone = "Unknown Zone" })
    local heldBook = makeBook(1013, 2013, { zone = "High Zone" })
    local context = makeContext({
      level = 20,
      books = { safeBook, underlevelledBook, unknownZoneBook, heldBook },
      bags = { [1013] = 1 },
      mapIDs = {
        ["Safe Zone"] = 101,
        ["High Zone"] = 102,
        ["Unknown Zone"] = 103,
      },
      zoneLevels = {
        [101] = { 15, 25 },
        [102] = { 21, 30 },
      },
    })

    local pickups, turnIn, stats = context.bookSources.CollectStops(
      context.api, true, true, nil, true)
    Harness.assertEqual(1, #pickups)
    Harness.assertEqual(safeBook.itemId, pickups[1].bookItemID)
    Harness.assertEqual(2, stats.safeZoneFiltered)
    Harness.assertEqual(1, stats.safeZoneUnknownRanges)
    Harness.assertEqual(1, stats.pickupCount)

    Harness.assertEqual(1, #turnIn.bookTasks)
    Harness.assertTrue(hasBookTask(turnIn.bookTasks, heldBook.itemId))
    Harness.assertFalse(hasBookTask(turnIn.bookTasks, safeBook.itemId))
    Harness.assertFalse(hasBookTask(turnIn.bookTasks, underlevelledBook.itemId))
    Harness.assertFalse(hasBookTask(turnIn.bookTasks, unknownZoneBook.itemId))

    context.player:LevelUp(21)
    pickups = context.bookSources.CollectStops(context.api, true, false, nil, true)
    Harness.assertEqual(2, #pickups)
  end)

  add("held books use the Horde librarian when OneForAll has no location table", function()
    local book = makeBook(1252, 2252)
    local context = makeContext({
      books = { book },
      bags = { [book.itemId] = 1 },
      faction = "Horde",
    })

    local _, turnIn, stats, _, unmapped =
      context.bookSources.CollectStops(context.api, false, true)

    Harness.assertNotNil(turnIn)
    Harness.assertEqual(1, stats.turnInCount)
    Harness.assertEqual(0, stats.turnInUnmapped)
    Harness.assertEqual(0, #unmapped)
    Harness.assertEqual(1, #turnIn.bookTasks)
    Harness.assertEqual(book.itemId, turnIn.bookTasks[1].itemID)
    Harness.assertEqual(1458, turnIn.points[1].c)
    Harness.assertTrue(math.abs(turnIn.points[1].x - 0.734) < 0.000001)
    Harness.assertTrue(math.abs(turnIn.points[1].y - 0.33) < 0.000001)
    Harness.assertEqual("Owen Thadd", turnIn.points[1].name)
  end)

  add("missing client world coordinates are unmapped without throwing", function()
    local noWorldPoint = makeBook(1301, 2301, {
      name = "No MapWise point",
    })
    local noSourceCoordinates = makeBook(1302, 2302, {
      name = "No source coordinates",
    })
    noSourceCoordinates.x = nil
    noSourceCoordinates.y = nil
    local context = makeContext({
      books = { noWorldPoint, noSourceCoordinates },
      worldPointMissing = true,
      mapwiseMissing = true,
    })

    local ok, pickups, turnIn, stats, _, unmapped = pcall(function()
      return context.bookSources.CollectStops(context.api, true, false)
    end)
    Harness.assertTrue(ok, "CollectStops must not throw for missing coordinates")
    Harness.assertEqual(0, #pickups)
    Harness.assertNil(turnIn)
    Harness.assertEqual(2, stats.pickupUnmapped)
    Harness.assertEqual(2, #unmapped)
    Harness.assertTrue(hasUnmappedTitle(unmapped, noWorldPoint.name))
    Harness.assertTrue(hasUnmappedTitle(unmapped, noSourceCoordinates.name))
    for _, item in ipairs(unmapped) do
      Harness.assertEqual("Book pickups", item.source)
    end
  end)

  return specs
end
