#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""sync_gitlab_labels.py — GitLab label 统一治理同步脚本（LABEL-GOVERNANCE.md 配套）。

真值源: n8n-workflows/labels-manifest.json
行为:   对每个目标项目比对 manifest：
        - 缺失        -> POST 创建（含 description）
        - 颜色不一致  -> PUT 更新颜色（名称永不改）
        - 一致        -> skip
        ★ 绝不 DELETE 任何标签（excluded 组仅记录，不做任何动作）。

用法:
    python sync_gitlab_labels.py                # dry-run（默认，只打印 plan）
    python sync_gitlab_labels.py --apply        # 真正执行创建/改色
    python sync_gitlab_labels.py --projects 1,7 # 只处理指定项目

出处: E103（2026-10-02 用户拍板「标签统一管理」后落地）。
"""
import argparse
import json
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
MANIFEST = REPO / "n8n-workflows" / "labels-manifest.json"
PAT_FILE = REPO / ".secrets" / "gitlab_pat.txt"
HOST = "http://192.168.10.10"
API = f"{HOST}/api/v4"
ALL_PROJECTS = [1, 2, 3, 4, 5, 6, 7]


def pat() -> str:
    if PAT_FILE.exists():
        return PAT_FILE.read_text(encoding="utf-8").strip().replace("\r", "")
    raise SystemExit(f"PAT not found: {PAT_FILE}")


def api(token: str, method: str, path: str, data=None):
    r = urllib.request.Request(
        f"{API}{path}",
        method=method,
        data=json.dumps(data).encode() if data is not None else None,
        headers={"PRIVATE-TOKEN": token, "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(r, timeout=20) as resp:
            return resp.status, json.loads(resp.read().decode())
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:300]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--apply", action="store_true", help="execute changes (default: dry-run)")
    ap.add_argument("--projects", default=",".join(map(str, ALL_PROJECTS)))
    args = ap.parse_args()

    manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
    wanted = {l["name"]: l for l in manifest["labels"]}
    token = pat()
    projects = [int(x) for x in args.projects.split(",") if x.strip()]

    changed = 0
    for pid in projects:
        s, proj = api(token, "GET", f"/projects/{pid}")
        if s != 200:
            print(f"[p{pid}] GET project FAIL {s}")
            continue
        s, labels = api(token, "GET", f"/projects/{pid}/labels?per_page=100")
        existing = {l["name"]: l for l in labels} if s == 200 else {}
        print(f"[p{pid}] {proj.get('path_with_namespace', '?')}: manifest={len(wanted)} existing={len(existing)}")
        for name, spec in wanted.items():
            cur = existing.get(name)
            if cur is None:
                print(f"  + create {name} {spec['color']}")
                if args.apply:
                    s2, _ = api(token, "POST", f"/projects/{pid}/labels",
                                {"name": name, "color": spec["color"], "description": spec.get("description", "")})
                    if s2 not in (200, 201):
                        print(f"    FAIL {s2}")
                    time.sleep(0.1)
                changed += 1
            elif (cur.get("color") or "").upper() != spec["color"].upper():
                print(f"  ~ recolor {name}: {cur.get('color')} -> {spec['color']}")
                if args.apply:
                    s2, _ = api(token, "PUT", f"/projects/{pid}/labels",
                                {"name": name, "new_color": spec["color"]})
                    if s2 != 200:
                        print(f"    FAIL {s2}")
                    time.sleep(0.1)
                changed += 1
        # excluded 组只报告存量，不动
        for ex in manifest.get("excluded", []):
            if ex["name"] in existing:
                print(f"  ? legacy present (not touched): {ex['name']} ({ex['reason']})")

    mode = "APPLIED" if args.apply else "DRY-RUN"
    print(f"\n{mode}: {changed} change(s) planned across p{','.join(map(str, projects))}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
