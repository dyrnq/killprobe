# rust 静态二进制作为容器 PID 1
FROM rust:1.98-slim AS build
WORKDIR /src
COPY src/sleep.rs .
RUN rustc -O -o /sleep sleep.rs

FROM debian:bookworm-slim
COPY --from=build /sleep /sleep
ENTRYPOINT ["/sleep"]
