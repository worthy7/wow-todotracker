#!/usr/bin/env python3
"""Build and continuously improve an all-task, staged catalog route with OR-Tools.

Usage:
    python offline\\rolling_route_ortools.py input.json output-job.json
"""

from __future__ import annotations

import argparse
import json
import math
import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

try:
    from ortools.constraint_solver import pywrapcp, routing_enums_pb2
except ImportError as exc:
    raise SystemExit(
        "OR-Tools is required for this optional solver. "
        "Install it with: python -m pip install ortools"
    ) from exc

try:
    from .rolling_route_solver import (
        TravelNetwork,
        build_route,
        load_json,
        public_step,
        task_points,
    )
except ImportError:
    from rolling_route_solver import (
        TravelNetwork,
        build_route,
        load_json,
        public_step,
        task_points,
    )


SCALE = 1_000_000
PROFILE = "all-task-rolling-ortools-v1"


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def save_job(path: Path, job: dict[str, Any]) -> None:
    temporary = path.with_name(path.name + ".tmp")
    try:
        with temporary.open("w", encoding="utf-8", newline="\n") as output:
            json.dump(job, output, separators=(",", ":"))
            output.write("\n")
        for attempt in range(5):
            try:
                os.replace(temporary, path)
                return
            except PermissionError:
                if attempt == 4:
                    raise
                time.sleep(0.05)
    except OSError:
        temporary.unlink(missing_ok=True)
        raise


def route_precedence(route: list[dict[str, Any]]) -> set[tuple[str, str]]:
    by_quest: dict[int, list[str]] = {}
    for step in route:
        quest_id = int(step.get("questID") or 0)
        route_key = step.get("routeKey")
        if quest_id > 0 and isinstance(route_key, str):
            by_quest.setdefault(quest_id, []).append(route_key)

    steps_by_key = {step["routeKey"]: step for step in route}
    edges: set[tuple[str, str]] = set()
    for keys in by_quest.values():
        pickups = [key for key in keys if steps_by_key[key].get("kind") == "pickup"]
        objectives = [
            key for key in keys if steps_by_key[key].get("kind") == "objective"
        ]
        turnins = [key for key in keys if steps_by_key[key].get("kind") == "turnin"]
        for objective in objectives:
            edges.update((pickup, objective) for pickup in pickups)
        for turnin in turnins:
            edges.update((action, turnin) for action in (objectives or pickups))

    for step in route:
        after = step.get("routeKey")
        if not isinstance(after, str):
            continue
        for prerequisite in step.get("prerequisiteQuestIDs") or []:
            previous = by_quest.get(int(prerequisite), [])
            turnins = [
                key for key in previous
                if steps_by_key[key].get("kind") == "turnin"
            ]
            edges.update((before, after) for before in (turnins or previous))
    return {(before, after) for before, after in edges if before != after}


def validate_route(
    route: list[dict[str, Any]],
    dependencies: set[tuple[str, str]],
    capacity: int,
) -> int:
    keys = [step.get("routeKey") for step in route]
    if any(not isinstance(key, str) or not key for key in keys):
        raise RuntimeError("The route contains an action without a route key.")
    if len(set(keys)) != len(keys):
        raise RuntimeError("The route contains duplicate action keys.")
    positions = {key: index for index, key in enumerate(keys)}
    for before, after in dependencies:
        if positions[before] >= positions[after]:
            raise RuntimeError("The route violates an action prerequisite.")

    active: set[int] = set()
    peak = 0
    last_level: int | None = None
    for step in route:
        level = int(step["rollingLevel"])
        if last_level is not None and level < last_level:
            raise RuntimeError("The route violates its staged level order.")
        last_level = level
        quest_id = int(step.get("questID") or 0)
        if step.get("kind") == "pickup" and quest_id > 0:
            active.add(quest_id)
            peak = max(peak, len(active))
        elif step.get("kind") == "turnin":
            active.discard(quest_id)
        if len(active) > capacity:
            raise RuntimeError("The route exceeds quest-log capacity.")
    return peak


def route_ranges(route: list[dict[str, Any]], segment_size: int):
    start = 0
    while start < len(route):
        level = route[start]["rollingLevel"]
        stage_end = start + 1
        while stage_end < len(route) and route[stage_end]["rollingLevel"] == level:
            stage_end += 1
        end = start
        while end < stage_end:
            next_end = min(end + segment_size, stage_end)
            yield end, next_end
            end = next_end
        start = stage_end


def _extract_order(
    routing: Any, manager: Any, assignment: Any, count: int,
) -> list[int]:
    order = []
    index = routing.Start(0)
    while not routing.IsEnd(index):
        next_index = assignment.Value(routing.NextVar(index))
        if routing.IsEnd(next_index):
            break
        node = manager.IndexToNode(next_index)
        if 1 <= node <= count:
            order.append(node - 1)
        index = next_index
    return order


def optimize_segment(
    route: list[dict[str, Any]],
    network: TravelNetwork,
    origin: dict[str, Any],
    capacity: int,
    start: int,
    end: int,
    dependencies: set[tuple[str, str]],
    time_limit: int,
) -> dict[str, Any]:
    count = end - start
    if count < 2:
        return {"improved": False, "stopCount": count, "solutions": 0}
    if time_limit < 1:
        raise ValueError("The segment search limit must be positive.")

    steps = route[start:end]
    lookahead = route[end]["point"] if end < len(route) else None
    points = [origin] + [step["point"] for step in steps]
    costs = [
        [round(network.distance(left, right) * SCALE) for right in points]
        for left in points
    ]
    tail_costs = [
        round(network.distance(step["point"], lookahead) * SCALE)
        if lookahead is not None else 0
        for step in steps
    ]

    start_node, end_node = 0, count + 1
    manager = pywrapcp.RoutingIndexManager(
        count + 2, 1, [start_node], [end_node]
    )
    routing = pywrapcp.RoutingModel(manager)

    def cost_callback(from_index: int, to_index: int) -> int:
        from_node = manager.IndexToNode(from_index)
        to_node = manager.IndexToNode(to_index)
        if to_node == end_node:
            return tail_costs[from_node - 1] if from_node > 0 else 0
        return costs[from_node][to_node]

    cost_index = routing.RegisterTransitCallback(cost_callback)
    routing.SetArcCostEvaluatorOfAllVehicles(cost_index)

    def order_callback(_from_index: int, to_index: int) -> int:
        return int(manager.IndexToNode(to_index) != end_node)

    order_index = routing.RegisterTransitCallback(order_callback)
    routing.AddDimension(order_index, 0, count + 1, True, "Order")
    order_dimension = routing.GetDimensionOrDie("Order")
    solver = routing.solver()

    local_index = {
        route[index]["routeKey"]: index - start for index in range(start, end)
    }
    for before, after in dependencies:
        if before in local_index and after in local_index:
            before_index = manager.NodeToIndex(local_index[before] + 1)
            after_index = manager.NodeToIndex(local_index[after] + 1)
            solver.Add(
                order_dimension.CumulVar(before_index)
                < order_dimension.CumulVar(after_index)
            )

    active_before: set[int] = set()
    for step in route[:start]:
        quest_id = int(step.get("questID") or 0)
        if step.get("kind") == "pickup" and quest_id > 0:
            active_before.add(quest_id)
        elif step.get("kind") == "turnin":
            active_before.discard(quest_id)
    if len(active_before) > capacity:
        raise RuntimeError("The seed route exceeds quest-log capacity before a segment.")
    tracked_quests = {
        int(step.get("questID") or 0)
        for step in route
        if step.get("kind") == "pickup" and int(step.get("questID") or 0) > 0
    }

    def demand_callback(from_index: int) -> int:
        node = manager.IndexToNode(from_index)
        if node in (start_node, end_node):
            return 0
        step = steps[node - 1]
        quest_id = int(step.get("questID") or 0)
        if quest_id <= 0:
            return 0
        if step.get("kind") == "pickup":
            return 1
        if step.get("kind") == "turnin" and quest_id in tracked_quests:
            return -1
        return 0

    demand_index = routing.RegisterUnaryTransitCallback(demand_callback)
    routing.AddDimensionWithVehicleCapacity(
        demand_index, 0, [capacity], False, "QuestLog"
    )
    routing.GetDimensionOrDie("QuestLog").CumulVar(routing.Start(0)).SetValue(
        len(active_before)
    )

    def order_cost(order: list[int]) -> int:
        if not order:
            return 0
        total = costs[0][order[0] + 1]
        total += sum(
            costs[left + 1][right + 1]
            for left, right in zip(order, order[1:])
        )
        return total + tail_costs[order[-1]]

    initial_order = list(range(count))
    initial_cost = order_cost(initial_order)

    initial_solution = routing.ReadAssignmentFromRoutes(
        [[node + 1 for node in initial_order]], True
    )
    if initial_solution is None:
        raise RuntimeError(
            f"OR-Tools rejected the feasible seed segment at route index {start}."
        )

    best_order = initial_order
    best_cost = initial_cost
    parameters = pywrapcp.DefaultRoutingSearchParameters()
    parameters.first_solution_strategy = (
        routing_enums_pb2.FirstSolutionStrategy.PARALLEL_CHEAPEST_INSERTION
    )
    parameters.local_search_metaheuristic = (
        routing_enums_pb2.LocalSearchMetaheuristic.GUIDED_LOCAL_SEARCH
    )
    parameters.time_limit.FromSeconds(time_limit)
    parameters.log_search = False

    solution = routing.SolveFromAssignmentWithParameters(
        initial_solution, parameters
    )
    if solution is not None:
        candidate = _extract_order(routing, manager, solution, count)
        if len(candidate) == count:
            candidate_cost = order_cost(candidate)
            if candidate_cost < best_cost:
                best_order, best_cost = candidate, candidate_cost

    improved = best_cost < initial_cost
    if improved:
        route[start:end] = [steps[index] for index in best_order]
        previous = origin
        for index in range(start, min(end + 1, len(route))):
            step = route[index]
            leg = network.distance(previous, step["point"])
            step["estimatedTravelSeconds"] = leg
            step["estimatedTotalSeconds"] = leg + step["estimatedTaskSeconds"]
            previous = step["point"]

    result = {
        "improved": improved,
        "travelSecondsBefore": initial_cost / SCALE,
        "travelSecondsAfter": best_cost / SCALE,
        "stopCount": count,
        "solutions": int(solution is not None),
        "solverStatus": routing.status(),
    }
    del solution, initial_solution, solver, routing, manager
    return result


def make_job(
    route: list[dict[str, Any]],
    data: dict[str, Any],
    origin: dict[str, Any] | None,
    planned_action_count: int,
    window_levels: int,
    started_at: str,
    status: str,
    progress: str,
    route_complete: bool,
    peak_active_quests: int,
    cycle: int,
    segment: int,
    solver_elapsed: float,
) -> dict[str, Any]:
    steps = [public_step(step) for step in route]
    travel = sum(float(step.get("estimatedTravelSeconds") or 0) for step in steps)
    activity = sum(float(step.get("estimatedTaskSeconds") or 0) for step in steps)
    return {
        "schemaVersion": 1,
        "profile": PROFILE,
        "status": status,
        "progress": progress,
        "startedAt": started_at,
        "updatedAt": utc_now(),
        "progressDetails": {
            "routeComplete": route_complete,
            "completedActionCount": len(steps),
            "plannedActionCount": planned_action_count,
            "windowLevels": window_levels,
            "cycle": cycle,
            "segment": segment,
            "stopFile": None,
        },
        "assumptions": {
            "startLocation": "Elwynn Forest (42,66)",
            "questLogCapacity": int(data.get("questLogCapacity", 40)),
            "source": "Character-independent Questie/MapWise catalog export",
            "taskLocations": "One seed-selected location per logical action",
            "levelStaging": (
                f"{window_levels} quest-level bands; actions are optimized "
                "only within their assigned stage"
            ),
            "objective": "Minimize travel time; activity estimates are not part of the objective",
            "limitations": [
                "Catalog route is not reconciled against a live character snapshot.",
                "The route is a feasible incumbent; optimality is not proven.",
            ],
        },
        "best": {
            "costSeconds": travel,
            "estimatedTravelSeconds": travel,
            "estimatedTaskSeconds": activity,
            "estimatedTotalSeconds": travel + activity,
            "stopCount": len(steps),
            "expandedStates": None,
            "exact": False,
            "solverStatus": status,
            "solverElapsedSeconds": solver_elapsed,
            "questLogCapacity": int(data.get("questLogCapacity", 40)),
            "peakActiveQuests": peak_active_quests,
            "routeComplete": route_complete,
            "routeKeys": [step["routeKey"] for step in steps],
            "steps": steps,
            "origin": origin,
        },
    }


def catalog_route_keys(data: dict[str, Any]) -> set[str]:
    maps = data.get("maps")
    tasks = data.get("tasks")
    if not isinstance(maps, list) or not isinstance(tasks, list):
        raise ValueError("Catalog export must contain maps and tasks arrays.")
    maps_by_id = {
        str(item.get("id")): item for item in maps if isinstance(item, dict)
    }
    keys: set[str] = set()
    for row_index, task in enumerate(tasks):
        if not isinstance(task, dict) or not task_points(task, maps_by_id):
            continue
        quest_id = int(task.get("questID") or 0)
        kind = str(task.get("actionKind") or task.get("kind") or "task")
        action_key = str(task.get("actionKey") or "")
        if kind in {"pickup", "turnin"}:
            action_key = kind
        elif not action_key:
            action_key = f"source-row:{row_index}"
        keys.add(f"catalog:{kind}:{quest_id}:{action_key}")
    return keys


def load_resume_route(
    data: dict[str, Any], output_path: Path, window_levels: int,
) -> tuple[list[dict[str, Any]], dict[str, Any], int, int, str, float]:
    job = load_json(output_path)
    if job.get("profile") != PROFILE:
        raise ValueError(f"{output_path} is not an all-task rolling route job.")
    details = job.get("progressDetails")
    best = job.get("best")
    if not isinstance(details, dict) or not isinstance(best, dict):
        raise ValueError(f"{output_path} does not contain resumable route metadata.")
    if details.get("windowLevels") != window_levels:
        raise ValueError(
            "The saved route uses a different level window; choose its original "
            "--window-levels value or a new output path."
        )
    route = best.get("steps")
    origin = best.get("origin")
    expected_keys = catalog_route_keys(data)
    if (
        not best.get("routeComplete")
        or not details.get("routeComplete")
        or not isinstance(route, list)
        or not all(isinstance(step, dict) for step in route)
        or not isinstance(origin, dict)
    ):
        raise ValueError("Resume requires a saved complete route and its origin.")
    route_keys = [step.get("routeKey") for step in route]
    if (
        not expected_keys
        or len(route) != len(expected_keys)
        or any(not isinstance(key, str) or not key for key in route_keys)
        or len(set(route_keys)) != len(route_keys)
        or set(route_keys) != expected_keys
    ):
        raise ValueError(
            "The saved route's action keys do not match the current catalog export."
        )
    try:
        cycle = int(details.get("cycle") or 0)
        elapsed = float(best.get("solverElapsedSeconds") or 0)
    except (TypeError, ValueError) as error:
        raise ValueError("The saved route has invalid cycle or elapsed-time metadata.") from error
    if cycle < 0 or elapsed < 0 or not math.isfinite(elapsed):
        raise ValueError("The saved route has invalid cycle or elapsed-time metadata.")
    started_at = job.get("startedAt")
    if not isinstance(started_at, str) or not started_at:
        started_at = utc_now()
    return route, origin, len(expected_keys), cycle, started_at, elapsed


def solve(
    input_path: Path,
    output_path: Path,
    stop_path: Path,
    segment_size: int,
    segment_seconds: int,
    window_levels: int,
    progress_interval: int,
    max_cycles: int,
    resume: bool = False,
) -> dict[str, Any]:
    data = load_json(input_path)
    if not isinstance(data.get("tasks"), list) or not data["tasks"]:
        raise ValueError("Input export must contain a nonempty tasks array.")
    if segment_size < 2 or segment_seconds < 1 or max_cycles < 0:
        raise ValueError("Segment size/time must be positive and cycle count nonnegative.")
    if stop_path.exists():
        raise ValueError(
            f"Stop file already exists: {stop_path}; remove it before starting a run."
        )
    if resume and not output_path.is_file():
        raise ValueError(f"Cannot resume because the saved job does not exist: {output_path}")
    if not resume and output_path.exists():
        raise ValueError(
            f"Output job already exists: {output_path}; pass --resume to continue "
            "it or choose a new output path."
        )

    started_at = utc_now()
    started = time.monotonic()
    network = TravelNetwork(data)
    latest_job: dict[str, Any] | None = None

    def publish(
        route: list[dict[str, Any]],
        progress: str,
        status: str = "running",
        route_complete: bool = False,
        peak_active_quests: int = 0,
        cycle: int = 0,
        segment: int = 0,
        origin: dict[str, Any] | None = None,
        planned_action_count: int | None = None,
    ) -> None:
        nonlocal latest_job
        latest_job = make_job(
            route, data, origin,
            planned_action_count if planned_action_count is not None
            else len(data.get("tasks") or []),
            window_levels,
            started_at, status, progress, route_complete,
            peak_active_quests, cycle, segment, time.monotonic() - started,
        )
        latest_job["progressDetails"]["stopFile"] = str(stop_path)
        save_job(output_path, latest_job)

    def report_seed_progress(
        route: list[dict[str, Any]], details: dict[str, Any],
    ) -> None:
        publish(
            route,
            f"Building staged seed: {details['completedActionCount']}/"
            f"{details['plannedActionCount']} actions",
            peak_active_quests=int(details["peakActiveQuests"]),
            planned_action_count=int(details["plannedActionCount"]),
        )
        print(latest_job["progress"], flush=True)

    try:
        if resume:
            route, origin, planned_action_count, cycle, started_at, elapsed = (
                load_resume_route(data, output_path, window_levels)
            )
            started = time.monotonic() - elapsed
            dependencies = route_precedence(route)
            peak = validate_route(
                route,
                dependencies,
                int(data.get("questLogCapacity", 40)),
            )
            publish(
                route,
                f"Resuming from saved complete incumbent at cycle {cycle}; "
                "restarting segment search.",
                route_complete=True,
                peak_active_quests=peak,
                cycle=cycle,
                origin=origin,
                planned_action_count=planned_action_count,
            )
            print(latest_job["progress"], flush=True)
        else:
            chunk_size = max(segment_size, 100)
            chunk_index = max(0, (len(data["tasks"]) - 1) // chunk_size)
            route, _, stats = build_route(
                data,
                chunk_index=chunk_index,
                chunk_size=chunk_size,
                window_levels=window_levels,
                progress_callback=report_seed_progress,
                progress_interval=progress_interval,
                optimize_seed=False,
                allow_partial=True,
                network=network,
            )
            origin = stats["origin"]
            planned_action_count = int(stats["plannedActionCount"])
            if not stats["routeComplete"]:
                publish(
                    route,
                    f"Seed route blocked after {len(route)}/{planned_action_count} "
                    f"actions ({stats['stopReason']}).",
                    status="partial",
                    peak_active_quests=int(stats["peakActiveQuests"]),
                    origin=origin,
                    planned_action_count=planned_action_count,
                )
                return latest_job

            dependencies = route_precedence(route)
            peak = validate_route(
                route, dependencies, int(data.get("questLogCapacity", 40))
            )
            cycle = 0
            publish(
                route,
                f"Complete feasible seed: {len(route)} actions; "
                "starting RoutingModel search.",
                route_complete=True,
                peak_active_quests=peak,
                origin=origin,
                planned_action_count=planned_action_count,
            )
            print(latest_job["progress"], flush=True)

        ranges = list(route_ranges(route, segment_size))
        completed_cycles = 0
        while max_cycles == 0 or completed_cycles < max_cycles:
            cycle += 1
            completed_cycles += 1
            improved_in_cycle = False
            for segment_number, (start, end) in enumerate(ranges, start=1):
                if stop_path.exists():
                    progress = f"Stopped by signal after cycle {cycle}, segment {segment_number}."
                    publish(
                        route, progress, status="stopped", route_complete=True,
                        peak_active_quests=peak, cycle=cycle,
                        segment=segment_number,
                        origin=origin,
                        planned_action_count=planned_action_count,
                    )
                    print(progress, flush=True)
                    return latest_job

                origin_point = origin if start == 0 else route[start - 1]["point"]
                result = optimize_segment(
                    route, network, origin_point,
                    int(data.get("questLogCapacity", 40)),
                    start, end, dependencies, segment_seconds,
                )
                if result["improved"]:
                    peak = validate_route(
                        route, dependencies, int(data.get("questLogCapacity", 40))
                    )
                    improved_in_cycle = True
                    progress = (
                        f"Improved cycle {cycle}, segment {segment_number}/"
                        f"{len(ranges)}: {result['travelSecondsBefore']:.1f} -> "
                        f"{result['travelSecondsAfter']:.1f} seconds."
                    )
                    publish(
                        route, progress, route_complete=True,
                        peak_active_quests=peak, cycle=cycle,
                        segment=segment_number,
                        origin=origin,
                        planned_action_count=planned_action_count,
                    )
                    print(progress, flush=True)
                elif segment_number % 10 == 0:
                    publish(
                        route,
                        f"Searching cycle {cycle}: completed segment "
                        f"{segment_number}/{len(ranges)}; no better route yet.",
                        route_complete=True, peak_active_quests=peak,
                        cycle=cycle, segment=segment_number,
                        origin=origin,
                        planned_action_count=planned_action_count,
                    )
                if segment_number % 10 == 0:
                    print(
                        f"Cycle {cycle}: completed {segment_number}/{len(ranges)} "
                        f"segments; strict improvements: "
                        f"{'yes' if improved_in_cycle else 'none yet'}.",
                        flush=True,
                    )

            if max_cycles and completed_cycles >= max_cycles:
                progress = (
                    f"Completed {completed_cycles} full optimization cycle(s) "
                    f"through cycle {cycle}; "
                    "optimality is not proven."
                )
                publish(
                    route, progress, status="done", route_complete=True,
                    peak_active_quests=peak, cycle=cycle,
                    segment=len(ranges),
                    origin=origin,
                    planned_action_count=planned_action_count,
                )
                print(progress, flush=True)
                return latest_job
            if not improved_in_cycle:
                print(
                    f"Cycle {cycle} found no improvements; continuing the search.",
                    flush=True,
                )
    except KeyboardInterrupt:
        if latest_job is not None:
            latest_job["status"] = "stopped"
            latest_job["progress"] = "Stopped by keyboard interrupt; best route retained."
            latest_job["updatedAt"] = utc_now()
            save_job(output_path, latest_job)
            print(latest_job["progress"], flush=True)
        return latest_job or {}

    return latest_job or {}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="Character-independent catalog export JSON")
    parser.add_argument("output", help="Saved route-job JSON for quest_route.html")
    parser.add_argument(
        "--stop-file",
        help="Create this file to stop after the current segment "
             "(default: output path plus .stop)",
    )
    parser.add_argument("--segment-size", type=int, default=100)
    parser.add_argument("--segment-seconds", type=int, default=2)
    parser.add_argument("--window-levels", type=int, default=5)
    parser.add_argument("--progress-interval", type=int, default=250)
    parser.add_argument(
        "--cycles", type=int, default=0,
        help="Full segment passes; zero keeps searching until signaled.",
    )
    parser.add_argument(
        "--resume", action="store_true",
        help="Continue from the complete saved incumbent instead of rebuilding it.",
    )
    args = parser.parse_args()
    if args.window_levels < 1 or args.window_levels > 10:
        parser.error("--window-levels must be from 1 to 10")
    if args.progress_interval < 1:
        parser.error("--progress-interval must be positive")

    output_path = Path(args.output)
    stop_path = Path(args.stop_file) if args.stop_file else Path(args.output + ".stop")
    try:
        job = solve(
            Path(args.input), output_path, stop_path, args.segment_size,
            args.segment_seconds, args.window_levels,
            args.progress_interval, args.cycles, args.resume,
        )
    except (OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"Route solver failed: {error}\n")
    if job.get("status") == "partial":
        parser.exit(2, f"{job.get('progress')}\n")
    best = job.get("best") or {}
    print(f"Route status: {job.get('status')}")
    print(f"Route steps: {best.get('stopCount', 0)}")
    print(f"Estimated travel: {best.get('estimatedTravelSeconds', 0):.1f} seconds")
    print(f"Wrote route job: {output_path}")


if __name__ == "__main__":
    main()
