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

完整推导见 **[docs/finding.md](docs/finding.md)**(含 kernel v6.12 源码逐行链条)。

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

  ⚠ 该进程是 PID namespace 的 init (NSpid= 1),但 TERM 被屏蔽了:
    → 信号会「挂起待收」,不是被丢弃 —— systemd 就是这么干的(用 signalfd 取走)。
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

| 运行时 | 有 SIGTERM handler | 当容器 PID 1 会卡吗 |
|---|---|---|
| Java (corretto 21) | ✅ | 不会 ✓(但 shutdown hook 卡住会卡) |
| Go 1.23 | ✅ | 不会 ✓ |
| node | ✅ | 不会 ✓ |
| nginx / sshd / socat / dockerd / containerd | ✅ | 不会 ✓ |
| **Rust 1.98** | ❌ | **会** ✗ |
| **php cli-server** | ❌ | **会** ✗ |
| **python3(默认)** | ❌ | **会** ✗ |
| **bash / sh** | ❌ | **会** ✗ |

> Rust 比 Go/Java 更危险,看着反直觉但很直白:**「不装 handler」平时是优点(直接死),
> 当 namespace init 反而成了致命伤。**

---

## CI 流水线

五个 job,逐层逼近真实场景:

| workflow | 验证什么 | 需要 VM? | 耗时 |
|---|---|---|---|
| [`signal-semantics.yml`](.github/workflows/signal-semantics.yml) | 内核的 PID-1 保护(根因) | 否 | 秒级 |
| [`systemd-shutdown-wait.yml`](.github/workflows/systemd-shutdown-wait.yml) | 把「会不会卡」的判定标准固化成测试 | 否 | 几分钟 |
| [`live-restore.yml`](.github/workflows/live-restore.yml) | `live-restore` 让容器活过 `docker.service` 的停止 | 否 | 1 分钟 |
| [`runtime-matrix.yml`](.github/workflows/runtime-matrix.yml) | 六个运行时的横向对比矩阵 | 否 | 十几分钟 |
| [`qemu-reboot.yml`](.github/workflows/qemu-reboot.yml) | **全套组合**(真 reboot,208 秒那种) | **是** | 几十分钟 |

前四个都在 `ubuntu-latest` 上原生可跑,零 VM。⑤ 用 QEMU + KVM 起一台最小 Debian,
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

| 目录 | 内容 | 预期(无 `--init`) |
|---|---|---|
| `poc/php/` | `php -S` (cli-server SAPI) | 137 卡住 |
| `poc/python/` | `python3` 默认 | 137 卡住 |
| `poc/pythonsig/` | `python3` + SIGTERM handler | **0 优雅退出** |
| `poc/java/` | 纯 `main` | 143 优雅 |
| `poc/javahook/` | 同一 JVM + 卡死的 shutdown hook | 137 卡住(模式②) |
| `poc/springboot/` | 最小 Spring Boot 应用(Maven 构建) | 143 优雅 |
| `poc/rust/` | Rust 静态二进制 | 137 卡住 |
| `poc/go/` | Go 静态二进制 | 2(Go 自己的兜底,见 docs) |
| `poc/gohook/` | Go + `signal.Notify` 后 handler 卡死 | 137 卡住(模式②) |
| `poc/nodehook/` | Node + `process.on('SIGTERM')` 后卡死 | 137 卡住(模式②) |
| `poc/compare.sh` | 跑矩阵,输出 markdown 表格 + `matrix.tsv` | |

```bash
cd poc && ./compare.sh          # 全部运行时
./compare.sh php python        # 只跑指定几个
```

实测方式:`docker stop --timeout 5`,看耗时和退出码 ——
`143` = 优雅退出,`137` = 被 SIGKILL 强杀(卡住了)。

**结论见 [docs/matrix.md](docs/matrix.md)** —— 要点:

> 决定会不会卡住关机的是**「有没有 SIGTERM handler」**,不是「会不会优雅关闭」。
> SIGTERM 的默认动作本来就是终止,所以「没装 handler」平时是优点(直接死),
> **当容器 PID 1 时反而是致命伤**。
> Rust / php / python / bash 都属于这一类;Java / Go / node / nginx / socat 不属于。

## 流水线清单

| workflow | 做什么 | 需要 VM? |
|---|---|---|
| `signal-semantics.yml` | 内核的 PID-1 保护(根因) | 否 |
| `systemd-shutdown-wait.yml` | 把判定标准固化成测试(用仓库自己的镜像) | 否 |
| `live-restore.yml` | live-restore 让容器活过 `docker.service` 的停止 | 否 |
| `runtime-matrix.yml` | 六个运行时的横向对比矩阵 | 否 |
| `qemu-reboot.yml` | **QEMU guest 里完整复现主机重启卡顿 + 抓 console 日志** | 是 |
