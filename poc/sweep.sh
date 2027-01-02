#!/usr/bin/env bash
# sweep.sh — 信号 × 停止方式 的全组合扫描
#
# compare.sh 测的是「默认 stop 信号(容器镜像的 StopSignal)」这一条路径;
# 这个脚本把两个维度都扫开:
#
#   维度 1:用哪个信号去停
#     SIGTERM / SIGINT / SIGHUP / SIGQUIT
#   维度 2:用哪种方式停
#     docker stop --signal=X --timeout N   (先信号,等宽限期,再强杀)
#     docker kill                          (直接 SIGKILL)
#     docker rm -f                         (直接 SIGKILL + 删除)
#
# 有没有 --init 也会影响结果,所以两个都测。
#
# 用法:
#   ./sweep.sh                      # 全部
#   ./sweep.sh php python           # 只跑指定变种
#
# 环境变量:
#   STOP_TIMEOUT  宽限期(秒),默认 5
#   REGISTRY      镜像名前缀,默认 killprobe
#   SIGNALS       要扫的信号,默认 "SIGTERM SIGINT SIGHUP SIGQUIT"

set -uo pipefail

OUT_DIR="$(pwd)"
cd "$(dirname "$0")" || exit 1

STOP_TIMEOUT="${STOP_TIMEOUT:-5}"
REGISTRY="${REGISTRY:-killprobe}"
SIGNALS="${SIGNALS:-SIGTERM SIGINT SIGHUP SIGQUIT}"

# 扫描用的变种:覆盖「无 handler」「有 handler」「模式②」三类
#   node(plain) 单列:它装了 handler,但默认退出路径走不通 → 也是「卡」
#   c / csig 一对:同一门语言,只差一个 sigaction() → 用来对照模式①
VARIANTS=(php php-fpm python rust java go node nodehook c csig)
[ $# -gt 0 ] && VARIANTS=("$@")

hr() { printf '%s\n' ""; }

row() {
    # 参数顺序必须和下面表头的列序**一一对应**,否则表格会错位。
    #   $1=变种 $2=--init $3=方式 $4=信号 $5=耗时(秒) $6=exit $7=判定
    printf '| %s | %s | %s | %s | %ss | %s | %s |\n' \
        "${1:-}" "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}"
    # 同一行再写一份机器可读的 TSV,给 CI 的断言用
    # 列序(7 列):变种 <TAB> --init <TAB> 方式 <TAB> 信号 <TAB> 耗时(秒) <TAB> exit <TAB> 判定
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "${1:-}" "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" \
        >> "${OUT_DIR}/sweep.tsv"
}

# 毫秒 → 「秒(一位小数)」。
# ⚠️ (end-start) 是**纳秒**,除以 1e6 得到的是**毫秒** —— 直接用 "%ss" 打印
#    会把 5123ms 显示成 "5123s",单位放大 1000 倍,整张表的耗时列就全是错的。
secs_of() {   # $1=毫秒
    printf '%d.%d' "$(( $1 / 1000 ))" "$(( $1 % 1000 / 100 ))"
}

# 等容器不再 running(上限 ~2s)。容器已经没了(inspect 报错)也算「不在 running」。
#   用在 docker kill 之后 —— kill 是**发完信号就返回**,状态翻转成 exited 是异步的。
wait_stopped() {   # $1=容器名
    local i st
    for i in $(seq 1 40); do
        st=$(docker inspect "$1" --format '{{.State.Running}}' 2>/dev/null)
        [ "$st" = "true" ] || return 0
        sleep 0.05
    done
    return 1
}

verdict_of() {   # $1=exit code  $2=变种  $3=信号  $4=停止方式
    case "$1" in
        stop未生效) echo "**stop 未生效(容器仍在运行)—— 退出码不可信**" ;;
        0)   echo "自行退出" ;;
        129) echo "被 SIGHUP 杀掉" ;;
        130) echo "被 SIGINT 杀掉" ;;
        131) echo "被 SIGQUIT 杀掉" ;;
        132) echo "被 SIGILL 杀掉" ;;
        133) echo "被 SIGTRAP 杀掉" ;;
        137)
            # ⚠️ 137 有两种来路,别混为一谈:
            #   · 方式=stop → 宽限期走完进程还活着 → **卡住**
            #   · 方式=kill → docker kill 直接 SIGKILL → 秒退,压根没卡
            if [ "$4" = "kill" ]; then
                echo "被 SIGKILL 强杀(docker kill 直接强杀,秒退)"
            else
                echo "**被 SIGKILL 强杀(卡住)**"
            fi
            ;;
        143) echo "被 SIGTERM 杀掉" ;;
        2)
            # ⚠️ go 的 exit 2 有**两种**成因,别混为一谈:
            #   · SIGQUIT → Go 的**既定行为**:收到就 dump 全部 goroutine 栈再 exit(2)
            #     (实测 stderr 里有 "SIGQUIT: quit" + 一整片 goroutine dump)
            #     → 与 PID-1 保护无关,加不加 --init 都是 2
            #   · 其它信号且没有 --init → Go runtime 的兜底:
            #     dieFromSignal 先带着自己的 handler raise 一次(信号递送得到),
            #     再 setsig(SIG_DFL) 后重发 —— 重发那一发 handler 已是 SIG_DFL,
            #     被内核按 PID-1 保护丢弃 → 落到 exit(2) 兜底
            # 见 docs/matrix.md「go 的 exit 2」一节。
            if [ "$2" = "go" ] && [ "$3" = "SIGQUIT" ]; then
                echo "Go runtime 收到 SIGQUIT:dump 全部 goroutine 栈后 exit(2)(Go 的既定行为)"
            elif [ "$2" = "go" ]; then
                echo "Go runtime 兜底 exit(2)(内核丢弃了重发的 $3)"
            else
                echo "退出码 2"
            fi
            ;;
        "")  echo "?" ;;
        "(已删除)") echo "(容器已删除,强杀)" ;;
        *)   echo "退出码 $1" ;;
    esac
}

: > "${OUT_DIR}/sweep.tsv"

echo "构建镜像..."
for rt in "${VARIANTS[@]}"; do
    printf '  %-12s ' "$rt"
    if docker build -q -t "$REGISTRY/$rt" -f "$rt/Dockerfile" "$rt" >/dev/null 2>&1; then
        echo ok
    else
        echo "构建失败"; exit 1
    fi
done

echo
echo "### 信号 × 停止方式 全组合"
echo
echo '| 变种 | --init | 停止方式 | 信号 | 耗时(秒) | exit | 判定 |'
echo '|---|---|---|---|---|---|---|'

for rt in "${VARIANTS[@]}"; do
    image="$REGISTRY/$rt"

    for init in no yes; do
        hr
        for sig in $SIGNALS; do
            name="sw-$rt-$init-$sig-$$"
            docker rm -f "$name" >/dev/null 2>&1
            args=(-d --name "$name")
            [ "$init" = "yes" ] && args+=(--init)
            docker run "${args[@]}" "$image" >/dev/null 2>&1 || { row "$rt" "$init" "stop" "$sig" "?" "?" "启动失败"; continue; }
            sleep 1

            start=$(date +%s%N)
            # ⚠️ 用 `-t`,**不要用 `--timeout`**:后者是 Docker CLI v28+ 才有的名字,
            #   老 CLI(实测 27.1.1)直接报 "unknown flag" 并且**什么也不停**;
            #   `-t` 两边都认。详见 docs/matrix.md「docker stop 的 flag 有版本坑」。
            docker stop -t "$STOP_TIMEOUT" --signal="$sig" "$name" >/dev/null 2>&1
            end=$(date +%s%N)
            # ⚠️ 容器还在跑 → ExitCode 读出来是 0(假的)。stop 没生效必须当场标出来,
            #    否则这一行会显示成「0.0s / 0 / 自行退出」—— 跟真结论正好相反。
            if [ "$(docker inspect "$name" --format '{{.State.Running}}' 2>/dev/null)" = "true" ]; then
                code="stop未生效"
            else
                code=$(docker inspect "$name" --format '{{.State.ExitCode}}' 2>/dev/null)
            fi
            row "$rt" "$init" "stop" "$sig" "$(secs_of $(( (end-start)/1000000 )))" "$code" "$(verdict_of "$code" "$rt" "$sig" "stop")"

            docker rm -f "$name" >/dev/null 2>&1
        done

        # docker kill:直接 SIGKILL
        for sig in "SIGKILL"; do
            name="sw-$rt-$init-kill-$$"
            docker rm -f "$name" >/dev/null 2>&1
            args=(-d --name "$name")
            [ "$init" = "yes" ] && args+=(--init)
            docker run "${args[@]}" "$image" >/dev/null 2>&1 || continue
            sleep 1
            start=$(date +%s%N)
            docker kill --signal="$sig" "$name" >/dev/null 2>&1
            end=$(date +%s%N)
            # ⚠️ 等容器真的不 running 了再读退出码:`docker kill` 是**发完信号就返回**
            #   (moby daemon/kill.go 的 killWithSignal 不等退出),容器状态翻转成
            #   exited 是异步的 —— 紧接着读 .State.ExitCode 可能读到还没退干净的 **0**,
            #   那一行就会显示成「0.0s / 0 / 自行退出」,把 SIGKILL 说成「自行退出」。
            #   (实测 CI 里一直是 137,说明这个竞态平时不发作 —— 但它是**潜在**的 flake)
            wait_stopped "$name"
            code=$(docker inspect "$name" --format '{{.State.ExitCode}}' 2>/dev/null)
            row "$rt" "$init" "kill" "$sig" "$(secs_of $(( (end-start)/1000000 )))" "$code" "$(verdict_of "$code" "$rt" "$sig" "kill")"
            docker rm -f "$name" >/dev/null 2>&1
        done

        # docker rm -f:强杀并删除
        name="sw-$rt-$init-rmf-$$"
        docker rm -f "$name" >/dev/null 2>&1
        args=(-d --name "$name")
        [ "$init" = "yes" ] && args+=(--init)
        docker run "${args[@]}" "$image" >/dev/null 2>&1 || continue
        sleep 1
        start=$(date +%s%N)
        docker rm -f "$name" >/dev/null 2>&1
        end=$(date +%s%N)
        row "$rt" "$init" "rm -f" "SIGKILL" "$(secs_of $(( (end-start)/1000000 )))" "(已删除)" "$(verdict_of "(已删除)" "$rt" "SIGKILL" "rm -f")"
    done
done

echo
echo "读法:"
echo "  137 = 被 SIGKILL 强杀 —— 出现在「stop」行 = 宽限期走完还活着 = **卡住了**;"
echo "        出现在「kill」行 = docker kill 直接强杀,秒退,没卡"
echo "  143/130/131 = 被对应信号正常杀掉 = 信号递送到了、程序响应了"
echo "  0 = 程序自己退出(handler 里 exit(0))"
echo
echo "  耗时是秒(一位小数);机器可读的 TSV 见 sweep.tsv(7 列):"
echo "    变种 <TAB> --init <TAB> 方式 <TAB> 信号 <TAB> 耗时(秒) <TAB> exit <TAB> 判定"
echo
echo "完整结果见 sweep.tsv / sweep.md"
