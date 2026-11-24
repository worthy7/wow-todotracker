local Support = {}

local BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local BASE64_VALUES = {}
for index = 1, #BASE64_ALPHABET do
  BASE64_VALUES[BASE64_ALPHABET:byte(index)] = index - 1
end

local byte, char, floor = string.byte, string.char, math.floor

-- Decodes four characters into three bytes per step; QuestieDB decodes
-- hundreds of thousands of records, so this dominates master-data load time.
function Support.DecodeBase64(value)
  if type(value) ~= "string" then error("QuestieDB base64 input must be a string.", 2) end
  if value:find("%s") then value = value:gsub("%s", "") end
  if #value % 4 == 1 then error("QuestieDB base64 input has an invalid length.", 2) end
  local length = #value
  local paddingStart = value:find("=", 1, true)
  if paddingStart then
    local padding = value:sub(paddingStart)
    if #value % 4 ~= 0 or (padding ~= "=" and padding ~= "==")
      or padding == "==" and paddingStart % 4 ~= 3
      or padding == "=" and paddingStart % 4 ~= 0 then
      error("QuestieDB base64 input has invalid padding.", 2)
    end
    length = paddingStart - 1
  end

  local values = BASE64_VALUES
  local output, count = {}, 0
  local full = length - length % 4
  for index = 1, full, 4 do
    local a, b, c, d = byte(value, index, index + 3)
    a, b, c, d = values[a], values[b], values[c], values[d]
    if not (a and b and c and d) then
      error("QuestieDB base64 input contains an invalid character.", 2)
    end
    local n = a * 262144 + b * 4096 + c * 64 + d
    count = count + 1
    output[count] = char(floor(n / 65536), floor(n / 256) % 256, n % 256)
  end
  local rest = length - full
  if rest > 0 then
    local a, b, c = byte(value, full + 1, length)
    a, b = values[a], values[b]
    if not (a and b) or rest == 3 and values[c] == nil then
      error("QuestieDB base64 input contains an invalid character.", 2)
    end
    count = count + 1
    if rest == 2 then
      output[count] = char(floor((a * 64 + b) / 16))
    else
      local n = a * 4096 + b * 64 + values[c]
      output[count] = char(floor(n / 1024), floor(n / 4) % 256)
    end
  end
  return table.concat(output)
end

function Support.LoadLibDeflate(path)
  local chunk, loadError = loadfile(path)
  if not chunk then error("Could not load Questie's LibDeflate: " .. tostring(loadError), 2) end
  setfenv(chunk, setmetatable({}, { __index = _G }))
  local ok, library = pcall(chunk)
  if not ok then error("Could not initialize Questie's LibDeflate: " .. tostring(library), 2) end
  if type(library) ~= "table" or type(library.DecompressZlib) ~= "function" then
    error("Questie's LibDeflate does not expose zlib decompression.", 2)
  end
  return library
end

function Support.Decompress(libDeflate, value, method)
  if method ~= 1 then
    error("Unsupported QuestieDB compression method: " .. tostring(method), 2)
  end
  local result, reason = libDeflate:DecompressZlib(value)
  if type(result) ~= "string" then
    error("Could not decompress QuestieDB data: " .. tostring(reason or "invalid zlib stream"), 2)
  end
  return result
end

function Support.DeserializeCBOR(data)
  if type(data) ~= "string" then error("QuestieDB CBOR input must be a string.", 2) end
  local position = 1
  local length = #data

  local function readByte()
    if position > length then error("Unexpected end of QuestieDB CBOR data.", 0) end
    local byte = data:byte(position)
    position = position + 1
    return byte
  end

  local function readBytes(count)
    if count < 0 or position + count - 1 > length then
      error("Unexpected end of QuestieDB CBOR data.", 0)
    end
    local result = data:sub(position, position + count - 1)
    position = position + count
    return result
  end

  local function readUnsigned(count)
    local value = 0
    for _ = 1, count do
      value = value * 256 + readByte()
    end
    if value > 9007199254740991 then
      error("QuestieDB CBOR integer exceeds Lua's exact integer range.", 0)
    end
    return value
  end

  local function readArgument(additional)
    if additional < 24 then return additional end
    if additional == 24 then return readUnsigned(1) end
    if additional == 25 then return readUnsigned(2) end
    if additional == 26 then return readUnsigned(4) end
    if additional == 27 then return readUnsigned(8) end
    error("Indefinite-length QuestieDB CBOR values are unsupported.", 0)
  end

  local function halfToNumber(bits)
    local sign = bits >= 32768 and -1 or 1
    local exponent = math.floor(bits / 1024) % 32
    local fraction = bits % 1024
    if exponent == 0 then return sign * fraction * 2 ^ -24 end
    if exponent == 31 then
      if fraction == 0 then return sign * math.huge end
      return 0 / 0
    end
    return sign * (1 + fraction / 1024) * 2 ^ (exponent - 15)
  end

  local function readFloat32()
    local first, second, third, fourth = readByte(), readByte(), readByte(), readByte()
    local sign = first >= 128 and -1 or 1
    local exponent = math.floor(first % 128 * 2 + second / 128)
    local fraction = (second % 128) * 65536 + third * 256 + fourth
    if exponent == 0 then return sign * fraction * 2 ^ -149 end
    if exponent == 255 then
      if fraction == 0 then return sign * math.huge end
      return 0 / 0
    end
    return sign * (1 + fraction / 8388608) * 2 ^ (exponent - 127)
  end

  local function readFloat64()
    local bytes = {}
    for index = 1, 8 do bytes[index] = readByte() end
    local sign = bytes[1] >= 128 and -1 or 1
    local exponent = (bytes[1] % 128) * 16 + math.floor(bytes[2] / 16)
    local fraction = (bytes[2] % 16) * 2 ^ 48
      + bytes[3] * 2 ^ 40 + bytes[4] * 2 ^ 32
      + bytes[5] * 2 ^ 24 + bytes[6] * 2 ^ 16
      + bytes[7] * 256 + bytes[8]
    if exponent == 0 then return sign * fraction * 2 ^ -1074 end
    if exponent == 2047 then
      if fraction == 0 then return sign * math.huge end
      return 0 / 0
    end
    return sign * (1 + fraction / 2 ^ 52) * 2 ^ (exponent - 1023)
  end

  local decodeValue
  decodeValue = function()
    local initial = readByte()
    local major = math.floor(initial / 32)
    local additional = initial % 32

    if major == 7 then
      if additional == 20 then return false end
      if additional == 21 then return true end
      if additional == 22 or additional == 23 then return nil end
      if additional == 25 then return halfToNumber(readUnsigned(2)) end
      if additional == 26 then return readFloat32() end
      if additional == 27 then return readFloat64() end
      if additional < 20 then return additional end
      error("Unsupported QuestieDB CBOR simple value.", 0)
    end

    local argument = readArgument(additional)
    if major == 0 then return argument end
    if major == 1 then return -1 - argument end
    if major == 2 or major == 3 then return readBytes(argument) end
    if major == 4 then
      local result = {}
      for index = 1, argument do result[index] = decodeValue() end
      return result
    end
    if major == 5 then
      local result = {}
      for _ = 1, argument do
        local key = decodeValue()
        if key == nil then error("QuestieDB CBOR map has a null key.", 0) end
        result[key] = decodeValue()
      end
      return result
    end
    if major == 6 then return decodeValue() end
    error("Unsupported QuestieDB CBOR major type.", 0)
  end

  local result = decodeValue()
  if position <= length then error("QuestieDB CBOR data has trailing bytes.", 2) end
  return result
end

function Support.ReadMetadata(path)
  local file, openError = io.open(path, "r")
  if not file then error("Could not read QuestieDB metadata: " .. tostring(openError), 2) end
  local metadata = {}
  for line in file:lines() do
    local key, value = line:match("^## ([^:]+):%s*(.*)$")
    if key then metadata[key] = value end
  end
  file:close()
  return metadata
end

return Support
