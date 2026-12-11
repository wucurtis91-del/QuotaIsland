#!/usr/bin/env python3
"""Publish one complete local orchestration snapshot for QuotaIsland's task list."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import stat
import tempfile
import time
import uuid

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--run", type=int, required=True, help="Increasing run ID, e.g. UTC YYYYMMDDHHMMSS")
p.add_argument("--revision", type=int, required=True, help="Increasing snapshot number within this run")
p.add_argument("--child", action="append", default=[], metavar="NAME=STATE")
p.add_argument("--end", action="store_true", help="Remove this run from the island")
a = p.parse_args()
try:
    parent = str(uuid.UUID(os.environ.get("CODEX_THREAD_ID", "")))
except ValueError:
    p.error("Run from the parent orchestration session with CODEX_THREAD_ID set")
if not all(0 < n < 2**63 for n in (a.run, a.revision)) or len(a.child) > 64 or a.end and a.child:
    p.error("Invalid run, revision, child count or end marker")
children = {}
for entry in a.child:
    name, _, state = entry.rpartition("=")
    if not name or len(name) > 80 or not name.isprintable() or name in children or state not in {"running", "done", "failed", "stopped", "unknown"}:
        p.error("Each child needs a unique printable name and a valid state")
    children[name] = state
directory = Path("/tmp") / ("quotaisland-work-" + str(os.getuid()))
directory.mkdir(mode=0o700, exist_ok=True)
info = directory.lstat()
if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
    p.error("Snapshot directory is not private to the current user")
target = directory / (parent + ".json")
with os.fdopen(os.open(directory / ".lock", os.O_CREAT | os.O_NOFOLLOW | os.O_RDWR, 0o600), "a+") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    previous = json.loads(target.read_text()) if target.exists() else {}
    if (a.run, a.revision) <= (previous.get("run", 0), previous.get("revision", 0)) or (previous.get("end") and previous["run"] == a.run):
        p.error("A newer snapshot or an end marker already exists")
    now = time.time()
    snapshot = dict(version=1, parent=parent, run=a.run, revision=a.revision, end=a.end, updated=now,
                    started=previous["started"] if previous.get("run") == a.run else now, children=children)
    with tempfile.NamedTemporaryFile("w", dir=directory, delete=False) as out:
        json.dump(snapshot, out, ensure_ascii=False)
    os.replace(out.name, target)
    # Keep tombstones long enough to reject delayed messages without accumulating old conversations.
    for other in directory.glob("*.json"):
        if other != target and now - other.lstat().st_mtime > 86400:
            other.unlink(missing_ok=True)
