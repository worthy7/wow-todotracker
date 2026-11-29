local taskPoints = {
  { x = 4, y = 9 },
  { x = 12, y = 5 },
  { x = 2, y = 17 },
  { x = 8, y = 14 },
  { x = 18, y = 2 },
  { x = 16, y = 11 },
  { x = 7, y = 20 },
  { x = 22, y = 15 },
  { x = 13, y = 23 },
  { x = 25, y = 7 },
}
local taskCount = #taskPoints
local points = { [0] = { x = 0, y = 0 } }
local travel = { [0] = {} }
for index, point in ipairs(taskPoints) do
  points[index] = point
  travel[index] = {}
end
for from = 0, taskCount do
  for to = 1, taskCount do
    travel[from][to] = math.abs(points[from].x - points[to].x)
      + math.abs(points[from].y - points[to].y)
  end
end

local numericBits = {}
for index = 1, 32 do numericBits[index] = 2 ^ (index - 1) end

local function isDone(done, index)
  if type(done) == "number" then
    local bitValue = numericBits[index]
    return math.floor(done / bitValue) % 2 == 1
  end
  local bitValue = 2 ^ ((index - 1) % 8)
  local byte = string.byte(done, math.floor((index - 1) / 8) + 1)
  return byte ~= nil and byte % (bitValue * 2) >= bitValue
end

local function markDone(done, index)
  if type(done) == "number" then
    local bitValue = numericBits[index]
    if math.floor(done / bitValue) % 2 == 1 then return done end
    return done + bitValue
  end
  local byteIndex = math.floor((index - 1) / 8) + 1
  local bitValue = 2 ^ ((index - 1) % 8)
  local byte = string.byte(done, byteIndex) or 0
  if byte % (bitValue * 2) >= bitValue then return done end
  local prefix = string.sub(done, 1, byteIndex - 1)
  if #prefix < byteIndex - 1 then
    prefix = prefix .. string.rep("\0", byteIndex - 1 - #prefix)
  end
  return prefix .. string.char(byte + bitValue) .. string.sub(done, byteIndex + 1)
end

local function runSearch(useNumericMask)
  local result = {
    expanded = 0,
    leaves = 0,
    bestCost = math.huge,
    currentOrder = {},
    bestOrder = {},
  }
  local frames = {}
  for depth = 0, taskCount do frames[depth] = {} end
  local root = frames[0]
  root.done, root.last, root.cost = useNumericMask and 0 or "", 0, 0

  local function explore(depth)
    local node = frames[depth]
    result.expanded = result.expanded + 1
    if depth == taskCount then
      result.leaves = result.leaves + 1
      if node.cost < result.bestCost then
        result.bestCost = node.cost
        for index = 1, taskCount do
          result.bestOrder[index] = result.currentOrder[index]
        end
      end
      return
    end
    local child = frames[depth + 1]
    for taskIndex = 1, taskCount do
      if not isDone(node.done, taskIndex) then
        result.currentOrder[depth + 1] = taskIndex
        child.done = markDone(node.done, taskIndex)
        child.last = taskIndex
        child.cost = node.cost + travel[node.last][taskIndex]
        explore(depth + 1)
      end
    end
  end

  explore(0)
  result.route = table.concat(result.bestOrder, ",")
  return result
end

local function run(label, useNumericMask)
  collectgarbage("collect")
  local startedAt = os.clock()
  local result = runSearch(useNumericMask)
  result.elapsedCPUSeconds = os.clock() - startedAt
  result.label = label
  return result
end

local runOrder = {
  { "byte-string", false },
  { "numeric-mask", true },
  { "numeric-mask", true },
  { "byte-string", false },
}
local results = {}
for index, case in ipairs(runOrder) do
  results[index] = run(case[1], case[2])
end

local reference = results[1]
for _, result in ipairs(results) do
  assert(result.expanded == reference.expanded, result.label .. " expanded a different tree")
  assert(result.leaves == reference.leaves, result.label .. " visited a different leaf count")
  assert(result.bestCost == reference.bestCost, result.label .. " found a different best cost")
  assert(result.route == reference.route, result.label .. " found a different best route")
  print(string.format(
    "%s tasks=%d expanded=%d leaves=%d bestCost=%d cpuSeconds=%.3f route=%s",
    result.label, taskCount, result.expanded, result.leaves, result.bestCost,
    result.elapsedCPUSeconds, result.route))
end
