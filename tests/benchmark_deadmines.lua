-- Run from the repository root with the installed QuestieDB and MapWise data:
--   lua tests\benchmark_deadmines.lua [cpuBudgetSeconds=60] [targetLevel=23]
-- Passes when the first complete lvl1human route enters The Deadmines once,
-- does every objective that requires the entry in that visit, and turns in
-- every Deadmines quest, within the CPU budget for the goal search (setup
-- time is not counted). Objectives outside the entrance (quest 168's mobs)
-- may be done anywhere.
local cpuBudget = tonumber(arg[1]) or 60
local targetLevel = tonumber(arg[2]) or 23
local DEADMINES_QUESTS = { 166, 167, 168, 214, 373, 2040, 92753 }
local ENTRY_KEY = "dungeon-entry:deadmines"

local service = require("offline.planner_service")
local state = assert(service.LoadNamedStates().lvl1human)
local runtime = service.NewRuntime()
runtime:get_state(state)
local ToDo = runtime._runtime.Addon()

local deadminesQuest = {}
for _, questID in ipairs(DEADMINES_QUESTS) do deadminesQuest[questID] = true end

local function requiresEntry(stop)
  for _, key in ipairs(stop.requiredStopKeys or {}) do
    if key == ENTRY_KEY then return true end
  end
  return false
end

local function check(route)
  local entries, objectives, turnIns = {}, {}, {}
  for index, stop in ipairs(route) do
    local questID = tonumber(stop.questID)
    if stop.kind == "dungeonEntry" and stop.routeKey == ENTRY_KEY then
      entries[#entries + 1] = index
    elseif stop.kind == "objective" and requiresEntry(stop) then
      objectives[#objectives + 1] = index
    elseif deadminesQuest[questID] and stop.kind == "turnin" then
      turnIns[questID] = true
    end
  end
  if #entries ~= 1 then
    return false, string.format("expected one Deadmines entry, found %d", #entries)
  end
  for _, questID in ipairs(DEADMINES_QUESTS) do
    if not turnIns[questID] then
      return false, "quest " .. questID .. " is not turned in"
    end
  end
  local entry, last = entries[1], objectives[#objectives] or entries[1]
  for index = entry + 1, last do
    local stop = route[index]
    if not deadminesQuest[tonumber(stop.questID)] then
      return false, string.format(
        "step %d (%s quest %s) interrupts the Deadmines visit (steps %d-%d)",
        index, tostring(stop.kind), tostring(stop.questID), entry, last)
    end
  end
  if objectives[1] and objectives[1] < entry then
    return false, "a Deadmines objective precedes the entry"
  end
  return true, string.format("entry at step %d, %d objectives through step %d",
    entry, #objectives, last)
end

local first
local originalSearch = ToDo.GoalPlanner.SearchRoute
ToDo.GoalPlanner.SearchRoute = function(route, plan, searchState, origin, travel, options)
  if type(options) ~= "table" or options.candidatePreview then
    return originalSearch(route, plan, searchState, origin, travel, options)
  end
  local started = os.clock()
  options.shouldCancel = function()
    return first ~= nil or os.clock() - started > cpuBudget
  end
  options.onSolution = function(result, info)
    if first then return end
    first = {
      cpu = os.clock() - started,
      cost = info.bestEstimatedSeconds,
      expanded = info.expandedStates,
      steps = #result,
    }
    first.ok, first.detail = check(result)
  end
  return originalSearch(route, plan, searchState, origin, travel, options)
end

pcall(runtime.build_plan, runtime, state, { settings = {
  planTarget = { mode = "reachLevel", level = targetLevel },
  constraints = { planningHorizonLevels = 1 },
} })

if not first then
  print(string.format("FAIL no complete route within %.0f CPU seconds", cpuBudget))
  os.exit(1)
end
print(string.format(
  "%s first route cpu=%.2fs budget=%.0fs cost=%.0f steps=%d expanded=%s: %s",
  first.ok and "PASS" or "FAIL", first.cpu, cpuBudget, first.cost or -1,
  first.steps, tostring(first.expanded), first.detail))
io.stdout:flush()
os.exit(first.ok and first.cpu <= cpuBudget and 0 or 1)
