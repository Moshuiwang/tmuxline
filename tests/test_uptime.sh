#!/bin/bash
# 整机运行时长段测试:TMUX_UPTIME_SECS 给定秒数
ROOT=$(cd "$(dirname "$0")/.." && pwd); fail=0
chk() { if [ "$1" = "$2" ]; then echo "ok   $3 → $1"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
u() { TMUX_UPTIME_SECS=$1 bash "$ROOT/claude/tmux-uptime.sh"; }
chk "$(u 1200)"      "0H"  "不到半小时"
chk "$(u 1800)"      "1H"  "半小时进到 1H"
chk "$(u 56700.42)"  "16H" "15.75 小时四舍五入(带小数)"
chk "$(u 84600)"     "1D"  "23.5 小时进位满 24 → 1D"
chk "$(u 216000)"    "3D"  "2.5 天进到 3D"
chk "$(u 561600)"    "1W"  "6.5 天进位满 7 → 1W"
chk "$(u 2548799)"   "4W"  "不到 29.5 天:4W"
chk "$(u 2548800)"   "1M"  "29.5 天进位满 30 → 1M"
chk "$(u 7776000)"   "3M"  "90 天"
chk "$(u 31492800)"  "1Y"  "364.5 天进位满 365 → 1Y"
chk "$(u 63072000)"  "2Y"  "730 天"
chk "$(u abc)"       ""    "读不到数字不输出"
exit $fail
