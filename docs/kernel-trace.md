# 内核源码链条:信号在哪一步被丢弃了

> kernel v6.12(本机 `6.12.122+deb13-amd64` 同系列)
> 行号对应 v6.12 tag。

## 两个文件,三步链

```
kernel/fork.c        ── 给 namespace init 打标记
kernel/signal.c      ── 判定信号是否该递送
kernel/signal.c      ── 决定 force
```

---

## 第一步:namespace init 被打上 `SIGNAL_UNKILLABLE`

`kernel/fork.c:2558`:

```c
			if (is_child_reaper(pid)) {          /* = 该 pid namespace 的 init */
				ns_of_pid(pid)->child_reaper = p;
				p->signal->flags |= SIGNAL_UNKILLABLE;   /* ★ */
			}
```

`is_child_reaper()` 就是「这个 PID namespace 里负责收养孤儿进程的那个」,
即 **namespace init**。所以**每个 PID namespace 的 init 都被打上 `SIGNAL_UNKILLABLE`**。

同文件 2162 行有配套注释:

```c
	/*
	 * Siblings of global init remain as zombies on exit since they are
	 * not reaped by their parent (swapper). To solve this and to avoid
	 * multi-rooted process trees, prevent global and container-inits
	 * from creating siblings.
	 */
	if ((clone_flags & CLONE_PARENT) &&
				current->signal->flags & SIGNAL_UNKILLABLE)
		return ERR_PTR(-EINVAL);
```

---

## 第二步:判定为 ignored

`kernel/signal.c:82`:

```c
static bool sig_task_ignored(struct task_struct *t, int sig, bool force) {
		void __user *handler;

		handler = sig_handler(t, sig);

		/* SIGKILL and SIGSTOP may not be sent to the global init */
		if (unlikely(is_global_init(t) && sig_kernel_only(sig)))
			return true;

		if (unlikely(t->signal->flags & SIGNAL_UNKILLABLE) &&      /* ★ 条件 1 */
		    handler == SIG_DFL && !(force && sig_kernel_only(sig))) /* ★ 条件 2,3 */
			return true;                                   /* ← 判定为 ignored */

		/* Only allow kernel generated signals to this kthread */
		if (unlikely((t->flags & PF_KTHREAD) &&
			     (handler == SIG_KTHREAD_KERNEL) && !force))
			return true;

		return sig_handler_ignored(handler, sig);
}
```

## 第三步:`force` 只对 kernel-only 信号有区分度

`kernel/signal.c:1217`:

```c
int send_signal_locked(int sig, struct kernel_siginfo *info,
		       struct task_struct *t, enum pid_type type)
{
	/* Should SIGKILL or SIGSTOP be received by a pid namespace init? */
	bool force = false;

	if (info == SEND_SIG_NOINFO) {
		/* Force if sent from an ancestor pid namespace */
		force = !task_pid_nr_ns(current, task_active_pid_ns(t));
	} else if (info == SEND_SIG_PRIV) {
		force = true;
	} else if (has_si_pid_and_uid(info)) {
		...
		/* From an ancestor pid namespace? */
		if (!task_pid_nr_ns(current, task_active_pid_ns(t))) {
			info->si_pid = 0;
			force = true;
		}
	}
	return __send_signal_locked(sig, info, t, type, force);
}
```

**推论**:对 SIGTERM 而言 `sig_kernel_only(SIGTERM)` 恒为 false
(`KERNEL_ONLY_SIGNALS = SIGKILL | SIGSTOP`)→ `!(force && false)` 恒为 true →
**判定只看条件 1 + 2,跟发送方在哪个 namespace 无关**。

而 SIGKILL:`sig_kernel_only(SIGKILL)` = true → `force && sig_kernel_only` = true →
`!(true)` = false → 整个条件不成立 → **强制投递**。

这解释了为什么 php 只能被 SIGKILL 干掉。

---

## 对照:被屏蔽的信号不算「忽略」

`kernel/signal.c:104`:

```c
static bool sig_ignored(struct task_struct *t, int sig, bool force)
{
	/*
	 * Blocked signals are never ignored, since the
	 * signal handler may change by the time it is
	 * unblocked.
	 */
	if (sigismember(&t->blocked, sig) || sigismember(&t->real_blocked, sig))
		return false;
	...
	return sig_task_ignored(t, sig, force);
}
```

**被 `sigprocmask()` 屏蔽的信号只是「挂起待收」,不是被丢弃** ——
所以 systemd 作为宿主 init 虽然也满足条件 1,但它把 SIGTERM 屏蔽了
(`SigBlk` 里有 TERM),用 signalfd 取走 → 内核那条规则对它根本不触发。

实测:

```
$ grep -E '^Sig(Blk|Ign|Cgt)' /proc/1/status
SigBlk: 00000000000004a03   → INT, TERM, CHLD, WINCH
SigIgn: 0000000000001000     → PIPE
SigCgt: 00000000000004ec     → QUIT, ILL, BUS, FPE, SEGV
```

---

## 完整的判定表

对「namespace init」这个身份:

| SIGTERM 的 handler | 结果 |
|---|---|
| `SIG_DFL`(没装) | **内核丢弃** → 只有 SIGKILL 杀得掉 |
| 装了 handler | 递送 → 程序自己决定退不退(可能卡在 handler 里 → 模式②) |
| `SIG_IGN`(显式忽略) | 丢弃 |
| 被 `sigprocmask` 屏蔽 | 挂起待收,不丢(systemd 走这条) |

---

## 对应的可观测字段

| 要问的问题 | 看哪 | 怎么读 |
|---|---|---|
| 它是 namespace init 吗 | `/proc/<pid>/status` 的 `NSpid` | **最后一个数字 == 1** 就是 |
| 它有 SIGTERM handler 吗 | `SigCgt` | **bit 14**(`0x4000`)置位 = 有 |
| 它显式忽略 SIGTERM 吗 | `SigIgn` | bit 14 置位 = 忽略 |
| SIGTERM 被屏蔽了吗 | `SigBlk` | bit 14 置位 = 屏蔽 |
| 它卡在 IO 里吗 | `State` | `D` = uninterruptible,信号会 pending 到进程离开 D 状态才被处理 |

NSpid 是**从外到内**列出该进程在每一层 PID namespace 里的 PID:

```
host PID 1      NSpid: 1          systemd      ← 宿主 namespace 的 init
host PID 2932   NSpid: 2932 1     docker-init  ← 容器 namespace 的 init
host PID 3000   NSpid: 3000 7     php          ← 容器里的普通进程
```

---

## 参考

- `man 7 pid_namespaces`
- kernel v6.12 `kernel/fork.c:2558`、`kernel/signal.c:82/104/1217`
- systemd v257 `src/shutdown/shutdown.c`、`src/shared/killall.c`
- php-src `sapi/cli/php_cli_server.c`
