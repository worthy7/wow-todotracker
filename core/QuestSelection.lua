local _, ToDo = ...
ToDo = ToDo or {}

local Selection = {}
ToDo.QuestSelection = Selection

local function number(value)
  return type(value) == "number" and value - value == 0
end

local function filterEnabled(goalFilters, filterID, includeDisabled)
  if includeDisabled then return true end
  return goalFilters[filterID] == true
end

function Selection.Select(rows, options)
  options = type(options) == "table" and options or {}
  rows = type(rows) == "table" and rows or {}
  local goalFilters = type(options.goalFilters) == "table" and options.goalFilters or {}
  local includeQuestLogRegardless = options.includeQuestLogRegardless == true
  local objectives, turnIns = {}, {}
  local seenQuestIDs = {}
  local stats = {
    excludedDungeons = 0,
    dungeonUnknown = 0,
    pvpUnclassified = 0,
    excludedBookQuests = 0,
    unclassifiedBookQuests = 0,
    failedQuests = 0,
  }

  for _, quest in ipairs(rows) do
    if type(quest) == "table" and quest.failed == true then
      -- A failed quest cannot be progressed or handed in; it is an abandon.
      stats.failedQuests = stats.failedQuests + 1
    elseif type(quest) == "table" and type(quest.id) == "number"
      and (quest.complete == false or quest.complete == true)
      and not seenQuestIDs[quest.id]
      and (includeQuestLogRegardless or not (type(options.questBlacklist) == "table"
        and (options.questBlacklist[quest.id] ~= nil
          or options.questBlacklist[tostring(quest.id)] ~= nil))) then
      seenQuestIDs[quest.id] = true
      local isPvP
      if type(options.pvpStatus) == "function" then
        isPvP = options.pvpStatus(quest.id)
      end
      local regularFilterID = quest.complete == false and "quests" or "turnIns"
      local includeDisabled = options.includeDisabledSources == true
      -- A missing tag only matters when PvP classification changes inclusion.
      if not includeQuestLogRegardless and isPvP == nil and options.pvpOnly ~= true
        and (options.pvpOnly == false
          or filterEnabled(goalFilters, "pvpQuests", includeDisabled)
            ~= filterEnabled(goalFilters, regularFilterID, includeDisabled)) then
        stats.pvpUnclassified = stats.pvpUnclassified + 1
      end

      local groupMatches = options.pvpOnly == nil
        or options.pvpOnly == true and isPvP == true
        or options.pvpOnly == false and isPvP ~= true
      local filterID = isPvP == true and "pvpQuests" or regularFilterID
      local bookQuestAllowed = true
      if not includeQuestLogRegardless and options.bookQuests == false then
        local isBookQuest
        if type(options.bookQuestStatus) == "function" then
          isBookQuest = options.bookQuestStatus(quest.id)
        end
        if isBookQuest == true then
          bookQuestAllowed = false
          stats.excludedBookQuests = stats.excludedBookQuests + 1
        elseif isBookQuest == nil then
          stats.unclassifiedBookQuests = stats.unclassifiedBookQuests + 1
        end
      end
      if groupMatches and bookQuestAllowed and (includeQuestLogRegardless
          or filterEnabled(goalFilters, filterID, options.includeDisabledSources == true)) then
        local isDungeon, classified = false, true
        if not includeQuestLogRegardless and options.includeDungeons == false
          and type(options.dungeonStatus) == "function" then
          isDungeon, classified = options.dungeonStatus(quest.id)
          isDungeon = isDungeon == true
          classified = classified == true
          if not classified then stats.dungeonUnknown = stats.dungeonUnknown + 1 end
        end

        if isDungeon then
          stats.excludedDungeons = stats.excludedDungeons + 1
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
