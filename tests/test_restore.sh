#!/bin/bash
# 断电恢复测试(2026-12-13):独立 tmux server(-L)+ 临时目录,不碰正在用的 tmux 与 ~/.claude。
# 用一个 sleep 进程冒充 Claude,恢复时把 claude 命令换成 echo,核对窗口名、顺序、分屏与 --resume 会话号。
ROOT=$(cd "$(dirname "$0")/.." && pwd); S=restoretest$$
TMP=$(mktemp -d)
export TMUXLINE_SOCKET=$S TMUXLINE_STATE_DIR=$TMP/state TMUXLINE_CLAUDE_SESSIONS=$TMP/sessions TMUXLINE_CLAUDE_CMD="echo RESUMED" TMUXLINE_RESTORE_PROGS="sleep"
T="tmux -L $S -f /dev/null"
trap '$T kill-server 2>/dev/null; rm -rf "$TMP"' EXIT
fail=0
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
mkdir -p "$TMP/sessions" "$TMP/a" "$TMP/b"

# 原现场:会话 Cote,窗口 ops(假 Claude)、work(左右两个分屏)、mon(白名单程序 sleep 与非白名单程序 tail)
$T new-session -d -s Cote -n ops -c "$TMP/a" "bash -c 'sleep 300 & echo \$! > $TMP/pid; wait'"
$T new-window -d -t Cote: -n work -c "$TMP/b" 'sleep 300'
$T split-window -d -t Cote:work -c "$TMP/a" 'sleep 300'
$T new-window -d -t Cote: -n mon -c "$TMP/b" "bash -c 'sleep 301; true'"
$T split-window -d -t Cote:mon -c "$TMP/b" "bash -c 'tail -f /dev/null; true'"
$T split-window -d -t Cote:mon.1 -c "$TMP/b" "bash -c 'sleep 302; true'"
# 窗口命令直接就是 Claude(没有外层 shell),它自己就是分屏进程
$T new-window -d -t Cote: -n direct -c "$TMP/b" 'exec sleep 303'
sleep 0.3
for _ in $(seq 20); do [ -s "$TMP/pid" ] && break; sleep 0.1; done
printf '{"pid":%s,"sessionId":"sid-123","cwd":"%s","kind":"interactive"}\n' "$(cat "$TMP/pid")" "$TMP/a" > "$TMP/sessions/1.json"
printf '{"pid":%s,"sessionId":"sid-direct","cwd":"%s","kind":"interactive"}\n' "$($T display -p -t Cote:direct '#{pane_pid}')" "$TMP/a" > "$TMP/sessions/3.json"
printf '{"pid":999999,"sessionId":"dead","cwd":"/","kind":"interactive"}\n' > "$TMP/sessions/2.json"

bash "$ROOT/tmux/tmuxline-snapshot.sh"
snap=$(cut -f1,3,5,6,7,8 "$TMP/state/snapshot.tsv" | tr '\t' ' ' | tr '\n' '|')
chk "$snap" "Cote ops 0 $TMP/a sid-123 -|Cote work 0 $TMP/b - -|Cote work 1 $TMP/a - -|Cote mon 0 $TMP/b - sleep 301|Cote mon 1 $TMP/b - -|Cote mon 2 $TMP/b - sleep 302|Cote direct 0 $TMP/a sid-direct -|" "存档:窗口、分屏、目录、Claude 会话号、白名单程序;已退出的 Claude 与白名单外程序不记"

# 断电:服务端没了,存档不能被覆盖
$T kill-server
cp "$TMP/state/snapshot.tsv" "$TMP/before"
bash "$ROOT/tmux/tmuxline-snapshot.sh"
chk "$(cmp -s "$TMP/before" "$TMP/state/snapshot.tsv" && echo same)" "same" "tmux 没运行时存档保持不变"

# 恢复
bash "$ROOT/tmux/tmuxline-restore.sh" >/dev/null
chk "$($T list-windows -t Cote -F '#{window_name}' | tr '\n' ' ')" "ops work mon direct " "恢复:窗口顺序与名字"
chk "$($T list-panes -t Cote:work | wc -l)" "2" "恢复:work 窗口两个分屏"
chk "$($T display -p -t Cote:work.0 '#{pane_current_path}')" "$TMP/b" "恢复:分屏目录"
for _ in $(seq 100); do $T capture-pane -p -t Cote:ops | grep -q '^RESUMED --resume sid-123' && break; sleep 0.1; done
$T capture-pane -p -t Cote:ops > "$TMP/pane"; chk "$(grep -c "^RESUMED --resume sid-123" "$TMP/pane")" "1" "恢复:原 Claude 分屏执行 --resume 原会话号"

for _ in $(seq 100); do $T capture-pane -p -t Cote:direct | grep -q '^RESUMED --resume sid-direct' && break; sleep 0.1; done
chk "$($T capture-pane -p -t Cote:direct | grep -c '^RESUMED --resume sid-direct')" "1" "恢复:窗口直接就是 Claude 时也接回原会话"

for _ in $(seq 100); do $T display -p -t Cote:mon.0 '#{pane_current_command}' | grep -qx sleep && break; sleep 0.1; done
chk "$($T display -p -t Cote:mon.0 '#{pane_current_command}')" "sleep" "恢复:白名单程序重新启动"
chk "$(ps -o args= --ppid "$($T display -p -t Cote:mon.1 '#{pane_pid}')" | grep -c tail)" "0" "恢复:白名单外程序不启动"
# 三个分屏按屏幕上从上到下的顺序,各自跑的程序要与原现场一致(恢复后的 tmux 读本机配置,分屏编号可能从 1 起,所以按位置不按编号)
order() { $T list-panes -t Cote:mon -F '#{pane_top} #{pane_pid}' | sort -n | while read -r _ pp; do a=$(ps -o args= --ppid "$pp" | grep -o 'sleep 30[12]'); echo "${a:--}"; done | tr '\n' '|'; }
for _ in $(seq 100); do [ "$(order)" = "sleep 301|-|sleep 302|" ] && break; sleep 0.1; done
chk "$(order)" "sleep 301|-|sleep 302|" "恢复:三个分屏的程序各回原位(不上下对调)"
chk "$(flock -n "$TMP/state/run.lock" echo free)" "free" "恢复后 tmux 服务端不占着锁(否则之后快照全部跳过)"

# 再跑一次:会话已存在,不重复建
bash "$ROOT/tmux/tmuxline-restore.sh" >/dev/null
chk "$($T list-windows -t Cote | wc -l)" "4" "重复运行不重复建窗口"
# 目录名带制表符:不能错位成命令敲进去
$T kill-server 2>/dev/null; sleep 0.2; evil="$TMP/x"$'\t-\t'"touch $TMP/pwned"; mkdir -p "$evil" 2>/dev/null || { evil="$TMP/x"$'\t-\ttouch pwned'; mkdir -p "$evil"; }
$T new-session -d -s Evil -n w -c "$evil" "sleep 300"; sleep 0.3
bash "$ROOT/tmux/tmuxline-snapshot.sh"
chk "$(awk -F'\t' '{print NF" "$6" "$8}' "$TMP/state/snapshot.tsv" | head -n1 | cut -d' ' -f1,2)" "10 -" "存档:目录名带制表符不错位"
# 存档被写坏也不照敲
printf 'Bad\t0\tw\t-\t0\t%s\t-\ttouch %s/pwned\t-\nBad2\t0\tw\t-\t0\t%s\tx;touch\t-\t-\n' "$TMP" "$TMP" "$TMP" > "$TMP/state/snapshot.tsv"
$T kill-server; sleep 0.2; out=$(bash "$ROOT/tmux/tmuxline-restore.sh"); sleep 0.3
chk "$(grep -c '重新启动\|恢复 Claude' <<< "$out")" 0 "恢复:白名单以外的命令和不像会话号的都不敲"
exit $fail
