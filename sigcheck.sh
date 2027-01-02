#!/usr/bin/env bash
# sigcheck.sh — 判断一个进程对某个信号的处理方式
#
# 用法:
#   ./sigcheck.sh <pid>              # 全部信号概览
#   ./sigcheck.sh <pid> TERM         # 单信号判定
#
# ⚠️ PID namespace init 的提示是**自动**加的(读 NSpid 末位判断),
#    没有开关 —— 不需要(也不能)传什么 --ns 之类的参数。
#
# 判据 (/proc/<pid>/status):
#   SigCgt  bit 置位  → 进程为该信号装了 handler (signal() / sigaction())
#   SigIgn  bit 置位  → 显式 SIG_IGN,信号被丢弃
#   SigBlk  bit 置位  → 被 sigprocmask() 屏蔽,信号挂起直到解除屏蔽
#   三者都无           → 走默认动作
#
#   重要:SIGTERM 的默认动作就是「终止」。所以「没有 TERM handler」其实是好事
#   (一发就死)。真正会卡住的是这四种:
#     ① 有 handler 但不退出
#     ② 显式忽略
#     ③ 被屏蔽
#     ④ 是 PID namespace 的 init 且没有 TERM handler → 内核直接丢弃
#        (见 man 7 pid_namespaces;判据是 NSpid 字段最后一个数字 == 1)
#
# 信号 N 对应位 (N-1):SIGTERM = bit 14 = 0x4000,SIGINT = bit 1 = 0x2

set -uo pipefail

SIG_NAMES=( HUP INT QUIT ILL TRAP ABRT BUS FPE KILL USR1 SEGV USR2 PIPE ALRM TERM
             STKFLT CHLD CONT STOP TSTP TTIN TTOU URG XCPU XFSZ VTALRM PROF WINCH IO PWR SYS )

usage() {
    cat >&2 <<EOF
用法: $(basename "$0") <pid> [信号名]

  <pid>       进程 PID
  [信号名]    HUP INT QUIT ILL TRAP ABRT BUS FPE KILL USR1 SEGV USR2 PIPE ALRM
              TERM STKFLT CHLD CONT STOP TSTP TTIN TTOU URG XCPU XFSZ VTALRM
              PROF WINCH IO PWR SYS

示例:
  $(basename "$0") 1234            # 全部信号概览
  $(basename "$0") 1234 TERM       # 只看 SIGTERM
EOF
    exit 1
}

[ $# -ge 1 ] || usage

# --- 位图解码:把 /proc 里的十六进制掩码按位拆开 ------------------------------
# ⚠️ 一次 python3 就算出全部 31 个信号的三组位。
#    旧实现每个信号要 fork 6 次 python3(3 次 decode + verdict 里再 3 次),
#    31 个信号 = 186 次 fork,全量概览实测要 2.6s。
decode_all() {   # $1=cgt $2=ign $3=blk → 每行 "信号名 cgt位 ign位 blk位"
    # ⚠️ 信号名表从 bash 侧传进来 —— SIG_NAMES 是唯一的真相来源。
    #    这里**不要**再抄一份:两份表一旦对不上,位号就会静默错位,
    #    而且不会报错,只会给出看起来很有理的错误结论。
    python3 -I - "$1" "$2" "$3" "${SIG_NAMES[*]}" <<'PY'
import sys
cgt, ign, blk = (int(x, 16) for x in sys.argv[1:4])
names = sys.argv[4].split()
for i, n in enumerate(names, 1):
    bit = i - 1                        # 信号 N 对应位 N-1
    print(n, (cgt >> bit) & 1, (ign >> bit) & 1, (blk >> bit) & 1)
PY
}

verdict() {  # $1=cgt位  $2=ign位  $3=blk位
    if   [ "$3" = "1" ]; then echo "BLOCKED  → 信号挂起,不递送"
    elif [ "$2" = "1" ]; then echo "IGNORED  → 显式丢弃"
    elif [ "$1" = "1" ]; then echo "HANDLED  → 有 handler(是否真退出要实测)"
    else                     echo "DEFAULT  → 走内核默认动作"
    fi
}

pid="$1"
want="${2:-}"

st="/proc/${pid}/status"
if [ ! -r "$st" ]; then
    echo "读不到 $st —— 进程不存在,或当前用户无权查看" >&2
    exit 1
fi

cgt=$(awk '/^SigCgt/{print $2}' "$st")
ign=$(awk '/^SigIgn/{print $2}' "$st")
blk=$(awk '/^SigBlk/{print $2}' "$st")
state=$(awk '/^State/{print $2}' "$st")
nspid=$(awk '/^NSpid/{print $NF}' "$st" 2>/dev/null)
# ⚠️ 不要用 awk '$1=""; print' —— 那会把字段分隔符留在最前面,
#    NSpid 就会变成 " 68941"(带前导空格),再 tr -s ' ' 也压不掉。
#    这里把第 2 个字段起重新拼一遍,层数多少都能拼对。
nspid_all=$(awk '/^NSpid/{s=""; for(i=2;i<=NF;i++) s=s (i>2?" ":"") $i; print s}' "$st" 2>/dev/null)

# 一次算完全部信号的位,后面都从这里取
BITC=""; BITG=""; BITB=""
while read -r _name _c _g _b; do
    BITC="${BITC}${_c}"; BITG="${BITG}${_g}"; BITB="${BITB}${_b}"
done < <(decode_all "$cgt" "$ign" "$blk")

# --- 单信号模式 -------------------------------------------------------------
if [ -n "$want" ]; then
    signo=0
    for i in $(seq 1 31); do
        [ "${SIG_NAMES[$((i-1))]}" = "$want" ] && { signo=$i; break; }
    done
    [ "$signo" -eq 0 ] && { echo "未知信号名: $want" >&2; usage; }

    c="${BITC:$((signo-1)):1}"; g="${BITG:$((signo-1)):1}"; b="${BITB:$((signo-1)):1}"

    echo "PID $pid  $want (信号 $signo): $(verdict "$c" "$g" "$b")"

    # PID namespace init 的额外限制
    # ⚠️ 只有「这个信号」会被丢弃/递送,不是整个进程一刀切:
    #    内核对 namespace init 只递送它「已装 handler」的信号。
    #    所以提示必须按该信号的判定分情况,不能一律说「会被丢弃」——
    #    对已经 HANDLED 的信号说「会被丢弃」是误导。
    if [ "$nspid" = "1" ] && [ "$signo" != "9" ] && [ "$signo" != "19" ]; then
        if [ "$b" = "1" ]; then
            cat >&2 <<EOF

  ⚠ 该进程是 PID namespace 的 init (NSpid=$nspid_all),但 $want 被屏蔽了:
    → 信号会「挂起待收」,不是被丢弃 —— systemd 就是这么干的(用 signalfd 取走)。
    → 内核那条「丢默认动作信号」的规则对它不触发。
EOF
        elif [ "$c" = "1" ]; then
            cat >&2 <<EOF

  ✓ 该进程是 PID namespace 的 init (NSpid=$nspid_all),但它给 $want 装了 handler:
    → 内核对 namespace init 只递送「已装 handler」的信号,所以 $want **递送得到**。
    → 会不会退出取决于 handler 自己的逻辑(要实测才知道)。
EOF
        elif [ "$g" = "1" ]; then
            cat >&2 <<EOF

  ⚠ 该进程是 PID namespace 的 init (NSpid=$nspid_all),且把 $want 设成了 SIG_IGN:
    → $want 会被丢弃,进程不会退出。
    → 解法:容器加 --init,或让程序自己装 $want 的 handler。
EOF
        else
            cat >&2 <<EOF

  ⚠ 该进程是 PID namespace 的 init (NSpid=$nspid_all):
    内核只递送它「已装 handler」的信号;默认动作=终止的信号(如 TERM)会被丢弃。
    只有 SIGKILL(9)/SIGSTOP(19) 是强制投递的。
    → 当容器 PID 1 且不处理 SIGTERM 时,只有 SIGKILL 杀得掉,关机会干等超时。
    → 解法:容器加 --init,或让程序自己装 SIGTERM handler。
EOF
        fi
    fi
    exit 0
fi

# --- 全信号概览 -------------------------------------------------------------
echo "PID $pid  State=$state  NSpid=$nspid_all"
printf "  %-8s %-7s %-7s %-7s %s\n" 信号 SIGCGT SIGIGN SIGBLK 判定
for i in $(seq 1 31); do
    c="${BITC:$((i-1)):1}"; g="${BITG:$((i-1)):1}"; b="${BITB:$((i-1)):1}"
    printf "  %-8s %-7s %-7s %-7s %s\n" \
        "${SIG_NAMES[$((i-1))]}" "$c" "$g" "$b" "$(verdict "$c" "$g" "$b")"
done

if [ "$nspid" = "1" ]; then
    echo
    echo "  ⚠ 该进程是 PID namespace 的 init (NSpid=$nspid_all)"
    echo "    → 它收不到「默认动作=终止」的信号(如 SIGTERM),除非自己装了 handler"
    echo "    → 只有 SIGKILL(9)/SIGSTOP(19) 强制投递"
fi

if [ "$state" = "D" ]; then
    echo
    echo "  ⚠ State=D (uninterruptible sleep):信号在 kill 时就已 pending(排队完成),"
    echo "    只是要等进程离开 D 状态、那个 syscall 返回后才会被处理"
    echo "    → D 状态一旦解除,信号照常按它自己的处置生效"
    echo "    → 只有 D 状态长期不解除时,连 SIGKILL 也只能挂着 —— 进程无法被回收"
fi
