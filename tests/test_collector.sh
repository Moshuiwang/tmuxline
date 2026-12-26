#!/bin/bash
# 额度侧栏后台的测试(2026-12-26):窗口名跟着对话名走、没开侧栏时也跑、没人连着就停。独立 tmux + 假的会话记录。
ROOT=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d); I=coltest$$; T="tmux -L $I"; U="tmux -L ${I}o -f /dev/null"
unset TMUX TMUX_PANE QUOTA_SIDEBAR_TMUX
export PYTHONDONTWRITEBYTECODE=1 QUOTA_SIDEBAR_SESSIONS=$W/s QUOTA_SIDEBAR_RUN=$W/run QUOTA_SIDEBAR_STATE=$W/state QUOTA_SIDEBAR_CODEX_INDEX=$W/codex.jsonl
export TMUX_CLAUDE_DIR=$W/c TMUX_CODEX_STATE_DIR=$W/x TMUX_AGY_STATE_DIR=$W/a
trap '$U kill-server 2>/dev/null; $T kill-server 2>/dev/null; sleep 0.3; rm -rf "$W" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$I" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/${I}o"' EXIT
fail=0; chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
wait_for() { for _ in $(seq "${4:-60}"); do [ "$(eval "$1" 2>/dev/null)" = "$2" ] && break; sleep 0.1; done; chk "$(eval "$1" 2>/dev/null)" "$2" "$3"; }
mkdir -p "$W"/{s,run,state,c,x,a}; cp "$(command -v sleep)" "$W/claude"; cp "$(command -v sleep)" "$W/codex"
$T -f /dev/null new-session -d -s t -x 159 -y 30 "$W/claude 300"; $T rename-window bash
P=$($T list-panes -F '#{pane_id}'); PID=$($T list-panes -F '#{pane_pid}'); WIN=$($T list-panes -F '#{window_id}'); NOW=1790000000
name() { $T display -p -t "$WIN" '#{window_name}'; }
rec() { # $1=名字 $2=谁起的 $3=什么时候 $4=提问过
  jq -n --argjson pid "$PID" --arg p "$P" --arg n "$1" --arg by "$2" --argjson at "$3" --argjson now $NOW --argjson asked "${4:-1}" \
    '{pid:$pid,sessionId:"s1",kind:"interactive",tmux:"t:@0.\($p)",status:"busy",statusUpdatedAt:(($now-60)*1000),name:$n,nameSource:$by,nameSince:($at*1000)} + (if $asked == 1 then {promptedAt:1} else {} end)' > "$W/s/$PID.json"; }
marks() { QUOTA_SIDEBAR_TMUX=$($T display -p '#{socket_path},#{pid}') TMUX_CLAUDE_NOW=$NOW python3 "$ROOT/sidebar/quota-sidebar-collect.py" --marks; }

rec "启动时的名字" auto $NOW 0; marks; chk "$(name)" bash "还没提过问:不跟"
rec "修登录" auto $NOW; marks; chk "$(name)" "修登录" "没人起过名字:用对话名"
rec "修登录和注册" auto $NOW; marks; chk "$(name)" "修登录和注册" "对话名变了跟着变"
rec '很长很长的一个自动起的名字' auto $NOW; marks; chk "$(name)" "很长很长的一个…" "自动起的太长:截到 16 格"
rec 'a#[fg=red]b;c|d#(touch x)' auto $NOW; marks; chk "$(name)" "a [fg=red]b c d…" "名字里的样式、分号、竖线去掉"
rec "-t x; kill-server;" auto $NOW; marks; chk "$(name)" "-t x kill-server" "名字当不成 tmux 命令"
$T rename-window -t "$WIN" 周报; marks; rec "又换了" auto $NOW; marks; chk "$(name)" "周报" "人在 tmux 里改过:自动的不再盖"
rec "旧的手工名" user $((NOW - 50)); marks; chk "$(name)" "周报" "更早的 /rename 不盖"
NOW=$((NOW + 100)); rec "新名字特别特别特别特别长" user $NOW; marks; chk "$(name)" "新名字特别特别特别特别长" "之后又 /rename:以最后改的为准,不截到 16 格"
$T rename-window -t "$WIN" 手工2; NOW=$((NOW + 10)); marks; chk "$(name)" "手工2" "再在 tmux 里改:又以 tmux 的为准"
$T rename-window -t "$WIN" bash; marks; chk "$(name)" "新名字特别特别特别特别长" "改回 bash:重新跟着对话名"
before=$($T show -w -t "$WIN"); marks; chk "$($T show -w -t "$WIN")" "$before" "没变化时什么都不写"
# 存档要记得名字是自动的
TMUXLINE_SOCKET=$I TMUXLINE_STATE_DIR=$W/snap TMUXLINE_CLAUDE_SESSIONS=$W/none bash "$ROOT/tmux/tmuxline-snapshot.sh"; chk "$(cut -f10 "$W/snap/snapshot.tsv")" auto "存档:自动起的名字"
$T rename-window -t "$WIN" 手工3
TMUXLINE_SOCKET=$I TMUXLINE_STATE_DIR=$W/snap TMUXLINE_CLAUDE_SESSIONS=$W/none bash "$ROOT/tmux/tmuxline-snapshot.sh"; chk "$(cut -f10 "$W/snap/snapshot.tsv")" - "存档:人起的名字"
# Codex:按会话号查它自己记的名字
$T new-window -d -t t: -n codex "$W/codex 300"; CW=$($T list-windows -F '#{window_id}' | tail -n1)
printf '%s\n' '{"id":"c1","thread_name":"旧名"}' '{bad' '{"id":"c2","thread_name":"别人的"}' '{"id":"c1","thread_name":"查日志"}' > "$W/codex.jsonl"
marks; chk "$($T display -p -t "$CW" '#{window_name}')" codex "Codex 没报会话号:不动"
$T set -p -t "$CW" @codex_state busy ';' set -p -t "$CW" @codex_since $((NOW - 200)) ';' set -p -t "$CW" @codex_id c1; marks
chk "$($T display -p -t "$CW" '#{window_name}|#{@codex_state}|#{@codex_age}')" "查日志|busy|3m" "Codex:用最后一次的名字,时长也算"
$T respawn-pane -k -t "$CW" "sleep 300"; marks; chk "$($T display -p -t "$CW" '#{@codex_state}#{@codex_age}#{@codex_since}#{@codex_id}')" "" "Codex 被杀:残留清掉"

# Codex 钩子:后台 app-server 记着一个早已关掉的 tmux,要改找默认的那个(用 TMUX_TMPDIR 隔开,不碰正在用的)
mkdir -p "$W/td" "$W/proj"; D="env TMUX_TMPDIR=$W/td tmux"; $D -f /dev/null new-session -d -s d -c "$W/proj" "$W/codex 300"; sleep 0.3
printf '{"session_id":"c-9","cwd":"%s"}' "$W/proj" | HOME=$W TMUX_TMPDIR=$W/td TMUX=/nosuch,1,0 TMUX_PANE=%0 bash "$ROOT/codex/tmux-codex-hook.sh" busy
chk "$($D display -p -t d '#{@codex_state} #{@codex_id}')" "busy c-9" "Codex 钩子记着的 tmux 已关掉:照样写对窗口"; $D kill-server

# 后台启停:没开侧栏,只有状态栏在跑
sed "s#~/.claude/tmux-claude-[a-z]*.sh#/dev/null#g; s#~/.claude/#$ROOT/claude/#g" "$ROOT/claude/tmux-status-extra.conf" > "$W/extra.conf"
sed "s#~/.claude/tmux-claude-[a-z]*.sh#/dev/null#g" "$ROOT/claude/tmux-status-stage-section.conf" > "$W/stage.conf"
$T set -g @quota_sidebar_cmd "bash $ROOT/sidebar/quota-sidebar.sh" ';' source-file "$W/stage.conf" ';' source-file "$W/extra.conf"
running() { pgrep -fc "quota-sidebar-collect.py $W/run"; }
chk "$(running)" 0 "没人连着、没开侧栏:后台不跑"
NOW=$(date +%s); rec x user 1; $T rename-window -t "$WIN" w; $U new-session -d -s o -x 159 -y 30 "$T attach -t t"; $U set -g status off
wait_for running 1 "有人连着:状态栏把后台拉起来"
wait_for "$U capture-pane -p -t o | tail -n1 | grep -c '● 1m'" 1 "没开侧栏:底部圆点和时长照常"
chk "$($U capture-pane -p -t o | tail -n1 | grep -c '○')" 0 "底部的点不闪"
pkill -f "quota-sidebar-collect.py $W/run"; sleep 0.3; touch -d '1 min ago' "$W/run/frame"; sed -i '1s/^[0-9]*/1/' "$W/run/frame"; wait_for running 1 "后台被杀:自己回来"
$U kill-server; wait_for running 0 "人走了、没开侧栏:后台停" 120
chk "$(ls "$W/run" | grep -c 'frame\|idle')" 0 "停下时不留旧画面"
SP=$($T split-window -d -h -l 16 -P -F '#{pane_id}' "bash $ROOT/sidebar/quota-sidebar.sh pane"); $T set -p -t "$SP" @quota_sidebar_pane 1
wait_for "ls $W/run/idle | wc -l" 1 "开着侧栏但没人连着:放慢"
a=$(head -c10 "$W/run/frame"); sleep 11; b=$(head -c10 "$W/run/frame"); chk "$((b - a >= 8 && EPOCHSECONDS - b <= 12)) $($T capture-pane -p -t "$SP" | grep -c 启动中)" "1 0" "放慢时画面照样在更新,侧栏不当它停了"
$U new-session -d -s o -x 159 -y 30 "$T attach -t t"; wait_for "ls $W/run/idle 2>/dev/null | wc -l" 0 "人回来:恢复原速" 100
chk "$(cat "$W/run/error.log" 2>/dev/null)" "" "后台没有报错"
exit $fail
