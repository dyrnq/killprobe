#!/usr/bin/env python3
"""Python **显式装了 SIGTERM handler** 的版本 —— 用来和默认版对照。

默认版(`sleep.py`)不装任何 SIGTERM handler:
  - 不在容器 PID 1 位置 → SIGTERM 默认动作=终止 → 秒死
  - 是容器 PID 1           → 内核按 man 7 pid_namespaces 丢弃 SIGTERM → 卡住关机

这个版本装上 handler 之后:
  - 是容器 PID 1 → 信号**递送得到**(条件②不成立)→ handler 退出 → 优雅收场
  → 同一门语言,只差几行代码,结果从「卡住」变成「优雅退出」。
"""
import signal
import sys
import time


def _on_sigterm(signum, frame):
    print(f"[python-sigterm] 收到 SIGTERM({signum}),优雅退出", file=sys.stderr, flush=True)
    sys.exit(0)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, _on_sigterm)
    signal.signal(signal.SIGINT, _on_sigterm)
    print("[python-sigterm] sleeping, waiting for SIGTERM", file=sys.stderr, flush=True)
    while True:
        time.sleep(3600)
