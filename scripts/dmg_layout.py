#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Writes the Finder layout (.DS_Store) of Suslik's disk image: an icon view with no toolbar or sidebar, the background
picture, the app on the left and the Applications shortcut on the right. Standard library only (no dmgbuild).

    python3 scripts/dmg_layout.py MOUNT --volume-name Suslik --background .background/background.tiff \
        --window 660x420 --icon-size 128 --item Suslik.app=170,200 --item Applications=490,200

Run on the mounted, still writable image (scripts/make-dmg.sh): the background is named by a classic alias record
holding the volume's name and creation date, the picture's catalog node ids and its path, read from that mount, which
the compressed image keeps. --window is the window's content size (the background's size in points); item positions
are icon centres in the same points.

Formats: the .DS_Store "Bud1" buddy-allocated B-tree (one leaf; see Mark Mentovai's notes and the ds_store package)
and the version 2 alias record (as the mac_alias package writes it).
"""
import argparse
import os
import plistlib
import struct
import sys
import time

MAC_EPOCH_OFFSET = 2082844800  # seconds from 1904-01-01 to 1970-01-01
# Finder's WindowBounds is the whole window, title bar included (measured on macOS 26: a 660x420 bounds gives a 660x420
# window), so the title bar is added to the content; the background keeps its last 40 points plain, so a taller title
# bar only trims the wash.
TITLE_BAR = 28
# Where the window opens, from the screen's bottom left (Finder's coordinates): left of centre and high on a laptop.
ORIGIN = (400, 300)


# --- alias record ------------------------------------------------------------------------------------------------------

def _pascal(s: bytes, size: int) -> bytes:
    s = s[: size - 1]
    return bytes([len(s)]) + s + b"\0" * (size - 1 - len(s))


def _extra(tag: int, data: bytes) -> bytes:
    out = struct.pack(">hH", tag, len(data)) + data
    return out + (b"\0" if len(data) % 2 else b"")


def _utf16(s: str) -> bytes:
    raw = s.encode("utf-16-be")
    return struct.pack(">H", len(raw) // 2) + raw


def alias_for(volume: str, path: str, volname: str) -> bytes:
    """A version 2 alias record for `path`, a file on the volume `volname` mounted (wherever) at `volume`. The mount
    point it records is /Volumes/<volname>, where the image is opened."""
    volume = os.path.abspath(volume)
    path = os.path.abspath(path)
    rel = os.path.relpath(path, volume)
    if rel.startswith(".."):
        raise ValueError(f"{path} is not on {volume}")
    vst, st = os.stat(volume), os.stat(path)
    parent = os.stat(os.path.dirname(path))
    voldate = int(getattr(vst, "st_birthtime", vst.st_mtime)) + MAC_EPOCH_OFFSET
    crdate = int(getattr(st, "st_birthtime", st.st_mtime)) + MAC_EPOCH_OFFSET
    name = os.path.basename(path)
    folder = os.path.basename(os.path.dirname(path))
    # The node ids from the volume's root down to the file's folder, innermost first (as the Carbon alias manager kept
    # them), and the Carbon path "Suslik:.background:background.tiff".
    cnids, d = [], os.path.dirname(path)
    while os.path.abspath(d) != volume:
        cnids.append(os.stat(d).st_ino)
        d = os.path.dirname(d)
    carbon = volname + ":" + rel.replace(":", "/").replace(os.sep, ":")
    body = struct.pack(
        ">h28sI2shI64sII4s4shhI2s10s",
        0,                                   # a file
        _pascal(volname.encode(), 28),
        voldate & 0xFFFFFFFF,
        b"H+",                               # HFS+
        5,                                   # an ejectable disk
        parent.st_ino,
        _pascal(name.encode(), 64),
        st.st_ino,
        crdate & 0xFFFFFFFF,
        b"\0\0\0\0", b"\0\0\0\0",            # creator and type codes
        -1, -1,                              # levels from and to: none
        0,                                   # volume attributes
        b"\0\0",                             # file system id
        b"\0" * 10,
    )
    extras = b"".join([
        _extra(0, folder.encode()),
        _extra(1, b"".join(struct.pack(">I", c) for c in cnids)),
        _extra(2, carbon.encode()),
        _extra(14, _utf16(name)),
        _extra(15, _utf16(volname)),
        _extra(18, ("/" + rel).encode()),
        _extra(19, ("/Volumes/" + volname).encode()),
        struct.pack(">hH", -1, 0),
    ])
    rec = struct.pack(">4sHh", b"\0\0\0\0", 0, 2) + body + extras
    return rec[:4] + struct.pack(">H", len(rec)) + rec[6:]


# --- .DS_Store -----------------------------------------------------------------------------------------------------

def _record(name: str, code: bytes, kind: bytes, value: bytes) -> bytes:
    raw = name.encode("utf-16-be")
    return struct.pack(">I", len(raw) // 2) + raw + code + kind + value


def _blob(b: bytes) -> bytes:
    return struct.pack(">I", len(b)) + b


def ds_store(records: list) -> bytes:
    """records: (filename, code, kind, value bytes). One leaf node; the buddy allocator's blocks laid out by hand:
    header 0..32, the B-tree's header block 32..64, the root (allocator) block 2048..4096, the leaf 4096..8192."""
    records = sorted(records, key=lambda r: (r[0].lower(), r[1]))
    leaf = struct.pack(">II", 0, len(records)) + b"".join(_record(*r) for r in records)
    if len(leaf) > 4096:
        raise ValueError("the layout does not fit one leaf")
    leaf += b"\0" * (4096 - len(leaf))
    dsdb = struct.pack(">IIIII", 2, 0, len(records), 1, 0x1000) + b"\0" * 12
    # Block ids: 0 the root block, 1 DSDB, 2 the leaf. An address is offset | log2(size).
    addresses = [2048 | 11, 32 | 5, 4096 | 12]
    root = struct.pack(">II", len(addresses), 0)
    root += b"".join(struct.pack(">I", a) for a in addresses) + b"\0" * 4 * (256 - len(addresses))
    root += struct.pack(">I", 1) + bytes([4]) + b"DSDB" + struct.pack(">I", 1)
    free = {6: [64], 7: [128], 8: [256], 9: [512], 10: [1024]}
    for n in range(13, 31):
        free[n] = [1 << n]
    for n in range(32):
        offs = free.get(n, [])
        root += struct.pack(">I", len(offs)) + b"".join(struct.pack(">I", o) for o in offs)
    if len(root) > 2048:
        raise ValueError("root block overflow")
    root += b"\0" * (2048 - len(root))
    space = bytearray(8192)
    space[0:32] = struct.pack(">4sIII", b"Bud1", 2048, 2048, 2048) + bytes.fromhex("0000100c000000870000200b00000000")
    space[32:64] = dsdb
    space[2048:4096] = root
    space[4096:8192] = leaf
    return b"\0\0\0\1" + bytes(space)


def read_ds_store(data: bytes) -> dict:
    """{filename: {code: value}} from a .DS_Store with one leaf (what ds_store() writes): blobs as bytes, plists
    parsed, Iloc as (x, y). For the checks (scripts/test_dmg_layout.py, make-dmg.sh's own)."""
    if data[:8] != b"\0\0\0\1Bud1":
        raise ValueError("not a .DS_Store")
    space = data[4:]
    root_off, = struct.unpack_from(">I", space, 4)
    count, = struct.unpack_from(">I", space, root_off)
    addrs = struct.unpack_from(">%dI" % count, space, root_off + 8)
    toc = root_off + 8 + 4 * ((count + 255) // 256 * 256)
    n, = struct.unpack_from(">I", space, toc)
    pos, dsdb = toc + 4, None
    for _ in range(n):
        ln = space[pos]; name = space[pos + 1: pos + 1 + ln]; bid, = struct.unpack_from(">I", space, pos + 1 + ln)
        pos += 5 + ln
        if name == b"DSDB":
            dsdb = bid
    block = lambda i: addrs[i] & ~0x1F
    node, levels, nrec, _, _ = struct.unpack_from(">IIIII", space, block(dsdb))
    if levels != 0:
        raise ValueError("only a single-leaf .DS_Store is read")
    p, cnt = struct.unpack_from(">II", space, block(node))
    pos, out = block(node) + 8, {}
    for _ in range(cnt):
        ln, = struct.unpack_from(">I", space, pos); pos += 4
        fname = space[pos: pos + 2 * ln].decode("utf-16-be"); pos += 2 * ln
        code, kind = space[pos: pos + 4].decode(), space[pos + 4: pos + 8]; pos += 8
        if kind == b"blob":
            bl, = struct.unpack_from(">I", space, pos); val = space[pos + 4: pos + 4 + bl]; pos += 4 + bl
            if code == "Iloc":
                val = struct.unpack_from(">II", val)
            elif val[:6] == b"bplist":
                val = plistlib.loads(val)
        elif kind == b"type":
            val = space[pos: pos + 4].decode(); pos += 4
        elif kind == b"long":
            val, = struct.unpack_from(">I", space, pos); pos += 4
        else:
            raise ValueError(f"unread record kind {kind!r}")
        out.setdefault(fname, {})[code] = val
    return out


def layout(volume: str, volname: str, background: str, window: tuple, icon_size: int, items: dict, origin=ORIGIN) -> bytes:
    w, h = window
    bwsp = {
        "ContainerShowSidebar": False, "ShowPathbar": False, "ShowSidebar": False, "ShowStatusBar": False,
        "ShowTabView": False, "ShowToolbar": False, "SidebarWidth": 0,
        "WindowBounds": "{{%d, %d}, {%d, %d}}" % (origin[0], origin[1], w, h + TITLE_BAR),
    }
    icvp = {
        "viewOptionsVersion": 1, "backgroundType": 2,
        "backgroundImageAlias": alias_for(volume, os.path.join(volume, background), volname),
        "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "gridOffsetX": 0.0, "gridOffsetY": 0.0, "gridSpacing": 100.0, "arrangeBy": "none",
        "showIconPreview": False, "showItemInfo": False, "labelOnBottom": True, "textSize": 13.0,
        "iconSize": float(icon_size), "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    }
    bplist = lambda d: plistlib.dumps(d, fmt=plistlib.FMT_BINARY)
    recs = [
        (".", b"bwsp", b"blob", _blob(bplist(bwsp))),
        (".", b"icvp", b"blob", _blob(bplist(icvp))),
        (".", b"icvl", b"type", b"icnv"),
        (".", b"vSrn", b"long", struct.pack(">I", 1)),
    ]
    for name, (x, y) in items.items():
        recs.append((name, b"Iloc", b"blob", _blob(struct.pack(">II", x, y) + b"\xff\xff\xff\xff\xff\xff\x00\x00")))
    return ds_store(recs)


def main(argv=None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("volume", help="where the image is mounted now")
    p.add_argument("--print", action="store_true", help="print the volume's layout as JSON (window, icons) and stop")
    p.add_argument("--volume-name", required=True)
    p.add_argument("--background", help="the picture's path inside the volume")
    p.add_argument("--window", help="WxH, the window's content in points")
    p.add_argument("--icon-size", type=int, default=128)
    p.add_argument("--item", action="append", default=[], help="NAME=X,Y (an icon's centre)")
    a = p.parse_args(argv)
    if a.print:
        import base64, json
        with open(os.path.join(a.volume, ".DS_Store"), "rb") as f:
            d = read_ds_store(f.read())
        enc = lambda v: base64.b64encode(v).decode() if isinstance(v, bytes) else v
        print(json.dumps({k: {c: ({kk: enc(vv) for kk, vv in v.items()} if isinstance(v, dict) else enc(v))
                              for c, v in recs.items()} for k, recs in d.items()}, indent=1))
        return 0
    w, h = (int(v) for v in a.window.split("x"))
    items = {}
    for it in a.item:
        name, _, xy = it.rpartition("=")
        x, y = (int(v) for v in xy.split(","))
        items[name] = (x, y)
    data = layout(a.volume, a.volume_name, a.background, (w, h), a.icon_size, items)
    with open(os.path.join(a.volume, ".DS_Store"), "wb") as f:
        f.write(data)
    return 0


if __name__ == "__main__":
    sys.exit(main())
