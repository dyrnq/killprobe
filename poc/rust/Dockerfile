# ── 变种 rust ──────────────────────────────────────────
# 运行时:  Rust 1.98
# 基础镜像: rust:1.98-slim / debian:bookworm-slim
# 构建上下文: poc/rust/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# rust 静态二进制作为容器 PID 1
FROM rust:1.98-slim AS build
WORKDIR /src
COPY src/sleep.rs .
RUN rustc -O -o /sleep sleep.rs && rustc --version > /toolchain.version

FROM debian:bookworm-slim
COPY --from=build /sleep /sleep
COPY --from=build /toolchain.version /toolchain.version
ENTRYPOINT ["/sleep"]
