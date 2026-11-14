local _, ToDo = ...
ToDo = ToDo or {}

local Selection = {}
ToDo.QuestSelection = Selection

local function number(value)
  return type(value) == "number" and value == value
    and value ~= math.huge and value ~= -math.huge
end

local function sourceEnabled(sources, sourceID, includeDisabled)
  if includeDisabled then return true end
  local mode = sources[sourceID]
  return mode ~= nil and mode ~= false and mode ~= "off"
end

function Selection.Select(rows, options)
  options = type(options) == "table" and options or {}
  rows = type(rows) == "table" and rows or {}
  local sources = type(options.sources) == "table" and options.sources or {}
  local objectives, turnIns = {}, {}
  local stats = {
    excludedByLevel = 0,
    excludedDungeons = 0,
    dungeonUnknown = 0,
    pvpUnclassified = 0,
  }

  for _, quest in ipairs(rows) do
    if type(quest) == "table" and type(quest.id) == "number"
      and (quest.complete == false or quest.complete == true) then
      local isPvP
      if type(options.pvpStatus) == "function" then
        isPvP = options.pvpStatus(quest.id)
      end
      if isPvP == nil and options.pvpOnly ~= true then
        stats.pvpUnclassified = stats.pvpUnclassified + 1
      end

      local groupMatches = options.pvpOnly == nil
        or options.pvpOnly == true and isPvP == true
        or options.pvpOnly == false and isPvP ~= true
      local sourceID = isPvP == true and "pvpQuests"
        or quest.complete == false and "quests" or "turnIns"
      if groupMatches and sourceEnabled(sources, sourceID, options.includeDisabledSources == true) then
        local isDungeon, classified = false, true
        if options.includeDungeons == false and type(options.dungeonStatus) == "function" then
          isDungeon, classified = options.dungeonStatus(quest.id)
          isDungeon = isDungeon == true
          classified = classified == true
          if not classified then stats.dungeonUnknown = stats.dungeonUnknown + 1 end
        end

        if isDungeon then
          stats.excludedDungeons = stats.excludedDungeons + 1
        elseif quest.complete == false and number(options.levelGap) and options.levelGap > 0
          and number(options.playerLevel) and number(quest.level)
          and quest.level - options.playerLevel >= options.levelGap then
          stats.excludedByLevel = stats.excludedByLevel + 1
        elseif quest.complete == false then
          objectives[#objectives + 1] = quest.id
        else
          turnIns[#turnIns + 1] = quest.id
        end
      end
    end
  end

  return objectives, turnIns, stats
end
