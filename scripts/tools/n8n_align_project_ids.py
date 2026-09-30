#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
n8n_align_project_ids.py — n8n 工作流内 GitLab 项目 ID 对齐器

背景
----
备机 → 主机迁移（E67）用「项目 Export/Import」搬仓库，**项目 ID 会在目标实例上重新
分配**。E69 只把工作流里的 host:port 改成主机，没有改 project id，于是所有工作流仍
指向旧 ID —— 在主机上那是**另一个项目**（例如旧 id 5 = devops-infra，主机 id 5 = ZM）。
表现：wf-08 审批卡建不进 devops-infra、wf-11/wf-13 找不到工作项。

本工具把工作流节点里硬编码的 `/projects/<old>` 批量改成 `/projects/<new>`。

安全约束
--------
- 默认 **dry-run**，只报告，不写。
- `--apply` 前强制先做全量备份（JSON 落到 --backup-dir）。
- ★ 写入走**内部 API + 会话**（`/rest/login` → `PATCH /rest/workflows/{id}`）。
  原因：公共 API 的 `POST /api/v1/workflows/{id}/deactivate` 在本实例的 API Key
  权限下返回 **403**；而内部 PATCH **在 ACTIVE 态下也能持久化节点改动**（实测
  versionId 变更、改动回读生效）。「必须先 deactivate 才能改节点」这条只对公共
  API 成立——不要把它套到内部端点上。
- ★★ **改完必须发布**：`PATCH` 只保存新草稿版本，`activeVersionId` 仍指向旧版 ⇒
  实际执行的是旧版（表现为「改了却没生效」，且因旧 ID 指向别的项目还会 404）。
  必须再 `POST /rest/workflows/{id}/activate {"versionId": <新>}`，并回读校验
  `activeVersionId == versionId`。
- 幂等：目标 ID 已正确的工作流跳过，不重复改写。

用法
----
  # 看哪些工作流需要改
  python scripts/tools/n8n_align_project_ids.py --old 5 --new 3
  # 真改（先备份，改完自动发布）
  python scripts/tools/n8n_align_project_ids.py --old 5 --new 3 --apply
  # 只把「已保存但未发布」的草稿发布掉（改崩/漏发布后的补救）
  python scripts/tools/n8n_align_project_ids.py --publish-pending --apply

环境
----
  N8N_URL / N8N_API_KEY，默认 http://192.168.10.10:5678 与 .secrets/n8n_api_key.txt
"""

import argparse
import http.cookiejar
import json
import os
import pathlib
import re
import sys
import time
import urllib.error
import urllib.request

# scripts/tools/x.py -> parents[0]=tools, [1]=scripts, [2]=仓库根
REPO = pathlib.Path(__file__).resolve().parents[2]
SECRETS = REPO / ".secrets"

N8N_URL = os.environ.get("N8N_URL", "http://192.168.10.10:5678")
API_KEY = os.environ.get("N8N_API_KEY") or (
    (SECRETS / "n8n_api_key.txt").read_text(encoding="utf-8").strip()
    if (SECRETS / "n8n_api_key.txt").exists() else "")

PAT = re.compile(r"/projects/(\d+)")


_SESSION = None


def session():
    """内部 API 会话（owner 权限）。公共 API 的 API Key 在 deactivate 上会 403。"""
    global _SESSION
    if _SESSION is not None:
        return _SESSION
    acct = SECRETS / "n8n_account.txt"
    if not acct.exists():
        sys.exit("缺少 .secrets/n8n_account.txt（两行：邮箱 / 口令）")
    lines = [l.strip() for l in acct.read_text(encoding="utf-8").splitlines() if l.strip()]
    cj = http.cookiejar.CookieJar()
    op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
    req = urllib.request.Request(
        N8N_URL + "/rest/login", method="POST",
        data=json.dumps({"emailOrLdapLoginId": lines[0], "password": lines[1]}).encode(),
        headers={"Content-Type": "application/json"})
    with op.open(req, timeout=30) as r:
        r.read()
    _SESSION = op
    return op


def api(path, method="GET", payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(N8N_URL + path, data=data, method=method,
                                 headers={"Content-Type": "application/json",
                                          "Accept": "application/json"})
    try:
        with session().open(req, timeout=40) as r:
            body = r.read().decode()
            return r.status, (json.loads(body) if body else {})
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:300]


def unwrap(d):
    return d.get("data", d) if isinstance(d, dict) else d


def scan(wf, old):
    """返回 (命中次数, 是否需要改写)。"""
    blob = json.dumps(wf.get("nodes", []), ensure_ascii=False)
    return len([m for m in PAT.findall(blob) if m == old])


def rewrite(nodes, old, new):
    def fix(v):
        if isinstance(v, str):
            return PAT.sub(lambda m: "/projects/%s" % (new if m.group(1) == old else m.group(1)), v)
        if isinstance(v, list):
            return [fix(x) for x in v]
        if isinstance(v, dict):
            return {k: fix(x) for k, x in v.items()}
        return v
    return fix(nodes)


def publish(wid):
    """把当前草稿版本设为激活版本（PATCH 只存草稿，不发布就不会生效）。"""
    _, cur = api("/rest/workflows/%s" % wid)
    cw = unwrap(cur)
    vid = cw.get("versionId")
    if not vid:
        return False, "no versionId"
    st, _ = api("/rest/workflows/%s/activate" % wid, "POST", {"versionId": vid})
    if st != 200:
        return False, "activate %s" % st
    _, after = api("/rest/workflows/%s" % wid)
    aw = unwrap(after)
    return aw.get("activeVersionId") == vid, aw.get("activeVersionId")


# ---------------------------------------------------------------------------
# E80 挂账落地：REPO_MAP / PROJECTS 与 GitLab 项目真值实时对账
# ---------------------------------------------------------------------------

WF15_ID = "M7NQJ0Yrrsq39Zv9"   # wf-15 发布晋升编排（归一化参数 REPO_MAP）
WF04_ID = "K3zd7gstRa5R2jX7"   # wf-04 三端镜像漂移（项目清单 PROJECTS）

GITLAB_URL = os.environ.get("GITLAB_URL", "http://192.168.10.10:80")


def gitlab_truth():
    """GitLab 项目真值表 {path_with_namespace: id}，排除 deletion_scheduled。"""
    pat = (SECRETS / "gitlab_pat.txt").read_text(encoding="utf-8").strip()
    req = urllib.request.Request(
        GITLAB_URL + "/api/v4/projects?per_page=100",
        headers={"PRIVATE-TOKEN": pat})
    with urllib.request.urlopen(req, timeout=30) as r:
        projects = json.loads(r.read().decode())
    return {p["path_with_namespace"]: p["id"] for p in projects
            if "deletion_scheduled" not in p["path_with_namespace"]}


def check_repo_map(apply):
    """wf-15 REPO_MAP 数值 + wf-04 PROJECTS 覆盖 vs GitLab 真值；--apply 修数值。"""
    truth = gitlab_truth()
    print("GitLab 真值（%s，排除 deletion_scheduled）：%d 项目"
          % (GITLAB_URL, len(truth)))
    for path, pid in sorted(truth.items(), key=lambda kv: kv[1]):
        print("  %d = %s" % (pid, path))

    bad = 0

    # ---- wf-15 REPO_MAP ----
    w15 = unwrap(api("/rest/workflows/%s" % WF15_ID)[1])
    node = [n for n in w15["nodes"] if n["name"] == "归一化参数"][0]
    js = node["parameters"]["jsCode"]
    entries = re.findall(r"'([^']+)':\s*\{\s*gitlabProjectId:\s*(\d+)", js)
    print("\nwf-15 REPO_MAP（%d 条）：" % len(entries))
    mism = []
    for path, mapped in entries:
        real = truth.get(path)
        if real is None:
            print("  [BAD ] %-28s 映射 %s，但 GitLab 无此项目" % (path, mapped))
            mism.append((path, mapped)); bad += 1
        elif str(real) != mapped:
            print("  [BAD ] %-28s 映射 %s ≠ 真值 %s" % (path, mapped, real))
            mism.append((path, mapped)); bad += 1
        else:
            print("  [ OK ] %-28s %s" % (path, mapped))
    missing_map = set(truth) - {p for p, _ in entries}
    if missing_map:
        print("  [WARN] 真值中未被 REPO_MAP 覆盖：%s"
              % ", ".join(sorted(missing_map)))

    if mism and apply:
        new_js = js
        for path, _ in mism:
            new_js = re.sub(
                r"('%s':\s*\{\s*gitlabProjectId:\s*)\d+" % re.escape(path),
                lambda m: m.group(1) + str(truth[path]), new_js)
        node["parameters"]["jsCode"] = new_js
        s2, _ = api("/rest/workflows/%s" % WF15_ID, "PATCH", {
            "name": w15.get("name"), "nodes": w15.get("nodes"),
            "connections": w15.get("connections", {}),
            "settings": w15.get("settings", {})})
        if s2 != 200:
            print("  [FAIL] wf-15 PATCH -> %s" % s2); bad += 1
        elif w15.get("active"):
            good, info = publish(WF15_ID)
            print("  [ OK ] wf-15 REPO_MAP 已修复并发布" if good
                  else "  [FAIL] wf-15 发布失败 %s" % info)
            bad += 0 if good else 1

    # ---- wf-04 PROJECTS 覆盖 ----
    w04 = unwrap(api("/rest/workflows/%s" % WF04_ID)[1])
    node4 = [n for n in w04["nodes"] if n["name"] == "项目清单"][0]
    paths = re.findall(r"gitlab:\s*'([^']+)'", node4["parameters"]["jsCode"])
    print("\nwf-04 PROJECTS（%d 条）：" % len(paths))
    for p in paths:
        print("  [%s ] %s" % ("OK" if p in truth else "BAD", p))
        if p not in truth:
            bad += 1
    miss4 = set(truth) - set(paths)
    extra4 = set(paths) - set(truth)
    if miss4:
        print("  [WARN] 未纳入漂移扫描：%s" % ", ".join(sorted(miss4)))
        bad += len(miss4)

    print("\n" + "-" * 68)
    print("对账结果：%s" % ("一致" if bad == 0 else "%d 处不一致" % bad))
    return bad


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--old", help="迁移前的旧项目 ID（--publish-pending / --check-repo-map 时不需要）")
    ap.add_argument("--new", help="目标实例上的真实项目 ID（--publish-pending / --check-repo-map 时不需要）")
    ap.add_argument("--apply", action="store_true", help="真正写入（默认 dry-run）")
    ap.add_argument("--backup-dir", default=str(REPO / ".workbuddy" / "tmp" / "n8n_wf_backup"))
    ap.add_argument("--only", default="", help="只处理名字含该子串的工作流")
    ap.add_argument("--publish-pending", action="store_true",
                    help="不改内容，只把 activeVersionId!=versionId 的工作流发布掉")
    ap.add_argument("--check-repo-map", action="store_true",
                    help="E80 对账：wf-15 REPO_MAP 数值 + wf-04 PROJECTS 覆盖 vs GitLab 真值（--apply 修数值）")
    args = ap.parse_args()

    if not API_KEY:
        sys.exit("缺少 N8N_API_KEY / .secrets/n8n_api_key.txt")
    if args.check_repo_map:
        sys.exit(0 if check_repo_map(args.apply) == 0 else 1)
    if not args.publish_pending and not (args.old and args.new):
        sys.exit("需要 --old 与 --new（或用 --publish-pending / --check-repo-map）")

    st, d = api("/rest/workflows?limit=100")
    if st != 200:
        sys.exit("拉取工作流失败: %s %s" % (st, d))
    wfs = unwrap(d)

    # ★ 内部列表端点不含 nodes，必须逐个取详情才能扫描
    detailed = []
    for w in wfs:
        if args.only and args.only not in (w.get("name") or ""):
            continue
        _, full = api("/rest/workflows/%s" % w.get("id"))
        detailed.append(unwrap(full))

    if args.publish_pending:
        print("n8n %s  |  发布未生效的草稿版本 %s"
              % (N8N_URL, "" if args.apply else "(DRY-RUN)"))
        print("-" * 68)
        pend = [w for w in detailed
                if w.get("active") and w.get("versionId") != w.get("activeVersionId")]
        for w in pend:
            print("  %-40s %s -> %s" % ((w.get("name") or "")[:40],
                                        str(w.get("activeVersionId"))[:8],
                                        str(w.get("versionId"))[:8]))
        if not pend:
            print("  (全部已发布)")
            return
        if not args.apply:
            print("\n[DRY-RUN] 未发布。加 --apply 执行。")
            return
        ok = fail = 0
        for w in pend:
            good, info = publish(w.get("id"))
            if good:
                print("  %-40s [ OK ] 已发布" % (w.get("name") or "")[:40]); ok += 1
            else:
                print("  %-40s [FAIL] %s" % ((w.get("name") or "")[:40], info)); fail += 1
        print("-" * 68)
        print("成功 %d / 失败 %d" % (ok, fail))
        sys.exit(0 if fail == 0 else 1)

    targets = []
    for w in detailed:
        n = scan(w, args.old)
        if n:
            targets.append((w, n))

    print("n8n %s  |  对齐 /projects/%s -> /projects/%s  %s"
          % (N8N_URL, args.old, args.new, "" if args.apply else "(DRY-RUN)"))
    print("-" * 68)
    for w, n in targets:
        print("  %-44s %d 处  id=%s" % ((w.get("name") or "")[:44], n, w.get("id")))
    if not targets:
        print("  (无需改写)")
        return
    print("-" * 68)
    print("  合计 %d 个工作流" % len(targets))

    if not args.apply:
        print("\n[DRY-RUN] 未写入。加 --apply 执行。")
        return

    # 备份（写前强制）
    bdir = pathlib.Path(args.backup_dir)
    bdir.mkdir(parents=True, exist_ok=True)
    ts = time.strftime("%Y%m%d-%H%M%S")
    for w, _ in targets:
        (bdir / ("%s-%s.json" % (w.get("id"), ts))).write_text(
            json.dumps(w, ensure_ascii=False, indent=1), encoding="utf-8")
    print("\n[备份] %d 份 -> %s" % (len(targets), bdir))

    ok = fail = 0
    for w, _ in targets:
        wid, wname = w.get("id"), (w.get("name") or "")[:40]
        was_active = bool(w.get("active"))
        old_vid = w.get("versionId")
        # 内部 PATCH：ACTIVE 态下也能持久化节点改动（无需 deactivate）
        new_nodes = rewrite(w.get("nodes", []), args.old, args.new)
        s2, _ = api("/rest/workflows/%s" % wid, "PATCH", {
            "name": w.get("name"),
            "nodes": new_nodes,
            "connections": w.get("connections", {}),
            "settings": w.get("settings", {}),
        })
        if s2 != 200:
            print("  %-40s [FAIL] patch %s" % (wname, s2)); fail += 1; continue
        # 回读校验：改动必须真的落盘，且激活态不能被写丢
        s3, after = api("/rest/workflows/%s" % wid)
        aw = unwrap(after)
        blob = json.dumps(aw.get("nodes", []), ensure_ascii=False)
        left_old = len([m for m in PAT.findall(blob) if m == args.old])
        now_active = aw.get("active")
        new_vid = aw.get("versionId")
        if left_old:
            print("  %-40s [FAIL] 回读仍有 %d 处 /projects/%s" % (wname, left_old, args.old))
            fail += 1; continue
        if was_active and not now_active:
            print("  %-40s [WARN] 改写成功但被停用（原 active）" % wname); fail += 1; continue
        # ★ 发布：不发布则 activeVersionId 仍指向旧版，改动不会被执行
        pub_note = ""
        if was_active:
            good, info = publish(wid)
            if not good:
                print("  %-40s [FAIL] 发布失败 %s" % (wname, info)); fail += 1; continue
            pub_note = "  已发布"
        print("  %-40s [ OK ] %d 处已改  active=%s  version %s->%s%s"
              % (wname, scan(w, args.old), now_active,
                 str(old_vid)[:8], str(new_vid)[:8], pub_note))
        ok += 1

    print("-" * 68)
    print("成功 %d / 失败 %d" % (ok, fail))
    sys.exit(0 if fail == 0 else 1)


if __name__ == "__main__":
    main()
