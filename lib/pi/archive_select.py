#!/usr/bin/env python3
"""Pick the files `pi5 archive` moves to Google Drive today (used by lib/pi/archive.sh).

Files under the given directories (relative to --root) whose modification time is older
than --keep-days are eligible, oldest first. They are taken until --cap-bytes (what is
left of today's upload allowance) would be exceeded; the rest wait for a later day.
Writes the chosen paths (relative to --root, one per line, for rclone --files-from)
to --out and prints a JSON summary.
"""

import argparse
import json
import os
import sys
import time


def eligible(root, dirs, keep_days, now):
    cutoff = now - keep_days * 86400
    out = []
    for d in dirs:
        base = os.path.join(root, d)
        for dirpath, _dirs, files in os.walk(base):
            for name in files:
                full = os.path.join(dirpath, name)
                try:
                    st = os.lstat(full)
                except OSError:
                    continue
                if not os.path.isfile(full) or os.path.islink(full):
                    continue
                if st.st_mtime < cutoff:
                    out.append((st.st_mtime, os.path.relpath(full, root), st.st_size))
    out.sort()
    return out


def choose(files, cap_bytes):
    chosen, used = [], 0
    for _mtime, rel, size in files:
        if used + size > cap_bytes:
            break  # strictly oldest first: never skip ahead to smaller, newer files
        chosen.append(rel)
        used += size
    return chosen, used


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--dir", action="append", default=[], dest="dirs")
    ap.add_argument("--keep-days", type=float, required=True)
    ap.add_argument("--cap-bytes", type=int, required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--now", type=float, default=None)
    a = ap.parse_args(argv)
    files = eligible(a.root, a.dirs, a.keep_days, a.now if a.now is not None else time.time())
    chosen, used = choose(files, max(0, a.cap_bytes))
    with open(a.out, "w") as f:
        f.write("".join(p + "\n" for p in chosen))
    total = sum(s for _m, _r, s in files)
    json.dump({"eligible_files": len(files), "eligible_bytes": total, "selected_files": len(chosen),
               "selected_bytes": used, "deferred_files": len(files) - len(chosen),
               "deferred_bytes": total - used}, sys.stdout)
    print()
    return 0


if __name__ == "__main__":
    sys.exit(main())
