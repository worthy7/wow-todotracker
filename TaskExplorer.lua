local _, ToDo = ...
ToDo = ToDo or {}
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

local Explorer = {}
ToDo.TaskExplorer = Explorer

local TAB_ORDER = { "flight", "quests", "books", "skills" }
local TAB_LABELS = {
  flight = "Flight",
  quests = "Quests",
  books = "Books",
  skills = "Skills",
}
local TAB_EMPTY_LABELS = {
  flight = "flight paths",
  quests = "quests",
  books = "books",
  skills = "skills",
}
local STATUS_LABELS = {
  discovered = "Discovered",
  notDiscovered = "Not discovered",
  unknown = "Unknown",
  known = "Known",
  notKnown = "Not known",
  bag = "In bags",
  bank = "In bank",
  done = "Turned in",
  manual = "Marked complete",
  questflag = "Quest complete",
  missing = "Missing",
}

local function wow()
  return type(ToDo.Ports) == "table" and ToDo.Ports.Get("wow")
end

local function stringValue(value)
  if value == nil or value == "" then return "-" end
  return tostring(value)
end

local function questRows()
  local game = wow()
  local api = type(game) == "table" and game.C_QuestLog
  if type(api) ~= "table" or type(api.GetNumQuestLogEntries) ~= "function"
    or type(api.GetInfo) ~= "function" then
    return nil, "The current quest-log API is unavailable."
  end

  local countOK, countOrError = pcall(api.GetNumQuestLogEntries)
  local count = countOK and tonumber(countOrError)
  if not countOK then
    return nil, "Could not read the number of quest-log entries: " .. tostring(countOrError)
  elseif not count then
    return nil, "The quest-log entry count is unavailable."
  end

  local rows, warnings = {}, {}
  for index = 1, count do
    local infoOK, info = pcall(api.GetInfo, index)
    if not infoOK then
      return nil, "Could not read quest-log entry " .. tostring(index) .. ": "
        .. tostring(info)
    end
    if type(info) == "table" and info.isHeader ~= true and info.isHeader ~= 1
      and tonumber(info.questID or info.questId) then
      local questID = tonumber(info.questID or info.questId)
      local complete = info.isComplete == true
      if type(api.IsComplete) == "function" then
        local completeOK, isComplete = pcall(api.IsComplete, questID)
        if not completeOK then
          return nil, "Could not read completion state for quest " .. tostring(questID)
            .. ": " .. tostring(isComplete)
        end
        complete = complete or isComplete == true
      end

      local objectives = {}
      if type(api.GetQuestObjectives) == "function" then
        local objectivesOK, values = pcall(api.GetQuestObjectives, questID)
        if not objectivesOK then
          return nil, "Could not read objectives for quest " .. tostring(questID)
            .. ": " .. tostring(values)
        end
        if type(values) == "table" then
          for objectiveIndex, objective in ipairs(values) do
            if type(objective) == "table" then
              local text = objective.text or objective.objectiveText or objective.name
                or ("Objective " .. tostring(objectiveIndex))
              local fulfilled = tonumber(objective.numFulfilled or objective.fulfilled)
              local required = tonumber(objective.numRequired or objective.required)
              if required then
                text = tostring(text) .. " (" .. tostring(fulfilled or 0)
                  .. "/" .. tostring(required) .. ")"
              elseif objective.finished == true then
                text = tostring(text) .. " (done)"
              end
              objectives[#objectives + 1] = tostring(text)
            end
          end
        end
      else
        warnings[#warnings + 1] = "Quest objective details are unavailable."
      end

      rows[#rows + 1] = {
        quest = info.title or ("Quest #" .. tostring(questID)),
        status = complete and "ready" or "inProgress",
        objectives = #objectives > 0 and table.concat(objectives, " | ")
          or "No objectives reported",
        questID = questID,
      }
    end
  end
  return rows, #warnings > 0 and table.concat(warnings, " ") or nil
end

local function skillRows()
  local api = wow()
  if type(api) ~= "table" then return nil, "The WoW skill APIs are unavailable." end

  local rows, byName, warnings = {}, {}, {}
  local function add(name, skill, maxSkill, source)
    if type(name) ~= "string" or name == "" then return end
    local key = name:lower()
    local row = byName[key]
    if not row then
      row = { skill = name, rank = nil, source = source }
      byName[key] = row
      rows[#rows + 1] = row
    elseif source == "Profession" then
      row.source = source
    end
    if source == "Profession" or row.source ~= "Profession" then
      if tonumber(skill) then row.rank = tonumber(skill) end
      if tonumber(maxSkill) then row.maxRank = tonumber(maxSkill) end
    end
  end

  local professionAPIAvailable = type(api.GetProfessions) == "function"
    and type(api.GetProfessionInfo) == "function"
  if professionAPIAvailable then
    local ok, first, second, archaeology, fishing, cooking =
      pcall(api.GetProfessions)
    if not ok then
      warnings[#warnings + 1] = "Could not read professions: " .. tostring(first)
    else
      local professionIndices = { first, second, archaeology, fishing, cooking }
      for slot = 1, 5 do
        local index = professionIndices[slot]
        if type(index) == "number" then
          local infoOK, name, _, skill, maxSkill =
            pcall(api.GetProfessionInfo, index)
          if infoOK then
            add(name, skill, maxSkill, "Profession")
          else
            warnings[#warnings + 1] = "Could not read a profession: " .. tostring(name)
          end
        end
      end
    end
  end

  local skillLineAPIAvailable = type(api.GetNumSkillLines) == "function"
    and type(api.GetSkillLineInfo) == "function"
  if skillLineAPIAvailable then
    local countOK, countOrError = pcall(api.GetNumSkillLines)
    local count = countOK and tonumber(countOrError)
    if not countOK then
      warnings[#warnings + 1] = "Could not read skill-line count: "
        .. tostring(countOrError)
    elseif count then
      for index = 1, count do
        local infoOK, name, isHeader, _, skill, _, _, maxSkill =
          pcall(api.GetSkillLineInfo, index)
        if not infoOK then
          warnings[#warnings + 1] = "Could not read skill line " .. tostring(index)
            .. ": " .. tostring(name)
        elseif isHeader ~= true and isHeader ~= 1 then
          add(name, skill, maxSkill, "Skill line")
        end
      end
    else
      warnings[#warnings + 1] = "The skill-line count is unavailable."
    end
  end

  if not professionAPIAvailable and not skillLineAPIAvailable then
    return nil, "The client does not expose profession or skill-line APIs."
  end
  table.sort(rows, function(first, second)
    return first.skill:lower() < second.skill:lower()
  end)
  return rows, #warnings > 0 and table.concat(warnings, " ") or nil
end

local function snapshot(tabID)
  if tabID == "flight" then
    local state = ToDo.FlightPathKnowledge
    if type(state) ~= "table" or type(state.GetSnapshot) ~= "function" then
      return nil, "ToDo Tracker flight-path state is unavailable."
    end
    return state.GetSnapshot()
  elseif tabID == "quests" then
    return questRows()
  elseif tabID == "books" then
    local books = ToDo.BookSources
    if type(books) ~= "table" or type(books.GetBookStates) ~= "function" then
      return nil, "ToDo Tracker book-state source is unavailable."
    end
    return books.GetBookStates()
  elseif tabID == "skills" then
    return skillRows()
  end
  return nil, "Unknown Task Explorer tab: " .. tostring(tabID)
end

Explorer.GetSnapshot = snapshot

local function gamepadIsActive(game)
  local getCVar = type(game) == "table" and game.GetCVar or GetCVar
  local gamePad = type(game) == "table" and game.C_GamePad or C_GamePad
  if type(getCVar) ~= "function" or type(gamePad) ~= "table"
    or type(gamePad.GetAllDeviceIDs) ~= "function" then
    return false
  end
  local enabledOK, enabled = pcall(getCVar, "GamePadEnable")
  if not enabledOK or enabled ~= "1" then return false end
  local devicesOK, devices = pcall(gamePad.GetAllDeviceIDs)
  return devicesOK and type(devices) == "table" and #devices > 0
end

local function forceWorldMap(game, mapFrame, mapAPI, mapID)
  local isShown = false
  if type(mapFrame.IsShown) == "function" then
    local shownOK, shown = pcall(mapFrame.IsShown, mapFrame)
    isShown = shownOK and shown == true
  end
  if isShown then
    if not mapID then return true end
    if type(mapFrame.SetMapID) == "function" then
      local setOK, setResult = pcall(mapFrame.SetMapID, mapFrame, mapID)
      if setOK and setResult ~= false then return true end
    end
  end

  if gamepadIsActive(game) then return "pending" end
  if mapID and type(mapAPI) == "table" and type(mapAPI.OpenWorldMap) == "function" then
    local openOK, openResult = pcall(mapAPI.OpenWorldMap, mapID)
    if openOK and openResult ~= false then return true end
  end

  local openWorldMap = type(game) == "table" and game.OpenWorldMap or OpenWorldMap
  if mapID and type(openWorldMap) == "function" then
    local openOK, openResult = pcall(openWorldMap, mapID)
    if openOK and openResult ~= false then return true end
  end

  local toggleWorldMap = type(game) == "table" and game.ToggleWorldMap or ToggleWorldMap
  if not isShown and type(toggleWorldMap) == "function" then
    pcall(toggleWorldMap)
  end
  if mapID and type(mapFrame.SetMapID) == "function" then
    local setOK, setResult = pcall(mapFrame.SetMapID, mapFrame, mapID)
    if setOK and setResult ~= false then return true end
  end
  if not mapID and type(mapFrame.IsShown) == "function" then
    local shownOK, shown = pcall(mapFrame.IsShown, mapFrame)
    return shownOK and shown == true
  end
  return false
end

function Explorer.ShowOnMap(nodeID)
  local game = wow()
  local mapFrame = type(game) == "table" and game.WorldMapFrame or WorldMapFrame
  local mapAPI = type(game) == "table" and game.C_Map
  if type(mapFrame) ~= "table" then
    return false, "The Blizzard World Map frame is unavailable."
  end
  if type(game) == "table" and type(game.InCombatLockdown) == "function" then
    local combatOK, inCombat = pcall(game.InCombatLockdown)
    if combatOK and inCombat then
      return false, "The World Map cannot be switched by the addon during combat."
    end
  elseif type(InCombatLockdown) == "function" then
    local combatOK, inCombat = pcall(InCombatLockdown)
    if combatOK and inCombat then
      return false, "The World Map cannot be switched by the addon during combat."
    end
  end

  local currentMapID
  if type(mapFrame.IsShown) == "function" and type(mapFrame.GetMapID) == "function" then
    local currentOK, shown = pcall(mapFrame.IsShown, mapFrame)
    if currentOK and shown then
      local mapOK, mapID = pcall(mapFrame.GetMapID, mapFrame)
      if mapOK then currentMapID = mapID end
    end
  end
  if not currentMapID and type(mapAPI) == "table"
    and type(mapAPI.GetBestMapForUnit) == "function" then
    local mapOK, mapID = pcall(mapAPI.GetBestMapForUnit, "player")
    if mapOK then currentMapID = mapID end
  end
  local opened = forceWorldMap(game, mapFrame, mapAPI, currentMapID)
  if opened == "pending" then
    return false, "Open the World Map with the controller, then click Map again."
  elseif not opened then
    return false, "Could not open the Blizzard World Map."
  end

  local flightState = ToDo.FlightPathKnowledge
  if type(flightState) ~= "table" or type(flightState.FindMapLocation) ~= "function" then
    return false, "Opened the Blizzard World Map, but taxi-node lookup is unavailable."
  end
  local location, locationError = flightState.FindMapLocation(nodeID)
  if not location then
    return false, "Opened the Blizzard World Map, but " .. tostring(locationError)
  end
  if location.source == "MapWise" then
    ToDo.LogDiagnostic("Task Explorer map coordinates",
      "Using MapWise's flight-master location for taxi node " .. tostring(nodeID) .. ".")
  end

  local mapPoint = type(game) == "table" and game.UiMapPoint
  local superTrack = type(game) == "table" and game.C_SuperTrack
  if type(mapAPI) ~= "table" or type(mapAPI.SetUserWaypoint) ~= "function"
    or type(mapPoint) ~= "table" or type(mapPoint.CreateFromCoordinates) ~= "function" then
    return false, "Opened the Blizzard World Map, but the waypoint API is unavailable."
  end
  local selected = forceWorldMap(game, mapFrame, mapAPI, location.mapID)
  if selected == "pending" then
    return false, "The World Map must be opened with the controller before placing a waypoint."
  elseif not selected then
    return false, "The taxi node's map could not be opened."
  end
  if type(mapAPI.CanSetUserWaypointOnMap) == "function" then
    local allowedOK, allowed = pcall(mapAPI.CanSetUserWaypointOnMap, location.mapID)
    if not allowedOK then
      return false, "Could not check whether the Blizzard map accepts a waypoint."
    elseif allowed ~= true then
      return false, "The Blizzard map does not allow a waypoint on this map."
    end
  end

  local pointOK, point = pcall(mapPoint.CreateFromCoordinates,
    location.mapID, location.x, location.y)
  if not pointOK or not point then
    return false, "The client could not create a waypoint for this taxi node."
  end
  local waypointOK, waypointResult = pcall(mapAPI.SetUserWaypoint, point)
  if not waypointOK or waypointResult == false then
    return false, "The client could not place a waypoint at this taxi node."
  end
  if window and type(window.Hide) == "function" then window:Hide() end

  if type(superTrack) == "table"
    and type(superTrack.SetSuperTrackedUserWaypoint) == "function" then
    local trackedOK, trackedResult =
      pcall(superTrack.SetSuperTrackedUserWaypoint, true)
    if not trackedOK or trackedResult == false then
      return true, "Waypoint placed, but user-waypoint tracking could not be enabled."
    end
  end
  return true
end

local window

local function reportMapAction(nodeID)
  ToDo.LogDiagnostic("Task Explorer map click",
    "Handler fired for taxi node " .. tostring(nodeID) .. ".")
  local callOK, opened, message = pcall(Explorer.ShowOnMap, nodeID)
  local shouldLogFailure = not callOK or not opened or message ~= nil
  if not callOK then
    message = "Map action raised an error: " .. tostring(opened)
  elseif opened and not message then
    message = "Opened the Blizzard map for taxi node " .. tostring(nodeID) .. "."
  elseif not opened then
    message = message or "Could not open the Blizzard map."
  end
  if shouldLogFailure then
    ToDo.LogDiagnostic("Task Explorer map action", tostring(message))
  end
  if window and window.status then
    window.status:SetText("Map action: " .. tostring(message))
  end
end

local TAB_COLUMNS = {
  flight = {
    { key = "location", label = "Flight location", width = 250 },
    { key = "id", label = "Taxi Node ID", width = 82 },
    { key = "status", label = "Effective", width = 115 },
    { key = "storedStatus", label = "Saved", width = 115 },
    {
      label = "Evidence",
      width = 190,
      value = function(row)
        local evidence = row.source or "No saved evidence"
        if row.mapExplored then evidence = evidence .. " | map explored" end
        if row.at and type(date) == "function" then
          evidence = evidence .. " | " .. date("%m-%d %H:%M", row.at)
        end
        return evidence
      end,
    },
    { label = "Map", action = "showMap", width = 65 },
  },
  quests = {
    { key = "quest", label = "Quest", width = 245 },
    {
      key = "status",
      label = "Status",
      width = 115,
      value = function(row) return row.status == "ready" and "Ready to turn in" or "In progress" end,
    },
    { key = "objectives", label = "Objectives and progress", width = 435 },
  },
  books = {
    { key = "name", label = "Book", width = 350 },
    {
      key = "state",
      label = "State",
      width = 150,
      value = function(row)
        return row.error and "Unavailable"
          or STATUS_LABELS[row.state] or stringValue(row.state)
      end,
    },
    {
      label = "Quest / Item",
      width = 295,
      value = function(row)
        return "Quest " .. stringValue(row.questID) .. " / Item " .. stringValue(row.itemID)
      end,
    },
  },
  skills = {
    { key = "skill", label = "Skill or profession", width = 360 },
    {
      label = "Rank",
      width = 160,
      value = function(row)
        return row.rank ~= nil and tostring(row.rank) .. " / " .. stringValue(row.maxRank)
          or "Unavailable"
      end,
    },
    { key = "source", label = "Source", width = 180 },
  },
}

local activeTab = "flight"
local rowFrames = {}
local ROW_HEIGHT = 42
local lastRows, lastWarning, lastError, lastRefreshedAt

local function colorText(fontString, color)
  fontString:SetTextColor(color[1], color[2], color[3])
end

local function createBackdrop(frame)
  if type(BackdropTemplateMixin) == "table" and type(frame.SetBackdrop) == "function" then
    frame:SetBackdrop({
      bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
      tile = true, tileSize = 16, edgeSize = 14,
      insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    frame:SetBackdropColor(0.035, 0.045, 0.06, 0.96)
    frame:SetBackdropBorderColor(0.3, 0.52, 0.52, 0.95)
  else
    frame.bg = frame:CreateTexture(nil, "BACKGROUND")
    frame.bg:SetAllPoints()
    frame.bg:SetColorTexture(0.035, 0.045, 0.06, 0.96)
  end
end

local function columnValue(column, row)
  if type(column.value) == "function" then
    return stringValue(column.value(row))
  end
  local value = row[column.key]
  return STATUS_LABELS[value] or stringValue(value)
end

local function layoutColumns(columns)
  local baseWidth, gap = 0, 4
  for _, column in ipairs(columns) do baseWidth = baseWidth + column.width end
  local available = window.content:GetWidth()
  local usable = math.max(1, available - 16 - gap * (#columns - 1))
  local scale = usable / baseWidth
  local result, offset = {}, 8
  for index, column in ipairs(columns) do
    local width = math.max(32, math.floor(column.width * scale))
    result[index] = { offset = offset, width = width }
    offset = offset + width + gap
  end
  return result
end

local function updateColumnHeaders(columns, layout)
  for index, label in ipairs(window.columnLabels) do
    local column = columns[index]
    local placement = layout[index]
    if column then
      label:ClearAllPoints()
      label:SetPoint("TOPLEFT", window.columnHeader, "TOPLEFT", placement.offset, -2)
      label:SetWidth(placement.width)
      label:SetText(column.label)
      label:Show()
    else
      label:Hide()
    end
  end
  for index = #window.columnLabels + 1, #columns do
    local column = columns[index]
    local placement = layout[index]
    local label = window.columnHeader:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetPoint("TOPLEFT", window.columnHeader, "TOPLEFT", placement.offset, -2)
    label:SetWidth(placement.width)
    label:SetText(column.label)
    colorText(label, { 0.45, 0.9, 0.8 })
    window.columnLabels[index] = label
  end
end

local function updateTabs()
  if not window then return end
  for _, tabID in ipairs(TAB_ORDER) do
    local button = window.tabs[tabID]
    if button then
      colorText(button.label, tabID == activeTab
        and { 0.45, 0.9, 0.8 } or { 0.82, 0.85, 0.88 })
    end
  end
end

local function updateRowFrame(rowFrame, rowIndex, row, columns, layout)
  rowFrame:ClearAllPoints()
  rowFrame:SetPoint("TOPLEFT", window.content, "TOPLEFT", 0, -(rowIndex - 1) * ROW_HEIGHT)
  rowFrame:SetSize(window.content:GetWidth(), ROW_HEIGHT)
  rowFrame.bg:SetColorTexture(0.1, 0.12, 0.15, rowIndex % 2 == 0 and 0.72 or 0.42)
  rowFrame:Show()

  local hasMapButton = false
  for columnIndex, column in ipairs(columns) do
    local placement = layout[columnIndex]
    if column.action == "showMap" then
      hasMapButton = true
      if not rowFrame.mapButton then
        rowFrame.mapButton = CreateFrame("Button", nil, rowFrame, "UIPanelButtonTemplate")
        rowFrame.mapButton:EnableMouse(true)
        rowFrame.mapButton:RegisterForClicks("LeftButtonUp")
        rowFrame.mapButton:SetText("Map")
        rowFrame.mapButton:SetScript("OnEnter", function(self)
          GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
          GameTooltip:AddLine("Show on Blizzard map", 1, 1, 1)
          GameTooltip:AddLine("Opens the WoW map, closes Task Explorer, and replaces the current user waypoint.",
            0.75, 0.8, 0.82, true)
          GameTooltip:Show()
        end)
        rowFrame.mapButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
      end
      rowFrame.mapButton:ClearAllPoints()
      rowFrame.mapButton:SetPoint("TOPLEFT", rowFrame, "TOPLEFT", placement.offset, -9)
      rowFrame.mapButton:SetSize(placement.width, 24)
      rowFrame.mapButton:SetScript("OnClick", function()
        reportMapAction(row.id)
      end)
      rowFrame.mapButton:Show()
    else
      local cell = rowFrame.cells[columnIndex]
      if not cell then
        cell = rowFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        cell:SetJustifyH("LEFT")
        cell:SetJustifyV("TOP")
        cell:SetWordWrap(true)
        rowFrame.cells[columnIndex] = cell
      end
      cell:ClearAllPoints()
      cell:SetPoint("TOPLEFT", rowFrame, "TOPLEFT", placement.offset, -5)
      cell:SetWidth(placement.width)
      cell:SetText(columnValue(column, row))
      colorText(cell, { 0.88, 0.9, 0.92 })
      cell:Show()
    end
  end
  for columnIndex = #columns + 1, #rowFrame.cells do
    rowFrame.cells[columnIndex]:Hide()
  end
  if not hasMapButton and rowFrame.mapButton then rowFrame.mapButton:Hide() end
end

local function render()
  if not window then return end
  updateTabs()
  local columns = TAB_COLUMNS[activeTab]
  local layout = layoutColumns(columns)
  updateColumnHeaders(columns, layout)
  if activeTab == "flight" then
    window.sourceNote:Show()
    window.mapTestButton:Show()
  else
    window.sourceNote:Hide()
    window.mapTestButton:Hide()
  end
  for _, rowFrame in ipairs(rowFrames) do rowFrame:Hide() end
  if not lastRows then
    window.status:SetText("Could not read " .. TAB_LABELS[activeTab] .. " state: "
      .. tostring(lastError))
    window.empty:SetText("")
    window.empty:Hide()
    window.content:SetHeight(1)
    return
  end

  for index, row in ipairs(lastRows) do
    local rowFrame = rowFrames[index]
    if not rowFrame then
      rowFrame = CreateFrame("Frame", nil, window.content)
      rowFrame:EnableMouse(false)
      rowFrame.bg = rowFrame:CreateTexture(nil, "BACKGROUND")
      rowFrame.bg:SetAllPoints()
      rowFrame.cells = {}
      rowFrames[index] = rowFrame
    end
    updateRowFrame(rowFrame, index, row, columns, layout)
  end

  window.content:SetHeight(math.max(1, #lastRows * ROW_HEIGHT))
  if window.scroll.UpdateScrollChildRect then window.scroll:UpdateScrollChildRect() end
  if #lastRows == 0 then
    window.empty:SetText("No " .. TAB_EMPTY_LABELS[activeTab] .. " to display.")
    window.empty:Show()
  else
    window.empty:Hide()
  end
  window.status:SetText(tostring(#lastRows) .. " entries"
    .. (lastWarning and ("; " .. lastWarning) or "")
    .. (type(lastRefreshedAt) == "string" and lastRefreshedAt ~= ""
      and ("; refreshed " .. lastRefreshedAt) or ""))
end

local function refresh()
  if not window then return end
  local rows, warning = snapshot(activeTab)
  lastRows = rows
  lastWarning = warning
  lastError = rows and nil or warning
  lastRefreshedAt = type(date) == "function" and date("%H:%M:%S") or ""
  render()
end

local function createWindow()
  local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
  window = CreateFrame("Frame", "ToDoTrackerTaskExplorer", UIParent, template)
  window:SetSize(900, 560)
  window:SetFrameStrata("DIALOG")
  window:SetClampedToScreen(true)
  window:SetMovable(true)
  if type(window.SetResizable) == "function" then window:SetResizable(true) end
  if type(window.SetResizeBounds) == "function" then
    window:SetResizeBounds(720, 400, 1400, 1000)
  else
    if type(window.SetMinResize) == "function" then window:SetMinResize(720, 400) end
    if type(window.SetMaxResize) == "function" then window:SetMaxResize(1400, 1000) end
  end
  window:EnableMouse(true)
  createBackdrop(window)
  window:SetPoint("CENTER", UIParent, "CENTER", 0, 0)

  window.header = CreateFrame("Frame", nil, window)
  window.header:SetPoint("TOPLEFT", window, "TOPLEFT", 8, -8)
  window.header:SetPoint("TOPRIGHT", window, "TOPRIGHT", -8, -8)
  window.header:SetHeight(38)
  window.header:EnableMouse(true)
  window.header:RegisterForDrag("LeftButton")
  window.header:SetScript("OnDragStart", function() window:StartMoving() end)
  window.header:SetScript("OnDragStop", function() window:StopMovingOrSizing() end)
  window.title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  window.title:SetPoint("LEFT", window.header, "LEFT", 10, 0)
  window.title:SetText("Task Explorer")
  colorText(window.title, { 0.45, 0.9, 0.8 })
  window.close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
  window.close:SetPoint("TOPRIGHT", window, "TOPRIGHT", -3, -3)

  window.tabs = {}
  for index, tabID in ipairs(TAB_ORDER) do
    local button = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    button:SetSize(92, 24)
    button:SetPoint("TOPLEFT", window, "TOPLEFT", 14 + (index - 1) * 98, -52)
    button:SetText(TAB_LABELS[tabID])
    button.label = button:GetFontString()
    button:SetScript("OnClick", function()
      activeTab = tabID
      refresh()
    end)
    window.tabs[tabID] = button
  end
  window.refreshButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.refreshButton:SetSize(82, 24)
  window.refreshButton:SetPoint("TOPRIGHT", window, "TOPRIGHT", -38, -52)
  window.refreshButton:SetText("Refresh")
  window.refreshButton:SetScript("OnClick", refresh)
  window.mapTestButton = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
  window.mapTestButton:SetSize(78, 24)
  window.mapTestButton:SetPoint("RIGHT", window.refreshButton, "LEFT", -6, 0)
  window.mapTestButton:EnableMouse(true)
  window.mapTestButton:RegisterForClicks("LeftButtonUp")
  window.mapTestButton:SetText("Click test")
  window.mapTestButton:SetScript("OnClick", function(self)
    self:SetText("Clicked")
    window.status:SetText("External button click registered.")
    ToDo.LogDiagnostic("Task Explorer click test", "Standalone button click handler fired.")
  end)
  window.sourceNote = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.sourceNote:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -82)
  window.sourceNote:SetText("Master list comes from MapWise.")
  colorText(window.sourceNote, { 0.45, 0.9, 0.8 })
  window.status = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.status:SetPoint("TOPLEFT", window, "TOPLEFT", 16, -101)
  window.status:SetPoint("RIGHT", window, "RIGHT", -18, 0)
  window.status:SetHeight(24)
  window.status:SetJustifyH("LEFT")
  window.status:SetWordWrap(true)
  colorText(window.status, { 0.7, 0.75, 0.8 })

  window.columnHeader = CreateFrame("Frame", nil, window)
  window.columnHeader:SetPoint("TOPLEFT", window, "TOPLEFT", 14, -128)
  window.columnHeader:SetPoint("TOPRIGHT", window, "TOPRIGHT", -28, 0)
  window.columnHeader:SetHeight(20)
  window.columnLabels = {}

  window.scroll = CreateFrame("ScrollFrame", nil, window, "UIPanelScrollFrameTemplate")
  window.scroll:SetPoint("TOPLEFT", window, "TOPLEFT", 14, -152)
  window.scroll:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -30, 14)
  window.content = CreateFrame("Frame", nil, window.scroll)
  window.content:SetSize(840, 1)
  window.scroll:SetScrollChild(window.content)
  local scrollWidth = window.scroll:GetWidth()
  if scrollWidth > 0 then window.content:SetWidth(scrollWidth) end
  window.empty = window.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  window.empty:SetPoint("TOPLEFT", window.content, "TOPLEFT", 8, -8)
  window.empty:SetJustifyH("LEFT")
  colorText(window.empty, { 0.7, 0.75, 0.8 })

  window.resizeGrip = CreateFrame("Button", nil, window)
  window.resizeGrip:SetSize(16, 16)
  window.resizeGrip:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -7, 7)
  window.resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
  window.resizeGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
  window.resizeGrip:RegisterForDrag("LeftButton")
  window.resizeGrip:SetScript("OnDragStart", function() window:StartSizing("BOTTOMRIGHT") end)
  window.resizeGrip:SetScript("OnDragStop", function()
    window:StopMovingOrSizing()
    render()
  end)
  window:SetScript("OnSizeChanged", function()
    local width = window.scroll:GetWidth()
    if width > 0 then window.content:SetWidth(width) end
    render()
  end)
end

function Explorer.Open()
  if not window then createWindow() end
  window:Show()
  window:Raise()
  refresh()
end

function Explorer.Refresh()
  refresh()
end

function Explorer.SelectTab(tabID)
  if not TAB_COLUMNS[tabID] then
    return false, "Unknown Task Explorer tab: " .. tostring(tabID)
  end
  activeTab = tabID
  if window then refresh() end
  return true
end
