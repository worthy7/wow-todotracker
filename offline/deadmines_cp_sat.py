#!/usr/bin/env python3
"""Find a CP-SAT optimum for the static Deadmines task-route export.

Usage:
    python offline\\deadmines_cp_sat.py input.json output.json
    python offline\\deadmines_cp_sat.py input.json output.json --route-keys-file baseline.json
"""

from __future__ import annotations

import argparse
import json
import math
import time
from pathlib import Path
from typing import Any

try:
    from ortools.sat.python import cp_model
except ImportError as exc:
    raise SystemExit(
        "OR-Tools is required for this optional prototype. "
        "Install it with: python -m pip install ortools"
    ) from exc

from deadmines_ortools import FORMAT, load_input


SCALE = 1_000_000


def load_route_keys(path: Path) -> list[str]:
    try:
        with path.open(encoding="utf-8") as source:
            data = json.load(source)
    except (OSError, json.JSONDecodeError) as error:
        raise ValueError(f"Could not read route keys from {path}: {error}") from error
    keys = data.get("routeKeys") if isinstance(data, dict) else None
    if (not isinstance(keys, list)
            or any(not isinstance(key, str) or not key for key in keys)
            or len(keys) != len(set(keys))):
        raise ValueError("Route-key file must contain a unique string routeKeys array.")
    return keys


def solve(
    data: dict[str, Any],
    time_limit: float,
    required_route_keys: list[str] | None = None,
) -> dict[str, Any]:
    all_nodes = data["nodes"]
    all_keys = {node["routeKey"] for node in all_nodes}
    if required_route_keys is None:
        nodes = all_nodes
        scope = "all exported candidate actions"
    else:
        requested = set(required_route_keys)
        unknown = requested - all_keys
        if unknown:
            raise ValueError(f"Unknown route keys: {', '.join(sorted(unknown))}")
        if not requested:
            raise ValueError("The required route-key set cannot be empty.")
        nodes = [node for node in all_nodes if node["routeKey"] in requested]
        scope = "the supplied fixed route-key set"

    count = len(nodes)
    start, end = 0, count + 1
    key_to_node = {
        node["routeKey"]: index + 1 for index, node in enumerate(nodes)
    }
    original_matrix_node = {
        node["routeKey"]: index + 1 for index, node in enumerate(all_nodes)
    }
    matrix_indices = [0]
    matrix_indices.extend(original_matrix_node[node["routeKey"]] for node in nodes)
    matrix_indices.append(len(all_nodes) + 1)
    travel = [
        [data["travelSeconds"][i][j] for j in matrix_indices]
        for i in matrix_indices
    ]
    integer_travel = [
        [round(value * SCALE) for value in row]
        for row in travel
    ]

    model = cp_model.CpModel()
    arcs: list[tuple[int, int, Any]] = []
    arc_vars: dict[tuple[int, int], Any] = {}
    for from_node in range(end):
        for to_node in range(1, end + 1):
            if from_node == to_node:
                continue
            arc = model.NewBoolVar(f"arc_{from_node}_{to_node}")
            arc_vars[from_node, to_node] = arc
            arcs.append((from_node, to_node, arc))
    return_to_start = model.NewBoolVar("return_to_start")
    arc_vars[end, start] = return_to_start
    arcs.append((end, start, return_to_start))
    model.AddCircuit(arcs)

    rank = [model.NewIntVar(0, count + 1, f"rank_{node}")
            for node in range(count + 2)]
    model.Add(rank[start] == 0)
    model.Add(rank[end] == count + 1)
    for (from_node, to_node), arc in arc_vars.items():
        if to_node == start:
            continue
        model.Add(rank[to_node] == rank[from_node] + 1).OnlyEnforceIf(arc)

    def require_action(key: Any) -> int:
        if key not in key_to_node:
            raise ValueError(f"Unknown action in prerequisite: {key!r}.")
        return key_to_node[key]

    for edge in data.get("precedence", []):
        before, after = edge.get("before"), edge.get("after")
        if after not in key_to_node:
            continue
        model.Add(rank[require_action(before)] < rank[key_to_node[after]])

    for group in data.get("precedenceAny", []):
        after = group.get("after")
        if after not in key_to_node:
            continue
        before_keys = [
            key for key in group.get("before", [])
            if key in key_to_node
        ]
        if not before_keys:
            raise ValueError(
                f"No prerequisite alternative remains for action {after!r}."
            )
        selected_alternatives = []
        for index, key in enumerate(before_keys):
            before_rank = rank[require_action(key)]
            after_rank = rank[key_to_node[after]]
            selected = model.NewBoolVar(f"alternative_{after}_{index}")
            model.Add(before_rank < after_rank).OnlyEnforceIf(selected)
            model.Add(before_rank > after_rank).OnlyEnforceIf(selected.Not())
            selected_alternatives.append(selected)
        model.Add(sum(selected_alternatives) >= 1)

    pickup_by_quest: dict[Any, int] = {}
    turnin_by_quest: dict[Any, int] = {}
    for index, node in enumerate(nodes, start=1):
        if node.get("handInOnly"):
            continue
        quest_id = node.get("questID")
        if node.get("kind") == "availableQuest":
            pickup_by_quest[quest_id] = index
        elif node.get("kind") == "turnin":
            turnin_by_quest[quest_id] = index
    for quest_id, pickup in pickup_by_quest.items():
        turnin = turnin_by_quest.get(quest_id)
        if turnin is not None:
            model.Add(rank[pickup] < rank[turnin])

    model.Minimize(sum(
        integer_travel[from_node][to_node] * arc
        for (from_node, to_node), arc in arc_vars.items()
        if to_node != start
    ))
    validation_error = model.Validate()
    if validation_error:
        raise ValueError(f"Invalid CP-SAT model: {validation_error}")

    solver = cp_model.CpSolver()
    solver.parameters.max_time_in_seconds = time_limit
    solver.parameters.num_search_workers = 8
    solver.parameters.random_seed = 1
    started = time.monotonic()
    status = solver.Solve(model)
    elapsed = time.monotonic() - started
    status_name = solver.StatusName(status)
    has_solution = status in (cp_model.OPTIMAL, cp_model.FEASIBLE)

    route_keys: list[str] = []
    steps: list[dict[str, Any]] = []
    route_travel = 0.0
    route_service = 0.0
    peak_active = 0
    if has_solution:
        current = start
        visited: set[int] = set()
        active_quests = 0
        while current != end:
            next_nodes = [
                to_node for (from_node, to_node), arc in arc_vars.items()
                if from_node == current and solver.Value(arc)
            ]
            if len(next_nodes) != 1:
                raise RuntimeError(
                    f"CP-SAT route has {len(next_nodes)} successors at node {current}."
                )
            following = next_nodes[0]
            if following == start or following in visited:
                raise RuntimeError("CP-SAT route contains a cycle before its end.")
            if following != end:
                visited.add(following)
                node = nodes[following - 1]
                route_keys.append(node["routeKey"])
                route_service += node["serviceSeconds"]
                if not node.get("handInOnly"):
                    if node.get("kind") == "availableQuest":
                        active_quests += 1
                    elif node.get("kind") == "turnin":
                        active_quests -= 1
                    peak_active = max(peak_active, active_quests)
            current = following
        if len(visited) != count:
            raise RuntimeError(
                f"CP-SAT route visited {len(visited)} of {count} required actions."
            )
        positions = {key: index for index, key in enumerate(route_keys)}
        for edge in data.get("precedence", []):
            before, after = edge.get("before"), edge.get("after")
            if after in positions:
                if before not in positions or positions[before] >= positions[after]:
                    raise RuntimeError(f"CP-SAT route violates prerequisite {edge!r}.")
        for group in data.get("precedenceAny", []):
            after = group.get("after")
            if after in positions and not any(
                key in positions and positions[key] < positions[after]
                for key in group.get("before", [])
            ):
                raise RuntimeError(f"CP-SAT route violates prerequisite {group!r}.")
        previous = start
        for key in route_keys:
            node_index = key_to_node[key]
            node = nodes[node_index - 1]
            leg = travel[previous][node_index]
            route_travel += leg
            point = node.get("point")
            steps.append({
                "routeKey": key,
                "task": node.get("task") or node.get("questTitle") or "Quest task",
                "questTitle": node.get("questTitle"),
                "objectiveText": node.get("objectiveText"),
                "targetName": node.get("targetName"),
                "kind": node.get("kind"),
                "questID": node.get("questID"),
                "questLevel": node.get("questLevel"),
                "points": [point] if point else [],
                "point": point,
                "estimatedTravelSeconds": leg,
                "estimatedTaskSeconds": node["serviceSeconds"],
                "estimatedTotalSeconds": leg + node["serviceSeconds"],
                "prerequisiteQuestIDs": node.get("prerequisiteQuestIDs", []),
            })
            previous = node_index
        route_travel += travel[previous][end]

    objective_value = solver.ObjectiveValue() / SCALE if has_solution else None
    lower_bound = solver.BestObjectiveBound() / SCALE
    exact = status == cp_model.OPTIMAL
    result = {
        "schemaVersion": 1,
        "profile": "deadmines-cp-sat-static-v1",
        "status": "done" if has_solution else "failed",
        "progress": (
            f"OR-Tools CP-SAT completed with {status_name}; "
            + ("optimality proven." if exact else "optimality not proven.")
            if has_solution else f"OR-Tools CP-SAT ended with {status_name}."
        ),
        "assumptions": {
            "candidateActions": count,
            "travelModel": "Frozen QuestieDB/MapWise travel matrix including dungeon-entry cost",
            "taskLocations": "One exported location selected per action",
            "objective": "Minimize frozen-matrix travel time; task durations are not optimized",
            "limitations": data.get("limitations", []),
        },
        "solver": "OR-Tools CP-SAT",
        "inputFormat": FORMAT,
        "scope": scope,
        "solverStatus": status_name,
        "exact": exact,
        "timeLimitSeconds": time_limit,
        "elapsedSeconds": elapsed,
        "actionCount": count,
        "objectiveScalePerSecond": SCALE,
        "objectiveTravelSeconds": route_travel if has_solution else None,
        "scaledObjectiveSeconds": objective_value,
        "bestBoundSeconds": lower_bound,
        "gapSeconds": (
            max(0.0, objective_value - lower_bound)
            if has_solution else None
        ),
        "estimatedTaskSeconds": route_service if has_solution else None,
        "estimatedTotalSeconds": (
            route_travel + route_service if has_solution else None
        ),
        "peakActiveQuests": peak_active if has_solution else None,
        "routeKeys": route_keys if has_solution else [],
    }
    if has_solution:
        result["best"] = {
            "costSeconds": route_travel,
            "estimatedTravelSeconds": route_travel,
            "estimatedTaskSeconds": route_service,
            "estimatedTotalSeconds": route_travel + route_service,
            "stopCount": len(steps),
            "expandedStates": solver.NumBranches(),
            "exact": exact,
            "solverStatus": status_name,
            "solverElapsedSeconds": elapsed,
            "bestBoundSeconds": lower_bound,
            "routeKeys": route_keys,
            "steps": steps,
        }
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="QuestieDB-backed candidate task export")
    parser.add_argument("output", help="JSON file for the exact-solver report")
    parser.add_argument("--time-limit", type=float, default=120, metavar="SECONDS")
    parser.add_argument(
        "--route-keys-file",
        help="solve exactly this action set, read from a JSON routeKeys array",
    )
    args = parser.parse_args()
    if not math.isfinite(args.time_limit) or args.time_limit <= 0:
        parser.error("--time-limit must be a positive finite number")

    try:
        data = load_input(Path(args.input))
        route_keys = (
            load_route_keys(Path(args.route_keys_file))
            if args.route_keys_file else None
        )
        result = solve(data, args.time_limit, route_keys)
        with Path(args.output).open("w", encoding="utf-8", newline="\n") as output:
            json.dump(result, output, indent=2)
            output.write("\n")
    except (OSError, ValueError) as error:
        raise SystemExit(str(error)) from error

    print(f"CP-SAT status: {result['solverStatus']}")
    print(f"Actions: {result['actionCount']}")
    print(f"Travel objective: {result['objectiveTravelSeconds']}")
    print(f"Best bound: {result['bestBoundSeconds']:.6f} seconds")
    print(f"Optimality proven: {result['exact']}")
    print(f"Elapsed: {result['elapsedSeconds']:.3f} seconds")
    print(f"Wrote exact-solver report: {args.output}")


if __name__ == "__main__":
    main()
