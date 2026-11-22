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

  local function bagIndexEnum(self)
    local enums = self.Enum
    return type(enums) == "table" and type(enums.BagIndex) == "table"
      and enums.BagIndex or {}
  end

  local function addBagID(bagIDs, seen, bagID)
    bagID = tonumber(bagID)
    if bagID and not seen[bagID] then
      bagIDs[#bagIDs + 1] = bagID
      seen[bagID] = true
    end
  end

  local function countContainerItems(self, bagIDs)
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

  function client:GetBagItemCounts()
    local bagIDs, seen = {}, {}
    for bagID = 0, tonumber(self.NUM_BAG_SLOTS) or 4 do
      addBagID(bagIDs, seen, bagID)
    end
    addBagID(bagIDs, seen, bagIndexEnum(self).ReagentBag)
    return countContainerItems(self, bagIDs)
  end

  -- Bank containers are only readable while the bank frame is open. WoW Forever
  -- exposes the character bank as CharacterBankTab_N (tab 1 is container 6; a bag
  -- in bank bag slot N appears as tab N+1) and uses -1 for the keyring; account
  -- (Warband) tabs are not character state.
  function client:GetBankItemCounts()
    local bagIndex = bagIndexEnum(self)
    local bagIDs, seen = {}, {}
    local names = {}
    for name in pairs(bagIndex) do
      if type(name) == "string" and (name:match("^CharacterBankTab_%d+$")
        or name:match("^BankBag_%d+$") or name == "Bank" or name == "Reagentbank") then
        names[#names + 1] = name
      end
    end
    table.sort(names)
    for _, name in ipairs(names) do addBagID(bagIDs, seen, bagIndex[name]) end
    if #bagIDs == 0 then
      -- Legacy clients without bank enums: -1 is the bank, bags follow the player bags.
      addBagID(bagIDs, seen, -1)
      local firstBankBag = (tonumber(self.NUM_BAG_SLOTS) or 4) + 1
      for offset = 0, (tonumber(self.NUM_BANKBAGSLOTS) or 6) - 1 do
        addBagID(bagIDs, seen, firstBankBag + offset)
      end
    end
    return countContainerItems(self, bagIDs)
  end

  return client
end
