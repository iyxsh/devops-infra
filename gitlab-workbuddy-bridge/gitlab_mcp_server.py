#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
GitLab MCP Server (stdlib-only, no external deps).

Exposes a minimal Model Context Protocol (MCP) stdio server that lets an AI
agent (WorkBuddy) read/write a self-managed GitLab instance. All GitLab calls
go through the REST API v4 using a Personal/Project Access Token.

Env vars:
  GITLAB_URL   base URL, default http://gitlab.local
  GITLAB_TOKEN PRIVATE-TOKEN (api scope). Keep this secret; never commit.

Launch (WorkBuddy mcp.json, user-level):
  {
    "mcpServers": {
      "gitlab": {
        "command": "C:\\\\Users\\\\pc\\\\.workbuddy\\\\binaries\\\\python\\\\versions\\\\3.13.12\\\\python.exe",
        "args": ["E:\\\\data\\\\gitCode\\\\AIO\\\\devops-infra\\\\gitlab-workbuddy-bridge\\\\gitlab_mcp_server.py"],
        "env": { "GITLAB_URL": "http://gitlab.local", "GITLAB_TOKEN": "glpat-xxxx" }
      }
    }
  }

NOTE: GitLab CE (free) has NO Epics/Roadmap (Premium-gated). Planning uses
Issues + Labels + Milestones + Wiki + Issue Boards instead.
"""

import os
import sys
import json
import urllib.request
import urllib.error
import urllib.parse

# ★ 默认值必须带端口或确认 80 有监听：缺端口的 http://gitlab.local 会被本机
#   沙箱/系统代理接走并返回 502（静默失败，业务层会误判成「没有数据」）。2026-09-25 实测。
#   2026-10-01 世代修正：FreeBSD 全量主 192.168.10.10 监听 :80（failover DNS 跟随活跃节点），
#   旧默认 :8080（WSL2 备机端口）在主世代不通（E95 实测 p8080=False）。
GITLAB_URL = os.environ.get("GITLAB_URL", "http://gitlab.local").rstrip("/")
TOKEN = os.environ.get("GITLAB_TOKEN", "")


# --------------------------------------------------------------------------
# GitLab REST helper
# --------------------------------------------------------------------------
def gl_api(method, path, params=None, body=None):
    url = GITLAB_URL + "/api/v4/" + path.lstrip("/")
    if params:
        url += "?" + urllib.parse.urlencode(params, doseq=True)
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("PRIVATE-TOKEN", TOKEN)
    req.add_header("Content-Type", "application/json")
    req.add_header("Accept", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            text = resp.read().decode("utf-8", "replace")
            return {"ok": True, "status": resp.status,
                    "data": (json.loads(text) if text else None)}
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")
        try:
            detail = json.loads(detail).get("message", detail)
        except Exception:
            pass
        return {"ok": False, "status": e.code, "data": str(detail)[:600]}
    except Exception as e:  # network / timeout
        return {"ok": False, "status": 0, "data": str(e)[:600]}


def _enc(obj):
    return json.dumps(obj, ensure_ascii=False)


# --------------------------------------------------------------------------
# Tool implementations. Each returns a string (the text content).
# --------------------------------------------------------------------------
def t_project_get(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    r = gl_api("GET", f"projects/{pid}")
    if not r["ok"]:
        return _enc(r)
    p = r["data"]
    return _enc({
        "id": p.get("id"), "path": p.get("path_with_namespace"),
        "name": p.get("name"), "description": p.get("description"),
        "default_branch": p.get("default_branch"), "web_url": p.get("web_url"),
        "namespace": (p.get("namespace") or {}).get("full_path"),
    })


def t_project_list(args):
    params = {}
    for k in ("per_page", "page", "membership", "search", "owned",
              "min_access_level", "simple"):
        if args.get(k) is not None:
            params[k] = args[k]
    r = gl_api("GET", "projects", params)
    if not r["ok"]:
        return _enc(r)
    return _enc([{"id": p.get("id"), "path": p.get("path_with_namespace"),
                  "name": p.get("name"), "web_url": p.get("web_url"),
                  "created_at": p.get("created_at"),
                  "last_activity_at": p.get("last_activity_at"),
                  "marked_for_deletion": p.get("marked_for_deletion", False)}
                 for p in (r["data"] or [])])


def t_issue_list(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    params = {}
    for k in ("state", "labels", "milestone", "search", "per_page"):
        if args.get(k) is not None:
            params[k] = args[k]
    r = gl_api("GET", f"projects/{pid}/issues", params)
    if not r["ok"]:
        return _enc(r)
    return _enc([{"iid": i.get("iid"), "title": i.get("title"),
                  "state": i.get("state"), "labels": i.get("labels"),
                  "web_url": i.get("web_url")} for i in (r["data"] or [])])


def t_issue_create(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    body = {"title": args["title"]}
    if args.get("description"):
        body["description"] = args["description"]
    if args.get("labels"):
        body["labels"] = args["labels"]
    if args.get("issue_type"):
        # 工作项类型：issue / incident / task / test_case（CE 下 Epic 为 group 级，不可用）
        body["issue_type"] = args["issue_type"]
    if args.get("milestone_id"):
        body["milestone_id"] = args["milestone_id"]
    r = gl_api("POST", f"projects/{pid}/issues", body=body)
    if not r["ok"]:
        return _enc(r)
    i = r["data"]
    return _enc({"iid": i.get("iid"), "title": i.get("title"),
                 "web_url": i.get("web_url"), "labels": i.get("labels")})


def t_issue_update(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    iid = args["iid"]
    body = {}
    for k in ("title", "description", "state_event", "labels", "milestone_id",
              "add_labels", "remove_labels"):
        if args.get(k) is not None:
            body[k] = args[k]
    r = gl_api("PUT", f"projects/{pid}/issues/{iid}", body=body)
    return _enc(r)


def t_issue_move(args):
    """把 Issue 迁移到另一个项目（GitLab 官方跨项目迁移 API）。

    POST /projects/:id/issues/:iid/move {to_project_id}
    语义（官方）：在目标项目**复制**该 issue，并在源项目**关闭**它；双方自动加系统 note
    留痕；**不删除**。目标 iid 会重新分配，返回值里给出新 iid。
    用途：内容不属于当前项目、被提错位置时，把工作项重新分派到匹配的项目。
    """
    pid = urllib.parse.quote(str(args["project"]), safe="")
    iid = args["iid"]
    to_pid = args["to_project_id"]
    r = gl_api("POST", f"projects/{pid}/issues/{iid}/move",
               body={"to_project_id": to_pid})
    if not r["ok"]:
        return _enc(r)
    i = r["data"] or {}
    return _enc({"ok": True, "status": r["status"], "data": {
        "iid": i.get("iid"), "id": i.get("id"), "project_id": i.get("project_id"),
        "title": i.get("title"), "state": i.get("state"),
        "labels": i.get("labels"), "issue_type": i.get("issue_type"),
        "web_url": i.get("web_url")}})


def t_issue_note(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    body = {"body": args["body"]}
    r = gl_api("POST", f"projects/{pid}/issues/{args['iid']}/notes", body=body)
    if not r["ok"]:
        return _enc(r)
    n = r["data"]
    return _enc({"id": n.get("id"), "body": n.get("body"),
                 "created_at": n.get("created_at")})


def t_milestone_create(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    body = {"title": args["title"]}
    if args.get("description"):
        body["description"] = args["description"]
    if args.get("due_date"):
        body["due_date"] = args["due_date"]
    r = gl_api("POST", f"projects/{pid}/milestones", body=body)
    return _enc(r)


def t_label_ensure(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    name = args["name"]
    body = {"name": name, "color": args.get("color", "#428BCA")}
    if args.get("description"):
        body["description"] = args["description"]
    # try create; if 409 (exists) treat as success
    r = gl_api("POST", f"projects/{pid}/labels", body=body)
    if r["status"] == 409:
        return _enc({"ok": True, "status": "exists", "name": name})
    return _enc(r)


def t_wiki_upsert(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    title = args["title"]
    body = {"title": title, "content": args["content"]}
    # GitLab wiki PUT creates-or-updates by title
    r = gl_api("PUT", f"projects/{pid}/wikis/{urllib.parse.quote(title, safe='')}",
               body=body)
    if not r["ok"] and r["status"] == 404:
        r = gl_api("POST", f"projects/{pid}/wikis", body=body)
    return _enc(r)


def t_mr_list(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    params = {}
    if args.get("state"):
        params["state"] = args["state"]
    r = gl_api("GET", f"projects/{pid}/merge_requests", params)
    if not r["ok"]:
        return _enc(r)
    return _enc([{"iid": m.get("iid"), "title": m.get("title"),
                  "state": m.get("state"), "web_url": m.get("web_url")}
                 for m in (r["data"] or [])])


def t_mr_note(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    body = {"body": args["body"]}
    r = gl_api("POST", f"projects/{pid}/merge_requests/{args['iid']}/notes",
               body=body)
    return _enc(r)


def t_issue_notes(args):
    """读取 Issue 的评论历史（排除系统 note）。用于让 AI 看到讨论上下文
    （手动提交的工作项常带一串往来提问/答复，等价于聊天对话历史）。"""
    pid = urllib.parse.quote(str(args["project"]), safe="")
    iid = args["iid"]
    per_page = args.get("per_page", 100)
    r = gl_api("GET", f"projects/{pid}/issues/{iid}/notes",
               {"sort": "asc", "per_page": per_page})
    if not r["ok"]:
        return _enc(r)
    out = []
    for n in (r["data"] or []):
        if n.get("system"):
            continue
        out.append({
            "id": n.get("id"),
            "author": (n.get("author") or {}).get("username"),
            "body": n.get("body"),
            "created_at": n.get("created_at"),
        })
    return _enc(out)


def t_hook_list(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    r = gl_api("GET", f"projects/{pid}/hooks")
    return _enc(r)


def t_hook_create(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    body = {"url": args["url"], "token": args.get("token", ""),
            "enable_ssl_verification": False}
    events = args.get("events", ["issue", "note", "merge_request", "wiki_page",
                                 "push", "work_item"])
    keymap = {
        "push": "push_events", "issue": "issues_events",
        "note": "note_events", "merge_request": "merge_requests_events",
        "wiki_page": "wiki_page_events", "work_item": "work_item_events",
        "milestone": "milestone_events",
    }
    for e in events:
        if e in keymap:
            body[keymap[e]] = True
    r = gl_api("POST", f"projects/{pid}/hooks", body=body)
    return _enc(r)


def t_repo_tree(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    params = {"per_page": args.get("per_page", 50)}
    if args.get("path"):
        params["path"] = args["path"]
    if args.get("ref"):
        params["ref"] = args["ref"]
    if args.get("recursive"):
        params["recursive"] = "true"
    r = gl_api("GET", f"projects/{pid}/repository/tree", params)
    if not r["ok"]:
        return _enc(r)
    return _enc([{"path": f.get("path"), "name": f.get("name"),
                  "type": f.get("type"), "size": f.get("size")}
                 for f in (r["data"] or [])])


def t_file_get(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    fpath = urllib.parse.quote(str(args["path"]), safe="")
    ref = args.get("ref", "HEAD")
    r = gl_api("GET", f"projects/{pid}/repository/files/{fpath}?ref="
               + urllib.parse.quote(ref, safe=""))
    if not r["ok"]:
        return _enc(r)
    d = r["data"] or {}
    content = d.get("content")
    if d.get("encoding") == "base64" and content:
        try:
            import base64
            content = base64.b64decode(content).decode("utf-8", "replace")
        except Exception:
            pass
    return _enc({"path": d.get("path"), "size": d.get("size"),
                 "encoding": d.get("encoding"), "content": content})


def t_project_events(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    params = {}
    for k in ("per_page", "page", "sort", "after", "before",
              "target_type", "action"):
        if args.get(k) is not None:
            params[k] = args[k]
    r = gl_api("GET", f"projects/{pid}/events", params)
    if not r["ok"]:
        return _enc(r)
    return _enc([{
        "id": e.get("id"), "action_name": e.get("action_name"),
        "target_type": e.get("target_type"), "target_iid": e.get("target_iid"),
        "target_id": e.get("target_id"), "target_title": e.get("target_title"),
        "created_at": e.get("created_at"), "author_id": e.get("author_id"),
        "author_username": e.get("author_username"),
        "push_data": e.get("push_data"), "note": e.get("note"),
    } for e in (r["data"] or [])])


def t_issue_get(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    r = gl_api("GET", f"projects/{pid}/issues/{args['iid']}")
    if not r["ok"]:
        return _enc(r)
    i = r["data"]
    # issue_type：Incident/Task/Test Case 等工作项类型，provenance 架构下用于
    # 决定「对话整理回写」的归类；缺失会导致无法按工作项类型区分处理。
    return _enc({"iid": i.get("iid"), "id": i.get("id"),
                 "title": i.get("title"),
                 "description": i.get("description"), "state": i.get("state"),
                 "labels": i.get("labels"), "issue_type": i.get("issue_type"),
                 "web_url": i.get("web_url"),
                 "author": (i.get("author") or {}).get("username")})


def t_mr_get(args):
    pid = urllib.parse.quote(str(args["project"]), safe="")
    r = gl_api("GET", f"projects/{pid}/merge_requests/{args['iid']}")
    if not r["ok"]:
        return _enc(r)
    m = r["data"]
    return _enc({"iid": m.get("iid"), "title": m.get("title"),
                 "description": m.get("description"), "state": m.get("state"),
                 "web_url": m.get("web_url"),
                 "author": (m.get("author") or {}).get("username")})


def t_user_me(args):
    return _enc(gl_api("GET", "user"))


# --------------------------------------------------------------------------
# Tool registry
# --------------------------------------------------------------------------
TOOLS = [
    ("gl_project_get", "Get a GitLab project by id or path_with_namespace. Returns id, path, web_url, namespace.",
     {"project": {"type": "string", "description": "project id or path_with_namespace"}}, ["project"], t_project_get),
    ("gl_project_list", "List GitLab projects (paginated). Used for polling-based new-project detection: diff returned ids against registry.json.",
     {"per_page": {"type": "integer", "description": "default 20"}, "page": {"type": "integer"},
      "membership": {"type": "boolean", "description": "only projects the bot is a member of"},
      "search": {"type": "string"}}, [], t_project_list),
    ("gl_issue_list", "List issues of a project (filter by state/labels/search).",
     {"project": {"type": "string"}, "state": {"type": "string", "description": "opened|closed|all"},
      "labels": {"type": "string", "description": "comma list e.g. wb::plan"},
      "search": {"type": "string"}, "per_page": {"type": "integer"}},
     ["project"], t_issue_list),
    ("gl_issue_create", "Create an issue. Use labels to categorise and milestone_id to schedule.",
     {"project": {"type": "string"}, "title": {"type": "string"},
      "description": {"type": "string"}, "labels": {"type": "string"},
      "milestone_id": {"type": "integer"}}, ["project", "title"], t_issue_create),
    ("gl_issue_update", "Update an issue: change title/desc, close/reopen (state_event), labels, milestone.",
     {"project": {"type": "string"}, "iid": {"type": "integer"}, "title": {"type": "string"},
      "description": {"type": "string"}, "state_event": {"type": "string", "description": "close|reopen"},
      "labels": {"type": "string"}, "add_labels": {"type": "string"},
      "remove_labels": {"type": "string"}, "milestone_id": {"type": "integer"}},
     ["project", "iid"], t_issue_update),
    ("gl_issue_move", "Move an issue to another project (official cross-project transfer). Copies to target, closes in source, keeps system notes on both; not deleted. Target iid is reassigned.",
     {"project": {"type": "string"}, "iid": {"type": "integer"},
      "to_project_id": {"type": "integer", "description": "destination project id"}},
     ["project", "iid", "to_project_id"], t_issue_move),
    ("gl_issue_note", "Post a comment/note on an issue. Use for progress, results, and back-links.",
     {"project": {"type": "string"}, "iid": {"type": "integer"}, "body": {"type": "string"}},
     ["project", "iid", "body"], t_issue_note),
    ("gl_issue_notes", "List an issue's non-system comment history (discussion context, oldest first).",
     {"project": {"type": "string"}, "iid": {"type": "integer"},
      "per_page": {"type": "integer", "description": "default 100"}},
     ["project", "iid"], t_issue_notes),
    ("gl_milestone_create", "Create a milestone (iteration/release) for a project.",
     {"project": {"type": "string"}, "title": {"type": "string"}, "description": {"type": "string"},
      "due_date": {"type": "string", "description": "YYYY-MM-DD"}}, ["project", "title"], t_milestone_create),
    ("gl_label_ensure", "Create a label if missing (idempotent; 409 -> exists).",
     {"project": {"type": "string"}, "name": {"type": "string"}, "color": {"type": "string"},
      "description": {"type": "string"}}, ["project", "name"], t_label_ensure),
    ("gl_wiki_upsert", "Create or update a wiki page by title. Use for design docs / plans / results.",
     {"project": {"type": "string"}, "title": {"type": "string"}, "content": {"type": "string"}},
     ["project", "title", "content"], t_wiki_upsert),
    ("gl_mr_list", "List merge requests of a project.",
     {"project": {"type": "string"}, "state": {"type": "string"}}, ["project"], t_mr_list),
    ("gl_mr_note", "Post a review comment / summary on a merge request.",
     {"project": {"type": "string"}, "iid": {"type": "integer"}, "body": {"type": "string"}},
     ["project", "iid", "body"], t_mr_note),
    ("gl_hook_list", "List existing project webhooks (for idempotent setup).",
     {"project": {"type": "string"}}, ["project"], t_hook_list),
    ("gl_hook_create", "Register a project webhook for given events (default issue/note/MR/wiki/push/work_item).",
     {"project": {"type": "string"}, "url": {"type": "string"}, "token": {"type": "string"},
      "events": {"type": "array", "items": {"type": "string"}}}, ["project", "url"], t_hook_create),
    ("gl_repo_tree", "List repository files/folders of a project (default branch). Use to understand project layout before analysis.",
     {"project": {"type": "string"}, "path": {"type": "string", "description": "subdir, default root"},
      "ref": {"type": "string", "description": "branch/tag/sha, default HEAD"},
      "recursive": {"type": "boolean"}, "per_page": {"type": "integer"}},
     ["project"], t_repo_tree),
    ("gl_file_get", "Read a file's text content from the repository (README, source, docs). Returns decoded UTF-8 text.",
     {"project": {"type": "string"}, "path": {"type": "string", "description": "e.g. README.md"},
      "ref": {"type": "string", "description": "branch/tag/sha, default HEAD"}},
     ["project", "path"], t_file_get),
    ("gl_project_events", "Poll a project's activity stream (Events API). PRIMARY inbound channel for bidirectional sync: captures issues/MR/notes/wiki/milestone/push etc. Returns id (monotonic), action_name, target_type, target_iid, target_title, created_at, author_id, note body for comments. Use 'after' (ISO) or per_page+sort=asc to fetch only new events since last_event_id.",
     {"project": {"type": "string"}, "per_page": {"type": "integer", "description": "default 20, use 50"},
      "page": {"type": "integer"}, "sort": {"type": "string", "description": "asc|desc, default desc"},
      "after": {"type": "string", "description": "ISO8601, only events after this time"},
      "before": {"type": "string"}, "target_type": {"type": "string", "description": "issue|merge_request|note|milestone|wiki|push|epic"},
      "action": {"type": "string"}}, ["project"], t_project_events),
    ("gl_issue_get", "Get one issue's full content (title, description, labels, state, author). Use before composing a WB response to an issue event.",
     {"project": {"type": "string"}, "iid": {"type": "integer"}}, ["project", "iid"], t_issue_get),
    ("gl_mr_get", "Get one merge request's full content. Use before composing a WB review on an MR event.",
     {"project": {"type": "string"}, "iid": {"type": "integer"}}, ["project", "iid"], t_mr_get),
    ("gl_user_me", "Return the authenticated bot user (sanity / identity check). Also use 'id' to skip bot-authored events and prevent loops.",
     {}, [], t_user_me),
]


# --------------------------------------------------------------------------
# MCP stdio JSON-RPC loop (newline-delimited)
# --------------------------------------------------------------------------
def send(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except Exception:
            continue
        method = msg.get("method")
        mid = msg.get("id")

        if method == "initialize":
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "protocolVersion": "2024-11-05",
                "capabilities": {"tools": {"listChanged": False}},
                "serverInfo": {"name": "gitlab-mcp", "version": "0.1.0"}}})
        elif method == "notifications/initialized":
            continue
        elif method == "ping":
            send({"jsonrpc": "2.0", "id": mid, "result": {}})
        elif method == "tools/list":
            tools = [{
                "name": n, "description": d,
                "inputSchema": {"type": "object", "properties": p,
                                "required": req}
            } for (n, d, p, req, _) in TOOLS]
            send({"jsonrpc": "2.0", "id": mid, "result": {"tools": tools}})
        elif method == "tools/call":
            name = msg.get("params", {}).get("name")
            args = msg.get("params", {}).get("arguments", {}) or {}
            handler = next((h for (n, _, _, _, h) in TOOLS if n == name), None)
            if handler is None:
                send({"jsonrpc": "2.0", "id": mid, "result": {
                    "content": [{"type": "text", "text": "unknown tool: " + str(name)}],
                    "isError": True}})
                continue
            try:
                out = handler(args)
            except Exception as e:
                out = _enc({"ok": False, "error": str(e)})
            send({"jsonrpc": "2.0", "id": mid, "result": {
                "content": [{"type": "text", "text": out}], "isError": False}})
        else:
            if mid is not None:
                send({"jsonrpc": "2.0", "id": mid, "error": {
                    "code": -32601, "message": "method not found: " + str(method)}})


if __name__ == "__main__":
    main()
