local source = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local offlineDir = source:match("^(.*)\\[^\\]+$") or "offline"
local repositoryRoot = offlineDir:match("^(.*)\\offline$") or offlineDir .. "\\.."
local api = dofile(offlineDir .. "\\fakewow_web_api.lua")
local socket = require("socket")
local json = require("json")
local jsonOutput = dofile(offlineDir .. "\\json_output.lua")

local DEFAULT_PORT = 8765
local MAX_HEADER_BYTES = 16 * 1024
local MAX_HEADER_COUNT = 100
local INDEX_PATH = offlineDir .. "\\fakewow_web.html"
local VISUALIZER_PATH = offlineDir .. "\\optimizer_visualizer.html"
local WORLD_MAP_PATH = offlineDir .. "\\world_map.html"
local QUEST_ROUTE_PATH = offlineDir .. "\\quest_route.html"
local ZONE_PLANS_PATH = offlineDir .. "\\zone_plans.html"
local ZONE_PLAN_PROGRESS_PAGE_PATH =
  offlineDir .. "\\zone_plan_progress.html"
local ZONE_PLAN_PROGRESS_PATH = offlineDir .. "\\zone_plan_progress.json"
local SITE_DATA_DIR = repositoryRoot .. "\\site\\data"
local QUEST_ROUTE_JOB_PATH = offlineDir .. "\\quest_route_job.json"
local HUMAN_STARTER_ROUTE_JOB_PATH =
  offlineDir .. "\\human_starter_1_5_job.json"
local ORTOOLS_ROLLING_ROUTE_JOB_PATH =
  offlineDir .. "\\ortools_rolling_route_job.json"
local ROUTE_CROSSINGS_PATH = offlineDir .. "\\route_crossings.js"
local ROUTE_MAP_PATH = offlineDir .. "\\route_map.js"
local ROLLING_TRACE_PATH = offlineDir .. "\\rolling_route_trace.json"
local RUNTIME = api.NewRuntime()
local streamingResponseStarted = false

local STATUS_TEXT = {
  [200] = "OK",
  [400] = "Bad Request",
  [403] = "Forbidden",
  [404] = "Not Found",
  [409] = "Conflict",
  [413] = "Payload Too Large",
  [415] = "Unsupported Media Type",
  [500] = "Internal Server Error",
}

local function trim(value)
  return value:match("^%s*(.-)%s*$")
end

local function readRollingTrace()
  local file, err = io.open(ROLLING_TRACE_PATH, "rb")
  if not file then return nil, err end
  local body = file:read("*a")
  file:close()
  return body
end

local function rollingTraceSize()
  local file, err = io.open(ROLLING_TRACE_PATH, "rb")
  if not file then return nil, err end
  local size = file:seek("end")
  file:close()
  return size
end

local function send(client, status, value, contentType)
  local body
  if type(value) == "string" then
    body = value
  else
    body = jsonOutput.Encode(value)
    contentType = contentType or "application/json; charset=utf-8"
  end
  local response = table.concat({
    "HTTP/1.1 ", tostring(status), " ", STATUS_TEXT[status] or "Error", "\r\n",
    "Content-Type: ", contentType or "application/octet-stream", "\r\n",
    "Content-Length: ", tostring(#body), "\r\n",
    "X-Content-Type-Options: nosniff\r\n",
    "Connection: close\r\n",
    "\r\n",
    body,
  })
  client:send(response)
end

local function sendStreamingJson(client, value, version)
  local function write(data)
    local sent, err = client:send(data)
    if not sent then error("Could not send JSON response: " .. tostring(err), 0) end
  end
  streamingResponseStarted = true
  local chunked = version == "1.1"
  write("HTTP/" .. version .. " 200 OK\r\n"
    .. "Content-Type: application/json; charset=utf-8\r\n"
    .. (chunked and "Transfer-Encoding: chunked\r\n" or "")
    .. "X-Content-Type-Options: nosniff\r\n"
    .. "Connection: close\r\n\r\n")
  local parts, size = {}, 0
  local function flush()
    if size == 0 then return end
    local chunk = table.concat(parts)
    write(chunked and (string.format("%x\r\n", #chunk) .. chunk .. "\r\n") or chunk)
    parts, size = {}, 0
  end
  local output = {}
  function output:write(part)
    local offset, length = 1, #part
    while offset <= length do
      local last = math.min(length, offset + 32768 - size - 1)
      parts[#parts + 1] = offset == 1 and last == length and part or part:sub(offset, last)
      size = size + last - offset + 1
      if size == 32768 then flush() end
      offset = last + 1
    end
  end
  jsonOutput.EncodeTo(value, output)
  flush()
  if chunked then write("0\r\n\r\n") end
end

local function parseHost(value, port)
  if type(value) ~= "string" then return false end
  local hostname, portText = value:match("^([^:]+):(%d+)$")
  if not hostname or tonumber(portText) ~= port then return false end
  hostname = hostname:lower()
  return hostname == "localhost" or hostname == "127.0.0.1"
end

local function localOrigin(headers, port)
  if not parseHost(headers.host, port) then return false end
  local origin = headers.origin
  if not origin then return true end
  local hostname, originPort = origin:match("^http://([^:/]+):(%d+)$")
  if not hostname or tonumber(originPort) ~= port then return false end
  hostname = hostname:lower()
  return hostname == "localhost" or hostname == "127.0.0.1"
end

local function readLine(client, maxBytes)
  local chunks, length = {}, 0
  while length <= maxBytes do
    local value, reason, partial = client:receive(1)
    value = value or partial
    if not value or #value == 0 then return nil, reason or "connection closed" end
    if value == "\n" then return table.concat(chunks) end
    if value ~= "\r" then
      length = length + 1
      chunks[length] = value
    end
  end
  return nil, "HTTP line exceeds its size limit."
end

local function readRequest(client)
  local requestLine, lineError = readLine(client, 8192)
  if not requestLine then return nil, lineError end
  local method, target, version = requestLine:match("^(%u+)%s+(%S+)%s+HTTP/(1%.[01])$")
  if not method then return nil, "Malformed HTTP request line." end

  local headers, headerBytes, headerCount = {}, 0, 0
  while true do
    local line, readError = readLine(client, 8192)
    if not line then return nil, readError end
    headerBytes = headerBytes + #line + 2
    headerCount = headerCount + 1
    if headerBytes > MAX_HEADER_BYTES or headerCount > MAX_HEADER_COUNT then
      return nil, "HTTP headers exceed their size limit."
    end
    if line == "" then break end
    local name, value = line:match("^([^:]+):%s*(.-)%s*$")
    if not name then return nil, "Malformed HTTP header." end
    name = name:lower()
    if headers[name] ~= nil then return nil, "Duplicate HTTP header: " .. name end
    headers[name] = trim(value)
  end

  if headers["transfer-encoding"] then
    return nil, "Transfer-Encoding is not supported."
  end
  local contentLength = 0
  if headers["content-length"] then
    if not headers["content-length"]:match("^%d+$") then
      return nil, "Content-Length must be an integer."
    end
    contentLength = tonumber(headers["content-length"])
  elseif method == "POST" then
    return nil, "Content-Length is required."
  end
  if contentLength > api.MAX_REQUEST_BYTES then
    return nil, "Request body exceeds the 4 MB size limit.", 413
  end
  local contentType = headers["content-type"]
  if contentType then contentType = trim(contentType:match("^[^;]+") or ""):lower() end
  if method == "POST" and contentType ~= "application/json" then
    return nil, "Content-Type must be application/json.", 415
  end
  local body = ""
  if contentLength > 0 then
    local received, receiveError, partial = client:receive(contentLength)
    body = received or partial or ""
    if #body ~= contentLength then
      return nil, "Request body ended before Content-Length bytes were read."
    end
  end
  return {
    method = method,
    version = version,
    target = target,
    headers = headers,
    body = body,
    contentType = contentType,
  }
end

local function decodeJson(body)
  local ok, value = pcall(json.decode, body)
  if not ok then return nil, "Request body is not valid JSON: " .. tostring(value) end
  return value
end

local function readIndex()
  local file, openError = io.open(INDEX_PATH, "rb")
  if not file then error("Could not read the web UI: " .. tostring(openError), 0) end
  local body = file:read("*a")
  file:close()
  return body
end

local function readVisualizer()
  local file, openError = io.open(VISUALIZER_PATH, "rb")
  if not file then error("Could not read the optimizer visualizer: "
    .. tostring(openError), 0) end
  local body = file:read("*a")
  file:close()
  return body
end

local function readQuestRoutePage()
  local file, openError = io.open(QUEST_ROUTE_PATH, "rb")
  if not file then error("Could not read the quest-route page: "
    .. tostring(openError), 0) end
  local body = file:read("*a")
  file:close()
  return body
end

local function readZonePlansPage()
  local file, openError = io.open(ZONE_PLANS_PATH, "rb")
  if not file then error("Could not read the zone-plans page: "
    .. tostring(openError), 0) end
  local body = file:read("*a")
  file:close()
  return body
end

local function readZonePlanProgressPage()
  local file, openError = io.open(ZONE_PLAN_PROGRESS_PAGE_PATH, "rb")
  if not file then error("Could not read the zone-plan progress page: "
    .. tostring(openError), 0) end
  local body = file:read("*a")
  file:close()
  return body
end

local function readStaticSiteData(fileName)
  local file, openError = io.open(SITE_DATA_DIR .. "\\" .. fileName, "rb")
  if not file then return nil, openError end
  local body = file:read("*a")
  file:close()
  return body
end

local function zonePlanProgressData()
  local file, openError = io.open(ZONE_PLAN_PROGRESS_PATH, "rb")
  if not file then return nil, openError end
  local body = file:read("*a")
  file:close()
  local ok, progress = pcall(json.decode, body)
  if not ok or type(progress) ~= "table"
    or type(progress.zones) ~= "table"
    or type(progress.events) ~= "table"
  then
    error("Zone-plan progress file has an invalid structure.", 0)
  end
  return progress
end

local function handle(client, port)
  client:settimeout(20)
  local request, requestError, requestStatus = readRequest(client)
  if not request then
    return send(client, requestStatus or 400, { error = requestError })
  end
  if not localOrigin(request.headers, port) then
    return send(client, 403, { error = "Only localhost requests are allowed." })
  end

  local path = request.target:match("^([^?]*)") or request.target
  if request.method == "GET" then
    if path == "/" or path == "/index.html" then
      local ok, body = pcall(readIndex)
      if not ok then return send(client, 500, { error = tostring(body) }) end
      return send(client, 200, body, "text/html; charset=utf-8")
    elseif path == "/optimizer_visualizer.html" then
      local ok, body = pcall(readVisualizer)
      if not ok then return send(client, 500, { error = tostring(body) }) end
      return send(client, 200, body, "text/html; charset=utf-8")
    elseif path == "/world_map.html" then
      local file, err = io.open(WORLD_MAP_PATH, "rb")
      if not file then return send(client, 500, { error = tostring(err) }) end
      local body = file:read("*a")
      file:close()
      return send(client, 200, body, "text/html; charset=utf-8")
    elseif path == "/quest_route.html" then
      local ok, body = pcall(readQuestRoutePage)
      if not ok then return send(client, 500, { error = tostring(body) }) end
      return send(client, 200, body, "text/html; charset=utf-8")
    elseif path == "/zone_plans.html" then
      local ok, body = pcall(readZonePlansPage)
      if not ok then return send(client, 500, { error = tostring(body) }) end
      return send(client, 200, body, "text/html; charset=utf-8")
    elseif path == "/zone_plan_progress.html" then
      local ok, body = pcall(readZonePlanProgressPage)
      if not ok then return send(client, 500, { error = tostring(body) }) end
      return send(client, 200, body, "text/html; charset=utf-8")
    elseif path == "/data/zone-plans.json" then
      local body, openError = readStaticSiteData("zone-plans.json")
      if not body then
        return send(client, 404, {
          error = "Static zone-plan data is unavailable. Run "
            .. "offline\\build_zone_plan_site.ps1: " .. tostring(openError),
        }, "application/json; charset=utf-8")
      end
      return send(client, 200, body, "application/json; charset=utf-8")
    elseif path == "/data/world-geometry.json" then
      local body, openError = readStaticSiteData("world-geometry.json")
      if not body then
        return send(client, 404, {
          error = "Static world geometry is unavailable. Run "
            .. "offline\\build_zone_plan_site.ps1: " .. tostring(openError),
        }, "application/json; charset=utf-8")
      end
      return send(client, 200, body, "application/json; charset=utf-8")
    elseif path == "/api/zone-plan-progress" then
      local ok, result, openError = pcall(zonePlanProgressData)
      if not ok then
        return send(client, 500, {
          error = "Could not read zone-plan progress: " .. tostring(result),
        })
      end
      if not result then
        return send(client, 200, {
          schemaVersion = 1,
          status = "IDLE",
          message = "Progress feed unavailable: " .. tostring(openError),
          elapsedSeconds = 0,
          parallelZones = 0,
          totalZones = 0,
          provenZones = 0,
          activeZones = 0,
          zones = {},
          events = {},
        })
      end
      return send(client, 200, result)
    elseif path == "/api/quest-route" then
      local profileRequested = request.target:match("[?&]profile=") ~= nil
      local profile = request.target:match("[?&]profile=([^&]*)")
      local jobPath = QUEST_ROUTE_JOB_PATH
      if profileRequested then
        if profile == "human-starter-1-5" then
          jobPath = HUMAN_STARTER_ROUTE_JOB_PATH
        elseif profile == "ortools-rolling" then
          jobPath = ORTOOLS_ROLLING_ROUTE_JOB_PATH
        else
          return send(client, 400, { error = "Unknown quest-route profile." })
        end
      end
      local file, err = io.open(jobPath, "rb")
      if not file then return send(client, 404, { error = tostring(err) }) end
      local body = file:read("*a")
      file:close()
      return send(client, 200, body, "application/json; charset=utf-8")
    elseif path == "/route_crossings.js" then
      local file, err = io.open(ROUTE_CROSSINGS_PATH, "rb")
      if not file then return send(client, 500, { error = tostring(err) }) end
      local body = file:read("*a")
      file:close()
      return send(client, 200, body, "application/javascript; charset=utf-8")
    elseif path == "/route_map.js" then
      local file, err = io.open(ROUTE_MAP_PATH, "rb")
      if not file then return send(client, 500, { error = tostring(err) }) end
      local body = file:read("*a")
      file:close()
      return send(client, 200, body, "application/javascript; charset=utf-8")
    elseif path == "/api/world-geometry" then
      local status, result = api.Handle(path, nil, RUNTIME)
      return send(client, status, result)
    elseif path == "/api/rolling-route-meta" then
      local size, err = rollingTraceSize()
      if not size then return send(client, 404, { error = tostring(err) }) end
      return send(client, 200, { status = "ready", size = size })
    elseif path == "/api/rolling-route" then
      local body, err = readRollingTrace()
      if not body then return send(client, 404, { error = tostring(err) }) end
      return send(client, 200, body, "application/json; charset=utf-8")
    elseif path == "/api/states" then
      local ok, result = pcall(api.GetStates)
      if not ok then return send(client, 500, { error = tostring(result) }) end
      return send(client, 200, result)
    elseif path == "/api/plan/job" then
      local status, result = api.Handle(path, nil, RUNTIME)
      -- Finished plans carry one state snapshot per route step; stream them.
      if status == 200 then
        return sendStreamingJson(client, result, request.version)
      end
      return send(client, status, result)
    elseif path == "/api/plan/map" then
      local status, result = api.Handle(path, nil, RUNTIME)
      return send(client, status, result)
    elseif path == "/api/plan/events" then
      local after = tonumber(request.target:match("[?&]after=(%d+)")) or 0
      local status, result = api.Handle(path, { after = after }, RUNTIME)
      return send(client, status, result)
    end
    return send(client, 404, { error = "Not found." })
  elseif request.method ~= "POST" then
    return send(client, 404, { error = "Not found." })
  end

  local payload, decodeError = decodeJson(request.body)
  if decodeError then return send(client, 400, { error = decodeError }) end
  local status, result = api.Handle(path, payload, RUNTIME)
  if path == "/api/world" and status == 200 then
    return sendStreamingJson(client, result, request.version)
  end
  return send(client, status, result)
end

local function parsePort(arguments)
  local port = DEFAULT_PORT
  local index = 1
  while index <= #arguments do
    local argument = arguments[index]
    if argument == "--help" or argument == "-h" then
      return nil, "help"
    elseif argument == "--port" then
      index = index + 1
      port = tonumber(arguments[index])
    elseif argument:match("^%-%-port=") then
      port = tonumber(argument:match("^%-%-port=(.*)$"))
    else
      return nil, "Unknown option: " .. tostring(argument)
    end
    if not port then return nil, "Port must be an integer from 1 to 65535." end
    index = index + 1
  end
  if port ~= math.floor(port) or port < 1 or port > 65535 then
    return nil, "Port must be an integer from 1 to 65535."
  end
  return port
end

local port, argumentError = parsePort(arg or {})
if argumentError == "help" then
  io.write("Usage: lua offline\\fakewow_web.lua [--port PORT]\n")
  os.exit(0)
end
if not port then
  io.stderr:write(argumentError, "\n")
  os.exit(2)
end

local listener, bindError = socket.bind("127.0.0.1", port)
if not listener then
  io.stderr:write("Could not start FakeWoW Web on port ", tostring(port),
    ": ", tostring(bindError), "\n")
  os.exit(1)
end
local _, actualPort = listener:getsockname()
listener:settimeout(1)
io.write("FakeWoW Manual Task Explorer: http://127.0.0.1:", actualPort, "\n")
io.write("Press Ctrl+C to stop the local server.\n")
io.flush()

local running = true
while running do
  -- Poll quickly while a plan job is active so stepping stays responsive.
  listener:settimeout(api.HasActiveJob() and 0.02 or 1)
  local client, acceptError = listener:accept()
  if client then
    streamingResponseStarted = false
    local ok, requestError = pcall(handle, client, actualPort)
    if not ok then
      io.stderr:write("FakeWoW Web request failed: ", tostring(requestError), "\n")
      if not streamingResponseStarted then
        pcall(send, client, 500, { error = tostring(requestError) })
      end
    end
    client:close()
  elseif acceptError ~= "timeout" then
    if acceptError ~= "closed" then
      io.stderr:write("FakeWoW Web accept failed: ", tostring(acceptError), "\n")
    end
    running = false
  end
  if running then api.StepJob(0.2) end
end

listener:close()
