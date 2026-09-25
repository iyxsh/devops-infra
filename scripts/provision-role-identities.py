#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
provision-role-identities.py — 角色身份层幂等供给器

用途
----
把 config/role-identities.yaml 这份「角色目录」声明式地落到 GitLab 实例上：
  1. 实例级 Service Account（每个角色一个，按 username 幂等匹配）
  2. 每个 SA 的最小 scope PAT（令牌明文只在创建时返回一次，因此存 .secrets/ 不入库）
  3. 项目成员角色（按角色的 access_level 授予，Free 档不支持的等级自动降级）
  4. 受保护分支白名单（三层叠加的第 ② 层，按 access_level 数值设置）

设计约束
--------
- 幂等：反复执行结果一致；已存在的 SA / 有效令牌 / 成员关系一律不重建。
- 默认 dry-run：不带 --apply 时只打印计划，不动任何数据。
- 令牌明文不可二次获取：若某角色已有有效令牌，脚本**不会**重建（重建会作废旧令牌，
  打断正在使用它的自动化）。确需重发用 --rotate。
- 只读上线：全部走 REST API，不依赖 ruby/rails runner（该实例为极狐容器版）。

用法
----
  # 看计划
  python scripts/provision-role-identities.py
  # 真正执行（身份 + 令牌）
  python scripts/provision-role-identities.py --apply
  # 顺带接入某个项目（成员角色）
  python scripts/provision-role-identities.py --apply --project 1
  # 顺带收敛受保护分支白名单
  python scripts/provision-role-identities.py --apply --project 1 --harden-branches
  # 强制重发令牌（会作废旧令牌）
  python scripts/provision-role-identities.py --apply --rotate

环境
----
  GITLAB_URL        默认 http://gitlab.local:8080
  GITLAB_ADMIN_PAT  默认读 .secrets/gitlab_pat.txt（实例管理员令牌）
"""

import argparse
import json
import os
import pathlib
import sys
import urllib.error
import urllib.parse
import urllib.request

try:
    import yaml
except ImportError:
    sys.exit("需要 pyyaml：pip install pyyaml")

REPO = pathlib.Path(__file__).resolve().parent.parent
SECRETS = REPO / ".secrets"
CONFIG = REPO / "config" / "role-identities.yaml"

OK, NEW, WARN, SKIP, PLAN = "[ OK ]", "[NEW ]", "[WARN]", "[SKIP]", "[PLAN]"


class GitLab:
    def __init__(self, url: str, token: str):
        self.url = url.rstrip("/")
        self.token = token

    def call(self, method: str, path: str, data=None, raw=False):
        """返回 (http_status, parsed_json_or_text)。HTTP >=400 不抛异常，交由调用方判定。"""
        body = None
        headers = {"PRIVATE-TOKEN": self.token}
        if data is not None:
            body = urllib.parse.urlencode(data, doseq=True).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        req = urllib.request.Request(self.url + "/api/v4" + path, data=body,
                                     method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                txt = r.read().decode("utf-8", "replace")
                return r.status, (txt if raw else (json.loads(txt) if txt.strip() else None))
        except urllib.error.HTTPError as e:
            txt = e.read().decode("utf-8", "replace")
            return e.code, (txt if raw else _safe_json(txt))
        except urllib.error.URLError as e:
            sys.exit(f"无法连接 GitLab {self.url}：{e}")

    def jcall(self, method: str, path: str, obj):
        """JSON 体调用。protected_branches 的 _destroy 定点删除**必须**用 JSON 体，
        表单编码无法表达 {id, _destroy} 这种嵌套 hash。"""
        req = urllib.request.Request(
            self.url + "/api/v4" + path,
            data=json.dumps(obj).encode(),
            method=method,
            headers={"PRIVATE-TOKEN": self.token, "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                txt = r.read().decode("utf-8", "replace")
                return r.status, (json.loads(txt) if txt.strip() else None)
        except urllib.error.HTTPError as e:
            return e.code, _safe_json(e.read().decode("utf-8", "replace"))
        except urllib.error.URLError as e:
            sys.exit(f"无法连接 GitLab {self.url}：{e}")


def _safe_json(txt):
    try:
        return json.loads(txt)
    except Exception:
        return txt


def load_admin_pat(explicit=None):
    if explicit:
        return explicit.strip()
    env = os.environ.get("GITLAB_ADMIN_PAT")
    if env:
        return env.strip()
    f = SECRETS / "gitlab_pat.txt"
    if f.exists():
        return f.read_text(encoding="utf-8").strip()
    sys.exit("缺少管理员令牌：设置 GITLAB_ADMIN_PAT 或写入 .secrets/gitlab_pat.txt")


# ---------------------------------------------------------------- service accounts

def ensure_service_account(gl: GitLab, role: dict, apply: bool):
    """按 username 幂等匹配；缺失则创建。返回 (user_id, email, action)。"""
    uname = role["username"]
    st, accts = gl.call("GET", "/service_accounts")
    if st != 200:
        sys.exit(f"GET /service_accounts 失败（HTTP {st}）：{accts}\n"
                 "⇒ 实例可能不支持实例级 Service Account，请改走备选 B（Project Access Token）")
    for a in accts or []:
        if a.get("username") == uname:
            return a["id"], a.get("email"), "EXISTS"
    if not apply:
        return None, None, "PLAN-CREATE"
    st, res = gl.call("POST", "/service_accounts",
                      {"name": uname, "username": uname})
    if st != 201:
        sys.exit(f"创建 Service Account {uname} 失败（HTTP {st}）：{res}")
    return res["id"], res.get("email"), "CREATED"


# ---------------------------------------------------------------- personal access tokens

def list_tokens(gl: GitLab, user_id: int):
    st, res = gl.call("GET", f"/personal_access_tokens?user_id={user_id}&per_page=100")
    return res if st == 200 and isinstance(res, list) else []


def ensure_token(gl: GitLab, role: dict, user_id: int, token_name: str,
                 expires_at: str, apply: bool, rotate: bool):
    """确保存在一枚名为 token_name 的有效令牌。明文只在创建时可得 ⇒ 已存在则不重建。"""
    tokens = list_tokens(gl, user_id)
    mine = [t for t in tokens if t.get("name") == token_name]
    live = [t for t in mine if t.get("active") and not t.get("revoked")]

    if live and not rotate:
        return None, "EXISTS", live[0]

    if not apply:
        return None, ("PLAN-ROTATE" if live else "PLAN-CREATE"), None

    # 轮换/重建前先作废旧令牌，避免同名堆积
    for t in mine:
        if t.get("active") and not t.get("revoked"):
            gl.call("DELETE", f"/personal_access_tokens/{t['id']}")

    st, res = gl.call("POST", f"/users/{user_id}/personal_access_tokens", {
        "name": token_name,
        "scopes[]": role["scopes"],
        "expires_at": expires_at,
    })
    if st != 201:
        sys.exit(f"为 {role['username']} 签发令牌失败（HTTP {st}）：{res}")
    return res["token"], ("ROTATED" if live else "CREATED"), res


# ---------------------------------------------------------------- membership

def ensure_membership(gl: GitLab, project: str, user_id: int, access_level: int,
                      apply: bool, degrade: bool):
    """幂等地把身份加入项目。Free 档不支持的等级（如 Security Manager 25）自动降级。"""
    st, cur = gl.call("GET", f"/projects/{project}/members/all/{user_id}")
    if st == 200 and isinstance(cur, dict):
        have = cur.get("access_level")
        if have == access_level:
            return access_level, "EXISTS"
        if not apply:
            return access_level, f"PLAN-UPDATE({have}->{access_level})"
        st, res = gl.call("PUT", f"/projects/{project}/members/{user_id}",
                          {"access_level": access_level})
        if st == 200:
            return access_level, f"UPDATED({have}->{access_level})"
        return have, f"FAILED(HTTP {st}: {res})"

    if not apply:
        return access_level, "PLAN-ADD"

    st, res = gl.call("POST", f"/projects/{project}/members",
                      {"user_id": user_id, "access_level": access_level})
    if st in (200, 201):
        return access_level, "ADDED"

    if degrade and access_level == 25:
        st2, res2 = gl.call("POST", f"/projects/{project}/members",
                            {"user_id": user_id, "access_level": 20})
        if st2 in (200, 201):
            return 20, "ADDED(degraded 25->20, Free 档无 Security Manager)"
        return 20, f"FAILED(HTTP {st2}: {res2})"
    return access_level, f"FAILED(HTTP {st}: {res})"


# ---------------------------------------------------------------- branch protection

def harden_branches(gl: GitLab, project: str, spec: dict, apply: bool):
    """按 access_level 数值收敛 push/merge 白名单。

    ★ 两处刻意的设计，都是踩过坑的：
      (1) 用等级而非具体用户：等级白名单会自动包含更高等级（Owner 50 ⊃ Maintainer 40）。
          若写成用户名列表，会把 root 自己排除 ⇒ 直接锁死三级晋升闭环。
      (2) 删除等级必须用 {id, _destroy:true} 定点销毁 + JSON 体：GitLab 的
          allowed_to_push[] 是**追加**语义，把已存在的等级再提交一次会返回
          422「access level已经被使用」，表单编码也表达不了 {id,_destroy} 结构。
    """
    report = []
    st, existing = gl.call("GET", f"/projects/{project}/protected_branches?per_page=100")
    have = {b["name"]: b for b in existing} if st == 200 and isinstance(existing, list) else {}

    def build(kind, want):
        """返回 (当前等级集合, 待销毁记录, 待新增记录)。不触碰 user_id/group_id 型记录。"""
        records = have_current.get(kind) or []
        cur = {r.get("access_level") for r in records if r.get("access_level") is not None}
        rem = [{"id": r["id"], "_destroy": True} for r in records
               if r.get("access_level") is not None and r.get("access_level") not in want]
        add = [{"access_level": lv} for lv in sorted(want) if lv not in cur]
        return cur, rem, add

    for item in spec.get("branches", []):
        pattern = item["pattern"]
        want_push = set(item["allowed_to_push"])
        want_merge = set(item["allowed_to_merge"])

        if pattern not in have:
            if not apply:
                report.append((pattern, "PLAN-CREATE"))
                continue
            payload = {
                "name": pattern,
                "allowed_to_push": [{"access_level": lv} for lv in sorted(want_push)],
                "allowed_to_merge": [{"access_level": lv} for lv in sorted(want_merge)],
                "allow_force_push": bool(spec.get("force_push_allowed", False)),
                "code_owner_approval_required": bool(spec.get("code_owner_approval_required", False)),
            }
            st2, res2 = gl.jcall("POST", f"/projects/{project}/protected_branches", payload)
            report.append((pattern, "CREATED" if st2 in (200, 201) else f"FAILED(HTTP {st2}: {res2})"))
            continue

        have_current = have[pattern]
        cur_push, rem_push, add_push = build("push_access_levels", want_push)
        cur_merge, rem_merge, add_merge = build("merge_access_levels", want_merge)

        if not (rem_push or add_push or rem_merge or add_merge):
            report.append((pattern, "EXISTS"))
            continue

        summary = (f"push {sorted(cur_push)}->{sorted(want_push)}, "
                   f"merge {sorted(cur_merge)}->{sorted(want_merge)}")
        if not apply:
            report.append((pattern, f"PLAN-UPDATE({summary})"))
            continue

        payload = {}
        if rem_push or add_push:
            payload["allowed_to_push"] = rem_push + add_push
        if rem_merge or add_merge:
            payload["allowed_to_merge"] = rem_merge + add_merge
        st2, res2 = gl.jcall("PATCH", f"/projects/{project}/protected_branches/{pattern}", payload)
        report.append((pattern, f"UPDATED({summary})" if st2 == 200
                       else f"FAILED(HTTP {st2}: {res2})"))
    return report


# ---------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description="角色身份层幂等供给器")
    ap.add_argument("--apply", action="store_true", help="真正写入（默认只打印计划）")
    ap.add_argument("--project", help="顺带接入该项目的成员角色（id 或 URL 编码路径）")
    ap.add_argument("--harden-branches", action="store_true",
                    help="收敛受保护分支白名单（需 --project）")
    ap.add_argument("--rotate", action="store_true", help="强制重发令牌（会作废旧令牌）")
    ap.add_argument("--config", default=str(CONFIG))
    ap.add_argument("--url", default=os.environ.get("GITLAB_URL", "http://gitlab.local:8080"))
    ap.add_argument("--pat")
    args = ap.parse_args()

    cfg = yaml.safe_load(pathlib.Path(args.config).read_text(encoding="utf-8"))
    gl = GitLab(args.url, load_admin_pat(args.pat))

    st, ver = gl.call("GET", "/version")
    print(f"GitLab {ver.get('version') if isinstance(ver, dict) else '?'} @ {args.url}")
    print(f"模式：{'APPLY（会写入）' if args.apply else 'DRY-RUN（只打印计划）'}"
          f"{'  令牌轮换=ON' if args.rotate else ''}")
    print()

    expires = cfg["token_expires_at"]
    prefix = cfg.get("token_name_prefix", "role-identity")
    results, env_lines = [], []

    hdr = f"{'role':9} {'username':13} {'sa_id':>5}  {'access':>6}  {'token':9}  {'membership':10}"
    print(hdr)
    print("-" * len(hdr))

    for role in cfg["roles"]:
        uid, email, sa_act = ensure_service_account(gl, role, args.apply)
        token_name = f"{prefix}-{role['key']}"
        if uid is None:                       # dry-run 下还没有 id，无法探测令牌
            tok_act, tok = "PLAN", None
        else:
            tok, tok_act, _meta = ensure_token(gl, role, uid, token_name,
                                               expires, args.apply, args.rotate)

        mem_act = "-"
        level = role["access_level"]
        if args.project and uid is not None:
            level, mem_act = ensure_membership(gl, args.project, uid, level,
                                               args.apply, degrade=True)
        elif args.project:
            mem_act = "PLAN"

        print(f"{role['key']:9} {role['username']:13} {str(uid or '-'):>5}  "
              f"{level:>6}  {tok_act:9}  {mem_act:10}")

        results.append({"role": role, "user_id": uid, "email": email,
                        "sa_action": sa_act, "token_action": tok_act,
                        "access_level": level, "membership": mem_act})
        if tok:
            env_lines.append((role["username"], token_name, tok, email or ""))

    if args.harden_branches:
        if not args.project:
            sys.exit("--harden-branches 需要同时给出 --project")
        print()
        print("受保护分支收敛：")
        for pattern, note in harden_branches(gl, args.project, cfg.get("branch_protection", {}),
                                             args.apply):
            print(f"  {pattern:12} {note}")

    if env_lines:
        out = SECRETS / "role-identities.env"
        SECRETS.mkdir(exist_ok=True)
        lines = ["# 角色身份层令牌 —— 由 scripts/provision-role-identities.py 生成",
                 "# ★ 令牌明文只在创建时返回一次；本文件勿入库（.secrets/ 已在 .gitignore）",
                 f"# 生成时间：{__import__('datetime').datetime.now().isoformat(timespec='seconds')}",
                 ""]
        for uname, tname, tok, email in env_lines:
            key = uname.upper().replace("-", "_")
            lines.append(f"{key}_TOKEN={tok}")
            lines.append(f"{key}_TOKEN_NAME={tname}")
            lines.append(f"{key}_COMMIT_EMAIL={email}")
            lines.append("")
        mode = "w" if args.apply else "w"
        out.write_text("\n".join(lines), encoding="utf-8")
        print(f"\n令牌已写入 {out}（{len(env_lines)} 条）"
              f"{'' if args.apply else '  [DRY-RUN：未创建令牌则此处为空}'}")
    else:
        print("\n本次没有新签发令牌（已存在的有效令牌不会被重建——明文不可二次获取）。")

    print("\n汇总：")
    for r in results:
        print(f"  {r['role']['username']:13} sa={r['sa_action']:12} token={r['token_action']:9} "
              f"access={r['access_level']} membership={r['membership']}")
    print(f"\n{OK if args.apply else PLAN} 完成。")


if __name__ == "__main__":
    main()
