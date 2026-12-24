#!/bin/bash
# 额度侧栏画面测试:数字、旧数、缺数,预计与底部状态栏逐项对照。用临时目录,不碰真实缓存。
ROOT=$(cd "$(dirname "$0")/.." && pwd); TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export PYTHONDONTWRITEBYTECODE=1 TMUX_CLAUDE_DIR=$TMP/c TMUX_CODEX_STATE_DIR=$TMP/x TMUX_AGY_STATE_DIR=$TMP/a
mkdir -p "$TMP"/{c,x,x-2,a}
printf 'TIMEZONE=Asia/Shanghai\nWEEK_PRED_SHOW=0\nSIDEBAR_PING=\n' > "$TMP/c/tmuxline.conf"
fail=0
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }

NOW=1798109670   # 2026-12-24 18:54:30 北京
once() { TMUX_CLAUDE_NOW=$NOW python3 "$ROOT/sidebar/quota-sidebar-collect.py" --once | sed 's/\x1b\[[0-9;]*m//g'; }
data() {
  echo "$NOW 31 1798110000 85 1798308000 50 1798308000 239 97 182 39" > "$TMP/c/tmux-claude-usage-api.dat"
  echo "$NOW 25 1798115180 15 1798652582 261 100" > "$TMP/x/tmux-codex-usage.dat"
  echo "$NOW 0 1798127666 31 1798322595 28 -" > "$TMP/x-2/tmux-codex-usage.dat"
  echo "$NOW 41 1798122960 0 - - - 30 1798460244 - - - - 273 0" > "$TMP/a/tmux-agy-usage.dat"
}
data; out=$(once)
chk "$(grep -c → <<< "$out")" 4 "四个账号都有"
chk "$(grep -o '→ *[0-9]*%' <<< "$out" | grep -o '[0-9]*%' | tr '\n' ' ')" "163% 249% 48% 188% " "预计"
chk "$(python3 -c '
import sys,unicodedata
print({sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in l) for l in sys.stdin.read().splitlines()})' <<< "$out")" "{11}" "每行正好 11 格"
chk "$(grep '∣' <<< "$out" | tr '\n' '|')" "••••∣•· 2天|∣······ 6天|••··∣·· 2天|••∣···· 4天|" "进度:竖线右边的格数等于还剩的天数"
chk "$(grep -oE '[0-9]+h[0-9]+m$|[0-9]+m$' <<< "$out" | tr '\n' ' ')" "6m 1h32m 5h0m 3h42m " "5 小时额度写还剩多久"
for left in 85000:23h 1800:30m 86400:1天 517000:6天 604000:7天; do
  echo "$NOW - - 50 $((NOW + ${left%:*})) - - - - - -" > "$TMP/c/tmux-claude-usage-api.dat"
  chk "$(once | grep -m1 '∣' | grep -oE '[0-9]+(天|h|m)$')" "${left#*:}" "周额度剩 ${left%:*} 秒"
done; data
# 与底部状态栏逐项对照(把状态栏的预计改成一直显示),不同已用、燃速、周初周末
for used in 0 7 33 85 100; do for left in 3600 200000 500000 560000 604000; do for rate in "- -" "0 50" "120 -" "900 97"; do
  echo "$NOW - - $used $((NOW + left)) - - $rate - -" > "$TMP/c/tmux-claude-usage-api.dat"
  a=$(TMUX_CLAUDE_NOW=$NOW TMUX_CLAUDE_AVAIL=159 bash "$ROOT/claude/tmux-claude-usage.sh" claude | sed 's/#\[[^]]*\]//g' | grep -o '→ [0-9]*' | tr -d '→ ')
  echo "$used $left $rate ${a:-0}"
done; done; done > "$TMP/bar"
bad=$(python3 - "$ROOT/sidebar/quota-sidebar-collect.py" "$TMP/bar" "$NOW" <<'P'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("q", sys.argv[1]); q = importlib.util.module_from_spec(spec); spec.loader.exec_module(q)
num = lambda x: None if x == "-" else int(x)
now = int(sys.argv[3]); rows = [l.split() for l in open(sys.argv[2])]
bad = [r for r in rows if (q.week_pred(int(r[0]), now + int(r[1]), num(r[2]), num(r[3]), now) or 0) != int(r[4])]
print(len(rows), len(bad), sum(int(r[4]) > 0 for r in rows) > 80)
P
)
chk "$bad" "100 0 True" "预计与底部状态栏一致(100 组)"
data; echo "$((NOW - 2820)) 31 1798109000 85 1798308000 50 1798308000 239 97 182 39" > "$TMP/c/tmux-claude-usage-api.dat"
echo "$((NOW - 90000)) 41 1798122960 0 - - - 30 1798460244 - - - - 273 0" > "$TMP/a/tmux-agy-usage.dat"
echo "$NOW 25 - 15 1798652582 - -" > "$TMP/x/tmux-codex-usage.dat"
out=$(once)
chk "$(grep -c '^Claude47m前' <<< "$out")" 1 "旧数标明多久前"
chk "$(grep -c -- '--已重置' <<< "$out")" 1 "已过重置时刻,旧数作废"
chk "$(grep -c '没数据' <<< "$out")" 1 "超过 24 小时算没数据"
chk "$(grep -c '25%    --' <<< "$out")" 1 "缺重置时刻写 --"
data
exit $fail
