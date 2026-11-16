"""Build a ToDoTracker route offline from an exported FakeWoW state."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any


ARRAY_TABLE_KEYS = {
    "goals",
    "items",
    "objectives",
    "points",
    "route",
    "stages",
    "targets",
    "unmapped",
}


def to_lua(value: Any, lua: Any) -> Any:
    if isinstance(value, list):
        table = lua.table()
        for index, item in enumerate(value, 1):
            if item is not None:
                table[index] = to_lua(item, lua)
        return table
    if isinstance(value, dict):
        table = lua.table()
        for key, item in value.items():
            if item is not None:
                table[to_lua(key, lua)] = to_lua(item, lua)
        return table
    return value


def from_lua(value: Any, lua_type: Any, path: str = "$", key_hint: str = "") -> Any:
    if value is None or isinstance(value, (str, bool, int, float)):
        return value
    if lua_type(value) != "table":
        raise TypeError(f"route output contains unsupported Lua value at {path}: {lua_type(value)}")

    keys = list(value.keys())
    numeric_keys = bool(keys) and all(
        isinstance(key, (int, float))
        and int(key) == key
        and int(key) >= 1
        for key in keys
    )
    is_numeric_array = numeric_keys and sorted(int(key) for key in keys) == list(
        range(1, max(int(key) for key in keys) + 1)
    )
    if key_hint in ARRAY_TABLE_KEYS or is_numeric_array:
        indices = sorted(int(key) for key in keys)
        if key_hint in ARRAY_TABLE_KEYS and indices \
                and indices != list(range(1, indices[-1] + 1)):
            raise TypeError(f"route output contains a sparse array at {path}")
        return [
            from_lua(value[index], lua_type, f"{path}[{index}]", key_hint="")
            for index in indices
        ]

    result: dict[str, Any] = {}
    for key in keys:
        if isinstance(key, (str, int, float, bool)):
            json_key = str(key)
        else:
            raise TypeError(f"route output has unsupported object key at {path}")
        result[json_key] = from_lua(
            value[key],
            lua_type,
            f"{path}.{json_key}",
            key_hint=json_key,
        )
    return result


def load_state(arguments: argparse.Namespace) -> str:
    if arguments.state is not None:
        state = arguments.state.strip()
    elif arguments.test_state is not None:
        states_path = Path(__file__).with_name("test_states.json")
        try:
            states = json.loads(states_path.read_text(encoding="utf-8"))
        except OSError as exc:
            raise ValueError(f"could not read named test states: {exc}") from exc
        except json.JSONDecodeError as exc:
            raise ValueError(f"named test states are not valid JSON: {exc}") from exc
        if not isinstance(states, dict):
            raise ValueError("named test states must be a JSON object.")
        state = states.get(arguments.test_state)
        if not isinstance(state, str):
            raise ValueError(
                f"named test state {arguments.test_state!r} was not found or is not a string."
            )
        state = state.strip()
    else:
        try:
            state = arguments.state_file.read_text(encoding="utf-8").strip()
        except OSError as exc:
            raise ValueError(f"could not read FakeWoW state export: {exc}") from exc
    if not state:
        raise ValueError("FakeWoW state export is empty.")
    return state


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Build the production ToDoTracker route from a TTFW game-state export."
    )
    state_group = parser.add_mutually_exclusive_group(required=True)
    state_group.add_argument("--state", help="encoded TTFW1/TTFW2 state string")
    state_group.add_argument("--state-file", type=Path, help="file containing an encoded state")
    state_group.add_argument(
        "--test-state",
        help="name of a state in tests/test_states.json",
    )
    parser.add_argument(
        "--settings-file",
        type=Path,
        help="optional JSON file containing FlowUpPlannerDB route settings",
    )
    parser.add_argument(
        "--output",
        type=Path,
        help="write JSON to this file instead of stdout",
    )
    arguments = parser.parse_args()

    try:
        state_export = load_state(arguments)
    except ValueError as exc:
        print(exc, file=sys.stderr)
        return 2

    settings = None
    if arguments.settings_file is not None:
        try:
            settings = json.loads(arguments.settings_file.read_text(encoding="utf-8"))
        except OSError as exc:
            print(f"Could not read settings file: {exc}", file=sys.stderr)
            return 2
        except json.JSONDecodeError as exc:
            print(f"Settings file is not valid JSON: {exc}", file=sys.stderr)
            return 2
        if not isinstance(settings, dict):
            print("Settings JSON must be an object.", file=sys.stderr)
            return 2

    try:
        from lupa.lua51 import LuaRuntime, lua_type
    except ImportError as exc:
        print(
            "Lupa is required. Install it with "
            "`python -m pip install -r requirements-test.txt`.",
            file=sys.stderr,
        )
        print(exc, file=sys.stderr)
        return 2

    try:
        from questie_db_test_support import CborDecoder
    except ImportError as exc:
        print(f"Could not load the offline QuestieDB decoder: {exc}", file=sys.stderr)
        return 2

    tests_dir = Path(__file__).resolve().parent
    addon_dir = tests_dir.parent
    addons_dir = addon_dir.parent
    questie_db_dir = addons_dir / "QuestieDB"
    questie_db_toc = questie_db_dir / "QuestieDB_Forever.toc"
    mapwise_dir = addons_dir / "MapWise"
    if not questie_db_toc.is_file():
        print(f"QuestieDB data is unavailable: {questie_db_toc}", file=sys.stderr)
        return 2
    if not (mapwise_dir / "MapWise.toc").is_file():
        print(f"MapWise data is unavailable: {mapwise_dir}", file=sys.stderr)
        return 2

    metadata: dict[str, str] = {}
    with questie_db_toc.open(encoding="utf-8") as toc:
        for line in toc:
            parts = line.rstrip("\r\n").split(":", 1)
            if len(parts) == 2 and parts[0].startswith("## "):
                metadata[parts[0][3:]] = parts[1].strip()

    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.globals().TESTS_DIR = str(tests_dir)
    lua.globals().ADDON_DIR = str(addon_dir)
    lua.globals().QUESTIE_DB_DIR = str(questie_db_dir)
    lua.globals().MAPWISE_DIR = str(mapwise_dir)
    lua.globals().QUESTIE_DB_METADATA = to_lua(metadata, lua)
    lua.globals().ROUTE_STATE_EXPORT = state_export
    lua.globals().ROUTE_SETTINGS = to_lua(settings, lua) if settings is not None else None

    blobs: dict[str, bytes] = {}
    blob_sequence = 0

    def save_blob(value: bytes) -> str:
        nonlocal blob_sequence
        blob_sequence += 1
        token = f"questiedb-blob-{blob_sequence}"
        blobs[token] = value
        return token

    def decode_base64(value: str) -> str:
        import base64

        encoded = value.encode("ascii")
        return save_blob(base64.b64decode(encoded + b"=" * (-len(encoded) % 4)))

    def decompress(value: str, _method: int) -> str:
        import zlib

        return save_blob(zlib.decompress(blobs[value]))

    def deserialize(value: str) -> Any:
        return to_lua(CborDecoder(blobs[value]).read(), lua)

    lua.globals().questie_db_decode_base64 = decode_base64
    lua.globals().questie_db_decompress = decompress
    lua.globals().questie_db_deserialize = deserialize

    try:
        lua.execute("dofile(TESTS_DIR .. '\\\\route_cli.lua')")
        snapshot = lua.globals().ROUTE_SNAPSHOT
        state = lua.globals().ROUTE_INPUT_STATE
        decoded_state = from_lua(state, lua_type, "$.input.state")
        settings_source = (
            "settings-file"
            if arguments.settings_file is not None
            else "state-export"
            if isinstance(decoded_state.get("plannerSettings"), dict)
            else "defaults"
        )
        result = {
            "formatVersion": 1,
            "input": {
                "format": state_export.split(":", 1)[0],
                "state": decoded_state,
            },
            "summary": from_lua(snapshot["summary"], lua_type, "$.summary"),
            "tasks": from_lua(snapshot["route"], lua_type, "$.tasks", key_hint="route"),
            "unmapped": from_lua(
                snapshot["unmapped"], lua_type, "$.unmapped", key_hint="unmapped"
            ),
            "settings": from_lua(snapshot["settings"], lua_type, "$.settings"),
            "settingsSource": settings_source,
        }
        unmapped_tasks = []
        for group in result["unmapped"]:
            for item in group.get("items", []):
                unmapped_tasks.append({
                    "source": group.get("title"),
                    "reason": item.get("reason"),
                    "task": item.get("task"),
                })
        result["unmappedTasks"] = unmapped_tasks
        result["summary"]["status"] = snapshot["status"]
        result["summary"]["statusMessage"] = snapshot["message"]
        result["summary"]["unmappedTaskCount"] = len(unmapped_tasks)
        output = json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False) + "\n"
    except Exception as exc:
        print(f"Route analysis failed: {exc}", file=sys.stderr)
        return 1

    if arguments.output is None:
        sys.stdout.write(output)
    else:
        try:
            arguments.output.write_text(output, encoding="utf-8", newline="\n")
        except OSError as exc:
            print(f"Could not write route JSON: {exc}", file=sys.stderr)
            return 2
        print(
            f"Wrote {result['summary']['routeTaskCount']} tasks and "
            f"{result['summary']['unmappedTaskCount']} unmapped tasks to {arguments.output}.",
            file=sys.stderr,
        )
    if result["summary"]["status"] == "failed":
        print(
            "Route build failed: "
            + str(result["summary"].get("statusMessage") or "no failure detail was provided."),
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
