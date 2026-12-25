local _, ToDo = ...
if type(setfenv) == "function" and type(ToDo.Ports) == "table"
  and type(ToDo.Ports.Environment) == "function" then
  setfenv(1, ToDo.Ports.Environment())
end

ToDo.CreatePlannerTaskListControls = function(windows, read, actions)
  local Number = actions.Number
  local SetColor = actions.SetColor
  local ACCENT = actions.ACCENT
  local MUTED = actions.MUTED
  local SetStatus = actions.SetStatus
  local SetTaskListOrdering = actions.SetTaskListOrdering
  local TaskListZoneContext = actions.TaskListZoneContext
  local TaskListReadyZoneIDs = actions.TaskListReadyZoneIDs
  local SetTaskListReadyZoneWarning = actions.SetTaskListReadyZoneWarning
  local CreateBackdrop = actions.CreateBackdrop
  local function CreateOptionsDropdown(parent)
    local function sortModes()
      local settings = read.Settings()
      return ToDo.RouteSettings.GetTaskListOrderingModes(
        type(settings) == "table" and settings.taskOrderProfiles)
    end
    local availableFilters = ToDo.RouteSettings.TaskListAvailableFilterModes
    local itemSourceModes = ToDo.RouteSettings.QuestObjectiveSourceModes
    local taskFilters = {
      { id = "nearestHideCompleted", label = "Completed" },
      { id = "nearestHideFuture", label = "Future" },
      { id = "nearestHideOtherOptions", label = "Other options" },
      { id = "taskListHideRecipes", label = "Recipes" },
      { id = "taskListThisZoneOnly", label = "This zone only" },
      { id = "taskListOnlyReadyZones", label = "Only ready zones" },
      { id = "taskListLowest40Levels", label = "Lowest 40 levels" },
    }
    local dropdown = CreateFrame("Frame", nil, parent, "UIDropDownMenuTemplate")
    if type(UIDropDownMenu_SetWidth) == "function" then
      UIDropDownMenu_SetWidth(dropdown, 96)
    end
    if type(UIDropDownMenu_SetText) == "function" then
      UIDropDownMenu_SetText(dropdown, "Options")
    end

    local function refresh(level)
      if type(UIDropDownMenu_Refresh) == "function" then
        UIDropDownMenu_Refresh(dropdown, nil, level)
      end
    end
    local function openTaskOrderImportDialog()
      local dialog = windows.taskOrderImportDialog
      if not dialog then
        local template = type(BackdropTemplateMixin) == "table"
          and "BackdropTemplate" or nil
        dialog = CreateFrame(
          "Frame", "ToDoTrackerTaskOrderImportDialog", UIParent, template)
        dialog:SetSize(620, 500)
        dialog:SetPoint("CENTER")
        dialog:SetFrameStrata("DIALOG")
        dialog:SetClampedToScreen(true)
        dialog:SetMovable(true)
        dialog:EnableMouse(true)
        CreateBackdrop(dialog)
        dialog.header = CreateFrame("Frame", nil, dialog)
        dialog.header:SetPoint("TOPLEFT", dialog, "TOPLEFT", 8, -8)
        dialog.header:SetPoint("TOPRIGHT", dialog, "TOPRIGHT", -8, -8)
        dialog.header:SetHeight(38)
        dialog.header:EnableMouse(true)
        dialog.header:RegisterForDrag("LeftButton")
        dialog.header:SetScript("OnDragStart", function() dialog:StartMoving() end)
        dialog.header:SetScript("OnDragStop", function() dialog:StopMovingOrSizing() end)
        dialog.title = dialog:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        dialog.title:SetPoint("LEFT", dialog.header, "LEFT", 12, 0)
        dialog.title:SetText("Import baked task order")
        SetColor(dialog.title, ACCENT)
        dialog.close = CreateFrame("Button", nil, dialog, "UIPanelCloseButton")
        dialog.close:SetPoint("TOPRIGHT", dialog, "TOPRIGHT", -3, -3)
        dialog.help = dialog:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        dialog.help:SetPoint("TOPLEFT", dialog, "TOPLEFT", 14, -54)
        dialog.help:SetPoint("RIGHT", dialog, "RIGHT", -14, 0)
        dialog.help:SetJustifyH("LEFT")
        dialog.help:SetWordWrap(true)
        dialog.help:SetText(
          "Paste a TDT-ORDER-V1 profile. Imports are data only; the selected sort matches its task IDs against the live Task List.")
        SetColor(dialog.help, MUTED)
        dialog.scroll = CreateFrame(
          "ScrollFrame", nil, dialog, "UIPanelScrollFrameTemplate")
        dialog.scroll:SetPoint("TOPLEFT", dialog, "TOPLEFT", 12, -86)
        dialog.scroll:SetPoint("BOTTOMRIGHT", dialog, "BOTTOMRIGHT", -30, 52)
        dialog.content = CreateFrame("Frame", nil, dialog.scroll)
        dialog.content:SetSize(560, 350)
        dialog.scroll:SetScrollChild(dialog.content)
        dialog.editBox = CreateFrame("EditBox", nil, dialog.content)
        dialog.editBox:SetMultiLine(true)
        dialog.editBox:SetAutoFocus(false)
        dialog.editBox:SetFontObject(ChatFontNormal)
        dialog.editBox:SetMaxLetters(600000)
        dialog.editBox:SetJustifyH("LEFT")
        dialog.editBox:SetJustifyV("TOP")
        dialog.editBox:SetTextInsets(6, 6, 6, 6)
        dialog.editBox:SetPoint("TOPLEFT", dialog.content, "TOPLEFT", 0, 0)
        dialog.editBox:SetSize(560, 350)
        dialog.editBox:SetScript("OnTextChanged", function(editBox)
          local text = editBox:GetText() or ""
          local width = math.max(200, dialog.scroll:GetWidth() - 12)
          local charsPerLine = math.max(40, math.floor(width / 7))
          local estimatedLines = 0
          for line in (text .. "\n"):gmatch("(.-)\n") do
            estimatedLines = estimatedLines
              + math.max(1, math.ceil(#line / charsPerLine))
          end
          local measuredHeight = editBox.GetStringHeight
            and editBox:GetStringHeight() or 0
          local textHeight = math.max(estimatedLines * 16,
            Number(measuredHeight) and measuredHeight or 0)
          local height = math.max(dialog.scroll:GetHeight(), textHeight + 16)
          editBox:SetWidth(width)
          editBox:SetHeight(height)
          dialog.content:SetWidth(width)
          dialog.content:SetHeight(height)
          if dialog.scroll.UpdateScrollChildRect then
            dialog.scroll:UpdateScrollChildRect()
          end
        end)
        dialog.editBox:SetScript("OnEscapePressed", function(editBox)
          editBox:ClearFocus()
          dialog:Hide()
        end)
        dialog.status = dialog:CreateFontString(
          nil, "OVERLAY", "GameFontHighlightSmall")
        dialog.status:SetPoint("BOTTOMLEFT", dialog, "BOTTOMLEFT", 14, 34)
        dialog.status:SetPoint("RIGHT", dialog, "RIGHT", -14, 0)
        dialog.status:SetJustifyH("LEFT")
        dialog.status:SetWordWrap(true)
        SetColor(dialog.status, MUTED)
        dialog.importButton = CreateFrame(
          "Button", nil, dialog, "UIPanelButtonTemplate")
        dialog.importButton:SetSize(150, 24)
        dialog.importButton:SetPoint("BOTTOMRIGHT", dialog, "BOTTOMRIGHT", -14, 8)
        dialog.importButton:SetText("Import / replace")
        dialog.cancelButton = CreateFrame(
          "Button", nil, dialog, "UIPanelButtonTemplate")
        dialog.cancelButton:SetSize(90, 24)
        dialog.cancelButton:SetPoint(
          "RIGHT", dialog.importButton, "LEFT", -8, 0)
        dialog.cancelButton:SetText("Cancel")
        dialog.cancelButton:SetScript("OnClick", function() dialog:Hide() end)
        dialog.importButton:SetScript("OnClick", function()
          local settings = read.Settings()
          if type(settings) ~= "table" then
            dialog.status:SetText("Saved settings are unavailable.")
            return
          end
          local profiles, profile, replaced =
            ToDo.RouteSettings.ImportTaskOrderProfile(
              settings.taskOrderProfiles, dialog.editBox:GetText())
          if not profiles then
            dialog.status:SetText(tostring(profile))
            return
          end
          settings.taskOrderProfiles = profiles
          local ordering = ToDo.RouteSettings.TaskOrderOrderingID(profile.id)
          refresh(2)
          dialog:Hide()
          local started, reason
          if type(SetTaskListOrdering) == "function" then
            started, reason = SetTaskListOrdering(ordering)
          else
            started, reason = false, "Task List ordering is unavailable."
          end
          if started == true then
            dropdown:SetSelection(ordering)
            SetStatus((replaced and "Replaced" or "Imported")
              .. " and selected baked order: " .. profile.name .. ".")
          else
            SetStatus((replaced and "Replaced" or "Imported")
              .. " baked order: " .. profile.name .. ". "
              .. tostring(reason or "Select it from Sort when the Task List is ready."))
          end
        end)
        windows.taskOrderImportDialog = dialog
      end
      dialog.status:SetText("")
      dialog:Show()
      dialog.editBox:SetFocus()
    end
    local function toggleTaskFilter(option, checked)
      local settings = read.Settings()
      if option.id == "taskListThisZoneOnly" then
        if type(checked) ~= "boolean" then
          checked = settings.taskListThisZoneOnly ~= true
        end
        local zoneContext = TaskListZoneContext()
        local automaticInDungeon = type(zoneContext) == "table"
          and zoneContext.isDungeonInstance == true
        settings.taskListThisZoneOnly = checked
        if checked and not zoneContext then
          SetStatus("Could not determine the current zone; only future tasks can be shown.")
        end
        if windows.frame and type(windows.frame.Render) == "function" then
          windows.frame.Render()
        end
        if ToDo._taskListMode == true
          and type(ToDo.AutoTrackTaskListTop) == "function" then
          ToDo.AutoTrackTaskListTop()
        end
        refresh(2)
        SetStatus(automaticInDungeon
          and ("This zone only remains active in the dungeon; outside preference "
            .. (checked and "enabled." or "disabled."))
          or ("This zone only filter " .. (checked and "enabled." or "disabled.")))
        return
      end
      if option.id == "taskListOnlyReadyZones" then
        if type(checked) ~= "boolean" then
          checked = settings.taskListOnlyReadyZones ~= true
        end
        settings.taskListOnlyReadyZones = checked
        local warning
        if checked then
          local readyZones, reason = TaskListReadyZoneIDs()
          if not readyZones then
            warning = "Only ready zones filter unavailable: " .. tostring(reason)
          end
        end
        SetTaskListReadyZoneWarning(warning)
        if windows.frame and type(windows.frame.Render) == "function" then
          windows.frame.Render()
        end
        if ToDo._taskListMode == true
          and type(ToDo.AutoTrackTaskListTop) == "function" then
          ToDo.AutoTrackTaskListTop()
        end
        refresh(2)
        SetStatus(warning or ("Only ready zones filter "
          .. (checked and "enabled." or "disabled.")))
        return
      end
      if option.id == "taskListLowest40Levels" then
        if type(checked) ~= "boolean" then
          checked = settings.taskListLowest40Levels ~= true
        end
        local previousValue = settings.taskListLowest40Levels == true
        settings.taskListLowest40Levels = checked
        if windows.frame and type(windows.frame.Render) == "function" then
          windows.frame.Render()
        end
        if ToDo._taskListMode == true then
          if type(SetTaskListOrdering) ~= "function" then
            settings.taskListLowest40Levels = previousValue
            if windows.frame and type(windows.frame.Render) == "function" then
              windows.frame.Render()
            end
            SetStatus("Lowest 40 levels filter could not be applied: Task List ordering is unavailable.")
            return
          end
          local ordering = ToDo.RouteSettings.NormalizeTaskListOrdering(
            settings.taskListOrdering)
          local started, reason = SetTaskListOrdering(
            ordering, false, nil, {
              preserveSnapshot = true,
              trigger = "task-list-lowest-level-filter",
            })
          if started ~= true then
            settings.taskListLowest40Levels = previousValue
            if windows.frame and type(windows.frame.Render) == "function" then
              windows.frame.Render()
            end
            SetStatus("Lowest 40 levels filter could not be applied: "
              .. tostring(reason or "task ordering failed."))
            return
          end
          if type(ToDo.AutoTrackTaskListTop) == "function" then
            ToDo.AutoTrackTaskListTop()
          end
        end
        refresh(2)
        return
      end
      if type(checked) ~= "boolean" then
        checked = settings[option.id] ~= false
      end
      settings[option.id] = not checked
      if windows.frame and type(windows.frame.Render) == "function" then
        windows.frame.Render()
      end
      if ToDo._taskListMode == true
        and type(ToDo.AutoTrackTaskListTop) == "function" then
        ToDo.AutoTrackTaskListTop()
      end
      refresh(2)
      if option.id == "nearestHideOtherOptions" then
        SetStatus(option.label .. " " .. (checked and "shown." or "hidden."))
      elseif option.id == "taskListHideRecipes" then
        SetStatus("Recipe tasks " .. (checked and "shown." or "hidden."))
      else
        SetStatus(option.label .. " tasks "
          .. (checked and "shown." or "hidden."))
      end
    end
    local function toggleAvailableFilter(option)
      local settings = read.Settings()
      local filters = type(settings) == "table" and settings.taskListAvailableFilters
      if type(filters) ~= "table" then
        SetStatus("Available-quest display filters are unavailable.")
        return
      end
      local shown = filters[option.id] == false
      filters[option.id] = shown
      if windows.frame and type(windows.frame.Render) == "function" then
        windows.frame.Render()
      end
      if ToDo._taskListMode == true
        and type(ToDo.AutoTrackTaskListTop) == "function" then
        ToDo.AutoTrackTaskListTop()
      end
      refresh(2)
      SetStatus(option.label .. " available quests " .. (shown and "shown." or "hidden."))
    end
    local function toggleItemSourceFilter(option)
      local settings = read.Settings()
      if type(settings) ~= "table" then
        SetStatus("Task List item-source display filters are unavailable.")
        return
      end
      local filters = ToDo.RouteSettings.NormalizeQuestObjectiveSources(
        settings.taskListItemSourceFilters)
      filters[option.id] = not filters[option.id]
      settings.taskListItemSourceFilters = filters
      if windows.frame and type(windows.frame.Render) == "function" then
        windows.frame.Render()
      end
      refresh(2)
      SetStatus(option.label .. " item sources "
        .. (filters[option.id] and "shown." or "hidden."))
    end
    local function toggleRecalculateTravel()
      local settings = read.Settings()
      if type(settings) ~= "table" then
        SetStatus("Task List travel-recalculation settings are unavailable.")
        return
      end
      settings.taskListRecalculateTravelAfterMovement =
        settings.taskListRecalculateTravelAfterMovement ~= true
      if settings.taskListRecalculateTravelAfterMovement then
        if type(ToDo.CheckTaskListMovementResort) == "function" then
          ToDo.CheckTaskListMovementResort(true)
        end
      elseif type(ToDo.StopTaskListMovementResortCheck) == "function" then
        ToDo.StopTaskListMovementResortCheck()
      end
      if windows.frame and type(windows.frame.Render) == "function" then
        windows.frame.Render()
      end
      refresh(1)
      SetStatus("Automatic travel recalculation after movement "
        .. (settings.taskListRecalculateTravelAfterMovement
          and "enabled." or "disabled."))
    end

    local function openExplorerWindow(method, unavailableMessage)
      local explorer = ToDo.TaskExplorer
      local open = type(explorer) == "table" and explorer[method]
      if type(open) == "function" then
        open()
      else
        SetStatus(unavailableMessage)
      end
    end

    if type(UIDropDownMenu_Initialize) == "function" then
      UIDropDownMenu_Initialize(dropdown, function(_, level, menuList)
        level = level or 1
        if level == 1 then
          for _, submenu in ipairs({
              { label = "Filter", id = "filter" },
              { label = "Sort", id = "sort" },
            }) do
            local info = UIDropDownMenu_CreateInfo()
            info.text = submenu.label
            info.hasArrow = true
            info.menuList = submenu.id
            info.notCheckable = true
            UIDropDownMenu_AddButton(info, level)
          end
          local importInfo = UIDropDownMenu_CreateInfo()
          importInfo.text = "Import baked order..."
          importInfo.notCheckable = true
          importInfo.func = openTaskOrderImportDialog
          UIDropDownMenu_AddButton(importInfo, level)
          for _, option in ipairs({
              { label = "Zone Guide", method = "OpenZonePrep",
                unavailableMessage = "Zone Guide window is unavailable." },
              { label = "Abandon Quests", method = "OpenAbandons",
                unavailableMessage = "Abandon window is unavailable." },
            }) do
            local method = option.method
            local unavailableMessage = option.unavailableMessage
            local info = UIDropDownMenu_CreateInfo()
            info.text = option.label
            info.notCheckable = true
            info.func = function()
              openExplorerWindow(method, unavailableMessage)
            end
            UIDropDownMenu_AddButton(info, level)
          end
          local info = UIDropDownMenu_CreateInfo()
          info.text = "Recalculate on run"
          info.isNotRadio = true
          info.keepShownOnClick = true
          info.tooltipTitle = "Recalculate on run"
          info.tooltipText = "After moving 20 yards, recalculate travel estimates to tasks visible in the Task List; active display filters limit the rows measured. The selected sorter determines whether rows reorder; By level reorders tasks within the same level by travel time, while Current route plan, Zone plan, and baked orders keep their order."
          info.tooltipOnButton = true
          info.checked = function()
            local settings = read.Settings()
            return type(settings) == "table"
              and settings.taskListRecalculateTravelAfterMovement == true
          end
          info.func = toggleRecalculateTravel
          UIDropDownMenu_AddButton(info, level)
        elseif menuList == "filter" then
          for _, option in ipairs(availableFilters) do
            local info = UIDropDownMenu_CreateInfo()
            info.text = "Available: " .. option.label
            info.isNotRadio = true
            info.keepShownOnClick = true
            info.checked = function()
              local settings = read.Settings()
              local filters = type(settings) == "table"
                and settings.taskListAvailableFilters
              return type(filters) == "table" and filters[option.id] ~= false
            end
            info.func = function()
              toggleAvailableFilter(option)
            end
            UIDropDownMenu_AddButton(info, level)
          end
          for _, option in ipairs(taskFilters) do
            local info = UIDropDownMenu_CreateInfo()
            info.text = option.id == "nearestHideOtherOptions"
              and option.label or "Task: " .. option.label
            info.isNotRadio = true
            info.keepShownOnClick = true
            info.checked = function()
              local settings = read.Settings()
              if option.id == "taskListThisZoneOnly" then
                local zoneContext = TaskListZoneContext()
                return settings.taskListThisZoneOnly == true
                  or type(zoneContext) == "table"
                    and zoneContext.isDungeonInstance == true
              elseif option.id == "taskListOnlyReadyZones" then
                return settings.taskListOnlyReadyZones == true
              elseif option.id == "taskListLowest40Levels" then
                return settings.taskListLowest40Levels == true
              end
              return settings[option.id] == false
            end
            if option.id == "taskListThisZoneOnly" then
              info.tooltipText = "Automatically active inside dungeon instances; the saved setting controls whether it also applies outside."
            elseif option.id == "taskListLowest40Levels" then
              info.tooltipText = "Keep all tasks for the 40 lowest-level unique quests, including available and future quests. Quest levels not known to Questie sort last; non-quest tasks remain visible."
            end
            info.func = function(_, _, _, checked)
              toggleTaskFilter(option, checked)
            end
            UIDropDownMenu_AddButton(info, level)
          end
          for _, option in ipairs(itemSourceModes) do
            local info = UIDropDownMenu_CreateInfo()
            info.text = "Item source: " .. option.label
            info.isNotRadio = true
            info.keepShownOnClick = true
            info.checked = function()
              local settings = read.Settings()
              local filters = type(settings) == "table"
                and ToDo.RouteSettings.NormalizeQuestObjectiveSources(
                  settings.taskListItemSourceFilters)
              return filters and filters[option.id] == true
            end
            info.func = function()
              toggleItemSourceFilter(option)
            end
            UIDropDownMenu_AddButton(info, level)
          end
        elseif menuList == "sort" then
          for _, mode in ipairs(sortModes()) do
            local modeID = mode.id
            local info = UIDropDownMenu_CreateInfo()
            info.text = mode.label
            info.value = modeID
            info.tooltipTitle = mode.label
            info.tooltipText = mode.description
            info.tooltipOnButton = true
            info.func = function()
              local changed, reason
              if type(SetTaskListOrdering) == "function" then
                changed, reason = SetTaskListOrdering(modeID)
              else
                changed, reason = false, "Ordering is unavailable."
              end
              if changed == false then
                SetStatus(tostring(reason))
              else
                dropdown:SetSelection(modeID)
              end
            end
            info.checked = dropdown.selectedValue == modeID
            UIDropDownMenu_AddButton(info, level)
          end
        end
      end)
    end
    function dropdown:SetSelection(value)
      self.selectedValue = value
      for _, mode in ipairs(sortModes()) do
        if mode.id == value then
          self.selectedLabel = mode.label
          break
        end
      end
      if type(UIDropDownMenu_SetText) == "function" then
        UIDropDownMenu_SetText(self, "Options")
      end
    end
    local settings = read.Settings()
    dropdown:SetSelection(ToDo.RouteSettings.NormalizeTaskListOrdering(
      type(settings) == "table" and settings.taskListOrdering or nil))
    return dropdown
  end

  return {
    CreateOptionsDropdown = CreateOptionsDropdown,
  }
end
