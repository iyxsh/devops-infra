#!/usr/bin/env bash
# 逐个加速器：index → amd64 manifest → 最大层 digest → 测 blob 下载速度（前 20MB）
for m in docker.1panel.live hub.rat.dev docker.m.daocloud.io docker.1ms.run docker.xuanyuan.me; do
  echo "=== $m ==="
  # 1. 取 index
  idx=$(curl -s --max-time 20 -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json' "https://$m/v2/gitlab/gitlab-ce/manifests/latest" 2>/dev/null)
  amd_digest=$(echo "$idx" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    ms = d.get('manifests', [])
    for x in ms:
        p = x.get('platform', {})
        if p.get('architecture') == 'amd64' and p.get('os') == 'linux':
            print(x['digest']); break
except Exception:
    pass
" 2>/dev/null)
  if [ -z "$amd_digest" ]; then echo "  index 解析失败"; continue; fi
  echo "  amd64 manifest: ${amd_digest:0:25}..."
  # 2. 取 amd64 manifest
  manifest=$(curl -s --max-time 20 -H 'Accept: application/vnd.docker.distribution.manifest.v2+json' "https://$m/v2/gitlab/gitlab-ce/manifests/$amd_digest" 2>/dev/null)
  layer_digest=$(echo "$manifest" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    layers = [l for l in d.get('layers', []) if l.get('size', 0) > 50000000]
    if layers:
        layers.sort(key=lambda l: -l['size'])
        print(layers[0]['digest'], layers[0]['size'])
except Exception:
    pass
" 2>/dev/null)
  if [ -z "$layer_digest" ]; then echo "  manifest 解析失败"; continue; fi
  ld=$(echo "$layer_digest" | awk '{print $1}'); sz=$(echo "$layer_digest" | awk '{print $2}')
  echo "  最大层: ${ld:0:25}... ($([math::] 2>/dev/null; echo $sz) bytes)"
  # 3. 测 blob 下载速度（前 20MB）
  curl -s -o /dev/null -w "  HTTP %{http_code} | 下载 %{size_download}B | 速度 %{speed_download}B/s | 用时 %{time_total}s\n" --max-time 30 -r 0-20971519 "https://$m/v2/gitlab/gitlab-ce/blobs/$ld" 2>&1
done
echo "=== DONE ==="
