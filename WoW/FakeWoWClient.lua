-- Test implementation of the WoW API, event, timer, and player-action boundary.
local FakeWoWClient = {}
FakeWoWClient.__index = FakeWoWClient
local unpackValues = unpack or table.unpack

local function copyMap(source)
  local copy = {}
  for key, value in pairs(source or {}) do
    copy[key] = value
  end
  return copy
end

function FakeWoWClient.new(options)
  options = options or {}
  local worldPosition = type(options.worldPosition) == "table"
    and copyMap(options.worldPosition) or nil
  local position = copyMap(options.mapPosition or options.position)
  if next(position) == nil then
    position = {
      mapID = 0,
      x = 0,
      y = 0,
      zone = worldPosition and worldPosition.zone or "Unknown",
    }
  end

  local client = setmetatable({
    __strict = true,
    level = options.level or 1,
    faction = options.faction or "Alliance",
    class = options.class,
    race = options.race,
    quests = copyMap(options.quests),
    completedQuests = copyMap(options.completedQuests),
    position = position,
    worldPosition = worldPosition,
    bags = copyMap(options.bags),
    bank = copyMap(options.bank),
    inCombat = options.inCombat == true,
    clock = 0,
    listeners = {},
    eventHistory = {},
    timerQueue = {},
    timerSequence = 0,
    SlashCmdList = {},
  }, FakeWoWClient)
  if type(FakeWoWClient.ActionState) ~= "table" then
    error("fake WoW client action state is not configured", 2)
  end
  client.actionState = FakeWoWClient.ActionState.Create({
    level = client.level,
    faction = client.faction,
    inCombat = client.inCombat,
    activeQuests = client.quests,
    completedQuests = client.completedQuests,
    position = client.position,
    bagItems = client.bags,
    bankItems = client.bank,
    questObjectives = options.questObjectives,
    questReadyToTurnIn = options.questReadyToTurnIn,
    knownFlightPaths = options.knownFlightPaths,
    flightPathStatuses = options.flightPathStatuses,
    skills = options.skills,
    knownSpells = options.knownSpells,
    knownRecipes = options.knownRecipes,
    professions = options.professions,
    professionSlots = options.professionSlots,
    classTrainerSpellsDue = options.classTrainerSpellsDue,
  })
  client.level = client.actionState.level
  client.faction = client.actionState.faction
  client.inCombat = client.actionState.inCombat
  client.quests = client.actionState.activeQuests
  client.completedQuests = client.actionState.completedQuests
  client.position = client.actionState.position
  client.bags = client.actionState.bagItems
  client.bank = client.actionState.bankItems

  client.C_Timer = {
    After = function(delay, callback)
      client.timerSequence = client.timerSequence + 1
      client.timerQueue[#client.timerQueue + 1] = {
        at = client.clock + delay,
        sequence = client.timerSequence,
        callback = callback,
      }
    end,
  }

  client.GetItemCount = function(itemID, includeBank)
    local count = client:GetBagCount(itemID)
    if includeBank then count = count + client:GetBankCount(itemID) end
    return count
  end
  client.GetBagItemCounts = function()
    return copyMap(client.bags)
  end
  client.UnitFactionGroup = function() return client.faction end
  client.UnitLevel = function() return client.level end
  client.UnitClassBase = function() return client.class end
  client.UnitRace = function() return client.race, client.race end
  client.InCombatLockdown = function() return client.inCombat end
  client.GetTime = function() return client.clock end
  client.debugprofilestop = function() return client.clock * 1000 end
  client.GetPlayerPosition = function()
    return client.position.mapID, client.position.x, client.position.y
  end
  client.GetRouteWorldPosition = function()
    return client.worldPosition and copyMap(client.worldPosition) or nil
  end
  client.CreateVector2D = function(x, y) return { x = x, y = y } end
  client.C_Map = {
    GetWorldPosFromMapPos = function(mapID, point) return mapID, point end,
    GetBestMapForUnit = function(unit)
      if unit == "player" then return client.position.mapID end
    end,
    GetPlayerMapPosition = function(mapID, unit)
      if mapID == client.position.mapID and unit == "player" then
        return { x = client.position.x, y = client.position.y }
      end
    end,
  }

  for key, value in pairs(options.api or {}) do
    client[key] = value
  end
  return client
end

function FakeWoWClient.SetActionState(actionState)
  assert(type(actionState) == "table"
    and type(actionState.Create) == "function"
    and type(actionState.Reduce) == "function",
    "action state must expose Create and Reduce")
  FakeWoWClient.ActionState = actionState
end

function FakeWoWClient.FromEncodedState(encoded, stateCodec)
  if type(stateCodec) ~= "table" or type(stateCodec.Decode) ~= "function" then
    return nil, "FakeWoW state decoder is unavailable."
  end
  local options, reason = stateCodec.Decode(encoded)
  if type(options) ~= "table" then return nil, reason end
  return FakeWoWClient.new(options)
end

function FakeWoWClient:ApplyAction(action)
  local actionState = FakeWoWClient.ActionState
  assert(type(actionState) == "table", "fake WoW client action state is not configured")
  local previousPosition = self.position
  local nextState, events, delta = actionState.Reduce(self.actionState, action)
  self.actionState = nextState
  self.level = nextState.level
  self.faction = nextState.faction
  self.inCombat = nextState.inCombat
  self.quests = nextState.activeQuests
  self.completedQuests = nextState.completedQuests
  self.position = nextState.position
  if previousPosition.mapID ~= self.position.mapID
    or previousPosition.x ~= self.position.x
    or previousPosition.y ~= self.position.y
    or previousPosition.zone ~= self.position.zone then
    self.worldPosition = nil
  end
  self.bags = nextState.bagItems
  self.bank = nextState.bankItems

  for _, queued in ipairs(events) do
    if queued.name ~= "SIMULATION_PLAYER_MOVED" then
      local args = queued.args or {}
      self:Emit(queued.name, unpackValues(args, 1, args.n or #args))
    end
  end
  return nextState, events, delta
end

function FakeWoWClient:On(eventName, listener)
  assert(type(eventName) == "string" and eventName ~= "", "event name is required")
  assert(type(listener) == "function", "event listener must be a function")
  local listeners = self.listeners[eventName]
  if not listeners then
    listeners = {}
    self.listeners[eventName] = listeners
  end
  listeners[#listeners + 1] = listener
  return listener
end

function FakeWoWClient:Off(eventName, listener)
  local listeners = self.listeners[eventName]
  if not listeners then return false end
  for index, registeredListener in ipairs(listeners) do
    if registeredListener == listener then
      table.remove(listeners, index)
      return true
    end
  end
  return false
end

FakeWoWClient.RegisterEvent = FakeWoWClient.On
FakeWoWClient.UnregisterEvent = FakeWoWClient.Off

function FakeWoWClient:Emit(eventName, ...)
  local args = { ... }
  args.n = select("#", ...)
  self.eventHistory[#self.eventHistory + 1] = {
    event = eventName,
    args = args,
  }

  local listeners = self.listeners[eventName] or {}
  local snapshot = {}
  for index, listener in ipairs(listeners) do
    snapshot[index] = listener
  end
  for _, listener in ipairs(snapshot) do
    listener(eventName, ...)
  end
end

function FakeWoWClient:After(delay, callback)
  assert(type(delay) == "number" and delay >= 0, "timer delay must be nonnegative")
  assert(type(callback) == "function", "timer callback must be a function")
  self.C_Timer.After(delay, callback)
  return true
end

function FakeWoWClient:InCombat()
  local state = self.InCombatLockdown()
  if state == true or state == 1 then return true end
  if state == false or state == nil or state == 0 then return false end
  return true
end

function FakeWoWClient:NowMilliseconds()
  if type(self.debugprofilestop) == "function" then return self.debugprofilestop() end
  return self.GetTime() * 1000
end

function FakeWoWClient:PendingTimerCount()
  return #self.timerQueue
end

function FakeWoWClient:RunNextTimer()
  table.sort(self.timerQueue, function(left, right)
    if left.at ~= right.at then return left.at < right.at end
    return left.sequence < right.sequence
  end)
  local nextTimer = table.remove(self.timerQueue, 1)
  if not nextTimer then return false end
  if nextTimer.at > self.clock then self.clock = nextTimer.at end
  nextTimer.callback()
  return true
end

function FakeWoWClient:AdvanceTime(seconds)
  assert(type(seconds) == "number" and seconds >= 0, "time advance must be nonnegative")
  self.clock = self.clock + seconds
  while true do
    table.sort(self.timerQueue, function(left, right)
      if left.at ~= right.at then return left.at < right.at end
      return left.sequence < right.sequence
    end)
    local nextTimer = self.timerQueue[1]
    if not nextTimer or nextTimer.at > self.clock then return end
    table.remove(self.timerQueue, 1)
    nextTimer.callback()
  end
end

function FakeWoWClient:GetBagCount(itemID)
  return self.bags[itemID] or 0
end

function FakeWoWClient:GetBankCount(itemID)
  return self.bank[itemID] or 0
end

function FakeWoWClient:SetBagCount(itemID, count)
  count = tonumber(count) or 0
  self:ApplyAction({
    type = "setBagCount",
    itemID = itemID,
    count = count,
  })
end

function FakeWoWClient:PickUpBook(itemID, count)
  count = tonumber(count) or 1
  self:ApplyAction({
    type = "lootItem",
    itemID = itemID,
    count = count,
  })
end

function FakeWoWClient:MoveBookToBank(itemID, count)
  count = tonumber(count) or self:GetBagCount(itemID)
  self:ApplyAction({
    type = "moveToBank",
    itemID = itemID,
    count = count,
  })
end

function FakeWoWClient:AcceptQuest(questID, quest)
  self:ApplyAction({
    type = "acceptQuest",
    questID = questID,
    quest = quest,
  })
end

function FakeWoWClient:TurnInQuest(questID, consumeItemID, xpReward, moneyReward)
  self:ApplyAction({
    type = "turnInQuest",
    questID = questID,
    consumeItems = consumeItemID and {
      { itemID = consumeItemID, count = 1 },
    } or {},
    xpReward = xpReward,
    moneyReward = moneyReward,
  })
end

function FakeWoWClient:LevelUp(newLevel)
  newLevel = tonumber(newLevel) or (self.level + 1)
  self:ApplyAction({
    type = "levelUp",
    level = newLevel,
  })
end

function FakeWoWClient:SetPosition(mapID, x, y, zone)
  self:ApplyAction({
    type = "move",
    position = { mapID = mapID, x = x, y = y, zone = zone },
  })
end

function FakeWoWClient:SetCombat(inCombat)
  self:ApplyAction({
    type = "setCombat",
    inCombat = inCombat == true,
  })
end

return { FakeWoWClient = FakeWoWClient }
