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
 */
#include <signal.h>
#include <stdio.h>
#include <unistd.h>

static void on_sigterm(int signum) {
	fprintf(stderr, "[c-sigterm] 收到 SIGTERM(%d),优雅退出\n", signum);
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
