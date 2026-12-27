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
chk "$(grep -c "^[•·∣f]\{14\}$" <<< "$out")" 9 "四个账号的标尺都有,Claude 多一条 Fable"
chk "$(grep -c "预计\|→" <<< "$out")" 0 "不显示预计"
chk "$(python3 -c '
import sys,unicodedata
print({sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in l) for l in sys.stdin.read().splitlines()})' <<< "$out")" "{14}" "每行正好 14 格"
chk "$(grep '^[•·∣f]\{14\}$' <<< "$out" | tr '\n' ' ')" "••••·········∣ •••••••••∣••·· •••••••··f···· ••••·····∣···· •∣············ ·············· ••••·····∣···· •••∣••········ ••••·∣········ " "标尺:粗点是已用,竖线是现在,Fable 的竖线是 f,不写别的字"
chk "$(grep -c "0%  *-$" <<< "$out")" 1 "没用过的额度还没开始计时:写 -"
# 限额有几条画几条:没有 5 小时的不画;AGY 只画主额度,3p 用得再多也不画,接口照给
echo "$NOW - - 15 1798652582 - -" > "$TMP/x/tmux-codex-usage.dat"
echo "$NOW - - 60 1798460244 - - 30 1798460244 - - - - - -" > "$TMP/a/tmux-agy-usage.dat"
chk "$(once | grep -c '^[•·∣f]\{14\}$') $(once | grep -c ' 60% ') $(once | grep -c ' 30% ')" "7 0 1" "限额条数可以多可以少,AGY 不画 3p"
chk "$(TMUX_CLAUDE_NOW=$NOW python3 "$ROOT/sidebar/quota-sidebar-collect.py" --json "$TMP" | jq -c '[.accounts[3].limits[] | [.id, .used_percent]]')" '[["7d_3p",60],["7d_gm",30]]' "接口里 3p 照给"
echo "$NOW - - 60 1798460244 45 1798460244 30 1798460244 - - - - - -" > "$TMP/a/tmux-agy-usage.dat"
chk "$(once | grep -c ' 45% ') $(once | grep -c ' 30% ')" "1 0" "AGY 还单独给 Ar 时:两个里画用得多的"
data
chk "$(grep -oE '[0-9]+% +[0-9]+d[0-9]+h$' <<< "$out" | tr -s ' ' | tr '\n' '|')" "85% 2d7h|15% 6d6h|31% 2d11h|30% 4d1h|" "周额度写还剩几天几小时"
chk "$(grep -oE '[0-9]+h[0-9]+m$|[0-9]+m$' <<< "$out" | tr '\n' ' ')" "6m 1h32m 3h42m " "5 小时额度写还剩多久"
for left in 10:1m 1500:25m 3569:59m 3570:1h0m 5100:1h25m 86369:23h59m 86370:1d0h 302400:3d12h 604800:7d0h; do
  echo "$NOW - - 50 $((NOW + ${left%%:*})) - - - - - -" > "$TMP/c/tmux-claude-usage-api.dat"
  chk "$(once | sed '1,/─/d' | grep -m1 ' 50% ' | grep -oE '[^ ]+$')" "${left#*:}" "剩 ${left%%:*} 秒写成 ${left#*:}"
done; data
chk "$(TMUX_CLAUDE_NOW=$NOW python3 "$ROOT/sidebar/quota-sidebar-collect.py" --json "$TMP" | jq -r '.accounts[0].limits[1].resets_at_text, .accounts[2].limits[0].resets_at_text' | tr '\n' '|')" "12-27 02:00 UTC+8|null|" "接口带具体的重置时刻和时区;没开始计时的没有"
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
