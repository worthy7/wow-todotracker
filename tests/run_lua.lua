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
  io.write("Usage: lua tests\\run_lua.lua [--integration] [--lua-test NAME]\n")
  io.write("       lua tests\\run_lua.lua --fakewow-state FILE\n")
  io.write("       lua tests\\run_lua.lua --profile-task-list-state NAME\n")
  io.write("       lua tests\\run_lua.lua --quest-tasks [questID ...]\n")
  io.write("       lua tests\\run_lua.lua --quest-task-coverage\n")
  io.write("Default: fast FakeWoW/unit regression tests only.\n")
  io.write("--unit-only is a compatibility alias; --fakewow-state loads integration data.\n")
end

local function readFile(path)
  local file, openError = io.open(path, "rb")
  if not file then error("Could not read FakeWoW state export: " .. tostring(openError), 0) end
  local value = file:read("*a")
  file:close()
  return value:match("^%s*(.-)%s*$")
end

local function parseArguments(arguments)
  local options = { runRealData = false }
  local index = 1
  while index <= #arguments do
    local value = arguments[index]
    if value == "--integration" then
      options.runRealData = true
      index = index + 1
    elseif value == "--unit-only" then
      options.runRealData = false
      index = index + 1
    elseif value == "--lua-test" then
      if options.taskListProfileState then
        error("--profile-task-list-state cannot be combined with --lua-test.", 0)
      end
      options.testFilter = arguments[index + 1]
      if not options.testFilter then error("--lua-test requires a test name.", 0) end
      index = index + 2
    elseif value == "--profile-task-list-state" then
      local stateName = arguments[index + 1]
      if type(stateName) ~= "string" or stateName:match("^%s*$") then
        error("--profile-task-list-state requires a named state.", 0)
      end
      options.taskListProfileState = stateName
      options.testFilter =
        "Real quest data: Task List ordering profile: " .. stateName
      options.runRealData = true
      index = index + 2
    elseif value == "--fakewow-state" then
      options.fakeWoWState = arguments[index + 1]
      if not options.fakeWoWState then error("--fakewow-state requires a file path.", 0) end
      options.runRealData = true
      index = index + 2
    elseif value == "--quest-tasks" then
      options.questTasks = {}
      options.runRealData = true
      index = index + 1
      while arguments[index] and tonumber(arguments[index]) do
        options.questTasks[tonumber(arguments[index])] = true
        index = index + 1
      end
    elseif value == "--quest-task-coverage" then
      options.questTaskCoverage = true
      options.runRealData = true
      index = index + 1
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
  if options.testFilter
    and (options.testFilter:find("^Real quest data: ")
      or options.testFilter:find("^Real flight data: "))
    and not options.runRealData then
    error("Real-data tests require --integration.", 0)
  end
  if options.fakeWoWState and not options.runRealData then
    error("--fakewow-state requires --integration.", 0)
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
  TASK_LIST_PROFILE_STATE = options.taskListProfileState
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
  elseif options.questTaskCoverage then
    if not options.runRealData then
      error("--quest-task-coverage needs real QuestieDB data.", 0)
    end
    ok, err = pcall(function()
      local Harness = dofile(testsDir .. "\\harness.lua")
      dofile(testsDir .. "\\quest_task_coverage_spec.lua")(Harness, service.NewRuntime())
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
