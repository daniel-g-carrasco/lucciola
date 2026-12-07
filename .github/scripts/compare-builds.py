#!/usr/bin/env python3
"""Two builds of the same tree, file by file (docs/SECURITY-CLAIMS.md C13, item E4).

    compare-builds.py FIRST_ROOT SECOND_ROOT [--summary FILE] [--limit N]

FIRST_ROOT and SECOND_ROOT are the root file systems of two images built
from the same commit and the same base digest, minutes apart (build.yml
builds the second one with --no-cache when asked for a double build). Every
path is compared by type, mode, owner, size, modification time, extended
attributes, symlink target and, for regular files, the SHA-256 of the
content. A difference means the build put something into the image that
the source does not decide: a timestamp, a cache, a random value, a
download that changed in between.

The report goes to stdout and, with --summary, to that file (the step
summary). Exit 0 when the two trees are the same, 1 when they differ,
2 on a usage error or an unreadable root.
"""
import argparse
import hashlib
import os
import stat
import sys

# Kernel-provided or always regenerated at boot, never part of what ships.
SKIP_TOP = {"proc", "sys", "dev", "run", "tmp"}


def entry(path):
    st = os.lstat(path)
    try:
        xattrs = tuple(sorted((n, os.getxattr(path, n, follow_symlinks=False))
                              for n in os.listxattr(path, follow_symlinks=False)))
    except OSError:
        xattrs = ()
    meta = (stat.S_IFMT(st.st_mode), stat.S_IMODE(st.st_mode), st.st_uid, st.st_gid)
    if stat.S_ISREG(st.st_mode):
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for block in iter(lambda: f.read(1 << 20), b""):
                h.update(block)
        content = (st.st_size, h.hexdigest())
    elif stat.S_ISLNK(st.st_mode):
        content = (os.readlink(path),)
    elif stat.S_ISCHR(st.st_mode) or stat.S_ISBLK(st.st_mode):
        content = (st.st_rdev,)
    else:
        content = ()
    return {"meta": meta, "content": content, "mtime": int(st.st_mtime), "xattrs": xattrs}


def walk(root):
    out = {}
    for dirpath, dirnames, filenames in os.walk(root):
        rel_dir = os.path.relpath(dirpath, root)
        if rel_dir == ".":
            dirnames[:] = [d for d in dirnames if d not in SKIP_TOP]
        for name in dirnames + filenames:
            full = os.path.join(dirpath, name)
            rel = os.path.normpath(os.path.join(rel_dir, name))
            out[rel] = entry(full)
    return out


def compare(a, b):
    diff = {"only in the first build": [], "only in the second build": [],
            "content": [], "type, mode or owner": [], "modification time": [],
            "extended attributes": []}
    for p in sorted(a.keys() - b.keys()):
        diff["only in the first build"].append(p)
    for p in sorted(b.keys() - a.keys()):
        diff["only in the second build"].append(p)
    for p in sorted(a.keys() & b.keys()):
        x, y = a[p], b[p]
        if x["meta"] != y["meta"]:
            diff["type, mode or owner"].append(p)
        elif x["content"] != y["content"]:
            diff["content"].append(p)
        if x["mtime"] != y["mtime"]:
            diff["modification time"].append(p)
        if x["xattrs"] != y["xattrs"]:
            diff["extended attributes"].append(p)
    return diff


def report(diff, total, limit):
    lines = ["### Two builds of the same tree (C13)", ""]
    n = sum(len(v) for v in diff.values())
    if n == 0:
        lines.append(f"The same: {total} paths, every one equal in type, mode, owner, "
                     "content, modification time and extended attributes.")
        return lines
    paths = len(set().union(*diff.values()))
    lines.append(f"**{paths} of {total} paths differ.** By kind:")
    lines.append("")
    for kind, items in diff.items():
        if not items:
            continue
        lines.append(f"- {kind}: {len(items)}")
        for p in items[:limit]:
            lines.append(f"  - `/{p}`")
        if len(items) > limit:
            lines.append(f"  - ... and {len(items) - limit} more")
    return lines


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("first")
    ap.add_argument("second")
    ap.add_argument("--summary")
    ap.add_argument("--limit", type=int, default=40)
    args = ap.parse_args()
    for root in (args.first, args.second):
        if not os.path.isdir(root):
            print(f"compare-builds: {root} is not a directory", file=sys.stderr)
            return 2
    a, b = walk(args.first), walk(args.second)
    diff = compare(a, b)
    lines = report(diff, len(a.keys() | b.keys()), args.limit)
    text = "\n".join(lines) + "\n"
    sys.stdout.write(text)
    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as f:
            f.write(text)
    return 1 if any(diff.values()) else 0


if __name__ == "__main__":
    sys.exit(main())
