-- Polestar_QuestDB fallback: objective, start and turn-in locations that
-- QuestieDB lacks. Every point it adds is labelled locationSource = "Polestar";
-- it never changes a QuestieDB goal that already has locations.
local _, ToDo = ...
ToDo = ToDo or {}

local Sources = {}
ToDo.PolestarSources = Sources

local SOURCE = "Polestar"
local loadRefused = false

local function number(value)
  return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

-- Polestar loads its data addon on demand; ask it once (again after combat).
function Sources.QuestDB()
  local ports = ToDo.Ports
  local db = type(ports) == "table" and type(ports.Get) == "function" and ports.Get("polestar")
  if type(db) ~= "table" or type(db.GetQuest) ~= "function" then return nil end
  if type(db.IsLoaded) ~= "function" or db.IsLoaded() then return db end
  if loadRefused or type(db.Load) ~= "function" then return nil end
  local ok, loaded, reason = pcall(db.Load)
  if ok and loaded and db.IsLoaded() then return db end
  if not ok or reason ~= "combat" then loadRefused = true end
  return nil
end

function Sources.IsReady()
  return Sources.QuestDB() ~= nil
end

local function livePoint(mapID, x, y, name)
  local geometry = ToDo.WorldContext
  -- Spawns in Polestar's Era frame ("e") need its Era map bounds; only
  -- live-frame coordinates are read as client map positions.
  if type(geometry) ~= "table" or type(geometry.World) ~= "function"
    or not number(tonumber(x)) or not number(tonumber(y)) then
    return nil
  end
  local point = geometry.World(mapID, tonumber(x) / 100, tonumber(y) / 100, name)
  if point then point.locationSource = SOURCE end
  return point
end

local function entityPoints(entity, entityType, points)
  points = points or {}
  if type(entity) ~= "table" then return points end
  for _, spawn in ipairs(type(entity.spawns) == "table" and entity.spawns or {}) do
    if type(spawn) == "table" and spawn.f == nil then
      local point = livePoint(spawn.map, spawn.x, spawn.y, entity.name)
      if point then
        point.recordID = entity.id
        point.targetName = entity.name
        point.locationEntityType = entityType
        points[#points + 1] = point
      end
    end
  end
  return points
end

local function lookup(db, method, id)
  if type(db[method]) ~= "function" or not number(tonumber(id)) then return nil end
  local ok, value = pcall(db[method], tonumber(id))
  return ok and type(value) == "table" and value or nil
end

-- Points and a label for one Polestar objective { kind, id, count, map, x, y, f }.
local function objectivePoints(db, objective)
  local kind, id = objective.kind, objective.id
  if kind == "kill" or kind == "talk" then
    local npc = lookup(db, "GetNpc", id)
    return entityPoints(npc, kind == "kill" and "enemy" or "npc"), npc and npc.name, { id }
  elseif kind == "object" then
    local object = lookup(db, "GetObject", id)
    return entityPoints(object, "object"), object and object.name
  elseif kind == "item" then
    local item = lookup(db, "GetItem", id)
    local points, dropperIDs = {}, {}
    for _, dropper in ipairs(item and item.droppers or {}) do
      dropperIDs[#dropperIDs + 1] = dropper.id
      entityPoints(lookup(db, "GetNpc", dropper.id), "enemy", points)
    end
    local questie = ToDo.QuestieSources
    for _, source in ipairs(item and item.objects or {}) do
      local object = lookup(db, "GetObject", source.id)
      if not (object and questie and questie.IsRandomLootChestName
        and questie.IsRandomLootChestName(object.name)) then
        entityPoints(object, "object", points)
      end
    end
    return points, item and item.name, dropperIDs
  elseif kind == "event" then
    local point = objective.f == nil
      and livePoint(objective.map, objective.x, objective.y, "Quest event")
    return { point or nil }, nil
  end
  return {}
end

local GOAL_KIND = { kill = "npc", talk = "npc", object = "object", item = "item", event = "event" }

local function goalMatches(goal, objective)
  if type(goal) ~= "table" or goal.kind ~= GOAL_KIND[objective.kind] then return false end
  if goal.kind == "event" then return true end
  local id = tonumber(objective.id)
  if tonumber(goal.id) == id then return true end
  if goal.kind == "npc" then
    for _, npcID in ipairs(type(goal.npcIDs) == "table" and goal.npcIDs or {}) do
      if tonumber(npcID) == id then return true end
    end
  end
  return false
end

local function relationRecords(db, relation)
  local records = {}
  if type(relation) ~= "table" then return records end
  for _, field in ipairs({ "npc", "object" }) do
    for _, id in ipairs(type(relation[field]) == "table" and relation[field] or {}) do
      local entity = lookup(db, field == "npc" and "GetNpc" or "GetObject", id)
      local points = entityPoints(entity, field)
      if #points > 0 then
        records[#records + 1] = {
          id = id,
          name = entity.name,
          positions = points,
          locationSource = SOURCE,
        }
      end
    end
  end
  return records
end

local DETAIL = "Using Polestar quest database locations; QuestieDB has none for this objective."

-- Fills a QuestieDB quest task plan in place where QuestieDB has no data.
function Sources.EnrichQuestPlan(plan, questID)
  if type(plan) ~= "table" then return plan end
  local db = Sources.QuestDB()
  if not db then return plan end
  local quest = lookup(db, "GetQuest", questID)
  if not quest then return plan end
  plan.goals = type(plan.goals) == "table" and plan.goals or {}
  plan.missing = tonumber(plan.missing) or 0

  local matchedGoals, missingObjectives = {}, {}
  for _, objective in ipairs(type(quest.objectives) == "table" and quest.objectives or {}) do
    local found
    for goalIndex, goal in ipairs(plan.goals) do
      if not matchedGoals[goalIndex] and goalMatches(goal, objective) then
        found = goalIndex
        break
      end
    end
    if found then
      matchedGoals[found] = true
      local goal = plan.goals[found]
      goal.points = type(goal.points) == "table" and goal.points or {}
      if #goal.points == 0 then
        local points = objectivePoints(db, objective)
        if #points > 0 then
          for _, point in ipairs(points) do goal.points[#goal.points + 1] = point end
          goal.locationSource = SOURCE
          goal.locationDetail = DETAIL
          plan.missing = math.max(0, plan.missing - 1)
        end
      end
    elseif GOAL_KIND[objective.kind] then
      missingObjectives[#missingObjectives + 1] = objective
    end
  end

  -- Only when every QuestieDB objective goal has a Polestar counterpart are the
  -- leftover Polestar objectives missing from QuestieDB rather than described
  -- differently; otherwise adding them could duplicate a goal.
  local everyGoalMatched = true
  for goalIndex, goal in ipairs(plan.goals) do
    if type(goal) == "table" and not goal.mapless and not matchedGoals[goalIndex] then
      everyGoalMatched = false
    end
  end
  if everyGoalMatched then
    for _, objective in ipairs(missingObjectives) do
      local kind, id = GOAL_KIND[objective.kind], tonumber(objective.id)
      local points, name, npcIDs = objectivePoints(db, objective)
      local label = name or (kind == "event" and "Quest event")
        or string.format("%s #%s", kind, tostring(id))
      plan.goals[#plan.goals + 1] = {
        kind = kind,
        id = id,
        npcIDs = npcIDs or {},
        itemID = kind == "item" and id or nil,
        label = label,
        count = tonumber(objective.count) or 1,
        record = {
          id = kind == "event" and ("quest-event:" .. tostring(questID) .. ":polestar")
            or (kind .. ":" .. tostring(id)),
          gameId = id,
          kind = kind,
          name = label,
        },
        points = points,
        sources = {},
        locationSource = SOURCE,
        locationDetail = "Using the Polestar quest database; QuestieDB has no record of this objective.",
      }
      if #points == 0 then plan.missing = plan.missing + 1 end
    end
  end

  for field, relation in pairs({ starts = quest.start, turnIns = quest.finish }) do
    if type(plan[field]) ~= "table" or #plan[field] == 0 then
      local records = relationRecords(db, relation)
      if #records > 0 then
        plan[field] = records
        plan[field == "starts" and "startReason" or "turnInReason"] = nil
      end
    end
  end
  return plan
end
