local _, ToDo = ...
ToDo = ToDo or {}

local Confirmation = {}
ToDo.RouteActionConfirmation = Confirmation

local flightEvents = {
  TAXIMAP_OPENED = true,
  TAXI_NODE_STATUS_CHANGED = true,
  MAP_EXPLORATION_UPDATED = true,
}

function Confirmation.ExpectedAction(step)
  if type(step) ~= "table" then return nil end
  local questID = tonumber(step.questID)
  if step.kind == "objective" and questID and step.questObjectiveIndex then
    return {
      type = "completeQuestObjective",
      questID = questID,
      objectiveID = step.questObjectiveIndex,
      required = step.objectiveRequired,
      event = "QUEST_LOG_UPDATE",
    }
  end
  if step.kind == "turnin" and questID then
    return { type = "turnInQuest", questID = questID, event = "QUEST_TURNED_IN" }
  end
  if step.kind == "availableQuest" and questID then
    return { type = "acceptQuest", questID = questID, event = "QUEST_ACCEPTED" }
  end
  if step.kind == "flightPath" then
    local point = step.point or (type(step.points) == "table" and step.points[1])
    local nodeID = type(point) == "table" and tonumber(point.nodeID)
    if nodeID then
      return {
        type = step.flightPathStatus == "undiscovered"
          and "learnFlightPath" or "inspectFlightPath",
        flightPathID = nodeID,
        event = "TAXI_NODE_STATUS_CHANGED",
      }
    end
  end
end

function Confirmation.RequiresFullRouteRefresh(result)
  return type(result) == "table"
    and result.status == "confirmed"
    and type(result.expected) == "table"
    and result.expected.type == "completeQuestObjective"
end

function Confirmation.ApplyToRoute(steps, index, result, replacements)
  if type(steps) ~= "table" or type(index) ~= "number"
    or index < 1 or index ~= math.floor(index) or type(result) ~= "table" then
    return nil, nil, false
  end
  if not steps[index] or result.status == "mismatch" then
    return steps, index, false
  end

  local nextSteps = {}
  for stepIndex, step in ipairs(steps) do
    if stepIndex ~= index then
      nextSteps[#nextSteps + 1] = step
    elseif result.status == "progress" then
      local updated = {}
      for key, value in pairs(step) do updated[key] = value end
      if result.expected.type == "completeQuestObjective" then
        updated.objectiveCurrent = result.actual.current or updated.objectiveCurrent
        updated.objectiveRequired = result.actual.required or updated.objectiveRequired
        if updated.objectiveRequired and updated.objectiveCurrent then
          updated.progressText = string.format("%s/%s",
            tostring(updated.objectiveCurrent), tostring(updated.objectiveRequired))
        end
      end
      nextSteps[#nextSteps + 1] = updated
      index = #nextSteps
    else
      for _, replacement in ipairs(replacements or {}) do
        nextSteps[#nextSteps + 1] = replacement
      end
    end
  end
  local nextIndex = #nextSteps > 0 and math.min(index, #nextSteps) or nil
  return nextSteps, nextIndex, true
end

local function findObjectiveChange(diff, questID, objectiveID)
  for _, change in ipairs(type(diff) == "table" and diff.objectives or {}) do
    if tonumber(change.questID) == questID
      and tonumber(change.objectiveID) == objectiveID then
      return change
    end
  end
end

function Confirmation.ObserveQuest(step, eventName, eventQuestID, diff, snapshot)
  local expected = Confirmation.ExpectedAction(step)
  if not expected or expected.type == "learnFlightPath"
    or expected.type == "inspectFlightPath" then
    return nil
  end

  local questID = expected.questID
  local changed = type(diff) == "table" and diff.changedQuestIDs
    and diff.changedQuestIDs[questID] == true
  local actualQuest = type(snapshot) == "table" and snapshot[questID]
  if expected.type == "completeQuestObjective" then
    if eventName ~= "QUEST_LOG_UPDATE" and eventName ~= "QUEST_WATCH_UPDATE" then
      return nil
    end
    local objectiveChange = findObjectiveChange(diff, questID, expected.objectiveID)
    if not objectiveChange and not changed then return nil end
    if not objectiveChange or type(actualQuest) ~= "table"
      or type(objectiveChange.current) ~= "table" then
      return {
        status = "mismatch",
        expected = expected,
        actual = {
          questID = questID,
          changed = true,
          active = actualQuest ~= nil,
        },
      }
    end
    local actualObjective = objectiveChange.current
    local current = type(actualObjective) == "table"
      and tonumber(actualObjective.numFulfilled) or step.objectiveCurrent
    local required = type(actualObjective) == "table"
      and tonumber(actualObjective.numRequired) or expected.required
    local complete = type(actualObjective) == "table"
      and actualObjective.finished == true
    if required and current and current >= required then complete = true end
    return {
      status = complete and "confirmed" or "progress",
      expected = expected,
      actual = {
        questID = questID,
        objectiveID = expected.objectiveID,
        current = current,
        required = required,
        complete = complete,
      },
    }
  end

  if expected.type == "turnInQuest" then
    if eventName ~= "QUEST_TURNED_IN" or tonumber(eventQuestID) ~= questID then return nil end
    local removed = type(diff) == "table" and diff.removedQuestIDs
      and diff.removedQuestIDs[questID] == true
    if not removed and actualQuest ~= nil then
      return {
        status = "mismatch",
        expected = expected,
        actual = { questID = questID, active = true },
      }
    end
    if removed or actualQuest == nil then
      return {
        status = "confirmed",
        expected = expected,
        actual = { questID = questID, active = false },
      }
    end
    return nil
  end

  if expected.type == "acceptQuest" then
    if eventName ~= "QUEST_ACCEPTED" and eventName ~= "QUEST_LOG_UPDATE" then
      return nil
    end
    if eventName == "QUEST_ACCEPTED" and tonumber(eventQuestID) ~= questID then
      return nil
    end
    local added = type(diff) == "table" and diff.addedQuestIDs
      and diff.addedQuestIDs[questID] == true
    if added or actualQuest ~= nil then
      return {
        status = "confirmed",
        expected = expected,
        actual = { questID = questID, active = true },
      }
    end
    if changed then
      return {
        status = "mismatch",
        expected = expected,
        actual = { questID = questID, active = false },
      }
    end
  end
end

function Confirmation.ObserveFlightPath(step, eventName, status)
  local expected = Confirmation.ExpectedAction(step)
  if not expected or (expected.type ~= "learnFlightPath"
    and expected.type ~= "inspectFlightPath") or not flightEvents[eventName] then
    return nil
  end
  if expected.type == "learnFlightPath" and status == "notDiscovered" then
    return {
      status = "progress",
      expected = expected,
      actual = { flightPathID = expected.flightPathID, status = status },
    }
  end
  if status == "discovered" or (expected.type == "inspectFlightPath"
    and status == "notDiscovered") then
    return {
      status = "confirmed",
      expected = expected,
      actual = { flightPathID = expected.flightPathID, status = status },
    }
  end
  return {
    status = "mismatch",
    expected = expected,
    actual = { flightPathID = expected.flightPathID, status = status or "unknown" },
  }
end

return Confirmation
