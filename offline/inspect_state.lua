local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local offlineDir = source:match("^(.*)\\[^\\]+$") or "offline"
local addonDir = offlineDir:match("^(.*)\\[^\\]+$") or "."
local service = dofile(offlineDir .. "\\planner_service.lua")

local function usage()
  io.write("Usage: lua offline\\inspect_state.lua <named-state-or-export-file> ")
  io.write("[--top N] [--horizons N] [--levels N] [--preview]\n")
end

local function parseArguments(arguments)
  local options = { top = 10, horizons = 5, levels = 5, preview = false }
  local index = 1
  while index <= #arguments do
    local argument = arguments[index]
    if argument == "--top" or argument == "--horizons" or argument == "--levels" then
      local value = tonumber(arguments[index + 1])
      if not value or value < 1 or value ~= math.floor(value) then
        error(argument .. " requires a positive whole number.", 0)
      end
      options[argument:sub(3)] = value
      index = index + 2
    elseif argument == "--preview" then
      options.preview = true
      index = index + 1
    elseif argument == "--help" or argument == "-h" then
      options.help = true
      index = index + 1
    elseif not options.state then
      options.state = argument
      index = index + 1
    else
      error("Unexpected argument: " .. tostring(argument), 0)
    end
  end
  if not options.help and not options.state then error("A state is required.", 0) end
  return options
end

local function readStateExport(value)
  local states = service.LoadNamedStates()
  if states[value] then return states[value], value end
  local file, openError = io.open(value, "rb")
  if not file then error("Unknown named state or unreadable export file: "
    .. tostring(openError), 0) end
  local export = file:read("*a"):match("^%s*(.-)%s*$")
  file:close()
  return export, value
end

local function copyTable(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, inner in pairs(value) do result[key] = copyTable(inner) end
  return result
end

local function tasksByID(snapshot)
  local result = {}
  for _, task in ipairs(snapshot.tasks or {}) do
    if task.kind == "availableQuest" and type(task.id) == "string" then
      result[task.id] = task
    end
  end
  return result
end

local function countTasks(tasks)
  local count = 0
  for _ in pairs(tasks) do count = count + 1 end
  return count
end

local function sortedTasks(tasks)
  table.sort(tasks, function(first, second)
    local firstTime = tonumber(first.travelTimeSeconds) or math.huge
    local secondTime = tonumber(second.travelTimeSeconds) or math.huge
    if firstTime ~= secondTime then return firstTime < secondTime end
    return tostring(first.id) < tostring(second.id)
  end)
  return tasks
end

local function taskList(taskMap)
  local result = {}
  for _, task in pairs(taskMap) do result[#result + 1] = task end
  return sortedTasks(result)
end

local function printTasks(label, tasks, limit)
  io.write(label, "\n")
  if #tasks == 0 then
    io.write("  none\n")
    return
  end
  sortedTasks(tasks)
  for index = 1, math.min(limit, #tasks) do
    local task = tasks[index]
    io.write(string.format("  %s | %s | %s | travel %.1fs\n",
      tostring(task.questID or task.id),
      tostring(task.title or task.questTitle or "Untitled"),
      tostring(task.locationName or "unknown location"),
      tonumber(task.travelTimeSeconds) or -1))
  end
  if #tasks > limit then io.write("  ... ", #tasks - limit, " more\n") end
end

local function settingsFor(state, horizon)
  local settings = copyTable(type(state.plannerSettings) == "table"
    and state.plannerSettings or {})
  settings.constraints = type(settings.constraints) == "table"
    and settings.constraints or {}
  settings.constraints.planningHorizonLevels = horizon
  return settings
end

local function questIDFromRouteKey(routeKey)
  return type(routeKey) == "string"
    and tonumber(routeKey:match("^quest%-accept:(%d+)$")) or nil
end

local function printCandidates(candidates, tasks, limit, onlyQuestIDs)
  local taskByQuestID = {}
  for _, task in pairs(tasks) do
    local questID = tonumber(task.questID)
    if questID then taskByQuestID[questID] = task end
  end
  local printed = 0
  for rank, candidate in ipairs(candidates or {}) do
    local questID = questIDFromRouteKey(candidate.routeKey)
    if not onlyQuestIDs or onlyQuestIDs[questID] then
      local task = taskByQuestID[questID]
      local point = candidate.point or {}
      io.write(string.format("  #%d %s | %s | %s | point (%s, %s)\n",
        rank,
        tostring(candidate.routeKey),
        tostring(task and task.title or point.targetName or "unknown task"),
        tostring(point.targetName or task and task.locationName or "unknown location"),
        tostring(point.x or "?"),
        tostring(point.y or "?")))
      printed = printed + 1
      if printed >= limit then break end
    end
  end
  if printed == 0 then io.write("  none\n") end
end

local function main(arguments)
  local options = parseArguments(arguments)
  if options.help then
    usage()
    return
  end

  local export, stateName = readStateExport(options.state)
  local stateModule = {}
  local stateChunk, loadError = loadfile(addonDir .. "\\core\\FakeWoWState.lua")
  if not stateChunk then error("Could not load FakeWoW state codec: " .. tostring(loadError), 0) end
  stateChunk("ToDoTracker", stateModule)
  local state, decodeError = stateModule.FakeWoWState.Decode(export)
  if not state then error("Could not decode state: " .. tostring(decodeError), 0) end

  local configuredHorizon = tonumber(type(state.plannerSettings) == "table"
    and type(state.plannerSettings.constraints) == "table"
    and state.plannerSettings.constraints.planningHorizonLevels)
  local horizon = configuredHorizon or 4
  local runtime = service.NewRuntime()
  local stateSnapshot = runtime:get_state(export)
  local player = stateSnapshot.state
  local initialTasks = runtime:get_tasks(export)
  local initialByID = tasksByID(initialTasks)

  io.write(string.format("State: %s\n", stateName))
  io.write(string.format("Player: level %s %s %s | %s | map %s (%s, %s)\n",
    tostring(player.level or "?"),
    tostring(player.race or "?"),
    tostring(player.class or "?"),
    tostring(player.worldPosition and player.worldPosition.zone or "unknown zone"),
    tostring(player.mapPosition and player.mapPosition.mapID or "?"),
    tostring(player.mapPosition and player.mapPosition.x or "?"),
    tostring(player.mapPosition and player.mapPosition.y or "?")))
  io.write(string.format("Planning horizon: %d levels; quest-level ceiling %d\n",
    horizon, math.min(60, (tonumber(player.level) or 1) + horizon)))
  io.write("Available quest tasks: ", countTasks(initialByID), "\n")
  printTasks("Available tasks ranked by travel time:", taskList(initialByID), options.top)
  if options.preview then
    local preview = runtime:get_candidates(export)
    io.write("Exact planner candidate order:\n")
    printCandidates(preview.candidates, initialByID, options.top)
  end

  local seen = {}
  for id in pairs(initialByID) do seen[id] = true end
  local addedAtHorizon = {}
  for extra = 1, options.horizons do
    local nextHorizon = math.min(60, horizon + extra)
    if nextHorizon > horizon then
      local snapshot = runtime:get_tasks(export, {
        settings = settingsFor(state, nextHorizon),
      })
      local added = {}
      for id, task in pairs(tasksByID(snapshot)) do
        if not seen[id] then
          seen[id] = true
          added[#added + 1] = task
        end
      end
      if #added > 0 then
        io.write(string.format("New quest tasks when horizon reaches %d:\n", nextHorizon))
        printTasks("", added, options.top)
        if next(addedAtHorizon) == nil then
          for _, task in ipairs(added) do
            addedAtHorizon[tonumber(task.questID)] = true
          end
          if options.preview then
            local expanded = runtime:get_candidates(export, {
              settings = settingsFor(state, nextHorizon),
            })
            io.write("Their exact candidate ranks at that horizon:\n")
            printCandidates(expanded.candidates, tasksByID(snapshot), options.top,
              addedAtHorizon)
          end
        end
      end
    end
  end

  local wideSettings = settingsFor(state, 60)
  local levelBaseline = tasksByID(runtime:get_tasks(export, { settings = wideSettings }))
  local levelSeen = {}
  for id in pairs(levelBaseline) do levelSeen[id] = true end
  local level = tonumber(state.level)
  if level and level < 60 then
    for nextLevel = level + 1, math.min(60, level + options.levels) do
      local simulated = copyTable(state)
      simulated.level = nextLevel
      if type(simulated.xpState) == "table" then simulated.xpState.level = nextLevel end
      local simulatedExport, encodeError = stateModule.FakeWoWState.Encode(simulated)
      if not simulatedExport then
        error("Could not encode simulated level " .. nextLevel .. ": "
          .. tostring(encodeError), 0)
      end
      local snapshot = runtime:get_tasks(simulatedExport, { settings = wideSettings })
      local added = {}
      for id, task in pairs(tasksByID(snapshot)) do
        if not levelSeen[id] then
          levelSeen[id] = true
          added[#added + 1] = task
        end
      end
      if #added > 0 then
        printTasks("New quest tasks at simulated player level " .. nextLevel .. ":", added,
          options.top)
      end
    end
  end
end

local ok, err = pcall(main, arg or {})
if not ok then
  io.stderr:write(tostring(err), "\n")
  usage()
  os.exit(1)
end
