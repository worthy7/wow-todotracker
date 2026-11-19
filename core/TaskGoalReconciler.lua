local _, ToDo = ...
ToDo = ToDo or {}

local Reconciler = {}
ToDo.TaskGoalReconciler = Reconciler

local REQUIREMENT_FIELDS = {
  "requiredLevel", "requiredMaxLevel", "requiredFaction", "requiredClasses",
  "requiredRaces", "requiredSkill", "requiredSpell", "requiredMinRep",
  "requiredMaxRep", "preQuestSingle", "preQuestGroup", "parentQuest",
  "availableStartingWith", "availableUntilCompleted", "disabledByQuest",
  "exclusiveTo",
}

local function copyFields(source, fields)
  local result = {}
  for _, key in ipairs(fields) do
    if source[key] ~= nil then result[key] = source[key] end
  end
  return result
end

function Reconciler.ReconcileQuestGoals(goals, catalog)
  if type(goals) ~= "table" then return nil, "Quest goals must be a table." end
  catalog = catalog or ToDo.MasterDataCatalog
  if type(catalog) ~= "table" or type(catalog.GetQuestTaskData) ~= "function" then
    return nil, "Quest task reconciliation is unavailable."
  end

  local reconciled = {}
  for _, goal in ipairs(goals) do
    if type(goal) ~= "table" then return nil, "A quest goal is invalid." end
    local questID = tonumber(goal.questID or goal.id)
    if not questID or questID <= 0 or questID ~= math.floor(questID) then
      return nil, "A quest goal has an invalid quest ID."
    end
    local ok, plan, reason = pcall(catalog.GetQuestTaskData, questID)
    if not ok or type(plan) ~= "table" then
      return nil, "Could not reconcile quest " .. tostring(questID) .. ": "
        .. tostring(ok and reason or plan)
    end

    local record = type(goal.record) == "table" and goal.record or {}
    reconciled[#reconciled + 1] = {
      id = questID,
      questID = questID,
      kind = "quest",
      title = goal.title or record.name or ("Quest #" .. tostring(questID)),
      selectable = goal.blacklisted ~= true,
      status = goal.blacklisted == true and "blacklisted" or nil,
      prerequisites = {
        quest = copyFields(record, {
          "preQuestSingle", "preQuestGroup", "parentQuest", "exclusiveTo",
          "availableStartingWith", "availableUntilCompleted", "disabledByQuest",
        }),
        requirements = copyFields(record, REQUIREMENT_FIELDS),
      },
      objectives = plan.goals or {},
      locations = {
        starts = plan.starts or plan.startPointers or {},
        turnIns = plan.turnIns or plan.ends or plan.endPointers or {},
        markers = plan.markers or {},
      },
      plan = plan,
    }
  end
  return reconciled
end
