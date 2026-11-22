local _, ToDo = ...
if type(setfenv) == "function" then setfenv(1, ToDo.Ports.Environment()) end

-- Draws the walk to the current navigation target on the minimap from the
-- precomputed walk network, without a MapWise route calculation.
local MinimapRoute = {}
ToDo.MinimapRoute = MinimapRoute

local REDRAW_SECONDS = 0.05
local TURN_REACHED_YARDS = 15
local OFF_PATH_YARDS = 60
local REPATH_SECONDS = 1
local LINE_THICKNESS = 3
local LINE_COLOR = { 1, 0.82, 0.2, 0.9 }

local state = { lines = {}, turns = {}, index = 1 }

local function Number(value)
  if type(value) ~= "number" then return false end
  if type(issecretvalue) == "function" and issecretvalue(value) then return false end
  return value == value and value > -math.huge and value < math.huge
end

local function ValidPoint(point)
  return type(point) == "table" and Number(point.c) and Number(point.x) and Number(point.y)
end

-- UnitPosition returns north, west, height, and the continent instance ID;
-- route world points store north as x and west as y.
local function PlayerPoint()
  if type(UnitPosition) ~= "function" then return end
  local ok, north, west, _, world = pcall(UnitPosition, "player")
  if ok and Number(north) and Number(west) and Number(world) then
    return { c = world, x = north, y = west }
  end
end

local function Now()
  return type(GetTime) == "function" and GetTime() or 0
end

local function Distance(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

local function SegmentDistance(point, first, second)
  local dx, dy = second.x - first.x, second.y - first.y
  local lengthSquared = dx * dx + dy * dy
  if lengthSquared <= 0 then return Distance(point, first) end
  local t = ((point.x - first.x) * dx + (point.y - first.y) * dy) / lengthSquared
  t = math.max(0, math.min(1, t))
  return Distance(point, { x = first.x + t * dx, y = first.y + t * dy })
end

local function Repath(player)
  local network = ToDo.WalkNetwork
  local pathOK, turns = false, nil
  if type(network) == "table" and type(network.Path) == "function" then
    pathOK, turns = pcall(network.Path, player, state.target)
  end
  state.turns = pathOK and type(turns) == "table" and turns or {}
  state.index, state.from, state.repathedAt = 1, player, Now()
end

local function NextPoint()
  return state.turns[state.index] or state.target
end

-- Drops turns the player has reached or walked past, and re-paths when the
-- player has strayed from the current leg.
local function FollowPath(player)
  if not state.from or state.from.c ~= player.c then Repath(player) end
  while state.turns[state.index] do
    local turn = state.turns[state.index]
    local after = state.turns[state.index + 1] or state.target
    if Distance(player, turn) > TURN_REACHED_YARDS
      and Distance(player, after) >= Distance(turn, after) then
      break
    end
    state.from, state.index = turn, state.index + 1
  end
  if SegmentDistance(player, state.from, NextPoint()) > OFF_PATH_YARDS
    and Now() - (state.repathedAt or 0) >= REPATH_SECONDS then
    Repath(player)
  end
end

-- Clips a segment to the minimap's square or inscribed ellipse.
local function Clip(x1, y1, x2, y2, rx, ry, square)
  local dx, dy = x2 - x1, y2 - y1
  local low, high = 0, 1
  if square then
    for _, bound in ipairs({ { x1, dx, rx }, { y1, dy, ry } }) do
      local start, delta, limit = bound[1], bound[2], bound[3]
      if delta == 0 then
        if start < -limit or start > limit then return end
      else
        local a, b = (-limit - start) / delta, (limit - start) / delta
        if a > b then a, b = b, a end
        low, high = math.max(low, a), math.min(high, b)
        if low > high then return end
      end
    end
  else
    local x, y, vx, vy = x1 / rx, y1 / ry, dx / rx, dy / ry
    local a = vx * vx + vy * vy
    local c = x * x + y * y - 1
    if a < 1e-12 then
      if c > 0 then return end
    else
      local b = 2 * (x * vx + y * vy)
      local discriminant = b * b - 4 * a * c
      if discriminant < 0 then return end
      local root = math.sqrt(discriminant)
      low = math.max(low, (-b - root) / (2 * a))
      high = math.min(high, (-b + root) / (2 * a))
      if low > high then return end
    end
  end
  return x1 + dx * low, y1 + dy * low, x1 + dx * high, y1 + dy * high
end

local function DrawLine(used, ax, ay, bx, by)
  local line = state.lines[used]
  if not line then
    line = state.frame:CreateLine(nil, "OVERLAY")
    line:SetThickness(LINE_THICKNESS)
    line:SetColorTexture(LINE_COLOR[1], LINE_COLOR[2], LINE_COLOR[3], LINE_COLOR[4])
    state.lines[used] = line
  end
  line:SetStartPoint("CENTER", state.frame, ax, ay)
  line:SetEndPoint("CENTER", state.frame, bx, by)
  line:Show()
end

local function ViewFacing()
  if type(GetCVar) ~= "function" or GetCVar("rotateMinimap") ~= "1" then return 0 end
  if type(C_Minimap) == "table" and type(C_Minimap.IsRotateMinimapIgnored) == "function"
    and C_Minimap.IsRotateMinimapIgnored() then
    return 0
  end
  local facing = type(GetPlayerFacing) == "function" and GetPlayerFacing()
  return Number(facing) and facing or nil
end

-- Draws player -> remaining turns -> target and returns the line count.
function MinimapRoute.Draw()
  local used = 0
  local frame, target = state.frame, state.target
  local player = target and PlayerPoint()
  local radius = type(C_Minimap) == "table" and type(C_Minimap.GetViewRadius) == "function"
    and C_Minimap.GetViewRadius()
  local width = frame and Minimap and Minimap:GetWidth()
  local height = frame and Minimap and Minimap:GetHeight()
  local facing = player and ViewFacing()
  if player and player.c == target.c and facing and Number(radius) and radius > 0
    and Number(width) and Number(height) and width > 20 and height > 20 then
    FollowPath(player)
    local points = { player }
    for index = state.index, #state.turns do points[#points + 1] = state.turns[index] end
    points[#points + 1] = target
    local sx, sy = width / (radius * 2), height / (radius * 2)
    local cosine, sine = math.cos(facing), math.sin(facing)
    local square = type(GetMinimapShape) == "function" and GetMinimapShape() == "SQUARE"
    local function Project(point)
      local east, up = player.y - point.y, point.x - player.x
      if facing ~= 0 then
        east, up = east * cosine + up * sine, up * cosine - east * sine
      end
      return east * sx, up * sy
    end
    local x1, y1 = Project(points[1])
    for index = 2, #points do
      local x2, y2 = Project(points[index])
      local ax, ay, bx, by = Clip(x1, y1, x2, y2, width / 2 - 2, height / 2 - 2, square)
      if ax and math.abs(bx - ax) + math.abs(by - ay) > 0.05 then
        used = used + 1
        DrawLine(used, ax, ay, bx, by)
      end
      x1, y1 = x2, y2
    end
  end
  for index = used + 1, #state.lines do state.lines[index]:Hide() end
  return used
end

local function Overlay()
  if state.frame then return state.frame end
  if type(CreateFrame) ~= "function" or type(Minimap) ~= "table" then return end
  local frame = CreateFrame("Frame", nil, Minimap)
  frame:SetAllPoints(Minimap)
  frame:SetFrameLevel(Minimap:GetFrameLevel() + 3)
  frame:EnableMouse(false)
  local sinceDraw = 0
  frame:SetScript("OnUpdate", function(_, elapsed)
    sinceDraw = sinceDraw + (elapsed or 0)
    if sinceDraw < REDRAW_SECONDS then return end
    sinceDraw = 0
    MinimapRoute.Draw()
  end)
  state.frame = frame
  return frame
end

function MinimapRoute.Show(target)
  if not ValidPoint(target) then
    MinimapRoute.Clear()
    return false, "The navigation target has no world coordinates."
  end
  local frame = Overlay()
  if not frame then return false, "The minimap is unavailable." end
  state.target = { c = target.c, x = target.x, y = target.y }
  state.turns, state.index, state.from = {}, 1, nil
  frame:Show()
  MinimapRoute.Draw()
  return true
end

function MinimapRoute.Clear()
  state.target, state.from = nil, nil
  state.turns, state.index = {}, 1
  for _, line in ipairs(state.lines) do line:Hide() end
  if state.frame then state.frame:Hide() end
end
