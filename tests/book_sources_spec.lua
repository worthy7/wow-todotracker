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

    local npcRecords = options.npcs or {}
    local npcIDs = {}
    for npcID in pairs(npcRecords) do
      npcIDs[#npcIDs + 1] = tonumber(npcID)
    end
    table.sort(npcIDs)
    local questieDB = { Npc = {}, Item = {}, Support = {} }
    function questieDB.Npc.GetAllIds()
      if options.npcIDsThrow then error("simulated NPC enumeration failure") end
      return npcIDs
    end
    function questieDB.Npc.GetAll(npcID, fields)
      local npc = npcRecords[tonumber(npcID)]
      if type(npc) ~= "table" then return end
      if type(fields) == "table" and fields[1] == "minLevel" then
        return { npc.minLevel, npc.maxLevel }
      end
      return {
        npc.name,
        npc.subName,
        npc.friendlyToFaction,
        npc.npcFlags or 0,
        npc.spawns,
      }
    end
    function questieDB.Support.Get(name)
      if name == "ZoneDB" then
        return {
          private = {
            areaIdToUiMapId = { [100] = 101 },
            areaIdToUiMapIdOverride = {},
          },
        }
      end
    end

    local endpoints = {
      wow = player,
      events = player,
      questie = {},
      questieDB = questieDB,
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

    loadAddonChunk("QuestieSources.lua", ToDo)
    return {
      api = { RoutePlanner = mapwise },
      bookSources = ToDo.BookSources,
      events = player,
      mapwise = mapwise,
      oneForAll = oneForAll,
      player = player,
      questieDB = questieDB,
    }
  end

  local function findPickup(stops, itemID)
    for _, stop in ipairs(stops or {}) do
      if stop.kind == "bookPickup" and stop.bookItemID == itemID then
        return stop
      end
    end
  end

  local function findTurnIn(stops, itemID)
    for _, stop in ipairs(stops or {}) do
      if stop.kind == "bookTurnIn" and tonumber(stop.bookItemID) == tonumber(itemID) then
        return stop
      end
    end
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
    local pickups, turnIns, stats = context.bookSources.CollectStops(
      context.api,
      true,
      false
    )

    Harness.assertEqual(1, #pickups)
    Harness.assertEqual("bookPickup", pickups[1].kind)
    Harness.assertEqual(1001, pickups[1].bookItemID)
    Harness.assertEqual(2001, pickups[1].bookQuestID)
    Harness.assertEqual(0, #turnIns)
    Harness.assertEqual(1, stats.pickupCount)
  end)

  add("book pickups use the nearest hostile NPC maximum level", function()
    local book = makeBook(1002, 2002, { x = 50, y = 50 })
    local context = makeContext({
      books = { book },
      npcs = {
        [301] = {
          name = "Friendly guard",
          friendlyToFaction = "A",
          minLevel = 60,
          maxLevel = 60,
          spawns = { [100] = { { 50, 50 } } },
        },
        [302] = {
          name = "Nearby hostile",
          minLevel = 20,
          maxLevel = 25,
          spawns = { [100] = { { 51, 50 } } },
        },
        [303] = {
          name = "Distant enemy",
          friendlyToFaction = "H",
          minLevel = 55,
          maxLevel = 60,
          spawns = { [100] = { { 60, 50 } } },
        },
      },
    })

    local pickups = context.bookSources.CollectStops(context.api, true, false)

    Harness.assertEqual(1, #pickups)
    Harness.assertEqual(25, pickups[1].taskLevel)
    Harness.assertStringContains(
      table.concat(pickups[1].details, " "), "Nearest hostile NPC level: 25")
  end)

  add("book pickup level falls back to the zone maximum and reports it", function()
    local book = makeBook(1003, 2003, { x = 50, y = 50 })
    local context = makeContext({
      books = { book },
      zoneLevels = { [101] = { 1, 55 } },
      npcs = {
        [304] = {
          name = "Unlevelled enemy",
          friendlyToFaction = "H",
          spawns = { [100] = { { 51, 50 } } },
        },
      },
    })

    local pickups = context.bookSources.CollectStops(context.api, true, false)

    Harness.assertEqual(1, #pickups)
    Harness.assertEqual(55, pickups[1].taskLevel)
    Harness.assertStringContains(
      table.concat(pickups[1].details, " "), "using zone maximum level 55")
  end)

  add("book pickup is unmapped when its danger level cannot be determined", function()
    local book = makeBook(1004, 2004, { x = 50, y = 50 })
    local context = makeContext({
      books = { book },
      npcs = {
        [305] = {
          name = "Unlevelled enemy",
          friendlyToFaction = "H",
          spawns = { [100] = { { 51, 50 } } },
        },
      },
    })

    local pickups, _, stats, _, unmapped =
      context.bookSources.CollectStops(context.api, true, false)

    Harness.assertEqual(0, #pickups)
    Harness.assertEqual(1, stats.pickupUnmapped)
    Harness.assertEqual(1, #unmapped)
    Harness.assertStringContains(unmapped[1].reason, "No nearby enemy NPC level")
    Harness.assertNil(unmapped[1].task.taskLevel)
  end)

  add("book pickup reports nearby-NPC lookup errors", function()
    local book = makeBook(1005, 2005, { x = 50, y = 50 })
    local context = makeContext({
      books = { book },
      npcIDsThrow = true,
    })

    local _, _, _, _, unmapped =
      context.bookSources.CollectStops(context.api, true, false)

    Harness.assertEqual(1, #unmapped)
    Harness.assertStringContains(unmapped[1].reason, "could not enumerate NPCs")
    Harness.assertStringContains(unmapped[1].reason, "simulated NPC enumeration failure")
  end)

  add("BookSources collects tasks from the captured master catalog", function()
    local book = makeBook(1008, 2008, { name = "Captured book" })
    local context = makeContext({ books = {} })
    local previousCatalog = ToDo.MasterDataCatalog
    local catalogReads = 0
    ToDo.MasterDataCatalog = {
      GetBookDefinitions = function()
        catalogReads = catalogReads + 1
        return { book }
      end,
    }
    context.oneForAll.BOOKS = nil
    context.oneForAll.ItemName = nil
    local ok, pickups = pcall(context.bookSources.CollectStops,
      context.api, true, false)
    ToDo.MasterDataCatalog = previousCatalog

    Harness.assertTrue(ok, tostring(pickups))
    Harness.assertEqual(1, catalogReads)
    Harness.assertEqual(1, #pickups)
    Harness.assertEqual(book.itemId, pickups[1].bookItemID)
    Harness.assertEqual("Captured book", pickups[1].questTitle)
  end)

  add("ITEM_PUSH matches the pushed icon to a needed book in the bags", function()
    local book = makeBook(1006, 2006)
    local stateOverrides = {}
    local context = makeContext({
      books = { book },
      stateOverrides = stateOverrides,
    })
    local iconFileID = 133740
    context.player.C_Item = {
      GetItemIconByID = function(itemID)
        if itemID == book.itemId then return iconFileID end
      end,
    }
    context.player:SetBagCount(book.itemId, 1)

    local needed, itemID = context.bookSources.IsNeededItemPush(34, iconFileID)
    Harness.assertTrue(needed)
    Harness.assertEqual(book.itemId, itemID)
    needed = context.bookSources.IsNeededItemPush(34, iconFileID + 1)
    Harness.assertFalse(needed)

    stateOverrides[book.itemId] = "done"
    needed = context.bookSources.IsNeededItemPush(34, iconFileID)
    Harness.assertFalse(needed)

    stateOverrides[book.itemId] = "questflag"
    needed = context.bookSources.IsNeededItemPush(34, iconFileID)
    Harness.assertFalse(needed)

    stateOverrides[book.itemId] = nil
    context.player:SetBagCount(book.itemId, 0)
    needed = context.bookSources.IsNeededItemPush(34, iconFileID)
    Harness.assertFalse(needed)
  end)

  add("ITEM_PUSH reports missing icon lookup APIs", function()
    local context = makeContext({ books = { makeBook(1007, 2007) } })
    local needed, reason = context.bookSources.IsNeededItemPush(34, 133740)

    Harness.assertNil(needed)
    Harness.assertStringContains(reason, "item icon file IDs")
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

    local pickups, turnIns = context.bookSources.CollectStops(
      context.api,
      true,
      true
    )
    Harness.assertEqual(0, #pickups)
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual("bookTurnIn", turnIns[1].kind)
    Harness.assertEqual(1, #turnIns[1].bookTasks)
    Harness.assertEqual(book.itemId, turnIns[1].bookTasks[1].itemID)
    Harness.assertEqual("Turn in " .. book.name, turnIns[1].questTitle)
  end)

  add("turning in a book removes the turn-in", function()
    local book = makeBook(1003, 2003)
    local context = makeContext({
      books = { book },
      quests = { [book.questId] = { active = true } },
    })
    context.player:PickUpBook(book.itemId)

    local _, turnIns = context.bookSources.CollectStops(context.api, false, true)
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual(1, #turnIns[1].bookTasks)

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

    local pickups, remainingTurnIns, stats = context.bookSources.CollectStops(
      context.api,
      true,
      true
    )
    Harness.assertEqual(0, #pickups)
    Harness.assertEqual(0, #remainingTurnIns)
    Harness.assertEqual(0, stats.pickupCount)
    Harness.assertEqual(0, stats.turnInCount)
  end)

  add("missing books schedule a linked future turn-in", function()
    local book = makeBook(1005, 2005)
    local context = makeContext({ books = { book } })

    local pickups, turnIns, stats =
      context.bookSources.CollectStops(context.api, true, true)

    Harness.assertEqual(1, #pickups)
    Harness.assertEqual(1, stats.turnInCount)
    Harness.assertEqual(1, #turnIns)
    Harness.assertEqual("bookTurnIn", turnIns[1].kind)
    Harness.assertEqual("book-pickup:" .. tostring(book.itemId),
      turnIns[1].requiredStopKeys[1])
    Harness.assertEqual("book-turn-in:" .. tostring(book.itemId),
      pickups[1].followupStopKeys[1])
    Harness.assertEqual(book.itemId, turnIns[1].bookTasks[1].itemID)
    Harness.assertTrue(turnIns[1].futureBookTurnIn)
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

    local pickups, turnIns, stats, warning, unmapped =
      context.bookSources.CollectStops(context.api, true, true)

    Harness.assertEqual(0, #pickups)
    Harness.assertEqual(0, #turnIns)
    Harness.assertEqual(1, stats.banked)
    Harness.assertEqual(1, stats.ambiguous)
    Harness.assertEqual(0, stats.pickupCount)
    Harness.assertEqual(0, stats.turnInCount)
    Harness.assertEqual(0, #unmapped)
    Harness.assertStringContains(warning, "bank")
    Harness.assertStringContains(warning, "quest-completion")
  end)

  add("each held and planned book has its own hand-in stop", function()
    local first = makeBook(1201, 2201)
    local selected = makeBook(1202, 2202)
    local unselected = makeBook(1203, 2203)
    local held = makeBook(1204, 2204)
    local context = makeContext({
      books = { first, selected, unselected, held },
      bags = { [held.itemId] = 1 },
    })

    local pickups, turnIns, stats = context.bookSources.CollectStops(
      context.api,
      true,
      true
    )
    Harness.assertEqual(3, #pickups)
    Harness.assertEqual(4, stats.turnInCount)
    Harness.assertEqual(4, #turnIns)
    for _, turnIn in ipairs(turnIns) do
      Harness.assertEqual(1, #turnIn.bookTasks)
    end
    Harness.assertNotNil(findPickup(pickups, first.itemId))
    Harness.assertNotNil(findPickup(pickups, selected.itemId))
    Harness.assertNotNil(findPickup(pickups, unselected.itemId))
    Harness.assertNotNil(findTurnIn(turnIns, held.itemId))
    Harness.assertTrue(findTurnIn(turnIns, held.itemId).bookTasks[1].held)
    for _, book in ipairs({ first, selected, unselected }) do
      local turnIn = findTurnIn(turnIns, book.itemId)
      Harness.assertNotNil(turnIn)
      Harness.assertTrue(turnIn.futureBookTurnIn)
    end
  end)

  add("held books use the Alliance librarian without unmapped turn-in tasks", function()
    local book = makeBook(1251, 2251)
    local context = makeContext({
      books = { book },
      faction = "Alliance",
      bags = { [book.itemId] = 1 },
    })

    local pickups, turnIns, stats, _, unmapped =
      context.bookSources.CollectStops(context.api, true, true)

    Harness.assertEqual(0, #pickups)
    Harness.assertEqual(1, #turnIns)
    local turnIn = turnIns[1]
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

  add("book locations remain unmapped when local map conversion is unavailable", function()
    local book = makeBook(1254, 2254)
    local context = makeContext({
      books = { book },
      worldPointMissing = true,
    })

    local pickups, _, stats, _, unmapped =
      context.bookSources.CollectStops(context.api, true, false)
    Harness.assertEqual(0, #pickups)
    Harness.assertEqual(1, stats.pickupUnmapped)
    Harness.assertEqual(1, #unmapped)
    Harness.assertStringContains(unmapped[1].reason, "client could not resolve")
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

    local pickups, turnIns, stats = context.bookSources.CollectStops(
      context.api, true, true, nil, true)
    Harness.assertEqual(1, #pickups)
    Harness.assertEqual(safeBook.itemId, pickups[1].bookItemID)
    Harness.assertEqual(2, stats.safeZoneFiltered)
    Harness.assertEqual(1, stats.safeZoneUnknownRanges)
    Harness.assertEqual(1, stats.pickupCount)

    Harness.assertEqual(2, #turnIns)
    Harness.assertNotNil(findTurnIn(turnIns, heldBook.itemId))
    Harness.assertNotNil(findTurnIn(turnIns, safeBook.itemId))
    Harness.assertNil(findTurnIn(turnIns, underlevelledBook.itemId))
    Harness.assertNil(findTurnIn(turnIns, unknownZoneBook.itemId))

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

    local _, turnIns, stats, _, unmapped =
      context.bookSources.CollectStops(context.api, false, true)

    Harness.assertEqual(1, #turnIns)
    local turnIn = turnIns[1]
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

    local ok, pickups, turnIns, stats, _, unmapped = pcall(function()
      return context.bookSources.CollectStops(context.api, true, true)
    end)
    Harness.assertTrue(ok, "CollectStops must not throw for missing coordinates")
    Harness.assertEqual(0, #pickups)
    Harness.assertEqual(0, #turnIns)
    Harness.assertEqual(2, stats.pickupUnmapped)
    Harness.assertEqual(2, stats.turnInUnmapped)
    Harness.assertEqual(4, #unmapped)
    Harness.assertTrue(hasUnmappedTitle(unmapped, noWorldPoint.name))
    Harness.assertTrue(hasUnmappedTitle(unmapped, noSourceCoordinates.name))
    local tasksByTitle = {}
    for _, item in ipairs(unmapped) do
      tasksByTitle[item.source .. ":" .. item.title] = item.task
    end
    for _, book in ipairs({ noWorldPoint, noSourceCoordinates }) do
      local pickup = tasksByTitle["Book pickups:" .. book.name]
      local turnInTask = tasksByTitle["Book turn-ins:" .. book.name]
      Harness.assertEqual("bookPickup", pickup.kind)
      Harness.assertEqual(book.questId, pickup.questID)
      Harness.assertEqual("Pick up this book", pickup.objectiveText)
      Harness.assertEqual("bookTurnIn", turnInTask.kind)
      Harness.assertEqual(book.itemId, turnInTask.bookItemID)
      Harness.assertTrue(turnInTask.futureBookTurnIn)
    end
  end)

  return specs
end
