return function(Harness, fixtures, loadAddonChunk)
  local specs = {}

  local function makeContext(options)
    options = options or {}
    local ToDo = {}
    loadAddonChunk("IntegrationPorts.lua", ToDo)
    if options.loadPlanner then
      loadAddonChunk("QuestSelection.lua", ToDo)
      loadAddonChunk("RouteEventPolicy.lua", ToDo)
      loadAddonChunk("RouteBuildLifecycle.lua", ToDo)
      loadAddonChunk("RouteRefreshCoordinator.lua", ToDo)
      loadAddonChunk("QuestieSources.lua", ToDo)
      loadAddonChunk("BookSources.lua", ToDo)
    end
    loadAddonChunk("WalkRouteRefinement.lua", ToDo)

    local player = fixtures.FakeWoWClient.new({
      position = { mapID = 101, x = 0, y = 0, zone = "West" },
    })
    local queryCount = 0
    local calculateCount = 0
    local yieldedFirstQuery = false
    local data = { nodes = {} }
    local planner = {
      dataSnapshot = data,
      walkSpeed = 10,
    }

    function planner:Data()
      return self.dataSnapshot
    end
    function planner:Character()
      return { known = {}, quotes = {} }
    end
    function planner:Movement()
      return { { name = "walk", speed = self.walkSpeed } }
    end
    planner.Distance = function(first, second)
      local dx, dy = first.x - second.x, first.y - second.y
      return math.sqrt(dx * dx + dy * dy)
    end
    function planner:WalkTime(distance)
      return distance / self.walkSpeed
    end
    function planner:WalkKey(first, second)
      return table.concat({
        tostring(first.c), tostring(first.x), tostring(first.y), tostring(first.zone),
        ">", tostring(second.c), tostring(second.x), tostring(second.y), tostring(second.zone),
      }, ":")
    end
    function planner:PlanMode(first, second, mode, context)
      Harness.assertEqual("walk", mode)
      Harness.assertEqual("A", context.fac)
      queryCount = queryCount + 1
      if options.yieldFirst and not yieldedFirstQuery then
        yieldedFirstQuery = true
        coroutine.yield()
      end
      local detour = first.zone ~= second.zone and 400 or 0
      return { seconds = self.Distance(first, second) / self.walkSpeed + detour }
    end
    function planner:Calculate()
      calculateCount = calculateCount + 1
    end
    function planner:Player()
      return {
        c = 0,
        x = player.position.x * 10000,
        y = player.position.y * 10000,
        zone = player.position.zone,
      }
    end
    function planner.EndpointRoleKey()
      return ""
    end

    local mapwise = { RoutePlanner = planner }
    ToDo.Ports.Set("wow", player)
    ToDo.Ports.Set("mapwise", mapwise)
    if options.loadPlanner then
      loadAddonChunk("FlowUpPlanner.lua", ToDo)
    end

    local west = { c = 0, x = 0, y = 0, zone = "West" }
    local east = { c = 0, x = 500, y = 0, zone = "East" }
    local north = { c = 0, x = 500, y = 700, zone = "East" }
    local stops = {
      { kind = "objective", point = east },
      { kind = "objective", point = north },
    }
    local baseline = function(first, second)
      return planner.Distance(first, second) / planner.walkSpeed
    end
    local settings = {
      enabled = true,
      minDistance = 100,
      maxDistance = 2000,
      clusterRadius = 0,
    }

    return {
      ToDo = ToDo,
      player = player,
      client = player,
      mapwise = mapwise,
      planner = planner,
      queryCount = function() return queryCount end,
      calculateCount = function() return calculateCount end,
      west = west,
      stops = stops,
      baseline = baseline,
      settings = settings,
    }
  end

  specs[#specs + 1] = {
    name = "walking paths refine direct costs and are cached across builds",
    callback = function()
      local context = makeContext()
      local updates = 0
      local walkingModel, stats, failure =
        context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
          context.stops,
          context.west,
          context.baseline,
          context.settings,
          nil,
          function()
            updates = updates + 1
          end
        )
      Harness.assertNotNil(walkingModel, failure)
      Harness.assertEqual(6, stats.refinedPairs)
      Harness.assertEqual(6, stats.queries)
      Harness.assertEqual(6, context.queryCount())
      Harness.assertEqual(1, updates)
      Harness.assertEqual(0, context.calculateCount(),
        "walking refinement must not change MapWise's visible route")

      local direct = context.baseline(context.west, context.stops[1].point)
      local refined = walkingModel(context.west, context.stops[1].point)
      Harness.assertTrue(refined > direct)

      local _, cachedStats = context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
        context.stops,
        context.west,
        context.baseline,
        context.settings
      )
      Harness.assertEqual(0, cachedStats.queries)
      Harness.assertEqual(6, cachedStats.cacheHits)
      Harness.assertEqual(6, cachedStats.processedPairs)
      Harness.assertEqual(6, context.queryCount())
    end,
  }

  specs[#specs + 1] = {
    name = "moving the fake player reuses task edges and measures new origin edges",
    callback = function()
      local context = makeContext()
      local firstModel, firstStats = context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
        context.stops,
        context.west,
        context.baseline,
        context.settings
      )
      Harness.assertNotNil(firstModel)
      Harness.assertEqual(6, firstStats.queries)

      context.player:SetPosition(101, 0.02, 0, "West")
      local newOrigin = context.planner:Player()
      local _, movedStats = context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
        context.stops,
        newOrigin,
        context.baseline,
        context.settings
      )
      Harness.assertEqual(4, movedStats.queries)
      Harness.assertEqual(2, movedStats.cacheHits)
      Harness.assertEqual(10, context.queryCount())
    end,
  }

  specs[#specs + 1] = {
    name = "recreating MapWise route data preserves cached walking edges",
    callback = function()
      local context = makeContext()
      local _, firstStats = context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
        context.stops,
        context.west,
        context.baseline,
        context.settings
      )
      Harness.assertEqual(6, firstStats.queries)

      context.planner.dataSnapshot = { nodes = {} }
      local _, recreatedStats = context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
        context.stops,
        context.west,
        context.baseline,
        context.settings
      )
      Harness.assertEqual(0, recreatedStats.queries)
      Harness.assertEqual(6, recreatedStats.cacheHits)
      Harness.assertNil(recreatedStats.cacheResetReason)
      Harness.assertEqual(6, context.queryCount())
    end,
  }

  specs[#specs + 1] = {
    name = "walking refinement processes all eligible edges and reports progress",
    callback = function()
      local context = makeContext()
      context.settings.maxQueries = 2
      local lastCompleted, lastTotal
      local walkingModel, stats, failure =
        context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
          context.stops,
          context.west,
          context.baseline,
          context.settings,
          function(completed, total)
            lastCompleted, lastTotal = completed, total
          end
        )
      Harness.assertNotNil(walkingModel, failure)
      Harness.assertEqual(6, stats.candidates)
      Harness.assertEqual(6, stats.processedPairs)
      Harness.assertEqual(6, stats.queries)
      Harness.assertEqual(6, stats.refinedPairs)
      Harness.assertEqual(6, context.queryCount())
      Harness.assertEqual(6, lastCompleted)
      Harness.assertEqual(6, lastTotal)
      Harness.assertEqual(0, context.calculateCount())
    end,
  }

  specs[#specs + 1] = {
    name = "walking edge cache retains a complete large candidate set",
    callback = function()
      local context = makeContext()
      local stops = {}
      for index = 1, 30 do
        stops[index] = {
          kind = "objective",
          point = { c = 0, x = index * 50, y = 0, zone = "West" },
        }
      end
      local settings = {
        minDistance = 100,
        maxDistance = 1500,
        clusterRadius = 0,
        maxQueries = 1,
      }

      local _, firstStats, failure =
        context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
          stops, context.west, context.baseline, settings)
      Harness.assertNil(failure)
      Harness.assertTrue(firstStats.candidates > 768)
      Harness.assertEqual(firstStats.candidates, firstStats.queries)
      Harness.assertEqual(firstStats.candidates, firstStats.processedPairs)

      local _, cachedStats = context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
        stops, context.west, context.baseline, settings)
      Harness.assertEqual(0, cachedStats.queries)
      Harness.assertEqual(firstStats.candidates, cachedStats.cacheHits)
      Harness.assertEqual(firstStats.candidates, cachedStats.processedPairs)
    end,
  }

  specs[#specs + 1] = {
    name = "replacing the MapWise endpoint invalidates its edge cache",
    callback = function()
      local context = makeContext()
      local _, firstStats = context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
        context.stops,
        context.west,
        context.baseline,
        context.settings
      )
      Harness.assertEqual(6, firstStats.queries)

      context.ToDo.Ports.Set("mapwise", { RoutePlanner = context.planner })
      local _, replacementStats =
        context.ToDo.WalkRouteRefinement.BuildWalkingTimeModel(
          context.stops,
          context.west,
          context.baseline,
          context.settings
        )
      Harness.assertEqual(6, replacementStats.queries)
      Harness.assertEqual(0, replacementStats.cacheHits)
      Harness.assertEqual(12, context.queryCount())
    end,
  }

  specs[#specs + 1] = {
    name = "background refinement resumes after fake combat ends",
    callback = function()
      local context = makeContext({ yieldFirst = true, loadPlanner = true })
      context.player.InCombatLockdown = function()
        return context.player.inCombat and 1 or 0
      end
      local finished, updateCount
      updateCount = 0
      local started, startError = context.ToDo.WalkRouteRefinement.StartBackground(
        context.stops,
        context.west,
        context.baseline,
        context.settings,
        nil,
        function()
          updateCount = updateCount + 1
        end,
        function(success, _, stats, failure)
          finished = {
            success = success,
            stats = stats,
            failure = failure,
          }
        end
      )
      Harness.assertTrue(started, startError)

      Harness.assertTrue(context.client:RunNextTimer())
      Harness.assertEqual(1, context.client:PendingTimerCount())
      context.player:SetCombat(true)
      Harness.assertTrue(context.client:RunNextTimer())
      Harness.assertEqual(0, context.client:PendingTimerCount())
      Harness.assertNil(finished)

      context.player:SetCombat(false)
      while context.client:RunNextTimer() do end
      Harness.assertNotNil(finished)
      Harness.assertTrue(finished.success, finished.failure)
      Harness.assertEqual(6, finished.stats.refinedPairs)
      Harness.assertTrue(updateCount > 0)
    end,
  }

  specs[#specs + 1] = {
    name = "cancelled background refinement cannot update a newer route",
    callback = function()
      local context = makeContext({ yieldFirst = true })
      local finished
      local started, startError = context.ToDo.WalkRouteRefinement.StartBackground(
        context.stops,
        context.west,
        context.baseline,
        context.settings,
        nil,
        nil,
        function() finished = true end
      )
      Harness.assertTrue(started, startError)
      Harness.assertTrue(context.client:RunNextTimer())
      Harness.assertEqual(1, context.queryCount())
      Harness.assertEqual(1, context.client:PendingTimerCount())

      context.ToDo.WalkRouteRefinement.CancelBackground()
      Harness.assertTrue(context.client:RunNextTimer())
      Harness.assertEqual(1, context.queryCount())
      Harness.assertNil(finished)
      Harness.assertEqual(0, context.client:PendingTimerCount())
    end,
  }

  return specs
end
