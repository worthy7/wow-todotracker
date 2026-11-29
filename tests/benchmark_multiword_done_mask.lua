local taskIndices = { 7, 63, 128, 256, 511, 1024, 1537, 2000 }
local taskCount = #taskIndices
local maskWordCount = math.ceil(2000 / 32)
local points = { [0] = { x = 0, y = 0 } }
local travel = { [0] = {} }
for index = 1, taskCount do
  points[index] = {
    x = (index * 17) % 31,
    y = (index * 23) % 29,
  }
  travel[index] = {}
end
for from = 0, taskCount do
  for to = 1, taskCount do
    travel[from][to] = math.abs(points[from].x - points[to].x)
      + math.abs(points[from].y - points[to].y)
  end
end

local function isDone(done, index)
  if type(done) == "table" then
    local wordIndex = math.floor((index - 1) / 32) + 1
    local bitValue = 2 ^ ((index - 1) % 32)
    return math.floor(done.words[wordIndex] / bitValue) % 2 == 1
  end
  local bitValue = 2 ^ ((index - 1) % 8)
  local byte = string.byte(done, math.floor((index - 1) / 8) + 1)
  return byte ~= nil and byte % (bitValue * 2) >= bitValue
end

local function markDone(done, index)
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

local function encodeWord(word)
  return string.char(
    word % 256,
    math.floor(word / 256) % 256,
    math.floor(word / 65536) % 256,
    math.floor(word / 16777216) % 256)
end

local function runSearch(useMultiwordMask)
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
  root.done, root.last, root.cost = "", 0, 0
  local doneWords
  if useMultiwordMask then
    doneWords = { words = {}, encodedWords = {} }
    for index = 1, maskWordCount do
      doneWords.words[index] = 0
      doneWords.encodedWords[index] = "\0\0\0\0"
    end
    root.done = doneWords
  end

  local function doneKey(done)
    if not useMultiwordMask then
      return "s:" .. tostring(#done) .. ":" .. done
    end
    return "m:" .. table.concat(done.encodedWords)
  end

  root.key = doneKey(root.done)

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
    for actionIndex = 1, taskCount do
      local taskIndex = taskIndices[actionIndex]
      if not isDone(node.done, taskIndex) then
        result.currentOrder[depth + 1] = actionIndex
        child.last = actionIndex
        child.cost = node.cost + travel[node.last][actionIndex]
        if useMultiwordMask then
          local wordIndex = math.floor((taskIndex - 1) / 32) + 1
          local bitValue = 2 ^ ((taskIndex - 1) % 32)
          local oldWord = doneWords.words[wordIndex]
          local oldEncodedWord = doneWords.encodedWords[wordIndex]
          local nextWord = oldWord + bitValue
          doneWords.words[wordIndex] = nextWord
          doneWords.encodedWords[wordIndex] = encodeWord(nextWord)
          child.done = doneWords
          child.key = doneKey(doneWords)
          explore(depth + 1)
          doneWords.words[wordIndex] = oldWord
          doneWords.encodedWords[wordIndex] = oldEncodedWord
        else
          child.done = markDone(node.done, taskIndex)
          child.key = doneKey(child.done)
          explore(depth + 1)
        end
      end
    end
  end

  explore(0)
  result.route = table.concat(result.bestOrder, ",")
  return result
end

local function run(label, useMultiwordMask)
  collectgarbage("collect")
  local startedAt = os.clock()
  local result = runSearch(useMultiwordMask)
  result.elapsedCPUSeconds = os.clock() - startedAt
  result.label = label
  return result
end

local runOrder = {
  { "byte-string", false },
  { "multiword-reversible", true },
  { "multiword-reversible", true },
  { "byte-string", false },
}
local results = {}
for index, case in ipairs(runOrder) do
  results[index] = run(case[1], case[2])
end

local reference = results[1]
for _, result in ipairs(results) do
  assert(result.expanded == reference.expanded,
    result.label .. " expanded a different tree")
  assert(result.leaves == reference.leaves,
    result.label .. " visited a different leaf count")
  assert(result.bestCost == reference.bestCost,
    result.label .. " found a different best cost")
  assert(result.route == reference.route,
    result.label .. " found a different best route")
  print(string.format(
    "%s tasks=%d maskBits=%d expanded=%d leaves=%d bestCost=%d cpuSeconds=%.3f route=%s",
    result.label, taskCount, 2000, result.expanded, result.leaves,
    result.bestCost, result.elapsedCPUSeconds, result.route))
end
