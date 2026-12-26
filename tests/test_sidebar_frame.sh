#!/bin/bash
# 额度侧栏画面测试:数字、旧数、缺数。用临时目录,不碰真实缓存。
ROOT=$(cd "$(dirname "$0")/.." && pwd); TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export PYTHONDONTWRITEBYTECODE=1 TMUX_CLAUDE_DIR=$TMP/c TMUX_CODEX_STATE_DIR=$TMP/x TMUX_AGY_STATE_DIR=$TMP/a QUOTA_SIDEBAR_SESSIONS=$TMP/none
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
chk "$(grep -c "^[•·∣]*\(5H\|7D\|Fa\)[•·∣]*$" <<< "$out")" 9 "四个账号的标尺都有,Claude 多一条 F"
chk "$(grep -c "预计\|→" <<< "$out")" 0 "不显示预计"
chk "$(python3 -c '
import sys,unicodedata
print({sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in l) for l in sys.stdin.read().splitlines()})' <<< "$out")" "{14}" "每行正好 14 格"
chk "$(grep '^[•·∣]*\(5H\|7D\|Fa\)[•·∣]*$' <<< "$out" | tr '\n' ' ')" "••••······5H·∣ ••••••7D•∣••·· •••••••··∣··Fa ••••·····∣··5H •∣··········7D ············5H ••••·····∣··7D •••∣••······5H ••••·∣······7D " "标尺:字母是限额种类,粗点是已用,竖线是现在"
chk "$(grep -c "0%  *-$" <<< "$out")" 1 "没用过的额度还没开始计时:写 -"
# 限额有几条画几条:没有 5 小时的不画,AGY 有两种周额度就画两条
echo "$NOW - - 15 1798652582 - -" > "$TMP/x/tmux-codex-usage.dat"
echo "$NOW - - 60 1798460244 - - 30 1798460244 - - - - - -" > "$TMP/a/tmux-agy-usage.dat"
chk "$(once | sed '1,/─/d' | grep '^[•·∣]*[3-9A-Z][A-Za-z][•·∣]*$' | tr -d '•·∣\n')" "5H7DFa7D5H7D3PGm" "限额条数可以多可以少"
data
chk "$(grep -oE '[0-9]+% +[今明一二三四五六日] ?[0-9:]+$' <<< "$out" | tr -s ' ' | tr '\n' '|')" "85% 日02:00|15% 四01:43|31% 日06:03|30% 一20:17|" "周额度写哪天几点重置(同底部状态栏,去掉周字和空格)"
chk "$(grep -oE '[0-9]+h[0-9]+m$|[0-9]+m$' <<< "$out" | tr '\n' ' ')" "6m 1h32m 3h42m " "5 小时额度写还剩多久"
for at in "1798110000:今19:00" "1798130000:明00:33" "1798652582:四01:43"; do
  echo "$NOW - - 50 ${at%%:*} - - - - - -" > "$TMP/c/tmux-claude-usage-api.dat"
  chk "$(once | sed '1,/─/d' | grep -m1 ' 50% ' | grep -oE '[^ ]+$')" "${at#*:}" "重置时刻写法 ${at#*:}"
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
# 逼到极限:数字、名字、时刻取各种极端值,任何组合都不报错、每行都正好 14 格
chk "$(python3 "$ROOT/tests/sidebar_limits.py" "$ROOT/sidebar/quota-sidebar-collect.py" | tail -n1)" "OK" "极端值不超宽、不报错"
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
    m.link = {"BJ": link, "CF": None}; line = m.net_line("BJ", 600, 1000)
    assert q.width(line) == 14 and q.c(color, "ᵀ") in line
assert "ᵀ" not in m.net_line("CF", 200, 800)
assert q.ping_hosts({"SIDEBAR_PING": "a", "SIDEBAR_PING2": "second.lan"}) == {"BJ": "a", "seco": "second.lan"} and list(q.ping_hosts({"SIDEBAR_PING": "a", "SIDEBAR_PING2": "x"})) == ["BJ", "x"]
assert q.ping_hosts({"SIDEBAR_PING": "", "SIDEBAR_PING2": ""}) == {}
print("角标")
P
)
chk "$(tr '\n' ' ' <<< "$net")" "3 ['BJ', '415ms'] 2 ['BJ', '415ms'] 1 ['BJ', '1.4s'] 0 ['BJ', '断'] 0 ['BJ', '…'] 角标 " "信号塔格数、延迟、直连绿 / 中转黄的角标"
exit $fail
