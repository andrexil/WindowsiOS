#!/usr/bin/env python3
"""Repair the GPT after a raw disk image was truncated to a smaller size.

Writes a fresh backup header/entries at the new end of the disk and updates the
primary header's LastUsableLBA and AlternateLBA. Partitions must already end
before the new LastUsableLBA.

Usage: python -I fix_gpt.py <image> [--dry-run]
"""
import struct
import sys
import zlib

SECTOR = 512
HEADER_OFFSET = SECTOR
HEADER_SIZE = 92  # bytes covered by the header CRC


def crc32(data: bytes) -> int:
    return zlib.crc32(data) & 0xFFFFFFFF


def read_header(f) -> dict:
    f.seek(HEADER_OFFSET)
    raw = f.read(SECTOR)
    if raw[:8] != b"EFI PART":
        raise SystemExit("not a GPT image: missing 'EFI PART' signature")
    header_size, = struct.unpack_from("<I", raw, 12)
    current_lba, backup_lba, first_usable, last_usable = struct.unpack_from("<QQQQ", raw, 24)
    entry_lba, num_entries, entry_size = struct.unpack_from("<QII", raw, 72)
    stored_crc, = struct.unpack_from("<I", raw, 16)
    check = bytearray(raw[:header_size])
    struct.pack_into("<I", check, 16, 0)
    if crc32(bytes(check)) != stored_crc:
        raise SystemExit("primary GPT header CRC mismatch; refusing to touch it")
    return {
        "raw": raw,
        "header_size": header_size,
        "current_lba": current_lba,
        "backup_lba": backup_lba,
        "first_usable": first_usable,
        "last_usable": last_usable,
        "entry_lba": entry_lba,
        "num_entries": num_entries,
        "entry_size": entry_size,
    }


def main() -> int:
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    path = sys.argv[1]
    dry = "--dry-run" in sys.argv[2:]

    with open(path, "r+b") as f:
        h = read_header(f)
        f.seek(0, 2)
        size = f.tell()
        last_lba = size // SECTOR - 1
        if size % SECTOR:
            raise SystemExit(f"image size {size} is not sector aligned")

        # Same 33-sector reserve the original table used (first usable 34).
        new_last_usable = last_lba - 33

        f.seek(h["entry_lba"] * SECTOR)
        entries = f.read(h["num_entries"] * h["entry_size"])
        for i in range(h["num_entries"]):
            e = entries[i * h["entry_size"]:(i + 1) * h["entry_size"]]
            if e[:16] == b"\0" * 16:
                continue
            first, last = struct.unpack_from("<QQ", e, 32)
            if last > new_last_usable:
                raise SystemExit(
                    f"partition {i + 1} ends at LBA {last}, beyond new last usable {new_last_usable}"
                )

        print(f"image: {size} bytes, last LBA {last_lba}, last usable {new_last_usable}")
        if dry:
            print("dry run: nothing written")
            return 0

        primary = bytearray(h["raw"])
        struct.pack_into("<Q", primary, 32, last_lba)          # AlternateLBA
        struct.pack_into("<Q", primary, 48, new_last_usable)   # LastUsableLBA
        struct.pack_into("<I", primary, 16, 0)
        primary_crc = crc32(bytes(primary[:h["header_size"]]))
        struct.pack_into("<I", primary, 16, primary_crc)
        f.seek(HEADER_OFFSET)
        f.write(bytes(primary))

        backup_entry_lba = last_lba - 32
        f.seek(backup_entry_lba * SECTOR)
        f.write(entries)

        backup = bytearray(primary)
        struct.pack_into("<Q", backup, 24, last_lba)           # MyLBA
        struct.pack_into("<Q", backup, 32, 1)                  # AlternateLBA -> primary
        struct.pack_into("<Q", backup, 72, backup_entry_lba)   # PartitionEntryLBA
        struct.pack_into("<I", backup, 16, 0)
        backup_crc = crc32(bytes(backup[:h["header_size"]]))
        struct.pack_into("<I", backup, 16, backup_crc)
        f.seek(last_lba * SECTOR)
        f.write(bytes(backup))

        f.flush()
        print(f"wrote backup GPT at LBA {last_lba} (entries at {backup_entry_lba})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
