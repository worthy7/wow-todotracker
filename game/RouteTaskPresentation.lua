local _, ToDo = ...
ToDo = ToDo or {}

local RouteTaskPresentation = {}
ToDo.RouteTaskPresentation = RouteTaskPresentation

local function Number(value)
  return type(value) == "number" and value - value == 0
end

RouteTaskPresentation.TaskEstimateDescription = function(step)
  if type(step) ~= "table" then return "Estimated time unavailable; XP estimate unavailable." end
  local timeDescription = "Estimated time unavailable"
  local travelSeconds = ToDo.TaskListEstimates.GetCurrent(
    step, "estimatedTravelSeconds")
  local activitySeconds = ToDo.TaskListEstimates.GetCurrent(
    step, "estimatedTaskSeconds")
  local totalSeconds = ToDo.TaskListEstimates.GetCurrent(
    step, "estimatedTotalSeconds")
  if Number(travelSeconds) and travelSeconds >= 0
    and Number(activitySeconds) and activitySeconds >= 0
    and Number(totalSeconds) and totalSeconds >= 0 then
    timeDescription = string.format(
      "Estimated time: %.1f min total (%.1f min travel + %.1f min activity)",
      totalSeconds / 60, travelSeconds / 60, activitySeconds / 60)
  end
  local xpDescription = Number(step.projectedXP) and step.projectedXP >= 0
    and string.format("estimated XP: %d", math.floor(step.projectedXP + 0.5))
    or "XP estimate unavailable"
  return timeDescription .. "; " .. xpDescription .. "."
end
RouteTaskPresentation.TaskObjectiveLabels = function(step, location)
  if type(step) ~= "table" then return "Planner task", "Complete task" end
  local taskText
  if step.kind == "unknownSource" then
    taskText = step.objectiveText or "Unknown source"
  elseif step.kind == "availableQuest" then
    taskText = "Pick up quest"
  elseif step.kind == "turnin" then
    taskText = step.handInOnly and "Hand in quest (no pickup needed)" or "Hand in quest"
  elseif step.kind == "flightPath" then
    taskText = step.objectiveText or "Discover flight path"
  elseif step.kind == "objective" then
    taskText = step.taskListUnmapped and "Unmapped quest objective"
      or step.objectiveText or step.targetName or "Complete objective"
  else
    taskText = step.objectiveText or step.title or step.name or "Complete task"
  end
  taskText = tostring(taskText)
  local details = {}
  local progressText = type(step.progressText) == "string"
    and step.progressText ~= "" and step.progressText or nil
  local itemID = step.kind == "objective" and tonumber(step.objectiveItemID)
  local bankCount = 0
  if Number(itemID) and itemID > 0 and type(ToDo.BankItemCount) == "function" then
    local count = ToDo.BankItemCount(itemID)
    bankCount = tonumber(count) or 0
  end
  local bankText = bankCount > 0
    and string.format("[%d in bank]", math.floor(bankCount)) or nil
  if progressText and not taskText:find(progressText, 1, true) then
    details[#details + 1] = progressText
      .. (bankText and (" " .. bankText) or "")
  elseif bankText then
    details[#details + 1] = bankText
  end
  if step.recipeUseLocked or step.preQuestCollectible ~= true
    and (step.futureTurnIn or step.futureUntilAccepted
      or (step.futureQuestStage and step.kind ~= "dungeonEntry")) then
    taskText = "Future: " .. taskText
  end
  if step.assumedQuestHandIn == true then
    details[#details + 1] =
      "Unmapped source; route location assumed at quest hand-in"
  end
  if type(location) == "string" and location ~= "" then
    details[#details + 1] = location
  end
  if step.taskListUnmapped == true then
    details[#details + 1] = "Not routeable; hover for details."
  end
  return taskText, table.concat(details, " · ")
end

RouteTaskPresentation.QuestTitle = function(step)
  if type(step) ~= "table" then return "Planner task" end
  local questID = tonumber(step.questID)
  local questLevel = tonumber(step.questLevel)
  local questTitle = step.questTitle
  if step.kind == "unknownSource" then
    questTitle = step.title or "Unknown source"
  elseif type(questTitle) ~= "string" or questTitle == "" then
    questTitle = questID and ("Quest #" .. tostring(questID))
      or step.title or step.name or "Planner task"
  end
  questTitle = tostring(questTitle)
  local levelPrefix
  if step.questLevelUnknown == true and not Number(questLevel) then
    levelPrefix = "[?] "
  elseif Number(questLevel) and questLevel > 0
    and questLevel == math.floor(questLevel) then
    local suffix = step.isEliteQuest == true and "+"
      or step.isDungeonQuest == true and "D"
      or ""
    levelPrefix = "[" .. tostring(questLevel) .. suffix .. "] "
  end
  local timedExpiresAt = tonumber(step.timedQuestExpiresAt)
  if timedExpiresAt then
    local secondsLeft = math.max(0,
      math.floor((timedExpiresAt - ToDo.Ports.NowMilliseconds()) / 1000))
    questTitle = string.format("TIMED ~%d:%02d left · %s",
      math.floor(secondsLeft / 60), secondsLeft % 60, questTitle)
  end
  if levelPrefix then questTitle = levelPrefix .. questTitle end
  return questTitle
end

local MAX_QUEST_CHAIN_STEPS = 100
local questChainProvider
local questChainSummaries = {}
local questObjectiveZoneCache = {}
local indexedTaskListSource
local indexedTaskListSourceCount
local indexedTaskListFirstTask
local indexedTaskListLastTask
local indexedTaskListObjectiveTasks = {}

local function validQuestID(value)
  local questID = tonumber(value)
  return Number(questID) and questID > 0 and questID == math.floor(questID)
    and questID or nil
end

local function resetQuestChainCache(provider)
  if questChainProvider == provider then return end
  questChainProvider = provider
  questChainSummaries = {}
  questObjectiveZoneCache = {}
end

local function getQuestChainProvider()
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) ~= "table"
    or type(catalog.GetQuestAvailabilityProvider) ~= "function" then
    return nil, "The Questie quest catalog is unavailable."
  end
  local ok, provider = pcall(catalog.GetQuestAvailabilityProvider)
  if not ok then
    return nil, "Could not load Questie chain data: " .. tostring(provider)
  end
  if type(provider) ~= "table" or type(provider.GetQuest) ~= "function" then
    return nil, "The Questie quest catalog is incomplete."
  end
  return provider
end

local function readQuestRecord(provider, questID)
  local ok, record = pcall(provider.GetQuest, provider, questID)
  if not ok then return nil, tostring(record) end
  return type(record) == "table" and record or nil
end

local function collectQuestIDs(values)
  local ids, seenIDs, seenTables = {}, {}, {}
  local pending = { values }
  while #pending > 0 do
    local value = table.remove(pending)
    if type(value) == "table" then
      if not seenTables[value] then
        seenTables[value] = true
        for _, nested in pairs(value) do pending[#pending + 1] = nested end
      end
    else
      local questID = validQuestID(value)
      if questID and not seenIDs[questID] then
        seenIDs[questID] = true
        ids[#ids + 1] = questID
      end
    end
  end
  table.sort(ids)
  return ids
end

local function linkedQuestPredecessors(provider, questID, record)
  local index = provider.chainPredecessors
  local rawIDs = type(index) == "table"
    and (index[questID] or index[tostring(questID)])
  local candidates
  if type(rawIDs) == "table" then
    candidates = collectQuestIDs(rawIDs)
  else
    local rawPrerequisites = {}
    for _, field in ipairs({ "preQuestSingle", "preQuestGroup", "parentQuest" }) do
      rawPrerequisites[#rawPrerequisites + 1] = record[field]
    end
    candidates = collectQuestIDs(rawPrerequisites)
  end

  local predecessors = {}
  for _, candidateID in ipairs(candidates) do
    local previous, readError = readQuestRecord(provider, candidateID)
    if readError then return nil, readError end
    if validQuestID(previous and previous.nextQuestInChain) == questID then
      predecessors[#predecessors + 1] = candidateID
    end
  end
  return predecessors
end

local function buildQuestChainSummary(provider, questID)
  local cached = questChainSummaries[questID]
  if cached then return cached end

  local currentRecord = readQuestRecord(provider, questID)
  if not currentRecord then
    cached = { unavailable = true }
    questChainSummaries[questID] = cached
    return cached
  end

  local ancestors, seen = { questID }, { [questID] = true }
  local cursorID = questID
  local foundRoot = false
  for _ = 1, MAX_QUEST_CHAIN_STEPS do
    local record = readQuestRecord(provider, cursorID)
    if not record then
      cached = { unavailable = true }
      questChainSummaries[questID] = cached
      return cached
    end
    local predecessors = linkedQuestPredecessors(provider, cursorID, record)
    if not predecessors then
      cached = { unavailable = true }
      questChainSummaries[questID] = cached
      return cached
    end
    if #predecessors > 1 then
      cached = { ambiguous = true }
      questChainSummaries[questID] = cached
      return cached
    end
    local predecessorID = predecessors[1]
    if not predecessorID then
      foundRoot = true
      break
    end
    if seen[predecessorID] then
      cached = { unavailable = true }
      questChainSummaries[questID] = cached
      return cached
    end
    ancestors[#ancestors + 1] = predecessorID
    seen[predecessorID] = true
    cursorID = predecessorID
  end
  if not foundRoot then
    cached = { unavailable = true }
    questChainSummaries[questID] = cached
    return cached
  end

  local chain = {}
  for index = #ancestors, 1, -1 do
    chain[#chain + 1] = ancestors[index]
  end
  local currentIndex = #chain
  cursorID = questID
  local complete = false
  local missingNextID
  for _ = 1, MAX_QUEST_CHAIN_STEPS do
    local record = readQuestRecord(provider, cursorID)
    if not record then
      cached = { unavailable = true }
      questChainSummaries[questID] = cached
      return cached
    end
    local nextID = validQuestID(record.nextQuestInChain)
    if not nextID then
      complete = true
      break
    end
    if seen[nextID] then
      cached = { unavailable = true }
      questChainSummaries[questID] = cached
      return cached
    end
    local nextRecord = readQuestRecord(provider, nextID)
    if not nextRecord then
      missingNextID = nextID
      break
    end
    chain[#chain + 1] = nextID
    seen[nextID] = true
    cursorID = nextID
  end

  cached = {
    index = currentIndex,
    length = complete and #chain or nil,
    complete = complete,
    nextQuestID = chain[currentIndex + 1] or missingNextID,
  }
  questChainSummaries[questID] = cached
  return cached
end

local function taskZones(task, field)
  if type(task) ~= "table" then return {} end
  local routeInputs = ToDo.RouteInputs
  if type(routeInputs) ~= "table" or type(routeInputs.GetTaskZones) ~= "function" then
    return {}
  end
  local zoneTask = {
    dungeonRegion = task.dungeonRegion,
    dungeonRegionKey = task.dungeonRegionKey,
    dungeonName = task.dungeonName,
    locationRegionID = task.locationRegionID,
  }
  zoneTask[field] = task[field]
  local routeAnalysis = ToDo.RouteAnalysis
  local taskZoneName = type(routeAnalysis) == "table"
    and routeAnalysis.TaskZoneName or nil
  return routeInputs.GetTaskZones(zoneTask, taskZoneName)
end

local function addZoneNames(target, seen, task, field)
  for _, zoneName in pairs(taskZones(task, field)) do
    if type(zoneName) == "string" and zoneName ~= "" and not tonumber(zoneName)
      and not seen[zoneName] then
      seen[zoneName] = true
      target[#target + 1] = zoneName
    end
  end
end

local function sortedZoneNames(names)
  table.sort(names, function(first, second)
    return first:lower() < second:lower()
  end)
  return names
end

local function nextQuestObjectiveZones(nextQuestID, objectiveTasksByQuestID)
  local names, seen = {}, {}
  for _, task in ipairs(objectiveTasksByQuestID[nextQuestID] or {}) do
    for _, field in ipairs({ "routeCandidates", "points", "point" }) do
      addZoneNames(names, seen, task, field)
    end
  end
  if #names > 0 then return sortedZoneNames(names) end

  local cached = questObjectiveZoneCache[nextQuestID]
  if cached ~= nil then
    local copy = {}
    if cached ~= false then
      for index, zoneName in ipairs(cached) do copy[index] = zoneName end
    end
    return copy
  end
  local catalog = ToDo.MasterDataCatalog
  if type(catalog) ~= "table" or type(catalog.GetQuestTaskData) ~= "function" then
    return {}
  end

  local ok, plan = pcall(catalog.GetQuestTaskData, nextQuestID)
  if not ok or type(plan) ~= "table" then return {} end
  for _, goal in ipairs(type(plan.goals) == "table" and plan.goals or {}) do
    addZoneNames(names, seen, goal, "points")
  end
  sortedZoneNames(names)
  questObjectiveZoneCache[nextQuestID] = #names > 0 and names or false
  return names
end

local function taskListObjectiveTasks()
  local sourceTasks = ToDo._taskListSourceTasks
  if type(sourceTasks) ~= "table" then sourceTasks = nil end
  local sourceCount = sourceTasks and #sourceTasks or 0
  local firstTask = sourceCount > 0 and sourceTasks[1] or nil
  local lastTask = sourceCount > 0 and sourceTasks[sourceCount] or nil
  if sourceTasks == indexedTaskListSource
    and sourceCount == indexedTaskListSourceCount
    and firstTask == indexedTaskListFirstTask
    and lastTask == indexedTaskListLastTask then
    return indexedTaskListObjectiveTasks
  end

  indexedTaskListSource = sourceTasks
  indexedTaskListSourceCount = sourceCount
  indexedTaskListFirstTask = firstTask
  indexedTaskListLastTask = lastTask
  indexedTaskListObjectiveTasks = {}
  for _, task in ipairs(sourceTasks or {}) do
    if type(task) == "table"
      and (task.kind == "objective" or task.kind == "dungeonEntry") then
      local questID = validQuestID(task.questID)
        or validQuestID(task.plannedForAvailableQuestID)
      if questID then
        local questTasks = indexedTaskListObjectiveTasks[questID]
        if not questTasks then
          questTasks = {}
          indexedTaskListObjectiveTasks[questID] = questTasks
        end
        questTasks[#questTasks + 1] = task
      end
    end
  end
  return indexedTaskListObjectiveTasks
end

function RouteTaskPresentation.GetQuestChainInfo(step, objectiveTasksByQuestID)
  if type(step) ~= "table" then return nil end
  local questID = validQuestID(step.questID)
    or validQuestID(step.plannedForAvailableQuestID)
  if not questID then return nil end

  local provider, providerError = getQuestChainProvider()
  if not provider then return nil, providerError end
  resetQuestChainCache(provider)

  local summary = buildQuestChainSummary(provider, questID)
  if summary.unavailable then return { unavailable = true } end
  if summary.ambiguous then return { ambiguous = true } end

  local objectiveTasks = type(objectiveTasksByQuestID) == "table"
    and objectiveTasksByQuestID or taskListObjectiveTasks()
  return {
    index = summary.index,
    length = summary.length,
    complete = summary.complete,
    nextQuestID = summary.nextQuestID,
    nextObjectiveZones = summary.nextQuestID
      and nextQuestObjectiveZones(summary.nextQuestID, objectiveTasks) or {},
  }
end

function RouteTaskPresentation.FormatQuestChainLabel(info)
  if type(info) ~= "table" then return nil end
  if info.unavailable then return "Chain unavailable" end
  if info.ambiguous then return "Chain path varies" end

  local progress = tostring(info.index) .. "/" .. (info.length and tostring(info.length) or "?")
  if info.nextQuestID then
    local zones = info.nextObjectiveZones or {}
    local destination = #zones > 0 and table.concat(zones, ", ")
      or "location unknown"
    return progress .. " · Next: " .. destination
  end
  if info.complete and info.length == 1 then return "1/1" end
  if info.complete then return progress .. " · Ends" end
  return progress .. " · Chain continues"
end

function RouteTaskPresentation.QuestChainLabel(step, objectiveTasksByQuestID)
  local info, err = RouteTaskPresentation.GetQuestChainInfo(
    step, objectiveTasksByQuestID)
  if not info then return nil, err end
  return RouteTaskPresentation.FormatQuestChainLabel(info)
end

function RouteTaskPresentation.AppendQuestChainLabel(title, questTitle, chainLabel)
  if type(title) ~= "string" or type(chainLabel) ~= "string" then return title end
  local prefix = ""
  for _, candidate in ipairs({ "Accept: ", "Turn in: " }) do
    if title:sub(1, #candidate) == candidate then
      prefix = candidate
      break
    end
  end
  local body = title:sub(#prefix + 1)
  if type(questTitle) == "string" and questTitle ~= ""
    and body:sub(1, #questTitle) == questTitle then
    return prefix .. questTitle .. " (" .. chainLabel .. ")"
      .. body:sub(#questTitle + 1)
  end
  if type(questTitle) == "string" and questTitle ~= "" then
    local start, finish = body:find(questTitle, 1, true)
    if start then
      return prefix .. body:sub(1, start - 1) .. questTitle .. " (" .. chainLabel .. ")"
        .. body:sub(finish + 1)
    end
    return prefix .. questTitle .. " (" .. chainLabel .. "): " .. body
  end
  return title .. " (" .. chainLabel .. ")"
end

RouteTaskPresentation.TaskLabels = function(step, location, includeQuestChain)
  if type(step) ~= "table" then return "Planner task", "Complete task" end
  local questTitle = RouteTaskPresentation.QuestTitle(step)
  if includeQuestChain == true then
    local chainLabel = RouteTaskPresentation.QuestChainLabel(step)
    if chainLabel then
      questTitle = RouteTaskPresentation.AppendQuestChainLabel(
        questTitle, step.questTitle or step.name, chainLabel)
    end
  end
  local taskText, detailText = RouteTaskPresentation.TaskObjectiveLabels(step, location)
  return questTitle, detailText ~= "" and (taskText .. " · " .. detailText) or taskText
end
RouteTaskPresentation.FormatRouteHeader = function(route, displayStepCount)
  route = type(route) == "table" and route or {}
  local heading = string.format("ROUTE TASKS (%d)",
    math.max(0, math.floor(tonumber(displayStepCount) or 0)))
  if route.routeBuildProvisional then
    if route.routeBuildPhase == "improvingPartial" then
      heading = heading .. " - IMPROVING PARTIAL ROUTE (GOAL NOT REACHED)"
    elseif route.routeBuildPhase == "firstSolution" then
      heading = heading .. " - NEAREST-FIRST DRAFT (SEARCHING FOR GOAL ROUTE)"
    elseif route.routeBuildPhase == "improving" then
      heading = heading .. " - FINDING A BETTER SOLUTION"
    else
      heading = heading .. (route.routeBuildGoalUnverified
        and " - NEAREST-FIRST DRAFT (GOALS NOT CHECKED)"
        or " - ROUTE ORDERING")
    end
  else
    local search = route.goalSearch
    if type(search) == "table"
      and (search.status == "partial" or search.partial == true) then
      heading = heading .. " - PARTIAL ROUTE (GOAL NOT REACHED)"
    elseif type(search) == "table"
      and (search.status == "optimalWithinCandidates" or search.status == "bestFound") then
      heading = heading .. " - BEST ROUTE"
      if search.exact then
        heading = heading .. " (OPTIMAL)"
      else
        heading = heading .. " (NOT PROVEN OPTIMAL)"
      end
    end
  end

  local estimates = {}
  local seconds = route.estimatedTravelSeconds
  if Number(seconds) and seconds >= 0 then
    seconds = math.floor(seconds)
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    local remainingSeconds = seconds % 60
    local duration
    if hours > 0 then
      duration = string.format("%dh %02dm", hours, minutes)
    else
      duration = string.format("%dm %02ds", minutes, remainingSeconds)
    end
    estimates[#estimates + 1] = "Estimated total travel: " .. duration
  end
  if Number(route.projectedRouteXP) and route.projectedRouteXP >= 0
    and Number(route.projectedPlayerLevelAfter) then
    estimates[#estimates + 1] = string.format("Projected path XP: %d",
      math.floor(route.projectedRouteXP + 0.5))
  elseif #route > 0 then
    estimates[#estimates + 1] = "Projected path XP unavailable"
  end
  return heading, #estimates > 0 and table.concat(estimates, " · ") or nil
end

local function SearchStopReason(search)
  if search.cancelled then return "you stopped the search" end
  if Number(search.timeBudgetMinutes) then
    return string.format("%d-min time limit", search.timeBudgetMinutes)
  end
  local reason = search.terminationReason
  if reason == "maxExpansions" and Number(search.maxExpansions) then
    return string.format("%d-state search limit", search.maxExpansions)
  end
  if reason == "maxQueuedStates" and Number(search.maxQueuedStates) then
    return string.format("%d-state queue limit", search.maxQueuedStates)
  end
  if (reason == "maxDepth" or search.depthLimitReached) and Number(search.maxDepth) then
    return string.format("%d-action depth limit", search.maxDepth)
  end
end

-- What the displayed route is and why its search stopped, for the window header.
RouteTaskPresentation.SearchOutcome = function(route, building, hasIncumbent, paused)
  route = type(route) == "table" and route or {}
  if building and paused then
    return {
      label = "Paused",
      tone = "info",
      detail = "The search is retained. Resume to continue looking for a faster route.",
    }
  end
  if building then
    if type(route.goalSearch) == "table" and route.goalSearch.validationPending then
      return {
        label = "Searching · progress awaiting validation",
        tone = "warn",
        detail = "Character progress changed; the displayed route has not yet been revalidated.",
      }
    end
    if #route > 0 and hasIncumbent == false then
      return {
        label = "Searching · showing previous route",
        tone = "info",
        detail = "The previous route remains visible until the new search finds a route.",
      }
    end
    if type(route.goalSearch) == "table" and route.goalSearch.approximate then
      return {
        label = "Searching · validated, approximate",
        tone = "warn",
        detail = "The displayed route was replayed against current progress. The search continues from its earlier snapshot, so optimality is not proven.",
      }
    end
    if #route > 0 and route.routeBuildGoalUnverified then
      return {
        label = "Draft · nearest-first order, goals not checked",
        tone = "warn",
        detail = "This list is the quick nearest-first draft. The goal search is still looking for its first route that reaches the selected goals.",
      }
    end
    return {
      label = #route > 0 and "Searching · showing best so far" or "Searching",
      tone = "info",
      detail = "The search is still running; the list updates when it finds a better route.",
    }
  end
  if #route == 0 then return nil end
  local search = route.goalSearch
  if type(search) ~= "table" then
    return {
      label = "Travel-time order · no goal search",
      tone = "info",
      detail = "No goal search ran; tasks are ordered by estimated travel time without an optimality proof.",
    }
  end
  local stopped = SearchStopReason(search)
  local stoppedText = stopped and ("stopped: " .. stopped)
  if search.status == "rechecking" then
    return {
      label = "Rechecking · optimization restarting",
      tone = "info",
      detail = "Character progress was applied to the prepared inputs; the previous route remains visible while optimization restarts.",
    }
  end
  if search.snapshotChanged or search.status == "stale" then
    return {
      label = "Outdated · progress changed during search",
      tone = "warn",
      detail = "Your character changed while searching; this is the best route found before that. Rebuild to update it.",
    }
  end
  if search.approximate and not search.validationPending then
    return {
      label = search.partial and "Partial route · validated, approximate"
        or "Validated route · approximate",
      tone = "warn",
      detail = "The search used an earlier character snapshot. This route was replayed against current progress, but its optimality is not proven. Rebuild to search from current state.",
    }
  end
  if search.unverified then
    return {
      label = "Unverified preview · " .. (stoppedText or "no goal route found"),
      tone = "warn",
      detail = tostring(search.limitMessage or "The search stopped before verifying a goal route.")
        .. " The list is the travel-time ordering preview, not a verified goal route.",
    }
  end
  if search.status == "deadEnd" then
    return {
      label = "Search error · dead end",
      tone = "warn",
      detail = tostring(search.deadEnd and search.deadEnd.message
        or "The search reached a state where no remaining task can be done.")
        .. " This is a planner or task-data defect; see the route build log.",
    }
  end
  if search.partial or search.status == "partial" then
    return {
      label = "Partial route · " .. (stoppedText or "goal not reached"),
      tone = "warn",
      detail = "The goal is not reached by this simulated route. Complete these steps and rebuild for the rest.",
    }
  end
  local scope = string.format("%d candidate tasks, %d states explored.",
    Number(search.candidateCount) and search.candidateCount or 0,
    Number(search.expandedStates) and search.expandedStates or 0)
  if search.exact then
    return {
      label = "Optimal route · search complete",
      tone = "good",
      detail = "Proven shortest estimated time for the selected goals: " .. scope,
    }
  end
  local unproven = stoppedText
    or (Number(search.unestimatedCandidateCount) and search.unestimatedCandidateCount > 0
      and "search complete, some costs unestimated")
    or "not proven optimal"
  return {
    label = "Best found · " .. unproven,
    tone = "warn",
    detail = "Best verified route found, but not proven optimal: " .. scope,
  }
end

return RouteTaskPresentation
