-- Run from the repository root with the installed QuestieDB and MapWise data:
--   lua tests\benchmark_deadmines.lua [expansions=2000] [cpuBudgetSeconds=120]
-- Searches the lvl1human state for two goals, each stopped after the same
-- number of expanded search nodes (CPU time is noisy, so both are reported):
--   level: reach level 23. Skipping The Deadmines is fine; the score is the
--     estimated time of the best route found.
--   all: every task within a 22-level horizon. The best route must turn in
--     every Deadmines quest in one Deadmines visit; the score is again its
--     estimated time.
-- Deadmines entries are reported for both goals. Passes when both searches
-- find a route and the all-tasks route completes The Deadmines in one entry.
local expansionBudget = tonumber(arg[1]) or 2000
local cpuBudget = tonumber(arg[2]) or 120
local DEADMINES_QUESTS = { 166, 167, 168, 214, 373, 2040, 92753 }
local ENTRY_KEY = "dungeon-entry:deadmines"

local service = require("offline.planner_service")
local state = assert(service.LoadNamedStates().lvl1human)
local runtime = service.NewRuntime()
runtime:get_state(state)
local ToDo = runtime._runtime.Addon()

local function deadmines(route)
  local entries, turnIns, previousRegion = 0, {}, nil
  for _, stop in ipairs(route) do
    local region = stop.point and stop.point.dungeonRegionKey
    if region == ENTRY_KEY and (previousRegion ~= ENTRY_KEY or stop.hearthstoneBefore) then
      entries = entries + 1
    end
    if stop.kind == "turnin" then
      turnIns[tonumber(stop.questID)] = true
    end
    previousRegion = region
  end
  local missing = {}
  for _, questID in ipairs(DEADMINES_QUESTS) do
    if not turnIns[questID] then missing[#missing + 1] = questID end
  end
  return entries, missing
end

local run
local originalSearch = ToDo.GoalPlanner.SearchRoute
ToDo.GoalPlanner.SearchRoute = function(route, plan, searchState, origin, travel, options)
  if type(options) ~= "table" or options.candidatePreview or not run then
    return originalSearch(route, plan, searchState, origin, travel, options)
  end
  local started = os.clock()
  options.maxExpansions = expansionBudget
  options.shouldCancel = function() return os.clock() - started > cpuBudget end
  options.onSolution = function(result, info)
    local found = {
      cpu = os.clock() - started,
      cost = info.bestEstimatedSeconds,
      expanded = info.expandedStates,
      steps = #result,
    }
    found.entries, found.missing = deadmines(result)
    run.first = run.first or found
    run.best = found
  end
  local searched, info, searchError = originalSearch(
    route, plan, searchState, origin, travel, options)
  run.cpu, run.expanded = os.clock() - started, info and info.expandedStates
  return searched, info, searchError
end

local function search(name, planTarget, horizon)
  run = { name = name }
  pcall(runtime.build_plan, runtime, state, { settings = {
    planTarget = planTarget,
    constraints = { planningHorizonLevels = horizon },
  } })
  local result = run
  run = nil
  return result
end

local function describe(label, found)
  return string.format(
    "%s cost=%.0f nodes=%s cpu=%.2fs steps=%d deadminesEntries=%d missingTurnIns=%s",
    label, found.cost or -1, tostring(found.expanded), found.cpu, found.steps,
    found.entries, #found.missing == 0 and "none" or table.concat(found.missing, ","))
end

local ok = true
for _, goal in ipairs({
  search("level", { mode = "reachLevel", level = 23 }, 1),
  search("all", { mode = "allTasks" }, 22),
}) do
  if not goal.best then
    ok = false
    print(string.format("FAIL %s: no route within %d nodes / %.0f CPU seconds",
      goal.name, expansionBudget, cpuBudget))
  else
    local passed = goal.name ~= "all"
      or (#goal.best.missing == 0 and goal.best.entries == 1)
    ok = ok and passed
    print(string.format("%s %s searched nodes=%s cpu=%.2fs", passed and "PASS" or "FAIL",
      goal.name, tostring(goal.expanded), goal.cpu))
    print("  " .. describe("first", goal.first))
    print("  " .. describe("best ", goal.best))
  end
end
io.stdout:flush()
os.exit(ok and 0 or 1)
