# ── 变种 c ──────────────────────────────────────────────────────────────
# 运行时:  C(gcc 编译,musl libc)—— **一个信号 handler 都不装**
# 基础镜像: alpine:3
# 构建上下文: poc/c/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────────────────────
# C 程序作为容器 PID 1
#
# C 没有运行时替你装信号 handler,libc 启动时也不装 →
# SIGTERM 的处置是「默认动作 = 终止」→ 当 PID 1 时内核丢弃它 → 卡住关机(137)
FROM alpine:3 AS build
RUN apk add --no-cache gcc musl-dev
WORKDIR /src
COPY src/sleep.c .
RUN gcc -O2 -o /sleep sleep.c \
 && { echo "gcc $(gcc -dumpversion)"; apk info -ev musl | sed 's/^/libc: /'; } > /toolchain.version

FROM alpine:3
COPY --from=build /sleep /sleep
COPY --from=build /toolchain.version /toolchain.version
ENTRYPOINT ["/sleep"]
