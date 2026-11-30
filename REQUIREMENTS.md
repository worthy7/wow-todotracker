# ToDoTracker requirements (working draft)

This is the living behavior contract for ToDoTracker. It starts from existing
tests and user decisions, but a passing test is evidence of current behavior,
not proof that the behavior is still wanted.

Review requirements here before making architectural changes. When a behavior
is clarified, update its status and add or adjust the focused test that
expresses the agreed outcome.

## Status

- **Confirmed**: explicitly agreed with the user.
- **Test-observed**: represented by a current test; not yet confirmed as the
  desired product behavior.
- **Open**: requires clarification before relying on it for a consequential
  design or behavior change.

## Confirmed requirements

### REQ-DATA-001 — Source tasks are independent of Task List ordering

Master/source task data must not be changed merely to store derived Task List
ordering estimates. Changing Task List ordering should use the already-loaded
task snapshot rather than recollecting task sources.

Evidence: user request to keep loaded quests as master data disconnected from
the Task List; [route_order_spec.lua](tests/route_order_spec.lua) tests
`switching from route-plan to nearest builds from the loaded snapshot`,
`time ordering reuses selected task locations`, and
`time ordering reuses quest estimates from task-list loading`.

### REQ-ARCH-001 — Refactoring follows explicit ownership boundaries

The application should be decomposed into modules with clear responsibility
boundaries. Begin by reviewing behavior expressed in tests and confirming
which behaviors are still wanted; do not mechanically move code based only on
file size or test names.

Evidence: user direction in the 2026-11-29 refactor discussion.

### REQ-ROUTE-007 — Unsuccessful build outcomes have distinct behavior

No-result, thrown-error, cancellation, stale-input, and validation-failure
outcomes must be reviewed and specified separately. They must not be assumed
to share one route-preservation or user-notification policy.

Evidence: user confirmation during the 2026-11-29 requirements review.
Behavior for expected outcomes such as no-result, cancellation, stale input,
and validation failure remains open. A runtime exception is not an expected
product outcome; it is a defect to reproduce and fix, not a fallback policy to
approve.

### REQ-ROUTE-008 — Supported route builds do not throw runtime exceptions

For supported route-build inputs and user workflows, route generation must
complete, return a valid non-success outcome, or be cancelled/stopped through
an explicit path. It must not fail with an uncaught runtime exception.

Evidence: user direction in the 2026-11-29 requirements review. The in-game
failure still needs a specific failing test before the implementation is
changed.

### REQ-TEST-001 — Exercise production planning code in route regressions

Route-build regressions should execute the production route planner and
ordering code. Test doubles should be limited to the WoW client boundary; do
not replace planner or route-ordering behavior with stubs in a test intended
to validate a real route-build workflow.

Evidence: user direction in the 2026-11-29 requirements review. The current
UI-flow route-build test does not satisfy this requirement because it stubs
`GoalPlanner.SearchRouteWithExclusions`, `TravelTimeModel.Build`, and
`RouteOptimizer.OrderStops`.

### REQ-ITEM-001 — Separate item-source display filters from route sources

Task List item-source filters affect only which source-option cards are
displayed. Route item-source selections independently control planner
candidates. Preserve legacy selections in both controls during migration.

Evidence: user decision in the 2026-11-30 item-source settings discussion.

### REQ-ITEM-002 — Use Auction House and unknown-source fallbacks in order

route search tries selected source categories first, then Auction House when
those categories have no candidate. Only after the goal search returns a
dead-end result from a held-item requirement with no known location may it
retry with an explicit zero-travel Unknown source step. Unknown-source steps warn that
acquisition is assumed and are displayed in red. A budget-limited or partial
search must not activate this fallback.

Evidence: user decision in the 2026-11-30 item-source fallback discussion.

## Test-observed behavior to review

These are current test contracts, listed for discussion rather than assumed to
be final requirements.

| ID | Behavior currently exercised | Evidence | Review |
|---|---|---|---|
| REQ-ROUTE-001 | When goal search produces no result, preserve the previously displayed route. | [route_order_spec.lua](tests/route_order_spec.lua), `goal search keeps the previous route when no result is found` | Test-observed; keep distinct from other unsuccessful outcomes under REQ-ROUTE-007. |
| REQ-ROUTE-002 | A route build exposes progress through build stages and elapsed-time data. | [route_order_spec.lua](tests/route_order_spec.lua), `route build stages expose progress and elapsed time` | Open: which progress details are useful to users, versus diagnostics only? |
| REQ-ROUTE-003 | Focused all-task planning collects a greedy near-term route and optimizes its actions; later tasks require a rebuild. | [goal_spec.lua](tests/goal_spec.lua), `focused all-task route collects and optimizes only the near-term actions` | Whole-route mode continues to plan all selected tasks. |
| REQ-ROUTE-004 | Search settings are persisted separately from prepared task inputs. | [route_order_spec.lua](tests/route_order_spec.lua), `route search settings persist and remain independent of task inputs` | Open: confirm which settings should invalidate task capture or require a route rebuild. |
| REQ-ROUTE-005 | Gameplay events do not automatically build a route after the initial plan unless the applicable refresh policy allows it. | [route_build_lifecycle_spec.lua](tests/route_build_lifecycle_spec.lua), `gameplay events never auto-build after the initial plan` | Open: confirm the intended distinction between evaluating changed state, updating a route, and starting optimization. |
| REQ-ROUTE-006 | A newer build invalidates older background work; refreshes arriving during a build are coalesced. | [route_build_lifecycle_spec.lua](tests/route_build_lifecycle_spec.lua), `a newer route build invalidates old background work` and `refreshes during a build are coalesced and survive until finish` | Open: confirm whether in-progress optimization should be cancelled, paused, reconciled, or restarted for each kind of character change. |
| REQ-TASK-001 | Selecting the current route as Task List order does not start a search or reload task sources; switching from it to nearest ordering uses the loaded snapshot. | [route_order_spec.lua](tests/route_order_spec.lua), `task-list current route plan sort consumes without rebuilding` and `switching from route-plan to nearest builds from the loaded snapshot` | Confirmed in principle by REQ-DATA-001; exact missing-plan UX remains open. |

## Open questions

1. **Expected unsuccessful outcomes:** For no-result, cancellation, stale
   input, and validation failure, should the currently published route remain
   visible, be marked stale, or be cleared? What status should the user see?
   Runtime exceptions are handled as defects under REQ-ROUTE-008.
2. **Changes during search:** Which events should only update expected progress,
   which should mark the result stale, and which should cancel or restart
   optimization?
3. **Search completion:** What should “Unlimited” promise: continue until the
   search is exhaustive, or remove only the wall-clock cutoff while retaining
   other stop conditions? When is a provisional route acceptable?
4. **Task List versus route search:** Confirm the boundary between local
   ordering (nearest, travel, time, chain, path) and goal-directed route
   optimization, including which inputs each operation may read or update.
5. **Current live failure:** The UI notification's timer-wrapper stack does not
   identify the underlying route-build exception. Capture the matching
   `Route Build Error` log entry before treating an architectural change as
   the fix. The current UI-flow regression passes but stubs
   `GoalPlanner.SearchRouteWithExclusions`, so it does not exercise the live
   search implementation or reproduce the reported exception.

## Test gaps before route-build refactoring

- The existing UI-flow test `goal search keeps the previous route when no
  result is found` passes, but its planner, travel model, and route optimizer
  are replaced with test doubles. It verifies selected UI/lifecycle behavior;
  it is not evidence that the production route-build path works.
- Add a deterministic route-build regression using `FakeWoWClient` at the
  WoW boundary and the production planner, travel model, and route optimizer.
  Start with a small game-shaped fixture; use a larger named state such as
  `routetest` only if the smaller real-code path does not reproduce the fault.
- Do not refactor route-build modules until a test fails for the behavior at
  issue and passes after the root-cause fix.

## Review history

- **2026-11-29** — Initial draft created from route-build and Task List tests,
  user-confirmed source/ordering separation, and the user's request to review
  requirements before a broad refactor. Test-observed items remain open unless
  explicitly marked confirmed above.
- **2026-11-29** — Confirmed that route-build unsuccessful outcomes need
  separate behavior requirements; the policy for each outcome remains open.
- **2026-11-29** — Confirmed that runtime exceptions are defects, not a normal
  route outcome. Reproduce in a focused test before changing implementation.
- **2026-11-29** — Confirmed route-build regressions should use production
  planner and ordering code, with test doubles limited to the WoW client
  boundary.
