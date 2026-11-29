local service = require("offline.planner_service")

local REGION_KEY = "dungeon:deadmines"
local ENTRY_SECONDS = 40 * 60
local TARGETS = {
  { questID = 166, kind = "objective", inside = true,
    minimumLevelOneTaskSeconds = 600000 },
  { questID = 167, kind = "objective", inside = false,
    targetName = "Foreman Thistlenettle", minimumLevelOneTaskSeconds = 600000 },
  { questID = 168, kind = "objective", inside = false,
    targetName = "Undead Excavator", minimumLevelOneTaskSeconds = 600000 },
  { questID = 214, kind = "objective", inside = true },
  { questID = 373, kind = "availableQuest", inside = true,
    targetName = "Edwin VanCleef" },
  { questID = 2040, kind = "objective", inside = true },
  { questID = 92753, kind = "objective", inside = true },
}

local function hasDungeonRegion(stop, key)
  return type(stop.dungeonRegion) == "table"
    and stop.dungeonRegion.regionKey == key
end

local function targetPoints(stop)
  if type(stop.points) == "table" then return stop.points end
  if type(stop.point) == "table" then return { stop.point } end
  return {}
end

local function copyWithPoint(stop, point)
  local result = {}
  for key, value in pairs(stop) do result[key] = value end
  result.point = point
  return result
end

local function closeEnough(actual, expected)
  return math.abs(actual - expected) < 0.001
end

local stateExport = assert(service.LoadNamedStates().lvl1human)
local runtime = service.NewRuntime()
runtime:get_state(stateExport)
local addon = runtime._runtime.Addon()
local previousSearch = addon.GoalPlanner.SearchRoute
local auditFinished = false
local sentinel = "DEADMINES_TARGET_AUDIT_COMPLETE"

addon.GoalPlanner.SearchRoute = function(route, plan, player, origin, travel, options)
  if type(options) == "table" and options.candidatePreview then
    return previousSearch(route, plan, player, origin, travel, options)
  end
  if auditFinished then error("The Deadmines audit saw more than one goal search.", 0) end
  auditFinished = true

  local allStops = {}
  for _, stop in ipairs(route or {}) do allStops[#allStops + 1] = stop end
  for _, stop in ipairs(type(options) == "table" and options.potentialStops or {}) do
    allStops[#allStops + 1] = stop
  end

  local entryPoint
  for _, stop in ipairs(allStops) do
    if type(stop.dungeonRegion) == "table"
      and stop.dungeonRegion.regionKey == REGION_KEY then
      entryPoint = stop.dungeonRegion.entrancePoints
        and stop.dungeonRegion.entrancePoints[1]
      if entryPoint then break end
    end
  end
  assert(type(entryPoint) == "table",
    "The Deadmines entrance is missing a resolved world position.")

  local prepared, preparationError = addon.DungeonTravel.Prepare(allStops)
  assert(prepared, preparationError)
  local preparedByKey = {}
  for _, stop in ipairs(prepared) do
    if type(stop.routeKey) == "string" then preparedByKey[stop.routeKey] = stop end
  end

  local wrappedTravel = addon.DungeonTravel.Wrap(travel)
  local stateTravel = type(options.travelTimeForState) == "function"
    and addon.DungeonTravel.Wrap(options.travelTimeForState) or nil
  local function taskSecondsForState(stop, playerLevel, point)
    local durationStop = stop
    if type(point) == "table" and stop.point ~= point
      and not stop.displayPointBorrowed then
      durationStop = copyWithPoint(stop, point)
    end
    return addon.QuestXPProjection.EstimateStopTaskSeconds(durationStop, playerLevel)
  end

  local rows = {}
  for _, expected in ipairs(TARGETS) do
    local rawStop
    for _, stop in ipairs(allStops) do
      if tonumber(stop.questID) == expected.questID
        and stop.kind == expected.kind then
        rawStop = stop
        break
      end
    end
    assert(rawStop, string.format("Quest %d has no prepared %s task.",
      expected.questID, expected.kind))

    local preparedStop = preparedByKey[rawStop.routeKey]
    assert(preparedStop, "Quest task was lost during dungeon preparation: "
      .. tostring(rawStop.routeKey))
    assert(hasDungeonRegion(rawStop, REGION_KEY) == expected.inside,
      string.format("Quest %d has the wrong Deadmines region metadata.",
        expected.questID))
    assert((preparedStop.dungeonRegionKey == REGION_KEY) == expected.inside,
      string.format("Quest %d has the wrong prepared dungeon region.",
        expected.questID))

    local foundTarget = not expected.targetName
    for _, point in ipairs(targetPoints(rawStop)) do
      if point.targetName == expected.targetName or point.name == expected.targetName then
        foundTarget = true
      end
    end
    assert(foundTarget, string.format("Quest %d is missing expected target %s.",
      expected.questID, tostring(expected.targetName)))

    local estimate, estimateError = addon.GoalActionCost.Estimate(
      preparedStop, origin, wrappedTravel, {
        taskSecondsForState = taskSecondsForState,
        playerLevel = player.level,
        travelTimeForState = stateTravel,
        closestStopPoint = options.closestStopPoint,
        closestStopPointForState = options.closestStopPointForState,
        flightPathState = player,
      })
    assert(estimate, estimateError)
    assert(type(estimate.point) == "table",
      "Quest task has no resolved destination: " .. tostring(rawStop.routeKey))

    local directTravel
    for _, choice in ipairs(estimate.travelChoices or {}) do
      if type(choice.seconds) == "number"
        and (not directTravel or choice.seconds < directTravel) then
        directTravel = choice.seconds
      end
    end
    assert(type(directTravel) == "number",
      "Quest task has no usable direct travel estimate: " .. tostring(rawStop.routeKey))

    local baseTravelFunction = options.travelTimeForState or travel
    local basePoint = estimate.point
    if expected.inside then
      basePoint = {}
      for key, value in pairs(estimate.point) do
        if key ~= "dungeonRegionKey" and key ~= "dungeonName" then
          basePoint[key] = value
        end
      end
    end
    local baseTravel = baseTravelFunction(origin, basePoint, player)
    assert(type(baseTravel) == "number",
      "Could not calculate the unwrapped travel leg for " .. tostring(rawStop.routeKey))
    local expectedEntryCharge = expected.inside and ENTRY_SECONDS or 0
    assert(closeEnough(directTravel - baseTravel, expectedEntryCharge),
      string.format("Quest %d travel delta was %.3fs; expected %.3fs "
        .. "(prepared region %s, point region %s, base %.3fs, direct %.3fs).",
        expected.questID, directTravel - baseTravel, expectedEntryCharge,
        tostring(preparedStop.dungeonRegionKey),
        tostring(estimate.point.dungeonRegionKey), baseTravel, directTravel))

    if expected.minimumLevelOneTaskSeconds then
      local levelOneSeconds = taskSecondsForState(
        preparedStop, 1, estimate.point)
      assert(type(levelOneSeconds) == "number"
        and levelOneSeconds >= expected.minimumLevelOneTaskSeconds,
        string.format("Quest %d is missing its level/drop activity cost: %s seconds.",
          expected.questID, tostring(levelOneSeconds)))
    end

    rows[#rows + 1] = {
      questID = expected.questID,
      title = rawStop.questTitle or rawStop.title or tostring(expected.questID),
      target = estimate.point.targetName or estimate.point.name or "-",
      region = expected.inside and "instance" or "outside",
      travelSeconds = directTravel,
      taskSeconds = estimate.taskSeconds,
    }
  end

  table.sort(rows, function(left, right) return left.questID < right.questID end)
  io.write(string.format(
    "Deadmines target audit from level %d at (%s, %.1f, %.1f):\n",
    player.level, tostring(origin.c), origin.x, origin.y))
  for _, row in ipairs(rows) do
    io.write(string.format(
      "  %5d | %-8s | travel %8.1fs | activity %10.1fs | %s | %s\n",
      row.questID, row.region, row.travelSeconds, row.taskSeconds,
      row.title, row.target))
  end
  error(sentinel, 0)
end

local ok, failure = pcall(runtime.build_plan, runtime, stateExport, {
  settings = {
    planTarget = { mode = "allTasks" },
    constraints = { planningHorizonLevels = 22 },
  },
})
addon.GoalPlanner.SearchRoute = previousSearch
if not auditFinished then
  error("The Deadmines target audit did not reach the goal search: "
    .. tostring(failure), 0)
end
if ok or not tostring(failure):find(sentinel, 1, true) then error(failure, 0) end
print("PASS: Deadmines region metadata and direct costs verified.")
