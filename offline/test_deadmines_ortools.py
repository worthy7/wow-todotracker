import unittest

import deadmines_ortools as solver
import deadmines_cp_sat as cp_sat_solver


def action(route_key, quest_id, kind, x):
    return {
        "routeKey": route_key,
        "questID": quest_id,
        "kind": kind,
        "task": route_key,
        "serviceSeconds": 0,
        "point": {"c": 0, "x": x, "y": 0, "zone": "Westfall"},
    }


def model_data():
    nodes = [
        action("q1:pickup", 1, "availableQuest", 1),
        action("q1:turnin", 1, "turnin", 2),
        action("q2:pickup", 2, "availableQuest", 3),
        action("q2:turnin", 2, "turnin", 4),
        action("q3:pickup", 3, "availableQuest", 5),
        action("q3:turnin", 3, "turnin", 6),
    ]
    size = len(nodes) + 2
    travel = [[0 if row == column else 1 for column in range(size)]
              for row in range(size)]
    travel[-1] = [0] * size
    for row in travel:
        row[-1] = 0
    return {
        "format": solver.FORMAT,
        "origin": {"c": 0, "x": 0, "y": 0},
        "questLogCapacity": 2,
        "nodes": nodes,
        "travelSeconds": travel,
        "precedence": [
            {"before": "q1:pickup", "after": "q1:turnin"},
            {"before": "q2:pickup", "after": "q2:turnin"},
            {"before": "q3:pickup", "after": "q3:turnin"},
        ],
        "precedenceAny": [{
            "before": ["q1:turnin", "q2:turnin"],
            "after": "q3:pickup",
        }],
    }


class DeadminesOrToolsTests(unittest.TestCase):
    def test_builds_viewer_job_and_respects_alternative_prerequisite(self):
        job = solver.solve(model_data(), time_limit=2)
        steps = job["best"]["steps"]
        positions = {step["routeKey"]: index for index, step in enumerate(steps)}

        self.assertEqual(1, job["schemaVersion"])
        self.assertEqual(6, job["best"]["stopCount"])
        self.assertFalse(job["best"]["exact"])
        self.assertLess(positions["q1:pickup"], positions["q1:turnin"])
        self.assertLess(positions["q2:pickup"], positions["q2:turnin"])
        self.assertLess(positions["q3:pickup"], positions["q3:turnin"])
        self.assertTrue(
            positions["q1:turnin"] < positions["q3:pickup"]
            or positions["q2:turnin"] < positions["q3:pickup"]
        )
        self.assertLessEqual(job["best"]["peakActiveQuests"], 2)

    def test_cp_sat_proves_small_route_optimal(self):
        result = cp_sat_solver.solve(model_data(), time_limit=5)

        self.assertEqual("done", result["status"])
        self.assertEqual("OPTIMAL", result["solverStatus"])
        self.assertTrue(result["exact"])
        self.assertEqual(6, result["actionCount"])
        self.assertEqual(6, result["objectiveTravelSeconds"])
        self.assertEqual(6, len(result["routeKeys"]))
        self.assertEqual(6, result["best"]["stopCount"])
        self.assertEqual(6, len(result["best"]["steps"]))

    def test_cp_sat_ignores_quest_log_capacity_for_frozen_task_set(self):
        data = model_data()
        data["precedence"] = []
        data["precedenceAny"] = []
        keys = ["q1:pickup", "q2:pickup", "q3:pickup"]

        result = cp_sat_solver.solve(data, time_limit=5, required_route_keys=keys)

        self.assertEqual("done", result["status"])
        self.assertEqual("OPTIMAL", result["solverStatus"])
        self.assertEqual(3, result["actionCount"])
        self.assertEqual(3, result["peakActiveQuests"])


if __name__ == "__main__":
    unittest.main()
