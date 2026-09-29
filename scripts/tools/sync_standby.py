#!/usr/bin/env python3
"""P7 M4 — Windows-orchestrated PRIMARY -> STANDBY sync (pull-push model).

Replaces the original plan's "primary push mirror -> standby" (blocked: host cannot
reach standby through the Windows firewall). Windows reaches BOTH ends, so the
orchestrator pulls from PRIMARY and pushes to STANDBY.

Design (see docs/FREEBSD-PRIMARY-MIGRATION-PLAN.md §12):
  - Single Active Writer: only the active node writes; the other is passive.
  - Mirror-follows-active: external mirrors (atomgit/CNB) run ONLY on active node.
  - This script syncs repo data PRIMARY -> STANDBY. It must NOT enable the standby's
    external mirrors (they stay disabled on the passive node).

Phase 1 (this file): git mirror (4.1 replacement) for the 7 core projects.
Phase 2+ (TODO): project Export/Import metadata (4.2), n8n PG dump/restore (4.3),
  CI vars / runner token (4.4), uploads/LFS/registry (4.5).

Usage:
  python sync_standby.py --dry-run            # validate, no pushes
  python sync_standby.py --project devops-infra   # POC single project
  python sync_standby.py                        # sync all 7
"""
import os
import sys
import subprocess
import tempfile
import shutil
import argparse

SECRET_DIR = os.path.normpath(os.path.join(os.path.dirname(__file__), "..", "..", ".secrets"))
ENV_PATH = os.path.join(SECRET_DIR, "sync_standby.env")


def load_env(path):
    d = {}
    if not os.path.exists(path):
        sys.exit(f"[FATAL] missing {path}")
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        d[k.strip()] = v.strip()
    return d


ENV = load_env(ENV_PATH)
PRIMARY_URL = ENV["PRIMARY_URL"].rstrip("/")
PRIMARY_PAT = ENV["PRIMARY_PAT"]
STANDBY_URL = ENV["STANDBY_URL"].rstrip("/")
STANDBY_PAT = ENV["STANDBY_PAT"]
NS = "iyxsh"

# 7 core projects (isolated-vm-freebsd-deletion_scheduled-8 excluded: scheduled for deletion)
PROJECTS = ["devops-infra", "ci-images", "ZSK", "ZM", "AutoCADAI", "AstrologAsStar", "swisseph"]


def mirror_url(base, pat, proj):
    host = base[len("http://"):]
    return f"http://oauth2:{pat}@{host}/{NS}/{proj}.git"


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def git_mirror(proj, dry_run=False):
    ns_proj = f"{NS}/{proj}"
    src = mirror_url(PRIMARY_URL, PRIMARY_PAT, proj)
    dst = mirror_url(STANDBY_URL, STANDBY_PAT, proj)
    print(f"[mirror] {ns_proj}")
    tmp = tempfile.mkdtemp(prefix=f"mirror-{proj}-")
    try:
        c1 = run(["git", "clone", "--mirror", src, tmp])
        if c1.returncode != 0:
            print(f"  [FAIL clone] {c1.stderr.strip()[:400]}")
            return False
        if dry_run:
            print(f"  [dry-run] clone OK; would push heads+tags (force) to {dst}")
            return True
        # Push branches + tags with force. Deliberately EXCLUDE GitLab hidden
        # refs (refs/merge-requests/*, refs/keep-around/*, etc.) which reject on
        # push ("deny updating a hidden ref"). This also avoids deleting any
        # refs that exist only on the standby.
        c2 = run(["git", "-C", tmp, "push", "--force", dst,
                  "refs/heads/*:refs/heads/*", "refs/tags/*:refs/tags/*"])
        if c2.returncode != 0:
            print(f"  [FAIL push]\n{c2.stderr.strip()[-600:]}")
            return False
        print(f"  [ok] pushed heads+tags -> {dst}")
        return True
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--project", help="sync only one project (POC)")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()
    projs = [args.project] if args.project else PROJECTS
    ok = fail = 0
    for p in projs:
        if git_mirror(p, args.dry_run):
            ok += 1
        else:
            fail += 1
    print(f"DONE ok={ok} fail={fail}")


if __name__ == "__main__":
    main()
