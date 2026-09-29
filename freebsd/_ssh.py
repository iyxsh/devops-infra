# -*- coding: utf-8 -*-
"""FreeBSD 远程执行器（控制端）。用法:
   python freebsd/_ssh.py <user> <mode> <cmd...>
   mode: password | key
密钥: ~/.ssh/id_ed25519_freebsd_iyxsh
"""
import sys, os, paramiko

HOST = os.environ.get("FBSD_HOST", "192.168.10.10")
KEY = os.path.expanduser("~/.ssh/id_ed25519_freebsd_iyxsh")


def connect(user, mode, password=None):
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    kw = dict(username=user, timeout=20, allow_agent=False, look_for_keys=False)
    if mode == "password":
        kw["password"] = password
    else:
        kw["key_filename"] = KEY
    c.connect(HOST, **kw)
    return c


def sh(c, cmd, timeout=180, quiet=False):
    i, o, e = c.exec_command(cmd, timeout=timeout)
    out = o.read().decode(errors="replace")
    err = e.read().decode(errors="replace")
    rc = o.channel.recv_exit_status()
    if not quiet:
        print(f"$ {cmd}")
        if out.strip():
            print(out.rstrip())
        if err.strip():
            print("STDERR:", err.rstrip()[:800])
        print(f"[rc={rc}]")
    return rc, out, err


if __name__ == "__main__":
    user = sys.argv[1]
    mode = sys.argv[2]
    pw = os.environ.get("FBSD_OLD_ROOT_PASS")
    tmo = int(os.environ.get("FBSD_TIMEOUT", "180"))
    c = connect(user, mode, pw)
    try:
        for cmd in sys.argv[3:]:
            sh(c, cmd, timeout=tmo)
    finally:
        c.close()
