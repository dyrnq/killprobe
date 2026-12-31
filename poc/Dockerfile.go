# go 静态二进制作为容器 PID 1
FROM golang:1.23-alpine AS build
WORKDIR /src
COPY src/sleep.go src/go.mod ./
RUN CGO_ENABLED=0 GOOS=linux go build -o /sleep .

FROM alpine:3
COPY --from=build /sleep /sleep
ENTRYPOINT ["/sleep"]
