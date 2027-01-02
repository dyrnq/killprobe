<?php
// 最小 PHP 程序:用内置开发服务器托管一个空页面。
//
// php -S (cli-server SAPI) 只给 SIGINT 装 handler、把 SIGPIPE 设成 SIG_IGN,
// **不注册 SIGTERM** —— 这正是 adminer 容器踩的坑。
// (源码 sapi/cli/php_cli_server.c:2926;实测 SigCgt=0x2、SigIgn=0x1000)
//
// ⚠️ 这个文件是**请求处理脚本**,不是常驻循环。
//    `php -S` 自己就是那个常驻的服务器进程(PID 1),启动时并不会执行 index.php。
//    所以这里**不能**写 `while (true) sleep(1)` ——
//    那会让每一个命中这个页面的请求都挂死(cli-server 是单线程的,
//    一个请求占住就再也服务不了别的请求),和「托管一个空页面」的注释不符。
//    让它秒回即可。
header('Content-Type: text/plain; charset=utf-8');
echo "ok\n";
