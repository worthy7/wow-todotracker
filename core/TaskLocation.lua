local _, ToDo = ...

local Location = {}
ToDo.TaskLocation = Location

local function finite(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

function Location.Current()
  return { kind = "current" }
end

function Location.Unknown(reason)
  local location = { kind = "unknown" }
  if type(reason) == "string" and reason ~= "" then
    location.reason = reason
  end
  return location
end

function Location.FromCandidates(points)
  if type(points) ~= "table" then
    return nil, "Task location candidates must be a table."
  end
  local candidates = {}
  for _, point in ipairs(points) do
    local continent = type(point) == "table" and tonumber(point.c)
    local x = type(point) == "table" and tonumber(point.x)
    local y = type(point) == "table" and tonumber(point.y)
    if not finite(continent) or not finite(x) or not finite(y) then
      return nil, "Task location candidates must be resolved world points."
    end
    local candidate = {}
    for key, value in pairs(point) do candidate[key] = value end
    candidate.c, candidate.x, candidate.y = continent, x, y
    candidates[#candidates + 1] = candidate
  end
  if #candidates == 0 then
    return Location.Unknown("No mapped source location is available.")
  end
  return { kind = "candidates", candidates = candidates }
end

function Location.Region(mapID, name)
  mapID = tonumber(mapID)
  if not finite(mapID) or mapID < 0 or mapID ~= math.floor(mapID) then
    return nil, "A region task location requires a valid map ID."
  end
  local location = { kind = "region", mapID = mapID }
  if type(name) == "string" and name ~= "" then location.name = name end
  return location
end

function Location.RouteFields(location)
  if type(location) ~= "table" then
    return nil, "A task location is required."
  end
  if location.kind == "current" then
    return { noLocation = true, points = {}, routeCandidates = {} }
  elseif location.kind == "unknown" then
    return { noLocation = false, points = {}, routeCandidates = {} }
  elseif location.kind == "region" then
    return {
      noLocation = false,
      locationRegionID = location.mapID,
      points = {},
      routeCandidates = {},
    }
  elseif location.kind == "candidates" then
    if type(location.candidates) ~= "table" or #location.candidates == 0 then
      return nil, "Candidate task locations must contain at least one world point."
    end
    local candidates, candidateError = Location.FromCandidates(location.candidates)
    if not candidates or candidates.kind ~= "candidates" then
      return nil, candidateError or "Candidate task locations are invalid."
    end
    return {
      noLocation = false,
      point = candidates.candidates[1],
      points = candidates.candidates,
      routeCandidates = candidates.candidates,
    }
  end
  return nil, "Unsupported task location kind: " .. tostring(location.kind)
end
