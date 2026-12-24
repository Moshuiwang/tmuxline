#!/bin/bash
# 「状态持续多久」计时器(2026-09-11)。由 ~/.tmux.conf 的 status-right 以 #() 每 2 秒调用一次,自身不输出任何东西;
# 把每个分屏的 @claude_since / @codex_since / @agy_since(状态切换时刻,由钩子在状态真正变化时写入)换算成文字,
# 写到 @claude_age / @codex_age / @agy_age,窗口标签在状态点后面显示:
#   青色(●/◆/▲) = 这一阵跑了多久   黄色(●/◆/▲) = 等你等了多久(回合完成/等授权)
# 规则:分钟粒度(4m / 2h),不足 1 分钟显示占位 0m(宽度不变,标签不跳);黄点(等你)超过 WAIT_WARN 秒数字变黄(文字自带样式,
# 覆盖标签格式里的默认灰色)。只在文字变化时写回(每个分屏每分钟最多一次),一次 tmux 调用批量写。
# 兼容:改造前已开着的会话没有切换时刻,首次看到时以当时为起点补一个;状态已清而残留的时刻/文字一并清掉。
# 另外每次翻一下全局开关 @blink(按 2 秒时槽取 0/1),窗口标签让干活中的青点/青菱形/青三角在实心与空心之间交替——
# 「闪 = 正在工作,不闪 = 没在工作」;节奏就是状态栏刷新间隔(2 秒),不额外起进程。
# 只在有青标要闪、且值真的要翻时才写 @blink:tmux 每次 set-option 都会整屏重画一遍客户端,没事别写。
# 2026-09-13 起顺带清理残留标记:分屏里已经没有 claude / codex / agy 进程(被 kill、崩溃、无头 `-p` 跑完)却还挂着状态,
# 就把它清掉——这些情况退出钩子不会触发。每轮 ps 一次(约 10ms),只对挂着状态的分屏查其进程树。
# 先 list-panes 再 ps:状态是活着的进程写的,后拍的 ps 快照一定能看到它,不会误清刚启动的会话。
# (2026-09-15 至 09-22 曾在这里算 tmux server 运行时长写 @uptime;09-22 起徽标下面改显示整机 CPU / 内存,见 tmux-sysload.sh,
#  这里只顺手清掉残留的 @uptime。)
# 2026-09-24 起顺带看子代理标记 @claude_subs(见 tmux-claude-hook.sh):Claude 进程没了就连同标记一起清;
# 有条目超过 SUB_STALE 秒没动静(子代理被强杀、SubagentStop 没触发)就调钩子脚本 sub-prune 清过期条目(加锁、重算标记)。
# 2026-12-24 起按 Claude 自己记的会话状态(~/.claude/sessions/<进程号>.json)校正钩子写的 @claude_state:钩子只在事件发生时报一次,
# 漏报或分不清就一直错着。busy 在干活 / stuck 在问你或等批准 / wait 说完了轮到你 / back 说完了、子代理或后台命令还在跑
# (后台命令挂满 SHELL_WAIT 秒算 wait,与 sidebar/quota-sidebar-collect.py 一致)。那份文件官方没写明格式,读不懂就照旧用钩子的。
# 测试钩子:TMUXLINE_CLAUDE_SESSIONS 换会话记录目录;TMUX_CLAUDE_TMUX 指定 tmux 命令(如 "tmux -L test"),TMUX_CLAUDE_NOW 固定「现在」。

WAIT_WARN=600
SHELL_WAIT=600
SESS=${TMUXLINE_CLAUDE_SESSIONS:-$HOME/.claude/sessions}
SUB_STALE=1800   # 与 tmux-claude-hook.sh 一致
C_WARN="#f9e2af"
T=${TMUX_CLAUDE_TMUX:-tmux}
# 兜底(2026-12-11):PATH 里的 tmux 可能与服务端版本不符(tz:PATH 落到 /usr/bin/tmux 3.4,服务端是 3.8,连不上且报错被吞,
# 时长永远 0m、青点不闪)。#() 与 run-shell 都会带上 TMUX=<socket>,<服务端 pid>,…,直接用服务端自己的可执行文件。
# 正常途径是 tmux.conf 开头修正全局 PATH;这里防的是没重载配置、或配置没生效的情况。回归测试:tests/test_tmux_path.sh。
if [ -z "$TMUX_CLAUDE_TMUX" ] && [ -n "$TMUX" ]; then
  spid=${TMUX#*,}; spid=${spid%%,*}
  sexe=$(readlink "/proc/$spid/exe" 2>/dev/null) && [ -x "$sexe" ] && T=$sexe
fi
if [ -n "$TMUX_CLAUDE_NOW" ]; then now=$TMUX_CLAUDE_NOW; else printf -v now '%(%s)T' -1; fi

cmds=()
plan() { # $1=分屏 $2=前缀(claude|codex|agy) $3=状态 $4=切换时刻 $5=现有文字
  local pane=$1 pfx=$2 st=$3 since=$4 cur=$5 age label
  if [ -z "$st" ]; then   # 状态已清:残留一并清掉
    [ -n "$since" ] && cmds+=(set-option -p -t "$pane" -u "@${pfx}_since" ';')
    [ -n "$cur" ]   && cmds+=(set-option -p -t "$pane" -u "@${pfx}_age" ';')
    return
  fi
  if [[ ! $since =~ ^[0-9]+$ ]]; then   # 改造前开着的会话:补起点
    cmds+=(set-option -p -t "$pane" "@${pfx}_since" "$now" ';')
    [ "$cur" = 0m ] || cmds+=(set-option -p -t "$pane" "@${pfx}_age" 0m ';')
    return
  fi
  age=$((now - since)); [ "$age" -lt 0 ] && age=0
  if   [ "$age" -lt 60 ];   then label="0m"
  elif [ "$age" -lt 3600 ]; then label="$((age / 60))m"
  else                           label="$((age / 3600))h"; fi
  [[ $st = wait || $st = stuck ]] && [ "$age" -ge "$WAIT_WARN" ] && label="#[fg=${C_WARN}]${label}"
  [ "$label" = "$cur" ] && return
  cmds+=(set-option -p -t "$pane" "@${pfx}_age" "$label" ';')
}

# 用 | 分隔(空字段要保留,不能用空白做分隔符);文字里只有 #[fg=…] 和数字,不会含 |
rows=()
while IFS= read -r line; do rows+=("$line"); done \
  < <($T list-panes -a -F '#{pane_id}|#{pane_pid}|#{@claude_state}|#{@claude_since}|#{@claude_age}|#{@codex_state}|#{@codex_since}|#{@codex_age}|#{@blink}|#{@uptime}|#{@claude_subs}|#{@agy_state}|#{@agy_since}|#{@agy_age}' 2>/dev/null)

# 残留清理:哪些分屏的进程树里真有 claude / codex / agy 在跑。
# comm 取自可执行文件名(claude / codex / agy 都是原生二进制),最长 15 字符,用前缀匹配。
declare -A live ppid_of
mapfile -t run_ps < <(ps -eo pid=,ppid=,etimes=,comm= 2>/dev/null)   # 全脚本只拍这一次
need_sweep=1   # tz 2026-09-17：嵌套 codex（Claude 派的 codex exec）检测需要进程树，每轮都扫
if [ "$need_sweep" = 1 ]; then
  agents=()
  while read -r pid pp _ comm; do
    ppid_of[$pid]=$pp
    case $comm in claude*) agents+=("$pid claude") ;; codex*) agents+=("$pid codex") ;; agy*) agents+=("$pid agy") ;; esac
  done < <(printf '%s\n' "${run_ps[@]}")
  for a in "${agents[@]}"; do
    pid=${a%% *}; kind=${a##* }
    while [ -n "$pid" ] && [ "$pid" != 1 ] && [ "$pid" != 0 ]; do   # 沿父链往上,途经的每个 pid 都记为「有 kind 在跑」
      live["$pid/$kind"]=1; pid=${ppid_of[$pid]}
    done
  done
fi

# tz 追加(2026-09-17):没跑 claude / codex / agy 的分屏,若 shell 下有子进程在跑(如独占 full 门禁),
# 把最老那个子进程的运行时长写进 @run_age(分钟粒度),标签第 2 行显示 ▶ 时长;没有子进程则清掉。
# 2026-09-18 修正:「没跑 claude / codex / agy」按进程树判断,不只看状态——否则 hooks 还没写状态的分屏(刚启动、resume 后
# 没提交、hooks 未批准)会把 agent 进程自己的存活时间当「▶ 运行时长」显示出来,误导。
# 2026-12-13 cote:常驻监控程序(btop、htop 等)一直在跑,计时没有意义还撑宽标签,不算子进程;名单可用 TMUXLINE_RUN_IGNORE 覆盖。
RUN_IGNORE=" ${TMUXLINE_RUN_IGNORE:-btop htop top top-procs watch glances} "
# 2026-12-14:监控程序直接作为分屏进程时(如 respawn-pane top-procs),它每秒起的 top / awk 等短命子进程也不算,否则标签偶尔闪出 ▶。
declare -A run_child_et run_ign
for l in "${run_ps[@]}"; do read -r pid _ _ comm <<< "$l"; [[ $RUN_IGNORE == *" $comm "* ]] && run_ign[$pid]=1; done
for l in "${run_ps[@]}"; do
  read -r pid pp et comm <<< "$l"
  [[ $RUN_IGNORE == *" $comm "* ]] && continue
  [ -n "${run_ign[$pp]}" ] && continue
  cur=${run_child_et[$pp]:-0}; [ "$et" -gt "$cur" ] 2>/dev/null && run_child_et[$pp]=$et
done
fmt_run() { local s=$1; if [ "$s" -ge 3600 ]; then printf '%dh%02dm' $((s/3600)) $((s%3600/60)); elif [ "$s" -ge 60 ]; then printf '%dm' $((s/60)); else printf '<1m'; fi; }

# Claude 自己的记录:分屏 → 状态 / 从何时起 / 哪个进程 / 提问过没有。每份一行(文件末尾没有换行,awk 1 补上),坏的跳过
declare -A rec_st rec_at rec_pid rec_asked
while IFS='|' read -r pid pane st at asked; do
  [[ $pid =~ ^[0-9]+$ && $pane =~ ^%[0-9]+$ && $at =~ ^[0-9]{1,11}$ ]] || continue
  rec_st[$pane/$pid]=$st; rec_at[$pane/$pid]=$at; rec_asked[$pane/$pid]=$asked; rec_pid[$pane]+=" $pid"
done < <(awk 1 "$SESS"/*.json 2>/dev/null | jq -rR 'try (fromjson | select(.kind == "interactive")
  | [.pid, (.tmux | capture(":@[0-9]+[.](?<p>%[0-9]+)$").p), .status, (.statusUpdatedAt / 1000 | floor), (if .promptedAt then 1 else 0 end)]
  | map(tostring) | join("|")) catch empty' 2>/dev/null)
recorded() { # $1=分屏 $2=分屏进程 $3=钩子写的状态 $4=子代理列表 → 设 new_st new_at;没有可信的记录返回 1
  local pid p
  for pid in ${rec_pid[$1]:-}; do
    p=$pid   # 进程确实在这个分屏里才算(别的 tmux 服务端也有同号的分屏)
    while [ -n "$p" ] && [ "$p" != "$2" ] && [ "$p" -gt 1 ]; do p=${ppid_of[$p]:-}; done
    [ -n "$p" ] && [ "$p" = "$2" ] || continue
    new_at=${rec_at[$1/$pid]}
    [ -z "$3" ] && [ "${rec_asked[$1/$pid]}" = 0 ] && return 1   # 刚打开、还没提问过:不画点
    case ${rec_st[$1/$pid]} in
      busy) new_st=busy ;;
      waiting) new_st=stuck ;;
      idle) if [ -n "$4" ]; then new_st=back; else new_st=wait; fi ;;
      shell) if [ -n "$4" ] || [ $((now - new_at)) -lt "$SHELL_WAIT" ]; then new_st=back; else new_st=wait; fi ;;
      *) return 1 ;;
    esac
    return 0
  done
  return 1
}

any_busy=0; blink_cur=""; up_cur=""
for line in "${rows[@]}"; do
  IFS='|' read -r pane ppid cst csince cage kst ksince kage blink_cur up_cur csubs ast asince aage <<< "$line"
  if [ -n "$cst$csubs" ] && [ "$need_sweep" = 1 ] && [ -z "${live[$ppid/claude]}" ]; then
    cmds+=(set-option -p -t "$pane" -u @claude_state ';' set-option -p -t "$pane" -u @claude_subs ';' set-option -p -t "$pane" -u @claude_sub_mark ';')
    cst=""; csubs=""
  fi
  for e in $csubs; do   # 有过期条目才调钩子清(少见);正常情况不起进程
    ts=${e##*:}
    if ! [[ $ts =~ ^[0-9]+$ ]] || [ $((now - ts)) -ge "$SUB_STALE" ]; then
      TMUX_CLAUDE_TMUX="$T" TMUX_CLAUDE_NOW="$now" bash "$(dirname "$0")/tmux-claude-hook.sh" sub-prune "$pane" </dev/null >/dev/null 2>&1
      break
    fi
  done
  if recorded "$pane" "$ppid" "$cst" "$csubs"; then
    [ "$cst" = "$new_st" ] || cmds+=(set-option -p -t "$pane" @claude_state "$new_st" ';')
    [ "$csince" = "$new_at" ] || cmds+=(set-option -p -t "$pane" @claude_since "$new_at" ';')
    cst=$new_st; csince=$new_at
  fi
  if [ -n "$kst" ] && [ "$need_sweep" = 1 ] && [ -z "${live[$ppid/codex]}" ]; then
    cmds+=(set-option -p -t "$pane" -u @codex_state ';' set-option -p -t "$pane" -u @codex_pending ';' set-option -p -t "$pane" -u @codex_busy ';'); kst=""
  fi
  if [ -n "$ast" ] && [ "$need_sweep" = 1 ] && [ -z "${live[$ppid/agy]}" ]; then
    cmds+=(set-option -p -t "$pane" -u @agy_state ';'); ast=""
  fi
  plan "$pane" claude "$cst" "$csince" "$cage"
  plan "$pane" codex  "$kst" "$ksince" "$kage"
  plan "$pane" agy    "$ast" "$asince" "$aage"
  # tz 2026-09-17：分屏进程树里同时有 claude 与 codex（= Claude 派出的 codex exec 子进程）→ @codex_sub=1，标签画灰色小菱形；否则清掉
  if [ -n "${live[$ppid/claude]}" ] && [ -n "${live[$ppid/codex]}" ] && [ -z "$kst" ]; then
    cmds+=(set-option -p -t "$pane" @codex_sub 1 ';')
  else
    cmds+=(set-option -p -t "$pane" -u @codex_sub ';')
  fi
  if [ -z "$cst$kst$ast" ] && [ -z "${live[$ppid/claude]:-}${live[$ppid/codex]:-}${live[$ppid/agy]:-}" ] && [ -n "${run_child_et[$ppid]:-}" ]; then
    cmds+=(set-option -p -t "$pane" @run_age "$(fmt_run "${run_child_et[$ppid]}")" ';')
  else
    cmds+=(set-option -p -t "$pane" -u @run_age ';')
  fi
  { [ "$cst" = busy ] || [ "$kst" = busy ] || [ "$ast" = busy ]; } && any_busy=1
done

[ -n "$up_cur" ] && cmds+=(set-option -gu @uptime ';')   # 09-22 起不再显示运行时长,清残留

blink=$(( now / 2 % 2 ))
[ "$any_busy" = 1 ] && [ "$blink_cur" != "$blink" ] && { if [ "$blink" = 1 ]; then d="●"; m="◆"; tr="▲"; else d="○"; m="◇"; tr="△"; fi; cmds+=(set-option -g @blink "$blink" ';' set-option -g @busy_dot "$d" ';' set-option -g @busy_dia "$m" ';' set-option -g @busy_tri "$tr" ';'); }   # tz：tmux 3.4 分支内嵌套 #{?} 解析失败，闪烁字符改由脚本算好
[ ${#cmds[@]} -gt 0 ] || exit 0
unset 'cmds[-1]'   # 去掉末尾多余的 ';'
$T "${cmds[@]}" >/dev/null 2>&1
exit 0
