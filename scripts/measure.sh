#!/bin/bash
# Sample the running installation without opening a panel or changing its settings.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
pids="$(pgrep -x NeverSleep || true)"
if [[ ! "$pids" =~ ^[0-9]+$ ]]; then
    echo "请保持一份 NeverSleep 运行，关闭设置和其他测试实例后再测量。" >&2
    exit 1
fi
guard_pid="$(pgrep -P "$pids" -x LidGuard || true)"
clang -Wall -Wextra -O2 scripts/measure.c -o .build/measure
echo "正在采样 60 秒。请保持面板和设置关闭，期间不要切换会话。" >&2
.build/measure "$pids" ${guard_pid:+"$guard_pid"} > .build/measurement.csv
if [[ "$pids" != "$(pgrep -x NeverSleep || true)" || "$guard_pid" != "$(pgrep -P "$pids" -x LidGuard || true)" ]]; then
    echo "测量期间进程发生变化，请重新测量。" >&2
    exit 1
fi
awk -F, '
NR == 1 { next }
{
    m[$1]+=$5
    if ($1==0) { ts=$3; cpu-=$4; wakes-=$6 }
    if ($1==60) { dt=$3-ts; cpu+=$4; wakes+=$6 }
}
END {
    for (i=0;i<=60;i++) {
        if (!(i in m)) exit 1
        sum+=m[i]
        if (m[i]>peak) peak=m[i]
    }
    printf "进程合计 · 平均 %.2f MiB · 采样峰值 %.2f MiB · 单核平均 CPU %.3f%% · 每秒中断唤醒 %.2f\n",sum/61,peak,100*cpu/dt,wakes/dt
}' .build/measurement.csv
