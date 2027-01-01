# ── 变种 php-fpm ──────────────────────────────────────────
# 运行时:  PHP 8.4 (php-fpm SAPI)
# 基础镜像: php:8.4-fpm
# 构建上下文: poc/php-fpm/(本目录)
# 被测的确切版本: 见 VERSION 文件与 CI 产出的 matrix.md「运行时版本」列
# ─────────────────────────────────────────────────────
#
# 与 poc/php/ 的对照:
#   poc/php     → php -S  (cli-server SAPI) 只装 signal(SIGINT,…) → 没有 SIGTERM handler
#   poc/php-fpm → php-fpm (FPM master)      装 sigaction(SIGTERM,…) → 有 SIGTERM handler
#
# FPM master 收到 SIGTERM 会通知 worker 结束当前请求后退出 → 优雅排空,
# 所以这个变体当容器 PID 1 时**不该卡**。
FROM php:8.4-fpm
WORKDIR /var/www/html
COPY src/index.php .
EXPOSE 9000
CMD ["php-fpm"]
