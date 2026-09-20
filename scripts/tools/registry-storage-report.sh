#!/usr/bin/env bash
# ============================================================
# registry-storage-report.sh —— 量 GitLab Container Registry 的
#   「物理占用 / 活跃唯一层 / 重复层 / 可回收（孤儿）」
# ------------------------------------------------------------
# 用法（在有 docker 守护进程的机器上执行；Windows 侧会自动转交 WSL）：
#     bash scripts/tools/registry-storage-report.sh
#     REGISTRY_HOST=gitlab.local:5050 GITLAB_HOST=gitlab.local:8080 bash scripts/tools/registry-storage-report.sh
#
# 为什么需要它（口径纪律，踩过的坑）：
#   ① **物理 ≠ 逻辑**：GitLab Registry 的 blob 是**全局 CAS**（按 sha256 去重，跨仓只存一份），
#      所以「多个镜像引用同一层」在物理上**不浪费** —— 只有层字节完全相同才共享。
#      别把「逻辑重复」当「可回收空间」。
#   ② **量物理只能查元数据库**：`docker/registry` 元数据库的 `blobs.size` 是**压缩后**大小；
#      `sum()` 前必须按 digest 去重（直接 join `layers` 会把旧清单的层重复计数）。
#      ⇒ **绝不在 WSL 里对 registry 全目录跑 `du -sh`，也不要无索引的大 CTE**
#        （实测把宿主压到可用 808MB、WSL 报 0x8007274c 失去响应）。
#   ③ **"孤儿"必须用对口径**（2026-09-20 更正）：
#      ✗ 错：`blobs b left join manifest_references mr on mr.child_id=b.id where mr.child_id is null`
#        —— 本版 registry 的 `manifest_references` **是空表**，且 `child_id` 指向的是 **manifest**
#        而不是 blob ⇒ 会把**全部** blob 误判成孤儿。
#      ✓ 对：dead blob = `not exists(layers.digest=b.digest) and
#        not exists(manifests.configuration_blob_digest=b.digest)`。
#   ④ ★★★ **「物理 − 活跃唯一层」的差额 ≠ 待 GC 孤儿**（2026-09-20 决定性结论）：
#      差额的真实身份是 **「无 tag 历史 manifest 仍在引用的层」** —— 每次 push 覆盖 `:latest`
#      都会留下一个无 tag 的旧 manifest，它仍在 `manifests`/`layers` 表里 ⇒
#      **在线 GC 永远不会删**（GC 只删不在 layers/config 里的 blob）。
#      实测：97 blobs/6241MB 中 **dead 仅 2 个/2229 字节**；而 34 层/**3903MB 是历史残留**。
#      ⇒ 要回收它必须**显式删无 tag manifest**（registry 原生 `DELETE /v2/<name>/manifests/<digest>`）
#        或启用 Container Registry cleanup policy（并先打开全局
#        `container_expiration_policies_enable_historic_entries`，否则只管启用后新建的）。
#      本脚本会打印这两块：dead blob + 历史残留层。
#   ⑤ **层 GC 时滞**：删 manifest 后层入 review 队列（`reviewafter` 默认 24h）才删，
#      所以**物理占用先升后降** —— 判「省了多少」必须等队列过期。
#
# 凭据：读 .secrets/devops.env（host）+ .secrets/gitlab_pat.txt（PAT）。
#       不把口令写进本文件。
# ============================================================
set -u

# ---- Windows → WSL 自动转交（与 ci-images/build.sh 同范式）----
WSL_DISTRO="${WSL_DISTRO:-Ubuntu}"
if ! grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; then
  SELF_POSIX="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  case "$SELF_POSIX" in
    /[a-zA-Z]/*)
      # ★ 盘符转小写：git-bash 的 $PWD 可能是 /E/...，WSL 只有 /mnt/e/...
      _drv="$(printf '%s' "$SELF_POSIX" | sed -E 's|^/([a-zA-Z])/.*$|\1|' | tr 'A-Z' 'a-z')"
      _rest="$(printf '%s' "$SELF_POSIX" | sed -E 's|^/[a-zA-Z]/||')"
      SELF_WSL="/mnt/$_drv/$_rest" ;;
    *) SELF_WSL="$SELF_POSIX" ;;
  esac
  exec wsl.exe -d "$WSL_DISTRO" -u root --exec /usr/bin/bash -lc "/usr/bin/bash '$SELF_WSL'${1:+ $*}"
fi

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ENVF="$ROOT/.secrets/devops.env"
PATF="$ROOT/.secrets/gitlab_pat.txt"

getenv() { [ -f "$ENVF" ] && grep -E "^$1=" "$ENVF" | head -1 | cut -d= -f2- | tr -d '\r"'"'" ; }
GITLAB_HOST="${GITLAB_HOST:-$(getenv GITLAB_HOST)}"; GITLAB_HOST="${GITLAB_HOST:-gitlab.local:8080}"
REGISTRY_HOST="${REGISTRY_HOST:-$(getenv REGISTRY_HOST)}"; REGISTRY_HOST="${REGISTRY_HOST:-gitlab.local:5050}"

API="http://$GITLAB_HOST"; REG="http://$REGISTRY_HOST"
PAT="$(tr -d '\r\n' < "$PATF" 2>/dev/null || true)"
[ -z "$PAT" ] && { echo "✗ 缺 PAT：$PATF" >&2; exit 1; }

echo "=== Registry 存储体检 ===  GitLab=$GITLAB_HOST  Registry=$REGISTRY_HOST"

# ---- A) 物理占用（元数据库）----
CID="$(docker ps --format '{{.Names}}' | grep -i '^gitlab' | head -1)"
if [ -n "$CID" ]; then
  q() { docker exec "$CID" gitlab-psql -d registry -t -A -c "$1" 2>/dev/null; }
  echo
  echo "--- A) 物理占用（元数据库 $CID/registry）---"
  q "select 'blob 数        : '||count(*) from blobs"
  q "select '物理总量      : '||pg_size_pretty(coalesce(sum(size),0))||'  ('||coalesce(sum(size),0)||' bytes)' from blobs"
  q "select 'manifest 数   : '||count(*) from manifests"
  q "select 'tag 数        : '||count(*) from tags"
  q "select 'repository 数 : '||count(*) from repositories"
  echo "真实 dead blob（口径：不在 layers、也不是任何 manifest 的 config）："
  q "select '  dead blob    : '||count(*)||' 个  '||pg_size_pretty(coalesce(sum(b.size),0)) from blobs b where not exists(select 1 from layers l where l.digest=b.digest) and not exists(select 1 from manifests m where m.configuration_blob_digest=b.digest)"
  echo "★ 历史残留（无 tag 历史 manifest 仍在引用的层 —— **在线 GC 不会删**，须显式删 manifest）："
  q "select '  无 tag manifest: '||count(*)||' 个  （总 manifest '||(select count(*) from manifests)||'，有 tag '||(select count(distinct manifest_id) from tags)||'）' from manifests m where not exists(select 1 from tags t where t.manifest_id=m.id)"
  q "with live_m as (select distinct manifest_id from tags), live_l as (select distinct digest from layers where manifest_id in (select manifest_id from live_m)), all_l as (select distinct digest, size from layers) select '  历史残留层   : '||count(*)||' 个  '||pg_size_pretty(coalesce(sum(size),0))||'  ← 这才是「物理 − 活跃唯一层」差额的真实身份' from all_l where digest not in (select digest from live_l)"
  echo "GC 队列（reviews 到期后仍未引用即删）："
  q "select '  blob   待审 : '||count(*)||'   最早到期 '||coalesce(min(review_after)::text,'-') from gc_blob_review_queue"
  q "select '  manifest待审: '||count(*)||'   最早到期 '||coalesce(min(review_after)::text,'-') from gc_manifest_review_queue"
  echo "  （now = $(date -u '+%Y-%m-%d %H:%M:%S') UTC）"
  echo "  ⓘ cleanup policy 的生效前提（全局开关，走 GitLab API 看）："
  echo "     container_expiration_policies_enable_historic_entries = false ⇒ 策略只管启用后新建的条目"
  echo "     （查法：curl -H \"PRIVATE-TOKEN: \$PAT\" \$GITLAB_HOST/api/v4/application/settings）"
else
  echo "（未见 gitlab 容器，跳过物理部分）"
fi

# ---- B) 逻辑 / 去重（Registry HTTP API）----
CAT="$(curl -s --noproxy '*' -u "root:$PAT" \
  "$API/jwt/auth?service=container_registry&scope=registry:catalog:*" \
  | python3 -c 'import sys,json;print(json.load(sys.stdin).get("token",""))' 2>/dev/null)"
[ -z "$CAT" ] && { echo "✗ 取 catalog token 失败（GitLab API 不可达？）" >&2; exit 1; }
curl -s --noproxy '*' -H "Authorization: Bearer $CAT" "$REG/v2/_catalog?n=1000" \
  | python3 -c 'import sys,json;print("\n".join(json.load(sys.stdin).get("repositories",[])))' > /tmp/reg-repos.txt

python3 - "$API" "$REG" "$PAT" <<'PY'
import json, subprocess, sys, collections
API, REG, PAT = sys.argv[1], sys.argv[2], sys.argv[3]
_t = {}
def curl(url, token=None, accept=None):
    c = ['curl', '-s', '--noproxy', '*']
    if token: c += ['-H', 'Authorization: Bearer ' + token]
    if accept: c += ['-H', 'Accept: ' + accept]
    return subprocess.run(c + [url], capture_output=True, text=True).stdout
def tok(repo):
    if repo not in _t:
        u = '%s/jwt/auth?service=container_registry&scope=repository:%s:pull' % (API, repo)
        _t[repo] = json.loads(subprocess.run(['curl','-s','--noproxy','*','-u','root:'+PAT,u],
                                             capture_output=True, text=True).stdout or '{}').get('token','')
    return _t[repo]
ACCEPT = ','.join(['application/vnd.oci.image.index.v1+json',
                   'application/vnd.oci.image.manifest.v1+json',
                   'application/vnd.docker.distribution.manifest.list.v2+json',
                   'application/vnd.docker.distribution.manifest.v2+json'])
repos = [l.strip() for l in open('/tmp/reg-repos.txt') if l.strip()]
use = collections.defaultdict(lambda: {'size': 0, 'refs': []})
per, total = [], 0
for r in repos:
    tk = tok(r)
    if not tk: continue
    for tag in json.loads(curl('%s/v2/%s/tags/list' % (REG, r), token=tk) or '{}').get('tags') or []:
        raw = curl('%s/v2/%s/manifests/%s' % (REG, r, tag), token=tk, accept=ACCEPT)
        try: m = json.loads(raw)
        except Exception: continue
        if m.get('manifests'):
            sub = next((x for x in m['manifests']
                        if x.get('platform',{}).get('os')=='linux'
                        and x.get('platform',{}).get('architecture')=='amd64'), None)
            if not sub: continue
            try: m = json.loads(curl('%s/v2/%s/manifests/%s' % (REG, r, sub['digest']), token=tk, accept=ACCEPT))
            except Exception: continue
        ls = m.get('layers') or []
        if not ls: continue
        sz = sum(l['size'] for l in ls) + (m.get('config',{}).get('size') or 0)
        total += sz; per.append((r, tag, sz, len(ls)))
        for l in ls:
            use[l['digest']]['size'] = l['size']
            use[l['digest']]['refs'].append('%s:%s' % (r, tag))
print('\n--- B) 逻辑体积 / 去重（Registry HTTP API）---')
for r, t, sz, n in sorted(per, key=lambda x: -x[2]):
    print('%9.1f MB  %2d 层  %s:%s' % (sz/1048576, n, r, t))
u = sum(v['size'] for v in use.values())
dup = {d: v for d, v in use.items() if len(v['refs']) > 1}
waste = sum(v['size']*(len(v['refs'])-1) for v in dup.values())
print('\n镜像(标签)数        : %d' % len(per))
print('逻辑总体积          : %.1f MB（未去重前）' % (total/1048576))
print('唯一层数 / 唯一体积 : %d / %.1f MB  ← **这才是物理上界**' % (len(use), u/1048576))
print('去重比              : %.2f : 1' % (total/u if u else 0))
print('逻辑重复浪费        : %.1f MB（★ 物理上不浪费：CAS 已去重）' % (waste/1048576))
print('\nTop 重复层（跨镜像共享，说明 CAS 生效）：')
for d, v in sorted(dup.items(), key=lambda kv: -kv[1]['size']*(len(kv[1]['refs'])-1))[:10]:
    print('%8.1f MB x%d  %s' % (v['size']/1048576, len(v['refs']), d[:24]))
PY

echo
echo "结论口径：物理 = A 的 blob 总量；活跃上界 = B 的「唯一体积」；差值大致是待 GC 的孤儿。"
