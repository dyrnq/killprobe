# php cli-server 作为容器 PID 1
FROM php:8.4-cli
WORKDIR /app
COPY src/index.php .
# 注意:不是 exec 形式的话 PID 1 会是 shell,信号语义就变了
CMD ["php", "-S", "0.0.0.0:8080", "-t", "/app"]
