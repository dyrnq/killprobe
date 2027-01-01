# 横向对比:各运行时作为容器 PID 1 时的关停行为

> 这份表是**结论**;实际数字由 CI 每次跑 [`runtime-matrix.yml`](../.github/workflows/runtime-matrix.yml)
> 现算(见 job 产出的 `matrix.md` artifact)。
> 判据与源码链条见 [finding.md](finding.md)。

## 测法

```bash
docker run -d [--init] <image>          # 应用作为容器 PID 1
docker stop --timeout 5 <name>           # 看耗时和退出码
```

- `exit 143` = SIGTERM 生效,进程优雅退出
- `exit 137` = 宽限期(5s)耗尽后被 **SIGKILL 强杀** —— 也就是「关机会卡住」

## 实测矩阵

> CI 实跑(`runtime-matrix.yml` → artifact `runtime-matrix`),2026-12-31。
> `STOP_TIMEOUT=5`;**应用 NSpid 末位** = 1 表示应用自己就是容器的 namespace init。
> 表格里是显示名,`matrix.tsv` 里是运行时 key。

| 运行时 | --init | stop 信号 | 运行时版本 | 应用有 SIGTERM handler | 应用 NSpid 末位 | stop 耗时 | exit | 判定 |
|---|---|---|---|---|---|---|---|---|
| **php(cli-server)** | no | SIGTERM | **8.4.29** | 无 | 1 | 5.1s | 137 | **卡住 ✗** |
| **php(cli-server)** | yes | SIGTERM | **8.4.29** | 无 | 7 | 0.0s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **php(cli-server)** | no | SIGINT | **8.4.29** | 无 | 1 | 0.1s | 0 | 正常退出 ✓ |
| **php(cli-server)** | yes | SIGINT | **8.4.29** | 无 | 7 | 0.0s | 0 | 正常退出 ✓ |
| **python3(默认)** | no | SIGTERM | **3.13.18** | 无 | 1 | 5.1s | 137 | **卡住 ✗** |
| **python3(默认)** | yes | SIGTERM | **3.13.18** | 无 | 7 | 0.0s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **java(纯 main)** | no | SIGTERM | **21.0.13.1** | 有 | 1 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **java(纯 main)** | yes | SIGTERM | **21.0.13.1** | 有 | 8 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **javahook** | no | SIGTERM | **21.0.13.1** | 有 | 1 | 5.1s | 137 | **卡住 ✗** |
| **javahook** | yes | SIGTERM | **21.0.13.1** | 有 | 7 | 5.1s | 137 | **卡住 ✗** |
| **springboot** | no | SIGTERM | **21.0.13.1** | 有 | 1 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **springboot** | yes | SIGTERM | **21.0.13.1** | 有 | 7 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **rust** | no | SIGTERM | **1.98.1** | 无 | 1 | 5.1s | 137 | **卡住 ✗** |
| **rust** | yes | SIGTERM | **1.98.1** | 无 | 7 | 0.0s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **go** | no | SIGTERM | **1.23.12** | 有 | 1 | 0.1s | 2 | **异常退出码 2** |
| **go** | yes | SIGTERM | **1.23.12** | 有 | 7 | 0.0s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **python3(+TERM handler)** | no | SIGTERM | **3.13.18** | 有 | 1 | 0.1s | 0 | 正常退出 ✓ |
| **python3(+TERM handler)** | yes | SIGTERM | **3.13.18** | 有 | 7 | 0.1s | 0 | 正常退出 ✓ |
| **go(+Notify 卡死)** | no | SIGTERM | **1.23.12** | 有 | 1 | 5.1s | 137 | **卡住 ✗** |
| **go(+Notify 卡死)** | yes | SIGTERM | **1.23.12** | 有 | 7 | 5.1s | 137 | **卡住 ✗** |
| **node(+TERM 卡死)** | no | SIGTERM | **22.24.0** | 有 | 1 | 5.1s | 137 | **卡住 ✗** |
| **node(+TERM 卡死)** | yes | SIGTERM | **22.24.0** | 有 | 7 | 5.1s | 137 | **卡住 ✗** |

**`NSpid` 末位这一列把判定标准直接可视化了**:无 `--init` 时是 **1**(应用就是容器的
namespace init,受 PID-1 保护),加 `--init` 后变成 **7**(降为普通进程)。

### 两组对照把结论钉死

**A. 同一门语言,只差一个 handler**

| | 无 `--init` | 有 `--init` |
|---|---|---|
| **python3(默认)** | 5.1s → **137 卡住** ✗ | 0.0s → 143 ✓ |
| **python3(+TERM handler)** | **0.0s → 0 正常退出** ✓ | 0.0s → 0 ✓ |

**同一门语言、同一套镜像,只差几行代码,结果从「卡住」变成「优雅退出」。**
→ **决定权在写法,不在语言。**

**B. 模式② 的三个独立实现**

| | 无 `--init` | 有 `--init` |
|---|---|---|
| **javahook**(JVM shutdown hook 卡死) | 137 ✗ | **137** ✗ |
| **go + Notify 卡死**(signal.Notify 后不退出) | 137 ✗ | **137** ✗ |
| **node + TERM 卡死**(process.on 后不退出) | 137 ✗ | **137** ✗ |

三个完全不同的运行时、不同的信号机制,**加不加 `--init` 都一样卡住** ——
因为信号**递送到了**,问题在 handler 逻辑。`--init` 只修模式①。

### go 的 exit 2:不是 bug,是 Go runtime 的兜底 —— 而且是同一个内核规则

go 在无 `--init` 时退出码是 **2**(不是 143 也不是 137),且**没有任何 fatal 输出**。
原因在 Go 自己的 runtime 里(`go1.23.1 src/runtime/signal_unix.go:932`):

```go
// dieFromSignal kills the program with a signal.
// This provides the expected exit status for the shell.
func dieFromSignal(sig uint32) {
	unblocksig(sig)
	atomic.Store(&handlingSig[sig], 0)
	raise(sig)                       // ① 带着自己的 handler 再 raise

	osyield(); osyield(); osyield()   // ② 给别的线程机会

	// If that didn't work, try _SIG_DFL.
	setsig(sig, _SIG_DFL)
	raise(sig)                       // ③ 换成默认动作(=终止)再 raise

	osyield(); osyield(); osyield()

	// If we are still somehow running, just exit with the wrong status.
	exit(2)                          // ④ 还活着 → 兜底 exit(2)
}
```

**③ 才是关键**:Go 把 handler 换成 `SIG_DFL` 后再 raise,此时信号的动作是「终止」——
但**进程是 PID namespace 的 init,内核按规定丢弃「默认动作=终止」的信号**
(就是本课题那条规则)→ ③ 也不生效 → 落到 ④ 的 `exit(2)`。

**Go runtime 自己知道"我可能死不掉",所以留了这个兜底。**

本地对照(go1.23.1 静态二进制):

| 场景 | 退出码 |
|---|---|
| go 是 PID namespace 的 init | **2** —— 内核丢弃 SIGTERM → Go 落到 `exit(2)` 兜底 |
| go 是普通进程 | **143** —— 信号正常递送,默认动作=终止 |

**所以这一行不是异常,恰恰是本课题的第三个独立佐证**:
php 是「信号递送不到」,javahook 是「递送到了但不退出」,
go 则是 **Go 自己撞上了同一条内核规则,只能以 exit(2) 收场**。

## 各运行时的信号掩码(实测)

> 直接读 `/proc/<pid>/status` 的 `SigCgt`/`SigIgn`/`SigBlk`(原始十六进制,**不带 `0x` 前缀**,
> 按 16 进制解)。这一节是整套判定的**原始证据**,不是推断。
>
> ⚠️ 掩码是**逐线程**的;下面取的是主线程。`SigCgt` 与 `SigIgn` 互斥,
> 同一信号不会同时出现。

| 运行时 | 捕获(handler) | 忽略(SIG_IGN) | 有 TERM handler? | 来源 |
|---|---|---|---|---|
| **Go 1.23.1** | **25 个**:HUP, INT, QUIT, ILL, TRAP, ABRT, BUS, FPE, USR1, SEGV, USR2, PIPE, ALRM, **TERM**, STKFLT, CHLD, URG, XCPU, XFSZ, VTALRM, PROF, WINCH, IO, PWR, SYS | 无 | ✅ 有 | 实测 `0xfffffffd7fc1feff` |
| **node** | INT, USR1, SEGV, **TERM** | PIPE, XFSZ | ✅ 有 | 实测 `0x0000000100004602` / `0x0000000001001000` |
| **Java** (corretto 21) | INT, QUIT, ILL, BUS, FPE, SEGV, USR2, PIPE, **TERM** | — | ✅ 有 | 实测 `0x0000000101005ccf` |
| **socat** | …, **TERM**, … | — | ✅ 有 | 实测 `0x00000000000146ef` |
| **Rust 1.98.1** | **BUS, SEGV**(栈溢出保护) | QUIT, ILL, TRAP, ABRT, USR1, **PIPE** | ❌ 无 | 实测 `0x0000000000000440` |
| **python3**(默认) | INT | **PIPE**, XFSZ | ❌ 无 | 实测 + `signal.getsignal()` 自报 |
| **bash** | INT, CHLD(屏蔽 CHLD) | 无 | ❌ 无 | 实测 |
| **php** cli-server | INT | PIPE | ❌ 无 | 实测 `0x0000000000000002` |
| **php-fpm** master | TERM, INT, USR1, USR2, CHLD, QUIT —— **没有 SIGHUP** | — | ✅ 有 | 源码 `sapi/fpm/fpm/fpm_signals.c:208` |

几个容易看错的点:

- **Rust 不是「一个 handler 都不装」** —— 它装 SIGSEGV/SIGBUS(栈溢出保护),
  并把 SIGPIPE 设成 `SIG_IGN`(`std/src/sys/pal/unix/mod.rs` 的 `sigpipe::DEFAULT =>
  (false, Some(libc::SIG_IGN))`)。只是**恰好不装** TERM/INT/HUP/QUIT。
- **Python 额外忽略 SIGPIPE 和 SIGXFSZ** —— `signal.getsignal(SIGPIPE)` 返回 `SIG_IGN`。
- **Go 的 handler 覆盖面极广(25 个)**,但它的退出路径不是「优雅」而是 `exit(2)` 兜底。

## 信号维度:内核丢的不是「SIGTERM」,是**一整类**信号

> `signal-sweep.yml` 实测(`docker stop --signal=X --timeout 5`,artifact `signal-sweep`),
> 2026-12-31。

| 运行时 | --init | SIGTERM | SIGINT | SIGHUP | SIGQUIT |
|---|---|---|---|---|---|
| **php(cli-server)** | no | **137 卡** | 0 | **137 卡** | **137 卡** |
| **php(cli-server)** | yes | 143 | 0 | 129 | 131 |
| **python3(默认)** | no | **137 卡** | 130 | **137 卡** | **137 卡** |
| **python3(默认)** | yes | 143 | 130 | 129 | 131 |
| **rust** | no | **137 卡** | **137 卡** | **137 卡** | **137 卡** |
| **rust** | yes | 143 | 130 | 129 | 131 |
| **java(纯 main)** | no | 143 | 130 | 129 | **137 卡** |
| **java(纯 main)** | yes | 143 | 130 | 129 | **137 卡** |

**这张表把结论从「SIGTERM」推广开了:**

内核对 PID namespace init 的限制是「**只有它显式装了 handler 的信号才递送**」,
而**默认动作=终止的信号有一整类**:SIGTERM、SIGHUP、SIGQUIT、SIGUSR1…
这些全都会被丢弃,不只是 SIGTERM。

于是:

| 观察 | 解释 |
|---|---|
| php 无 `--init`:TERM/HUP/QUIT 全卡,只有 INT 逃出 | php cli-server 只装了 `SIGINT` 和 `SIGPIPE` handler |
| python 无 `--init`:同上 | Python 默认只装 `SIGINT`(转 KeyboardInterrupt) |
| rust 无 `--init`:**四个全卡** | Rust std **不装** TERM/INT/HUP/QUIT handler(只装 SIGSEGV/SIGBUS 做栈溢出保护,另外把 SIGPIPE 设成 SIG_IGN) |
| **java 无 `--init`:只有 SIGQUIT 卡** | **JVM 装了 TERM/INT/HUP,但没装 QUIT** → 同一个 JVM,换个信号就卡 |

### 实务上的结论

**「把容器的 STOPSIGNAL 从 SIGTERM 换成 SIGHUP 来绕过」是行不通的** —— SIGHUP 的默认动作
同样是终止,同样被内核丢。实测 php 在 SIGHUP 下一样卡满宽限期。

真正有效的只有两条:

1. **给程序装那个信号的 handler**(本质就是「让程序认这个信号」)
2. **加 `--init`** —— 实测全部变体、全部信号都秒退(78~96ms)

**加了 `--init` 之后**,退出码就是标准的 `128+信号号` 了:
SIGHUP→129、SIGQUIT→131、SIGINT→130、SIGTERM→143 —— 干净利落。

### 两个「信号递送到了但进程不退」的样本

上面 java 那行 **SIGQUIT 卡住**尤其值得单独说 —— 它**不是**内核丢信号,而是 JVM 自己的行为:

> **JVM 收到 SIGQUIT 只 dump 线程栈,不退出。** (`kill -3 <pid>` 就是 `jstack` 的
> 实现方式 —— 给 JVM 发 SIGQUIT 拿到的是线程栈,进程继续跑。)

所以 `docker stop --signal=SIGQUIT` 停一个 Java 容器,信号是**递送到了**的,
但 JVM 压根不打算退出 → 只能等宽限期耗尽后 SIGKILL → **137**。

加上 `--init` 也一样(实测 `java + SIGQUIT + --init` → 5097ms → 137)。

这和 `nodehook`(handler 故意卡住)是同一类 —— **模式②**。

### 停止方式的对比

| 方式 | 耗时 | exit | 说明 |
|---|---|---|---|
| `docker stop --signal=X --timeout 5` | 见上表 | 见上表 | 先信号,等宽限期,再强杀 |
| `docker kill` | **~80ms** | **137** | 直接 SIGKILL,不等宽限期 |
| `docker rm -f` | ~85ms | (已删除) | 强杀 + 删除 |

`docker kill` / `rm -f` **永远秒退** —— 因为 SIGKILL 是唯一能**终止**进程的、对 namespace init
**强制投递**的信号(内核只豁免 PIDKILL 和 SIGSTOP 两个;SIGSTOP 虽也强制投递,但它不终止进程)。
代价是没有任何优雅关闭的机会。

## 结论

**1. 决定会不会卡住关机的是「有没有 SIGTERM handler」,不是「会不会优雅关闭」。**

SIGTERM 的默认动作本来就是终止。装了 handler 反而要靠 handler 自己去退(可能卡);
没装 handler 的话,只要不是 namespace init,一发就死 —— **快得很**。

**2. Rust 比 Go/Java 更危险,看着反直觉但很直白。**

Rust std 不注册 SIGTERM handler → 默认动作=终止:
- 不在 namespace init 位置 → 秒死 ✓
- **当 namespace init → 内核按「没 handler 就丢弃」的规则把 SIGTERM 丢了 → 只能等 SIGKILL → 卡满超时** ✗

> **「不装 handler」平时是优点,当 PID 1 反而是致命伤。**

**3. Go 的信号**递送得到**,但它的退出方式不优雅。**

实测 Go runtime 给 **25 个**信号都装了 handler(几乎全部,含 TERM/HUP/QUIT/USR1),
目的是支持 `os/signal.Notify`。但没订阅者时,TERM 这类走 `dieFromSignal`:

```go
	setsig(sig, _SIG_DFL)
	raise(sig)          // ← 已经是 SIG_DFL,但进程是 namespace init → 内核丢弃
	...
	// If we are still somehow running, just exit with the wrong status.
	exit(2)
```

**Go 的 exit 2 本身就是「内核把 SIGTERM 丢了」的证据** —— 不是 Go 的怪癖,
是它走到兜底路径了。

**3.5 一旦装了 handler,就轮到你负责退出了 —— 而且 `--init` 帮不上忙。**

`python3 + TERM handler` 说明「handler 能救你」;但 `go + Notify 卡死` 和
`node + TERM 卡死` 说明「handler 也能害你」:

- Go 一旦 `signal.Notify`,就**不再自动终止**了 —— 退不退全看你的 handler
- Node 一旦注册 `process.on('SIGTERM')`,默认的终止行为就被抑制

两者都有 TERM handler(信号递送得到),但 handler 卡住 → 进程不退 → 有无 `--init`
都是 137。**`--init` 只修模式①。**

**4. Java 有另一种失败模式(模式②)。**

JVM 有 handler → 信号递送得到 → 但会先跑 **shutdown hook** 再退出。hook 卡住照样拖住关机:

```java
Runtime.getRuntime().addShutdownHook(new Thread(() -> {
    try { Thread.sleep(600000); } catch (Exception e) {}
}));
```

实测:3 秒后进程仍存活,JVM 在跑 hook。Spring Boot 用的就是这条路
(`AbstractApplicationContext#registerShutdownHook`),所以 **hook 里做「等连接池排空」
这类可能卡住的事**,就会把主机关机拖住 —— 而且此时信号是**递送到了**的,
内核那条规则完全不适用。

**5. `--init` 一次性解决模式①。**

它把「收养孤儿 + 回收僵尸」从应用身上卸下来(应用通常不写这逻辑,当 init 时僵尸会在
容器里堆积),同时让应用**不再是 namespace init** → 内核那条「丢默认动作信号」的规则
不再适用 → SIGTERM 恢复默认动作=终止。

**6. 但 `--init` 治不了模式②。**

Java 的 hook 卡住,`--init` 帮不上忙 —— 信号已经递送到了,问题在 handler 逻辑。

矩阵里 **javahook** 这一行就是证据:它跟 `java` 是同一个 JVM,唯一区别是注册了一个
会睡 300s 的 shutdown hook。结果 **有没有 `--init` 都是 137** —— 因为它压根不是
模式①(内核那条规则对它不适用),而是模式②。

> 所以看「exit code 137」不足以判断是哪种模式,得配合
> `NSpid` 末位和 `SigCgt` bit 14 一起看。

## 怎么自己复核

```bash
pid=$(docker inspect <cid> --format '{{.State.Pid}}')
grep -E '^NSpid|^SigCgt|^SigIgn|^SigBlk|^State' /proc/$pid/status
```

- `NSpid` 末位 == 1 → 它是 namespace init
- `SigCgt` bit 14 == 0 → 没有 SIGTERM handler
- 两条同时成立 → **确诊会卡**

或者直接用 [`../sigcheck.sh`](../sigcheck.sh)。
