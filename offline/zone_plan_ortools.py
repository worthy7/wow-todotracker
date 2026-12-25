#!/usr/bin/env python3
"""Build independent, character-free OR-Tools task orders for each zone.

Usage:
    python offline\\zone_plan_ortools.py catalog.json game\\ZonePlanProfiles.lua
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
import math
import os
import re
import signal
import sys
import threading
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable
from uuid import uuid4

try:
    from .zone_plan_solvers import (
        SCALE,
        OptimizationResult,
        build_cost_matrix,
        optimize_branch_and_bound,
        optimize_cp_sat,
        optimize_routing_model,
        order_satisfies_prerequisites,
        route_cost as route_cost_for_matrix,
    )
except ImportError:
    from zone_plan_solvers import (
        SCALE,
        OptimizationResult,
        build_cost_matrix,
        optimize_branch_and_bound,
        optimize_cp_sat,
        optimize_routing_model,
        order_satisfies_prerequisites,
        route_cost as route_cost_for_matrix,
    )

try:
    from .rolling_route_solver import TravelNetwork, load_json, point_from_catalog
except ImportError:
    from rolling_route_solver import TravelNetwork, load_json, point_from_catalog


PROFILE = "independent-zone-plan-open-path-v5"
SOLVER_NAMES = {
    "cp-sat": "OR-Tools CP-SAT",
    "bnb": "Branch-and-bound",
    "routing": "OR-Tools RoutingModel",
}
SOLVER_CHOICES = (*SOLVER_NAMES, "race")
DEFAULT_ROUTING_SECONDS = 300.0


def normalize_name(value: str) -> str:
    return re.sub(r"\s+", " ", value.strip()).casefold()


def action_identity(task: dict[str, Any]) -> tuple[str, list[str]] | None:
    quest_id = int(task.get("questID") or 0)
    if quest_id <= 0:
        return None
    kind = str(task.get("actionKind") or task.get("kind") or "")
    if kind == "pickup":
        return f"quest-accept:{quest_id}", []
    if kind == "turnin":
        return f"quest-turnin:{quest_id}", []
    if kind != "objective":
        return None

    identity = task.get("routeIdentity")
    if not isinstance(identity, str) or not identity:
        action_key = task.get("actionKey")
        if isinstance(action_key, str) and action_key.startswith("objective:"):
            identity = action_key
        else:
            return None
    key = f"quest-objective:{quest_id}:{identity}"
    aliases = []
    objective_index = int(task.get("objectiveIndex") or 0)
    if objective_index > 0:
        aliases.append(
            f"quest-objective:{quest_id}:objective:{objective_index}"
        )
    return key, aliases


def point_key(point: dict[str, Any]) -> tuple[Any, ...]:
    return (
        point["c"], point["x"], point["y"], str(point.get("mapID")),
        point.get("mapX"), point.get("mapY"),
    )


def _add_action(
    bucket: dict[str, Any],
    task: dict[str, Any],
    raw_point: list[Any],
    point: dict[str, Any],
    identity: str,
    aliases: list[str],
) -> None:
    actions = bucket["actions"]
    action = actions.get(identity)
    if action is None:
        action = {
            "identity": identity,
            "questID": int(task["questID"]),
            "kind": str(task.get("actionKind") or task.get("kind") or ""),
            "title": task.get("title"),
            "actionOrder": len(actions),
            "aliases": set(),
            "points": [],
            "pointKeys": set(),
        }
        actions[identity] = action
    action["aliases"].update(aliases)
    key = point_key(point)
    if key not in action["pointKeys"]:
        action["pointKeys"].add(key)
        action["points"].append((point, raw_point))


def collect_zone_actions(
    data: dict[str, Any],
) -> tuple[dict[str, Any], dict[str, Any], dict[str, dict[str, Any]]]:
    maps = data.get("maps")
    tasks = data.get("tasks")
    if not isinstance(maps, list) or not isinstance(tasks, list):
        raise ValueError("Catalog export must contain maps and tasks arrays.")
    maps_by_id = {
        str(row.get("id")): row for row in maps if isinstance(row, dict)
    }
    by_map_id: dict[str, dict[str, Any]] = {}
    by_dungeon_name: dict[str, dict[str, Any]] = {}
    for map_row in maps:
        if not isinstance(map_row, dict):
            continue
        for boundary in map_row.get("boundaries") or []:
            if not isinstance(boundary, dict) or boundary.get("mapID") is None:
                continue
            map_id = str(boundary["mapID"])
            by_map_id.setdefault(map_id, {
                "name": boundary.get("name") or f"Map {map_id}",
                "actions": {},
            })
    for map_id, name in (data.get("zoneNames") or {}).items():
        bucket = by_map_id.setdefault(str(map_id), {
            "name": str(name),
            "actions": {},
        })
        if isinstance(name, str) and name.strip():
            bucket["name"] = name

    for task in tasks:
        if not isinstance(task, dict):
            continue
        identity_result = action_identity(task)
        if identity_result is None:
            continue
        identity, aliases = identity_result
        for raw in task.get("points", []):
            point = point_from_catalog(raw, maps_by_id)
            if point is None:
                continue
            dungeon_id = raw[8] if len(raw) >= 9 else None
            dungeon_name = raw[9] if len(raw) >= 10 else None
            if dungeon_id and isinstance(dungeon_name, str) and dungeon_name.strip():
                name_key = normalize_name(dungeon_name)
                bucket = by_dungeon_name.setdefault(name_key, {
                    "name": dungeon_name.strip(),
                    "dungeonIDs": set(),
                    "actions": {},
                })
                bucket["dungeonIDs"].add(str(dungeon_id))
            else:
                map_id = str(point.get("mapID") or "")
                if not map_id:
                    continue
                bucket = by_map_id.setdefault(map_id, {
                    "name": (data.get("zoneNames") or {}).get(map_id)
                    or f"Map {map_id}",
                    "actions": {},
                })
            _add_action(bucket, task, raw, point, identity, aliases)
    return by_map_id, by_dungeon_name, maps_by_id


def local_walk_seconds(
    network: TravelNetwork,
    left: dict[str, Any],
    right: dict[str, Any],
) -> float:
    value = network.walking_seconds(left, right)
    if value is not None and math.isfinite(value) and value >= 0:
        return value
    return math.hypot(left["x"] - right["x"], left["y"] - right["y"]) / 7.0


def same_quest_dependencies(
    actions: list[dict[str, Any]],
) -> set[tuple[int, int]]:
    pickups: dict[int, list[int]] = {}
    objectives: dict[int, list[int]] = {}
    turnins: dict[int, list[int]] = {}
    for index, action in enumerate(actions):
        target = (
            pickups if action["kind"] == "pickup"
            else turnins if action["kind"] == "turnin"
            else objectives if action["kind"] == "objective"
            else None
        )
        if target is not None:
            target.setdefault(action["questID"], []).append(index)
    edges: set[tuple[int, int]] = set()
    for quest_id, objective_indices in objectives.items():
        for pickup in pickups.get(quest_id, []):
            edges.update((pickup, objective) for objective in objective_indices)
    for quest_id, turnin_indices in turnins.items():
        prior_actions = objectives.get(quest_id) or pickups.get(quest_id, [])
        for turnin in turnin_indices:
            edges.update((action, turnin) for action in prior_actions)
    return edges


def quest_prerequisite_groups(
    actions: list[dict[str, Any]],
    quest_prerequisites: dict[str, Any],
) -> list[tuple[tuple[tuple[int, ...], ...], int]]:
    pickups: dict[int, list[int]] = {}
    turnins: dict[int, list[int]] = {}
    quest_actions: dict[int, list[int]] = {}
    for index, action in enumerate(actions):
        quest_actions.setdefault(action["questID"], []).append(index)
        target = pickups if action["kind"] == "pickup" else (
            turnins if action["kind"] == "turnin" else None
        )
        if target is not None:
            target.setdefault(action["questID"], []).append(index)

    def metadata_for(quest_id: int) -> dict[str, Any]:
        value = quest_prerequisites.get(str(quest_id))
        if value is None:
            value = quest_prerequisites.get(quest_id)
        return value if isinstance(value, dict) else {}

    def quest_ids(values: Any) -> list[int]:
        if not isinstance(values, list):
            return []
        result = set()
        for value in values:
            try:
                quest_id = abs(int(value))
            except (TypeError, ValueError):
                continue
            if quest_id > 0:
                result.add(quest_id)
        return sorted(result)

    groups: list[tuple[tuple[tuple[int, ...], ...], int]] = []
    seen_groups: set[tuple[tuple[tuple[int, ...], ...], int]] = set()

    def add_requirement(candidates: list[int], after_indices: list[int]) -> None:
        if not candidates or any(
            quest_id not in quest_actions for quest_id in candidates
        ):
            return
        alternatives = tuple(sorted({
            tuple(turnins.get(quest_id) or quest_actions[quest_id])
            for quest_id in candidates
        }))
        if not alternatives:
            return
        for after in after_indices:
            group = (alternatives, after)
            if group not in seen_groups:
                seen_groups.add(group)
                groups.append(group)

    for quest_id, after_indices in pickups.items():
        metadata = metadata_for(quest_id)
        single = quest_ids(metadata.get("preQuestSingle"))
        if single:
            add_requirement(single, after_indices)
        else:
            raw_groups = metadata.get("preQuestGroups")
            if isinstance(raw_groups, list):
                for raw_group in raw_groups:
                    add_requirement(quest_ids(raw_group), after_indices)
        add_requirement(
            quest_ids(metadata.get("chainPredecessors")),
            after_indices,
        )
    return groups


def seed_order(
    actions: list[dict[str, Any]],
    origin: dict[str, Any],
    distance,
    prerequisite_groups: list[
        tuple[tuple[tuple[int, ...], ...], int]
    ] | None = None,
) -> tuple[list[int], set[tuple[int, int]]]:
    dependencies = same_quest_dependencies(actions)
    dependents: dict[int, list[int]] = {}
    dependency_count = [0] * len(actions)
    alternatives_by_action: dict[int, list[tuple[set[int], ...]]] = {}
    for before, after in dependencies:
        dependents.setdefault(before, []).append(after)
        dependency_count[after] += 1
    for alternatives, after in prerequisite_groups or []:
        if not alternatives:
            raise ValueError("A zone quest prerequisite has no local alternatives.")
        if any(not choice for choice in alternatives):
            raise ValueError("A zone quest prerequisite has an empty alternative.")
        alternatives_by_action.setdefault(after, []).append(
            tuple(set(choice) for choice in alternatives)
        )

    remaining = set(range(len(actions)))
    completed: set[int] = set()
    order: list[int] = []
    current = origin
    while remaining:
        ready = [
            index for index in remaining
            if dependency_count[index] == 0
            and all(
                any(choice.issubset(completed) for choice in alternatives)
                for alternatives in alternatives_by_action.get(index, [])
            )
        ]
        if not ready:
            raise ValueError("Zone action prerequisites contain a cycle.")
        selected = min(
            ready,
            key=lambda index: (
                distance(current, actions[index]["point"]),
                actions[index]["actionOrder"],
            ),
        )
        order.append(selected)
        remaining.remove(selected)
        completed.add(selected)
        current = actions[selected]["point"]
        for dependent in dependents.get(selected, []):
            dependency_count[dependent] -= 1
    return order, dependencies


def route_cost(
    order: list[int],
    actions: list[dict[str, Any]],
    distance,
) -> float:
    return route_cost_for_matrix(order, build_cost_matrix(actions, distance))


class SearchController:
    def __init__(self) -> None:
        self._stop = threading.Event()
        self._lock = threading.Lock()
        self._solvers: set[Any] = set()

    @property
    def stop_requested(self) -> bool:
        return self._stop.is_set()

    def register(self, solver: Any) -> None:
        with self._lock:
            self._solvers.add(solver)
        if self.stop_requested:
            self._stop_solver(solver)

    def unregister(self, solver: Any) -> None:
        with self._lock:
            self._solvers.discard(solver)

    def stop(self) -> None:
        self._stop.set()
        with self._lock:
            solvers = list(self._solvers)
        for solver in solvers:
            self._stop_solver(solver)

    @staticmethod
    def _stop_solver(solver: Any) -> None:
        stop = getattr(solver, "StopSearch", None)
        if not callable(stop):
            stop = getattr(solver, "FinishCurrentSearch", None)
        if callable(stop):
            stop()


def optimize_order(
    actions: list[dict[str, Any]],
    reference_point: dict[str, Any],
    distance,
    seconds: float | None,
    prerequisite_groups: list[
        tuple[tuple[tuple[int, ...], ...], int]
    ] | None = None,
    initial_order: list[int] | None = None,
    on_improvement: Callable[
        [list[int], float, float | None, float, int], None
    ] | None = None,
    search_controller: SearchController | None = None,
) -> OptimizationResult:
    initial, dependencies = seed_order(
        actions, reference_point, distance, prerequisite_groups
    )
    if initial_order is not None:
        if not order_satisfies_prerequisites(
            initial_order, len(actions), dependencies,
            prerequisite_groups or [],
        ):
            raise ValueError("The supplied zone-plan incumbent is not feasible.")
        initial = list(initial_order)
    return optimize_cp_sat(
        build_cost_matrix(actions, distance),
        dependencies,
        prerequisite_groups or [],
        initial,
        seconds,
        on_improvement,
        search_controller,
    )


def profile_from_order(
    bucket: dict[str, Any],
    actions: list[dict[str, Any]],
    order: list[int],
    initial_cost: float,
    route_seconds: float,
    fingerprint: str,
    solver_status: str,
    exact: bool,
    best_bound: float | None = None,
    elapsed_seconds: float = 0.0,
    improvements: int = 0,
    solver_name: str = SOLVER_NAMES["cp-sat"],
    solver_runs: dict[str, Any] | None = None,
) -> dict[str, Any]:
    rank_by_action: dict[str, int] = {}
    alias_ranks: dict[str, set[int]] = {}
    for rank, action_index in enumerate(order, start=1):
        action = actions[action_index]
        rank_by_action[action["identity"]] = rank
        for alias in action["aliases"]:
            alias_ranks.setdefault(alias, set()).add(rank)
    for alias, ranks in alias_ranks.items():
        if len(ranks) == 1 and alias not in rank_by_action:
            rank_by_action[alias] = next(iter(ranks))
    quest_titles = {
        str(action["questID"]): action["title"]
        for action in actions
        if isinstance(action.get("title"), str)
    }
    result: dict[str, Any] = {
        "name": bucket["name"],
        "actions": rank_by_action,
        "questTitles": quest_titles,
        "planSteps": [
            [
                actions[action_index]["identity"],
                actions[action_index]["kind"],
                actions[action_index]["questID"],
                actions[action_index]["point"]["c"],
                actions[action_index]["point"]["x"],
                actions[action_index]["point"]["y"],
            ]
            for action_index in order
        ],
        "actionCount": len(actions),
        "estimatedWalkingSeconds": round(route_seconds, 1),
        "seedWalkingSeconds": round(initial_cost, 1),
        "solver": solver_name,
        "solverStatus": solver_status,
        "optimalityProven": exact,
        "inputFingerprint": fingerprint,
        "solverSearchSeconds": round(elapsed_seconds, 3),
        "improvements": improvements,
    }
    if best_bound is not None:
        result["bestBoundSeconds"] = round(best_bound, 6)
    if solver_runs is not None:
        result["solverRuns"] = solver_runs
    if "dungeonIDs" in bucket:
        result["dungeonIDs"] = sorted(bucket["dungeonIDs"])
    return result


def previous_route(
    actions: list[dict[str, Any]],
    profile: dict[str, Any] | None,
) -> tuple[list[int], dict[int, dict[str, Any]]] | None:
    if not isinstance(profile, dict):
        return None
    steps = profile.get("planSteps")
    if not isinstance(steps, list) or len(steps) != len(actions):
        return None
    actions_by_identity = {
        action["identity"]: index for index, action in enumerate(actions)
    }
    order: list[int] = []
    selected_points: dict[int, dict[str, Any]] = {}
    for step in steps:
        if not isinstance(step, list) or len(step) < 6:
            return None
        action_index = actions_by_identity.get(step[0])
        if action_index is None or action_index in selected_points:
            return None
        try:
            x, y = float(step[4]), float(step[5])
        except (TypeError, ValueError):
            return None
        matches = {
            point_key(point): point
            for point, _raw in actions[action_index]["points"]
            if point["c"] == step[3]
            and abs(point["x"] - x) <= 1e-8
            and abs(point["y"] - y) <= 1e-8
        }
        if len(matches) != 1:
            return None
        order.append(action_index)
        selected_points[action_index] = next(iter(matches.values()))
    if len(selected_points) != len(actions):
        return None
    return order, selected_points


def profile_input_fingerprint(
    source_fingerprint: str,
    bucket: dict[str, Any],
    actions: list[dict[str, Any]],
    selection_reference_point: dict[str, Any] | None,
    dependencies: set[tuple[int, int]],
    prerequisite_groups: list[
        tuple[tuple[tuple[int, ...], ...], int]
    ],
) -> str:
    payload = {
        "profile": PROFILE,
        "catalog": source_fingerprint,
        "areaKey": bucket.get("areaKey"),
        "area": bucket["name"],
        "dungeonIDs": sorted(bucket.get("dungeonIDs") or []),
        "selectionReferencePoint": (
            point_key(selection_reference_point)
            if selection_reference_point is not None else None
        ),
        "actions": [
            (
                action["identity"],
                action["kind"],
                action["questID"],
                action.get("title"),
                sorted(action["aliases"]),
                point_key(action["point"]),
            )
            for action in actions
        ],
        "dependencies": sorted(dependencies),
        "prerequisites": sorted(prerequisite_groups),
    }
    encoded = json.dumps(payload, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(encoded.encode("utf-8")).hexdigest()


def make_profile(
    bucket: dict[str, Any],
    network: TravelNetwork,
    seconds: float | None,
    quest_prerequisites: dict[str, Any],
    source_fingerprint: str,
    previous_profile: dict[str, Any] | None = None,
    optimize: bool = True,
    on_improvement: Callable[[dict[str, Any]], None] | None = None,
    search_controller: SearchController | None = None,
    solver_mode: str = "cp-sat",
) -> dict[str, Any]:
    if solver_mode not in SOLVER_CHOICES:
        raise ValueError(f"Unknown zone-plan solver: {solver_mode}.")
    solver_label = (
        "Race: CP-SAT, branch-and-bound, RoutingModel"
        if solver_mode == "race"
        else SOLVER_NAMES[solver_mode]
    )
    all_points = [
        point
        for action in bucket["actions"].values()
        for point, _raw in action["points"]
    ]
    if not all_points:
        fingerprint = profile_input_fingerprint(
            source_fingerprint, bucket, [], None, set(), []
        )
        return {
            "name": bucket["name"],
            "actions": {},
            "questTitles": {},
            "planSteps": [],
            "actionCount": 0,
            "solver": solver_label,
            "solverStatus": "OPTIMAL",
            "optimalityProven": True,
            "inputFingerprint": fingerprint,
        }
    center_x = sum(point["x"] for point in all_points) / len(all_points)
    center_y = sum(point["y"] for point in all_points) / len(all_points)
    selection_reference_point = min(
        all_points,
        key=lambda point: (
            (point["x"] - center_x) ** 2 + (point["y"] - center_y) ** 2,
            point["x"], point["y"],
        ),
    )
    actions = []
    for action in bucket["actions"].values():
        point = min(
            (entry[0] for entry in action["points"]),
            key=lambda candidate: (
                local_walk_seconds(network, selection_reference_point, candidate),
                candidate["x"], candidate["y"],
            ),
        )
        actions.append({**action, "point": point})
    distance = lambda left, right: local_walk_seconds(network, left, right)
    prerequisite_groups = quest_prerequisite_groups(
        actions, quest_prerequisites
    )
    old_route = previous_route(actions, previous_profile)
    default_points = [action["point"] for action in actions]
    if old_route is not None:
        for action_index, point in old_route[1].items():
            actions[action_index]["point"] = point
    initial, dependencies = seed_order(
        actions, selection_reference_point, distance, prerequisite_groups
    )
    if old_route is not None and order_satisfies_prerequisites(
        old_route[0], len(actions), dependencies, prerequisite_groups
    ):
        initial = old_route[0]
    else:
        for action, point in zip(actions, default_points):
            action["point"] = point
        initial, dependencies = seed_order(
            actions, selection_reference_point, distance, prerequisite_groups
        )
    fingerprint = profile_input_fingerprint(
        source_fingerprint, bucket, actions, selection_reference_point, dependencies,
        prerequisite_groups,
    )
    if (
        isinstance(previous_profile, dict)
        and previous_profile.get("inputFingerprint") == fingerprint
        and previous_profile.get("solverStatus") == "OPTIMAL"
        and previous_profile.get("optimalityProven") is True
    ):
        return dict(previous_profile)

    initial_cost = route_cost(initial, actions, distance)
    if not optimize:
        return profile_from_order(
            bucket, actions, initial, initial_cost, initial_cost, fingerprint,
            "PENDING", False, solver_name=solver_label,
        )
    if len(actions) < 2:
        return profile_from_order(
            bucket, actions, initial, initial_cost, initial_cost, fingerprint,
            "OPTIMAL", True, initial_cost, solver_name=solver_label,
        )

    costs = build_cost_matrix(actions, distance)
    initial_cost = route_cost_for_matrix(initial, costs)
    solver_names = list(SOLVER_NAMES) if solver_mode == "race" else [solver_mode]
    race_started = time.monotonic()
    race_lock = threading.Lock()
    previous_solver = (
        previous_profile.get("solver")
        if old_route is not None and isinstance(previous_profile, dict)
        else None
    )
    seed_solver = "Greedy seed"
    if old_route is not None:
        seed_solver = (
            previous_solver
            if previous_solver in SOLVER_NAMES.values()
            else "Saved route"
        )
    race = {
        "order": list(initial),
        "cost": initial_cost,
        "solver": seed_solver,
        "improvements": 0,
        "bounds": {},
    }
    runs: dict[str, dict[str, Any]] = {
        name: {
            "solver": SOLVER_NAMES[name],
            "status": "SEARCHING",
            "optimalityProven": False,
            "bestWalkingSeconds": initial_cost,
            "bestBoundSeconds": None,
            "searchSeconds": 0.0,
            "improvements": 0,
        }
        for name in solver_names
    }

    def run_snapshot() -> dict[str, Any]:
        return {name: dict(result) for name, result in runs.items()}

    def shared_incumbent() -> list[int]:
        with race_lock:
            return list(race["order"])

    def publish_candidate(
        name: str,
        order: list[int],
        route_seconds: float,
        best_bound: float | None,
        elapsed: float,
        improvement_count: int,
    ) -> None:
        if not order_satisfies_prerequisites(
            order, len(actions), dependencies, prerequisite_groups
        ):
            raise RuntimeError(
                f"{SOLVER_NAMES[name]} produced a route that violates prerequisites."
            )
        with race_lock:
            run = runs[name]
            run["bestWalkingSeconds"] = min(
                float(run["bestWalkingSeconds"]), route_seconds
            )
            run["searchSeconds"] = max(
                float(run["searchSeconds"]), elapsed
            )
            run["improvements"] = max(
                int(run["improvements"]), improvement_count
            )
            if best_bound is not None:
                race["bounds"][name] = max(
                    float(race["bounds"].get(name, 0.0)), best_bound
                )
                run["bestBoundSeconds"] = race["bounds"][name]
            if route_seconds >= float(race["cost"]) - 0.0000005:
                return
            race["order"] = list(order)
            race["cost"] = route_seconds
            race["solver"] = SOLVER_NAMES[name]
            race["improvements"] += 1
            combined_bound = max(race["bounds"].values(), default=None)
            if combined_bound is not None:
                combined_bound = min(combined_bound, route_seconds)
            improvement_number = int(race["improvements"])
            snapshot = run_snapshot()
        if on_improvement is not None:
            on_improvement(profile_from_order(
                bucket,
                actions,
                order,
                initial_cost,
                route_seconds,
                fingerprint,
                "SEARCHING",
                False,
                combined_bound,
                time.monotonic() - race_started,
                improvement_number,
                SOLVER_NAMES[name],
                snapshot,
            ))

    def run_solver(name: str) -> tuple[str, OptimizationResult]:
        callback = lambda order, cost, bound, elapsed, count: publish_candidate(
            name, order, cost, bound, elapsed, count
        )
        solver_seconds = seconds
        if name == "routing" and solver_seconds is None:
            solver_seconds = DEFAULT_ROUTING_SECONDS
        if name == "cp-sat":
            result = optimize_cp_sat(
                costs, dependencies, prerequisite_groups, initial,
                solver_seconds, callback, search_controller,
                shared_incumbent,
            )
        elif name == "bnb":
            result = optimize_branch_and_bound(
                costs, dependencies, prerequisite_groups, initial,
                solver_seconds, callback, search_controller,
                shared_incumbent,
                action_kinds=[action["kind"] for action in actions],
            )
        else:
            result = optimize_routing_model(
                costs, dependencies, prerequisite_groups, initial,
                solver_seconds or DEFAULT_ROUTING_SECONDS,
                callback, search_controller,
            )
        with race_lock:
            runs[name].update({
                "status": result.status,
                "optimalityProven": result.exact,
                "bestWalkingSeconds": result.best_cost,
                "bestBoundSeconds": result.best_bound,
                "searchSeconds": result.elapsed_seconds,
                "improvements": result.improvements,
                "expandedStates": result.expanded_states,
                "prunedStates": result.pruned_states,
            })
        publish_candidate(
            name,
            result.order,
            result.best_cost,
            result.best_bound,
            result.elapsed_seconds,
            result.improvements,
        )
        return name, result

    results: dict[str, OptimizationResult] = {}
    if len(solver_names) == 1:
        name, result = run_solver(solver_names[0])
        results[name] = result
    else:
        with ThreadPoolExecutor(
            max_workers=len(solver_names), thread_name_prefix="zone-solver"
        ) as executor:
            futures = [executor.submit(run_solver, name) for name in solver_names]
            for future in as_completed(futures):
                name, result = future.result()
                results[name] = result

    exact_results = [result for result in results.values() if result.exact]
    with race_lock:
        best_order = list(race["order"])
        best_cost = float(race["cost"])
        best_solver = str(race["solver"])
        improvement_count = int(race["improvements"])
        snapshot = run_snapshot()
    optimal_cost = min(
        (result.best_cost for result in exact_results), default=None
    )
    if optimal_cost is not None:
        if optimal_cost < best_cost - 0.0000005:
            exact_result = min(
                exact_results, key=lambda result: result.best_cost
            )
            best_order = list(exact_result.order)
            best_cost = exact_result.best_cost
            best_solver = next(
                name for name, result in results.items()
                if result is exact_result
            )
        elif optimal_cost > best_cost + 0.0000005:
            raise RuntimeError(
                "A solver's proven optimum is worse than another feasible "
                "route for the same zone model."
            )
    optimal = optimal_cost is not None and abs(optimal_cost - best_cost) <= 0.0000005
    if optimal:
        proof_solver = next(
            name for name in solver_names
            if results[name].exact
            and abs(results[name].best_cost - best_cost) <= 0.0000005
        )
        best_solver = SOLVER_NAMES[proof_solver]
    best_bound = max(
        (
            result.best_bound
            for result in results.values()
            if result.best_bound is not None
        ),
        default=None,
    )
    if optimal:
        best_bound = best_cost
    elif best_bound is not None:
        best_bound = min(best_bound, best_cost)
    return profile_from_order(
        bucket,
        actions,
        best_order,
        initial_cost,
        best_cost,
        fingerprint,
        "OPTIMAL" if optimal else "BEST_FOUND",
        optimal,
        best_bound,
        time.monotonic() - race_started,
        improvement_count,
        best_solver,
        snapshot,
    )


def catalog_fingerprint(data: dict[str, Any]) -> str:
    relevant_data = {
        "profile": PROFILE,
        "source": data.get("source") or {},
        "maps": data.get("maps") or [],
        "transport": data.get("transport") or {},
    }
    encoded = json.dumps(
        relevant_data, sort_keys=True, separators=(",", ":")
    )
    return hashlib.sha256(encoded.encode("utf-8")).hexdigest()


def build_zone_profiles(
    data: dict[str, Any],
    seconds_per_zone: float | None = None,
    parallel_zones: int = 2,
    seed_profiles: dict[str, Any] | None = None,
    on_profile_update: Callable[
        [
            dict[str, Any], str | None, str | None,
            dict[str, Any] | None, str,
        ],
        None,
    ] | None = None,
    on_zone_started: Callable[[str, str, int], None] | None = None,
    search_controller: SearchController | None = None,
    priority_areas: list[str] | None = None,
    only_area: str | None = None,
    solver_mode: str = "cp-sat",
) -> dict[str, Any]:
    if data.get("format") != "ToDoTracker-offline-route-data":
        raise ValueError("Input must be a ToDoTracker offline route-data export.")
    if seconds_per_zone is not None and seconds_per_zone <= 0:
        raise ValueError("The per-zone time limit must be positive.")
    if parallel_zones < 1:
        raise ValueError("The parallel zone count must be at least one.")
    if solver_mode not in SOLVER_CHOICES:
        raise ValueError(f"Unknown zone-plan solver: {solver_mode}.")
    query = data.get("query")
    if not isinstance(query, dict) or query.get("sharedQuestPlan") is not True:
        raise ValueError(
            "Catalog export must use useSharedQuestPlan=true so its action IDs "
            "match the live quest-task catalog."
        )
    quest_prerequisites = data.get("questPrerequisites")
    if not isinstance(quest_prerequisites, dict):
        raise ValueError(
            "Catalog export must include quest prerequisite metadata."
        )
    network = TravelNetwork(data)
    by_map_id, by_dungeon_name, _maps = collect_zone_actions(data)
    priority_area_ids = set(priority_areas or [])
    known_area_ids = {
        *(f"map:{map_id}" for map_id in by_map_id),
        *(f"dungeon:{name_key}" for name_key in by_dungeon_name),
    }
    unknown_priority_areas = priority_area_ids - known_area_ids
    if unknown_priority_areas:
        raise ValueError(
            "Unknown zone-plan priority area(s): "
            + ", ".join(sorted(unknown_priority_areas))
        )
    if only_area is not None and only_area not in known_area_ids:
        raise ValueError(f"Unknown zone-plan area: {only_area}")
    source_fingerprint = catalog_fingerprint(data)
    search_controller = search_controller or SearchController()
    profiles = {
        "version": 1,
        "profile": PROFILE,
        "source": data.get("source") or {},
        "solver": {
            "name": (
                "Race: CP-SAT, branch-and-bound, RoutingModel"
                if solver_mode == "race"
                else SOLVER_NAMES[solver_mode]
            ),
            "mode": solver_mode,
            "objectiveScale": SCALE,
            "concurrentZones": parallel_zones,
            "searchPolicy": (
                "The route is an open Hamiltonian path with a free start and "
                "end. Race mode runs all selected solvers concurrently; "
                "RoutingModel has a 300-second default limit when no zone "
                "limit is supplied."
            ),
        },
        "assumptions": {
            "characterState": "none; level prerequisites ignored for mapped catalog quests through level 60",
            "incomingQuests": "pickup and quest-chain prerequisites outside the zone are satisfied",
            "actionPrerequisites": "local pickup/objective/turn-in and in-zone quest prerequisites are enforced",
            "logCapacity": "not modeled; this is a route ordering, not a quest-acquisition schedule",
            "objective": "minimize walking time between consecutive zone actions; the first action is free to start at and there is no return leg",
            "optimality": (
                "Only CP-SAT or branch-and-bound can prove optimality. "
                "RoutingModel supplies heuristic incumbents without an "
                "optimality certificate; race mode preserves the best feasible "
                "route found by any solver."
            ),
            "dungeonLocations": "Questie dungeon coordinates use their mapped entrance as a location proxy",
        },
        "byMapID": {},
        "byMapName": {},
        "byDungeonName": {},
        "byDungeonMapID": {},
    }
    previous_profiles = seed_profiles if isinstance(seed_profiles, dict) else {}
    previous_maps = previous_profiles.get("byMapID")
    previous_dungeons = previous_profiles.get("byDungeonName")
    previous_maps = previous_maps if isinstance(previous_maps, dict) else {}
    previous_dungeons = (
        previous_dungeons if isinstance(previous_dungeons, dict) else {}
    )
    jobs: list[tuple[str, str, dict[str, Any], dict[str, Any]]] = []

    for map_id, bucket in sorted(by_map_id.items(), key=lambda item: int(item[0])):
        bucket["areaKey"] = f"map:{map_id}"
        previous = previous_maps.get(map_id)
        if only_area is not None and bucket["areaKey"] != only_area:
            if isinstance(previous, dict):
                profiles["byMapID"][map_id] = dict(previous)
            continue
        profile = make_profile(
            bucket, network, None, quest_prerequisites, source_fingerprint,
            previous, optimize=False, solver_mode=solver_mode,
        )
        profiles["byMapID"][map_id] = profile
        if not (
            profile.get("solverStatus") == "OPTIMAL"
            and profile.get("optimalityProven") is True
        ):
            jobs.append(("byMapID", map_id, bucket, profile))
    for name_key, bucket in sorted(by_dungeon_name.items()):
        bucket["areaKey"] = f"dungeon:{name_key}"
        previous = previous_dungeons.get(name_key)
        if only_area is not None and bucket["areaKey"] != only_area:
            if isinstance(previous, dict):
                profiles["byDungeonName"][name_key] = dict(previous)
            continue
        profile = make_profile(
            bucket, network, None, quest_prerequisites, source_fingerprint,
            previous, optimize=False, solver_mode=solver_mode,
        )
        profiles["byDungeonName"][name_key] = profile
        if not (
            profile.get("solverStatus") == "OPTIMAL"
            and profile.get("optimalityProven") is True
        ):
            jobs.append(("byDungeonName", name_key, bucket, profile))

    if priority_area_ids:
        jobs.sort(
            key=lambda job: (
                0
                if (
                    f"map:{job[1]}"
                    if job[0] == "byMapID"
                    else f"dungeon:{job[1]}"
                )
                in priority_area_ids
                else 1
            )
        )

    dungeon_map_names: dict[str, set[str]] = {}
    for name_key, profile in profiles["byDungeonName"].items():
        for map_id in profile.get("dungeonIDs") or []:
            dungeon_map_names.setdefault(map_id, set()).add(name_key)
    profiles["byDungeonMapID"] = {
        map_id: next(iter(names))
        for map_id, names in dungeon_map_names.items()
        if len(names) == 1
    }
    map_names: dict[str, set[str]] = {}
    for map_id, profile in profiles["byMapID"].items():
        name = profile.get("name")
        if isinstance(name, str) and name.strip():
            map_names.setdefault(normalize_name(name), set()).add(map_id)
    profiles["byMapName"] = {
        name: next(iter(map_ids))
        for name, map_ids in map_names.items()
        if len(map_ids) == 1
    }

    if on_profile_update is not None:
        on_profile_update(profiles, None, None, None, "checkpoint")

    update_lock = threading.Lock()

    def publish(
        section: str,
        key: str,
        area_id: str,
        name: str,
        profile: dict[str, Any],
        event: str,
    ) -> None:
        with update_lock:
            profiles[section][key] = profile
            if on_profile_update is not None:
                on_profile_update(profiles, area_id, name, profile, event)

    def solve_job(
        job: tuple[str, str, dict[str, Any], dict[str, Any]],
    ) -> None:
        section, key, bucket, starting_profile = job
        if search_controller.stop_requested:
            return
        area_id = (
            f"map:{key}" if section == "byMapID" else f"dungeon:{key}"
        )
        if on_zone_started is not None:
            on_zone_started(
                area_id, bucket["name"], starting_profile["actionCount"]
            )

        def publish_improvement(profile: dict[str, Any]) -> None:
            publish(
                section, key, area_id, bucket["name"], profile, "improvement"
            )

        result = make_profile(
            bucket, network, seconds_per_zone, quest_prerequisites,
            source_fingerprint, starting_profile, optimize=True,
            on_improvement=publish_improvement,
            search_controller=search_controller,
            solver_mode=solver_mode,
        )
        publish(section, key, area_id, bucket["name"], result, "completed")

    with ThreadPoolExecutor(
        max_workers=parallel_zones, thread_name_prefix="zone-plan"
    ) as executor:
        futures = [executor.submit(solve_job, job) for job in jobs]
        for future in as_completed(futures):
            future.result()
    return profiles


def lua_quote(value: str) -> str:
    return json.dumps(value, ensure_ascii=True)


def to_lua(value: Any, indent: int = 0) -> str:
    prefix = " " * indent
    if isinstance(value, dict):
        if not value:
            return "{}"
        rows = []
        for key in sorted(value, key=lambda item: str(item)):
            rows.append(
                f"{prefix}  [{lua_quote(str(key))}] = "
                f"{to_lua(value[key], indent + 2)},"
            )
        return "{\n" + "\n".join(rows) + f"\n{prefix}" + "}"
    if isinstance(value, list):
        if not value:
            return "{}"
        if all(
            item is not None and isinstance(item, (str, int, float, bool))
            for item in value
        ):
            return "{ " + ", ".join(
                to_lua(item, indent + 2) for item in value
            ) + " }"
        rows = [
            f"{prefix}  {to_lua(item, indent + 2)},"
            for item in value
        ]
        return "{\n" + "\n".join(rows) + f"\n{prefix}" + "}"
    if isinstance(value, str):
        return lua_quote(value)
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        if isinstance(value, float) and not math.isfinite(value):
            raise ValueError("Generated Lua data cannot contain non-finite numbers.")
        return repr(value)
    if value is None:
        return "nil"
    raise TypeError(f"Unsupported Lua data type: {type(value).__name__}")


def atomic_write_text(path: Path, contents: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(path.name + ".tmp")
    try:
        with temporary.open("w", encoding="utf-8", newline="\n") as output:
            output.write(contents)
            output.write("\n")
        for attempt in range(5):
            try:
                os.replace(temporary, path)
                return
            except PermissionError:
                if attempt == 4:
                    raise
                time.sleep(0.05 * (attempt + 1))
    except Exception:
        temporary.unlink(missing_ok=True)
        raise


def write_profiles(path: Path, profiles: dict[str, Any]) -> None:
    contents = (
        "local _, ToDo = ...\n"
        "ToDo = ToDo or {}\n"
        "ToDo.ZonePlanProfiles = "
        + to_lua(profiles)
    )
    atomic_write_text(path, contents)


def write_checkpoint(path: Path, profiles: dict[str, Any]) -> None:
    contents = json.dumps(
        profiles, ensure_ascii=True, allow_nan=False, separators=(",", ":")
    )
    atomic_write_text(path, contents)


def utc_timestamp() -> str:
    return (
        datetime.now(timezone.utc)
        .isoformat(timespec="seconds")
        .replace("+00:00", "Z")
    )


class ZonePlanProgressReporter:
    def __init__(
        self,
        path: Path,
        parallel_zones: int,
        seconds_per_zone: float | None,
        seed_profiles: dict[str, Any] | None,
        solver_mode: str = "cp-sat",
    ) -> None:
        self.path = path
        self.parallel_zones = parallel_zones
        self.seconds_per_zone = seconds_per_zone
        self.solver_mode = solver_mode
        self.seed_profiles = seed_profiles or {}
        self.started_monotonic = time.monotonic()
        self.started_at = utc_timestamp()
        self.lock = threading.Lock()
        self.stop_heartbeat = threading.Event()
        self.heartbeat_thread: threading.Thread | None = None
        self.last_write_error: str | None = None
        self.zone_started_monotonic: dict[str, float] = {}
        self.last_improvement_elapsed: dict[str, float] = {}
        self.last_improvement_monotonic: dict[str, float] = {}
        self.data: dict[str, Any] = {
            "schemaVersion": 1,
            "runID": uuid4().hex,
            "status": "STARTING",
            "startedAt": self.started_at,
            "updatedAt": self.started_at,
            "heartbeatAt": self.started_at,
            "elapsedSeconds": 0.0,
            "parallelZones": parallel_zones,
            "secondsPerZone": seconds_per_zone,
            "solverMode": solver_mode,
            "totalZones": 0,
            "provenZones": 0,
            "activeZones": 0,
            "zones": {},
            "events": [],
        }

    def _previous_profile(self, area_type: str, key: str) -> dict[str, Any]:
        section = "byMapID" if area_type == "zone" else "byDungeonName"
        profiles = self.seed_profiles.get(section)
        if not isinstance(profiles, dict):
            return {}
        profile = profiles.get(key)
        return profile if isinstance(profile, dict) else {}

    def _append_event_locked(self, event: dict[str, Any]) -> None:
        events = self.data["events"]
        events.append(event)
        if len(events) > 200:
            del events[:-200]

    def _refresh_counts_locked(self, now: float) -> None:
        self.data["elapsedSeconds"] = round(now - self.started_monotonic, 1)
        active = proven = 0
        for area_id, zone in self.data["zones"].items():
            status = zone["status"]
            if status == "SEARCHING":
                active += 1
                started = self.zone_started_monotonic.get(area_id)
                if started is not None:
                    zone["elapsedSeconds"] = round(now - started, 1)
            if zone.get("optimalityProven") is True:
                proven += 1
            last_improvement = self.last_improvement_monotonic.get(area_id)
            zone["secondsSinceImprovement"] = (
                round(now - last_improvement, 1)
                if last_improvement is not None
                else None
            )
        self.data["activeZones"] = active
        self.data["provenZones"] = proven

    def _write_locked(self, event_update: bool) -> None:
        now = time.monotonic()
        timestamp = utc_timestamp()
        if event_update:
            self.data["updatedAt"] = timestamp
        self.data["heartbeatAt"] = timestamp
        self._refresh_counts_locked(now)
        contents = json.dumps(
            self.data, ensure_ascii=True, allow_nan=False, separators=(",", ":")
        )
        try:
            atomic_write_text(self.path, contents)
        except OSError as error:
            message = f"{type(error).__name__}: {error}"
            if self.last_write_error != message:
                print(
                    f"Zone-plan progress could not be written; will retry: "
                    f"{message}",
                    file=sys.stderr,
                    flush=True,
                )
            self.last_write_error = message
        else:
            self.last_write_error = None

    def _start_heartbeat_locked(self) -> None:
        if self.heartbeat_thread is not None:
            return
        self.heartbeat_thread = threading.Thread(
            target=self._heartbeat_loop,
            name="zone-plan-progress",
            daemon=True,
        )
        self.heartbeat_thread.start()

    def _heartbeat_loop(self) -> None:
        while not self.stop_heartbeat.wait(2.0):
            with self.lock:
                self._write_locked(event_update=False)

    def update_profiles(
        self,
        profiles: dict[str, Any],
        area_id: str | None,
        area_name: str | None,
        profile: dict[str, Any] | None,
        event: str,
    ) -> dict[str, Any] | None:
        with self.lock:
            if event == "checkpoint":
                zones: dict[str, Any] = {}
                for section, area_type, prefix in (
                    ("byMapID", "zone", "map"),
                    ("byDungeonName", "dungeon", "dungeon"),
                ):
                    area_profiles = profiles.get(section) or {}
                    for key, current in area_profiles.items():
                        area_id = f"{prefix}:{key}"
                        previous = self._previous_profile(area_type, key)
                        zones[area_id] = {
                            "id": area_id,
                            "name": current["name"],
                            "areaType": area_type,
                            "actionCount": current["actionCount"],
                            "status": (
                                "OPTIMAL"
                                if current.get("optimalityProven") is True
                                else "PENDING"
                            ),
                            "optimalityProven": (
                                current.get("optimalityProven") is True
                            ),
                            "bestWalkingSeconds": current.get(
                                "estimatedWalkingSeconds"
                            ),
                            "bestBoundSeconds": current.get(
                                "bestBoundSeconds"
                            ),
                            "gapSeconds": None,
                            "improvementsThisRun": 0,
                            "previousRunImprovements": int(
                                previous.get("improvements") or 0
                            ),
                            "priorSavedSearchSeconds": float(
                                previous.get("solverSearchSeconds") or 0.0
                            ),
                            "elapsedSeconds": 0.0,
                            "startedAt": None,
                            "lastImprovementAt": None,
                            "secondsSinceImprovement": None,
                            "timeToFirstImprovementSeconds": None,
                            "lastImprovementDelaySeconds": None,
                            "solverElapsedSeconds": 0.0,
                        }
                self.data["zones"] = zones
                self.data["totalZones"] = len(zones)
                self.data["status"] = "RUNNING"
                self._append_event_locked({
                    "type": "run-started",
                    "timestamp": utc_timestamp(),
                    "parallelZones": self.parallel_zones,
                    "secondsPerZone": self.seconds_per_zone,
                    "solverMode": self.solver_mode,
                    "resumedZones": sum(
                        zone["previousRunImprovements"] > 0
                        or zone["priorSavedSearchSeconds"] > 0
                        for zone in zones.values()
                    ),
                })
                self._write_locked(event_update=True)
                self._start_heartbeat_locked()
                return None

            if area_id is None or profile is None:
                raise ValueError(
                    f"Zone-plan progress event {event!r} has no area profile."
                )
            zone = self.data["zones"].get(area_id)
            if zone is None:
                raise ValueError(
                    f"Unknown zone-plan progress area {area_id!r}."
                )
            now = time.monotonic()
            timestamp = utc_timestamp()
            previous_walking_seconds = zone["bestWalkingSeconds"]
            zone["name"] = area_name or zone["name"]
            zone["actionCount"] = profile["actionCount"]
            zone["bestWalkingSeconds"] = profile.get(
                "estimatedWalkingSeconds"
            )
            zone["bestSolver"] = profile.get("solver")
            zone["bestBoundSeconds"] = profile.get("bestBoundSeconds")
            zone["gapSeconds"] = (
                max(
                    0.0,
                    float(zone["bestWalkingSeconds"])
                    - float(zone["bestBoundSeconds"]),
                )
                if zone["bestWalkingSeconds"] is not None
                and zone["bestBoundSeconds"] is not None
                else None
            )
            zone["solverElapsedSeconds"] = float(
                profile.get("solverSearchSeconds") or 0.0
            )

            if event == "improvement":
                prior_elapsed = self.last_improvement_elapsed.get(area_id, 0.0)
                elapsed = zone["solverElapsedSeconds"]
                delay = max(0.0, elapsed - prior_elapsed)
                zone["improvementsThisRun"] += 1
                zone["lastImprovementAt"] = timestamp
                zone["lastImprovementDelaySeconds"] = delay
                if zone["timeToFirstImprovementSeconds"] is None:
                    zone["timeToFirstImprovementSeconds"] = elapsed
                self.last_improvement_elapsed[area_id] = elapsed
                self.last_improvement_monotonic[area_id] = now
                zone["status"] = "SEARCHING"
                zone["optimalityProven"] = False
                event_data = {
                    "type": "improvement",
                    "timestamp": timestamp,
                    "areaID": area_id,
                    "areaName": zone["name"],
                    "solverName": profile.get("solver"),
                    "improvementNumber": zone["improvementsThisRun"],
                    "solverElapsedSeconds": elapsed,
                    "delaySincePreviousSeconds": delay,
                    "walkingSeconds": zone["bestWalkingSeconds"],
                    "previousWalkingSeconds": previous_walking_seconds,
                    "walkingSecondsSaved": (
                        float(previous_walking_seconds)
                        - float(zone["bestWalkingSeconds"])
                        if previous_walking_seconds is not None
                        and zone["bestWalkingSeconds"] is not None
                        else None
                    ),
                    "bestBoundSeconds": zone["bestBoundSeconds"],
                    "gapSeconds": zone["gapSeconds"],
                }
                self._append_event_locked(event_data)
            elif event == "completed":
                zone["status"] = profile["solverStatus"]
                zone["optimalityProven"] = (
                    profile.get("optimalityProven") is True
                )
                self._append_event_locked({
                    "type": "zone-completed",
                    "timestamp": timestamp,
                    "areaID": area_id,
                    "areaName": zone["name"],
                    "solverName": profile.get("solver"),
                    "solverRuns": profile.get("solverRuns"),
                    "status": zone["status"],
                    "optimalityProven": zone["optimalityProven"],
                    "walkingSeconds": zone["bestWalkingSeconds"],
                    "solverElapsedSeconds": zone["solverElapsedSeconds"],
                })
            else:
                raise ValueError(
                    f"Unsupported zone-plan progress event {event!r}."
                )
            self._write_locked(event_update=True)
            return event_data if event == "improvement" else None

    def zone_started(
        self, area_id: str, area_name: str, action_count: int
    ) -> None:
        with self.lock:
            zone = self.data["zones"].get(area_id)
            if zone is None:
                raise ValueError(f"Unknown zone-plan progress area {area_id!r}.")
            now = time.monotonic()
            timestamp = utc_timestamp()
            self.zone_started_monotonic[area_id] = now
            zone["name"] = area_name
            zone["actionCount"] = action_count
            zone["status"] = "SEARCHING"
            zone["startedAt"] = timestamp
            zone["elapsedSeconds"] = 0.0
            zone["solverElapsedSeconds"] = 0.0
            zone["improvementsThisRun"] = 0
            zone["timeToFirstImprovementSeconds"] = None
            self.last_improvement_elapsed[area_id] = 0.0
            self._append_event_locked({
                "type": "zone-started",
                "timestamp": timestamp,
                "areaID": area_id,
                "areaName": area_name,
                "actionCount": action_count,
                "priorSavedSearchSeconds": zone["priorSavedSearchSeconds"],
                "previousRunImprovements": zone["previousRunImprovements"],
            })
            self._write_locked(event_update=True)
            self._start_heartbeat_locked()

    def finish(self, stopped: bool, error: str | None = None) -> None:
        with self.lock:
            zones = self.data["zones"].values()
            all_proven = all(
                zone.get("optimalityProven") is True for zone in zones
            )
            self.data["status"] = (
                "ERROR"
                if error is not None
                else "STOPPED"
                if stopped
                else "COMPLETED"
                if all_proven
                else "FINISHED"
            )
            self._append_event_locked({
                "type": (
                    "run-failed"
                    if error is not None
                    else "run-stopped"
                    if stopped
                    else "run-finished"
                ),
                "timestamp": utc_timestamp(),
                "status": self.data["status"],
                "error": error,
                "provenZones": sum(
                    zone.get("optimalityProven") is True
                    for zone in self.data["zones"].values()
                ),
                "totalZones": self.data["totalZones"],
            })
            self._write_locked(event_update=True)
            self.stop_heartbeat.set()
        if self.heartbeat_thread is not None:
            self.heartbeat_thread.join(timeout=3.0)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="Shared quest-task catalog JSON export")
    parser.add_argument("output", help="Generated in-game Lua zone profiles")
    parser.add_argument(
        "--seconds-per-zone",
        type=float,
        default=None,
        help="Optional per-solver time limit for each zone",
    )
    parser.add_argument(
        "--solver",
        choices=SOLVER_CHOICES,
        default="cp-sat",
        help="Solver backend; race runs CP-SAT, branch-and-bound, and RoutingModel concurrently",
    )
    parser.add_argument(
        "--parallel-zones",
        type=int,
        default=2,
        help="Number of independent zone searches to run concurrently (default: 2)",
    )
    parser.add_argument(
        "--priority-area",
        action="append",
        default=[],
        help="Start this area before other searches (for example map:1446); may be repeated",
    )
    parser.add_argument(
        "--only-area",
        help="Optimize only this zone or dungeon (for example map:1444)",
    )
    parser.add_argument(
        "--checkpoint",
        type=Path,
        help="Optional JSON checkpoint for incumbent recovery and exact-zone skipping",
    )
    args = parser.parse_args()
    if args.seconds_per_zone is not None and args.seconds_per_zone <= 0:
        parser.error("--seconds-per-zone must be positive")
    if args.parallel_zones < 1:
        parser.error("--parallel-zones must be at least one")

    controller = SearchController()
    previous_sigint_handler = signal.getsignal(signal.SIGINT)
    progress_reporter: ZonePlanProgressReporter | None = None

    def request_stop(_signum: int, _frame: Any) -> None:
        print(
            "Stop requested; active searches will save their current incumbents.",
            flush=True,
        )
        controller.stop()

    signal.signal(signal.SIGINT, request_stop)

    try:
        data = load_json(Path(args.input))
        checkpoint = None
        if args.checkpoint is not None and args.checkpoint.exists():
            checkpoint = load_json(args.checkpoint)
            if not isinstance(checkpoint, dict):
                raise ValueError("The zone-plan checkpoint must contain an object.")

        output_path = Path(args.output)
        output_lock = threading.Lock()
        progress_path = Path(__file__).with_name("zone_plan_progress.json")
        progress_reporter = ZonePlanProgressReporter(
            progress_path,
            args.parallel_zones,
            args.seconds_per_zone,
            checkpoint,
            args.solver,
        )

        def persist_update(
            profiles: dict[str, Any],
            area_id: str | None,
            area_name: str | None,
            profile: dict[str, Any] | None,
            event: str,
        ) -> None:
            with output_lock:
                if args.checkpoint is not None:
                    write_checkpoint(args.checkpoint, profiles)
                write_profiles(output_path, profiles)
                progress_event = progress_reporter.update_profiles(
                    profiles, area_id, area_name, profile, event
                )
                if event == "checkpoint":
                    print(
                        f"Published starting incumbents to {output_path}; "
                        f"live progress at http://127.0.0.1:8765/zone_plans.html "
                        f"(feed: {progress_path}).",
                        flush=True,
                    )
                elif profile is not None and event == "improvement":
                    bound = profile.get("bestBoundSeconds")
                    gap = (
                        f", bound {bound:.1f}s, gap "
                        f"{progress_event['gapSeconds']:.1f}s"
                        if isinstance(bound, (int, float))
                        else ""
                    )
                    delay = progress_event["delaySincePreviousSeconds"]
                    saved = progress_event["walkingSecondsSaved"]
                    print(
                        f"[{area_name}] {progress_event.get('solverName') or 'solver'} "
                        f"improvement "
                        f"#{progress_event['improvementNumber']} after "
                        f"{progress_event['solverElapsedSeconds']:.1f}s "
                        f"solver time (+{delay:.1f}s since prior): "
                        f"{progress_event['previousWalkingSeconds']:.1f}s -> "
                        f"{progress_event['walkingSeconds']:.1f}s "
                        f"(saved {saved:.1f}s){gap}; published bundle.",
                        flush=True,
                    )
                elif profile is not None:
                    print(
                        f"[{area_name}] {profile['solverStatus']}; "
                        f"{profile['estimatedWalkingSeconds']:.1f}s "
                        f"after {profile.get('solverSearchSeconds', 0.0):.1f}s "
                        f"({'proven optimal' if profile['optimalityProven'] else 'best found'}).",
                        flush=True,
                    )

        def report_zone_start(
            area_id: str, area_name: str, action_count: int
        ) -> None:
            with output_lock:
                progress_reporter.zone_started(
                    area_id, area_name, action_count
                )
                print(
                    f"[{area_name}] searching {action_count} actions "
                    f"with {args.solver}; progress area {area_id}.",
                    flush=True,
                )

        profiles = build_zone_profiles(
            data,
            args.seconds_per_zone,
            args.parallel_zones,
            checkpoint,
            persist_update,
            report_zone_start,
            controller,
            args.priority_area,
            args.only_area,
            args.solver,
        )
    except (OSError, ValueError, RuntimeError) as error:
        if progress_reporter is not None:
            progress_reporter.finish(
                controller.stop_requested, error=str(error)
            )
        parser.exit(1, f"Zone-plan build failed: {error}\n")
    else:
        if progress_reporter is not None:
            progress_reporter.finish(controller.stop_requested)
    finally:
        signal.signal(signal.SIGINT, previous_sigint_handler)

    map_count = len(profiles["byMapID"])
    dungeon_count = len(profiles["byDungeonName"])
    action_count = sum(
        profile["actionCount"]
        for profile in profiles["byMapID"].values()
    ) + sum(
        profile["actionCount"]
        for profile in profiles["byDungeonName"].values()
    )
    all_profiles = [
        *profiles["byMapID"].values(),
        *profiles["byDungeonName"].values(),
    ]
    optimal_count = sum(
        profile.get("optimalityProven") is True
        for profile in all_profiles
    )
    pending_count = len(all_profiles) - optimal_count
    print(
        f"Finished {map_count} map and {dungeon_count} dungeon profiles "
        f"({action_count} zone actions): {optimal_count} proven optimal, "
        f"{pending_count} best-found or pending; output {args.output}"
    )


if __name__ == "__main__":
    main()
