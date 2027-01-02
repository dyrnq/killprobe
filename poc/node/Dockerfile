# ── 变种 node ────────────────────────────────────────────────
# 运行时:  Node 22 (plain —— 不注册任何信号监听器)
# 基础镜像: node:22-alpine
# 构建上下文: poc/node/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# plain node:Node 默认就装 SIGTERM/SIGINT handler,所以当容器 PID 1 时
# 信号**递送得到**;但它的默认退出路径是「把处置复位成 SIG_DFL 再 raise」——
# 重发那一发因处置已是 SIG_DFL,被 PID-1 保护丢弃 → 进程活着 → 卡满宽限期。
#
# 对照 poc/nodehook:那个注册了 process.on('SIGTERM') 但不退出(模式②)。
FROM node:22-alpine
WORKDIR /app
COPY src/sleep_node.js .
CMD ["node", "/app/sleep_node.js"]
