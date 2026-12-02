#!/usr/bin/env python3
"""Headless macOS .DS_Store generator for custom DMG installer layouts.

Uses only the Python 3 standard library so it works identically on developer
Macs and headless Xcode Cloud CI runners without requiring Finder GUI,
AppleScript, or third-party Python packages.
"""

from __future__ import annotations

import argparse
import os
import plistlib
import struct
import sys
import unicodedata
from pathlib import Path
from typing import Any

MAC_EPOCH_OFFSET = 2082844800  # Seconds between 1904-01-01 and 1970-01-01 UTC

# Apple Alias Record v2 TLV tag IDs
TAG_CARBON_FOLDER_NAME = 0
TAG_CNID_PATH = 1
TAG_CARBON_PATH = 2
TAG_UNICODE_FILENAME = 14
TAG_UNICODE_VOLUME_NAME = 15
TAG_HIGH_RES_TARGET_CREATION = 16
TAG_HIGH_RES_VOLUME_CREATION = 17
TAG_POSIX_PATH = 18
TAG_VOLUME_MOUNT_POINT = 19
TAG_END = 0xFFFF


def _pascal_bytes(text: str, max_len: int) -> bytes:
    raw = text.encode("mac_roman", errors="replace")[:max_len]
    return bytes([len(raw)]) + raw + (b"\x00" * (max_len - len(raw)))


def _tlv(tag: int, payload: bytes) -> bytes:
    pad = b"\x00" if (len(payload) % 2 == 1) else b""
    return struct.pack(">HH", tag & 0xFFFF, len(payload)) + payload + pad


def _utf16be_with_len(text: str) -> bytes:
    normalized = unicodedata.normalize("NFD", text)
    encoded = normalized.encode("utf-16-be")
    char_count = len(encoded) // 2
    return struct.pack(">H", char_count) + encoded


def _mac_timestamp(st: os.stat_result) -> int:
    ts = int(getattr(st, "st_birthtime", st.st_mtime))
    return max(0, ts + MAC_EPOCH_OFFSET) & 0xFFFFFFFF


def build_alias_v2(
    mount_root: Path,
    target_path: Path,
    volume_name: str,
    canonical_mount_point: str | None = None,
) -> bytes:
    """Build a standard macOS Carbon Alias Record v2 for a file on a mounted DMG."""
    mount_root = mount_root.resolve()
    target_path = target_path.resolve()
    rel = target_path.relative_to(mount_root)
    rel_parts = rel.parts
    if not rel_parts:
        raise ValueError("Target path must be inside mount_root")

    vol_st = os.stat(mount_root)
    target_st = os.stat(target_path)
    parent_path = target_path.parent
    parent_st = os.stat(parent_path)

    is_dir = 1 if os.path.isdir(target_path) else 0
    vol_ctime = _mac_timestamp(vol_st)
    target_ctime = _mac_timestamp(target_st)
    parent_cnid = parent_st.st_ino & 0xFFFFFFFF
    target_cnid = target_st.st_ino & 0xFFFFFFFF

    # Collect ancestor CNIDs from immediate parent up to (excluding) volume root.
    cnids: list[int] = []
    cur = parent_path
    while cur != mount_root and cur != cur.parent:
        cnids.append(os.stat(cur).st_ino & 0xFFFFFFFF)
        cur = cur.parent

    target_name = rel_parts[-1]
    parent_name = rel_parts[-2] if len(rel_parts) >= 2 else volume_name
    posix_rel = "/".join(rel_parts)
    mount_point_str = canonical_mount_point or f"/Volumes/{volume_name}"

    tlvs = bytearray()
    tlvs.extend(_tlv(TAG_CARBON_FOLDER_NAME, parent_name.encode("mac_roman", errors="replace")))
    tlvs.extend(_tlv(TAG_HIGH_RES_TARGET_CREATION, struct.pack(">Q", target_ctime << 16)))
    tlvs.extend(_tlv(TAG_HIGH_RES_VOLUME_CREATION, struct.pack(">Q", vol_ctime << 16)))
    if cnids:
        tlvs.extend(_tlv(TAG_CNID_PATH, struct.pack(f">{len(cnids)}I", *cnids)))
    carbon_path = ":".join([volume_name, *rel_parts]).encode("mac_roman", errors="replace")
    tlvs.extend(_tlv(TAG_CARBON_PATH, carbon_path))
    tlvs.extend(_tlv(TAG_UNICODE_FILENAME, _utf16be_with_len(target_name)))
    tlvs.extend(_tlv(TAG_UNICODE_VOLUME_NAME, _utf16be_with_len(volume_name)))
    tlvs.extend(_tlv(TAG_POSIX_PATH, unicodedata.normalize("NFD", "/" + posix_rel).encode("utf-8")))
    tlvs.extend(_tlv(TAG_VOLUME_MOUNT_POINT, unicodedata.normalize("NFD", mount_point_str).encode("utf-8")))
    tlvs.extend(struct.pack(">HH", TAG_END, 0))

    total_len = 150 + len(tlvs)
    if total_len > 0xFFFF:
        raise ValueError(f"Alias record too large: {total_len} bytes")

    header = bytearray()
    header.extend(b"\x00\x00\x00\x00")  # App info / creator signature
    header.extend(struct.pack(">H", total_len))  # Record length
    header.extend(struct.pack(">H", 2))  # Alias version 2
    header.extend(struct.pack(">H", is_dir))  # Kind: 0=file, 1=folder
    header.extend(_pascal_bytes(volume_name, 27))  # 28 bytes
    header.extend(struct.pack(">I", vol_ctime))  # Volume creation date
    header.extend(b"H+")  # HFS+ signature
    header.extend(struct.pack(">H", 5))  # Disk type: 5 = ejectable/disk image
    header.extend(struct.pack(">I", parent_cnid))  # Parent directory CNID
    header.extend(_pascal_bytes(target_name, 63))  # 64 bytes
    header.extend(struct.pack(">I", target_cnid))  # Target CNID
    header.extend(struct.pack(">I", target_ctime))  # Target creation date
    header.extend(b"\x00\x00\x00\x00")  # File type
    header.extend(b"\x00\x00\x00\x00")  # File creator
    header.extend(struct.pack(">h", -1))  # nlvl_from
    header.extend(struct.pack(">h", -1))  # nlvl_to
    header.extend(struct.pack(">I", 0x00000D02))  # Volume attributes
    header.extend(struct.pack(">H", 0))  # Volume FS ID
    header.extend(b"\x00" * 10)  # Reserved
    assert len(header) == 150, f"Unexpected Alias v2 header size: {len(header)}"

    return bytes(header) + bytes(tlvs)


def _encode_record(filename: str, code: str, dtype: str, value: Any) -> bytes:
    if len(code) != 4 or len(dtype) != 4:
        raise ValueError(f"Record code/type must be 4 ASCII chars: {code!r}/{dtype!r}")
    fn_utf16 = filename.encode("utf-16-be")
    out = bytearray()
    out.extend(struct.pack(">I", len(fn_utf16) // 2))
    out.extend(fn_utf16)
    out.extend(code.encode("ascii"))
    out.extend(dtype.encode("ascii"))

    if dtype == "blob":
        if not isinstance(value, (bytes, bytearray)):
            raise TypeError(f"blob value must be bytes for {filename}/{code}")
        out.extend(struct.pack(">I", len(value)))
        out.extend(value)
    elif dtype in ("long", "shor"):
        out.extend(struct.pack(">I", int(value) & 0xFFFFFFFF))
    elif dtype == "bool":
        out.extend(b"\x01" if value else b"\x00")
    elif dtype == "type":
        raw = value.encode("ascii") if isinstance(value, str) else bytes(value)
        if len(raw) != 4:
            raise ValueError(f"type value must be 4 bytes: {value!r}")
        out.extend(raw)
    elif dtype == "ustr":
        encoded = str(value).encode("utf-16-be")
        out.extend(struct.pack(">I", len(encoded) // 2))
        out.extend(encoded)
    else:
        raise ValueError(f"Unsupported DS_Store record type: {dtype!r}")
    return bytes(out)


def _record_sort_key(rec: tuple[str, str, str, Any]) -> tuple[bytes, bytes]:
    filename, code = rec[0], rec[1]
    # Finder sorts DS_Store keys case-insensitively by UTF-16BE filename, then 4CC code.
    return (filename.lower().encode("utf-16-be"), code.encode("ascii"))


def serialize_ds_store(records: list[tuple[str, str, str, Any]]) -> bytes:
    """Serialize DS_Store records into a valid Bud1 Buddy-Allocator + DSDB B-tree file."""
    sorted_records = sorted(records, key=_record_sort_key)
    encoded_records = b"".join(_encode_record(*r) for r in sorted_records)

    leaf_payload = struct.pack(">II", 0, len(sorted_records)) + encoded_records

    # Standard single-leaf layout matching real macOS Finder .DS_Store allocation.
    # Choose leaf page order 12 (4096 B) or 13 (8192 B) depending on payload size.
    if len(leaf_payload) <= 4096:
        leaf_order = 12
        leaf_off = 0x1000
        leaf_size = 4096
        root_off = 0x2000
        root_order = 11
        root_size = 2048
        freelists: dict[int, list[int]] = {
            5: [0x20, 0x60],
            7: [0x80],
            8: [0x100],
            9: [0x200],
            10: [0x400],
            11: [0x800, 0x2800],
            12: [0x3000],
        }
        start_tail_order = 14
    elif len(leaf_payload) <= 8192:
        leaf_order = 13
        leaf_off = 0x2000
        leaf_size = 8192
        root_off = 0x1000
        root_order = 11
        root_size = 2048
        freelists = {
            5: [0x20, 0x60],
            7: [0x80],
            8: [0x100],
            9: [0x200],
            10: [0x400],
            11: [0x800, 0x1800],
        }
        start_tail_order = 14
    else:
        raise ValueError(f"Single-leaf DS_Store payload too large ({len(leaf_payload)} bytes)")

    for order in range(start_tail_order, 31):
        freelists[order] = [1 << order]

    dsdb_off = 0x40
    dsdb_order = 5
    dsdb_addr = dsdb_off | dsdb_order
    root_addr = root_off | root_order
    leaf_addr = leaf_off | leaf_order

    # Build allocator bookkeeping block (Block 0)
    bookkeeping = bytearray()
    bookkeeping.extend(struct.pack(">II", 3, 0))  # 3 allocated blocks, unknown=0
    block_offsets = [root_addr, dsdb_addr, leaf_addr] + [0] * (256 - 3)
    bookkeeping.extend(struct.pack(">256I", *block_offsets))
    bookkeeping.extend(struct.pack(">I", 1))  # TOC count = 1
    bookkeeping.extend(bytes([4]) + b"DSDB" + struct.pack(">I", 1))  # DSDB -> Block 1
    for order in range(32):
        entries = freelists.get(order, [])
        bookkeeping.extend(struct.pack(">I", len(entries)))
        if entries:
            bookkeeping.extend(struct.pack(f">{len(entries)}I", *entries))
    if len(bookkeeping) > root_size:
        raise RuntimeError(f"Allocator block overflow: {len(bookkeeping)} > {root_size}")

    # Build DSDB superblock (Block 1)
    dsdb_block = struct.pack(
        ">IIIII",
        2,  # root_node = Block 2
        0,  # levels = 0 (root is leaf)
        len(sorted_records),
        1,  # node_count = 1
        leaf_size,  # page_size
    )

    # Assemble allocator address space (starts at file offset 0x04)
    buf_size = max(root_off + root_size, leaf_off + leaf_size)
    buf = bytearray(buf_size)
    header_bytes = struct.pack(">4sIII", b"Bud1", root_off, root_size, root_off)
    buf[0 : len(header_bytes)] = header_bytes
    buf[dsdb_off : dsdb_off + len(dsdb_block)] = dsdb_block
    buf[leaf_off : leaf_off + len(leaf_payload)] = leaf_payload
    buf[root_off : root_off + len(bookkeeping)] = bookkeeping
    assert len(buf) == buf_size, f"Buffer length drifted: {len(buf)} != {buf_size}"

    return struct.pack(">I", 1) + bytes(buf)


def verify_ds_store(data: bytes) -> dict[str, Any]:
    """Parse back a serialized .DS_Store to verify structural integrity."""
    magic1, magic2, root_off, root_len, root_off2 = struct.unpack(">I4sIII", data[:20])
    if magic1 != 1 or magic2 != b"Bud1" or root_off != root_off2:
        raise ValueError("Invalid DS_Store header")

    base = 4
    root = data[base + root_off : base + root_off + root_len]
    count, _ = struct.unpack(">II", root[:8])
    off_table_len = ((count + 255) // 256) * 256
    offsets = struct.unpack(f">{count}I", root[8 : 8 + count * 4])

    pos = 8 + off_table_len * 4
    toc_count = struct.unpack(">I", root[pos : pos + 4])[0]
    pos += 4
    toc: dict[str, int] = {}
    for _ in range(toc_count):
        nlen = root[pos]
        pos += 1
        name = root[pos : pos + nlen].decode("ascii")
        pos += nlen
        bid = struct.unpack(">I", root[pos : pos + 4])[0]
        pos += 4
        toc[name] = bid

    if "DSDB" not in toc:
        raise ValueError("DSDB entry missing from TOC")

    dsdb_addr = offsets[toc["DSDB"]]
    dsdb_off = (dsdb_addr >> 5) << 5
    dsdb_size = 1 << (dsdb_addr & 0x1F)
    dsdb = data[base + dsdb_off : base + dsdb_off + dsdb_size]
    root_node, levels, record_count, node_count, page_size = struct.unpack(">IIIII", dsdb[:20])
    if levels != 0 or node_count != 1:
        raise ValueError(f"Unexpected tree geometry: levels={levels} nodes={node_count}")

    raddr = offsets[root_node]
    roff = (raddr >> 5) << 5
    rsize = 1 << (raddr & 0x1F)
    node = data[base + roff : base + roff + rsize]
    p, rcnt = struct.unpack(">II", node[:8])
    if p != 0 or rcnt != record_count:
        raise ValueError(f"Leaf header mismatch: p={p} rcnt={rcnt} expected={record_count}")

    parsed: list[tuple[str, str, str, Any]] = []
    ppos = 8
    for _ in range(rcnt):
        fn_len = struct.unpack(">I", node[ppos : ppos + 4])[0]
        ppos += 4
        fn = node[ppos : ppos + fn_len * 2].decode("utf-16-be")
        ppos += fn_len * 2
        code = node[ppos : ppos + 4].decode("ascii")
        ppos += 4
        dtype = node[ppos : ppos + 4].decode("ascii")
        ppos += 4
        if dtype == "blob":
            blen = struct.unpack(">I", node[ppos : ppos + 4])[0]
            ppos += 4
            bval = node[ppos : ppos + blen]
            ppos += blen
            val = plistlib.loads(bval) if bval.startswith(b"bplist00") else bval
        elif dtype in ("long", "shor"):
            val = struct.unpack(">I", node[ppos : ppos + 4])[0]
            ppos += 4
        elif dtype == "bool":
            val = bool(node[ppos])
            ppos += 1
        elif dtype == "type":
            val = node[ppos : ppos + 4].decode("ascii")
            ppos += 4
        elif dtype == "ustr":
            ulen = struct.unpack(">I", node[ppos : ppos + 4])[0]
            ppos += 4
            val = node[ppos : ppos + ulen * 2].decode("utf-16-be")
            ppos += ulen * 2
        else:
            raise ValueError(f"Unsupported dtype in verification: {dtype}")
        parsed.append((fn, code, dtype, val))

    return {
        "record_count": len(parsed),
        "page_size": page_size,
        "records": parsed,
    }


def parse_icon_spec(spec: str) -> tuple[str, int, int]:
    """Parse 'Name=X,Y' into (name, x, y)."""
    if "=" not in spec:
        raise argparse.ArgumentTypeError(f"Icon spec must be 'Name=X,Y', got: {spec!r}")
    name, coords = spec.rsplit("=", 1)
    parts = coords.split(",")
    if len(parts) != 2:
        raise argparse.ArgumentTypeError(f"Coordinates must be 'X,Y', got: {coords!r}")
    return (name, int(parts[0]), int(parts[1]))


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate a Finder .DS_Store for a styled macOS DMG.")
    parser.add_argument("--mount-root", required=True, help="Mounted DMG volume root directory")
    parser.add_argument("--volume-name", required=True, help="Human-facing DMG volume name")
    parser.add_argument("--background", required=True, help="Path to background image inside mount-root")
    parser.add_argument("--pbbk", help="Optional macOS URL bookmark binary file written as Finder '.' pBBk record")
    parser.add_argument("--output", help="Output .DS_Store path (default: <mount-root>/.DS_Store)")
    parser.add_argument("--window-x", type=int, default=220, help="Finder window X origin")
    parser.add_argument("--window-y", type=int, default=140, help="Finder window Y origin (Cocoa bottom-left)")
    parser.add_argument("--window-width", type=int, default=660, help="Finder window width in points")
    parser.add_argument("--window-height", type=int, default=448, help="Finder window total height incl. titlebar")
    parser.add_argument("--icon-size", type=int, default=112, help="Finder icon size in points")
    parser.add_argument("--text-size", type=int, default=13, help="Finder icon label font size in points")
    parser.add_argument(
        "--icon",
        action="append",
        default=[],
        help="Icon coordinate entry formatted as 'Filename=X,Y' (repeatable)",
    )
    parser.add_argument("--verify", action="store_true", help="Read back and validate generated .DS_Store")
    args = parser.parse_args()

    mount_root = Path(args.mount_root).resolve()
    bg_path = Path(args.background).resolve()
    output_path = Path(args.output) if args.output else (mount_root / ".DS_Store")

    if not mount_root.is_dir():
        raise SystemExit(f"Mount root does not exist: {mount_root}")
    if not bg_path.is_file():
        raise SystemExit(f"Background image does not exist: {bg_path}")

    alias_bytes = build_alias_v2(
        mount_root=mount_root,
        target_path=bg_path,
        volume_name=args.volume_name,
        canonical_mount_point=f"/Volumes/{args.volume_name}",
    )

    bwsp_dict: dict[str, Any] = {
        "ContainerShowSidebar": False,
        "ShowPathbar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowTabView": False,
        "ShowToolbar": False,
        "SidebarWidth": 0,
        "WindowBounds": f"{{{{{args.window_x}, {args.window_y}}}, {{{args.window_width}, {args.window_height}}}}}",
    }

    icvp_dict: dict[str, Any] = {
        "arrangeBy": "none",
        "backgroundColorBlue": 0.96,
        "backgroundColorGreen": 0.92,
        "backgroundColorRed": 0.94,
        "backgroundImageAlias": alias_bytes,
        "backgroundType": 2,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "iconSize": float(args.icon_size),
        "labelOnBottom": True,
        "showIconPreview": True,
        "showItemInfo": False,
        "textSize": float(args.text_size),
        "viewOptionsVersion": 1,
    }

    bwsp_blob = plistlib.dumps(bwsp_dict, fmt=plistlib.FMT_BINARY)
    icvp_blob = plistlib.dumps(icvp_dict, fmt=plistlib.FMT_BINARY)
    # Legacy Finder window info (top, left, bottom, right, view, flags)
    fwi0_blob = struct.pack(
        ">HHHH4sHH",
        max(0, args.window_y),
        max(0, args.window_x),
        max(0, args.window_y + args.window_height),
        max(0, args.window_x + args.window_width),
        b"icnv",
        0,
        0,
    )

    records: list[tuple[str, str, str, Any]] = [
        (".", "bwsp", "blob", bwsp_blob),
        (".", "fwi0", "blob", fwi0_blob),
        (".", "fwsw", "long", 0),
        (".", "fwvh", "shor", args.window_height),
        (".", "icvp", "blob", icvp_blob),
        (".", "vSrn", "long", 1),
        (".", "vstl", "type", "icnv"),
    ]
    if args.pbbk:
        pbbk_bytes = Path(args.pbbk).read_bytes()
        if pbbk_bytes:
            records.append((".", "pBBk", "blob", pbbk_bytes))

    for spec in args.icon:
        name, x, y = parse_icon_spec(spec)
        iloc_blob = struct.pack(">IIHHHH", x & 0xFFFFFFFF, y & 0xFFFFFFFF, 0xFFFF, 0xFFFF, 0xFFFF, 0x0000)
        records.append((name, "Iloc", "blob", iloc_blob))

    raw = serialize_ds_store(records)
    output_path.write_bytes(raw)

    if args.verify:
        summary = verify_ds_store(output_path.read_bytes())
        print(
            f"[generate-dmg-dsstore] OK: {output_path} "
            f"({len(raw)} bytes, {summary['record_count']} records, alias={len(alias_bytes)} bytes)"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
