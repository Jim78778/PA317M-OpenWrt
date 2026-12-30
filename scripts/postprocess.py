#!/usr/bin/env python3
"""Post-process OpenWrt sysupgrade tar for JCG PA317M:
 - inject vendor /rootfs hash node (data-size + crc32 + sha1) into kernel FIT
 - repack tar exactly like scripts/sysupgrade-tar.sh
 - re-append fwtool metadata
usage: postprocess.py <built_sysupgrade.bin> <workdir> <fwtool_bin> <out.bin>
"""
import json
import os
import shutil
import subprocess
import sys
import tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fit_add_rootfs as FA  # noqa: E402


def main():
    src, workdir, fwtool, out = sys.argv[1:5]
    raw = open(src, "rb").read()

    k = raw.find(b'"metadata_version"')
    if k < 0:
        raise SystemExit("metadata json not found in %s" % src)
    jstart = raw.rfind(b"{", 0, k)
    jend = raw.find(b"\n", raw.find(b'"version"', k)) + 1
    meta = raw[jstart:jend]
    json.loads(meta)
    print("metadata:", meta.decode()[:200].replace("\n", " "))

    with tarfile.open(src, "r:") as tf:
        names = tf.getnames()
        board_dir = None
        for n in names:
            if n.endswith("/CONTROL"):
                board_dir = n.rsplit("/", 1)[0]
                break
        if not board_dir:
            raise SystemExit("CONTROL not found in tar: %r" % names[:5])
        print("tar dir:", board_dir)

        if os.path.isdir(workdir):
            shutil.rmtree(workdir)
        bdir = os.path.join(workdir, board_dir)
        os.makedirs(bdir)
        for name in ("CONTROL", "kernel", "root"):
            m = tf.getmember(board_dir + "/" + name)
            f = tf.extractfile(m)
            with open(os.path.join(bdir, name), "wb") as o:
                shutil.copyfileobj(f, o)
            print("extracted", name, m.size)

    fit_in = os.path.join(bdir, "kernel.orig")
    os.rename(os.path.join(bdir, "kernel"), fit_in)
    r = subprocess.run(
        [sys.executable, os.path.join(HERE, "fit_add_rootfs.py"),
         fit_in, os.path.join(bdir, "root"), os.path.join(bdir, "kernel")],
        check=True, capture_output=True, text=True)
    print(r.stdout.strip())
    os.remove(fit_in)

    out_tar = os.path.join(workdir, "sysupgrade.tar")
    subprocess.run(["tar", "--sort=name", "--owner=0", "--group=0",
                    "--numeric-owner", "-cf", out_tar, board_dir],
                   cwd=workdir, check=True)

    p = subprocess.run([fwtool, "-I", "-", out_tar], input=meta, check=True)
    shutil.copyfile(out_tar, out)
    print("wrote", out, os.path.getsize(out), "bytes")


if __name__ == "__main__":
    sys.exit(main())
