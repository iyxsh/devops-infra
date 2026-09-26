# 客户端接入手册（Client Setup）

> **状态：P0 已落地脚本，宿主侧需管理员执行一次**（2026-09-26）。
> 架构依据：`docs/CLIENT-AGNOSTIC-ARCHITECTURE.md`（判据 C1–C6）。

---

## §0 一句话

**任何一台装了 `git` + 浏览器 + 文本编辑器的机器，都是合法客户端。**
本文给出把一台「从未接触过本平台」的机器接入的**全部步骤**；全程不需要 python、不需要 `.secrets/`、不需要 WorkBuddy。

---

## §1 两个角色，别混淆

| 角色 | 是什么 | 允许做什么 | 本文对应 |
|---|---|---|---|
| **平台宿主** | 碰巧跑着平台的那台 Windows 机（WSL2 + docker） | 平台运维层：`wsl` / `docker` / `netsh`（宿主专属，合理） | §2 |
| **开发客户端** | 任意一台机器（含宿主自己） | 只允许 `git` + `HTTP`（+ 编辑器） | §3 |

**自检问句**：*「换一台从没接触过平台的机器、用同一套账号，这一步能完成吗？」*
不能 ⇒ 该操作被误放进了「平台运维层」。

---

## §2 宿主侧：让平台对局域网可达（**一次性，需管理员**）

### 为什么需要这一步

WSL2 是 `networkingMode=NAT`（Win11 Build 22000 **不支持** mirrored 模式），平台端口虽然绑在 `0.0.0.0`，但只有宿主自己的 `localhost` 能进（靠 `localhostForwarding`）。
⇒ **局域网里其它机器一律不可达。** 这是「多开发者」的**唯一阻断项**。

### §2.1 前置：固定宿主局域网 IP

转发规则里写的是**具体 IP**，DHCP 换租约后规则会失效。三选一：

| 方案 | 做法 | 评价 |
|---|---|---|
| **DHCP 保留**（推荐） | 路由器里按 MAC 绑定 IP | 零客户端改动，换网需重配 |
| 手动静态 IP | 网卡属性里写死 | 换网需改，易忘 |
| 有线网口 | 换用有线 | 最稳，但受硬件约束 |

查看当前 IP：

```powershell
Get-NetIPAddress -AddressFamily IPv4 |
  Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
  Select-Object IPAddress, InterfaceAlias
```

### §2.2 建立端口转发（幂等，可重复跑）

**以管理员身份**打开 PowerShell：

```powershell
cd <仓库>\devops-infra
powershell -ExecutionPolicy Bypass -File wsl2\portproxy-setup.ps1
```

脚本会：自动探测默认路由网卡的 IPv4 → 对 `8080 / 8929 / 5050 / 8091 / 5678` 各建一条规则 → 打印当前规则表。

**两个关键设计**（别改坏）：

1. **`connectaddress` 固定写 `127.0.0.1`**
   —— 借宿主自身的 `localhostForwarding` 再进 WSL，从而**避开会浮动的 WSL `eth0` IP**（每次重启都变，指向它必失效）。
2. **`listenaddress` 用宿主具体 IP，不用 `0.0.0.0`**
   —— 否则暴露到全部网卡（含虚拟网卡），是多余攻击面。

其它姿势：

```powershell
# 只读检查（不需要管理员；devops-start.cmd 会自动调用）
powershell -ExecutionPolicy Bypass -File wsl2\portproxy-setup.ps1 -Check

# 显式指定 IP（自动探测失败时）
powershell -ExecutionPolicy Bypass -File wsl2\portproxy-setup.ps1 -HostIp 192.168.10.7

# 清理
powershell -ExecutionPolicy Bypass -File wsl2\portproxy-setup.ps1 -Remove
```

### §2.3 操作前必查：陈旧自环规则（**历史踩坑**）

`0.0.0.0:PORT → 127.0.0.1:PORT`（同端口自环）这类**陈旧规则会静默占掉端口**，典型受害者是 **8929（GitLab SSH）**。

```powershell
netsh interface portproxy show all
# 发现自环就删：
netsh interface portproxy delete v4tov4 listenport=8929 listenaddress=0.0.0.0
```

`portproxy-setup.ps1` 会先按 `listenaddress+listenport` **删除同名旧规则再新增**，因此对自环也具备自愈能力；但**其它地址上的冲突规则它管不到**，仍需手工排查。

### §2.4 防火墙：只放行**私有网络**

```powershell
# 逐个端口放行（仅 Private profile）
foreach ($p in 8080, 8929, 5050, 8091, 5678) {
    New-NetFirewallRule -DisplayName "AIO DevOps $p" -Direction Inbound `
        -Protocol TCP -LocalPort $p -Action Allow -Profile Private -ErrorAction SilentlyContinue
}
```

**不要**用 `-Profile Any`（会同时暴露到公用网络）。

### §2.5 别忘了 `devops-start.cmd` 里的自检

启动脚本末尾会自动跑一次 `-Check`：规则齐 ⇒ 绿字 `[OK]`；缺 ⇒ 黄字提示补建命令。**它不会自动改系统配置**（改系统配置需管理员，不做隐式提权）。

---

## §3 客户端侧：接入（任意机器，一行）

### §3.1 先加 hosts

平台的 `external_url` 是 `http://gitlab.local:8080`（GitLab **自报**的名字，会出现在所有 clone / web / API 返回里）。
⇒ 客户端必须能把 `gitlab.local` 解析到**宿主 IP**。

| 客户端 OS | 做法 |
|---|---|
| **Linux / macOS** | `sh scripts/tools/client-setup.sh <宿主IP>` |
| **Windows**（管理员） | `powershell -ExecutionPolicy Bypass -File scripts\tools\client-setup.ps1 -PlatformIp <宿主IP>` |
| **手工** | hosts 里加一行：`<宿主IP>  gitlab.local n8n.local` |

两个脚本都会：写 hosts（幂等，**旧 IP 会先删再写**，避免「加了却解析到错地址」的静默故障）→ 配 git 凭据助手 → 逐端点连通性验证。

> **★ 为什么不用改 `external_url`？**
> 因为 `gitlab.local` 本来就是平台自报的名字。只要**客户端能解析它**、**宿主能转发端口**即可。
> 改 `external_url` 需要 `gitlab-ctl reconfigure`（停服数分钟）—— **本方案零 reconfigure。**

### §3.2 凭据：只带你**自己**那一枚

- 用户名 = 你的 GitLab 账号
- 密码 = **你自己的** Personal Access Token（scope `api` 或 `write_repository`）
- 宿主 `devops-infra/.secrets/` 里的凭据是**平台运维用**的，客户端**不要复制**（C3 判据）

### §3.3 验证

```bash
curl -I http://gitlab.local:8080          # 期望 302 → /users/sign_in
curl -s http://n8n.local:5678/healthz     # 期望 {"status":"ok"}
git clone http://gitlab.local:8080/iyxsh/devops-infra.git
```

---

## §4 黄金验收测试（这套架构的最终判据）

在一台**从未接触过本平台**的机器上（只装 `git` + `curl` + 浏览器）：

1. 一行接入：跑一次 `client-setup.{sh,ps1}`；
2. `git clone` 仓库；
3. 从最新 `develop` 切功能分支，改一处，`git push`；
4. 开合并请求（浏览器，或 `curl` 打 webhook）；
5. 一条 `curl` 读终态（MR 状态 / 流水线状态）。

**全程不许出现**：`python`、`.secrets/`、`release_promote.py`、WorkBuddy。

通过 ⇒ 判据 **C1（客户端等价）成立**。

---

## §5 故障排查

| 现象 | 原因 | 处置 |
|---|---|---|
| 客户端 `curl` 超时，宿主 `localhost` 正常 | portproxy 未建 / IP 变了 | 管理员重跑 `portproxy-setup.ps1` |
| 宿主 `localhost` 也连不上 | 平台没起 | 跑 `devops-start.cmd` |
| 解析到 `127.0.0.1`（客户端自己） | hosts 里残留旧行 | 客户端重跑 `client-setup.*`（会替换旧行） |
| `git clone` 提示 **401/403** | token 缺失或权限不足 | 用**自己**的 PAT；确认 scope 含 `write_repository` |
| clone 出来是旧代码 | 固定分支需走 MR | 见 `docs/OPS-GUIDE.md` 分支铁律 |
| 端口冲突 / SSH 8929 不通 | 陈旧自环 portproxy | §2.3 |
| 换 Wi-Fi 后全断 | DHCP 换 IP | §2.1 固定 IP 后重跑 §2.2 |

---

## §6 与其它文档的关系

| 文档 | 关系 |
|---|---|
| `docs/CLIENT-AGNOSTIC-ARCHITECTURE.md` | **总纲**：判据 C1–C6 与分阶段计划（P0–P4）；本文是其 **P0** 的可执行部分 |
| `docs/EXECUTION-OFFLOAD-DESIGN.md` | 总纲的 **P2 子集**（执行下沉），判据已被 C1–C6 取代 |
| `docs/WSL2-DEVOPS-REBUILD-PLAN.md` | 平台重建记录；§portproxy 一节是本文 §2 的前身 |
| `docs/OPS-GUIDE.md` | 日常运维（分支铁律 / 门禁 / 晋升闭环） |
