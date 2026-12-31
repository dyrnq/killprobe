// 最小 Go 程序:什么都不做,只是睡。
//
// Go runtime 会给一大票信号装 handler(为了支持 os/signal.Notify),
// 但没有订阅者时,SIGTERM 走 dieFromSignal → 进程照样终止。
// 所以 Go 既有 handler(信号递送得到),又会真的退出 —— 是最"安全"的组合。
package main

import (
	"fmt"
	"os"
	"time"
)

func main() {
	fmt.Fprintln(os.Stderr, "[go] sleeping, waiting for SIGTERM")
	for {
		time.Sleep(time.Hour)
	}
}
