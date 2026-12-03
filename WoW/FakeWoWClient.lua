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

local function copyTaxiRows(rows, createVector2D)
  local copy = {}
  for index, node in ipairs(type(rows) == "table" and rows or {}) do
    if type(node) == "table" then
      local taxiNode = copyMap(node)
      local position = node.position
      if type(position) == "table" and type(position.x) == "number"
        and type(position.y) == "number" then
        taxiNode.position = createVector2D(position.x, position.y)
      end
      copy[index] = taxiNode
    else
      copy[index] = node
    end
  end
  return copy
end

local function copyTaxiMapPositions(positions)
  local copy = {}
  for slotIndex, position in pairs(positions or {}) do
    if type(position) == "table" then
      copy[slotIndex] = { x = position.x, y = position.y }
    end
  end
  return copy
end

local function copyTaxiRoutes(routes)
  local copy = {}
  for slotIndex, segments in pairs(routes or {}) do
    if type(segments) == "table" then
      copy[slotIndex] = {}
      for index, segment in ipairs(segments) do
        if type(segment) == "table" then
          copy[slotIndex][index] = copyMap(segment)
        end
      end
    end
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
    classMask = options.classMask,
    race = options.race,
    raceMask = options.raceMask,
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
    date = os and os.date,
  }, FakeWoWClient)
  if type(FakeWoWClient.ActionState) ~= "table" then
    error("fake WoW client action state is not configured", 2)
  end
  client.actionState = FakeWoWClient.ActionState.Create({
    level = client.level,
    faction = client.faction,
    classMask = client.classMask,
    raceMask = client.raceMask,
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
  client.classMask = client.actionState.classMask
  client.raceMask = client.actionState.raceMask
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
  client.GetBankItemCounts = function()
    return copyMap(client.bank)
  end
  client.UnitFactionGroup = function() return client.faction end
  client.UnitLevel = function() return client.level end
  client.UnitClassBase = function() return client.class end
  client.UnitRace = function() return client.race, client.race end
  local function professionRows()
    local rows, seen = {}, {}
    local function addProfession(key, profession)
      if type(profession) ~= "table" then return end
      local name = profession.name or profession.profession
      if type(name) ~= "string" or name == "" then
        if type(key) ~= "string" then return end
        name = key
      end
      local skillLine = tonumber(profession.skillLine) or tonumber(key)
      local identity = skillLine or name
      if seen[identity] then return end
      seen[identity] = true
      rows[#rows + 1] = {
        name = name,
        skill = profession.skill or profession.value,
        maxSkill = profession.maxSkill or profession.maxValue,
        skillLine = skillLine,
      }
    end
    local professions = client.actionState.professions or {}
    local keys = {}
    for key in pairs(professions) do keys[#keys + 1] = key end
    table.sort(keys, function(first, second)
      local firstID, secondID = tonumber(first), tonumber(second)
      if firstID and secondID then return firstID < secondID end
      return tostring(first) < tostring(second)
    end)
    for _, key in ipairs(keys) do
      addProfession(key, professions[key])
    end
    for slot = 1, 6 do
      local selected = (client.actionState.professionSlots or {})[slot]
      if type(selected) == "table" then
        addProfession(slot, selected)
      elseif type(selected) == "string" then
        local profession = professions[selected]
        if not profession then
          for _, candidate in pairs(professions) do
            if type(candidate) == "table"
              and (candidate.name == selected or candidate.profession == selected) then
              profession = candidate
              break
            end
          end
        end
        addProfession(selected, profession or { name = selected })
      end
    end
    return rows
  end
  client.GetProfessions = function()
    local indexes = {}
    for index = 1, math.min(6, #professionRows()) do
      indexes[index] = index
    end
    return unpackValues(indexes)
  end
  client.GetProfessionInfo = function(index)
    local profession = professionRows()[tonumber(index) or index]
    if not profession then return end
    return profession.name, nil, profession.skill, profession.maxSkill, nil, nil,
      profession.skillLine
  end
  client.GetNumSkillLines = function() return #professionRows() end
  client.GetSkillLineInfo = function(index)
    local profession = professionRows()[tonumber(index) or index]
    if not profession then return end
    return profession.name, false, nil, profession.skill, nil, nil, profession.maxSkill
  end
  client.InCombatLockdown = function() return client.inCombat end
  client.GetTime = function() return client.clock end
  client.debugprofilestop = function() return client.clock * 1000 end
  client.GetPlayerPosition = function()
    return client.position.mapID, client.position.x, client.position.y
  end
  client.GetRouteWorldPosition = function()
    return client.worldPosition and copyMap(client.worldPosition) or nil
  end
  local vector2DMixin = {
    GetXY = function(vector) return vector.x, vector.y end,
    SetXY = function(vector, x, y)
      vector.x, vector.y = x, y
    end,
    Clone = function(vector)
      return client.CreateVector2D(vector.x, vector.y)
    end,
  }
  client.Vector2DMixin = vector2DMixin
  client.CreateVector2D = function(x, y)
    return setmetatable({ x = x, y = y }, { __index = vector2DMixin })
  end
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
  client.Enum = {
    FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
  }
  local function activeQuestIDs()
    local ids = {}
    for questID, quest in pairs(client.quests) do
      if quest == true or quest == 1 or type(quest) == "table" then
        local id = tonumber(questID)
        if id then ids[#ids + 1] = id end
      end
    end
    table.sort(ids)
    return ids
  end
  local function completedQuestIDs()
    local ids = {}
    for questID, isComplete in pairs(client.completedQuests) do
      local id = tonumber(questID)
      if isComplete == true and id and id > 0 then ids[#ids + 1] = id end
    end
    table.sort(ids)
    return ids
  end
  client.C_QuestLog = {
    GetAllCompletedQuestIDs = completedQuestIDs,
    GetLogIndexForQuestID = function(questID)
      questID = tonumber(questID)
      for index, activeQuestID in ipairs(activeQuestIDs()) do
        if activeQuestID == questID then return index end
      end
    end,
    GetNumQuestLogEntries = function()
      local count = #activeQuestIDs()
      return count, count
    end,
    GetInfo = function(index)
      local questID = activeQuestIDs()[index]
      if not questID then return nil end
      local quest = client.quests[questID] or client.quests[tostring(questID)]
      return {
        questID = questID,
        title = type(quest) == "table" and quest.title
          or ("Quest #" .. tostring(questID)),
        isComplete = client.actionState.questReadyToTurnIn[questID] == true,
      }
    end,
    GetQuestObjectives = function(questID)
      local objectives = client.actionState.questObjectives[tonumber(questID)] or {}
      local ids = {}
      for objectiveID in pairs(objectives) do ids[#ids + 1] = objectiveID end
      table.sort(ids)
      if #ids == 0 and type(client.questObjectiveProvider) == "function" then
        local provided = client.questObjectiveProvider(tonumber(questID))
        if type(provided) == "table" then return provided end
      end
      local result = {}
      for index, objectiveID in ipairs(ids) do
        local objective = objectives[objectiveID]
        result[index] = {
          text = objective.text or ("Objective " .. tostring(objectiveID)),
          numFulfilled = objective.numFulfilled or objective.current or 0,
          numRequired = objective.numRequired or objective.required or 1,
          finished = objective.finished == true or objective.complete == true,
        }
      end
      return result
    end,
    IsComplete = function(questID)
      return client.actionState.questReadyToTurnIn[tonumber(questID)] == true
    end,
    IsFailed = function(questID)
      return client.failedQuests[tonumber(questID)] == true
    end,
    GetQuestTimers = function()
      local timers = {}
      for questID, seconds in pairs(client.questTimers) do
        timers[#timers + 1] = { questID = questID, questTimer = seconds }
      end
      table.sort(timers, function(a, b) return a.questID < b.questID end)
      return timers
    end,
  }
  -- Live-only quest-log state: questID -> seconds left / true when failed.
  client.questTimers = {}
  client.failedQuests = {}

  local taxiMaps = {}
  for mapID, mapData in pairs(options.taxiMaps or {}) do
    if type(mapData) == "table" then
      taxiMaps[tostring(mapID)] = {
        mapNodes = copyTaxiRows(mapData.mapNodes, client.CreateVector2D),
      }
    end
  end
  client.taxiMasterNodes = copyTaxiRows(
    options.taxiMasterNodes, client.CreateVector2D)
  client.taxiMapPositions = copyTaxiMapPositions(options.taxiMapPositions)
  client.taxiRoutes = copyTaxiRoutes(options.taxiRoutes)
  client.taxiMapApiCalls = {}
  client.taxiMapID = options.taxiMapID
  client.GetTaxiMapID = function() return client.taxiMapID end
  client.SetTaxiMasterSnapshot = function(
    self, mapID, nodes, taxiMapPositions, routes)
    self.taxiMapID = mapID
    self.taxiMasterNodes = copyTaxiRows(nodes, self.CreateVector2D)
    self.taxiMapPositions = copyTaxiMapPositions(taxiMapPositions)
    self.taxiRoutes = copyTaxiRoutes(routes)
  end
  client.NumTaxiNodes = function()
    return #client.taxiMasterNodes
  end
  client.TaxiNodePosition = function(slotIndex)
    local position = client.taxiMapPositions[tonumber(slotIndex) or slotIndex]
    if not position then
      position = client.taxiMapPositions[tostring(slotIndex)]
    end
    if not position then return nil end
    return position.x, position.y
  end
  client.GetNumRoutes = function(destinationIndex)
    local routes = client.taxiRoutes[tonumber(destinationIndex) or destinationIndex]
    if not routes then
      routes = client.taxiRoutes[tostring(destinationIndex)]
    end
    return type(routes) == "table" and #routes or 0
  end
  local function taxiRouteSegment(destinationIndex, routeIndex)
    local routes = client.taxiRoutes[tonumber(destinationIndex) or destinationIndex]
    if not routes then
      routes = client.taxiRoutes[tostring(destinationIndex)]
    end
    return type(routes) == "table" and routes[tonumber(routeIndex) or routeIndex]
  end
  client.TaxiGetSrcX = function(destinationIndex, routeIndex)
    local segment = taxiRouteSegment(destinationIndex, routeIndex)
    return segment and segment.srcX
  end
  client.TaxiGetSrcY = function(destinationIndex, routeIndex)
    local segment = taxiRouteSegment(destinationIndex, routeIndex)
    return segment and segment.srcY
  end
  client.TaxiGetDestX = function(destinationIndex, routeIndex)
    local segment = taxiRouteSegment(destinationIndex, routeIndex)
    return segment and segment.destX
  end
  client.TaxiGetDestY = function(destinationIndex, routeIndex)
    local segment = taxiRouteSegment(destinationIndex, routeIndex)
    return segment and segment.destY
  end
  client.TaxiNodeGetType = function(slot)
    for _, node in ipairs(client.taxiMasterNodes) do
      if tonumber(node.slotIndex) == tonumber(slot) then
        if node.state == client.Enum.FlightPathState.Current then return "CURRENT" end
        if node.state == client.Enum.FlightPathState.Reachable then return "REACHABLE" end
        return "DISTANT"
      end
    end
    return nil
  end
  client.C_TaxiMap = {
    GetAllTaxiNodes = function(mapID)
      client.taxiMapApiCalls[#client.taxiMapApiCalls + 1] = {
        api = "C_TaxiMap.GetAllTaxiNodes", mapID = mapID,
      }
      return copyTaxiRows(client.taxiMasterNodes, client.CreateVector2D)
    end,
    GetTaxiNodesForMap = function(mapID)
      client.taxiMapApiCalls[#client.taxiMapApiCalls + 1] = {
        api = "C_TaxiMap.GetTaxiNodesForMap", mapID = mapID,
      }
      local mapData = taxiMaps[tostring(mapID)]
      return copyTaxiRows(mapData and mapData.mapNodes, client.CreateVector2D)
    end,
  }
  client.C_AddOns = {
    IsAddOnLoaded = function(addonName)
      return addonName == "Blizzard_SharedXML"
    end,
    LoadAddOn = function(addonName)
      if addonName == "Blizzard_SharedXML" then return true end
      return false, "MISSING"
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
  self.classMask = nextState.classMask
  self.raceMask = nextState.raceMask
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

function FakeWoWClient:AcceptQuest(questID, quest)
  self:ApplyAction({
    type = "acceptQuest",
    questID = questID,
    quest = quest,
  })
end

function FakeWoWClient:CompleteQuestObjective(questID, objectiveID, required, current)
  self:ApplyAction({
    type = "completeQuestObjective",
    questID = questID,
    objectiveID = objectiveID,
    required = required,
    current = current,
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

function FakeWoWClient:SetRouteWorldPosition(point)
  if type(point) ~= "table" then
    error("route-world position must be a coordinate table", 2)
  end
  self.worldPosition = copyMap(point)
end

function FakeWoWClient:SetCombat(inCombat)
  self:ApplyAction({
    type = "setCombat",
    inCombat = inCombat == true,
  })
end

return { FakeWoWClient = FakeWoWClient }
