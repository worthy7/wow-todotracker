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
      "BestRouteTemplate.lua",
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

  Harness.test("task source diagnostic distinguishes Task List and Zone Guide inputs", function()
    local snapshot = {
      taskListSeedTasks = {
        { questID = 123, kind = "objective", routeKey = "objective:123" },
      },
      tasks = {
        {
          questID = 92840, kind = "objective",
          routeKey = "objective:92840", questTitle = "Example quest",
        },
      },
      conditionalTasks = {
        {
          questID = 92840, kind = "availableQuest",
          routeKey = "availableQuest:92840", questTitle = "Example quest",
          conditionalAvailabilityQuestID = 42,
        },
      },
    }
    local oldGet = ToDo.RoutePlannerInputSnapshot.Get
    local oldTaskListMode = ToDo._taskListMode
    local oldTaskListSourceTasks = ToDo._taskListSourceTasks
    local oldTaskListSteps = ToDo._taskListSteps
    local oldPrint = _G.print
    local output = {}
    ToDo.RoutePlannerInputSnapshot.Get = function() return snapshot end
    ToDo._taskListMode = true
    ToDo._taskListSourceTasks = {
      { questID = 123, kind = "objective", routeKey = "objective:123" },
    }
    ToDo._taskListSteps = {
      { questID = 123, kind = "objective", routeKey = "objective:123" },
    }
    _G.print = function(...)
      local values = {}
      for index = 1, select("#", ...) do
        values[index] = tostring(select(index, ...))
      end
      output[#output + 1] = table.concat(values, " ")
    end
    local ok, failure = pcall(ToDo.HandlePlannerCommand, "sources 92840")
    ToDo.RoutePlannerInputSnapshot.Get = oldGet
    ToDo._taskListMode = oldTaskListMode
    ToDo._taskListSourceTasks = oldTaskListSourceTasks
    ToDo._taskListSteps = oldTaskListSteps
    _G.print = oldPrint

    Harness.assertTrue(ok, tostring(failure))
    local report = table.concat(output, "\n")
    Harness.assertStringContains(report, "Task List input (seed): no match")
    Harness.assertStringContains(report,
      "Zone Guide snapshot.tasks: kind=objective routeKey=objective:92840")
    Harness.assertStringContains(report,
      "Zone Guide conditionalTasks: kind=availableQuest routeKey=availableQuest:92840")
    Harness.assertStringContains(report, "Current Task List source: no match")
    Harness.assertStringContains(report, "Displayed Task List steps: no match")
  end)

  Harness.test("tracker objective dungeon fallback retains quest metadata", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    local requestedArea
    local quest = {
      zoneOrSort = 42,
      Objectives = {
        {
          NativeIndex = 1,
          Completed = false,
          enrichment = { spawnList = {} },
        },
      },
    }
    planner.Ports.Set("questie", {
      ImportModule = function(_, name)
        if name == "TrackerData" then
          return {
            GetQuest = function(questID)
              if questID == 77 then return quest end
            end,
          }
        end
        if name == "Phasing" then
          return { IsSpawnVisible = function() return true end }
        end
      end,
    })
    local zoneDB = {
      GetUiMapIdByAreaId = function(_, areaID)
        if areaID == 100 then return 104 end
      end,
      GetDungeonLocation = function(_, areaID)
        requestedArea = areaID
        return { { 100, 25, 30 } }
      end,
    }
    planner.QuestieData.ZoneDB = function() return zoneDB end
    planner.WorldContext.World = function(mapID, x, y, name)
      return { c = mapID, x = x, y = y, name = name }
    end

    local points, reason = planner.QuestieSources.TrackerObjectivePoints(
      nil, 77, 1, "Test objective")
    Harness.assertEqual(42, requestedArea,
      "the fallback should use this quest's tracker zone")
    Harness.assertEqual(1, #points)
    Harness.assertEqual(104, points[1].c)
    Harness.assertEqual(0.25, points[1].x)
    Harness.assertEqual(0.3, points[1].y)
    Harness.assertStringContains(reason,
      "routed to the known dungeon entrance")
  end)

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
    namespace.AttachPlannerWindows({}, {
      Settings = function() return {} end,
      IsTaskListMode = function() return true end,
    }, {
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
      Harness.assertStringContains(status, "removed from the task list")

      local futureStep = {
        kind = "objective",
        plannedForAvailableQuestID = 456,
        questTitle = "Future quest",
      }
      Harness.assertTrue(namespace.TaskContextMenu.Open({}, futureStep))
      Harness.assertEqual("Blacklist quest", title)
      action()
      Harness.assertEqual(456, selected.id,
        "future-stage rows resolve their planned quest when blacklisted")
      Harness.assertEqual("Future quest", selected.name)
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

  Harness.test("task navigation keeps walking targets separate from MapWise mixed destinations", function()
    local game = fixtures.FakeWoWClient.new()
    local waypoints, mapWiseGoals = {}, {}
    game.TomTom = {
      AddWaypoint = function(_, map, x, y, options)
        waypoints[#waypoints + 1] = { map = map, x = x, y = y, title = options.title }
        return #waypoints
      end,
      RemoveWaypoint = function() end,
    }
    game.userWaypointTracked = false
    game.C_Map = {
      GetUserWaypoint = function() return game.userWaypoint end,
      SetUserWaypoint = function(point)
        game.userWaypoint = point
        return true
      end,
      ClearUserWaypoint = function()
        game.userWaypoint = nil
        return true
      end,
    }
    game.C_SuperTrack = {
      SetSuperTrackedUserWaypoint = function(tracked)
        game.userWaypointTracked = tracked
        return true
      end,
      IsSuperTrackingUserWaypoint = function() return game.userWaypointTracked end,
      IsSuperTrackingQuest = function() return false end,
      GetSuperTrackedQuestID = function() return nil end,
      SetSuperTrackedQuestID = function() return true end,
    }
    game.UiMapPoint = {
      CreateFromCoordinates = function(mapID, x, y, z)
        return { uiMapID = mapID, position = { x = x, y = y }, z = z }
      end,
    }
    local mapWiseRouteModes = {}
    local mapWiseRoute = { mode = "mixed" }
    local mapWiseNavigation = { route = nil }
    local mapWiseRouteUI = {
      RouteTo = function(self, point)
        mapWiseGoals[#mapWiseGoals + 1] = point
        self.goal = point
        self.activeRoute = mapWiseRoute
        mapWiseNavigation.route = mapWiseRoute
        return true
      end,
      ShowRoute = function(self, index, userSelected)
        mapWiseRouteModes[#mapWiseRouteModes + 1] = index
        self.selectedIndex, self.userSelected = index, userSelected
        self.activeRoute = mapWiseRoute
      end,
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
    planner.Ports.Set("mapwise", {
      Number = function(value) return type(value) == "number" and value or nil end,
      VectorXY = function(point) return point.x, point.y end,
      RouteUI = mapWiseRouteUI,
      RouteNavigation = mapWiseNavigation,
      RouteWorldNavigation = {
        Project = function(_, point)
          return {
            map = tonumber(point.zone) or 1414,
            x = point.mx or 0.5,
            y = point.my or 0.5,
          }
        end,
        StoreEnabled = function() end,
        Release = function() return true end,
      },
    })
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.routeDisplays = {
      blizzardWaypoint = true, mapWiseRoute = true, tomTomArrow = true,
    }
    local flightMaster = { c = 0, x = 10, y = 10, zone = "1429", mx = 0.4, my = 0.6,
      n = "Stormwind" }
    local intermediate = { c = 0, x = 990, y = 990, n = "Sentinel Hill" }
    local directDestination = { c = 0, x = 995, y = 995, n = "Moonbrook" }
    local task = { c = 0, x = 1000, y = 1000, zone = "1436", mx = 0.5, my = 0.5 }
    planner.RouteOrdering.TravelPath = function(from)
      if from.x < 500 then
        return {
          { k = "flight", a = flightMaster, b = intermediate },
          { k = "flight", a = intermediate, b = directDestination },
        }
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
    Harness.assertEqual("ToDo Tracker: Fly: Stormwind -> Moonbrook",
      waypoints[#waypoints].title)
    Harness.assertEqual(task, mapWiseGoals[#mapWiseGoals],
      "MapWise routes to the task objective rather than the boarding point")
    Harness.assertEqual(3, mapWiseRouteModes[#mapWiseRouteModes],
      "MapWise selects mixed mode")
    Harness.assertEqual(1429, game.userWaypoint.uiMapID,
      "the Blizzard waypoint remains on the next flight location")
    Harness.assertEqual(0.4, game.userWaypoint.position.x)
    Harness.assertEqual(0.6, game.userWaypoint.position.y)
    Harness.assertTrue(game.userWaypointTracked)

    local repeated, repeatMessage = captured.actions.RouteToStep(1)
    Harness.assertTrue(repeated, repeatMessage)
    Harness.assertEqual(1429, game.userWaypoint.uiMapID,
      "an existing mixed route does not take over the immediate walking waypoint")

    local shown = #waypoints
    planner.HandleAddonEvent("PLAYER_CONTROL_GAINED")
    Harness.assertEqual(shown, #waypoints, "nothing changes while the flight is still ahead")

    game.worldPosition = directDestination
    planner.HandleAddonEvent("PLAYER_CONTROL_GAINED")
    Harness.assertEqual(1436, waypoints[#waypoints].map, "after landing the arrow points at the task")
    Harness.assertStringContains(waypoints[#waypoints].title, "Collect bandanas")
    Harness.assertEqual(task, mapWiseGoals[#mapWiseGoals], "MapWise keeps the final task destination")
    Harness.assertEqual(3, mapWiseRouteModes[#mapWiseRouteModes],
      "MapWise stays in mixed mode after landing")
    Harness.assertEqual(1436, game.userWaypoint.uiMapID,
      "the Blizzard waypoint retargets to the task after landing")
    Harness.assertEqual(0.5, game.userWaypoint.position.x)
    Harness.assertEqual(0.5, game.userWaypoint.position.y)
  end)

  Harness.test("source navigation override routes location-free tasks and survives refresh", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    local goals, captured
    goals = {}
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
        goals[#goals + 1] = point
        self.goal = point
        return true
      end,
    } })
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.routeDisplays.mapWiseRoute = true
    local originalPoint = { c = 0, x = 100, y = 0 }
    local bankPoint = { c = 0, x = 10, y = 0, name = "Bank" }
    table.insert(captured.read.Route(), {
      kind = "objective",
      noLocation = true,
      point = originalPoint,
      objectiveText = "Retrieve stored items",
    })

    local routed, message = captured.actions.RouteToStep(1, bankPoint, "Bank")
    Harness.assertTrue(routed, message)
    Harness.assertEqual(bankPoint, goals[#goals])
    planner.HandleAddonEvent("PLAYER_CONTROL_GAINED")
    Harness.assertEqual(bankPoint, goals[#goals],
      "navigation refresh preserves the explicitly selected bank")
    Harness.assertFalse(originalPoint == goals[#goals])
  end)

  Harness.test("task-list target macro follows the focused task", function()
    local game = fixtures.FakeWoWClient.new({
      quests = { [22] = { active = true } },
    })
    game.worldPosition = { c = 0, x = 0, y = 0 }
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
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.routeDisplays = {
      blizzardWaypoint = false, mapWiseRoute = false, tomTomArrow = false,
    }
    planner._taskListMode = true
    planner._taskListSteps = {
      { kind = "objective", questID = 11, routeKey = "quest-11",
        point = { c = 0, x = 5, y = 0, targetName = "Other quest target",
          locationEntityType = "enemy" } },
      { kind = "objective", questID = 22, routeKey = "quest-22",
        point = { c = 0, x = 10, y = 0, targetName = "Focused quest target",
          locationEntityType = "enemy" } },
    }
    planner.Targeting.button = {}
    local macroText
    planner.Targeting.SyncButton = function(body)
      macroText = body
      return true
    end
    planner.Targeting.SetWatcherActive = function() return true end
    planner.Targeting.SyncSavedMacro = function() return true, 1, true end
    planner.LogDiagnostic = function() end
    local routed, message = captured.actions.RouteToStep(2)
    Harness.assertTrue(routed, message)
    planner.Targeting.UpdateSavedMacro(game.worldPosition)
    Harness.assertStringContains(macroText, "/targetexact Focused quest target")
    Harness.assertNil(macroText:find("Other quest target", 1, true))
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
    methods.CreateTexture = function(self) return newWidget(self) end
    methods.CreateFontString = function(self) return newWidget(self) end
    methods.GetFontString = function(self)
      self.fontString = self.fontString or newWidget(self)
      return self.fontString
    end
    methods.Show = function(self) self.shown = true end
    methods.Hide = function(self) self.shown = false end
    methods.SetShown = function(self, shown) self.shown = shown and true or false end
    methods.IsShown = function(self) return self.shown end
    methods.IsVisible = function(self) return self.shown end
    methods.GetFrameLevel = function() return 1 end
    methods.SetParent = function(self, parent) self.parent = parent end
    methods.SetHeight = function(self, height) self.height = height end
    methods.SetWidth = function(self, width) self.width = width end
    methods.SetSize = function(self, width, height)
      self.width, self.height = width, height
    end
    methods.GetHeight = function(self) return self.height or 400 end
    methods.GetWidth = function(self) return self.width or 300 end
    methods.GetStringHeight = function() return 14 end
    methods.GetVerticalScroll = function(self) return self.offset end
    methods.HookScript = function(self, name, hook) self.hooks[name] = hook end
    methods.SetScript = function(self, name, script) self.scripts[name] = script end
    methods.GetParent = function(self) return self.parent end
    methods.SetText = function(self, text) self.text = text end
    methods.GetText = function(self) return self.text or "" end
    methods.SetJustifyH = function(self, justify) self.justifyH = justify end
    methods.SetChecked = function(self, checked) self.checked = checked == true end
    methods.GetChecked = function(self) return self.checked == true end
    methods.SetEnabled = function(self, enabled) self.enabled = enabled == true end
    methods.IsEnabled = function(self) return self.enabled ~= false end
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

  Harness.test("planner find follows the displayed route without filtering", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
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
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return settings end,
        Route = function() return routeSteps end,
        IsTaskListMode = function() return true end,
        TaskList = function() return routeSteps end,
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
        SetStatus = function() end,
      })
      windows.CreateWindow()
      local input = windows.frame.findInput
      Harness.assertFalse(windows.frame.routeHeading.shown,
        "task-list mode omits the redundant heading")
      Harness.assertEqual("RIGHT", windows.frame.taskListOptions.point[1])
      Harness.assertEqual(windows.frame.materialsButton,
        windows.frame.taskListOptions.point[2],
        "options sit to the left of the header controls")
      Harness.assertEqual("TOPRIGHT", windows.frame.findResult.point[1],
        "Find is right-aligned")
      Harness.assertNotNil(windows.frame.findButton.icon,
        "Find Next uses a search icon")
      Harness.assertNil(windows.frame.findButton.text,
        "the Find Next button has no text label")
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
      windows.frame:SetSize(500, 560)
      windows.frame:Render()
      Harness.assertEqual("TOPRIGHT", windows.frame.taskListOptions.point[1],
        "narrow windows keep options below the title bar")
      Harness.assertEqual("TOPRIGHT", windows.frame.findResult.point[1],
        "Find stays right-aligned in the narrow layout")
      windows.frame:SetSize(600, 560)
      windows.frame:Render()
      Harness.assertEqual(5, #routeSteps)
    end)
    ToDo.Ports.Set("wow", oldGame)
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
    local manualRouteKey
    local taskListMode = false
    local status
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "200 yd", 1 end,
      WorldContext = { Player = function() return nil end },
      Navigation = {
        IsManualTaskSelected = function(step)
          return type(step) == "table" and step.routeKey == manualRouteKey
        end,
        ToggleTask = function(step, index)
          if manualRouteKey == step.routeKey then
            manualRouteKey = nil
          else
            manualRouteKey = step.routeKey
          end
          navigatedIndex = index
          return true, manualRouteKey ~= nil, "ok"
        end,
      },
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return settings end,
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

  Harness.test("task list preserves quest grouping without reordering path", function()
    local routeSteps = {
      { kind = "objective", questID = 10, routeKey = "quest-10-a",
        questTitle = "First quest", objectiveText = "First objective" },
      { kind = "objective", questID = 11, routeKey = "quest-11",
        questTitle = "Other quest", objectiveText = "Other objective" },
      { kind = "turnin", questID = 10, routeKey = "quest-10-turnin",
        questTitle = "First quest" },
      { kind = "objective", questID = 10, routeKey = "quest-10-b",
        questTitle = "First quest", objectiveText = "Second objective" },
    }
    local oldGame = ToDo.Ports.Get("wow")
    local ok, failure = pcall(function()
      local function renderRows(ordering, field)
        local game = fixtures.FakeWoWClient.new()
        local widgets = installFakeUI(game)
        local settings = {
          taskListOrdering = ordering,
        }
        local namespace = setmetatable({
          Ports = ToDo.Ports,
          QuestOpening = { QuestIDForStep = function() return nil end },
          RouteAnalysis = {
            DescribeTaskLocation = function() return "Elwynn Forest" end,
          },
          RouteStartGapText = function() return nil end,
          RouteGapText = function() return "200 yd", 1 end,
          WorldContext = { Player = function() return nil end },
        }, { __index = ToDo })
        ToDo.Ports.Set("wow", game)
        loadAddonChunk("PlannerWindows.lua", namespace)
        local windows = {}
        namespace.AttachPlannerWindows(windows, {
          Settings = function() return settings end,
          Route = function() return routeSteps end,
          TaskList = function() return routeSteps end,
          IsTaskListMode = function() return true end,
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
        local rows = {}
        for _, widget in ipairs(widgets) do
          if widget.shown and widget[field] and widget.step then
            local y = widget.point and tonumber(widget.point[5]) or 0
            rows[#rows + 1] = { key = widget.step.routeKey, y = -y }
          end
        end
        table.sort(rows, function(first, second) return first.y < second.y end)
        local keys = {}
        for _, row in ipairs(rows) do keys[#keys + 1] = row.key end
        return keys
      end
      local function assertVisiblePrefix(actual, expected, message)
        Harness.assertTrue(#actual > 0, message .. ": no rows were visible")
        for index, key in ipairs(actual) do
          Harness.assertEqual(expected[index], key, message)
        end
      end
      local nearestRows = renderRows("nearest", "objectiveRow")
      Harness.assertEqual("quest-10-a,quest-11,quest-10-turnin,quest-10-b",
        table.concat(nearestRows, ","),
        "Nearest display preserves each task's independently sorted position")
      local nearestHeaders = renderRows("nearest", "taskRow")
      Harness.assertEqual("quest-10-a,quest-11,quest-10-turnin",
        table.concat(nearestHeaders, ","),
        "a shared quest header applies only to a contiguous run")
      Harness.assertEqual("quest-11", routeSteps[2].routeKey,
        "display grouping does not mutate the ordered task snapshot")

      local pathRows = renderRows("path", "objectiveRow")
      assertVisiblePrefix(pathRows, {
        "quest-10-a", "quest-11", "quest-10-turnin", "quest-10-b",
      }, "Path preserves the actual route order")
      local pathHeaders = renderRows("path", "taskRow")
      assertVisiblePrefix(pathHeaders, {
        "quest-10-a", "quest-11", "quest-10-turnin", "quest-10-b",
      }, "Path keeps route-order quest headers")
      Harness.assertEqual("quest-10-turnin", routeSteps[3].routeKey)
      Harness.assertEqual("quest-10-b", routeSteps[4].routeKey)
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task list keeps split quest objectives independently ordered", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local zoneNames = {
      [1] = "Elwynn Forest", [2] = "Dun Morogh", [3] = "Stranglethorn Vale",
    }
    local routeSteps = {
      {
        kind = "objective", questID = 10, routeKey = "quest-b",
        questTitle = "Split quest", objectiveText = "Completed objective",
        questLevel = 5, requiredPlayerLevel = 1, objectiveSatisfied = true,
        point = { c = 0, x = 2, y = 2, zone = 2 },
      },
      {
        kind = "objective", questID = 11, routeKey = "other-quest",
        questTitle = "Other quest", objectiveText = "Other objective",
        questLevel = 5, requiredPlayerLevel = 1,
        point = { c = 0, x = 4, y = 4, zone = 1 },
      },
      {
        kind = "objective", questID = 10, routeKey = "quest-a",
        questTitle = "Split quest", objectiveText = "Active objective",
        questLevel = 5, requiredPlayerLevel = 1,
        point = { c = 0, x = 1, y = 1, zone = 1 },
      },
      {
        kind = "turnin", questID = 10, routeKey = "quest-turnin",
        questTitle = "Split quest", futureTurnIn = true,
        questLevel = 5, requiredPlayerLevel = 1,
        point = { c = 0, x = 3, y = 3, zone = 1 },
      },
      {
        kind = "flightPath", flightPathID = 12, routeKey = "flight-level",
        questTitle = "Flight master", taskLevel = 7, questLevel = 7,
        point = { c = 0, x = 5, y = 5, zone = 3 },
      },
    }
    local settings = {
      taskListOrdering = "nearest",
      nearestHideCompleted = false,
      nearestHideFuture = false,
    }
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end },
      RouteAnalysis = {
        DescribeTaskLocation = function() return "Elwynn Forest" end,
        TaskZoneName = function(point)
          return point and zoneNames[point.zone]
        end,
      },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "1 yd", 1 end,
      WorldContext = { Player = function() return nil end },
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return settings end,
        Route = function() return routeSteps end,
        TaskList = function() return routeSteps end,
        IsTaskListMode = function() return true end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
        IsSourceRefreshRunning = function() return false end,
      }, {
        Number = function(value) return type(value) == "number" and value == value end,
        SelectedQuestIDs = function() return nil, nil, "" end,
        StartSourceTaskCountRefresh = function() end,
        StepLocation = function() return "Elwynn Forest" end,
        HasWorldPoint = function(point) return type(point) == "table" and point.c ~= nil end,
        CountUnmappedRows = function() return 0 end,
        TaskSourceIcon = function() return nil end,
        DurationText = function() return "1 min" end,
        SetStatus = function() end,
        LoadTaskList = function() end,
      })
      windows.CreateWindow()
      windows.frame:SetSize(800, 1200)
      windows.frame.scroll:SetHeight(1400)
      windows.frame:Render()

      local function countRows(field, routeKey)
        local count = 0
        for _, widget in ipairs(widgets) do
          if widget.shown and widget[field] and widget.step
            and widget.step.routeKey == routeKey then
            count = count + 1
          end
        end
        return count
      end
      Harness.assertEqual(1, countRows("taskRow", "quest-b"),
        "the completed objective has its own task header")
      for _, routeKey in ipairs({ "quest-a", "quest-b", "quest-turnin" }) do
        Harness.assertEqual(1, countRows("objectiveRow", routeKey),
          routeKey .. " remains visible as an independent objective")
      end
      Harness.assertEqual("quest-b,other-quest,quest-a,quest-turnin",
        routeSteps[1].routeKey .. "," .. routeSteps[2].routeKey .. ","
          .. routeSteps[3].routeKey .. "," .. routeSteps[4].routeKey,
        "display grouping does not mutate the ordered task snapshot")
      local taskRowPositions = {}
      local otherQuestPosition
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.taskRow and widget.step then
          local y = -(widget.point and tonumber(widget.point[5]) or 0)
          taskRowPositions[widget.step.routeKey] = y
          if widget.step.routeKey == "other-quest" then
            otherQuestPosition = y
          end
        end
      end
      Harness.assertTrue(taskRowPositions["quest-b"] < otherQuestPosition,
        "the completed objective stays with its own location-ranked group")
      Harness.assertTrue(taskRowPositions["quest-a"] > otherQuestPosition,
        "the active objective keeps its own location-ranked position")
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task list nests recipe crafts and reagents under quest objectives", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local routeSteps = {
      { kind = "objective", questID = 10, routeKey = "coif-objective",
        questTitle = "Armor Commission", objectiveText = "Mithril Coif: 0/2" },
      { kind = "craftReagent", questID = 10, routeKey = "mithril-bars",
        parentRouteKey = "coif-craft", objectiveText = "Gather Mithril Bars x20",
        progressText = "8/20", inventoryTracked = true },
      { kind = "craft", questID = 10, routeKey = "coif-craft",
        parentRouteKey = "coif-objective", objectiveText = "Craft Mithril Coif x2" },
      { kind = "objective", questID = 11, routeKey = "other-quest",
        questTitle = "Other quest", objectiveText = "Other objective" },
      { kind = "craftReagent", questID = 11, routeKey = "obsolete-reagent",
        parentRouteKey = "obsolete-craft", objectiveText = "Gather bars x12",
        craftObjectiveKey = "other-quest", craftGoalItemID = 7931,
        craftGoalRequired = 1, craftChainObsolete = true, objectiveSatisfied = true },
      { kind = "craft", questID = 11, routeKey = "obsolete-craft",
        parentRouteKey = "other-quest", objectiveText = "Craft quest item",
        craftObjectiveKey = "other-quest", craftGoalItemID = 7931,
        craftGoalRequired = 1, craftChainObsolete = true, objectiveSatisfied = true },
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
        Settings = function() return { nearestHideCompleted = false } end,
        Route = function() return routeSteps end,
        TaskList = function() return routeSteps end,
        IsTaskListMode = function() return true end,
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
      local rows = {}
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.taskRow and widget.stepIndex then
          rows[#rows + 1] = widget
        end
      end
      Harness.assertEqual(4, #rows)
      Harness.assertEqual("coif-objective", rows[1].step.routeKey)
      Harness.assertEqual(0, rows[1].wbsDepth)
      Harness.assertEqual("coif-craft", rows[2].step.routeKey)
      Harness.assertEqual(1, rows[2].wbsDepth)
      Harness.assertEqual("mithril-bars", rows[3].step.routeKey)
      Harness.assertEqual(2, rows[3].wbsDepth)
      Harness.assertEqual("other-quest", rows[4].step.routeKey)
      Harness.assertEqual(0, rows[4].wbsDepth)

      local updatedReagent = {}
      for key, value in pairs(routeSteps[2]) do updatedReagent[key] = value end
      updatedReagent.progressText = "9/20"
      routeSteps[2] = updatedReagent
      windows.frame:Show()
      Harness.assertTrue(windows.frame:UpdateItemProgress(routeSteps) > 0)
      local reagentRows = {}
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.taskRow and widget.step
          and widget.step.routeKey == "mithril-bars" then
          reagentRows[#reagentRows + 1] = widget
        end
      end
      Harness.assertEqual(1, #reagentRows)
      Harness.assertEqual("9/20", reagentRows[1].step.progressText)
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("quest-log icons stay clickable on completed and future current tasks", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local routeSteps = {
      {
        kind = "objective", questID = 7001, routeKey = "completed",
        questTitle = "Completed objective", objectiveSatisfied = true,
        point = { c = 0, x = 1, y = 1 },
      },
      {
        kind = "objective", questID = 7002, routeKey = "future",
        questTitle = "Future objective", futureQuestStage = true,
        point = { c = 0, x = 2, y = 2 },
      },
    }
    local settings = {
      taskListOrdering = "nearest",
      nearestHideCompleted = false,
      nearestHideFuture = false,
    }
    local openedQuestIDs, status = {}, nil
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = {
        QuestIDForStep = function(step) return step and step.questID end,
        IsCurrentQuest = function() return true end,
        Open = function(questID)
          openedQuestIDs[#openedQuestIDs + 1] = questID
          return true
        end,
      },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "1 yd", 1 end,
      WorldContext = { Player = function() return nil end },
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return settings end,
        Route = function() return routeSteps end,
        TaskList = function() return routeSteps end,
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
        SetStatus = function(message) status = message end,
      })
      windows.CreateWindow()
      local rowsByKey = {}
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.taskRow and widget.step then
          rowsByKey[widget.step.routeKey] = widget
        end
      end
      for _, routeKey in ipairs({ "completed", "future" }) do
        local row = rowsByKey[routeKey]
        Harness.assertNotNil(row)
        Harness.assertTrue(row.questButton:IsShown())
        Harness.assertTrue(row.questButton:IsEnabled(),
          routeKey .. " task state must not disable quest-log navigation")
        row.questButton.scripts.OnClick(row.questButton, "LeftButton")
      end
      Harness.assertEqual("7001,7002",
        tostring(openedQuestIDs[1]) .. "," .. tostring(openedQuestIDs[2]))
      Harness.assertStringContains(status, "Future objective")
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task list ordering options show explanations on hover", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local dropdownOptions = {}
    local dropdownInitializers = {}
    local activeMenuList
    game.UIDropDownMenu_SetWidth = function() end
    game.UIDropDownMenu_Initialize = function(dropdown, initialize)
      dropdownInitializers[dropdown] = initialize
      initialize(dropdown, 1)
    end
    game.UIDropDownMenu_CreateInfo = function() return {} end
    game.UIDropDownMenu_AddButton = function(info, level)
      if level == 2 and activeMenuList == "sort" then
        dropdownOptions[#dropdownOptions + 1] = info
      end
    end
    game.UIDropDownMenu_SetSelectedValue = function() end
    game.UIDropDownMenu_SetText = function() end
    local settings = { taskListOrdering = "nearest" }
    local taskList = {
      { kind = "objective", questID = 10, routeKey = "quest-10",
        questTitle = "Moving quest", point = { c = 0, x = 10, y = 0 },
        estimatedTravelSeconds = 100, estimatedTotalSeconds = 600,
        estimatedQuestCompletionSeconds = 600,
        estimatedQuestChainCompletionSeconds = 900 },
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
        Settings = function() return settings end,
        Route = function() return taskList end,
        TaskList = function() return taskList end,
        IsTaskListMode = function() return true end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
        IsSourceRefreshRunning = function() return false end,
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
        SetTaskListOrdering = function(ordering)
          settings.taskListOrdering = ordering
          return true
        end,
      })
      windows.CreateWindow()
      local optionsDropdown = windows.frame.taskListOptions
      activeMenuList = "sort"
      dropdownInitializers[optionsDropdown](optionsDropdown, 2, activeMenuList)
      Harness.assertNil(windows.frame.explorerButton,
        "the gear is the single Settings entry point")
      Harness.assertEqual(7, #dropdownOptions)
      local optionsByValue = {}
      for _, option in ipairs(dropdownOptions) do
        optionsByValue[option.value] = option
        Harness.assertEqual(option.text, option.tooltipTitle)
        Harness.assertTrue(option.tooltipOnButton)
      end
      Harness.assertNotNil(optionsByValue.travel)
      Harness.assertStringContains(
        optionsByValue.nearest.tooltipText, "travel only")
      Harness.assertStringContains(
        optionsByValue.path.tooltipText, "never starts a search")
      Harness.assertStringContains(
        optionsByValue.path.tooltipText, "Route tab")
      Harness.assertStringContains(
        optionsByValue.time.tooltipText, "finish each quest")
      Harness.assertStringContains(
        optionsByValue.chain.tooltipText, "final linked quest")
      Harness.assertStringContains(
        optionsByValue.zonePlan.tooltipText, "Unmatched live tasks remain visible")
      optionsByValue.time.func()
      Harness.assertEqual("time", windows.frame.taskListOptions.selectedValue)
      optionsByValue.travel.func()
      Harness.assertEqual("travel", settings.taskListOrdering)
      Harness.assertEqual("travel", windows.frame.taskListOptions.selectedValue)
      settings.taskListOrdering = "nearest"
      windows.frame:Render()
      local function visibleTaskRow()
        for _, widget in ipairs(widgets) do
          if widget.shown and widget.taskRow and widget.stepIndex == 1 then
            return widget
          end
        end
      end
      local row = visibleTaskRow()
      Harness.assertNotNil(row)
      Harness.assertEqual("~600s", row.estimate.text)
      settings.taskListOrdering = "travel"
      windows.frame:Render()
      Harness.assertEqual("~100s", row.estimate.text)
      settings.taskListOrdering = "time"
      windows.frame:Render()
      Harness.assertEqual("~600s", row.estimate.text)
      taskList = {
        { kind = "objective", questID = 10, routeKey = "quest-10",
          questTitle = "Moving quest", point = { c = 0, x = 10, y = 0 },
          estimatedTravelSeconds = 20, estimatedTotalSeconds = 300,
          estimatedQuestCompletionSeconds = 300 },
      }
      windows.frame:Render()
      Harness.assertEqual("~300s", row.estimate.text)
      taskList[1].estimatedQuestChainCompletionSeconds = 240
      settings.taskListOrdering = "chain"
      windows.frame:Render()
      Harness.assertEqual("~240s", row.estimate.text)
      settings.taskListEstimateActivityTime = nil
      settings.taskListOrdering = "chain"
      namespace._taskListMode = true
      local refreshedOrdering
      namespace.SetTaskListOrdering = function(ordering)
        refreshedOrdering = ordering
        return true
      end
      windows.frame.settingsButton.scripts.OnClick()
      local activityToggle = windows.settingsFrame.taskListActivityTimeToggle
      Harness.assertTrue(activityToggle:GetChecked(),
        "activity estimates should default to enabled in planner settings")
      namespace._taskListQuestCompletionCache = {}
      activityToggle:SetChecked(false)
      activityToggle.scripts.OnClick(activityToggle)
      Harness.assertFalse(settings.taskListEstimateActivityTime)
      Harness.assertEqual("chain", refreshedOrdering,
        "changing activity estimates in chain mode should refresh the ordering")
      Harness.assertNil(namespace._taskListQuestCompletionCache,
        "changing activity estimates should invalidate cached quest completion times")
      local navHost = game.CreateFrame("Frame", nil, game.UIParent)
      windows.frame.status:SetText(
        "0 planner tasks; Some taxi nodes had no usable faction data and were skipped.")
      local embeddedTab = "nav"
      namespace.TaskExplorer = {
        GetActiveSettingsTab = function() return embeddedTab end,
        GetSettingsContainer = function() return navHost end,
      }
      windows.frame.settingsButton.scripts.OnClick()
      Harness.assertEqual(navHost, windows.settingsFrame.parent)
      Harness.assertFalse(windows.settingsFrame.title.shown,
        "embedded settings hide the standalone General Settings title")
      Harness.assertFalse(windows.settingsFrame.header.shown)
      Harness.assertFalse(windows.settingsFrame.status.shown,
        "embedded settings do not duplicate unrelated Task List status text")
      local function assertRouteDisplayTogglesShown(expectedShown)
        for id, toggle in pairs(windows.settingsFrame.routeDisplayToggles) do
          Harness.assertEqual(expectedShown, toggle.shown,
            id .. " visibility should match the Nav tab")
          Harness.assertEqual(expectedShown, toggle.label.shown,
            id .. " label visibility should match the Nav tab")
        end
      end
      local navToggle = windows.settingsFrame.routeDisplayToggles.blizzardWaypoint
      Harness.assertTrue(navToggle.shown)
      Harness.assertTrue(navToggle.label.shown)
      Harness.assertEqual("Blizzard", navToggle.label:GetText())
      Harness.assertTrue(navToggle.label.width > 0)
      Harness.assertEqual("LEFT", navToggle.label.justifyH)
      Harness.assertEqual(navToggle, navToggle.label:GetParent(),
        "navigation checkbox labels should remain attached to their controls")
      Harness.assertTrue(type(navToggle.scripts.OnClick) == "function",
        "navigation checkboxes keep their click handler in the embedded layout")
      assertRouteDisplayTogglesShown(true)
      embeddedTab = "general"
      windows.frame.settingsButton.scripts.OnClick()
      assertRouteDisplayTogglesShown(false)
      local autoOpenToggle = windows.settingsFrame.autoOpenToggle
      local autoLoadToggle = windows.settingsFrame.autoLoadCatalogsToggle
      Harness.assertTrue(autoOpenToggle.label.shown)
      Harness.assertTrue(autoLoadToggle.label.shown)
      Harness.assertTrue(autoOpenToggle.label.width > 0)
      Harness.assertTrue(autoLoadToggle.label.width > 0)
      Harness.assertEqual("LEFT", autoOpenToggle.label.justifyH)
      Harness.assertEqual("LEFT", autoLoadToggle.label.justifyH)
      Harness.assertEqual(autoOpenToggle, autoOpenToggle.label:GetParent())
      Harness.assertEqual(autoLoadToggle, autoLoadToggle.label:GetParent())
      Harness.assertEqual(-16, autoOpenToggle.point[5])
      Harness.assertEqual(-44, autoLoadToggle.point[5])
      embeddedTab = "quests"
      windows.frame.settingsButton.scripts.OnClick()
      assertRouteDisplayTogglesShown(false)
      activityToggle = windows.settingsFrame.taskListActivityTimeToggle
      Harness.assertTrue(activityToggle.label.shown)
      Harness.assertEqual("Include activity", activityToggle.label:GetText())
      Harness.assertTrue(activityToggle.label.width > 0)
      Harness.assertEqual("LEFT", activityToggle.label.justifyH)
      Harness.assertEqual(activityToggle, activityToggle.label:GetParent(),
        "quest checkbox labels should remain attached to their controls")
      Harness.assertEqual(-42, activityToggle.point[5],
        "the activity checkbox should have a dedicated row below its heading")
      Harness.assertTrue(windows.settingsFrame.dangerRadiusLabel.shown)
      Harness.assertEqual(-80, windows.settingsFrame.dangerRadiusLabel.point[5],
        "the danger-radius control should not overlap the activity row")
      local abandonRadiusLabel =
        windows.settingsFrame.questAbandonSuggestionRadiusLabel
      Harness.assertTrue(abandonRadiusLabel.shown)
      Harness.assertEqual("Quest abandon suggestion radius", abandonRadiusLabel:GetText())
      Harness.assertEqual(-112, abandonRadiusLabel.point[5],
        "the abandon-suggestion radius should have its own quest-settings row")
      local abandonRadiusInput =
        windows.settingsFrame.questAbandonSuggestionRadiusInput
      game.GameTooltip.lines = {}
      abandonRadiusInput.scripts.OnEnter(abandonRadiusInput)
      local abandonRadiusTooltip = table.concat(game.GameTooltip.lines, "\n")
      Harness.assertStringContains(abandonRadiusTooltip, "Task Explorer")
      Harness.assertStringContains(abandonRadiusTooltip, "advice only")
      Harness.assertStringContains(abandonRadiusTooltip, "affect route search")
      embeddedTab = "route"
      windows.frame.settingsButton.scripts.OnClick()
      assertRouteDisplayTogglesShown(false)
      Harness.assertFalse(abandonRadiusLabel.shown,
        "the abandon-suggestion radius belongs on the Quests tab, not Route")
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("Task List task filters change visible rows without reordering tasks", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local taskFilterOptions = {}
    local dropdownRefreshes = 0
    local taskListReloads = 0
    local futureTaskEnsures = 0
    local orderingRequests = 0
    local otherOptions
    local thisZoneFilter
    local onlyReadyZonesFilter
    local dropdownInitializers = {}
    local activeMenuList
    local optionsDropdown
    local optionsDropdownLabel
    game.UIDropDownMenu_SetWidth = function() end
    game.UIDropDownMenu_Initialize = function(dropdown, initialize)
      dropdownInitializers[dropdown] = initialize
      initialize(dropdown, 1)
    end
    game.UIDropDownMenu_CreateInfo = function() return {} end
    game.UIDropDownMenu_AddButton = function(info, level)
      if level == 2 and activeMenuList == "filter"
        then
        if info.text == "Task: Completed" or info.text == "Task: Future" then
          taskFilterOptions[#taskFilterOptions + 1] = info
        elseif info.text == "Other options" then
          otherOptions = info
        elseif info.text == "Task: This zone only" then
          thisZoneFilter = info
        elseif info.text == "Task: Only ready zones" then
          onlyReadyZonesFilter = info
        end
      end
    end
    game.UIDropDownMenu_SetSelectedValue = function() end
    game.UIDropDownMenu_SetText = function(dropdown, text)
      if text == "Options" then optionsDropdown = dropdown end
      if dropdown == optionsDropdown then optionsDropdownLabel = text end
    end
    game.UIDropDownMenu_Refresh = function(dropdown, _, level)
      Harness.assertEqual(2, level)
      if dropdown == optionsDropdown then optionsDropdownLabel = "Options" end
      dropdownRefreshes = dropdownRefreshes + 1
    end
    local settings = {
      taskListOrdering = "nearest",
      nearestHideCompleted = true,
      nearestHideFuture = true,
      nearestHideOtherOptions = true,
      taskListThisZoneOnly = false,
      taskListOnlyReadyZones = false,
    }
    game.position.mapID = 300
    local incomplete = {
      kind = "objective", questID = 123, routeKey = "ready", title = "Ready task",
      _taskListSourceIndex = 1,
      point = { c = 0, x = 1, y = 0, zone = "300" },
    }
    local future = {
      kind = "objective", questID = 123, routeKey = "future", title = "Future task",
      _taskListSourceIndex = 2, futureQuestStage = true,
      point = { c = 0, x = 2, y = 0, zone = "301" },
    }
    local completed = {
      kind = "objective", questID = 123, questObjectiveIndex = 1,
      routeKey = "complete", title = "Completed quest step",
      objectiveSatisfied = true, point = { c = 0, x = 3, y = 0, zone = "301" },
    }
    local other = {
      kind = "classSkill", routeKey = "other", title = "Other task",
      _taskListSourceIndex = 4,
      point = { c = 0, x = 4, y = 0, zone = "301" },
    }
    local craft = {
      kind = "craft", routeKey = "craft", title = "Craft alternative",
      _taskListSourceIndex = 5, point = { c = 0, x = 5, y = 0, zone = "301" },
    }
    local reagent = {
      kind = "craftReagent", routeKey = "reagent", parentRouteKey = "craft",
      title = "Reagent alternative", _taskListSourceIndex = 6,
      point = { c = 0, x = 6, y = 0, zone = "301" },
    }
    local taskList = { incomplete, other, future, craft, reagent }
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RoutePlannerInputSnapshot = { Get = function() return {} end },
      TaskExplorer = {
        GetReadyZoneIDs = function() return { ["300"] = true } end,
        IsPlannerTaskInReadyZone = function(task, readyZones)
          return type(task.point) == "table"
            and readyZones[tostring(task.point.zone)] == true
        end,
      },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "1 yd", 1 end,
      WorldContext = { Player = function() return nil end },
      _taskListSourceTasks = { incomplete, future, completed, other, craft, reagent },
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function() return settings end,
        Route = function() return taskList end,
        TaskList = function() return taskList end,
        IsTaskListMode = function() return true end,
        ActiveStep = function() return 1 end,
        Unmapped = function() return {} end,
        IsSourceRefreshRunning = function() return false end,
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
        LoadTaskList = function() taskListReloads = taskListReloads + 1 end,
        EnsureTaskListFutureTasks = function()
          futureTaskEnsures = futureTaskEnsures + 1
          return true
        end,
        SetTaskListOrdering = function()
          orderingRequests = orderingRequests + 1
          return true
        end,
      })
      windows.CreateWindow()
      local originalRender = windows.frame.Render
      local renderRequests = 0
      windows.frame.Render = function(...)
        renderRequests = renderRequests + 1
        return originalRender(...)
      end
      optionsDropdown = windows.frame.taskListOptions
      activeMenuList = "filter"
      dropdownInitializers[optionsDropdown](optionsDropdown, 2, activeMenuList)
      Harness.assertEqual(2, #taskFilterOptions)
      Harness.assertNotNil(otherOptions)
      Harness.assertNotNil(thisZoneFilter)
      Harness.assertNotNil(onlyReadyZonesFilter)
      Harness.assertEqual("Options", optionsDropdownLabel,
        "the dropdown starts with a fixed label")
      local function visibleObjectiveRouteKeys()
        local rows = {}
        for _, widget in ipairs(widgets) do
          if widget.shown and widget.objectiveRow and widget.step then
            local y = widget.point and tonumber(widget.point[5]) or 0
            rows[#rows + 1] = { key = widget.step.routeKey, y = -y }
          end
        end
        table.sort(rows, function(first, second) return first.y < second.y end)
        local keys = {}
        for _, row in ipairs(rows) do keys[#keys + 1] = row.key end
        return keys
      end
      local function assertVisibleRouteKeys(expected, message)
        Harness.assertEqual(table.concat(expected, ","), table.concat(
          visibleObjectiveRouteKeys(), ","), message)
      end
      assertVisibleRouteKeys({ "ready", "other", "craft" })
      taskFilterOptions[2].func(nil, nil, nil, true)
      assertVisibleRouteKeys({ "ready", "other", "future", "craft" },
        "future rows keep their independently sorted positions")
      Harness.assertEqual(0, taskListReloads,
        "showing future tasks does not reload the task-list snapshot")
      Harness.assertEqual(0, futureTaskEnsures,
        "showing future tasks does not collect or reorder tasks")
      Harness.assertEqual("Options", optionsDropdownLabel,
        "refreshing the menu does not change its label")
      Harness.assertTrue(settings.nearestHideCompleted,
        "showing future tasks leaves completed tasks hidden")
      Harness.assertFalse(settings.nearestHideFuture,
        "showing future tasks changes only the future filter")
      Harness.assertTrue(taskFilterOptions[2].checked(),
        "the Future checkbox reflects its updated setting")
      taskFilterOptions[1].func(nil, nil, nil, true)
      assertVisibleRouteKeys({ "ready", "other", "future", "complete", "craft" },
        "completed and future tasks retain their independently sorted positions")
      Harness.assertEqual(0, taskListReloads,
        "the Completed filter remains a display-only change")
      Harness.assertEqual(0, futureTaskEnsures,
        "the Completed filter does not collect Future tasks")
      Harness.assertEqual("Options", optionsDropdownLabel)
      Harness.assertEqual("ready", taskList[1].routeKey)
      Harness.assertEqual("other", taskList[2].routeKey)
      Harness.assertEqual("future", taskList[3].routeKey)
      Harness.assertFalse(settings.nearestHideCompleted,
        "showing completed tasks changes only the completed filter")
      Harness.assertFalse(settings.nearestHideFuture)
      local questHeaders = 0
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.taskRow and widget.step
          and tonumber(widget.step.questID) == 123 then
          questHeaders = questHeaders + 1
        end
      end
      Harness.assertEqual(2, questHeaders,
        "separate runs of the same quest have separate wrappers")
      Harness.assertTrue(taskFilterOptions[1].checked(),
        "the Completed checkbox reflects its updated setting")
      taskFilterOptions[2].func(nil, nil, nil, false)
      assertVisibleRouteKeys({ "ready", "other", "complete", "craft" },
        "unchecking Future hides future tasks without regrouping other rows")
      Harness.assertEqual(0, taskListReloads,
        "hiding future tasks does not recollect the task snapshot")
      Harness.assertEqual(0, futureTaskEnsures,
        "hiding future tasks does not collect Future tasks")
      Harness.assertTrue(settings.nearestHideFuture)
      Harness.assertFalse(taskFilterOptions[2].checked())
      taskFilterOptions[1].func(nil, nil, nil, false)
      assertVisibleRouteKeys({ "ready", "other", "craft" },
        "unchecking Completed hides only completed tasks again")
      Harness.assertTrue(settings.nearestHideCompleted)
      Harness.assertFalse(taskFilterOptions[1].checked())
      local previousRenderRequests = renderRequests
      otherOptions.func(nil, nil, nil, true)
      assertVisibleRouteKeys({ "ready", "other" },
        "Other options hides craft rows while preserving the ordered task sequence")
      Harness.assertEqual(previousRenderRequests + 1, renderRequests,
        "Other options updates the display")
      Harness.assertEqual(0, orderingRequests,
        "Other options does not request task reordering")
      Harness.assertFalse(settings.nearestHideOtherOptions)
      Harness.assertTrue(otherOptions.checked())
      Harness.assertEqual(0, taskListReloads)
      Harness.assertEqual(0, futureTaskEnsures)
      Harness.assertEqual(5, dropdownRefreshes)
      taskFilterOptions[2].func(nil, nil, nil, true)
      local previousRenderRequests = renderRequests
      thisZoneFilter.func(nil, nil, nil, true)
      assertVisibleRouteKeys({ "ready", "future" },
        "zone filtering keeps in-zone work and future tasks from other zones")
      Harness.assertEqual(previousRenderRequests + 1, renderRequests,
        "zone filtering updates only the display")
      Harness.assertTrue(settings.taskListThisZoneOnly)
      Harness.assertTrue(thisZoneFilter.checked())
      Harness.assertEqual(0, taskListReloads,
        "zone filtering does not reload the task-list snapshot")
      Harness.assertEqual(0, futureTaskEnsures,
        "zone filtering does not collect future tasks")
      Harness.assertTrue(ToDo.RoutePlannerInputSnapshot.MatchesSettings({
        settings = {
          nearestHideCompleted = true,
          nearestHideFuture = true,
          nearestHideOtherOptions = true,
          taskListHideRecipes = true,
          taskListThisZoneOnly = true,
          taskListOnlyReadyZones = true,
          taskListLowest40Levels = true,
          taskListAvailableFilters = { npc = true, pvp = true },
          taskListOrdering = "time",
        },
      }, {
        nearestHideCompleted = false,
        nearestHideFuture = false,
        nearestHideOtherOptions = false,
        taskListHideRecipes = false,
        taskListThisZoneOnly = false,
        taskListOnlyReadyZones = false,
        taskListLowest40Levels = false,
        taskListAvailableFilters = { npc = false, pvp = false },
        taskListOrdering = "nearest",
      }), "task filters and ordering do not stale the planner-input snapshot")
      taskFilterOptions[2].func(nil, nil, nil, true)
      local previousReadyZoneRenderRequests = renderRequests
      onlyReadyZonesFilter.func(nil, nil, nil, true)
      assertVisibleRouteKeys({ "ready" },
        "only ready zones keeps tasks whose Zone Guide zones are green")
      Harness.assertTrue(settings.taskListOnlyReadyZones)
      Harness.assertTrue(onlyReadyZonesFilter.checked())
      Harness.assertEqual(previousReadyZoneRenderRequests + 1, renderRequests,
        "ready-zone filtering updates only the display")
      Harness.assertEqual(0, taskListReloads,
        "ready-zone filtering does not reload the task-list snapshot")
      Harness.assertEqual(0, orderingRequests,
        "ready-zone filtering does not reorder tasks")
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task list keeps adjusted quest XP in the hover tooltip", function()
    local game = fixtures.FakeWoWClient.new({ level = 30 })
    game.UnitXP = function() return 0 end
    game.UnitXPMax = function()
      return ToDo.QuestXPProjection.XPToNextLevel(game.level)
    end
    game.GetMaxPlayerLevel = function() return 60 end
    local widgets = installFakeUI(game)
    local point = { c = 0, x = 10, y = 0 }
    local taskList = {
      { kind = "objective", questID = 10, routeKey = "quest-10-objective",
        questTitle = "Quest with XP", point = point,
        estimatedTravelSeconds = 100, estimatedTotalSeconds = 100,
        estimatedQuestCompletionSeconds = 600 },
      { kind = "turnin", questID = 10, routeKey = "quest-10-turnin",
        questTitle = "Quest with XP", point = point, questXPBase = 500,
        questXPLevel = 20, estimatedQuestCompletionSeconds = 600 },
    }
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = {
        QuestIDForStep = function() return nil end,
        ShowStepTooltip = ToDo.QuestOpening.ShowStepTooltip,
      },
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
      local questHeader
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.taskRow and widget.stepIndex == 1 then
          questHeader = widget
          break
        end
      end
      Harness.assertNotNil(questHeader)
      Harness.assertEqual("~100s", questHeader.estimate.text)
      questHeader.scripts.OnEnter(questHeader)
      local tooltip = table.concat(game.GameTooltip.lines or {}, "\n")
      Harness.assertStringContains(tooltip, "Estimated remaining time: ~600s")
      Harness.assertStringContains(tooltip, "Quest XP: 250 XP")
      Harness.assertStringContains(tooltip, "XP/time: ~1500 XP/hour")
      Harness.assertNil(tooltip:find("Includes pickup", 1, true))
      Harness.assertNil(tooltip:find("activity times are unavailable", 1, true))
    end)
    ToDo.Ports.Set("wow", oldGame)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("clicking an item source card navigates to that source instead of the planned one", function()
    local game = fixtures.FakeWoWClient.new()
    local widgets = installFakeUI(game)
    local auctionHouse = { c = 0, x = 500, y = 0, itemSourceCategory = "auctionHouse" }
    local vendor = { c = 0, x = 1000, y = 0, itemSourceCategory = "vendor", targetName = "Thor" }
    local itemTask = { kind = "objective", questID = 9, questTitle = "Linen", routeKey = "linen",
      itemSourceItemID = 2589, itemSourceDetailsByCategory = {}, point = auctionHouse,
      routeCandidates = { auctionHouse, vendor } }
    local routeSteps = { { kind = "turnin", routeKey = "start", questTitle = "Start",
      point = { c = 0, x = 0, y = 0 } }, itemTask }
    local taskListMode = false
    local navigations = {}
    local namespace = setmetatable({
      Ports = ToDo.Ports,
      QuestOpening = { QuestIDForStep = function() return nil end },
      Navigation = {
        IsManualTaskSelected = function() return false end,
        IsManualSourceSelected = function() return false end,
        FindStepIndex = function() return nil end,
        ToggleSourceOption = function(step, index, option)
          navigations[#navigations + 1] = {
            step = step,
            index = index,
            point = option.point,
            title = option.title,
          }
          return true, true, ""
        end,
      },
      RouteAnalysis = { DescribeTaskLocation = function() return "Elwynn Forest" end },
      RouteStartGapText = function() return nil end,
      RouteGapText = function() return "200 yd", 1 end,
      WorldContext = { Player = function() return nil end },
      RouteOrdering = setmetatable({
        TaskEdges = ToDo.RouteOrdering.BuildTaskEdges(routeSteps,
          function(from, to) return math.abs(to.x - from.x) end),
      }, { __index = ToDo.RouteOrdering }),
    }, { __index = ToDo })
    local oldGame = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", game)
    local ok, failure = pcall(function()
      loadAddonChunk("PlannerWindows.lua", namespace)
      local windows = {}
      namespace.AttachPlannerWindows(windows, {
        Settings = function()
          return { nearestHideOtherOptions = false }
        end,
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
      local sourceOptionsRow
      for _, widget in ipairs(widgets) do
        if widget.shown and widget.step == itemTask
          and type(widget.toggleButton) == "table" then
          sourceOptionsRow = widget
          break
        end
      end
      Harness.assertNotNil(sourceOptionsRow, "the item should expose its source alternatives")
      sourceOptionsRow.toggleButton.scripts.OnClick(sourceOptionsRow.toggleButton)
      local cards = {}
      for _, widget in ipairs(widgets) do
        if widget.shown and type(widget.entry) == "table" then cards[#cards + 1] = widget end
      end
      Harness.assertEqual(1, #cards,
        "Other options shows only the slower source as a navigable card")
      local vendorCard = cards[1]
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
    local point = { c = 0, x = 1, y = 1, itemSourceCategory = "farming" }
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

  Harness.test("confirmed turn-in preserves route state without requesting Task List ordering", function()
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
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "level"
    planner._taskListMode = true
    planner._taskListPathActive = false
    planner._taskListSourceTasks = {}
    local refreshRequests = {}
    local originalTaskListRefresh = planner.RequestNearestTaskListRefresh
    planner.RequestNearestTaskListRefresh = function(
        trigger, reloadSources, acceptedQuestIDs, refreshQuestIDs)
      refreshRequests[#refreshRequests + 1] = {
        trigger = trigger,
        reloadSources = reloadSources,
        acceptedQuestIDs = acceptedQuestIDs,
        refreshQuestIDs = refreshQuestIDs,
      }
      return true
    end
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
      tasks = {
        planner.RouteSourceCache.CopyFields(route[1]),
        planner.RouteSourceCache.CopyFields(route[2]),
      },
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
    planner.RequestNearestTaskListRefresh = originalTaskListRefresh
    Harness.assertEqual(0, #refreshRequests,
      "a confirmed turn-in reconciles loaded rows without requesting Task List ordering")

    local handInOnly = { kind = "turnin", questID = 103, handInOnly = true,
      routeKey = "quest-turnin:103", point = point }
    result[#result + 1] = handInOnly
    local inputs = planner.RoutePlannerInputSnapshot.Get()
    Harness.assertNotNil(inputs.planningContext.availableQuestProjection.provider,
      "the published snapshot retains its quest availability provider")
    local updatedInputs = planner.RouteSourceCache.CopyFields(inputs)
    updatedInputs.tasks = planner.RouteSourceCache.CopyFields(inputs.tasks)
    updatedInputs.planningContext =
      planner.RouteSourceCache.CopyFields(inputs.planningContext)
    updatedInputs.planningContext.discovery = nil
    updatedInputs.planningContext.availableQuestProjection = nil
    updatedInputs.tasks[#updatedInputs.tasks + 1] = handInOnly
    planner.RoutePlannerInputSnapshot.Set(updatedInputs, false)
    game.actionState.completedQuests[103] = true
    planner.HandleAddonEvent("QUEST_TURNED_IN", 103)
    Harness.assertEqual(1, #captured.read.Route(),
      "a completed-quest delta confirms a hand-in-only task")
    Harness.assertTrue(planner.RoutePlannerInputSnapshot.Get()
      .planningContext.goalState.completedQuests[103],
      tostring(planner.RoutePlannerInputSnapshot.staleReason))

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

  Harness.test("route build stages expose progress and elapsed time", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    planner.RouteAnalysis.InitializeSavedVariables({})
    local clock = 0
    planner.Ports.NowMilliseconds = function() return clock end
    local progress = planner.RouteProgress
    local function stageRows() return progress.StageRows() or {} end
    progress.BeginStages(true, true)
    local rows = stageRows()
    Harness.assertEqual(3, #rows, "goal builds skip the ordering stage")
    Harness.assertEqual("running", rows[1].status)
    Harness.assertEqual("waiting", rows[2].status, "later stages wait")

    clock = 1500
    progress.SetTravelModel(50, 100)
    rows = stageRows()
    Harness.assertEqual("done", rows[1].status)
    Harness.assertEqual("1.5 s", rows[1].time)
    Harness.assertEqual("50%", rows[2].status)

    clock = 70000
    progress.SetGoalSearch({ completedGoals = 1, goalCount = 3, currentBranchDepth = 12,
      expandedStates = 500, lowerBoundPrunes = 7 })
    rows = stageRows()
    Harness.assertEqual("1m 08s", rows[2].time)
    Harness.assertEqual("running", rows[3].status)
    Harness.assertStringContains(rows[3].detail,
      "goals 1/3 · depth 12 · 500 states · 7 pruned")

    progress.FinishStages()
    Harness.assertEqual(0, #stageRows(), "the first solution replaces the stage rows")
    progress.BeginStages(true, true)
    progress.ShowStages(false)
    rows = stageRows()
    Harness.assertEqual(3, #rows, "non-goal builds retain ordering instead of search")
    progress.SetOrdering(1, 2)
    rows = stageRows()
    Harness.assertEqual("50%", rows[3].status)
    progress.FinishStages()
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
    local taskExplorerWindow
    local createFrame = game.CreateFrame
    game.CreateFrame = function(self, name, ...)
      local frame = createFrame(self, name, ...)
      if name == "ToDoTrackerTaskExplorer" then taskExplorerWindow = frame end
      return frame
    end
    local routeBuildDiagnostics = {}
    planner.LogDiagnostic = function(topic, message)
      if topic == "Route build error" then
        routeBuildDiagnostics[#routeBuildDiagnostics + 1] = tostring(message)
      end
      return true
    end
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    for _, fileName in ipairs({
      "QuestAvailability.lua",
      "TaskGoalCatalog.lua",
      "TaskGoalReconciler.lua",
      "QuestObjectiveRules.lua",
      "TaskDiscovery.lua",
      "TaskExplorer.lua",
      "TaskActionSimulator.lua",
    }) do
      loadAddonChunk(fileName, planner)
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
    local protectedCallbackPreviousStep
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
      local function pollSearchWork()
        local stopped, yieldRequested = options.onSearchWork()
        if yieldRequested then options.onSearchYield() end
        return stopped
      end
      if outcome == "yield" then
        yieldingSearch = true
        options.onProgress(7, { expandedStates = 7 })
        game.clock = game.clock + 0.049
        pollSearchWork()
        Harness.assertNil(searchResumeDelay, "49 ms should not yield")
        game.clock = game.clock + 0.002
        pollSearchWork()
        local advice = captured.read.Route().recommendedAbandons
        Harness.assertEqual(333, Harness.assertNotNil(advice)[1].questID,
          "the published partial route already recommends the failed quest")
        local missing
        for _, entry in ipairs(advice) do
          if entry.questID == 400 then missing = entry end
        end
        Harness.assertNil(missing,
          "unprogressed quest suggestions no longer depend on a partial route")
        game.clock = game.clock + 0.051
        pollSearchWork()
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
        Harness.assertFalse(pollSearchWork(),
          "elapsed wall time must not stop unlimited route optimization")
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
        Harness.assertEqual("old", captured.read.Route()[1].routeKey,
          "partial candidates wait for a safe planner checkpoint")
        yieldingSearch = true
        game.clock = game.clock + 0.049
        pollSearchWork()
        Harness.assertTrue(searchResumeDelay == nil or searchResumeDelay == 0.01,
          "publication resume starts a fresh slice")
        yieldingSearch = false
        captured.windows.frame.goalSearchUserCancelled = true
        return nil, { status = "partial", partial = true, cancelled = true }
      end
      if outcome == "renderTravelYield" then
        local route = { { kind = "objective", questID = 22, routeKey = "new",
          point = { c = 0, x = 3, y = 0 } } }
        local info = { status = "bestFound", exact = false,
          bestEstimatedSeconds = 8 }
        local previousRender = captured.windows.frame.Render
        local renderCheckpointCalled = false
        searchResumeDelay = nil
        yieldingSearch = true
        captured.windows.frame.Render = function(frame, ...)
          if not renderCheckpointCalled then
            renderCheckpointCalled = true
            game.clock = game.clock + 0.051
            travelCheckpoint()
          end
          return previousRender(frame, ...)
        end
        options.onSolution(route, info)
        captured.windows.frame.Render = previousRender
        yieldingSearch = false
        Harness.assertTrue(renderCheckpointCalled,
          "published routes render while the planner worker is active")
        Harness.assertNil(searchResumeDelay,
          "travel progress must not yield from inside window rendering")
        return route, info
      end
      if outcome == "worseCandidate" or outcome == "betterCandidate" then
        local route = { { kind = "objective", questID = 22, routeKey = "new",
          point = { c = 0, x = 3, y = 0 } } }
        local info = {
          status = "bestFound", exact = false,
          bestEstimatedSeconds = outcome == "betterCandidate" and 8 or 20,
        }
        options.onSolution(route, info)
        return route, info
      end
      if outcome == "protectedCallback" then
        local route = { { kind = "objective", questID = 22, routeKey = "new",
          point = { c = 0, x = 3, y = 0 } } }
        local info = { status = "bestFound", exact = false,
          bestEstimatedSeconds = 8 }
        local callbackOK, callbackError = pcall(options.onSolution, route, info)
        Harness.assertTrue(callbackOK, tostring(callbackError))
        Harness.assertFalse(protectedCallbackPreviousStep == captured.read.Route()[1],
          "the candidate is published without yielding inside the protected callback")
        return route, info
      end
      if outcome == "unsafeYield" then
        local callbackOK, callbackError = pcall(options.onSearchYield)
        Harness.assertFalse(callbackOK, tostring(callbackError))
        error(callbackError, 0)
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
    prepared.planningContext.settings =
      planner.RoutePlannerInputSnapshot.ComparableSettingsSnapshot(settings)
    prepared.filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID) or {}) do
        prepared.filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    planner.RoutePlannerInputSnapshot.Set(prepared, false)
    planner._taskListMode = true
    planner._taskListSourceTasks = { oldStep }
    local taskList = {
      open = function()
        if not captured.windows.frame:IsShown() then
          planner.HandlePlannerCommand("")
        end
        Harness.assertTrue(captured.windows.frame:IsShown(),
          "the Task List opens through the addon's normal toggle action")
      end,
      SetSort = function(ordering)
        local selected, reason = planner.SetTaskListOrdering(ordering, true)
        Harness.assertTrue(selected, tostring(reason))
      end,
    }
    local settingsWindow = {
      rebuildRoute = function()
        planner.TaskExplorer.Open()
        planner.TaskExplorer.SelectTab("route")
        Harness.assertNotNil(taskExplorerWindow)
        taskExplorerWindow.buildRouteButton.scripts.OnClick()
      end,
    }
    local exerciseUserFlow = true
    local function runBuild(expectedTaskListOrdering)
      if exerciseUserFlow then
        taskList.open()
        taskList.SetSort("path")
        settingsWindow.rebuildRoute()
      else
        captured.actions.BuildRoute(false, true, "Manual build", prepared)
      end
      Harness.assertEqual(expectedTaskListOrdering or "path",
        settings.taskListOrdering,
        "route builds preserve the selected Task List sort")
      for _ = 1, 200 do
        if not captured.windows.frame.buildingRoute then break end
        if not game:RunNextTimer() then break end
      end
      Harness.assertFalse(captured.windows.frame.buildingRoute,
        table.concat(settings.routeBuildLog, "\n"))
      if exerciseUserFlow then
        Harness.assertEqual(0, #routeBuildDiagnostics,
          "the UI-driven rebuild completes without a coroutine build error")
        exerciseUserFlow = false
        planner._taskListMode = false
        planner._taskListPathActive = false
        planner._taskListSourceTasks = nil
      end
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
    Harness.assertTrue(planner.RouteProgress.GetBuildStatus() ~= "",
      "the finished build status remains available in the Route tab")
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
    Harness.assertTrue(planner.RouteProgress.GetBuildStatus() ~= "",
      "the dead-end result is available from the Route tab")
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
    Harness.assertTrue(planner.RouteProgress.GetBuildStatus() ~= "",
      "the partial-route result is available from the Route tab")
    Harness.assertStringContains(table.concat(settings.routeBuildLog, "\n"),
      "publication=20 ms in 1")

    outcome = "limit"
    table.remove(captured.read.Route(), 1)
    runBuild()
    Harness.assertEqual(0, #captured.read.Route(), "no unordered route is shown without a previous one")
    Harness.assertTrue(planner.RouteProgress.GetBuildStatus() ~= "",
      "the search-limit result is available from the Route tab")

    settings.autoOptimize = true
    planner.BestRouteData = {
      schemaVersion = 1,
      best = {
        costSeconds = 12,
        routeKeys = { "new" },
        steps = {
          { routeKey = "new", point = { c = 0, x = 2, y = 0 } },
        },
      },
    }
    outcome = "worseCandidate"
    runBuild()
    Harness.assertEqual("new", captured.read.Route()[1].routeKey,
      "a reconciled template can publish before search finds a new incumbent")
    Harness.assertEqual(2, captured.read.Route()[1].point.x,
      "a more expensive search candidate must not replace the template")
    Harness.assertEqual(12, captured.read.Route().goalSearch.bestEstimatedSeconds)
    Harness.assertEqual(20,
      captured.read.Route().goalSearch.searchBestEstimatedSeconds)
    Harness.assertFalse(captured.read.Route().goalSearch.exact,
      "the ordinary search cannot prove optimality while excluding the template")
    Harness.assertEqual("new", searchOptions.preferredRouteKeys[1],
      "template route order is passed as a search hint")

    planner.BestRouteData = {
      schemaVersion = 1,
      best = {
        costSeconds = 12,
        routeKeys = { "new" },
        steps = { { routeKey = "new" } },
      },
    }
    outcome = "worseCandidate"
    runBuild()
    Harness.assertEqual(3, captured.read.Route()[1].point.x,
      "a template without selected points must not remain the route incumbent")
    Harness.assertStringContains(table.concat(settings.routeBuildLog, "\n"),
      "incumbent was not published")

    planner.BestRouteData = {
      schemaVersion = 1,
      best = {
        costSeconds = 12,
        routeKeys = { "new" },
        steps = {
          { routeKey = "new", point = { c = 0, x = 2, y = 0 } },
        },
      },
    }
    outcome = "betterCandidate"
    runBuild()
    Harness.assertEqual(3, captured.read.Route()[1].point.x,
      "a cheaper search candidate replaces the template")
    Harness.assertEqual(8, captured.read.Route().goalSearch.bestEstimatedSeconds)

    protectedCallbackPreviousStep = captured.read.Route()[1]
    local autoOptimize = settings.autoOptimize
    settings.autoOptimize = true
    outcome = "protectedCallback"
    runBuild()
    Harness.assertFalse(protectedCallbackPreviousStep == captured.read.Route()[1],
      "the candidate is rendered after leaving the protected planner callback")
    settings.autoOptimize = autoOptimize

    outcome = "renderTravelYield"
    runBuild()

    local previousHeadlessRouteBuild = planner._headlessRouteBuild
    planner._headlessRouteBuild = true
    outcome = "unsafeYield"
    runBuild()
    planner._headlessRouteBuild = previousHeadlessRouteBuild
    local routeBuildError = Harness.assertNotNil(routeBuildDiagnostics[#routeBuildDiagnostics])
    Harness.assertStringContains(routeBuildError, "attempt to yield across")
    Harness.assertStringContains(routeBuildError, "[route-build yield: Searching for a goal-complete route...]")
    Harness.assertStringContains(routeBuildError, "Route-build yield site:")
    Harness.assertStringContains(routeBuildError, "Searching for a goal-complete route")
    Harness.assertStringContains(routeBuildError, "Route-build yield worker matched: true")

    settings.taskListOrdering = "zonePlan"
    planner._taskListMode = true
    planner._taskListSourceTasks = { oldStep }
    outcome = "limit"
    runBuild("zonePlan")
  end)

  Harness.test("clearing the current route removes runtime plan state and keeps settings", function()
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
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "time"
    local route = captured.read.Route()
    route[1] = { kind = "objective", routeKey = "clear-spec-route" }
    planner.RouteOrdering.TravelPath = function() return {} end
    planner.RouteOrdering.TravelLegCache = { cached = true }
    planner.RouteOrdering.TaskEdges = { cached = true }

    local cleared, message = planner.RouteAnalysis.ClearCurrentPlan()

    Harness.assertTrue(cleared, message)
    Harness.assertStringContains(message, "cleared")
    Harness.assertEqual(0, #captured.read.Route())
    Harness.assertNil(planner.RouteAnalysis.GetCurrentPlan())
    Harness.assertNil(planner.RouteOrdering.TravelPath)
    Harness.assertNil(planner.RouteOrdering.TravelLegCache)
    Harness.assertNil(planner.RouteOrdering.TaskEdges)
    Harness.assertEqual("time", settings.taskListOrdering,
      "clearing the plan preserves saved route preferences")
  end)

  Harness.test("route optimization continues until stopped and retains its best route", function()
    local function runCase(mode)
      local game = fixtures.FakeWoWClient.new({
        worldPosition = { c = 0, x = 0, y = 0 },
      })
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
      local mapWise = {
        RoutePlanner = {
          Data = function()
            return { nodes = {}, flights = {}, ships = {} }
          end,
        },
        Provider = { kinds = { npc = {} }, Entity = function() return {} end },
      }
      planner.Ports.Set("mapwise", mapWise)
      local catalogLoaded, catalogError = planner.MasterDataCatalog.Initialize()
      Harness.assertTrue(catalogLoaded, tostring(catalogError))
      local settings = planner.RouteAnalysis.InitializeSavedVariables({
        planTarget = { mode = "allTasks" }, taskGrouping = "off",
        areaSweepYards = 225, goalSearchMinutes = 1, autoOptimize = false,
        routeZoneScope = mode == "zone" and "7001" or "all",
      })
      if mode == "automatic" then
        settings.taskListOrderingTimerDelayMS = 125
      end
      Harness.assertNil(settings.taskGrouping)
      Harness.assertEqual(225, settings.nearbyTaskRadiusYards)
      Harness.assertNil(settings.areaSweepYards)
      Harness.assertEqual(0, settings.goalSearchMinutes)
      Harness.assertTrue(settings.autoOptimize)
      loadAddonChunk("TaskActionSimulator.lua", planner)
      local buildError
      planner.LogDiagnostic = function(topic, message)
        if topic == "Route build error" then buildError = message end
      end
      captured.windows.CreateWindow()
      local taskExplorerStatusUpdates = 0
      planner.TaskExplorer = {
        UpdateRouteStatus = function()
          taskExplorerStatusUpdates = taskExplorerStatusUpdates + 1
        end,
      }
      local sourceCalls = 0
      planner.RouteSourceCache.Get = function()
        sourceCalls = sourceCalls + 1
        error("resuming must not recollect sources")
      end
      local searchCalls, solutions, partials = 0, 0, 0
      local stopRequested, stopPolls = false, 0
      local forcedTimingSlice = false
      local returnedSearchInfo, returnedSearchRouteInfo
      local firstCost, firstStates
      local search = planner.GoalPlanner.SearchRouteWithExclusions
      planner.GoalPlanner.SearchRouteWithExclusions = function(tasks, plan, state, origin, model, options)
        searchCalls = searchCalls + 1
        if mode == "zone" then
          Harness.assertEqual(2, #tasks)
          Harness.assertEqual("skill:1", tasks[1].routeKey)
          Harness.assertEqual(1, #tasks[1].points)
          Harness.assertEqual(7001, tasks[1].points[1].zone)
          Harness.assertEqual(1, #tasks[1].routeCandidates)
          Harness.assertEqual(7001, tasks[1].routeCandidates[1].point.zone)
          Harness.assertEqual("skill:2", tasks[2].routeKey)
          Harness.assertEqual(7001, tasks[2].points[1].zone)
          Harness.assertEqual("ready",
            planner._routeBuildDiagnostics.mappingPreflight.status,
            "an unmapped task with no location must not block a zone-scoped route")
          Harness.assertEqual(0,
            planner._routeBuildDiagnostics.mappingPreflight.blockingCount)
          Harness.assertEqual(1, planner._routeBuildDiagnostics.unmappedTaskCount,
            "the unlocated task remains visible in route diagnostics")
        end
        local onSolution, onPartial = options.onSolution, options.onPartialSolution
        local onSearchWork = options.onSearchWork
        options.onSearchWork = function(...)
          game.clock = game.clock + 0.005
          if mode == "automatic" and solutions > 0 and not forcedTimingSlice then
            forcedTimingSlice = true
            game.clock = game.clock + 0.1
          end
          local stopped, yieldRequested = onSearchWork(...)
          if stopped then stopPolls = stopPolls + 1 end
          return stopped, yieldRequested
        end
        options.onSolution = function(route, info)
          solutions = solutions + 1
          firstCost = firstCost or info.estimatedSeconds
          firstStates = firstStates or info.expandedStates
          local accepted = onSolution(route, info)
          if mode == "stop" and not stopRequested then
            stopRequested = assert(planner.RouteAnalysis.StopBuild())
          end
          return accepted
        end
        options.onPartialSolution = function(...)
          partials = partials + 1
          return onPartial(...)
        end
        local result, info, searchError = search(tasks, plan, state, origin, model, options)
        returnedSearchInfo = info
        returnedSearchRouteInfo = result and result.goalSearch
        return result, info, searchError
      end
      local tasks
      if mode == "zone" then
        local selectedZonePoint = { c = 0, zone = 7001, x = 1, y = 0 }
        local otherZonePoint = { c = 0, zone = 7002, x = 0, y = 2 }
        tasks = {
          {
            kind = "classSkill", spellID = 5001, routeKey = "skill:1",
            points = { selectedZonePoint, otherZonePoint },
            routeCandidates = {
              { point = selectedZonePoint, weight = 1 },
              { point = otherZonePoint, weight = 2 },
            },
          },
          {
            kind = "classSkill", spellID = 5002, routeKey = "skill:2",
            points = { selectedZonePoint },
          },
          {
            kind = "classSkill", spellID = 5003, routeKey = "skill:3",
            points = { otherZonePoint },
          },
        }
      else
        tasks = {}
        for index, point in ipairs({
          { c = 0, x = 1, y = 0 }, { c = 0, x = 0, y = 2 }, { c = 0, x = 3, y = 0 },
        }) do
          tasks[index] = { kind = "classSkill", spellID = 5000 + index,
            routeKey = "skill:" .. index, points = { point } }
        end
      end
      local prepared = {
        tasks = tasks,
        planningContext = {
          goalSearchEnabled = true, allTasksTarget = true,
          goalState = planner.ActionState.Create({ level = 20, simulationReady = true }),
          origin = { c = 0, x = 0, y = 0 },
          unmappedRows = mode == "zone" and {
            {
              source = "Class skills",
              task = { kind = "classSkill", routeKey = "skill:unlocated" },
            },
          } or {},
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
      advance(mode == "stop" or mode == "combat" or mode == "automatic")
      if mode == "automatic" then
        local state = planner.RouteAnalysis.GetBuildState()
        Harness.assertTrue(state.active,
          buildError or "the search should remain active after its first route")
        local pendingTimers = #game.timerQueue
        local clock = game.clock
        Harness.assertTrue(planner.RouteAnalysis.SetIncrementalWorkTimerDelayMS(0))
        Harness.assertEqual(pendingTimers + 1, #game.timerQueue,
          "changing the shared delay reschedules the active route build")
        Harness.assertTrue(game:RunNextTimer(),
          "the active route build resumes using the updated delay")
        Harness.assertTrue(game.clock < clock + 0.125,
          "the updated zero delay applies without waiting for the old timer")
        advance()
      end
      if mode == "combat" then
        game:SetCombat(true)
        Harness.assertTrue(game:RunNextTimer(), "the suspended search resumes to check combat")
        Harness.assertTrue(captured.windows.frame.routeBuildPausedForCombat)
        game:SetCombat(false)
        planner.HandleAddonEvent("PLAYER_REGEN_ENABLED")
        advance()
        Harness.assertFalse(captured.windows.frame.buildingRoute,
          "the search did not resume after combat")
        Harness.assertEqual(1, searchCalls, "the paused production search should resume in place")
        Harness.assertTrue(partials > 0, "the resumed search should publish partial routes")
        Harness.assertEqual(0, sourceCalls)

        captured.actions.BuildRoute(false, true, "Manual build after combat", prepared)
        advance()
        Harness.assertFalse(captured.windows.frame.buildingRoute,
          "the manual rebuild after combat did not finish")
        Harness.assertEqual(2, searchCalls, "the manual rebuild should start a fresh production search")
        Harness.assertEqual(0, sourceCalls)
        Harness.assertNil(buildError, tostring(buildError))
        return
      end
      if mode == "stop" then advance() end
      Harness.assertFalse(planner.RouteAnalysis.GetBuildState().active,
        captured.windows.frame.status:GetText())
      Harness.assertEqual(1, searchCalls, "the route is built in one search invocation")
      Harness.assertEqual(0, sourceCalls)
      local route = captured.read.Route()
      Harness.assertTrue(route.goalReached)
      if mode == "stop" then
        Harness.assertTrue(stopRequested)
        Harness.assertTrue(stopPolls > 0, "the running search did not poll the stop request")
        Harness.assertFalse(route.goalSearch.exact)
        Harness.assertEqual("searchWorkStopped", route.goalSearch.terminationReason,
          "stop reason: " .. tostring(route.goalSearch.terminationReason) .. "/"
            .. " status=" .. tostring(route.goalSearch.status)
            .. " exact=" .. tostring(route.goalSearch.exact)
            .. " partial=" .. tostring(route.goalSearch.partial)
            .. " total=" .. tostring(route.goalSearch.totalExpandedStates)
            .. " core=" .. tostring(returnedSearchInfo and returnedSearchInfo.terminationReason)
            .. " route=" .. tostring(returnedSearchRouteInfo
              and returnedSearchRouteInfo.terminationReason))
        Harness.assertStringContains(captured.windows.frame.status:GetText(),
          "Search stopped; kept")
      else
        Harness.assertTrue(route.goalSearch.exact,
          "the search remains unlimited until completion")
        if mode ~= "zone" then
          Harness.assertTrue(route.goalSearch.estimatedSeconds < firstCost,
            "the search should improve the first complete solution")
          Harness.assertTrue(route.goalSearch.expandedStates > firstStates)
        end
      end
      Harness.assertTrue(partials > 0, "partial routes are published during optimization")
      local replayed, _, _, replayError = planner.GoalPlanner.ReplayRoutePrefix(
        route, prepared.planningContext.goalState, nil, #route)
      Harness.assertNotNil(replayed, replayError)
      if mode == "zone" then
        Harness.assertTrue(replayed.knownSpells[5001])
        Harness.assertTrue(replayed.knownSpells[5002])
        Harness.assertTrue(not replayed.knownSpells[5003])
      else
        for index = 1, 3 do Harness.assertTrue(replayed.knownSpells[5000 + index]) end
      end
    end
    runCase("stop")
    runCase("automatic")
    runCase("combat")
    runCase("zone")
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
      settings.autoOptimize = true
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
      local searchedPlans = {}
      local search = planner.GoalPlanner.SearchRouteWithExclusions
      planner.GoalPlanner.SearchRouteWithExclusions = function(tasks, plan, state, origin, travel, options)
        calls = calls + 1
        searchedPlans[calls] = plan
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
      local inputSnapshot = {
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
          settings = planner.RouteSourceCache.CopyFields(settings),
          origin = { c = 0, x = 0, y = 0 },
        },
      }
      if stageOnly then table.remove(inputSnapshot.tasks, 1) end
      local snapshot = planner.RoutePlannerInputSnapshot.Set(inputSnapshot)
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
        Harness.assertFalse(captured.windows.frame.buildingRoute,
          "accepted quest search did not finish: "
            .. tostring(captured.windows.frame.status:GetText()) .. "\n"
            .. table.concat(settings.routeBuildLog or {}, "\n"))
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
        local targetLevel = game.actionState.level + 1
        settings.planTarget = { mode = "reachLevel", level = targetLevel }
        planner.RouteAnalysis.CancelBuildForSettingsChange("Route goal changed.")
        for _ = 1, 200 do
          if not captured.windows.frame.buildingRoute then break end
          if not game:RunNextTimer() then break end
        end
        Harness.assertEqual(1, calls, "changing a goal does not reload or recollect tasks")
        Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
        Harness.assertEqual(0, sourceCalls)
        local currentSnapshot = planner.RoutePlannerInputSnapshot.Get()
        local started, startError = planner.RouteAnalysis.BuildRoute(currentSnapshot)
        Harness.assertTrue(started, tostring(startError))
        for _ = 1, 200 do
          if not captured.windows.frame.buildingRoute then break end
          if not game:RunNextTimer() then break end
        end
        Harness.assertEqual(2, calls,
          "the new goal is searched against the same loaded task snapshot")
        Harness.assertEqual(ToDo.GoalModel.TYPE_LEVEL, searchedPlans[2].goals[1].type)
        Harness.assertEqual(targetLevel, searchedPlans[2].goals[1].target)
        Harness.assertEqual(0, sourceCalls,
          "changing route goals must not recollect task sources")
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
      settings.autoOptimize = true
      local xp = (kind == "xpLoss" or kind == "levelUp") and 10 or 0
      local setupXPChanged = false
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
        or kind == "bankRelevantConditional" or kind == "bankTransfer"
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
      if kind == "xpDuringSetup" then
        local trackSearchSpellInputs = planner.RouteActionIntegration.TrackSearchSpellInputs
        planner.RouteActionIntegration.TrackSearchSpellInputs = function(frame, inputs)
          trackSearchSpellInputs(frame, inputs)
          if not setupXPChanged and frame.routeBuildPlannerInputs
            and not frame.goalSearchRevalidationReady then
            setupXPChanged = true
            xp = 20
            planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
          end
        end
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
          if kind == "levelUp" then
            visible = { visible[1], visible[3], visible[2] }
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
          if kind == "levelUp" then
            return visible, { status = "bestFound", exact = false }
          end
          if kind == "signals" or kind == "taxiSame" or kind == "taxiChanged"
            or kind == "objective" or kind == "objectiveOngoing" or kind == "xpThenObjective"
            or kind == "complete" or kind == "turnin" or kind == "turninDelayed"
            or kind == "bags" or kind == "bagsUnlocated" or kind == "xpThenBags"
            or kind == "bankTransfer" or kind == "bankTransferReverse"
            or kind == "xp" or kind == "levelUp" or kind == "xpBeforeFirst"
            or kind == "xpDuringSetup"
            or kind == "bankUnrelated" or kind == "bankRelevant"
            or kind == "bankRelevantConditional" then
            return search(tasks, plan, state, origin, travel, options)
          end
          return nil, { cancelled = true }
        end
        restartedTasks, restartedState = tasks, state
        return search(tasks, plan, state, origin, travel, options)
      end
      local point = { c = 0, x = 1, y = 1 }
      local tracksBagItem = kind == "bags" or kind == "bagsUnlocated"
        or kind == "xpThenBags" or kind == "bagsLoss"
        or kind == "bankTransfer" or kind == "bankTransferReverse"
      local tasks = {
        { kind = "objective", questID = 272, questObjectiveIndex = 1,
          routeKey = "objective:272", objectiveCurrent = 0, objectiveCurrentKnown = true,
          objectiveRequired = 1, points = { point },
          routeCandidates = tracksBagItem and { point } or {},
          itemSourceItemID = kind == "bankRelevant" and 777
            or (kind == "bags" or kind == "bagsUnlocated" or kind == "xpThenBags"
              or kind == "bagsLoss" or kind == "bankTransfer"
              or kind == "bankTransferReverse")
              and 100 or nil,
          objectiveItemID = tracksBagItem and 100 or nil,
          inventoryTracked = tracksBagItem },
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
      for _ = 1, 200 do
        if calls == 1 then break end
        if not game:RunNextTimer() then break end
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
      elseif kind == "bagsUnrelated" then
        local itemID = 778
        game:SetBagCount(itemID, 2)
        planner.HandleAddonEvent("BAG_UPDATE_DELAYED")
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
          "an unrelated bag item must not stop a running search")
        Harness.assertEqual(2, planner.RoutePlannerInputSnapshot.Get()
          .planningContext.goalState.bagItems[itemID])
        Harness.assertEqual(planner.RoutePlannerInputSnapshot.Get(),
          captured.windows.frame.routeBuildPlannerInputs)
        return
      elseif kind == "bankUnrelated" or kind == "bankRelevant"
        or kind == "bankRelevantConditional" then
        game.bank[777] = 2
        planner.SaveBankSnapshot("Bank changed")
        Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
          "bank contents are not simulated as carried items")
        Harness.assertEqual(2, planner.RoutePlannerInputSnapshot.Get()
          .planningContext.goalState.bankItems[777])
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
        Harness.assertNotNil(captured.read.Route(), "the route remains available")
        Harness.assertNil(planner.RouteStaleness.GetReason())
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
          game.actionState.level = game.level
        else
          game.C_QuestLog.GetNumQuestLogEntries = function() error("unavailable") end
        end
        planner.HandleAddonEvent("PLAYER_ENTERING_WORLD")
        if kind == "worldLevel" then
          Harness.assertFalse(captured.windows.frame.goalSearchSnapshotChanged,
            "a confirmed level gain is reconciled as live progress")
          Harness.assertEqual(game.level, planner.RoutePlannerInputSnapshot.Get()
            .planningContext.goalState.level)
          Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
        else
          Harness.assertTrue(captured.windows.frame.goalSearchSnapshotChanged,
            "world entry must detect an unreadable quest log")
          Harness.assertNotNil(planner.RoutePlannerInputSnapshot.staleReason)
        end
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
      elseif kind == "levelUp" then
        game.level = game.level + 1
        game.actionState.level = game.level
        xp = 0
        planner.HandleAddonEvent("PLAYER_LEVEL_UP", game.level)
        planner.HandleAddonEvent("PLAYER_XP_UPDATE", "player")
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
          updated.tasks[1].point = updated.tasks[1].points[1]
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
        local outcome = planner.RouteTaskPresentation.SearchOutcome(captured.read.Route(),
          captured.windows.frame.buildingRoute, captured.windows.frame.goalSearchHasIncumbent)
        Harness.assertNil(outcome.label:find("Outdated", 1, true))
      end
      if kind == "objective" or kind == "objectiveOngoing" or kind == "xpThenObjective"
        or kind == "complete" or kind == "turnin" or kind == "turninDelayed"
        or kind == "bags" or kind == "bagsUnlocated" or kind == "xpThenBags"
        or kind == "bankTransfer" or kind == "bankTransferReverse"
        or kind == "xp" or kind == "levelUp" or kind == "xpBeforeFirst"
        or kind == "xpDuringSetup"
        or kind == "cancelAfterXP" then
        Harness.assertEqual(kind == "complete",
          captured.windows.frame.goalSearchSnapshotChanged == true,
          "only a confirmed objective completion stops the stale active search")
        local expectedSearchCalls = kind == "complete" and 2 or 1
        for _ = 1, 200 do
          if kind ~= "complete" and not captured.windows.frame.buildingRoute then break end
          if not game:RunNextTimer() then break end
          if kind == "complete" and not captured.windows.frame.buildingRoute
            and calls >= expectedSearchCalls then break end
        end
        Harness.assertFalse(captured.windows.frame.buildingRoute,
          kind .. " (snapshotChanged="
            .. tostring(captured.windows.frame.goalSearchSnapshotChanged)
            .. ", timers=" .. tostring(game:PendingTimerCount()) .. "): "
            .. tostring(captured.windows.frame.status:GetText()) .. "\n"
            .. table.concat(settings.routeBuildLog or {}, "\n"))
        Harness.assertEqual(expectedSearchCalls, calls,
          "completed objectives restart optimization from the reconciled snapshot only")
        Harness.assertEqual(0, sourceCalls)
        Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
        local route = captured.read.Route()
        if kind == "cancelAfterXP" then
          Harness.assertEqual("stale", route.goalSearch.status,
            "an invalid candidate must not replace the retained route")
          Harness.assertStringContains(planner.RouteProgress.GetBuildStatus(),
            kind == "cancelAfterXP" and "before the displayed route could be validated"
              or "could not be validated")
          Harness.assertStringContains(
            planner.RouteTaskPresentation.SearchOutcome(route, false, false).label, "Outdated")
          return
        end
        if kind ~= "complete" then
          Harness.assertTrue(route.goalSearch.approximate,
            table.concat(settings.routeBuildLog or {}, "\n"))
          Harness.assertFalse(route.goalSearch.exact)
        end
        Harness.assertNil(route.goalSearch.partial,
          kind .. ": the revalidated route must complete the selected tasks; status="
            .. tostring(route.goalSearch.status) .. ", searchStatus="
            .. tostring(route.goalSearch.searchStatus) .. ", exact="
            .. tostring(route.goalSearch.exact) .. "\n"
            .. table.concat(settings.routeBuildLog or {}, "\n"))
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
              "the old search must not restore a completed objective: " .. kind)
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
        elseif kind == "levelUp" then
          local context = planner.RoutePlannerInputSnapshot.Get().planningContext
          Harness.assertEqual(game.level, context.goalState.level)
          Harness.assertEqual(game.level, context.goalState.xpState.level)
          Harness.assertEqual(0, context.goalState.xpState.xp)
          Harness.assertEqual(game.level, context.initialXPState.level)
          Harness.assertEqual(0, context.initialXPState.xp)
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
      "objective", "objectiveOngoing", "xpThenObjective", "complete", "turnin",
      "turninDelayed", "turninMixed", "decrease", "bags", "bagsUnlocated",
      "xpThenBags", "bagsLoss", "bankTransfer", "bankTransferReverse",
      "xp", "xpLoss", "xpBeforeFirst", "xpDuringSetup", "invalidCandidate",
      "cancelAfterXP", "validationRace", "locationChanged", "partialOnly",
      "unplanned", "captureFailure", "signals", "taxiSame", "taxiChanged",
      "bagsUnrelated", "bankUnrelated", "bankRelevant", "bankRelevantConditional",
      "spellRelevant", "spellFailure", "bindChanged", "questSpell",
      "movementRelevant", "currentMount", "worldQuest", "worldLevel",
      "worldQuestFailure", "levelUp",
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
      local oldNow = planner.Ports.NowMilliseconds
      local clock = 0
      planner.Ports.NowMilliseconds = function() return clock end
      planner.RouteAnalysis.BuildPlannerInputSnapshot = function()
        for _ = 1, 5 do
          clock = clock + 20
          local cancelled = coroutine.yield("loading")
          if cancelled then return nil, "load cancelled" end
        end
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
      planner.Ports.NowMilliseconds = oldNow
    end
    runCase(false)
    runCase(true)
  end)

  Harness.test("bag updates during Target Goals loading retain the load and update its snapshot", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local planner = loadPlanner(game)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    Harness.assertEqual(0, #(game.listeners.BAG_UPDATE_DELAYED or {}),
      "bag updates are not subscribed before Target Goals are loaded")
    local snapshot = {
      tasks = {},
      planningContext = {
        goalPlan = { goals = {} },
        goalState = { level = game.level, bagItems = {} },
        conditionalTasks = {},
      },
    }
    local oldNow = planner.Ports.NowMilliseconds
    local clock = 0
    planner.Ports.NowMilliseconds = function() return clock end
    planner.RouteAnalysis.BuildPlannerInputSnapshot = function()
      for _ = 1, 5 do
        clock = clock + 20
        local cancelled = coroutine.yield("loading")
        if cancelled then return nil, "load cancelled" end
      end
      return planner.RoutePlannerInputSnapshot.Set(snapshot, false)
    end
    local finished, result, failure
    local started = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot(nil,
      function(value, reason) finished, result, failure = true, value, reason end)
    Harness.assertTrue(started)
    Harness.assertTrue(game:RunNextTimer())
    Harness.assertEqual(0, #(game.listeners.BAG_UPDATE_DELAYED or {}),
      "bag updates remain unsubscribed while Target Goals are loading")
    game:SetBagCount(100, 1)
    game:Emit("BAG_UPDATE_DELAYED")
    for _ = 1, 10 do
      if finished or not game:RunNextTimer() then break end
    end
    Harness.assertTrue(finished)
    Harness.assertNotNil(result, failure)
    Harness.assertEqual(1, result.planningContext.goalState.bagItems[100])
    Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason)
    Harness.assertEqual(1, #(game.listeners.BAG_UPDATE_DELAYED or {}),
      "bag updates are subscribed after Target Goals finish loading")
    game:SetBagCount(100, 2)
    game:Emit("BAG_UPDATE_DELAYED")
    Harness.assertEqual(2, planner.RoutePlannerInputSnapshot.Get()
      .planningContext.goalState.bagItems[100])
    planner.Ports.NowMilliseconds = oldNow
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
    Harness.assertStringContains(planner.RouteProgress.GetBuildStatus(),
      "planned coverage is not yet known")
  end)

  Harness.test("quest blacklist removes planned tasks in place without a rebuild", function()
    loadAddonChunk("RouteActionConfirmation.lua", ToDo)
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({})
    local inputs = ToDo.RoutePlannerInputSnapshot
    local displayAlternative = {
      kind = "objective", questID = 123, plannedForAvailableQuestID = 123,
      exclusiveAlternative = true,
    }
    local childObjective = {
      kind = "objective", questID = 789,
      parentQuestObjectiveAliases = { { questID = 123, objectiveIndex = 1 } },
    }
    inputs.Set({ tasks = {
      { kind = "availableQuest", questID = 123, routeKey = "accept-123" },
      { kind = "objective", questID = 123, plannedForAvailableQuestID = 123 },
      { kind = "objective", questID = 777, requiredStopKeys = { "accept-123" } },
      childObjective,
      { kind = "objective", questID = 456 },
    }, taskListSeedTasks = {
      { kind = "availableQuest", questID = 123, routeKey = "accept-123" },
      displayAlternative,
      childObjective,
      { kind = "objective", questID = 456 },
    }, optionalTasks = { childObjective }, conditionalTasks = { childObjective },
    planningContext = {
      settings = settings,
      conditionalTasks = { childObjective },
      unmappedRows = { { task = childObjective } },
      discovery = {
        conditionalStops = { childObjective },
        recoveryStops = { childObjective },
        unmappedByQuest = { [123] = true },
        unplannableQuests = { { questID = 123 } },
      },
    } }, false)
    ToDo.RouteSourceCache.pending = {}
    local oldTaskListMode = ToDo._taskListMode
    local oldTaskListSourceTasks = ToDo._taskListSourceTasks
    local oldTaskListSteps = ToDo._taskListSteps
    local oldTaskListEdges = ToDo._taskListEdges
    ToDo._taskListMode = true
    ToDo._taskListSourceTasks = {
      { kind = "availableQuest", questID = 123, routeKey = "list-accept-123" },
      { kind = "objective", questID = 123, routeKey = "list-objective-123",
        requiredStopKeys = { "list-accept-123" } },
      childObjective,
      { kind = "objective", questID = 456, routeKey = "list-objective-456" },
    }
    ToDo._taskListSteps = {
      { kind = "availableQuest", questID = 123, routeKey = "list-accept-123" },
      { kind = "objective", questID = 123, routeKey = "list-objective-123",
        requiredStopKeys = { "list-accept-123" } },
      childObjective,
      { kind = "objective", questID = 456, routeKey = "list-objective-456" },
    }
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
      Harness.assertEqual(1, #ToDo._taskListSourceTasks,
        "blacklisted tasks leave the task-list source snapshot")
      Harness.assertEqual(1, #ToDo._taskListSteps,
        "blacklisted tasks disappear from the displayed task list")
      Harness.assertEqual(456, ToDo._taskListSteps[1].questID)
      Harness.assertEqual(1, #ToDo._taskListEdges,
        "task-list navigation edges are rebuilt after removal")
      local remaining = inputs.Get().tasks
      Harness.assertEqual(1, #remaining,
        "the quest and tasks gated on its pickup leave the plan")
      Harness.assertEqual(456, remaining[1].questID)
      local displayTasks = inputs.Get().taskListSeedTasks
      Harness.assertEqual(1, #displayTasks,
        "blacklisted quests and child-page aliases leave the planner seed")
      Harness.assertEqual(456, displayTasks[1].questID)
      Harness.assertEqual(0, #inputs.Get().optionalTasks)
      local context = inputs.Get().planningContext
      Harness.assertEqual(0, #context.conditionalTasks)
      Harness.assertEqual(0, #context.unmappedRows)
      Harness.assertEqual(0, #context.discovery.recoveryStops)
      Harness.assertNil(context.discovery.unmappedByQuest[123])
      Harness.assertEqual(0, #context.discovery.unplannableQuests)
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
    ToDo._taskListMode = oldTaskListMode
    ToDo._taskListSourceTasks = oldTaskListSourceTasks
    ToDo._taskListSteps = oldTaskListSteps
    ToDo._taskListEdges = oldTaskListEdges
    Harness.assertTrue(ok, tostring(failure))
    inputs.Invalidate("test cleanup")
    ToDo.RouteSourceCache.pending = {}
    ToDo.RouteStaleness.Clear()
  end)

  Harness.test("blacklisting refreshes Task Explorer when planner inputs are unchanged", function()
    loadAddonChunk("RouteActionConfirmation.lua", ToDo)
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({})
    local inputs = ToDo.RoutePlannerInputSnapshot
    local snapshot = {
      tasks = {},
      taskListSeedTasks = {},
      optionalTasks = {},
      planningContext = {},
    }
    inputs.Set(snapshot, false)
    ToDo.RouteSourceCache.pending = {}

    local originalExplorer = ToDo.TaskExplorer
    local originalTaskListMode = ToDo._taskListMode
    local visibleRows = { { questID = 993004 } }
    local refreshedSnapshot, refreshCount
    refreshCount = 0
    ToDo._taskListMode = false
    ToDo.TaskExplorer = {
      UsePlannerInputSnapshot = function(currentSnapshot)
        refreshedSnapshot = currentSnapshot
        refreshCount = refreshCount + 1
        visibleRows = {}
      end,
    }

    local ok, failure = pcall(function()
      local added, reason = ToDo.AvailableQuest.AddBlacklist(993004, "Ignored quest")
      Harness.assertTrue(added, reason)
      Harness.assertEqual(1, refreshCount,
        "blacklisting refreshes cached Explorer rows even when the current snapshot is unchanged")
      Harness.assertEqual(snapshot, refreshedSnapshot)
      Harness.assertEqual(0, #visibleRows,
        "cached Zone Guide rows are replaced from current planner inputs")
      Harness.assertTrue(ToDo.AvailableQuest.IsBlacklisted(993004))
      Harness.assertEqual("Ignored quest", settings.availableQuestBlacklist[993004])
    end)

    ToDo.TaskExplorer = originalExplorer
    ToDo._taskListMode = originalTaskListMode
    if ToDo.AvailableQuest.IsBlacklisted(993004) then
      ToDo.AvailableQuest.RemoveBlacklist(993004)
    end
    inputs.Invalidate("test cleanup")
    ToDo.RouteSourceCache.pending = {}
    ToDo.RouteStaleness.Clear()
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task-list future cache excludes blacklisted quests and stages", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.RouteAnalysis.InitializeSavedVariables({})
    local existingTask = {
      kind = "objective", questID = 900, routeKey = "objective-900",
    }
    planner._taskListMode = true
    planner._taskListSourceTasks = { existingTask }
    planner._taskListSteps = { existingTask }
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { existingTask },
      taskListSeedTasks = { existingTask },
      planningContext = {},
    }, false)
    local snapshot = planner.RoutePlannerInputSnapshot.Get()
    local futureTasks = {
      {
        kind = "availableQuest", questID = 123,
        plannedForAvailableQuestID = 123,
        futureUntilAccepted = true, futureQuestStage = true,
        routeKey = "quest-accept:123",
      },
      {
        kind = "objective", questID = 456,
        plannedForAvailableQuestID = 123,
        futureQuestStage = true,
        routeKey = "quest-objective:456:1",
      },
      {
        kind = "objective", questID = 789,
        parentQuestObjectiveAliases = { { questID = 123, objectiveIndex = 1 } },
        futureQuestStage = true,
        routeKey = "quest-objective:789:1",
      },
      {
        kind = "availableQuest", questID = 456,
        futureUntilAccepted = true, futureQuestStage = true,
        routeKey = "quest-accept:456",
      },
    }
    local cache = {
      snapshot = snapshot,
      sourceTasks = planner._taskListSourceTasks,
      tasks = futureTasks,
      applied = false,
    }
    planner._taskListFutureTasksCache = cache
    local oldSetOrdering = planner.SetTaskListOrdering
    planner.SetTaskListOrdering = function()
      planner._taskListSteps = planner._taskListSourceTasks
      return true
    end

    local ok, failure = pcall(function()
      local added, reason =
        planner.AvailableQuest.AddBlacklist(123, "Ignored quest")
      Harness.assertTrue(added, reason)
      local applied, applyError =
        planner.ApplyCachedTaskListFutureTasks(cache)
      Harness.assertTrue(applied, applyError)
      Harness.assertTrue(cache.applied)
      Harness.assertEqual(1, #cache.tasks,
        "blacklisted pickups, dependent stages, and aliases are discarded")
      Harness.assertEqual("quest-accept:456", cache.tasks[1].routeKey)
      Harness.assertEqual(2, #planner._taskListSourceTasks)
      Harness.assertEqual(900, planner._taskListSourceTasks[1].questID)
      Harness.assertEqual("quest-accept:456",
        planner._taskListSourceTasks[2].routeKey)
      Harness.assertEqual(2, #planner._taskListSteps)
    end)

    planner.SetTaskListOrdering = oldSetOrdering
    Harness.assertTrue(ok, tostring(failure))
    planner.RoutePlannerInputSnapshot.Invalidate("test cleanup")
    planner.RouteSourceCache.pending = {}
    planner.RouteStaleness.Clear()
  end)

  Harness.test("recipe blacklist removes its workflows from task and planner snapshots", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    }))
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    local inputs = planner.RoutePlannerInputSnapshot
    local learn = {
      kind = "recipeLearn", recipeID = 3498, recipeItemID = 12164,
      routeKey = "recipe-learn:3498",
    }
    local acquisition = {
      kind = "recipeAcquisition", recipeID = 3498, recipeItemID = 12164,
      routeKey = "recipe-acquisition:3498",
    }
    local otherRecipe = {
      kind = "recipeLearn", recipeID = 4012, recipeItemID = 9999,
      routeKey = "recipe-learn:4012",
    }
    local unrelated = {
      kind = "objective", questID = 456, routeKey = "quest:456",
    }
    local oldStartEstimate = planner.StartNearestTaskListEstimateRefresh
    local rebuilds = 0
    local oldBuildRoute = planner.RouteAnalysis.BuildRoute
    planner.RouteAnalysis.BuildRoute = function() rebuilds = rebuilds + 1 end
    planner.StartNearestTaskListEstimateRefresh = function() end
    planner._taskListMode = true
    planner._taskListSourceTasks = { learn, acquisition, otherRecipe, unrelated }
    planner._taskListSupplementalTasks = { learn, acquisition, otherRecipe }
    planner._taskListSteps = { learn, acquisition, otherRecipe, unrelated }
    inputs.Set({
      tasks = { learn, acquisition, otherRecipe, unrelated },
      taskListSeedTasks = { learn, acquisition, otherRecipe, unrelated },
      planningContext = { settings = settings },
    }, false)

    local ok, failure = pcall(function()
      local added, reason =
        planner.RecipeBlacklist.AddBlacklist(3498, "Massive Iron Axe")
      Harness.assertTrue(added, reason)
      Harness.assertTrue(planner.RecipeBlacklist.IsBlacklisted(3498))
      Harness.assertEqual("Massive Iron Axe", settings.recipeBlacklist[3498])
      Harness.assertEqual(2, #planner._taskListSourceTasks)
      Harness.assertEqual(1, #planner._taskListSupplementalTasks)
      Harness.assertEqual(2, #planner._taskListSteps)
      Harness.assertEqual(4012, planner._taskListSteps[1].recipeID)
      Harness.assertEqual(456, planner._taskListSteps[2].questID)
      Harness.assertEqual(2, #inputs.Get().tasks)
      Harness.assertEqual(4012, inputs.Get().tasks[1].recipeID)
      Harness.assertEqual(2, #inputs.Get().taskListSeedTasks)
      Harness.assertEqual(0, rebuilds,
        "blacklisting removes recipe work without rebuilding the route")
      Harness.assertTrue(planner.RecipeBlacklist.RemoveBlacklist(3498))
      Harness.assertFalse(planner.RecipeBlacklist.IsBlacklisted(3498))
      Harness.assertNil(settings.recipeBlacklist[3498])
      Harness.assertStringContains(inputs.staleReason, "blacklist",
        "restored recipe work needs planning again")
    end)

    planner.RouteAnalysis.BuildRoute = oldBuildRoute
    planner.StartNearestTaskListEstimateRefresh = oldStartEstimate
    Harness.assertTrue(ok, tostring(failure))
    inputs.Invalidate("test cleanup")
    planner.RouteStaleness.Clear()
  end)

  Harness.test("blacklisted quests stay out of the Zone Guide after reloading data", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    installFakeUI(game)
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    loadAddonChunk("TaskExplorerRecipes.lua", planner)
    loadAddonChunk("TaskExplorerPlannerRows.lua", planner)
    local previousSettings = planner.RouteAnalysis.InitializeSavedVariables()
    planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "nearest",
    })
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldExplorer = planner.TaskExplorer
    local oldBuildNearest = planner.TaskListOrdering.BuildNearestTaskList
    local pickup = {
      kind = "availableQuest", questID = 123, routeKey = "accept-123",
      routeCandidates = { { c = 0, x = 1, y = 0, zone = 201 } },
      questTitle = "Ignored quest",
    }
    local objective = {
      kind = "objective", questID = 123, routeKey = "objective-123",
      points = { { c = 0, x = 2, y = 0, zone = 201 } },
      questTitle = "Ignored quest",
      objectiveText = "Ignored objective",
    }
    local unrelated = {
      kind = "objective", questID = 456, routeKey = "objective-456",
      points = { { c = 0, x = 3, y = 0, zone = 202 } },
      questTitle = "Unrelated quest",
      objectiveText = "Unrelated objective",
    }
    local recipeData = {
      recipes = {},
      knownRecipes = {},
      professions = {},
      items = {},
      vendorPointsByItem = {},
    }
    local function requestZoneGuide(snapshot)
      local rows, failure = planner.TaskExplorerPlannerRows.BuildZonePrepRows(
        snapshot, function(point)
          return "Zone " .. tostring(point.zone)
        end, recipeData)
      if type(rows) ~= "table" then
        error(tostring(failure or "Zone Guide rows are unavailable."), 0)
      end
      return rows
    end
    local function hasQuest(rows, questID)
      for _, row in ipairs(rows) do
        if row.questID == questID then return true end
      end
      return false
    end
    local function copyTasks()
      local result = {}
      for _, task in ipairs({ pickup, objective, unrelated }) do
        local copy = {}
        for key, value in pairs(task) do copy[key] = value end
        result[#result + 1] = copy
      end
      return result
    end
    local captures = 0
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      captures = captures + 1
      -- A stale source can return the quest again; the published Task List must still filter it.
      local snapshot = {
        tasks = copyTasks(),
        taskListSeedTasks = copyTasks(),
        planningContext = {
          settings = planner.RouteAnalysis.GetSettings(),
          goalState = { activeQuests = {} },
        },
      }
      planner.RoutePlannerInputSnapshot.Set(snapshot, false)
      onComplete(snapshot)
      return true, {}
    end
    local zoneGuideRows
    planner.TaskExplorer = {
      UsePlannerInputSnapshot = function(snapshot)
        zoneGuideRows = requestZoneGuide(snapshot)
        return true
      end,
    }
    planner.TaskListOrdering.BuildNearestTaskList = function(tasks)
      return tasks, nil, {}, {}
    end

    local function finishLoading()
      for _ = 1, 20 do
        if not game:RunNextTimer() then break end
      end
    end
    local function assertQuestAbsent(tasks, stage)
      for _, task in ipairs(tasks or {}) do
        Harness.assertFalse(task.questID == 123
          or task.plannedForAvailableQuestID == 123,
          stage .. ": blacklisted quest task was loaded")
      end
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.LoadTaskList())
      finishLoading()
      Harness.assertEqual(1, captures)
      Harness.assertEqual(3, #planner._taskListSourceTasks)
      Harness.assertEqual(123, planner._taskListSourceTasks[1].questID)
      Harness.assertTrue(hasQuest(zoneGuideRows, 123),
        "the initial Zone Guide includes the quest before blacklisting")
      Harness.assertTrue(hasQuest(zoneGuideRows, 456),
        "the initial Zone Guide includes unrelated work")

      local added, reason = planner.AvailableQuest.AddBlacklist(123, "Ignored quest")
      Harness.assertTrue(added, reason)
      assertQuestAbsent(planner._taskListSourceTasks, "after blacklisting")
      assertQuestAbsent(planner._taskListSteps, "after blacklisting")
      Harness.assertFalse(hasQuest(zoneGuideRows, 123),
        "the Zone Guide removes the quest when it is blacklisted")
      Harness.assertTrue(hasQuest(zoneGuideRows, 456),
        "blacklisting leaves unrelated Zone Guide work intact")

      finishLoading()
      Harness.assertTrue(planner.LoadTaskList())
      finishLoading()
      Harness.assertEqual(2, captures)
      assertQuestAbsent(planner._taskListSourceTasks, "after reloading data")
      assertQuestAbsent(planner._taskListSteps, "after reloading data")
      Harness.assertEqual(456, planner._taskListSourceTasks[1].questID)
      Harness.assertFalse(hasQuest(zoneGuideRows, 123),
        "a fresh Zone Guide request after reload excludes the blacklisted quest")
      Harness.assertTrue(hasQuest(zoneGuideRows, 456),
        "a fresh Zone Guide request after reload retains unrelated work")
    end)

    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    planner.TaskExplorer = oldExplorer
    planner.TaskListOrdering.BuildNearestTaskList = oldBuildNearest
    planner.RouteAnalysis.InitializeSavedVariables(previousSettings)
    planner.RoutePlannerInputSnapshot.Invalidate("test cleanup")
    planner.RouteSourceCache.pending = {}
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("quest blacklist removes task-list rows during input capture", function()
    local function verifyCancellation(startWorker)
      local game = fixtures.FakeWoWClient.new()
      installFakeUI(game)
      local planner = loadPlanner(game)
      loadAddonChunk("RouteActionConfirmation.lua", planner)
      planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
      local settings = planner.RouteAnalysis.InitializeSavedVariables({})
      local pickup = { kind = "availableQuest", questID = 123, routeKey = "accept-123" }
      local objective = {
        kind = "objective", questID = 123, routeKey = "objective-123",
        requiredStopKeys = { "accept-123" },
      }
      local unrelated = { kind = "objective", questID = 456, routeKey = "objective-456" }
      planner._taskListMode = true
      planner._taskListSourceTasks = { pickup, objective, unrelated }
      planner._taskListSteps = { pickup, objective, unrelated }
      local workerStarted, resumedWithCancellation = false, nil
      local oldNow = planner.Ports.NowMilliseconds
      local clock = 0
      planner.Ports.NowMilliseconds = function() return clock end
      planner.RoutePlannerInputSnapshot.Set({
        tasks = { pickup, objective, unrelated },
        planningContext = { settings = settings },
      }, false)
      planner.RouteAnalysis.BuildPlannerInputSnapshot = function()
        workerStarted = true
        for _ = 1, 5 do
          clock = clock + 20
          resumedWithCancellation = coroutine.yield("capturing")
          if resumedWithCancellation then return nil, "load cancelled" end
        end
        return planner.RoutePlannerInputSnapshot.Set({ tasks = {} }, false)
      end

      local finished, result, failure
      local started, snapshotJob = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot(nil,
        function(value, reason) finished, result, failure = true, value, reason end)
      Harness.assertTrue(started)
      if startWorker then
        for _ = 1, 20 do
          if workerStarted or not game:RunNextTimer() then break end
        end
        Harness.assertTrue(workerStarted, "the input snapshot worker should have started")
      end

      local added, reason = planner.AvailableQuest.AddBlacklist(123, "Ignored quest")
      Harness.assertTrue(added, reason)
      Harness.assertTrue(snapshotJob.cancelRequested,
        "blacklist changes must cancel the in-progress snapshot")
      Harness.assertEqual(1, #planner._taskListSourceTasks)
      Harness.assertEqual(456, planner._taskListSourceTasks[1].questID)
      Harness.assertEqual(1, #planner._taskListSteps)
      Harness.assertEqual(456, planner._taskListSteps[1].questID)

      for _ = 1, 20 do
        if finished or not game:RunNextTimer() then break end
      end
      Harness.assertTrue(finished)
      if workerStarted then
        Harness.assertTrue(resumedWithCancellation,
          "a resumed snapshot worker must receive the cancellation")
      end
      Harness.assertNil(result)
      Harness.assertEqual("load cancelled", failure)
      planner.Ports.NowMilliseconds = oldNow
    end

    verifyCancellation(false)
    verifyCancellation(true)
  end)

  Harness.test("unplanned acceptance does not collect tasks when Questie becomes ready", function()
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
      Harness.assertFalse(readyHandled,
        "Questie readiness does not collect an unplanned quest during gameplay")
      Harness.assertEqual(0, imports, "gameplay acceptance must not collect quest sources")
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
      mobTargetPoints = { spawn },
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
    Harness.assertTrue(copy[1].mobTargetPoints == route[1].mobTargetPoints)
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
              availableQuestCategories = { pvp = true },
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
    Harness.assertTrue(result.unmapped[1].task.availableQuestCategories.pvp)
    Harness.assertEqual("direct NPC #123: no coordinates", result.unmapped[1].diagnostics.reasons[1])
    Harness.assertEqual("Trainer lookup unavailable", result.unmapped[2].reason)
    Harness.assertEqual("Book-giver status was unavailable One chain starter was unmapped",
      result.warnings.availableQuests)
  end)

  Harness.test("route zone scope filters tasks and trims their locations", function()
    local library = {}
    loadAddonChunk("RouteInputs.lua", library)
    local inZone = { zone = 100, c = 0, x = 1, y = 2 }
    local otherZone = { zone = 200, c = 0, x = 3, y = 4 }
    local multiZoneTask = {
      kind = "objective",
      routeKey = "objective:multi-zone",
      points = { inZone, otherZone },
      routeCandidates = {
        { point = inZone, weight = 1 },
        { point = otherZone, weight = 2 },
      },
      point = otherZone,
      questStartPoints = { otherZone },
    }
    local regionTask = {
      kind = "availableQuest",
      routeKey = "pickup:region",
      locationRegionID = 100,
      points = {},
      routeCandidates = {},
    }
    local otherTask = {
      kind = "turnin",
      routeKey = "turnin:other",
      points = { otherZone },
    }
    local unlocatedTask = {
      kind = "objective",
      routeKey = "objective:unknown",
      points = {},
      routeCandidates = {},
    }
    local filtered, stats = library.RouteInputs.FilterTasksByZone({
      multiZoneTask, regionTask, otherTask, unlocatedTask,
    }, "100")

    Harness.assertEqual(2, #filtered)
    Harness.assertEqual("objective:multi-zone", filtered[1].routeKey)
    Harness.assertEqual(1, #filtered[1].points)
    Harness.assertEqual(inZone, filtered[1].points[1])
    Harness.assertEqual(1, #filtered[1].routeCandidates)
    Harness.assertEqual(inZone, filtered[1].routeCandidates[1].point)
    Harness.assertNil(filtered[1].point)
    Harness.assertEqual(0, #filtered[1].questStartPoints)
    Harness.assertEqual("pickup:region", filtered[2].routeKey)
    Harness.assertEqual(2, stats.excludedTaskCount)
    Harness.assertEqual(1, stats.unlocatedTaskCount)
    Harness.assertEqual(2, #multiZoneTask.points,
      "filtering must not mutate the shared task snapshot")
    Harness.assertEqual(2, #multiZoneTask.routeCandidates)
    Harness.assertEqual(otherZone, multiZoneTask.point)

    local dungeonZones = library.RouteInputs.GetTaskZones({
      dungeonRegion = { regionKey = "dungeon:test", dungeonName = "Test Dungeon" },
    })
    Harness.assertEqual("Test Dungeon", dungeonZones["dungeon:test"])

    local unmapped, unmappedStats = library.RouteInputs.FilterUnmappedRowsByZone({
      { source = "Local", task = { points = { inZone } } },
      { source = "Other", task = { points = { otherZone } } },
      { source = "Unknown", task = unlocatedTask },
      { source = "Source warning", reason = "The source is incomplete." },
    }, "100")
    Harness.assertEqual(3, #unmapped)
    Harness.assertEqual(1, unmappedStats.excludedTaskCount)
    Harness.assertEqual(1, unmappedStats.unlocatedTaskCount)
  end)

  Harness.test("future prerequisite tasks deduplicate stages already present in quest chains", function()
    local library = {}
    loadAddonChunk("RouteInputs.lua", library)
    local taskListTasks = {
      { kind = "availableQuest", questID = 92461, routeKey = "quest-accept:92461" },
      { kind = "objective", questID = 92461,
        routeKey = "quest-objective:92461:goal:1:1" },
      { kind = "turnin", questID = 92461, routeKey = "quest-turnin:92461" },
    }
    local prerequisiteTasks = {
      { kind = "availableQuest", questID = 92461, futureQuestStage = true,
        routeKey = "quest-accept:92461" },
      { kind = "objective", questID = 92461, futureQuestStage = true,
        routeKey = "quest-objective:92461:goal:1:1" },
      { kind = "turnin", questID = 92461, futureQuestStage = true,
        routeKey = "quest-turnin:92461" },
      { kind = "availableQuest", questID = 92462, futureQuestStage = true,
        routeKey = "quest-accept:92462" },
    }

    local added = library.RouteInputs.AppendUniqueTasksByRouteKey(
      taskListTasks, prerequisiteTasks)

    Harness.assertEqual(1, added)
    Harness.assertEqual(4, #taskListTasks)
    Harness.assertEqual(92462, taskListTasks[4].questID,
      "distinct prerequisite tasks are still included")
  end)

  Harness.test("dungeon region metadata survives task filters for turn-ins and pickups", function()
    local library = {}
    for _, file in ipairs({ "QuestObjectiveRules.lua", "QuestStopCollector.lua",
        "RouteInputs.lua", "DungeonTravel.lua" }) do loadAddonChunk(file, library) end
    local turnInRegion = { regionKey = "entry", dungeonName = "Test",
      entrancePoints = { { c = 0, x = 10, y = 0 } } }
    local futureRegion = { regionKey = "future-entry", dungeonName = "Future",
      entrancePoints = { { c = 0, x = 20, y = 0 } } }
    local turnin = { kind = "turnin", questID = 1, dungeonRegion = turnInRegion }
    local pickup = { kind = "availableQuest", questID = 2,
      dungeonRegion = futureRegion }
    local result, reason = library.RouteInputs.Collect({
      { id = "questObjectives", enabled = true,
        collect = function() return { turnin }, 0 end,
        filter = function() return "turnIns" end },
      { id = "availableQuests", enabled = true,
        collect = function() return { pickup }, 0 end },
    }, function(_, _, collect) return collect() end,
      function(id) return id == "turnIns" or id == "availableQuests" end,
      function() return { pickup } end)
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

  Harness.test("available-quest filters retain the pickup's future stages", function()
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
    local futureDungeonEntry = {
      kind = "dungeonEntry", routeKey = "dungeon-entry:1",
    }
    local chainPickup = {
      kind = "availableQuest", questID = 35, futureQuestStage = true,
    }
    local alternativePickup = {
      kind = "availableQuest", questID = 34, routeKey = "quest-accept:34",
      exclusiveAlternative = true, exclusiveWithQuestID = 33,
    }
    local alternativeObjective = {
      kind = "objective", questID = 34, plannedForAvailableQuestID = 34,
      futureQuestStage = true,
    }
    local alternativeTurnIn = {
      kind = "turnin", questID = 34, plannedForAvailableQuestID = 34,
      futureQuestStage = true,
    }
    local enabled = {
      availableQuests = true,
      quests = false,
      turnIns = false,
    }
    local result, reason = library.RouteInputs.Collect({
      {
        id = "availableQuests", enabled = true,
        collect = function()
          return { pickup }, 0, nil, nil, { alternativePickup }
        end,
      },
    }, function(_, _, collect) return collect() end,
    function(id) return enabled[id] == true end,
    function(pickups)
      Harness.assertEqual(2, #pickups, "the chosen and alternate pickups get future stages")
      return {
        pickup, futureObjective, futureTurnIn, futureDungeonEntry, chainPickup,
        alternativePickup, alternativeObjective, alternativeTurnIn,
      }, 0
    end)

    Harness.assertNotNil(result, reason)
    Harness.assertEqual(5, #result.stops)
    Harness.assertEqual(pickup, result.stops[1])
    Harness.assertEqual(futureObjective, result.stops[2])
    Harness.assertEqual(futureTurnIn, result.stops[3])
    Harness.assertEqual(futureDungeonEntry, result.stops[4])
    Harness.assertEqual(chainPickup, result.stops[5])
    Harness.assertEqual(3, #result.alternativeStops)
    Harness.assertEqual(alternativePickup, result.alternativeStops[1])
    Harness.assertEqual(alternativeObjective, result.alternativeStops[2])
    Harness.assertEqual(alternativeTurnIn, result.alternativeStops[3])
    Harness.assertTrue(result.alternativeStops[2].exclusiveAlternative)
    Harness.assertEqual(33, result.alternativeStops[2].exclusiveWithQuestID)

    enabled.availableQuests = false
    local filteredPickups, filteredReason = library.RouteInputs.Collect({
      {
        id = "availableQuests", enabled = true,
        collect = function()
          return { pickup }, 0, nil, nil, { alternativePickup }
        end,
      },
    }, function(_, _, collect) return collect() end,
    function(id) return enabled[id] == true end,
    function(pickups)
      if #pickups == 0 then return {}, 0 end
      return { pickup, futureObjective, futureTurnIn, chainPickup }, 0
    end)
    Harness.assertNotNil(filteredPickups, filteredReason)
    Harness.assertEqual(0, #filteredPickups.stops)
    Harness.assertEqual(0, #filteredPickups.alternativeStops)
  end)

  Harness.test("route inputs ignore non-available source metadata as alternatives", function()
    local library = {}
    for _, file in ipairs({ "QuestObjectiveRules.lua", "QuestStopCollector.lua", "RouteInputs.lua" }) do
      loadAddonChunk(file, library)
    end
    local flightPath = { kind = "inspectFlightPath", flightPathID = 7 }
    local result, reason = library.RouteInputs.Collect({
      {
        id = "flightPaths", enabled = true,
        collect = function() return { flightPath }, 0, nil, {}, true end,
      },
    }, function(_, _, collect) return collect() end,
    function() return true end,
    function() return {}, 0 end)

    Harness.assertNotNil(result, reason)
    Harness.assertEqual(flightPath, result.stops[1])
    Harness.assertEqual(0, #result.alternativeStops)
  end)

  Harness.test("route inputs drop pickups replaced by hand-in-only turn-ins", function()
    local library = {}
    for _, file in ipairs({ "QuestObjectiveRules.lua", "QuestStopCollector.lua", "RouteInputs.lua" }) do
      loadAddonChunk(file, library)
    end
    local requirement = { { objectiveID = 1, itemID = 9001, required = 1 } }
    local handInOnly = { kind = "availableQuest", questID = 33, routeKey = "quest-accept:33",
      handInAtStarter = true }
    local ordinary = { kind = "availableQuest", questID = 44, routeKey = "quest-accept:44" }
    local collect = { kind = "objective", questID = 33, routeKey = "collect:33",
      futureQuestStage = true, preQuestCollectible = true }
    local turnIn = { kind = "turnin", questID = 33, routeKey = "quest-turnin:33",
      futureQuestStage = true, futureUntilAccepted = true,
      requiredStopKeys = { "collect:33", "quest-accept:33" } }
    local result, reason = library.RouteInputs.Collect({
      { id = "availableQuests", enabled = true,
        collect = function() return { handInOnly, ordinary }, 0 end },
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

  Harness.test("craft-only objectives select a forge near the quest hand-in", function()
    local library = {}
    loadAddonChunk("ActionState.lua", library)
    loadAddonChunk("TravelTimeModel.lua", library)
    loadAddonChunk("RouteOptimizer.lua", library)
    local nearPlayer = { c = 0, x = -2, y = 0, targetName = "Forge" }
    local nearHandIn = { c = 0, x = 8, y = 0, targetName = "Forge" }
    local handIn = { c = 0, x = 10, y = 0, targetName = "Quest giver" }
    local objective = {
      kind = "objective",
      routeKey = "crafted-objective",
      heldItemCompletes = true,
      requiresHeldItem = true,
      points = { nearPlayer, nearHandIn },
    }
    local turnIn = {
      kind = "turnin",
      requiredStopKeys = { "crafted-objective" },
      points = { handIn },
    }
    local route, _, _, reason = library.RouteOptimizer.OrderStops(
      { objective, turnIn }, { c = 0, x = 0, y = 0 }, {
        travelTime = function(from, to) return math.abs(from.x - to.x) end,
      })

    Harness.assertNotNil(route, reason)
    Harness.assertEqual(objective, route[1])
    Harness.assertEqual(turnIn, route[2])
    Harness.assertEqual(nearHandIn, route[1].point)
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
      maximumBranchDepth = 11,
      completedGoals = 1,
      goalCount = 2,
      expandedStates = 150,
      rootBranchesCompleted = 3,
      rootBranchCount = 5,
    })
    Harness.assertTrue(progress.goalSearchActive)
    Harness.assertEqual(4, progress.goalSearchDepth)
    Harness.assertEqual(11, progress.goalSearchMaximumDepth)
    Harness.assertEqual(1, progress.goalSearchCompletedGoals)
    Harness.assertEqual(2, progress.goalSearchGoalCount)
    Harness.assertEqual(150, progress.goalSearchExpandedStates)
    Harness.assertEqual(3, progress.goalSearchRootBranchesCompleted)
    Harness.assertEqual(5, progress.goalSearchRootBranchCount)

    progress.ClearGoalSearch()
    Harness.assertFalse(progress.goalSearchActive)
    Harness.assertNil(progress.goalSearchDepth)
    Harness.assertNil(progress.goalSearchMaximumDepth)
    Harness.assertNil(progress.goalSearchExpandedStates)
    Harness.assertNil(progress.goalSearchRootBranchesCompleted)
    Harness.assertNil(progress.goalSearchRootBranchCount)
  end)

  Harness.test("goal search progress keeps the published solution when metrics omit it", function()
    local status = ToDo.RouteProgress.FormatGoalSearchStatus(17, {
      currentBranchDepth = 2,
      currentBranchTaskCount = 5,
      maximumBranchDepth = 9,
      taskSearch = true,
      completedRequiredTaskCount = 260,
      requiredTaskCount = 300,
      memoizedStates = 8,
    }, true, 720)

    Harness.assertEqual(
      "Improving the verified goal route... (17 states explored; required tasks 260/300; branch depth 2; 8 memoized; current best 12.0 min)",
      status)
    local partialStatus = ToDo.RouteProgress.FormatGoalSearchStatus(17, {
      currentBranchDepth = 2,
      currentBranchTaskCount = 5,
      maximumBranchDepth = 9,
      memoizedStates = 8,
    }, true, 720, true)
    Harness.assertEqual(
      "Extending the partial route... (17 states explored; branch depth 2/9 actions; 8 memoized; partial estimate 12.0 min)",
      partialStatus)
  end)

  Harness.test("route task labels separate quest information from task details", function()
    local title, subtitle = ToDo.RouteTaskPresentation.TaskLabels({
      kind = "objective",
      questID = 7042,
      questTitle = "The Lost Supplies",
      questLevel = 12,
      objectiveText = "Collect 6 bundles of supplies",
      progressText = "2/6",
      futureQuestStage = true,
    }, "Object · Northshire Abbey")

    Harness.assertEqual("[12] The Lost Supplies", title)
    Harness.assertEqual(
      "Future: Collect 6 bundles of supplies · 2/6 · Object · Northshire Abbey",
      subtitle)

    local previousBankItemCount = ToDo.BankItemCount
    ToDo.BankItemCount = function() return 13, {} end
    local ok, objectiveTitle, objectiveDetails = pcall(
      ToDo.RouteTaskPresentation.TaskObjectiveLabels, {
        kind = "objective",
        objectiveText = "Ornate Mithril Helm",
        objectiveItemID = 7937,
        progressText = "14/15",
      }, "Object · Anvil")
    ToDo.BankItemCount = previousBankItemCount
    Harness.assertTrue(ok, tostring(objectiveTitle))
    Harness.assertEqual("Ornate Mithril Helm", objectiveTitle)
    Harness.assertEqual("14/15 [13 in bank] · Object · Anvil", objectiveDetails)

    title, subtitle = ToDo.RouteTaskPresentation.TaskLabels({
      kind = "availableQuest",
      questID = 7043,
      questTitle = "A New Beginning",
      questLevel = 1,
    }, "NPC · Northshire")
    Harness.assertEqual("[1] A New Beginning", title)
    Harness.assertEqual("Pick up quest · NPC · Northshire", subtitle)

    title, subtitle = ToDo.RouteTaskPresentation.TaskLabels({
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

  Harness.test("reach-level target follows source filters without changing saved filters", function()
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
      Harness.assertFalse(effective[id], id .. " follows the shared task filter")
      Harness.assertFalse(filters[id], id .. " remains unchanged")
    end
    Harness.assertFalse(effective.includeDungeons)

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

  Harness.test("Bookgiver is a task-list filter, not an explorer source", function()
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({
      goalFilters = {},
    })
    Harness.assertTrue(settings.goalFilters.bookQuests)
    local options = ToDo.GoalFilters.GetExplorerOptions("quests")
    Harness.assertEqual(1, #options)
    Harness.assertEqual("availableQuests", options[1].id)
    local foundBookQuestFilter = false
    for _, option in ipairs(options) do
      if option.id == "bookQuests" then foundBookQuestFilter = true end
    end
    Harness.assertFalse(foundBookQuestFilter)
    Harness.assertTrue(settings.taskListAvailableFilters.bookQuests)
  end)

  Harness.test("recipe goal settings persist selection and early acquisition policy", function()
    local settings, warning = ToDo.RouteSettings.NormalizeInPlace({
      recipeGoalMode = "selected",
      selectedRecipeIDs = { 9001, 9002 },
      allowEarlyRecipeAcquisition = true,
    })
    Harness.assertNil(warning)
    Harness.assertEqual("selected", settings.recipeGoalMode)
    Harness.assertTrue(settings.selectedRecipeIDs[9001])
    Harness.assertTrue(settings.selectedRecipeIDs[9002])
    Harness.assertTrue(settings.allowEarlyRecipeAcquisition)

    local empty, emptyWarning = ToDo.RouteSettings.NormalizeInPlace({})
    Harness.assertNil(emptyWarning)
    Harness.assertEqual("all", empty.recipeGoalMode)
    Harness.assertFalse(empty.allowEarlyRecipeAcquisition)
    Harness.assertEqual(0, next(empty.selectedRecipeIDs) and 1 or 0)

    local invalid, invalidWarning = ToDo.RouteSettings.NormalizeInPlace({
      recipeGoalMode = "other",
      selectedRecipeIDs = { "not-a-recipe-id" },
    })
    Harness.assertEqual("all", invalid.recipeGoalMode)
    Harness.assertStringContains(invalidWarning, "Invalid")
    Harness.assertEqual(0, next(invalid.selectedRecipeIDs) and 1 or 0)
  end)

  Harness.test("available quest type filters are display-only and support overlap", function()
    local migrated = ToDo.RouteSettings.NormalizeInPlace({
      goalFilters = {
        availableQuestNPC = false,
        pvpQuests = false,
      },
    })
    Harness.assertFalse(migrated.taskListAvailableFilters.npc)
    Harness.assertFalse(migrated.taskListAvailableFilters.pvp)
    Harness.assertTrue(migrated.goalFilters.quests)
    Harness.assertTrue(migrated.goalFilters.turnIns)
    Harness.assertTrue(migrated.goalFilters.pvpQuests)
    Harness.assertTrue(migrated.goalFilters.availableQuestNPC)
    Harness.assertTrue(migrated.includeDungeons)
    local settings = ToDo.RouteSettings.NormalizeInPlace({})
    local task = {
      kind = "availableQuest",
      availableQuestCategories = { npc = true, pvp = true },
    }
    Harness.assertTrue(ToDo.RouteSettings.IsAvailableQuestVisible(
      task, settings.taskListAvailableFilters))
    settings.taskListAvailableFilters.npc = false
    Harness.assertTrue(ToDo.RouteSettings.IsAvailableQuestVisible(
      task, settings.taskListAvailableFilters),
      "an enabled overlapping type keeps the quest visible")
    settings.taskListAvailableFilters.pvp = false
    Harness.assertFalse(ToDo.RouteSettings.IsAvailableQuestVisible(
      task, settings.taskListAvailableFilters),
      "a quest hides when none of its enabled types match")
    for _, option in ipairs(ToDo.RouteSettings.TaskListAvailableFilterModes) do
      settings.taskListAvailableFilters[option.id] = false
    end
    Harness.assertFalse(ToDo.RouteSettings.IsAvailableQuestVisible(
      task, settings.taskListAvailableFilters),
      "all available types off hides all available quests")
    Harness.assertTrue(ToDo.RouteSettings.IsAvailableQuestVisible(
      { kind = "objective", questID = 5 }, settings.taskListAvailableFilters),
      "available type filters do not hide active quest objectives")
  end)

  Harness.test("legacy movement setting migrates to travel recalculation", function()
    local migrated = ToDo.RouteSettings.NormalizeInPlace({
      taskListResortAfterMovement = true,
    })
    Harness.assertTrue(migrated.taskListRecalculateTravelAfterMovement)
    Harness.assertNil(migrated.taskListResortAfterMovement)
    Harness.assertFalse(ToDo.RouteSettings.NormalizeInPlace({})
      .taskListRecalculateTravelAfterMovement)
    local explicit = ToDo.RouteSettings.NormalizeInPlace({
      taskListRecalculateTravelAfterMovement = false,
      taskListResortAfterMovement = true,
    })
    Harness.assertFalse(explicit.taskListRecalculateTravelAfterMovement)
    Harness.assertNil(explicit.taskListResortAfterMovement)
  end)

  Harness.test("legacy navigation automation settings are discarded", function()
    local settings = ToDo.RouteSettings.NormalizeInPlace({
      autoTarget = false,
      autoTargetNearby = false,
    })
    Harness.assertNil(settings.autoTarget)
    Harness.assertNil(settings.autoTargetNearby)
  end)

  Harness.test("route item-source choices retain display candidates and fall back to AH", function()
    local migrated = ToDo.RouteSettings.NormalizeInPlace({
      questObjectiveFallback = "farming",
    })
    Harness.assertTrue(migrated.routeQuestItemSources.farming)
    Harness.assertTrue(migrated.taskListItemSourceFilters.farming)
    Harness.assertFalse(migrated.routeQuestItemSources.auctionHouse)
    Harness.assertFalse(migrated.taskListItemSourceFilters.auctionHouse)
    Harness.assertNil(migrated.questObjectiveFallback)
    Harness.assertNil(migrated.questObjectiveSources)

    local migratedSelections = ToDo.RouteSettings.NormalizeInPlace({
      questObjectiveSources = {
        auctionHouse = true, farming = false, crafting = true, vendor = false,
      },
    })
    Harness.assertTrue(migratedSelections.routeQuestItemSources.auctionHouse)
    Harness.assertTrue(migratedSelections.routeQuestItemSources.crafting)
    Harness.assertFalse(migratedSelections.routeQuestItemSources.farming)
    Harness.assertTrue(migratedSelections.taskListItemSourceFilters.auctionHouse)
    Harness.assertTrue(migratedSelections.taskListItemSourceFilters.crafting)

    local separateSelections = ToDo.RouteSettings.NormalizeInPlace({
      routeQuestItemSources = { farming = true },
      taskListItemSourceFilters = { vendor = true },
    })
    Harness.assertTrue(separateSelections.routeQuestItemSources.farming)
    Harness.assertFalse(separateSelections.routeQuestItemSources.vendor)
    Harness.assertTrue(separateSelections.taskListItemSourceFilters.vendor)
    Harness.assertFalse(separateSelections.taskListItemSourceFilters.farming)

    local auction = { c = 0, x = 1, y = 0, itemSourceCategory = "auctionHouse" }
    local mob = { c = 0, x = 2, y = 0, itemSourceCategory = "farming" }
    local vendor = { c = 0, x = 3, y = 0, itemSourceCategory = "vendor" }
    local tasks = {
      {
        kind = "objective", routeKey = "objective", itemSourceItemID = 1,
        routeCandidates = { auction, mob, vendor },
        points = { auction, mob, vendor },
      },
    }

    local filtered = ToDo.RouteSettings.ApplyQuestObjectiveSourceSelection(tasks, {
      auctionHouse = false, farming = true, crafting = false, vendor = false,
    })
    Harness.assertEqual(1, #filtered[1].routeCandidates)
    Harness.assertEqual("farming", filtered[1].routeCandidates[1].itemSourceCategory)
    Harness.assertEqual(3, #filtered[1].itemSourceDisplayCandidates,
      "source display candidates remain complete after planning filters")

    filtered = ToDo.RouteSettings.ApplyQuestObjectiveSourceSelection({
      {
        kind = "objective", routeKey = "objective", itemSourceItemID = 1,
        routeCandidates = { auction, vendor }, points = { auction, vendor },
      },
    }, {
      auctionHouse = false, farming = true, crafting = false, vendor = false,
    })
    Harness.assertEqual("auctionHouse", filtered[1].routeCandidates[1].itemSourceCategory,
      "Auction House is included when selected categories have no candidate")

    filtered = ToDo.RouteSettings.ApplyQuestObjectiveSourceSelection({
      {
        kind = "objective", routeKey = "objective", itemSourceItemID = 1,
        routeCandidates = { auction }, points = { auction },
      },
      {
        kind = "craft", routeKey = "craft:objective",
        craftObjectiveKey = "objective",
      },
    }, {
      auctionHouse = false, farming = false, crafting = true, vendor = false,
    })
    Harness.assertEqual(0, #filtered[1].routeCandidates,
      "a selected craft chain suppresses direct AH fallback")
    Harness.assertTrue(filtered[1].requiresHeldItem)
    Harness.assertTrue(filtered[1].noLocation)
    Harness.assertEqual(2, #filtered)

    filtered = ToDo.RouteSettings.ApplyQuestObjectiveSourceSelection({
      {
        kind = "objective", routeKey = "objective", itemSourceItemID = 1,
        routeCandidates = { auction }, points = { auction },
      },
      {
        kind = "craft", routeKey = "craft:objective",
        craftObjectiveKey = "objective",
      },
    }, {
      auctionHouse = false, farming = false, crafting = false, vendor = false,
    })
    Harness.assertEqual(1, #filtered,
      "unselected crafting steps are not route candidates")
    Harness.assertEqual("auctionHouse", filtered[1].routeCandidates[1].itemSourceCategory,
      "AH remains the final known-location fallback")

    local highKillFarm = {
      c = 0, x = 4, y = 0, itemSourceCategory = "farming",
      dropNPCID = 44, dropRatePercent = 2,
    }
    local lowKillFarm = {
      c = 0, x = 5, y = 0, itemSourceCategory = "farming",
      dropNPCID = 45, dropRatePercent = 2.1,
    }
    filtered = ToDo.RouteSettings.ApplyQuestObjectiveSourceSelection({
      {
        kind = "objective", routeKey = "costly-item", itemSourceItemID = 2,
        objectiveRequired = 1,
        mobXPTargets = {
          { npcID = 44, dropRatePercent = 2 },
          { npcID = 45, dropRatePercent = 2.1 },
        },
        routeCandidates = { highKillFarm, lowKillFarm, vendor },
      },
    }, {
      auctionHouse = true, farming = true, crafting = false, vendor = true,
    }, { maxFarmingExpectedKills = 50 })
    Harness.assertEqual(2, #filtered[1].routeCandidates)
    Harness.assertEqual(lowKillFarm, filtered[1].routeCandidates[1])
    Harness.assertEqual(vendor, filtered[1].routeCandidates[2])

    filtered = ToDo.RouteSettings.ApplyQuestObjectiveSourceSelection({
      {
        kind = "objective", routeKey = "farm-only", itemSourceItemID = 3,
        objectiveRequired = 1,
        mobXPTargets = { { npcID = 44, dropRatePercent = 2 } },
        routeCandidates = { highKillFarm },
      },
    }, {
      auctionHouse = true, farming = true, crafting = false, vendor = true,
    }, { maxFarmingExpectedKills = 50 })
    Harness.assertEqual(1, #filtered[1].routeCandidates,
      "high-kill farming remains when no vendor or auction alternative exists")
  end)

  Harness.test("lowest 40 quest filter keeps every selected quest task", function()
    local tasks = {}
    for questID = 1, 41 do
      tasks[#tasks + 1] = {
        kind = "objective",
        questID = questID,
        questLevel = questID,
        routeKey = "quest:" .. tostring(questID),
      }
    end
    tasks[#tasks + 1] = {
      kind = "availableQuest",
      questID = 1000,
      questLevel = 0,
      routeKey = "quest:future:pickup",
    }
    tasks[#tasks + 1] = {
      kind = "objective",
      plannedForAvailableQuestID = 1000,
      questLevel = 0,
      routeKey = "quest:future:objective",
    }
    tasks[#tasks + 1] = {
      kind = "objective",
      questID = 1001,
      routeKey = "quest:unknown-level",
    }
    local duplicateSelectedQuestTask = {
      kind = "turnin",
      questID = 1,
      questLevel = 1,
      routeKey = "quest:1:turnin",
    }
    local nonQuestTask = { kind = "classSkill", routeKey = "class-skill" }
    tasks[#tasks + 1] = duplicateSelectedQuestTask
    tasks[#tasks + 1] = nonQuestTask

    local filtered, selectedQuestIDs, questCount =
      ToDo.TaskListOrdering.FilterLowestLevelQuestTasks(tasks)
    Harness.assertEqual(43, questCount,
      "available and future task rows belong to their unique quest")
    Harness.assertTrue(selectedQuestIDs[1000])
    Harness.assertTrue(selectedQuestIDs[39])
    Harness.assertFalse(selectedQuestIDs[40] == true)
    Harness.assertFalse(selectedQuestIDs[41] == true)
    Harness.assertFalse(selectedQuestIDs[1001] == true,
      "unknown quest levels sort after known levels")
    Harness.assertEqual(43, #filtered)
    Harness.assertTrue((function()
      for _, task in ipairs(filtered) do
        if task == duplicateSelectedQuestTask then return true end
      end
      return false
    end)(), "all task rows for a selected quest remain")
    Harness.assertEqual(nonQuestTask, filtered[#filtered],
      "non-quest tasks remain visible")
    for _, task in ipairs(filtered) do
      Harness.assertFalse(task.questID == 40 or task.questID == 41
        or task.questID == 1001)
    end

    local levelledTasks = {}
    for questID = 1, 41 do
      levelledTasks[#levelledTasks + 1] = {
        kind = "objective",
        questID = questID,
        questLevel = questID,
      }
    end
    local unmappedQuest = { kind = "objective", questID = 2000, questLevel = 0 }
    local includingUnmapped, expandedQuestCount =
      ToDo.TaskListOrdering.SelectLowestLevelQuestIDs(
        levelledTasks, { unmappedQuest })
    Harness.assertEqual(42, expandedQuestCount)
    Harness.assertTrue(includingUnmapped[2000],
      "unmapped quest rows count toward the 40-quest limit")
    Harness.assertFalse(includingUnmapped[40] == true,
      "a lower-level unmapped quest can replace the highest selected level")
  end)

  Harness.test(
      "task list completion counts unique completed and unfinished quest IDs",
      function()
    local counts = ToDo.TaskListOrdering.QuestCompletionCounts({
      { kind = "objective", questID = 11 },
      { kind = "turnin", questID = 12 },
      { kind = "availableQuest", questID = 12 },
      { kind = "objective", plannedForAvailableQuestID = 13 },
      { kind = "classSkill", spellID = 7 },
    }, {
      [10] = true,
      [11] = true,
      [14] = true,
      [15] = false,
    }, {
      { kind = "objective", questID = 15 },
    })

    Harness.assertEqual(3, counts.completed)
    Harness.assertEqual(6, counts.total)
  end)

  Harness.test(
      "lowest 40 quest filter prioritizes logged quests and applies list filters",
      function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListLowest40Levels = true,
      nearestHideCompleted = true,
      nearestHideFuture = true,
      nearestHideOtherOptions = false,
      taskListThisZoneOnly = true,
      taskListOnlyReadyZones = true,
      taskListAvailableFilters = {
        npc = false,
        mobDrops = false,
        pvp = false,
        bookQuests = false,
        dungeons = false,
        other = false,
      },
      availableQuestBlacklist = { [1] = "Blacklisted quest" },
    })
    planner.RoutePlannerInputSnapshot = {
      Get = function()
        return {
          planningContext = {
            goalState = {
              activeQuests = {
                [1] = { active = true },
                [80] = { active = true },
              },
            },
          },
        }
      end,
    }
    planner.Navigation.TaskListZoneContext = function()
      return { mapID = 300, name = "Current Zone" }
    end
    planner.TaskExplorer = {
      GetReadyZoneIDs = function() return { ready = true } end,
      IsPlannerTaskInReadyZone = function(task, readyZones)
        return task.readyZone == true and readyZones.ready == true
      end,
    }

    local function task(questID, level, pointZone, extra)
      local result = {
        kind = "objective",
        questID = questID,
        questLevel = level,
        point = { c = 0, x = questID, y = 0, zone = pointZone },
      }
      for key, value in pairs(extra or {}) do result[key] = value end
      return result
    end
    local tasks = {
      task(1, 1, "Current Zone"),
      task(2, 2, "Current Zone", { futureUntilAccepted = true }),
      task(3, 3, "Other Zone"),
      {
        kind = "availableQuest",
        questID = 4,
        questLevel = 4,
        availableQuestCategories = { npc = true },
        point = { c = 0, x = 4, y = 0, zone = "Current Zone" },
      },
      task(5, 5, "Current Zone", {
        objectiveSatisfied = true,
        readyZone = true,
      }),
      task(6, 6, "Current Zone", { readyZone = false }),
      {
        kind = "craft",
        questID = 7,
        questLevel = 7,
        routeKey = "craft:7",
      },
      task(80, 80, "Other Zone", { readyZone = false }),
    }
    for questID = 8, 47 do
      tasks[#tasks + 1] = task(
        questID, questID, "Current Zone", { readyZone = true })
    end
    planner._taskListSourceTasks = tasks

    local selectedQuestIDs =
      planner.Navigation.TaskListLowestLevelQuestIDs(settings, true)
    Harness.assertTrue(selectedQuestIDs[80],
      "an active quest stays in the 40 even when its level and zone would exclude it")
    Harness.assertFalse(selectedQuestIDs[1] == true,
      "blacklisted quests do not consume a slot, even when active")
    for _, questID in ipairs({ 2, 3, 4, 5, 6, 7, 47 }) do
      Harness.assertFalse(selectedQuestIDs[questID] == true,
        "quest " .. tostring(questID) .. " is excluded by a list filter or cutoff")
    end
    for questID = 8, 46 do
      Harness.assertTrue(selectedQuestIDs[questID],
        "eligible quests fill the remaining slots by level")
    end
    local selectedCount = 0
    for _ in pairs(selectedQuestIDs) do selectedCount = selectedCount + 1 end
    Harness.assertEqual(40, selectedCount)
  end)

  Harness.test("baked task orders import safely and only show matching live tasks", function()
    local settings = ToDo.RouteSettings
    local encoded, encodeError = settings.EncodeTaskOrderProfile({
      id = "human-starter",
      name = "Human starter",
      routeKeys = { "task:second", "task:first", "task:complete" },
    })
    Harness.assertEqual("string", type(encoded), encodeError)
    local profiles, profile = settings.ImportTaskOrderProfile(nil, encoded)
    Harness.assertEqual("human-starter", profile.id)
    Harness.assertEqual(3, #profile.routeKeys)
    local crlfProfile, crlfError = settings.ParseTaskOrderProfile(
      encoded:gsub("\n", "\r\n"))
    Harness.assertEqual("human-starter", crlfProfile and crlfProfile.id, crlfError)
    Harness.assertNil(settings.ParseTaskOrderProfile(
      encoded:gsub("task:complete", "task:truncated", 1)))

    local otherEncoded = settings.EncodeTaskOrderProfile({
      id = "another-plan",
      name = "Another plan",
      routeKeys = { "other:task" },
    })
    profiles = settings.ImportTaskOrderProfile(profiles, otherEncoded)
    Harness.assertTrue(settings.GetTaskOrderProfile(
      profiles, "baked:another-plan") ~= nil)
    local replacedProfiles, _, replaced =
      settings.ImportTaskOrderProfile(profiles, encoded)
    Harness.assertTrue(replaced)
    Harness.assertEqual(
      #settings.TaskListOrderingModes + 2,
      #settings.GetTaskListOrderingModes(replacedProfiles))

    local ordered, orderError = ToDo.TaskListOrdering.BuildNearestTaskList({
      { routeKey = "task:first" },
      { routeKey = "not-in-plan" },
      {
        routeKey = "task:complete",
        objectiveCurrent = 1,
        objectiveRequired = 1,
      },
      { routeKey = "task:second" },
    }, nil, nil, "baked:human-starter", nil, {
      hideCompleted = true,
      taskOrderKeys = profile.routeKeys,
    })
    Harness.assertTrue(type(ordered) == "table", orderError)
    Harness.assertEqual(2, #ordered)
    Harness.assertEqual("task:second", ordered[1].routeKey)
    Harness.assertEqual("task:first", ordered[2].routeKey)
    Harness.assertNil(settings.ParseTaskOrderProfile(
      "TDT-ORDER-V1\ninvalid id\nBad\nroute:key"))
  end)

  Harness.test("Zone plan sorting ranks live actions and keeps unmatched tasks", function()
    local settings = ToDo.RouteSettings
    Harness.assertEqual("zonePlan",
      settings.NormalizeTaskListOrdering("zonePlan"))
    local tasks = {
      {
        routeKey = "quest-objective:10:goal:1:1",
        questID = 10,
        kind = "objective",
        objectiveRouteIdentity = "goal:1",
        questObjectiveIndex = 5,
      },
      {
        routeKey = "quest-objective:10:goal:2:1",
        questID = 10,
        kind = "objective",
        objectiveRouteIdentity = "goal:2",
        requiredStopKeys = { "quest-objective:10:goal:1:1" },
      },
      {
        routeKey = "quest-objective:20:objective:7:1",
        questID = 20,
        kind = "objective",
        questObjectiveIndex = 7,
      },
      { routeKey = "unmatched-live-task", kind = "availableQuest" },
      {
        routeKey = "quest-objective:30:goal:1:1",
        questID = 30,
        kind = "objective",
        objectiveCurrent = 1,
        objectiveRequired = 1,
      },
    }
    local ordered, orderError = ToDo.TaskListOrdering.BuildNearestTaskList(
      tasks, nil, nil, "zonePlan", nil, {
        zonePlanActions = {
          ["quest-objective:10:goal:1"] = 3,
          ["quest-objective:10:goal:2"] = 1,
          ["quest-objective:10:objective:5"] = 3,
          ["quest-objective:20:objective:7"] = 2,
          ["quest-objective:30:goal:1"] = 0,
        },
      })
    Harness.assertTrue(type(ordered) == "table", orderError)
    Harness.assertEqual(
      "quest-objective:20:objective:7:1,"
        .. "quest-objective:10:goal:1:1,"
        .. "quest-objective:10:goal:2:1,unmatched-live-task",
      (function()
        local keys = {}
        for _, task in ipairs(ordered) do keys[#keys + 1] = task.routeKey end
        return table.concat(keys, ",")
      end)())
    Harness.assertEqual(2, ordered[1]._taskListZonePlanRank)
    Harness.assertEqual(3, ordered[2]._taskListZonePlanRank)
    Harness.assertEqual(1, ordered[3]._taskListZonePlanRank)
    Harness.assertNil(ordered[4]._taskListZonePlanRank)
  end)

  Harness.test("Zone plan ranks 4135 turn-in before active 7733 objective", function()
    local ranks = {
      ["quest-turnin:4135"] = 257,
      ["quest-objective:7733:goal:1"] = 263,
    }
    local tasks = {
      {
        routeKey = "quest-objective:7733:goal:1:1",
        questID = 7733,
        kind = "objective",
        objectiveRouteIdentity = "goal:1",
        point = { zone = 1444 },
      },
      {
        routeKey = "quest-turnin:4135",
        questID = 4135,
        kind = "turnin",
        point = { zone = 1444 },
      },
    }
    local ordered, orderError = ToDo.TaskListOrdering.BuildNearestTaskList(
      tasks, nil, nil, "zonePlan", nil, {
        zonePlanActions = ranks,
        zonePlanActionsByArea = { ["map:1444"] = ranks },
        currentZonePlanAreaKey = "map:1444",
      })
    Harness.assertTrue(type(ordered) == "table", tostring(orderError))
    Harness.assertEqual("quest-turnin:4135", ordered[1].routeKey)
    Harness.assertEqual(257, ordered[1]._taskListZonePlanRank)
    Harness.assertEqual("quest-objective:7733:goal:1:1", ordered[2].routeKey)
    Harness.assertEqual(263, ordered[2]._taskListZonePlanRank)

    local committed, commitError =
      ToDo.TaskListOrdering.CommitTaskListOrder(ordered, tasks)
    Harness.assertTrue(type(committed) == "table", tostring(commitError))
    Harness.assertEqual(257, committed[1]._taskListZonePlanRank)
    Harness.assertEqual(263, committed[2]._taskListZonePlanRank)
  end)

  Harness.test("Zone plan commit discards invalid task ranks", function()
    local sourceTasks = {
      { routeKey = "infinite-rank" },
      { routeKey = "oversized-rank" },
    }
    local projections = {
      {
        routeKey = sourceTasks[1].routeKey,
        _taskListSourceTask = sourceTasks[1],
        _taskListSourceIndex = 1,
        _taskListZonePlanRank = math.huge,
      },
      {
        routeKey = sourceTasks[2].routeKey,
        _taskListSourceTask = sourceTasks[2],
        _taskListSourceIndex = 2,
        _taskListZonePlanRank = 2147483648,
      },
    }
    local committed, commitError =
      ToDo.TaskListOrdering.CommitTaskListOrder(projections, sourceTasks)
    Harness.assertTrue(type(committed) == "table", tostring(commitError))
    Harness.assertNil(committed[1]._taskListZonePlanRank)
    Harness.assertNil(committed[2]._taskListZonePlanRank)
  end)

  Harness.test("Zone plan sorting resolves candidate points for navigation", function()
    local candidateTask = {
      routeKey = "quest-accept:1001",
      questID = 1001,
      kind = "availableQuest",
      points = { { c = 1, x = 11, y = 22, zone = 1444 } },
    }
    local explicitPointTask = {
      routeKey = "quest-accept:1002",
      questID = 1002,
      kind = "availableQuest",
      point = { c = 1, x = 33, y = 44, zone = 1444 },
      points = { { c = 1, x = 99, y = 99, zone = 1444 } },
    }
    local ranks = {
      ["quest-accept:1001"] = 1,
      ["quest-accept:1002"] = 2,
    }
    local ordered, orderError = ToDo.TaskListOrdering.BuildNearestTaskList(
      { explicitPointTask, candidateTask }, { c = 1, x = 0, y = 0 },
      function(_, point) return point.x == 99 and 1 or 10 end,
      "zonePlan", nil, {
        zonePlanActions = ranks,
        currentZonePlanAreaKey = "map:1444",
      })
    Harness.assertTrue(type(ordered) == "table", tostring(orderError))
    Harness.assertEqual("quest-accept:1001", ordered[1].routeKey)
    Harness.assertEqual(1, ordered[1]._taskListZonePlanRank)
    Harness.assertEqual(1, ordered[1].point.c)
    Harness.assertEqual(11, ordered[1].point.x)
    Harness.assertEqual(22, ordered[1].point.y)
    Harness.assertEqual(33, ordered[2].point.x)

    local committed, commitError =
      ToDo.TaskListOrdering.CommitTaskListOrder(
        ordered, { explicitPointTask, candidateTask })
    Harness.assertTrue(type(committed) == "table", tostring(commitError))
    local point = ToDo.TaskListEstimates.Get(committed[1], "point")
    Harness.assertEqual(11, point.x)
    Harness.assertEqual(22, point.y)
  end)

  Harness.test("Zone plan sorting orders other areas by median level", function()
    local tasks = {
      { routeKey = "area-one-late", kind = "availableQuest",
        point = { zone = 101 } },
      {
        routeKey = "dungeon-late",
        kind = "availableQuest",
        dungeonRegion = { dungeonName = "The Test Dungeon" },
      },
      {
        routeKey = "quest-objective:2020:goal:2:1",
        questID = 2020,
        kind = "objective",
        objectiveRouteIdentity = "goal:2",
        questObjectiveIndex = 2,
        point = { zone = 202 },
      },
      { routeKey = "area-one-early", kind = "availableQuest",
        point = { zone = 101 } },
      { routeKey = "area-three-late", kind = "availableQuest",
        point = { zone = 303 } },
      {
        routeKey = "dungeon-early",
        kind = "availableQuest",
        dungeonRegion = { dungeonName = "The Test Dungeon" },
      },
      { routeKey = "area-four", kind = "availableQuest",
        point = { zone = 404 } },
      {
        routeKey = "quest-objective:2020:goal:1:1",
        questID = 2020,
        kind = "objective",
        objectiveRouteIdentity = "goal:1",
        questObjectiveIndex = 1,
        point = { zone = 202 },
      },
      { routeKey = "area-three-early", kind = "availableQuest",
        point = { zone = 303 } },
      { routeKey = "area-two-unmatched", kind = "availableQuest",
        point = { zone = 202 } },
    }
    local previousZoneQuestLevelData = ToDo.ZoneQuestLevelData
    ToDo.ZoneQuestLevelData = {
      zones = {
        [101] = { medianLevel = 60 },
        [202] = { medianLevel = 40 },
        [303] = { medianLevel = 20 },
        [404] = { medianLevel = 40 },
      },
    }
    local ok, ordered, orderError = pcall(function()
      return ToDo.TaskListOrdering.BuildNearestTaskList(
        tasks, nil, nil, "zonePlan", nil, {
        zonePlanActions = {
          ["area-one-early"] = 1,
          ["area-one-late"] = 2,
        },
        zonePlanActionsByArea = {
          ["map:101"] = {
            ["area-one-early"] = 1,
            ["area-one-late"] = 2,
          },
          ["map:202"] = {
            ["quest-objective:2020:goal:1"] = 1,
            ["quest-objective:2020:goal:2"] = 2,
          },
          ["map:303"] = {
            ["area-three-early"] = 1,
            ["area-three-late"] = 2,
          },
          ["map:404"] = {
            ["area-four"] = 1,
          },
          ["dungeon:the test dungeon"] = {
            ["dungeon-early"] = 1,
            ["dungeon-late"] = 2,
          },
        },
        currentZonePlanAreaKey = "map:101",
      })
    end)
    ToDo.ZoneQuestLevelData = previousZoneQuestLevelData
    Harness.assertTrue(ok, ordered)
    Harness.assertTrue(type(ordered) == "table", orderError)
    local keys = {}
    for _, task in ipairs(ordered) do keys[#keys + 1] = task.routeKey end
    Harness.assertEqual(
      "area-one-early,area-one-late,area-three-early,area-three-late,"
        .. "quest-objective:2020:goal:1:1,"
        .. "quest-objective:2020:goal:2:1,"
        .. "area-two-unmatched,area-four,dungeon-early,dungeon-late",
      table.concat(keys, ","))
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
          applyQuestFiltersToQuestLog = true,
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
    Harness.assertTrue(settings.constraints.applyQuestFiltersToQuestLog)
    Harness.assertTrue(settings.goalFilters.availableQuests)
    Harness.assertTrue(settings.goalFilters.availableQuestNPC)
    Harness.assertFalse(settings.taskListAvailableFilters.npc)
    Harness.assertNil(settings.goalPlan)
    Harness.assertNil(settings.taskFilters)
    local blank = library.RouteSettings.NormalizeInPlace({})
    Harness.assertTrue(blank.goalFilters.availableQuestNPC)
    Harness.assertTrue(blank.nearestHideCompleted)
    Harness.assertTrue(blank.nearestHideFuture)
    Harness.assertTrue(blank.nearestHideOtherOptions)
    Harness.assertFalse(blank.taskListThisZoneOnly)
    Harness.assertFalse(blank.taskListOnlyReadyZones)
    Harness.assertFalse(blank.taskListLowest40Levels)
    Harness.assertTrue(library.RouteSettings.NormalizeInPlace({
      taskListLowest40Levels = true,
    }).taskListLowest40Levels)
    Harness.assertFalse(library.RouteSettings.NormalizeInPlace({
      taskListLowest40Levels = "enabled",
    }).taskListLowest40Levels)
    Harness.assertFalse(blank.constraints.applyQuestFiltersToQuestLog)
    Harness.assertTrue(blank.questPickupLevelGates)
    Harness.assertEqual(2, blank.questPickupWindowLevels)
    Harness.assertFalse(library.RouteSettings.NormalizeInPlace({
      questPickupLevelGates = false,
    }).questPickupLevelGates)
    Harness.assertEqual(4, library.RouteSettings.NormalizeInPlace({
      questPickupWindowLevels = 4,
    }).questPickupWindowLevels)
    Harness.assertNil(library.RouteSettings.NormalizeInPlace({
      nearTermFocusHours = 4,
    }).nearTermFocusHours, "legacy near-term focus settings are discarded")
    Harness.assertEqual(2, library.RouteSettings.NormalizeInPlace({
      questPickupWindowLevels = 99,
    }).questPickupWindowLevels)
    local visibleNearest = library.RouteSettings.NormalizeInPlace({
      nearestHideCompleted = false,
      nearestHideFuture = false,
      nearestHideOtherOptions = false,
    })
    Harness.assertFalse(visibleNearest.nearestHideCompleted)
    Harness.assertFalse(visibleNearest.nearestHideFuture)
    Harness.assertFalse(visibleNearest.nearestHideOtherOptions)
    Harness.assertTrue(blank.taskListEstimateActivityTime)
    Harness.assertEqual(0,
      library.RouteSettings.NormalizeGoalSearchMinutes(10))
    Harness.assertEqual(0,
      library.RouteSettings.NormalizeGoalSearchMinutes(3))
    Harness.assertEqual(0,
      library.RouteSettings.NormalizeGoalSearchMinutes(0))
    Harness.assertEqual(60,
      library.RouteSettings.NormalizeMinimumImprovementSeconds(600))
    Harness.assertFalse(library.RouteSettings.NormalizeInPlace({
      taskListEstimateActivityTime = false,
    }).taskListEstimateActivityTime)
    Harness.assertNil(blank.constraints.questLevelGap)
    Harness.assertNil(blank.constraints.eliteQuestLevelLead)
    Harness.assertTrue(settings.goalFilters.availableQuestNPC)
    Harness.assertFalse(settings.taskListAvailableFilters.npc)
  end)

  Harness.test("route search settings persist and remain independent of task inputs", function()
    local previous = player.FlowUpPlannerDB
    local saved = ToDo.RouteAnalysis.InitializeSavedVariables({})
    Harness.assertTrue(ToDo.RouteAnalysis.GetTargetGoalOptions().autoOptimize)
    Harness.assertEqual("all", ToDo.RouteSettings.NormalizeRouteZoneScope(nil))
    Harness.assertEqual("all", ToDo.RouteSettings.NormalizeRouteZoneScope(false))
    Harness.assertEqual("1429", ToDo.RouteSettings.NormalizeRouteZoneScope(1429))
    Harness.assertFalse(
      ToDo.RouteAnalysis.GetTargetGoalOptions().constraints.applyQuestFiltersToQuestLog)
    Harness.assertEqual("depthFirst",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchAlgorithm)
    Harness.assertEqual("nearest",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchOrder)
    Harness.assertEqual("all",
      ToDo.RouteAnalysis.GetTargetGoalOptions().routeZoneScope)
    Harness.assertTrue(
      ToDo.RouteAnalysis.GetTargetGoalOptions().questPickupLevelGates)
    Harness.assertEqual(2,
      ToDo.RouteAnalysis.GetTargetGoalOptions().questPickupWindowLevels)
    Harness.assertFalse(ToDo.RouteAnalysis.GetTargetGoalOptions().seedWithGreedy)
    Harness.assertEqual(0,
      ToDo.RouteAnalysis.GetTargetGoalOptions().readyQuestDelayPenaltyWeight)
    local autoOptimize, autoOptimizeError = ToDo.RouteAnalysis.SetAutoOptimize(false)
    Harness.assertNil(autoOptimize)
    Harness.assertStringContains(autoOptimizeError, "always optimize until stopped")
    Harness.assertTrue(saved.autoOptimize)
    Harness.assertTrue(ToDo.RouteAnalysis.SetSearchAlgorithm("dijkstra"))
    Harness.assertTrue(ToDo.RouteAnalysis.SetSearchOrder("input"))
    Harness.assertTrue(ToDo.RouteAnalysis.SetRouteZoneScope(1429))
    Harness.assertEqual("1429", saved.routeZoneScope)
    Harness.assertTrue(ToDo.RouteAnalysis.SetQuestPickupLevelGates(false))
    Harness.assertFalse(saved.questPickupLevelGates)
    Harness.assertTrue(ToDo.RouteAnalysis.SetQuestPickupLevelGates(true))
    Harness.assertTrue(saved.questPickupLevelGates)
    Harness.assertTrue(ToDo.RouteAnalysis.SetQuestPickupWindowLevels(3))
    Harness.assertEqual(3, saved.questPickupWindowLevels)
    local invalidWindow, invalidWindowError =
      ToDo.RouteAnalysis.SetQuestPickupWindowLevels(0)
    Harness.assertNil(invalidWindow)
    Harness.assertStringContains(invalidWindowError, "whole number from 1 to 10")
    Harness.assertTrue(ToDo.RouteAnalysis.SetSeedWithGreedy(true))
    Harness.assertTrue(ToDo.RouteAnalysis.SetReadyQuestDelayPenalty(0.25))
    Harness.assertTrue(ToDo.RouteAnalysis.SetMinimumImprovement(60))
    Harness.assertTrue(ToDo.RouteAnalysis.SetGoalSearchMinutes(5))
    Harness.assertEqual("dijkstra", saved.searchAlgorithm)
    Harness.assertEqual("input", saved.searchOrder)
    Harness.assertTrue(saved.seedWithGreedy)
    Harness.assertEqual(0.25, saved.readyQuestDelayPenaltyWeight)
    Harness.assertEqual(60, saved.minimumImprovementSeconds)
    Harness.assertEqual(0, saved.goalSearchMinutes)
    local comparableSettings =
      ToDo.RoutePlannerInputSnapshot.ComparableSettingsSnapshot(saved)
    Harness.assertNil(comparableSettings.routeZoneScope)
    saved.taskListOrderingWorkBudgetMS = 8
    saved.taskListOrderingTimerDelayMS = 125
    Harness.assertTrue(ToDo.RoutePlannerInputSnapshot.MatchesSettings(
      { settings = comparableSettings }, saved),
      "work-slice budget and delay do not invalidate prepared planner inputs")
    saved.routeZoneScope = "1430"
    Harness.assertTrue(ToDo.RoutePlannerInputSnapshot.MatchesSettings(
      { settings = comparableSettings }, saved),
      "route zone scope does not invalidate prepared planner inputs")
    saved.planTarget = { mode = "reachLevel", level = 50 }
    Harness.assertTrue(ToDo.RoutePlannerInputSnapshot.MatchesSettings(
      { settings = comparableSettings }, saved),
      "changing the route goal does not invalidate loaded task inputs")
    Harness.assertNil(comparableSettings.planTarget)
    saved.searchAlgorithm = "aStar"
    saved.searchOrder = "nearest"
    saved.questPickupLevelGates = false
    saved.questPickupWindowLevels = 4
    saved.seedWithGreedy = false
    saved.readyQuestDelayPenaltyWeight = 0
    saved.minimumImprovementSeconds = 60
    local comparableAfterSearchChange =
      ToDo.RoutePlannerInputSnapshot.ComparableSettingsSnapshot(saved)
    for _, field in ipairs({
        "searchAlgorithm", "searchOrder", "seedWithGreedy",
        "questPickupLevelGates",
        "questPickupWindowLevels",
        "readyQuestDelayPenaltyWeight", "minimumImprovementSeconds",
        "goalSearchMinutes", "mobDifficulty",
      }) do
      Harness.assertNil(comparableSettings[field])
      Harness.assertNil(comparableAfterSearchChange[field],
        field .. " must not invalidate prepared task sources")
    end
    Harness.assertTrue(ToDo.RouteAnalysis.SetApplyQuestFiltersToQuestLog(true))
    Harness.assertTrue(saved.constraints.applyQuestFiltersToQuestLog)
    ToDo.RouteAnalysis.InitializeSavedVariables(saved)
    Harness.assertTrue(ToDo.RouteAnalysis.GetTargetGoalOptions().autoOptimize)
    Harness.assertTrue(
      ToDo.RouteAnalysis.GetTargetGoalOptions().constraints.applyQuestFiltersToQuestLog)
    Harness.assertEqual("aStar",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchAlgorithm)
    Harness.assertEqual("nearest",
      ToDo.RouteAnalysis.GetTargetGoalOptions().searchOrder)
    Harness.assertEqual("1430",
      ToDo.RouteAnalysis.GetTargetGoalOptions().routeZoneScope)
    Harness.assertFalse(
      ToDo.RouteAnalysis.GetTargetGoalOptions().questPickupLevelGates)
    Harness.assertEqual(4,
      ToDo.RouteAnalysis.GetTargetGoalOptions().questPickupWindowLevels)
    Harness.assertFalse(ToDo.RouteAnalysis.GetTargetGoalOptions().seedWithGreedy)
    Harness.assertEqual(0,
      ToDo.RouteAnalysis.GetTargetGoalOptions().readyQuestDelayPenaltyWeight)
    Harness.assertEqual(60,
      ToDo.RouteAnalysis.GetTargetGoalOptions().minimumImprovementSeconds)
    Harness.assertEqual(0,
      ToDo.RouteAnalysis.GetTargetGoalOptions().goalSearchMinutes)
    Harness.assertTrue(ToDo.RouteAnalysis.SetApplyQuestFiltersToQuestLog(false))
    Harness.assertFalse(saved.constraints.applyQuestFiltersToQuestLog)
    Harness.assertFalse(ToDo.RouteAnalysis.SetAutoOptimize(true))
    Harness.assertTrue(saved.autoOptimize)
    local migrated = ToDo.RouteSettings.NormalizeInPlace({ searchAlgorithm = "greedy" })
    Harness.assertTrue(migrated.autoOptimize)
    Harness.assertEqual("depthFirst", migrated.searchAlgorithm)
    ToDo.RouteAnalysis.InitializeSavedVariables(previous or {})
  end)

  Harness.test("display task list orders each task by its nearest location", function()
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
  end)

  Harness.test("Task List by-level ordering uses current travel time for ties", function()
    local tasks = {
      {
        routeKey = "level-10",
        kind = "objective",
        questLevel = 10,
        objectiveCurrentKnown = false,
        points = { { c = 0, x = 1, y = 0 } },
      },
      {
        routeKey = "level-2-first",
        kind = "objective",
        questLevel = 2,
        objectiveCurrentKnown = false,
        points = { { c = 0, x = 30, y = 0 } },
      },
      {
        routeKey = "level-2-second",
        kind = "objective",
        questLevel = 2,
        objectiveCurrentKnown = false,
        points = { { c = 0, x = 20, y = 0 } },
      },
      {
        routeKey = "dynamic-level",
        kind = "objective",
        questLevel = -1,
        objectiveCurrentKnown = false,
      },
      {
        routeKey = "unknown-level",
        kind = "objective",
        objectiveCurrentKnown = false,
      },
    }
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList(
      tasks, { c = 0, x = 0, y = 0 }, function(_, point) return point.x end,
      "level", nil, { includeActivityTime = false })
    local routeKeys = {}
    for _, task in ipairs(ordered) do
      routeKeys[#routeKeys + 1] = task.routeKey
    end
    Harness.assertEqual("level", ToDo.RouteSettings.NormalizeTaskListOrdering("level"))
    Harness.assertEqual(
      "level-2-second,level-2-first,level-10,dynamic-level,unknown-level",
      table.concat(routeKeys, ","))
    Harness.assertEqual(20, ordered[1].point.x,
      "same-level tasks use the current travel estimate as a tie-breaker")
  end)

  Harness.test("nearest task ordering scores representative points", function()
    local representative = { c = 0, x = 10, y = 0 }
    local rawCandidate = { c = 0, x = 90, y = 0 }
    local task = {
      routeKey = "candidate-set",
      kind = "objective",
      points = { representative },
      routeCandidates = { rawCandidate },
    }
    local origin = { c = 0, x = 0, y = 0 }
    local nearest = ToDo.TaskListOrdering.BuildNearestTaskList(
      { task }, origin, function(_, point) return point.x end, "nearest")
    Harness.assertEqual(representative, nearest[1].point)

    local byCompletionTime = ToDo.TaskListOrdering.BuildNearestTaskList(
      { task }, origin, function(_, point) return point.x end, "time")
    Harness.assertEqual(rawCandidate, byCompletionTime[1].point,
      "completion-time ordering should retain its full candidate set")
  end)

  Harness.test("nearest item ordering chooses fastest completion over nearest source", function()
    local task = {
      kind = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 1,
      itemSourceItemID = 2589,
      mobXPTargets = { { npcID = 7, dropRatePercent = 5 } },
      routeCandidates = {
        { c = 0, x = 1, y = 0, itemSourceCategory = "farming",
          dropNPCID = 7, targetName = "Low-drop enemy" },
        { c = 0, x = 100, y = 0, itemSourceCategory = "vendor",
          targetName = "Vendor" },
      },
    }
    local origin = { c = 0, x = 0, y = 0 }
    local function travel(from, point) return math.abs(point.x - from.x) end
    local plan = ToDo.RouteOrdering.EstimateItemCompletionPlan(
      task, origin, travel, 10)
    Harness.assertEqual("vendor", plan.category)
    Harness.assertEqual("Vendor", plan.point.targetName)
    Harness.assertEqual(100, plan.totalSeconds)

    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList(
      { task }, origin, travel, "nearest", nil,
      { playerLevel = 10, includeActivityTime = true })
    Harness.assertEqual("Vendor", ordered[1].point.targetName)
    Harness.assertEqual(100, ordered[1].estimatedTotalSeconds)
    local nearest = ToDo.TaskListOrdering.BuildNearestTaskList(
      { task }, origin, travel, "travel", nil,
      { playerLevel = 10, includeActivityTime = true })
    Harness.assertEqual("Low-drop enemy", nearest[1].point.targetName,
      "Nearest ignores activity and chooses the shortest travel source")
    Harness.assertEqual(1, nearest[1].estimatedTotalSeconds)
    local travelOnly = ToDo.RouteOrdering.EstimateItemCompletionPlan(
      task, origin, travel, 10, nil, false)
    Harness.assertEqual("farming", travelOnly.category,
      "the existing activity toggle restores travel-only source ranking")
  end)

  Harness.test("unknown task locations do not get self-work zero-distance ordering", function()
    local origin = { c = 0, x = 0, y = 0 }
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
      { routeKey = "unknown", noLocation = false },
      { routeKey = "nearby", point = { c = 0, x = 5, y = 0 } },
    }, origin, function(from, point) return math.abs(point.x - from.x) end, "travel")

    Harness.assertEqual("nearby", ordered[1].routeKey)
    Harness.assertEqual("unknown", ordered[2].routeKey)
  end)

  Harness.test("fastest objective ordering compares travel plus task work", function()
    local origin = { c = 0, x = 0, y = 0 }
    local tasks = {
      {
        routeKey = "near-long",
        kind = "objective",
        point = { c = 0, x = 1, y = 0 },
        estimatedTaskSeconds = 500,
      },
      {
        routeKey = "far-quick",
        kind = "objective",
        point = { c = 0, x = 100, y = 0 },
        estimatedTaskSeconds = 0,
      },
    }
    local previousProjection = ToDo.QuestXPProjection
    ToDo.QuestXPProjection = nil
    local ok, fastest, nearest = pcall(function()
      return
        ToDo.TaskListOrdering.BuildNearestTaskList(
          tasks, origin, function(from, point) return math.abs(point.x - from.x) end,
          "nearest", nil, { includeActivityTime = true }),
        ToDo.TaskListOrdering.BuildNearestTaskList(
          tasks, origin, function(from, point) return math.abs(point.x - from.x) end,
          "travel", nil, { includeActivityTime = true })
    end)
    ToDo.QuestXPProjection = previousProjection
    Harness.assertTrue(ok, tostring(fastest))
    Harness.assertEqual("far-quick", fastest[1].routeKey)
    Harness.assertEqual("near-long", nearest[1].routeKey)
  end)

  Harness.test("nearest item estimate indexes drop rates once for many sources", function()
    local targets = {}
    for npcID = 1, 254 do
      targets[#targets + 1] = { npcID = npcID, dropRatePercent = 10 }
    end
    targets[#targets + 1] = { npcID = 999, dropRatePercent = 0 }
    targets[#targets + 1] = { npcID = 999, dropRatePercent = 25 }
    local points = {}
    for index = 1, 64 do
      points[index] = {
        c = 0,
        x = index,
        y = 0,
        itemSourceCategory = "farming",
        dropNPCID = 999,
      }
    end
    local task = {
      kind = "objective",
      itemSourceItemID = 7936,
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 1,
      mobXPTargets = targets,
    }
    local indexedTargets, repeatedTargetScans = 0, 0
    local plan, keepGoing = ToDo.RouteOrdering.EstimateItemCompletionPlan(
      task, { c = 0, x = 0, y = 0 },
      function(_, point) return point.x end, 50, points, false,
      function(detail)
        if detail:match("^indexing drop target") then
          indexedTargets = indexedTargets + 1
        elseif detail:match("^checking drop target") then
          repeatedTargetScans = repeatedTargetScans + 1
        end
        return true
      end)

    Harness.assertNotNil(plan)
    Harness.assertFalse(keepGoing == false)
    Harness.assertEqual(25, plan.dropRatePercent,
      "the first valid matching drop rate remains available")
    Harness.assertEqual(#targets, indexedTargets,
      "the target catalog is traversed once")
    Harness.assertEqual(0, repeatedTargetScans,
      "each candidate uses the indexed target lookup")
  end)

  Harness.test("nearest item ordering includes craft reagent work as an option", function()
    local objective = {
      kind = "objective",
      routeKey = "objective",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 1,
      itemSourceItemID = 2589,
      mobXPTargets = { { npcID = 7, dropRatePercent = 5 } },
      routeCandidates = {
        { c = 0, x = 50, y = 0, itemSourceCategory = "farming",
          dropNPCID = 7, targetName = "Slow drop" },
      },
    }
    local craft = {
      kind = "craft",
      routeKey = "craft:objective:1",
      craftObjectiveKey = "objective",
      craftOutputCount = 1,
      estimatedTaskSeconds = 5,
      routeCandidates = { { c = 0, x = 20, y = 0, targetName = "Anvil" } },
      points = { { c = 0, x = 20, y = 0, targetName = "Anvil" } },
    }
    local reagent = {
      kind = "craftReagent",
      routeKey = "craft:objective:1:reagent:500",
      parentRouteKey = craft.routeKey,
      objectiveItemID = 500,
      objectiveText = "Gather spider legs",
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 1,
      mobXPTargets = { { npcID = 9, dropRatePercent = 100 } },
      routeCandidates = {
        { c = 0, x = 10, y = 0, itemSourceCategory = "farming",
          dropNPCID = 9, targetName = "Reagent drop" },
      },
      points = {
        { c = 0, x = 10, y = 0, itemSourceCategory = "farming",
          dropNPCID = 9, targetName = "Reagent drop" },
      },
    }
    local origin = { c = 0, x = 0, y = 0 }
    local function travel(from, point) return math.abs(point.x - from.x) end
    local hidden = ToDo.TaskListOrdering.BuildNearestTaskList(
      { objective, craft, reagent }, origin, travel, "nearest", nil,
      { playerLevel = 10, hideOtherOptions = true })
    local hiddenObjective
    local hiddenHasCraft, hiddenHasReagent = false, false
    local hiddenKeys = {}
    for _, task in ipairs(hidden) do
      hiddenKeys[#hiddenKeys + 1] = task.routeKey
      if task.routeKey == objective.routeKey then hiddenObjective = task end
      if task.kind == "craft" then hiddenHasCraft = true end
      if task.kind == "craftReagent" then hiddenHasReagent = true end
    end
    Harness.assertTrue(hiddenHasCraft and hiddenHasReagent,
      "craft and reagent tasks remain in the estimate regardless of display filter")
    Harness.assertNotNil(hiddenObjective)
    Harness.assertEqual("crafting", hiddenObjective.nearestSourcePlan.category)
    Harness.assertEqual(10, hiddenObjective.point.x,
      "the main objective navigates to the first reagent source")
    local craftOption
    for _, option in ipairs(hiddenObjective.nearestSourcePlan.options) do
      if option.category == "crafting" then craftOption = option end
    end
    Harness.assertNotNil(craftOption)
    Harness.assertEqual("craft:objective:1", craftOption.craftRouteKey)
    Harness.assertEqual("Gather spider legs", craftOption.steps[1].label)

    local visible = ToDo.TaskListOrdering.BuildNearestTaskList(
      { objective, craft, reagent }, origin, travel, "nearest", nil,
      { playerLevel = 10, hideOtherOptions = false })
    local hasCraft, hasReagent = false, false
    local visibleKeys = {}
    for _, task in ipairs(visible) do
      visibleKeys[#visibleKeys + 1] = task.routeKey
      if task.kind == "craft" then hasCraft = true end
      if task.kind == "craftReagent" then hasReagent = true end
    end
    Harness.assertTrue(hasCraft and hasReagent,
      "showing Other options exposes the craft and reagent breakdown")
    Harness.assertEqual(table.concat(hiddenKeys, ","),
      table.concat(visibleKeys, ","),
      "the Other options display filter does not affect candidate ordering")
  end)

  Harness.test("nearest task ordering coarsens dense representative points", function()
    local task = {
      routeKey = "dense-candidate-set",
      kind = "objective",
      points = {
        { c = 0, x = 10, y = 0 },
        { c = 0, x = 100, y = 0 },
        { c = 0, x = 900, y = 0 },
      },
    }
    local travelCalls = 0
    local nearest = ToDo.TaskListOrdering.BuildNearestTaskList(
      { task }, { c = 0, x = 0, y = 0 }, function(_, point)
        travelCalls = travelCalls + 1
        return point.x
      end, "nearest")
    Harness.assertEqual(2, travelCalls,
      "nearby candidates should share one nearest-ordering representative")
    Harness.assertEqual(10, nearest[1].point.x)
  end)

  Harness.test("nearest ordering scores representative points for 2257 tasks", function()
    local tasks = {}
    for index = 1, 2257 do
      local rawCandidates = {}
      for candidateIndex = 1, 12 do
        rawCandidates[candidateIndex] = {
          c = 0, x = index + candidateIndex / 100, y = 0,
        }
      end
      tasks[index] = {
        routeKey = "representative:" .. tostring(index),
        kind = "objective",
        points = { { c = 0, x = index, y = 0 } },
        routeCandidates = rawCandidates,
      }
    end
    local travelCalls = 0
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList(
      tasks, { c = 0, x = 0, y = 0 }, function(_, point)
        travelCalls = travelCalls + 1
        return point.x
      end, "nearest")
    Harness.assertEqual(2257, #ordered)
    Harness.assertEqual(2257, travelCalls,
      "nearest ordering should score each task's clustered points, not raw spawns")
  end)

  Harness.test("nearest ordering only shows the current quest action frontier", function()
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
    local hidden = ToDo.TaskListOrdering.BuildNearestTaskList(
      tasks, { c = 0, x = 0, y = 0 }, travel, "nearest")
    Harness.assertEqual(1, #hidden)
    Harness.assertEqual("ready", hidden[1].routeKey)

    local visible = ToDo.TaskListOrdering.BuildNearestTaskList(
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

  Harness.test("quest acceptance activates cached rows without reordering the list", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID)) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    local pickup = {
      kind = "availableQuest", questID = 271, routeKey = "quest-accept:271",
      points = { { c = 0, x = 1, y = 0 } },
    }
    local objective = {
      kind = "objective", questID = 271, routeKey = "quest-objective:271:1",
      points = { { c = 0, x = 2, y = 0 } },
    }
    local otherTask = {
      kind = "classSkill", spellID = 90001, routeKey = "skill:90001",
      points = { { c = 0, x = 3, y = 0 } },
    }
    planner._taskListMode = true
    planner._taskListPathActive = false
    planner._taskListSourceTasks = { pickup, objective, otherTask }
    planner._taskListSteps = { pickup, otherTask }
    planner._taskListTravelTime = function(from, point) return point.x - from.x end
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { planner.RouteSourceCache.CopyFields(objective) },
      taskListSeedTasks = {
        planner.RouteSourceCache.CopyFields(pickup),
        planner.RouteSourceCache.CopyFields(objective),
      },
      filters = filters,
      planningContext = { settings = settings },
    }, false)
    local originalSnapshot = planner.RoutePlannerInputSnapshot.Get()
    local loadCalls = 0
    local oldLoadTaskList = planner.LoadTaskList
    planner.LoadTaskList = function()
      loadCalls = loadCalls + 1
      return false, "unexpected full reload"
    end

    local activated, activationError =
      planner.ActivateTaskListQuests({ [271] = true })
    Harness.assertTrue(activated, tostring(activationError))
    local immediateObjective
    for _, step in ipairs(planner._taskListSteps) do
      if step.routeKey == "quest-objective:271:1" then immediateObjective = step end
    end
    Harness.assertTrue(planner._taskListSourceTasks[1].objectiveSatisfied,
      "the source pickup row should immediately reflect quest acceptance")
    Harness.assertNotNil(immediateObjective,
      "the accepted objective should be added from the loaded task rows")

    Harness.assertEqual(0, loadCalls, "the current source snapshot is sufficient")
    local completedPickup
    for _, task in ipairs(planner._taskListSourceTasks) do
      if task.routeKey == "quest-accept:271" then completedPickup = task end
    end
    Harness.assertTrue(type(completedPickup) == "table"
      and completedPickup.objectiveSatisfied == true,
      "the accepted pickup remains available as a completed task")
    Harness.assertNil(originalSnapshot.taskListSeedTasks[1].objectiveSatisfied,
      "acceptance must not mutate the previously published pickup row")
    Harness.assertEqual(3, #planner._taskListSteps)
    Harness.assertEqual("quest-accept:271", planner._taskListSteps[1].routeKey)
    Harness.assertEqual("skill:90001", planner._taskListSteps[2].routeKey,
      "existing rows retain their relative order")
    Harness.assertEqual("quest-objective:271:1", planner._taskListSteps[3].routeKey)
    Harness.assertEqual(planner._taskListSourceTasks[2], planner._taskListSteps[3],
      "accepted rows remain references to canonical task records")
    planner.LoadTaskList = oldLoadTaskList
  end)

  Harness.test("quest acceptance activates cached future rows without recollecting", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    game.C_QuestLog = {
      GetNumQuestLogEntries = function() return 1 end,
      GetInfo = function(index)
        if index == 1 then
          return { questID = 271, title = "Accepted quest", isComplete = false }
        end
      end,
    }
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID)) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    local pickup = {
      kind = "availableQuest", questID = 271, routeKey = "quest-accept:271",
      points = { { c = 0, x = 1, y = 0 } },
    }
    local futureObjective = {
      kind = "objective", questID = 271, plannedForAvailableQuestID = 271,
      futureQuestStage = true, routeKey = "quest-objective:271:future:1",
      points = { { c = 0, x = 2, y = 0 } },
    }
    planner._taskListMode = true
    planner._taskListPathActive = false
    planner._taskListSourceTasks = { pickup, futureObjective }
    planner._taskListSteps = { pickup }
    planner._taskListTravelTime = function(from, point) return point.x - from.x end
    planner.RoutePlannerInputSnapshot.Set({
      tasks = {
        planner.RouteSourceCache.CopyFields(pickup),
        planner.RouteSourceCache.CopyFields(futureObjective),
      },
      taskListSeedTasks = {
        planner.RouteSourceCache.CopyFields(pickup),
        planner.RouteSourceCache.CopyFields(futureObjective),
      },
      filters = filters,
      planningContext = { settings = settings },
    }, false)
    planner.QuestObjectiveProgress.CollectStops = function()
      error("acceptance must not recollect quest task sources")
    end

    local activated, activationError =
      planner.ActivateTaskListQuests({ [271] = true })
    Harness.assertTrue(activated, tostring(activationError))
    local taskListObjectives = {}
    for _, task in ipairs(planner._taskListSourceTasks) do
      if task.kind == "objective" and task.questID == 271 then
        taskListObjectives[#taskListObjectives + 1] = task
      end
    end
    Harness.assertEqual(1, #taskListObjectives,
      "the accepted task list activates its already-loaded objective")
    Harness.assertEqual(futureObjective.routeKey, taskListObjectives[1].routeKey)
    Harness.assertNil(taskListObjectives[1].plannedForAvailableQuestID)
    Harness.assertNil(taskListObjectives[1].futureQuestStage)
    for _, task in ipairs(planner.RoutePlannerInputSnapshot.Get().taskListSeedTasks) do
      if task.routeKey == futureObjective.routeKey then
        Harness.assertTrue(task.futureQuestStage,
          "the original planner seed remains an immutable source snapshot")
      end
    end
    Harness.assertTrue(planner._taskListSteps[2] == futureObjective,
      "activated tasks are appended without reordering existing rows")
  end)

  Harness.test("quest acceptance refreshes cached prerequisite visibility", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    planner._taskListMode = true
    planner._taskListPathActive = false

    local pickup = {
      kind = "availableQuest", questID = 4450, routeKey = "quest-accept:4450",
      points = { { c = 0, x = 1, y = 0 } },
    }
    local objective = {
      kind = "objective", questID = 4450,
      plannedForAvailableQuestID = 4450,
      futureUntilAccepted = true,
      futureQuestStage = true,
      routeKey = "quest-objective:4450:1",
      requiredStopKeys = { "quest-accept:4450" },
      points = { { c = 0, x = 2, y = 0 } },
    }
    local handIn = {
      kind = "turnin", questID = 4450,
      plannedForAvailableQuestID = 4450,
      futureUntilAccepted = true,
      futureQuestStage = true,
      routeKey = "quest-turnin:4450",
      requiredStopKeys = { "quest-accept:4450" },
      points = { { c = 0, x = 3, y = 0 } },
    }
    local tasks = { pickup, objective, handIn }
    planner._taskListSourceTasks = tasks
    planner._taskListTravelTime = function(from, point)
      return math.abs(point.x - from.x)
    end
    local projections, buildError = planner.TaskListOrdering.BuildNearestTaskList(
      tasks, game.worldPosition, planner._taskListTravelTime, "nearest", nil, {
        hideCompleted = false,
        hideFuture = false,
      })
    Harness.assertTrue(type(projections) == "table", tostring(buildError))
    local ordered, commitError =
      planner.TaskListOrdering.CommitTaskListOrder(projections, tasks)
    Harness.assertTrue(type(ordered) == "table", tostring(commitError))
    planner._taskListSteps = ordered

    local sourceSnapshot = {}
    for index, task in ipairs(tasks) do
      sourceSnapshot[index] = planner.RouteSourceCache.CopyFields(task)
    end
    planner.RoutePlannerInputSnapshot.Set({
      tasks = sourceSnapshot,
      taskListSeedTasks = sourceSnapshot,
      optionalTasks = {},
      planningContext = { settings = settings },
    }, false)

    Harness.assertTrue(
      planner.TaskListEstimates.GetCurrent(handIn, "nearestBlocked"),
      "the future hand-in starts blocked by its quest pickup")
    local activated, activationError =
      planner.ActivateTaskListQuests({ [4450] = true })
    Harness.assertTrue(activated, tostring(activationError))
    Harness.assertNil(handIn.futureUntilAccepted)
    Harness.assertNil(handIn.futureQuestStage)
    Harness.assertNil(handIn.requiredStopKeys)
    Harness.assertFalse(planner.Navigation.IsTaskListStepFuture(handIn),
      "acceptance must refresh derived blockers after clearing the dependency")
  end)

  Harness.test("confirmed quest turn-in removes Task List rows before ordering completes", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "nearest",
      taskListEstimateActivityTime = false,
    })
    settings.routeDisplays.mapWiseRoute = true
    local navigationGoals = {}
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function(self, point)
        navigationGoals[#navigationGoals + 1] = point
        self.goal = point
        return true
      end,
      ShowRoute = function() end,
    } })
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner._taskListMode = true
    planner._taskListPathActive = false
    local turnIn = {
      kind = "turnin", questID = 101, routeKey = "quest-turnin:101",
      point = { c = 0, x = 1, y = 0 },
      points = { { c = 0, x = 1, y = 0 } },
    }
    local nextQuest = {
      kind = "objective", questID = 102, routeKey = "quest-objective:102",
      requiredStopKeys = { "quest-turnin:101", "quest-objective:102:prerequisite" },
      point = { c = 0, x = 2, y = 0 },
      points = { { c = 0, x = 2, y = 0 } },
    }
    planner._taskListSourceTasks = { turnIn, nextQuest }
    planner._taskListSteps = { turnIn, nextQuest }
    local orderingJob = { cancelRequested = false, completed = false }
    planner._taskListOrderingJob = orderingJob
    local routed, navigationMessage =
      planner.Navigation.NavigateToTrackedTask()
    Harness.assertTrue(routed, tostring(navigationMessage))
    Harness.assertEqual(1, #navigationGoals)
    Harness.assertEqual(1, navigationGoals[1].x)
    local warnings = {}
    planner.RouteActionIntegration.ReportUnplannedEventTask =
      function(_, _, identity)
        warnings[#warnings + 1] = identity
      end

    planner.RouteActionIntegration.ReconcileQuest("QUEST_LOG_UPDATE", nil, {
      addedQuestIDs = {},
      removedQuestIDs = {},
      changedQuestIDs = { [101] = true },
      quests = {
        [101] = { previous = { complete = false }, current = { complete = true } },
      },
      objectives = {
        {
          questID = 101, objectiveID = 1,
          previous = {
            type = "item", numFulfilled = 0, numRequired = 1,
            text = "Collect an item: 0/1",
          },
          current = {
            type = "item", numFulfilled = 1, numRequired = 1,
            finished = true, text = "Collect an item: 1/1",
          },
        },
      },
    })
    Harness.assertEqual(0, #warnings,
      "a completed quest with a loaded hand-in does not need its objective surfaced")

    local _, _, _, taskListUpdated =
      planner.RouteActionIntegration.ReconcileQuest("QUEST_TURNED_IN", 101, {
        addedQuestIDs = {},
        removedQuestIDs = { [101] = true },
        changedQuestIDs = { [101] = true },
        quests = {
          [101] = { previous = { complete = false }, current = { complete = true } },
        },
        objectives = {},
      })

    Harness.assertEqual(0, #warnings,
      "removing the loaded hand-in from the Task List must not erase its reconciliation coverage")
    Harness.assertTrue(taskListUpdated)
    Harness.assertEqual(1, #planner._taskListSourceTasks)
    Harness.assertEqual(102, planner._taskListSourceTasks[1].questID)
    Harness.assertEqual(1, #planner._taskListSteps)
    Harness.assertEqual(102, planner._taskListSteps[1].questID)
    Harness.assertEqual(planner._taskListSourceTasks[1], planner._taskListSteps[1],
      "the surviving ordered row must be its canonical task record")
    Harness.assertEqual("quest-objective:102:prerequisite",
      planner._taskListSteps[1].requiredStopKeys[1])
    Harness.assertEqual(2, #navigationGoals,
      "confirmed in-place turn-in reconciliation must update auto-navigation immediately")
    Harness.assertEqual(2, navigationGoals[2].x,
      "navigation should target the first remaining Task List task")
    Harness.assertTrue(orderingJob.cancelRequested)
    Harness.assertTrue(orderingJob.completed)
    Harness.assertNil(planner._taskListOrderingJob,
      "an old ordering job must not republish the handed-in row")
  end)

  Harness.test("nearest task-list refresh does not reload when explicitly using loaded inputs", function()
    local game = fixtures.FakeWoWClient.new()
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    planner._taskListMode = true
    planner._taskListPathActive = false
    local loadCalls = 0
    planner.LoadTaskList = function()
      loadCalls = loadCalls + 1
      return true
    end

    planner.RequestNearestTaskListRefresh("ZONE_CHANGED_NEW_AREA", false)
    for _ = 1, 20 do
      if not game:RunNextTimer() then break end
    end

    Harness.assertEqual(0, loadCalls,
      "an unavailable cached snapshot must not trigger a source reload")
  end)

  Harness.test("learning a skill updates the nearest task list without reloading sources", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    game.IsPlayerSpell = function(spellID) return spellID == 90001 end
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID)) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    local skill = {
      kind = "classSkill", spellID = 90001, routeKey = "skill:90001",
      points = { { c = 0, x = 1, y = 0 } },
    }
    planner._taskListMode = true
    planner._taskListPathActive = false
    local canonicalSkill = planner.RouteSourceCache.CopyFields(skill)
    planner._taskListSourceTasks = { canonicalSkill }
    planner._taskListSteps = { canonicalSkill }
    local sourceTasks = planner._taskListSourceTasks
    local sourceSkill = sourceTasks[1]
    Harness.assertEqual(sourceSkill, planner._taskListSteps[1],
      "the visible order starts as a reference to the canonical record")
    planner._taskListTravelTime = function(from, point) return point.x - from.x end
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { planner.RouteSourceCache.CopyFields(skill) },
      filters = filters,
      planningContext = { settings = settings },
    }, false)
    local originalSnapshot = planner.RoutePlannerInputSnapshot.Get()
    local loadCalls = 0
    local oldLoadTaskList = planner.LoadTaskList
    planner.LoadTaskList = function()
      loadCalls = loadCalls + 1
      return false, "unexpected full reload"
    end

    planner.HandleAddonEvent("SPELLS_CHANGED")
    Harness.assertEqual(0, #planner._taskListSteps,
      "a learned skill leaves the actionable order immediately")
    Harness.assertTrue(planner._taskListSourceTasks[1].objectiveSatisfied,
      "the source record reflects the learned skill immediately")
    Harness.assertEqual(sourceTasks, planner._taskListSourceTasks,
      "learning a skill preserves the source array")
    Harness.assertEqual(sourceSkill, planner._taskListSourceTasks[1],
      "learning a skill mutates only its indexed source record")
    for _ = 1, 20 do
      if not game:RunNextTimer() then break end
    end

    Harness.assertEqual(0, loadCalls, "the current source snapshot is sufficient")
    Harness.assertTrue(planner._taskListSourceTasks[1].objectiveSatisfied)
    Harness.assertEqual(0, #planner._taskListSteps,
      "learned skills leave the actionable nearest list")
    Harness.assertTrue(planner.RoutePlannerInputSnapshot.Get()
      .tasks[1].objectiveSatisfied, "the planner snapshot records the learned skill")
    Harness.assertNil(originalSnapshot.tasks[1].objectiveSatisfied,
      "learning a skill must not mutate the previous snapshot")
    planner.LoadTaskList = oldLoadTaskList
  end)

  Harness.test("nearest list refresh retains completed quest steps", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID)) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    local completed = {
      kind = "objective", questID = 271, questObjectiveIndex = 1,
      routeKey = "quest-objective:271:1", objectiveCurrent = 2,
      objectiveRequired = 2, objectiveSatisfied = true,
      points = { { c = 0, x = 1, y = 0 } },
    }
    local active = {
      kind = "classSkill", spellID = 90002, routeKey = "skill:90002",
      points = { { c = 0, x = 2, y = 0 } },
    }
    planner._taskListMode = true
    planner._taskListPathActive = false
    planner._taskListSourceTasks = { completed, active }
    planner._taskListTravelTime = function(from, point) return point.x - from.x end
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { active },
      filters = filters,
      planningContext = { settings = settings },
    }, false)

    local started, reason = planner.RefreshNearestTaskListFromLoadedSources()
    Harness.assertTrue(started, reason)
    for _ = 1, 20 do
      if not game:RunNextTimer() then break end
    end

    Harness.assertEqual(2, #planner._taskListSourceTasks,
      "the non-actionable completed quest step stays available to the Show filter")
    local completedSourceTask
    for _, task in ipairs(planner._taskListSourceTasks) do
      if task.routeKey == completed.routeKey then
        completedSourceTask = task
        break
      end
    end
    Harness.assertTrue(completedSourceTask and completedSourceTask.objectiveSatisfied,
      "the completed quest step remains in the source cache")
    Harness.assertEqual(1, #planner._taskListSteps,
      "completed quest steps do not re-enter actionable ordering")
    Harness.assertEqual("skill:90002", planner._taskListSteps[1].routeKey)
  end)

  Harness.test("accepting either exclusive quest removes the competing task-list chain", function()
    for _, acceptedQuestID in ipairs({ 33, 34 }) do
      local game = fixtures.FakeWoWClient.new()
      game.worldPosition = { c = 0, x = 0, y = 0 }
      local planner = loadPlanner(game)
      local settings = planner.RouteAnalysis.InitializeSavedVariables({})
      settings.taskListOrdering = "nearest"
      local filters = {}
      for _, tabID in ipairs({ "quests", "flight", "skills" }) do
        for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID)) do
          filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
        end
      end
      local chosenPickup = {
        kind = "availableQuest", questID = 33, routeKey = "quest-accept:33",
        exclusiveAlternatives = { { questID = 34, questTitle = "Alternative" } },
        points = { { c = 0, x = 1, y = 0 } },
      }
      local alternativePickup = {
        kind = "availableQuest", questID = 34, routeKey = "quest-accept:34",
        exclusiveAlternative = true, exclusiveWithQuestID = 33,
        points = { { c = 0, x = 2, y = 0 } },
      }
      local chosenObjective = {
        kind = "objective", questID = 33, routeKey = "quest-objective:33:1",
        futureQuestStage = true, plannedForAvailableQuestID = 33,
        points = { { c = 0, x = 3, y = 0 } },
      }
      local alternativeObjective = {
        kind = "objective", questID = 34, routeKey = "quest-objective:34:1",
        futureQuestStage = true, plannedForAvailableQuestID = 34,
        exclusiveAlternative = true, exclusiveWithQuestID = 33,
        points = { { c = 0, x = 4, y = 0 } },
      }
      local taskListTasks = {
        chosenPickup, chosenObjective, alternativePickup, alternativeObjective,
      }
      planner._taskListMode = true
      planner._taskListPathActive = false
      planner._taskListSourceTasks = taskListTasks
      planner._taskListTravelTime = function(from, point) return point.x - from.x end
      planner.RoutePlannerInputSnapshot.Set({
        tasks = {
          planner.RouteSourceCache.CopyFields(chosenPickup),
          planner.RouteSourceCache.CopyFields(chosenObjective),
        },
        taskListSeedTasks = {
          planner.RouteSourceCache.CopyFields(chosenPickup),
          planner.RouteSourceCache.CopyFields(chosenObjective),
          planner.RouteSourceCache.CopyFields(alternativePickup),
          planner.RouteSourceCache.CopyFields(alternativeObjective),
        },
        filters = filters,
        planningContext = { settings = settings },
      }, false)

      local started, reason =
        planner.RefreshNearestTaskListFromLoadedSources({ [acceptedQuestID] = true })
      Harness.assertTrue(started, reason)
      for _ = 1, 20 do
        if not game:RunNextTimer() then break end
      end

      local competingQuestID = acceptedQuestID == 33 and 34 or 33
      local activeObjectiveFound = false
      for _, task in ipairs(planner._taskListSourceTasks) do
        Harness.assertTrue(tonumber(task.questID) ~= competingQuestID,
          "the unavailable alternative must leave the refreshed task list")
        if tonumber(task.questID) == acceptedQuestID and task.kind == "objective" then
          activeObjectiveFound = true
          Harness.assertNil(task.futureQuestStage,
            "accepted quest objectives should no longer be marked future")
          Harness.assertNil(task.plannedForAvailableQuestID,
            "accepted quest objectives should become current quest tasks")
        end
      end
      Harness.assertTrue(activeObjectiveFound,
        "the accepted branch's objective must remain in the task list")
      Harness.assertEqual(4,
        #planner.RoutePlannerInputSnapshot.Get().taskListSeedTasks,
        "quest activation does not rewrite the planner's initial task-list seed")
    end
  end)

  Harness.test("task-list quest progress retains completed objective steps", function()
    loadAddonChunk("RouteActionConfirmation.lua", ToDo)
    local task = {
      kind = "objective", questID = 271, questObjectiveIndex = 1,
      routeKey = "quest-objective:271:1", objectiveCurrent = 1,
      objectiveRequired = 2, objectiveCurrentKnown = true,
      objectiveText = "Defeat 2 wolves: 1/2",
    }
    local diff = {
      removedQuestIDs = {},
      quests = {
        [271] = {
          previous = { complete = false },
          current = { complete = false },
        },
      },
      objectives = {
        {
          questID = 271, objectiveID = 1,
          previous = {
            type = "monster", numFulfilled = 1, numRequired = 2,
            text = "Defeat 2 wolves: 1/2",
          },
          current = {
            type = "monster", numFulfilled = 2, numRequired = 2,
            finished = true, text = "Defeat 2 wolves: 2/2",
          },
        },
      },
    }

    local updated, changedCount =
      ToDo.RouteActionConfirmation.ApplyQuestProgressToTaskList({ task }, diff)
    Harness.assertEqual(1, changedCount)
    Harness.assertEqual(2, updated[1].objectiveCurrent)
    Harness.assertTrue(updated[1].objectiveSatisfied,
      "a completed quest objective remains marked complete for the Show filter")
  end)

  Harness.test("nearest task list repositions only the changed quest frontier", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    local completed = {
      kind = "objective", questID = 271, questObjectiveIndex = 1,
      routeKey = "quest-objective:271:1", objectiveSatisfied = true,
      points = { { c = 0, x = 1, y = 0 } },
    }
    local nextObjective = {
      kind = "objective", questID = 271, questObjectiveIndex = 2,
      routeKey = "quest-objective:271:2",
      requiredStopKeys = { "quest-objective:271:1" },
      points = { { c = 0, x = 3, y = 0 } },
    }
    local otherQuest = {
      kind = "objective", questID = 272, questObjectiveIndex = 1,
      routeKey = "quest-objective:272:1",
      estimatedTravelSeconds = 2, points = { { c = 0, x = 2, y = 0 } },
    }
    planner._taskListMode = true
    planner._taskListPathActive = false
    planner._taskListSourceTasks = { completed, nextObjective, otherQuest }
    planner._taskListSteps = {
      { kind = "objective", questID = 271,
        routeKey = completed.routeKey, objectiveSatisfied = true },
      { kind = "objective", questID = 272, routeKey = otherQuest.routeKey,
        estimatedTravelSeconds = 2, point = { c = 0, x = 2, y = 0 } },
    }
    planner._taskListTravelTime = function(from, point) return point.x - from.x end

    planner.TaskListQuestProgressIndices({})
    local sourceQuestIndex = planner._taskListQuestProgressIndex.sourceByQuest
    local repositioned, reason = planner.RepositionTaskListQuests({ [271] = true })
    Harness.assertTrue(repositioned, reason)
    Harness.assertEqual(2, #planner._taskListSteps)
    Harness.assertEqual(otherQuest.routeKey, planner._taskListSteps[1].routeKey,
      "the unaffected quest keeps its cached position")
    Harness.assertEqual(nextObjective.routeKey, planner._taskListSteps[2].routeKey,
      "the changed quest advances to its newly actionable objective")
    Harness.assertEqual(completed.routeKey,
      planner._taskListSourceTasks[1].routeKey,
      "completed history remains in the source snapshot")
    Harness.assertEqual(sourceQuestIndex,
      planner._taskListQuestProgressIndex.sourceByQuest,
      "reordering the view must not rebuild canonical source indexes")
  end)

  Harness.test("bag progress updates indexed Task List items without a global reorder", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    game:SetBagCount(9001, 1)
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    local itemTask = {
      kind = "objective", questID = 271, questObjectiveIndex = 1,
      routeKey = "quest-objective:271:1", inventoryTracked = true,
      objectiveItemID = 9001, objectiveCurrent = 0, objectiveRequired = 1,
      objectiveCurrentKnown = true, points = { { c = 0, x = 1, y = 0 } },
    }
    local otherTask = {
      kind = "objective", questID = 272, questObjectiveIndex = 1,
      routeKey = "quest-objective:272:1",
      points = { { c = 0, x = 2, y = 0 } },
    }
    planner._taskListMode = true
    planner._taskListPathActive = false
    planner._taskListSourceTasks = { itemTask, otherTask }
    local sourceTasks = planner._taskListSourceTasks
    local finalTask = {
      kind = "objective", questID = 273, routeKey = "quest-objective:273:1",
      estimatedTravelSeconds = 3, point = { c = 0, x = 3, y = 0 },
    }
    planner._taskListSteps = { otherTask, itemTask, finalTask }
    planner._taskListTravelTime = function(from, point) return point.x - from.x end
    local reorderCalls, repositionCalls = 0, 0
    local originalReposition = planner.RepositionTaskListQuests
    planner.RequestNearestTaskListRefresh = function()
      reorderCalls = reorderCalls + 1
      return true
    end
    planner.RepositionTaskListQuests = function()
      repositionCalls = repositionCalls + 1
      return true
    end

    local handled, thresholdChanged =
      planner.RouteActionIntegration.ReconcileBagItemObjectives("BAG_UPDATE_DELAYED")
    planner.RepositionTaskListQuests = originalReposition
    Harness.assertTrue(handled)
    Harness.assertTrue(thresholdChanged)
    Harness.assertTrue(planner._taskListSourceTasks[1].objectiveSatisfied)
    Harness.assertEqual(sourceTasks, planner._taskListSourceTasks,
      "bag progress preserves the source array")
    Harness.assertEqual(itemTask, planner._taskListSourceTasks[1],
      "bag progress mutates only its indexed source record")
    Harness.assertEqual(0, reorderCalls,
      "bag progress does not request Task List ordering")
    Harness.assertEqual(0, repositionCalls,
      "bag progress preserves the relative order of remaining rows")
    Harness.assertEqual(2, #planner._taskListSteps)
    Harness.assertEqual(otherTask.routeKey, planner._taskListSteps[1].routeKey)
    Harness.assertEqual(finalTask.routeKey, planner._taskListSteps[2].routeKey)
  end)

  Harness.test("bagging an unknown-source item resolves its warned route step", function()
    local game = fixtures.FakeWoWClient.new()
    game:SetBagCount(9001, 2)
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.RouteAnalysis.InitializeSavedVariables({})
    local task = {
      kind = "unknownSource", routeKey = "unknown-source:item:9001",
      questID = 271, inventoryTracked = true,
      objectiveItemID = 9001, objectiveCurrent = 0, objectiveRequired = 2,
      objectiveCurrentKnown = true, noLocation = true,
    }
    planner._taskListMode = true
    planner._taskListPathActive = false
    planner._taskListSourceTasks = { task }
    planner._taskListSteps = { task }

    local handled, thresholdChanged =
      planner.RouteActionIntegration.ReconcileBagItemObjectives("BAG_UPDATE_DELAYED")
    Harness.assertTrue(handled)
    Harness.assertTrue(thresholdChanged)
    Harness.assertTrue(task.objectiveSatisfied)
    Harness.assertEqual("2/2", task.progressText)
  end)

  Harness.test("bag reconciliation reads only changed indexed item counts", function()
    local game = fixtures.FakeWoWClient.new()
    game.worldPosition = { c = 0, x = 0, y = 0 }
    game:SetBagCount(9001, 1)
    local itemCountLookups = {}
    game.GetItemCount = function(itemID)
      itemCountLookups[#itemCountLookups + 1] = itemID
      return itemID == 9001 and 1 or 0
    end
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    local changedTask = {
      kind = "objective", questID = 271, routeKey = "item:9001",
      inventoryTracked = true, objectiveItemID = 9001,
      objectiveCurrent = 0, objectiveRequired = 1, objectiveCurrentKnown = true,
      points = { { c = 0, x = 1, y = 0 } },
    }
    local unrelatedTask = {
      kind = "objective", questID = 272, routeKey = "item:9002",
      inventoryTracked = true, objectiveItemID = 9002,
      objectiveCurrent = 0, objectiveRequired = 1, objectiveCurrentKnown = true,
      points = { { c = 0, x = 2, y = 0 } },
    }
    planner._taskListMode = true
    planner._taskListPathActive = false
    planner._taskListSourceTasks = { changedTask, unrelatedTask }
    planner._taskListSteps = { changedTask, unrelatedTask }
    planner._taskListTravelTime = function(from, point) return point.x - from.x end

    local handled, thresholdChanged =
      planner.RouteActionIntegration.ReconcileBagItemObjectives(
        "BAG_UPDATE_DELAYED", { 9001 })

    Harness.assertTrue(handled)
    Harness.assertTrue(thresholdChanged)
    Harness.assertEqual(1, #itemCountLookups,
      "the bag snapshot reads only changed items used by loaded tasks")
    Harness.assertEqual(9001, itemCountLookups[1])
    Harness.assertTrue(planner._taskListSourceTasks[1].objectiveSatisfied)
    Harness.assertFalse(planner._taskListSourceTasks[2].objectiveSatisfied == true,
      "unrelated item tasks are not reconciled")
  end)

  Harness.test("bag character refresh skips unchanged snapshots and preserves prior inputs", function()
    local game = fixtures.FakeWoWClient.new()
    game:SetBagCount(9001, 1)
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    local task = {
      kind = "objective", questID = 271, routeKey = "quest-objective:271:1",
      inventoryTracked = true, objectiveItemID = 9001,
      objectiveCurrent = 1, objectiveRequired = 2,
      points = { { c = 0, x = 1, y = 0 } },
    }
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { task },
      optionalTasks = {},
      planningContext = {
        goalState = { bagItems = { [9001] = 1 } },
        conditionalTasks = {},
      },
    }, false)
    local previous = planner.RoutePlannerInputSnapshot.Get()
    local originalClone = planner.RouteSourceCache.CloneRoute
    local cloneCalls, cloneDepth = 0, 0
    planner.RouteSourceCache.CloneRoute = function(...)
      if cloneDepth == 0 then cloneCalls = cloneCalls + 1 end
      cloneDepth = cloneDepth + 1
      local result = originalClone(...)
      cloneDepth = cloneDepth - 1
      return result
    end

    local unchanged, _, _, unchangedItems =
      planner.RouteActionIntegration.RefreshPlannerCharacterInput("bags", false)
    Harness.assertFalse(unchanged)
    Harness.assertEqual(0, #unchangedItems)
    Harness.assertEqual(0, cloneCalls,
      "unchanged bag events should return before cloning planner inputs")

    game.bags[9001] = 2
    Harness.assertEqual(2, game:GetBagCount(9001),
      "the fake client should expose the changed bag count")
    local observedBags = planner.CharacterSnapshot.ReadBagItems(planner.Ports.Get("wow"))
    Harness.assertEqual(2, observedBags[9001],
      "the character snapshot reader should see the changed bag count")
    Harness.assertEqual(1, previous.planningContext.goalState.bagItems[9001])
    local changed, reason, relevant, itemChanges, timings =
      planner.RouteActionIntegration.RefreshPlannerCharacterInput("bags", false)
    planner.RouteSourceCache.CloneRoute = originalClone

    Harness.assertTrue(changed, reason)
    Harness.assertTrue(relevant)
    Harness.assertEqual(1, #itemChanges)
    Harness.assertEqual(0, cloneCalls,
      "a relevant update should publish without deep-cloning the planner snapshot")
    Harness.assertEqual(1, previous.planningContext.goalState.bagItems[9001],
      "the previously published state remains immutable")
    Harness.assertNil(previous.tasks[1].objectiveSatisfied,
      "the previously published task record remains immutable")
    local current = planner.RoutePlannerInputSnapshot.Get()
    Harness.assertEqual(2, current.planningContext.goalState.bagItems[9001])
    Harness.assertTrue(current.tasks[1].objectiveSatisfied)
    Harness.assertTrue(type(timings.captureMs) == "number")
    Harness.assertTrue(type(timings.referenceMs) == "number")
    Harness.assertTrue(type(timings.publishMs) == "number")
  end)

  Harness.test("indexed task-list quest progress mutates only selected rows", function()
    loadAddonChunk("RouteActionConfirmation.lua", ToDo)
    local changed = {
      kind = "objective", questID = 271, questObjectiveIndex = 1,
      routeKey = "quest-objective:271:1", objectiveCurrent = 1,
      objectiveRequired = 2, objectiveCurrentKnown = true,
    }
    local unrelated = {
      kind = "objective", questID = 272, questObjectiveIndex = 1,
      routeKey = "quest-objective:272:1", objectiveCurrent = 0,
      objectiveRequired = 3, objectiveCurrentKnown = true,
    }
    local steps = { changed, unrelated }
    local diff = {
      removedQuestIDs = {},
      quests = {
        [271] = {
          previous = { complete = false },
          current = { complete = false },
        },
      },
      objectives = {
        {
          questID = 271, objectiveID = 1,
          current = {
            type = "monster", numFulfilled = 2, numRequired = 2,
            finished = true, text = "Defeat 2 wolves: 2/2",
          },
        },
      },
    }

    local updated, changedCount =
      ToDo.RouteActionConfirmation.ApplyQuestProgressToTaskList(steps, diff, { 1 })
    Harness.assertEqual(steps, updated,
      "an indexed update must preserve the source array")
    Harness.assertEqual(1, changedCount)
    Harness.assertEqual(changed, updated[1],
      "an indexed update must preserve the selected record")
    Harness.assertTrue(updated[1].objectiveSatisfied)
    Harness.assertEqual(2, updated[1].objectiveCurrent)
    Harness.assertTrue(steps[1].objectiveSatisfied,
      "the selected source row is updated in place")
    Harness.assertEqual(unrelated, updated[2],
      "unselected rows should be shared without copying")
    Harness.assertEqual(0, updated[2].objectiveCurrent)
  end)

  Harness.test("partial quest progress renders task rows before planner reconciliation", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    local task = {
      kind = "objective", questID = 271, questObjectiveIndex = 1,
      routeKey = "quest-objective:271:1",
      objectiveCurrent = 0, objectiveRequired = 2,
      objectiveCurrentKnown = true,
    }
    local canonicalTask = planner.RouteSourceCache.CopyFields(task)
    planner._taskListMode = true
    planner._taskListSourceTasks = { canonicalTask }
    planner._taskListSteps = { canonicalTask }
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { planner.RouteSourceCache.CopyFields(task) },
      taskListSeedTasks = { planner.RouteSourceCache.CopyFields(task) },
      planningContext = {
        goalPlan = { goals = {} },
        goalState = {
          activeQuests = { [271] = { active = true } },
          questObjectives = {},
          questReadyToTurnIn = {},
          level = 1,
        },
        conditionalTasks = {},
      },
    }, false)
    local originalSnapshot = planner.RoutePlannerInputSnapshot.Get()
    planner.TaskListQuestProgressIndices({})
    local sourceTasks = planner._taskListSourceTasks
    local sourceTask = sourceTasks[1]
    local sourceQuestIndex = planner._taskListQuestProgressIndex.sourceByQuest
    local plannerReconciliations = 0
    local originalReconcile =
      planner.RouteActionConfirmation.ApplyQuestProgressToPlannerInputs
    planner.RouteActionConfirmation.ApplyQuestProgressToPlannerInputs = function(...)
      plannerReconciliations = plannerReconciliations + 1
      return originalReconcile(...)
    end

    local handled, _, _, taskListUpdated =
      planner.RouteActionIntegration.ReconcileQuest("QUEST_LOG_UPDATE", nil, {
        addedQuestIDs = {}, removedQuestIDs = {}, changedQuestIDs = {},
        quests = { [271] = {
          previous = { complete = false },
          current = { complete = false, objectives = {} },
        } },
        objectives = { {
          questID = 271, objectiveID = 1,
          previous = { type = "monster", numFulfilled = 0, numRequired = 2 },
          current = {
            type = "monster", numFulfilled = 1, numRequired = 2,
            finished = false, text = "Defeat wolves: 1/2",
          },
        } },
      })

    Harness.assertTrue(handled)
    Harness.assertTrue(taskListUpdated)
    Harness.assertEqual(1, planner._taskListSteps[1].objectiveCurrent,
      "visible task progress changes synchronously")
    Harness.assertEqual(sourceTasks, planner._taskListSourceTasks,
      "progress updates preserve the source array")
    Harness.assertEqual(sourceTask, planner._taskListSourceTasks[1],
      "progress updates mutate only the indexed source record")
    Harness.assertEqual(0,
      planner.RoutePlannerInputSnapshot.Get().taskListSeedTasks[1].objectiveCurrent,
      "the planner's initial task-list seed is not the live display store")
    Harness.assertEqual(0, originalSnapshot.taskListSeedTasks[1].objectiveCurrent,
      "the previously published task row must remain unchanged")
    Harness.assertEqual(sourceQuestIndex,
      planner._taskListQuestProgressIndex.sourceByQuest,
      "progress-only record changes must keep canonical source indexes")
    Harness.assertEqual(0, plannerReconciliations,
      "expensive planner input reconciliation is deferred past the event render")
    planner.RouteActionConfirmation.ApplyQuestProgressToPlannerInputs = originalReconcile
  end)

  Harness.test("ready quest hand-ins are not marked as future task-list tasks", function()
    loadAddonChunk("RouteActionConfirmation.lua", ToDo)
    local handIn = {
      kind = "turnin",
      questID = 272,
      routeKey = "quest-turnin:272",
      futureTurnIn = true,
      futureUntilAccepted = true,
      futureQuestStage = true,
      plannedForAvailableQuestID = 272,
      requiredStopKeys = { "quest-objective:272:1" },
    }
    local updated, changedCount =
      ToDo.RouteActionConfirmation.ApplyQuestProgressToTaskList({ handIn }, {
        removedQuestIDs = {},
        quests = {
          [272] = {
            previous = { complete = false },
            current = { complete = true },
          },
        },
        objectives = {},
      })
    Harness.assertEqual(1, changedCount)
    Harness.assertNil(updated[1].futureTurnIn)
    Harness.assertNil(updated[1].futureUntilAccepted)
    Harness.assertNil(updated[1].futureQuestStage)
    Harness.assertNil(updated[1].plannedForAvailableQuestID)
  end)

  Harness.test("learned recipe reminders count as completed Task List steps", function()
    local oldCatalog = ToDo.RecipeCatalog
    ToDo.RecipeCatalog = {
      IsKnown = function(recipeID) return tonumber(recipeID) == 3498 end,
    }
    local learned = {
      kind = "recipeVendorReminder",
      recipeID = 3498,
    }
    local unlearned = {
      kind = "recipeVendorReminder",
      recipeID = 7001,
    }
    local ok, failure = pcall(function()
      Harness.assertTrue(ToDo.Navigation.IsTaskListStepComplete(learned))
      Harness.assertFalse(ToDo.Navigation.IsTaskListStepComplete(unlearned))
      Harness.assertFalse(ToDo.Navigation.IsTaskListStepVisible(
        learned, { nearestHideCompleted = true }))
      Harness.assertTrue(ToDo.Navigation.IsTaskListStepVisible(
        learned, { nearestHideCompleted = false }))
    end)
    ToDo.RecipeCatalog = oldCatalog
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("future filter treats recipe tasks like future quest stages", function()
    local steps = {
      { kind = "objective", futureQuestStage = true },
      { kind = "recipeLearn", status = "future" },
      { kind = "recipeAcquisition", status = "future", blockedBy = "event" },
      { kind = "recipeUse", recipeUseLocked = true },
    }
    for _, step in ipairs(steps) do
      Harness.assertFalse(ToDo.Navigation.IsTaskListStepVisible(step, {
        nearestHideFuture = true,
      }))
      Harness.assertTrue(ToDo.Navigation.IsTaskListStepVisible(step, {
        nearestHideFuture = false,
      }))
    end
    Harness.assertTrue(ToDo.Navigation.IsTaskListStepVisible({
      kind = "recipeAcquisition",
      status = "available",
    }, { nearestHideFuture = true }),
      "the current vendor acquisition remains visible while learning is future")
    Harness.assertTrue(ToDo.Navigation.IsTaskListStepVisible({
      kind = "recipeAcquisition",
      status = "blocked",
      blockedBy = "money",
    }, { nearestHideFuture = true }),
      "blocked tasks are not hidden by the Future filter")
  end)

  Harness.test("recipe filter hides recipe workflows but not craft alternatives", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    Harness.assertFalse(settings.taskListHideRecipes)
    for kind in pairs(planner.RecipeWorkflowKinds) do
      local step = {
        kind = kind,
        recipeID = 987654,
        routeKey = "recipe-filter:" .. kind,
      }
      Harness.assertTrue(planner.Navigation.IsTaskListStepVisible(step, settings),
        kind .. " is shown by default")
      settings.taskListHideRecipes = true
      Harness.assertFalse(planner.Navigation.IsTaskListStepVisible(step, settings),
        kind .. " is hidden when recipe tasks are disabled")
      settings.taskListHideRecipes = false
    end
    settings.taskListHideRecipes = true
    Harness.assertTrue(planner.Navigation.IsTaskListStepVisible({
      kind = "craft",
      routeKey = "craft-alternative",
    }, settings), "the recipe filter does not hide quest craft alternatives")
  end)

  Harness.test("local recipe learning sorts ahead by zero travel when item is held", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    local origin = { c = 0, x = 0, y = 0 }
    local tasks = {
      {
        kind = "objective",
        routeKey = "nearby-task",
        points = { { c = 0, x = 25, y = 0 } },
      },
      {
        kind = "recipeLearn",
        routeKey = "recipe-local",
        noLocation = true,
        objectiveSatisfied = false,
      },
    }
    local ordered, orderError = planner.TaskListOrdering.BuildNearestTaskList(
      tasks, origin, function(from, point)
        return math.abs(point.x - from.x)
      end, "nearest", nil, {
        hideCompleted = true,
        hideFuture = false,
        includeActivityTime = true,
        skipQuestCompletion = true,
      })
    Harness.assertTrue(type(ordered) == "table", orderError)
    Harness.assertEqual("recipe-local", ordered[1].routeKey)
    Harness.assertEqual(0, ordered[1].estimatedTravelSeconds)
    Harness.assertTrue(ordered[1].noLocation,
      "local learning must not require a navigation waypoint")
  end)

  Harness.test("NEW_RECIPE_LEARNED persists recipe knowledge from the event ID", function()
    local eventPlanner = loadPlanner(fixtures.FakeWoWClient.new())
    loadAddonChunk("RouteActionConfirmation.lua", eventPlanner)
    local settings = eventPlanner.RouteAnalysis.InitializeSavedVariables({})
    settings.nearestHideCompleted = false
    settings.recipeCatalog = {
      [3498] = {
        name = "Massive Iron Axe",
        outputItemID = 2589,
        reagents = { { itemID = 2840, count = 2 } },
      },
    }
    eventPlanner.RecipeCatalog.Set(settings.recipeCatalog)
    eventPlanner.RecipeCatalog.SetCharacter({})
    local recipeTasks = {
      {
        kind = "recipeLearn",
        routeKey = "recipe-learn:test",
        recipeID = 3498,
        recipeName = "Massive Iron Axe",
        objectiveSatisfied = false,
      },
      {
        kind = "recipeBankRetrieve",
        routeKey = "recipe-acquire:test",
        parentRouteKey = "recipe-learn:test",
        recipeID = 3498,
        recipeName = "Massive Iron Axe",
        recipeItemID = 12164,
        recipeItemName = "Plans: Massive Iron Axe",
        recipeAcquireFromBank = true,
        objectiveSatisfied = false,
        objectiveRequired = 1,
        inventoryRequired = 1,
        inventoryTracked = true,
        point = { c = 0, x = 20, y = 10 },
        routeCandidates = { { c = 0, x = 20, y = 10 } },
        points = { { c = 0, x = 20, y = 10 } },
      },
      {
        kind = "recipeUse",
        routeKey = "recipe-use:test",
        parentRouteKey = "recipe-learn:test",
        recipeID = 3498,
        recipeName = "Massive Iron Axe",
        recipeItemID = 12164,
        recipeItemName = "Plans: Massive Iron Axe",
        objectiveSatisfied = false,
      },
    }
    eventPlanner._taskListMode = true
    eventPlanner._taskListPathActive = true
    eventPlanner._taskListSourceTasks = recipeTasks
    eventPlanner._taskListSteps = recipeTasks
    eventPlanner._taskListSupplementalTasks = recipeTasks
    eventPlanner.AutoTrackTaskListTop = function() return true end

    eventPlanner.HandleAddonEvent("NEW_RECIPE_LEARNED", 3498)

    Harness.assertTrue(eventPlanner.RecipeCatalog.IsKnown(3498))
    for _, task in ipairs(recipeTasks) do
      Harness.assertTrue(task.objectiveSatisfied)
      Harness.assertNil(task.point)
      Harness.assertEqual("Recipe learned.", task.progressText)
    end
    Harness.assertNil(eventPlanner.Navigation.AutomaticStepIndex(recipeTasks))
    local persisted = false
    for _, characterRecipes in pairs(settings.characterRecipes or {}) do
      if characterRecipes.known and characterRecipes.known[3498] == true then
        persisted = true
      end
    end
    Harness.assertTrue(persisted, "the learned recipe is saved per character")
  end)

  Harness.test("trade-skill capture removes reminders for already learned recipes", function()
    local eventPlanner = loadPlanner(fixtures.FakeWoWClient.new())
    local settings = eventPlanner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "level"
    local recipe = {
      recipeID = 3498,
      name = "Massive Iron Axe",
      professionID = 164,
      professionName = "Blacksmithing",
      outputItemID = 2589,
      reagents = { { itemID = 2840, count = 2 } },
    }
    settings.recipeCatalog = { [3498] = recipe }
    settings.characterRecipes = {}
    eventPlanner.RecipeCatalog.Set(settings.recipeCatalog)
    eventPlanner.RecipeCatalog.SetCharacter({})

    local unrelated = { routeKey = "quest:unrelated", kind = "objective" }
    local parent = {
      routeKey = "recipe-learn:3498:12164",
      kind = "recipeLearn",
      recipeID = 3498,
      recipeName = recipe.name,
      recipeItemID = 12164,
      recipeResolution = "external",
    }
    local acquisition = {
      routeKey = "recipe-acquire:3498:12164",
      kind = "recipeAcquisition",
      recipeID = 3498,
      recipeName = recipe.name,
      recipeItemID = 12164,
      recipeResolution = "external",
    }
    eventPlanner._taskListMode = true
    eventPlanner._taskListPathActive = false
    eventPlanner._taskListSourceTasks = { unrelated, parent, acquisition }
    eventPlanner._taskListSupplementalTasks = { parent, acquisition }
    eventPlanner._taskListSteps = { unrelated, parent, acquisition }
    eventPlanner.RoutePlannerInputSnapshot.Set({
      tasks = { unrelated },
      taskListSeedTasks = { unrelated },
      planningContext = { goalState = { bagItems = {} } },
    }, false)

    local oldRead = eventPlanner.RecipeCatalog.ReadOpenTradeSkill
    local oldTaskExplorer = eventPlanner.TaskExplorer
    local taskExplorer = type(oldTaskExplorer) == "table" and oldTaskExplorer or {}
    local oldGetRecipeVendorTasks = taskExplorer.GetRecipeVendorTasks
    local oldSetOrdering = eventPlanner.SetTaskListOrdering
    local refreshCalls = 0
    eventPlanner.TaskExplorer = taskExplorer
    eventPlanner.RecipeCatalog.ReadOpenTradeSkill = function()
      return {
        professionID = 164,
        professionName = "Blacksmithing",
        recipes = { [3498] = recipe },
        known = { [3498] = true },
      }
    end
    taskExplorer.GetRecipeVendorTasks = function()
      refreshCalls = refreshCalls + 1
      return eventPlanner.RecipeCatalog.IsKnown(3498) and {} or { parent, acquisition }
    end
    eventPlanner.SetTaskListOrdering = function(ordering, _, _, trace)
      Harness.assertEqual("level", ordering)
      Harness.assertTrue(trace.preserveSnapshot)
      eventPlanner._taskListSteps = eventPlanner._taskListSourceTasks
      return true
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(eventPlanner.CaptureOpenTradeSkill("TRADE_SKILL_SHOW"))
      Harness.assertTrue(eventPlanner.RecipeCatalog.IsKnown(3498))
      Harness.assertEqual(1, refreshCalls)
      Harness.assertEqual(0, #eventPlanner._taskListSupplementalTasks)
      Harness.assertEqual(1, #eventPlanner._taskListSourceTasks)
      Harness.assertEqual(unrelated, eventPlanner._taskListSourceTasks[1])
      Harness.assertEqual(1, #eventPlanner._taskListSteps)
      Harness.assertEqual(unrelated, eventPlanner._taskListSteps[1])
    end)

    eventPlanner.RecipeCatalog.ReadOpenTradeSkill = oldRead
    taskExplorer.GetRecipeVendorTasks = oldGetRecipeVendorTasks
    eventPlanner.TaskExplorer = oldTaskExplorer
    eventPlanner.SetTaskListOrdering = oldSetOrdering
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task-list current route plan sort consumes without rebuilding", function()
    local game = fixtures.FakeWoWClient.new()
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    local sourceTasks = {
      { routeKey = "source-task", kind = "objective", points = {} },
    }
    local oldSupplementalTasks = planner._taskListSupplementalTasks
    planner._taskListMode = true
    planner._taskListSourceTasks = sourceTasks
    local plannedStep = { routeKey = "planned-task", kind = "objective" }
    local recipeTask = {
      routeKey = "recipe-vendor:1434|3498|12164|Vharr",
      kind = "recipeVendorReminder",
      recipeID = 3498,
      point = { c = 0, x = 20, y = 10 },
      routeCandidates = { { c = 0, x = 20, y = 10 } },
    }
    planner._taskListSupplementalTasks = { recipeTask }
    local oldGetCurrentPlan = planner.RouteAnalysis.GetCurrentPlan
    local oldBuildRoute = planner.RouteAnalysis.BuildRoute
    local oldLoadTaskList = planner.LoadTaskList
    local searchCalls, reloadCalls = 0, 0
    planner.RouteAnalysis.GetCurrentPlan = function()
      return { steps = { plannedStep } }
    end
    planner.RouteAnalysis.BuildRoute = function()
      searchCalls = searchCalls + 1
      return false, "sort must not start a search"
    end
    planner.LoadTaskList = function()
      reloadCalls = reloadCalls + 1
      return true
    end
    local ok, failure = pcall(function()
      local started, reason = planner.SetTaskListOrdering("path")
      Harness.assertTrue(started, tostring(reason))
      Harness.assertEqual(0, searchCalls)
      Harness.assertEqual(0, reloadCalls)
      Harness.assertEqual("path", settings.taskListOrdering)
      Harness.assertTrue(planner._taskListMode)
      Harness.assertTrue(planner._taskListPathActive)
      Harness.assertEqual(plannedStep, planner._taskListSteps[1])
      Harness.assertEqual(recipeTask, planner._taskListSteps[2])
      Harness.assertEqual(1, #planner.RouteAnalysis.GetCurrentPlan().steps,
        "supplemental reminders must not mutate the actual route plan")
      Harness.assertNil(planner._taskListOrderingJob)
    end)
    planner.RouteAnalysis.GetCurrentPlan = oldGetCurrentPlan
    planner.RouteAnalysis.BuildRoute = oldBuildRoute
    planner.LoadTaskList = oldLoadTaskList
    planner._taskListSupplementalTasks = oldSupplementalTasks
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("lowest 40 quest filter preserves selected path tasks", function()
    local game = fixtures.FakeWoWClient.new()
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "path",
      taskListLowest40Levels = true,
    })
    local tasks = {}
    for questID = 1, 41 do
      tasks[#tasks + 1] = {
        kind = "objective",
        questID = questID,
        questLevel = questID,
        routeKey = "quest:" .. tostring(questID),
        point = { c = 0, x = questID, y = 0 },
      }
    end
    local nonQuestTask = {
      kind = "classSkill",
      routeKey = "class-skill",
      point = { c = 0, x = 50, y = 0 },
    }
    tasks[#tasks + 1] = nonQuestTask
    planner._taskListMode = true
    planner._taskListSourceTasks = tasks
    planner.RouteAnalysis.GetCurrentPlan = function()
      return { steps = tasks }
    end

    local started, reason = planner.SetTaskListOrdering("path", true)
    Harness.assertTrue(started, tostring(reason))
    Harness.assertEqual(41, #planner._taskListSteps)
    Harness.assertEqual(nonQuestTask, planner._taskListSteps[#planner._taskListSteps])
    Harness.assertEqual(41, #planner._taskListEdges)
    for _, task in ipairs(planner._taskListSteps) do
      Harness.assertFalse(task.questID == 41,
        "the 41st quest must not remain in the path task list")
    end
    Harness.assertEqual("path", settings.taskListOrdering)
  end)

  Harness.test("switching from route-plan to nearest builds from the loaded snapshot", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "path",
    })
    planner._taskListMode = true
    planner.WorldContext.Player = function() return { c = 0, x = 0, y = 0 } end
    planner.WorldContext.CaptureTravel = function() return {} end
    local modelBuilds = 0
    planner.TravelTimeModel.Build = function()
      modelBuilds = modelBuilds + 1
      return {
        travelTime = function(from, to) return math.abs(from.x - to.x) end,
        travelPath = function() return {} end,
      }
    end
    local nearTask = {
      routeKey = "near-task", kind = "objective", questID = 1,
      points = { { c = 0, x = 10, y = 0 } },
    }
    local farTask = {
      routeKey = "far-task", kind = "objective", questID = 2,
      points = { { c = 0, x = 100, y = 0 } },
    }
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID) or {}) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    local snapshot = {
      tasks = { farTask, nearTask },
      taskListSeedTasks = { farTask, nearTask },
      filters = filters,
      planningContext = {
        goalState = { level = 10, flightPathStatuses = {} },
        settings = planner.RoutePlannerInputSnapshot.ComparableSettingsSnapshot(settings),
      },
    }
    planner.RoutePlannerInputSnapshot.Set(snapshot, false)
    local sourceTasks = { farTask, nearTask }
    planner._taskListMode = true
    planner._taskListSourceTasks = sourceTasks
    planner._taskListSteps = sourceTasks
    planner._taskListTravelTime = nil
    local originalLoadTaskList = planner.LoadTaskList
    local loadCalls = 0
    planner.LoadTaskList = function()
      loadCalls = loadCalls + 1
      return false, "ordering must not reload task data"
    end

    local started, reason = planner.SetTaskListOrdering("nearest", true)
    Harness.assertTrue(started, tostring(reason))
    Harness.assertEqual("nearest", settings.taskListOrdering)
    while game:RunNextTimer() do end
    Harness.assertEqual(0, loadCalls,
      "ordering must reuse the loaded task snapshot instead of recollecting sources")
    Harness.assertEqual(1, modelBuilds,
      "the travel model is built independently from loaded task data")
    Harness.assertEqual(sourceTasks, planner._taskListSourceTasks)
    Harness.assertEqual(snapshot, planner.RoutePlannerInputSnapshot.Get())
    Harness.assertTrue(type(planner._taskListTravelTime) == "function",
      "the switched ordering must publish its newly built travel model")
    Harness.assertEqual("near-task", planner._taskListSteps[1].routeKey,
      "nearest ordering must use the model without reloading task data")
    planner.LoadTaskList = originalLoadTaskList
  end)

  Harness.test("current route plan sort without a plan keeps tasks and reports missing plan", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    local sourceTask = { routeKey = "source-task", kind = "objective" }
    planner._taskListMode = true
    planner._taskListSourceTasks = { sourceTask }
    local oldGetCurrentPlan = planner.RouteAnalysis.GetCurrentPlan
    planner.RouteAnalysis.GetCurrentPlan = function()
      return nil, "No route plan has been generated."
    end
    local ok, failure = pcall(function()
      local selected, reason = planner.SetTaskListOrdering("path", true)
      Harness.assertTrue(selected, tostring(reason))
      Harness.assertEqual("path", settings.taskListOrdering)
      Harness.assertFalse(planner._taskListPathActive)
      Harness.assertEqual(sourceTask, planner._taskListSteps[1])
    end)
    planner.RouteAnalysis.GetCurrentPlan = oldGetCurrentPlan
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("nearest task list publishes canonical rows with quest estimates", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "nearest",
      taskListEstimateActivityTime = false,
    })
    planner._taskListMode = true
    local canonicalTask = {
      kind = "objective",
      questID = 42,
      routeKey = "quest-42-objective",
      points = { { c = 0, x = 10, y = 0 } },
    }
    planner._taskListSourceTasks = { canonicalTask }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end
    local ok, failure = pcall(function()
      local started, reason = planner.SetTaskListOrdering("nearest")
      Harness.assertTrue(started, tostring(reason))
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertNil(planner._taskListOrderingJob)
      Harness.assertTrue(type(planner._taskListSteps) == "table")
      Harness.assertEqual("quest-42-objective", planner._taskListSteps[1].routeKey)
      Harness.assertEqual(canonicalTask, planner._taskListSteps[1],
        "the order contains the canonical task record, not a row copy")
      if planner._taskListQuestCompletionJob then
        Harness.assertTrue(game:RunNextTimer())
        Harness.assertNil(planner._taskListQuestCompletionJob)
      end
      Harness.assertEqual(10, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedQuestCompletionSeconds"))
      Harness.assertNil(canonicalTask.estimatedQuestCompletionSeconds,
        "estimates must not be written onto source task records")
      Harness.assertEqual(10, planner.TaskListEstimates.Get(
        canonicalTask, "estimatedQuestCompletionSeconds"))
      Harness.assertNotNil(planner._taskListQuestCompletionCache)
      Harness.assertEqual("nearest", settings.taskListOrdering)
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("navigation follows every task-list top unless manually pinned", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "nearest",
      taskListEstimateActivityTime = false,
    })
    local goals = {}
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function(self, point)
        goals[#goals + 1] = point
        self.goal = point
        return true
      end,
      ShowRoute = function(self, index, userSelected)
        self.selectedIndex, self.userSelected = index, userSelected
      end,
    } })
    settings.routeDisplays.mapWiseRoute = true
    local objectiveMarkers, removedMarkers = {}, {}
    local trackerObjective = {
      NativeIndex = 5,
      Completed = false,
      enrichment = {
        spawnList = {
          {
            Id = 987,
            Name = "Felbeast",
            Spawns = {
              [1] = {
                { 10, 20 },
                { 30, 40 },
              },
            },
          },
        },
      },
    }
    local modules = {
      TrackerData = {
        GetQuest = function(questID)
          if questID ~= 1 then return nil end
          return { Objectives = { trackerObjective } }
        end,
      },
      QuestieMap = {
        DrawManualIcon = function(_, data, areaID, x, y, markerType)
          objectiveMarkers[#objectiveMarkers + 1] = {
            data = data, areaID = areaID, x = x, y = y, markerType = markerType,
          }
          return {}, {}
        end,
        UnloadManualFrames = function(_, id, markerType)
          removedMarkers[#removedMarkers + 1] = { id = id, markerType = markerType }
        end,
      },
      Phasing = {
        IsSpawnVisible = function() return true end,
      },
    }
    planner.Ports.Set("questie", {
      ImportModule = function(_, name) return modules[name] end,
    })
    local nearTask = {
      kind = "objective",
      questID = 1,
      questObjectiveIndex = 5,
      questTitle = "Felbeast Hunt",
      objectiveText = "Kill Felbeasts",
      routeKey = "near-task",
      points = { { c = 0, x = 10, y = 0 } },
    }
    local farTask = {
      kind = "objective",
      questID = 2,
      routeKey = "far-task",
      points = { { c = 0, x = 100, y = 0 } },
    }
    planner._taskListMode = true
    planner._taskListSourceTasks = { farTask, nearTask }
    planner._taskListSteps = { farTask, nearTask }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end

    local started, reason = planner.SetTaskListOrdering("nearest")
    Harness.assertTrue(started, tostring(reason))
    while game:RunNextTimer() do end
    Harness.assertEqual(1, #goals,
      "automatic navigation should be active without a setting")
    Harness.assertEqual(10, goals[1].x,
      "navigation should target the task promoted to the top")
    Harness.assertEqual(0, #objectiveMarkers,
      "automatic tracking should not show manual objective markers")

    started, reason = planner.SetTaskListOrdering("nearest")
    Harness.assertTrue(started, tostring(reason))
    while game:RunNextTimer() do end
    Harness.assertEqual(1, #goals,
      "reordering with the same stable top task must not retarget")

    planner._taskListSteps = { farTask, nearTask }
    planner.AutoTrackTaskListTop(nearTask, farTask)
    Harness.assertEqual(2, #goals,
      "a changed top task in any ordering mode must update navigation")
    Harness.assertEqual(100, goals[#goals].x)

    planner._taskListSteps = { farTask, nearTask }
    local toggled, manual, message =
      planner.Navigation.ToggleTask(nearTask, 2)
    Harness.assertTrue(toggled, message)
    Harness.assertTrue(manual)
    Harness.assertEqual(10, goals[#goals].x)
    Harness.assertEqual(2, #objectiveMarkers,
      "manual tracking should show every Questie spawn location")
    local coordinates = {}
    for _, marker in ipairs(objectiveMarkers) do
      coordinates[tostring(marker.x) .. ":" .. tostring(marker.y)] = true
      Harness.assertEqual(1, marker.areaID)
      Harness.assertEqual("Felbeast", marker.data.Name)
      Harness.assertTrue(type(marker.markerType) == "string"
        and marker.markerType ~= "any")
    end
    Harness.assertTrue(coordinates["10:20"])
    Harness.assertTrue(coordinates["30:40"])
    planner._taskListSteps = { nearTask, farTask }
    planner.AutoTrackTaskListTop(farTask, nearTask)
    Harness.assertEqual(3, #goals,
      "automatic top changes must not override a manual pin")

    toggled, manual, message = planner.Navigation.ToggleTask(nearTask, 1)
    Harness.assertTrue(toggled, message)
    Harness.assertFalse(manual)
    Harness.assertNil(planner.Navigation.manualRouteKey)
    Harness.assertEqual(1, #removedMarkers,
      "returning to automatic tracking should remove ToDoTracker's markers")
    Harness.assertEqual(987, removedMarkers[1].id)
    Harness.assertEqual(objectiveMarkers[1].markerType,
      removedMarkers[1].markerType)
    planner._taskListSteps = { farTask, nearTask }
    planner.AutoTrackTaskListTop(nearTask, farTask)
    Harness.assertEqual(100, goals[#goals].x,
      "clicking the pinned task again restores automatic top tracking")

    planner._taskListSteps = { nearTask, farTask }
    toggled, manual, message = planner.Navigation.ToggleTask(farTask, 2)
    Harness.assertTrue(toggled, message)
    Harness.assertTrue(manual)
    local unroutableTop = {
      kind = "objective",
      routeKey = "unroutable-top",
    }
    planner._taskListSteps = { unroutableTop, farTask }
    toggled, manual, message = planner.Navigation.ToggleTask(farTask, 2)
    Harness.assertTrue(toggled, message)
    Harness.assertFalse(manual)
    Harness.assertNil(planner.Navigation.manualRouteKey,
      "an unroutable automatic top must not restore the manual pin")
    Harness.assertStringContains(message,
      "no valid MapWise world coordinates")
  end)

  Harness.test("manual tracking a nested task highlights its ancestor path and retargets", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "nearest",
      taskListEstimateActivityTime = false,
    })
    settings.routeDisplays.mapWiseRoute = true
    local goals = {}
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function(self, point)
        goals[#goals + 1] = point
        self.goal = point
        return true
      end,
      ShowRoute = function() end,
    } })
    local parent = {
      kind = "objective",
      questID = 71,
      routeKey = "manual-parent",
      point = { c = 0, x = 10, y = 0 },
    }
    local child = {
      kind = "objective",
      questID = 71,
      routeKey = "manual-child",
      parentRouteKey = parent.routeKey,
      point = { c = 0, x = 20, y = 0 },
    }
    local grandchild = {
      kind = "craft",
      questID = 71,
      routeKey = "manual-grandchild",
      parentRouteKey = child.routeKey,
      point = { c = 0, x = 30, y = 0 },
    }
    planner._taskListMode = true
    planner._taskListSteps = { parent, child, grandchild }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end

    local toggled, manual, message =
      planner.Navigation.ToggleTask(grandchild, 3)
    Harness.assertTrue(toggled, tostring(message))
    Harness.assertTrue(manual)
    Harness.assertTrue(planner.Navigation.IsManualTaskSelected(parent))
    Harness.assertTrue(planner.Navigation.IsManualTaskSelected(child))
    Harness.assertTrue(planner.Navigation.IsManualTaskSelected(grandchild))
    Harness.assertEqual(30, goals[#goals].x)

    grandchild.point = { c = 0, x = 45, y = 0 }
    planner.AutoTrackTaskListTop(parent, child)
    Harness.assertEqual(45, goals[#goals].x,
      "a manually pinned branch should follow its updated target point")

    toggled, manual, message = planner.Navigation.ToggleTask(grandchild, 3)
    Harness.assertTrue(toggled, tostring(message))
    Harness.assertFalse(manual)
    Harness.assertNil(planner.Navigation.manualRouteKey)
    Harness.assertFalse(planner.Navigation.IsManualTaskSelected(grandchild))
  end)

  Harness.test("manual source substeps stay selected without using another step's location", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "nearest",
      taskListEstimateActivityTime = false,
    })
    settings.routeDisplays.mapWiseRoute = true
    local goals = {}
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function(self, point)
        goals[#goals + 1] = point
        self.goal = point
        return true
      end,
      ShowRoute = function() end,
    } })
    local root = {
      kind = "objective",
      questID = 72,
      routeKey = "manual-source-parent",
      point = { c = 0, x = 5, y = 0 },
    }
    local option = {
      category = "crafting",
      title = "Craft Massive Axe",
      point = { c = 0, x = 30, y = 0 },
      steps = {
        { category = "farming", label = "Gather the ore",
          point = { c = 0, x = 20, y = 0 } },
        { category = "crafting", label = "Craft the axe" },
      },
    }
    planner._taskListMode = true
    planner._taskListSteps = { root }
    planner._taskListEdges = { sourceOptions = { { option } } }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end

    local toggled, manual, message =
      planner.Navigation.ToggleSourceOption(root, 1, option, 2)
    Harness.assertTrue(toggled, tostring(message))
    Harness.assertTrue(manual)
    Harness.assertTrue(planner.Navigation.IsManualTaskSelected(root))
    Harness.assertTrue(planner.Navigation.IsManualSourceSelected(
      root, "crafting", 2))
    Harness.assertEqual(0, #goals,
      "a selected craft step without a location must not fall back to its parent, option, or sibling")

    planner.AutoTrackTaskListTop(nil, root)
    Harness.assertEqual(0, #goals,
      "an unlocated manual branch should not retry or select another target")

    option.steps[2].point = { c = 0, x = 40, y = 0 }
    planner.AutoTrackTaskListTop(nil, root)
    Harness.assertEqual(40, goals[#goals].x,
      "the pinned substep should become navigable when its own point appears")

    toggled, manual, message =
      planner.Navigation.ToggleSourceOption(root, 1, option, 2)
    Harness.assertTrue(toggled, tostring(message))
    Harness.assertFalse(manual)
    Harness.assertNil(planner.Navigation.manualRouteKey)
    Harness.assertEqual(5, goals[#goals].x,
      "clearing the manual source should return to automatic task tracking")
  end)

  Harness.test("automatic navigation skips visible future tasks", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "travel",
    })
    settings.routeDisplays.mapWiseRoute = true
    local goals = {}
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function(self, point)
        goals[#goals + 1] = point
        self.goal = point
        return true
      end,
      ShowRoute = function() end,
    } })
    local futureQuest = {
      kind = "objective",
      routeKey = "future-quest",
      futureQuestStage = true,
      point = { c = 0, x = 5, y = 0 },
    }
    local futureRecipe = {
      kind = "recipeAcquisition",
      routeKey = "future-recipe",
      status = "future",
      point = { c = 0, x = 10, y = 0 },
    }
    local currentTask = {
      kind = "objective",
      routeKey = "current-task",
      point = { c = 0, x = 20, y = 0 },
    }
    planner._taskListMode = true
    planner._taskListSteps = { futureQuest, futureRecipe, currentTask }

    Harness.assertEqual(3, planner.Navigation.AutomaticStepIndex())
    planner.AutoTrackTaskListTop(nil, currentTask)
    Harness.assertEqual(20, goals[#goals].x)

    settings.nearestHideFuture = false
    Harness.assertTrue(planner.Navigation.IsTaskListStepVisible(
      futureQuest, settings))
    Harness.assertTrue(planner.Navigation.IsTaskListStepVisible(
      futureRecipe, settings))
    Harness.assertEqual(3, planner.Navigation.AutomaticStepIndex(),
      "showing future rows must not change the automatic task target")
    local goalCount = #goals
    planner.AutoTrackTaskListTop(currentTask, futureQuest)
    Harness.assertEqual(goalCount, #goals,
      "filter changes should not retarget navigation when the next actionable task is unchanged")
    Harness.assertEqual(20, goals[#goals].x)

    local recipeLearn = {
      kind = "recipeLearn",
      routeKey = "recipe-learn",
      status = "future",
      point = { c = 0, x = 5, y = 0 },
    }
    local recipeAcquisition = {
      kind = "recipeAcquisition",
      routeKey = "recipe-have-plans",
      parentRouteKey = recipeLearn.routeKey,
      status = "available",
      point = { c = 0, x = 10, y = 0 },
    }
    planner._taskListSteps = { recipeLearn, recipeAcquisition }
    settings.nearestHideFuture = true
    Harness.assertEqual(2, planner.Navigation.AutomaticStepIndex())
    planner.AutoTrackTaskListTop(currentTask, recipeAcquisition)
    Harness.assertEqual(10, goals[#goals].x,
      "the current acquisition child remains the navigation target")

    settings.nearestHideFuture = false
    Harness.assertTrue(planner.Navigation.IsTaskListStepVisible(
      recipeLearn, settings))
    Harness.assertEqual(2, planner.Navigation.AutomaticStepIndex(),
      "showing the Learn parent must not make it the automatic target")
    goalCount = #goals
    planner.AutoTrackTaskListTop(recipeAcquisition, recipeLearn)
    Harness.assertEqual(goalCount, #goals)
    Harness.assertEqual(10, goals[#goals].x)
  end)

  Harness.test("automatic navigation follows the first visible task-list row", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "travel",
      nearestHideOtherOptions = false,
    })
    settings.routeDisplays.mapWiseRoute = true
    local goals = {}
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function(self, point)
        goals[#goals + 1] = point
        self.goal = point
        return true
      end,
      ShowRoute = function() end,
    } })
    local hiddenCraftRow = {
      kind = "craftReagent",
      routeKey = "hidden-aquamarine",
      point = { c = 0, x = 1, y = 0 },
    }
    local visibleObjective = {
      kind = "objective",
      routeKey = "visible-objective",
      point = { c = 0, x = 20, y = 0 },
    }
    planner._taskListMode = true
    planner._taskListSteps = { hiddenCraftRow, visibleObjective }

    Harness.assertEqual(2, planner.Navigation.AutomaticStepIndex(),
      "hidden craft alternatives must not become the automatic target")
    planner.AutoTrackTaskListTop(nil, hiddenCraftRow)
    Harness.assertEqual(20, goals[#goals].x,
      "automatic navigation should point at the first visible task")

    settings.nearestHideOtherOptions = true
    planner.AutoTrackTaskListTop(hiddenCraftRow, hiddenCraftRow)
    Harness.assertEqual(1, planner.Navigation.AutomaticStepIndex())
    Harness.assertEqual(1, goals[#goals].x,
      "showing craft rows makes the first craft task navigable")
  end)

  Harness.test("task-list progress events update the canonical row shown by its order", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    local task = {
      kind = "objective",
      questID = 42,
      questObjectiveIndex = 1,
      objectiveCurrent = 0,
      objectiveRequired = 2,
      routeKey = "quest-42-objective",
    }
    local projection = planner.RouteSourceCache.CloneRoute(task)
    projection._taskListSourceTask = task
    projection._taskListSourceIndex = 1
    projection.point = { c = 0, x = 10, y = 0 }
    projection.estimatedTravelSeconds = 10
    projection.estimatedTotalSeconds = 10
    local ordered, orderError = planner.TaskListOrdering.CommitTaskListOrder(
      { projection }, { task })
    Harness.assertTrue(type(ordered) == "table", tostring(orderError))
    Harness.assertEqual(task, ordered[1])

    planner.RouteActionConfirmation.ApplyQuestProgressToTaskList({ task }, {
      objectives = {{
        questID = 42,
        objectiveID = 1,
        current = { numFulfilled = 1, numRequired = 2, text = "Progress" },
      }},
      quests = {},
    }, { 1 })
    Harness.assertEqual(1, ordered[1].objectiveCurrent,
      "the ordered reference sees the event's canonical-record mutation")
  end)

  Harness.test("quest completion estimates cancel when task ordering changes", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "nearest",
      taskListEstimateActivityTime = false,
    })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      {
        kind = "objective",
        questID = 43,
        routeKey = "quest-43-objective",
        points = { { c = 0, x = 10, y = 0 } },
      },
    }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.SetTaskListOrdering("nearest"))
      Harness.assertTrue(game:RunNextTimer())
      local estimateJob = planner._taskListQuestCompletionJob
      Harness.assertNotNil(estimateJob)

      Harness.assertTrue(planner.SetTaskListOrdering("time"))
      Harness.assertTrue(estimateJob.cancelRequested)
      Harness.assertTrue(estimateJob.completed)
      Harness.assertNil(planner._taskListQuestCompletionJob)
      while game:RunNextTimer() do end
      Harness.assertNil(planner._taskListOrderingJob)
      Harness.assertEqual("time", settings.taskListOrdering)
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task-list ordering selects time to complete", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    local orderingLogs = {}
    local oldLogDiagnostic = planner.LogDiagnostic
    planner.LogDiagnostic = function(source, message)
      if source == "Task list ordering" then
        orderingLogs[#orderingLogs + 1] = tostring(message)
      end
      return true
    end
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      {
        routeKey = "near-slow", estimatedTaskSeconds = 100,
        points = { { c = 0, x = 1, y = 0 } },
      },
      {
        routeKey = "far-fast", estimatedTaskSeconds = 1,
        points = { { c = 0, x = 50, y = 0 } },
      },
    }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end
    local requestedAt = planner.RouteEventTraceState.NowMilliseconds()
    local refreshTrace = {
      requestedAt = requestedAt - 4,
      callbackStartedAt = requestedAt - 2,
      triggers = { "QUEST_LOG_UPDATE" },
    }
    local ok, failure = pcall(function()
      local started, reason = planner.SetTaskListOrdering("time", nil, nil, refreshTrace)
      Harness.assertTrue(started, tostring(reason))
      for _ = 1, 16 do
        if not planner._taskListOrderingJob then break end
        Harness.assertTrue(game:RunNextTimer())
      end
      Harness.assertNil(planner._taskListOrderingJob)
      Harness.assertEqual("far-fast", planner._taskListSteps[1].routeKey)
      Harness.assertEqual(51, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedTotalSeconds"))
      local logText = table.concat(orderingLogs, "\n")
      Harness.assertStringContains(logText, "Started mode=time")
      Harness.assertStringContains(logText, "estimating quest completion times")
      Harness.assertStringContains(logText, "ordering eligible tasks")
      Harness.assertStringContains(logText, "Completed mode=time")
      Harness.assertStringContains(logText, "Breakdown mode=time")
      Harness.assertStringContains(logText, "Slowest candidate estimate:")
      Harness.assertStringContains(logText, "Slowest travel-time call:")
      Harness.assertStringContains(logText, "2 entries, 2 point checks")
      Harness.assertStringContains(logText, "2 pushes, 2 pops, 1 comparisons")
      Harness.assertStringContains(logText,
        "Event-driven task-list refresh completed: trigger=QUEST_LOG_UPDATE")
      Harness.assertStringContains(logText, "queue=")
      Harness.assertStringContains(logText, "prepare=")
      Harness.assertStringContains(logText, "startupWait=")
      Harness.assertStringContains(logText, "endToEnd=")
    end)
    planner.LogDiagnostic = oldLogDiagnostic
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("time and chain ordering keep completed quest steps with their quest", function()
    local game = fixtures.FakeWoWClient.new()
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({})
    local origin = { c = 0, x = 0, y = 0 }
    local tasks = {
      {
        kind = "objective", questID = 101, routeKey = "quest-completed",
        questObjectiveIndex = 1, objectiveSatisfied = true,
        points = { { c = 0, x = 9, y = 0 } },
      },
      {
        kind = "objective", questID = 101, routeKey = "quest-active",
        questObjectiveIndex = 2,
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "objective", questID = 101, routeKey = "quest-future",
        questObjectiveIndex = 3, futureQuestStage = true,
        points = { { c = 0, x = 20, y = 0 } },
      },
      {
        kind = "objective", questID = 202, routeKey = "quick-quest",
        points = { { c = 0, x = 1, y = 0 } },
      },
    }
    local function travelTime(from, to)
      return math.abs(from.x - to.x)
    end
    for _, ordering in ipairs({ "time", "chain" }) do
      local ordered, errorMessage =
        planner.TaskListOrdering.BuildNearestTaskList(
          tasks, origin, travelTime, ordering, nil, {
            includeActivityTime = false,
            includeCompletedRows = true,
          })
      Harness.assertTrue(type(ordered) == "table", tostring(errorMessage))
      Harness.assertEqual(4, #ordered)
      Harness.assertEqual("quick-quest", ordered[1].routeKey)
      Harness.assertEqual("quest-completed", ordered[2].routeKey)
      Harness.assertEqual("quest-active", ordered[3].routeKey)
      Harness.assertEqual("quest-future", ordered[4].routeKey)
      local estimateField = ordering == "time"
        and "estimatedQuestCompletionSeconds"
        or "estimatedQuestChainCompletionSeconds"
      Harness.assertEqual(ordered[3][estimateField], ordered[2][estimateField])
      Harness.assertEqual(ordered[3][estimateField], ordered[4][estimateField])
    end

    local interleavedTasks = {
      {
        kind = "objective", questID = 303, routeKey = "same-quest-active",
        questObjectiveIndex = 1, points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "objective", questID = 404, routeKey = "other-quest",
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "objective", questID = 303, routeKey = "same-quest-completed",
        questObjectiveIndex = 2, objectiveSatisfied = true,
        points = { { c = 0, x = 9, y = 0 } },
      },
    }
    for _, ordering in ipairs({ "time", "chain" }) do
      local ordered, errorMessage = planner.TaskListOrdering.BuildNearestTaskList(
        interleavedTasks, origin, travelTime, ordering, nil, {
          includeActivityTime = false,
          includeCompletedRows = true,
        })
      Harness.assertTrue(type(ordered) == "table", tostring(errorMessage))
      Harness.assertEqual("same-quest-active", ordered[1].routeKey)
      Harness.assertEqual("same-quest-completed", ordered[2].routeKey,
        "a completed row stays with its quest when completion ranks tie")
      Harness.assertEqual("other-quest", ordered[3].routeKey)
    end
  end)

  Harness.test("time ordering reuses selected task locations", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({})
    local task = {
      kind = "objective", questID = 101, routeKey = "quest-objective",
      points = {
        { c = 0, x = 10, y = 0 },
        { c = 0, x = 20, y = 0 },
      },
    }
    planner._taskListMode = true
    planner._taskListSourceTasks = { task }
    local function travel(from, to)
      return math.abs(from.x - to.x)
    end
    planner._taskListTravelTime = travel
    local origin = { c = 0, x = 0, y = 0 }
    local previousSteps, _, completionByQuest, completionRoutes =
      planner.TaskListOrdering.BuildNearestTaskList(
        planner._taskListSourceTasks, origin, travel, "nearest")
    planner.SaveTaskListQuestCompletionCache(
      planner._taskListSourceTasks, origin, travel,
      completionByQuest, completionRoutes)
    local selectedPoint = previousSteps[1].point
    planner._taskListSteps = planner.TaskListOrdering.CommitTaskListOrder(
      previousSteps, planner._taskListSourceTasks)
    planner._taskListOrderTravelTime = travel
    local orderingLogs = {}
    local oldLogDiagnostic = planner.LogDiagnostic
    planner.LogDiagnostic = function(source, message)
      if source == "Task list ordering" then
        orderingLogs[#orderingLogs + 1] = tostring(message)
      end
      return true
    end
    local ok, failure = pcall(function()
      local started, reason = planner.SetTaskListOrdering("time")
      Harness.assertTrue(started, tostring(reason))
      for _ = 1, 16 do
        if not planner._taskListOrderingJob then break end
        Harness.assertTrue(game:RunNextTimer())
      end
      Harness.assertNil(planner._taskListOrderingJob)
      Harness.assertEqual(1, #planner._taskListSteps)
      Harness.assertEqual(selectedPoint, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "point"))
      Harness.assertStringContains(table.concat(orderingLogs, "\n"),
        "1 entries, 1 point checks, 1 reused locations")
    end)
    planner.LogDiagnostic = oldLogDiagnostic
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("movement re-sorts after crossing the 20-yard threshold", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "travel",
      taskListRecalculateTravelAfterMovement = true,
    })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "moving-task", points = { { c = 0, x = 30, y = 0 } } },
    }
    planner._taskListTravelTime = function(from, to) return math.abs(from.x - to.x) end
    local originalOrdering = planner.SetTaskListOrdering
    local orderingCalls = 0
    planner.SetTaskListOrdering = function(...)
      orderingCalls = orderingCalls + 1
      return originalOrdering(...)
    end
    local ok, failure = pcall(function()
      Harness.assertTrue(planner.SetTaskListOrdering("travel"))
      while game:RunNextTimer() do end
      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      game.worldPosition = { c = 0, x = 19, y = 0 }
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual(1, orderingCalls,
        "movement below the threshold does not re-sort")
      game.worldPosition = { c = 0, x = 20, y = 0 }
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual(2, orderingCalls,
        "reaching the threshold starts the selected ordering")
      planner.HandleAddonEvent("PLAYER_STOPPED_MOVING")
      while game:RunNextTimer() do end
      Harness.assertEqual(10, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedTravelSeconds"))
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("current route movement refreshes estimates without changing its order", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    game.position.mapID = 300
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "path",
      taskListRecalculateTravelAfterMovement = true,
      taskListThisZoneOnly = true,
    })
    local routeSteps = {
      { routeKey = "route-first", kind = "objective",
        point = { c = 0, x = 30, y = 0, zone = "300" } },
      { routeKey = "route-second", kind = "turnin",
        point = { c = 0, x = 80, y = 0, zone = "300" } },
      { routeKey = "route-hidden", kind = "objective",
        point = { c = 0, x = 100, y = 0, zone = "301" } },
    }
    local snapshot = { planningContext = {} }
    local oldPlan = planner.RouteAnalysis.GetCurrentPlan
    local oldSnapshot = planner.RoutePlannerInputSnapshot
    local oldStartTravelModel = planner._startTaskListTravelModel
    local oldSetOrdering = planner.SetTaskListOrdering
    local modelBuilds, orderingCalls = 0, 0
    planner.RouteAnalysis.GetCurrentPlan = function()
      return { steps = routeSteps }
    end
    planner.RoutePlannerInputSnapshot = {
      Get = function() return snapshot end,
    }
    planner._startTaskListTravelModel = function(_, onStarted, onComplete)
      modelBuilds = modelBuilds + 1
      local job = {}
      planner._taskListTravelModelJob = job
      if type(onStarted) == "function" then onStarted(job) end
      planner._taskListTravelModelJob = nil
      onComplete(job, function(from, to)
        return math.abs(from.x - to.x)
      end, nil, nil, nil)
      return job
    end
    planner.SetTaskListOrdering = function(...)
      orderingCalls = orderingCalls + 1
      return oldSetOrdering(...)
    end
    planner._taskListMode = true
    planner._taskListPathActive = true
    planner._taskListSourceTasks = routeSteps
    planner._taskListSteps = routeSteps
    planner._taskListTravelTime = nil
    planner.EnsureTaskListMovementEvents()

    local ok, failure = pcall(function()
      Harness.assertNil(planner.TaskListEstimates.GetCurrent(
        routeSteps[1], "estimatedTravelSeconds"),
        "the plan's original route-leg estimate is not a player-distance estimate")
      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      game.worldPosition = { c = 0, x = 25, y = 0 }
      Harness.assertTrue(game:RunNextTimer(),
        "crossing the movement threshold starts a path estimate")
      Harness.assertEqual(1, modelBuilds,
        "path distance estimates build the travel model on demand")
      planner.HandleAddonEvent("PLAYER_STOPPED_MOVING")
      while game:PendingTimerCount() > 0 do
        Harness.assertTrue(game:RunNextTimer(),
          "the estimate worker should finish its queued slices")
      end

      Harness.assertEqual(routeSteps, planner._taskListSteps,
        "the selected plan remains the task-list order")
      Harness.assertEqual("route-first,route-second,route-hidden", table.concat({
        planner._taskListSteps[1].routeKey,
        planner._taskListSteps[2].routeKey,
        planner._taskListSteps[3].routeKey,
      }, ","))
      Harness.assertEqual(0, orderingCalls,
        "movement estimates must not invoke a Task List reorder")
      Harness.assertEqual(5, planner.TaskListEstimates.GetCurrent(
        routeSteps[1], "estimatedTravelSeconds"))
      Harness.assertEqual(55, planner.TaskListEstimates.GetCurrent(
        routeSteps[2], "estimatedTravelSeconds"))
      Harness.assertEqual(30, planner.TaskListEstimates.GetCurrent(
        routeSteps[1], "point").x,
        "distance refreshes do not replace the planned task location")
      Harness.assertNil(planner.TaskListEstimates.GetCurrent(
        routeSteps[3], "estimatedTravelSeconds"),
        "the zone filter prevents travel measurements for hidden route tasks")
      Harness.assertTrue(settings.taskListRecalculateTravelAfterMovement)
    end)

    planner.RouteAnalysis.GetCurrentPlan = oldPlan
    planner.RoutePlannerInputSnapshot = oldSnapshot
    planner._startTaskListTravelModel = oldStartTravelModel
    planner.SetTaskListOrdering = oldSetOrdering
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("Task List ordering only receives the lowest 40 quests", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "level",
      taskListLowest40Levels = true,
      taskListEstimateActivityTime = false,
    })
    local tasks = {}
    for questID = 1, 41 do
      tasks[#tasks + 1] = {
        kind = "objective",
        questID = questID,
        questLevel = questID,
        routeKey = "quest:" .. tostring(questID),
        point = { c = 0, x = questID, y = 0 },
      }
    end
    tasks[#tasks + 1] = {
      kind = "availableQuest",
      questID = 1000,
      questLevel = 0,
      routeKey = "quest:future:pickup",
      point = { c = 0, x = 50, y = 0 },
    }
    tasks[#tasks + 1] = {
      kind = "objective",
      plannedForAvailableQuestID = 1000,
      questLevel = 0,
      routeKey = "quest:future:objective",
      point = { c = 0, x = 51, y = 0 },
    }
    tasks[#tasks + 1] = {
      kind = "objective",
      questID = 1001,
      routeKey = "quest:unknown-level",
      point = { c = 0, x = 52, y = 0 },
    }
    tasks[#tasks + 1] = {
      kind = "turnin",
      questID = 1,
      questLevel = 1,
      routeKey = "quest:1:turnin",
      point = { c = 0, x = 53, y = 0 },
    }
    tasks[#tasks + 1] = {
      kind = "classSkill",
      routeKey = "class-skill",
      point = { c = 0, x = 54, y = 0 },
    }
    planner._taskListMode = true
    planner._taskListSourceTasks = tasks
    planner._taskListSteps = tasks
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end

    local originalBuild = planner.TaskListOrdering.BuildNearestTaskList
    local receivedTasks
    planner.TaskListOrdering.BuildNearestTaskList = function(orderingTasks)
      receivedTasks = orderingTasks
      return orderingTasks, nil, {}, {}
    end
    local ok, failure = pcall(function()
      Harness.assertTrue(planner.SetTaskListOrdering(
        "level", true, nil, { preserveSnapshot = true }))
      while game:RunNextTimer() do end
      Harness.assertEqual(46, #tasks,
        "filtering must not mutate the canonical task snapshot")
      Harness.assertEqual(43, #receivedTasks)
      Harness.assertEqual(43, #planner._taskListSteps)
      local retainedQuestIDs = {}
      for _, task in ipairs(planner._taskListSteps) do
        local questID = tonumber(task.questID or task.plannedForAvailableQuestID)
        if questID then retainedQuestIDs[questID] = true end
      end
      Harness.assertTrue(retainedQuestIDs[1000],
        "future pickups count among the 40 quests")
      Harness.assertTrue(retainedQuestIDs[39])
      Harness.assertFalse(retainedQuestIDs[40] == true)
      Harness.assertFalse(retainedQuestIDs[41] == true)
      Harness.assertFalse(retainedQuestIDs[1001] == true)
      Harness.assertTrue(retainedQuestIDs[1])
      Harness.assertTrue((function()
        for _, task in ipairs(planner._taskListSteps) do
          if task.routeKey == "class-skill" then return true end
        end
        return false
      end)(), "non-quest tasks remain in the ordered list")
    end)
    planner.TaskListOrdering.BuildNearestTaskList = originalBuild
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("walking does not recalculate travel by default", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "travel" })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { kind = "objective", routeKey = "moving-task",
        points = { { c = 0, x = 10, y = 0 } } },
    }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end
    Harness.assertFalse(planner.RouteSettings.NormalizeInPlace({})
      .taskListRecalculateTravelAfterMovement)
    Harness.assertTrue(planner.SetTaskListOrdering("travel"))
    while game:RunNextTimer() do end
    local initialEstimate = planner.TaskListEstimates.GetCurrent(
      planner._taskListSteps[1], "estimatedTravelSeconds")
    local originalStart = planner.StartNearestTaskListEstimateRefresh
    local originalOrdering = planner.SetTaskListOrdering
    local refreshCalls, orderingCalls = 0, 0
    planner.StartNearestTaskListEstimateRefresh = function(...)
      refreshCalls = refreshCalls + 1
      return originalStart(...)
    end
    planner.SetTaskListOrdering = function(...)
      orderingCalls = orderingCalls + 1
      return originalOrdering(...)
    end

    local ok, failure = pcall(function()
      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      game.worldPosition = { c = 0, x = 25, y = 0 }
      planner.HandleAddonEvent("PLAYER_STOPPED_MOVING")
      Harness.assertEqual(0, refreshCalls,
        "automatic travel recalculation is disabled by default")
      Harness.assertEqual(0, orderingCalls,
        "movement past 20 yards does not trigger an automatic ordering")
      Harness.assertEqual(initialEstimate,
        planner.TaskListEstimates.GetCurrent(
          planner._taskListSteps[1], "estimatedTravelSeconds"),
        "the travel estimate stays unchanged while recalculation is disabled")
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("walking reorders same-level tasks by refreshed travel estimates", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "level",
      taskListRecalculateTravelAfterMovement = true,
    })
    local tasks = {
      { kind = "objective", routeKey = "near-at-start", questLevel = 10,
        points = { { c = 0, x = 10, y = 0 } } },
      { kind = "objective", routeKey = "near-after-walking", questLevel = 10,
        points = { { c = 0, x = 50, y = 0 } } },
    }
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID) or {}) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    local snapshot = { planningContext = {}, filters = filters }
    local oldSnapshot = planner.RoutePlannerInputSnapshot
    local oldStartTravelModel = planner._startTaskListTravelModel
    local originalOrdering = planner.SetTaskListOrdering
    local modelBuilds, orderingCalls = 0, 0
    planner.RoutePlannerInputSnapshot = {
      Get = function() return snapshot end,
      MatchesSettings = function() return true end,
    }
    planner._startTaskListTravelModel = function(_, onStarted, onComplete)
      modelBuilds = modelBuilds + 1
      local job = { cancelled = false }
      planner._taskListTravelModelJob = job
      if type(onStarted) == "function" then onStarted(job) end
      planner._taskListTravelModelJob = nil
      onComplete(job, function(from, to)
        return math.abs(from.x - to.x)
      end, nil, nil)
      return job
    end
    planner.SetTaskListOrdering = function(...)
      orderingCalls = orderingCalls + 1
      return originalOrdering(...)
    end
    planner._taskListMode = true
    planner._taskListSourceTasks = tasks
    planner._taskListSteps = tasks
    planner._taskListTravelTime = nil

    local ok, failure = pcall(function()
      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      game.worldPosition = { c = 0, x = 40, y = 0 }
      planner.HandleAddonEvent("PLAYER_STOPPED_MOVING")
      while game:PendingTimerCount() > 0 do
        Harness.assertTrue(game:RunNextTimer(),
          "the level-order resort worker should finish its queued slices")
      end

      Harness.assertEqual(1, modelBuilds,
        "level ordering builds the travel model on demand")
      Harness.assertEqual(30, planner.TaskListEstimates.GetCurrent(
        tasks[1], "estimatedTravelSeconds"))
      Harness.assertEqual(10, planner.TaskListEstimates.GetCurrent(
        tasks[2], "estimatedTravelSeconds"))
      Harness.assertEqual("near-after-walking,near-at-start", table.concat({
        planner._taskListSteps[1].routeKey,
        planner._taskListSteps[2].routeKey,
      }, ","),
        "the same-level tie-breaker uses estimates from the new player position")
      Harness.assertTrue(orderingCalls > 0,
        "movement recalculation re-runs the selected level sorter")
    end)

    planner.RoutePlannerInputSnapshot = oldSnapshot
    planner._startTaskListTravelModel = oldStartTravelModel
    planner.SetTaskListOrdering = originalOrdering
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("walking measures only tasks visible after Task List filters", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    game.position.mapID = 300
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "level",
      taskListRecalculateTravelAfterMovement = true,
      nearestHideCompleted = true,
      nearestHideFuture = true,
      taskListThisZoneOnly = true,
      taskListOnlyReadyZones = true,
    })
    local tasks = {
      { kind = "objective", routeKey = "visible-near", questID = 1,
        questLevel = 10, points = { { c = 0, x = 10, y = 0, zone = "300" } } },
      { kind = "objective", routeKey = "ready-other-zone", questID = 2,
        questLevel = 10, points = { { c = 0, x = 20, y = 0, zone = "302" } } },
      { kind = "objective", routeKey = "visible-far", questID = 3,
        questLevel = 10, points = { { c = 0, x = 50, y = 0, zone = "300" } } },
      { kind = "objective", routeKey = "not-ready", questID = 4,
        questLevel = 10, points = { { c = 0, x = 90, y = 0, zone = "301" } } },
      { kind = "objective", routeKey = "future", questID = 5,
        questLevel = 10, futureQuestStage = true,
        points = { { c = 0, x = 5, y = 0, zone = "300" } } },
    }
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID) or {}) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    local snapshot = { planningContext = {}, filters = filters }
    local oldSnapshot = planner.RoutePlannerInputSnapshot
    local oldTaskExplorer = planner.TaskExplorer
    local travelCalls = {}
    planner.RoutePlannerInputSnapshot = {
      Get = function() return snapshot end,
      MatchesSettings = function() return true end,
    }
    planner.TaskExplorer = {
      GetReadyZoneIDs = function(receivedSnapshot)
        Harness.assertEqual(snapshot, receivedSnapshot)
        return { ["300"] = true, ["302"] = true }
      end,
      IsPlannerTaskInReadyZone = function(task, readyZones)
        local function pointIsReady(point)
          return type(point) == "table"
            and readyZones[tostring(point.zone)] == true
        end
        if pointIsReady(task.point) then return true end
        for _, point in ipairs(task.points or {}) do
          if pointIsReady(point) then return true end
        end
        return false
      end,
    }
    planner._taskListMode = true
    planner._taskListSourceTasks = tasks
    planner._taskListSteps = tasks
    planner._taskListTravelTime = function(from, to)
      travelCalls[to.x] = (travelCalls[to.x] or 0) + 1
      return math.abs(from.x - to.x)
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.SetTaskListOrdering("level"))
      while game:RunNextTimer() do end
      local hiddenPositions = {}
      for index, step in ipairs(planner._taskListSteps) do
        if step.routeKey == "ready-other-zone" or step.routeKey == "not-ready"
          or step.routeKey == "future" then
          hiddenPositions[step.routeKey] = index
        end
      end
      travelCalls = {}

      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      game.worldPosition = { c = 0, x = 40, y = 0 }
      planner.HandleAddonEvent("PLAYER_STOPPED_MOVING")
      while game:PendingTimerCount() > 0 do
        Harness.assertTrue(game:RunNextTimer(),
          "the movement-scoped ordering worker should finish its queued slices")
      end

      Harness.assertTrue((travelCalls[10] or 0) > 0,
        "the visible near task is measured from the new player position")
      Harness.assertTrue((travelCalls[50] or 0) > 0,
        "the visible far task is measured from the new player position")
      Harness.assertNil(travelCalls[20],
        "the out-of-zone task is not measured")
      Harness.assertNil(travelCalls[90],
        "the not-ready task is not measured")
      Harness.assertNil(travelCalls[5],
        "the hidden future task is not measured")

      local positions = {}
      for index, step in ipairs(planner._taskListSteps) do
        positions[step.routeKey] = index
      end
      Harness.assertTrue(positions["visible-far"] < positions["visible-near"],
        "visible rows reorder using their refreshed travel estimates")
      for routeKey, index in pairs(hiddenPositions) do
        Harness.assertEqual(index, positions[routeKey],
          "filtered rows retain their existing positions")
      end
    end)

    planner.RoutePlannerInputSnapshot = oldSnapshot
    planner.TaskExplorer = oldTaskExplorer
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("Task List automatically scopes to the current dungeon instance", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
      mapPosition = { mapID = 500, x = 0.5, y = 0.5 },
    })
    local instanceType = "party"
    game.IsInInstance = function() return true, instanceType end
    game.GetInstanceInfo = function()
      return "Crystal Caverns", instanceType, 1, "Normal", 5, false, false, 9001
    end
    game.GetZoneText = function() return "Crystal Caverns: Lower Hall" end
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({
      taskListThisZoneOnly = false,
      nearestHideCompleted = false,
      nearestHideFuture = false,
    })
    local zoneNames = {
      [500] = "Crystal Caverns",
      [501] = "Crystal Caverns",
      [100] = "Duskwood",
    }
    planner.RouteAnalysis.TaskZoneName = function(point)
      return type(point) == "table" and zoneNames[tonumber(point.zone)] or nil
    end
    local tasks = {
      { kind = "objective", routeKey = "dungeon-current-floor",
        points = { { c = 0, x = 1, y = 1, zone = "500" } } },
      { kind = "objective", routeKey = "dungeon-other-floor",
        points = { { c = 0, x = 2, y = 2, zone = "501" } } },
      { kind = "objective", routeKey = "outside-dungeon",
        points = { { c = 0, x = 3, y = 3, zone = "100" } } },
    }

    local selected, _, scopeError =
      planner.Navigation.GetTaskListMovementTaskScope(tasks, tasks, settings)

    Harness.assertNotNil(selected, scopeError)
    Harness.assertEqual("dungeon-current-floor,dungeon-other-floor",
      table.concat({
        selected[1] and selected[1].routeKey or "",
        selected[2] and selected[2].routeKey or "",
      }, ","),
      "the automatic scope includes tasks on dungeon maps but not outdoor tasks")
    Harness.assertFalse(settings.taskListThisZoneOnly,
      "automatic dungeon scoping does not modify the saved filter preference")

    instanceType = "raid"
    local raidTasks = planner.Navigation.GetTaskListMovementTaskScope(
      tasks, tasks, settings)
    Harness.assertEqual(3, #raidTasks,
      "automatic scoping is limited to dungeon party instances")

    game.IsInInstance = function() return false, "none" end
    local outsideTasks = planner.Navigation.GetTaskListMovementTaskScope(
      tasks, tasks, settings)
    Harness.assertEqual(3, #outsideTasks,
      "the full list returns when outside the dungeon and the saved filter is off")
  end)

  Harness.test("disabling movement resort preserves manual estimate jobs", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "travel",
      taskListRecalculateTravelAfterMovement = true,
    })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { kind = "objective", routeKey = "moving-task",
        points = { { c = 0, x = 10, y = 0 } } },
    }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end
    Harness.assertTrue(planner.SetTaskListOrdering("travel"))
    while game:RunNextTimer() do end

    local ok, failure = pcall(function()
      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      Harness.assertTrue(planner._nearestTaskListState.movementResortCheckScheduled,
        "movement schedules threshold checks")
      planner.StopTaskListMovementResortCheck()
      Harness.assertFalse(planner._nearestTaskListState.movementResortCheckScheduled,
        "turning the option off cancels the pending movement check")
      planner._nearestTaskListState.moving = false

      Harness.assertTrue(planner.StartNearestTaskListEstimateRefresh(true))
      local manualJob = planner._nearestTaskListState.estimateRefreshJob
      Harness.assertTrue(manualJob and manualJob.manualRun)
      planner.StopTaskListMovementResortCheck()
      Harness.assertTrue(planner._nearestTaskListState.estimateRefreshJob == manualJob,
        "disabling movement resort leaves a manual estimate running")
      Harness.assertFalse(manualJob.cancelRequested)
      while game:RunNextTimer() do end
      Harness.assertNil(planner._nearestTaskListState.estimateRefreshJob)
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("movement threshold restarts an active ordering job at the latest origin", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "travel",
      taskListRecalculateTravelAfterMovement = true,
    })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { kind = "objective", routeKey = "moving-task",
        points = { { c = 0, x = 10, y = 0 } } },
    }
    planner._taskListSteps = {
      { kind = "objective", routeKey = "moving-task",
        point = { c = 0, x = 10, y = 0 } },
    }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.SetTaskListOrdering("travel"))
      local oldJob = planner._taskListOrderingJob
      Harness.assertNotNil(oldJob)
      Harness.assertEqual(0, oldJob.origin.x)

      game.worldPosition = { c = 0, x = 20, y = 0 }
      planner.HandleAddonEvent("PLAYER_STARTED_MOVING")
      Harness.assertNil(planner._nearestTaskListState.estimateRefreshJob,
        "estimate refreshes do not run during a full ordering job")

      local currentJob = planner._taskListOrderingJob
      Harness.assertTrue(oldJob.cancelRequested,
        "crossing the threshold cancels the old-origin ordering")
      Harness.assertNotNil(currentJob)
      Harness.assertTrue(currentJob ~= oldJob,
        "the latest position owns a new ordering job")
      Harness.assertEqual(20, currentJob.origin.x)
      planner.HandleAddonEvent("PLAYER_STOPPED_MOVING")
      while game:RunNextTimer() do end
      Harness.assertEqual(10, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedTravelSeconds"))
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("explicit nearest estimate refresh updates one task at a time", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "travel" })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "near", points = { { c = 0, x = 10, y = 0 } } },
      { routeKey = "far", points = { { c = 0, x = 20, y = 0 } } },
    }
    for questID = 100, 119 do
      planner._taskListSourceTasks[#planner._taskListSourceTasks + 1] = {
        kind = "objective", questID = questID,
        routeKey = "hidden-quest-" .. questID,
        futureQuestStage = true, futureUntilAccepted = true,
        points = { { c = 0, x = 100 + questID, y = 0 } },
      }
    end
    local travelCalls, callsByPoint = 0, {}
    planner._taskListTravelTime = function(from, to)
      travelCalls = travelCalls + 1
      callsByPoint[to.x] = (callsByPoint[to.x] or 0) + 1
      return math.abs(from.x - to.x)
    end
    local initial, buildError = planner.TaskListOrdering.BuildNearestTaskList(
      planner._taskListSourceTasks, game.worldPosition,
      planner._taskListTravelTime, "travel")
    Harness.assertTrue(type(initial) == "table", tostring(buildError))
    planner._taskListSteps = planner.TaskListOrdering.CommitTaskListOrder(
      initial, planner._taskListSourceTasks)
    travelCalls = 0
    callsByPoint = {}
    local ok, failure = pcall(function()
      game.worldPosition = { c = 0, x = 18, y = 0 }
      game.timerQueue = {}
      planner._nearestTaskListState.moving = true
      Harness.assertTrue(planner.StartNearestTaskListEstimateRefresh())
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual("near", planner._taskListSteps[1].routeKey)
      Harness.assertEqual("far", planner._taskListSteps[2].routeKey)
      Harness.assertEqual(8, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedTravelSeconds"))
      Harness.assertEqual(2, travelCalls,
        "the first refresh estimates only the current leading row")
      Harness.assertEqual(0, callsByPoint[20] or 0,
        "the second row remains untouched until the leading estimate is refreshed")
      game.worldPosition = { c = 0, x = 19, y = 0 }
      game.timerQueue = {}
      Harness.assertTrue(planner.StartNearestTaskListEstimateRefresh())
      for _ = 1, 8 do
        if travelCalls >= 4 then break end
        Harness.assertTrue(game:RunNextTimer())
      end
      Harness.assertEqual("near", planner._taskListSteps[1].routeKey,
        "a new movement restarts estimation from the current list leader")
      Harness.assertEqual(9, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedTravelSeconds"))
      Harness.assertEqual(4, travelCalls)
      Harness.assertEqual(0, callsByPoint[20] or 0)
      for _ = 1, 8 do
        if travelCalls >= 6 then break end
        Harness.assertTrue(game:RunNextTimer())
      end
      Harness.assertEqual("far", planner._taskListSteps[1].routeKey,
        "the refreshed estimate reorders rows before the next task is processed")
      Harness.assertEqual(6, travelCalls,
        "the following refresh estimates one additional displayed task")
      Harness.assertEqual(2, callsByPoint[20])
      Harness.assertEqual(1, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedTravelSeconds"))
      Harness.assertEqual(9, planner.TaskListEstimates.Get(
        planner._taskListSteps[2], "estimatedTravelSeconds"))
      Harness.assertTrue(planner._nearestTaskListState.moving)
      Harness.assertNil(planner._taskListOrderingJob)
      planner.StopNearestTaskListEstimateRefresh()
      planner._nearestTaskListState.moving = false
      Harness.assertFalse(planner._nearestTaskListState.moving)
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("progressive estimate refresh coalesces display refreshes", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local renderCount = 0
    local planner = loadPlanner(game)
    planner.TaskExplorer = {
      UpdateRouteStatus = function() renderCount = renderCount + 1 end,
    }
    planner.Ports.NowMilliseconds = function() return 0 end
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "travel" })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "near", points = { { c = 0, x = 10, y = 0 } } },
      { routeKey = "far", points = { { c = 0, x = 20, y = 0 } } },
    }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end
    local initial = planner.TaskListOrdering.BuildNearestTaskList(
      planner._taskListSourceTasks, game.worldPosition,
      planner._taskListTravelTime, "travel")
    planner._taskListSteps = planner.TaskListOrdering.CommitTaskListOrder(
      initial, planner._taskListSourceTasks)
    game.worldPosition = { c = 0, x = 18, y = 0 }
    planner._nearestTaskListState.moving = true
    local logs = {}
    planner.LogDiagnostic = function(source, message)
      if source == "Task-list estimate refresh" then
        logs[#logs + 1] = tostring(message)
      end
      return true
    end

    local function runEstimate()
      Harness.assertTrue(planner.StartNearestTaskListEstimateRefresh())
      for _ = 1, 50 do
        if not planner._nearestTaskListState.estimateRefreshJob then return end
        Harness.assertTrue(game:RunNextTimer())
      end
      error("progressive estimate did not finish")
    end

    local ok, failure = pcall(function()
      runEstimate()
      Harness.assertEqual(1, renderCount,
        "the first estimate refreshes the display immediately")
      runEstimate()
      Harness.assertEqual("far,near", table.concat({
        planner._taskListSteps[1].routeKey,
        planner._taskListSteps[2].routeKey,
      }, ","),
        "each estimate still runs the full resort")
      Harness.assertEqual(1, renderCount,
        "a second quick estimate is coalesced instead of refreshing again")
      Harness.assertTrue(
        planner._nearestTaskListState.progressiveEstimateRenderScheduled)
      planner._nearestTaskListState.moving = false
      for _ = 1, 20 do
        if renderCount > 1 then break end
        Harness.assertTrue(game:RunNextTimer())
      end
      Harness.assertEqual(2, renderCount,
        "the coalesced display refresh eventually publishes the latest order")
      Harness.assertStringContains(table.concat(logs, "\n"),
        "after 1 estimate update(s)")
    end)
    planner.StopNearestTaskListEstimateRefresh()
    planner._nearestTaskListState.moving = false
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("progressive nearest resort keeps task prerequisites first", function()
    local dependency = {
      routeKey = "dependency", _taskListSourceIndex = 1,
      estimatedTravelSeconds = 20,
    }
    local dependent = {
      routeKey = "dependent", _taskListSourceIndex = 2,
      requiredStopKeys = { "dependency" }, estimatedTravelSeconds = 1,
    }
    local independent = {
      routeKey = "independent", _taskListSourceIndex = 3,
      estimatedTravelSeconds = 5,
    }
    local ordered, reason = ToDo.TaskListOrdering.SortTaskListByEstimate(
      { dependency, dependent, independent }, "travel")
    Harness.assertTrue(type(ordered) == "table", tostring(reason))
    Harness.assertEqual("independent,dependency,dependent",
      table.concat({
        ordered[1].routeKey, ordered[2].routeKey, ordered[3].routeKey,
      }, ","))
  end)

  Harness.test("progressive refresh logs estimate sort and render timings", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "travel" })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "timed-task", points = { { c = 0, x = 10, y = 0 } } },
    }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end
    local initial = planner.TaskListOrdering.BuildNearestTaskList(
      planner._taskListSourceTasks, game.worldPosition,
      planner._taskListTravelTime, "travel")
    planner._taskListSteps = planner.TaskListOrdering.CommitTaskListOrder(
      initial, planner._taskListSourceTasks)
    local previousNow = planner.Ports.NowMilliseconds
    local clock, logs = 0, {}
    planner.Ports.NowMilliseconds = function()
      clock = clock + 20
      return clock
    end
    planner.LogDiagnostic = function(source, message)
      if source == "Task-list estimate refresh" then
        logs[#logs + 1] = tostring(message)
      end
      return true
    end

    local ok, failure = pcall(function()
      game.worldPosition = { c = 0, x = 5, y = 0 }
      planner._nearestTaskListState.moving = true
      Harness.assertTrue(planner.StartNearestTaskListEstimateRefresh())
      for _ = 1, 8 do
        if not planner._nearestTaskListState.estimateRefreshJob then break end
        Harness.assertTrue(game:RunNextTimer())
      end
      local text = table.concat(logs, "\n")
      Harness.assertStringContains(text, "Progressive timing mode=travel")
      Harness.assertStringContains(text, "estimate work=")
      Harness.assertStringContains(text, "sort=")
      Harness.assertStringContains(text, "full rows 1")
      Harness.assertStringContains(text, "edges=")
      Harness.assertStringContains(text, "indices=")
      Harness.assertStringContains(text, "render=")
    end)
    planner.StopNearestTaskListEstimateRefresh()
    planner._nearestTaskListState.moving = false
    planner.Ports.NowMilliseconds = previousNow
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("manual nearest re-estimation works while stationary without reordering", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "nearest" })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "far", point = { c = 0, x = 20, y = 0 } },
      { routeKey = "near", point = { c = 0, x = 10, y = 0 } },
    }
    planner._taskListSteps = {
      { routeKey = "far", point = { c = 0, x = 20, y = 0 } },
      { routeKey = "near", point = { c = 0, x = 10, y = 0 } },
    }
    local logs = {}
    planner.LogDiagnostic = function(source, message)
      if source == "Task-list estimate refresh" then
        logs[#logs + 1] = tostring(message)
      end
      return true
    end
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(not planner._nearestTaskListState.moving)
      Harness.assertTrue(planner.StartNearestTaskListEstimateRefresh(true))
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual("far", planner._taskListSteps[1].routeKey)
      Harness.assertEqual("near", planner._taskListSteps[2].routeKey)
      Harness.assertEqual(20, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedTravelSeconds"))
      Harness.assertEqual(10, planner.TaskListEstimates.Get(
        planner._taskListSteps[2], "estimatedTravelSeconds"))
      Harness.assertEqual(0, game:PendingTimerCount(),
        "a manual estimate refresh must not schedule another pass")
      Harness.assertNil(planner._nearestTaskListState.estimateRefreshJob)
      Harness.assertTrue(table.concat(logs, "\n"):find(
        "Manual one-shot re-estimate completed", 1, true) ~= nil,
        "the one-shot estimate refresh should be identifiable in diagnostics")
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("time-to-complete estimates refresh while moving without reordering", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "time" })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      {
        kind = "objective", questID = 42, routeKey = "objective",
        estimatedTaskSeconds = 10, points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "turnin", questID = 42, routeKey = "turnin",
        estimatedTaskSeconds = 0, points = { { c = 0, x = 20, y = 0 } },
      },
    }
    planner._taskListSteps = {
      {
        kind = "objective", questID = 42, routeKey = "objective",
        point = { c = 0, x = 10, y = 0 }, estimatedTravelSeconds = 10,
        estimatedTotalSeconds = 30, estimatedQuestCompletionSeconds = 30,
      },
      {
        kind = "turnin", questID = 42, routeKey = "turnin",
        point = { c = 0, x = 20, y = 0 }, estimatedTravelSeconds = 10,
        estimatedTotalSeconds = 30, estimatedQuestCompletionSeconds = 30,
      },
    }
    local travelCalls = 0
    planner._taskListTravelTime = function(from, to)
      travelCalls = travelCalls + 1
      return math.abs(from.x - to.x)
    end
    local initialOrigin = { c = 0, x = 0, y = 0 }
    local _, _, completionByQuest, completionRoutes =
      planner.TaskListOrdering.BuildNearestTaskList(
        planner._taskListSourceTasks, initialOrigin,
        planner._taskListTravelTime, "time")
    planner.SaveTaskListQuestCompletionCache(
      planner._taskListSourceTasks, initialOrigin,
      planner._taskListTravelTime, completionByQuest, completionRoutes)
    travelCalls = 0
    local ok, failure = pcall(function()
      game.worldPosition = { c = 0, x = 5, y = 0 }
      game.timerQueue = {}
      planner._nearestTaskListState.moving = true
      Harness.assertTrue(planner.StartNearestTaskListEstimateRefresh())
      Harness.assertTrue(game:RunNextTimer())
      Harness.assertEqual(25, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedQuestCompletionSeconds"))
      Harness.assertEqual(25, planner.TaskListEstimates.Get(
        planner._taskListSteps[1], "estimatedTotalSeconds"))
      Harness.assertEqual(3, travelCalls,
        "movement refresh updates one cached route start and the two displayed rows")
      Harness.assertEqual("objective", planner._taskListSteps[1].routeKey)
      Harness.assertEqual("turnin", planner._taskListSteps[2].routeKey)
      planner.StopNearestTaskListEstimateRefresh()
      planner._nearestTaskListState.moving = false
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("quest-chain estimates refresh while moving from cached route legs", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "chain" })
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      {
        kind = "objective", questID = 101, routeKey = "quest-101-objective",
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "turnin", questID = 101, routeKey = "quest-turnin:101",
        points = { { c = 0, x = 20, y = 0 } },
      },
      {
        kind = "availableQuest", questID = 102, routeKey = "quest-accept:102",
        futureQuestStage = true, questChainPredecessorID = 101,
        requiredStopKeys = { "quest-turnin:101" },
        points = { { c = 0, x = 25, y = 0 } },
      },
      {
        kind = "objective", questID = 102, routeKey = "quest-102-objective",
        futureQuestStage = true, futureUntilAccepted = true,
        points = { { c = 0, x = 40, y = 0 } },
      },
      {
        kind = "turnin", questID = 102, routeKey = "quest-turnin:102",
        futureQuestStage = true, futureUntilAccepted = true, futureTurnIn = true,
        points = { { c = 0, x = 40, y = 0 } },
      },
    }
    planner._taskListTravelTime = function(from, to)
      return math.abs(from.x - to.x)
    end
    local origin = { c = 0, x = 0, y = 0 }
    local ordered, _, completionByQuest, completionRoutes =
      planner.TaskListOrdering.BuildNearestTaskList(
        planner._taskListSourceTasks, origin, planner._taskListTravelTime, "chain")
    planner.SaveTaskListQuestCompletionCache(
      planner._taskListSourceTasks, origin, planner._taskListTravelTime,
      completionByQuest, completionRoutes)
    planner._taskListSteps = ordered
    local originalChainLink =
      completionRoutes["101"].nextQuestTravelSecondsByQuest["102"]

    local function taskForQuest(questID)
      for _, step in ipairs(planner._taskListSteps) do
        if step.questID == questID then return step end
      end
    end
    local initialChainEstimate = planner.TaskListEstimates.Get(
      taskForQuest(101), "estimatedQuestChainCompletionSeconds")
    local ok, failure = pcall(function()
      game.worldPosition = { c = 0, x = 15, y = 0 }
      game.timerQueue = {}
      planner._nearestTaskListState.moving = true
      Harness.assertTrue(planner.StartNearestTaskListEstimateRefresh())
      for _ = 1, 10 do
        if not planner._nearestTaskListState.estimateRefreshJob then break end
        if not game:RunNextTimer() then break end
      end
      Harness.assertNil(planner._nearestTaskListState.estimateRefreshJob,
        "all queued refresh slices should complete")
      local refreshedCache = planner.GetTaskListQuestCompletionCache(
        planner._taskListSourceTasks, planner._taskListTravelTime)
      Harness.assertEqual(15, refreshedCache.origin.x)
      local parentRoute = refreshedCache.completionRoutes["101"]
      local expectedCompletion = math.abs(
        game.worldPosition.x - parentRoute.firstPoint.x) + parentRoute.remainingSeconds
      Harness.assertEqual(expectedCompletion,
        planner.TaskListEstimates.Get(
          taskForQuest(101), "estimatedQuestCompletionSeconds"))
      Harness.assertEqual(originalChainLink,
        refreshedCache.completionRoutes["101"].nextQuestTravelSecondsByQuest["102"])
      local expectedChain = planner.TaskListOrdering.BuildQuestChainCompletionEstimates(
        planner._taskListSourceTasks, planner._taskListTravelTime,
        refreshedCache.completionByQuest, refreshedCache.completionRoutes)
      Harness.assertEqual(expectedChain["101"],
        planner.TaskListEstimates.Get(
          taskForQuest(101), "estimatedQuestChainCompletionSeconds"))
      Harness.assertTrue(planner.TaskListEstimates.Get(
          taskForQuest(101), "estimatedQuestChainCompletionSeconds")
        < initialChainEstimate, "movement should reduce the displayed chain estimate")
      planner.StopNearestTaskListEstimateRefresh()
      planner._nearestTaskListState.moving = false
    end)
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("nearest ordering recalculates travel estimates from the current origin", function()
    local task = {
      routeKey = "moving-target",
      points = { { c = 0, x = 100, y = 0 } },
    }
    local function travel(from, to) return math.abs(to.x - from.x) end
    local first = ToDo.TaskListOrdering.BuildNearestTaskList(
      { task }, { c = 0, x = 0, y = 0 }, travel, "nearest")
    local second = ToDo.TaskListOrdering.BuildNearestTaskList(
      { task }, { c = 0, x = 80, y = 0 }, travel, "nearest")
    Harness.assertEqual(100, first[1].estimatedTravelSeconds)
    Harness.assertEqual(20, second[1].estimatedTravelSeconds)
  end)

  Harness.test("nearest ordering allows a yielding travel model to finish", function()
    local worker = coroutine.create(function()
      return ToDo.TaskListOrdering.BuildNearestTaskList({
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
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
    local previousNowMilliseconds = ToDo.Ports.NowMilliseconds
    local clock = 0
    ToDo.Ports.NowMilliseconds = function()
      clock = clock + 1
      return clock
    end
    for index = 1, 96 do
      sourceTasks[index] = {
        routeKey = "task-" .. index,
        points = { { c = 0, x = index, y = 0 } },
      }
    end
    local ok, failure = pcall(function()
      local worker = coroutine.create(function()
        return ToDo.TaskListOrdering.BuildNearestTaskList(
          sourceTasks, origin, function(from, to)
            return math.abs(to.x - from.x)
          end, "path", function()
            return coroutine.yield() ~= true
          end)
      end)
      local success, ordered = coroutine.resume(worker, false)
      local resumeCount = 1
      Harness.assertTrue(success)
      for _ = 1, 400 do
        if coroutine.status(worker) == "dead" then break end
        success, ordered = coroutine.resume(worker, false)
        resumeCount = resumeCount + 1
        Harness.assertTrue(success, "path ordering coroutine failed")
      end
      Harness.assertEqual("dead", coroutine.status(worker))
      Harness.assertTrue(resumeCount > 1, "large ordering should yield")
      Harness.assertTrue(resumeCount < 400,
        "ordering should use a time budget instead of yielding every eight checks")
      Harness.assertEqual(96, #ordered)
      Harness.assertEqual("task-1", ordered[1].routeKey)
    end)
    ToDo.Ports.NowMilliseconds = previousNowMilliseconds
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("nearest item-source ordering yields during candidate scoring", function()
    local origin = { c = 0, x = 0, y = 0 }
    local candidates = {}
    for index = 1, 128 do
      candidates[index] = {
        c = 0, x = index * 1000, y = 0,
        itemSourceCategory = "farming", dropNPCID = 99,
      }
    end
    local task = {
      kind = "objective",
      questID = 42,
      routeKey = "item-source-objective",
      itemSourceItemID = 123,
      objectiveCurrent = 0,
      objectiveRequired = 1,
      objectiveCurrentKnown = true,
      points = candidates,
    }
    local previousNowMilliseconds = ToDo.Ports.NowMilliseconds
    local clock = 0
    ToDo.Ports.NowMilliseconds = function() return clock end
    local ok, failure = pcall(function()
      local progressDetails = {}
      local worker = coroutine.create(function()
        return ToDo.TaskListOrdering.BuildNearestTaskList(
          { task }, origin, function(from, to)
            clock = clock + 5
            return math.abs(to.x - from.x)
          end, "nearest", function()
            return coroutine.yield() ~= true
          end, {
            includeActivityTime = false,
            reportProgress = function(_, _, _, detail)
              if type(detail) == "string" then
                progressDetails[#progressDetails + 1] = detail
              end
            end,
          })
      end)
      local resumeCount, ordered, maxSliceWorkMs = 0, nil, 0
      local sliceWorkMs = {}
      while coroutine.status(worker) ~= "dead" do
        local sliceStartedAt = clock
        local success, result = coroutine.resume(worker, false)
        Harness.assertTrue(success, "nearest item-source ordering coroutine failed")
        local sliceWork = clock - sliceStartedAt
        sliceWorkMs[#sliceWorkMs + 1] = sliceWork
        maxSliceWorkMs = math.max(maxSliceWorkMs, sliceWork)
        resumeCount = resumeCount + 1
        ordered = result or ordered
        Harness.assertTrue(resumeCount < 100,
          "candidate scoring should finish within bounded coroutine resumes")
      end
      Harness.assertTrue(resumeCount > 1,
        "large item-source scans must yield during candidate scoring")
      Harness.assertTrue(maxSliceWorkMs <= 40,
        string.format("simulated timer work exceeded its budget: %.0f ms", maxSliceWorkMs))
      Harness.assertEqual(resumeCount, #sliceWorkMs,
        "every coroutine resume should have an individual work measurement")
      Harness.assertEqual("item-source-objective", ordered[1].routeKey)
      local progressText = table.concat(progressDetails, "\n")
      Harness.assertStringContains(progressText,
        "quest=42 route=item-source-objective")
      Harness.assertStringContains(progressText, "item=123 points=128")
      Harness.assertStringContains(progressText, "estimating item source")
    end)
    ToDo.Ports.NowMilliseconds = previousNowMilliseconds
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("display task list omits objectives already satisfied by inventory", function()
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
      { routeKey = "nearby", points = { { c = 0, x = 1, y = 0 } } },
      { routeKey = "network-fast", points = { { c = 0, x = 90, y = 0 } } },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
      return point.x == 90 and 1 or 100
    end)
    Harness.assertEqual("network-fast", ordered[1].routeKey)
    Harness.assertEqual("nearby", ordered[2].routeKey)
  end)

  Harness.test("display task list time order includes cached task duration", function()
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
    Harness.assertEqual("chain",
      ToDo.RouteSettings.NormalizeTaskListOrdering("chain"))
  end)

  Harness.test("removed Task List group preferences are discarded", function()
    local settings = {
      taskListGroupOrder = { "status", "zone" },
      taskListGroupBy = { status = true, zone = true },
    }
    ToDo.RouteSettings.NormalizeInPlace(settings)
    Harness.assertNil(settings.taskListGroupOrder)
    Harness.assertNil(settings.taskListGroupBy)
  end)

  Harness.test("static task-list ordering estimates each location once", function()
    local tasks = {}
    for index = 1, 16 do
      tasks[index] = {
        routeKey = "task-" .. tostring(index),
        estimatedTaskSeconds = index,
        points = { { c = 0, x = index, y = 0 } },
      }
    end
    for _, ordering in ipairs({ "nearest", "time" }) do
      local travelCalls = 0
      local ordered = ToDo.TaskListOrdering.BuildNearestTaskList(
        tasks, { c = 0, x = 0, y = 0 }, function(from, point)
          travelCalls = travelCalls + 1
          return math.abs(point.x - from.x)
        end, ordering)
      Harness.assertEqual(#tasks, #ordered)
      Harness.assertEqual(#tasks, travelCalls,
        ordering .. " ordering should estimate each task location once")
    end
  end)

  Harness.test("task list estimates quest completion from pickup through hand-in", function()
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
      {
        kind = "availableQuest", questID = 101, routeKey = "pickup",
        estimatedTaskSeconds = 5, points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "objective", questID = 101, routeKey = "objective-one",
        futureQuestStage = true, futureUntilAccepted = true,
        estimatedTaskSeconds = 10, points = { { c = 0, x = 20, y = 0 } },
      },
      {
        kind = "objective", questID = 101, routeKey = "objective-two",
        futureQuestStage = true, futureUntilAccepted = true,
        estimatedTaskSeconds = 0,
        points = { { c = 0, x = 25, y = 0 } },
      },
      {
        kind = "turnin", questID = 101, routeKey = "turnin",
        futureQuestStage = true, futureUntilAccepted = true,
        futureTurnIn = true, estimatedTaskSeconds = 3,
        points = { { c = 0, x = 30, y = 0 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(from, point)
      return math.abs(point.x - from.x)
    end, "nearest")
    Harness.assertEqual(1, #ordered)
    Harness.assertEqual("pickup", ordered[1].routeKey)
    Harness.assertEqual(48, ordered[1].estimatedQuestCompletionSeconds)
  end)

  Harness.test("quest completion estimates coarsen dense location candidates", function()
    local travelCalls = 0
    local ordered, _, completionByQuest, completionRoutes =
      ToDo.TaskListOrdering.BuildNearestTaskList({
        {
          kind = "objective", questID = 101, routeKey = "dense-objective",
          points = {
            { c = 0, x = 10, y = 0 },
            { c = 0, x = 100, y = 0 },
            { c = 0, x = 900, y = 0 },
          },
        },
      }, { c = 0, x = 0, y = 0 }, function(from, point)
        travelCalls = travelCalls + 1
        return math.abs(point.x - from.x)
      end, "nearest", nil, { includeActivityTime = false })

    Harness.assertEqual(1, #ordered)
    Harness.assertEqual(4, travelCalls,
      "completion and task ordering should score clustered, not raw, locations")
    Harness.assertEqual(10, completionByQuest["101"])
    Harness.assertEqual(10, completionRoutes["101"].firstPoint.x)
  end)

  Harness.test("task list completion time includes remaining objective activity by default", function()
    local tasks = {
      {
        kind = "objective", questID = 101, routeKey = "kill-two",
        objectiveTaskType = "kill", objectiveCurrent = 0,
        objectiveRequired = 2, objectiveCurrentKnown = true,
        points = { { c = 0, x = 10, y = 0 } },
      },
    }
    local origin = { c = 0, x = 0, y = 0 }
    local function travel(from, point) return math.abs(point.x - from.x) end
    local withActivity = ToDo.TaskListOrdering.BuildNearestTaskList(
      tasks, origin, travel, "time", nil, { playerLevel = 30 })
    local travelOnly = ToDo.TaskListOrdering.BuildNearestTaskList(
      tasks, origin, travel, "time", nil, {
        includeActivityTime = false,
        playerLevel = 30,
      })
    Harness.assertEqual(130, withActivity[1].estimatedQuestCompletionSeconds)
    Harness.assertEqual(10, travelOnly[1].estimatedQuestCompletionSeconds)
  end)

  Harness.test("quest-chain time adds travel between cached quest routes", function()
    local tasks = {
      {
        kind = "objective", questID = 101, routeKey = "quest-101-objective",
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        kind = "turnin", questID = 101, routeKey = "quest-turnin:101",
        points = { { c = 0, x = 20, y = 0 } },
      },
      {
        kind = "availableQuest", questID = 102, routeKey = "quest-accept:102",
        futureQuestStage = true, questChainPredecessorID = 101,
        requiredStopKeys = { "quest-turnin:101" },
        points = { { c = 0, x = 25, y = 0 } },
      },
      {
        kind = "objective", questID = 102, routeKey = "quest-102-objective",
        futureQuestStage = true, futureUntilAccepted = true,
        points = { { c = 0, x = 40, y = 0 } },
      },
      {
        kind = "turnin", questID = 102, routeKey = "quest-turnin:102",
        futureQuestStage = true, futureUntilAccepted = true, futureTurnIn = true,
        points = { { c = 0, x = 40, y = 0 } },
      },
    }
    local travelCalls = 0
    local function travel(from, point)
      travelCalls = travelCalls + 1
      return math.abs(point.x - from.x)
    end
    local origin = { c = 0, x = 0, y = 0 }
    local ordered, _, completionByQuest, completionRoutes =
      ToDo.TaskListOrdering.BuildNearestTaskList(
        tasks, origin, travel, "chain")
    local function taskForQuest(steps, questID)
      for _, step in ipairs(steps) do
        if step.questID == questID then return step end
      end
    end
    Harness.assertEqual(20, completionByQuest["101"])
    Harness.assertEqual(40, completionByQuest["102"])
    Harness.assertEqual(40,
      taskForQuest(ordered, 101).estimatedQuestChainCompletionSeconds)
    Harness.assertEqual(20, completionRoutes["101"].lastPoint.x)
    ToDo.SaveTaskListQuestCompletionCache(
      tasks, origin, travel, completionByQuest, completionRoutes)
    local completionCache = ToDo.GetTaskListQuestCompletionCache(tasks, travel)
    Harness.assertNotNil(completionCache)
    Harness.assertTrue(ToDo.SameTaskListOrigin(completionCache.origin, origin))

    travelCalls = 0
    local moved, _, movedCompletion, movedRoutes =
      ToDo.TaskListOrdering.BuildNearestTaskList(
        tasks, { c = 0, x = 15, y = 0 }, travel, "chain", nil, {
          completionCache = completionCache,
        })
    Harness.assertEqual(15, movedCompletion["101"])
    Harness.assertEqual(35,
      taskForQuest(moved, 101).estimatedQuestChainCompletionSeconds)
    Harness.assertEqual(7, travelCalls,
      "movement refreshes route start legs but reuses the cached inter-quest leg")
    Harness.assertEqual(completionRoutes["101"].nextQuestTravelSecondsByQuest["102"],
      movedRoutes["101"].nextQuestTravelSecondsByQuest["102"])
  end)

  Harness.test("time ordering reuses quest estimates from task-list loading", function()
    local tasks = {
      {
        kind = "availableQuest", questID = 101, routeKey = "pickup",
        points = { { c = 0, x = 1, y = 0 } },
      },
      {
        kind = "objective", questID = 101, routeKey = "objective",
        futureQuestStage = true, futureUntilAccepted = true,
        points = { { c = 0, x = 2, y = 0 } },
      },
      {
        kind = "turnin", questID = 101, routeKey = "turnin",
        futureQuestStage = true, futureUntilAccepted = true,
        futureTurnIn = true, points = { { c = 0, x = 3, y = 0 } },
      },
    }
    local travelCalls = 0
    local function travel(from, point)
      travelCalls = travelCalls + 1
      return math.abs(point.x - from.x)
    end
    local origin = { c = 0, x = 0, y = 0 }
    local _, _, completionByQuest, completionRoutes =
      ToDo.TaskListOrdering.BuildNearestTaskList(tasks, origin, travel, "nearest")
    Harness.assertEqual(4, travelCalls,
      "loading estimates the quest once and the visible pickup once")
    local loadedCompletion = completionByQuest["101"]
    ToDo.SaveTaskListQuestCompletionCache(
      tasks, origin, travel, completionByQuest, completionRoutes)
    local completionCache = ToDo.GetTaskListQuestCompletionCache(tasks, travel)

    travelCalls = 0
    local ordered, _, reorderedCompletion =
      ToDo.TaskListOrdering.BuildNearestTaskList(
        tasks, origin, travel, "time", nil, {
          completionCache = completionCache,
        })
    Harness.assertEqual(3, #ordered)
    Harness.assertEqual(3, travelCalls,
      "time ordering estimates each task location without rebuilding the quest route")
    Harness.assertEqual(loadedCompletion, reorderedCompletion["101"])
  end)

  Harness.test("nearest ordering skips cached quest completion recalculation", function()
    local tasks = {
      {
        kind = "objective", questID = 101, routeKey = "objective",
        points = { { c = 0, x = 20, y = 0 } },
      },
    }
    local completionByQuest = { ["101"] = 60 }
    local completionRoutes = {}
    local completionCache = {
      origin = { c = 0, x = 0, y = 0 },
      completionByQuest = completionByQuest,
      completionRoutes = completionRoutes,
    }
    local travelCalls = 0
    local ordered, _, returnedEstimates, returnedRoutes =
      ToDo.TaskListOrdering.BuildNearestTaskList(
        tasks, { c = 0, x = 5, y = 0 }, function(from, point)
          travelCalls = travelCalls + 1
          return math.abs(point.x - from.x)
        end, "nearest", nil, {
          completionCache = completionCache,
          skipQuestCompletion = true,
        })
    Harness.assertEqual(1, travelCalls,
      "nearest ordering should estimate the visible task without rebuilding its quest route")
    Harness.assertEqual(60, ordered[1].estimatedQuestCompletionSeconds)
    Harness.assertEqual(completionByQuest, returnedEstimates)
    Harness.assertEqual(completionRoutes, returnedRoutes)
  end)

  Harness.test("task-list movement refreshes cached quest route start legs", function()
    local tasks = {
      {
        kind = "availableQuest", questID = 101, routeKey = "pickup",
        points = { { c = 0, x = 1, y = 0 } },
      },
      {
        kind = "objective", questID = 101, routeKey = "objective",
        futureQuestStage = true, futureUntilAccepted = true,
        points = { { c = 0, x = 2, y = 0 } },
      },
      {
        kind = "turnin", questID = 101, routeKey = "turnin",
        futureQuestStage = true, futureUntilAccepted = true,
        futureTurnIn = true, points = { { c = 0, x = 3, y = 0 } },
      },
    }
    local travelCalls = 0
    local function travel(from, point)
      travelCalls = travelCalls + 1
      return math.abs(point.x - from.x)
    end
    local origin = { c = 0, x = 0, y = 0 }
    local _, _, completionByQuest, completionRoutes =
      ToDo.TaskListOrdering.BuildNearestTaskList(tasks, origin, travel, "nearest", nil, {
        hideFuture = false,
      })
    ToDo.SaveTaskListQuestCompletionCache(
      tasks, origin, travel, completionByQuest, completionRoutes)
    local completionCache = ToDo.GetTaskListQuestCompletionCache(tasks, travel)

    travelCalls = 0
    local _, _, movedCompletion =
      ToDo.TaskListOrdering.BuildNearestTaskList(
        tasks, { c = 0, x = 10, y = 0 }, travel, "nearest", nil, {
          hideFuture = false,
          completionCache = completionCache,
        })
    Harness.assertEqual(4, travelCalls,
      "movement re-estimates task locations and only the cached route start leg")
    Harness.assertEqual(11, movedCompletion["101"],
      "movement updates travel to the first step and preserves the cached route remainder")
  end)

  Harness.test("task-list quest estimate cache is scoped to its inputs", function()
    local tasks = {}
    local travel = function() end
    local otherTravel = function() end
    local origin = { c = 0, x = 1, y = 2 }
    local estimates = { ["101"] = 12 }
    ToDo.SaveTaskListQuestCompletionCache(tasks, origin, travel, estimates, {})
    local cache = ToDo.GetTaskListQuestCompletionCache(tasks, travel)
    Harness.assertEqual(estimates, cache.completionByQuest)
    Harness.assertEqual(origin.x, cache.origin.x)
    Harness.assertNil(ToDo.GetTaskListQuestCompletionCache(
      {}, travel), "a different source snapshot must miss")
    Harness.assertNil(ToDo.GetTaskListQuestCompletionCache(
      tasks, otherTravel), "a different travel model must miss")
    ToDo._taskListQuestCompletionCache = nil
  end)

  Harness.test("task list remaining quest time omits completed work and pickup", function()
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
      {
        kind = "availableQuest", questID = 101, routeKey = "pickup",
        points = { { c = 0, x = 5, y = 0 } },
      },
      {
        kind = "objective", questID = 101, routeKey = "completed-objective",
        objectiveCurrent = 3, objectiveRequired = 3, objectiveSatisfied = true,
        estimatedTaskSeconds = 180, points = { { c = 0, x = 100, y = 0 } },
      },
      {
        kind = "objective", questID = 101, routeKey = "remaining-objective",
        objectiveCurrent = 2, objectiveRequired = 5,
        estimatedTaskSeconds = 180, points = { { c = 0, x = 20, y = 0 } },
      },
      {
        kind = "turnin", questID = 101, routeKey = "turnin",
        estimatedTaskSeconds = 0, points = { { c = 0, x = 30, y = 0 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(from, point)
      return math.abs(point.x - from.x)
    end, "nearest")
    local remainingObjective
    for _, task in ipairs(ordered) do
      if task.routeKey == "remaining-objective" then
        remainingObjective = task
      end
      Harness.assertTrue(task.routeKey ~= "completed-objective")
    end
    Harness.assertNotNil(remainingObjective)
    Harness.assertEqual(210, remainingObjective.estimatedQuestCompletionSeconds)
  end)

  Harness.test("level ordering puts a pre-quest collectible before its pickup", function()
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
      {
        routeKey = "quest-accept:79095",
        kind = "availableQuest",
        questID = 79095,
        questLevel = 20,
        requiredStopKeys = { "quest-objective:79095:primer" },
        points = { { c = 0, x = 1, y = 0 } },
      },
      {
        routeKey = "quest-objective:79095:primer",
        kind = "objective",
        questID = 79095,
        questLevel = 20,
        futureQuestStage = true,
        futureUntilAccepted = true,
        preQuestCollectible = true,
        points = { { c = 0, x = 10, y = 0 } },
      },
      {
        routeKey = "quest-accept:other",
        kind = "availableQuest",
        questID = 1,
        questLevel = 19,
        points = { { c = 0, x = 100, y = 0 } },
      },
    }, { c = 0, x = 0, y = 0 }, function(_, point)
      return point.x
    end, "level")
    local positions = {}
    for index, task in ipairs(ordered) do positions[task.routeKey] = index end
    Harness.assertEqual(1, positions["quest-accept:other"],
      "independent lower-level work keeps its level priority")
    Harness.assertEqual(2, positions["quest-objective:79095:primer"])
    Harness.assertEqual(3, positions["quest-accept:79095"])
  end)

  Harness.test("time ordering does not place a quest objective before its pickup", function()
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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
    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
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

  Harness.test("route zone scope filters recipe supplements only in Path mode", function()
    local function runCase(pathMode)
      local game = fixtures.FakeWoWClient.new()
      local planner = loadPlanner(game)
      loadAddonChunk("RouteActionConfirmation.lua", planner)
      local previousSettings = planner.RouteAnalysis.InitializeSavedVariables()
      local settings = planner.RouteAnalysis.InitializeSavedVariables({
        taskListOrdering = pathMode and "path" or "nearest",
        routeZoneScope = "7001",
      })
      settings.recipeBlacklist[4012] = "Blacklisted recipe"
      local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
      local oldMode, oldSteps = planner._taskListMode, planner._taskListSteps
      local oldSupplementalTasks = planner._taskListSupplementalTasks
      local oldTaskExplorer = planner.TaskExplorer
      local oldCaptureTravel = planner.WorldContext.CaptureTravel
      local oldTravelBuild = planner.TravelTimeModel.Build
      local routeBuilds = 0
      local explorerUpdates = 0
      local seedTask = {
        routeKey = "near",
        kind = "availableQuest",
        points = { { c = 0, x = 1, y = 1 } },
      }
      local selectedPoint = { c = 0, zone = 7001, x = 20, y = 10 }
      local otherZonePoint = { c = 0, zone = 7002, x = 40, y = 10 }
      local recipeTask = {
        routeKey = "recipe-vendor:1434|3498|12164|Vharr",
        kind = "recipeVendorReminder",
        recipeID = 3498,
        questTitle = "Plans: Massive Iron Axe",
        objectiveText = "Buy from Vharr to learn Massive Iron Axe.",
        point = selectedPoint,
        routeCandidates = { { point = selectedPoint } },
      }
      local otherZoneRecipeTask = {
        routeKey = "recipe-vendor:1434|3499|12165|Other",
        kind = "recipeVendorReminder",
        recipeID = 3499,
        point = otherZonePoint,
        routeCandidates = { { point = otherZonePoint } },
      }
      local blacklistedRecipeTask = {
        routeKey = "recipe-vendor:1434|4012|9999|Vendor",
        kind = "recipeVendorReminder",
        recipeID = 4012,
        recipeName = "Blacklisted recipe",
      }
      local oldBuildRoute = planner.RouteAnalysis.BuildRoute
      planner.RouteAnalysis.BuildRoute = function() routeBuilds = routeBuilds + 1 end
      planner.TaskExplorer = {
        UsePlannerInputSnapshot = function(snapshot)
          explorerUpdates = explorerUpdates + 1
          Harness.assertEqual("availableQuest", snapshot.tasks[1].kind)
          Harness.assertEqual(1, #snapshot.tasks,
            "vendor reminders must stay out of planner inputs")
          return true
        end,
        GetRecipeVendorTasks = function()
          return { recipeTask, otherZoneRecipeTask, blacklistedRecipeTask }
        end,
      }
      planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
        onComplete({ tasks = { seedTask } })
        return true
      end
      if pathMode then
        planner.WorldContext.CaptureTravel = function() return {} end
        planner.TravelTimeModel.Build = function()
          return {
            travelTime = function() return 1 end,
            travelPath = function() return {} end,
          }
        end
      end
      local ok, failure = pcall(function()
        Harness.assertTrue(planner.LoadTaskList())
        Harness.assertTrue(planner._taskListMode)
        while game:RunNextTimer() do end
        if pathMode then
          Harness.assertEqual(2, #planner._taskListSourceTasks)
          Harness.assertEqual(1, #planner._taskListSupplementalTasks)
          Harness.assertEqual(3498, planner._taskListSupplementalTasks[1].recipeID,
            "Path supplements must match the selected route zone")
          Harness.assertEqual("recipeVendorReminder",
            planner._taskListSourceTasks[2].kind)
          Harness.assertEqual(3498, planner._taskListSourceTasks[2].recipeID)
        else
          Harness.assertEqual(3, #planner._taskListSteps)
          Harness.assertEqual(3, #planner._taskListSourceTasks)
          Harness.assertEqual(3498, planner._taskListSourceTasks[2].recipeID,
            "normal Task List views keep recipe tasks outside the selected zone")
          Harness.assertEqual(3499, planner._taskListSourceTasks[3].recipeID)
          Harness.assertEqual(2, #planner._taskListSupplementalTasks)
        end
        Harness.assertFalse(planner._taskListSourceTasks[1] == seedTask,
          "the live Task List source must detach from planner seed data")
        planner._taskListSourceTasks[1].objectiveSatisfied = true
        Harness.assertNil(seedTask.objectiveSatisfied,
          "live Task List progress must not mutate planner seed data")
        Harness.assertEqual(0, routeBuilds)
        Harness.assertEqual(1, explorerUpdates)
      end)
      planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
      planner.RouteAnalysis.BuildRoute = oldBuildRoute
      planner.TaskExplorer = oldTaskExplorer
      planner.WorldContext.CaptureTravel = oldCaptureTravel
      planner.TravelTimeModel.Build = oldTravelBuild
      planner._taskListMode, planner._taskListSteps = oldMode, oldSteps
      planner._taskListSupplementalTasks = oldSupplementalTasks
      planner.RouteAnalysis.InitializeSavedVariables(previousSettings)
      Harness.assertTrue(ok, tostring(failure))
    end
    runCase(false)
    runCase(true)
  end)

  Harness.test("Task List refreshes only selected source caches", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local cache = planner.RouteSourceCache
    local oldValues = cache.values
    local oldBuildSnapshot = planner.RouteAnalysis.BuildSnapshot
    local oldSnapshotSet = planner.RoutePlannerInputSnapshot.Set
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldLoadJob = planner._taskListLoadJob
    local oldTaskListMode = planner._taskListMode
    local calls = { availableQuests = 0, classSkills = 0 }
    local selectedSources = { availableQuests = true }
    local passedSources
    cache.values = {}

    local function getSource(key, refreshSources)
      return cache.Get(key, refreshSources, "test source", function()
        calls[key] = calls[key] + 1
        return { count = calls[key] }
      end)
    end

    local ok, failure = pcall(function()
      getSource("availableQuests")
      getSource("classSkills")
      planner.RouteAnalysis.BuildSnapshot = function(_, refreshSources)
        local selected = getSource("availableQuests", refreshSources)
        local cached = getSource("classSkills", refreshSources)
        return {
          status = "built",
          plannerInputs = { tasks = { selected, cached } },
        }
      end
      planner.RoutePlannerInputSnapshot.Set = function(snapshot)
        return snapshot
      end
      local snapshot = planner.RouteAnalysis.BuildPlannerInputSnapshot(
        {}, nil, true, selectedSources)
      Harness.assertTrue(type(snapshot) == "table")
      Harness.assertEqual(2, calls.availableQuests)
      Harness.assertEqual(1, calls.classSkills,
        "unselected source caches must remain hits")

      planner.RouteAnalysis.BeginBuildPlannerInputSnapshot =
        function(_, _, _, refreshSources)
          passedSources = refreshSources
          return true, { cancelRequested = false }
        end
      Harness.assertTrue(planner.LoadTaskList(selectedSources))
      Harness.assertTrue(passedSources == selectedSources,
        "Task List loading must pass the selected refresh scope to snapshot capture")
    end)

    planner._taskListLoadJob = oldLoadJob
    planner._taskListMode = oldTaskListMode
    planner.RouteAnalysis.BuildSnapshot = oldBuildSnapshot
    planner.RoutePlannerInputSnapshot.Set = oldSnapshotSet
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    cache.values = oldValues
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task-list ordering changes during input capture use latest mode", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "nearest" })
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldExplorer = planner.TaskExplorer
    local oldBuildTaskList = planner.TaskListOrdering.BuildNearestTaskList
    local completion, inputJob, observedOrdering
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      completion = onComplete
      inputJob = { cancelRequested = false }
      return true, inputJob
    end
    planner.TaskExplorer = { UsePlannerInputSnapshot = function() return true end }
    planner.TaskListOrdering.BuildNearestTaskList = function(tasks, _, _, ordering)
      observedOrdering = ordering
      return tasks, nil, {}, {}
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.LoadTaskList())
      Harness.assertTrue(planner.SetTaskListOrdering("time"))
      Harness.assertFalse(inputJob.cancelRequested,
        "a sort-only change should leave input capture running")
      completion({ tasks = { { routeKey = "task", kind = "objective" } } })
      while game:RunNextTimer() do end
      Harness.assertEqual("time", observedOrdering,
        "the completed input capture should use the latest sort selection")
    end)

    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    planner.TaskExplorer = oldExplorer
    planner.TaskListOrdering.BuildNearestTaskList = oldBuildTaskList
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task option changes cancel and restart input capture", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({})
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldExplorer = planner.TaskExplorer
    local oldBuildTaskList = planner.TaskListOrdering.BuildNearestTaskList
    local completions, jobs = {}, {}
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      completions[#completions + 1] = onComplete
      jobs[#jobs + 1] = { cancelRequested = false }
      return true, jobs[#jobs]
    end
    planner.TaskExplorer = { UsePlannerInputSnapshot = function() return true end }
    planner.TaskListOrdering.BuildNearestTaskList = function(tasks)
      return tasks, nil, {}, {}
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.LoadTaskList())
      Harness.assertTrue(planner.LoadTaskList())
      Harness.assertTrue(jobs[1].cancelRequested,
        "the stale input capture should be cooperatively cancelled")
      completions[1](nil, "cancelled")
      Harness.assertEqual(2, #completions,
        "the latest task options should start a fresh input capture")
      completions[2]({
        tasks = { { routeKey = "fresh", kind = "objective" } },
      })
      Harness.assertEqual("fresh", planner._taskListSourceTasks[1].routeKey)
    end)

    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    planner.TaskExplorer = oldExplorer
    planner.TaskListOrdering.BuildNearestTaskList = oldBuildTaskList
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task-list travel model yields during an active goal-search slice", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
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
    planner.RouteAnalysis.InitializeSavedVariables({
      taskListOrdering = "nearest",
      taskListOrderingWorkBudgetMS = 8,
    })
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldExplorer = planner.TaskExplorer
    local oldCapture = planner.WorldContext.CaptureTravel
    local oldBuild = planner.TravelTimeModel.Build
    local oldBuildTaskList = planner.TaskListOrdering.BuildNearestTaskList
    local oldNow = planner.Ports.NowMilliseconds
    local travelBuilds = 0
    local orderingBuilds, orderingYields = 0, 0
    local simulatedNow = 0
    planner.Ports.NowMilliseconds = function() return simulatedNow end
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      onComplete({
        tasks = { { routeKey = "task", kind = "objective" } },
        planningContext = { goalState = {} },
      })
      return true, { cancelRequested = false }
    end
    planner.TaskExplorer = { UsePlannerInputSnapshot = function() return true end }
    planner.WorldContext.CaptureTravel = function() return {} end
    planner.TravelTimeModel.Build = function(inputs)
      travelBuilds = travelBuilds + 1
      inputs.yield("test travel build")
      return { travelTime = function() return 1 end }
    end
    planner.TaskListOrdering.BuildNearestTaskList = function(tasks, _, _, _, yieldWork)
      orderingBuilds = orderingBuilds + 1
      if type(yieldWork) == "function" then
        for _ = 1, 3 do
          orderingYields = orderingYields + 1
          simulatedNow = simulatedNow + 4
          yieldWork()
        end
      end
      return tasks, nil, {}, {}
    end

    local ok, failure = pcall(function()
      captured.windows.CreateWindow()
      captured.windows.frame:Show()
      Harness.assertFalse(captured.windows.frame.taskListOptions.shown)
      Harness.assertTrue(planner.LoadTaskList())
      Harness.assertTrue(captured.windows.frame.taskListOptions.shown,
        "task-list controls should appear while source loading is still active")
      captured.windows.frame.goalSearchTiming = {
        sliceStartedAt = planner.Ports.NowMilliseconds(),
      }
      Harness.assertTrue(game:RunNextTimer(), "travel model should begin")
      Harness.assertEqual(1, travelBuilds)
      Harness.assertNotNil(planner._taskListTravelModelJob,
        "the independent model worker should yield instead of monopolizing the timer")
      local observedOrderingYield = false
      while game:RunNextTimer() do
        if orderingYields > 0 and not observedOrderingYield then
          observedOrderingYield = true
          Harness.assertNotNil(planner._taskListOrderingJob,
            "initial task ordering should yield in its own worker")
        end
      end
      Harness.assertNil(planner._taskListTravelModelJob)
      Harness.assertTrue(observedOrderingYield)
      Harness.assertEqual(1, orderingBuilds)
      Harness.assertNil(planner._taskListOrderingJob)
    end)

    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    planner.TaskExplorer = oldExplorer
    planner.WorldContext.CaptureTravel = oldCapture
    planner.TravelTimeModel.Build = oldBuild
    planner.TaskListOrdering.BuildNearestTaskList = oldBuildTaskList
    planner.Ports.NowMilliseconds = oldNow
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("task-list ordering uses configurable work budget and timer delay", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings =
      planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "nearest" })
    Harness.assertEqual(30, settings.taskListOrderingWorkBudgetMS)
    Harness.assertEqual(0, settings.taskListOrderingTimerDelayMS)
    Harness.assertTrue(planner.RouteAnalysis.SetTaskListOrderingWorkBudgetMS(8))
    Harness.assertTrue(planner.RouteAnalysis.SetTaskListOrderingTimerDelayMS(125))
    local invalidBudget, budgetError =
      planner.RouteAnalysis.SetTaskListOrderingWorkBudgetMS(101)
    Harness.assertNil(invalidBudget)
    Harness.assertStringContains(budgetError, "1 to 100 ms")
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "slice-task", points = { { c = 0, x = 1, y = 0 } } },
    }
    planner._taskListTravelTime = function() return 1 end

    local previousNow = planner.Ports.NowMilliseconds
    local previousAfter = planner.Ports.After
    local previousBuild = planner.TaskListOrdering.BuildNearestTaskList
    local now, yields = 0, 0
    local afterDelays = {}
    planner.Ports.NowMilliseconds = function() return now end
    planner.Ports.After = function(delay, callback, label)
      afterDelays[#afterDelays + 1] = delay
      return previousAfter(delay, callback, label)
    end
    planner.TaskListOrdering.BuildNearestTaskList = function(tasks, _, _, _, yieldWork)
      for _ = 1, 5 do
        now = now + 4
        yields = yields + 1
        if yieldWork() == false then return nil, "cancelled" end
      end
      return tasks, nil, {}, {}
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.SetTaskListOrdering("nearest", true, {}))
      Harness.assertTrue(game:RunNextTimer(), "the first ordering timer should run")
      Harness.assertEqual(0, afterDelays[1],
        "the first slice starts immediately")
      Harness.assertEqual(2, yields,
        "the callback should resume twice to consume the configured 8ms work budget")
      Harness.assertEqual(0.125, afterDelays[2],
        "the next callback should use the configured 125ms timer delay")
      Harness.assertNotNil(planner._taskListOrderingJob,
        "ordering should yield to WoW after the callback budget is used")
      Harness.assertTrue(planner.RouteAnalysis.SetIncrementalWorkBudgetMS(12))
      Harness.assertTrue(planner.RouteAnalysis.SetIncrementalWorkTimerDelayMS(0))
      Harness.assertTrue(game:RunNextTimer(),
        "the active ordering should resume with updated timing settings")
      Harness.assertEqual(5, yields,
        "the updated 12ms work budget applies to the next active slice")
      Harness.assertEqual(0, afterDelays[4],
        "the updated zero delay reschedules the active ordering immediately")
      while game:RunNextTimer() do end
      Harness.assertEqual(5, yields)
      Harness.assertNil(planner._taskListOrderingJob)
    end)

    planner.Ports.NowMilliseconds = previousNow
    planner.Ports.After = previousAfter
    planner.TaskListOrdering.BuildNearestTaskList = previousBuild
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("Target Goals loading uses configurable work budget and timer delay", function()
    local game = fixtures.FakeWoWClient.new()
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({})
    Harness.assertTrue(planner.RouteAnalysis.SetIncrementalWorkBudgetMS(8))
    Harness.assertTrue(planner.RouteAnalysis.SetIncrementalWorkTimerDelayMS(125))

    local previousNow = planner.Ports.NowMilliseconds
    local previousAfter = planner.Ports.After
    local previousBuild = planner.RouteAnalysis.BuildPlannerInputSnapshot
    local now, yields = 0, 0
    local afterDelays = {}
    planner.Ports.NowMilliseconds = function() return now end
    planner.Ports.After = function(delay, callback, label)
      afterDelays[#afterDelays + 1] = delay
      return previousAfter(delay, callback, label)
    end
    planner.RouteAnalysis.BuildPlannerInputSnapshot = function()
      for _ = 1, 5 do
        now = now + 4
        yields = yields + 1
        coroutine.yield("loading")
      end
      return nil, "test complete"
    end

    local finished, failure
    local started = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot(nil,
      function(_, reason) finished, failure = true, reason end)
    local ok, testFailure = pcall(function()
      Harness.assertTrue(started)
      Harness.assertTrue(game:RunNextTimer(), "the first loading slice should run")
      Harness.assertEqual(2, yields,
        "loading should resume until the configured 8ms work budget is used")
      Harness.assertEqual(0.125, afterDelays[2],
        "the loading continuation should use the configured 125ms delay")

      Harness.assertTrue(planner.RouteAnalysis.SetIncrementalWorkBudgetMS(12))
      Harness.assertTrue(planner.RouteAnalysis.SetIncrementalWorkTimerDelayMS(0))
      Harness.assertTrue(game:RunNextTimer(),
        "the active load should reschedule with updated timing settings")
      Harness.assertEqual(5, yields,
        "the updated 12ms work budget should apply to the active load")
      Harness.assertEqual(0, afterDelays[#afterDelays],
        "the active load should use the updated zero delay")
      Harness.assertTrue(game:RunNextTimer(), "the load should finish")
      Harness.assertTrue(finished)
      Harness.assertEqual("test complete", failure)
    end)

    planner.Ports.NowMilliseconds = previousNow
    planner.Ports.After = previousAfter
    planner.RouteAnalysis.BuildPlannerInputSnapshot = previousBuild
    Harness.assertTrue(ok, tostring(testFailure))
  end)

  Harness.test("task option changes cancel travel estimation but keep latest ordering", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "nearest" })
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldExplorer = planner.TaskExplorer
    local oldCapture = planner.WorldContext.CaptureTravel
    local oldBuild = planner.TravelTimeModel.Build
    local oldBuildTaskList = planner.TaskListOrdering.BuildNearestTaskList
    local inputCaptures, travelBuilds, observedOrdering = 0, 0, nil
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      inputCaptures = inputCaptures + 1
      onComplete(inputCaptures == 1 and {
        tasks = { { routeKey = "stale", kind = "objective" } },
        planningContext = { goalState = {} },
      } or {
        tasks = { { routeKey = "fresh", kind = "objective" } },
      })
      return true, { cancelRequested = false }
    end
    planner.TaskExplorer = { UsePlannerInputSnapshot = function() return true end }
    planner.WorldContext.CaptureTravel = function() return {} end
    planner.TravelTimeModel.Build = function(inputs)
      travelBuilds = travelBuilds + 1
      inputs.yield("test travel build")
      return { travelTime = function() return 1 end }
    end
    planner.TaskListOrdering.BuildNearestTaskList = function(tasks, _, _, ordering)
      observedOrdering = ordering
      return tasks, nil, {}, {}
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.LoadTaskList())
      local travelJob = planner._taskListTravelModelJob
      Harness.assertNotNil(travelJob)
      Harness.assertTrue(game:RunNextTimer(), "travel model should begin")
      Harness.assertTrue(planner.SetTaskListOrdering("time"))
      Harness.assertFalse(travelJob.cancelRequested,
        "a sort-only change should reuse the travel model")
      Harness.assertTrue(planner.LoadTaskList())
      Harness.assertTrue(travelJob.cancelRequested,
        "changed task options should cancel travel estimation")
      while game:RunNextTimer() do end
      Harness.assertEqual(2, inputCaptures,
        "the changed options should trigger fresh input capture")
      Harness.assertEqual(1, travelBuilds,
        "the stale travel model should stop at its next cooperative yield")
      Harness.assertEqual("fresh", planner._taskListSourceTasks[1].routeKey)
      Harness.assertEqual("time", observedOrdering,
        "the restarted pipeline should use the latest sort method")
    end)

    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    planner.TaskExplorer = oldExplorer
    planner.WorldContext.CaptureTravel = oldCapture
    planner.TravelTimeModel.Build = oldBuild
    planner.TaskListOrdering.BuildNearestTaskList = oldBuildTaskList
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("switching task-list sorting cancels the previous ordering job", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    planner._taskListMode = true
    planner._taskListSourceTasks = {
      { routeKey = "task", points = { { c = 0, x = 1, y = 0 } } },
    }
    planner._taskListTravelTime = function() return 1 end

    Harness.assertTrue(planner.SetTaskListOrdering("time"))
    local previousJob = planner._taskListOrderingJob
    Harness.assertNotNil(previousJob)
    Harness.assertTrue(planner.SetTaskListOrdering("nearest"))
    Harness.assertTrue(previousJob.cancelRequested)
    Harness.assertTrue(previousJob.completed)
    Harness.assertTrue(planner._taskListOrderingJob ~= previousJob,
      "the latest sort should own the active ordering slot")
    while game:RunNextTimer() do end
    Harness.assertEqual("nearest", settings.taskListOrdering)
  end)

  Harness.test("choosing current plan during travel estimation keeps the travel model", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
    })
    local planner = loadPlanner(game)
    planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "nearest" })
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldBuildRoute = planner.RouteAnalysis.BuildRoute
    local oldExplorer = planner.TaskExplorer
    local oldCapture = planner.WorldContext.CaptureTravel
    local oldBuild = planner.TravelTimeModel.Build
    local inputCaptures, travelBuilds, routeBuilds = 0, 0, 0
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      inputCaptures = inputCaptures + 1
      onComplete({
        tasks = { { routeKey = "path-task", kind = "objective" } },
        planningContext = { goalState = {} },
      })
      return true, { cancelRequested = false }
    end
    planner.RouteAnalysis.BuildRoute = function()
      routeBuilds = routeBuilds + 1
      return true
    end
    planner.TaskExplorer = { UsePlannerInputSnapshot = function() return true end }
    planner.WorldContext.CaptureTravel = function() return {} end
    planner.TravelTimeModel.Build = function(inputs)
      travelBuilds = travelBuilds + 1
      inputs.yield("test travel build")
      return {
        travelTime = function() return 1 end,
        travelPath = function() return {} end,
      }
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.LoadTaskList())
      local travelJob = planner._taskListTravelModelJob
      Harness.assertTrue(game:RunNextTimer(), "travel model should begin")
      Harness.assertTrue(planner.SetTaskListOrdering("path"))
      Harness.assertFalse(travelJob.cancelRequested,
        "changing the sorter must not cancel navigation travel data")
      while game:RunNextTimer() do end
      Harness.assertEqual(1, inputCaptures,
        "Path should reuse the already captured planner inputs")
      Harness.assertEqual(1, travelBuilds,
        "the travel model should finish for path-mode navigation")
      Harness.assertTrue(type(planner.RouteOrdering.TravelPath) == "function",
        "the path sorter must retain the travel model")
      Harness.assertEqual(0, routeBuilds,
        "selecting the plan sort must not start route generation")
      Harness.assertEqual("path-task", planner._taskListSourceTasks[1].routeKey)
      Harness.assertFalse(planner._taskListPathActive,
        "without a generated plan, retain the loaded tasks rather than hiding them")
    end)

    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    planner.RouteAnalysis.BuildRoute = oldBuildRoute
    planner.TaskExplorer = oldExplorer
    planner.WorldContext.CaptureTravel = oldCapture
    planner.TravelTimeModel.Build = oldBuild
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("level ordering retains transport-aware task navigation", function()
    local game = fixtures.FakeWoWClient.new({
      worldPosition = { c = 0, x = 0, y = 0 },
      mapPosition = { mapID = 1429, x = 0.4, y = 0.6 },
    })
    local captured, mapWiseTargets = nil, {}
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
    local settings =
      planner.RouteAnalysis.InitializeSavedVariables({ taskListOrdering = "level" })
    settings.routeDisplays = {
      blizzardWaypoint = false, mapWiseRoute = true, tomTomArrow = false,
    }
    planner.Ports.Set("mapwise", { RouteUI = {
      RouteTo = function(self, point)
        mapWiseTargets[#mapWiseTargets + 1] = point
        self.goal = point
        return true
      end,
    } })
    local oldBegin = planner.RouteAnalysis.BeginBuildPlannerInputSnapshot
    local oldCapture = planner.WorldContext.CaptureTravel
    local oldBuild = planner.TravelTimeModel.Build
    local oldMode, oldSteps = planner._taskListMode, planner._taskListSteps
    local oldSourceTasks = planner._taskListSourceTasks
    local oldTravelTime = planner._taskListTravelTime
    local oldTaskListTravelPath = planner._taskListTravelPath
    local oldPath = planner.RouteOrdering.TravelPath
    local oldLegCache = planner.RouteOrdering.TravelLegCache
    local boardingPoint = { c = 0, x = 5, y = 5 }
    local destination = { c = 1, x = 10, y = 10 }
    local travelPath = function()
      return { { k = "flight", a = boardingPoint, b = destination } }
    end
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = function(_, onComplete)
      onComplete({
        tasks = {
          { routeKey = "travel-task", kind = "objective",
            point = destination, points = { destination } },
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
      Harness.assertEqual(0, #(game.listeners.PLAYER_STARTED_MOVING or {}),
        "movement events are not registered before tasks are loaded")
      Harness.assertTrue(planner.LoadTaskList())
      Harness.assertEqual(0, #(game.listeners.PLAYER_STARTED_MOVING or {}),
        "movement events remain inactive while task-list travel estimates load")
      while game:RunNextTimer() do end
      Harness.assertEqual(travelPath, planner.RouteOrdering.TravelPath)
      Harness.assertEqual(travelPath, planner._taskListTravelPath)
      Harness.assertEqual("level", settings.taskListOrdering,
        "building travel data must not change the selected sorter")
      Harness.assertEqual(1, #(game.listeners.PLAYER_STARTED_MOVING or {}),
        "movement events are registered once the task list is published")
      Harness.assertEqual(1, #(game.listeners.PLAYER_STOPPED_MOVING or {}))
      planner.RouteOrdering.TravelPath = nil
      local routed, message = captured.actions.RouteToStep(1)
      Harness.assertTrue(routed, message)
      local walkPoint = planner.RouteOrdering.WalkTarget(planner._taskListSteps[1])
      Harness.assertEqual(boardingPoint, walkPoint,
        "By level navigation should retain the transit point after the route-plan model clears")
      Harness.assertEqual(destination, mapWiseTargets[#mapWiseTargets],
        "MapWise should keep routing to the task's actual destination")
    end)
    planner.RouteAnalysis.BeginBuildPlannerInputSnapshot = oldBegin
    planner.WorldContext.CaptureTravel = oldCapture
    planner.TravelTimeModel.Build = oldBuild
    planner._taskListMode, planner._taskListSteps = oldMode, oldSteps
    planner._taskListSourceTasks = oldSourceTasks
    planner._taskListTravelTime = oldTravelTime
    planner._taskListTravelPath = oldTaskListTravelPath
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

  Harness.test("active repeatable child quests are not planned as a second pickup", function()
    local library = {}
    for _, file in ipairs({ "GoalModel.lua", "GoalPlanner.lua", "GoalQuestDiscovery.lua" }) do
      loadAddonChunk(file, library)
    end
    local records = {
      [20] = { id = 20, questLevel = 10, childQuests = { 21 } },
      [21] = { id = 21, questLevel = 10, repeatable = true, parentQuest = 20 },
    }
    local provider = {
      GetQuestIDs = function() return { 20, 21 } end,
      GetQuest = function(_, questID) return records[questID] end,
      EvaluatePotential = function(_, state, options)
        Harness.assertTrue(options.allowRepeatableQuestIDs[21])
        return { questIDs = state.activeQuests[21] and { 21 } or {} }
      end,
      EvaluateQuestIDs = function(_, state, questIDs)
        local available = {}
        local result = {}
        for _, questID in ipairs(questIDs) do
          available[questID] = not state.activeQuests[questID]
            and not state.completedQuests[questID]
          if available[questID] then result[#result + 1] = questID end
        end
        return { questIDs = result, available = available, records = records }
      end,
      StateInputIDs = function(_, questID) return { questID } end,
    }
    local activeState = {
      level = 10,
      activeQuests = { [21] = true },
      completedQuests = {},
    }
    local routeStops = {
      { kind = "objective", questID = 20, routeKey = "quest-objective:20:1" },
      { kind = "objective", questID = 21, routeKey = "quest-objective:21:1" },
      { kind = "turnin", questID = 21, routeKey = "quest-turnin:21" },
    }
    local starterQuestIDs
    local build, buildError = library.GoalQuestDiscovery.ForBuild(
      routeStops, activeState,
      { goals = { { id = 1, type = library.GoalModel.TYPE_QUEST, target = 20 } } },
      provider, { questIDs = {}, records = records }, 10, false, {
        collectStarters = function(_, questIDs)
          starterQuestIDs = questIDs
          return {}, nil
        end,
        attachFutureStages = function(stops) return stops end,
      })

    Harness.assertNotNil(build, buildError)
    for _, questID in ipairs(starterQuestIDs or {}) do
      Harness.assertFalse(21 == questID,
        "an active repeatable quest must not acquire a second pickup")
    end
    for _, stop in ipairs(build.conditionalStops) do
      Harness.assertFalse(stop.kind == "availableQuest" and stop.questID == 21)
    end

    local afterTurnIn = {
      level = 10,
      activeQuests = {},
      completedQuests = { [21] = true },
    }
    local discovered, _, discoveryError =
      build.discoverStops(afterTurnIn, build.initialAvailability)
    Harness.assertNotNil(discovered, discoveryError)
    Harness.assertEqual(0, #discovered,
      "the handed-in repeatable quest is not rediscovered as available")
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
          kind = "objective", questID = 13, questLevel = 4,
          dungeonRegion = {
            regionKey = "dungeon:1",
            dungeonKey = "1",
            dungeonName = "Test",
            entrancePoints = { { c = 0, x = 10, y = 0 } },
          },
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
      Harness.assertEqual(2, #stops)
      Harness.assertEqual(13, stops[1].questID)
      Harness.assertEqual(13, stops[2].questID)
      Harness.assertEqual("dungeon:1", stops[2].dungeonRegion.regionKey,
        "the discovered task carries its dungeon region directly")
      Harness.assertNil(warning)
      Harness.assertEqual(1, #build.discoverStops({ level = 3 }))
      Harness.assertEqual(0, #build.discoverStops({ level = 3 }))
      Harness.assertEqual(pass, starterReads)
      Harness.assertEqual(pass, stageReads)
    end
  end)

  Harness.test("future scaled quests use the effective simulated level", function()
    local library = {
      QuestieData = {
        EffectiveQuestLevel = function(quest, playerLevel)
          if quest.questLevel == -1 then
            return math.max(quest.requiredLevel, playerLevel)
          end
          return quest.questLevel
        end,
      },
    }
    for _, file in ipairs({ "GoalModel.lua", "GoalPlanner.lua", "GoalQuestDiscovery.lua" }) do
      loadAddonChunk(file, library)
    end
    local records = { [10] = { questLevel = -1, requiredLevel = 1 } }
    local provider = {
      GetQuest = function(_, id) return records[id] end,
      GetQuestIDs = function() return { 10 } end,
    }
    local sources = {
      collectStarters = function(_, ids)
        Harness.assertEqual(1, #ids)
        return {
          { kind = "availableQuest", questID = 10, questLevel = -1,
            routeKey = "quest-accept:10" },
        }
      end,
      attachFutureStages = function(stops)
        stops[#stops + 1] = {
          kind = "objective", questID = 10, questLevel = -1,
          futureQuestStage = true, routeKey = "quest-objective:10:1",
        }
        return stops
      end,
    }
    local build, buildError = library.GoalQuestDiscovery.ForBuild(
      {}, { level = 1 }, { goals = {} }, provider,
      { questIDs = {}, records = {} }, 4, true, sources)
    Harness.assertNotNil(build, buildError)
    local byRouteKey = {}
    for _, stop in ipairs(build.conditionalStops) do
      byRouteKey[stop.routeKey] = stop
    end
    Harness.assertEqual(1, byRouteKey["quest-accept:10"].questLevel)
    Harness.assertTrue(byRouteKey["quest-accept:10"].questLevelDynamic)
    Harness.assertEqual(1, byRouteKey["quest-objective:10:1"].questLevel)
    Harness.assertTrue(byRouteKey["quest-objective:10:1"].questLevelDynamic)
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
    local projected, assumed, warning = planner.TaskExplorerPlannerRows.ProjectRecommendedAbandons(snapshot)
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
    local rows = planner.TaskExplorerPlannerRows.PreSearchExclusionRows({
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
    Harness.assertEqual("cleared", snapshot.status)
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

  Harness.test("headless planner-input capture keeps tasks when player coordinates are unavailable", function()
    local settings = {
      goalFilters = noQuestGoalFilters(),
      availableQuestBlacklist = {},
    }
    local prepared, prepareError =
      ToDo.RouteAnalysis.BuildPlannerInputSnapshot(settings)
    Harness.assertTrue(type(prepared) == "table", tostring(prepareError))
    prepared = ToDo.RouteSourceCache.Clone(prepared)
    prepared.tasks = {
      {
        kind = "objective",
        routeKey = "quest-objective:81951:goal:1:1",
        questID = 81951,
        questTitle = "Coordinate-free task",
        questLevel = 10,
        objectiveIndex = 1,
        objectiveText = "Complete the objective",
        point = { c = 0, x = 10, y = 10 },
      },
    }
    local originalPlayer = ToDo.WorldContext.Player
    local originalRouteOrigin = ToDo.WorldContext.RouteOrigin
    ToDo.WorldContext.Player = function()
      return nil, "The player is not in a detected instance."
    end
    ToDo.WorldContext.RouteOrigin = function()
      return nil, "The player is not in a detected instance."
    end
    local snapshot, snapshotError = ToDo.RouteAnalysis.BuildSnapshot(
      settings, nil, true, nil, false, prepared)
    ToDo.WorldContext.Player = originalPlayer
    ToDo.WorldContext.RouteOrigin = originalRouteOrigin

    Harness.assertTrue(type(snapshot) == "table", tostring(snapshotError))
    Harness.assertEqual("planner-inputs-ready", snapshot.status)
    Harness.assertEqual(1, snapshot.summary.collectedTaskCount)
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

    Harness.assertEqual("blocked", summary.status)
    Harness.assertEqual(2, summary.mappedTaskCount)
    Harness.assertEqual(2, summary.unmappedTaskCount)
    Harness.assertEqual(2, summary.blockingCount)
    Harness.assertEqual(1, summary.unmappedBySource["Quest objectives"])
    Harness.assertEqual(1, summary.unmappedBySource["Available quests"])
    Harness.assertStringContains(message, "Route preflight blocked")
    Harness.assertStringContains(message, "Missing objective")
    Harness.assertStringContains(message, "Missing pickup")

    local blockedSummary, blockedMessage =
      ToDo.RouteAnalysis.BuildMappingPreflight({}, {
        {
          title = "Quest objectives",
          items = {
            {
              title = "Broken chain",
              task = { kind = "objective", questID = 10 },
            },
          },
        },
      }, {
        relevantQuestIDs = { [10] = true },
        unplannableQuests = {
          { questID = 10, questTitle = "Broken chain", blockedKey = "quest-turnin:999" },
          { questID = 20, questTitle = "Other quest", blockedKey = "missing" },
        },
      })
    Harness.assertEqual("blocked", blockedSummary.status)
    Harness.assertEqual(2, blockedSummary.blockingCount)
    Harness.assertEqual(1, blockedSummary.unplannableQuestCount)
    Harness.assertStringContains(blockedMessage, "Search will not start")
    Harness.assertStringContains(blockedMessage, "quest-turnin:999")

    local fallbackSummary = ToDo.RouteAnalysis.BuildMappingPreflight({}, {
      {
        title = "Items",
        items = {
          {
            title = "Unknown source",
            task = { kind = "unknownSource", unknownSourceFallback = true },
          },
        },
      },
    })
    Harness.assertEqual(0, fallbackSummary.blockingCount,
      "the explicit unknown-source fallback remains allowed")

    local orderingSummary, orderingMessage =
      ToDo.RouteAnalysis.BuildMappingPreflight({}, {
        {
          title = "Quest objectives",
          items = {
            {
              title = "Missing objective",
              task = { kind = "objective", questID = 501 },
            },
          },
        },
      }, { goalSearchEnabled = false })
    Harness.assertEqual("unresolved", orderingSummary.status)
    Harness.assertEqual(0, orderingSummary.blockingCount)
    Harness.assertStringContains(orderingMessage, "Starting route ordering")

    local unmarkedFallbackSummary = ToDo.RouteAnalysis.BuildMappingPreflight({}, {
      {
        title = "Items",
        items = {
          { title = "Unresolved item", task = { kind = "unknownSource" } },
        },
      },
    })
    Harness.assertEqual(1, unmarkedFallbackSummary.blockingCount,
      "only the explicit fallback is exempt from preflight")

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

  Harness.test("route-only quest fallbacks unblock routes without mapping source tasks", function()
    local questID = 81951
    local handIn = {
      kind = "turnin",
      questID = questID,
      routeKey = "quest-turnin:81951",
      points = { { c = 0, x = 25, y = 30 } },
    }
    local firstObjective = {
      kind = "objective",
      questID = questID,
      questObjectiveIndex = 1,
      routeKey = "quest-objective:81951:1",
    }
    local secondObjective = {
      kind = "objective",
      questID = questID,
      questObjectiveIndex = 2,
      routeKey = "quest-objective:81951:2",
    }
    local unmappedRows = {
      { title = "Find the first item", reason = "No source location.",
        task = firstObjective },
      { title = "Find the second item", reason = "No source location.",
        task = secondObjective },
      { title = "Return the quest", reason = "An unfinished objective is unmapped.",
        task = handIn },
    }
    local stops = {}

    local added = ToDo.RouteAnalysis.PrepareUnmappedQuestRouteFallbacks(
      stops, unmappedRows)
    Harness.assertEqual(3, added)
    Harness.assertEqual(3, #unmappedRows,
      "the objective and turn-in source tasks remain visible as unmapped")
    Harness.assertTrue(firstObjective.routeFallbackAvailable)
    Harness.assertTrue(secondObjective.routeFallbackAvailable)
    Harness.assertStringContains(unmappedRows[1].reason,
      "assumes this objective is at the quest hand-in location")
    Harness.assertEqual("questHandIn", stops[1].routeFallbackSource)
    Harness.assertTrue(stops[2].routeOnlyFallback)
    Harness.assertEqual("knownHandIn", stops[3].routeFallbackSource)
    Harness.assertTrue(stops[3].routeOnlyFallback)
    Harness.assertEqual(2, #stops[3].requiredStopKeys,
      "the known hand-in waits for both approximate objective stops")
    Harness.assertTrue(handIn.routeFallbackAvailable)

    local summary = ToDo.RouteAnalysis.BuildMappingPreflight(stops, {
      { title = "Quest objectives", items = unmappedRows },
    })
    Harness.assertEqual("unresolved", summary.status)
    Harness.assertEqual(3, summary.unmappedTaskCount)
    Harness.assertEqual(0, summary.blockingCount,
      "successfully approximated objectives no longer block route generation")

    local dungeonRegion = {
      regionKey = "test-dungeon",
      dungeonName = "Test Dungeon",
      entrancePoints = { { c = 0, x = 50, y = 60 } },
    }
    local dungeonObjective = {
      kind = "objective",
      questID = 90001,
      questObjectiveIndex = 1,
      dungeonRegion = dungeonRegion,
    }
    local dungeonRows = {
      { title = "Find the dungeon objective", task = dungeonObjective },
    }
    local dungeonStops = {}
    Harness.assertEqual(1,
      ToDo.RouteAnalysis.PrepareUnmappedQuestRouteFallbacks(
        dungeonStops, dungeonRows))
    Harness.assertEqual("dungeonEntrance", dungeonStops[1].routeFallbackSource)
    Harness.assertEqual(dungeonRegion, dungeonStops[1].dungeonRegion)
    local preparedDungeonStops, preparationError =
      ToDo.DungeonTravel.Prepare(dungeonStops)
    Harness.assertNotNil(preparedDungeonStops, preparationError)
    Harness.assertEqual("test-dungeon", preparedDungeonStops[1].dungeonRegionKey)
    Harness.assertEqual(50, preparedDungeonStops[1].point.x)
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
    local allZonesSignature = signature({
      origin = inputs.origin,
      routeObjective = inputs.routeObjective,
      routeZoneScope = "all",
      hearthstoneDestination = inputs.hearthstoneDestination,
    })
    Harness.assertEqual(previousSignature, allZonesSignature,
      "the default scope preserves existing route signatures")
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

    local startLocationChanged, startLocationReason = decision(previous, {
      {
        kind = "objective",
        questID = 101,
        point = { c = 0, x = 10, y = 20 },
        questStartPoints = { { c = 0, x = 5, y = 6 } },
      },
    }, previousSignature, signature(inputs), false)
    Harness.assertEqual("rebuild", startLocationChanged)
    Harness.assertEqual("route task state changed", startLocationReason)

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

    local scopedInputs = {
      origin = inputs.origin,
      routeObjective = inputs.routeObjective,
      routeZoneScope = "100",
      hearthstoneDestination = inputs.hearthstoneDestination,
    }
    local scopeChanged, scopeReason = decision(previous, {
      { kind = "objective", questID = 101, point = { c = 0, x = 10, y = 20 } },
    }, previousSignature, signature(scopedInputs), false)
    Harness.assertEqual("rebuild", scopeChanged)
    Harness.assertEqual("route planning inputs changed", scopeReason)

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
    Harness.assertEqual(7002, getQuestID({ kind = "turnin", questID = 7002 }))
    Harness.assertNil(getQuestID({ kind = "flightPath" }))
  end)

  Harness.test("quest location zones aggregate pickup and turn-in task points", function()
    local oldSourceTasks = ToDo._taskListSourceTasks
    ToDo._taskListSourceTasks = {
      {
        kind = "availableQuest",
        questID = 7001,
        points = {
          { zoneName = "Durotar" },
          { zoneName = "Durotar" },
        },
      },
      {
        kind = "objective",
        questID = 7001,
        questStartPoints = {
          { zoneName = "Durotar" },
          { zoneName = "The Barrens" },
        },
      },
      {
        kind = "turnin",
        questID = 7001,
        points = {
          { zoneName = "Ashenvale" },
          { zoneName = "Ashenvale" },
        },
      },
      {
        kind = "turnin",
        questID = 9001,
        points = { { zoneName = "Mulgore" } },
      },
    }

    local ok, locations = pcall(ToDo.QuestOpening.GetQuestLocationZones, 7001)
    ToDo._taskListSourceTasks = oldSourceTasks

    Harness.assertTrue(ok, tostring(locations))
    Harness.assertEqual(2, #locations.pickup)
    Harness.assertEqual("Durotar", locations.pickup[1])
    Harness.assertEqual("The Barrens", locations.pickup[2])
    Harness.assertEqual(1, #locations.dropoff)
    Harness.assertEqual("Ashenvale", locations.dropoff[1])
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
      { { kind = "objective", questID = 7004 }, 7004 },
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

    tooltip.lines = {}
    tooltip.shown = false
    Harness.assertTrue(ToDo.QuestOpening.ShowStepTooltip({}, {
      kind = "recipeVendorReminder",
      recipeID = 15855,
      recipeName = "Test recipe",
    }))
    Harness.assertEqual("Recipe ID: 15855", tooltip.lines[1])
    Harness.assertTrue(tooltip.shown)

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
    local settings = ToDo.RouteAnalysis.InitializeSavedVariables({})
    local projection = ToDo.AvailableQuest.projection
    local traceState = ToDo.RouteEventTraceState
    local originalSignature = traceState.RouteSignature
    local originalNearestRefresh = ToDo.RequestNearestTaskListRefresh
    local originalMovementCheck = ToDo.CheckTaskListMovementResort
    local nearestRefreshTrigger
    local movementChecks, movementReset, movementForced = 0, nil, nil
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
    ToDo.RequestNearestTaskListRefresh = function(trigger, reloadSources)
      nearestRefreshTrigger = trigger
    end
    ToDo.CheckTaskListMovementResort = function(resetOrigin, forceRefresh)
      movementChecks = movementChecks + 1
      movementReset, movementForced = resetOrigin, forceRefresh
    end

    local ok, failure = pcall(ToDo.HandleAddonEvent, "ZONE_CHANGED_NEW_AREA")
    Harness.assertTrue(ok, tostring(failure))
    Harness.assertNil(nearestRefreshTrigger,
      "zone changes do not reorder the Task List by default")
    settings.taskListRecalculateTravelAfterMovement = true
    ok, failure = pcall(ToDo.HandleAddonEvent, "ZONE_CHANGED_NEW_AREA")

    traceState.RouteSignature = originalSignature
    ToDo.RequestNearestTaskListRefresh = originalNearestRefresh
    ToDo.CheckTaskListMovementResort = originalMovementCheck
    ToDo.AvailableQuest.projection = projection
    Harness.assertTrue(ok, tostring(failure))
    Harness.assertNil(nearestRefreshTrigger,
      "zone changes refresh travel estimates instead of requesting a source refresh")
    Harness.assertEqual(1, movementChecks)
    Harness.assertTrue(movementReset)
    Harness.assertTrue(movementForced,
      "a zone change refreshes estimates immediately, regardless of movement distance")
    Harness.assertEqual(0, availabilityReads,
      "moving between zones must not reevaluate all available quests")
    Harness.assertEqual(0, signatureReads,
      "zone changes must not hash the route when no task state changed")
    settings.taskListRecalculateTravelAfterMovement = false
  end)

  Harness.test("quest progress updates loaded rows without refreshing the Task List", function()
    local game = fixtures.FakeWoWClient.new({
      quests = { [3764] = true },
      questObjectives = {
        [3764] = { [1] = {
          text = "Un'Goro Soil: 0/20",
          current = 0,
          required = 20,
          complete = false,
        } },
      },
    })
    installFakeUI(game)
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "level"
    planner._taskListMode = true
    planner._taskListPathActive = false
    local objective = {
      kind = "objective", questID = 3764, questObjectiveIndex = 1,
      routeKey = "quest-objective:3764:1", objectiveCurrent = 0,
      objectiveRequired = 20, objectiveCurrentKnown = true,
    }
    local turnIn = {
      kind = "turnin", questID = 3764, routeKey = "quest-turnin:3764",
      futureTurnIn = true,
    }
    planner._taskListSourceTasks = { objective, turnIn }
    planner._taskListSteps = { objective, turnIn }

    local refreshCalls, reorderCalls = 0, 0
    local originalRefresh = planner.RequestNearestTaskListRefresh
    local originalQueue = planner.RouteSourceCache.Queue
    local originalReposition = planner.RepositionTaskListQuests
    local queuedSourceRefreshes = 0
    planner.RequestNearestTaskListRefresh = function()
      refreshCalls = refreshCalls + 1
      return false
    end
    planner.RepositionTaskListQuests = function(...)
      reorderCalls = reorderCalls + 1
      return originalReposition(...)
    end

    planner.HandleAddonEvent("QUEST_LOG_UPDATE")
    planner.RouteSourceCache.Queue = function(...)
      queuedSourceRefreshes = queuedSourceRefreshes + 1
      return originalQueue(...)
    end
    game.actionState.questObjectives[3764][1].current = 10
    planner.HandleAddonEvent("QUEST_LOG_UPDATE")
    game.actionState.questReadyToTurnIn[3764] = true
    game.actionState.questObjectives[3764][1].complete = true
    game.actionState.questObjectives[3764][1].current = 20
    planner.HandleAddonEvent("QUEST_LOG_UPDATE")

    planner.RequestNearestTaskListRefresh = originalRefresh
    planner.RouteSourceCache.Queue = originalQueue
    planner.RepositionTaskListQuests = originalReposition
    Harness.assertEqual(0, refreshCalls)
    Harness.assertEqual(0, reorderCalls,
      "ordinary progress and readiness must preserve the selected row order")
    Harness.assertEqual(0, queuedSourceRefreshes,
      "quest actions must not evaluate task sources")
    Harness.assertEqual(20, objective.objectiveCurrent)
    Harness.assertTrue(objective.objectiveSatisfied)
    Harness.assertNil(turnIn.futureTurnIn,
      "the already-loaded hand-in becomes current in place")
  end)

  Harness.test("targeted Task List refresh queue does not reload all sources", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local planner = loadPlanner(game)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    planner._taskListMode = true
    planner._taskListPathActive = false

    local scheduled, refreshedIDs, acceptedIDs, fullReloads
    fullReloads = 0
    local originalAfter = planner.Ports.After
    local originalRefresh = planner.RefreshNearestTaskListQuestSources
    local originalLoad = planner.LoadTaskList
    planner.Ports.After = function(_, callback)
      scheduled = callback
      return true
    end
    planner.RefreshNearestTaskListQuestSources = function(questIDs, completedQuestIDs)
      refreshedIDs = questIDs
      acceptedIDs = completedQuestIDs
      return true
    end
    planner.LoadTaskList = function()
      fullReloads = fullReloads + 1
      return true
    end

    local ok, failure = pcall(function()
      local requested = planner.RequestNearestTaskListRefresh(
        "QUEST_ACCEPTED", false, { [3764] = true }, { [3764] = true })
      Harness.assertTrue(requested)
      Harness.assertTrue(type(scheduled) == "function",
        "the targeted refresh should use the existing coalescing queue")
      scheduled()
    end)

    planner.Ports.After = originalAfter
    planner.RefreshNearestTaskListQuestSources = originalRefresh
    planner.LoadTaskList = originalLoad
    Harness.assertTrue(ok, tostring(failure))
    Harness.assertTrue(refreshedIDs[3764])
    Harness.assertTrue(acceptedIDs[3764],
      "the targeted refresh must preserve which quest was confirmed accepted")
    Harness.assertEqual(0, fullReloads)
  end)

  Harness.test("by-level Task List schedules refresh from its loaded snapshot", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local planner = loadPlanner(game)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "level"
    planner._taskListMode = true
    planner._taskListPathActive = false

    local scheduled, refreshCount
    refreshCount = 0
    local originalAfter = planner.Ports.After
    local originalRefresh = planner.RefreshNearestTaskListFromLoadedSources
    planner.Ports.After = function(_, callback)
      scheduled = callback
      return true
    end
    planner.RefreshNearestTaskListFromLoadedSources = function()
      refreshCount = refreshCount + 1
      return true
    end

    local ok, failure = pcall(function()
      Harness.assertTrue(planner.RequestNearestTaskListRefresh(
        "QUEST_TURNED_IN", false))
      Harness.assertTrue(type(scheduled) == "function",
        "By level should use the existing refresh queue")
      scheduled()
    end)

    planner.Ports.After = originalAfter
    planner.RefreshNearestTaskListFromLoadedSources = originalRefresh
    Harness.assertTrue(ok, tostring(failure))
    Harness.assertEqual(1, refreshCount,
      "the level ordering should refresh and reorder its loaded task snapshot")
  end)

  Harness.test("targeted quest refresh replaces only that quest's Task List tasks", function()
    local game = fixtures.FakeWoWClient.new({
      quests = { [3764] = true },
      questObjectives = {
        [3764] = { [1] = {
          text = "Un'Goro Soil: 20/20",
          current = 20,
          required = 20,
          complete = true,
        } },
      },
    })
    installFakeUI(game)
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "nearest"
    planner._taskListMode = true
    planner._taskListPathActive = false
    game.actionState.questReadyToTurnIn[3764] = true

    local acceptedPickup = {
      kind = "availableQuest",
      questID = 3764,
      routeKey = "quest-accept:3764",
    }
    local oldObjective = {
      kind = "objective",
      questID = 3764,
      routeKey = "quest-objective:3764:goal:1:1",
    }
    local oldCraft = {
      kind = "craft",
      questID = 3764,
      routeKey = "craft:quest-objective:3764:goal:1:1:100",
    }
    local unrelatedTask = {
      kind = "classSkill",
      spellID = 12345,
      routeKey = "class-skill:12345",
    }
    planner._taskListSourceTasks = {
      acceptedPickup, oldObjective, oldCraft, unrelatedTask,
    }
    planner._taskListSteps = {
      acceptedPickup, oldObjective, oldCraft, unrelatedTask,
    }
    planner.RoutePlannerInputSnapshot.current = {
      tasks = { oldObjective, oldCraft, unrelatedTask },
      taskListSeedTasks = {
        acceptedPickup, oldObjective, oldCraft, unrelatedTask,
      },
      optionalTasks = {},
      planningContext = {},
    }
    planner.RoutePlannerInputSnapshot.staleReason = nil

    local freshHandIn = {
      kind = "turnin",
      questID = 3764,
      routeKey = "quest-turnin:3764",
      point = { c = 1, x = 0.25, y = 0.75, n = "Current hand-in" },
    }
    local originalCollect = planner.QuestObjectiveProgress.CollectStops
    local originalReposition = planner.RepositionTaskListQuests
    local collectedObjectives, collectedTurnIns, repositionedQuestIDs
    planner.QuestObjectiveProgress.CollectStops = function(_, objectives, turnIns)
      collectedObjectives, collectedTurnIns = objectives, turnIns
      return { freshHandIn }, 0, nil, {}
    end
    planner.RepositionTaskListQuests = function(questIDs)
      repositionedQuestIDs = questIDs
      return true
    end

    local refreshed, refreshError = planner.RefreshNearestTaskListQuestSources(
      { [3764] = true }, { [3764] = true })

    planner.QuestObjectiveProgress.CollectStops = originalCollect
    planner.RepositionTaskListQuests = originalReposition
    Harness.assertTrue(refreshed, tostring(refreshError))
    Harness.assertEqual(0, #collectedObjectives)
    Harness.assertEqual(3764, collectedTurnIns[1])
    Harness.assertTrue(repositionedQuestIDs[3764])
    Harness.assertEqual(3, #planner._taskListSourceTasks)
    local refreshedPickup
    for _, task in ipairs(planner._taskListSourceTasks) do
      if task.routeKey == "quest-accept:3764" then refreshedPickup = task end
    end
    Harness.assertTrue(refreshedPickup and refreshedPickup.objectiveSatisfied == true,
      "the accepted pickup must be retained as a completed task")
    Harness.assertTrue(refreshedPickup ~= acceptedPickup,
      "completion must not mutate the previously published pickup record")
    Harness.assertEqual(freshHandIn.routeKey, planner._taskListSourceTasks[3].routeKey)
    Harness.assertEqual("Current hand-in", planner._taskListSourceTasks[3].point.n)
    Harness.assertTrue(planner._taskListSourceTasks[2] == unrelatedTask,
      "unrelated source tasks must be retained")
    local snapshot = planner.RoutePlannerInputSnapshot.Get()
    Harness.assertNil(planner.RoutePlannerInputSnapshot.staleReason,
      "a targeted quest refresh must not make a Path build require reload")
    Harness.assertEqual(3, #snapshot.taskListSeedTasks)
    Harness.assertTrue(snapshot.taskListSeedTasks[1].objectiveSatisfied,
      "the planner snapshot must retain the accepted pickup as completed")
    Harness.assertEqual(freshHandIn.routeKey, snapshot.taskListSeedTasks[3].routeKey)
    Harness.assertEqual(2, #snapshot.tasks)
    Harness.assertEqual(freshHandIn.routeKey, snapshot.tasks[2].routeKey)
    local filters = {}
    for _, tabID in ipairs({ "quests", "flight", "skills" }) do
      for _, option in ipairs(planner.GoalFilters.GetExplorerOptions(tabID)) do
        filters[option.id] = planner.GoalFilters.IsEnabled(option.id) == true
      end
    end
    snapshot.filters = filters
    local fullReloads, pathBuilds = 0, 0
    local originalBuildRoute = planner.RouteAnalysis.BuildRoute
    local originalLoadTaskList = planner.LoadTaskList
    planner.RouteAnalysis.BuildRoute = function()
      pathBuilds = pathBuilds + 1
      return true
    end
    planner.LoadTaskList = function()
      fullReloads = fullReloads + 1
      return true
    end
    local pathStarted, pathError = planner.SetTaskListOrdering("path")
    planner.RouteAnalysis.BuildRoute = originalBuildRoute
    planner.LoadTaskList = originalLoadTaskList
    Harness.assertTrue(pathStarted, tostring(pathError))
    Harness.assertEqual(0, pathBuilds)
    Harness.assertEqual(0, fullReloads,
      "consuming the plan sort after the targeted update must not reload tasks")
  end)

  Harness.test("quest refresh follows all prepared availability relationships", function()
    local library = {}
    for _, fileName in ipairs({
      "GoalModel.lua", "GoalPlanner.lua", "QuestAvailability.lua",
      "RouteConstraints.lua", "GoalQuestDiscovery.lua",
    }) do
      loadAddonChunk(fileName, library)
    end
    local questIDs = { 101 }
    local records = { [101] = { id = 101, questLevel = 1 } }
    local relationships = {
      [102] = { preQuestSingle = { 101 } },
      [103] = { preQuestGroup = { 101 } },
      [104] = { parentQuest = 101 },
      [105] = { nextQuestInChain = 101 },
      [106] = { exclusiveTo = { 101 } },
      [107] = { availableStartingWith = 101 },
      [108] = { availableUntilCompleted = 101 },
      [109] = { disabledByQuest = 101 },
      [110] = { breadcrumbForQuestId = 101 },
      [111] = { breadcrumbs = { 101 } },
      [282] = { exclusiveTo = { 287 }, preQuestSingle = { 218 },
        nextQuestInChain = 420 },
      [287] = {},
    }
    for questID, relation in pairs(relationships) do
      questIDs[#questIDs + 1] = questID
      records[questID] = { id = questID, questLevel = 1 }
      for key, value in pairs(relation) do records[questID][key] = value end
    end
    local provider = library.QuestAvailability.New({
      GetQuestIDs = function() return questIDs end,
      GetQuest = function(_, questID) return records[questID] end,
    })
    provider.EvaluatePotential = function() return { questIDs = questIDs } end
    local availability = { questIDs = questIDs, available = {}, records = records }
    local routeStops = {}
    for _, questID in ipairs(questIDs) do
      availability.available[questID] = true
      routeStops[#routeStops + 1] = {
        kind = "availableQuest", questID = questID, questLevel = 1,
      }
    end
    local discovery, discoveryError = library.GoalQuestDiscovery.ForBuild(
      routeStops, { level = 1, activeQuests = {}, completedQuests = {} },
      { goals = {} }, provider, availability, 10, true, {})
    Harness.assertNotNil(discovery, discoveryError)

    local affected, affectedError = ToDo.TaskListQuestIDsAffectedByRefresh(
      { [101] = true }, { discovery = discovery })
    Harness.assertNotNil(affected, affectedError)
    for questID = 102, 111 do
      Harness.assertTrue(affected[questID],
        "quest #" .. questID .. " references the changed quest through availability metadata")
    end

    local after282 = ToDo.TaskListQuestIDsAffectedByRefresh(
      { [282] = true }, { discovery = discovery })
    local after287 = ToDo.TaskListQuestIDsAffectedByRefresh(
      { [287] = true }, { discovery = discovery })
    Harness.assertNil(after282[287],
      "the real one-way 282 -> 287 exclusiveTo record stays directed")
    Harness.assertTrue(after287[282],
      "quest 282's availability reads the state of exclusive quest 287")
    local blocked282 = provider:EvaluateQuestIDs({
      level = 60, activeQuests = {}, completedQuests = { [218] = true, [287] = true },
    }, { 282 })
    Harness.assertEqual("exclusive_quest", blocked282.excluded[282])
    local available287 = provider:EvaluateQuestIDs({
      level = 60, activeQuests = {}, completedQuests = { [218] = true, [282] = true },
    }, { 287 })
    Harness.assertTrue(available287.available[287],
      "quest 282's one-way record does not lock quest 287")
  end)

  Harness.test("quest turn-in activates a loaded future pickup in by-level Task List", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local planner = loadPlanner(game)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "level"
    planner._taskListMode = true
    planner._taskListPathActive = false

    local completedObjective = {
      kind = "objective",
      questID = 101,
      routeKey = "quest-objective:101:1",
    }
    local futurePickup = {
      kind = "availableQuest",
      questID = 102,
      routeKey = "quest-accept:102",
      futureUntilAccepted = true,
      futureQuestStage = true,
      plannedForAvailableQuestID = 102,
      requiredStopKeys = { "quest-turnin:101" },
    }
    local unrelatedFuturePickup = {
      kind = "availableQuest",
      questID = 103,
      routeKey = "quest-accept:103",
      futureUntilAccepted = true,
      futureQuestStage = true,
      plannedForAvailableQuestID = 103,
      requiredStopKeys = { "quest-turnin:99" },
    }
    local newlyUnavailablePickup = {
      kind = "availableQuest",
      questID = 104,
      routeKey = "quest-accept:104",
    }
    local relatedFuturePickup = {
      kind = "availableQuest",
      questID = 105,
      routeKey = "quest-accept:105",
      futureUntilAccepted = true,
      futureQuestStage = true,
      plannedForAvailableQuestID = 105,
    }
    planner._taskListSourceTasks = {
      completedObjective, futurePickup, unrelatedFuturePickup,
      newlyUnavailablePickup, relatedFuturePickup,
    }
    planner._taskListSteps = {
      completedObjective, futurePickup, unrelatedFuturePickup,
      newlyUnavailablePickup, relatedFuturePickup,
    }
    planner.RoutePlannerInputSnapshot.current = {
      tasks = {
        completedObjective, futurePickup, unrelatedFuturePickup,
        newlyUnavailablePickup, relatedFuturePickup,
      },
      taskListSeedTasks = {
        completedObjective, futurePickup, unrelatedFuturePickup,
        newlyUnavailablePickup, relatedFuturePickup,
      },
      optionalTasks = {},
      planningContext = {
        goalState = { completedQuests = { [99] = true, [101] = true } },
        discovery = {
          affectedQuestIDs = function(questID)
            return questID == 101 and { 102, 104, 105 } or {}
          end,
        },
        availableQuestProjection = {
          availability = {
            available = { [102] = true, [103] = true, [104] = false, [105] = false },
          },
        },
      },
    }

    local orderedBy
    local originalSetOrdering = planner.SetTaskListOrdering
    planner.SetTaskListOrdering = function(ordering)
      orderedBy = ordering
      return true
    end
    local refreshed, refreshError =
      planner.RefreshNearestTaskListQuestSources({ [101] = true })
    planner.SetTaskListOrdering = originalSetOrdering

    Harness.assertTrue(refreshed, tostring(refreshError))
    Harness.assertEqual("level", orderedBy,
      "the non-travel ordering should resort from the refreshed loaded tasks")
    Harness.assertEqual(3, #planner._taskListSourceTasks)
    local activated = planner._taskListSourceTasks[1]
    Harness.assertEqual(102, activated.questID)
    Harness.assertNil(activated.futureUntilAccepted)
    Harness.assertNil(activated.futureQuestStage)
    Harness.assertNil(activated.plannedForAvailableQuestID)
    Harness.assertNil(activated.requiredStopKeys,
      "the completed prerequisite should no longer block the loaded pickup")
    local unchanged = planner._taskListSourceTasks[2]
    Harness.assertEqual(103, unchanged.questID)
    Harness.assertTrue(unchanged.futureUntilAccepted,
      "an unrelated available pickup must not be activated by this turn-in")
    Harness.assertEqual("quest-turnin:99", unchanged.requiredStopKeys[1],
      "an unrelated completed quest dependency must not be changed")
    Harness.assertEqual(105, planner._taskListSourceTasks[3].questID)
    Harness.assertTrue(planner._taskListSourceTasks[3].futureUntilAccepted,
      "an affected row already locked as Future stays visible as Future")
    for _, task in ipairs(planner._taskListSourceTasks) do
      Harness.assertFalse(task.questID == 104,
        "an affected actionable pickup that became unavailable must be removed")
    end
  end)

  Harness.test("quest turn-in activates a newly available cached pickup in place", function()
    local game = fixtures.FakeWoWClient.new()
    installFakeUI(game)
    local planner = loadPlanner(game)
    loadAddonChunk("RouteActionConfirmation.lua", planner)
    planner.HandleAddonEvent("ADDON_LOADED", "ToDoTracker")
    local settings = planner.RouteAnalysis.InitializeSavedVariables({})
    settings.taskListOrdering = "level"
    planner._taskListMode = true
    planner._taskListPathActive = false

    local handIn = {
      kind = "turnin",
      questID = 101,
      routeKey = "quest-turnin:101",
    }
    local nextPickup = {
      kind = "availableQuest",
      questID = 102,
      routeKey = "quest-accept:102",
      futureUntilAccepted = true,
      futureQuestStage = true,
      plannedForAvailableQuestID = 102,
      requiredStopKeys = { "quest-turnin:101" },
    }
    local unrelatedPickup = {
      kind = "availableQuest",
      questID = 103,
      routeKey = "quest-accept:103",
      futureUntilAccepted = true,
      futureQuestStage = true,
      plannedForAvailableQuestID = 103,
      requiredStopKeys = { "quest-turnin:99" },
    }
    local tasks = { handIn, nextPickup, unrelatedPickup }
    planner._taskListSourceTasks = tasks
    planner._taskListSteps = { handIn, unrelatedPickup }
    planner.RoutePlannerInputSnapshot.Set({
      tasks = { handIn, nextPickup, unrelatedPickup },
      taskListSeedTasks = { handIn, nextPickup, unrelatedPickup },
      optionalTasks = {},
      planningContext = {
        goalState = { activeQuests = {}, completedQuests = {} },
        discovery = {
          affectedQuestIDs = function(questID)
            return questID == 101 and { 102 } or {}
          end,
        },
        availableQuestProjection = {
          availability = { available = { [102] = false, [103] = false } },
        },
      },
    }, false)

    local originalReconcile =
      planner.RouteActionIntegration.ReconcilePlannerQuestState
    local originalQueue = planner.RouteSourceCache.Queue
    local originalSetOrdering = planner.SetTaskListOrdering
    local sourceEvaluations, reorderCalls = 0, 0
    planner.RouteActionIntegration.ReconcilePlannerQuestState =
      function(snapshot)
        local updated = planner.RouteSourceCache.CopyFields(snapshot)
        local context = planner.RouteSourceCache.CopyFields(snapshot.planningContext)
        local state = planner.RouteSourceCache.CopyFields(context.goalState)
        state.completedQuests = planner.RouteSourceCache.CopyFields(
          state.completedQuests)
        state.completedQuests[101] = true
        context.goalState = state
        local projection = planner.RouteSourceCache.CopyFields(
          context.availableQuestProjection)
        local availability = planner.RouteSourceCache.CopyFields(
          projection.availability)
        availability.available = planner.RouteSourceCache.CopyFields(
          availability.available)
        availability.available[102] = true
        projection.availability = availability
        context.availableQuestProjection = projection
        updated.planningContext = context
        return updated
      end
    planner.RouteSourceCache.Queue = function(...)
      sourceEvaluations = sourceEvaluations + 1
      return originalQueue(...)
    end
    planner.SetTaskListOrdering = function()
      reorderCalls = reorderCalls + 1
      return true
    end

    local ok, failure = pcall(function()
      local handled, _, _, taskListUpdated =
        planner.RouteActionIntegration.ReconcileQuest("QUEST_TURNED_IN", 101, {
          addedQuestIDs = {},
          removedQuestIDs = { [101] = true },
          confirmedTurnInQuestIDs = { [101] = true },
          changedQuestIDs = { [101] = true },
          quests = {},
          objectives = {},
        })

      Harness.assertTrue(handled)
      Harness.assertTrue(taskListUpdated)
      Harness.assertEqual(0, sourceEvaluations,
        "turn-in activation must use the already-loaded task snapshot")
      Harness.assertEqual(0, reorderCalls,
        "turn-in activation must preserve the existing Task List order")
      Harness.assertEqual(2, #planner._taskListSourceTasks)
      Harness.assertEqual(102, planner._taskListSourceTasks[1].questID)
      Harness.assertNil(planner._taskListSourceTasks[1].futureUntilAccepted)
      Harness.assertNil(planner._taskListSourceTasks[1].futureQuestStage)
      Harness.assertNil(planner._taskListSourceTasks[1].plannedForAvailableQuestID)
      Harness.assertNil(planner._taskListSourceTasks[1].requiredStopKeys)
      Harness.assertTrue(planner._taskListSourceTasks[2].futureUntilAccepted,
        "an unrelated future pickup remains future")
      Harness.assertEqual(103, planner._taskListSteps[1].questID,
        "the existing row keeps its position")
      Harness.assertTrue(planner._taskListSteps[1].futureUntilAccepted,
        "an unrelated future row remains future")
      Harness.assertEqual(102, planner._taskListSteps[2].questID,
        "the newly available pickup is added to the ordered steps")
      Harness.assertNil(planner._taskListSteps[2].futureQuestStage)
      local snapshot = planner.RoutePlannerInputSnapshot.Get()
      Harness.assertNil(snapshot.taskListSeedTasks[2].futureQuestStage,
        "the cached seed snapshot must match the visible task state")
    end)

    planner.RouteActionIntegration.ReconcilePlannerQuestState = originalReconcile
    planner.RouteSourceCache.Queue = originalQueue
    planner.SetTaskListOrdering = originalSetOrdering
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("bag updates coalesce before route work", function()
    local previousWow = ToDo.Ports.Get("wow")
    local traceState = ToDo.RouteEventTraceState
    local originalSignature = traceState.RouteSignature
    local originalReconcile = ToDo.RouteActionIntegration.ReconcileBagItemObjectives
    local originalObserve = ToDo.RouteActionIntegration.ObservePlannerCharacterInput
    local signatureReads, reconcileCalls, observeCalls = 0, 0, 0
    local reconciledIDs
    local game = fixtures.FakeWoWClient.new()
    ToDo.Ports.Set("wow", game)
    traceState.RouteSignature = function(...)
      signatureReads = signatureReads + 1
      return originalSignature(...)
    end
    ToDo.RouteActionIntegration.ObservePlannerCharacterInput = function()
      observeCalls = observeCalls + 1
      return true, nil, true, { { itemID = 9000 + observeCalls, delta = 1 } }
    end
    ToDo.RouteActionIntegration.ReconcileBagItemObjectives = function(_, changedIDs)
      reconcileCalls = reconcileCalls + 1
      reconciledIDs = changedIDs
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
      Harness.assertEqual(2, #reconciledIDs,
        "the debounce must retain every changed item ID in the burst")
      Harness.assertEqual(9001, reconciledIDs[1])
      Harness.assertEqual(9002, reconciledIDs[2])
      Harness.assertEqual(0, signatureReads,
        "bag progress does not need whole-route signature comparisons")
    end)

    while game:PendingTimerCount() > 0 do game:RunNextTimer() end
    ToDo.Ports.Set("wow", previousWow)
    traceState.RouteSignature = originalSignature
    ToDo.RouteActionIntegration.ObservePlannerCharacterInput = originalObserve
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

  Harness.test("MapWise navigation selects and pins the mixed route", function()
    local selectedIndex
    local routeUI = {
      ShowRoute = function(self, index, userSelected)
        selectedIndex = index
        self.selectedIndex = index
        self.userSelected = userSelected
      end,
    }

    local selected, reason = ToDo.MapWiseNavigation.SelectMixedRoute(routeUI)
    Harness.assertTrue(selected, reason)
    Harness.assertEqual(3, selectedIndex)
    Harness.assertEqual(3, routeUI.selectedIndex)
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

  Harness.test("quest link insertion adds a draft without sending it", function()
    local previousGame = ToDo.Ports.Get("wow")
    local game = fixtures.FakeWoWClient.new()
    local insertedLink, openedDraft, sent
    game.GetQuestLink = function(questID)
      Harness.assertEqual(7005, questID)
      return "|Hquest:7005|h[Example quest]|h"
    end
    game.ChatEdit_GetActiveWindow = function() return {} end
    game.ChatEdit_InsertLink = function(link) insertedLink = link end
    game.ChatFrame_OpenChat = function(text) openedDraft = text end
    game.SendChatMessage = function() sent = true end
    ToDo.Ports.Set("wow", game)

    local ok, failure = pcall(function()
      local inserted, reason = ToDo.QuestOpening.InsertLink(7005)
      Harness.assertTrue(inserted, reason)
      Harness.assertEqual("|Hquest:7005|h[Example quest]|h", insertedLink)
      Harness.assertNil(openedDraft, "an active chat edit box receives the link")
      Harness.assertNil(sent, "inserting a link must not send chat")

      game.ChatEdit_GetActiveWindow = function() return nil end
      inserted, reason = ToDo.QuestOpening.InsertLink(7005)
      Harness.assertTrue(inserted, reason)
      Harness.assertEqual("|Hquest:7005|h[Example quest]|h", openedDraft)
      Harness.assertNil(sent, "opening a chat draft must not send it")

      game.GetQuestLink = function() return nil end
      inserted, reason = ToDo.QuestOpening.InsertLink(7005)
      Harness.assertFalse(inserted)
      Harness.assertStringContains(reason, "not in your quest log")
      Harness.assertEqual("|Hquest:7005|h[Example quest]|h", openedDraft,
        "a quest without a link must not replace the chat draft")
    end)
    ToDo.Ports.Set("wow", previousGame)
    Harness.assertTrue(ok, tostring(failure))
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
    local region = {
      regionKey = "dungeon:drowned",
      dungeonName = "The Drowned City",
      entrancePoints = { entrance },
    }
    local stops = {
      {
        kind = "objective",
        questTitle = "Dungeon quest",
        points = { objective },
        dungeonRegion = region,
      },
      { kind = "objective", questTitle = "Other task", points = { other } },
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

  Harness.test("unmapped dungeon objectives keep region metadata without entry tasks", function()
    local other = { kind = "objective", questTitle = "Other task" }
    local objective = {
      title = "Dungeon quest — Shady Saltseers",
      reason = "No in-dungeon coordinates are available.",
      task = {
        kind = "objective",
        questTitle = "Dungeon quest",
        objectiveText = "Collect Voodoo Infused Artifacts",
        dungeonRegion = {
          regionKey = "dungeon:drowned",
          dungeonName = "The Drowned City",
          entrancePoints = { { c = 0, x = 10, y = 0 } },
        },
      },
    }
    local generalUnmapped = { title = "Unmapped task", reason = "No location." }
    local afterRouteKey, visibleGroups = ToDo.TaskListOrdering.PartitionUnmappedRows({
      { title = "Quest objectives", items = { objective } },
      { title = "Other tasks", items = { generalUnmapped } },
    }, { other })
    local displaySteps = routeOrdering.BuildDisplaySteps({ other }, {}, afterRouteKey)

    Harness.assertEqual(1, #displaySteps)
    Harness.assertEqual("task", displaySteps[1].type)
    Harness.assertEqual(other, displaySteps[1].task)
    Harness.assertEqual(2, #visibleGroups)
    Harness.assertEqual(objective, visibleGroups[1].items[1])
    Harness.assertEqual(generalUnmapped, visibleGroups[2].items[1])
    Harness.assertEqual("dungeon:drowned", objective.task.dungeonRegion.regionKey)
  end)

  Harness.test("route list inserts a header where the zone or dungeon changes", function()
    local game = fixtures.FakeWoWClient.new()
    local planner = loadPlanner(game)
    local names = { [1429] = "Elwynn Forest", [1436] = "Westfall" }
    game.C_Map.GetMapInfo = function(mapID) return { name = names[mapID] } end
    local region = {
      regionKey = "dungeon:vc",
      dungeonKey = "vc",
      dungeonName = "The Deadmines",
      entrancePoints = { { c = 0, x = 3, y = 0, zone = "1436" } },
    }
    local stops = {
      { kind = "turnin", point = { c = 0, x = 0, y = 0, zone = "1429" } },
      { kind = "objective", point = { c = 0, x = 1, y = 0, zone = "1429" } },
      { kind = "objective", point = { c = 0, x = 2, y = 0, zone = "1436" } },
      { kind = "objective", dungeonRegion = region,
        dungeonRegionKey = region.regionKey,
        point = { c = 0, x = 3, y = 0, zone = "1436" } },
      { kind = "turnin", point = { c = 0, x = 4, y = 0, zone = "1436" } },
    }
    local headers = {}
    for _, displayStep in ipairs(planner.RouteOrdering.BuildDisplaySteps(stops, {})) do
      if displayStep.type == "zone" then
        headers[#headers + 1] = displayStep.stepIndex .. ":" .. displayStep.name
      end
    end
    Harness.assertEqual("1:Elwynn Forest,3:Westfall,4:Dungeon: The Deadmines,5:Westfall",
      table.concat(headers, ","))
  end)

  Harness.test("route list resolves named zones and clears stale headers", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    local stops = {
      { kind = "objective", point = { c = 0, x = 0, y = 0, zone = "Northshire" } },
      {
        kind = "objective",
        dungeonRegionKey = "dungeon:test",
        dungeonName = "Test Dungeon",
        point = { c = 0, x = 1, y = 0 },
      },
      { kind = "objective" },
      { kind = "objective", point = { c = 0, x = 2, y = 0, zone = "Westfall" } },
      { kind = "objective", zoneName = 1429 },
    }
    local headers = {}
    for _, displayStep in ipairs(planner.RouteOrdering.BuildDisplaySteps(stops, {})) do
      if displayStep.type == "zone" then
        headers[#headers + 1] = displayStep.stepIndex .. ":" .. displayStep.name
      end
    end
    Harness.assertEqual(
      "1:Northshire,2:Dungeon: Test Dungeon,4:Westfall,5:Map 1429",
      table.concat(headers, ","))
  end)

  Harness.test("travel diagnostic distinguishes absent tasks from unlocated tasks", function()
    local planner = loadPlanner(fixtures.FakeWoWClient.new())
    local previousMode = planner._taskListMode
    local previousSteps = planner._taskListSteps
    local previousEstimates = planner.TaskListEstimates
    local previousPathActive = planner._taskListPathActive
    local previousPlayer = planner.WorldContext.Player
    local previousPrint = _G.print
    local output = {}
    planner._taskListMode = true
    planner._taskListPathActive = true
    planner._taskListSteps = {
      {
        questID = 3661,
        kind = "objective",
        routeKey = "quest-objective:3661:goal:1:1",
        points = { { c = 1, x = 0.3, y = 0.4, zoneName = "Northshire" } },
        routeCandidates = { { c = 1, x = 0.3, y = 0.4, zoneName = "Northshire" } },
      },
    }
    planner._taskListSteps.goalSearch = {
      status = "bestFound",
      publishedBestRoutePreserved = true,
    }
    planner._taskListSteps.routeBuildProvisional = true
    planner.TaskListEstimates = {
      GetCurrent = function(step, field) return step and step[field] end,
    }
    planner.WorldContext.Player = function() return { c = 0, x = 0, y = 0 } end
    _G.print = function(message) output[#output + 1] = message end
    local ok, failure = pcall(function()
      Harness.assertFalse(planner.RouteOrdering.PrintTravelBreakdown(3661))
      Harness.assertStringContains(output[1], "is present, but its route step has no valid world point")
      output = {}
      Harness.assertTrue(planner.RouteOrdering.PrintTravelStatus(3661))
      local statusOutput = table.concat(output, "\n")
      Harness.assertStringContains(statusOutput, "pathActive=true")
      Harness.assertStringContains(statusOutput, "templatePreserved=true")
      Harness.assertStringContains(statusOutput, "candidatePoint=valid")
      Harness.assertStringContains(statusOutput, "candidateZone=Northshire")
      output = {}
      Harness.assertFalse(planner.RouteOrdering.PrintTravelBreakdown(999))
      Harness.assertStringContains(output[1], "is not present in the current task list or route")
    end)
    planner._taskListMode = previousMode
    planner._taskListSteps = previousSteps
    planner.TaskListEstimates = previousEstimates
    planner._taskListPathActive = previousPathActive
    planner.WorldContext.Player = previousPlayer
    _G.print = previousPrint
    Harness.assertTrue(ok, tostring(failure))
  end)

  Harness.test("item task source plans compare activity costs by category", function()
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
      objectiveTaskType = "collect",
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      objectiveRequired = 1,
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
    local options = edges.sourceOptions[2]

    Harness.assertFalse(edges.sourceOptions[1])
    Harness.assertEqual("vendor", options[1].category)
    Harness.assertEqual("Thor", options[1].point.targetName)
    Harness.assertEqual(50, options[1].totalSeconds)
    Harness.assertEqual("farming", options[2].category)
    Harness.assertEqual("Defias Thug", options[2].point.targetName)
    Harness.assertEqual(175, options[2].totalSeconds)
    Harness.assertEqual("auctionHouse", options[3].category)
    Harness.assertEqual(500, options[3].totalSeconds)
  end)

  Harness.test("bank contents seen at the banker stay listed as an item source after closing", function()
    local previousSettings = ToDo.RouteAnalysis.InitializeSavedVariables()
    ToDo.RouteAnalysis.InitializeSavedVariables({})
    local previousWow = ToDo.Ports.Get("wow")
    local game = fixtures.FakeWoWClient.new({ bank = { [2589] = 3 } })
    game.worldPosition = { c = 0, x = 25, y = 0 }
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
      local savedCard = ToDo.RouteOrdering.ItemSourceOptionCards({}, 2589)[1]
      Harness.assertEqual(25, savedCard.point.x,
        "opening the bank records a navigable location")

      game.bank[2589] = 5
      ToDo.HandleAddonEvent("PLAYERBANKSLOTS_CHANGED")
      drainTimers()
      Harness.assertEqual("Or: Bank · 5 stored · last seen <1h ago", bankLine())

      game.worldPosition = { c = 0, x = 10, y = 0 }
      ToDo.SaveBankSnapshot("Second banker")
      game.bank[2589] = 2
      ToDo.SaveBankSnapshot("Partial bank stock")
      game.worldPosition = { c = 0, x = 0, y = 0 }
      local partialTask = {
        kind = "objective",
        objectiveTaskType = "collect",
        objectiveCurrent = 0,
        objectiveCurrentKnown = true,
        objectiveRequired = 5,
        itemSourceItemID = 2589,
        mobXPTargets = { { npcID = 7, dropRatePercent = 100 } },
        routeCandidates = {
          { c = 0, x = 50, y = 0, itemSourceCategory = "farming",
            dropNPCID = 7, targetName = "Spider" },
        },
      }
      local partialPlan = ToDo.RouteOrdering.EstimateItemCompletionPlan(
        partialTask, game.worldPosition,
        function(from, point) return math.abs(point.x - from.x) end, 10)
      Harness.assertEqual("bankAndfarming", partialPlan.category)
      Harness.assertEqual(10, partialPlan.point.x,
        "the plan begins at the nearest known banker")
      Harness.assertEqual(2, partialPlan.steps[1].count)
      Harness.assertEqual(3, partialPlan.steps[2].count)
      Harness.assertEqual(230, partialPlan.totalSeconds,
        "bank travel, onward travel, and remaining farming work are combined")
      local fullBankTask = {}
      for key, value in pairs(partialTask) do fullBankTask[key] = value end
      fullBankTask.objectiveRequired = 2
      local fullBankPlan = ToDo.RouteOrdering.EstimateItemCompletionPlan(
        fullBankTask, game.worldPosition,
        function(from, point) return math.abs(point.x - from.x) end, 10)
      Harness.assertEqual("bank", fullBankPlan.category)
      Harness.assertEqual(10, fullBankPlan.totalSeconds,
        "sufficient bank stock avoids farming activity")
      game.bank[2589] = 5
      game.worldPosition = { c = 0, x = 10, y = 0 }
      ToDo.SaveBankSnapshot("Restore bank stock")
      game.worldPosition = { c = 0, x = 0, y = 0 }

      local auctionHouse = { c = 0, x = 100, y = 0,
        itemSourceCategory = "auctionHouse" }
      local task = {
        kind = "objective", itemSourceItemID = 2589,
        point = auctionHouse, routeCandidates = { auctionHouse },
      }
      local edges = ToDo.RouteOrdering.BuildTaskEdges({
        { kind = "turnin", point = game.worldPosition }, task,
      }, function(from, point) return math.abs(point.x - from.x) end)
      local options = edges.sourceOptions[2]
      local bankOption
      for _, option in ipairs(options) do
        if option.category == "bank" then bankOption = option end
      end
      Harness.assertNotNil(bankOption,
        "bank is offered as a task source with a saved location")
      Harness.assertEqual(10, bankOption.point.x,
        "the nearest previously visited banker is selected")
      Harness.assertEqual(10, bankOption.seconds,
        "bank source travel time is estimated from the current origin")
      local taskListEdges = ToDo.RouteOrdering.BuildTaskListEdges({
        { kind = "turnin", point = game.worldPosition }, task,
      }, game.worldPosition, function(from, point) return math.abs(point.x - from.x) end,
      "nearest")
      local taskListBankOption
      for _, option in ipairs(taskListEdges.sourceOptions[2]) do
        if option.category == "bank" then taskListBankOption = option end
      end
      Harness.assertNotNil(taskListBankOption)
      Harness.assertEqual(10, taskListBankOption.seconds,
        "Task List source cards also receive the bank travel estimate")
      local projectedEdges = ToDo.RouteOrdering.BuildTaskListEdges({
       { kind = "objective", point = auctionHouse },
      }, game.worldPosition, function(from, point) return math.abs(point.x - from.x) end,
      "nearest")
      Harness.assertFalse(projectedEdges.sourceOptions[1],
       "temporary ordering projections do not own current item sources")
      local boundEdges = ToDo.RouteOrdering.BindTaskListEdgeSources(
       projectedEdges, { task },
       function(from, point) return math.abs(point.x - from.x) end)
      Harness.assertNotNil(boundEdges)
      local reboundBankOption
      for _, option in ipairs(boundEdges.sourceOptions[1]) do
       if option.category == "bank" then reboundBankOption = option end
      end
      Harness.assertNotNil(reboundBankOption,
       "edge source lookups are rebound to canonical task records")
      Harness.assertEqual(10, reboundBankOption.seconds)
      local sourceCards = ToDo.RouteOrdering.ItemSourceOptionCards(options, 2589)
      Harness.assertEqual(10, sourceCards[#sourceCards].point.x)
      Harness.assertTrue(sourceCards[#sourceCards].detail:find("~10s away", 1, true) ~= nil)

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

  Harness.test("travel model yields while preparing large transport snapshots", function()
    local nodes, flights = {}, {}
    for index = 1, 128 do
      nodes[index] = { c = 0, x = index, y = 0, z = 1, f = "A" }
      flights[index] = { [index % 128 + 1] = { s = 1 } }
    end
    local clock, yields = 0, 0
    local options = {
      mapWiseData = { nodes = nodes, flights = flights },
      geometry = ToDo.WorldGeometry,
      movement = { { name = "Walk", speed = 7, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { nodes = {} },
      nowMilliseconds = function() clock = clock + 10; return clock end,
      yield = function()
        yields = yields + 1
        coroutine.yield()
      end,
    }
    local builder = coroutine.create(function()
      return ToDo.TravelTimeModel.Build(options)
    end)
    local model, modelError
    repeat
      local resumed, built, reason = coroutine.resume(builder)
      Harness.assertTrue(resumed, built)
      model, modelError = built, reason
    until coroutine.status(builder) == "dead"
    Harness.assertNotNil(model, modelError)
    Harness.assertTrue(yields > 0, "snapshot preparation should yield between slices")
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
    local assumedInputs = changed("flightPathProfile", { knownFlightPaths = {} })
    assumedInputs.assumeAllFlightPathsDiscovered = true
    local assumed, assumptionError = library.TravelTimeModel.Build(assumedInputs)
    Harness.assertNotNil(assumed, assumptionError)
    local characterState = { knownFlightPaths = {}, flightPathStatuses = {} }
    Harness.assertEqual(20, assumed.travelTimeForState(from, to, characterState))
    Harness.assertNil(characterState.knownFlightPaths[101],
      "the plan-only transport assumption must not change character state")
    Harness.assertNil(characterState.knownFlightPaths[102])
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

  Harness.test("travel model uses straight line for nearby player legs only", function()
    local origin = { c = 0, x = 0, y = 0 }
    local near = {
      c = 0, x = ToDo.TravelTimeModel.NEARBY_PLAYER_STRAIGHT_WALK_YARDS, y = 0,
    }
    local far = { c = 0, x = near.x + 1, y = 0 }
    local networkCalls = 0
    local geometry = {
      Distance = ToDo.WorldGeometry.Distance,
      WalkingDistance = function(a, b)
        networkCalls = networkCalls + 1
        return ToDo.WorldGeometry.Distance(a, b) * 2
      end,
      WalkTime = function(distance, movement) return distance / movement[1].speed end,
    }
    local model, modelError = ToDo.TravelTimeModel.Build({
      mapWiseData = { nodes = {}, flights = {}, ships = {} },
      geometry = geometry,
      movement = { { name = "Walk", speed = 1, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { nodes = {} },
    })
    Harness.assertNotNil(model, modelError)

    Harness.assertEqual(near.x, model.travelTime(origin, near, origin))
    Harness.assertEqual(near.x * 2 + 2, model.travelTime(origin, far, origin))
    Harness.assertEqual(2, model.travelTime(near, far, origin),
      "task-to-task legs must retain walking-network estimates")
    Harness.assertEqual(near.x, model.travelTime(near, origin, near),
      "the direct-walk origin follows the current player after a re-sort")
    Harness.assertEqual(2, networkCalls,
      "the walking network is skipped only for the nearby player leg")
  end)

  Harness.test("Task List ranks nearby player objectives by straight-line distance", function()
    local origin = { c = 0, x = 0, y = 0 }
    local near = { c = 0, x = 300, y = 0 }
    local far = { c = 0, x = 401, y = 0 }
    local networkCalls = 0
    local geometry = {
      Distance = ToDo.WorldGeometry.Distance,
      WalkingDistance = function(a, b)
        networkCalls = networkCalls + 1
        local distance = ToDo.WorldGeometry.Distance(a, b)
        if a.x == 0 and b.x == 300 or a.x == 300 and b.x == 0 then
          return distance * 3
        end
        return distance
      end,
      WalkTime = function(distance, movement) return distance / movement[1].speed end,
    }
    local model, modelError = ToDo.TravelTimeModel.Build({
      mapWiseData = { nodes = {}, flights = {}, ships = {} },
      geometry = geometry,
      movement = { { name = "Walk", speed = 1, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { nodes = {} },
    })
    Harness.assertNotNil(model, modelError)

    local ordered = ToDo.TaskListOrdering.BuildNearestTaskList({
      { routeKey = "far", kind = "objective", points = { far } },
      { routeKey = "near", kind = "objective", points = { near } },
    }, origin, model.travelTime, "travel", nil, { includeActivityTime = false })

    Harness.assertEqual("near", ordered[1].routeKey)
    Harness.assertEqual("far", ordered[2].routeKey)
    Harness.assertEqual(1, networkCalls,
      "the near objective skips the network while the 401-yard task does not")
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

  Harness.test("route ordering supplies its current position to the travel model", function()
    local origin = { c = 0, x = 25, y = 30 }
    local task = { c = 0, x = 35, y = 30 }
    local modelOrigin
    local route, _, _, failure = ToDo.RouteOptimizer.OrderStops({
      { kind = "objective", points = { task } },
    }, origin, {
      buildTravelModel = function()
        return function(from, _, nearbyOrigin)
          if from == origin then modelOrigin = nearbyOrigin end
          return 10
        end
      end,
    })

    Harness.assertNotNil(route, failure)
    Harness.assertEqual(origin, modelOrigin)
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
    Harness.assertNil(state.flightPathStatuses[42],
      "preflight must not alter captured flight-path status")
    verified, reason = ToDo.TravelTimeModel.ValidateStops(tasks, start,
      function(a, b) return travel(a, b, state) end, {
        state = state, travelTimeForState = travel,
      })
    Harness.assertNil(verified)
  end)

  Harness.test("unknown intermediate flight paths do not block direct travel", function()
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
    Harness.assertEqual(30, model.travelTimeForState(west, east, state),
      "known endpoints should be connected through an undiscovered intermediate")
    local verified, reason = ToDo.TravelTimeModel.ValidateStops({
      { kind = "flightPath", flightPathID = 2, point = middle },
      { kind = "objective", point = east },
    }, west, model.travelTime, { state = state, travelTimeForState = model.travelTimeForState })
    Harness.assertTrue(verified, reason)
    Harness.assertNil(state.knownFlightPaths[2])
  end)

  Harness.test("travel time skips hubs that cannot beat direct walking", function()
    local destinationHubChecks = 0
    local geometry = {
      Distance = ToDo.WorldGeometry.Distance,
      WalkingDistance = function(a, b)
        if a.x == 50 and b.x >= 1000 or b.x == 50 and a.x >= 1000 then
          destinationHubChecks = destinationHubChecks + 1
        end
        return math.abs(b.x - a.x)
      end,
      WalkTime = function(distance, movement)
        return distance / movement[1].speed
      end,
    }
    local nodes, knownNodes = {}, {}
    for index = 1, 20 do
      local id = 9800 + index
      nodes[id] = { c = 0, x = index * 1000, y = 0, z = index, f = "A" }
      knownNodes[tostring(id)] = { status = "discovered" }
    end
    local model, modelError = ToDo.TravelTimeModel.Build({
      mapWiseData = { nodes = nodes, flights = {}, ships = {} },
      geometry = geometry,
      movement = { { name = "Walk", speed = 1, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { nodes = knownNodes },
    })
    Harness.assertNotNil(model, modelError)

    local origin = { c = 0, x = 0, y = 0 }
    local destination = { c = 0, x = 50, y = 0 }
    destinationHubChecks = 0
    Harness.assertEqual(50, model.travelTime(origin, destination))
    Harness.assertEqual(0, destinationHubChecks,
      "hubs whose approach cost already exceeds direct walking should be pruned")
  end)

  Harness.test("travel time evaluates lower-cost hubs before pruning", function()
    local remoteHubChecks = 0
    local nodes, knownNodes = {}, {}
    nodes[1] = { c = 0, x = 0, y = 0, z = 1, f = "A" }
    knownNodes["1"] = { status = "discovered" }
    for index = 2, 9 do
      nodes[index] = {
        c = 0, x = (index - 1) * 100, y = 0, z = index, f = "A",
      }
      knownNodes[tostring(index)] = { status = "discovered" }
    end
    nodes[10] = { c = 0, x = 900, y = 0, z = 10, f = "A" }
    knownNodes["10"] = { status = "discovered" }
    local geometry = {
      Distance = ToDo.WorldGeometry.Distance,
      WalkingDistance = function(a, b)
        if (a.x >= 100 and a.x <= 800 and b.x == 1000)
          or (b.x >= 100 and b.x <= 800 and a.x == 1000) then
          remoteHubChecks = remoteHubChecks + 1
        end
        return math.abs(b.x - a.x)
      end,
      WalkTime = function(distance, movement) return distance / movement[1].speed end,
    }
    local model, modelError = ToDo.TravelTimeModel.Build({
      mapWiseData = {
        nodes = nodes,
        flights = { [1] = { [10] = { s = 10 } } },
        ships = {},
      },
      geometry = geometry,
      movement = { { name = "Walk", speed = 1, cast = 0 } },
      playerFaction = "Alliance",
      flightPathProfile = { nodes = knownNodes },
    })
    Harness.assertNotNil(model, modelError)

    remoteHubChecks = 0
    Harness.assertEqual(120,
      model.travelTime({ c = 0, x = 0, y = 0 }, { c = 0, x = 1000, y = 0 }))
    Harness.assertEqual(1, remoteHubChecks,
      "a useful transit hub should lower the bound before distant hubs are checked")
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
    local callsAfterFirstEstimate = distanceCalls
    Harness.assertEqual(100, cold.travelTime(
      { c = from.c, x = from.x, y = from.y },
      { c = to.c, x = to.x, y = to.y }))
    Harness.assertEqual(callsAfterFirstEstimate, distanceCalls,
      "equal-coordinate point copies reuse the exact travel result")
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

  Harness.test("direct flight timing aggregates intermediate segments once", function()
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
    Harness.assertEqual(70, beforeSeconds,
      "two ride segments should be charged with one boarding wait")
    Harness.assertEqual(beforeSeconds, afterSeconds,
      "discovering an intermediate stop must not change direct-flight timing")
    local legs = model.travelPath(start, destination)
    Harness.assertEqual(1, #legs, "intermediate flight segments should be one travel leg")
    Harness.assertEqual(9801, legs[1].fromTaxi)
    Harness.assertEqual(9803, legs[1].toTaxi)
    Harness.assertEqual(60, legs[1].ride)
    Harness.assertEqual(10, legs[1].wait)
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

  Harness.test("a quest hand-in follows its acceptance task", function()
    local pickupKey = "quest-accept:1234"
    local turnInKey = "quest-turnin:1234"
    local route, _, _, failure = routeOrdering.OrderStops({
      {
        kind = "availableQuest",
        questID = 1234,
        routeKey = pickupKey,
        followupStopKeys = { turnInKey },
        points = { { c = 0, x = 200, y = 0 } },
      },
      {
        kind = "turnin",
        questID = 1234,
        routeKey = turnInKey,
        requiredStopKeys = { pickupKey },
        futureTurnIn = true,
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

    local dungeonObjective = {
      kind = "objective",
      objectiveTaskType = "kill",
      objectiveRequired = 2,
      objectiveCurrent = 0,
      objectiveCurrentKnown = true,
      requiredStopKeys = { "dungeon-entry:test" },
      point = { recordID = 702 },
      mobXPTargets = {
        { npcID = 702, minLevel = 20, maxLevel = 20 },
      },
    }
    local dungeonSeconds = projection.EstimateTaskSeconds({
      { kind = "dungeonEntry", routeKey = "dungeon-entry:test" },
      { kind = "dungeonEntry", routeKey = "dungeon-entry:test" },
      dungeonObjective,
      { kind = "objective", objectiveTaskType = "collect" },
    }, false, 19)
    Harness.assertEqual(5 * 60, dungeonSeconds,
      "dungeon entry costs no activity time; its objective uses the mob-level multiplier")
    Harness.assertEqual(4 * 60,
      projection.EstimateStopTaskSeconds(dungeonObjective, 19))
    Harness.assertEqual(60,
      projection.EstimateStopTaskSeconds(dungeonObjective, 21),
      "dungeon objective activity time decreases as player level rises")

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
      ToDo.RouteTaskPresentation.TaskEstimateDescription({
        estimatedTravelSeconds = 90,
        estimatedTaskSeconds = 30,
        estimatedTotalSeconds = 120,
        projectedXP = 123,
      }))
    Harness.assertStringContains(
      ToDo.RouteTaskPresentation.TaskEstimateDescription({
        estimatedTravelSeconds = 60,
        estimatedTaskSeconds = 0,
        estimatedTotalSeconds = 60,
      }),
      "XP estimate unavailable")
    local heading, travelEstimate = ToDo.RouteTaskPresentation.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "improving",
      routeBuildGoalUnverified = false,
      estimatedTravelSeconds = 3665,
    }, 3)
    Harness.assertEqual(
      "ROUTE TASKS (3) - FINDING A BETTER SOLUTION", heading)
    Harness.assertEqual("Estimated total travel: 1h 01m", travelEstimate)

    heading = ToDo.RouteTaskPresentation.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "improvingPartial",
    }, 3)
    Harness.assertEqual(
      "ROUTE TASKS (3) - IMPROVING PARTIAL ROUTE (GOAL NOT REACHED)", heading)

    heading = ToDo.RouteTaskPresentation.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "firstSolution",
      routeBuildGoalUnverified = true,
    }, 3)
    Harness.assertEqual(
      "ROUTE TASKS (3) - NEAREST-FIRST DRAFT (SEARCHING FOR GOAL ROUTE)", heading)

    heading = ToDo.RouteTaskPresentation.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "orderingPreview",
      routeBuildGoalUnverified = true,
    }, 3)
    Harness.assertEqual(
      "ROUTE TASKS (3) - NEAREST-FIRST DRAFT (GOALS NOT CHECKED)", heading)

    heading = ToDo.RouteTaskPresentation.FormatRouteHeader({
      routeBuildProvisional = true,
      routeBuildPhase = "ordering",
      routeBuildGoalUnverified = false,
    }, 3)
    Harness.assertEqual("ROUTE TASKS (3) - ROUTE ORDERING", heading)

    heading, travelEstimate = ToDo.RouteTaskPresentation.FormatRouteHeader({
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

    heading = ToDo.RouteTaskPresentation.FormatRouteHeader({
      goalSearch = { status = "bestFound", exact = false },
      {},
    }, 1)
    Harness.assertEqual("ROUTE TASKS (1) - BEST ROUTE (NOT PROVEN OPTIMAL)", heading)

    heading = ToDo.RouteTaskPresentation.FormatRouteHeader({
      goalSearch = { status = "partial", exact = false },
      {},
    }, 1)
    Harness.assertEqual("ROUTE TASKS (1) - PARTIAL ROUTE (GOAL NOT REACHED)", heading)
    heading = ToDo.RouteTaskPresentation.FormatRouteHeader({
      goalSearch = { status = "stale", partial = true },
      {},
    }, 1)
    Harness.assertEqual("ROUTE TASKS (1) - PARTIAL ROUTE (GOAL NOT REACHED)", heading)

    local function outcome(search, building, route)
      route = route or { {} }
      route.goalSearch = search
      return ToDo.RouteTaskPresentation.SearchOutcome(route, building)
    end
    Harness.assertNil(ToDo.RouteTaskPresentation.SearchOutcome({}, false))
    Harness.assertEqual("Searching · showing best so far", outcome(nil, true).label)
    Harness.assertEqual("Searching · showing previous route",
      ToDo.RouteTaskPresentation.SearchOutcome({ {} }, true, false).label)
    Harness.assertEqual("Draft · nearest-first order, goals not checked",
      outcome(nil, true, { {}, routeBuildGoalUnverified = true }).label)
    Harness.assertEqual("Travel-time order · no goal search", outcome(nil).label)
    local optimal = outcome({ status = "optimalWithinCandidates", exact = true,
      candidateCount = 12, expandedStates = 340 })
    Harness.assertEqual("Optimal route · search complete", optimal.label)
    Harness.assertEqual("good", optimal.tone)
    Harness.assertStringContains(optimal.detail, "12 candidate tasks, 340 states explored")
    local paused = ToDo.RouteTaskPresentation.SearchOutcome({ {} }, true, true, true)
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
    Harness.assertEqual("Best found · not proven optimal", outcome({
      status = "bestFound" }).label)
    Harness.assertEqual("Partial route · stopped: 50-action depth limit", outcome({
      status = "partial", partial = true, depthLimitReached = true, maxDepth = 50 }).label)
    Harness.assertEqual("Search error · dead end", outcome({
      status = "deadEnd", terminationReason = "deadEnd" }).label)
    Harness.assertEqual("Unverified preview · stopped: 5-min time limit", outcome({
      status = "limit", unverified = true, timeBudgetMinutes = 5 }).label)
    Harness.assertEqual("Outdated · progress changed during search", outcome({
      status = "stale", snapshotChanged = true, exact = false }).label)

    local unavailableXP
    heading, unavailableXP = ToDo.RouteTaskPresentation.FormatRouteHeader({
      estimatedTravelSeconds = 60,
      {},
    }, 1)
    Harness.assertEqual(
      "Estimated total travel: 1m 00s · Projected path XP unavailable",
      unavailableXP)

    local xpOnlyEstimate
    heading, xpOnlyEstimate = ToDo.RouteTaskPresentation.FormatRouteHeader({
      projectedRouteXP = 500,
      projectedPlayerLevelAfter = 3,
      {},
    }, 1)
    Harness.assertEqual("Projected path XP: 500", xpOnlyEstimate)

    heading = ToDo.RouteTaskPresentation.FormatRouteHeader({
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
