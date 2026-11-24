-- Delta encoding for optimized-route state snapshots.
--
-- A full plan can contain thousands of steps. The first snapshot is sent in
-- full; every later snapshot is { deltaFrom = previousIndex (0-based), delta,
-- questLog?, itemNames? } where delta = { set, unset, entryChanges } lists
-- the changed top-level state fields and, for ID-keyed maps, only the changed
-- entries. (json_output forces some key names, such as "maps", to arrays.)
-- questLog and itemNames are omitted when unchanged. Step exports are not
-- sent: the browser re-encodes the rebuilt state on demand.

local Deltas = {}

-- ID-keyed state maps diffed per entry instead of being resent whole.
local MAP_FIELDS = {
  quests = true, completedQuests = true, questObjectives = true,
  questReadyToTurnIn = true, bags = true, bank = true,
  knownFlightPaths = true, flightPathStatuses = true, skills = true,
  knownSpells = true, knownRecipes = true,
}

local function serialize(value, output)
  local kind = type(value)
  if kind == "table" then
    local keys = {}
    for key in pairs(value) do keys[#keys + 1] = key end
    table.sort(keys, function(left, right)
      local leftKind, rightKind = type(left), type(right)
      if leftKind ~= rightKind then return leftKind < rightKind end
      return left < right
    end)
    output[#output + 1] = "{"
    for _, key in ipairs(keys) do
      serialize(key, output)
      output[#output + 1] = "="
      serialize(value[key], output)
      output[#output + 1] = ","
    end
    output[#output + 1] = "}"
  elseif kind == "string" then
    output[#output + 1] = string.format("%q", value)
  elseif kind == "number" then
    output[#output + 1] = string.format("%.17g", value)
  else
    output[#output + 1] = tostring(value)
  end
  return output
end

local function signature(value)
  if type(value) ~= "table" then return value end
  return table.concat(serialize(value, {}))
end

local function wireKey(key)
  if type(key) == "number" then return string.format("%.0f", key) end
  return key
end

local function mapSignatures(map)
  local signatures = {}
  for key, entry in pairs(map) do signatures[key] = signature(entry) end
  return signatures
end

-- Returns a tracker whose Next(snapshot) yields the wire entry for each
-- successive full snapshot ({ state, questLog, itemNames }).
function Deltas.NewTracker()
  local fields, maps, questLog, itemNames
  local count = 0
  local tracker = {}

  function tracker.Next(snapshot)
    local state = snapshot.state
    count = count + 1
    if count == 1 then
      fields, maps = {}, {}
      for field, value in pairs(state) do
        if MAP_FIELDS[field] and type(value) == "table" then
          maps[field] = mapSignatures(value)
        else
          fields[field] = signature(value)
        end
      end
      questLog = signature(snapshot.questLog)
      itemNames = signature(snapshot.itemNames)
      return snapshot
    end

    local set, unset, mapChanges = {}, {}, {}
    local names = {}
    for field in pairs(fields) do names[field] = true end
    for field in pairs(maps) do names[field] = true end
    for field in pairs(state) do names[field] = true end
    for field in pairs(names) do
      local value = state[field]
      if MAP_FIELDS[field] and type(value) == "table" and maps[field] then
        local before, after = maps[field], {}
        local entrySet, entryUnset = {}, {}
        for key, entry in pairs(value) do
          local entrySignature = signature(entry)
          after[key] = entrySignature
          if before[key] ~= entrySignature then entrySet[wireKey(key)] = entry end
        end
        for key in pairs(before) do
          if after[key] == nil then entryUnset[#entryUnset + 1] = wireKey(key) end
        end
        maps[field] = after
        if next(entrySet) or entryUnset[1] then
          mapChanges[field] = {
            set = next(entrySet) and entrySet or nil,
            unset = entryUnset[1] and entryUnset or nil,
          }
        end
      elseif MAP_FIELDS[field] and type(value) == "table" then
        fields[field] = nil
        maps[field] = mapSignatures(value)
        set[field] = value
      else
        local wasMap = maps[field] ~= nil
        maps[field] = nil
        local valueSignature = signature(value)
        if value == nil then
          if wasMap or fields[field] ~= nil then unset[#unset + 1] = field end
        elseif wasMap or fields[field] ~= valueSignature then
          set[field] = value
        end
        fields[field] = valueSignature
      end
    end

    local delta = {
      set = next(set) and set or nil,
      unset = unset[1] and unset or nil,
      entryChanges = next(mapChanges) and mapChanges or nil,
    }
    local entry = { deltaFrom = count - 2, delta = next(delta) and delta or nil }
    local logSignature = signature(snapshot.questLog)
    if logSignature ~= questLog then
      entry.questLog = snapshot.questLog
      questLog = logSignature
    end
    local namesSignature = signature(snapshot.itemNames)
    if namesSignature ~= itemNames then
      entry.itemNames = snapshot.itemNames
      itemNames = namesSignature
    end
    return entry
  end

  return tracker
end

local function localKey(key)
  if type(key) == "string" and key:match("^-?%d+$") then
    local number = tonumber(key)
    if number and string.format("%.0f", number) == key then return number end
  end
  return key
end

local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for key, entry in pairs(value) do result[key] = entry end
  return result
end

-- Rebuilds full { state, questLog, itemNames } snapshots from a wire list.
-- Unchanged nested tables are shared between the rebuilt snapshots.
function Deltas.Expand(list)
  local expanded = {}
  for index, entry in ipairs(list or {}) do
    if index == 1 or type(entry) ~= "table" or entry.deltaFrom == nil then
      expanded[index] = entry
    else
      local base = expanded[entry.deltaFrom + 1]
      if type(base) ~= "table" or type(base.state) ~= "table" then
        error("Route state delta " .. index .. " has no base snapshot.", 0)
      end
      local delta = entry.delta or {}
      local state = copy(base.state)
      for field, value in pairs(delta.set or {}) do state[field] = value end
      for _, field in ipairs(delta.unset or {}) do state[field] = nil end
      for field, change in pairs(delta.entryChanges or {}) do
        local map = copy(state[field] or {})
        for key, value in pairs(change.set or {}) do map[localKey(key)] = value end
        for _, key in ipairs(change.unset or {}) do map[localKey(key)] = nil end
        state[field] = map
      end
      expanded[index] = {
        state = state,
        questLog = entry.questLog or base.questLog,
        itemNames = entry.itemNames or base.itemNames,
      }
    end
  end
  return expanded
end

-- True when an entry is a valid wire delta for position index (1-based).
function Deltas.IsDeltaEntry(entry, index)
  return type(entry) == "table" and type(entry.deltaFrom) == "number"
    and entry.deltaFrom == math.floor(entry.deltaFrom)
    and entry.deltaFrom >= 0 and entry.deltaFrom < index - 1
    and (entry.delta == nil or type(entry.delta) == "table")
end

return Deltas
