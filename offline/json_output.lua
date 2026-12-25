local json = require("json")
local jsonWriter = require("json.encode.output")

local ARRAY_KEYS = {
  actions = true,
  boundaries = true,
  candidates = true,
  completedEntries = true,
  edges = true,
  entries = true,
  events = true,
  goals = true,
  history = true,
  items = true,
  eligibleQuestIDs = true,
  links = true,
  locations = true,
  maps = true,
  nodes = true,
  objectives = true,
  points = true,
  path = true,
  precedence = true,
  precedenceAny = true,
  preQuestGroups = true,
  preQuestSingle = true,
  prerequisiteQuestIDs = true,
  chainPredecessors = true,
  questIDs = true,
  route = true,
  remainingCandidates = true,
  remainingTravelChoices = true,
  searchTree = true,
  selectedPath = true,
  simulation = true,
  starts = true,
  stages = true,
  stateSnapshots = true,
  states = true,
  targets = true,
  tasks = true,
  turnIns = true,
  unmapped = true,
  warnings = true,
  limitations = true,
}

local function isDenseArray(value)
  local count, maximum = 0, 0
  for key in pairs(value) do
    if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
      return false
    end
    count = count + 1
    if key > maximum then maximum = key end
  end
  return count > 0 and count == maximum
end

local function markArrays(value, key)
  if type(value) ~= "table" then return value end
  for childKey, child in pairs(value) do markArrays(child, childKey) end
  if ARRAY_KEYS[key] or json.util.IsArray(value) or isDenseArray(value) then
    json.util.InitArray(value)
  end
  return value
end

local function encode(value)
  return json.encode(markArrays(value))
end

local function encodeTo(value, output)
  return json.encode(markArrays(value), { output = jsonWriter.getIoWriter(output) })
end

return {
  MarkArrays = markArrays,
  Encode = encode,
  EncodeTo = encodeTo,
}
