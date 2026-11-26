local _, ToDo = ...
ToDo = ToDo or {}

local Ports = {}
ToDo.Ports = Ports

local overrides = {}
local validNames = {
  wow = true,
  questie = true,
  questieDB = true,
  mapwise = true,
  oneForAll = true,
  polestar = true,
  auctionator = true,
}

local liveWoWClient = ToDo.WoWClient.CreateLive()

local globalAliases = {
  LibQuestieDB = "questieDB",
  MapWiseAPI = "mapwise",
  OneForAll = "oneForAll",
  Questie = "questie",
  QuestieLoader = "questie",
}

local languageGlobals = {
  _VERSION = true,
  assert = true,
  collectgarbage = true,
  coroutine = true,
  debug = true,
  dofile = true,
  error = true,
  getfenv = true,
  getmetatable = true,
  ipairs = true,
  load = true,
  loadfile = true,
  loadstring = true,
  math = true,
  next = true,
  os = true,
  pairs = true,
  pcall = true,
  print = true,
  rawequal = true,
  rawget = true,
  rawset = true,
  select = true,
  setfenv = true,
  setmetatable = true,
  string = true,
  table = true,
  tonumber = true,
  tostring = true,
  type = true,
  unpack = true,
  xpcall = true,
  bit = true,
  bit32 = true,
}

local function globalValue(key)
  if key == "_G" then return Ports.Environment() end
  local portName = globalAliases[key]
  if portName then return Ports.Get(portName) end
  if key == "QuestieDB" then
    local questie = Ports.Get("questie")
    if type(questie) == "table" and type(questie.ImportModule) == "function" then
      return questie:ImportModule("QuestieDB")
    end
    return Ports.Get("questieDB")
  end
  local wow = Ports.Get("wow")
  if type(wow) == "table" then
    local value = wow[key]
    if value ~= nil then return value end
    if wow.__strict == true and not languageGlobals[key] then return nil end
  end
  return _G[key]
end

local function setGlobalValue(key, value)
  local wow = Ports.Get("wow")
  if type(wow) == "table" then
    wow[key] = value
  else
    _G[key] = value
  end
end

function Ports.Environment()
  return setmetatable({}, {
    __index = function(environment, key)
      local value = globalValue(key)
      -- Language globals never change; caching them skips the port lookup
      -- on every later access from hot planner loops. `print` stays dynamic
      -- because clients may redirect output.
      if value ~= nil and languageGlobals[key] and key ~= "print" then
        rawset(environment, key, value)
      end
      return value
    end,
    __newindex = function(_, key, value) setGlobalValue(key, value) end,
  })
end

local function liveQuestie()
  local addon = _G.Questie
  local loader = _G.QuestieLoader
  if type(addon) ~= "table" and type(loader) ~= "table" then return nil end
  local endpoint = {}
  if type(addon) == "table" then setmetatable(endpoint, { __index = addon }) end
  endpoint.API = type(addon) == "table" and addon.API or nil
  if type(loader) == "table" and type(loader.ImportModule) == "function" then
    endpoint.ImportModule = function(_, name)
      return loader:ImportModule(name)
    end
  end
  return endpoint
end

local function liveEndpoint(name)
  if name == "wow" then return liveWoWClient end
  if name == "questie" then return liveQuestie() end
  if name == "questieDB" then
    if type(_G.LibQuestieDB) == "table" then return _G.LibQuestieDB end
    if type(_G.QuestieDB) == "table" then return _G.QuestieDB end
    local loader = _G.QuestieLoader
    if type(loader) == "table" and type(loader.ImportModule) == "function" then
      return loader:ImportModule("QuestieDB")
    end
    return nil
  end
  if name == "mapwise" then return _G.MapWiseAPI end
  if name == "oneForAll" then return _G.OneForAll end
  if name == "polestar" then
    return type(_G.Polestar) == "table" and _G.Polestar.QuestDB or nil
  end
  if name == "auctionator" then
    local addon = _G.Auctionator
    return type(addon) == "table" and type(addon.API) == "table" and addon.API.v1 or nil
  end
end

function Ports.Get(name)
  assert(validNames[name], "unknown integration port: " .. tostring(name))
  local endpoint = overrides[name]
  if endpoint ~= nil then return endpoint end
  return liveEndpoint(name)
end

function Ports.Set(name, endpoint)
  assert(validNames[name], "unknown integration port: " .. tostring(name))
  if endpoint ~= nil then
    assert(type(endpoint) == "table" or type(endpoint) == "function",
      "integration endpoint must be a table or function")
    overrides[name] = endpoint
  else
    overrides[name] = nil
  end
  return endpoint
end

function Ports.Reset()
  overrides = {}
end

function Ports.RegisterEvents(eventNames, listener)
  assert(type(eventNames) == "table", "event names must be a table")
  assert(type(listener) == "function", "event listener must be a function")
  local endpoint = Ports.Get("wow")
  assert(type(endpoint) == "table" and type(endpoint.On) == "function",
    "WoW client must expose On(eventName, listener)")
  local failures = {}
  for _, eventName in ipairs(eventNames) do
    local registered, reason = endpoint:On(eventName, listener)
    if registered == false then
      failures[#failures + 1] = {
        eventName = eventName,
        error = tostring(reason),
      }
    end
  end
  return failures
end

function Ports.Off(eventName, listener)
  local endpoint = Ports.Get("wow")
  assert(type(endpoint) == "table", "event endpoint is unavailable")
  local unregister = endpoint.Off or endpoint.Unregister
  if type(unregister) ~= "function" then
    error("WoW client must expose Off(eventName, listener)", 2)
  end
  return unregister(endpoint, eventName, listener)
end

function Ports.HasTimer()
  local client = Ports.Get("wow")
  return type(client) == "table" and type(client.After) == "function"
end

function Ports.InCombat()
  local client = Ports.Get("wow")
  if type(client) ~= "table" or type(client.InCombat) ~= "function" then return false end
  return client:InCombat()
end

function Ports.NowMilliseconds()
  local client = Ports.Get("wow")
  assert(type(client) == "table" and type(client.NowMilliseconds) == "function",
    "WoW client clock API is unavailable")
  return client:NowMilliseconds()
end

function Ports.After(delay, callback, label)
  assert(type(delay) == "number" and delay >= 0, "timer delay must be nonnegative")
  assert(type(callback) == "function", "timer callback must be a function")
  local client = Ports.Get("wow")
  if type(client) ~= "table" or type(client.After) ~= "function" then return false end
  local eventLog = ToDo.AddonEventLog
  if type(eventLog) == "table" and type(eventLog.WrapTimer) == "function" then
    callback = eventLog.WrapTimer(delay, callback, label)
  end
  return client:After(delay, callback)
end
