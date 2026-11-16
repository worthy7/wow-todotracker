local _, ToDo = ...
ToDo = ToDo or {}

local RouteSimulation = {}
ToDo.RouteSimulation = RouteSimulation

local unpackValues = unpack or table.unpack

local function emitEvents(events, eventBus)
  if eventBus == nil then return end
  if type(eventBus) ~= "table" or type(eventBus.Emit) ~= "function" then
    error("route simulation event sink must expose Emit(eventName, ...)", 3)
  end
  for _, queued in ipairs(events or {}) do
    eventBus:Emit(queued.name, unpackValues(queued.args or {}))
  end
end

function RouteSimulation.Run(initialState, actions, availabilityProvider, dependencies)
  if type(availabilityProvider) ~= "table"
    or type(availabilityProvider.Evaluate) ~= "function" then
    error("route simulation requires a QuestAvailability provider", 2)
  end
  if actions ~= nil and type(actions) ~= "table" then
    error("route simulation actions must be a list", 2)
  end
  if type(dependencies) ~= "table"
    or type(dependencies.collectTasks) ~= "function"
    or type(dependencies.optimize) ~= "function" then
    error("route simulation requires collectTasks and optimize callbacks", 2)
  end

  local state = ToDo.SimulationState.Create(initialState)
  local trace = {}
  local function record(action, emitted, delta)
    local previous = trace[#trace]
    local turnInCompleted = action and action.type == "turnInQuest"
    local availability
    if previous and not turnInCompleted
      and type(dependencies.updateAvailability) == "function" then
      availability = dependencies.updateAvailability(
        state, previous.availability, delta, action)
    else
      availability = availabilityProvider:Evaluate(state)
    end
    if type(availability) ~= "table" then
      error("route simulation availability update must return a snapshot", 2)
    end

    local stops
    if previous and not turnInCompleted
      and type(dependencies.updateTasks) == "function" then
      stops = dependencies.updateTasks(
        state, availability, previous.stops, delta, action)
      if type(stops) ~= "table" then
        error("route simulation task update must return a stop list", 2)
      end
    else
      stops = dependencies.collectTasks(state, availability, action, delta)
      if type(stops) ~= "table" then
        error("route simulation collectTasks must return a stop list", 2)
      end
    end

    local route
    if previous and not turnInCompleted
      and type(dependencies.updateRoute) == "function" then
      route = dependencies.updateRoute(
        stops, state, availability, previous.route, delta, action)
      if type(route) ~= "table" then
        error("route simulation route update must return a route", 2)
      end
    else
      if type(dependencies.beforeReplan) == "function" then
        dependencies.beforeReplan(state, availability, action, delta)
      end
      local routeError
      route, routeError = dependencies.optimize(
        stops, state, availability, action, delta)
      if route == nil then
        error("route simulation optimize failed: " .. tostring(routeError), 2)
      end
    end
    trace[#trace + 1] = {
      index = #trace,
      action = action,
      state = state,
      delta = delta,
      events = emitted or {},
      availability = availability,
      stops = stops,
      route = route,
    }
  end

  record(nil, {})
  for _, action in ipairs(actions or {}) do
    if action.type == "acceptQuest" then
      local questID = tonumber(action.questID)
      if not questID or not trace[#trace].availability.available[questID] then
        error("cannot accept quest " .. tostring(action.questID)
          .. ": quest is not available in the projected state", 2)
      end
    end
    local emitted, delta
    state, emitted, delta = ToDo.SimulationState.Reduce(state, action)
    emitEvents(emitted, dependencies.events)
    record(action, emitted, delta)
  end
  return trace
end
