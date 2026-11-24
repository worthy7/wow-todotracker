local Harness = {
  tests = {},
  skips = {},
}

local function display(value)
  if type(value) == "string" then
    return string.format("%q", value)
  end
  return tostring(value)
end

function Harness.test(name, callback)
  assert(type(name) == "string", "test name must be a string")
  assert(type(callback) == "function", "test callback must be a function")
  Harness.tests[#Harness.tests + 1] = {
    name = name,
    callback = callback,
  }
end

function Harness.skip(name, reason)
  Harness.skips[#Harness.skips + 1] = {
    name = name,
    reason = reason,
  }
end

function Harness.fail(message)
  error(message or "assertion failed", 2)
end

function Harness.assertEqual(expected, actual, message)
  if expected ~= actual then
    local prefix = message and (message .. ": ") or ""
    error(prefix .. "expected " .. display(expected) .. ", got " .. display(actual), 2)
  end
  return actual
end

function Harness.assertTrue(actual, message)
  if actual ~= true then
    error((message and (message .. ": ") or "") .. "expected true, got " .. display(actual), 2)
  end
  return actual
end

function Harness.assertFalse(actual, message)
  if actual ~= false then
    error((message and (message .. ": ") or "") .. "expected false, got " .. display(actual), 2)
  end
  return actual
end

function Harness.assertNil(actual, message)
  if actual ~= nil then
    error((message and (message .. ": ") or "") .. "expected nil, got " .. display(actual), 2)
  end
end

function Harness.assertNotNil(actual, message)
  if actual == nil then
    error((message and (message .. ": ") or "") .. "expected a non-nil value", 2)
  end
  return actual
end

function Harness.assertContains(values, expected, message)
  for _, value in ipairs(values or {}) do
    if value == expected then return value end
  end
  error(
    (message and (message .. ": ") or "")
      .. "expected list to contain " .. display(expected),
    2
  )
end

function Harness.assertStringContains(value, fragment, message)
  if type(value) ~= "string" or not string.find(value, fragment, 1, true) then
    error(
      (message and (message .. ": ") or "")
        .. "expected " .. display(value) .. " to contain " .. display(fragment),
      2
    )
  end
end

local function traceback(message)
  if type(debug) == "table" and type(debug.traceback) == "function" then
    return debug.traceback(tostring(message), 2)
  end
  return tostring(message)
end

function Harness.run(testFilter)
  local passed, failed = 0, 0
  local selected = 0
  local collectedHeapKB = collectgarbage("count")

  for _, test in ipairs(Harness.tests) do
    if testFilter == nil or test.name == testFilter then
      selected = selected + 1
      local started = os.clock()
      local ok, err = xpcall(test.callback, traceback)
      -- Real-data suites retain large runtimes; collecting after tests that grew
      -- the heap keeps the next route build's peak within 32-bit Lua's address
      -- space. Small tests skip the full sweep over the retained master data.
      if collectgarbage("count") - collectedHeapKB > 32 * 1024 then
        collectgarbage("collect")
        collectedHeapKB = collectgarbage("count")
      end
      local elapsed = os.clock() - started
      local timing = elapsed >= 1 and string.format(" (%.1fs)", elapsed) or ""
      if ok then
        passed = passed + 1
        io.write("PASS ", test.name, timing, "\n")
      else
        failed = failed + 1
        io.write("FAIL ", test.name, timing, "\n", tostring(err), "\n")
      end
    end
  end

  if testFilter ~= nil and selected == 0 then
    io.write("No Lua test matched filter ", testFilter, ".\n")
    return false
  end

  for _, skipped in ipairs(Harness.skips) do
    io.write("BLOCKED ", skipped.name, " -- ", skipped.reason, "\n")
  end

  io.write(
    string.format(
      "\nLua tests: %d passed, %d failed, %d blocked.\n",
      passed,
      failed,
      #Harness.skips
    )
  )
  io.flush()

  if failed > 0 then
    error(string.format("%d Lua test(s) failed.", failed), 0)
  end

  return {
    passed = passed,
    failed = failed,
    blocked = #Harness.skips,
  }
end

return Harness
