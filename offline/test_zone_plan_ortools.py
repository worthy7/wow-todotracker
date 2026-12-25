import json
import math
import os
import tempfile
import unittest
from itertools import permutations
from pathlib import Path
from unittest.mock import patch

from offline.zone_plan_ortools import (
    ZonePlanProgressReporter,
    atomic_write_text,
    build_zone_profiles,
    collect_zone_actions,
    optimize_order,
    quest_prerequisite_groups,
    write_checkpoint,
    write_profiles,
)
from offline.zone_plan_solvers import (
    optimize_branch_and_bound,
    optimize_cp_sat,
    optimize_routing_model,
    order_satisfies_prerequisites,
    route_cost as route_cost_for_matrix,
)


def point(map_id, x, dungeon_id=None, dungeon_name=None):
    row = ["Azeroth", x, 0.5, map_id, x * 100, 50, "Target", "QuestieDB"]
    if dungeon_id is not None:
        row.extend([dungeon_id, dungeon_name])
    return row


def task(quest_id, kind, x, map_id=1, **metadata):
    return {
        "questID": quest_id,
        "title": f"Quest {quest_id}",
        "kind": kind,
        "actionKind": kind,
        "points": [point(map_id, x, metadata.get("dungeonID"),
                         metadata.get("dungeonName"))],
        **{
            key: value for key, value in metadata.items()
            if key not in {"dungeonID", "dungeonName"}
        },
    }


class ZonePlanOrtoolsTests(unittest.TestCase):
    def setUp(self):
        self.data = {
            "format": "ToDoTracker-offline-route-data",
            "query": {"sharedQuestPlan": True},
            "questPrerequisites": {},
            "maps": [
                {
                    "id": "Azeroth",
                    "continent": 0,
                    "worldBounds": [0, 100, 0, 100],
                },
                {
                    "id": "Kalimdor",
                    "continent": 1,
                    "worldBounds": [0, 100, 0, 100],
                },
            ],
            "zoneNames": {"1": "Forest", "2": "Desert"},
            "transport": {},
            "tasks": [
                task(1, "pickup", 0.9),
                task(1, "objective", 0.8, routeIdentity="goal:1",
                     objectiveIndex=3),
                task(1, "turnin", 0.7),
                task(2, "pickup", 0.2, map_id=2),
                task(2, "objective", 0.1, map_id=1,
                     routeIdentity="goal:1", objectiveIndex=1),
                task(3, "objective", 0.4, map_id=1,
                     routeIdentity="goal:1", objectiveIndex=1,
                     dungeonID=36, dungeonName="The Cavern"),
            ],
        }

    def test_builds_independent_map_and_dungeon_plans_with_live_action_keys(self):
        profiles = build_zone_profiles(self.data, seconds_per_zone=0.05)

        forest = profiles["byMapID"]["1"]
        desert = profiles["byMapID"]["2"]
        dungeon = profiles["byDungeonName"]["the cavern"]
        self.assertEqual("the cavern", profiles["byDungeonMapID"]["36"])
        self.assertEqual("1", profiles["byMapName"]["forest"])
        self.assertIn("quest-accept:1", forest["actions"])
        self.assertIn("quest-objective:1:goal:1", forest["actions"])
        self.assertIn("quest-objective:1:objective:3", forest["actions"])
        self.assertNotIn("quest-accept:2", forest["actions"],
                         "the pickup outside the zone is treated as acquired")
        self.assertIn("quest-accept:2", desert["actions"])
        self.assertNotIn("quest-objective:3:goal:1", forest["actions"],
                         "dungeon work is not assigned to its entrance map")
        self.assertIn("quest-objective:3:goal:1", dungeon["actions"])

        ranks = forest["actions"]
        self.assertLess(ranks["quest-accept:1"],
                        ranks["quest-objective:1:goal:1"])
        self.assertLess(ranks["quest-objective:1:goal:1"],
                        ranks["quest-turnin:1"])
        self.assertEqual(forest["actionCount"], len(forest["planSteps"]))
        self.assertEqual("Quest 1", forest["questTitles"]["1"])
        for rank, step in enumerate(forest["planSteps"], start=1):
            self.assertEqual(rank, ranks[step[0]])
            self.assertIsInstance(step[3], (int, float))
            self.assertIsInstance(step[4], (int, float))
            self.assertIsInstance(step[5], (int, float))

    def test_priority_area_is_scheduled_before_other_zone_searches(self):
        started = []

        build_zone_profiles(
            self.data,
            seconds_per_zone=0.05,
            parallel_zones=1,
            on_zone_started=lambda area_id, name, count:
                started.append(area_id),
            priority_areas=["map:2"],
        )

        self.assertEqual("map:2", started[0])

    def test_only_area_searches_requested_zone_and_keeps_other_profiles(self):
        started = []
        self.data["questPrerequisites"] = {
            "2": {
                "preQuestSingle": [2],
                "preQuestGroups": [],
                "chainPredecessors": [],
            },
        }
        saved_desert = {
            "name": "Desert",
            "actions": {"saved-action": 1},
            "actionCount": 1,
        }
        saved_dungeon = {
            "name": "The Cavern",
            "dungeonIDs": ["36"],
            "actions": {"saved-action": 1},
            "actionCount": 1,
        }
        profiles = build_zone_profiles(
            self.data,
            seconds_per_zone=0.05,
            parallel_zones=1,
            on_zone_started=lambda area_id, name, count:
                started.append(area_id),
            only_area="map:1",
            seed_profiles={
                "byMapID": {"2": saved_desert},
                "byDungeonName": {"the cavern": saved_dungeon},
            },
        )

        self.assertEqual(["map:1"], started)
        self.assertEqual(saved_desert, profiles["byMapID"]["2"])
        self.assertEqual(saved_dungeon, profiles["byDungeonName"]["the cavern"])

    def test_unknown_priority_area_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "map:999"):
            build_zone_profiles(
                self.data,
                priority_areas=["map:999"],
            )

    def test_unknown_only_area_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "map:999"):
            build_zone_profiles(self.data, only_area="map:999")

    def test_atomic_write_retries_transient_windows_replace_error(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "output.txt"
            original_replace = os.replace
            calls = 0

            def replace_with_transient_error(source, destination):
                nonlocal calls
                calls += 1
                if calls == 1:
                    raise PermissionError("target is temporarily in use")
                original_replace(source, destination)

            with patch(
                "offline.zone_plan_ortools.os.replace",
                side_effect=replace_with_transient_error,
            ):
                atomic_write_text(path, "published")

            self.assertEqual(2, calls)
            self.assertEqual("published\n", path.read_text(encoding="utf-8"))

    def test_collector_keeps_multiple_points_for_one_action_in_a_zone(self):
        self.data["tasks"].append(task(
            4, "objective", 0.45, routeIdentity="goal:2", objectiveIndex=4
        ))
        self.data["tasks"][-1]["points"].append(point(1, 0.55))

        by_map_id, _dungeons, _maps = collect_zone_actions(self.data)

        self.assertEqual(
            2,
            len(by_map_id["1"]["actions"]["quest-objective:4:goal:2"]["points"]),
        )

    def test_cp_sat_proves_optimum_and_publishes_only_improvements(self):
        coordinates = [(1, 0), (1, 1), (0, 1), (0.2, 0.2)]
        actions = [
            {
                "kind": "objective",
                "questID": index + 1,
                "actionOrder": index,
                "point": {"x": x, "y": y},
            }
            for index, (x, y) in enumerate(coordinates)
        ]
        origin = {"x": 0.0, "y": 0.0}
        distance = lambda left, right: math.hypot(
            left["x"] - right["x"], left["y"] - right["y"]
        )
        improvements = []

        result = optimize_order(
            actions,
            origin,
            distance,
            None,
            [],
            initial_order=[0, 2, 1, 3],
            on_improvement=lambda order, cost, bound, elapsed, count:
                improvements.append((order, cost, bound, elapsed, count)),
        )

        self.assertEqual("OPTIMAL", result.status)
        self.assertTrue(result.exact)
        self.assertLess(result.best_cost, result.initial_cost)
        self.assertTrue(improvements)
        costs = [improvement[1] for improvement in improvements]
        self.assertEqual(sorted(costs, reverse=True), costs)
        self.assertAlmostEqual(result.best_cost, costs[-1])

    def test_cp_sat_uses_free_start_open_path_without_return_leg(self):
        actions = [
            {
                "kind": "objective",
                "questID": index + 1,
                "point": {"x": x, "y": 0.0},
                "actionOrder": index,
            }
            for index, x in enumerate((0.0, 1.0, 3.0))
        ]
        reference_point = {"x": 100.0, "y": 0.0}
        distance = lambda left, right: abs(left["x"] - right["x"])

        result = optimize_order(
            actions,
            reference_point,
            distance,
            None,
            initial_order=[0, 1, 2],
        )

        self.assertEqual("OPTIMAL", result.status)
        self.assertAlmostEqual(3.0, result.initial_cost)
        self.assertAlmostEqual(3.0, result.best_cost)

    def test_branch_and_bound_matches_open_path_bruteforce_with_alternatives(self):
        costs = [
            [0, 2, 8, 7],
            [2, 0, 3, 7],
            [8, 3, 0, 1],
            [7, 7, 1, 0],
        ]
        dependencies = {(0, 2)}
        groups = [(((1,), (3,)), 2)]
        valid_orders = [
            order
            for order in permutations(range(4))
            if order_satisfies_prerequisites(
                list(order), 4, dependencies, groups
            )
        ]
        expected = min(
            route_cost_for_matrix(list(order), costs)
            for order in valid_orders
        )

        result = optimize_branch_and_bound(
            costs, dependencies, groups, [0, 1, 2, 3], None
        )

        self.assertEqual("OPTIMAL", result.status)
        self.assertTrue(result.exact)
        self.assertAlmostEqual(expected, result.best_cost)
        self.assertTrue(order_satisfies_prerequisites(
            result.order, 4, dependencies, groups
        ))

    def test_branch_and_bound_prioritizes_phases_without_restricting_routes(self):
        costs = [
            [0, 2, 1, 50],
            [50, 0, 8, 1],
            [50, 1, 0, 2],
            [50, 100, 50, 0],
        ]
        dependencies = {(0, 2), (2, 3)}
        action_kinds = ["pickup", "pickup", "objective", "turnin"]
        improvements = []
        valid_orders = [
            order
            for order in permutations(range(4))
            if order_satisfies_prerequisites(
                list(order), 4, dependencies, []
            )
        ]
        expected = min(
            route_cost_for_matrix(list(order), costs)
            for order in valid_orders
        )

        result = optimize_branch_and_bound(
            costs,
            dependencies,
            [],
            [0, 2, 3, 1],
            None,
            on_improvement=lambda order, _cost, _bound, _elapsed, _count:
                improvements.append(list(order)),
            action_kinds=action_kinds,
        )

        self.assertTrue(improvements)
        self.assertEqual(
            ["pickup", "pickup", "objective", "turnin"],
            [action_kinds[index] for index in improvements[0]],
        )
        self.assertEqual("OPTIMAL", result.status)
        self.assertAlmostEqual(expected, result.best_cost)
        self.assertEqual(
            ["pickup", "objective", "pickup", "turnin"],
            [action_kinds[index] for index in result.order],
        )

    def test_branch_and_bound_adopts_a_shared_incumbent(self):
        costs = [
            [0, 2, 8, 7],
            [2, 0, 3, 7],
            [8, 3, 0, 1],
            [7, 7, 1, 0],
        ]
        dependencies = {(0, 2)}
        groups = [(((1,), (3,)), 2)]
        shared_order = [0, 1, 2, 3]
        provider_calls = []

        def shared_incumbent():
            provider_calls.append(True)
            return shared_order

        result = optimize_branch_and_bound(
            costs,
            dependencies,
            groups,
            [3, 0, 1, 2],
            None,
            incumbent_provider=shared_incumbent,
        )

        self.assertTrue(provider_calls)
        self.assertLessEqual(result.best_cost, route_cost_for_matrix(
            shared_order, costs
        ))
        self.assertTrue(order_satisfies_prerequisites(
            result.order, 4, dependencies, groups
        ))

    def test_cp_sat_checks_shared_incumbent_against_its_lower_bound(self):
        costs = [
            [0, 2, 8, 7],
            [2, 0, 3, 7],
            [8, 3, 0, 1],
            [7, 7, 1, 0],
        ]
        dependencies = {(0, 2)}
        groups = [(((1,), (3,)), 2)]
        shared_order = [0, 1, 2, 3]
        provider_calls = []

        def shared_incumbent():
            provider_calls.append(True)
            return shared_order

        result = optimize_cp_sat(
            costs,
            dependencies,
            groups,
            [3, 0, 1, 2],
            1.0,
            incumbent_provider=shared_incumbent,
        )

        self.assertTrue(provider_calls)
        self.assertTrue(result.exact)
        self.assertAlmostEqual(
            route_cost_for_matrix(shared_order, costs), result.best_cost
        )

    def test_routing_model_returns_feasible_open_path_with_prerequisites(self):
        costs = [
            [0, 2, 8, 7],
            [2, 0, 3, 7],
            [8, 3, 0, 1],
            [7, 7, 1, 0],
        ]
        dependencies = {(0, 2)}
        groups = [(((1,), (3,)), 2)]
        improvements = []
        result = optimize_routing_model(
            costs,
            dependencies,
            groups,
            [3, 0, 1, 2],
            0.2,
            on_improvement=lambda order, cost, bound, elapsed, count:
                improvements.append((order, cost, bound, elapsed, count)),
        )

        self.assertFalse(result.exact)
        self.assertLess(result.best_cost, result.initial_cost)
        self.assertTrue(improvements)
        self.assertAlmostEqual(result.best_cost, improvements[-1][1])
        self.assertTrue(order_satisfies_prerequisites(
            result.order, 4, dependencies, groups
        ))

    def test_solver_race_records_each_backend_and_keeps_best_feasible_route(self):
        profiles = build_zone_profiles(
            self.data,
            seconds_per_zone=0.25,
            parallel_zones=1,
            only_area="map:1",
            solver_mode="race",
        )
        profile = profiles["byMapID"]["1"]

        self.assertEqual(
            {"cp-sat", "bnb", "routing"},
            set(profile["solverRuns"]),
        )
        self.assertIn(profile["solver"], {
            "OR-Tools CP-SAT",
            "Branch-and-bound",
            "OR-Tools RoutingModel",
            "Saved route",
            "Greedy seed",
        })
        self.assertEqual(profile["actionCount"], len(profile["planSteps"]))
        self.assertEqual(
            profile["actionCount"],
            len({step[0] for step in profile["planSteps"]}),
        )
        self.assertLessEqual(
            profile["estimatedWalkingSeconds"],
            profile["seedWalkingSeconds"],
        )
        if profile["optimalityProven"]:
            self.assertEqual("OPTIMAL", profile["solverStatus"])

    def test_optimal_checkpoint_skips_completed_zone_searches(self):
        with tempfile.TemporaryDirectory() as directory:
            output_path = Path(directory) / "ZonePlanProfiles.lua"
            checkpoint_path = Path(directory) / "checkpoint.json"

            def persist(profiles, _area_id, _area, _profile, _event):
                write_checkpoint(checkpoint_path, profiles)
                write_profiles(output_path, profiles)

            profiles = build_zone_profiles(
                self.data, on_profile_update=persist
            )
            checkpoint = json.loads(checkpoint_path.read_text(encoding="utf-8"))
            started = []
            resumed = build_zone_profiles(
                self.data,
                seed_profiles=checkpoint,
                on_zone_started=lambda area_id, name, count:
                    started.append((area_id, name, count)),
            )

            self.assertTrue(output_path.read_text(encoding="utf-8").startswith(
                "local _, ToDo = ..."
            ))
            self.assertFalse(output_path.with_name(
                output_path.name + ".tmp"
            ).exists())
            self.assertEqual([], started)
            self.assertEqual(
                "OPTIMAL", resumed["byMapID"]["1"]["solverStatus"]
            )
            self.assertTrue(resumed["byMapID"]["1"]["optimalityProven"])

    def test_progress_reporter_persists_improvement_timing_and_bounds(self):
        seed_profiles = {
            "byMapID": {
                "13": {
                    "improvements": 4,
                    "solverSearchSeconds": 30.0,
                },
            },
            "byDungeonName": {},
        }
        profiles = {
            "byMapID": {
                "13": {
                    "name": "Durotar",
                    "actionCount": 3,
                    "optimalityProven": False,
                    "estimatedWalkingSeconds": 100.0,
                    "bestBoundSeconds": 50.0,
                },
            },
            "byDungeonName": {},
        }

        with tempfile.TemporaryDirectory() as directory:
            progress_path = Path(directory) / "progress.json"
            reporter = ZonePlanProgressReporter(
                progress_path, 2, None, seed_profiles
            )
            reporter.update_profiles(profiles, None, None, None, "checkpoint")
            reporter.zone_started("map:13", "Durotar", 3)
            first = reporter.update_profiles(
                profiles,
                "map:13",
                "Durotar",
                {
                    "actionCount": 3,
                    "estimatedWalkingSeconds": 99.0,
                    "bestBoundSeconds": 50.0,
                    "solverSearchSeconds": 10.0,
                },
                "improvement",
            )
            second = reporter.update_profiles(
                profiles,
                "map:13",
                "Durotar",
                {
                    "actionCount": 3,
                    "estimatedWalkingSeconds": 95.0,
                    "bestBoundSeconds": 52.0,
                    "solverSearchSeconds": 21.5,
                },
                "improvement",
            )
            reporter.update_profiles(
                profiles,
                "map:13",
                "Durotar",
                {
                    "actionCount": 3,
                    "estimatedWalkingSeconds": 95.0,
                    "bestBoundSeconds": 52.0,
                    "solverSearchSeconds": 22.0,
                    "solverStatus": "FEASIBLE",
                    "optimalityProven": False,
                },
                "completed",
            )
            reporter.finish(stopped=False)

            progress = json.loads(progress_path.read_text(encoding="utf-8"))

        self.assertEqual(10.0, first["solverElapsedSeconds"])
        self.assertEqual(1.0, first["walkingSecondsSaved"])
        self.assertEqual(11.5, second["delaySincePreviousSeconds"])
        self.assertEqual(4.0, second["walkingSecondsSaved"])
        self.assertEqual("FINISHED", progress["status"])
        self.assertEqual(4, progress["zones"]["map:13"]["previousRunImprovements"])
        self.assertEqual(2, progress["zones"]["map:13"]["improvementsThisRun"])
        self.assertEqual(11.5, progress["zones"]["map:13"]["lastImprovementDelaySeconds"])
        self.assertEqual("run-finished", progress["events"][-1]["type"])

    def test_in_zone_quest_chain_precedes_dependent_pickup(self):
        self.data["tasks"] = [
            task(10, "pickup", 0.1),
            task(10, "objective", 0.1, routeIdentity="goal:1",
                 objectiveIndex=1),
            task(10, "turnin", 0.1),
            task(20, "pickup", 0.12),
            task(20, "objective", 0.12, routeIdentity="goal:1",
                 objectiveIndex=1),
            task(20, "turnin", 0.12),
            task(30, "pickup", 0.14),
            task(30, "objective", 0.14, routeIdentity="goal:1",
                 objectiveIndex=1),
            task(30, "turnin", 0.14),
        ]
        self.data["questPrerequisites"] = {
            "10": {"preQuestSingle": [], "preQuestGroups": [],
                   "chainPredecessors": []},
            "20": {"preQuestSingle": [10], "preQuestGroups": [],
                   "chainPredecessors": []},
            "30": {"preQuestSingle": [999], "preQuestGroups": [],
                   "chainPredecessors": [10]},
        }

        forest = build_zone_profiles(
            self.data, seconds_per_zone=0.05
        )["byMapID"]["1"]
        ranks = forest["actions"]

        self.assertLess(
            ranks["quest-turnin:10"],
            ranks["quest-accept:20"],
            "an in-zone prerequisite quest must be completed before pickup",
        )
        self.assertIn(
            "quest-accept:30",
            ranks,
            "an out-of-zone prerequisite is treated as already satisfied",
        )
        self.assertLess(
            ranks["quest-turnin:10"],
            ranks["quest-accept:30"],
            "an in-zone next-quest-chain predecessor must be completed first",
        )

    def test_quest_prerequisite_alternatives_remain_disjunctive(self):
        self.data["tasks"] = []
        for quest_id, x in ((10, 0.1), (11, 0.9), (20, 0.12)):
            self.data["tasks"].extend([
                task(quest_id, "pickup", x),
                task(quest_id, "objective", x, routeIdentity="goal:1",
                     objectiveIndex=1),
                task(quest_id, "turnin", x),
            ])
        self.data["questPrerequisites"] = {
            "10": {"preQuestSingle": [], "preQuestGroups": [],
                   "chainPredecessors": []},
            "11": {"preQuestSingle": [], "preQuestGroups": [],
                   "chainPredecessors": []},
            "20": {"preQuestSingle": [10, 11], "preQuestGroups": [],
                   "chainPredecessors": []},
        }

        ranks = build_zone_profiles(
            self.data, seconds_per_zone=0.05
        )["byMapID"]["1"]["actions"]
        prerequisite_ranks = (
            ranks["quest-turnin:10"], ranks["quest-turnin:11"]
        )
        successor_pickup = ranks["quest-accept:20"]

        self.assertLess(min(prerequisite_ranks), successor_pickup)
        self.assertGreater(
            max(prerequisite_ranks),
            successor_pickup,
            "only one alternative prerequisite needs to precede the pickup",
        )

    def test_group_prerequisites_keep_local_requirements_and_assume_external_ones(self):
        actions = [
            {"questID": 10, "kind": "turnin"},
            {"questID": 11, "kind": "turnin"},
            {"questID": 20, "kind": "turnin"},
            {"questID": 30, "kind": "pickup"},
        ]
        groups = quest_prerequisite_groups(actions, {
            "30": {
                "preQuestSingle": [],
                "preQuestGroups": [[10, 11], [20], [999]],
                "chainPredecessors": [],
            },
        })

        self.assertEqual([(((0,), (1,)), 3), (((2,),), 3)], groups)

    def test_local_prerequisite_without_handin_requires_all_mapped_actions(self):
        actions = [
            {"questID": 10, "kind": "pickup"},
            {"questID": 10, "kind": "objective"},
            {"questID": 20, "kind": "pickup"},
        ]
        groups = quest_prerequisite_groups(actions, {
            "20": {
                "preQuestSingle": [10],
                "preQuestGroups": [],
                "chainPredecessors": [],
            },
        })

        self.assertEqual([(((0, 1),), 2)], groups)


if __name__ == "__main__":
    unittest.main()
