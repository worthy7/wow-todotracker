-- Run from the repository root with installed QuestieDB and MapWise data:
--   lua tests\audit_deadmines_first_solution.lua [expansions=50000]
--   lua tests\audit_deadmines_first_solution.lua --optimal
--   lua tests\audit_deadmines_first_solution.lua --export-ortools=FILE
--   lua tests\audit_deadmines_first_solution.lua --export-ortools=FILE --run-lua-bnb
--   lua tests\audit_deadmines_first_solution.lua --export-ortools=FILE --run-lua-bnb --lua-bnb-seconds=60
-- Captures the nearest-first planner's first complete route for the
-- Deadmines-related quest set, starting at the resolved dungeon entrance.
-- Export mode writes the QuestieDB-backed candidate pool before route search.
local expansionBudget = tonumber(arg[1]) or 50000
local optimalSearch = false
local ortoolsExportPath
local runLuaBnb = false
local luaBnbSeconds
local QUEST_IDS = {}
for index = 1, #arg do
  local argument = arg[index]
  if argument == "--optimal" then
    optimalSearch = true
  elseif argument == "--run-lua-bnb" then
    runLuaBnb = true
  elseif argument:match("^%-%-lua%-bnb%-seconds=") then
    luaBnbSeconds = tonumber(argument:match("^%-%-lua%-bnb%-seconds=(.+)$"))
    if not luaBnbSeconds or luaBnbSeconds <= 0 or luaBnbSeconds ~= luaBnbSeconds
      or luaBnbSeconds == math.huge then
      error("--lua-bnb-seconds must be a positive finite number.", 0)
    end
  elseif argument:match("^%-%-export%-ortools=") then
    ortoolsExportPath = argument:match("^%-%-export%-ortools=(.+)$")
    if not ortoolsExportPath then error("The OR-Tools export path is empty.", 0) end
  elseif index == 1 and tonumber(argument) then
    expansionBudget = tonumber(argument)
  else
    local questID = tonumber(argument)
    if not questID or questID < 1 or questID ~= math.floor(questID) then
      error("Expected an expansion limit, --optimal, --export-ortools=FILE, "
        .. "--run-lua-bnb, --lua-bnb-seconds=SECONDS, or positive quest IDs.", 0)
    end
    QUEST_IDS[#QUEST_IDS + 1] = questID
  end
end
if optimalSearch then expansionBudget = nil end
if runLuaBnb and not ortoolsExportPath then
  error("--run-lua-bnb requires --export-ortools=FILE.", 0)
end
if luaBnbSeconds and (not runLuaBnb or not ortoolsExportPath) then
  error("--lua-bnb-seconds requires --run-lua-bnb and --export-ortools=FILE.", 0)
end
if luaBnbSeconds then expansionBudget = nil end
if #QUEST_IDS == 0 then QUEST_IDS = { 166, 167, 168, 214, 373, 2040, 92753 } end
local QUEST_SET = {}
for _, questID in ipairs(QUEST_IDS) do QUEST_SET[questID] = true end
local ALLOWED_QUEST_SET = {}
for questID in pairs(QUEST_SET) do ALLOWED_QUEST_SET[questID] = true end

local REGION_KEY = "dungeon:deadmines"
local SENTINEL = "DEADMINES_ENTRANCE_CAPTURED"
local ORTOOLS_EXPORT_SENTINEL = "TDT_ORTOOLS_EXPORT_DONE"

local service = require("offline.planner_service")
local runtime = service.NewRuntime()
local stateExport = assert(service.LoadNamedStates().lvl1human)
runtime:get_state(stateExport)
local ToDo = runtime._runtime.Addon()
local questieDB = ToDo.Ports.Get("questieDB")
assert(type(questieDB) == "table" and type(questieDB.Quest) == "table"
  and type(questieDB.Quest.GetAllIds) == "function",
  "QuestieDB quest IDs are unavailable.")
local prerequisiteQueue = {}
for questID in pairs(QUEST_SET) do prerequisiteQueue[#prerequisiteQueue + 1] = questID end
local prerequisiteIDs = {}
local prerequisiteFields = { "preQuestSingle", "preQuestGroup" }
local chainPredecessors = {}
for _, questID in ipairs(questieDB.Quest.GetAllIds()) do
  local nextQuest = questieDB.Quest.GetAll(questID, { "nextQuestInChain" })
  local nextQuestID = type(nextQuest) == "table" and tonumber(nextQuest[1])
  if nextQuestID and nextQuestID > 0 then
    chainPredecessors[nextQuestID] = chainPredecessors[nextQuestID] or {}
    chainPredecessors[nextQuestID][#chainPredecessors[nextQuestID] + 1] = questID
  end
end
local function addPrerequisiteIDs(value)
  if type(value) == "table" then
    for _, nestedValue in pairs(value) do addPrerequisiteIDs(nestedValue) end
    return
  end
  local prerequisiteID = math.abs(tonumber(value) or 0)
  if prerequisiteID > 0 and not ALLOWED_QUEST_SET[prerequisiteID] then
    ALLOWED_QUEST_SET[prerequisiteID] = true
    prerequisiteIDs[prerequisiteID] = true
    prerequisiteQueue[#prerequisiteQueue + 1] = prerequisiteID
  end
end
local queueIndex = 1
while queueIndex <= #prerequisiteQueue do
  local questID = prerequisiteQueue[queueIndex]
  queueIndex = queueIndex + 1
  local prerequisites = questieDB.Quest.GetAll(questID, prerequisiteFields)
  if type(prerequisites) == "table" then
    addPrerequisiteIDs(prerequisites[1])
    addPrerequisiteIDs(prerequisites[2])
  end
  addPrerequisiteIDs(chainPredecessors[questID])
end
local allowedQuestIDs = {}
for questID in pairs(ALLOWED_QUEST_SET) do
  allowedQuestIDs[#allowedQuestIDs + 1] = questID
end
table.sort(allowedQuestIDs)
local blacklist = {}
for _, questID in ipairs(questieDB.Quest.GetAllIds()) do
  if not ALLOWED_QUEST_SET[tonumber(questID)] then blacklist[questID] = true end
end
local settings = {
  planTarget = { mode = "allTasks" },
  constraints = {
    planningHorizonLevels = 22,
    minimumQuestXPPercent = 0,
  },
}

local function stopQuestID(stop)
  local questID = tonumber(stop.questID or stop.plannedForAvailableQuestID)
  if questID then return questID end
  local routeKey = type(stop.routeKey) == "string" and stop.routeKey
  return routeKey and tonumber(routeKey:match("^quest%-%w+:(%d+)")) or nil
end

local function dungeonEntrance(stops)
  for _, stop in ipairs(stops or {}) do
    local region = stop.dungeonRegion
    if type(region) == "table" and region.regionKey == REGION_KEY
      and type(region.entrancePoints) == "table"
      and type(region.entrancePoints[1]) == "table" then
      return region.entrancePoints[1]
    end
  end
end

local function findEntrance()
  local previousSearch = ToDo.GoalPlanner.SearchRoute
  local entrance
  ToDo.GoalPlanner.SearchRoute = function(route, plan, player, origin, travel, options)
    if type(options) == "table" and options.candidatePreview then
      return previousSearch(route, plan, player, origin, travel, options)
    end
    local stops = {}
    for _, stop in ipairs(route or {}) do stops[#stops + 1] = stop end
    for _, stop in ipairs(type(options) == "table" and options.potentialStops or {}) do
      stops[#stops + 1] = stop
    end
    entrance = dungeonEntrance(stops)
    if not entrance then error("Deadmines entrance position is missing.", 0) end
    error(SENTINEL, 0)
  end
  local ok, failure = pcall(runtime.build_plan, runtime, stateExport, {
    settings = settings,
  })
  ToDo.GoalPlanner.SearchRoute = previousSearch
  if not entrance then
    error("Could not resolve the Deadmines entrance from real quest data: "
      .. tostring(failure), 0)
  end
  if ok or not tostring(failure):find(SENTINEL, 1, true) then
    error("Entrance capture did not stop at the expected point: "
      .. tostring(failure), 0)
  end
  return entrance
end

local entrance = findEntrance()
runtime = service.NewRuntime()
runtime:get_state(stateExport)
ToDo = runtime._runtime.Addon()
settings.availableQuestBlacklist = blacklist
local state, decodeError = ToDo.FakeWoWState.Decode(stateExport)
if not state then error("Could not decode the baseline state: " .. tostring(decodeError), 0) end
local identityOK, identityError =
  ToDo.GoalQuestDiscovery.IdentityMasks(state, nil, questieDB)
if not identityOK then
  error("Could not derive the fixture's race/class masks: " .. tostring(identityError), 0)
end
state.level = 60
if type(state.xpState) == "table" then state.xpState.level = 60 end
state.worldPosition = {
  c = entrance.c,
  x = entrance.x,
  y = entrance.y,
  zone = entrance.zone,
}
state.mapPosition = nil
state.quests = {}
state.completedQuests = {}
state.questObjectives = {}
state.questReadyToTurnIn = {}
state.plannerSettings = {}
state.bagItems = {}
state.plannedItemReservations = {}
local fixturePlayer = {
  level = state.level,
  faction = state.faction,
  raceMask = state.raceMask,
  classMask = state.classMask,
  activeQuests = {},
  completedQuests = {},
  knownSpells = {},
  knownRecipes = {},
  professions = {},
  reputation = {},
}
local initialAvailability = ToDo.QuestAvailability.FromPorts({
  enforceQuestChainOrder = true,
}):EvaluateQuestIDs(fixturePlayer, allowedQuestIDs)
if ALLOWED_QUEST_SET[2040] then
  if not ALLOWED_QUEST_SET[2041] then
    error("Quest 2040's chain predecessor 2041 is missing from the audit pool.", 0)
  end
  if initialAvailability.available[2041] ~= true then
    error("Quest 2041 is not initially available in the level-60 Human fixture: "
      .. tostring(initialAvailability.excluded[2041]), 0)
  end
  if initialAvailability.available[2040] ~= false
    or initialAvailability.excluded[2040] ~= "pre_quest_chain" then
    error("Quest 2040 did not start blocked by its chain predecessor: "
      .. tostring(initialAvailability.excluded[2040]), 0)
  end
end
local scenarioExport, encodeError = ToDo.FakeWoWState.Encode(state)
if not scenarioExport then error("Could not encode the audit state: " .. tostring(encodeError), 0) end

runtime:get_state(scenarioExport)
ToDo = runtime._runtime.Addon()
local previousSearch = ToDo.GoalPlanner.SearchRoute
local firstSolution, bestSolution, deepestPartial, finalInfo, finalError
local inputCounts
local staticBnbProblem, staticBnbResult

local function filterStops(stops)
  local kept = {}
  for key, value in pairs(stops or {}) do
    if type(key) ~= "number" then kept[key] = value end
  end
  for _, stop in ipairs(stops or {}) do
    local questID = stopQuestID(stop)
    if questID and ALLOWED_QUEST_SET[questID] then kept[#kept + 1] = stop end
  end
  return kept
end

local function exportORToolsInput(route, potentialStops, origin, travel, player, options)
  local sourceByKey, rawStops, seen = {}, {}, {}
  for _, stop in ipairs(route or {}) do
    if type(stop.routeKey) == "string" and not seen[stop.routeKey] then
      seen[stop.routeKey] = true
      sourceByKey[stop.routeKey] = stop
      rawStops[#rawStops + 1] = stop
    end
  end
  for _, stop in ipairs(potentialStops or {}) do
    if type(stop.routeKey) == "string" and not seen[stop.routeKey] then
      seen[stop.routeKey] = true
      sourceByKey[stop.routeKey] = stop
      rawStops[#rawStops + 1] = stop
    end
  end

  local prepared, preparationError = ToDo.DungeonTravel.Prepare(rawStops)
  if not prepared then error(preparationError, 0) end
  local preparedByKey = {}
  for _, stop in ipairs(prepared) do
    if type(stop.routeKey) == "string" then preparedByKey[stop.routeKey] = stop end
  end
  local wrappedTravel = ToDo.DungeonTravel.Wrap(travel)
  local stateTravel = type(options.travelTimeForState) == "function"
    and ToDo.DungeonTravel.Wrap(options.travelTimeForState) or nil
  local function taskSecondsForState(stop, playerLevel, point)
    local durationStop = {}
    for key, value in pairs(stop) do durationStop[key] = value end
    durationStop.point = point
    return ToDo.QuestXPProjection.EstimateStopTaskSeconds(durationStop, playerLevel)
  end
  local estimateOptions = {
    taskSecondsForState = taskSecondsForState,
    playerLevel = player.level,
    travelTimeForState = stateTravel,
    closestStopPoint = options.closestStopPoint,
    closestStopPointForState = options.closestStopPointForState,
    flightPathState = player,
  }
  local function plainPoint(point)
    if type(point) ~= "table" then return nil end
    local result = {}
    for _, key in ipairs({
      "c", "x", "y", "zone", "mapID", "mapX", "mapY",
      "dungeonRegionKey", "dungeonName", "targetName", "recordID",
      "locationEntityType", "itemSourceCategory",
    }) do
      if point[key] ~= nil then result[key] = point[key] end
    end
    return result
  end
  local nodes, fixedStops, routeKeyToIndex, actionsByQuest = {}, {}, {}, {}
  for _, stop in ipairs(prepared) do
    if stop.kind ~= "dungeonEntry" and stop.kind ~= "dungeonExit" then
      local routeKey = stop.routeKey
      if type(routeKey) ~= "string" or routeKey == "" then
        error("Cannot export a task without a route key.", 0)
      end
      local estimate, estimateError = ToDo.GoalActionCost.Estimate(
        stop, origin, wrappedTravel, estimateOptions)
      if not estimate then
        error("Could not estimate " .. routeKey .. ": " .. tostring(estimateError), 0)
      end
      if type(estimate.point) ~= "table" then
        error("The OR-Tools export requires a fixed map point for " .. routeKey .. ".", 0)
      end
      local point = plainPoint(estimate.point)
      local serviceSeconds = taskSecondsForState(stop, player.level, estimate.point)
      if not point or type(point.c) ~= "number"
        or type(point.x) ~= "number" or type(point.y) ~= "number" then
        error("The OR-Tools export requires a fixed map point for " .. routeKey .. ".", 0)
      end
      if type(serviceSeconds) ~= "number" or serviceSeconds < 0
        or serviceSeconds ~= serviceSeconds or serviceSeconds == math.huge then
        error("The OR-Tools export requires a valid task duration for " .. routeKey .. ".", 0)
      end
      local source = sourceByKey[routeKey] or stop
      local questID = stopQuestID(stop)
      local questTitle = stop.questTitle or stop.title
      local taskTitle = stop.objectiveText or stop.title or questTitle
      if stop.kind == "availableQuest" and questTitle then
        taskTitle = "Pick up: " .. questTitle
      elseif stop.kind == "turnin" and questTitle then
        taskTitle = "Turn in: " .. questTitle
      end
      local node = {
        routeKey = routeKey,
        questID = questID,
        questTitle = questTitle,
        task = taskTitle,
        objectiveText = stop.objectiveText,
        targetName = point.targetName,
        kind = stop.kind,
        questLevel = stop.questLevel,
        point = point,
        serviceSeconds = serviceSeconds,
        handInOnly = stop.handInOnly == true,
        preQuestCollectible = stop.preQuestCollectible == true,
        goalAvailabilityQuestID = tonumber(source.goalAvailabilityQuestID),
        objectiveItemID = tonumber(stop.objectiveItemID),
        objectiveRequired = tonumber(stop.objectiveRequired),
        requiresHeldItem = stop.requiresHeldItem == true,
        objectiveTaskType = stop.objectiveTaskType,
        prerequisiteQuestIDs = {},
      }
      nodes[#nodes + 1] = node
      local fixedPoint = {}
      for key, value in pairs(estimate.point) do fixedPoint[key] = value end
      fixedPoint._routeMatrixIndex = #nodes
      local fixedStop = {}
      for key, value in pairs(stop) do fixedStop[key] = value end
      fixedStop.point = fixedPoint
      fixedStop.points = { fixedPoint }
      fixedStop.routeCandidates = { fixedPoint }
      fixedStop.estimatedTaskSeconds = serviceSeconds
      if stop.preQuestCollectible ~= true then
        fixedStop.inventoryTracked = nil
      end
      fixedStop.inventoryRequired = nil
      fixedStop.inventoryReservations = nil
      fixedStop.inventoryCurrent = nil
      fixedStop.requiresHeldItem = nil
      fixedStop.heldItemCompletes = nil
      fixedStop.assumedConsumedItems = nil
      fixedStops[#fixedStops + 1] = fixedStop
      routeKeyToIndex[routeKey] = #nodes
      if questID then
        local actions = actionsByQuest[questID] or {}
        actions.all = actions.all or {}
        actions.all[#actions.all + 1] = { stop = stop, source = source, node = node }
        if stop.kind == "availableQuest" then
          actions.pickups = actions.pickups or {}
          actions.pickups[#actions.pickups + 1] = actions.all[#actions.all]
        elseif stop.kind == "turnin" then
          actions.turnins = actions.turnins or {}
          actions.turnins[#actions.turnins + 1] = actions.all[#actions.all]
        elseif stop.kind == "objective" then
          actions.objectives = actions.objectives or {}
          actions.objectives[#actions.objectives + 1] = actions.all[#actions.all]
        end
        actionsByQuest[questID] = actions
      end
    end
  end
  if #nodes == 0 then error("The candidate set contains no exportable quest actions.", 0) end

  local edgeSet, precedence, anySet, precedenceAny = {}, {}, {}, {}
  local function addEdge(before, after, reason)
    if type(before) ~= "string" or type(after) ~= "string" or before == after then return end
    if not routeKeyToIndex[before] and before:match("^dungeon:") then return end
    if not routeKeyToIndex[before] or not routeKeyToIndex[after] then
      error("Cannot export prerequisite " .. before .. " -> " .. after
        .. " (" .. reason .. "): an action is missing from the candidate set.", 0)
    end
    local key = before .. "\0" .. after
    if not edgeSet[key] then
      edgeSet[key] = true
      precedence[#precedence + 1] = { before = before, after = after, reason = reason }
    end
  end
  local function addAny(beforeKeys, after, reason)
    local unique, keys = {}, {}
    for _, key in ipairs(beforeKeys or {}) do
      if routeKeyToIndex[key] and key ~= after and not unique[key] then
        unique[key] = true
        keys[#keys + 1] = key
      end
    end
    if #keys == 0 then
      error("Cannot export alternative prerequisite for " .. after
        .. " (" .. reason .. "): no prerequisite turn-in is in the candidate set.", 0)
    end
    table.sort(keys)
    local key = table.concat(keys, "\0") .. "\1" .. after
    if not anySet[key] then
      anySet[key] = true
      precedenceAny[#precedenceAny + 1] = {
        before = keys, after = after, reason = reason,
      }
    end
  end
  local function actionKeys(questID, kind)
    local result = {}
    for _, action in ipairs(actionsByQuest[questID] and actionsByQuest[questID][kind] or {}) do
      result[#result + 1] = action.node.routeKey
    end
    return result
  end
  local function record(questID, fields)
    return questieDB.Quest.GetAll(questID, fields) or {}
  end
  local function prerequisiteTurnins(values, expandExclusive)
    local keys, idsSeen = {}, {}
    local function addID(id)
      id = math.abs(tonumber(id) or 0)
      if id > 0 and not idsSeen[id] then
        idsSeen[id] = true
        for _, key in ipairs(actionKeys(id, "turnins")) do keys[#keys + 1] = key end
      end
    end
    for _, rawID in ipairs(type(values) == "table" and values or {}) do
      local id = tonumber(rawID)
      if id then
        addID(id)
        if expandExclusive and id > 0 then
          local exclusive = record(id, { "exclusiveTo" })[1]
          for _, exclusiveID in ipairs(type(exclusive) == "table" and exclusive or {}) do
            addID(exclusiveID)
          end
        end
      end
    end
    return keys
  end
  local function prerequisiteKeysFromQuestIDs(ids)
    local keys = {}
    for _, questID in ipairs(ids or {}) do
      for _, key in ipairs(actionKeys(questID, "turnins")) do keys[#keys + 1] = key end
    end
    return keys
  end

  for _, node in ipairs(nodes) do
    local source = sourceByKey[node.routeKey]
    for _, key in ipairs(source.requiredStopKeys or {}) do
      addEdge(key, node.routeKey, "requiredStopKeys")
    end
    for _, key in ipairs(source.pairedRequiredStopKeys or {}) do
      addEdge(key, node.routeKey, "pairedRequiredStopKeys")
    end
  end
  for questID, actions in pairs(actionsByQuest) do
    local pickups = actions.pickups or {}
    local turnins = actions.turnins or {}
    local objectives = actions.objectives or {}
    for _, pickup in ipairs(pickups) do
      for _, turnin in ipairs(turnins) do
        addEdge(pickup.node.routeKey, turnin.node.routeKey, "quest lifecycle")
      end
      for _, objective in ipairs(objectives) do
        if not objective.stop.preQuestCollectible then
          addEdge(pickup.node.routeKey, objective.node.routeKey, "quest objective")
        end
      end
    end
    for _, objective in ipairs(objectives) do
      for _, turnin in ipairs(turnins) do
        addEdge(objective.node.routeKey, turnin.node.routeKey, "objective before turn-in")
      end
    end

    local targets = {}
    for _, pickup in ipairs(pickups) do targets[#targets + 1] = pickup end
    for _, action in ipairs(actions.all or {}) do
      if tonumber(action.source.goalAvailabilityQuestID) == questID
        and action.stop.kind ~= "availableQuest" then
        targets[#targets + 1] = action
      end
    end
    if #targets > 0 then
      local fields = {
        "preQuestSingle", "preQuestGroup", "parentQuest",
        "availableStartingWith",
      }
      local quest = record(questID, fields)
      local single = type(quest[1]) == "table" and quest[1] or {}
      local group = type(quest[2]) == "table" and quest[2] or {}
      local prerequisiteIDsForQuest = {}
      local prerequisiteGroup = #single > 0 and single or group
      for _, rawID in ipairs(prerequisiteGroup) do
        local id = math.abs(tonumber(rawID) or 0)
        if id > 0 then prerequisiteIDsForQuest[#prerequisiteIDsForQuest + 1] = id end
      end
      for _, target in ipairs(targets) do
        if #prerequisiteGroup > 0 then
          local candidates = prerequisiteTurnins(prerequisiteGroup, #single == 0)
          addAny(candidates, target.node.routeKey,
            #single > 0 and "preQuestSingle" or "preQuestGroup")
        end
        local parentQuestID = tonumber(quest[3])
        if parentQuestID and parentQuestID > 0 then
          for _, parentKey in ipairs(actionKeys(parentQuestID, "pickups")) do
            addEdge(parentKey, target.node.routeKey, "parentQuest")
          end
        end
        local startingQuestID = tonumber(quest[4])
        if startingQuestID and startingQuestID > 0 then
          local startingKeys = actionKeys(startingQuestID, "pickups")
          if #startingKeys > 0 then
            for _, startingKey in ipairs(startingKeys) do
              addEdge(startingKey, target.node.routeKey, "availableStartingWith")
            end
          end
        end
        local chainKeys = prerequisiteKeysFromQuestIDs(chainPredecessors[questID])
        if #chainKeys > 0 then
          addAny(chainKeys, target.node.routeKey, "nextQuestInChain")
        end
        target.node.prerequisiteQuestIDs = prerequisiteIDsForQuest
      end
    end
  end

  local function travelSeconds(fromPoint, toPoint, fromKey, toKey)
    local seconds = wrappedTravel(fromPoint, toPoint)
    if type(seconds) ~= "number" or seconds < 0
      or seconds ~= seconds or seconds == math.huge then
      error("The travel model returned an invalid cost for "
        .. tostring(fromKey) .. " -> " .. tostring(toKey) .. ".", 0)
    end
    return seconds
  end
  local points = { origin }
  for _, node in ipairs(nodes) do points[#points + 1] = node.point end
  local matrix = {}
  for fromIndex, fromPoint in ipairs(points) do
    matrix[fromIndex] = {}
    for toIndex, toPoint in ipairs(points) do
      matrix[fromIndex][toIndex] = fromIndex == toIndex and 0
        or travelSeconds(fromPoint, toPoint,
          fromIndex == 1 and "start" or nodes[fromIndex - 1].routeKey,
          toIndex == 1 and "start" or nodes[toIndex - 1].routeKey)
    end
    matrix[fromIndex][#points + 1] = 0
  end
  matrix[#points + 1] = {}
  for index = 1, #points + 1 do matrix[#points + 1][index] = 0 end

  local JsonOutput = require("offline.json_output")
  local output, openError = io.open(ortoolsExportPath, "w")
  if not output then
    error("Could not open the OR-Tools export file: " .. tostring(openError), 0)
  end
  local encoded, encodeError = pcall(JsonOutput.EncodeTo, {
    format = "TDT-DEADMINES-ORTOOLS-V2",
    createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    scenario = {
      level = player.level,
      startZone = origin.zone,
      startDescription = "Level 60 at the resolved Deadmines entrance",
      startPoint = plainPoint(origin),
    },
    origin = plainPoint(origin),
    questLogCapacity = ToDo.ActionState.MAX_QUEST_LOG_SIZE,
    questIDs = allowedQuestIDs,
    nodes = nodes,
    travelSeconds = matrix,
    precedence = precedence,
    precedenceAny = precedenceAny,
    limitations = {
      "The task pool is the QuestieDB-backed candidate set collected before Lua route search.",
      "One location is selected per task from the scenario start; other location alternatives are fixed out.",
      "The travel objective uses the exported offline travel model, including its dungeon-entry cost.",
      "Quest-log capacity and inventory requirements are omitted except objective credit for pre-quest collectables.",
    },
  }, output)
  output:close()
  if not encoded then
    error("Could not encode the OR-Tools export: " .. tostring(encodeError), 0)
  end
  inputCounts = { route = #route, potential = #potentialStops, exported = #nodes }
  local fixedOrigin = plainPoint(origin) or {}
  fixedOrigin._routeMatrixIndex = 0
  return {
    data = {
      nodes = nodes,
      points = points,
      travelSeconds = matrix,
      precedence = precedence,
      precedenceAny = precedenceAny,
    },
    stops = fixedStops,
    origin = fixedOrigin,
  }
end

ToDo.GoalPlanner.SearchRoute = function(route, plan, player, origin, travel, options)
  local restrictedAvailability = ToDo.QuestAvailability.FromPorts({
    enforceQuestChainOrder = true,
  }):EvaluateQuestIDs(player, allowedQuestIDs)
  options = options or {}
  local filteredRoute = filterStops(route)
  local filteredOptions = {}
  for key, value in pairs(options) do filteredOptions[key] = value end
  filteredOptions.potentialStops = filterStops(options.potentialStops)
  filteredOptions.initialAvailability = restrictedAvailability
  local function wrapDiscovery(discover)
    return function(state, ...)
      local stops, availability, reason, warning = discover(state, ...)
      return filterStops(stops), availability, reason, warning
    end
  end
  if type(options.discoverStops) == "function" then
    filteredOptions.discoverStops = wrapDiscovery(options.discoverStops)
  end
  if type(options.createDiscoverStops) == "function" then
    local createDiscoverStops = options.createDiscoverStops
    filteredOptions.createDiscoverStops = function()
      return wrapDiscovery(createDiscoverStops())
    end
  end
  if ortoolsExportPath then
    inputCounts = { route = #filteredRoute, potential = #filteredOptions.potentialStops }
    staticBnbProblem = exportORToolsInput(
      filteredRoute, filteredOptions.potentialStops, origin, travel, player, filteredOptions)
    if runLuaBnb then
      local matrix = staticBnbProblem.data.travelSeconds
      local fixedRouteKeys = {}
      local fixedStopByKey = {}
      for index, stop in ipairs(staticBnbProblem.stops) do
        local routeKey = stop.routeKey
        fixedRouteKeys[routeKey] = true
        fixedStopByKey[routeKey] = stop
      end
      local function matrixIndex(point)
        if type(point) ~= "table" then return nil end
        local markedIndex = tonumber(point._routeMatrixIndex)
        if markedIndex ~= nil then return markedIndex end
        for index, known in ipairs(staticBnbProblem.data.points) do
          if point.c == known.c and point.x == known.x and point.y == known.y
            and point.dungeonRegionKey == known.dungeonRegionKey then
            return index - 1
          end
        end
        return nil
      end
      local function staticTravel(from, to)
        local fromIndex = matrixIndex(from)
        local toIndex = matrixIndex(to)
        if not fromIndex or not toIndex then
          local function describe(point)
            if type(point) ~= "table" then return tostring(point) end
            return table.concat({
              tostring(point.c), tostring(point.x), tostring(point.y),
              tostring(point.dungeonRegionKey), tostring(point._routeMatrixIndex),
            }, ",")
          end
          error("Static benchmark received a point outside the exported matrix: "
            .. describe(from) .. " -> " .. describe(to) .. ".\n"
            .. debug.traceback(), 0)
        end
        local seconds = matrix[fromIndex + 1] and matrix[fromIndex + 1][toIndex + 1]
        if type(seconds) ~= "number" then
          error("Static benchmark matrix has no cost for "
            .. fromIndex .. " -> " .. toIndex .. ".", 0)
        end
        return seconds
      end
      local bnbOptions = {}
      for key, value in pairs(filteredOptions) do bnbOptions[key] = value end
      bnbOptions.potentialStops = {}
      bnbOptions.requireAllTasks = true
      bnbOptions.taskTimeWeight = 0
      bnbOptions.objectiveLocationPolicy = "dynamic"
      bnbOptions.firstSolutionOnly = false
      bnbOptions.searchOrder = "nearest"
      bnbOptions.seedWithGreedy = false
      bnbOptions.maxExpansions = expansionBudget
      bnbOptions.closestStopPoint = nil
      bnbOptions.closestStopPointForState = nil
      bnbOptions.travelTimeForState = staticTravel
      local function restrictDiscovery(discover)
        if type(discover) ~= "function" then return nil end
        return function(state, ...)
          local stops, availability, reason, warning = discover(state, ...)
          local restricted = {}
          for _, stop in ipairs(stops or {}) do
            if fixedRouteKeys[stop.routeKey] then
              restricted[#restricted + 1] = fixedStopByKey[stop.routeKey]
            end
          end
          return restricted, availability, reason, warning
        end
      end
      bnbOptions.discoverStops = restrictDiscovery(filteredOptions.discoverStops)
      bnbOptions.createDiscoverStops = nil
      if bnbOptions.discoverStops == nil then
        bnbOptions.createDiscoverStops =
          restrictDiscovery(filteredOptions.createDiscoverStops
            and filteredOptions.createDiscoverStops())
      end
      local originalWrap = ToDo.DungeonTravel.Wrap
      local originalQuestLimit = ToDo.ActionState.MAX_QUEST_LOG_SIZE
      local originalApplyStop = ToDo.GoalActionModel.ApplyStop
      local searchEnvironment = getfenv(previousSearch)
      local originalEnvironmentFirstOnly =
        rawget(searchEnvironment, "ROUTE_FIRST_SOLUTION_ONLY")
      local originalFirstSolutionOnly = rawget(_G, "ROUTE_FIRST_SOLUTION_ONLY")
      local staticTravelWrapper = function(callback) return callback end
      ToDo.DungeonTravel.Wrap = staticTravelWrapper
      ToDo.ActionState.MAX_QUEST_LOG_SIZE = 10000
      rawset(searchEnvironment, "ROUTE_FIRST_SOLUTION_ONLY", false)
      rawset(_G, "ROUTE_FIRST_SOLUTION_ONLY", false)
      local searchStartedAt = os.clock()
      if luaBnbSeconds then
        bnbOptions.maxExpansions = nil
        bnbOptions.shouldCancel = function()
          return os.clock() - searchStartedAt >= luaBnbSeconds
        end
      end
      ToDo.GoalActionModel.ApplyStop = function(...)
        local state, xpState, reward, reason = originalApplyStop(...)
        if not state and reason then
          local stop = select(2, ...)
          reason = tostring(reason) .. " ["
            .. tostring(stop and stop.routeKey or "unknown action") .. "]"
        end
        return state, xpState, reward, reason
      end
      local result, info, failure = previousSearch(
        staticBnbProblem.stops, plan, player, staticBnbProblem.origin,
        staticTravel, bnbOptions)
      ToDo.DungeonTravel.Wrap = originalWrap
      ToDo.ActionState.MAX_QUEST_LOG_SIZE = originalQuestLimit
      ToDo.GoalActionModel.ApplyStop = originalApplyStop
      rawset(searchEnvironment, "ROUTE_FIRST_SOLUTION_ONLY",
        originalEnvironmentFirstOnly)
      rawset(_G, "ROUTE_FIRST_SOLUTION_ONLY", originalFirstSolutionOnly)
      staticBnbResult = { route = result, info = info, failure = failure }
    end
    error(ORTOOLS_EXPORT_SENTINEL, 0)
  end
  inputCounts = {
    route = #filteredRoute,
    potential = #filteredOptions.potentialStops,
  }
  local previousSolution = filteredOptions.onSolution
  filteredOptions.onSolution = function(result, info)
    firstSolution = firstSolution or { route = result, info = info }
    if previousSolution then return previousSolution(result, info) end
  end
  local previousPartial = filteredOptions.onPartialSolution
  filteredOptions.partialEveryDepth = 1
  filteredOptions.onPartialSolution = function(result, info)
    if not deepestPartial or #result > #deepestPartial.route then
      deepestPartial = { route = result, info = info }
    end
    if previousPartial then return previousPartial(result, info) end
  end
  local previousDeadEnd = filteredOptions.onDeadEnd
  filteredOptions.onDeadEnd = function(info)
    finalInfo = info
    if previousDeadEnd then previousDeadEnd(info) end
  end
  local result, info, failure = previousSearch(
    filteredRoute, plan, player, origin, travel, filteredOptions)
  if result then bestSolution = { route = result, info = info } end
  finalInfo = finalInfo or info
  finalError = failure
  return result, info, failure
end

local searchOptions = {
  firstSolutionOnly = not optimalSearch,
  readyQuestDelayPenaltyWeight = 0,
  searchAlgorithm = "depthFirst",
  searchOrder = "nearest",
  seedWithGreedy = false,
  settings = settings,
}
if expansionBudget then searchOptions.maxExpansions = expansionBudget end
local ok, snapshot = pcall(runtime.build_plan, runtime, scenarioExport, searchOptions)
ToDo.GoalPlanner.SearchRoute = previousSearch
if ortoolsExportPath then
  if ok or not tostring(snapshot):find(ORTOOLS_EXPORT_SENTINEL, 1, true) then
    error("Could not export the QuestieDB candidate set: " .. tostring(snapshot), 0)
  end
  io.write(string.format(
    "QuestieDB candidate export written to %s (%d initial + %d conditional "
      .. "source tasks; %d route actions).\n",
    ortoolsExportPath, inputCounts.route, inputCounts.potential, inputCounts.exported))
  if runLuaBnb then
    local JsonOutput = require("offline.json_output")
    local outputPath = ortoolsExportPath .. ".lua-bnb.json"
    local output, openError = io.open(outputPath, "w")
    if not output then
      error("Could not open the Lua BnB route report: " .. tostring(openError), 0)
    end
    local data = staticBnbProblem.data
    local result = staticBnbResult
    local route = result and result.route
    local info = result and result.info or {}
    local report = {
      schemaVersion = 1,
      profile = "deadmines-lua-bnb-static-v1",
      status = route and "done" or "failed",
      progress = route and (info.exact == true
        and "Lua GoalPlanner completed; optimality proven."
        or "Lua GoalPlanner completed; optimality not proven.")
        or ("Lua GoalPlanner did not find a complete route: "
          .. tostring(result and result.failure or info.status or "unknown")),
      startedAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      updatedAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      assumptions = {
        startLocation = "Level 60 at the resolved Deadmines entrance",
        candidateActions = #data.nodes,
        travelModel = "Frozen QuestieDB/MapWise travel matrix including dungeon-entry cost",
        taskLocations = "One exported location selected per action",
        objective = "Minimize frozen-matrix travel time; task durations are not optimized",
        searchTimeLimitSeconds = luaBnbSeconds,
        limitations = {
          "Uses GoalPlanner BnB with the exported action set, locations, and travel matrix.",
          "Quest-log capacity and inventory requirements are disabled except pre-quest collectible objective credit.",
          "The route is verified against the exported prerequisite constraints.",
        },
      },
    }
    if route then
      local keyToNode, positions = {}, {}
      for index, node in ipairs(data.nodes) do
        keyToNode[node.routeKey] = { node = node, index = index }
      end
      local routeKeys, steps = {}, {}
      local previousIndex = 0
      local travelSeconds, taskSeconds = 0, 0
      for index, stop in ipairs(route) do
        local key = stop.routeKey
        local fixed = keyToNode[key]
        if not fixed then
          output:close()
          error("Lua BnB returned an action outside the exported set: "
            .. tostring(key), 0)
        end
        if positions[key] then
          output:close()
          error("Lua BnB returned a duplicate action: " .. tostring(key), 0)
        end
        positions[key] = index
        routeKeys[#routeKeys + 1] = key
        local matrixIndex = fixed.index
        local leg = data.travelSeconds[previousIndex + 1][matrixIndex + 1]
        local node = fixed.node
        travelSeconds = travelSeconds + leg
        taskSeconds = taskSeconds + node.serviceSeconds
        steps[#steps + 1] = {
          routeKey = key,
          task = node.task,
          questTitle = node.questTitle,
          objectiveText = node.objectiveText,
          targetName = node.targetName,
          kind = node.kind,
          questID = node.questID,
          questLevel = node.questLevel,
          points = { node.point },
          point = node.point,
          estimatedTravelSeconds = leg,
          estimatedTaskSeconds = node.serviceSeconds,
          estimatedTotalSeconds = leg + node.serviceSeconds,
          prerequisiteQuestIDs = node.prerequisiteQuestIDs,
        }
        previousIndex = matrixIndex
      end
      if #route ~= #data.nodes then
        output:close()
        error(string.format("Lua BnB returned %d of %d required actions.",
          #route, #data.nodes), 0)
      end
      for _, edge in ipairs(data.precedence) do
        if not positions[edge.before] or not positions[edge.after]
          or positions[edge.before] >= positions[edge.after] then
          output:close()
          error("Lua BnB route violates prerequisite "
            .. edge.before .. " -> " .. edge.after .. ".", 0)
        end
      end
      for _, group in ipairs(data.precedenceAny) do
        local satisfied = false
        for _, key in ipairs(group.before) do
          if positions[key] and positions[key] < positions[group.after] then
            satisfied = true
            break
          end
        end
        if not satisfied then
          output:close()
          error("Lua BnB route violates alternative prerequisite for "
            .. group.after .. ".", 0)
        end
      end
      report.best = {
        costSeconds = travelSeconds,
        estimatedTravelSeconds = travelSeconds,
        estimatedTaskSeconds = taskSeconds,
        estimatedTotalSeconds = travelSeconds + taskSeconds,
        stopCount = #steps,
        expandedStates = info.expandedStates,
        exact = info.exact == true,
        solverStatus = info.status,
        firstSolutionOnly = info.firstSolutionOnly == true,
        depthLimitReached = info.depthLimitReached == true,
        unestimatedCandidateCount = info.unestimatedCandidateCount,
        minimumImprovementSeconds = info.minimumImprovementSeconds,
        searchTimeLimitSeconds = luaBnbSeconds,
        solverElapsedSeconds = info.searchElapsedSeconds
          or info.searchTiming and info.searchTiming.elapsedSeconds or nil,
        routeKeys = routeKeys,
        steps = steps,
      }
    end
    local encoded, encodeError = pcall(JsonOutput.EncodeTo, report, output)
    output:close()
    if not encoded then
      error("Could not encode the Lua BnB route report: "
        .. tostring(encodeError), 0)
    end
    io.write(string.format("Static GoalPlanner BnB report written to %s.\n", outputPath))
    if report.best then
      io.write(string.format(
        "Lua BnB status: %s; actions: %d; travel: %.1f seconds; "
          .. "optimality proven: %s; expansions: %s; search time: %.3f seconds\n",
        tostring(report.best.solverStatus or "unknown"),
        report.best.stopCount,
        report.best.estimatedTravelSeconds,
        tostring(report.best.exact),
        tostring(report.best.expandedStates or "?"),
        tonumber(report.best.solverElapsedSeconds) or -1))
    else
      io.write(report.progress, "\n")
    end
  end
  return
end
if not ok and not finalInfo then
  error("Deadmines first-solution audit failed: " .. tostring(snapshot), 0)
end
local routeResult = (optimalSearch and bestSolution) or firstSolution or deepestPartial
if not routeResult then
  io.write("No complete route or partial route was produced.\n")
  io.write("Planner: ", tostring(finalError or snapshot), "\n")
  return
end
local route = routeResult.route
local entries, previousRegion = 0, nil
local includedIDs = {}
for index, stop in ipairs(route) do
  local questID = stopQuestID(stop)
  if questID then includedIDs[questID] = true end
  local point = stop.point or {}
  local region = point.dungeonRegionKey
  if region == REGION_KEY and (previousRegion ~= REGION_KEY or stop.hearthstoneBefore) then
    entries = entries + 1
  end
  local location = region == REGION_KEY and "DEADMINES"
    or (point.zone or stop.zone or "unknown location")
  io.write(string.format(
    "%02d | %-30s | quest %-5s | %-12s | %-24s | %-28s | %s\n",
    index, tostring(stop.routeKey or "-"), tostring(questID or "-"),
    tostring(stop.kind or "-"), tostring(region or "-"), tostring(location),
    tostring(stop.title or stop.questTitle or stop.objectiveText or "-")))
  previousRegion = region
end

local missing = {}
for _, questID in ipairs(QUEST_IDS) do
  if not includedIDs[questID] then missing[#missing + 1] = questID end
end
local info = routeResult.info or finalInfo or {}
if optimalSearch and bestSolution and firstSolution then
  local firstInfo = firstSolution.info or {}
  local bestInfo = bestSolution.info or {}
  local firstCost = tonumber(firstInfo.bestEstimatedSeconds
    or firstInfo.estimatedSeconds)
  local bestCost = tonumber(bestInfo.bestEstimatedSeconds
    or bestInfo.estimatedSeconds)
  local divergence
  for index = 1, math.max(#firstSolution.route, #bestSolution.route) do
    local firstStop = firstSolution.route[index]
    local bestStop = bestSolution.route[index]
    if not firstStop or not bestStop or firstStop.routeKey ~= bestStop.routeKey then
      divergence = index
      break
    end
  end
  io.write(string.format(
    "Comparison: first route %.1f seconds; best route %.1f seconds; "
      .. "saved %.1f seconds; first divergence at action %s\n",
    firstCost or -1, bestCost or -1, (firstCost and bestCost)
      and firstCost - bestCost or -1, tostring(divergence or "none")))
end
io.write(string.format(
  "Scenario: level 60 at Deadmines entrance (%s, %.1f, %.1f); no active or completed quests\n",
  tostring(entrance.zone), entrance.x, entrance.y))
local prerequisiteList = {}
for questID in pairs(prerequisiteIDs) do
  prerequisiteList[#prerequisiteList + 1] = questID
end
table.sort(prerequisiteList)
io.write("Allowed prerequisite quest IDs: ",
  #prerequisiteList == 0 and "none" or table.concat(prerequisiteList, ","), "\n")
local routeLabel = optimalSearch and (info.exact == true
  and "proven optimal route" or "best route found")
  or firstSolution and "first complete route" or "deepest partial route"
io.write(string.format(
  "Candidate set: %d initial stops + %d conditional stops; %s: %d actions, "
    .. "%.1f seconds, %d Deadmines entries; missing quest IDs: %s; expansions: %s\n",
  inputCounts and inputCounts.route or 0,
  inputCounts and inputCounts.potential or 0,
  routeLabel,
  #route, tonumber(info.bestEstimatedSeconds) or -1, entries,
  #missing == 0 and "none" or table.concat(missing, ","),
  tostring(info.expandedStates or "?")))
if firstSolution then
  if optimalSearch and info.exact == true then
    io.write("Search status: optimal route proven within the restricted candidate set.\n")
  elseif optimalSearch then
    io.write("Search status: best route found, but optimality was not proven (",
      tostring(info.status or "unknown"), ").\n")
  else
    io.write("Search status: first solution found.\n")
  end
else
  io.write("Search status: no complete route found.\n")
  io.write("Planner: ", tostring(finalError or snapshot), "\n")
end
if optimalSearch and info.exact ~= true then
  error("Optimality was not proven: " .. tostring(finalError or info.status), 0)
end
