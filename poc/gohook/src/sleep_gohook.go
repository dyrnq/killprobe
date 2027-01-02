// Go **用 signal.Notify 订阅了 SIGTERM,但 handler 里故意不退出** —— 模式② 的 Go 版本。
//
// Go runtime 默认就装了 SIGTERM handler,所以 Go 程序当容器 PID 1 时
// 信号是**递送得到**的(不会被内核丢弃)—— 但**递送得到 ≠ 优雅退出**。
//
// runtime 的退出路径是 dieFromSignal(go1.23.12 src/runtime/signal_unix.go:955):
// 先带着自己的 handler raise 一次,若还活着再 setsig(SIG_DFL) 后重发 —— 重发
// 那一发在 namespace init 上被 PID-1 保护丢弃 → 落到末尾的 exit(2) 兜底
// → **退出码 2,不是 143**。加 --init 后同一段代码走默认动作 → 143。
//
// 但一旦调用 signal.Notify,Go 就**不再自动终止**了 —— 终止与否完全由
// 你的 handler 决定。这里 handler 故意卡住(模拟「等数据库连接排空」
// 这类会卡住的关闭逻辑),于是:
//   - 信号递送到了,进程却不退出 → docker stop 宽限期耗尽 → SIGKILL 强杀 → 137
//   - 加不加 --init 都一样 —— --init 只能修「信号递送不到」,修不了这个
package main

import (
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"
)

func main() {
	ch := make(chan os.Signal, 1)
	signal.Notify(ch, syscall.SIGTERM, syscall.SIGINT)

	go func() {
		sig := <-ch
		fmt.Fprintf(os.Stderr, "[gohook] 收到 %v,故意不退出\n", sig)
		// 模拟「关闭逻辑卡住」
		time.Sleep(time.Hour)
	}()

	fmt.Fprintln(os.Stderr, "[gohook] sleeping, waiting for SIGTERM")
	for {
		time.Sleep(time.Hour)
	}
}
