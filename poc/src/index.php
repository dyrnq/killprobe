<?php
// 最小 PHP 程序:用内置开发服务器托管一个空页面。
//
// php -S (cli-server SAPI) 只注册 SIGINT 和 SIGPIPE handler,
// **不注册 SIGTERM** —— 这正是 adminer 容器踩的坑。
error_log("[php] cli-server started, waiting for SIGTERM");
while (true) {
    sleep(1);
}
