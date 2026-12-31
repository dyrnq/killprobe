# ── 变种 gohook ──────────────────────────────────────────
# 运行时:  Go 1.23 (signal.Notify 后 handler 卡死)
# 基础镜像: golang:1.23-alpine / alpine:3
# 构建上下文: poc/gohook/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# go 用 signal.Notify 订阅 SIGTERM、但 handler 里卡住 —— 模式② 的 Go 版本
FROM golang:1.23-alpine AS build
WORKDIR /src
COPY src/sleep_gohook.go go.mod ./
RUN CGO_ENABLED=0 GOOS=linux go build -o /sleep . && go version > /toolchain.version

FROM alpine:3
COPY --from=build /sleep /sleep
COPY --from=build /toolchain.version /toolchain.version
ENTRYPOINT ["/sleep"]
