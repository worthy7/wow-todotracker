local _, ToDo = ...

-- Flags bag items needed by loaded quests so they are not sold: a tooltip
-- warning and a chat warning when one leaves the bags while a merchant is open.
-- Independent of the route.
local Keep = {}
ToDo.QuestItemKeep = Keep

local MAX_TOOLTIP_QUESTS = 5

local function itemIDFromLink(itemLink)
  local itemID = type(itemLink) == "string" and tonumber(itemLink:match("item:(%d+)"))
  return itemID and itemID > 0 and itemID or nil
end

-- Returns { [itemID] = { { questID, title, future, required }, ... } }.
function Keep.BuildIndex(snapshot, getQuestTaskData, yieldWork, isQuestBlacklisted)
  local index = {}
  local function continueWork()
    return type(yieldWork) ~= "function" or yieldWork() ~= false
  end
  local function add(itemID, reason)
    itemID = tonumber(itemID)
    if not itemID or itemID <= 0 then return end
    local reasons = index[itemID] or {}
    index[itemID] = reasons
    for _, existing in ipairs(reasons) do
      if existing.key == reason.key then
        existing.required = existing.required or reason.required
        return
      end
    end
    reasons[#reasons + 1] = reason
  end

  local quests, order = {}, {}
  local function noteQuest(task)
    local questID = tonumber(task.plannedForAvailableQuestID or task.questID)
    if not questID then return end
    if type(isQuestBlacklisted) == "function" and isQuestBlacklisted(questID) == true then
      return
    end
    local quest = quests[questID]
    if not quest then
      quest = { questID = questID, future = true }
      quests[questID] = quest
      order[#order + 1] = quest
    end
    quest.title = quest.title or task.questTitle
    if task.kind ~= "availableQuest" and task.futureQuestStage ~= true then
      quest.future = false
    end
    return quest
  end

  local function scan(tasks)
    for _, task in ipairs(type(tasks) == "table" and tasks or {}) do
      if type(task) == "table" then
        local quest = noteQuest(task)
        if quest then
          quest.items = quest.items or {}
          if task.objectiveItemID then
            quest.items[#quest.items + 1] = {
              itemID = task.objectiveItemID, required = task.objectiveRequired }
          end
          for _, requirement in ipairs(type(task.precollectItemRequirements) == "table"
            and task.precollectItemRequirements or {}) do
            quest.items[#quest.items + 1] = requirement
          end
        end
      end
      if not continueWork() then return false end
    end
    return true
  end
  if type(snapshot) == "table" then
    local taskListTasks = type(snapshot.taskListSeedTasks) == "table"
      and snapshot.taskListSeedTasks or snapshot.tasks
    local context = type(snapshot.planningContext) == "table"
      and snapshot.planningContext
    local contextConditionalTasks = context and context.conditionalTasks
    if not scan(taskListTasks)
      or taskListTasks ~= snapshot.tasks and not scan(snapshot.tasks)
      or not scan(snapshot.optionalTasks)
      or not scan(snapshot.conditionalTasks)
      or contextConditionalTasks ~= snapshot.conditionalTasks
        and not scan(contextConditionalTasks) then
      return nil, "cancelled"
    end
  end

  for _, quest in ipairs(order) do
    if not continueWork() then return nil, "cancelled" end
    local plan = type(getQuestTaskData) == "function" and getQuestTaskData(quest.questID)
    local items = quest.items or {}
    for _, goal in ipairs(type(plan) == "table" and type(plan.goals) == "table"
      and plan.goals or {}) do
      if type(goal) == "table" and goal.kind == "item" then
        items[#items + 1] = { itemID = goal.id, required = tonumber(goal.count) }
      end
      if not continueWork() then return nil, "cancelled" end
    end
    for _, item in ipairs(items) do
      add(item.itemID, {
        key = "quest:" .. quest.questID,
        questID = quest.questID,
        title = quest.title,
        future = quest.future,
        required = tonumber(item.required),
      })
      if not continueWork() then return nil, "cancelled" end
    end
  end
  return index
end

local function reasonText(reason)
  local title = type(reason.title) == "string" and reason.title ~= "" and reason.title
    or reason.questID and ("Quest #" .. reason.questID) or "Quest"
  local suffix = reason.future and " (not yet accepted)" or ""
  local need = reason.required and reason.required > 0
    and (" · need " .. reason.required) or ""
  return title .. need .. suffix
end

function Keep.AddTooltipLines(tooltip, reasons)
  if type(reasons) ~= "table" or #reasons == 0 then return 0 end
  tooltip:AddLine("Do not sell: needed for a quest (ToDo Tracker)", 1, 0.25, 0.25)
  local shown = math.min(#reasons, MAX_TOOLTIP_QUESTS)
  for index = 1, shown do
    tooltip:AddLine(reasonText(reasons[index]), 1, 0.82, 0, true)
  end
  if #reasons > shown then
    tooltip:AddLine(string.format("And %d more.", #reasons - shown), 1, 0.82, 0, true)
  end
  return #reasons
end

function Keep.LostItemCounts(before, after)
  local lost = {}
  for itemID, count in pairs(type(before) == "table" and before or {}) do
    local remaining = tonumber(type(after) == "table" and after[itemID]) or 0
    local previous = tonumber(count) or 0
    if remaining < previous then
      lost[#lost + 1] = { itemID = tonumber(itemID), count = previous - remaining,
      }
    end
  end
  table.sort(lost, function(a, b) return a.itemID < b.itemID end)
  return lost
end

-- Items whose bag count dropped between two bag snapshots and that are needed.
function Keep.LostItems(before, after, index)
  local lost = {}
  for _, item in ipairs(Keep.LostItemCounts(before, after)) do
    local reasons = index and index[item.itemID]
    if reasons then
      item.reasons = reasons
      lost[#lost + 1] = item
    end
  end
  return lost
end

function Keep.SoldWarning(lost, itemName)
  local titles = {}
  for index = 1, math.min(#lost.reasons, 3) do
    titles[#titles + 1] = reasonText(lost.reasons[index])
  end
  return string.format("|cffff4040Sold %s x%d, needed for %s.|r "
    .. "Buy it back from the merchant's Buyback tab.",
    itemName or ("item #" .. lost.itemID), lost.count, table.concat(titles, "; "))
end

-- getIndex returns the current item index; options.game, print, after.
function Keep.New(getIndex, options)
  options = options or {}
  local guard = { merchantOpen = false }
  local check
  local function scheduleCheck(delay)
    if guard.checkPending then return true end
    guard.checkPending = true
    if not (options.after and options.after(delay, check)) then
      guard.checkPending = false
      return false
    end
    return true
  end
  local function bagCounts()
    local game = options.game and options.game()
    if type(game) ~= "table" or type(game.GetBagItemCounts) ~= "function" then return nil end
    local ok, counts = pcall(game.GetBagItemCounts, game)
    return ok and type(counts) == "table" and counts or nil
  end
  local function itemName(itemID)
    local game = options.game and options.game()
    local getInfo = type(game) == "table" and (game.GetItemInfo
      or type(game.C_Item) == "table" and game.C_Item.GetItemInfo)
    local ok, name = pcall(type(getInfo) == "function" and getInfo or function() end, itemID)
    return ok and type(name) == "string" and name or nil
  end
  check = function()
    guard.checkPending = false
    if not guard.merchantOpen then return end
    local counts = bagCounts()
    if not counts then return end
    local losses = Keep.LostItemCounts(guard.bagCounts, counts)
    if #losses == 0 then
      guard.bagCounts = counts
      return
    end
    local index, indexPending = getIndex()
    if type(index) ~= "table" then
      if indexPending then
        scheduleCheck(0.25)
      else
        guard.bagCounts = counts
      end
      return
    end
    for _, lost in ipairs(losses) do
      local reasons = index[lost.itemID]
      if reasons then
        lost.reasons = reasons
        options.print(Keep.SoldWarning(lost, itemName(lost.itemID)))
      end
    end
    guard.bagCounts = counts
  end

  function guard.HandleEvent(event)
    if event == "MERCHANT_SHOW" then
      guard.merchantOpen = true
      guard.bagCounts = bagCounts()
      getIndex()
    elseif event == "MERCHANT_CLOSED" then
      guard.merchantOpen = false
      guard.bagCounts = nil
      guard.checkPending = false
    elseif event == "BAG_UPDATE_DELAYED" and guard.merchantOpen
      and guard.bagCounts and not guard.checkPending then
      if not scheduleCheck(0.1) then check() end
    end
  end

  local function refreshActiveTooltip(requireShown)
    local tooltip = guard.activeTooltip
    local generation = guard.tooltipGeneration
    if not tooltip or generation == guard.warnedTooltipGeneration
      or type(tooltip.GetItem) ~= "function" then
      return false
    end
    if requireShown and type(tooltip.IsShown) == "function"
      and not tooltip:IsShown() then
      return false
    end
    local _, itemLink = tooltip:GetItem()
    if itemLink ~= guard.activeTooltipLink then return false end
    local itemID = itemIDFromLink(itemLink)
    if not itemID then return false end
    local index = getIndex()
    if type(index) ~= "table"
      or Keep.AddTooltipLines(tooltip, index[itemID]) == 0 then
      return false
    end
    guard.warnedTooltipGeneration = generation
    tooltip:Show()
    return true
  end

  function guard.RefreshTooltip()
    return refreshActiveTooltip(true)
  end

  function guard.InstallTooltip(tooltip, secureHook)
    if tooltip == nil or type(tooltip.GetItem) ~= "function" then
      return nil, "Item tooltip APIs are unavailable."
    end
    local function onTooltipSetItem(currentTooltip)
      guard.tooltipGeneration = (guard.tooltipGeneration or 0) + 1
      guard.activeTooltip = currentTooltip
      local _, itemLink = currentTooltip:GetItem()
      guard.activeTooltipLink = itemLink
      refreshActiveTooltip(false)
    end

    if type(tooltip.HookScript) == "function" then
      local installed, installError = pcall(
        tooltip.HookScript, tooltip, "OnTooltipSetItem", onTooltipSetItem)
      if installed then return true end
      if type(tooltip.SetBagItem) ~= "function" or type(secureHook) ~= "function" then
        return nil, "Could not install the item tooltip script: " .. tostring(installError)
      end
    end
    if type(tooltip.SetBagItem) ~= "function" or type(secureHook) ~= "function" then
      return nil, "Item tooltip APIs are unavailable."
    end
    local installed, installError = pcall(secureHook, tooltip, "SetBagItem",
      onTooltipSetItem)
    if not installed then
      return nil, "Could not install the bag item tooltip hook: " .. tostring(installError)
    end
    return true
  end
  return guard
end

return Keep
