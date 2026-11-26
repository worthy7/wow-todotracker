local _, ToDo = ...

local wow = ToDo.Ports.Get("wow")
assert(type(wow.SlashCmdList) == "table", "WoW SlashCmdList API is unavailable")
wow.SLASH_TODOTRACKER1 = "/todotracker"
wow.SLASH_TODOTRACKER2 = "/todo"
wow.SLASH_TODOTRACKER3 = "/flowplanner"
wow.SLASH_TODOTRACKER4 = "/flowtasks"
wow.SlashCmdList.TODOTRACKER = ToDo.HandlePlannerCommand

if type(ToDo.Targeting) == "table" and type(ToDo.Targeting.InitializeButton) == "function" then
  local initialized, reason = ToDo.Targeting.InitializeButton(
    wow, ToDo.Targeting.OnUpdate, ToDo.Ports.InCombat())
  if not initialized and type(ToDo.LogDiagnostic) == "function" then
    ToDo.LogDiagnostic("Target button", tostring(reason))
  end
end

ToDo.EventRegistrationFailures = ToDo.Ports.RegisterEvents({
  "ADDON_LOADED",
  "QUEST_LOG_UPDATE", "QUEST_WATCH_UPDATE",
  "QUEST_ACCEPTED", "QUEST_TURNED_IN",
  "PLAYER_LEVEL_UP", "PLAYER_XP_UPDATE", "SPELLS_CHANGED",
  "TAXIMAP_OPENED", "TAXI_NODE_STATUS_CHANGED",
  "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED",
  "ZONE_CHANGED_NEW_AREA", "HEARTHSTONE_BOUND", "PLAYER_CONTROL_GAINED",
  "PLAYER_STARTED_MOVING", "PLAYER_STOPPED_MOVING",
  "UNIT_SPELLCAST_SUCCEEDED",
  "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYERBANKSLOTS_CHANGED",
  "MERCHANT_SHOW", "MERCHANT_CLOSED",
  "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE",
}, ToDo.HandleAddonEvent)
