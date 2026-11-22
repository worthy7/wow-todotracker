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
    ratios = ratios, decode = decode }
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

return WalkNetwork
