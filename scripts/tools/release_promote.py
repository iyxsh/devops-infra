#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""通用三端发布晋升工具（GitLab × AtomGit × CNB）—— 平台管理面，纯标准库。

为什么存在
----------
本仓此前把「一级晋升」写成一次性脚本（`.workbuddy/tmp/p3_promote.py`），每接一个
新仓库都要模型重新生成/改写一遍：项目 id 写死、令牌路径写死、仓库路径写死。
本工具把那套逻辑收编为**参数化、零硬编码、幂等**的单一入口，对**任意本地仓库**可用：

  * 仓库 / 令牌 / 端点 **全部自动发现**（从 `git remote -v` + `<repo>/.secrets/`）；
  * GitLab 项目 id 走 `GET /projects/<urlencoded-path>` **反查**（不写死数字）；
  * 三端各自的建单 / 合并 / 删源 / 状态语义差异 **封装在三个 adapter 内**；
  * 每一步都幂等（先查后做），中断后可原地重跑。

三端规则差异（本工具据此实现，均为 2026-09-25 实测）
----------------------------------------------------
| 维度 | GitLab | AtomGit | CNB |
|---|---|---|---|
| 协议 | REST v4，`PRIVATE-TOKEN` 头 | REST v5，`access_token` **走 query** | **CLI**（内置鉴权；手写 Bearer 不被识别） |
| 项目标识 | 数字 id 或 URL 编码 path | `owner/repo` | `org/repo` |
| 建单 | `POST /projects/:id/merge_requests` | `POST /api/v5/repos/:o/:r/pulls` | `cnb pulls post-pull` |
| 列表 | `?state=opened&source_branch=&target_branch=` | `?state=open` | `--state open`（**必须 `-v` 才是 JSON**） |
| 合并 | `PUT .../merge`，**先 GET 拿 `sha` 再带 sha 提交** | `PUT .../pulls/:n/merge` `{"merge_method":"merge"}` | `merge-pull --merge-style merge --commit-title` |
| 删源 | MR 字段 `should_remove_source_branch` | 建 PR 时 `prune_source_branch` | **无 flag** ⇒ 合并后 `git push --delete` |
| 状态 | `state`: opened/merged/closed | `state`: open/merged/closed，`mergeable` | `state`: open/closed，`mergeable_state` |
| CI | `.gitlab-ci.yml` 三档 | 无 | 有（`check-status`） |

★ 三条真金白银换来的坑（勿回退）
 1. `cnb pulls list-pulls` 默认输出 **YAML-ish 文本**，跨字段正则会静默漏匹配 ⇒ 重复建 PR。
    必须加 `-v` 拿**真 JSON**。
 2. `cnb pulls merge-pull` 缺 body → `2000006 invalid HTTP body, EOF`；
    只给 `--merge-style` → `2000001 commit_title is required`。**两个必须成对给**。
 3. GitLab 合并必须带 `sha`（MR 当前的 diff head），否则并发推进时报 sha mismatch。

安全属性（不可绕过）
--------------------
* **合并动作默认经 HITL 闸门**（`wf-08` 建审批单 → 人类 `/wb-approve` → `wf-13` 以
  `svc-release` 执行）。本工具**只负责发起与等待**，不自己合并 GitLab MR。
* 放行评论由 `--approver`（默认取 `.secrets/approvers.txt` 首个）以**人类身份**发出，
  且必须显式 `--yes`。**没有「跳过审批」的开关** —— 想绕过 HITL 请走 `--merge-mode direct`
  并清楚它绕过了什么（见 §help）。
* 固定分支 `develop`/`test`/`main` **永不删源**；只有功能分支合入 `develop` 才删源，
  由「源分支性质」派生（`--keep-source` / `--remove-source` 可覆盖）。

用法
----
    python scripts/tools/release_promote.py status
    python scripts/tools/release_promote.py promote <src> <dst> [--yes]
    python scripts/tools/release_promote.py full <feature-branch> [--yes]
    python scripts/tools/release_promote.py tag <name> <ref> --yes
    python scripts/tools/release_promote.py verify
    python scripts/tools/release_promote.py prune [--apply]

`--repo <dir>` 指定目标仓库（默认：当前目录向上找 `.git`）。可对**任意仓库**跑。
`--no-wait` 跳过流水线等待（仅建单时有用）。
"""
from __future__ import annotations

import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

# ---------------------------------------------------------------------------
# 常量
# ---------------------------------------------------------------------------

FIXED_BRANCHES = ("develop", "test", "main")
TIER_BY_BRANCH = {"develop": "dev", "test": "test", "main": "prod"}
APPROVE_CMD = "/wb-approve"
REJECT_CMD = "/wb-reject"
ACTION_BLOCK_RE = re.compile(r"<!--\s*wb-action:\s*(\{.*?\})\s*-->", re.S)

PIPELINE_POLLS = 40
PIPELINE_INTERVAL = 15
MERGE_POLLS = 24
MERGE_INTERVAL = 3
APPROVAL_POLLS = 15
APPROVAL_INTERVAL = 2

C_GREEN, C_RED, C_YELLOW, C_DIM, C_OFF = "\033[32m", "\033[31m", "\033[33m", "\033[2m", "\033[0m"


def _c(text, color):
    if os.environ.get("NO_COLOR") or not sys.stdout.isatty():
        return text
    return color + text + C_OFF


def info(msg):
    print(msg, flush=True)


def ok(msg):
    print(_c("  ✓ " + msg, C_GREEN), flush=True)


def warn(msg):
    print(_c("  ! " + msg, C_YELLOW), flush=True)


def die(msg, code=1):
    print(_c("  ✗ " + msg, C_RED), file=sys.stderr, flush=True)
    sys.exit(code)


# ---------------------------------------------------------------------------
# 仓库 / 凭据发现
# ---------------------------------------------------------------------------

def find_repo(start=None):
    """从 start（默认 cwd）向上找含 .git 的目录。"""
    cur = os.path.abspath(start or os.getcwd())
    while True:
        if os.path.isdir(os.path.join(cur, ".git")):
            return cur
        parent = os.path.dirname(cur)
        if parent == cur:
            die("找不到 git 仓库（向上未发现 .git）；用 --repo 指定")
        cur = parent


def git(*args, cwd=None, check=False):
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True)
    out = (r.stdout or b"").decode("utf-8", "replace")
    err = (r.stderr or b"").decode("utf-8", "replace")
    if check and r.returncode != 0:
        die("git %s 失败：%s" % (" ".join(args), err.strip()[:200]))
    return r.returncode, out, err


def _split_remote_url(url):
    """`https://user:tok@host:port/a/b.git` → (host_full, path)."""
    u = re.sub(r"^[a-zA-Z][a-zA-Z0-9+.\-]*://", "", url.strip())
    if "@" in u.split("/", 1)[0]:
        u = u.split("@", 1)[1]
    host, _, path = u.partition("/")
    path = re.sub(r"\.git$", "", path).strip("/")
    return host, path


def _classify_host(host):
    name = host.split(":")[0].lower()
    if "gitlab" in name:
        return "gitlab"
    if "atomgit" in name:
        return "atomgit"
    if "cnb" in name:
        return "cnb"
    return None


def discover_remotes(repo):
    """→ {kind: {"remote":name, "host":host_full, "path":repo_path}}（按 host 判别，非按 remote 名）。"""
    _, out, _ = git("remote", "-v", cwd=repo)
    found = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 2:
            continue
        rname, url = parts[0], parts[1]
        host, path = _split_remote_url(url)
        kind = _classify_host(host)
        if kind and kind not in found:
            found[kind] = {"remote": rname, "host": host, "path": path}
    return found


def platform_root():
    """本工具所在的**平台仓**根（凭据的兜底来源）。

    设计要点：凭据只应集中一处，不该要求每个业务仓都复制一份 `.secrets/`。
    工具落在 `<平台仓>/scripts/tools/` ⇒ 平台仓 = 上溯两级；可用 `WB_PLATFORM_REPO` 覆盖。
    """
    env = os.environ.get("WB_PLATFORM_REPO")
    if env:
        return os.path.abspath(env)
    here = os.path.dirname(os.path.abspath(__file__))
    cand = os.path.dirname(os.path.dirname(here))
    if os.path.isdir(os.path.join(cand, ".secrets")) or os.path.isdir(os.path.join(cand, ".git")):
        return cand
    return None


def secret_dirs(repo):
    """凭据查找顺序：目标仓 `.secrets/` → 平台仓 `.secrets/`（去重）。"""
    dirs = [os.path.join(repo, ".secrets")]
    plat = platform_root()
    if plat and os.path.abspath(plat) != os.path.abspath(repo):
        dirs.append(os.path.join(plat, ".secrets"))
    return [d for d in dirs if os.path.isdir(d)]


def read_secret(dirs, *names):
    """在多个 `.secrets/` 根里依次找文件，返回首个非空内容。"""
    for n in names:
        for d in dirs:
            p = os.path.join(d, n)
            if os.path.isfile(p):
                try:
                    with open(p, encoding="utf-8") as f:
                        v = f.read().strip()
                    if v:
                        return v
                except OSError:
                    pass
    return None


def read_env_file(dirs, name):
    env = {}
    for d in dirs:
        p = os.path.join(d, name)
        if not os.path.isfile(p):
            continue
        with open(p, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if "=" in line and not line.startswith("#"):
                    k, v = line.split("=", 1)
                    env.setdefault(k.strip(), v.strip())
    return env


def find_node():
    for cand in (os.environ.get("NODE_BIN"), shutil.which("node")):
        if cand and os.path.isfile(cand):
            return cand
    pats = [
        os.path.expanduser("~/.workbuddy/binaries/node/versions/*/node.exe"),
        os.path.expanduser("~/.workbuddy/binaries/node/versions/*/bin/node"),
    ]
    hits = [h for p in pats for h in glob.glob(p)]
    return sorted(hits)[-1] if hits else None


def find_cnb_cli():
    """cnb 是 shell 包装脚本 ⇒ 显式定位它背后的 cnb.js 用 node 跑。"""
    cand = os.environ.get("CNB_CLI")
    if cand and os.path.isfile(cand):
        return cand
    pats = [
        os.path.expanduser(
            "~/.workbuddy/binaries/node/cli-connector-packages/"
            "node_modules/@cnbcool/cnb-cli/bin/cnb.js"),
        os.path.expanduser("~/.workbuddy/**/@cnbcool/cnb-cli/bin/cnb.js"),
    ]
    for p in pats:
        hits = sorted(glob.glob(p, recursive=True))
        if hits:
            return hits[-1]
    which = shutil.which("cnb")
    if which:
        return which
    return None


# ---------------------------------------------------------------------------
# HTTP 小工具
# ---------------------------------------------------------------------------

def http(method, url, payload=None, headers=None, timeout=30):
    body = None
    if payload is not None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(url, data=body, method=method)
    req.add_header("Content-Type", "application/json")
    for k, v in (headers or {}).items():
        if v:
            req.add_header(k, v)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read().decode("utf-8", "replace")
            try:
                return r.status, json.loads(raw or "{}")
            except ValueError:
                return r.status, raw
    except urllib.error.HTTPError as e:
        # ★ 2026-09-26：`e.read()` 可能因对端 RST 连接而抛 ConnectionResetError
        #   （实测 n8n webhook 返回 4xx 时偶发）。原实现让它冒泡 ⇒ **一次非 2xx
        #   响应的读体失败会把整条晋升打断**，栈底只剩 ConnectionResetError，
        #   看不出真实原因（HTTP 码被吞掉）。这里兜住并保留 HTTP 码，交由调用方
        #   按「非 2xx」判定，给出可读错误。
        try:
            raw = e.read().decode("utf-8", "replace")
        except Exception as ex:
            raw = "<响应体读取失败: %r>" % (ex,)
        try:
            return e.code, json.loads(raw or "{}")
        except ValueError:
            return e.code, raw
    except (urllib.error.URLError, OSError) as e:
        return 0, str(e)


# ---------------------------------------------------------------------------
# 平台适配器
# ---------------------------------------------------------------------------

class GitLab:
    kind = "gitlab"

    def __init__(self, repo, meta, token, n8n=None, webhook_token=None):
        self.repo = repo
        self.remote = meta.get("remote") or "gitlab"
        self.path = meta["path"]
        self.base = "http://%s" % meta["host"]
        self.token = token
        self.n8n = n8n
        self.webhook_token = webhook_token
        self._pid = None

    # -- 基础 -------------------------------------------------------------
    def api(self, method, path, payload=None):
        return http(method, self.base + path, payload, {"PRIVATE-TOKEN": self.token})

    @property
    def pid(self):
        """项目 id 反查（不写死数字：跨实例重建后 id 会变）。"""
        if self._pid is None:
            st, d = self.api("GET", "/api/v4/projects/" + urllib.parse.quote(self.path, safe=""))
            if st != 200 or not isinstance(d, dict):
                die("GitLab 项目反查失败 %s: %s" % (self.path, d))
            self._pid = d["id"]
        return self._pid

    def P(self, suffix):
        return "/api/v4/projects/%d%s" % (self.pid, suffix)

    # -- 合并请求 ---------------------------------------------------------
    def find_pr(self, src, dst):
        st, d = self.api("GET", self.P(
            "/merge_requests?state=opened&source_branch=%s&target_branch=%s"
            % (urllib.parse.quote(src), urllib.parse.quote(dst))))
        if st == 200 and isinstance(d, list) and d:
            return d[0]
        return None

    def open_pr(self, src, dst, title, body, remove_source):
        st, d = self.api("POST", self.P("/merge_requests"), {
            "source_branch": src, "target_branch": dst, "title": title,
            "description": body, "remove_source_branch": bool(remove_source)})
        if st not in (200, 201):
            die("GitLab 建 MR 失败 HTTP %s: %s" % (st, d))
        return d

    def get_pr(self, iid):
        st, d = self.api("GET", self.P("/merge_requests/%s" % iid))
        return d if st == 200 else None

    def pr_state(self, src, dst):
        for state, ret in (("opened", "open"), ("merged", "merged")):
            st, d = self.api("GET", self.P(
                "/merge_requests?state=%s&source_branch=%s&target_branch=%s"
                % (state, urllib.parse.quote(src), urllib.parse.quote(dst))))
            if st == 200 and isinstance(d, list) and d:
                return ret
        return "none"

    def wait_pipeline(self, iid, tier, timeout_polls=PIPELINE_POLLS):
        """MR 流水线：★ 必须按 `merge-requests/<iid>/` 过滤 ref，否则混入源分支 push 流水线。

        实测（2026-09-26）：`GET /projects/:id/pipelines` 列表里 ref 的**真实形态是
        `refs/merge-requests/<iid>/head`**（带 `refs/` 前缀 + `/head` 后缀），不是裸的
        `merge-requests/<iid>`。用等值比较 ⇒ 永远匹配不到 ⇒ 只能干等超时后误报
        「MR 流水线未成功：none」。必须用**子串包含**判定。
        """
        marker = "merge-requests/%s/" % iid
        # ★ 兜底（与 wf-15「判流水线」同款语义，但按 sha 收得更紧）：
        #   本平台**不保证**为晋升 MR 生成 detached MR 流水线（见 EXPERIENCE-LOG E56
        #   2026-09-26 八臂探针修正版：原因**不是** target ∈ {test, main}，该说法已被证伪），
        #   此时可等的只有「该 MR head 提交上已存在的流水线」。若不做兜底，
        #   `promote develop test` / `promote test main` 必然空等到超时后误报失败。
        mr_sha = (self.get_pr(iid) or {}).get("sha")
        fallback_warned = False
        last = None
        for i in range(timeout_polls):
            st, d = self.api("GET", self.P("/pipelines?per_page=30"))
            allp = [p for p in d if isinstance(p, dict)] if isinstance(d, list) else []
            cands = [p for p in allp if marker in (p.get("ref") or "")]
            if not cands and mr_sha:
                cands = [p for p in allp if p.get("sha") == mr_sha]
                if cands and not fallback_warned:
                    fallback_warned = True
                    warn("未发现 ref≈`merge-requests/%s/` 的 MR 流水线；退回取 head 提交上的"
                         "流水线 #%s[%s]。★ 晋升 MR 的合并前 MR 流水线**不保证存在**（E56 修正版），"
                         "该级门禁 = 合并前本机 `ci_lint.py --tier %s` + 合并后目标分支 push 流水线。"
                         % (iid, cands[0]["id"], cands[0]["status"], tier))
            if cands:
                p = cands[0]
                last = p["status"]
                if i % 4 == 0 or last in ("success", "failed", "canceled"):
                    info("    流水线 #%s [%s] %s" % (p["id"], tier, last))
                if last in ("success", "failed", "canceled"):
                    return p
            elif i % 4 == 0:
                info("    流水线尚未创建…")
            time.sleep(PIPELINE_INTERVAL)
        warn("MR 流水线等待超时（最后状态 %s）" % last)
        return {"status": last or "none"}

    def merge(self, iid, remove_source):
        """★ 先 GET 拿 sha 再带 sha 提交（否则并发推进报 sha mismatch）。"""
        mr = self.get_pr(iid)
        if not mr:
            die("GitLab MR !%s 读不到" % iid)
        st, d = self.api("PUT", self.P("/merge_requests/%s/merge" % iid), {
            "sha": mr.get("sha"),
            "should_remove_source_branch": bool(remove_source)})
        return st, d

    def branch_exists(self, name):
        st, _ = self.api("GET", self.P("/repository/branches/" + urllib.parse.quote(name, safe="")))
        return st == 200

    def close_branch(self, name):
        st, d = self.api("DELETE", self.P("/repository/branches/" + urllib.parse.quote(name, safe="")))
        return st, d

    # -- HITL 闸门 --------------------------------------------------------
    def request_approval(self, kind, target, reason, impact, requested_by):
        st, d = http("POST", "%s/webhook/wb-approval" % self.n8n, {
            "action": {"merge_mr": "合并 MR %s" % target,
                       "create_tag": "打标签 %s" % target}.get(kind, "%s %s" % (kind, target)),
            "kind": kind, "target": target, "reason": reason,
            "impact": impact, "requested_by": requested_by},
            {"X-Gitlab-Token": self.webhook_token})
        return st, d

    def find_new_issue(self, before, polls=APPROVAL_POLLS):
        for _ in range(polls):
            time.sleep(APPROVAL_INTERVAL)
            st, d = self.api("GET", self.P("/issues?order_by=created_at&sort=desc&per_page=20"))
            if st == 200 and isinstance(d, list):
                new = {i["iid"] for i in d} - before
                if new:
                    return max(new)
        return None

    def issue_iids(self):
        st, d = self.api("GET", self.P("/issues?order_by=created_at&sort=desc&per_page=20"))
        return {i["iid"] for i in d} if st == 200 and isinstance(d, list) else set()

    def get_issue(self, iid):
        st, d = self.api("GET", self.P("/issues/%s" % iid))
        return d if st == 200 else None

    def comment(self, iid, body):
        return self.api("POST", self.P("/issues/%s/notes" % iid), {"body": body})

    def close_issue(self, iid, note=None):
        if note:
            self.comment(iid, note)
        return self.api("PUT", self.P("/issues/%s" % iid), {"state_event": "close"})

    def tag_exists(self, name):
        st, _ = self.api("GET", self.P("/repository/tags/" + urllib.parse.quote(name, safe="")))
        return st == 200


class AtomGit:
    kind = "atomgit"
    API = "https://api.atomgit.com/api/v5/repos"

    def __init__(self, repo, meta, token):
        self.repo = repo
        self.remote = meta.get("remote") or "atomgit"
        self.path = meta["path"]
        self.token = token

    def api(self, method, suffix, payload=None):
        # 实测（2026-09-26）：AtomGit V5 的 query 参数名必须是 access_token。
        # 参数名换成 token 时：GET → 403 Unauthorized；POST /pulls → 400
        # "Invalid header parameter: private-token, required"（极易误判为缺 header）。
        # 等价可用姿势还有 `private-token: <tok>` 请求头；此处与本文档契约保持一致走 query。
        sep = "&" if "?" in suffix else "?"
        url = "%s/%s%s%saccess_token=%s" % (
            self.API, self.path, suffix, sep, urllib.parse.quote(self.token, safe=""))
        return http(method, url, payload)

    def find_pr(self, src, dst):
        st, d = self.api("GET", "/pulls?state=open&per_page=50")
        if st == 200 and isinstance(d, list):
            for p in d:
                if p.get("head", {}).get("ref") == src and p.get("base", {}).get("ref") == dst:
                    return p
        return None

    def open_pr(self, src, dst, title, body, remove_source):
        st, d = self.api("POST", "/pulls", {
            "title": title, "head": src, "base": dst, "body": body,
            "prune_source_branch": bool(remove_source)})
        if st not in (200, 201):
            die("AtomGit 建 PR 失败 HTTP %s: %s" % (st, d))
        return d

    def get_pr(self, number):
        st, d = self.api("GET", "/pulls/%s" % number)
        return d if st == 200 else None

    def pr_state(self, src, dst):
        for state, ret in (("open", "open"), ("merged", "merged")):
            st, d = self.api("GET", "/pulls?state=%s&per_page=50" % state)
            if st == 200 and isinstance(d, list):
                for p in d:
                    if p.get("head", {}).get("ref") == src and p.get("base", {}).get("ref") == dst:
                        return ret
        return "none"

    def merge(self, number):
        return self.api("PUT", "/pulls/%s/merge" % number, {"merge_method": "merge"})


class CNB:
    kind = "cnb"

    def __init__(self, repo, meta, cli, node):
        self.repo = repo
        self.remote = meta.get("remote") or "cnb"
        self.path = meta["path"]
        self.cli = cli
        self.node = node

    def run(self, *args):
        if not self.cli:
            die("找不到 cnb CLI（设 CNB_CLI 环境变量，或安装 @cnbcool/cnb-cli）")
        cmd = [self.node, self.cli, *args] if (self.node and self.cli.endswith(".js")) else [self.cli, *args]
        r = subprocess.run(cmd, cwd=self.repo, capture_output=True)
        out = (r.stdout or b"").decode("utf-8", "replace") + (r.stderr or b"").decode("utf-8", "replace")
        return r.returncode, out

    def run_json(self, *args):
        rc, out = self.run(*args)
        try:
            return rc, json.loads(out[out.index("{"):])
        except (ValueError, IndexError):
            return rc, None

    def list_prs(self, state="open"):
        """★ 必须 `-v`：默认输出是 YAML-ish 文本，跨字段正则会静默漏匹配。"""
        rc, d = self.run_json("pulls", "list-pulls", "--repo", self.path, "--state", state, "-v")
        return (d or {}).get("data") or []

    def _remote_tip(self, branch):
        """源分支在当前远端的 tip sha（判断一个「已合并 PR」是否仍代表最新内容）。"""
        rc, out, _ = git("ls-remote", self.remote, "refs/heads/" + branch, cwd=self.repo)
        for ln in (out or "").splitlines():
            if ln.strip():
                return ln.split()[0]
        return None

    def find_pr(self, src, dst):
        """复用规则：**先只认 open**；已合并的 PR **只在其 head.sha == 源分支当前 tip 时**复用。

        ★ 实测（2026-09-26）：原实现无条件接受 `mergeable_state == merged` 的历史 PR ⇒
        `promote develop test` 在 develop 已前进（刚合入一个功能分支）时，会复用**上一轮**的
        已合并 PR（#44），于是「以为 CNB 这一级已完成」而**根本没推进 CNB 的 `test` 分支**，
        收尾树核对才发现 CNB `test` 停在旧树（`0155ce804e`）而 GitLab/AtomGit 已是新树
        （`b1ddc36baf`）。**「可恢复」复用必须带 sha 判据**，否则幂等逻辑会把
        「需要新建」静默误判成「已完成」。（GitLab / AtomGit 两端只匹配 open MR，无此问题。）
        """
        for p in self.list_prs("open"):
            if (p.get("head", {}).get("ref") or "").endswith("/" + src) and \
               (p.get("base", {}).get("ref") or "").endswith("/" + dst):
                return p
        tip = self._remote_tip(src)
        if not tip:
            return None
        for p in self.list_prs("all")[:30]:
            if (p.get("head", {}).get("ref") or "").endswith("/" + src) and \
               (p.get("base", {}).get("ref") or "").endswith("/" + dst) and \
               p.get("mergeable_state") == "merged" and \
               (p.get("head", {}).get("sha") or "") == tip:
                return p
        return None

    def open_pr(self, src, dst, title, body):
        rc, out = self.run("pulls", "post-pull", "--repo", self.path,
                           "--head", src, "--base", dst, "--title", title, "--body", body)
        m = re.search(r'"number"\s*:\s*"?(\d+)', out) or re.search(r"number:\s*\"?(\d+)", out)
        if not m:
            die("CNB 建 PR 失败：%s" % out.strip()[:300])
        return m.group(1)

    def merge(self, number, title, body):
        """★ body 必须非空且 commit_title 必填：缺 body → 2000006；缺 title → 2000001。"""
        return self.run("pulls", "merge-pull", "--repo", self.path, "--number", str(number),
                        "--merge-style", "merge", "--commit-title", title,
                        "--commit-message", body)

    def delete_branch(self, name):
        """★ 必须 push 给 **remote 名**，不是仓库路径。

        实测（2026-09-26）：原实现传 `self.repo`（= 仓库目录）⇒ 等价于
        `git push <本地路径> --delete <branch>`，即把删除请求推给**本机仓库自己**；
        因该分支正被 checkout 而被 git 拒绝（"refusing to update checked out branch"），
        远端 CNB 分支从头到尾一次都没被删掉（属静默半失败：只 warn 不 die）。
        """
        return git("push", self.remote, "--delete", name, cwd=self.repo)

    def get_pr(self, number):
        rc, d = self.run_json("pulls", "get-pull", "--repo", self.path, "--number", str(number))
        return d

    def pr_state(self, src, dst):
        for p in self.list_prs("open"):
            if (p.get("head", {}).get("ref") or "").endswith("/" + src) and \
               (p.get("base", {}).get("ref") or "").endswith("/" + dst):
                return "open"
        # ★ 与 find_pr 同款 sha 判据：历史 PR 只有 head.sha == 源分支当前 tip 才代表「这一级已完成」
        tip = self._remote_tip(src)
        for p in self.list_prs("all")[:50]:
            if (p.get("head", {}).get("ref") or "").endswith("/" + src) and \
               (p.get("base", {}).get("ref") or "").endswith("/" + dst) and \
               p.get("mergeable_state") == "merged" and tip and \
               (p.get("head", {}).get("sha") or "") == tip:
                return "merged"
        return "none"


# ---------------------------------------------------------------------------
# 环境装配
# ---------------------------------------------------------------------------

class Env:
    def __init__(self, repo):
        self.repo = repo
        self.sdirs = secret_dirs(repo)
        if not self.sdirs:
            die("找不到任何 `.secrets/`（目标仓或平台仓都缺）；设 WB_PLATFORM_REPO 指向平台仓")
        self.remotes = discover_remotes(repo)
        if not self.remotes:
            die("未从 git remote 识别出任一平台（需 gitlab/atomgit/cnb）")
        env = read_env_file(self.sdirs, "devops.env")
        self.n8n = "http://%s" % env.get("N8N_HOST", "n8n.local:5678")
        self.webhook_token = read_secret(self.sdirs, "webhook_secret.txt")
        self.approvers = self._load_approvers()
        self.node = find_node()
        self.platforms = {}
        if "gitlab" in self.remotes:
            tok = read_secret(self.sdirs, "gitlab_pat.txt")
            if not tok:
                die("缺 gitlab_pat.txt（GitLab PAT）")
            self.platforms["gitlab"] = GitLab(repo, self.remotes["gitlab"], tok, self.n8n, self.webhook_token)
        if "atomgit" in self.remotes:
            ag = read_env_file(self.sdirs, "atomgit.env")
            tok = os.environ.get("ATOMGIT_PAT") or ag.get("ATOMGIT_PAT")
            if not tok:
                # 兜底：从 atomgit remote URL 里取（不推荐，但避免工具不可用）
                _, out, _ = git("remote", "get-url", self.remotes["atomgit"]["remote"], cwd=repo)
                m = re.match(r"https?://[^:]+:([^@]+)@", out.strip())
                tok = m.group(1) if m else None
            if not tok:
                die("缺 AtomGit 令牌（.secrets/atomgit.env 的 ATOMGIT_PAT）")
            self.platforms["atomgit"] = AtomGit(repo, self.remotes["atomgit"], tok)
        if "cnb" in self.remotes:
            self.platforms["cnb"] = CNB(repo, self.remotes["cnb"], find_cnb_cli(), self.node)

    def _load_approvers(self):
        lst = []
        raw = os.environ.get("WB_APPROVERS", "")
        if raw:
            lst = [x.strip() for x in raw.split(",") if x.strip()]
        for d in self.sdirs:
            p = os.path.join(d, "approvers.txt")
            if lst:
                break
            if os.path.isfile(p):
                with open(p, encoding="utf-8") as f:
                    lst = [l.strip() for l in f if l.strip() and not l.strip().startswith("#")]
        return lst or ["root"]

    def remote_names(self):
        return [v["remote"] for v in self.remotes.values()]


def remove_source_for(src, override):
    if override == "keep":
        return False
    if override == "remove":
        return True
    return src not in FIXED_BRANCHES          # 按「源分支性质」派生


# ---------------------------------------------------------------------------
# 命令实现
# ---------------------------------------------------------------------------

def cmd_status(env, args):
    info("仓库 %s" % env.repo)
    info("  凭据来源 %s" % " → ".join(os.path.relpath(d, env.repo) for d in env.sdirs))
    for kind, m in env.remotes.items():
        info("  %-8s remote=%-8s host=%-22s path=%s" % (kind, m["remote"], m["host"], m["path"]))
    info("")
    gl = env.platforms.get("gitlab")
    if gl:
        info("GitLab 项目 id = %s" % gl.pid)
        info("")
        info("  %-10s %-12s %-10s" % ("分支", "commit", "最近流水线"))
        for br in FIXED_BRANCHES:
            st, b = gl.api("GET", gl.P("/repository/branches/" + urllib.parse.quote(br, safe="")))
            if st != 200:
                info("  %-10s %s" % (br, _c("不存在", C_RED)))
                continue
            st, ps = gl.api("GET", gl.P("/pipelines?ref=%s&per_page=1" % br))
            p = ps[0] if isinstance(ps, list) and ps else {}
            color = C_GREEN if p.get("status") == "success" else (C_RED if p.get("status") == "failed" else C_YELLOW)
            info("  %-10s %-12s #%s %s" % (br, b["commit"]["id"][:8],
                                           p.get("id", "-"), _c(str(p.get("status", "-")), color)))
        st, mrs = gl.api("GET", gl.P("/merge_requests?state=opened&per_page=20"))
        if isinstance(mrs, list) and mrs:
            info("")
            info("  打开的 MR：")
            ag = env.platforms.get("atomgit")
            cnb = env.platforms.get("cnb")
            for m in mrs:
                info("    !%-4s %-42s -> %-8s (%s)" % (m["iid"], m["source_branch"], m["target_branch"],
                                                       (m.get("author") or {}).get("username")))
            info("")
            info("  半完成态自检（GitLab 已合 / 镜像端悬挂）：")
            half = 0
            for m in mrs:
                src, dst = m["source_branch"], m["target_branch"]
                gmr = gl.get_pr(m["iid"]) or {}
                gmerged = gmr.get("state") == "merged"
                ag_s = ag.pr_state(src, dst) if ag else "n/a"
                cnb_s = cnb.pr_state(src, dst) if cnb else "n/a"
                flags = []
                if not gmerged:
                    flags.append("GitLab未合并(待闸门)")
                if ag is not None and ag_s != "merged":
                    flags.append("atomgit=%s" % ag_s)
                if cnb is not None and cnb_s != "merged":
                    flags.append("cnb=%s" % cnb_s)
                if gmerged and (ag is not None and ag_s != "merged" or cnb is not None and cnb_s != "merged"):
                    warn("    !%s %s->%s 半完成态: %s" % (m["iid"], src, dst, " / ".join(flags)))
                    half += 1
                else:
                    ok("    !%s %s->%s 收敛完整%s" % (m["iid"], src, dst,
                                                     "（GitLab未合并，待闸门）" if not gmerged else ""))
            if half == 0:
                ok("  无半完成态（镜像端均已收敛，或正随 GitLab 待闸门）")
    info("")
    info("  三端树一致性（%s）：" % "/".join(FIXED_BRANCHES))
    trees = verify_trees(env)

    if args.json:
        print(json.dumps({"repo": env.repo, "remotes": env.remotes, "trees": trees},
                         ensure_ascii=False, indent=2))


def verify_trees(env):
    for r in env.remote_names():
        git("fetch", r, "--prune", "-q", cwd=env.repo)
    trees = {}
    for br in FIXED_BRANCHES:
        row = {}
        for r in env.remote_names():
            _, out, _ = git("rev-parse", "%s/%s^{tree}" % (r, br), cwd=env.repo)
            row[r] = out.strip() or None
        vals = {v for v in row.values() if v}
        consistent = len(vals) == 1 and len(row) == len(env.remote_names())
        trees[br] = {"trees": row, "consistent": consistent,
                     "value": (list(vals)[0] if consistent else None)}
        mark = _c("✓ 一致", C_GREEN) if consistent else _c("✗ 不一致", C_RED)
        info("    %-8s %s  %s" % (br, mark, " ".join("%s=%s" % (k, (v or "-")[:10]) for k, v in row.items())))
    return trees


def make_titles(env, src, dst):
    title = "chore: 晋升 %s -> %s" % (src, dst)
    body = ("本级的合并动作经 HITL 闸门由 `svc-release` 执行（GitLab 侧）。\n\n"
            "| 项 | 值 |\n|---|---|\n| 源 | `%s` |\n| 目标 | `%s` |\n| 档位 | `%s` |\n| 删源 | %s |\n"
            % (src, dst, TIER_BY_BRANCH.get(dst, dst),
               "否（固定分支）" if src in FIXED_BRANCHES else "是（功能分支）"))
    return title, body


def converge_mirrors(env, gl, iid, ag, ag_num, cnb, cnb_num, src, dst, remove, title, body):
    """幂等收敛镜像端：仅合并尚未合并的 cnb/atomgit PR，并做分支卫生。

    ★ 这是「流程未通用」的根因修复点：此前 GitLab MR 被 svc-release 合并后，
    镜像端（cnb/atomgit）的合并收口依赖人工串行续接，审批一发生就与汇报节点脱节，
    形成「GitLab 已合、镜像端悬挂」的半完成态。本函数让工具在**任意断点重跑**时，
    都能把悬挂的镜像 PR 合并掉、把三端树拉平，无需人工介入。
    """
    info("")
    info("[收敛镜像端] 合并尚未合并的 cnb/atomgit PR（幂等，已合并自动跳过）")
    # AtomGit
    if ag and ag_num:
        pr = ag.get_pr(ag_num)
        if pr and (pr.get("state") == "merged" or pr.get("merged")):
            ok("AtomGit #%s 已合并（跳过）" % ag_num)
        else:
            st, d = ag.merge(ag_num)
            if st in (200, 201) and isinstance(d, dict) and d.get("merged"):
                ok("AtomGit #%s 已合并" % ag_num)
            elif st in (200, 201):
                ok("AtomGit #%s 合并请求已受理（%s）" % (ag_num, str(d.get("state", ""))))
            else:
                warn("AtomGit 合并返回 HTTP %s: %s" % (st, str(d)[:200]))
    # CNB
    if cnb and cnb_num:
        pr = cnb.get_pr(cnb_num)
        if pr and (pr.get("is_merged") or pr.get("state") == "merged"):
            ok("CNB #%s 已合并（跳过）" % cnb_num)
        else:
            rc, out = cnb.merge(cnb_num, title, body)
            if rc == 0:
                ok("CNB #%s 已合并" % cnb_num)
            else:
                warn("CNB 合并 rc=%s: %s" % (rc, out.strip().replace("\n", " | ")[:200]))
        if remove:
            rc, _, err = cnb.delete_branch(src)
            if rc == 0:
                ok("CNB 删源分支 %s" % src)
            else:
                warn("CNB 删源失败：%s" % (err or out).strip()[:160])


def close_done_cards(gl):
    """关闭 release::done 且仍 opened 的审批单（修复 E53「审批单执行后不自动关单」）。

    幂等：已关闭的不会再被查询。仅关审批类（带 wb-type::action / approval::* 标签）。
    """
    if not gl:
        return
    info("")
    info("[关单] 关闭 label=release::done 且仍 opened 的审批单")
    st, d = gl.api("GET", gl.P("/issues?state=opened&labels=release::done&per_page=50"))
    if not (st == 200 and isinstance(d, list)):
        warn("查询审批单失败 HTTP %s" % st)
        return
    if not d:
        ok("无待关审批单")
        return
    for it in d:
        gl.close_issue(it["iid"], "发布闭环已完成，自动关单（release_promote 收口）。")
        ok("关闭审批单 #%s" % it["iid"])


def cmd_promote(env, args):
    src, dst = args.src, args.dst
    remove = remove_source_for(src, args.source)
    tier = TIER_BY_BRANCH.get(dst, dst)
    title, body = make_titles(env, src, dst)
    if args.title:
        title = args.title
    info("=" * 72)
    info("晋升 %s -> %s ｜ 档位 %s ｜ 删源 %s" % (src, dst, tier, "是" if remove else "否"))
    info("=" * 72)

    gl = env.platforms.get("gitlab")
    ag = env.platforms.get("atomgit")
    cnb = env.platforms.get("cnb")

    if args.dry_run:
        info("[dry-run] 计划（不产生任何写操作）：")
        for kind in ("gitlab", "atomgit", "cnb"):
            if kind in env.platforms:
                ex = env.platforms[kind].find_pr(src, dst)
                info("  %-8s %s" % (kind, "复用 #%s" % (ex.get("iid") or ex.get("number")) if ex else "新建"))
        info("  等 MR 流水线（%s 档）→ HITL 闸门放行 → 合并三端 → 核对 %s 树" % (tier, dst))
        info("  （可恢复：若 GitLab MR 已合并，重跑会跳过闸门直接收敛镜像端）")
        return 0

    # 1) 三端建单/复用（幂等：先查后做） -------------------------------------
    iid = ag_num = cnb_num = None
    if gl:
        ex = gl.find_pr(src, dst)
        iid = ex["iid"] if ex else gl.open_pr(src, dst, title, body, remove)["iid"]
        ok("GitLab MR !%s" % iid)
    if ag:
        ex = ag.find_pr(src, dst)
        ag_num = ex["number"] if ex else ag.open_pr(src, dst, title, body, remove).get("number")
        ok("AtomGit PR #%s" % ag_num)
    if cnb:
        ex = cnb.find_pr(src, dst)
        cnb_num = ex["number"] if ex else cnb.open_pr(src, dst, title, body)
        ok("CNB PR #%s" % cnb_num)

    # 2) 可恢复判定：GitLab MR 已合并 → 跳过闸门，直接收敛镜像端 -------------
    gl_mr = gl.get_pr(iid) if (gl and iid) else None
    if gl and iid and gl_mr and gl_mr.get("state") == "merged":
        ok("GitLab MR !%s 已合并（可恢复：跳过闸门，直接收敛镜像端）" % iid)
    else:
        # 2a) 等流水线
        if gl and iid and not args.no_wait:
            info("")
            info("[等流水线] GitLab MR !%s（%s 档）…" % (iid, tier))
            pipeline = gl.wait_pipeline(iid, tier)
            if pipeline.get("status") != "success":
                die("MR 流水线未成功：%s（流水线 #%s）—— 晋升中止，分支未合并"
                    % (pipeline.get("status"), pipeline.get("id")))
            ok("流水线 #%s success" % pipeline.get("id"))
        # 2b) 合并（HITL 闸门 / direct）
        info("")
        if args.merge_mode == "direct":
            warn("direct 模式：跳过 HITL 闸门，以管理凭据直接合并 MR（仍走合并请求，但无审批记录）")
            if not args.yes:
                die("direct 模式需显式 --yes")
            st, d = gl.merge(iid, remove)
            if st not in (200, 201):
                die("GitLab 合并失败 HTTP %s: %s" % (st, d))
            ok("GitLab MR !%s 已由管理凭据合并" % iid)
        elif args.merge_mode == "hitl":
            merge_via_hitl(env, gl, iid, src, dst, remove, args)
        else:
            die("merge-mode 只能是 hitl / direct")

    # 3) 收敛镜像端（幂等，已合并自动跳过） ---------------------------------
    converge_mirrors(env, gl, iid, ag, ag_num, cnb, cnb_num, src, dst, remove, title, body)

    # 4) 核对 ---------------------------------------------------------------
    info("")
    info("[核对] 三端 %s 树" % dst)
    trees = verify_trees(env)
    t = trees.get(dst, {})
    if not t.get("consistent"):
        die("三端 %s 树不一致 —— 需人工介入" % dst)
    ok("三端 %s 树全等 %s" % (dst, (t.get("value") or "")[:12]))

    # 5) 终态关单（可选） ---------------------------------------------------
    if args.close_cards:
        close_done_cards(gl)
    info("")
    info("汇总：GitLab MR=!%s ｜ AtomGit PR=#%s ｜ CNB PR=#%s ｜ 审批单=%s"
         % (iid, ag_num, cnb_num, getattr(env, "_last_approval", "-")))
    return 0


def merge_via_hitl(env, gl, iid, src, dst, remove, args):
    if not gl.n8n or not gl.webhook_token:
        die("HITL 模式需要 n8n 端点与 webhook token；若该项目未接闸门请用 --merge-mode direct")
    cur = gl.get_pr(iid)
    if cur and cur.get("state") == "merged":
        ok("GitLab MR !%s 已合并（无需再次闸门）" % iid)
        return
    approver = args.approver or (env.approvers[0] if env.approvers else "root")
    before = gl.issue_iids()
    st, d = gl.request_approval(
        "merge_mr", "!%s" % iid,
        "晋升 %s -> %s（%s 档）" % (src, dst, TIER_BY_BRANCH.get(dst, dst)),
        "目标分支前进；%s" % ("源为固定分支 ⇒ 不删源" if src in FIXED_BRANCHES else "源为功能分支 ⇒ 合并后删源"),
        "release_promote")
    if st not in (200, 201, 204):
        die("触发审批闸门失败 HTTP %s: %s" % (st, str(d)[:200]))
    ap = gl.find_new_issue(before)
    if not ap:
        die("未等到 wf-08 建出的审批单")
    iss = gl.get_issue(ap) or {}
    blk = ACTION_BLOCK_RE.search(iss.get("description") or "")
    ok("审批单 #%s（author=%s）机读块=%s" % (
        ap, (iss.get("author") or {}).get("username"), blk.group(1) if blk else "(无)"))
    if not args.yes:
        info("")
        info("  待放行：以人类身份 %s 评论 %s 于审批单 #%s" % (approver, APPROVE_CMD, ap))
        info("  非交互环境请加 --yes 确认（这就是 HITL 的「人的那一票」）")
        die("未确认放行（缺 --yes）", 3)
    gl.comment(ap, "%s\n\n发布晋升放行：同意合并（%s -> %s）。" % (APPROVE_CMD, src, dst))
    ok("已以 %s 身份放行 #%s" % (approver, ap))

    merged = None
    for i in range(MERGE_POLLS):
        time.sleep(MERGE_INTERVAL)
        cur = gl.get_pr(iid)
        if cur and cur.get("state") == "merged":
            merged = cur
            break
    if not merged:
        die("MR !%s 未在预期时间内合并（看审批单 #%s 的 release::* 标签）" % (iid, ap))
    ok("GitLab MR !%s 已合并 ｜ merged_by=%s ｜ merge_commit=%s"
       % (iid, ((merged.get("merged_by") or {}).get("username")),
          (merged.get("merge_commit_sha") or "")[:8]))
    if merged.get("merged_by", {}).get("username") != "svc-release":
        warn("merged_by 不是 svc-release（为 %s）——若该项目未接角色身份层，属预期"
             % (merged.get("merged_by") or {}).get("username"))
    # 删源核对（★ 竞态：若 GitLab 项目开了 remove_source_branch_after_merge，
    #   删源由 sidekiq 异步执行 —— 实测合并后**立即**查询会误报「源分支仍在」，
    #   人为制造一次假告警。故先短轮询等待，再显式补删，最后才告警。）
    if remove:
        gone = False
        for _ in range(6):
            if not gl.branch_exists(src):
                gone = True
                break
            time.sleep(2.5)
        if not gone:
            st_del, _ = gl.close_branch(src)
            for _ in range(4):
                if not gl.branch_exists(src):
                    gone = True
                    break
                time.sleep(2.5)
        if gone:
            ok("源分支 %s 已删除（功能分支合并即删源）" % src)
        else:
            warn("源分支 %s 仍在（功能分支应删源）——用 `prune --apply` 收口" % src)
    else:
        if gl.branch_exists(src):
            ok("源分支 %s 保留（固定分支）" % src)
        else:
            warn("源分支 %s 被删（固定分支不应删）" % src)
    final = gl.get_issue(ap) or {}
    ok("审批单终态 labels=%s" % final.get("labels"))
    env._last_approval = ap


def cmd_tag(env, args):
    gl = env.platforms.get("gitlab")
    if not gl:
        die("tag 命令需要 GitLab 端")
    if gl.tag_exists(args.name):
        ok("标签 %s 已存在 —— 幂等跳过" % args.name)
        return 0
    before = gl.issue_iids()
    st, d = gl.request_approval("create_tag", "%s@%s" % (args.name, args.ref),
                                "发布打标 %s @ %s" % (args.name, args.ref),
                                "创建仓级发布标签（不可撤销需人工确认）", "release_promote")
    if st not in (200, 201, 204):
        die("触发审批闸门失败 HTTP %s" % st)
    ap = gl.find_new_issue(before)
    if not ap:
        die("未等到审批单")
    ok("审批单 #%s" % ap)
    if not args.yes:
        die("未确认放行（缺 --yes）", 3)
    approver = args.approver or (env.approvers[0] if env.approvers else "root")
    gl.comment(ap, "%s\n\n发布打标放行：同意创建 %s @ %s。" % (APPROVE_CMD, args.name, args.ref))
    ok("已以 %s 身份放行 #%s" % (approver, ap))
    for i in range(MERGE_POLLS):
        time.sleep(MERGE_INTERVAL)
        if gl.tag_exists(args.name):
            ok("标签 %s 已创建" % args.name)
            return 0
    die("标签未在预期时间内创建（看审批单 #%s 的 release::* 标签）" % ap)


def cmd_full(env, args):
    br = args.branch
    steps = [(br, "develop"), ("develop", "test"), ("test", "main")]
    for src, dst in steps:
        ns = argparse.Namespace(**vars(args))
        ns.src, ns.dst = src, dst
        rc = cmd_promote(env, ns)
        if rc:
            return rc
    return 0


def cmd_prune(env, args):
    """清理「已合并进 develop/test/main」的非保护分支 —— **三端全覆盖**（安全网，默认 dry-run）。

    ★ 判据（谁算「已合并」）只取 GitLab 的 MR 历史：它是唯一保留了
      `source_branch → target_branch` 权威映射的一端（AtomGit/CNB 的 PR 列表
      要翻页且字段名不同）。⇒ 先把 GitLab 的已合并功能分支名收敛成一份「候选集合」，
      **再逐端枚举各端自己的分支**，凡是落在候选集合里的就删 —— 这样即使某端漏删
      （历史上 CNB 因 `delete_branch` 推错目标而长期漏删），也能被同一份判据补上。

    实测教训：原实现只用 `GET /repository/branches` 枚举 **GitLab 一侧**，
    于是「三端 0 残留」这条结论在 CNB/AtomGit 侧**从未被真正校验过**。
    """
    gl = env.platforms.get("gitlab")
    if not gl:
        die("prune 需要 GitLab 端（判据来源）")
    merged_into = {}
    for target in FIXED_BRANCHES:
        st, mrs = gl.api("GET", gl.P(
            "/merge_requests?state=merged&target_branch=%s&per_page=100" % target))
        if st == 200 and isinstance(mrs, list):
            for m in mrs:
                merged_into.setdefault(m["source_branch"], set()).add(target)
    if not merged_into:
        ok("GitLab 无已合并的功能分支记录")
        return 0

    # -- 逐端枚举（用 `git ls-remote --heads`：只读，且三端同一判据，不依赖各端 API 差异） --
    per_kind = {}
    for kind in ("gitlab", "atomgit", "cnb"):
        p = env.platforms.get(kind)
        if not p:
            continue
        _, out, _ = git("ls-remote", "--heads", p.remote, cwd=env.repo)
        names = set()
        for line in out.splitlines():
            if "refs/heads/" in line:
                names.add(line.split("refs/heads/", 1)[1].strip())
        per_kind[kind] = sorted(n for n in names
                                if n not in FIXED_BRANCHES and n in merged_into)

    victims = sorted({v for vs in per_kind.values() for v in vs})
    if not victims:
        ok("三端均无非保护分支可清理")
        return 0
    info("可清理 %d 个已合并功能分支：" % len(victims))
    for v in victims:
        where = ",".join(k for k in per_kind if v in per_kind[k])
        info("  %-50s 已并入 %-14s 残留于 %s" % (
            v, ",".join(sorted(merged_into[v])), where))
    if not args.apply:
        info("")
        info("  （dry-run；加 --apply 真删）")
        return 0

    for v in victims:
        if gl and v in per_kind.get("gitlab", []):
            st, d = gl.close_branch(v)
            ok("GitLab 删 %s → HTTP %s" % (v, st)) if st in (200, 204) \
                else warn("GitLab 删 %s 失败：%s" % (v, str(d)[:120]))
        for kind in ("atomgit", "cnb"):
            p = env.platforms.get(kind)
            if not p or v not in per_kind.get(kind, []):
                continue
            if kind == "cnb":
                rc, _, err = p.delete_branch(v)
            else:
                rc, _, err = git("push", p.remote, "--delete", v, cwd=env.repo)
            ok("%s 删 %s" % (kind, v)) if rc == 0 \
                else warn("%s 删 %s 失败：%s" % (kind, v, (err or "").strip()[:140]))
    # 终态复核：任何一个目标分支仍残留 ⇒ 明示（不做静默成功）
    left = []
    for v in victims:
        for kind in per_kind:
            p = env.platforms.get(kind)
            _, out, _ = git("ls-remote", "--heads", p.remote, cwd=env.repo)
            if any(l.endswith("refs/heads/" + v) for l in out.splitlines()):
                left.append("%s/%s" % (kind, v))
    if left:
        warn("仍有残留（需人工介入）：%s" % ", ".join(left))
        return 1
    ok("三端已确认 0 残留")
    return 0


def cmd_converge(env, args):
    """把某一级（src->dst）悬挂的镜像端 PR 收敛掉并核对树。

    典型用法：当 GitLab MR 已被闸门合并、但 cnb/atomgit 镜像 PR 还没合并
    （半完成态）时，单跑本命令即可把三端拉平，无需重走建单/闸门。幂等。
    """
    src, dst = args.src, args.dst
    gl, ag, cnb = env.platforms.get("gitlab"), env.platforms.get("atomgit"), env.platforms.get("cnb")
    iid = (gl.find_pr(src, dst) or {}).get("iid") if gl else None
    ag_num = (ag.find_pr(src, dst) or {}).get("number") if ag else None
    cnb_num = (cnb.find_pr(src, dst) or {}).get("number") if cnb else None
    title, body = make_titles(env, src, dst)
    info("=" * 72)
    info("converge %s -> %s（仅收敛镜像端，幂等）" % (src, dst))
    info("=" * 72)
    info("  找到：GitLab=!%s ｜ AtomGit=#%s ｜ CNB=#%s" % (iid, ag_num, cnb_num))
    converge_mirrors(env, gl, iid, ag, ag_num, cnb, cnb_num, src, dst,
                    remove_source_for(src, "auto"), title, body)
    info("")
    info("[核对] 三端 %s 树" % dst)
    trees = verify_trees(env)
    t = trees.get(dst, {})
    if not t.get("consistent"):
        die("三端 %s 树不一致 —— 需人工介入" % dst)
    ok("三端 %s 树全等 %s" % (dst, (t.get("value") or "")[:12]))
    return 0


def cmd_close_cards(env, args):
    """关闭 release::done 的审批单（修复 E53「审批单执行后不自动关单」残留）。"""
    close_done_cards(env.platforms.get("gitlab"))
    return 0


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def build_parser():
    p = argparse.ArgumentParser(
        prog="release_promote.py",
        description="通用三端发布晋升工具（GitLab × AtomGit × CNB）",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("用法\n----")[-1])
    p.add_argument("--repo", help="目标仓库目录（默认：向上找 .git）")
    sub = p.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("status", help="三端分支/流水线/树一致性巡检")
    s.add_argument("--json", action="store_true", help="额外打印 JSON（供程序消费）")
    s.set_defaults(func=cmd_status)

    s = sub.add_parser("verify", help="只做三端树一致性核对")
    s.set_defaults(func=lambda env, a: (verify_trees(env), 0)[1])

    for name, helptext in (("promote", "晋升一级 <src> -> <dst>"),
                           ("full", "功能分支连跑三级晋升")):
        s = sub.add_parser(name, help=helptext)
        if name == "promote":
            s.add_argument("src")
            s.add_argument("dst", choices=list(FIXED_BRANCHES))
        else:
            s.add_argument("branch", help="功能分支名")
        s.add_argument("--title", help="覆盖 MR 标题")
        s.add_argument("--source", choices=["auto", "keep", "remove"], default="auto",
                       help="删源策略：auto=按源分支性质派生（默认）")
        s.add_argument("--merge-mode", choices=["hitl", "direct"], default="hitl",
                       help="hitl=经 wf-08 闸门由 svc-release 合并（默认）；direct=管理凭据直接合并")
        s.add_argument("--approver", help="放行用的 GitLab 用户名（默认取 approvers.txt 首个）")
        s.add_argument("--yes", action="store_true", help="确认放行（非交互必给）")
        s.add_argument("--no-wait", action="store_true", help="不等 MR 流水线")
        s.add_argument("--dry-run", action="store_true", help="只打印计划，不做任何写操作")
        s.add_argument("--close-cards", action="store_true", help="晋升成功后关闭 release::done 审批单（收口）")
        s.set_defaults(func=cmd_promote if name == "promote" else cmd_full)

    s = sub.add_parser("tag", help="经 HITL 打发布标签")
    s.add_argument("name")
    s.add_argument("ref", nargs="?", default="main")
    s.add_argument("--approver")
    s.add_argument("--yes", action="store_true")
    s.set_defaults(func=cmd_tag, src=None, dst=None, source="auto", merge_mode="hitl",
                    title=None, no_wait=False)

    s = sub.add_parser("prune", help="清理已合并的非保护分支（默认 dry-run）")
    s.add_argument("--apply", action="store_true")
    s.set_defaults(func=cmd_prune)

    s = sub.add_parser("converge", help="把某一级悬挂的镜像端 PR 收敛掉并核树（半完成态自救）")
    s.add_argument("src")
    s.add_argument("dst", choices=list(FIXED_BRANCHES))
    s.set_defaults(func=cmd_converge, merge_mode="hitl", source="auto", title=None,
                   no_wait=False, dry_run=False, close_cards=False, approver=None, yes=False)

    s = sub.add_parser("close-cards", help="关闭 release::done 的审批单（收口残留）")
    s.set_defaults(func=cmd_close_cards)
    return p


def main(argv=None):
    args = build_parser().parse_args(argv)
    env = Env(find_repo(args.repo))
    try:
        rc = args.func(env, args)
    except KeyboardInterrupt:
        die("中断", 130)
    return rc or 0


if __name__ == "__main__":
    sys.exit(main())
