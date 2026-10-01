#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
bridge_cli — GitLab × WorkBuddy 双向同步的「唯一驱动核心」。

设计原则
--------
- 本环境 WorkBuddy 不会把 Agent Mail 自动实例化成独立任务，也没有程序化建任务 API；
  gitlab MCP server 在定时自动化上下文也可能未加载。因此「唯一可信通道」是：
  **自动化用 Bash 调本 CLI 完成全部 GitLab I/O，WorkBuddy 只负责 AI 分析**。
- 入站纯靠「轮询」——这是**刻意选择**，不是权宜之计：WorkBuddy 是本机桌面应用，
  没有供外部调用的入站 API、其自动化是调度驱动不可被外部唤醒，因此「GitLab webhook →
  n8n → 唤醒 WorkBuddy」这条链在结构上走不通（2026-08 已实证）。轮询是唯一可靠入站。
  * 新项目：轮询 `GET /projects` 与注册表 diff；
  * 页面操作：轮询 `GET /projects/:id/events`（覆盖 Issue/MR/评论/Wiki/里程碑/push 全部）。
- 出站另有 **n8n 通道**（2026-09-12 起启用）：n8n（跑在 n8n VM，常驻）承接它唯一擅长的
  一类工作——**事件接入 / 确定性编排 / 通知 / 审批闸门**；WorkBuddy 用下面 `n8n_*` 三个 op
  **主动下令**。反向（n8n → WorkBuddy）仍走 GitLab：n8n 把结论写成带 `wb::n8n` 标签的工作项，
  由本 CLI 的轮询消费。分工与边界详见 `docs/N8N-INTEGRATION-PLAN.md`。
- 所有中文均经 UTF-8 文件传入（自动化 Write 一个 op.json 再 Bash 调本 CLI），
  不走 Windows 命令行参数，避免编码问题。

调用范式
--------
  python bridge_cli.py --json-file OP.json
  OP.json 形如 {"op":"sync"} 或 {"op":"issue_note","project":9,"iid":2,"body":"中文…"}

op 清单
------
  低层（透传 gitlab_mcp_server 的 REST 函数，返回单 JSON 行）：
    events / issue_get / mr_get / project_get / project_list /
    issue_create / issue_update / issue_note / mr_note /
    wiki_upsert / milestone_create / label_ensure / repo_tree / file_get / user_me
  高层（本 CLI 自带的编排能力）：
    sync        一次拿到「新项目 + 待处理事件队列 + 各项目事件水位」，供 AI 处理
    new_projects 仅返回尚未接入的 GitLab 项目（含 README/目录上下文）
    onboard     对新项目建脚手架（标签/里程碑/Wiki/任务卡）+ 写注册表
    respond     在 Issue/MR 上贴「带审计脚注 + provenance 标签」的 WorkBuddy 回应；
                provenance=auto(对话自动处理) | intake(页面手动→WB 处理)；
                classify=question|plan|action|bug|discussion（附打分诊类型标签）
    wb_issue_create  对话整理回写（Flow A）：创建带 wb::auto 标签的工作项，可选 issue_type
    selfcheck   连通性 + 注册表统计，用于快速诊断
    sweep       补扫：列出「open 且无任何 wb 标签」的 Issue（可选 MR）作为 intake 队列，
                兜住事件流漏掉的项（历史遗留 / 断档），是双向互通的最后一道网
    mark        静默处置：只打标签不评论。用于 noop（判定无需 WB 处理），页面留痕但不刷屏
    triage      分诊队列 / 收口（**人类工作项 → 模型处理的唯一入口**）：
                 无参数 → 列出 `triage::pending` 的 open Issue（跨项目，含正文与近期评论、
                          三重判据得出的 suggested_src；`automation::off` 项自动跳过）
                 {"project":P,"iid":N,"classify":C} → 收口：打 wb-type::C + triage::done
                          并在同一请求内撤 triage::pending（原子，防脏态）
    catalog     项目路由表：返回全部已接管项目的「归属线索」（key/路径/领域说明/别名/
                本地仓库路径/GitLab topics+description），供 AI 判定某工作项该归哪个项目
    reroute     跨项目重新分派：把提错项目的工作项按官方 API 迁移到匹配项目，
                并在源/目标双向留痕（源项目系统 note + 目标项目回写说明）。
                仅用于 provenance=intake 且归属唯一确定的场景；歧义/未知一律不迁移
   n8n 通道（WorkBuddy → n8n 主动下令；见 docs/N8N-INTEGRATION-PLAN.md）：
    n8n_list    列 n8n 工作流与激活态（确认部署是否生效）
    n8n_status  查 n8n 最近执行，可按 workflow_id / status 过滤（盯 CI 监控/晨报是否正常）
    n8n_trigger 触发 n8n 的 webhook 工作流（无需 API key）。典型：把高风险动作送进
                wf-08 审批闸门 —— {"op":"n8n_trigger","path":"wb-approval",
                "payload":{"action":"vm-stop","target":"gitlab-ce","reason":"..."}}

 P2 propose 档动作面（2026-10-01，执行身份 svc-triage，docs/UNIFIED-PROJECT-AGENT-DESIGN.md §12）：
    retry_job   C1 瞬态失败单 job 重试（仅 failed 态；次数纪律 ≤2 由调用方模型遵守）
    set_mwps    C2 竞态补挂 auto-merge（PUT /merge 端点；autofix MR 一律拒绝；head_pipeline
                缺失时拒绝——先走流水线自愈）
    open_fix_mr C5 机械性修复开臂：fix/autofix-* 分支 + 提交 + MR（wb::autofix 标签+审计块；
                不自触发合并链——wf-02 MR-open 事件以 requireApproval=true 单路触发 wf-15
                人工放行；单项目单日上限 5，STATE 计数）
  防回环：sync 对 source_branch=fix/autofix-* 的 MR 事件不入队。

项目归属（project scope）标签体系（wb-scope::*，解决「提错项目」）：
    wb-scope::mismatch   归属另一个项目 -> 已自动迁移
    wb-scope::ambiguous  同时匹配多个项目 -> 不猜，回写询问等人确认
    wb-scope::unknown    无法判定归属 -> 不猜，回写询问
  归属正确时不打 scope 标签。判定依据 = catalog 的领域说明 + 别名 + 内容语义匹配。

Provenance（来源）标签体系（CE Free 无独立 bot 账号，用标签区分，对齐 GitLab triage-ops 最佳实践）：
    wb::managed  项目级：已被桥接接管
    wb::auto     工作项级：WorkBuddy 对话自动整理创建/回写（蓝）
    wb::intake   工作项级：页面手动创建、交由 WorkBuddy 处理（橙）
    wb::n8n      工作项级：由 **n8n**（事件网关/健康巡检/晨报/审批闸门）自动创建（紫）
    sync 对带 wb::auto 的目标自动跳过（防回放自己建的），手动项首次接管后打 wb::intake。

分诊（triage）类型标签体系（wb-type::*，对齐 GitLab Duo 分诊 flow：先判定意图再处置）：
    wb-type::question   提问/咨询        -> WB 像对话一样回答
    wb-type::plan       计划/需求/规划   -> 拆解子任务/里程碑/label
    wb-type::action     动作请求         -> 安全约束内真正执行（git 提交/推送等）
    wb-type::bug        故障/bug/异常    -> 根因分析 + 修复建议
    wb-type::discussion 讨论/评审        -> 结构化观点
    wb-type::noop       判定无需处理     -> 静默（只打标签、不评论）
  关键：分类由 AI **语义判定**（不是关键词硬匹配）；标签只是把判定结果落到页面可见；
  打上 wb-type::* 的项同样被 sync 视为「已分诊」而跳过其创建/更新事件（防重复）。
  工具：
    registry_patch  安全合并写回 registry.json（项目配置）；运行时元数据（_last_run）
                    与 last_event_id 游标自动转存 registry.state.json（gitignore）
  存储分层：
    registry.json        稳定配置（项目↔任务映射、归属线索）——**入库**，跨机复用
    registry.state.json  运行时状态（事件游标 / 每轮审计）——**gitignore**，本机态
"""
import os
import sys
import json
import re
import base64
import urllib.parse
from datetime import datetime, timezone, timedelta

HERE = os.path.dirname(os.path.abspath(__file__))
SECRETS = os.path.join(HERE, "..", ".secrets", "gitlab_pat.txt")
REGISTRY = os.path.join(HERE, "registry.json")
# ★ 运行时状态（事件游标 / 每轮审计）与「稳定配置」分离：
#   registry.json        = 项目↔任务映射 + 归属线索（**入库**，跨机复用）
#   registry.state.json  = last_event_id 游标 + _last_run 审计（**gitignore**，本机运行时态）
# 二者分离后 registry.json 不再因每轮 sync 而变动，仓库保持干净（治「反复出现未提交改动」）。
STATE = os.path.join(HERE, "registry.state.json")

# WorkBuddy 自动回写时统一携带的审计脚注（防回环判据：note 正文含此串即视为自己写的）
WB_FOOTNOTE = "— 由 WorkBuddy 自动处理（对该项目说『继续 {key} 的处理』可延续）"
WB_TASK_PREFIX = "🤖 WorkBuddy 任务"

# ---- Provenance（来源）标签体系：在 GitLab 页面一眼区分「谁创建的 / 谁在处理」 ----
# 本环境 GitLab CE Free 无 Service Account / Project Access Token（Premium+ 才有），
# 无法用独立 bot 账号区分作者；故采用 GitLab 官方 triage-ops 最佳实践——用标签标记 provenance。
#   wb::managed  项目级：本项目已被 WorkBuddy 桥接接管（onboard 时打在任务卡/脚手架）
#   wb::auto     工作项级：由 WorkBuddy 对话自动整理创建/回写（Flow A）
#   wb::intake   工作项级：由页面手动创建、交由 WorkBuddy 处理（Flow B）
WB_LABEL_MANAGED = "wb::managed"
WB_LABEL_AUTO = "wb::auto"
WB_LABEL_INTAKE = "wb::intake"
WB_LABEL_AUTO_COLOR = "#1F75CB"    # 蓝
WB_LABEL_INTAKE_COLOR = "#FC6D26"  # 橙
WB_LABEL_AUTO_DESC = "🔵 WorkBuddy 对话自动处理（对话整理回写）"
WB_LABEL_INTAKE_DESC = "🟠 页面手动创建 · 已交 WorkBuddy 处理"

# provenance 脚注（写入描述/评论，便于页面肉眼区分 + 防回环判据之一）
WB_PROV_AUTO = "🔵 **provenance: auto** — 本工作项由 WorkBuddy 对话自动整理创建并回写。"
WB_PROV_INTAKE = ("🟠 **provenance: intake** — 本工作项由页面手动创建，WorkBuddy 已接收并处理。"
                  "对该项目说「继续 {key} 的处理」可延续。")

# ---- 分诊（triage）类型标签：页面一眼看出 WB 把该工作项判成了什么、如何处置 ----
# 对齐 GitLab 官方 triage-ops / Duo 分诊最佳实践：用**作用域标签**记录分类，
# 而不是靠关键词硬匹配；分类由 AI 语义判定，标签只是落地可见的结果。
#   wb-type::question   提问/咨询（像对话）        -> WB 像聊天一样详细回答
#   wb-type::plan       计划/需求/规划            -> 拆解为子任务/里程碑/label
#   wb-type::action     动作请求（提交/推送/部署） -> 安全约束内**真正执行**
#   wb-type::bug        故障/bug/异常             -> 根因分析 + 修复建议 + 严重度
#   wb-type::discussion 讨论/评审/方案对比        -> 给结构化观点
#   wb-type::noop       经判定无需 WB 处理         -> **静默**（只打标签、不评论），避免噪音
WB_TYPE_PREFIX = "wb-type::"
WB_TYPES = {
    "question":   ("#7057FF", "WB 分诊：提问/咨询 —— 已回答"),
    "plan":       ("#0E8A16", "WB 分诊：计划/需求 —— 已拆解"),
    "action":     ("#D93F0B", "WB 分诊：动作请求（提交/推送/部署等）—— 已执行"),
    "bug":        ("#B60205", "WB 分诊：故障/bug —— 已分析"),
    "discussion": ("#5319E7", "WB 分诊：讨论/评审 —— 已参与"),
    "noop":       ("#BFBFBF", "WB 分诊：判定无需处理（静默标记，不评论）"),
}

# ---- 项目归属（project scope）标签：解决「内容被提交到错误的项目」 ----
# 分诊只看「内容类别」不够——手动提交的工作项很可能**不属于当前项目**（提错位置、
# 或同时匹配多个项目）。对齐 GitLab 官方 triage 手册：不属于本项目域时应
# 「move 到对应 tracker」；**无法判定或存在多个候选时不要猜，而是询问相关方**。
#   wb-scope::mismatch   内容明确属于**另一个**项目 -> 已自动迁移（reroute）
#   wb-scope::ambiguous  同时匹配**多个**项目        -> 不猜，回写询问并标注，等人确认
#   wb-scope::unknown    无法判定归属项目            -> 不猜，回写询问并标注
# 归属正确（属于当前项目）时不打任何 scope 标签，保持页面干净。
WB_SCOPE_PREFIX = "wb-scope::"
WB_SCOPES = {
    "mismatch":  ("#8B1A1A", "WB 归属：内容不属于本项目，已自动迁移到匹配项目"),
    "ambiguous": ("#C97D0C", "WB 归属：同时匹配多个项目，已回写询问（未自动迁移）"),
    "unknown":   ("#8A8A8A", "WB 归属：无法判定归属项目，已回写询问"),
}


# ---- 来源分层（provenance）标签：回答「这条工作项是谁创造的」 ----
# ★ 2026-09-25 更正：本文件早先的论断「GitLab CE Free 没有 Service Account ⇒ 无法用
#   独立 bot 账号区分作者，只能靠标签」**已被实测推翻** —— 极狐 JH 19.3.1 的
#   `POST /service_accounts` 返回 201，本平台现有 7 个 `svc-*` 服务身份
#   （见 docs/ROLE-IDENTITY-DESIGN.md §5）。因此来源判据从「只能靠标签」升级为
#   **三重判据**（可靠性降序）：
#     ① 正文内机读块 `<!-- wb-provenance: {...} -->` —— 最强，随内容复制/迁移/重排存活；
#     ② `src::*` 标签 —— 人工可读、可在看板/筛选器上直接分辨；
#     ③ 作者名（`svc-*` 前缀）—— **仅作辅助，不可单独依赖**：管理员会共用 root、
#        cnb/atomgit 两端不认识角色身份、GitLab 会产出合成身份 `Administrator`。
#   为什么 ① ② 都要：provenance 的价值在于**下游机器可判定**（NHI provenance-labeling
#   的判据），而不只是给人看。
#
#   src::human   人类在页面手动创建（需求/提问/故障/讨论）—— **需要模型判定内容**
#   src::bot     平台机器人创建（n8n 各工作流：告警单 / 审批单 / 晨报 / 存储巡检）
#   src::agent   AI 模型侧创建（WorkBuddy 对话整理回写）
#
# 分诊状态层：人类工作项先分诊，再决定要不要进开发自动化
#   triage::pending      待模型判定内容与处置
#   triage::needs-model  规则判不了，明确排队等模型（**模型处理的队列凭据**）
#   triage::done         已判定（结论由 wb-type::* 表达）
#
# 逃生口（对齐 GitLab 官方 triage-ops 的 `automation:devops-mapping-disable`）：
#   automation::off      人类声明「这条不要自动化处理」，一切自动打标/路由须跳过
WB_SRC_PREFIX = "src::"
WB_SRCS = {
    "human": ("#5319E7", "来源：人类在页面手动创建 —— 需模型判定内容"),
    "bot":   ("#8A8A8A", "来源：平台机器人（n8n 工作流）创建"),
    "agent": ("#1F75CB", "来源：AI 模型侧（WorkBuddy）创建"),
}
WB_TRIAGE_PREFIX = "triage::"
WB_TRIAGES = {
    "pending":     ("#FBCA04", "分诊：待模型判定"),
    "needs-model": ("#B60205", "分诊：需模型判定（规则判不了）"),
    "done":        ("#0E8A16", "分诊：已判定"),
}
WB_AUTOMATION_OFF = "automation::off"
WB_AUTOMATION_OFF_COLOR = "#BFBFBF"
WB_AUTOMATION_OFF_DESC = "逃生口：本工作项不参与任何自动化处理（人类声明）"
# 机读 provenance 块（比标签更强的判据）
PROV_BLOCK_FMT = '<!-- wb-provenance: {{"src": "{src}", "via": "{via}"}} -->'
PROV_BLOCK_RE = re.compile(r"<!--\s*wb-provenance:\s*\{.*?\}\s*-->", re.S)

# 规范层 → 既有别名的映射（**不废别名**：既有脚本/看板/历史工单都还在用）
#   src::agent ← wb::auto   （对话自动创建/回写）
#   src::human ← wb::intake （页面手动创建 → 交 WB 处理）
#   src::bot   ← wb::n8n    （n8n 工作流创建）
# 记录旧别名的，仅本模块持有；新的判据一律先看 src::*，回退再看 wb::*。
SRC_LABEL_BY_LEGACY = {
    WB_LABEL_AUTO: "agent",
    WB_LABEL_INTAKE: "human",
    "wb::n8n": "bot",
}


def label_meta_for(label):
    """给出标签的 (color, description)（未知标签返回 None）。"""
    if label.startswith(WB_SRC_PREFIX):
        return WB_SRCS.get(label[len(WB_SRC_PREFIX):])
    if label.startswith(WB_TRIAGE_PREFIX):
        return WB_TRIAGES.get(label[len(WB_TRIAGE_PREFIX):])
    if label.startswith(WB_TYPE_PREFIX):
        return WB_TYPES.get(label[len(WB_TYPE_PREFIX):])
    if label.startswith(WB_SCOPE_PREFIX):
        return WB_SCOPES.get(label[len(WB_SCOPE_PREFIX):])
    if label == WB_AUTOMATION_OFF:
        return (WB_AUTOMATION_OFF_COLOR, WB_AUTOMATION_OFF_DESC)
    return None


def detect_src(labels, author):
    """三重判据判来源（供宿主侧与 n8n 侧共用同一口径）。

    1) src::* 标签（规范层）—— 最直接；
    2) 旧别名（wb::auto / wb::intake / wb::n8n）—— 兼容层；
    3) 作者名 `svc-*` —— 辅助，仅在 1) 2) 都缺时使用。
    无任何线索 ⇒ 视为 human（页面手建是默认入口，且 human 是「需要模型看一眼」的那一类）。
    """
    for l in labels or []:
        if isinstance(l, str) and l.startswith(WB_SRC_PREFIX):
            v = l[len(WB_SRC_PREFIX):]
            if v in WB_SRCS:
                return v, "label:" + l
    for l in labels or []:
        if isinstance(l, str) and l in SRC_LABEL_BY_LEGACY:
            return SRC_LABEL_BY_LEGACY[l], "legacy-label:" + l
    if (author or "").startswith("svc-"):
        return "bot", "author:" + str(author)
    return "human", "default"


def _scope_choices():
    return ", ".join(WB_SCOPE_PREFIX + k for k in WB_SCOPES)


# --------------------------------------------------------------------------
# 加载 gitlab_mcp_server 模块（复用其 gl_api 与 t_* REST 实现，单一事实源）
# --------------------------------------------------------------------------
def endpoint(name, default):
    """端点解析：环境变量 > `.secrets/devops.env` > 内置默认。

    ★ 与 n8n 侧 `deploy.py` 的占位符解析**同一优先级**，避免两处口径不一致。
    ★ 为什么不能回退成不带端口的 `http://gitlab.local`（2026-09-25 实测的静默失败）：
      宿主 80 端口无监听，而本机沙箱/系统代理（`HTTP_PROXY`）会把该请求接走并返回
      **502 + 一段 HTML** —— 于是 `_gl` 只看到 `ok=False`、业务代码把它当成「没有数据」，
      表现是「队列永远为空」这种极难排查的症状。端点必须带端口。
    """
    v = os.environ.get(name)
    if not v:
        p = os.path.join(HERE, "..", ".secrets", "devops.env")
        if os.path.exists(p):
            with open(p, encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if "=" in line and not line.startswith("#"):
                        k, val = line.split("=", 1)
                        if k.strip() == name:
                            v = val.strip()
                            break
    return v or default


def load_server():
    import importlib.util
    spec = importlib.util.spec_from_file_location(
        "gms", os.path.join(HERE, "gitlab_mcp_server.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    if not mod.TOKEN and os.path.exists(SECRETS):
        with open(SECRETS, encoding="utf-8") as f:
            mod.TOKEN = f.read().strip()
    # ★ 端点必须带端口 —— 原因见 endpoint() 的注释（不带端口会 502 静默失败）
    url = endpoint("GITLAB_HOST", "gitlab.local:8080")
    mod.GITLAB_URL = url if url.startswith("http") else "http://" + url
    return mod


def q(s):
    """URL-encode a GitLab project id / path segment."""
    return urllib.parse.quote(str(s), safe="")


def now_iso():
    return datetime.now(timezone(timedelta(hours=8))).strftime("%Y-%m-%dT%H:%M:%S+08:00")


# --------------------------------------------------------------------------
# 注册表读写
# --------------------------------------------------------------------------
def read_registry():
    if os.path.exists(REGISTRY):
        with open(REGISTRY, encoding="utf-8") as f:
            return json.load(f)
    return {"projects": {}}


def write_registry(reg):
    with open(REGISTRY, "w", encoding="utf-8") as f:
        json.dump(reg, f, ensure_ascii=False, indent=2)


# ---- 运行时状态文件（registry.state.json，gitignore） --------------------------
# 结构：{"cursors": {"<project_key>": <event_id>}, "_last_run": {...}}
def read_state():
    if os.path.exists(STATE):
        try:
            with open(STATE, encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            return {"cursors": {}}
    return {"cursors": {}}


def write_state(st):
    with open(STATE, "w", encoding="utf-8") as f:
        json.dump(st, f, ensure_ascii=False, indent=2)


def get_cursor(key, legacy=None):
    """取事件游标：优先状态文件；缺失则回退旧 registry 字段（向后兼容迁移）。"""
    st = read_state()
    cur = st.get("cursors", {}).get(key)
    if cur is not None:
        return cur
    return legacy


def set_cursor(key, n):
    st = read_state()
    st.setdefault("cursors", {})[key] = n
    write_state(st)


# 这些顶层键按「运行时元数据」处理：写入状态文件而非 registry（避免每轮 churn 仓库）
META_KEYS = {"_last_run", "_meta", "_note"}


def op_registry_patch(spec):
    """安全合并写回 registry.json。

    规则：
    - 键为 "projects" 且值为 dict：递归合并到各项目子项；
    - 键属于 META_KEYS（_last_run/_meta/_note）：按顶层元数据 update/覆盖；
    - 其余一律视为「项目键」，合并进 projects[键]（含尚未登记的新项目，自动创建子项）。
    这样既支持 `{"patch":{"wb-loop-test":{"last_event_id":N}}}`（已登记项目）与
    `{"patch":{"全新项目":{"gitlab_project_id":16,...}}}`（新项目），也支持
    `{"patch":{"_last_run":{...}}}`。
    """
    patch = spec.get("patch", {})
    reg = read_registry()
    projects = reg.setdefault("projects", {})
    st = read_state()
    cursors = st.setdefault("cursors", {})
    state_dirty = False

    def _apply_project(pk, pv):
        """写项目子项；★ last_event_id 属运行时游标 → 转存状态文件，不落 registry。"""
        nonlocal state_dirty
        if isinstance(pv, dict) and "last_event_id" in pv:
            cursors[pk] = pv["last_event_id"]
            state_dirty = True
            pv = {kk: vv for kk, vv in pv.items() if kk != "last_event_id"}
            if not pv:
                return
        if isinstance(pv, dict) and isinstance(projects.get(pk), dict):
            projects[pk].update(pv)
        else:
            projects[pk] = pv

    for k, v in patch.items():
        if k == "projects" and isinstance(v, dict):
            for pk, pv in v.items():
                _apply_project(pk, pv)
        elif k in META_KEYS:
            # 运行时元数据（_last_run 等）→ 状态文件，保持 registry 稳定
            if isinstance(v, dict) and isinstance(st.get(k), dict):
                st[k].update(v)
            else:
                st[k] = v
            state_dirty = True
        else:
            _apply_project(k, v)
    write_registry(reg)
    if state_dirty:
        write_state(st)
    return {"ok": True, "projects": list(projects.keys())}


def project_key_by_id(pid):
    reg = read_registry()
    for k, v in reg.get("projects", {}).items():
        if v.get("gitlab_project_id") == pid:
            return k
    return None


# --------------------------------------------------------------------------
# 低层取数辅助（直接走 server.gl_api，避免双重 JSON 编解码）
# --------------------------------------------------------------------------
def _gl(G, method, path, params=None, body=None):
    return G.gl_api(method, path, params=params, body=body)


def _decode_file(G, pid, fn):
    r = _gl(G, "GET", f"projects/{q(pid)}/repository/files/{q(fn)}?ref=HEAD")
    if not r["ok"] or not r["data"]:
        return None
    c = r["data"].get("content")
    if r["data"].get("encoding") == "base64" and c:
        try:
            c = base64.b64decode(c).decode("utf-8", "replace")
        except Exception:
            c = None
    return c


def _recent_notes(G, pid, iid, limit=15, per_note=400):
    """取 Issue 的人类评论历史（讨论上下文），截断+限条，避免上下文膨胀。

    手动提交的工作项常带一串往来提问/答复（等价于聊天对话历史）——AI 必须能看到
    这些上下文才能正确分诊/回答。跳过系统 note 与 WorkBuddy 自己的回写（防自问自答）。
    """
    r = _gl(G, "GET", f"projects/{q(pid)}/issues/{iid}/notes",
             {"sort": "asc", "per_page": 100})
    if not r["ok"] or not r["data"]:
        return []
    out = []
    for n in r["data"]:
        if n.get("system"):
            continue
        body = n.get("body") or ""
        if WB_FOOTNOTE.split("（")[0] in body:
            continue
        out.append({"author": (n.get("author") or {}).get("username"),
                    "body": _trunc(body, per_note)})
    return out[-limit:]


# --------------------------------------------------------------------------
# provenance 标签辅助
# --------------------------------------------------------------------------


def _ensure_wb_label(G, pid, label, color, desc):
    """best-effort 在项目上创建 provenance 标签（已存在 409 忽略）。"""
    _gl(G, "POST", f"projects/{q(pid)}/labels",
        body={"name": label, "color": color, "description": desc})


def _add_label(G, pid, iid, target, label):
    """无破坏地把 provenance 标签追加到 Issue/MR（用 add_labels，不覆盖现有标签）。"""
    path = (f"projects/{q(pid)}/issues/{iid}" if target == "issue"
            else f"projects/{q(pid)}/merge_requests/{iid}")
    cur = _gl(G, "GET", path)
    if not cur["ok"] or not cur["data"]:
        return
    if label in (cur["data"].get("labels") or []):
        return
    _gl(G, "PUT", path, body={"add_labels": label})


def _ensure_label_from_meta(G, pid, label):
    """按常量表确保标签存在（未知标签忽略）。"""
    meta = label_meta_for(label)
    if meta:
        _ensure_wb_label(G, pid, label, meta[0], meta[1])


def _apply_labels(G, pid, iid, target, add=(), remove=()):
    """一次请求内完成「加标签 + 撤标签」—— 分诊收口必须是**原子**的。

    为什么原子：`triage::pending` 是「尚未判定」的唯一凭据（同 P3 的审批幂等闸）。
    若先加 `triage::done` 再撤 `pending`，两次写之间若被中断/重放，会留下
    「既 pending 又 done」的脏态，导致重复分诊。GitLab 的 add_labels/remove_labels
    在同一 PUT 内语义上是一次变更，故合并提交。
    """
    for l in list(add):
        _ensure_label_from_meta(G, pid, l)
    path = (f"projects/{q(pid)}/issues/{iid}" if target == "issue"
            else f"projects/{q(pid)}/merge_requests/{iid}")
    cur = _gl(G, "GET", path)
    if not cur["ok"] or not cur["data"]:
        return {"ok": False, "error": "target not found"}
    have = cur["data"].get("labels") or []
    add_now = [l for l in add if l not in have]
    rem_now = [l for l in remove if l in have]
    if not add_now and not rem_now:
        return {"ok": True, "noop": True, "labels": have}
    body = {}
    if add_now:
        body["add_labels"] = ",".join(add_now)
    if rem_now:
        body["remove_labels"] = ",".join(rem_now)
    r = _gl(G, "PUT", path, body=body)
    return {"ok": r["ok"], "added": add_now, "removed": rem_now,
            "status": r.get("status"), "error": r.get("error")}


# --------------------------------------------------------------------------
# 高层：检测新项目
# --------------------------------------------------------------------------
def _detect_new_projects(G):
    reg = read_registry()
    known = {v.get("gitlab_project_id") for v in reg.get("projects", {}).values()
             if v.get("gitlab_project_id")}
    found, page = [], 1
    while True:
        r = _gl(G, "GET", "projects", {"per_page": 100, "page": page})
        if not r["ok"] or not r["data"]:
            break
        for p in r["data"]:
            # 跳过待删除 / 正在删除的项目（GitLab 删除后会重命名为
            # *-deletion_scheduled-N 并短暂可见，不应被当作新项目接管）
            if p.get("marked_for_deletion"):
                continue
            if "deletion_scheduled" in (p.get("path_with_namespace") or ""):
                continue
            if p.get("id") in known:
                continue
            found.append(p)
        if len(r["data"]) < 100:
            break
        page += 1
    return found


def _prefetch_project_context(G, pid):
    tree = None
    r = _gl(G, "GET", f"projects/{q(pid)}/repository/tree", {"per_page": 50})
    if r["ok"]:
        tree = [f.get("path") for f in r["data"]]
    readme = None
    for fn in ("README.md", "readme.md", "README.rst", "README"):
        readme = _decode_file(G, pid, fn)
        if readme:
            break
    return {"tree": tree, "readme": readme}


# --------------------------------------------------------------------------
# 高层：事件抓取与归一化
# --------------------------------------------------------------------------
def _current_max_event_id(G, pid):
    r = _gl(G, "GET", f"projects/{q(pid)}/events", {"per_page": 1, "sort": "desc"})
    if r["ok"] and r["data"]:
        return r["data"][0].get("id", 0)
    return 0


def _fetch_events(G, pid, after_id, limit=25):
    out, page = [], 1
    while len(out) < limit:
        r = _gl(G, "GET", f"projects/{q(pid)}/events",
                {"per_page": 100, "page": page, "sort": "asc"})
        if not r["ok"] or not r["data"]:
            break
        for e in r["data"]:
            if e.get("id", 0) > after_id:
                out.append(e)
                if len(out) >= limit:
                    break
        if len(r["data"]) < 100:
            break
        page += 1
    return out


def _build_event_item(G, key, pid, e, v):
    """把一条 GitLab event 归一化为待办项；返回 None 表示跳过（防回环/默认忽略）。"""
    note = e.get("note")
    # 1) WorkBuddy 自己写的评论 -> 跳过（防回环）
    if note and WB_FOOTNOTE.split("（")[0] in (note.get("body") or ""):
        return None

    tt = e.get("target_type")
    an = e.get("action_name")

    # 2) 评论（note）
    if note:
        noteable = note.get("noteable_type")
        iid = note.get("noteable_iid")
        ctx = {"note_body": note.get("body"), "noteable_type": noteable}
        parent_labels = []
        if noteable == "Issue":
            ir = _gl(G, "GET", f"projects/{q(pid)}/issues/{iid}")
            if ir["ok"] and ir["data"]:
                ctx["parent_title"] = ir["data"].get("title")
                ctx["parent_state"] = ir["data"].get("state")
                ctx["parent_desc"] = ir["data"].get("description")
                parent_labels = ir["data"].get("labels") or []
                if (ir["data"].get("title") or "").startswith(WB_TASK_PREFIX):
                    return None  # 我们自己任务卡上的评论
        elif noteable == "MergeRequest":
            mr = _gl(G, "GET", f"projects/{q(pid)}/merge_requests/{iid}")
            if mr["ok"] and mr["data"]:
                ctx["parent_title"] = mr["data"].get("title")
                ctx["parent_state"] = mr["data"].get("state")
                ctx["parent_desc"] = mr["data"].get("description")
                parent_labels = mr["data"].get("labels") or []
        # 来源判定：依据父工作项的 provenance 标签（评论本身不可打标签）
        if WB_LABEL_AUTO in parent_labels:
            ctx["provenance"] = "auto"
        else:
            ctx["provenance"] = "intake"
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "note", "action": an, "target_iid": iid,
                "context": ctx, "created_at": e.get("created_at")}

    # 3) Issue / WorkItem
    if tt in ("Issue", "WorkItem"):
        if (e.get("target_title") or "").startswith(WB_TASK_PREFIX):
            return None  # 自己的任务卡
        ir = _gl(G, "GET", f"projects/{q(pid)}/issues/{e['target_iid']}")
        ctx = {}
        if ir["ok"] and ir["data"]:
            ctx = {"title": ir["data"].get("title"), "state": ir["data"].get("state"),
                   "description": ir["data"].get("description"),
                   "labels": ir["data"].get("labels")}
        labels = ctx.get("labels") or []
        # 来源判定（provenance）：
        #  - 已带 wb::auto  -> WB 对话创建的，跳过（防回放自己建的工作项）
        #  - 已带 wb::intake -> 已被 WB 接管的手动项，跳过（防复处理其系统事件）
        #  - 否则 -> 页面手动创建，交由 WB 处理（intake）
        if WB_LABEL_AUTO in labels:
            return None
        if WB_LABEL_INTAKE in labels:
            return None
        ctx["provenance"] = "intake"
        # 附带讨论历史（手动项常带往来提问，AI 需要上下文才能正确分诊）
        ctx["notes"] = _recent_notes(G, pid, e["target_iid"])
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "issue", "action": an, "target_iid": e["target_iid"],
                "context": ctx, "created_at": e.get("created_at")}

    # 4) Merge Request
    if tt == "MergeRequest":
        mr = _gl(G, "GET", f"projects/{q(pid)}/merge_requests/{e['target_iid']}")
        ctx = {}
        if mr["ok"] and mr["data"]:
            ctx = {"title": mr["data"].get("title"), "state": mr["data"].get("state"),
                   "description": mr["data"].get("description"),
                   "source_branch": mr["data"].get("source_branch"),
                   "labels": mr["data"].get("labels")}
        labels = ctx.get("labels") or []
        if WB_LABEL_AUTO in labels:
            return None
        if WB_LABEL_INTAKE in labels:
            return None
        # ★ 防回环闸①（P2 propose，2026-10-01）：autofix 分支的 MR 事件不入队——
        #   任务对自己开臂产物（fix/autofix-*）的 open/merge 事件若再入队，代理会
        #   对自己的 MR 做分诊/回应，形成自讨论回环。wf-02 侧另有单路触发闸（push 跳过）。
        if str(ctx.get("source_branch") or "").startswith(AUTOFIX_BRANCH_PREFIX):
            return None
        ctx["provenance"] = "intake"
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "merge_request", "action": an, "target_iid": e["target_iid"],
                "context": ctx, "created_at": e.get("created_at")}

    # 5) Wiki
    if tt == "WikiPage":
        if v.get("sync_wiki") is False:
            return None
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "wiki", "action": an, "target_title": e.get("target_title"),
                "context": {"title": e.get("target_title")},
                "created_at": e.get("created_at")}

    # 6) Milestone
    if tt == "Milestone":
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "milestone", "action": an, "target_title": e.get("target_title"),
                "context": {"title": e.get("target_title")},
                "created_at": e.get("created_at")}

    # 7) push（默认忽略，除非项目显式 sync_push=true）
    if an == "pushed":
        if not v.get("sync_push"):
            return None
        return {"project_key": key, "project_id": pid, "event_id": e["id"],
                "kind": "push", "action": an,
                "context": {"push_data": e.get("push_data")},
                "created_at": e.get("created_at")}

    return None  # 其它类型（如快照、release 旧事件）默认忽略


# --------------------------------------------------------------------------
# 高层 op 实现
# --------------------------------------------------------------------------
def _is_active(v):
    """项目是否纳入桥接管——**全 CLI 唯一口径**。

    只要登记了 gitlab_project_id 且未显式 disabled 即视为接管中。早期手工登记项
    可能缺 bridge_status，缺失按 active 处理。此前 sync 用 `!= disabled` 而
    selfcheck 用 `== active`，两处口径不一致会让诊断结论与执行结果矛盾。
    """
    return bool(v.get("gitlab_project_id")) and v.get("bridge_status") != "disabled"


def op_sync(spec):
    G = load_server()
    dry = bool(spec.get("dry_run"))
    reg = read_registry()
    projects = reg.get("projects", {})
    active = {k: v for k, v in projects.items() if _is_active(v)}
    # 规范化：把缺失 bridge_status 的登记项回写为 active，消除历史脏数据
    norm = {k: {"bridge_status": "active"} for k, v in active.items()
            if not v.get("bridge_status")}
    if norm and not dry:
        op_registry_patch({"patch": norm})

    new_projects, events, frontier, seeded = [], [], {}, []

    # A. 新项目检测（含 README / 目录上下文预取）
    try:
        for p in _detect_new_projects(G):
            key = p["path_with_namespace"].split("/")[-1]
            ctx = _prefetch_project_context(G, p["id"])
            new_projects.append({
                "id": p["id"], "path": p["path_with_namespace"],
                "web_url": p.get("web_url"), "name": p.get("name"),
                "description": p.get("description"),
                "tree": ctx["tree"], "readme": ctx["readme"],
                "suggested_key": key,
            })
    except Exception as ex:
        new_projects = {"_error": str(ex)[:400]}

    # B. 各活跃项目的事件队列
    for key, v in active.items():
        pid = v.get("gitlab_project_id")
        lei = get_cursor(key, v.get("last_event_id"))   # 游标来自状态文件（回退兼容旧 registry 字段）
        try:
            if lei is None:
                # 首次接入：把水位设为当前最大事件 id，避免回放历史
                mx = _current_max_event_id(G, pid)
                if not dry:
                    set_cursor(key, mx)
                seeded.append(key)
                frontier[key] = mx
                continue
            batch = _fetch_events(G, pid, lei, limit=25)
            batch_max = batch[-1]["id"] if batch else None
            for e in batch:
                item = _build_event_item(G, key, pid, e, v)
                if item:
                    events.append(item)
            # 游标始终推进到本批看到的最大事件 id（被跳过的项也永久越过，避免重复拉取/死循环）
            if batch_max is not None:
                if not dry:
                    set_cursor(key, batch_max)
                frontier[key] = batch_max
        except Exception as ex:
            frontier[key] = {"_error": str(ex)[:400]}

    return {
        "ok": True,
        "new_projects": new_projects if isinstance(new_projects, list) else new_projects,
        "events": events,
        "frontier": frontier,
        "seeded": seeded,
        "generated_at": now_iso(),
    }


def op_new_projects(spec):
    G = load_server()
    try:
        out = []
        for p in _detect_new_projects(G):
            key = p["path_with_namespace"].split("/")[-1]
            ctx = _prefetch_project_context(G, p["id"])
            out.append({"id": p["id"], "path": p["path_with_namespace"],
                        "web_url": p.get("web_url"), "name": p.get("name"),
                        "description": p.get("description"),
                        "tree": ctx["tree"], "readme": ctx["readme"],
                        "suggested_key": key})
        return {"ok": True, "new_projects": out}
    except Exception as ex:
        return {"ok": False, "error": str(ex)[:400]}


def op_onboard(spec):
    """对新项目建脚手架（标签/里程碑/Wiki/任务卡）+ 写注册表。AI 随后用 respond/wiki_upsert 补中文计划。"""
    G = load_server()
    pid = spec["project"]
    # 取项目元信息
    pr = _gl(G, "GET", f"projects/{q(pid)}")
    if not pr["ok"] or not pr["data"]:
        return {"ok": False, "error": "project_get failed: " + str(pr.get("data"))[:200]}
    p = pr["data"]
    path = p.get("path_with_namespace")
    key = spec.get("key") or path.split("/")[-1]
    web_url = p.get("web_url")

    # 标签
    _gl(G, "POST", f"projects/{q(pid)}/labels",
        body={"name": "wb::managed", "color": "#428BCA",
              "description": "由 WorkBuddy 桥接自动处理/接管"})
    # provenance 标签：页面一眼区分「对话自动处理(wb::auto)」vs「页面手动→WB 处理(wb::intake)」
    _gl(G, "POST", f"projects/{q(pid)}/labels",
        body={"name": WB_LABEL_AUTO, "color": WB_LABEL_AUTO_COLOR,
              "description": WB_LABEL_AUTO_DESC})
    _gl(G, "POST", f"projects/{q(pid)}/labels",
        body={"name": WB_LABEL_INTAKE, "color": WB_LABEL_INTAKE_COLOR,
              "description": WB_LABEL_INTAKE_DESC})
    # 分诊类型标签（wb-type::*）：页面可见 AI 的意图判定与处置
    for _t, (_color, _desc) in WB_TYPES.items():
        _gl(G, "POST", f"projects/{q(pid)}/labels",
            body={"name": WB_TYPE_PREFIX + _t, "color": _color,
                  "description": _desc})
    # 项目归属标签（wb-scope::*）：页面可见「提错项目」的处置（迁移/歧义/未知）
    for _s, (_color, _desc) in WB_SCOPES.items():
        _gl(G, "POST", f"projects/{q(pid)}/labels",
            body={"name": WB_SCOPE_PREFIX + _s, "color": _color,
                  "description": _desc})

    # 里程碑
    _gl(G, "POST", f"projects/{q(pid)}/milestones",
        body={"title": "桥接启用 v1",
              "description": "GitLab × WorkBuddy 双向同步已启用"})

    # Wiki 设计页（占位，待 AI 写计划）
    wiki_title = "GitLab × WorkBuddy 桥接设计"
    _gl(G, "PUT", f"projects/{q(pid)}/wikis/{q(wiki_title)}",
        body={"title": wiki_title,
              "content": "（待 WorkBuddy 接管后写入：设计 / 计划 / 结果 三栏）"})

    # 任务卡 Issue
    issue = _gl(G, "POST", f"projects/{q(pid)}/issues",
                body={"title": f"{WB_TASK_PREFIX}：{key}",
                      "description": _task_issue_body(key),
                      "labels": "wb::managed"})
    iid = issue["data"].get("iid") if issue["ok"] and issue.get("data") else None

    # 写注册表（稳定配置）+ 状态文件（事件游标水位，避免入职即回放历史）
    lei = _current_max_event_id(G, pid)
    patch = {key: {
        "gitlab_project_id": pid,
        "path_with_namespace": path,
        "web_url": web_url,
        "workbuddy_task_key": key,
        "managed_label": "wb::managed",
        "bridge_status": "active",
        "wiki": wiki_title,
        "main_issue_iid": iid,
        "auto_scaffolded_at": now_iso(),
    }}
    op_registry_patch({"patch": patch})
    set_cursor(key, lei)

    return {"ok": True, "key": key, "issue_iid": iid, "wiki": wiki_title,
            "last_event_id": lei}


def _task_issue_body(key):
    return (
        "## 🤖 WorkBuddy 已接管本项目\n\n"
        "本 Issue 是 GitLab × WorkBuddy 桥接的**任务面**：WorkBuddy 会读取本项目内容、"
        "自动分析 GitLab 上的操作（Issue / 评论 / MR / Wiki / 里程碑），并把结果写回此处。\n\n"
        "### 接管清单\n"
        "- [ ] 读取 README 与仓库结构\n"
        "- [ ] 生成《项目接管与执行计划》\n"
        "- [ ] 持续监听页面操作并自动回应\n\n"
        f"> 想与本项目「对话」：在 WorkBuddy 任意任务中输入 **继续 {key} 的处理** 即可聚焦。"
    )


def op_respond(spec):
    """在 Issue/MR 上贴「带审计脚注 + provenance 标签」的 WorkBuddy 回应。
    provenance: "auto"（对话自动处理，Flow A）| "intake"（页面手动→WB 处理，Flow B），默认 "auto"。
    本函数会确保对应 provenance 标签存在并打在目标工作项上，便于页面一眼区分来源。
    """
    G = load_server()
    pid = spec["project"]
    iid = spec["iid"]
    target = spec.get("target", "issue")
    body = spec.get("body", "")
    key = spec.get("key") or project_key_by_id(pid)
    provenance = spec.get("provenance", "auto")
    if provenance == "intake":
        label, color, desc = WB_LABEL_INTAKE, WB_LABEL_INTAKE_COLOR, WB_LABEL_INTAKE_DESC
        prov_footer = WB_PROV_INTAKE.format(key=key) if key else WB_PROV_INTAKE.split("（")[0]
    else:
        label, color, desc = WB_LABEL_AUTO, WB_LABEL_AUTO_COLOR, WB_LABEL_AUTO_DESC
        prov_footer = WB_PROV_AUTO
    # 确保 provenance 标签存在并打在目标工作项上（页面一眼区分来源）
    # ★ 同时打规范层 `src::*`：新旧判据并存
    #   旧（兼容）：wb::auto=对话自动 / wb::intake=页面手动
    #   新（规范）：src::agent=模型侧  / src::human =人类手建
    src = "human" if provenance == "intake" else "agent"
    for l in (label, WB_SRC_PREFIX + src):
        meta = label_meta_for(l) or (color, desc)
        _ensure_wb_label(G, pid, l, meta[0], meta[1])
        _add_label(G, pid, iid, target, l)
    # 分诊类型标签（可选）：classify = question|plan|action|bug|discussion
    # —— 对齐 GitLab triage-ops，用作用域标签把 AI 的意图判定可见化。
    # ★ 判定即收口：同一请求内加 `triage::done` 并撤 `triage::pending`（原子，见 _apply_labels）。
    classify = spec.get("classify")
    if classify in WB_TYPES:
        tlabel = WB_TYPE_PREFIX + classify
        _apply_labels(G, pid, iid, target,
                      add=[tlabel, WB_TRIAGE_PREFIX + "done"],
                      remove=[WB_TRIAGE_PREFIX + "pending"])
    # 项目归属标签（可选）：scope = mismatch|ambiguous|unknown
    # —— 歧义/未知时由 AI 回写询问并标注，页面可见「为什么没自动处理」
    scope = spec.get("scope")
    if scope in WB_SCOPES:
        slabel = WB_SCOPE_PREFIX + scope
        scolor, sdesc = WB_SCOPES[scope]
        _ensure_wb_label(G, pid, slabel, scolor, sdesc)
        _add_label(G, pid, iid, target, slabel)
    footnote = WB_FOOTNOTE.format(key=key) if key else WB_FOOTNOTE.split("（")[0]
    full = (body + "\n\n" + prov_footer + "\n\n" + footnote) if body else (prov_footer + "\n\n" + footnote)
    if target == "mr":
        r = _gl(G, "POST", f"projects/{q(pid)}/merge_requests/{iid}/notes",
                body={"body": full})
    else:
        r = _gl(G, "POST", f"projects/{q(pid)}/issues/{iid}/notes",
                body={"body": full})
    return r


def op_wb_issue_create(spec):
    """Flow A（对话自动处理）回写：由 WorkBuddy 对话整理后创建的工作项。
    自动打 wb::auto 标签 + 描述脚注，并可选透传 issue_type（incident/task/test_case）。
    sync 检测到目标已带 wb::auto 会自动跳过，不会重复处理（防回环）。"""
    G = load_server()
    pid = spec["project"]
    title = spec["title"]
    desc = spec.get("description", "")
    itype = spec.get("issue_type")  # issue / incident / task / test_case
    labels = [WB_LABEL_AUTO, WB_SRC_PREFIX + "agent", WB_TRIAGE_PREFIX + "done"]
    extra = spec.get("labels")
    if extra:
        for l in str(extra).replace(",", " ").split():
            l = l.strip()
            if l and l not in labels:
                labels.append(l)
    prov_block = PROV_BLOCK_FMT.format(src="agent", via="workbuddy-dialog")
    full_desc = (desc + "\n\n" + WB_PROV_AUTO) if desc else WB_PROV_AUTO
    full_desc += "\n\n" + prov_block
    body = {"title": title, "description": full_desc, "labels": ",".join(labels)}
    if itype:
        body["issue_type"] = itype
    for l in labels:
        _ensure_label_from_meta(G, pid, l)
    r = _gl(G, "POST", f"projects/{q(pid)}/issues", body=body)
    return r


def op_mark(spec):
    """静默处置：只给 Issue/MR 追加标签，**不写任何评论**。
    用于「经判定无需 WB 处理（noop）」的场景——既不污染讨论，又能在页面上留下
    处置痕迹（wb-type::noop），并让 sync 后续跳过其创建/更新事件（防重复分诊）。
    参数：project, iid, target(issue|mr), labels(list 或 逗号/空格分隔串)。
    """
    G = load_server()
    pid = spec["project"]
    iid = spec["iid"]
    target = spec.get("target", "issue")
    labels = spec.get("labels") or []
    if isinstance(labels, str):
        labels = [l.strip() for l in labels.replace(",", " ").split() if l.strip()]
    # 确保所有分层标签在项目上存在（颜色/描述取自常量表：src:: / triage:: / wb-type:: / wb-scope::
    # 以及逃生口 automation::off）
    for l in labels:
        _ensure_label_from_meta(G, pid, l)
    for l in labels:
        _add_label(G, pid, iid, target, l)
    return {"ok": True, "applied": labels}


def op_triage(spec):
    """分诊队列 / 分诊收口 —— 「人类工作项 → 模型处理」的唯一入口。

    为什么需要这一层：n8n 侧（`wf-14`）只能做**确定性**部分（判来源、打标、排队），
    而「这条内容到底是要提问 / 要计划 / 要动手 / 是故障」属于**语义判定** —— 那是模型的
    事，且模型不在 n8n 里（n8n 无 shell、Code 节点拿不到凭据、平台离线）。
    于是约定「**标签即队列**」：n8n 打 `triage::pending`，模型侧用本 op 取队列 → 判定 →
    收口（撤 pending，打 `wb-type::*` + `triage::done`）。

    两种用法
    --------
    ① 取队列
       {"op":"triage"}                      跨全部已接管项目
       {"op":"triage","project":9}          限定项目
       → 返回 `triage::pending` 的 open Issue（含正文摘要 + 近期评论 + 三重判据给出的
         `suggested_src`），已带 `automation::off` 的项被跳过（**逃生口优先于队列**）

    ② 收口
       {"op":"triage","project":9,"iid":12,"classify":"plan"}
       → 打 wb-type::plan + triage::done，撤 triage::pending（**同一请求内原子完成**）；
         `provenance` 默认 intake ⇒ 同时打 src::human + wb::intake。
         需要写评论的场景请改用 `respond`（它自带 classify 与同样的收口）。
    """
    G = load_server()
    pid_filter = spec.get("project")
    iid = spec.get("iid")
    classify = spec.get("classify")

    # ---- ② 收口模式 -----------------------------------------------------
    if iid and classify:
        if classify not in WB_TYPES:
            return {"ok": False, "error": f"unknown classify: {classify}",
                    "valid": sorted(WB_TYPES)}
        if not pid_filter:
            return {"ok": False, "error": "收口模式需要 project"}
        provenance = spec.get("provenance", "intake")
        src = "human" if provenance == "intake" else "agent"
        legacy = WB_LABEL_INTAKE if provenance == "intake" else WB_LABEL_AUTO
        add = [WB_TYPE_PREFIX + classify, WB_TRIAGE_PREFIX + "done",
               WB_SRC_PREFIX + src, legacy]
        r = _apply_labels(G, pid_filter, iid, spec.get("target", "issue"),
                          add=add, remove=[WB_TRIAGE_PREFIX + "pending"])
        return {"ok": bool(r.get("ok")), "action": "triage-closed",
                "iid": iid, "classify": classify, "detail": r}

    # ---- ① 队列模式 -----------------------------------------------------
    pending = WB_TRIAGE_PREFIX + "pending"
    items = []
    for key, v in (read_registry().get("projects") or {}).items():
        if not _is_active(v):
            continue
        pid = v.get("gitlab_project_id")
        if pid_filter and str(pid) != str(pid_filter):
            continue
        page = 1
        while True:
            r = _gl(G, "GET", f"projects/{q(pid)}/issues",
                    {"state": "opened", "labels": pending, "per_page": 100, "page": page})
            if not r["ok"] or not r["data"]:
                break
            for it in r["data"]:
                labels = it.get("labels") or []
                if WB_AUTOMATION_OFF in labels:
                    continue                      # ★ 逃生口优先：人不让动就不动
                if (it.get("title") or "").startswith(WB_TASK_PREFIX):
                    continue                      # 任务卡不是待办工作项
                author = (it.get("author") or {}).get("username")
                src, basis = detect_src(labels, author)
                items.append({
                    "project_key": key, "project_id": pid, "kind": "issue",
                    "iid": it.get("iid"), "title": it.get("title"),
                    "labels": labels, "author": author,
                    "suggested_src": src, "src_basis": basis,
                    "description": it.get("description"),
                    "notes": _recent_notes(G, pid, it.get("iid")),
                })
            if len(r["data"]) < 100:
                break
            page += 1
    return {"ok": True, "queue": pending, "count": len(items), "items": items,
            "generated_at": now_iso()}


def op_sweep(spec):
    """补扫（防漏事件）：列出活跃项目中 **open 且无任何 wb:: / wb-type:: 标签** 的
    Issue（可选含 MR），作为 intake 队列返回。

    价值：sync 靠 Events API 游标增量检测，理论上会漏掉两类项——
      ① 接入桥接**之前**就已存在的历史 open issue（游标 seed 时被跳过）；
      ② 事件断档 / 游标异常推进造成的遗漏。
    sweep 用「状态快照 + 标签缺省」这一**与事件流正交**的判据兜底，确保
    「页面上任何需要 WB 处理的工作项都能被及时发现」，是双向互通的最后一道网。
    参数：include_mr(默认 false)。
    """
    G = load_server()
    reg = read_registry()
    projects = reg.get("projects", {})
    include_mr = bool(spec.get("include_mr"))
    items = []
    for key, v in projects.items():
        if not _is_active(v):
            continue
        pid = v.get("gitlab_project_id")
        # ① open Issue 中无任何 wb 标签的
        page = 1
        while True:
            r = _gl(G, "GET", f"projects/{q(pid)}/issues",
                    {"state": "opened", "per_page": 100, "page": page})
            if not r["ok"] or not r["data"]:
                break
            for it in r["data"]:
                labels = it.get("labels") or []
                if any(l.startswith("wb::") or l.startswith(WB_TYPE_PREFIX)
                       for l in labels):
                    continue
                if (it.get("title") or "").startswith(WB_TASK_PREFIX):
                    continue
                items.append({
                    "project_key": key, "project_id": pid, "kind": "issue",
                    "action": "swept", "target_iid": it.get("iid"),
                    "context": {"title": it.get("title"), "state": it.get("state"),
                                "description": it.get("description"),
                                "labels": labels, "provenance": "intake",
                                "notes": _recent_notes(G, pid, it.get("iid")),
                                "source": "sweep"},
                })
            if len(r["data"]) < 100:
                break
            page += 1
        # ② 可选：open MR 中无任何 wb 标签的
        if include_mr:
            page = 1
            while True:
                r = _gl(G, "GET", f"projects/{q(pid)}/merge_requests",
                        {"state": "opened", "per_page": 100, "page": page})
                if not r["ok"] or not r["data"]:
                    break
                for mr in r["data"]:
                    labels = mr.get("labels") or []
                    if any(l.startswith("wb::") or l.startswith(WB_TYPE_PREFIX)
                           for l in labels):
                        continue
                    items.append({
                        "project_key": key, "project_id": pid,
                        "kind": "merge_request", "action": "swept",
                        "target_iid": mr.get("iid"),
                        "context": {"title": mr.get("title"),
                                    "state": mr.get("state"),
                                    "description": mr.get("description"),
                                    "labels": labels, "provenance": "intake",
                                    "source": "sweep"},
                    })
                if len(r["data"]) < 100:
                    break
                page += 1
    return {"ok": True, "items": items, "count": len(items),
            "generated_at": now_iso()}


def op_catalog(spec):
    """项目路由表：给 AI 判定「某工作项该归哪个项目」提供归属线索。

    返回每个已接管项目的归属特征：key / 路径 / 领域说明(about) / 别名(aliases) /
    本地仓库路径(local_repo) / GitLab topics+description。AI 用它与工作项内容做
    语义匹配，从而发现「提错项目」并决定迁移目标（或判定歧义）。
    参数：live(默认 true) 是否顺带取 GitLab 上实时的 topics/description。
    """
    G = load_server()
    reg = read_registry()
    projects = reg.get("projects", {})
    live = spec.get("live", True)
    out = []
    for key, v in projects.items():
        if not _is_active(v):
            continue
        pid = v.get("gitlab_project_id")
        item = {
            "project_key": key,
            "project_id": pid,
            "path": v.get("path_with_namespace"),
            "web_url": v.get("web_url"),
            "about": (v.get("about") or v.get("notes") or v.get("note") or ""),
            "aliases": v.get("aliases") or [],
            "local_repo": v.get("local_repo"),
            "topics": v.get("topics") or [],
        }
        if live:
            pr = _gl(G, "GET", f"projects/{q(pid)}")
            if pr["ok"] and pr["data"]:
                d = pr["data"]
                item["gitlab_desc"] = d.get("description") or ""
                if d.get("topics"):
                    item["topics"] = d.get("topics")
                if not item["about"]:
                    item["about"] = d.get("description") or ""
        out.append(item)
    return {"ok": True, "catalog": out, "count": len(out),
            "generated_at": now_iso()}


def op_reroute(spec):
    """把「提错项目」的工作项迁移到匹配项目（官方跨项目迁移 + 双向留痕）。

    参数：
      project     源项目 id（当前所在，错的）
      iid         源 issue iid
      to_project  目标项目 id（正确的）
      reason      迁移理由（中文，写入双方说明，供审计）
      key         源项目 key（可选；缺省自动反查）
    行为序列（顺序很重要）：
      0) 在源/目标双方确保 wb 标签存在（同名标签才会随迁移跟随）；
      1) **先**给源 issue 打 wb::intake + wb-scope::mismatch 并留说明（带审计脚注）——
         这样迁移在源侧产生的「关闭 / 评论」事件会被防回环判据跳过，不会被打回重处理；
      2) 调官方 move API（源自动关闭 + 系统 note，目标复制并分配新 iid，不删除）；
      3) 在目标新 issue 上回写中文说明（含来源反链）并打 wb::intake + wb-scope::mismatch。
    返回 {ok, from, to:{iid,web_url}, labels}。

    安全：仅当 AI 已判定归属**唯一确定**时才应调用；存在多个候选或无法判定时，
    应改用 respond 询问并打 wb-scope::ambiguous / ::unknown，**不要迁移**。
    """
    G = load_server()
    pid = spec["project"]
    iid = spec["iid"]
    to_pid = int(spec["to_project"])
    reason = spec.get("reason", "")
    key = spec.get("key") or project_key_by_id(pid)
    to_key = project_key_by_id(to_pid) or str(to_pid)
    pr = _gl(G, "GET", f"projects/{q(to_pid)}")
    to_url = (pr.get("data") or {}).get("web_url") if pr["ok"] else None
    scope_label = WB_SCOPE_PREFIX + "mismatch"
    scope_color, scope_desc = WB_SCOPES["mismatch"]

    # 0) 双方确保 wb 标签存在（跨项目迁移时同名标签才会跟随）
    for p in (pid, to_pid):
        _ensure_wb_label(G, p, WB_LABEL_INTAKE, WB_LABEL_INTAKE_COLOR, WB_LABEL_INTAKE_DESC)
        _ensure_wb_label(G, p, scope_label, scope_color, scope_desc)

    # 1) 源 issue：先打标签（标签会随迁移复制到目标，且让源侧关闭事件被防回环跳过）
    _add_label(G, pid, iid, "issue", WB_LABEL_INTAKE)
    _add_label(G, pid, iid, "issue", scope_label)

    # 2) 官方迁移（源自动关闭 + 系统 note，目标复制并分配新 iid，不删除）
    mv = _gl(G, "POST", f"projects/{q(pid)}/issues/{iid}/move",
             body={"to_project_id": to_pid})
    if not mv["ok"] or not mv["data"]:
        return {"ok": False, "stage": "move", "from": pid, "to": to_pid,
                "error": str(mv.get("data"))[:400]}
    ni = mv["data"]
    new_iid = ni.get("iid")

    # 3) **迁移后**再回源侧留言：GitLab 迁移会连同评论一起复制，
    #    若在迁移前留言，目标项目里会出现一条「已迁移到本项目」的困惑说明。
    #    关闭后的 issue 仍可评论，故此处写说明既留痕、又不会被复制。
    src_note = (
        "🔀 **项目归属判定：内容不属于本项目** → 已迁移到 "
        f"**{to_key}**（{to_url or ('project %s' % to_pid)}）。\n\n"
        f"判定理由：{reason}\n\n"
        "_迁移采用 GitLab 官方跨项目迁移：在目标项目复制、本处关闭，双方保留系统痕迹。_\n\n"
        + WB_FOOTNOTE.format(key=key)
    )
    _gl(G, "POST", f"projects/{q(pid)}/issues/{iid}/notes", body={"body": src_note})

    # 4) 目标新 issue：打标签 + 回写中文说明（含来源反链）
    if new_iid is not None:
        _add_label(G, to_pid, new_iid, "issue", WB_LABEL_INTAKE)
        _add_label(G, to_pid, new_iid, "issue", scope_label)
        dst_note = (
            f"🔀 **该工作项由 {key}#{iid} 迁移而来**（原提交在 **{key}** 项目，"
            "经 WorkBuddy 分诊判定归属本项目）。\n\n"
            f"判定理由：{reason}\n\n"
            + WB_PROV_INTAKE.format(key=to_key) + "\n\n"
            + WB_FOOTNOTE.format(key=to_key)
        )
        _gl(G, "POST", f"projects/{q(to_pid)}/issues/{new_iid}/notes",
            body={"body": dst_note})

    return {"ok": True,
            "from": {"project_id": pid, "iid": iid, "key": key},
            "to": {"project_id": to_pid, "iid": new_iid, "key": to_key,
                   "web_url": ni.get("web_url") or to_url},
            "labels": ni.get("labels")}


# --------------------------------------------------------------------------
# n8n 集成（2026-09-12 起）：WorkBuddy 侧「主动下令」通道
# --------------------------------------------------------------------------
# 分工（详见 docs/N8N-INTEGRATION-PLAN.md）：
#   n8n（guest, 常驻） = 事件接入 + 确定性编排 + 通知/审批闸门
#   WorkBuddy（宿主）  = 语义分诊 + 代码执行
#   GitLab            = system of record + 双向消息总线
# n8n → WorkBuddy 靠写 GitLab（带 wb::n8n 标签）投递；WorkBuddy → n8n 用下面三个 op。
#
# 寻址（2026-10-01 世代修正）：生产 n8n = 192.168.10.10:5678（FreeBSD 全量主宿主，
#  直达可达）；备机 n8n = localhost:5678（WSL2，常关）。旧注释的 127.0.0.1:5679 端口转发
#  与 192.168.77.11（VirtualBox NAT-only）均已随世代退役。
N8N_BASE = os.environ.get("N8N_BASE", "http://192.168.10.10:5678")
N8N_KEY_FILE = os.path.join(HERE, "..", ".secrets", "n8n_api_key.txt")


def _n8n_key():
    """读 n8n public API key（.secrets，不入库）。缺失时返回空串（触发接口用不到）。"""
    try:
        with open(N8N_KEY_FILE, encoding="utf-8") as f:
            return f.read().strip()
    except OSError:
        return ""


def _n8n(method, path, body=None, key=None, timeout=20):
    """极简 n8n HTTP 客户端（标准库，避免为桥接引入依赖）。"""
    import urllib.request
    import urllib.error
    url = N8N_BASE + path
    data = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Content-Type", "application/json; charset=utf-8")
    req.add_header("Accept", "application/json")
    if key:
        req.add_header("X-N8N-API-KEY", key)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8", "replace")
            try:
                return {"ok": True, "status": resp.status, "data": json.loads(raw) if raw else {}}
            except ValueError:
                return {"ok": True, "status": resp.status, "data": raw}
    except urllib.error.HTTPError as e:
        return {"ok": False, "status": e.code,
                "error": e.read().decode("utf-8", "replace")[:300]}
    except Exception as e:  # 连接失败 / 超时
        return {"ok": False, "status": 0, "error": str(e)}


def op_n8n_list(spec):
    """列 n8n 工作流（id / name / active）。用于确认部署状态。"""
    r = _n8n("GET", "/api/v1/workflows?limit=250", key=_n8n_key())
    if not r.get("ok"):
        return r
    ws = (r.get("data") or {}).get("data", [])
    return {
        "ok": True,
        "base": N8N_BASE,
        "count": len(ws),
        "active": [w.get("name") for w in ws if w.get("active")],
        "workflows": [{"id": w.get("id"), "name": w.get("name"),
                       "active": bool(w.get("active"))} for w in ws],
    }


def op_n8n_status(spec):
    """查 n8n 最近执行（可按 workflow_id / status 过滤）。

    spec: {"op":"n8n_status", "limit":20, "workflow_id":"...", "status":"failed"}
    """
    limit = int(spec.get("limit", 20))
    q = "?limit=%d" % limit
    if spec.get("workflow_id"):
        q += "&workflowId=" + urllib.parse.quote(str(spec["workflow_id"]))
    if spec.get("status"):
        q += "&status=" + urllib.parse.quote(str(spec["status"]))
    r = _n8n("GET", "/api/v1/executions" + q, key=_n8n_key())
    if not r.get("ok"):
        return r
    exs = (r.get("data") or {}).get("data", [])
    return {
        "ok": True,
        "count": len(exs),
        "executions": [{"id": e.get("id"), "workflowId": e.get("workflowId"),
                        "status": e.get("status"), "startedAt": e.get("startedAt"),
                        "stoppedAt": e.get("stoppedAt")} for e in exs],
    }


def op_n8n_trigger(spec):
    """触发 n8n 的 webhook 工作流（**无需 API key**，走生产端点 /webhook/<path>）。

    spec: {"op":"n8n_trigger", "path":"wb-approval",
           "payload":{"action":"vm-stop","target":"gitlab-ce","reason":"..."}}
    典型用途：把高风险动作送进 wf-08 审批闸门；或调用任一自定义编排工作流。
    """
    path = (spec.get("path") or "").strip()
    if not path:
        return {"ok": False, "error": "缺少 path（n8n webhook 路径，如 wb-approval）"}
    payload = spec.get("payload") or {}
    r = _n8n("POST", "/webhook/" + path.lstrip("/"), body=payload,
             timeout=int(spec.get("timeout", 30)))
    if not r.get("ok"):
        return {"ok": False, "path": path, "status": r.get("status"), "error": r.get("error")}
    return {"ok": True, "path": path, "status": r.get("status"),
            "response": r.get("data")}


def op_selfcheck(spec):
    G = load_server()
    me = _gl(G, "GET", "user")
    reg = read_registry()
    projects = reg.get("projects", {})
    active = [k for k, v in projects.items() if _is_active(v)]
    out = {
        "ok": me["ok"],
        "bot_user": (me.get("data") or {}).get("username"),
        "registered_projects": len(projects),
        "active_projects": len(active),
        "gitlab_url": G.GITLAB_URL,
    }
    # n8n 侧一并自检（n8n 是平台的一部分，桥接诊断理应覆盖它）
    n8n = _n8n("GET", "/api/v1/workflows?limit=250", key=_n8n_key())
    if n8n.get("ok"):
        ws = (n8n.get("data") or {}).get("data", [])
        out["n8n"] = {"ok": True, "base": N8N_BASE, "workflows": len(ws),
                      "active": [w.get("name") for w in ws if w.get("active")]}
    else:
        out["n8n"] = {"ok": False, "base": N8N_BASE, "error": n8n.get("error")}
    return out


# --------------------------------------------------------------------------
# P2 propose 档动作面（2026-10-01，§12.3-4 设计落地）
#   retry_job   C1 瞬态失败单 job 重试（≤2 由调用方模型约束）
#   set_mwps    C2 竞态补挂 auto-merge（仅非 autofix MR）
#   open_fix_mr C5 机械性修复开臂：分支+提交+MR（人工放行闸门）
# 执行身份 = svc-triage（最小权限；root PAT 仅用于读与 MR 创建标记）。
# 防回环三闸：sync 按分支前缀过滤（_build_event_item）+ wb::autofix 标签/审计块
#   + 单项目单日开臂上限（STATE 计数）。
# --------------------------------------------------------------------------
AUTOFIX_BRANCH_PREFIX = "fix/autofix-"
PROPOSE_DAILY_CAP = 5
ROLE_IDENTITIES = os.path.join(HERE, "..", ".secrets", "role-identities.env")
WEBHOOK_SECRET_FILE = os.path.join(HERE, "..", ".secrets", "webhook_secret.txt")
WB_LABEL_AUTOFIX = "wb::autofix"
WB_LABEL_AUTOFIX_COLOR = "#006B75"
WB_LABEL_AUTOFIX_DESC = "🤖 WorkBuddy propose 档自动开臂（人工放行闸门，禁自动合并）"


def _svc_token(name="SVC_TRIAGE_TOKEN"):
    """读 svc-* 服务账号 PAT（.secrets/role-identities.env，gitignore）。缺失返回 None。"""
    try:
        with open(ROLE_IDENTITIES, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if line.startswith(name + "="):
                    return line.split("=", 1)[1].strip().strip('"').strip("'")
    except OSError:
        pass
    return None


def _gl_tok(G, method, path, token, params=None, body=None, timeout=25):
    """以指定 token 调 GitLab API（svc-* 动作身份专用），返回 {"ok","data","error"} 同形。"""
    import urllib.request
    import urllib.error
    url = G.GITLAB_URL + "/api/v4/" + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    data = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("PRIVATE-TOKEN", token)
    req.add_header("Content-Type", "application/json; charset=utf-8")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8", "replace")
            return {"ok": True, "status": resp.status,
                    "data": json.loads(raw) if raw.strip() else None}
    except urllib.error.HTTPError as e:
        try:
            detail = json.loads(e.read().decode("utf-8", "replace"))
        except Exception:
            detail = None
        return {"ok": False, "status": e.code, "data": detail, "error": "HTTP %s" % e.code}
    except Exception as e:  # 连接失败 / 超时
        return {"ok": False, "status": 0, "data": None, "error": str(e)}


def _propose_daily_count(pid, bump=False):
    """单项目单日开臂计数（STATE 运行时态，跨日自动过期）。bump=True 时 +1 并返回新值。"""
    st = read_state()
    daily = st.get("propose_daily") or {}
    today = datetime.now().strftime("%Y-%m-%d")
    if daily.get("date") != today:  # 跨日过期
        daily = {"date": today, "counts": {}}
    counts = daily.get("counts") or {}
    cur = int(counts.get(str(pid), 0))
    if bump:
        cur += 1
        counts[str(pid)] = cur
        st["propose_daily"] = {"date": today, "counts": counts}
        write_state(st)
    return cur


def op_retry_job(spec):
    """C1 瞬态失败的单 job 重试（propose 档，执行身份 svc-triage）。

    护栏：job 必须处于 failed 状态；重试次数纪律（≤2、先读 trace 排除 C5 指纹）
    由调用方模型遵守（AUTOMATION_DEPTH=propose 的 prompt 硬约束）。
    参数：{"op":"retry_job", "project":3, "job_id":3706, "dry"?}
    """
    G = load_server()
    pid, jid = spec["project"], spec["job_id"]
    tok = _svc_token()
    if not tok:
        return {"ok": False, "error": "svc-triage PAT 缺失（.secrets/role-identities.env: SVC_TRIAGE_TOKEN）"}
    j = _gl_tok(G, "GET", "projects/%s/jobs/%s" % (q(pid), q(jid)), tok)
    if not j["ok"]:
        return {"ok": False, "error": "job 查询失败: %s" % j.get("error"), "detail": j.get("data")}
    job = j["data"] or {}
    info = {"job_id": job.get("id"), "name": job.get("name"), "status": job.get("status"),
            "stage": job.get("stage"), "pipeline": (job.get("pipeline") or {}).get("id"),
            "web_url": job.get("web_url")}
    if job.get("status") != "failed":
        return {"ok": False, "error": "job 非 failed 状态（%s）——retry 仅限 C1 瞬态失败" % job.get("status"),
                "job": info}
    if spec.get("dry"):
        return {"ok": True, "dry": True, "would": "POST /jobs/:id/retry", "job": info}
    r = _gl_tok(G, "POST", "projects/%s/jobs/%s/retry" % (q(pid), q(jid)), tok)
    if not r["ok"]:
        return {"ok": False, "error": "retry 失败: %s" % r.get("error"), "detail": r.get("data"), "job": info}
    return {"ok": True, "retried": True, "job": info, "new_job": r["data"]}


def op_set_mwps(spec):
    """C2 竞态补挂 auto-merge（propose 档，执行身份 svc-triage）。

    E90/E97 实证：MWPS 只能经 PUT /merge 端点设置。护栏：
    ① MR 必须 opened；② **autofix 分支一律拒绝**（开臂不动合——合并须人工审批放行）；
    ③ head_pipeline 缺失时拒绝（应先走流水线自愈补触发，盲挂 MWPS 必 400 静默吞——E95）。
    参数：{"op":"set_mwps", "project":3, "iid":182, "dry"?}
    """
    G = load_server()
    pid, iid = spec["project"], spec["iid"]
    tok = _svc_token()
    if not tok:
        return {"ok": False, "error": "svc-triage PAT 缺失（.secrets/role-identities.env: SVC_TRIAGE_TOKEN）"}
    m = _gl_tok(G, "GET", "projects/%s/merge_requests/%s" % (q(pid), q(iid)), tok)
    if not m["ok"]:
        return {"ok": False, "error": "MR 查询失败: %s" % m.get("error"), "detail": m.get("data")}
    mr = m["data"] or {}
    sb = mr.get("source_branch") or ""
    hp = mr.get("head_pipeline") or {}
    info = {"iid": mr.get("iid"), "source_branch": sb, "target_branch": mr.get("target_branch"),
            "state": mr.get("state"), "detailed_merge_status": mr.get("detailed_merge_status"),
            "head_pipeline_id": hp.get("id"), "head_pipeline_status": hp.get("status")}
    if mr.get("state") != "opened":
        return {"ok": False, "error": "MR 非 opened（%s）" % mr.get("state"), "mr": info}
    if sb.startswith(AUTOFIX_BRANCH_PREFIX):
        return {"ok": False, "error": "autofix MR 禁止自动合并（开臂不动合闸门）——须 wf-08 审批卡人工放行", "mr": info}
    if not hp.get("id"):
        return {"ok": False, "error": "head_pipeline 缺失——先补触发 MR 流水线（E90 自愈路径），盲挂 MWPS 必 400",
                "mr": info}
    if spec.get("dry"):
        return {"ok": True, "dry": True, "would": "PUT /merge {merge_when_pipeline_succeeds:true}", "mr": info}
    r = _gl_tok(G, "PUT", "projects/%s/merge_requests/%s/merge" % (q(pid), q(iid)), tok,
                body={"merge_when_pipeline_succeeds": True})
    if not r["ok"]:
        return {"ok": False, "error": "PUT /merge 失败: %s" % r.get("error"), "detail": r.get("data"), "mr": info}
    d = r["data"] or {}
    return {"ok": True, "mwps": True, "mr": {"iid": d.get("iid"),
            "detailed_merge_status": d.get("detailed_merge_status"),
            "merge_when_pipeline_succeeds": d.get("merge_when_pipeline_succeeds")}}


def op_open_fix_mr(spec):
    """C5 机械性修复开臂（propose 档核心动作）：切 fix/autofix-* 分支 → 提交 → MR。

    「开臂不动合」：本 op **只建 MR 不触发合并链**——wf-02 收到 MR-open 事件后以
    requireApproval=true 触发 wf-15，走 wf-08 审批卡 → 人 /wb-approve → wf-13 合并。
    防回环/护栏：
    ① 分支统一前缀 fix/autofix-（sync 对该前缀 MR 事件不入队）；
    ② MR 带 wb::autofix 标签 + 描述审计块（provenance + 事件回链）；
    ③ 单项目单日开臂上限 PROPOSE_DAILY_CAP（STATE 计数，超限拒绝=自动降级回 ghost）。
    参数：{"op":"open_fix_mr", "project":3, "title":"...", "commit_message":"...",
          "actions":[{"action":"create|update|delete","file_path":"...","content":"..."}],
          "target_branch"?:"develop", "slug"?:"docs-index", "source"?:"事件回链", "dry"?}
    """
    G = load_server()
    pid = spec["project"]
    actions = spec.get("actions") or []
    if not actions:
        return {"ok": False, "error": "缺少 actions（至少一个 create/update/delete 文件动作）"}
    for a in actions:
        if a.get("action") not in ("create", "update", "delete") or not a.get("file_path"):
            return {"ok": False, "error": "actions 元素非法（需 action+file_path）", "bad": a}
        if a["action"] in ("create", "update") and a.get("content") is None:
            return {"ok": False, "error": "create/update 动作缺 content", "bad": a}
    tok = _svc_token()
    if not tok:
        return {"ok": False, "error": "svc-triage PAT 缺失（.secrets/role-identities.env: SVC_TRIAGE_TOKEN）"}

    target = spec.get("target_branch") or "develop"
    slug = re.sub(r"[^a-z0-9-]+", "-", str(spec.get("slug") or spec.get("title") or "fix")
                  .lower()).strip("-")[:40] or "fix"
    branch = AUTOFIX_BRANCH_PREFIX + slug

    # 目标分支 tip（开臂基准）
    tip = _gl(G, "GET", "projects/%s/repository/commits/%s" % (q(pid), q(target)))
    if not tip["ok"] or not tip["data"]:
        return {"ok": False, "error": "目标分支 %s 查询失败: %s" % (target, tip.get("error"))}
    tip_sha = tip["data"].get("id")

    # 分支占用检查（迭代纪律：换 slug 或人工介入，不静默复用）
    br = _gl_tok(G, "GET", "projects/%s/repository/branches/%s" % (q(pid), urllib.parse.quote(branch, safe="")), tok)
    if br["ok"] and br["data"]:
        return {"ok": False, "error": "分支 %s 已存在——MR 迭代纪律 ≤3，请换 slug 或人工介入" % branch,
                "branch": branch}

    plan = {"branch": branch, "target_branch": target, "target_tip": tip_sha,
            "actions": [{"action": a["action"], "file_path": a["file_path"]} for a in actions],
            "title": spec.get("title")}

    # 单日上限（dry 不计数）
    used = _propose_daily_count(pid)
    if used >= PROPOSE_DAILY_CAP:
        return {"ok": False, "error": "单项目单日 propose 上限 %d 已满（已开臂 %d）——降回 ghost 并告警"
                % (PROPOSE_DAILY_CAP, used), "used": used}
    if spec.get("dry"):
        return {"ok": True, "dry": True, "would": "branch+commit+MR（%d/%d 今日额度）" % (used, PROPOSE_DAILY_CAP),
                "plan": plan}

    # 1) 提交（branch 不存在时由 start_branch 原子创建）
    c = _gl_tok(G, "POST", "projects/%s/repository/commits" % q(pid), tok, body={
        "branch": branch, "start_branch": target,
        "commit_message": spec.get("commit_message") or spec.get("title") or "chore: autofix",
        "actions": actions})
    if not c["ok"]:
        return {"ok": False, "error": "提交失败: %s" % c.get("error"), "detail": c.get("data"), "plan": plan}

    # 2) wb::autofix 标签确保存在
    _ensure_wb_label(G, pid, WB_LABEL_AUTOFIX, WB_LABEL_AUTOFIX_COLOR, WB_LABEL_AUTOFIX_DESC)

    # 3) MR（审计块描述）
    reg = read_registry().get("projects", {})
    pkey = next((k for k, v in reg.items() if v.get("gitlab_project_id") == pid), str(pid))
    desc = (
        "🤖 **provenance: autofix** — 本 MR 由 WorkBuddy 统一项目任务（**propose 档**，AUTOMATION_DEPTH=propose）自动开臂。\n\n"
        "- 事件回链：%s\n"
        "- 目标分支：%s @ %s\n"
        "- ⚠️ **人工放行闸门**：本 MR 已由 wf-02 以 requireApproval=true 触发 wf-15 —— 合并须经 "
        "wf-08 审批卡 `/wb-approve`，**绝不自动合并**。\n\n"
        "%s" % (spec.get("source") or "（未提供）", target, str(tip_sha)[:8], WB_FOOTNOTE))
    mr = _gl_tok(G, "POST", "projects/%s/merge_requests" % q(pid), tok, body={
        "source_branch": branch, "target_branch": target,
        "title": spec.get("title") or ("autofix: %s" % slug),
        "description": desc, "remove_source_branch": True, "labels": WB_LABEL_AUTOFIX})
    if not mr["ok"]:
        return {"ok": False, "error": "MR 创建失败: %s" % mr.get("error"), "detail": mr.get("data"),
                "plan": plan, "commit_done": True}
    d = mr["data"] or {}
    used = _propose_daily_count(pid, bump=True)
    return {"ok": True, "opened": True, "used_today": "%d/%d" % (used, PROPOSE_DAILY_CAP),
            "mr": {"iid": d.get("iid"), "web_url": d.get("web_url"),
                   "source_branch": d.get("source_branch"), "target_branch": d.get("target_branch"),
                   "state": d.get("state")},
            "plan": plan}



DISPATCH = {
    # 低层透传
    "events": "t_project_events",
    "issue_get": "t_issue_get",
    "issue_list": "t_issue_list",
    "mr_get": "t_mr_get",
    "project_get": "t_project_get",
    "project_list": "t_project_list",
    "issue_create": "t_issue_create",
    "issue_update": "t_issue_update",
    "issue_move": "t_issue_move",
    "issue_note": "t_issue_note",
    "issue_notes": "t_issue_notes",
    "mr_note": "t_mr_note",
    "wiki_upsert": "t_wiki_upsert",
    "milestone_create": "t_milestone_create",
    "label_ensure": "t_label_ensure",
    "repo_tree": "t_repo_tree",
    "file_get": "t_file_get",
    "user_me": "t_user_me",
    # 注：hook_list / hook_create 已从调度中移除——桥接改为纯轮询，不再依赖 webhook。
    # 高层编排
    "sync": "op_sync",
    "new_projects": "op_new_projects",
    "onboard": "op_onboard",
    "respond": "op_respond",
    "wb_issue_create": "op_wb_issue_create",
    "selfcheck": "op_selfcheck",
    "sweep": "op_sweep",
    "mark": "op_mark",
    "triage": "op_triage",
    "catalog": "op_catalog",
    "reroute": "op_reroute",
    # n8n 集成（2026-09-12）：WorkBuddy → n8n 的「主动下令」通道
    #   n8n_list    列工作流与激活态（确认部署）
    #   n8n_status  查最近执行（按 workflow_id / status 过滤）
    #   n8n_trigger 触发 webhook 工作流（无需 API key），如把高风险动作送进 wf-08 审批闸门
    "n8n_list": "op_n8n_list",
    "n8n_status": "op_n8n_status",
    "n8n_trigger": "op_n8n_trigger",
    # P2 propose 档动作面（2026-10-01）：svc-triage 身份的受限写动作
    "retry_job": "op_retry_job",
    "set_mwps": "op_set_mwps",
    "open_fix_mr": "op_open_fix_mr",
}

# 高层 op 中「返回值源自 GitLab 原始对象」、需要投影精简的名单。
# sync / new_projects / selfcheck / onboard 返回的是本 CLI 自造的精简结构，不在此列。
SLIM_OPS = {"op_respond", "op_wb_issue_create", "op_triage"}


MAX_TEXT = 300


def _trunc(s, n=MAX_TEXT):
    """长文本截断并标注被裁字符数（避免整篇描述/脚注刷屏上下文）。"""
    if not isinstance(s, str) or len(s) <= n:
        return s
    return s[:n] + "…[+%d chars]" % (len(s) - n)


def _slim_obj(o):
    """把 GitLab 原始对象投影到关键字段。

    背景：GitLab REST 单个 issue 对象含 author/avatar_url/_links/time_stats/
    references/task_completion_status 等约 4KB 噪音，自动化每轮多次调用会
    严重挤占上下文。默认只回关键字段；需要全量时传 "full": true。
    """
    if isinstance(o, list):
        return [_slim_obj(x) for x in o]
    if not isinstance(o, dict):
        return o
    # Issue / Merge Request
    if "iid" in o and ("title" in o or "web_url" in o):
        d = {k: o.get(k) for k in
             ("iid", "id", "title", "state", "labels", "issue_type", "web_url")}
        if "description" in o:
            d["description"] = _trunc(o.get("description"))
        return d
    # Note（评论）
    if "body" in o and ("noteable_iid" in o or "author" in o):
        d = {k: o.get(k) for k in ("id", "noteable_iid", "noteable_type")}
        d["body"] = _trunc(o.get("body"))
        return d
    # Project
    if "path_with_namespace" in o:
        return {k: o.get(k) for k in
                ("id", "name", "path_with_namespace", "web_url", "last_activity_at")}
    # 小对象原样返回；其余截断长字符串并限制键数
    if len(o) <= 8:
        return o
    return {k: (_trunc(v) if isinstance(v, str) else v)
            for k, v in list(o.items())[:20]}


def _slim_result(out):
    """顶层包装：保留 ok/status/error，对 data 做投影。"""
    if isinstance(out, dict) and "data" in out and ("ok" in out or "status" in out):
        d = {k: v for k, v in out.items() if k in ("ok", "status", "error")}
        d["data"] = _slim_obj(out.get("data"))
        d["_slim"] = True
        return d
    return _slim_obj(out)


def main():
    if len(sys.argv) < 3 or sys.argv[1] != "--json-file":
        sys.stderr.write("usage: bridge_cli.py --json-file OP.json [--full]\n")
        sys.exit(2)
    with open(sys.argv[2], encoding="utf-8") as f:
        spec = json.load(f)
    op = spec.pop("op", None)
    # 默认精简输出；op 内 "full": true 或命令行 --full 可拿全量原始对象
    full = bool(spec.pop("full", False)) or "--full" in sys.argv[3:]

    if op == "registry_patch":
        out = op_registry_patch(spec)
        sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        return

    if op not in DISPATCH:
        sys.stdout.write(json.dumps({"ok": False, "error": f"unknown op: {op}"},
                                    ensure_ascii=False) + "\n")
        sys.exit(1)

    G = load_server()
    handler_name = DISPATCH[op]
    if handler_name.startswith("op_"):
        handler = globals()[handler_name]
        out = handler(spec)
        # 高层 op 返回 dict
        if isinstance(out, dict):
            # sync/new_projects/selfcheck/onboard 本身就是精简结构，不投影
            if not full and handler_name in SLIM_OPS:
                out = _slim_result(out)
            sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        else:
            sys.stdout.write(json.dumps({"ok": True, "result": out},
                                        ensure_ascii=False) + "\n")
    else:
        handler = getattr(G, handler_name)
        out = handler(spec)
        if isinstance(out, str):
            try:
                out = json.loads(out)
            except Exception:
                sys.stdout.write(out + "\n")
                return
        if not full:
            out = _slim_result(out)
        sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
