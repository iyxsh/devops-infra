#!/usr/bin/env sh
# ============================================================================
# client-setup.sh —— 把一台 **Linux / macOS** 客户端接入 AIO DevOps 平台
#
#   判据（docs/CLIENT-AGNOSTIC-ARCHITECTURE.md C1）：
#     任意具备 { git, HTTP, 文本编辑器 } 的机器都是合法客户端。
#     本脚本只做两件事，并且**不需要** python / .secrets / WorkBuddy：
#       ① 把平台主机名写进 /etc/hosts（指向平台所在机器的局域网 IP）
#       ② 配置 git 凭据助手（让 git 记住**你自己的** GitLab token）
#
# 用法：
#   sh client-setup.sh <平台IP> [主机名...]
#   例： sh client-setup.sh 192.168.10.7
#        sh client-setup.sh 192.168.10.7 gitlab.local n8n.local
#
# 之后： git clone http://gitlab.local:8080/iyxsh/devops-infra.git
#
# 说明：Windows 客户端请用 client-setup.ps1（写 hosts 需管理员）。
# ============================================================================
set -eu

PLATFORM_IP="${1:-}"
shift 2>/dev/null || true
NAMES="${*:-gitlab.local n8n.local}"

if [ -z "$PLATFORM_IP" ]; then
    echo "用法: sh client-setup.sh <平台IP> [主机名...]"
    echo "例:   sh client-setup.sh 192.168.10.7"
    exit 1
fi
case "$PLATFORM_IP" in
    *[!0-9.]*|"") echo "[FATAL] 平台 IP 不合法: $PLATFORM_IP"; exit 1 ;;
esac

echo "============================================================"
echo " AIO DevOps 平台 - 客户端接入"
echo " 平台 IP : $PLATFORM_IP"
echo " 主机名  : $NAMES"
echo "============================================================"

# ---------- ① /etc/hosts ----------
echo
echo "[1/3] 写入 /etc/hosts ..."
HOSTS=/etc/hosts
SUDO=""
if [ ! -w "$HOSTS" ]; then
    if command -v sudo >/dev/null 2>&1; then SUDO="sudo"; else
        echo "[FATAL] 无权写 $HOSTS 且未安装 sudo。请手动追加以下行："; echo "        $PLATFORM_IP $NAMES"; exit 1
    fi
fi
for n in $NAMES; do
    if grep -qE "^[^#]*[[:space:]]$n(\$|[[:space:]])" "$HOSTS" 2>/dev/null; then
        # 已存在：若指向别的 IP，先删掉旧行（避免「加了但解析到错地址」的静默故障）
        OLD=$(grep -E "^[^#]*[[:space:]]$n(\$|[[:space:]])" "$HOSTS" | awk '{print $1}' | head -1)
        if [ "$OLD" != "$PLATFORM_IP" ]; then
            echo "      替换 $n: $OLD -> $PLATFORM_IP"
            $SUDO sed -i.bak "/[[:space:]]$n\(\$\|[[:space:]]\)/d" "$HOSTS"
        else
            echo "      $n 已存在且正确 ($PLATFORM_IP)，跳过"
            continue
        fi
    fi
    echo "$PLATFORM_IP $n" | $SUDO tee -a "$HOSTS" >/dev/null
    echo "      + $PLATFORM_IP $n"
done

# ---------- ② git 凭据助手 ----------
echo
echo "[2/3] 配置 git 凭据助手（让 git 记住你自己的 token） ..."
git config --global credential.helper store 2>/dev/null || \
    git config --global credential.helper osxkeychain 2>/dev/null || \
    echo "      [WARN] 无法自动配置，请在首次 push 时手动输入用户名/令牌"
echo "      已设: $(git config --global credential.helper || echo '(未设)')"

# ---------- ③ 连通性验证 ----------
echo
echo "[3/3] 连通性验证 ..."
FAIL=0
for n in $NAMES; do
    for port in 8080 5678; do
        if command -v curl >/dev/null 2>&1; then
            code=$(curl -s -o /dev/null -m 6 -w '%{http_code}' "http://$n:$port" 2>/dev/null || echo 000)
            case "$code" in
                000) printf "      [FAIL] http://%s:%s -> 不可达\n" "$n" "$port"; FAIL=1 ;;
                *)   printf "      [ OK ] http://%s:%s -> HTTP %s\n" "$n" "$port" "$code" ;;
            esac
        fi
    done
done

echo
if [ "$FAIL" -eq 0 ]; then
    echo "[done] 接入完成。下一步："
    echo "  git clone http://gitlab.local:8080/iyxsh/devops-infra.git"
    echo "  用户名 = 你的 GitLab 账号；密码 = **你自己的** Personal Access Token"
else
    echo "[WARN] 有端点不可达。请依次确认："
    echo "  ① 平台已启动（宿主上运行 devops-start.cmd）"
    echo "  ② 宿主已建端口转发（管理员运行 wsl2/portproxy-setup.ps1）"
    echo "  ③ 宿主防火墙已放行（docs/CLIENT-SETUP.md §2）"
    exit 2
fi
