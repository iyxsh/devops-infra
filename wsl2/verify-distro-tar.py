#!/usr/bin/env python3
"""verify-distro-tar.py —— 校验 `wsl --export` 产物（发行版全量 tar）的结构完整性。

用途：备份完成后**不必真跑 `wsl --import`**（省 62GB 空间 + 半小时）就能确认归档可用。
归属：平台层资产 devops-infra/wsl2/。备份流程见同目录 BACKUP-RESTORE.md。

用法：
    python3 verify-distro-tar.py <path-to.tar> [--deep]

检查项：
  [1] 文件大小为 10240 的整数倍（bsdtar 记录粒度）
  [2] 偏移 0 处 512B 头合法，magic ∈ {ustar\0, ustar }
  [3] 末尾至少 2 个 512B 零块（tar EOF 终结符），且最后一个 10240B 记录内
      最后一个成员之后全是零
  [4] 从头逐成员走头链（off += 512 + ceil(size/512)*512），不得错位；
      --deep 时走完整个归档（62GB 实测 ~10min），否则只走前 20000 个成员

退出码：0 = PASS，1 = FAIL。

★ 坑备忘：PAX/GNU 扩展头（typeflag x/g/L/K）本身就是普通条目，其 size 字段
  已覆盖其数据，**切勿再额外加块**（加了会立刻错位）。
★ 纯 Python 标准库，无第三方依赖；只读，不修改归档。
"""
import os
import sys

BLK = 512
REC = 10240          # bsdtar record size


def is_hdr(b: bytes) -> bool:
    return len(b) == BLK and b[257:263] in (b"ustar\x00", b"ustar ")


def hname(b: bytes) -> str:
    n = b[0:100].split(b"\x00")[0]
    pre = b[345:500].split(b"\x00")[0]
    return (pre + b"/" + n if pre else n).decode("utf-8", "replace")


def hsize(b: bytes) -> int:
    field = b[124:136].split(b"\x00")[0].strip() or b"0"
    if field[0] & 0x80:                        # GNU base-256 large size
        v = 0
        for byte in field:
            v = (v << 8) | byte
        return v & ((1 << (8 * (len(field) - 1))) - 1)
    return int(field, 8)


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    path = sys.argv[1]
    deep = "--deep" in sys.argv[2:]
    cap = 10 ** 9 if deep else 20000

    sz = os.path.getsize(path)
    ok = True
    print("archive: %s" % path)
    print("size   : %d bytes (%.2f GiB)" % (sz, sz / 1024 ** 3))
    print()

    # [1] record multiple
    r1 = (sz % REC == 0)
    print("[1] size %% %d == 0 : %s (%d)" % (REC, "OK" if r1 else "FAIL", sz % REC))
    ok &= r1

    with open(path, "rb") as f:
        # [2] first header
        f.seek(0)
        h1 = f.read(BLK)
        r2 = is_hdr(h1)
        print("[2] first header    : %s %s" % ("OK " if r2 else "FAIL", repr(hname(h1)) if r2 else repr(h1[:64])))
        ok &= r2

        # [3] zero tail
        f.seek(sz - REC)
        rec = f.read(REC)
        off = 0
        last = None
        while off < REC:
            b = rec[off:off + BLK]
            if b == b"\x00" * BLK:
                break
            if not is_hdr(b):
                print("[3] zero tail       : FAIL (bad magic inside final record @%d)" % off)
                return 1
            last = hname(b)
            off += BLK + ((hsize(b) + BLK - 1) // BLK) * BLK
        zeros_start = sz - REC + off
        r3 = (zeros_start <= sz - 2 * BLK) and (rec[off:] == b"\x00" * (REC - off))
        print("[3] zero tail       : %s (zeros from %d, EOF %d, last member %s)"
              % ("OK " if r3 else "FAIL", zeros_start, sz, last))
        ok &= r3

        # [4] walk the header chain
        n = 0
        off = 0
        err = None
        import time
        t0 = time.time()
        while n < cap:
            if off + BLK > sz:
                err = "ran past EOF at member %d" % n
                break
            f.seek(off)
            b = f.read(BLK)
            if b == b"\x00" * BLK:
                break                            # EOF marker -> clean end
            if not is_hdr(b):
                err = "bad magic at member %d (off=%d)" % (n, off)
                break
            n += 1
            off += BLK + ((hsize(b) + BLK - 1) // BLK) * BLK
        dt = time.time() - t0
        label = "FULL" if (err is None and n < cap) else ("deep" if deep else "prefix")
        print("[4] header chain    : %s %d members in %.1fs [%s]%s"
              % ("OK " if err is None else "FAIL", n, dt, label, "" if err is None else " -> " + err))
        ok &= (err is None)

    print()
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
