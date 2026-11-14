"""Thin Python launcher for the Lua test suite."""

from pathlib import Path
import argparse
import sys


def main() -> int:
    parser = argparse.ArgumentParser(description="Run the ToDoTracker Lua test suite.")
    parser.add_argument(
        "--fakewow-state",
        type=Path,
        help="load an encoded FakeWoW state export from a text file",
    )
    arguments = parser.parse_args()

    state_export = None
    if arguments.fakewow_state is not None:
        try:
            state_export = arguments.fakewow_state.read_text(encoding="utf-8").strip()
        except OSError as exc:
            print(f"Could not read FakeWoW state export: {exc}", file=sys.stderr)
            return 2
        if not state_export:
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

    tests_dir = Path(__file__).resolve().parent
    addon_dir = tests_dir.parent
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.globals().TESTS_DIR = str(tests_dir)
    lua.globals().ADDON_DIR = str(addon_dir)
    lua.globals().FAKEWOW_STATE_EXPORT = state_export

    try:
        lua.execute("dofile(TESTS_DIR .. '\\\\run.lua')")
    except Exception as exc:
        print("Lua test run failed:", file=sys.stderr)
        print(exc, file=sys.stderr)
        return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
