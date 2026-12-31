# ── 变种 pythonsig ──────────────────────────────────────────
# 运行时:  Python 3.13 (显式装 SIGTERM handler)
# 基础镜像: python:3.13-slim
# 构建上下文: poc/pythonsig/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# python3 **显式装了 SIGTERM handler** 作为容器 PID 1
#
# 和 Dockerfile.python(默认版)的唯一差别:handler。
# 默认版当 PID 1 → 内核丢弃 SIGTERM → 卡住关机(137)
# 这个版本 → 信号递送得到 → handler 优雅退出
FROM python:3.13-slim
WORKDIR /app
COPY src/sleep_sigterm.py .
CMD ["python3", "/app/sleep_sigterm.py"]
