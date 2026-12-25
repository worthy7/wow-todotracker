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

  local function questPrerequisiteData(tasks, database)
    local taskQuestIDs = {}
    for _, task in ipairs(tasks) do
      local questID = tonumber(task.questID)
      if questID and questID > 0 and questID == math.floor(questID) then
        taskQuestIDs[questID] = true
      end
    end

    local function addQuestID(result, seen, value)
      local questID = tonumber(value)
      if not questID or questID == 0 or questID ~= math.floor(questID) then
        return
      end
      questID = math.abs(questID)
      if not seen[questID] then
        seen[questID] = true
        result[#result + 1] = questID
      end
    end

    local result, chainPredecessors = {}, {}
    for questID in pairs(taskQuestIDs) do
      local single, seenSingle = {}, {}
      for _, prerequisiteID in pairs(
          lib.Quest.Get(questID, "preQuestSingle") or {}) do
        addQuestID(single, seenSingle, prerequisiteID)
      end
      table.sort(single)

      local groups = {}
      for _, rawPrerequisiteID in pairs(
          lib.Quest.Get(questID, "preQuestGroup") or {}) do
        local numericID = tonumber(rawPrerequisiteID)
        if numericID and numericID ~= 0
          and numericID == math.floor(numericID) then
          local candidates, seenCandidates = {}, {}
          addQuestID(candidates, seenCandidates, numericID)
          if numericID > 0 then
            local prerequisite = database.GetQuest(math.abs(numericID))
            for _, alternativeID in pairs(
                type(prerequisite) == "table"
                  and prerequisite.exclusiveTo or {}) do
              addQuestID(candidates, seenCandidates, alternativeID)
            end
          end
          table.sort(candidates)
          if #candidates > 0 then groups[#groups + 1] = candidates end
        end
      end
      table.sort(groups, function(left, right)
        if #left ~= #right then return #left < #right end
        for index = 1, #left do
          if left[index] ~= right[index] then
            return left[index] < right[index]
          end
        end
        return false
      end)

      local nextQuestID = tonumber(lib.Quest.Get(questID, "nextQuestInChain"))
      if nextQuestID and nextQuestID > 0
        and nextQuestID == math.floor(nextQuestID)
        and nextQuestID ~= questID
        and taskQuestIDs[nextQuestID] then
        chainPredecessors[nextQuestID] =
          chainPredecessors[nextQuestID] or {}
        chainPredecessors[nextQuestID][#chainPredecessors[nextQuestID] + 1] =
          questID
      end

      result[tostring(questID)] = {
        preQuestSingle = single,
        preQuestGroups = groups,
        chainPredecessors = {},
      }
    end
    for questID, predecessors in pairs(chainPredecessors) do
      table.sort(predecessors)
      result[tostring(questID)].chainPredecessors = predecessors
    end
    return result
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
    local result, hasBattleground, hasOther, seen = {}, false, false, {}
    local function addPoint(point, dungeonID, dungeonName)
      if not point then return end
      if dungeonID and dungeonName then
        point[7], point[8] = dungeonID, dungeonName
      end
      local key = table.concat({
        tostring(point[1]), tostring(point[2]), tostring(point[3]),
        tostring(point[4]), tostring(point[5]), tostring(point[6]),
        tostring(dungeonID or "")
      }, "|")
      if seen[key] then return end
      seen[key] = true
      result[#result + 1] = point
    end
    for areaID, rows in pairs(type(spawns) == "table" and spawns or {}) do
      local areaNumber = tonumber(areaID)
      local dungeonLocations, dungeonID, dungeonName
      if areaNumber and type(zones.GetDungeonLocation) == "function" then
        local ok, locations, id, name =
          pcall(zones.GetDungeonLocation, zones, areaNumber)
        if ok and type(name) == "string" and name ~= "" then
          dungeonLocations, dungeonID, dungeonName = locations, id, name
        end
      end
      if dungeonName then
        hasOther = true
        for _, location in ipairs(type(dungeonLocations) == "table"
            and dungeonLocations or {}) do
          if type(location) == "table" then
            local entranceAreaID = tonumber(location[1])
            local x, y = tonumber(location[2]), tonumber(location[3])
            if entranceAreaID and x and y then
              addPoint(project(entranceAreaID, x, y), dungeonID, dungeonName)
            end
          end
        end
      else
        if type(rows) ~= "table" or #rows == 0 then hasOther = true end
        for _, row in ipairs(type(rows) == "table" and rows or {}) do
          local x = type(row) == "table" and tonumber(row[1])
          local y = type(row) == "table" and tonumber(row[2])
          if x and y and x >= 0 and x <= 100 and y >= 0 and y <= 100 then
            if battlegroundMaps[zones:GetUiMapIdByAreaId(areaID)] then
              hasBattleground = true
            else
              hasOther = true
            end
            addPoint(project(areaID, x, y))
          else
            hasOther = true
          end
        end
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
      and { "name", "spawns", "minLevel", "maxLevel", "subName", "friendlyToFaction" }
      or { "name", "spawns" })
    local result = false
    if row then
      local points, battlegroundOnly = spawnPoints(row[2])
      result = { name = row[1], points = points, battlegroundOnly = battlegroundOnly,
        minLevel = tonumber(row[3]), maxLevel = tonumber(row[4]), subName = row[5],
        friendlyToFaction = row[6] }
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
              projection.EstimateStopTaskSeconds(stop, activity.playerLevel)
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

  return function(minLevel, maxLevel, includeUnknown, includePvP, geometryOnly, state,
      useSharedQuestPlan)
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
          local catalogPoint = { point[1], point[2], point[3], point[4],
            point[5], point[6], record.name or "", record.source }
          if point[7] and point[8] then
            catalogPoint[9], catalogPoint[10] = point[7], point[8]
          end
          points[#points + 1] = catalogPoint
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
              friendlyToFaction = record.friendlyToFaction,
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
    local function entityMetadata(kind, id)
      id = tonumber(id)
      if not id then return {} end
      local entitySource = kind == "npc" and lib.Npc or lib.Object
      if type(entitySource) ~= "table" or type(entitySource.GetAll) ~= "function" then
        return {}
      end
      local fields = kind == "npc"
        and { "name", "minLevel", "maxLevel", "subName", "friendlyToFaction" }
        or { "name" }
      local values = entitySource.GetAll(id, fields)
      if type(values) ~= "table" then return {} end
      return {
        name = values[1],
        minLevel = tonumber(values[2]),
        maxLevel = tonumber(values[3]),
        subName = values[4],
        friendlyToFaction = values[5],
      }
    end
    local function itemName(id)
      local values = lib.Item.GetAll(tonumber(id), { "name" })
      return type(values) == "table" and values[1] or nil
    end
    local function sharedPlanRecords(rows, goalKind, itemID, label)
      local records, byKey, seenPoints = {}, {}, {}
      for _, row in ipairs(rows or {}) do
        local candidate = row.candidate
        if type(candidate) == "table" then
          local mapID = tonumber(candidate.zone or candidate.mapID)
          local mapX, mapY = tonumber(candidate.mx), tonumber(candidate.my)
          local projected = mapID and mapX and mapY
            and projectMap(mapID, mapX * 100, mapY * 100)
          if projected then
            local sourceKind, entityKind, sourceID
            if row.sourceCategory == "vendor" then
              sourceKind, entityKind = "vendor", "npc"
              sourceID = tonumber(candidate.recordID)
            elseif row.sourceCategory == "NPC drop" then
              sourceKind, entityKind = "NPC drop", "npc"
              sourceID = tonumber(candidate.dropNPCID or candidate.recordID)
            elseif row.sourceCategory == "object drop" then
              sourceKind, entityKind = "object drop", "object"
              sourceID = tonumber(candidate.recordID)
            elseif goalKind == "event" then
              sourceKind, entityKind = "event coordinates", "event"
            else
              local locationKind = candidate.locationEntityType
              if locationKind == "enemy" then locationKind = "npc" end
              if locationKind ~= "npc" and locationKind ~= "object" then
                locationKind = goalKind == "npc" and "npc"
                  or goalKind == "object" and "object" or nil
              end
              entityKind = locationKind
              sourceKind = locationKind == "npc" and "NPC"
                or locationKind == "object" and "object" or "location"
              sourceID = tonumber(candidate.recordID or row.fallbackID)
            end

            local metadata = entityMetadata(entityKind, sourceID)
            local source
            if itemID and (sourceKind == "NPC drop" or sourceKind == "object drop"
              or sourceKind == "vendor") then
              local name = itemName(itemID) or label or ("item #" .. tostring(itemID))
              local origin = sourceKind .. (sourceID and (" (#" .. sourceID .. ")")
                or (sourceKind == "vendor" and candidate.targetName
                  and (" (" .. candidate.targetName .. ")") or ""))
              source = string.format("QuestieDB: item %s (#%d) from %s",
                name, itemID, origin)
            elseif sourceKind == "event coordinates" then
              source = "QuestieDB: event coordinates"
            else
              local entityLabel = sourceKind == "NPC" and "NPC"
                or sourceKind == "object" and "object" or "location"
              source = string.format("QuestieDB: %s (#%s)", entityLabel,
                tostring(sourceID or "?"))
            end

            local key = table.concat({ source, tostring(sourceID or "") }, "|")
            local record = byKey[key]
            if not record then
              record = {
                name = candidate.targetName or candidate.name or metadata.name or label,
                points = {},
                battlegroundOnly = true,
                source = source,
                sourceKind = sourceKind,
                sourceID = sourceID,
                entityKind = entityKind,
                items = itemID and { { id = itemID, name = itemName(itemID) } } or nil,
                minLevel = metadata.minLevel,
                maxLevel = metadata.maxLevel,
                subName = metadata.subName,
                friendlyToFaction = metadata.friendlyToFaction
                  or candidate.friendlyToFaction,
              }
              byKey[key] = record
              records[#records + 1] = record
            end
            if not battlegroundMaps[mapID] then record.battlegroundOnly = false end
            local pointKey = table.concat({
              source, tostring(projected[1]), tostring(projected[4]),
              tostring(projected[5]), tostring(projected[6]),
            }, "|")
            if not seenPoints[pointKey] then
              seenPoints[pointKey] = true
              projected[7] = candidate.questieDungeonID or candidate.dungeonID
              projected[8] = candidate.questieDungeonName or candidate.dungeonName
              record.points[#record.points + 1] = projected
            end
          end
        end
      end
      return records
    end
    local function addSharedQuestPlan(id, quest)
      local catalog = addon.MasterDataCatalog
      assert(type(catalog) == "table"
        and type(catalog.GetQuestTaskData) == "function",
        "The shared master quest-task catalog is unavailable.")
      local plan, planError = catalog.GetQuestTaskData(id)
      assert(type(plan) == "table", planError or
        ("The shared quest-task plan is unavailable for quest #" .. tostring(id) .. "."))

      local startTask = #tasks + 1
      local startRows = {}
      for _, record in ipairs(plan.starts or {}) do
        for _, candidate in ipairs(record.positions or record.points or {}) do
          startRows[#startRows + 1] = {
            candidate = candidate,
            fallbackID = record.id,
          }
        end
      end
      if #startRows > 0 then
        local rows = sharedPlanRecords(startRows, nil, nil, "Quest start")
        add(quest, "pickup", "pickup", rows, "pickup")
      elseif plan.startReason then
        missing = missing + 1
      end

      local turnInRows = {}
      for _, record in ipairs(plan.turnIns or {}) do
        for _, candidate in ipairs(record.positions or record.points or {}) do
          turnInRows[#turnInRows + 1] = {
            candidate = candidate,
            fallbackID = record.id,
          }
        end
      end
      if #turnInRows > 0 then
        local rows = sharedPlanRecords(turnInRows, nil, nil, "Quest hand-in")
        add(quest, "turnin", "turnin", rows, "turnin")
      elseif plan.turnInReason then
        missing = missing + 1
      end

      local allObjectivesBattlegroundOnly = #(plan.goals or {}) > 0
      local missingBefore = missing
      for index, goal in ipairs(plan.goals or {}) do
        local itemID = goal.kind == "item" and tonumber(goal.id)
          or goal.kind == "spell" and tonumber(goal.itemID)
        local rows = {}
        if itemID then
          local itemSources, itemSourceError = sources.ItemObjectiveSources(
            nil, itemID, nil, { "farming", "vendor" })
          assert(type(itemSources) == "table", itemSourceError
            or ("Could not resolve item sources for #" .. tostring(itemID) .. "."))
          for _, point in ipairs(itemSources.questieMobDropPoints or {}) do
            rows[#rows + 1] = { candidate = point, sourceCategory = "NPC drop" }
          end
          for _, point in ipairs(itemSources.questieObjectDropPoints or {}) do
            rows[#rows + 1] = { candidate = point, sourceCategory = "object drop" }
          end
          for _, point in ipairs(itemSources.vendorPoints or {}) do
            rows[#rows + 1] = { candidate = point, sourceCategory = "vendor" }
          end
        else
          for _, point in ipairs(goal.points or {}) do
            rows[#rows + 1] = {
              candidate = point,
              goalKind = goal.kind,
              fallbackID = goal.id,
            }
          end
        end
        for _, point in ipairs(goal.extraObjectivePoints or {}) do
          rows[#rows + 1] = { candidate = point, goalKind = "event" }
        end
        if itemID then
          for _, point in ipairs(plan.extraObjectivePoints or {}) do
            rows[#rows + 1] = { candidate = point, goalKind = "event" }
          end
        end
        local records = sharedPlanRecords(rows, goal.kind, itemID,
          goal.label or "Quest objective")
        local objectiveTask = #tasks + 1
        local actionKey = "objective:" .. tostring(goal.objectiveIndex or index)
        add(quest, "objective", goal.label or "Quest objective", records, actionKey)
        if #tasks >= objectiveTask then
          tasks[#tasks].routeIdentity = "goal:" .. tostring(index)
          tasks[#tasks].objectiveIndex = tonumber(goal.objectiveIndex)
          local activityKind = goal.kind == "item" and "collect"
            or goal.kind == "npc" and "kill"
          if activityKind then
            activityByTask[tasks[#tasks]] = {
              kind = activityKind,
              itemID = activityKind == "collect" and tonumber(goal.id) or nil,
              count = tonumber(goal.count),
              playerLevel = tonumber(quest.level),
            }
          end
        end
        local battlegroundOnly = #records > 0
        for _, record in ipairs(records) do
          if not record.battlegroundOnly then battlegroundOnly = false; break end
        end
        if not battlegroundOnly then allObjectivesBattlegroundOnly = false end
        if #tasks < objectiveTask then missingObjectives[quest.Id] = true end
      end
      if not includePvP and allObjectivesBattlegroundOnly
        and #(plan.goals or {}) > 0 then
        for index = #tasks, startTask, -1 do
          activityByTask[tasks[index]] = nil
          tasks[index] = nil
        end
        missing = missingBefore
        missingObjectives[id] = nil
        exclude(id, "pvp")
      end
    end
    local function addQuest(id, quest)
      if state ~= nil or useSharedQuestPlan == true then
        addSharedQuestPlan(id, quest)
        return
      end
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
      local starts = quest.Starts or {}
      local objectStarters = type(starts.GameObject) == "table" and starts.GameObject or {}
      local itemStarters, unknownItemStarter = {}, false
      for _, itemID in pairs(type(starts.Item) == "table" and starts.Item or {}) do
        local itemData = lib.Item.GetAll(tonumber(itemID), { "startQuest" })
        local startQuest = type(itemData) == "table" and tonumber(itemData[1])
        if startQuest == tonumber(quest.Id) then
          itemStarters[#itemStarters + 1] = itemID
        elseif startQuest == nil then
          unknownItemStarter = true
        end
      end
      local sharedNPCGivers = {}
      local questAvailability = addon.QuestAvailability
      if #itemStarters == 0 and not unknownItemStarter
        and type(questAvailability) == "table"
        and type(questAvailability.SharedNPCGiverIDs) == "function" then
        sharedNPCGivers = questAvailability.SharedNPCGiverIDs(
          starts.NPC, quest.Finisher and quest.Finisher.NPC)
      end
      if #sharedNPCGivers > 0 then
        addEntities(quest, "pickup", "pickup", "npc", sharedNPCGivers)
      else
        local hasNonNPCStarter = next(objectStarters) ~= nil or #itemStarters > 0
        if not hasNonNPCStarter and not unknownItemStarter then
          addEntities(quest, "pickup", "pickup", "npc", starts.NPC)
        end
        addEntities(quest, "pickup", "pickup", "object", objectStarters)
      end
      addEntities(quest, "pickup", "pickup", "item", itemStarters)
      addEntities(quest, "turnin", "turnin", "npc", quest.Finisher.NPC)
      addEntities(quest, "turnin", "turnin", "object", quest.Finisher.GameObject)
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
            minLevel = record.minLevel, maxLevel = record.maxLevel, subName = record.subName,
            friendlyToFaction = record.friendlyToFaction }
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
    local zoneNames = {}
    if type(mapwise.Locale) == "table" and type(mapwise.Locale.DataField) == "function" then
      for _, task in ipairs(tasks) do
        for _, point in ipairs(task.points or {}) do
          local mapID = tonumber(point[4])
          local key = mapID and tostring(mapID)
          if key and not zoneNames[key] then
            local name = mapwise.Locale:DataField("maps", mapID)
            if type(name) == "string" and name ~= "" then zoneNames[key] = name end
          end
        end
      end
    end
    local eligibleQuestIDs
    if state ~= nil then
      assert(type(state) == "table", "World catalog eligibility requires a character state.")
      local identityMasks = assert(addon.GoalQuestDiscovery
        and addon.GoalQuestDiscovery.IdentityMasks,
        "Character identity mask normalization is unavailable.")
      local identityOK, identityError = identityMasks(state, nil, lib)
      assert(identityOK, identityError)
      local availability = assert(addon.QuestAvailability
        and addon.QuestAvailability.FromPorts,
        "Quest availability is unavailable.")
      local result = availability():EvaluatePotential(state, {
        enforceRequiredSkill = true,
      })
      eligibleQuestIDs = {}
      local seen = {}
      for _, task in ipairs(tasks) do
        local id = tonumber(task.questID)
        if id and result.potential[id] == true and not seen[id] then
          eligibleQuestIDs[#eligibleQuestIDs + 1] = id
          seen[id] = true
        end
      end
      table.sort(eligibleQuestIDs)
    end
    local questPrerequisites = questPrerequisiteData(tasks, database)
    return { maps = maps, tasks = tasks, missing = missing, travelPaths = travelPaths,
      sourceInfo = sourceInfo, excluded = excluded, questChains = questChains,
      chains = chains, questLogCapacity = questLogCapacity, zoneNames = zoneNames,
      eligibleQuestIDs = eligibleQuestIDs,
      questPrerequisites = questPrerequisites }
  end
end
