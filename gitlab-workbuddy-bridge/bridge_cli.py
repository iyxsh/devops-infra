#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Bridge CLI — self-contained GitLab I/O for the GitLab x WorkBuddy sync automation.

Why this exists: the gitlab MCP *server* may not be loaded in a scheduled
automation's tool index (observed: gl_* tools absent in a 21:30 run). To keep
the bridge working regardless of MCP trust/loading state, the automation drives
GitLab through this CLI via Bash. WorkBuddy still does all AI reasoning; this
script only performs the REST I/O (UTF-8 safe, PAT read from env or .secrets).

Usage:
  python bridge_cli.py --json-file OP.json
where OP.json is one object, e.g.:
  {"op":"events","project":9,"per_page":50,"sort":"desc"}
  {"op":"issue_get","project":9,"iid":2}
  {"op":"issue_note","project":9,"iid":2,"body":"中文回应…"}
  {"op":"wiki_upsert","project":9,"title":"GitLab × WorkBuddy 桥接设计","content":"…"}
All text is read from a UTF-8 file, so no Windows argv encoding issues.
Output: a single JSON line (the tool result) to stdout.
"""
import os
import sys
import json
import importlib.util

HERE = os.path.dirname(os.path.abspath(__file__))
SECRETS = os.path.join(HERE, "..", ".secrets", "gitlab_pat.txt")

DISPATCH = {
    "events": "t_project_events",
    "issue_get": "t_issue_get",
    "mr_get": "t_mr_get",
    "project_get": "t_project_get",
    "project_list": "t_project_list",
    "issue_create": "t_issue_create",
    "issue_update": "t_issue_update",
    "issue_note": "t_issue_note",
    "mr_note": "t_mr_note",
    "wiki_upsert": "t_wiki_upsert",
    "milestone_create": "t_milestone_create",
    "label_ensure": "t_label_ensure",
    "hook_list": "t_hook_list",
    "hook_create": "t_hook_create",
    "repo_tree": "t_repo_tree",
    "file_get": "t_file_get",
    "user_me": "t_user_me",
}

REGISTRY = os.path.join(HERE, "registry.json")


def op_registry_patch(spec):
    """Merge a patch dict into registry.json (safe top-level + project sub-dict
    merge). spec: {"patch": {"<projectKey>": {"last_event_id": N}, "_last_run": {...}}}.
    Returns the merged registry as JSON."""
    patch = spec.get("patch", {})
    reg = {}
    if os.path.exists(REGISTRY):
        with open(REGISTRY, encoding="utf-8") as f:
            reg = json.load(f)
    for k, v in patch.items():
        if (k in reg and isinstance(reg.get(k), dict) and isinstance(v, dict)):
            reg[k].update(v)
        else:
            reg[k] = v
    with open(REGISTRY, "w", encoding="utf-8") as f:
        json.dump(reg, f, ensure_ascii=False, indent=2)
    return reg


def load_server():
    spec = importlib.util.spec_from_file_location(
        "gms", os.path.join(HERE, "gitlab_mcp_server.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    if not mod.TOKEN and os.path.exists(SECRETS):
        with open(SECRETS, encoding="utf-8") as f:
            mod.TOKEN = f.read().strip()
    if not mod.GITLAB_URL:
        mod.GITLAB_URL = "http://gitlab.local"
    return mod


def main():
    if len(sys.argv) < 3 or sys.argv[1] != "--json-file":
        sys.stderr.write("usage: bridge_cli.py --json-file OP.json\n")
        sys.exit(2)
    with open(sys.argv[2], encoding="utf-8") as f:
        spec = json.load(f)
    op = spec.pop("op", None)
    if op == "registry_patch":
        out = op_registry_patch(spec)
        sys.stdout.write(json.dumps({"ok": True, "projects": list(out.get("projects", {}).keys())}))
        sys.stdout.write("\n")
        return
    if op not in DISPATCH:
        print(json.dumps({"ok": False, "error": f"unknown op: {op}"}))
        sys.exit(1)
    g = load_server()
    handler = getattr(g, DISPATCH[op])
    out = handler(spec)
    # handler returns a JSON string already; print as-is (single line)
    if isinstance(out, str):
        sys.stdout.write(out)
    else:
        sys.stdout.write(json.dumps(out, ensure_ascii=False))
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
