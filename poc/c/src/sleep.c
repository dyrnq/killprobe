/* 最小 C 程序:什么都不做,只是睡。
 *
 * C 这门语言**没有任何运行时**替你装信号 handler —— libc 启动时也不装
 * (musl / glibc 都不替程序注册 SIGTERM handler)。
 * 所以一个「什么都没写」的 C 程序,SIGTERM 的处置就是默认动作 = 终止:
 *
 *   - 不在 namespace init 位置 → SIGTERM 立刻杀死它(退出码 143)
 *   - 是容器 PID 1(容器 namespace 的 init)→ 内核按 man 7 pid_namespaces
 *     把默认动作=终止的信号**丢弃** → 只有 SIGKILL 杀得掉 → 关机卡满宽限期(137)
 *
 * 想让它响应 SIGTERM,自己装一个 handler 即可(见 poc/csig/):
 *     struct sigaction sa = {0};
 *     sa.sa_handler = on_sigterm;
 *     sigaction(SIGTERM, &sa, NULL);
 */
#include <stdio.h>
#include <unistd.h>

int main(void) {
	/* 写 stderr 而不是 stdout:容器日志两个流都收,无所谓,这里只是留个标记。 */
	fprintf(stderr, "[c] sleeping, waiting for SIGTERM\n");
	for (;;) {
		sleep(3600);
	}
	return 0;
}
