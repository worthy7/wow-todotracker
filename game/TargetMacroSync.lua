local _, ToDo = ...
ToDo = ToDo or {}
ToDo.Targeting = ToDo.Targeting or {}

function ToDo.Targeting.SetWatcherActive(active)
  local watcher = ToDo.Targeting.watcher
  if not watcher then return false, "The target watcher is unavailable." end
  local shouldRun = active == true
  local onUpdate = ToDo.Targeting.watcherOnUpdate or ToDo.Targeting.OnUpdate
  if shouldRun and type(onUpdate) ~= "function" then
    return false, "The target watcher update function is unavailable."
  end
  if ToDo.Targeting.watcherActive == shouldRun then return true end
  watcher:SetScript("OnUpdate", shouldRun and onUpdate or nil)
  ToDo.Targeting.watcherActive = shouldRun
  if not shouldRun then
    watcher.targetElapsed = 0
    watcher.targetPosition = nil
  end
  return true
end

function ToDo.Targeting.InitializeButton(api, onUpdate, inCombat, watcherActive)
  if ToDo.Targeting.button then return true end
  if inCombat then return false, "Cannot create the target button while in combat." end
  if type(api) ~= "table" or type(api.CreateFrame) ~= "function" then
    return false, "The WoW frame API is unavailable."
  end
  local button = api.CreateFrame("Button", "ToDoTrackerTargetButton", api.UIParent,
    "SecureActionButtonTemplate")
  button:RegisterForClicks("AnyUp", "AnyDown")
  button:SetAttribute("type", "macro")
  button:SetAttribute("macrotext", "/stopmacro")
  button:Hide()
  local watcher = api.CreateFrame("Frame", nil, api.UIParent)
  local updateHandler = type(onUpdate) == "function" and onUpdate
    or ToDo.Targeting.OnUpdate
  local active = watcherActive ~= false and type(updateHandler) == "function"
  watcher:SetScript("OnUpdate", active and updateHandler or nil)
  api["BINDING_NAME_CLICK ToDoTrackerTargetButton:LeftButton"] = "Target route task"
  ToDo.Targeting.button, ToDo.Targeting.watcher = button, watcher
  ToDo.Targeting.watcherOnUpdate, ToDo.Targeting.watcherActive =
    updateHandler, active
  ToDo.Targeting.buttonBody = "/stopmacro"
  return true
end

function ToDo.Targeting.SyncButton(body, inCombat)
  if inCombat then return false, "Cannot update the target button while in combat." end
  local button = ToDo.Targeting.button
  if not button then return false, "The target button is unavailable." end
  if type(body) ~= "string" or body == "" then return false, "Macro text is required." end
  if ToDo.Targeting.buttonBody == body then return true, false end
  button:SetAttribute("macrotext", body)
  ToDo.Targeting.buttonBody = body
  return true, true
end

function ToDo.Targeting.ReadSavedMacro(api, macroName)
  if type(api) ~= "table" then
    return false, "The WoW macro API is unavailable."
  end
  if type(macroName) ~= "string" or macroName == "" then
    return false, "A macro name is required."
  end
  if type(api.GetMacroIndexByName) ~= "function" then
    return false, "GetMacroIndexByName is unavailable."
  end
  if type(api.GetMacroInfo) ~= "function" then
    return false, "GetMacroInfo is unavailable."
  end

  local indexOK, index = pcall(api.GetMacroIndexByName, macroName)
  if not indexOK then
    return false, "GetMacroIndexByName failed: " .. tostring(index)
  end
  index = tonumber(index)
  if not index or index < 1 or index ~= math.floor(index) then
    return false, "No existing macro named \"" .. macroName .. "\" was found."
  end

  local infoOK, macroTitle, icon, body = pcall(api.GetMacroInfo, index)
  if not infoOK then
    return false, "GetMacroInfo failed: " .. tostring(macroTitle)
  end
  if type(body) ~= "string" then
    return false, "Macro \"" .. macroName .. "\" has no readable body."
  end
  return true, index, body
end

function ToDo.Targeting.SyncSavedMacro(api, macroName, body, inCombat)
  if inCombat == true then
    return false, "Cannot edit macros while in combat."
  end
  if type(api) ~= "table" then
    return false, "The WoW macro API is unavailable."
  end
  if type(body) ~= "string" or body == "" then
    return false, "Macro text is required."
  end
  if type(api.EditMacro) ~= "function" then
    return false, "EditMacro is unavailable."
  end

  local found, index, currentBody = ToDo.Targeting.ReadSavedMacro(api, macroName)
  if not found then return false, index end
  if currentBody == body then return true, index, false end

  local editOK, updatedIndex = pcall(api.EditMacro, index, nil, nil, body)
  if not editOK then
    return false, "EditMacro failed: " .. tostring(updatedIndex)
  end
  updatedIndex = tonumber(updatedIndex)
  if not updatedIndex or updatedIndex < 1 or updatedIndex ~= math.floor(updatedIndex) then
    return false, "EditMacro did not return a valid macro index."
  end
  return true, updatedIndex, true
end

local function hudSettings()
  return type(FlowUpPlannerDB) == "table" and FlowUpPlannerDB or nil
end

local function saveHUDPosition(frame)
  local x, y = frame:GetCenter()
  local settings = hudSettings()
  if settings and type(x) == "number" and type(y) == "number" then
    settings.targetMacroHUDPosition = { x = x, y = y }
  end
end

function ToDo.Targeting.InitializeHUD(api)
  if ToDo.Targeting.hud then return true end
  if type(api) ~= "table" or type(api.CreateFrame) ~= "function"
    or not api.UIParent
  then
    return false, "The target HUD frame API is unavailable."
  end

  local frame = api.CreateFrame("Frame", nil, api.UIParent)
  frame:SetSize(340, 112)
  frame:SetFrameStrata("HIGH")
  frame:SetClampedToScreen(true)
  frame:SetMovable(true)
  frame:EnableMouse(true)
  local settings = hudSettings()
  local position = settings and settings.targetMacroHUDPosition
  if type(position) == "table"
    and type(position.x) == "number" and type(position.y) == "number"
  then
    frame:SetPoint("CENTER", api.UIParent, "CENTER", position.x, position.y)
  else
    frame:SetPoint("TOP", api.UIParent, "TOP", 0, -150)
  end

  frame.background = frame:CreateTexture(nil, "BACKGROUND")
  frame.background:SetAllPoints(frame)
  frame.background:SetColorTexture(0.02, 0.04, 0.07, 0.88)
  frame.header = api.CreateFrame("Frame", nil, frame)
  frame.header:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
  frame.header:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
  frame.header:SetHeight(28)
  frame.header:EnableMouse(true)
  frame.header:RegisterForDrag("LeftButton")
  frame.header:SetScript("OnDragStart", function() frame:StartMoving() end)
  frame.header:SetScript("OnDragStop", function()
    frame:StopMovingOrSizing()
    saveHUDPosition(frame)
  end)

  frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  frame.title:SetPoint("LEFT", frame.header, "LEFT", 10, 0)
  frame.title:SetText("Target Macro Targets")
  frame.title:SetTextColor(0.45, 0.9, 0.8)
  frame.close = api.CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  frame.close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)
  frame.close:SetScript("OnClick", function()
    ToDo.Targeting.SetHUDVisible(false)
  end)

  frame.names = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  frame.names:SetPoint("TOPLEFT", frame, "TOPLEFT", 12, -34)
  frame.names:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -12, -34)
  frame.names:SetJustifyH("LEFT")
  frame.names:SetJustifyV("TOP")
  frame.names:SetWordWrap(true)
  frame.status = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  frame.status:SetPoint("TOPLEFT", frame.names, "BOTTOMLEFT", 0, -5)
  frame.status:SetPoint("TOPRIGHT", frame.names, "BOTTOMRIGHT", 0, -5)
  frame.status:SetJustifyH("LEFT")
  frame.status:SetWordWrap(true)

  ToDo.Targeting.hud = frame
  if settings and settings.targetMacroHUDHidden == true then
    frame:Hide()
  else
    frame:Show()
  end
  return true
end

function ToDo.Targeting.SetHUDVisible(visible)
  local frame = ToDo.Targeting.hud
  if not frame then return false, "The target HUD is unavailable." end
  local shouldShow = visible == true
  if shouldShow then frame:Show() else frame:Hide() end
  local settings = hudSettings()
  if settings then settings.targetMacroHUDHidden = not shouldShow end
  return true
end

function ToDo.Targeting.ToggleHUD()
  local api = ToDo.Ports.Get("wow")
  local initialized, reason = ToDo.Targeting.InitializeHUD(api)
  if not initialized then return false, reason end
  local visible = not ToDo.Targeting.hud:IsShown()
  local updated, updateReason = ToDo.Targeting.SetHUDVisible(visible)
  if not updated then return false, updateReason end
  return true, visible
end

function ToDo.Targeting.UpdateHUD(api, names, skippedCount, emptyMessage,
    targetContexts)
  local initialized, reason = ToDo.Targeting.InitializeHUD(api)
  if not initialized then return false, reason end
  local frame = ToDo.Targeting.hud
  local selected = type(names) == "table" and names or {}
  local contexts = type(targetContexts) == "table" and targetContexts or {}
  local lines = {}
  for index, name in ipairs(selected) do
    local line = tostring(index) .. ". " .. tostring(name)
    local context = contexts[name]
    local questLabels = type(context) == "table" and context.questLabels
    if type(questLabels) == "table" and #questLabels > 0 then
      line = line .. " — for quest: " .. table.concat(questLabels, ", ")
    end
    lines[index] = line
  end
  local count = tonumber(skippedCount) or 0
  if #lines == 0 then
    frame.names:SetText(emptyMessage
      or "No eligible nearby target names; the macro does nothing.")
  else
    frame.names:SetText(table.concat(lines, "\n"))
  end
  local status
  if count > 0 then
    status = tostring(count)
      .. " nearby name(s) omitted by the 255-character macro limit."
  elseif #lines > 0 then
    status = "Checked in nearest-first order."
  else
    status = "The secure target macro runs /stopmacro."
  end
  frame.status:SetText(status)
  local nameLines = math.max(1, #lines)
  local measuredNameHeight = type(frame.names.GetStringHeight) == "function"
    and tonumber(frame.names:GetStringHeight()) or nil
  local nameHeight = math.max(nameLines * 17, measuredNameHeight or 0)
  local statusHeight = count > 0 and 30 or 18
  frame.names:SetHeight(nameHeight)
  frame.status:SetHeight(statusHeight)
  frame:SetHeight(53 + nameHeight + statusHeight)
  ToDo.Targeting.hudState = {
    names = selected,
    targetContexts = contexts,
    skippedCount = count,
    status = status,
  }
  return true
end
