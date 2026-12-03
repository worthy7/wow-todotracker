"""Build a chunked, character-independent quest route from exported data.

The solver intentionally ignores character state. At rolling level N it may
choose tasks from levels N and N+1. Level N+2 is admitted only after no level-N
tasks remain. It groups alternative locations into logical actions, enforces
the exported quest-log capacity, and optimizes the first chunk with dependency-
safe 2-opt swaps. The output is a trace accepted by optimizer_visualizer.html.

Usage:
    python offline\\rolling_route_solver.py input.json output-trace.json [chunk-index [chunk-size]]
"""

from __future__ import annotations

import json
import math
import sys
import heapq
from pathlib import Path
from typing import Any, Callable


START_MAP_ID = 1429
START_MAP_X = 42.0
START_MAP_Y = 66.0


def fail(message: str) -> None:
    raise SystemExit(message)


def load_json(path: Path) -> dict[str, Any]:
    try:
        with path.open(encoding="utf-8") as handle:
            value = json.load(handle)
    except (OSError, json.JSONDecodeError) as error:
        fail(f"Could not read {path}: {error}")
    if not isinstance(value, dict):
        fail(f"{path} must contain a JSON object.")
    return value


def point_from_catalog(raw: Any, maps_by_id: dict[str, dict[str, Any]]) -> dict[str, Any] | None:
    if not isinstance(raw, list) or len(raw) < 4:
        return None
    map_id = str(raw[0])
    map_info = maps_by_id.get(map_id)
    if not map_info:
        return None
    bounds = map_info.get("worldBounds")
    if not isinstance(bounds, list) or len(bounds) < 4:
        return None
    try:
        west = float(bounds[0]) + float(raw[1]) * (float(bounds[1]) - float(bounds[0]))
        north = float(bounds[2]) + float(raw[2]) * (float(bounds[3]) - float(bounds[2]))
    except (TypeError, ValueError):
        return None
    continent = map_info.get("continent")
    if not isinstance(continent, (int, float)):
        return None
    result: dict[str, Any] = {
        "c": continent,
        "x": north,
        "y": west,
        "mapID": raw[3],
    }
    if len(raw) >= 6:
        result["mapX"], result["mapY"] = raw[4], raw[5]
    if len(raw) >= 7 and raw[6]:
        result["targetName"] = raw[6]
    if len(raw) >= 8 and raw[7]:
        result["source"] = raw[7]
    return result


def task_points(
    task: dict[str, Any], maps_by_id: dict[str, dict[str, Any]],
) -> list[dict[str, Any]]:
    points = []
    seen = set()
    for raw in task.get("points", []):
        point = point_from_catalog(raw, maps_by_id)
        if point is None:
            continue
        key = (point["c"], point["x"], point["y"], str(point.get("mapID")))
        if key in seen:
            continue
        seen.add(key)
        points.append(point)
    return points


def task_point(task: dict[str, Any], maps_by_id: dict[str, dict[str, Any]]) -> dict[str, Any] | None:
    for raw in task.get("points", []):
        point = point_from_catalog(raw, maps_by_id)
        if point:
            return point
    return None


def start_point(
    tasks: list[Any], maps_by_id: dict[str, dict[str, Any]],
) -> dict[str, Any] | None:
    """Resolve the fixed Elwynn start through an exported catalog point."""
    best: tuple[float, dict[str, Any]] | None = None
    for task in tasks:
        if not isinstance(task, dict):
            continue
        for raw in task.get("points", []):
            if not isinstance(raw, list) or len(raw) < 6:
                continue
            try:
                if int(raw[3]) != START_MAP_ID:
                    continue
                map_x, map_y = float(raw[4]), float(raw[5])
            except (TypeError, ValueError):
                continue
            point = point_from_catalog(raw, maps_by_id)
            if point is None:
                continue
            candidate = (math.hypot(map_x - START_MAP_X, map_y - START_MAP_Y), point)
            if best is None or candidate[0] < best[0]:
                best = candidate
    if best is None:
        return None
    point = dict(best[1])
    point.update({
        "mapID": START_MAP_ID,
        "mapX": START_MAP_X,
        "mapY": START_MAP_Y,
        "targetName": "Elwynn Forest",
    })
    return point


def distance(left: dict[str, Any], right: dict[str, Any]) -> float:
    if left["c"] != right["c"]:
        return 100000.0
    return math.hypot(left["x"] - right["x"], left["y"] - right["y"])


def visual_task(
    task: dict[str, Any], point: dict[str, Any], ordinal: int | None = None,
    prerequisite_quests: list[int] | None = None,
    travel_seconds: float | None = None,
    activity_seconds: float | None = None,
) -> dict[str, Any]:
    suffix = f":{ordinal}" if ordinal is not None else ""
    action_key = task.get("_actionKey") or task.get("actionKey") or "task"
    value = {
        "routeKey": (
            f"catalog:{task.get('kind', 'task')}:{task.get('questID')}:"
            f"{action_key}{suffix}"
        ),
        "actionKey": action_key,
        "task": task.get("label") or task.get("title") or "Untitled task",
        "questTitle": task.get("title"),
        "kind": task.get("kind"),
        "questID": task.get("questID"),
        "questLevel": task.get("questLevel"),
        "points": [point],
        "point": point,
        "prerequisiteQuestIDs": prerequisite_quests or [],
    }
    if travel_seconds is not None:
        value["estimatedTravelSeconds"] = travel_seconds
    if activity_seconds is not None:
        value["estimatedTaskSeconds"] = activity_seconds
    if travel_seconds is not None and activity_seconds is not None:
        value["estimatedTotalSeconds"] = travel_seconds + activity_seconds
    return value


class TravelNetwork:
    def __init__(self, data: dict[str, Any]) -> None:
        transport = data.get("transport") or {}
        self.walking = transport.get("walking") or {}
        mapwise = transport.get("mapWise") or {}
        self.walk_nodes: dict[int, list[tuple[float, float]]] = {}
        self.walk_ratios: dict[int, list[str]] = {}
        self.walk_edges: dict[int, list[tuple[int, int, float]]] = {}
        self.walk_road_distances: dict[int, list[list[float | bool]]] = {}
        self.walk_cache: dict[tuple[float, float, int], int | None] = {}
        self.road_cache: dict[
            tuple[float, float, int], tuple[int, float, float] | None
        ] = {}
        alphabet = self.walking.get("ratioAlphabet", "")
        self.walk_base = float(self.walking.get("ratioBase", 1.04))
        self.walk_alphabet = {char: index for index, char in enumerate(alphabet)}
        for continent, graph in (self.walking.get("continents") or {}).items():
            values = graph.get("nodes") or []
            self.walk_nodes[int(continent)] = [
                (float(values[index]), float(values[index + 1]))
                for index in range(0, len(values) - 1, 2)
            ]
            self.walk_ratios[int(continent)] = graph.get("ratios") or []
            edge_values = graph.get("edges") or []
            if graph.get("roadProjection") is True:
                self.walk_edges[int(continent)] = [
                    (int(edge_values[index]) - 1, int(edge_values[index + 1]) - 1,
                     float(edge_values[index + 2]))
                    for index in range(0, len(edge_values), 3)
                ]
                self.walk_road_distances[int(continent)] = graph.get("roadDistances") or []
            else:
                self.walk_edges[int(continent)] = []
                self.walk_road_distances[int(continent)] = []

        self.transit_nodes = []
        self.transit_index: dict[str, int] = {}
        for node in mapwise.get("nodes") or []:
            point = {
                "c": float(node["c"]), "x": float(node["x"]),
                "y": float(node["y"]), "nodeID": node["id"],
            }
            self.transit_index[str(node["id"])] = len(self.transit_nodes)
            self.transit_nodes.append(point)
        size = len(self.transit_nodes)
        self.transit = [[math.inf] * size for _ in range(size)]
        for index in range(size):
            self.transit[index][index] = 0.0
        flights = mapwise.get("flights") or {}
        for source, destinations in flights.items():
            for target, flight in (destinations or {}).items():
                self._add_transit(source, target, float(flight["s"]) + 10.0)
        for ship in mapwise.get("ships") or []:
            stops = ship.get("stops") or []
            rides = ship.get("s") or []
            stop_nodes = [
                self._ensure_transit_point(
                    stop, f"ship:{ship.get('id', 'unknown')}:{index}"
                )
                for index, stop in enumerate(stops)
            ]
            for start in range(len(stop_nodes)):
                total = 0.0
                for step in range(1, len(stop_nodes)):
                    current = (start + step - 1) % len(stop_nodes)
                    target = (start + step) % len(stop_nodes)
                    ride = float(rides[current] if current < len(rides) else 0)
                    delays = ship.get("d") or []
                    wait = float(
                        ship.get("w", 0) if step == 1
                        else (delays[current] if current < len(delays) else 60)
                    )
                    total += ride + wait
                    self.transit[stop_nodes[start]][stop_nodes[target]] = min(
                        self.transit[stop_nodes[start]][stop_nodes[target]], total
                    )
        tram = mapwise.get("tram") or {}
        if tram.get("a") and tram.get("b"):
            ride = float(tram.get("ride", tram.get("s", 0)))
            wait = float(tram.get("wait", 0))
            tram_a = self._ensure_transit_point(tram["a"], "tram:a")
            tram_b = self._ensure_transit_point(tram["b"], "tram:b")
            self.transit[tram_a][tram_b] = min(
                self.transit[tram_a][tram_b], ride + wait
            )
            self.transit[tram_b][tram_a] = min(
                self.transit[tram_b][tram_a], ride + wait
            )
        size = len(self.transit_nodes)
        for middle in range(size):
            for source in range(size):
                via = self.transit[source][middle]
                if math.isinf(via):
                    continue
                for target in range(size):
                    candidate = via + self.transit[middle][target]
                    if candidate < self.transit[source][target]:
                        self.transit[source][target] = candidate
        self.access_cache: dict[tuple[float, float, int], list[float]] = {}
        self.transport_from_cache: dict[tuple[float, float, int], list[float]] = {}
        self.transport_access_fallback_count = 0
        self.fallback_count = 0
        self.fallback_reasons: dict[str, int] = {}

    def _add_transit(self, source: Any, target: Any, seconds: float) -> None:
        left, right = self.transit_index.get(str(source)), self.transit_index.get(str(target))
        if left is not None and right is not None:
            self.transit[left][right] = min(self.transit[left][right], seconds)

    def _ensure_transit_point(self, point: dict[str, Any], key: str) -> int:
        index = self.transit_index.get(key)
        if index is not None:
            return index
        index = len(self.transit_nodes)
        self.transit_index[key] = index
        self.transit_nodes.append({
            "c": float(point["c"]), "x": float(point["x"]),
            "y": float(point["y"]), "nodeID": key,
        })
        for row in self.transit:
            row.append(math.inf)
        self.transit.append([math.inf] * (index + 1))
        self.transit[index][index] = 0.0
        return index

    def _add_stop_edge(self, source: dict[str, Any], target: dict[str, Any],
                       seconds: float) -> None:
        self._add_point_edge(source, target, seconds)
        self._add_point_edge(target, source, seconds)

    def _add_point_edge(self, source: dict[str, Any], target: dict[str, Any],
                        seconds: float) -> None:
        best_source = self._nearest_transit(source)
        best_target = self._nearest_transit(target)
        if best_source is not None and best_target is not None:
            self.transit[best_source][best_target] = min(
                self.transit[best_source][best_target], seconds)

    def _nearest_transit(self, point: dict[str, Any]) -> int | None:
        best, best_distance = None, math.inf
        for index, node in enumerate(self.transit_nodes):
            if node["c"] != point.get("c"):
                continue
            current = math.hypot(node["x"] - point["x"], node["y"] - point["y"])
            if current < best_distance:
                best, best_distance = index, current
        return best

    def _nearest_walk(self, point: dict[str, Any]) -> int | None:
        key = (point["x"], point["y"], int(point["c"]))
        if key in self.walk_cache:
            return self.walk_cache[key]
        nodes = self.walk_nodes.get(int(point["c"]), [])
        if not nodes:
            self.walk_cache[key] = None
            return None
        best = min(range(len(nodes)),
                   key=lambda index: (nodes[index][0] - point["x"]) ** 2
                   + (nodes[index][1] - point["y"]) ** 2)
        self.walk_cache[key] = best
        return best

    def walking_seconds(self, left: dict[str, Any], right: dict[str, Any]) -> float | None:
        if left["c"] != right["c"]:
            return None
        straight = math.hypot(left["x"] - right["x"], left["y"] - right["y"])
        if straight < 0.01:
            return 0.0
        continent = int(left["c"])
        if self.walk_edges.get(continent):
            return self._road_walking_seconds(left, right, continent)
        first, second = self._nearest_walk(left), self._nearest_walk(right)
        ratios = self.walk_ratios.get(continent) or []
        if first is None or second is None or not ratios:
            return None
        if first > second:
            first, second = second, first
        row = ratios[first] if first < len(ratios) else ""
        offset = second - first - 1
        if offset < 0 or offset >= len(row):
            return None
        code = row[offset]
        if code == self.walking.get("ratioAlphabet", "")[-1]:
            return None
        ratio_index = self.walk_alphabet.get(code)
        if ratio_index is None:
            return None
        return straight * max(1.0, self.walk_base ** ratio_index) / 7.0

    def _nearest_road(
        self, point: dict[str, Any], continent: int,
    ) -> tuple[int, float, float] | None:
        key = (point["x"], point["y"], continent)
        if key in self.road_cache:
            return self.road_cache[key]
        nodes = self.walk_nodes[continent]
        best: tuple[int, float, float] | None = None
        for edge_index, (first, second, cost) in enumerate(self.walk_edges[continent]):
            ax, ay = nodes[first]
            bx, by = nodes[second]
            dx, dy = bx - ax, by - ay
            length_squared = dx * dx + dy * dy
            fraction = (
                max(0.0, min(1.0, ((point["x"] - ax) * dx + (point["y"] - ay) * dy)
                / length_squared))
                if length_squared > 0 else 0.0
            )
            ox = point["x"] - (ax + fraction * dx)
            oy = point["y"] - (ay + fraction * dy)
            distance = math.hypot(ox, oy)
            if best is None or distance < best[2]:
                best = (edge_index, fraction, distance)
        self.road_cache[key] = best
        return best

    def _road_node_distance(self, continent: int, first: int, second: int) -> float | None:
        if first == second:
            return 0.0
        if first > second:
            first, second = second, first
        rows = self.walk_road_distances[continent]
        if first >= len(rows):
            return None
        row = rows[first]
        offset = second - first - 1
        if offset < 0 or offset >= len(row) or row[offset] is False:
            return None
        value = row[offset]
        return float(value) if isinstance(value, (int, float)) else None

    def _road_walking_seconds(
        self, left: dict[str, Any], right: dict[str, Any], continent: int,
    ) -> float | None:
        first = self._nearest_road(left, continent)
        second = self._nearest_road(right, continent)
        if first is None or second is None:
            return None
        first_edge, first_fraction, first_approach = first
        second_edge, second_fraction, second_approach = second
        edges = self.walk_edges[continent]
        first_nodes = edges[first_edge][:2]
        second_nodes = edges[second_edge][:2]
        best: float | None = None
        if first_edge == second_edge:
            best = abs(first_fraction - second_fraction) * edges[first_edge][2]
        for start in first_nodes:
            start_cost = (
                first_fraction * edges[first_edge][2]
                if start == first_nodes[0] else (1.0 - first_fraction) * edges[first_edge][2]
            )
            for finish in second_nodes:
                finish_cost = (
                    second_fraction * edges[second_edge][2]
                    if finish == second_nodes[0] else (1.0 - second_fraction) * edges[second_edge][2]
                )
                road_distance = self._road_node_distance(continent, start, finish)
                if road_distance is None:
                    continue
                candidate = start_cost + road_distance + finish_cost
                if best is None or candidate < best:
                    best = candidate
        if best is None:
            return None
        straight = math.hypot(left["x"] - right["x"], left["y"] - right["y"])
        return max(straight, first_approach + best + second_approach) / 7.0

    def walking_failure_reason(self, left: dict[str, Any], right: dict[str, Any]) -> str:
        if left["c"] != right["c"]:
            return "different_continents"
        continent = int(left["c"])
        if continent not in self.walk_nodes or not self.walk_nodes[continent]:
            return "walking_coverage_unavailable"
        if self.walk_edges.get(continent):
            return "walking_nodes_disconnected"
        first, second = self._nearest_walk(left), self._nearest_walk(right)
        if first is None or second is None:
            return "walking_endpoint_outside_coverage"
        ratios = self.walk_ratios.get(continent) or []
        if not ratios:
            return "walking_ratio_data_unavailable"
        if first > second:
            first, second = second, first
        row = ratios[first] if first < len(ratios) else ""
        offset = second - first - 1
        if offset < 0 or offset >= len(row):
            return "walking_ratio_data_unavailable"
        code = row[offset]
        if code == self.walking.get("ratioAlphabet", "")[-1]:
            return "walking_nodes_disconnected"
        if code not in self.walk_alphabet:
            return "walking_ratio_data_invalid"
        return "walking_unavailable"

    def distance(self, left: dict[str, Any], right: dict[str, Any]) -> float:
        best = self.walking_seconds(left, right)
        left_to_transit = self._transport_from(left)
        right_access = self._transport_access(right)
        transport_best = min(
            (source_cost + target_cost
             for source_cost, target_cost in zip(left_to_transit, right_access)),
            default=math.inf,
        )
        transport_route = not math.isinf(transport_best)
        if transport_best < best if best is not None else transport_route:
            best = transport_best
        if best is None:
            self.fallback_count += 1
            reason = self.walking_failure_reason(left, right)
            if not transport_route:
                reason = f"{reason}+no_transport_route"
            self.fallback_reasons[reason] = self.fallback_reasons.get(reason, 0) + 1
            return math.hypot(left["x"] - right["x"], left["y"] - right["y"]) / 7.0
        return best

    def _transport_from(self, point: dict[str, Any]) -> list[float]:
        key = (point["x"], point["y"], int(point["c"]))
        cached = self.transport_from_cache.get(key)
        if cached is not None:
            return cached
        access = self._transport_access(point)
        result = []
        for target in range(len(self.transit_nodes)):
            best = math.inf
            for source, source_cost in enumerate(access):
                if math.isinf(source_cost):
                    continue
                candidate = source_cost + self.transit[source][target]
                if candidate < best:
                    best = candidate
            result.append(best)
        self.transport_from_cache[key] = result
        return result

    def _transport_access(self, point: dict[str, Any]) -> list[float]:
        key = (point["x"], point["y"], int(point["c"]))
        if key in self.access_cache:
            return self.access_cache[key]
        result = []
        for node in self.transit_nodes:
            walking = self.walking_seconds(point, node)
            if walking is None and node["c"] == point["c"]:
                walking = math.hypot(node["x"] - point["x"], node["y"] - point["y"]) / 7.0
                self.transport_access_fallback_count += 1
            result.append(math.inf if walking is None else walking)
        self.access_cache[key] = result
        return result


def optimize_route_chunk(
    route: list[dict[str, Any]], network: TravelNetwork,
    origin: dict[str, Any], capacity: int, start: int, size: int,
    dependencies: dict[int, set[int]],
) -> dict[str, Any]:
    end = min(start + size, len(route))
    count = end - start
    if count < 2:
        return {"passes": 0, "travelSecondsBefore": 0.0, "travelSecondsAfter": 0.0}

    active_before: set[int] = set()
    for step in route[:start]:
        quest_id = int(step.get("questID") or 0)
        if step.get("kind") == "pickup" and quest_id > 0:
            active_before.add(quest_id)
        elif step.get("kind") == "turnin":
            active_before.discard(quest_id)

    base_steps = route[start:end]
    lookahead = route[end]["point"] if end < len(route) else None
    points = [origin] + [step["point"] for step in base_steps]
    if lookahead is not None:
        points.append(lookahead)
    distances = [
        [network.distance(left, right) for right in points]
        for left in points
    ]
    lookahead_index = len(points) - 1 if lookahead is not None else None

    def path_cost(order: list[int]) -> float:
        previous = 0
        total = 0.0
        for stop in order:
            current = stop + 1
            total += distances[previous][current]
            previous = current
        if lookahead_index is not None:
            total += distances[previous][lookahead_index]
        return total

    dependency_edges = {
        (dependency, task_index)
        for task_index, required in dependencies.items()
        for dependency in required
    }

    def capacity_valid(order: list[int]) -> bool:
        active = set(active_before)
        for stop in order:
            step = base_steps[stop]
            quest_id = int(step.get("questID") or 0)
            if step.get("kind") == "pickup" and quest_id > 0:
                if quest_id not in active and len(active) >= capacity:
                    return False
                active.add(quest_id)
            elif step.get("kind") == "turnin":
                active.discard(quest_id)
        return True

    order = list(range(count))
    before_cost = path_cost(order)
    passes = 0
    for _ in range(2):
        best_order = None
        best_cost = path_cost(order)
        for first in range(count - 1):
            for last in range(first + 1, count):
                segment = order[first:last + 1]
                segment_steps = [base_steps[index] for index in segment]
                level = segment_steps[0].get("rollingLevel")
                if any(step.get("rollingLevel") != level for step in segment_steps[1:]):
                    continue
                task_ids = {int(step["_taskIndex"]) for step in segment_steps}
                if any(
                    dependency in task_ids and task_index in task_ids
                    for dependency, task_index in dependency_edges
                ):
                    continue
                candidate = order[:first] + list(reversed(segment)) + order[last + 1:]
                if not capacity_valid(candidate):
                    continue
                candidate_cost = path_cost(candidate)
                if candidate_cost + 1e-6 < best_cost:
                    best_order, best_cost = candidate, candidate_cost
        if best_order is None:
            break
        order = best_order
        passes += 1

    route[start:end] = [base_steps[index] for index in order]
    previous = origin
    for index in range(start, min(end + 1, len(route))):
        step = route[index]
        leg = network.distance(previous, step["point"])
        step["estimatedTravelSeconds"] = leg
        step["estimatedTotalSeconds"] = leg + step["estimatedTaskSeconds"]
        previous = step["point"]
    return {
        "passes": passes,
        "travelSecondsBefore": before_cost,
        "travelSecondsAfter": path_cost(order),
    }


def build_route(
    data: dict[str, Any], chunk_index: int = 0, chunk_size: int = 100,
    window_levels: int = 2,
    progress_callback: Callable[
        [list[dict[str, Any]], dict[str, Any]], None
    ] | None = None,
    progress_interval: int = 250,
    optimize_seed: bool = True,
    allow_partial: bool = False,
    network: TravelNetwork | None = None,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], dict[str, Any]]:
    maps = data.get("maps")
    tasks = data.get("tasks")
    if not isinstance(maps, list) or not isinstance(tasks, list):
        fail("Route data must contain maps and tasks arrays.")
    try:
        quest_log_capacity = int(data.get("questLogCapacity", 40))
    except (TypeError, ValueError):
        fail("Route data questLogCapacity must be a positive whole number.")
    if quest_log_capacity < 1:
        fail("Route data questLogCapacity must be a positive whole number.")
    if chunk_index < 0 or chunk_size < 1:
        fail("chunk-index must be nonnegative and chunk-size must be positive.")
    if window_levels < 1 or window_levels > 10:
        fail("window-levels must be a whole number from 1 to 10.")
    if progress_interval < 1:
        fail("progress-interval must be positive.")
    network = network or TravelNetwork(data)

    maps_by_id = {str(item.get("id")): item for item in maps if isinstance(item, dict)}
    all_tasks: list[dict[str, Any]] = []
    skipped = 0
    source_row_count = 0
    grouped: dict[tuple[int, str, str], dict[str, Any]] = {}
    for row_index, task in enumerate(tasks):
        if not isinstance(task, dict):
            continue
        points = task_points(task, maps_by_id)
        if not points:
            skipped += 1
            continue
        quest_id = int(task.get("questID") or 0)
        kind = str(task.get("actionKind") or task.get("kind") or "task")
        action_key = str(task.get("actionKey") or "")
        if kind in {"pickup", "turnin"}:
            action_key = kind
        elif not action_key:
            action_key = f"source-row:{row_index}"
        group_key = (quest_id, kind, action_key)
        task_copy = grouped.get(group_key)
        if task_copy is None:
            task_copy = dict(task)
            task_copy["kind"] = kind
            task_copy["actionKind"] = kind
            task_copy["_actionKey"] = action_key
            task_copy["_points"] = []
            task_copy["_pointKeys"] = set()
            task_copy["_sourceRows"] = 0
            task_copy["_questActivitySeconds"] = 0.0
            quest_level = int(task.get("questLevel") or 0)
            required_level = int(task.get("requiredLevel") or 0)
            task_copy["_requiredLevel"] = required_level
            task_copy["_level"] = max(quest_level, required_level, 0)
            grouped[group_key] = task_copy
            all_tasks.append(task_copy)
        task_copy["_sourceRows"] += 1
        source_row_count += 1
        task_copy["_requiredLevel"] = max(
            task_copy["_requiredLevel"], int(task.get("requiredLevel") or 0)
        )
        task_copy["_level"] = max(task_copy["_level"], int(task.get("questLevel") or 0),
                                  task_copy["_requiredLevel"])
        try:
            activity = max(0.0, float(task.get("activitySeconds") or 0))
        except (TypeError, ValueError):
            activity = 0.0
        task_copy["_questActivitySeconds"] = max(
            task_copy["_questActivitySeconds"], activity
        )
        for point in points:
            point_key = (point["c"], point["x"], point["y"], str(point.get("mapID")))
            if point_key not in task_copy["_pointKeys"]:
                task_copy["_pointKeys"].add(point_key)
                task_copy["_points"].append(point)

    if not all_tasks:
        fail("The route data contains no mapped tasks.")

    for task in all_tasks:
        del task["_pointKeys"]
        task["_point"] = task["_points"][0]

    by_quest: dict[int, list[int]] = {}
    for index, task in enumerate(all_tasks):
        quest_id = int(task.get("questID") or 0)
        if quest_id > 0:
            by_quest.setdefault(quest_id, []).append(index)
    dependencies: dict[int, set[int]] = {index: set() for index in range(len(all_tasks))}
    dependency_quests: dict[int, set[int]] = {index: set() for index in range(len(all_tasks))}
    for quest_id, indices in by_quest.items():
        pickups = [i for i in indices if all_tasks[i].get("kind") == "pickup"]
        objectives = [i for i in indices if all_tasks[i].get("kind") == "objective"]
        turnins = [i for i in indices if all_tasks[i].get("kind") == "turnin"]
        for index in objectives:
            dependencies[index].update(pickups)
        for index in turnins:
            dependencies[index].update(objectives or pickups)
    for chain in (data.get("chains") or {}).values():
        for link in chain.get("links", []):
            if not isinstance(link, list) or len(link) < 2:
                continue
            previous, following = int(link[0]), int(link[1])
            previous_turnins = [
                i for i in by_quest.get(previous, [])
                if all_tasks[i].get("kind") == "turnin"
            ]
            previous_requirements = previous_turnins or by_quest.get(previous, [])
            following_indices = by_quest.get(following, [])
            following_pickups = [
                i for i in following_indices
                if all_tasks[i].get("kind") == "pickup"
            ]
            targets = following_pickups or following_indices
            for index in targets:
                dependencies[index].update(previous_requirements)
                if previous_requirements:
                    dependency_quests[index].add(previous)

    levels = sorted({task["_level"] for task in all_tasks if task["_level"] > 0})
    tasks_by_level: dict[int, list[int]] = {}
    for index, task in enumerate(all_tasks):
        tasks_by_level.setdefault(task["_level"], []).append(index)
    quests_by_level: dict[int, set[int]] = {}
    for task in all_tasks:
        quest_id = int(task.get("questID") or 0)
        if quest_id > 0 and task["_level"] > 0:
            quests_by_level.setdefault(task["_level"], set()).add(quest_id)
    current_level = levels[0] if levels else 1
    remaining = {index: True for index in range(len(all_tasks))}
    remaining_count = len(all_tasks)
    remaining_by_level: dict[int, int] = {}
    for task in all_tasks:
        remaining_by_level[task["_level"]] = remaining_by_level.get(task["_level"], 0) + 1
    cell_size = 0.02
    cells: dict[tuple[int, int, int], list[int]] = {}
    for index, task in enumerate(all_tasks):
        for point in task["_points"]:
            key = (
                int(point["c"]),
                math.floor(point["x"] / cell_size),
                math.floor(point["y"] / cell_size),
            )
            cells.setdefault(key, []).append(index)

    def allowed_indices(levels: set[int]) -> set[int]:
        allowed: set[int] = set()
        pending: list[int] = []
        earliest_level = min(levels) if levels else current_level
        for level in levels:
            for index in tasks_by_level.get(level, []):
                if remaining.get(index):
                    allowed.add(index)
                    pending.append(index)
        # A higher-level prerequisite can force the rolling stage to advance
        # before this older action is available; keep deferred actions eligible
        # after their gates clear instead of dropping them outside the window.
        for level, indices in tasks_by_level.items():
            if level >= earliest_level:
                continue
            for index in indices:
                if remaining.get(index) and index not in allowed:
                    allowed.add(index)
                    pending.append(index)
        for index in tasks_by_level.get(0, []):
            if remaining.get(index) and index not in allowed:
                allowed.add(index)
                pending.append(index)
        while pending:
            index = pending.pop()
            for dependency in dependencies[index]:
                if remaining.get(dependency) and dependency not in allowed:
                    allowed.add(dependency)
                    pending.append(dependency)
        return allowed

    def nearest_point(
        current_point: dict[str, Any], task: dict[str, Any],
    ) -> tuple[dict[str, Any], float]:
        best_point, best_distance = task["_points"][0], math.inf
        for point in task["_points"]:
            candidate_distance = network.distance(current_point, point)
            if candidate_distance < best_distance:
                best_point, best_distance = point, candidate_distance
        return best_point, best_distance

    def nearest_candidate(
        current_point: dict[str, Any], levels: set[int], active_quests: set[int],
    ) -> tuple[int, dict[str, Any], float] | None:
        candidates = allowed_indices(levels)
        ready_turnins = set()
        if len(active_quests) >= quest_log_capacity - 1:
            for quest_id in active_quests:
                for index in by_quest.get(quest_id, []):
                    if (index in candidates and all(
                            not remaining.get(dependency, False)
                            for dependency in dependencies[index])
                            and all_tasks[index].get("kind") == "turnin"
                            and all_tasks[index]["_requiredLevel"] <= current_level):
                        ready_turnins.add(index)
        if ready_turnins:
            candidates = ready_turnins

        def candidate_allowed(index: int) -> bool:
            task = all_tasks[index]
            if task["_requiredLevel"] > current_level:
                return False
            if any(remaining.get(dependency, False)
                   for dependency in dependencies[index]):
                return False
            quest_id = int(task.get("questID") or 0)
            return not (
                task.get("kind") == "pickup"
                and quest_id not in active_quests
                and len(active_quests) >= quest_log_capacity
            )

        continent = int(current_point["c"])
        cx, cy = (
            math.floor(current_point["x"] / cell_size),
            math.floor(current_point["y"] / cell_size),
        )
        seen: set[int] = set()
        for radius in range(0, 9):
            best: tuple[float, float, int, dict[str, Any]] | None = None
            for x in range(cx - radius, cx + radius + 1):
                for y in range(cy - radius, cy + radius + 1):
                    if max(abs(x - cx), abs(y - cy)) != radius:
                        continue
                    for index in cells.get((continent, x, y), []):
                        if index in seen or index not in candidates:
                            continue
                        seen.add(index)
                        if not candidate_allowed(index):
                            continue
                        point, leg = nearest_point(current_point, all_tasks[index])
                        candidate = (leg, leg, index, point)
                        if best is None or candidate[:3] < best[:3]:
                            best = candidate
            if best is not None:
                return best[2], best[3], best[1]
        # Sparse regions can have no task in the local grid window.
        best = None
        for index in candidates:
            if not candidate_allowed(index):
                continue
            point, leg = nearest_point(current_point, all_tasks[index])
            candidate = (leg, leg, index, point)
            if best is None or candidate[:3] < best[:3]:
                best = candidate
        return (best[2], best[3], best[1]) if best is not None else None

    origin = start_point(tasks, maps_by_id)
    if origin is None:
        fail("The route data contains no mapped Elwynn Forest start point.")

    route: list[dict[str, Any]] = []
    current = origin
    total_distance = 0.0
    total_activity = 0.0
    active_quests: set[int] = set()
    peak_active_quests = 0
    stage_count = 1
    capacity_resolution = None
    stop_reason = None
    route_limit = (chunk_index + 1) * chunk_size + 1

    activity_by_quest: dict[int, float] = {}
    objective_indices_by_quest: dict[int, list[int]] = {}
    turnin_indices_by_quest: dict[int, list[int]] = {}
    for index, task in enumerate(all_tasks):
        task["_activitySeconds"] = 0.0
        quest_id = int(task.get("questID") or 0)
        activity_by_quest[quest_id] = max(
            activity_by_quest.get(quest_id, 0.0),
            task["_questActivitySeconds"],
        )
        if task.get("kind") == "objective":
            objective_indices_by_quest.setdefault(quest_id, []).append(index)
        elif task.get("kind") == "turnin":
            turnin_indices_by_quest.setdefault(quest_id, []).append(index)
    for quest_id, activity in activity_by_quest.items():
        targets = objective_indices_by_quest.get(quest_id)
        if not targets:
            targets = turnin_indices_by_quest.get(quest_id)
        if not targets:
            targets = by_quest.get(quest_id, [])
        if targets:
            per_action = activity / len(targets)
            for index in targets:
                all_tasks[index]["_activitySeconds"] = per_action

    while remaining_count and len(route) < route_limit:
        allowed = set(range(current_level, current_level + window_levels))
        selected_candidate = nearest_candidate(current, allowed, active_quests)
        if selected_candidate is None:
            blocked_pickups = sorted({
                int(task.get("questID") or 0)
                for index, task in enumerate(all_tasks)
                if remaining.get(index) and task.get("kind") == "pickup"
                and int(task.get("questID") or 0) not in active_quests
            })
            if len(active_quests) >= quest_log_capacity and blocked_pickups:
                ready_turnins = sorted(
                    quest_id for quest_id in active_quests
                    if any(
                        remaining.get(index)
                        and all(not remaining.get(dependency, False)
                                for dependency in dependencies[index])
                        for index in by_quest.get(quest_id, [])
                        if all_tasks[index].get("kind") == "turnin"
                    )
                )
                capacity_resolution = {
                    "capacity": quest_log_capacity,
                    "activeQuestIDs": sorted(active_quests),
                    "blockedPickupQuestIDs": blocked_pickups,
                    "readyTurninQuestIDs": ready_turnins,
                    "automaticAbandon": False,
                    "abandonmentRequiresConfirmation": True,
                    "recommendation": (
                        "Complete a ready turn-in first; if none can free a slot, "
                        "defer the pickup and request confirmation before abandoning."
                    ),
                }
                stop_reason = "questLogCapacity"
                break
            higher = [
                level for level, count in remaining_by_level.items()
                if count and level > current_level
            ]
            if not higher:
                stop_reason = "dependenciesOrLocations"
                break
            current_level = min(higher)
            stage_count += 1
            continue

        selected_index, selected_point, leg = selected_candidate
        selected = all_tasks[selected_index]
        activity = selected["_activitySeconds"]
        step = visual_task(
            selected, selected_point, prerequisite_quests=sorted(
                dependency_quests[selected_index]),
            travel_seconds=leg, activity_seconds=activity,
        )
        step["rollingLevel"] = current_level
        step["_taskIndex"] = selected_index
        route.append(step)
        total_distance += leg
        total_activity += activity
        remaining[selected_index] = False
        remaining_count -= 1
        remaining_by_level[selected["_level"]] -= 1
        quest_id = int(selected.get("questID") or 0)
        if selected.get("kind") == "pickup" and quest_id > 0:
            active_quests.add(quest_id)
            peak_active_quests = max(peak_active_quests, len(active_quests))
        elif selected.get("kind") == "turnin":
            active_quests.discard(quest_id)
        current = selected_point
        if remaining_by_level.get(current_level, 0) == 0:
            current_level += 1
            stage_count += 1
        if progress_callback is not None and len(route) % progress_interval == 0:
            progress_callback(route, {
                "completedActionCount": len(route),
                "plannedActionCount": len(all_tasks),
                "remainingActionCount": remaining_count,
                "rollingLevel": current_level,
                "activeQuestCount": len(active_quests),
                "peakActiveQuests": peak_active_quests,
            })

    route_complete = remaining_count == 0
    if route_complete:
        stop_reason = "routeComplete"
    elif stop_reason is None:
        stop_reason = "chunkLookaheadReady"
    blocked = [
        {
            "questID": task.get("questID"),
            "kind": task.get("kind"),
            "title": task.get("title"),
            "questLevel": task.get("questLevel"),
            "prerequisiteQuestIDs": sorted(dependency_quests[index]),
        }
        for index, task in enumerate(all_tasks)
        if remaining.get(index)
    ] if stop_reason in {"questLogCapacity", "dependenciesOrLocations"} else []
    requested_start = chunk_index * chunk_size
    if requested_start >= len(route) and not allow_partial:
        fail(
            f"Chunk {chunk_index} starts beyond the available route "
            f"({len(route)} stops)."
        )
    optimizations = []
    if optimize_seed:
        for index in range(chunk_index + 1):
            start = index * chunk_size
            if start >= len(route):
                break
            chunk_origin = origin if start == 0 else route[start - 1]["point"]
            optimizations.append(optimize_route_chunk(
                route, network, chunk_origin, quest_log_capacity, start,
                chunk_size, dependencies,
            ))
    active_quests.clear()
    peak_active_quests = 0
    for step in route:
        quest_id = int(step.get("questID") or 0)
        if step.get("kind") == "pickup" and quest_id > 0:
            active_quests.add(quest_id)
            peak_active_quests = max(peak_active_quests, len(active_quests))
        elif step.get("kind") == "turnin":
            active_quests.discard(quest_id)
    if peak_active_quests > quest_log_capacity:
        fail("The optimized route exceeds the exported quest-log capacity.")
    total_distance = sum(step["estimatedTravelSeconds"] for step in route)
    total_activity = sum(step["estimatedTaskSeconds"] for step in route)
    events = [
        {"type": "started", "sequence": 1},
        {
            "type": "incumbent",
            "sequence": 2,
            "expandedStates": len(route),
            "bestEstimatedSeconds": total_distance + total_activity,
            "path": route,
            "rollingLevel": current_level,
        },
        {
            "type": "finished",
            "sequence": 3,
            "status": (
                "partial" if blocked
                else "chunkReady" if not route_complete
                else "rollingComplete"
            ),
            "exact": False,
        },
    ]
    return route, events, {
        "taskCount": len(all_tasks),
        "sourceTaskRowCount": source_row_count,
        "alternativeSourceRowsMerged": source_row_count - len(all_tasks),
        "skippedUnmappedTasks": skipped,
        "routeCount": len(route),
        "routeComplete": route_complete,
        "stopReason": stop_reason,
        "plannedActionCount": len(all_tasks),
        "remainingActionCount": remaining_count,
        "blockedTaskCount": len(blocked),
        "blockedTasks": blocked[:100],
        "stageCount": stage_count,
        "estimatedNetworkTravelSeconds": total_distance,
        "estimatedActivitySeconds": total_activity,
        "estimatedCompletionSeconds": total_distance + total_activity,
        "questLogCapacity": quest_log_capacity,
        "peakActiveQuests": peak_active_quests,
        "activeQuestIDsAtPrefixEnd": sorted(active_quests),
        "capacityResolution": capacity_resolution,
        "optimization": optimizations[-1] if optimizations else None,
        "priorChunkOptimizations": optimizations[:-1],
        "networkFallbackCount": network.fallback_count,
        "networkFallbackReasons": network.fallback_reasons,
        "transportAccessFallbackCount": network.transport_access_fallback_count,
        "origin": origin,
        "originDescription": "Elwynn Forest (42,66)",
        "firstLevel": levels[0] if levels else None,
        "lastLevel": levels[-1] if levels else None,
        "windowLevels": window_levels,
        "dependencyCount": sum(len(values) for values in dependencies.values()),
        "questCountByLevel": {
            str(level): len(quest_ids)
            for level, quest_ids in sorted(quests_by_level.items())
        },
    }


def public_step(step: dict[str, Any]) -> dict[str, Any]:
    return {key: value for key, value in step.items() if not key.startswith("_")}


def select_route_chunk(
    route: list[dict[str, Any]], chunk_index: int, chunk_size: int,
    origin: dict[str, Any],
) -> tuple[int, int, list[dict[str, Any]], dict[str, Any]]:
    start = chunk_index * chunk_size
    if start >= len(route):
        fail(f"Chunk {chunk_index} starts beyond the available route ({len(route)} stops).")
    end = min(start + chunk_size, len(route))
    chunk_origin = origin if start == 0 else route[start - 1]["point"]
    return start, end, route[start:end], chunk_origin


def main() -> None:
    if len(sys.argv) not in {3, 4, 5}:
        fail(__doc__.strip())
    try:
        chunk_index = int(sys.argv[3]) if len(sys.argv) >= 4 else 0
        chunk_size = int(sys.argv[4]) if len(sys.argv) >= 5 else 100
    except ValueError:
        fail("chunk-index and chunk-size must be whole numbers.")
    if chunk_index < 0 or chunk_size < 1:
        fail("chunk-index must be nonnegative and chunk-size must be positive.")
    input_path, output_path = Path(sys.argv[1]), Path(sys.argv[2])
    data = load_json(input_path)
    route, _, statistics = build_route(data, chunk_index, chunk_size)
    route_count = len(route)
    chunk_start, chunk_end, selected, origin = select_route_chunk(
        route, chunk_index, chunk_size, statistics["origin"]
    )
    chunk = [public_step(step) for step in selected]
    chunk_travel = sum(step["estimatedTravelSeconds"] for step in chunk)
    chunk_activity = sum(step["estimatedTaskSeconds"] for step in chunk)
    chunk_count = (
        math.ceil(route_count / chunk_size) if statistics["routeComplete"] else None
    )
    active_at_chunk_start: set[int] = set()
    for step in route[:chunk_start]:
        quest_id = int(step.get("questID") or 0)
        if step.get("kind") == "pickup" and quest_id > 0:
            active_at_chunk_start.add(quest_id)
        elif step.get("kind") == "turnin":
            active_at_chunk_start.discard(quest_id)
    active_at_chunk_end = set(active_at_chunk_start)
    peak_active_in_chunk = len(active_at_chunk_start)
    for step in chunk:
        quest_id = int(step.get("questID") or 0)
        if step.get("kind") == "pickup" and quest_id > 0:
            active_at_chunk_end.add(quest_id)
            peak_active_in_chunk = max(peak_active_in_chunk, len(active_at_chunk_end))
        elif step.get("kind") == "turnin":
            active_at_chunk_end.discard(quest_id)
    computed_prefix_remaining = statistics["remainingActionCount"]
    statistics["computedPrefixRemainingActionCount"] = computed_prefix_remaining
    if not statistics["routeComplete"]:
        statistics["remainingActionCount"] = max(
            0, statistics["plannedActionCount"] - chunk_end
        )
    has_more_actions = statistics["remainingActionCount"] > 0
    events = [
        {"type": "started", "sequence": 1},
        {
            "type": "incumbent",
            "sequence": 2,
            "expandedStates": chunk_end,
            "bestEstimatedSeconds": chunk_travel + chunk_activity,
            "path": chunk,
            "rollingLevel": chunk[-1].get("rollingLevel") if chunk else None,
        },
        {
            "type": "finished",
            "sequence": 3,
            "status": (
                "partial" if statistics["blockedTaskCount"]
                else "chunkReady" if has_more_actions
                else "chunkComplete" if chunk_count and chunk_index + 1 < chunk_count
                else "rollingComplete"
            ),
            "exact": False,
        },
    ]
    statistics.update({
        "chunkIndex": chunk_index,
        "chunkSize": chunk_size,
        "chunkCount": chunk_count,
        "hasMoreActions": has_more_actions,
        "nextChunkIndex": chunk_index + 1 if has_more_actions else None,
        "chunkStartStop": chunk_start + 1,
        "chunkEndStop": chunk_end,
        "chunkRouteCount": len(chunk),
        "chunkEstimatedTravelSeconds": chunk_travel,
        "chunkEstimatedActivitySeconds": chunk_activity,
        "chunkEstimatedCompletionSeconds": chunk_travel + chunk_activity,
        "activeQuestIDsAtChunkStart": sorted(active_at_chunk_start),
        "activeQuestIDsAtChunkEnd": sorted(active_at_chunk_end),
        "peakActiveQuestsInChunk": peak_active_in_chunk,
    })
    maps_by_id = {
        str(map_item.get("id")): map_item
        for map_item in data.get("maps", [])
        if isinstance(map_item, dict)
    }
    map_tasks = []
    for ordinal, task in enumerate(data.get("tasks", []), 1):
        if not isinstance(task, dict):
            continue
        point = task_point(task, maps_by_id)
        if point:
            map_tasks.append(visual_task(task, point, ordinal))
    map_data = {
        "status": "ready",
        "revision": 1,
        "maps": data.get("maps", []),
        "tasks": map_tasks,
        "origin": origin,
        "bestPath": chunk,
    }
    trace = {
        "formatVersion": 1,
        "solver": "rolling-route-v2",
        "status": "done",
        "events": events,
        "map": map_data,
        "statistics": statistics,
        "inputSource": data.get("source"),
        "inputQuery": data.get("query"),
        "questLogPolicy": {
            "capacity": statistics["questLogCapacity"],
            "automaticAbandon": False,
            "abandonmentRequiresConfirmation": True,
            "onCapacityPressure": (
                "Prefer ready turn-ins; otherwise defer the pickup and request "
                "confirmation before abandoning."
            ),
        },
    }
    try:
        with output_path.open("w", encoding="utf-8", newline="\n") as handle:
            json.dump(trace, handle, indent=2)
            handle.write("\n")
    except OSError as error:
        fail(f"Could not write {output_path}: {error}")
    print(
        f"Wrote chunk {chunk_index + 1} ({len(chunk)} route stops; "
        f"computed prefix of {route_count} stops; "
        f"{statistics['remainingActionCount']} actions remain after this chunk) "
        f"to {output_path}"
    )


if __name__ == "__main__":
    main()
