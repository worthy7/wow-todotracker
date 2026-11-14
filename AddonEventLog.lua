local _, ToDo = ...
ToDo = ToDo or {}

local EventLog = {}
ToDo.AddonEventLog = EventLog

local MAX_ENTRIES = 500
local DISPLAY_LIMIT = 100
local MAX_VALUE_LENGTH = 180
local MAX_TABLE_DEPTH = 2
local MAX_TABLE_ENTRIES = 12
local MAX_ENTRY_LENGTH = 1800
local WINDOW_NAME = "ToDoTracker Events"
EventLog.entries = {}

-- Tracks QuestieTrace events plus every event used by ToDoTracker's route refresh flow.
local TRACKED_EVENTS = {
  "QUEST_LOG_UPDATE",
  "QUEST_ACCEPTED",
  "QUEST_REMOVED",
  "QUEST_TURNED_IN",
  "QUEST_WATCH_UPDATE",
  "UNIT_QUEST_LOG_CHANGED",
  "QUEST_AUTOCOMPLETE",
  "QUEST_POI_UPDATE",
  "QUEST_ITEM_UPDATE",
  "QUEST_LOG_CRITERIA_UPDATE",
  "QUEST_DATA_LOAD_RESULT",
  "QUEST_WATCH_LIST_CHANGED",
  "QUESTLINE_UPDATE",
  "TASK_PROGRESS_UPDATE",
  "QUEST_DETAIL",
  "QUEST_PROGRESS",
  "QUEST_COMPLETE",
  "QUEST_FINISHED",
  "QUEST_GREETING",
  "QUEST_ACCEPT_CONFIRM",
  "GOSSIP_SHOW",
  "GOSSIP_CLOSED",
  "MERCHANT_SHOW",
  "MERCHANT_CLOSED",
  "TRAINER_SHOW",
  "TRAINER_UPDATE",
  "TRAINER_CLOSED",
  "MAIL_SHOW",
  "MAIL_CLOSED",
  "AUCTION_HOUSE_SHOW",
  "AUCTION_HOUSE_CLOSED",
  "BANKFRAME_OPENED",
  "BANKFRAME_CLOSED",
  "TAXIMAP_OPENED",
  "TAXIMAP_CLOSED",
  "TAXI_NODE_STATUS_CHANGED",
  "GUILD_REGISTRAR_SHOW",
  "GUILD_REGISTRAR_CLOSED",
  "PET_STABLE_SHOW",
  "PET_STABLE_CLOSED",
  "BATTLEFIELDS_SHOW",
  "BATTLEFIELDS_CLOSED",
  "PETITION_SHOW",
  "PETITION_CLOSED",
  "GUILDBANKFRAME_OPENED",
  "GUILDBANKFRAME_CLOSED",
  "SPELLS_CHANGED",
  "PLAYER_LOGOUT",
  "PLAYER_LEAVING_WORLD",
  "LOADING_SCREEN_ENABLED",
  "LOADING_SCREEN_DISABLED",
  "PLAYER_LOGIN",
  "PLAYER_ENTERING_WORLD",
  "PLAYER_ALIVE",
  "PLAYER_LEVEL_UP",
  "PLAYER_XP_UPDATE",
  "UNIT_SPELLCAST_SUCCEEDED",
  "UPDATE_EXHAUSTION",
  "PLAYER_MONEY",
  "DUEL_FINISHED",
  "MODIFIER_STATE_CHANGED",
  "PLAYER_REGEN_DISABLED",
  "PLAYER_REGEN_ENABLED",
  "PLAYER_TARGET_CHANGED",
  "PLAYER_EQUIPMENT_CHANGED",
  "CHAT_MSG_SKILL",
  "SKILL_LINES_CHANGED",
  "LOOT_OPENED",
  "LOOT_READY",
  "LOOT_CLOSED",
  "BAG_UPDATE_DELAYED",
  "NEW_RECIPE_LEARNED",
  "UI_INFO_MESSAGE",
  "CURRENCY_DISPLAY_UPDATE",
  "ZONE_CHANGED",
  "ZONE_CHANGED_NEW_AREA",
  "ZONE_CHANGED_INDOORS",
  "HEARTHSTONE_BOUND",
  "MAP_EXPLORATION_UPDATED",
  "PLAYER_MAP_CHANGED",
  "WORLD_MAP_OPEN",
  "AREA_POIS_UPDATED",
  "NEW_WMO_CHUNK",
  "UPDATE_ALL_UI_WIDGETS",
  "GROUP_JOINED",
  "GROUP_LEFT",
  "GROUP_ROSTER_UPDATE",
  "NAME_PLATE_UNIT_ADDED",
  "NAME_PLATE_UNIT_REMOVED",
  "ACHIEVEMENT_EARNED",
  "TRACKED_ACHIEVEMENT_LIST_CHANGED",
  "TRACKED_ACHIEVEMENT_UPDATE",
  "CRITERIA_UPDATE",
  "UPDATE_FACTION",
  "ITEM_PUSH",
  "ITEM_LOCK_CHANGED",
  "ITEM_COUNT_CHANGED",
  "UI_SCALE_CHANGED",
  "DISPLAY_SIZE_CHANGED",
}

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

function EventLog.Record(eventName, ...)
  assert(type(eventName) == "string" and eventName ~= "", "event name is required")
  local ok, payload = pcall(formatPayload, ...)
  if not ok then
    payload = "<payload formatting failed: " .. safeString(payload) .. ">"
  end
  local entry = clipText(
    timestamp() .. " | " .. escapeChatText(eventName) .. " | " .. payload,
    MAX_ENTRY_LENGTH
  )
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

function EventLog.Start()
  if EventLog.eventFrame then return true end
  local ports = ToDo.Ports
  local wow = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow")
  if type(wow) ~= "table" or type(wow.CreateFrame) ~= "function" then
    return false, "The WoW frame API is unavailable."
  end

  local eventFrame = wow.CreateFrame("Frame")
  if not eventFrame or type(eventFrame.SetScript) ~= "function"
    or type(eventFrame.RegisterEvent) ~= "function" then
    return false, "The WoW client does not support event registration on frames."
  end

  eventFrame:SetScript("OnEvent", function(_, eventName, ...)
    EventLog.Record(eventName, ...)
  end)
  local registeredEvents, skippedCount = {}, 0
  for _, eventName in ipairs(TRACKED_EVENTS) do
    local ok = pcall(eventFrame.RegisterEvent, eventFrame, eventName)
    if ok then
      registeredEvents[eventName] = true
    else
      skippedCount = skippedCount + 1
    end
  end
  if next(registeredEvents) == nil then
    eventFrame:SetScript("OnEvent", nil)
    EventLog.startError = "Could not register any QuestieTrace events."
    return false, EventLog.startError
  end
  EventLog.eventFrame = eventFrame
  EventLog.registeredEvents = registeredEvents
  EventLog.skippedEventCount = skippedCount
  EventLog.startError = nil
  return true
end

local function Present(selectFrame, createIfMissing)
  local ports = ToDo.Ports
  local wow = type(ports) == "table" and type(ports.Get) == "function"
    and ports.Get("wow")
  if type(wow) ~= "table" then return false, "The WoW chat API is unavailable." end
  local started, startError = EventLog.Start()
  if not started then return false, startError end

  local chatFrame = EventLog.chatFrame
  if not chatFrame and type(wow.FCF_GetChatWindowInfo) == "function" then
    for index = 1, tonumber(wow.NUM_CHAT_WINDOWS) or 10 do
      local ok, windowName = pcall(wow.FCF_GetChatWindowInfo, index)
      if ok and windowName == WINDOW_NAME then
        chatFrame = wow["ChatFrame" .. index]
        break
      end
    end
  end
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
    chatFrame:AddMessage("ToDoTracker events: waiting for selected events...")
  else
    chatFrame:AddMessage(string.format(
      "ToDoTracker events: latest %d of %d selected events (payloads may be truncated):",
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

local started, startError = EventLog.Start()
if not started then EventLog.startError = startError end

function EventLog.Clear()
  EventLog.entries = {}
  local chatFrame = EventLog.chatFrame
  if chatFrame and type(chatFrame.Clear) == "function" then
    chatFrame:Clear()
  end
  return true
end
