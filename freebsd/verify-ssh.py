#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
控制端（Windows）验证 FreeBSD 主机 SSH 可用性与安全基线。

用途：在目标机跑完 `sh 00-bootstrap.sh user sshd` 后，从控制端一键验收：
  1) iyxsh 可用 ed25519 私钥登录（期望：成功）
  2) root 口令登录被拒（期望：失败 —— 证明已加固）
  3) iyxsh 能免密提权（doas/sudo）
  4) 采集主机规格（CPU/内存/磁盘/ZFS/pkg ABI）供后续容量规划

用法：
    python freebsd/verify-ssh.py                # 全跑
    python freebsd/verify-ssh.py --host 192.168.10.9
    python freebsd/verify-ssh.py --specs        # 只采集规格

依赖：paramiko（managed venv）
    C:/Users/pc/.workbuddy/binaries/python/envs/default/Scripts/python.exe
"""
import argparse
import os
import sys

try:
    import paramiko
except ImportError:
    sys.exit("需要 paramiko：pip install paramiko")

HOST = "192.168.10.9"
USER = "iyxsh"
KEY = os.path.expanduser("~/.ssh/id_ed25519_freebsd_iyxsh")

# 旧 root 口令**绝不落盘**（本仓会镜像到 atomgit/cnb 等公开端）。
# 仅在需要验证「root 登录已被拒绝」时由环境变量临时提供：
#     FBSD_OLD_ROOT_PASS=xxxx python freebsd/verify-ssh.py
OLD_ROOT_PASS = os.environ.get("FBSD_OLD_ROOT_PASS", "")


def _key():
    p = paramiko.Ed25519Key.from_private_key_file(KEY)
    return p


def _connect(user, password=None, pkey=None, timeout=12):
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    c.connect(HOST, username=user, password=password, pkey=pkey,
              timeout=timeout, allow_agent=False, look_for_keys=False)
    return c


def sh(c, cmd, timeout=40):
    i, o, e = c.exec_command(cmd, timeout=timeout)
    return (o.read().decode("utf-8", "replace").strip(),
            e.read().decode("utf-8", "replace").strip())


def check_login_iyxsh():
    print("[1] iyxsh 公钥登录")
    if not os.path.exists(KEY):
        print(f"    FAIL 私钥不存在: {KEY}")
        return None
    try:
        c = _connect(USER, pkey=_key())
        out, _ = sh(c, "id -un; hostname; uname -sr")
        print(f"    OK   {out.splitlines()[0]} @ {out.splitlines()[1] if len(out.splitlines())>1 else '?'}")
        print(f"         {out.splitlines()[-1] if out.splitlines() else ''}")
        return c
    except Exception as ex:
        print(f"    FAIL {type(ex).__name__}: {ex}")
        return None


def check_root_denied():
    """验证 root 已不可登录。

    两档：
      - 有 FBSD_OLD_ROOT_PASS：连「root + 正确口令」也须被拒（最强证明）
      - 无：退而验证「root + 我们的私钥」被拒 + 22 端口仅接受公钥
    """
    print("\n[2] root 登录应被拒绝（加固验证）")
    if OLD_ROOT_PASS:
        try:
            c = _connect("root", password=OLD_ROOT_PASS)
            out, _ = sh(c, "id -un")
            print(f"    FAIL root+口令 竟然成功（{out}）—— 未加固，检查 sshd_config")
            c.close()
        except paramiko.AuthenticationException:
            print("    OK   root+正确口令 仍被拒（PermitRootLogin no 生效）")
        except Exception as ex:
            print(f"    OK   root+口令 不可达/被拒（{type(ex).__name__}）")
    else:
        print("    --   未提供 FBSD_OLD_ROOT_PASS，跳过「root+口令」档")
    try:
        c = _connect("root", pkey=_key())
        out, _ = sh(c, "id -un")
        print(f"    FAIL root+私钥 竟然成功（{out}）—— 未加固")
        c.close()
    except paramiko.AuthenticationException:
        print("    OK   root+私钥 被拒（AuthenticationException）")
    except Exception as ex:
        print(f"    OK   root+私钥 不可达/被拒（{type(ex).__name__}）")


def check_escalation(c):
    print("\n[3] iyxsh 免密提权")
    for cmd in ("doas -n id -un 2>/dev/null", "sudo -n id -un 2>/dev/null", "id -un"):
        out, err = sh(c, cmd)
        if out.strip() == "root":
            print(f"    OK   `{cmd}` -> root")
            return True
    print("    FAIL 均未能提权（检查 doas.conf / sudoers.d/iyxsh）")
    return False


def collect_specs(c):
    print("\n[4] 主机规格")
    cmds = [
        ("OS      ", "freebsd-version -kru 2>/dev/null | sort -u | tr '\\n' ' '; uname -m"),
        ("CPU     ", "sysctl -n hw.ncpu hw.model 2>/dev/null | tr '\\n' ' '"),
        ("MEM     ", "sysctl -n hw.physmem 2>/dev/null | awk '{printf \"%.1f GB\\n\", $1/1073741824}'"),
        ("pkg ABI ", "pkg -vv 2>/dev/null | grep -m1 -i '^ABI' || echo '?'"),
        ("FS      ", "mount -p 2>/dev/null | awk '$3==\"/\"{print $1\" (\"$2\")\"}' || df -h / | tail -1"),
        ("DISK    ", "df -h / /usr /var 2>/dev/null | tail -3 | tr '\\n' '|'"),
        ("ZFS     ", "zpool list -H 2>/dev/null || echo 'no zpool (UFS?)'"),
        ("SSH     ", "sockstat -4 -l 2>/dev/null | grep ':22' | head -2 || echo 'not listening'"),
        ("NTP     ", "ntpq -p 2>/dev/null | sed -n '3p' || echo 'ntpq unavailable'"),
        ("DATE    ", "date"),
    ]
    for label, cmd in cmds:
        out, err = sh(c, cmd)
        line = (out or err or "").replace("\n", " ")[:150]
        print(f"    {label}: {line}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default=HOST)
    ap.add_argument("--specs", action="store_true", help="只采集规格")
    a = ap.parse_args()
    globals()["HOST"] = a.host

    print(f"目标: {a.host}  用户: {USER}  私钥: {KEY}\n")
    c = check_login_iyxsh()
    if c is None:
        print("\n结论：SSH 不可用。请先在主机控制台执行：")
        print("    sh 00-bootstrap.sh netfix    # 排 TCP 全丢弃")
        print("    sh 00-bootstrap.sh user      # 建 iyxsh + 装公钥")
        print("    sh 00-bootstrap.sh sshd      # 加固并启动")
        sys.exit(1)
    if not a.specs:
        check_root_denied()
        check_escalation(c)
    collect_specs(c)
    c.close()
    print("\n完成。")


if __name__ == "__main__":
    main()
