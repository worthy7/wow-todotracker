return function(ToDo, fixtures)
  local exports = rawget(_G, "TEST_STATE_EXPORTS")

  local function createFixture(name, snapshot)
    local client = fixtures.FakeWoWClient.new(snapshot)
    local plannerState, stateError = ToDo.GoalPlanner.HydrateState(snapshot, {
      level = snapshot.level,
      completedQuests = snapshot.completedQuests or {},
      booksHandedIn = 0,
    }, snapshot.xpState)
    if not plannerState then
      error("Could not hydrate test state '" .. name .. "': " .. tostring(stateError), 0)
    end
    return {
      name = name,
      snapshot = snapshot,
      client = client,
      plannerState = plannerState,
    }
  end

  local function loadState(name)
    if type(name) ~= "string" or name == "" then
      error("A named test state requires a non-empty name.", 2)
    end
    local encoded = type(exports) == "table" and exports[name]
    if type(encoded) ~= "string" then
      error("Named test state '" .. name .. "' was not provided by the test runner.", 2)
    end
    local snapshot, decodeError = ToDo.FakeWoWState.Decode(encoded)
    if type(snapshot) ~= "table" then
      error("Could not decode named test state '" .. name .. "': "
        .. tostring(decodeError), 2)
    end
    return createFixture(name, snapshot)
  end

  local function loadDefaultHumanPaladinState(overrides)
    if overrides ~= nil and type(overrides) ~= "table" then
      error("Default test-state overrides must be a table.", 2)
    end
    local snapshot = {
      level = 1,
      faction = "Alliance",
      class = "PALADIN",
      race = "Human",
      quests = {},
      completedQuests = {},
      bags = {},
      bank = {},
      mapPosition = { mapID = 0, x = 0, y = 0, zone = "Unknown" },
    }
    for key, value in pairs(overrides or {}) do
      snapshot[key] = value
    end
    return createFixture("default_human_paladin", snapshot)
  end

  return {
    load_state = loadState,
    load_default_human_paladin_state = loadDefaultHumanPaladinState,
  }
end
