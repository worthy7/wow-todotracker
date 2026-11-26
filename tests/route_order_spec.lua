return function(Harness, fixtures, loadAddonChunk)
  local function loadPlanner(player, namespace)
    namespace = namespace or {}
    -- Synthetic route scenarios use an open, obstacle-free walking plane.
    namespace.WalkNetwork = namespace.WalkNetwork or { Yards = function(a, b)
      if a.c ~= b.c then return nil end
      return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
    end }
    for _, fileName in ipairs({
      "IntegrationPorts.lua",
      "ActionState.lua",
      "GoalModel.lua",
      "QuestSelection.lua",
      "RouteEventPolicy.lua",
      "RouteBuildLifecycle.lua",
      "RouteRefreshCoordinator.lua",
      "QuestXPProjection.lua",
      "QuestieSources.lua",
      "BookSources.lua",
    }) do
      loadAddonChunk(fileName, namespace)
    end
    namespace.Ports.Set("wow", player)
    namespace.Ports.Set("questie", {})
    namespace.Ports.Set("questieDB", {})
    namespace.Ports.Set("mapwise", {})
    namespace.Ports.Set("oneForAll", {})
    loadAddonChunk("FlowUpPlanner.lua", namespace)
    return namespace
  end
  local player = fixtures.FakeWoWClient.new()
  local ToDo = loadPlanner(player)
  local function load(fileName)
    return loadAddonChunk(fileName, ToDo)
  end

  Harness.test("quest task context menu blacklists an objective using the client menu API", function()
    local game = fixtures.FakeWoWClient.new()
    local namespace = { Ports = ToDo.Ports, AvailableQuest = {} }
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local selected, title, action, rebuilds, status = nil, nil, nil, 0, nil
    game.MenuUtil = {
      CreateContextMenu = function(owner, generator)
        generator(owner, {
          CreateButton = function(_, text, callback)
            title, action = text, callback
          end,
        })
      end,
    }
    namespace.AvailableQuest.AddBlacklist = function(id, name)
      selected = { id = id, name = name }
      return true
    end
    loadAddonChunk("PlannerWindows.lua", namespace)
    namespace.AttachPlannerWindows({}, { Settings = function() return {} end }, {
      Number = function(value) return type(value) == "number" end,
      BuildRoute = function() rebuilds = rebuilds + 1 end,
      SetStatus = function(message) status = message end,
    })
    local step = { kind = "objective", questID = 123, questTitle = "Ignored quest" }
    local ok, failure = pcall(function()
      Harness.assertTrue(namespace.TaskContextMenu.Open({}, step))
      Harness.assertEqual("Blacklist quest", title)
      action()
      Harness.assertEqual(123, selected.id)
      Harness.assertEqual("Ignored quest", selected.name)
      Harness.assertEqual(0, rebuilds, "blacklisting removes the task without a rebuild")
      Harness.assertStringContains(status, "removed from the route")
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("mounted travel speed is ignored when the client returns a secret value", function()
    local game = fixtures.FakeWoWClient.new()
    game.IsMounted = function() return true end
    game.GetUnitSpeed = function() return 0, 14 end
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local function mountOption()
      for _, option in ipairs(ToDo.WorldContext.Movement()) do
        if option.name == "Current mount" then return option end
      end
    end
    local ok, failure = pcall(function()
      Harness.assertEqual(14, mountOption().speed)
      game.issecretvalue = function(value) return value == 14 end
      Harness.assertNil(mountOption(), "a secret speed must not be compared")
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("navigation points at the boarding flight master, then the task after landing", function()
    local game = fixtures.FakeWoWClient.new()
    local waypoints, mapWiseGoals = {}, {}
    game.TomTom = {
      AddWaypoint = function(_, map, x, y, options)
        waypoints[#waypoints + 1] = { map = map, x = x, y = y, title = options.title }
        return #waypoints
      end,
      RemoveWaypoint = function() end,
    }
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { read = read, actions = actions }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function(self, point)
        mapWiseGoals[#mapWiseGoals + 1] = point
        self.goal = point
        return true
      end,
      ShowRoute = function(self, index, userSelected)
        self.selectedIndex, self.userSelected = index, userSelected
      end,
    } })
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.routeDisplays = {
      blizzardWaypoint = false, mapWiseRoute = true, tomTomArrow = true,
    }
    local flightMaster = { c = 0, x = 10, y = 10, zone = "1429", mx = 0.4, my = 0.6,
      n = "Stormwind" }
    local task = { c = 0, x = 1000, y = 1000, zone = "1436", mx = 0.5, my = 0.5 }
    planner.RouteOrdering.TravelPath = function(from)
      if from.x < 500 then
        return { { k = "flight", a = flightMaster,
          b = { c = 0, x = 990, y = 990, n = "Sentinel Hill" } } }
      end
      return {}
    end
    table.insert(captured.read.Route(), {
      kind = "objective", questTitle = "Red Silk Bandanas", objectiveText = "Collect bandanas", point = task,
    })

    game.worldPosition = { c = 0, x = 0, y = 0 }
    local routed, message = captured.actions.RouteToStep(1)
    Harness.assertTrue(routed, message)
    Harness.assertEqual(1429, waypoints[#waypoints].map, "the arrow points at the flight master")
    Harness.assertEqual(0.4, waypoints[#waypoints].x)
    Harness.assertEqual("ToDo Tracker: Fly: Stormwind -> Sentinel Hill",
      waypoints[#waypoints].title)
    Harness.assertEqual(flightMaster, mapWiseGoals[#mapWiseGoals], "MapWise walks only to the flight master")

    local shown, routed = #waypoints, #mapWiseGoals
    planner.HandleAddonEvent("PLAYER_CONTROL_GAINED")
    Harness.assertEqual(shown, #waypoints, "nothing changes while the flight is still ahead")
    Harness.assertEqual(routed, #mapWiseGoals)

    game.worldPosition = { c = 0, x = 990, y = 990 }
    planner.HandleAddonEvent("PLAYER_CONTROL_GAINED")
    Harness.assertEqual(1436, waypoints[#waypoints].map, "after landing the arrow points at the task")
    Harness.assertStringContains(waypoints[#waypoints].title, "Collect bandanas")
    Harness.assertEqual(task, mapWiseGoals[#mapWiseGoals], "after landing MapWise walks to the task")
  end)

  Harness.test("dungeon exit navigation does not point to the outside entrance", function()
    local game = fixtures.FakeWoWClient.new()
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { read = read, actions = actions }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    local calls = 0
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function() calls = calls + 1; return true end,
    } })
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.routeDisplays = { mapWiseRoute = true }
    table.insert(captured.read.Route(), {
      kind = "dungeonExit", dungeonName = "Test",
      point = { c = 0, x = 10, y = 10, zone = "1429", mx = 0.4, my = 0.6 },
    })
    local routed, message = captured.actions.RouteToStep(1)
    Harness.assertTrue(routed, message)
    Harness.assertStringContains(message, "Leave manually")
    Harness.assertEqual(0, calls, "the entrance is not an interior exit waypoint")
  end)

  -- Minimal frame API for PlannerWindows: unknown capitalised methods no-op.
  local function installFakeUI(game)
    local widgets, methods = {}, {}
    local function newWidget(parent)
      local widget = setmetatable({ shown = true, hooks = {}, scripts = {}, offset = 0,
        parent = parent }, {
        __index = function(_, key)
          if methods[key] then return methods[key] end
          if type(key) == "string" and key:match("^%u") then return function() end end
        end,
      })
      widgets[#widgets + 1] = widget
      return widget
    end
    methods.CreateTexture = function() return newWidget() end
    methods.CreateFontString = function() return newWidget() end
    methods.Show = function(self) self.shown = true end
    methods.Hide = function(self) self.shown = false end
    methods.SetShown = function(self, shown) self.shown = shown and true or false end
    methods.IsShown = function(self) return self.shown end
    methods.IsVisible = function(self) return self.shown end
    methods.GetFrameLevel = function() return 1 end
    methods.SetParent = function(self, parent) self.parent = parent end
    methods.SetHeight = function(self, height) self.height = height end
    methods.SetSize = function(self, _, height) self.height = height end
    methods.GetHeight = function(self) return self.height or 400 end
    methods.GetWidth = function() return 300 end
    methods.GetStringHeight = function() return 14 end
    methods.GetVerticalScroll = function(self) return self.offset end
    methods.HookScript = function(self, name, hook) self.hooks[name] = hook end
    methods.SetScript = function(self, name, script) self.scripts[name] = script end
    methods.GetParent = function(self) return self.parent end
    methods.SetText = function(self, text) self.text = text end
    methods.GetText = function(self) return self.text or "" end
    methods.SetTextColor = function(self, ...) self.color = { ... } end
    methods.SetPoint = function(self, ...) self.point = { ... } end
    methods.AddLine = function(self, text)
      self.lines = self.lines or {}
      self.lines[#self.lines + 1] = text
    end
    methods.SetVerticalScroll = function(self, offset)
      self.offset = offset
      if self.hooks.OnVerticalScroll then self.hooks.OnVerticalScroll(self, offset) end
    end
    game.CreateFrame = function(_, _, parent) return newWidget(parent) end
    game.UIParent = newWidget()
    game.GameTooltip = newWidget()
    return widgets
  end

  Harness.test("planner find and map follow the displayed route without filtering", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local mapView = game.CreateFrame("Frame", nil, game.UIParent)
    local canvas = game.CreateFrame("Frame", nil, game.UIParent)
    local worldMap = game.CreateFrame("Frame", nil, game.UIParent)
    game.WorldMapFrame = worldMap
    local projections = 0
    local mapwise = {
      Map = { view = mapView, canvas = canvas, rect = { 0, 0, 1, 1 }, scale = 1 },
      RouteUI = { Projection = function(_, point)
        projections = projections + 1
        if point.c == 42 then return nil end
        return point.x, point.y
      end },
    }
    local routeSteps = {
      { kind = "objective", questTitle = "Wolves", objectiveText = "Kill wolves",
        point = { c = 0, x = 0.2, y = 0.3 } },
      { kind = "turnin", questTitle = "Other", point = { c = 0, x = 0.8, y = 0.7 } },
      { kind = "turnin", questTitle = "Wolves", point = { c = 0, x = 0.2, y = 0.3 } },
      { kind = "objective", questTitle = "Unlocated" },
      { kind = "objective", questTitle = "Unsupported map",
        point = { c = 42, x = 0.1, y = 0.1 } },
    }
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end,
        ShowStepTooltip = function() end },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "200 yd", 1 end,
      WorldContext = { Player = function() return nil end },
    }, { __index = ToDo })
    local oldGame, oldMapWise = ToDo.Ports.Get("wow"), ToDo.Ports.Get("mapwise")
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", mapwise)
    local status
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return {} end,
        Route = function() return routeSteps end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
      }, {
        Number = function(value) return type(value) == "number" and value == value end,
        SelectedQuestIDs = function() return nil, nil, "" end,
        StartSourceTaskCountRefresh = function() end,
        StepLocation = function() return "Elwynn Forest" end,
        HasWorldPoint = function(point) return type(point) == "table" and point.c ~= nil end,
        CountUnmappedRows = function() return 0 end,
        TaskSourceIcon = function() return nil end,
        DurationText = function() return "1 min" end,
        SetStatus = function(message) status = message end,
      })
      windows.CreateWindow()
      local input = windows.frame.findInput
      input:SetText("wolves")
      input.scripts.OnTextChanged(input)
      Harness.assertEqual("1/2", windows.frame.findResult.text)
      Harness.assertEqual(1, windows.frame.findIndex)
      windows.frame.findButton.scripts.OnClick()
      Harness.assertEqual(3, windows.frame.findIndex)
      Harness.assertEqual("2/2", windows.frame.findResult.text)
      input.scripts.OnEnterPressed(input)
      Harness.assertEqual(1, windows.frame.findIndex)
      input:SetText("not present")
      input.scripts.OnTextChanged(input)
      Harness.assertEqual("No matches", windows.frame.findResult.text)
      Harness.assertEqual(5, #routeSteps)

      windows.frame.routeMapButton.scripts.OnClick()
      Harness.assertStringContains(status, "1 tasks have no world location")
      Harness.assertStringContains(status, "1 locations cannot be projected")
      local pins, row = {}, nil
      for _, widget in ipairs(widgets) do
        if widget.label and widget.index then pins[widget.index] = widget end
        if widget.stepIndex == 3 and widget.step then row = widget end
      end
      Harness.assertNotNil(pins[1])
      Harness.assertNotNil(pins[2])
      Harness.assertNotNil(pins[3])
      Harness.assertEqual(nil, pins[4])
      Harness.assertEqual("3", pins[3].label.text)
      Harness.assertTrue(pins[1].point[4] ~= pins[3].point[4]
        or pins[1].point[5] ~= pins[3].point[5],
        "coincident tasks have independently hoverable markers")
      Harness.assertNotNil(row)
      row.scripts.OnEnter(row)
      Harness.assertEqual(1, pins[3].label.color[1])
      Harness.assertEqual(0.2, pins[3].label.color[3])
      Harness.assertTrue(pins[3].glow:IsShown())
      row.scripts.OnLeave(row)
      Harness.assertEqual(0.95, pins[3].label.color[3])
      Harness.assertFalse(pins[3].glow:IsShown())
      pins[3].scripts.OnEnter(pins[3])
      Harness.assertStringContains(game.GameTooltip.lines[1], "3.")
      Harness.assertStringContains(game.GameTooltip.lines[1], "Wolves")
      pins[3].scripts.OnLeave(pins[3])
      local overlay = pins[3].parent
      local before = projections
      overlay.scripts.OnUpdate(overlay, 0.3)
      Harness.assertEqual(before, projections, "an unchanged map does not reproject every task")
      routeSteps[3].objectiveSatisfied = true
      overlay.scripts.OnUpdate(overlay, 0.3)
      Harness.assertFalse(pins[3]:IsShown(), "completed tasks leave the map")
      windows.frame.routeMapButton.scripts.OnClick()
      Harness.assertStringContains(status, "disabled")
      ToDo.Ports.Set("mapwise", {})
      windows.frame.routeMapButton.scripts.OnClick()
      Harness.assertStringContains(status, "requires MapWise")
    end)
    ToDo.Ports.Set("wow", oldGame)
    ToDo.Ports.Set("mapwise", oldMapWise)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("route list creates widgets only for rows near the scroll viewport", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)

    local routeSteps = {}
    for index = 1, 300 do
      routeSteps[index] = { kind = "objective", questID = index,
        routeKey = "objective:" .. index, questTitle = "Quest " .. index,
        objectiveText = index == 1 and "Collect 3 linen" or nil }
    end
    local navigatedIndex
    local taskListMode = false
    local status
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "200 yd", 1 end,
      WorldContext = { Player = function() return nil end },
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return {} end,
        Route = function() return routeSteps end,
        TaskList = function() return routeSteps end,
        IsTaskListMode = function() return taskListMode end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
      }, {
        Number = function(value) return type(value) == "number" and value == value end,
        SelectedQuestIDs = function() return nil, nil, "" end,
        StartSourceTaskCountRefresh = function() end,
        StepLocation = function() return "Elwynn Forest" end,
        HasWorldPoint = function() return false end,
        CountUnmappedRows = function() return 0 end,
        TaskSourceIcon = function() return nil end,
        DurationText = function() return "1 min" end,
        RouteToStep = function(index) navigatedIndex = index; return true, "ok" end,
        SetStatus = function(message) status = message end,
      })
      windows.CreateWindow()
      local function shownStepIndexes()
        local shown = {}
        for _, widget in ipairs(widgets) do
          if widget.shown and widget.taskRow and widget.stepIndex and widget.step then
            shown[#shown + 1] = widget.stepIndex
          end
        end
        table.sort(shown)
        return shown
      end
      local shown = shownStepIndexes()
      Harness.assertEqual(1, shown[1])
      Harness.assertTrue(#shown > 0 and #shown <= 30,
        "only rows near the viewport are filled: " .. #shown)
      local firstObjectiveRow
      for _, widget in ipairs(widgets) do
        if widget.objectiveRow and widget.stepIndex == 1 then
          firstObjectiveRow = widget
          break
        end
      end
      Harness.assertTrue(firstObjectiveRow and firstObjectiveRow.card.shown,
        "task rows include a separate visible objective card")
      Harness.assertEqual("Collect 3 linen", firstObjectiveRow.card.title.text)
      firstObjectiveRow.scripts.OnClick(firstObjectiveRow, "LeftButton")
      Harness.assertEqual(1, navigatedIndex,
        "the separate objective row remains independently clickable")
      taskListMode = true
      navigatedIndex = nil
      firstObjectiveRow.scripts.OnClick(firstObjectiveRow, "LeftButton")
      Harness.assertEqual(1, navigatedIndex,
        "task-list objective rows navigate without an optimized route")
      Harness.assertTrue(windows.frame.content.height > 300 * 48,
        "the content height covers every route row")

      windows.frame.findInput:SetText("Quest 250")
      windows.frame.findInput.scripts.OnTextChanged(windows.frame.findInput)
      Harness.assertEqual(250, windows.frame.findIndex)
      local found = shownStepIndexes()
      local visibleMatch = false
      for _, index in ipairs(found) do
        if index == 250 then visibleMatch = true end
      end
      Harness.assertTrue(visibleMatch, "find must scroll to a virtualized task")

      windows.frame.scroll:SetVerticalScroll(10000)
      shown = shownStepIndexes()
      Harness.assertTrue(#shown > 0 and #shown <= 30,
        "only rows after scrolling: " .. #shown)
      Harness.assertTrue(shown[1] > 100 and shown[#shown] < 200,
        "scrolling fills the rows under the viewport: " .. shown[1] .. "-" .. shown[#shown])
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task list groups consecutive steps from the same quest", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local routeSteps = {
      { kind = "objective", questID = 10, routeKey = "quest-10-a",
        questTitle = "First quest", objectiveText = "First objective" },
      { kind = "objective", questID = 10, routeKey = "quest-10-b",
        questTitle = "First quest", objectiveText = "Second objective" },
      { kind = "objective", questID = 11, routeKey = "quest-11",
        questTitle = "Other quest", objectiveText = "Other objective" },
      { kind = "turnin", questID = 10, routeKey = "quest-10-turnin",
        questTitle = "First quest" },
    }
    local taskListMode = true
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "200 yd", 1 end,
      WorldContext = { Player = function() return nil end },
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return {} end,
        Route = function() return routeSteps end,
        TaskList = function() return routeSteps end,
        IsTaskListMode = function() return taskListMode end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
      }, {
        Number = function(value) return type(value) == "number" and value == value end,
        SelectedQuestIDs = function() return nil, nil, "" end,
        StartSourceTaskCountRefresh = function() end,
        StepLocation = function() return "Elwynn Forest" end,
        HasWorldPoint = function() return false end,
        CountUnmappedRows = function() return 0 end,
        TaskSourceIcon = function() return nil end,
        DurationText = function() return "1 min" end,
        RouteToStep = function() return true, "ok" end,
        SetStatus = function() end,
      })
      windows.CreateWindow()
      local taskHeaders = {}
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.taskRow and widget.stepIndex then
          taskHeaders[#taskHeaders + 1] = widget.stepIndex
        end
      end
      Harness.assertEqual(3, #taskHeaders)
      Harness.assertEqual(1, taskHeaders[1])
      Harness.assertEqual(3, taskHeaders[2])
      Harness.assertEqual(4, taskHeaders[3],
        "a quest header returns after another quest is interleaved")
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task list re-render updates an existing visible estimate", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local taskList = {
      { kind = "objective", questID = 10, routeKey = "quest-10",
        questTitle = "Moving quest", point = { c = 0, x = 10, y = 0 },
        estimatedTravelSeconds = 100, estimatedTotalSeconds = 100 },
    }
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "200 yd", 1 end,
      WorldContext = { Player = function() return nil end },
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return {} end,
        Route = function() return taskList end,
        TaskList = function() return taskList end,
        IsTaskListMode = function() return true end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
      }, {
        Number = function(value) return type(value) == "number" and value == value end,
        SelectedQuestIDs = function() return nil, nil, "" end,
        StartSourceTaskCountRefresh = function() end,
        StepLocation = function() return "Elwynn Forest" end,
        HasWorldPoint = function(point) return type(point) == "table" and point.c ~= nil end,
        CountUnmappedRows = function() return 0 end,
        TaskSourceIcon = function() return nil end,
        DurationText = function(seconds) return tostring(seconds) .. "s" end,
        SetStatus = function() end,
      })
      windows.CreateWindow()
      local function visibleTaskRow()
        for _, widget in ipairs(widgets) do
          if widget.shown and widget.taskRow and widget.stepIndex == 1 then
            return widget
          end
        end
      end
      local row = visibleTaskRow()
      Harness.assertNotNil(row)
      Harness.assertEqual("~100s", row.estimate.text)
      taskList = {
        { kind = "objective", questID = 10, routeKey = "quest-10",
          questTitle = "Moving quest", point = { c = 0, x = 10, y = 0 },
          estimatedTravelSeconds = 20, estimatedTotalSeconds = 20 },
      }
      windows.frame:Render()
      Harness.assertEqual("~20s", row.estimate.text)
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("clicking an item source card navigates to that source instead of the planned one", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local auctionHouse = { c = 0, x = 500, y = 0, itemSourceCategory = "auctionHouse" }
    local vendor = { c = 0, x = 50, y = 0, itemSourceCategory = "vendor", targetName = "Thor" }
    local itemTask = { kind = "objective", questID = 9, questTitle = "Linen", routeKey = "linen",
      itemSourceItemID = 2589, itemSourceDetailsByCategory = {}, point = auctionHouse,
      routeCandidates = { auctionHouse, vendor } }
    local routeSteps = { { kind = "turnin", routeKey = "start", questTitle = "Start",
      point = { c = 0, x = 0, y = 0 } }, itemTask }
    local taskListMode = false
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "200 yd", 1 end,
      WorldContext = { Player = function() return nil end },
      RouteOrdering = setmetatable({
        TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(routeSteps,
          function(from, to) return math.abs(to.x - from.x) end),
      }, { __index = ToDo.RouteOrdering }),
    }, { __index = ToDo })
    local navigations = {}
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return {} end,
        Route = function() return routeSteps end,
        TaskList = function() return routeSteps end,
        IsTaskListMode = function() return taskListMode end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
      }, {
        Number = function(value) return type(value) == "number" and value == value end,
        SelectedQuestIDs = function() return nil, nil, "" end,
        StartSourceTaskCountRefresh = function() end,
        StepLocation = function() return "Elwynn Forest" end,
        HasWorldPoint = function() return true end,
        CountUnmappedRows = function() return 0 end,
        TaskSourceIcon = function() return nil end,
        DurationText = function(seconds) return seconds .. "s" end,
        SetStatus = function() end,
        RouteToStep = function(index, point, title)
          navigations[#navigations + 1] = { index = index, point = point, title = title }
          return true, ""
        end,
      })
      windows.CreateWindow()
      local cards = {}
      for _, widget in ipairs(widgets) do
        if widget.shown and type(widget.entry) == "table" then cards[#cards + 1] = widget end
      end
      Harness.assertEqual(2, #cards, "the planned source and the alternative are both cards")
      local vendorCard = cards[1].entry.title == "Vendor: Thor" and cards[1] or cards[2]
      Harness.assertEqual("Vendor: Thor", vendorCard.entry.title)
      vendorCard.scripts.OnClick(vendorCard, "LeftButton")
      Harness.assertEqual(1, #navigations)
      Harness.assertEqual(2, navigations[1].index, "the alternative belongs to the item task")
      Harness.assertEqual(vendor, navigations[1].point)
      Harness.assertEqual("Vendor: Thor", navigations[1].title)
      taskListMode = true
      vendorCard.scripts.OnClick(vendorCard, "LeftButton")
      Harness.assertEqual(2, #navigations,
        "task-list source cards navigate without an optimized route")
      Harness.assertEqual(vendor, navigations[2].point)
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("a quest event on a long route renders once and reuses unchanged travel legs", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { windows = windows, read = read }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.RouteAnalysis.InitializeSavedVariables({})
    local pathSearches = 0
    planner.RouteOrdering.TravelPath = function()
      pathSearches = pathSearches + 1
      return {}
    end
    game.worldPosition = { c = 0, x = 0, y = 0 }
    local route = captured.read.Route()
    route[1] = { kind = "availableQuest", questID = 101, questTitle = "Quest 101",
      routeKey = "accept-101", point = { c = 0, x = 1, y = 1 } }
    for index = 2, 200 do
      route[index] = { kind = "objective", questID = 1000 + index,
        questTitle = "Quest " .. index, routeKey = "objective-" .. index,
        point = { c = 0, x = index * 10, y = 0 } }
    end
    planner.RouteOrdering.TaskEdges = planner.RouteOrdering.BuildTaskEdges(route)
    captured.windows.CreateWindow()
    local frame = captured.windows.frame
    frame:Show()
    local render, renders = frame.Render, 0
    frame.Render = function(...)
      renders = renders + 1
      return render(...)
    end
    frame:Render()
    Harness.assertTrue(pathSearches >= 199, "the first render resolves every leg")

    renders, pathSearches = 0, 0
    game:AcceptQuest(101, { title = "Quest 101" })
    planner.HandleAddonEvent("QUEST_ACCEPTED", 101)

    Harness.assertEqual("objective-2", captured.read.Route()[1].routeKey,
      "the accepted quest's pickup task leaves the route")
    Harness.assertEqual(1, renders, "the event renders the route once")
    Harness.assertTrue(pathSearches <= 2,
      "unchanged legs come from the cache: " .. pathSearches .. " path searches")
  end)

  Harness.test("early quest acceptance reconciles the route and checks actual log capacity", function()
    local function runCase(overflow, conflict)
    local quests = {}
    for id = 1, 39 do quests[id] = true end
    local game = fixtures.FakeWoWClient.new({ quests = quests, bags = { [6010] = 2 } })
    installFakeUI(game)
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { read = read }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    planner.RouteStaleness.Clear()
    local provider = {
      EvaluateQuestIDs = function(_, _, ids)
        local available = {}
        for _, id in ipairs(ids) do available[id] = false end
        return { available = available }
      end,
      StateInputIDs = function(_, id) return { id } end,
      GetQuest = function(_, id)
        return { id = id, exclusiveTo = conflict and id == 102 and { 101 } or nil }
      end,
    }
    planner.QuestAvailability = { FromPorts = function() return provider end }
    planner.CharacterSnapshot = { Capture = function()
      local state = game.actionState
      return {
        level = state.level, quests = state.activeQuests,
        completedQuests = state.completedQuests,
        questObjectives = state.questObjectives,
        questReadyToTurnIn = state.questReadyToTurnIn,
        bags = state.bagItems, xpState = { level = state.level, xp = 100 },
      }
    end }
    local point = { c = 0, x = 1, y = 1 }
    local route = captured.read.Route()
    route[1] = { kind = "availableQuest", questID = 101,
      routeKey = "quest-accept:101", point = point }
    route[2] = { kind = "objective", questID = 101, questObjectiveIndex = 1,
      routeKey = "objective:101", plannedForAvailableQuestID = 101,
      futureQuestStage = true, requiredStopKeys = { "quest-accept:101" }, point = point }
    route[3] = { kind = "turnin", questID = 1, routeKey = "quest-turnin:1", point = point }
    route[4] = { kind = "availableQuest", questID = 102,
      routeKey = "quest-accept:102", point = point }
    if overflow then route[3], route[4] = route[4], route[3] end
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { route[1], route[2], route[3], route[4] },
      planningContext = {
        goalPlan = { goals = {} },
        goalState = { level = game.actionState.level, simulationReady = true,
          captureAvailability = { completedQuests = true } },
        initialXPState = { level = game.actionState.level, xp = 0 },
        conditionalTasks = {},
        availableQuestProjection = { provider = provider, availability = { available = {} } },
      },
    })
    game:AcceptQuest(101, { title = "Early quest" })
    planner.HandleAddonEvent("QUEST_ACCEPTED", 101)

    local result = captured.read.Route()
    Harness.assertEqual(3, #result)
    Harness.assertEqual("objective:101", result[1].routeKey)
    Harness.assertNil(result[1].requiredStopKeys)
    if overflow then
      Harness.assertStringContains(planner.RouteStaleness.GetReason(), "capacity")
    elseif conflict then
      Harness.assertStringContains(planner.RouteStaleness.GetReason(), "conflicts")
    else
      Harness.assertNil(planner.RouteStaleness.GetReason())
    end
    Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
    local state = planner.RoutePlannerInputSnapshot.Get().planningContext.goalState
    Harness.assertNotNil(state.activeQuests[101])
    Harness.assertEqual(2, state.bagItems[6010])
    Harness.assertEqual(100, state.xpState.xp)

    end
    runCase(false)
    runCase(true)
    runCase(false, true)
  end)

  Harness.test("repeatable hand-ins the client never flags count as completed", function()
    -- Repeatable 308 is never flagged completed by the client; non-repeatable
    -- 309 must still wait for the client's completed-quest flag.
    local game = fixtures.FakeWoWClient.new({ quests = { [308] = true, [309] = true } })
    installFakeUI(game)
    local planner = loadPlanner(game, {})
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    planner.Ports.Set("questieDB", {
      IsRepeatable = function(questID) return questID == 308 end,
      GetQuest = function(questID) return { id = questID } end,
    })
    game.actionState.activeQuests[308] = nil
    game.actionState.activeQuests[309] = nil
    planner.HandleAddonEvent("QUEST_TURNED_IN", 308)
    planner.HandleAddonEvent("QUEST_TURNED_IN", 309)
    local observed = planner.ObservedTurnIns()
    Harness.assertTrue(observed[308])
    Harness.assertNil(observed[309])
  end)

  Harness.test("confirmed turn-in preserves the route and refreshes prepared character state", function()
    local game = fixtures.FakeWoWClient.new({
      quests = { [101] = true }, questReadyToTurnIn = { [101] = true },
      bags = { [6010] = 2 },
    })
    installFakeUI(game)
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { read = read }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    planner.RouteStaleness.Clear()
    local provider = {
      EvaluateQuestIDs = function(_, _, ids, options)
        local available = {}
        for _, id in ipairs(ids) do available[id] = id == 102 end
        Harness.assertTrue(options.allowRepeatableQuestIDs[102])
        return { available = available }
      end,
      StateInputIDs = function(_, id) return { id, 101 } end,
      GetQuest = function(_, id) return { id = id, preQuestSingle = { 101 } } end,
    }
    planner.QuestAvailability = { FromPorts = function() return provider end }
    planner.CharacterSnapshot = { Capture = function()
      local state = game.actionState
      return {
        level = state.level, quests = state.activeQuests,
        completedQuests = state.completedQuests,
        questObjectives = state.questObjectives,
        questReadyToTurnIn = state.questReadyToTurnIn,
        bags = state.bagItems, xpState = { level = state.level, xp = 125 },
      }
    end }
    local point = { c = 0, x = 1, y = 1 }
    local route = captured.read.Route()
    route[1] = { kind = "turnin", questID = 101, routeKey = "quest-turnin:101", point = point }
    route[2] = { kind = "availableQuest", questID = 102, routeKey = "quest-accept:102",
      requiredStopKeys = { "quest-turnin:101" }, point = point }
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { route[1], route[2] },
      planningContext = {
        goalPlan = { goals = {} },
        goalState = { level = game.actionState.level, simulationReady = true,
          captureAvailability = { completedQuests = true } },
        initialXPState = { level = game.actionState.level, xp = 0 },
        conditionalTasks = {},
        discovery = {
          affectedQuestIDs = function() return { 102 } end,
          requiredChildQuestIDs = { [102] = true },
          createDiscoverStops = function(_, availability)
            return function() return {}, availability end
          end,
        },
        availableQuestProjection = { provider = provider,
          availability = { available = { [102] = false } } },
      },
    })
    planner.HandleAddonEvent("QUEST_TURNED_IN", 101)
    Harness.assertEqual(2, #captured.read.Route(), "an event alone must not remove the hand-in")
    game:TurnInQuest(101)
    planner.HandleAddonEvent("QUEST_LOG_UPDATE")
    local result = captured.read.Route()
    Harness.assertEqual(1, #result)
    Harness.assertEqual(102, result[1].questID)
    Harness.assertNil(result[1].requiredStopKeys)
    Harness.assertNil(planner.RouteStaleness.GetReason())
    Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
    local context = planner.RoutePlannerInputSnapshot.Get().planningContext
    Harness.assertTrue(context.goalState.completedQuests[101])
    Harness.assertNil(context.goalState.activeQuests[101])
    Harness.assertEqual(125, context.initialXPState.xp)
    Harness.assertTrue(context.availableQuestProjection.availability.available[102])

    local handInOnly = { kind = "turnin", questID = 103, handInOnly = true,
      routeKey = "quest-turnin:103", point = point }
    result[#result + 1] = handInOnly
    local inputs = planner.RoutePlannerInputSnapshot.Get()
    inputs.tasks[#inputs.tasks + 1] = handInOnly
    game.actionState.completedQuests[103] = true
    planner.HandleAddonEvent("QUEST_TURNED_IN", 103)
    Harness.assertEqual(1, #captured.read.Route(),
      "a completed-quest delta confirms a hand-in-only task")
    Harness.assertTrue(planner.RoutePlannerInputSnapshot.Get()
      .planningContext.goalState.completedQuests[103])

    local unconfirmed = { kind = "turnin", questID = 104, handInOnly = true,
      routeKey = "quest-turnin:104", point = point }
    result = captured.read.Route()
    result[#result + 1] = unconfirmed
    planner.HandleAddonEvent("QUEST_TURNED_IN", 104)
    Harness.assertEqual(2, #captured.read.Route(),
      "an unconfirmed hand-in-only task must remain visible")
    Harness.assertStringContains(planner.RoutePlannerInputSnapshot.staleReason,
      "could not be confirmed")
  end)

  Harness.test("route build stages list percent, then a check and duration per stage", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { windows = windows, read = read }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    planner.RouteAnalysis.InitializeSavedVariables({})
    local clock = 0
    planner.Ports.NowMilliseconds = function() return clock end
    captured.windows.CreateWindow()
    local frame = captured.windows.frame
    frame:Show()
    local progress = planner.RouteProgress
    local function stageRows()
      local found = {}
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.check and widget.label then found[#found + 1] = widget end
      end
      return found
    end

    frame.buildingRoute = true
    progress.BeginStages(true, true)
    frame:Render()
    local rows = stageRows()
    Harness.assertEqual(3, #rows, "goal builds skip the ordering stage")
    Harness.assertEqual("running", rows[1].status.text)
    Harness.assertEqual("-", rows[2].status.text, "later stages wait")

    clock = 1500
    progress.SetTravelModel(50, 100)
    Harness.assertTrue(rows[1].check.shown, "a finished stage shows a check")
    Harness.assertEqual("1.5 s", rows[1].time.text)
    Harness.assertEqual("50%", rows[2].status.text, "progress updates without a render")

    clock = 70000
    progress.SetGoalSearch({ completedGoals = 1, goalCount = 3, currentBranchDepth = 12,
      expandedStates = 500, lowerBoundPrunes = 7 })
    Harness.assertEqual("1m 08s", rows[2].time.text)
    Harness.assertEqual("running", rows[3].status.text)
    Harness.assertStringContains(rows[3].label.text,
      "goals 1/3 · depth 12 · 500 states · 7 pruned")

    progress.FinishStages()
    frame:Render()
    Harness.assertEqual(0, #stageRows(), "the first solution replaces the stage rows")
    progress.BeginStages(true, true)
    progress.ShowStages(false)
    frame:Render()
    rows = stageRows()
    Harness.assertEqual(3, #rows, "non-goal builds retain ordering instead of search")
    progress.SetOrdering(1, 2)
    Harness.assertEqual("50%", rows[3].status.text)
    progress.FinishStages()
    frame.buildingRoute = false
  end)

  Harness.test("goal search keeps the previous route when no result is found", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { windows = windows, read = read, actions = actions }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    local buildError
    planner.LogDiagnostic = function(topic, message)
      if topic == "Route build error" then buildError = message end
    end
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.planTarget = { mode = "allTasks" }
    settings.hearthstoneDestination = { c = 0, x = 20, y = 0 }
    captured.windows.CreateWindow()
    local oldStep = { kind = "objective", questID = 11, routeKey = "old",
      point = { c = 0, x = 1, y = 0 } }
    table.insert(captured.read.Route(), oldStep)
    local oldTravelPath = function() return {} end
    local newTravelPath = function() return {} end
    planner.RouteOrdering.TravelPath = oldTravelPath
    planner.WorldContext.CaptureTravel = function() return {} end
    local travelCheckpoint
    planner.TravelTimeModel.Build = function(inputs)
      travelCheckpoint = inputs.yield
      return { travelTime = function() return 1 end,
        travelPath = newTravelPath }
    end
    local hearthReady, outcome = true, "limit"
    planner.HearthstoneAvailability.IsReady = function() return hearthReady end
    local orderCalls, observedRoute, observedPath, searchOptions = 0
    local yieldingSearch, searchResumeDelay
    local originalAfter = planner.Ports.After
    planner.Ports.After = function(delay, callback)
      if yieldingSearch then
        searchResumeDelay = delay
        return originalAfter(delay, function()
          game.clock = game.clock + 10
          callback()
        end)
      end
      return originalAfter(delay, callback)
    end
    local originalBuildTaskEdges = planner.RouteOrdering.BuildTaskEdges
    planner.RouteOrdering.BuildTaskEdges = function(...)
      if outcome == "partial" then game.clock = game.clock + 0.020 end
      return originalBuildTaskEdges(...)
    end
    planner.RouteOptimizer.OrderStops = function() orderCalls = orderCalls + 1 end
    planner.GoalPlanner.SearchRouteWithExclusions = function(_, _, _, _, _, options)
      observedRoute, observedPath, searchOptions =
        captured.read.Route()[1], planner.RouteOrdering.TravelPath, options
      if outcome == "yield" then
        yieldingSearch = true
        options.onProgress(7, { expandedStates = 7 })
        game.clock = game.clock + 0.049
        options.onSearchWork()
        Harness.assertNil(searchResumeDelay, "49 ms should not yield")
        game.clock = game.clock + 0.002
        options.onSearchWork()
        game.clock = game.clock + 0.051
        options.onSearchWork()
        yieldingSearch = false
      end
      if outcome == "travelYield" then
        yieldingSearch = true
        game.clock = game.clock + 0.049
        travelCheckpoint()
        Harness.assertNil(searchResumeDelay, "travel work must share the 50 ms search slice")
        game.clock = game.clock + 0.002
        travelCheckpoint()
        yieldingSearch = false
      end
      if outcome == "budgetYield" then
        yieldingSearch = true
        game.clock = game.clock + 60.1
        Harness.assertTrue(options.onSearchWork(), "an expired budget stops the search")
        yieldingSearch = false
      end
      if outcome == "deadEnd" then
        local deadEnd = { depth = 2, expandedStates = 3, level = 10,
          lastRouteKey = "quest-turnin:123", applicableActions = 0, levelBlocked = true,
          message = "Goal search dead end after 2 step(s) (level 10, last quest-turnin:123): 1 remaining task(s) cannot be done (levelBlocked=1).",
          blockedTasks = { { task = "Late quest", routeKey = "quest-turnin:124",
            reason = "levelBlocked", detail = 12 } } }
        options.onDeadEnd(deadEnd)
        return nil, { status = "deadEnd", deadEnd = deadEnd }, deadEnd.message
      end
      if outcome == "cancelled" then
        captured.windows.frame.goalSearchUserCancelled = true
        return nil, { cancelled = true }
      end
      if outcome == "partial" then
        local partial = { { kind = "objective", questID = 22, routeKey = "new",
          point = { c = 0, x = 2, y = 0 } } }
        options.onPartialSolution(partial, { status = "partial", partial = true })
        local advice = captured.read.Route().recommendedAbandons
        Harness.assertEqual(333, Harness.assertNotNil(advice)[1].questID,
          "the published partial route already recommends the failed quest")
        local missing
        for _, entry in ipairs(advice) do
          if entry.questID == 400 then missing = entry end
        end
        Harness.assertNil(missing,
          "unprogressed quest suggestions no longer depend on a partial route")
        yieldingSearch = true
        game.clock = game.clock + 0.049
        options.onSearchWork()
        Harness.assertTrue(searchResumeDelay == nil or searchResumeDelay == 0.01,
          "publication resume starts a fresh slice")
        yieldingSearch = false
        captured.windows.frame.goalSearchUserCancelled = true
        return nil, { status = "partial", partial = true, cancelled = true }
      end
      return nil, { status = "limit" }, "Test search limit."
    end
    local candidate = { kind = "objective", questID = 22, routeKey = "new",
      points = { { c = 0, x = 2, y = 0 } } }
    local prepared = {
      tasks = { candidate },
      planningContext = {
        goalSearchEnabled = true, allTasksTarget = true,
        goalState = { level = 1, simulationReady = true },
        origin = { c = 0, x = 0, y = 0 },
      },
    }
    local function runBuild()
      captured.actions.BuildRoute(false, true, "Manual build", prepared)
      for _ = 1, 200 do
        if not captured.windows.frame.buildingRoute then break end
        if not game:RunNextTimer() then break end
      end
      Harness.assertFalse(captured.windows.frame.buildingRoute)
    end
    runBuild()
    Harness.assertEqual(0, orderCalls)
    Harness.assertEqual(oldStep, observedRoute, "unordered candidates must not replace the visible route")
    Harness.assertEqual(oldTravelPath, observedPath, "the old route retains its travel model")
    Harness.assertEqual(5, searchOptions.partialEveryDepth)
    Harness.assertEqual(1.1, searchOptions.rankingTravelWeight)
    Harness.assertTrue(searchOptions.hearthstoneAvailable)
    Harness.assertEqual(20, searchOptions.hearthstoneDestination.x)
    Harness.assertEqual(oldStep, captured.read.Route()[1])
    Harness.assertEqual(oldTravelPath, planner.RouteOrdering.TravelPath)
    Harness.assertStringContains(captured.windows.frame.status:GetText(), "previous route was kept")

    outcome = "yield"
    runBuild()
    Harness.assertTrue(searchResumeDelay == 0 or searchResumeDelay == 0.01,
      "resume should be scheduled immediately")
    local timingLog = table.concat(settings.routeBuildLog, "\n")
    Harness.assertStringContains(timingLog, "Final: states=7; active=")
    Harness.assertStringContains(timingLog, "wait=")
    Harness.assertStringContains(timingLog, "yields=")

    outcome, searchResumeDelay = "travelYield", nil
    runBuild()
    Harness.assertTrue(searchResumeDelay == 0 or searchResumeDelay == 0.01,
      "travel work yields after the search slice")

    outcome, searchResumeDelay = "budgetYield", nil
    settings.goalSearchMinutes = 1
    runBuild()
    Harness.assertTrue(searchResumeDelay == 0 or searchResumeDelay == 0.01,
      "an expired budget still yields before stopping long inner work")
    settings.goalSearchMinutes = 10

    outcome = "deadEnd"
    runBuild()
    local deadEndLog = table.concat(settings.routeBuildLog, "\n")
    Harness.assertStringContains(deadEndLog,
      "ERROR: Goal search dead end after 2 step(s) (level 10, last quest-turnin:123)")
    Harness.assertStringContains(deadEndLog,
      "1/1 Late quest [quest-turnin:124]: requires level 12")
    Harness.assertStringContains(captured.windows.frame.status:GetText(),
      "Goal search dead end after 2 step(s)")
    Harness.assertEqual(oldStep, captured.read.Route()[1],
      "a dead end fails the build without replacing the route")

    outcome, hearthReady = "cancelled", false
    runBuild()
    Harness.assertFalse(searchOptions.hearthstoneAvailable)
    Harness.assertNil(searchOptions.hearthstoneDestination)
    Harness.assertEqual(oldStep, captured.read.Route()[1])
    Harness.assertEqual(oldTravelPath, planner.RouteOrdering.TravelPath)

    game:AcceptQuest(333, { title = "Failed quest" })
    game.failedQuests[333] = true
    for questID = 400, 438 do
      game.actionState.activeQuests[questID] = { title = "Held quest " .. questID }
    end
    prepared.planningContext.goalState.activeQuests = game.actionState.activeQuests
    outcome, searchResumeDelay = "partial", nil
    runBuild()
    Harness.assertEqual("new", captured.read.Route()[1].routeKey)
    Harness.assertEqual(newTravelPath, planner.RouteOrdering.TravelPath)
    Harness.assertStringContains(captured.windows.frame.status:GetText(), "keeping the partial route", buildError)
    Harness.assertStringContains(table.concat(settings.routeBuildLog, "\n"),
      "publication=20 ms in 1")

    outcome = "limit"
    table.remove(captured.read.Route(), 1)
    runBuild()
    Harness.assertEqual(0, #captured.read.Route(), "no unordered route is shown without a previous one")
    Harness.assertStringContains(captured.windows.frame.status:GetText(), "Test search limit")
  end)

  Harness.test("automatic optimization pauses once and resumes the retained goal search", function()
    local function runCase(mode)
      local game = fixtures.FakeWoWClient.new()
      installFakeUI(game)
      local captured
      local namespace = setmetatable({}, {
        __newindex = function(target, key, value)
          if key == "AttachPlannerWindows" then
            local attach = value
            value = function(windows, read, actions)
              captured = { windows = windows, read = read, actions = actions }
              return attach(windows, read, actions)
            end
          end
          rawset(target, key, value)
        end,
      })
      local planner = loadPlanner(game, namespace)
      loadAddonChunk("RouteActionConfirmation.lua", planner)
      local settings = planner.RouteAnalysis.InitializeSavedVariables({
        planTarget = { mode = "allTasks" }, taskGrouping = "off",
        goalSearchMinutes = 1, autoOptimize = mode ~= "manual",
      })
      if mode ~= "manual" then
        Harness.assertTrue(planner.RouteAnalysis.SetAutoOptimize(true))
      end
      loadAddonChunk("TaskActionSimulator.lua", planner)
      local buildError
      planner.LogDiagnostic = function(topic, message)
        if topic == "Route build error" then buildError = message end
      end
      captured.windows.CreateWindow()
      planner.WorldContext.CaptureTravel = function() return {} end
      planner.WorldContext.Player = function() return { c = 0, x = 0, y = 0 } end
      planner.HearthstoneAvailability.IsReady = function() return false end
      local function travel(from, to)
        return math.sqrt((to.x - from.x) ^ 2 + (to.y - from.y) ^ 2)
      end
      planner.TravelTimeModel.Build = function()
        return { travelTime = travel, travelPath = function() return {} end,
          closestStopPointForState = function(stop) return stop.points[1] end }
      end
      local sourceCalls = 0
      planner.RouteSourceCache.Get = function()
        sourceCalls = sourceCalls + 1
        error("resuming must not recollect sources")
      end
      local searchCalls, solutions, partials = 0, 0, 0
      local firstCost, firstStates
      local search = planner.GoalPlanner.SearchRouteWithExclusions
      planner.GoalPlanner.SearchRouteWithExclusions = function(tasks, plan, state, origin, model, options)
        searchCalls = searchCalls + 1
        local onSolution, onPartial = options.onSolution, options.onPartialSolution
        options.onSolution = function(route, info)
          solutions = solutions + 1
          firstCost = firstCost or info.estimatedSeconds
          firstStates = firstStates or info.expandedStates
          return onSolution(route, info)
        end
        options.onPartialSolution = function(...)
          partials = partials + 1
          return onPartial(...)
        end
        return search(tasks, plan, state, origin, model, options)
      end
      local tasks = {}
      for index, point in ipairs({
        { c = 0, x = 1, y = 0 }, { c = 0, x = 0, y = 2 }, { c = 0, x = 3, y = 0 },
      }) do
        tasks[index] = { kind = "classSkill", spellID = 5000 + index,
          routeKey = "skill:" .. index, points = { point } }
      end
      local prepared = {
        tasks = tasks,
        planningContext = {
          goalSearchEnabled = true, allTasksTarget = true,
          goalState = planner.ActionState.Create({ level = 20, simulationReady = true }),
          origin = { c = 0, x = 0, y = 0 },
        },
      }
      local function advance(untilFirst)
        for _ = 1, 200 do
          local state = planner.RouteAnalysis.GetBuildState()
          if not state.active or state.paused or untilFirst and solutions > 0 then return end
          if not game:RunNextTimer() then return end
        end
        error("route build did not reach its next checkpoint")
      end
      captured.actions.BuildRoute(false, true, "Manual build", prepared)
      advance(mode == "toggle")
      if mode == "toggle" then
        Harness.assertFalse(planner.RouteAnalysis.GetBuildState().paused)
        Harness.assertTrue(planner.RouteAnalysis.SetAutoOptimize(false))
        advance()
      end
      if mode ~= "automatic" then
        local state = planner.RouteAnalysis.GetBuildState()
        Harness.assertTrue(state.active, buildError or captured.windows.frame.status:GetText())
        Harness.assertTrue(state.paused)
        Harness.assertEqual(1, solutions, "pause only after the first complete solution")
        Harness.assertTrue(captured.read.Route().goalReached)
        Harness.assertEqual(3, #captured.read.Route())
        Harness.assertFalse(captured.read.Route().goalSearch.exact)
        local visible = captured.read.Route()
        game:AdvanceTime(120)
        Harness.assertEqual(1, solutions, "paused timers cannot explore another branch")
        Harness.assertEqual(visible, captured.read.Route(), "the usable route stays installed")
        if mode == "toggle" then
          Harness.assertTrue(planner.RouteAnalysis.SetAutoOptimize(true))
        else
          Harness.assertTrue(planner.RouteAnalysis.ResumeBuild())
          Harness.assertFalse(settings.autoOptimize, "manual Resume does not change the saved default")
        end
        advance()
      end
      Harness.assertFalse(planner.RouteAnalysis.GetBuildState().active,
        captured.windows.frame.status:GetText())
      Harness.assertEqual(1, searchCalls, "Resume continues the same search invocation")
      Harness.assertEqual(0, sourceCalls)
      local route = captured.read.Route()
      Harness.assertTrue(route.goalReached)
      Harness.assertTrue(route.goalSearch.exact,
        "paused time must not exhaust the one-minute optimization budget")
      Harness.assertTrue(route.goalSearch.estimatedSeconds < firstCost,
        "the retained search must find a better route, not merely keep the first")
      Harness.assertTrue(route.goalSearch.expandedStates > firstStates)
      Harness.assertTrue(partials > 0, "partial routes are published without auto-pausing")
      local replayed, _, _, replayError = planner.GoalPlanner.ReplayRoutePrefix(
        route, prepared.planningContext.goalState, nil, #route)
      Harness.assertNotNil(replayed, replayError)
      for index = 1, 3 do Harness.assertTrue(replayed.knownSpells[5000 + index]) end
    end
    runCase("manual")
    runCase("automatic")
    runCase("toggle")
  end)

  Harness.test("accepting a loaded quest reconciles the running search without recollecting", function()
    local function runCase(captureFails, stageOnly, unexpected, interrupt)
      local game = fixtures.FakeWoWClient.new()
      installFakeUI(game)
      local captured
      local namespace = setmetatable({}, {
        __newindex = function(target, key, value)
          if key == "AttachPlannerWindows" then
            local attach = value
            value = function(windows, read, actions)
              captured = { windows = windows, read = read, actions = actions }
              return attach(windows, read, actions)
            end
          end
          rawset(target, key, value)
        end,
      })
      local planner = loadPlanner(game, namespace)
      loadAddonChunk("RouteActionConfirmation.lua", planner)
      loadAddonChunk("TaskActionSimulator.lua", planner)
      planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
      local settings = planner.RouteAnalysis.InitializeSavedVariables()
      settings.planTarget = { mode = "allTasks" }
      planner.CharacterSnapshot = { Capture = function()
        if captureFails then return nil, "test capture unavailable" end
        local state = game.actionState
        return {
          level = state.level, quests = state.activeQuests,
          completedQuests = state.completedQuests,
          questObjectives = state.questObjectives,
          questReadyToTurnIn = state.questReadyToTurnIn,
          bags = state.bagItems,
          xpState = planner.QuestXPProjection.CreateState(
            state.level, 0, planner.QuestXPProjection.XPToNextLevel(state.level), 60),
        }
      end }
      local diagnostics = {}
      planner.LogDiagnostic = function(topic, message)
        diagnostics[#diagnostics + 1] = tostring(topic) .. ": " .. tostring(message)
      end
        planner.WorldContext.Player = function() return { c = 0, x = 0, y = 0 } end
        planner.WorldContext.CaptureTravel = function() return {} end
        planner.TravelTimeModel.Build = function()
          return { travelTime = function() return 1 end, travelPath = function() return {} end,
          closestStopPointForState = function(stop) return stop.points[1] end }
      end
      planner.HearthstoneAvailability.IsReady = function() return false end
      local sourceCalls = 0
      planner.RouteSourceCache.Get = function()
        sourceCalls = sourceCalls + 1
        error("prepared search must not recollect sources")
      end
      local calls, restartedTasks, restartedState = 0
      local search = planner.GoalPlanner.SearchRouteWithExclusions
      planner.GoalPlanner.SearchRouteWithExclusions = function(tasks, plan, state, origin, travel, options)
        calls = calls + 1
        if calls == 1 then
          coroutine.yield("Searching")
          if options.shouldCancel() then return nil, { cancelled = true } end
          return search(tasks, plan, state, origin, travel, options)
        end
        restartedTasks, restartedState = tasks, state
        return search(tasks, plan, state, origin, travel, options)
      end
      local point = { c = 0, x = 1, y = 1 }
      local filters = {}
      for _, tabID in ipairs({ "quests", "flight", "skills" }) do
        for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID) or {}) do
          filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
        end
      end
      local snapshot = planner.RoutePlannerInputSnapshot.Set({
        tasks = {
          { kind = "availableQuest", questID = 271, routeKey = "quest-accept:271",
            points = { point } },
          { kind = "objective", questID = 271, questObjectiveIndex = 1,
            routeKey = "objective:271", plannedForAvailableQuestID = 271,
            objectiveCurrent = 0, objectiveCurrentKnown = true, objectiveRequired = 2,
            futureQuestStage = true, requiredStopKeys = { "quest-accept:271" },
            points = { point } },
        },
        filters = filters,
        planningContext = {
          goalSearchEnabled = true, allTasksTarget = true,
          goalPlan = { goals = {} },
          goalState = { level = game.actionState.level, simulationReady = true,
            captureAvailability = { completedQuests = true } },
          initialXPState = planner.QuestXPProjection.CreateState(game.actionState.level,
            0, planner.QuestXPProjection.XPToNextLevel(game.actionState.level), 60),
          conditionalTasks = {},
          settings = settings,
          origin = { c = 0, x = 0, y = 0 },
        },
      })
      if stageOnly then table.remove(snapshot.tasks, 1) end
      captured.windows.CreateWindow()
      captured.actions.BuildRoute(false, true, "Task Explorer", snapshot)
      for _ = 1, 200 do
        if calls == 1 then break end
        if not game:RunNextTimer() then break end
      end
      Harness.assertEqual(1, calls, table.concat(diagnostics, "\n"))
      if stageOnly or interrupt then
        captured.windows.frame.goalSearchRevalidationReady = false
      end
      local acceptedID = unexpected and 272 or 271
      game:ApplyAction({ type = "acceptQuest", questID = acceptedID,
        quest = { title = "Accepted quest" },
        objectives = { [1] = { current = 1, required = 2, complete = false } } })
      planner.HandleAddonEvent("QUEST_ACCEPTED", acceptedID)
      if unexpected then
        Harness.assertStringContains(table.concat(diagnostics, "\n"),
          "WARNING: QUEST_ACCEPTED revealed unplanned task quest #272")
        Harness.assertEqual(1, calls, "an unplanned acceptance must not restart from incomplete inputs")
        return
      end
      Harness.assertNil(table.concat(diagnostics, "\n"):find("WARNING: QUEST_ACCEPTED", 1, true))
      if captureFails then
        Harness.assertEqual(1, calls, "an unreconciled snapshot must not restart")
        Harness.assertStringContains(planner.RoutePlannerInputSnapshot.staleReason,
          "test capture unavailable")
        return
      end
      if not stageOnly and not interrupt then
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
          "planned acceptance should keep the existing search running")
        for _ = 1, 200 do
          if not captured.windows.frame.buildingRoute then break end
          if not game:RunNextTimer() then break end
        end
        Harness.assertFalse(captured.windows.frame.buildingRoute)
        Harness.assertEqual(1, calls, table.concat(settings.routeBuildLog or {}, "\n"))
        Harness.assertEqual(0, sourceCalls)
        local route = captured.read.Route()
        Harness.assertEqual("objective:271", Harness.assertNotNil(route[1],
          captured.windows.frame.status:GetText() .. "\n"
            .. table.concat(settings.routeBuildLog or {}, "\n")).routeKey)
        Harness.assertEqual(1, route[1].objectiveCurrent)
        Harness.assertTrue(route.goalSearch.approximate)
        Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
        return
      end
      if interrupt == "settings" then
        settings.planTarget = { mode = "reachLevel", level = 2 }
        for _ = 1, 200 do
          if captured.windows.frame.status:GetText():find("Planner settings changed", 1, true) then break end
          if not game:RunNextTimer() then break end
        end
        Harness.assertEqual(1, calls, "changed settings must not restart with old inputs")
        Harness.assertStringContains(captured.windows.frame.status:GetText(), "Planner settings changed")
        Harness.assertStringContains(table.concat(settings.routeBuildLog or {}, "\n"),
          "settings.planTarget")
        return
      end
      if interrupt == "combat" then
        game:SetCombat(true)
        for _ = 1, 200 do
          if captured.windows.frame.routeBuildPendingManual then break end
          if not game:RunNextTimer() then break end
        end
        Harness.assertTrue(captured.windows.frame.routeBuildPendingManual)
        game:SetCombat(false)
        planner.HandleAddonEvent("PLAYER_REGEN_ENABLED")
      end
      for _ = 1, 200 do
        if calls >= 2 and not captured.windows.frame.buildingRoute then break end
        if not game:RunNextTimer() then break end
      end
      Harness.assertEqual(2, calls, table.concat(diagnostics, "\n")
        .. "\n" .. table.concat(settings.routeBuildLog or {}, "\n"))
      Harness.assertEqual(0, sourceCalls)
      Harness.assertNotNil(restartedState.activeQuests[271])
      Harness.assertEqual(1, restartedState.questObjectives[271][1].current)
      Harness.assertEqual(2, restartedState.questObjectives[271][1].required)
      Harness.assertEqual(1, #restartedTasks)
      Harness.assertEqual("objective:271", restartedTasks[1].routeKey)
      Harness.assertEqual(1, restartedTasks[1].objectiveCurrent,
        "the restarted task reflects progress already present on acceptance")
      Harness.assertNil(restartedTasks[1].requiredStopKeys)
      local first = Harness.assertNotNil(captured.read.Route()[1],
        tostring(captured.windows.frame.status:GetText()) .. "\n" .. table.concat(diagnostics, "\n"))
      Harness.assertEqual("objective:271", first.routeKey)
      Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
    end
    runCase(false)
    runCase(false, true)
    runCase(true)
    runCase(false, false, true)
    runCase(false, false, false, "combat")
    runCase(false, false, false, "settings")
  end)

  Harness.test("running search reconciles expected progress and compares character signals", function()
    local function runCase(kind)
      local ready = kind == "turnin" or kind == "turninDelayed"
        or kind == "turninMixed" or kind == "decrease"
      local game = fixtures.FakeWoWClient.new({
        quests = { [271] = { title = "Quest 271" }, [272] = { title = "Quest 272" } },
        questObjectives = {
          [271] = { [1] = { current = ready and 2 or 0, required = 2, complete = ready } },
          [272] = { [1] = { current = 0, required = 1, complete = false } },
        },
        questReadyToTurnIn = ready and { [271] = true } or {},
      })
      if kind == "bagsLoss" then game:SetBagCount(100, 2) end
      installFakeUI(game)
      local captured
      local namespace = setmetatable({}, {
        __newindex = function(target, key, value)
          if key == "AttachPlannerWindows" then
            local attach = value
            value = function(windows, read, actions)
              captured = { windows = windows, read = read, actions = actions }
              return attach(windows, read, actions)
            end
          end
          rawset(target, key, value)
        end,
      })
      local planner = loadPlanner(game, namespace)
      loadAddonChunk("RouteActionConfirmation.lua", planner)
      loadAddonChunk("TaskActionSimulator.lua", planner)
      planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
      local settings = planner.RouteAnalysis.InitializeSavedVariables()
      settings.planTarget = { mode = "allTasks" }
      local xp = kind == "xpLoss" and 10 or 0
      local learnedSpell = false
      local movementChanged = false
      local taxiState = 2
      game.IsPlayerSpell = function(id) return id == 12345 and learnedSpell end
      if kind == "movementRelevant" or kind == "currentMount" then
        planner.WorldContext.Movement = function()
          local options = { { name = "Walk", speed = 7, cast = 0 } }
          if movementChanged then
            options[#options + 1] = {
              name = kind == "currentMount" and "Current mount" or "Travel Form",
              speed = 10, cast = 0,
            }
          end
          return options
        end
      end
      if kind == "taxiSame" or kind == "taxiChanged" then
        game.GetTaxiMapID = function() return 1415 end
        game.C_Map.GetBestMapForUnit = function() return 1415 end
        game.Enum = { FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 } }
        game.C_TaxiMap.GetAllTaxiNodes = function()
          return {
            { nodeID = 990001, name = "Current master", state = 0,
              position = { x = 0.4, y = 0.6 } },
            { nodeID = 990002, name = "Other node", state = taxiState,
              position = { x = 0.5, y = 0.6 } },
          }
        end
        local profile = planner.FlightPathKnowledge.GetProfile()
        planner.FlightPathKnowledge.CaptureForProfile(profile, "Initial taxi capture")
      end
      if kind == "bankUnrelated" or kind == "bankRelevant"
        or kind == "bankRelevantConditional" or kind == "bookBankUnrelated"
        or kind == "bookBankRelevant" or kind == "bankTransfer"
        or kind == "bankTransferReverse" then
        game.bank = (kind == "bankTransfer" or kind == "bankTransferReverse")
          and { [100] = 1 } or { [777] = 1 }
        planner.SaveBankSnapshot("Initial bank")
      end
      if kind == "signals" or kind == "bindChanged" then
        settings.hearthstoneDestination = { c = 0, x = 0, y = 0 }
      end
      planner.RouteStaleness.Clear()
      game.UnitXP = function() return xp end
      game.UnitXPMax = function() return planner.QuestXPProjection.XPToNextLevel(game.level) end
      game.GetMaxPlayerLevel = function() return 60 end
      planner.WorldContext.Player = function() return { c = 0, x = 0, y = 0 } end
      planner.CharacterSnapshot.Capture = function()
        local state = game.actionState
        return {
          level = state.level, quests = state.activeQuests,
          completedQuests = state.completedQuests,
          questObjectives = state.questObjectives,
          questReadyToTurnIn = state.questReadyToTurnIn,
          bags = state.bagItems,
          xpState = planner.QuestXPProjection.CreateState(
            state.level, xp, planner.QuestXPProjection.XPToNextLevel(state.level), 60),
        }
      end
      planner.WorldContext.CaptureTravel = function() return {} end
      local buildTravelModel = planner.TravelTimeModel.Build
      planner.TravelTimeModel.Build = function()
        if kind == "bagsUnlocated" then
          return buildTravelModel({
            mapWiseData = { nodes = {}, flights = {}, ships = {} },
            geometry = planner.WorldGeometry,
            movement = { { name = "Walk", speed = 7, cast = 0 } },
            playerFaction = "Alliance",
            flightPathProfile = { nodes = {} },
          })
        end
        return { travelTime = function() return 1 end, travelPath = function() return {} end,
          closestStopPointForState = function(stop) return stop.points[1] end }
      end
      planner.HearthstoneAvailability.IsReady = function() return false end
      local sourceCalls = 0
      planner.RouteSourceCache.Get = function()
        sourceCalls = sourceCalls + 1
        error("reconciled search must not recollect sources")
      end
      local calls, restartedTasks, restartedState = 0
      local raceInjected = false
      if kind == "validationRace" then
        local validate = planner.GoalPlanner.ValidateRoute
        planner.GoalPlanner.ValidateRoute = function(route, plan, state, origin, travel, options)
          local onWork = options.onWork
          options.onWork = function(...)
            if not raceInjected then
              raceInjected = true
              xp = 30
              planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
            end
            return onWork(...)
          end
          return validate(route, plan, state, origin, travel, options)
        end
      end
      local search = planner.GoalPlanner.SearchRouteWithExclusions
      planner.GoalPlanner.SearchRouteWithExclusions = function(tasks, plan, state, origin, travel, options)
        calls = calls + 1
        if calls == 1 then
          local visible = {}
          for _, task in ipairs(tasks) do
            local step = {}
            for key, value in pairs(task) do step[key] = value end
            step.point = task.points[1]
            visible[#visible + 1] = step
          end
          if kind == "objectiveOngoing" then visible[2], visible[3] = visible[3], visible[2] end
          if kind ~= "xpBeforeFirst" then
            options.onPartialSolution(visible, { status = "partial", partial = true })
          end
          coroutine.yield("Searching")
          if kind == "objectiveOngoing" then
            options.onSearchWork()
            local route = captured.read.Route()
            Harness.assertTrue(route.goalSearch.approximate,
              "the visible route must be revalidated while search continues")
            Harness.assertNil(route.goalSearch.validationPending)
            coroutine.yield("Searching")
          end
          if kind == "invalidCandidate" then
            return { visible[2], visible[1], visible[3] },
              { status = "optimalWithinCandidates", exact = true }
          end
          if kind == "locationChanged" then
            return visible, { status = "bestFound", exact = false }
          end
          if kind == "partialOnly" then
            return { visible[1] }, { status = "partial", partial = true }
          end
          if kind == "validationRace" then
            return { visible[1], visible[3], visible[2] },
              { status = "optimalWithinCandidates", exact = true }
          end
          if kind == "signals" or kind == "taxiSame" or kind == "taxiChanged"
            or kind == "objective" or kind == "objectiveOngoing" or kind == "xpThenObjective"
            or kind == "complete" or kind == "turnin" or kind == "turninDelayed"
            or kind == "bags" or kind == "bagsUnlocated" or kind == "xpThenBags"
            or kind == "bankTransfer" or kind == "bankTransferReverse"
            or kind == "xp" or kind == "xpBeforeFirst" or kind == "xpDuringSetup"
            or kind == "bankUnrelated" or kind == "bankRelevant"
            or kind == "bankRelevantConditional" or kind == "bookBankUnrelated" then
            return search(tasks, plan, state, origin, travel, options)
          end
          return nil, { cancelled = true }
        end
        restartedTasks, restartedState = tasks, state
        return search(tasks, plan, state, origin, travel, options)
      end
      local point = { c = 0, x = 1, y = 1 }
      local tasks = {
        { kind = "objective", questID = 272, questObjectiveIndex = 1,
          routeKey = "objective:272", objectiveCurrent = 0, objectiveCurrentKnown = true,
          objectiveRequired = 1, points = { point },
          itemSourceItemID = kind == "bankRelevant" and 777
            or (kind == "bags" or kind == "bagsUnlocated" or kind == "xpThenBags"
              or kind == "bagsLoss" or kind == "bankTransfer"
              or kind == "bankTransferReverse")
              and 100 or nil,
          objectiveItemID = kind == "bagsUnlocated" and 100 or nil,
          inventoryTracked = kind == "bagsUnlocated" },
        { kind = "turnin", questID = 271, routeKey = "quest-turnin:271",
          questXPBase = 0, futureTurnIn = not ready, points = { point } },
      }
      if not ready and kind ~= "unplanned" then
        tasks[#tasks + 1] = {
          kind = "objective", questID = 271, questObjectiveIndex = 1,
          routeKey = "objective:271", objectiveCurrent = 0, objectiveCurrentKnown = true,
          objectiveRequired = 2, points = { point },
        }
      end
      if kind == "bagsUnlocated" then
        tasks[#tasks + 1] = {
          kind = "objective", questID = 271, questObjectiveIndex = 2,
          routeKey = "objective:271:unlocated", objectiveCurrent = 0,
          objectiveCurrentKnown = true, objectiveRequired = 1,
          noLocation = true, points = { point },
        }
        game.actionState.questObjectives[271][2] =
          { current = 0, required = 1, complete = false }
      end
      if kind == "spellRelevant" or kind == "spellFailure" then
        tasks[#tasks + 1] = {
          kind = "classSkill", spellID = 12345,
          routeKey = "classSkill:12345", points = { point },
        }
      end
      local state = planner.RouteSourceCache.Clone(game.actionState)
      if kind == "bankTransfer" or kind == "bankTransferReverse" then
        state.bankItems = { [100] = 1 }
      end
      state.simulationReady = true
      state.captureAvailability = { completedQuests = true, bagItems = true }
      local xpState = planner.QuestXPProjection.CreateState(
        state.level, xp, planner.QuestXPProjection.XPToNextLevel(state.level), 60)
      state.xpState = xpState
      local filters = {}
      for _, tabID in ipairs({ "quests", "flight", "skills" }) do
        for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID) or {}) do
          filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
        end
      end
      local conditionalTasks = kind == "bankRelevantConditional" and {
        { kind = "objective", routeKey = "future-item", objectiveItemID = 777,
          points = { point } },
      } or {}
      if kind:find("^book") then
        conditionalTasks[#conditionalTasks + 1] = {
          kind = "bookPickup", routeKey = "future-book", bookItemID = 777,
          points = { point },
        }
      end
      local snapshot = planner.RoutePlannerInputSnapshot.Set({
        tasks = tasks, filters = filters,
        planningContext = {
          goalSearchEnabled = true, allTasksTarget = true,
          goalPlan = { goals = {} }, goalState = state, initialXPState = xpState,
          conditionalTasks = conditionalTasks, settings = settings, origin = { c = 0, x = 0, y = 0 },
        },
      })
      captured.windows.CreateWindow()
      captured.actions.BuildRoute(false, true, "Task Explorer", snapshot)
      local setupXPChanged = false
      for _ = 1, 200 do
        if calls == 1 then break end
        if not game:RunNextTimer() then break end
        if kind == "xpDuringSetup" and not setupXPChanged
          and captured.windows.frame.goalRouteBuild
          and captured.windows.frame.routeBuildPlannerInputs
          and not captured.windows.frame.goalSearchRevalidationReady then
          setupXPChanged = true
          xp = 20
          planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
        end
      end
      if kind == "xpDuringSetup" then
        Harness.assertTrue(setupXPChanged, "XP must change before search initialization")
      end
      Harness.assertEqual(1, calls)

      planner.HandleAddonEvent("BAG_UPDATE_DELAYED")
      planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
      planner.HandleAddonEvent("ZONE_CHANGED_NEW_AREA")
      Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
        "unchanged bags, XP and zone signals do not invalidate optimization")

      if kind == "signals" then
        planner.HandleAddonEvent("SPELLS_CHANGED")
        planner.HandleAddonEvent("HEARTHSTONE_BOUND")
        planner.HandleAddonEvent("PLAYER_LEVEL_UP", game.level)
        planner.HandleAddonEvent("PLAYER_ENTERING_WORLD")
        planner.HandleAddonEvent("TAXIMAP_OPENED", 1)
        planner.HandleAddonEvent("TAXI_NODE_STATUS_CHANGED", 456)
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
          "unconfirmed event signals must not stop a running search")
        Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
        Harness.assertTrue(captured.windows.frame.buildingRoute)
        captured.windows.frame.routeBuildPauseRequested = true
        Harness.assertTrue(game:RunNextTimer())
        Harness.assertTrue(captured.windows.frame.routeBuildPaused)
        while game:PendingTimerCount() > 0 do game:RunNextTimer() end
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
          "an unchanged deferred taxi capture must not stop the search")
        Harness.assertTrue(planner.RouteAnalysis.ResumeBuild())
        for _ = 1, 200 do
          if not captured.windows.frame.buildingRoute then break end
          if not game:RunNextTimer() then break end
        end
        Harness.assertEqual(1, calls, "the original search must finish without restarting")
        Harness.assertNil(planner.RouteStaleness.GetReason())
        Harness.assertNotNil(captured.read.Route()[1])
        return
      elseif kind == "taxiSame" or kind == "taxiChanged" then
        if kind == "taxiChanged" then taxiState = 1 end
        planner.HandleAddonEvent("TAXIMAP_OPENED", 1)
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
          "the taxi event alone must not invalidate search")
        captured.windows.frame.routeBuildPauseRequested = true
        Harness.assertTrue(game:RunNextTimer())
        Harness.assertTrue(captured.windows.frame.routeBuildPaused)
        while game:PendingTimerCount() > 0 do game:RunNextTimer() end
        if kind == "taxiChanged" then
          Harness.assertNotNil(planner.RoutePlannerInputSnapshot.staleReason,
            "a changed captured flight path must invalidate the old inputs")
          Harness.assertFalse(captured.windows.frame.buildingRoute,
            "a paused search must stop after confirmed flight data changes")
        else
          Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
          Harness.assertTrue(captured.windows.frame.buildingRoute)
          Harness.assertTrue(planner.RouteAnalysis.ResumeBuild())
          for _ = 1, 200 do
            if not captured.windows.frame.buildingRoute then break end
            if not game:RunNextTimer() then break end
          end
          Harness.assertEqual(1, calls, "unchanged captured flight data must preserve the search")
          Harness.assertNil(planner.RouteStaleness.GetReason())
        end
        return
      elseif kind == "bagsUnrelated" or kind == "bookBagUnrelated"
        or kind == "bookBagRelevant" then
        local itemID = kind == "bookBagUnrelated" and 778 or 777
        game:SetBagCount(itemID, 2)
        planner.HandleAddonEvent("BAG_UPDATE_DELAYED")
        if kind == "bookBagRelevant" then
          Harness.assertTrue(captured.windows.frame.goalSearchSnapshotChanged,
            "a loaded book change must invalidate the old search")
        else
          Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
            "an unrelated bag item must not stop a running search")
          Harness.assertEqual(2, planner.RoutePlannerInputSnapshot.Get()
            .planningContext.goalState.bagItems[itemID])
          Harness.assertEqual(planner.RoutePlannerInputSnapshot.Get(),
            captured.windows.frame.routeBuildPlannerInputs)
        end
        return
      elseif kind == "bankUnrelated" or kind == "bankRelevant"
        or kind == "bankRelevantConditional" or kind == "bookBankUnrelated"
        or kind == "bookBankRelevant" then
        game.bank[kind == "bookBankUnrelated" and 778 or 777] = 2
        planner.SaveBankSnapshot("Bank changed")
        if kind ~= "bookBankRelevant" then
          Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
            "bank items without a book dependency must not stop a running search")
          Harness.assertEqual(2, planner.RoutePlannerInputSnapshot.Get()
            .planningContext.goalState.bankItems[kind == "bookBankUnrelated" and 778 or 777])
          Harness.assertEqual(planner.RoutePlannerInputSnapshot.Get(),
            captured.windows.frame.routeBuildPlannerInputs)
          Harness.assertTrue(planner.RoutePlannerInputSnapshot.MatchesSettings(
            planner.RoutePlannerInputSnapshot.Get().planningContext, settings),
            "bank state is not a planner setting")
          for _ = 1, 200 do
            if not captured.windows.frame.buildingRoute then break end
            if not game:RunNextTimer() then break end
          end
          Harness.assertFalse(captured.windows.frame.buildingRoute)
          Harness.assertEqual(1, calls, "the original search must finish without restarting")
          Harness.assertNotNil(captured.read.Route()[1], "the route remains available")
          Harness.assertNil(planner.RouteStaleness.GetReason())
        else
          Harness.assertTrue(captured.windows.frame.goalSearchSnapshotChanged,
            "a bank item used by a loaded task must invalidate the old search")
        end
        return
      elseif kind == "spellRelevant" or kind == "spellFailure" then
        if kind == "spellFailure" then
          game.IsPlayerSpell = function() error("spell API unavailable") end
        else
          learnedSpell = true
        end
        planner.HandleAddonEvent("SPELLS_CHANGED")
        Harness.assertTrue(captured.windows.frame.goalSearchSnapshotChanged,
          "a learned planned spell or unreadable spell state must stop the old search")
        if kind == "spellFailure" then
          Harness.assertStringContains(planner.RoutePlannerInputSnapshot.staleReason,
            "Could not verify spell inputs")
        end
        return
      elseif kind == "questSpell" then
        local inputs = planner.RoutePlannerInputSnapshot.Get()
        inputs.planningContext.availableQuestProjection = {
          availability = { records = { [999] = { requiredSpell = 12345 } },
            excluded = { [999] = "required_spell" } },
        }
        planner.RouteActionIntegration.TrackSearchSpellInputs(captured.windows.frame, inputs)
        learnedSpell = true
        planner.HandleAddonEvent("SPELLS_CHANGED")
        Harness.assertTrue(captured.windows.frame.goalSearchSnapshotChanged,
          "learning a spell needed by an excluded quest changes planner inputs")
        return
      elseif kind == "movementRelevant" or kind == "currentMount" then
        movementChanged = true
        planner.HandleAddonEvent("SPELLS_CHANGED")
        Harness.assertEqual(kind == "movementRelevant",
          captured.windows.frame.goalSearchSnapshotChanged == true,
          "only persistent movement options change search inputs")
        return
      elseif kind == "worldQuest" then
        game.actionState.questObjectives[271][1].current = 1
        planner.HandleAddonEvent("PLAYER_ENTERING_WORLD")
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
          "planned partial quest progress on world entry should be reconciled")
        Harness.assertEqual(1, planner.RoutePlannerInputSnapshot.Get()
          .planningContext.goalState.questObjectives[271][1].current)
        Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
        return
      elseif kind == "worldLevel" or kind == "worldQuestFailure" then
        if kind == "worldLevel" then
          game.level = game.level + 1
        else
          game.C_QuestLog.GetNumQuestLogEntries = function() error("unavailable") end
        end
        planner.HandleAddonEvent("PLAYER_ENTERING_WORLD")
        Harness.assertTrue(captured.windows.frame.goalSearchSnapshotChanged,
          "world entry must detect a changed level or an unreadable quest log")
        Harness.assertNotNil(planner.RoutePlannerInputSnapshot.staleReason)
        return
      elseif kind == "bindChanged" then
        planner.WorldContext.Player = function() return { c = 0, x = 20, y = 0 } end
        planner.HandleAddonEvent("HEARTHSTONE_BOUND")
        Harness.assertTrue(captured.windows.frame.goalSearchSnapshotChanged,
          "a changed hearthstone destination invalidates the old search")
        return
      elseif kind == "objective" or kind == "objectiveOngoing" then
        game:CompleteQuestObjective(271, 1, 2, 1)
        xp = 5
        planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
      elseif kind == "xpThenObjective" then
        xp = 5
        planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
        game:CompleteQuestObjective(271, 1, 2, 1)
      elseif kind == "unplanned" then
        game:CompleteQuestObjective(271, 1, 2, 1)
      elseif kind == "complete" then
        game:CompleteQuestObjective(271, 1, 2, 2)
      elseif kind == "turnin" then
        game:TurnInQuest(271)
      elseif kind == "turninDelayed" or kind == "turninMixed" or kind == "decrease" then
        if kind ~= "decrease" then planner.HandleAddonEvent("QUEST_TURNED_IN", 271) end
        game.actionState.questObjectives[271][1].current = 0
        game.actionState.questObjectives[271][1].complete = false
        if kind == "turninMixed" then
          game.actionState.questObjectives[272][1].current = 1
          game.actionState.questObjectives[272][1].complete = true
        end
        planner.HandleAddonEvent("QUEST_LOG_UPDATE")
        if kind ~= "turninDelayed" then
          Harness.assertFalse(captured.windows.frame.buildingRoute,
            "unrelated or unconfirmed progress must not continue the old search")
          return
        end
        Harness.assertTrue(captured.windows.frame.buildingRoute,
          "an intermediate objective update must not stop the search before turn-in confirmation")
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged)
        Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason,
          "the pending turn-in must not be reported as an unplanned objective")
        Harness.assertTrue(captured.read.Route().goalSearch.validationPending,
          "the displayed route must await validation while the objective changes")
        game:TurnInQuest(271)
      elseif kind == "bags" or kind == "bagsUnlocated" then
        if kind == "bagsUnlocated" then
          for _, step in ipairs(captured.read.Route()) do
            if step.noLocation then step.point = nil end
          end
        end
        game:SetBagCount(100, 1)
        if kind == "bagsUnlocated" then
          Harness.assertTrue(planner.RouteActionIntegration.ReconcileBagItemObjectives(
            "BAG_UPDATE_DELAYED"))
        end
        planner.HandleAddonEvent("BAG_UPDATE_DELAYED")
      elseif kind == "xpThenBags" then
        xp = 5
        planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
        game:SetBagCount(100, 1)
        planner.HandleAddonEvent("BAG_UPDATE_DELAYED")
      elseif kind == "bagsLoss" then
        game:SetBagCount(100, 1)
        planner.HandleAddonEvent("BAG_UPDATE_DELAYED")
      elseif kind == "bankTransfer" or kind == "bankTransferReverse" then
        local function bagUpdate()
          game:SetBagCount(100, 1)
          planner.HandleAddonEvent("BAG_UPDATE_DELAYED")
        end
        local function bankUpdate()
          game.bank[100] = nil
          planner.SaveBankSnapshot("Bank transfer")
        end
        if kind == "bankTransfer" then bagUpdate(); bankUpdate()
        else bankUpdate(); bagUpdate() end
      elseif kind == "xp" or kind == "xpBeforeFirst" or kind == "invalidCandidate"
        or kind == "cancelAfterXP" or kind == "validationRace" or kind == "locationChanged"
        or kind == "partialOnly" then
        xp = 10
        planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
        xp = 20
        planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
        if kind == "locationChanged" then
          local inputs = planner.RoutePlannerInputSnapshot
          local updated = planner.RouteSourceCache.CloneRoute(inputs.Get())
          updated.tasks[1].points = { { c = 0, x = 10, y = 0 } }
          captured.windows.frame.goalSearchLiveInputs = inputs.Set(updated, true)
        end
        if kind == "cancelAfterXP" then
          captured.windows.frame.goalSearchUserCancelled = true
          captured.windows.frame.goalSearchCancelRequested = true
        end
      elseif kind == "xpLoss" then
        xp = 1
        planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
      elseif kind == "captureFailure" then
        game.GetBagItemCounts = function() error("test bag capture unavailable") end
        planner.HandleAddonEvent("BAG_UPDATE_DELAYED")
      end
      if kind == "unplanned" or kind == "captureFailure" then
        Harness.assertEqual(1, calls, "unsafe changes must not restart from incomplete inputs")
        if kind == "captureFailure" then
          Harness.assertStringContains(planner.RoutePlannerInputSnapshot.staleReason,
            "test bag capture unavailable")
        else
          Harness.assertNotNil(planner.RoutePlannerInputSnapshot.staleReason,
            "unplanned progress requires reevaluation")
        end
        return
      end
      if kind == "objective" or kind == "objectiveOngoing" then
        local current
        for _, task in ipairs(captured.read.Route()) do
          if task.routeKey == "objective:271" then current = task end
        end
        Harness.assertEqual(1, Harness.assertNotNil(current).objectiveCurrent,
          "the visible route reflects objective progress immediately")
      elseif kind == "complete" or kind == "turnin" then
        for _, task in ipairs(captured.read.Route()) do
          Harness.assertFalse(kind == "complete" and task.routeKey == "objective:271"
            or kind == "turnin" and task.questID == 271,
            "completed route tasks disappear immediately")
        end
      end
      Harness.assertNil(planner.RouteStaleness.GetReason(),
        kind .. ": reconciled progress does not mark the retained route outdated\n"
          .. table.concat(settings.routeBuildLog or {}, "\n"))
      if kind == "objective" or kind == "objectiveOngoing" or kind == "xpThenObjective"
        or kind == "complete" or kind == "turnin" then
        local outcome = planner.RouteOrdering.SearchOutcome(captured.read.Route(),
          captured.windows.frame.buildingRoute, captured.windows.frame.goalSearchHasIncumbent)
        Harness.assertNil(outcome.label:find("Outdated", 1, true))
      end
      if kind == "objective" or kind == "objectiveOngoing" or kind == "xpThenObjective"
        or kind == "complete" or kind == "turnin" or kind == "turninDelayed"
        or kind == "bags" or kind == "bagsUnlocated" or kind == "xpThenBags"
        or kind == "bankTransfer" or kind == "bankTransferReverse"
        or kind == "xp" or kind == "xpBeforeFirst" or kind == "xpDuringSetup"
        or kind == "cancelAfterXP" then
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
          "partial progress must not stop the active search")
        for _ = 1, 200 do
          if not captured.windows.frame.buildingRoute then break end
          if not game:RunNextTimer() then break end
        end
        Harness.assertFalse(captured.windows.frame.buildingRoute,
          table.concat(settings.routeBuildLog or {}, "\n"))
        Harness.assertEqual(1, calls, "the optimizer must continue its original search")
        Harness.assertEqual(0, sourceCalls)
        Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
        local route = captured.read.Route()
        if kind == "cancelAfterXP" then
          Harness.assertEqual("stale", route.goalSearch.status,
            "an invalid candidate must not replace the retained route")
          Harness.assertStringContains(captured.windows.frame.status:GetText(),
            kind == "cancelAfterXP" and "before the displayed route could be validated"
              or "could not be validated")
          Harness.assertStringContains(
            planner.RouteOrdering.SearchOutcome(route, false, false).label, "Outdated")
          return
        end
        Harness.assertTrue(route.goalSearch.approximate,
          table.concat(settings.routeBuildLog or {}, "\n"))
        Harness.assertFalse(route.goalSearch.exact)
        Harness.assertNil(route.goalSearch.partial,
          "the revalidated route must complete the selected tasks")
        Harness.assertStringContains(
          planner.RouteOrdering.SearchOutcome(route, false, false).label, "approximate")
        if kind == "objective" or kind == "objectiveOngoing" or kind == "xpThenObjective" then
          local found
          for _, task in ipairs(route) do
            if task.routeKey == "objective:271" then found = task end
          end
          Harness.assertEqual(1, Harness.assertNotNil(found).objectiveCurrent)
        elseif kind == "complete" or kind == "turnin" or kind == "turninDelayed" then
          local turnInFound = false
          for _, task in ipairs(route) do
            Harness.assertFalse(task.routeKey == "objective:271",
              "the old search must not restore a completed objective")
            if task.routeKey == "quest-turnin:271" then turnInFound = true end
          end
          Harness.assertEqual(kind == "complete", turnInFound,
            "only an unturned-in quest retains its turn-in")
        elseif kind == "bags" or kind == "bagsUnlocated" or kind == "xpThenBags"
          or kind == "bankTransfer" or kind == "bankTransferReverse" then
          Harness.assertEqual(1, planner.RoutePlannerInputSnapshot.Get()
            .planningContext.goalState.bagItems[100])
          if kind == "bankTransfer" or kind == "bankTransferReverse" then
            Harness.assertNil(planner.RoutePlannerInputSnapshot.Get()
              .planningContext.goalState.bankItems[100])
          end
          if kind == "xpThenBags" then
            Harness.assertEqual(5, planner.RoutePlannerInputSnapshot.Get()
              .planningContext.goalState.xpState.xp)
          end
        elseif kind == "xp" or kind == "xpBeforeFirst" or kind == "xpDuringSetup" then
          Harness.assertEqual(20, planner.RoutePlannerInputSnapshot.Get()
            .planningContext.goalState.xpState.xp)
        end
        return
      end
      for _ = 1, 200 do
        if calls >= 2 and not captured.windows.frame.buildingRoute then break end
        if not game:RunNextTimer() then break end
      end
      Harness.assertEqual(2, calls, table.concat(settings.routeBuildLog or {}, "\n"))
      Harness.assertEqual(0, sourceCalls)
      Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
      if kind == "invalidCandidate" or kind == "validationRace"
        or kind == "locationChanged" or kind == "partialOnly" then
        if kind == "validationRace" then
          Harness.assertTrue(raceInjected, "progress must arrive during replay")
        end
        Harness.assertNotNil(captured.read.Route()[1], "the restarted search produces a route")
        if kind == "partialOnly" then
          Harness.assertNil(captured.read.Route().goalSearch.partial,
            "the follow-up search extends the partial route")
        end
        if kind == "locationChanged" then
          local found
          for _, task in ipairs(captured.read.Route()) do
            if task.routeKey == "objective:272" then found = task end
          end
          Harness.assertEqual(10, Harness.assertNotNil(found).point.x,
            "a stale selected location must not be published")
        end
      elseif kind == "xpLoss" then
        Harness.assertEqual(1, restartedState.xpState.xp)
      elseif kind == "bagsLoss" then
        Harness.assertEqual(1, restartedState.bagItems[100])
      end
    end
    for _, kind in ipairs({
      "objective", "objectiveOngoing", "xpThenObjective", "complete", "turnin", "turninDelayed",
      "turninMixed", "decrease", "bags", "bagsUnlocated", "xpThenBags", "bagsLoss",
      "bankTransfer", "bankTransferReverse",
      "xp", "xpLoss", "xpBeforeFirst", "xpDuringSetup",
      "invalidCandidate", "cancelAfterXP", "validationRace", "locationChanged", "partialOnly",
      "unplanned", "captureFailure",
      "signals", "taxiSame", "taxiChanged", "bagsUnrelated", "bankUnrelated", "bankRelevant",
      "bankRelevantConditional", "spellRelevant", "spellFailure", "bindChanged",
      "bookBagUnrelated", "bookBagRelevant",
      "bookBankUnrelated", "bookBankRelevant", "questSpell", "movementRelevant",
      "currentMount", "worldQuest", "worldLevel", "worldQuestFailure",
    }) do
      runCase(kind)
    end
  end)

  Harness.test("XP gains during Target Goals loading retain the load and update its snapshot", function()
    local function runCase(levelUp)
      local game = fixtures.FakeWoWClient.new()
      installFakeUI(game)
      local planner = loadPlanner(game)
      planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
      local xp = 0
      game.UnitXP = function() return xp end
      game.UnitXPMax = function() return planner.QuestXPProjection.XPToNextLevel(game.level) end
      game.GetMaxPlayerLevel = function() return 60 end
      local initialXP = planner.QuestXPProjection.FromClient(game)
      local snapshot = {
        tasks = {},
        planningContext = {
          goalPlan = { goals = {} },
          goalState = { level = game.level, xpState = initialXP },
          initialXPState = initialXP,
        },
      }
      planner.RouteAnalysis.BuildPlannerInputSnapshot = function()
        local cancelled = coroutine.yield("loading")
        if cancelled then return nil, "load cancelled" end
        return planner.RoutePlannerInputSnapshot.Set(snapshot, false)
      end
      local finished, result, failure
      local started = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot(nil,
        function(value, reason) finished, result, failure = true, value, reason end)
      Harness.assertTrue(started)
      Harness.assertTrue(game:RunNextTimer())
      if levelUp then game.level = game.level + 1 else xp = 20 end
      planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
      for _ = 1, 10 do
        if finished or not game:RunNextTimer() then break end
      end
      Harness.assertTrue(finished)
      if levelUp then
        Harness.assertNil(result, "a level change must cancel the old planning window")
        Harness.assertEqual("load cancelled", failure)
      else
        Harness.assertNotNil(result, failure)
        Harness.assertEqual(20, result.planningContext.initialXPState.xp)
        Harness.assertEqual(20, result.planningContext.goalState.xpState.xp)
        Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
      end
    end
    runCase(false)
    runCase(true)
  end)

  Harness.test("quest acceptance before planner inputs are ready is not called unplanned", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { windows = windows, read = read }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    local diagnostics = {}
    planner.LogDiagnostic = function(topic, message)
      diagnostics[#diagnostics + 1] = tostring(topic) .. ": " .. tostring(message)
    end
    captured.windows.CreateWindow()
    captured.windows.frame.buildingRoute = true
    captured.windows.frame.goalRouteBuild = true
    game:AcceptQuest(271, { title = "Accepted while loading" })
    planner.HandleAddonEvent("QUEST_ACCEPTED", 271)
    Harness.assertNil(table.concat(diagnostics, "\n"):find(
      "WARNING: QUEST_ACCEPTED revealed unplanned task", 1, true))
    Harness.assertStringContains(captured.windows.frame.status:GetText(),
      "planned coverage is not yet known")
  end)

  Harness.test("quest blacklist removes planned tasks in place without a rebuild", function()
    loadAddonChunk("RouteActionConfirmation.lua", ToDo)
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({})
    local inputs = ToDo.RoutePlannerInputSnapshot
    inputs.Set({ tasks = {
      { kind = "availableQuest", questID = 123, routeKey = "accept-123" },
      { kind = "objective", questID = 123, plannedForAvailableQuestID = 123 },
      { kind = "objective", questID = 777, requiredStopKeys = { "accept-123" } },
      { kind = "objective", questID = 456 },
    } }, false)
    ToDo.RouteSourceCache.pending = {}
    local originalBuild = ToDo.RouteAnalysis.BuildRoute
    local originalBuildState = ToDo.RouteAnalysis.GetBuildState
    local rebuilds = 0
    ToDo.RouteAnalysis.BuildRoute = function() rebuilds = rebuilds + 1 end
    -- A running build keeps going; the blacklist strips tasks in place.
    ToDo.RouteAnalysis.GetBuildState = function() return { active = true } end

    local ok, failure = pcall(function()
      local added, reason = ToDo.AvailableQuest.AddBlacklist(123, "Ignored quest")
      Harness.assertTrue(added, reason)
      Harness.assertEqual("Ignored quest", settings.availableQuestBlacklist[123])
      Harness.assertTrue(ToDo.AvailableQuest.IsBlacklisted(123))
      Harness.assertEqual(0, rebuilds)
      Harness.assertNil(inputs.staleReason,
        "in-place removal keeps the remaining planner inputs current")
      local remaining = inputs.Get().tasks
      Harness.assertEqual(1, #remaining,
        "the quest and tasks gated on its pickup leave the plan")
      Harness.assertEqual(456, remaining[1].questID)
      Harness.assertTrue(ToDo.RouteSourceCache.pending.questObjectives)
      Harness.assertTrue(ToDo.RouteSourceCache.pending.pvpQuests)
      Harness.assertTrue(ToDo.RouteSourceCache.pending.availableQuests)
      local handled, _, summary = ToDo.RouteActionIntegration.ReconcileQuest(
        "QUEST_ACCEPTED", 123, {
          addedQuestIDs = { [123] = true }, objectives = {}, quests = {},
        })
      Harness.assertFalse(handled)
      Harness.assertEqual(0, #summary.tasks)

      Harness.assertTrue(ToDo.AvailableQuest.RemoveBlacklist(123))
      Harness.assertFalse(ToDo.AvailableQuest.IsBlacklisted(123))
      Harness.assertNil(settings.availableQuestBlacklist[123])
      Harness.assertStringContains(inputs.staleReason, "blacklist",
        "a restored quest needs planning again")
    end)
    ToDo.RouteAnalysis.BuildRoute = originalBuild
    ToDo.RouteAnalysis.GetBuildState = originalBuildState
    Harness.assertTrue(ok, tostring(failure))
    inputs.Invalidate("test cleanup")
    ToDo.RouteSourceCache.pending = {}
    ToDo.RouteStaleness.Clear()
  end)

  Harness.test("accepted-quest reconciliation waits for Questie initialization", function()
    loadAddonChunk("RouteActionConfirmation.lua", ToDo)
    ToDo.RouteAnalysis.InitializeSavedVariables({})
    local oldQuestie = ToDo.Ports.Get("questie")
    local imports = 0
    local fakeQuestie = {
      API = { isReady = false },
      ImportModule = function()
        imports = imports + 1
        error("Questie database is not initialized")
      end,
    }
    ToDo.Ports.Set("questie", fakeQuestie)
    local diff = { addedQuestIDs = { [49] = true }, objectives = {}, quests = {} }
    local ok, failure = pcall(function()
      local handled, _, summary = ToDo.RouteActionIntegration.ReconcileQuest(
        "QUEST_LOG_UPDATE", nil, diff)
      Harness.assertFalse(handled)
      Harness.assertEqual(0, #summary.tasks)
      Harness.assertEqual(0, imports, "Questie modules must not be read before it is ready")
      fakeQuestie.API.isReady = true
      local readyHandled = ToDo.RouteActionIntegration.ReconcileQuest(
        "QUEST_LOG_UPDATE", nil, diff)
      Harness.assertTrue(readyHandled, "a ready Questie surfaces the accepted quest")
    end)
    ToDo.Ports.Set("questie", oldQuestie)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("route copies isolate step progress but share source locations", function()
    local spawn = { c = 0, x = 1, y = 2 }
    local route = { {
      objectiveCurrent = 1,
      details = { "Kill wolves" },
      points = { spawn },
      routeCandidates = { { point = spawn, weight = 1 } },
    }, hearthstoneAvailable = true }
    local copy = ToDo.RouteSourceCache.CloneRoute(route)
    copy[1].objectiveCurrent = 5
    copy[1].details[1] = "changed"
    Harness.assertEqual(1, route[1].objectiveCurrent)
    Harness.assertEqual("Kill wolves", route[1].details[1])
    Harness.assertTrue(copy.hearthstoneAvailable)
    Harness.assertTrue(copy[1].points == route[1].points,
      "static spawn lists are not deep-copied per publication")
    Harness.assertTrue(copy[1].routeCandidates == route[1].routeCandidates)
  end)

  Harness.test("shared route inputs keep enabled tasks and report missing source data", function()
    local library = {}
    for _, file in ipairs({ "QuestObjectiveRules.lua", "QuestStopCollector.lua", "RouteInputs.lua" }) do
      loadAddonChunk(file, library)
    end
    local pickup = { kind = "availableQuest", questID = 33 }
    local objective = { kind = "objective", questID = 33, futureQuestStage = true }
    local result, reason = library.RouteInputs.Collect({
      {
        id = "questObjectives", enabled = true,
        collect = function() return { { kind = "turnin" } }, 0 end,
        filter = function() return "turnIns" end,
      }, {
        id = "availableQuests", enabled = true,
        collect = function()
          local rows = library.RouteInputs.UnmappedQuestStarters({
            { questID = 34, questTitle = "Missing starter", status = "NO_USABLE_COORDINATES",
              sources = { "direct NPC #123" }, reasons = { "direct NPC #123: no coordinates" } },
            { questID = 35, status = "STARTER_CATEGORIES_FILTERED" },
            { questID = 36, status = "PARTIAL_STARTER_DATA" },
            { questID = 37, status = "NO_STARTER_RECORDS" },
            { questID = 38, status = "NO_STARTER_COORDINATES" },
          })
          return { pickup }, 0, "Book-giver status was unavailable", rows
        end,
      }, {
        id = "classSkills", title = "Class skills", enabled = true,
        warningLabel = "Class-skill source",
        collect = function() return {}, 1, "Trainer lookup unavailable" end,
      },
    }, function(_, _, collect) return collect() end, function(id) return id ~= "turnIns" end,
    function(pickups)
      Harness.assertEqual(pickup, pickups[1])
      return { pickup, objective }, 0, "One chain starter was unmapped"
    end)
    Harness.assertNotNil(result, reason)
    Harness.assertEqual(2, #result.stops)
    Harness.assertEqual(pickup, result.stops[1])
    Harness.assertEqual(objective, result.stops[2])
    Harness.assertEqual(1, result.missing)
    Harness.assertEqual(2, #result.unmapped)
    Harness.assertEqual(34, result.unmapped[1].task.questID)
    Harness.assertEqual("direct NPC #123: no coordinates", result.unmapped[1].diagnostics.reasons[1])
    Harness.assertEqual("Trainer lookup unavailable", result.unmapped[2].reason)
    Harness.assertEqual("Book-giver status was unavailable One chain starter was unmapped",
      result.warnings.availableQuests)
  end)

  Harness.test("dungeon metadata survives task filters for interior turn-ins and pickups", function()
    local library = {}
    for _, file in ipairs({ "QuestObjectiveRules.lua", "QuestStopCollector.lua",
        "RouteInputs.lua", "DungeonTravel.lua" }) do loadAddonChunk(file, library) end
    local entry = { kind = "dungeonEntry", routeKey = "entry",
      point = { c = 0, x = 10, y = 0 } }
    local turnin = { kind = "turnin", questID = 1, requiredStopKeys = { "entry" } }
    local pickup = { kind = "availableQuest", questID = 2,
      requiredStopKeys = { "future-entry" } }
    local futureEntry = { kind = "dungeonEntry", routeKey = "future-entry",
      point = { c = 0, x = 20, y = 0 } }
    local result, reason = library.RouteInputs.Collect({
      { id = "questObjectives", enabled = true,
        collect = function() return { entry, turnin }, 0 end,
        filter = function(stop)
          return stop.kind == "dungeonEntry" and "quests" or "turnIns"
        end },
      { id = "availableQuests", enabled = true,
        collect = function() return { pickup }, 0 end },
    }, function(_, _, collect) return collect() end,
      function(id) return id == "turnIns" or id == "availableQuests" end,
      function() return { pickup, futureEntry } end)
    Harness.assertNotNil(result, reason)
    local prepared, preparationError = library.DungeonTravel.Prepare(result.stops)
    Harness.assertNotNil(prepared, preparationError)
    Harness.assertEqual(2, #prepared)
    Harness.assertEqual("entry", prepared[1].dungeonRegionKey)
    Harness.assertEqual("future-entry", prepared[2].dungeonRegionKey)
  end)

  Harness.test("source filters exclude cached tasks and matching unmapped tasks", function()
    local library = {}
    for _, file in ipairs({ "QuestObjectiveRules.lua", "QuestStopCollector.lua", "RouteInputs.lua" }) do
      loadAddonChunk(file, library)
    end
    local ignored = { kind = "availableQuest", questID = 33 }
    local retained = { kind = "availableQuest", questID = 44 }
    local stage = { kind = "objective", questID = 44, futureQuestStage = true }
    local unmapped = library.RouteInputs.UnmappedQuestStarters({
      { questID = 33, status = "NO_USABLE_COORDINATES" },
      { questID = 44, status = "NO_USABLE_COORDINATES" },
    })
    local result, reason = library.RouteInputs.Collect({
      {
        id = "availableQuests",
        enabled = true,
        filterUnmapped = true,
        collect = function() return { ignored, retained }, 0, nil, unmapped end,
        filter = function(task)
          if task.questID == 33 then return nil end
          return "availableQuests"
        end,
      },
    }, function(_, _, collect) return collect() end, function() return true end,
    function(pickups)
      Harness.assertEqual(1, #pickups)
      Harness.assertEqual(retained, pickups[1])
      return { retained, stage }
    end)

    Harness.assertNotNil(result, reason)
    Harness.assertEqual(2, #result.stops)
    Harness.assertEqual(retained, result.stops[1])
    Harness.assertEqual(stage, result.stops[2])
    Harness.assertEqual(1, #result.unmapped)
    Harness.assertEqual(44, result.unmapped[1].task.questID)
  end)

  Harness.test("shared route inputs filter future stages by their task source", function()
    local library = {}
    for _, file in ipairs({ "QuestObjectiveRules.lua", "QuestStopCollector.lua", "RouteInputs.lua" }) do
      loadAddonChunk(file, library)
    end
    local pickup = { kind = "availableQuest", questID = 33 }
    local futureObjective = {
      kind = "objective", questID = 33, futureQuestStage = true,
    }
    local futureTurnIn = {
      kind = "turnin", questID = 33, futureQuestStage = true, futureTurnIn = true,
    }
    local chainPickup = {
      kind = "availableQuest", questID = 34, futureQuestStage = true,
    }
    local enabled = {
      availableQuests = true,
      quests = false,
      turnIns = true,
    }
    local result, reason = library.RouteInputs.Collect({
      {
        id = "availableQuests", enabled = true,
        collect = function() return { pickup }, 0 end,
      },
    }, function(_, _, collect) return collect() end,
    function(id) return enabled[id] == true end,
    function()
      return { pickup, futureObjective, futureTurnIn, chainPickup }, 0
    end)

    Harness.assertNotNil(result, reason)
    Harness.assertEqual(2, #result.stops)
    Harness.assertEqual(pickup, result.stops[1])
    Harness.assertEqual(chainPickup, result.stops[2])

    enabled.quests = false
    enabled.availableQuests = false
    local filteredPickups, filteredReason = library.RouteInputs.Collect({
      {
        id = "availableQuests", enabled = true,
        collect = function() return { pickup }, 0 end,
      },
    }, function(_, _, collect) return collect() end,
    function(id) return enabled[id] == true end,
    function()
      return { pickup, futureObjective, futureTurnIn, chainPickup }, 0
    end)
    Harness.assertNotNil(filteredPickups, filteredReason)
    Harness.assertEqual(0, #filteredPickups.stops)
  end)

  Harness.test("route inputs drop pickups replaced by hand-in-only turn-ins", function()
    local library = {}
    for _, file in ipairs({ "QuestObjectiveRules.lua", "QuestStopCollector.lua", "RouteInputs.lua" }) do
      loadAddonChunk(file, library)
    end
    local requirement = { { objectiveID = 1, itemID = 9001, required = 1 } }
    local book = { kind = "availableQuest", questID = 33, routeKey = "quest-accept:33",
      bookHandIn = true, handInAtStarter = true }
    local ordinary = { kind = "availableQuest", questID = 44, routeKey = "quest-accept:44" }
    local collect = { kind = "objective", questID = 33, routeKey = "collect:33",
      futureQuestStage = true, preQuestCollectible = true }
    local turnIn = { kind = "turnin", questID = 33, routeKey = "quest-turnin:33",
      futureQuestStage = true, futureUntilAccepted = true,
      requiredStopKeys = { "collect:33", "quest-accept:33" } }
    local result, reason = library.RouteInputs.Collect({
      { id = "availableQuests", enabled = true,
        collect = function() return { book, ordinary }, 0 end },
    }, function(_, _, collect) return collect() end, function() return true end,
    function(pickups)
      local merged = library.QuestStopCollector.PrepareSameGiverQuests(
        pickups, { collect, turnIn }, {}, { [33] = requirement }, {})
      local combined = {}
      for _, stop in ipairs(pickups) do
        if not merged[stop] then combined[#combined + 1] = stop end
      end
      combined[#combined + 1] = collect
      combined[#combined + 1] = turnIn
      return combined, 0
    end)
    Harness.assertNotNil(result, reason)
    local keys = {}
    for _, stop in ipairs(result.stops) do keys[#keys + 1] = stop.routeKey end
    Harness.assertEqual("quest-accept:44,collect:33,quest-turnin:33", table.concat(keys, ","))
    Harness.assertTrue(turnIn.handInOnly)
  end)

  Harness.test("removing route tasks keeps order and reports the gaps to remap", function()
    local library = {}
    loadAddonChunk("RouteActionConfirmation.lua", library)
    local steps = {
      { name = "a" },
      { name = "pickup", questID = 9, routeKey = "pickup-9" },
      { name = "gated", requiredStopKeys = { "pickup-9" }, routeKey = "gated" },
      { name = "b" },
      { name = "after-gated", requiredStopKeys = { "gated" } },
      { name = "c" },
      { name = "d", questID = 9 },
    }
    local nextSteps, removed, gaps = library.RouteActionConfirmation.RemoveRouteTasks(
      steps, function(step) return step.questID == 9 end)
    local names = {}
    for _, step in ipairs(nextSteps) do names[#names + 1] = step.name end
    Harness.assertEqual("a,b,c", table.concat(names, ","))
    Harness.assertEqual(4, #removed)
    Harness.assertEqual(2, #gaps, "a trailing removal has no following leg")
    Harness.assertEqual(2, gaps[1])
    Harness.assertEqual(3, gaps[2])
    local unchanged, none = library.RouteActionConfirmation.RemoveRouteTasks(
      steps, function() return false end)
    Harness.assertEqual(steps, unchanged)
    Harness.assertEqual(0, #none)

    local dungeonSteps = {
      { name = "entry", kind = "dungeonEntry", questID = 9, routeKey = "entry-dm" },
      { name = "boss", questID = 9, requiredStopKeys = { "entry-dm" } },
      { name = "shared-entry", kind = "dungeonEntry", questID = 9, routeKey = "entry-sfk" },
      { name = "sfk-9", questID = 9, requiredStopKeys = { "entry-sfk" } },
      { name = "sfk-10", questID = 10, requiredStopKeys = { "entry-sfk" } },
    }
    local kept = library.RouteActionConfirmation.RemoveRouteTasks(dungeonSteps,
      function(step) return step.kind ~= "dungeonEntry" and step.questID == 9 end)
    names = {}
    for _, step in ipairs(kept) do names[#names + 1] = step.name end
    Harness.assertEqual("shared-entry,sfk-10", table.concat(names, ","),
      "an entrance only removed objectives needed is removed too")
  end)

  Harness.test("a running quest timer pins that quest's steps and prerequisites first", function()
    local library = {}
    loadAddonChunk("RouteActionConfirmation.lua", library)
    local steps = {
      { name = "a", questID = 1 },
      { name = "entry", kind = "dungeonEntry", routeKey = "entry-rfc" },
      { name = "b", questID = 2 },
      { name = "timed-objective", questID = 3364, routeKey = "objective:3364",
        requiredStopKeys = { "entry-rfc" } },
      { name = "c", questID = 4 },
      { name = "timed-turnin", questID = 3364, requiredStopKeys = { "objective:3364" } },
    }
    steps.recommendedAbandons = {}
    local pinned, changed = library.RouteActionConfirmation.PinQuestSteps(steps,
      { [3364] = 120 })
    Harness.assertTrue(changed)
    local names = {}
    for _, step in ipairs(pinned) do names[#names + 1] = step.name end
    Harness.assertEqual("entry,timed-objective,timed-turnin,a,b,c", table.concat(names, ","))
    Harness.assertEqual(steps.recommendedAbandons, pinned.recommendedAbandons)

    local same, unchanged = library.RouteActionConfirmation.PinQuestSteps(pinned,
      { [3364] = 100 })
    Harness.assertEqual(pinned, same)
    Harness.assertFalse(unchanged)
  end)

  Harness.test("timed quest pinning preserves dungeon transition boundaries", function()
    local library = {}
    loadAddonChunk("RouteActionConfirmation.lua", library)
    local steps = {
      { name = "entry", kind = "dungeonEntry", routeKey = "entry" },
      { name = "other", questID = 1, requiredStopKeys = { "entry" } },
      { name = "timed-inside", questID = 3364, requiredStopKeys = { "entry" } },
      { name = "exit", kind = "dungeonExit", dungeonEntryKey = "entry" },
      { name = "timed-outside", questID = 3364 },
    }
    local pinned, changed = library.RouteActionConfirmation.PinQuestSteps(steps, { [3364] = 100 })
    Harness.assertTrue(changed)
    local names = {}
    for _, step in ipairs(pinned) do names[#names + 1] = step.name end
    Harness.assertEqual("entry,timed-inside,other,exit,timed-outside", table.concat(names, ","))
  end)

  Harness.test("turning in a quest keeps shared dungeon travel steps", function()
    local library = {}
    loadAddonChunk("RouteActionConfirmation.lua", library)
    local steps = {
      { kind = "dungeonEntry", routeKey = "entry", questID = 1 },
      { kind = "turnin", routeKey = "turnin:1", questID = 1 },
      { kind = "objective", routeKey = "objective:2", questID = 2,
        requiredStopKeys = { "entry" } },
      { kind = "dungeonExit", routeKey = "exit", dungeonEntryKey = "entry",
        requiredStopKeys = { "entry" } },
    }
    local remaining, _, applied = library.RouteActionConfirmation.ApplyToRoute(
      steps, 2, { status = "confirmed", expected = { type = "turnInQuest", questID = 1 } })
    Harness.assertTrue(applied)
    Harness.assertEqual(3, #remaining)
    Harness.assertEqual("entry", remaining[1].routeKey)
    Harness.assertEqual("objective:2", remaining[2].routeKey)
    Harness.assertEqual("exit", remaining[3].routeKey)
  end)

  Harness.test("a failed timed quest leaves the route and is recommended for abandoning", function()
    local game = fixtures.FakeWoWClient.new({ quests = { [3364] = true, [5] = true } })
    game.failedQuests[3364] = true
    local abandons = ToDo.QuestRoute.FailedQuestAbandons(game)
    Harness.assertEqual(1, #abandons)
    Harness.assertEqual(3364, abandons[1].questID)
    Harness.assertStringContains(abandons[1].reason, "failed")

    local rows = ToDo.QuestRoute.ReadQuestLogRows(game)
    local objectives, turnIns, stats = ToDo.QuestSelection.Select(rows,
      { includeDisabledSources = true })
    local selected = table.concat(objectives, ",") .. "|" .. table.concat(turnIns, ",")
    Harness.assertFalse(selected:find("3364") ~= nil, "a failed quest yields no route tasks")
    Harness.assertTrue(selected:find("5") ~= nil)
    Harness.assertEqual(1, stats.failedQuests)

    game.questTimers[5] = 90
    Harness.assertEqual(90, ToDo.QuestRoute.ReadQuestTimers(game)[5])
  end)

  Harness.test("route stop location is re-picked for its new neighbours", function()
    local library = {}
    loadAddonChunk("ActionState.lua", library)
    loadAddonChunk("TravelTimeModel.lua", library)
    loadAddonChunk("RouteOptimizer.lua", library)
    local west, east = { c = 0, x = 0, y = 0 }, { c = 0, x = 100, y = 0 }
    local stop = { kind = "objective", points = { west, east }, point = west }
    local travel = function(from, to) return math.abs(from.x - to.x) end
    Harness.assertTrue(library.RouteOptimizer.ReselectStopPoint(
      stop, { x = 90 }, { x = 110 }, travel))
    Harness.assertEqual(east, stop.point)
    Harness.assertFalse(library.RouteOptimizer.ReselectStopPoint(
      stop, { x = 95 }, nil, travel), "an unchanged best point is not reported")
  end)

  Harness.test("shared route optimizer orders quest prerequisites without a client", function()
    local library = {}
    loadAddonChunk("ActionState.lua", library)
    loadAddonChunk("TravelTimeModel.lua", library)
    loadAddonChunk("RouteOptimizer.lua", library)
    local start = { c = 0, x = 0, y = 0 }
    local acceptPoint = { c = 0, x = 30, y = 0 }
    local near = { c = 0, x = 1, y = 0 }
    local far = { c = 0, x = 32, y = 0 }
    local accept = { kind = "availableQuest", routeKey = "accept", points = { acceptPoint } }
    local objective = { kind = "objective", requiredStopKeys = { "accept" },
      points = { near, far } }
    local route, _, _, reason = library.RouteOptimizer.OrderStops({ objective, accept }, start, {
      travelTime = function(from, to) return math.abs(from.x - to.x) end,
    })
    Harness.assertNotNil(route, reason)
    Harness.assertEqual(accept, route[1])
    Harness.assertEqual(objective, route[2])
    Harness.assertEqual(far, route[2].point)
    Harness.assertEqual(32, route.estimatedTravelSeconds)
  end)

  Harness.test("route ordering reports its progress only after the travel model is built", function()
    local library = {}
    loadAddonChunk("ActionState.lua", library)
    loadAddonChunk("TravelTimeModel.lua", library)
    loadAddonChunk("RouteOptimizer.lua", library)
    local events, clock = {}, 0
    local stops = {
      { kind = "availableQuest", routeKey = "a", points = { { c = 0, x = 10, y = 0 } } },
      { kind = "availableQuest", routeKey = "b", points = { { c = 0, x = 20, y = 0 } } },
    }
    local ordering = coroutine.create(function()
      return library.RouteOptimizer.OrderStops(stops, { c = 0, x = 0, y = 0 }, {
        buildTravelModel = function()
          events[#events + 1] = "travel model"
          return function(from, to) return math.abs(from.x - to.x) end
        end,
        nowMilliseconds = function() clock = clock + 10; return clock end,
        reportProgress = function() end,
        setOrderingProgress = function()
          if events[#events] ~= "ordering" then events[#events + 1] = "ordering" end
        end,
      })
    end)
    local resumed, route, _, _, reason = coroutine.resume(ordering)
    Harness.assertTrue(resumed, route)
    Harness.assertNotNil(route, reason)
    Harness.assertEqual("travel model", events[1])
    Harness.assertEqual("ordering", events[2])
  end)

  Harness.test("route ordering keeps prerequisites satisfied only by later-discovered tasks", function()
    -- Bitter Rivals (310) hand-in needs child hand-ins (308, 403) that the
    -- goal search discovers after accepting 310; they are not in this list.
    local library = {}
    loadAddonChunk("ActionState.lua", library)
    loadAddonChunk("TravelTimeModel.lua", library)
    loadAddonChunk("RouteOptimizer.lua", library)
    local accept = { kind = "availableQuest", routeKey = "quest-accept:310",
      points = { { c = 0, x = 30, y = 0 } } }
    local turnIn = { kind = "turnin", routeKey = "quest-turnin:310",
      requiredStopKeys = { "quest-accept:310", "quest-turnin:308", "quest-turnin:403" },
      points = { { c = 0, x = 1, y = 0 } } }
    local route, _, _, reason = library.RouteOptimizer.OrderStops({ turnIn, accept },
      { c = 0, x = 0, y = 0 }, {
        travelTime = function(from, to) return math.abs(from.x - to.x) end,
      })
    Harness.assertNotNil(route, reason)
    Harness.assertEqual(accept, route[1], "in-route prerequisites still apply")
    Harness.assertEqual(turnIn, route[2])
  end)

  Harness.test("bounded exact route ordering finds the shortest stop sequence", function()
    local library = {}
    loadAddonChunk("ActionState.lua", library)
    loadAddonChunk("TravelTimeModel.lua", library)
    loadAddonChunk("RouteOptimizer.lua", library)
    local coordinates = {
      { 76, 36 }, { 55, 57 }, { 20, 29 },
      { 39, 33 }, { 5, 10 }, { 5, 59 },
    }
    local stops = {}
    for index, coordinate in ipairs(coordinates) do
      stops[index] = {
        kind = "objective",
        routeKey = "stop:" .. tostring(index),
        points = { { c = 0, x = coordinate[1], y = coordinate[2] } },
      }
    end
    local route, _, _, reason = library.RouteOptimizer.OrderStops(stops,
      { c = 0, x = 0, y = 0 }, {
        travelTime = function(from, to)
          return math.sqrt((to.x - from.x) ^ 2 + (to.y - from.y) ^ 2)
        end,
      })
    Harness.assertNotNil(route, reason)
    Harness.assertEqual("stop:5", route[1].routeKey)
    Harness.assertTrue(math.abs(route.estimatedTravelSeconds - 170.2735605554) < 0.001)
  end)

  Harness.test("exact route ordering groups dependent dungeon tasks", function()
    local library = {}
    loadAddonChunk("ActionState.lua", library)
    loadAddonChunk("TravelTimeModel.lua", library)
    loadAddonChunk("RouteOptimizer.lua", library)
    local entry = {
      kind = "dungeonEntry",
      routeKey = "dungeon-entry:crypt",
      points = { { c = 0, x = 50, y = 0 } },
    }
    local firstObjective = {
      kind = "objective",
      routeKey = "dungeon-objective:1",
      requiredStopKeys = { entry.routeKey },
      points = { { c = 0, x = 51, y = 0 } },
    }
    local secondObjective = {
      kind = "objective",
      routeKey = "dungeon-objective:2",
      requiredStopKeys = { entry.routeKey },
      points = { { c = 0, x = 52, y = 0 } },
    }
    local outsideTask = {
      kind = "classSkill",
      routeKey = "outside-task",
      points = { { c = 0, x = 100, y = 0 } },
    }
    local route, _, _, reason = library.RouteOptimizer.OrderStops({
      outsideTask, secondObjective, entry, firstObjective,
    }, { c = 0, x = 0, y = 0 }, {
      travelTime = function(from, to) return math.abs(to.x - from.x) end,
    })
    Harness.assertNotNil(route, reason)
    Harness.assertEqual(3, #route)
    Harness.assertEqual(entry.routeKey, route[1].dungeonRegionKey)
    Harness.assertEqual(entry.routeKey, route[2].dungeonRegionKey)
    Harness.assertEqual(outsideTask, route[3])
    Harness.assertEqual(2500, route.estimatedTravelSeconds)
  end)

  local routeOrdering = ToDo.RouteOrdering

  Harness.test("dungeon travel rows describe entry and manual exit without route tasks", function()
    local oldPath, oldCache = routeOrdering.TravelPath, routeOrdering.TravelLegCache
    routeOrdering.TravelPath = function() return {} end
    routeOrdering.TravelLegCache = nil
    local outdoor = { c = 0, x = 0, y = 0 }
    local inside = { c = 0, x = 10, y = 0,
      dungeonRegionKey = "dungeon-entry:test", dungeonName = "Test" }
    local nextInside = { c = 0, x = 10, y = 0,
      dungeonRegionKey = "dungeon-entry:test", dungeonName = "Test" }
    local stops = {
      { kind = "objective", point = inside },
      { kind = "objective", point = nextInside },
      { kind = "turnin", point = outdoor },
    }
    local rows, count = routeOrdering.GetTravelLegsForStops(outdoor, stops, 1)
    Harness.assertEqual(2, count)
    Harness.assertEqual("dungeonEntry", rows[1][1].leg.k)
    Harness.assertEqual(2400, rows[1][1].leg.s)
    Harness.assertEqual(0, #rows[2])
    Harness.assertEqual("dungeonExit", rows[3][1].leg.k)
    Harness.assertEqual("Leave Test", routeOrdering.TravelLegLabel(rows[3][1].leg))
    local display = routeOrdering.BuildDisplaySteps(stops, rows)
    local taskCount, travelCount = 0, 0
    for _, row in ipairs(display) do
      if row.type == "task" then taskCount = taskCount + 1 end
      if row.type == "travel" then travelCount = travelCount + 1 end
    end
    Harness.assertEqual(3, taskCount)
    Harness.assertEqual(2, travelCount)
    routeOrdering.TravelPath, routeOrdering.TravelLegCache = oldPath, oldCache
  end)

  local function noQuestGoalFilters()
    return {
      quests = false,
      availableQuests = false,
      availableQuestNPC = false,
      availableQuestMobDrops = false,
      availableQuestOther = false,
      turnIns = false,
      pvpQuests = false,
    }
  end

  if type(routeOrdering) ~= "table" or type(routeOrdering.OrderStops) ~= "function" then
    Harness.test("route optimizer exposes a testable ordering function", function()
      error("EXPECTED RED: FlowUpPlanner must expose its route-ordering core.", 0)
    end)
    return
  end

  Harness.test("travel model progress resumes after ordering progress clears", function()
    local progress = ToDo.RouteProgress
    progress.SetTravelModel(4, 20)
    Harness.assertTrue(progress.travelModelActive)
    Harness.assertEqual(4, progress.travelModelCompleted)
    Harness.assertEqual(20, progress.travelModelTotal)

    progress.SetOrdering(2, 8)
    Harness.assertTrue(progress.orderingActive)
    Harness.assertEqual(2, progress.orderingCompleted)
    Harness.assertEqual(8, progress.orderingTotal)
    progress.ClearOrdering()
    Harness.assertFalse(progress.orderingActive)
    Harness.assertTrue(progress.travelModelActive)

    progress.ClearTravelModel()
    Harness.assertFalse(progress.travelModelActive)
  end)

  Harness.test("goal search progress clears after reporting exact state counts", function()
    local progress = ToDo.RouteProgress
    progress.SetGoalSearch({
      currentBranchDepth = 4,
      currentBranchTaskCount = 9,
      completedGoals = 1,
      goalCount = 2,
      expandedStates = 150,
      rootBranchesCompleted = 3,
      rootBranchCount = 5,
    })
    Harness.assertTrue(progress.goalSearchActive)
    Harness.assertEqual(4, progress.goalSearchDepth)
    Harness.assertEqual(9, progress.goalSearchTaskCount)
    Harness.assertEqual(1, progress.goalSearchCompletedGoals)
    Harness.assertEqual(2, progress.goalSearchGoalCount)
    Harness.assertEqual(150, progress.goalSearchExpandedStates)
    Harness.assertEqual(3, progress.goalSearchRootBranchesCompleted)
    Harness.assertEqual(5, progress.goalSearchRootBranchCount)

    progress.ClearGoalSearch()
    Harness.assertFalse(progress.goalSearchActive)
    Harness.assertNil(progress.goalSearchDepth)
    Harness.assertNil(progress.goalSearchExpandedStates)
    Harness.assertNil(progress.goalSearchRootBranchesCompleted)
    Harness.assertNil(progress.goalSearchRootBranchCount)
  end)

  Harness.test("goal search progress keeps the published solution when metrics omit it", function()
    local status = ToDo.RouteProgress.FormatGoalSearchStatus(17, {
      currentBranchDepth = 2,
      currentBranchTaskCount = 5,
      memoizedStates = 8,
    }, true, 720)

    Harness.assertEqual(
      "Improving the verified goal route... (17 states explored; branch 2/5 tasks; 8 memoized; current best 12.0 min)",
      status)
    local partialStatus = ToDo.RouteProgress.FormatGoalSearchStatus(17, {
      currentBranchDepth = 2,
      currentBranchTaskCount = 5,
      memoizedStates = 8,
    }, true, 720, true)
    Harness.assertEqual(
      "Extending the partial route... (17 states explored; branch 2/5 tasks; 8 memoized; partial estimate 12.0 min)",
      partialStatus)
  end)

  Harness.test("route task labels separate quest information from task details", function()
    local title, subtitle = ToDo.RouteOrdering.TaskLabels({
      kind = "objective",
      questID = 7042,
      questTitle = "The Lost Supplies",
      questLevel = 12,
      objectiveText = "Collect 6 bundles of supplies",
      progressText = "2/6",
      futureQuestStage = true,
    }, "Object · Northshire Abbey")

    Harness.assertEqual("The Lost Supplies (Level 12)", title)
    Harness.assertEqual(
      "Future: Collect 6 bundles of supplies · 2/6 · Object · Northshire Abbey",
      subtitle)

    title, subtitle = ToDo.RouteOrdering.TaskLabels({
      kind = "availableQuest",
      questID = 7043,
      questTitle = "A New Beginning",
      questLevel = 1,
    }, "NPC · Northshire")
    Harness.assertEqual("A New Beginning (Level 1)", title)
    Harness.assertEqual("Pick up quest · NPC · Northshire", subtitle)

    title, subtitle = ToDo.RouteOrdering.TaskLabels({
      kind = "classSkill",
      questTitle = "Learn Frostbolt (Rank 1)",
      objectiveText = "Train at a class trainer",
    }, "Trainer · Northshire")
    Harness.assertEqual("Learn Frostbolt (Rank 1)", title)
    Harness.assertEqual("Train at a class trainer · Trainer · Northshire", subtitle)
  end)

  Harness.test("legacy profession skill filters are removed from saved settings", function()
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({
      goalFilters = {
        skillUpgrades = true,
        classSkills = true,
        firstAidSkill = true,
        firstAidRecipes = true,
        cookingSkill = true,
        cookingRecipes = true,
        fishingSkill = true,
        fishingRecipes = true,
        profession1Skill = true,
        profession1Recipes = true,
        profession2Skill = true,
        profession2Recipes = true,
      },
      trainerChecks = { stale = true },
      includeFutureSkillTargets = true,
    })
    Harness.assertTrue(settings.goalFilters.classSkills)
    for _, id in ipairs({
        "skillUpgrades", "firstAidSkill", "firstAidRecipes",
        "cookingSkill", "cookingRecipes", "fishingSkill", "fishingRecipes",
        "profession1Skill", "profession1Recipes", "profession2Skill",
        "profession2Recipes",
      }) do
      Harness.assertNil(settings.goalFilters[id], id)
    end
    Harness.assertNil(settings.trainerChecks)
    Harness.assertNil(settings.includeFutureSkillTargets)

    local options = ToDo.GoalFilters.GetExplorerOptions("skills")
    Harness.assertEqual(1, #options)
    Harness.assertEqual("classSkills", options[1].id)
  end)

  Harness.test("reach-level target includes all source types without changing saved filters", function()
    local filters = {
      quests = false,
      availableQuests = false,
      availableQuestNPC = false,
      availableQuestMobDrops = false,
      availableQuestOther = false,
      bookQuests = false,
      turnIns = false,
      pvpQuests = false,
      flightPathsUndiscovered = false,
      classSkills = false,
    }
    local effective = ToDo.RouteSettings.EffectiveGoalFilters({
      mode = ToDo.PlanTarget.REACH_LEVEL,
      level = 60,
    }, filters, false)
    for id in pairs(ToDo.RouteSettings.SourceDefaults) do
      Harness.assertTrue(effective[id], id .. " is automatic for a level target")
      Harness.assertFalse(filters[id], id .. " remains unchanged")
    end
    Harness.assertTrue(effective.includeDungeons)

    local selected = ToDo.RouteSettings.EffectiveGoalFilters({
      mode = ToDo.PlanTarget.ALL_TASKS,
    }, filters, false)
    for id in pairs(ToDo.RouteSettings.SourceDefaults) do
      Harness.assertFalse(selected[id], id .. " follows the all-tasks filter")
    end
    Harness.assertFalse(selected.includeDungeons)

    local defaults = ToDo.RouteSettings.EffectiveGoalFilters({
      mode = ToDo.PlanTarget.ALL_TASKS,
    }, {})
    for id, enabled in pairs(ToDo.RouteSettings.SourceDefaults) do
      Harness.assertEqual(enabled, defaults[id],
        id .. " uses its configured default when no override is supplied")
    end
    Harness.assertTrue(defaults.includeDungeons)
  end)

  Harness.test("legacy book-task filters cannot enable separate book routing", function()
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({
      goalFilters = {
        books = true,
        bookPickups = true,
        bookTurnIns = true,
      },
    })
    Harness.assertTrue(settings.goalFilters.bookQuests)
    Harness.assertNil(settings.goalFilters.books)
    Harness.assertNil(settings.goalFilters.bookPickups)
    Harness.assertNil(settings.goalFilters.bookTurnIns)
    local options = ToDo.GoalFilters.GetExplorerOptions("quests")
    local foundBookQuestFilter = false
    for _, option in ipairs(options) do
      if option.id == "bookQuests" then foundBookQuestFilter = true end
    end
    Harness.assertTrue(foundBookQuestFilter)
  end)

  Harness.test("legacy level filters are discarded while the planning horizon migrates", function()
    local library = {}
    for _, file in ipairs({
      "RouteConstraints.lua", "PlanTarget.lua", "QuestObjectiveRules.lua",
      "RouteSettings.lua",
    }) do
      loadAddonChunk(file, library)
    end
    local settings = library.RouteSettings.NormalizeInPlace({
      goalPlan = {
        goals = { { id = 1, type = "reachLevel", target = 42 } },
        constraints = {
          questLevelGap = 5,
          eliteQuestLevelLead = 4,
          planningHorizonLevels = 3,
        },
      },
      taskFilters = {
        availableQuests = true,
        availableQuestNPC = false,
      },
    })
    Harness.assertEqual("reachLevel", settings.planTarget.mode)
    Harness.assertEqual(42, settings.planTarget.level)
    Harness.assertNil(settings.constraints.questLevelGap)
    Harness.assertNil(settings.constraints.eliteQuestLevelLead)
    Harness.assertEqual(3, settings.constraints.planningHorizonLevels)
    Harness.assertTrue(settings.goalFilters.availableQuests)
    Harness.assertFalse(settings.goalFilters.availableQuestNPC)
    Harness.assertNil(settings.goalPlan)
    Harness.assertNil(settings.taskFilters)
    local blank = library.RouteSettings.NormalizeInPlace({})
    Harness.assertTrue(blank.goalFilters.availableQuestNPC)
    Harness.assertTrue(blank.nearestHideCompleted)
    Harness.assertTrue(blank.nearestHideFuture)
    local visibleNearest = library.RouteSettings.NormalizeInPlace({
      nearestHideCompleted = false,
      nearestHideFuture = false,
    })
    Harness.assertFalse(visibleNearest.nearestHideCompleted)
    Harness.assertFalse(visibleNearest.nearestHideFuture)
    Harness.assertNil(blank.constraints.questLevelGap)
    Harness.assertNil(blank.constraints.eliteQuestLevelLead)
    Harness.assertFalse(settings.goalFilters.availableQuestNPC)
  end)

  Harness.test("Target Goals default nearest-first mode survives saved settings reload", function()
    local previous = player.FlowUpPlannerDB
    local saved = ToDo.RouteAnalysis.InitializeSavedVariables({})
    Harness.assertFalse(ToDo.RouteAnalysis.GetTargetGoalOptions().autoOptimize)
    Harness.assertEqual("depthFirst",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchAlgorithm)
    Harness.assertEqual("nearest",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchOrder)
    Harness.assertFalse(ToDo.RouteAnalysis.GetTargetGoalOptions().seedWithGreedy)
    Harness.assertEqual(0,
      ToDo.RouteAnalysis.GetTargetGoalOptions().readyQuestDelayPenaltyWeight)
    Harness.assertFalse(ToDo.RouteAnalysis.SetAutoOptimize(false))
    Harness.assertFalse(saved.autoOptimize)
    Harness.assertTrue(ToDo.RouteAnalysis.SetSearchAlgorithm("dijkstra"))
    Harness.assertTrue(ToDo.RouteAnalysis.SetSearchOrder("input"))
    Harness.assertTrue(ToDo.RouteAnalysis.SetSeedWithGreedy(false))
    Harness.assertTrue(ToDo.RouteAnalysis.SetReadyQuestDelayPenalty(0))
    Harness.assertEqual("dijkstra", saved.searchAlgorithm)
    Harness.assertEqual("input", saved.searchOrder)
    Harness.assertFalse(saved.seedWithGreedy)
    Harness.assertEqual(0, saved.readyQuestDelayPenaltyWeight)
    Harness.assertFalse(ToDo.RouteAnalysis.GetTargetGoalOptions().autoOptimize)
    Harness.assertEqual("depthFirst",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchAlgorithm)
    Harness.assertEqual("nearest",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchOrder)
    ToDo.RouteAnalysis.InitializeSavedVariables(saved)
    Harness.assertFalse(ToDo.RouteAnalysis.GetTargetGoalOptions().autoOptimize)
    Harness.assertEqual("depthFirst",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchAlgorithm)
    Harness.assertTrue(ToDo.RouteAnalysis.SetAutoOptimize(true))
    Harness.assertTrue(saved.autoOptimize)
    local migrated = ToDo.RouteSettings.NormalizeInPlace({ searchAlgorithm = "greedy" })
    Harness.assertFalse(migrated.autoOptimize)
    Harness.assertEqual("depthFirst", migrated.searchAlgorithm)
    ToDo.RouteAnalysis.InitializeSavedVariables(previous or {})
  end)

  Harness.test("display task list orders each task by its nearest location", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      {
        routeKey = "far",
        kind = "objective",
        points = { { c = 0, x = 90, y = 0 } },
      },
      {
        routeKey = "multi-point",
        kind = "objective",
        points = {
          { c = 0, x = 50, y = 0 },
          { c = 0, x = 8, y = 0 },
        },
      },
      {
        routeKey = "other-continent",
        kind = "objective",
        points = { { c = 1, x = 1, y = 1 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
      return point.c * 1000 + point.x
    end)
    Harness.assertEqual("multi-point", ordered[1].routeKey)
    Harness.assertEqual(8, ordered[1].point.x)
    Harness.assertEqual("far", ordered[2].routeKey)
    Harness.assertEqual("other-continent", ordered[3].routeKey)
    Harness.assertFalse(ordered[1].objectiveSatisfied)
  end)

  Harness.test("nearest ordering only shows the current quest action frontier", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      {
        routeKey = "quest-accept:33",
        kind = "availableQuest",
        questID = 33,
        points = { { c = 0, x = 100, y = 0 } },
      },
      {
        routeKey = "quest-objective:33:1",
        kind = "objective",
        questID = 33,
        futureQuestStage = true,
        futureUntilAccepted = true,
        requiredStopKeys = { "quest-accept:33" },
        points = { { c = 0, x = 1, y = 0 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
      return point.x
    end, "nearest")
    Harness.assertEqual(1, #ordered)
    Harness.assertEqual("quest-accept:33", ordered[1].routeKey)
  end)

  Harness.test("nearest ordering hides a task with an unsatisfied local prerequisite", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
       {
         routeKey = "prerequisite",
         points = { { c = 0, x = 100, y = 0 } },
       },
       {
         routeKey = "dependent",
         requiredStopKeys = { "prerequisite" },
         points = { { c = 0, x = 1, y = 0 } },
       },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
       return point.x
    end, "nearest")
    Harness.assertEqual(1, #ordered)
    Harness.assertEqual("prerequisite", ordered[1].routeKey)
  end)

  Harness.test("nearest visibility options preserve completed and future task state", function()
    local tasks = {
      {
        routeKey = "complete", kind = "objective", objectiveSatisfied = true,
        points = { { c = 0, x = 1, y = 0 } },
      },
      {
        routeKey = "future", kind = "objective", futureQuestStage = true,
        points = { { c = 0, x = 2, y = 0 } },
      },
      {
        routeKey = "blocked", kind = "objective",
        requiredStopKeys = { "future" },
        points = { { c = 0, x = 3, y = 0 } },
      },
      {
        routeKey = "ready", kind = "objective",
        points = { { c = 0, x = 4, y = 0 } },
      },
    }
    local function travel(_, point) return point.x end
    local hidden = ToDo.RouteOrdering.BuildNearestTaskList(
      tasks, { c = 0, x = 0, y = 0 }, travel, "nearest")
    Harness.assertEqual(1, #hidden)
    Harness.assertEqual("ready", hidden[1].routeKey)

    local visible = ToDo.RouteOrdering.BuildNearestTaskList(
      tasks, { c = 0, x = 0, y = 0 }, travel, "nearest", nil, {
        hideCompleted = false,
        hideFuture = false,
      })
    Harness.assertEqual(4, #visible)
    local byKey = {}
    for _, task in ipairs(visible) do byKey[task.routeKey] = task end
    Harness.assertTrue(byKey.complete.objectiveSatisfied)
    Harness.assertTrue(byKey.future.futureQuestStage)
    Harness.assertTrue(byKey.blocked.nearestBlocked)
  end)

  Harness.test("unreachable task durations render as unavailable", function()
    local summary = ToDo.RouteGapSummary(10, math.huge)
    Harness.assertEqual("10 yd · time unavailable", summary)
  end)

  Harness.test("nearest refresh preserves the list while player position is unavailable", function()
    local oldMode = ToDo._taskListMode
    local oldSource = ToDo._taskListSourceTasks
    local oldTravel = ToDo._taskListTravelTime
    local oldJob = ToDo._taskListOrderingJob
    local oldPlayer = ToDo.WorldContext.Player
    local ok, failure = pcall(function()
      ToDo._taskListMode = true
      ToDo._taskListSourceTasks = { { routeKey = "task" } }
      ToDo._taskListTravelTime = function() return 1 end
      ToDo._taskListOrderingJob = nil
      ToDo.WorldContext.Player = function() return nil, "position unavailable" end
      local started, reason = ToDo.SetTaskListOrdering("nearest", true)
      Harness.assertFalse(started)
      Harness.assertEqual("The current player position is unavailable.", reason)
    end)
    ToDo._taskListMode = oldMode
    ToDo._taskListSourceTasks = oldSource
    ToDo._taskListTravelTime = oldTravel
    ToDo._taskListOrderingJob = oldJob
    ToDo.WorldContext.Player = oldPlayer
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("nearest refresh runs once after movement stops", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({})
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "moving-task", points = { { c = 0, x = 10, y = 0 } } },
    }
    planner._taskListTravelTime = function(from, to) return math.abs(from.x - to.x) end
    local ok, failure = pcall(function()
      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      Harness.assertEqual(0, game:PendingTimerCount())
      game.worldPosition = { c = 0, x = 5, y = 0 }
      planner.HandleAddonEvent("PLAYER_STOPPED_MOVING")
      Harness.assertTrue(game:PendingTimerCount() > 0)
      for _ = 1, 10 do
        if not game:RunNextTimer() then break end
      end
      Harness.assertEqual(5, planner._taskListSteps[1].estimatedTravelSeconds)
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("nearest estimates refresh while moving without changing order", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({})
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "near", points = { { c = 0, x = 10, y = 0 } } },
      { routeKey = "far", points = { { c = 0, x = 20, y = 0 } } },
    }
    planner._taskListSteps = {
      { routeKey = "near", point = { c = 0, x = 10, y = 0 },
        estimatedTravelSeconds = 10, estimatedTotalSeconds = 10 },
      { routeKey = "far", point = { c = 0, x = 20, y = 0 },
        estimatedTravelSeconds = 20, estimatedTotalSeconds = 20 },
    }
    planner._taskListTravelTime = function(from, to) return math.abs(from.x - to.x) end
    local ok, failure = pcall(function()
      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      game.worldPosition = { c = 0, x = 5, y = 0 }
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual("near", planner._taskListSteps[1].routeKey)
      Harness.assertEqual("far", planner._taskListSteps[2].routeKey)
      Harness.assertEqual(5, planner._taskListSteps[1].estimatedTravelSeconds)
      Harness.assertEqual(15, planner._taskListSteps[2].estimatedTravelSeconds)
      Harness.assertTrue(planner._nearestTaskListState.moving)
      Harness.assertNil(planner._taskListOrderingJob)
      planner.HandleAddonEvent("PLAYER_STOPPED_MOVING")
      Harness.assertFalse(planner._nearestTaskListState.moving)
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("nearest ordering recalculates travel estimates from the current origin", function()
    local task = {
      routeKey = "moving-target",
      points = { { c = 0, x = 100, y = 0 } },
    }
    local function travel(from, to) return math.abs(to.x - from.x) end
    local first = ToDo.RouteOrdering.BuildNearestTaskList(
      { task }, { c = 0, x = 0, y = 0 }, travel, "nearest")
    local second = ToDo.RouteOrdering.BuildNearestTaskList(
      { task }, { c = 0, x = 80, y = 0 }, travel, "nearest")
    Harness.assertEqual(100, first[1].estimatedTravelSeconds)
    Harness.assertEqual(20, second[1].estimatedTravelSeconds)
  end)

  Harness.test("nearest ordering allows a yielding travel model to finish", function()
    local worker = coroutine.create(function()
      return ToDo.RouteOrdering.BuildNearestTaskList({
        { routeKey = "yielding-task", points = { { c = 0, x = 5, y = 0 } } },
      }, { c = 0, x = 0, y = 0 }, function(_, point)
        coroutine.yield()
        return point.x
      end, "nearest", function() return true end)
    end)
    local success, ordered = coroutine.resume(worker)
    Harness.assertTrue(success)
    while coroutine.status(worker) ~= "dead" do
      success, ordered = coroutine.resume(worker)
      Harness.assertTrue(success)
    end
    Harness.assertEqual(5, ordered[1].estimatedTravelSeconds)
  end)

  Harness.test("display task list path order uses successive travel estimates", function()
    local travel = {
      ["0:0->0:10"] = 1,
      ["0:0->0:20"] = 2,
      ["0:0->0:30"] = 3,
      ["0:10->0:20"] = 100,
      ["0:10->0:30"] = 1,
      ["0:30->0:10"] = 1,
      ["0:30->0:20"] = 1,
    }
    local function travelTime(from, to)
      return travel[string.format("%d:%d->%d:%d", from.c, from.x, to.c, to.x)]
        or 1000
    end
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      { routeKey = "ten", points = { { c = 0, x = 10, y = 0 } } },
      { routeKey = "twenty", points = { { c = 0, x = 20, y = 0 } } },
      { routeKey = "thirty", points = { { c = 0, x = 30, y = 0 } } },
    }, { c = 0, x = 0, y = 0 }, travelTime, "path")
    Harness.assertEqual("ten", ordered[1].routeKey)
    Harness.assertEqual("thirty", ordered[2].routeKey)
    Harness.assertEqual("twenty", ordered[3].routeKey)
  end)

  Harness.test("display task list path order respects ordering prerequisites", function()
    local function travelTime(from, to)
      return math.abs(to.x - from.x)
    end
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      { routeKey = "prerequisite", points = { { c = 0, x = 100, y = 0 } } },
      { routeKey = "dependent", requiredStopKeys = { "prerequisite" },
        points = { { c = 0, x = 1, y = 0 } } },
      { routeKey = "independent", points = { { c = 0, x = 2, y = 0 } } },
    }, { c = 0, x = 0, y = 0 }, travelTime, "path")
    local positions = {}
    for index, task in ipairs(ordered) do positions[task.routeKey] = index end
    Harness.assertTrue(positions.prerequisite < positions.dependent,
      "a path cannot visit a dependent task before its prerequisite")
    Harness.assertEqual("independent", ordered[1].routeKey,
      "ready tasks still use nearest successive travel ordering")
  end)

  Harness.test("path ordering yields between large task-list batches", function()
    local origin = { c = 0, x = 0, y = 0 }
    local sourceTasks = {}
    for index = 1, 96 do
      sourceTasks[index] = {
        routeKey = "task-" .. index,
        points = { { c = 0, x = index, y = 0 } },
      }
    end
    local ok, failure = pcall(function()
      local worker = coroutine.create(function()
        return ToDo.RouteOrdering.BuildNearestTaskList(
          sourceTasks, origin, function(from, to)
            return math.abs(to.x - from.x)
          end, "path", function()
            return coroutine.yield() ~= true
          end)
      end)
      local success, ordered = coroutine.resume(worker, false)
      Harness.assertTrue(success)
      for _ = 1, 1000 do
        if coroutine.status(worker) == "dead" then break end
        success, ordered = coroutine.resume(worker, false)
        Harness.assertTrue(success, "path ordering coroutine failed")
      end
      Harness.assertEqual("dead", coroutine.status(worker))
      Harness.assertEqual(96, #ordered)
      Harness.assertEqual("task-1", ordered[1].routeKey)
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("display task list omits objectives already satisfied by inventory", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      { routeKey = "done", kind = "objective",
        objectiveCurrent = 8, objectiveRequired = 8,
        objectiveCurrentKnown = true, points = { { c = 0, x = 1, y = 0 } } },
      { routeKey = "still-needed", kind = "objective",
        objectiveCurrent = 2, objectiveRequired = 8,
        objectiveCurrentKnown = true, points = { { c = 0, x = 2, y = 0 } } },
    }, { c = 0, x = 0, y = 0 }, function(_, point) return point.x end)
    Harness.assertEqual(1, #ordered)
    Harness.assertEqual("still-needed", ordered[1].routeKey)
  end)

  Harness.test("display task list nearest order uses travel time rather than geometry", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      { routeKey = "nearby", points = { { c = 0, x = 1, y = 0 } } },
      { routeKey = "network-fast", points = { { c = 0, x = 90, y = 0 } } },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
      return point.x == 90 and 1 or 100
    end)
    Harness.assertEqual("network-fast", ordered[1].routeKey)
    Harness.assertEqual("nearby", ordered[2].routeKey)
  end)

  Harness.test("display task list time order includes cached task duration", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      {
        routeKey = "nearby-but-slow",
        estimatedTaskSeconds = 100,
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        routeKey = "far-but-fast",
        estimatedTaskSeconds = 1,
        points = { { c = 0, x = 90, y = 0 } },
      },
      {
        routeKey = "unknown-duration",
        estimatedTaskSeconds = "not a number",
        points = { { c = 0, x = 200, y = 0 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
      return point.x
    end, "time")
    Harness.assertEqual("far-but-fast", ordered[1].routeKey)
    Harness.assertEqual("nearby-but-slow", ordered[2].routeKey)
    Harness.assertEqual("unknown-duration", ordered[3].routeKey)
    Harness.assertEqual(90, ordered[1].estimatedTravelSeconds)
    Harness.assertEqual(91, ordered[1].estimatedTotalSeconds)
    Harness.assertEqual(200, ordered[3].estimatedTotalSeconds)
    Harness.assertEqual("time",
      ToDo.RouteSettings.NormalizeTaskListOrdering("time"))
  end)

  Harness.test("time ordering does not place a quest objective before its pickup", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      {
        routeKey = "quest-accept:33",
        kind = "availableQuest",
        questID = 33,
        points = { { c = 0, x = 100, y = 0 } },
      },
      {
        routeKey = "quest-objective:33:1",
        kind = "objective",
        questID = 33,
        futureQuestStage = true,
        futureUntilAccepted = true,
        requiredStopKeys = { "quest-accept:33" },
        points = { { c = 0, x = 1, y = 0 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
      return point.x
    end, "time")
    local positions = {}
    for index, task in ipairs(ordered) do positions[task.routeKey] = index end
    Harness.assertTrue(positions["quest-accept:33"]
      < positions["quest-objective:33:1"],
      "time ordering must respect the reconciled quest pickup prerequisite")
  end)

  Harness.test("nearest order includes independently collectable future objectives", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      {
        routeKey = "quest-accept:6610",
        kind = "availableQuest",
        questID = 6610,
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        routeKey = "quest-objective:6610:clam-meat",
        kind = "objective",
        questID = 6610,
        futureQuestStage = true,
        futureUntilAccepted = true,
        preQuestCollectible = true,
        points = { { c = 0, x = 1, y = 0 } },
      },
      {
        routeKey = "quest-objective:6610:pickup-required",
        kind = "objective",
        questID = 6610,
        futureQuestStage = true,
        futureUntilAccepted = true,
        requiredStopKeys = { "quest-accept:6610" },
        points = { { c = 0, x = 2, y = 0 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
      return point.x
    end, "nearest")

    Harness.assertEqual(2, #ordered)
    Harness.assertEqual("quest-objective:6610:clam-meat", ordered[1].routeKey)
    Harness.assertEqual("quest-accept:6610", ordered[2].routeKey)
    for _, task in ipairs(ordered) do
      Harness.assertTrue(task.routeKey ~= "quest-objective:6610:pickup-required",
        "pickup-dependent objectives remain hidden until the quest is accepted")
    end
  end)

  Harness.test("display task list time order estimates a quest through hand-in", function()
    local ordered = ToDo.RouteOrdering.BuildNearestTaskList({
      {
        kind = "availableQuest", questID = 101,
        points = { { c = 0, x = 80, y = 0 } },
      },
      {
        kind = "objective", questID = 101, futureQuestStage = true,
        futureUntilAccepted = true, estimatedTaskSeconds = 1,
        points = { { c = 0, x = 1, y = 0 } },
      },
      {
        kind = "turnin", questID = 101, futureQuestStage = true,
        futureUntilAccepted = true,
        points = { { c = 0, x = 100, y = 0 } },
      },
      {
        kind = "objective", questID = 102, estimatedTaskSeconds = 1,
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "turnin", questID = 102,
        points = { { c = 0, x = 20, y = 0 } },
      },
      {
        kind = "turnin", questID = 103, handInOnly = true,
        points = { { c = 0, x = 5, y = 0 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(from, point)
      return math.abs(point.x - from.x)
    end, "time")
    Harness.assertEqual(103, ordered[1].questID)
    Harness.assertEqual(102, ordered[2].questID)
    Harness.assertEqual(102, ordered[3].questID)
    Harness.assertEqual(101, ordered[4].questID)
    Harness.assertEqual(101, ordered[5].questID)
    Harness.assertEqual(101, ordered[6].questID)
    Harness.assertEqual(5, ordered[1].estimatedTotalSeconds)
    Harness.assertEqual(21, ordered[2].estimatedTotalSeconds)
    Harness.assertEqual(259, ordered[4].estimatedTotalSeconds)
  end)

  Harness.test("loading the default task list does not start route search", function()
    local oldBegin = ToDo.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldMode, oldSteps = ToDo._taskListMode, ToDo._taskListSteps
    local oldTaskExplorer = ToDo.TaskExplorer
    local routeBuilds = 0
    local explorerUpdates = 0
    local oldBuildRoute = ToDo.RouteAnalysis.BuildRoute
    ToDo.RouteAnalysis.BuildRoute = function() routeBuilds = routeBuilds + 1 end
    ToDo.TaskExplorer = {
      UsePlannerInputSnapshot = function(snapshot)
        explorerUpdates = explorerUpdates + 1
        Harness.assertEqual("availableQuest", snapshot.tasks[1].kind)
        return true
      end,
    }
    ToDo.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      onComplete({
        tasks = {
          { routeKey = "near", kind = "availableQuest",
            points = { { c = 0, x = 1, y = 1 } } },
        },
      })
      return true
    end
    local ok, failure = pcall(function()
      Harness.assertTrue(ToDo.LoadTaskList())
      Harness.assertTrue(ToDo._taskListMode)
      Harness.assertEqual(1, #ToDo._taskListSteps)
      Harness.assertEqual(0, routeBuilds)
      Harness.assertEqual(1, explorerUpdates)
    end)
    ToDo.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    ToDo.RouteAnalysis.BuildRoute = oldBuildRoute
    ToDo.TaskExplorer = oldTaskExplorer
    ToDo._taskListMode, ToDo._taskListSteps = oldMode, oldSteps
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task-list navigation retains the travel model path", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
      mapPosition = { mapID = 1429, x = 0.4, y = 0.6 },
    })
    local planner = loadPlanner(game)
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldCapture = planner.WorldContext.CaptureTravel
    local oldBuild = planner.TravelTimeModel.Build
    local oldMode, oldSteps = planner._taskListMode, planner._taskListSteps
    local oldSourceTasks = planner._taskListSourceTasks
    local oldTravelTime = planner._taskListTravelTime
    local oldPath = planner.RouteOrdering.TravelPath
    local oldLegCache = planner.RouteOrdering.TravelLegCache
    local travelPath = function() return {} end
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      onComplete({
        tasks = {
          { routeKey = "travel-task", kind = "objective",
            points = { { c = 0, x = 10, y = 10 } } },
        },
        planningContext = { goalState = {} },
      })
      return true
    end
    planner.WorldContext.CaptureTravel = function() return {} end
    planner.TravelTimeModel.Build = function()
      return {
        travelTime = function() return 1 end,
        travelPath = travelPath,
      }
    end
    local ok, failure = pcall(function()
      Harness.assertTrue(planner.LoadTaskList())
      while game:RunNextTimer() do end
      Harness.assertEqual(travelPath, planner.RouteOrdering.TravelPath)
    end)
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    planner.WorldContext.CaptureTravel = oldCapture
    planner.TravelTimeModel.Build = oldBuild
    planner._taskListMode, planner._taskListSteps = oldMode, oldSteps
    planner._taskListSourceTasks = oldSourceTasks
    planner._taskListTravelTime = oldTravelTime
    planner.RouteOrdering.TravelPath = oldPath
    planner.RouteOrdering.TravelLegCache = oldLegCache
    Harness.assertTrue(ok, tostring(failure))
  end)

  local function setDiscoveredFlightPaths(nodeIDs)
    player.UnitGUID = function() return "route-order-test" end
    player.date = os.date
    local savedVariables = ToDo.RouteAnalysis.InitializeSavedVariables({})
    local nodes = {}
    for _, nodeID in ipairs(nodeIDs) do
      nodes[tostring(nodeID)] = { status = "discovered", source = "taxiMap" }
    end
    savedVariables.flightPathKnowledge = {
      ["route-order-test"] = { nodes = nodes, continents = {} },
    }
  end

  local function setCatalogRouteData(data)
    local catalog = ToDo.MasterDataCatalog
    local previousGetMapWiseData = catalog.GetMapWiseData
    catalog.GetMapWiseData = function() return data end
    return function()
      catalog.GetMapWiseData = previousGetMapWiseData
    end
  end

  Harness.test("goal quest discovery maps class and race masks", function()
    local state = { class = "Warrior", race = "Human" }
    local game = {
      UnitClass = function() return "Warrior", "WARRIOR" end,
      UnitRace = function() return "Human", "Human" end,
    }
    local libQuestieDB = {
      flavor = { expansion = "Forever" },
      Enum = {
        classKeys = { WARRIOR = 1 },
        byExpansion = { Forever = { raceKeys = { HUMAN = 1 } } },
      },
    }

    local ok, reason = ToDo.GoalQuestDiscovery.IdentityMasks(state, game, libQuestieDB)

    Harness.assertTrue(ok, reason)
    Harness.assertEqual(1, state.classMask)
    Harness.assertEqual(1, state.raceMask)
  end)

  Harness.test("goal quest discovery traces Questie prerequisite and chain links", function()
    local records = {
      [10] = { id = 10, nextQuestInChain = 11 },
      [11] = {
        id = 11,
        preQuestSingle = { 10 },
        nextQuestInChain = 20,
        exclusiveTo = { 13 },
      },
      [12] = { id = 12 },
      [13] = { id = 13 },
      [20] = {
        id = 20,
        preQuestGroup = { 11, 12 },
        childQuests = { 21 },
      },
      [21] = { id = 21, parentQuest = 20 },
    }
    local provider = {
      GetQuest = function(_, questID) return records[questID] end,
    }
    local relevant = ToDo.GoalQuestDiscovery.RelevantQuestIDs({
      goals = { { id = 1, type = ToDo.GoalModel.TYPE_QUEST, target = 20 } },
    }, {
      level = 20,
      completedQuests = { [20] = false },
    }, { records = records }, provider)

    Harness.assertTrue(relevant[10])
    Harness.assertTrue(relevant[11])
    Harness.assertTrue(relevant[12])
    Harness.assertTrue(relevant[13],
      "exclusive quest alternatives can satisfy a required group prerequisite")
    Harness.assertTrue(relevant[20])
    Harness.assertTrue(relevant[21], "parent quest discovery includes its child quests")
    Harness.assertNil(relevant[30])
  end)

  Harness.test("goal quest child hand-ins precede parent objectives", function()
    local library = {}
    for _, file in ipairs({ "GoalModel.lua", "GoalPlanner.lua", "GoalQuestDiscovery.lua" }) do
      loadAddonChunk(file, library)
    end
    local records = {
      [20] = { id = 20, questLevel = 1, childQuests = { 21 } },
      [21] = { id = 21, questLevel = 1, parentQuest = 20 },
    }
    local provider = {
      GetQuestIDs = function() return { 20, 21 } end,
      GetQuest = function(_, questID) return records[questID] end,
      EvaluatePotential = function(_, state)
        local childCompleted = state.completedQuests and state.completedQuests[21]
        return { questIDs = childCompleted and { 20 } or { 20, 21 } }
      end,
      EvaluateQuestIDs = function(_, state)
        local childAvailable = state.activeQuests and state.activeQuests[20] == true
        return {
          questIDs = childAvailable and { 21 } or {},
          records = records,
        }
      end,
    }
    local goalState = { level = 10, activeQuests = {}, completedQuests = {} }
    local routeStops = {
      {
        kind = "objective",
        questID = 20,
        questLevel = 1,
        routeKey = "quest-objective:20:1",
      },
    }
    local sources = {
      collectStarters = function(_, questIDs)
        local stops = {}
        for _, questID in ipairs(questIDs) do
          stops[#stops + 1] = {
            kind = "availableQuest",
            questID = questID,
            questLevel = 1,
            routeKey = "quest-accept:" .. tostring(questID),
          }
        end
        return stops
      end,
      attachFutureStages = function(stops)
        stops[#stops + 1] = {
          kind = "objective",
          questID = 20,
          questLevel = 1,
          routeKey = "quest-objective:20:future",
        }
        stops[#stops + 1] = {
          kind = "objective",
          questID = 21,
          questLevel = 1,
          routeKey = "quest-objective:21:1",
        }
        stops[#stops + 1] = {
          kind = "turnin",
          questID = 21,
          questLevel = 1,
          routeKey = "quest-turnin:21",
        }
        return stops
      end,
    }
    local initialAvailability = { questIDs = {}, records = records }
    local build, buildError = library.GoalQuestDiscovery.ForBuild(
      routeStops, goalState,
      { goals = { { id = 1, type = library.GoalModel.TYPE_QUEST, target = 20 } } },
      provider, initialAvailability, 10, false, sources)
    Harness.assertNotNil(build, buildError)
    Harness.assertTrue(build.relevantQuestIDs[21])
    local function requiresChildTurnin(stop)
      for _, key in ipairs(stop.requiredStopKeys or {}) do
        if key == "quest-turnin:21" then return true end
      end
      return false
    end
    Harness.assertTrue(requiresChildTurnin(routeStops[1]),
      "the existing parent objective waits for the child hand-in")
    local conditionalParentObjective
    for _, stop in ipairs(build.conditionalStops) do
      if stop.kind == "objective" and stop.questID == 20 then
        conditionalParentObjective = stop
      end
    end
    Harness.assertTrue(requiresChildTurnin(conditionalParentObjective),
      "the projected parent objective preserves the child prerequisite")

    local discovered, _, discoverError = build.discoverStops({
      level = 10,
      activeQuests = { [20] = true },
      completedQuests = {},
    }, build.initialAvailability)
    Harness.assertNotNil(discovered, discoverError)
    local childObjective, childTurnin
    for _, stop in ipairs(discovered) do
      if stop.questID == 21 and stop.kind == "objective" then childObjective = stop end
      if stop.questID == 21 and stop.kind == "turnin" then childTurnin = stop end
    end
    Harness.assertNotNil(childObjective, "the required child objective is discovered")
    Harness.assertNotNil(childTurnin, "the required child hand-in is discovered")

    local completedChildState = {
      level = 10,
      activeQuests = {},
      completedQuests = { [21] = true },
    }
    local completedRouteStops = { {
        kind = "objective",
        questID = 20,
        questLevel = 1,
        routeKey = "quest-objective:20:1",
      } }
    local completedBuild, completedError = library.GoalQuestDiscovery.ForBuild(
      completedRouteStops,
      completedChildState,
      { goals = { { id = 1, type = library.GoalModel.TYPE_QUEST, target = 20 } } },
      provider, initialAvailability, 10, false, sources)
    Harness.assertNotNil(completedBuild, completedError)
    Harness.assertFalse(requiresChildTurnin(completedRouteStops[1]),
      "completed child quests must not block parent objectives")
  end)

  Harness.test("projected quest discovery keeps a fixed planning window and fresh build state", function()
    local library = {}
    for _, file in ipairs({ "GoalModel.lua", "GoalPlanner.lua", "GoalQuestDiscovery.lua" }) do
      loadAddonChunk(file, library)
    end
    local records = {
      [10] = { questLevel = 4 }, [11] = { questLevel = 5 },
      [12] = {}, [13] = { questLevel = 4 },
    }
    local provider = {
      GetQuest = function(_, id) return records[id] end,
      GetQuestIDs = function() return { 10, 11, 12, 13 } end,
      Evaluate = function(_, state)
        return { questIDs = state.level == 2 and { 11, 12, 13 } or { 10, 13 } }
      end,
    }
    local player = { level = 1 }
    local starterReads, stageReads = 0, 0
    local sources = {
      collectStarters = function(_, ids)
        starterReads = starterReads + 1
        Harness.assertEqual(2, #ids, "Only in-window quests should be mapped")
        local stops = {}
        for _, id in ipairs(ids) do
          stops[#stops + 1] = { kind = "availableQuest", questID = id,
            questLevel = records[id].questLevel }
        end
        return stops
      end,
      attachFutureStages = function(stops)
        stageReads = stageReads + 1
        stops[#stops + 1] = {
          kind = "dungeonEntry", routeKey = "dungeon-entry:1", questID = 10, questLevel = 4,
        }
        stops[#stops + 1] = {
          kind = "objective", questID = 13, questLevel = 4,
          requiredStopKeys = { "dungeon-entry:1" },
        }
        return stops
      end,
    }
    local function newBuild()
      return library.GoalQuestDiscovery.ForBuild({}, player, { planningHorizonLevels = 3 },
        provider, { questIDs = {}, records = records }, 4, true, sources)
    end
    for pass = 1, 2 do
      local build, reason = newBuild()
      Harness.assertNotNil(build, reason)
      Harness.assertEqual(pass, starterReads)
      Harness.assertEqual(pass, stageReads)
      Harness.assertEqual("Quest levels unavailable for planning horizon (quest IDs: 12).",
        build.initialWarning)
      local rebased = build.createDiscoverStops(
        { level = 1 }, { questIDs = { 13 }, available = { [13] = true } })
      local rebasedStops = rebased({ level = 1 })
      Harness.assertEqual(13, rebasedStops[1].questID,
        "a new search uses the reconciled initial availability")
      local stops, _, discoverError, warning = build.discoverStops({ level = 2 })
      Harness.assertNotNil(stops, discoverError)
      Harness.assertEqual(3, #stops)
      Harness.assertEqual(13, stops[1].questID)
      Harness.assertEqual("dungeon-entry:1", stops[2].routeKey,
        "A shared dungeon entrance must be present even when its owning quest is locked")
      Harness.assertEqual(13, stops[3].questID)
      Harness.assertNil(warning)
      Harness.assertEqual(2, #build.discoverStops({ level = 3 }))
      Harness.assertEqual(0, #build.discoverStops({ level = 3 }))
      Harness.assertEqual(pass, starterReads)
      Harness.assertEqual(pass, stageReads)
    end
  end)

  Harness.test("static reachability finds missing and cyclic dependencies without searching", function()
    local library = {}
    loadAddonChunk("GoalQuestDiscovery.lua", library)
    local reachable, blocked = library.GoalQuestDiscovery.ReachableRouteKeys({
      { routeKey = "quest-accept:1" },
      { routeKey = "quest-turnin:1", requiredStopKeys = { "quest-accept:1" } },
    }, {
      -- 2 and 3 each need the other's hand-in (cycle); 4 needs a missing task.
      [2] = { { routeKey = "quest-turnin:2", requiredStopKeys = { "quest-turnin:3" } } },
      [3] = { { routeKey = "quest-turnin:3", requiredStopKeys = { "quest-turnin:2" } } },
      [4] = { { routeKey = "quest-turnin:4", requiredStopKeys = { "quest-turnin:99" } } },
      [5] = { { routeKey = "quest-turnin:5", pairedRequiredStopKeys = { "quest-turnin:1" },
        requiredStopKeys = { "quest-turnin:99" } } },
    })
    Harness.assertTrue(reachable["quest-turnin:1"])
    Harness.assertTrue(reachable["quest-turnin:5"], "paired keys replace required keys")
    Harness.assertNil(reachable["quest-turnin:2"])
    Harness.assertNil(reachable["quest-turnin:3"])
    Harness.assertNil(reachable["quest-turnin:4"])
    Harness.assertEqual(3, #blocked)
  end)

  Harness.test("assumed abandons reuse quest stages without changing the character", function()
    local library = {}
    for _, file in ipairs({ "GoalModel.lua", "GoalPlanner.lua", "GoalQuestDiscovery.lua",
      "QuestAvailability.lua" }) do
      loadAddonChunk(file, library)
    end
    local records = {
      [10] = { id = 10, questLevel = 1 },
      [11] = { id = 11, questLevel = 1, parentQuest = 10 },
      [12] = { id = 12, questLevel = 1, disabledByQuest = 10 },
    }
    local provider = library.QuestAvailability.New({
      GetQuest = function(_, id) return records[id] end,
      GetQuestIDs = function() return { 10, 11, 12 } end,
    })
    local state = {
      level = 10, activeQuests = { [10] = true, [11] = true },
      completedQuests = {}, questObjectives = { [10] = { { current = 0 } } },
      questReadyToTurnIn = {},
    }
    local originalAvailability = provider:Evaluate(state)
    local discovery = {
      conditionalStops = {
        { kind = "availableQuest", questID = 10, routeKey = "quest-accept:10",
          goalAvailabilityQuestID = 10, conditionalAvailabilityQuestID = 10 },
        { kind = "objective", questID = 10, routeKey = "quest-objective:10:1",
          requiredStopKeys = { "quest-accept:10" }, conditionalAvailabilityQuestID = 10 },
        { kind = "turnin", questID = 10, routeKey = "quest-turnin:10",
          requiredStopKeys = { "quest-objective:10:1" }, conditionalAvailabilityQuestID = 10 },
        { kind = "availableQuest", questID = 11, routeKey = "quest-accept:11",
          goalAvailabilityQuestID = 11, conditionalAvailabilityQuestID = 11 },
        { kind = "objective", questID = 11, routeKey = "quest-objective:11:1",
          requiredStopKeys = { "quest-accept:11" }, conditionalAvailabilityQuestID = 11 },
        { kind = "availableQuest", questID = 12, routeKey = "quest-accept:12",
          goalAvailabilityQuestID = 12, conditionalAvailabilityQuestID = 12 },
      },
      affectedQuestIDs = function(id)
        return id == 10 and { 10, 11, 12 } or { 11 }
      end,
      createDiscoverStops = function() return function() return {} end end,
      unmappedByQuest = {},
    }
    local snapshot = {
      tasks = {
        { kind = "objective", questID = 10, routeKey = "quest-objective:10:1" },
        { kind = "turnin", questID = 10, routeKey = "quest-turnin:10" },
        { kind = "objective", questID = 11, routeKey = "quest-objective:11:1" },
      },
      planningContext = {
        goalState = state, discovery = discovery,
        availableQuestProjection = { provider = provider, availability = originalAvailability },
      },
    }
    local projected, accepted, rejected = library.GoalQuestDiscovery.ProjectAbandons(
      snapshot, { { questID = 10 }, { questID = 11 } })
    Harness.assertNotNil(projected, accepted)
    Harness.assertEqual(1, #accepted, "a child that cannot be reaccepted is not assumed")
    Harness.assertEqual(10, accepted[1].questID)
    Harness.assertEqual(11, rejected[1].questID)
    Harness.assertTrue(state.activeQuests[10], "actual character state remains unchanged")
    Harness.assertNil(projected.planningContext.goalState.activeQuests[10])
    Harness.assertTrue(projected.planningContext.goalState.activeQuests[11])
    Harness.assertTrue(projected.planningContext.availableQuestProjection.availability.available[12],
      "other quests are reevaluated when an assumed abandon changes prerequisites")
    local byKey = {}
    for _, task in ipairs(projected.tasks) do byKey[task.routeKey] = task end
    Harness.assertNotNil(byKey["quest-accept:10"])
    Harness.assertEqual("quest-accept:10", byKey["quest-objective:10:1"].requiredStopKeys[1])
    Harness.assertEqual("quest-objective:10:1", byKey["quest-turnin:10"].requiredStopKeys[1])
    Harness.assertNil(byKey["quest-objective:10:1"].conditional)
    Harness.assertNotNil(byKey["quest-objective:11:1"])
    Harness.assertNotNil(byKey["quest-accept:12"], "newly available quests enter the initial task set")
    local locked, lockedAccepted = library.GoalQuestDiscovery.ProjectAbandons(
      snapshot, { { questID = 10 }, { questID = 11 } }, { allowLocked = true })
    Harness.assertNotNil(locked)
    Harness.assertEqual(2, #lockedAccepted, "actual removals retain temporarily locked stages")
    Harness.assertFalse(locked.planningContext.availableQuestProjection.availability.available[11])
    local lockedPickup
    for _, task in ipairs(locked.tasks) do
      if task.routeKey == "quest-accept:11" then lockedPickup = task end
    end
    Harness.assertEqual(11, Harness.assertNotNil(lockedPickup).goalAvailabilityQuestID,
      "the child pickup stays availability-gated until its parent is active")
    discovery.unmappedByQuest[10] = true
    local unchanged, noAccepted, missing = library.GoalQuestDiscovery.ProjectAbandons(
      snapshot, { { questID = 10 } })
    Harness.assertEqual(snapshot, unchanged)
    Harness.assertEqual(0, #noAccepted)
    Harness.assertEqual(10, missing[1].questID)
  end)

  Harness.test("abandon suggestions are not assumed; a confirmed abandon updates Target Goals", function()
    local function runCase(duringSearch)
    local quests = {
      [271] = { title = "Held quest" },
      [272] = { title = "Nearby quest" },
    }
    for id = 1001, 1038 do quests[id] = { title = "Other quest" } end
    local game = fixtures.FakeWoWClient.new({
      quests = quests,
      questObjectives = {
        [271] = { [1] = { current = 0, required = 2, complete = false } },
        [272] = { [1] = { current = 0, required = 1, complete = false } },
      },
    })
    local widgets = installFakeUI(game)
    local captured
    local namespace = setmetatable({}, {
      __newindex = function(target, key, value)
        if key == "AttachPlannerWindows" then
          local attach = value
          value = function(windows, read, actions)
            captured = { windows = windows, read = read, actions = actions }
            return attach(windows, read, actions)
          end
        end
        rawset(target, key, value)
      end,
    })
    local planner = loadPlanner(game, namespace)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    loadAddonChunk("QuestAvailability.lua", planner)
    loadAddonChunk("TaskActionSimulator.lua", planner)
    loadAddonChunk("TaskExplorer.lua", planner)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    local settings = planner.RouteAnalysis.InitializeSavedVariables()
    settings.planTarget = { mode = "allTasks" }
    planner.RouteStaleness.Clear()
    game.UnitXP = function() return 0 end
    game.UnitXPMax = function() return planner.QuestXPProjection.XPToNextLevel(game.level) end
    game.GetMaxPlayerLevel = function() return 60 end
    planner.WorldContext.Player = function() return { c = 0, x = 0, y = 0 } end
    planner.WorldContext.CaptureTravel = function() return {} end
    planner.CharacterSnapshot.Capture = function()
      local state = game.actionState
      return {
        level = state.level, quests = state.activeQuests,
        completedQuests = state.completedQuests, questObjectives = state.questObjectives,
        questReadyToTurnIn = state.questReadyToTurnIn, bags = state.bagItems,
        xpState = planner.QuestXPProjection.CreateState(
          state.level, 0, planner.QuestXPProjection.XPToNextLevel(state.level), 60),
      }
    end
    planner.TravelTimeModel.Build = function()
      return { travelTime = function(from, to) return math.abs(to.x - from.x) end,
        travelPath = function() return {} end,
        closestStopPointForState = function(stop) return stop.points[1] end }
    end
    planner.HearthstoneAvailability.IsReady = function() return false end
    planner.QuestieSources.QuestStarterPoints = function(_, id)
      if id == 271 then
        return { { c = 0, x = 0, y = 0, locationEntityType = "npc", targetName = "Giver" } }
      end
      return {}
    end
    local sourceReads = 0
    planner.RouteSourceCache.Get = function()
      sourceReads = sourceReads + 1
      error("cached quest stages must not recollect sources")
    end
    local records = { [271] = { id = 271, questLevel = 1 },
      [272] = { id = 272, questLevel = 1 } }
    local provider = planner.QuestAvailability.New({
      GetQuest = function(_, id) return records[id] end,
      GetQuestIDs = function() return { 271, 272 } end,
    })
    planner.QuestAvailability.FromPorts = function() return provider end
    local starter = { c = 0, x = 0, y = 0 }
    local far = { c = 0, x = 1000, y = 0 }
    local near = { c = 0, x = 20, y = 0 }
    local stages = {
      { kind = "availableQuest", questID = 271, questTitle = "Held quest",
        routeKey = "quest-accept:271", goalAvailabilityQuestID = 271,
        conditionalAvailabilityQuestID = 271, points = { starter } },
      { kind = "objective", questID = 271, questObjectiveIndex = 1,
        routeKey = "quest-objective:271:1", objectiveCurrent = 0, objectiveRequired = 2,
        futureQuestStage = true, futureUntilAccepted = true, plannedForAvailableQuestID = 271,
        conditionalAvailabilityQuestID = 271, requiredStopKeys = { "quest-accept:271" },
        points = { far } },
      { kind = "turnin", questID = 271, routeKey = "quest-turnin:271",
        futureQuestStage = true, futureUntilAccepted = true, plannedForAvailableQuestID = 271,
        conditionalAvailabilityQuestID = 271, requiredStopKeys = { "quest-objective:271:1" },
        questXPBase = 0, points = { starter } },
    }
    local state = planner.RouteSourceCache.Clone(game.actionState)
    state.simulationReady = true
    state.captureAvailability = { completedQuests = true, bagItems = true }
    state.xpState = planner.QuestXPProjection.CreateState(
      state.level, 0, planner.QuestXPProjection.XPToNextLevel(state.level), 60)
    local availability = provider:Evaluate(state)
    local discovery = {
      conditionalStops = stages, recoveryStops = stages, requiredChildQuestIDs = {},
      initialAvailability = availability, affectedQuestIDs = function(id) return { id } end,
      evaluateQuestIDs = function(value, ids) return provider:EvaluateQuestIDs(value, ids) end,
      createDiscoverStops = function(_, initial)
        return function() return {}, initial or availability end
      end,
    }
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID) or {}) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    local snapshot = planner.RoutePlannerInputSnapshot.Set({
      tasks = {
        { kind = "objective", questID = 271, questTitle = "Held quest",
          questObjectiveIndex = 1, routeKey = "quest-objective:271:1",
          objectiveCurrent = 0, objectiveRequired = 2, points = { far } },
        { kind = "turnin", questID = 271, questTitle = "Held quest",
          routeKey = "quest-turnin:271", futureTurnIn = true, questXPBase = 0, points = { starter } },
        { kind = "objective", questID = 272, questTitle = "Nearby quest",
          questObjectiveIndex = 1, routeKey = "quest-objective:272:1",
          objectiveCurrent = 0, objectiveRequired = 1, points = { near } },
      },
      filters = filters,
      planningContext = {
        goalSearchEnabled = true, allTasksTarget = true, goalPlan = { goals = {} },
        goalState = state, initialXPState = state.xpState, conditionalTasks = stages,
        discovery = discovery, availableQuestProjection = { provider = provider, availability = availability },
        settings = settings, origin = starter,
      },
    })
    local projected, assumed, warning = planner.TaskExplorer.ProjectRecommendedAbandons(snapshot)
    Harness.assertNotNil(projected, warning)
    Harness.assertEqual(1, #assumed)
    Harness.assertNotNil(snapshot.planningContext.goalState.activeQuests[271])
    local search = planner.GoalPlanner.SearchRouteWithExclusions
    local searches = {}
    planner.GoalPlanner.SearchRouteWithExclusions = function(tasks, plan, starting, origin, travel, options)
      local pickup
      for _, task in ipairs(tasks) do if task.routeKey == "quest-accept:271" then pickup = true end end
      searches[#searches + 1] = { held = starting.activeQuests[271] ~= nil, pickup = pickup == true }
      if duringSearch and #searches == 1 then coroutine.yield("Searching") end
      return search(tasks, plan, starting, origin, travel, options)
    end
    local function runTimers(done)
      for _ = 1, 300 do
        if done() then break end
        if not game:RunNextTimer() then break end
      end
    end
    local function routeOrder()
      local order = {}
      for index, step in ipairs(captured.read.Route()) do order[step.routeKey] = index end
      return order
    end
    local function abandon()
      game.actionState.activeQuests[271] = nil
      game.actionState.questObjectives[271] = nil
      game.quests = game.actionState.activeQuests
      planner.HandleAddonEvent("QUEST_LOG_UPDATE")
    end
    local function assertTargetGoalsUpdated()
      local updated = planner.RoutePlannerInputSnapshot.Get()
      Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
      Harness.assertNil(updated.planningContext.goalState.activeQuests[271])
      local pickup
      for _, task in ipairs(updated.tasks) do
        if task.routeKey == "quest-accept:271" then pickup = task end
      end
      Harness.assertNotNil(pickup, "the confirmed abandon adds the cached pickup to Target Goals")
      return updated
    end
    captured.windows.CreateWindow()
    planner.HandleAddonEvent("QUEST_LOG_UPDATE")
    captured.actions.BuildRoute(false, true, "Task Explorer", snapshot)
    if duringSearch then
      runTimers(function() return #searches > 0 end)
      Harness.assertTrue(captured.windows.frame.buildingRoute)
      abandon()
      assertTargetGoalsUpdated()
      runTimers(function() return not captured.windows.frame.buildingRoute end)
      Harness.assertEqual(0, sourceReads, "the removal must not rescan quest sources")
      return
    end
    runTimers(function() return not captured.windows.frame.buildingRoute end)
    Harness.assertEqual(1, #searches)
    Harness.assertTrue(searches[1].held, "the search plans with the quest still held")
    Harness.assertFalse(searches[1].pickup, "a held quest is never picked up again")
    local order = routeOrder()
    Harness.assertNil(order["quest-accept:271"], "the route does not ask to re-pick up the quest")
    Harness.assertNotNil(order["quest-objective:271:1"], "the held quest is completed as-is")
    Harness.assertNil(captured.read.Route().assumedAbandons)
    for _, widget in ipairs(widgets) do
      Harness.assertFalse(widget.shown and type(widget.text) == "string"
        and widget.text:find("assume", 1, true) ~= nil,
        "the route shows no abandon assumption: " .. tostring(widget.text))
    end
    abandon()
    local updated = assertTargetGoalsUpdated()
    Harness.assertStringContains(tostring(planner.RouteStaleness.GetReason()), "abandoned")
    local started, reason = planner.RouteAnalysis.BuildRoute(updated)
    Harness.assertTrue(started, tostring(reason))
    runTimers(function() return #searches > 1 and not captured.windows.frame.buildingRoute end)
    Harness.assertEqual(2, #searches)
    Harness.assertFalse(searches[2].held)
    Harness.assertTrue(searches[2].pickup, "after the abandon the rebuilt search may pick it up")
    order = routeOrder()
    Harness.assertNotNil(order["quest-accept:271"])
    Harness.assertTrue(order["quest-accept:271"] < order["quest-objective:271:1"])
    game:ApplyAction({ type = "acceptQuest", questID = 271,
      quest = { title = "Held quest" },
      objectives = { [1] = { current = 0, required = 2, complete = false } } })
    planner.HandleAddonEvent("QUEST_ACCEPTED", 271)
    runTimers(function() return not captured.windows.frame.buildingRoute end)
    Harness.assertEqual(2, #searches, "reacceptance reconciles without a new search")
    Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
    Harness.assertNil(routeOrder()["quest-accept:271"])
    Harness.assertEqual(0, sourceReads, "abandon and reacceptance must not rescan quest sources")
    end
    runCase(false)
    runCase(true)
  end)

  Harness.test("projected quest discovery shortlists quests by required player level", function()
    local library = {}
    for _, file in ipairs({
      "GoalModel.lua", "GoalPlanner.lua", "GoalQuestDiscovery.lua", "QuestAvailability.lua",
    }) do
      loadAddonChunk(file, library)
    end
    local questIDs = { 12, 10, 11 }
    local records = {
      [10] = { id = 10, questLevel = 4 },
      [11] = { id = 11, questLevel = 4, requiredLevel = 1, preQuestSingle = { 10 } },
      [12] = { id = 12, questLevel = 2, requiredLevel = "3", preQuestSingle = { 10 } },
    }
    for id = 13, 112 do
      questIDs[#questIDs + 1] = id
      records[id] = { id = id, questLevel = 4, requiredLevel = 4 }
    end
    -- Unrelated to quest 10, so completing 10 must not re-evaluate it.
    questIDs[#questIDs + 1] = 113
    records[113] = { id = 113, questLevel = 4, requiredLevel = 1, preQuestSingle = { 999 } }
    local provider = library.QuestAvailability.New({
      GetQuest = function(_, id) return records[id] end,
      GetQuestIDs = function() return questIDs end,
    })
    local evaluatedIDs = {}
    local evaluateIDs = provider.EvaluateQuestIDs
    function provider:EvaluateQuestIDs(state, ids)
      evaluatedIDs[#evaluatedIDs + 1] = ids
      return evaluateIDs(self, state, ids)
    end
    local sources = {
      collectStarters = function(_, ids)
        local stops = {}
        for _, id in ipairs(ids) do
          stops[#stops + 1] = { kind = "availableQuest", questID = id,
            questLevel = records[id].questLevel }
        end
        return stops
      end,
      attachFutureStages = function(stops) return stops end,
    }
    local player = { level = 1 }
    local build, buildError = library.GoalQuestDiscovery.ForBuild(
      { { kind = "availableQuest", questID = 10, questLevel = 4 } },
      player, { planningHorizonLevels = 3 }, provider, provider:Evaluate(player), 4, true, sources)
    Harness.assertNotNil(build, buildError)

    local function discover(state, previous)
      local stops, availability, discoverError = build.discoverStops(state, previous)
      Harness.assertNotNil(stops, discoverError)
      return stops, availability
    end
    local stops, accepted = discover({ level = 1, activeQuests = { [10] = true } },
      build.initialAvailability)
    Harness.assertEqual(0, #stops)
    local completed = { [10] = true }
    local unlocked
    stops, unlocked = discover({ level = 1, completedQuests = completed }, accepted)
    Harness.assertEqual(1, #stops)
    Harness.assertEqual(11, stops[1].questID)
    Harness.assertEqual(3, #evaluatedIDs[1], "Above-level quests must not reach eligibility evaluation.")
    local reevaluated = {}
    for _, id in ipairs(evaluatedIDs[2]) do reevaluated[id] = true end
    Harness.assertTrue(reevaluated[10] and reevaluated[11] and not reevaluated[113],
      "Same-level branches should re-evaluate only quests that read the changed quest.")

    -- A different branch reaches level 3 without satisfying the prerequisite.
    stops = discover({ level = 3 }, build.initialAvailability)
    Harness.assertEqual(0, #stops)
    stops = discover({ level = 3, completedQuests = completed }, unlocked)
    Harness.assertEqual(1, #stops)
    Harness.assertEqual(12, stops[1].questID)

    for attempt = 1, 2 do
      local freshDiscover = build.createDiscoverStops()
      local freshStops, _, freshError = freshDiscover(
        { level = 1, completedQuests = completed }, build.initialAvailability)
      Harness.assertNotNil(freshStops, freshError)
      Harness.assertEqual(1, #freshStops, "each route build gets a fresh discovery session")
      Harness.assertEqual(11, freshStops[1].questID)
    end
    Harness.assertEqual(3, #evaluatedIDs[5], "a fresh session evaluates its full shortlist")
  end)

  Harness.test("projected discovery caches spell and reputation eligibility separately", function()
    local library = {}
    for _, file in ipairs({
      "GoalModel.lua", "GoalPlanner.lua", "GoalQuestDiscovery.lua", "QuestAvailability.lua",
    }) do
      loadAddonChunk(file, library)
    end
    local records = {
      [10] = { id = 10, questLevel = 4, requiredSpell = 123 },
      [11] = { id = 11, questLevel = 4, requiredMinRep = { 42, 1000 } },
    }
    local provider = library.QuestAvailability.New({
      GetQuest = function(_, id) return records[id] end,
      GetQuestIDs = function() return { 10, 11 } end,
    })
    local sources = {
      collectStarters = function(_, ids)
        local stops = {}
        for _, id in ipairs(ids) do
          stops[#stops + 1] = { kind = "availableQuest", questID = id, questLevel = 4 }
        end
        return stops
      end,
      attachFutureStages = function(stops) return stops end,
    }
    local state = { level = 1, knownSpells = {}, reputation = {} }
    local build, err = library.GoalQuestDiscovery.ForBuild({}, state,
      { planningHorizonLevels = 3 }, provider, provider:Evaluate(state), 4, true, sources)
    Harness.assertNotNil(build, err)
    local stops, availability = build.discoverStops({
      level = 1, knownSpells = { [123] = true }, reputation = {},
    })
    Harness.assertEqual(1, #stops)
    Harness.assertTrue(availability.available[10])
    stops, availability = build.discoverStops({
      level = 1, knownSpells = {}, reputation = { [42] = 1000 },
    })
    Harness.assertEqual(1, #stops)
    Harness.assertTrue(availability.available[11])
    Harness.assertFalse(availability.available[10] == true)
  end)

  Harness.test("Target Goals lists quests excluded before the search", function()
    local library = {}
    for _, file in ipairs({
      "GoalModel.lua", "GoalPlanner.lua", "GoalQuestDiscovery.lua", "QuestAvailability.lua",
    }) do
      loadAddonChunk(file, library)
    end
    local records = {
      [10] = { id = 10, questLevel = 4, name = "Broken chain" },
      [11] = { id = 11, questLevel = 4, name = "Fine quest" },
    }
    local provider = library.QuestAvailability.New({
      GetQuest = function(_, id) return records[id] end,
      GetQuestIDs = function() return { 10, 11 } end,
    })
    local sources = {
      collectStarters = function(_, ids)
        local stops = {}
        for _, id in ipairs(ids) do
          stops[#stops + 1] = {
            kind = "availableQuest", questID = id, questLevel = 4,
            questTitle = records[id].name, routeKey = "quest-accept:" .. id,
            -- Quest 10 needs a task that no source provides.
            requiredStopKeys = id == 10 and { "quest-turnin:999" } or nil,
          }
        end
        return stops
      end,
      attachFutureStages = function(stops) return stops end,
    }
    local state = { level = 1, knownSpells = {}, reputation = {} }
    -- Both quests are future discoveries, not currently available.
    local build, err = library.GoalQuestDiscovery.ForBuild({}, state,
      { planningHorizonLevels = 3 }, provider, { questIDs = {} }, 4, true, sources)
    Harness.assertNotNil(build, err)
    Harness.assertEqual(1, #build.unplannableQuests)
    Harness.assertEqual(10, build.unplannableQuests[1].questID)

    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    loadAddonChunk("TaskExplorer.lua", planner)
    local rows = planner.TaskExplorer.PreSearchExclusionRows({
      tasks = { {
        kind = "availableQuest", questID = 11, questTitle = "Fine quest",
        exclusiveAlternatives = { { questID = 12, questTitle = "Rival quest" } },
      } },
      planningContext = { discovery = build },
    })
    Harness.assertEqual(2, #rows)
    Harness.assertEqual("Broken chain", rows[1].quest)
    Harness.assertEqual("Excluded · cannot be planned", rows[1].statusText)
    Harness.assertTrue(rows[1].plannerDetails:find("quest-turnin:999", 1, true) ~= nil)
    Harness.assertEqual("Rival quest", rows[2].quest)
    Harness.assertEqual("Excluded · exclusive choice", rows[2].statusText)
    -- Right-click offers choosing the excluded alternative.
    Harness.assertEqual(12, rows[2].plannerTask.exclusiveAlternatives[1].questID)
  end)

  Harness.test("headless route snapshot restores addon state after building", function()
    local settings = {
      goalFilters = noQuestGoalFilters(),
      availableQuestBlacklist = {},
    }
    local previousDB = player.FlowUpPlannerDB
    local previousHeadless = ToDo._headlessRouteBuild
    local snapshot, snapshotError = ToDo.RouteAnalysis.BuildSnapshot(settings)

    Harness.assertTrue(type(snapshot) == "table", tostring(snapshotError))
    Harness.assertEqual("cleared-no-sources", snapshot.status)
    Harness.assertEqual(0, #snapshot.route)
    Harness.assertEqual(0, #snapshot.unmapped)
    Harness.assertEqual(previousDB, player.FlowUpPlannerDB)
    Harness.assertEqual(previousHeadless, ToDo._headlessRouteBuild)
  end)

  Harness.test("headless planner-input capture publishes the prepared task list", function()
    local service = ToDo.RoutePlannerInputSnapshot
    local previousSnapshot = service.current
    local previousRevision = service.revision
    local previousReason = service.reason
    local previousStaleReason = service.staleReason
    local snapshot, snapshotError = ToDo.RouteAnalysis.BuildPlannerInputSnapshot({
      goalFilters = noQuestGoalFilters(),
      availableQuestBlacklist = {},
    })
    local published = service.Get()
    local publishedTaskCount = type(published) == "table"
      and type(published.tasks) == "table" and #published.tasks or nil
    local taskCount = type(snapshot) == "table"
      and type(snapshot.tasks) == "table" and #snapshot.tasks or nil
    local warnings = type(snapshot) == "table" and snapshot.warnings
    Harness.assertTrue(service.MarkStale("Quest state changed"))
    Harness.assertEqual("Quest state changed", service.staleReason)
    service.Set(snapshot, false)
    Harness.assertNil(service.staleReason, "loading a new snapshot clears its stale marker")

    service.current = previousSnapshot
    service.revision = previousRevision
    service.reason = previousReason
    service.staleReason = previousStaleReason

    Harness.assertTrue(type(snapshot) == "table", tostring(snapshotError))
    Harness.assertEqual(0, taskCount)
    Harness.assertEqual(taskCount, publishedTaskCount)
    Harness.assertTrue(type(warnings) == "table")
  end)

  Harness.test("mapping preflight reports unresolved sources before route ordering", function()
    local summary, message = ToDo.RouteAnalysis.BuildMappingPreflight(
      { { kind = "objective" }, { kind = "turnin" } },
      {
        {
          title = "Quest objectives",
          items = {
            {
              title = "Missing objective",
              task = { kind = "objective", questID = 501 },
            },
          },
        },
        {
          title = "Available quests",
          items = {
            {
              title = "Missing pickup",
              task = { kind = "availableQuest", questID = 502 },
            },
          },
        },
      })

    Harness.assertEqual("unresolved", summary.status)
    Harness.assertEqual(2, summary.mappedTaskCount)
    Harness.assertEqual(2, summary.unmappedTaskCount)
    Harness.assertEqual(1, summary.unmappedBySource["Quest objectives"])
    Harness.assertEqual(1, summary.unmappedBySource["Available quests"])
    Harness.assertStringContains(message, "Starting route ordering")
    Harness.assertStringContains(message, "Quest objectives: 1")
    Harness.assertStringContains(message, "Available quests: 1")

    local mappedSummary, mappedMessage =
      ToDo.RouteAnalysis.BuildMappingPreflight({ { kind = "objective" } }, {})
    Harness.assertEqual("ready", mappedSummary.status)
    Harness.assertEqual(1, mappedSummary.mappedTaskCount)
    Harness.assertEqual(0, mappedSummary.unmappedTaskCount)
    Harness.assertStringContains(mappedMessage, "preflight complete")

    local warningSummary, warningMessage =
      ToDo.RouteAnalysis.BuildMappingPreflight({}, {
        {
          title = "Available quests",
          items = {
            { title = "Starter source warning", reason = "Book-giver data unavailable." },
          },
        },
      })
    Harness.assertEqual("ready", warningSummary.status)
    Harness.assertEqual(0, warningSummary.unmappedTaskCount)
    Harness.assertNil(warningSummary.unmappedBySource["Available quests"])
    Harness.assertStringContains(warningMessage, "preflight complete")
  end)

  Harness.test("headless route snapshot clears when the selected goal is already met", function()
    local snapshot, snapshotError = ToDo.RouteAnalysis.BuildSnapshot({
      goalFilters = noQuestGoalFilters(),
      routeDisplays = {
        blizzardWaypoint = false,
        mapWiseRoute = false,
        tomTomArrow = false,
      },
      goalPlan = {
        goals = {
          { id = 1, type = ToDo.GoalModel.TYPE_LEVEL, target = player.level },
        },
      },
    })

    Harness.assertTrue(type(snapshot) == "table", tostring(snapshotError))
    Harness.assertEqual("cleared-goals", snapshot.status)
    Harness.assertEqual(0, #snapshot.route)
    Harness.assertStringContains(snapshot.message, "already reached")
    Harness.assertEqual("reachLevel", snapshot.settings.planTarget.mode)
    Harness.assertEqual(player.level, snapshot.settings.planTarget.level)
  end)

  Harness.test("route evaluation orders only when task or planning state changed", function()
    local signature = ToDo.RouteEventTraceState.RoutePlanningInputSignature
    local decision = ToDo.RouteEventTraceState.RouteRefreshDecision
    local inputs = {
      origin = { c = 0, x = 1, y = 2 },
      routeObjective = "travelTime",
      hearthstoneDestination = { c = 0, x = 3, y = 4 },
    }
    local previousSignature = signature(inputs)
    local previous = {
      { kind = "objective", questID = 101, point = { c = 0, x = 10, y = 20 } },
    }
    previous.routePlanningInputSignature = previousSignature

    local unchanged, unchangedReason = decision(previous, {
      { kind = "objective", questID = 101, point = { c = 0, x = 10, y = 20 } },
    }, previousSignature, signature(inputs), false)
    Harness.assertEqual("unchanged", unchanged)
    Harness.assertEqual("task sources and route inputs are unchanged", unchangedReason)

    local pointChanged, pointReason = decision(previous, {
      { kind = "objective", questID = 101, point = { c = 0, x = 11, y = 20 } },
    }, previousSignature, signature(inputs), false)
    Harness.assertEqual("rebuild", pointChanged)
    Harness.assertEqual("route task state changed", pointReason)

    local movedInputs = {
      origin = { c = 0, x = 2, y = 2 },
      routeObjective = inputs.routeObjective,
      hearthstoneDestination = inputs.hearthstoneDestination,
    }
    local originChanged, originReason = decision(previous, {
      { kind = "objective", questID = 101, point = { c = 0, x = 10, y = 20 } },
    }, previousSignature, signature(movedInputs), false)
    Harness.assertEqual("rebuild", originChanged)
    Harness.assertEqual("route planning inputs changed", originReason)

    local xpInputs = {
      origin = inputs.origin,
      routeObjective = "xpPerTravelTime",
      hearthstoneDestination = inputs.hearthstoneDestination,
      xpState = { level = 20, xp = 100, maxLevel = 60 },
    }
    local xpChanged = {
      origin = inputs.origin,
      routeObjective = "xpPerTravelTime",
      hearthstoneDestination = inputs.hearthstoneDestination,
      xpState = { level = 20, xp = 101, maxLevel = 60 },
    }
    Harness.assertFalse(signature(xpInputs) == signature(xpChanged))
  end)

  local origin = { c = 0, x = 0, y = 0, name = "origin" }
  local first = { c = 0, x = 100, y = 0, name = "first" }
  local second = { c = 0, x = 200, y = 0, name = "second" }
  local planner = {}

  local function makeStops()
    return {
      {
        kind = "objective",
        questTitle = "First objective",
        points = { first },
      },
      {
        kind = "objective",
        questTitle = "Second objective",
        points = { second },
      },
    }
  end

  local function baseTravelTime(from, to)
    if from == origin and to == first then return 1 end
    if from == origin and to == second then return 10 end
    return 5
  end

  Harness.test("quest-related task rows expose their related quest IDs", function()
    local getQuestID = ToDo.QuestOpening.QuestIDForStep
    Harness.assertEqual(7001, getQuestID({ questID = 7001 }))
    Harness.assertEqual(7002, getQuestID({ bookQuestID = 7002 }))
    Harness.assertEqual(7003, getQuestID({
      kind = "bookTurnIn",
      bookTasks = {
        { questID = 7003 },
        { questID = 7004 },
      },
    }))
    Harness.assertNil(getQuestID({ kind = "flightPath" }))
  end)

  Harness.test("quest task mouseover tooltip shows the related quest ID", function()
    local oldTooltip = player.GameTooltip
    local tooltip = { lines = {} }
    function tooltip:SetOwner(owner, anchor)
      self.owner = owner
      self.anchor = anchor
    end
    function tooltip:AddLine(text) self.lines[#self.lines + 1] = text end
    function tooltip:Show() self.shown = true end
    player.GameTooltip = tooltip

    local cases = {
      { { kind = "objective", questID = 7001 }, 7001 },
      { { kind = "turnin", questID = 7002 }, 7002 },
      { { kind = "availableQuest", questID = 7003 }, 7003 },
      {
        { kind = "bookTurnIn", bookTasks = { { questID = 7004 } } },
        7004,
      },
    }
    for _, case in ipairs(cases) do
      local owner = {}
      tooltip.lines = {}
      tooltip.shown = false
      Harness.assertTrue(ToDo.QuestOpening.ShowStepTooltip(owner, case[1]))
      Harness.assertEqual(owner, tooltip.owner)
      Harness.assertEqual("ANCHOR_RIGHT", tooltip.anchor)
      Harness.assertEqual("Quest ID: " .. tostring(case[2]), tooltip.lines[1])
      Harness.assertTrue(tooltip.shown)
    end

    player.GameTooltip = oldTooltip
  end)

  Harness.test("opening a flight master records the current node as discovered", function()
    player.Enum = {
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    player.C_TaxiMap = {
      GetAllTaxiNodes = function(mapID)
        if mapID == 1414 then
          return {
            { nodeID = 9001, name = "Visited master", state = 0 },
            { nodeID = 9005, name = "Unreachable path", state = 2 },
          }
        end
        return {}
      end,
    }
    local profile = { nodes = {}, continents = {}, mapExploration = {} }
    local _, _, snapshots, statusChanged =
      ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot(profile)

    Harness.assertEqual(1, snapshots)
    Harness.assertTrue(statusChanged)
    Harness.assertEqual("discovered", profile.nodes["9001"].status)
    Harness.assertEqual("taxiMap", profile.nodes["9001"].source)
    Harness.assertEqual(2,
      profile.continents["1414"].masters["9001"].states["9005"],
      "the flight-master state snapshot is saved for reuse after reload")

    local _, _, _, repeatedStatusChange =
      ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot(profile)
    Harness.assertFalse(repeatedStatusChange)
  end)

  Harness.test("legacy current taxi slot records its node as discovered", function()
    player.GetTaxiMapID = function() return 1414 end
    player.NumTaxiNodes = function() return 2 end
    player.TaxiNodeGetType = function(slot)
      return slot == 2 and "CURRENT" or "REACHABLE"
    end
    player.Enum = {
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    player.C_TaxiMap = {
      GetAllTaxiNodes = function(mapID)
        if mapID == 1414 then
          return {
            { nodeID = 9002, slotIndex = 2, state = 2 },
            { nodeID = 9003, slotIndex = 1, state = 1 },
          }
        end
        return {}
      end,
    }
    local profile = { nodes = {}, continents = {}, mapExploration = {} }
    local _, _, snapshots, statusChanged =
      ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot(profile)

    Harness.assertEqual(1, snapshots)
    Harness.assertTrue(statusChanged)
    Harness.assertEqual("discovered", profile.nodes["9002"].status)
    Harness.assertEqual("taxiMap", profile.nodes["9002"].source)
  end)

  Harness.test("taxi-map open evidence persists its current node as discovered", function()
    local game = fixtures.FakeWoWClient.new()
    game.GetTaxiMapID = function() return 1415 end
    game.C_TaxiMap = {
      GetAllTaxiNodes = function() return {} end,
    }
    local mapwise = {
      RoutePlanner = {
        Data = function()
          return { nodes = {}, flights = {} }
        end,
      },
    }
    local previousWow = ToDo.Ports.Get("wow")
    local previousMapWise = ToDo.Ports.Get("mapwise")
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", mapwise)
    local profile = { nodes = {}, continents = {}, mapExploration = {} }
    local ok, changed, _, _, _, currentNodeIDs = pcall(function()
      return ToDo.FlightPathKnowledge.CaptureForProfile(profile, "TAXIMAP_OPENED", {
        currentNodes = { { nodeID = 9004, name = "Current master" } },
      })
    end)
    ToDo.Ports.Set("wow", previousWow)
    ToDo.Ports.Set("mapwise", previousMapWise)

    Harness.assertTrue(ok, tostring(changed))
    Harness.assertTrue(changed)
    Harness.assertEqual("discovered", profile.nodes["9004"].status)
    Harness.assertEqual("taxiMap", profile.nodes["9004"].source)
    Harness.assertEqual("9004", currentNodeIDs[1])
    Harness.assertEqual(0,
      profile.continents["1415"].masters["9004"].states["9004"])
    Harness.assertEqual("Current master",
      profile.continents["1415"].masters["9004"].nodes["9004"].name)
  end)

  Harness.test("current taxi-master status clears stale Booty Bay knowledge", function()
    Harness.assertTrue(type(ToDo.FlightPathKnowledge.CollectStopsForProfile) == "function",
      "flight-path collection must be injectable for realistic regression tests")
    Harness.assertTrue(type(ToDo.FlightPathKnowledge.CaptureForProfile) == "function",
      "flight-map capture must be injectable for realistic regression tests")
    local game = fixtures.FakeWoWClient.new({
      faction = "Alliance",
      position = { mapID = 1434, x = 0.3, y = 0.7, zone = "Stranglethorn Vale" },
    })
    game.GetRealmPVPType = function() return "pvp" end
    game.GetTaxiMapID = function() return 1434 end
    game.Enum = {
      FlightPathFaction = { Neutral = 0, Horde = 1, Alliance = 2 },
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    local taxiNodeMapQueries, taxiSnapshotQueries = 0, 0
    game.C_TaxiMap = {
      GetTaxiNodesForMap = function(mapID)
        taxiNodeMapQueries = taxiNodeMapQueries + 1
        if mapID ~= 1434 then return {} end
        return {
          { nodeID = 18, name = "Booty Bay, Stranglethorn", faction = "H", isUndiscovered = true },
          { nodeID = 19, name = "Booty Bay, Stranglethorn", faction = "A", isUndiscovered = false },
        }
      end,
      GetAllTaxiNodes = function(mapID)
        taxiSnapshotQueries = taxiSnapshotQueries + 1
        if mapID == 1434 then
          return {
            { nodeID = 19, name = "Booty Bay, Stranglethorn", state = 0, slotIndex = 1 },
          }
        end
        return {}
      end,
    }

    local mapwise = {
      RoutePlanner = {
        Data = function()
          return {
            nodes = {
              [18] = {
                n = "Booty Bay, Stranglethorn", c = 0, x = -14444.3, y = 509.6,
                f = "H", z = "Stranglethorn Vale",
              },
              [19] = {
                n = "Booty Bay, Stranglethorn", c = 0, x = -14473.0, y = 464.1,
                f = "A", z = "Stranglethorn Vale",
              },
            },
            flights = {},
          }
        end,
      },
    }
    local taxiNode18 = {
      nodeID = 18,
      name = "Booty Bay, Stranglethorn",
      faction = 1,
      locations = { { mapID = 1434, mapName = "Stranglethorn Vale", x = 0.3, y = 0.7 } },
    }
    local taxiNode19 = {
      nodeID = 19,
      name = "Booty Bay, Stranglethorn",
      faction = 2,
      locations = { { mapID = 1434, mapName = "Stranglethorn Vale", x = 0.3, y = 0.7 } },
    }
    local previousCatalog = ToDo.MasterDataCatalog
    ToDo.MasterDataCatalog = {
      GetSnapshot = function()
        return {
          status = "ready",
          rootMapID = 1434,
          taxiNodes = { taxiNode18, taxiNode19 },
          taxiNodesByID = { ["18"] = taxiNode18, ["19"] = taxiNode19 },
          taxiObservationsByID = {
            ["18"] = { status = "notDiscovered" },
            ["19"] = { status = "unknown", isUndiscovered = false },
          },
        }
      end,
    }
    local previousWow = ToDo.Ports.Get("wow")
    local previousMapWise = ToDo.Ports.Get("mapwise")
    local previousDiagnostic = ToDo.LogDiagnostic
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", mapwise)
    local captureDiagnostics = {}
    ToDo.LogDiagnostic = function(source, message)
      captureDiagnostics[#captureDiagnostics + 1] = {
        source = source,
        message = message,
      }
      return true
    end
    local profile = {
      nodes = {
        ["19"] = { status = "notDiscovered", source = "taxiMap" },
      },
      continents = {},
      mapExploration = {},
    }
    local previousTaskExplorer = ToDo.TaskExplorer
    local refreshCount = 0
    ToDo.TaskExplorer = {
      Refresh = function() refreshCount = refreshCount + 1 end,
    }
    local ok, changed, _, _, _, currentNodeIDs
    ok, changed, _, _, _, currentNodeIDs = pcall(function()
      return ToDo.FlightPathKnowledge.CaptureForProfile(
        profile, "TAXIMAP_OPENED", { uiMapSystem = 1 })
    end)
    local repeatedOK, repeatedChanged, repeatedRefreshCount
    if ok then
      repeatedOK, repeatedChanged = pcall(function()
        return ToDo.FlightPathKnowledge.CaptureForProfile(
          profile, "TAXIMAP_OPENED", { uiMapSystem = 1 })
      end)
      repeatedRefreshCount = refreshCount
    end
    local taxiQueriesAfterCapture = taxiNodeMapQueries + taxiSnapshotQueries
    local stops, missing, _, unmapped
    if ok then
      local collectOK, collected, missingCount, _, unmappedRows = pcall(function()
        return ToDo.FlightPathKnowledge.CollectStopsForProfile(mapwise, profile)
      end)
      ok = collectOK
      stops, missing, unmapped = collected, missingCount, unmappedRows
    end
    ToDo.TaskExplorer = previousTaskExplorer
    ToDo.LogDiagnostic = previousDiagnostic
    ToDo.Ports.Set("wow", previousWow)
    ToDo.Ports.Set("mapwise", previousMapWise)
    ToDo.MasterDataCatalog = previousCatalog

    Harness.assertTrue(ok, tostring(stops))
    Harness.assertTrue(changed, "opening the taxi map should update the saved status")
    Harness.assertEqual(1, refreshCount,
      "Task Explorer refreshes after taxi-map state is captured")
    Harness.assertTrue(repeatedOK, tostring(repeatedChanged))
    Harness.assertFalse(repeatedChanged,
      "an unchanged taxi snapshot must not be reported as a state change")
    Harness.assertEqual(1, repeatedRefreshCount,
      "an unchanged taxi snapshot must not refresh Task Explorer")
    Harness.assertEqual("discovered", profile.nodes["19"].status)
    Harness.assertEqual("19", currentNodeIDs[1],
      "the current taxi node ID is derived from C_TaxiMap, not the event payload")
    Harness.assertEqual(0, missing)
    Harness.assertEqual(0, #unmapped)
    Harness.assertEqual(0, #stops,
      "the learned Alliance node 19 must not be offered; Horde node 18 is faction-excluded")
    Harness.assertEqual(taxiQueriesAfterCapture, taxiNodeMapQueries + taxiSnapshotQueries,
      "route collection reuses captured character state instead of querying taxi maps")
  end)

  Harness.test("captured taxi snapshot classifies unreachable paths and saves metadata", function()
    local game = fixtures.FakeWoWClient.new({ faction = "Alliance" })
    game.GetTaxiMapID = function() return 1415 end
    game.Enum = {
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
    }
    game.C_TaxiMap = {
      GetTaxiNodesForMap = function(mapID)
        if mapID == 947 or mapID == 1415 then
          return {
            {
              nodeID = 43,
              name = "Aerie Peak, The Hinterlands",
              faction = 2,
              isUndiscovered = false,
            },
          }
        end
        return {}
      end,
      GetAllTaxiNodes = function(mapID)
        if mapID == 1415 then
          return {
            { nodeID = 9001, name = "Current master", state = 0, slotIndex = 1 },
            {
              nodeID = 43,
              name = "Aerie Peak, The Hinterlands",
              state = 2,
              slotIndex = 2,
              position = { x = 0.11, y = 0.46 },
            },
          }
        end
        return {}
      end,
    }
    local previousWow = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local profile = { nodes = {}, continents = {}, mapExploration = {} }
    local ok, changed = pcall(function()
      return ToDo.FlightPathKnowledge.CaptureForProfile(profile, "TAXIMAP_OPENED")
    end)
    ToDo.Ports.Set("wow", previousWow)

    Harness.assertTrue(ok, tostring(changed))
    Harness.assertTrue(changed)
    Harness.assertEqual("notDiscovered", profile.nodes["43"].status)
    Harness.assertEqual("taxiMap", profile.nodes["43"].source)
    Harness.assertEqual(2,
      profile.continents["1415"].masters["9001"].states["43"])
    local savedNode = profile.continents["1415"].masters["9001"].nodes["43"]
    Harness.assertEqual("Aerie Peak, The Hinterlands", savedNode.name)
    Harness.assertEqual(1415, savedNode.locations[1].mapID)
    Harness.assertEqual(0.11, savedNode.locations[1].x)
    Harness.assertEqual(0.46, savedNode.locations[1].y)
  end)

  Harness.test("flight-path tasks include only captured unreachable nodes", function()
    local game = fixtures.FakeWoWClient.new({ faction = "Alliance" })
    game.Enum = {
      FlightPathFaction = { Neutral = 0, Horde = 1, Alliance = 2 },
      FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 },
      UIMapType = { World = 1, Continent = 2 },
    }
    game.C_Map.GetMapInfo = function()
      return { mapType = game.Enum.UIMapType.Continent }
    end
    game.C_Map.GetMapInfoAtPosition = function()
      return { mapID = 1434, name = "Redridge Mountains" }
    end
    local taxiNode = {
      nodeID = 9001,
      name = "Lakeshire, Redridge Mountains",
      faction = game.Enum.FlightPathFaction.Alliance,
      locations = {
        { mapID = 1415, mapName = "Eastern Kingdoms", x = 0.42, y = 0.63 },
      },
    }
    local unreachableNode = {
      nodeID = 9002,
      name = "Thelsamar, Loch Modan",
      faction = game.Enum.FlightPathFaction.Alliance,
      locations = {
        { mapID = 1415, mapName = "Eastern Kingdoms", x = 0.41, y = 0.62 },
      },
    }
    local mapwise = {
      Data = {
        records = {
          {
            en = "Thelsamar",
            exactText = "thelsamar|thelsamarlochmodan",
            services = { "flightmaster" },
            positions = { { zone = 1432, x = 0.33, y = 0.5 } },
          },
        },
      },
      RoutePlanner = {
        Data = function()
          return {
            nodes = {
              [9001] = { n = taxiNode.name, c = 1415, x = 1, y = 2, f = "A", z = "Redridge" },
              [9002] = { n = unreachableNode.name, c = 1415, x = 3, y = 4, f = "A", z = "Loch Modan" },
            },
            flights = { [88] = { [9002] = { s = 5 } } },
          }
        end,
      },
    }
    local previousWow = ToDo.Ports.Get("wow")
    local previousMapWise = ToDo.Ports.Get("mapwise")
    local previousCatalog = ToDo.MasterDataCatalog
    local previousNearestEnemyNPCLevels =
      ToDo.QuestieSources.NearestEnemyNPCLevels
    ToDo.Ports.Set("wow", game)
    ToDo.Ports.Set("mapwise", mapwise)
    ToDo.QuestieSources.NearestEnemyNPCLevels = function(locations, faction)
      Harness.assertEqual("Alliance", faction)
      Harness.assertEqual(1, #locations)
      Harness.assertEqual(1432, locations[1].mapID)
      Harness.assertEqual(33, locations[1].x)
      Harness.assertEqual(50, locations[1].y)
      return { 35 }
    end
    ToDo.MasterDataCatalog = {
      GetSnapshot = function()
        return {
          status = "ready",
          rootMapID = 947,
          taxiNodes = { taxiNode, unreachableNode },
          taxiNodesByID = { ["9001"] = taxiNode, ["9002"] = unreachableNode },
          taxiObservationsByID = {
            ["9001"] = { status = "notDiscovered" },
            ["9002"] = { status = "unknown", isUndiscovered = false },
          },
        }
      end,
    }
    local profile = {
      nodes = {},
      continents = {
        ["1415"] = {
          masters = {
            ["88"] = {
              states = { ["9002"] = 2, ["9003"] = "unknown" },
              nodes = {
                ["9002"] = {
                  name = unreachableNode.name,
                  faction = game.Enum.FlightPathFaction.Alliance,
                  locations = {
                    { mapID = 1432, mapName = "Loch Modan", x = 0.33, y = 0.5 },
                  },
                },
                ["9003"] = {
                  name = "Unknown captured node",
                  faction = game.Enum.FlightPathFaction.Alliance,
                  locations = {
                    { mapID = 1415, mapName = "Eastern Kingdoms", x = 0.42, y = 0.63 },
                  },
                },
              },
            },
          },
        },
      },
      mapExploration = {},
    }
    local stops, missing, warning, unmapped =
      ToDo.FlightPathKnowledge.CollectStopsForProfile(mapwise, profile)
    ToDo.QuestieSources.NearestEnemyNPCLevels = function()
      return {}, { "simulated nearby-level lookup failure" }
    end
    local unresolvedStops, unresolvedCount, _, unresolved =
      ToDo.FlightPathKnowledge.CollectStopsForProfile(mapwise, profile)
    ToDo.QuestieSources.NearestEnemyNPCLevels =
      previousNearestEnemyNPCLevels
    ToDo.Ports.Set("wow", previousWow)
    ToDo.Ports.Set("mapwise", previousMapWise)
    ToDo.MasterDataCatalog = previousCatalog

    Harness.assertEqual(
      "1 captured flight paths have unknown status and are not routed.", warning)
    Harness.assertEqual(0, missing)
    Harness.assertEqual(0, #unmapped)
    Harness.assertEqual(1, #stops)
    Harness.assertEqual("undiscovered", stops[1].flightPathStatus)
    Harness.assertEqual(35, stops[1].taskLevel)
    Harness.assertEqual(9002, stops[1].points[1].nodeID)
    Harness.assertEqual(1432, stops[1].points[1].c)
    Harness.assertEqual(0.33, stops[1].points[1].x)
    Harness.assertEqual(0.5, stops[1].points[1].y)
    Harness.assertEqual("Redridge Mountains", stops[1].points[1].zone)
    Harness.assertNil(profile.nodes["9001"],
      "a global taxi catalog candidate without a captured snapshot is ignored")
    Harness.assertEqual("notDiscovered", profile.nodes["9002"].status)
    Harness.assertNil(profile.nodes["9003"],
      "a captured but unclassified node remains out of the route")
    Harness.assertStringContains(stops[1].details[1], "unreachable")
    Harness.assertEqual(0, #unresolvedStops)
    Harness.assertEqual(1, unresolvedCount)
    Harness.assertEqual(1, #unresolved)
    Harness.assertStringContains(
      unresolved[1].reason, "simulated nearby-level lookup failure")
  end)

  Harness.test("TAXIMAP_OPENED dispatches its UI-map system to flight-path capture", function()
    local originalCapture = ToDo.ScheduleTaxiDialogCapture
    local capturedTrigger, capturedInfo
    local game = ToDo.Ports.Get("wow")
    local previousPositionMapID = game.position.mapID
    local previousGetTaxiMapID, previousTaxiMap, previousEnum =
      game.GetTaxiMapID, game.C_TaxiMap, game.Enum
    local previousNumTaxiNodes, previousTaxiNodeGetType =
      game.NumTaxiNodes, game.TaxiNodeGetType
    game.position.mapID = 1434
    game.GetTaxiMapID = function() return 1434 end
    game.NumTaxiNodes = function() return 0 end
    game.TaxiNodeGetType = function() return "REACHABLE" end
    local taxiAPICalls, taxiAPICallsWhenScheduled = 0, nil
    game.Enum = { FlightPathState = { Current = 0 } }
    game.C_TaxiMap = {
      GetAllTaxiNodes = function(mapID)
        taxiAPICalls = taxiAPICalls + 1
        if mapID == 1434 then
          return {
            { nodeID = 19, name = "Booty Bay, Stranglethorn", state = 0 },
            { nodeID = 21, name = "Grom'gol, Stranglethorn", state = 1, slotIndex = 2 },
            { nodeID = 22, name = "Rebel Camp, Stranglethorn", state = 2, slotIndex = 3 },
          }
        end
        return {}
      end,
    }
    local originalDiagnostic = ToDo.LogDiagnostic
    local diagnostics = {}
    ToDo.LogDiagnostic = function(source, message)
      diagnostics[#diagnostics + 1] = message
      return true
    end
    local originalPrint = print
    local debugPrints = {}
    _G.print = function(message) debugPrints[#debugPrints + 1] = message end
    ToDo.ScheduleTaxiDialogCapture = function(trigger, _, eventInfo)
      capturedTrigger, capturedInfo = trigger, eventInfo
      taxiAPICallsWhenScheduled = taxiAPICalls
    end
    local ok, failure = pcall(game.Emit, game, "TAXIMAP_OPENED", 1)
    ToDo.ScheduleTaxiDialogCapture = originalCapture
    ToDo.LogDiagnostic = originalDiagnostic
    _G.print = originalPrint
    game.position.mapID = previousPositionMapID
    game.GetTaxiMapID, game.C_TaxiMap, game.Enum =
      previousGetTaxiMapID, previousTaxiMap, previousEnum
    game.NumTaxiNodes, game.TaxiNodeGetType =
      previousNumTaxiNodes, previousTaxiNodeGetType

    Harness.assertTrue(ok, tostring(failure))
    Harness.assertEqual("TAXIMAP_OPENED", capturedTrigger)
    Harness.assertEqual(1, capturedInfo.uiMapSystem)
    Harness.assertEqual(0, taxiAPICallsWhenScheduled,
      "the event handler must defer taxi API reads to the scheduled snapshot capture")
    Harness.assertEqual(0, taxiAPICalls,
      "opening the taxi map must not perform a redundant diagnostic scan")
    local log = table.concat(diagnostics, "\n")
    Harness.assertNil(log:find("TODOTRACKER_TAXI_CURRENT_NODE_QUERY", 1, true))
    Harness.assertNil(log:find("TODOTRACKER_TAXI_DESTINATION", 1, true))
    local visibleDebug = table.concat(debugPrints, "\n")
    Harness.assertEqual("", visibleDebug)
    Harness.assertNil(visibleDebug:find("TODOTRACKER_TAXI_CURRENT_NODE_QUERY", 1, true))
  end)

  Harness.test("unrelated spell events skip route work", function()
    local game = ToDo.Ports.Get("wow")
    local traceState = ToDo.RouteEventTraceState
    local originalSignature = traceState.RouteSignature
    local signatureReads = 0
    traceState.RouteSignature = function(...)
      signatureReads = signatureReads + 1
      return originalSignature(...)
    end
    local ok, failure = pcall(game.Emit, game,
      "UNIT_SPELLCAST_SUCCEEDED", "target", "cast-guid", 12345)
    traceState.RouteSignature = originalSignature

    Harness.assertTrue(ok, tostring(failure))
    Harness.assertEqual(0, signatureReads,
      "unrelated casts must not hash the route or update route UI")
  end)

  Harness.test("zone changes skip route hashing and quest availability scans", function()
    local projection = ToDo.AvailableQuest.projection
    local traceState = ToDo.RouteEventTraceState
    local originalSignature = traceState.RouteSignature
    local signatureReads, availabilityReads = 0, 0
    ToDo.AvailableQuest.projection = {
      provider = {
        Evaluate = function()
          availabilityReads = availabilityReads + 1
          return { questIDs = {} }
        end,
      },
      state = {},
      availability = {},
    }
    traceState.RouteSignature = function(...)
      signatureReads = signatureReads + 1
      return originalSignature(...)
    end

    local ok, failure = pcall(ToDo.HandleAddonEvent, "ZONE_CHANGED_NEW_AREA")

    traceState.RouteSignature = originalSignature
    ToDo.AvailableQuest.projection = projection
    Harness.assertTrue(ok, tostring(failure))
    Harness.assertEqual(0, availabilityReads,
      "moving between zones must not reevaluate all available quests")
    Harness.assertEqual(0, signatureReads,
      "zone changes must not hash the route when no task state changed")
  end)

  Harness.test("bag updates coalesce before route work", function()
    local previousWow = ToDo.Ports.Get("wow")
    local traceState = ToDo.RouteEventTraceState
    local originalSignature = traceState.RouteSignature
    local originalReconcile = ToDo.RouteActionIntegration.ReconcileBagItemObjectives
    local signatureReads, reconcileCalls = 0, 0
    local game = fixtures.FakeWoWClient.new()
    ToDo.Ports.Set("wow", game)
    traceState.RouteSignature = function(...)
      signatureReads = signatureReads + 1
      return originalSignature(...)
    end
    ToDo.RouteActionIntegration.ReconcileBagItemObjectives = function()
      reconcileCalls = reconcileCalls + 1
      return false
    end

    local ok, failure = pcall(function()
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      Harness.assertEqual(1, game:PendingTimerCount(),
        "a burst should schedule only one bag reconciliation")
      Harness.assertEqual(0, reconcileCalls,
        "inventory reconciliation should be deferred out of the loot event")
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual(1, reconcileCalls)
      Harness.assertEqual(0, signatureReads,
        "bag progress does not need whole-route signature comparisons")
    end)

    while game:PendingTimerCount() > 0 do game:RunNextTimer() end
    ToDo.Ports.Set("wow", previousWow)
    traceState.RouteSignature = originalSignature
    ToDo.RouteActionIntegration.ReconcileBagItemObjectives = originalReconcile
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("taxi capture skips the fallback scan after a current-master snapshot", function()
    local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
    ToDo.RouteAnalysis.InitializeSavedVariables({})
    local previousWow = ToDo.Ports.Get("wow")
    local previousExplorer = ToDo.TaskExplorer
    local previousDiagnostic = ToDo.LogDiagnostic
    local previousPrint = _G.print
    local previousReconcileFlight = ToDo.RouteActionIntegration.ReconcileFlight
    local previousConfirmation = ToDo.RouteActionConfirmation
    local game = fixtures.FakeWoWClient.new()
    local taxiAPICalls = 0
    game.UnitGUID = function() return "taxi-capture-single-pass-test" end
    game.GetTaxiMapID = function() return 1415 end
    game.C_Map = { GetBestMapForUnit = function() return 1415 end }
    game.C_TaxiMap = {
      GetAllTaxiNodes = function()
        taxiAPICalls = taxiAPICalls + 1
        return {
          {
            nodeID = 990001,
            name = "Current master",
            state = 0,
            slotIndex = 1,
            position = { x = 0.4, y = 0.6 },
          },
        }
      end,
    }
    game.Enum = { FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 } }
    ToDo.Ports.Set("wow", game)
    local profile = ToDo.FlightPathKnowledge.GetProfile()
    profile.nodes["990001"] = { status = "discovered", source = "taxiMap" }
    ToDo.TaskExplorer = { Refresh = function() end }
    ToDo.RouteActionIntegration.ReconcileFlight = function() return false end
    ToDo.RouteActionConfirmation = { ExpectedAction = function() return nil end }
    ToDo.LogDiagnostic = function() return true end
    _G.print = function() end

    local ok, failure = pcall(function()
      ToDo.ScheduleTaxiDialogCapture("TAXIMAP_OPENED", nil, { uiMapSystem = 1 })
      Harness.assertEqual(2, game:PendingTimerCount())
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual(2, taxiAPICalls,
        "the first successful capture scans each supported map once")
      Harness.assertTrue(game:RunNextTimer())
    end)

    ToDo.Ports.Set("wow", previousWow)
    ToDo.RouteAnalysis.InitializeSavedVariables(previousSettings)
    ToDo.TaskExplorer = previousExplorer
    ToDo.RouteActionIntegration.ReconcileFlight = previousReconcileFlight
    ToDo.RouteActionConfirmation = previousConfirmation
    ToDo.LogDiagnostic = previousDiagnostic
    _G.print = previousPrint
    Harness.assertTrue(ok, tostring(failure))
    Harness.assertEqual(2, taxiAPICalls,
      "a successful first snapshot must suppress the redundant fallback scan")
  end)

  Harness.test("taxi capture retries when the first read has no current master", function()
    local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
    ToDo.RouteAnalysis.InitializeSavedVariables({})
    local previousWow = ToDo.Ports.Get("wow")
    local previousExplorer = ToDo.TaskExplorer
    local previousDiagnostic = ToDo.LogDiagnostic
    local previousPrint = _G.print
    local previousReconcileFlight = ToDo.RouteActionIntegration.ReconcileFlight
    local previousConfirmation = ToDo.RouteActionConfirmation
    local game = fixtures.FakeWoWClient.new()
    local taxiAPICalls = 0
    game.UnitGUID = function() return "taxi-capture-retry-test" end
    game.GetTaxiMapID = function() return 1415 end
    game.C_Map = { GetBestMapForUnit = function() return 1415 end }
    game.C_TaxiMap = {
      GetAllTaxiNodes = function()
        taxiAPICalls = taxiAPICalls + 1
        if taxiAPICalls <= 2 then return {} end
        return {
          {
            nodeID = 990002,
            name = "Current master",
            state = 0,
            slotIndex = 1,
            position = { x = 0.4, y = 0.6 },
          },
        }
      end,
    }
    game.Enum = { FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 } }
    ToDo.Ports.Set("wow", game)
    local profile = ToDo.FlightPathKnowledge.GetProfile()
    profile.nodes["990002"] = { status = "discovered", source = "taxiMap" }
    ToDo.TaskExplorer = { Refresh = function() end }
    ToDo.RouteActionIntegration.ReconcileFlight = function() return false end
    ToDo.RouteActionConfirmation = { ExpectedAction = function() return nil end }
    ToDo.LogDiagnostic = function() return true end
    _G.print = function() end

    local ok, failure = pcall(function()
      ToDo.ScheduleTaxiDialogCapture("TAXIMAP_OPENED", nil, { uiMapSystem = 1 })
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual(2, taxiAPICalls,
        "the first attempt should stop after its supported map reads")
      Harness.assertTrue(game:RunNextTimer())
    end)

    ToDo.Ports.Set("wow", previousWow)
    ToDo.RouteAnalysis.InitializeSavedVariables(previousSettings)
    ToDo.TaskExplorer = previousExplorer
    ToDo.RouteActionIntegration.ReconcileFlight = previousReconcileFlight
    ToDo.RouteActionConfirmation = previousConfirmation
    ToDo.LogDiagnostic = previousDiagnostic
    _G.print = previousPrint
    Harness.assertTrue(ok, tostring(failure))
    Harness.assertEqual(4, taxiAPICalls,
      "the fallback capture should run once after an empty initial read")
  end)

  Harness.test("taxi vector dependency reports SharedXML load status", function()
    local previousVectorMixin, previousLoadAddOn = _G.Vector2DMixin, _G.LoadAddOn
    local originalDiagnostic = ToDo.LogDiagnostic
    local previousWow = ToDo.Ports.Get("wow")
    local helperEnvironment = getfenv(ToDo.FlightPathKnowledge.EnsureSharedMapVectors)
    local previousCallerMixin = rawget(helperEnvironment, "Vector2DMixin")
    local diagnostics, loadedAddonName = {}, nil
    _G.Vector2DMixin = nil
    rawset(helperEnvironment, "Vector2DMixin", nil)
    _G.LoadAddOn = function(addonName)
      loadedAddonName = addonName
      return false, "MISSING"
    end
    local game = {
      C_AddOns = {
        LoadAddOn = _G.LoadAddOn,
        IsAddOnLoaded = function() return false end,
      },
    }
    ToDo.Ports.Set("wow", game)
    ToDo.LogDiagnostic = function(source, message)
      diagnostics[#diagnostics + 1] = source .. " " .. message
      return true
    end

    local ok, mixinAvailable = pcall(
      ToDo.FlightPathKnowledge.EnsureSharedMapVectors, game)

    ToDo.LogDiagnostic = originalDiagnostic
    ToDo.Ports.Set("wow", previousWow)
    _G.Vector2DMixin, _G.LoadAddOn = previousVectorMixin, previousLoadAddOn
    rawset(helperEnvironment, "Vector2DMixin", previousCallerMixin)
    local log = table.concat(diagnostics, "\n")
    Harness.assertTrue(ok)
    Harness.assertEqual(false, mixinAvailable)
    Harness.assertEqual("Blizzard_SharedXML", loadedAddonName)
  end)

  Harness.test("taxi map mixin is installed in its API caller environment", function()
    local helper = ToDo.FlightPathKnowledge.EnsureSharedMapVectors
    local callerEnvironment = getfenv(helper)
    local previousCallerMixin = rawget(callerEnvironment, "Vector2DMixin")
    local vectorMixin = { GetXY = function() return 0, 0 end }
    rawset(callerEnvironment, "Vector2DMixin", nil)

    local ok, mixinAvailable = pcall(helper, {
      Vector2DMixin = vectorMixin,
      C_AddOns = { IsAddOnLoaded = function() return true end },
    })
    local copiedMixin = rawget(callerEnvironment, "Vector2DMixin")

    rawset(callerEnvironment, "Vector2DMixin", previousCallerMixin)
    Harness.assertTrue(ok)
    Harness.assertTrue(mixinAvailable)
    Harness.assertEqual(vectorMixin, copiedMixin)
  end)

  Harness.test("flight-master capture records rows that need the vector mixin", function()
    local capture = ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot
    local callerEnvironment = getfenv(capture)
    local previousCallerMixin = rawget(callerEnvironment, "Vector2DMixin")
    local previousWow = ToDo.Ports.Get("wow")
    local originalDiagnostic = ToDo.LogDiagnostic
    local game = fixtures.FakeWoWClient.new()
    game.Vector2DMixin = { GetXY = function() return 0, 0 end }
    game.C_AddOns = { IsAddOnLoaded = function() return true end }
    game.C_Map = { GetBestMapForUnit = function() return 1415 end }
    game.Enum = { FlightPathState = { Current = 0, Reachable = 1, Unreachable = 2 } }
    game.C_TaxiMap = {
      -- Like the live client: positions are built from the caller's raw
      -- environment, so rows fail without the mixin there.
      GetAllTaxiNodes = function(mapID)
        if mapID ~= 1415 then return {} end
        if type(rawget(callerEnvironment, "Vector2DMixin")) ~= "table" then
          error("unable to find mixin or metatable (Vector2DMixin)")
        end
        return {
          { nodeID = 2, name = "Stormwind, Elwynn", state = 0, position = { x = 0.44, y = 0.69 } },
          { nodeID = 5, name = "Lakeshire, Redridge", state = 1, position = { x = 0.5, y = 0.7 } },
        }
      end,
    }
    rawset(callerEnvironment, "Vector2DMixin", nil)
    ToDo.Ports.Set("wow", game)
    ToDo.LogDiagnostic = function() return true end
    local profile = { nodes = {}, continents = {} }

    local ok, changed, _, snapshots = pcall(capture, profile)

    ToDo.LogDiagnostic = originalDiagnostic
    ToDo.Ports.Set("wow", previousWow)
    rawset(callerEnvironment, "Vector2DMixin", previousCallerMixin)
    Harness.assertTrue(ok, tostring(changed))
    Harness.assertEqual(1, snapshots)
    Harness.assertEqual("discovered", profile.nodes["2"] and profile.nodes["2"].status)
    local master = profile.continents["1415"].masters["2"]
    Harness.assertEqual(1, master.states["5"])
  end)

  Harness.test("FakeWoW taxi APIs reproduce the captured flight-master query", function()
    local names = {
      [2] = "Stormwind, Elwynn",
      [4] = "Sentinel Hill, Westfall",
      [5] = "Lakeshire, Redridge",
      [6] = "Ironforge, Dun Morogh",
      [7] = "Menethil Harbor, Wetlands",
      [8] = "Thelsamar, Loch Modan",
      [12] = "Darkshire, Duskwood",
      [14] = "Southshore, Hillsbrad",
      [16] = "Refuge Pointe, Arathi",
      [19] = "Booty Bay, Stranglethorn",
      [43] = "Aerie Peak, The Hinterlands",
      [45] = "Nethergarde Keep, Blasted Lands",
      [66] = "Chillwind Camp, Western Plaguelands",
      [67] = "Light's Hope Chapel, Eastern Plaguelands",
      [71] = "Morgan's Vigil, Burning Steppes",
      [74] = "Thorium Point, Searing Gorge",
      [3207] = "zzOLDRiverglades, Farholde Keep",
      [3276] = "Farholde Keep, Riverglades",
    }
    local allNodeSpecs = {
      { 4, 1, 2 }, { 5, 1, 3 }, { 6, 1, 4 }, { 7, 1, 5 },
      { 8, 1, 6 }, { 12, 1, 7 }, { 14, 1, 8 }, { 16, 1, 9 },
      { 19, 0, 10 }, { 43, 2, 11 }, { 45, 2, 12 }, { 66, 1, 13 },
      { 67, 2, 14 }, { 71, 2, 15 }, { 74, 2, 16 }, { 3207, 2, 17 },
      { 3276, 1, 18 }, { 2, 1, 1 },
    }
    local allNodes = {}
    for index, spec in ipairs(allNodeSpecs) do
      allNodes[index] = {
        nodeID = spec[1],
        name = names[spec[1]],
        state = spec[2],
        slotIndex = spec[3],
        position = { x = spec[1] == 19 and 0.55 or index / 20, y = 0.46 },
      }
    end
    local mapNodeIDs = {
      4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 16, 17, 18, 19, 20, 21, 43, 45,
      56, 66, 67, 68, 70, 71, 74, 75, 76, 84, 85, 86, 87, 3203, 3206, 3207,
      3276, 2,
    }
    local mapNodes = {}
    for index, nodeID in ipairs(mapNodeIDs) do
      mapNodes[index] = {
        nodeID = nodeID,
        name = names[nodeID] or ("Taxi node " .. tostring(nodeID)),
        position = { x = nodeID == 19 and 0.55 or index / 40, y = 0.46 },
        isUndiscovered = false,
      }
    end
    local taxiMaps = {
      [1463] = { mapNodes = mapNodes },
      [1414] = { mapNodes = mapNodes },
      [1415] = { mapNodes = mapNodes },
      [1434] = { mapNodes = mapNodes },
    }
    local game = fixtures.FakeWoWClient.new({
      mapPosition = { mapID = 1434, x = 0.3, y = 0.7, zone = "Stranglethorn Vale" },
      taxiMapID = 1463,
      taxiMasterNodes = allNodes,
      taxiMaps = taxiMaps,
    })
    local previousWow = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local profile = {
      nodes = { ["19"] = { status = "discovered", source = "taxiMap" } },
      continents = {
        ["1463"] = {
          masters = {
            ["19"] = {
              states = { ["19"] = 0 },
              nodes = {
                ["19"] = {
                  name = names[19],
                  locations = { { mapID = 1463, x = 0.55, y = 0.46 } },
                },
              },
            },
          },
        },
      },
    }
    local _, mapScans, snapshots, _, currentNodeIDs =
      ToDo.FlightPathKnowledge.CaptureTaxiMapSnapshot(profile)
    local location, locationError =
      ToDo.FlightPathKnowledge.FindMapLocation(19, profile)
    ToDo.Ports.Set("wow", previousWow)

    Harness.assertEqual(4, mapScans)
    Harness.assertEqual(1, snapshots)
    Harness.assertEqual("19", currentNodeIDs[1])
    Harness.assertNil(locationError)
    Harness.assertEqual(1463, location.mapID)
    Harness.assertEqual(0.55, location.x)
    Harness.assertEqual(0.46, location.y)
    Harness.assertEqual(4, #game.taxiMapApiCalls)
    for index, mapID in ipairs({ 1463, 1414, 1415, 1434 }) do
      local allNodesCall = game.taxiMapApiCalls[index]
      Harness.assertEqual("C_TaxiMap.GetAllTaxiNodes", allNodesCall.api)
      Harness.assertEqual(mapID, allNodesCall.mapID)
    end
  end)

  Harness.test("MapWise navigation selects and pins the walking route", function()
    local selectedIndex
    local routeUI = {
      ShowRoute = function(self, index, userSelected)
        selectedIndex = index
        self.selectedIndex = index
        self.userSelected = userSelected
      end,
    }

    local selected, reason = ToDo.MapWiseNavigation.SelectWalkingRoute(routeUI)
    Harness.assertTrue(selected, reason)
    Harness.assertEqual(4, selectedIndex)
    Harness.assertEqual(4, routeUI.selectedIndex)
    Harness.assertTrue(routeUI.userSelected)
  end)

  Harness.test("quest opening uses the native quest details API", function()
    local openedQuestID
    player.QuestMapFrame_OpenToQuestDetails = function(questID)
      openedQuestID = questID
    end
    local opened, reason = ToDo.QuestOpening.Open(7005)
    Harness.assertTrue(opened, reason)
    Harness.assertEqual(7005, openedQuestID)
    player.QuestMapFrame_OpenToQuestDetails = nil
  end)

  Harness.test("quest opening falls back to selecting an active quest-log entry", function()
    local openedFrame, selectedIndex, refreshed
    local frame = {}
    player.C_QuestLog = {
      GetLogIndexForQuestID = function(questID)
        Harness.assertEqual(7006, questID)
        return 3
      end,
    }
    player.QuestLogFrame = frame
    player.ShowUIPanel = function(target) openedFrame = target end
    player.QuestLog_SetSelection = function(index) selectedIndex = index end
    player.QuestLog_Update = function() refreshed = true end

    local opened, reason = ToDo.QuestOpening.Open(7006)
    Harness.assertTrue(opened, reason)
    Harness.assertEqual(frame, openedFrame)
    Harness.assertEqual(3, selectedIndex)
    Harness.assertTrue(refreshed)

    player.C_QuestLog = nil
    player.QuestLogFrame = nil
    player.ShowUIPanel = nil
    player.QuestLog_SetSelection = nil
    player.QuestLog_Update = nil
  end)

  Harness.test("quest log button is available only for quests in the current log", function()
    local previousQuestLog = player.C_QuestLog
    player.C_QuestLog = {
      GetLogIndexForQuestID = function(questID)
        if questID == 7007 then return 2 end
      end,
    }

    local current = ToDo.QuestOpening.IsCurrentQuest(7007)
    local missing = ToDo.QuestOpening.IsCurrentQuest(7008)
    local invalid = ToDo.QuestOpening.IsCurrentQuest("invalid")
    player.C_QuestLog = previousQuestLog
    Harness.assertTrue(current)
    Harness.assertFalse(missing)
    Harness.assertFalse(invalid)
  end)

  Harness.test("route order follows the supplied travel-time costs", function()
    local route, _, _, failure = routeOrdering.OrderStops(
      makeStops(),
      origin,
      planner,
      baseTravelTime,
      nil,
      true,
      true
    )
    Harness.assertNotNil(route, failure)
    Harness.assertEqual("First objective", route[1].questTitle)
    Harness.assertEqual("Second objective", route[2].questTitle)

    local reversedCost = function(from, to)
      if from == origin and to == first then return 20 end
      if from == origin and to == second then return 2 end
      return 5
    end
    route, _, _, failure = routeOrdering.OrderStops(
      makeStops(),
      origin,
      planner,
      reversedCost,
      nil,
      true,
      true
    )
    Harness.assertNotNil(route, failure)
    Harness.assertEqual("Second objective", route[1].questTitle)
    Harness.assertEqual("First objective", route[2].questTitle)
  end)

  Harness.test("dungeon objectives route through the entrance without a task", function()
    local entrance = { c = 0, x = 50, y = 0, name = "dungeon entrance" }
    local objective = { c = 0, x = 60, y = 0, name = "inside dungeon" }
    local other = { c = 0, x = 70, y = 0, name = "other task" }
    local stops = {
      {
        kind = "objective",
        questTitle = "Dungeon quest",
        points = { objective },
        requiredStopKeys = { "dungeon-entry:drowned" },
      },
      { kind = "objective", questTitle = "Other task", points = { other } },
      {
        kind = "dungeonEntry",
        routeKey = "dungeon-entry:drowned",
        questTitle = "Dungeon quest",
        points = { entrance },
      },
    }
    local costs = {
      origin = { ["dungeon entrance"] = 10, ["inside dungeon"] = 1, ["other task"] = 20 },
      ["dungeon entrance"] = { ["inside dungeon"] = 15, ["other task"] = 10 },
      ["other task"] = { ["inside dungeon"] = 10, ["dungeon entrance"] = 1 },
      ["inside dungeon"] = { ["other task"] = 1, ["dungeon entrance"] = 1 },
    }
    local route, _, _, failure = routeOrdering.OrderStops(stops, origin, planner,
      function(from, to)
        return costs[from.name] and costs[from.name][to.name] or 50
      end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual(2, #route)
    Harness.assertEqual("Dungeon quest", route[1].questTitle)
    Harness.assertEqual("dungeon entrance", route[1].point.name)
    Harness.assertEqual(2410, route[1].estimatedTravelSeconds)
  end)

  Harness.test("tasks with missing prerequisites are reported without blocking unrelated tasks", function()
    local independent = { kind = "objective", routeKey = "independent" }
    local blockedRoot = {
      kind = "availableQuest",
      routeKey = "blocked-root",
      requiredStopKeys = { "missing-root" },
    }
    local blockedChild = {
      kind = "objective",
      routeKey = "blocked-child",
      requiredStopKeys = { "blocked-root" },
    }
    local validRoot = { kind = "availableQuest", routeKey = "valid-root" }
    local validChild = {
      kind = "objective",
      routeKey = "valid-child",
      requiredStopKeys = { "valid-root" },
    }

    local retained, blocked = routeOrdering.PruneBlockedPrerequisiteStops({
      independent, blockedRoot, blockedChild, validRoot, validChild,
    })

    Harness.assertEqual(3, #retained)
    Harness.assertEqual(2, #blocked)
    Harness.assertEqual(blockedRoot, blocked[1].stop)
    Harness.assertEqual("missing-root", blocked[1].missingKeys[1])
    Harness.assertEqual(blockedChild, blocked[2].stop)
    Harness.assertEqual("blocked-root", blocked[2].blockedKeys[1])
    Harness.assertEqual(validRoot, retained[2])
    Harness.assertEqual(validChild, retained[3])
  end)

  Harness.test("future quest hand-ins stay after every objective prerequisite", function()
    local objectiveOne = { c = 0, x = 10, y = 0, name = "objective one" }
    local objectiveTwo = { c = 0, x = 20, y = 0, name = "objective two" }
    local handIn = { c = 0, x = 1, y = 0, name = "hand-in" }
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "objective",
        routeKey = "quest-objective:7001:1:1",
        points = { objectiveOne },
      },
      {
        kind = "objective",
        routeKey = "quest-objective:7001:2:1",
        points = { objectiveTwo },
      },
      {
        kind = "turnin",
        questID = 7001,
        futureTurnIn = true,
        requiredStopKeys = {
          "quest-objective:7001:1:1",
          "quest-objective:7001:2:1",
        },
        points = { handIn },
      },
    }, { c = 0, x = 0, y = 0, name = "origin" }, planner, function(from, to)
      if to.name == "hand-in" then return 1 end
      return 10
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("objective one", route[1].point.name)
    Harness.assertEqual("objective two", route[2].point.name)
    Harness.assertTrue(route[3].futureTurnIn)
    Harness.assertEqual("hand-in", route[3].point.name)
  end)

  Harness.test("unmapped dungeon objectives display immediately after their entry", function()
    local entry = {
      kind = "dungeonEntry",
      routeKey = "dungeon-entry:drowned",
      questTitle = "Dungeon quest",
    }
    local other = { kind = "objective", questTitle = "Other task" }
    local objective = {
      title = "Dungeon quest — Shady Saltseers",
      reason = "No in-dungeon coordinates are available.",
      task = {
        kind = "objective",
        questTitle = "Dungeon quest",
        objectiveText = "Collect Voodoo Infused Artifacts",
        afterRouteKey = entry.routeKey,
      },
    }
    local generalUnmapped = { title = "Unmapped task", reason = "No location." }
    local afterRouteKey, visibleGroups = routeOrdering.PartitionUnmappedRows({
      { title = "Quest objectives", items = { objective } },
      { title = "Other tasks", items = { generalUnmapped } },
    }, { entry, other })
    local displaySteps = routeOrdering.BuildDisplaySteps({ entry, other }, {}, afterRouteKey)

    Harness.assertEqual(3, #displaySteps)
    Harness.assertEqual("task", displaySteps[1].type)
    Harness.assertEqual(entry, displaySteps[1].task)
    Harness.assertEqual("unmappedTask", displaySteps[2].type)
    Harness.assertEqual(objective, displaySteps[2].item)
    Harness.assertEqual(1, displaySteps[2].stepIndex)
    Harness.assertEqual("task", displaySteps[3].type)
    Harness.assertEqual(other, displaySteps[3].task)
    Harness.assertEqual(1, #visibleGroups)
    Harness.assertEqual(generalUnmapped, visibleGroups[1].items[1])
  end)

  Harness.test("route list inserts a header where the zone or dungeon changes", function()
    local game = fixtures.FakeWoWClient.new()
    local planner = loadPlanner(game)
    local names = { [1429] = "Elwynn Forest", [1436] = "Westfall" }
    game.C_Map.GetMapInfo = function(mapID) return { name = names[mapID] } end
    local entry = { kind = "dungeonEntry", routeKey = "dungeon-entry:vc",
      dungeonName = "The Deadmines", point = { c = 0, x = 3, y = 0, zone = "1436" } }
    local stops = {
      { kind = "turnin", point = { c = 0, x = 0, y = 0, zone = "1429" } },
      { kind = "objective", point = { c = 0, x = 1, y = 0, zone = "1429" } },
      { kind = "objective", point = { c = 0, x = 2, y = 0, zone = "1436" } },
      entry,
      { kind = "objective", requiredStopKeys = { entry.routeKey },
        point = { c = 0, x = 3, y = 0, zone = "1436" } },
      { kind = "turnin", point = { c = 0, x = 4, y = 0, zone = "1436" } },
    }
    local headers = {}
    for _, displayStep in ipairs(planner.RouteOrdering.BuildDisplaySteps(stops, {})) do
      if displayStep.type == "zone" then
        headers[#headers + 1] = displayStep.stepIndex .. ":" .. displayStep.name
      end
    end
    Harness.assertEqual("1:Elwynn Forest,3:Westfall,5:The Deadmines,6:Westfall",
      table.concat(headers, ","))
  end)

  Harness.test("item task lists the nearest vendor and mob drop beside the planned Auction House", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    local function at(x, category, fields)
      local point = { c = 0, x = x, y = 0, itemSourceCategory = category }
      for key, value in pairs(fields or {}) do point[key] = value end
      return point
    end
    local auctionHouse = at(500, "auctionHouse", { targetName = "Auctioneer" })
    local itemTask = {
      kind = "objective",
      itemSourceItemID = 2589,
      itemSourceDetailsByCategory = {},
      point = auctionHouse,
      routeCandidates = {
        auctionHouse, at(900, "auctionHouse"),
        at(200, "vendor", { targetName = "Far Vendor" }),
        at(50, "vendor", { targetName = "Thor" }),
        at(100, "farming", { targetName = "Defias Thug", dropNPCID = 7 }),
        at(30, "farming", { targetName = "Kobold Miner", dropNPCID = 8 }),
      },
      mobXPTargets = { { npcID = 7, dropRatePercent = 80 }, { npcID = 8, dropRatePercent = 35 } },
    }
    local edges = planner.RouteOrdering.BuildTaskEdges(
      { { kind = "turnin", point = { c = 0, x = 0, y = 0 } }, itemTask },
      function(from, to) return math.abs(to.x - from.x) end)
    planner.Ports.Set("auctionator", {
      GetAuctionPriceByItemID = function(caller, itemID)
        return caller == "ToDoTracker" and itemID == 2589 and 12050 or nil
      end,
      GetVendorPriceByItemID = function(_, itemID) return itemID == 2589 and 25 or nil end,
    })
    local cards = planner.RouteOrdering.ItemSourceOptionCards(
      edges.sourceOptions[2], itemTask.itemSourceItemID)
    planner.Ports.Set("auctionator", nil)

    Harness.assertFalse(edges.sourceOptions[1])
    local text = {}
    for _, card in ipairs(cards) do
      text[#text + 1] = card.badge .. ": " .. card.title .. " | " .. card.detail
    end
    Harness.assertEqual(table.concat({
      "Planned: Auction House | 1g 20s 50c · ~8m 20s away",
      "Or: Drop: Kobold Miner | 35% drop · ~30s away",
      "Or: Vendor: Thor | 25c · ~50s away",
    }, "\n"), table.concat(text, "\n"))
    Harness.assertEqual(auctionHouse, cards[1].point)
    Harness.assertEqual(30, cards[2].point.x, "each card navigates to its own source")
    Harness.assertEqual("Thor", cards[3].point.targetName)
  end)

  Harness.test("bank contents seen at the banker stay listed as an item source after closing", function()
    local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
    ToDo.RouteAnalysis.InitializeSavedVariables({})
    local previousWow = ToDo.Ports.Get("wow")
    local game = fixtures.FakeWoWClient.new({ bank = { [2589] = 3 } })
    ToDo.Ports.Set("wow", game)
    local itemTask = { kind = "objective", itemSourceItemID = 2589 }
    local function bankLine()
      local cards = ToDo.RouteOrdering.ItemSourceOptionCards({}, 2589)
      local card = cards[#cards]
      return card and (card.badge .. ": " .. card.title .. " · " .. card.detail)
    end
    local function drainTimers()
      while game:PendingTimerCount() > 0 do game:RunNextTimer() end
    end

    local ok, failure = pcall(function()
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      drainTimers()
      Harness.assertFalse(ToDo.RouteOrdering.HasSourceOptions(itemTask),
        "the bank is unknown until the bank frame is opened")

      ToDo.HandleAddonEvent("BANKFRAME_OPENED")
      drainTimers()
      Harness.assertTrue(ToDo.RouteOrdering.HasSourceOptions(itemTask))
      Harness.assertEqual("Or: Bank · 3 stored · last seen <1h ago", bankLine())

      game.bank[2589] = 5
      ToDo.HandleAddonEvent("PLAYERBANKSLOTS_CHANGED")
      drainTimers()
      Harness.assertEqual("Or: Bank · 5 stored · last seen <1h ago", bankLine())

      ToDo.HandleAddonEvent("BANKFRAME_CLOSED")
      game.bank[2589] = nil
      ToDo.HandleAddonEvent("BAG_UPDATE_DELAYED")
      drainTimers()
      Harness.assertEqual("Or: Bank · 5 stored · last seen <1h ago", bankLine(),
        "a closed bank keeps its last seen contents")
    end)

    drainTimers()
    ToDo.Ports.Set("wow", previousWow)
    ToDo.RouteAnalysis.InitializeSavedVariables(previousSettings)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("objective route selects the closest real point to the previous task", function()
    local previousPoint = { c = 0, x = 100, y = 0, name = "previous task" }
    local closestPoint = { c = 0, x = 120, y = 0, name = "closest objective point" }
    local fartherPoint = { c = 0, x = 300, y = 0, name = "farther objective point" }
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "objective",
        questTitle = "Previous task",
        points = { previousPoint },
      },
      {
        kind = "objective",
        questTitle = "Next task",
        points = { fartherPoint },
        routeCandidates = { fartherPoint, closestPoint },
      },
    }, origin, planner, function(from, to)
      if from.c ~= to.c then return 100000 end
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("Previous task", route[1].questTitle)
    Harness.assertEqual("Next task", route[2].questTitle)
    Harness.assertEqual(closestPoint, route[2].point)
  end)

  Harness.test("default route ordering uses local walking math with MapWise data only", function()
    local dataCalls = 0
    local restoreCatalog = setCatalogRouteData({ nodes = {}, flights = {}, ships = {} })
    local planner = {
      Data = function()
        dataCalls = dataCalls + 1
        error("route ordering must use cached MapWise route data")
      end,
    }
    ToDo.Ports.Set("mapwise", { RoutePlanner = planner })
    local route, _, travelTime, failure = routeOrdering.OrderStops({
      { kind = "objective", questTitle = "Near", points = {
        { c = 0, x = 70, y = 0, name = "near" },
      } },
      { kind = "objective", questTitle = "Far", points = {
        { c = 0, x = 140, y = 0, name = "far" },
      } },
    }, origin, planner, nil, nil, true, true)

    Harness.assertNotNil(route, failure)
    restoreCatalog()
    Harness.assertEqual(0, dataCalls)
    Harness.assertEqual("Near", route[1].questTitle)
    Harness.assertEqual("Far", route[2].questTitle)
    Harness.assertTrue(travelTime(origin, route[1].point) > 0)
  end)

  Harness.test("travel-time model can be built without route ordering", function()
    local model, modelError = ToDo.TravelTimeModel.Build({
      mapWiseData = { nodes = {}, flights = {}, ships = {} },
      geometry = ToDo.WorldGeometry,
      movement = { { name = "Walk", speed = 7, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { nodes = {} },
      nowMilliseconds = function() return 0 end,
      eventNowMilliseconds = function() return 0 end,
    })

    Harness.assertNotNil(model, modelError)
    local destination = { c = origin.c, x = origin.x + 100, y = origin.y }
    Harness.assertTrue(model.travelTime(origin, destination) > 0)
    Harness.assertTrue(model.walkingTime(origin, destination) > 0)
    Harness.assertEqual(0, #model.travelPath(origin, destination))
    Harness.assertTrue(model.distanceSpeedCeiling >= 7)
    local missing, reason = ToDo.TravelTimeModel.Build({
      mapWiseData = { nodes = {}, flights = {}, ships = {} },
    })
    Harness.assertEqual(nil, missing)
    Harness.assertStringContains(reason, "captured movement snapshot")
  end)

  Harness.test("travel-time model built in a build coroutine does not yield from event handlers", function()
    local clock = 0
    local recordYields = function() end
    local options = {
      mapWiseData = {
        nodes = {
          [101] = { c = 0, x = 0, y = 0, z = 1, f = "A" },
          [102] = { c = 0, x = 700, y = 0, z = 1, f = "A" },
        },
        flights = { [101] = { [102] = { s = 10 } } },
      },
      geometry = ToDo.WorldGeometry,
      movement = { { name = "Walk", speed = 7, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { knownFlightPaths = { [101] = true, [102] = true } },
      nowMilliseconds = function() clock = clock + 10; return clock end,
      eventNowMilliseconds = function() return clock end,
      yield = function(message) recordYields(message); coroutine.yield() end,
    }
    local builder = coroutine.create(function() return ToDo.TravelTimeModel.Build(options) end)
    local model, modelError
    repeat
      local resumed, built, reason = coroutine.resume(builder)
      Harness.assertTrue(resumed, built)
      model, modelError = built, reason
    until coroutine.status(builder) == "dead"
    Harness.assertNotNil(model, modelError)

    -- A quest event later estimates new legs outside any coroutine.
    for index = 1, 200 do
      local seconds = model.travelTime({ c = 0, x = index, y = 3 },
        { c = 0, x = 700 - index, y = 5 })
      Harness.assertTrue(seconds > 0)
    end

    -- Lookups during the later goal search keep that phase's status text.
    local messages = {}
    recordYields = function(message) messages[#messages + 1] = message or false end
    local search = coroutine.create(function()
      for index = 1, 400 do
        model.travelTime({ c = 0, x = index, y = 7 }, { c = 0, x = 690 - index, y = 9 })
      end
    end)
    repeat Harness.assertTrue(coroutine.resume(search)) until coroutine.status(search) == "dead"
    Harness.assertTrue(#messages > 0, "lookups yield to the client")
    for _, message in ipairs(messages) do
      Harness.assertEqual(false, message, "a lookup yield replaced the status text")
    end
  end)

  Harness.test("travel models isolate explicit character snapshots without client globals", function()
    local function ambientRead()
      error("The travel library must not read client, catalog, or UI state")
    end
    local library = {
      Ports = { Get = ambientRead, Environment = ambientRead },
      MasterDataCatalog = { GetMapWiseData = ambientRead },
      FlightPathKnowledge = { GetProfile = ambientRead },
      RouteEventTraceState = { NowMilliseconds = ambientRead },
      WalkNetwork = { Yards = function(a, b)
        if a.c ~= b.c then return nil end
        return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
      end },
    }
    loadAddonChunk("WorldGeometry.lua", library)
    loadAddonChunk("TravelTimeModel.lua", library)
    local from, to = { c = 0, x = 0, y = 0 }, { c = 0, x = 700, y = 0 }
    local inputs = {
      mapWiseData = {
        nodes = {
          [101] = { c = 0, x = 0, y = 0, z = 1, f = "A" },
          [102] = { c = 0, x = 700, y = 0, z = 1, f = "A" },
        },
        flights = { [101] = { [102] = { s = 10 } } },
      },
      movement = { { name = "Walk", speed = 7, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { knownFlightPaths = { [101] = true, [102] = true } },
      networkCache = {},
    }
    local first, reason = library.TravelTimeModel.Build(inputs)
    Harness.assertNotNil(first, reason)
    Harness.assertEqual(20, first.travelTime(from, to))
    Harness.assertEqual("flight", first.travelPath(from, to)[1].k)

    local function changed(field, value)
      local copy = {}
      for key, entry in pairs(inputs) do copy[key] = entry end
      copy[field] = value
      return copy
    end
    local undiscovered, discoveryError = library.TravelTimeModel.Build(
      changed("flightPathProfile", { knownFlightPaths = { [101] = true } }))
    Harness.assertNotNil(undiscovered, discoveryError)
    Harness.assertEqual(100, undiscovered.travelTime(from, to))
    local opposing, factionError = library.TravelTimeModel.Build(changed("playerFaction", "Horde"))
    Harness.assertNotNil(opposing, factionError)
    Harness.assertEqual(100, opposing.travelTime(from, to))
    Harness.assertEqual(20, first.travelTime(from, to),
      "building other characters with the same cache must not change an existing model")
    Harness.assertEqual(true, inputs.flightPathProfile.knownFlightPaths[102])

    for _, missing in ipairs({
      { "mapWiseData", "transport snapshot" },
      { "movement", "movement snapshot" },
      { "playerFaction", "valid player faction" },
      { "flightPathProfile", "Flight-path knowledge" },
    }) do
      local model, inputError = library.TravelTimeModel.Build(changed(missing[1], nil))
      Harness.assertEqual(nil, model)
      Harness.assertStringContains(inputError, missing[2])
    end
  end)

  Harness.test("walking network rejects disconnected and uncovered locations", function()
    local library = {}
    loadAddonChunk("WalkNetwork.lua", library)
    loadAddonChunk("WorldGeometry.lua", library)
    library.WalkNetworkData = { cell = 400, ratioAlphabet = "ab~", ratioBase = 1.1,
      continents = { [0] = { nodes = { 0, 0, 1000, 0, 2000, 0 },
        ratios = { "a~", "a" } } } }
    local a, b = { c = 0, x = 0, y = 0 }, { c = 0, x = 1000, y = 0 }
    local disconnected = { c = 0, x = 2000, y = 0 }
    Harness.assertEqual(1000, library.WorldGeometry.WalkingDistance(a, b))
    local yards, reason = library.WorldGeometry.WalkingDistance(a, disconnected)
    Harness.assertNil(yards)
    Harness.assertStringContains(reason, "disconnected")
    yards, reason = library.WorldGeometry.WalkingDistance(a, { c = 0, x = 5000, y = 0 })
    Harness.assertNil(yards)
    Harness.assertStringContains(reason, "outside")
    yards, reason = library.WorldGeometry.WalkingDistance(a, { c = 2991, x = 1, y = 1 })
    Harness.assertNil(yards)
    yards, reason = library.WorldGeometry.WalkingDistance(
      { c = 2991, x = 1, y = 1 }, { c = 2991, x = 2, y = 1 })
    Harness.assertNil(yards)
    Harness.assertStringContains(reason, "coverage")
    Harness.assertEqual(0, library.WorldGeometry.WalkingDistance(a, { c = 0, x = 0, y = 0 }))
    library.WalkNetworkData = { cell = 400, ratioAlphabet = "ab~", ratioBase = 1.1,
      continents = { [0] = { nodes = { 0, 0, 1000, 0 }, ratios = { "?" } } } }
    yards, reason = library.WorldGeometry.WalkingDistance(a, b)
    Harness.assertNil(yards)
    Harness.assertStringContains(reason, "invalid")
    library.WalkNetwork = nil
    Harness.assertNil(library.WorldGeometry.WalkingDistance(a, b))
  end)

  Harness.test("road walking estimates attach to the closest segment without a distance limit", function()
    local library = {}
    loadAddonChunk("WalkNetwork.lua", library)
    library.WalkNetworkData = { cell = 250, ratioAlphabet = "ab~", ratioBase = 1.1,
      continents = { [2991] = {
        nodes = { 0, 0, 100, 0, 100, 100, 1000, 0, 1100, 0 },
        edges = { 1, 2, 100, 2, 3, 100, 4, 5, 100 },
        roadProjection = true,
        roadDistances = { { 100, 200, false, false }, { 100, false, false },
          { false, false }, { 100 } },
      } } }
    local walk = library.WalkNetwork.Yards
    local yards, source = walk({ c = 2991, x = 50, y = 40 },
      { c = 2991, x = 140, y = 75 })
    Harness.assertEqual(205, yards)
    Harness.assertEqual("road-approach-estimate", source)
    Harness.assertEqual(5030, walk({ c = 2991, x = 50, y = -2000 },
      { c = 2991, x = 80, y = -3000 }))
    local unavailable, reason = walk({ c = 2991, x = 50, y = 0 },
      { c = 2991, x = 1050, y = 0 })
    Harness.assertNil(unavailable)
    Harness.assertStringContains(reason, "disconnected")
  end)

  Harness.test("travel preflight uses transport and alternate connected points", function()
    local start = { c = 0, x = 0, y = 0 }
    local dock = { c = 2991, x = 0, y = 0 }
    local geometry = {
      Distance = ToDo.WorldGeometry.Distance,
      DistanceSquared = ToDo.WorldGeometry.DistanceSquared,
      WalkingDistance = function(a, b)
        if a.c ~= b.c then return nil end
        if a.x == 10 or b.x == 10 then return nil end
        return math.abs(a.x - b.x)
      end,
      WalkTime = ToDo.WorldGeometry.WalkTime,
    }
    local model = assert(ToDo.TravelTimeModel.Build({
      mapWiseData = { nodes = {}, ships = {
        { id = "airship", stops = { start, dock }, s = { 30, 30 }, w = 0 },
      } },
      geometry = geometry, movement = { { speed = 1 } }, playerFaction = "Alliance",
      flightPathProfile = { nodes = {} },
    }))
    local disconnected = { c = 0, x = 10, y = 0 }
    local connected = { c = 0, x = 20, y = 0 }
    local alternatives = { kind = "objective", points = { disconnected, connected } }
    local selected, seconds = model.closestStopPoint(alternatives, start)
    Harness.assertEqual(connected, selected)
    Harness.assertEqual(20, seconds)
    local verified, failure = ToDo.TravelTimeModel.ValidateStops({
      alternatives, { kind = "objective", point = dock },
      { kind = "spell", noLocation = true },
    }, start, model.travelTime)
    Harness.assertTrue(verified, failure)
    Harness.assertTrue(model.travelTime(start, dock) < ToDo.TravelTimeModel.UNREACHABLE_TRAVEL_TIME)
    local unreachable = { c = 2991, x = 10, y = 0 }
    verified, failure = ToDo.TravelTimeModel.ValidateStops({
      { kind = "objective", questTitle = "Island task", questID = 123, point = unreachable },
    }, start, model.travelTime)
    Harness.assertNil(verified)
    Harness.assertStringContains(failure, "Island task (quest #123)")
    Harness.assertStringContains(failure, "does not prove")
  end)

  Harness.test("route ordering rejects unverified tasks before publishing", function()
    local published = false
    local ordered, _, _, reason = ToDo.RouteOptimizer.OrderStops({
      { kind = "objective", questTitle = "Disconnected task", questID = 42,
        points = { { c = 2991, x = 1, y = 1 } } },
    }, { c = 0, x = 0, y = 0 }, {
      travelTime = function() return 1000000000 end,
      onIncumbent = function() published = true end,
    })
    Harness.assertNil(ordered)
    Harness.assertFalse(published)
    Harness.assertStringContains(reason, "Disconnected task")
  end)

  Harness.test("travel preflight projects reachable flight discoveries and hearthstone", function()
    local start, bind = { c = 0, x = 0, y = 0 }, { c = 1, x = 0, y = 0 }
    local flight = { c = 1, x = 1, y = 0 }
    local target = { c = 2, x = 1, y = 0 }
    local function travel(from, to, state)
      if from.c == to.c then return math.abs(from.x - to.x) end
      if from.c == 0 and to.c == 2 and state.knownFlightPaths[42] then return 10 end
      return 1000000000
    end
    local tasks = { { kind = "flightPath", flightPathID = 42, point = flight },
      { kind = "objective", point = target } }
    local state = { knownFlightPaths = {}, flightPathStatuses = {} }
    local verified, reason = ToDo.TravelTimeModel.ValidateStops(tasks, start,
      function(a, b) return travel(a, b, state) end, {
        state = state, travelTimeForState = travel,
        hearthstoneAvailable = true, hearthstoneDestination = bind,
      })
    Harness.assertTrue(verified, reason)
    Harness.assertNil(state.knownFlightPaths[42], "preflight must not alter character state")
    verified, reason = ToDo.TravelTimeModel.ValidateStops(tasks, start,
      function(a, b) return travel(a, b, state) end, {
        state = state, travelTimeForState = travel,
      })
    Harness.assertNil(verified)
  end)

  Harness.test("travel preflight refreshes the model after projected flight discoveries", function()
    local west, middle, east = { c = 0, x = 0, y = 0 },
      { c = 0, x = 1000, y = 0 }, { c = 0, x = 2000, y = 0 }
    local geometry = {
      Distance = ToDo.WorldGeometry.Distance,
      DistanceSquared = ToDo.WorldGeometry.DistanceSquared,
      WalkingDistance = function(a, b)
        if a.c == b.c and a.x == b.x and a.y == b.y then return 0 end
      end,
      WalkTime = ToDo.WorldGeometry.WalkTime,
    }
    local model = assert(ToDo.TravelTimeModel.Build({
      mapWiseData = {
        nodes = {
          [1] = { c = 0, x = 0, y = 0, z = 1, f = "A" },
          [2] = { c = 0, x = 1000, y = 0, z = 2, f = "A" },
          [3] = { c = 0, x = 2000, y = 0, z = 3, f = "A" },
        },
        flights = { [1] = { [2] = { s = 10 } }, [2] = { [3] = { s = 10 } } },
        ships = { { id = "boat", stops = { west, middle }, s = { 30, 30 }, w = 0 } },
      },
      geometry = geometry, movement = { { speed = 1 } }, playerFaction = "Alliance",
      flightPathProfile = { knownFlightPaths = { [1] = true, [3] = true } },
    }))
    local state = { knownFlightPaths = { [1] = true, [3] = true }, flightPathStatuses = {} }
    Harness.assertEqual(1000000000, model.travelTimeForState(west, east, state))
    local verified, reason = ToDo.TravelTimeModel.ValidateStops({
      { kind = "flightPath", flightPathID = 2, point = middle },
      { kind = "objective", point = east },
    }, west, model.travelTime, { state = state, travelTimeForState = model.travelTimeForState })
    Harness.assertTrue(verified, reason)
    Harness.assertNil(state.knownFlightPaths[2])
  end)

  Harness.test("travel network cache reuses hubs but respects movement and transit changes", function()
    local distanceCalls = 0
    local geometry = {
      Distance = function(a, b)
        distanceCalls = distanceCalls + 1
        return math.abs(b.x - a.x)
      end,
      WalkingDistance = function(a, b)
        distanceCalls = distanceCalls + 1
        return math.abs(b.x - a.x)
      end,
      WalkTime = function(distance, movement) return distance / movement[1].speed end,
    }
    local from, to = { c = 0, x = 0, y = 0 }, { c = 0, x = 100, y = 0 }
    local ship = { id = "test", stops = { from, to }, s = { 200, 200 }, w = 0 }
    local options = {
      geometry = geometry,
      movement = { { speed = 1, cast = 0 } },
      mapWiseData = { nodes = {}, ships = { ship } },
      playerFaction = "Alliance",
      flightPathProfile = { nodes = {} },
      networkCache = {},
    }
    local function build()
      local model, reason = ToDo.TravelTimeModel.Build(options)
      Harness.assertNotNil(model, reason)
      return model
    end
    local cold = build()
    local coldCalls = distanceCalls
    distanceCalls = 0
    local warm = build()
    Harness.assertTrue(distanceCalls < coldCalls)
    Harness.assertEqual(100, cold.travelTime(from, to))
    Harness.assertEqual(100, warm.travelTime(from, to))
    options.movement = { { speed = 2, cast = 0 } }
    Harness.assertEqual(50, build().travelTime(from, to))
    ship.s = { 1, 1 }
    local changed = build()
    Harness.assertEqual(1, changed.travelTime(from, to))
    Harness.assertEqual(1, #changed.travelPath(from, to))
    options.movement = { { speed = 200, cast = 0 } }
    Harness.assertEqual(0.5, build().travelTime(from, to))
  end)

  Harness.test("travel-time model bounds cross-continent transit optimistically", function()
    local model, modelError = ToDo.TravelTimeModel.Build({
      mapWiseData = {
        nodes = {},
        flights = {},
        ships = {
          {
            id = "cross-continent",
            stops = {
              { c = 0, x = 0, y = 0 },
              { c = 1, x = 100000, y = 100000 },
            },
            s = { 10, 10 },
            w = 0,
          },
        },
      },
      geometry = ToDo.WorldGeometry,
      movement = ToDo.WorldContext.Movement(),
      playerFaction = "Alliance",
      flightPathProfile = { nodes = {} },
      nowMilliseconds = function() return 0 end,
      eventNowMilliseconds = function() return 0 end,
    })

    Harness.assertNotNil(model, modelError)
    Harness.assertNotNil(model.distanceSpeedCeiling)
    Harness.assertEqual(10, model.fastestCrossContinentTransitSeconds,
      "the bound must account for the fastest cross-continent shortcut")
  end)

  Harness.test("greedy task location scoring includes discovered flight paths", function()
    setDiscoveredFlightPaths({ 9801, 9802 })
    local restoreCatalog = setCatalogRouteData({
      nodes = {
        [9801] = { c = 0, x = 100, y = 0, z = 1, n = "West flight master", f = "A" },
        [9802] = { c = 0, x = 10000, y = 0, z = 2, n = "East flight master", f = "A" },
      },
      flights = {
        [9801] = { [9802] = { s = 40 } },
      },
      ships = {},
    })
    ToDo.Ports.Set("mapwise", { RoutePlanner = {} })
    local walkingPoint = { c = 0, x = 1000, y = 0, name = "walking option" }
    local flightPoint = { c = 0, x = 10010, y = 0, name = "flight option" }
    local route, _, travelTime, failure = routeOrdering.OrderStops({
      {
        kind = "objective",
        questTitle = "Choose a task location",
        points = { walkingPoint, flightPoint },
        routeCandidates = { flightPoint },
      },
    }, origin, {}, nil, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual(flightPoint, route[1].point,
      "the greedy scorer should choose the farther point when its flight route is faster")
    Harness.assertTrue(travelTime(origin, flightPoint) < travelTime(origin, walkingPoint))
    restoreCatalog()
  end)

  Harness.test("simulated flight-path discovery enables later flight travel", function()
    local model, modelError = ToDo.TravelTimeModel.Build({
      mapWiseData = {
        nodes = {
          [9801] = { c = 0, x = 100, y = 0, z = 1, n = "West flight master", f = "A" },
          [9802] = { c = 0, x = 5000, y = 0, z = 2, n = "Middle flight master", f = "A" },
          [9803] = { c = 0, x = 9900, y = 0, z = 3, n = "East flight master", f = "A" },
        },
        flights = {
          [9801] = { [9802] = { s = 30 } },
          [9802] = { [9803] = { s = 30 } },
        },
        ships = {},
      },
      geometry = ToDo.WorldGeometry,
      movement = ToDo.WorldContext.Movement(),
      playerFaction = "Alliance",
      flightPathProfile = {
        nodes = {
          ["9801"] = { status = "discovered" },
          ["9803"] = { status = "discovered" },
        },
      },
      nowMilliseconds = function() return 0 end,
      eventNowMilliseconds = function() return 0 end,
    })
    Harness.assertNotNil(model, modelError)
    Harness.assertTrue(model.distanceSpeedCeiling >= 122,
      "the ceiling must include undiscovered flight-path edges")

    local start = { c = 0, x = 100, y = 0 }
    local destination = { c = 0, x = 9900, y = 0 }
    local beforeDiscovery = {
      knownFlightPaths = { [9801] = true, [9803] = true },
      flightPathStatuses = { [9801] = "discovered", [9803] = "discovered" },
    }
    local afterDiscovery = {
      knownFlightPaths = { [9801] = true, [9802] = true, [9803] = true },
      flightPathStatuses = {
        [9801] = "discovered",
        [9802] = "discovered",
        [9803] = "discovered",
      },
    }

    local beforeSeconds =
      model.travelTimeForState(start, destination, beforeDiscovery)
    local afterSeconds =
      model.travelTimeForState(start, destination, afterDiscovery)
    Harness.assertEqual(model.travelTime(start, destination), beforeSeconds)
    Harness.assertTrue(afterSeconds < beforeSeconds,
      "the newly discovered intermediate flight path should enable the multi-hop route")
  end)

  Harness.test("collected mount makes walking preferable to a slower flight", function()
    setDiscoveredFlightPaths({ 9801, 9802 })
    local data = {
      nodes = {
        [9801] = { c = 0, x = 0, y = 0, z = 1, n = "West flight master", f = "A" },
        [9802] = { c = 0, x = 800, y = 0, z = 2, n = "East flight master", f = "A" },
      },
      flights = {
        [9801] = { [9802] = { s = 80 } },
      },
      ships = {},
    }
    local dataCalls = 0
    local restoreCatalog = setCatalogRouteData(data)
    local characterCalls = 0
    local transitPlanner = {
      Data = function()
        dataCalls = dataCalls + 1
        error("route ordering must use cached MapWise route data")
      end,
      Character = function()
        characterCalls = characterCalls + 1
        error("route ordering must use persisted flight-path knowledge")
      end,
    }
    local game = ToDo.Ports.Get("wow")
    local previousMountJournal = game.C_MountJournal
    local destination = { c = 0, x = 800, y = 0, name = "East task" }
    ToDo.Ports.Set("mapwise", { RoutePlanner = transitPlanner })

    local function estimate()
      local route, _, travelTime, failure, _, travelPath = routeOrdering.OrderStops({
        { kind = "objective", questTitle = "East task", points = { destination } },
      }, origin, transitPlanner, nil, nil, true, true)
      Harness.assertNotNil(route, failure)
      return travelTime(origin, destination), travelPath(origin, destination)
    end

    local noMountOK, noMountTime, noMountPath = pcall(estimate)
    game.C_MountJournal = {
      GetMountIDs = function() return { 98001 } end,
      GetMountInfoByID = function(mountID)
        Harness.assertEqual(98001, mountID)
        return "Test Mount", 98001, 0, false, true, 1, true, false, nil, false, false
      end,
    }
    local mountOK, mountTime, mountPath = pcall(estimate)
    game.C_MountJournal = previousMountJournal

    Harness.assertTrue(noMountOK, tostring(noMountTime))
    Harness.assertTrue(mountOK, tostring(mountTime))
    Harness.assertEqual(1, #noMountPath,
      "without a mount, the flight should beat unmounted walking")
    Harness.assertEqual("flight", noMountPath[1].k)
    Harness.assertEqual(0, #mountPath,
      "with a collected mount, walking should beat the flight")
    Harness.assertTrue(mountTime < noMountTime)
    restoreCatalog()
    Harness.assertEqual(0, dataCalls)
    Harness.assertEqual(0, characterCalls)
  end)

  Harness.test("local transit graph supplies flight legs and removes them after arrival", function()
    setDiscoveredFlightPaths({ 101, 102 })
    local data = {
      nodes = {
        [101] = { c = 0, x = 100, y = 0, z = 1, n = "West flight master", f = "A" },
        [102] = { c = 0, x = 10000, y = 0, z = 2, n = "East flight master", f = "A" },
      },
      flights = {
        [101] = { [102] = { s = 40 } },
      },
      ships = {},
    }
    local dataCalls = 0
    local restoreCatalog = setCatalogRouteData(data)
    local characterCalls = 0
    local transitPlanner = {
      Data = function()
        dataCalls = dataCalls + 1
        error("route ordering must use cached MapWise route data")
      end,
      Character = function()
        characterCalls = characterCalls + 1
        error("route ordering must use persisted flight-path knowledge")
      end,
    }
    ToDo.Ports.Set("mapwise", { RoutePlanner = transitPlanner })
    local destination = { c = 0, x = 10100, y = 0, name = "East task" }
    local route, _, travelTime, failure, _, travelPath = routeOrdering.OrderStops({
      { kind = "objective", questTitle = "East task", points = { destination } },
    }, origin, transitPlanner, nil, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertTrue(travelTime(origin, destination) < 100)
    local flightLegs = travelPath(origin, destination)
    Harness.assertEqual(1, #flightLegs)
    Harness.assertEqual("flight", flightLegs[1].k)
    Harness.assertEqual(101, flightLegs[1].fromTaxi)
    Harness.assertEqual(102, flightLegs[1].toTaxi)
    Harness.assertEqual(50, flightLegs[1].s)
    Harness.assertEqual(40, flightLegs[1].ride)
    restoreCatalog()
    Harness.assertEqual(0, dataCalls)
    Harness.assertEqual(0, characterCalls)

    local travelPathCalls = 0
    routeOrdering.TravelPath = function(from, to)
      travelPathCalls = travelPathCalls + 1
      return travelPath(from, to)
    end
    routeOrdering.TravelLegCache = nil
    local routeStops = {
      { kind = "objective", point = data.nodes[101] },
      { kind = "objective", point = destination },
    }
    local rowsByStep, rowCount =
      routeOrdering.GetTravelLegsForStops(origin, routeStops, 1)
    Harness.assertEqual(1, rowCount)
    Harness.assertEqual(0, #(rowsByStep[1] or {}))
    Harness.assertEqual(1, #rowsByStep[2])
    local displaySteps = routeOrdering.BuildDisplaySteps(routeStops, rowsByStep)
    Harness.assertEqual(3, #displaySteps)
    Harness.assertEqual("task", displaySteps[1].type)
    Harness.assertEqual("travel", displaySteps[2].type)
    Harness.assertEqual(2, displaySteps[2].stepIndex)
    Harness.assertEqual("flight", displaySteps[2].leg.k)
    Harness.assertEqual("task", displaySteps[3].type)

    local callsAfterFirstDisplay = travelPathCalls
    rowsByStep = routeOrdering.GetTravelLegsForStops(origin, routeStops, 1)
    Harness.assertEqual(callsAfterFirstDisplay, travelPathCalls,
      "re-rendering an unchanged route should reuse computed travel legs")

    rowsByStep, rowCount =
      routeOrdering.GetTravelLegsForStops(data.nodes[102], { routeStops[2] }, 1)
    Harness.assertEqual(0, rowCount)
    Harness.assertEqual(0, #routeOrdering.GetTravelLegs(data.nodes[102], destination),
      "the travel task should disappear once the player reaches the flight destination")
    routeOrdering.TravelPath = nil
    routeOrdering.TravelLegCache = nil

    local landedLegs = travelPath(data.nodes[102], destination)
    Harness.assertEqual(0, #landedLegs)
  end)

  Harness.test("task edges are materialized with travel costs and legs", function()
    local originalPath = routeOrdering.TravelPath
    local originalCache = routeOrdering.TravelLegCache
    local first = { c = 0, x = 10, y = 0 }
    local second = { c = 0, x = 20, y = 0 }
    local third = { c = 0, x = 30, y = 0 }
    local bindPoint = { c = 0, x = 100, y = 0 }
    routeOrdering.TravelPath = function(from, to)
      return { { k = "flight", a = from, b = to } }
    end
    routeOrdering.TravelLegCache = nil

    local edges = routeOrdering.BuildTaskEdges({
      { point = first },
      { point = second },
      { point = third, hearthstoneBefore = true },
    }, function(from, to)
      return math.abs(to.x - from.x)
    end, bindPoint)

    Harness.assertNil(edges[1])
    Harness.assertEqual(first, edges[2].from)
    Harness.assertEqual(second, edges[2].to)
    Harness.assertEqual(10, edges[2].seconds)
    Harness.assertEqual("flight", edges[2].legs[1].k)
    Harness.assertEqual(bindPoint, edges[3].from)
    Harness.assertEqual(70, edges[3].seconds)
    Harness.assertTrue(edges[3].hearthstone)

    routeOrdering.TravelPath = originalPath
    routeOrdering.TravelLegCache = originalCache
    routeOrdering.TaskEdges = nil
  end)

  Harness.test("task edges preserve location-free actions and report missing locations", function()
    local model, reason = ToDo.TravelTimeModel.Build({
      mapWiseData = { nodes = {}, flights = {}, ships = {} },
      geometry = ToDo.WorldGeometry,
      movement = { { name = "Walk", speed = 7, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { nodes = {} },
    })
    Harness.assertNotNil(model, reason)
    local first = { c = 0, x = 10, y = 0 }
    local last = { c = 0, x = 80, y = 0 }
    local steps = {
      { kind = "objective", point = first },
      { kind = "objective", noLocation = true },
      { kind = "turnin", point = last },
      { kind = "objective" },
      { kind = "turnin", point = first },
    }
    local edges = routeOrdering.BuildTaskEdges(steps, model.travelTime)
    Harness.assertEqual(0, edges[2].seconds)
    Harness.assertEqual(first, edges[3].from)
    Harness.assertEqual(model.travelTime(first, last), edges[3].seconds)
    Harness.assertNil(edges[4].seconds)
    Harness.assertNil(edges[5].seconds)
    Harness.assertStringContains(ToDo.RouteGapText(steps[3], steps[4], edges[4]),
      "Location unavailable")
  end)

  Harness.test("book turn-in has no forced dependency on future pickups", function()
    local pickupPoint = { c = 0, x = 1000, y = 0, name = "book pickup" }
    local librarianPoint = { c = 0, x = 1, y = 0, name = "librarian" }
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "bookTurnIn",
        questTitle = "Turn in books",
        points = { librarianPoint },
        bookTasks = { { itemID = 6010 } },
      },
      {
        kind = "bookPickup",
        questTitle = "Pick up book",
        points = { pickupPoint },
        bookItemID = 6010,
      },
    }, origin, planner, function(from, to)
      if from == origin and to == librarianPoint then return 1 end
      if from == origin and to == pickupPoint then return 10 end
      return 1
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual("bookTurnIn", route[1].kind)
    Harness.assertEqual("bookPickup", route[2].kind)
  end)

  Harness.test("a full quest log keeps pickups in the route and reports the overflow", function()
    local activeQuests = {}
    for questID = 1, 40 do activeQuests[questID] = true end
    ToDo.Ports.Set("wow", fixtures.FakeWoWClient.new({ quests = activeQuests }))
    local route, _, _, failure = routeOrdering.OrderStops({
      { kind = "availableQuest", questID = 41, questTitle = "Pickup one",
        points = { { c = 0, x = 1, y = 0 } } },
      { kind = "availableQuest", questID = 42, questTitle = "Pickup two",
        points = { { c = 0, x = 2, y = 0 } } },
      { kind = "turnin", questID = 1, questTitle = "Turn-in one",
        points = { { c = 0, x = 10, y = 0 } } },
    }, origin, planner, function(from, to)
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    Harness.assertEqual(3, #route)
    Harness.assertEqual("Pickup one", route[1].questTitle)
    local overflowIndex, peak = ToDo.ActionState.QuestLogOverflow(
      ToDo.RouteEventPolicy.ReadQuestLogEntryCount(ToDo.Ports.Get("wow")), route)
    Harness.assertEqual(1, overflowIndex)
    Harness.assertEqual(42, peak)
  end)

  Harness.test("the task list shows recommended abandons for quests still in the log", function()
    local game = fixtures.FakeWoWClient.new({ quests = { [20] = true } })
    local widgets = installFakeUI(game)
    local routeSteps = { { kind = "objective", questID = 30, routeKey = "objective:30",
      questTitle = "Route quest" } }
    routeSteps.recommendedAbandons = {
      { questID = 20, title = "Held late quest", reason = "No objective progress yet." },
      { questID = 21, title = "Already abandoned", reason = "Gone." },
    }
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "200 yd", 1 end,
      WorldContext = { Player = function() return nil end },
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return {} end,
        Route = function() return routeSteps end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
      }, {
        Number = function(value) return type(value) == "number" and value == value end,
        SelectedQuestIDs = function() return nil, nil, "" end,
        StartSourceTaskCountRefresh = function() end,
        StepLocation = function() return "Elwynn Forest" end,
        HasWorldPoint = function() return false end,
        CountUnmappedRows = function() return 0 end,
        TaskSourceIcon = function() return nil end,
        DurationText = function() return "1 min" end,
      })
      windows.CreateWindow()
      local abandonRows = {}
      for _, widget in ipairs(widgets) do
        if widget.shown and type(widget.step) == "table" and widget.step.kind == "abandon" then
          abandonRows[#abandonRows + 1] = widget
        end
      end
      Harness.assertEqual(1, #abandonRows)
      Harness.assertEqual("Held late quest", abandonRows[1].title.text)
      Harness.assertEqual("Why: No objective progress yet.", abandonRows[1].detail.text)
      Harness.assertEqual("[-] RECOMMENDED ABANDONS (1)",
        windows.frame.abandonSection.header.label.text)
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("a planned book hand-in follows its pickup task", function()
    local pickupKey = "book-pickup:1234"
    local turnInKey = "book-turn-in:1234"
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "bookPickup",
        bookItemID = 1234,
        routeKey = pickupKey,
        followupStopKeys = { turnInKey },
        points = { { c = 0, x = 200, y = 0 } },
      },
      {
        kind = "bookTurnIn",
        bookItemID = 1234,
        routeKey = turnInKey,
        requiredStopKeys = { pickupKey },
        futureBookTurnIn = true,
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "objective",
        questID = 9001,
        points = { { c = 0, x = 20, y = 0 } },
      },
    }, origin, planner, function(from, to)
      return math.abs(from.x - to.x)
    end, nil, true, true)

    Harness.assertNotNil(route, failure)
    local pickupIndex, turnInIndex
    for index, stop in ipairs(route) do
      if stop.routeKey == pickupKey then pickupIndex = index end
      if stop.routeKey == turnInKey then turnInIndex = index end
    end
    Harness.assertNotNil(pickupIndex)
    Harness.assertNotNil(turnInIndex)
    Harness.assertTrue(pickupIndex < turnInIndex)
  end)

  Harness.test("quest XP is projected without an XP-per-time route objective", function()
    local projection = ToDo.QuestXPProjection
    Harness.assertEqual("travelTime", ToDo.RouteObjective.Normalize(nil))
    Harness.assertEqual(320, projection.AdjustReward(315, 40, 40, 60),
      "Questie rounds the level-adjusted reward before applying bonuses")
    Harness.assertEqual(2900, projection.AdjustReward(3600, 43, 49, 60),
      "quest 625 matches the observed level-49 client reward")
    Harness.assertEqual(2050, projection.AdjustReward(3450, 42, 49, 60),
      "quest 712 matches the observed level-49 client reward")
    Harness.assertEqual(5600, projection.AdjustReward(5600, 44, 49, 60),
      "quest 735 matches the observed level-49 client reward")
    Harness.assertEqual(1350, projection.AdjustReward(2700, 34, 49, 60),
      "quest 93585 matches the observed 50% lower XP floor")
    Harness.assertEqual(1400, projection.AdjustReward(2750, 35, 49, 60),
      "quest 1389 matches the observed 50% lower XP floor")
    Harness.assertEqual(0, projection.AdjustReward(1000, 60, 60, 60),
      "quests stop granting XP at the player level cap")
    local turnin = { kind = "turnin", questID = 8000, questXPBase = 315, questXPLevel = 40 }
    local initial = projection.CreateState(40, 0, projection.XPToNextLevel(40), 60)
    local projectedXP = projection.ProjectRoute({ turnin }, initial)
    Harness.assertEqual(320, projectedXP, "goal candidates use the shared XP projection")
    local xpState = projection.CreateState(30, 40000, 47400, 60)
    Harness.assertNotNil(xpState)
    local clientState = projection.FromClient({
      UnitLevel = function() return 30 end,
      UnitXP = function() return 40000 end,
      UnitXPMax = function() return 47400 end,
      GetMaxPlayerLevel = function() return 60 end,
    })
    Harness.assertEqual(30, clientState.level)
    local unsupportedState, unsupportedReason = projection.FromClient({
      UnitLevel = function() return 30 end,
      UnitXP = function() return 40000 end,
      UnitXPMax = function() return 50000 end,
      GetMaxPlayerLevel = function() return 60 end,
    })
    Harness.assertNil(unsupportedState)
    Harness.assertStringContains(unsupportedReason, "does not match")

    local lowQuest = {
      kind = "turnin",
      questID = 8001,
      questTitle = "Lower-level turn-in",
      questXPBase = 5000,
      questXPLevel = 25,
      points = { { c = 0, x = 1.05, y = 0 } },
    }
    local highQuest = {
      kind = "turnin",
      questID = 8002,
      questTitle = "Higher-level turn-in",
      questXPBase = 10000,
      questXPLevel = 30,
      points = { { c = 0, x = 1, y = 0 } },
    }
    local lowerFirstXP, lowerFirstState, lowerFirstRewards =
      projection.ProjectRoute({ lowQuest, highQuest }, xpState)
    local higherFirstXP, _, higherFirstRewards =
      projection.ProjectRoute({ highQuest, lowQuest }, xpState)
    Harness.assertEqual(15000, lowerFirstXP)
    Harness.assertEqual(5000, lowerFirstRewards[lowQuest].reward)
    Harness.assertEqual(14000, higherFirstXP)
    Harness.assertEqual(4000, higherFirstRewards[lowQuest].reward,
      "the later low-level quest loses XP after the projected level-up")
    Harness.assertEqual(31, lowerFirstState.level)

    local countFallbackStop = {}
    ToDo.QuestObjectiveProgress.ApplyTaskMetadata(countFallbackStop,
      { kind = "npc", count = 4 }, { Type = "monster" },
      { kind = "monster", numFulfilled = 1 })
    Harness.assertEqual("kill", countFallbackStop.objectiveTaskType)
    Harness.assertEqual(4, countFallbackStop.objectiveRequired,
      "Questie goal counts fill missing live objective totals")
    Harness.assertEqual(1, countFallbackStop.objectiveCurrent)
    Harness.assertTrue(countFallbackStop.objectiveCurrentKnown)

    local activitySeconds, approximateActivityCount =
      projection.EstimateTaskSeconds({
        {
          kind = "objective",
          objectiveTaskType = "kill",
          objectiveCurrent = 2,
          objectiveCurrentKnown = true,
          objectiveRequired = 5,
        },
        {
          kind = "objective",
          objectiveTaskType = "collect",
          objectiveCurrent = 4,
          objectiveCurrentKnown = true,
          objectiveRequired = 10,
        },
      })
    Harness.assertEqual(9 * 60, activitySeconds,
      "activity time uses remaining kill and item counts")
    Harness.assertEqual(0, approximateActivityCount)

    local annotatedStop = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      details = { "Keep this source detail." },
    }
    projection.EstimateTaskSeconds({ annotatedStop }, true)
    annotatedStop.objectiveCurrent = 1
    projection.EstimateTaskSeconds({ annotatedStop }, true)
    local activityDetails = 0
    for _, detail in ipairs(annotatedStop.details) do
      if detail:match("^Estimated activity time:") then
        activityDetails = activityDetails + 1
        Harness.assertStringContains(detail, "1 minute for 1 remaining item")
      end
    end
    Harness.assertEqual(1, activityDetails,
      "re-estimating an incumbent replaces its old activity detail")
    Harness.assertEqual("Keep this source detail.", annotatedStop.details[1])

    local dungeonSeconds = projection.EstimateTaskSeconds({
      { kind = "dungeonEntry", routeKey = "dungeon-entry:test" },
      { kind = "dungeonEntry", routeKey = "dungeon-entry:test" },
      {
        kind = "objective",
        objectiveTaskType = "kill",
        objectiveRequired = 20,
        objectiveCurrent = 3,
        objectiveCurrentKnown = true,
        requiredStopKeys = { "dungeon-entry:test" },
      },
      { kind = "objective", objectiveTaskType = "collect" },
    })
    Harness.assertEqual(60, dungeonSeconds,
      "dungeon traversal is travel time, not objective activity time")

    local fallbackSeconds, fallbackCount = projection.EstimateTaskSeconds({
      { kind = "objective", objectiveTaskType = "kill" },
    })
    Harness.assertEqual(60, fallbackSeconds)
    Harness.assertEqual(1, fallbackCount,
      "an unknown objective count uses a flagged one-minute fallback")

    local levelAdjustedStop = {
      kind = "objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPTargets = {
        { npcID = 702, minLevel = 20, maxLevel = 20 },
      },
    }
    Harness.assertEqual(2, projection.MobLevelTimeMultiplier(levelAdjustedStop, 19),
      "one level above the player doubles the task-time estimate")
    Harness.assertEqual(8, projection.MobLevelTimeMultiplier(levelAdjustedStop, 17),
      "three levels above the player is eight times slower")
    Harness.assertEqual(0.5, projection.MobLevelTimeMultiplier(levelAdjustedStop, 21),
      "one level below the player halves the task-time estimate")
    Harness.assertEqual(0.25, projection.MobLevelTimeMultiplier(levelAdjustedStop, 25),
      "much lower mobs keep a floor for looting and walking between them")
    Harness.assertEqual(4 * 60,
      projection.EstimateStopTaskSeconds(levelAdjustedStop, 19))
    Harness.assertEqual(60,
      projection.EstimateStopTaskSeconds(levelAdjustedStop, 21))
    local durationCurve =
      projection.EstimateTaskSecondsByPlayerLevel(levelAdjustedStop)
    Harness.assertEqual(64 * 60, durationCurve[15])
    Harness.assertEqual(2 * 60, durationCurve[20])
    Harness.assertEqual(30, durationCurve[25])

    local function routeTime(from, to)
      if from == origin and to == highQuest.points[1] then return 1 end
      if from == origin and to == lowQuest.points[1] then return 1.05 end
      return 0.1
    end
    local travelRoute, _, _, travelError = routeOrdering.OrderStops({
      lowQuest, highQuest,
    }, origin, planner, routeTime, nil, true, true)
    Harness.assertNotNil(travelRoute, travelError)
    Harness.assertEqual("Higher-level turn-in", travelRoute[1].questTitle,
      "the default objective keeps the shortest estimated travel order")

    local xpRoute, _, _, xpError = routeOrdering.OrderStops({
      lowQuest, highQuest,
    }, origin, planner, routeTime, nil, true, true, nil,
    "travelTime", xpState)
    Harness.assertNotNil(xpRoute, xpError)
    Harness.assertEqual("Higher-level turn-in", xpRoute[1].questTitle)
    Harness.assertEqual(14000, xpRoute.projectedQuestXP)
    Harness.assertEqual(31, xpRoute.projectedPlayerLevelAfter)
    Harness.assertStringContains(
      xpRoute[1].details[1], "10000 XP at player level 30")

    local levelUpState = projection.CreateState(20, 23000, 23200, 60)
    local levelUpTurnIn = {
      kind = "turnin",
      questTitle = "Level-up turn-in",
      questXPBase = 1000,
      questXPLevel = 20,
      points = { { c = 0, x = 1, y = 0 } },
    }
    local higherLevelObjective = {
      kind = "objective",
      questTitle = "Higher-level mob objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 1,
      mobXPTargets = { { npcID = 803, minLevel = 25, maxLevel = 25 } },
      points = { { c = 0, x = 2, y = 0 } },
    }
    local initialObjectiveSeconds =
      projection.EstimateStopTaskSeconds(higherLevelObjective, 20)
    local levelAdjustedRoute, _, _, levelAdjustedError =
      routeOrdering.OrderStops({ levelUpTurnIn, higherLevelObjective },
        origin, planner, routeTime, nil, true, true, nil,
        "travelTime", levelUpState)
    Harness.assertNotNil(levelAdjustedRoute, levelAdjustedError)
    Harness.assertEqual("Level-up turn-in",
      levelAdjustedRoute[1].questTitle)
    Harness.assertEqual(21, levelAdjustedRoute[2].projectedPlayerLevel)
    Harness.assertTrue(
      levelAdjustedRoute[2].estimatedTaskSeconds < initialObjectiveSeconds,
      "route estimates must use the projected level at each stop")
    for _, step in ipairs(xpRoute) do
      Harness.assertNotNil(step.estimatedTravelSeconds)
      Harness.assertNotNil(step.estimatedTaskSeconds)
      Harness.assertEqual(step.estimatedTravelSeconds + step.estimatedTaskSeconds,
        step.estimatedTotalSeconds)
    end
    Harness.assertEqual(
      "Estimated time: 2.0 min total (1.5 min travel + 0.5 min activity); estimated XP: 123.",
      routeOrdering.TaskEstimateDescription({
        estimatedTravelSeconds = 90,
        estimatedTaskSeconds = 30,
        estimatedTotalSeconds = 120,
        projectedXP = 123,
      }))
    Harness.assertStringContains(
      routeOrdering.TaskEstimateDescription({
        estimatedTravelSeconds = 60,
        estimatedTaskSeconds = 0,
        estimatedTotalSeconds = 60,
      }),
      "XP estimate unavailable")
    local heading, travelEstimate = routeOrdering.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "improving",
      routeBuildGoalUnverified = false,
      estimatedTravelSeconds = 3665,
    }, 3)
    Harness.assertEqual(
      "ROUTE TASKS (3) - FINDING A BETTER SOLUTION", heading)
    Harness.assertEqual("Estimated total travel: 1h 01m", travelEstimate)

    heading = routeOrdering.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "improvingPartial",
    }, 3)
    Harness.assertEqual(
      "ROUTE TASKS (3) - IMPROVING PARTIAL ROUTE (GOAL NOT REACHED)", heading)

    heading = routeOrdering.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "firstSolution",
      routeBuildGoalUnverified = true,
    }, 3)
    Harness.assertEqual(
      "ROUTE TASKS (3) - NEAREST-FIRST DRAFT (SEARCHING FOR GOAL ROUTE)", heading)

    heading = routeOrdering.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "orderingPreview",
      routeBuildGoalUnverified = true,
    }, 3)
    Harness.assertEqual(
      "ROUTE TASKS (3) - NEAREST-FIRST DRAFT (GOALS NOT CHECKED)", heading)

    heading = routeOrdering.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "ordering",
      routeBuildGoalUnverified = false,
    }, 3)
    Harness.assertEqual("ROUTE TASKS (3) - ROUTE ORDERING", heading)

    heading, travelEstimate = routeOrdering.FormatRouteHeader({
      goalSearch = { status = "optimalWithinCandidates", exact = true },
      estimatedTravelSeconds = 125,
      projectedRouteXP = 12345,
      projectedPlayerLevelAfter = 2,
      {},
    }, 2)
    Harness.assertEqual("ROUTE TASKS (2) - BEST ROUTE (OPTIMAL)", heading)
    Harness.assertEqual(
      "Estimated total travel: 2m 05s · Projected path XP: 12345",
      travelEstimate)

    heading = routeOrdering.FormatRouteHeader({
      goalSearch = { status = "bestFound", exact = false },
      {},
    }, 1)
    Harness.assertEqual("ROUTE TASKS (1) - BEST ROUTE (NOT PROVEN OPTIMAL)", heading)

    heading = routeOrdering.FormatRouteHeader({
      goalSearch = { status = "partial", exact = false },
      {},
    }, 1)
    Harness.assertEqual("ROUTE TASKS (1) - PARTIAL ROUTE (GOAL NOT REACHED)", heading)
    heading = routeOrdering.FormatRouteHeader({
      goalSearch = { status = "stale", partial = true },
      {},
    }, 1)
    Harness.assertEqual("ROUTE TASKS (1) - PARTIAL ROUTE (GOAL NOT REACHED)", heading)

    local function outcome(search, building, route)
      route = route or { {} }
      route.goalSearch = search
      return routeOrdering.SearchOutcome(route, building)
    end
    Harness.assertNil(routeOrdering.SearchOutcome({}, false))
    Harness.assertEqual("Searching · showing best so far", outcome(nil, true).label)
    Harness.assertEqual("Searching · showing previous route",
      routeOrdering.SearchOutcome({ {} }, true, false).label)
    Harness.assertEqual("Draft · nearest-first order, goals not checked",
      outcome(nil, true, { {}, routeBuildGoalUnverified = true }).label)
    Harness.assertEqual("Travel-time order · no goal search", outcome(nil).label)
    local optimal = outcome({ status = "optimalWithinCandidates", exact = true,
      candidateCount = 12, expandedStates = 340 })
    Harness.assertEqual("Optimal route · search complete", optimal.label)
    Harness.assertEqual("good", optimal.tone)
    Harness.assertStringContains(optimal.detail, "12 candidate tasks, 340 states explored")
    local paused = routeOrdering.SearchOutcome({ {} }, true, true, true)
    Harness.assertEqual("Paused", paused.label)
    Harness.assertStringContains(paused.detail, "Resume")
    Harness.assertEqual("Best found · stopped: 5-min time limit", outcome({
      status = "bestFound", timeBudgetMinutes = 5, terminationReason = "searchWorkStopped",
      depthLimitReached = true, maxDepth = 50 }).label)
    Harness.assertEqual("Best found · stopped: 50-action depth limit", outcome({
      status = "bestFound", depthLimitReached = true, maxDepth = 50 }).label)
    Harness.assertEqual("Best found · stopped: 2000-state search limit", outcome({
      status = "bestFound", terminationReason = "maxExpansions", maxExpansions = 2000 }).label)
    Harness.assertEqual("Best found · stopped: you stopped the search", outcome({
      status = "bestFound", cancelled = true }).label)
    Harness.assertEqual("Best found · search complete, task clustering on", outcome({
      status = "bestFound", groupedCandidateSkips = 3 }).label)
    Harness.assertEqual("Partial route · stopped: 50-action depth limit", outcome({
      status = "partial", partial = true, depthLimitReached = true, maxDepth = 50 }).label)
    Harness.assertEqual("Search error · dead end", outcome({
      status = "deadEnd", terminationReason = "deadEnd" }).label)
    Harness.assertEqual("Unverified preview · stopped: 5-min time limit", outcome({
      status = "limit", unverified = true, timeBudgetMinutes = 5 }).label)
    Harness.assertEqual("Outdated · progress changed during search", outcome({
      status = "stale", snapshotChanged = true, exact = false }).label)

    local unavailableXP
    heading, unavailableXP = routeOrdering.FormatRouteHeader({
      estimatedTravelSeconds = 60,
      {},
    }, 1)
    Harness.assertEqual(
      "Estimated total travel: 1m 00s · Projected path XP unavailable",
      unavailableXP)

    local xpOnlyEstimate
    heading, xpOnlyEstimate = routeOrdering.FormatRouteHeader({
      projectedRouteXP = 500,
      projectedPlayerLevelAfter = 3,
      {},
    }, 1)
    Harness.assertEqual("Projected path XP: 500", xpOnlyEstimate)

    heading = routeOrdering.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "improving",
      routeBuildGoalUnverified = false,
    }, 4)
    Harness.assertEqual(
      "ROUTE TASKS (4) - FINDING A BETTER SOLUTION", heading)
    Harness.assertTrue(xpRoute.xpPerEstimatedHour > 0)

    local activityStop = {
      kind = "objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 100,
      points = { { c = 0, x = 0, y = 0 } },
    }
    local function taskAwareTravelTime(from, to)
      if from.x == to.x and from.y == to.y then return 0 end
      if from.x == 0 and to.x == highQuest.points[1].x then return 1 end
      if from.x == 0 and to.x == lowQuest.points[1].x then return 1.05 end
      return 0.1
    end
    local taskAwareRoute, _, _, taskAwareError = routeOrdering.OrderStops({
      lowQuest, highQuest, activityStop,
    }, origin, planner, taskAwareTravelTime, nil, true, true, nil,
    "travelTime", xpState)
    Harness.assertNotNil(taskAwareRoute, taskAwareError)
    local firstTurnIn
    for _, step in ipairs(taskAwareRoute) do
      if step.kind == "turnin" then
        firstTurnIn = step
        break
      end
    end
    Harness.assertEqual("Higher-level turn-in", firstTurnIn.questTitle)
    Harness.assertEqual(100 * 60, taskAwareRoute.estimatedTaskSeconds)

    local missingXPRoute, _, _, missingXPError = routeOrdering.OrderStops({
      {
        kind = "turnin",
        questTitle = "Missing XP record",
        points = { { c = 0, x = 1, y = 0 } },
      },
    }, origin, planner, routeTime, nil, true, true, nil,
    "travelTime", xpState)
    Harness.assertNotNil(missingXPRoute, missingXPError)
  end)

  Harness.test("shortest-time ordering is independent of XP rewards", function()
    local projection = ToDo.QuestXPProjection
    local xpState = projection.CreateState(30, 47000, 47400, 60)
    local objective = {
      kind = "objective",
      questTitle = "Nearby kill objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 3,
      mobXPTargets = { { npcID = 503, minLevel = 30, maxLevel = 30 } },
      points = { { c = 0, x = 1, y = 0 } },
    }
    local turnIn = {
      kind = "turnin",
      questTitle = "Already completed quest",
      questXPBase = 5000,
      questXPLevel = 25,
      points = { { c = 0, x = 2, y = 0 } },
    }
    local objectiveFirstXP, _, objectiveFirstRewards =
      projection.ProjectRoute({ objective, turnIn }, xpState)
    local turnInFirstXP, _, turnInFirstRewards =
      projection.ProjectRoute({ turnIn, objective }, xpState)

    Harness.assertEqual(4585, objectiveFirstXP)
    Harness.assertEqual(4000, objectiveFirstRewards[turnIn].reward,
      "the quest reward is lower after the objective levels the player")
    Harness.assertEqual(5537, turnInFirstXP)
    Harness.assertEqual(5000, turnInFirstRewards[turnIn].reward,
      "handing in the completed quest first preserves its current-level reward")

    local function travelTime(from, to)
      return math.abs(from.x - to.x)
    end
    local shortestRoute, _, _, shortestError = routeOrdering.OrderStops({
      objective, turnIn,
    }, origin, planner, travelTime, nil, true, true, nil, "travelTime", xpState)
    Harness.assertNotNil(shortestRoute, shortestError)
    Harness.assertEqual("Nearby kill objective", shortestRoute[1].questTitle,
      "shortest-travel mode intentionally chooses the nearer objective")

    local xpRoute, _, _, xpError = routeOrdering.OrderStops({
      objective, turnIn,
    }, origin, planner, travelTime, nil, true, true, nil,
    "travelTime", xpState)
    Harness.assertNotNil(xpRoute, xpError)
    Harness.assertEqual("Nearby kill objective", xpRoute[1].questTitle)
    Harness.assertEqual(4585, xpRoute.projectedRouteXP)
    Harness.assertEqual(4000, xpRoute.projectedQuestXP)
    Harness.assertEqual(585, xpRoute.projectedMobXP)
  end)

  Harness.test("route order does not maximize XP per estimated hour", function()
    local xpState = ToDo.QuestXPProjection.CreateState(30, 47000, 47400, 60)
    local firstObjective = {
      kind = "objective",
      questTitle = "First nearby objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPTargets = { { npcID = 503, minLevel = 30, maxLevel = 30 } },
      points = { { c = 0, x = 1, y = 0 } },
    }
    local secondObjective = {
      kind = "objective",
      questTitle = "Second nearby objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPTargets = { { npcID = 504, minLevel = 30, maxLevel = 30 } },
      points = { { c = 0, x = 2, y = 0 } },
    }
    local turnIn = {
      kind = "turnin",
      questTitle = "Completed lower-level quest",
      questXPBase = 5000,
      questXPLevel = 25,
      points = { { c = 0, x = 3, y = 0 } },
    }
    local function travelTime(from, to)
      return math.abs(from.x - to.x)
    end
    local objectiveFirstXP = ToDo.QuestXPProjection.ProjectRoute({
      firstObjective, secondObjective, turnIn,
    }, xpState)
    local turnInFirstXP = ToDo.QuestXPProjection.ProjectRoute({
      turnIn, secondObjective, firstObjective,
    }, xpState)
    local splitObjectivesXP = ToDo.QuestXPProjection.ProjectRoute({
      firstObjective, turnIn, secondObjective,
    }, xpState)
    Harness.assertEqual(4764, objectiveFirstXP)
    Harness.assertEqual(5716, turnInFirstXP)
    Harness.assertEqual(5748, splitObjectivesXP,
      "one objective can be completed first if its XP does not yet trigger a level-up")
    local route, _, _, routeError = routeOrdering.OrderStops({
      firstObjective, secondObjective, turnIn,
    }, origin, planner, travelTime, nil, true, true, nil,
    "travelTime", xpState)

    Harness.assertNotNil(route, routeError)
    Harness.assertEqual("First nearby objective", route[1].questTitle)
    Harness.assertEqual("Second nearby objective", route[2].questTitle)
    Harness.assertEqual("Completed lower-level quest", route[3].questTitle)
    Harness.assertEqual(4764, route.projectedRouteXP)
  end)

  Harness.test("mob XP estimates objective kills and item farming before turn-ins", function()
    local projection = ToDo.QuestXPProjection
    local npcIDs = ToDo.QuestObjectiveProgress.MobTargetIDs(
      { kind = "npc", id = 503 },
      { RootId = 503, IdList = { 503, 504 } })
    Harness.assertEqual(2, #npcIDs)
    Harness.assertEqual(503, npcIDs[1])
    Harness.assertEqual(504, npcIDs[2])
    Harness.assertEqual(195, projection.MobKillXP(30, 30))
    Harness.assertEqual(158, projection.MobKillXP(21, 20))
    Harness.assertEqual(110, projection.MobKillXP(18, 20))
    Harness.assertEqual(0, projection.MobKillXP(13, 20),
      "gray-level mobs award no XP")

    local xpState = projection.CreateState(30, 47100, 47400, 60)
    local killStop = {
      kind = "objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPTargets = { { npcID = 503, minLevel = 30, maxLevel = 30 } },
    }
    local turnIn = {
      kind = "turnin",
      questTitle = "Follow-up turn-in",
      questXPBase = 500,
      questXPLevel = 25,
    }
    local totalXP, finalState, byStop =
      projection.ProjectRoute({ killStop, turnIn }, xpState)
    Harness.assertEqual(790, totalXP)
    Harness.assertEqual(390, byStop[killStop].reward)
    Harness.assertEqual(31, byStop[killStop].levelAfter)
    Harness.assertEqual(31, byStop[turnIn].level,
      "mob XP level-ups affect the following quest reward")
    Harness.assertEqual(400, byStop[turnIn].reward)
    Harness.assertEqual(31, finalState.level)

    local collectStop = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPRequireTargetID = true,
      mobXPTargets = {
        { npcID = 601, minLevel = 30, maxLevel = 30, dropRatePercent = 25 },
      },
      point = { recordID = 601 },
    }
    local collectionXP, _, collectionByStop =
      projection.ProjectRoute({ collectStop }, projection.CreateState(30, 40000, 47400, 60))
    Harness.assertEqual(1560, collectionXP)
    Harness.assertEqual(8, collectionByStop[collectStop].kills,
      "two items at a 25% drop rate require eight expected mob kills")
    local collectionSeconds =
      projection.EstimateTaskSeconds({ collectStop })
    Harness.assertEqual(8 * 60, collectionSeconds,
      "known item drop rates also scale the farming-time estimate")
    collectStop.point = { dropNPCID = 601, itemSourceCategory = "farming" }
    Harness.assertEqual(16 * 60, projection.EstimateTaskSeconds({ collectStop }, true, 29),
      "drop-source mob level and drop rate both affect task time")
    Harness.assertStringContains(collectStop.details[#collectStop.details],
      "8.0 expected mob kills at 25.0% drop rate")
    local dropSourceXP = projection.ProjectRoute({ collectStop },
      projection.CreateState(30, 40000, 47400, 60))
    Harness.assertEqual(0, dropSourceXP,
      "drop-source timing must not change mob XP target matching")

    local unknownRateStop = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPRequireTargetID = true,
      mobXPTargets = { { npcID = 601, minLevel = 30, maxLevel = 30 } },
      point = { recordID = 601, itemSourceCategory = "farming" },
    }
    local unknownRateXP, _, unknownRateByStop =
      projection.ProjectRoute({ unknownRateStop }, xpState)
    Harness.assertEqual(0, unknownRateXP)
    Harness.assertNil(unknownRateByStop[unknownRateStop],
      "item objectives without a known drop rate do not claim kill XP")
    Harness.assertEqual(120, projection.EstimateTaskSeconds({ unknownRateStop }, true, 30))
    Harness.assertStringContains(unknownRateStop.details[#unknownRateStop.details],
      "Drop rate unavailable")
    local cappedStop = {
      kind = "objective",
      objectiveTaskType = "kill",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 1,
      mobXPTargets = { { npcID = 60, minLevel = 60, maxLevel = 60 } },
    }
    local cappedXP, cappedState, cappedByStop =
      projection.ProjectRoute({ cappedStop }, projection.CreateState(60, 0, nil, 60))
    Harness.assertEqual(0, cappedXP)
    Harness.assertEqual(60, cappedState.level)
    Harness.assertEqual(0, cappedByStop[cappedStop].reward,
      "mob kills do not award XP at the player level cap")

    local purchasedItemStop = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 2,
      mobXPRequireTargetID = true,
      mobXPTargets = {
        { npcID = 601, minLevel = 30, maxLevel = 30, dropRatePercent = 25 },
      },
      point = { c = 0, x = 10, y = 10 },
    }
    local purchasedItemXP = projection.ProjectRoute({ purchasedItemStop }, xpState)
    Harness.assertEqual(0, purchasedItemXP,
      "auction-house or craft locations do not accrue mob XP")

    local objectiveOnlyRoute, _, _, routeError = routeOrdering.OrderStops({
      {
        kind = "objective",
        objectiveTaskType = "kill",
        objectiveCurrent = 0,
        objectiveCurrentKnown = true,
        objectiveRequired = 2,
        mobXPTargets = { { npcID = 503, minLevel = 30, maxLevel = 30 } },
        points = { { c = 0, x = 1, y = 0 } },
      },
    }, origin, planner, function(from, to) return math.abs(from.x - to.x) end,
    nil, true, true, nil, "travelTime", xpState)
    Harness.assertNotNil(objectiveOnlyRoute, routeError)
    Harness.assertEqual(390, objectiveOnlyRoute.projectedRouteXP,
      "objective-only routes still project and score mob XP")
    Harness.assertEqual(390, objectiveOnlyRoute.projectedMobXP)
    Harness.assertEqual(0, objectiveOnlyRoute.projectedQuestXP)
    local mobXPDetailFound = false
    for _, detail in ipairs(objectiveOnlyRoute[1].details or {}) do
      if detail:find("Estimated mob XP: 390 XP", 1, true) then
        mobXPDetailFound = true
        break
      end
    end
    Harness.assertTrue(mobXPDetailFound)
  end)

  Harness.test("route optimization yields between bounded work slices", function()
    local clockClient = ToDo.Ports.Get("wow")
    local originalClock = clockClient.NowMilliseconds
    local originalTraceClock = ToDo.RouteEventTraceState.NowMilliseconds
    local elapsed = 0
    local clockReads = 0
    clockClient.NowMilliseconds = function()
      clockReads = clockReads + 1
      elapsed = elapsed + 5
      return elapsed
    end
    ToDo.RouteEventTraceState.NowMilliseconds = function() return elapsed end
    local stops = {}
    for index = 1, 10 do
      stops[index] = {
        kind = "objective",
        points = { { c = 0, x = index * 10, y = 0 } },
      }
    end
    local worker = coroutine.create(function()
      return routeOrdering.OrderStops(stops, origin, planner,
        function(from, to) return math.abs(from.x - to.x) end,
        nil, false, true)
    end)
    local yields = 0
    while coroutine.status(worker) ~= "dead" do
      local resumed, result = coroutine.resume(worker)
      if not resumed then
        clockClient.NowMilliseconds = originalClock
        ToDo.RouteEventTraceState.NowMilliseconds = originalTraceClock
        error(result)
      end
      if coroutine.status(worker) ~= "dead" then
        yields = yields + 1
        if yields > 200 then
          clockClient.NowMilliseconds = originalClock
          ToDo.RouteEventTraceState.NowMilliseconds = originalTraceClock
          error("route optimizer yielded excessively")
        end
      end
    end
    clockClient.NowMilliseconds = originalClock
    ToDo.RouteEventTraceState.NowMilliseconds = originalTraceClock
    Harness.assertTrue(yields > 1,
      "optimization must yield after route setup, not only before it")
    Harness.assertTrue(clockReads < 50,
      "the optimizer should throttle clock reads in nested candidate scans")
  end)

  Harness.test("route ordering publishes a complete travel-valid incumbent", function()
    local published = {}
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "objective",
        routeKey = "incumbent:first",
        questTitle = "First objective",
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "objective",
        routeKey = "incumbent:second",
        questTitle = "Second objective",
        points = { { c = 0, x = 20, y = 0 } },
      },
    }, origin, planner, function(from, to)
      return math.abs(from.x - to.x)
    end, nil, true, true, nil, "travelTime", nil, function(candidate)
      local keys = {}
      for _, stop in ipairs(candidate) do
        keys[#keys + 1] = stop.routeKey
      end
      published[#published + 1] = {
        keys = keys,
        travelSeconds = candidate.estimatedTravelSeconds,
      }
    end)

    Harness.assertNotNil(route, failure)
    Harness.assertTrue(#published > 0,
      "the first complete valid route should be published before optimization returns")
    Harness.assertEqual(2, #published[1].keys,
      "incumbents must contain the complete route, not a greedy prefix")
    Harness.assertNotNil(published[1].travelSeconds,
      "the published route must have validated travel-time estimates")
  end)

  Harness.test("large route-location sets retain exact nearest-point selection", function()
    local restoreCatalog = setCatalogRouteData({
      nodes = {},
      flights = {},
      ships = {},
    })
    local function selectedPoint(points)
      return routeOrdering.OrderStops({
        { kind = "objective", points = points },
      }, origin, planner, nil, nil, true, true)
    end
    local points = {}
    for index = 1, 40 do
      points[index] = { c = 0, x = 100 + index, y = 100 + index }
    end
    points[1] = { c = 0, x = 10, y = 0 }
    points[2] = { c = 0, x = 0.25, y = 0 }
    local expectedNearest = points[2]
    local nearestRoute, _, _, nearestFailure = selectedPoint(points)

    points[1] = { c = 0, x = -1, y = 0 }
    points[2] = { c = 0, x = 1, y = 0 }
    local tiedRoute, _, _, tiedFailure = selectedPoint(points)
    restoreCatalog()

    Harness.assertNotNil(nearestRoute, nearestFailure)
    Harness.assertEqual(expectedNearest, nearestRoute[1].point,
      "the spatial index must return the nearest candidate")
    Harness.assertNotNil(tiedRoute, tiedFailure)
    Harness.assertEqual(points[1], tiedRoute[1].point,
      "equal-distance candidates must preserve their original order")
  end)

end
