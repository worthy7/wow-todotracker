local _, ToDo = ...

local type, tonumber, tostring = type, tonumber, tostring
local pairs, ipairs = pairs, ipairs
local math, string, table = math, string, table
local Rules = {}
ToDo.QuestObjectiveRules = Rules

local function Number(value)
  return type(value) == "number" and value - value == 0
end

function Rules.Details(objective, fallback)
  local label
  if type(objective) == "table" and type(objective.text) == "string" and objective.text ~= "" then
    label = objective.text
  elseif type(fallback) == "string" and fallback ~= "" then
    label = fallback
  else
    label = "Quest objective"
  end
  local progressText
  if type(objective) == "table" and Number(objective.current) and Number(objective.required)
    and objective.required > 0 then
    local updated, replacements = label:gsub("(%d+)(%s*/%s*)(%d+)", function(_, separator)
      return tostring(objective.current) .. separator .. tostring(objective.required)
    end, 1)
    if replacements > 0 then
      label = updated
    else
      progressText = string.format("%d/%d", objective.current, objective.required)
    end
  end
  return label, progressText
end

function Rules.ItemMobDetails(itemSources)
  local targets = type(itemSources) == "table"
    and itemSources.questieMobDropDetails or nil
  if type(targets) ~= "table" then return nil end

  local ranks = {
    [0] = "normal",
    [1] = "elite",
    [2] = "rare elite",
    [3] = "boss",
    [4] = "rare",
  }
  local details = {}
  for _, target in ipairs(targets) do
    if type(target) == "table"
      and type(target.name) == "string" and target.name ~= "" then
      local attributes = {}
      local minimum, maximum = tonumber(target.minLevel), tonumber(target.maxLevel)
      if Number(minimum) and minimum > 0 and Number(maximum) and maximum > 0 then
        attributes[#attributes + 1] = minimum == maximum
          and ("level " .. tostring(minimum))
          or ("levels " .. tostring(minimum) .. "-" .. tostring(maximum))
      elseif Number(minimum) and minimum > 0 then
        attributes[#attributes + 1] = "level " .. tostring(minimum) .. "+"
      elseif Number(maximum) and maximum > 0 then
        attributes[#attributes + 1] = "level " .. tostring(maximum)
      end
      local rank = ranks[tonumber(target.rank)]
      if rank then attributes[#attributes + 1] = rank end
      details[#details + 1] = target.name
        .. (#attributes > 0 and (" (" .. table.concat(attributes, ", ") .. ")") or "")
      if #details > 5 then return "Many enemies" end
    end
  end
  if #details == 0 then return nil end
  return "Enemies: " .. table.concat(details, "; ")
end

function Rules.IsComplete(objective)
  if type(objective) ~= "table" then return false end
  if objective.finished == true then return true end
  if Number(objective.current) and Number(objective.required)
    and objective.required > 0 and objective.current >= objective.required then
    return true
  end
  if type(objective.text) == "string" then
    local current, required = objective.text:match("(%d+)%s*/%s*(%d+)")
    current, required = tonumber(current), tonumber(required)
    return Number(current) and Number(required) and required > 0 and current >= required
  end
  return false
end

function Rules.NormalizeLabel(value)
  if type(value) ~= "string" then return "" end
  value = value:lower():gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
  value = value:gsub("[%p]", " "):gsub("%s+", " ")
  return value:gsub("^%s+", ""):gsub("%s+$", "")
end

function Rules.CandidatePoint(candidate, label)
  if type(candidate) ~= "table" then return nil end
  local continent, worldX, worldY = tonumber(candidate.c),
    tonumber(candidate.x), tonumber(candidate.y)
  if Number(continent) and Number(worldX) and Number(worldY) then
    local point = {}
    for key, value in pairs(candidate) do point[key] = value end
    point.name = point.name or label
    point.n = point.n or point.name
    return point
  end
  return nil, "The candidate location has not been resolved to a world point."
end

function Rules.ItemSourceCandidates(itemSources, categories, extraFarmingPoints, onWork)
  local selected, candidates, seen, detailsByCategory = {}, {}, {}, {}
  local sourceCategories = { "auctionHouse", "farming", "crafting", "vendor" }
  if categories == nil then
    for _, category in ipairs(sourceCategories) do selected[category] = true end
  else
    for _, category in ipairs(categories) do selected[category] = true end
  end
  -- World objects such as chests are a last resort: they are used only when
  -- no mob drop, vendor, Auction House, crafting, or marker location exists.
  local objectDropKeys, deferredObjectDrops = {}, {}
  local objectDropPoints = itemSources and itemSources.questieObjectDropPoints
  local objectDropRows = type(objectDropPoints) == "table" and objectDropPoints or {}
  for _, point in ipairs(objectDropRows) do
    if type(onWork) == "function" then
      onWork("indexing object-drop points")
    end
    if type(point) == "table" then
      objectDropKeys[tostring(point.c) .. ":" .. tostring(point.x) .. ":"
        .. tostring(point.y)] = true
    end
  end
  local function addCandidates(category, points, objectDrops)
    local rows = type(points) == "table" and points or {}
    for _, candidate in ipairs(rows) do
      if type(onWork) == "function" then
        onWork("collecting item source candidates")
      end
      if type(candidate) == "table" and Number(candidate.c)
        and Number(candidate.x) and Number(candidate.y) then
        local key = category .. ":" .. candidate.c .. ":" .. candidate.x .. ":" .. candidate.y
        if not objectDrops and objectDropKeys[candidate.c .. ":"
            .. candidate.x .. ":" .. candidate.y] then
          deferredObjectDrops[#deferredObjectDrops + 1] = candidate
        elseif not seen[key] then
          seen[key] = true
          local point = {}
          for field, value in pairs(candidate) do point[field] = value end
          point.itemSourceCategory = category
          candidates[#candidates + 1] = point
        end
      end
    end
  end
  for _, category in ipairs(sourceCategories) do
    if selected[category] then
      if category == "auctionHouse" then
        addCandidates(category, itemSources and itemSources.auctionHousePoints)
      elseif category == "farming" then
        addCandidates(category, itemSources and itemSources.questieMobDropPoints)
        addCandidates(category, itemSources and itemSources.farmingPoints)
        addCandidates(category, extraFarmingPoints)
        -- Ore nodes the character can mine are a real source, not a chance chest.
        addCandidates(category, itemSources and itemSources.gatheringPoints, true)
      elseif category == "vendor" then
        addCandidates(category, itemSources and itemSources.vendorPoints)
      end
      local details = {}
      local fallbackDetails = itemSources and itemSources.fallbackDetails
        and itemSources.fallbackDetails[category]
      local detailRows = type(fallbackDetails) == "table" and fallbackDetails or {}
      for _, detail in ipairs(detailRows) do
        if type(onWork) == "function" then
          onWork("collecting item source details")
        end
        details[#details + 1] = detail
      end
      detailsByCategory[category] = details
    end
  end
  if #candidates == 0 and selected.farming then
    local category = "farming"
    addCandidates(category, objectDropPoints, true)
    addCandidates(category, deferredObjectDrops, true)
  end
  local vendorDetails = itemSources and itemSources.fallbackDetails
    and itemSources.fallbackDetails.vendor
  if selected.vendor and type(vendorDetails) == "table" then
    detailsByCategory.vendor = vendorDetails
  end
  return candidates, detailsByCategory
end

-- Mob drops and other farming markers are one choice for the player.
local function sourceOptionCategory(point)
  local category = type(point) == "table" and point.itemSourceCategory
  if category == "questData" then return "farming" end
  return category
end

-- Item tasks with more than one way to get the item (Auction House, mob drop,
-- vendor, crafting) can show the nearest of each next to the planned source.
function Rules.HasItemSourceOptions(stop)
  if type(stop) ~= "table" or type(stop.itemSourceDetailsByCategory) ~= "table" then
    return false
  end
  local first
  local candidates = stop.itemSourceDisplayCandidates or stop.routeCandidates or {}
  for _, point in ipairs(candidates) do
    local category = sourceOptionCategory(point)
    if category then
      if first and category ~= first then return true end
      first = first or category
    end
  end
  return false
end

-- The nearest candidate per source category from `origin` (the previous
-- task's location when the plan was made). The planned source comes first,
-- then the alternatives by travel time.
function Rules.ItemSourceOptions(stop, origin, travelTime, includeSingleCategory)
  if type(stop) ~= "table" or type(travelTime) ~= "function"
    or not Rules.HasItemSourceOptions(stop) and includeSingleCategory ~= true then
    return {}
  end
  origin = origin or stop.point
  local plannedCategory = sourceOptionCategory(stop.point)
  local function seconds(point)
    local ok, value = pcall(travelTime, origin, point)
    return ok and Number(value) and value >= 0 and value or nil
  end
  local best = {}
  if plannedCategory then
    best[plannedCategory] = { category = plannedCategory, point = stop.point,
      seconds = seconds(stop.point), planned = true }
  end
  local candidates = stop.itemSourceDisplayCandidates or stop.routeCandidates or {}
  for _, point in ipairs(candidates) do
    local category = sourceOptionCategory(point)
    if category and category ~= plannedCategory then
      local value = seconds(point)
      local current = best[category]
      if value and (not current or value < current.seconds) then
        best[category] = { category = category, point = point, seconds = value }
      end
    end
  end
  local options = {}
  for _, option in pairs(best) do
    local npcID = tonumber(option.point.dropNPCID)
    for _, target in ipairs(npcID and stop.mobXPTargets or {}) do
      if tonumber(target.npcID) == npcID then
        local rate = tonumber(target.dropRatePercent)
        if Number(rate) and rate > 0 and rate <= 100 then option.dropRatePercent = rate end
        break
      end
    end
    options[#options + 1] = option
  end
  if #options < 2 and includeSingleCategory ~= true then return {} end
  table.sort(options, function(left, right)
    if left.planned ~= right.planned then return left.planned == true end
    local leftSeconds, rightSeconds = left.seconds or math.huge, right.seconds or math.huge
    if leftSeconds ~= rightSeconds then return leftSeconds < rightSeconds end
    return left.category < right.category
  end)
  return options
end

function Rules.ItemProgress(goal, objective, count)
  if type(goal) ~= "table" or goal.kind ~= "item" or not Number(goal.id) then
    return nil, nil, false
  end
  local required = type(objective) == "table" and Number(objective.required)
      and objective.required > 0 and objective.required
    or Number(goal.count) and goal.count > 0 and goal.count or nil
  if type(objective) == "table" and Number(objective.current) then
    count = math.max(count or 0, objective.current)
  end
  if not count then return nil, required, false end
  return count, required, required ~= nil and count >= required
end

Rules.MobTargetIDs = function(goal, objectiveData, itemSources)
  local ids, seen = {}, {}
  local function add(value)
    local id = tonumber(value)
    if Number(id) and id > 0 and id == math.floor(id) and not seen[id] then
      seen[id] = true
      ids[#ids + 1] = id
    end
  end
  if type(goal) == "table" and goal.kind == "npc" then
    add(goal.id)
    add(type(objectiveData) == "table" and objectiveData.RootId)
    for _, id in pairs(type(objectiveData) == "table"
      and type(objectiveData.IdList) == "table" and objectiveData.IdList or {}) do
      add(id)
    end
  elseif type(goal) == "table" and goal.kind == "item" then
    local sourceIDs = itemSources and itemSources.questieMobDropKnown
      and itemSources.questieMobDropIDs or itemSources and itemSources.farmingMobIDs
    for _, id in pairs(type(sourceIDs) == "table" and sourceIDs or {}) do
      add(id)
    end
  end
  return ids
end
Rules.ApplyTaskMetadata = function(stop, goal, objectiveData,
    objective, goals, matches, objectiveIndex, itemProgress)
  if type(goal) ~= "table" and type(goals) == "table" and type(matches) == "table" then
    for goalIndex, matchedIndex in pairs(matches) do
      if matchedIndex == objectiveIndex then
        goal = goals[goalIndex]
        break
      end
    end
  end
  local goalKind = type(goal) == "table" and goal.kind or nil
  local objectiveType = type(objectiveData) == "table"
    and type(objectiveData.Type) == "string" and objectiveData.Type:lower() or ""
  local objectiveKind = Rules.NormalizeLabel(objective and objective.kind)
  local isItemObjective = goalKind == "item" or objectiveType == "item"
    or objectiveKind == "item"
  local isMobObjective = objectiveType == "monster" or objectiveType == "killcredit"
    or objectiveKind == "monster" or objectiveKind == "kill"
    or objectiveKind == "killcredit"
  local activity = isItemObjective and "collect" or isMobObjective and "kill"
  if not activity then return end

  local current = type(objective) == "table" and tonumber(objective.numFulfilled) or nil
  local required = type(objective) == "table" and tonumber(objective.numRequired) or nil
  if not Number(required) or required <= 0 then required = nil end
  if type(goal) == "table" then
    local goalCount = tonumber(goal.count)
    required = required or Number(goalCount) and goalCount > 0 and goalCount or nil
    if goalKind == "item" then
      local itemCount, itemRequired = itemProgress(goal, objective)
      current = itemCount or current
      required = itemRequired or required
    end
  end
  stop.objectiveTaskType = activity
  stop.objectiveCurrent = current or 0
  stop.objectiveCurrentKnown = Number(current)
  stop.objectiveRequired = required
  if goalKind == "item" and Number(tonumber(goal.id)) then
    stop.objectiveItemID = tonumber(goal.id)
    stop.inventoryTracked = true
  end
end
Rules.POINT_CLUSTER_RADIUS = 50
Rules.MAX_POINT_CLUSTER_RADIUS = 1000
Rules.NormalizeClusterRadius = function(value)
  value = tonumber(value)
  if not Number(value) then return Rules.POINT_CLUSTER_RADIUS end
  return math.max(0, math.min(Rules.MAX_POINT_CLUSTER_RADIUS, math.floor(value)))
end
Rules.ClusterPoints = function(points, radius, onWork)
  if type(points) ~= "table" or #points < 2 then return points end
  radius = Rules.NormalizeClusterRadius(radius)
  if radius <= 0 then return points end

  local function continueWork(detail)
    return type(onWork) ~= "function" or onWork(detail) ~= false
  end
  local clusters, buckets = {}, {}
  local radiusSquared = radius * radius
  for index, point in ipairs(points) do
    if not continueWork(string.format(
        "clustering source points %d/%d", index, #points)) then
      return nil, false
    end
    if type(point) == "table" and Number(point.c)
      and Number(point.x) and Number(point.y) then
      local cellX, cellY = math.floor(point.x / radius), math.floor(point.y / radius)
      local continentBuckets = buckets[point.c]
      if not continentBuckets then
        continentBuckets = {}
        buckets[point.c] = continentBuckets
      end

      local match
      for offsetX = -1, 1 do
        local column = continentBuckets[cellX + offsetX]
        if column then
          for offsetY = -1, 1 do
            local cell = column[cellY + offsetY]
            for _, cluster in ipairs(cell or {}) do
              if not continueWork("checking nearby point clusters") then
                return nil, false
              end
              local dx, dy = point.x - cluster.anchor.x, point.y - cluster.anchor.y
              if dx * dx + dy * dy <= radiusSquared then
                match = cluster
                break
              end
            end
            if match then break end
          end
        end
        if match then break end
      end

      if not match then
        match = { anchor = point, points = {} }
        clusters[#clusters + 1] = match
        local column = continentBuckets[cellX]
        if not column then
          column = {}
          continentBuckets[cellX] = column
        end
        local cell = column[cellY]
        if not cell then
          cell = {}
          column[cellY] = cell
        end
        cell[#cell + 1] = match
      end
      match.points[#match.points + 1] = point
    else
      clusters[#clusters + 1] = { points = { point } }
    end
  end

  local representatives = {}
  for clusterIndex, cluster in ipairs(clusters) do
    if not continueWork(string.format(
        "selecting cluster representative %d/%d",
        clusterIndex, #clusters)) then
      return nil, false
    end
    local sumX, sumY = 0, 0
    for _, point in ipairs(cluster.points) do
      if not continueWork("averaging cluster points") then return nil, false end
      if type(point) == "table" and Number(point.x) and Number(point.y) then
        sumX, sumY = sumX + point.x, sumY + point.y
      end
    end
    local centerX, centerY = sumX / #cluster.points, sumY / #cluster.points
    local bestPoint, bestDistanceSquared
    for _, point in ipairs(cluster.points) do
      if not continueWork("choosing cluster representative") then
        return nil, false
      end
      if type(point) == "table" and Number(point.x) and Number(point.y) then
        local dx, dy = point.x - centerX, point.y - centerY
        local distanceSquared = dx * dx + dy * dy
        if not bestDistanceSquared or distanceSquared < bestDistanceSquared then
          bestPoint, bestDistanceSquared = point, distanceSquared
        end
      end
    end
    representatives[#representatives + 1] = bestPoint or cluster.points[1]
  end
  return representatives
end
