#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""反向 TCP 探针监听器（控制端 192.168.10.7:9100）。

用途：判定「AP 是否阻断无线客户端之间的 TCP」。
    从 FreeBSD 控制台执行 `nc -vz 192.168.10.7 9100`：
      - succeeded  ⇒ 客户端↔客户端 TCP 通 ⇒ AP 隔离不存在 ⇒ .9 只是拦了**入站**
      - timed out  ⇒ 客户端↔客户端 TCP 被拦 ⇒ AP 隔离/AP 侧过滤成立
每来一个连接就写一行日志到同目录 reverse-probe.log。
"""
import datetime
import socket
import sys

HOST, PORT = "0.0.0.0", 9100
LOG = "reverse-probe.log"


def main():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((HOST, PORT))
    srv.listen(16)
    print(f"listening on {HOST}:{PORT}  (log -> {LOG})", flush=True)
    while True:
        try:
            c, addr = srv.accept()
        except KeyboardInterrupt:
            break
        ts = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        line = f"{ts}  CONNECTED from {addr[0]}:{addr[1]}"
        print(line, flush=True)
        with open(LOG, "a", encoding="utf-8") as f:
            f.write(line + "\n")
        try:
            c.sendall(b"reverse-probe-ok\n")
        except Exception:
            pass
        c.close()


if __name__ == "__main__":
    sys.exit(main())
