#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""ci_lint.py — devops-infra 静态门禁（纯标准库，零外部依赖）

三档门禁（逐级包含：test ⊃ dev，prod ⊃ test）
--------------------------------------------
  dev  : 语法关 —— 行尾 / YAML / JSON / Python / Shell / PowerShell
  test : 语法关 + 治理关 —— 敏感信息 / 角色目录 schema / 目录↔文档一致性 / 必需文件
  prod : 治理关 + 严格关 —— 文档相对链接；且**非 soft 的 WARNING 升级为 FAILURE**

这样三级晋升里每一级都有独立且有意义的门禁，而不是三级跑同一套东西。

用法
----
  python3 scripts/tools/ci_lint.py --tier dev
  python3 scripts/tools/ci_lint.py --tier prod --report ci-lint-report.txt
  python3 scripts/tools/ci_lint.py --fingerprint '某个口令' --label '来源说明'

四条刻意的设计（都来自踩过的坑）
--------------------------------
1) **探测式升级**：共享底座 base-ubuntu-22.04 目前没有 pyyaml / pip。有 pyyaml 时
   本脚本做**完整** YAML 解析；没有时退化为结构校验（制表符 / 引号 / 括号）并打一条
   soft WARNING。将来底座装上 python3-yaml，门禁强度自动提高，无需改本文件。
   （CNB 侧 .cnb.yml 用 python:3.12 + pip install pyyaml 做完整解析 ⇒ 两侧互补。）
2) **只报位置、不回显内容**：敏感信息命中一律只输出「文件:行号 + 规则名」。
   门禁自己把握把口令写进 job 日志，比不扫更糟。
3) **口令指纹**：已存在的口令只以 `SHA-256 前 16 位 + 长度` 入库
   （config/ci-lint-secret-fingerprints.txt），于是同一口令一旦出现在**新位置**也能
   立刻发现，而脚本与配置里都不留明文。
4) **soft 分级**：存量债务（既有的口令类命中、无 pwsh 导致的降级）标为 soft，
   在 prod 档也**不**升级为失败 —— 门禁对「本次变更引入的问题」硬挡，对「历史欠账」
   只做可见化。否则第一版门禁会因存量而永久红，反而没人看。
"""

import argparse
import ast
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

try:
    import yaml as _yaml          # type: ignore
    HAVE_PYYAML = True
except ImportError:
    _yaml = None
    HAVE_PYYAML = False

# --------------------------------------------------------------------------- 常量

HERE = os.path.dirname(os.path.abspath(__file__))
REPO_DEFAULT = os.path.dirname(os.path.dirname(HERE))
FINGERPRINT_FILE = "config/ci-lint-secret-fingerprints.txt"
BASELINE_FILE = "config/ci-lint-secret-baseline.txt"

YAML_EXTS = (".yml", ".yaml")
JSON_EXTS = (".json",)
PY_EXTS = (".py",)
SH_EXTS = (".sh",)
PS_EXTS = (".ps1",)
#: 应当以 LF 结束行的扩展名。CRLF 三宗罪：
#:   ① shell shebang 后带 \r ⇒ bad interpreter
#:   ② Dockerfile `RUN ... \` 续行尾部带 \r ⇒ buildkit 解析异常
#:   ③ 混入 CRLF 会让 git 把整份文件判为二进制(-text) ⇒ **无法 diff、无法合并**
EOL_EXTS = (".sh", ".py", ".yml", ".yaml", ".json", ".md", ".ps1",
            # 配置模板部署到 Linux（.env.example → .env、runner-config.toml.example →
            # config.toml），索引若混入 CRLF 会让拷过去的凭据值尾部带 \r，故纳入检查。
            ".example", ".template", ".cmd")

#: Windows PowerShell 5.1 只有在文件为 **UTF-8 with BOM** 时才正确解析非 ASCII ——
#: 无 BOM 的 .ps1 里，中文注释与中文字符串会被按 ANSI 代码页解出乱码。
#: 这是 OPS-GUIDE §6.2 的脚本铁律，但**长期没有 enforcement**：2026-09-25 普查发现
#: 5 个 .ps1 缺 BOM（含现役的 wsl2/optional-autostart/watchdog.ps1，含 396 个非 ASCII 字节）。
#: 规则没有检查就等于没有规则，故补成硬 FAIL（不是 WARN —— BOM 缺失是确定性缺陷，
#: 不是「历史欠账」）。
BOM = b"\xef\xbb\xbf"

#: 只在本机存在、不入库的路径 —— 文档引用它们不算坏链
LOCAL_ONLY_PREFIXES = (".secrets/", "backups/", "n8n_data/", ".vagrant/", "logs/")
LOCAL_ONLY_RE = re.compile(r"(?:^|/)(?:tmp_[^/]*\.json|[^/]*\.(?:vhdx|vhd|iso|box|log))$")

#: 必需文件 —— 交付物契约。缺任何一个都说明仓被改坏了
REQUIRED_FILES = (
    ".gitlab-ci.yml",
    ".gitattributes",
    ".gitignore",
    "README.md",
    "config/role-identities.yaml",
    # ★ 2026-09-25：原为 config/machines.yml（VirtualBox 世代的 VM 定义），
    #   该文件已随平台换代退役 ⇒ 把它列进「交付物契约」自相矛盾（要求保留一个
    #   已被宣告作废的文件）。换成现役平台真正的契约文件：compose 编排 + runner 模板。
    "wsl2/runner-config.toml.example",
    "docs/OPS-GUIDE.md",
    "docs/EXPERIENCE-LOG.md",
    "docs/README.md",
    "docs/ROLE-IDENTITY-DESIGN.md",
    "scripts/provision-role-identities.py",
    "scripts/verify-role-identities.py",
    "scripts/tools/ci_lint.py",
    "wsl2/docker-compose.yml",
)

#: 角色目录 schema —— access_level 只允许 GitLab 定义的角色值
ALLOWED_ACCESS_LEVELS = {5, 10, 15, 20, 25, 30, 40, 50}

# --- 敏感信息规则 -----------------------------------------------------------
# 硬特征：一定是秘密，命中即失败。
HARD_PATTERNS = (
    ("glpat-token", re.compile(r"glpat-[A-Za-z0-9_\-]{20,}")),
    ("glrt-runner-token", re.compile(r"glrt-[A-Za-z0-9_.\-]{20,}")),
    ("private-key-block", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
)
# URL 内嵌凭据：只有当口令段**像真秘密**时才算硬特征（文档里的 `:TOKEN@` / `:pat@`
# / `${atomPat}@` 都是为了讲清知识点而写的**占位符**，不能当泄漏 —— 这是第一版
# 会踩的假阳性坑）。
URL_CRED_RE = re.compile(r"://[^/\s:]+:([^/@\s]{6,})@")
PLACEHOLDER_RE = re.compile(
    r"(?i)token|pat|password|passwd|pwd|secret|xxx|yyy|redacted|replace|placeholder"
    r"|example|sample|user|username|your|<|\{|\$|此|见 |用户名")

# 软特征：疑似口令，但可能是示例/占位/存量 —— 只报不挡（除命中指纹外）。
SOFT_PATTERNS = (
    ("soft-cred-kv", re.compile(
        r"""(?i)\b(?:pass(?:word|wd)?|secret|token|api[_-]?key)\b\s*[:=]\s*['"][^'"\n]{6,}['"]""")),
    ("soft-cred-shell", re.compile(
        r"""(?im)^\s*(?:export\s+|local\s+|readonly\s+)?[A-Z0-9_]*(?:PASSWORD|PASSWD|ROOT_PW|SECRET|TOKEN|API_KEY)\s*=\s*['"]?[^\s'"#]{6,}""")),
    ("soft-cred-doc", re.compile(r"""(?i)(?:密码|口令|password|pwd)[^\n]{0,24}?`([^`\n]{6,})`""")),
)

#: 指纹滑动窗口的候选字符集（口令通常落在这个字符集里）
TOKEN_RUN_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9@#$%^&*!_+.=?:;-]{7,}")

# 跳过扫描的扩展名（二进制/图片/大文件）
SKIP_SCAN_EXTS = (".png", ".jpg", ".jpeg", ".gif", ".ico", ".svgz", ".whl", ".gz", ".zip")

SECTION_ORDER = (
    "行尾", "YAML", "JSON", "Python", "Shell", "PowerShell",
    "敏感信息", "角色目录", "一致性", "完整性", "文档链接", "文档索引",
)
TIER_SECTIONS = {
    "dev": ("行尾", "YAML", "JSON", "Python", "Shell", "PowerShell"),
    "test": ("行尾", "YAML", "JSON", "Python", "Shell", "PowerShell",
             "敏感信息", "角色目录", "一致性", "完整性", "文档索引"),
    "prod": SECTION_ORDER,
}


# --------------------------------------------------------------------------- 基础设施

def git(repo, args):
    """执行 git 命令，失败返回空串（不抛异常）。"""
    try:
        p = subprocess.run(["git", "-C", repo] + args,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        if p.returncode != 0:
            return ""
        return p.stdout.decode("utf-8", "replace")
    except OSError:
        return ""


def sha16(text):
    return hashlib.sha256(text.encode("utf-8", "replace")).hexdigest()[:16]


class Report(object):
    def __init__(self, tier):
        self.tier = tier
        self.strict = (tier == "prod")
        self.rows = []
        self.counts = {"PASS": 0, "WARN": 0, "FAIL": 0, "SKIP": 0}

    def _add(self, section, status, msg):
        self.rows.append((section, status, msg))
        self.counts[status] += 1

    def ok(self, section, msg):
        self._add(section, "PASS", msg)

    def skip(self, section, msg):
        self._add(section, "SKIP", msg)

    def warn(self, section, msg, soft=False):
        """soft=True 的告警在 prod 档也不升级为失败（存量债务 / 降级说明）。"""
        self._add(section, "FAIL" if (self.strict and not soft) else "WARN", msg)

    def fail(self, section, msg):
        self._add(section, "FAIL", msg)

    def render(self, sections):
        out = []
        out.append("=" * 72)
        out.append("devops-infra 静态门禁  tier=%s%s" % (
            self.tier, "（严格档：非 soft 告警升级为失败）" if self.strict else ""))
        out.append("=" * 72)
        for sec in sections:
            rows = [r for r in self.rows if r[0] == sec]
            if not rows:
                continue
            mark = {"PASS": "OK  ", "WARN": "WARN", "FAIL": "FAIL", "SKIP": "SKIP"}
            bad = [r for r in rows if r[1] in ("FAIL", "WARN")]
            out.append("")
            out.append("【%s】%d 项（问题 %d）" % (sec, len(rows), len(bad)))
            show = bad if bad else rows[:3]
            for _, st, msg in show:
                out.append("  [%s] %s" % (mark[st], msg))
            if not bad and len(rows) > 3:
                out.append("  ...（其余 %d 项均通过）" % (len(rows) - 3))
        out.append("")
        out.append("=" * 72)
        out.append("合计：PASS %d / WARN %d / FAIL %d / SKIP %d" % (
            self.counts["PASS"], self.counts["WARN"],
            self.counts["FAIL"], self.counts["SKIP"]))
        out.append("=" * 72)
        return "\n".join(out)


class Ctx(object):
    def __init__(self, repo, tier):
        self.repo = repo
        self.tier = tier
        raw = git(repo, ["ls-files", "-z"])
        self.files = [f for f in raw.split("\0") if f]
        self.eol = {}
        for line in git(repo, ["ls-files", "--eol"]).splitlines():
            parts = line.split("\t")
            if len(parts) != 2:
                continue
            head = parts[0].split()
            if head:
                self.eol[parts[1]] = head[0]      # 形如 i/lf
        self.tracked = set(self.files)

    def read(self, rel):
        with open(os.path.join(self.repo, rel), "rb") as fh:
            return fh.read().decode("utf-8", "replace")

    def by_ext(self, exts):
        return [f for f in self.files if os.path.splitext(f)[1].lower() in exts]


# --------------------------------------------------------------------------- 检查项

def check_eol(ctx, r):
    sec = "行尾"
    bad = 0
    for rel in ctx.files:
        ext = os.path.splitext(rel)[1].lower()
        if ext not in EOL_EXTS:
            continue
        state = ctx.eol.get(rel, "")
        if not state.startswith("i/"):
            continue
        code = state[2:]
        if code in ("lf", "none"):
            continue
        bad += 1
        if code == "-text":
            r.fail(sec, "%s：索引行尾=%s（混入 CRLF 会被 git 判为二进制 ⇒ 无法 diff/合并）"
                   % (rel, code))
        else:
            r.fail(sec, "%s：索引行尾=%s（应为 lf）" % (rel, code))
    if not bad:
        r.ok(sec, "%d 个文本文件索引行尾均为 LF" % len(
            [f for f in ctx.files if os.path.splitext(f)[1].lower() in EOL_EXTS]))


def _balanced(text, pairs=None):
    """返回 (引号问题列表, 括号问题列表)。忽略整行注释。"""
    quote_problems, bracket_problems = [], []
    for idx, raw in enumerate(text.splitlines(), 1):
        line = raw
        if line.lstrip().startswith("#"):
            continue
        # 去掉行内注释（简化：不在引号内的 #）
        out, in_s, in_d = [], False, False
        i = 0
        while i < len(line):
            c = line[i]
            if c == "'" and not in_d:
                in_s = not in_s
            elif c == '"' and not in_s:
                in_d = not in_d
            elif c == "#" and not in_s and not in_d:
                break
            out.append(c)
            i += 1
        body = "".join(out)
        if body.count("'") % 2 or body.count('"') % 2:
            quote_problems.append(idx)
        for o, c in (("(", ")"), ("[", "]"), ("{", "}")):
            if body.count(o) != body.count(c):
                bracket_problems.append((idx, o + c))
    return quote_problems, bracket_problems


def check_yaml(ctx, r):
    sec = "YAML"
    files = ctx.by_ext(YAML_EXTS)
    if not files:
        r.skip(sec, "无 YAML 文件")
        return
    if not HAVE_PYYAML:
        r.warn(sec, "环境无 pyyaml ⇒ 仅做结构校验（制表符/引号/括号）；"
                    "底座装上 python3-yaml 后自动升级为完整解析", soft=True)
    for rel in files:
        text = ctx.read(rel)
        if HAVE_PYYAML:
            try:
                _yaml.safe_load(text)
                r.ok(sec, "%s 解析通过（完整解析）" % rel)
            except Exception as exc:                     # noqa: BLE001
                r.fail(sec, "%s YAML 解析失败：%s" % (rel, str(exc).splitlines()[0]))
            continue
        problems = []
        for idx, raw in enumerate(text.splitlines(), 1):
            head = raw[:len(raw) - len(raw.lstrip(" \t"))]
            if "\t" in head:
                problems.append("%d:制表符缩进" % idx)
        q, b = _balanced(text)
        problems += ["%d:引号未配平" % i for i in q]
        problems += ["%d:括号%s未配平" % (i, p) for i, p in b]
        if problems:
            r.fail(sec, "%s 结构问题：%s" % (rel, "；".join(problems[:6])))
        else:
            r.ok(sec, "%s 结构校验通过" % rel)


def _json_strip_comments(_text):
    return _text


def check_json(ctx, r):
    sec = "JSON"
    files = ctx.by_ext(JSON_EXTS)
    if not files:
        r.skip(sec, "无 JSON 文件")
        return
    for rel in files:
        try:
            json.loads(ctx.read(rel))
            r.ok(sec, "%s 解析通过" % rel)
        except Exception as exc:                         # noqa: BLE001
            r.fail(sec, "%s JSON 解析失败：%s" % (rel, str(exc).splitlines()[0]))


def check_python(ctx, r):
    sec = "Python"
    files = ctx.by_ext(PY_EXTS)
    if not files:
        r.skip(sec, "无 Python 文件")
        return
    for rel in files:
        try:
            ast.parse(ctx.read(rel).encode("utf-8"), filename=rel)
            r.ok(sec, "%s 语法通过" % rel)
        except SyntaxError as exc:
            r.fail(sec, "%s 语法错误：第 %s 行 %s" % (rel, exc.lineno, exc.msg))
        except Exception as exc:                         # noqa: BLE001
            r.fail(sec, "%s 无法解析：%s" % (rel, exc))


def check_shell(ctx, r):
    sec = "Shell"
    files = ctx.by_ext(SH_EXTS)
    if not files:
        r.skip(sec, "无 Shell 文件")
        return
    if not _has("bash"):
        r.warn(sec, "环境无 bash ⇒ 跳过 shell 语法检查", soft=True)
        return
    # ★ 对「归一化后的副本」跑 bash -n，而不是直接对工作区文件跑。
    #   原因：本仓 .gitattributes 声明 `*.sh text eol=lf`，提交进索引的 blob 必为 LF；
    #   但 Windows 本地工作区常因 core.autocrlf / 脚本写入而残留 CRLF，且 git status
    #   仍显示干净（clean filter 会归一化）⇒ 直接对工作区跑会得到 `$'do\r'` 这类
    #   **只在本地出现**的假失败（本次实测 8 个 provisioning/wsl2 脚本中招），而 CI
    #   是绿的。判据必须与 CI 对齐，否则「本地红 / CI 绿」最难排查。
    #   blob 里真的带 CRLF 的情形由「行尾」检查负责（索引 eol 非 lf 即 FAIL），不重叠。
    # ★ 传「裸文件名 + cwd」而非绝对路径：Windows 上 MSYS 版 bash 会把 E:\... 的
    #   反斜杠吞掉变成 E:datagitCode... 从而报 No such file or directory。
    tmpdir = tempfile.mkdtemp(prefix="ci-lint-sh-")
    try:
        target = os.path.join(tmpdir, "check.sh")
        for rel in files:
            with open(os.path.join(ctx.repo, rel), "rb") as fh:
                norm = fh.read().replace(b"\r\n", b"\n")
            with open(target, "wb") as fh:
                fh.write(norm)
            p = subprocess.run(["bash", "-n", "check.sh"], cwd=tmpdir,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            if p.returncode == 0:
                r.ok(sec, "%s 语法通过" % rel)
            else:
                first = p.stdout.decode("utf-8", "replace").strip().splitlines()
                r.fail(sec, "%s 语法错误：%s" % (rel, first[0] if first else "bash -n 失败"))
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)


def _has(tool):
    """工具探测。优先 shutil.which（能处理 Windows 的 .exe / PATHEXT），
    再退回手工扫 PATH —— 在 Git Bash 里跑时 PATH 是 POSIX 风格（/usr/bin），
    Windows 版 Python 直接拼不出来，故两条路都要留。"""
    if shutil.which(tool):
        return True
    for d in os.environ.get("PATH", "").split(os.pathsep):
        for name in (tool, tool + ".exe", tool + ".cmd"):
            cand = os.path.join(d, name)
            if os.path.isfile(cand):
                return True
    return False


def _ps_structural(text):
    """PowerShell 结构校验（无 pwsh 时的降级方案）。

    只做保守判定：先剔除 here-string / 块注释 / 字符串字面量，再数括号。
    宁可漏报也不误报 —— 本项为 soft，不计入失败。
    """
    body = re.sub(r"@\"\r?\n.*?\r?\n\"@", "", text, flags=re.S)
    body = re.sub(r"@'\r?\n.*?\r?\n'@", "", body, flags=re.S)
    body = re.sub(r"<#.*?#>", "", body, flags=re.S)
    body = re.sub(r"'(?:[^']|'')*'", "''", body)
    body = re.sub(r"\"(?:[^\"`]|`.)*\"", '""', body)
    body = "\n".join(line.split("#")[0] for line in body.splitlines())
    problems = []
    for o, c in (("{", "}"), ("(", ")"), ("[", "]")):
        if body.count(o) != body.count(c):
            problems.append("%s%s 不配平(%d/%d)" % (o, c, body.count(o), body.count(c)))
    return problems


def check_powershell(ctx, r):
    sec = "PowerShell"
    files = ctx.by_ext(PS_EXTS)
    if not files:
        r.skip(sec, "无 PowerShell 文件")
        return
    # ★ BOM 关（硬规则，与解析器无关，故放在 pwsh 分支之前）
    #   判据只看头 3 字节，不受 pwsh 是否可用影响 —— 保证 CI（无 pwsh）也能拦住。
    nobom = []
    for rel in files:
        try:
            with open(os.path.join(ctx.repo, rel), "rb") as fh:
                data = fh.read()
        except OSError:
            continue
        if data[:3] == BOM:
            continue
        # 纯 ASCII 文件无 BOM 也安全：PS 5.1 仅在处理非 ASCII 字节时才需要 BOM
        # 才能正确解析（见上方设计注释「BOM 或 ASCII-only」）。故仅「含非 ASCII 且无
        # BOM」才判缺陷；纯 ASCII 文件即使缺 BOM 也予以放行，避免误伤。
        if all(b < 128 for b in data):
            continue
        nobom.append(rel)
    if nobom:
        r.fail(sec, "%d 个 .ps1 缺 UTF-8 BOM（PS 5.1 下中文会变乱码）：%s"
               % (len(nobom), ", ".join(sorted(nobom))))
    else:
        r.ok(sec, "%d 个 .ps1 均带 UTF-8 BOM" % len(files))
    if _has("pwsh"):
        for rel in files:
            cmd = ("$e=$null;[void][System.Management.Automation.Language.Parser]"
                   "::ParseFile('%s',[ref]$null,[ref]$e);"
                   "if($e.Count){$e|%%{Write-Output $_.Message};exit 1}"
                   % os.path.join(ctx.repo, rel).replace("'", "''"))
            p = subprocess.run(["pwsh", "-NoProfile", "-NonInteractive", "-Command", cmd],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            if p.returncode == 0:
                r.ok(sec, "%s 解析通过（pwsh）" % rel)
            else:
                msg = p.stdout.decode("utf-8", "replace").strip().splitlines()
                r.fail(sec, "%s 解析失败：%s" % (rel, msg[0] if msg else "pwsh 报错"))
        return
    r.warn(sec, "环境无 pwsh ⇒ %d 个 .ps1 仅做结构校验（括号配平），"
                "真实解析待共享底座补 base-powershell 镜像" % len(files), soft=True)
    bad = 0
    for rel in files:
        problems = _ps_structural(ctx.read(rel))
        if problems:
            bad += 1
            r.warn(sec, "%s 结构可疑：%s" % (rel, "；".join(problems)), soft=True)
    if not bad:
        r.ok(sec, "%d 个 .ps1 结构校验通过" % len(files))


def load_fingerprints(ctx):
    """读口令指纹：`<sha256前16位> <长度> <说明>`（只存哈希，不留明文）。"""
    path = os.path.join(ctx.repo, FINGERPRINT_FILE)
    items = []
    if not os.path.isfile(path):
        return items
    for raw in open(path, encoding="utf-8").read().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 2)
        if len(parts) < 2 or not parts[1].isdigit():
            continue
        items.append((parts[0].lower(), int(parts[1]), parts[2] if len(parts) > 2 else ""))
    return items


def load_baseline(ctx):
    """读存量明文接受清单（棘轮）：`<仓库相对路径> <sha256 前 16 位>`。

    只冻结**已知位置**：同一口令出现在新文件/新行一律 FAIL。
    每修掉一处就删掉对应行；清单删空即代表本仓无明文口令存量。
    """
    path = os.path.join(ctx.repo, BASELINE_FILE)
    out = set()
    if not os.path.isfile(path):
        return out
    for raw in open(path, encoding="utf-8").read().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) >= 2:
            out.add((parts[0], parts[1].lower()))
    return out


def _looks_real_secret(value):
    if PLACEHOLDER_RE.search(value):
        return False
    if value.startswith(("glpat-", "glrt-", "gldt-")):
        return True
    if len(value) < 18:
        return False
    has_u = any(c.isupper() for c in value)
    has_l = any(c.islower() for c in value)
    has_d = any(c.isdigit() for c in value)
    return has_u and has_l and has_d


def check_secrets(ctx, r, collect=None):
    sec = "敏感信息"
    fingerprints = load_fingerprints(ctx)
    hard, soft, fp_hits = [], [], []
    scanned = 0
    for rel in ctx.files:
        if rel.startswith(".secrets/") or rel in (FINGERPRINT_FILE, BASELINE_FILE):
            continue
        if os.path.splitext(rel)[1].lower() in SKIP_SCAN_EXTS:
            continue
        try:
            text = ctx.read(rel)
        except OSError:
            continue
        scanned += 1
        for idx, line in enumerate(text.splitlines(), 1):
            if len(line) > 4000:
                continue
            for name, rx in HARD_PATTERNS:
                if rx.search(line):
                    hard.append((rel, idx, name))
            m = URL_CRED_RE.search(line)
            if m:
                hard.append((rel, idx, "credential-in-url")) if _looks_real_secret(m.group(1)) \
                    else soft.append((rel, idx, "credential-in-url(占位符)"))
            for name, rx in SOFT_PATTERNS:
                if rx.search(line):
                    soft.append((rel, idx, name))
            if fingerprints:
                for run in TOKEN_RUN_RE.finditer(line):
                    s = run.group(0)
                    for dig, ln, label in fingerprints:
                        if len(s) < ln:
                            continue
                        for off in range(0, len(s) - ln + 1):
                            if sha16(s[off:off + ln]) == dig:
                                fp_hits.append((rel, idx, dig, label))
                                break
                        else:
                            continue
                        break

    if collect is not None:
        collect.extend(fp_hits)

    if not fingerprints:
        r.warn(sec, "未找到 %s ⇒ 口令指纹比对关闭" % FINGERPRINT_FILE, soft=True)
    for rel, idx, name in hard:
        r.fail(sec, "%s:%d 硬特征命中 [%s]（内容不回显）" % (rel, idx, name))

    # 指纹命中走「棘轮」：存量位置（基线内）只报不挡，新位置一律 FAIL。
    # 全硬挡会因历史欠账让门禁永久红，全软挡又会失去「堵住扩散」的意义 ——
    # 两者都会让门禁失去公信力，故取棘轮。
    baseline = load_baseline(ctx)
    used = set()
    for rel, idx, dig, label in fp_hits:
        if (rel, dig) in baseline:
            used.add((rel, dig))
            r.warn(sec, "%s:%d 命中已登记**存量**明文 [%s]（棘轮已冻结该位置；"
                        "修掉后请从 %s 删掉对应行）"
                   % (rel, idx, label or "未命名", BASELINE_FILE), soft=True)
        else:
            r.fail(sec, "%s:%d 命中口令指纹 [%s] 且**不在**存量清单中（内容不回显）"
                   % (rel, idx, label or "未命名"))
    for rel, dig in sorted(baseline - used):
        r.warn(sec, "存量清单条目已失效（%s %s）⇒ 请从 %s 删除该行，让棘轮收紧"
               % (rel, dig, BASELINE_FILE), soft=True)

    seen = set()
    for rel, idx, name in soft:
        if (rel, name) in seen:
            continue
        seen.add((rel, name))
        r.warn(sec, "%s:%d 疑似口令 [%s]（只报不挡；存量债务见 %s）"
               % (rel, idx, name, BASELINE_FILE), soft=True)
    if not hard and not fp_hits and not soft:
        r.ok(sec, "%d 个文件扫描：无硬特征、无指纹命中、无疑似口令" % scanned)
    else:
        r.ok(sec, "共扫 %d 文件：硬特征 %d 处、指纹命中 %d 处（存量 %d / 新增 %d）、疑似 %d 处"
             % (scanned, len(hard), len(fp_hits), len(used),
                len(fp_hits) - len(used), len(seen)))


def _strip_comment(s):
    """剥离 YAML 行内注释：只把「行首或空白后」的 # 当注释，
    且在单/双引号内一律不当注释（值里本来就可能有 #）。"""
    out, in_s, in_d = [], False, False
    for i, c in enumerate(s):
        if c == "'" and not in_d:
            in_s = not in_s
        elif c == '"' and not in_s:
            in_d = not in_d
        elif c == "#" and not in_s and not in_d and (i == 0 or s[i - 1] in " \t"):
            break
        out.append(c)
    return "".join(out).strip()


def check_role_catalog(ctx, r):
    sec = "角色目录"
    rel = "config/role-identities.yaml"
    if rel not in ctx.tracked:
        r.fail(sec, "缺少 %s" % rel)
        return
    text = ctx.read(rel)
    roles = []
    cur = None
    for raw in text.splitlines():
        # ★ 必须先剥行内注释：目录里 `access_level: 15   # Planner —— …` 这种写法
        #   会被朴素正则连注释一起吃进去，导致「非数字」误报（本门禁第一版就中了）。
        s = _strip_comment(raw.strip())
        m = re.match(r"^-\s*key:\s*(\S+)", s)
        if m:
            cur = {"key": m.group(1)}
            roles.append(cur)
            continue
        if cur is None:
            continue
        m = re.match(r"^([a-z_]+):\s*(.*)$", s)
        if m:
            cur[m.group(1)] = m.group(2).strip()
    if not roles:
        r.fail(sec, "解析不出任何 role（期望 `- key: <角色>` 结构）")
        return
    for role in roles:
        key = role.get("key", "?")
        missing = [f for f in ("username", "access_level", "scopes", "purpose")
                   if not role.get(f)]
        if missing:
            r.fail(sec, "角色 %s 缺少字段：%s" % (key, ",".join(missing)))
            continue
        if not re.match(r"^\d+$", role["access_level"]):
            r.fail(sec, "角色 %s 的 access_level 非数字：%s" % (key, role["access_level"]))
            continue
        lv = int(role["access_level"])
        if lv not in ALLOWED_ACCESS_LEVELS:
            r.fail(sec, "角色 %s 的 access_level=%d 不是 GitLab 合法等级（%s）"
                   % (key, lv, sorted(ALLOWED_ACCESS_LEVELS)))
        if not role["username"].startswith("svc-"):
            r.fail(sec, "角色 %s 的 username=%s 未遵循 svc-* 命名约定" % (key, role["username"]))
    r.ok(sec, "%d 个角色字段完整、等级合法、命名合规" % len(roles))


def check_consistency(ctx, r):
    sec = "一致性"
    doc = "docs/ROLE-IDENTITY-DESIGN.md"
    if doc not in ctx.tracked:
        r.fail(sec, "缺少 %s（角色目录的对外说明必须存在）" % doc)
        return
    cat = set(re.findall(r"username:\s*(svc-[a-z0-9-]+)",
                         ctx.read("config/role-identities.yaml")))
    docv = set(re.findall(r"svc-[a-z0-9-]+", ctx.read(doc)))
    # 文档里可能出现 design 中的示例用户名，只比较「目录里的用户名」是否都在文档出现
    missing = sorted(cat - docv)
    extra = sorted(docv - cat)
    if missing:
        r.fail(sec, "%s 未覆盖角色目录中的身份：%s" % (doc, ",".join(missing)))
    if extra:
        r.warn(sec, "%s 出现目录外的身份名：%s" % (doc, ",".join(extra)), soft=True)
    if not missing:
        r.ok(sec, "角色目录 %d 个身份与设计文档一致" % len(cat))

    # 档案类文档的条目编号唯一性 —— 追加条目时最容易撞号（本人第一版就把新条目
    # 写成 E41，而 E41 早已存在）。判据精确（纯编号比对），无误报风险。
    for rel, rx in (("docs/EXPERIENCE-LOG.md",
                     re.compile(r"^#{2,3}\s*E(\d+)\b", re.M)),
                    ("docs/OPS-GUIDE.md",
                     re.compile(r"^#{2,4}\s*(4\.\d+)\b", re.M))):
        if rel not in ctx.tracked:
            continue
        nums = rx.findall(ctx.read(rel))
        dupes = sorted(set(n for n in nums if nums.count(n) > 1))
        if dupes:
            r.warn(sec, "%s 存在重复条目编号：%s（新增条目请取下一个空闲号）"
                   % (rel, ", ".join(dupes)), soft=True)
        else:
            r.ok(sec, "%s 条目编号 %d 个，无重复" % (rel, len(nums)))


def check_integrity(ctx, r):
    sec = "完整性"
    missing = [f for f in REQUIRED_FILES if f not in ctx.tracked]
    if missing:
        for f in missing:
            r.fail(sec, "必需文件缺失：%s" % f)
    else:
        r.ok(sec, "%d 个必需文件齐备" % len(REQUIRED_FILES))
    gi = ctx.read(".gitignore") if ".gitignore" in ctx.tracked else ""
    if ".secrets/" in gi:
        r.ok(sec, ".gitignore 覆盖 .secrets/")
    else:
        r.fail(sec, ".gitignore 未覆盖 .secrets/ —— 令牌可能被提交")
    for rel in ctx.tracked:
        if rel.startswith(".secrets/"):
            r.fail(sec, "敏感目录被纳入了版本控制：%s" % rel)


def check_doc_links(ctx, r):
    sec = "文档链接"
    files = [f for f in ctx.files if f.lower().endswith(".md")]
    broken, soft, checked = [], [], 0
    # ★★ 目录链接的判据必须**只依赖 git 追踪状态**，不能用 os.path.isdir。
    #   2026-09-25 事故：第一版用 `os.path.isdir(repo/norm)` 豁免目录链接，于是
    #   `[.secrets](.secrets)` 在**本机**因目录存在而通过，在 **CI** 因 `.secrets/`
    #   被 gitignore（工作区里不存在）而 FAIL —— 又是一例「本地绿 / CI 红」。
    #   正确做法：从 ctx.tracked 反推全部祖先目录，两个环境算出来的集合完全相同。
    tracked_dirs = set()
    for f in ctx.tracked:
        d = os.path.dirname(f)
        while d and d not in (".", "/"):
            tracked_dirs.add(d)
            d = os.path.dirname(d)
    # ★ 只取「第一个非空白 token」而不要求紧跟 ')'：否则 `](path "标题")` 这种带
    #   title 的写法会被整条漏掉（第一版就漏了，实测只查到 4 条链接）。
    link_re = re.compile(r"\]\(\s*<?([^)\s>]+)")
    # ★★ 按 markdown 语义**剔除代码**后再找链接：代码块 / 行内代码里的 `[x](y)` 是
    #   **字面文本**，不是链接。2026-09-25 事故：文档里为了讲解「门禁为什么会误判」
    #   写了行内代码 `` `[.secrets](.secrets)` ``，检查器把它当真链接 ⇒ 自己把自己的
    #   案例判成坏链（FAIL）。检查器必须懂它要检查的语言的基本语义，否则它会惩罚
    #   那些**把问题讲清楚的文档**。
    fenced_re = re.compile(r"^[ \t]*(?:```|~~~).*?^[ \t]*(?:```|~~~)[ \t]*$",
                           re.S | re.M)
    inline_re = re.compile(r"`[^`\n]*`")
    for rel in files:
        base = os.path.dirname(rel)
        text = inline_re.sub("``", fenced_re.sub("\n", ctx.read(rel)))
        for raw in text.splitlines():
            for target in link_re.findall(raw):
                t = target.strip()
                if not t or t.startswith(("http://", "https://", "mailto:", "#", "//")):
                    continue
                t = t.split("#")[0].split("?")[0]
                if not t:
                    continue
                t = t.replace("%20", " ")
                norm = os.path.normpath(os.path.join(base, t)) if not t.startswith("/") else t.lstrip("/")
                norm = norm.replace(os.sep, "/")
                # 本地专属路径：`.secrets` 与 `.secrets/` 等价（补斜杠再比），
                # 否则「少写一个斜杠」就会让本机存在的目录变成 CI 的坏链。
                if (norm.startswith(LOCAL_ONLY_PREFIXES)
                        or (norm + "/").startswith(LOCAL_ONLY_PREFIXES)
                        or LOCAL_ONLY_RE.search(norm)):
                    continue
                checked += 1
                if norm in ctx.tracked or norm in tracked_dirs:
                    continue
                if os.path.exists(os.path.join(ctx.repo, norm)):
                    soft.append((rel, t))
                else:
                    broken.append((rel, t))
    for rel, t in broken[:20]:
        r.fail(sec, "%s 引用了不存在的目标：%s" % (rel, t))
    for rel, t in soft[:10]:
        r.warn(sec, "%s 引用的 %s 存在但未入库（本机文件）" % (rel, t), soft=True)
    if not broken:
        r.ok(sec, "检查 %d 个相对链接，无坏链" % checked)


def check_docs_index(ctx, r):
    """文档索引完整性 —— 防止「写了文档但没人找得到」这类失管。

    动因（2026-09-25 实测）：顶层 `README.md` 停留在三代之前的 VirtualBox/FreeBSD
    栈（标题写 Hyper-V、正文写 VirtualBox、引用的宿主机脚本全是退役栈），而现役 WSL2
    平台的内容散落在 `wsl2/` 与 `docs/` 里，**没有任何索引指过去**。文档不是「没写」，
    是「写了但不可发现」。加一份文档地图是唯一的结构性解法，故做成门禁 —— 光靠人记得
    去更新索引，就是本仓已经翻过的那次车。
    """
    sec = "文档索引"
    index = "docs/README.md"
    if index not in ctx.tracked:
        r.fail(sec, "缺少 %s（文档地图；新增文档的登记处）" % index)
        return
    text = ctx.read(index)
    # 排除各自已有索引的子树：技能文档 → skills/README.md；桥接 per-project → 由 bridge 生成。
    EXCLUDE = ("skills/", "gitlab-workbuddy-bridge/projects/")
    need = sorted(f for f in ctx.files
                  if f.lower().endswith(".md")
                  and f != index
                  and not f.startswith(EXCLUDE))
    # 允许「全路径」或「basename」任一形式登记（同目录文档写 basename 更自然）
    missing = [f for f in need if f not in text and os.path.basename(f) not in text]
    for f in missing[:15]:
        r.fail(sec, "%s 未登记在 %s —— 新增/改名文档必须同步登记，否则无人能找到它"
               % (f, index))
    if not missing:
        r.ok(sec, "%d 份文档全部登记在 %s" % (len(need), index))
    if len(missing) > 15:
        r.fail(sec, "另有 %d 份未登记（只列出前 15 份）" % (len(missing) - 15))


RUNNERS = {
    "行尾": check_eol,
    "YAML": check_yaml,
    "JSON": check_json,
    "Python": check_python,
    "Shell": check_shell,
    "PowerShell": check_powershell,
    "敏感信息": check_secrets,
    "角色目录": check_role_catalog,
    "一致性": check_consistency,
    "完整性": check_integrity,
    "文档链接": check_doc_links,
    "文档索引": check_docs_index,
}


# --------------------------------------------------------------------------- 入口

def main(argv=None):
    ap = argparse.ArgumentParser(description="devops-infra 静态门禁")
    ap.add_argument("--tier", choices=("dev", "test", "prod"), default="dev")
    ap.add_argument("--repo", default=REPO_DEFAULT)
    ap.add_argument("--report", help="把完整报告另存到该路径（CI 制品用）")
    ap.add_argument("--fingerprint", help="打印某个口令的指纹行（不写明文），供人工登记")
    ap.add_argument("--label", default="未命名来源")
    ap.add_argument("--dump-baseline", action="store_true",
                    help="输出当前指纹命中对应的存量清单行（供写入 %s）" % BASELINE_FILE)
    args = ap.parse_args(argv)

    if args.fingerprint:
        value = args.fingerprint
        print("%s %d %s" % (sha16(value), len(value), args.label))
        return 0

    if args.dump_baseline:
        ctx = Ctx(os.path.abspath(args.repo), args.tier)
        bucket = []
        check_secrets(ctx, Report(args.tier), collect=bucket)
        print("# 存量明文接受清单（棘轮）—— 由 `ci_lint.py --dump-baseline` 生成")
        print("# 格式：<仓库相对路径> <sha256 前 16 位>")
        for rel, dig in sorted(set((a, c) for a, _, c, _ in bucket)):
            print("%s %s" % (rel, dig))
        return 0

    repo = os.path.abspath(args.repo)
    ctx = Ctx(repo, args.tier)
    r = Report(args.tier)
    if not ctx.files:
        print("致命：%s 不是 git 工作树（git ls-files 为空）" % repo)
        return 2
    for sec in TIER_SECTIONS[args.tier]:
        RUNNERS[sec](ctx, r)
    text = r.render(TIER_SECTIONS[args.tier])
    print(text)
    if args.report:
        try:
            with open(args.report, "w", encoding="utf-8") as fh:
                fh.write(text + "\n")
        except OSError as exc:
            print("WARN: 写报告失败：%s" % exc)
    return 1 if r.counts["FAIL"] else 0


if __name__ == "__main__":
    sys.exit(main())
