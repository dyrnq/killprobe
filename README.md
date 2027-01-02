# killprobe

**为什么进程在关机时杀不掉?** —— 诊断工具 + 可复现的 CI 流水线。

起因:一次主机关机卡了 **208 秒**,控制台停在:

```
[2408563.503628] systemd-shutdown[1]: Waiting for process: 4010576 (php)
```

结论:**这不是 php 的问题,也不是 systemd 的问题** —— 是「进程当了 PID namespace 的 init,
又不响应 SIGTERM」这个通病。php 只是恰好符合。

---

## 核心结论

「关机卡住」有**两种独立**的失败模式,修法完全不同:

| 模式 | 现象 | 代表 | 修法 |
|---|---|---|---|
| **① 信号递送不到** | 内核直接丢弃,进程对 SIGTERM 完全无感 | php cli-server / python(默认) / rust / bash 当容器 PID 1 | 容器加 `--init`,或程序自己装 SIGTERM handler |
| **② 信号递送到了但不退出** | handler 逻辑卡住 | Java 的 shutdown hook 卡住 | 修 hook,或加超时 |

模式 ① 的判定只有**两条**条件(与语言无关):

1. 进程是 **PID namespace 的 init**(`/proc/<pid>/status` 的 `NSpid` 末位 == 1)
2. 该进程**没有** SIGTERM handler(`SigCgt` 的 bit 14 == 0)

两条同时成立 → 内核按 `man 7 pid_namespaces` 丢弃 SIGTERM → 只有 SIGKILL 杀得掉
→ `systemd-shutdown` 必须干等满 `DefaultTimeoutStopSec`(默认 90s)。

⚠️ 这两条是**充分条件,但不是必要条件**。「装了 handler」只保证**信号递送得到**,
不保证**进程会退出** —— 实测 plain node 装了 SIGTERM handler,当容器 PID 1 时**照样卡**:
它的退出路径是「把处置复位成 `SIG_DFL` 再 raise」,而重发那一发因为 handler 已是
`SIG_DFL` 被 PID-1 保护丢弃 → 进程活着 → 卡满宽限期。
完整判据是「**它到「默认动作=终止」这条路走不通**」,细节见
[docs/matrix.md](docs/matrix.md#同一个内核规则的另一个受害者node而且它没有兜底所以直接卡住)。

完整推导见 **[docs/finding.md](docs/finding.md)**(含 kernel v6.12 源码逐行链条)。

---

## 137 到底意味着什么

CI 里判「卡住」看的是 `docker stop` 之后的退出码,先把语义讲清楚:

| exit | 含义 | 说明 |
|---|---|---|
| **143** | 128 + 15(SIGTERM) | 进程**收到了** stop 信号并因此终止 → 干净 |
| **137** | 128 + 9(SIGKILL) | 宽限期走完时进程**还活着**,被强杀 → **卡住了** |
| **0** | 程序自己退出 | handler 里主动 `exit(0)` → 也没卡 |
| **2** | Go runtime 的兜底 | 见 [docs/matrix.md](docs/matrix.md) |

`docker stop --timeout N` 的流程就两步:

```
docker stop ──► SIGTERM ──► 等 N 秒 ──► SIGKILL
```

所以 **137 的准确含义是「宽限期走完了,它还活着」** —— 它没在 SIGTERM 下退出。
可能是信号根本没送到(模式①),也可能是收到了但 handler 卡住(模式②)。

### 模式 ①:为什么信号根本送不到

一个 PID namespace 有一个 init 进程(容器里的 PID 1),它有个特殊职责:
**收养孤儿并回收僵尸**。为了防止容器里任何一个进程随手就能把整个 namespace 的 init 打死,
内核定了一条规矩(`man 7 pid_namespaces`):

> 祖先 namespace 只能把「init 已建立 handler」的信号投递给子 namespace 的 init;
> 默认动作=终止的信号会被**丢弃**。只有 SIGKILL / SIGSTOP 是强制投递的。

⚠️ 注意这条规矩**不是只针对 SIGTERM** —— 默认动作=终止的信号有**一整类**
(SIGTERM / SIGHUP / SIGQUIT / SIGUSR1 …),全都一样被丢。实测:

| 运行时 | 无 `--init` 时 SIGTERM | SIGINT | SIGHUP | SIGQUIT |
|---|---|---|---|---|
| php | **137 卡** | 0 优雅 | **137 卡** | **137 卡** |
| php-fpm | 0 优雅 | 0 | **137 卡** | 0 ← FPM master **唯独没有 SIGHUP handler**,只有那个信号会卡 |
| python | **137 卡** | 130 | **137 卡** | **137 卡** |
| rust | **137 卡** | **137 卡** | **137 卡** | **137 卡** |
| java | 143 | 130 | 129 | **137 卡** ← JVM **装了** QUIT handler,但它只 dump 线程栈、不退出(模式②) |
| node | **137 卡** | **137 卡** | **137 卡** | **137 卡** ← TERM/INT:**装了** handler,但默认退出路径是「复位 SIG_DFL 再 raise」→ 被丢弃;HUP/QUIT:**压根没装** handler,第一发就被丢(2027-01-02 实测,四个信号全卡) |
| go | 2 | 2 | 2 | 2 ← Go runtime 的 `exit(2)` 兜底(TERM/INT/HUP);**SIGQUIT 那一列是另一回事** —— Go 的既定行为就是 dump 全部 goroutine 栈后 exit(2) |

→ **「把容器的 STOPSIGNAL 换成 SIGHUP 来绕过」行不通**,一样卡。
唯一有效的方向是**给程序装那个信号的 handler**,或者加 `--init`。
详见 [docs/matrix.md](docs/matrix.md#信号维度内核丢的不是sigterm是一整类信号)。

还有一个反向的坑:**JVM 收到 SIGQUIT 只 dump 线程栈、不退出**(`kill -3` 就是 jstack
的实现方式)→ `docker stop --signal=SIGQUIT` 停 Java 容器同样停不掉,只能等宽限期
后被 SIGKILL。这属于「信号递送到了但进程不退」,`--init` 也救不了。

于是当一个进程同时满足:

1. 它是 PID namespace 的 init(`/proc/<pid>/status` 的 `NSpid` 末位 == 1)
2. 它**没有** SIGTERM handler(`SigCgt` 的 bit 14 == 0)

—— 内核就把发给它的 SIGTERM **静默丢弃**了。进程根本不知道有过这回事,
自然不会退出,只能等 SIGKILL。**这就是「关机卡住」最常见的成因。**

内核的实现就三步(`kernel/fork.c:2558` → `kernel/signal.c:82` → `kernel/signal.c:1217`):

```c
/* ① kernel/fork.c:2558 —— 给 namespace init 打标记 */
			if (is_child_reaper(pid)) {          /* = 该 pid namespace 的 init */
				ns_of_pid(pid)->child_reaper = p;
				p->signal->flags |= SIGNAL_UNKILLABLE;   /* ★ */
			}

/* ② kernel/signal.c:82 —— 判定为 ignored,信号不递送 */
		if (unlikely(t->signal->flags & SIGNAL_UNKILLABLE) &&      /* ★ 条件 1 */
		    handler == SIG_DFL && !(force && sig_kernel_only(sig))) /* ★ 条件 2,3 */
			return true;

/* ③ kernel/signal.c:1217 —— force 只对 kernel-only 信号有区分度 */
		if (!task_pid_nr_ns(current, task_active_pid_ns(t))) {   /* 来自祖先 namespace */
			info->si_pid = 0;
			force = true;
		}
```

`KERNEL_ONLY_SIGNALS = SIGKILL | SIGSTOP`,所以对 SIGTERM 而言 `sig_kernel_only()` 恒为 false
→ `!(force && false)` 恒为 true → **判定只看条件 1+2,与发送方在哪个 namespace 无关**。
而 SIGKILL 因为是 kernel-only 信号,条件 ③ 反转 → **强制投递** → 这就是为什么
「只有 SIGKILL 杀得掉」。

### 模式 ②:信号送到了,但进程不退

条件 2 不成立(有 handler)→ 信号**递送得到** → 但 handler 自己的逻辑卡住了。
典型例子是 Java 的 shutdown hook:信号到了,JVM 开始跑 hook,hook 里在等数据库连接排空,
那个等待不结束,进程就不退出。

**`--init` 对模式 ② 完全无效** —— 信号已经递送到了,问题在 handler 逻辑本身。

### 那 systemd 那边为什么是「干等 90 秒」

`systemd-shutdown` 在所有 unit 停完之后由 **PID 1 把自己 `execve()` 掉**执行的:

```c
/* src/core/main.c:1612 */
        xsprintf(timeout, "--timeout=%" PRI_USEC "us", arg_defaults.timeout_stop_usec);
        const char* command_line[11] = {
                SYSTEMD_SHUTDOWN_BINARY_PATH,   /* /usr/lib/systemd/systemd-shutdown */
                table[objective],               /* reboot / poweroff / halt / kexec / exit */
                timeout,                        /* --timeout=90000000us */
                ...
        };
        execve(SYSTEMD_SHUTDOWN_BINARY_PATH, (char **) command_line, env_block);
```

然后两轮杀进程(`src/shutdown/shutdown.c:450`):

```c
log_info("Sending SIGTERM to remaining processes...");
broadcast_signal(SIGTERM, true, true, arg_timeout);

log_info("Sending SIGKILL to remaining processes...");
broadcast_signal(SIGKILL, true, false, arg_timeout);
```

SIGTERM 那一轮对杀不掉的进程**完全无效**(模式①)→ 只能等满 `arg_timeout`
(= `DefaultTimeoutStopSec`,默认 **90 秒**)→ 再发 SIGKILL 才结束。
**这 90 秒就是「关机卡住」的全部成本。**

而那行 `Waiting for process: <pid> (<comm>)` 是在等的过程中打的
(`src/shared/killall.c` 的 `log_children_not_yet_killed()`),
它在 SIGTERM 轮开始后 **10 秒**才打一次 —— 这也是我们能从时间戳反推原因的依据。

---

## 工具:`sigcheck.sh`

```bash
./sigcheck.sh <pid>            # 全部信号概览
./sigcheck.sh <pid> TERM       # 只看某个信号
```

输出示例:

```
PID 3000  TERM (信号 15): DEFAULT  → 走内核默认动作

PID 1     TERM (信号 15): BLOCKED  → 信号挂起,不递送

  ⚠ 该进程是 PID namespace 的 init (NSpid=1),但 TERM 被屏蔽了:
    → 信号会「挂起待收」,不是被丢弃 —— systemd 就是这么干的(用 signalfd 取走)。
```

namespace init 的额外提示**按那个信号的判定分情况** —— 内核只递送它「已装 handler」的信号,
所以对已经 HANDLED 的信号说「会被丢弃」是误导:

```
PID 42     TERM (信号 15): HANDLED  → 有 handler(是否真退出要实测)

  ✓ 该进程是 PID namespace 的 init (NSpid=42 1),但它给 TERM 装了 handler:
    → 内核对 namespace init 只递送「已装 handler」的信号,所以 TERM **递送得到**。
    → 会不会退出取决于 handler 自己的逻辑(要实测才知道)。
```

判定表:

| 字段 | 含义 | 位 = 1 表示 |
|---|---|---|
| `SigCgt` | caught | 装了 handler(`signal()` / `sigaction()`) |
| `SigIgn` | ignored | 显式 `SIG_IGN`,信号被丢弃 |
| `SigBlk` | blocked | 被 `sigprocmask()` 屏蔽,信号挂起 |

信号 N 对应位 N-1:`SIGTERM` = bit 14 = `0x4000`,`SIGINT` = bit 2 = `0x2`。

> **SIGTERM 的默认动作本来就是「终止」** —— 所以「没有 TERM handler」其实是好事(一发就死)。
> 真正会卡住的是 ①(有 handler 但不退出)、②(显式忽略)、③(被屏蔽)、④(namespace init)。

### 实测:哪些运行时当容器 PID 1 会卡

| 运行时 | 有 SIGTERM handler | 当容器 PID 1 会卡吗 | 依据 |
|---|---|---|---|
| Java (corretto 21) | ✅ | 不会 ✓(但 shutdown hook 卡住会卡) | 实测 |
| Go 1.23 | ✅ | 不会 ✓(退出码是 2,不是 143) | 实测 |
| **node** | ✅ | **会** ✗ | **实测**(2027-01-02)—— 见下面那条注 |
| nginx / sshd / socat / dockerd / containerd | ✅ | 不会 ✓ | 实测(nginx 为反推) |
| **php-fpm** master | ✅ | 不会 ✓(但 SIGHUP 会卡 —— 它没有 SIGHUP handler) | 源码 + 实测 |
| **Rust 1.98** | ❌ | **会** ✗ | 实测 |
| **php cli-server** | ❌ | **会** ✗ | 实测 + 源码 |
| **python3(默认)** | ❌ | **会** ✗ | 实测 |
| **C(默认,一个 handler 都不装)** | ❌ | **会** ✗ | 实测(2027-01-02)—— 见下面那条注 |
| **bash / sh** | ❌ | **会** ✗ | 实测 |

> ⚠️ **node 那行是 2027-01-02 实测推翻的**:原表写「不会 ✓」,依据只是「它装了 SIGTERM handler」。
> 实测(带 `--init` → exit 143;不带 `--init` → 卡满宽限期 → 137),并且 `SigCgt` 前后对比
> 给出直接证据:`0x0000000000004602` → `0x0000000000000602` —— **bit 14 被清掉了**,
> 说明 Node 收到 SIGTERM 后把处置复位成了 `SIG_DFL` 再 raise,**重发那一发被 PID-1 保护丢弃**
> → 进程活着 → 卡住。**「装了 handler」不等于「能退出」。**
> (TERM/INT/SIGHUP/SIGQUIT 四个信号逐个扫过,不带 `--init` **全是 137 卡**,
> 带 `--init` 分别是 143/130/129/131 —— 同一个信号,差的就是这一条规则。)

> Rust 比 Go/Java 更危险,看着反直觉但很直白:**「不装 handler」平时是优点(直接死),
> 当 namespace init 反而成了致命伤。**
>
> (Rust 并非「一个 handler 都不装」—— 它装 SIGSEGV/SIGBUS 做栈溢出保护,
> 并把 SIGPIPE 设成 SIG_IGN —— 实测 `SigIgn=0x1000`,**只有 PIPE 一个**;
> 只是恰好不装 TERM/INT/HUP/QUIT。)

判据只有两条,所以**装一个 handler 就能翻盘** —— 见下面 PoC 里的 `pythonsig` 变体:
同一门语言、同一套镜像,只差几行代码,结果从「卡住」变成「优雅退出」。

> ⚠️ **C 也在这条规律里,而且更极端**:C **没有运行时**替你装信号 handler,
> libc 启动时也不装 —— 实测 `poc/c` 的 `SigCgt`/`SigIgn`/`SigBlk` **三个掩码全是 0**
> (宿主 glibc 2.41 上复测同样是 0)。所以「C 程序」不会像 Go/Java 那样自带兜底,
> **handler 得自己写**:一个 `sigaction(SIGTERM, …)` 就够了(见 `poc/csig`)。

⚠️ **但「装了 handler」只是必要条件**。handler 装上了,**信号确实递送得到**,
可进程**退不退出**还得看 handler 自己 —— plain node 就是反例:
它装了 SIGTERM handler,信号递送得到,可它的默认退出路径是「复位 SIG_DFL 再 raise」,
重发那一发被丢弃 → 照样卡。**handler 里必须显式 `exit()`。**

> Go 那行要留意:它**不会卡**,但退出码是 **2** 而不是 143 —— Go runtime 收到 TERM 后
> 把 handler 复位成 SIG_DFL 再 raise,**内核按 PID-1 保护把这次 raise 丢了**,Go 于是走到
> `exit(2)` 兜底。**这个 exit 2 本身就是「内核丢了 SIGTERM」的证据**,不是 Go 的怪癖。
> ⚠️ 不过 **SIGQUIT 不算在内**:Go 收 SIGQUIT 的既定行为就是「dump 全部 goroutine 栈再 exit(2)」,
> 跟 PID-1 保护无关(加 `--init` 也是 2)。
> 细节见 [docs/matrix.md](docs/matrix.md)。
>
> 判定这两条条件的具体方法见 [137 到底意味着什么](#137-到底意味着什么) 那一节,
> 或直接用下面的 `sigcheck.sh`。

---

## CI 流水线

七个 job,逐层逼近真实场景:

| workflow | 验证什么 | 需要 VM? | 耗时 |
|---|---|---|---|
| [`signal-semantics.yml`](.github/workflows/signal-semantics.yml) | 内核的 PID-1 保护(根因) | 否 | 秒级 |
| [`systemd-shutdown-wait.yml`](.github/workflows/systemd-shutdown-wait.yml) | 把「会不会卡」的判定标准固化成测试 | 否 | 几分钟 |
| [`live-restore.yml`](.github/workflows/live-restore.yml) | `live-restore` 让容器活过 `docker.service` 的停止 | 否 | 1 分钟 |
| [`runtime-matrix.yml`](.github/workflows/runtime-matrix.yml) | 14 个变种的横向对比矩阵 | 否 | 3~4 分钟 |
| [`signal-sweep.yml`](.github/workflows/signal-sweep.yml) | 信号 × 停止方式 全组合 | 否 | 4~5 分钟 |
| [`systemd-services.yml`](.github/workflows/systemd-services.yml) | **systemd 服务维度**(KillMode / TimeoutStopSec / ExecStop) | 否 | 1 分钟 |
| [`qemu-reboot.yml`](.github/workflows/qemu-reboot.yml) | **全套组合**(真 reboot,208 秒那种) | **是** | 8~10 分钟 |

前六个都在 `ubuntu-latest` 上原生可跑,零 VM。⑦ 用 QEMU + KVM 起一台最小 Debian,
SSH 进去触发真关机,串口输出落文件直接抓 console。

> **为什么 systemd-shutdown 只在 VM 里跑**:它结尾会调 `reboot(RB_POWER_OFF)`。
> 直接在 runner 上跑它,有可能把关机的 runner 真的关掉(日志全丢)。
> 放进 QEMU guest 里,最坏情况也只影响 guest —— 结构上就不可能伤到 runner。

### 为什么 systemd-shutdown 只在 VM 里跑

`systemd-shutdown` 是个**独立二进制**,只在两个条件下才会跑:

1. 它自己是 PID 1(`getpid_cached() != 1` 就直接拒绝,报
   "Not executed by init (PID 1). Refusing to operate.")
2. 走完 kill 阶段 —— 而它结尾会调 `reboot(RB_POWER_OFF)`

所以在 runner 上直接跑它有风险。**这个风险是真的,不是理论上的**,
`kernel/reboot.c:723` 的门槛是:

```c
	/* We only trust the superuser with rebooting the system. */
	if (!ns_capable(pid_ns->user_ns, CAP_SYS_BOOT))
		return -EPERM;
```

检查的是 **`pid_ns->user_ns`** —— 调用者所在 PID namespace 关联的 user namespace。
而 `unshare --user --pid --fork` 时,新 PID ns 的 `user_ns` **正是新建的那个 user ns**
(`kernel/pid_namespace.c:112`),我们在里面是 mapped-root、**有** CAP_SYS_BOOT
→ `ns_capable()` 为真 → **reboot() 会真的生效**。

> ⚠️ 也就是说:直觉里「加 `--user` 更安全」是**反的**。
> `unshare --user` 让我们拿到了 reboot 所需的权限。
> (真要挡它,顺序得反过来:先建 PID ns、再建 user ns,
> 让 `pid_ns->user_ns` 停在 init_user_ns 而我们的 cred 落在子 userns ——
> `cap_capable` 遇到「目标 ns 是自己 userns 的祖先」直接返回 -EPERM。)

**结论:把这块放进 QEMU guest。** guest 里 reboot 只影响 guest,
结构上就不可能伤到 runner。见 [`qemu-reboot.yml`](.github/workflows/qemu-reboot.yml)。

---

## 文档

- **[docs/finding.md](docs/finding.md)** —— 完整调查:症状 → 根因 → 内核源码链条 → 运行时对照 → 修法
- **[docs/kernel-trace.md](docs/kernel-trace.md)** —— kernel v6.12 逐行:谁在哪一步丢弃了信号

## 参考

- `man 7 pid_namespaces`
- kernel v6.12 `kernel/fork.c` / `kernel/signal.c`
- systemd v257 `src/shutdown/shutdown.c` / `src/shared/killall.c`
- php-src `sapi/cli/php_cli_server.c`

---

## PoC:各运行时的容器关停对比

[`poc/`](poc/) 下是一套可复现的最小镜像,每个变种一个独立目录,自带 `src/` 和
`Dockerfile`(构建上下文就是该目录),互不掺杂:

| 目录 | 运行时 / 版本 | 基础镜像 | 预期(无 `--init`) |
|---|---|---|---|
| `poc/php/` | PHP **8.4** (cli-server SAPI) | `php:8.4-cli` | 137 卡住 |
| `poc/php-fpm/` | PHP **8.4** (FPM master) | `php:8.4-fpm` | **0 优雅退出**(FPM 装了 SIGTERM handler) |
| `poc/python/` | Python **3.13** (默认,无 handler) | `python:3.13-slim` | 137 卡住 |
| `poc/pythonsig/` | Python **3.13** (+SIGTERM handler) | `python:3.13-slim` | **0 优雅退出** |
| `poc/java/` | OpenJDK **21** (纯 main) | `eclipse-temurin:21-jdk` → `21-jre` | 143 优雅 |
| `poc/javahook/` | OpenJDK **21** (+卡死的 shutdown hook) | `eclipse-temurin:21-jdk` → `21-jre` | 137 卡住(模式②) |
| `poc/springboot/` | Spring Boot **3.4.5** / OpenJDK **21** | `maven:3.9-eclipse-temurin-21` → `21-jre` | 143 优雅 |
| `poc/rust/` | Rust **1.98** | `rust:1.98-slim` → `debian:bookworm-slim` | 137 卡住 |
| `poc/go/` | Go **1.23** | `golang:1.23-alpine` → `alpine:3` | 2(Go 自己的兜底,见 docs) |
| `poc/gohook/` | Go **1.23** (+`signal.Notify` 后卡死) | `golang:1.23-alpine` → `alpine:3` | 137 卡住(模式②) |
| `poc/nodehook/` | Node **22** (+`process.on('SIGTERM')` 后卡死) | `node:22-alpine` | 137 卡住(模式②) |
| `poc/node/` | Node **22** (plain,不注册监听器) | `node:22-alpine` | 137 卡住(默认退出路径「复位 `SIG_DFL` 再 raise」被 PID-1 保护丢弃) |
| `poc/c/` | C (**gcc 15 + musl libc**,一个 handler 都不装) | `alpine:3` | 137 卡住 |
| `poc/csig/` | C (**gcc 15 + musl libc**,+`sigaction(SIGTERM)`) | `alpine:3` | **0 优雅退出** |
| `poc/compare.sh` | 跑矩阵,输出 markdown 表格 + `matrix.tsv` | | |
| `poc/sweep.sh` | 跑信号 × 停止方式 全组合,输出 markdown 表格 + `sweep.tsv` | | |

每个变种目录里还有两处版本声明:

- **`poc/<变种>/VERSION`** —— 静态声明:运行时版本、基础镜像、以及**用来实测版本的 probe 命令**
- **`poc/<变种>/Dockerfile`** 的头部注释 —— 同一份信息

而 CI 跑矩阵时会**在容器里实测**版本(`docker exec` 跑 VERSION 里的 probe),
把确切版本写进 `matrix.md` / `matrix.tsv` 的「运行时版本」列 —— 所以 artifact 里
记的是**当时真正测的那个 patch 版本**,而不是写死的标签。
(rust / go 的工具链版本在构建阶段写进镜像里的 `/toolchain.version` 再读出来。)

> ⚠️ 基础镜像用的是**浮动 tag**(`php:8.4-cli` 会随 8.4.x 漂移),所以必须靠上面那个
> 实测列才能确定某次结果对应的是哪个确切版本。

```bash
cd poc && ./compare.sh          # 全部运行时
./compare.sh php python        # 只跑指定几个
```

实测方式:`docker stop --timeout 5`,看耗时和退出码 ——
`143` = 优雅退出,`137` = 被 SIGKILL 强杀(卡住了)。

**结论见 [docs/matrix.md](docs/matrix.md)** —— 要点:

> 决定会不会卡住关机的是**「那个信号最终有没有真的让进程退出」** —— 不是「会不会优雅关闭」,
> 也不只是「有没有装 SIGTERM handler」。
> SIGTERM 的默认动作本来就是终止,所以「没装 handler」平时是优点(直接死),
> **当容器 PID 1 时反而是致命伤**:内核按 `man 7 pid_namespaces` 把第一发丢了(模式①)。
> Rust / php / python / bash / **C** 属于这一类;Java(纯 main)/ Go / nginx / socat 不属于
> (Java 自己的 shutdown hook 卡住是另一种失败 —— 模式②)。
> **但「装了 handler」也不等于「不会卡」—— node 是反例**:它装了 SIGTERM handler
> (`SigCgt=0x4602`),退出路径却是「把处置复位成 `SIG_DFL` 再 raise」,
> 重发那一发因为 handler 已是 `SIG_DFL` 被 PID-1 保护丢弃 → 进程活着 → 照样卡满宽限期(模式②)。
> 完整判据:**进程是 namespace init** + **它到「默认动作=终止」这条路走不通**
> (要么压根没装 handler,要么装了却复位成 `SIG_DFL` 再重发)——
> 见上面的正文和 [docs/matrix.md](docs/matrix.md#结论)。

## 流水线清单

| workflow | 做什么 | 需要 VM? |
|---|---|---|
| `signal-semantics.yml` | 内核的 PID-1 保护(根因) | 否 |
| `systemd-shutdown-wait.yml` | 把判定标准固化成测试(用仓库自己的镜像) | 否 |
| `live-restore.yml` | live-restore 让容器活过 `docker.service` 的停止 | 否 |
| `runtime-matrix.yml` | 14 个变种的横向对比矩阵 | 否 |
| `signal-sweep.yml` | 信号 × 停止方式 全组合 | 否 |
| `systemd-services.yml` | **systemd 服务维度**(KillMode / TimeoutStopSec / ExecStop) | 否 |
| `qemu-reboot.yml` | **QEMU guest 里完整复现主机重启卡顿 + 抓 console 日志** | 是 |
