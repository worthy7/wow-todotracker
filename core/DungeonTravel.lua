local _, ToDo = ...
ToDo = ToDo or {}

local DungeonTravel = {}
ToDo.DungeonTravel = DungeonTravel

local ENTRY_SECONDS = 40 * 60
local wrappers = setmetatable({}, { __mode = "k" })

local function copy(value)
  local result = {}
  for key, item in pairs(value) do result[key] = item end
  return result
end

local function validPoint(point)
  return type(point) == "table" and type(point.c) == "number"
    and type(point.x) == "number" and type(point.y) == "number"
end

function DungeonTravel.Wrap(travelTime)
  if type(travelTime) ~= "function" then return travelTime end
  if wrappers[travelTime] then return wrappers[travelTime] end
  local wrapped = function(from, to, ...)
    local fromRegion = type(from) == "table" and from.dungeonRegionKey
    local toRegion = type(to) == "table" and to.dungeonRegionKey
    if fromRegion and fromRegion == toRegion then return 0 end
    local seconds = travelTime(from, to, ...)
    if type(seconds) ~= "number" then return seconds end
    return seconds + (toRegion and ENTRY_SECONDS or 0)
  end
  wrappers[travelTime], wrappers[wrapped] = wrapped, wrapped
  return wrapped
end

local function entrances(entry)
  if validPoint(entry.point) then return { entry.point } end
  local points = {}
  for _, point in ipairs(entry.points or {}) do
    if validPoint(point) then points[#points + 1] = point end
  end
  return points
end

function DungeonTravel.Prepare(stops, regions)
  regions = regions or {}
  for _, stop in ipairs(stops or {}) do
    if stop.kind == "dungeonEntry" and type(stop.routeKey) == "string" then
      regions[stop.routeKey] = stop
    end
  end
  local result = {}
  for key, value in pairs(stops or {}) do
    if type(key) ~= "number" then result[key] = value end
  end
  for _, stop in ipairs(stops or {}) do
    if stop.kind ~= "dungeonEntry" and stop.kind ~= "dungeonExit" then
      local required, region = {}, nil
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        local entry = regions[key]
        if entry then
          if region and region ~= entry then
            return nil, "A task cannot belong to multiple dungeons."
          end
          region = entry
        else
          required[#required + 1] = key
        end
      end
      if region then
        local anchorPoints = entrances(region)
        if #anchorPoints == 0 then
          return nil, "The dungeon entrance position is unavailable for "
            .. tostring(region.dungeonName or region.routeKey) .. "."
        end
        local converted, points, seen = copy(stop), {}, {}
        local targets = stop.point and { stop.point } or stop.points or {}
        if #targets == 0 then targets = { false } end
        local anchor = anchorPoints[1]
        for _, target in ipairs(targets) do
          local targetKey = target and table.concat({
            tostring(target.recordID or ""), tostring(target.targetName or ""),
            tostring(target.itemSourceCategory or ""), tostring(target.questID or ""),
            tostring(target.locationEntityType or ""),
          }, "|") or ""
          if not seen[targetKey] then
            seen[targetKey] = true
            local point = copy(anchor)
            point.dungeonRegionKey = region.routeKey
            point.dungeonName = region.dungeonName
            point.questID = target and target.questID or nil
            point.questTitle = target and target.questTitle or nil
            point.locationEntityType = target and target.locationEntityType or nil
            if target then
              point.recordID = target.recordID
              point.targetName = target.targetName
              point.itemSourceCategory = target.itemSourceCategory
            else
              point.recordID = nil
              point.targetName = nil
              point.itemSourceCategory = nil
            end
            points[#points + 1] = point
          end
        end
        converted.requiredStopKeys = #required > 0 and required or nil
        converted.dungeonRegionKey = region.routeKey
        converted.dungeonName = region.dungeonName
        converted.noLocation = nil
        converted.point = #points == 1 and points[1] or nil
        converted.points = points
        converted.routeCandidates = points
        converted.details = {}
        for _, detail in ipairs(stop.details or {}) do
          converted.details[#converted.details + 1] = detail
        end
        converted.details[#converted.details + 1] =
          "The map point is the outside entrance; the interior location is approximate."
        result[#result + 1] = converted
      else
        result[#result + 1] = stop
      end
    end
  end
  return result, nil, regions
end

function DungeonTravel.Origin(origin, regions, stops)
  if type(origin) ~= "table" or type(origin.dungeonKey) ~= "string" then return origin end
  if origin.dungeonRegionKey then return origin end
  local key = "dungeon-entry:" .. origin.dungeonKey
  local function normalized(name)
    return type(name) == "string" and name:lower():gsub("^the%s+", "")
  end
  local exactMatch, nameMatch
  for entryKey, entry in pairs(regions or {}) do
    if entry.dungeonKey == origin.dungeonKey then exactMatch = entryKey; break end
    if normalized(origin.dungeonName)
      and normalized(origin.dungeonName) == normalized(entry.dungeonName) then
      nameMatch = entryKey
    end
  end
  for _, stop in ipairs(stops or {}) do
    if stop.dungeonRegionKey and normalized(origin.dungeonName)
      and normalized(origin.dungeonName) == normalized(stop.dungeonName) then
      nameMatch = stop.dungeonRegionKey
      break
    end
  end
  key = exactMatch or nameMatch or key
  local point = copy(origin)
  point.dungeonRegionKey = key
  return point
end
