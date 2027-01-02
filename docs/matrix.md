# 横向对比:各运行时作为容器 PID 1 时的关停行为

> 这份表是**结论**;实际数字由 CI 每次跑 [`runtime-matrix.yml`](../.github/workflows/runtime-matrix.yml)
> 现算(见 job 产出的 `matrix.md` artifact)。
> 判据与源码链条见 [finding.md](finding.md)。
>
> 本表是那份 CI 输出的**手工整理版**:列序与列名跟 `poc/compare.sh` 完全一致,
> 本表里出现的「判定」文案也跟脚本**逐字**一致(`正常退出 ✓` / `优雅退出 ✓(SIGTERM 生效)` /
> `**卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)**` / `Go runtime 兜底 exit(2)(内核丢弃了 SIGTERM)`),
> 所以对着 artifact 逐行核对是能对上的(除下面点名的两列外)。
>
> 2027-01-02 本机复跑了一遍 `poc/compare.sh`(全部 14 个变种)校对:版本号、退出码、
> 「有/无 TERM handler」全部一致。两列对不上,而且**都是正常的**:
>
> - ⚠️ **2027-01-02 修掉一个更要命的 bug:`docker stop --timeout` 这个 flag**。
>   `--timeout` 是 Docker CLI **v28+** 才有的名字;**≤ v27 的 CLI 不认**,
>   **而且什么也不停** → 容器还在跑 → `docker inspect .State.ExitCode` 对运行中的
>   容器返回 **0** → 整张表变成「**全都 0.0s / exit 0 / 正常退出 ✓**」,
>   结论**正好反过来**还不报错。
>   → 这个坑**只在 CLI ≤ v27 上发作**;v28+ 上跑同一个脚本,数字跟 CI 一致。
>   已改用 `-t`(跨版本都认的那个 shorthand),并加了「stop 后先确认容器真停了」的兜底,
>   详见下面「测法」那节。
>
> - 「应用 NSpid 末位」列里 **≠1 的具体数字不固定**(实测 6~8)——
>   同一个 `javahook` 容器,不同 CI 实跑分别给出 7 和 8;`rust` 那一格
>   甚至给出过 6。稳定的只是「=1 还是 ≠1」这个**不变量**。
> - 「stop 耗时」列的抖动上限 **0.5s**(本表 30 行,耗时列取 run 53299322438
>   那次 CI 实跑的值 —— 钉死某一次,不追「最新」:每次推送都会带出新实跑,
>   追最新就永远追不上;
>   上限是逐行比对出来的,不是估的 —— 拿**三次 CI 实跑 + 一次本机复跑**的 30 行两两比:
>   - **CI↔CI 0.5s**:跟**上一次**(run 53298632342)、**上上次**(53296929209)比,
>     secs 最大差都落在 **php 无 `--init` 的 SIGINT** 那一行(0.5s vs 0.0s);
>     exit code **30 行全一致**;handler 位只差 **php-fpm 带 `--init`** 那一行
>     (有 vs 无)—— 那不是运行时差异,是下面记的探针 bug;
>   - **CI↔本机 0.4s**:跟**同天本机复跑**(30 行,修好探针之后那轮)比,
>     版本号、exit code 与 handler 位**全一致**;secs 最大差落在两行 ——
>     **python3 无 `--init`**(5.1s vs 5.5s —— 宽限期走完才被强杀)、
>     **rust 带 `--init`**(0.1s vs 0.5s);
>   - **本机↔旧表 0.4s**:跟**更早那次本机实跑**重建的表(git 历史 `475915c` 那版,
>     当时就是按本机复跑重建的,24 行)比,exit code 与 handler 位全一致;
>     secs 最大差落在 **php 无 `--init` 的 SIGINT** 那一行(旧表 0.1s vs 本表 0.5s),
>     另外 **springboot 无 `--init`** 差 0.3s(旧表 0.4s vs 本表 0.1s)—— JVM 的退出时刻会抖。
>   - 所以上限取全部实跑里出现过的最大值 **0.5s**。
>
> - ⚠️ **2027-01-02 修掉一个探针 bug**:`poc/compare.sh` 原先按 `/proc` 的 **glob(字典序)**
>   挑第一个 comm 匹配的进程 —— php-fpm 带 `--init` 时,master 和它的 pool worker
>   **comm 都是 php-fpm**,字典序下 "12" 排在 "7" 前面 → 有时读到 worker
>   (worker 的 `SigCgt` 里没有 TERM)→「有/无 TERM handler」那一格在 有/无 之间乱跳
>   (两次 CI 实跑:一次读到 master(PID 7)→ 有,一次读到 worker(PID 10)→ 无),
>   「应用 NSpid 末位」那一格也跟着跳(7 ↔ 10)。
>   改成按 **PID 数值** 取最小 → 恒定是 master。修完后的实跑:有 / NSpid 7。

## 测法

```bash
docker run -d [--init] <image>          # 应用作为容器 PID 1
docker stop -t 5 <name>                 # 看耗时和退出码
```

- `exit 143` = SIGTERM 生效,进程优雅退出
- `exit 137` = 宽限期(5s)耗尽后被 **SIGKILL 强杀** —— 也就是「关机会卡住」

### ⚠️ `docker stop` 的 flag 有版本坑:**写 `-t`,不要写 `--timeout`**

| Docker CLI | `--timeout` | `-t` / `--time` |
|---|---|---|
| ≤ v27 | ❌ `unknown flag: --timeout` | ✅ |
| ≥ v28 | ✅ | ✅(`--time` 降级成 deprecated 别名) |

`--timeout` 这个名字是 **v28 才有的**(v28 里 `--time` 降级成 deprecated 别名,
新名字 `--timeout` 的 shorthand 就是 `-t` —— 见 docker/cli 的
`cli/command/container/stop.go`:两个名字都注册,**`-t` 在两边都在**,
所以 `-t` 是唯一跨版本都认的写法)。≤ v27 的 CLI 碰到 `--timeout` 会直接
`unknown flag` —— **而且什么也不停**。

⚠️ **这个坑是静默的,而且方向正好相反**:老 CLI 上 `docker stop` 报错退出,
容器**还在跑**;而 `docker inspect .State.ExitCode` 对**运行中**的容器返回 **0** ——
于是整张表变成「**全都 0.0s / exit 0 / 正常退出 ✓**」,
也就是「**什么都不卡**」——跟本表的结论**正好反过来,而且一声不响**。

实测(≤ v27 的 CLI 上,2027-01-02):

| 变种 | `--init` | 有 bug 的 `--timeout` | 修好后 `-t` | CI(run 53299322438) |
|---|---|---|---|---|
| c(默认,无 handler) | no | 0.0s / 0 / 正常退出 ✓ | **5.1s / 137 卡** | **5.0s / 137 卡** |
| c(默认,无 handler) | yes | 0.0s / 0 / 正常退出 ✓ | 0.1s / 143 | 0.1s / 143 |
| c(+TERM handler) | no | 0.0s / 0 / 正常退出 ✓ | 0.1s / 0 | 0.1s / 0 |
| c(+TERM handler) | yes | 0.0s / 0 / 正常退出 ✓ | 0.1s / 0 | 0.1s / 0 |

> 脚本现在两道保险:
> 1. 一律用 `-t`;
> 2. stop 之后**先确认容器真的停了**(`State.Running`),再读退出码;
>    没停就记成 `stop未生效` —— 让这一行**看起来不对劲**,而不是伪装成 0。
>    CI 的断言层(expected 137 / 143 / 0)也会当场把它顶下来。

## 实测矩阵

> CI 实跑(`runtime-matrix.yml` → artifact `runtime-matrix`,run 53299322438),2027-01-02;
> 2027-01-02 本机复跑 `poc/compare.sh`(`STOP_TIMEOUT=5`,全部 14 个变种)校对,版本号/退出码/
> 有无 TERM handler 全部一致,耗时列取上面那次 CI 实跑的值。
> **应用 NSpid 末位** = 1 表示应用自己就是容器的 namespace init;
> ≠1 表示前面挡着别的进程(init)→ 应用是普通进程。
> 表格里是显示名,`matrix.tsv` 里是运行时 key。

| 运行时 | --init | stop 信号 | 运行时版本 | 应用有 SIGTERM handler | 应用 NSpid 末位 | stop 耗时 | exit code | 判定 |
|---|---|---|---|---|---|---|---|---|
| **php(cli-server)** | no | SIGTERM(默认) | **8.4.29** | 无 | 1 | 5.0s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **php(cli-server)** | yes | SIGTERM(默认) | **8.4.29** | 无 | 7 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **php(cli-server)** | no | SIGINT | **8.4.29** | 无 | 1 | 0.5s | 0 | 正常退出 ✓ |
| **php(cli-server)** | yes | SIGINT | **8.4.29** | 无 | 7 | 0.0s | 0 | 正常退出 ✓ |
| **php-fpm(FPM master)** | no | SIGTERM(默认) | **8.4.29** | 有 | 1 | 0.0s | 0 | 正常退出 ✓ |
| **php-fpm(FPM master)** | yes | SIGTERM(默认) | **8.4.29** | 有 | 7 | 0.0s | 0 | 正常退出 ✓ |
| **python3(默认)** | no | SIGTERM(默认) | **3.13.18** | 无 | 1 | 5.1s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **python3(默认)** | yes | SIGTERM(默认) | **3.13.18** | 无 | 7 | 0.0s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **java(纯 main)** | no | SIGTERM(默认) | **21.0.13.1** | 有 | 1 | 0.0s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **java(纯 main)** | yes | SIGTERM(默认) | **21.0.13.1** | 有 | 7 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **javahook** | no | SIGTERM(默认) | **21.0.13.1** | 有 | 1 | 5.1s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **javahook** | yes | SIGTERM(默认) | **21.0.13.1** | 有 | 8 | 5.1s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **springboot** | no | SIGTERM(默认) | **21.0.13.1** | 有 | 1 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **springboot** | yes | SIGTERM(默认) | **21.0.13.1** | 有 | 7 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **rust** | no | SIGTERM(默认) | **1.98.1** | 无 | 1 | 5.1s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **rust** | yes | SIGTERM(默认) | **1.98.1** | 无 | 7 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **go** | no | SIGTERM(默认) | **1.23.12** | 有 | 1 | 0.2s | 2 | Go runtime 兜底 exit(2)(内核丢弃了 SIGTERM) |
| **go** | yes | SIGTERM(默认) | **1.23.12** | 有 | 7 | 0.3s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **python3(+TERM handler)** | no | SIGTERM(默认) | **3.13.18** | 有 | 1 | 0.2s | 0 | 正常退出 ✓ |
| **python3(+TERM handler)** | yes | SIGTERM(默认) | **3.13.18** | 有 | 7 | 0.1s | 0 | 正常退出 ✓ |
| **go(+Notify 卡死)** | no | SIGTERM(默认) | **1.23.12** | 有 | 1 | 5.1s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **go(+Notify 卡死)** | yes | SIGTERM(默认) | **1.23.12** | 有 | 7 | 5.3s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **node(plain,无监听器)** | no | SIGTERM(默认) | **22.24.0** | 有 | 1 | 5.0s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **node(plain,无监听器)** | yes | SIGTERM(默认) | **22.24.0** | 有 | 7 | 0.2s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **node(+TERM 卡死)** | no | SIGTERM(默认) | **22.24.0** | 有 | 1 | 5.1s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **node(+TERM 卡死)** | yes | SIGTERM(默认) | **22.24.0** | 有 | 7 | 5.2s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **c(默认,无 handler)** | no | SIGTERM(默认) | **15.2.0** | 无 | 1 | 5.0s | 137 | **卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)** |
| **c(默认,无 handler)** | yes | SIGTERM(默认) | **15.2.0** | 无 | 7 | 0.1s | 143 | 优雅退出 ✓(SIGTERM 生效) |
| **c(+TERM handler)** | no | SIGTERM(默认) | **15.2.0** | 有 | 1 | 0.1s | 0 | 正常退出 ✓ |
| **c(+TERM handler)** | yes | SIGTERM(默认) | **15.2.0** | 有 | 7 | 0.1s | 0 | 正常退出 ✓ |

**`NSpid` 末位这一列把判定标准直接可视化了**:无 `--init` 时是 **1**(应用就是容器的
namespace init,受 PID-1 保护),加 `--init` 后变成 **≠1**(降为普通进程)。

**≠1 的具体数字不用较真**(实测 6~8):它是容器里 PID 号的分配结果,跟判定无关。
实测:带 `--init` 时容器里的 1 号是 `docker-init`,应用落在 6~8 号(**不是 2**);
启动瞬间在容器里数 `/proc` 只剩 1、7、8 —— 2~6 号的进程在应用起来之前就退出了。
稳定的是「=1 还是 ≠1」这个不变量:不同 CI 实跑里同一个 `javahook` 容器
就分别给出过 7 和 8(`rust` 那一格还给出过 6),而**无 `--init` 的 15 行清一色是 1**。

### 两组对照把结论钉死

**A. 同一门语言,只差一个 handler**

| | 无 `--init` | 有 `--init` |
|---|---|---|
| **python3(默认)** | 5.1s → **137 卡住** ✗ | 0.0s → 143 ✓ |
| **python3(+TERM handler)** | **0.1s → 0 正常退出** ✓ | 0.1s → 0 ✓ |
| **C(默认,无 handler)** | 5.1s → **137 卡住** ✗ | 0.0s → 143 ✓ |
| **C(+TERM handler)** | **0.0s → 0 正常退出** ✓ | 0.1s → 0 ✓ |

**同一门语言、同一套镜像,只差几行代码,结果从「卡住」变成「优雅退出」。**
→ **决定权在写法,不在语言。**
(C 这对尤其干净:**C 连运行时都没有**,那几行代码就是一个 `sigaction()`。)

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
原因在 Go 自己的 runtime 里(`go1.23.12 src/runtime/signal_unix.go:955`):

```go
// dieFromSignal kills the program with a signal.
// This provides the expected exit status for the shell.
// This is only called with fatal signals expected to kill the process.
//
//go:nosplit
//go:nowritebarrierrec
func dieFromSignal(sig uint32) {
	unblocksig(sig)
	// Mark the signal as unhandled to ensure it is forwarded.
	atomic.Store(&handlingSig[sig], 0)
	raise(sig)                        // ① 带着自己的 handler 再 raise

	// That should have killed us. On some systems, though, raise
	// sends the signal to the whole process rather than to just
	// the current thread, which means that the signal may not yet
	// have been delivered. Give other threads a chance to run and
	// pick up the signal.
	osyield()
	osyield()
	osyield()                         // ② 给别的线程机会

	// If that didn't work, try _SIG_DFL.
	setsig(sig, _SIG_DFL)
	raise(sig)                        // ③ 换成默认动作(=终止)再 raise

	osyield()
	osyield()
	osyield()

	// If we are still somehow running, just exit with the wrong status.
	exit(2)                           // ④ 还活着 → 兜底 exit(2)
}
```

> 上面是 **go1.23.12 的原文**,一字未改 —— 只有行尾多了 ① ② ③ ④ 四个标记。
> 源码取自**本机实测用的同一个镜像**:`golang:1.23-alpine` 的
> `/usr/local/go/VERSION` = `go1.23.12`、`/usr/local/go/src/runtime/signal_unix.go:955`。
> (版本对得上很重要:这行代码属于 1.23.x 补丁线,补丁号不同行号会漂。)

**③ 才是关键**:Go 把 handler 换成 `SIG_DFL` 后再 raise,此时信号的动作是「终止」——
但**进程是 PID namespace 的 init,内核按规定丢弃「默认动作=终止」的信号**
(就是本课题那条规则)→ ③ 也不生效 → 落到 ④ 的 `exit(2)`。

**Go runtime 自己知道"我可能死不掉",所以留了这个兜底。**

本地对照(go1.23.12 静态二进制):

| 场景 | 退出码 |
|---|---|
| go 是 PID namespace 的 init | **2** —— 内核丢弃 SIGTERM → Go 落到 `exit(2)` 兜底 |
| go 是普通进程 | **143** —— 信号正常递送,默认动作=终止 |

**所以这一行不是异常,恰恰是本课题的第三个独立佐证**:
php 是「信号递送不到」,javahook 是「递送到了但不退出」,
go 则是 **Go 自己撞上了同一条内核规则,只能以 exit(2) 收场**。

⚠️ **但「exit 2」有两种成因,别混为一谈。** 上面的机制只解释 **TERM/INT/HUP**;
**SIGQUIT 是另一回事**:Go runtime 收到 SIGQUIT 的**既定行为**就是
「dump 全部 goroutine 栈再 exit(2)」(`os/signal` 包文档明确写了),
跟 PID-1 保护**毫无关系** —— 加了 `--init` 也一样是 2。

实测(2027-01-02,`docker stop --signal=SIGQUIT`,带 `--init`):

```
exit=2
--- 容器 stderr 共 105 行 ---
[go] sleeping, waiting for SIGTERM
SIGQUIT: quit
PC=0x46f14e m=0 sigcode=0

goroutine 0 gp=0x553c80 m=0 mp=0x554900 [idle]:
internal/runtime/syscall.Syscall6()
...
```

那 105 行 goroutine dump 就是证据 —— 走的是 Go 自己的 SIGQUIT 处理,
不是「内核丢信号 → 兜底」那条路。**判据:stderr 里有没有 `SIGQUIT: quit` + goroutine dump。**

### 同一条内核规则的另一个受害者:Node(而且它没有兜底,所以直接卡住)

Go 撞上这条规则还有 `exit(2)` 兜底,于是**看起来不卡**。**Node 没有这个兜底** ——
同样的机制,结果就是**一直卡到宽限期耗尽**。

Node 的退出路径和 Go 的 `dieFromSignal` 是**同一个套路**:
「没有监听器 → 把处置复位成 `SIG_DFL` → 再 raise 一次」。
**而重发的那一次,handler 已经是 `SIG_DFL` → 内核按 PID-1 保护丢弃 → 进程活着。**

这条链有**三步**,得分开标证据 —— 别把三步都算成「实测」:

| 步骤 | 证据 |
|---|---|
| 处置被复位成 `SIG_DFL` | **实测** —— `SigCgt` 前后对比,那个 bit 被清掉了 |
| 复位之后再 raise 一次 | **源码** —— Node v22.24.0 `src/node.cc` |
| 重发那一发被内核丢弃 | **实测 + 反推** —— 进程仍在 `running`(没死);带 `--init` 时同一段代码 → 143/130(默认动作生效)。依据 `man 7 pid_namespaces` |

**源码**(`nodejs/node` v22.24.0):

```c
// src/node.cc:501
void RegisterSignalHandler(int signal, sigaction_cb handler, bool reset_handler) {
  ...
  sa.sa_sigaction = handler;
  sa.sa_flags = reset_handler ? SA_RESETHAND : 0;   // ★ 处置在 handler 被调用时自动复位成 SIG_DFL
  ...
}

// src/node.cc:666
  RegisterSignalHandler(SIGINT,  SignalExit, true);   // reset_handler = true
  RegisterSignalHandler(SIGTERM, SignalExit, true);

// src/node.cc:184
void SignalExit(int signo, siginfo_t* info, void* ucontext) {
  ResetStdio();
  raise(signo);   // ★ 此时处置已是 SIG_DFL → 普通进程走默认动作(终止),namespace init 被 PID-1 保护丢弃
}
```

`SA_RESETHAND` 是 POSIX 的「handler 被调用时把处置复位成 `SIG_DFL`」——
所以 `SigCgt` 里那个 bit 被清掉**不是巧合**,正是这条源码路径。

**实测**(`SigCgt` 前后对比,直接看到 Node 改了自己的处置):

| 实验 | 发信号前 `SigCgt` | 发信号后 `SigCgt` | 结果 |
|---|---|---|---|
| node 当 namespace init,收 **SIGINT** | `0x0000000000004602` | `0x0000000000004600` | **bit1(SIGINT)被清掉** → 进程仍在(`running`) |
| node 当 namespace init,收 **SIGTERM** | `0x0000000000004602` | `0x0000000000000602` | **bit14(SIGTERM)被清掉** → 进程仍在(`running`) |

`0x4602` 减掉 `0x0002` = `0x4600`(SIGINT);减掉 `0x4000` = `0x0602`(SIGTERM)——
**Node 确实把那个信号的 handler 复位成了 `SIG_DFL`**(其余位 USR1/SEGV 不变)。
复位之后再 raise,那一发就被内核丢了。

顺带把 **plain node 的四个信号全扫一遍**(`docker stop --timeout 5 --signal=X`;
CI artifact `signal-sweep`,run 53274233680,2027-01-02):

| 信号 | Node 装这个信号的 handler? | 无 `--init` | 有 `--init` |
|---|---|---|---|
| SIGTERM | ✅(bit14) | **137 卡**(宽限期 5.0s 耗尽) | 143(0.1s) |
| SIGINT | ✅(bit1) | **137 卡**(5.0s) | 130(0.1s) |
| SIGHUP | ❌ | **137 卡**(5.0s) | 129(0.0s) |
| SIGQUIT | ❌ | **137 卡**(5.1s) | 131(0.3s) |

**同一个信号,加不加 `--init` 一个卡死一个秒退** —— 这是那条内核规则最干净的对照实验:
带 `--init` 时 Node 那段「复位 `SIG_DFL` 再 raise」**生效了**(进程是普通进程,
默认动作=终止 → 死);不带 `--init` 时**同一段代码**发出的那一发被内核丢弃 → 进程活着 → 卡满宽限期。

注意两组信号的**成因不同**:TERM/INT 是「**装了** handler → 复位成 `SIG_DFL` 再 raise → 重发被丢」;
HUP/QUIT 是「**压根没装** handler → 第一发就是默认动作=终止 → **第一发**就被丢」。
**两条路殊途同归,结果都是卡。**

顺带把「信号到底递送到了没有」也钉死了 —— 用**有**监听器的 node 试:

```
node -e "process.on('SIGINT',()=>{console.log('GOT-SIGINT-HANDLER-RAN');process.exit(0)});..."
当 namespace init,收 SIGINT
→ 容器日志:GOT-SIGINT-HANDLER-RAN     ← handler 跑起来了,信号递送得到了
```

**所以 node 当容器 PID 1 时,SIGTERM 一样会卡** —— 这跟 `nodehook` 变体的表现
(卡在 SIGTERM 上)撞在一起,但**成因不同**:

- `nodehook`:注册了 `process.on('SIGTERM')` 而不退出 → **模式②**(handler 不退出)
- plain node:没有监听器 → 走「复位 SIG_DFL 再 raise」→ 被丢弃 → **也卡**

两条路殊途同归,但**修法不同**:模式② 要改 handler;plain node 那条要在**监听器里显式 `process.exit()`**,
光「不监听」是不够的。

### C 程序:连兜底都没有 —— handler 得自己写

Go 撞上那条规则还有 `exit(2)` 兜底,Node 干脆卡住。
**C 是最纯粹的那一档:它既没有运行时,libc 也不替它装 handler。**

实测(`poc/c`,gcc 15.2.0 + musl 1.2.6-r9,`alpine:3`):

> ⚠️ `alpine:3` 是**滚动 tag** —— musl 的版本会随上游更新而变,gcc 的版本也可能动。
> 上面这两个版本号是**实测那一次**的:CI 每次跑都会把探针的原始输出
> (`/toolchain.version` 两行原样)记进 artifact 的 **`versions.txt`** ——
> 表里「运行时版本」那一列只留第一串数字(gcc 的),musl 的版本查 `versions.txt`。

| 掩码 | 值 | 含义 |
|---|---|---|
| `SigCgt` | `0x0000000000000000` | **一个 handler 都没装** |
| `SigIgn` | `0x0000000000000000` | 也没忽略任何信号 |
| `SigBlk` | `0x0000000000000000` | 没屏蔽任何信号 |

→ 三个掩码**一个位都没有** —— SIGTERM 的处置就是内核的默认动作(终止)。
当容器 PID 1 时,这条默认动作**第一发就被内核丢弃** → 只能等 SIGKILL → **卡满宽限期**。

**这不是 musl 特有的**:在宿主 Debian 13(glibc 2.41)上编同一个程序复测,
`SigCgt`/`SigIgn`/`SigBlk` **同样全是 0** —— 两套 libc 都不替程序装 handler,
更没有「退出路径走不通时的兜底」(Go 的 `exit(2)`)。

装上一个 `sigaction(SIGTERM, …)` 就翻盘(`poc/csig`):掩码变成
`SigCgt=0x0000000000004000` —— **正好一个位**(bit 14 = SIGTERM),跟「只装了一个信号」完全对上。

⚠️ **但装一个不等于全包**:`csig` 的 SIGINT / SIGHUP / SIGQUIT **照样卡**
(那三个信号没有 handler → 还是模式①)。**handler 覆盖的是你装的那一个信号。**

## 各运行时的信号掩码(实测)

> 直接读 `/proc/<pid>/status` 的 `SigCgt`/`SigIgn`/`SigBlk`(原始十六进制,**不带 `0x` 前缀**,
> 按 16 进制解)。这一节是整套判定的**原始证据**,不是推断。
>
> ⚠️ 掩码是**逐线程**的;下面取的是主线程。`SigCgt` 与 `SigIgn` 互斥,
> 同一信号不会同时出现。

| 运行时 | 捕获(handler) | 忽略(SIG_IGN) | 有 TERM handler? | 来源 |
|---|---|---|---|---|
| **Go 1.23.12** | **25 个标准信号**:HUP, INT, QUIT, ILL, TRAP, ABRT, BUS, FPE, USR1, SEGV, USR2, PIPE, ALRM, **TERM**, STKFLT, CHLD, URG, XCPU, XFSZ, VTALRM, PROF, WINCH, IO, PWR, SYS + **信号 33**(libc 内部号)+ **30 个实时信号(35~64)**(PoC 的静态构建:掩码共 56 位;信号 32、34 未置位) | 无 | ✅ 有 | 实测 `0xfffffffd7fc1feff` |
| **node** 22.24.0 | INT, USR1, SEGV, **TERM** | PIPE, XFSZ | ✅ 有 | 实测 `0x0000000000004602` / `0x00000001001000` |
| **Java** (corretto 21) | HUP, INT, **QUIT**, ILL, BUS, FPE, SEGV, USR2, PIPE, **TERM**, XFSZ | — | ✅ 有 | 实测 `0x0000000101005ccf` |
| **socat** | …, **TERM**, … | — | ✅ 有 | 实测 `0x00000000000146ef` |
| **Rust 1.98.1** | **BUS, SEGV**(栈溢出保护) | **PIPE** | ❌ 无 | 实测 `SigCgt=0x0000000000000440` / `SigIgn=0x0000000000001000` |
| **python3**(默认) | INT | **PIPE**, XFSZ | ❌ 无 | 实测 + `signal.getsignal()` 自报 |
| **bash** | INT, CHLD(屏蔽 CHLD) | 无 | ❌ 无 | 实测 |
| **php** cli-server | INT | PIPE | ❌ 无 | 实测 `0x0000000000000002` |
| **php-fpm** master | TERM, INT, USR1, USR2, CHLD, QUIT —— **没有 SIGHUP** | **PIPE** | ✅ 有 | 源码 `sapi/fpm/fpm/fpm_signals.c:208` + **实测** `SigCgt=0x0000000000014a06` / `SigIgn=0x0000000000001000` |
| **C**(默认,gcc 15.2.0 + musl 1.2.6) | **无** —— 一个 handler 都不装 | 无 | ❌ 无 | **实测** `SigCgt=0x0000000000000000` / `SigIgn=0x0000000000000000` / `SigBlk=0x0000000000000000` |
| **C**(+`sigaction(SIGTERM)`) | **TERM** | 无 | ✅ 有 | **实测** `SigCgt=0x0000000000004000` |

> 2027-01-02 本机复测(node / php-fpm / rust / python3 / go / java / php / c / csig 九个变种):
> 掩码与上表**逐位一致**,只有 node 的 `SigCgt` 上表原写成了 `0x0000000100004602`
> —— 那个多出来的 `0x10000` 是抄串了(bit 32 是 Go runtime 的内部信号,Node 没有),
> 实测应为 `0x0000000000004602`,已改正。
>
> ⚠️ 量 node 的掩码要**等它启动完**:实测容器刚起来几十毫秒内读到的是 `0x4402`
> (少 bit9/SIGUSR1 —— Node 在 init 阶段先把 SIGUSR1 屏蔽掉,`src/node.cc:634`,
> 那个 handler 稍后才装上),起来之后才是上表的 `0x4602`。
> `poc/compare.sh` 里那个 `sleep 2` 就是为了避开这个竞态。

几个容易看错的点:

- **Rust 不是「一个 handler 都不装」** —— 它装 SIGSEGV/SIGBUS(栈溢出保护),
  并把 SIGPIPE 设成 `SIG_IGN`(`std/src/sys/pal/unix/mod.rs` 的 `sigpipe::DEFAULT =>
  (false, Some(libc::SIG_IGN))`)。只是**恰好不装** TERM/INT/HUP/QUIT。
- **Rust 忽略的信号只有 SIGPIPE 一个** —— 实测 `SigIgn=0x0000000000001000`(只有 bit 12 = PIPE)。
  QUIT/ILL/TRAP/ABRT/USR1 都**不在**忽略列表里,它们走的是默认动作(终止)。
  这跟下面「加 `--init` 之后 rust 的 SIGHUP→129 / SIGINT→130 / SIGQUIT→131」互相印证:
  要是 Rust 真把 QUIT 设成 `SIG_IGN`,`--init` 下也只会挂到超时被强杀(137),而不是 131。
- **Python 额外忽略 SIGPIPE 和 SIGXFSZ** —— `signal.getsignal(SIGPIPE)` 返回 `SIG_IGN`。
- **C 是三个掩码全空** —— `SigCgt`/`SigIgn`/`SigBlk` **一个位都没有**
  (musl 实测;宿主 glibc 2.41 上复测同样是空)。**libc 不替程序装 handler**,
  「不装」得由程序自己负责;装一个 SIGTERM 就是 `0x4000` —— **正好一个位**。
- **Go 的 handler 覆盖面极广(25 个标准信号 + 信号 33(libc 内部号)+ 30 个实时信号,`SigCgt` 掩码共 56 位置位)**,
  但它的退出路径不是「优雅」而是 `exit(2)` 兜底。
- **Go 的 56 位不是「25 + 31 个实时信号」** —— 拆开是 **25 个标准信号 + 信号 33 + 30 个实时信号(35~64)**:
  - **25 个标准信号** = 1~31 里 Go runtime 装了 handler 的那些;
    没装的是 **KILL(9)** 和 **STOP(19)**(内核就不许装)、**CONT/TSTP/TTIN/TTOU(18、20~22)**
    (Go 的信号表给这四个标了 `_SigDefault` → runtime 直接跳过)。
  - **信号 33 不是实时信号**,占的是 **libc 内部自留的号**:glibc 叫 `SIGSETXID`、musl 叫 `SIGCANCEL`。
    **名字随 libc 变** —— 实测:musl 的 `sigaction()` 对 **32、33、34** 一律返回 `EINVAL`;
    glibc 的只对 **32、33** 返回 `EINVAL`(34 在 glibc 下能正常装)→ 两套 libc 各自留的号不一样。
    (取消信号实测:musl 的 `pthread_cancel` 送 **33**(musl 的 `SIGCANCEL`);glibc 送 **32**
    (glibc 的 `SIGCANCEL` = 内部 `__SIGRTMIN`,见 glibc 头 `bits/signum-arch.h:61`:`#define __SIGRTMIN 32`)。)
    ⚠️ **strace 打印的信号名是内核号**:实测 32→`SIGRTMIN`、33→`SIGRT_1`、34→`SIGRT_2`、35→`SIGRT_3`
    (glibc 程序和 musl 程序完全一样)—— 跟 libc **用户态**的 `SIGRTMIN`(glibc=**34**、musl=**35**)不是一回事,
    **别把 strace 里那个 `SIGRTMIN` 当成 34**。
    ⚠️ **Go 自己的信号表 `runtime/sigtab_linux_generic.go:42-44` 用的是 glibc 的叫法**
    (32 那行注 `SIGCANCEL`、33 那行注 `SIGSETXID`,只有 34 那行注了 "musl SIGSYNCCALL")
    —— **别拿它当 musl 的权威**。
  - **33 那个位是谁装的,取决于构建方式**(Go runtime 把它借去当「每线程系统调用」信号:
    源码 `runtime/os_linux.go:18`:`sigPerThreadSyscall = _SIGRTMIN + 1`,`_SIGRTMIN = 0x20 = 32`(`runtime/defs_linux_amd64.go:67`)→ 就是 33):
    - **信号表把 32、33、34 三个都标成 `_SigSetStack`** → runtime 本来**不给**它们装 handler;
      33 之所以例外,是因为 `runtime/signal_unix.go:165` 有条专门的分支
      `!iscgo && sig == sigPerThreadSyscall` → `return true`,
      而这条分支在 `_SigSetStack` 的检查(**同文件 173 行**)**之前** → 33 装了,32/34 没装。
    - **同一个程序三种构建实测**(Go 1.23.4 / 1.23.12 各测一遍,结论一致):

      | 构建 | `SigCgt` | 位数 | 信号 33 |
      |---|---|---|---|
      | 静态(`CGO_ENABLED=0`,**PoC 就是这个**) | `0xfffffffd7fc1feff` | 56 | 置位 —— **Go runtime 装的** |
      | cgo + glibc | `0xfffffffd7fc1feff` | 56 | 置位 —— **glibc 装的**(Go 这条分支不走) |
      | cgo + musl | `0xfffffffc7fc1feff` | 55 | **未置位** —— Go 不装,musl 也不装(它的 SIGCANCEL handler 是懒装的) |

      「谁装的」用 strace 看 `rt_sigaction(33)` 的 handler 地址:静态的是 Go 文本段里的 `0x46xxxx`,
      cgo+glibc 的是共享库里的 `0x7fxxxx`。
      → **掩码一样 ≠ 同一个人装的**;「谁装的」不能只看掩码。
      ⚠️ 也**别拿 `CGO_ENABLED=0` 跟 `CGO_ENABLED=1` 对照**:`golang:1.23-alpine` 里没有 gcc,
      `CGO_ENABLED=1` 编出来的也是同一个静态无 libc 二进制,那个对照**什么都没测到**。
  - 实时信号**有几个**随 libc 变:musl **实测** `SIGRTMIN=35 SIGRTMAX=64` → **30 个**;
    glibc 是 34~64 → 31 个。**「31 个实时信号」是拿 glibc 的数套到 musl 的实测上 —— 错的。**

## 信号维度:内核丢的不是「SIGTERM」,是**一整类**信号

> `signal-sweep.yml` 实测(`docker stop --signal=X --timeout 5`,artifact `signal-sweep`),
> 2026-12-31;2027-01-02 本机复跑 `poc/sweep.sh` 校对并补齐了 php-fpm / go / node / nodehook 四行,
> 2027-01-02 再补齐 **c / csig** 两行,老行**一字未改**。

| 运行时 | --init | SIGTERM | SIGINT | SIGHUP | SIGQUIT |
|---|---|---|---|---|---|
| **php(cli-server)** | no | **137 卡** | 0 | **137 卡** | **137 卡** |
| **php(cli-server)** | yes | 143 | 0 | 129 | 131 |
| **php-fpm(FPM master)** | no | 0 | 0 | **137 卡** | 0 |
| **php-fpm(FPM master)** | yes | 0 | 0 | 129 | 0 |
| **python3(默认)** | no | **137 卡** | 130 | **137 卡** | **137 卡** |
| **python3(默认)** | yes | 143 | 130 | 129 | 131 |
| **rust** | no | **137 卡** | **137 卡** | **137 卡** | **137 卡** |
| **rust** | yes | 143 | 130 | 129 | 131 |
| **java(纯 main)** | no | 143 | 130 | 129 | **137 卡** |
| **java(纯 main)** | yes | 143 | 130 | 129 | **137 卡** |
| **go** | no | 2 | 2 | 2 | 2 |
| **go** | yes | 143 | 130 | 129 | 2 |
| **node(+TERM 卡死)** | no | **137 卡** | **137 卡** | **137 卡** | **137 卡** |
| **node(+TERM 卡死)** | yes | **137 卡** | 130 | 129 | 131 |
| **node(plain,无监听器)** ᴬ | no | **137 卡** | **137 卡** | **137 卡** | **137 卡** |
| **node(plain,无监听器)** ᴬ | yes | 143 | 130 | 129 | 131 |
| **C(默认,无 handler)** ᴮ | no | **137 卡** | **137 卡** | **137 卡** | **137 卡** |
| **C(默认,无 handler)** ᴮ | yes | 143 | 130 | 129 | 131 |
| **C(+TERM handler)** ᴮ | no | 0 | **137 卡** | **137 卡** | **137 卡** |
| **C(+TERM handler)** ᴮ | yes | 0 | 130 | 129 | 131 |

ᴬ 这两行对应 sweep 变种里的 **`node`**(plain,不注册任何监听器)——
2027-01-02 起 `poc/sweep.sh` 的变种列表里加进了它,CI artifact `signal-sweep`
从那次改动起也带上这两行(变种名 `node`)。
**2027-01-02 之前的 artifact 里没有**这两行,拿旧 artifact 对会对不上。

ᴮ 这四行对应 sweep 变种里的 **`c`** / **`csig`**(C 的一对)——
2027-01-02 加进 `poc/sweep.sh` 的变种列表,CI artifact `signal-sweep`
从 run 53296929155 起也带上这两行(变种名 `c` / `csig`);
**在那之前的 artifact 里没有**这四行,拿旧 artifact 对会对不上。

**已逐行核对**:artifact `signal-sweep`(run 53299322490)与本表 **80 格全部一致**
(20 行 × 4 信号);上一次带 node 那两行的是 run 53274233680(再上次 53270561423)。
其余各行同样都能在 artifact 里逐行对上。

**这张表把结论从「SIGTERM」推广开了:**

内核对 PID namespace init 的限制是「**只有它显式装了 handler 的信号才递送**」,
而**默认动作=终止的信号有一整类**:SIGTERM、SIGHUP、SIGQUIT、SIGUSR1…
这些全都会被丢弃,不只是 SIGTERM。

于是:

| 观察 | 解释 |
|---|---|
| php 无 `--init`:TERM/HUP/QUIT 全卡,只有 INT 逃出 | php cli-server 只给 `SIGINT` 装了 handler、另把 `SIGPIPE` 设成 `SIG_IGN`(`SigCgt=0x2`) |
| python 无 `--init`:同上 | Python 默认只装 `SIGINT`(转 KeyboardInterrupt) |
| rust 无 `--init`:**四个全卡** | Rust std **不装** TERM/INT/HUP/QUIT handler(只装 SIGSEGV/SIGBUS 做栈溢出保护,另外把 SIGPIPE 设成 SIG_IGN) |
| **java 无 `--init`:只有 SIGQUIT 卡** | **JVM 装了 TERM/INT/HUP/QUIT**(`SigCgt=0x101005ccf`,QUIT bit 置位)—— 但 QUIT 的 handler **只 dump 线程栈、不退出** → 模式②,不是内核丢信号 |
| **php-fpm 无 `--init`:只有 SIGHUP 卡** | FPM master 装了 TERM/INT/QUIT/USR1/USR2/CHLD,**唯独没有 SIGHUP**(`SigCgt=0x14a06`)→ 只有那一个信号走默认动作=终止 → 被内核丢弃 |
| **go 无 `--init`:四个都变成 exit 2** | Go 四个信号**都装了 handler**(信号递送得到),但它的退出路径是「复位 SIG_DFL 再 raise」→ 被丢弃 → 落到 `exit(2)` 兜底。**秒退,不卡**。⚠️ 唯独 **SIGQUIT 那一格是另一回事** —— Go 收 SIGQUIT 的既定行为就是 dump 全部 goroutine 栈再 exit(2),跟 PID-1 保护无关 |
| **node(plain) 无 `--init`:连 SIGINT 都卡** | Node 装了 INT/TERM/USR1/SEGV(`SigCgt=0x4602`)—— 信号递送得到,但**默认退出路径是「复位 SIG_DFL 再 raise」** → 被丢弃 → 卡住(见上面那节)。跟上面 `node(+TERM 卡死)` 那两行**不是一回事**:那是有监听器且不退出的模式② |
| **node(+TERM 卡死) 无 `--init`:四个全卡** | 装了 SIGTERM 监听器但 handler 里不退出 → 模式②。**加 `--init` 也救不了**(只有 TERM 那一列) |
| **C(默认) 无 `--init`:四个全卡** | C 程序**一个 handler 都没装**(`SigCgt=0x0`,libc 也不替它装)→ 四个信号全是模式①,第一发就被内核丢弃 |
| **C(+TERM handler) 无 `--init`:只有 SIGTERM 逃出** | 只给 **SIGTERM** 装了一个 handler → SIGTERM 递送得到、handler 里 `_exit(0)` → 0;**SIGINT/SIGHUP/SIGQUIT 仍然没装** → 还是模式① → 照样卡 |

### 实务上的结论

**「把容器的 STOPSIGNAL 从 SIGTERM 换成 SIGHUP 来绕过」是行不通的** —— SIGHUP 的默认动作
同样是终止,同样被内核丢。实测 php 在 SIGHUP 下一样卡满宽限期。

真正有效的只有两条:

1. **给程序装那个信号的 handler**(本质就是「让程序认这个信号」)
2. **加 `--init`** —— 实测**模式①** 的变种全部秒退(100~200ms)

⚠️ **但 `--init` 不是万能的**:它只修「信号递送不到」(模式①)。
凡是**信号已经递送到了、只是进程自己不退出**的(模式②),`--init` 救不了 ——
实测 `java + SIGQUIT + --init` → 5097ms → **137**;`nodehook + SIGTERM + --init` → 同样 137。

**加了 `--init` 之后**,退出码就是标准的 `128+信号号` 了:
SIGHUP→129、SIGQUIT→131、SIGINT→130、SIGTERM→143 —— 干净利落。
(两个例外:`java + SIGQUIT` → 137,`nodehook + SIGTERM` → 137 —— 见上。)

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
| `docker kill` | **100~200ms** | **137** | 直接 SIGKILL,不等宽限期 |
| `docker rm -f` | 100~400ms | (已删除) | 强杀 + 删除 |

`docker kill` / `rm -f` **永远秒退** —— 因为 SIGKILL 是唯一能**终止**进程的、对 namespace init
**强制投递**的信号(内核只豁免 SIGKILL 和 SIGSTOP 两个;SIGSTOP 虽也强制投递,但它不终止进程)。
代价是没有任何优雅关闭的机会。

## 结论

**1. 决定会不会卡住关机的是「进程能不能走到默认动作=终止」,不是「会不会优雅关闭」。**

SIGTERM 的默认动作本来就是终止。装了 handler 反而要靠 handler 自己去退(可能卡);
没装 handler 的话,只要不是 namespace init,一发就死 —— **快得很**。

⚠️ 2027-01-02 的实测补上了一个**反例**:「装了 handler」只是**必要条件**,不是充分条件 ——
**plain node 装了 SIGTERM handler,当容器 PID 1 时照样卡**(见上面那节)。
原因:它的退出路径是「复位 SIG_DFL 再 raise」,而重发那一发被 PID-1 保护丢弃。
所以完整的判据是:

> **进程是 namespace init** + **它到「默认动作=终止」这条路走不通**
> —— 要么压根没装 handler(内核丢弃第一发),
> 要么它装了 handler 但把处置复位成 SIG_DFL 后重发(内核丢弃重发那一发)。

**2. Rust 比 Go/Java 更危险,看着反直觉但很直白。**

Rust std 不注册 SIGTERM handler → 默认动作=终止:
- 不在 namespace init 位置 → 秒死 ✓
- **当 namespace init → 内核按「没 handler 就丢弃」的规则把 SIGTERM 丢了 → 只能等 SIGKILL → 卡满超时** ✗

> **「不装 handler」平时是优点,当 PID 1 反而是致命伤。**

**C 比 Rust 还极端一档:连运行时都没有。**
实测 C 程序(musl;宿主 glibc 2.41 上复测同样)启动时
`SigCgt`/`SigIgn`/`SigBlk` **三个掩码全是 0** —— 既没有兜底(Go 的 `exit(2)`),
也没有任何默认 handler。**handler 得自己写**:一个 `sigaction(SIGTERM, …)`
+ handler 里 `_exit(0)` 才翻盘 —— 而且**只覆盖你装的那一个信号**
(SIGINT/SIGHUP/SIGQUIT 仍然是模式①,照样卡)。

**3. Go 的信号递送得到,但它的退出方式不优雅。**

实测 Go runtime 给 **25 个标准信号**、**信号 33**(libc 内部号,Go 借它做「每线程系统调用」信号)、**30 个实时信号(35~64)**都装了 handler(PoC 的静态构建:`SigCgt` 掩码共 56 位置位;信号 32、34 未置位),几乎全部标准信号都装,含 TERM/HUP/QUIT/USR1,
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

⚠️ **SIGQUIT 不走这条路**:Go 收 SIGQUIT 的**既定行为**就是「dump 全部 goroutine 栈再 exit(2)」,
跟 PID-1 保护无关(加 `--init` 也是 2)。判据是 stderr 里有没有 `SIGQUIT: quit` + goroutine dump。

**3.5 一旦装了 handler,就轮到你负责退出了 —— 而且 `--init` 帮不上忙。**

`python3 + TERM handler` 说明「handler 能救你」;但 `go + Notify 卡死` 和
`node + TERM 卡死` 说明「handler 也能害你」:

- Go 一旦 `signal.Notify`,就**不再自动终止**了 —— 退不退全看你的 handler
- Node 一旦注册 `process.on('SIGTERM')`,默认的终止行为就被抑制

两者都有 TERM handler(信号递送得到),但 handler 卡住 → 进程不退 → 有无 `--init`
都是 137。**`--init` 只修模式①。**

⚠️ 而且 **plain node(压根没注册监听器)也一样卡** —— 那不是模式②,是
「复位 SIG_DFL 再 raise 被丢弃」那条路。**修法不一样**:
模式② 要改 handler 的逻辑;plain node 那条必须在监听器里**显式 `process.exit()`**,
「不监听」是不够的。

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

⚠️ 反过来**不成立**:`SigCgt` bit 14 == 1 只说明**信号递送得到**,
不代表**进程会退出**。实测 plain node(bit 14 置位)当容器 PID 1 时照样卡 ——
它的退出路径是「复位 SIG_DFL 再 raise」,重发那一发被 PID-1 保护丢弃。
所以完整判据是「**它到默认动作=终止这条路走不通**」,而不是「有没有 handler」。

或者直接用 [`../sigcheck.sh`](../sigcheck.sh)。
