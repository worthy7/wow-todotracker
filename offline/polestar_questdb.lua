-- Loads Polestar's quest database outside the game: Polestar's QuestDB module
-- and the Polestar_QuestDB data files, with a stub namespace for the Polestar
-- functions they call while loading. Returns Polestar.QuestDB, or nil when
-- the addons are not installed beside ToDoTracker.
return function(addonDir)
  local polestarDir = addonDir .. "\\..\\Polestar"
  local dataDir = addonDir .. "\\..\\Polestar_QuestDB"
  local toc = io.open(dataDir .. "\\Polestar_QuestDB.toc", "r")
  if not toc then return nil end
  local dataFiles = {}
  for line in toc:lines() do
    local fileName = line:match("^([^#].-%.lua)%s*$")
    if fileName then dataFiles[#dataFiles + 1] = fileName end
  end
  toc:close()

  local function noop() end
  local ns = {
    L = setmetatable({}, { __index = function(_, key) return key end }),
    RegisterDefaults = noop,
    RegisterCommand = noop,
    RegisterEvent = noop,
    Debug = noop,
    Fire = noop,
    Get = function() return true end,
    On = noop,
  }
  local environment = setmetatable({ Polestar = ns }, { __index = _G })
  local function load(path, addonName)
    local chunk, loadError = loadfile(path)
    if not chunk then error("could not load " .. path .. ": " .. tostring(loadError), 0) end
    setfenv(chunk, environment)
    chunk(addonName, ns)
  end
  load(polestarDir .. "\\Core\\LuaChunks.lua", "Polestar")
  load(polestarDir .. "\\Quests\\QuestDB.lua", "Polestar")
  for _, fileName in ipairs(dataFiles) do
    load(dataDir .. "\\" .. fileName, "Polestar_QuestDB")
  end
  return ns.QuestDB.IsLoaded() and ns.QuestDB or nil
end
