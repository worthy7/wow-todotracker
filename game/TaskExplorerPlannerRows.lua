local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local PlannerRows = {}
ToDo.TaskExplorerPlannerRows = PlannerRows
local RecipeTasks = ToDo.TaskExplorerRecipes
if type(RecipeTasks) ~= "table" then
  error("TaskExplorerRecipes must load before TaskExplorerPlannerRows.")
end
local TaskListOrdering = ToDo.TaskListOrdering
if type(TaskListOrdering) ~= "table"
  or type(TaskListOrdering.IsTaskComplete) ~= "function" then
  error("TaskListOrdering must load before TaskExplorerPlannerRows.")
end

local function finiteNumber(value)
  return type(value) == "number" and value - value == 0
end

local function wow()
  return type(ToDo.Ports) == "table" and ToDo.Ports.Get("wow")
end

local function taskTab(kind)
  if kind == "flightPath" then return nil end
  if kind == "classSkill" then return "skills" end
  if type(kind) == "string" then return "quests" end
end

local function taskDetailsText(task)
  local parts = {}
  local function add(value)
    if type(value) == "string" and value ~= "" then parts[#parts + 1] = value end
  end

  if type(task.details) == "string" then
    add(task.details)
  elseif type(task.details) == "table" then
    for _, detail in ipairs(task.details) do
      if type(detail) == "string" then add(detail) end
    end
  end
  return table.concat(parts, " | ")
end

local function taskProgressText(task)
  if tonumber(task.objectiveCurrent) and tonumber(task.objectiveRequired) then
    return string.format("%s/%s",
      tostring(task.objectiveCurrent), tostring(task.objectiveRequired))
  end
  return ""
end

local function plannerTaskStatusText(task, questID, blockedQuestIDs, activeQuests)
  questID = tonumber(questID or task.questID)
  local activeValue = type(activeQuests) == "table" and questID
    and (activeQuests[questID] or activeQuests[tostring(questID)])
  local active = activeValue ~= nil and activeValue ~= false
  local plannedQuestID = tonumber(task.plannedForAvailableQuestID)
  local blocked = type(blockedQuestIDs) == "table"
    and (blockedQuestIDs[questID] == true
      or plannedQuestID and blockedQuestIDs[plannedQuestID] == true)
  if blocked then return "Blocked · prerequisites" end
  if active then return "In progress" end
  if task.futureQuestStage == true or task.futureUntilAccepted == true then
    return "Future · gated"
  end
  if task.kind == "availableQuest" then return "Available" end
  return "Quest task"
end

local function plannerTaskStepLabel(task)
  local questTitle = tostring(task.questTitle or task.name or "Quest")
  if task.kind == "availableQuest" then return "Pick up " .. questTitle end
  if task.kind == "turnin" then return "Hand in " .. questTitle end
  if task.kind == "objective" then
    local objectiveText = task.objectiveText or task.title or "objective"
    if objectiveText == questTitle then return objectiveText end
    return questTitle .. ": " .. tostring(objectiveText)
  end
  return tostring(task.title or questTitle)
end

local function taskQuestLevel(task)
  local level = tonumber(task.questLevel)
  if (not finiteNumber(level) or level <= 0) and type(task.details) == "table" then
    level = tonumber(task.details.questLevel)
  end
  return finiteNumber(level) and level > 0 and level or nil
end

local function plannerTaskLevel(task)
  local level = taskQuestLevel(task)
  if level then return level end
  level = tonumber(task.taskLevel)
  return finiteNumber(level) and level > 0 and level or nil
end

local function taskLevelText(task)
  local levels = {}
  local questLevel = taskQuestLevel(task)
  if questLevel then
    levels[#levels + 1] = "Quest " .. tostring(questLevel)
  elseif task.questLevelUnknown == true then
    levels[#levels + 1] = "Quest ?"
  end
  local level = tonumber(task.taskLevel)
  if finiteNumber(level) and level > 0 then
    levels[#levels + 1] = "Task " .. tostring(level)
  end
  return table.concat(levels, "; ")
end

local function taskRequirementsText(task)
  return type(task.requiredStopKeys) == "table"
    and table.concat(task.requiredStopKeys, ", ") or ""
end

function PlannerRows.PrebuildAbandonRecommendations(snapshot)
  local context = type(snapshot) == "table" and snapshot.planningContext
  if type(context) ~= "table" or context.allTasksTarget ~= true then return {} end
  local state = context.goalState
  if type(state) ~= "table" or type(state.activeQuests) ~= "table"
    or type(state.questObjectives) ~= "table" or type(snapshot.tasks) ~= "table" then
    return nil, "Quest progress is unavailable for pre-build abandon suggestions."
  end
  local sources = ToDo.QuestieSources
  if type(sources) ~= "table" or type(sources.QuestStarterPoints) ~= "function" then
    return nil, "Quest starter locations are unavailable for pre-build abandon suggestions."
  end
  local settings = type(context.settings) == "table" and context.settings or {}
  local radius = ToDo.RouteSettings.NormalizeNearbyTaskRadiusYards(
    settings.nearbyTaskRadiusYards)
    or ToDo.RouteSettings.DEFAULT_NEARBY_TASK_RADIUS_YARDS
  local grid, heldTasks = {}, {}
  local function cellKey(c, x, y)
    return tostring(c) .. ":" .. tostring(x) .. ":" .. tostring(y)
  end
  local function usable(point)
    return type(point) == "table" and finiteNumber(point.c)
      and finiteNumber(point.x) and finiteNumber(point.y)
      and point.questieDungeonEntrance ~= true
  end
  for _, task in ipairs(snapshot.tasks) do
    if type(task) == "table" and task.goalOptional ~= true and task.noLocation ~= true then
      local questID = tonumber(task.questID or task.plannedForAvailableQuestID)
      local activeValue = questID
        and (state.activeQuests[questID] or state.activeQuests[tostring(questID)])
      local active = activeValue ~= nil and activeValue ~= false
      local isLoggedWork = active
        and (task.kind == "objective" or task.kind == "turnin")
      if isLoggedWork then
        local heldQuest = heldTasks[questID]
        if not heldQuest then
          heldQuest = {
            title = task.questTitle or task.name or ("Quest #" .. questID),
            questLevel = tonumber(task.questLevel),
          }
          heldTasks[questID] = heldQuest
        elseif heldQuest.questLevel == nil then
          heldQuest.questLevel = tonumber(task.questLevel)
        end
      end
      local function addPoint(point)
        if isLoggedWork and usable(point) then
          local key = cellKey(point.c, math.floor(point.x / radius), math.floor(point.y / radius))
          grid[key] = grid[key] or {}
          grid[key][#grid[key] + 1] = { point = point, task = task, questID = questID }
        end
      end
      if type(task.point) == "table" then addPoint(task.point) end
      for _, point in ipairs(task.routeCandidates or task.points or {}) do addPoint(point) end
    end
  end
  local timers = type(ToDo.QuestRoute) == "table"
    and type(ToDo.QuestRoute.ReadQuestTimers) == "function"
    and ToDo.QuestRoute.ReadQuestTimers(wow()) or {}
  local recommendations, missingStarters, starterError = {}, 0, nil
  for questID, heldQuest in pairs(heldTasks) do
    local objectives = state.questObjectives[questID]
    local unprogressed = type(objectives) == "table" and next(objectives) ~= nil
      and not (state.questReadyToTurnIn and state.questReadyToTurnIn[questID])
      and not timers[questID]
    if unprogressed then
      for _, progress in pairs(objectives) do
        local current = type(progress) == "table"
          and tonumber(progress.current or progress.numFulfilled)
        if not finiteNumber(current) or current ~= 0
          or progress.complete == true or progress.finished == true then
          unprogressed = false
          break
        end
      end
    end
    if unprogressed then
      local points, reason = sources.QuestStarterPoints(wow(), questID, true)
      if type(points) ~= "table" then
        return nil, "Could not read quest starter locations: " .. tostring(reason)
      end
      if #points == 0 then
        missingStarters = missingStarters + 1
        starterError = starterError or reason
      end
      local bestDistance, bestTask, bestPoint
      for _, point in ipairs(points) do
        if usable(point) and (point.locationEntityType == "npc"
          or point.locationEntityType == "object") then
          local x, y = math.floor(point.x / radius), math.floor(point.y / radius)
          for dx = -1, 1 do
            for dy = -1, 1 do
              for _, entry in ipairs(grid[cellKey(point.c, x + dx, y + dy)] or {}) do
                if entry.questID ~= questID then
                  local distance = ToDo.WorldGeometry.Distance(point, entry.point)
                  if distance and distance <= radius
                    and (not bestDistance or distance < bestDistance) then
                    bestDistance, bestTask, bestPoint = distance, entry.task, point
                  end
                end
              end
            end
          end
        end
      end
      if bestDistance then
        local nearbyQuestID = tonumber(bestTask.questID or bestTask.plannedForAvailableQuestID)
        local nearbyHeldQuest = nearbyQuestID and heldTasks[nearbyQuestID]
        recommendations[#recommendations + 1] = {
          questID = questID, title = heldQuest.title,
          questLevel = heldQuest.questLevel, distance = bestDistance,
          starterPoint = bestPoint,
          starter = bestPoint.targetName or bestPoint.name or "quest giver",
          nearbyTask = bestTask.questTitle or bestTask.name
            or bestTask.objectiveText or "another task",
          nearbyQuestID = nearbyQuestID,
          nearbyQuestLevel = tonumber(bestTask.questLevel)
            or (nearbyHeldQuest and nearbyHeldQuest.questLevel),
          nearbyTaskKind = bestTask.kind,
        }
      end
    end
  end
  table.sort(recommendations, function(a, b)
    return a.distance == b.distance and a.questID < b.questID or a.distance < b.distance
  end)
  return recommendations, missingStarters > 0
    and (tostring(missingStarters) .. " held quests have no known pickup location."
      .. (starterError and (" " .. tostring(starterError)) or "")) or nil
end

function PlannerRows.ProjectRecommendedAbandons(snapshot)
  local recommendations, warning = PlannerRows.PrebuildAbandonRecommendations(snapshot)
  if type(recommendations) ~= "table" then return nil, nil, warning end
  if #recommendations == 0 then return snapshot, recommendations, warning end
  local discovery = ToDo.GoalQuestDiscovery
  if type(discovery) ~= "table" or type(discovery.ProjectAbandons) ~= "function" then
    return nil, nil, "Cached quest-stage projection is unavailable."
  end
  local projected, accepted, rejected = discovery.ProjectAbandons(snapshot, recommendations)
  if not projected then return nil, nil, accepted end
  accepted = type(accepted) == "table" and accepted or {}
  rejected = type(rejected) == "table" and rejected or {}
  local acceptedQuestIDs = {}
  for _, recommendation in ipairs(accepted) do
    local questID = tonumber(recommendation.questID)
    if questID then acceptedQuestIDs[questID] = true end
  end
  local independent, withheld = {}, 0
  for _, recommendation in ipairs(accepted) do
    local supportingQuestID = tonumber(recommendation.nearbyQuestID)
    if supportingQuestID and acceptedQuestIDs[supportingQuestID] then
      withheld = withheld + 1
    else
      independent[#independent + 1] = recommendation
    end
  end
  if withheld > 0 then
    if #independent == 0 then
      projected, accepted = snapshot, {}
    else
      local independentProjection, independentAccepted, independentRejected =
        discovery.ProjectAbandons(snapshot, independent)
      if not independentProjection then
        return nil, nil, independentAccepted
      end
      projected = independentProjection
      accepted = type(independentAccepted) == "table" and independentAccepted or {}
      for _, item in ipairs(type(independentRejected) == "table"
          and independentRejected or {}) do
        rejected[#rejected + 1] = item
      end
    end
  end
  local warningParts = {}
  if type(warning) == "string" and warning ~= "" then
    warningParts[#warningParts + 1] = warning
  end
  if withheld > 0 then
    warningParts[#warningParts + 1] = string.format(
      "Withheld %d abandon suggestion(s) because the nearby supporting quest is also recommended for abandonment.",
      withheld)
  end
  if #rejected > 0 then
    local parts = {}
    for _, item in ipairs(rejected) do
      parts[#parts + 1] = "Quest #" .. tostring(item.questID) .. ": " .. item.reason
    end
    local message = "Some nearby quests cannot safely be assumed abandoned: "
      .. table.concat(parts, " ")
    warningParts[#warningParts + 1] = message
  end
  warning = #warningParts > 0 and table.concat(warningParts, " ") or nil
  return projected, accepted, warning
end

-- Quests dropped before the search starts, so the player can see why a goal
-- will not appear in the route: a mutually exclusive alternative was kept, or
-- a required task can never be planned.
function PlannerRows.PreSearchExclusionRows(snapshot)
  local rows, seen = {}, {}
  local function add(questID, title, statusText, details, exclusive)
    questID = tonumber(questID)
    if not questID or seen[questID] then return end
    seen[questID] = true
    title = tostring(title or ("Quest #" .. tostring(questID)))
    rows[#rows + 1] = {
      taskID = "excluded:" .. tostring(questID),
      questID = questID,
      quest = title,
      taskKind = "excluded",
      statusText = statusText,
      location = "Not planned",
      hasLocation = false,
      plannerDetails = details,
      -- Right-click can blacklist the quest, or choose an excluded alternative.
      plannerTask = {
        kind = "availableQuest", questID = questID, questTitle = title,
        exclusiveAlternatives = exclusive
          and { { questID = questID, questTitle = title } } or nil,
      },
    }
  end
  for _, task in ipairs(type(snapshot) == "table" and type(snapshot.tasks) == "table"
      and snapshot.tasks or {}) do
    for _, alternative in ipairs(type(task) == "table"
        and type(task.exclusiveAlternatives) == "table" and task.exclusiveAlternatives or {}) do
      add(alternative.questID, alternative.questTitle, "Excluded · exclusive choice",
        ("Mutually exclusive with %s #%s, which is planned. Right-click to do this quest instead.")
          :format(tostring(task.questTitle), tostring(task.questID)), true)
    end
  end
  local context = type(snapshot) == "table" and snapshot.planningContext
  local discovery = type(context) == "table" and context.discovery
  for _, row in ipairs(type(discovery) == "table"
      and type(discovery.unplannableQuests) == "table" and discovery.unplannableQuests or {}) do
    add(row.questID, row.questTitle, "Excluded · cannot be planned",
      "Needs " .. tostring(row.blockedKey)
        .. ", which no planned task provides (missing data or a circular requirement).")
  end
  table.sort(rows, function(a, b) return a.questID < b.questID end)
  return rows
end

function PlannerRows.ZoneNotReadyStatus(zone)
  local pendingCount = tonumber(zone.pendingCount) or 0
  local firstPickup = type(zone.pendingPickups) == "table"
    and zone.pendingPickups[1] or nil
  local pickupZones = firstPickup and firstPickup.pickupZones
  if type(pickupZones) == "string" and pickupZones ~= "" then
    local remaining = math.max(0, pendingCount - 1)
    local suffix = remaining > 0 and string.format(" (+%d more)", remaining) or ""
    return "NOT READY · Pick up in " .. pickupZones .. suffix
  end
  local noun = pendingCount == 1 and "quest pickup" or "quest pickups"
  return string.format("NOT READY · %d %s before arrival", pendingCount, noun)
end

local function plannerTaskZones(task, taskZoneName)
  return ToDo.RouteInputs.GetTaskZones(task, taskZoneName)
end

function PlannerRows.GetPlannerTaskZones(task, taskZoneName)
  return plannerTaskZones(task, taskZoneName)
end

local function validQuestID(value)
  local questID = tonumber(value)
  return finiteNumber(questID) and questID > 0 and questID == math.floor(questID)
    and questID or nil
end

local function readinessTaskZones(task, taskZones)
  if task.kind ~= "objective" then return taskZones end
  local onlyZone
  for zoneID in pairs(taskZones) do
    if onlyZone then return {} end
    onlyZone = zoneID
  end
  return onlyZone and taskZones or {}
end

local zoneQuestLevelData = assert(type(ToDo.ZoneQuestLevelData) == "table"
  and ToDo.ZoneQuestLevelData,
  "Baked zone quest-level data is unavailable.")
local zoneQuestStats = assert(type(zoneQuestLevelData.zones) == "table"
  and zoneQuestLevelData.zones,
  "Baked zone quest-level statistics are unavailable.")
local hubThresholds = assert(type(zoneQuestLevelData.hubThresholds) == "table"
  and zoneQuestLevelData.hubThresholds,
  "Zone Guide hub thresholds are unavailable.")
local HUB_MIN_MEDIAN_LEVEL = assert(tonumber(hubThresholds.medianLevel),
  "Zone Guide median-level threshold is invalid.")
local HUB_MIN_POPULATION_STANDARD_DEVIATION =
  assert(tonumber(hubThresholds.populationStandardDeviation),
    "Zone Guide standard-deviation threshold is invalid.")

local function isHubZone(zoneID)
  local mapID = tonumber(zoneID)
  local stats = mapID and zoneQuestStats[mapID]
  return type(stats) == "table"
    and type(stats.medianLevel) == "number"
    and stats.medianLevel >= HUB_MIN_MEDIAN_LEVEL
    and type(stats.populationStandardDeviation) == "number"
    and stats.populationStandardDeviation
      >= HUB_MIN_POPULATION_STANDARD_DEVIATION
end

function PlannerRows.BuildZonePrepRows(
    snapshot, taskZoneName, recipeData)
  local recipeWarning
  if recipeData == nil then
    recipeData, recipeWarning = RecipeTasks.CaptureRecipeData()
  end
  local context = type(snapshot) == "table" and snapshot.planningContext
  local blacklistSettings = type(context) == "table" and context.settings
  local projection = type(context) == "table" and context.availableQuestProjection
  local availability = type(projection) == "table" and projection.availability
  local planningMaxQuestLevel = tonumber(
    type(context) == "table" and context.planningMaxQuestLevel)
  local blockedQuestIDs = {}
  for questID, reason in pairs(
      type(availability) == "table" and type(availability.excluded) == "table"
        and availability.excluded or {}) do
    if reason == "pre_quest_single" or reason == "pre_quest_group"
      or reason == "pre_quest_chain" then
      local numericQuestID = tonumber(questID)
      if numericQuestID then blockedQuestIDs[numericQuestID] = true end
    end
  end

  local quests, zones, taskIDs, minimumQuestLevelsByZone = {}, {}, {}, {}
  local completedQuestZones, unfinishedQuestZones = {}, {}
  local laterQuestIDsByZone = {}
  local tasksByRouteKey, taskRouteReferences = {}, {}
  local localQuestCountsByZone = {}
  local function isLaterTask(task)
    local level = plannerTaskLevel(task)
    return planningMaxQuestLevel and level
      and level > planningMaxQuestLevel or false
  end
  local function addLaterQuest(zoneID, questID)
    if not questID then return end
    local questIDs = laterQuestIDsByZone[zoneID]
    if not questIDs then
      questIDs = {}
      laterQuestIDsByZone[zoneID] = questIDs
    end
    questIDs[questID] = true
  end
  local function addQuestStartPoints(quest, task)
    for _, candidate in ipairs(type(task.questStartPoints) == "table"
        and task.questStartPoints or {}) do
      local point = type(candidate) == "table" and candidate.point or candidate
      if type(point) == "table" then
        local pointZones = plannerTaskZones({ points = { point } }, taskZoneName)
        for zoneID, zoneName in pairs(pointZones) do
          quest.startZones[zoneID] = zoneName
          zones[zoneID] = zones[zoneID] or zoneName
          local points = quest.startPointsByZone[zoneID]
          if not points then
            points = {}
            quest.startPointsByZone[zoneID] = points
          end
          local seen = quest.startPointKeysByZone[zoneID]
          if not seen then
            seen = {}
            quest.startPointKeysByZone[zoneID] = seen
          end
          local key = table.concat({
            tostring(point.mapID or point.zone or ""),
            tostring(point.c or ""),
            tostring(point.x or ""),
            tostring(point.y or ""),
            tostring(point.targetName or point.name or ""),
          }, "|")
          if not seen[key] then
            seen[key] = true
            points[#points + 1] = point
          end
        end
      end
    end
  end
  local function zoneNames(zoneSet, exceptZoneID)
    local names, seen = {}, {}
    for zoneID, zoneName in pairs(type(zoneSet) == "table" and zoneSet or {}) do
      local name = tostring(
        type(zoneName) == "string" and zoneName or zones[zoneID] or "Unknown zone")
      if zoneID ~= exceptZoneID and not seen[name] then
        seen[name] = true
        names[#names + 1] = name
      end
    end
    table.sort(names, function(first, second)
      return first:lower() < second:lower()
    end)
    return table.concat(names, ", ")
  end
  local function recordMinimumQuestLevel(zoneID, level)
    if not level then return end
    local current = minimumQuestLevelsByZone[zoneID]
    if current == nil or level < current then
      minimumQuestLevelsByZone[zoneID] = level
    end
  end
  local function addTasks(tasks)
    for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
      if type(task) == "table" and type(task.kind) == "string"
        and not (type(ToDo.IsPlannerTaskBlacklisted) == "function"
          and ToDo.IsPlannerTaskBlacklisted(task, blacklistSettings)) then
        local taskComplete = TaskListOrdering.IsTaskComplete(task)
        local questID = tonumber(task.questID)
        local isQuestGuideTask = questID and (task.kind == "availableQuest"
          or task.kind == "objective" or task.kind == "turnin")
        if taskComplete and isQuestGuideTask then
          local taskZones = plannerTaskZones(task, taskZoneName)
          for zoneID, zoneName in pairs(readinessTaskZones(task, taskZones)) do
            completedQuestZones[zoneID] =
              completedQuestZones[zoneID] or zoneName
          end
        elseif not taskComplete then
          local taskID = task.routeKey
          local taskIsLater = isQuestGuideTask and isLaterTask(task) or false
          if type(taskID) == "string" then
            local references = taskRouteReferences[taskID]
            if not references then
              references = {}
              taskRouteReferences[taskID] = references
              tasksByRouteKey[taskID] = {}
            end
            if not references[task] then
              references[task] = true
              tasksByRouteKey[taskID][#tasksByRouteKey[taskID] + 1] = task
            end
          end
          local includeRows = type(taskID) ~= "string" or not taskIDs[taskID]
          if type(taskID) == "string" then taskIDs[taskID] = true end
          if isQuestGuideTask then
            local taskZones = plannerTaskZones(task, taskZoneName)
            local taskReadinessZones = readinessTaskZones(task, taskZones)
            for zoneID, zoneName in pairs(taskZones) do
              zones[zoneID] = zoneName
              if taskIsLater then
                addLaterQuest(zoneID, questID)
              else
                unfinishedQuestZones[zoneID] = true
              end
            end
            local levelZones = task.kind == "objective"
              and taskReadinessZones or taskZones
            local level = plannerTaskLevel(task)
            if not taskIsLater then
              for zoneID in pairs(levelZones) do
                recordMinimumQuestLevel(zoneID, level)
              end
            end

            if includeRows then
              local quest = quests[questID]
              if not quest then
                quest = {
                  questID = questID,
                  tasks = {},
                  pickupZones = {},
                  objectiveZones = {},
                  turninZones = {},
                  workZones = {},
                  readinessWorkZones = {},
                  startZones = {},
                  startPointsByZone = {},
                  startPointKeysByZone = {},
                  pickupEntries = {},
                  workEntries = {},
                }
                quests[questID] = quest
              end
              local entry = {
                task = task,
                zones = taskZones,
                later = taskIsLater,
              }
              quest.tasks[#quest.tasks + 1] = entry
              if task.kind == "availableQuest" then
                quest.pickupEntries[#quest.pickupEntries + 1] = entry
                for zoneID in pairs(taskZones) do quest.pickupZones[zoneID] = true end
                for zoneID, zoneName in pairs(taskZones) do
                  quest.startZones[zoneID] = zoneName
                end
              else
                quest.workEntries[#quest.workEntries + 1] = entry
                for zoneID in pairs(taskZones) do
                  quest.workZones[zoneID] = true
                  if task.kind == "objective" then
                    quest.objectiveZones[zoneID] = true
                  else
                    quest.turninZones[zoneID] = true
                  end
                end
                if not taskIsLater then
                  for zoneID in pairs(taskReadinessZones) do
                    quest.readinessWorkZones[zoneID] = true
                  end
                end
                if task.kind == "objective" then
                  addQuestStartPoints(quest, task)
                end
              end
            end
          end
        end
      end
    end
  end

  addTasks(type(snapshot) == "table" and snapshot.taskListSeedTasks)
  addTasks(type(snapshot) == "table" and snapshot.tasks)
  addTasks(type(snapshot) == "table" and snapshot.conditionalTasks)

  local function questOriginZones(quest)
    if #quest.pickupEntries > 0 and next(quest.pickupZones) then
      return quest.pickupZones
    end
    return quest.startZones
  end
  for questID, quest in pairs(quests) do
    local localZoneID
    local isLocalOnly = true
    local function includeZone(zoneID)
      if localZoneID and localZoneID ~= zoneID then
        isLocalOnly = false
      else
        localZoneID = zoneID
      end
    end
    local startZones = questOriginZones(quest)
    for zoneID in pairs(startZones) do includeZone(zoneID) end
    for zoneID in pairs(quest.workZones) do includeZone(zoneID) end
    if isLocalOnly and localZoneID then
      localQuestCountsByZone[localZoneID] =
        (localQuestCountsByZone[localZoneID] or 0) + 1
    end
  end

  local cityHubZones = {}
  for zoneID in pairs(zones) do
    if isHubZone(zoneID) then cityHubZones[zoneID] = true end
  end

  local rows = {}
  local phaseOrder = {
    ["Hub stops"] = 1,
    ["Come here from elsewhere"] = 2,
    ["Complete here"] = 3,
    ["Leave this zone"] = 4,
    ["Buy recipe"] = 5,
  }
  local addedPickupRowsByZone = {}
  local prepZones = {}
  local activeQuests = type(context) == "table" and context.goalState
    and context.goalState.activeQuests
  local function mergeJourneyPaths(row, journeyPaths)
    if type(journeyPaths) ~= "table" then return end
    local paths = type(row.journeyPaths) == "table" and row.journeyPaths or {}
    local seen = {}
    local function pathKey(path)
      local parts = {}
      for _, step in ipairs(type(path) == "table" and path or {}) do
        parts[#parts + 1] = tostring(step.routeKey or table.concat({
          tostring(step.questID or ""),
          tostring(step.taskKind or ""),
          tostring(step.zoneID or ""),
          tostring(step.label or ""),
        }, ":"))
      end
      return table.concat(parts, " -> ")
    end
    for _, path in ipairs(paths) do seen[pathKey(path)] = true end
    for _, path in ipairs(journeyPaths) do
      local key = pathKey(path)
      if #path > 0 and not seen[key] then
        paths[#paths + 1] = path
        seen[key] = true
      end
    end
    row.journeyPaths = #paths > 0 and paths or nil
  end
  local function addRow(quest, task, zoneID, phase, pickupZones,
      readinessBlocker, pickupLevel, zoneLevel, rowMetadata)
    if phase == "Come here from elsewhere" then
      local seen = addedPickupRowsByZone[zoneID]
      if not seen then
        seen = {}
        addedPickupRowsByZone[zoneID] = seen
      end
      local pickupKey = type(task.routeKey) == "string"
        and task.routeKey or tostring(quest.questID)
      local existing = seen[pickupKey]
      if existing then
        mergeJourneyPaths(existing,
          type(rowMetadata) == "table" and rowMetadata.journeyPaths)
        if readinessBlocker == true then existing.readinessBlocker = true end
        return
      end
    end
    local locationTask = type(rowMetadata) == "table"
      and rowMetadata.locationTask or task
    local routeAnalysis = ToDo.RouteAnalysis
    local location, hasLocation
    if type(routeAnalysis) == "table"
      and type(routeAnalysis.DescribePlannerTaskLocations) == "function" then
      location, hasLocation =
        routeAnalysis.DescribePlannerTaskLocations(locationTask)
    end
    local rowLater
    if type(rowMetadata) == "table" and rowMetadata.later ~= nil then
      rowLater = rowMetadata.later == true
    else
      rowLater = isLaterTask(task)
    end
    local statusText = rowLater
      and "Later · above current planning window"
      or plannerTaskStatusText(task, quest.questID, blockedQuestIDs, activeQuests)
    local title = task.objectiveText or task.questTitle or task.name or "Quest task"
    if task.kind == "availableQuest" then
      title = "Accept: " .. tostring(task.questTitle or task.name or title)
    elseif task.kind == "turnin" then
      title = "Turn in: " .. tostring(task.questTitle or task.name or title)
    elseif task.questTitle and task.objectiveText then
      title = task.title or (task.questTitle .. ": " .. task.objectiveText)
    end
    local routeKey = type(task.routeKey) == "string" and task.routeKey
      or (task.kind .. ":" .. tostring(quest.questID))
    local level = taskLevelText(task)
    if phase == "Come here from elsewhere" and not plannerTaskLevel(task) then
      level = "Level unknown"
    end
    local row = {
      taskID = table.concat({ zoneID, phase, routeKey }, "|"),
      zoneID = zoneID,
      zone = zones[zoneID],
      phase = phase,
      sourceZones = pickupZones,
      pickupZones = task.kind == "availableQuest" and pickupZones or nil,
      readinessBlocker = readinessBlocker == true and not rowLater,
      later = rowLater,
      pickupLevel = pickupLevel,
      zoneLevel = zoneLevel,
      questID = quest.questID,
      questTitle = task.questTitle or task.name,
      questLevel = plannerTaskLevel(task),
      questLevelUnknown = task.questLevelUnknown == true,
      quest = title,
      taskKind = task.kind,
      stepLabel = plannerTaskStepLabel(task),
      statusText = statusText,
      location = hasLocation and location or "NO LOCATION",
      hasLocation = hasLocation == true,
      progress = taskProgressText(task),
      level = level,
      requirements = taskRequirementsText(task),
      plannerDetails = taskDetailsText(task),
      plannerTask = task,
    }
    if type(rowMetadata) == "table" then
      for key, value in pairs(rowMetadata) do
        if key ~= "locationTask" and key ~= "later" then row[key] = value end
      end
    end
    if phase == "Come here from elsewhere" then
      local seen = addedPickupRowsByZone[zoneID]
      local pickupKey = type(task.routeKey) == "string"
        and task.routeKey or tostring(quest.questID)
      seen[pickupKey] = row
    end
    rows[#rows + 1] = row
    prepZones[zoneID] = zones[zoneID]
  end

  local function dependsOnRouteKey(task, targetRouteKey, visited)
    if type(task) ~= "table" or type(task.requiredStopKeys) ~= "table" then
      return false
    end
    for _, dependencyKey in ipairs(task.requiredStopKeys) do
      if dependencyKey == targetRouteKey then return true end
      if type(dependencyKey) == "string" and not visited[dependencyKey] then
        visited[dependencyKey] = true
        for _, dependency in ipairs(tasksByRouteKey[dependencyKey] or {}) do
          if dependsOnRouteKey(dependency, targetRouteKey, visited) then
            return true
          end
        end
      end
    end
    return false
  end
  local function comesBefore(firstEntry, secondEntry)
    local firstKey = firstEntry.task.routeKey
    local secondKey = secondEntry.task.routeKey
    if type(firstKey) == "string" and type(secondKey) == "string" then
      if dependsOnRouteKey(secondEntry.task, firstKey, {}) then return true end
      if dependsOnRouteKey(firstEntry.task, secondKey, {}) then return false end
    end
    if firstEntry.task.kind == "availableQuest" then
      return secondEntry.task.kind ~= "availableQuest"
    end
    return firstEntry.task.kind == "objective"
      and secondEntry.task.kind == "turnin"
  end
  local function laterForWorkAfter(sourceEntry, workEntries)
    local matchingWork, currentWork = false, false
    for _, workEntry in ipairs(workEntries) do
      if not sourceEntry or comesBefore(sourceEntry, workEntry) then
        matchingWork = true
        if not workEntry.later then currentWork = true end
      end
    end
    return matchingWork and not currentWork
  end
  local function zoneStep(task, fallbackZoneID)
    local taskZones = plannerTaskZones(task, taskZoneName)
    local zoneID, zoneName
    if fallbackZoneID then
      zoneID = fallbackZoneID
      zoneName = zones[zoneID]
    else
      zoneName = zoneNames(taskZones)
      local onlyZoneID
      for candidateZoneID in pairs(taskZones) do
        if onlyZoneID then
          onlyZoneID = nil
          break
        end
        onlyZoneID = candidateZoneID
      end
      if onlyZoneID then zoneID = onlyZoneID end
    end
    return {
      routeKey = task.routeKey,
      questID = tonumber(task.questID),
      questTitle = task.questTitle or task.name,
      questLevel = plannerTaskLevel(task),
      questLevelUnknown = task.questLevelUnknown == true,
      isEliteQuest = task.isEliteQuest == true,
      isDungeonQuest = task.isDungeonQuest == true,
      timedQuestExpiresAt = task.timedQuestExpiresAt,
      taskKind = task.kind,
      label = plannerTaskStepLabel(task),
      statusText = isLaterTask(task)
        and "Later · above current planning window"
        or plannerTaskStatusText(
          task, task.questID, blockedQuestIDs, activeQuests),
      progress = taskProgressText(task),
      zoneID = zoneID,
      zoneName = zoneName,
      later = isLaterTask(task),
    }
  end
  local function journeyPathsAfter(sourceEntry, targetEntries, targetZoneID)
    local orderedEntries = {}
    for _, entry in ipairs(targetEntries) do
      if not sourceEntry or comesBefore(sourceEntry, entry) then
        orderedEntries[#orderedEntries + 1] = entry
      end
    end
    table.sort(orderedEntries, function(first, second)
      if comesBefore(first, second) then return true end
      if comesBefore(second, first) then return false end
      return tostring(first.task.routeKey or first.task.kind)
        < tostring(second.task.routeKey or second.task.kind)
    end)
    local path = {}
    for _, entry in ipairs(orderedEntries) do
      path[#path + 1] = zoneStep(entry.task, targetZoneID)
    end
    return #path > 0 and { path } or nil
  end

  for _, quest in pairs(quests) do
    local originZones = questOriginZones(quest)
    local originKnown = next(originZones) ~= nil
    local questTitle = "Quest #" .. tostring(quest.questID)
    for _, entry in ipairs(quest.tasks) do
      local taskTitle = entry.task.questTitle or entry.task.name
      if type(taskTitle) == "string" and taskTitle ~= "" then
        questTitle = taskTitle
        break
      end
    end
    local guideZones = {}
    for zoneID in pairs(quest.pickupZones) do guideZones[zoneID] = true end
    for zoneID in pairs(quest.workZones) do guideZones[zoneID] = true end
    for zoneID in pairs(originZones) do guideZones[zoneID] = true end
    for zoneID in pairs(guideZones) do
      local hasLocalWork = false
      local allWorkLocal = #quest.workEntries > 0
      local localWorkEntries = {}
      for _, entry in ipairs(quest.workEntries) do
        if entry.zones[zoneID] then
          hasLocalWork = true
          localWorkEntries[#localWorkEntries + 1] = entry
        else
          allWorkLocal = false
        end
      end

      local hasLocalOrigin = originZones[zoneID] ~= nil
      local externalOriginNames = zoneNames(originZones, zoneID)
      local hasLocalPresence = hasLocalWork or hasLocalOrigin
      if cityHubZones[zoneID] then
        for _, entry in ipairs(quest.pickupEntries) do
          if entry.zones[zoneID] then
            addRow(quest, entry.task, zoneID, "Hub stops", nil, false,
              nil, nil, { displayTitle = questTitle, later = entry.later })
          end
        end
        for _, entry in ipairs(quest.workEntries) do
          if entry.task.kind == "turnin" and entry.zones[zoneID] then
            addRow(quest, entry.task, zoneID, "Hub stops", nil, false,
              nil, nil, { displayTitle = questTitle, later = entry.later })
          end
        end
      end
      local incomingSources, incomingSourceKeys = {}, {}
      for _, candidate in ipairs(quest.tasks) do
        if next(candidate.zones) and not candidate.zones[zoneID] then
          for _, localEntry in ipairs(localWorkEntries) do
            if comesBefore(candidate, localEntry)
              and not (candidate.task.kind == "availableQuest"
                and hasLocalOrigin) then
              local key = candidate.task.routeKey or candidate.task
              if not incomingSourceKeys[key] then
                incomingSourceKeys[key] = true
                incomingSources[#incomingSources + 1] = candidate
              end
              break
            end
          end
        end
      end
      local localWorkPrecedesExternalPickup = false
      for _, localEntry in ipairs(localWorkEntries) do
        for _, pickupEntry in ipairs(quest.pickupEntries) do
          if next(pickupEntry.zones) and not pickupEntry.zones[zoneID]
            and comesBefore(localEntry, pickupEntry) then
            localWorkPrecedesExternalPickup = true
            break
          end
        end
        if localWorkPrecedesExternalPickup then break end
      end
      local incoming = hasLocalWork
        and (#incomingSources > 0
          or not hasLocalOrigin and externalOriginNames ~= ""
            and not localWorkPrecedesExternalPickup)
      local localJourney = hasLocalWork and allWorkLocal
        and (hasLocalOrigin or externalOriginNames == "")

      if incoming then
        local nearestSources = {}
        for _, candidate in ipairs(incomingSources) do
          local hasLaterExternalSource = false
          for _, other in ipairs(incomingSources) do
            if candidate ~= other and comesBefore(candidate, other) then
              hasLaterExternalSource = true
              break
            end
          end
          if not hasLaterExternalSource then
            nearestSources[#nearestSources + 1] = candidate
          end
        end
        if #nearestSources > 0 then
          for _, entry in ipairs(nearestSources) do
            local sourceNames = zoneNames(entry.zones, zoneID)
            if sourceNames ~= "" then
              addRow(quest, entry.task, zoneID,
                "Come here from elsewhere", sourceNames,
                entry.task.kind == "availableQuest"
                  and quest.readinessWorkZones[zoneID] == true,
                plannerTaskLevel(entry.task),
                minimumQuestLevelsByZone[zoneID], {
                  displayTitle = questTitle,
                  later = laterForWorkAfter(entry, localWorkEntries),
                  journeyPaths = journeyPathsAfter(
                    entry, localWorkEntries, zoneID),
                })
            end
          end
        elseif not hasLocalOrigin and externalOriginNames ~= ""
          and #quest.pickupEntries > 0 then
          for _, entry in ipairs(quest.pickupEntries) do
            local sourceNames = zoneNames(entry.zones, zoneID)
            if sourceNames ~= "" then
              addRow(quest, entry.task, zoneID,
                "Come here from elsewhere", sourceNames,
                quest.readinessWorkZones[zoneID] == true,
                plannerTaskLevel(entry.task),
                minimumQuestLevelsByZone[zoneID], {
                  displayTitle = questTitle,
                  later = laterForWorkAfter(nil, localWorkEntries),
                  journeyPaths = journeyPathsAfter(
                    entry, localWorkEntries, zoneID),
                })
            end
          end
        elseif externalOriginNames ~= "" then
          local workEntry
          for _, entry in ipairs(quest.workEntries) do
            if entry.zones[zoneID] then
              workEntry = entry
              break
            end
          end
          local sourcePoints = {}
          for sourceZoneID, points in pairs(quest.startPointsByZone) do
            if sourceZoneID ~= zoneID then
              for _, point in ipairs(points) do
                sourcePoints[#sourcePoints + 1] = point
              end
            end
          end
          if workEntry then
            addRow(quest, workEntry.task, zoneID,
              "Come here from elsewhere", externalOriginNames, false,
              plannerTaskLevel(workEntry.task),
              minimumQuestLevelsByZone[zoneID], {
                displayTitle = questTitle,
                later = workEntry.later,
                locationTask = { points = sourcePoints },
                journeyPaths = journeyPathsAfter(
                  nil, localWorkEntries, zoneID),
              })
          end
        end
      end

      if localJourney then
        for _, entry in ipairs(quest.tasks) do
          local taskHandledAsHubStop = cityHubZones[zoneID]
            and (entry.task.kind == "availableQuest"
              or entry.task.kind == "turnin")
          if entry.zones[zoneID] and not taskHandledAsHubStop then
            addRow(quest, entry.task, zoneID, "Complete here", nil,
              false, nil, nil, not originKnown and {
                journeyNote = "Pickup location unknown",
                later = entry.later,
              } or {
                later = entry.later,
              } or nil)
          end
        end
      end

      if hasLocalPresence then
        for _, entry in ipairs(quest.workEntries) do
          if next(entry.zones) and not entry.zones[zoneID] then
            local isBeforeLocal = false
            local isAfterLocal = false
            for _, localEntry in ipairs(quest.tasks) do
              if localEntry.zones[zoneID] then
                if comesBefore(entry, localEntry) then isBeforeLocal = true end
                if comesBefore(localEntry, entry) then isAfterLocal = true end
              end
            end
            if isAfterLocal or not isBeforeLocal then
              local destinationNames = zoneNames(entry.zones)
              addRow(quest, entry.task, zoneID, "Leave this zone",
                destinationNames, false, nil, nil, {
                  destinationZones = destinationNames,
                  later = entry.later,
                })
            end
          end
        end
      end
    end
  end

  local function addRequiredPickupRow(task, zoneID, orderedTaskPath)
    local pickupZones = plannerTaskZones(task, taskZoneName)
    if pickupZones[zoneID] then return end
    local pickupZoneNames = {}
    for pickupZoneID in pairs(pickupZones) do
      pickupZoneNames[#pickupZoneNames + 1] =
        zones[pickupZoneID] or "Unknown zone"
    end
    if #pickupZoneNames == 0 then return end
    table.sort(pickupZoneNames, function(first, second)
      return first:lower() < second:lower()
    end)
    local questID = tonumber(task.questID)
    local quest = questID and quests[questID]
    if not quest then return end
    local pickupLevel = plannerTaskLevel(task)
    local zoneLevel = minimumQuestLevelsByZone[zoneID]
    local journey = {}
    for index = 2, #(orderedTaskPath or {}) do
      journey[#journey + 1] = zoneStep(orderedTaskPath[index])
    end
    addRow(quest, task, zoneID, "Come here from elsewhere",
      table.concat(pickupZoneNames, ", "), true, pickupLevel, zoneLevel,
      #journey > 0 and { journeyPaths = { journey } } or nil)
  end
  local function addRequiredPickupRows(task, zoneID)
    local rootKey = type(task.routeKey) == "string" and task.routeKey or task
    local rootTasks = tasksByRouteKey[rootKey]
    local rootTask = type(rootTasks) == "table" and rootTasks[1] or task
    local visited = { [rootKey] = true }
    local queue = { { routeKey = rootKey, path = { rootTask }, task = rootTask } }
    local queueIndex = 1

    local function prependTask(currentPath, nextTask)
      local nextPath = { nextTask }
      for _, pathTask in ipairs(currentPath) do
        nextPath[#nextPath + 1] = pathTask
      end
      return nextPath
    end

    -- Traverse the prerequisite graph by route key; enumerating every path
    -- through shared dependencies grows exponentially on converging chains.
    while queueIndex <= #queue do
      local current = queue[queueIndex]
      queueIndex = queueIndex + 1
      local currentTasks = tasksByRouteKey[current.routeKey]
      if type(currentTasks) ~= "table" or #currentTasks == 0 then
        currentTasks = { current.task }
      end
      for _, currentTask in ipairs(currentTasks) do
        for _, key in ipairs(currentTask.requiredStopKeys or {}) do
          if type(key) == "string" and not visited[key] then
            local dependencies = tasksByRouteKey[key]
            if type(dependencies) == "table" and #dependencies > 0 then
              visited[key] = true
              local representativePath = prependTask(current.path, dependencies[1])
              for _, dependency in ipairs(dependencies) do
                if dependency.kind == "availableQuest" then
                  addRequiredPickupRow(
                    dependency, zoneID, prependTask(current.path, dependency))
                end
              end
              queue[#queue + 1] = {
                routeKey = key,
                path = representativePath,
                task = dependencies[1],
              }
            end
          end
        end
      end
    end
  end
  local seenDependencyRoots = {}
  for _, quest in pairs(quests) do
    for _, entry in ipairs(quest.tasks) do
      local task = entry.task
      local workZones = not entry.later
        and readinessTaskZones(task, entry.zones) or {}
      for zoneID in pairs(workZones) do
        local seenInZone = seenDependencyRoots[zoneID]
        if not seenInZone then
          seenInZone = {}
          seenDependencyRoots[zoneID] = seenInZone
        end
        local rootKey = type(task.routeKey) == "string" and task.routeKey or task
        if not seenInZone[rootKey] then
          seenInZone[rootKey] = true
          addRequiredPickupRows(task, zoneID)
        end
      end
    end
  end

  local recipeRows, recipeZones, rowWarning =
    RecipeTasks.BuildRecipeVendorRows(recipeData, taskZoneName)
  recipeWarning = rowWarning or recipeWarning
  for zoneID, zoneName in pairs(recipeZones) do prepZones[zoneID] = zoneName end
  for _, row in ipairs(recipeRows) do rows[#rows + 1] = row end
  for zoneID, zoneName in pairs(zones) do
    if type(zoneID) == "string" and zoneID:match("^dungeon:") then
      prepZones[zoneID] = zoneName
    end
  end
  local completedZoneIDs = {}
  for zoneID, zoneName in pairs(completedQuestZones) do
    if not unfinishedQuestZones[zoneID] then
      prepZones[zoneID] = prepZones[zoneID] or zoneName
      completedZoneIDs[zoneID] = true
    end
  end

  local laterQuestCountsByZone = {}
  for zoneID, questIDs in pairs(laterQuestIDsByZone) do
    local count = 0
    for _ in pairs(questIDs) do count = count + 1 end
    laterQuestCountsByZone[zoneID] = count
  end

  local zoneOptions = {}
  local zoneStats = {}
  for _, row in ipairs(rows) do
    local stats = zoneStats[row.zoneID]
    if not stats then
      stats = {
        pendingCount = 0,
        pendingPickups = {},
        minimumQuestLevel = minimumQuestLevelsByZone[row.zoneID],
        localQuestCount = localQuestCountsByZone[row.zoneID] or 0,
        currentTaskCount = 0,
        hubPickupQuestIDs = {},
        hubTurninQuestIDs = {},
        outboundQuestIDs = {},
        outboundDestinations = {},
      }
      zoneStats[row.zoneID] = stats
    end
    if not row.later then stats.currentTaskCount = stats.currentTaskCount + 1 end
    if row.phase == "Hub stops" and tonumber(row.questID) then
      local hubQuestIDs = row.taskKind == "availableQuest"
        and stats.hubPickupQuestIDs or row.taskKind == "turnin"
        and stats.hubTurninQuestIDs or nil
      if hubQuestIDs then hubQuestIDs[tonumber(row.questID)] = true end
    elseif row.phase == "Leave this zone" then
      if tonumber(row.questID) then
        stats.outboundQuestIDs[tonumber(row.questID)] = true
      end
      if type(row.destinationZones) == "string" and row.destinationZones ~= "" then
        stats.outboundDestinations[row.destinationZones] = true
      end
    end
    if row.phase == "Come here from elsewhere" and row.readinessBlocker then
      local seen = stats.seenPendingPickups or {}
      stats.seenPendingPickups = seen
      local pendingKey = tostring(row.questID)
      if not seen[pendingKey] then
        seen[pendingKey] = true
        stats.pendingCount = stats.pendingCount + 1
        stats.pendingPickups[#stats.pendingPickups + 1] = {
          questTitle = tostring(row.quest or "Quest"):gsub("^Accept:%s*", ""),
          pickupLocation = row.location,
          pickupZones = row.sourceZones,
          pickupLevel = row.pickupLevel,
          zoneLevel = row.zoneLevel,
          currentStep = {
            label = row.stepLabel,
            statusText = row.statusText,
            progress = row.progress,
            taskKind = row.taskKind,
          },
          journeyPaths = row.journeyPaths,
        }
      end
    end
  end
  local easiestLevel, hardestLevel
  for zoneID in pairs(prepZones) do
    local stats = zoneStats[zoneID]
    if not stats then
      stats = {
        pendingCount = 0,
        pendingPickups = {},
        minimumQuestLevel = minimumQuestLevelsByZone[zoneID],
        localQuestCount = localQuestCountsByZone[zoneID] or 0,
        currentTaskCount = 0,
        hubPickupQuestIDs = {},
        hubTurninQuestIDs = {},
        outboundQuestIDs = {},
        outboundDestinations = {},
      }
      zoneStats[zoneID] = stats
    end
  end
  for _, stats in pairs(zoneStats) do
    if stats.pendingCount == 0 and stats.minimumQuestLevel then
      easiestLevel = math.min(easiestLevel or stats.minimumQuestLevel,
        stats.minimumQuestLevel)
      hardestLevel = math.max(hardestLevel or stats.minimumQuestLevel,
        stats.minimumQuestLevel)
    end
  end
  local zoneIDs = {}
  for zoneID in pairs(prepZones) do zoneIDs[#zoneIDs + 1] = zoneID end
  for _, zoneID in ipairs(zoneIDs) do
    local stats = zoneStats[zoneID]
      or {
        pendingCount = 0,
        pendingPickups = {},
        minimumQuestLevel = minimumQuestLevelsByZone[zoneID],
        localQuestCount = localQuestCountsByZone[zoneID] or 0,
        currentTaskCount = 0,
        hubPickupQuestIDs = {},
        hubTurninQuestIDs = {},
        outboundQuestIDs = {},
        outboundDestinations = {},
      }
    local mapID = tonumber(zoneID)
    local questLevelStats = mapID and zoneQuestStats[mapID]
    local laterCount = laterQuestCountsByZone[zoneID] or 0
    local status
    if completedZoneIDs[zoneID] then
      status = "complete"
    elseif isHubZone(zoneID) then
      status = "hub"
    elseif stats.pendingCount > 0 then
      status = "notReady"
    elseif laterCount > 0 and not unfinishedQuestZones[zoneID]
      and stats.currentTaskCount == 0 then
      status = "later"
    else
      status = "ready"
    end
    local greenStrength
    if status == "ready" then
      if not stats.minimumQuestLevel or not easiestLevel
        or easiestLevel == hardestLevel then
        greenStrength = 0.5
      else
        greenStrength = (hardestLevel - stats.minimumQuestLevel)
          / (hardestLevel - easiestLevel)
      end
    end
    local label
    if status == "notReady" then
      label = string.format("%s - %s", prepZones[zoneID],
        PlannerRows.ZoneNotReadyStatus(stats))
    elseif status == "complete" then
      label = string.format("%s - Complete", prepZones[zoneID])
    elseif status == "hub" then
      label = string.format("%s - Hub", prepZones[zoneID])
    elseif status == "later" then
      label = string.format("%s - Later", prepZones[zoneID])
    else
      local level = stats.minimumQuestLevel
        and string.format("min. level %g", stats.minimumQuestLevel)
        or "level unknown"
      label = string.format("%s - Ready - %s", prepZones[zoneID], level)
    end
    local colorCode
    if status == "notReady" then
      colorCode = "|cffff7777"
    elseif status == "complete" then
      colorCode = "|cffaaaaaa"
    elseif status == "hub" then
      colorCode = "|cff9ab8d5"
    elseif status == "later" then
      colorCode = "|cffe0bf78"
    else
      local strength = greenStrength or 0.5
      local red = math.floor(30 + (1 - strength) * 55)
      local green = math.floor(92 + strength * 126)
      local blue = math.floor(48 + strength * 20)
      colorCode = string.format("|cff%02x%02x%02x", red, green, blue)
    end
    zoneOptions[#zoneOptions + 1] = {
      id = zoneID,
      label = label,
      colorCode = colorCode,
      name = prepZones[zoneID],
      medianQuestLevel = type(questLevelStats) == "table"
        and questLevelStats.medianLevel or nil,
      status = status,
      pendingCount = stats.pendingCount,
      pendingPickups = stats.pendingPickups,
      minimumQuestLevel = stats.minimumQuestLevel,
      localQuestCount = stats.localQuestCount,
      laterCount = laterCount,
      hubPickupCount = (function()
        local count = 0
        for _ in pairs(stats.hubPickupQuestIDs) do count = count + 1 end
        return count
      end)(),
      hubTurninCount = (function()
        local count = 0
        for _ in pairs(stats.hubTurninQuestIDs) do count = count + 1 end
        return count
      end)(),
      outboundQuestCount = (function()
        local count = 0
        for _ in pairs(stats.outboundQuestIDs) do count = count + 1 end
        return count
      end)(),
      outboundDestinationCount = (function()
        local count = 0
        for _ in pairs(stats.outboundDestinations) do count = count + 1 end
        return count
      end)(),
      greenStrength = greenStrength,
    }
  end
  local statusOrder = { hub = 1, ready = 2, notReady = 3, later = 4, complete = 5 }
  table.sort(zoneOptions, function(first, second)
    local firstStatus = statusOrder[first.status] or 99
    local secondStatus = statusOrder[second.status] or 99
    if firstStatus ~= secondStatus then return firstStatus < secondStatus end
    if first.status ~= "complete" then
      local firstLevel = first.minimumQuestLevel or math.huge
      local secondLevel = second.minimumQuestLevel or math.huge
      if firstLevel ~= secondLevel then return firstLevel < secondLevel end
    end
    local firstName, secondName = tostring(first.name):lower(), tostring(second.name):lower()
    if firstName == secondName then return first.id < second.id end
    return firstName < secondName
  end)
  table.sort(rows, function(first, second)
    if first.zone:lower() ~= second.zone:lower() then
      return first.zone:lower() < second.zone:lower()
    end
    local firstPhase, secondPhase = phaseOrder[first.phase] or 99, phaseOrder[second.phase] or 99
    if firstPhase ~= secondPhase then
      return firstPhase < secondPhase
    end
    local firstQuest, secondQuest = first.quest:lower(), second.quest:lower()
    if firstQuest ~= secondQuest then return firstQuest < secondQuest end
    return first.taskID < second.taskID
  end)
  return rows, zoneOptions, recipeWarning
end

function PlannerRows.ReadyZoneIDsFromZones(zones)
  local readyZones = {}
  for _, zone in ipairs(type(zones) == "table" and zones or {}) do
    if type(zone) == "table" and zone.status == "ready" then
      readyZones[tostring(zone.id)] = true
    end
  end
  return readyZones
end

function PlannerRows.SelectNextStop(steps, ordering)
  local estimates = ToDo.TaskListEstimates
  local function value(task, field)
    if type(estimates) == "table" and type(estimates.Get) == "function" then
      return tonumber(estimates.Get(task, field))
    end
    return tonumber(task[field])
  end
  local function point(task)
    if type(estimates) == "table" and type(estimates.Get) == "function" then
      return estimates.Get(task, "point")
    end
    return task.point
  end
  local function validPoint(point)
    return type(point) == "table"
      and finiteNumber(tonumber(point.c))
      and finiteNumber(tonumber(point.x))
      and finiteNumber(tonumber(point.y))
  end
  local unreachable = type(ToDo.TravelTimeModel) == "table"
    and tonumber(ToDo.TravelTimeModel.UNREACHABLE_TRAVEL_TIME) or math.huge
  local selected, selectedScore
  for index, task in ipairs(type(steps) == "table" and steps or {}) do
    local actionable = type(task) == "table"
      and task.nearestBlocked ~= true
      and not TaskListOrdering.IsTaskComplete(task)
      and (task.futureQuestStage ~= true or task.preQuestCollectible == true)
      and task.futureTurnIn ~= true
      and (task.futureUntilAccepted ~= true or task.preQuestCollectible == true)
    local taskPoint = actionable and point(task)
    if actionable and validPoint(taskPoint) and task.noLocation ~= true
      and task.taskListUnmapped ~= true then
      local travelSeconds = value(task, "estimatedTravelSeconds")
      local totalSeconds = value(task, "estimatedTotalSeconds")
      local score
      if ordering == "path" then
        score = index
      elseif ordering == "travel" then
        score = travelSeconds
      else
        score = totalSeconds or travelSeconds
      end
      if finiteNumber(score) and score >= 0 and score < unreachable
        and (not selected or score < selectedScore) then
        selected = {
          task = task,
          point = taskPoint,
          travelSeconds = travelSeconds,
          totalSeconds = totalSeconds,
          ordering = ordering,
        }
        selectedScore = score
      end
    end
  end
  return selected
end

local readyZoneCacheSnapshot, readyZoneCache
function PlannerRows.GetReadyZoneIDs(snapshot)
  if type(snapshot) ~= "table" then
    return nil, "Planner task data is unavailable."
  end
  if readyZoneCacheSnapshot == snapshot and readyZoneCache then
    return readyZoneCache
  end
  local routeAnalysis = ToDo.RouteAnalysis
  local taskZoneName = type(routeAnalysis) == "table"
    and routeAnalysis.TaskZoneName or nil
  local _, zones = PlannerRows.BuildZonePrepRows(snapshot, taskZoneName)
  local readyZones = PlannerRows.ReadyZoneIDsFromZones(zones)
  readyZoneCacheSnapshot, readyZoneCache = snapshot, readyZones
  return readyZones
end

function PlannerRows.IsPlannerTaskInReadyZone(task, readyZones, taskZoneName)
  if type(readyZones) ~= "table" then return false end
  if type(taskZoneName) ~= "function" then
    local routeAnalysis = ToDo.RouteAnalysis
    taskZoneName = type(routeAnalysis) == "table"
      and routeAnalysis.TaskZoneName or nil
  end
  if type(task) == "table" and type(task.point) == "table" then
    local displayedTask = {
      point = task.point,
      dungeonRegion = task.dungeonRegion,
      dungeonRegionKey = task.dungeonRegionKey,
      dungeonName = task.dungeonName,
    }
    local displayedZones = plannerTaskZones(displayedTask, taskZoneName)
    if next(displayedZones) then
      for zoneID in pairs(displayedZones) do
        return readyZones[zoneID] == true
      end
    end
  end
  for zoneID in pairs(plannerTaskZones(task, taskZoneName)) do
    if readyZones[zoneID] == true then return true end
  end
  return false
end

function PlannerRows.BuildTabRows(snapshot, abandonQuestLevelText)
  if type(snapshot) ~= "table" or type(snapshot.tasks) ~= "table" then
    return nil, "The planner task snapshot is unavailable."
  end
  if type(abandonQuestLevelText) ~= "function" then
    return nil, "The quest-level formatter is unavailable."
  end
  local rows = {
    flight = {}, quests = {}, zonePrep = {}, abandon = {}, skills = {}, recipes = {},
    shopping = {},
  }
  local objectiveTasksByQuestID = {}
  local hasQuestTasks = false
  local firstQuestTask
  local function indexObjectiveTasks(tasks)
    for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
      local questID = type(task) == "table"
        and (validQuestID(task.questID)
          or validQuestID(task.plannedForAvailableQuestID))
      if questID then
        hasQuestTasks = true
        firstQuestTask = firstQuestTask or task
      end
      if questID and (task.kind == "objective" or task.kind == "dungeonEntry") then
        local questTasks = objectiveTasksByQuestID[questID]
        if not questTasks then
          questTasks = {}
          objectiveTasksByQuestID[questID] = questTasks
        end
        questTasks[#questTasks + 1] = task
      end
    end
  end
  indexObjectiveTasks(snapshot.tasks)
  indexObjectiveTasks(snapshot.conditionalTasks)
  local chainPresentation = ToDo.RouteTaskPresentation
  if hasQuestTasks then
    if type(chainPresentation) == "table"
      and type(chainPresentation.QuestChainLabel) == "function" then
      local _, chainError = chainPresentation.QuestChainLabel(
        firstQuestTask, objectiveTasksByQuestID)
      rows.questChainWarning = chainError
    else
      rows.questChainWarning = "Quest chain presentation is unavailable."
    end
  end
  local seenTaskIDs, sourceOrder = {}, 0
  local function addTasks(tasks, conditional)
    for _, task in ipairs(tasks or {}) do
      sourceOrder = sourceOrder + 1
      if type(task) ~= "table" or type(task.kind) ~= "string" then
        return nil, "The route planner returned a step without a task kind."
      end
      local tabID = taskTab(task.kind)
      if not tabID then
        return nil, "The planner returned an unsupported task kind: " .. tostring(task.kind)
      end
      local taskID = task.routeKey
      if type(taskID) ~= "string" or taskID == "" then
        local trace = ToDo.RouteEventTraceState
        taskID = type(trace) == "table" and type(trace.RouteItemKey) == "function"
          and trace.RouteItemKey(task)
      end
      if type(taskID) ~= "string" or taskID == "" then
        taskID = table.concat({
          task.kind,
          tostring(task.questID or task.name or sourceOrder),
        }, ":")
      end
      if not seenTaskIDs[taskID] then
        seenTaskIDs[taskID] = true
        local questID = validQuestID(task.questID)
          or validQuestID(task.plannedForAvailableQuestID)
        local questTitle = task.questTitle or task.name
        local title = task.objectiveText or task.questTitle or task.name
          or task.dungeonName or task.location or "Planner task"
        if (task.kind == "objective" or task.kind == "craftReagent" or task.kind == "craft")
          and task.questTitle and task.objectiveText then
          title = task.title or (task.questTitle .. ": " .. task.objectiveText)
        elseif task.kind == "turnin" then
          title = "Turn in: " .. tostring(task.questTitle or task.name or title)
        elseif task.kind == "availableQuest" then
          title = "Accept: " .. tostring(task.questTitle or task.name or title)
        end
        if questID and type(chainPresentation) == "table"
          and type(chainPresentation.QuestChainLabel) == "function" then
          local chainLabel, chainError = chainPresentation.QuestChainLabel(
            task, objectiveTasksByQuestID)
          if chainLabel then
            title = chainPresentation.AppendQuestChainLabel(
              title, questTitle, chainLabel)
          elseif chainError then
            rows.questChainWarning = rows.questChainWarning or chainError
          end
        end
        local routeAnalysis = ToDo.RouteAnalysis
        local location, hasLocation
        if type(routeAnalysis) == "table"
          and type(routeAnalysis.DescribePlannerTaskLocations) == "function" then
          location, hasLocation = routeAnalysis.DescribePlannerTaskLocations(task)
        else
          hasLocation = false
        end
        local unlockQuestID = tonumber(task.conditionalAvailabilityQuestID)
        local statusText = "Planner input"
        if conditional then
          statusText = unlockQuestID and ("Conditional · quest #" .. tostring(unlockQuestID))
            or "Conditional"
        end
        rows[tabID][#rows[tabID] + 1] = {
          taskID = taskID,
          questID = task.questID,
          quest = title,
          taskKind = task.kind,
          statusText = statusText,
          location = hasLocation and location or "NO LOCATION",
          hasLocation = hasLocation == true,
          progress = taskProgressText(task),
          level = taskLevelText(task),
          requirements = taskRequirementsText(task),
          sourceOrder = sourceOrder,
          plannerDetails = taskDetailsText(task),
          plannerTask = task,
        }
      end
    end
    return true
  end
  local added, addError = addTasks(snapshot.tasks, false)
  if not added then return nil, addError end
  added, addError = addTasks(snapshot.conditionalTasks, true)
  if not added then return nil, addError end
  local recipeTasks, shoppingWarning, recipeData =
    RecipeTasks.GetRecipeVendorTasks(snapshot)
  if type(recipeTasks) ~= "table" then
    return nil, shoppingWarning or "Recipe shopping data could not be loaded."
  end
  rows.recipes, rows.recipeGoalWarning =
    RecipeTasks.BuildRecipeGoalRows(recipeData or {})
  if type(rows.recipes) ~= "table" then
    return nil, rows.recipeGoalWarning or "Recipe goal data could not be loaded."
  end
  rows.shopping = RecipeTasks.BuildRecipeShoppingRows(recipeTasks)
  rows.shoppingWarning = shoppingWarning
  local routeAnalysis = ToDo.RouteAnalysis
  rows.zonePrep, rows.zonePrepZones, rows.zonePrepWarning =
    PlannerRows.BuildZonePrepRows(snapshot,
      type(routeAnalysis) == "table" and routeAnalysis.TaskZoneName, recipeData or {})
  for _, tabID in ipairs({ "flight", "quests", "skills" }) do
    local tabRows = rows[tabID]
    table.sort(tabRows, function(first, second)
      if first.hasLocation ~= second.hasLocation then
        return not first.hasLocation
      end
      return first.sourceOrder < second.sourceOrder
    end)
    for _, row in ipairs(tabRows) do row.sourceOrder = nil end
  end
  rows.excluded = PlannerRows.PreSearchExclusionRows(snapshot)
  local _, recommendations, recommendationWarning = PlannerRows.ProjectRecommendedAbandons(snapshot)
  rows.recommendationWarning = recommendationWarning
  rows.recommendationsAvailable = type(recommendations) == "table"
  rows.recommendationsEnabled = type(snapshot.planningContext) == "table"
    and snapshot.planningContext.allTasksTarget == true
  rows.recommendationCount = recommendations and #recommendations or 0
  rows.recommendations = {}
  if rows.recommendationsEnabled then
    rows.recommendations[#rows.recommendations + 1] = {
      taskID = "RECOMMENDED ABANDONS",
      quest = "Optional: abandoning frees a log slot; the plan keeps these quests",
      statusText = "Abandon manually",
    }
    for _, candidate in ipairs(recommendations or {}) do
      rows.recommendations[#rows.recommendations + 1] = {
        taskID = "Quest #" .. candidate.questID,
        questID = candidate.questID,
        abandonQuestID = candidate.questID,
        quest = candidate.title,
        taskKind = "Abandon?",
        statusText = "No objective progress",
        location = string.format("%s: %.0f yd from %s", candidate.starter,
          candidate.distance, candidate.nearbyTask),
        plannerDetails = "The route keeps this quest. If you abandon it, planning inputs are updated and the path must be rebuilt.",
      }
    end
    if not recommendations or #recommendations == 0 then
      rows.recommendations[#rows.recommendations + 1] = {
        taskID = "Recommendations",
        quest = recommendations and "No eligible nearby quests found."
          or "Could not evaluate abandon recommendations.",
        abandonDetails = recommendations
          and "Suggestions require a held quest with known zero progress, a nearby enabled pickup, complete cached stages, and current reacceptance eligibility."
          or recommendationWarning,
      }
    end
    if recommendationWarning then
      rows.recommendations[#rows.recommendations + 1] = {
        taskID = "Warning",
        quest = recommendationWarning,
        plannerDetails = recommendationWarning,
        abandonDetails = recommendationWarning,
      }
    end
  end
  if not rows.recommendationsEnabled then
    rows.abandon[1] = {
      taskID = "abandon-unavailable",
      quest = "Abandon suggestions require Complete all tasks.",
      statusText = "Unavailable",
      plannerDetails = "Load tasks with the Complete all tasks target to identify mandatory nearby work.",
    }
  elseif not rows.recommendationsAvailable then
    rows.abandon[1] = {
      taskID = "abandon-error",
      quest = "Could not evaluate abandon suggestions.",
      statusText = "Unavailable",
      plannerDetails = recommendationWarning or "Recommendation data is unavailable.",
    }
  elseif #recommendations == 0 then
    rows.abandon[1] = {
      taskID = "abandon-none",
      quest = "No eligible nearby quests found.",
      statusText = "No matches",
      plannerDetails = "No accepted quest with confirmed zero progress has a pickup within the configured radius of another logged quest's objective or hand-in.",
    }
  else
    for _, candidate in ipairs(recommendations) do
      local nearbyKind = candidate.nearbyTaskKind == "turnin" and "hand-in" or "objective"
      local nearbyQuestID = tonumber(candidate.nearbyQuestID)
      local nearbyQuest = candidate.nearbyTask or "another logged quest"
      local nearbyQuestLevel = abandonQuestLevelText(candidate.nearbyQuestLevel)
      local nearbyDescription = nearbyKind .. " for " .. nearbyQuest
        .. " (" .. nearbyQuestLevel
        .. (nearbyQuestID and ("; #" .. tostring(nearbyQuestID)) or "") .. ")"
      rows.abandon[#rows.abandon + 1] = {
        taskID = "abandon:" .. tostring(candidate.questID),
        questID = candidate.questID,
        abandonQuestID = candidate.questID,
        quest = tostring(candidate.title) .. " ("
          .. abandonQuestLevelText(candidate.questLevel) .. ")",
        taskKind = "Abandon?",
        statusText = "No objective progress",
        location = string.format("%s: %.0f yd from %s",
          candidate.starter, candidate.distance, nearbyDescription),
        plannerDetails = "Pickup is within the configured radius of logged quest work. Quest levels are not compared.",
        abandonDetails = "No objective progress. Nearby " .. nearbyDescription
          .. " is " .. string.format("%.0f yd", candidate.distance)
          .. " from this pickup. Abandoning may lose quest items; confirmation is required.",
      }
    end
  end
  return rows
end


return PlannerRows
