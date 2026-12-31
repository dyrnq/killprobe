# ── 变种 nodehook ──────────────────────────────────────────
# 运行时:  Node 22 (process.on('SIGTERM') 后卡死)
# 基础镜像: node:22-alpine
# 构建上下文: poc/nodehook/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# node 装了 SIGTERM handler、但 handler 里卡住 —— 模式② 的 Node 版本
FROM node:22-alpine
WORKDIR /app
COPY src/sleep_nodehook.js .
CMD ["node", "/app/sleep_nodehook.js"]
