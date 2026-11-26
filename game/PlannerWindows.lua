local _, ToDo = ...

if type(setfenv) == "function" then setfenv(1, ToDo.Ports.Environment()) end

ToDo.AttachPlannerWindows = function(windows, read, actions)
  local Number = actions.Number
  local SelectedQuestIDs = actions.SelectedQuestIDs
  local RouteToStep = actions.RouteToStep
  local SetStatus = actions.SetStatus
  local InvalidateSourceTaskCounts = actions.InvalidateSourceTaskCounts
  local BuildRoute = actions.BuildRoute
  local LoadTaskList = actions.LoadTaskList
  local SetTaskListOrdering = actions.SetTaskListOrdering
  local StepLocation = actions.StepLocation
  local RenderOpenWindows = actions.RenderOpenWindows
  local StartSourceTaskCountRefresh = actions.StartSourceTaskCountRefresh
  local HasWorldPoint = actions.HasWorldPoint
  local CountUnmappedRows = actions.CountUnmappedRows
  local TaskSourceIcon = actions.TaskSourceIcon
  local DurationText = actions.DurationText
  local ToggleRouteDisplay = actions.ToggleRouteDisplay
  local CaptureCharacterSnapshot = actions.CaptureCharacterSnapshot

  local MIN_WIDTH, MIN_HEIGHT = 340, 420
  local MAX_WIDTH, MAX_HEIGHT = 620, 820
  local SETTINGS_WIDTH, SETTINGS_HEIGHT = 390, 640

  local ACCENT = { 0.56, 0.74, 0.72 }
  local TEXT = { 0.93, 0.94, 0.95 }
  local MUTED = { 0.62, 0.67, 0.71 }
  local OUTCOME_COLORS = {
    good = { 0.45, 0.85, 0.45 },
    warn = { 1, 0.78, 0.3 },
    info = ACCENT,
  }

  local RenderSettings
  local CreateSettingsWindow
  local OpenSettingsWindow
  local ToggleSettingsWindow
  local rows = {}
  local routeGapRows = {}
  local routeStartGapRow
  local buildStageRows = {}
  local routeTravelRows = {}
  local routeObjectiveRows = {}
  local routeZoneRows = {}
  local routeSourceOptionRows = {}

  -- Expansion state outlives window recreation; recommendations start open.
  local sectionStates = { abandons = { expanded = true }, unmapped = { expanded = false } }

  local routeStartGapElapsed = 0

  local function SetColor(region, color)
    region:SetTextColor(color[1], color[2], color[3])
  end

  local function DisplaySteps()
    if type(read.IsTaskListMode) == "function"
      and read.IsTaskListMode() == true
      and type(read.TaskList) == "function" then
      return read.TaskList()
    end
    return read.Route()
  end

  local function DisplayTaskEdges()
    if type(read.IsTaskListMode) == "function"
      and read.IsTaskListMode() == true
      and type(read.TaskListEdges) == "function" then
      return read.TaskListEdges()
    end
    return ToDo.RouteOrdering.TaskEdges
  end

  local function CreateTaskListOrderingDropdown(parent)
    local modes = ToDo.RouteSettings.TaskListOrderingModes or {
      { id = "nearest", label = "Nearest" },
      { id = "path", label = "Path" },
      { id = "time", label = "Time to complete" },
    }
    local dropdown = CreateFrame("Frame", nil, parent, "UIDropDownMenuTemplate")
    if type(UIDropDownMenu_SetWidth) == "function" then
      UIDropDownMenu_SetWidth(dropdown, 118)
    end
    if type(UIDropDownMenu_Initialize) == "function" then
      UIDropDownMenu_Initialize(dropdown, function()
        for _, mode in ipairs(modes) do
          local modeID = mode.id
          local info = UIDropDownMenu_CreateInfo()
          info.text = mode.label
          info.value = modeID
          info.func = function()
            local changed, reason
            if type(SetTaskListOrdering) == "function" then
              changed, reason = SetTaskListOrdering(modeID)
            else
              changed, reason = false, "Ordering is unavailable."
            end
            if changed == false then SetStatus(tostring(reason)) end
          end
          info.checked = dropdown.selectedValue == modeID
          UIDropDownMenu_AddButton(info)
        end
      end)
    end
    function dropdown:SetSelection(value)
      self.selectedValue = value
      for _, mode in ipairs(modes) do
        if mode.id == value then
          self.selectedLabel = mode.label
          break
        end
      end
      if type(UIDropDownMenu_SetSelectedValue) == "function" then
        UIDropDownMenu_SetSelectedValue(self, value)
      end
      if type(UIDropDownMenu_SetText) == "function" then
        UIDropDownMenu_SetText(self, self.selectedLabel or "Nearest")
      end
    end
    dropdown:SetSelection("nearest")
    return dropdown
  end

  local BUILD_STAGE_ROW_HEIGHT = 20
  local STAGE_DONE_COLOR = { 0.45, 0.85, 0.45 }

  local function NewBuildStageRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(BUILD_STAGE_ROW_HEIGHT)
    row.check = row:CreateTexture(nil, "ARTWORK")
    row.check:SetSize(14, 14)
    row.check:SetPoint("LEFT", row, "LEFT", 22, 0)
    row.check:SetTexture("Interface\\RaidFrame\\ReadyCheck-Ready")
    row.status = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.status:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.status:SetWidth(50)
    row.status:SetJustifyH("CENTER")
    row.time = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.time:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row.time:SetJustifyH("RIGHT")
    SetColor(row.time, MUTED)
    row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.label:SetPoint("LEFT", row, "LEFT", 60, 0)
    row.label:SetPoint("RIGHT", row.time, "LEFT", -8, 0)
    row.label:SetJustifyH("LEFT")
    row.label:SetWordWrap(false)
    return row
  end

  local function BindBuildStageRow(row, stage)
    if stage.done and stage.status == "done" then
      row.check:Show()
      row.status:SetText("")
    else
      row.check:Hide()
      row.status:SetText(stage.status == "waiting" and "-" or stage.status)
      SetColor(row.status, stage.done and MUTED or ACCENT)
    end
    row.label:SetText(stage.detail and (stage.label .. " · " .. stage.detail) or stage.label)
    SetColor(row.label, stage.done and STAGE_DONE_COLOR or stage.status == "waiting" and MUTED or TEXT)
    row.time:SetText(stage.time or "")
  end

  -- Progress updates only rebind the stage texts; Render owns their layout.
  local function UpdateBuildStages()
    if not windows.frame or not windows.frame:IsShown() then return end
    local stages = ToDo.RouteProgress.StageRows()
    if not stages then return end
    for index, stage in ipairs(stages) do
      local row = buildStageRows[index]
      if not row or not row:IsShown() then return end
      BindBuildStageRow(row, stage)
    end
  end

  local function AppendVisibleTaskDetails(lines, details)
    for _, detail in ipairs(details or {}) do
      local text = tostring(detail)
      if not text:match("^Estimated activity time:")
        and not text:match("^Estimated dungeon time:") then
        lines[#lines + 1] = "   - " .. text
      end
    end
  end

  local function SaveWindowPosition()
    local db = read.Settings()
    if not (windows.frame and db) then return end
    local x, y = windows.frame:GetCenter()
    local centerX, centerY = UIParent:GetCenter()
    if Number(x) and Number(y) and Number(centerX) and Number(centerY) then
      db.window = {
        x = x - centerX, y = y - centerY,
        width = windows.frame:GetWidth(), height = windows.frame:GetHeight(),
      }
    end
  end

  local function PlaceWindow()
    local db = read.Settings()
    windows.frame:ClearAllPoints()
    local saved = db and db.window
    local width = type(saved) == "table" and Number(saved.width) and saved.width or 600
    local height = type(saved) == "table" and Number(saved.height) and saved.height or 560
    windows.frame:SetSize(math.max(MIN_WIDTH, math.min(MAX_WIDTH, width)), math.max(MIN_HEIGHT, math.min(MAX_HEIGHT, height)))
    if type(saved) == "table" and Number(saved.x) and Number(saved.y) then
      windows.frame:SetPoint("CENTER", UIParent, "CENTER", saved.x, saved.y)
    else
      windows.frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    end
  end

  local function SaveSettingsWindowPosition()
    local db = read.Settings()
    if not (windows.settingsFrame and db) then return end
    local x, y = windows.settingsFrame:GetCenter()
    local centerX, centerY = UIParent:GetCenter()
    if Number(x) and Number(y) and Number(centerX) and Number(centerY) then
      db.settingsWindow = { x = x - centerX, y = y - centerY }
    end
  end

  local function PlaceSettingsWindow()
    local db = read.Settings()
    windows.settingsFrame:ClearAllPoints()
    local saved = db and db.settingsWindow
    if type(saved) == "table" and Number(saved.x) and Number(saved.y) then
      windows.settingsFrame:SetPoint("CENTER", UIParent, "CENTER", saved.x, saved.y)
    elseif windows.frame then
      windows.settingsFrame:SetPoint("LEFT", windows.frame, "RIGHT", 12, 0)
    else
      windows.settingsFrame:SetPoint("CENTER", UIParent, "CENTER", 250, 0)
    end
  end

  local function CreateBackdrop(f)
    if type(BackdropTemplateMixin) == "table" and f.SetBackdrop then
      f:SetBackdrop({
        bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 14,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
      })
      f:SetBackdropColor(0.035, 0.045, 0.06, 0.96)
      f:SetBackdropBorderColor(0.3, 0.52, 0.52, 0.95)
    else
      f.bg = f:CreateTexture(nil, "BACKGROUND")
      f.bg:SetAllPoints()
      f.bg:SetColorTexture(0.035, 0.045, 0.06, 0.96)
      f.edge = {}
      for _, side in ipairs({ "top", "bottom", "left", "right" }) do
        local edge = f:CreateTexture(nil, "BORDER")
        edge:SetTexture("Interface\\Buttons\\WHITE8X8")
        edge:SetColorTexture(0.3, 0.52, 0.52, 0.95)
        f.edge[side] = edge
      end
      f.edge.top:SetPoint("TOPLEFT"); f.edge.top:SetPoint("TOPRIGHT"); f.edge.top:SetHeight(1)
      f.edge.bottom:SetPoint("BOTTOMLEFT"); f.edge.bottom:SetPoint("BOTTOMRIGHT"); f.edge.bottom:SetHeight(1)
      f.edge.left:SetPoint("TOPLEFT"); f.edge.left:SetPoint("BOTTOMLEFT"); f.edge.left:SetWidth(1)
      f.edge.right:SetPoint("TOPRIGHT"); f.edge.right:SetPoint("BOTTOMRIGHT"); f.edge.right:SetWidth(1)
    end
  end

  local function UpdateHeader()
    if not windows.frame then return end
    local objectiveIDs, turnInIDs, reason, partial, excluded, excludedDungeons, dungeonUnknown,
      pvpUnclassified = SelectedQuestIDs()
    windows.frame.progress:SetText(objectiveIDs
      and string.format("Quest log: %d in progress · %d ready to turn in%s", #objectiveIDs, #turnInIDs,
        (excluded > 0 and string.format(" · %d too high", excluded) or "")
          .. (excludedDungeons > 0 and string.format(" · %d dungeons excluded", excludedDungeons) or "")
          .. (dungeonUnknown > 0 and string.format(" · %d dungeon checks unavailable", dungeonUnknown) or "")
          .. (pvpUnclassified > 0 and string.format(" · %d PvP tags unavailable", pvpUnclassified) or "")
          .. (partial and " · partial" or ""))
      or reason)
  end


  local function CanIgnoreTask(step)
    if type(step) ~= "table" then return false end
    local questTask = step.kind == "availableQuest" or step.kind == "objective"
      or step.kind == "turnin" or step.kind == "bookPickup"
      or step.kind == "bookTurnIn"
    local itemID = questTask and tonumber(step.questID or step.bookQuestID)
      or step.kind == "classSkill" and tonumber(step.spellID)
    return Number(itemID) and itemID > 0 and itemID == math.floor(itemID)
  end

  local function IsFutureTask(step)
    if type(step) ~= "table" then return false end
    return step.futureUntilAccepted == true
      or step.futureTurnIn == true
      or step.futureBookTurnIn == true
      or step.nearestBlocked == true
      or (step.futureQuestStage == true and step.kind ~= "dungeonEntry")
  end

  local function IsCompletedTask(step)
    if type(step) ~= "table" then return false end
    if step.objectiveSatisfied == true or step.heldItemsCovered == true then return true end
    if step.objectiveCurrentKnown == false then return false end
    local current = tonumber(step.inventoryCurrent or step.objectiveCurrent)
    local required = tonumber(step.inventoryRequired or step.objectiveRequired)
    return required and required > 0 and current and current >= required
  end

  local function IgnoreTask(step, report)
    if not read.Settings() then
      report("Planner settings are unavailable.")
      return
    end
    if not CanIgnoreTask(step) then
      report("This task cannot be ignored.")
      return
    end
    local added, reason
    if step.kind ~= "classSkill" then
      added, reason = ToDo.AvailableQuest.AddBlacklist(
        step.questID or step.bookQuestID, step.questTitle or step.bookName)
    else
      added, reason = ToDo.AvailableQuest.AddClassSkillBlacklist(
        step.spellID, step.questTitle)
    end
    report(added and ((step.kind == "classSkill" and "Class skill" or "Quest")
      .. " blacklisted and removed from the route.") or tostring(reason))
  end

  ToDo.TaskContextMenu = ToDo.TaskContextMenu or {}
  ToDo.TaskContextMenu.Open = function(owner, step, report)
    report = type(report) == "function" and report or SetStatus
    if not CanIgnoreTask(step) then
      report("This task cannot be blacklisted.")
      return false
    end
    if type(MenuUtil) ~= "table" or type(MenuUtil.CreateContextMenu) ~= "function" then
      report("The task context menu is unavailable.")
      return false
    end
    MenuUtil.CreateContextMenu(owner, function(_, root)
      root:CreateButton(step.kind == "classSkill"
        and "Blacklist class skill" or "Blacklist quest", function()
          IgnoreTask(step, report)
        end)
      for _, alternative in ipairs(type(step.exclusiveAlternatives) == "table"
          and step.exclusiveAlternatives or {}) do
        root:CreateButton("Do instead: " .. tostring(alternative.questTitle
            or ("Quest #" .. tostring(alternative.questID))), function()
          local chosen, reason = ToDo.AvailableQuest.ChooseExclusiveQuest(alternative.questID)
          report(chosen and "Quest choice saved. Reload tasks, then build a new route."
            or tostring(reason))
        end)
      end
    end)
    return true
  end

  local function FocusTaskRow(row)
    if not Number(row.stepIndex) then return end
    local index = row.stepIndex
    local taskListMode = type(read.IsTaskListMode) == "function"
      and read.IsTaskListMode() == true
    local route = taskListMode and type(read.TaskList) == "function"
        and read.TaskList()
      or type(read.Route) == "function" and read.Route() or nil
    local current = type(route) == "table" and route[index]
    if type(row.step) == "table" and type(row.step.routeKey) == "string"
      and (type(current) ~= "table" or current.routeKey ~= row.step.routeKey) then
      index = nil
      for candidateIndex, candidate in ipairs(route or {}) do
        if type(candidate) == "table" and candidate.routeKey == row.step.routeKey then
          index = candidateIndex
          break
        end
      end
    end
    if type(route) ~= "table" or not index or not route[index] then
      SetStatus("The task list changed; refresh the task list before navigating.")
      return
    end
    local routed, message = RouteToStep(index)
    if not routed then
      SetStatus(message)
      return
    end
    SetStatus(string.format("Navigation target updated to step %d: %s. %s",
      index, tostring(row.step.questTitle or "Task"), tostring(message)))
  end

  local function PickupTaskEstimate(step)
    local totalSeconds = tonumber(step.estimatedTotalSeconds)
    local time = Number(totalSeconds) and totalSeconds >= 0
      and DurationText(totalSeconds) or nil
    local xp = tonumber(step.projectedXP)
    local xpText = Number(xp) and xp >= 0
      and (tostring(math.floor(xp + 0.5)) .. " XP") or "XP n/a"
    return (time and ("~" .. time) or "Time n/a") .. " · " .. xpText
  end

  local function RouteTaskLocation(step)
    local point = type(step.point) == "table" and step.point or nil
    local described = ToDo.RouteAnalysis.DescribeTaskLocation(step, point)
    if type(described) == "string" and described ~= ""
      and not described:find("Unknown entity · ", 1, true) then
      return described
    end
    local targetName = step.targetName or (point and point.targetName)
    local entityType = point and point.locationEntityType
      or step.locationEntityType
    if not entityType and (step.kind == "availableQuest" or step.kind == "turnin") then
      entityType = "npc"
    end
    local entityLabel = ToDo.RouteAnalysis.LocationEntityTypeLabels[
      type(entityType) == "string" and entityType:lower() or ""]
    if type(targetName) == "string" and targetName ~= "" then
      return entityLabel and (entityLabel .. " · " .. targetName) or targetName
    end
    if point then
      local location = StepLocation(step)
      if location ~= "Unknown map location" then
        return entityLabel and (entityLabel .. " · " .. location) or location
      end
    end
  end

  local function RouteTaskLabels(step)
    return ToDo.RouteOrdering.TaskLabels(step, RouteTaskLocation(step))
  end

  local function RouteTaskObjectiveLabels(step)
    return ToDo.RouteOrdering.TaskObjectiveLabels(step, RouteTaskLocation(step))
  end

  local routeMap = { pins = {}, enabled = false }

  local function DrawRouteMap()
    if ToDo.Ports.InCombat() then return end
    local mapwise = ToDo.Ports.Get("mapwise")
    local map = type(mapwise) == "table" and mapwise.Map
    local projector = type(mapwise) == "table" and mapwise.RouteUI
    local view = type(map) == "table" and map.view
    if not routeMap.enabled or not view
      or not map.canvas or not projector
      or type(projector.Projection) ~= "function" then
      for _, pin in ipairs(routeMap.pins) do pin:Hide() end
      return
    end
    if not routeMap.overlay then
      routeMap.overlay = CreateFrame("Frame", nil, view)
      routeMap.overlay:EnableMouse(false)
      routeMap.overlay:SetScript("OnUpdate", function(self, elapsed)
        self.elapsed = (self.elapsed or 0) + elapsed
        if routeMap.cache and routeMap.cache.unprojected then
          self.retryElapsed = (self.retryElapsed or 0) + elapsed
          if self.retryElapsed >= 2 then
            self.retryElapsed = 0
            routeMap.cache = nil
          end
        else
          self.retryElapsed = 0
        end
        if self.elapsed >= 0.2 then
          self.elapsed = 0
          DrawRouteMap()
        end
      end)
    elseif routeMap.overlay:GetParent() ~= view then
      routeMap.overlay:SetParent(view)
    end
    local overlay = routeMap.overlay
    overlay:ClearAllPoints()
    overlay:SetAllPoints(view)
    overlay:SetFrameLevel(view:GetFrameLevel() + 4)
    overlay:Show()
    if not map.rect then
      for _, pin in ipairs(routeMap.pins) do pin:Hide() end
      routeMap.cache = nil
      return
    end
    local width, height, scale = map.canvas:GetWidth(), map.canvas:GetHeight(), map.scale
    if not Number(width) or not Number(height) or width <= 0 or height <= 0
      or not Number(scale) or scale <= 0 then
      for _, pin in ipairs(routeMap.pins) do pin:Hide() end
      routeMap.cache = nil
      return
    end
    local cache = routeMap.cache
    local paper = mapwise.PaperAtlas and mapwise.PaperAtlas.state
    local seamless = mapwise.Seamless and mapwise.Seamless.state
    local steps = DisplaySteps()
    if cache and not routeMap.dirty then
      if #steps ~= #cache.steps then
        routeMap.dirty = true
      else
        for index, step in ipairs(steps) do
          local previous = cache.steps[index]
          local point = type(step.point) == "table" and step.point or nil
          if previous.step ~= step or previous.point ~= step.point
            or previous.satisfied ~= step.objectiveSatisfied
            or previous.x ~= (point and point.x) or previous.y ~= (point and point.y)
            or previous.c ~= (point and point.c) then
            routeMap.dirty = true
            break
          end
        end
      end
    end
    if cache and not routeMap.dirty and cache.signature == map.signature
      and cache.rect == map.rect and cache.width == width and cache.height == height
      and cache.scale == scale and cache.active == map.active and cache.paper == paper
      and cache.seamless == seamless and cache.highlight == routeMap.highlight
      and cache.projection == projector.Projection then return end
    routeMap.dirty = false
    routeMap.cache = {
      signature = map.signature, rect = map.rect, width = width, height = height,
      scale = scale, active = map.active, paper = paper, seamless = seamless,
      highlight = routeMap.highlight, projection = projector.Projection,
      steps = {},
    }
    local used, unprojected, cells = 0, 0, {}
    local rect = map.rect
    for index, step in ipairs(steps) do
      local point = type(step.point) == "table" and step.point or nil
      routeMap.cache.steps[index] = {
        step = step, point = step.point, satisfied = step.objectiveSatisfied,
        x = point and point.x, y = point and point.y, c = point and point.c,
      }
      if step.objectiveSatisfied ~= true and HasWorldPoint(step.point) then
        local x, y = projector:Projection(step.point)
        if not Number(x) or not Number(y) then unprojected = unprojected + 1 end
        if Number(x) and Number(y) and x >= rect[1] and x <= rect[3]
          and y >= rect[2] and y <= rect[4] then
          used = used + 1
          local pin = routeMap.pins[used]
          if not pin then
            pin = CreateFrame("Button", nil, overlay)
            pin:SetSize(24, 24)
            pin.bg = pin:CreateTexture(nil, "BACKGROUND")
            pin.bg:SetAllPoints()
            pin.bg:SetTexture("Interface\\Buttons\\UI-Quickslot2")
            pin.glow = pin:CreateTexture(nil, "OVERLAY")
            pin.glow:SetSize(42, 42)
            pin.glow:SetPoint("CENTER")
            pin.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
            pin.label = pin:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            pin.label:SetAllPoints()
            pin.label:SetJustifyH("CENTER")
            pin:SetScript("OnEnter", function(self)
              GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
              local title, subtitle = RouteTaskLabels(self.step)
              GameTooltip:AddLine(tostring(self.index) .. ". " .. title, 1, 1, 1, true)
              GameTooltip:AddLine(subtitle, 0.75, 0.8, 0.82, true)
              GameTooltip:Show()
            end)
            pin:SetScript("OnLeave", function() GameTooltip:Hide() end)
            routeMap.pins[used] = pin
          end
          pin.index, pin.step = index, step
          pin.label:SetText(tostring(index))
          pin.label:SetTextColor(index == routeMap.highlight and 1 or 0.93,
            index == routeMap.highlight and 0.8 or 0.94,
            index == routeMap.highlight and 0.2 or 0.95)
          pin.glow:SetShown(index == routeMap.highlight)
          local cell = math.floor(x * width * scale / 24) .. ":" .. math.floor(y * height * scale / 24)
          local count = cells[cell] or 0
          cells[cell] = count + 1
          local angle = count * 2.399963
          local radius = count == 0 and 0 or 25 * math.sqrt(count)
          local s = 1 / scale
          pin:SetScale(s)
          pin:ClearAllPoints()
          pin:SetPoint("CENTER", overlay, "TOPLEFT",
            x * width / s + radius * math.cos(angle),
            -y * height / s + radius * math.sin(angle))
          pin:Show()
        end
      end
    end
    for index = used + 1, #routeMap.pins do routeMap.pins[index]:Hide() end
    routeMap.cache.unprojected = unprojected > 0
    return unprojected
  end

  local function HighlightRouteMap(index)
    routeMap.highlight = index
    if routeMap.enabled then DrawRouteMap() end
  end

  local function ToggleRouteMap()
    if ToDo.Ports.InCombat() then
      SetStatus("Change the route map after combat.")
      return
    end
    if routeMap.enabled and WorldMapFrame and WorldMapFrame:IsShown() then
      routeMap.enabled = false
      routeMap.cache = nil
      if routeMap.overlay then routeMap.overlay:Hide() end
      SetStatus("Route map overlay disabled.")
      return
    end
    local mapwise = ToDo.Ports.Get("mapwise")
    if type(mapwise) ~= "table" or type(mapwise.RouteUI) ~= "table"
      or type(mapwise.RouteUI.Projection) ~= "function" then
      SetStatus("Route map requires MapWise with route projection support.")
      return
    end
    if not WorldMapFrame or not WorldMapFrame:IsShown() then
      if type(ToggleWorldMap) ~= "function" then
        SetStatus("The world map is unavailable.")
        return
      end
      local opened, openError = pcall(ToggleWorldMap)
      if not opened then
        SetStatus("The world map could not be opened: " .. tostring(openError))
        return
      end
      if not WorldMapFrame or not WorldMapFrame:IsShown() then
        SetStatus("The world map could not be opened.")
        return
      end
    end
    if not mapwise.Map or not mapwise.Map.view then
      SetStatus("MapWise's map view is not ready; open the world map and try again.")
      return
    end
    routeMap.enabled = true
    routeMap.cache = nil
    local missing = 0
    for _, step in ipairs(DisplaySteps()) do
      if step.objectiveSatisfied ~= true and not HasWorldPoint(step.point) then
        missing = missing + 1
      end
    end
    local unprojected = DrawRouteMap()
    local message = "Route map enabled."
    if missing > 0 then
      message = message .. string.format(" %d tasks have no world location.", missing)
    end
    if unprojected == nil then
      message = message .. " Map coordinates are not ready yet."
    elseif unprojected > 0 then
      message = message .. string.format(" %d locations cannot be projected on this map.", unprojected)
    end
    SetStatus(message)
  end

  local function IsCurrentQuestTask(step, membership)
    if type(step) ~= "table" or step.kind == "availableQuest" then return false end
    local questID = ToDo.QuestOpening.QuestIDForStep(step)
    if not questID then return false end
    if membership[questID] == nil then
      membership[questID] = ToDo.QuestOpening.IsCurrentQuest(questID) == true
    end
    return membership[questID]
  end

  local function RouteTaskEstimate(step)
    if step.kind == "availableQuest" then return PickupTaskEstimate(step) end
    local totalSeconds = tonumber(step.estimatedTotalSeconds)
    if not Number(totalSeconds) or totalSeconds < 0 then
      local taskSeconds = tonumber(step.estimatedTaskSeconds)
      local travelSeconds = tonumber(step.estimatedTravelSeconds)
      if Number(taskSeconds) and taskSeconds >= 0
        or Number(travelSeconds) and travelSeconds >= 0 then
        totalSeconds = (Number(taskSeconds) and taskSeconds >= 0 and taskSeconds or 0)
          + (Number(travelSeconds) and travelSeconds >= 0 and travelSeconds or 0)
      else
        totalSeconds = nil
      end
    end
    local duration = Number(totalSeconds) and totalSeconds >= 0
      and DurationText(totalSeconds) or nil
    local estimate = duration and ("~" .. duration) or "Time n/a"
    local xp = tonumber(step.projectedXP)
    if Number(xp) and xp >= 0 then
      estimate = estimate .. " · " .. tostring(math.floor(xp + 0.5)) .. " XP"
    end
    return estimate
  end

  local function NewObjectiveCard(parent)
    local card = CreateFrame("Frame", nil, parent)
    card:SetHeight(24)
    card.bg = card:CreateTexture(nil, "BACKGROUND")
    card.bg:SetAllPoints()
    card.bg:SetColorTexture(0.06, 0.08, 0.1, 0.8)
    card.stripe = card:CreateTexture(nil, "ARTWORK")
    card.stripe:SetPoint("TOPLEFT", card, "TOPLEFT")
    card.stripe:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT")
    card.stripe:SetWidth(2)
    card.icon = card:CreateTexture(nil, "ARTWORK")
    card.icon:SetSize(16, 16)
    card.icon:SetPoint("LEFT", card, "LEFT", 6, 0)
    card.detail = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.detail:SetPoint("RIGHT", card, "RIGHT", -7, 0)
    card.detail:SetJustifyH("RIGHT")
    card.detail:SetWordWrap(false)
    SetColor(card.detail, MUTED)
    card.title = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.title:SetPoint("LEFT", card.icon, "RIGHT", 5, 0)
    card.title:SetPoint("RIGHT", card.detail, "LEFT", -6, 0)
    card.title:SetJustifyH("LEFT")
    card.title:SetWordWrap(false)
    return card
  end

  local function NewTaskRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row.taskRow = true
    row:EnableMouse(true)
    row:SetHeight(58)
    row:SetScript("OnMouseUp", function(self, button)
      if button == "RightButton" then
        ToDo.TaskContextMenu.Open(self, self.step)
      elseif button == "LeftButton" then
        FocusTaskRow(self)
      end
    end)
    row:SetScript("OnEnter", function(self)
      self.hover:Show()
      HighlightRouteMap(self.stepIndex)
      ToDo.QuestOpening.ShowStepTooltip(self, self.step)
    end)
    row:SetScript("OnLeave", function(self)
      self.hover:Hide()
      HighlightRouteMap(nil)
      GameTooltip:Hide()
    end)
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()
    row.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
    row.hover = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    row.hover:SetAllPoints()
    row.hover:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.07)
    row.hover:Hide()
    row.activeMarker = row:CreateTexture(nil, "ARTWORK")
    row.activeMarker:SetTexture("Interface\\Buttons\\WHITE8X8")
    row.activeMarker:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -1)
    row.activeMarker:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 1)
    row.activeMarker:SetWidth(2)
    row.activeMarker:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.95)
    row.activeMarker:Hide()
    row.category = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.category:SetJustifyH("LEFT")
    row.kindIcon = row:CreateTexture(nil, "ARTWORK")
    row.kindIcon:SetSize(14, 14)
    row.title = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.title:SetJustifyH("LEFT")
    row.title:SetWordWrap(true)
    row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.detail:SetJustifyH("LEFT")
    row.detail:SetWordWrap(true)
    row.detail:SetJustifyV("TOP")
    row.questButton = CreateFrame("Button", nil, row)
    row.questButton:SetSize(18, 18)
    row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -5)
    row.questButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row.questButton.icon = row.questButton:CreateTexture(nil, "ARTWORK")
    row.questButton.icon:SetAllPoints()
    row.questButton.icon:SetTexture("Interface\\QuestFrame\\UI-QuestLog-BookIcon")
    row.questButton:SetScript("OnClick", function(self, button)
      local step = self:GetParent().step
      if button == "RightButton" then
        ToDo.TaskContextMenu.Open(self, step)
        return
      end
      local questID = ToDo.QuestOpening.QuestIDForStep(step)
      if not questID then
        SetStatus("This task has no related quest.")
        return
      end
      local opened, reason = ToDo.QuestOpening.Open(questID)
      if not opened then
        SetStatus(reason)
        return
      end
      local title = type(step.questTitle) == "string" and step.questTitle ~= ""
        and step.questTitle or ("Quest #" .. tostring(questID))
      SetStatus("Opened " .. title .. " in the quest log.")
    end)
    row.questButton:SetScript("OnEnter", function(self)
      local step = self:GetParent().step
      local questID = ToDo.QuestOpening.QuestIDForStep(step)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Open related quest", 1, 1, 1)
      if questID then
        GameTooltip:AddLine("Quest #" .. tostring(questID), 0.75, 0.8, 0.82, true)
      else
        GameTooltip:AddLine("No quest is associated with this task.", 0.75, 0.8, 0.82, true)
      end
      GameTooltip:Show()
    end)
    row.questButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.questButton:Hide()
    row.estimate = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.estimate:SetJustifyH("RIGHT")
    row.estimate:Hide()
    return row
  end

  local function NewRouteGapRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()
    row.bg:SetColorTexture(0.045, 0.06, 0.08, 0.55)
    row.useHearthstone = CreateFrame("Button", nil, row, "SecureActionButtonTemplate")
    row.useHearthstone:SetSize(104, 18)
    row.useHearthstone:SetPoint("RIGHT", row, "RIGHT", -8, -1)
    row.useHearthstone:RegisterForClicks("LeftButtonUp")
    if not ToDo.Ports.InCombat() then
      row.useHearthstone:SetAttribute("type", "item")
      row.useHearthstone:SetAttribute("item", "item:6948")
      row.useHearthstone.hearthstoneAction = true
    end
    row.useHearthstone.bg = row.useHearthstone:CreateTexture(nil, "BACKGROUND")
    row.useHearthstone.bg:SetAllPoints()
    row.useHearthstone.bg:SetColorTexture(0.12, 0.18, 0.24, 0.95)
    row.useHearthstone.label = row.useHearthstone:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    row.useHearthstone.label:SetAllPoints()
    row.useHearthstone.label:SetJustifyH("CENTER")
    row.useHearthstone.label:SetText("Use Hearthstone")
    row.useHearthstone:SetScript("PostClick", function()
      SetStatus("Hearthstone used. The route will update after the cast succeeds.")
    end)
    row.useHearthstone:Hide()
    row.label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.label:SetPoint("TOPLEFT", row, "TOPLEFT", 12, -3)
    row.label:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row.label:SetJustifyH("LEFT")
    row.label:SetWordWrap(true)
    SetColor(row.label, MUTED)
    return row
  end

  local function NewZoneHeaderRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(18)
    row.label = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.label:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.label:SetPoint("RIGHT", row, "RIGHT", -4, 0)
    row.label:SetJustifyH("LEFT")
    SetColor(row.label, ACCENT)
    row.line = row:CreateTexture(nil, "BACKGROUND")
    row.line:SetHeight(1)
    row.line:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
    row.line:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
    row.line:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.45)
    return row
  end

  local SOURCE_CARD_HEIGHT, SOURCE_CARD_GAP, SOURCE_CARD_INDENT = 22, 2, 47

  local function NavigateToSourceCard(card)
    local entry = card.entry
    if type(entry) ~= "table" or not entry.point then
      SetStatus(type(entry) == "table" and entry.title == "Bank"
        and "The bank has no saved location; visit any banker."
        or "This item source has no location.")
      return
    end
    local routed, message = RouteToStep(card:GetParent().stepIndex, entry.point, entry.title)
    if not routed then
      SetStatus(message)
      return
    end
    SetStatus("Navigation target updated to " .. entry.title .. ". " .. tostring(message))
  end

  local function NewSourceOptionCard(parent)
    local card = CreateFrame("Button", nil, parent)
    card:SetHeight(SOURCE_CARD_HEIGHT)
    card:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    card:SetScript("OnClick", function(self, button)
      if button == "RightButton" then
        ToDo.TaskContextMenu.Open(self, self:GetParent().step)
      else
        NavigateToSourceCard(self)
      end
    end)
    card:SetScript("OnEnter", function(self)
      self.hover:Show()
      local entry = self.entry or {}
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine(entry.title or "Item source", 1, 1, 1)
      if entry.detail and entry.detail ~= "" then
        GameTooltip:AddLine(entry.detail, 0.75, 0.8, 0.82, true)
      end
      if entry.point then
        GameTooltip:AddLine(StepLocation({ point = entry.point }),
          ACCENT[1], ACCENT[2], ACCENT[3], true)
        GameTooltip:AddLine("Click to navigate here instead of the planned source.",
          0.75, 0.8, 0.82, true)
      end
      GameTooltip:Show()
    end)
    card:SetScript("OnLeave", function(self)
      self.hover:Hide()
      GameTooltip:Hide()
    end)
    card.bg = card:CreateTexture(nil, "BACKGROUND")
    card.bg:SetAllPoints()
    card.hover = card:CreateTexture(nil, "BACKGROUND", nil, 1)
    card.hover:SetAllPoints()
    card.hover:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
    card.hover:Hide()
    card.stripe = card:CreateTexture(nil, "ARTWORK")
    card.stripe:SetPoint("TOPLEFT", card, "TOPLEFT", 0, 0)
    card.stripe:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 0, 0)
    card.stripe:SetWidth(2)
    card.icon = card:CreateTexture(nil, "ARTWORK")
    card.icon:SetSize(14, 14)
    card.icon:SetPoint("LEFT", card, "LEFT", 7, 0)
    card.badge = card:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    card.badge:SetPoint("LEFT", card.icon, "RIGHT", 5, 0)
    card.badge:SetJustifyH("LEFT")
    card.detail = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.detail:SetPoint("RIGHT", card, "RIGHT", -7, 0)
    card.detail:SetJustifyH("RIGHT")
    card.detail:SetWordWrap(false)
    SetColor(card.detail, MUTED)
    card.title = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    card.title:SetPoint("LEFT", card.badge, "RIGHT", 5, 0)
    card.title:SetPoint("RIGHT", card.detail, "LEFT", -6, 0)
    card.title:SetJustifyH("LEFT")
    card.title:SetWordWrap(false)
    return card
  end

  -- Holds one mini card per item source option under its task row.
  local function NewSourceOptionRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row.cards = {}
    return row
  end

  local function NewObjectiveRow(parent)
    local row = CreateFrame("Button", nil, parent)
    row.objectiveRow = true
    row:SetHeight(24)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", function(self, button)
      if button == "RightButton" then
        ToDo.TaskContextMenu.Open(self, self.step)
      else
        FocusTaskRow(self)
      end
    end)
    row:SetScript("OnEnter", function(self)
      HighlightRouteMap(self.stepIndex)
      ToDo.QuestOpening.ShowStepTooltip(self, self.step)
    end)
    row:SetScript("OnLeave", function()
      HighlightRouteMap(nil)
      GameTooltip:Hide()
    end)
    row.card = NewObjectiveCard(row)
    return row
  end

  local function NewTravelTaskRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(38)
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()
    row.bg:SetColorTexture(0.06, 0.1, 0.14, 0.78)
    row.kindIcon = row:CreateTexture(nil, "ARTWORK")
    row.kindIcon:SetSize(14, 14)
    row.kindIcon:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -6)
    row.category = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.category:SetPoint("TOPLEFT", row.kindIcon, "TOPRIGHT", 5, -1)
    row.category:SetText("TRAVEL")
    SetColor(row.category, ACCENT)
    row.navButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.navButton:SetSize(42, 18)
    row.navButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -3)
    row.navButton:SetText("Nav")
    row.navButton:SetScript("OnClick", function(self)
      local travelRow = self:GetParent()
      local leg = travelRow.leg
      if type(leg) ~= "table" or type(leg.a) ~= "table" then
        SetStatus("This travel instruction has no usable boarding point.")
        return
      end
      local title = ToDo.RouteOrdering.TravelLegLabel(leg)
      local routed, message = RouteToStep(travelRow.stepIndex, leg.a, title)
      if not routed then
        SetStatus(message)
        return
      end
      SetStatus("Navigation target updated to " .. title .. ". " .. tostring(message))
    end)
    row.navButton:SetScript("OnEnter", function(self)
      local travelRow = self:GetParent()
      local leg = travelRow.leg
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      local boardingText = leg and leg.k == "boat" and "boat dock"
        or leg and leg.k == "zeppelin" and "zeppelin dock"
        or leg and leg.k == "tram" and "tram station"
        or leg and leg.k == "dungeonEntry" and "dungeon entrance"
        or "boarding flight master"
      GameTooltip:AddLine("Navigate to the " .. boardingText, 1, 1, 1)
      if type(leg) == "table" and type(leg.a) == "table" then
        GameTooltip:AddLine(StepLocation({ point = leg.a }), ACCENT[1], ACCENT[2], ACCENT[3], true)
      end
      GameTooltip:AddLine("Updates the enabled route displays to this location.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    row.navButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.title = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.title:SetPoint("LEFT", row.category, "RIGHT", 6, 0)
    row.title:SetPoint("RIGHT", row.navButton, "LEFT", -4, 0)
    row.title:SetHeight(14)
    row.title:SetJustifyH("LEFT")
    row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.detail:SetPoint("TOPLEFT", row.category, "BOTTOMLEFT", 0, -2)
    row.detail:SetPoint("RIGHT", row.navButton, "LEFT", -4, 0)
    row.detail:SetHeight(14)
    row.detail:SetJustifyH("LEFT")
    SetColor(row.detail, MUTED)
    return row
  end


  RenderSettings = function()
    local db = read.Settings()
    local routeSteps = read.Route()
    if not windows.settingsFrame then return end
    if windows.settingsFrame.routeButton then
      windows.settingsFrame.routeButton:SetText(windows.frame.buildingRoute
        and (windows.frame.routeBuildCancelRequested and "Stopping..."
          or windows.frame.routeBuildPauseRequested and "Pausing..."
          or windows.frame.routeBuildPaused and "Resume" or "Pause")
        or type(routeSteps) == "table" and routeSteps.goalSearch
          and "Rebuild route" or "Build route")
      if windows.frame.buildingRoute and (windows.frame.routeBuildPauseRequested
        or windows.frame.routeBuildCancelRequested) then
        windows.settingsFrame.routeButton:Disable()
      else
        windows.settingsFrame.routeButton:Enable()
      end
    end
    for id, toggle in pairs(windows.settingsFrame.routeDisplayToggles or {}) do
      toggle:SetChecked(db and db.routeDisplays and db.routeDisplays[id] == true)
      toggle:Enable()
    end
    for id, toggle in pairs(windows.settingsFrame.nearestVisibilityToggles or {}) do
      toggle:SetChecked(db and db[id] == true)
      toggle:Enable()
    end
    windows.settingsFrame.autoOpenToggle:SetChecked(db and db.openOnLogin == true)
    windows.settingsFrame.autoRebuildToggle:SetChecked(ToDo.RouteAutoRebuild.IsEnabled())
    windows.settingsFrame.autoLoadCatalogsToggle:SetChecked(db and db.autoLoadCatalogs == true)
    windows.settingsFrame.autoOpenToggle:Enable()
    windows.settingsFrame.autoLoadCatalogsToggle:Enable()
    if not windows.settingsFrame.searchMinutesInput:HasFocus() then
      windows.settingsFrame.searchMinutesInput:SetText(tostring(
        ToDo.RouteSettings.NormalizeGoalSearchMinutes(db and db.goalSearchMinutes)))
    end
    if not windows.settingsFrame.areaSweepInput:HasFocus() then
      windows.settingsFrame.areaSweepInput:SetText(tostring(db and db.areaSweepYards
        or ToDo.GoalPlanner.DEFAULT_AREA_SWEEP_YARDS))
    end
    if not windows.settingsFrame.dangerRadiusInput:HasFocus() then
      windows.settingsFrame.dangerRadiusInput:SetText(tostring(
        ToDo.RouteSettings.NormalizeDangerRadiusYards(db and db.dangerRadiusYards)))
    end

    local sourceWidth = math.max(160, windows.settingsFrame:GetWidth() - 52)
    windows.settingsFrame.fakeWoWStateHeading:ClearAllPoints()
    windows.settingsFrame.fakeWoWStateHeading:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -242)
    windows.settingsFrame.fakeWoWStateHeading:SetText("FAKEWOW TEST STATE")
    windows.settingsFrame.fakeWoWStateDescription:ClearAllPoints()
    windows.settingsFrame.fakeWoWStateDescription:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -262)
    windows.settingsFrame.fakeWoWStateDescription:SetWidth(sourceWidth)
    windows.settingsFrame.fakeWoWStateDescription:SetHeight(54)
    windows.settingsFrame.fakeWoWStateDescription:SetText(
      "Exports character state and XP, not planner settings, so the same start can be tested with different settings. Character name, realm, and GUID are excluded. Copy to offline/states.json or paste into the web simulator (lua offline\\fakewow_web.lua).")
    windows.settingsFrame.fakeWoWStateButton:ClearAllPoints()
    windows.settingsFrame.fakeWoWStateButton:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -321)
    windows.settingsFrame.fakeWoWStateButton:SetSize(sourceWidth, 24)
    windows.settingsFrame.fakeWoWStateButton:Enable()
    windows.settingsFrame.fakeWoWStateEditBox:ClearAllPoints()
    windows.settingsFrame.fakeWoWStateEditBox:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -350)
    windows.settingsFrame.fakeWoWStateEditBox:SetSize(sourceWidth, 104)

    windows.settingsFrame.sourceHeading:Hide()
    windows.settingsFrame.sourceScroll:Hide()
  end

  ToDo.AvailableQuest.UpdateDiagnosticsWindow = function(text)
    local sourceTaskCountDetails = read.SourceDetails()
    local sourceTaskCountWarnings = read.SourceWarnings()
    local sourceTaskCountRefreshRunning = read.IsSourceRefreshRunning()
    local window = ToDo.AvailableQuest.diagnosticsWindow
    if not window or not window:IsShown() then return end
    if not text then
      if sourceTaskCountRefreshRunning and ToDo.AvailableQuest.diagnosticsRequested then
        text = "Collecting available quest diagnostics..."
      else
        local details = sourceTaskCountDetails.availableQuests
        if not details or not details.diagnostics then
          if window.lastText then return end
        end
        text = ToDo.AvailableQuest.FormatDiagnostics(details,
          sourceTaskCountWarnings.availableQuests or sourceTaskCountWarnings.all)
      end
    end
    if window.lastText == text then return end
    window.lastText = text
    window.editBox:SetText(text)
    local width = math.max(200, window.scroll:GetWidth() - 12)
    window.content:SetWidth(width)
    window.editBox:SetWidth(width)
    local estimatedLines = 0
    local charsPerLine = math.max(40, math.floor(width / 7))
    for line in text:gmatch("[^\n]+") do
      estimatedLines = estimatedLines + math.max(1, math.ceil(#line / charsPerLine))
    end
    local measuredHeight = window.editBox.GetStringHeight and window.editBox:GetStringHeight() or 0
    local textHeight = math.max(estimatedLines * 16,
      Number(measuredHeight) and measuredHeight or 0)
    window.editBox:SetHeight(math.max(window.scroll:GetHeight(),
      textHeight + 16))
    window.content:SetHeight(window.editBox:GetHeight())
    if window.scroll.UpdateScrollChildRect then window.scroll:UpdateScrollChildRect() end
  end

  ToDo.AvailableQuest.OpenDiagnostics = function(initialText)
    local window = ToDo.AvailableQuest.diagnosticsWindow
    if not window then
      local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
      window = CreateFrame("Frame", "ToDoTrackerAvailableQuestDiagnostics", UIParent, template)
      window:SetSize(720, 520)
      window:SetPoint("CENTER")
      window:SetFrameStrata("DIALOG")
      window:SetClampedToScreen(true)
      window:SetMovable(true)
      window:EnableMouse(true)
      CreateBackdrop(window)
      window.header = CreateFrame("Frame", nil, window)
      window.header:SetPoint("TOPLEFT", window, "TOPLEFT", 8, -8)
      window.header:SetPoint("TOPRIGHT", window, "TOPRIGHT", -8, -8)
      window.header:SetHeight(38)
      window.header:EnableMouse(true)
      window.header:RegisterForDrag("LeftButton")
      window.header:SetScript("OnDragStart", function() window:StartMoving() end)
      window.header:SetScript("OnDragStop", function() window:StopMovingOrSizing() end)
      window.header.bg = window.header:CreateTexture(nil, "BACKGROUND")
      window.header.bg:SetAllPoints()
      window.header.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
      window.title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
      window.title:SetPoint("LEFT", window.header, "LEFT", 12, 0)
      window.title:SetText("Available Quest Diagnostics")
      SetColor(window.title, ACCENT)
      window.close = CreateFrame("Button", nil, window, "UIPanelCloseButton")
      window.close:SetPoint("TOPRIGHT", window, "TOPRIGHT", -3, -3)
      window.help = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      window.help:SetPoint("TOPLEFT", window, "TOPLEFT", 14, -52)
      window.help:SetText("Select All, then press Ctrl+C to copy the log.")
      SetColor(window.help, MUTED)
      window.selectAll = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
      window.selectAll:SetSize(88, 22)
      window.selectAll:SetPoint("TOPRIGHT", window, "TOPRIGHT", -14, -48)
      window.selectAll:SetText("Select All")
      window.scroll = CreateFrame("ScrollFrame", nil, window, "UIPanelScrollFrameTemplate")
      window.scroll:SetPoint("TOPLEFT", window, "TOPLEFT", 12, -78)
      window.scroll:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -30, 12)
      window.content = CreateFrame("Frame", nil, window.scroll)
      window.content:SetSize(640, 400)
      window.scroll:SetScrollChild(window.content)
      window.editBox = CreateFrame("EditBox", nil, window.content)
      window.editBox:SetMultiLine(true)
      window.editBox:SetAutoFocus(false)
      window.editBox:SetFontObject(ChatFontNormal)
      window.editBox:SetMaxLetters(0)
      window.editBox:SetJustifyH("LEFT")
      window.editBox:SetJustifyV("TOP")
      window.editBox:SetTextInsets(6, 6, 6, 6)
      window.editBox:SetPoint("TOPLEFT", window.content, "TOPLEFT", 0, 0)
      window.editBox:SetScript("OnEscapePressed", function(editBox) editBox:ClearFocus() end)
      window.editBox:SetScript("OnTextChanged", function(editBox, userInput)
        if userInput then
          editBox:SetText(window.lastText)
          editBox:HighlightText()
        end
      end)
      window.editBox:SetScript("OnEditFocusGained", function(editBox) editBox:HighlightText() end)
      window.editBox:SetScript("OnMouseUp", function(editBox) editBox:HighlightText() end)
      window.selectAll:SetScript("OnClick", function()
        window.editBox:SetFocus()
        window.editBox:HighlightText()
      end)
      ToDo.AvailableQuest.diagnosticsWindow = window
    end
    window:Show()
    window:Raise()
    ToDo.AvailableQuest.UpdateDiagnosticsWindow(initialText)
  end

  -- Long routes have hundreds of rows. Render lays every item out with cached
  -- or estimated heights; widgets are filled only in the ten-row viewport.
  local ROUTE_MAX_RENDERED_ITEMS = 30
  local routeLayout = { items = {} }
  local measuredRouteItemHeights = {}
  local LayoutVisibleRouteItems

  local function FindRouteTask(nextMatch)
    local query = windows.frame.findInput:GetText():lower()
    if not query:match("%S") then
      windows.frame.findResult:SetText("")
      windows.frame.findIndex = nil
      LayoutVisibleRouteItems()
      return
    end
    local matches = {}
    for _, item in ipairs(routeLayout.items) do
      if item.kind == "task" then
        local title, subtitle = RouteTaskLabels(item.step)
        if (title .. " " .. subtitle):lower():find(query, 1, true) then
          matches[#matches + 1] = item
        end
      end
    end
    if #matches == 0 then
      windows.frame.findIndex = nil
      windows.frame.findResult:SetText("No matches")
      LayoutVisibleRouteItems()
      return
    end
    local selected = 1
    if nextMatch and windows.frame.findIndex then
      for i, item in ipairs(matches) do
        if item.index == windows.frame.findIndex then
          selected = i % #matches + 1
          break
        end
      end
    end
    local item = matches[selected]
    windows.frame.findIndex = item.index
    windows.frame.findResult:SetText(selected .. "/" .. #matches)
    local scroll = windows.frame.scroll
    local maximum = math.max(0, windows.frame.content:GetHeight() - scroll:GetHeight())
    scroll:SetVerticalScroll(math.min(item.y, maximum))
    LayoutVisibleRouteItems()
  end

  local function AcquireRow(pool, used, create)
    local row = pool[used]
    if not row then
      row = create(windows.frame.content)
      pool[used] = row
    end
    return row
  end

  local function FillTravelRow(item, y, used)
    local layout = routeLayout
    local displayStep = item.displayStep
    local travel = displayStep.leg
    used.travel = used.travel + 1
    local travelRow = AcquireRow(routeTravelRows, used.travel, NewTravelTaskRow)
    local isBoat = travel.k == "boat" or travel.k == "zeppelin"
    travelRow.stepIndex = displayStep.stepIndex
    travelRow.leg = travel
    local isDungeon = travel.k == "dungeonEntry" or travel.k == "dungeonExit"
    travelRow.kindIcon:SetTexture(isDungeon and "Interface\\Icons\\Achievement_Dungeon_ClassicDungeonMaster"
      or isBoat and "Interface\\Icons\\INV_Misc_Boat_01"
      or "Interface\\MINIMAP\\TRACKING\\FlightMaster")
    travelRow.navButton:SetEnabled(travel.k ~= "dungeonExit")
    travelRow:ClearAllPoints()
    travelRow:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
    travelRow:SetSize(layout.width, 38)
    SetColor(travelRow.category, ACCENT)
    travelRow.title:SetText(ToDo.RouteOrdering.TravelLegLabel(travel))
    local travelDetails = {}
    local travelDuration = DurationText(Number(travel.ride) and travel.ride or travel.s)
    if travelDuration then travelDetails[#travelDetails + 1] = "~" .. travelDuration end
    if Number(travel.wait) and travel.wait > 0 then
      local waitDuration = DurationText(travel.wait)
      if waitDuration then travelDetails[#travelDetails + 1] = "wait " .. waitDuration end
    end
    travelRow.detail:SetText(table.concat(travelDetails, " · "))
    travelRow:Show()
    return 38
  end

  local function FillTaskRow(item, y, used)
    local layout = routeLayout
    local step, index, width = item.step, item.index, layout.width
    used.task = used.task + 1
    local row = AcquireRow(rows, used.task, NewTaskRow)
    row.step = step
    row.stepIndex = index
    local taskListMode = type(read.IsTaskListMode) == "function"
      and read.IsTaskListMode() == true
    local future = taskListMode and IsFutureTask(step)
    local complete = taskListMode and IsCompletedTask(step)
    row.taskDisabled = future or complete
    row:SetScript("OnMouseUp", function(self, button)
      if self.taskDisabled then
        SetStatus(IsFutureTask(self.step)
          and "This task is not available yet; complete its prerequisite first."
          or "This task is already complete.")
        return
      end
      if button == "RightButton" then
        ToDo.TaskContextMenu.Open(self, self.step)
      elseif button == "LeftButton" then
        FocusTaskRow(self)
      end
    end)
    local questButtonVisible =
      IsCurrentQuestTask(step, layout.currentQuestMembership)
    row.questButton:SetEnabled(not future and not complete)
    if questButtonVisible then
      row.questButton:ClearAllPoints()
      row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -5)
      row.questButton:Show()
    else
      row.questButton:Hide()
    end
    local actionButtonTextOffset = questButtonVisible and -32 or -8
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
    local active = index == layout.activeStepIndex
    row.activeMarker:SetShown(active)
    row.title:ClearAllPoints()
    local rowHeight = 32
    row.category:Hide()
    row.kindIcon:Hide()
    row.estimate:ClearAllPoints()
    row.estimate:SetPoint("RIGHT", row, "RIGHT", actionButtonTextOffset, 0)
    row.estimate:SetHeight(18)
    row.estimate:SetText(RouteTaskEstimate(step))
    SetColor(row.estimate, MUTED)
    row.estimate:Show()
    row.title:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -5)
    row.title:SetPoint("RIGHT", row.estimate, "LEFT", -8, 0)
    row.title:SetWordWrap(false)
    row.title:SetHeight(18)
    local title = RouteTaskLabels(step)
    local completionLabel = complete
      and "|TInterface\\RaidFrame\\ReadyCheck-Ready:14|t " .. title .. " (Complete)"
      or title
    row.title:SetText(tostring(index) .. ". " .. completionLabel)
    SetColor(row.title, future and MUTED
      or complete and OUTCOME_COLORS.good
      or (active or windows.frame.findIndex == index) and ACCENT or TEXT)
    row.detail:Hide()
    row:SetSize(width, rowHeight)
    local emphasized = active or windows.frame.findIndex == index
    row.bg:SetColorTexture(future and 0.05 or complete and 0.06 or emphasized and 0.09 or 0.07,
      future and 0.07 or complete and 0.14 or emphasized and 0.15 or 0.09,
      future and 0.09 or complete and 0.08 or emphasized and 0.17 or 0.12,
      future and 0.5 or emphasized and 0.9 or 0.72)
    row:Show()
    return rowHeight
  end

  local function FillObjectiveRow(item, y, used)
    local layout = routeLayout
    local step, index = item.step, item.index
    used.objective = used.objective + 1
    local row = AcquireRow(routeObjectiveRows, used.objective, NewObjectiveRow)
    row.step = step
    row.stepIndex = index
    local taskListMode = type(read.IsTaskListMode) == "function"
      and read.IsTaskListMode() == true
    local future = taskListMode and IsFutureTask(step)
    local complete = taskListMode and IsCompletedTask(step)
    row:SetEnabled(not future and not complete)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
    row:SetSize(layout.width, 24)
    local active = index == layout.activeStepIndex
    local objectiveTitle, objectiveDetail = RouteTaskObjectiveLabels(step)
    if complete then
      objectiveTitle = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14|t "
        .. objectiveTitle .. " (Complete)"
    end
    local card = row.card
    card:ClearAllPoints()
    card:SetPoint("TOPLEFT", row, "TOPLEFT", 29, 0)
    card:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    card.icon:SetTexture(TaskSourceIcon(step)
      or "Interface\\Icons\\INV_Misc_QuestionMark")
    card.title:SetText(objectiveTitle)
    card.detail:SetText(objectiveDetail)
    SetColor(card.title, future and MUTED or complete and OUTCOME_COLORS.good or TEXT)
    SetColor(card.detail, MUTED)
    card.bg:SetColorTexture(future and 0.05 or complete and 0.06 or active and 0.08 or 0.06,
      future and 0.07 or complete and 0.14 or active and 0.13 or 0.08,
      future and 0.09 or complete and 0.08 or active and 0.15 or 0.1,
      future and 0.5 or 0.8)
    card.stripe:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3],
      complete and 0.8 or active and 0.8 or 0.35)
    row:Show()
    return 24
  end

  local function FillFollowUpRow(item, y, used)
    local layout = routeLayout
    local unmapped = item.item or {}
    local followUp = {}
    for key, value in pairs(type(unmapped.task) == "table" and unmapped.task or {}) do
      followUp[key] = value
    end
    followUp.unmappedReason = unmapped.reason
    followUp.unmappedSource = unmapped.source
    followUp.unmappedTitle = unmapped.title
    used.followUp = used.followUp + 1
    local followUpRow = AcquireRow(windows.frame.dungeonFollowUpRows,
      used.followUp, NewTaskRow)
    followUpRow.step = followUp
    followUpRow.stepIndex = nil
    followUpRow.estimate:Hide()
    local questButtonVisible =
      IsCurrentQuestTask(followUp, layout.currentQuestMembership)
    followUpRow.questButton:SetEnabled(true)
    followUpRow.questButton:ClearAllPoints()
    if questButtonVisible then
      followUpRow.questButton:SetPoint("TOPRIGHT", followUpRow, "TOPRIGHT", -6, -5)
      followUpRow.questButton:Show()
    else
      followUpRow.questButton:Hide()
    end
    followUpRow:ClearAllPoints()
    followUpRow:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -y)
    local followUpWidth = math.max(160, layout.width - 8)
    followUpRow:SetWidth(followUpWidth)
    local rightOffset = questButtonVisible and -32 or -8
    followUpRow.kindIcon:ClearAllPoints()
    followUpRow.kindIcon:SetPoint("LEFT", followUpRow, "LEFT", 8, 0)
    followUpRow.kindIcon:SetTexture(TaskSourceIcon(followUp)
      or "Interface\\Icons\\INV_Misc_QuestionMark")
    followUpRow.kindIcon:Show()
    followUpRow.category:Hide()
    followUpRow.title:ClearAllPoints()
    followUpRow.title:SetPoint("TOPLEFT", followUpRow, "TOPLEFT", 29, -6)
    followUpRow.title:SetPoint("RIGHT", followUpRow, "RIGHT", rightOffset, 0)
    followUpRow.title:SetWordWrap(false)
    followUpRow.title:SetHeight(18)
    local followUpTitle, followUpSubtitle = RouteTaskLabels(followUp)
    followUpRow.title:SetText(followUpTitle)
    SetColor(followUpRow.title, TEXT)
    local titleHeight = math.max(18, Number(followUpRow.title:GetStringHeight())
      and followUpRow.title:GetStringHeight() or 0)
    followUpRow.title:Show()
    followUpRow.detail:ClearAllPoints()
    followUpRow.detail:SetPoint("TOPLEFT", followUpRow.title, "BOTTOMLEFT", 0, -3)
    followUpRow.detail:SetPoint("RIGHT", followUpRow, "RIGHT", -8, 0)
    SetColor(followUpRow.detail, MUTED)
    local detailLines = {}
    detailLines[#detailLines + 1] = followUpSubtitle
    detailLines[#detailLines + 1] = "Why: " .. tostring(unmapped.reason or "No location was resolved.")
    followUpRow.detail:SetHeight(math.max(14, #detailLines * 14))
    followUpRow.detail:SetText(table.concat(detailLines, "\n"))
    local detailHeight = math.max(14, Number(followUpRow.detail:GetStringHeight())
      and followUpRow.detail:GetStringHeight() or 0)
    followUpRow.detail:SetHeight(detailHeight)
    followUpRow.detail:Show()
    local followUpHeight = math.max(52, 31 + titleHeight + detailHeight)
    followUpRow:SetSize(followUpWidth, followUpHeight)
    followUpRow.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
    followUpRow:Show()
    return followUpHeight
  end

  local function FillGapRow(item, y, used)
    local layout = routeLayout
    local nextStep = item.nextStep
    used.gap = used.gap + 1
    local gap = AcquireRow(routeGapRows, used.gap, NewRouteGapRow)
    local edge = ToDo.RouteOrdering.TaskEdges
      and ToDo.RouteOrdering.TaskEdges[item.nextIndex]
    local text, lineCount = ToDo.RouteGapText(item.step, nextStep, edge)
    local gapHeight = math.max(20, lineCount * 14 + 6)
    gap:ClearAllPoints()
    gap:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
    gap:SetSize(layout.width, gapHeight)
    gap.label:SetText(text)
    if not ToDo.Ports.InCombat() then
      local useHearthstone = nextStep.hearthstoneBefore and not layout.buildingRoute
      local button = gap.useHearthstone
      if not button.hearthstoneAction then
        button:SetAttribute("type", "item")
        button:SetAttribute("item", "item:6948")
        button.hearthstoneAction = true
      end
      gap.label:ClearAllPoints()
      gap.label:SetPoint("TOPLEFT", gap, "TOPLEFT", 12, -3)
      gap.label:SetPoint("RIGHT", useHearthstone and button or gap,
        useHearthstone and "LEFT" or "RIGHT", useHearthstone and -6 or -8, 0)
      if useHearthstone then button:Show() else button:Hide() end
    end
    gap:Show()
    return gapHeight
  end

  local function FillZoneRow(item, y, used)
    used.zone = used.zone + 1
    local zoneRow = AcquireRow(routeZoneRows, used.zone, NewZoneHeaderRow)
    zoneRow:ClearAllPoints()
    zoneRow:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
    zoneRow:SetSize(routeLayout.width, 18)
    zoneRow.label:SetText(item.displayStep.name)
    zoneRow:Show()
    return 18
  end

  local function FillSourceOptionsRow(item, y, used)
    local edges = DisplayTaskEdges()
    local options = edges and edges.sourceOptions and edges.sourceOptions[item.index]
    local entries = ToDo.RouteOrdering.ItemSourceOptionCards(
      options or {}, item.step.itemSourceItemID)
    used.sourceOptions = used.sourceOptions + 1
    local row = AcquireRow(routeSourceOptionRows, used.sourceOptions, NewSourceOptionRow)
    row.step = item.step
    row.stepIndex = item.index
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
    row:SetWidth(routeLayout.width)
    for index, entry in ipairs(entries) do
      local card = row.cards[index] or NewSourceOptionCard(row)
      row.cards[index] = card
      card.entry = entry
      card:ClearAllPoints()
      card:SetPoint("TOPLEFT", row, "TOPLEFT", SOURCE_CARD_INDENT,
        -(index - 1) * (SOURCE_CARD_HEIGHT + SOURCE_CARD_GAP))
      card:SetPoint("RIGHT", row, "RIGHT", -6, 0)
      card.icon:SetTexture(entry.icon or "Interface\\Icons\\INV_Misc_QuestionMark")
      card.badge:SetText(entry.badge)
      SetColor(card.badge, entry.planned and ACCENT or MUTED)
      card.title:SetText(entry.title)
      SetColor(card.title, entry.point and TEXT or MUTED)
      card.detail:SetText(entry.detail)
      card.bg:SetColorTexture(entry.planned and 0.08 or 0.06, entry.planned and 0.13 or 0.08,
        entry.planned and 0.15 or 0.1, 0.8)
      card.stripe:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], entry.planned and 0.9 or 0.3)
      card:Show()
    end
    for index = #entries + 1, #row.cards do row.cards[index]:Hide() end
    local height = #entries == 0 and 0
      or #entries * (SOURCE_CARD_HEIGHT + SOURCE_CARD_GAP) - SOURCE_CARD_GAP
    row:SetHeight(math.max(1, height))
    row:SetShown(#entries > 0)
    return height
  end

  local routeItemFillers = {
    travel = FillTravelRow,
    zone = FillZoneRow,
    task = FillTaskRow,
    objective = FillObjectiveRow,
    sourceOptions = FillSourceOptionsRow,
    followUp = FillFollowUpRow,
    gap = FillGapRow,
  }

  LayoutVisibleRouteItems = function()
    if not windows.frame then return end
    local scroll = windows.frame.scroll
    local offset = scroll.GetVerticalScroll and scroll:GetVerticalScroll()
    local viewHeight = scroll:GetHeight()
    local top = Number(offset) and offset or 0
    local bottom = top + (Number(viewHeight) and viewHeight or 0)
    local used = {
      travel = 0, zone = 0, task = 0, objective = 0, sourceOptions = 0,
      followUp = 0, gap = 0,
    }
    -- Visible items are stacked by their measured heights so an estimate
    -- never makes neighbouring rows overlap.
    local cursor
    local renderedItems = 0
    for _, item in ipairs(routeLayout.items) do
      if item.y > bottom then break end
      if item.y + item.height >= top then
        if renderedItems >= ROUTE_MAX_RENDERED_ITEMS then break end
        cursor = cursor or item.y
        local height = routeItemFillers[item.kind](item, cursor, used)
        if item.key then measuredRouteItemHeights[item.key] = height end
        cursor = cursor + height + 4
        renderedItems = renderedItems + 1
      end
    end
    for index = used.travel + 1, #routeTravelRows do routeTravelRows[index]:Hide() end
    for index = used.zone + 1, #routeZoneRows do routeZoneRows[index]:Hide() end
    for index = used.objective + 1, #routeObjectiveRows do
      routeObjectiveRows[index]:Hide()
    end
    for index = used.sourceOptions + 1, #routeSourceOptionRows do
      routeSourceOptionRows[index]:Hide()
    end
    for index = used.task + 1, #rows do rows[index]:Hide() end
    for index = used.followUp + 1, #windows.frame.dungeonFollowUpRows do
      windows.frame.dungeonFollowUpRows[index]:Hide()
    end
    for index = used.gap + 1, #routeGapRows do routeGapRows[index]:Hide() end
    return used
  end

  local function Render()
    local db = read.Settings()
    local routeSteps = DisplaySteps()
    local taskListMode = type(read.IsTaskListMode) == "function"
      and read.IsTaskListMode() == true
    local activeStepIndex = read.ActiveStep()
    local unmappedGroups = read.Unmapped()
    local targeting = ToDo.Targeting
    if type(targeting) == "table" and type(targeting.UpdateSavedMacro) == "function" then
      targeting.UpdateSavedMacro()
    end
    if not windows.frame then return end
    local currentQuestMembership = {}
    local outcome = windows.frame.routeOutcome
    local hasIncumbent
    if windows.frame.goalRouteBuild then
      hasIncumbent = windows.frame.goalSearchHasIncumbent == true
    end
    local outcomeInfo = ToDo.RouteOrdering.SearchOutcome(
      routeSteps, windows.frame.buildingRoute, hasIncumbent,
      windows.frame.routeBuildPaused)
    outcome.info = outcomeInfo
    if outcomeInfo then
      outcome.text:SetText(outcomeInfo.label)
      SetColor(outcome.text, OUTCOME_COLORS[outcomeInfo.tone] or MUTED)
      outcome:SetWidth(math.max(1, (tonumber((outcome.text:GetStringWidth())) or 0) + 2))
      outcome:Show()
    else
      outcome:Hide()
    end
    if windows.frame.pauseBuildButton then
      windows.frame.progress:ClearAllPoints()
      windows.frame.progress:SetPoint("TOPLEFT", windows.frame.header, "BOTTOMLEFT", 10, -6)
      outcome:ClearAllPoints()
      if windows.frame.buildingRoute then
        windows.frame.pauseBuildButton:ClearAllPoints()
        windows.frame.pauseBuildButton:SetPoint(
          "TOPRIGHT", windows.frame.header, "BOTTOMRIGHT", -10, -4)
        windows.frame.pauseBuildButton:SetText(windows.frame.routeBuildCancelRequested
          and "Stopping..." or windows.frame.routeBuildPauseRequested
            and "Pausing..." or windows.frame.routeBuildPaused and "Resume" or "Pause")
        if windows.frame.routeBuildPauseRequested
          or windows.frame.routeBuildCancelRequested then
          windows.frame.pauseBuildButton:Disable()
        else
          windows.frame.pauseBuildButton:Enable()
        end
        windows.frame.pauseBuildButton:Show()
        outcome:SetPoint("TOPRIGHT", windows.frame.pauseBuildButton, "TOPLEFT", -8, -2)
      else
        windows.frame.pauseBuildButton:Hide()
        outcome:SetPoint("TOPRIGHT", windows.frame.header, "BOTTOMRIGHT", -10, -6)
      end
      if outcomeInfo then
        windows.frame.progress:SetPoint("RIGHT", outcome, "LEFT", -8, 0)
      elseif windows.frame.buildingRoute then
        windows.frame.progress:SetPoint("RIGHT", windows.frame.pauseBuildButton, "LEFT", -8, -6)
      else
        windows.frame.progress:SetPoint("RIGHT", windows.frame.header, "BOTTOMRIGHT", -10, -6)
      end
    end
    UpdateHeader()
    StartSourceTaskCountRefresh()
    local routeTravelLegsByStep = {}
    if not taskListMode and not windows.frame.buildingRoute and #routeSteps > 0 then
      local firstIndex = math.max(1, math.floor(tonumber(activeStepIndex) or 1))
      while firstIndex <= #routeSteps
        and routeSteps[firstIndex].objectiveSatisfied == true do
        firstIndex = firstIndex + 1
      end
      local firstStep = routeSteps[firstIndex]
      if firstStep then
        local playerOK, playerPoint = pcall(ToDo.WorldContext.RouteOrigin
          or ToDo.WorldContext.Player)
        if playerOK and HasWorldPoint(playerPoint) then
          playerPoint = ToDo.DungeonTravel.Origin(playerPoint, nil, routeSteps)
          if firstStep.hearthstoneBefore and HasWorldPoint(db and db.hearthstoneDestination) then
            playerPoint = db.hearthstoneDestination
          end
          routeTravelLegsByStep[firstIndex] =
            ToDo.RouteOrdering.GetTravelLegs(playerPoint, firstStep.point)
        end
      end
      local taskEdges = ToDo.RouteOrdering.TaskEdges or {}
      for index = firstIndex + 1, #routeSteps do
        local edge = taskEdges[index]
        routeTravelLegsByStep[index] = edge and edge.legs or {}
      end
    end
    local unmappedAfterRouteKey, visibleUnmappedGroups =
      ToDo.RouteOrdering.PartitionUnmappedRows(unmappedGroups, routeSteps)
    local displaySteps = ToDo.RouteOrdering.BuildDisplaySteps(routeSteps,
      routeTravelLegsByStep, unmappedAfterRouteKey)
    local displayTaskCount = 0
    for _, displayStep in ipairs(displaySteps) do
      if displayStep.type ~= "zone" then displayTaskCount = displayTaskCount + 1 end
    end
    local routeHeadingText, routeEstimateText
    if taskListMode then
      routeHeadingText = "NEARBY TASKS"
    else
      routeHeadingText, routeEstimateText =
        ToDo.RouteOrdering.FormatRouteHeader(routeSteps, displayTaskCount)
    end
    windows.frame.routeEstimate:ClearAllPoints()
    local routeHeaderOffset = ToDo.RouteProgress.goalSearchActive and -104 or -78
    local routeListOffset = ToDo.RouteProgress.goalSearchActive and -150 or -124
    windows.frame.routeEstimate:SetPoint("TOPRIGHT", windows.frame, "TOPRIGHT", -12, routeHeaderOffset)
    windows.frame.routeEstimate:SetText(routeEstimateText or "")
    if routeEstimateText then
      windows.frame.routeEstimate:Show()
    else
      windows.frame.routeEstimate:Hide()
    end
    if windows.frame.taskListOrdering then
      windows.frame.taskListOrdering:SetSelection(
        db and db.taskListOrdering or "nearest")
      windows.frame.taskListOrdering:ClearAllPoints()
      windows.frame.taskListOrdering:SetPoint(
        "TOPRIGHT", windows.frame, "TOPRIGHT", -4, routeHeaderOffset - 1)
      if taskListMode then windows.frame.taskListOrdering:Show()
      else windows.frame.taskListOrdering:Hide() end
    end
    windows.frame.routeHeading:ClearAllPoints()
    windows.frame.routeHeading:SetPoint("TOPLEFT", windows.frame, "TOPLEFT", 12, routeHeaderOffset)
    if routeEstimateText then
      windows.frame.routeHeading:SetPoint("RIGHT", windows.frame.routeEstimate, "LEFT", -8, 0)
    elseif taskListMode and windows.frame.taskListOrdering then
      windows.frame.routeHeading:SetPoint("RIGHT", windows.frame.taskListOrdering, "LEFT", -4, 0)
    else
      windows.frame.routeHeading:SetPoint("RIGHT", windows.frame, "RIGHT", -12, 0)
    end
    windows.frame.routeHeading:SetText(routeHeadingText)
    windows.frame.findInput:ClearAllPoints()
    windows.frame.findInput:SetPoint("TOPLEFT", windows.frame, "TOPLEFT", 50, routeListOffset + 25)
    windows.frame.scroll:ClearAllPoints()
    windows.frame.scroll:SetPoint("TOPLEFT", windows.frame, "TOPLEFT", 12, routeListOffset)
    windows.frame.scroll:SetPoint("BOTTOMRIGHT", windows.frame, "BOTTOMRIGHT", -30, 42)

    local width = math.max(180, windows.frame.scroll:GetWidth() - 24)
    windows.frame.content:SetWidth(width)
    local unmappedCount = CountUnmappedRows(unmappedGroups)
    local visibleRouteTaskCount = 0
    for _, step in ipairs(routeSteps) do
      if step.objectiveSatisfied ~= true then
        visibleRouteTaskCount = visibleRouteTaskCount + 1
      end
    end
    local y = 0
    local buildStages = windows.frame.buildingRoute and ToDo.RouteProgress.StageRows() or nil
    for index, stage in ipairs(buildStages or {}) do
      local row = buildStageRows[index]
      if not row then
        row = NewBuildStageRow(windows.frame.content)
        buildStageRows[index] = row
      end
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
      row:SetSize(width, BUILD_STAGE_ROW_HEIGHT)
      BindBuildStageRow(row, stage)
      row:Show()
      y = y + BUILD_STAGE_ROW_HEIGHT + 2
    end
    for index = #(buildStages or {}) + 1, #buildStageRows do buildStageRows[index]:Hide() end
    if buildStages then y = y + 8 end
    local showEmptyTasks = not buildStages and visibleRouteTaskCount == 0 and unmappedCount == 0
    windows.frame.emptyTasks:ClearAllPoints()
    windows.frame.emptyTasks:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -10)
    windows.frame.emptyTasks:SetPoint("RIGHT", windows.frame.content, "RIGHT", -8, 0)
    windows.frame.emptyTasks:SetHeight(36)
    windows.frame.emptyTasks:SetShown(showEmptyTasks)
    if showEmptyTasks then
      windows.frame.emptyTasks:SetText(windows.frame.buildingRoute
        and "Building the route. Progress appears below."
        or taskListMode and "No tasks match the enabled task sources."
        or (#routeSteps > 0 and "All route tasks are complete."
          or "Build a route to see its tasks here."))
      y = 42
    end
    local function RenderTaskSection(section, groups, label)
      local count = 0
      for _, group in ipairs(groups) do count = count + #group.items end
      if count == 0 then
        section.header:Hide()
        for _, groupHeader in ipairs(section.groupHeaders) do groupHeader:Hide() end
        for _, row in ipairs(section.rows) do row:Hide() end
        return
      end
      section.header:ClearAllPoints()
      section.header:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
      section.header:SetSize(width, 24)
      section.header.label:SetText(string.format("%s %s (%d)",
        section.state.expanded and "[-]" or "[+]", label, count))
      section.header:Show()
      y = y + 28
      if section.state.expanded then
        local usedGroups, usedTasks = 0, 0
        for _, group in ipairs(groups) do
          if group.title then
            usedGroups = usedGroups + 1
            local groupHeader = section.groupHeaders[usedGroups]
            if not groupHeader then
              groupHeader = windows.frame.content:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
              groupHeader:SetJustifyH("LEFT")
              section.groupHeaders[usedGroups] = groupHeader
            end
            groupHeader:ClearAllPoints()
            groupHeader:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -y)
            groupHeader:SetPoint("RIGHT", windows.frame.content, "RIGHT", -8, 0)
            groupHeader:SetHeight(18)
            groupHeader:SetText(string.format("%s (%d)", string.upper(group.title), #group.items))
            SetColor(groupHeader, ACCENT)
            groupHeader:Show()
            y = y + 20
          end

          for _, item in ipairs(group.items) do
            usedTasks = usedTasks + 1
            local row = section.rows[usedTasks]
            if not row then
              row = NewTaskRow(windows.frame.content)
              section.rows[usedTasks] = row
            end
            local step = {}
            for key, value in pairs(item.task or {}) do step[key] = value end
            if not step.kind then
              local fallbackKinds = {
                ["Quest objectives"] = "objective",
                ["Quest turn-ins"] = "turnin",
                ["Flight paths"] = "flightPath",
              }
              step.kind = fallbackKinds[group.title] or "unmapped"
            end
            step.unmappedReason = item.reason
            step.unmappedSource = group.title
            step.unmappedTitle = item.title
            row.step = step
            row.stepIndex = nil
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -y)
            local rowWidth = math.max(160, width - 8)
            row:SetWidth(rowWidth)
            row.estimate:Hide()
            local questButtonVisible =
              IsCurrentQuestTask(step, currentQuestMembership)
            row.questButton:SetEnabled(true)
            row.questButton:ClearAllPoints()
            if questButtonVisible then
              row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -5)
              row.questButton:Show()
            else
              row.questButton:Hide()
            end
            local rightOffset = questButtonVisible and -32 or -8
            row.kindIcon:ClearAllPoints()
            row.kindIcon:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -8)
            row.kindIcon:SetTexture(item.icon or TaskSourceIcon(step)
              or "Interface\\Icons\\INV_Misc_QuestionMark")
            row.kindIcon:Show()
            row.category:Hide()
            row.title:ClearAllPoints()
            row.title:SetPoint("TOPLEFT", row, "TOPLEFT", 29, -6)
            row.title:SetPoint("RIGHT", row, "RIGHT", rightOffset, 0)
            row.title:SetWordWrap(false)
            row.title:SetHeight(18)
            row.title:SetText(tostring(item.title or step.title
              or step.objectiveText or step.questTitle or "Unmapped task"))
            SetColor(row.title, TEXT)
            local titleHeight = math.max(18, Number(row.title:GetStringHeight())
              and row.title:GetStringHeight() or 0)
            row.detail:ClearAllPoints()
            row.detail:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -3)
            row.detail:SetPoint("RIGHT", row, "RIGHT", -8, 0)
            SetColor(row.detail, MUTED)
            row.detail:SetHeight(14)
            row.detail:SetText("Why: " .. tostring(item.reason
              or "No route mapping was provided."))
            row.detail:Show()
            local detailHeight = math.max(14, Number(row.detail:GetStringHeight())
              and row.detail:GetStringHeight() or 0)
            row.detail:SetHeight(detailHeight)
            local rowHeight = math.max(52, 31 + titleHeight + detailHeight)
            row:SetSize(rowWidth, rowHeight)
            row.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
            row:Show()
            y = y + rowHeight + 4
          end
        end
        for index = usedGroups + 1, #section.groupHeaders do
          section.groupHeaders[index]:Hide()
        end
        for index = usedTasks + 1, #section.rows do
          section.rows[index]:Hide()
        end
      else
        for _, groupHeader in ipairs(section.groupHeaders) do groupHeader:Hide() end
        for _, row in ipairs(section.rows) do row:Hide() end
      end
    end
    local abandonItems = {}
    for _, abandon in ipairs(type(routeSteps.recommendedAbandons) == "table"
      and routeSteps.recommendedAbandons or {}) do
      local task = { kind = "abandon", questID = abandon.questID,
        questTitle = abandon.title }
      -- Quests already abandoned or turned in drop out of the list.
      if IsCurrentQuestTask(task, currentQuestMembership) then
        abandonItems[#abandonItems + 1] = { title = abandon.title,
          reason = abandon.reason, task = task,
          icon = "Interface\\Buttons\\UI-GroupLoot-Pass-Up" }
      end
    end
    RenderTaskSection(windows.frame.abandonSection, { { items = abandonItems } },
      "RECOMMENDED ABANDONS")
    RenderTaskSection(windows.frame.unmappedSection, visibleUnmappedGroups,
      "UNMAPPED TASKS")
    local startGapText, startGapLines
    local startGapStepIndex = activeStepIndex
    if not startGapStepIndex
      or not routeSteps[startGapStepIndex]
      or routeSteps[startGapStepIndex].objectiveSatisfied == true then
      startGapStepIndex = nil
      for index, step in ipairs(routeSteps) do
        if step.objectiveSatisfied ~= true then
          startGapStepIndex = index
          break
        end
      end
    end
    local nextStep = startGapStepIndex and routeSteps[startGapStepIndex]
    if nextStep and not taskListMode then
      startGapText, startGapLines = ToDo.RouteStartGapText(nextStep)
    end
    if startGapText then
      if not routeStartGapRow then routeStartGapRow = NewRouteGapRow(windows.frame.content) end
      local gapHeight = math.max(20, startGapLines * 14 + 6)
      routeStartGapRow:ClearAllPoints()
      routeStartGapRow:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
      routeStartGapRow:SetSize(width, gapHeight)
      routeStartGapRow.label:SetText(startGapText)
      if not ToDo.Ports.InCombat() then
        local useHearthstone = nextStep and nextStep.hearthstoneBefore
          and not windows.frame.buildingRoute
        local button = routeStartGapRow.useHearthstone
        if not button.hearthstoneAction then
          button:SetAttribute("type", "item")
          button:SetAttribute("item", "item:6948")
          button.hearthstoneAction = true
        end
        routeStartGapRow.label:ClearAllPoints()
        routeStartGapRow.label:SetPoint("TOPLEFT", routeStartGapRow, "TOPLEFT", 12, -3)
        routeStartGapRow.label:SetPoint("RIGHT",
          useHearthstone and button or routeStartGapRow,
          useHearthstone and "LEFT" or "RIGHT", useHearthstone and -6 or -8, 0)
        if useHearthstone then button:Show() else button:Hide() end
      end
      routeStartGapRow:Show()
      y = y + gapHeight + 4
    elseif routeStartGapRow then
      routeStartGapRow:Hide()
    end
    local items = {}
    local displayStepIndex = 1
    local nextVisibleStepIndex, nextVisibleIndex = {}, nil
    for index = #routeSteps, 1, -1 do
      nextVisibleStepIndex[index] = nextVisibleIndex
      if routeSteps[index].objectiveSatisfied ~= true then
        nextVisibleIndex = index
      end
    end
    local function addItem(item, defaultHeight)
      item.y = y
      item.height = item.key and measuredRouteItemHeights[item.key] or defaultHeight
      items[#items + 1] = item
      y = y + item.height + 4
    end
      local function taskQuestKey(step)
        if type(step) ~= "table" then return nil end
        local questID = tonumber(step.questID or step.bookQuestID)
        return questID and tostring(questID) or nil
      end
      local previousTaskQuestKey
    for index, step in ipairs(routeSteps) do
      if step.objectiveSatisfied ~= true then
        while displaySteps[displayStepIndex]
          and displaySteps[displayStepIndex].type == "travel" do
          addItem({ kind = "travel", displayStep = displaySteps[displayStepIndex] }, 38)
          displayStepIndex = displayStepIndex + 1
        end
        if displaySteps[displayStepIndex]
          and displaySteps[displayStepIndex].type == "zone" then
          addItem({ kind = "zone", displayStep = displaySteps[displayStepIndex] }, 18)
          displayStepIndex = displayStepIndex + 1
        end
        local taskDisplayStep = displaySteps[displayStepIndex]
        if type(taskDisplayStep) ~= "table" or taskDisplayStep.type ~= "task"
          or taskDisplayStep.stepIndex ~= index then
          error("The typed route display is out of sync with route tasks.")
        end
        displayStepIndex = displayStepIndex + 1
        local stepKey = tostring(step.routeKey or index)
        local currentTaskQuestKey = taskQuestKey(step)
        local repeatQuestHeader = taskListMode
          and currentTaskQuestKey ~= nil
          and currentTaskQuestKey == previousTaskQuestKey
        if not repeatQuestHeader then
          addItem({ kind = "task", key = "task:" .. stepKey,
            step = taskDisplayStep.task, index = index }, 32)
        end
        addItem({ kind = "objective", key = "objective:" .. stepKey,
          step = taskDisplayStep.task, index = index }, 24)
        local displayEdges = DisplayTaskEdges()
        local sourceOptions = displayEdges and displayEdges.sourceOptions
          and displayEdges.sourceOptions[index]
        if sourceOptions and #sourceOptions > 1 then
          addItem({ kind = "sourceOptions", key = "sourceOptions:" .. stepKey,
            step = step, index = index }, 3 * (SOURCE_CARD_HEIGHT + SOURCE_CARD_GAP))
        end
        local followUpCount = 0
        while displaySteps[displayStepIndex]
          and displaySteps[displayStepIndex].type == "unmappedTask"
          and displaySteps[displayStepIndex].stepIndex == index do
          followUpCount = followUpCount + 1
          addItem({ kind = "followUp",
            key = "followUp:" .. stepKey .. ":" .. followUpCount,
            item = displaySteps[displayStepIndex].item }, 52)
          displayStepIndex = displayStepIndex + 1
        end
        local nextIndex = not taskListMode and nextVisibleStepIndex[index]
        if nextIndex then
          local nextStep = routeSteps[nextIndex]
          addItem({ kind = "gap", key = "gap:" .. stepKey, step = step,
            nextStep = nextStep, nextIndex = nextIndex },
            nextStep.hearthstoneBefore and 34 or 20)
        end
        previousTaskQuestKey = currentTaskQuestKey
      end
    end
    routeLayout = {
      items = items,
      width = width,
      activeStepIndex = activeStepIndex,
      currentQuestMembership = currentQuestMembership,
      buildingRoute = windows.frame.buildingRoute,
    }
    windows.frame.content:SetWidth(width)
    windows.frame.content:SetHeight(math.max(y, windows.frame.scroll:GetHeight()))
    if windows.frame.scroll.UpdateScrollChildRect then windows.frame.scroll:UpdateScrollChildRect() end
    LayoutVisibleRouteItems()
    if routeMap.enabled then
      routeMap.dirty = true
      DrawRouteMap()
    end
  end

  -- Item progress changes the visible row text only, so the layout is kept.
  local function UpdateItemProgress()
    if not windows.frame or not windows.frame:IsShown() then return 0 end
    LayoutVisibleRouteItems()
    local updated = 0
    for _, row in ipairs(rows) do
      if row:IsShown() and type(row.step) == "table"
        and row.step.inventoryTracked == true then
        updated = updated + 1
      end
    end
    return updated
  end

  local function CreateWindow()
    local routeSteps = read.Route()
    local activeStepIndex = read.ActiveStep()
    local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
    windows.frame = CreateFrame("Frame", "ToDoTrackerFrame", UIParent, template)
    windows.frame.goalSearchLayoutActive = false
    windows.frame:SetSize(600, 560)
    windows.frame:SetFrameStrata("DIALOG")
    windows.frame:SetClampedToScreen(true)
    windows.frame:SetMovable(true)
    if type(windows.frame.SetResizable) == "function" then windows.frame:SetResizable(true) end
    if type(windows.frame.SetResizeBounds) == "function" then
      windows.frame:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
    else
      if type(windows.frame.SetMinResize) == "function" then windows.frame:SetMinResize(MIN_WIDTH, MIN_HEIGHT) end
      if type(windows.frame.SetMaxResize) == "function" then windows.frame:SetMaxResize(MAX_WIDTH, MAX_HEIGHT) end
    end
    windows.frame:EnableMouse(true)
    CreateBackdrop(windows.frame)
    PlaceWindow()

    windows.frame.header = CreateFrame("Frame", nil, windows.frame)
    windows.frame.header:SetPoint("TOPLEFT", windows.frame, "TOPLEFT", 8, -8)
    windows.frame.header:SetPoint("TOPRIGHT", windows.frame, "TOPRIGHT", -8, -8)
    windows.frame.header:SetHeight(40)
    windows.frame.header:EnableMouse(true)
    windows.frame.header:RegisterForDrag("LeftButton")
    windows.frame.header:SetScript("OnDragStart", function() windows.frame:StartMoving() end)
    windows.frame.header:SetScript("OnDragStop", function()
      windows.frame:StopMovingOrSizing()
      SaveWindowPosition()
    end)
    windows.frame.header.bg = windows.frame.header:CreateTexture(nil, "BACKGROUND")
    windows.frame.header.bg:SetAllPoints()
    windows.frame.header.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
    windows.frame.header.rule = windows.frame.header:CreateTexture(nil, "ARTWORK")
    windows.frame.header.rule:SetTexture("Interface\\Buttons\\WHITE8X8")
    windows.frame.header.rule:SetPoint("BOTTOMLEFT", windows.frame.header, "BOTTOMLEFT")
    windows.frame.header.rule:SetPoint("BOTTOMRIGHT", windows.frame.header, "BOTTOMRIGHT")
    windows.frame.header.rule:SetHeight(1)
    windows.frame.header.rule:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.35)
    windows.frame.title = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    windows.frame.title:SetPoint("LEFT", windows.frame.header, "LEFT", 12, 0)
    windows.frame.title:SetText("Task List")
    SetColor(windows.frame.title, ACCENT)
    windows.frame.close = CreateFrame("Button", nil, windows.frame, "UIPanelCloseButton")
    windows.frame.close:SetPoint("TOPRIGHT", windows.frame, "TOPRIGHT", -3, -3)
    windows.frame.settingsButton = CreateFrame("Button", nil, windows.frame.header)
    windows.frame.settingsButton:SetSize(22, 22)
    windows.frame.settingsButton:SetPoint("RIGHT", windows.frame.close, "LEFT", -2, 0)
    windows.frame.settingsButton:SetNormalTexture("Interface\\Icons\\INV_Misc_Gear_01")
    windows.frame.settingsButton:SetPushedTexture("Interface\\Icons\\INV_Misc_Gear_01")
    windows.frame.settingsButton:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square")
    windows.frame.settingsButton:SetScript("OnClick", OpenSettingsWindow)
    windows.frame.settingsButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine("Settings", 1, 1, 1)
      GameTooltip:AddLine("Open task sources and navigation settings.", 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.frame.settingsButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    windows.frame.explorerButton = CreateFrame("Button", nil, windows.frame.header, "UIPanelButtonTemplate")
    windows.frame.explorerButton:SetSize(72, 22)
    windows.frame.explorerButton:SetPoint("RIGHT", windows.frame.settingsButton, "LEFT", -2, 0)
    windows.frame.explorerButton:SetText("Goals")
    windows.frame.explorerButton:SetScript("OnClick", function()
      if ToDo.TaskExplorer and type(ToDo.TaskExplorer.Open) == "function" then
        ToDo.TaskExplorer.Open()
      else
        ToDo.LogDiagnostic("Task Explorer", "Task Explorer is unavailable.")
      end
    end)
    windows.frame.explorerButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine("Target Goals", 1, 1, 1)
      GameTooltip:AddLine(
        "Choose the route target, planning window, and task sources; inspect loaded tasks before building.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.frame.explorerButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    windows.frame.routeMapButton = CreateFrame("Button", nil, windows.frame.header, "UIPanelButtonTemplate")
    windows.frame.routeMapButton:SetSize(50, 22)
    windows.frame.routeMapButton:SetPoint("RIGHT", windows.frame.explorerButton, "LEFT", -2, 0)
    windows.frame.routeMapButton:SetText("Map")
    windows.frame.routeMapButton:SetScript("OnClick", ToggleRouteMap)
    windows.frame.routeMapButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine("Toggle numbered route on the MapWise world map", 1, 1, 1, true)
      GameTooltip:Show()
    end)
    windows.frame.routeMapButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    windows.frame.pauseBuildButton = CreateFrame("Button", nil, windows.frame.header, "UIPanelButtonTemplate")
    windows.frame.pauseBuildButton:SetSize(72, 22)
    windows.frame.pauseBuildButton:SetText("Pause")
    windows.frame.pauseBuildButton:SetScript("OnClick", function(self)
      if not windows.frame.buildingRoute then return end
      local routeAnalysis = ToDo.RouteAnalysis
      local buildState = type(routeAnalysis) == "table"
        and type(routeAnalysis.GetBuildState) == "function"
        and routeAnalysis.GetBuildState() or {}
      local action = type(routeAnalysis) == "table"
        and (buildState.paused and routeAnalysis.ResumeBuild or routeAnalysis.PauseBuild)
      if type(action) == "function" then
        local changed, changeError = action()
        if changed == false then
          SetStatus(tostring(changeError or "Could not change route build state."))
        end
      end
    end)
    windows.frame.pauseBuildButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine("Pause route build", 1, 1, 1)
      GameTooltip:AddLine(
        "Suspends the current search. Resume to continue from the same search state.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.frame.pauseBuildButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    windows.frame.pauseBuildButton:Hide()
    windows.frame.progress = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.progress:SetPoint("TOPLEFT", windows.frame.header, "BOTTOMLEFT", 10, -6)
    windows.frame.progress:SetPoint("RIGHT", windows.frame.header, "BOTTOMRIGHT", -10, -6)
    windows.frame.progress:SetJustifyH("LEFT")
    SetColor(windows.frame.progress, MUTED)
    windows.frame.routeOutcome = CreateFrame("Frame", nil, windows.frame)
    windows.frame.routeOutcome:SetSize(1, 14)
    windows.frame.routeOutcome:EnableMouse(true)
    windows.frame.routeOutcome.text = windows.frame.routeOutcome:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.routeOutcome.text:SetPoint("RIGHT", windows.frame.routeOutcome, "RIGHT", 0, 0)
    windows.frame.routeOutcome.text:SetJustifyH("RIGHT")
    windows.frame.routeOutcome:SetScript("OnEnter", function(self)
      if not self.info then return end
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine(self.info.label, 1, 1, 1, true)
      GameTooltip:AddLine(self.info.detail, 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.frame.routeOutcome:SetScript("OnLeave", function() GameTooltip:Hide() end)
    windows.frame.routeOutcome:Hide()
    windows.frame.goalBranchLabel = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.goalBranchLabel:SetPoint("TOPLEFT", windows.frame.progress, "TOPLEFT", 0, 0)
    windows.frame.goalBranchLabel:SetPoint("RIGHT", windows.frame.progress, "RIGHT", 0, 0)
    windows.frame.goalBranchLabel:SetJustifyH("LEFT")
    SetColor(windows.frame.goalBranchLabel, MUTED)
    windows.frame.goalBranchLabel:Hide()
    windows.frame.refinementProgress = CreateFrame("StatusBar", nil, windows.frame)
    windows.frame.refinementProgress:SetPoint("TOPLEFT", windows.frame.progress, "BOTTOMLEFT", 0, -3)
    windows.frame.refinementProgress:SetPoint("RIGHT", windows.frame.progress, "RIGHT", 0, 0)
    windows.frame.refinementProgress:SetHeight(4)
    windows.frame.refinementProgress:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    windows.frame.refinementProgress:SetStatusBarColor(ACCENT[1], ACCENT[2], ACCENT[3], 0.9)
    windows.frame.refinementProgress:SetMinMaxValues(0, 1)
    windows.frame.refinementProgress:SetValue(0)
    windows.frame.refinementProgress.bg = windows.frame.refinementProgress:CreateTexture(nil, "BACKGROUND")
    windows.frame.refinementProgress.bg:SetAllPoints()
    windows.frame.refinementProgress.bg:SetColorTexture(0.07, 0.09, 0.12, 0.9)
    windows.frame.refinementProgress:Hide()
    windows.frame.goalSearchLabel = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.goalSearchLabel:SetPoint("TOPLEFT", windows.frame.refinementProgress, "BOTTOMLEFT", 0, -3)
    windows.frame.goalSearchLabel:SetPoint("RIGHT", windows.frame.progress, "RIGHT", 0, 0)
    windows.frame.goalSearchLabel:SetJustifyH("LEFT")
    SetColor(windows.frame.goalSearchLabel, MUTED)
    windows.frame.goalSearchLabel:Hide()
    windows.frame.routeHeading = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    windows.frame.routeHeading:SetText("ROUTE TASKS")
    SetColor(windows.frame.routeHeading, ACCENT)
    windows.frame.routeEstimate = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.routeEstimate:SetJustifyH("RIGHT")
    SetColor(windows.frame.routeEstimate, ACCENT)
    windows.frame.taskListOrdering = CreateTaskListOrderingDropdown(windows.frame)
    windows.frame.taskListOrdering:SetPoint("TOPRIGHT", windows.frame, "TOPRIGHT", -4, -66)
    windows.frame.taskListOrdering:Hide()

    windows.frame.findInput = CreateFrame("EditBox", nil, windows.frame, "InputBoxTemplate")
    windows.frame.findInput:SetSize(120, 20)
    windows.frame.findInput:SetAutoFocus(false)
    windows.frame.findLabel = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.findLabel:SetPoint("RIGHT", windows.frame.findInput, "LEFT", -8, 0)
    windows.frame.findLabel:SetText("Find:")
    SetColor(windows.frame.findLabel, MUTED)
    windows.frame.findInput:SetScript("OnTextChanged", function()
      FindRouteTask(false)
    end)
    windows.frame.findInput:SetScript("OnEnterPressed", function() FindRouteTask(true) end)
    windows.frame.findInput:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    windows.frame.findButton = CreateFrame("Button", nil, windows.frame, "UIPanelButtonTemplate")
    windows.frame.findButton:SetSize(76, 20)
    windows.frame.findButton:SetPoint("LEFT", windows.frame.findInput, "RIGHT", 7, 0)
    windows.frame.findButton:SetText("Find Next")
    windows.frame.findButton:SetScript("OnClick", function() FindRouteTask(true) end)
    windows.frame.findResult = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.findResult:SetPoint("LEFT", windows.frame.findButton, "RIGHT", 6, 0)
    SetColor(windows.frame.findResult, MUTED)

    windows.frame.scroll = CreateFrame("ScrollFrame", nil, windows.frame, "UIPanelScrollFrameTemplate")
    windows.frame.scroll:SetPoint("TOPLEFT", windows.frame, "TOPLEFT", 12, -96)
    windows.frame.scroll:SetPoint("BOTTOMRIGHT", windows.frame, "BOTTOMRIGHT", -30, 42)
    windows.frame.content = CreateFrame("Frame", nil, windows.frame.scroll)
    windows.frame.content:SetSize(320, 1)
    windows.frame.scroll:SetScrollChild(windows.frame.content)
    windows.frame.scroll:HookScript("OnVerticalScroll", LayoutVisibleRouteItems)
    windows.frame.dungeonFollowUpRows = {}
    windows.frame.emptyTasks = windows.frame.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.emptyTasks:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -10)
    windows.frame.emptyTasks:SetPoint("RIGHT", windows.frame.content, "RIGHT", -8, 0)
    windows.frame.emptyTasks:SetJustifyH("LEFT")
    windows.frame.emptyTasks:SetWordWrap(true)
    SetColor(windows.frame.emptyTasks, MUTED)
    local function NewTaskSection(state)
      local header = CreateFrame("Button", nil, windows.frame.content)
      header:SetHeight(24)
      header.bg = header:CreateTexture(nil, "BACKGROUND")
      header.bg:SetAllPoints()
      header.bg:SetColorTexture(0.1, 0.12, 0.15, 0.9)
      header.highlight = header:CreateTexture(nil, "HIGHLIGHT")
      header.highlight:SetAllPoints()
      header.highlight:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.12)
      header:SetHighlightTexture(header.highlight)
      header.label = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
      header.label:SetPoint("LEFT", header, "LEFT", 8, 0)
      header.label:SetJustifyH("LEFT")
      SetColor(header.label, ACCENT)
      header:SetScript("OnClick", function()
        state.expanded = not state.expanded
        windows.frame:Render()
      end)
      header:Hide()
      return { header = header, groupHeaders = {}, rows = {}, state = state }
    end
    windows.frame.abandonSection = NewTaskSection(sectionStates.abandons)
    windows.frame.unmappedSection = NewTaskSection(sectionStates.unmapped)
    windows.frame.status = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.status:SetPoint("BOTTOMLEFT", windows.frame, "BOTTOMLEFT", 14, 10)
    windows.frame.status:SetPoint("RIGHT", windows.frame, "RIGHT", -14, 0)
    windows.frame.status:SetJustifyH("LEFT")
    windows.frame.status:SetWordWrap(true)
    windows.frame.status:SetText("Quest objectives are ordered by ToDo Tracker.")
    SetColor(windows.frame.status, MUTED)
    windows.frame.resizeGrip = CreateFrame("Button", nil, windows.frame)
    windows.frame.resizeGrip:SetSize(16, 16)
    windows.frame.resizeGrip:SetPoint("BOTTOMRIGHT", windows.frame, "BOTTOMRIGHT", -7, 7)
    windows.frame.resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    windows.frame.resizeGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    windows.frame.resizeGrip:RegisterForDrag("LeftButton")
    windows.frame.resizeGrip:SetScript("OnDragStart", function() windows.frame:StartSizing("BOTTOMRIGHT") end)
    windows.frame.resizeGrip:SetScript("OnDragStop", function()
      windows.frame:StopMovingOrSizing()
      SaveWindowPosition()
      Render()
    end)
    windows.frame.Render = Render
    windows.frame.UpdateItemProgress = UpdateItemProgress
    windows.frame.UpdateBuildStages = UpdateBuildStages
    windows.frame:SetScript("OnSizeChanged", Render)
    windows.frame:SetScript("OnUpdate", function(self, elapsed)
      local routeSteps = read.Route()
      local activeStepIndex = read.ActiveStep()
      if not self:IsShown() or #routeSteps == 0 then return end
      routeStartGapElapsed = routeStartGapElapsed + elapsed
      if routeStartGapElapsed < 0.5 then return end
      routeStartGapElapsed = 0
      if not routeStartGapRow or not routeStartGapRow:IsShown() then return end

      local nextStep = routeSteps[activeStepIndex] or routeSteps[1]
      if not nextStep then return end
      local text, lineCount = ToDo.RouteStartGapText(nextStep)
      if not text then return end
      routeStartGapRow.label:SetText(text)
      local gapHeight = math.max(20, lineCount * 14 + 6)
      if math.abs(routeStartGapRow:GetHeight() - gapHeight) > 0.1 then Render() end
    end)
    windows.frame:Hide()
    UISpecialFrames = UISpecialFrames or {}
    UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerFrame"
    Render()
  end

  CreateSettingsWindow = function()
    local db = read.Settings()
    local sourceTaskCountRefreshRunning = read.IsSourceRefreshRunning()
    if windows.settingsFrame then return end
    if not windows.frame then CreateWindow() end

    local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
    windows.settingsFrame = CreateFrame("Frame", "ToDoTrackerSettingsFrame", UIParent, template)
    windows.settingsFrame:SetSize(SETTINGS_WIDTH, SETTINGS_HEIGHT)
    windows.settingsFrame:SetFrameStrata("DIALOG")
    windows.settingsFrame:SetClampedToScreen(true)
    windows.settingsFrame:SetMovable(true)
    windows.settingsFrame:EnableMouse(true)
    CreateBackdrop(windows.settingsFrame)
    PlaceSettingsWindow()

    windows.settingsFrame.header = CreateFrame("Frame", nil, windows.settingsFrame)
    windows.settingsFrame.header:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 8, -8)
    windows.settingsFrame.header:SetPoint("TOPRIGHT", windows.settingsFrame, "TOPRIGHT", -8, -8)
    windows.settingsFrame.header:SetHeight(40)
    windows.settingsFrame.header:EnableMouse(true)
    windows.settingsFrame.header:RegisterForDrag("LeftButton")
    windows.settingsFrame.header:SetScript("OnDragStart", function() windows.settingsFrame:StartMoving() end)
    windows.settingsFrame.header:SetScript("OnDragStop", function()
      windows.settingsFrame:StopMovingOrSizing()
      SaveSettingsWindowPosition()
    end)
    windows.settingsFrame.header.bg = windows.settingsFrame.header:CreateTexture(nil, "BACKGROUND")
    windows.settingsFrame.header.bg:SetAllPoints()
    windows.settingsFrame.header.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
    windows.settingsFrame.title = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    windows.settingsFrame.title:SetPoint("LEFT", windows.settingsFrame.header, "LEFT", 12, 0)
    windows.settingsFrame.title:SetText("ToDo Tracker Settings")
    SetColor(windows.settingsFrame.title, ACCENT)
    windows.settingsFrame.close = CreateFrame("Button", nil, windows.settingsFrame, "UIPanelCloseButton")
    windows.settingsFrame.close:SetPoint("TOPRIGHT", windows.settingsFrame, "TOPRIGHT", -3, -3)

    windows.settingsFrame.navigationHeading = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    windows.settingsFrame.navigationHeading:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -58)
    windows.settingsFrame.navigationHeading:SetText("ROUTE NAVIGATION")
    SetColor(windows.settingsFrame.navigationHeading, ACCENT)

    windows.settingsFrame.routeDisplayToggles = {}
    local routeDisplayOptions = {
      { id = "blizzardWaypoint", label = "Blizzard", help = "Set the Blizzard user waypoint at the place to walk to now (the boarding flight master, dock, or tram when transport is needed, otherwise the task)       and supertrack it. While a MapWise route is active, MapWise keeps this waypoint on the same destination rather than its path checkpoints.", x = 12, width = 70 },
            { id = "mapWiseRoute", label = "MapWise", help = "Ask MapWise for a walking route to the place to walk to now (the boarding flight master, dock, or tram when transport is needed, otherwise the task). ToDo Tracker clears only the MapWise route it created.", x = 104, width = 70 },
      { id = "tomTomArrow", label = "TomTom", help = "Point a temporary TomTom arrow straight at the place to walk to now: the boarding flight master, dock, or tram when transport is needed, otherwise the task. It is removed when this option is turned off or the route changes.", x = 196, width = 70 },
    }
    for _, option in ipairs(routeDisplayOptions) do
      local displayID, displayLabel, displayHelp = option.id, option.label, option.help
      local toggle = CreateFrame("CheckButton", nil, windows.settingsFrame, "UICheckButtonTemplate")
      toggle:SetSize(22, 22)
      toggle:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", option.x, -76)
      toggle.label = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      toggle.label:SetPoint("LEFT", toggle, "RIGHT", 1, 0)
      toggle.label:SetText(displayLabel)
      SetColor(toggle.label, TEXT)
      if toggle.SetHitRectInsets then toggle:SetHitRectInsets(0, -option.width, 0, 0) end
      toggle:SetScript("OnClick", function(self)
        ToggleRouteDisplay(displayID, self:GetChecked() == true)
      end)
      toggle:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine(displayLabel, 1, 1, 1)
        GameTooltip:AddLine(displayHelp, 0.75, 0.8, 0.82, true)
        GameTooltip:Show()
      end)
      toggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
      windows.settingsFrame.routeDisplayToggles[option.id] = toggle
    end

    windows.settingsFrame.nearestVisibilityHeading =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    windows.settingsFrame.nearestVisibilityHeading:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 280, -58)
    windows.settingsFrame.nearestVisibilityHeading:SetText("NEAREST")
    SetColor(windows.settingsFrame.nearestVisibilityHeading, ACCENT)
    windows.settingsFrame.nearestVisibilityToggles = {}
    local nearestVisibilityOptions = {
      {
        id = "nearestHideCompleted",
        label = "Hide completed",
        help = "Hide tasks that are already complete from the Nearest task list.",
      },
      {
        id = "nearestHideFuture",
        label = "Hide future",
        help = "Hide tasks that cannot be done yet from the Nearest task list. When shown, future tasks remain faded and disabled.",
      },
    }
    for optionIndex, option in ipairs(nearestVisibilityOptions) do
      local toggle = CreateFrame("CheckButton", nil, windows.settingsFrame, "UICheckButtonTemplate")
      toggle:SetSize(22, 22)
      toggle:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 280,
        -76 - (optionIndex - 1) * 28)
      toggle.label = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      toggle.label:SetPoint("LEFT", toggle, "RIGHT", 1, 0)
      toggle.label:SetText(option.label)
      SetColor(toggle.label, TEXT)
      if toggle.SetHitRectInsets then toggle:SetHitRectInsets(0, -110, 0, 0) end
      toggle:SetScript("OnClick", function(self)
        local db = read.Settings()
        db[option.id] = self:GetChecked() == true
        if ToDo.RouteSettings.NormalizeTaskListOrdering(db.taskListOrdering) == "nearest"
          and type(ToDo.SetTaskListOrdering) == "function" then
          local refreshed, reason = ToDo.SetTaskListOrdering("nearest")
          if refreshed == false then
            SetStatus(reason or "Nearest task list could not be refreshed.")
            return
          end
        end
        SetStatus(option.label .. (db[option.id] and " enabled." or " disabled."))
      end)
      toggle:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine(option.label, 1, 1, 1)
        GameTooltip:AddLine(option.help, 0.75, 0.8, 0.82, true)
        GameTooltip:Show()
      end)
      toggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
      windows.settingsFrame.nearestVisibilityToggles[option.id] = toggle
    end

    windows.settingsFrame.autoOpenToggle = CreateFrame("CheckButton", nil, windows.settingsFrame, "UICheckButtonTemplate")
    windows.settingsFrame.autoOpenToggle:SetSize(22, 22)
    windows.settingsFrame.autoOpenToggle:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -104)
    windows.settingsFrame.autoOpenToggle.label = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.autoOpenToggle.label:SetPoint("LEFT", windows.settingsFrame.autoOpenToggle, "RIGHT", 1, 0)
    windows.settingsFrame.autoOpenToggle.label:SetText("Open task list on login")
    SetColor(windows.settingsFrame.autoOpenToggle.label, TEXT)
    if windows.settingsFrame.autoOpenToggle.SetHitRectInsets then
      windows.settingsFrame.autoOpenToggle:SetHitRectInsets(0, -180, 0, 0)
    end
    windows.settingsFrame.autoOpenToggle:SetScript("OnClick", function(self)
      local db = read.Settings()
      db.openOnLogin = self:GetChecked() == true
      SetStatus(db.openOnLogin
        and "The task list will open and load nearest tasks on login/reload."
        or "The task list will not open or load automatically on login/reload.")
    end)
    windows.settingsFrame.autoOpenToggle:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Open task list on login", 1, 1, 1)
      GameTooltip:AddLine("When enabled, Task List opens and loads all enabled tasks in nearest-first order after the player enters the world. Build a route separately when you want navigation.", 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.autoOpenToggle:SetScript("OnLeave", function() GameTooltip:Hide() end)

    windows.settingsFrame.autoLoadCatalogsToggle = CreateFrame(
      "CheckButton", nil, windows.settingsFrame, "UICheckButtonTemplate")
    windows.settingsFrame.autoLoadCatalogsToggle:SetSize(22, 22)
    windows.settingsFrame.autoLoadCatalogsToggle:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -132)
    windows.settingsFrame.autoLoadCatalogsToggle.label = windows.settingsFrame:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.autoLoadCatalogsToggle.label:SetPoint(
      "LEFT", windows.settingsFrame.autoLoadCatalogsToggle, "RIGHT", 1, 0)
    windows.settingsFrame.autoLoadCatalogsToggle.label:SetText("Load catalogs automatically")
    SetColor(windows.settingsFrame.autoLoadCatalogsToggle.label, TEXT)
    if windows.settingsFrame.autoLoadCatalogsToggle.SetHitRectInsets then
      windows.settingsFrame.autoLoadCatalogsToggle:SetHitRectInsets(0, -180, 0, 0)
    end
    windows.settingsFrame.autoLoadCatalogsToggle:SetScript("OnClick", function(self)
      local db = read.Settings()
      db.autoLoadCatalogs = self:GetChecked() == true
      if db.autoLoadCatalogs then
        local routeAnalysis = ToDo.RouteAnalysis
        local buildState = type(routeAnalysis) == "table"
          and type(routeAnalysis.GetBuildState) == "function"
          and routeAnalysis.GetBuildState() or {}
        if buildState.active
          and type(routeAnalysis.CancelBuildForSettingsChange) == "function" then
          routeAnalysis.CancelBuildForSettingsChange(
            "Catalog settings changed. Build a new route after catalogs load.")
          ToDo.RouteStaleness.MarkForCurrentRoute(
            "Catalog loading settings changed; reload tasks before rebuilding.",
            "Catalog settings changed")
        end
        local catalog = ToDo.MasterDataCatalog
        if type(catalog) ~= "table" or type(catalog.Initialize) ~= "function" then
          SetStatus("Catalog auto-load is enabled, but the catalog loader is unavailable.")
          return
        end
        local loaded, reason = catalog.Initialize()
        if not loaded then
          SetStatus("Catalog load failed: " .. tostring(reason))
          return
        end
        SetStatus("Catalog auto-load is enabled.")
      else
        SetStatus("Catalog auto-load is disabled; use Load all in Task Explorer.")
      end
    end)
    windows.settingsFrame.autoLoadCatalogsToggle:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Load catalogs automatically", 1, 1, 1)
      GameTooltip:AddLine(
        "When disabled, master catalogs are loaded only from Task Explorer's Load all button.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.autoLoadCatalogsToggle:SetScript(
      "OnLeave", function() GameTooltip:Hide() end)

    local function applySearchMinutes(edit)
      local db = read.Settings()
      db.goalSearchMinutes = ToDo.RouteSettings.NormalizeGoalSearchMinutes(
        tonumber(edit:GetText()) or db.goalSearchMinutes)
      edit:SetText(tostring(db.goalSearchMinutes))
      edit:ClearFocus()
    end
    windows.settingsFrame.searchMinutesLabel =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.searchMinutesLabel:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 16, -164)
    windows.settingsFrame.searchMinutesLabel:SetText("Route search time limit")
    SetColor(windows.settingsFrame.searchMinutesLabel, TEXT)
    windows.settingsFrame.searchMinutesInput = CreateFrame("EditBox", nil,
      windows.settingsFrame, "InputBoxTemplate")
    windows.settingsFrame.searchMinutesInput:SetSize(36, 18)
    windows.settingsFrame.searchMinutesInput:SetPoint(
      "LEFT", windows.settingsFrame.searchMinutesLabel, "RIGHT", 10, 0)
    windows.settingsFrame.searchMinutesInput:SetAutoFocus(false)
    windows.settingsFrame.searchMinutesInput:SetNumeric(true)
    windows.settingsFrame.searchMinutesInput:SetMaxLetters(3)
    windows.settingsFrame.searchMinutesInput:SetScript("OnEnterPressed", applySearchMinutes)
    windows.settingsFrame.searchMinutesInput:SetScript("OnEditFocusLost", applySearchMinutes)
    windows.settingsFrame.searchMinutesInput:SetScript("OnEscapePressed", function(edit)
      edit:SetText(tostring(read.Settings().goalSearchMinutes))
      edit:ClearFocus()
    end)
    windows.settingsFrame.searchMinutesInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Route search time limit", 1, 1, 1)
      GameTooltip:AddLine(string.format(
        "Minutes the in-game goal search keeps improving the route before it stops with the best route found. 0 means no limit. Changes apply to a running search. Default: %d.",
        ToDo.RouteSettings.DEFAULT_GOAL_SEARCH_MINUTES), 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.searchMinutesInput:SetScript(
      "OnLeave", function() GameTooltip:Hide() end)
    windows.settingsFrame.searchMinutesSuffix =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.searchMinutesSuffix:SetPoint(
      "LEFT", windows.settingsFrame.searchMinutesInput, "RIGHT", 6, 0)
    windows.settingsFrame.searchMinutesSuffix:SetText("minutes (0 = no limit)")
    SetColor(windows.settingsFrame.searchMinutesSuffix, MUTED)

    local function areaSweepText()
      return tostring(read.Settings().areaSweepYards
        or ToDo.GoalPlanner.DEFAULT_AREA_SWEEP_YARDS)
    end
    local function applyAreaSweep(edit)
      local db = read.Settings()
      local value = ToDo.RouteSettings.NormalizeAreaSweepYards(edit:GetText())
      if value then db.areaSweepYards = value end
      edit:SetText(areaSweepText())
      edit:ClearFocus()
    end
    windows.settingsFrame.areaSweepLabel =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.areaSweepLabel:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 16, -188)
    windows.settingsFrame.areaSweepLabel:SetText("Area sweep size")
    SetColor(windows.settingsFrame.areaSweepLabel, TEXT)
    windows.settingsFrame.areaSweepInput = CreateFrame("EditBox", nil,
      windows.settingsFrame, "InputBoxTemplate")
    windows.settingsFrame.areaSweepInput:SetSize(42, 18)
    windows.settingsFrame.areaSweepInput:SetPoint(
      "LEFT", windows.settingsFrame.areaSweepLabel, "RIGHT", 10, 0)
    windows.settingsFrame.areaSweepInput:SetAutoFocus(false)
    windows.settingsFrame.areaSweepInput:SetNumeric(true)
    windows.settingsFrame.areaSweepInput:SetMaxLetters(4)
    windows.settingsFrame.areaSweepInput:SetScript("OnEnterPressed", applyAreaSweep)
    windows.settingsFrame.areaSweepInput:SetScript("OnEditFocusLost", applyAreaSweep)
    windows.settingsFrame.areaSweepInput:SetScript("OnEscapePressed", function(edit)
      edit:SetText(areaSweepText())
      edit:ClearFocus()
    end)
    windows.settingsFrame.areaSweepInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Area sweep size", 1, 1, 1)
      GameTooltip:AddLine(string.format(
        "With task grouping on, the route treats pickups, objectives and hand-ins chained within this distance of each other (up to four times it from the first) as one area, done nearest-first. The search then only decides the order of areas. Applies to the next route build. Range: 1-%d yd. Default: %d.",
        ToDo.RouteSettings.MAX_AREA_SWEEP_YARDS, ToDo.GoalPlanner.DEFAULT_AREA_SWEEP_YARDS),
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.areaSweepInput:SetScript(
      "OnLeave", function() GameTooltip:Hide() end)
    windows.settingsFrame.areaSweepSuffix =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.areaSweepSuffix:SetPoint(
      "LEFT", windows.settingsFrame.areaSweepInput, "RIGHT", 6, 0)
    windows.settingsFrame.areaSweepSuffix:SetText("yards")
    SetColor(windows.settingsFrame.areaSweepSuffix, MUTED)

    local function dangerRadiusText()
      return tostring(ToDo.RouteSettings.NormalizeDangerRadiusYards(
        read.Settings().dangerRadiusYards))
    end
    local function applyDangerRadius(edit)
      local db = read.Settings()
      local value = tonumber(edit:GetText())
      if value then
        db.dangerRadiusYards = ToDo.RouteSettings.NormalizeDangerRadiusYards(value)
      end
      edit:SetText(dangerRadiusText())
      edit:ClearFocus()
    end
    windows.settingsFrame.dangerRadiusLabel =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.dangerRadiusLabel:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 16, -212)
    windows.settingsFrame.dangerRadiusLabel:SetText("Danger radius")
    SetColor(windows.settingsFrame.dangerRadiusLabel, TEXT)
    windows.settingsFrame.dangerRadiusInput = CreateFrame("EditBox", nil,
      windows.settingsFrame, "InputBoxTemplate")
    windows.settingsFrame.dangerRadiusInput:SetSize(42, 18)
    windows.settingsFrame.dangerRadiusInput:SetPoint(
      "LEFT", windows.settingsFrame.dangerRadiusLabel, "RIGHT", 10, 0)
    windows.settingsFrame.dangerRadiusInput:SetAutoFocus(false)
    windows.settingsFrame.dangerRadiusInput:SetNumeric(true)
    windows.settingsFrame.dangerRadiusInput:SetMaxLetters(4)
    windows.settingsFrame.dangerRadiusInput:SetScript("OnEnterPressed", applyDangerRadius)
    windows.settingsFrame.dangerRadiusInput:SetScript("OnEditFocusLost", applyDangerRadius)
    windows.settingsFrame.dangerRadiusInput:SetScript("OnEscapePressed", function(edit)
      edit:SetText(dangerRadiusText())
      edit:ClearFocus()
    end)
    windows.settingsFrame.dangerRadiusInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Danger radius", 1, 1, 1)
      GameTooltip:AddLine(string.format(
        "Books, quest objects and object objectives take the level of the strongest hostile NPC (QuestieDB spawns) within this distance. The whole quest then uses that level for the planning window, and the place costs extra time while you are below it. 0 turns this off. Applies to the next task load or route build. Range: 0-%d yd. Default: %d.",
        ToDo.RouteSettings.MAX_DANGER_RADIUS_YARDS,
        ToDo.RouteSettings.DEFAULT_DANGER_RADIUS_YARDS), 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.dangerRadiusInput:SetScript(
      "OnLeave", function() GameTooltip:Hide() end)
    windows.settingsFrame.dangerRadiusSuffix =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.dangerRadiusSuffix:SetPoint(
      "LEFT", windows.settingsFrame.dangerRadiusInput, "RIGHT", 6, 0)
    windows.settingsFrame.dangerRadiusSuffix:SetText("yards (0 = off)")
    SetColor(windows.settingsFrame.dangerRadiusSuffix, MUTED)

    windows.settingsFrame.sourceHeading = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    windows.settingsFrame.sourceHeading:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -132)
    windows.settingsFrame.sourceHeading:SetText("GOAL FILTERS")
    SetColor(windows.settingsFrame.sourceHeading, ACCENT)
    windows.settingsFrame.sourceScroll = CreateFrame("ScrollFrame", nil, windows.settingsFrame, "UIPanelScrollFrameTemplate")
    windows.settingsFrame.sourceContent = CreateFrame("Frame", nil, windows.settingsFrame.sourceScroll)
    windows.settingsFrame.sourceContent:SetSize(320, 1)
    windows.settingsFrame.sourceScroll:SetScrollChild(windows.settingsFrame.sourceContent)
    windows.settingsFrame.questObjectiveClusterHeading =
      windows.settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    SetColor(windows.settingsFrame.questObjectiveClusterHeading, ACCENT)
    windows.settingsFrame.questObjectiveClusterLabel =
      windows.settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    SetColor(windows.settingsFrame.questObjectiveClusterLabel, MUTED)
    windows.settingsFrame.questObjectiveClusterInput = CreateFrame("EditBox", nil,
      windows.settingsFrame.sourceContent, "InputBoxTemplate")
    windows.settingsFrame.questObjectiveClusterInput:SetSize(42, 18)
    windows.settingsFrame.questObjectiveClusterInput:SetAutoFocus(false)
    windows.settingsFrame.questObjectiveClusterInput:SetNumeric(true)
    windows.settingsFrame.questObjectiveClusterInput:SetMaxLetters(4)
    windows.settingsFrame.questObjectiveClusterInput:SetScript(
      "OnEnterPressed", ToDo.QuestObjectiveProgress.ApplyClusterRadius)
    windows.settingsFrame.questObjectiveClusterInput:SetScript(
      "OnEditFocusLost", ToDo.QuestObjectiveProgress.ApplyClusterRadius)
    windows.settingsFrame.questObjectiveClusterInput:SetScript("OnEscapePressed", function(edit)
      local db = read.Settings()
      edit:SetText(tostring(db.questObjectiveClusterRadius))
      edit:ClearFocus()
    end)
    windows.settingsFrame.questObjectiveClusterInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Quest objective location clustering", 1, 1, 1)
      GameTooltip:AddLine(
        "Groups objective locations within this distance into one representative route point. Set to 0 to disable. Range: 0-1000 yd. Default: 50.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.questObjectiveClusterInput:SetScript(
      "OnLeave", function() GameTooltip:Hide() end)
    windows.settingsFrame.questObjectiveClusterSuffix =
      windows.settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.questObjectiveClusterSuffix:SetText("yards")
    SetColor(windows.settingsFrame.questObjectiveClusterSuffix, MUTED)

    windows.settingsFrame.availableQuestDebugButton =
      CreateFrame("Button", nil, windows.settingsFrame.sourceContent, "UIPanelButtonTemplate")
    windows.settingsFrame.availableQuestDebugButton:SetScript("OnClick", function()
      local sourceTaskCountRefreshRunning = read.IsSourceRefreshRunning()
      if windows.frame.buildingRoute or sourceTaskCountRefreshRunning then return end
      InvalidateSourceTaskCounts()
      ToDo.AvailableQuest.diagnosticsRequested = true
      ToDo.AvailableQuest.OpenDiagnostics("Collecting available quest diagnostics...")
      SetStatus("Collecting available quest diagnostics...")
      StartSourceTaskCountRefresh()
      RenderOpenWindows()
    end)
    windows.settingsFrame.availableQuestDebugButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Available quest diagnostics", 1, 1, 1)
      GameTooltip:AddLine("Collects a copyable log of Questie starter records and why their coordinates could not be used.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.availableQuestDebugButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

    windows.settingsFrame.fakeWoWStateHeading =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    windows.settingsFrame.fakeWoWStateHeading:SetText("FAKEWOW TEST STATE")
    SetColor(windows.settingsFrame.fakeWoWStateHeading, ACCENT)
    windows.settingsFrame.fakeWoWStateDescription =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.fakeWoWStateDescription:SetJustifyH("LEFT")
    windows.settingsFrame.fakeWoWStateDescription:SetWordWrap(true)
    SetColor(windows.settingsFrame.fakeWoWStateDescription, MUTED)
    windows.settingsFrame.fakeWoWStateButton =
      CreateFrame("Button", nil, windows.settingsFrame, "UIPanelButtonTemplate")
    windows.settingsFrame.fakeWoWStateButton:SetText("Capture FakeWoW state")
    windows.settingsFrame.fakeWoWStateButton:SetScript("OnClick", function()
      local snapshot, captureError = CaptureCharacterSnapshot(true)
      if not snapshot then
        SetStatus("FakeWoW state export failed: " .. tostring(captureError))
        return
      end
      local encoded, encodeError = ToDo.FakeWoWState.Encode(snapshot)
      if not encoded then
        SetStatus("FakeWoW state export failed: " .. tostring(encodeError))
        return
      end
      windows.settingsFrame.fakeWoWStateEditBox.lastText = encoded
      windows.settingsFrame.fakeWoWStateEditBox:SetText(encoded)
      windows.settingsFrame.fakeWoWStateEditBox:SetFocus()
      windows.settingsFrame.fakeWoWStateEditBox:HighlightText()
      SetStatus("FakeWoW state captured. Copy the selected text into a file for offline tests.")
    end)
    windows.settingsFrame.fakeWoWStateEditBox =
      CreateFrame("EditBox", nil, windows.settingsFrame, "InputBoxTemplate")
    windows.settingsFrame.fakeWoWStateEditBox:SetMultiLine(true)
    windows.settingsFrame.fakeWoWStateEditBox:SetAutoFocus(false)
    windows.settingsFrame.fakeWoWStateEditBox:SetFontObject(ChatFontNormal)
    windows.settingsFrame.fakeWoWStateEditBox:SetMaxLetters(0)
    windows.settingsFrame.fakeWoWStateEditBox:SetJustifyH("LEFT")
    windows.settingsFrame.fakeWoWStateEditBox:SetJustifyV("TOP")
    windows.settingsFrame.fakeWoWStateEditBox:SetTextInsets(6, 6, 6, 6)
    windows.settingsFrame.fakeWoWStateEditBox:SetText("No state export captured.")
    windows.settingsFrame.fakeWoWStateEditBox.lastText = "No state export captured."
    windows.settingsFrame.fakeWoWStateEditBox:SetScript("OnEscapePressed",
      function(editBox) editBox:ClearFocus() end)
    windows.settingsFrame.fakeWoWStateEditBox:SetScript("OnTextChanged", function(editBox, userInput)
      if userInput then
        editBox:SetText(editBox.lastText)
        editBox:HighlightText()
      end
    end)
    windows.settingsFrame.fakeWoWStateEditBox:SetScript("OnEditFocusGained",
      function(editBox) editBox:HighlightText() end)
    windows.settingsFrame.fakeWoWStateEditBox:SetScript("OnMouseUp",
      function(editBox) editBox:HighlightText() end)

    windows.settingsFrame.availableQuestBlacklistHeading =
      windows.settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    SetColor(windows.settingsFrame.availableQuestBlacklistHeading, ACCENT)
    windows.settingsFrame.availableQuestBlacklistEmpty =
      windows.settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.availableQuestBlacklistEmpty:SetJustifyH("LEFT")
    windows.settingsFrame.availableQuestBlacklistEmpty:SetWordWrap(true)
    SetColor(windows.settingsFrame.availableQuestBlacklistEmpty, MUTED)
    windows.settingsFrame.availableQuestBlacklistRows = {}
    windows.settingsFrame.classSkillBlacklistHeading =
      windows.settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    SetColor(windows.settingsFrame.classSkillBlacklistHeading, ACCENT)
    windows.settingsFrame.classSkillBlacklistEmpty =
      windows.settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.classSkillBlacklistEmpty:SetJustifyH("LEFT")
    windows.settingsFrame.classSkillBlacklistEmpty:SetWordWrap(true)
    SetColor(windows.settingsFrame.classSkillBlacklistEmpty, MUTED)
    windows.settingsFrame.classSkillBlacklistRows = {}

    windows.settingsFrame.routeButton = CreateFrame("Button", nil, windows.settingsFrame, "UIPanelButtonTemplate")
    windows.settingsFrame.routeButton:SetSize(160, 28)
    windows.settingsFrame.routeButton:SetText("Build route")
    windows.settingsFrame.routeButton:SetScript("OnClick", function(self)
      if windows.frame.buildingRoute then
        local routeAnalysis = ToDo.RouteAnalysis
        local buildState = type(routeAnalysis) == "table"
          and type(routeAnalysis.GetBuildState) == "function"
          and routeAnalysis.GetBuildState() or {}
        local action = type(routeAnalysis) == "table"
          and (buildState.paused and routeAnalysis.ResumeBuild or routeAnalysis.PauseBuild)
        if type(action) == "function" then
          local changed, changeError = action()
          if changed == false then
            SetStatus(tostring(changeError or "Could not change route build state."))
          end
        end
        return
      end
      windows.frame:Show()
      windows.frame:Raise()
      BuildRoute(false, nil, "Manual build")
    end)
    windows.settingsFrame.autoRebuildToggle = CreateFrame("CheckButton", nil, windows.settingsFrame,
      "UICheckButtonTemplate")
    windows.settingsFrame.autoRebuildToggle:SetSize(22, 22)
    windows.settingsFrame.autoRebuildToggle.label =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.autoRebuildToggle.label:SetPoint("LEFT",
      windows.settingsFrame.autoRebuildToggle, "RIGHT", 1, 0)
    windows.settingsFrame.autoRebuildToggle.label:SetText("Auto")
    SetColor(windows.settingsFrame.autoRebuildToggle.label, TEXT)
    if windows.settingsFrame.autoRebuildToggle.SetHitRectInsets then
      windows.settingsFrame.autoRebuildToggle:SetHitRectInsets(0, -34, 0, 0)
    end
    windows.settingsFrame.autoRebuildToggle:SetScript("OnClick", function(self)
      if not ToDo.RouteAutoRebuild.SetEnabled(self:GetChecked() == true) then
        self:SetChecked(false)
        return
      end
      SetStatus(ToDo.RouteAutoRebuild.IsEnabled()
        and "Automatic route rebuilds are enabled."
        or "Automatic route rebuilds are off. Game events will not rebuild the route; click Build route to refresh it.")
    end)
    windows.settingsFrame.autoRebuildToggle:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Automatic route rebuilds", 1, 1, 1)
      GameTooltip:AddLine("The route order stays fixed after it is built. Game events update objective progress and hide completed tasks; this setting controls whether other task-source changes trigger an automatic refresh.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.autoRebuildToggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
    windows.settingsFrame.status = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.status:SetPoint("BOTTOMLEFT", windows.settingsFrame, "BOTTOMLEFT", 14, 8)
    windows.settingsFrame.status:SetPoint("RIGHT", windows.settingsFrame, "RIGHT", -14, 0)
    windows.settingsFrame.status:SetHeight(28)
    windows.settingsFrame.status:SetJustifyH("LEFT")
    windows.settingsFrame.status:SetWordWrap(true)
    windows.settingsFrame.status:SetText(windows.frame.status and windows.frame.status:GetText() or "")
    SetColor(windows.settingsFrame.status, MUTED)
    windows.settingsFrame.refinementProgress = CreateFrame("StatusBar", nil, windows.settingsFrame)
    windows.settingsFrame.refinementProgress:SetPoint("BOTTOMLEFT", windows.settingsFrame, "BOTTOMLEFT", 12, 40)
    windows.settingsFrame.refinementProgress:SetPoint("BOTTOMRIGHT", windows.settingsFrame, "BOTTOMRIGHT", -12, 40)
    windows.settingsFrame.refinementProgress:SetHeight(4)
    windows.settingsFrame.refinementProgress:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    windows.settingsFrame.refinementProgress:SetStatusBarColor(ACCENT[1], ACCENT[2], ACCENT[3], 0.9)
    windows.settingsFrame.refinementProgress:SetMinMaxValues(0, 1)
    windows.settingsFrame.refinementProgress:SetValue(0)
    windows.settingsFrame.refinementProgress.bg = windows.settingsFrame.refinementProgress:CreateTexture(
      nil, "BACKGROUND")
    windows.settingsFrame.refinementProgress.bg:SetAllPoints()
    windows.settingsFrame.refinementProgress.bg:SetColorTexture(0.07, 0.09, 0.12, 0.9)
    windows.settingsFrame.refinementProgress:Hide()
    if ToDo.RouteProgress.orderingActive then
      ToDo.RouteProgress.SetOrdering(
        ToDo.RouteProgress.orderingCompleted, ToDo.RouteProgress.orderingTotal)
    elseif ToDo.RouteProgress.travelModelActive then
      ToDo.RouteProgress.SetTravelModel(
        ToDo.RouteProgress.travelModelCompleted, ToDo.RouteProgress.travelModelTotal)
    end

    windows.settingsFrame.Render = RenderSettings
    windows.settingsFrame:SetScript("OnSizeChanged", RenderSettings)
    windows.settingsFrame:Hide()
    UISpecialFrames = UISpecialFrames or {}
    UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerSettingsFrame"
    RenderSettings()
  end

  OpenSettingsWindow = function()
    if not windows.frame then CreateWindow() end
    if not windows.settingsFrame then CreateSettingsWindow() end
    windows.settingsFrame:Show()
    windows.settingsFrame:Raise()
    RenderSettings()
  end

  ToggleSettingsWindow = function()
    if windows.settingsFrame and windows.settingsFrame:IsShown() then
      windows.settingsFrame:Hide()
    else
      OpenSettingsWindow()
    end
  end

  local function SaveLauncherPosition()
    local db = read.Settings()
    if not (windows.launcher and db) then return end
    local left, bottom = windows.launcher:GetLeft(), windows.launcher:GetBottom()
    if Number(left) and Number(bottom) then db.launcher = { left = left, bottom = bottom } end
  end

  local function PlaceLauncher()
    local db = read.Settings()
    windows.launcher:ClearAllPoints()
    local saved = db and db.launcher
    if type(saved) == "table" and Number(saved.left) and Number(saved.bottom) then
      windows.launcher:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", saved.left, saved.bottom)
    elseif Minimap then
      windows.launcher:SetPoint("TOPRIGHT", Minimap, "BOTTOMRIGHT", -4, -4)
    else
      windows.launcher:SetPoint("CENTER", UIParent, "CENTER", 220, 0)
    end
  end

  local function ToggleWindow()
    if not windows.frame then CreateWindow() end
    if windows.frame:IsShown() then
      windows.frame:Hide()
    else
      windows.frame:Show()
      windows.frame:Raise()
      local taskListMode = type(read.IsTaskListMode) == "function"
        and read.IsTaskListMode() == true
      if #read.Route() == 0 and not taskListMode and not windows.frame.buildingRoute
        and type(LoadTaskList) == "function" then
        LoadTaskList()
      end
      Render()
    end
  end

  local function CreateLauncher()
    windows.launcher = CreateFrame("Button", "ToDoTrackerMinimapButton", UIParent)
    windows.launcher:SetSize(28, 28)
    windows.launcher:SetFrameStrata("MEDIUM")
    windows.launcher:SetClampedToScreen(true)
    windows.launcher:SetMovable(true)
    windows.launcher:RegisterForClicks("LeftButtonUp")
    windows.launcher:RegisterForDrag("RightButton")
    windows.launcher:SetScript("OnClick", function()
      if type(IsShiftKeyDown) == "function" and IsShiftKeyDown() then
        ToggleSettingsWindow()
      else
        ToggleWindow()
      end
    end)
    windows.launcher:SetScript("OnDragStart", function(self) self:StartMoving() end)
    windows.launcher:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); SaveLauncherPosition(); PlaceLauncher() end)
    windows.launcher.bg = windows.launcher:CreateTexture(nil, "BACKGROUND")
    windows.launcher.bg:SetTexture("Interface\\Buttons\\UI-Quickslot2")
    windows.launcher.bg:SetAllPoints()
    windows.launcher.icon = windows.launcher:CreateTexture(nil, "ARTWORK")
    windows.launcher.icon:SetTexture("Interface\\Icons\\INV_Misc_Map_01")
    windows.launcher.icon:SetSize(18, 18)
    windows.launcher.icon:SetPoint("CENTER")
    windows.launcher.highlight = windows.launcher:CreateTexture(nil, "HIGHLIGHT")
    windows.launcher.highlight:SetTexture("Interface\\Buttons\\ButtonHilight-Square")
    windows.launcher.highlight:SetAllPoints()
    windows.launcher:SetHighlightTexture(windows.launcher.highlight)
    windows.launcher:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_LEFT")
      GameTooltip:AddLine("Task List", 1, 1, 1)
      GameTooltip:AddLine("Click to toggle tasks; Shift-click to toggle settings; right-drag to move.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.launcher:SetScript("OnLeave", function() GameTooltip:Hide() end)
    PlaceLauncher()
  end


  windows.RenderSettings = RenderSettings
  windows.CreateWindow = CreateWindow
  windows.CreateLauncher = CreateLauncher
  windows.UpdateHeader = UpdateHeader
  windows.PlaceWindow = PlaceWindow
  windows.PlaceSettingsWindow = PlaceSettingsWindow
  windows.PlaceLauncher = PlaceLauncher
  windows.ToggleWindow = ToggleWindow
end
