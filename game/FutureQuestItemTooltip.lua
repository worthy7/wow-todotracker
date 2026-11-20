local _, ToDo = ...

local Tooltip = {}
ToDo.FutureQuestItemTooltip = Tooltip

local MAX_MATCHES = 5

local function itemIDFromLink(itemLink)
  if type(itemLink) ~= "string" then return nil end
  local itemID = tonumber(itemLink:match("item:(%d+)"))
  if not itemID or itemID <= 0 or itemID ~= math.floor(itemID) then
    return nil
  end
  return itemID
end

function Tooltip.AddForItem(tooltip, route, itemID)
  itemID = tonumber(itemID)
  if tooltip == nil or type(tooltip.AddLine) ~= "function"
    or type(route) ~= "table" or not itemID then
    return 0
  end

  local matches, seen = {}, {}
  for _, step in ipairs(route) do
    if type(step) == "table" and step.kind == "objective"
      and step.futureQuestStage == true
      and tonumber(step.objectiveItemID) == itemID then
      local questID = tonumber(step.plannedForAvailableQuestID or step.questID)
      local objectiveKey = step.questObjectiveIndex or step.objectiveText or step.routeKey
      local key = tostring(questID or "") .. ":" .. tostring(objectiveKey or "")
      if not seen[key] then
        seen[key] = true
        matches[#matches + 1] = {
          questID = questID,
          questTitle = step.questTitle,
          objectiveText = step.objectiveText,
          preQuestCollectible = step.preQuestCollectible == true,
        }
      end
    end
  end
  if #matches == 0 then return 0 end

  tooltip:AddLine("Future quest objective", 1, 0.82, 0)
  local displayed = math.min(#matches, MAX_MATCHES)
  for index = 1, displayed do
    local match = matches[index]
    local questTitle = type(match.questTitle) == "string" and match.questTitle ~= ""
      and match.questTitle
      or (match.questID and ("Quest #" .. tostring(match.questID)) or "Future quest")
    tooltip:AddLine(questTitle, 0.75, 0.8, 0.82, true)
    if type(match.objectiveText) == "string" and match.objectiveText ~= "" then
      tooltip:AddLine("Objective: " .. match.objectiveText, 0.75, 0.8, 0.82, true)
    end
    if match.preQuestCollectible then
      tooltip:AddLine("Can be collected before accepting the quest.",
        0.55, 0.8, 0.55, true)
    end
  end
  if #matches > displayed then
    tooltip:AddLine(string.format("And %d more future quest objectives.",
      #matches - displayed), 0.75, 0.8, 0.82, true)
  end
  return #matches
end

function Tooltip.Initialize(getRoute, tooltip, secureHook)
  if type(getRoute) ~= "function" then
    return nil, "The future quest item tooltip requires a route provider."
  end
  tooltip = tooltip or GameTooltip
  secureHook = secureHook or hooksecurefunc
  if tooltip == nil or type(tooltip.SetBagItem) ~= "function"
    or type(tooltip.GetItem) ~= "function" or type(secureHook) ~= "function" then
    return nil, "Bag item tooltip APIs are unavailable."
  end

  local installed, installError = pcall(secureHook, tooltip, "SetBagItem",
    function(currentTooltip)
      local _, itemLink = currentTooltip:GetItem()
      local itemID = itemIDFromLink(itemLink)
      if itemID then
        Tooltip.AddForItem(currentTooltip, getRoute(), itemID)
      end
    end)
  if not installed then
    return nil, "Could not install the bag item tooltip hook: "
      .. tostring(installError)
  end
  return true
end

return Tooltip
