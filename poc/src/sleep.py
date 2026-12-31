#!/usr/bin/env python3
"""最小 Python 程序:什么都不做,只是睡。

Python 3 默认只注册 SIGINT handler(转成 KeyboardInterrupt),
**不注册** SIGTERM —— 所以和 Rust/php 一样:
    - 不在 namespace init 位置 → SIGTERM 立刻杀死它
    - 是 namespace init(容器 PID 1) → 内核丢弃 SIGTERM → 只有 SIGKILL 杀得掉

想让它响应 SIGTERM,显式装一个 handler 即可:
    import signal, sys
    signal.signal(signal.SIGTERM, lambda *a: sys.exit(0))
"""
import sys
import time

if __name__ == "__main__":
    print("[python] sleeping, waiting for SIGTERM", file=sys.stderr, flush=True)
    while True:
        time.sleep(3600)
