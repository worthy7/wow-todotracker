local _, ToDo = ...
ToDo = ToDo or {}

local EventLog = {}
ToDo.AddonEventLog = EventLog

local MAX_ENTRIES = 500
local DISPLAY_LIMIT = 100
local MAX_VALUE_LENGTH = 120
local MAX_TABLE_DEPTH = 2
local MAX_TABLE_ENTRIES = 8
local MAX_ENTRY_LENGTH = 600
local WINDOW_NAME = "ToDoTracker Events"
EventLog.entries = {}
EventLog.active = false

local function clipText(value, limit)
  if #value <= limit then return value end
  return value:sub(1, limit) .. "..."
end

local function escapeChatText(value)
  return value:gsub("|", "||"):gsub("\r", "\\r"):gsub("\n", "\\n")
end

local function isSecretValue(value)
  local ports = ToDo.Ports
  local wow = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow")
  local check = type(wow) == "table" and wow.issecretvalue
  if type(check) ~= "function" then return false end
  local ok, secret = pcall(check, value)
  return ok and secret == true
end

local function safeString(value)
  local ok, result = pcall(tostring, value)
  if not ok then return "<tostring failed>" end
  return clipText(escapeChatText(result), MAX_VALUE_LENGTH)
end

local function formatValue(value, depth, seen)
  if isSecretValue(value) then return "<secret>" end
  local valueType = type(value)
  if valueType == "string" then
    return string.format("%q", clipText(value, MAX_VALUE_LENGTH):gsub("|", "||"))
  end
  if valueType ~= "table" then return safeString(value) end
  if seen[value] then return "<cycle>" end
  if depth >= MAX_TABLE_DEPTH then return "{...}" end

  seen[value] = true
  local parts, count, omitted = {}, 0, false
  for key, item in pairs(value) do
    count = count + 1
    if count > MAX_TABLE_ENTRIES then
      omitted = true
      break
    end
    parts[#parts + 1] = "[" .. formatValue(key, depth + 1, seen) .. "]="
      .. formatValue(item, depth + 1, seen)
  end
  seen[value] = nil
  if omitted then parts[#parts + 1] = "..." end
  return "{" .. table.concat(parts, ", ") .. "}"
end

local function formatPayload(...)
  local count = select("#", ...)
  if count == 0 then return "<no args>" end
  local parts = {}
  for index = 1, count do
    parts[#parts + 1] = tostring(index) .. "="
      .. formatValue(select(index, ...), 0, {})
  end
  return table.concat(parts, ", ")
end

local function timestamp()
  local ports = ToDo.Ports
  local wow = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow")
  local wallTime, elapsed
  if type(wow) == "table" and type(wow.date) == "function" then
    local ok, value = pcall(wow.date, "%Y-%m-%d %H:%M:%S")
    if ok and type(value) == "string" then wallTime = value end
  end
  if type(wow) == "table" and type(wow.GetTime) == "function" then
    local ok, value = pcall(wow.GetTime)
    if ok and type(value) == "number" then elapsed = value end
  end
  local value = wallTime or "time unavailable"
  if elapsed then value = value .. string.format(" (+%.3f)", elapsed) end
  return value
end

local function nowMilliseconds()
  local ports = ToDo.Ports
  if type(ports) == "table" and type(ports.NowMilliseconds) == "function" then
    local ok, value = pcall(ports.NowMilliseconds)
    if ok and type(value) == "number" then return value end
  end
  return nil
end

local function appendEntry(entry)
  if not EventLog.active then return end
  entry = clipText(entry, MAX_ENTRY_LENGTH)
  local entries = EventLog.entries
  entries[#entries + 1] = entry
  while #entries > MAX_ENTRIES do
    table.remove(entries, 1)
  end
  local chatFrame = EventLog.chatFrame
  if chatFrame and type(chatFrame.AddMessage) == "function" then
    chatFrame:AddMessage("|cff66ccffToDoTracker|r " .. entry)
  end
  return entry
end

local function recordEvent(eventName, ...)
  assert(type(eventName) == "string" and eventName ~= "", "event name is required")
  local ok, payload = pcall(formatPayload, ...)
  if not ok then
    payload = "<payload formatting failed: " .. safeString(payload) .. ">"
  end
  return appendEntry(timestamp() .. " | hook " .. escapeChatText(eventName)
    .. " | raw=" .. payload)
end

function EventLog.Record(eventName, ...)
  return recordEvent(eventName, ...)
end

function EventLog.BeginHook(eventName, ...)
  if not EventLog.active then return nil end
  recordEvent(eventName, ...)
  return { event = eventName, startedAt = nowMilliseconds() }
end

function EventLog.InterpretHook(token, message)
  if type(token) ~= "table" then return end
  token.interpretedAt = nowMilliseconds()
  local elapsed = token.startedAt and token.interpretedAt
    and math.max(0, token.interpretedAt - token.startedAt)
  appendEntry(timestamp() .. " | interpret " .. tostring(token.event)
    .. " | " .. tostring(message or "unknown")
    .. (elapsed and string.format(" | elapsed=%.1fms", elapsed) or ""))
end

function EventLog.FinishHook(token, message)
  if type(token) ~= "table" or token.finished then return end
  token.finished = true
  local completedAt = nowMilliseconds()
  local duration = token.startedAt and completedAt
    and math.max(0, completedAt - token.startedAt)
  local reaction = token.interpretedAt and completedAt
    and math.max(0, completedAt - token.interpretedAt)
  local suffix = duration and string.format(" | total=%.1fms", duration) or ""
  if reaction then suffix = suffix .. string.format(" reaction=%.1fms", reaction) end
  appendEntry(timestamp() .. " | done " .. tostring(token.event)
    .. " | " .. tostring(message or "completed") .. suffix)
end

function EventLog.WrapTimer(delay, callback, label)
  assert(type(callback) == "function", "timer callback must be a function")
  if not EventLog.active then return callback end
  local scheduledAt = nowMilliseconds()
  local timerLabel = tostring(label or "callback")
  appendEntry(timestamp() .. " | timer scheduled | " .. timerLabel
    .. string.format(" delay=%.3fs", tonumber(delay) or 0))
  return function()
    local startedAt = nowMilliseconds()
    local ok, reason = xpcall(callback, function(value) return value end)
    local completedAt = nowMilliseconds()
    local duration = startedAt and completedAt
      and math.max(0, completedAt - startedAt)
    local wait = scheduledAt and startedAt and math.max(0, startedAt - scheduledAt)
    appendEntry(timestamp() .. " | timer fired | " .. timerLabel
      .. (wait and string.format(" wait=%.1fms", wait) or "")
      .. (duration and string.format(" work=%.1fms", duration) or "")
      .. (ok and "" or " error=" .. safeString(reason)))
    if not ok then error(reason, 0) end
  end
end

local function Present(selectFrame, createIfMissing)
  local ports = ToDo.Ports
  local wow = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow")
  if type(wow) ~= "table" then return false, "The WoW chat API is unavailable." end

  local chatFrame
  if type(wow.FCF_GetChatWindowInfo) == "function" then
    for index = 1, tonumber(wow.NUM_CHAT_WINDOWS) or 10 do
      local ok, windowName = pcall(wow.FCF_GetChatWindowInfo, index)
      if ok and windowName == WINDOW_NAME then
        chatFrame = wow["ChatFrame" .. index]
        break
      end
    end
  end
  chatFrame = chatFrame or EventLog.chatFrame
  if not chatFrame and createIfMissing and type(wow.FCF_OpenNewWindow) == "function" then
    local canOpen = true
    if type(wow.FCF_CanOpenNewWindow) == "function" then
      local ok, allowed = pcall(wow.FCF_CanOpenNewWindow)
      canOpen = ok and allowed ~= false
    end
    if canOpen then
      local ok, opened = pcall(wow.FCF_OpenNewWindow, WINDOW_NAME)
      if ok then chatFrame = opened end
    end
  end
  if not chatFrame or type(chatFrame.AddMessage) ~= "function" then
    return false, createIfMissing
      and "Could not open the ToDoTracker Events chat tab."
      or "The ToDoTracker Events chat tab does not exist."
  end
  EventLog.active = true
  if type(wow.ChatFrame_RemoveAllMessageGroups) == "function" then
    wow.ChatFrame_RemoveAllMessageGroups(chatFrame)
  end
  if type(wow.ChatFrame_RemoveAllChannels) == "function" then
    wow.ChatFrame_RemoveAllChannels(chatFrame)
  end
  if selectFrame and type(wow.FCF_SelectDockFrame) == "function" then
    wow.FCF_SelectDockFrame(chatFrame)
  end
  EventLog.chatFrame = chatFrame
  if type(chatFrame.Clear) == "function" then chatFrame:Clear() end

  local entries = EventLog.entries
  if #entries == 0 then
    chatFrame:AddMessage("ToDoTracker events: waiting for hooks and timers...")
  else
    chatFrame:AddMessage(string.format(
      "ToDoTracker events: latest %d of %d hook/timer records:",
      math.min(DISPLAY_LIMIT, #entries), #entries))
    for index = math.max(1, #entries - DISPLAY_LIMIT + 1), #entries do
      chatFrame:AddMessage("|cff66ccffToDoTracker|r " .. tostring(entries[index]))
    end
  end
  return true
end

function EventLog.Open()
  return Present(true, true)
end

function EventLog.AttachExisting()
  return Present(false, false)
end

function EventLog.Clear()
  EventLog.entries = {}
  local chatFrame = EventLog.chatFrame
  if chatFrame and type(chatFrame.Clear) == "function" then
    chatFrame:Clear()
  end
  return true
end
