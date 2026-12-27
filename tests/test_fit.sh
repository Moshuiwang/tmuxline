#!/bin/bash
# 侧栏放不下时的取舍(2026-12-24):只取 quota-sidebar.sh 里的 fit 来跑,不开 tmux。
ROOT=$(cd "$(dirname "$0")/.." && pwd); fail=0
eval "$(sed -n '/^fit() {/,/^}/p' "$ROOT/sidebar/quota-sidebar.sh")"
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
# 机器 1 行、两个账号各 2 行、对话 5 行(开头是去留次序,带 b 的点要闪)
L=(头 ── 机器 甲1 甲2 乙1 乙2 "3b a" "1 b" "4b c" "0 d" "2 e"); nm=1; na=5; sizes=(2/1 2/1)
try() { rows=$1; fit; printf '%s|' "${V[@]}" | sed 's/  */ /g'; }
chk "$(try 13)" "机器|──额度|甲1|甲2|乙1|乙2|──会话|a|b|c|d|e|" "放得下:按编号全列,账号之间不空行"
chk "$(try 12)" "机器|──额度|甲1|甲2|乙1|乙2|──会话|a|b|c|d|e|" "正好放满:也是全列"
chk "$(try 11)" "机器|──额度|甲1|甲2|乙1|乙2|──会话|b|d|e|还有 2 个 |" "再少:收起次序靠后的,剩下的仍按编号排"
chk "$(try 9)" "机器|──额度|甲1|甲2|乙1|乙2|──会话|d|还有 4 个 |" "只剩一个位置:留给最要紧的"
chk "$(try 5)" "机器|──额度|甲1|甲2|乙1|" "再矮:不列对话,从最后一个账号起去标尺"
rows=13; fit; chk "${blink[*]}" "7 9" "闪的是哪几行"
rows=11; fit; chk "${blink[*]}" "" "收起的不闪"
# 侧栏下边框:16 格,本机时间和时区,不看 TIMEZONE
eval "$(sed -n '/^foot() {/,/^}/p' "$ROOT/sidebar/quota-sidebar.sh")"
for z in "Etc/UTC|╰── H UTC ─╯" "Asia/Shanghai|╰ H UTC+8 ─╯" "Pacific/Kiritimati|╰ H UTC+14 ╯" "America/Phoenix|╰ H UTC-7 ─╯" "Asia/Kolkata|╰ H +5:30 ─╯" "不存在|╰── H UTC ─╯"; do
  QUOTA_SIDEBAR_LOCALTIME=/usr/share/zoneinfo/${z%%|*}; out=$(foot | sed 's/#\[[^]]*\]//g')
  chk "$(sed 's/[0-9][0-9]:[0-9][0-9]/H/' <<< "$out") ${#out}" "${z#*|} 16" "下边框:${z%%|*}"
done
exit $fail
