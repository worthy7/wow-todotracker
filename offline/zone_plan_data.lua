local json = require("json")

local function build(profiles, zoneQuestLevelData)
  if type(profiles) ~= "table"
    or type(profiles.byMapID) ~= "table"
    or type(profiles.byDungeonName) ~= "table"
    or type(profiles.assumptions) ~= "table"
  then
    error("Generated zone-plan profiles have an invalid structure.", 0)
  end
  if type(zoneQuestLevelData) ~= "table"
    or type(zoneQuestLevelData.zones) ~= "table"
    or type(zoneQuestLevelData.hubThresholds) ~= "table"
    or type(zoneQuestLevelData.hubThresholds.medianLevel) ~= "number"
    or type(zoneQuestLevelData.hubThresholds.populationStandardDeviation)
      ~= "number"
  then
    error("Generated zone quest-level data has an invalid structure.", 0)
  end

  local result = {
    schemaVersion = 1,
    profile = profiles.profile,
    assumptions = profiles.assumptions,
    zones = {},
  }

  local function addPlan(areaType, id, profile)
    if type(profile) ~= "table" or type(profile.name) ~= "string"
      or type(profile.planSteps) ~= "table"
      or type(profile.questTitles) ~= "table"
    then
      error("Generated zone-plan profile is incomplete: "
        .. tostring(id), 0)
    end
    if #profile.planSteps == 0 then return end

    local plan = {
      id = areaType == "zone" and ("map:" .. tostring(id))
        or ("dungeon:" .. tostring(id)),
      areaType = areaType,
      name = profile.name,
      mapID = areaType == "zone" and tonumber(id) or nil,
      actionCount = profile.actionCount,
      seedWalkingSeconds = profile.seedWalkingSeconds,
      estimatedWalkingSeconds = profile.estimatedWalkingSeconds,
      steps = {},
    }
    if plan.mapID then
      local zoneStats = zoneQuestLevelData.zones[plan.mapID]
      if zoneStats then
        if type(zoneStats.medianLevel) ~= "number"
          or type(zoneStats.populationStandardDeviation) ~= "number"
        then
          error("Generated zone quest-level data is incomplete: "
            .. tostring(plan.mapID), 0)
        end
        plan.medianLevel = zoneStats.medianLevel
        plan.isHub = zoneStats.medianLevel
            >= zoneQuestLevelData.hubThresholds.medianLevel
          and zoneStats.populationStandardDeviation
            >= zoneQuestLevelData.hubThresholds.populationStandardDeviation
      end
    end
    for rank, step in ipairs(profile.planSteps) do
      if type(step) ~= "table" or type(step[1]) ~= "string"
        or type(step[2]) ~= "string" or type(step[3]) ~= "number"
        or type(step[4]) ~= "number" or type(step[5]) ~= "number"
        or type(step[6]) ~= "number"
      then
        error("Generated zone-plan step is incomplete: "
          .. tostring(id) .. " step " .. tostring(rank), 0)
      end
      local questID = step[3]
      plan.steps[#plan.steps + 1] = {
        rank = rank,
        identity = step[1],
        actionKind = step[2],
        questID = questID,
        questTitle = profile.questTitles[tostring(questID)]
          or ("Quest " .. tostring(questID)),
        point = { c = step[4], x = step[5], y = step[6] },
      }
    end
    json.util.InitArray(plan.steps)
    result.zones[#result.zones + 1] = plan
  end

  for id, profile in pairs(profiles.byMapID) do
    addPlan("zone", id, profile)
  end
  for name, profile in pairs(profiles.byDungeonName) do
    addPlan("dungeon", name, profile)
  end
  table.sort(result.zones, function(left, right)
    if left.medianLevel ~= right.medianLevel then
      if left.medianLevel == nil then return false end
      if right.medianLevel == nil then return true end
      return left.medianLevel < right.medianLevel
    end
    if left.areaType ~= right.areaType then
      return left.areaType == "zone"
    end
    local leftName, rightName = left.name:lower(), right.name:lower()
    if leftName ~= rightName then return leftName < rightName end
    return left.id < right.id
  end)
  json.util.InitArray(result.zones)
  return result
end

local function load(path, zoneQuestLevelDataPath)
  local chunk, loadError = loadfile(path)
  if not chunk then
    error("Could not load generated zone-plan profiles: "
      .. tostring(loadError), 0)
  end
  local addonData = {}
  local loaded, loadResult = pcall(chunk, nil, addonData)
  if not loaded then
    error("Could not evaluate generated zone-plan profiles: "
      .. tostring(loadResult), 0)
  end

  local zoneDataChunk, zoneDataLoadError = loadfile(zoneQuestLevelDataPath)
  if not zoneDataChunk then
    error("Could not load generated zone quest-level data: "
      .. tostring(zoneDataLoadError), 0)
  end
  local zoneData = {}
  local zoneDataLoaded, zoneDataResult =
    pcall(zoneDataChunk, nil, zoneData)
  if not zoneDataLoaded then
    error("Could not evaluate generated zone quest-level data: "
      .. tostring(zoneDataResult), 0)
  end
  return build(addonData.ZonePlanProfiles, zoneData.ZoneQuestLevelData)
end

return {
  Build = build,
  Load = load,
}
