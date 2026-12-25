local _, ToDo = ...
ToDo = ToDo or {}

local ManualObjectiveMap = {}
ToDo.ManualObjectiveMap = ManualObjectiveMap

local MARKER_TYPE = "ToDoTrackerManualObjective"
local activeKey
local activeMap
local activeMarkerIDs = {}

local function clearMarkers()
  if next(activeMarkerIDs) == nil then
    activeKey = nil
    activeMap = nil
    return true, false
  end
  if type(activeMap) ~= "table"
    or type(activeMap.UnloadManualFrames) ~= "function" then
    return false, "Questie cannot remove ToDoTracker's objective map markers."
  end

  local remaining, failures = {}, {}
  for id in pairs(activeMarkerIDs) do
    local ok, failure = pcall(activeMap.UnloadManualFrames,
      activeMap, id, MARKER_TYPE)
    if ok then
      remaining[id] = nil
    else
      remaining[id] = true
      failures[#failures + 1] = tostring(failure)
    end
  end
  activeMarkerIDs = remaining
  if #failures > 0 then
    return false, "Questie could not remove ToDoTracker's objective map markers: "
      .. table.concat(failures, "; ")
  end

  activeKey = nil
  activeMap = nil
  return true, true
end

local function questieModule(loader, name)
  if type(loader) ~= "table" or type(loader.ImportModule) ~= "function" then
    return nil, "Questie's " .. name .. " module is unavailable."
  end
  local ok, module = pcall(loader.ImportModule, loader, name)
  if not ok then
    return nil, "Questie could not load " .. name .. ": " .. tostring(module)
  end
  if type(module) ~= "table" then
    return nil, "Questie's " .. name .. " module is unavailable."
  end
  return module
end

local function objectiveKey(questID, objectiveIndex)
  return tostring(questID) .. ":" .. tostring(objectiveIndex)
end

local function mapData(step, questID, spawnData)
  local questTitle = type(step.questTitle) == "string" and step.questTitle
    or "Quest " .. tostring(questID)
  local objectiveText = type(step.objectiveText) == "string"
      and step.objectiveText
    or type(step.description) == "string" and step.description
    or ""
  local title = questTitle
  if objectiveText ~= "" then title = title .. " - " .. objectiveText end
  local targetName = type(spawnData.Name) == "string" and spawnData.Name ~= ""
    and spawnData.Name or "Objective target"
  local getIconScale = spawnData.GetIconScale
  if type(getIconScale) ~= "function" then
    getIconScale = function() return 0.7 end
  end

  return {
    id = tonumber(spawnData.Id),
    Name = targetName,
    Icon = spawnData.Icon,
    Type = "manual",
    IsObjectiveNote = false,
    GetIconScale = getIconScale,
    ManualTooltipData = {
      Title = title,
      Body = {
        { "Quest: ", questTitle },
        { "Objective: ", objectiveText },
        { "Target: ", targetName },
      },
      disableShiftToRemove = true,
    },
  }
end

function ManualObjectiveMap.Sync(step)
  if type(step) ~= "table" or step.kind ~= "objective" then
    return clearMarkers()
  end

  local questID = tonumber(step.questID)
  local objectiveIndex = tonumber(step.questObjectiveIndex)
  if not questID or not objectiveIndex then
    return clearMarkers()
  end
  local key = objectiveKey(questID, objectiveIndex)
  if activeKey == key then return true, false end

  local cleared, clearError = clearMarkers()
  if not cleared then return false, clearError end

  local sources = ToDo.QuestieSources
  if type(sources) ~= "table" or type(sources.TrackerObjective) ~= "function" then
    return false, "ToDoTracker's Questie objective data helper is unavailable."
  end
  local objective, objectiveError =
    sources.TrackerObjective(questID, objectiveIndex)
  if type(objective) ~= "table" then
    return false, objectiveError or "Questie's tracker has no matching objective."
  end
  if objective.Completed == true then return true, false end

  local enrichment = type(objective.enrichment) == "table"
      and objective.enrichment or objective
  local spawnList = enrichment.spawnList or objective.spawnList
  if type(spawnList) ~= "table" then
    return false, "Questie's tracked objective has no spawn locations."
  end

  local loader = ToDo.Ports.Get("questie")
  local questieMap, mapError = questieModule(loader, "QuestieMap")
  if not questieMap then return false, mapError end
  if type(questieMap.DrawManualIcon) ~= "function"
    or type(questieMap.UnloadManualFrames) ~= "function" then
    return false, "Questie's objective map marker APIs are unavailable."
  end
  local phasing, phaseError = questieModule(loader, "Phasing")
  if not phasing then return false, phaseError end
  if type(phasing.IsSpawnVisible) ~= "function" then
    return false, "Questie's spawn phase visibility API is unavailable."
  end

  activeKey = key
  activeMap = questieMap
  activeMarkerIDs = {}
  local drawn = 0
  for _, spawnData in pairs(spawnList) do
    local spawnID = type(spawnData) == "table" and tonumber(spawnData.Id)
    local spawns = type(spawnData) == "table" and spawnData.Spawns
    if spawnID and spawnID ~= 0 and spawnID == math.floor(spawnID)
      and type(spawns) == "table" then
      for rawAreaID, areaSpawns in pairs(spawns) do
        local areaID = tonumber(rawAreaID)
        if areaID and areaID > 0 and type(areaSpawns) == "table" then
          for _, spawn in pairs(areaSpawns) do
            if type(spawn) == "table" then
              local x, y = tonumber(spawn[1]), tonumber(spawn[2])
              if x and y and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
                local phaseOK, visible = pcall(
                  phasing.IsSpawnVisible, spawn[3])
                if not phaseOK then
                  local _, cleanupError = clearMarkers()
                  local message = "Questie could not check objective spawn visibility: "
                    .. tostring(visible)
                  if cleanupError then message = message .. " " .. cleanupError end
                  return false, message
                end
                if visible then
                  activeMarkerIDs[spawnID] = true
                  local data = mapData(step, questID, spawnData)
                  local drawOK, icon, minimapIcon = pcall(
                    questieMap.DrawManualIcon, questieMap, data,
                    areaID, x, y, MARKER_TYPE)
                  if not drawOK then
                    local _, cleanupError = clearMarkers()
                    local message = "Questie could not draw an objective location: "
                      .. tostring(icon)
                    if cleanupError then message = message .. " " .. cleanupError end
                    return false, message
                  end
                  if icon or minimapIcon then drawn = drawn + 1 end
                end
              end
            end
          end
        end
      end
    end
  end

  if drawn == 0 then
    local _, cleanupError = clearMarkers()
    local message = "Questie's tracked objective has no usable map locations."
    if cleanupError then message = message .. " " .. cleanupError end
    return false, message
  end
  return true, true
end
