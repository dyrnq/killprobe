# 调查:为什么主机关机卡了 208 秒

> 原始现场:控制台停在
> ```
> [2408563.503628] systemd-shutdown[1]: Waiting for process: 4010576 (php)
> ```
> 从 `Reached target shutdown.target` (15:10:56) 到下一次开机 (15:14:24) 整整 **208 秒**。

## 0. 这不是推测 —— CI 里能原样复现

[`qemu-reboot.yml`](../.github/workflows/qemu-reboot.yml) 在 QEMU guest 里把三个条件凑齐
(live-restore + 容器 PID 1 不认 SIGTERM + 真关机),抓下来的串口日志:

```
[   23.548989] systemd-shutdown[1]: Sending SIGTERM to remaining processes...
[   33.555289] systemd-shutdown[1]: Waiting for process: 850 (php)
[   50.454586] systemd-shutdown[1]: Waiting for process: 2112 (php)
```

**23.5s 发 SIGTERM → 33.5s 打印 `Waiting for process`,间隔正好 10 秒** ——
与下面第 5 节从源码推出的 `date_log_child = now + 10s` 完全对上。

被等的那个进程,现场就是:

```
$ sudo docker exec offender sh -c 'grep -E "^NSpid|^SigCgt" /proc/1/status'
NSpid:	1                                   ← 它就是容器的 namespace init
SigCgt:	0000000000000002                   ← 只有 SIGINT,没有 SIGTERM
```

完整串口日志作为 artifact `qemu-console` 上传。

---

## 1. 症状

| 时刻 | 事件 |
|---|---|
| 15:10:56 | `Reached target shutdown.target - Shutdown.` |
| ~15:11:41 | dockerd 退出 → systemd-shutdown 启动 → SIGTERM 轮开始 |
| **15:11:51** (+10s) | `Waiting for process: 4010576 (php)` ← 屏幕上的那行 |
| ~15:13:11 (+90s) | SIGTERM 轮超时 → SIGKILL 轮 → php 死 |
| 15:14:24 | 卸载 + sync + 重启 → 新 boot |

截图里的 kernel 时间戳 `2408563.503628` 换算成墙钟正好是 **15:11:51**,
与「SIGTERM 轮开始后 10s 才打印 `Waiting for process`」精确吻合。

---

## 2. 涉事进程

```
$ docker inspect adminer --format '{{.Name}} {{.Config.Image}} {{json .Config.Cmd}}'
/adminer adminer:5.4.1 ["php","-S","[::]:8080","-t","/var/www/html"]

$ cat /proc/<php-pid>/status
SigBlk:  0000000000000000
SigIgn:  0000000200001000     # PIPE / TTIN / TTOU / PWR
SigCgt:  0000000000000002     # INT  ← 只有 SIGINT
```

- `entrypoint.sh` / `docker-php-entrypoint` 都是 `exec` 启动 → **php 就是容器里的 PID 1**
- 镜像 `adminer:5.4.1` 设了 `STOPSIGNAL SIGINT`
- php 的 cli-server 只装两个 handler(`sapi/cli/php_cli_server.c`):

```c
#if defined(SIGINT)
        signal(SIGINT, php_cli_server_sigint_handler);
#endif
#if defined(SIGPIPE)
        signal(SIGPIPE, SIG_IGN);
#endif
```

**没有 SIGTERM handler。**

---

## 3. 根因 A:内核丢弃了 SIGTERM

判定只有两条条件(与语言无关):

1. 进程是 **PID namespace 的 init** → `SIGNAL_UNKILLABLE` 标记
2. 该进程 **没有** SIGTERM handler → `handler == SIG_DFL`

两条同时成立 → 内核判定该信号「ignored」→ **不递送**。

完整源码链条见 [kernel-trace.md](kernel-trace.md)。

`man 7 pid_namespaces` 的说法:

> Likewise, a process in an ancestor namespace can — subject to the usual
> permission checks described in kill(2) — send signals to the "init"
> process of a child PID namespace **only if the "init" process has
> established a handler for that signal**. … SIGKILL or SIGSTOP are treated
> exceptionally: these signals are **forcibly delivered**.

而 `kill(2)` 只在 `ESRCH` 时报错 —— 内核丢弃它的情况下 **kill 返回成功** →
systemd 把它记进等待集合 → `wait_for_children()` 开始等 → 它永远不会死 →
等满 `DefaultTimeoutStopSec`(90s)→ SIGKILL 那轮才强制生效。

### 为什么 SIGINT 是有效的

php 装了 SIGINT handler → `handler != SIG_DFL` → 条件 2 不成立 → **SIGINT 会被递送**
→ `php_cli_server_sigint_handler` 置 `server.is_running = 0` → 事件循环退出。

所以镜像作者是**特意**挑了 php 唯一认的那个信号 —— `docker stop adminer` 平时是停得掉的。

---

## 4. 根因 B:live-restore 让容器活过了 docker.service 的停止

```
$ docker info --format '{{.LiveRestoreEnabled}}'
true

$ grep live-restore /etc/docker/daemon.json
    "live-restore": true,
```

`live-restore` 的设计语义就是 **daemon 掉线期间容器继续跑**(同 PID、同 uptime、
网络连接不断),下一个 daemon 起来再接管。**dockerd 收到 SIGTERM 时按设计就不停容器。**

而 `docker.service` 在这台机器上是:

```
KillMode=process          # systemd 只对 dockerd 发 SIGTERM,不管容器里的进程
TimeoutStopUSec=1min 30s
```

两者叠加 → 容器全部变孤儿继续跑,`KillMode=process` 又保证 systemd 不会补刀 →
**孤儿容器变成 systemd-shutdown 唯一的清理对象**。

### 硬证据:4 个容器从来没被 dockerd 停过

```
flakytest   ExitCode=255  FinishedAt=2026-12-31T07:14:29.828155202Z
systest     ExitCode=255  FinishedAt=2026-12-31T07:14:29.805640768Z
slowtest    ExitCode=255  FinishedAt=2026-12-31T07:14:29.817558685Z
socat-echo  ExitCode=255  FinishedAt=2026-12-31T07:14:29.836373429Z
```

`FinishedAt` = **15:14:29 CST,在新 boot(15:14:24)之后 5 秒** —— 这些容器是
**一直活到主机断电才被内核干掉的**,事后由新 boot 起来的 dockerd 标记为 exited
(255 = 无正常退出状态)。

反证很干脆:同批的 `nginx:alpine` 容器**有** SIGTERM handler,如果 dockerd 停过它,
应该是优雅退出 exit 0;它是 255 → **dockerd 一个容器都没停下来**。
`RestartPolicy=no` + `RestartCount=0` 也排除了「被自动重启过」的可能。

---

## 5. systemd-shutdown 是怎么打那行字的

`systemd-shutdown` 是 systemd 的最后一个阶段 —— 所有 unit 都停完之后,
**PID 1 把自身 `execve()` 掉**,换成这个二进制(`src/core/main.c:1612`):

```c
        xsprintf(timeout, "--timeout=%" PRI_USEC "us", arg_defaults.timeout_stop_usec);
        const char* command_line[11] = {
                SYSTEMD_SHUTDOWN_BINARY_PATH,   /* /usr/lib/systemd/systemd-shutdown */
                table[objective],               /* reboot / poweroff / halt / kexec / exit */
                timeout,                        /* --timeout=90000000us */
                ...
        };
        execve(SYSTEMD_SHUTDOWN_BINARY_PATH, (char **) command_line, env_block);
```

`execve` 保持 PID 不变 —— 这就是截图里 `systemd-shutdown[1]` 的由来。

杀进程两轮(`src/shutdown/shutdown.c:450`):

```c
log_info("Sending SIGTERM to remaining processes...");
broadcast_signal(SIGTERM, true, true, arg_timeout);

log_info("Sending SIGKILL to remaining processes...");
broadcast_signal(SIGKILL, true, false, arg_timeout);
```

`broadcast_signal()`(`src/shared/killall.c`)里有个很有意思的细节:

```c
        sigprocmask(SIG_BLOCK, &mask, &oldmask);      /* 屏蔽 SIGCHLD */
        kill(-1, SIGSTOP);                            /* ★ 先把全机进程冻住 */
        n_children_left = killall(sig, pids, send_sighup);
        kill(-1, SIGCONT);                            /* ★ 再解冻 */
```

**先把全机进程冻结**,避免遍历 `/proc` 发信号时的状态竞态,发完再解冻。

`killall()` 用 `ignore_proc()` 排除: PID 1 自己、内核线程、cgroup 上带
`user.survive_final_kill_signal` xattr 的、**`argv[0][0] == '@'`** 的
(见 https://systemd.io/ROOT_STORAGE_DAEMONS)。

那行日志的出处(`src/shared/killall.c`):

```c
static void log_children_not_yet_killed(Set *pids) {
        ...
        log_warning("Waiting for process: %s", lst_child);
}
```

三个值得记的细节:

1. **不是立刻打** —— 要等 `min(10s, timeout/2)` 之后才打**一次**
   (`date_log_child = 0` 后不再打)。90s timeout → 10s 后才出现。
2. **怎么判断进程还活着** —— 自己的子进程用 `waitpid(WNOHANG)` 收割;
   **不是自己孩子的**(比如容器里的)用 `kill(pid, 0)` 探活,返回 `ESRCH` 才算死。
3. **等待方式** —— `sigtimedwait(&{SIGCHLD}, &ts)` 带超时地睡。

### 超时值从哪来

```
arg_defaults.timeout_stop_usec  →  --timeout=90000000us
```

即 **`DefaultTimeoutStopSec=`**(manager 级默认值):

```bash
$ systemctl show --property=DefaultTimeoutStopUSec
DefaultTimeoutStopUSec=1min 30s        # ← 90s,和现象吻合
```

调小(全局,止血用):

```bash
# /etc/systemd/system.conf.d/*.conf
[Manager]
DefaultTimeoutStopSec=20s
```

---

## 6. 修法

### 根治:给容器加 `--init`

```bash
docker rm -f adminer
docker run -d --name adminer --init --restart always -p 8080:8080 adminer:5.4.1
```

`--init` 的真实作用**不是**「让 php 收到 SIGTERM」(这个 `php -S` 进程的 cli-server SAPI 只装了
SIGINT;而且官方 `php:8.4-cli` 镜像默认没启用 pcntl,那个容器里的 php 连注册 SIGTERM handler
的 API 都没有),
而是:

> 让 php **不再是 namespace init** → `SIGNAL_UNKILLABLE` 不再设置 → 条件 1 不成立
> → 落到 `sig_handler_ignored(SIG_DFL, SIGTERM)` → SIGTERM 不是 kernel-ignore 信号
> → **不忽略 → 递送 → 默认动作=终止 → 立即死**

一句话:**`--init` 是把「内核保护」这层壳摘掉,让 SIGTERM 的默认动作恢复生效。**

顺带还解决了「收养孤儿 + 回收僵尸」—— 应用通常不写这逻辑,当 init 时僵尸会在容器里堆积。

### 减轻:live-restore 的取舍

```jsonc
// /etc/docker/daemon.json
{
    // 关掉:dockerd 收到 SIGTERM 时会正常停容器 → 主机关机快、容器优雅退出
    // 代价:失去"docker 重启/升级时容器不中断"这个特性
    "live-restore": false
}
```

但更推荐的是**配合 `--init` 一起用** —— 两者正交:
`--init` 修「容器 PID 1 收不到 SIGTERM」,`live-restore` 决定「谁来负责停容器」。

### 让 dockerd 能在 90s 内完成优雅停止

阶段 ① 卡满的直接原因很可能是 2 个 MySQL 容器关库慢。给它们缩短 stop grace period
(`docker run --stop-timeout 20`)。注意:Docker 28 之前 `docker update` 不支持
`--stop-timeout` / `--stop-signal`。

---

## 6.5 别把「语言不支持」和「这个进程没装」混为一谈

判定条件 ② 问的是**这个进程**装没装 handler,不是**这门语言**支不支持。以 PHP 为例,
三个场景结论完全不同:

| 场景 | SIGTERM handler | 装在哪(php-src PHP-8.4) | 当容器 PID 1 会卡吗 |
|---|---|---|---|
| **FPM master** | ✅ 有 | `sapi/fpm/fpm/fpm_signals.c:208` → `sigaction(SIGTERM, &act, 0)` | **不会**(docker stop 能优雅排空) |
| **PHP CLI(装了 pcntl)** | ✅ 可注册 | `ext/pcntl/pcntl.c` `pcntl_signal()` 接受 1..num_signals | 看有没有注册 |
| **php cli-server SAPI**(adminer 用的) | ❌ 没有 | `sapi/cli/php_cli_server.c:2926` 只有 `signal(SIGINT,…)` + `signal(SIGPIPE, SIG_IGN)` | **会** |

还有一层:**官方 `php:8.4-cli` 镜像默认没启用 pcntl**,实测
`php -r 'var_dump(function_exists("pcntl_signal"));'` → `bool(false)`
→ 那个容器里的 php **连注册 SIGTERM handler 的 API 都不存在**。

所以「PHP 没有 SIGTERM handler」是个讹传:它把 **FPM / Web 请求上下文**的限制
和 `register_shutdown_function()`(那是 shutdown 回调,不是信号 handler,也不响应 SIGTERM)
跟 cli-server 混为一谈了。**FPM master 是有 SIGTERM handler 的**。

**判据始终是「那个进程的 `SigCgt` bit 14 是不是 1」** —— 与语言无关。

### 而且连「这个进程装了 SIGTERM handler」都不够 —— 得是**那个具体的信号**

CI 实测(`poc/php-fpm/` 变种,FPM master 当容器 PID 1;
判定文案跟 `poc/sweep.sh` 的输出**逐字**一致,耗时/exit 取 CI artifact `signal-sweep`):

| 信号 | 耗时 | exit | 判定 | 原因 |
|---|---|---|---|---|
| SIGTERM | 0.0s | 0 | 自行退出 | FPM 装了 `sigaction(SIGTERM,…)` |
| SIGINT | 0.0s | 0 | 自行退出 | FPM 装了 |
| SIGQUIT | 0.0s | 0 | 自行退出 | FPM 装了 |
| **SIGHUP** | **5.0s** | **137** | **被 SIGKILL 强杀(卡住)** | **FPM 没装 SIGHUP handler** → 默认动作=终止 → 被内核丢弃 |

FPM 的信号表(`sapi/fpm/fpm/fpm_signals.c:208`):

```c
	if (0 > sigaction(SIGTERM,  &act, 0) ||
	    0 > sigaction(SIGINT,   &act, 0) ||
	    0 > sigaction(SIGUSR1,  &act, 0) ||
	    0 > sigaction(SIGUSR2,  &act, 0) ||
	    0 > sigaction(SIGCHLD,  &act, 0) ||
	    0 > sigaction(SIGQUIT,  &act, 0)) {
```

**没有 SIGHUP。** 所以 FPM 容器虽然「有 SIGTERM handler」,换个 SIGHUP 去停照样卡死。

实测掩码(2027-01-02 复跑):`SigCgt=0x0000000000014a06` / `SigIgn=0x0000000000001000`
→ 捕获的正是 TERM(bit14)、INT(bit1)、QUIT(bit2)、USR1(bit9)、USR2(bit11)、CHLD(bit16),
**bit0(HUP)确实没置位** ✓ —— 源码预测与掩码、行为三者对上了。

**这条结论可以从源码预测,实测完全吻合** —— 是整套理论最强的一次验证:
判据不是「这门语言支不支持」,不是「这个进程支不支持 SIGTERM」,
而是「**这个进程为这个具体的信号装了 handler 没有**」。

---

## 7. 不是 php 特有的问题

判定只看两条条件,与语言无关。实测:

| 运行时 | `SigCgt` | 捕获的信号 | 当容器 PID 1 会卡吗 |
|---|---|---|---|
| Java (corretto 21) | `0x101005ccf` | …, **TERM**, **QUIT**, … | 不会 ✓(但 SIGQUIT 卡,见 §8) |
| Go 1.23.12 | `0xfffffffd7fc1feff` | …, **TERM**, … | 不会 ✓(退出码是 2) |
| **node** | `0x4602` | …, **TERM**, … | **会** ✗ ← 见下面的「⚠️ 别把 node 归到『装了 handler 就安全』」 |
| socat | `0x146ef` | …, **TERM**, … | 不会 ✓ |
| **Rust 1.98.1** | `0x440` | BUS, SEGV | **会** ✗ |
| **php cli-server** | `0x2` | INT | **会** ✗ |
| **python3(默认)** | `0x2` | INT | **会** ✗ |
| **bash** | `0x10002` | INT, CHLD(**无 TERM**) | **会** ✗ |
| **C**(默认,gcc 15.2.0 + musl 1.2.6) | `0x0` | **无** —— 一个 handler 都不装 | **会** ✗ |
| **C**(+`sigaction(SIGTERM)`) | `0x4000` | TERM | **不会** ✓ |

**Rust 比 Go/Java 更危险** —— 看着反直觉但很直白:
Rust std **不装** SIGTERM/INT/HUP/QUIT handler(它装的是 SIGSEGV/SIGBUS 做栈溢出保护,
另外把 SIGPIPE 设成 SIG_IGN)→ 这几个信号走默认动作(终止)→ 非 init 时秒死 ✓;
**当 namespace init 时内核把信号丢了 → 只能等 SIGKILL → 卡满超时** ✗。

> **「不装 handler」平时是优点(直接死),当 PID 1 反而成了致命伤。**

**C 比 Rust 还极端一档 —— 它连运行时都没有。**
实测 C 程序启动时 `SigCgt`/`SigIgn`/`SigBlk` **三个掩码全是 0**
(musl;宿主 glibc 2.41 上复测同样是 0):**libc 不替程序装 handler**,
也没有「退出路径走不通时的兜底」(Go 的 `exit(2)`)。
→ SIGTERM 走默认动作(终止)→ 当 namespace init 时**第一发就被内核丢弃** → 卡满超时 ✗。
装上一个 `sigaction(SIGTERM, …)` 就翻盘(掩码变成 `0x4000`,**正好一个位**):
信号递送得到、handler 里 `_exit(0)` → 退出码 **0** ✓。
⚠️ 但**只覆盖装的那一个信号**:SIGINT/SIGHUP/SIGQUIT 仍没装 handler → 照样卡(见 §7 的 sweep)。

⚠️ **别把「装了 handler」当成安全保证 —— node 就是反例(2027-01-02 实测推翻)。**

原来这表里 node 那行写的是「不会 ✓」,依据只是「它装了 SIGTERM handler」。实测不成立:

| 场景 | 结果 |
|---|---|
| plain node 当 namespace init,收 SIGTERM | **卡住**(137)—— 进程仍在 `running` |
| plain node 带 `--init`,`docker stop` | exit **143** —— 信号正常递送,默认动作=终止 |

四个信号逐个扫过(`docker stop --timeout 5 --signal=X`;CI artifact `signal-sweep`,
run 53274233680),**不带 `--init` 全卡、带 `--init` 全秒退**:

| 信号 | 无 `--init` | 有 `--init` | 成因 |
|---|---|---|---|
| SIGTERM | **137 卡**(5.0s) | 143(0.1s) | 装了 handler → 复位 `SIG_DFL` 再 raise → 重发被丢 |
| SIGINT | **137 卡**(5.0s) | 130(0.1s) | 同上 |
| SIGHUP | **137 卡**(5.0s) | 129(0.0s) | **压根没装** handler → 第一发就被丢 |
| SIGQUIT | **137 卡**(5.1s) | 131(0.3s) | 同上 |

直接证据是 `SigCgt` 的前后对比(node:22-alpine,当 namespace init):

```
发信号前:  SigCgt: 0000000000004602     ← bit 14(SIGTERM)置位
发 SIGTERM
发信号后:  SigCgt: 0000000000000602     ← bit 14 被清掉,其余位(USR1/SEGV)不变
```

**Node 收到 SIGTERM 后把处置复位成了 `SIG_DFL` 再 raise** —— 而重发那一发,
handler 已经是 `SIG_DFL` → **被 PID-1 保护丢弃** → 进程活着 → 卡住。

这两步的出处是 Node 的源码(v22.24.0 `src/node.cc`):

```c
// src/node.cc:501   RegisterSignalHandler(int signal, sigaction_cb handler, bool reset_handler)
  sa.sa_flags = reset_handler ? SA_RESETHAND : 0;   // ★ handler 被调用时,处置自动复位成 SIG_DFL

// src/node.cc:666
  RegisterSignalHandler(SIGINT,  SignalExit, true);   // reset_handler = true
  RegisterSignalHandler(SIGTERM, SignalExit, true);

// src/node.cc:184
void SignalExit(int signo, siginfo_t* info, void* ucontext) {
  ResetStdio();
  raise(signo);   // ★ 此时处置已是 SIG_DFL → 普通进程走默认动作(终止),namespace init 被 PID-1 保护丢弃
}
```

`SA_RESETHAND` 正是 `SigCgt` 里 bit 14 被清掉的原因 —— **实测和源码对上了**。

跟 Go 的 `dieFromSignal`(`setsig(sig, _SIG_DFL); raise(sig)`)是**同一个套路**,
区别只在 Go 后面还有 `exit(2)` 兜底,Node 没有 → **Go 秒退(退出码 2),Node 直接卡住**。

顺带把「信号到底递送到了没有」也钉死了(用**有**监听器的 node):

```
node -e "process.on('SIGINT',()=>{console.log('GOT-SIGINT-HANDLER-RAN');process.exit(0)})"
当 namespace init,收 SIGINT → 容器日志:GOT-SIGINT-HANDLER-RAN
```

**handler 跑起来了 → 信号递送得到了 → 「没装 handler 就丢弃」这条规则不适用于它。**

所以判定条件要写成完整的一句话:

> **进程是 namespace init** + **它到「默认动作=终止」这条路走不通**
> —— 要么压根没装 handler(内核丢弃第一发),
> 要么它装了 handler 但把处置复位成 `SIG_DFL` 后重发(内核丢弃重发那一发)。

Python 唯一比 php 强的地方:装 handler 只需一行

```python
signal.signal(signal.SIGTERM, lambda *a: sys.exit(0))
```

### 证据分级:哪些是实测,哪些是源码,哪些是反推

| 结论 | 依据 |
|---|---|
| 各运行时的 `SigCgt`/`SigIgn`/`SigBlk` | **实测**(`/proc/<pid>/status`,原始十六进制) |
| php cli-server 只装 SIGINT + SIGPIPE | **源码** `sapi/cli/php_cli_server.c:2926` |
| FPM master 装 TERM/INT/USR1/USR2/CHLD/QUIT,**没有 SIGHUP** | **源码** `sapi/fpm/fpm/fpm_signals.c:208` + **实测**(SIGHUP 确实卡) |
| `php:8.4-cli` 镜像默认没启用 pcntl | **实测** `function_exists("pcntl_signal")` → `bool(false)` |
| Java 装了 TERM/INT/HUP/**QUIT**(共 11 个:含 ILL/BUS/FPE/SEGV/USR2/PIPE/XFSZ) | **实测掩码** `SigCgt=0x101005ccf`(QUIT 对应 bit 2 置位);JVM 的信号表没直接读源码 |
| Java 收 SIGQUIT 后**不退出** | **实测**(signal-sweep:java + SIGQUIT → 137,加 `--init` 也一样)→ 是**模式②**,不是内核丢信号 |
| **node 装了 TERM handler,当 namespace init 收 SIGTERM 照样卡** | **实测**(无 `--init` → 137 且进程仍在 `running`;带 `--init` → 143)+ **`SigCgt` 前后对比** `0x4602`→`0x0602`(bit 14 被清掉 = 处置已复位成 `SIG_DFL`)+ **源码**(Node v22.24.0 `src/node.cc:501` `RegisterSignalHandler(…, reset_handler=true)` → `sa.sa_flags = SA_RESETHAND`;`src/node.cc:184` `SignalExit` → `raise(signo)`)—— 「复位之后再 raise」这一步是**源码**,「重发那一发被 PID-1 保护丢弃」是**实测 + 内核规则**(`man 7 pid_namespaces`) |
| node 的 SIGINT **递送得到**(装了 handler 的 namespace init 收得到) | **实测**(带监听器的 node 收到 SIGINT 后打印 `GOT-SIGINT-HANDLER-RAN` 并自行退出) |
| Go 收 SIGQUIT → exit 2 是**它自己的既定行为**,与 PID-1 保护无关 | **实测**(stderr 里有 `SIGQUIT: quit` + 105 行 goroutine dump;加 `--init` 也是 2) |
| C 程序启动时**一个 handler 都不装**(`SigCgt`/`SigIgn`/`SigBlk` 全空) | **实测**(`/proc/<pid>/status`:musl 1.2.6 容器里三个掩码全是 `0x0`;宿主 glibc 2.41 上复测同样是 `0x0`)—— **libc 不替程序装 handler**,也没有兜底 |
| C 装 `sigaction(SIGTERM)` 后当容器 PID 1 不卡(退出码 0) | **实测**(掩码 `SigCgt=0x4000` —— 正好一个位;matrix 行 `c`/`csig`;sweep:`csig` 的 SIGTERM → 0,其余三个信号仍卡) |
| nginx 有 SIGTERM handler | **实测反推**(它的容器退出码是 255 而非 0 → 没被优雅停过 → 反倒说明 dockerd 根本没停它) |

完整实测数据见 [matrix.md 的掩码表](matrix.md#各运行时的信号掩码实测)。

---

## 8. Java 的另一种失败模式

JVM 装了 SIGTERM handler → 信号**递送得到** → 但 JVM 会先跑 **shutdown hook** 再退出。
hook 卡住 = 照样卡:

```java
Runtime.getRuntime().addShutdownHook(new Thread(() -> {
    try { Thread.sleep(600000); } catch (Exception e) {}
}));
```

实测:3 秒后进程仍存活,JVM 在跑 hook。

⚠️ **别把 JVM 的 SIGQUIT 归到模式①**:JVM **装了** SIGQUIT handler
(`SigCgt=0x101005ccf`,QUIT 对应 bit 2 置位),信号是**递送到了**的 ——
只是那个 handler 的动作是「dump 线程栈」(`kill -3` 就是 `jstack` 的实现方式),
**不退出** → 属于模式②,加 `--init` 也救不了。

所以**「关机卡住」有两种独立模式**,修法完全不同 —— 见 README 的对照表。

---

## 9. 怎么自己复核

```bash
pid=$(docker inspect <cid> --format '{{.State.Pid}}')
grep -E '^NSpid|^SigCgt|^SigIgn|^SigBlk|^State' /proc/$pid/status
```

- `NSpid` 末位 == 1 → 它是 namespace init
- `SigCgt` bit 14 == 0 → 没有 SIGTERM handler
- 两条同时成立 → **确诊会卡**

或者直接用 [`../sigcheck.sh`](../sigcheck.sh)。
