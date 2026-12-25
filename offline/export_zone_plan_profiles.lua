local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local offlineDir = source:match("^(.*)\\[^\\]+$") or "offline"
local jsonOutput = dofile(offlineDir .. "\\json_output.lua")

local profilePath = assert(arg[1], "Profile Lua path is required.")
local checkpointPath = assert(arg[2], "Checkpoint JSON path is required.")
local chunk, loadError = loadfile(profilePath)
if not chunk then error(loadError, 0) end

local namespace = {}
chunk(nil, namespace)
local profiles = namespace.ZonePlanProfiles
if type(profiles) ~= "table" then
  error("The Lua file does not define ToDo.ZonePlanProfiles.", 0)
end

local temporaryPath = checkpointPath .. ".tmp"
local output, openError = io.open(temporaryPath, "wb")
if not output then error(openError, 0) end
jsonOutput.EncodeTo(profiles, output)
output:write("\n")
output:close()
local renamed, renameError = os.rename(temporaryPath, checkpointPath)
if not renamed then
  os.remove(temporaryPath)
  error(renameError, 0)
end
