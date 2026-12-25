return function(Harness, loadAddonChunk)
  local namespace = {}
  loadAddonChunk("MaterialDisposition.lua", namespace)
  loadAddonChunk("MaterialAdvisor.lua", namespace)
  local disposition = namespace.MaterialDisposition

  Harness.test("Material disposition subtracts reserves and ranks profitable crafts", function()
    local result, reason = disposition.Build({
      recipes = {
        [100] = {
          recipeID = 100,
          name = "Test Breastplate",
          professionID = 164,
          outputItemID = 300,
          outputQuantity = 1,
          reagents = {
            { itemID = 10, count = 2 },
            { itemID = 20, count = 1 },
          },
        },
        [101] = {
          recipeID = 101,
          name = "Unlearned Breastplate",
          professionID = 164,
          outputItemID = 301,
          outputQuantity = 1,
          reagents = { { itemID = 10, count = 1 } },
        },
        [102] = {
          recipeID = 102,
          name = "Other Profession Item",
          professionName = "Tailoring",
          outputItemID = 302,
          reagents = { { itemID = 40, count = 1 } },
        },
      },
      knownRecipes = { [100] = true },
      bagItems = { [10] = 2, [20] = 2, [40] = 1 },
      bankItems = { [10] = 8, [20] = 0, [40] = 0 },
      reserved = { [10] = 3 },
      prices = {
        [10] = { auction = 1000, vendor = 100 },
        [20] = { auction = 100, vendor = 100 },
        [300] = { auction = 3000, vendor = 200 },
      },
      itemNames = { [10] = "Metal A", [20] = "Metal B", [300] = "Test Breastplate" },
    })

    Harness.assertNil(reason)
    Harness.assertEqual(2, #result.rows)
    Harness.assertEqual(1, #result.craftOptions)

    local metalA = result.rows[1].itemID == 10 and result.rows[1] or result.rows[2]
    Harness.assertEqual(10, metalA.itemID)
    Harness.assertEqual(3, metalA.reservedCount)
    Harness.assertEqual(7, metalA.surplusCount)
    Harness.assertEqual("auctionHouse", metalA.bestDirectSource)
    Harness.assertEqual(6650, metalA.auctionNetTotalCopper)
    local metalB = result.rows[1].itemID == 20 and result.rows[1] or result.rows[2]
    Harness.assertEqual("vendor", metalB.bestDirectSource)
    Harness.assertEqual(200, metalB.vendorTotalCopper)

    local craft = result.craftOptions[1]
    Harness.assertEqual(2, craft.maxCrafts)
    Harness.assertEqual(850, craft.gainPerCraftCopper)
    Harness.assertEqual(1700, craft.totalGainCopper)
  end)

  Harness.test("Material disposition withholds sale and craft estimates until bank is scanned", function()
    local result = disposition.Build({
      recipes = {
        [100] = {
          recipeID = 100,
          name = "Test Breastplate",
          professionID = 164,
          outputItemID = 300,
          reagents = { { itemID = 10, count = 1 } },
        },
      },
      knownRecipes = { [100] = true },
      bagItems = { [10] = 2 },
      reserved = {},
      prices = {
        [10] = { auction = 1000, vendor = 100 },
        [300] = { auction = 3000, vendor = 200 },
      },
    })

    Harness.assertFalse(result.bankKnown)
    Harness.assertEqual(1, #result.rows)
    Harness.assertNil(result.rows[1].surplusCount)
    Harness.assertNil(result.rows[1].bestDirectTotalCopper)
    Harness.assertEqual(0, #result.craftOptions)
  end)

  Harness.test("Materials advisor events debounce refreshes and mark closed windows dirty", function()
    local open, refreshCount, dirtyCount = true, 0, 0
    local scheduled = {}
    local handler = namespace.MaterialAdvisor.CreateRefreshEventHandler(
      function(delay, callback, label)
        scheduled[#scheduled + 1] = {
          delay = delay,
          callback = callback,
          label = label,
        }
        return true
      end,
      function() return open end,
      function() refreshCount = refreshCount + 1 end,
      function() dirtyCount = dirtyCount + 1 end)

    Harness.assertEqual(true, handler("BAG_UPDATE_DELAYED"))
    Harness.assertEqual(true, handler("PLAYERBANKSLOTS_CHANGED"))
    Harness.assertEqual(1, #scheduled)
    Harness.assertEqual(0.35, scheduled[1].delay)
    scheduled[1].callback()
    Harness.assertEqual(1, refreshCount)

    open = false
    Harness.assertEqual(true, handler("GET_ITEM_INFO_RECEIVED"))
    Harness.assertEqual(1, dirtyCount)
    Harness.assertEqual(false, handler("QUEST_LOG_UPDATE"))
  end)
end
