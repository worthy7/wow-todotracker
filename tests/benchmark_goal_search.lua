-- Run from the repository root with the installed QuestieDB and MapWise data.
local service = require("offline.planner_service")
local state = assert(service.LoadNamedStates().lvl1human)
local limit = tonumber(arg[1]) or 10000
local repeats = tonumber(arg[2]) or 1
local searchAlgorithm = arg[3] or "depthFirst"
local maxQueuedStates = tonumber(arg[4])
local taskGrouping = arg[5] or "replace"
local runtime = service.NewRuntime()
runtime:get_candidates(state)

for _, target in ipairs({
  { mode = "reachLevel", level = 2 },
  { mode = "allTasks" },
}) do
  for run = 1, repeats do
    collectgarbage("collect")
    local started = os.clock()
    local snapshot = runtime:build_plan(state, {
      captureSearchTree = true,
      maxExpansions = limit,
      searchAlgorithm = searchAlgorithm,
      maxQueuedStates = maxQueuedStates,
      settings = {
        planTarget = target,
        planningHorizonLevels = 1,
        taskGrouping = taskGrouping,
      },
    })
    local elapsed = os.clock() - started
    local search = assert(snapshot.summary.goalSearch, snapshot.message)
    print(string.format(
      "%s run=%d algorithm=%s grouping=%s status=%s candidates=%d expanded=%d "
        .. "queued=%d peak_queued=%d best=%.3f steps=%d search=%.3fs total=%.3fs",
      target.mode, run, search.searchAlgorithm, tostring(search.taskGrouping),
      search.status,
      search.candidateCount, search.expandedStates,
      search.queuedStates or 0, search.peakQueuedStates or 0,
      search.bestEstimatedSeconds or -1, #(snapshot.route or {}),
      search.searchElapsedSeconds or -1, elapsed))
    io.stdout:flush()
  end
end
