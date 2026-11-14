"""Run real quest regressions against the installed addon sources."""

from __future__ import annotations

import base64
import re
import struct
import sys
import zlib
from pathlib import Path
from typing import Any


class CborDecoder:
    def __init__(self, value: bytes) -> None:
        self.value = value
        self.offset = 0

    def _take(self, size: int) -> bytes:
        end = self.offset + size
        if end > len(self.value):
            raise ValueError("truncated CBOR value")
        result = self.value[self.offset:end]
        self.offset = end
        return result

    def _argument(self, additional: int) -> int:
        if additional < 24:
            return additional
        sizes = {24: 1, 25: 2, 26: 4, 27: 8}
        if additional not in sizes:
            raise ValueError(f"unsupported CBOR additional value {additional}")
        return int.from_bytes(self._take(sizes[additional]), "big")

    def read(self) -> Any:
        initial = self._take(1)[0]
        major, additional = initial >> 5, initial & 31
        if major == 7:
            if additional == 20:
                return False
            if additional == 21:
                return True
            if additional in (22, 23):
                return None
            if additional == 25:
                return struct.unpack(">e", self._take(2))[0]
            if additional == 26:
                return struct.unpack(">f", self._take(4))[0]
            if additional == 27:
                return struct.unpack(">d", self._take(8))[0]
            if additional < 20:
                return additional
            raise ValueError(f"unsupported CBOR simple value {additional}")

        length = self._argument(additional)
        if major == 0:
            return length
        if major == 1:
            return -1 - length
        if major == 2:
            return self._take(length)
        if major == 3:
            return self._take(length).decode("utf-8", errors="replace")
        if major == 4:
            return [self.read() for _ in range(length)]
        if major == 5:
            return {self.read(): self.read() for _ in range(length)}
        if major == 6:
            return self.read()
        raise ValueError(f"unsupported CBOR major type {major}")


def main() -> int:
    try:
        from lupa.lua51 import LuaRuntime
    except ImportError as exc:
        print("Lupa is required. Install it with `python -m pip install -r requirements-test.txt`.", file=sys.stderr)
        print(exc, file=sys.stderr)
        return 2

    tests_dir = Path(__file__).resolve().parent
    addon_dir = tests_dir.parent
    addons_dir = addon_dir.parent
    questie_db_dir = addons_dir / "QuestieDB"
    questie_db_toc = questie_db_dir / "QuestieDB_Forever.toc"
    metadata: dict[str, str] = {}
    with questie_db_toc.open(encoding="utf-8") as toc:
        for line in toc:
            match = re.match(r"## ([^:]+):\s*(.*)", line.rstrip("\r\n"))
            if match:
                metadata[match.group(1)] = match.group(2)

    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.globals().TESTS_DIR = str(tests_dir)
    lua.globals().ADDON_DIR = str(addon_dir)
    lua.globals().QUESTIE_DB_DIR = str(questie_db_dir)
    lua.globals().MAPWISE_DIR = str(addons_dir / "MapWise")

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
        lua.execute("dofile(TESTS_DIR .. '\\\\run_real_quest_1382.lua')")
    except Exception as exc:
        print("Real-data quest test failed:", file=sys.stderr)
        print(exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
