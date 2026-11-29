---
name: testing-diagnostics
description: Use when selecting or changing ToDoTracker tests, validating behavior, or building agent-facing CLI diagnostics.
---

# Testing and diagnostics

## Read first

- [Project guidance](../../../AGENTS.md)
- [Test commands and suite boundaries](../../../tests/README.md)
- The relevant implementation and its closest existing specs

## Choose the smallest useful check

- For normal code changes, start with the exact fast regression test:
  `lua tests\run_lua.lua "<exact registered test name>"`.
- Run `lua tests\run_lua.lua` for the fast FakeWoW/unit regression suite. Keep
  it independent of installed QuestieDB/MapWise catalogs and broad plan builds.
- Use `lua tests\run_lua.lua --integration` only when real catalog or offline
  service integration is part of the requirement. Prefer
  `--quest-tasks <IDs>` for a narrow real-data task check.
- The unfiltered integration run includes a full branch-and-bound plan-job
  scenario. Use an exact test-name filter instead of running all integration
  cases during routine iteration.
- `--quest-task-coverage` is a broad catalog audit; it is not a routine test.
- Performance benchmarks and experimental search probes are opt-in. Do not run
  them for ordinary functional changes. For planner-search performance work,
  follow the dedicated `planner-search-research` skill.

## Test design

- Start from the user-visible requirement and the current architecture. Before
  adding a layer or workaround, check whether the existing design or ownership
  boundary should change instead.
- Prefer a small synthetic fixture and a focused regression that checks the
  resulting task, state transition, route, or service response. Use real-data
  integration only when the catalog itself is material to the behavior.
- Keep expensive production-scale planning out of routine regression tests.
  If a correctness test needs search, constrain it to a small fixture and a
  bounded, intentional target; measure large workloads in a separate
  performance benchmark.
- Refactor within the affected scope after the regression passes. Avoid tests
  that merely mirror implementation details or assert presentation constants.

## Human-visible interface

Do not add automated tests for layout, rendering, labels, or click/scroll
behavior. These require manual inspection in the actual browser or WoW client.
Keep automated coverage on the underlying data and behavior that the interface
consumes, and report the specific manual check needed for UI changes.

## Agent-facing diagnostics

- Prefer the existing offline CLI and service plumbing over ad hoc scripts.
  Start with `lua offline\inspect_state.lua <named-state-or-export-file>` for
  quest/task availability and ranking questions.
- Add or improve a CLI diagnostic when a recurring investigation cannot be
  answered quickly with existing commands. Keep it narrow, deterministic,
  read-only unless explicitly required otherwise, and based on the same
  `planner_service`/core logic as the application.
- Make diagnostic commands cheap by default. Avoid full route search unless
  candidate/task snapshots leave a specific question unresolved; make any
  expensive preview or benchmark explicitly opt-in.
- Include a representative command and expected output in the relevant
  README, and add a focused regression for the behavior the diagnostic itself
  must preserve.
