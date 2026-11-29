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
local taskBits, travel = {}, { [0] = {} }
local points = { [0] = { x = 0, y = 0 } }
for index, point in ipairs(taskPoints) do
  taskBits[index] = 2 ^ (index - 1)
  points[index] = point
  travel[index] = {}
end
for from = 0, taskCount do
  for to = 1, taskCount do
    local fromPoint = points[from]
    local toPoint = points[to]
    travel[from][to] = math.abs(fromPoint.x - toPoint.x)
      + math.abs(fromPoint.y - toPoint.y)
  end
end

local function taskIsDone(mask, taskBit)
  return math.floor(mask / taskBit) % 2 == 1
end

local function newResult()
  return {
    expanded = 0,
    leaves = 0,
    bestCost = math.huge,
    currentOrder = {},
    bestOrder = {},
  }
end

local function recordLeaf(result, cost)
  result.leaves = result.leaves + 1
  if cost < result.bestCost then
    result.bestCost = cost
    for depth = 1, taskCount do
      result.bestOrder[depth] = result.currentOrder[depth]
    end
  end
end

local function runRecursiveAllocating()
  local result = newResult()
  local function explore(node)
    result.expanded = result.expanded + 1
    if node.depth == taskCount then
      recordLeaf(result, node.cost)
      return
    end
    for taskIndex = 1, taskCount do
      local taskBit = taskBits[taskIndex]
      if not taskIsDone(node.done, taskBit) then
        local depth = node.depth + 1
        result.currentOrder[depth] = taskIndex
        explore({
          done = node.done + taskBit,
          last = taskIndex,
          cost = node.cost + travel[node.last][taskIndex],
          depth = depth,
        })
      end
    end
  end

  explore({ done = 0, last = 0, cost = 0, depth = 0 })
  return result
end

local function newFrames()
  local frames = {}
  for depth = 0, taskCount do
    frames[depth] = {}
  end
  return frames
end

local function runRecursiveFramed()
  local result = newResult()
  local frames = newFrames()
  frames[0].done, frames[0].last, frames[0].cost, frames[0].depth = 0, 0, 0, 0
  local function explore(depth)
    local node = frames[depth]
    result.expanded = result.expanded + 1
    if depth == taskCount then
      recordLeaf(result, node.cost)
      return
    end
    local child = frames[depth + 1]
    for taskIndex = 1, taskCount do
      local taskBit = taskBits[taskIndex]
      if not taskIsDone(node.done, taskBit) then
        result.currentOrder[depth + 1] = taskIndex
        child.done = node.done + taskBit
        child.last = taskIndex
        child.cost = node.cost + travel[node.last][taskIndex]
        child.depth = depth + 1
        explore(depth + 1)
      end
    end
  end

  explore(0)
  return result
end

local function runIterativeFramed()
  local result = newResult()
  local frames = newFrames()
  local root = frames[0]
  root.done, root.last, root.cost, root.depth = 0, 0, 0, 0
  root.nextTask = 1
  local depth = 0
  while depth >= 0 do
    local node = frames[depth]
    if node.nextTask == 1 then
      result.expanded = result.expanded + 1
      if depth == taskCount then
        recordLeaf(result, node.cost)
        node.nextTask = taskCount + 1
      end
    end

    local taskIndex = node.nextTask
    while taskIndex <= taskCount
      and taskIsDone(node.done, taskBits[taskIndex]) do
      taskIndex = taskIndex + 1
    end
    if taskIndex <= taskCount then
      node.nextTask = taskIndex + 1
      result.currentOrder[depth + 1] = taskIndex
      local child = frames[depth + 1]
      child.done = node.done + taskBits[taskIndex]
      child.last = taskIndex
      child.cost = node.cost + travel[node.last][taskIndex]
      child.depth = depth + 1
      child.nextTask = 1
      depth = depth + 1
    else
      depth = depth - 1
    end
  end
  return result
end

local function run(label, search)
  collectgarbage("collect")
  local startedAt = os.clock()
  local result = search()
  local elapsed = os.clock() - startedAt
  result.elapsedCPUSeconds = elapsed
  result.route = table.concat(result.bestOrder, ",")
  result.label = label
  return result
end

local runOrder = {
  { "recursive-allocating", runRecursiveAllocating },
  { "recursive-preallocated", runRecursiveFramed },
  { "iterative-preallocated", runIterativeFramed },
  { "iterative-preallocated", runIterativeFramed },
  { "recursive-preallocated", runRecursiveFramed },
  { "recursive-allocating", runRecursiveAllocating },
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
