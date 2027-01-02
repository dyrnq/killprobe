// Node **装了 SIGTERM handler,但 handler 里故意不退出** —— 模式② 的 Node 版本。
//
// Node 默认也装 SIGTERM handler,所以当容器 PID 1 时信号**递送得到**
// (内核那条规则只丢弃「没装 handler 的信号」)—— 但**递送得到 ≠ 会退出**。
//
// 一旦注册了 SIGTERM 监听器,Node 的默认退出路径(「处置复位成 SIG_DFL 再 raise」)
// 就被抑制了 —— 退不退由监听器决定。这里监听器卡住,所以:
//   - 信号递送到了,进程却不退出 → docker stop 宽限期耗尽 → SIGKILL 强杀 → 137
//   - 加不加 --init 都一样 —— --init 只能修「信号递送不到」,修不了这个
//
// ⚠️ 别跟 **plain node**(不注册任何监听器)混为一谈:它当容器 PID 1 也卡(137),
//    但成因不同 —— 它走默认退出路径,重发那一发被 PID-1 保护丢弃。
//    见 docs/matrix.md「同一条内核规则的另一个受害者:Node」。
'use strict';

process.on('SIGTERM', () => {
  process.stderr.write('[nodehook] 收到 SIGTERM,故意不退出\n');
  // 模拟「关闭逻辑卡住」—— 什么都不做,只是别退出
});

process.stderr.write('[nodehook] sleeping, waiting for SIGTERM\n');

// 让事件循环活着
setInterval(() => {}, 1000);
