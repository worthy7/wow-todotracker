"""Run the unified ToDoTracker Lua test suite."""

from __future__ import annotations

import argparse
import base64
import json
import re
import subprocess
import sys
import zlib
from pathlib import Path
from typing import Any

from questie_db_test_support import CborDecoder


def report_saved_route(result: dict[str, Any]) -> bool:
    summary = result.get("summary", {})
    unmapped = result.get("unmapped")
    if not isinstance(unmapped, list):
        return False
    print(
        "Saved route evidence: "
        f"{summary.get('orderedObjectiveTaskCount', 0)} mapped objective tasks "
        "were ordered; "
        f"{summary.get('finalRouteObjectiveTaskCount', 0)} remain in the final route; "
        f"{summary.get('unmappedObjectiveTaskCount', 0)} objective tasks are unmapped "
        f"({summary.get('unmappedTaskCount', 0)} unmapped tasks total)."
    )
    by_source = summary.get("unmappedBySource", {})
    if isinstance(by_source, dict):
        for source, count in sorted(by_source.items()):
            print(f"  {source}: {count}")
    for group in unmapped:
        if not isinstance(group, dict):
            continue
        title = group.get("title", "Unmapped tasks")
        for item in group.get("items", []):
            if isinstance(item, dict):
                print(
                    f"  [{title}] {item.get('title', 'Unknown task')}: "
                    f"{item.get('reason', 'No mapping reason was provided.')}"
                )
    return (
        summary.get("orderedObjectiveTaskCount", 0) > 0
        and summary.get("unmappedTaskCount", 0) > 0
        and summary.get("unmappedObjectiveTaskCount", 0) > 0
    )


def run_saved_route_regression(tests_dir: Path) -> bool:
    command = [
        sys.executable,
        str(tests_dir / "route_cli.py"),
        "--test-state",
        "v2_obres_issue",
    ]
    try:
        completed = subprocess.run(
            command,
            cwd=tests_dir.parent,
            capture_output=True,
            text=True,
            check=False,
            timeout=180,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        print(f"Saved route regression could not run: {exc}", file=sys.stderr)
        return False

    try:
        result = json.loads(completed.stdout)
    except json.JSONDecodeError as exc:
        print("Saved route regression did not return valid route JSON.", file=sys.stderr)
        if completed.stderr:
            print(completed.stderr, file=sys.stderr)
        print(exc, file=sys.stderr)
        return False

    summary = result.get("summary")
    if not isinstance(summary, dict):
        print("Saved route regression did not return a route summary.", file=sys.stderr)
        return False
    status = summary.get("status")
    message = summary.get("statusMessage")
    if status == "rebuilt" and isinstance(message, str) \
            and "The selected goal plan is reached." in message:
        if summary.get("finalRouteObjectiveTaskCount", 0) <= 0:
            print("Saved route reached its goal without any mapped objective tasks.", file=sys.stderr)
            return False
        if not report_saved_route(result):
            print("Saved route omitted mapped-objective or unmapped-task evidence.", file=sys.stderr)
            return False
        print("Saved route regression v2_obres_issue: goal reached.")
        return True

    expected_failure = (
        status == "failed"
        and isinstance(message, str)
        and "could not verify the level goal" in message
        and "reaching level 44 still requires" in message
        and "available-quest starter data is unavailable" in message
        and len(message) < 1000
    )
    if expected_failure:
        if not report_saved_route(result):
            print("Saved route omitted mapped-objective or unmapped-task evidence.", file=sys.stderr)
            return False
        print("Saved route regression v2_obres_issue: incomplete discovery reported clearly.")
        return True

    print(
        "Saved route regression did not reach the goal or report the expected "
        "incomplete-discovery condition.",
        file=sys.stderr,
    )
    if completed.stderr:
        print(completed.stderr, file=sys.stderr)
    print(json.dumps(summary, indent=2, ensure_ascii=False), file=sys.stderr)
    return False


def main() -> int:
    parser = argparse.ArgumentParser(description="Run the ToDoTracker Lua test suite.")
    parser.add_argument(
        "--fakewow-state",
        type=Path,
        help="make an encoded FakeWoW state export available to its focused test",
    )
    arguments = parser.parse_args()

    tests_dir = Path(__file__).resolve().parent
    addon_dir = tests_dir.parent
    addons_dir = addon_dir.parent
    questie_db_dir = addons_dir / "QuestieDB"
    mapwise_dir = addons_dir / "MapWise"

    try:
        state_exports = json.loads(
            (tests_dir / "test_states.json").read_text(encoding="utf-8")
        )
    except OSError as exc:
        print(f"Could not read named test states: {exc}", file=sys.stderr)
        return 2
    except json.JSONDecodeError as exc:
        print(f"Named test states are not valid JSON: {exc}", file=sys.stderr)
        return 2
    if not isinstance(state_exports, dict) or any(
        not isinstance(name, str) or not isinstance(value, str)
        for name, value in state_exports.items()
    ):
        print("Named test states must be a JSON object of string exports.", file=sys.stderr)
        return 2
    state_exports = {name: value.strip() for name, value in state_exports.items()}

    external_export = None
    if arguments.fakewow_state is not None:
        try:
            external_export = arguments.fakewow_state.read_text(encoding="utf-8").strip()
        except OSError as exc:
            print(f"Could not read FakeWoW state export: {exc}", file=sys.stderr)
            return 2
        if not external_export:
            print("FakeWoW state export file is empty.", file=sys.stderr)
            return 2

    try:
        from lupa.lua51 import LuaRuntime
    except ImportError as exc:
        print(
            "Lupa is required to run the Lua tests. Install it with "
            "`python -m pip install -r requirements-test.txt`.",
            file=sys.stderr,
        )
        print(exc, file=sys.stderr)
        return 2

    questie_db_toc = questie_db_dir / "QuestieDB_Forever.toc"
    try:
        metadata: dict[str, str] = {}
        with questie_db_toc.open(encoding="utf-8") as toc:
            for line in toc:
                match = re.match(r"## ([^:]+):\s*(.*)", line.rstrip("\r\n"))
                if match:
                    metadata[match.group(1)] = match.group(2)
    except OSError as exc:
        print(
            f"Could not load QuestieDB metadata from {questie_db_toc}: {exc}",
            file=sys.stderr,
        )
        return 2

    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.globals().TESTS_DIR = str(tests_dir)
    lua.globals().ADDON_DIR = str(addon_dir)
    lua.globals().QUESTIE_DB_DIR = str(questie_db_dir)
    lua.globals().MAPWISE_DIR = str(mapwise_dir)
    lua.globals().FAKEWOW_STATE_EXPORT = external_export

    lua_state_exports = lua.table()
    for name, value in state_exports.items():
        if not value:
            print(f"Named test state {name!r} is empty.", file=sys.stderr)
            return 2
        lua_state_exports[name] = value
    lua.globals().TEST_STATE_EXPORTS = lua_state_exports

    blobs: dict[str, bytes] = {}
    blob_sequence = 0

    def save_blob(value: bytes) -> str:
        nonlocal blob_sequence
        blob_sequence += 1
        token = f"questiedb-blob-{blob_sequence}"
        blobs[token] = value
        return token

    def decode_base64(value: str) -> str:
        encoded = value.encode("ascii")
        return save_blob(base64.b64decode(encoded + b"=" * (-len(encoded) % 4)))

    def decompress(value: str, _method: int) -> str:
        return save_blob(zlib.decompress(blobs[value]))

    def to_lua(value: Any) -> Any:
        if isinstance(value, bytes):
            return value.decode("utf-8", errors="replace")
        if isinstance(value, list):
            table = lua.table()
            for index, item in enumerate(value, 1):
                converted = to_lua(item)
                if converted is not None:
                    table[index] = converted
            return table
        if isinstance(value, dict):
            table = lua.table()
            for key, item in value.items():
                converted_key = to_lua(key)
                converted_item = to_lua(item)
                if converted_key is not None and converted_item is not None:
                    table[converted_key] = converted_item
            return table
        return value

    def deserialize(value: str) -> Any:
        return to_lua(CborDecoder(blobs[value]).read())

    def get_metadata(addon_name: str, key: str) -> str | None:
        if addon_name != "QuestieDB":
            raise ValueError(f"unexpected metadata addon {addon_name!r}")
        return metadata.get(key)

    lua.globals().questie_db_decode_base64 = decode_base64
    lua.globals().questie_db_decompress = decompress
    lua.globals().questie_db_deserialize = deserialize
    lua.globals().questie_db_get_metadata = get_metadata

    try:
        lua.execute("dofile(TESTS_DIR .. '\\\\run.lua')")
    except Exception as exc:
        print("Lua test run failed:", file=sys.stderr)
        print(exc, file=sys.stderr)
        return 1

    return 0 if run_saved_route_regression(tests_dir) else 1


if __name__ == "__main__":
    raise SystemExit(main())
