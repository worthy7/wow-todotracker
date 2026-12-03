local _, ToDo = ...

local Snapshot = {}
ToDo.CharacterSnapshot = Snapshot

local function Number(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function HasWorldPoint(point)
  return type(point) == "table" and Number(point.c) and Number(point.x) and Number(point.y)
end

function Snapshot.ReadBagItems(game, itemIDs)
  if type(game) ~= "table" then
    return nil, "The WoW client does not expose a bag inventory snapshot."
  end
  if type(itemIDs) == "table" then
    local requested, seen = {}, {}
    for _, rawItemID in ipairs(itemIDs) do
      local itemID = tonumber(rawItemID)
      if Number(itemID) and itemID > 0 and itemID == math.floor(itemID)
        and not seen[itemID] then
        requested[#requested + 1] = itemID
        seen[itemID] = true
      end
    end
    if #requested == 0 then return {} end

    local getItemCount = game.GetItemCount
    if type(getItemCount) ~= "function" then
      local itemAPI = game.C_Item
      getItemCount = type(itemAPI) == "table" and itemAPI.GetItemCount
    end
    if type(getItemCount) == "function" then
      local counts = {}
      for _, itemID in ipairs(requested) do
        local ok, count = pcall(getItemCount, itemID, false)
        if not ok or not Number(count) or count < 0 then
          return nil, "Could not read bag count for item #" .. tostring(itemID)
            .. ": " .. tostring(count)
        end
        counts[itemID] = count
      end
      return counts
    end

    local allCounts, reason = Snapshot.ReadBagItems(game)
    if type(allCounts) ~= "table" then return nil, reason end
    local counts = {}
    for _, itemID in ipairs(requested) do
      counts[itemID] = tonumber(allCounts[itemID] or allCounts[tostring(itemID)]) or 0
    end
    return counts
  end
  if type(game) ~= "table" or type(game.GetBagItemCounts) ~= "function" then
    return nil, "The WoW client does not expose a bag inventory snapshot."
  end
  local ok, counts, reason = pcall(game.GetBagItemCounts, game)
  if not ok then return nil, "Bag inventory snapshot failed: " .. tostring(counts) end
  if type(counts) ~= "table" then
    return nil, tostring(reason or "The WoW client returned invalid bag inventory data.")
  end
  return counts
end

function Snapshot.Capture(game, readers)
  if type(game) ~= "table" then
    return nil, "The WoW client API is unavailable."
  end
  if type(game.UnitLevel) ~= "function" or type(game.UnitFactionGroup) ~= "function" then
    return nil, "The WoW client does not expose character level and faction."
  end

  local levelOK, level = pcall(game.UnitLevel, "player")
  if not levelOK or not Number(level) or level < 1 then
    return nil, "Could not read the character level: " .. tostring(level)
  end
  local factionOK, faction = pcall(game.UnitFactionGroup, "player")
  if not factionOK or type(faction) ~= "string" then
    return nil, "Could not read the character faction: " .. tostring(faction)
  end
  local position, positionWarning
  if type(readers) == "table" and type(readers.worldPosition) == "function" then
    local positionOK, result, reason = pcall(readers.worldPosition)
    if positionOK and HasWorldPoint(result) then
      position = result
    elseif positionOK then
      positionWarning = tostring(reason or "Could not read a routeable player position.")
    else
      positionWarning = "Could not read a routeable player position: "
        .. tostring(result)
    end
  else
    positionWarning = "ToDo Tracker's player-position API is unavailable."
  end

  local quests, questLogReason = readers.questLog(game)
  if type(quests) ~= "table" then
    return nil, "Could not capture the quest log: " .. tostring(questLogReason)
  end
  local bags, inventoryReason = Snapshot.ReadBagItems(game)
  if type(bags) ~= "table" then
    return nil, "Could not capture bag inventory: " .. tostring(inventoryReason)
  end

  local zone
  if type(game.GetZoneText) == "function" then
    local zoneOK, value = pcall(game.GetZoneText)
    if zoneOK and type(value) == "string" then zone = value end
  end
  local mapPosition
  local mapAPI = game.C_Map
  if type(mapAPI) == "table"
    and type(mapAPI.GetBestMapForUnit) == "function"
    and type(mapAPI.GetPlayerMapPosition) == "function" then
    local mapOK, mapID = pcall(mapAPI.GetBestMapForUnit, "player")
    if mapOK and Number(mapID) and mapID > 0 then
      local positionOK, mapPoint =
        pcall(mapAPI.GetPlayerMapPosition, mapID, "player")
      if positionOK and mapPoint ~= nil then
        local coordinatesOK, x, y = pcall(function()
          if type(mapPoint) == "table" and Number(mapPoint.x) and Number(mapPoint.y) then
            return mapPoint.x, mapPoint.y
          end
          return mapPoint:GetXY()
        end)
        if coordinatesOK and Number(x) and Number(y)
          and x >= 0 and x <= 1 and y >= 0 and y <= 1 then
          mapPosition = { mapID = mapID, x = x, y = y, zone = zone }
        end
      end
    end
  end
  local state = {
    level = level,
    faction = faction,
    mapPosition = mapPosition,
    worldPosition = position and {
      c = position.c, x = position.x, y = position.y, zone = zone,
    } or nil,
    positionWarning = positionWarning,
    quests = {},
    completedQuests = {},
    questObjectives = {},
    questReadyToTurnIn = {},
    bags = bags,
    knownFlightPaths = {},
    flightPathStatuses = {},
  }
  if readers.xpState then
    local xpState, xpError = readers.xpState(game)
    if xpState then state.xpState = xpState
    elseif type(xpError) == "string" then state.xpCaptureWarning = xpError end
  end
  -- The bank is only present once it has been seen; absence means unknown, not empty.
  local bank = readers.bank and readers.bank()
  if type(bank) == "table" then
    state.bank = {}
    for itemID, count in pairs(bank) do state.bank[itemID] = count end
  end
  if type(game.InCombat) == "function" then
    local combatOK, inCombat = pcall(game.InCombat, game)
    if not combatOK then return nil, "Could not read combat state: " .. tostring(inCombat) end
    state.inCombat = inCombat == true
  end
  if type(game.UnitClassBase) == "function" then
    local classOK, class = pcall(game.UnitClassBase, "player")
    if classOK and type(class) == "string" then state.class = class end
  end
  if type(game.UnitRace) == "function" then
    local raceOK, _, race = pcall(game.UnitRace, "player")
    if raceOK and type(race) == "string" then state.race = race end
  end
  for questID, quest in pairs(quests) do
    state.quests[questID] = { active = true, complete = quest.complete == true }
    state.questObjectives[questID] = quest.objectives
    if quest.complete == true then state.questReadyToTurnIn[questID] = true end
  end
  local questLog = game.C_QuestLog
  local completedFunction = type(questLog) == "table" and questLog.GetAllCompletedQuestIDs
  state.completedQuestsKnown = type(completedFunction) == "function"
  if type(completedFunction) == "function" then
    local completedOK, completed = pcall(completedFunction)
    if not completedOK or type(completed) ~= "table" then
      return nil, "Could not read completed quest IDs: " .. tostring(completed)
    end
    for _, questID in ipairs(completed) do
      questID = tonumber(questID)
      if Number(questID) and questID > 0 then state.completedQuests[questID] = true end
    end
  end
  -- Hand-ins the client never flags (repeatable quests), saved from events.
  local observed = readers.observedTurnIns and readers.observedTurnIns()
  for questID in pairs(type(observed) == "table" and observed or {}) do
    questID = tonumber(questID)
    if Number(questID) and questID > 0 then state.completedQuests[questID] = true end
  end
  local nodes = readers.flightNodes()
  for nodeID, knowledge in pairs(nodes) do
    local numericNodeID = tonumber(nodeID)
    state.flightPathStatuses[nodeID] = knowledge
    if type(knowledge) == "table" and knowledge.status == "discovered" then
      state.knownFlightPaths[numericNodeID or nodeID] = true
    end
  end
  -- Recipes are recorded when profession windows are opened; the master
  -- catalog is exported separately from the character's learned recipes.
  local recipes = readers.recipes and readers.recipes()
  if type(recipes) == "table" then
    state.knownRecipes = recipes.knownRecipes
    state.professions = recipes.professions
  end
  return state
end
