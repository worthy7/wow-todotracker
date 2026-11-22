local _, ToDo = ...
ToDo = ToDo or {}

local GoalActionModel = {}
ToDo.GoalActionModel = GoalActionModel

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function projectedStopXP(stop, xpState, cache)
  local cacheByXP
  if type(cache) == "table" and type(xpState) == "table"
    and number(xpState.maxLevel) and number(xpState.level) and number(xpState.xp) then
    local cacheByStop = cache[stop]
    if not cacheByStop then
      cacheByStop = {}
      cache[stop] = cacheByStop
    end
    local cacheByLevel = cacheByStop[xpState.maxLevel]
    if not cacheByLevel then
      cacheByLevel = {}
      cacheByStop[xpState.maxLevel] = cacheByLevel
    end
    cacheByXP = cacheByLevel[xpState.level]
    if not cacheByXP then
      cacheByXP = {}
      cacheByLevel[xpState.level] = cacheByXP
    end
    local cached = cacheByXP[xpState.xp]
    if cached then
      return cached.total, cached.state, cached.reward, cached.error
    end
  end

  local total, result, byStop, projectionError =
    GoalActionModel.ProjectRouteXP({ stop }, xpState)
  local reward = type(byStop) == "table" and byStop[stop]
    and byStop[stop].reward or 0
  if cacheByXP then
    cacheByXP[xpState.xp] = {
      total = total,
      state = result,
      reward = reward,
      error = projectionError,
    }
  end
  return total, result, reward, projectionError
end

local function reduceAction(state, action)
  local reducer = ToDo.ActionState
  if type(reducer) ~= "table" or type(reducer.Reduce) ~= "function" then
    return nil, "The action-state simulation module is unavailable."
  end
  local ok, nextState = pcall(reducer.Reduce, state, action)
  if not ok then return nil, tostring(nextState) end
  return nextState
end

function GoalActionModel.ProjectRouteXP(route, xpState)
  local projection = ToDo.QuestXPProjection
  if type(projection) ~= "table" or type(projection.ProjectRoute) ~= "function" then
    return nil, nil, nil, "The quest XP projection module is unavailable."
  end
  return projection.ProjectRoute(route, xpState)
end

function GoalActionModel.ApplyStop(state, stop, xpState, catalog, suppressStopMutation,
    xpProjectionCache, actionTrace, simulationOptions)
  if type(state) ~= "table" or type(stop) ~= "table" then
    return nil, nil, nil, "A planner state and route stop are required."
  end
  simulationOptions = type(simulationOptions) == "table" and simulationOptions or {}
  local projectedState, projectedXP, xpReward
  if xpState then
    if stop.kind == "objective" or stop.kind == "turnin"
      or stop.kind == "xpGrind" then
      local total, result, reward, projectionError =
        projectedStopXP(stop, xpState, xpProjectionCache)
      if total == nil then return nil, nil, nil, projectionError end
      projectedXP = result
      projectedState = result
      xpReward = reward
      if not suppressStopMutation then stop.projectedXP = total end
    else
      projectedXP = xpState
      projectedState = xpState
      xpReward = 0
      if not suppressStopMutation then stop.projectedXP = 0 end
    end
  end

  local nextState, _, applyError =
    ToDo.TaskActionSimulator.Apply(state, stop, catalog, {
      xpReward = xpReward,
      strictAvailability = true,
      ignoreQuestLogCapacity = true,
      copyOnWrite = simulationOptions.copyOnWrite == true,
      captureActions = simulationOptions.captureActions ~= false,
    }, actionTrace)
  if not nextState then return nil, nil, nil, applyError end

  if projectedState and projectedState.level > nextState.level then
    local levelAction = {
      type = "levelUp",
      level = projectedState.level,
    }
    local leveled, reason = reduceAction(nextState, levelAction)
    if not leveled then
      return nil, nil, nil, "Could not project the player level: " .. tostring(reason)
    end
    nextState = leveled
    if type(actionTrace) == "table" then
      actionTrace[#actionTrace + 1] = {
        type = levelAction.type,
        level = levelAction.level,
      }
    end
  end
  if projectedXP then nextState.xpState = projectedXP end
  -- The simulated player stays inside a dungeon only while doing work that
  -- needs its entry; anything else leaves it, so later work inside re-enters.
  if stop.kind == "dungeonEntry" then
    nextState.insideDungeon = stop.routeKey
  elseif nextState.insideDungeon ~= nil then
    local stays = false
    for _, key in ipairs(stop.requiredStopKeys or {}) do
      if key == nextState.insideDungeon then stays = true; break end
    end
    if not stays then nextState.insideDungeon = nil end
  end
  return nextState, projectedXP, xpReward
end
