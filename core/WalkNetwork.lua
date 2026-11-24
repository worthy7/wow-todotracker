local _, ToDo = ...

-- Terrain-aware walking distances from the precomputed MapWise walking
-- network (core\WalkNetworkData.lua, built by offline\build_walk_network.lua).
-- Each endpoint snaps to its nearest network node; the precomputed detour
-- ratio of the shortest network path between those nodes scales the
-- endpoints' own straight-line distance. Uncovered or disconnected pairs
-- do not have a walking estimate. Road-based worlds instead attach each
-- endpoint to its closest recorded road; those approaches are estimates.
local WalkNetwork = {}
ToDo.WalkNetwork = WalkNetwork

local ACCESS_RADIUS = 400
local BUCKET_STRIDE = 1000000

local graphs = {}
local loadedData
-- Planner points are reused tables, so their nearest node is cached by identity.
local nodeByPoint = setmetatable({}, { __mode = "k" })
local roadByPoint = setmetatable({}, { __mode = "k" })

local function Number(value)
  return type(value) == "number" and value - value == 0
end

local function Straight(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

local function DecodeTable(data)
  local alphabet, base = data.ratioAlphabet, data.ratioBase
  if type(alphabet) ~= "string" or #alphabet < 2 or not Number(base) or base <= 1 then
    return nil
  end
  local decode = {}
  -- The final alphabet symbol marks node pairs with no walking connection.
  for index = 1, #alphabet - 1 do
    decode[alphabet:byte(index)] = base ^ (index - 1)
  end
  return decode
end

local function BuildGraph(entry, bucketSize, decode, disconnectedCode)
  local nodes, rawNodes = {}, entry.nodes
  if type(rawNodes) ~= "table" or #rawNodes % 2 ~= 0 then return nil end
  for index = 1, #rawNodes - 1, 2 do
    if not Number(rawNodes[index]) or not Number(rawNodes[index + 1]) then return nil end
    nodes[#nodes + 1] = { x = rawNodes[index], y = rawNodes[index + 1] }
  end
  if entry.roadProjection then
    local rawEdges, edges = entry.edges, {}
    if type(rawEdges) ~= "table" or #rawEdges % 3 ~= 0
      or type(entry.roadDistances) ~= "table"
      or #entry.roadDistances + 1 < #nodes then return nil end
    for index = 1, #rawEdges - 2, 3 do
      local first, second, cost = rawEdges[index], rawEdges[index + 1], rawEdges[index + 2]
      if not nodes[first] or not nodes[second] or not Number(cost) or cost < 0 then return nil end
      edges[#edges + 1] = { first = first, second = second, cost = cost }
    end
    if #edges == 0 then return nil end
    return { nodes = nodes, edges = edges, roadDistances = entry.roadDistances }
  end
  local buckets = {}
  for index, node in ipairs(nodes) do
    local key = math.floor(node.x / bucketSize) * BUCKET_STRIDE
      + math.floor(node.y / bucketSize)
    buckets[key] = buckets[key] or {}
    table.insert(buckets[key], index)
  end
  local ratios = type(entry.ratios) == "table" and #entry.ratios + 1 >= #nodes
    and entry.ratios or nil
  return { nodes = nodes, buckets = buckets, bucketSize = bucketSize,
    ratios = ratios, decode = decode, disconnectedCode = disconnectedCode }
end

local function Graphs()
  local data = ToDo.WalkNetworkData
  if data ~= loadedData then
    loadedData = data
    graphs = {}
    nodeByPoint = setmetatable({}, { __mode = "k" })
    roadByPoint = setmetatable({}, { __mode = "k" })
    local decode = type(data) == "table" and DecodeTable(data)
    if decode and type(data.continents) == "table" then
      local bucketSize = math.max(ACCESS_RADIUS, Number(data.cell) and data.cell or 0)
      for continent, entry in pairs(data.continents) do
        if type(entry) == "table" then
          graphs[continent] = BuildGraph(entry, bucketSize, decode,
            data.ratioAlphabet:byte(-1))
        end
      end
    end
  end
  return graphs
end

local function NearestRoad(graph, point)
  local cached = roadByPoint[point]
  if cached and cached.x == point.x and cached.y == point.y and cached.graph == graph then
    return cached.access
  end
  local best, bestSquared
  for _, edge in ipairs(graph.edges) do
    local a, b = graph.nodes[edge.first], graph.nodes[edge.second]
    local dx, dy = b.x - a.x, b.y - a.y
    local lengthSquared = dx * dx + dy * dy
    local fraction = lengthSquared > 0
      and math.max(0, math.min(1, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared))
      or 0
    local ox, oy = point.x - (a.x + fraction * dx), point.y - (a.y + fraction * dy)
    local squared = ox * ox + oy * oy
    if not bestSquared or squared < bestSquared then
      bestSquared = squared
      best = { edge = edge, fraction = fraction, distance = math.sqrt(squared) }
    end
  end
  roadByPoint[point] = { x = point.x, y = point.y, graph = graph, access = best }
  return best
end

local function RoadNodeDistance(graph, first, second)
  if first == second then return 0 end
  if first > second then first, second = second, first end
  local row = graph.roadDistances[first]
  local value = type(row) == "table" and row[second - first]
  if value == false then return nil, "walking-network roads are disconnected" end
  if not Number(value) or value < 0 then
    return nil, "walking-network road distance data is missing or invalid"
  end
  return value
end

local function RoadYards(graph, a, b)
  local from, to = NearestRoad(graph, a), NearestRoad(graph, b)
  local first, second = from.edge, to.edge
  local best = first == second and math.abs(from.fraction - to.fraction) * first.cost or nil
  local starts = { { first.first, from.fraction * first.cost },
    { first.second, (1 - from.fraction) * first.cost } }
  local ends = { { second.first, to.fraction * second.cost },
    { second.second, (1 - to.fraction) * second.cost } }
  local reason
  for _, start in ipairs(starts) do
    for _, finish in ipairs(ends) do
      local distance, failure = RoadNodeDistance(graph, start[1], finish[1])
      if distance then
        local candidate = start[2] + distance + finish[2]
        if not best or candidate < best then best = candidate end
      elseif failure and failure:find("invalid", 1, true) then
        return nil, failure
      else
        reason = failure
      end
    end
  end
  if not best then return nil, reason end
  return math.max(Straight(a, b), from.distance + best + to.distance), "road-approach-estimate"
end

local function NearestNode(graph, point)
  local cached = nodeByPoint[point]
  if cached and cached.x == point.x and cached.y == point.y and cached.graph == graph then
    return cached.node or nil
  end
  local size, nodes, buckets = graph.bucketSize, graph.nodes, graph.buckets
  local px, py = point.x, point.y
  local bx, by = math.floor(px / size), math.floor(py / size)
  local best, bestSquared = nil, ACCESS_RADIUS * ACCESS_RADIUS
  for dx = -1, 1 do
    for dy = -1, 1 do
      local bucket = buckets[(bx + dx) * BUCKET_STRIDE + by + dy]
      if bucket then
        for i = 1, #bucket do
          local node = nodes[bucket[i]]
          local ox, oy = node.x - px, node.y - py
          local squared = ox * ox + oy * oy
          if squared < bestSquared or squared == bestSquared and best and bucket[i] < best then
            best, bestSquared = bucket[i], squared
          end
        end
      end
    end
  end
  nodeByPoint[point] = { x = px, y = py, graph = graph, node = best or false }
  return best
end

local function NodeRatio(graph, first, second)
  if first == second then return 1 end
  if first > second then first, second = second, first end
  local row = graph.ratios and graph.ratios[first]
  local code = type(row) == "string" and row:byte(second - first)
  if code == graph.disconnectedCode then return nil, "walking-network nodes are disconnected" end
  local ratio = code and graph.decode[code]
  if not ratio then return nil, "walking-network ratio data is missing or invalid" end
  return ratio
end

-- Returns walking yards only when the network connects both endpoints.
function WalkNetwork.Yards(a, b)
  if type(a) ~= "table" or type(b) ~= "table"
    or not Number(a.c) or not Number(b.c) or a.c ~= b.c
    or not Number(a.x) or not Number(a.y) or not Number(b.x) or not Number(b.y) then
    return nil
  end
  local straight = Straight(a, b)
  if straight < 0.01 then return 0, "network" end
  local graph = Graphs()[a.c]
  if not graph then return nil, "walking-network coverage is unavailable for this world" end
  if graph.roadDistances then return RoadYards(graph, a, b) end
  local fromNode = NearestNode(graph, a)
  local toNode = NearestNode(graph, b)
  if not fromNode or not toNode then
    return nil, "an endpoint is outside walking-network coverage"
  end
  local ratio, reason = NodeRatio(graph, fromNode, toNode)
  if ratio then return straight * math.max(1, ratio), "network" end
  return nil, reason
end

return WalkNetwork
