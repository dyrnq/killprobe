#!/usr/bin/env bash
# sigcheck.sh — 判断一个进程对某个信号的处理方式
#
# 用法:
#   ./sigcheck.sh <pid>              # 全部信号概览
#   ./sigcheck.sh <pid> TERM         # 单信号判定
#   ./sigcheck.sh <pid> TERM --ns    # 附带 PID namespace init 提示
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
# 信号 N 对应位 (N-1):SIGTERM = bit 14 = 0x4000,SIGINT = bit 2 = 0x2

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
decode() {   # $1=十六进制掩码  $2=信号编号  →  0 或 1
    python3 -I - "$1" "$2" <<'PY'
import sys
mask = int(sys.argv[1], 16)
bit  = int(sys.argv[2]) - 1          # 信号 N 对应位 N-1
print("1" if (mask >> bit) & 1 else "0")
PY
}

verdict() {  # $1=cgt  $2=ign  $3=blk  $4=信号编号
    local c g b
    c=$(decode "$1" "$4"); g=$(decode "$2" "$4"); b=$(decode "$3" "$4")
    if   [ "$b" = "1" ]; then echo "BLOCKED  → 信号挂起,不递送"
    elif [ "$g" = "1" ]; then echo "IGNORED  → 显式丢弃"
    elif [ "$c" = "1" ]; then echo "HANDLED  → 有 handler(是否真退出要实测)"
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
nspid_all=$(awk '/^NSpid/{$1="";print}' "$st" 2>/dev/null | tr -s ' ')

# --- 单信号模式 -------------------------------------------------------------
if [ -n "$want" ]; then
    signo=0
    for i in $(seq 1 31); do
        [ "${SIG_NAMES[$((i-1))]}" = "$want" ] && { signo=$i; break; }
    done
    [ "$signo" -eq 0 ] && { echo "未知信号名: $want" >&2; usage; }

    echo "PID $pid  $want (信号 $signo): $(verdict "$cgt" "$ign" "$blk" "$signo")"

    # PID namespace init 的额外限制
    if [ "$nspid" = "1" ] && [ "$signo" != "9" ] && [ "$signo" != "19" ]; then
        b=$(decode "$blk" "$signo")
        if [ "$b" = "1" ]; then
            cat >&2 <<EOF

  ⚠ 该进程是 PID namespace 的 init (NSpid=$nspid_all),但 $want 被屏蔽了:
    → 信号会「挂起待收」,不是被丢弃 —— systemd 就是这么干的(用 signalfd 取走)。
    → 内核那条「丢默认动作信号」的规则对它不触发。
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
    c=$(decode "$cgt" $i); g=$(decode "$ign" $i); b=$(decode "$blk" $i)
    printf "  %-8s %-7s %-7s %-7s %s\n" \
        "${SIG_NAMES[$((i-1))]}" "$c" "$g" "$b" "$(verdict "$cgt" "$ign" "$blk" "$i")"
done

if [ "$nspid" = "1" ]; then
    echo
    echo "  ⚠ 该进程是 PID namespace 的 init (NSpid=$nspid_all)"
    echo "    → 它收不到「默认动作=终止」的信号(如 SIGTERM),除非自己装了 handler"
    echo "    → 只有 SIGKILL(9)/SIGSTOP(19) 强制投递"
fi

if [ "$state" = "D" ]; then
    echo
    echo "  ⚠ State=D (uninterruptible sleep):信号会挂起,直到那个 syscall 返回才递送"
    echo "    → 卡在 NFS/磁盘 IO 的进程,装没装 handler 都杀不掉"
fi
