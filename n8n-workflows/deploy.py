#!/usr/bin/env python3
"""n8n 工作流部署工具（幂等）。

用途
    把本目录下的 wf-*.json 部署到本地 n8n（现役 WSL2 平台：http://n8n.local:5678）。
    走 n8n **public REST API**（X-N8N-API-KEY），不依赖 UI、不需要 ssh。

设计要点
    * 幂等：按工作流 **name** 匹配——已存在则 PUT 更新，不存在则 POST 新建。
      因此重复运行安全，不会产生重复工作流。
    * 密钥不入库：JSON 里用 `__GITLAB_PAT__` / `__ATOMGIT_PAT__` 占位，部署时分别从
      ../.secrets/gitlab_pat.txt 与 ../.secrets/atomgit.env 读入并替换；仓库中永远是占位符。
    * **角色凭据（2026-09-25 P1 引入，P3 扩到 5 枚）**：GitLab 凭据不再是一个 root，而是按
      职责角色分设 5 枚 httpHeaderAuth（triage / dev / review / ops / **release**），令牌取自
      ../.secrets/role-identities.env 的 `SVC_*_TOKEN`。JSON 中改用的占位符见
      CRED_PLACEHOLDERS。**root 占位符 `__CRED_GITLAB_HEADER__` 已废弃**：一旦某文件仍
      引用它，部署会直接报错退出（防止漏改）。设计见 ../docs/ROLE-IDENTITY-DESIGN.md。
      ★ `release`(svc-release, Maintainer 40) 是全目录唯一高危身份，**只允许出现在
      wf-13 审批消费执行器**里（merge MR / 打 tag），且必须在该工作流的 HITL 分支之后。
    * **审批人白名单（2026-09-25 P3 引入）**：JSON 里写 `__APPROVERS__`（**不带引号**），它
      替换为 **JS 数组字面量**（单引号形式 `['root']` —— 必须单引号：替换发生在
      `json.loads` 之前，双引号会撑破 JSON 字符串层级）。取值优先级：环境变量
      `WB_APPROVERS`（逗号分隔） > ../.secrets/approvers.txt（每行一个，`#` 注释） >
      `['root']`。用于 wf-13 判定 `/approve` 是否来自「人类审批人」——机器人（`svc-*`）
      的评论一律不算数。
    * 端点不入库：JSON 里用 `__GITLAB_HOST__` / `__REGISTRY_HOST__` / `__N8N_HOST__` /
      `__GITLAB_PROJECT_ID__` 占位（2026-09-18 平台换代时引入，用于消灭写死的
      `192.168.77.10/.11`）。取值优先级：环境变量 > ../.secrets/devops.env > 内置默认。
      → 换平台（PVE→WSL2、改端口、迁移主机）只需改一处配置，不用动 9 个 JSON。
    * 不改动 GitLab 侧：wf-02 复用既有 webhook path `gitlab-event-relay`，
      6 个项目的 hook 无需变更。

用法
    python deploy.py                 # 部署全部 wf-*.json（保持/收敛 active 状态）
    python deploy.py --activate      # 部署后把每个工作流置为 active
    python deploy.py --dry-run       # 只显示将要做什么
    python deploy.py wf-01-health-check.json   # 只部署指定文件
    python deploy.py --prune-legacy-cred       # 独立收尾：删旧 root 凭据（内部 REST）

环境
    N8N_BASE   默认 http://n8n.local:5678（容器网络内服务名 alias）
"""
import argparse
import glob
import json
import os
import sys
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
SECRETS = os.path.join(REPO, ".secrets")
BASE = os.environ.get("N8N_BASE", "http://n8n.local:5678")

PLACEHOLDERS = {
    "__GITLAB_PAT__": os.path.join(SECRETS, "gitlab_pat.txt"),
    # Atomgit PAT 存在 .secrets/atomgit.env（KEY=VALUE 形式），故用 (文件, 键) 定位
    "__ATOMGIT_PAT__": (os.path.join(SECRETS, "atomgit.env"), "ATOMGIT_PAT"),
    # CNB（cnb.cool）PAT：单文件整内容即密钥
    "__CNB_PAT__": os.path.join(SECRETS, "cnb_pat.txt"),
}

# ---------------------------------------------------------------------------
# 平台端点占位符（2026-09-18 引入）
#
# 背景：PVE 时代 9 个工作流全部把 `http://192.168.77.10`（gitlab-ce VM）与
# `http://192.168.77.11:5678`（n8n VM）写死在 HTTP Request 节点的 url 上，
# 另外把运维工单项目 id `11` 写死在路径里。平台迁到 WSL2 后这些端点全部失效，
# 而容器内 `localhost` 又是容器自己 —— 属于「换一次平台就要手改 58 处」的定时炸弹。
#
# 现在 JSON 里只留 host[:port] 占位符（**不含 scheme**，因为源里已是 `http://<ph>...`，
# 若占位符含 `http://` 会拼成 `http://http://...`）。
#
# 取值优先级：环境变量 > SECRETS/devops.env > DEFAULT_ENDPOINTS
# ---------------------------------------------------------------------------
ENDPOINT_ENV = {
    "__GITLAB_HOST__": "GITLAB_HOST",
    "__REGISTRY_HOST__": "REGISTRY_HOST",
    "__N8N_HOST__": "N8N_HOST",
    "__GITLAB_PROJECT_ID__": "GITLAB_PROJECT_ID",
}

# 现役 WSL2 平台默认值（compose 网络 alias，见 devops-infra/wsl2/docker-compose.yml）。
# GITLAB_PROJECT_ID 默认 1：新 GitLab 里运维工单项目是第 1 个建的，实际项目 id
# 以 `GET /api/v4/projects?search=ops` 为准，可用 devops.env / 环境变量覆盖。
DEFAULT_ENDPOINTS = {
    "__GITLAB_HOST__": "gitlab.local:8080",
    "__REGISTRY_HOST__": "gitlab.local:5050",
    "__N8N_HOST__": "n8n.local:5678",
    "__GITLAB_PROJECT_ID__": "1",
}

# ---------------------------------------------------------------------------
# n8n Credentials（2026-09-12 引入）
#
# 为什么不把 PAT 写在节点参数里：n8n 只对 **Credentials** 做加密（N8N_ENCRYPTION_KEY），
# 节点参数是明文存进 SQLite 的。所以仓库 JSON 里已不再出现任何密钥字面量，改为：
#   * HTTP Request 节点用 authentication=genericCredentialType 引用凭据
#   * JSON 中写占位字符串 "__CRED_GITLAB_HEADER__" / "__CRED_ATOMGIT_QUERY__" /
#     "__CRED_CNB_HEADER__"，部署时替换为 {"id": "...", "name": "..."}（凭据本体在 n8n 里加密存放）
#   * Code 节点拿不到凭据（本版本 getCredentials/$credentials 均不可用），
#     故所有需要鉴权的 HTTP 一律放在 HTTP Request 节点里，Code 节点只做纯计算
# ---------------------------------------------------------------------------
CREDENTIALS = {
    "httpQueryAuth": {
        "name": "Atomgit PAT (n8n)",
        "type": "httpQueryAuth",
        "data": lambda: {"name": "access_token",
                         "value": _resolve_placeholder(PLACEHOLDERS["__ATOMGIT_PAT__"])},
    },
    # CNB（cnb.cool）鉴权走 Bearer：节点用 httpHeaderAuth 引用，头名 Authorization。
    # 注意：这里的 dict key 是「内部区分键」(httpHeaderAuth_cnb)，不能与 GitLab 的
    # httpHeaderAuth 冲突；但发给 n8n 的 credential type 必须是真实类型 httpHeaderAuth。
    "httpHeaderAuth_cnb": {
        "name": "CNB PAT (n8n)",
        "type": "httpHeaderAuth",
        "data": lambda: {"name": "Authorization",
                         "value": "Bearer " + _read_secret(os.path.join(SECRETS, "cnb_pat.txt"))},
    },
}

CRED_PLACEHOLDERS = {
    '"__CRED_GITLAB_HEADER__"': None,          # ← 已废弃（root）；见下方 _LEGACY 处理
    '"__CRED_GITLAB_TRIAGE__"': "httpHeaderAuth_triage",
    '"__CRED_GITLAB_DEV__"': "httpHeaderAuth_dev",
    '"__CRED_GITLAB_REVIEW__"': "httpHeaderAuth_review",
    '"__CRED_GITLAB_OPS__"': "httpHeaderAuth_ops",
    '"__CRED_GITLAB_RELEASE__"': "httpHeaderAuth_release",
    '"__CRED_WEBHOOK_TOKEN__"': "httpHeaderAuth_webhook",
    '"__CRED_ATOMGIT_QUERY__"': "httpQueryAuth",
    '"__CRED_CNB_HEADER__"': "httpHeaderAuth_cnb",
}

# ---------------------------------------------------------------------------
# 角色身份层凭据（2026-09-25 P1「编排内移」）
#
# 背景：P0 已建 7 个实例级 Service Account + 最小 scope PAT（见
# config/role-identities.yaml、docs/ROLE-IDENTITY-DESIGN.md）。P1 的目标是把
# n8n 侧「一个 root 凭据打天下」拆成**按职责角色分设**，使 Issue/MR 的作者
# 归因到正确的机器身份（svc-triage / svc-dev / svc-review …）。
#
#   角色映射（实测能力边界见 docs/ROLE-IDENTITY-DESIGN.md §14）：
#     triage  Planner(15)      建单 / 评论 / 关单 —— 所有「告警类」工作流
#     dev     Developer(30)    建分支 / 建 MR —— 角色路由工作流
#     review  Reporter(20)     评审评论 —— 角色路由工作流
#     ops     Developer(30)    只读探测（pipelines / statistics）—— 巡检类工作流
#        ★ statistics=true 要求 ≥ Reporter(20)：Planner(15) 读不到，
#          故 wf-04/05/07 这类要读体积/流水线的工作流不能归 triage。
#
# PAT 明文只在创建时返回一次，存于 .secrets/role-identities.env（gitignore）。
# ---------------------------------------------------------------------------
ROLE_TOKEN_ENV = os.path.join(SECRETS, "role-identities.env")
WEBHOOK_SECRET_FILE = os.path.join(SECRETS, "webhook_secret.txt")
APPROVERS_FILE = os.path.join(SECRETS, "approvers.txt")
APPROVERS_PLACEHOLDER = "__APPROVERS__"

ROLE_CREDENTIALS = [
    ("httpHeaderAuth_triage", "GitLab PAT triage (n8n)", "SVC_TRIAGE_TOKEN"),
    ("httpHeaderAuth_dev", "GitLab PAT dev (n8n)", "SVC_DEV_TOKEN"),
    ("httpHeaderAuth_review", "GitLab PAT review (n8n)", "SVC_REVIEW_TOKEN"),
    ("httpHeaderAuth_ops", "GitLab PAT ops (n8n)", "SVC_QA_TOKEN"),
    # release：Maintainer(40)，唯一能 merge 受保护分支 / 打 tag 的身份。
    # ★ 只应被 wf-13（审批消费执行器）引用，且位于 HITL 批准分支之后。
    ("httpHeaderAuth_release", "GitLab PAT release (n8n)", "SVC_RELEASE_TOKEN"),
]

for _key, _name, _env_key in ROLE_CREDENTIALS:
    CREDENTIALS[_key] = {
        "name": _name,
        "type": "httpHeaderAuth",
        "data": (lambda e=_env_key: {
            "name": "PRIVATE-TOKEN",
            "value": _resolve_placeholder((ROLE_TOKEN_ENV, e)),
        }),
    }

# GitLab → n8n 入站 webhook 的共享密钥。GitLab 把它放在 `X-Gitlab-Token` 头里，
# n8n Webhook 节点用 headerAuth 校验 —— 校验失败在**节点入口**就 403，不会进入工作流。
CREDENTIALS["httpHeaderAuth_webhook"] = {
    "name": "GitLab Webhook Token (n8n)",
    "type": "httpHeaderAuth",
    "data": lambda: {"name": "X-Gitlab-Token",
                     "value": _read_secret(WEBHOOK_SECRET_FILE)},
}

# P1 之前所有工作流共用的 root 凭据名（迁移后应予吊销/删除）
LEGACY_ROOT_CRED_NAME = "GitLab PAT (n8n)"


def _read_secret(path):
    if not os.path.exists(path):
        raise SystemExit(f"缺少密钥文件：{path}")
    with open(path, encoding="utf-8") as f:
        return f.read().strip()


def _resolve_placeholder(spec):
    """spec 为路径字符串（整文件内容即密钥），或 (env文件, 键名) 元组。"""
    if isinstance(spec, tuple):
        env_file, key = spec
        if not os.path.exists(env_file):
            raise SystemExit(f"缺少密钥文件：{env_file}")
        with open(env_file, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                if k.strip() == key:
                    return v.strip()
        raise SystemExit(f"{env_file} 中缺少键 {key}")
    return _read_secret(spec)


def _api_key():
    return _read_secret(os.path.join(SECRETS, "n8n_api_key.txt"))


def req(key, method, path, data=None):
    url = BASE + path
    body = json.dumps(data, ensure_ascii=False).encode("utf-8") if data is not None else None
    r = urllib.request.Request(url, data=body, method=method)
    r.add_header("X-N8N-API-KEY", key)
    r.add_header("Content-Type", "application/json; charset=utf-8")
    r.add_header("Accept", "application/json")
    try:
        with urllib.request.urlopen(r, timeout=30) as resp:
            raw = resp.read().decode("utf-8") or "{}"
            return resp.status, json.loads(raw)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")[:500]
    except Exception as e:  # 连接失败等
        return 0, str(e)


def n8n_session():
    """登录 n8n **内部 REST**（cookie 会话），返回一个带 CookieJar 的 opener。

    为什么需要它：n8n Public API（X-N8N-API-KEY）**不支持 DELETE 凭据**
    （`DELETE /api/v1/credentials/:id` 返回 `405 DELETE method not allowed`）；
    删凭据只能走内部 `/rest/credentials/:id`。凭据取 `../.secrets/n8n_account.txt`
    （第 1 行 = 邮箱/登录名，第 2 行 = 密码）。
    """
    import http.cookiejar
    acct = _read_secret(os.path.join(SECRETS, "n8n_account.txt")).splitlines()
    if len(acct) < 2:
        raise SystemExit("n8n_account.txt 需要两行：第 1 行邮箱/登录名，第 2 行密码")
    cj = http.cookiejar.CookieJar()
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
    payload = json.dumps({"emailOrLdapLoginId": acct[0].strip(),
                          "password": acct[1].strip()}).encode("utf-8")
    r = urllib.request.Request(BASE + "/rest/login", data=payload,
                               headers={"Content-Type": "application/json"})
    try:
        with opener.open(r, timeout=30) as resp:
            if resp.status != 200:
                raise SystemExit(f"n8n 内部登录失败 HTTP {resp.status}")
    except urllib.error.HTTPError as e:
        raise SystemExit(f"n8n 内部登录失败 HTTP {e.code}：{e.read().decode('utf-8','replace')[:200]}")
    return opener


def req_internal(opener, method, path, data=None):
    """走内部 REST 会话发请求；返回 (status, json_or_text)。"""
    body = json.dumps(data, ensure_ascii=False).encode("utf-8") if data is not None else None
    headers = {"Content-Type": "application/json"} if body is not None else {}
    r = urllib.request.Request(BASE + path, data=body, method=method, headers=headers)
    try:
        with opener.open(r, timeout=30) as resp:
            raw = resp.read().decode("utf-8") or "{}"
            try:
                return resp.status, json.loads(raw)
            except Exception:
                return resp.status, raw[:300]
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")[:300]
    except Exception as e:
        return 0, str(e)


def _read_env_file(path):
    """读取 KEY=VALUE 形式的环境文件，返回 dict（缺文件返回空 dict）。"""
    out = {}
    if not os.path.exists(path):
        return out
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


_ENDPOINT_CACHE = None


def resolve_endpoints():
    """解析平台端点占位符：环境变量 > SECRETS/devops.env > DEFAULT_ENDPOINTS。

    结果缓存，避免每个文件都打印一遍。
    """
    global _ENDPOINT_CACHE
    if _ENDPOINT_CACHE is not None:
        return _ENDPOINT_CACHE
    env_file = _read_env_file(os.path.join(SECRETS, "devops.env"))
    out = {}
    for ph, env_key in ENDPOINT_ENV.items():
        val = os.environ.get(env_key) or env_file.get(env_key) or DEFAULT_ENDPOINTS[ph]
        out[ph] = val
        src = ("环境变量" if os.environ.get(env_key)
               else "devops.env" if env_file.get(env_key) else "默认值")
        print(f"[端点] {ph} = {val}   ({src})")
    _ENDPOINT_CACHE = out
    return out


def resolve_approvers():
    """解析 `__APPROVERS__` → **JS 数组字面量**文本（供 wf-13 Code 节点内联）。

    ★ 必须用**单引号**：本替换发生在 `json.loads` **之前**的纯文本阶段，若注入
    `["root"]` 这种带双引号的 JSON 数组，裸双引号会撑破宿主的 JSON 字符串层级 ⇒
    `JSONDecodeError`。单引号在 JSON 字符串里合法、在 JS 里同样是合法字符串字面量。

    取值优先级：环境变量 `WB_APPROVERS`（逗号分隔） > SECRETS/approvers.txt（每行一个，
    `#` 开头为注释） > `['root']`。

    为什么需要它：wf-13 的 `/approve` 必须来自**人类审批人**。n8n 里跑的角色身份
    （`svc-*`）全是 bot，若不加白名单，任何能评论的机器人（含 wf-13 自己的回评）都成了
    审批人 ⇒ HITL 闸门被自动化绕过。本平台人类账号是 `root`。
    """
    raw = os.environ.get("WB_APPROVERS")
    if raw:
        names = [x.strip() for x in raw.split(",") if x.strip()]
        src = "环境变量 WB_APPROVERS"
    elif os.path.exists(APPROVERS_FILE):
        with open(APPROVERS_FILE, encoding="utf-8") as f:
            names = [ln.strip() for ln in f
                     if ln.strip() and not ln.strip().startswith("#")]
        src = "approvers.txt"
    else:
        names = ["root"]
        src = "默认值"
    names = [n for n in names if n]
    if not names:
        names = ["root"]
        src += "（空表回退）"
    # 白名单里只可能是 GitLab username；出现引号/反斜杠说明来源被污染，直接拒绝，
    # 否则会破坏 JSON 字符串层级（本替换早于 json.loads）。
    bad = [n for n in names if "'" in n or '"' in n or "\\" in n]
    if bad:
        raise SystemExit(f"approvers 含非法字符（引号/反斜杠）：{bad}")
    print(f"[审批人] {names}   ({src})")
    return "[" + ", ".join("'" + n + "'" for n in names) + "]"


def load_workflow(path, creds):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    for ph, secret_spec in PLACEHOLDERS.items():
        if ph in text:
            text = text.replace(ph, _resolve_placeholder(secret_spec))
    for ph, val in resolve_endpoints().items():
        if ph in text:
            text = text.replace(ph, val)
    # 审批人白名单（P3）：替换为 **JS 数组字面量**（单引号），故 JSON 里写 __APPROVERS__（不带引号）
    if APPROVERS_PLACEHOLDER in text:
        text = text.replace(APPROVERS_PLACEHOLDER, resolve_approvers())
    for token, ctype in CRED_PLACEHOLDERS.items():
        if token in text:
            if ctype is None:
                raise SystemExit(
                    f"{os.path.basename(path)} 仍在引用已废弃的 root 凭据占位符 {token}。\n"
                    f"  P1 起必须改用角色凭据之一：\n"
                    f"    __CRED_GITLAB_TRIAGE__  (建单/评论/关单)\n"
                    f"    __CRED_GITLAB_DEV__     (建分支/MR)\n"
                    f"    __CRED_GITLAB_REVIEW__  (评审评论)\n"
                    f"    __CRED_GITLAB_OPS__     (只读探测 pipelines/statistics)\n"
                    f"    __CRED_GITLAB_RELEASE__ (★高危：merge MR / 打 tag / 读项目级审批配置)\n"
                    f"                            使用范围：wf-13（HITL 审批消费执行）+ wf-15（全自动\n"
                    f"                            放行路径：读 approvals 配置 + 直连合并 MR）。")
            text = text.replace(token, json.dumps(creds[ctype], ensure_ascii=False))
    return json.loads(text)


def ensure_credentials(key):
    """幂等确保全部凭据存在，返回 {键: {"id":..,"name":..}}。"""
    st, res = req(key, "GET", "/api/v1/credentials?limit=250")
    if st != 200:
        raise SystemExit(f"无法列出凭据（HTTP {st}）：{res}")
    have = {c["name"]: c["id"] for c in res.get("data", [])}
    out = {}
    for ctype, spec in CREDENTIALS.items():
        nm = spec["name"]
        if nm in have:
            print(f"[凭据] 复用 {nm}  ({ctype})  id={have[nm]}")
        else:
            st2, r2 = req(key, "POST", "/api/v1/credentials",
                          {"name": nm, "type": spec["type"], "data": spec["data"]()})
            if st2 not in (200, 201) or not isinstance(r2, dict) or "id" not in r2:
                raise SystemExit(f"创建凭据「{nm}」失败 HTTP {st2}：{r2}")
            have[nm] = r2["id"]
            print(f"[凭据] 新建 {nm}  ({ctype})  id={r2['id']}")
        out[ctype] = {"id": have[nm], "name": nm}
    return out


def prune_legacy_root_cred(key):
    """吊销 P1 之前共用的 root 凭据（先确认已无工作流引用，再删除）。

    这是 R8「切换后吊销旧的 root 凭据引用」的落地。删除前会扫描全部工作流，
    只要还有任何节点引用它就直接拒绝，避免把还活着的链路打瞎。

    ★ 删凭据走**内部 REST**（`/rest/credentials/:id`）：Public API 不支持 DELETE 凭据
    （`DELETE /api/v1/credentials/:id` 返回 `405 DELETE method not allowed`）。
    """
    st, lst = req(key, "GET", "/api/v1/workflows?limit=250")
    if st != 200:
        raise SystemExit(f"无法列出工作流（HTTP {st}）：{lst}")
    refs = []
    for w in lst.get("data", []):
        for n in w.get("nodes", []):
            for _, c in (n.get("credentials") or {}).items():
                if c.get("name") == LEGACY_ROOT_CRED_NAME:
                    refs.append(f"{w['name']} / {n.get('name')}")
    if refs:
        print(f"[吊销] 中止：仍有 {len(refs)} 个节点引用「{LEGACY_ROOT_CRED_NAME}」：")
        for r in refs:
            print(f"        - {r}")
        return 1

    opener = n8n_session()
    st, res = req_internal(opener, "GET", "/rest/credentials")
    if st != 200 and not isinstance(res, (dict, list)):
        print(f"[吊销] 无法列出凭据 HTTP {st}：{str(res)[:200]}")
        return 1
    rows = res.get("data", res if isinstance(res, list) else [])
    hit = [c for c in rows if c.get("name") == LEGACY_ROOT_CRED_NAME]
    if not hit:
        print(f"[吊销] 「{LEGACY_ROOT_CRED_NAME}」已不存在，无需处理")
        return 0
    cid = hit[0]["id"]
    st2, r2 = req_internal(opener, "DELETE", f"/rest/credentials/{cid}")
    if st2 not in (200, 204):
        print(f"[吊销] 删除失败 HTTP {st2}：{str(r2)[:200]}")
        return 1
    st3, rows2 = req_internal(opener, "GET", "/rest/credentials")
    left = [c["name"] for c in rows2.get("data", [])] if isinstance(rows2, dict) else []
    print(f"[吊销] 已删除 root 凭据「{LEGACY_ROOT_CRED_NAME}」(id={cid})，HTTP {st2}")
    print(f"[吊销] 复核剩余凭据：{left}")
    return 0


def main():
    ap = argparse.ArgumentParser(description="部署 n8n 工作流（幂等）")
    ap.add_argument("files", nargs="*", help="要部署的 JSON（缺省=全部 wf-*.json）")
    ap.add_argument("--activate", action="store_true", help="部署后置为 active")
    ap.add_argument("--dry-run", action="store_true", help="只显示计划，不实际调用")
    ap.add_argument("--prune-legacy-cred", action="store_true",
                    help=f"独立收尾动作：删除已无任何引用的旧 root 凭据"
                         f"「{LEGACY_ROOT_CRED_NAME}」（不部署工作流；若仍有节点引用则拒绝并列出）"
                         "（走内部 REST，Public API 不支持 DELETE 凭据）")
    args = ap.parse_args()

    key = _api_key()

    # --prune-legacy-cred 是**独立收尾动作**：短路返回，不做全量部署
    # （早期版本会先跑一遍全量部署再吊销，纯属多余；且会让部署日志淹没吊销结果）。
    if args.prune_legacy_cred:
        print("== 收尾：吊销旧 root 凭据 ==")
        return prune_legacy_root_cred(key)

    files = args.files or sorted(glob.glob(os.path.join(HERE, "wf-*.json")))
    if not files:
        raise SystemExit("没有找到 wf-*.json")

    creds = ensure_credentials(key)
    st, lst = req(key, "GET", "/api/v1/workflows?limit=250")
    if st != 200:
        raise SystemExit(f"无法列出工作流（HTTP {st}）：{lst}")
    existing = {w["name"]: w["id"] for w in lst.get("data", [])}
    print(f"n8n 现有工作流：{len(existing)} 个")

    for path in files:
        wf = load_workflow(path, creds)
        name = wf["name"]
        payload = {k: wf[k] for k in ("name", "nodes", "connections", "settings") if k in wf}
        if name in existing:
            wid = existing[name]
            print(f"[更新] {os.path.basename(path)}  →  {wid}  ({name})")
            if not args.dry_run:
                st, res = req(key, "PUT", f"/api/v1/workflows/{wid}", payload)
        else:
            print(f"[新建] {os.path.basename(path)}  →  (新)  ({name})")
            if not args.dry_run:
                st, res = req(key, "POST", "/api/v1/workflows", payload)
                wid = res.get("id") if isinstance(res, dict) else None
        if args.dry_run:
            continue
        if st not in (200, 201):
            print(f"   !! 失败 HTTP {st}: {res}")
            continue
        print(f"   成功 (HTTP {st}) id={wid}")
        if args.activate:
            st2, _ = req(key, "POST", f"/api/v1/workflows/{wid}/activate")
            print(f"   激活 -> HTTP {st2}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
