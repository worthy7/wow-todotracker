return function(Harness)
  Harness.test("zone-plan export contains ordered catalog actions only", function()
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
    })

    Harness.assertEqual(1, result.schemaVersion)
    Harness.assertEqual("independent-zone-plan-v3", result.profile)
    Harness.assertTrue(require("json").util.IsArray(result.zones))
    Harness.assertEqual(2, #result.zones,
      "empty profiles should not appear in the static viewer")
    Harness.assertEqual("Durotar", result.zones[1].name)
    Harness.assertEqual("map:13", result.zones[1].id)
    Harness.assertEqual(1, result.zones[1].steps[1].point.c)
    Harness.assertEqual(123, result.zones[1].steps[1].point.x)
    Harness.assertEqual("Break Their Will",
      result.zones[1].steps[1].questTitle)
    Harness.assertEqual("objective", result.zones[1].steps[2].actionKind)
    Harness.assertEqual("Test Dungeon", result.zones[2].name)
    Harness.assertEqual("dungeon:test dungeon", result.zones[2].id)
    Harness.assertEqual("Dungeon Quest", result.zones[2].steps[1].questTitle)
  end)
end
