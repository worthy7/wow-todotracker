local _, ToDo = ...
ToDo = ToDo or {}

local Constraints = {}
ToDo.RouteConstraints = Constraints

local MAX_LEVEL = 60
local DEFAULT_QUEST_LEVEL_GAP = 2
local MAX_QUEST_LEVEL_GAP = 60
local DEFAULT_ELITE_QUEST_LEVEL_LEAD = 2
local MAX_ELITE_QUEST_LEVEL_LEAD = 60
local DEFAULT_PLANNING_HORIZON_LEVELS = 4

local function number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function integer(value, minimum, maximum)
  return number(value) and value == math.floor(value)
    and value >= minimum and value <= maximum
end

function Constraints.Normalize(value)
  value = type(value) == "table" and value or {}
  local questLevelGap = tonumber(value.questLevelGap)
  local eliteQuestLevelLead = tonumber(value.eliteQuestLevelLead)
  local planningHorizonLevels = tonumber(value.planningHorizonLevels)
  return {
    questLevelGap = integer(questLevelGap, 0, MAX_QUEST_LEVEL_GAP)
      and questLevelGap or DEFAULT_QUEST_LEVEL_GAP,
    eliteQuestLevelLead = integer(eliteQuestLevelLead, 0, MAX_ELITE_QUEST_LEVEL_LEAD)
      and eliteQuestLevelLead or DEFAULT_ELITE_QUEST_LEVEL_LEAD,
    planningHorizonLevels = integer(planningHorizonLevels, 1, MAX_LEVEL)
      and planningHorizonLevels or DEFAULT_PLANNING_HORIZON_LEVELS,
  }
end

function Constraints.SetQuestLevelGap(value, questLevelGap)
  local updated = Constraints.Normalize(value)
  questLevelGap = tonumber(questLevelGap)
  if not integer(questLevelGap, 0, MAX_QUEST_LEVEL_GAP) then
    return nil, "Task level gap must be a whole number from 0 to 60."
  end
  updated.questLevelGap = questLevelGap
  return updated
end

function Constraints.SetEliteQuestLevelLead(value, eliteQuestLevelLead)
  local updated = Constraints.Normalize(value)
  eliteQuestLevelLead = tonumber(eliteQuestLevelLead)
  if not integer(eliteQuestLevelLead, 0, MAX_ELITE_QUEST_LEVEL_LEAD) then
    return nil, "Elite quest level lead must be a whole number from 0 to 60."
  end
  updated.eliteQuestLevelLead = eliteQuestLevelLead
  return updated
end

function Constraints.SetPlanningHorizonLevels(value, planningHorizonLevels)
  local updated = Constraints.Normalize(value)
  planningHorizonLevels = tonumber(planningHorizonLevels)
  if not integer(planningHorizonLevels, 1, MAX_LEVEL) then
    return nil, "Planning horizon must be a whole number from 1 to 60."
  end
  updated.planningHorizonLevels = planningHorizonLevels
  return updated
end

function Constraints.PlanningLevelCeiling(value, realPlayerLevel)
  local normalized = Constraints.Normalize(value)
  if type(realPlayerLevel) == "table" then
    local availability = realPlayerLevel.captureAvailability
    if type(availability) == "table" and availability.level == false then
      return nil, "The real player level is unavailable for the planning window."
    end
    realPlayerLevel = realPlayerLevel.level
  end
  realPlayerLevel = tonumber(realPlayerLevel)
  if not integer(realPlayerLevel, 1, MAX_LEVEL) then
    return nil, "The real player level is unavailable for the planning window."
  end
  return math.min(MAX_LEVEL,
    realPlayerLevel + normalized.planningHorizonLevels)
end

function Constraints.WithinPlanningWindow(questLevel, maximumQuestLevel)
  questLevel = tonumber(questLevel)
  if integer(questLevel, 0, MAX_LEVEL) then
    return questLevel <= maximumQuestLevel
  end
end

function Constraints.AllowsQuestLevelAtGap(questLevelGap, state, questLevel)
  if questLevelGap == 0 then return true end
  questLevel = tonumber(questLevel)
  local playerLevel = type(state) == "table" and tonumber(state.level)
  if not integer(playerLevel, 1, MAX_LEVEL)
    or not integer(questLevel, 0, MAX_LEVEL) then
    return false
  end
  return questLevel - playerLevel < questLevelGap
end

function Constraints.AllowsQuestLevel(value, state, questLevel)
  return Constraints.AllowsQuestLevelAtGap(
    Constraints.Normalize(value).questLevelGap, state, questLevel)
end

function Constraints.AllowsEliteQuestAtLevelLead(eliteQuestLevelLead, state, questLevel)
  if eliteQuestLevelLead == 0 then return true end
  questLevel = tonumber(questLevel)
  local playerLevel = type(state) == "table" and tonumber(state.level)
  if not integer(playerLevel, 1, MAX_LEVEL)
    or not integer(questLevel, 1, MAX_LEVEL) then
    return false
  end
  return playerLevel - questLevel >= eliteQuestLevelLead
end

function Constraints.AllowsEliteQuest(value, state, questLevel)
  return Constraints.AllowsEliteQuestAtLevelLead(
    Constraints.Normalize(value).eliteQuestLevelLead, state, questLevel)
end

return Constraints
