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
VARIANTS=(php php-fpm python rust java go nodehook)
[ $# -gt 0 ] && VARIANTS=("$@")

hr() { printf '%s\n' ""; }

row() {
    # $1=变种 $2=--init $3=方式 $4=信号 $5=耗时 $6=exit
    printf '| %s | %s | %s | %s | %ss | %s |\n' "$1" "$2" "$3" "$4" "$5" "$6"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" \
        >> "${OUT_DIR}/sweep.tsv"
}

verdict_of() {
    case "$1" in
        0)   echo "自行退出" ;;
        130) echo "被 SIGINT 杀掉" ;;
        131) echo "被 SIGQUIT 杀掉" ;;
        132) echo "被 SIGILL 杀掉" ;;
        133) echo "被 SIGTRAP 杀掉" ;;
        137) echo "**被 SIGKILL 强杀(卡住)**" ;;
        143) echo "被 SIGTERM 杀掉" ;;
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
echo '| 变种 | --init | 停止方式 | 信号 | 耗时 | exit | 判定 |'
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
            docker run "${args[@]}" "$image" >/dev/null 2>&1 || { row "$rt" "$init" "stop" "$sig" "?" "启动失败"; continue; }
            sleep 1

            start=$(date +%s%N)
            docker stop --timeout "$STOP_TIMEOUT" --signal="$sig" "$name" >/dev/null 2>&1
            end=$(date +%s%N)
            code=$(docker inspect "$name" --format '{{.State.ExitCode}}' 2>/dev/null)
            row "$rt" "$init" "stop" "$sig" "$(( (end-start)/1000000 ))" "$code"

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
            code=$(docker inspect "$name" --format '{{.State.ExitCode}}' 2>/dev/null)
            row "$rt" "$init" "kill" "$sig" "$(( (end-start)/1000000 ))" "$code"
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
        row "$rt" "$init" "rm -f" "SIGKILL" "$(( (end-start)/1000000 ))" "(已删除)"
    done
done

echo
echo "读法:"
echo "  137 = 被 SIGKILL 强杀 = 宽限期走完还活着 = 卡住了"
echo "  143/130/131 = 被对应信号正常杀掉 = 信号递送到了、程序响应了"
echo "  0 = 程序自己退出(handler 里 exit(0))"
echo
echo "完整结果见 sweep.tsv / sweep.md"
