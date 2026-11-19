local _, ToDo = ...
ToDo = ToDo or {}

local HearthstoneAvailability = {}
ToDo.HearthstoneAvailability = HearthstoneAvailability

local function number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function hasWorldPoint(point)
  return type(point) == "table" and number(point.c)
    and number(point.x) and number(point.y)
end

function HearthstoneAvailability.IsReady(bindPoint, game)
  if not hasWorldPoint(bindPoint) then
    return false, "bind destination not recorded; bind once to save its location"
  end
  if game == nil and type(ToDo.Ports) == "table"
    and type(ToDo.Ports.Get) == "function" then
    game = ToDo.Ports.Get("wow")
  end
  if type(game) ~= "table" or type(game.GetItemCount) ~= "function" then
    return false, "item inventory API is unavailable"
  end

  local countOK, count = pcall(game.GetItemCount, 6948)
  if not countOK then
    return false, "item inventory lookup failed: " .. tostring(count)
  elseif not number(count) or count < 1 then
    return false, "Hearthstone is not in the player's bags"
  end

  local cooldownFunction = type(game.C_Item) == "table"
      and game.C_Item.GetItemCooldown
    or game.GetItemCooldown
  if type(cooldownFunction) ~= "function" then
    return false, "item cooldown API is unavailable"
  end
  local cooldownOK, start, duration, enabled = pcall(cooldownFunction, 6948)
  if not cooldownOK then
    return false, "item cooldown lookup failed: " .. tostring(start)
  end
  if type(start) == "table" then
    local cooldown = start
    start = cooldown.startTime or cooldown.start
    duration = cooldown.duration
    enabled = cooldown.isEnabled
    if enabled == nil then enabled = cooldown.enable end
  end
  if not number(start) or not number(duration) or enabled == nil then
    return false, "item cooldown API returned incomplete data"
  elseif enabled == 0 or enabled == false then
    return false, "Hearthstone is disabled"
  elseif duration > 0 then
    if type(game.GetTime) ~= "function" then
      return false, "game time API is unavailable for cooldown checks"
    end
    local timeOK, now = pcall(game.GetTime)
    if not timeOK or not number(now) then
      return false, "game time lookup failed: " .. tostring(now)
    elseif start + duration > now then
      return false, "Hearthstone is on cooldown"
    end
  end
  return true
end
