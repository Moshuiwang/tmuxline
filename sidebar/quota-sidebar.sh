#!/bin/bash
# 额度侧栏(产品说明见 sidebar/prd.md)。装到 ~/.local/bin/quota-sidebar,由 quota-sidebar.conf 里的按键和 hook 调用。
#   pane            在侧栏分屏里显示画面(后台没在跑就拉起一份,全机共用)
#   toggle <窗口>   只开或关这个窗口,并记住
#   all             全部打开 / 全部关掉;打开后新建窗口自动带上
#   sync [窗口]     按「该不该有、放不放得下」补上、收起、把宽度调回原宽;不带窗口 = 全部
#   go <字母> <客户端>  跳到侧栏里编号 M<字母> 的窗口(在别的会话里)
#   quota [账号]、talks [all|编号]、host   给 AI 读的短查询,纯文字;status 是全部内容的 JSON,给脚本用。说明见 sidebar/interface.md
#   popup <客户端>  在这个客户端上弹出待定单浮窗(Ctrl-a y、点侧栏「会话」标题)
#   asks            给 AI 读的短查询:全部待定
#   width <窗口>    侧栏被拖宽拖窄了就调回原宽
#   line [foot|clock]  按各会话当前窗口开没开侧栏,把底部改成一行或两行,并算一行时标签该缩到第几档;带 foot 时再打印侧栏的下边框(底部一行的最右 16 格,接在侧栏正下方),带 clock 时只打印时间(底部两行时的最右下角)
#   gone [窗口]     有分屏没了:只剩侧栏就一起关;侧栏被手动关掉就记住
# 记在哪:窗口变量 @quota_sidebar=on/off(单独定过的,断电恢复靠存档带回);全部开关在 $STATE/all(1 或 0)。
# 测试用环境变量:QUOTA_SIDEBAR_STATE、QUOTA_SIDEBAR_RUN 换目录,QUOTA_SIDEBAR_LOCALTIME 换掉本机时区文件。
set -u
umask 077   # 运行目录和里面的文件只给自己看
W=16; MIN=120   # 左右边框各 1 格 + 里面 14 格(quota-sidebar-collect.py 的 W)

server_tmux() {   # PATH 里的 tmux 可能与服务端版本不符,用服务端自己的
  local sexe; T=tmux
  [ -n "${TMUX:-}" ] || return 0
  spid=${TMUX#*,}; spid=${spid%%,*}
  sexe=$(readlink "/proc/$spid/exe" 2>/dev/null) && [ -x "$sexe" ] && T=$sexe
  return 0
}
line() {
  local s want now old lv
  while IFS='|' read -r s want now old lv; do
    if [ "$want" != 1 ]; then [ "$now" = on ] && $T set -u -t "$s" status; continue; fi
    [ "${old:-0}" = "$lv" ] || $T set -t "$s" @tab_level "$lv"
    [ "$now" = on ] || $T set -t "$s" status on
  done < <($T list-sessions -F '#{session_id}|#{E:@one_line_want}|#{status}|#{@tab_level}|#{?#{E:@one_line_want},#{E:@tab_level_want},0}' 2>/dev/null)
}
# 侧栏的下边框:tmux 的底部那行左右全通,侧栏伸不进去,所以由那行的最右 16 格来画,看着就到底了。
# 右边嵌本机现在几点和时区(不看配置的 TIMEZONE),和左上角会话名同样的底色。不用 CST 这类缩写:好几个时区都叫 CST。
foot() {   # $1=clock 只要时间,不画边框
  local TZ=:${QUOTA_SIDEBAR_LOCALTIME:-/etc/localtime} t z text tail="" left
  export TZ; printf -v t '%(%H:%M %z)T' -1
  z=${t#* }; text=" ${t% *} "
  if [ "${z:1}" = 0000 ]; then text+=UTC
  elif [ "${z:3}" = 00 ]; then text+="UTC${z:0:1}$((10#${z:1:2}))"
  else text+="${z:0:1}$((10#${z:1:2})):${z:3}"; fi
  text+=" "; [ "${1:-}" = clock ] && { printf '%s' "#[fg=#cdd6f4,bg=#45475a,bold]$text#[default]"; return; }
  [ ${#text} -lt 14 ] && tail=─
  printf -v left '%*s' $((14 - ${#text} - ${#tail})) ''
  printf '%s' "#[fg=#585b70,bg=terminal]╰${left// /─}#[fg=#cdd6f4,bg=#45475a,bold]$text#[fg=#585b70,bg=terminal,nobold]$tail╯#[default]"
}
RUN=${QUOTA_SIDEBAR_RUN:-}
if [ -z "$RUN" ]; then
  RUN=${XDG_RUNTIME_DIR:-/run/user/$UID}; [ -d "$RUN" ] && [ -w "$RUN" ] || RUN=$HOME/.cache
  RUN+=/quota-sidebar
fi
STATE=${QUOTA_SIDEBAR_STATE:-$HOME/.local/state/quota-sidebar}
start_collector() {   # 已经有一份在跑时它自己会退出。报错接着往后写,只留最近一段
  local self; self=$(readlink -f "$0")
  mkdir -p "$RUN" || return
  [ "$(stat -c %s "$RUN/error.log" 2>/dev/null || echo 0)" -gt 65536 ] && tail -c 16384 "$RUN/error.log" > "$RUN/error.log.tmp" && mv "$RUN/error.log.tmp" "$RUN/error.log"
  setsid -f /usr/bin/python3 "${self%/*}/quota-sidebar-collect.py" "$RUN" </dev/null >/dev/null 2>>"$RUN/error.log" 7>&- 8>&- 9>&-
}
# 状态栏每 2 秒调一次:只做幂等的设置,不排队;后台没在跑就拉起来(底部的圆点、时长和窗口名靠它,侧栏全关时也要有)
if [ "${1:-}" = line ]; then
  case ${2:-} in foot|clock) foot "$2" ;; esac
  server_tmux; line
  at=0; [ -r "$RUN/frame" ] && read -r at _ < "$RUN/frame"
  [[ $at =~ ^[0-9]+$ ]] && [ $((EPOCHSECONDS - at)) -le 20 ] || start_collector
  exit 0
fi
SELF=$(readlink -f "$0")

# 把三段拼成 V。放不下时先精简、内容尽量都在,从最不要紧的压起(对话 < 额度 < 服务器),压到放得下为止:
#   1 对话只剩编号  2 额度去掉标尺  3 额度去掉重置时间、百分比排成一行  4 服务器去掉网络
# 都压完还不够才整块去掉:对话 → 从最后一个账号起去额度,服务器留到最后。各账号一起换,不会有的精简有的不精简。
# 用 show_pane 的 L(整个文件,已去掉标题行)rows nm ns na nc sizes;顺便记下要闪的格子(blink,每个是 行;列:亮时:暗时)
fit() {
  local n=${#sizes[@]} i a b h lv k=0 m s=$na small=0 need at line x t=0
  ask_row=
  [ "$na" = 0 ] && [ -n "$mark" ] && t=1   # 没有对话可列,但标题旁有数:单留一行标题
  local -a sum=(0 0 0)
  for x in "${sizes[@]}"; do IFS=/ read -r a b h <<< "$x"; sum=($((sum[0] + a)) $((sum[1] + b)) $((sum[2] + h))); done
  for lv in 0 1 2 3 4; do
    [ "$lv" -ge 1 ] && [ "$nc" -lt "$na" ] && { small=1; s=$nc; }
    k=$((lv < 2 ? 0 : lv > 2 ? 2 : 1)); m=$((lv < 4 ? nm : ns))
    need=$((m + (n > 0 ? 1 + sum[k] : 0) + (s > 0 ? 1 + s : t)))
    [ "$need" -le "$rows" ] && break
  done
  [ "$need" -gt "$rows" ] && [ "$s" -gt 0 ] && { t=${mark:+1}; t=${t:-0}; need=$((need - s - 1 + t)); s=0; }
  [ "$need" -gt "$rows" ] && [ "$s" = 0 ] && [ "$t" = 1 ] && { need=$((need - 1)); t=0; }
  while [ "$need" -gt "$rows" ] && [ "$n" -gt 0 ]; do n=$((n - 1)); need=$((need - ${sizes[n]##*/} - (n == 0 ? 1 : 0))); done
  V=("${L[@]:2:m < rows ? m : rows}"); at=$((2 + nm)); blink=()
  [ "$n" -gt 0 ] && V+=("${L[1]}额度")
  for ((i = 0; i < ${#sizes[@]}; i++)); do
    IFS=/ read -r a b h <<< "${sizes[i]}"
    if [ "$i" -lt "$n" ]; then
      case $k in 0) V+=("${L[@]:at:a}") ;; 1) V+=("${L[@]:at:b}") ;; *) V+=("${L[at]}" "${L[@]:at+a:h-1}") ;; esac
    fi
    at=$((at + a + h - 1))
  done
  [ "$s" -gt 0 ] || [ "$t" = 1 ] || return 0
  ask_row=$((${#V[@]} + 1))   # 标题在分屏里第几行(上边框是第 0 行),点它开浮窗
  V+=("${L[1]}会话")
  [ "$s" -gt 0 ] || return 0
  for line in "${L[@]:at + small * na:s}"; do
    x=${line%% *}; [ "$x" = - ] && x=
    while [ -n "$x" ]; do blink+=("$((${#V[@]} + 2));${x%%,*}"); [[ $x == *,* ]] && x=${x#*,} || x=; done
    V+=("${line#* }")
  done
}

# 在干活的每 2 秒在实心和空心之间换;只重写那几格
flash() {
  local x out=""
  [ ${#blink[@]} -gt 0 ] || return 0
  lit=$((1 - lit))
  for x in "${blink[@]}"; do
    out+=$'\033['"${x%%:*}H"; x=${x#*:}
    [ "$lit" = 1 ] && out+=${x%:*} || out+=${x#*:}
  done
  printf '%s\033[0m' "$out"
}

show_pane() {
  mkdir -p "$RUN" || exit 1
  exec 8>>"$RUN/readers"; flock -s 8           # 表示有人在看;进程没了锁自动放开
  exec 7<> <(:)                                # 永远读不到东西的管道:read -t 当 sleep 用,不起进程
  server_tmux; local tm=$T mark="" ask_row="" told=""   # 下面的 T 另作颜色用
  trap 'printf "\033[?25h\033[?7h"' EXIT
  trap 'last=; resized=1' WINCH
  stty -echo 2>/dev/null
  printf '\033[?25l\033[?7l\033[2J'
  local last="" resized=1 rows=24 started=0 i body out head sum shown="" at nh nm ns na nc spec lit=1
  local own="" title T=$'\033[38;2;127;132;156m' full=24 B=$'\033[38;2;88;91;112m' N=$'\033[0m' flat="──────────────"
  local -a L V sizes blink
  while :; do
    head=; [ -r "$RUN/frame" ] && read -r head < "$RUN/frame"
    read -r at sum _ <<< "$head"
    if [[ $head =~ ^[0-9]+(\ [0-9]+){6}(\ [0-9]+/[0-9]+/[0-9]+)*$ ]] && [ $((EPOCHSECONDS - at)) -le 20 ]; then
      # 内容没变、窗口没变:只看了第一行就继续等,最多换一下在闪的点
      if [ "$resized" = 0 ] && [ "$sum" = "$shown" ]; then
        if [ -e "$RUN/idle" ]; then read -r -t 8 -u 7; else flash; read -r -t 2 -u 7; fi   # idle:没人连着 tmux,放慢
        continue
      fi
    else head=; fi
    [ "$resized" = 1 ] && { resized=0; read -r rows _ < <(stty size 2>/dev/null); [[ ${rows:-} =~ ^[1-9][0-9]*$ ]] || rows=24; full=$rows; rows=$((full > 1 ? full - 1 : 1)); }
    if [ -z "$head" ]; then
      if [ $((EPOCHSECONDS - started)) -ge 2 ]; then
        started=$EPOCHSECONDS
        start_collector
      fi
      at=0; shown=; blink=(); V=("启动中        ")
    else
      mapfile -t L < "$RUN/frame"
      read -r at shown nh nm ns na nc spec <<< "${L[0]}"
      # 开头那几行里只留自己的(会话名),嵌进上边框
      own=
      for ((i = 2; i < 2 + nh; i++)); do
        case ${L[i]%% *} in "${TMUX_PANE:-}") own=${L[i]#* } ;; esac
      done
      L=("${L[@]:0:2}" "${L[@]:2+nh}")
      mark=; [ -r "$RUN/asks-title" ] && read -r mark < "$RUN/asks-title"
      read -ra sizes <<< "$spec"; fit
    fi
    [ -n "$head" ] || ask_row=
    if [ "$ask_row" != "$told" ] && [ -n "${TMUX_PANE:-}" ]; then   # 只在挪了位置时告诉 tmux
      told=$ask_row
      if [ -n "$ask_row" ]; then $tm set -p -t "$TMUX_PANE" @quota_sidebar_ask_row "$ask_row" 2>/dev/null
      else $tm set -pu -t "$TMUX_PANE" @quota_sidebar_ask_row 2>/dev/null; fi
    fi
    body=$own${V[*]}${blink[*]}$mark
    if [ "$body" != "$last" ]; then
      last=$body; lit=1; out=$'\033[?2026h'
      # 左右边框一直画到最底,下边框由底部那行画(foot);内容从最上面往下排:对话多一个少一个,上面和边框都不跟着动
      out+=$'\033[1;1H'"$B╭${own:-$flat}$B╮$N"
      for ((i = 0; i < rows; i++)); do
        out+=$'\033['"$((i + 2));1H"
        if [ "$i" -ge ${#V[@]} ]; then out+="$B│              │$N"
        elif [ -n "${L[1]:-}" ] && [[ ${V[i]} == "${L[1]}"* ]]; then   # 分隔线后面跟着这一段的标题(两个汉字),居中嵌进线里
          title=${V[i]#"${L[1]}"}
          if [ "$title" = 会话 ] && [ -n "$mark" ]; then out+="$B├──── $T$title $mark$B ──┤$N"
          else out+="$B├──── $T$title$B ────┤$N"; fi
        else out+="$B│$N${V[i]}$B│$N"; fi
      done
      printf '%s\033[?2026l' "$out"
    fi
    if [ "$at" = 0 ]; then read -r -t 0.5 -u 7; else read -r -t 2 -u 7; fi
  done
}

[ "${1:-}" = pane ] && show_pane

# 浮窗开着时这条命令一直不返回,不能走下面那把排队的锁
if [ "${1:-}" = popup ]; then
  server_tmux
  exec $T display-popup -c "${2:-}" -E -w 80% -h 60% -T ' 待定 ' -- /usr/bin/python3 "${SELF%/*}/quota-sidebar-popup.py" "${2:-}"
fi

status_json() {
  local f=$RUN/status.json
  # 侧栏开着就用后台刚写的,没开就现算一次
  [ -r "$f" ] && [ $((EPOCHSECONDS - $(stat -c %Y "$f"))) -le 10 ] && { cat "$f"; return; }
  # 不在 tmux 里调用时用默认服务端
  [ -n "${TMUX:-}" ] || TMUX=$(tmux display -p '#{socket_path},#{pid},0' 2>/dev/null)
  export TMUX
  /usr/bin/python3 "${SELF%/*}/quota-sidebar-collect.py" --json "$RUN"
}
usage() {
  cat <<'U'
查询(只读):
  quota-sidebar quota [账号]   各账号还剩多少额度;账号:claude codex codex2 agy
  quota-sidebar talks          在等人的对话;talks all 全部;talks 7 只看 7 号,带标题和目录
  quota-sidebar host           机器和网络
  quota-sidebar asks           要产品负责人定的事(待定单、正在弹窗问和等批准的会话)
  quota-sidebar status         以上全部,JSON,很长,给脚本用
侧栏自己用的(会改画面):pane、toggle、all、width、line、go、popup、sync、gone
U
}
JQ='def t: if . == null then "?" elif . < 60 then "\(.)s" elif . < 3600 then "\(./60|floor)m" elif . < 86400 then "\(./3600|floor)h\(.%3600/60|floor)m" else "\(./86400|floor)d\(.%86400/3600|floor)h" end;
  def p: if . == null then "?" else "\(.)%" end;'
case ${1:-} in
  -h|--help|help) usage; exit 0 ;;
  status) status_json; exit ;;
  quota|talks|host|asks) j=$(status_json) && [ -n "$j" ] || { echo "读不到状态" >&2; exit 1; } ;;
esac
case ${1:-} in
  asks)
    [ "$(jq 'has("asks")' <<< "$j")" = true ] || { echo "后台还是旧版,没有待定单这一项,不知道有几件" >&2; exit 1; }
    jq -r "$JQ"' (.asks[] | "\(if .id == "" then "-" else .id end) \(if .kind == "ask" then "\(.class) \(.source)" else .kind end) \(.waiting_seconds|t) \(if .window then "窗口\(.window)" else "没开着" end) \(.label) | \(.question)"
        + (if .suggest != "" then " | 建议 \(.suggest)" else "" end) + (if .if_silent != "" then " | 不答 \(.if_silent)" else "" end)
        + (if .due_at_text then " | 到点 \(.due_at_text)" else "" end) + (if .url then " | \(.url)" else "" end)),
      "共\(.asks|length)件"' <<< "$j"
    error=$(jq -r '.asks_error // empty' <<< "$j")
    [ -z "$error" ] || { echo "$error,上面可能不全" >&2; exit 1; }
    exit 0 ;;
  quota)
    jq -er --arg id "${2:-}" "$JQ"' [.accounts[] | select($id == "" or .id == $id)] | if length == 0 then empty else .[] end
      | "\(.id)\(if .updated_at == null then ": 没有数据" else (if .stale then "(旧数据,\(.age_seconds|t)前)" else "" end) + ": " + ([.limits[]
        | if .reset_passed then "\(.id) 过了重置时刻,用量未知" elif .not_started then "\(.id) 剩\(.remaining_percent|p) 没开始计时" else "\(.id) 剩\(.remaining_percent|p)" + (if .resets_in_seconds then " \(.resets_in_seconds|t)后重置" + (if .resets_at_text then "(\(.resets_at_text))" else "" end) else "" end) end] | join("; ")) end)"' <<< "$j" ||
      { echo "没有这个账号:${2:-}" >&2; exit 1; }
    exit 0 ;;
  talks)
    [ "$(jq '.windows != null' <<< "$j")" = true ] || { echo "问不到 tmux,不知道有没有人在等" >&2; exit 1; }
    jq -er --arg w "${2:-}" "$JQ"' .claude_sessions as $n | .windows as $all
      | ($all | map(select(if $w == "" then .needs_you elif $w == "all" then true else .label == $w end))) as $some
      | if ($some | length) == 0 and $w != "" and $w != "all" then empty else
        ($some[] | "\(.label) \(if .state == "your_turn" and (.asked|not) then "new" else .state end)\(if .state == "your_turn" and .asked and .seen == false then " 没看过" else "" end) \(.seconds|t) \(.pane_id)\(if .agent == "claude" then "" else " \(.agent)" end)\(if .subagents > 0 then " 子代理\(.subagents)" else "" end)\(if (.background_commands // 0) > 0 then " 后台命令\(.background_commands)" else "" end) \(.window_name)"
          + (if $w != "" and $w != "all" then "\n标题: \(.title)\n目录: \(.cwd)\n会话: \(.session_id // "?")" else "" end)),
        (if $w == "" then "共\($all|length)个: 等人\($all|map(select(.needs_you))|length) 在干活\($all|map(select(.state == "working"))|length) 后台\($all|map(select(.state == "background"))|length)" else empty end),
        (if $n.parsed < $n.files then "注意: 有\($n.files - $n.parsed)个对话没读懂,没列出来" else empty end) end' <<< "$j"
    case $? in 0) exit 0 ;; *) [ "${2:-all}" = all ] && exit 0; echo "没有这个对话:$2" >&2; exit 1 ;; esac ;;
  host)
    jq -r "$JQ"' "处理器\(.host.cpu_percent|p) 内存\(.host.memory_percent|p) 等硬盘\(.host.io_wait_percent|p) 硬盘已用\(.host.disk_percent|p)\(if .host.disk2_percent == null then "" else " 第二块硬盘忙\(.host.disk2_busy_percent|p) 已用\(.host.disk2_percent|p)" end) \(.host.temperature_c // "?")°C",
      (.network | sort_by(.name) | if length == 0 then "网络: 侧栏没开,没测" else "网络: " + (map("\(.name) \(if .ok then "\(.ms)ms" else "断" end)" + (if .success_percent < 100 then "(通\(.success_percent)%)" else "" end) + (if .via == "tailscale_relay" then "(中转)" else "" end)) | join("; ")) end)' <<< "$j"
    exit ;;
esac

# ---- 以下都要跟 tmux 说话 ----
server_tmux
mkdir -p "$STATE" "$RUN" || exit 1
exec 9>"$RUN/tmux-${spid:-0}.lock"; flock -w 10 9 || exit 1   # 几个 hook 同时来时排队,免得一个窗口开出两条

# 断电恢复正在重建窗口(tmuxline-restore 放的标记,2 分钟内有效):先不动,它最后会统一补
case ${1:-} in sync|gone|width) [ -n "$(find "$STATE/pause" -mmin -2 2>/dev/null)" ] && exit 0 ;; esac

all_on() { local v=0; [ -r "$STATE/all" ] && read -r v < "$STATE/all"; [ "$v" = 1 ]; }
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
  width)
    look "$2" && [ "$count" -gt 0 ] && [ "$($T display -p -t "$2" '#{window_zoomed_flag}')" = 0 ] || { line; exit 0; }
    if [ -n "$bar" ]; then [ "$count" -gt 1 ] && [ "$barw" != "$W" ] && $T resize-pane -t "$bar" -x "$W"
    # 放大时开的,缩回来补上;有「开着」标记却没有侧栏 = 刚被手动关掉,留给 gone 记住
    elif [ "$($T show -wqv -t "$2" @quota_sidebar_open)" != 1 ]; then sync_one "$2"; fi ;;
  go)
    to=$(sed -n "s/^${2//[^a-m]/} //p" "$RUN/jump" 2>/dev/null | head -n1)
    { [ -n "$to" ] && $T switch-client -c "${3:-}" -t "$to" 2>/dev/null; } || $T display-message "没有 M$2 这个窗口" ;;
  gone)
    # 关分屏的 hook 说不清关的是哪个窗口的(分屏已经没了),不带窗口就全看一遍
    for w in ${2:-$($T list-windows -a -F '#{window_id}' | sort -u)}; do
      look "$w" || continue
      if [ -n "$bar" ]; then sync_one "$w"
      elif [ "$($T show -wqv -t "$w" @quota_sidebar_open)" = 1 ]; then
        $T set -w -t "$w" @quota_sidebar off; clear_style "$w"
      fi
    done ;;
  *) usage >&2; exit 2 ;;
esac
line
exit 0
