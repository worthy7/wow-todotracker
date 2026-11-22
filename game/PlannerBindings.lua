local _, ToDo = ...

local wow = ToDo.Ports.Get("wow")
assert(type(wow.SlashCmdList) == "table", "WoW SlashCmdList API is unavailable")
wow.SLASH_TODOTRACKER1 = "/todotracker"
wow.SLASH_TODOTRACKER2 = "/todo"
wow.SLASH_TODOTRACKER3 = "/flowplanner"
wow.SLASH_TODOTRACKER4 = "/flowtasks"
wow.SlashCmdList.TODOTRACKER = ToDo.HandlePlannerCommand

ToDo.EventRegistrationFailures = ToDo.Ports.RegisterEvents({
  "ADDON_LOADED",
  "QUEST_LOG_UPDATE", "QUEST_WATCH_UPDATE",
  "QUEST_ACCEPTED", "QUEST_TURNED_IN",
  "PLAYER_LEVEL_UP", "SPELLS_CHANGED",
  "TAXIMAP_OPENED", "TAXI_NODE_STATUS_CHANGED",
  "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED",
  "ZONE_CHANGED_NEW_AREA", "HEARTHSTONE_BOUND", "PLAYER_CONTROL_GAINED",
  "UNIT_SPELLCAST_SUCCEEDED",
  "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYERBANKSLOTS_CHANGED",
}, ToDo.HandleAddonEvent)
