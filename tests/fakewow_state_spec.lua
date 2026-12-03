return function(Harness, ToDo, fixtures)
  local stateCodec = ToDo.FakeWoWState

  Harness.test("FakeWoW state export round-trips into a fake client", function()
    local snapshot = {
      level = 35,
      faction = "Alliance",
      class = "WARRIOR",
      race = "Human",
      inCombat = false,
      mapPosition = { mapID = 101, x = 0.25, y = 0.75, zone = "Desolace" },
      worldPosition = { c = 0, x = -11526.8, y = -713.2, zone = "Stranglethorn Vale" },
      quests = {
        [1022] = { active = true, title = 'The "Quoted" Quest\nProgress' },
      },
      completedQuests = {
        [2398] = true,
      },
      questObjectives = {
        [1022] = {
          { index = 1, type = "item", text = "Kill Bloodscalp mobs", numFulfilled = 2,
            numRequired = 10, finished = false },
        },
      },
      questReadyToTurnIn = {
        [2398] = true,
      },
      bags = { [12345] = 4 },
      bank = { [67890] = 2 },
      knownFlightPaths = { [123] = true, [456] = false },
      flightPathStatuses = { ["123"] = "discovered" },
      skills = { [171] = 225 },
      knownSpells = { [1234] = true },
      knownRecipes = { [9876] = true },
      professions = { [171] = 225 },
      professionSlots = { [171] = 1 },
      classTrainerSpellsDue = { [42] = true },
      xpState = { level = 35, xp = 1200, maxLevel = 60 },
      plannerSettings = {
        planTarget = { mode = "reachLevel", level = 45 },
        constraints = { planningHorizonLevels = 4 },
        goalFilters = { availableQuests = true, availableQuestNPC = false },
      },
      characterName = "must not be exported",
      guid = "must not be exported",
    }

    local encoded, encodeError = stateCodec.Encode(snapshot)
    Harness.assertTrue(type(encoded) == "string", encodeError)
    Harness.assertTrue(encoded:match("^TTFW2:") ~= nil)

    local decoded, decodeError = stateCodec.Decode(encoded)
    Harness.assertTrue(type(decoded) == "table", decodeError)
    Harness.assertEqual(35, decoded.level)
    Harness.assertEqual("Alliance", decoded.faction)
    Harness.assertEqual("WARRIOR", decoded.class)
    Harness.assertEqual("Human", decoded.race)
    Harness.assertEqual(101, decoded.mapPosition.mapID)
    Harness.assertEqual(0, decoded.worldPosition.c)
    Harness.assertEqual(-11526.8, decoded.worldPosition.x)
    Harness.assertEqual('The "Quoted" Quest\nProgress', decoded.quests[1022].title)
    Harness.assertEqual(2, decoded.questObjectives[1022][1].numFulfilled)
    Harness.assertEqual(4, decoded.bags[12345])
    Harness.assertTrue(decoded.knownFlightPaths[123])
    Harness.assertEqual(1200, decoded.xpState.xp)
    Harness.assertEqual("reachLevel", decoded.plannerSettings.planTarget.mode)
    Harness.assertEqual(45, decoded.plannerSettings.planTarget.level)
    Harness.assertEqual(4,
      decoded.plannerSettings.constraints.planningHorizonLevels)
    Harness.assertTrue(decoded.plannerSettings.goalFilters.availableQuests)
    Harness.assertNil(decoded.characterName)
    Harness.assertNil(decoded.guid)

    local fake, fakeError = fixtures.FakeWoWClient.FromEncodedState(encoded, stateCodec)
    Harness.assertTrue(fake ~= nil, fakeError)
    Harness.assertEqual(1022, next(fake.quests))
    Harness.assertEqual(4, fake:GetBagCount(12345))
    Harness.assertEqual(225, fake.actionState.skills[171])
    Harness.assertEqual(35, fake.level)
    Harness.assertEqual("WARRIOR", fake.UnitClassBase("player"))
    local _, race = fake.UnitRace("player")
    Harness.assertEqual("Human", race)
    Harness.assertEqual("Desolace", fake.position.zone)
    local previousWoW = ToDo.Ports.Get("wow")
    ToDo.Ports.Set("wow", fake)
    local playerPositionOK, playerPosition = pcall(ToDo.WorldContext.Player)
    ToDo.Ports.Set("wow", previousWoW)
    Harness.assertTrue(playerPositionOK, playerPosition)
    Harness.assertEqual(0, playerPosition.c)
    Harness.assertEqual(-11526.8, playerPosition.x)
    fake:SetPosition(102, 0.5, 0.5, "Next Zone")
    Harness.assertNil(fake:GetRouteWorldPosition())
  end)

  Harness.test("legacy FakeWoW exports migrate world coordinates on import", function()
    local legacyExport = "TTFW1:eyJmb3JtYXQiOiJUb0RvVHJhY2tlci1GYWtlV29XLVN0YXRlIiwic3RhdGUiOnsiZmFjdGlvbiI6IkFsbGlhbmNlIiwibGV2ZWwiOjEsInBvc2l0aW9uIjp7Im1hcElEIjowLCJ4IjotMTIsInkiOjM0LCJ6b25lIjoiT2xkIFpvbmUifX0sInZlcnNpb24iOjF9"
    local decoded, decodeError = stateCodec.Decode(legacyExport)
    Harness.assertTrue(type(decoded) == "table", decodeError)
    Harness.assertNil(decoded.mapPosition)
    Harness.assertEqual(0, decoded.worldPosition.c)
    Harness.assertEqual(-12, decoded.worldPosition.x)
    Harness.assertEqual(34, decoded.worldPosition.y)

    local fake, fakeError = fixtures.FakeWoWClient.FromEncodedState(legacyExport, stateCodec)
    Harness.assertTrue(fake ~= nil, fakeError)
    local worldPosition = fake:GetRouteWorldPosition()
    Harness.assertEqual(0, worldPosition.c)
    Harness.assertEqual(-12, worldPosition.x)
    Harness.assertEqual("Old Zone", fake.position.zone)
  end)

  Harness.test("FakeWoW state preserves generic class and Human race masks", function()
    local encoded, encodeError = stateCodec.Encode({
      level = 1,
      faction = "Alliance",
      classMask = 0,
      race = "Human",
      raceMask = 1,
      worldPosition = { c = 0, x = -8940, y = -129 },
    })
    Harness.assertTrue(type(encoded) == "string", encodeError)
    local decoded, decodeError = stateCodec.Decode(encoded)
    Harness.assertTrue(type(decoded) == "table", decodeError)
    Harness.assertEqual(0, decoded.classMask)
    Harness.assertEqual(1, decoded.raceMask)

    local fake, fakeError = fixtures.FakeWoWClient.FromEncodedState(encoded, stateCodec)
    Harness.assertTrue(fake ~= nil, fakeError)
    Harness.assertEqual(0, fake.actionState.classMask)
    Harness.assertEqual(1, fake.actionState.raceMask)
    fake:ApplyAction({ type = "setBagCount", itemID = 12345, count = 1 })
    Harness.assertEqual(0, fake.actionState.classMask)
    Harness.assertEqual(1, fake.actionState.raceMask)
  end)

  Harness.test("FakeWoW state decoder rejects malformed and unknown-version exports", function()
    local decoded, malformedReason = stateCodec.Decode("TTFW2:not-base64!")
    Harness.assertNil(decoded)
    Harness.assertTrue(type(malformedReason) == "string")

    local unknownVersion, versionReason = stateCodec.Decode("TTFW3:AAAA")
    Harness.assertNil(unknownVersion)
    Harness.assertTrue(type(versionReason) == "string")
  end)

  Harness.test("FakeWoW state encoder rejects cycles without altering input", function()
    local snapshot = {
      level = 1,
      faction = "Alliance",
      mapPosition = { mapID = 1, x = 0, y = 0 },
    }
    snapshot.quests = { [1] = { active = true } }
    snapshot.quests[1].self = snapshot.quests[1]
    local encoded, reason = stateCodec.Encode(snapshot)
    Harness.assertNil(encoded)
    Harness.assertTrue(type(reason) == "string")
    Harness.assertTrue(snapshot.quests[1].self == snapshot.quests[1])
  end)

  local externalExport = rawget(_G, "FAKEWOW_STATE_EXPORT")
  if type(externalExport) == "string" then
    Harness.test("supplied FakeWoW state export loads for offline tests", function()
      local fake, reason = fixtures.FakeWoWClient.FromEncodedState(externalExport, stateCodec)
      Harness.assertTrue(fake ~= nil, reason)
      ToDo.FakeWoWState.OfflineTestClient = fake
      Harness.assertTrue(type(fake.position) == "table")
    end)
  end
end
