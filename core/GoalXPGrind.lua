local _, ToDo = ...
ToDo = ToDo or {}

local GoalXPGrind = {}
ToDo.GoalXPGrind = GoalXPGrind

local function number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function mobLevel(target)
  local minimum, maximum = tonumber(target.minLevel), tonumber(target.maxLevel)
  if not number(minimum) or minimum < 1 then minimum = nil end
  if not number(maximum) or maximum < 1 then maximum = nil end
  if minimum and maximum then
    return math.floor((minimum + maximum) / 2 + 0.5),
      math.max(minimum, maximum)
  end
  local level = minimum or maximum
  return level, level
end

function GoalXPGrind.CreateAction(state, xpState, nearestTargets, _plan)
  local projection = ToDo.QuestXPProjection
  if type(state) ~= "table" or type(xpState) ~= "table"
    or type(projection) ~= "table"
    or type(projection.XPToNextLevel) ~= "function"
    or type(projection.MobKillXP) ~= "function" then
    return nil, "XP grinding requires a valid player and XP projection state."
  end
  if xpState.level >= xpState.maxLevel then
    return nil, "The player is already at the level cap and cannot gain more XP."
  end
  if type(nearestTargets) ~= "table" then
    return nil, "Resolved nearby enemy locations are required for XP grinding."
  end
  local xpToNext = projection.XPToNextLevel(xpState.level)
  if not number(xpToNext) or not number(xpState.xp)
    or xpState.xp < 0 or xpState.xp >= xpToNext then
    return nil, "The XP required for the next level is unavailable."
  end

  local lookupError
  for _, target in ipairs(nearestTargets) do
    local level, maximumLevel
    if type(target) == "table" then
      level, maximumLevel = mobLevel(target)
    end
    local npcID = type(target) == "table" and tonumber(target.npcID)
    if number(level) and number(maximumLevel) and number(npcID)
      and npcID > 0 then
      local xpPerKill = projection.MobKillXP(level, xpState.level)
      if number(xpPerKill) and xpPerKill > 0 then
        local location = target.point
        if type(location) == "table" and number(location.c)
          and number(location.x) and number(location.y) then
          local point = {}
          for key, value in pairs(location) do point[key] = value end
          point.recordID = npcID
          point.targetName = target.name
          point.locationEntityType = "enemy"
          local kills = math.ceil((xpToNext - xpState.xp) / xpPerKill)
          local targetLevel = xpState.level + 1
          local name = tostring(target.name or ("NPC #" .. tostring(npcID)))
          local action = {
            kind = "xpGrind",
            routeKey = string.format("xp-grind:%d:%d:%s:%.2f:%.2f",
              targetLevel, npcID, tostring(point.c), point.x, point.y),
            questTitle = "Get XP",
            name = "Get XP",
            objectiveText = string.format(
              "Kill %s repeatedly until level %d.", name, targetLevel),
            targetName = name,
            xpGrindTargetLevel = targetLevel,
            mobXPRequireTargetID = true,
            mobXPTargets = {
              {
                npcID = npcID,
                minLevel = target.minLevel,
                maxLevel = target.maxLevel,
              },
            },
            point = point,
            estimatedKills = kills,
            estimatedTaskSeconds = kills * 60,
            details = {
              string.format(
                "Nearest XP-yielding hostile: %s (level %d; about %d kills for the next level).",
                name, level, kills),
            },
          }
          local multiplier, targetLevel =
            projection.MobLevelTimeMultiplier(action, xpState.level)
          action.estimatedTaskSeconds = kills * 60 * multiplier
          action.details[#action.details + 1] = string.format(
            "Kill-time estimate: 1 minute per enemy, adjusted x%.2f for level-%d mobs at player level %d.",
            multiplier, targetLevel or level, xpState.level)
          return action
        end
        lookupError = target.locationError
          or "A nearby XP-yielding enemy has no resolved world location."
      end
    end
  end

  return nil, tostring(lookupError
    or "No nearby hostile enemy with known levels can award XP.")
end

return GoalXPGrind
