return function(Harness)
  local service = dofile(ADDON_DIR .. "\\offline\\planner_service.lua")
  local api = dofile(ADDON_DIR .. "\\offline\\fakewow_web_api.lua")
  local codec = dofile(ADDON_DIR .. "\\offline\\questie_db_support.lua")
  local json = require("json")

  Harness.test("Lua planner service previews FakeWoW actions", function()
    local states = service.LoadNamedStates()
    local result = service.RunRouteAnalysis(states.v2_obres_issue, {
      actions = { { type = "setCombat", inCombat = true } },
      previewOnly = true,
    })
    Harness.assertEqual("preview", result.summary.status)
    Harness.assertEqual(1, result.summary.actionCount)
    Harness.assertTrue(result.finalState.inCombat)
    Harness.assertEqual("PLAYER_REGEN_DISABLED", result.simulation[1].events[1].name)
    Harness.assertTrue(type(result.stateSnapshot.stateExport) == "string")
  end)

  Harness.test("Lua web API validates state exports and planning horizons", function()
    local states = service.LoadNamedStates()
    local payload = json.decode('{"state":"  TTFW2:encoded-state  ","actions":[],'
      .. '"settings":{"constraints":{"planningHorizonLevels":60}}}')
    local state, actions, settings = api.ValidateRequest(payload)
    Harness.assertEqual("TTFW2:encoded-state", state)
    Harness.assertEqual(0, #actions)
    Harness.assertEqual(60, settings.constraints.planningHorizonLevels)

    local invalid = json.decode('{"state":"TTFW2:encoded-state",'
      .. '"settings":{"constraints":{"planningHorizonLevels":61}}}')
    local ok, err = pcall(api.ValidateRequest, invalid)
    Harness.assertFalse(ok)
    Harness.assertEqual(400, err.status)
    Harness.assertStringContains(err.message, "Planning horizon")
    local tooManyActions = json.util.InitArray({})
    for index = 1, 501 do tooManyActions[index] = { type = "setCombat" } end
    ok, err = pcall(api.ValidateRequest, {
      state = "TTFW2:encoded-state",
      actions = tooManyActions,
    })
    Harness.assertFalse(ok)
    Harness.assertEqual(400, err.status)
    Harness.assertStringContains(err.message, "At most 500 actions")
    Harness.assertTrue(type(states.lvl1human) == "string")
  end)

  Harness.test("offline JSON output keeps empty search paths and event lists as arrays", function()
    local encode = dofile(ADDON_DIR .. "\\offline\\json_output.lua").Encode
    local decoded = json.decode(encode({
      run = {
        events = {},
        activeBranch = {
          actions = {},
          choiceCursor = {
            remainingCandidates = {},
            remainingTravelChoices = {},
          },
        },
        currentEvent = { path = {} },
      },
    }))
    local cursor = decoded.run.activeBranch.choiceCursor
    Harness.assertTrue(json.util.IsArray(decoded.run.events))
    Harness.assertTrue(json.util.IsArray(decoded.run.activeBranch.actions))
    Harness.assertTrue(json.util.IsArray(cursor.remainingCandidates))
    Harness.assertTrue(json.util.IsArray(cursor.remainingTravelChoices))
    Harness.assertTrue(json.util.IsArray(decoded.run.currentEvent.path))
  end)

  Harness.test("Lua QuestieDB bridge decodes base64 and CBOR values", function()
    local function fromHex(value)
      return (value:gsub("..", function(byte)
        return string.char(tonumber(byte, 16))
      end))
    end
    Harness.assertEqual("hello", codec.DecodeBase64("aGVsbG8="))
    local decoded = codec.DeserializeCBOR(fromHex("a2616101616282f5f6"))
    Harness.assertEqual(1, decoded.a)
    Harness.assertTrue(decoded.b[1])
    Harness.assertNil(decoded.b[2])
    Harness.assertEqual(1.5, codec.DeserializeCBOR(fromHex("f93e00")))
    Harness.assertEqual(1.5, codec.DeserializeCBOR(fromHex("fa3fc00000")))
    Harness.assertEqual(1.5, codec.DeserializeCBOR(fromHex("fb3ff8000000000000")))
  end)

  if type(FAKEWOW_STATE_EXPORT) == "string" and FAKEWOW_STATE_EXPORT ~= "" then
    Harness.test("Lua planner service replays a supplied in-game state export", function()
      local result = service.RunRouteAnalysis(FAKEWOW_STATE_EXPORT, {
        previewOnly = true,
      })
      Harness.assertEqual("preview", result.summary.status)
      Harness.assertTrue(type(result.finalState) == "table")
      Harness.assertTrue(result.input.format == "TTFW1" or result.input.format == "TTFW2")
    end)
  end

  if RUN_REAL_DATA_TESTS == true then
    local runtime = service.NewRuntime()

    Harness.test("saved library quests collect books without misidentifying starters or purchases", function()
      local state = service.LoadNamedStates()
        .should_not_plan_to_buy_unique_item_objectives_in_AH_and_book_is_not_quest_start
      Harness.assertNotNil(state)
      local preview = runtime:get_candidates(state)
      local pickup, otherPickup, objective
      for _, candidate in ipairs(preview.candidates or {}) do
        if candidate.routeKey == "quest-accept:79951" then pickup = candidate
        elseif candidate.routeKey == "quest-accept:79953" then otherPickup = candidate
        elseif candidate.routeKey == "quest-objective:79953:goal:1:1" then objective = candidate end
      end
      Harness.assertNotNil(pickup)
      Harness.assertNotNil(otherPickup)
      Harness.assertEqual("Garion Wendell", pickup.point.targetName)
      Harness.assertEqual("Garion Wendell", otherPickup.point.targetName)
      local taskSnapshot = runtime:get_tasks(state)
      local foundTasks = {}
      for _, task in ipairs(taskSnapshot.tasks) do
        if task.questID == 79951 or task.questID == 79953 then
          Harness.assertEqual("Garion Wendell", task.locationName)
          foundTasks[task.questID] = true
        end
      end
      Harness.assertTrue(foundTasks[79951] and foundTasks[79953])
      Harness.assertNotNil(objective, "the book can be collected before accepting its quest")
      Harness.assertEqual("lootItem", objective.actions[1].type)
      Harness.assertEqual(215824, objective.actions[1].itemID)
      Harness.assertEqual("farming", objective.point.itemSourceCategory)
      Harness.assertEqual("1435", tostring(objective.point.zone))
      Harness.assertTrue(math.abs(objective.point.mx - 0.614) < 0.0001)
      Harness.assertTrue(math.abs(objective.point.my - 0.224) < 0.0001)
      local prefix = { { routeKey = objective.routeKey, hearthstone = false } }
      local afterCollection = runtime:get_candidates(state, { prefix = prefix })
      local accept
      for _, candidate in ipairs(afterCollection.candidates or {}) do
        if candidate.routeKey == "quest-accept:79953" then accept = candidate end
      end
      Harness.assertNotNil(accept)
      Harness.assertEqual("Garion Wendell", accept.point.targetName)
      prefix[2] = { routeKey = accept.routeKey, hearthstone = false }
      local afterAcceptance = runtime:get_candidates(state, { prefix = prefix })
      local turnIn
      for _, candidate in ipairs(afterAcceptance.candidates or {}) do
        if candidate.routeKey == "quest-turnin:79953" then turnIn = candidate end
      end
      Harness.assertNotNil(turnIn, "the precollected book should make the quest ready")
      Harness.assertEqual("Garion Wendell", turnIn.point.targetName)
    end)

    Harness.test("saved library book objective is a future objective rather than a quest pickup", function()
      local saved = service.LoadNamedStates()
        .should_not_plan_to_buy_unique_item_objectives_in_AH_and_book_is_not_quest_start
      runtime:get_state(saved)
      local addon = runtime._runtime.Addon()
      local codec = addon.FakeWoWState
      local decoded = assert(codec.Decode(saved))
      Harness.assertEqual(1, decoded.bags[215820], "saved state already has the book")
      decoded.bags[215820] = nil
      local state = assert(codec.Encode(decoded))
      local preview = runtime:get_candidates(state)
      local book, pickup
      for _, candidate in ipairs(preview.candidates or {}) do
        if candidate.routeKey == "quest-objective:79951:goal:1:1" then book = candidate
        elseif candidate.routeKey == "quest-accept:79951" then
          Harness.assertEqual("Garion Wendell", candidate.point.targetName)
          pickup = candidate
        end
      end
      Harness.assertNotNil(book, "the unowned book must be available before quest acceptance")
      Harness.assertEqual("objective", book.stop.kind)
      Harness.assertEqual(215820, book.stop.objectiveItemID)
      Harness.assertTrue(book.stop.futureQuestStage)
      Harness.assertEqual("lootItem", book.actions[1].type)
      Harness.assertEqual(215820, book.actions[1].itemID)
      Harness.assertEqual("Scrolls", book.point.targetName)
      Harness.assertEqual(423899, book.point.recordID)
      local _, label = addon.RouteOrdering.TaskLabels(book.stop)
      Harness.assertStringContains(label, "Future:")
      Harness.assertFalse(label:find("Pick up quest", 1, true) ~= nil)
      local wow = addon.Ports.Get("wow")
      local previousTooltip = wow.GameTooltip
      local tooltip = { lines = {} }
      function tooltip:SetOwner() end
      function tooltip:AddLine(text) self.lines[#self.lines + 1] = text end
      function tooltip:Show() end
      wow.GameTooltip = tooltip
      local ok, shown = pcall(addon.QuestOpening.ShowStepTooltip, {}, book.stop)
      wow.GameTooltip = previousTooltip
      Harness.assertTrue(ok, shown)
      Harness.assertTrue(shown)
      Harness.assertEqual("Task: Objective (future)", tooltip.lines[2])
      Harness.assertNotNil(pickup)
      Harness.assertEqual("availableQuest", pickup.stop.kind)
      Harness.assertEqual("Garion Wendell", pickup.point.targetName)
      local _, pickupLabel = addon.RouteOrdering.TaskLabels(pickup.stop)
      Harness.assertEqual("Pick up quest", pickupLabel)
      local afterCollection = runtime:get_candidates(state, {
        prefix = { { routeKey = book.routeKey, hearthstone = false } },
      })
      for _, candidate in ipairs(afterCollection.candidates or {}) do
        if candidate.routeKey == "quest-accept:79951" then
          Harness.assertEqual("Garion Wendell", candidate.point.targetName)
          return
        end
      end
      error("the quest pickup should remain available after collecting the book")
    end)

    Harness.test("Lua candidate distances match live Forever world coordinates", function()
      local preview = runtime:get_candidates(service.LoadNamedStates().lvl1human)
      local willem, distant, nearest
      for _, candidate in ipairs(preview.candidates) do
        if candidate.routeKey == "quest-accept:783" then willem = candidate end
        if candidate.routeKey == "quest-accept:179" then distant = candidate end
        if type(candidate.estimatedTravelSeconds) == "number"
          and (not nearest
            or candidate.estimatedTravelSeconds < nearest.estimatedTravelSeconds) then
          nearest = candidate
        end
      end
      Harness.assertNotNil(willem)
      Harness.assertNotNil(distant)
      -- User-confirmed Forever C_Map probe: UI map 1429 at (0.4817, 0.4294).
      Harness.assertEqual(0, willem.point.c)
      Harness.assertTrue(math.abs(willem.point.x - (-8933.465)) < 0.05)
      Harness.assertTrue(math.abs(willem.point.y - (-136.484)) < 0.05)
      Harness.assertTrue(willem.estimatedTravelSeconds > 0
        and willem.estimatedTravelSeconds < 3,
        "Willem should be a short walk from the exported Northshire position.")
      Harness.assertEqual("quest-accept:783", nearest.routeKey)
      Harness.assertTrue(distant.estimatedTravelSeconds > willem.estimatedTravelSeconds)
      Harness.assertEqual(-8940.701171875, preview.stateSnapshot.state.worldPosition.x)
      Harness.assertEqual(-129.85125732421875, preview.stateSnapshot.state.worldPosition.y)
    end)

    Harness.test("lvl48 has no unmapped tasks, even for chains through high-level predecessors", function()
      local preview = runtime:get_candidates(service.LoadNamedStates().lvl48)
      -- 3372/3566 follow level-55 Dwarven Justice and 97029 follows level-60
      -- The Ancient Hilt; those predecessors are kept despite the window.
      for _, group in ipairs(preview.unmapped or {}) do
        for _, row in ipairs(group.items or {}) do
          Harness.assertTrue(false, tostring(row.title) .. ": " .. tostring(row.reason))
        end
      end
    end)

    Harness.test("required repeatable child quests keep their parent quest routeable", function()
      -- Bitter Rivals (310) needs repeatable children 308 and 403 handed in;
      -- Questie's IsRepeatable must not drop their goal-discovery starters.
      local preview = runtime:get_candidates(service.LoadNamedStates()["310_311_unmapped"])
      for _, group in ipairs(preview.unmapped or {}) do
        for _, row in ipairs(group.items or {}) do
          Harness.assertTrue(false, tostring(row.title) .. ": " .. tostring(row.reason))
        end
      end
    end)

    Harness.test("replaying the first all-task candidate branch reaches completion", function()
      local state = service.LoadNamedStates().lvl1human
      local firstBranchRuntime = service.NewRuntime()
      local settings = {
        planTarget = { mode = "allTasks" },
        constraints = { planningHorizonLevels = 2 },
      }
      local prefix = {}
      local choices = 0
      local preview
      repeat
        preview = firstBranchRuntime:get_candidates(state, {
          settings = settings,
          prefix = prefix,
        })
        if preview.complete then break end
        local candidate = preview.candidates and preview.candidates[1]
        Harness.assertNotNil(candidate,
          "the first optimizer branch stopped before reaching its goal")
        prefix[#prefix + 1] = {
          routeKey = candidate.routeKey,
          hearthstone = candidate.hearthstone == true,
        }
        choices = choices + 1
        Harness.assertTrue(choices <= 100,
          "the first optimizer branch exceeded the fixture's action bound")
      until false

      Harness.assertTrue(preview.complete,
        "the first action at each node should complete this all-task fixture")
      Harness.assertTrue(choices > 0)
    end)

    Harness.test("all-task builds beyond 50 actions complete within the default depth", function()
      local function build(taskGrouping)
        return runtime:build_plan(service.LoadNamedStates().lvl1human, {
          captureSearchTree = true,
          maxExpansions = 100,
          settings = {
            planTarget = { mode = "allTasks" },
            constraints = { planningHorizonLevels = 2 },
            taskGrouping = taskGrouping,
          },
        })
      end
      -- Ungrouped, the route is longer than the former 50-action default.
      local snapshot = build("off")
      Harness.assertEqual("rebuilt", snapshot.status, snapshot.message)
      Harness.assertEqual("bestFound", snapshot.summary.goalSearch.status)
      Harness.assertTrue(snapshot.summary.goalSearch.partial ~= true)
      Harness.assertTrue(#snapshot.route > 50, tostring(#snapshot.route))
      Harness.assertEqual(#snapshot.route + 1, #snapshot.stateSnapshots)

      local grouped = build(nil)
      Harness.assertEqual("rebuilt", grouped.status, grouped.message)
      Harness.assertEqual("replace", grouped.summary.goalSearch.taskGrouping)
      Harness.assertTrue(grouped.summary.goalSearch.partial ~= true)
      Harness.assertTrue(#grouped.route > 50, tostring(#grouped.route))
      Harness.assertEqual(#grouped.route + 1, #grouped.stateSnapshots)
    end)

    Harness.test("Lua source filters exclude mob-drop starters from planner candidates", function()
      local state = service.LoadNamedStates().lvl1human
      local function candidateFor(preview, questID)
        for _, candidate in ipairs(preview.candidates or {}) do
          if candidate.stop.questID == questID then return candidate end
        end
      end
      local status, initial = api.Handle("/api/candidates", { state = state }, runtime)
      Harness.assertEqual(200, status, initial.error)
      Harness.assertNotNil(candidateFor(initial.candidatePreview, 91741),
        "Nibbled-On Book starts from the mob-dropped item 247834.")
      local filters = { availableQuestMobDrops = false, availableQuestNPC = true }
      local settings = { goalFilters = filters }
      local excluded
      status, excluded = api.Handle("/api/candidates", {
        state = state, settings = settings,
      }, runtime)
      Harness.assertEqual(200, status, excluded.error)
      Harness.assertNil(candidateFor(excluded.candidatePreview, 91741))
      Harness.assertNotNil(candidateFor(excluded.candidatePreview, 783),
        "disabling mob drops must preserve enabled NPC starters")
      Harness.assertFalse(excluded.stateSnapshot.state.plannerSettings
        .goalFilters.availableQuestMobDrops)

      local discovery
      status, discovery = api.Handle("/api/goals", {
        state = state, settings = settings, goalFilters = filters,
      }, runtime)
      Harness.assertEqual(200, status, discovery.error)
      for _, goal in ipairs(discovery.goalSnapshot.goals) do
        Harness.assertTrue(goal.id ~= "quest:91741",
          "goal discovery and planner candidates must use the same source selection")
      end

      filters.availableQuestMobDrops = true
      local restored
      status, restored = api.Handle("/api/candidates", {
        state = state, settings = settings,
      }, runtime)
      Harness.assertEqual(200, status, restored.error)
      Harness.assertNotNil(candidateFor(restored.candidatePreview, 91741),
        "reenabling mob drops must invalidate the filtered candidate cache")
    end)

    Harness.test("Lua web planner skips unsupported pickups but routes logged quests", function()
      local state = service.LoadNamedStates().lvl1human
      local options = { settings = {
        constraints = { planningHorizonLevels = 1 },
        goalFilters = { pvpQuests = true },
      } }
      local excluded = {
        [5805] = true, [7790] = true, [8565] = true, [92067] = true, [93162] = true,
        [98898] = true, [97271] = true,
      }
      local preview = runtime:get_candidates(state, options)
      local available = {}
      for _, candidate in ipairs(preview.candidates) do available[candidate.routeKey] = true end
      Harness.assertTrue(available["quest-accept:783"] == true, "mapped pickups should still be available")
      for questID in pairs(excluded) do
        Harness.assertNil(available["quest-accept:" .. questID], "unexpected pickup #" .. questID)
      end
      for _, group in ipairs(preview.unmapped) do
        for _, row in ipairs(group.items) do
          Harness.assertFalse(row.task ~= nil and excluded[row.task.questID] == true,
            "skipped pickups should not be listed as mapping failures")
        end
      end
      local discovered = runtime:get_goals(state, options)
      Harness.assertTrue(#discovered.goals > 0)
      for _, goal in ipairs(discovered.goals) do
        Harness.assertTrue(goal.questID ~= 7790 and goal.questID ~= 8565,
          "Questie's blacklist applies even with PvP enabled")
        Harness.assertTrue(goal.questID ~= 98898,
          "The incomplete variant should not appear as a potential quest either")
      end
      local accepted = runtime:get_state(state, {
        actions = { { type = "acceptQuest", questID = 5805, objectives = {} } },
      })
      local active = runtime:get_candidates(accepted.stateExport, options)
      local turnIn
      for _, candidate in ipairs(active.candidates) do
        if candidate.routeKey == "quest-turnin:5805" then turnIn = candidate end
      end
      Harness.assertNotNil(turnIn, "a logged quest does not depend on a mapped starter")
    end)

    Harness.test("Forever hides Questie's inactive invasion and AQ War Effort quests", function()
      -- Lieutenant Nevell (NPC 16484) starts Scourge Invasion quest 9261;
      -- QuestieDB.IsDoable hides InvasionQuests and AQWarEffortQuests on Forever.
      local states = service.LoadNamedStates()
      local names = {}
      for name in pairs(states) do names[#names + 1] = name end
      table.sort(names)
      local blacklist
      local function inactiveEvent(questID)
        return blacklist.InvasionQuests[questID] or blacklist.AQWarEffortQuests[questID]
      end
      for _, name in ipairs(names) do
        local snapshot = runtime:get_tasks(states[name])
        blacklist = blacklist or runtime._runtime.Addon().Ports.Get("questie")
          :ImportModule("QuestieQuestBlacklist")
        local questTasks = 0
        for _, task in ipairs(snapshot.tasks or snapshot) do
          if task.questID then
            questTasks = questTasks + 1
            Harness.assertNil(inactiveEvent(task.questID), name .. " task #" .. task.questID)
          end
        end
        Harness.assertTrue(questTasks > 0, name .. " should still offer quest tasks")
        for _, goal in ipairs(runtime:get_goals(states[name]).goals) do
          Harness.assertNil(goal.questID and inactiveEvent(goal.questID),
            name .. " goal #" .. tostring(goal.questID))
        end
      end
      local database = runtime._runtime.Addon().QuestieData.Database()
      for _, questID in ipairs({ 9260, 9261, 9262, 8811 }) do
        Harness.assertTrue(database.IsHidden(questID), "inactive event quest #" .. questID)
      end
    end)

    Harness.test("quest blacklist excludes pickup and active quest route tasks", function()
      local state = service.LoadNamedStates().lvl1human
      local options = { settings = {
        availableQuestBlacklist = { ["33"] = "Wolves Across the Border" },
      } }
      local function hasCandidate(preview, routeKey)
        for _, candidate in ipairs(preview.candidates or {}) do
          if candidate.routeKey == routeKey then return true end
        end
        return false
      end
      local pickup = "quest-accept:33"
      local objective = "quest-objective:33:goal:1:1"
      local turnIn = "quest-turnin:33"
      Harness.assertTrue(hasCandidate(runtime:get_candidates(state), pickup))
      Harness.assertFalse(hasCandidate(runtime:get_candidates(state, options), pickup))

      local accepted = runtime:apply_candidate(state, pickup, false)
      Harness.assertTrue(hasCandidate(runtime:get_candidates(accepted.stateExport), objective))
      local filtered = runtime:get_candidates(accepted.stateExport, options)
      Harness.assertFalse(hasCandidate(filtered, objective))
      Harness.assertNotNil(filtered.stateSnapshot.state.quests[33],
        "blacklisting must not abandon the accepted quest")
      Harness.assertTrue(hasCandidate(runtime:get_candidates(accepted.stateExport), objective),
        "removing the blacklist restores the active objective")

      local completed = runtime:apply_candidate(accepted.stateExport, objective, false)
      Harness.assertTrue(hasCandidate(runtime:get_candidates(completed.stateExport), turnIn))
      Harness.assertFalse(hasCandidate(runtime:get_candidates(completed.stateExport, options), turnIn))
    end)

    Harness.test("Lua candidate previews remain reusable across actions and explicit undo", function()
      local state = service.LoadNamedStates().lvl1human
      local preview = runtime:get_candidates(state)
      local selected
      for _, candidate in ipairs(preview.candidates) do
        if candidate.routeKey == "quest-accept:33" then selected = candidate end
      end
      Harness.assertNotNil(selected)
      Harness.assertNil(selected.state)
      selected.actions = {}
      preview.candidates = {}
      local filtered = runtime:get_candidates(state, {
        settings = { goalFilters = { availableQuestNPC = false } },
      })
      for _, candidate in ipairs(filtered.candidates) do
        Harness.assertTrue(candidate.routeKey ~= selected.routeKey)
      end
      runtime:get_candidates(state)
      local status, response = api.Handle("/api/candidate/apply", {
        state = state, routeKey = selected.routeKey, hearthstone = false,
      }, runtime)
      Harness.assertEqual(200, status, response.error)
      local applied = response.stateSnapshot
      Harness.assertNotNil(applied.state.quests[33])
      local prefix = { { routeKey = selected.routeKey, hearthstone = false } }
      local prefixPreview = runtime:get_candidates(state, { prefix = prefix })
      Harness.assertTrue(prefixPreview.stateSnapshot.state.quests[33],
        "candidate-prefix replay must reproduce the selected manual step")
      local prefixObjectiveFound = false
      for _, candidate in ipairs(prefixPreview.candidates) do
        if candidate.routeKey == "quest-objective:33:goal:1:1" then
          prefixObjectiveFound = true
        end
      end
      Harness.assertTrue(prefixObjectiveFound,
        "candidate-prefix replay must expose the same next action")
      local encode = dofile(ADDON_DIR .. "\\offline\\json_output.lua").Encode
      local entries = json.decode(encode(response)).stateSnapshot.questLog.entries
      Harness.assertTrue(json.util.IsArray(entries))
      local quest = entries[1]
      Harness.assertEqual(33, quest.questID)
      Harness.assertEqual("Wolves Across the Border", quest.title)
      Harness.assertEqual(1, quest.requiredPlayerLevel)
      Harness.assertEqual(2, quest.questLevel)
      Harness.assertEqual(quest.requiredPlayerLevel, selected.stop.requiredPlayerLevel)
      Harness.assertEqual(quest.questLevel, selected.stop.questLevel)
      Harness.assertFalse(quest.readyToTurnIn)
      Harness.assertEqual(1, #quest.objectives)
      Harness.assertStringContains(quest.objectives[1].text, "Tough Wolf Meat")
      Harness.assertEqual(0, quest.objectives[1].current)
      Harness.assertEqual(8, quest.objectives[1].required)
      Harness.assertEqual(selected.point.x, applied.state.worldPosition.x)
      Harness.assertEqual(selected.point.y, applied.state.worldPosition.y)
      local nextPreview = runtime:get_candidates(applied.stateExport)
      local objectiveFound = false
      for _, candidate in ipairs(nextPreview.candidates) do
        Harness.assertTrue(candidate.routeKey ~= "quest-accept:33")
        if candidate.routeKey == "quest-objective:33:goal:1:1" then
          objectiveFound = true
          Harness.assertEqual(quest.requiredPlayerLevel, candidate.stop.requiredPlayerLevel)
          Harness.assertEqual(quest.questLevel, candidate.stop.questLevel)
        end
      end
      Harness.assertTrue(objectiveFound, "Accepting quest 33 must preserve its next mapped objective.")
      local undone = runtime:get_candidates(state)
      Harness.assertNil(undone.stateSnapshot.state.quests[33])
      Harness.assertEqual(0, #undone.stateSnapshot.questLog.entries)
      local reapplied = runtime:apply_candidate(state, selected.routeKey, false)
      Harness.assertEqual(applied.stateExport, reapplied.stateExport)
      local completed = runtime:apply_candidate(
        reapplied.stateExport, "quest-objective:33:goal:1:1", false)
      local prefixCompleted = runtime:apply_candidate(
        state,
        "quest-objective:33:goal:1:1",
        false,
        { prefix = prefix }
      )
      Harness.assertEqual(completed.state.completedQuests[33],
        prefixCompleted.state.completedQuests[33])
      Harness.assertEqual(completed.state.bags[750],
        prefixCompleted.state.bags[750])
      local apiPrefix = json.util.InitArray(prefix)
      local prefixStatus, prefixResponse = api.Handle("/api/candidate/apply", {
        state = state,
        routeKey = "quest-objective:33:goal:1:1",
        hearthstone = false,
        prefix = apiPrefix,
      }, runtime)
      Harness.assertEqual(200, prefixStatus, prefixResponse.error)
      Harness.assertEqual(completed.state.completedQuests[33],
        prefixResponse.stateSnapshot.state.completedQuests[33])
      Harness.assertEqual(completed.state.bags[750],
        prefixResponse.stateSnapshot.state.bags[750])
      local completedQuest = completed.questLog.entries[1]
      Harness.assertTrue(completedQuest.readyToTurnIn)
      Harness.assertTrue(completedQuest.objectives[1].complete)
      Harness.assertEqual(8, completedQuest.objectives[1].current)
      local completedSnapshot = service.StateSnapshot(completed)
      local inventory = json.decode(encode(completedSnapshot))
      Harness.assertEqual("Tough Wolf Meat", inventory.itemNames["750"])
      Harness.assertEqual(8, completed.state.bags[750])
      Harness.assertNil(applied.itemNames["750"], "Earlier steps must not show items looted later.")
      Harness.assertEqual(0, applied.questLog.entries[1].objectives[1].current,
        "Older snapshots must retain their progress.")
      local completedPreview = runtime:get_candidates(completed.stateExport)
      local turnInFound = false
      for _, candidate in ipairs(completedPreview.candidates) do
        Harness.assertTrue(candidate.routeKey ~= "quest-objective:33:goal:1:1")
        if candidate.routeKey == "quest-turnin:33" then
          turnInFound = true
          Harness.assertEqual(quest.requiredPlayerLevel, candidate.stop.requiredPlayerLevel)
          Harness.assertEqual(quest.questLevel, candidate.stop.questLevel)
        end
      end
      Harness.assertTrue(turnInFound, "Completing the objective must expose its hand-in.")
      local handedIn = runtime:apply_candidate(
        completed.stateExport, "quest-turnin:33", false)
      Harness.assertNil(handedIn.state.quests[33])
      Harness.assertTrue(handedIn.state.completedQuests[33])
      Harness.assertEqual(0, #handedIn.questLog.entries)
      local handedInLog = json.decode(encode(service.StateSnapshot(handedIn))).questLog
      Harness.assertEqual(1, #handedInLog.completedEntries)
      Harness.assertEqual(33, handedInLog.completedEntries[1].questID)
      Harness.assertEqual("Wolves Across the Border", handedInLog.completedEntries[1].title)
      Harness.assertEqual(quest.requiredPlayerLevel, handedInLog.completedEntries[1].requiredPlayerLevel)
      Harness.assertEqual(quest.questLevel, handedInLog.completedEntries[1].questLevel)
      local earlierLog = json.decode(encode(service.StateSnapshot(completed))).questLog
      Harness.assertTrue(json.util.IsArray(earlierLog.completedEntries))
      Harness.assertEqual(0, #earlierLog.completedEntries,
        "Ready-to-turn-in quests are not yet completed.")
      local handedInPreview = runtime:get_candidates(handedIn.stateExport)
      for _, candidate in ipairs(handedInPreview.candidates) do
        Harness.assertTrue(candidate.routeKey ~= "quest-accept:33"
          and candidate.routeKey ~= "quest-turnin:33"
          and not candidate.routeKey:find("^quest%-objective:33:"),
          "A completed quest must not retain cached actions.")
      end
      local leveled = runtime:get_state(state, {
        actions = { { type = "levelUp", level = 2 } },
      })
      local levelTwo = runtime:get_candidates(leveled.stateExport)
      local unlocked = false
      for _, candidate in ipairs(levelTwo.candidates) do
        if candidate.routeKey == "quest-accept:183" then unlocked = true end
      end
      Harness.assertTrue(unlocked, "Leveling to 2 must expose quest 183.")
      local originalAgain = runtime:get_candidates(state)
      Harness.assertNil(originalAgain.stateSnapshot.state.completedQuests[33])
      local acceptFound = false
      local earlyQuest183
      for _, candidate in ipairs(originalAgain.candidates) do
        if candidate.routeKey == selected.routeKey then acceptFound = true end
        if candidate.routeKey == "quest-accept:183" then
          earlyQuest183 = candidate
        end
      end
      Harness.assertTrue(acceptFound, "Undo after hand-in must restore acceptance.")
      Harness.assertNotNil(earlyQuest183,
        "A feasible over-level quest is not blocked by default.")
      local requiredLevel = tonumber(earlyQuest183.stop.requiredPlayerLevel)
      Harness.assertTrue(not requiredLevel or requiredLevel <= 1,
        "Only an unmet required player level should block quest acceptance.")
    end)

    Harness.test("Lua stateless API applies a task and undoes it by resending the old export",
      function()
        local states = service.LoadNamedStates()
        local status, response = api.Handle("/api/goals",
          { state = states.lvl1human }, runtime)
        Harness.assertEqual(200, status)
        Harness.assertTrue(#response.goalSnapshot.goals > 0)
        Harness.assertNil(response.stateSnapshot.state.quests[33])

        status, response = api.Handle("/api/task/apply", {
          state = states.lvl1human,
          taskID = "quest:33:accept",
        }, runtime)
        Harness.assertEqual(200, status)
        Harness.assertEqual("quest:33:accept", response.applied.task.id)
        Harness.assertNotNil(response.stateSnapshot.state.quests[33])
        Harness.assertTrue(type(response.taskSnapshot.tasks) == "table")
        Harness.assertTrue(type(response.objectiveSnapshot.objectives) == "table")
        local appliedExport = response.stateSnapshot.stateExport
        Harness.assertTrue(appliedExport ~= states.lvl1human)

        status, response = api.Handle("/api/candidates",
          { state = appliedExport }, runtime)
        Harness.assertEqual(200, status, response.error)
        Harness.assertTrue(type(response.stateSnapshot.state) == "table")
        local found = false
        for _, candidate in ipairs(response.candidatePreview.candidates or {}) do
          if candidate.routeKey == "quest-objective:33:goal:1:1" then
            found = true
            break
          end
        end
        Harness.assertTrue(found, "quest 33's objective should be available after acceptance")

        status, response = api.Handle("/api/tasks",
          { state = appliedExport }, runtime)
        Harness.assertEqual(200, status)
        Harness.assertTrue(type(response.taskSnapshot.tasks) == "table")
        local encode = dofile(ADDON_DIR .. "\\offline\\json_output.lua").Encode
        local decoded = json.decode(encode(response))
        Harness.assertTrue(json.util.IsArray(decoded.taskSnapshot.tasks))
        local entries = decoded.stateSnapshot.questLog.entries
        Harness.assertTrue(json.util.IsArray(entries))
        Harness.assertEqual("Wolves Across the Border", entries[1].title)

        -- Client-side undo: resending the earlier export restores its state.
        status, response = api.Handle("/api/goals",
          { state = states.lvl1human }, runtime)
        Harness.assertEqual(200, status)
        Harness.assertNil(response.stateSnapshot.state.quests[33])
        local empty = json.decode(encode(response))
        Harness.assertTrue(json.util.IsArray(empty.stateSnapshot.questLog.entries))
        Harness.assertEqual(0, #empty.stateSnapshot.questLog.entries)
      end)

    Harness.test("Lua runtime isolates replay actions and failures between requests", function()
      local state = service.LoadNamedStates().lvl1human
      local changed = runtime:get_state(state, { actions = { { type = "levelUp", level = 2 } } })
      Harness.assertEqual(2, changed.state.level)
      Harness.assertEqual(1, #changed.simulation)
      local readBack = runtime:get_state(changed.stateExport)
      Harness.assertEqual(2, readBack.state.level)
      Harness.assertEqual(0, #readBack.simulation)

      local ok = pcall(runtime.get_state, runtime, changed.stateExport, {
        actions = { { type = "levelUp", level = 3 }, { type = "invalidAction" } },
      })
      Harness.assertFalse(ok)
      local retried = runtime:get_state(changed.stateExport)
      Harness.assertEqual(2, retried.state.level)
      Harness.assertEqual(0, #retried.simulation)
    end)

    Harness.test("Lua queued plan job can be cancelled without loading its character", function()
      local cold = service.NewRuntime()
      local job = cold:begin_plan("TTFW2:invalid")
      Harness.assertTrue(cold:is_busy())
      job.Cancel()
      local result = job.Step()
      Harness.assertTrue(result.done)
      Harness.assertTrue(result.cancelled)
      Harness.assertNil(result.error)
      Harness.assertFalse(cold:is_busy())
      Harness.assertNil(cold._runtime)
    end)

    local function stateNearLevelTwo()
      local namespace = {}
      assert(loadfile(ADDON_DIR .. "\\core\\FakeWoWState.lua"))("ToDoTracker", namespace)
      local state = assert(namespace.FakeWoWState.Decode(service.LoadNamedStates().lvl1human))
      -- A valid Northshire hand-in must suffice without the now-excluded quest #7790.
      state.xpState.xp = 399
      return assert(namespace.FakeWoWState.Encode(state))
    end

    Harness.test("Lua plan job builds a level-two plan with progress updates", function()
      collectgarbage("collect")
      local states = service.LoadNamedStates()
      local state = stateNearLevelTwo()
      local settings = {
        planTarget = { mode = "reachLevel", level = 2 },
        constraints = { planningHorizonLevels = 1 },
      }
      local cancelled = runtime:begin_plan(state, { settings = settings })
      Harness.assertFalse(cancelled.Step().done) -- Load the character.
      local building = cancelled.Step()
      Harness.assertFalse(building.done, "the plan job should yield before completion"
        .. (building.error and (": " .. building.error) or ""))
      Harness.assertTrue(type(building.progress) == "string")
      cancelled.Cancel()
      local stopped = building
      for _ = 1, 100 do
        stopped = cancelled.Step()
        if stopped.done then break end
      end
      Harness.assertTrue(stopped.done)
      Harness.assertTrue(stopped.cancelled)
      Harness.assertFalse(runtime:is_busy())

      local status, response = api.Handle("/api/plan", {
        state = state,
        settings = settings,
        captureSearchEvents = true,
      }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual("running", response.job.status)
      local jobID = response.job.id

      -- Independent scenario requests use another runtime while the job runs.
      status, response = api.Handle("/api/tasks",
        { state = states.lvl1human }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertNotNil(response.taskSnapshot)
      Harness.assertTrue(runtime:is_busy(),
        "state exploration must not reseed the active plan runtime")

      status, response = api.Handle("/api/plan/pause", {}, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual(jobID, response.job.id)
      Harness.assertEqual("paused", response.job.status)
      local pausedProgress = response.job.progress
      api.StepJob(0.5)
      status, response = api.Handle("/api/plan/job", nil, runtime)
      Harness.assertEqual("paused", response.job.status)
      Harness.assertEqual(pausedProgress, response.job.progress,
        "a paused job must not advance when the server steps jobs")
      status, response = api.Handle("/api/tasks",
        { state = states.lvl1human }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertNotNil(response.taskSnapshot)
      Harness.assertTrue(runtime:is_busy(),
        "independent requests remain isolated while the plan is paused")
      status, response = api.Handle("/api/plan/resume", {}, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual(jobID, response.job.id)
      Harness.assertEqual("running", response.job.status)

      local sawProgress = false
      for _ = 1, 10000 do
        api.StepJob(0.5)
        status, response = api.Handle("/api/plan/job", nil, runtime)
        Harness.assertEqual(200, status)
        Harness.assertEqual(jobID, response.job.id)
        if type(response.job.progress) == "string"
          and response.job.progress ~= "" then
          sawProgress = true
        end
        if response.job.status ~= "running" then break end
      end
      Harness.assertEqual("done", response.job.status)
      Harness.assertTrue(sawProgress, "the job should report progress text")
      local plan = response.job.planSnapshot
      Harness.assertEqual("rebuilt", plan.status)
      Harness.assertNil(plan.stateSnapshots[1].state.mapPosition)
      Harness.assertNotNil(plan.stateSnapshots[1].state.worldPosition)
      Harness.assertNil(plan.message:lower():find("character position is unavailable", 1, true))
      Harness.assertTrue(#plan.route > 0)
      Harness.assertEqual(#plan.route + 1, #plan.stateSnapshots)
      status, response = api.Handle("/api/plan/events", { after = 0 }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertEqual(jobID, response.jobID)
      Harness.assertTrue(#response.events >= 3,
        "the live event log includes start, progress, and finish events")
      Harness.assertEqual(1, response.events[1].sequence)
      Harness.assertEqual("started", response.events[1].type)
      Harness.assertEqual("finished",
        response.events[#response.events].type)
      local sawProgress, sawIncumbent = false, false
      for _, event in ipairs(response.events) do
        if event.type == "progress" then
          sawProgress = true
          Harness.assertTrue(type(event.path) == "table")
        elseif event.type == "incumbent" then
          sawIncumbent = true
          Harness.assertTrue(type(event.path) == "table")
        end
      end
      local eventTypes = {}
      for _, event in ipairs(response.events) do
        eventTypes[#eventTypes + 1] = tostring(event.type)
      end
      Harness.assertTrue(sawProgress,
        "search progress is streamed: " .. table.concat(eventTypes, ","))
      Harness.assertTrue(sawIncumbent, "new best routes are streamed")
      status, response = api.Handle("/api/plan/events", {
        after = response.events[1].sequence,
      }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertTrue(response.events[1].sequence > 1,
        "event cursors return only newer events")
      status, response = api.Handle("/api/plan/events", { after = -1 }, runtime)
      Harness.assertEqual(400, status)
      Harness.assertEqual(2, plan.stateSnapshots[#plan.stateSnapshots].state.level)
      local finalStep = plan.route[#plan.route]
      Harness.assertEqual("turnin", finalStep.kind)
      local completedLog = plan.stateSnapshots[#plan.stateSnapshots].questLog.completedEntries
      local turnedIn
      for _, entry in ipairs(completedLog) do
        if entry.questID == finalStep.questID then turnedIn = entry end
      end
      Harness.assertNotNil(turnedIn)
      Harness.assertNotNil(finalStep.requiredPlayerLevel)
      Harness.assertNotNil(finalStep.questLevel)
      Harness.assertEqual(turnedIn.requiredPlayerLevel, finalStep.requiredPlayerLevel)
      Harness.assertEqual(turnedIn.questLevel, finalStep.questLevel)
      for _, snapshot in ipairs(plan.stateSnapshots) do
        local active = 0
        for _ in pairs(snapshot.state.quests) do active = active + 1 end
        Harness.assertEqual(active, #snapshot.questLog.entries)
        for _, entry in ipairs(snapshot.questLog.entries) do
          Harness.assertNotNil(snapshot.state.quests[entry.questID])
        end
      end

      -- The runtime accepts normal requests again after the job finishes.
      status, response = api.Handle("/api/tasks",
        { state = states.lvl1human }, runtime)
      Harness.assertEqual(200, status)
      Harness.assertTrue(type(response.taskSnapshot.tasks) == "table")
    end)

    Harness.test("Lua route service builds a level-two plan from lvl1human", function()
      collectgarbage("collect")
      local state = stateNearLevelTwo()
      local settings = {
        planTarget = { mode = "reachLevel", level = 2 },
        constraints = { planningHorizonLevels = 1 },
      }
      local runtime = service.NewRuntime()
      runtime:_ensureEnvironment()
      -- Addon code writes globals through the client; a route build must not
      -- leak locals into the game's global table.
      local harness = runtime._runtime
      local buildSnapshot = harness.BuildSnapshot
      local leaked = {}
      harness.BuildSnapshot = function(...)
        local clientMeta = getmetatable(harness.Addon().Ports.Get("wow"))
        local originalNewIndex = clientMeta.__newindex
        local writeGlobal = originalNewIndex or rawset
        clientMeta.__newindex = function(client, key, value)
          leaked[#leaked + 1] = tostring(key)
          writeGlobal(client, key, value)
        end
        local results = { pcall(buildSnapshot, ...) }
        clientMeta.__newindex = originalNewIndex
        if not results[1] then error(results[2], 0) end
        return unpack(results, 2)
      end
      local ok, result = pcall(runtime.build_plan, runtime, state,
        { settings = settings })
      harness.BuildSnapshot = buildSnapshot
      if not ok then error(result, 0) end
      Harness.assertEqual("rebuilt", result.status)
      Harness.assertTrue(#result.route > 0)
      for _, group in ipairs(result.unmapped or {}) do
        for _, item in ipairs(group.items or {}) do
          Harness.assertTrue(item.task == nil, "unexpected unmapped task")
        end
      end
      table.sort(leaked)
      Harness.assertEqual("", table.concat(leaked, ","))
    end)
  else
    Harness.skip("Lua planner service QuestieDB integration",
      "run lua tests\\run_lua.lua without --unit-only to load QuestieDB and MapWise")
  end
end
