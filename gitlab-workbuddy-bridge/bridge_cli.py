#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
bridge_cli — GitLab × WorkBuddy 双向同步的「唯一驱动核心」。

设计原则
--------
- 本环境 WorkBuddy 不会把 Agent Mail 自动实例化成独立任务，也没有程序化建任务 API；
  gitlab MCP server 在定时自动化上下文也可能未加载。因此「唯一可信通道」是：
  **自动化用 Bash 调本 CLI 完成全部 GitLab I/O，WorkBuddy 只负责 AI 分析**。
- 本 CLI 与 n8n / Agent Mail / webhook 没有任何耦合——入站纯靠「轮询」：
  * 新项目：轮询 `GET /projects` 与注册表 diff；
  * 页面操作：轮询 `GET /projects/:id/events`（覆盖 Issue/MR/评论/Wiki/里程碑/push 全部）。
- 所有中文均经 UTF-8 文件传入（自动化 Write 一个 op.json 再 Bash 调本 CLI），
  不走 Windows 命令行参数，避免编码问题。

调用范式
--------
  python bridge_cli.py --json-file OP.json
  OP.json 形如 {"op":"sync"} 或 {"op":"issue_note","project":9,"iid":2,"body":"中文…"}

op 清单
------
  低层（透传 gitlab_mcp_server 的 REST 函数，返回单 JSON 行）：
    events / issue_get / mr_get / project_get / project_list /
    issue_create / issue_update / issue_note / mr_note /
    wiki_upsert / milestone_create / label_ensure / repo_tree / file_get / user_me
  高层（本 CLI 自带的编排能力）：
    sync        一次拿到「新项目 + 待处理事件队列 + 各项目事件水位」，供 AI 处理
    new_projects 仅返回尚未接入的 GitLab 项目（含 README/目录上下文）
    onboard     对新项目建脚手架（标签/里程碑/Wiki/任务卡）+ 写注册表
    respond     在 Issue/MR 上贴「带审计脚注」的 WorkBuddy 回应
    selfcheck   连通性 + 注册表统计，用于快速诊断
  工具：
    registry_patch  安全合并写回 registry.json
"""
import os
import sys
import json
import base64
import urllib.parse
from datetime import datetime, timezone, timedelta

HERE = os.path.dirname(os.path.abspath(__file__))
SECRETS = os.path.join(HERE, "..", ".secrets", "gitlab_pat.txt")
REGISTRY = os.path.join(HERE, "registry.json")

# WorkBuddy 自动回写时统一携带的审计脚注（防回环判据：note 正文含此串即视为自己写的）
WB_FOOTNOTE = "— 由 WorkBuddy 自动处理（对该项目说『继续 {key} 的处理』可延续）"
WB_TASK_PREFIX = "🤖 WorkBuddy 任务"


# --------------------------------------------------------------------------
# 加载 gitlab_mcp_server 模块（复用其 gl_api 与 t_* REST 实现，单一事实源）
# --------------------------------------------------------------------------
def load_server():
    import importlib.util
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


def q(s):
    """URL-encode a GitLab project id / path segment."""
    return urllib.parse.quote(str(s), safe="")


def now_iso():
    return datetime.now(timezone(timedelta(hours=8))).strftime("%Y-%m-%dT%H:%M:%S+08:00")


# --------------------------------------------------------------------------
# 注册表读写
# --------------------------------------------------------------------------
def read_registry():
    if os.path.exists(REGISTRY):
        with open(REGISTRY, encoding="utf-8") as f:
            return json.load(f)
    return {"projects": {}}


def write_registry(reg):
    with open(REGISTRY, "w", encoding="utf-8") as f:
        json.dump(reg, f, ensure_ascii=False, indent=2)


# 这些顶层键按「元数据」处理（dict 则 update），不要误并入 projects
META_KEYS = {"_last_run", "_meta", "_note"}


def op_registry_patch(spec):
    """安全合并写回 registry.json。

    规则：
    - 键为 "projects" 且值为 dict：递归合并到各项目子项；
    - 键属于 META_KEYS（_last_run/_meta/_note）：按顶层元数据 update/覆盖；
    - 其余一律视为「项目键」，合并进 projects[键]（含尚未登记的新项目，自动创建子项）。
    这样既支持 `{"patch":{"wb-loop-test":{"last_event_id":N}}}`（已登记项目）与
    `{"patch":{"全新项目":{"gitlab_project_id":16,...}}}`（新项目），也支持
    `{"patch":{"_last_run":{...}}}`。
    """
    patch = spec.get("patch", {})
    reg = read_registry()
    projects = reg.setdefault("projects", {})
    for k, v in patch.items():
        if k == "projects" and isinstance(v, dict):
            for pk, pv in v.items():
                if isinstance(pv, dict) and isinstance(projects.get(pk), dict):
                    projects[pk].update(pv)
                else:
                    projects[pk] = pv
        elif k in META_KEYS:
            if isinstance(v, dict) and isinstance(reg.get(k), dict):
                reg[k].update(v)
            else:
                reg[k] = v
        else:
            pk = projects.setdefault(k, {})
            if isinstance(v, dict):
                pk.update(v)
            else:
                projects[k] = v
    write_registry(reg)
    return {"ok": True, "projects": list(projects.keys())}


def project_key_by_id(pid):
    reg = read_registry()
    for k, v in reg.get("projects", {}).items():
        if v.get("gitlab_project_id") == pid:
            return k
    return None


# --------------------------------------------------------------------------
# 低层取数辅助（直接走 server.gl_api，避免双重 JSON 编解码）
# --------------------------------------------------------------------------
def _gl(G, method, path, params=None, body=None):
    return G.gl_api(method, path, params=params, body=body)


def _decode_file(G, pid, fn):
    r = _gl(G, "GET", f"projects/{q(pid)}/repository/files/{q(fn)}?ref=HEAD")
    if not r["ok"] or not r["data"]:
        return None
    c = r["data"].get("content")
    if r["data"].get("encoding") == "base64" and c:
        try:
            c = base64.b64decode(c).decode("utf-8", "replace")
        except Exception:
            c = None
    return c


# --------------------------------------------------------------------------
# 高层：检测新项目
# --------------------------------------------------------------------------
def _detect_new_projects(G):
    reg = read_registry()
    known = {v.get("gitlab_project_id") for v in reg.get("projects", {}).values()
             if v.get("gitlab_project_id")}
    found, page = [], 1
    while True:
        r = _gl(G, "GET", "projects", {"per_page": 100, "page": page})
        if not r["ok"] or not r["data"]:
            break
        for p in r["data"]:
            # 跳过待删除 / 正在删除的项目（GitLab 删除后会重命名为
            # *-deletion_scheduled-N 并短暂可见，不应被当作新项目接管）
            if p.get("marked_for_deletion"):
                continue
            if "deletion_scheduled" in (p.get("path_with_namespace") or ""):
                continue
            if p.get("id") in known:
                continue
            found.append(p)
        if len(r["data"]) < 100:
            break
        page += 1
    return found


def _prefetch_project_context(G, pid):
    tree = None
    r = _gl(G, "GET", f"projects/{q(pid)}/repository/tree", {"per_page": 50})
    if r["ok"]:
        tree = [f.get("path") for f in r["data"]]
    readme = None
    for fn in ("README.md", "readme.md", "README.rst", "README"):
        readme = _decode_file(G, pid, fn)
        if readme:
            break
    return {"tree": tree, "readme": readme}


# --------------------------------------------------------------------------
# 高层：事件抓取与归一化
# --------------------------------------------------------------------------
def _current_max_event_id(G, pid):
    r = _gl(G, "GET", f"projects/{q(pid)}/events", {"per_page": 1, "sort": "desc"})
    if r["ok"] and r["data"]:
        return r["data"][0].get("id", 0)
    return 0


def _fetch_events(G, pid, after_id, limit=25):
    out, page = [], 1
    while len(out) < limit:
        r = _gl(G, "GET", f"projects/{q(pid)}/events",
                {"per_page": 100, "page": page, "sort": "asc"})
        if not r["ok"] or not r["data"]:
            break
        for e in r["data"]:
            if e.get("id", 0) > after_id:
                out.append(e)
                if len(out) >= limit:
                    break
        if len(r["data"]) < 100:
            break
        page += 1
    return out


def _build_event_item(G, key, pid, e, v):
    """把一条 GitLab event 归一化为待办项；返回 None 表示跳过（防回环/默认忽略）。"""
    note = e.get("note")
    # 1) WorkBuddy 自己写的评论 -> 跳过（防回环）
    if note and WB_FOOTNOTE.split("（")[0] in (note.get("body") or ""):
        return None

    tt = e.get("target_type")
    an = e.get("action_name")

    # 2) 评论（note）
    if note:
        noteable = note.get("noteable_type")
        iid = note.get("noteable_iid")
        ctx = {"note_body": note.get("body"), "noteable_type": noteable}
        if noteable == "Issue":
            ir = _gl(G, "GET", f"projects/{q(pid)}/issues/{iid}")
            if ir["ok"] and ir["data"]:
                ctx["parent_title"] = ir["data"].get("title")
                ctx["parent_state"] = ir["data"].get("state")
                ctx["parent_desc"] = ir["data"].get("description")
                if (ir["data"].get("title") or "").startswith(WB_TASK_PREFIX):
                    return None  # 我们自己任务卡上的评论
        elif noteable == "MergeRequest":
            mr = _gl(G, "GET", f"projects/{q(pid)}/merge_requests/{iid}")
            if mr["ok"] and mr["data"]:
                ctx["parent_title"] = mr["data"].get("title")
                ctx["parent_state"] = mr["data"].get("state")
                ctx["parent_desc"] = mr["data"].get("description")
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "note", "action": an, "target_iid": iid,
                "context": ctx, "created_at": e.get("created_at")}

    # 3) Issue / WorkItem
    if tt in ("Issue", "WorkItem"):
        if (e.get("target_title") or "").startswith(WB_TASK_PREFIX):
            return None  # 自己的任务卡
        ir = _gl(G, "GET", f"projects/{q(pid)}/issues/{e['target_iid']}")
        ctx = {}
        if ir["ok"] and ir["data"]:
            ctx = {"title": ir["data"].get("title"), "state": ir["data"].get("state"),
                   "description": ir["data"].get("description"),
                   "labels": ir["data"].get("labels")}
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "issue", "action": an, "target_iid": e["target_iid"],
                "context": ctx, "created_at": e.get("created_at")}

    # 4) Merge Request
    if tt == "MergeRequest":
        mr = _gl(G, "GET", f"projects/{q(pid)}/merge_requests/{e['target_iid']}")
        ctx = {}
        if mr["ok"] and mr["data"]:
            ctx = {"title": mr["data"].get("title"), "state": mr["data"].get("state"),
                   "description": mr["data"].get("description")}
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "merge_request", "action": an, "target_iid": e["target_iid"],
                "context": ctx, "created_at": e.get("created_at")}

    # 5) Wiki
    if tt == "WikiPage":
        if v.get("sync_wiki") is False:
            return None
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "wiki", "action": an, "target_title": e.get("target_title"),
                "context": {"title": e.get("target_title")},
                "created_at": e.get("created_at")}

    # 6) Milestone
    if tt == "Milestone":
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "milestone", "action": an, "target_title": e.get("target_title"),
                "context": {"title": e.get("target_title")},
                "created_at": e.get("created_at")}

    # 7) push（默认忽略，除非项目显式 sync_push=true）
    if an == "pushed":
        if not v.get("sync_push"):
            return None
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "push", "action": an,
                "context": {"push_data": e.get("push_data")},
                "created_at": e.get("created_at")}

    return None  # 其它类型（如快照、release 旧事件）默认忽略


# --------------------------------------------------------------------------
# 高层 op 实现
# --------------------------------------------------------------------------
def op_sync(spec):
    G = load_server()
    dry = bool(spec.get("dry_run"))
    reg = read_registry()
    projects = reg.get("projects", {})
    # 只要登记了 gitlab_project_id 且未显式 disabled，都纳入事件同步
    # （早期手工登记的项可能用不同 bridge_status 取值，一并兼容）
    active = {k: v for k, v in projects.items()
              if v.get("gitlab_project_id") and v.get("bridge_status") != "disabled"}

    new_projects, events, frontier, seeded = [], [], {}, []

    # A. 新项目检测（含 README / 目录上下文预取）
    try:
        for p in _detect_new_projects(G):
            key = p["path_with_namespace"].split("/")[-1]
            ctx = _prefetch_project_context(G, p["id"])
            new_projects.append({
                "id": p["id"], "path": p["path_with_namespace"],
                "web_url": p.get("web_url"), "name": p.get("name"),
                "description": p.get("description"),
                "tree": ctx["tree"], "readme": ctx["readme"],
                "suggested_key": key,
            })
    except Exception as ex:
        new_projects = {"_error": str(ex)[:400]}

    # B. 各活跃项目的事件队列
    for key, v in active.items():
        pid = v.get("gitlab_project_id")
        lei = v.get("last_event_id")
        try:
            if lei is None:
                # 首次接入：把水位设为当前最大事件 id，避免回放历史
                mx = _current_max_event_id(G, pid)
                if not dry:
                    op_registry_patch({"patch": {key: {"last_event_id": mx}}})
                seeded.append(key)
                frontier[key] = mx
                continue
            for e in _fetch_events(G, pid, lei, limit=25):
                item = _build_event_item(G, key, pid, e, v)
                if item:
                    events.append(item)
            if events:
                frontier[key] = max(it["event_id"] for it in events
                                    if it["project_key"] == key)
        except Exception as ex:
            frontier[key] = {"_error": str(ex)[:400]}

    return {
        "ok": True,
        "new_projects": new_projects if isinstance(new_projects, list) else new_projects,
        "events": events,
        "frontier": frontier,
        "seeded": seeded,
        "generated_at": now_iso(),
    }


def op_new_projects(spec):
    G = load_server()
    try:
        out = []
        for p in _detect_new_projects(G):
            key = p["path_with_namespace"].split("/")[-1]
            ctx = _prefetch_project_context(G, p["id"])
            out.append({"id": p["id"], "path": p["path_with_namespace"],
                        "web_url": p.get("web_url"), "name": p.get("name"),
                        "description": p.get("description"),
                        "tree": ctx["tree"], "readme": ctx["readme"],
                        "suggested_key": key})
        return {"ok": True, "new_projects": out}
    except Exception as ex:
        return {"ok": False, "error": str(ex)[:400]}


def op_onboard(spec):
    """对新项目建脚手架（标签/里程碑/Wiki/任务卡）+ 写注册表。AI 随后用 respond/wiki_upsert 补中文计划。"""
    G = load_server()
    pid = spec["project"]
    # 取项目元信息
    pr = _gl(G, "GET", f"projects/{q(pid)}")
    if not pr["ok"] or not pr["data"]:
        return {"ok": False, "error": "project_get failed: " + str(pr.get("data"))[:200]}
    p = pr["data"]
    path = p.get("path_with_namespace")
    key = spec.get("key") or path.split("/")[-1]
    web_url = p.get("web_url")

    # 标签
    _gl(G, "POST", f"projects/{q(pid)}/labels",
        body={"name": "wb::managed", "color": "#428BCA",
              "description": "由 WorkBuddy 桥接自动处理/接管"})

    # 里程碑
    _gl(G, "POST", f"projects/{q(pid)}/milestones",
        body={"title": "桥接启用 v1",
              "description": "GitLab × WorkBuddy 双向同步已启用"})

    # Wiki 设计页（占位，待 AI 写计划）
    wiki_title = "GitLab × WorkBuddy 桥接设计"
    _gl(G, "PUT", f"projects/{q(pid)}/wikis/{q(wiki_title)}",
        body={"title": wiki_title,
              "content": "（待 WorkBuddy 接管后写入：设计 / 计划 / 结果 三栏）"})

    # 任务卡 Issue
    issue = _gl(G, "POST", f"projects/{q(pid)}/issues",
                body={"title": f"{WB_TASK_PREFIX}：{key}",
                      "description": _task_issue_body(key),
                      "labels": "wb::managed"})
    iid = issue["data"].get("iid") if issue["ok"] and issue.get("data") else None

    # 写注册表（含 last_event_id 水位，避免入职即回放历史）
    lei = _current_max_event_id(G, pid)
    patch = {key: {
        "gitlab_project_id": pid,
        "path_with_namespace": path,
        "web_url": web_url,
        "workbuddy_task_key": key,
        "managed_label": "wb::managed",
        "bridge_status": "active",
        "wiki": wiki_title,
        "main_issue_iid": iid,
        "auto_scaffolded_at": now_iso(),
        "last_event_id": lei,
    }}
    op_registry_patch({"patch": patch})

    return {"ok": True, "key": key, "issue_iid": iid, "wiki": wiki_title,
            "last_event_id": lei}


def _task_issue_body(key):
    return (
        "## 🤖 WorkBuddy 已接管本项目\n\n"
        "本 Issue 是 GitLab × WorkBuddy 桥接的**任务面**：WorkBuddy 会读取本项目内容、"
        "自动分析 GitLab 上的操作（Issue / 评论 / MR / Wiki / 里程碑），并把结果写回此处。\n\n"
        "### 接管清单\n"
        "- [ ] 读取 README 与仓库结构\n"
        "- [ ] 生成《项目接管与执行计划》\n"
        "- [ ] 持续监听页面操作并自动回应\n\n"
        f"> 想与本项目「对话」：在 WorkBuddy 任意任务中输入 **继续 {key} 的处理** 即可聚焦。"
    )


def op_respond(spec):
    """在 Issue/MR 上贴「带审计脚注」的 WorkBuddy 回应。"""
    G = load_server()
    pid = spec["project"]
    iid = spec["iid"]
    target = spec.get("target", "issue")
    body = spec.get("body", "")
    key = spec.get("key") or project_key_by_id(pid)
    footnote = WB_FOOTNOTE.format(key=key) if key else WB_FOOTNOTE.split("（")[0]
    full = (body + "\n\n" + footnote) if body else footnote
    if target == "mr":
        r = _gl(G, "POST", f"projects/{q(pid)}/merge_requests/{iid}/notes",
                body={"body": full})
    else:
        r = _gl(G, "POST", f"projects/{q(pid)}/issues/{iid}/notes",
                body={"body": full})
    return r


def op_selfcheck(spec):
    G = load_server()
    me = _gl(G, "GET", "user")
    reg = read_registry()
    projects = reg.get("projects", {})
    active = [k for k, v in projects.items()
              if v.get("bridge_status") == "active"]
    return {
        "ok": me["ok"],
        "bot_user": (me.get("data") or {}).get("username"),
        "registered_projects": len(projects),
        "active_projects": len(active),
        "gitlab_url": G.GITLAB_URL,
    }


# --------------------------------------------------------------------------
# op 分派表
# --------------------------------------------------------------------------
DISPATCH = {
    # 低层透传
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
    "repo_tree": "t_repo_tree",
    "file_get": "t_file_get",
    "user_me": "t_user_me",
    # 注：hook_list / hook_create 已从调度中移除——桥接改为纯轮询，不再依赖 webhook。
    # 高层编排
    "sync": "op_sync",
    "new_projects": "op_new_projects",
    "onboard": "op_onboard",
    "respond": "op_respond",
    "selfcheck": "op_selfcheck",
}


def main():
    if len(sys.argv) < 3 or sys.argv[1] != "--json-file":
        sys.stderr.write("usage: bridge_cli.py --json-file OP.json\n")
        sys.exit(2)
    with open(sys.argv[2], encoding="utf-8") as f:
        spec = json.load(f)
    op = spec.pop("op", None)

    if op == "registry_patch":
        out = op_registry_patch(spec)
        sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        return

    if op not in DISPATCH:
        sys.stdout.write(json.dumps({"ok": False, "error": f"unknown op: {op}"},
                                    ensure_ascii=False) + "\n")
        sys.exit(1)

    G = load_server()
    handler_name = DISPATCH[op]
    if handler_name.startswith("op_"):
        handler = globals()[handler_name]
        out = handler(spec)
        # 高层 op 返回 dict
        if isinstance(out, dict):
            sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        else:
            sys.stdout.write(json.dumps({"ok": True, "result": out},
                                        ensure_ascii=False) + "\n")
    else:
        handler = getattr(G, handler_name)
        out = handler(spec)
        sys.stdout.write(out if isinstance(out, str) else
                        json.dumps(out, ensure_ascii=False))
        sys.stdout.write("\n")


if __name__ == "__main__":
    main()
