#!/bin/bash
# 记录 tmux 现场,供断电重启后 tmuxline-restore 恢复(2026-12-13 cote 加)。
# 每分钟由 tmuxline-snapshot.timer 调用;只读 tmux 与 Claude 会话记录,不改任何东西。
# 每个分屏一行(制表符分隔):会话 窗口序号 窗口名 窗口布局 分屏序号 目录 Claude会话号 监控程序命令(没有为 -)
# 第 9 列是窗口的额度侧栏开关(on / off,没单独定过为 -);侧栏自己的分屏记成 quota-sidebar。
# 第 10 列:窗口名是自动跟着对话名起的记 auto,人起的记 -(恢复后自动的继续跟)。
# 监控程序只记白名单里的(TMUXLINE_RESTORE_PROGS,缺省 btop htop top-procs),参数只保留安全字符。
# tmux 没在运行、没有分屏或恢复正在进行时不写,保留上一次的记录(断电后不会被空记录覆盖)。
# 可用环境变量改位置(测试用):TMUXLINE_STATE_DIR、TMUXLINE_CLAUDE_SESSIONS、TMUXLINE_SOCKET。
set -u
STATE=${TMUXLINE_STATE_DIR:-$HOME/.local/state/tmuxline}
SESS=${TMUXLINE_CLAUDE_SESSIONS:-$HOME/.claude/sessions}
T=(tmux); [ -n "${TMUXLINE_SOCKET:-}" ] && T=(tmux -L "$TMUXLINE_SOCKET")
ALLOW=" ${TMUXLINE_RESTORE_PROGS:-btop htop top-procs} "

# 分屏 shell 下正在跑的白名单程序 → 重启用的命令;脚本经解释器运行时取脚本名
prog_cmd() {
  local a; a=$(ps -o args= --ppid "$1" 2>/dev/null | head -n1)
  [ -n "$a" ] || { echo -; return; }
  set -f; set -- $a; set +f
  case "${1##*/}" in bash|sh|dash) [ $# -ge 2 ] && shift ;; esac
  local prog=${1##*/}; shift
  [[ $ALLOW == *" $prog "* ]] || { echo -; return; }
  local args="$*"
  [[ $args =~ ^[A-Za-z0-9\ ._=/:-]*$ ]] || args=
  echo "$prog${args:+ $args}"
}
mkdir -p "$STATE"
exec 9>"$STATE/run.lock"   # 2026-12-14 由 lock 改名:12-14 开机拉起的 tmux 服务端还占着旧 lock
flock -n 9 || exit 0

panes=$("${T[@]}" list-panes -a -F '#{session_name}	#{window_index}	#{window_name}	#{window_layout}	#{pane_index}	#{pane_pid}	#{?@quota_sidebar_pane,1,-}	#{?@quota_sidebar,#{@quota_sidebar},-}	#{?#{==:#{@auto_name},#{window_name}},auto,-}	#{pane_current_path}' 2>/dev/null) || exit 0
[ -n "$panes" ] || exit 0

# 正在运行的交互式 Claude:进程号 → 会话号 / 目录
declare -A cid ccwd
for f in "$SESS"/*.json; do
  [ -e "$f" ] || continue
  IFS=$'\t' read -r pid sid cwd < <(jq -r 'select(.kind == "interactive" and .sessionId != null) | [.pid, .sessionId, .cwd] | @tsv' "$f" 2>/dev/null) || continue
  [ -n "${pid:-}" ] && [ -d "/proc/$pid" ] || continue
  cid[$pid]=$sid; ccwd[$pid]=$cwd
done

# 某个 Claude 进程沿父进程链能走到分屏的 shell,就算属于这个分屏
declare -A pane_sid pane_cwd
for pid in "${!cid[@]}"; do
  p=$pid
  for _ in 1 2 3 4 5 6 7 8; do
    st=$(cat "/proc/$p/stat" 2>/dev/null) || break
    read -r _ pp _ <<< "${st##*) }"
    [ -n "$pp" ] && [ "$pp" -gt 1 ] || break
    pane_sid[$pp]=${cid[$pid]}; pane_cwd[$pp]=${ccwd[$pid]}
    p=$pp
  done
done
# 2026-12-24 tz:窗口命令直接就是 Claude 时(没有外层 shell),它自己就是分屏进程,父进程链里找不到。
# 放在后面写,盖过它自己派生出来的 Claude。
for pid in "${!cid[@]}"; do pane_sid[$pid]=${cid[$pid]}; pane_cwd[$pid]=${ccwd[$pid]}; done

tmp="$STATE/snapshot.tsv.tmp"
: > "$tmp"
while IFS=$'\t' read -r s wi wn wl pi ppid bar want auto cwd; do
  sid=${pane_sid[$ppid]:--}; cmd=-
  if [ "$bar" = 1 ]; then cmd=quota-sidebar; sid=-
  elif [ "$sid" != - ]; then cwd=${pane_cwd[$ppid]}; else cmd=$(prog_cmd "$ppid"); fi
  [[ $cwd == *[[:cntrl:]]* ]] && cwd=-   # 目录名带制表符会错开后面几列,恢复时被当成命令敲进去
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$s" "$wi" "$wn" "$wl" "$pi" "$cwd" "$sid" "$cmd" "$want" "$auto" >> "$tmp"
done <<< "$panes"
[ -s "$tmp" ] || { rm -f "$tmp"; exit 0; }
cmp -s "$tmp" "$STATE/snapshot.tsv" && { rm -f "$tmp"; exit 0; }
[ -e "$STATE/snapshot.tsv" ] && cp -p "$STATE/snapshot.tsv" "$STATE/snapshot.prev.tsv"
mv "$tmp" "$STATE/snapshot.tsv"
