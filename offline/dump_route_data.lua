-- Export character-independent quest locations and MapWise geometry for an
-- offline route solver.
--
-- Usage:
--   lua offline\dump_route_data.lua [output.json] [minLevel] [maxLevel]
--     [includeUnknown] [includePvP] [useSharedQuestPlan]
--
-- The default output is offline\route_data.json. Boolean arguments are
-- "true" or "false"; omitted values default to false.
local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local offlineDir = source:match("^(.*)\\[^\\]+$") or "offline"
local service = dofile(offlineDir .. "\\planner_service.lua")
local jsonOutput = dofile(offlineDir .. "\\json_output.lua")

local function usage()
  io.write("Usage: lua offline\\dump_route_data.lua [output.json] ")
  io.write("[minLevel] [maxLevel] [includeUnknown] [includePvP] ")
  io.write("[useSharedQuestPlan]\n")
end

local function booleanArgument(value, name)
  if value == nil then return false end
  if value == "true" then return true end
  if value == "false" then return false end
  error(name .. " must be true or false.", 0)
end

local function readFile(path)
  local file, reason = io.open(path, "rb")
  if not file then return nil, reason end
  local contents = file:read("*a")
  file:close()
  return contents
end

local function checksum(value)
  local a, b = 1, 0
  for index = 1, #value do
    a = (a + value:byte(index)) % 65521
    b = (b + a) % 65521
  end
  return string.format("%08x", b * 65536 + a)
end

local function fileChecksum(path)
  local contents, reason = readFile(path)
  if not contents then return nil, reason end
  return checksum(contents)
end

local function numberArgument(value, name, default)
  if value == nil then return default end
  local number = tonumber(value)
  if not number or number ~= math.floor(number) then
    error(name .. " must be a whole number.", 0)
  end
  return number
end

local function countEntries(value)
  local count = 0
  for _ in pairs(type(value) == "table" and value or {}) do count = count + 1 end
  return count
end

local outputPath = arg[1] or "offline\\route_data.json"
if outputPath == "--help" or outputPath == "-h" then
  usage()
  return
end
if arg[7] then error("Unexpected argument: " .. tostring(arg[7]), 0) end

local minLevel = numberArgument(arg[2], "minLevel", 1)
local maxLevel = numberArgument(arg[3], "maxLevel", 60)
if minLevel < 0 or maxLevel < minLevel then
  error("The level range must satisfy 0 <= minLevel <= maxLevel.", 0)
end
local includeUnknown = booleanArgument(arg[4], "includeUnknown")
local includePvP = booleanArgument(arg[5], "includePvP")
local useSharedQuestPlan =
  booleanArgument(arg[6], "useSharedQuestPlan")

local runtime = service.NewRuntime()
local catalog = runtime:get_world_catalog(
  minLevel, maxLevel, includeUnknown, includePvP, nil, useSharedQuestPlan)
local geometry = runtime:get_world_geometry()
local transport, transportError = runtime:get_world_transport()
if not transport then error(transportError, 0) end

local function serializableMapWiseData(data)
  if type(data) ~= "table" then return data end
  local result = {}
  for key, value in pairs(data) do
    if key ~= "nodes" then result[key] = value end
  end
  result.nodes = {}
  for id, node in pairs(data.nodes or {}) do
    local copy = {}
    for key, value in pairs(node) do copy[key] = value end
    copy.id = id
    result.nodes[#result.nodes + 1] = copy
  end
  table.sort(result.nodes, function(left, right)
    return tostring(left.id) < tostring(right.id)
  end)
  return result
end

transport.mapWise = serializableMapWiseData(transport.mapWise)

local addonDir = offlineDir:match("^(.*)\\[^\\]+$") or "."
local questieToc = addonDir .. "\\..\\QuestieDB\\QuestieDB_Forever.toc"
local mapwiseToc = addonDir .. "\\..\\MapWise\\MapWise.toc"
local questieChecksum = fileChecksum(questieToc)
local mapwiseChecksum = fileChecksum(mapwiseToc)

local export = {
  format = "ToDoTracker-offline-route-data",
  version = 1,
  source = {
    questieDB = questieChecksum,
    mapWise = mapwiseChecksum,
  },
  query = {
    minQuestLevel = minLevel,
    maxQuestLevel = maxLevel,
    includeUnknown = includeUnknown,
    includePvP = includePvP,
    sharedQuestPlan = useSharedQuestPlan,
  },
  maps = geometry,
  transport = transport,
  questLogCapacity = catalog.questLogCapacity,
  tasks = catalog.tasks,
  zoneNames = catalog.zoneNames,
  travelPaths = catalog.travelPaths,
  sourceInfo = catalog.sourceInfo,
  questChains = catalog.questChains,
  chains = catalog.chains,
  questPrerequisites = catalog.questPrerequisites,
  statistics = {
    taskCount = #catalog.tasks,
    mapCount = #geometry,
    travelPathCount = countEntries(catalog.travelPaths),
    missing = catalog.missing,
    excluded = catalog.excluded,
  },
}

local file, openError = io.open(outputPath, "wb")
if not file then error("Could not open output file: " .. tostring(openError), 0) end
local ok, writeError = pcall(jsonOutput.EncodeTo, export, file)
file:close()
if not ok then error("Could not encode route data: " .. tostring(writeError), 0) end

io.write(string.format(
  "Wrote %d tasks, %d maps and %d travel paths to %s\n",
  export.statistics.taskCount, export.statistics.mapCount,
  export.statistics.travelPathCount, outputPath))
