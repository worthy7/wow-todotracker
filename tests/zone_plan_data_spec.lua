return function(Harness)
  Harness.test("zone-plan export sorts by median and marks hubs", function()
    local zonePlanData = dofile(
      ADDON_DIR .. "\\offline\\zone_plan_data.lua"
    )
    local result = zonePlanData.Build({
      profile = "independent-zone-plan-v3",
      assumptions = {
        optimality = "Best incumbent; optimality not proven.",
        dungeonLocations = "Dungeon coordinates are entrance proxies.",
      },
      byMapID = {
        ["13"] = {
          name = "Durotar",
          actionCount = 2,
          seedWalkingSeconds = 120,
          estimatedWalkingSeconds = 95,
          questTitles = { ["100"] = "Break Their Will" },
          planSteps = {
            { "quest-accept:100", "pickup", 100, 1, 123, 456 },
            { "quest-objective:100:goal:1", "objective", 100,
              1, 124, 457 },
          },
        },
        ["14"] = {
          name = "Test Hub",
          actionCount = 1,
          questTitles = { ["101"] = "Hub Quest" },
          planSteps = {
            { "quest-accept:101", "pickup", 101, 1, 130, 460 },
          },
        },
        ["15"] = {
          name = "Unknown Zone",
          actionCount = 1,
          questTitles = { ["102"] = "Unknown Zone Quest" },
          planSteps = {
            { "quest-accept:102", "pickup", 102, 1, 140, 470 },
          },
        },
      },
      byDungeonName = {
        ["empty dungeon"] = {
          name = "Empty Dungeon",
          actionCount = 0,
          questTitles = {},
          planSteps = {},
        },
        ["test dungeon"] = {
          name = "Test Dungeon",
          actionCount = 1,
          estimatedWalkingSeconds = 30,
          questTitles = { ["200"] = "Dungeon Quest" },
          planSteps = {
            { "quest-turnin:200", "turn-in", 200, 1, 10, 20 },
          },
        },
      },
    }, {
      hubThresholds = {
        medianLevel = 25,
        populationStandardDeviation = 15,
      },
      zones = {
        [13] = {
          medianLevel = 8,
          populationStandardDeviation = 10.76,
        },
        [14] = {
          medianLevel = 25,
          populationStandardDeviation = 15,
        },
      },
    })

    Harness.assertEqual(1, result.schemaVersion)
    Harness.assertEqual("independent-zone-plan-v3", result.profile)
    Harness.assertTrue(require("json").util.IsArray(result.zones))
    Harness.assertEqual(4, #result.zones,
      "empty profiles should not appear in the static viewer")
    Harness.assertEqual("Durotar", result.zones[1].name)
    Harness.assertEqual("map:13", result.zones[1].id)
    Harness.assertEqual(8, result.zones[1].medianLevel)
    Harness.assertEqual(false, result.zones[1].isHub)
    Harness.assertEqual(1, result.zones[1].steps[1].point.c)
    Harness.assertEqual(123, result.zones[1].steps[1].point.x)
    Harness.assertEqual("Break Their Will",
      result.zones[1].steps[1].questTitle)
    Harness.assertEqual("objective", result.zones[1].steps[2].actionKind)
    Harness.assertEqual("Test Hub", result.zones[2].name)
    Harness.assertEqual(25, result.zones[2].medianLevel)
    Harness.assertEqual(true, result.zones[2].isHub)
    Harness.assertEqual("Unknown Zone", result.zones[3].name)
    Harness.assertEqual(nil, result.zones[3].medianLevel)
    Harness.assertEqual("Test Dungeon", result.zones[4].name)
    Harness.assertEqual("dungeon:test dungeon", result.zones[4].id)
    Harness.assertEqual("Dungeon Quest", result.zones[4].steps[1].questTitle)
  end)
end
