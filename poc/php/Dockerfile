# ── 变种 php ──────────────────────────────────────────
# 运行时:  PHP 8.4 (cli-server SAPI)
# 基础镜像: php:8.4-cli
# 构建上下文: poc/php/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
# php cli-server 作为容器 PID 1
FROM php:8.4-cli
WORKDIR /app
COPY src/index.php .
# 注意:不是 exec 形式的话 PID 1 会是 shell,信号语义就变了
CMD ["php", "-S", "0.0.0.0:8080", "-t", "/app"]
