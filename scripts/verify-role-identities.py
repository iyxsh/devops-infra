#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
verify-role-identities.py — 角色身份层只读验收器

对照 config/role-identities.yaml 检查运行中实例的**期望态与实测态是否一致**，
输出 PASS/FAIL 表并以退出码表达结果（0=全过，1=有 FAIL）。

★ 本脚本**完全只读**：不建、不改、不删任何对象，可随时安全运行。
  推送权限边界（受保护分支能不能推）**不在这里测** —— 那需要写操作，做法见
  docs/ROLE-IDENTITY-DESIGN.md §5.3 的「一次性受保护分支 + 合法快进推送」探针。

用法
----
  python scripts/verify-role-identities.py
  python scripts/verify-role-identities.py --project 1
"""

import argparse
import json
import os
import pathlib
import sys
import urllib.error
import urllib.request

try:
    import yaml
except ImportError:
    sys.exit("需要 pyyaml：pip install pyyaml")

REPO = pathlib.Path(__file__).resolve().parent.parent
SECRETS = REPO / ".secrets"
CONFIG = REPO / "config" / "role-identities.yaml"

results = []


def check(name, ok, detail=""):
    results.append((name, bool(ok), detail))
    print(f"  [{'PASS' if ok else 'FAIL'}] {name}" + (f"  — {detail}" if detail else ""))


class GitLab:
    def __init__(self, url, token):
        self.url = url.rstrip("/")
        self.token = token

    def get(self, path):
        req = urllib.request.Request(self.url + "/api/v4" + path,
                                     headers={"PRIVATE-TOKEN": self.token})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                t = r.read().decode("utf-8", "replace")
                return r.status, (json.loads(t) if t.strip() else None)
        except urllib.error.HTTPError as e:
            return e.code, None
        except urllib.error.URLError as e:
            sys.exit(f"无法连接 GitLab {self.url}：{e}")


def load_env(p):
    d = {}
    if pathlib.Path(p).exists():
        for ln in pathlib.Path(p).read_text(encoding="utf-8").splitlines():
            if "=" in ln and not ln.strip().startswith("#"):
                k, v = ln.split("=", 1)
                d[k.strip()] = v.strip()
    return d


def main():
    ap = argparse.ArgumentParser(description="角色身份层只读验收器")
    ap.add_argument("--project", default="1", help="待验收项目 id（默认 1）")
    ap.add_argument("--config", default=str(CONFIG))
    ap.add_argument("--url", default=os.environ.get("GITLAB_URL", "http://gitlab.local:8080"))
    ap.add_argument("--pat")
    args = ap.parse_args()

    cfg = yaml.safe_load(pathlib.Path(args.config).read_text(encoding="utf-8"))
    patf = SECRETS / "gitlab_pat.txt"
    admin = args.pat or os.environ.get("GITLAB_ADMIN_PAT") or \
        (patf.read_text(encoding="utf-8").strip() if patf.exists() else None)
    if not admin:
        sys.exit("缺少管理员令牌：--pat / GITLAB_ADMIN_PAT / .secrets/gitlab_pat.txt")
    gl = GitLab(args.url, admin)
    roles = cfg["roles"]
    tokens = load_env(SECRETS / "role-identities.env")

    st, ver = gl.get("/version")
    print(f"GitLab {ver.get('version') if isinstance(ver, dict) else '?'} @ {args.url}"
          f"  enterprise={ver.get('enterprise') if isinstance(ver, dict) else '?'}")

    print("\n【1】实例级 Service Account 与令牌")
    st, accts = gl.get("/service_accounts?per_page=100")
    by_name = {a["username"]: a for a in (accts or [])} if st == 200 else {}
    check("GET /service_accounts 可用", st == 200, f"HTTP {st}")
    for r in roles:
        a = by_name.get(r["username"])
        check(f"SA 存在：{r['username']}", a is not None,
              f"id={a['id']}" if a else "缺失 → 跑 provision --apply")
        if not a:
            continue
        # ★ using_license_seat 不在 /service_accounts 列表响应里，必须到 /users/:id 取
        st1, u = gl.get(f"/users/{a['id']}")
        seat = u.get("using_license_seat") if isinstance(u, dict) else None
        check(f"SA 不占许可证席位：{r['username']}", seat is False,
              f"using_license_seat={seat}（bot={u.get('bot')}）" if isinstance(u, dict) else f"HTTP {st1}")
        st2, toks = gl.get(f"/personal_access_tokens?user_id={a['id']}&per_page=100")
        live = [t for t in (toks or []) if t.get("active") and not t.get("revoked")]
        want_name = f"{cfg.get('token_name_prefix', 'role-identity')}-{r['key']}"
        hit = [t for t in live if t.get("name") == want_name]
        check(f"存在有效令牌：{r['username']}", bool(hit),
              f"{want_name} scopes={hit[0]['scopes']}" if hit else f"期望 {want_name}，实有 {[t['name'] for t in live]}")
        if hit:
            check(f"令牌 scope 符合目录：{r['username']}",
                  sorted(hit[0]["scopes"]) == sorted(r["scopes"]),
                  f"实测 {sorted(hit[0]['scopes'])} vs 目录 {sorted(r['scopes'])}")

    print("\n【2】项目成员角色（第 ① 层）")
    st, members = gl.get(f"/projects/{args.project}/members/all?per_page=100")
    have = {m["username"]: m["access_level"] for m in (members or [])} if st == 200 else {}
    for r in roles:
        got = have.get(r["username"])
        # Security Manager(25) 在部分档位会被降级，允许退到 Reporter(20)
        ok = got == r["access_level"] or (r["access_level"] == 25 and got == 20)
        check(f"成员角色正确：{r['username']}", ok,
              f"实测 {got} / 期望 {r['access_level']}")
    extra = sorted(set(have) - {r["username"] for r in roles} - {"root"})
    check("无目录外的额外成员", not extra, f"意外成员：{extra}" if extra else "")

    print("\n【3】受保护分支白名单（第 ② 层）")
    st, prot = gl.get(f"/projects/{args.project}/protected_branches?per_page=100")
    pmap = {b["name"]: b for b in (prot or [])}
    for item in cfg.get("branch_protection", {}).get("branches", []):
        b = pmap.get(item["pattern"])
        if not b:
            check(f"受保护分支存在：{item['pattern']}", False, "未保护 → 跑 --harden-branches")
            continue
        got_push = sorted(a["access_level"] for a in b.get("push_access_levels", []))
        got_merge = sorted(a["access_level"] for a in b.get("merge_access_levels", []))
        check(f"{item['pattern']} push 白名单 == {sorted(item['allowed_to_push'])}",
              got_push == sorted(item["allowed_to_push"]), f"实测 {got_push}")
        check(f"{item['pattern']} merge 白名单 == {sorted(item['allowed_to_merge'])}",
              got_merge == sorted(item["allowed_to_merge"]), f"实测 {got_merge}")

    print("\n【4】CI 门禁与合并策略（第 ③ 层）")
    st, proj = gl.get(f"/projects/{args.project}")
    if isinstance(proj, dict):
        check("合并必须过流水线", proj.get("only_allow_merge_if_pipeline_succeeds") is True,
              f"only_allow_merge_if_pipeline_succeeds={proj.get('only_allow_merge_if_pipeline_succeeds')}")
        check("不许合并被跳过的流水线", proj.get("allow_merge_on_skipped_pipeline") is False,
              f"allow_merge_on_skipped_pipeline={proj.get('allow_merge_on_skipped_pipeline')}")
        check("讨论须全部解决", proj.get("only_allow_merge_if_all_discussions_are_resolved") is True,
              f"only_allow_merge_if_all_discussions_are_resolved={proj.get('only_allow_merge_if_all_discussions_are_resolved')}")

    print("\n【5】旁门检查（群组共享 / 遗留角色群组）")
    if isinstance(proj, dict):
        swg = proj.get("shared_with_groups") or []
        check("项目未被群组共享（无绕过成员名单的旁门）", not swg,
              f"shared_with_groups={swg}" if swg else "")
    st, groups = gl.get("/groups?per_page=100")
    # ★ 软删等待期（*_deletion_scheduled-*）不算失败：GitLab 删除群组是异步的，
    #   名称会被改写并保留一段保留期，此时群组已不可用、也不再挂在任何项目上。
    legacy, pending = [], []
    for g in (groups or []):
        fp = g["full_path"]
        if "aas-developers" not in fp and "aas-testers" not in fp:
            continue
        (pending if "deletion_scheduled" in fp else legacy).append(fp)
    check("无遗留角色群组（aas-developers / aas-testers）", not legacy,
          f"仍存在：{legacy}" if legacy
          else (f"仅剩软删等待期：{pending}（无需处理）" if pending else ""))

    print("\n【6】令牌可用性冒烟（各身份自读仓库）")
    for r in roles:
        tok = tokens.get(f"{r['username'].upper().replace('-', '_')}_TOKEN")
        if not tok:
            check(f"令牌可读出：{r['username']}", False, "role-identities.env 缺该行（可能从未签发）")
            continue
        g2 = GitLab(args.url, tok)
        st2, _ = g2.get(f"/projects/{args.project}/repository/files/README.md?ref=develop")
        check(f"令牌可用且能读仓库：{r['username']}", st2 == 200, f"HTTP {st2}")

    bad = [n for n, ok, _ in results if not ok]
    print(f"\n{'=' * 62}")
    print(f"合计 {len(results)} 项：PASS {len(results) - len(bad)} / FAIL {len(bad)}")
    if bad:
        print("失败项：")
        for n in bad:
            print(f"  - {n}")
    print("=" * 62)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
