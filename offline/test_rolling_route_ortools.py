import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from offline.rolling_route_ortools import (
    PROFILE,
    load_resume_route,
    optimize_segment,
    route_precedence,
    save_job,
    solve,
    validate_route,
)


class LineNetwork:
    def distance(self, left, right):
        return abs(left["x"] - right["x"])


def step(key, quest_id, kind, x):
    point = {"c": 0, "x": x, "y": 0}
    return {
        "routeKey": key,
        "questID": quest_id,
        "kind": kind,
        "rollingLevel": 1,
        "point": point,
        "estimatedTravelSeconds": 0,
        "estimatedTaskSeconds": 0,
        "estimatedTotalSeconds": 0,
    }


class RollingRouteOrtoolsTests(unittest.TestCase):
    def test_resume_loads_only_matching_complete_catalog_route(self):
        data = {
            "maps": [
                {"id": 1, "continent": 0, "worldBounds": [0, 1, 0, 1]},
            ],
            "tasks": [
                {"questID": 7, "kind": "pickup", "points": [[1, 0.1, 0.2, 1]]},
                {"questID": 7, "kind": "turnin", "points": [[1, 0.3, 0.4, 1]]},
            ],
        }
        route = [
            step("catalog:pickup:7:pickup", 7, "pickup", 0.2),
            step("catalog:turnin:7:turnin", 7, "turnin", 0.4),
        ]
        job = {
            "profile": PROFILE,
            "startedAt": "2026-01-01T00:00:00Z",
            "progressDetails": {
                "routeComplete": True,
                "windowLevels": 5,
                "cycle": 88,
            },
            "best": {
                "routeComplete": True,
                "steps": route,
                "origin": {"c": 0, "x": 0, "y": 0},
                "solverElapsedSeconds": 123.5,
            },
        }
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "job.json"
            save_job(path, job)

            resumed = load_resume_route(data, path, window_levels=5)

            self.assertEqual(route, resumed[0])
            self.assertEqual(2, resumed[2])
            self.assertEqual(88, resumed[3])
            self.assertEqual("2026-01-01T00:00:00Z", resumed[4])
            self.assertEqual(123.5, resumed[5])
            with self.assertRaisesRegex(ValueError, "different level window"):
                load_resume_route(data, path, window_levels=3)

    def test_resume_runs_a_cycle_without_rebuilding_seed_stats(self):
        data = {
            "maps": [
                {"id": 1, "continent": 0, "worldBounds": [0, 1, 0, 1]},
            ],
            "tasks": [
                {"questID": 7, "kind": "pickup", "points": [[1, 0.1, 0.2, 1]]},
                {"questID": 7, "kind": "turnin", "points": [[1, 0.3, 0.4, 1]]},
            ],
        }
        route = [
            step("catalog:pickup:7:pickup", 7, "pickup", 0.2),
            step("catalog:turnin:7:turnin", 7, "turnin", 0.4),
        ]
        job = {
            "profile": PROFILE,
            "startedAt": "2026-01-01T00:00:00Z",
            "progressDetails": {
                "routeComplete": True,
                "windowLevels": 5,
                "cycle": 88,
            },
            "best": {
                "routeComplete": True,
                "steps": route,
                "origin": {"c": 0, "x": 0, "y": 0},
                "solverElapsedSeconds": 123.5,
            },
        }
        with tempfile.TemporaryDirectory() as temporary:
            input_path = Path(temporary) / "catalog.json"
            output_path = Path(temporary) / "job.json"
            stop_path = Path(temporary) / "job.stop"
            input_path.write_text(json.dumps(data), encoding="utf-8")
            save_job(output_path, job)

            with patch(
                "offline.rolling_route_ortools.optimize_segment",
                return_value={"improved": False},
            ):
                result = solve(
                    input_path,
                    output_path,
                    stop_path,
                    segment_size=100,
                    segment_seconds=1,
                    window_levels=5,
                    progress_interval=1,
                    max_cycles=1,
                    resume=True,
                )

        self.assertEqual("done", result["status"])
        self.assertEqual(89, result["progressDetails"]["cycle"])
        self.assertEqual(2, result["best"]["stopCount"])

    def test_segment_search_keeps_prerequisites_capacity_and_level_stage(self):
        route = [
            step("a-pickup", 1, "pickup", 10),
            step("a-turnin", 1, "turnin", 20),
            step("b-pickup", 2, "pickup", 1),
            step("b-turnin", 2, "turnin", 2),
            step("turnin-only", 3, "turnin", 5),
        ]
        dependencies = route_precedence(route)

        result = optimize_segment(
            route,
            LineNetwork(),
            {"c": 0, "x": 0, "y": 0},
            capacity=2,
            start=0,
            end=len(route),
            dependencies=dependencies,
            time_limit=1,
        )

        self.assertEqual(43, result["travelSecondsBefore"])
        self.assertLessEqual(
            result["travelSecondsAfter"], result["travelSecondsBefore"]
        )
        self.assertLessEqual(validate_route(route, dependencies, capacity=2), 2)
        self.assertTrue(all(step["rollingLevel"] == 1 for step in route))


if __name__ == "__main__":
    unittest.main()
