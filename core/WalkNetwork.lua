local _, ToDo = ...

-- Terrain-aware walking distances from the precomputed MapWise walking
-- network (core\WalkNetworkData.lua, built by offline\build_walk_network.lua).
-- Each endpoint snaps to its nearest network node; the precomputed detour
-- ratio of the shortest network path between those nodes scales the
-- endpoints' own straight-line distance. Uncovered pairs use the measured
-- median detour.
local WalkNetwork = {}
ToDo.WalkNetwork = WalkNetwork

WalkNetwork.DETOUR_FACTOR = 1.6
local ACCESS_RADIUS = 400
local BUCKET_STRIDE = 1000000

local graphs = {}
local loadedData
-- Planner points are reused tables, so their nearest node is cached by identity.
local nodeByPoint = setmetatable({}, { __mode = "k" })

local function Number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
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

local function BuildGraph(entry, bucketSize, decode)
  local nodes, rawNodes = {}, entry.nodes or {}
  for index = 1, #rawNodes - 1, 2 do
    nodes[#nodes + 1] = { x = rawNodes[index], y = rawNodes[index + 1] }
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
    ratios = ratios, decode = decode, edges = entry.edges }
end

local function Graphs()
  local data = ToDo.WalkNetworkData
  if data ~= loadedData then
    loadedData = data
    graphs = {}
    nodeByPoint = setmetatable({}, { __mode = "k" })
    local decode = type(data) == "table" and DecodeTable(data)
    if decode and type(data.continents) == "table" then
      local bucketSize = math.max(ACCESS_RADIUS, Number(data.cell) and data.cell or 0)
      for continent, entry in pairs(data.continents) do
        if type(entry) == "table" then
          graphs[continent] = BuildGraph(entry, bucketSize, decode)
        end
      end
    end
  end
  return graphs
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
  return code and graph.decode[code]
end

-- Returns walking yards (never below the straight line) and "network" when
-- the walking network connects both endpoints, otherwise "estimate".
function WalkNetwork.Yards(a, b)
  if type(a) ~= "table" or type(b) ~= "table" or a.c ~= b.c
    or not Number(a.x) or not Number(a.y) or not Number(b.x) or not Number(b.y) then
    return nil
  end
  local straight = Straight(a, b)
  if straight < 0.01 then return 0, "network" end
  local graph = Graphs()[a.c]
  local fromNode = graph and NearestNode(graph, a)
  local toNode = fromNode and NearestNode(graph, b)
  local ratio = toNode and NodeRatio(graph, fromNode, toNode)
  if ratio then return straight * math.max(1, ratio), "network" end
  return straight * WalkNetwork.DETOUR_FACTOR, "estimate"
end

-- Navigation follows the straight lines between nodes, so it prefers links
-- whose measured walk is nearly straight; bent links are a fallback.
local STRAIGHT_LINK = 1.2
local BENT_LINK_PENALTY = 3
local TURN_TOLERANCE = 60

local function Adjacency(graph)
  if graph.adjacency then return graph.adjacency end
  local adjacency, nodes, edges = {}, graph.nodes, graph.edges or {}
  for index = 1, #nodes do adjacency[index] = {} end
  for offset = 1, #edges - 2, 3 do
    local first, second, yards = edges[offset], edges[offset + 1], edges[offset + 2]
    local from, to = adjacency[first], adjacency[second]
    if from and to then
      local cost = yards
      if yards > Straight(nodes[first], nodes[second]) * STRAIGHT_LINK then
        cost = yards * BENT_LINK_PENALTY
      end
      from[#from + 1], from[#from + 2] = second, cost
      to[#to + 1], to[#to + 2] = first, cost
    end
  end
  graph.adjacency = adjacency
  return adjacency
end

local function ShortestNodePath(graph, source, target)
  local adjacency = Adjacency(graph)
  local costs, previous = { [source] = 0 }, {}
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
    if node == target then break end
    if cost <= costs[node] then
      local list = adjacency[node]
      for offset = 1, #list - 1, 2 do
        local neighbor, nextCost = list[offset], cost + list[offset + 1]
        if not costs[neighbor] or nextCost < costs[neighbor] then
          costs[neighbor], previous[neighbor] = nextCost, node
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
  if not costs[target] then return nil end
  local path, node = {}, target
  while node do
    table.insert(path, 1, node)
    node = previous[node]
  end
  return path
end

local function SegmentOffset(point, first, second)
  local dx, dy = second.x - first.x, second.y - first.y
  local lengthSquared = dx * dx + dy * dy
  if lengthSquared <= 0 then return Straight(point, first) end
  local t = ((point.x - first.x) * dx + (point.y - first.y) * dy) / lengthSquared
  t = math.max(0, math.min(1, t))
  return Straight(point, { x = first.x + t * dx, y = first.y + t * dy })
end

-- Douglas-Peucker: keeps only the turns that leave the straight line by more
-- than the tolerance.
local function KeepTurns(points, first, last, keep)
  local worst, worstIndex = 0, nil
  for index = first + 1, last - 1 do
    local offset = SegmentOffset(points[index], points[first], points[last])
    if offset > worst then worst, worstIndex = offset, index end
  end
  if worstIndex and worst > TURN_TOLERANCE then
    keep[worstIndex] = true
    KeepTurns(points, first, worstIndex, keep)
    KeepTurns(points, worstIndex, last, keep)
  end
end

-- Returns the walking turn points strictly between a and b ({} when the walk
-- is straight), or nil when the network does not connect them.
function WalkNetwork.Path(a, b)
  if type(a) ~= "table" or type(b) ~= "table" or a.c ~= b.c
    or not Number(a.x) or not Number(a.y) or not Number(b.x) or not Number(b.y) then
    return nil
  end
  local graph = Graphs()[a.c]
  local fromNode = graph and graph.edges and NearestNode(graph, a)
  local toNode = fromNode and NearestNode(graph, b)
  if not toNode then return nil end
  local nodePath = ShortestNodePath(graph, fromNode, toNode)
  if not nodePath then return nil end
  local nodes = graph.nodes
  -- Snapped end nodes can lie behind an endpoint; skip them when the
  -- endpoint is already closer to the next point on the path.
  while #nodePath >= 2 and Straight(a, nodes[nodePath[2]])
    <= Straight(nodes[nodePath[1]], nodes[nodePath[2]]) do
    table.remove(nodePath, 1)
  end
  while #nodePath >= 2 and Straight(b, nodes[nodePath[#nodePath - 1]])
    <= Straight(nodes[nodePath[#nodePath]], nodes[nodePath[#nodePath - 1]]) do
    table.remove(nodePath)
  end
  if #nodePath == 1 then
    local node, direct = nodes[nodePath[1]], Straight(a, b)
    if direct <= Straight(a, node) or direct <= Straight(node, b) then nodePath = {} end
  end
  local points = { a }
  for _, index in ipairs(nodePath) do points[#points + 1] = nodes[index] end
  points[#points + 1] = b
  local keep = {}
  KeepTurns(points, 1, #points, keep)
  local turns = {}
  for index = 2, #points - 1 do
    if keep[index] then
      turns[#turns + 1] = { c = a.c, x = points[index].x, y = points[index].y }
    end
  end
  return turns
end

return WalkNetwork
