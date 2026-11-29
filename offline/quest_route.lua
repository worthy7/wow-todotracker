local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local offlineDir = source:match("^(.*)\\[^\\]+$") or "offline"
local addonDir = offlineDir:match("^(.*)\\[^\\]+$") or "."
local service = dofile(offlineDir .. "\\planner_service.lua")
local json = require("json")
local jsonOutput = dofile(offlineDir .. "\\json_output.lua")
local profileID = "northshire-human-quest-level-travel-v1"
local jobPath = offlineDir .. "\\quest_route_job.json"
local stopPath = offlineDir .. "\\quest_route.stop"

local function fail(message)
  error(message, 0)
end

local function readFile(path)
  local file, err = io.open(path, "rb")
  if not file then return nil, err end
  local contents = file:read("*a")
  file:close()
  return contents
end

local function isMissingFileError(err)
  err = tostring(err or ""):lower()
  return err:find("no such file", 1, true) ~= nil
    or err:find("cannot find the file", 1, true) ~= nil
    or err:find("system cannot find", 1, true) ~= nil
end

local function waitBriefly(seconds)
  local deadline = os.clock() + seconds
  repeat until os.clock() >= deadline
end

local function writeFileAtomically(path, contents)
  local temporaryPath = path .. ".tmp"
  local file, err = io.open(temporaryPath, "wb")
  if not file then fail("Could not write " .. temporaryPath .. ": " .. tostring(err)) end
  local written, writeError = file:write(contents)
  if not written then
    file:close()
    os.remove(temporaryPath)
    fail("Could not write " .. temporaryPath .. ": " .. tostring(writeError))
  end
  local closed, closeError = file:close()
  if closed == nil then
    os.remove(temporaryPath)
    fail("Could not close " .. temporaryPath .. ": " .. tostring(closeError))
  end
  local renamed, renameError
  for attempt = 1, 10 do
    renamed, renameError = os.rename(temporaryPath, path)
    if renamed then return end
    local oldFile = io.open(path, "rb")
    if oldFile then
      oldFile:close()
      local removed, removeError = os.remove(path)
      if removed then
        renamed, renameError = os.rename(temporaryPath, path)
        if renamed then return end
      else
        renameError = removeError
      end
    end
    if attempt < 10 then waitBriefly(0.05) end
  end
  os.remove(temporaryPath)
  fail("Could not replace " .. path .. ": " .. tostring(renameError))
end

local function persist(job)
  job.updatedAt = os.date("!%Y-%m-%dT%H:%M:%SZ")
  writeFileAtomically(jobPath, jsonOutput.Encode(job))
end

local function readJob()
  local contents, readError = readFile(jobPath)
  if not contents then
    if isMissingFileError(readError) then return nil end
    fail("Could not read " .. jobPath .. ": " .. tostring(readError))
  end
  local ok, job = pcall(json.decode, contents)
  if not ok or type(job) ~= "table" or job.schemaVersion ~= 1 then
    fail("Saved quest-route job is invalid; inspect or reset " .. jobPath .. ".")
  end
  return job
end

local function removeFileIfPresent(path)
  local file, err = io.open(path, "rb")
  if not file then
    if isMissingFileError(err) then return end
    fail("Could not inspect " .. path .. ": " .. tostring(err))
  end
  file:close()
  local removed, err = os.remove(path)
  if not removed then fail("Could not remove " .. path .. ": " .. tostring(err)) end
end

local function newSettings()
  return {
    offlineQuestPlanProfile = profileID,
    planTarget = { mode = "allTasks", level = 1 },
    constraints = { planningHorizonLevels = 60 },
    includeDungeons = true,
    goalFilters = {
      quests = true,
      turnIns = true,
      availableQuests = true,
      availableQuestNPC = true,
      availableQuestMobDrops = true,
      availableQuestOther = true,
      pvpQuests = true,
      classSkills = false,
    },
  }
end

local function freshStateExport()
  local namedStates = service.LoadNamedStates()
  local seedExport = namedStates.lvl1human
  if type(seedExport) ~= "string" then
    fail("The lvl1human state is required as the Northshire coordinate seed.")
  end
  local ToDo = {}
  local stateChunk, loadError = loadfile(addonDir .. "\\core\\FakeWoWState.lua")
  if not stateChunk then fail("Could not load FakeWoW state support: " .. tostring(loadError)) end
  stateChunk("ToDoTracker", ToDo)
  local state, decodeError = ToDo.FakeWoWState.Decode(seedExport)
  if not state then fail("Could not decode the lvl1human coordinate seed: " .. tostring(decodeError)) end
  local position = state.worldPosition
  if state.faction ~= "Alliance" or state.race ~= "Human"
    or type(position) ~= "table" or position.zone ~= "Elwynn Forest" then
    fail("The lvl1human coordinate seed is not the expected Human Elwynn start.")
  end

  local settings = newSettings()
  state.level = 1
  state.faction = "Alliance"
  state.race = "Human"
  state.class = "Hunter"
  state.inCombat = false
  state.mapPosition = nil
  state.worldPosition = {
    c = position.c,
    x = position.x,
    y = position.y,
    zone = position.zone,
  }
  state.quests = {}
  state.completedQuests = {}
  state.questObjectives = {}
  state.questReadyToTurnIn = {}
  state.bags = {}
  state.bank = {}
  state.knownFlightPaths = {}
  state.flightPathStatuses = {}
  state.skills = {}
  state.knownSpells = {}
  state.knownRecipes = {}
  state.professions = {}
  state.professionSlots = {}
  state.classTrainerSpellsDue = {}
  state.xpState = { level = 1, xp = 0, maxLevel = 60 }
  state.xpCaptureWarning = nil
  state.plannerSettings = settings
  local encoded, encodeError = ToDo.FakeWoWState.Encode(state)
  if not encoded then fail("Could not encode the fresh Human state: " .. tostring(encodeError)) end
  return encoded, settings, state.worldPosition
end

local function incumbentChoices(best)
  local choices = {}
  for _, step in ipairs(type(best) == "table" and best.steps or {}) do
    choices[#choices + 1] = {
      routeKey = step.routeKey,
      hearthstone = step.hearthstone == true,
      estimatedTravelSeconds = step.estimatedTravelSeconds,
      estimatedTaskSeconds = step.estimatedTaskSeconds,
    }
  end
  return choices
end

local function copyPath(path)
  local steps = {}
  for _, step in ipairs(type(path) == "table" and path or {}) do
    steps[#steps + 1] = {
      routeKey = step.routeKey,
      task = step.task or step.questTitle or step.objectiveText
        or step.name or step.routeKey,
      kind = step.kind,
      questID = step.questID,
      questLevel = step.questLevel,
      objectiveText = step.objectiveText,
      targetName = step.targetName,
      hearthstone = step.hearthstone == true or step.hearthstoneBefore == true,
      estimatedTravelSeconds = step.estimatedTravelSeconds,
      estimatedTaskSeconds = step.estimatedTaskSeconds,
      point = step.point,
      noLocation = step.noLocation == true,
      playerLevelBefore = step.playerLevelBefore,
      playerXPBefore = step.playerXPBefore,
      playerXPToNextLevelBefore = step.playerXPToNextLevelBefore,
      playerLevelAfter = step.playerLevelAfter,
      playerXPAfter = step.playerXPAfter,
      playerXPToNextLevelAfter = step.playerXPToNextLevelAfter,
      projectedXP = step.projectedXP,
    }
  end
  return steps
end

local function hasXPTrace(steps)
  return type(steps) == "table" and #steps > 0
    and type(steps[1].playerLevelBefore) == "number"
    and type(steps[1].playerXPBefore) == "number"
    and type(steps[#steps].playerLevelAfter) == "number"
    and type(steps[#steps].playerXPAfter) == "number"
end

local function sameRoute(first, second)
  if type(first) ~= "table" or type(second) ~= "table"
    or #first ~= #second then
    return false
  end
  for index, routeKey in ipairs(first) do
    if routeKey ~= second[index] then return false end
  end
  return true
end

local function newJob()
  local saved = readJob()
  local stateExport, settings, origin
  if saved then
    stateExport = saved.stateExport
    settings = saved.settings
    origin = saved.origin
  else
    stateExport, settings, origin = freshStateExport()
  end
  if type(stateExport) ~= "string" or type(settings) ~= "table" then
    fail("Saved quest-route job is missing its starting state or settings.")
  end
  settings.offlineQuestPlanProfile = profileID
  local savedChoices = saved and incumbentChoices(saved.best) or {}
  settings.offlineQuestPlanIncumbent =
    #savedChoices > 0 and savedChoices or nil
  return {
    schemaVersion = 1,
    profile = profileID,
    status = "running",
    progress = "Initializing planner runtime...",
    runNumber = (saved and tonumber(saved.runNumber) or 0) + 1,
    startedAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    stateExport = stateExport,
    settings = settings,
    origin = origin,
    assumptions = {
      startLocation = "Northshire, Elwynn Forest (lvl1human fixture coordinates)",
      race = "Human",
      class = "Hunter",
      allQuestLevelTiers = true,
      scalingQuestLevels = "Questie -1 levels follow simulated player level, bounded by requiredLevel",
      unknownQuestLevels = "deferred until all known quest-level tiers are complete",
      questieRequiredMaxLevelIgnored = true,
      taskTimeExcludedFromObjective = true,
      allTaxiHubsUsable = true,
      flightPathUnlockDetoursOmitted = true,
      flightPathCharacterStateUnchanged = true,
      classSkillsExcluded = true,
    },
    best = saved and saved.best or nil,
  }
end

local function shouldStop()
  local file, err = io.open(stopPath, "rb")
  if not file then
    if isMissingFileError(err) then return false end
    fail("Could not inspect stop request: " .. tostring(err))
  end
  file:close()
  removeFileIfPresent(stopPath)
  return true
end

local function run()
  removeFileIfPresent(stopPath)
  local job = newJob()
  job.progress = "Initializing planner runtime..."
  persist(job)
  local settings = job.settings
  local hasInitialIncumbent = type(settings.offlineQuestPlanIncumbent) == "table"
    and #settings.offlineQuestPlanIncumbent > 0
  local runtime = service.NewRuntime()
  local function onSearchEvent(event)
    if type(event) ~= "table" then return end
    if event.type == "mapLocations" then
      if hasInitialIncumbent and event.initialIncumbentUsed ~= true then
        local reason = event.initialIncumbentError
          or "the planner did not accept the saved route"
        local traceRecorded = false
        local traceSteps = copyPath(event.initialIncumbentTracePath)
        local traceKeys, traceIsComplete = {}, #traceSteps > 0
          and #traceSteps == #(job.best and job.best.steps or {})
        for index, step in ipairs(traceSteps) do
          traceKeys[index] = step.routeKey
          if type(step.playerLevelBefore) ~= "number"
            or type(step.playerXPBefore) ~= "number"
            or type(step.playerLevelAfter) ~= "number"
            or type(step.playerXPAfter) ~= "number" then
            traceIsComplete = false
          end
        end
        if traceIsComplete and job.best
          and sameRoute(job.best.routeKeys, traceKeys) then
          local totalXP = 0
          for index, step in ipairs(traceSteps) do
            local savedStep = job.best.steps[index]
            savedStep.playerLevelBefore = step.playerLevelBefore
            savedStep.playerXPBefore = step.playerXPBefore
            savedStep.playerXPToNextLevelBefore = step.playerXPToNextLevelBefore
            savedStep.playerLevelAfter = step.playerLevelAfter
            savedStep.playerXPAfter = step.playerXPAfter
            savedStep.playerXPToNextLevelAfter = step.playerXPToNextLevelAfter
            savedStep.projectedXP = step.projectedXP
            totalXP = totalXP + (tonumber(step.projectedXP) or 0)
          end
          local finalStep = job.best.steps[#job.best.steps]
          job.best.projectedRouteXP = totalXP
          job.best.finalPlayerLevel = finalStep.playerLevelAfter
          job.best.finalPlayerXP = finalStep.playerXPAfter
          traceRecorded = true
        elseif event.initialIncumbentTraceError then
          reason = tostring(reason) .. " (XP trace failed: "
            .. tostring(event.initialIncumbentTraceError) .. ")"
        else
          reason = tostring(reason)
            .. " (the projected XP trace did not match the saved route)"
        end
        job.progress = (traceRecorded
          and "Recorded XP at every saved route step; route could not be resumed: "
          or "Saved route could not be resumed: ") .. tostring(reason)
        persist(job)
        fail(job.progress)
      end
      return
    end
    if event.type ~= "incumbent" or type(event.path) ~= "table" then return end
    if event.xpProjectionError then
      fail("Could not record projected player XP: " .. tostring(event.xpProjectionError))
    end
    local cost = tonumber(event.bestEstimatedSeconds)
    if not cost or cost < 0 then return end
    local steps = copyPath(event.path)
    if event.initialIncumbent and not hasXPTrace(steps) then
      fail("The saved route did not include projected XP at each step.")
    end
    local routeKeys = {}
    for _, step in ipairs(steps) do routeKeys[#routeKeys + 1] = step.routeKey end
    local savedCost = job.best and tonumber(job.best.costSeconds)
    local hydratingSavedRoute = job.best and savedCost
      and not hasXPTrace(job.best.steps)
      and hasXPTrace(steps)
      and sameRoute(job.best.routeKeys, routeKeys)
    if event.initialIncumbent and job.best and savedCost
      and not hasXPTrace(job.best.steps) and not hydratingSavedRoute
      and cost >= savedCost then
      fail("The validated saved route does not match the persisted best-route steps.")
    end
    if job.best and tonumber(job.best.costSeconds)
      and cost >= job.best.costSeconds and not hydratingSavedRoute then
      return
    end
    local totalXP = 0
    for _, step in ipairs(steps) do
      totalXP = totalXP + (tonumber(step.projectedXP) or 0)
    end
    job.best = {
      costSeconds = hydratingSavedRoute and math.min(cost, savedCost) or cost,
      stopCount = #steps,
      routeKeys = routeKeys,
      steps = steps,
      exact = false,
      expandedStates = hydratingSavedRoute
        and job.best.expandedStates or event.expandedStates,
      projectedRouteXP = totalXP,
      finalPlayerLevel = steps[#steps] and steps[#steps].playerLevelAfter,
      finalPlayerXP = steps[#steps] and steps[#steps].playerXPAfter,
    }
    settings.offlineQuestPlanIncumbent = incumbentChoices(job.best)
    job.expandedStates = event.expandedStates
    job.progress = hydratingSavedRoute
      and "Recorded projected player XP at every saved route step."
      or "Saved an improved travel-only route."
    persist(job)
    io.write(string.format("Improved route: %d stops, %.1f travel seconds, at %s expansions.\n",
      #steps, cost, tostring(event.expandedStates or "?")))
    io.flush()
  end

  local ok, stepper = pcall(runtime.begin_plan, runtime, job.stateExport, {
    settings = settings,
    searchAlgorithm = "depthFirst",
    searchOrder = "nearest",
    seedWithGreedy = false,
    readyQuestDelayPenaltyWeight = 0,
    minimumImprovementSeconds = 0,
    onSearchEvent = onSearchEvent,
  })
  if not ok then
    job.status = "failed"
    job.error = tostring(stepper)
    job.finishedAt = os.date("!%Y-%m-%dT%H:%M:%SZ")
    persist(job)
    fail(job.error)
  end

  local nextPersistAt = os.clock() + 1
  while true do
    if shouldStop() then
      stepper.Cancel()
      job.progress = "Stop requested; retaining the latest saved route."
      persist(job)
    end
    local stepOK, result = pcall(stepper.Step)
    if not stepOK then
      job.status = "failed"
      job.error = tostring(result)
      job.finishedAt = os.date("!%Y-%m-%dT%H:%M:%SZ")
      persist(job)
      fail(job.error)
    end
    if result.progress then job.progress = result.progress end
    if result.snapshot then
      local summary = result.snapshot.summary or {}
      local goalSearch = summary.goalSearch or {}
      if type(result.snapshot.route) == "table" then
        local steps = copyPath(result.snapshot.route)
        local routeKeys = {}
        for _, step in ipairs(steps) do routeKeys[#routeKeys + 1] = step.routeKey end
        local finalCost = tonumber(goalSearch.bestEstimatedSeconds)
        if finalCost and (not job.best
          or finalCost <= (tonumber(job.best.costSeconds) or math.huge)) then
          job.best = {
            costSeconds = finalCost,
            stopCount = #steps,
            routeKeys = routeKeys,
            steps = steps,
            exact = goalSearch.exact == true,
            expandedStates = goalSearch.expandedStates,
          }
        elseif job.best then
          job.best.exact = goalSearch.exact == true
        end
      end
      job.summary = {
        status = summary.status,
        message = result.snapshot.message,
        goalSearch = goalSearch,
      }
      job.status = "done"
      job.progress = "Plan build complete."
      job.finishedAt = os.date("!%Y-%m-%dT%H:%M:%SZ")
      persist(job)
      return
    end
    if result.done then
      if result.cancelled then
        job.status = "stopped"
        job.progress = "Stopped; the best route is available for resume."
      else
        job.status = "failed"
        job.error = result.error or "Planner job ended without a route snapshot."
      end
      job.finishedAt = os.date("!%Y-%m-%dT%H:%M:%SZ")
      persist(job)
      if job.status == "failed" then fail(job.error) end
      return
    end
    if os.clock() >= nextPersistAt then
      persist(job)
      nextPersistAt = os.clock() + 1
    end
  end
end

local function status()
  local job = readJob()
  if not job then
    io.write("No saved quest-route job. Run `lua offline\\quest_route.lua run` to start one.\n")
    return
  end
  io.write("Profile: ", tostring(job.profile), "\n")
  io.write("Status: ", tostring(job.status), "\n")
  io.write("Progress: ", tostring(job.progress), "\n")
  io.write("Run: ", tostring(job.runNumber), "\n")
  if job.best then
    io.write(string.format("Best: %d stops, %.1f travel seconds%s\n",
      tonumber(job.best.stopCount) or 0,
      tonumber(job.best.costSeconds) or 0,
      job.best.exact and " (exact)" or " (best found; not proven optimal)"))
  else
    io.write("Best: no complete route saved yet.\n")
  end
  if type(job.summary) == "table" and type(job.summary.message) == "string" then
    io.write("Summary: ", job.summary.message, "\n")
  end
  if job.error then io.write("Error: ", tostring(job.error), "\n") end
end

local function requestStop()
  local job = readJob()
  if not job or job.status ~= "running" then
    io.write("No running quest-route job was found.\n")
    return
  end
  local file, err = io.open(stopPath, "wb")
  if not file then fail("Could not request a stop: " .. tostring(err)) end
  local written, writeError = file:write("stop")
  file:close()
  if not written then fail("Could not request a stop: " .. tostring(writeError)) end
  io.write("Stop requested. The running process will finish its current search slice and persist the incumbent.\n")
end

local function reset()
  removeFileIfPresent(jobPath)
  removeFileIfPresent(stopPath)
  removeFileIfPresent(jobPath .. ".tmp")
  io.write("Saved quest-route job removed.\n")
end

local commands = {
  run = run,
  resume = run,
  status = status,
  stop = requestStop,
  reset = reset,
}
local command = arg and arg[1] or "run"
if command == "--help" or command == "-h" then
  io.write("Usage: lua offline\\quest_route.lua [run|resume|status|stop|reset]\n")
  io.write("The default command resumes the saved incumbent or creates a fresh Human Hunter Northshire job.\n")
  os.exit(0)
end
if not commands[command] then
  io.stderr:write("Unknown command: ", tostring(command), "\n")
  io.stderr:write("Use `lua offline\\quest_route.lua --help`.\n")
  os.exit(2)
end

local ok, err = pcall(commands[command])
if not ok then
  io.stderr:write("Quest-route job failed: ", tostring(err), "\n")
  os.exit(1)
end
