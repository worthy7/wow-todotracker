package = "todotracker-offline"
version = "1.0-1"

source = {
  url = "file://.",
}

description = {
  summary = "Lua offline tools for ToDoTracker",
  license = "MIT",
}

dependencies = {
  "lua >= 5.1",
  "lua-json >= 1.0",
  "luasocket >= 2.0",
}

build = {
  type = "builtin",
  modules = {},
}
