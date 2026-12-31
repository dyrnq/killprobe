# ── 变种 python ──────────────────────────────────────────
# 运行时:  Python 3.13 (默认,无 SIGTERM handler)
# 基础镜像: python:3.13-slim
# 构建上下文: poc/python/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# python3 作为容器 PID 1
FROM python:3.13-slim
WORKDIR /app
COPY src/sleep.py .
CMD ["python3", "/app/sleep.py"]
