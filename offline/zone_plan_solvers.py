from __future__ import annotations

from dataclasses import dataclass
import time
from typing import Any, Callable

from ortools.constraint_solver import pywrapcp, routing_enums_pb2
from ortools.sat.python import cp_model


SCALE = 1_000_000
ImprovementCallback = Callable[[list[int], float, float | None, float, int], None]
IncumbentProvider = Callable[[], list[int]]


@dataclass(frozen=True)
class OptimizationResult:
    order: list[int]
    initial_cost: float
    best_cost: float
    status: str
    exact: bool
    best_bound: float | None
    elapsed_seconds: float
    improvements: int
    expanded_states: int = 0
    pruned_states: int = 0


def build_cost_matrix(
    actions: list[dict[str, Any]], distance: Callable[[dict[str, Any], dict[str, Any]], float]
) -> list[list[int]]:
    points = [action["point"] for action in actions]
    return [
        [
            round(distance(left, right) * SCALE)
            for right in points
        ]
        for left in points
    ]


def route_cost(order: list[int], costs: list[list[int]]) -> float:
    return sum(
        costs[left][right] for left, right in zip(order, order[1:])
    ) / SCALE


def order_satisfies_prerequisites(
    order: list[int],
    count: int,
    dependencies: set[tuple[int, int]],
    prerequisite_groups: list[
        tuple[tuple[tuple[int, ...], ...], int]
    ],
) -> bool:
    if len(order) != count or set(order) != set(range(count)):
        return False
    rank = {action: position for position, action in enumerate(order)}
    if any(rank[before] >= rank[after] for before, after in dependencies):
        return False
    return all(
        any(
            all(rank[before] < rank[after] for before in choice)
            for choice in alternatives
        )
        for alternatives, after in prerequisite_groups
    )


def _validate_initial_order(
    costs: list[list[int]],
    dependencies: set[tuple[int, int]],
    prerequisite_groups: list[
        tuple[tuple[tuple[int, ...], ...], int]
    ],
    initial_order: list[int],
) -> None:
    count = len(costs)
    if any(len(row) != count for row in costs):
        raise ValueError("The zone travel-cost matrix must be square.")
    if not order_satisfies_prerequisites(
        initial_order, count, dependencies, prerequisite_groups
    ):
        raise ValueError("The supplied zone-plan incumbent is not feasible.")


def _initial_cost(costs: list[list[int]], order: list[int]) -> int:
    return sum(costs[left][right] for left, right in zip(order, order[1:]))


def optimize_cp_sat(
    costs: list[list[int]],
    dependencies: set[tuple[int, int]],
    prerequisite_groups: list[
        tuple[tuple[tuple[int, ...], ...], int]
    ],
    initial_order: list[int],
    seconds: float | None,
    on_improvement: ImprovementCallback | None = None,
    search_controller: Any = None,
    incumbent_provider: IncumbentProvider | None = None,
) -> OptimizationResult:
    _validate_initial_order(costs, dependencies, prerequisite_groups, initial_order)
    count = len(costs)
    initial = list(initial_order)
    initial_cost = _initial_cost(costs, initial)
    if count < 2:
        return OptimizationResult(
            initial, initial_cost / SCALE, initial_cost / SCALE,
            "OPTIMAL", True, initial_cost / SCALE, 0.0, 0,
        )
    if seconds is not None and seconds <= 0:
        raise ValueError("The per-zone time limit must be positive.")
    if search_controller is not None and search_controller.stop_requested:
        return OptimizationResult(
            initial, initial_cost / SCALE, initial_cost / SCALE,
            "UNKNOWN", False, None, 0.0, 0,
        )

    node_count = count + 1
    model = cp_model.CpModel()
    arcs: list[tuple[int, int, Any]] = []
    arc_vars: dict[tuple[int, int], Any] = {}
    arc_costs: dict[tuple[int, int], int] = {}
    for from_node in range(node_count):
        for to_node in range(node_count):
            if from_node == to_node:
                continue
            arc = model.NewBoolVar(f"arc_{from_node}_{to_node}")
            arc_vars[from_node, to_node] = arc
            arcs.append((from_node, to_node, arc))
            arc_costs[from_node, to_node] = (
                0 if from_node == 0 or to_node == 0
                else costs[from_node - 1][to_node - 1]
            )
    model.AddCircuit(arcs)

    ranks = [
        model.NewIntVar(0, count, f"rank_{node}")
        for node in range(node_count)
    ]
    model.Add(ranks[0] == 0)
    for (from_node, to_node), arc in arc_vars.items():
        if to_node != 0:
            model.Add(
                ranks[to_node] == ranks[from_node] + 1
            ).OnlyEnforceIf(arc)

    for before, after in dependencies:
        model.Add(ranks[before + 1] < ranks[after + 1])
    for group_index, (alternatives, after) in enumerate(prerequisite_groups):
        completed_alternatives = []
        for choice_index, choice in enumerate(alternatives):
            ordered_actions = []
            for before in choice:
                before_rank = ranks[before + 1]
                after_rank = ranks[after + 1]
                ordered = model.NewBoolVar(
                    f"prerequisite_{group_index}_{choice_index}_{before}"
                )
                model.Add(before_rank < after_rank).OnlyEnforceIf(ordered)
                model.Add(before_rank > after_rank).OnlyEnforceIf(ordered.Not())
                ordered_actions.append(ordered)
            completed = model.NewBoolVar(
                f"prerequisite_choice_{group_index}_{choice_index}"
            )
            for ordered in ordered_actions:
                model.Add(completed <= ordered)
            model.Add(
                completed >= sum(ordered_actions) - len(ordered_actions) + 1
            )
            completed_alternatives.append(completed)
        model.Add(sum(completed_alternatives) >= 1)

    model.Minimize(sum(
        arc_costs[from_node, to_node] * arc
        for (from_node, to_node), arc in arc_vars.items()
    ))
    validation_error = model.Validate()
    if validation_error:
        raise ValueError(f"Invalid CP-SAT zone-plan model: {validation_error}")

    hinted_route = [0] + [index + 1 for index in initial] + [0]
    for from_node, to_node in zip(hinted_route, hinted_route[1:]):
        model.AddHint(arc_vars[from_node, to_node], 1)
    for position, action_index in enumerate(initial, start=1):
        model.AddHint(ranks[action_index + 1], position)

    class ImprovementCallback(cp_model.CpSolverSolutionCallback):
        def __init__(self) -> None:
            super().__init__()
            self.best_order = list(initial)
            self.best_objective = initial_cost
            self.improvements = 0
            self.started = time.monotonic()

        def OnSolutionCallback(self) -> None:
            objective = round(self.ObjectiveValue())
            if objective >= self.best_objective:
                return
            order = sorted(
                range(count),
                key=lambda action_index: self.Value(ranks[action_index + 1]),
            )
            if not order_satisfies_prerequisites(
                order, count, dependencies, prerequisite_groups
            ):
                raise RuntimeError(
                    "CP-SAT zone-plan solution violates route prerequisites."
                )
            self.best_order = order
            self.best_objective = objective
            self.improvements += 1
            if on_improvement is not None:
                on_improvement(
                    order,
                    objective / SCALE,
                    self.BestObjectiveBound() / SCALE,
                    time.monotonic() - self.started,
                    self.improvements,
                )

    solver = cp_model.CpSolver()
    solver.parameters.num_search_workers = 1
    solver.parameters.random_seed = 1
    solver.parameters.log_search_progress = False
    if seconds is not None:
        solver.parameters.max_time_in_seconds = seconds
    external_proof: tuple[list[int], int] | None = None
    if incumbent_provider is not None:
        def check_shared_incumbent(bound: float) -> None:
            nonlocal external_proof
            order = incumbent_provider()
            if not order_satisfies_prerequisites(
                order, count, dependencies, prerequisite_groups
            ):
                raise RuntimeError(
                    "The shared zone-plan incumbent is not feasible."
                )
            cost = _initial_cost(costs, order)
            if bound >= cost:
                external_proof = (list(order), cost)
                solver.StopSearch()

        solver.best_bound_callback = check_shared_incumbent
    callback = ImprovementCallback()
    started = time.monotonic()
    if search_controller is not None:
        search_controller.register(solver)
        if search_controller.stop_requested:
            search_controller.unregister(solver)
            return OptimizationResult(
                initial, initial_cost / SCALE, initial_cost / SCALE,
                "UNKNOWN", False, None, 0.0, 0,
            )
    try:
        status_code = solver.Solve(model, callback)
    finally:
        if search_controller is not None:
            search_controller.unregister(solver)
    elapsed = time.monotonic() - started
    status = solver.StatusName(status_code)
    if status_code in (cp_model.INFEASIBLE, cp_model.MODEL_INVALID):
        raise RuntimeError(f"CP-SAT zone-plan search ended with {status}.")
    best_order = list(callback.best_order)
    best_objective = callback.best_objective
    exact = status_code == cp_model.OPTIMAL
    if external_proof is not None and external_proof[1] <= best_objective:
        best_order, best_objective = external_proof
        exact = True
    if exact:
        status = "OPTIMAL"
        best_bound = best_objective / SCALE
    else:
        best_bound = (
            solver.BestObjectiveBound() / SCALE
            if status_code in (cp_model.OPTIMAL, cp_model.FEASIBLE)
            else None
        )
    return OptimizationResult(
        best_order,
        initial_cost / SCALE,
        best_objective / SCALE,
        status,
        exact,
        best_bound,
        elapsed,
        callback.improvements,
    )


def optimize_branch_and_bound(
    costs: list[list[int]],
    dependencies: set[tuple[int, int]],
    prerequisite_groups: list[
        tuple[tuple[tuple[int, ...], ...], int]
    ],
    initial_order: list[int],
    seconds: float | None,
    on_improvement: ImprovementCallback | None = None,
    search_controller: Any = None,
    incumbent_provider: IncumbentProvider | None = None,
    action_kinds: list[str] | None = None,
) -> OptimizationResult:
    _validate_initial_order(costs, dependencies, prerequisite_groups, initial_order)
    count = len(costs)
    if action_kinds is not None and len(action_kinds) != count:
        raise ValueError("The action-kind list must match the cost matrix.")
    phase_order = {"pickup": 0, "objective": 1, "turnin": 2}
    phase_priorities = (
        [phase_order.get(kind, len(phase_order)) for kind in action_kinds]
        if action_kinds is not None
        else [0] * count
    )
    initial = list(initial_order)
    initial_cost = _initial_cost(costs, initial)
    if count < 2:
        return OptimizationResult(
            initial, initial_cost / SCALE, initial_cost / SCALE,
            "OPTIMAL", True, initial_cost / SCALE, 0.0, 0,
        )
    if seconds is not None and seconds <= 0:
        raise ValueError("The per-zone time limit must be positive.")

    all_mask = (1 << count) - 1
    required_before = [0] * count
    for before, after in dependencies:
        required_before[after] |= 1 << before
    groups_by_after: list[list[tuple[int, ...]]] = [[] for _ in range(count)]
    for alternatives, after in prerequisite_groups:
        groups_by_after[after].append(tuple(
            sum(1 << action for action in choice)
            for choice in alternatives
        ))

    minimum_incoming = [
        min((costs[other][node] for other in range(count) if other != node),
            default=0)
        for node in range(count)
    ]
    minimum_outgoing = [
        min((costs[node][other] for other in range(count) if other != node),
            default=0)
        for node in range(count)
    ]
    symmetric_costs = [
        [
            min(costs[left][right], costs[right][left])
            for right in range(count)
        ]
        for left in range(count)
    ]
    mst_cache: dict[int, int] = {}

    def bit_indices(mask: int):
        while mask:
            bit = mask & -mask
            yield bit.bit_length() - 1
            mask ^= bit

    def mst_cost(mask: int) -> int:
        cached = mst_cache.get(mask)
        if cached is not None:
            return cached
        nodes = list(bit_indices(mask))
        if len(nodes) < 2:
            result = 0
        else:
            start = nodes[0]
            remaining = set(nodes[1:])
            best_edge = {
                node: symmetric_costs[start][node] for node in remaining
            }
            result = 0
            while remaining:
                node = min(remaining, key=best_edge.__getitem__)
                result += best_edge[node]
                remaining.remove(node)
                for other in remaining:
                    best_edge[other] = min(
                        best_edge[other], symmetric_costs[node][other]
                    )
        if len(mst_cache) < 20_000:
            mst_cache[mask] = result
        return result

    def lower_bound(mask: int, last: int | None) -> int:
        nodes = list(bit_indices(mask))
        if not nodes:
            return 0
        incoming_values = [minimum_incoming[node] for node in nodes]
        outgoing_values = [minimum_outgoing[node] for node in nodes]
        incoming_bound = sum(incoming_values)
        outgoing_bound = sum(outgoing_values) - min(outgoing_values)
        if last is None:
            incoming_bound -= min(incoming_values)
        else:
            outgoing_bound += min(costs[last][node] for node in nodes)
        bound = max(incoming_bound, outgoing_bound)
        if len(nodes) <= 64:
            tree_bound = mst_cost(mask)
            if last is not None:
                tree_bound += min(costs[last][node] for node in nodes)
            bound = max(bound, tree_bound)
        return bound

    def is_ready(action: int, done: int) -> bool:
        if required_before[action] & ~done:
            return False
        return all(
            any(done & choice == choice for choice in alternatives)
            for alternatives in groups_by_after[action]
        )

    best_order = initial
    best_cost = initial_cost

    def adopt_shared_incumbent() -> None:
        nonlocal best_order, best_cost
        if incumbent_provider is None:
            return
        order = incumbent_provider()
        if not order_satisfies_prerequisites(
            order, count, dependencies, prerequisite_groups
        ):
            raise RuntimeError("The shared zone-plan incumbent is not feasible.")
        cost = _initial_cost(costs, order)
        if cost < best_cost:
            best_order = list(order)
            best_cost = cost

    adopt_shared_incumbent()
    root_bound = min(initial_cost, lower_bound(all_mask, None))
    started = time.monotonic()
    expanded = 0
    pruned = 0
    improvements = 0
    stopped_reason: str | None = None
    prefix: list[int] = []

    def search(done: int, last: int | None, path_cost: int) -> None:
        nonlocal best_order, best_cost, expanded, pruned
        nonlocal improvements, stopped_reason
        if stopped_reason is not None:
            return
        if search_controller is not None and search_controller.stop_requested:
            stopped_reason = "STOPPED"
            return
        if seconds is not None and time.monotonic() - started >= seconds:
            stopped_reason = "FEASIBLE"
            return
        expanded += 1
        if incumbent_provider is not None and expanded % 256 == 0:
            adopt_shared_incumbent()
        remaining = all_mask ^ done
        if not remaining:
            if path_cost < best_cost:
                best_cost = path_cost
                best_order = list(prefix)
                improvements += 1
                if on_improvement is not None:
                    on_improvement(
                        best_order,
                        best_cost / SCALE,
                        root_bound / SCALE,
                        time.monotonic() - started,
                        improvements,
                    )
            return
        if path_cost + lower_bound(remaining, last) >= best_cost:
            pruned += 1
            return

        candidates = [
            action for action in bit_indices(remaining)
            if is_ready(action, done)
        ]
        if last is None:
            candidates.sort(
                key=lambda action: (
                    phase_priorities[action],
                    minimum_incoming[action] + minimum_outgoing[action],
                    action,
                )
            )
        else:
            candidates.sort(key=lambda action: (
                phase_priorities[action],
                costs[last][action],
                action,
            ))
        if not candidates:
            pruned += 1
            return
        for action in candidates:
            prefix.append(action)
            search(
                done | (1 << action),
                action,
                path_cost + (costs[last][action] if last is not None else 0),
            )
            prefix.pop()
            if stopped_reason is not None:
                return

    search(0, None, 0)
    elapsed = time.monotonic() - started
    exact = stopped_reason is None
    status = "OPTIMAL" if exact else stopped_reason
    best_bound = best_cost if exact else min(root_bound, best_cost)
    return OptimizationResult(
        best_order,
        initial_cost / SCALE,
        best_cost / SCALE,
        status or "FEASIBLE",
        exact,
        best_bound / SCALE,
        elapsed,
        improvements,
        expanded,
        pruned,
    )


def optimize_routing_model(
    costs: list[list[int]],
    dependencies: set[tuple[int, int]],
    prerequisite_groups: list[
        tuple[tuple[tuple[int, ...], ...], int]
    ],
    initial_order: list[int],
    seconds: float,
    on_improvement: ImprovementCallback | None = None,
    search_controller: Any = None,
) -> OptimizationResult:
    _validate_initial_order(costs, dependencies, prerequisite_groups, initial_order)
    count = len(costs)
    initial = list(initial_order)
    initial_cost = _initial_cost(costs, initial)
    best_order = list(initial)
    best_cost = initial_cost
    if count < 2:
        return OptimizationResult(
            initial, initial_cost / SCALE, initial_cost / SCALE,
            "ROUTING_SUCCESS", False, None, 0.0, 0,
        )
    if seconds <= 0:
        raise ValueError("The RoutingModel time limit must be positive.")
    if search_controller is not None and search_controller.stop_requested:
        return OptimizationResult(
            initial, initial_cost / SCALE, initial_cost / SCALE,
            "STOPPED", False, None, 0.0, 0,
        )

    start_node, end_node = count, count + 1
    manager = pywrapcp.RoutingIndexManager(
        count + 2, 1, [start_node], [end_node]
    )
    routing = pywrapcp.RoutingModel(manager)

    def cost_callback(from_index: int, to_index: int) -> int:
        from_node = manager.IndexToNode(from_index)
        to_node = manager.IndexToNode(to_index)
        if from_node >= count or to_node >= count:
            return 0
        return costs[from_node][to_node]

    cost_index = routing.RegisterTransitCallback(cost_callback)
    routing.SetArcCostEvaluatorOfAllVehicles(cost_index)

    def order_callback(_from_index: int, to_index: int) -> int:
        return int(manager.IndexToNode(to_index) < count)

    order_index = routing.RegisterTransitCallback(order_callback)
    routing.AddDimension(order_index, 0, count, True, "Order")
    order = routing.GetDimensionOrDie("Order")
    solver = routing.solver()
    for before, after in dependencies:
        solver.Add(
            order.CumulVar(manager.NodeToIndex(before))
            < order.CumulVar(manager.NodeToIndex(after))
        )
    for group_index, (alternatives, after) in enumerate(prerequisite_groups):
        after_index = manager.NodeToIndex(after)
        completed_alternatives = []
        for choice_index, choice in enumerate(alternatives):
            ordered_actions = [
                solver.IsLessVar(
                    order.CumulVar(manager.NodeToIndex(before)),
                    order.CumulVar(after_index),
                )
                for before in choice
            ]
            completed = solver.BoolVar(
                f"prerequisite_{group_index}_{choice_index}"
            )
            for ordered in ordered_actions:
                solver.Add(completed <= ordered)
            solver.Add(
                completed >= solver.Sum(ordered_actions) - len(ordered_actions) + 1
            )
            completed_alternatives.append(completed)
        solver.Add(solver.Sum(completed_alternatives) >= 1)

    parameters = pywrapcp.DefaultRoutingSearchParameters()
    parameters.first_solution_strategy = (
        routing_enums_pb2.FirstSolutionStrategy.PARALLEL_CHEAPEST_INSERTION
    )
    parameters.local_search_metaheuristic = (
        routing_enums_pb2.LocalSearchMetaheuristic.GUIDED_LOCAL_SEARCH
    )
    parameters.time_limit.FromMilliseconds(max(1, round(seconds * 1000)))
    parameters.log_search = False

    initial_solution = routing.ReadAssignmentFromRoutes([initial], True)
    if initial_solution is None:
        raise RuntimeError(
            "OR-Tools RoutingModel rejected the feasible zone-plan incumbent."
        )

    improvements = 0
    started = time.monotonic()

    def extract_order(assignment) -> list[int]:
        result = []
        index = routing.Start(0)
        while not routing.IsEnd(index):
            node = manager.IndexToNode(index)
            if node < count:
                result.append(node)
            index = assignment.Value(routing.NextVar(index))
        return result

    def consider_candidate(candidate: list[int]) -> None:
        nonlocal best_order, best_cost, improvements
        if len(candidate) != count or len(set(candidate)) != count:
            raise RuntimeError(
                "RoutingModel did not visit every zone action exactly once."
            )
        if not order_satisfies_prerequisites(
            candidate, count, dependencies, prerequisite_groups
        ):
            raise RuntimeError(
                "RoutingModel zone-plan solution violates route prerequisites."
            )
        candidate_cost = _initial_cost(costs, candidate)
        if candidate_cost >= best_cost:
            return
        best_order, best_cost = list(candidate), candidate_cost
        improvements += 1
        if on_improvement is not None:
            on_improvement(
                best_order,
                best_cost / SCALE,
                None,
                time.monotonic() - started,
                improvements,
            )

    class RoutingImprovementMonitor(pywrapcp.SearchMonitor):
        def __init__(self) -> None:
            super().__init__(solver)
            self.assignment = solver.Assignment()
            for index in range(routing.Size()):
                self.assignment.Add(routing.NextVar(index))

        def AtSolution(self) -> bool:
            self.assignment.Store()
            consider_candidate(extract_order(self.assignment))
            return True

    improvement_monitor = RoutingImprovementMonitor()
    routing.AddSearchMonitor(improvement_monitor)

    if search_controller is not None:
        search_controller.register(solver)
        if search_controller.stop_requested:
            search_controller.unregister(solver)
            return OptimizationResult(
                initial, initial_cost / SCALE, initial_cost / SCALE,
                "STOPPED", False, None, 0.0, 0,
            )
    try:
        solution = routing.SolveFromAssignmentWithParameters(
            initial_solution, parameters
        )
    finally:
        if search_controller is not None:
            search_controller.unregister(solver)

    if solution is not None:
        consider_candidate(extract_order(solution))
    status_names = {
        0: "NOT_SOLVED",
        1: "ROUTING_SUCCESS",
        2: "ROUTING_PARTIAL_SUCCESS",
        3: "ROUTING_FAIL",
        4: "ROUTING_FAIL_TIMEOUT",
        5: "ROUTING_INVALID",
        6: "ROUTING_INFEASIBLE",
    }
    return OptimizationResult(
        best_order,
        initial_cost / SCALE,
        best_cost / SCALE,
        status_names.get(routing.status(), "ROUTING_UNKNOWN"),
        False,
        None,
        time.monotonic() - started,
        improvements,
    )
