#!/usr/bin/env bash
# compare.sh — 各运行时作为容器 PID 1 时的关停行为横向对比
#
# 对每个运行时 × {不带 --init / 带 --init} × {默认 stop 信号 = SIGTERM}:
#   ⚠️ 不是每个运行时都有第二种信号 —— 只有 php 额外加一组 SIGINT 变体
#      (见下面的 EXTRA_SIGNAL),其余运行时只有默认信号这一条路径。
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

RUNTIMES=(php php-fpm python java javahook springboot rust go pythonsig gohook node nodehook c csig)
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
    [node]="node"
    [nodehook]="node"
    [c]="sleep"
    [csig]="sleep"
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
    [node]="node(plain,无监听器)"
    [nodehook]="node(+TERM 卡死)"
    [c]="c(默认,无 handler)"
    [csig]="c(+TERM handler)"
)

hr() { printf '%s\n' ""; }

row() {
    # 参数顺序必须和下面**表头**的列序一一对应,否则表格会错位。
    #   表头:运行时 | --init | stop 信号 | 运行时版本 | 有 TERM handler | NSpid 末位 | 耗时 | exit code | 判定
    #   $1=显示名 $2=init $3=signal $4=版本 $5=handler $6=nspid $7=耗时(秒) $8=exit code $9=判定
    # 每个位置都用 ${n:-} 兜底:调用点漏传参数时只会在那一格里显示空,
    # 不会因为 set -u 触发 unbound variable 把整个脚本打断。
    printf '| %s | %s | %s | %s | %s | %s | %ss | %s | %s |\n' \
        "${1:-}" "${2:-}" "${3:-}" "${4:-}" "${5:-}" "${6:-}" "${7:-}" "${8:-}" "${9:-}"
    # 同一行再写一份机器可读的 TSV,给 CI 的断言用
    # (表格里用的是显示名,断言要按 key 匹配,所以另存一份)
    # ⚠️ TSV 的列序跟表格**不一样**:version 放在**最后**一列。
    #    断言那侧是按位置取列的(runtime-matrix.yml 取 $7 = code),
    #    要动 TSV 的列序,必须同步改 workflow 里的 awk。
    # 列序(8 列):runtime <TAB> init <TAB> signal <TAB> handler <TAB> nspid <TAB> secs <TAB> code <TAB> version
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$RUNTIME" "${2:-}" "${3:-}" "${5:-}" "${6:-}" "${7:-}" "${8:-}" "${4:-}" \
        >> "${OUT_DIR}/matrix.tsv"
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
        row "?" "$useinit" "${signal:-默认}" "?" "?" "?" "?" "?" "启动失败"
        return
    fi

    sleep 2

    # 读应用进程的 NSpid 与 SigCgt —— 全部在**容器内**读:
    #   - SigCgt 与 namespace 无关,容器内读和宿主机读一样
    #   - 容器自己的 /proc 是按容器 pid ns 挂载的,NSpid 末位正好是
    #     「应用在容器 ns 里的 PID」→ 无 --init 时 =1,加 --init 时 !=1
    # ⚠️ 不能扫「所有非 init 的进程」——docker exec 自己会起一个 sh,
    #    会被误认成应用。这里按 comm 精确匹配。
    # ⚠️ 匹配到多个时按 **PID 数值** 最小挑,不能按 /proc 的 glob(字典序)顺序:
    #    php-fpm 带 --init 时,FPM master 和它的 pool worker **comm 都是 php-fpm**,
    #    字典序里 "12" 排在 "7" 前面 → 探针会读到 worker(SigCgt 里没有 TERM),
    #    「有/无 TERM handler」那一格就在 有/无 之间乱跳(实测:两次 CI 实跑
    #    一次读到 master PID 7 → 有,一次读到 worker PID 10 → 无)。
    #    master 的 PID 最小 → 按数值排第一个就是它。
    local want="${APP_COMM[$RUNTIME]:-}" info nspid handler has_term
    info=$(docker exec "$name" sh -c "
      for p in /proc/[0-9]*; do
        [ \"\$(cat \$p/comm 2>/dev/null)\" = '$want' ] || continue
        echo \"\${p#/proc/}\"
      done | sort -n | head -1 | while read pid; do
        awk '/^NSpid/{print \$NF}' /proc/\$pid/status
        awk '/^SigCgt/{print \$2}' /proc/\$pid/status
      done" 2>/dev/null | tr -d '\r')
    nspid=$(echo "$info" | sed -n 1p)
    handler=$(echo "$info" | sed -n 2p)
    # ⚠️ 探针失败(handler 为空 / 不是十六进制)必须记成「?」,不能记成「无」——
    #    「无 handler」是个**有含义的结论**,读不到掩码和「确认没装」完全是两回事。
    #    nspid / version 的兜底口径就是「?」,这里跟它们保持一致。
    if [ -z "${handler//[[:space:]]/}" ]; then
        has_term="?"
    else
        has_term=$(python3 -I -c "
m=int('$handler',16)
print('有' if (m>>14)&1 else '无')" 2>/dev/null || echo '?')
    fi

    # 实测运行时版本 —— probe 命令来自该变种的 VERSION 文件
    local probe version raw
    probe=$(awk -F':' '/^probe:/{gsub(/^[ \t]+|[ \t]+$/,"",$2); print $2; exit}' "$RUNTIME/VERSION" 2>/dev/null)
    raw=$(docker exec "$name" sh -c "$probe" 2>&1)
    version=$(printf '%s' "$raw" | grep -oE '[0-9]+(\.[0-9]+)*' | head -1)
    # ⚠️ 表里那列只留**第一串数字**,但 probe 的原始输出可能有好几行
    #   (c 变种的 /toolchain.version 是「gcc 15.2.0」+「libc: musl-1.2.6-r9」两行)。
    #   原样另存一份到 versions.txt,artifact 里能查全 —— 别让 musl 的版本
    #   只活在文档的散文里(散文不带版本号来源,没法复核)。
    printf '%s\t%s\t%s\n' "$RUNTIME" "${version:-?}" "$(printf '%s' "$raw" | tr '\t\n' '  ')" \
        >> "${OUT_DIR}/versions.txt"

    # docker stop:测耗时和退出码
    local start end code secs running
    start=$(date +%s%N)
    # ⚠️ 用 `-t`,**不要用 `--timeout`**:
    #   `--timeout` 这个名字是 Docker CLI **v28+** 才有的(v28 里 `--time` 降级成
    #   deprecated 别名,新名字是 `--timeout`)。老 CLI(实测 27.1.1)碰到 `--timeout`
    #   直接报 "unknown flag: --timeout",**而且什么也不停**。
    #   `-t` 是跨版本都认的那个 shorthand(v27 是 `--time` 的,v28 是 `--timeout` 的)。
    #   见 docs/matrix.md「docker stop 的 flag 有版本坑」那节。
    docker stop -t "$STOP_TIMEOUT" "$name" >/dev/null 2>&1
    end=$(date +%s%N)
    secs=$(( (end - start) / 1000000 ))
    # ⚠️ stop 失败必须**当场发现**,不能靠退出码:
    #   `docker inspect .State.ExitCode` 对**还在运行**的容器返回 **0** ——
    #   stop 一旦没生效(flag 不认 / daemon 报错),整张表就变成
    #   「全都 0.0s / exit 0 / 正常退出 ✓」,**结论正好反过来,而且一声不响**。
    #   实测:老 CLI 上 compare.sh 对 c/csig 四行全报「正常退出 ✓」,
    #   而 CI 实跑同一批是 137 卡 / 143 / 0 / 0。
    #   所以先确认容器真的停了,再读退出码。
    running=$(docker inspect "$name" --format '{{.State.Running}}' 2>/dev/null)
    if [ "$running" = "true" ]; then
        code="stop未生效"
    else
        code=$(docker inspect "$name" --format '{{.State.ExitCode}}' 2>/dev/null)
    fi

    local verdict
    # docker stop 只有三条出路:进程自己退(0)、被 stop 信号按默认动作杀掉(128+n)、
    # 宽限期耗尽被 SIGKILL 强杀(137)。
    # ⚠️ 文案跟 docs/matrix.md 的「判定」列**逐字一致** —— 那张表是本脚本的输出,
    #    对不上就谈不上「由 CI 现算、可复现」。
    case "$code" in
        stop未生效) verdict="**stop 未生效(容器仍在运行)—— 退出码不可信**" ;;
        0)   verdict="正常退出 ✓" ;;
        143) verdict="优雅退出 ✓(SIGTERM 生效)" ;;
        137) verdict="**卡住 ✗(宽限期耗尽后被 SIGKILL 强杀)**" ;;
        2)
            # go 无 --init 时的 exit 2 不是异常,是 Go runtime 的兜底:
            # dieFromSignal 里两次 raise 都没死(进程是 namespace init,
            # 内核把默认动作=终止的信号丢了)→ 落到 exit(2)。
            # 见 docs/matrix.md「go 的 exit 2」一节。
            # ⚠️ 只有「无 --init」时才是这个原因:有 --init 时 go 是普通进程,
            #    exit 2 就是 panic(Go 的 panic 也 exit 2)—— 那才是异常。
            if [ "$RUNTIME" = "go" ] && [ "$useinit" = "no" ]; then
                verdict="Go runtime 兜底 exit(2)(内核丢弃了 SIGTERM)"
            else
                verdict="**异常退出码 $code**"
            fi
            ;;
        *)   verdict="**异常退出码 $code**" ;;
    esac
    # ⚠️ 137 有两种来路,别混为一谈:
    #   · 宽限期耗尽 → 进程还活着 → **卡住**(关机被拖满整个宽限期)
    #   · 进程此前就已被别的 SIGKILL 杀掉 → docker stop 秒回,根本不是「卡住」
    # 用耗时区分:docker stop --timeout N,宽限期内不死就会耗掉 ~N 秒。
    if [ "$code" = "137" ] && [ "$secs" -lt $((STOP_TIMEOUT * 900)) ]; then
        verdict="**被 SIGKILL 强杀 ✗(宽限期没耗尽 —— 进程此前就已被强杀)**"
    fi

    row "${DISPLAY_NAME[$RUNTIME]:-$RUNTIME}" "$useinit" "${signal:-SIGTERM(默认)}" \
        "${version:-?}" "$has_term" "${nspid:-?}" \
        "$((secs / 1000)).$((secs % 1000 / 100))" "$code" "$verdict"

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
: > "${OUT_DIR}/versions.txt"
echo
echo "### 各运行时作为容器 PID 1 的关停行为"
echo
echo '| 运行时 | --init | stop 信号 | 运行时版本 | 应用有 SIGTERM handler | 应用 NSpid 末位 | stop 耗时 | exit code | 判定 |'
echo '|---|---|---|---|---|---|---|---|---|'

for rt in "${RUNTIMES[@]}"; do
    RUNTIME="$rt"
    image="$REGISTRY/$rt"
    docker image inspect "$image" >/dev/null 2>&1 || {
        row "$rt" "?" "?" "?" "?" "?" "?" "?" "镜像不存在"; continue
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
echo "  exit 2   = go 无 --init 时是 Go runtime 的兜底(内核丢弃了 SIGTERM),不是异常;"
echo "             别的运行时 exit 2 是 panic(Go 的 panic 也 exit 2)"
echo
echo "  应用 NSpid 末位:1 = 应用就是容器的 namespace init(受 PID-1 保护)"
echo "                  ≠1 = 有别的进程当 init(比如 docker-init),应用是普通进程"
echo
echo "  机器可读版本见 matrix.tsv(8 列):"
echo "    runtime <TAB> init <TAB> signal <TAB> handler <TAB> nspid <TAB> secs <TAB> code <TAB> version"
