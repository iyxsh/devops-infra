#!/usr/bin/env python3
"""n8n 工作流部署工具（幂等）。

用途
    把本目录下的 wf-*.json 部署到本地 n8n（n8n VM，宿主经端口转发 127.0.0.1:5679）。
    走 n8n **public REST API**（X-N8N-API-KEY），不依赖 UI、不需要 ssh。

设计要点
    * 幂等：按工作流 **name** 匹配——已存在则 PUT 更新，不存在则 POST 新建。
      因此重复运行安全，不会产生重复工作流。
    * 密钥不入库：JSON 里用 `__GITLAB_PAT__` / `__ATOMGIT_PAT__` 占位，部署时分别从
      ../.secrets/gitlab_pat.txt 与 ../.secrets/atomgit.env 读入并替换；仓库中永远是占位符。
    * 不改动 GitLab 侧：wf-02 复用既有 webhook path `gitlab-event-relay`，
      6 个项目的 hook 无需变更。

用法
    python deploy.py                 # 部署全部 wf-*.json（保持/收敛 active 状态）
    python deploy.py --activate      # 部署后把每个工作流置为 active
    python deploy.py --dry-run       # 只显示将要做什么
    python deploy.py wf-01-health-check.json   # 只部署指定文件

环境
    N8N_BASE   默认 http://127.0.0.1:5679（宿主端口转发 → n8n VM :5678）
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
BASE = os.environ.get("N8N_BASE", "http://127.0.0.1:5679")

PLACEHOLDERS = {
    "__GITLAB_PAT__": os.path.join(SECRETS, "gitlab_pat.txt"),
    # Atomgit PAT 存在 .secrets/atomgit.env（KEY=VALUE 形式），故用 (文件, 键) 定位
    "__ATOMGIT_PAT__": (os.path.join(SECRETS, "atomgit.env"), "ATOMGIT_PAT"),
    # CNB（cnb.cool）PAT：单文件整内容即密钥
    "__CNB_PAT__": os.path.join(SECRETS, "cnb_pat.txt"),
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
    "httpHeaderAuth": {
        "name": "GitLab PAT (n8n)",
        "type": "httpHeaderAuth",
        "data": lambda: {"name": "PRIVATE-TOKEN",
                         "value": _read_secret(os.path.join(SECRETS, "gitlab_pat.txt"))},
    },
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
    '"__CRED_GITLAB_HEADER__"': "httpHeaderAuth",
    '"__CRED_ATOMGIT_QUERY__"': "httpQueryAuth",
    '"__CRED_CNB_HEADER__"': "httpHeaderAuth_cnb",
}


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


def load_workflow(path, creds):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    for ph, secret_spec in PLACEHOLDERS.items():
        if ph in text:
            text = text.replace(ph, _resolve_placeholder(secret_spec))
    for token, ctype in CRED_PLACEHOLDERS.items():
        if token in text:
            text = text.replace(token, json.dumps(creds[ctype], ensure_ascii=False))
    return json.loads(text)


def ensure_credentials(key):
    """幂等确保 2 个凭据存在，返回 {类型: {"id":..,"name":..}}。"""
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


def main():
    ap = argparse.ArgumentParser(description="部署 n8n 工作流（幂等）")
    ap.add_argument("files", nargs="*", help="要部署的 JSON（缺省=全部 wf-*.json）")
    ap.add_argument("--activate", action="store_true", help="部署后置为 active")
    ap.add_argument("--dry-run", action="store_true", help="只显示计划，不实际调用")
    args = ap.parse_args()

    files = args.files or sorted(glob.glob(os.path.join(HERE, "wf-*.json")))
    if not files:
        raise SystemExit("没有找到 wf-*.json")

    key = _api_key()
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


if __name__ == "__main__":
    sys.exit(main())
