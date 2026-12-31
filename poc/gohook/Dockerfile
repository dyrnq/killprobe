# go 用 signal.Notify 订阅 SIGTERM、但 handler 里卡住 —— 模式② 的 Go 版本
FROM golang:1.23-alpine AS build
WORKDIR /src
COPY src/sleep_gohook.go go.mod ./
RUN CGO_ENABLED=0 GOOS=linux go build -o /sleep .

FROM alpine:3
COPY --from=build /sleep /sleep
ENTRYPOINT ["/sleep"]
