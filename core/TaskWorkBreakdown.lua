local _, ToDo = ...
ToDo = ToDo or {}

local WorkBreakdown = {}
ToDo.TaskWorkBreakdown = WorkBreakdown

local function number(value)
  value = tonumber(value)
  if value and value == value and value ~= math.huge and value ~= -math.huge then
    return value
  end
end

local function evaluate(node, state)
  if type(node) ~= "table" then return nil, "A work-breakdown node must be a table." end
  local kind = node.kind
  if kind == "all" or kind == "any" then
    if type(node.children) ~= "table" then
      return nil, "A " .. kind .. " work-breakdown node needs child nodes."
    end
    local children, completed = {}, 0
    for index, child in ipairs(node.children) do
      local result, err = evaluate(child, state)
      if not result then return nil, err end
      children[index] = result
      if result.complete then completed = completed + 1 end
    end
    local complete = kind == "all"
      and completed == #children
      or kind == "any" and completed > 0
    return {
      kind = kind,
      complete = complete,
      completedChildren = completed,
      requiredChildren = kind == "all" and #children or (#children > 0 and 1 or 0),
      children = children,
    }
  end

  if kind == "quantity" then
    local required = number(node.required)
    if not required or required <= 0 then
      return nil, "A quantity requirement needs a positive required count."
    end
    local current = number(node.current) or 0
    if node.progressID ~= nil then
      if type(node.progressID) ~= "string" or node.progressID == "" then
        return nil, "A quantity progress ID must be a non-empty string."
      end
      local progress = state.progress[node.progressID]
      if progress ~= nil and not number(progress) then
        return nil, "Progress counts must be numbers."
      end
      current = number(progress) or current
    elseif node.itemID ~= nil then
      local itemID = number(node.itemID)
      if not itemID or itemID <= 0 or itemID ~= math.floor(itemID) then
        return nil, "An inventory quantity needs a positive item ID."
      end
      if type(node.sources) ~= "table" then
        return nil, "An inventory quantity needs a list of source inventories."
      end
      local inventoryCurrent, foundInventory = 0, false
      for _, source in ipairs(node.sources) do
        if type(source) ~= "string" or source == "" then
          return nil, "An inventory source must be a non-empty string."
        end
        local inventory = state.inventory[source]
        if inventory ~= nil and type(inventory) ~= "table" then
          return nil, "Inventory source '" .. source .. "' must be a table."
        end
        if type(inventory) == "table" then foundInventory = true end
        local rawAmount = type(inventory) == "table"
          and (inventory[itemID] or inventory[tostring(itemID)]) or nil
        local amount = rawAmount == nil and 0 or number(rawAmount)
        if not amount or amount < 0 then
          return nil, "Inventory counts must be non-negative numbers."
        end
        inventoryCurrent = inventoryCurrent + amount
      end
      if foundInventory then current = inventoryCurrent end
    end
    return {
      kind = kind,
      complete = current >= required,
      current = current,
      required = required,
      remaining = math.max(0, required - current),
    }
  end

  if kind == "action" then
    if type(node.actionID) ~= "string" or node.actionID == "" then
      return nil, "An action requirement needs a non-empty action ID."
    end
    return {
      kind = kind,
      complete = state.completedActions[node.actionID] == true,
      actionID = node.actionID,
    }
  end

  return nil, "Unsupported work-breakdown node kind: " .. tostring(kind)
end

function WorkBreakdown.Evaluate(node, state)
  if type(state) ~= "table" then return nil, "A work-breakdown state must be a table." end
  return evaluate(node, {
    inventory = type(state.inventory) == "table" and state.inventory or {},
    progress = type(state.progress) == "table" and state.progress or {},
    completedActions = type(state.completedActions) == "table"
      and state.completedActions or {},
  })
end

function WorkBreakdown.ApplyTaskProgress(task, state)
  if type(task) ~= "table" then return nil, "A task must be a table." end
  if type(task.workBreakdown) ~= "table" then
    return nil, "A task needs a work-breakdown graph."
  end
  local progress, err = WorkBreakdown.Evaluate(task.workBreakdown, state)
  if not progress then return nil, err end

  local updated = {}
  for field, value in pairs(task) do updated[field] = value end
  updated.workBreakdownProgress = progress
  updated.objectiveSatisfied = progress.complete
  if progress.kind == "quantity" then
    updated.objectiveCurrent = progress.current
    updated.objectiveRequired = progress.required
  end
  return updated
end

return WorkBreakdown
