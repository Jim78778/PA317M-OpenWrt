#!/usr/bin/env python3
"""Add a vendor-compatible /rootfs node (data-size + crc32 + sha1) to an
OpenWrt FIT kernel image so the MTK SDK U-Boot (mtkboardboot dual-boot)
can verify the rootfs UBI volume.

usage: fit_add_rootfs.py <in.fit> <rootfs.squashfs> <out.fit>
"""
import hashlib
import struct
import sys
import zlib

FDT_MAGIC = 0xD00DFEED
BEGIN_NODE, END_NODE, PROP, NOP, END = 1, 2, 3, 4, 9


def parse_fdt(data):
    (magic, totalsize, off_struct, off_strings, off_rsv, version,
     last_comp, boot_cpu, size_strings, size_struct) = struct.unpack(">10I", data[:40])
    if magic != FDT_MAGIC:
        raise ValueError("not a FIT/FDT (bad magic)")
    strings = data[off_strings:off_strings + size_strings]

    def getstr(off):
        end = strings.index(b"\0", off)
        return strings[off:end].decode()

    pos = off_struct
    end_struct = off_struct + size_struct
    root = None
    stack = []
    while pos < end_struct:
        (tok,) = struct.unpack(">I", data[pos:pos + 4])
        pos += 4
        if tok == BEGIN_NODE:
            end = data.index(b"\0", pos)
            name = data[pos:end].decode()
            pos = (end + 4) & ~3
            node = {"name": name, "props": [], "children": []}
            if stack:
                stack[-1]["children"].append(node)
            else:
                root = node
            stack.append(node)
        elif tok == END_NODE:
            stack.pop()
        elif tok == PROP:
            ln, nameoff = struct.unpack(">II", data[pos:pos + 8])
            pos += 8
            val = data[pos:pos + ln]
            pos = (pos + ln + 3) & ~3
            stack[-1]["props"].append((getstr(nameoff), val))
        elif tok == NOP:
            continue
        elif tok == END:
            break
        else:
            raise ValueError("bad FDT token 0x%x at %d" % (tok, pos))
    return {"version": version, "last_comp": last_comp, "boot_cpu": boot_cpu, "root": root}


def build_fdt(tree):
    strings = bytearray()
    strmap = {}

    def stroff(name):
        if name not in strmap:
            strmap[name] = len(strings)
            strings.extend(name.encode() + b"\0")
        return strmap[name]

    out = bytearray()

    def emit(node):
        name = node["name"].encode()
        out.extend(struct.pack(">I", BEGIN_NODE))
        out.extend(name + b"\0")
        while len(out) % 4:
            out.extend(b"\0")
        for pname, pval in node["props"]:
            out.extend(struct.pack(">III", PROP, len(pval), stroff(pname)))
            out.extend(pval)
            while len(out) % 4:
                out.extend(b"\0")
        for ch in node["children"]:
            emit(ch)
        out.extend(struct.pack(">I", END_NODE))

    emit(tree["root"])
    out.extend(struct.pack(">I", END))

    off_rsv = 40
    rsv = b"\0" * 16
    off_struct = off_rsv + len(rsv)
    off_strings = off_struct + len(out)
    strings_padded = bytes(strings) + b"\0" * ((4 - len(strings) % 4) % 4)
    totalsize = off_strings + len(strings_padded)
    hdr = struct.pack(">10I", FDT_MAGIC, totalsize, off_struct, off_strings,
                      off_rsv, tree["version"], tree["last_comp"], tree["boot_cpu"],
                      len(strings_padded), len(out))
    return hdr + rsv + bytes(out) + strings_padded


def get_children(node, name):
    return [c for c in node["children"] if c["name"] == name]


def main():
    if len(sys.argv) != 4:
        print(__doc__)
        return 1
    infit, rootfs, outfit = sys.argv[1:4]
    data = open(infit, "rb").read()
    tree = parse_fdt(data)
    root = tree["root"]
    if get_children(root, "rootfs"):
        print("FIT already has /rootfs node, replacing it")
        root["children"] = [c for c in root["children"] if c["name"] != "rootfs"]
    rdata = open(rootfs, "rb").read()
    crc = zlib.crc32(rdata) & 0xFFFFFFFF
    sha1 = hashlib.sha1(rdata).digest()
    node = {
        "name": "rootfs",
        "props": [("data-size", struct.pack(">I", len(rdata)))],
        "children": [
            {"name": "hash-1",
             "props": [("algo", b"crc32\0"), ("value", struct.pack(">I", crc))],
             "children": []},
            {"name": "hash-2",
             "props": [("algo", b"sha1\0"), ("value", sha1)],
             "children": []},
        ],
    }
    kids = root["children"]
    idx = next((i for i, c in enumerate(kids) if c["name"] == "configurations"), len(kids))
    kids.insert(idx, node)
    blob = build_fdt(tree)
    open(outfit, "wb").write(blob)
    print("wrote %s: %d bytes, rootfs size=%d crc32=%08x sha1=%s" % (
        outfit, len(blob), len(rdata), crc, sha1.hex()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
