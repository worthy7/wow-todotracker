local _, ToDo = ...
ToDo = ToDo or {}

local State = {}
ToDo.FakeWoWState = State

local LEGACY_PREFIX = "TTFW1:"
local PREFIX = "TTFW2:"
local MAX_ENCODED_LENGTH = 2 * 1024 * 1024
local JSON_NULL = {}
local BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local BASE64_VALUES = {}
for index = 1, #BASE64_ALPHABET do
  BASE64_VALUES[BASE64_ALPHABET:sub(index, index)] = index - 1
end

local STATE_FIELDS = {
  "level", "faction", "class", "classMask", "race", "raceMask", "inCombat",
  "mapPosition", "worldPosition",
  "quests", "completedQuests", "questObjectives", "questReadyToTurnIn",
  "bags", "bank", "knownFlightPaths", "flightPathStatuses",
  "skills", "knownSpells", "knownRecipes", "recipeCatalog", "professions", "professionSlots",
  "classTrainerSpellsDue", "xpState", "xpCaptureWarning", "plannerSettings",
}

local function finiteNumber(value)
  return type(value) == "number" and value - value == 0
end

local function isMapPosition(value)
  return type(value) == "table"
    and finiteNumber(value.mapID) and value.mapID > 0
    and finiteNumber(value.x) and value.x >= 0 and value.x <= 1
    and finiteNumber(value.y) and value.y >= 0 and value.y <= 1
end

local function legacyWorldPosition(value)
  if type(value) ~= "table" or not finiteNumber(value.mapID)
    or not finiteNumber(value.x) or not finiteNumber(value.y) then
    error("FakeWoW state position requires finite mapID, x, and y values", 0)
  end
  return { c = value.mapID, x = value.x, y = value.y, zone = value.zone }
end

local function encodeString(value)
  local chunks = { '"' }
  for index = 1, #value do
    local byte = value:byte(index)
    if byte == 34 then
      chunks[#chunks + 1] = '\\"'
    elseif byte == 92 then
      chunks[#chunks + 1] = "\\\\"
    elseif byte == 8 then
      chunks[#chunks + 1] = "\\b"
    elseif byte == 9 then
      chunks[#chunks + 1] = "\\t"
    elseif byte == 10 then
      chunks[#chunks + 1] = "\\n"
    elseif byte == 12 then
      chunks[#chunks + 1] = "\\f"
    elseif byte == 13 then
      chunks[#chunks + 1] = "\\r"
    elseif byte < 32 then
      chunks[#chunks + 1] = string.format("\\u%04x", byte)
    else
      chunks[#chunks + 1] = string.char(byte)
    end
  end
  chunks[#chunks + 1] = '"'
  return table.concat(chunks)
end

local function arrayLength(value)
  local count, maximum = 0, 0
  for key in pairs(value) do
    if type(key) ~= "number" or key < 1 or key ~= math.floor(key) then
      return nil
    end
    count = count + 1
    if key > maximum then maximum = key end
  end
  if count == maximum then return maximum end
end

local function encodeValue(value, ancestors, depth)
  if depth > 64 then error("state nesting exceeds the supported depth", 0) end
  local kind = type(value)
  if kind == "nil" then
    error("state contains an unsupported nil value", 0)
  elseif kind == "boolean" then
    return value and "true" or "false"
  elseif kind == "number" then
    if not finiteNumber(value) then error("state contains a non-finite number", 0) end
    return (string.format("%.17g", value):gsub(",", "."))
  elseif kind == "string" then
    return encodeString(value)
  elseif kind ~= "table" then
    error("state contains an unsupported " .. kind .. " value", 0)
  end

  if ancestors[value] then error("state contains a cycle", 0) end
  ancestors[value] = true
  local length = arrayLength(value)
  local output = {}
  if length then
    for index = 1, length do
      output[index] = encodeValue(value[index], ancestors, depth + 1)
    end
    ancestors[value] = nil
    return "[" .. table.concat(output, ",") .. "]"
  end

  local keys, normalized, seenKeys = {}, {}, {}
  for key, entry in pairs(value) do
    if type(key) == "number" then
      if not finiteNumber(key) or key ~= math.floor(key) then
        error("state contains a non-integer numeric key", 0)
      end
      key = string.format("%.0f", key)
    elseif type(key) ~= "string" then
      error("state contains an unsupported table key", 0)
    end
    if seenKeys[key] then error("state contains colliding table keys", 0) end
    seenKeys[key] = true
    normalized[key] = entry
    keys[#keys + 1] = key
  end
  table.sort(keys)
  for index, key in ipairs(keys) do
    output[index] = encodeString(key) .. ":" .. encodeValue(normalized[key], ancestors, depth + 1)
  end
  ancestors[value] = nil
  return "{" .. table.concat(output, ",") .. "}"
end

local function projectState(source)
  if type(source) ~= "table" then error("FakeWoW state must be a table", 0) end
  local state = {}
  for _, field in ipairs(STATE_FIELDS) do
    if source[field] ~= nil then state[field] = source[field] end
  end
  if source.position ~= nil then
    if source.mapPosition ~= nil or source.worldPosition ~= nil then
      error("FakeWoW state cannot mix legacy and explicit position fields", 0)
    end
    if isMapPosition(source.position) then
      state.mapPosition = source.position
    else
      state.worldPosition = legacyWorldPosition(source.position)
    end
  end
  if not finiteNumber(state.level) or state.level < 1
    or state.level ~= math.floor(state.level) then
    error("FakeWoW state level must be a positive integer", 0)
  end
  if type(state.faction) ~= "string" or state.faction == "" then
    error("FakeWoW state faction must be a string", 0)
  end
  if state.class ~= nil and type(state.class) ~= "string" then
    error("FakeWoW state class must be a string", 0)
  end
  if state.classMask ~= nil and (not finiteNumber(state.classMask)
    or state.classMask < 0 or state.classMask ~= math.floor(state.classMask)) then
    error("FakeWoW state classMask must be a nonnegative integer", 0)
  end
  if state.raceMask ~= nil and (not finiteNumber(state.raceMask)
    or state.raceMask < 0 or state.raceMask ~= math.floor(state.raceMask)) then
    error("FakeWoW state raceMask must be a nonnegative integer", 0)
  end
  if state.race ~= nil and type(state.race) ~= "string" then
    error("FakeWoW state race must be a string", 0)
  end
  if state.inCombat ~= nil and type(state.inCombat) ~= "boolean" then
    error("FakeWoW state combat flag must be a boolean", 0)
  end
  if state.mapPosition ~= nil and not isMapPosition(state.mapPosition) then
    error("FakeWoW mapPosition requires a positive mapID and normalized x/y values", 0)
  end
  if state.mapPosition and state.mapPosition.zone ~= nil
    and type(state.mapPosition.zone) ~= "string" then
    error("FakeWoW mapPosition zone must be a string", 0)
  end
  if state.worldPosition ~= nil and (type(state.worldPosition) ~= "table"
    or not finiteNumber(state.worldPosition.c)
    or not finiteNumber(state.worldPosition.x)
    or not finiteNumber(state.worldPosition.y)) then
    error("FakeWoW worldPosition requires finite c, x, and y values", 0)
  end
  if state.worldPosition and state.worldPosition.zone ~= nil
    and type(state.worldPosition.zone) ~= "string" then
    error("FakeWoW worldPosition zone must be a string", 0)
  end
  if state.mapPosition == nil and state.worldPosition == nil then
    error("FakeWoW state requires mapPosition or worldPosition", 0)
  end
  for _, field in ipairs({
    "quests", "completedQuests", "questObjectives", "questReadyToTurnIn",
    "bags", "bank", "knownFlightPaths", "flightPathStatuses", "skills",
    "knownSpells", "knownRecipes", "recipeCatalog", "professions", "professionSlots",
    "classTrainerSpellsDue", "xpState", "plannerSettings",
  }) do
    if state[field] ~= nil and type(state[field]) ~= "table" then
      error("FakeWoW state " .. field .. " must be a table", 0)
    end
  end
  if state.xpCaptureWarning ~= nil and type(state.xpCaptureWarning) ~= "string" then
    error("FakeWoW state XP capture warning must be a string", 0)
  end
  return state
end

local function base64Encode(value)
  local output = {}
  for index = 1, #value, 3 do
    local first = value:byte(index)
    local second = value:byte(index + 1)
    local third = value:byte(index + 2)
    local combined = first * 65536 + (second or 0) * 256 + (third or 0)
    output[#output + 1] = BASE64_ALPHABET:sub(math.floor(combined / 262144) % 64 + 1,
      math.floor(combined / 262144) % 64 + 1)
    output[#output + 1] = BASE64_ALPHABET:sub(math.floor(combined / 4096) % 64 + 1,
      math.floor(combined / 4096) % 64 + 1)
    output[#output + 1] = second and BASE64_ALPHABET:sub(
      math.floor(combined / 64) % 64 + 1, math.floor(combined / 64) % 64 + 1) or "="
    output[#output + 1] = third and BASE64_ALPHABET:sub(
      combined % 64 + 1, combined % 64 + 1) or "="
  end
  return table.concat(output)
end

local function base64Decode(value)
  if #value % 4 ~= 0 or value:find("[^A-Za-z0-9+/=]") then
    error("state export contains invalid Base64", 0)
  end
  local output = {}
  for index = 1, #value, 4 do
    local first, second = value:sub(index, index), value:sub(index + 1, index + 1)
    local third, fourth = value:sub(index + 2, index + 2), value:sub(index + 3, index + 3)
    local final = index + 3 == #value
    local a, b = BASE64_VALUES[first], BASE64_VALUES[second]
    local c = third == "=" and nil or BASE64_VALUES[third]
    local d = fourth == "=" and nil or BASE64_VALUES[fourth]
    if a == nil or b == nil or (third ~= "=" and c == nil)
      or (fourth ~= "=" and d == nil)
      or (third == "=" and (fourth ~= "=" or not final))
      or (fourth == "=" and not final) then
      error("state export contains invalid Base64 padding", 0)
    end
    local combined = a * 262144 + b * 4096 + (c or 0) * 64 + (d or 0)
    output[#output + 1] = string.char(math.floor(combined / 65536) % 256)
    if third ~= "=" then output[#output + 1] = string.char(math.floor(combined / 256) % 256) end
    if fourth ~= "=" then output[#output + 1] = string.char(combined % 256) end
  end
  return table.concat(output)
end

local function utf8Character(codepoint)
  if codepoint < 0x80 then return string.char(codepoint) end
  if codepoint < 0x800 then
    return string.char(0xC0 + math.floor(codepoint / 64), 0x80 + codepoint % 64)
  end
  if codepoint < 0x10000 then
    return string.char(0xE0 + math.floor(codepoint / 4096),
      0x80 + math.floor(codepoint / 64) % 64, 0x80 + codepoint % 64)
  end
  return string.char(0xF0 + math.floor(codepoint / 262144),
    0x80 + math.floor(codepoint / 4096) % 64,
    0x80 + math.floor(codepoint / 64) % 64, 0x80 + codepoint % 64)
end

local function parseJSON(source)
  local position, length = 1, #source
  local function fail(message)
    error(message .. " at byte " .. tostring(position), 0)
  end
  local function skipWhitespace()
    while position <= length and source:sub(position, position):match("%s") do
      position = position + 1
    end
  end
  local parseValue

  local function parseString()
    if source:sub(position, position) ~= '"' then fail("expected a string") end
    position = position + 1
    local chunks, segment = {}, position
    while position <= length do
      local byte = source:byte(position)
      if byte == 34 then
        chunks[#chunks + 1] = source:sub(segment, position - 1)
        position = position + 1
        return table.concat(chunks)
      elseif byte == 92 then
        chunks[#chunks + 1] = source:sub(segment, position - 1)
        position = position + 1
        local escaped = source:sub(position, position)
        local replacements = {
          ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b",
          f = "\f", n = "\n", r = "\r", t = "\t",
        }
        if replacements[escaped] then
          chunks[#chunks + 1] = replacements[escaped]
          position = position + 1
        elseif escaped == "u" then
          local hex = source:sub(position + 1, position + 4)
          if #hex ~= 4 or not hex:match("^%x%x%x%x$") then fail("invalid Unicode escape") end
          local codepoint = tonumber(hex, 16)
          position = position + 5
          if codepoint >= 0xD800 and codepoint <= 0xDBFF then
            if source:sub(position, position + 1) ~= "\\u" then
              fail("missing low surrogate")
            end
            local lowHex = source:sub(position + 2, position + 5)
            local low = tonumber(lowHex, 16)
            if not low or low < 0xDC00 or low > 0xDFFF then fail("invalid low surrogate") end
            codepoint = 0x10000 + (codepoint - 0xD800) * 0x400 + low - 0xDC00
            position = position + 6
          elseif codepoint >= 0xDC00 and codepoint <= 0xDFFF then
            fail("unexpected low surrogate")
          end
          chunks[#chunks + 1] = utf8Character(codepoint)
        else
          fail("invalid string escape")
        end
        segment = position
      elseif byte < 32 then
        fail("unescaped control character")
      else
        position = position + 1
      end
    end
    fail("unterminated string")
  end

  local function parseNumber()
    local start = position
    if source:sub(position, position) == "-" then position = position + 1 end
    local first = source:sub(position, position)
    if first == "0" then
      position = position + 1
      if source:sub(position, position):match("%d") then fail("leading zero in number") end
    elseif first:match("[1-9]") then
      repeat position = position + 1 until not source:sub(position, position):match("%d")
    else
      fail("invalid number")
    end
    if source:sub(position, position) == "." then
      position = position + 1
      if not source:sub(position, position):match("%d") then fail("invalid fraction") end
      repeat position = position + 1 until not source:sub(position, position):match("%d")
    end
    local exponent = source:sub(position, position)
    if exponent == "e" or exponent == "E" then
      position = position + 1
      local sign = source:sub(position, position)
      if sign == "+" or sign == "-" then position = position + 1 end
      if not source:sub(position, position):match("%d") then fail("invalid exponent") end
      repeat position = position + 1 until not source:sub(position, position):match("%d")
    end
    local number = tonumber(source:sub(start, position - 1))
    if not finiteNumber(number) then fail("number is outside the supported range") end
    return number
  end

  local function parseArray()
    position = position + 1
    skipWhitespace()
    local result = {}
    if source:sub(position, position) == "]" then
      position = position + 1
      return result
    end
    while true do
      result[#result + 1] = parseValue()
      skipWhitespace()
      local delimiter = source:sub(position, position)
      if delimiter == "]" then
        position = position + 1
        return result
      elseif delimiter ~= "," then
        fail("expected ',' or ']'")
      end
      position = position + 1
      skipWhitespace()
    end
  end

  local function parseObject()
    position = position + 1
    skipWhitespace()
    local result = {}
    if source:sub(position, position) == "}" then
      position = position + 1
      return result
    end
    while true do
      local key = parseString()
      skipWhitespace()
      if source:sub(position, position) ~= ":" then fail("expected ':'") end
      position = position + 1
      skipWhitespace()
      if result[key] ~= nil then fail("duplicate object key") end
      result[key] = parseValue()
      skipWhitespace()
      local delimiter = source:sub(position, position)
      if delimiter == "}" then
        position = position + 1
        return result
      elseif delimiter ~= "," then
        fail("expected ',' or '}'")
      end
      position = position + 1
      skipWhitespace()
    end
  end

  parseValue = function()
    skipWhitespace()
    local token = source:sub(position, position)
    if token == '"' then return parseString() end
    if token == "{" then return parseObject() end
    if token == "[" then return parseArray() end
    if token == "-" or token:match("%d") then return parseNumber() end
    if source:sub(position, position + 3) == "true" then
      position = position + 4
      return true
    end
    if source:sub(position, position + 4) == "false" then
      position = position + 5
      return false
    end
    if source:sub(position, position + 3) == "null" then
      position = position + 4
      return JSON_NULL
    end
    fail("unexpected token")
  end

  local result = parseValue()
  skipWhitespace()
  if position <= length then fail("trailing data") end
  return result
end

local function restoreNumericKeys(value, seen)
  if type(value) ~= "table" then
    if value == JSON_NULL then error("state export contains unsupported null data", 0) end
    return
  end
  if value == JSON_NULL then error("state export contains unsupported null data", 0) end
  seen = seen or {}
  if seen[value] then error("decoded state contains a cycle", 0) end
  seen[value] = true
  local changes = {}
  for key, child in pairs(value) do
    restoreNumericKeys(child, seen)
    if type(key) == "string" and key:match("^-?%d+$") then
      local numericKey = tonumber(key)
      if numericKey and finiteNumber(numericKey) and string.format("%.0f", numericKey) == key then
        if value[numericKey] ~= nil and numericKey ~= key then
          error("state export contains colliding numeric keys", 0)
        end
        changes[#changes + 1] = { key, numericKey, child }
      end
    end
  end
  for _, change in ipairs(changes) do
    value[change[1]] = nil
    value[change[2]] = change[3]
  end
  seen[value] = nil
end

function State.Encode(source)
  local ok, encoded = pcall(function()
    local payload = {
      format = "ToDoTracker-FakeWoW-State",
      version = 2,
      state = projectState(source),
    }
    local result = PREFIX .. base64Encode(encodeValue(payload, {}, 0))
    if #result > MAX_ENCODED_LENGTH then
      error("FakeWoW state export exceeds the maximum supported size", 0)
    end
    return result
  end)
  if ok and type(encoded) == "string" then return encoded end
  return nil, tostring(encoded)
end

function State.Decode(encoded)
  if type(encoded) ~= "string" then
    return nil, "FakeWoW state export must be a string."
  end
  local expectedVersion
  if encoded:sub(1, #PREFIX) == PREFIX then
    expectedVersion = 2
  elseif encoded:sub(1, #LEGACY_PREFIX) == LEGACY_PREFIX then
    expectedVersion = 1
  else
    return nil, "FakeWoW state export has an unknown format or version."
  end
  if #encoded > MAX_ENCODED_LENGTH then
    return nil, "FakeWoW state export exceeds the maximum supported size."
  end
  local ok, state = pcall(function()
    local payload = parseJSON(base64Decode(encoded:sub(#PREFIX + 1)))
    if type(payload) ~= "table"
      or payload.format ~= "ToDoTracker-FakeWoW-State"
      or payload.version ~= expectedVersion then
      error("FakeWoW state payload has an unknown schema version", 0)
    end
    restoreNumericKeys(payload)
    return projectState(payload.state)
  end)
  if ok then return state end
  return nil, tostring(state)
end

State.Version = 2
