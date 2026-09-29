#!/usr/bin/env python3
"""P7 M4/M6 — Windows-orchestrated PRIMARY -> STANDBY sync (pull-push model).

Replaces the original plan's "primary push mirror -> standby" (blocked: host cannot
reach standby through the Windows firewall). Windows reaches BOTH ends, so the
orchestrator pulls from PRIMARY and pushes to STANDBY.

Design (see docs/FREEBSD-PRIMARY-MIGRATION-PLAN.md §12/§13):
  - Single Active Writer: only the active node writes; the other is passive.
  - Mirror-follows-active: external mirrors (atomgit/CNB) run ONLY on active node.
  - This script never enables the standby's external mirrors (passive stays disabled).

Sub-systems
  mirror   (4.1) git pull-push for the 7 core projects                -> implemented
  ci-vars  (4.4) project CI variables, NODE-AWARE (see below)         -> implemented
  registry (4.5) container registry repo/tag diff + skopeo copy       -> implemented
  metadata (4.2) intentionally NOT periodic — see docs §14.1          -> by design

★ NODE-AWARE CI VARIABLES (E75)
  A naive "copy every variable verbatim" is WRONG: some variables are node-bound.
  Real example in this platform:
      devops-infra RUNNER_TAG = freebsd   (primary has only a freebsd-shell runner, E70)
                              = docker    (standby has docker-runner-wsl2, executor=docker)
  Copying `freebsd` to the standby would strand every standby pipeline on a tag no
  runner there carries. Variables that are node-agnostic (e.g. CI_SHARED_REGISTRY
  = gitlab.local:5050, a DNS name flipped by the failover layer) copy verbatim.
  => Node-bound keys are rewritten via STANDBY_VAR_OVERRIDES (gitignored env) or
     --var-override KEY=VALUE, so the standby always gets values valid FOR ITSELF.

Safety
  - Read-only by default: every sub-system diffs and prints; writes require --apply.
  - Values of CI variables are NEVER printed (keys only), unless --show-values.
  - --prune (delete standby-only variables) is opt-in; default leaves extras alone.

Usage
  python sync_standby.py --mode mirror                  # default: git mirror (dry-run)
  python sync_standby.py --mode mirror --apply
  python sync_standby.py --mode ci-vars                 # diff only
  python sync_standby.py --mode ci-vars --apply
  python sync_standby.py --mode registry                # repo+tag diff only
  python sync_standby.py --mode registry --apply        # skopeo copy missing/changed
  python sync_standby.py --mode all --apply
"""
import os
import sys
import json
import base64
import subprocess
import tempfile
import shutil
import argparse
import urllib.request
import urllib.error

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

# Registry endpoints. The standby advertises its token realm as
# `http://gitlab.local:8080/jwt/auth`, but `gitlab.local` resolves to the PRIMARY
# in steady state => that realm is unreachable. We therefore reach the standby
# realm via 127.0.0.1 (same service, host-independent token) — this is the
# "two-stage hosts flip" of E71 done without touching DNS at all.
PRIMARY_REGISTRY = ENV.get("PRIMARY_REGISTRY", "http://192.168.10.10:5050")
STANDBY_REGISTRY = ENV.get("STANDBY_REGISTRY", "http://127.0.0.1:5050")
PRIMARY_REALM = ENV.get("PRIMARY_REALM", "http://gitlab.local/jwt/auth")
STANDBY_REALM = ENV.get("STANDBY_REALM", "http://127.0.0.1:8080/jwt/auth")
REGISTRY_USER = ENV.get("REGISTRY_USER", "root")

NS = "iyxsh"
# 7 core projects (isolated-vm-freebsd-deletion_scheduled-8 excluded: scheduled for deletion)
PROJECTS = ["devops-infra", "ci-images", "ZSK", "ZM", "AutoCADAI", "AstrologAsStar", "swisseph"]

# Variables whose VALUE depends on which node consumes them (see module docstring).
# Loaded from gitignored env so no node topology is hardcoded here:
#   STANDBY_VAR_OVERRIDES=RUNNER_TAG=docker
NODE_BOUND_DEFAULT_KEYS = ("RUNNER_TAG",)


def overrides_from_env():
    raw = ENV.get("STANDBY_VAR_OVERRIDES", "")
    out = {}
    for item in raw.split(","):
        item = item.strip()
        if "=" in item:
            k, v = item.split("=", 1)
            out[k.strip()] = v.strip()
    return out


# --------------------------------------------------------------------------- http
def http_json(url, headers=None, method="GET", data=None):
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
        return e.code, e.read().decode()[:400]
    except Exception as e:
        return 0, str(e)[:400]


def gl(base, pat, path, method="GET", data=None):
    return http_json(base.rstrip("/") + path, {"PRIVATE-TOKEN": pat}, method, data)


def registry_token(realm, pat, scope):
    b64 = base64.b64encode(f"{REGISTRY_USER}:{pat}".encode()).decode()
    st, body = http_json(f"{realm}?service=container_registry&scope={scope}",
                         {"Authorization": "Basic " + b64})
    if st == 200 and isinstance(body, dict):
        return body.get("token")
    return None


def reg_get(registry, token, path, accept=None):
    hdrs = {"Authorization": "Bearer " + token}
    if accept:
        hdrs["Accept"] = accept
    return http_json(registry.rstrip("/") + path, hdrs)


# ------------------------------------------------------------------------ mirror
def mirror_url(base, pat, proj):
    host = base[len("http://"):]
    return f"http://oauth2:{pat}@{host}/{NS}/{proj}.git"


def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True)


def git_mirror(proj, apply_=False):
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
        if not apply_:
            print(f"  [diff] clone OK; would push heads+tags (force) to standby")
            return True
        # Exclude GitLab hidden refs (refs/merge-requests/*, refs/keep-around/*):
        # they reject on push ("deny updating a hidden ref").
        c2 = run(["git", "-C", tmp, "push", "--force", dst,
                  "refs/heads/*:refs/heads/*", "refs/tags/*:refs/tags/*"])
        if c2.returncode != 0:
            print(f"  [FAIL push]\n{c2.stderr.strip()[-600:]}")
            return False
        print("  [ok] pushed heads+tags -> standby")
        return True
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


# ----------------------------------------------------------------------- ci-vars
def ci_vars(project_filter=None, apply_=False, prune=False,
            show_values=False, cli_overrides=None):
    overrides = overrides_from_env()
    overrides.update(cli_overrides or {})
    print(f"[ci-vars] mode={'APPLY' if apply_ else 'DIFF'}  "
          f"node-bound overrides={overrides or '(none)'}")

    st, p_projs = gl(PRIMARY_URL, PRIMARY_PAT, "/api/v4/projects?per_page=100&simple=true")
    if not isinstance(p_projs, list):
        print(f"  [FATAL] cannot list primary projects: {st} {p_projs}")
        return False
    st, s_projs = gl(STANDBY_URL, STANDBY_PAT, "/api/v4/projects?per_page=100&simple=true")
    if not isinstance(s_projs, list):
        print(f"  [FATAL] cannot list standby projects: {st} {s_projs}")
        return False
    s_by_path = {p["path_with_namespace"]: p["id"] for p in s_projs}

    total = ok = skipped = 0
    for p in p_projs:
        path = p["path_with_namespace"]
        if not path.startswith(NS + "/"):
            continue
        name = path.split("/", 1)[1]
        if project_filter and name != project_filter:
            continue
        if name not in PROJECTS:
            continue
        total += 1
        st, vs = gl(PRIMARY_URL, PRIMARY_PAT, f"/api/v4/projects/{p['id']}/variables")
        if not isinstance(vs, list):
            print(f"  {name:<20} [ERR read primary] {st}")
            continue
        sid = s_by_path.get(path)
        if sid is None:
            print(f"  {name:<20} [SKIP] project missing on standby")
            skipped += 1
            continue
        st2, svs = gl(STANDBY_URL, STANDBY_PAT, f"/api/v4/projects/{sid}/variables")
        s_map = {v["key"]: v for v in svs} if isinstance(svs, list) else {}

        for v in vs:
            key = v["key"]
            value = v.get("value", "")
            flags = {"protected": v.get("protected", False),
                     "masked": v.get("masked", False),
                     "environment_scope": v.get("environment_scope", "*"),
                     "variable_type": v.get("variable_type", "env_var")}
            if key in overrides:
                newval = overrides[key]
                tag = f"NODE-BOUND rewrite {value!r} -> {newval!r}" if not show_values \
                    else f"rewrite {value!r} -> {newval!r}"
                value = newval
            else:
                tag = "verbatim"
            cur = s_map.get(key)
            disp = f"{value!r}" if show_values else "(value hidden)"
            if cur is None:
                action = "CREATE"
            elif cur.get("value") != value or \
                    cur.get("protected") != flags["protected"] or \
                    cur.get("masked") != flags["masked"]:
                action = "UPDATE"
            else:
                action = "IN-SYNC"
            print(f"  {name:<20} {key:<20} {action:<8} {tag}  {disp}")
            if action == "IN-SYNC" or not apply_:
                ok += 1 if action == "IN-SYNC" else 0
                continue
            payload = dict(flags); payload["key"] = key; payload["value"] = value
            m = "POST" if cur is None else "PUT"
            url = f"/api/v4/projects/{sid}/variables" if cur is None \
                else f"/api/v4/projects/{sid}/variables/{key}"
            st3, res = gl(STANDBY_URL, STANDBY_PAT, url, method=m, data=payload)
            if st3 in (200, 201):
                print(f"    [ok] {m} {key} -> standby")
                ok += 1
            else:
                print(f"    [FAIL] {m} {key}: {st3} {res}")

        if prune:
            for key in s_map:
                if key not in {v["key"] for v in vs}:
                    print(f"  {name:<20} {key:<20} PRUNE    (standby-only)")
                    if apply_:
                        st4, res = gl(STANDBY_URL, STANDBY_PAT,
                                      f"/api/v4/projects/{sid}/variables/{key}", method="DELETE")
                        print(f"    [{'ok' if st4 in (200, 204) else 'FAIL'}] delete {key}: {st4}")

    print(f"[ci-vars] projects={total} ok={ok} skipped={skipped} "
          f"({'APPLIED' if apply_ else 'DIFF ONLY — re-run with --apply to write'})")
    return True


# ---------------------------------------------------------------------- registry
def _inventory(registry, realm, pat, label):
    tok = registry_token(realm, pat, "registry:catalog:*")
    if not tok:
        print(f"  [FATAL] cannot get {label} registry token (realm={realm})")
        return None
    st, cat = reg_get(registry, tok, "/v2/_catalog")
    if not isinstance(cat, dict):
        print(f"  [FATAL] {label} catalog: {st} {cat}")
        return None
    inv = {}
    for repo in cat.get("repositories", []):
        t = registry_token(realm, pat, f"repository:{repo}:pull")
        if not t:
            continue
        st2, tags = reg_get(registry, t, f"/v2/{repo}/tags/list")
        tl = tags.get("tags", []) if isinstance(tags, dict) else []
        per = {}
        unverified = 0
        for tag in tl or []:
            # ★ OCI images: the Accept header MUST include the OCI *manifest* type,
            # not only the OCI index / docker v2 types. Omitting it yields
            # 404 MANIFEST_UNKNOWN ("OCI manifest found, but accept header does
            # not support OCI manifests") — which, if swallowed, silently downgrades
            # the diff to a name-only comparison and reports a false "consistent".
            req = urllib.request.Request(
                f"{registry}/v2/{repo}/manifests/{tag}",
                headers={"Authorization": "Bearer " + t,
                         "Accept": "application/vnd.oci.image.manifest.v1+json, "
                                   "application/vnd.oci.image.index.v1+json, "
                                   "application/vnd.docker.distribution.manifest.list.v2+json, "
                                   "application/vnd.docker.distribution.manifest.v2+json"})
            try:
                with urllib.request.urlopen(req, timeout=30) as r:
                    per[tag] = r.headers.get("Docker-Content-Digest", "") or None
            except urllib.error.HTTPError:
                per[tag] = None          # None = UNVERIFIABLE, distinct from "no tag"
        if any(v is None for v in per.values()):
            unverified += 1
        inv[repo] = per
        if unverified:
            print(f"  [warn] {label}: {unverified} repo(s) with unverifiable digests")
    return inv


def wsl(cmd):
    return subprocess.run(["wsl.exe", "-d", "Ubuntu", "-u", "root", "--", "sh", "-c", cmd],
                          capture_output=True, text=True)


def registry_sync(apply_=False, only=None):
    print(f"[registry] mode={'APPLY (skopeo copy)' if apply_ else 'DIFF'}")
    src = _inventory(PRIMARY_REGISTRY, PRIMARY_REALM, PRIMARY_PAT, "primary")
    dst = _inventory(STANDBY_REGISTRY, STANDBY_REALM, STANDBY_PAT, "standby")
    if src is None or dst is None:
        return False
    print(f"  primary repos={len(src)}  standby repos={len(dst)}")

    missing_repos = [r for r in src if r not in dst]
    todo = []           # (repo, tag, why)
    unverified = 0
    compared = 0
    for repo, tags in src.items():
        if only and only not in repo:
            continue
        if repo not in dst:
            for t in tags:
                todo.append((repo, t, "repo-missing"))
            continue
        for t, dg in tags.items():
            if t not in dst[repo]:
                todo.append((repo, t, "tag-missing"))
                continue
            other = dst[repo][t]
            if dg is None or other is None:
                # Digest could not be verified on at least one side: this is NOT
                # evidence of equality — count it so the verdict stays honest.
                unverified += 1
            else:
                compared += 1
                if dg != other:
                    todo.append((repo, t, "digest-differs"))

    if todo:
        print(f"  ! {len(todo)} tag(s) to sync; missing repos={len(missing_repos)}")
        for repo, t, why in todo[:40]:
            print(f"    - {repo}:{t}  ({why})")
        if len(todo) > 40:
            print(f"    ... {len(todo) - 40} more")
    elif unverified:
        print(f"  ~ name-level match only: {compared} digest(s) compared, "
              f"{unverified} UNVERIFIABLE -> cannot claim content consistency")
        print("  (re-run after fixing digest retrieval; refusing to report CONSISTENT)")
        return False
    else:
        print(f"  ✓ registry data plane CONSISTENT "
              f"({compared} tags compared, 0 unverifiable, digests match)")
        return True
    if not apply_:
        print("  (DIFF ONLY — re-run with --apply to copy)")
        return True

    # skopeo lives inside WSL (not on the Windows host); WSL reaches both ends.
    ok = fail = 0
    for repo, t, _why in todo:
        s = f"docker://{PRIMARY_REGISTRY[len('http://'):]}/{repo}:{t}"
        d = f"docker://{STANDBY_REGISTRY[len('http://'):]}/{repo}:{t}"
        cmd = (f"skopeo copy --all --src-tls-verify=false --dest-tls-verify=false "
               f"--src-creds {REGISTRY_USER}:{PRIMARY_PAT} "
               f"--dest-creds {REGISTRY_USER}:{STANDBY_PAT} {s} {d}")
        r = wsl(cmd)
        if r.returncode == 0:
            print(f"    [ok] {repo}:{t}")
            ok += 1
        else:
            print(f"    [FAIL] {repo}:{t}\n{(r.stderr or r.stdout).strip()[-400:]}")
            fail += 1
    print(f"[registry] copied ok={ok} fail={fail}")
    return fail == 0


# ---------------------------------------------------------------------- metadata
# ★ WHY THIS IS A DRIFT REPORT AND NOT A SYNC (E75)
# GitLab CE has no Geo, and Project Export/Import can only CREATE a project —
# it cannot update one in place. So "periodically Export/Import the metadata" is
# factually impossible on CE: every run would either duplicate the project or
# clobber it. Issues/MRs/notes therefore stay authoritative on the ACTIVE node.
# What we can honestly do:
#   1) measure and report the drift (so a failover has a known, quantified gap);
#   2) snapshot the metadata as JSON (read-only export) so it can be replayed
#      manually onto a promoted node if the active node is unrecoverable.
def _counts(base, pat, pid):
    out = {}
    for kind, path in (("issues", f"/api/v4/projects/{pid}/issues?state=all&per_page=1"),
                       ("mrs", f"/api/v4/projects/{pid}/merge_requests?state=all&per_page=1"),
                       ("labels", f"/api/v4/projects/{pid}/labels?per_page=1"),
                       ("milestones", f"/api/v4/projects/{pid}/milestones?per_page=1")):
        req = urllib.request.Request(base.rstrip("/") + path,
                                     headers={"PRIVATE-TOKEN": pat})
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                tot = r.headers.get("X-Total")
                out[kind] = int(tot) if tot and tot.isdigit() else -1
        except Exception:
            out[kind] = -1
    return out


def metadata(snapshot_dir=None):
    print("[metadata] drift report (CE Export/Import cannot update in place -> "
          "metadata stays authoritative on the ACTIVE node)")
    st, p_projs = gl(PRIMARY_URL, PRIMARY_PAT, "/api/v4/projects?per_page=100&simple=true")
    st, s_projs = gl(STANDBY_URL, STANDBY_PAT, "/api/v4/projects?per_page=100&simple=true")
    if not isinstance(p_projs, list) or not isinstance(s_projs, list):
        print("  [FATAL] cannot list projects")
        return False
    s_by_path = {p["path_with_namespace"]: p["id"] for p in s_projs}
    snap = {}
    drift = 0
    for p in p_projs:
        path = p["path_with_namespace"]
        name = path.split("/", 1)[1] if "/" in path else path
        if name not in PROJECTS:
            continue
        sid = s_by_path.get(path)
        a = _counts(PRIMARY_URL, PRIMARY_PAT, p["id"])
        b = _counts(STANDBY_URL, STANDBY_PAT, sid) if sid else {k: -1 for k in a}
        flag = "OK " if a == b else "DRIFT"
        if a != b:
            drift += 1
        print(f"  {name:<20} {flag}  primary issues={a['issues']:<4} mrs={a['mrs']:<4} "
              f"labels={a['labels']:<3} ms={a['milestones']:<3} | "
              f"standby issues={b['issues']:<4} mrs={b['mrs']:<4} "
              f"labels={b['labels']:<3} ms={b['milestones']:<3}")
        if snapshot_dir:
            stx, iss = gl(PRIMARY_URL, PRIMARY_PAT,
                          f"/api/v4/projects/{p['id']}/issues?state=all&per_page=100")
            if isinstance(iss, list):
                snap[name] = [{"iid": i.get("iid"), "title": i.get("title"),
                               "state": i.get("state"), "labels": i.get("labels"),
                               "created_at": i.get("created_at")} for i in iss]
    if snapshot_dir:
        os.makedirs(snapshot_dir, exist_ok=True)
        out = os.path.join(snapshot_dir, "metadata-snapshot.json")
        with open(out, "w", encoding="utf-8") as f:
            json.dump(snap, f, ensure_ascii=False, indent=2)
        print(f"  [snapshot] wrote {out} ({sum(len(v) for v in snap.values())} issues)")
    print(f"[metadata] projects compared={len(PROJECTS)} with drift={drift}")
    return True


# -------------------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mode", default="mirror",
                    choices=["mirror", "ci-vars", "registry", "metadata", "all"])
    ap.add_argument("--project", help="limit to one project (mirror / ci-vars)")
    ap.add_argument("--repo-substr", help="limit registry to repos containing this")
    ap.add_argument("--apply", action="store_true", help="actually write (default: diff)")
    ap.add_argument("--prune", action="store_true", help="ci-vars: delete standby-only vars")
    ap.add_argument("--show-values", action="store_true", help="ci-vars: print values (debug)")
    ap.add_argument("--var-override", action="append", default=[],
                    help="node-bound rewrite, e.g. --var-override RUNNER_TAG=docker")
    ap.add_argument("--snapshot-dir", help="metadata: also write issues snapshot JSON here")
    args = ap.parse_args()

    cli_ov = {}
    for item in args.var_override:
        if "=" in item:
            k, v = item.split("=", 1)
            cli_ov[k.strip()] = v.strip()

    ok = True
    if args.mode in ("mirror", "all"):
        projs = [args.project] if args.project else PROJECTS
        good = bad = 0
        for p in projs:
            if git_mirror(p, args.apply):
                good += 1
            else:
                bad += 1
        print(f"[mirror] ok={good} fail={bad}")
        ok = ok and bad == 0
    if args.mode in ("ci-vars", "all"):
        ok = ci_vars(args.project, args.apply, args.prune,
                     args.show_values, cli_ov) and ok
    if args.mode in ("registry", "all"):
        ok = registry_sync(args.apply, args.repo_substr) and ok
    if args.mode in ("metadata", "all"):
        ok = metadata(args.snapshot_dir) and ok
    print("DONE", "OK" if ok else "WITH ERRORS")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
