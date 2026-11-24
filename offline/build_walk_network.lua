-- Builds core\WalkNetworkData.lua: a per-continent graph of MapWise walking
-- costs between clusters of master-catalog quest locations, plus the
-- all-pairs detour ratios the runtime looks up. Run after QuestieDB or
-- MapWise route data changes:
--   lua offline\build_walk_network.lua [--cell 250] [--radius 900]
--     [--neighbors 10] [--continent C] [--limit N] [--merge FILE] [--out FILE]
--   lua offline\build_walk_network.lua --roads --continent C
--     --merge core\WalkNetworkData.lua --out core\WalkNetworkData.lua
--   lua offline\build_walk_network.lua --connect --continent C
--     --merge core\WalkNetworkData.lua --out core\WalkNetworkData.lua
-- --reuse recomputes the ratios from the edges already in --out without
-- querying MapWise again.
local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local offlineDir = source:match("^(.*)\\[^\\]+$") or "offline"
local addonDir = offlineDir:match("^(.*)\\[^\\]+$") or "."
local service = dofile(offlineDir .. "\\planner_service.lua")

local BASE_SPEED = 7
local RATIO_BASE = 1.04
-- Printable symbols that need no escaping in a quoted Lua string; the last
-- one marks unconnected node pairs.
local RATIO_ALPHABET = (function()
  local symbols = {}
  for code = 35, 126 do
    if code ~= 92 then symbols[#symbols + 1] = string.char(code) end
  end
  return table.concat(symbols)
end)()

local function parseArguments(arguments)
  local options = {
    cell = 250, radius = 900, neighbors = 10, state = "lvl1human",
    out = addonDir .. "\\core\\WalkNetworkData.lua",
  }
  local index = 1
  while index <= #arguments do
    local name, value = arguments[index], arguments[index + 1]
    local key = name:match("^%-%-(%a+)$")
    if key == "reuse" or key == "roads" or key == "connect" then
      options[key] = true
      index = index + 1
    else
      if not key or options[key] == nil and key ~= "continent" and key ~= "limit"
        and key ~= "merge" then
        error("Unknown argument: " .. tostring(name), 0)
      end
      if key == "out" or key == "state" or key == "merge" then
        if not value then error(name .. " requires a path", 0) end
        options[key] = value
      else
        options[key] = tonumber(value) or error(name .. " requires a number", 0)
        if key == "cell" then options.cellProvided = true end
      end
      index = index + 2
    end
  end
  if (options.roads or options.connect) and not options.continent then
    error("--roads and --connect require --continent", 0)
  end
  if (options.roads or options.connect) and not options.merge then
    error("--roads and --connect require --merge to preserve the existing network", 0)
  end
  if options.roads and options.connect then error("--roads cannot be used with --connect", 0) end
  if options.merge and options.reuse then error("--merge cannot be used with --reuse", 0) end
  return options
end

local function log(format, ...)
  io.stderr:write(string.format(format, ...), "\n")
end

local function distance(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

local function collectPoints(ToDo, terrainLoaders)
  local ids = ToDo.Ports.Get("questieDB").Quest.GetAllIds()
  local byContinent = {}
  local function add(point)
    if type(point) == "table" and terrainLoaders[point.c]
      and type(point.x) == "number" and type(point.y) == "number" then
      local list = byContinent[point.c] or {}
      byContinent[point.c] = list
      list[#list + 1] = point
    end
  end
  for _, questID in ipairs(ids) do
    local ok, plan = pcall(ToDo.MasterDataCatalog.GetQuestTaskData, questID)
    if ok and type(plan) == "table" then
      for _, records in ipairs({ plan.starts or {}, plan.turnIns or {} }) do
        for _, record in ipairs(records) do
          for _, point in ipairs(record.positions or {}) do add(point) end
        end
      end
      for _, goal in ipairs(plan.goals or {}) do
        for _, point in ipairs(goal.points or {}) do add(point) end
      end
    end
  end
  return byContinent, #ids
end

-- One node per occupied grid cell: the catalog point nearest the cell mean,
-- so every node is a real spawn location rather than an arbitrary coordinate.
local function clusterNodes(points, cellSize)
  local cells, order = {}, {}
  for _, point in ipairs(points) do
    local key = math.floor(point.x / cellSize) .. ":" .. math.floor(point.y / cellSize)
    local cell = cells[key]
    if not cell then
      cell = { sumX = 0, sumY = 0, points = {} }
      cells[key] = cell
      order[#order + 1] = key
    end
    cell.sumX, cell.sumY = cell.sumX + point.x, cell.sumY + point.y
    cell.points[#cell.points + 1] = point
  end
  table.sort(order)
  local nodes = {}
  for _, key in ipairs(order) do
    local cell = cells[key]
    local mean = { x = cell.sumX / #cell.points, y = cell.sumY / #cell.points }
    local best, bestDistance
    for _, point in ipairs(cell.points) do
      local d = distance(point, mean)
      if not bestDistance or d < bestDistance then best, bestDistance = point, d end
    end
    nodes[#nodes + 1] = { c = best.c, x = best.x, y = best.y, zone = best.zone }
  end
  return nodes
end

local function neighborPairs(nodes, radius, limit)
  local buckets = {}
  local function bucketKey(x, y)
    return math.floor(x / radius) .. ":" .. math.floor(y / radius)
  end
  for index, node in ipairs(nodes) do
    local key = bucketKey(node.x, node.y)
    buckets[key] = buckets[key] or {}
    table.insert(buckets[key], index)
  end
  local pairsByKey, pairList = {}, {}
  for index, node in ipairs(nodes) do
    local bx, by = math.floor(node.x / radius), math.floor(node.y / radius)
    local nearby = {}
    for dx = -1, 1 do
      for dy = -1, 1 do
        for _, other in ipairs(buckets[(bx + dx) .. ":" .. (by + dy)] or {}) do
          if other ~= index then
            local d = distance(node, nodes[other])
            if d <= radius then nearby[#nearby + 1] = { index = other, d = d } end
          end
        end
      end
    end
    table.sort(nearby, function(l, r)
      if l.d ~= r.d then return l.d < r.d end
      return l.index < r.index
    end)
    for rank = 1, math.min(limit, #nearby) do
      local first, second = index, nearby[rank].index
      if first > second then first, second = second, first end
      local key = first .. ":" .. second
      if not pairsByKey[key] then
        pairsByKey[key] = true
        pairList[#pairList + 1] = { first, second }
      end
    end
  end
  return pairList
end

local function newWorker(planner, shared)
  local worker = setmetatable({
    data = shared.data,
    walkCache = {},
    accessCache = {},
    progress = {},
    terrain = shared.terrain,
    roads = shared.roads,
    quantum = 2,
    slice = 0,
  }, { __index = planner })
  return worker
end

local function measureEdges(planner, nodes, pairList, limit)
  local shared = { data = planner:Data(), terrain = {} }
  local context = {
    fac = "A", known = {}, quotes = {},
    movement = { { name = "Walk", speed = BASE_SPEED, cast = 0 } },
  }
  local worker = newWorker(planner, shared)
  local edges, failures, started = {}, {}, os.clock()
  local count = limit and math.min(limit, #pairList) or #pairList
  for index = 1, count do
    if index % 400 == 0 then
      shared.roads = worker.roads
      worker = newWorker(planner, shared)
      collectgarbage()
    end
    local pair = pairList[index]
    local from, to = nodes[pair[1]], nodes[pair[2]]
    local ok, route = pcall(worker.PlanMode, worker, from, to, "walk", context)
    local yards
    if ok and type(route) == "table" and not route.error and not route.pending
      and not route.directionOnly and type(route.seconds) == "number"
      and route.seconds >= 0 then
      yards = route.seconds * BASE_SPEED
    else
      -- Wilderness spawns often have no verified road access; the terrain
      -- raster still measures the local walk (swimming counts 1.5x slower).
      local terrainOK, walk = pcall(worker.TerrainWalk, worker, from, to)
      if terrainOK and type(walk) == "table" and type(walk.distance) == "number" then
        yards = walk.distance + 0.5 * (walk.water or 0)
        failures.terrain = (failures.terrain or 0) + 1
      else
        local reason = not ok and "exception"
          or type(route) == "table" and (route.reason
            or route.error and tostring(route.error):sub(1, 70)
            or route.directionOnly and "direction only" or "no seconds")
          or "invalid"
        failures[reason] = (failures[reason] or 0) + 1
      end
    end
    if yards then
      edges[#edges + 1] = { pair[1], pair[2],
        math.floor(math.max(yards, distance(from, to)) + 0.5) }
    end
    if index % 250 == 0 then
      local elapsed = os.clock() - started
      log("  %d/%d edges (%d ok) %.0fs elapsed, ~%.0fs left", index, count,
        #edges, elapsed, elapsed / index * (count - index))
    end
  end
  return edges, failures
end

local function shortestFrom(adjacency, source)
  local distances = {}
  for index = 1, #adjacency do distances[index] = math.huge end
  distances[source] = 0
  local heapNodes, heapCosts, size = { source }, { 0 }, 1
  while size > 0 do
    local node, cost = heapNodes[1], heapCosts[1]
    heapNodes[1], heapCosts[1] = heapNodes[size], heapCosts[size]
    heapNodes[size], heapCosts[size] = nil, nil
    size = size - 1
    local index = 1
    while true do
      local left, smallest = index * 2, index
      if left <= size and heapCosts[left] < heapCosts[smallest] then smallest = left end
      if left + 1 <= size and heapCosts[left + 1] < heapCosts[smallest] then
        smallest = left + 1
      end
      if smallest == index then break end
      heapNodes[index], heapNodes[smallest] = heapNodes[smallest], heapNodes[index]
      heapCosts[index], heapCosts[smallest] = heapCosts[smallest], heapCosts[index]
      index = smallest
    end
    if cost <= distances[node] then
      local list = adjacency[node]
      for offset = 1, #list - 1, 2 do
        local neighbor, nextCost = list[offset], cost + list[offset + 1]
        if nextCost < distances[neighbor] then
          distances[neighbor] = nextCost
          size = size + 1
          heapNodes[size], heapCosts[size] = neighbor, nextCost
          local child = size
          while child > 1 do
            local parent = math.floor(child / 2)
            if heapCosts[parent] <= heapCosts[child] then break end
            heapNodes[parent], heapNodes[child] = heapNodes[child], heapNodes[parent]
            heapCosts[parent], heapCosts[child] = heapCosts[child], heapCosts[parent]
            child = parent
          end
        end
      end
    end
  end
  return distances
end

local function roadDistances(nodes, edges)
  local adjacency = {}
  for index = 1, #nodes do adjacency[index] = {} end
  for _, edge in ipairs(edges) do
    local from, to = adjacency[edge[1]], adjacency[edge[2]]
    from[#from + 1], from[#from + 2] = edge[2], edge[3]
    to[#to + 1], to[#to + 2] = edge[1], edge[3]
  end
  local rows = {}
  for first = 1, #nodes - 1 do
    local distances = shortestFrom(adjacency, first)
    local row = {}
    for second = first + 1, #nodes do
      row[#row + 1] = distances[second] ~= math.huge and distances[second] or false
    end
    rows[first] = row
  end
  return rows
end

local function reviewedRoads(mapwise, continent)
  assert(mapwise.RouteRoads and type(mapwise.RouteRoads.Build) == "function",
    "MapWise road graph is unavailable.")
  local graph = mapwise.RouteRoads:Build()
  local nodes, edges, indices = {}, {}, {}
  local function index(id)
    if not indices[id] then
      local point = graph.nodes[id]
      nodes[#nodes + 1] = { x = point.x, y = point.y }
      indices[id] = #nodes
    end
    return indices[id]
  end
  for _, edge in ipairs(graph.edges) do
    local from, to = graph.nodes[edge.a], graph.nodes[edge.b]
    if from.c == continent and to.c == continent and edge.k == "walk"
      and edge.status == "user_reviewed" then
      assert(not edge.path and not edge.transition and not edge.direction,
        "Reviewed road has unsupported geometry or direction.")
      edges[#edges + 1] = { index(edge.a), index(edge.b), edge.distance }
    end
  end
  assert(#edges > 0, "No reviewed walking roads found for world " .. continent)
  return { nodes = nodes, edges = edges, roadProjection = true }
end

local function reviewedRoadWalk(route)
  if type(route) ~= "table" or route.error or route.pending or route.directionOnly
    or type(route.seconds) ~= "number" or route.seconds - route.seconds ~= 0
    or route.seconds < 0 then return false end
  local hasRoad = false
  for index, leg in ipairs(route.legs or {}) do
    if leg.k ~= "walk" then return false end
    if leg.road then
      if type(leg.segments) ~= "table" or #leg.segments == 0 then return false end
      for _, segment in ipairs(leg.segments) do
        if segment.status ~= "user_reviewed" then return false end
      end
      hasRoad = true
    elseif not leg.directionOnly or index ~= 1 and index ~= #route.legs then
      return false
    end
  end
  return hasRoad
end

local function connectComponents(planner, entry, points, continent)
  assert(not entry.roadProjection, "--connect requires a quest-location network.")
  local nodes, parent, counts, samples = entry.nodes, {}, {}, {}
  for index = 1, #nodes do parent[index] = index end
  local function root(index)
    while parent[index] ~= index do
      parent[index] = parent[parent[index]]
      index = parent[index]
    end
    return index
  end
  for _, edge in ipairs(entry.edges) do
    local first, second = root(edge[1]), root(edge[2])
    if first ~= second then parent[first] = second end
  end
  for index = 1, #nodes do
    local component = root(index)
    counts[component] = (counts[component] or 0) + 1
  end
  local main, size
  for component, count in pairs(counts) do
    if not size or count > size or count == size and component < main then
      main, size = component, count
    end
  end
  assert(main, "The merged walking network contains no nodes.")
  for _, point in ipairs(points or {}) do
    local key = string.format("%.1f:%.1f", point.x, point.y)
    if not samples[key] then samples[key] = point end
  end
  local function sample(index)
    local node = nodes[index]
    return samples[string.format("%.1f:%.1f", node.x, node.y)]
  end
  local components = {}
  for component in pairs(counts) do
    if component ~= main then components[#components + 1] = component end
  end
  table.sort(components)
  local worker = newWorker(planner, { data = planner:Data(), terrain = {} })
  local context = { fac = "A", known = {}, quotes = {},
    movement = { { name = "Walk", speed = BASE_SPEED, cast = 0 } } }
  entry.estimatedBridges = entry.estimatedBridges or {}
  local added = 0
  for _, component in ipairs(components) do
    local candidates = {}
    for first = 1, #nodes do
      if root(first) == component and sample(first) then
        for second = 1, #nodes do
          if root(second) == main and sample(second) then
            candidates[#candidates + 1] = { first, second, distance(nodes[first], nodes[second]) }
          end
        end
      end
    end
    table.sort(candidates, function(left, right)
      if left[3] ~= right[3] then return left[3] < right[3] end
      if left[1] ~= right[1] then return left[1] < right[1] end
      return left[2] < right[2]
    end)
    local connected
    for index = 1, math.min(50, #candidates) do
      local pair = candidates[index]
      local route = worker:PlanMode(sample(pair[1]), sample(pair[2]), "walk", context)
      if reviewedRoadWalk(route) then
        local yards = math.floor(math.max(route.seconds * BASE_SPEED, pair[3]) + 0.5)
        entry.edges[#entry.edges + 1] = { pair[1], pair[2], yards }
        entry.estimatedBridges[#entry.estimatedBridges + 1] = #entry.edges
        parent[root(pair[1])] = main
        added = added + 1
        connected = true
        log("Continent %d: connected component %d via nodes %d and %d (%d yd)",
          continent, component, pair[1], pair[2], yards)
        break
      end
    end
    if not connected then
      log("Continent %d: component %d remains disconnected (no reviewed road route among %d candidates)",
        continent, component, math.min(50, #candidates))
    end
  end
  return added
end

-- Row i encodes, for every node j > i, the shortest network path divided by
-- the nodes' straight-line distance (at least one cell), as RATIO_BASE^k.
local function detourRatios(nodes, edges, cellSize)
  local adjacency = {}
  for index = 1, #nodes do adjacency[index] = {} end
  for _, edge in ipairs(edges) do
    local from, to, yards = adjacency[edge[1]], adjacency[edge[2]], edge[3]
    from[#from + 1], from[#from + 2] = edge[2], yards
    to[#to + 1], to[#to + 2] = edge[1], yards
  end
  local maxLevel, unreachable = #RATIO_ALPHABET - 2, RATIO_ALPHABET:sub(-1)
  local logBase = math.log(RATIO_BASE)
  local rows, connected = {}, 0
  for first = 1, #nodes - 1 do
    local distances = shortestFrom(adjacency, first)
    local symbols = {}
    for second = first + 1, #nodes do
      local path = distances[second]
      if path == math.huge then
        symbols[#symbols + 1] = unreachable
      else
        connected = connected + 1
        local ratio = path / math.max(distance(nodes[first], nodes[second]), cellSize)
        local level = math.floor(math.log(math.max(1, ratio)) / logBase + 0.5)
        level = math.max(0, math.min(maxLevel, level))
        symbols[#symbols + 1] = RATIO_ALPHABET:sub(level + 1, level + 1)
      end
    end
    rows[first] = table.concat(symbols)
  end
  return rows, connected
end

local function writeData(path, options, continents)
  local file = assert(io.open(path, "wb"))
  file:write("-- Generated by offline\\build_walk_network.lua from MapWise walking",
    " and road data. Do not edit by hand.\n")
  file:write("local _, ToDo = ...\n")
  file:write("ToDo.WalkNetworkData = {\n")
  file:write(string.format("  version = 2,\n  speed = %d,\n  cell = %d,\n",
    BASE_SPEED, options.cell))
  file:write(string.format("  ratioBase = %.2f,\n  ratioAlphabet = %q,\n",
    RATIO_BASE, RATIO_ALPHABET))
  file:write("  continents = {\n")
  local ids = {}
  for continent in pairs(continents) do ids[#ids + 1] = continent end
  table.sort(ids)
  for _, continent in ipairs(ids) do
    local entry = continents[continent]
    file:write(string.format("    [%d] = {\n      nodes = {", continent))
    for index, node in ipairs(entry.nodes) do
      if index % 8 == 1 then file:write("\n        ") end
      file:write(string.format(entry.roadProjection and "%.3f,%.3f," or "%.1f,%.1f,",
        node.x, node.y))
    end
    file:write("\n      },\n      edges = {")
    for index, edge in ipairs(entry.edges) do
      if index % 10 == 1 then file:write("\n        ") end
      file:write(string.format(entry.roadProjection and "%d,%d,%.3f," or "%d,%d,%d,",
        edge[1], edge[2], edge[3]))
    end
    if entry.roadProjection then
      file:write("\n      },\n      roadProjection = true,\n      roadDistances = {\n")
      for _, row in ipairs(entry.roadDistances) do
        file:write("        {")
        for _, value in ipairs(row) do
          file:write(value and string.format("%.3f,", value) or "false,")
        end
        file:write("},\n")
      end
    else
      file:write("\n      },\n      ratios = {\n")
      for _, row in ipairs(entry.ratios) do
        file:write("        \"", row, "\",\n")
      end
    end
    file:write("      },\n")
    if entry.estimatedBridges then
      file:write("      estimatedBridges = {")
      for _, index in ipairs(entry.estimatedBridges) do file:write(index, ",") end
      file:write("},\n")
    end
    file:write("    },\n")
  end
  file:write("  },\n}\n")
  file:close()
end

local function loadMeasuredContinents(path)
  local chunk = assert(loadfile(path))
  local ToDo = {}
  chunk(nil, ToDo)
  local data = ToDo.WalkNetworkData
  assert(type(data) == "table" and type(data.continents) == "table",
    path .. " has no walking network to reuse")
  local continents = {}
  for continent, entry in pairs(data.continents) do
    local nodes, edges = {}, {}
    for index = 1, #entry.nodes - 1, 2 do
      nodes[#nodes + 1] = { x = entry.nodes[index], y = entry.nodes[index + 1] }
    end
    for index = 1, #entry.edges - 2, 3 do
      edges[#edges + 1] = { entry.edges[index], entry.edges[index + 1], entry.edges[index + 2] }
    end
    continents[continent] = { nodes = nodes, edges = edges, ratios = entry.ratios,
      roadProjection = entry.roadProjection, roadDistances = entry.roadDistances,
      estimatedBridges = entry.estimatedBridges }
  end
  return continents, data.cell, data
end

local function addRatios(continents, cellSize)
  for continent, entry in pairs(continents) do
    local started = os.clock()
    if entry.roadProjection then
      entry.roadDistances = roadDistances(entry.nodes, entry.edges)
      log("Continent %d: road distances for %d nodes in %.0fs",
        continent, #entry.nodes, os.clock() - started)
    else
      local connected
      entry.ratios, connected = detourRatios(entry.nodes, entry.edges, cellSize)
      local total = #entry.nodes * (#entry.nodes - 1) / 2
      log("Continent %d: detour ratios for %d node pairs (%.0f%% connected) in %.0fs",
        continent, total, total > 0 and connected * 100 / total or 0, os.clock() - started)
    end
  end
end

local function main(arguments)
  local options = parseArguments(arguments)
  if options.reuse then
    local started = os.clock()
    local continents, cellSize = loadMeasuredContinents(options.out)
    options.cell = cellSize or options.cell
    addRatios(continents, options.cell)
    writeData(options.out, options, continents)
    log("Wrote %s in %.0fs", options.out, os.clock() - started)
    return
  end
  local export = service.LoadNamedStates()[options.state]
  if not export then error("Unknown named state: " .. tostring(options.state), 0) end
  local runtime = service.NewRuntime()
  runtime:get_state(export)
  local ToDo = runtime._runtime.Addon()
  local mapwise = ToDo.Ports.Get("mapwise")
  local planner = mapwise.RoutePlanner
  local terrainLoaders = mapwise.RouteTerrainLoaders or {}

  local started = os.clock()
  local continents = {}
  if options.merge then
    local cell, data
    continents, cell, data = loadMeasuredContinents(options.merge)
    assert(data.speed == BASE_SPEED and data.ratioBase == RATIO_BASE
      and data.ratioAlphabet == RATIO_ALPHABET and type(cell) == "number",
      "Incompatible walking network metadata.")
    assert(not options.cellProvided or options.cell == cell,
      "--cell must match the merged network.")
    options.cell = cell
  end
  if options.roads then
    local entry = reviewedRoads(mapwise, options.continent)
    addRatios({ [options.continent] = entry }, options.cell)
    continents[options.continent] = entry
    writeData(options.out, options, continents)
    log("Wrote %s in %.0fs", options.out, os.clock() - started)
    return
  end
  if options.connect then
    local entry = assert(continents[options.continent], "The merged network has no selected world.")
    local byContinent = collectPoints(ToDo, terrainLoaders)
    local added = connectComponents(planner, entry, byContinent[options.continent], options.continent)
    if added > 0 then addRatios({ [options.continent] = entry }, options.cell) end
    writeData(options.out, options, continents)
    log("Wrote %s with %d new road-based connections in %.0fs",
      options.out, added, os.clock() - started)
    return
  end
  local byContinent, questCount = collectPoints(ToDo, terrainLoaders)
  log("Collected catalog points from %d quests in %.0fs", questCount, os.clock() - started)

  local measured = {}
  for continent, points in pairs(byContinent) do
    if not options.continent or options.continent == continent then
      local nodes = clusterNodes(points, options.cell)
      local pairList = neighborPairs(nodes, options.radius, options.neighbors)
      log("Continent %d: %d points, %d nodes, %d candidate edges", continent,
        #points, #nodes, #pairList)
      local edges, failures = measureEdges(planner, nodes, pairList, options.limit)
      local reasons = {}
      for reason, count in pairs(failures) do reasons[#reasons + 1] = reason .. "=" .. count end
      table.sort(reasons)
      log("Continent %d: %d edges measured; failures: %s", continent, #edges,
        #reasons > 0 and table.concat(reasons, ", ") or "none")
      continents[continent] = { nodes = nodes, edges = edges }
      measured[continent] = continents[continent]
    end
  end
  assert(next(measured), "No matching terrain-based quest locations found.")
  addRatios(measured, options.cell)
  writeData(options.out, options, continents)
  log("Wrote %s in %.0fs", options.out, os.clock() - started)
end

local ok, failure = pcall(main, arg or {})
if not ok then
  io.stderr:write(tostring(failure), "\n")
  os.exit(1)
end
