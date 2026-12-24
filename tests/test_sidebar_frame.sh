#!/bin/bash
# 额度侧栏画面测试:数字、旧数、缺数。用临时目录,不碰真实缓存。
ROOT=$(cd "$(dirname "$0")/.." && pwd); TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export PYTHONDONTWRITEBYTECODE=1 TMUX_CLAUDE_DIR=$TMP/c TMUX_CODEX_STATE_DIR=$TMP/x TMUX_AGY_STATE_DIR=$TMP/a
mkdir -p "$TMP"/{c,x,x-2,a}
printf 'TIMEZONE=Asia/Shanghai\nSIDEBAR_PING=\n' > "$TMP/c/tmuxline.conf"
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
chk "$(grep -c "[▰▱]" <<< "$out")" 8 "四个账号都有"
chk "$(grep -c "预计\|→" <<< "$out")" 0 "不显示预计"
chk "$(python3 -c '
import sys,unicodedata
print({sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in l) for l in sys.stdin.read().splitlines()})' <<< "$out")" "{14}" "每行正好 14 格"
# 白色那段(现在)换成 | 再比:没有别的地方用白色
marks=$(TMUX_CLAUDE_NOW=$NOW python3 "$ROOT/sidebar/quota-sidebar-collect.py" --once | sed 's/\x1b\[38;2;255;255;255m./|/g; s/\x1b\[[0-9;]*m//g' | grep '[▰▱]' | tr -d ' ' | tr '\n' ' ')
chk "$marks" "▰▰▰▱▱▱▱▱▱| ▰▰▰▰▰▰▰▰▰|▰▰▱▱ ▰▰▰▱▱▱|▱▱▱ ▰|▱▱▱▱▱▱▱▱▱▱▱▱ |▱▱▱▱▱▱▱▱▱ ▰▰▰▰▱▱▱▱▱|▱▱▱▱ ▰▰|▰▱▱▱▱▱▱ ▰▰▰▰▱|▱▱▱▱▱▱▱▱ " "标尺:实心是已用,白色是现在,5 小时在上、7 天在下"
chk "$(grep -o '[0-9]*%  *[0-9]*天' <<< "$out" | tr -s ' ' | tr '\n' '|')" "85% 2天|15% 6天|31% 2天|30% 4天|" "周额度一行写已用和还剩几天"
chk "$(grep -oE '[0-9]+h[0-9]+m$|[0-9]+m$' <<< "$out" | tr '\n' ' ')" "6m 1h32m 5h0m 3h42m " "5 小时额度写还剩多久"
for left in 85000:23h 1800:30m 86400:1天 517000:6天 604000:7天; do
  echo "$NOW - - 50 $((NOW + ${left%:*})) - - - - - -" > "$TMP/c/tmux-claude-usage-api.dat"
  chk "$(once | grep -m1 ' 50% ' | grep -oE '[0-9]+(天|h|m)$')" "${left#*:}" "周额度剩 ${left%:*} 秒"
done; data
data; echo "$((NOW - 2820)) 31 1798109000 85 1798308000 50 1798308000 239 97 182 39" > "$TMP/c/tmux-claude-usage-api.dat"
echo "$((NOW - 90000)) 41 1798122960 0 - - - 30 1798460244 - - - - 273 0" > "$TMP/a/tmux-agy-usage.dat"
echo "$NOW 25 - 15 1798652582 - -" > "$TMP/x/tmux-codex-usage.dat"
out=$(once)
chk "$(grep -c '^Claude *47m前' <<< "$out")" 1 "旧数标明多久前"
chk "$(grep -c -- '-- *已重置' <<< "$out")" 1 "已过重置时刻,旧数作废"
chk "$(grep -c '没数据' <<< "$out")" 1 "超过 24 小时算没数据"
chk "$(grep -c '25%  *--' <<< "$out")" 1 "缺重置时刻写 --"
data
chk "$(TMUX_CLAUDE_NOW=$NOW bash "$ROOT/claude/tmux-claude-usage.sh" poll | wc -c)" 0 "底部额度隐藏时只查不输出"
# 信号塔:看最近 10 次通了几成
net=$(python3 - "$ROOT/sidebar/quota-sidebar-collect.py" <<'P'
import importlib.util, re, sys
spec = importlib.util.spec_from_file_location("q", sys.argv[1]); q = importlib.util.module_from_spec(spec); spec.loader.exec_module(q)
m = q.Machine()
for ms, past in ((415, [1] * 10), (415, [1] * 9 + [0]), (1400, [1, 0, 0]), (False, [0, 0]), (None, None)):
    m.net, m.history = ({"BJ": ms}, {"BJ": past}) if past else ({}, {})
    line = m.net_line("BJ", 600, 1000)
    assert q.width(line) == 14
    line = re.sub(r"\033\[[0-9;]*m", "", line); print(q.SIGNAL.index(line[0]), line[1:].split())
m.net, m.history = {"BJ": 415}, {"BJ": [1]}
for link, color in ((True, q.GREEN), (False, q.YELLOW)):
    m.link = link; line = m.net_line("BJ", 600, 1000)
    assert q.width(line) == 14 and q.c(color, "ᵀ") in line
print("角标")
P
)
chk "$(tr '\n' ' ' <<< "$net")" "3 ['BJ', '415ms'] 2 ['BJ', '415ms'] 1 ['BJ', '1.4s'] 0 ['BJ', '断'] 0 ['BJ', '…'] 角标 " "信号塔格数、延迟、直连绿 / 中转黄的角标"
exit $fail
