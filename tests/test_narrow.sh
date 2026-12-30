#!/bin/bash
# 窄屏(手机)标签测试(2026-12-30):同一会话同时连一个 59 列、一个 215 列的客户端,看两边各画什么;再真的点一遍每个格子。
ROOT=$(cd "$(dirname "$0")/.." && pwd); SOCK=narrow$$; TMP=$(mktemp -d); T="env -u TMUX -u TMUX_PANE tmux -L $SOCK"; O="env -u TMUX -u TMUX_PANE tmux -L ${SOCK}o"; fail=0
trap '$T kill-server 2>/dev/null; $O kill-server 2>/dev/null; rm -rf "$TMP" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$SOCK" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/${SOCK}o"' EXIT
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
for f in stage-section extra; do sed "s#~/.claude/tmux-claude-[a-z]*.sh#/dev/null#g; s#~/.claude/#$ROOT/claude/#g" "$ROOT/claude/tmux-status-$f.conf" > "$TMP/$f.conf"; done
export QUOTA_SIDEBAR_NO_MARKS=1 QUOTA_SIDEBAR_STATE=$TMP/state QUOTA_SIDEBAR_RUN=$TMP/run
printf 'set -g base-index 1\nset -g renumber-windows on\nset -g mouse on\nset -g window-size latest\nset -g @quota_sidebar_cmd "bash %s/sidebar/quota-sidebar.sh"\nsource-file %s\nsource-file %s\n' "$ROOT" "$TMP/stage-section.conf" "$TMP/extra.conf" > "$TMP/conf"
$T -f "$TMP/conf" new-session -d -s 演示 -n tmuxline -x 59 -y 30 "sleep 300"
$T source-file "$TMP/conf"   # 重载一次:画法不能套两层
for n in 💁-R1 jinshu👀 ops ceo 预算 DVB SHS claude-billing DVB-KPI; do $T new-window -d -t 演示: -n "$n" "sleep 300"; done
$T set -p -t 演示:3 @claude_state wait ';' set -p -t 演示:4 @claude_state busy ';' set -p -t 演示:5 @claude_state stuck
$O -f /dev/null new-session -d -s phone -x 59 -y 30 "sleep 0.5; env -u TMUX tmux -L $SOCK attach -t 演示"; $O set -g status off
$O new-session -d -s desk -x 215 -y 30 "sleep 0.5; env -u TMUX tmux -L $SOCK attach -t 演示"
sleep 2.5
bar() { $O capture-pane -p -t "$1" | tail -n "$2"; }
phone=$(bar phone 2); echo "$phone"
flat() { tr '\n' ' ' <<< "$1" | tr -s ' ' | sed 's/^ //; s/ $//'; }
chk "$(flat "$phone")" "1 tmuxline 2 💁-R1 3 jinshu👀 4 ops 5 ceo 6 预算 7 DVB 8 SHS 9 claude-b 10 DVB-KPI" "59 列:10 个窗口分两排全放下,没有会话名和时间"
desk=$(bar desk 2); echo "$desk"
chk "$(grep -c '演示' <<< "$desk") $(tail -n1 <<< "$desk" | grep -cE '[0-9]{2}:[0-9]{2} (UTC|[+-])') $(grep -c '9:claude-billing' <<< "$desk")" "1 1 1" "同一会话的宽屏照旧:会话名、时间、完整名字都在"
color() { $O capture-pane -ep -t phone | tail -n2 | grep -oP "38;2;[0-9;]+m(\e\[48;[0-9;]*m)? $1 " | grep -oP '^38;2;\d+;\d+;\d+'; }
chk "$(for i in 3 4 5; do color $i; done | tr '\n' ' ')" "38;2;249;226;175 38;2;137;220;235 38;2;243;139;168 " "颜色:轮到你黄、在干活青、卡住红"
# 点每个格子的正中:SGR 鼠标按下 + 松开
tap() { $O send-keys -t phone -l "$(printf '\e[<0;%d;%dM\e[<0;%d;%dm' "$1" "$2" "$1" "$2")"; sleep 0.4; $T display -p -t 演示: '#{window_index}'; }
chk "$(for i in 10 9 8 7 6 5 4 3 2 1; do tap $((((i - 1) % 5) * 11 + 6)) $((29 + (i - 1) / 5)); done | tr '\n' ' ')" "10 9 8 7 6 5 4 3 2 1 " "点哪格就切到哪个窗口"
$T set -g status on; sleep 2.5; out=$(bar phone 1); echo "$out"
chk "$(for i in $(seq 10); do [[ " $out " == *" $i "* ]] || printf '%s ' "$i"; done)" "" "只剩一行时 10 个编号都还在"
$T set -g status 2; for i in 11 12 13 14 15 16; do $T new-window -d -t 演示: -n "很长的名字$i" "sleep 300"; done; sleep 2.5; phone=$(bar phone 2); echo "$phone"
chk "$(for i in $(seq 16); do [[ " $(flat "$phone") " == *" $i "* ]] || printf '%s ' "$i"; done)" "" "16 个窗口也都看得到"
exit $fail
