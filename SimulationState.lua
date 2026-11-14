local _, ToDo = ...
ToDo = ToDo or {}

if type(ToDo.ActionState) ~= "table" then
  error("ActionState.lua must be loaded before SimulationState.lua", 2)
end

ToDo.SimulationState = ToDo.ActionState
return ToDo.SimulationState
