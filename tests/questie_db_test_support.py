"""QuestieDB data decoding support shared by test tools."""

import struct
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
