#!/usr/bin/env bash
# compare.sh — 各运行时作为容器 PID 1 时的关停行为横向对比
#
# 对每个运行时 × {不带 --init / 带 --init} × {SIGTERM / SIGINT}:
#   1. 起容器,读**应用进程**的 NSpid 与 SigCgt
#   2. docker stop --timeout N,测耗时与退出码
#   3. 判定:143 = 优雅退出(SIGTERM 生效)  137 = 被 SIGKILL 强杀(卡住了)
#
# 用法:
#   ./compare.sh                 # 全部运行时,输出 markdown 表格
#   ./compare.sh php python      # 只跑指定运行时
#   SKIP_BUILD=1 ./compare.sh    # 跳过构建,直接用已有镜像
#
# 环境变量:
#   STOP_TIMEOUT  docker stop 的宽限期(秒),默认 5
#   REGISTRY      镜像名前缀,默认 killprobe

set -uo pipefail

# 结果文件写到**调用者所在目录**(和 workflow 里的 `tee matrix.md` 同址)
OUT_DIR="$(pwd)"
cd "$(dirname "$0")" || exit 1

STOP_TIMEOUT="${STOP_TIMEOUT:-5}"
REGISTRY="${REGISTRY:-killprobe}"

RUNTIMES=(php php-fpm python java javahook springboot rust go pythonsig gohook nodehook)
[ $# -gt 0 ] && RUNTIMES=("$@")

# 每个运行时的附加 stop-signal 变体(用来复现 adminer 镜像的 STOPSIGNAL SIGINT)
declare -A EXTRA_SIGNAL=(
    [php]="SIGINT"
)

# 应用进程在容器里的 comm(用来把它从 docker-init 和 exec 的 sh 里区分出来)
declare -A APP_COMM=(
    [php]="php"
    [php-fpm]="php-fpm"
    [python]="python3"
    [java]="java"
    [javahook]="java"
    [springboot]="java"
    [rust]="sleep"
    [go]="sleep"
    [pythonsig]="python3"
    [gohook]="sleep"
    [nodehook]="node"
)

# 表格里显示的名字(比镜像 tag 直观)
declare -A DISPLAY_NAME=(
    [php]="php(cli-server)"
    [php-fpm]="php-fpm(FPM master)"
    [python]="python3(默认)"
    [java]="java(纯 main)"
    [javahook]="javahook"
    [springboot]="springboot"
    [rust]="rust"
    [go]="go"
    [pythonsig]="python3(+TERM handler)"
    [gohook]="go(+Notify 卡死)"
    [nodehook]="node(+TERM 卡死)"
)

hr() { printf '%s\n' ""; }

row() {
    # $1=runtime $2=init $3=signal $4=handler $5=nspid $6=secs $7=code $8=verdict $9=版本
    printf '| %s | %s | %s | %s | %s | %ss | %s | %s | %s |\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9"
    # 同一行再写一份机器可读的 TSV,给 CI 的断言用
    # (表格里用的是显示名,断言要按 key 匹配,所以另存一份)
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$RUNTIME" "$2" "${3}" "$4" "$5" "$6" "$7" "$9" >> "${OUT_DIR}/matrix.tsv"
}

# --- 测单个组合 -------------------------------------------------------------
measure() {   # $1=image $2=container $3=init(yes/no) $4=signal
    local image="$1" name="$2" useinit="$3" signal="$4"
    local args=(-d --name "$name")
    [ "$useinit" = "yes" ] && args+=(--init)

    docker rm -f "$name" >/dev/null 2>&1

    local runargs=("${args[@]}")
    [ -n "$signal" ] && runargs+=(--stop-signal "$signal")

    # ⚠️ 别漏了 run 子命令 —— 漏了会把 -d 传给 docker 根命令:
    #    "unknown shorthand flag: 'd' in -d"
    local err
    if ! err=$(docker run "${runargs[@]}" "$image" 2>&1 >/dev/null); then
        echo "  [$RUNTIME/$useinit/${signal:-默认}] docker run 失败: $err"
        row "?" "$useinit" "${signal:-默认}" "?" "?" "?" "?" "启动失败" "?"
        return
    fi

    sleep 2

    # 读应用进程的 NSpid 与 SigCgt —— 全部在**容器内**读:
    #   - SigCgt 与 namespace 无关,容器内读和宿主机读一样
    #   - 容器自己的 /proc 是按容器 pid ns 挂载的,NSpid 末位正好是
    #     「应用在容器 ns 里的 PID」→ 无 --init 时 =1,加 --init 时 !=1
    # ⚠️ 不能扫「所有非 init 的进程」——docker exec 自己会起一个 sh,
    #    会被误认成应用。这里按 comm 精确匹配。
    local want="${APP_COMM[$RUNTIME]:-}" info nspid handler has_term
    info=$(docker exec "$name" sh -c "
      for p in /proc/[0-9]*; do
        [ \"\$(cat \$p/comm 2>/dev/null)\" = '$want' ] || continue
        awk '/^NSpid/{print \$NF}' \$p/status
        awk '/^SigCgt/{print \$2}' \$p/status
        break
      done" 2>/dev/null | tr -d '\r')
    nspid=$(echo "$info" | sed -n 1p)
    handler=$(echo "$info" | sed -n 2p)
    has_term=$(python3 -I -c "
m=int('${handler:-0}',16)
print('有' if (m>>14)&1 else '无')" 2>/dev/null || echo '?')

    # 实测运行时版本 —— probe 命令来自该变种的 VERSION 文件
    local probe version
    probe=$(awk -F':' '/^probe:/{gsub(/^[ \t]+|[ \t]+$/,"",$2); print $2; exit}' "$RUNTIME/VERSION" 2>/dev/null)
    version=$(docker exec "$name" sh -c "$probe" 2>&1 | grep -oE '[0-9]+(\.[0-9]+)*' | head -1)

    # docker stop:测耗时和退出码
    local start end code secs
    start=$(date +%s%N)
    docker stop --timeout "$STOP_TIMEOUT" "$name" >/dev/null 2>&1
    end=$(date +%s%N)
    secs=$(( (end - start) / 1000000 ))
    code=$(docker inspect "$name" --format '{{.State.ExitCode}}' 2>/dev/null)

    local verdict
    case "$code" in
        0)   verdict="正常退出" ;;
        143) verdict="优雅退出 ✓(SIGTERM 生效)" ;;
        137) verdict="**被 SIGKILL 强杀 ✗(卡住)**" ;;
        *)   verdict="**异常退出码 $code**" ;;
    esac
    if [ "$code" = "137" ] && [ "$secs" -ge $((STOP_TIMEOUT * 900)) ]; then
        verdict="**超时后被 SIGKILL 强杀 ✗**"
    fi

    row "${DISPLAY_NAME[$RUNTIME]:-$RUNTIME}" "$useinit" "${signal:-SIGTERM(默认)}" \
        "$has_term" "${nspid:-?}" \
        "$((secs / 1000)).$((secs % 1000 / 100))" "$code" "$verdict" "${version:-?}"

    # 异常退出码时把容器日志打出来(panic 之类)
    case "$code" in
        0|143|137) ;;
        *)
            echo "  ---- 容器 stdout/stderr ----"
            docker logs "$name" 2>&1 | sed 's/^/    /' | head -25
            echo "  -------------------------"
            ;;
    esac

    docker rm -f "$name" >/dev/null 2>&1
}

# --- 主流程 -----------------------------------------------------------------
echo "构建镜像..."
if [ -z "${SKIP_BUILD:-}" ]; then
    for rt in "${RUNTIMES[@]}"; do
        printf '  %-12s ' "$rt"
        # 每个变种一个独立目录:构建上下文 = 该变种目录,Dockerfile 也在里面
        if docker build -q -t "$REGISTRY/$rt" -f "$rt/Dockerfile" "$rt" >/dev/null 2>&1; then
            echo "ok"
        else
            echo "构建失败"
            exit 1
        fi
    done
fi

: > "${OUT_DIR}/matrix.tsv"
echo
echo "### 各运行时作为容器 PID 1 的关停行为"
echo
echo '| 运行时 | --init | stop 信号 | 运行时版本 | 应用有 SIGTERM handler | 应用 NSpid 末位 | stop 耗时 | exit code | 判定 |'
echo '|---|---|---|---|---|---|---|---|---|'

for rt in "${RUNTIMES[@]}"; do
    RUNTIME="$rt"
    image="$REGISTRY/$rt"
    docker image inspect "$image" >/dev/null 2>&1 || {
        row "$rt" "?" "?" "?" "?" "?" "?" "镜像不存在"; continue
    }

    hr
    measure "$image" "kp-$rt-noinit"  no  ""
    measure "$image" "kp-$rt-init"    yes ""

    # 附加信号变体(复现 adminer 的 STOPSIGNAL SIGINT)
    if [ -n "${EXTRA_SIGNAL[$rt]:-}" ]; then
        measure "$image" "kp-$rt-noinit-sig" no  "${EXTRA_SIGNAL[$rt]}"
        measure "$image" "kp-$rt-init-sig"   yes "${EXTRA_SIGNAL[$rt]}"
    fi
done

echo
echo "读法:"
echo "  exit 143 = SIGTERM 生效,进程优雅退出"
echo "  exit 137 = 宽限期耗尽后被 SIGKILL 强杀 —— 也就是「关机会卡住」"
echo
echo "  应用 NSpid 末位:1 = 应用就是容器的 namespace init(受 PID-1 保护)"
echo "                  ≠1 = 有别的进程当 init(比如 docker-init),应用是普通进程"
