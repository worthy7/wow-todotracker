return function(Harness, ToDo, fixtures)
  Harness.test("AddonEventLog keeps a bounded session-only event buffer", function()
    ToDo.AddonEventLog.Clear()
    for index = 1, 501 do
      ToDo.AddonEventLog.Record("EVENT_" .. tostring(index))
    end

    Harness.assertEqual(500, #ToDo.AddonEventLog.entries)
    Harness.assertStringContains(ToDo.AddonEventLog.entries[1], "EVENT_2")
    Harness.assertStringContains(ToDo.AddonEventLog.entries[500], "EVENT_501")
  end)

  Harness.test("AddonEventLog does not subscribe just because its chat tab exists", function()
    local previousWow = ToDo.Ports.Get("wow")
    local previousFrame = ToDo.AddonEventLog.eventFrame
    local previousChatFrame = ToDo.AddonEventLog.chatFrame
    local createFrameCalls = 0
    ToDo.AddonEventLog.eventFrame = nil
    ToDo.AddonEventLog.chatFrame = nil
    ToDo.Ports.Set("wow", fixtures.FakeWoWClient.new({
      api = {
        NUM_CHAT_WINDOWS = 1,
        ChatFrame1 = {},
        CreateFrame = function()
          createFrameCalls = createFrameCalls + 1
          return {}
        end,
        FCF_GetChatWindowInfo = function() return "ToDoTracker Events" end,
      },
    }))

    local attached = ToDo.AddonEventLog.AttachExisting()

    Harness.assertFalse(attached)
    Harness.assertEqual(0, createFrameCalls)
    Harness.assertNil(ToDo.AddonEventLog.eventFrame)
    ToDo.AddonEventLog.eventFrame = previousFrame
    ToDo.AddonEventLog.chatFrame = previousChatFrame
    ToDo.Ports.Set("wow", previousWow)
  end)

  Harness.test("AddonEventLog registers QuestieTrace events and streams payloads", function()
    local selectedFrame
    local eventFrame = {
      registered = {},
    }
    function eventFrame:SetScript(scriptName, callback)
      self[scriptName] = callback
    end
    function eventFrame:RegisterEvent(eventName)
      self.registered[eventName] = true
    end
    function eventFrame:Fire(eventName, ...)
      if self.registered[eventName] then self.OnEvent(self, eventName, ...) end
    end
    local chatFrame = {
      messages = {},
      AddMessage = function(self, message)
        self.messages[#self.messages + 1] = message
      end,
      Clear = function(self)
        self.messages = {}
      end,
    }
    local previousWow = ToDo.Ports.Get("wow")
    local client = fixtures.FakeWoWClient.new({
      api = {
        date = function() return "2026-01-02 03:04:05" end,
        GetTime = function() return 12.5 end,
        CreateFrame = function(frameType)
          Harness.assertEqual("Frame", frameType)
          return eventFrame
        end,
        FCF_CanOpenNewWindow = function() return true end,
        FCF_OpenNewWindow = function(name)
          Harness.assertEqual("ToDoTracker Events", name)
          return chatFrame
        end,
        FCF_SelectDockFrame = function(frame) selectedFrame = frame end,
        ChatFrame_RemoveAllMessageGroups = function() end,
        ChatFrame_RemoveAllChannels = function() end,
      },
    })
    ToDo.Ports.Set("wow", client)
    ToDo.AddonEventLog.Clear()
    ToDo.AddonEventLog.Record("TAXIMAP_OPENED")

    local opened, reason = ToDo.AddonEventLog.Open()
    Harness.assertTrue(opened, reason)
    Harness.assertEqual(chatFrame, selectedFrame)
    Harness.assertTrue(eventFrame.registered.QUEST_LOG_UPDATE)
    Harness.assertNil(eventFrame.registered.QUEST_REMOVED)
    Harness.assertTrue(eventFrame.registered.BAG_UPDATE_DELAYED)
    Harness.assertTrue(eventFrame.registered.HEARTHSTONE_BOUND)
    Harness.assertTrue(eventFrame.registered.TAXIMAP_OPENED)
    Harness.assertTrue(eventFrame.registered.TAXIMAP_CLOSED)
    Harness.assertTrue(eventFrame.registered.TAXI_NODE_STATUS_CHANGED)
    Harness.assertNil(eventFrame.registered.QUEST_POI_UPDATE)
    Harness.assertNil(eventFrame.registered.MAP_EXPLORATION_UPDATED)
    Harness.assertNil(eventFrame.registered.TRAINER_UPDATE)
    Harness.assertNil(eventFrame.registered.CHAT_MSG_SKILL)
    Harness.assertNil(eventFrame.registered.NEW_RECIPE_LEARNED)
    Harness.assertTrue(eventFrame.registered.UNIT_SPELLCAST_SUCCEEDED)
    Harness.assertNil(eventFrame.registered.ADDON_LOADED)
    Harness.assertNil(eventFrame.registered.CHAT_MSG_LOOT)
    Harness.assertNil(eventFrame.registered.CHAT_MSG_SYSTEM)
    Harness.assertTrue(#chatFrame.messages > 0)
    local previousMessageCount = #chatFrame.messages
    eventFrame:Fire("CHAT_MSG_LOOT", "not logged")
    Harness.assertEqual(previousMessageCount, #chatFrame.messages)
    eventFrame:Fire("TAXI_NODE_STATUS_CHANGED", 456, "discovered")
    Harness.assertStringContains(chatFrame.messages[#chatFrame.messages], "TAXI_NODE_STATUS_CHANGED")
    Harness.assertStringContains(chatFrame.messages[#chatFrame.messages], "discovered")
    eventFrame:Fire("QUEST_LOG_UPDATE", "sample", nil, { count = 2 })
    local streamedMessage = chatFrame.messages[#chatFrame.messages]
    Harness.assertStringContains(streamedMessage, "QUEST_LOG_UPDATE")
    Harness.assertStringContains(streamedMessage, '"sample"')
    Harness.assertStringContains(streamedMessage, "2=nil")
    Harness.assertStringContains(streamedMessage, '3={["count"]=2}')
    eventFrame:Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid", 8690)
    local spellMessage = chatFrame.messages[#chatFrame.messages]
    Harness.assertStringContains(spellMessage, "UNIT_SPELLCAST_SUCCEEDED")
    Harness.assertStringContains(spellMessage, '"player"')
    Harness.assertStringContains(spellMessage, "cast-guid")
    Harness.assertStringContains(spellMessage, "8690")

    ToDo.AddonEventLog.Clear()
    Harness.assertEqual(0, #ToDo.AddonEventLog.entries)
    Harness.assertEqual(0, #chatFrame.messages)
    ToDo.AddonEventLog.chatFrame = nil
    ToDo.AddonEventLog.eventFrame = nil
    ToDo.Ports.Set("wow", previousWow)
  end)

  Harness.test("AddonEventLog rebinds to the current named chat window", function()
    local staleFrame = { messages = {} }
    function staleFrame:AddMessage(message)
      self.messages[#self.messages + 1] = message
    end
    local currentFrame = { messages = {} }
    function currentFrame:AddMessage(message)
      self.messages[#self.messages + 1] = message
    end
    function currentFrame:Clear() self.messages = {} end

    local eventFrame = {}
    function eventFrame:SetScript(scriptName, callback) self[scriptName] = callback end
    function eventFrame:RegisterEvent() end

    local previousWow = ToDo.Ports.Get("wow")
    local previousFrame = ToDo.AddonEventLog.eventFrame
    local previousChatFrame = ToDo.AddonEventLog.chatFrame
    ToDo.AddonEventLog.eventFrame = nil
    ToDo.AddonEventLog.chatFrame = staleFrame
    ToDo.Ports.Set("wow", fixtures.FakeWoWClient.new({
      api = {
        CreateFrame = function() return eventFrame end,
        NUM_CHAT_WINDOWS = 1,
        FCF_GetChatWindowInfo = function() return "ToDoTracker Events" end,
        ChatFrame1 = currentFrame,
        ChatFrame_RemoveAllMessageGroups = function() end,
        ChatFrame_RemoveAllChannels = function() end,
      },
    }))

    local started, startError = ToDo.AddonEventLog.Start()
    Harness.assertTrue(started, startError)
    local attached, reason = ToDo.AddonEventLog.AttachExisting()
    Harness.assertTrue(attached, reason)
    Harness.assertEqual(currentFrame, ToDo.AddonEventLog.chatFrame)
    Harness.assertTrue(#currentFrame.messages > 0)
    Harness.assertEqual(0, #staleFrame.messages)

    ToDo.AddonEventLog.eventFrame = previousFrame
    ToDo.AddonEventLog.chatFrame = previousChatFrame
    ToDo.Ports.Set("wow", previousWow)
  end)

  Harness.test("AddonEventLog attaches to an existing tab without selecting or creating it", function()
    local selectedFrame
    local openedNewWindow = false
    local eventFrame = {
      registered = {},
    }
    function eventFrame:SetScript(scriptName, callback)
      self[scriptName] = callback
    end
    function eventFrame:RegisterEvent(eventName)
      self.registered[eventName] = true
    end
    local chatFrame = {
      messages = {},
      AddMessage = function(self, message)
        self.messages[#self.messages + 1] = message
      end,
      Clear = function(self)
        self.messages = {}
      end,
    }
    local previousWow = ToDo.Ports.Get("wow")
    local client = fixtures.FakeWoWClient.new({
      api = {
        date = function() return "2026-01-02 03:04:05" end,
        GetTime = function() return 12.5 end,
        NUM_CHAT_WINDOWS = 1,
        ChatFrame1 = chatFrame,
        CreateFrame = function() return eventFrame end,
        FCF_GetChatWindowInfo = function(index)
          Harness.assertEqual(1, index)
          return "ToDoTracker Events"
        end,
        FCF_OpenNewWindow = function()
          openedNewWindow = true
          return chatFrame
        end,
        FCF_SelectDockFrame = function(frame) selectedFrame = frame end,
        ChatFrame_RemoveAllMessageGroups = function() end,
        ChatFrame_RemoveAllChannels = function() end,
      },
    })
    ToDo.Ports.Set("wow", client)
    ToDo.AddonEventLog.chatFrame = nil
    ToDo.AddonEventLog.eventFrame = nil
    ToDo.AddonEventLog.Clear()
    ToDo.AddonEventLog.Record("EXISTING_TAB_EVENT")

    local started, startError = ToDo.AddonEventLog.Start()
    Harness.assertTrue(started, startError)
    local attached, reason = ToDo.AddonEventLog.AttachExisting()
    Harness.assertTrue(attached, reason)
    Harness.assertEqual(chatFrame, ToDo.AddonEventLog.chatFrame)
    Harness.assertNil(selectedFrame)
    Harness.assertFalse(openedNewWindow)
    Harness.assertTrue(#chatFrame.messages > 0)
    Harness.assertStringContains(chatFrame.messages[#chatFrame.messages], "EXISTING_TAB_EVENT")

    ToDo.AddonEventLog.chatFrame = nil
    ToDo.AddonEventLog.eventFrame = nil
    ToDo.AddonEventLog.Clear()
    ToDo.Ports.Set("wow", previousWow)
  end)
end
