#!/bin/bash
# 断电重启后按 tmuxline-snapshot 的记录重建 tmux(2026-12-13 cote 加)。
# 开机时由 tmuxline-restore.service 调用一次,也可手工运行。
# 会话名、窗口顺序与窗口名、分屏布局、目录照旧;原来跑 Claude 的分屏执行 `claude --resume <会话号>`,
# 原来跑白名单监控程序(btop、htop、top-procs)的分屏重新启动该程序;
# 恢复后停在等待输入,不会自动继续干活。已经存在的同名会话跳过,不会重复建。
# 可用环境变量改位置(测试用):TMUXLINE_STATE_DIR、TMUXLINE_SOCKET、TMUXLINE_CLAUDE_CMD。
set -u
STATE=${TMUXLINE_STATE_DIR:-$HOME/.local/state/tmuxline}
CLAUDE=${TMUXLINE_CLAUDE_CMD:-claude}
SNAP="$STATE/snapshot.tsv"
ALLOW=" ${TMUXLINE_RESTORE_PROGS:-btop htop top-procs} "   # 同 tmuxline-snapshot
T=(tmux); [ -n "${TMUXLINE_SOCKET:-}" ] && T=(tmux -L "$TMUXLINE_SOCKET")
log() { echo "tmuxline-restore: $*"; }
[ -s "$SNAP" ] || { log "没有记录 $SNAP,跳过"; exit 0; }
mkdir -p "$STATE"
exec 9>"$STATE/run.lock"   # 2026-12-14 由 lock 改名:12-14 开机拉起的 tmux 服务端还占着旧 lock
flock -w 30 9 || { log "拿不到锁,跳过"; exit 1; }

# 2026-12-14:建会话时关掉锁的文件描述符 9——否则新起的 tmux 服务端继承它、一直占着锁,之后快照全部跳过(cote 实测)。
# systemd 下第一次启动 tmux 服务端时放进独立 scope,恢复任务结束或被停止都不会带走 tmux
first_tmux=("${T[@]}")
if [ -n "${INVOCATION_ID:-}" ] && command -v systemd-run >/dev/null && ! "${T[@]}" list-sessions >/dev/null 2>&1; then
  first_tmux=(systemd-run --user --scope --quiet --collect --unit="tmuxline-server-$(date +%s)" "${T[@]}")
fi

# 重建期间额度侧栏先别自己冒出来(它的 hook 会插进一条分屏,打乱布局),最后统一补
BAR_PAUSE=${QUOTA_SIDEBAR_STATE:-$HOME/.local/state/quota-sidebar}/pause
mkdir -p "${BAR_PAUSE%/*}" && : > "$BAR_PAUSE"
trap 'rm -f "$BAR_PAUSE"' EXIT

declare -A skip made winid lastpane hasbar
cur_win=
while IFS=$'\t' read -r s wi wn wl pi cwd sid cmd want auto; do
  [ -n "$s" ] || continue
  [ -n "${skip[$s]:-}" ] && continue
  if [ -z "${made[$s]:-}" ]; then
    if "${T[@]}" has-session -t "=$s" 2>/dev/null; then skip[$s]=1; log "会话 $s 已存在,跳过"; continue; fi
  fi
  [ -d "$cwd" ] || cwd=$HOME
  key="$s:$wi"
  if [ "${cmd:-}" = quota-sidebar ]; then hasbar[$key]=$wl; continue; fi   # 侧栏最后统一补,见文末
  # 要敲进命令行的两项再核一遍:会话号只认字母数字和 -,程序只认白名单
  [[ ${sid:--} =~ ^[A-Za-z0-9-]+$ ]] || sid=-
  [[ $ALLOW == *" ${cmd%% *} "* && ${cmd:-} =~ ^[A-Za-z0-9\ ._=/:-]+$ ]] || cmd=-
  if [ -z "${winid[$key]:-}" ]; then
    if [ -z "${made[$s]:-}" ]; then
      out=$("${first_tmux[@]}" new-session -d -P -F '#{window_id} #{pane_id}' -s "$s" -n "$wn" -c "$cwd" -x 200 -y 50 9>&-) || { log "建会话 $s 失败"; skip[$s]=1; continue; }
      first_tmux=("${T[@]}"); made[$s]=1
    else
      out=$("${T[@]}" new-window -d -P -F '#{window_id} #{pane_id}' -t "=$s:" -n "$wn" -c "$cwd") || { log "建窗口 $s/$wn 失败"; continue; }
    fi
    winid[$key]=${out% *}; pane=${out#* }; lastpane[$key]=$pane
    case ${want:-} in on|off) "${T[@]}" set-option -w -t "${winid[$key]}" @quota_sidebar "$want" ;; esac
    [ "${auto:-}" = auto ] && "${T[@]}" set-option -w -t "${winid[$key]}" @auto_name "$wn"
  else
    # 从上一个新建的分屏往后切:新分屏排在它后面,编号顺序与记录一致;
    # 从窗口(当前分屏)切会插在第 1 个后面,顺序倒过来,select-layout 后程序跑到别的格子里(2026-12-14 cote 上下两个 btop 对调)
    pane=$("${T[@]}" split-window -d -P -F '#{pane_id}' -t "${lastpane[$key]}" -c "$cwd") || { log "分屏 $s/$wn 失败"; continue; }
    lastpane[$key]=$pane
    "${T[@]}" select-layout -t "${winid[$key]}" "$wl" 2>/dev/null || true
  fi
  if [ "$sid" != - ] && [ -n "$sid" ]; then
    "${T[@]}" send-keys -t "$pane" "$CLAUDE --resume $sid" Enter
    log "$s/$wn 恢复 Claude $sid"
  elif [ -n "${cmd:-}" ] && [ "$cmd" != - ]; then
    "${T[@]}" send-keys -t "$pane" "$cmd" Enter
    log "$s/$wn 重新启动 $cmd"
  else
    log "$s/$wn 恢复到 $cwd"
  fi
done < "$SNAP"
rm -f "$BAR_PAUSE"
if [ -n "$("${T[@]}" show-options -gqv @quota_sidebar_cmd 2>/dev/null)" ]; then
  "${T[@]}" run-shell '#{@quota_sidebar_cmd} sync'
  # 有多个分屏的窗口:侧栏补上后分屏数才与记录一致,这时布局才套得上
  for key in "${!hasbar[@]}"; do [ -n "${winid[$key]:-}" ] && "${T[@]}" select-layout -t "${winid[$key]}" "${hasbar[$key]}" 2>/dev/null; done
fi
exit 0
