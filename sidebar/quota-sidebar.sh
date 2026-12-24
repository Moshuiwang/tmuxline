#!/bin/bash
# 额度侧栏(产品说明见 sidebar/product.md)。装到 ~/.local/bin/quota-sidebar,由 quota-sidebar.conf 里的按键和 hook 调用。
#   pane            在侧栏分屏里显示画面(后台没在跑就拉起一份,全机共用)
#   toggle <窗口>   只开或关这个窗口,并记住
#   all             全部打开 / 全部关掉;打开后新建窗口自动带上
#   sync [窗口]     按「该不该有、放不放得下」补上、收起、把宽度调回 14;不带窗口 = 全部
#   bar             底部状态栏的额度换一档:自动(当前窗口开着侧栏就隐藏)→ 一直显示 → 一直不显示
#   go <字母> <客户端>  跳到侧栏里编号 M<字母> 的窗口(在别的会话里)
#   line            按各会话当前窗口开没开侧栏,把底部改成一行或两行
#   init            载入配置时把记住的那一档写回 tmux
#   gone <窗口>     有分屏没了:只剩侧栏就一起关;侧栏被手动关掉就记住
# 记在哪:窗口变量 @quota_sidebar=on/off(单独定过的,断电恢复靠存档带回);全部开关在 $STATE/all(1 或 0);底部额度那一档在 $STATE/bar。
# 测试用环境变量:QUOTA_SIDEBAR_STATE、QUOTA_SIDEBAR_RUN 换目录。
set -u
W=14; MIN=120
SELF=$(readlink -f "$0")
RUN=${QUOTA_SIDEBAR_RUN:-}
if [ -z "$RUN" ]; then
  RUN=${XDG_RUNTIME_DIR:-/run/user/$UID}; [ -d "$RUN" ] && [ -w "$RUN" ] || RUN=$HOME/.cache
  RUN+=/quota-sidebar
fi
STATE=${QUOTA_SIDEBAR_STATE:-$HOME/.local/state/quota-sidebar}

# 放不下时:先少列几个对话(至少留 2 个),再去掉机器和网络,额度留到最后。用 show_pane 的 L rows nm nq na
fit() {
  local room=$((rows - nm - nq)) hide more
  if [ "$room" -lt $((na < 4 ? na : 4)) ]; then L=("${L[0]}" "${L[@]:nm+1}"); nm=0; room=$((rows - nq)); fi
  if [ "$na" -gt "$room" ]; then
    if [ "$room" -lt 2 ]; then L=("${L[@]:0:nm+nq+1}"); return; fi
    hide=$((na - room + 1))   # 最后一行让给「还有 N 个」
    more="还有 $hide 个"; [ "$hide" -lt 10 ] && more+="     " || more+="    "
    L=("${L[@]:0:nm+nq+room}" "$more")
  fi
}

show_pane() {
  mkdir -p "$RUN" || exit 1
  exec 8>>"$RUN/readers"; flock -s 8           # 表示有人在看;进程没了锁自动放开
  exec 7<> <(:)                                # 永远读不到东西的管道:read -t 当 sleep 用,不起进程
  trap 'printf "\033[?25h\033[?7h"' EXIT
  trap 'last=; resized=1' WINCH
  stty -echo 2>/dev/null
  printf '\033[?25l\033[?7l\033[2J'
  local last="" resized=1 rows=24 started=0 i top body out at nm nq na
  local -a L
  while :; do
    [ "$resized" = 1 ] && { resized=0; read -r rows _ < <(stty size 2>/dev/null); [[ ${rows:-} =~ ^[1-9][0-9]*$ ]] || rows=24; }
    L=()
    [ -r "$RUN/frame" ] && mapfile -t L < "$RUN/frame"
    read -r at nm nq na <<< "${L[0]:-}"
    if [[ ! "${at:-} ${nm:-} ${nq:-} ${na:-}" =~ ^[0-9]+\ [0-9]+\ [0-9]+\ [0-9]+$ ]] || [ $((EPOCHSECONDS - at)) -gt 20 ]; then
      if [ $((EPOCHSECONDS - started)) -ge 10 ]; then
        started=$EPOCHSECONDS
        setsid -f /usr/bin/python3 "${SELF%/*}/quota-sidebar-collect.py" "$RUN" </dev/null >/dev/null 2>"$RUN/error.log" 7>&- 8>&-
      fi
      at=0; L=(0 "启动中        ")
    elif [ $((nm + nq + na)) -gt "$rows" ]; then fit; fi
    body=${L[*]:1}
    if [ "$body" != "$last" ]; then
      last=$body; out=$'\033[?2026h'
      top=$((rows - ${#L[@]} + 1)); [ "$top" -lt 0 ] && top=0   # 贴着底边放,上面留空
      for ((i = 1; i <= top; i++)); do out+=$'\033['"$i;1H"$'\033[2K'; done
      for ((i = 1; i < ${#L[@]} && i <= rows; i++)); do out+=$'\033['"$((top + i));1H${L[i]}"; done
      printf '%s\033[?2026l' "$out"
    fi
    if [ "$at" = 0 ]; then read -r -t 0.5 -u 7; else read -r -t 2 -u 7; fi
  done
}

[ "${1:-}" = pane ] && show_pane

# ---- 以下都要跟 tmux 说话。PATH 里的 tmux 可能与服务端版本不符,用服务端自己的(同 tmux-claude-age.sh) ----
T=tmux
if [ -n "${TMUX:-}" ]; then
  spid=${TMUX#*,}; spid=${spid%%,*}
  sexe=$(readlink "/proc/$spid/exe" 2>/dev/null) && [ -x "$sexe" ] && T=$sexe
fi
mkdir -p "$STATE" "$RUN" || exit 1
exec 9>"$RUN/tmux-${spid:-0}.lock"; flock -w 10 9 || exit 1   # 几个 hook 同时来时排队,免得一个窗口开出两条

# 断电恢复正在重建窗口(tmuxline-restore 放的标记,2 分钟内有效):先不动,它最后会统一补
case ${1:-} in sync|gone) [ -n "$(find "$STATE/pause" -mmin -2 2>/dev/null)" ] && exit 0 ;; esac

all_on() { local v=0; [ -r "$STATE/all" ] && read -r v < "$STATE/all"; [ "$v" = 1 ]; }
bar_mode() { local v=""; [ -r "$STATE/bar" ] && read -r v < "$STATE/bar"; case $v in on|off) echo "$v" ;; *) echo auto ;; esac; }
wanted() { # $1=窗口变量
  case $1 in on) return 0 ;; off) return 1 ;; *) all_on ;; esac
}
look() { # $1=窗口 → want width count bar(侧栏分屏号,没有为空) barw
  local p mark pw ww q
  want=""; width=0; count=0; bar=""; barw=0
  while IFS='|' read -r p mark pw ww q; do
    count=$((count + 1)); width=$ww; want=$q
    [ "$mark" = 1 ] && { bar=$p; barw=$pw; }
  done < <($T list-panes -t "$1" -F '#{pane_id}|#{@quota_sidebar_pane}|#{pane_width}|#{window_width}|#{@quota_sidebar}' 2>/dev/null)
  [ "$count" -gt 0 ]
}
clear_style() {
  $T set -wu -t "$1" @quota_sidebar_open ';' set -wu -t "$1" pane-border-lines ';' \
     set -wu -t "$1" pane-border-style ';' set -wu -t "$1" pane-active-border-style 2>/dev/null
}
style() { # $1=窗口:只有侧栏一条分屏时不画线;还有别的分屏就画暗灰细线
  local lines=spaces
  [ "$count" -gt 2 ] && lines=single
  $T set -w -t "$1" @quota_sidebar_open 1 ';' set -w -t "$1" pane-border-lines "$lines" ';' \
     set -w -t "$1" pane-border-style 'fg=#45475a' ';' set -w -t "$1" pane-active-border-style 'fg=#45475a'
}
sync_one() { # $1=窗口
  look "$1" || return 0
  if [ -n "$bar" ] && [ "$count" = 1 ]; then $T kill-pane -t "$bar"; return; fi
  if wanted "$want" && [ "$width" -ge "$MIN" ]; then
    if [ -z "$bar" ]; then
      # 放大状态下切分屏会取消放大,等取消放大后(下次 sync)再补
      [ "$($T display -p -t "$1" '#{window_zoomed_flag}')" = 1 ] && return
      bar=$($T split-window -d -h -f -l "$W" -t "$1" -P -F '#{pane_id}' "exec bash '$SELF' pane" 9>&-) || return
      $T set -p -t "$bar" @quota_sidebar_pane 1
      count=$((count + 1))
    elif [ "$barw" != "$W" ] && [ "$($T display -p -t "$1" '#{window_zoomed_flag}')" = 0 ]; then
      $T resize-pane -t "$bar" -x "$W"
    fi
    style "$1"
  elif [ -n "$bar" ]; then
    $T kill-pane -t "$bar"; clear_style "$1"
  fi
}
sync_all() { local w; for w in $($T list-windows -a -F '#{window_id}' | sort -u); do sync_one "$w"; done; }

line() {
  local s want now
  while IFS='|' read -r s want now; do
    if [ "$want" = 1 ]; then [ "$now" = on ] || $T set -t "$s" status on
    else [ "$now" = on ] && $T set -u -t "$s" status; fi
  done < <($T list-sessions -F '#{session_id}|#{E:@one_line_want}|#{status}' 2>/dev/null)
}

case ${1:-} in
  toggle)
    look "$2" || exit 0
    if wanted "$want"; then $T set -w -t "$2" @quota_sidebar off
    else
      $T set -w -t "$2" @quota_sidebar on
      [ "$width" -lt "$MIN" ] && $T display-message "屏幕太窄,变宽后会出现额度侧栏"
    fi
    sync_one "$2" ;;
  all)
    if all_on; then v=0; else v=1; fi
    echo "$v" > "$STATE/all"
    for w in $($T list-windows -a -F '#{window_id}' | sort -u); do $T set -wu -t "$w" @quota_sidebar; done
    sync_all ;;
  sync) if [ -n "${2:-}" ]; then sync_one "$2"; else sync_all; fi ;;
  line) ;;
  go)
    to=$(sed -n "s/^${2//[^a-m]/} //p" "$RUN/jump" 2>/dev/null | head -n1)
    { [ -n "$to" ] && $T switch-client -c "${3:-}" -t "$to" 2>/dev/null; } || $T display-message "没有 M$2 这个窗口" ;;
  init) $T set -g @quota_bar "$(bar_mode)" ;;
  bar)
    case $(bar_mode) in
      auto) v=on; msg="底部额度:一直显示" ;;
      on)   v=off; msg="底部额度:一直不显示" ;;
      *)    v=auto; msg="底部额度:自动(当前窗口开着侧栏就隐藏)" ;;
    esac
    echo "$v" > "$STATE/bar"; $T set -g @quota_bar "$v" ';' display-message "$msg" ;;
  gone)
    look "$2" || exit 0
    if [ -n "$bar" ]; then sync_one "$2"
    elif [ "$($T show -wqv -t "$2" @quota_sidebar_open)" = 1 ]; then
      $T set -w -t "$2" @quota_sidebar off; clear_style "$2"
    fi ;;
  *) echo "用法:quota-sidebar pane | toggle <窗口> | all | bar | line | go <字母> <客户端> | init | sync [窗口] | gone <窗口>" >&2; exit 2 ;;
esac
line
exit 0
