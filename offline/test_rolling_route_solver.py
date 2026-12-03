import importlib.util
import unittest
from pathlib import Path


SOLVER_PATH = Path(__file__).with_name("rolling_route_solver.py")
SPEC = importlib.util.spec_from_file_location("rolling_route_solver", SOLVER_PATH)
assert SPEC is not None and SPEC.loader is not None
SOLVER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SOLVER)


def point(map_x, map_y, name):
    return [1429, map_x / 100, map_y / 100, 1429, map_x, map_y, name, name]


def action(quest_id, kind, action_key, level, locations, activity=0, required_level=None):
    return {
        "questID": quest_id,
        "title": f"Quest {quest_id}",
        "kind": kind,
        "actionKind": kind,
        "actionKey": action_key,
        "label": kind,
        "questLevel": level,
        "requiredLevel": level if required_level is None else required_level,
        "activitySeconds": activity,
        "points": [point(x, y, f"{quest_id}-{kind}-{index}")
                   for index, (x, y) in enumerate(locations)],
    }


def route_data():
    return {
        "maps": [{
            "id": 1429,
            "continent": 0,
            "worldBounds": [0, 100, 0, 100],
        }],
        "transport": {},
        "questLogCapacity": 2,
        "chains": {},
        "tasks": [
            action(1, "pickup", "pickup", 1, [(42, 66)], 120),
            action(1, "pickup", "pickup", 1, [(43, 66)], 120),
            action(1, "objective", "objective:1", 1, [(43, 66)], 120),
            action(1, "turnin", "turnin", 1, [(90, 90)], 120),
            action(2, "pickup", "pickup", 2, [(42.5, 66)], required_level=1),
            action(2, "turnin", "turnin", 2, [(50, 70)], required_level=1),
            action(3, "pickup", "pickup", 2, [(60, 80)], required_level=1),
            action(3, "turnin", "turnin", 2, [(61, 80)], required_level=1),
        ],
    }


class RollingRouteSolverTests(unittest.TestCase):
    def test_build_route_reports_periodic_progress(self):
        updates = []
        SOLVER.build_route(
            route_data(),
            window_levels=5,
            progress_callback=lambda route, details: updates.append(
                (len(route), details["remainingActionCount"])
            ),
            progress_interval=2,
            optimize_seed=False,
        )

        self.assertEqual([(2, 5), (4, 3), (6, 1)], updates)

    def test_groups_source_alternatives_and_respects_quest_log_capacity(self):
        route, _, stats = SOLVER.build_route(route_data())

        self.assertEqual(7, stats["taskCount"])
        self.assertEqual(1, stats["alternativeSourceRowsMerged"])
        self.assertEqual(2, stats["peakActiveQuests"])
        self.assertLessEqual(stats["peakActiveQuests"], stats["questLogCapacity"])
        self.assertEqual(120, stats["estimatedActivitySeconds"])

        actions = [(step["questID"], step["kind"]) for step in route]
        self.assertEqual(1, actions.count((1, "pickup")))
        self.assertLess(actions.index((1, "objective")), actions.index((1, "turnin")))
        self.assertLess(actions.index((1, "turnin")), actions.index((3, "pickup")))
        self.assertEqual(len(route), len({step["routeKey"] for step in route}))

    def test_transport_distance_cache_preserves_directional_flight_costs(self):
        network = SOLVER.TravelNetwork({
            "transport": {
                "mapWise": {
                    "nodes": [
                        {"id": 1, "c": 0, "x": 0, "y": 0},
                        {"id": 2, "c": 1, "x": 0, "y": 0},
                    ],
                    "flights": {
                        "1": {"2": {"s": 10}},
                        "2": {"1": {"s": 30}},
                    },
                },
            },
        })
        first = {"c": 0, "x": 0, "y": 0}
        second = {"c": 1, "x": 0, "y": 0}

        self.assertEqual(20, network.distance(first, second))
        self.assertEqual(40, network.distance(second, first))

    def test_chunk_starts_from_the_previous_route_stop(self):
        first_route, _, _ = SOLVER.build_route(
            route_data(), chunk_index=0, chunk_size=3
        )
        route, _, stats = SOLVER.build_route(
            route_data(), chunk_index=1, chunk_size=3
        )
        start, end, chunk, origin = SOLVER.select_route_chunk(
            route, 1, 3, stats["origin"]
        )

        self.assertEqual((3, 6), (start, end))
        self.assertEqual(first_route[:3], route[:3])
        self.assertEqual(route[2]["point"], origin)
        self.assertEqual(route[3:6], chunk)

    def test_wide_window_admits_near_future_level_but_stages_later_level(self):
        data = route_data()
        data["questLogCapacity"] = 40
        data["tasks"] = [
            action(1, "pickup", "pickup", 1, [(90, 90)], required_level=1),
            action(1, "objective", "objective:1", 1, [(91, 90)], required_level=1),
            action(1, "turnin", "turnin", 1, [(92, 90)], required_level=1),
            action(2, "pickup", "pickup", 6, [(42, 66)], required_level=1),
            action(2, "turnin", "turnin", 6, [(43, 66)], required_level=1),
            action(3, "pickup", "pickup", 5, [(42, 66)], required_level=1),
            action(3, "turnin", "turnin", 5, [(43, 66)], required_level=1),
        ]

        route, _, stats = SOLVER.build_route(data, window_levels=5)

        positions = {
            step["routeKey"]: index for index, step in enumerate(route)
        }
        self.assertTrue(stats["routeComplete"])
        self.assertEqual(5, stats["windowLevels"])
        self.assertLess(
            positions["catalog:pickup:3:pickup"],
            positions["catalog:turnin:1:turnin"],
        )
        self.assertLess(
            positions["catalog:turnin:1:turnin"],
            positions["catalog:pickup:2:pickup"],
        )

    def test_deferred_lower_level_action_returns_after_higher_level_chain(self):
        data = route_data()
        data["questLogCapacity"] = 40
        data["chains"] = {"chain": {"links": [[1132, 1133]]}}
        data["tasks"] = [
            action(1133, "pickup", "pickup", 20, [(43, 66)], required_level=18),
            action(1133, "turnin", "turnin", 20, [(44, 66)], required_level=18),
            action(1132, "pickup", "pickup", 30, [(45, 66)], required_level=30),
            action(1132, "turnin", "turnin", 30, [(46, 66)], required_level=30),
        ]

        route, _, stats = SOLVER.build_route(data, window_levels=5)

        positions = {
            step["routeKey"]: index for index, step in enumerate(route)
        }
        self.assertTrue(stats["routeComplete"], stats["blockedTasks"])
        self.assertEqual(4, stats["routeCount"])
        self.assertLess(
            positions["catalog:turnin:1132:turnin"],
            positions["catalog:pickup:1133:pickup"],
        )
        self.assertEqual(
            sorted(step["rollingLevel"] for step in route),
            [step["rollingLevel"] for step in route],
        )


if __name__ == "__main__":
    unittest.main()
