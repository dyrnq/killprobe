# node 装了 SIGTERM handler、但 handler 里卡住 —— 模式② 的 Node 版本
FROM node:22-alpine
WORKDIR /app
COPY src/sleep_nodehook.js .
CMD ["node", "/app/sleep_nodehook.js"]
