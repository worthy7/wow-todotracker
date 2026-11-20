local _, ToDo = ...

if type(setfenv) == "function" then setfenv(1, ToDo.Ports.Environment()) end

ToDo.AttachPlannerWindows = function(windows, read, actions)
  local Number = actions.Number
  local SelectedQuestIDs = actions.SelectedQuestIDs
  local RouteToStep = actions.RouteToStep
  local SetStatus = actions.SetStatus
  local InvalidateSourceTaskCounts = actions.InvalidateSourceTaskCounts
  local BuildRoute = actions.BuildRoute
  local StepLocation = actions.StepLocation
  local RenderOpenWindows = actions.RenderOpenWindows
  local StartSourceTaskCountRefresh = actions.StartSourceTaskCountRefresh
  local HasWorldPoint = actions.HasWorldPoint
  local CountUnmappedRows = actions.CountUnmappedRows
  local TaskSourceIcon = actions.TaskSourceIcon
  local TaskSourceLabel = actions.TaskSourceLabel
  local DurationText = actions.DurationText
  local ToggleRouteDisplay = actions.ToggleRouteDisplay
  local CycleQuestObjectiveFallback = actions.CycleQuestObjectiveFallback
  local CaptureCharacterSnapshot = actions.CaptureCharacterSnapshot

  local MIN_WIDTH, MIN_HEIGHT = 340, 420
  local MAX_WIDTH, MAX_HEIGHT = 620, 820
  local SETTINGS_WIDTH, SETTINGS_HEIGHT = 390, 640

  local ACCENT = { 0.56, 0.74, 0.72 }
  local TEXT = { 0.93, 0.94, 0.95 }
  local MUTED = { 0.62, 0.67, 0.71 }

  local RenderSettings
  local CreateSettingsWindow
  local OpenSettingsWindow
  local ToggleSettingsWindow
  local rows = {}
  local routeGapRows = {}
  local routeStartGapRow
  local routeTravelRows = {}

  local unmappedExpanded = false

  local routeStartGapElapsed = 0

  local function SetColor(region, color)
    region:SetTextColor(color[1], color[2], color[3])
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
      and string.format("%d objectives · %d turn-ins%s", #objectiveIDs, #turnInIDs,
        (excluded > 0 and string.format(" · %d too high", excluded) or "")
          .. (excludedDungeons > 0 and string.format(" · %d dungeons excluded", excludedDungeons) or "")
          .. (dungeonUnknown > 0 and string.format(" · %d dungeon checks unavailable", dungeonUnknown) or "")
          .. (pvpUnclassified > 0 and string.format(" · %d PvP tags unavailable", pvpUnclassified) or "")
          .. (partial and " · partial" or ""))
      or reason)
  end


  local function NewTaskRow(parent)
    local db = read.Settings()
    local row = CreateFrame("Frame", nil, parent)
    row:EnableMouse(true)
    row:SetHeight(58)
    row:SetScript("OnEnter", function(self)
      ToDo.QuestOpening.ShowStepTooltip(self, self.step)
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()
    row.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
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
    row.navButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.navButton:SetSize(42, 18)
    row.navButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -5)
    row.navButton:SetText("Nav")
    row.navButton:SetScript("OnClick", function(self)
      local taskRow = self:GetParent()
      ToDo.LogDiagnostic("Nav button", "Handler fired for step "
        .. tostring(taskRow.stepIndex) .. ".")
      local routed, message = RouteToStep(taskRow.stepIndex)
      if not routed then
        SetStatus(message)
        return
      end
      SetStatus(string.format("Navigation target updated to step %d: %s. %s",
        taskRow.stepIndex, tostring(taskRow.step.questTitle or "Task"), tostring(message)))
    end)
    row.navButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      local step = self:GetParent().step
      if step and step.futureUntilAccepted then
        GameTooltip:AddLine("Future quest objective", 1, 1, 1)
        GameTooltip:AddLine("Available after accepting this quest.",
          0.75, 0.8, 0.82, true)
      elseif step and step.kind == "objective" and step.futureQuestStage then
        GameTooltip:AddLine("Future quest objective", 1, 1, 1)
        GameTooltip:AddLine("This item can be collected before accepting the quest.",
          0.75, 0.8, 0.82, true)
      elseif self:GetParent().step and self:GetParent().step.futureTurnIn then
        GameTooltip:AddLine("Future quest hand-in", 1, 1, 1)
        GameTooltip:AddLine("Available after all quest objectives are complete.",
          0.75, 0.8, 0.82, true)
      else
        GameTooltip:AddLine("Navigate to this task", 1, 1, 1)
        GameTooltip:AddLine("Updates the enabled route displays to this task.",
          0.75, 0.8, 0.82, true)
      end
      GameTooltip:Show()
    end)
    row.navButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.questButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.questButton:SetSize(48, 18)
    row.questButton:SetText("Quest")
    row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -52, -5)
    row.questButton:SetScript("OnClick", function(self)
      local step = self:GetParent().step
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
    row.blacklistButton = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.blacklistButton:SetSize(64, 18)
    row.blacklistButton:SetText("Ignore")
    row.blacklistButton:SetScript("OnClick", function(self)
      local db = read.Settings()
      if not db then return end
      local step = self:GetParent().step
      if type(step) ~= "table" then
        SetStatus("This task cannot be ignored.")
        return
      end
      local blacklist, itemID, title, source
      if step.kind == "availableQuest" then
        itemID = tonumber(step.questID)
        blacklist = "availableQuestBlacklist"
        source = "Available quest"
        title = step.questTitle
      elseif step.kind == "classSkill" then
        itemID = tonumber(step.spellID)
        blacklist = "classSkillBlacklist"
        source = "Class skill"
        title = step.questTitle
      else
        SetStatus("This task cannot be ignored.")
        return
      end
      if not Number(itemID) or itemID <= 0 or itemID ~= math.floor(itemID) then
        SetStatus(source .. " has no valid ID to blacklist.")
        return
      end
      title = type(title) == "string" and title ~= "" and title
        or (source .. " #" .. tostring(itemID))
      db[blacklist] = type(db[blacklist]) == "table" and db[blacklist] or {}
      db[blacklist][itemID] = title
      BuildRoute(false, nil, source .. " ignored")
    end)
    row.blacklistButton:SetScript("OnEnter", function(self)
      local step = self:GetParent().step
      local message = type(step) == "table" and step.kind == "classSkill"
        and "This spell will stay ignored until removed in Settings."
        or "This quest will stay ignored until removed in Settings."
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Ignore this task", 1, 1, 1)
      GameTooltip:AddLine(message, 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    row.blacklistButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row.blacklistButton:Hide()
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
    row.category:SetText("TRAVEL TASK")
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
      local boardingName = StepLocation({ point = leg.a })
      local boardingKind = leg.k == "boat" and "Boat dock"
        or leg.k == "zeppelin" and "Zeppelin dock"
        or leg.k == "tram" and "Tram station" or "Flight master"
      local title = boardingKind .. " at " .. boardingName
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
        or leg and leg.k == "tram" and "tram station" or "boarding flight master"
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
        and (windows.frame.routeBuildPauseRequested and "Pausing..."
          or windows.frame.routeBuildPaused and "Resume" or "Pause")
        or type(routeSteps) == "table" and routeSteps.goalSearch
          and "Rebuild route" or "Build route")
      if windows.frame.buildingRoute and windows.frame.routeBuildPauseRequested then
        windows.settingsFrame.routeButton:Disable()
      else
        windows.settingsFrame.routeButton:Enable()
      end
    end
    for id, toggle in pairs(windows.settingsFrame.routeDisplayToggles or {}) do
      toggle:SetChecked(db and db.routeDisplays and db.routeDisplays[id] == true)
      if windows.frame.buildingRoute then toggle:Disable() else toggle:Enable() end
    end
    windows.settingsFrame.autoOpenToggle:SetChecked(db and db.openOnLogin == true)
    windows.settingsFrame.autoRebuildToggle:SetChecked(ToDo.RouteAutoRebuild.IsEnabled())
    windows.settingsFrame.autoLoadCatalogsToggle:SetChecked(db and db.autoLoadCatalogs == true)
    if windows.frame.buildingRoute then windows.settingsFrame.autoOpenToggle:Disable()
    else windows.settingsFrame.autoOpenToggle:Enable() end
    if windows.frame.buildingRoute then windows.settingsFrame.autoLoadCatalogsToggle:Disable()
    else windows.settingsFrame.autoLoadCatalogsToggle:Enable() end

    local sourceWidth = math.max(160, windows.settingsFrame:GetWidth() - 52)
    local refinementSettings = ToDo.WalkRouteRefinement.NormalizeSettings(
      db and db.experimentalWalkRefinement)
    windows.settingsFrame.walkRefinementHeading:ClearAllPoints()
    windows.settingsFrame.walkRefinementHeading:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -164)
    windows.settingsFrame.walkRefinementHeading:SetText("EXPERIMENTAL MAPWISE OPTIMIZER")
    windows.settingsFrame.walkRefinementToggle:ClearAllPoints()
    windows.settingsFrame.walkRefinementToggle:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -182)
    windows.settingsFrame.walkRefinementToggle.label:ClearAllPoints()
    windows.settingsFrame.walkRefinementToggle.label:SetPoint(
      "LEFT", windows.settingsFrame.walkRefinementToggle, "RIGHT", 1, 0)
    windows.settingsFrame.walkRefinementToggle:SetChecked(refinementSettings.enabled == true)
    if windows.frame.buildingRoute then windows.settingsFrame.walkRefinementToggle:Disable()
    else windows.settingsFrame.walkRefinementToggle:Enable() end
    windows.settingsFrame.walkRefinementDescription:ClearAllPoints()
    windows.settingsFrame.walkRefinementDescription:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 17, -207)
    windows.settingsFrame.walkRefinementDescription:SetWidth(sourceWidth - 10)
    windows.settingsFrame.walkRefinementDescription:SetHeight(38)
    for index, key in ipairs({ "minDistance", "maxDistance", "clusterRadius" }) do
      local input = windows.settingsFrame.walkRefinementInputs[key]
      local y = -250 - (index - 1) * 23
      input.label:ClearAllPoints()
      input.label:SetPoint("LEFT", windows.settingsFrame, "TOPLEFT", 17, y - 9)
      input:SetPoint("RIGHT", windows.settingsFrame, "TOPRIGHT", -17, y - 1)
      if not input:HasFocus() then input:SetText(tostring(refinementSettings[key])) end
      if windows.frame.buildingRoute then input:Disable() else input:Enable() end
    end

    windows.settingsFrame.fakeWoWStateHeading:ClearAllPoints()
    windows.settingsFrame.fakeWoWStateHeading:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -326)
    windows.settingsFrame.fakeWoWStateHeading:SetText("FAKEWOW TEST STATE")
    windows.settingsFrame.fakeWoWStateDescription:ClearAllPoints()
    windows.settingsFrame.fakeWoWStateDescription:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -346)
    windows.settingsFrame.fakeWoWStateDescription:SetWidth(sourceWidth)
    windows.settingsFrame.fakeWoWStateDescription:SetHeight(54)
    windows.settingsFrame.fakeWoWStateDescription:SetText(
      "Exports character state and XP, not planner settings, so the same start can be tested with different settings. Character name, realm, and GUID are excluded. Copy to offline/states.json or paste into the web simulator (lua offline\\fakewow_web.lua).")
    windows.settingsFrame.fakeWoWStateButton:ClearAllPoints()
    windows.settingsFrame.fakeWoWStateButton:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -405)
    windows.settingsFrame.fakeWoWStateButton:SetSize(sourceWidth, 24)
    if windows.frame.buildingRoute then windows.settingsFrame.fakeWoWStateButton:Disable()
    else windows.settingsFrame.fakeWoWStateButton:Enable() end
    windows.settingsFrame.fakeWoWStateEditBox:ClearAllPoints()
    windows.settingsFrame.fakeWoWStateEditBox:SetPoint(
      "TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -434)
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

  local function Render()
    local db = read.Settings()
    local routeSteps = read.Route()
    local activeStepIndex = read.ActiveStep()
    local unmappedGroups = read.Unmapped()
    local targeting = ToDo.Targeting
    if type(targeting) == "table" and type(targeting.UpdateSavedMacro) == "function" then
      targeting.UpdateSavedMacro()
    end
    if not windows.frame then return end
    if windows.frame.pauseBuildButton then
      windows.frame.progress:ClearAllPoints()
      windows.frame.progress:SetPoint("TOPLEFT", windows.frame.header, "BOTTOMLEFT", 10, -6)
      if windows.frame.buildingRoute then
        windows.frame.pauseBuildButton:ClearAllPoints()
        windows.frame.pauseBuildButton:SetPoint(
          "TOPRIGHT", windows.frame.header, "BOTTOMRIGHT", -10, -4)
        windows.frame.pauseBuildButton:SetText(windows.frame.routeBuildPauseRequested
          and "Pausing..." or windows.frame.routeBuildPaused and "Resume" or "Pause")
        if windows.frame.routeBuildPauseRequested then
          windows.frame.pauseBuildButton:Disable()
        else
          windows.frame.pauseBuildButton:Enable()
        end
        windows.frame.pauseBuildButton:Show()
        windows.frame.progress:SetPoint("RIGHT", windows.frame.pauseBuildButton, "LEFT", -8, -6)
      else
        windows.frame.pauseBuildButton:Hide()
        windows.frame.progress:SetPoint("RIGHT", windows.frame.header, "BOTTOMRIGHT", -10, -6)
      end
    end
    UpdateHeader()
    StartSourceTaskCountRefresh()
    local routeTravelLegsByStep = {}
    if not windows.frame.buildingRoute and #routeSteps > 0 then
      local firstIndex = math.max(1, math.floor(tonumber(activeStepIndex) or 1))
      while firstIndex <= #routeSteps
        and routeSteps[firstIndex].objectiveSatisfied == true do
        firstIndex = firstIndex + 1
      end
      local firstStep = routeSteps[firstIndex]
      if firstStep then
        local playerOK, playerPoint = pcall(ToDo.WorldContext.Player)
        if playerOK and HasWorldPoint(playerPoint) then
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
    local routeHeadingText, routeEstimateText =
      ToDo.RouteOrdering.FormatRouteHeader(routeSteps, #displaySteps)
    windows.frame.routeEstimate:ClearAllPoints()
    local routeHeaderOffset = ToDo.RouteProgress.goalSearchActive and -104 or -78
    local routeListOffset = ToDo.RouteProgress.goalSearchActive and -122 or -96
    windows.frame.routeEstimate:SetPoint("TOPRIGHT", windows.frame, "TOPRIGHT", -12, routeHeaderOffset)
    windows.frame.routeEstimate:SetText(routeEstimateText or "")
    if routeEstimateText then
      windows.frame.routeEstimate:Show()
    else
      windows.frame.routeEstimate:Hide()
    end
    windows.frame.routeHeading:ClearAllPoints()
    windows.frame.routeHeading:SetPoint("TOPLEFT", windows.frame, "TOPLEFT", 12, routeHeaderOffset)
    if routeEstimateText then
      windows.frame.routeHeading:SetPoint("RIGHT", windows.frame.routeEstimate, "LEFT", -8, 0)
    else
      windows.frame.routeHeading:SetPoint("RIGHT", windows.frame, "RIGHT", -12, 0)
    end
    windows.frame.routeHeading:SetText(routeHeadingText)
    windows.frame.scroll:ClearAllPoints()
    windows.frame.scroll:SetPoint("TOPLEFT", windows.frame, "TOPLEFT", 12, routeListOffset)
    windows.frame.scroll:SetPoint("BOTTOMRIGHT", windows.frame, "BOTTOMRIGHT", -30, 42)

    local width = math.max(180, windows.frame.scroll:GetWidth() - 24)
    windows.frame.content:SetWidth(width)
    local unmappedCount = CountUnmappedRows(unmappedGroups)
    local visibleUnmappedCount = CountUnmappedRows(visibleUnmappedGroups)
    local visibleRouteTaskCount = 0
    for _, step in ipairs(routeSteps) do
      if step.objectiveSatisfied ~= true then
        visibleRouteTaskCount = visibleRouteTaskCount + 1
      end
    end
    local y = 0
    windows.frame.emptyTasks:ClearAllPoints()
    windows.frame.emptyTasks:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -10)
    windows.frame.emptyTasks:SetPoint("RIGHT", windows.frame.content, "RIGHT", -8, 0)
    windows.frame.emptyTasks:SetHeight(36)
    windows.frame.emptyTasks:SetShown(visibleRouteTaskCount == 0 and unmappedCount == 0)
    if visibleRouteTaskCount == 0 and unmappedCount == 0 then
      windows.frame.emptyTasks:SetText(windows.frame.buildingRoute
        and "Building the route. Progress appears below."
        or (#routeSteps > 0 and "All route tasks are complete."
          or "Build a route to see its tasks here."))
      y = 42
    end
    local hasDeferredTasks = false
    for _, group in ipairs(visibleUnmappedGroups) do
      if group.title == "Quest log capacity" then
        hasDeferredTasks = true
        break
      end
    end
    if visibleUnmappedCount > 0 then
      windows.frame.unmappedHeader:ClearAllPoints()
      windows.frame.unmappedHeader:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
      windows.frame.unmappedHeader:SetSize(width, 24)
      windows.frame.unmappedHeader.label:SetText(string.format("%s %s (%d)",
        unmappedExpanded and "[-]" or "[+]",
        hasDeferredTasks and "TASKS NOT IN ROUTE" or "UNMAPPED TASKS",
        visibleUnmappedCount))
      windows.frame.unmappedHeader:Show()
      y = y + 28
      if unmappedExpanded then
        local usedGroups, usedTasks = 0, 0
        for _, group in ipairs(visibleUnmappedGroups) do
          usedGroups = usedGroups + 1
          local groupHeader = windows.frame.unmappedGroupHeaders[usedGroups]
          if not groupHeader then
            groupHeader = windows.frame.content:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            groupHeader:SetJustifyH("LEFT")
            windows.frame.unmappedGroupHeaders[usedGroups] = groupHeader
          end
          groupHeader:ClearAllPoints()
          groupHeader:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -y)
          groupHeader:SetPoint("RIGHT", windows.frame.content, "RIGHT", -8, 0)
          groupHeader:SetHeight(18)
          groupHeader:SetText(string.format("%s (%d)", string.upper(group.title), #group.items))
          SetColor(groupHeader, ACCENT)
          groupHeader:Show()
          y = y + 20

          for _, item in ipairs(group.items) do
            usedTasks = usedTasks + 1
            local row = windows.frame.unmappedTaskRows[usedTasks]
            if not row then
              row = NewTaskRow(windows.frame.content)
              windows.frame.unmappedTaskRows[usedTasks] = row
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
            step.questTitle = step.questTitle or item.title
            row.step = step
            row.stepIndex = nil
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -y)
            local rowWidth = math.max(160, width - 8)
            row:SetWidth(rowWidth)
            row.navButton:Hide()
            row.navButton:SetEnabled(false)
            local blacklistItemID = step.kind == "availableQuest" and tonumber(step.questID)
              or step.kind == "classSkill" and tonumber(step.spellID)
            local blacklistButtonVisible = Number(blacklistItemID)
              and blacklistItemID > 0 and blacklistItemID == math.floor(blacklistItemID)
            row.blacklistButton:SetEnabled(true)
            if blacklistButtonVisible then
              row.blacklistButton:ClearAllPoints()
              row.blacklistButton:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -6, 4)
              row.blacklistButton:Show()
            else
              row.blacklistButton:Hide()
            end
            local questButtonVisible = ToDo.QuestOpening.QuestIDForStep(step) ~= nil
            row.questButton:SetEnabled(true)
            row.questButton:ClearAllPoints()
            if questButtonVisible then
              row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -6, -5)
              row.questButton:Show()
            else
              row.questButton:Hide()
            end
            local rightOffset = questButtonVisible and -58 or -8
            row.kindIcon:ClearAllPoints()
            row.kindIcon:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -8)
            row.kindIcon:SetTexture(TaskSourceIcon(step)
              or "Interface\\Icons\\INV_Misc_QuestionMark")
            row.kindIcon:Show()
            row.category:ClearAllPoints()
            row.category:SetPoint("TOPLEFT", row, "TOPLEFT", 29, -6)
            row.category:SetPoint("RIGHT", row, "RIGHT", rightOffset, 0)
            row.category:SetHeight(14)
            row.category:SetText(step.kind == "unmapped"
              and "UNMAPPED TASK" or TaskSourceLabel(step))
            SetColor(row.category, ACCENT)
            row.title:ClearAllPoints()
            row.title:SetPoint("TOPLEFT", row.category, "BOTTOMLEFT", 0, -2)
            row.title:SetPoint("RIGHT", row, "RIGHT", rightOffset, 0)
            row.title:SetHeight(28)
            row.title:SetText(tostring(step.questTitle))
            SetColor(row.title, TEXT)
            local titleHeight = math.max(18, Number(row.title:GetStringHeight())
              and row.title:GetStringHeight() or 0)
            row.title:SetHeight(titleHeight)
            row.detail:ClearAllPoints()
            row.detail:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -3)
            row.detail:SetPoint("RIGHT", row, "RIGHT", -8, 0)
            SetColor(row.detail, MUTED)
            local detailLines = {}
            local objective = step.kind == "turnin"
              and (step.futureTurnIn and "Future quest hand-in" or "Quest hand-in")
              or step.objectiveText
            if step.futureUntilAccepted and step.kind == "turnin" then
              objective = "Future quest hand-in (after acceptance and objectives)"
            elseif (step.futureUntilAccepted
              or (step.kind == "objective" and step.futureQuestStage))
              and type(objective) == "string" then
              objective = "Future: " .. objective
            end
            if type(objective) == "string" and objective ~= "" then
              detailLines[#detailLines + 1] = "Objective: " .. objective
            end
            if type(step.progressText) == "string" and step.progressText ~= "" then
              detailLines[#detailLines + 1] = "Progress: " .. step.progressText
            end
            AppendVisibleTaskDetails(detailLines, step.details)
            detailLines[#detailLines + 1] = "Why: " .. tostring(item.reason)
            row.detail:SetHeight(#detailLines * 14)
            row.detail:SetText(table.concat(detailLines, "\n"))
            local detailHeight = math.max(14, Number(row.detail:GetStringHeight())
              and row.detail:GetStringHeight() or 0)
            row.detail:SetHeight(detailHeight)
            local rowHeight = math.max(94, 54 + detailHeight)
            if blacklistButtonVisible then rowHeight = rowHeight + 24 end
            row:SetSize(rowWidth, rowHeight)
            row.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
            row:Show()
            y = y + rowHeight + 4
          end
        end
        for index = usedGroups + 1, #windows.frame.unmappedGroupHeaders do
          windows.frame.unmappedGroupHeaders[index]:Hide()
        end
        for index = usedTasks + 1, #windows.frame.unmappedTaskRows do
          windows.frame.unmappedTaskRows[index]:Hide()
        end
      else
        for _, groupHeader in ipairs(windows.frame.unmappedGroupHeaders) do groupHeader:Hide() end
        for _, row in ipairs(windows.frame.unmappedTaskRows) do row:Hide() end
      end
    else
      windows.frame.unmappedHeader:Hide()
      for _, groupHeader in ipairs(windows.frame.unmappedGroupHeaders) do groupHeader:Hide() end
      for _, row in ipairs(windows.frame.unmappedTaskRows) do row:Hide() end
    end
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
    if nextStep then startGapText, startGapLines = ToDo.RouteStartGapText(nextStep) end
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
    for index = 1, #routeSteps do
      if not rows[index] then rows[index] = NewTaskRow(windows.frame.content) end
    end
    local usedTravelRows, usedAfterEntryRows, displayStepIndex, usedGapRows = 0, 0, 1, 0
    local nextVisibleStepIndex, nextVisibleIndex = {}, nil
    for index = #routeSteps, 1, -1 do
      nextVisibleStepIndex[index] = nextVisibleIndex
      if routeSteps[index].objectiveSatisfied ~= true then
        nextVisibleIndex = index
      end
    end
    for index, step in ipairs(routeSteps) do
      if step.objectiveSatisfied == true then
        if rows[index] then rows[index]:Hide() end
      else
      while displaySteps[displayStepIndex]
        and displaySteps[displayStepIndex].type == "travel" do
        local displayStep = displaySteps[displayStepIndex]
        local travel = displayStep.leg
        usedTravelRows = usedTravelRows + 1
        local travelRow = routeTravelRows[usedTravelRows]
        if not travelRow then
          travelRow = NewTravelTaskRow(windows.frame.content)
          routeTravelRows[usedTravelRows] = travelRow
        end
        local isBoat = travel.k == "boat" or travel.k == "zeppelin"
        travelRow.stepIndex = displayStep.stepIndex
        travelRow.leg = travel
        travelRow.kindIcon:SetTexture(isBoat and "Interface\\Icons\\INV_Misc_Boat_01"
          or "Interface\\MINIMAP\\TRACKING\\FlightMaster")
        travelRow.navButton:SetEnabled(true)
        travelRow:ClearAllPoints()
        travelRow:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
        travelRow:SetSize(width, 38)
        travelRow.category:SetText(isBoat and "BOAT TASK"
          or travel.k == "tram" and "TRAM TASK" or "TRAVEL TASK")
        SetColor(travelRow.category, ACCENT)
        local transitVerb = travel.k == "boat" and "Take boat to "
          or travel.k == "zeppelin" and "Take zeppelin to "
          or travel.k == "tram" and "Take tram to " or "Take flight to "
        travelRow.title:SetText(transitVerb .. StepLocation({ point = travel.b }))
        local travelDetails = { "Board at " .. StepLocation({ point = travel.a }) }
        local travelDuration = DurationText(Number(travel.ride) and travel.ride or travel.s)
        if travelDuration then travelDetails[#travelDetails + 1] = "~" .. travelDuration end
        if Number(travel.wait) and travel.wait > 0 then
          local waitDuration = DurationText(travel.wait)
          if waitDuration then travelDetails[#travelDetails + 1] = "wait " .. waitDuration end
        end
        travelRow.detail:SetText(table.concat(travelDetails, " · "))
        travelRow:Show()
        y = y + 42
        displayStepIndex = displayStepIndex + 1
      end
      local taskDisplayStep = displaySteps[displayStepIndex]
      if type(taskDisplayStep) ~= "table" or taskDisplayStep.type ~= "task"
        or taskDisplayStep.stepIndex ~= index then
        error("The typed route display is out of sync with route tasks.")
      end
      step = taskDisplayStep.task
      displayStepIndex = displayStepIndex + 1
      local row = rows[index]
      row.step = step
      row.stepIndex = index
      local questButtonVisible = ToDo.QuestOpening.QuestIDForStep(step) ~= nil
      row.questButton:SetEnabled(true)
      if questButtonVisible then
        row.questButton:ClearAllPoints()
        row.questButton:SetPoint("TOPRIGHT", row, "TOPRIGHT", -52, -5)
        row.questButton:Show()
      else
        row.questButton:Hide()
      end
      row.navButton:SetEnabled(true)
      local actionButtonTextOffset = questButtonVisible and -104 or -52
      row:ClearAllPoints()
      row:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
      local active = index == activeStepIndex
      local icon = TaskSourceIcon(step)
      if icon then
        row.kindIcon:SetTexture(icon)
        row.kindIcon:ClearAllPoints()
        row.kindIcon:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -5)
        row.kindIcon:Show()
      else
        row.kindIcon:Hide()
      end
      row.category:ClearAllPoints()
      row.category:SetPoint("TOPLEFT", row, "TOPLEFT", icon and 27 or 10, -6)
      row.category:SetPoint("RIGHT", row, "RIGHT", actionButtonTextOffset, 0)
      row.category:SetText(TaskSourceLabel(step))
      SetColor(row.category, ACCENT)
      row.title:ClearAllPoints()
      row.title:SetPoint("TOPLEFT", row.category, "BOTTOMLEFT", 0, -1)
      row.title:SetPoint("RIGHT", row, "RIGHT", actionButtonTextOffset, 0)
      row.title:SetHeight(28)
      row.title:SetText(tostring(step.questTitle))
      SetColor(row.title, active and ACCENT or TEXT)
      local titleHeight = math.max(18, Number(row.title:GetStringHeight())
        and row.title:GetStringHeight() or 0)
      row.title:SetHeight(titleHeight)
      row.detail:ClearAllPoints()
      row.detail:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -2)
      row.detail:SetPoint("RIGHT", row, "RIGHT", -8, 0)
      row.detail:SetHeight(40)
      local objective = step.kind == "turnin"
        and (step.futureTurnIn and "Complete objectives, then turn in this quest"
          or "Turn in this quest")
        or tostring(step.objectiveText)
      if step.progressText then objective = objective .. " (" .. step.progressText .. ")" end
      local detailLines = { string.format("%02d. %s", index, objective) }
      AppendVisibleTaskDetails(detailLines, step.details)
      detailLines[#detailLines + 1] =
        ToDo.RouteOrdering.TaskEstimateDescription(step)
      detailLines[#detailLines + 1] = "Location: "
        .. (ToDo.RouteAnalysis.DescribeTaskLocation(step, step.point)
          or StepLocation(step))
      row.detail:SetHeight(math.max(14, #detailLines * 14))
      row.detail:SetText(table.concat(detailLines, "\n"))
      local detailHeight = math.max(14, Number(row.detail:GetStringHeight())
        and row.detail:GetStringHeight() or 0)
      row.detail:SetHeight(detailHeight)
      SetColor(row.detail, MUTED)
      local rowHeight = math.max(76, 31 + titleHeight + detailHeight)
      local blacklistItemID = step.kind == "availableQuest" and tonumber(step.questID)
        or step.kind == "classSkill" and tonumber(step.spellID)
      local blacklistButtonVisible = Number(blacklistItemID)
        and blacklistItemID > 0 and blacklistItemID == math.floor(blacklistItemID)
      if blacklistButtonVisible then rowHeight = rowHeight + 24 end
      row:SetSize(width, rowHeight)
      row.blacklistButton:SetEnabled(true)
      if blacklistButtonVisible then
        row.blacklistButton:ClearAllPoints()
        row.blacklistButton:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -6, 4)
        row.blacklistButton:Show()
      else
        row.blacklistButton:Hide()
      end
      row.bg:SetColorTexture(active and 0.1 or 0.07, active and 0.18 or 0.09,
        active and 0.18 or 0.12, active and 0.82 or 0.72)
      row:Show()
      y = y + rowHeight + 4
      while displaySteps[displayStepIndex]
        and displaySteps[displayStepIndex].type == "unmappedTask"
        and displaySteps[displayStepIndex].stepIndex == index do
        local displayStep = displaySteps[displayStepIndex]
        displayStepIndex = displayStepIndex + 1
        local item = displayStep.item or {}
        local followUp = type(item.task) == "table" and item.task or {}
        usedAfterEntryRows = usedAfterEntryRows + 1
        local followUpRow = windows.frame.dungeonFollowUpRows[usedAfterEntryRows]
        if not followUpRow then
          followUpRow = NewTaskRow(windows.frame.content)
          windows.frame.dungeonFollowUpRows[usedAfterEntryRows] = followUpRow
        end
        followUpRow.step = followUp
        followUpRow.stepIndex = nil
        followUpRow.navButton:SetEnabled(false)
        followUpRow.navButton:Hide()
        local questButtonVisible = ToDo.QuestOpening.QuestIDForStep(followUp) ~= nil
        followUpRow.questButton:SetEnabled(true)
        followUpRow.questButton:ClearAllPoints()
        if questButtonVisible then
          followUpRow.questButton:SetPoint("TOPRIGHT", followUpRow, "TOPRIGHT", -6, -5)
          followUpRow.questButton:Show()
        else
          followUpRow.questButton:Hide()
        end
        followUpRow.blacklistButton:SetEnabled(false)
        followUpRow.blacklistButton:Hide()
        followUpRow:ClearAllPoints()
        followUpRow:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -y)
        local followUpWidth = math.max(160, width - 8)
        followUpRow:SetWidth(followUpWidth)
        local rightOffset = questButtonVisible and -58 or -8
        followUpRow.kindIcon:ClearAllPoints()
        followUpRow.kindIcon:SetPoint("TOPLEFT", followUpRow, "TOPLEFT", 8, -8)
        followUpRow.kindIcon:SetTexture(TaskSourceIcon(followUp)
          or "Interface\\Icons\\INV_Misc_QuestionMark")
        followUpRow.kindIcon:Show()
        followUpRow.category:ClearAllPoints()
        followUpRow.category:SetPoint("TOPLEFT", followUpRow, "TOPLEFT", 29, -6)
        followUpRow.category:SetPoint("RIGHT", followUpRow, "RIGHT", rightOffset, 0)
        followUpRow.category:SetHeight(14)
        followUpRow.category:SetText("UNMAPPED OBJECTIVE - AFTER ENTRY")
        SetColor(followUpRow.category, ACCENT)
        followUpRow.title:ClearAllPoints()
        followUpRow.title:SetPoint("TOPLEFT", followUpRow.category, "BOTTOMLEFT", 0, -2)
        followUpRow.title:SetPoint("RIGHT", followUpRow, "RIGHT", rightOffset, 0)
        followUpRow.title:SetHeight(28)
        followUpRow.title:SetText(tostring(followUp.questTitle or item.title or "Unmapped objective"))
        SetColor(followUpRow.title, TEXT)
        local titleHeight = math.max(18, Number(followUpRow.title:GetStringHeight())
          and followUpRow.title:GetStringHeight() or 0)
        followUpRow.title:SetHeight(titleHeight)
        followUpRow.detail:ClearAllPoints()
        followUpRow.detail:SetPoint("TOPLEFT", followUpRow.title, "BOTTOMLEFT", 0, -3)
        followUpRow.detail:SetPoint("RIGHT", followUpRow, "RIGHT", -8, 0)
        SetColor(followUpRow.detail, MUTED)
        local detailLines = {}
        if type(followUp.objectiveText) == "string" and followUp.objectiveText ~= "" then
          detailLines[#detailLines + 1] = "Objective: " .. followUp.objectiveText
        end
        if type(followUp.progressText) == "string" and followUp.progressText ~= "" then
          detailLines[#detailLines + 1] = "Progress: " .. followUp.progressText
        end
        for _, detail in ipairs(followUp.details or {}) do
          detailLines[#detailLines + 1] = "   - " .. tostring(detail)
        end
        detailLines[#detailLines + 1] = "Why: " .. tostring(item.reason or "No location was resolved.")
        followUpRow.detail:SetHeight(#detailLines * 14)
        followUpRow.detail:SetText(table.concat(detailLines, "\n"))
        local detailHeight = math.max(14, Number(followUpRow.detail:GetStringHeight())
          and followUpRow.detail:GetStringHeight() or 0)
        followUpRow.detail:SetHeight(detailHeight)
        local followUpHeight = math.max(94, 54 + detailHeight)
        followUpRow:SetSize(followUpWidth, followUpHeight)
        followUpRow.bg:SetColorTexture(0.07, 0.09, 0.12, 0.72)
        followUpRow:Show()
        y = y + followUpHeight + 4
      end
      local nextIndex = nextVisibleStepIndex[index]
      if nextIndex then
        usedGapRows = usedGapRows + 1
        local gap = routeGapRows[usedGapRows]
        if not gap then
          gap = NewRouteGapRow(windows.frame.content)
          routeGapRows[usedGapRows] = gap
        end
        local nextStep = routeSteps[nextIndex]
        local edge = ToDo.RouteOrdering.TaskEdges
          and ToDo.RouteOrdering.TaskEdges[nextIndex]
        local text, lineCount = ToDo.RouteGapText(step, nextStep, edge)
        local gapHeight = math.max(20, lineCount * 14 + 6)
        gap:ClearAllPoints()
        gap:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 0, -y)
        gap:SetSize(width, gapHeight)
        gap.label:SetText(text)
        if not ToDo.Ports.InCombat() then
          local useHearthstone = nextStep.hearthstoneBefore
            and not windows.frame.buildingRoute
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
        y = y + gapHeight + 4
      end
      end
    end
    for index = usedTravelRows + 1, #routeTravelRows do routeTravelRows[index]:Hide() end
    for index = usedAfterEntryRows + 1, #windows.frame.dungeonFollowUpRows do
      windows.frame.dungeonFollowUpRows[index]:Hide()
    end
    for index = #routeSteps + 1, #rows do rows[index]:Hide() end
    for index = usedGapRows + 1, #routeGapRows do routeGapRows[index]:Hide() end
    windows.frame.content:SetWidth(width)
    windows.frame.content:SetHeight(math.max(y, windows.frame.scroll:GetHeight()))
    if windows.frame.scroll.UpdateScrollChildRect then windows.frame.scroll:UpdateScrollChildRect() end
  end

  local function UpdateItemProgress(routeSteps)
    if not windows.frame or not windows.frame:IsShown() then return 0 end
    local updated = 0
    for index, step in ipairs(routeSteps or {}) do
      local row = rows[index]
      if row and row:IsShown() and type(step) == "table"
        and step.inventoryTracked == true then
        row.step = step
        local objective = tostring(step.objectiveText)
        if step.progressText then
          objective = objective .. " (" .. step.progressText .. ")"
        end
        local detailLines = { string.format("%02d. %s", index, objective) }
        AppendVisibleTaskDetails(detailLines, step.details)
        detailLines[#detailLines + 1] =
          ToDo.RouteOrdering.TaskEstimateDescription(step)
        detailLines[#detailLines + 1] = "Location: "
          .. (ToDo.RouteAnalysis.DescribeTaskLocation(step, step.point)
            or StepLocation(step))
        row.detail:SetText(table.concat(detailLines, "\n"))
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
    windows.frame.title = windows.frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    windows.frame.title:SetPoint("LEFT", windows.frame.header, "LEFT", 12, 0)
    windows.frame.title:SetText("ToDo Tracker")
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
    windows.frame.planButton = CreateFrame("Button", nil, windows.frame.header, "UIPanelButtonTemplate")
    windows.frame.planButton:SetSize(58, 22)
    windows.frame.planButton:SetPoint("RIGHT", windows.frame.settingsButton, "LEFT", -2, 0)
    windows.frame.planButton:SetText("Plan")
    windows.frame.planButton:SetScript("OnClick", function()
      if ToDo.PlanUI.Toggle then ToDo.PlanUI.Toggle() end
    end)
    windows.frame.planButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine("Plan target and constraints", 1, 1, 1)
      GameTooltip:AddLine(
        "Choose to complete all selected tasks or reach a level, then set path constraints.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.frame.planButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    windows.frame.explorerButton = CreateFrame("Button", nil, windows.frame.header, "UIPanelButtonTemplate")
    windows.frame.explorerButton:SetSize(62, 22)
    windows.frame.explorerButton:SetPoint("RIGHT", windows.frame.planButton, "LEFT", -2, 0)
    windows.frame.explorerButton:SetText("State")
    windows.frame.explorerButton:SetScript("OnClick", function()
      if ToDo.TaskExplorer and type(ToDo.TaskExplorer.Open) == "function" then
        ToDo.TaskExplorer.Open()
      else
        ToDo.LogDiagnostic("Task Explorer", "Task Explorer is unavailable.")
      end
    end)
    windows.frame.explorerButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:AddLine("Task Explorer", 1, 1, 1)
      GameTooltip:AddLine("Inspect current flight, quest, book, and skill state.", 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.frame.explorerButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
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

    windows.frame.scroll = CreateFrame("ScrollFrame", nil, windows.frame, "UIPanelScrollFrameTemplate")
    windows.frame.scroll:SetPoint("TOPLEFT", windows.frame, "TOPLEFT", 12, -96)
    windows.frame.scroll:SetPoint("BOTTOMRIGHT", windows.frame, "BOTTOMRIGHT", -30, 42)
    windows.frame.content = CreateFrame("Frame", nil, windows.frame.scroll)
    windows.frame.content:SetSize(320, 1)
    windows.frame.scroll:SetScrollChild(windows.frame.content)
    windows.frame.unmappedGroupHeaders = {}
    windows.frame.unmappedTaskRows = {}
    windows.frame.dungeonFollowUpRows = {}
    windows.frame.emptyTasks = windows.frame.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.frame.emptyTasks:SetPoint("TOPLEFT", windows.frame.content, "TOPLEFT", 8, -10)
    windows.frame.emptyTasks:SetPoint("RIGHT", windows.frame.content, "RIGHT", -8, 0)
    windows.frame.emptyTasks:SetJustifyH("LEFT")
    windows.frame.emptyTasks:SetWordWrap(true)
    SetColor(windows.frame.emptyTasks, MUTED)
    windows.frame.unmappedHeader = CreateFrame("Button", nil, windows.frame.content)
    windows.frame.unmappedHeader:SetHeight(24)
    windows.frame.unmappedHeader.bg = windows.frame.unmappedHeader:CreateTexture(nil, "BACKGROUND")
    windows.frame.unmappedHeader.bg:SetAllPoints()
    windows.frame.unmappedHeader.bg:SetColorTexture(0.1, 0.12, 0.15, 0.9)
    windows.frame.unmappedHeader.highlight = windows.frame.unmappedHeader:CreateTexture(nil, "HIGHLIGHT")
    windows.frame.unmappedHeader.highlight:SetAllPoints()
    windows.frame.unmappedHeader.highlight:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.12)
    windows.frame.unmappedHeader:SetHighlightTexture(windows.frame.unmappedHeader.highlight)
    windows.frame.unmappedHeader.label = windows.frame.unmappedHeader:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    windows.frame.unmappedHeader.label:SetPoint("LEFT", windows.frame.unmappedHeader, "LEFT", 8, 0)
    windows.frame.unmappedHeader.label:SetJustifyH("LEFT")
    SetColor(windows.frame.unmappedHeader.label, ACCENT)
    windows.frame.unmappedHeader:SetScript("OnClick", function()
      unmappedExpanded = not unmappedExpanded
      windows.frame:Render()
    end)
    windows.frame.unmappedHeader:Hide()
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
      { id = "blizzardWaypoint", label = "Blizzard", help = "Set the Blizzard user waypoint and supertrack it immediately. MapWise may manage this same waypoint while its route is active.", x = 12, width = 105 },
      { id = "mapWiseRoute", label = "MapWise", help = "Calculate and display this task's route in MapWise. ToDo Tracker clears only the MapWise route it created.", x = 132, width = 105 },
      { id = "tomTomArrow", label = "TomTom", help = "Show a temporary TomTom waypoint for the current task; it is removed when this option is turned off or the route changes.", x = 252, width = 110 },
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
        local db = read.Settings()
        if windows.frame.buildingRoute then
          self:SetChecked(db.routeDisplays[displayID] == true)
          return
        end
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

    windows.settingsFrame.autoOpenToggle = CreateFrame("CheckButton", nil, windows.settingsFrame, "UICheckButtonTemplate")
    windows.settingsFrame.autoOpenToggle:SetSize(22, 22)
    windows.settingsFrame.autoOpenToggle:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -104)
    windows.settingsFrame.autoOpenToggle.label = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.autoOpenToggle.label:SetPoint("LEFT", windows.settingsFrame.autoOpenToggle, "RIGHT", 1, 0)
    windows.settingsFrame.autoOpenToggle.label:SetText("Open route tasks on login")
    SetColor(windows.settingsFrame.autoOpenToggle.label, TEXT)
    if windows.settingsFrame.autoOpenToggle.SetHitRectInsets then
      windows.settingsFrame.autoOpenToggle:SetHitRectInsets(0, -180, 0, 0)
    end
    windows.settingsFrame.autoOpenToggle:SetScript("OnClick", function(self)
      local db = read.Settings()
      if windows.frame.buildingRoute then
        self:SetChecked(db.openOnLogin == true)
        return
      end
      db.openOnLogin = self:GetChecked() == true
      SetStatus(db.openOnLogin
        and "Route tasks will open, build, and activate navigation on login/reload."
        or "Route tasks will not open or build automatically on login/reload.")
    end)
    windows.settingsFrame.autoOpenToggle:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Open route tasks on login", 1, 1, 1)
      GameTooltip:AddLine("When enabled, ToDo Tracker opens the task window, builds a route, and applies the saved navigation options after the player enters the world.", 0.75, 0.8, 0.82, true)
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
      if windows.frame.buildingRoute then
        self:SetChecked(db.autoLoadCatalogs == true)
        return
      end
      db.autoLoadCatalogs = self:GetChecked() == true
      if db.autoLoadCatalogs then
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

    windows.settingsFrame.sourceHeading = windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    windows.settingsFrame.sourceHeading:SetPoint("TOPLEFT", windows.settingsFrame, "TOPLEFT", 12, -132)
    windows.settingsFrame.sourceHeading:SetText("GOAL FILTERS")
    SetColor(windows.settingsFrame.sourceHeading, ACCENT)
    windows.settingsFrame.sourceScroll = CreateFrame("ScrollFrame", nil, windows.settingsFrame, "UIPanelScrollFrameTemplate")
    windows.settingsFrame.sourceContent = CreateFrame("Frame", nil, windows.settingsFrame.sourceScroll)
    windows.settingsFrame.sourceContent:SetSize(320, 1)
    windows.settingsFrame.sourceScroll:SetScrollChild(windows.settingsFrame.sourceContent)
    windows.settingsFrame.questFallbackHeading =
      windows.settingsFrame.sourceContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    SetColor(windows.settingsFrame.questFallbackHeading, ACCENT)
    windows.settingsFrame.questFallbackButton =
      CreateFrame("Button", nil, windows.settingsFrame.sourceContent, "UIPanelButtonTemplate")
    windows.settingsFrame.questFallbackButton:SetScript("OnClick", CycleQuestObjectiveFallback)
    windows.settingsFrame.questFallbackButton:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Quest item source preference", 1, 1, 1)
      GameTooltip:AddLine("Choose which acquisition methods the planner may use.", 0.75, 0.8, 0.82, true)
      GameTooltip:AddLine("With all sources enabled, the optimizer selects the candidate with the least added travel time and displays only that source.", 0.75, 0.8, 0.82, true)
      GameTooltip:AddLine("Questie mob and object drops, Auction Houses, and available crafting sources respect this preference.", 0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.questFallbackButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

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
      if windows.frame.buildingRoute then return end
      local snapshot, captureError = CaptureCharacterSnapshot()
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

    windows.settingsFrame.walkRefinementHeading =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    SetColor(windows.settingsFrame.walkRefinementHeading, ACCENT)
    windows.settingsFrame.walkRefinementToggle =
      CreateFrame("CheckButton", nil, windows.settingsFrame, "UICheckButtonTemplate")
    windows.settingsFrame.walkRefinementToggle:SetSize(22, 22)
    windows.settingsFrame.walkRefinementToggle.settingKey = "enabled"
    windows.settingsFrame.walkRefinementToggle.label =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.walkRefinementToggle.label:SetText("Refine estimates with MapWise walking paths")
    SetColor(windows.settingsFrame.walkRefinementToggle.label, TEXT)
    if windows.settingsFrame.walkRefinementToggle.SetHitRectInsets then
      windows.settingsFrame.walkRefinementToggle:SetHitRectInsets(0, -300, 0, 0)
    end
    windows.settingsFrame.walkRefinementToggle:SetScript("OnClick", function(self)
      local db = read.Settings()
      if windows.frame.buildingRoute then
        self:SetChecked(db.experimentalWalkRefinement.enabled == true)
        return
      end
      ToDo.WalkRouteRefinement.ApplySettings(self)
    end)
    windows.settingsFrame.walkRefinementToggle:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Experimental MapWise walking refinement", 1, 1, 1)
      GameTooltip:AddLine("Uses isolated, walking-only MapWise calculations to refine optimizer edge costs. It does not update MapWise's displayed route or navigation.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    windows.settingsFrame.walkRefinementToggle:SetScript("OnLeave", function() GameTooltip:Hide() end)
    windows.settingsFrame.walkRefinementDescription =
      windows.settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    windows.settingsFrame.walkRefinementDescription:SetJustifyH("LEFT")
    windows.settingsFrame.walkRefinementDescription:SetWordWrap(true)
    windows.settingsFrame.walkRefinementDescription:SetText(
      "Uses MapWise walking paths to refine eligible optimizer edge times in the background. Results are cached for later route builds and do not change MapWise's displayed route.")
    SetColor(windows.settingsFrame.walkRefinementDescription, MUTED)
    windows.settingsFrame.walkRefinementInputs = {}
    for _, setting in ipairs({
      { key = "minDistance", label = "Minimum edge distance (yd)", tooltip = "Skip edges shorter than this direct distance in yards." },
      { key = "maxDistance", label = "Maximum edge distance (yd)", tooltip = "Skip edges longer than this direct distance in yards." },
      { key = "clusterRadius", label = "Cluster radius (yd)", tooltip = "Group nearby task points within this radius and query between representative points." },
    }) do
      local key, label, tooltip = setting.key, setting.label, setting.tooltip
      local input = CreateFrame("EditBox", nil, windows.settingsFrame, "InputBoxTemplate")
      input:SetSize(52, 18)
      input:SetAutoFocus(false)
      input:SetNumeric(true)
      input:SetMaxLetters(5)
      input.settingKey = key
      input.label = windows.settingsFrame:CreateFontString(nil, "OVERLAY",
        "GameFontHighlightSmall")
      input.label:SetText(label)
      SetColor(input.label, TEXT)
      input:SetScript("OnEnterPressed", ToDo.WalkRouteRefinement.ApplySettings)
      input:SetScript("OnEditFocusLost", ToDo.WalkRouteRefinement.ApplySettings)
      input:SetScript("OnEscapePressed", function(edit)
        local db = read.Settings()
        edit:SetText(tostring(db.experimentalWalkRefinement[edit.settingKey]))
        edit:ClearFocus()
      end)
      input:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine(label, 1, 1, 1)
        GameTooltip:AddLine(tooltip, 0.75, 0.8, 0.82, true)
        GameTooltip:Show()
      end)
      input:SetScript("OnLeave", function() GameTooltip:Hide() end)
      windows.settingsFrame.walkRefinementInputs[key] = input
    end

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
    elseif ToDo.RouteProgress.active then
      ToDo.RouteProgress.SetRefinement(
        ToDo.RouteProgress.completed, ToDo.RouteProgress.total)
    end

    windows.settingsFrame.Render = RenderSettings
    windows.settingsFrame:SetScript("OnSizeChanged", RenderSettings)
    windows.settingsFrame:Hide()
    UISpecialFrames = UISpecialFrames or {}
    UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerSettingsFrame"
    RenderSettings()
  end

  function ToDo.PlanUI.ApplyTargetMode(mode)
    local db = read.Settings()
    if windows.frame and windows.frame.buildingRoute and not windows.frame.goalSearchActive then return end
    local current = ToDo.PlanTarget.Normalize(db.planTarget)
    if current.mode == mode then return end
    local updated, reason = ToDo.PlanTarget.SetMode(current, mode)
    if not updated then
      SetStatus(tostring(reason))
      return
    end
    db.planTarget = updated
    if ToDo.PlanUI.Render then ToDo.PlanUI.Render() end
    BuildRoute(false, nil, "Plan target changed")
  end

  function ToDo.PlanUI.ApplyTargetLevel(edit)
    local db = read.Settings()
    if windows.frame and windows.frame.buildingRoute and not windows.frame.goalSearchActive then return end
    local current = ToDo.PlanTarget.Normalize(db.planTarget)
    local updated, reason = ToDo.PlanTarget.SetLevel(current, edit:GetText())
    if not updated then
      edit:SetText(tostring(current.level))
      if ToDo.PlanUI.feedback then
        ToDo.PlanUI.feedback:SetText(tostring(reason))
        SetColor(ToDo.PlanUI.feedback, { 1, 0.3, 0.3 })
      end
      edit:ClearFocus()
      return
    end
    updated.mode = ToDo.PlanTarget.REACH_LEVEL
    local changed = current.mode ~= updated.mode or current.level ~= updated.level
    db.planTarget = updated
    edit:SetText(tostring(updated.level))
    edit:ClearFocus()
    if ToDo.PlanUI.feedback then ToDo.PlanUI.feedback:SetText("") end
    if ToDo.PlanUI.Render then ToDo.PlanUI.Render() end
    if changed then BuildRoute(false, nil, "Level target changed") end
  end

  function ToDo.PlanUI.GetQuestLevelGap()
    local db = read.Settings()
    return ToDo.RouteConstraints.Normalize(db.constraints).questLevelGap
  end

  function ToDo.PlanUI.ApplyQuestLevelGap(edit, feedback)
    local db = read.Settings()
    if windows.frame and windows.frame.buildingRoute then
      edit:SetText(tostring(ToDo.RouteConstraints.Normalize(db.constraints).questLevelGap))
      return
    end
    local current = ToDo.RouteConstraints.Normalize(db.constraints).questLevelGap
    local updated, reason = ToDo.RouteConstraints.SetQuestLevelGap(
      db.constraints, tonumber(edit:GetText()))
    if not updated then
      edit:SetText(tostring(current))
      local feedbackFrame = feedback or ToDo.PlanUI.feedback
      if feedbackFrame then
        feedbackFrame:SetText(tostring(reason))
        SetColor(feedbackFrame, { 1, 0.3, 0.3 })
      end
      edit:ClearFocus()
      return
    end
    local changed = updated.questLevelGap ~= current
    db.constraints = updated
    edit:SetText(tostring(updated.questLevelGap))
    edit:ClearFocus()
    local feedbackFrame = feedback or ToDo.PlanUI.feedback
    if feedbackFrame then feedbackFrame:SetText("") end
    if ToDo.PlanUI.Render then ToDo.PlanUI.Render() end
    if changed then
      local reason = "Task level constraint changed. Reload Target Goals before building."
      local explorer = ToDo.TaskExplorer
      if type(explorer) == "table"
        and type(explorer.MarkPlannerInputsDirty) == "function" then
        explorer.MarkPlannerInputsDirty(reason)
      else
        ToDo.RouteStaleness.Mark(reason)
        ToDo.RouteStaleness.UpdateTaskExplorer()
      end
    end
  end

  function ToDo.PlanUI.GetEliteQuestLevelLead()
    local db = read.Settings()
    return ToDo.RouteConstraints.Normalize(db.constraints).eliteQuestLevelLead
  end

  function ToDo.PlanUI.ApplyEliteQuestLevelLead(edit, feedback)
    local db = read.Settings()
    local current = ToDo.RouteConstraints.Normalize(db.constraints).eliteQuestLevelLead
    if windows.frame and windows.frame.buildingRoute then
      edit:SetText(tostring(current))
      return
    end
    local updated, reason = ToDo.RouteConstraints.SetEliteQuestLevelLead(
      db.constraints, tonumber(edit:GetText()))
    if not updated then
      edit:SetText(tostring(current))
      local feedbackFrame = feedback or ToDo.PlanUI.feedback
      if feedbackFrame then
        feedbackFrame:SetText(tostring(reason))
        SetColor(feedbackFrame, { 1, 0.3, 0.3 })
      end
      edit:ClearFocus()
      return
    end
    local changed = updated.eliteQuestLevelLead ~= current
    db.constraints = updated
    edit:SetText(tostring(updated.eliteQuestLevelLead))
    edit:ClearFocus()
    local feedbackFrame = feedback or ToDo.PlanUI.feedback
    if feedbackFrame then feedbackFrame:SetText("") end
    if ToDo.PlanUI.Render then ToDo.PlanUI.Render() end
    if changed then
      local reason = "Search constraint changed. Reload Target Goals before building."
      local explorer = ToDo.TaskExplorer
      if type(explorer) == "table"
        and type(explorer.MarkPlannerInputsDirty) == "function" then
        explorer.MarkPlannerInputsDirty(reason)
      else
        ToDo.RouteStaleness.Mark(reason)
        ToDo.RouteStaleness.UpdateTaskExplorer()
      end
    end
  end

  local function NewPlanRadio(parent, label, width, onClick)
    local radio = CreateFrame("CheckButton", nil, parent, "SettingsCheckboxTemplate")
    radio:SetSize(width, 20)
    local function createRadioTexture(atlas, desaturated)
      local texture = radio:CreateTexture(nil, "ARTWORK")
      texture:SetAtlas(atlas)
      texture:SetSize(16, 16)
      texture:SetPoint("LEFT", radio, "LEFT", 0, 0)
      if desaturated then texture:SetDesaturated(true) end
      return texture
    end
    local slot = "gamepad-flyout-circular-slot-normal"
    local tick = "common-dropdown-icon-radialtick-yellow"
    radio:SetNormalTexture(createRadioTexture(slot))
    radio:SetPushedTexture(createRadioTexture(slot))
    radio:SetDisabledTexture(createRadioTexture("gamepad-flyout-circular-slot-disabled", true))
    radio:SetCheckedTexture(createRadioTexture(tick))
    radio:SetDisabledCheckedTexture(createRadioTexture(tick, true))
    radio.label = radio:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    radio.label:SetPoint("LEFT", radio, "LEFT", 19, 0)
    radio.label:SetPoint("RIGHT", radio, "RIGHT", 0, 0)
    radio.label:SetJustifyH("LEFT")
    radio.label:SetText(label)
    radio:SetScript("OnClick", function()
      if onClick then onClick() end
    end)
    return radio
  end

  ToDo.PlanUI.Create = function()
    local db = read.Settings()
    if ToDo.PlanUI.frame then return end
    if not windows.frame then CreateWindow() end

    local template = type(BackdropTemplateMixin) == "table" and "BackdropTemplate" or nil
    local planFrame = CreateFrame("Frame", "ToDoTrackerPlanFrame", UIParent, template)
    ToDo.PlanUI.frame = planFrame
    planFrame:SetSize(430, 365)
    planFrame:SetFrameStrata("DIALOG")
    planFrame:SetClampedToScreen(true)
    planFrame:SetMovable(true)
    planFrame:EnableMouse(true)
    CreateBackdrop(planFrame)
    planFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)

    planFrame.header = CreateFrame("Frame", nil, planFrame)
    planFrame.header:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 8, -8)
    planFrame.header:SetPoint("TOPRIGHT", planFrame, "TOPRIGHT", -8, -8)
    planFrame.header:SetHeight(40)
    planFrame.header:EnableMouse(true)
    planFrame.header:RegisterForDrag("LeftButton")
    planFrame.header:SetScript("OnDragStart", function() planFrame:StartMoving() end)
    planFrame.header:SetScript("OnDragStop", function() planFrame:StopMovingOrSizing() end)
    planFrame.header.bg = planFrame.header:CreateTexture(nil, "BACKGROUND")
    planFrame.header.bg:SetAllPoints()
    planFrame.header.bg:SetColorTexture(ACCENT[1], ACCENT[2], ACCENT[3], 0.1)
    planFrame.title = planFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    planFrame.title:SetPoint("LEFT", planFrame.header, "LEFT", 12, 0)
    planFrame.title:SetText("Plan Target & Constraints")
    SetColor(planFrame.title, ACCENT)
    planFrame.close = CreateFrame("Button", nil, planFrame, "UIPanelCloseButton")
    planFrame.close:SetPoint("TOPRIGHT", planFrame, "TOPRIGHT", -3, -3)

    planFrame.targetHeading = planFrame:CreateFontString(
      nil, "OVERLAY", "GameFontNormalSmall")
    planFrame.targetHeading:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 12, -58)
    planFrame.targetHeading:SetText("PLAN TARGET (CHOOSE ONE)")
    SetColor(planFrame.targetHeading, ACCENT)
    planFrame.allTasksRadio = NewPlanRadio(
      planFrame, "Complete all selected tasks", 380, function()
        ToDo.PlanUI.ApplyTargetMode(ToDo.PlanTarget.ALL_TASKS)
      end)
    planFrame.allTasksRadio:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 14, -78)
    planFrame.reachLevelRadio = NewPlanRadio(
      planFrame, "Reach level", 285, function()
        ToDo.PlanUI.ApplyTargetMode(ToDo.PlanTarget.REACH_LEVEL)
      end)
    planFrame.reachLevelRadio:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 14, -102)
    planFrame.levelInput = CreateFrame("EditBox", nil, planFrame, "InputBoxTemplate")
    planFrame.levelInput:SetAutoFocus(false)
    planFrame.levelInput:SetNumeric(true)
    planFrame.levelInput:SetMaxLetters(2)
    planFrame.levelInput:SetSize(42, 22)
    planFrame.levelInput:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 330, -101)
    planFrame.levelInput:SetScript("OnEnterPressed", ToDo.PlanUI.ApplyTargetLevel)
    planFrame.levelInput:SetScript("OnEditFocusLost", function(edit)
      local db = read.Settings()
      local current = ToDo.PlanTarget.Normalize(db.planTarget)
      if tonumber(edit:GetText()) == current.level
        and current.mode == ToDo.PlanTarget.REACH_LEVEL then
        return
      end
      ToDo.PlanUI.ApplyTargetLevel(edit)
    end)
    planFrame.levelInput:SetScript("OnEscapePressed", function(edit)
      local db = read.Settings()
      edit:SetText(tostring(ToDo.PlanTarget.Normalize(db.planTarget).level))
      edit:ClearFocus()
    end)
    planFrame.levelInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Reach-level target", 1, 1, 1)
      GameTooltip:AddLine(
        "The planner can skip quests that are not needed and searches for the shortest estimated-time path to this level, including task-time estimates and projected XP.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    planFrame.levelInput:SetScript("OnLeave", function() GameTooltip:Hide() end)
    planFrame.targetDescription = planFrame:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    planFrame.targetDescription:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 14, -130)
    planFrame.targetDescription:SetPoint("RIGHT", planFrame, "RIGHT", -14, 0)
    planFrame.targetDescription:SetHeight(42)
    planFrame.targetDescription:SetJustifyH("LEFT")
    planFrame.targetDescription:SetWordWrap(true)
    SetColor(planFrame.targetDescription, MUTED)

    planFrame.constraintHeading = planFrame:CreateFontString(
      nil, "OVERLAY", "GameFontNormalSmall")
    planFrame.constraintHeading:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 12, -180)
    planFrame.constraintHeading:SetText("PATH CONSTRAINTS")
    SetColor(planFrame.constraintHeading, ACCENT)
    planFrame.questGapLabel = planFrame:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    planFrame.questGapLabel:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 14, -202)
    planFrame.questGapLabel:SetWidth(280)
    planFrame.questGapLabel:SetJustifyH("LEFT")
    planFrame.questGapLabel:SetText("Exclude tasks at or above player level +")
    SetColor(planFrame.questGapLabel, TEXT)
    planFrame.questGapInput = CreateFrame("EditBox", nil, planFrame, "InputBoxTemplate")
    planFrame.questGapInput:SetAutoFocus(false)
    planFrame.questGapInput:SetNumeric(true)
    planFrame.questGapInput:SetMaxLetters(2)
    planFrame.questGapInput:SetSize(38, 22)
    planFrame.questGapInput:SetPoint("LEFT", planFrame.questGapLabel, "RIGHT", 4, 0)
    planFrame.questGapInput:SetScript("OnEnterPressed", function(edit)
      ToDo.PlanUI.ApplyQuestLevelGap(edit, planFrame.feedback)
    end)
    planFrame.questGapInput:SetScript("OnEditFocusLost", function(edit)
      local db = read.Settings()
      if tonumber(edit:GetText()) == db.constraints.questLevelGap then return end
      local apply = edit:GetScript("OnEnterPressed")
      if type(apply) == "function" then apply(edit) end
    end)
    planFrame.questGapInput:SetScript("OnEscapePressed", function(edit)
      local db = read.Settings()
      edit:SetText(tostring(db.constraints.questLevelGap))
      edit:ClearFocus()
    end)
    planFrame.questGapInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Task level constraint", 1, 1, 1)
      GameTooltip:AddLine(
        "The planner reevaluates task level eligibility as the simulated character gains levels. Set to 0 to disable.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    planFrame.questGapInput:SetScript("OnLeave", function() GameTooltip:Hide() end)

    planFrame.eliteQuestLeadLabel = planFrame:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    planFrame.eliteQuestLeadLabel:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 14, -230)
    planFrame.eliteQuestLeadLabel:SetWidth(280)
    planFrame.eliteQuestLeadLabel:SetJustifyH("LEFT")
    planFrame.eliteQuestLeadLabel:SetText("Require Elite quests at player level +")
    SetColor(planFrame.eliteQuestLeadLabel, TEXT)
    planFrame.eliteQuestLeadInput = CreateFrame("EditBox", nil, planFrame, "InputBoxTemplate")
    planFrame.eliteQuestLeadInput:SetAutoFocus(false)
    planFrame.eliteQuestLeadInput:SetNumeric(true)
    planFrame.eliteQuestLeadInput:SetMaxLetters(2)
    planFrame.eliteQuestLeadInput:SetSize(38, 22)
    planFrame.eliteQuestLeadInput:SetPoint(
      "LEFT", planFrame.eliteQuestLeadLabel, "RIGHT", 4, 0)
    planFrame.eliteQuestLeadInput:SetScript("OnEnterPressed", function(edit)
      ToDo.PlanUI.ApplyEliteQuestLevelLead(edit, planFrame.feedback)
    end)
    planFrame.eliteQuestLeadInput:SetScript("OnEditFocusLost", function(edit)
      local db = read.Settings()
      if tonumber(edit:GetText()) == db.constraints.eliteQuestLevelLead then return end
      local apply = edit:GetScript("OnEnterPressed")
      if type(apply) == "function" then apply(edit) end
    end)
    planFrame.eliteQuestLeadInput:SetScript("OnEscapePressed", function(edit)
      local db = read.Settings()
      edit:SetText(tostring(db.constraints.eliteQuestLevelLead))
      edit:ClearFocus()
    end)
    planFrame.eliteQuestLeadInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Elite quest level lead", 1, 1, 1)
      GameTooltip:AddLine(
        "Elite-tagged quests become available to the search only when the simulated player is at least this many levels above the quest level. Set to 0 to disable.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    planFrame.eliteQuestLeadInput:SetScript("OnLeave", function() GameTooltip:Hide() end)

    planFrame.horizonLabel = planFrame:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    planFrame.horizonLabel:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 14, -258)
    planFrame.horizonLabel:SetWidth(280)
    planFrame.horizonLabel:SetJustifyH("LEFT")
    planFrame.horizonLabel:SetText("Include quest data through player level +")
    SetColor(planFrame.horizonLabel, TEXT)
    planFrame.horizonInput = CreateFrame("EditBox", nil, planFrame, "InputBoxTemplate")
    planFrame.horizonInput:SetAutoFocus(false)
    planFrame.horizonInput:SetNumeric(true)
    planFrame.horizonInput:SetMaxLetters(2)
    planFrame.horizonInput:SetSize(38, 22)
    planFrame.horizonInput:SetPoint("LEFT", planFrame.horizonLabel, "RIGHT", 4, 0)
    planFrame.horizonInput:SetScript("OnEnterPressed", function(edit)
      local db = read.Settings()
      if windows.frame and windows.frame.buildingRoute and not windows.frame.goalSearchActive then return end
      local current = db.constraints.planningHorizonLevels
      local updated, reason = ToDo.RouteConstraints.SetPlanningHorizonLevels(
        db.constraints, tonumber(edit:GetText()))
      if not updated then
        edit:SetText(tostring(current))
        planFrame.feedback:SetText(tostring(reason))
        SetColor(planFrame.feedback, { 1, 0.3, 0.3 })
        edit:ClearFocus()
        return
      end
      db.constraints = updated
      edit:SetText(tostring(updated.planningHorizonLevels))
      edit:ClearFocus()
      planFrame.feedback:SetText("")
      ToDo.PlanUI.Render()
      BuildRoute(false, nil, "Planning window changed")
    end)
    planFrame.horizonInput:SetScript("OnEditFocusLost", function(edit)
      local db = read.Settings()
      if tonumber(edit:GetText()) == db.constraints.planningHorizonLevels then return end
      local apply = edit:GetScript("OnEnterPressed")
      if type(apply) == "function" then apply(edit) end
    end)
    planFrame.horizonInput:SetScript("OnEscapePressed", function(edit)
      local db = read.Settings()
      edit:SetText(tostring(db.constraints.planningHorizonLevels))
      edit:ClearFocus()
    end)
    planFrame.horizonInput:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:AddLine("Planning horizon", 1, 1, 1)
      GameTooltip:AddLine(
        "Limits quest data included in route planning to this many levels above your real level. The quest-level path constraint is still checked against simulated level-ups.",
        0.75, 0.8, 0.82, true)
      GameTooltip:Show()
    end)
    planFrame.horizonInput:SetScript("OnLeave", function() GameTooltip:Hide() end)
    planFrame.feedback = planFrame:CreateFontString(
      nil, "OVERLAY", "GameFontHighlightSmall")
    ToDo.PlanUI.feedback = planFrame.feedback
    planFrame.feedback:SetPoint("TOPLEFT", planFrame, "TOPLEFT", 12, -296)
    planFrame.feedback:SetPoint("RIGHT", planFrame, "RIGHT", -12, 0)
    planFrame.feedback:SetHeight(30)
    planFrame.feedback:SetJustifyH("LEFT")
    planFrame.feedback:SetWordWrap(true)
    SetColor(planFrame.feedback, MUTED)

    planFrame:SetScript("OnShow", function() ToDo.PlanUI.Render() end)
    planFrame:Hide()
    UISpecialFrames = UISpecialFrames or {}
    UISpecialFrames[#UISpecialFrames + 1] = "ToDoTrackerPlanFrame"
    ToDo.PlanUI.Render()
  end

  ToDo.PlanUI.Render = function()
    local db = read.Settings()
    local planFrame = ToDo.PlanUI.frame
    if not planFrame or not db then return end
    db.planTarget = ToDo.PlanTarget.Normalize(db.planTarget)
    db.constraints = ToDo.RouteConstraints.Normalize(db.constraints)
    local target = db.planTarget
    local levelMode = target.mode == ToDo.PlanTarget.REACH_LEVEL
    planFrame.allTasksRadio:SetChecked(not levelMode)
    planFrame.reachLevelRadio:SetChecked(levelMode)
    if not planFrame.levelInput:HasFocus() then
      planFrame.levelInput:SetText(tostring(target.level))
    end
    if not planFrame.questGapInput:HasFocus() then
      planFrame.questGapInput:SetText(tostring(db.constraints.questLevelGap))
    end
    if not planFrame.eliteQuestLeadInput:HasFocus() then
      planFrame.eliteQuestLeadInput:SetText(tostring(db.constraints.eliteQuestLevelLead))
    end
    if not planFrame.horizonInput:HasFocus() then
      planFrame.horizonInput:SetText(tostring(db.constraints.planningHorizonLevels))
    end
    local canEditPlan = not windows.frame or not windows.frame.buildingRoute or windows.frame.goalSearchActive
    if not canEditPlan then
      planFrame.allTasksRadio:Disable()
      planFrame.reachLevelRadio:Disable()
      planFrame.levelInput:Disable()
      planFrame.questGapInput:Disable()
      planFrame.eliteQuestLeadInput:Disable()
      planFrame.horizonInput:Disable()
    else
      planFrame.allTasksRadio:Enable()
      planFrame.reachLevelRadio:Enable()
      if levelMode and canEditPlan then planFrame.levelInput:Enable()
      else planFrame.levelInput:Disable() end
      planFrame.questGapInput:Enable()
      planFrame.eliteQuestLeadInput:Enable()
      planFrame.horizonInput:Enable()
    end
    if levelMode then
      planFrame.targetDescription:SetText(string.format(
        "The planner may skip tasks that do not help reach level %d and searches for the shortest estimated-time path, including task-time estimates and projected XP.",
        target.level))
    else
      planFrame.targetDescription:SetText(
        "All tasks enabled in Goal Filters are included. The route minimizes estimated total time while respecting task ordering and quest-log capacity.")
    end
    planFrame.feedback:SetText("")
    SetColor(planFrame.feedback, MUTED)
  end

  ToDo.PlanUI.Toggle = function()
    if not windows.frame then CreateWindow() end
    if not ToDo.PlanUI.frame then ToDo.PlanUI.Create() end
    local planFrame = ToDo.PlanUI.frame
    if planFrame:IsShown() then
      planFrame:Hide()
    else
      planFrame:Show()
      planFrame:Raise()
      ToDo.PlanUI.Render()
    end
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
      GameTooltip:AddLine("ToDo Tracker", 1, 1, 1)
      GameTooltip:AddLine("Click to toggle route tasks; Shift-click to toggle settings; right-drag to move.",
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
