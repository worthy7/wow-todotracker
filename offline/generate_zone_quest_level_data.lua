local Service = dofile("offline\\planner_service.lua")
local runtime = assert(Service.NewRuntime, "Planner service runtime is unavailable.")()
local catalog = runtime:get_world_catalog(1, 200, true, true)
assert(type(catalog) == "table" and type(catalog.tasks) == "table",
  "World catalog did not return quest tasks.")

local HUB_MIN_MEDIAN_LEVEL = 25
local HUB_MIN_POPULATION_STANDARD_DEVIATION = 15
local zones, excludedMaps, pickupQuestIDs = {}, {}, {}

local function validMapID(value)
  local mapID = tonumber(value)
  if mapID and mapID > 0 and mapID == math.floor(mapID) then
    return mapID
  end
end

local function addQuest(zone, questID, level)
  local questLevel = level and level > 0 and level or false
  local existing = zone.quests[questID]
  if existing == nil then
    zone.quests[questID] = questLevel
  elseif existing ~= questLevel then
    error("Quest " .. tostring(questID) .. " has conflicting levels in one zone.")
  end
end

for _, task in ipairs(catalog.tasks) do
  if task.kind == "pickup" then
    local questID = tonumber(task.questID)
    assert(questID and questID > 0 and questID == math.floor(questID),
      "A quest pickup has no valid quest ID.")
    pickupQuestIDs[questID] = true
    local hasMappedPoint = false
    local level = tonumber(task.questLevel)
    for _, point in ipairs(type(task.points) == "table" and task.points or {}) do
      local mapID = type(point) == "table" and validMapID(point[4])
      if mapID then
        hasMappedPoint = true
        local name = catalog.zoneNames and catalog.zoneNames[tostring(mapID)]
        if type(name) == "string" and name ~= "" then
          local zone = zones[mapID]
          if not zone then
            zone = { name = name, quests = {} }
            zones[mapID] = zone
          elseif zone.name ~= name then
            error("Map " .. tostring(mapID) .. " has conflicting names.")
          end
          addQuest(zone, questID, level)
        else
          local excluded = excludedMaps[mapID]
          if not excluded then
            excluded = {}
            excludedMaps[mapID] = excluded
          end
          excluded[questID] = true
        end
      end
    end
    assert(hasMappedPoint,
      "Quest " .. tostring(questID) .. " has no pickup point with a UI map ID.")
  end
end

local function zoneStats(zone)
  local levels, unknownCount = {}, 0
  for _, level in pairs(zone.quests) do
    if type(level) == "number" then
      levels[#levels + 1] = level
    else
      unknownCount = unknownCount + 1
    end
  end
  table.sort(levels)
  assert(#levels > 0, "A named zone has no known quest levels.")

  local sum = 0
  for _, level in ipairs(levels) do sum = sum + level end
  local mean = sum / #levels
  local squaredDifferences = 0
  for _, level in ipairs(levels) do
    squaredDifferences = squaredDifferences + (level - mean) ^ 2
  end

  local middle = (#levels + 1) / 2
  local median
  if middle == math.floor(middle) then
    median = levels[middle]
  else
    local lower = math.floor(middle)
    median = (levels[lower] + levels[lower + 1]) / 2
  end

  return {
    questCount = #levels + unknownCount,
    knownLevelCount = #levels,
    unknownLevelCount = unknownCount,
    medianLevel = median,
    populationStandardDeviation = math.sqrt(squaredDifferences / #levels),
  }
end

local zoneIDs = {}
for mapID in pairs(zones) do zoneIDs[#zoneIDs + 1] = mapID end
table.sort(zoneIDs)
assert(#zoneIDs > 0, "No named quest-start zones were found.")

local pickupQuestCount = 0
for _ in pairs(pickupQuestIDs) do pickupQuestCount = pickupQuestCount + 1 end
local excludedMapIDs = {}
for mapID in pairs(excludedMaps) do excludedMapIDs[#excludedMapIDs + 1] = mapID end
table.sort(excludedMapIDs)

local lines = {
  "local _, ToDo = ...",
  "ToDo = ToDo or {}",
  "ToDo.ZoneQuestLevelData = {",
  '  source = "QuestieDB pickup locations projected to UI map IDs; MapWise map labels",',
  '  standardDeviation = "population",',
  "  hubThresholds = {",
  "    medianLevel = " .. tostring(HUB_MIN_MEDIAN_LEVEL) .. ",",
  "    populationStandardDeviation = "
    .. tostring(HUB_MIN_POPULATION_STANDARD_DEVIATION) .. ",",
  "  },",
  "  excludedMapQuestCounts = {",
}

for _, mapID in ipairs(excludedMapIDs) do
  local count = 0
  for _ in pairs(excludedMaps[mapID]) do count = count + 1 end
  lines[#lines + 1] = string.format("    [%d] = %d,", mapID, count)
end

lines[#lines + 1] = "  },"
lines[#lines + 1] = "  zones = {"
for _, mapID in ipairs(zoneIDs) do
  local zone = zones[mapID]
  local stats = zoneStats(zone)
  lines[#lines + 1] = string.format(
    "    [%d] = { name = %q, questCount = %d, knownLevelCount = %d, "
      .. "unknownLevelCount = %d, medianLevel = %.1f, "
      .. "populationStandardDeviation = %.2f },",
    mapID, zone.name, stats.questCount, stats.knownLevelCount,
    stats.unknownLevelCount, stats.medianLevel,
    stats.populationStandardDeviation)
end
lines[#lines + 1] = "  },"
lines[#lines + 1] = "}"
lines[#lines + 1] = ""

local outputPath = "game\\ZoneQuestLevelData.lua"
local output = assert(io.open(outputPath, "wb"))
assert(output:write(table.concat(lines, "\n")))
assert(output:close())

print(string.format("Wrote %d map records from %d pickup quests to %s.",
  #zoneIDs, pickupQuestCount, outputPath))
for _, mapID in ipairs(excludedMapIDs) do
  local count = 0
  for _ in pairs(excludedMaps[mapID]) do count = count + 1 end
  print(string.format("Excluded %d starts on unnamed UI map %d.", count, mapID))
end
