local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local testsDir = source:match("^(.*)\\[^\\]+$") or "tests"
local addonDir = testsDir:match("^(.*)\\[^\\]+$") or "."
local addonsDir = addonDir .. "\\.."
local offlineDir = addonDir .. "\\offline"
local questieDBDir = addonsDir .. "\\QuestieDB"
local mapwiseDir = addonsDir .. "\\MapWise"
local questieDir = addonsDir .. "\\Questie"
local support = dofile(offlineDir .. "\\questie_db_support.lua")
local service = dofile(offlineDir .. "\\planner_service.lua")

local function usage()
  io.write("Usage: lua tests\\run_lua.lua [--unit-only] [--lua-test NAME]\n")
  io.write("       lua tests\\run_lua.lua [--fakewow-state FILE]\n")
  io.write("       lua tests\\run_lua.lua --quest-tasks [questID ...]\n")
end

local function readFile(path)
  local file, openError = io.open(path, "rb")
  if not file then error("Could not read FakeWoW state export: " .. tostring(openError), 0) end
  local value = file:read("*a")
  file:close()
  return value:match("^%s*(.-)%s*$")
end

local function parseArguments(arguments)
  local options = { runRealData = true }
  local index = 1
  while index <= #arguments do
    local value = arguments[index]
    if value == "--unit-only" then
      options.runRealData = false
      index = index + 1
    elseif value == "--lua-test" then
      options.testFilter = arguments[index + 1]
      if not options.testFilter then error("--lua-test requires a test name.", 0) end
      index = index + 2
    elseif value == "--fakewow-state" then
      options.fakeWoWState = arguments[index + 1]
      if not options.fakeWoWState then error("--fakewow-state requires a file path.", 0) end
      index = index + 2
    elseif value == "--quest-tasks" then
      options.questTasks = {}
      index = index + 1
      while arguments[index] and tonumber(arguments[index]) do
        options.questTasks[tonumber(arguments[index])] = true
        index = index + 1
      end
    elseif value == "--help" or value == "-h" then
      options.help = true
      index = index + 1
    elseif not options.testFilter and not value:match("^%-%-") then
      options.testFilter = value
      index = index + 1
    else
      error("Unknown option: " .. tostring(value), 0)
    end
  end
  return options
end

local function main(arguments)
  local options = parseArguments(arguments)
  if options.help then
    usage()
    return 0
  end

  local namedStates = service.LoadNamedStates()
  local testStates = {}
  for name, state in pairs(namedStates) do testStates[name] = state end

  TESTS_DIR = testsDir
  ADDON_DIR = addonDir
  QUESTIE_DB_DIR = questieDBDir
  MAPWISE_DIR = mapwiseDir
  TEST_FILTER = options.testFilter
  RUN_REAL_DATA_TESTS = options.runRealData
  TEST_STATE_EXPORTS = testStates
  FAKEWOW_STATE_EXPORT = options.fakeWoWState and readFile(options.fakeWoWState) or nil

  if options.runRealData then
    local questieToc = questieDBDir .. "\\QuestieDB_Forever.toc"
    local metadata = support.ReadMetadata(questieToc)
    local libDeflate = support.LoadLibDeflate(
      questieDir .. "\\Libs\\LibDeflate\\LibDeflate.lua"
    )
    questie_db_decode_base64 = support.DecodeBase64
    questie_db_decompress = function(value, method)
      return support.Decompress(libDeflate, value, method)
    end
    questie_db_deserialize = support.DeserializeCBOR
    questie_db_get_metadata = function(addonName, key)
      if addonName ~= "QuestieDB" then
        error("Unexpected metadata addon " .. tostring(addonName), 2)
      end
      return metadata[key]
    end
  end

  local ok, err
  if options.questTasks then
    if not options.runRealData then error("--quest-tasks needs real QuestieDB data.", 0) end
    ok, err = pcall(function()
      local Harness = dofile(testsDir .. "\\harness.lua")
      dofile(testsDir .. "\\quest_task_spec.lua")(Harness, { questIDs = options.questTasks })
      if not Harness.run(TEST_FILTER) then error("Lua test run failed.", 0) end
    end)
  else
    ok, err = pcall(dofile, testsDir .. "\\run.lua")
  end
  if not ok then
    io.stderr:write("Lua test run failed:\n", tostring(err), "\n")
    return 1
  end
  return 0
end

local ok, status = pcall(main, arg or {})
if not ok then
  io.stderr:write(tostring(status), "\n")
  usage()
  os.exit(2)
end
os.exit(status)
