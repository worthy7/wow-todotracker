return function(Harness)
  Harness.test("Lua web server serves localhost and rejects foreign origins", function()
    local socket = require("socket")
    local originalBind = socket.bind
    local originalArguments = arg
    local originalWrite = io.write
    local originalOpen = io.open
    local responses = {}
    local routeJobBodies = {
      [ADDON_DIR .. "\\offline\\quest_route_job.json"] = '{"job":"default"}',
      [ADDON_DIR .. "\\offline\\human_starter_1_5_job.json"] =
        '{"job":"human-starter"}',
      [ADDON_DIR .. "\\offline\\ortools_rolling_route_job.json"] =
        '{"job":"ortools-rolling"}',
    }
    local openedRouteJobs = {}
    io.open = function(path, mode)
      local body = routeJobBodies[path]
      if body then
        openedRouteJobs[#openedRouteJobs + 1] = path
        return {
          read = function() return body end,
          close = function() end,
        }
      end
      return originalOpen(path, mode)
    end
    local function clientFor(request)
      local position = 1
      return {
        settimeout = function() end,
        receive = function(_, count)
          if position > #request then return nil, "closed", "" end
          local value = request:sub(position, position + count - 1)
          position = position + #value
          return value
        end,
        send = function(_, response)
          responses[#responses + 1] = response
          return #response
        end,
        close = function() end,
      }
    end
    local function postRequest(origin, body)
      return table.concat({
        "POST /api/goals HTTP/1.1\r\n",
        "Host: 127.0.0.1:8765\r\n",
        "Origin: ", origin, "\r\n",
        "Content-Type: application/json\r\n",
        "Content-Length: ", tostring(#body), "\r\n\r\n",
        body,
      })
    end
    local body = '{"state":"TTFW2:encoded-state",'
      .. '"settings":{"constraints":{"planningHorizonLevels":61}}}'
    local clients = {
      clientFor("GET /api/states HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n\r\n"),
      clientFor(postRequest("http://evil.example:8765", body)),
      clientFor(postRequest("http://127.0.0.1:8765", body)),
      clientFor("POST /api/goals HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n"
        .. "Content-Type: application/json\r\n"
        .. "Content-Length: 4194305\r\n\r\n"),
      clientFor("GET /world_map.html HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n\r\n"),
      clientFor("GET /api/plan/map HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n\r\n"),
      clientFor("GET /route_map.js HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n\r\n"),
      clientFor("GET /api/quest-route HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n\r\n"),
      clientFor("GET /api/quest-route?profile=human-starter-1-5 HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n\r\n"),
      clientFor("GET /api/quest-route?profile=ortools-rolling HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n\r\n"),
      clientFor("GET /api/quest-route?profile=unknown HTTP/1.1\r\n"
        .. "Host: 127.0.0.1:8765\r\n\r\n"),
    }
    local accepted = 0
    local listener = {
      getsockname = function() return "127.0.0.1", 8765 end,
      settimeout = function() end,
      accept = function()
        accepted = accepted + 1
        if clients[accepted] then return clients[accepted] end
        return nil, "closed"
      end,
      close = function() end,
    }

    socket.bind = function(host, port)
      Harness.assertEqual("127.0.0.1", host)
      Harness.assertEqual(8765, port)
      return listener
    end
    arg = {}
    io.write = function() end
    local ok, err = pcall(dofile, ADDON_DIR .. "\\offline\\fakewow_web.lua")
    socket.bind = originalBind
    arg = originalArguments
    io.write = originalWrite
    io.open = originalOpen
    if not ok then error(err, 0) end

    Harness.assertStringContains(responses[1], "HTTP/1.1 200 OK")
    Harness.assertStringContains(responses[1], "X-Content-Type-Options: nosniff")
    Harness.assertStringContains(responses[2], "HTTP/1.1 403 Forbidden")
    Harness.assertStringContains(responses[3], "HTTP/1.1 400 Bad Request")
    Harness.assertStringContains(responses[3], "Planning horizon")
    Harness.assertStringContains(responses[4], "HTTP/1.1 413 Payload Too Large")
    Harness.assertStringContains(responses[5], "HTTP/1.1 200 OK")
    Harness.assertStringContains(responses[5], "Offline world quest map")
    Harness.assertStringContains(responses[6], "HTTP/1.1 200 OK")
    Harness.assertStringContains(responses[6], '"status":"idle"')
    Harness.assertStringContains(responses[7], "HTTP/1.1 200 OK")
    Harness.assertStringContains(responses[7], "function createView")
    Harness.assertStringContains(responses[8], '{"job":"default"}')
    Harness.assertStringContains(responses[9], '{"job":"human-starter"}')
    Harness.assertStringContains(responses[10], '{"job":"ortools-rolling"}')
    Harness.assertStringContains(responses[11], "HTTP/1.1 400 Bad Request")
    Harness.assertStringContains(responses[11], "Unknown quest-route profile.")
    Harness.assertEqual(3, #openedRouteJobs)
    Harness.assertEqual(ADDON_DIR .. "\\offline\\quest_route_job.json",
      openedRouteJobs[1])
    Harness.assertEqual(ADDON_DIR .. "\\offline\\human_starter_1_5_job.json",
      openedRouteJobs[2])
    Harness.assertEqual(ADDON_DIR .. "\\offline\\ortools_rolling_route_job.json",
      openedRouteJobs[3])
  end)

  Harness.test("Lua web server streams world map responses in bounded chunks", function()
    local socket = require("socket")
    local json = require("json")
    local realDofile, originalBind, originalArguments = dofile, socket.bind, arg
    local originalWrite, originalStderr = io.write, io.stderr
    local api = realDofile(ADDON_DIR .. "\\offline\\fakewow_web_api.lua")
    local title = string.rep('Quest "name" ', 6000)
    api.NewRuntime = function() return { get_world_catalog = function()
      return { maps = {}, tasks = { { title = title, points = {} } }, missing = 0 }
    end } end
    local body = '{"minLevel":1,"maxLevel":62,"includeUnknown":false}'
    local request = "POST /api/world HTTP/1.1\r\nHost: 127.0.0.1:8765\r\n"
      .. "Content-Type: application/json\r\nContent-Length: " .. #body .. "\r\n\r\n" .. body
    local function clientFor(fail, http10)
      local input = http10 and request:gsub("HTTP/1%.1", "HTTP/1.0", 1) or request
      local position, responses = 1, {}
      return {
        responses = responses,
        settimeout = function() end,
        receive = function(_, count)
          if position > #input then return nil, "closed", "" end
          local value = input:sub(position, position + count - 1)
          position = position + #value
          return value
        end,
        send = function(_, value)
          if fail and #responses == 1 then return nil, "closed", 0 end
          responses[#responses + 1] = value
          return #value
        end,
        close = function() end,
      }
    end
    local clients = { clientFor(false), clientFor(true), clientFor(false, true) }
    local accepted, log = 0, {}
    socket.bind = function()
      return {
        getsockname = function() return "127.0.0.1", 8765 end,
        settimeout = function() end,
        accept = function()
          accepted = accepted + 1
          if clients[accepted] then return clients[accepted] end
          return nil, "closed"
        end,
        close = function() end,
      }
    end
    dofile = function(path)
      if path == ADDON_DIR .. "\\offline\\fakewow_web_api.lua" then return api end
      return realDofile(path)
    end
    arg, io.write = {}, function() end
    io.stderr = { write = function(_, ...) for _, value in ipairs({ ... }) do log[#log + 1] = value end end }
    local ok, err = pcall(realDofile, ADDON_DIR .. "\\offline\\fakewow_web.lua")
    dofile, socket.bind, arg = realDofile, originalBind, originalArguments
    io.write, io.stderr = originalWrite, originalStderr
    if not ok then error(err, 0) end

    local responses = clients[1].responses
    Harness.assertStringContains(responses[1], "Transfer-Encoding: chunked")
    Harness.assertTrue(#responses > 3)
    local chunks = {}
    for i = 2, #responses - 1 do
      local length, content = responses[i]:match("^(%x+)\r\n(.*)\r\n$")
      Harness.assertNotNil(length)
      Harness.assertEqual(tonumber(length, 16), #content)
      Harness.assertTrue(#content <= 32768)
      chunks[#chunks + 1] = content
    end
    Harness.assertEqual("0\r\n\r\n", responses[#responses])
    local decoded = json.decode(table.concat(chunks))
    Harness.assertEqual(title, decoded.tasks[1].title)
    Harness.assertTrue(json.util.IsArray(decoded.maps))
    Harness.assertTrue(json.util.IsArray(decoded.tasks[1].points))
    Harness.assertEqual(1, #clients[2].responses)
    Harness.assertStringContains(table.concat(log), "Could not send JSON response: closed")
    local http10 = clients[3].responses
    Harness.assertStringContains(http10[1], "HTTP/1.0 200 OK")
    Harness.assertNil(http10[1]:find("Transfer-Encoding", 1, true))
    local raw = {}
    for i = 2, #http10 do raw[#raw + 1] = http10[i] end
    Harness.assertEqual(title, json.decode(table.concat(raw)).tasks[1].title)
  end)
end
