local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local offlineDir = source:match("^(.*)\\[^\\]+$") or "offline"
local service = dofile(offlineDir .. "\\planner_service.lua")
local zonePlanData = dofile(offlineDir .. "\\zone_plan_data.lua")
local jsonOutput = dofile(offlineDir .. "\\json_output.lua")

local profilesPath = assert(arg[1], "Zone-plan profile Lua path is required.")
local zoneQuestLevelDataPath =
  assert(arg[2], "Zone quest-level data Lua path is required.")
local plansPath = assert(arg[3], "Zone-plan JSON output path is required.")
local geometryPath = assert(arg[4], "World-geometry JSON output path is required.")

local function writeJson(path, value)
  local output, openError = io.open(path, "wb")
  if not output then error(openError, 0) end
  jsonOutput.EncodeTo(value, output)
  output:write("\n")
  output:close()
end

local plans = zonePlanData.Load(profilesPath, zoneQuestLevelDataPath)
local maps = service.NewRuntime():get_world_geometry()
if type(maps) ~= "table" then
  error("World map geometry is unavailable.", 0)
end

writeJson(plansPath, plans)
writeJson(geometryPath, {
  schemaVersion = 1,
  status = "ready",
  maps = maps,
})

io.write(string.format(
  "Exported %d area plans and %d world maps for the static viewer.\n",
  #plans.zones,
  #maps
))
