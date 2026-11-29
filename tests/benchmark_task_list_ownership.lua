local namespace = {}
assert(loadfile("game/RouteActionConfirmation.lua"))("ToDoTracker", namespace)
local confirmation = namespace.RouteActionConfirmation

local sourceTaskCount = 2395
local visibleTaskCount = 2377
local visibleRows = 32
local questCount = 800
local eventsPerSample = tonumber(arg and arg[1]) or 100
local rounds = tonumber(arg and arg[2]) or 5

local function copyFields(source)
  local copy = {}
  for key, value in pairs(source) do copy[key] = value end
  return copy
end

local function copyArray(source)
  local copy = {}
  for index, value in ipairs(source) do copy[index] = value end
  return copy
end

local function makeTasks()
  local tasks = {}
  for questID = 1, questCount do
    for objectiveID = 1, 2 do
      tasks[#tasks + 1] = {
        kind = "objective",
        questID = questID,
        questObjectiveIndex = objectiveID,
        routeKey = "objective:" .. questID .. ":" .. objectiveID,
        objectiveCurrent = 0,
        objectiveCurrentKnown = true,
        objectiveRequired = 1000,
        objectiveText = "Test objective",
        progressText = "0 / 1000",
        objectiveSatisfied = false,
      }
    end
    if questID <= sourceTaskCount - questCount * 2 then
      tasks[#tasks + 1] = {
        kind = "turnin",
        questID = questID,
        routeKey = "quest-turnin:" .. questID,
        futureTurnIn = true,
      }
    end
  end
  assert(#tasks == sourceTaskCount)
  return tasks
end

local baseTasks = makeTasks()

local function appendIndex(index, questID, taskIndex)
  local indices = index[questID]
  if not indices then
    indices = {}
    index[questID] = indices
  end
  indices[#indices + 1] = taskIndex
end

local function setupCopyOnWrite()
  local sourceTasks, steps = {}, {}
  for index, task in ipairs(baseTasks) do
    sourceTasks[index] = copyFields(task)
    if index <= visibleTaskCount then
      steps[index] = copyFields(sourceTasks[index])
    end
  end
  local snapshotTasks = copyArray(baseTasks)
  local sourceByQuest, stepsByQuest = {}, {}
  for index, task in ipairs(sourceTasks) do
    appendIndex(sourceByQuest, task.questID, index)
  end
  for index, task in ipairs(steps) do
    appendIndex(stepsByQuest, task.questID, index)
  end
  return {
    sourceTasks = sourceTasks,
    snapshotTasks = snapshotTasks,
    steps = steps,
    sourceByQuest = sourceByQuest,
    stepsByQuest = stepsByQuest,
  }
end

local function setupCanonicalReferences()
  local sourceTasks, steps, orderByRouteKey = {}, {}, {}
  local sourceByQuest = {}
  for index, task in ipairs(baseTasks) do
    local sourceTask = copyFields(task)
    sourceTasks[index] = sourceTask
    appendIndex(sourceByQuest, sourceTask.questID, index)
    if index <= visibleTaskCount then
      steps[index] = sourceTask
      orderByRouteKey[sourceTask.routeKey] = sourceTask
    end
  end
  return {
    sourceTasks = sourceTasks,
    steps = steps,
    sourceByQuest = sourceByQuest,
    orderByRouteKey = orderByRouteKey,
  }
end

local function setupIndexedMirroredRows()
  local sourceTasks, steps = {}, {}
  local sourceByQuest, stepsByQuest = {}, {}
  for index, task in ipairs(baseTasks) do
    local sourceTask = copyFields(task)
    sourceTasks[index] = sourceTask
    appendIndex(sourceByQuest, sourceTask.questID, index)
    if index <= visibleTaskCount then
      steps[index] = copyFields(sourceTask)
      appendIndex(stepsByQuest, sourceTask.questID, index)
    end
  end
  return {
    sourceTasks = sourceTasks,
    steps = steps,
    sourceByQuest = sourceByQuest,
    stepsByQuest = stepsByQuest,
  }
end

local function makeDiff(eventIndex)
  local questID = (eventIndex - 1) % 25 + 1
  local fulfilled = math.floor((eventIndex - 1) / 25) + 1
  return questID, {
    removedQuestIDs = {},
    quests = {},
    objectives = {{
      questID = questID,
      objectiveID = 1,
      current = {
        numFulfilled = fulfilled,
        numRequired = 1000,
        text = "Test objective",
      },
    }},
  }
end

local function renderChecksum(tasks, count)
  local checksum = 0
  for index = 1, math.min(count, #tasks) do
    checksum = checksum + (tonumber(tasks[index].objectiveCurrent) or 0)
  end
  return checksum
end

local function runCopyOnWrite()
  collectgarbage("collect")
  local setupStarted = os.clock()
  local state = setupCopyOnWrite()
  local setupSeconds = os.clock() - setupStarted

  local checksum = 0
  local eventStarted = os.clock()
  for eventIndex = 1, eventsPerSample do
    local questID, diff = makeDiff(eventIndex)
    local updatedSource, sourceChanges =
      confirmation.ApplyQuestProgressToTaskList(state.sourceTasks, diff)
    assert(sourceChanges == 1)
    state.sourceTasks = updatedSource

    local updatedSteps, stepChanges =
      confirmation.ApplyQuestProgressToTaskList(state.steps, diff)
    assert(stepChanges == 1)
    state.steps = updatedSteps

    state.snapshotTasks = confirmation.ApplyQuestProgressToTaskList(
      state.snapshotTasks, diff)
    checksum = checksum + renderChecksum(state.steps, visibleRows)
  end
  return {
    setupSeconds = setupSeconds,
    eventSeconds = os.clock() - eventStarted,
    checksum = checksum,
    state = state,
  }
end

local function runCanonicalReferences()
  collectgarbage("collect")
  local setupStarted = os.clock()
  local state = setupCanonicalReferences()
  local setupSeconds = os.clock() - setupStarted

  local checksum = 0
  local eventStarted = os.clock()
  for eventIndex = 1, eventsPerSample do
    local questID, diff = makeDiff(eventIndex)
    local sourceArray, order = state.sourceTasks, state.steps
    local sourceRecord = sourceArray[state.sourceByQuest[questID][1]]
    local updatedSource, sourceChanges =
      confirmation.ApplyQuestProgressToTaskList(
        sourceArray, diff, state.sourceByQuest[questID])
    assert(sourceChanges == 1)
    state.sourceTasks = updatedSource
    assert(state.sourceTasks == sourceArray and state.steps == order,
      "canonical updates must preserve the data set and order arrays")
    assert(state.sourceTasks[state.sourceByQuest[questID][1]] == sourceRecord
      and state.orderByRouteKey[sourceRecord.routeKey] == sourceRecord,
      "ordered rows must reference the updated canonical record")

    checksum = checksum + renderChecksum(order, visibleRows)
  end
  return {
    setupSeconds = setupSeconds,
    eventSeconds = os.clock() - eventStarted,
    checksum = checksum,
    state = state,
  }
end

local function runIndexedMirroredRows()
  collectgarbage("collect")
  local setupStarted = os.clock()
  local state = setupIndexedMirroredRows()
  local setupSeconds = os.clock() - setupStarted

  local checksum = 0
  local eventStarted = os.clock()
  for eventIndex = 1, eventsPerSample do
    local questID, diff = makeDiff(eventIndex)
    local sourceArray, stepArray = state.sourceTasks, state.steps
    local sourceRecord = sourceArray[state.sourceByQuest[questID][1]]
    local stepRecord = stepArray[state.stepsByQuest[questID][1]]
    local updatedSource, sourceChanges = confirmation.ApplyQuestProgressToTaskList(
      sourceArray, diff, state.sourceByQuest[questID])
    local updatedSteps, stepChanges = confirmation.ApplyQuestProgressToTaskList(
      stepArray, diff, state.stepsByQuest[questID])
    assert(sourceChanges == 1 and stepChanges == 1)
    state.sourceTasks = updatedSource
    state.steps = updatedSteps
    assert(state.sourceTasks == sourceArray and state.steps == stepArray,
      "mirrored indexed updates must preserve source and order arrays")
    assert(sourceArray[state.sourceByQuest[questID][1]] == sourceRecord
      and stepArray[state.stepsByQuest[questID][1]] == stepRecord,
      "mirrored indexed updates must preserve both record identities")
    checksum = checksum + renderChecksum(state.steps, visibleRows)
  end
  return {
    setupSeconds = setupSeconds,
    eventSeconds = os.clock() - eventStarted,
    checksum = checksum,
    state = state,
  }
end

local function median(values)
  table.sort(values)
  local middle = math.floor((#values + 1) / 2)
  if #values % 2 == 1 then return values[middle] end
  return (values[middle] + values[middle + 1]) / 2
end

local function assertEquivalent(copyOnWrite, canonicalReferences)
  local current = copyOnWrite.state
  local canonical = canonicalReferences.state
  assert(copyOnWrite.checksum == canonicalReferences.checksum,
    "visible render checksums differ")
  assert(#current.sourceTasks == #canonical.sourceTasks)
  assert(#current.steps == #canonical.steps)
  for index, task in ipairs(current.sourceTasks) do
    local record = canonical.sourceTasks[index]
    for _, field in ipairs({
      "routeKey", "objectiveCurrent", "objectiveRequired",
      "objectiveText", "objectiveSatisfied", "progressText",
    }) do
      assert(task[field] == record[field],
        "state differs for " .. task.routeKey .. " field " .. field)
    end
  end
  for index, task in ipairs(current.steps) do
    local record = canonical.steps[index]
    assert(task.routeKey == record.routeKey
      and task.objectiveCurrent == record.objectiveCurrent,
      "ordered task view differs at index " .. index)
  end
end

runCopyOnWrite()
runIndexedMirroredRows()
runCanonicalReferences()

local samples = {
  copyOnWrite = {},
  indexedMirroredRows = {},
  canonicalReferences = {},
}
local orders = {
  { "copyOnWrite", "indexedMirroredRows", "canonicalReferences",
    "canonicalReferences", "indexedMirroredRows", "copyOnWrite" },
  { "canonicalReferences", "indexedMirroredRows", "copyOnWrite",
    "copyOnWrite", "indexedMirroredRows", "canonicalReferences" },
}
local runners = {
  copyOnWrite = runCopyOnWrite,
  indexedMirroredRows = runIndexedMirroredRows,
  canonicalReferences = runCanonicalReferences,
}
for round = 1, rounds do
  for _, arm in ipairs(orders[(round - 1) % #orders + 1]) do
    local result = runners[arm]()
    samples[arm][#samples[arm] + 1] = result
  end
end

local medians = {}
for _, arm in ipairs({ "copyOnWrite", "indexedMirroredRows", "canonicalReferences" }) do
  local events, setups = {}, {}
  for _, result in ipairs(samples[arm]) do
    events[#events + 1] = result.eventSeconds / eventsPerSample
    setups[#setups + 1] = result.setupSeconds
  end
  medians[arm] = { event = median(events), setup = median(setups) }
end
local verifiedCurrent, verifiedCanonical =
  runCopyOnWrite(), runCanonicalReferences()
assertEquivalent(verifiedCurrent, verifiedCanonical)
assertEquivalent(verifiedCurrent, runIndexedMirroredRows())
local canonicalRecords = {}
for _, task in ipairs(verifiedCanonical.state.sourceTasks) do
  canonicalRecords[task] = true
end
for _, task in ipairs(verifiedCanonical.state.steps) do
  assert(canonicalRecords[task],
    "every ordered row must reference a canonical task record")
end

local currentEvent = medians.indexedMirroredRows.event
local canonicalEvent = medians.canonicalReferences.event
local setupDelta = medians.canonicalReferences.setup
  - medians.indexedMirroredRows.setup
local eventSaving = currentEvent - canonicalEvent
local breakEven = eventSaving > 0 and math.max(0, setupDelta / eventSaving) or math.huge

print(string.format(
  "Task List ownership comparison: source=%d ordered=%d, events/sample=%d, balanced rounds=%d",
  sourceTaskCount, visibleTaskCount, eventsPerSample, rounds))
print(string.format("copy-on-write source + copied order rows: setup %.3f ms; event %.3f ms",
  medians.copyOnWrite.setup * 1000, medians.copyOnWrite.event * 1000))
print(string.format("indexed mirrored source and order records: setup %.3f ms; event %.3f ms",
  medians.indexedMirroredRows.setup * 1000, currentEvent * 1000))
print(string.format("canonical records + ordered references: setup %.3f ms; event %.3f ms",
  medians.canonicalReferences.setup * 1000, canonicalEvent * 1000))
print(string.format("canonical vs indexed mirrored: event speedup %.2fx; estimated setup break-even: %.1f events",
  currentEvent / canonicalEvent, breakEven))
print("Correctness: source state, visible rows, and render checksums match; every ordered row references a canonical record.")
