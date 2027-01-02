// plain node —— **不注册任何信号监听器**。
//
// Node 默认就装 SIGTERM/SIGINT handler,所以当容器 PID 1 时信号**递送得到**;
// 但默认退出路径是「把处置复位成 SIG_DFL 再 raise」—— 重发那一发因处置
// 已是 SIG_DFL,被 PID-1 保护丢弃 → 进程活着 → 卡满宽限期 → 137。
//
// 对照 poc/nodehook:那个注册了 process.on('SIGTERM') 但故意不退出(模式②)。
// 两者都卡,但成因不同 —— 见 docs/matrix.md「同一条内核规则的另一个受害者:Node」。
'use strict';

process.stderr.write('[node] sleeping, waiting for SIGTERM\n');

// 让事件循环活着(和 nodehook 一样,只是不注册任何监听器)
setInterval(() => {}, 1000);
