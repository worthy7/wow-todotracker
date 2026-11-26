-- Character-independent quest locations from the installed master data.
return function(addon, mapwise)
  local lib = assert(addon.Ports.Get("questieDB"), "QuestieDB is unavailable.")
  local zones, zoneError = addon.QuestieData.ZoneDB()
  assert(zones, zoneError)
  local native = assert(mapwise.NativeMap, "MapWise geometry is unavailable.")
  local terrainBoxes = assert(mapwise.TerrainIndex and mapwise.TerrainIndex.boxes,
    "MapWise terrain bounds are unavailable.")
  local boxes = {}
  for set, box in pairs(terrainBoxes) do boxes[set] = box end
  local zephrasSet, zephrasBox = native:Box(2521)
  if zephrasSet == "2991" and type(zephrasBox) == "table"
    and not (boxes[zephrasSet] and boxes[zephrasSet][0]) then
    boxes[zephrasSet] = { [0] = zephrasBox }
  end
  local networkData = assert(addon.WalkNetworkData, "Baked walking network is unavailable.")
  local network = assert(networkData.continents,
    "Baked walking network is unavailable.")
  local baseSpeed = assert(tonumber(networkData.speed), "Baked walking network speed is unavailable.")
  assert(baseSpeed > 0, "Baked walking network speed must be positive.")
  local walk = assert(addon.WalkNetwork and addon.WalkNetwork.Yards,
    "Walking distance estimator is unavailable.")
  local sources = assert(addon.QuestieSources, "Questie objective estimates are unavailable.")
  local projection = assert(addon.QuestXPProjection, "Task duration estimates are unavailable.")
  local entities = { npc = {}, object = {} }
  local questEstimates = {}
  local questLinks
  local battlegroundMaps = { [1459] = true, [1460] = true, [1461] = true, [2524] = true }

  local function chainLinks()
    if questLinks then return questLinks end
    local graph = {}
    local function link(from, to)
      from, to = tonumber(from), tonumber(to)
      if not from or not to or from <= 0 or to <= 0 or from == to
        or from ~= math.floor(from) or to ~= math.floor(to) then return end
      graph[from] = graph[from] or {}
      graph[to] = graph[to] or {}
      graph[from][to] = true
      if graph[to][from] == nil then graph[to][from] = false end
    end
    local function prerequisites(id, values)
      if type(values) == "table" then
        for _, value in pairs(values) do prerequisites(id, value) end
      else
        link(values, id)
      end
    end
    for _, id in ipairs(lib.Quest.GetAllIds()) do
      link(id, lib.Quest.Get(id, "nextQuestInChain"))
      prerequisites(id, lib.Quest.Get(id, "preQuestSingle"))
      prerequisites(id, lib.Quest.Get(id, "preQuestGroup"))
    end
    questLinks = graph
    return graph
  end

  local function projectMap(mapID, x, y)
    local set, box = native:Box(mapID)
    local world = boxes[set] and boxes[set][0]
    if not box or not world or not x or not y or x < 0 or x > 100 or y < 0 or y > 100 then
      return nil
    end
    local west = box[1] + x / 100 * (box[2] - box[1])
    local north = box[3] + y / 100 * (box[4] - box[3])
    return { set, (west - world[1]) / (world[2] - world[1]),
      (north - world[3]) / (world[4] - world[3]), mapID, x, y }
  end

  local function project(areaID, x, y)
    return projectMap(zones:GetUiMapIdByAreaId(areaID), x, y)
  end

  local function spawnPoints(spawns)
    local result, hasBattleground, hasOther = {}, false, false
    for areaID, rows in pairs(type(spawns) == "table" and spawns or {}) do
      if type(rows) ~= "table" or #rows == 0 then hasOther = true end
      for _, row in ipairs(type(rows) == "table" and rows or {}) do
        local x, y = type(row) == "table" and tonumber(row[1]), type(row) == "table" and tonumber(row[2])
        if x and y and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
          if battlegroundMaps[zones:GetUiMapIdByAreaId(areaID)] then
            hasBattleground = true
          else
            hasOther = true
          end
        else
          hasOther = true
        end
        local point = project(areaID, x, y)
        if point then result[#result + 1] = point end
      end
    end
    return result, hasBattleground and not hasOther
  end

  local function entity(kind, id)
    id = tonumber(id)
    if not id then return nil end
    if entities[kind][id] ~= nil then return entities[kind][id] or nil end
    local source = kind == "npc" and lib.Npc or lib.Object
    local row = source.GetAll(id, kind == "npc"
      and { "name", "spawns", "minLevel", "maxLevel", "subName" }
      or { "name", "spawns" })
    local result = false
    if row then
      local points, battlegroundOnly = spawnPoints(row[2])
      result = { name = row[1], points = points, battlegroundOnly = battlegroundOnly,
        minLevel = tonumber(row[3]), maxLevel = tonumber(row[4]), subName = row[5] }
    end
    entities[kind][id] = result
    return result or nil
  end

  local function item(id, seen, chain, parents)
    id = tonumber(id)
    if not id then return { { battlegroundOnly = false } } end
    seen = seen or {}
    if seen[id] then return { { battlegroundOnly = false } } end
    seen[id] = true
    local row = lib.Item.GetAll(id, { "name", "npcDrops", "objectDrops", "vendors", "itemDrops" })
    local itemName = row and row[1]
    local description = "item " .. (itemName and itemName .. " " or "") .. "(#" .. id .. ")"
    chain = chain and (chain .. " from container " .. description) or description
    local itemChain = {}
    for _, parent in ipairs(parents or {}) do itemChain[#itemChain + 1] = parent end
    itemChain[#itemChain + 1] = { id = id, name = itemName }
    local result = {}
    for index, source in ipairs({
      { "npc", "NPC drop" }, { "object", "object drop" }, { "npc", "vendor" },
    }) do
      for _, sourceID in pairs(row and type(row[index + 1]) == "table" and row[index + 1] or {}) do
        local record = entity(source[1], sourceID)
        if record then
          result[#result + 1] = { name = record.name, points = record.points,
            battlegroundOnly = record.battlegroundOnly,
            sourceKind = source[2], sourceID = tonumber(sourceID), sourceItemID = id,
            entityKind = source[1], minLevel = record.minLevel, maxLevel = record.maxLevel,
            subName = record.subName, items = itemChain,
            source = "QuestieDB: " .. chain .. " from " .. source[2] .. " (#" .. sourceID .. ")" }
        else
          result[#result + 1] = { battlegroundOnly = false }
        end
      end
    end
    for _, sourceID in pairs(row and type(row[5]) == "table" and row[5] or {}) do
      for _, record in ipairs(item(sourceID, seen, chain, itemChain)) do result[#result + 1] = record end
    end
    seen[id] = nil
    if #result == 0 then result[1] = { battlegroundOnly = false } end
    return result
  end

  local maps, continentBySet = {}, { Azeroth = 0, Kalimdor = 1, ["2991"] = 2991 }
  for set, box in pairs(boxes) do
    if type(box[0]) == "table" then
      local world, boundaries = box[0], {}
      for mapID, boundary in pairs(mapwise.Boundaries or {}) do
        if boundary.set == set then
          local name = mapwise.Locale and mapwise.Locale:DataField("maps", mapID)
          for _, ring in ipairs(boundary.rings or {}) do
            local points = {}
            for _, point in ipairs(ring) do
              points[#points + 1] = {
                (point[2] - world[1]) / (world[2] - world[1]),
                (point[1] - world[3]) / (world[4] - world[3]),
              }
            end
            boundaries[#boundaries + 1] = { mapID = mapID, name = name, points = points }
          end
        end
      end
      local graph = network[continentBySet[set]]
      local walkNetwork
      if graph then
        local nodes, edges = {}, {}
        for i = 1, #graph.nodes, 2 do
          nodes[#nodes + 1] = (graph.nodes[i + 1] - world[1]) / (world[2] - world[1])
          nodes[#nodes + 1] = (graph.nodes[i] - world[3]) / (world[4] - world[3])
        end
        for i, value in ipairs(graph.edges) do edges[i] = value end
        walkNetwork = { nodes = nodes, edges = edges, baseSpeed = baseSpeed }
      end
      maps[#maps + 1] = { id = set, boundaries = boundaries, walkNetwork = walkNetwork,
        worldBounds = { world[1], world[2], world[3], world[4] },
        continent = continentBySet[set],
        aspect = math.abs((world[2] - world[1]) / (world[4] - world[3])) }
    end
  end
  table.sort(maps, function(a, b) return a.id < b.id end)

  local function estimateQuest(bucket, activityByTask, sourceByDescription)
    if bucket.missingObjective or #bucket.pickup == 0 or #bucket.turnin == 0 then
      return nil, "Missing mapped pickup, turn-in or objective."
    end
    local continents = {}
    local function collect(task, objectiveIndex)
      for _, point in ipairs(task.points) do
        local set, bounds = point[1], boxes[point[1]]
        local continent = continentBySet[set]
        if continent ~= nil and bounds and bounds[0] then
          local world = bounds[0]
          local groups = continents[continent]
          if not groups then
            groups = { pickup = {}, turnin = {}, objectives = {} }
            continents[continent] = groups
          end
          local target = objectiveIndex and groups.objectives[objectiveIndex] or groups[task.kind]
          if not target then
            target = { index = objectiveIndex }
            groups.objectives[objectiveIndex] = target
          end
          target[#target + 1] = {
            c = continent,
            x = world[3] + point[3] * (world[4] - world[3]),
            y = world[1] + point[2] * (world[2] - world[1]),
            mapPoint = point,
          }
        end
      end
    end
    for _, task in ipairs(bucket.pickup) do collect(task) end
    for _, task in ipairs(bucket.turnin) do collect(task) end
    for index, task in ipairs(bucket.objective) do collect(task, index) end

    local bestTotal, bestPath, bestActivities, bestApproximate
    local function appendPoint(path, point)
      local p = point.mapPoint
      path[#path + 1] = { p[1], p[2], p[3] }
    end
    for _, groups in pairs(continents) do
      local valid = #groups.pickup > 0 and #groups.turnin > 0
      for index = 1, #bucket.objective do
        if not groups.objectives[index] then valid = false; break end
      end
      if valid then
        local remaining = {}
        for index = 1, #bucket.objective do remaining[index] = groups.objectives[index] end
        local current, total, path, activitySeconds, approximate = nil, 0, {}, 0, false
        while #remaining > 0 do
          local bestDistance, bestFrom, bestPoint, bestGroup
          local origins = current and { current } or groups.pickup
          for index, points in ipairs(remaining) do
            for _, from in ipairs(origins) do
              for _, to in ipairs(points) do
                local distance = walk(from, to)
                if distance and (not bestDistance or distance < bestDistance) then
                  bestDistance, bestFrom, bestPoint, bestGroup = distance, from, to, index
                end
              end
            end
          end
          if not bestDistance then valid = false; break end
          if not current then appendPoint(path, bestFrom) end
          appendPoint(path, bestPoint)
          local task = bucket.objective[remaining[bestGroup].index]
          local activity = activityByTask[task]
          if activity then
            local source = sourceByDescription[bestPoint.mapPoint[8]]
            local targetID = source and source.sourceID
            local directMob = source and source.sourceKind == "NPC drop"
              and source.sourceItemID == activity.itemID
            local mobID = activity.kind == "kill" and targetID
              or directMob and targetID or nil
            local instant = activity.kind == "collect" and source
              and source.sourceKind == "vendor"
              and source.sourceItemID == activity.itemID
            local targets = {}
            if mobID then
              local targetError
              targets, targetError = sources.MobExperienceInfo({ mobID }, activity.itemID)
              assert(targets, targetError)
            end
            local stop = {
              kind = "objective", objectiveTaskType = activity.kind,
              objectiveCurrent = 0, objectiveCurrentKnown = true,
              objectiveRequired = activity.count, mobXPRequireTargetID = true,
              mobXPTargets = targets,
              point = { recordID = mobID, itemSourceCategory = instant and "vendor" or nil },
            }
            local seconds, estimateError =
              projection.EstimateStopTaskSeconds(stop, activity.playerLevel, false)
            assert(seconds, estimateError)
            activitySeconds = activitySeconds + seconds
            local rate = targets[1] and tonumber(targets[1].dropRatePercent)
            local target = targets[1]
            local function validMobLevel(value)
              local level = tonumber(value)
              return level and level >= 1 and level <= 100 and level == math.floor(level)
            end
            local hasMobLevel = target
              and (validMobLevel(target.minLevel) or validMobLevel(target.maxLevel))
            if not instant and (not activity.count
                or mobID and (not activity.playerLevel or not hasMobLevel)
                or activity.kind == "collect"
                  and (not directMob or not rate or rate <= 0 or rate > 100)) then
              approximate = true
            end
          end
          total, current = total + bestDistance, bestPoint
          table.remove(remaining, bestGroup)
        end
        if valid then
          local bestDistance, bestFrom, bestPoint
          for _, from in ipairs(current and { current } or groups.pickup) do
            for _, to in ipairs(groups.turnin) do
              local distance = walk(from, to)
              if distance and (not bestDistance or distance < bestDistance) then
                bestDistance, bestFrom, bestPoint = distance, from, to
              end
            end
          end
          if bestDistance then
            if not current then appendPoint(path, bestFrom) end
            appendPoint(path, bestPoint)
            total = total + bestDistance
            if not bestTotal or total < bestTotal then
              bestTotal, bestPath = total, path
              bestActivities, bestApproximate = activitySeconds, approximate
            end
          end
        end
      end
    end
    if bestTotal then
      return bestTotal / baseSpeed, nil, bestPath, bestActivities, bestApproximate
    end
    return nil, "No single-continent walking itinerary with mapped locations."
  end

  return function(minLevel, maxLevel, includeUnknown, includePvP, geometryOnly)
    if geometryOnly then
      local geometry = {}
      for _, map in ipairs(maps) do
        if map.continent ~= nil then
          geometry[#geometry + 1] = { id = map.id, continent = map.continent,
            boundaries = map.boundaries, worldBounds = map.worldBounds, aspect = map.aspect }
        end
      end
      return geometry
    end
    local tasks, missing, missingObjectives = {}, 0, {}
    local activityByTask, sourceByDescription = {}, {}
    local excluded, excludedIDs, prepared = { hidden = 0, repeatable = 0, pvp = 0 }, {}, {}
    local function inRange(level)
      return (level and level > 0 and level >= minLevel and level <= maxLevel)
        or (includeUnknown and (not level or level <= 0))
    end
    local function add(quest, kind, label, records, actionKey, actionKind)
      local points = {}
      local battlegroundOnly = #records > 0
      for _, record in ipairs(records) do
        if not record.battlegroundOnly then battlegroundOnly = false end
        if record.source then sourceByDescription[record.source] = record end
        for _, point in ipairs(record.points or {}) do
          points[#points + 1] = { point[1], point[2], point[3], point[4],
            point[5], point[6], record.name or "", record.source }
        end
      end
      if #points == 0 then missing = missing + 1; return battlegroundOnly end
      tasks[#tasks + 1] = { questID = quest.Id, title = quest.name, kind = kind,
        label = label, actionKey = actionKey or kind, actionKind = actionKind or kind,
        questLevel = quest.level, requiredLevel = quest.requiredLevel,
        points = points }
      return battlegroundOnly
    end
    local function addEntities(quest, kind, label, entityKind, ids, actionKey)
      local records = {}
      for _, id in pairs(type(ids) == "table" and ids or {}) do
        if entityKind == "item" then
          for _, record in ipairs(item(id)) do records[#records + 1] = record end
        else
          local record = entity(entityKind, id)
          if record then
            records[#records + 1] = { name = record.name, points = record.points,
              battlegroundOnly = record.battlegroundOnly,
              sourceKind = entityKind == "npc" and "NPC" or "object",
              sourceID = tonumber(id), entityKind = entityKind,
              minLevel = record.minLevel, maxLevel = record.maxLevel, subName = record.subName,
              source = "QuestieDB: " .. (entityKind == "npc" and "NPC" or "object") .. " (#" .. id .. ")" }
          else
            records[#records + 1] = { battlegroundOnly = false }
          end
        end
      end
      if type(ids) == "table" and next(ids) then
        return add(quest, kind, label, records, actionKey)
      end
    end
    local database, databaseError = addon.QuestieData.Database()
    assert(database, databaseError)
    local function exclusion(id, quest)
      if not quest then return nil end
      if quest.isHidden or quest.hidden then return "hidden" end
      if addon.QuestAvailability.IsRepeatableQuest(quest) then return "repeatable" end
      if not includePvP and (addon.TaskGoalCatalog.IsPvPQuest(id, database) == true
        or battlegroundMaps[zones:GetUiMapIdByAreaId(lib.Quest.Get(id, "zoneOrSort"))]) then
        return "pvp"
      end
    end
    local function exclude(id, reason)
      if not excludedIDs[id] then
        excludedIDs[id] = reason
        excluded[reason] = excluded[reason] + 1
      end
    end
    local function addQuest(id, quest)
      local start, missingBefore, battlegroundObjectives = #tasks, missing, {}
      local mobObjectives
      local function activityFor(objective)
        local kind = objective.Type == "item" and "collect"
          or (objective.Type == "monster" or objective.Type == "killcredit") and "kill"
        if not kind then return nil end
        if not mobObjectives then
          local reason
          mobObjectives, reason = sources.QuestMobObjectives(id)
          assert(mobObjectives, reason)
        end
        local count
        for _, mob in ipairs(mobObjectives) do
          local matches = kind == "collect" and mob.kind == "item"
            and tonumber(mob.itemID) == tonumber(objective.Id)
          if kind == "kill" and mob.kind ~= "item" then
            local objectiveID = tonumber(objective.Id or objective.RootId)
            matches = objectiveID and tonumber(mob.rootID) == objectiveID
            if not matches then
              for _, npcID in ipairs(mob.npcIDs or {}) do
                if tonumber(npcID) == objectiveID then matches = true; break end
                for _, otherID in pairs(objective.IdList or {}) do
                  if tonumber(npcID) == tonumber(otherID) then matches = true; break end
                end
                if matches then break end
              end
            end
          end
          if matches then count = tonumber(mob.count); break end
        end
        if not count then
          local texts, names = {}, {}
          if type(objective.Text) == "string" then texts[#texts + 1] = objective.Text end
          for _, text in pairs(type(quest.objectivesText) == "table" and quest.objectivesText or {}) do
            if type(text) == "string" then texts[#texts + 1] = text end
          end
          if kind == "collect" then
            local row = lib.Item.GetAll(tonumber(objective.Id), { "name" })
            if type(row) == "table" then names[1] = row[1] end
          else
            local record = entity("npc", objective.Id or objective.RootId)
            if record then names[1] = record.name end
          end
          count = sources.ObjectiveTextCount(texts, names)
        end
        local level = tonumber(quest.level)
        if level and level > 0 then level = math.min(60, math.floor(level)) else level = nil end
        return { kind = kind, itemID = kind == "collect" and tonumber(objective.Id) or nil,
          count = count and count > 0 and count or nil, playerLevel = level }
      end
      for _, relation in ipairs({
        { "pickup", quest.Starts },
        { "turnin", quest.Finisher },
      }) do
        local kind, sources = relation[1], relation[2]
        addEntities(quest, kind, kind, "npc", sources.NPC)
        addEntities(quest, kind, kind, "object", sources.GameObject)
        addEntities(quest, kind, kind, "item", sources.Item)
      end
      for index, objective in ipairs(quest.ObjectiveData or {}) do
        local before = #tasks
        local kind = objective.Type
        local label = objective.Text or (kind .. " #" .. tostring(objective.Id or objective.RootId or "?"))
        local battlegroundOnly
        local actionKey = "objective:" .. tostring(index)
        if kind == "monster" or kind == "object" or kind == "item" then
          battlegroundOnly = addEntities(quest, "objective", label,
            kind == "monster" and "npc" or kind, { objective.Id }, actionKey)
        elseif kind == "killcredit" then
          battlegroundOnly = addEntities(quest, "objective", label, "npc",
            objective.IdList or { objective.RootId }, actionKey)
        elseif kind == "spell" and objective.ItemSourceId then
          battlegroundOnly = addEntities(quest, "objective", label, "item",
            { objective.ItemSourceId }, actionKey)
        elseif kind == "event" then
          local points, only = spawnPoints(objective.Coordinates)
          battlegroundOnly = add(quest, "objective", label,
            { { points = points, battlegroundOnly = only, entityKind = "event", source = "QuestieDB: event coordinates" } },
            actionKey)
        else
          missing = missing + 1
        end
        if #tasks > before then activityByTask[tasks[#tasks]] = activityFor(objective) end
        battlegroundObjectives[index] = battlegroundOnly == true
        if #tasks == before then missingObjectives[quest.Id] = true end
      end
      local extras = lib.Quest.Get(id, "extraObjectives")
      for extraIndex, extra in ipairs(type(extras) == "table" and extras or {}) do
        local before = #tasks
        if type(extra) == "table" and type(extra[1]) == "table" then
          local points, only = spawnPoints(extra[1])
          local index = tonumber(extra[4])
          if index and battlegroundObjectives[index] ~= nil then
            battlegroundObjectives[index] = battlegroundObjectives[index] and only
          elseif not only then
            for objectiveIndex in pairs(battlegroundObjectives) do
              battlegroundObjectives[objectiveIndex] = false
            end
          end
          add(quest, "objective", extra[3] or "Extra quest objective",
            { { points = points, entityKind = "event", source = "QuestieDB: extra objective coordinates" } },
            "extra:" .. tostring(extraIndex))
        end
        if #tasks == before then missingObjectives[quest.Id] = true end
      end
      for _, battlegroundOnly in ipairs(battlegroundObjectives) do
        if battlegroundOnly and not includePvP then
          for index = #tasks, start + 1, -1 do tasks[index] = nil end
          missing, missingObjectives[id] = missingBefore, nil
          exclude(id, "pvp")
          break
        end
      end
    end
    for _, id in ipairs(lib.Quest.GetAllIds()) do
      local quest = database.GetQuest(id)
      local level = quest and tonumber(quest.level)
      if quest and inRange(level) then
        local reason = exclusion(id, quest)
        if reason then exclude(id, reason) else addQuest(id, quest); prepared[id] = true end
      end
    end
    local oneForAll = addon.Ports.Get("oneForAll")
    local bookSources = addon.BookSources
    local books = bookSources and bookSources.GetCatalog()
    local function addBook(book, quest)
      local level = quest and tonumber(quest.level)
      local mapID = type(oneForAll.MAP_IDS) == "table" and oneForAll.MAP_IDS[book.zone]
      local point = projectMap(mapID, tonumber(book.x), tonumber(book.y))
      local actionKey
      for index, objective in ipairs(quest and quest.ObjectiveData or {}) do
        if objective.Type == "item" and tonumber(book.itemId)
          and tonumber(objective.Id) == tonumber(book.itemId) then
          actionKey = "objective:" .. tostring(index)
          break
        end
      end
      actionKey = actionKey or ("book-item:" .. tostring(book.itemId or book.name or book.zone))
      add({ Id = book.questId, name = book.name, level = level,
        requiredLevel = quest and quest.requiredLevel }, "pickup",
        "Library book (OneForAll; " .. tostring(book.status or "unverified") .. ")",
        { { name = book.container or book.subzone or book.zone, points = point and { point } or {},
          entityKind = "book", source = "OneForAll: library book coordinates" } },
        actionKey, "objective")
    end
    for _, book in ipairs(type(books) == "table" and books or {}) do
      if book.status ~= "not-in-forever" then
        local quest = database.GetQuest(book.questId)
        local level = quest and tonumber(quest.level)
        if inRange(level) and not excludedIDs[book.questId] and not exclusion(book.questId, quest) then
          addBook(book, quest)
        end
      end
    end
    local visibleCount, visibleMissing = #tasks, missing
    local visibleExcluded = { hidden = excluded.hidden, repeatable = excluded.repeatable, pvp = excluded.pvp }
    local graph, visited, extraIDs = chainLinks(), {}, {}
    local questChains, chains = {}, {}
    for index = 1, visibleCount do
      local seed = tasks[index].questID
      if graph[seed] and not visited[seed] then
        local stages, blocked, queue, position = {}, {}, { seed }, 1
        visited[seed] = true
        while position <= #queue do
          local id = queue[position]
          position = position + 1
          if not blocked[id] then stages[#stages + 1] = id end
          for neighbor in pairs(graph[id] or {}) do
            if not visited[neighbor] then
              local quest = database.GetQuest(neighbor)
              local reason = excludedIDs[neighbor] or exclusion(neighbor, quest)
              if not reason and quest and not prepared[neighbor] then
                addQuest(neighbor, quest)
                prepared[neighbor] = true
                reason = excludedIDs[neighbor]
                if not reason then extraIDs[neighbor] = true end
              end
              if reason then
                blocked[neighbor] = true
              end
              visited[neighbor] = true
              queue[#queue + 1] = neighbor
            end
          end
        end
        table.sort(stages)
        local members, links, blockedCount = {}, {}, 0
        for _, id in ipairs(stages) do members[id] = true end
        for _, id in ipairs(stages) do
          for neighbor, forward in pairs(graph[id] or {}) do
            if forward and members[neighbor] then links[#links + 1] = { id, neighbor } end
          end
        end
        table.sort(links, function(a, b)
          return a[1] == b[1] and a[2] < b[2] or a[1] < b[1]
        end)
        for _ in pairs(blocked) do blockedCount = blockedCount + 1 end
        local key = tostring(stages[1])
        chains[key] = { stages = stages, links = links, excluded = blockedCount }
        for _, id in ipairs(stages) do questChains[tostring(id)] = key end
      end
    end
    for _, book in ipairs(type(books) == "table" and books or {}) do
      if book.status ~= "not-in-forever" and extraIDs[book.questId] then
        addBook(book, database.GetQuest(book.questId))
      end
    end
    missing, excluded = visibleMissing, visibleExcluded
    local buckets = {}
    for _, task in ipairs(tasks) do
      local bucket = buckets[task.questID]
      if not bucket then
        bucket = { pickup = {}, turnin = {}, objective = {},
          missingObjective = missingObjectives[task.questID] }
        buckets[task.questID] = bucket
      end
      bucket[task.kind][#bucket[task.kind] + 1] = task
    end
    local travelPaths = {}
    for questID, bucket in pairs(buckets) do
      local estimate = questEstimates[questID]
      if not estimate then
        local seconds, reason, path, activitySeconds, approximate =
          estimateQuest(bucket, activityByTask, sourceByDescription)
        estimate = { seconds = seconds, reason = reason, path = path,
          activitySeconds = activitySeconds, approximate = approximate }
        questEstimates[questID] = estimate
      end
      if estimate.path then travelPaths[tostring(questID)] = estimate.path end
      for _, kind in ipairs({ "pickup", "turnin", "objective" }) do
        for _, task in ipairs(bucket[kind]) do
          task.travelSeconds, task.travelEstimateReason = estimate.seconds, estimate.reason
          task.activitySeconds = estimate.activitySeconds
          task.completionSeconds = estimate.seconds and estimate.seconds + estimate.activitySeconds
          task.completionApproximate = estimate.approximate
        end
      end
    end
    for index = #tasks, visibleCount + 1, -1 do tasks[index] = nil end
    local sourceInfo = {}
    for _, task in ipairs(tasks) do
      for _, point in ipairs(task.points) do
        local description = point[8]
        local record = description and sourceByDescription[description]
        if record and not sourceInfo[description] then
          local info = { entityKind = record.entityKind, entityID = record.sourceID,
            relation = record.sourceKind, items = record.items,
            minLevel = record.minLevel, maxLevel = record.maxLevel, subName = record.subName }
          if record.sourceKind == "NPC drop" and record.items and #record.items == 1 then
            local targets, reason = sources.MobExperienceInfo({ record.sourceID }, record.sourceItemID)
            assert(targets, reason)
            local rate = targets[1] and tonumber(targets[1].dropRatePercent)
            if rate and rate > 0 and rate <= 100 then info.dropRatePercent = rate end
          end
          sourceInfo[description] = info
        end
      end
    end
    local questLogCapacity = addon.ActionState
      and tonumber(addon.ActionState.MAX_QUEST_LOG_SIZE)
    assert(questLogCapacity and questLogCapacity > 0
      and questLogCapacity == math.floor(questLogCapacity),
      "The quest-log capacity is unavailable.")
    return { maps = maps, tasks = tasks, missing = missing, travelPaths = travelPaths,
      sourceInfo = sourceInfo, excluded = excluded, questChains = questChains,
      chains = chains, questLogCapacity = questLogCapacity }
  end
end
