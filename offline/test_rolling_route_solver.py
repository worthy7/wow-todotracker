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


if __name__ == "__main__":
    unittest.main()
