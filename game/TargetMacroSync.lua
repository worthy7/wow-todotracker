local _, ToDo = ...
ToDo = ToDo or {}
ToDo.Targeting = ToDo.Targeting or {}

function ToDo.Targeting.InitializeButton(api, onUpdate, inCombat)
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
  watcher:SetScript("OnUpdate", onUpdate)
  api["BINDING_NAME_CLICK ToDoTrackerTargetButton:LeftButton"] = "Target route task"
  ToDo.Targeting.button, ToDo.Targeting.watcher = button, watcher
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
