"""Check the S9 factory 144 MiB partition's UBIFS/UBI image contract."""
import pathlib
import struct
import sys
import zlib


def crc(data):
    return zlib.crc32(data) ^ 0xFFFFFFFF


def be32(data, offset):
    return struct.unpack_from(">I", data, offset)[0]


path = pathlib.Path(sys.argv[1])
peb_size, vid_offset, data_offset = 131072, 2048, 4096
size = path.stat().st_size
# The factory log reserves 40 PEBs for bad blocks; reserve 64 total here.
assert 0 < size <= (1152 - 64) * peb_size and size % peb_size == 0, size
seen = set()
layouts = {}
with path.open("rb") as src:
    while peb := src.read(peb_size):
        ec = peb[:64]
        assert ec[:5] == b"UBI#\x01"
        assert be32(ec, 16) == vid_offset and be32(ec, 20) == data_offset
        assert be32(ec, 60) == crc(ec[:60])
        vid = peb[vid_offset:vid_offset + 64]
        assert vid[:6] == b"UBI!\x01\x01"  # dynamic
        assert be32(vid, 60) == crc(vid[:60])
        vol, leb = be32(vid, 8), be32(vid, 12)
        assert (vol, leb) not in seen
        seen.add((vol, leb))
        if vol == 0x7FFFEFFF:
            record = peb[data_offset:data_offset + 172]
            assert len(record) == 172
            assert be32(record, 168) == crc(record[:168])
            assert record[12] == 1 and record[13] == 0
            assert record[14:22] == b"\x00\x06rootfs" and record[144] == 1
            layouts[leb] = record
        elif vol == 0:
            if leb == 0:
                assert peb[data_offset:data_offset + 4] == b"\x31\x18\x10\x06"
        else:
            raise AssertionError(f"unexpected UBI volume {vol:#x}")
assert layouts.keys() == {0, 1} and layouts[0] == layouts[1]
root_lebs = {leb for vol, leb in seen if vol == 0}
assert root_lebs and root_lebs == set(range(len(root_lebs)))
assert be32(layouts[0], 0) >= len(root_lebs)
print(f"Verified {size // peb_size} PEBs, autoresize UBI volume rootfs, UBIFS superblock")
