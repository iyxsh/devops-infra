# -*- coding: utf-8 -*-
"""把本地文件经 SFTP 推到 FreeBSD 主机。用法:
   python freebsd/_push.py <local> <remote>

★ 坑：以脚本方式运行时，首次 sftp open 偶发 ENOENT（同一段代码内联执行却稳定成功）。
  故内置重试 + 校验：写完回读 stat 比对字节数，不一致即判失败。
"""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from _ssh import connect  # noqa: E402

local = sys.argv[1]
remote = sys.argv[2]
data = open(local, "rb").read()
expect = len(data)

c = connect("iyxsh", "key")
try:
    s = c.open_sftp()
    last = None
    for attempt in range(1, 4):
        try:
            with s.file(remote, "wb") as f:
                f.write(data)
            got = s.stat(remote).st_size
            if got == expect:
                print("uploaded %s -> %s (%d bytes, attempt %d)"
                      % (local, remote, got, attempt))
                break
            last = "size mismatch %d != %d" % (got, expect)
        except Exception as e:
            last = "%s: %s" % (type(e).__name__, e)
        print("  attempt %d failed: %s" % (attempt, last))
        time.sleep(1)
    else:
        raise SystemExit("upload FAILED after 3 attempts: %s" % last)
    s.close()
finally:
    c.close()
