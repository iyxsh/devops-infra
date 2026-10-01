# -*- coding: utf-8 -*-
"""
E89 HITL 双模式改造（用户 2026-09-30 指令：支持自动放行合并和人工点击方式）。
用法: python n8n_e89_hitl.py wf15 | wf13 | wf12 | var7 [--dry]
子命令分步执行，每步独立 PATCH→publish→回读校验。
"""
import json, sys, urllib.request, urllib.error, http.cookiejar
from pathlib import Path

N8N_URL = "http://192.168.10.10:5678"
GL = "http://192.168.10.10:80"
SECRETS = Path(__file__).resolve().parents[2] / ".secrets"
DRY = "--dry" in sys.argv

def session():
    global _OP
    try:
        return _OP
    except NameError:
        pass
    lines = [l.strip() for l in (SECRETS / "n8n_account.txt").read_text(encoding="utf-8").splitlines() if l.strip()]
    cj = http.cookiejar.CookieJar()
    op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(cj))
    req = urllib.request.Request(N8N_URL + "/rest/login", method="POST",
        data=json.dumps({"emailOrLdapLoginId": lines[0], "password": lines[1]}).encode(),
        headers={"Content-Type": "application/json"})
    op.open(req, timeout=30).read()
    _OP = op
    return op

def api(path, method="GET", payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(N8N_URL + path, data=data, method=method,
        headers={"Content-Type": "application/json", "Accept": "application/json"})
    try:
        with session().open(req, timeout=40) as r:
            body = r.read().decode()
            return r.status, (json.loads(body) if body else {})
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:300]

def unwrap(d):
    return d.get("data", d) if isinstance(d, dict) else d

def publish(wid):
    _, cur = api("/rest/workflows/%s" % wid)
    vid = unwrap(cur).get("versionId")
    if not vid:
        return False, "no versionId"
    st, _ = api("/rest/workflows/%s/activate" % wid, "POST", {"versionId": vid})
    if st != 200:
        return False, "activate %s" % st
    _, after = api("/rest/workflows/%s" % wid)
    aw = unwrap(after)
    return aw.get("activeVersionId") == vid, str(aw.get("activeVersionId"))[:8]

def load_and_backup(tag, wid):
    st, resp = api("/rest/workflows/%s" % wid)
    assert st == 200, "GET %s -> %s" % (wid, st)
    w = unwrap(resp)
    bdir = Path(__file__).resolve().parents[2] / ".workbuddy" / "tmp" / "n8n-backups"
    bdir.mkdir(parents=True, exist_ok=True)
    (bdir / ("%s-%s.json" % (wid, tag))).write_text(json.dumps(w, ensure_ascii=False, indent=1), encoding="utf-8")
    print("[备份] %s %s (versionId=%s)" % (tag, wid, str(w.get("versionId"))[:8]))
    return w

def save(wid, w, tag, expect_fn=None):
    if DRY:
        print("[DRY] 跳过 PATCH"); return True
    st, _ = api("/rest/workflows/%s" % wid, "PATCH", {
        "name": w.get("name"), "nodes": w.get("nodes", []),
        "connections": w.get("connections", {}), "settings": w.get("settings", {})})
    if st != 200:
        print("[FAIL] PATCH %s -> %s" % (tag, st)); return False
    st2, after = api("/rest/workflows/%s" % wid)
    aw = unwrap(after)
    if expect_fn and not expect_fn(aw):
        print("[FAIL] 回读校验未过"); return False
    if w.get("active"):
        good, info = publish(wid)
        if not good:
            print("[FAIL] 发布 %s" % info); return False
        print("[OK] %s 已发布 activeVersionId=%s" % (tag, info))
    return True

def set_node(nodes, name, **params):
    n = [x for x in nodes if x["name"] == name][0]
    for k, v in params.items():
        n.setdefault("parameters", {})[k] = v
    return n

# ---------------- wf-13: waiting 自愈 + 机器人身份守卫 ----------------
NORMALIZE13 = r'''// GitLab **Note Hook** → 审批意见判读。
//
// 只受理「工单(Issue) 上、来自授权审批人、首词为 /wb-approve 或 /wb-reject」的意见；
// 其余一律静默丢弃（webhook 无会话，不回复可避免被刷）。
//
// 安全要点（P3 的关键属性 + E89 扩展）：
//   * 审批人白名单 APPROVERS：root = 人类审批人；
//     wf-12 = waiting 自愈重放身份（只能重放已带 approval::waiting 的卡）；
//     wf-08 = 自动放行触发身份（只能消费已带 approval::auto-approved 的卡）。
//     两者均受「判定与计划」机器人守卫**二次约束**（缺标签即 skip），
//     机器人身份永远批不了人工审批单。
//   * 必须是新评论（action=create）且非系统评论。
//   * noteable_type 必须是 Issue（审批单是工单，不是 MR 讨论）。
const APPROVERS = ['root', 'wf-12', 'wf-08'];
const body = $json.body || $json;
const oa = body.object_attributes || {};
const user = body.user || {};
const note = (oa.note || '').toString().trim();
const first = (note.split(/\s+/)[0] || '').toLowerCase();
// ★ 指令必须用 GitLab **不认识的** 字面：`/approve` 是 GitLab 内置 quick action，会被
//   平台当命令吃掉（返回 202 + summary「无法应用 approve 命令。」），**既不落库也不
//   触发 note hook** —— 实测踩过，故加 `wb-` 命名空间前缀。
const CMD = ['/wb-approve', '/wb-reject'];
const cmd = CMD.indexOf(first) >= 0 ? first : '';
const username = (user.username || '').toString();
const isIssue = (oa.noteable_type || '') === 'Issue';
const isNew = !oa.action || oa.action === 'create';
const isSystem = oa.system === true;
const authorized = APPROVERS.indexOf(username) >= 0;
// ★ Note Hook 的 object_attributes **不含 noteable_iid**（实测为 None）；工单 iid 在
//   顶层 `issue.iid`（MR 讨论则在 `merge_request.iid`）。早期误用 oa.noteable_iid ⇒
//   全部被判 no-iid 静默丢弃。
const iid = oa.noteable_iid
  || (body.issue && body.issue.iid)
  || (body.merge_request && body.merge_request.iid)
  || null;
let reason = 'ok';
if (!cmd) reason = 'not-a-command';
else if (!isNew) reason = 'action=' + oa.action;
else if (isSystem) reason = 'system-note';
else if (!isIssue) reason = 'noteable=' + (oa.noteable_type || '?');
else if (!authorized) reason = 'unauthorized:' + username;
else if (!iid) reason = 'no-iid';
return [{
  json: {
    cmd,
    issueIid: iid,
    author: username,
    authorName: user.name || username,
    projectId: (body.project && body.project.id) || null,
    notePreview: note.slice(0, 120),
    proceed: reason === 'ok',
    reason,
  },
}];
'''

PLAN13 = r'''// 幂等守卫 + 动作计划。（E89：waiting 自愈 + 机器人身份守卫）
//
//   * 幂等：opened 工单且标签处于**可执行态**才受理——
//     approval::pending（人工待批）/ approval::waiting（放行后等 CI，平台自愈重放）/
//     approval::auto-approved（wf-08 自动放行）。批准/拒绝后标签即被移除，
//     GitLab 重投、n8n 重放、人工重复评论都被自然挡住 —— 发布动作绝不重复执行。
//   * 机器人守卫：wf-12 只能重放 waiting 卡；wf-08 只能消费 auto-approved 卡；
//     任何机器身份遇到不含对应标签的卡一律 skip（防自动化绕过 HITL）。
//   * 机读动作块：wf-08 建单时把 <!-- wb-action: {...} --> 写进描述，这里解析。
//   * 可执行白名单 = merge_mr / create_tag（单次、确定性调用）。白名单外的 kind
//     不在此拦截 —— 让它走「标记已批准 → 动作类型? → 汇总：不支持」给出明确回执。
const PRE = $('归一化审批意见').first().json;
const j = $json || {};
const labels = (j.labels || []).map(String);
const state = (j.state || '').toString();
const desc = (j.description || '').toString();
const title = (j.title || '').toString();

const hasPending = labels.indexOf('approval::pending') >= 0;
const hasWaiting = labels.indexOf('approval::waiting') >= 0;
const hasAuto = labels.indexOf('approval::auto-approved') >= 0;
const stillPending = state === 'opened' && (hasPending || hasWaiting || hasAuto);

let act = null;
const m = desc.match(/<!--\s*wb-action:\s*(\{[\s\S]*?\})\s*-->/);
if (m) { try { act = JSON.parse(m[1]); } catch (e) { act = null; } }
const kind = (act && act.kind ? act.kind : '').toString();
const rawTarget = (act && act.target ? act.target : '').toString();
const projectId = (act && act.project_id != null ? act.project_id : PRE.projectId);

// 目标归一化：merge_mr 允许 "!22" 或 "22"；create_tag 允许 "v1.0.0@main" 或 "v1.0.0"
const mrIid = kind === 'merge_mr' ? rawTarget.replace(/^!/, '') : '';
const tagSeg = kind === 'create_tag' ? rawTarget.split('@') : [];
const tagName = tagSeg[0] || '';
const tagRef = tagSeg[1] || 'main';
const targetText = kind === 'merge_mr' ? ('!' + mrIid)
  : kind === 'create_tag' ? (tagName + '@' + tagRef) : rawTarget;

const SUPPORTED = ['merge_mr', 'create_tag'];   // 可执行白名单（见顶部说明）
const supported = SUPPORTED.indexOf(kind) >= 0;

let skip = '';
if (!stillPending) skip = 'not-actionable:' + state;
else if (!act) skip = 'no-action-block';
else if (kind === 'merge_mr' && !mrIid) skip = 'no-mr-iid';
else if (kind === 'create_tag' && !tagName) skip = 'no-tag-name';
else if (PRE.author === 'wf-12' && !hasWaiting) skip = 'bot-not-entitled:wf-12-needs-waiting';
else if (PRE.author === 'wf-08' && !hasAuto) skip = 'bot-not-entitled:wf-08-needs-auto';
// 注意：supported === false 时**不**设 skip —— 交给下游「汇总：不支持」回执。

return [{
  json: {
    cmd: PRE.cmd,
    issueIid: PRE.issueIid,
    issueTitle: title,
    issueDesc: desc,
    author: PRE.author,
    authorName: PRE.authorName,
    state,
    labels,
    kind,
    rawTarget,
    targetText,
    projectId,
    mrIid,
    tagName,
    tagRef,
    isReject: PRE.cmd === '/wb-reject',
    shouldAct: !skip,
    skip,
  },
}];
'''

UNMERGEABLE13 = r'''// 前置校验未过（MR 非 opened / 流水线未过 / 有未决讨论 / 等待超时）=> 不发起合并。
// （E89：不再打回 approval::pending 死等人工 —— 改打 release::waiting，由 wf-12
//   每 10 分钟自动重投 wf-13 重试；CI 转绿即自动完成合并。人工仍可随时再投
//   /wb-approve 立即重试（幂等守卫挡重复执行）。）
const P = $('判定与计划').first().json;
const j = $('判流水线').first().json || {};
const r = $json || {};
// 已是 merged（幂等：可能已被人合并）=> 直接标记完成，不进 waiting。
const add = j.alreadyMerged ? 'release::done' : 'release::waiting';
let body;
if (j.alreadyMerged) {
  body = '### ✅ 合并已生效（MR 此前已 merged）\n\n'
    + '| 项 | 值 |\n|---|---|\n'
    + '| MR | `!' + P.mrIid + '` |\n'
    + '| 处置 | 无需重复合并，标记完成 |\n\n'
    + '> 🔵 provenance: n8n::svc-release';
} else {
  body = '### ⏳ 暂不可合并：进入自动等待（release::waiting）\n\n'
    + '| 项 | 值 |\n|---|---|\n'
    + '| MR | `!' + P.mrIid + '` |\n'
    + '| mr.state | `' + (r.state || j.mrState || '?') + '` |\n'
    + '| ci.status | `' + (j.ciStatus || '?') + '` |\n'
    + '| ci.why | `' + (j.why || '?') + '` |\n'
    + '| 轮询 | ' + (j.attempt || 0) + ' 次 |\n'
    + '| 执行身份 | `svc-release` |\n\n'
    + '**平台自愈已接管**：wf-12 将每 10 分钟自动重试，流水线转绿后自动完成合并；'
    + '等待超过 2 小时将转 `release::blocked` 并告警。\n'
    + '也可随时再评论 `/wb-approve` 立即重试（幂等，不会重复合并）。\n\n'
    + '> 🔵 provenance: n8n::svc-release';
}
return [{ json: {
  add_labels: add,
  remove_labels: 'release::executing,approval::pending',
  description: P.issueDesc + '\n\n---\n\n' + body
} }];
'''

def do_wf13():
    wid = "HKzYdxzoF8FV6Usr"
    w = load_and_backup("e89wf13", wid)
    set_node(w["nodes"], "归一化审批意见", jsCode=NORMALIZE13)
    set_node(w["nodes"], "判定与计划", jsCode=PLAN13)
    set_node(w["nodes"], "汇总：无法合并", jsCode=UNMERGEABLE13)
    set_node(w["nodes"], "标记已批准",
             jsonBody='{ "add_labels": "approval::approved,release::executing", "remove_labels": "approval::pending,approval::waiting,approval::auto-approved" }')
    def expect(aw):
        ns = {n["name"]: n for n in aw.get("nodes", [])}
        ok1 = "wf-12-needs-waiting" in ns["判定与计划"]["parameters"]["jsCode"]
        ok2 = "approval::auto-approved" in ns["标记已批准"]["parameters"]["jsonBody"] \
              and "approval::waiting" in ns["标记已批准"]["parameters"]["jsonBody"]
        ok3 = "release::waiting" in ns["汇总：无法合并"]["parameters"]["jsCode"]
        return ok1 and ok2 and ok3
    ok = save(wid, w, "wf13", expect)
    print("wf13:", "OK" if ok else "FAIL")

# ---------------- wf-12: waiting 卡重扫自愈链 ----------------
WAITING_JUDGE12 = r'''// E89：扫 release::waiting 审批卡（wf-13 不可合并时打的「自动等待」标签）。
//   * waiting 不满 2h ⇒ replay：合成 Note Hook 事件投 wf-13 重放（幂等守卫挡重复执行，
//     CI 转绿即自动合并）—— 把「等流水线」从人工重试改为平台自愈。
//   * waiting 满 2h（updated_at 滑动窗：期间任何标签变化都会刷新）⇒ timeout：
//     转 release::blocked（不再自动重试，等人工介入）。
const CUT = 2 * 3600 * 1000;
const out = [];
for (const item of $input.all()) {
  const it = item.json;
  if (!it || !it.iid) continue;
  const upd = it.updated_at ? Date.parse(it.updated_at) : 0;
  const age = Date.now() - upd;
  if (age > CUT) {
    out.push({ json: { act: 'timeout', iid: it.iid } });
  } else {
    out.push({ json: { act: 'replay', iid: it.iid, body: {
      object_kind: 'note',
      user: { username: 'wf-12', name: 'wf-12 waiting 自愈' },
      project: { id: it.project_id || 3 },
      object_attributes: { note: '/wb-approve', noteable_type: 'Issue', action: 'create', system: false },
      issue: { iid: it.iid },
    } } });
  }
}
return out;
'''

def do_wf12():
    wid = "shrPos29NOGp0H2O"
    w = load_and_backup("e89wf12", wid)
    names = [n["name"] for n in w["nodes"]]
    if "查 waiting 审批卡" not in names:
        w["nodes"].append({
            "parameters": {
                "url": GL + "/api/v4/projects/3/issues",
                "sendQuery": True,
                "queryParameters": {"parameters": [
                    {"name": "state", "value": "opened"},
                    {"name": "labels", "value": "release::waiting"},
                    {"name": "per_page", "value": "20"},
                ]},
                "options": {"timeout": 10000, "response": {"response": {"neverError": True}}},
                "authentication": "genericCredentialType",
                "genericAuthType": "httpHeaderAuth",
            },
            "credentials": {"httpHeaderAuth": {"id": "nJs1D8UmOeSBtt0o", "name": "GitLab PAT triage (n8n)"}},
            "id": "e89-w12-scan-waiting",
            "name": "查 waiting 审批卡",
            "type": "n8n-nodes-base.httpRequest",
            "typeVersion": 4.2,
            "position": [240, 860],
        })
    if "waiting 卡处置" not in names:
        w["nodes"].append({
            "parameters": {"mode": "runOnceForAllItems", "jsCode": WAITING_JUDGE12},
            "id": "e89-w12-judge-waiting",
            "name": "waiting 卡处置",
            "type": "n8n-nodes-base.code",
            "typeVersion": 2,
            "position": [460, 860],
        })
    if "waiting 超时?" not in names:
        w["nodes"].append({
            "parameters": {
                "conditions": {
                    "options": {"caseSensitive": True, "leftValue": "", "typeValidation": "loose", "version": 2},
                    "conditions": [{
                        "id": "c-wait-timeout",
                        "leftValue": "={{ $json.act }}",
                        "rightValue": "timeout",
                        "operator": {"type": "string", "operation": "equals"},
                    }],
                    "combinator": "and",
                },
                "options": {},
            },
            "id": "e89-w12-if-timeout",
            "name": "waiting 超时?",
            "type": "n8n-nodes-base.if",
            "typeVersion": 2.2,
            "position": [680, 860],
        })
    if "超时转 blocked" not in names:
        w["nodes"].append({
            "parameters": {
                "method": "PUT",
                "url": GL + "/api/v4/projects/3/issues/{{ $json.iid }}",
                "sendBody": True,
                "specifyBody": "json",
                "jsonBody": '{ "remove_labels": "release::waiting", "add_labels": "release::blocked" }',
                "options": {"timeout": 10000, "response": {"response": {"neverError": True}}},
                "authentication": "genericCredentialType",
                "genericAuthType": "httpHeaderAuth",
            },
            "credentials": {"httpHeaderAuth": {"id": "nJs1D8UmOeSBtt0o", "name": "GitLab PAT triage (n8n)"}},
            "id": "e89-w12-timeout-block",
            "name": "超时转 blocked",
            "type": "n8n-nodes-base.httpRequest",
            "typeVersion": 4.2,
            "position": [900, 760],
        })
    if "重投执行器" not in names:
        w["nodes"].append({
            "parameters": {
                "method": "POST",
                "url": "http://192.168.10.10:5678/webhook/gitlab-release-approval",
                "sendHeaders": True,
                "headerParameters": {"parameters": [{"name": "X-Gitlab-Event", "value": "Note Hook"}]},
                "sendBody": True,
                "specifyBody": "json",
                "jsonBody": "={{ JSON.stringify($json.body) }}",
                "options": {"timeout": 10000},
                "authentication": "genericCredentialType",
                "genericAuthType": "httpHeaderAuth",
            },
            "credentials": {"httpHeaderAuth": {"id": "Zhj58Yvge77dbZZS", "name": "GitLab Webhook Token (n8n)"}},
            "id": "e89-w12-replay",
            "name": "重投执行器",
            "type": "n8n-nodes-base.httpRequest",
            "typeVersion": 4.2,
            "position": [900, 960],
        })
    conns = w["connections"]
    # 每10分钟 fan-out 追加第三分支
    fan = conns.setdefault("每10分钟", {"main": [[]]})["main"][0]
    if not any(x["node"] == "查 waiting 审批卡" for x in fan):
        fan.append({"node": "查 waiting 审批卡", "type": "main", "index": 0})
    conns["查 waiting 审批卡"] = {"main": [[{"node": "waiting 卡处置", "type": "main", "index": 0}]]}
    conns["waiting 卡处置"] = {"main": [[{"node": "waiting 超时?", "type": "main", "index": 0}]]}
    conns["waiting 超时?"] = {"main": [
        [{"node": "超时转 blocked", "type": "main", "index": 0}],
        [{"node": "重投执行器", "type": "main", "index": 0}],
    ]}
    def expect(aw):
        blob = json.dumps(aw.get("nodes", []), ensure_ascii=False)
        conns_ok = "查 waiting 审批卡" in json.dumps(aw.get("connections", {}), ensure_ascii=False)
        return "waiting 卡处置" in blob and conns_ok
    ok = save(wid, w, "wf12", expect)
    print("wf12:", "OK" if ok else "FAIL")

# ---------------- wf-08: 一键点击 + 自动放行尾链 ----------------
# ★ 凭据不入码：一键放行 token 外置到 .secrets/wb_click_token.txt（E89 一键审批 webhook 的 query token）
CLICK_TOKEN = (SECRETS / "wb_click_token.txt").read_text(encoding="utf-8").strip()

PARSE_TARGET08 = r'''// E89：从动作块解析目标（供自动放行判定与一键链接引用）。
const b = $json.body || $json;
let act = null;
const m = (b.description || '').match(/<!--\s*wb-action:\s*(\{[\s\S]*?\})\s*-->/);
if (m) { try { act = JSON.parse(m[1]); } catch (e) { act = null; } }
const kind = (act && act.kind ? act.kind : '').toString();
const target = (act && act.target ? act.target : '').toString();
const projectId = (act && act.project_id != null ? String(act.project_id) : '3');
const mrIid = kind === 'merge_mr' ? target.replace(/^!/, '') : '';
return [{ json: { kind, target, projectId, mrIid,
  cardIid: b.iid, requestId: (b.title || '').replace(/^\[审批\] /, '') } }];
'''

AUTO_JUDGE08 = r'''// E89：自动放行判定 —— 「固定分支流转 MR + 流水线已绿」⇒ 免人工。
//   * source_branch ∈ {develop, test}（即 develop→test / test→main 晋升 MR）
//   * MR head（或兜底源分支）最新流水线 success
//   * 其余（feat→develop、create_tag、异常态）⇒ 人工审批（一键链接 / 评论 /wb-approve）
// 流水线完成时间不确定由 wf-13（waiting）+ wf-12（每 10 分钟重扫）自愈兜底。
const P = $('解析动作目标').first().json;
const mr = $('查 MR 详情').first().json || {};
const rows = $('查 MR 流水线').all().map(i => i.json);
const isPromotion = ['develop', 'test'].indexOf(String(mr.source_branch || '')) >= 0;
const needle = 'merge-requests/' + P.mrIid + '/head';
const cands = rows.filter(p => p && p.id && String(p.ref || '').indexOf(needle) >= 0)
                  .sort((a, b) => (b.id || 0) - (a.id || 0));
let pipe = cands[0] || null;
if (!pipe && rows.length) {
  const src = String(mr.source_branch || '');
  pipe = rows.filter(p => p && p.id && src && String(p.ref || '') === src)
             .sort((a, b) => (b.id || 0) - (a.id || 0))[0]
        || rows.slice().sort((a, b) => (b.id || 0) - (a.id || 0))[0] || null;
}
const ci = pipe ? String(pipe.status) : 'none';
const mrState = String(mr.state || '');
const auto = mrState === 'opened' && isPromotion && ci === 'success';
return [{ json: { auto, isPromotion, ci, mrState,
  why: auto ? '固定分支流转且流水线已绿 ⇒ 自动放行（approval::auto-approved）'
            : '不满足自动放行（promotion=' + isPromotion + ', ci=' + ci + ', mr=' + mrState + '）⇒ 人工审批' } }];
'''

CLICK_CHECK08 = r'''// E89：一键放行/拒绝点击校验（token 化 GET webhook，root 专用链接）。
// 校验失败一律静默（返回空数组），防止枚举/重放攻击面。
const q = $json.query || $json.body || {};
const TOKEN = '%TOKEN%';
const cmdMap = { approve: '/wb-approve', reject: '/wb-reject' };
const cmd = cmdMap[String(q.cmd || '')] || '';
if (!q.token || String(q.token) !== TOKEN || !cmd || !q.iid) return [];
return [{ json: { body: {
  object_kind: 'note',
  user: { username: 'root', name: 'root（一键点击）' },
  project: { id: 3 },
  object_attributes: { note: cmd, noteable_type: 'Issue', action: 'create', system: false },
  issue: { iid: parseInt(q.iid, 10) || 0 },
} } }];
'''

def _http_node(nid, name, pos, params, creds):
    return {"parameters": dict(params, authentication="genericCredentialType", genericAuthType="httpHeaderAuth"),
            "credentials": creds, "id": nid, "name": name,
            "type": "n8n-nodes-base.httpRequest", "typeVersion": 4.2, "position": pos}

def do_wf08():
    wid = "jrVPu89yyemFwTCL"
    w = load_and_backup("e89wf08", wid)
    names = [n["name"] for n in w["nodes"]]
    pat_creds = {"httpHeaderAuth": {"id": "nJs1D8UmOeSBtt0o", "name": "GitLab PAT triage (n8n)"}}
    hook_creds = {"httpHeaderAuth": {"id": "Zhj58Yvge77dbZZS", "name": "GitLab Webhook Token (n8n)"}}
    if "写一键链接" not in names:
        w["nodes"].append(_http_node("e89-w08-click-link", "写一键链接", [980, 300], {
            "method": "POST",
            "url": GL + "/api/v4/projects/3/issues/{{ $json.iid }}/notes",
            "sendBody": True, "specifyBody": "json",
            "jsonBody": ('={{ JSON.stringify({ body: "### 🖱️ 一键操作（root 专用，点击即生效）\\n\\n'
                         '[✅ 放行合并](" + "http://192.168.10.10:5678/webhook/wb-approval-click?token=%TOKEN%&iid=" + $json.iid + "&cmd=approve)'
                         ' ｜ [❌ 拒绝](http://192.168.10.10:5678/webhook/wb-approval-click?token=%TOKEN%&iid=" + $json.iid + "&cmd=reject)'
                         '\\n\\n> 点击后由 wf-13 审批消费执行器以 svc-release 身份执行；重复点击被幂等守卫挡住。'
                         '> 🔵 provenance: n8n" }) }}').replace("%TOKEN%", CLICK_TOKEN),
            "options": {"timeout": 10000, "response": {"response": {"neverError": True}}},
        }, pat_creds))
    if "解析动作目标" not in names:
        w["nodes"].append({"parameters": {"mode": "runOnceForAllItems", "jsCode": PARSE_TARGET08},
                           "id": "e89-w08-parse", "name": "解析动作目标",
                           "type": "n8n-nodes-base.code", "typeVersion": 2, "position": [1180, 300]})
    if "是 MR 动作?" not in names:
        w["nodes"].append({
            "parameters": {"conditions": {
                "options": {"caseSensitive": True, "leftValue": "", "typeValidation": "loose", "version": 2},
                "conditions": [{"id": "c-is-merge-mr", "leftValue": "={{ $json.kind }}",
                                "rightValue": "merge_mr",
                                "operator": {"type": "string", "operation": "equals"}}],
                "combinator": "and"}, "options": {}},
            "id": "e89-w08-if-mr", "name": "是 MR 动作?",
            "type": "n8n-nodes-base.if", "typeVersion": 2.2, "position": [1380, 300]})
    if "查 MR 详情" not in names:
        w["nodes"].append(_http_node("e89-w08-mr", "查 MR 详情", [1580, 200], {
            "url": GL + "/api/v4/projects/{{ $json.projectId }}/merge_requests/{{ $json.mrIid }}",
            "options": {"timeout": 10000, "response": {"response": {"neverError": True}}},
        }, pat_creds))
    if "查 MR 流水线" not in names:
        w["nodes"].append(_http_node("e89-w08-pipe", "查 MR 流水线", [1780, 200], {
            "url": GL + "/api/v4/projects/{{ $('解析动作目标').first().json.projectId }}/merge_requests/{{ $('解析动作目标').first().json.mrIid }}/pipelines?per_page=20",
            "options": {"timeout": 10000, "response": {"response": {"neverError": True}}},
        }, pat_creds))
    if "判自动放行" not in names:
        w["nodes"].append({"parameters": {"mode": "runOnceForAllItems", "jsCode": AUTO_JUDGE08},
                           "id": "e89-w08-judge-auto", "name": "判自动放行",
                           "type": "n8n-nodes-base.code", "typeVersion": 2, "position": [1980, 200]})
    if "自动放行?" not in names:
        w["nodes"].append({
            "parameters": {"conditions": {
                "options": {"caseSensitive": True, "leftValue": "", "typeValidation": "loose", "version": 2},
                "conditions": [{"id": "c-auto", "leftValue": "={{ $json.auto }}", "rightValue": "",
                                "operator": {"type": "boolean", "operation": "true", "singleValue": True}}],
                "combinator": "and"}, "options": {}},
            "id": "e89-w08-if-auto", "name": "自动放行?",
            "type": "n8n-nodes-base.if", "typeVersion": 2.2, "position": [2180, 200]})
    if "置自动放行" not in names:
        w["nodes"].append(_http_node("e89-w08-set-auto", "置自动放行", [2380, 100], {
            "method": "PUT",
            "url": GL + "/api/v4/projects/3/issues/{{ $('解析动作目标').first().json.cardIid }}",
            "sendBody": True, "specifyBody": "json",
            "jsonBody": '{ "add_labels": "approval::auto-approved,release::executing", "remove_labels": "approval::pending" }',
            "options": {"timeout": 10000},
        }, pat_creds))
    if "触发执行器" not in names:
        w["nodes"].append(_http_node("e89-w08-fire", "触发执行器", [2580, 100], {
            "method": "POST",
            "url": "http://192.168.10.10:5678/webhook/gitlab-release-approval",
            "sendHeaders": True,
            "headerParameters": {"parameters": [{"name": "X-Gitlab-Event", "value": "Note Hook"}]},
            "sendBody": True, "specifyBody": "json",
            "jsonBody": ('={{ JSON.stringify({ object_kind: "note", '
                         'user: { username: "wf-08", name: "wf-08 自动放行" }, '
                         'project: { id: 3 }, '
                         'object_attributes: { note: "/wb-approve", noteable_type: "Issue", action: "create", system: false }, '
                         'issue: { iid: $(\'解析动作目标\').first().json.cardIid } }) }}'),
            "options": {"timeout": 10000},
        }, hook_creds))
    if "一键审批" not in names:
        w["nodes"].append({
            "parameters": {"httpMethod": "GET", "path": "wb-approval-click",
                           "responseMode": "onReceived", "options": {}},
            "webhookId": "e89-w08-click-hook",
            "id": "e89-w08-click-hook", "name": "一键审批",
            "type": "n8n-nodes-base.webhook", "typeVersion": 2, "position": [240, 1100],
        })
    if "校验点击" not in names:
        w["nodes"].append({"parameters": {"mode": "runOnceForAllItems",
                                          "jsCode": CLICK_CHECK08.replace("%TOKEN%", CLICK_TOKEN)},
                           "id": "e89-w08-click-check", "name": "校验点击",
                           "type": "n8n-nodes-base.code", "typeVersion": 2, "position": [460, 1100]})
    if "点击投递执行器" not in names:
        w["nodes"].append(_http_node("e89-w08-click-fire", "点击投递执行器", [680, 1100], {
            "method": "POST",
            "url": "http://192.168.10.10:5678/webhook/gitlab-release-approval",
            "sendHeaders": True,
            "headerParameters": {"parameters": [{"name": "X-Gitlab-Event", "value": "Note Hook"}]},
            "sendBody": True, "specifyBody": "json",
            "jsonBody": "={{ JSON.stringify($json.body) }}",
            "options": {"timeout": 10000},
        }, hook_creds))
    # ---- 接线 ----
    conns = w["connections"]
    # 主链改道：建审批工单 → 写一键链接（原直连 挂起 30 分钟）
    conns["建审批工单"] = {"main": [[{"node": "写一键链接", "type": "main", "index": 0}]]}
    conns["写一键链接"] = {"main": [[{"node": "解析动作目标", "type": "main", "index": 0}]]}
    conns["解析动作目标"] = {"main": [[{"node": "是 MR 动作?", "type": "main", "index": 0}]]}
    conns["是 MR 动作?"] = {"main": [
        [{"node": "查 MR 详情", "type": "main", "index": 0}],
        [{"node": "挂起 30 分钟", "type": "main", "index": 0}],
    ]}
    conns["查 MR 详情"] = {"main": [[{"node": "查 MR 流水线", "type": "main", "index": 0}]]}
    conns["查 MR 流水线"] = {"main": [[{"node": "判自动放行", "type": "main", "index": 0}]]}
    conns["判自动放行"] = {"main": [[{"node": "自动放行?", "type": "main", "index": 0}]]}
    conns["自动放行?"] = {"main": [
        [{"node": "置自动放行", "type": "main", "index": 0}],
        [{"node": "挂起 30 分钟", "type": "main", "index": 0}],
    ]}
    conns["置自动放行"] = {"main": [[{"node": "触发执行器", "type": "main", "index": 0}]]}
    conns["一键审批"] = {"main": [[{"node": "校验点击", "type": "main", "index": 0}]]}
    conns["校验点击"] = {"main": [[{"node": "点击投递执行器", "type": "main", "index": 0}]]}

    def expect(aw):
        conns_ok = json.dumps(aw.get("connections", {}), ensure_ascii=False).count("挂起 30 分钟") >= 3
        blob = json.dumps(aw.get("nodes", []), ensure_ascii=False)
        return "判自动放行" in blob and "wb-approval-click" in blob and conns_ok
    ok = save(wid, w, "wf08", expect)
    print("wf08:", "OK" if ok else "FAIL")

# ---------------- wf-15: 审批配置探测改读 HITL_MODE ----------------
JUDGE15 = r'''// ★ 审批闸门**由配置驱动**（E89 重构 2026-09-30：CE GitLab 无 /approvals /approval_rules
// 端点（EE 专属）—— 旧探测 GET /projects/:id/approvals 必然 404 ⇒ 永远 fail-safe 走人工）。
// 新判据（高 → 低）：
//   1) 触发方显式 requireApproval —— 最高优先级（一次性覆盖）；
//   2) 项目 CI 变量 HITL_MODE：'auto' ⇒ 全自动合并；'manual' ⇒ 人工审批；
//   3) 未设/读不到 ⇒ fail-safe 人工（不确定就不放权）。
const b = $('归一化参数').first().json;
let hitlMode = null, probeNote = '';
try {
  const rows = $('查审批配置').all().map(i => i.json);
  const hit = rows.find(v => v && v.key === 'HITL_MODE');
  if (hit) hitlMode = String(hit.value || '').trim().toLowerCase();
  else probeNote = '项目变量无 HITL_MODE（共 ' + rows.length + ' 项）';
} catch (e) { probeNote = '读变量抛错：' + e.message; }
const explicit = (b.requireApproval === null || b.requireApproval === undefined) ? null : !!b.requireApproval;
let needHitl, why;
if (explicit !== null) {
  needHitl = explicit;
  why = '触发方显式指定 requireApproval=' + explicit;
} else if (hitlMode === 'auto') {
  needHitl = false;
  why = 'HITL_MODE=auto ⇒ 晋升合并全自动（merged by svc-release，不建审批卡）';
} else if (hitlMode === 'manual') {
  needHitl = true;
  why = 'HITL_MODE=manual ⇒ 保留人工审批';
} else {
  needHitl = true;
  why = 'fail-safe：HITL_MODE 未设（' + (probeNote || '未设') + '）⇒ 保留人工审批';
}
return [{ json: { needHitl, why, hitlMode, explicitOverride: explicit } }];
'''

def do_wf15():
    wid = "M7NQJ0Yrrsq39Zv9"
    w = load_and_backup("e89wf15", wid)
    set_node(w["nodes"], "查审批配置",
             url="=%s/api/v4/projects/{{ $('归一化参数').first().json.gitlabProjectId }}/variables" % GL,
             options={"response": {"response": {"neverError": True}}, "timeout": 30000})
    set_node(w["nodes"], "判审批配置", jsCode=JUDGE15)
    def expect(aw):
        ns = {n["name"]: n for n in aw.get("nodes", [])}
        url_ok = "/variables" in ns["查审批配置"]["parameters"].get("url", "")
        code_ok = "HITL_MODE" in ns["判审批配置"]["parameters"].get("jsCode", "")
        return url_ok and code_ok
    ok = save(wid, w, "wf15", expect)
    print("wf15:", "OK" if ok else "FAIL")

if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "wf15":
        do_wf15()
    elif cmd == "wf13":
        do_wf13()
    elif cmd == "wf12":
        do_wf12()
    elif cmd == "wf08":
        do_wf08()
    else:
        print(__doc__)
