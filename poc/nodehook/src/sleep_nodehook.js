// Node **装了 SIGTERM handler,但 handler 里故意不退出** —— 模式② 的 Node 版本。
//
// Node 默认也装 SIGTERM handler,所以当容器 PID 1 时信号递送得到、进程优雅退出。
// 但一旦注册了 SIGTERM 监听器,默认的终止行为就被抑制了 —— 退不退由 handler 决定。
// 这里 handler 卡住,所以:
//   - 信号递送到了,进程却不退出 → docker stop 宽限期耗尽 → SIGKILL 强杀 → 137
//   - 加不加 --init 都一样
'use strict';

process.on('SIGTERM', () => {
  process.stderr.write('[nodehook] 收到 SIGTERM,故意不退出\n');
  // 模拟「关闭逻辑卡住」—— 什么都不做,只是别退出
});

process.stderr.write('[nodehook] sleeping, waiting for SIGTERM\n');

// 让事件循环活着
setInterval(() => {}, 1000);
