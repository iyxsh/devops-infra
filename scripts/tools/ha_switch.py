#!/usr/bin/env python3
"""P7 P8 — primary/standby switch controller (promote / demote / drill).

Implements the §13.5 playbook of docs/FREEBSD-PRIMARY-MIGRATION-PLAN.md.

Rules enforced (§13.1):
  1. Designated-Active Active-Passive: exactly one node is active at a time.
  2. Single writer: before promoting a node, the other MUST be demoted
     (GitLab Geo DR golden rule) — otherwise both write => split-brain.
  3. Mirror-follows-active: external mirrors (GitLab remote_mirrors -> atomgit/CNB)
     push from the ACTIVE node only; the passive node's mirrors stay disabled.
  4. n8n triggers: active node runs workflows, passive node keeps every workflow
     inactive (prevents duplicate execution of the same automation).

What each operation actually does
  demote  <node> : disable that node's GitLab remote mirrors + deactivate all its
                   n8n workflows.  (Makes the node safe to be passive.)
  promote <node> : (requires the other node demoted) flip the access layer
                   (wsl2/gitlab-failover.ps1), enable that node's remote mirrors,
                   activate its n8n workflows, and record state/active-node.

Everything is DIFF by default; pass --apply to actually change anything.

Usage
  python ha_switch.py status
  python ha_switch.py demote standby            # dry-run
  python ha_switch.py demote standby --apply
  python ha_switch.py promote standby --apply
  python ha_switch.py drill --apply             # full switch + switch back
"""
import os
import sys
import json
import time
import socket
import argparse
import subprocess
import http.cookiejar
import urllib.request
import urllib.error

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.normpath(os.path.join(HERE, "..", ".."))
SECRET_DIR = os.path.join(REPO, ".secrets")
ENV_PATH = os.path.join(SECRET_DIR, "sync_standby.env")
STATE_DIR = os.path.join(REPO, ".workbuddy", "state")
STATE_FILE = os.path.join(STATE_DIR, "active-node")
FAILOVER = os.path.join(REPO, "wsl2", "gitlab-failover.ps1")
N8N_KEY_FILE = os.path.join(SECRET_DIR, "n8n_api_key.txt")

NS_PROJECTS = {"devops-infra", "ci-images", "ZSK", "ZM", "AutoCADAI",
               "AstrologAsStar", "swisseph"}


def load_env(path):
    d = {}
    if not os.path.exists(path):
        sys.exit(f"[FATAL] missing {path}")
    for line in open(path, encoding="utf-8"):
        s = line.strip()
        if not s or s.startswith("#") or "=" not in s:
            continue
        k, v = s.split("=", 1)
        d[k.strip()] = v.strip()
    return d


ENV = load_env(ENV_PATH)
NODES = {
    "primary": {
        "gitlab": ENV["PRIMARY_URL"].rstrip("/"),
        "pat": ENV["PRIMARY_PAT"],
        "n8n": ENV.get("PRIMARY_N8N", "http://192.168.10.10:5678"),
        "failover_mode": "primary",
    },
    "standby": {
        "gitlab": ENV["STANDBY_URL"].rstrip("/"),
        "pat": ENV["STANDBY_PAT"],
        "n8n": ENV.get("STANDBY_N8N", "http://127.0.0.1:5678"),
        "failover_mode": "standby",
    },
}


def api(url, headers=None, method="GET", data=None):
    body = None
    hdrs = dict(headers or {})
    if data is not None:
        body = json.dumps(data).encode()
        hdrs["Content-Type"] = "application/json"
    req = urllib.request.Request(url, headers=hdrs, method=method, data=body)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            txt = r.read().decode()
            return r.status, (json.loads(txt) if txt.strip().startswith(("{", "[")) else txt)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:300]
    except Exception as e:
        return 0, str(e)[:300]


def gl(node, path, method="GET", data=None):
    n = NODES[node]
    return api(n["gitlab"] + path, {"PRIVATE-TOKEN": n["pat"]}, method, data)


def n8n_key():
    if not os.path.exists(N8N_KEY_FILE):
        return None
    return open(N8N_KEY_FILE, encoding="utf-8").read().strip()


def n8n(node, path, method="GET", data=None):
    k = n8n_key()
    if not k:
        return 0, "no n8n api key"
    return api(NODES[node]["n8n"] + "/api/v1" + path, {"X-N8N-API-KEY": k}, method, data)


# --- E84: owner-session 内部 /rest API -------------------------------------
# 实测（2026-09-30）：公共 API Key 在 POST /api/v1/workflows/{id}/deactivate 上
# 返回 403（activate 同理），n8n_state 读没问题但 set_n8n 必挂。
# 内部 API 在 owner 会话下 POST /rest/workflows/{id}/deactivate 直接 200；
# activate 需 POST /rest/workflows/{id}/activate {"versionId": <当前>}（PATCH 只存草稿）。
_N8N_SESSIONS = {}


def n8n_session(node):
    if node in _N8N_SESSIONS:
        return _N8N_SESSIONS[node]
    acct = os.path.join(SECRET_DIR, "n8n_account.txt")
    if not os.path.exists(acct):
        return None
    lines = [l.strip() for l in open(acct, encoding="utf-8").read().splitlines() if l.strip()]
    if len(lines) < 2:
        return None
    cj = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
    req = urllib.request.Request(
        NODES[node]["n8n"] + "/rest/login", method="POST",
        data=json.dumps({"emailOrLdapLoginId": lines[0], "password": lines[1]}).encode(),
        headers={"Content-Type": "application/json"})
    try:
        opener.open(req, timeout=30).read()
    except Exception:
        return None
    _N8N_SESSIONS[node] = opener
    return opener


def n8n_rest(node, path, method="GET", data=None):
    """内部 /rest API（owner 权限）。返回 (status, parsed)。"""
    sess = n8n_session(node)
    if sess is None:
        return 0, "no n8n account/session"
    req = urllib.request.Request(
        NODES[node]["n8n"] + "/rest" + path,
        data=json.dumps(data).encode() if data is not None else None,
        method=method,
        headers={"Content-Type": "application/json", "Accept": "application/json"})
    try:
        with sess.open(req, timeout=40) as r:
            txt = r.read().decode()
            return r.status, (json.loads(txt) if txt.strip().startswith(("{", "[")) else txt)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:200]
    except Exception as e:
        return 0, str(e)[:200]


def _wf_field(node, wid, key):
    st, d = n8n_rest(node, "/workflows/%s" % wid)
    w = d.get("data", d) if isinstance(d, dict) else {}
    return w.get(key) if isinstance(w, dict) else None


# ------------------------------------------------------------------- inspection
def mirror_state(node):
    """-> (total, enabled, [(project, mirror_id, enabled)])"""
    st, projs = gl(node, "/api/v4/projects?per_page=100&simple=true")
    if not isinstance(projs, list):
        return 0, 0, []
    out = []
    for p in projs:
        if p["path_with_namespace"].split("/")[-1] not in NS_PROJECTS:
            continue
        st2, rms = gl(node, f"/api/v4/projects/{p['id']}/remote_mirrors")
        if isinstance(rms, list):
            for m in rms:
                out.append((p["path_with_namespace"].split("/")[-1], m["id"], m.get("enabled")))
    return len(out), sum(1 for x in out if x[2]), out


def n8n_state(node):
    st, d = n8n(node, "/workflows?limit=200")
    ws = d.get("data", d) if isinstance(d, dict) else d
    if not isinstance(ws, list):
        return -1, -1, []
    act = [w["id"] for w in ws if w.get("active")]
    # return full objects so callers can toggle only workflows that need it
    return len(ws), len(act), [{"id": w["id"], "active": bool(w.get("active"))} for w in ws]


def gitlab_up(node):
    st, _ = gl(node, "/api/v4/version")
    return st == 200


def read_active():
    if os.path.exists(STATE_FILE):
        v = open(STATE_FILE, encoding="utf-8").read().strip()
        if v in NODES:
            return v
    return "primary"     # documented default: FreeBSD host is the designated active


def write_active(node):
    os.makedirs(STATE_DIR, exist_ok=True)
    with open(STATE_FILE, "w", encoding="utf-8") as f:
        f.write(node + "\n")


# ------------------------------------------------------------------- operations
def set_mirrors(node, enable, apply_):
    total, enabled, lst = mirror_state(node)
    verb = "ENABLE" if enable else "DISABLE"
    if total == 0:
        print(f"  [mirrors:{node}] none configured ({verb} is a no-op)")
        return True
    print(f"  [mirrors:{node}] {total} mirror(s), currently enabled={enabled} -> {verb}")
    if not apply_:
        return True
    ok = fail = 0
    for name, mid, cur in lst:
        if bool(cur) == bool(enable):
            continue
        st, res = gl(node, f"/api/v4/projects/{_pid(node, name)}/remote_mirrors/{mid}",
                     method="PUT", data={"enabled": bool(enable)})
        if st in (200, 201):
            ok += 1
        else:
            fail += 1
            print(f"    [FAIL] {name} mirror {mid}: {st} {res}")
    print(f"    changed ok={ok} fail={fail}")
    return fail == 0


_PID_CACHE = {}


def _pid(node, name):
    key = (node, name)
    if key in _PID_CACHE:
        return _PID_CACHE[key]
    st, projs = gl(node, "/api/v4/projects?per_page=100&simple=true")
    for p in projs or []:
        if p["path_with_namespace"].split("/")[-1] == name:
            _PID_CACHE[key] = p["id"]
            return p["id"]
    return None


def set_n8n(node, activate, apply_):
    total, active, ws = n8n_state(node)
    verb = "ACTIVATE" if activate else "DEACTIVATE"
    if total < 0:
        print(f"  [n8n:{node}] [WARN] cannot read workflows")
        return False
    print(f"  [n8n:{node}] {total} workflow(s), active={active} -> {verb}")
    need = [w["id"] for w in ws if w["active"] != bool(activate)]
    if not need:
        print("    already in target state; nothing to do")
        return True
    if not apply_:
        print(f"    would toggle {len(need)} workflow(s)")
        return True
    ok = fail = 0
    for wid in need:
        # E84: 公共 API Key 在 activate/deactivate 上 403，改走 owner-session 内部 API
        if activate:
            vid = _wf_field(node, wid, "versionId")
            if not vid:
                fail += 1
                print(f"    [FAIL] {wid}: no versionId (activate 需要)")
                continue
            st, res = n8n_rest(node, f"/workflows/{wid}/activate",
                               method="POST", data={"versionId": vid})
        else:
            st, res = n8n_rest(node, f"/workflows/{wid}/deactivate",
                               method="POST", data={})
        # 回读校验：状态必须真的翻到目标态（防 200 假成功）
        now = _wf_field(node, wid, "active")
        if st in (200, 201) and bool(now) == bool(activate):
            ok += 1
        else:
            fail += 1
            print(f"    [FAIL] {wid}: {st} now_active={now} {str(res)[:160]}")
    print(f"    changed ok={ok} fail={fail}")
    return fail == 0


def flip_access(node, apply_):
    mode = NODES[node]["failover_mode"]
    print(f"  [access] gitlab.local -> {node} (gitlab-failover.ps1 -Mode {mode})")
    if not apply_:
        return True
    if not os.path.exists(FAILOVER):
        print(f"    [FAIL] missing {FAILOVER}")
        return False
    # encoding 必须显式指定：ps1 在中文 Windows 上输出 GBK，默认 UTF-8 解码会让
    # subprocess 的读取线程直接崩掉（E85），既丢输出又拿不到真实退出码语境。
    r = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
                        "-File", FAILOVER, "-Mode", mode],
                       capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    out = (r.stdout or "") + (r.stderr or "")
    print("    " + out.strip().replace("\n", "\n    ")[:600])
    if r.returncode != 0:
        print(f"    [WARN] exit={r.returncode} (netsh/hosts usually needs elevation)")
        return False
    # Never trust the exit code alone: the pre-E76 script printed "routed to
    # STANDBY" while the hosts write had actually failed (it even truncated the
    # file). Verify where the domain really resolves, with retries for DNS cache.
    expect = "127.0.0.1" if node == "standby" else "192.168.10.10"
    got = None
    for _ in range(6):
        try:
            got = socket.gethostbyname("gitlab.local")
        except Exception:
            got = None
        if got == expect:
            break
        time.sleep(1)
    if got != expect:
        print(f"    [FAIL] gitlab.local resolves to {got}, expected {expect}")
        return False
    print(f"    [ok] gitlab.local -> {got} (verified)")
    return True


def demote(node, apply_, skip_access=True, skip_n8n=False):
    print(f"[demote {node}] {'' if apply_ else '(DRY-RUN) '}"
          f"stop external mirrors" + ("" if skip_n8n else " + stop n8n triggers"))
    a = set_mirrors(node, False, apply_)
    b = True if skip_n8n else set_n8n(node, False, apply_)
    return a and b


def promote(node, apply_, force=False, skip_n8n=False):
    other = "standby" if node == "primary" else "primary"
    print(f"[promote {node}] {'' if apply_ else '(DRY-RUN) '}"
          f"access layer + external mirrors" +
          ("" if skip_n8n else " + n8n triggers"))
    # Geo DR golden rule: never promote while the other node is still writing.
    _, o_mir, _ = mirror_state(other)
    o_act = 0 if skip_n8n else n8n_state(other)[1]
    if (o_mir > 0 or o_act > 0):
        # In dry-run the preceding demote did not really change anything, so the
        # guard would always fire and make a rehearsal impossible. Enforce it only
        # when we are actually writing.
        if not apply_:
            print(f"  [guard] {other} has enabled mirrors={o_mir} / active n8n={o_act}; "
                  f"a real run requires demoting it first (dry-run: not enforced)")
        elif not force:
            print(f"  [BLOCK] {other} still has enabled mirrors={o_mir} / active n8n={o_act}. "
                  f"Demote it first (single-writer rule), or pass --force.")
            return False
    a = flip_access(node, apply_)
    b = set_mirrors(node, True, apply_)
    c = True if skip_n8n else set_n8n(node, True, apply_)
    if apply_ and (a or b or c):
        write_active(node)
        print(f"  [state] active-node = {node}")
    return a and b and c


def status():
    act = read_active()
    print("=" * 66)
    print(f"HA status   (recorded active-node = {act})")
    print("=" * 66)
    for node in ("primary", "standby"):
        up = gitlab_up(node)
        tot, en, _ = mirror_state(node)
        wtot, wact, _ = n8n_state(node)
        role = "ACTIVE" if node == act else "PASSIVE"
        print(f"  {node:<8} {role:<8} gitlab={'UP' if up else 'DOWN':<5} "
              f"mirrors={en}/{tot:<3} n8n_active={wact}/{wtot}")
    print("--- violations ---")
    v = 0
    for node in ("primary", "standby"):
        role = "ACTIVE" if node == act else "PASSIVE"
        _, en, _ = mirror_state(node)
        _, wact, _ = n8n_state(node)
        if role == "PASSIVE" and en > 0:
            print(f"  !! {node} is PASSIVE but has {en} ENABLED external mirror(s) "
                  f"-> split-brain: it pushes to atomgit/CNB while passive")
            v += 1
        if role == "PASSIVE" and wact > 0:
            print(f"  !! {node} is PASSIVE but has {wact} ACTIVE n8n workflow(s) "
                  f"-> duplicate automation execution")
            v += 1
        if role == "ACTIVE" and wact == 0:
            print(f"  !! {node} is ACTIVE but has 0 active n8n workflow(s) "
                  f"-> automation is not running")
            v += 1
    print(f"  violations={v}" + ("   (clean)" if v == 0 else ""))
    return v


# ------------------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=["status", "demote", "promote", "drill"])
    ap.add_argument("node", nargs="?", choices=["primary", "standby"])
    ap.add_argument("--apply", action="store_true", help="actually change (default: dry-run)")
    ap.add_argument("--force", action="store_true", help="promote: skip the single-writer guard")
    ap.add_argument("--no-n8n", action="store_true",
                    help="leave n8n automation untouched (safe rehearsal: flipping "
                         "standby n8n ON would let its workflows fire against the "
                         "standby GitLab and create stray MRs)")
    args = ap.parse_args()

    if args.action == "status":
        sys.exit(0 if status() == 0 else 2)
    if args.action in ("demote", "promote") and not args.node:
        sys.exit("[FATAL] node required (primary|standby)")

    if args.action == "demote":
        ok = demote(args.node, args.apply, skip_n8n=args.no_n8n)
    elif args.action == "promote":
        ok = promote(args.node, args.apply, args.force, skip_n8n=args.no_n8n)
    else:  # drill
        act = read_active()
        other = "standby" if act == "primary" else "primary"
        note = " (n8n automation NOT touched)" if args.no_n8n else ""
        print(f"[drill] current active={act}; will switch to {other} and back "
              f"{'' if args.apply else '(DRY-RUN)'}{note}")
        # E85: 不用 and 短链——中途失败就放弃后续步骤会把平台停在不一致态
        # （真实发生过：promote(standby) 的访问层失败后，demote(standby)/
        # promote(primary) 被短路跳过，只能手动恢复）。四步必须全跑，
        # 保证无论如何都把状态切回原 active 节点。
        results = [
            ("demote " + act, demote(act, args.apply, skip_n8n=args.no_n8n)),
            ("promote " + other, promote(other, args.apply, skip_n8n=args.no_n8n)),
            ("demote " + other, demote(other, args.apply, skip_n8n=args.no_n8n)),
            ("promote " + act, promote(act, args.apply, skip_n8n=args.no_n8n)),
        ]
        for name, okk in results:
            if not okk:
                print(f"[drill] !! step '{name}' reported errors (continued anyway)")
        ok = all(r for _, r in results)
        print("[drill] verifying final state")
        status()
    print("DONE", "OK" if ok else "WITH ERRORS")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
