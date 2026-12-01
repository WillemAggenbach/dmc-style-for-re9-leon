"""Minimal reader for RE Engine .pak archives (Devil May Cry 5, pak version 4): finds files by path and returns their
bytes. Only what the importer needs; no file list required.
Layout: 'KPKA', u32 version, u32 entry count, u32 unknown; then entries of 48 bytes:
  u32 hash of the lowercase path, u32 hash of the uppercase path, u64 offset, u64 stored size, u64 real size,
  u64 attributes (low byte: 0 stored, 1 deflate, 2 zstd), u64 checksum.
Path hashes are MurmurHash3 (x86, 32-bit, seed 0xFFFFFFFF) of the path as UTF-16LE."""
import struct
import zlib


def murmur3_32(data, seed=0xFFFFFFFF):
    c1, c2 = 0xCC9E2D51, 0x1B873593
    h = seed
    n = len(data) // 4
    for i in range(n):
        k = struct.unpack_from("<I", data, i * 4)[0]
        k = (k * c1) & 0xFFFFFFFF
        k = ((k << 15) | (k >> 17)) & 0xFFFFFFFF
        k = (k * c2) & 0xFFFFFFFF
        h ^= k
        h = ((h << 13) | (h >> 19)) & 0xFFFFFFFF
        h = (h * 5 + 0xE6546B64) & 0xFFFFFFFF
    tail = data[n * 4:]
    k = 0
    for i, b in enumerate(tail):
        k |= b << (8 * i)
    if tail:
        k = (k * c1) & 0xFFFFFFFF
        k = ((k << 15) | (k >> 17)) & 0xFFFFFFFF
        k = (k * c2) & 0xFFFFFFFF
        h ^= k
    h ^= len(data)
    h ^= h >> 16
    h = (h * 0x85EBCA6B) & 0xFFFFFFFF
    h ^= h >> 13
    h = (h * 0xC2B2AE35) & 0xFFFFFFFF
    h ^= h >> 16
    return h


def path_hash(path):
    return murmur3_32(path.lower().encode("utf-16-le")), murmur3_32(path.upper().encode("utf-16-le"))


class Pak:
    def __init__(self, filename):
        self.filename = filename
        with open(filename, "rb") as f:
            head = f.read(16)
            if head[:4] != b"KPKA":
                raise ValueError(f"{filename}: not an RE Engine pak")
            self.version, count, _ = struct.unpack_from("<III", head, 4)
            if self.version != 4:
                raise ValueError(f"{filename}: pak version {self.version}, expected 4 (Devil May Cry 5)")
            table = f.read(count * 48)
        self.entries = {}
        for i in range(count):
            lo, hi, off, csize, size, attr, _ = struct.unpack_from("<IIQQQQQ", table, i * 48)
            self.entries[(lo, hi)] = (off, csize, size, attr)

    def has(self, path):
        return path_hash(path) in self.entries

    def read(self, path):
        off, csize, size, attr = self.entries[path_hash(path)]
        with open(self.filename, "rb") as f:
            f.seek(off)
            raw = f.read(csize)
        kind = attr & 0xF
        if kind == 0:
            return raw
        if kind == 1:
            return zlib.decompress(raw, -15)
        if kind == 2:
            import zstandard
            return zstandard.ZstdDecompressor().decompress(raw, max_output_size=size)
        raise ValueError(f"{path}: unknown compression {attr:#x}")
