return function(Harness)
  Harness.test("Lua web server serves localhost and rejects foreign origins", function()
    local socket = require("socket")
    local originalBind = socket.bind
    local originalArguments = arg
    local originalWrite = io.write
    local responses = {}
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
    if not ok then error(err, 0) end

    Harness.assertStringContains(responses[1], "HTTP/1.1 200 OK")
    Harness.assertStringContains(responses[1], "X-Content-Type-Options: nosniff")
    Harness.assertStringContains(responses[2], "HTTP/1.1 403 Forbidden")
    Harness.assertStringContains(responses[3], "HTTP/1.1 400 Bad Request")
    Harness.assertStringContains(responses[3], "Planning horizon")
    Harness.assertStringContains(responses[4], "HTTP/1.1 413 Payload Too Large")
  end)
end
