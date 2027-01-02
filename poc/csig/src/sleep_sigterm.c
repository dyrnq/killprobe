/* C **显式装了 SIGTERM handler** 的版本 —— 用来和默认版(poc/c)对照。
 *
 * 默认版(poc/c)一个 handler 都不装:
 *   - 不在容器 PID 1 位置 → SIGTERM 默认动作=终止 → 秒死
 *   - 是容器 PID 1           → 内核按 man 7 pid_namespaces 丢弃 SIGTERM → 卡住关机
 *
 * 这个版本装上 handler 之后:
 *   - 是容器 PID 1 → 信号**递送得到**(模式①不成立)→ handler 里 exit(0) → 优雅收场
 *   → 同一门语言,只差一个 sigaction(),结果从「卡住」变成「优雅退出」。
 *
 * ⚠️ 只装 SIGTERM —— 故意不装 SIGINT / SIGHUP / SIGQUIT:
 *    装了 handler 的**只有那一个信号**,其余三个仍然走「默认动作=终止」那条路,
 *    当 PID 1 时照样被内核丢弃(sweep 里那三格还是 137 卡住)。
 *
 * ⚠️ handler 里必须**自己 exit**:只是「装了 handler」不够
 *    (plain node 就是反例 —— 它的退出路径是「复位 SIG_DFL 再 raise」,
 *     重发那一发被 PID-1 保护丢弃 → 照样卡)。
 *    这里直接 _exit(0) → 退出码 0。
 *
 * ⚠️ handler 里只用 `write()`,**不用 printf/fprintf**:
 *    POSIX 说 stdio 不是 async-signal-safe —— 信号正好打断同一条 FILE 的
 *    stdio 调用时,handler 里再 fprintf(stderr) 可能死锁(那样这个 PoC 就会
 *    时好时坏,exit 0 / 137 说不准)。write() 才是 async-signal-safe 的。
 *    (SIGTERM 的号在 Linux 上恒为 15,直接写进消息里。)
 */
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static void on_sigterm(int signum) {
	static const char msg[] = "[c-sigterm] 收到 SIGTERM(15),优雅退出\n";
	(void)signum;
	/* 写失败也无所谓:反正是要退出了 */
	if (write(STDERR_FILENO, msg, sizeof msg - 1) < 0) {
		/* 忽略 */
	}
	_exit(0);
}

int main(void) {
	struct sigaction sa;
	sa.sa_handler = on_sigterm;
	sigemptyset(&sa.sa_mask);
	sa.sa_flags = 0; /* 不设 SA_RESTART:被信号打断后 sleep 返回,循环继续 */

	if (sigaction(SIGTERM, &sa, NULL) == -1) {
		perror("sigaction(SIGTERM)");
		return 1;
	}

	fprintf(stderr, "[c-sigterm] sleeping, waiting for SIGTERM\n");
	for (;;) {
		sleep(3600);
	}
	return 0;
}
