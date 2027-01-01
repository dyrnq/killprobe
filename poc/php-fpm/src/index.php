<?php
// 最小 PHP-FPM 应用。
//
// 与 php/ 变体(php -S,cli-server SAPI)对照:
//   php -S      → cli-server SAPI 只装 signal(SIGINT) → 没有 SIGTERM handler
//   php-fpm     → FPM master 在 C 层装 sigaction(SIGTERM,...) → 有 SIGTERM handler
//
// 同一个 PHP,换个 SAPI,当容器 PID 1 时的关停行为完全相反 —— 这正是
// 「判据是『这个进程装没装 handler』,不是『这门语言支不支持』」的实证。
error_log("[php-fpm] worker started");
