# ToDoTracker

ToDoTracker is a World of Warcraft Forever addon that helps answer “what
should I do next?” It gathers quest and other character tasks, considers
progress and prerequisites, estimates travel, and organizes the work into an
in-game task list and route.

## Zone plans

**[Browse the static Zone Plans viewer](https://worthy7.github.io/wow-todotracker/)**

The viewer presents generated, character-independent route orders for
individual zones and dungeons, with ordered actions and maps. These are
best-found area plans—not a character-specific schedule or a guaranteed
optimal route. To publish it without a repository workflow, configure GitHub
Pages in the repository settings to deploy from the `main` branch's `/docs`
folder. The link becomes available after Pages publishes the branch.

To rebuild the static site from the existing generated profiles:

```powershell
powershell -ExecutionPolicy Bypass -File offline\build_zone_plan_site.ps1
```

This exports the plans and world-map geometry to `docs/`; it does not run the
optimizer. To regenerate the plans themselves, see
[offline/README.md](offline/README.md).

## Addon features

- Quest and objective task tracking informed by current character progress.
- Route planning that respects task prerequisites and configurable goals.
- Travel estimates and navigation support, including MapWise integration.
- An in-game Zone Guide for exploring quest work by area.
- Nearby target assistance for actionable task objectives and quest NPCs.
- A local FakeWoW scenario explorer for testing planner behavior without
  changing a live character.

To install manually, copy the `ToDoTracker` folder into the WoW Forever
client's `Interface/AddOns/` directory, enable the addon, and reload the UI.
QuestieDB and MapWise provide additional quest and map data; see the offline
documentation for their local setup and tooling requirements.

## Development

The fast regression suite uses Lua 5.1 and FakeWoW:

```powershell
lua tests\run_lua.lua
```

Real QuestieDB/MapWise integration tests are opt-in:

```powershell
lua tests\run_lua.lua --integration
```

For simulator and route-building commands, setup details, and test guidance,
see the documentation below.

## Repository layout

| Path | Purpose |
|---|---|
| `core/` | Shared task, state, and route-planning logic |
| `game/` | In-game UI, route orchestration, and event handling |
| `WoW/` | Live WoW client adapter and FakeWoW client |
| `Taxi/` | Flight-path knowledge and taxi integration |
| `offline/` | Planner service, local web tools, and data exporters |
| `docs/` | Generated static Zone Plans website for GitHub Pages |
| `tests/` | Lua regression and integration tests |

## Project documentation

- [Requirements and behavior contract](REQUIREMENTS.md)
- [Offline tools and static site build](offline/README.md)
- [Test commands and coverage](tests/README.md)
- [Event refresh behavior](EVENT_REFRESH.md)
- [Taxi and flight-path guidance](Taxi/README.md)
