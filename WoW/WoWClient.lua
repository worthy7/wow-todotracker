local _, ToDo = ...
ToDo = ToDo or {}

-- The live client proxies WoW globals and owns event and timer access.
local WoWClient = {}
ToDo.WoWClient = WoWClient

function WoWClient.CreateLive(api)
  api = api or _G
  assert(type(api) == "table", "WoW API table is required")

  local client = setmetatable({}, {
    __index = function(_, key)
      return api[key]
    end,
    __newindex = function(_, key, value)
      api[key] = value
    end,
  })
  local listeners = {}
  local registered = {}
  local registrationAttempts = {}
  local registrationErrors = {}
  local lastRegistrationAttempt
  local eventFrame

  local function taxiEventTrace(message)
    if type(ToDo.LogDiagnostic) == "function" then
      ToDo.LogDiagnostic("Taxi dispatch", message)
    end
    if type(api.print) == "function" then
      api.print("|cff66ccffToDoTracker|r [taxi dispatch] " .. message)
    end
  end

  local function dispatch(_, eventName, ...)
    local eventListeners = listeners[eventName] or {}
    local snapshot = {}
    for index, listener in ipairs(eventListeners) do
      snapshot[index] = listener
    end
    if eventName == "TAXIMAP_OPENED" then
      taxiEventTrace("received " .. eventName .. " listeners=" .. tostring(#snapshot))
    end
    for index, listener in ipairs(snapshot) do
      if eventName == "TAXIMAP_OPENED" then
        taxiEventTrace("calling listener=" .. tostring(index))
      end
      listener(eventName, ...)
      if eventName == "TAXIMAP_OPENED" then
        taxiEventTrace("listener=" .. tostring(index) .. " returned")
      end
    end
  end

  function client:On(eventName, listener)
    assert(type(eventName) == "string" and eventName ~= "", "event name is required")
    assert(type(listener) == "function", "event listener must be a function")
    if not eventFrame then
      local createFrame = self.CreateFrame
      assert(type(createFrame) == "function", "WoW CreateFrame API is unavailable")
      eventFrame = createFrame("Frame")
      eventFrame:SetScript("OnEvent", dispatch)
    end
    if not registered[eventName] then
      registrationAttempts[eventName] = true
      lastRegistrationAttempt = eventName
      local ok, registrationError = pcall(eventFrame.RegisterEvent, eventFrame, eventName)
      if not ok then
        registrationErrors[eventName] = tostring(registrationError)
        return false, registrationError
      end
      registered[eventName] = true
      if eventName == "TAXIMAP_OPENED" then
        taxiEventTrace("registered " .. eventName)
      end
    end

    local eventListeners = listeners[eventName]
    if not eventListeners then
      eventListeners = {}
      listeners[eventName] = eventListeners
    end
    eventListeners[#eventListeners + 1] = listener
    return listener
  end

  function client:Off(eventName, listener)
    local eventListeners = listeners[eventName]
    if not eventListeners then return false end
    for index, registeredListener in ipairs(eventListeners) do
      if registeredListener == listener then
        table.remove(eventListeners, index)
        return true
      end
    end
    return false
  end

  function client:GetEventRegistration(eventName)
    return registered[eventName] == true, #(listeners[eventName] or {}),
      registrationAttempts[eventName] == true, registrationErrors[eventName],
      lastRegistrationAttempt, registrationErrors[lastRegistrationAttempt]
  end

  client.RegisterEvent = client.On
  client.UnregisterEvent = client.Off

  function client:After(delay, callback)
    assert(type(delay) == "number" and delay >= 0, "timer delay must be nonnegative")
    assert(type(callback) == "function", "timer callback must be a function")
    local timer = self.C_Timer
    if type(timer) ~= "table" or type(timer.After) ~= "function" then
      return false
    end
    timer.After(delay, callback)
    return true
  end

  function client:InCombat()
    local inCombat = self.InCombatLockdown
    if type(inCombat) ~= "function" then return false end
    local state = inCombat()
    if state == true or state == 1 then return true end
    if state == false or state == nil or state == 0 then return false end
    return true
  end

  function client:NowMilliseconds()
    if type(self.debugprofilestop) == "function" then
      return self.debugprofilestop()
    end
    if type(self.GetTime) == "function" then
      return self.GetTime() * 1000
    end
    error("WoW profiling and game-time APIs are unavailable", 2)
  end

  function client:GetBagItemCounts()
    local container = self.C_Container
    local getSlots = type(container) == "table" and container.GetContainerNumSlots
      or self.GetContainerNumSlots
    local getInfo = type(container) == "table" and container.GetContainerItemInfo
      or self.GetContainerItemInfo
    local getItemID = type(container) == "table" and container.GetContainerItemID
      or self.GetContainerItemID
    if type(getSlots) ~= "function" or type(getInfo) ~= "function" then
      return nil, "WoW bag container APIs are unavailable."
    end

    local bagIDs, seenBagIDs = {}, {}
    local lastBagID = tonumber(self.NUM_BAG_SLOTS) or 4
    for bagID = 0, lastBagID do
      bagIDs[#bagIDs + 1] = bagID
      seenBagIDs[bagID] = true
    end
    local enums = self.Enum
    local bagIndex = type(enums) == "table" and enums.BagIndex
    local reagentBagID = type(bagIndex) == "table"
      and tonumber(bagIndex.ReagentBag)
    if reagentBagID and not seenBagIDs[reagentBagID] then
      bagIDs[#bagIDs + 1] = reagentBagID
    end

    local counts = {}
    for _, bagID in ipairs(bagIDs) do
      local slotsOK, slotCount = pcall(getSlots, bagID)
      if not slotsOK or type(slotCount) ~= "number" or slotCount < 0 then
        return nil, "Could not read bag slot count for bag " .. tostring(bagID) .. "."
      end
      for slot = 1, math.floor(slotCount) do
        local infoOK, info, legacyCount = pcall(getInfo, bagID, slot)
        if not infoOK then
          return nil, "Could not read bag " .. tostring(bagID)
            .. " slot " .. tostring(slot) .. "."
        end
        local itemID, count
        if type(info) == "table" then
          itemID = tonumber(info.itemID)
          count = tonumber(info.stackCount)
        elseif type(getItemID) == "function" then
          local idOK, value = pcall(getItemID, bagID, slot)
          if not idOK then
            return nil, "Could not read item ID from bag " .. tostring(bagID)
              .. " slot " .. tostring(slot) .. "."
          end
          itemID = tonumber(value)
          count = tonumber(legacyCount)
        elseif info ~= nil then
          return nil, "Legacy bag APIs do not expose item IDs."
        end
        if itemID and itemID > 0 then
          counts[itemID] = (counts[itemID] or 0) + math.max(1, count or 1)
        end
      end
    end
    return counts
  end

  return client
end
