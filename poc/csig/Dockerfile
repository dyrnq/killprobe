# ── 变种 csig ───────────────────────────────────────────────────────────
# 运行时:  C(gcc 编译,musl libc)—— **显式装 SIGTERM handler**
# 基础镜像: alpine:3
# 构建上下文: poc/csig/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────────────────────
# C 程序 **显式装了 SIGTERM handler** 作为容器 PID 1
#
# 和 poc/c(默认版)的唯一差别:一个 sigaction()。
# 默认版当 PID 1 → 内核丢弃 SIGTERM → 卡住关机(137)
# 这个版本 → 信号递送得到 → handler 里 _exit(0) → 优雅退出(0)
FROM alpine:3 AS build
RUN apk add --no-cache gcc musl-dev
WORKDIR /src
COPY src/sleep_sigterm.c .
RUN gcc -O2 -o /sleep sleep_sigterm.c \
 && { echo "gcc $(gcc -dumpversion)"; apk info -ev musl | sed 's/^/libc: /'; } > /toolchain.version

FROM alpine:3
COPY --from=build /sleep /sleep
COPY --from=build /toolchain.version /toolchain.version
ENTRYPOINT ["/sleep"]
