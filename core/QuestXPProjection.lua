local _, ToDo = ...
ToDo = ToDo or {}

local Projection = {}
ToDo.QuestXPProjection = Projection

local XP_TO_NEXT_LEVEL = {
  400, 900, 1400, 2100, 2800, 3600, 4500, 5400, 6500, 7600,
  8800, 10100, 11400, 12900, 14400, 16000, 17700, 19400, 21300, 23200,
  25200, 27300, 29400, 31700, 34000, 36400, 38900, 41400, 44300, 47400,
  50800, 54500, 58600, 62800, 67100, 71600, 76100, 80800, 85700, 90700,
  95800, 101000, 106300, 111800, 117500, 123200, 129100, 135100, 141200, 147500,
  153900, 160400, 167100, 173900, 180800, 187900, 195000, 202300, 209800,
}

local MAX_PLAYER_LEVEL = #XP_TO_NEXT_LEVEL + 1
-- Kill time doubles for each level a mob is above the player and halves for
-- each level below, floored because looting and walking between mobs remain.
local MOB_LEVEL_TIME_DOUBLING_INTERVAL = 1
local MIN_MOB_LEVEL_TIME_MULTIPLIER = 0.25

local function number(value)
  return type(value) == "number" and value == value and value < math.huge
end

local function validInteger(value, minimum, maximum)
  return number(value) and value == math.floor(value)
    and value >= minimum and value <= maximum
end

function Projection.XPToNextLevel(level)
  if not validInteger(level, 1, MAX_PLAYER_LEVEL) then return nil end
  return XP_TO_NEXT_LEVEL[level]
end

function Projection.CreateState(level, xp, xpToNextLevel, maxLevel)
  if not validInteger(maxLevel, 1, 100) or maxLevel ~= MAX_PLAYER_LEVEL then
    return nil, "XP projection supports the Forever level-60 experience curve only."
  end
  if not validInteger(level, 1, maxLevel) then
    return nil, "The current player level is unavailable or invalid."
  end
  if level == maxLevel then
    return { level = level, xp = 0, maxLevel = maxLevel }
  end
  if not number(xp) or xp < 0 or xp ~= math.floor(xp) then
    return nil, "Current player XP is unavailable or invalid."
  end
  local expectedXPToNext = XP_TO_NEXT_LEVEL[level]
  if not number(xpToNextLevel) or xpToNextLevel ~= expectedXPToNext then
    return nil, string.format(
      "The client XP curve does not match the supported Forever curve at level %d.",
      level)
  end
  if xp >= expectedXPToNext then
    return nil, "Current player XP is outside the current level's valid range."
  end
  return { level = level, xp = xp, maxLevel = maxLevel }
end

function Projection.FromClient(client)
  if type(client) ~= "table" then
    return nil, "The WoW player-state API is unavailable."
  end
  for _, name in ipairs({ "UnitLevel", "UnitXP", "UnitXPMax", "GetMaxPlayerLevel" }) do
    if type(client[name]) ~= "function" then
      return nil, "The WoW " .. name .. " API is unavailable for XP projection."
    end
  end
  local ok, level = pcall(client.UnitLevel, "player")
  if not ok then return nil, "Could not read the current player level: " .. tostring(level) end
  local maxOK, maxLevel = pcall(client.GetMaxPlayerLevel)
  if not maxOK then return nil, "Could not read the player level cap: " .. tostring(maxLevel) end
  local xpOK, xp = pcall(client.UnitXP, "player")
  if not xpOK then return nil, "Could not read current player XP: " .. tostring(xp) end
  local xpMaxOK, xpToNext = pcall(client.UnitXPMax, "player")
  if not xpMaxOK then
    return nil, "Could not read XP required for the next level: " .. tostring(xpToNext)
  end
  return Projection.CreateState(level, xp, xpToNext, maxLevel)
end

function Projection.CopyState(state)
  if type(state) ~= "table" then return nil, "The XP projection state is unavailable." end
  return Projection.CreateState(state.level, state.xp,
    state.level < state.maxLevel and XP_TO_NEXT_LEVEL[state.level] or nil,
    state.maxLevel)
end

function Projection.AdjustReward(baseXP, questLevel, playerLevel, maxLevel, multiplier)
  if not number(baseXP) or baseXP < 0 or baseXP ~= math.floor(baseXP) then
    return nil, "Questie base XP is unavailable or invalid."
  end
  if not validInteger(maxLevel, 1, 100) then
    return nil, "The player level cap is unavailable or invalid."
  end
  if not validInteger(questLevel, 1, 100) then
    return nil, "Questie quest level is unavailable or invalid."
  end
  if not validInteger(playerLevel, 1, maxLevel) then
    return nil, "The projected player level is unavailable or invalid."
  end
  if playerLevel == maxLevel then return 0 end
  multiplier = multiplier == nil and 1 or multiplier
  if not number(multiplier) or multiplier < 0 then
    return nil, "The Questie XP multiplier is invalid."
  end

  local levelMultiplier = math.max(1,
    math.min(10, 2 * (questLevel - playerLevel) + 20))
  local xp = baseXP * levelMultiplier / 10
  if xp <= 100 then
    xp = 5 * math.floor((xp + 2) / 5)
  elseif xp <= 500 then
    xp = 10 * math.floor((xp + 5) / 10)
  elseif xp <= 1000 then
    xp = 25 * math.floor((xp + 12) / 25)
  else
    xp = 50 * math.floor((xp + 25) / 50)
  end
  return math.floor(xp * multiplier)
end

local function grayLevel(playerLevel)
  if playerLevel <= 5 then return 0 end
  if playerLevel <= 39 then
    return playerLevel - math.floor(playerLevel / 10) - 5
  end
  if playerLevel <= 59 then
    return playerLevel - math.floor(playerLevel / 5) - 1
  end
  return playerLevel - 9
end

local function zeroDifference(playerLevel)
  if playerLevel <= 7 then return 5 end
  if playerLevel <= 9 then return 6 end
  if playerLevel <= 11 then return 7 end
  if playerLevel <= 15 then return 8 end
  if playerLevel <= 19 then return 9 end
  if playerLevel <= 29 then return 11 end
  if playerLevel <= 39 then return 12 end
  if playerLevel <= 44 then return 14 end
  if playerLevel <= 49 then return 15 end
  if playerLevel <= 54 then return 16 end
  return 17
end

function Projection.MobKillXP(mobLevel, playerLevel)
  if not validInteger(mobLevel, 1, 100) then
    return nil, "The mob level is unavailable or invalid."
  end
  if not validInteger(playerLevel, 1, MAX_PLAYER_LEVEL) then
    return nil, "The player level is unavailable or invalid."
  end
  local baseXP = 45 + 5 * mobLevel
  if mobLevel > playerLevel then
    local levelDifference = math.min(mobLevel - playerLevel, 4)
    return math.floor(baseXP * (1 + 0.05 * levelDifference) + 0.5)
  end
  if mobLevel <= grayLevel(playerLevel) then return 0 end
  local multiplier = 1 - (playerLevel - mobLevel) / zeroDifference(playerLevel)
  return math.floor(baseXP * multiplier + 0.5)
end

local function targetMobLevel(target)
  local minimum = tonumber(target.minLevel)
  local maximum = tonumber(target.maxLevel)
  if not validInteger(minimum, 1, 100) then minimum = nil end
  if not validInteger(maximum, 1, 100) then maximum = nil end
  if minimum and maximum then
    return math.floor((minimum + maximum) / 2 + 0.5)
  end
  return minimum or maximum
end

local function simulationPoint(stop)
  if stop.displayPointBorrowed then return stop.simulationPoint end
  return stop.point
end

local function durationTargetID(stop, point)
  if type(point) ~= "table" then return nil end
  return tonumber(point.recordID)
    or (stop.objectiveTaskType == "collect" and tonumber(point.dropNPCID))
    or nil
end

local function objectiveMobXPPerKill(stop, playerLevel)
  local point = simulationPoint(stop)
  local selectedID = type(point) == "table" and tonumber(point.recordID)
  if stop.mobXPRequireTargetID and not selectedID then return nil end
  local totalXP, count = 0, 0
  for _, target in ipairs(stop.mobXPTargets or {}) do
    local npcID = type(target) == "table" and tonumber(target.npcID)
    if not selectedID or npcID == selectedID then
      local mobLevel = targetMobLevel(target)
      local dropRate = tonumber(target.dropRatePercent)
      local rateValid = stop.objectiveTaskType ~= "collect"
        or (number(dropRate) and dropRate > 0 and dropRate <= 100)
      if mobLevel and rateValid then
        local xp = Projection.MobKillXP(mobLevel, playerLevel)
        if xp ~= nil then
          totalXP = totalXP + xp
          count = count + 1
        end
      end
    end
  end
  if count == 0 then return nil end
  return math.floor(totalXP / count + 0.5), count
end

function Projection.MobLevelTimeScale(mobLevel, playerLevel)
  return math.max(MIN_MOB_LEVEL_TIME_MULTIPLIER,
    2 ^ ((mobLevel - playerLevel) / MOB_LEVEL_TIME_DOUBLING_INTERVAL))
end

-- Extra time to get past stronger enemies guarding an object place: one
-- level-scaled fight minute beyond an even-level fight, nothing when the
-- player is at or above the danger level.
function Projection.DangerSeconds(stop, playerLevel)
  local dangerLevel = type(stop) == "table" and tonumber(stop.dangerLevel)
  if not number(dangerLevel) or not validInteger(playerLevel, 1, MAX_PLAYER_LEVEL)
    or dangerLevel <= playerLevel then
    return 0
  end
  return 60 * (Projection.MobLevelTimeScale(dangerLevel, playerLevel) - 1)
end

function Projection.MobLevelTimeMultiplier(stop, playerLevel)
  if type(stop) ~= "table"
    or not validInteger(playerLevel, 1, MAX_PLAYER_LEVEL) then
    return 1
  end
  local point = simulationPoint(stop)
  local selectedID = durationTargetID(stop, point)
  if stop.mobXPRequireTargetID and not selectedID then return 1 end

  local totalMultiplier, totalLevel, count = 0, 0, 0
  for _, target in ipairs(stop.mobXPTargets or {}) do
    local npcID = type(target) == "table" and tonumber(target.npcID)
    if not selectedID or npcID == selectedID then
      local mobLevel = type(target) == "table" and targetMobLevel(target)
      if mobLevel then
        totalMultiplier = totalMultiplier
          + Projection.MobLevelTimeScale(mobLevel, playerLevel)
        totalLevel = totalLevel + mobLevel
        count = count + 1
      end
    end
  end
  if count == 0 then return 1 end
  return totalMultiplier / count,
    math.floor(totalLevel / count + 0.5), count
end

function Projection.EstimateMobGrind(stop, state)
  if type(stop) ~= "table" or type(state) ~= "table" then
    return nil, "A mob-grind task and XP state are required."
  end
  if state.level >= state.maxLevel then
    return nil, "The player is already at the level cap."
  end
  local xpPerKill = objectiveMobXPPerKill(stop, state.level)
  if not xpPerKill or xpPerKill <= 0 then
    return nil, "The selected enemy cannot award XP at the current player level."
  end
  local xpToNextLevel = XP_TO_NEXT_LEVEL[state.level]
  if not number(state.xp) or state.xp < 0
    or not number(xpToNextLevel) or state.xp >= xpToNextLevel then
    return nil, "The XP required for the next level is unavailable."
  end
  local kills = math.ceil((xpToNextLevel - state.xp) / xpPerKill)
  local reward = kills * xpPerKill
  return {
    kind = "xpGrind",
    reward = reward,
    kills = kills,
    xpPerKill = xpPerKill,
    level = state.level,
    levelAfter = state.level + 1,
  }
end

local function applyXP(state, reward)
  state.xp = state.xp + reward
  while state.level < state.maxLevel
    and state.xp >= XP_TO_NEXT_LEVEL[state.level] do
    state.xp = state.xp - XP_TO_NEXT_LEVEL[state.level]
    state.level = state.level + 1
  end
  if state.level == state.maxLevel then state.xp = 0 end
end

local function projectMobObjective(stop, state)
  if stop.objectiveTaskType ~= "kill" and stop.objectiveTaskType ~= "collect" then
    return nil
  end
  if type(stop.mobXPTargets) ~= "table" or #stop.mobXPTargets == 0 then return nil end
  local required = tonumber(stop.objectiveRequired)
  local current = tonumber(stop.objectiveCurrent)
  local currentKnown = stop.objectiveCurrentKnown
  if currentKnown == nil then currentKnown = current ~= nil end
  if not number(required) or required <= 0 or not currentKnown then return nil end
  local remaining = math.max(0, required - (current or 0))
  if remaining <= 0 then return nil end

  local point = simulationPoint(stop)
  local targetID = type(point) == "table" and tonumber(point.recordID)
  if stop.mobXPRequireTargetID and not targetID then return nil end
  local kills = remaining
  if stop.objectiveTaskType == "collect" then
    local dropRate
    for _, target in ipairs(stop.mobXPTargets or {}) do
      if tonumber(target.npcID) == targetID then
        dropRate = tonumber(target.dropRatePercent)
        break
      end
    end
    if not number(dropRate) or dropRate <= 0 or dropRate > 100 then return nil end
    kills = remaining * 100 / dropRate
  end

  local initialXPPerKill = objectiveMobXPPerKill(stop, state.level)
  if not initialXPPerKill then return nil end
  local levelBefore, totalXP, killsRemaining = state.level, 0, kills
  if state.level >= state.maxLevel then
    return {
      kind = "mob",
      reward = 0,
      kills = kills,
      xpPerKill = 0,
      level = levelBefore,
      levelAfter = state.level,
    }
  end
  while killsRemaining > 0 and state.level < state.maxLevel do
    local xpPerKill = objectiveMobXPPerKill(stop, state.level)
    if not xpPerKill then break end
    if xpPerKill <= 0 then break end
    local xpToLevel = XP_TO_NEXT_LEVEL[state.level] - state.xp
    local killsToLevel = math.max(1, math.ceil(xpToLevel / xpPerKill))
    local killsAtLevel = math.min(killsRemaining, killsToLevel)
    local gained = math.floor(killsAtLevel * xpPerKill + 0.5)
    if gained <= 0 then break end
    applyXP(state, gained)
    totalXP = totalXP + gained
    killsRemaining = killsRemaining - killsAtLevel
    if killsAtLevel < killsToLevel then break end
  end
  return {
    kind = "mob",
    reward = totalXP,
    kills = kills,
    xpPerKill = initialXPPerKill or 0,
    level = levelBefore,
    levelAfter = state.level,
  }
end

local function projectMobGrind(stop, state)
  local projected = Projection.EstimateMobGrind(stop, state)
  if not projected then return nil end
  applyXP(state, projected.reward)
  projected.levelAfter = state.level
  return projected
end

function Projection.QuestieMultiplier(questID, baseXP, questLevel, playerLevel, maxLevel)
  local estimate = Projection.AdjustReward(baseXP, questLevel, playerLevel, maxLevel)
  if not number(estimate) or estimate <= 0 then return 1 end

  local questie = ToDo.Ports and ToDo.Ports.Get("questie")
  local importModule = type(questie) == "table" and questie.ImportModule
  if type(importModule) ~= "function" then return 1 end
  local importOK, questXP = pcall(importModule, questie, "QuestXP")
  local getReward = type(questXP) == "table" and questXP.GetQuestLogRewardXP
  if not importOK or type(getReward) ~= "function" then return 1 end
  local rewardOK, reward = pcall(getReward, questXP, questID)
  if not rewardOK or not number(reward) or reward < 0 then return 1 end
  return reward / estimate
end

function Projection.ProjectRoute(stops, initialState)
  if type(stops) ~= "table" then
    return nil, nil, nil, "The route stops are unavailable for XP projection."
  end
  local state, stateError = Projection.CopyState(initialState)
  if not state then return nil, nil, nil, stateError end
  local totalXP, byStop = 0, {}
  for _, stop in ipairs(stops) do
    if stop.kind == "objective" or stop.kind == "craftReagent" then
      local projected = projectMobObjective(stop, state)
      if projected then
        totalXP = totalXP + projected.reward
        byStop[stop] = projected
      end
    elseif stop.kind == "xpGrind" then
      local projected = projectMobGrind(stop, state)
      if projected then
        totalXP = totalXP + projected.reward
        byStop[stop] = projected
      end
    elseif stop.kind == "turnin" then
      if not number(stop.questXPBase) or stop.questXPBase < 0
        or stop.questXPBase ~= math.floor(stop.questXPBase) then
        return nil, nil, nil, string.format(
          "Quest XP data is unavailable for turn-in %s.",
          tostring(stop.questTitle or stop.questID or "unknown"))
      end
      local playerLevel = state.level
      local reward = 0
      if stop.questXPBase > 0 then
        if not validInteger(stop.questXPLevel, 1, 100) then
          return nil, nil, nil, string.format(
            "Quest XP data is unavailable for turn-in %s.",
            tostring(stop.questTitle or stop.questID or "unknown"))
        end
        local rewardError
        reward, rewardError = Projection.AdjustReward(
          stop.questXPBase, stop.questXPLevel, playerLevel, state.maxLevel,
          stop.questXPMultiplier)
        if reward == nil then return nil, nil, nil, rewardError end
      end
      totalXP = totalXP + reward
      applyXP(state, reward)
      byStop[stop] = {
        kind = "turnin",
        reward = reward,
        level = playerLevel,
        levelAfter = state.level,
      }
    end
  end
  return totalXP, state, byStop
end

function Projection.FormatDetail(baseXP, questLevel, playerLevel, reward, levelAfter, assumed)
  if assumed then
    return string.format(
      "ToDoTracker assumption: %d XP for this turn-in because QuestieDB reward data is missing.",
      reward)
  end
  if baseXP == 0 and not validInteger(questLevel, 1, 100) then
    return string.format(
      "Estimated turn-in reward: %d XP at player level %d (0 base XP).",
      reward, playerLevel)
  end
  local detail = string.format(
    "Estimated turn-in reward: %d XP at player level %d (quest level %d; %d base XP).",
    reward, playerLevel, questLevel, baseXP)
  if number(levelAfter) and levelAfter > playerLevel then
    detail = detail .. string.format(
      " Projected level-up: %d to %d.", playerLevel, levelAfter)
  end
  return detail
end

function Projection.FormatMobXPDetail(projected)
  local detail = string.format(
    "Estimated mob XP: %d XP from %.1f expected solo kills (Azeroth normal-mob base; midpoint NPC level; no rested or server-rate modifier).",
    projected.reward, projected.kills)
  if number(projected.levelAfter) and projected.levelAfter > projected.level then
    detail = detail .. string.format(
      " Projected level-up: %d to %d.", projected.level, projected.levelAfter)
  end
  return detail
end

local function projectedLevelForStop(playerLevelOrByStop, stop)
  if type(playerLevelOrByStop) == "table" then
    local projected = playerLevelOrByStop[stop]
    return type(projected) == "table" and tonumber(projected.level)
      or tonumber(projected)
  end
  return tonumber(playerLevelOrByStop)
end

local function levelTimeDetail(stop, playerLevel)
  local multiplier, mobLevel =
    Projection.MobLevelTimeMultiplier(stop, playerLevel)
  local dangerSeconds = Projection.DangerSeconds(stop, playerLevel)
  local dangerDetail = dangerSeconds > 0 and string.format(
    " Includes %.1f minutes to get past level-%d enemies.",
    dangerSeconds / 60, stop.dangerLevel) or ""
  if not mobLevel or math.abs(multiplier - 1) < 0.000001 then return dangerDetail end
  return string.format(
    " Level adjustment x%.2f for level-%d mobs at player level %d.",
    multiplier, mobLevel, playerLevel) .. dangerDetail
end

function Projection.IsInstantItemSource(point)
  return type(point) == "table" and (point.itemSourceCategory == "auctionHouse"
    or point.itemSourceCategory == "vendor")
end

function Projection.EstimateTaskSeconds(stops, annotate, playerLevelOrByStop)
  local seconds, approximateCounts, dungeonKeys = 0, 0, {}
  local function addDetail(stop, detail)
    if not annotate then return end
    if type(stop.details) ~= "table" then stop.details = {} end
    local replacePrefix = detail:match("^(Estimated activity time:)")
      or detail:match("^(Estimated dungeon time:)")
    if replacePrefix then
      for index = #stop.details, 1, -1 do
        local existing = stop.details[index]
        if type(existing) == "string"
          and existing:sub(1, #replacePrefix) == replacePrefix then
          table.remove(stop.details, index)
        end
      end
    end
    stop.details[#stop.details + 1] = detail
  end
  for _, stop in ipairs(stops or {}) do
    if stop.kind == "dungeonEntry" then
      local key = type(stop.routeKey) == "string" and stop.routeKey
        or type(stop.dungeonName) == "string" and stop.dungeonName
        or stop.questID
      if key then dungeonKeys[key] = true end
      if annotate then stop.estimatedTaskSeconds = 0 end
    end
  end

  for _, stop in ipairs(stops or {}) do
    local activity = stop.objectiveTaskType
    if (stop.kind == "objective" or stop.kind == "craftReagent")
      and (activity == "kill" or activity == "collect") then
      local insideDungeon = stop.dungeonRegionKey ~= nil
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        if dungeonKeys[key] then insideDungeon = true; break end
      end
      local duration, count, approximate, missingCount, expectedMobKills, dropRate
      local playerLevel = projectedLevelForStop(playerLevelOrByStop, stop)
      local levelMultiplier, averageMobLevel =
        Projection.MobLevelTimeMultiplier(stop, playerLevel)
      local point = simulationPoint(stop)
      local instantPurchase = activity == "collect"
        and Projection.IsInstantItemSource(point)
      if insideDungeon or instantPurchase then
        duration = 0
      else
        local required = tonumber(stop.objectiveRequired)
        local current = tonumber(stop.objectiveCurrent)
        local currentKnown = stop.objectiveCurrentKnown
        if currentKnown == nil then currentKnown = current ~= nil end
        if not required or required <= 0 or not currentKnown then
          local textCurrent, textRequired = tostring(stop.progressText or "")
            :match("(%d+)%s*/%s*(%d+)")
          if textRequired then
            current = currentKnown and current or tonumber(textCurrent)
            required = required and required > 0 and required or tonumber(textRequired)
            currentKnown = true
          end
        end
        if not required or required <= 0 then
          count = 1
          approximate, missingCount = true, true
        else
          if not currentKnown then
            current = 0
            approximate = true
          end
          count = math.max(0, math.floor(required - (current or 0)))
        end
        if activity == "collect" and count > 0 and type(point) == "table" then
          local selectedID = durationTargetID(stop, point)
          if selectedID then
            for _, target in ipairs(stop.mobXPTargets or {}) do
              local targetRate = tonumber(target.dropRatePercent)
              if tonumber(target.npcID) == selectedID and number(targetRate)
                and targetRate > 0 and targetRate <= 100 then
                dropRate = targetRate
                expectedMobKills = count * 100 / targetRate
                break
              end
            end
          end
        end
        duration = (expectedMobKills or count) * 60 * levelMultiplier
          + Projection.DangerSeconds(stop, playerLevel)
        if approximate then approximateCounts = approximateCounts + 1 end
      end
      seconds = seconds + duration
      if annotate then
        stop.estimatedTaskSeconds = duration
        if instantPurchase then
          addDetail(stop, point.itemSourceCategory == "vendor"
            and "Estimated activity time: none (bought from a vendor)."
            or "Estimated activity time: none (bought from the Auction House).")
        elseif not insideDungeon then
          if missingCount then
            addDetail(stop,
              string.format(
                "Estimated activity time: %.1f minutes (objective count unavailable; per-task fallback).%s",
                duration / 60, levelTimeDetail(stop, playerLevel)))
          elseif expectedMobKills then
            addDetail(stop, string.format(
              "Estimated activity time: %.1f minutes for %d remaining items (%.1f expected mob kills at %.1f%% drop rate).%s",
              duration / 60, count, expectedMobKills, dropRate,
              levelTimeDetail(stop, playerLevel)))
          else
            local activityDetail
            if math.abs(levelMultiplier - 1) < 0.000001
              and math.abs(duration - count * 60) < 0.000001 then
              activityDetail = string.format(
                "Estimated activity time: %d minute%s for %d remaining %s.",
                count, count == 1 and "" or "s", count,
                activity == "kill" and "enemy" or "item")
            else
              activityDetail = string.format(
                "Estimated activity time: %.1f minutes for %d remaining %s.",
                duration / 60, count,
                activity == "kill" and "enemy" or "item")
            end
            local unknownDropDetail = activity == "collect"
              and type(point) == "table" and point.itemSourceCategory == "farming"
              and durationTargetID(stop, point)
              and " Drop rate unavailable; assuming one activity per item." or ""
            addDetail(stop, activityDetail .. levelTimeDetail(stop, playerLevel)
              .. unknownDropDetail)
          end
        end
      end
    elseif stop.kind == "xpGrind" then
      local playerLevel = projectedLevelForStop(playerLevelOrByStop, stop)
      local multiplier, mobLevel =
        Projection.MobLevelTimeMultiplier(stop, playerLevel)
      local kills = tonumber(stop.estimatedKills)
      local duration = number(kills) and kills >= 0
        and kills * 60 * multiplier
        or tonumber(stop.estimatedTaskSeconds) or 0
      seconds = seconds + duration
      if annotate then
        stop.estimatedTaskSeconds = duration
        if mobLevel and playerLevel then
          addDetail(stop, string.format(
            "Estimated activity time: %.1f minutes for %.1f expected kills. Level adjustment x%.2f for level-%d mobs at player level %d.",
            duration / 60, kills or 0, multiplier, mobLevel, playerLevel))
        end
      end
    elseif stop.kind ~= "dungeonEntry" and stop.kind ~= "craft" then
      local playerLevel = projectedLevelForStop(playerLevelOrByStop, stop)
      local duration = Projection.DangerSeconds(stop, playerLevel)
      seconds = seconds + duration
      if annotate then
        stop.estimatedTaskSeconds = duration
        if duration > 0 then
          addDetail(stop, string.format(
            "Estimated activity time: %.1f minutes to get past level-%d enemies at player level %d.",
            duration / 60, stop.dangerLevel, playerLevel))
        end
      end
    end
  end
  return seconds, approximateCounts
end

function Projection.EstimateStopTaskSeconds(stop, playerLevel, insideDungeon)
  if type(stop) ~= "table" then
    return nil, "A task stop is required to estimate activity time."
  end
  if insideDungeon and stop.kind == "objective" then return 0 end
  if (stop.kind == "objective" or stop.kind == "craftReagent")
    and (stop.objectiveTaskType == "kill"
      or stop.objectiveTaskType == "collect")
    or stop.kind == "xpGrind" or stop.kind == "dungeonEntry" then
    return Projection.EstimateTaskSeconds({ stop }, false, playerLevel)
  end
  local seconds = tonumber(stop.estimatedTaskSeconds)
  if stop.kind ~= "craft" and stop.dangerLevel ~= nil then
    return Projection.DangerSeconds(stop, playerLevel)
  end
  if number(seconds) and seconds >= 0 then return seconds end
  return 0
end

function Projection.EstimateTaskSecondsByPlayerLevel(stop, insideDungeon)
  local estimates = {}
  for playerLevel = 1, MAX_PLAYER_LEVEL do
    local seconds, estimateError =
      Projection.EstimateStopTaskSeconds(stop, playerLevel, insideDungeon)
    if not number(seconds) or seconds < 0 then
      return nil, estimateError or "The task duration estimate is invalid."
    end
    estimates[playerLevel] = seconds
  end
  return estimates
end
