#!/bin/bash
# 圆点校正测试(2026-12-24):独立 tmux + 假的会话记录,看额度侧栏的后台按 Claude 自己的记录改正钩子写的状态。
ROOT=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d); T="tmux -L dottest$$"
trap '$T kill-server 2>/dev/null; rm -rf "$W" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/dottest$$"' EXIT
fail=0; chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
mkdir "$W/s"; cp "$(command -v sleep)" "$W/claude"   # 名叫 claude 的 sleep
$T -f /dev/null new-session -d -s t -x 200 -y 20 "$W/claude 300"
$T source-file "$ROOT/claude/tmux-status-extra.conf" 2>/dev/null
P=$($T list-panes -F '#{pane_id}'); PID=$($T list-panes -F '#{pane_pid}'); NOW=1790000000
get() { $T display -p -t "$P" "#{$1}"; }
rec() { # $1=状态 $2=几秒前 $3=提问过(默认是) $4=分屏号
  printf '{"pid":%s,"sessionId":"s1","kind":"interactive","tmux":"t:@0.%s","status":"%s","statusUpdatedAt":%s000%s}' "$PID" "${4:-$P}" "$1" $((NOW - $2)) "${3-,\"promptedAt\":1}" > "$W/s/$PID.json"; }
age() { PYTHONDONTWRITEBYTECODE=1 QUOTA_SIDEBAR_SESSIONS=$W/s QUOTA_SIDEBAR_TMUX=$($T display -p "#{socket_path},#{pid}") TMUX_CLAUDE_NOW=$NOW python3 "$ROOT/sidebar/quota-sidebar-collect.py" --marks; }
hookset() { $T set -p -t "$P" @claude_state "$1" ';' set -p -t "$P" @claude_since $((NOW - 9)); }
dot() { $T display -p -t "$P" "#{E:@$1}" | grep -o '#\[fg=#[0-9a-f]*\][●○]'; }
now() { echo "$(get @claude_state) $((NOW - $(get @claude_since))) $(get @claude_age | sed 's/#\[[^]]*\]//')"; }

hookset wait; rec busy 130; age; chk "$(now)" "busy 130 2m" "钩子说在等,其实在干活"
hookset busy; rec waiting 130; age; chk "$(now)" "stuck 130 2m" "在问你或等批准"
chk "$(dot tab2) $(dot tab2_cur)" "#[fg=#f38ba8]● #[fg=#b91c1c]●" "卡住画红点"
TMUX=x TMUX_PANE=$P TMUX_CLAUDE_TMUX="$T" TMUX_CLAUDE_NOW=$NOW bash "$ROOT/claude/tmux-claude-hook.sh" wait </dev/null; chk "$(get @claude_state)" stuck "提醒不把红点改黄"
hookset wait; rec shell 300; age; chk "$(now)" "back 300 5m" "后台命令还在跑"
chk "$(dot tab2) $(dot tab2_cur)" "#[fg=#6c7086]● #[fg=#45475a]●" "后台还在跑画灰点"
rec shell 700; age; chk "$(now)" "wait 700 11m" "后台命令挂满 10 分钟算轮到你"
$T set -p -t "$P" @claude_subs "a1:$NOW" ';' set -p -t "$P" @claude_sub_mark ✦; rec idle 60; age; chk "$(now)" "back 60 1m" "说完了、子代理还在跑"
$T set -pu -t "$P" @claude_subs ';' set -pu -t "$P" @claude_sub_mark; age; chk "$(now)" "wait 60 1m" "子代理也停了,轮到你"
# 读不懂就照旧用钩子的
for bad in '{bad' '{"pid":"x"}' '[]' '' "{\"pid\":$PID,\"kind\":\"interactive\",\"tmux\":7,\"status\":\"busy\",\"statusUpdatedAt\":1}"; do
  hookset wait; echo "$bad" > "$W/s/$PID.json"; age; chk "$(now)" "wait 9 0m" "记录读不懂:$bad"; done
hookset wait; rec newthing 60; age; chk "$(now)" "wait 9 0m" "没见过的状态"
hookset wait; rec busy 60 ',"promptedAt":1' %999; age; chk "$(now)" "wait 9 0m" "别的分屏的记录"
printf '{bad' > "$W/s/1.json"; printf '{"pid":999999,"kind":"interactive"}' > "$W/s/2.json"; rec busy 60; age; chk "$(now)" "busy 60 1m" "一份坏的不影响另一份"
PID0=$PID; PID=1; rm -f "$W"/s/*; hookset wait; rec busy 60; age; chk "$(now)" "wait 9 0m" "进程不在这个分屏里"; PID=$PID0; rm -f "$W"/s/*
$T set -pu -t "$P" @claude_state ';' set -pu -t "$P" @claude_since; rec idle 60 ""; age; chk "$(get @claude_state)" "" "刚打开没提问过:不画点"
exit $fail
