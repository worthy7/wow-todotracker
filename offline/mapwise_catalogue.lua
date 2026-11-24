-- MapWise's Questie catalogue builds a record for every QuestieDB entity
-- (about 6.5 s offline), while QuestieDB itself decodes records on demand.
-- Planner paths rarely read the catalogue (for example the flight-master name
-- fallback), so Defer builds it on the first read of MapWise's record list or
-- ID index. Until then those reads are hidden behind the trigger, and the build
-- runs MapWise's own InitializeCatalogue from the load-time state.
local Catalogue = {}

function Catalogue.Defer(mapwise)
  local provider, data = mapwise.Provider, mapwise.Data
  assert(getmetatable(data) == nil and getmetatable(mapwise) == nil,
    "MapWise tables unexpectedly have metatables.")
  local authoredRecords, authoredById = rawget(data, "records"), rawget(mapwise, "byId")
  local built = false
  local function build()
    if built then return end
    built = true
    setmetatable(data, nil)
    setmetatable(mapwise, nil)
    data.records, mapwise.byId = authoredRecords, authoredById
    local ready, catalogueError = provider:InitializeCatalogue()
    if not ready then
      error(catalogueError or "MapWise could not initialize its QuestieDB catalogue.", 0)
    end
  end
  data.records, mapwise.byId = nil, nil
  setmetatable(data, { __index = function(_, key)
    if key == "records" then build(); return data.records end
  end })
  setmetatable(mapwise, { __index = function(_, key)
    if key == "byId" then build(); return mapwise.byId end
  end })
  return build
end

return Catalogue
