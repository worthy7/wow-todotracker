#!/usr/bin/env python3
"""Optimize a QuestieDB-backed Deadmines task export with OR-Tools.

Usage:
    python offline\\deadmines_ortools.py input.json output-job.json [--time-limit 30]
"""

from __future__ import annotations

import argparse
import json
import math
import sys
import time
from pathlib import Path
from typing import Any

try:
    from ortools.constraint_solver import pywrapcp, routing_enums_pb2
except ImportError as exc:
    raise SystemExit(
        "OR-Tools is required for this optional prototype. "
        "Install it with: python -m pip install ortools"
    ) from exc


SCALE = 1_000_000
FORMAT = "TDT-DEADMINES-ORTOOLS-V2"


def fail(message: str) -> None:
    raise SystemExit(message)


def load_input(path: Path) -> dict[str, Any]:
    try:
        with path.open(encoding="utf-8") as source:
            data = json.load(source)
    except (OSError, json.JSONDecodeError) as error:
        fail(f"Could not read {path}: {error}")
    if not isinstance(data, dict) or data.get("format") != FORMAT:
        fail(f"Expected a {FORMAT} export.")

    nodes = data.get("nodes")
    matrix = data.get("travelSeconds")
    if not isinstance(nodes, list) or not nodes:
        fail("The export contains no route actions.")
    if any(not isinstance(node, dict) for node in nodes):
        fail("Every route action must be an object.")
    size = len(nodes) + 2
    if not isinstance(matrix, list) or len(matrix) != size:
        fail(f"Expected a {size}x{size} travel matrix.")
    if any(not isinstance(row, list) or len(row) != size for row in matrix):
        fail(f"Expected a {size}x{size} travel matrix.")

    route_keys = [node.get("routeKey") for node in nodes]
    if any(not isinstance(key, str) or not key for key in route_keys):
        fail("Every action must have a route key.")
    if len(set(route_keys)) != len(route_keys):
        fail("The export contains duplicate route keys.")
    for row in matrix:
        if any(not isinstance(value, (int, float))
               or not math.isfinite(value) or value < 0 for value in row):
            fail("Travel costs must be finite nonnegative numbers.")
    for node in nodes:
        seconds = node.get("serviceSeconds")
        if not isinstance(seconds, (int, float)) or not math.isfinite(seconds) or seconds < 0:
            fail(f"Invalid task duration for {node['routeKey']}.")
        point = node.get("point")
        if (not isinstance(point, dict)
                or any(not isinstance(point.get(field), (int, float))
                       for field in ("c", "x", "y"))):
            fail(f"Action {node['routeKey']} has no usable map point.")
    if not isinstance(data.get("origin"), dict):
        fail("The export has no starting point.")
    if not isinstance(data.get("precedence", []), list):
        fail("The export has an invalid precedence list.")
    if not isinstance(data.get("precedenceAny", []), list):
        fail("The export has an invalid alternative-precedence list.")
    capacity = data.get("questLogCapacity")
    if not isinstance(capacity, int) or capacity < 1:
        fail("The export has no positive quest-log capacity.")
    return data


def make_feasible_seed(data: dict[str, Any]) -> list[int]:
    nodes = data["nodes"]
    keys = [node["routeKey"] for node in nodes]
    key_to_node = {key: index for index, key in enumerate(keys)}
    dependencies = {key: set() for key in keys}
    for edge in data.get("precedence", []):
        before, after = edge.get("before"), edge.get("after")
        if before not in key_to_node or after not in key_to_node:
            raise ValueError(f"Unknown action in prerequisite {edge!r}.")
        dependencies[after].add(before)
    groups = sorted(
        data.get("precedenceAny", []),
        key=lambda group: len(group.get("before", [])),
    )
    adjacency = {key: set() for key in keys}
    for after, before_keys in dependencies.items():
        for before in before_keys:
            adjacency[before].add(after)

    def path_exists(start: str, target: str) -> bool:
        pending = [start]
        seen: set[str] = set()
        while pending:
            current = pending.pop()
            if current == target:
                return True
            if current in seen:
                continue
            seen.add(current)
            pending.extend(adjacency[current] - seen)
        return False

    def nearest_topological_order() -> list[int] | None:
        remaining = set(keys)
        completed: set[str] = set()
        order: list[int] = []
        current_matrix_node = 0
        held_quests = 0
        capacity = data["questLogCapacity"]
        while remaining:
            ready = []
            for key in remaining:
                if not dependencies[key].issubset(completed):
                    continue
                node = nodes[key_to_node[key]]
                delta = 0
                if not node.get("handInOnly"):
                    if node.get("kind") == "availableQuest":
                        delta = 1
                    elif node.get("kind") == "turnin":
                        delta = -1
                if held_quests + delta < 0 or held_quests + delta > capacity:
                    continue
                matrix_node = key_to_node[key] + 1
                ready.append((
                    data["travelSeconds"][current_matrix_node][matrix_node],
                    key,
                    delta,
                ))
            if not ready:
                return None
            _, selected, delta = min(ready)
            node_index = key_to_node[selected]
            order.append(node_index)
            completed.add(selected)
            remaining.remove(selected)
            current_matrix_node = node_index + 1
            held_quests += delta
        return order

    result: list[int] | None = None
    visits = 0

    def select_alternatives(group_index: int) -> bool:
        nonlocal result, visits
        visits += 1
        if visits > 100_000:
            return False
        if group_index == len(groups):
            result = nearest_topological_order()
            return result is not None
        group = groups[group_index]
        after = group.get("after")
        if after not in key_to_node:
            raise ValueError(f"Unknown action in alternative prerequisite {group!r}.")
        for before in sorted(set(group.get("before", []))):
            if before not in key_to_node:
                raise ValueError(f"Unknown action in alternative prerequisite {group!r}.")
            if before == after or path_exists(after, before):
                continue
            adjacency[before].add(after)
            dependencies[after].add(before)
            if select_alternatives(group_index + 1):
                return True
            adjacency[before].remove(after)
            dependencies[after].remove(before)
        return False

    if not select_alternatives(0) or result is None:
        raise ValueError(
            "Could not construct a feasible seed route from the exported "
            "task dependencies and quest-log capacity."
        )
    return result


def solve(data: dict[str, Any], time_limit: int) -> dict[str, Any]:
    nodes = data["nodes"]
    count = len(nodes)
    start_node, end_node = 0, count + 1
    manager = pywrapcp.RoutingIndexManager(
        count + 2, 1, [start_node], [end_node]
    )
    routing = pywrapcp.RoutingModel(manager)
    travel = [[round(value * SCALE) for value in row]
              for row in data["travelSeconds"]]
    route_key_to_node = {
        node["routeKey"]: index + 1 for index, node in enumerate(nodes)
    }

    def cost_callback(from_index: int, to_index: int) -> int:
        from_node = manager.IndexToNode(from_index)
        to_node = manager.IndexToNode(to_index)
        return travel[from_node][to_node]

    cost_index = routing.RegisterTransitCallback(cost_callback)
    routing.SetArcCostEvaluatorOfAllVehicles(cost_index)

    def order_callback(_from_index: int, to_index: int) -> int:
        return int(manager.IndexToNode(to_index) != end_node)

    order_index = routing.RegisterTransitCallback(order_callback)
    routing.AddDimension(order_index, 0, count + 1, True, "Order")
    order = routing.GetDimensionOrDie("Order")
    solver = routing.solver()

    def action_index(route_key: Any) -> int:
        if route_key not in route_key_to_node:
            raise ValueError(f"Unknown action in prerequisite: {route_key!r}.")
        return manager.NodeToIndex(route_key_to_node[route_key])

    for edge in data.get("precedence", []):
        before = action_index(edge.get("before"))
        after = action_index(edge.get("after"))
        solver.Add(order.CumulVar(before) < order.CumulVar(after))

    for group in data.get("precedenceAny", []):
        before_keys = group.get("before")
        if not isinstance(before_keys, list) or not before_keys:
            raise ValueError(f"Empty alternative prerequisite: {group!r}.")
        after = action_index(group.get("after"))
        alternatives = [
            solver.IsLessVar(order.CumulVar(action_index(key)),
                             order.CumulVar(after))
            for key in before_keys
        ]
        solver.Add(solver.Sum(alternatives) >= 1)

    def demand_callback(from_index: int) -> int:
        node_index = manager.IndexToNode(from_index)
        if node_index in (start_node, end_node):
            return 0
        node = nodes[node_index - 1]
        if node.get("handInOnly"):
            return 0
        if node.get("kind") == "availableQuest":
            return 1
        if node.get("kind") == "turnin":
            return -1
        return 0

    demand_index = routing.RegisterUnaryTransitCallback(demand_callback)
    routing.AddDimensionWithVehicleCapacity(
        demand_index, 0, [data["questLogCapacity"]], True, "QuestLog"
    )
    quest_log = routing.GetDimensionOrDie("QuestLog")

    for node_index, node in enumerate(nodes, start=1):
        if node.get("kind") != "availableQuest" or node.get("handInOnly"):
            continue
        quest_id = node.get("questID")
        turnin = next(
            (index for index, candidate in enumerate(nodes, start=1)
             if candidate.get("questID") == quest_id
             and candidate.get("kind") == "turnin"
             and not candidate.get("handInOnly")),
            None,
        )
        if turnin is not None:
            solver.Add(
                order.CumulVar(manager.NodeToIndex(node_index))
                < order.CumulVar(manager.NodeToIndex(turnin))
            )

    parameters = pywrapcp.DefaultRoutingSearchParameters()
    parameters.first_solution_strategy = (
        routing_enums_pb2.FirstSolutionStrategy.PARALLEL_CHEAPEST_INSERTION
    )
    parameters.local_search_metaheuristic = (
        routing_enums_pb2.LocalSearchMetaheuristic.GUIDED_LOCAL_SEARCH
    )
    parameters.time_limit.FromSeconds(time_limit)
    parameters.log_search = False

    seed_order = make_feasible_seed(data)
    initial_solution = routing.ReadAssignmentFromRoutes(
        [[node_index + 1 for node_index in seed_order]], True
    )
    if initial_solution is None:
        raise ValueError("OR-Tools rejected the Python-generated feasible seed route.")
    started = time.monotonic()
    solution = routing.SolveFromAssignmentWithParameters(initial_solution, parameters)
    elapsed = time.monotonic() - started
    if solution is None:
        solution = initial_solution

    route_nodes = []
    index = routing.Start(0)
    while not routing.IsEnd(index):
        node_index = manager.IndexToNode(index)
        if node_index not in (start_node, end_node):
            route_nodes.append(node_index - 1)
        index = solution.Value(routing.NextVar(index))
    if len(route_nodes) != count or len(set(route_nodes)) != count:
        raise RuntimeError("The solver result did not visit every action exactly once.")

    positions = {nodes[node_index]["routeKey"]: position
                 for position, node_index in enumerate(route_nodes)}
    for edge in data.get("precedence", []):
        if positions[edge["before"]] >= positions[edge["after"]]:
            raise RuntimeError(f"Solver route violates prerequisite {edge!r}.")
    for group in data.get("precedenceAny", []):
        if not any(positions[key] < positions[group["after"]]
                   for key in group["before"]):
            raise RuntimeError(f"Solver route violates prerequisite {group!r}.")

    active_quests = 0
    peak_active_quests = 0
    previous_matrix_node = start_node
    travel_seconds = 0.0
    task_seconds = 0.0
    steps = []
    for node_index in route_nodes:
        node = nodes[node_index]
        matrix_node = node_index + 1
        leg = data["travelSeconds"][previous_matrix_node][matrix_node]
        travel_seconds += leg
        task_seconds += node["serviceSeconds"]
        quest_id = node.get("questID")
        if not node.get("handInOnly"):
            if node.get("kind") == "availableQuest":
                active_quests += 1
                peak_active_quests = max(peak_active_quests, active_quests)
            elif node.get("kind") == "turnin":
                active_quests -= 1
        if active_quests < 0 or active_quests > data["questLogCapacity"]:
            raise RuntimeError("Solver route violates quest-log capacity.")
        step = {
            "routeKey": node["routeKey"],
            "task": node.get("task") or node.get("questTitle") or "Quest task",
            "questTitle": node.get("questTitle"),
            "objectiveText": node.get("objectiveText"),
            "targetName": node.get("targetName"),
            "kind": node.get("kind"),
            "questID": quest_id,
            "questLevel": node.get("questLevel"),
            "points": [node["point"]],
            "point": node["point"],
            "estimatedTravelSeconds": leg,
            "estimatedTaskSeconds": node["serviceSeconds"],
            "estimatedTotalSeconds": leg + node["serviceSeconds"],
            "prerequisiteQuestIDs": node.get("prerequisiteQuestIDs", []),
        }
        steps.append(step)
        previous_matrix_node = matrix_node

    solver_status = routing.status()
    # RoutingModel's status reports search success, not an optimality certificate.
    optimal = False
    status_names = {
        0: "not_solved",
        1: "success",
        2: "partial_success_local_optimum_not_reached",
        3: "fail",
        4: "fail_timeout",
        5: "invalid",
        6: "infeasible",
    }
    return {
        "schemaVersion": 1,
        "profile": "deadmines-ortools-v1",
        "status": "done",
        "progress": (
            "OR-Tools completed; optimality proven."
            if optimal
            else "OR-Tools completed; optimality not proven."
        ),
        "startedAt": data.get("createdAt"),
        "updatedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "assumptions": {
            "startLocation": data.get("scenario", {}).get("startDescription")
            or "Resolved Deadmines entrance",
            "questLogCapacity": data["questLogCapacity"],
            "candidateActions": len(nodes),
            "travelModel": "QuestieDB/MapWise offline travel estimates with dungeon-entry cost",
            "taskLocations": "One location selected per action from the scenario start",
            "objective": "Minimize travel time; task durations are shown but not optimized",
            "limitations": data.get("limitations", []),
        },
        "best": {
            "costSeconds": travel_seconds,
            "estimatedTravelSeconds": travel_seconds,
            "estimatedTaskSeconds": task_seconds,
            "estimatedTotalSeconds": travel_seconds + task_seconds,
            "stopCount": len(steps),
            "expandedStates": None,
            "exact": optimal,
            "solverStatus": status_names.get(solver_status, str(solver_status)),
            "solverElapsedSeconds": elapsed,
            "questLogCapacity": data["questLogCapacity"],
            "peakActiveQuests": peak_active_quests,
            "routeKeys": [step["routeKey"] for step in steps],
            "steps": steps,
        },
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="QuestieDB-backed candidate task export")
    parser.add_argument("output", help="Saved route-job JSON for quest_route.html")
    parser.add_argument("--time-limit", type=int, default=30, metavar="SECONDS")
    args = parser.parse_args()
    if args.time_limit < 1:
        parser.error("--time-limit must be positive")

    result = solve(load_input(Path(args.input)), args.time_limit)
    try:
        with Path(args.output).open("w", encoding="utf-8", newline="\n") as output:
            json.dump(result, output, indent=2)
            output.write("\n")
    except OSError as error:
        fail(f"Could not write {args.output}: {error}")
    print(f"OR-Tools status: {result['best']['solverStatus']}")
    print(f"Route steps: {result['best']['stopCount']}")
    print(f"Estimated travel: {result['best']['estimatedTravelSeconds']:.1f} seconds")
    print(f"Estimated total: {result['best']['estimatedTotalSeconds']:.1f} seconds")
    print(f"Optimality proven: {result['best']['exact']}")
    print(f"Wrote web route job: {args.output}")


if __name__ == "__main__":
    main()
