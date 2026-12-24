#!/bin/bash
# tmux status-right 里的 Claude / Codex / AGY (Antigravity CLI) 账号用量段。
#
# 数据源(按优先级):
#   1. ~/.claude/tmux-claude-usage-api.dat —— tmux-claude-usage-poll.sh 从官方用量接口拉的,
#      一行十一列:时刻 5h% 5h重置 7d% 7d重置 Fable% Fable重置 7d燃速 7d上周 Fable燃速 Fable上周
#      (缺失写 "-",时刻为 epoch 秒;后四列由轮询器按 tmux-claude-usage-rate.sh 算,老文件没有这四列也能读)。
#      超过 API_STALE 秒没更新(接口失败/凭据过期)则退回 2;
#   2. ~/.claude/tmux-claude-usage.dat —— statusline-command.sh 顺手写的旧文件(无 Fable),
#      超过 OLD_STALE 秒没更新则整段隐藏。
# 轮询由本脚本触发:上次尝试距今超过 POLL_EVERY 秒就后台拉起一次轮询器,Claude 仍只随状态栏刷新。可选的 --idle 定时任务只补采 Codex 和 AGY。
#   Codex 同理(2026-09-14 起):~/.local/state/tmux-codex-quota/tmux-codex-usage.dat 由
#   ~/.codex/tmux-codex-quota-refresh.py 写,也是本脚本每 POLL_EVERY 秒后台拉起一次,不再依赖 Codex 钩子。
#   AGY 同理(2026-11-11 起):~/.local/state/tmux-agy-quota/tmux-agy-usage.dat 由
#   ~/.gemini/tmux-agy-quota-refresh.py 写(调 `agy -p /usage --output-format json`),同样每 POLL_EVERY 秒后台拉起一次。
#   三边查的都是账号限额接口,不启动模型运行、不消耗 token。
#
# 展示规则:
#   7d / Fable / AGY(3p / Ar / Gm):`7d 21% → 110%`,箭头后是「到重置时会用到多少」的预测,取下面两个估计中较高的那个(2026-09-17 起):
#     a. 本周平均节奏:已用% ÷ 窗口已过比例;窗口已过不足 EARLY_SECS(1 天,2026-12-12 起;原为 5%)时改用上周终值当节奏
#        (已用 + 上周终值 × 剩余比例),连上周数据也没有才不算;
#     b. 最近燃速外推:已用 + 燃速 × 剩余时间(燃速由轮询器算好写在数据文件里,跨周重置也连续)。
#     预测 > WEEK_PRED_SHOW% 才显示箭头和预测,否则只显示已用%(2026-12-12 起)。
#     取较高者的用意:停一天不会塌成「没风险」(回落到周平均),猛干一天当天就能报出来。上限 999。
#     重置时刻一直显示(2026-12-12 试过按需显示,使用者习惯随时看到,当天改回),显示为 `周四 07:00`;
#     时区、阈值、每行放谁等可在 ~/.claude/tmuxline.conf 改(不入库,样例见仓库 claude/tmuxline.conf.example),没有这个文件用下面的默认值;
#     相邻周桶重置相差 ≤ SAME_RESET 秒视为同一窗口,只显示一次;不显示距重置倒计时。
#     AGY 的 `3p`(Claude&GPT)与 `Ar`(Argon)常显;`Gm`(普通 Gemini Flash/Pro)在已用 ≥ AGY_GM_SHOW%(默认 5%)或前两者缺失时才显。
#   5h 平时隐藏:按最近 RATE_WIN 秒的燃速外推到重置时刻,预测 ≥ H5_SHOW_PRED 或已用 ≥ H5_SHOW_USED 才出现;
#     出现后预测回落到 H5_KEEP_PRED 以下且 H5_KEEP_SECS 秒内未再触发才隐藏(防闪:一出现整行会左移)。
#     Claude 5h 只显示 `5h 已用%`:2026-12-04 起去掉 `→ 预测%`,2026-12-10 起去掉距重置时长(本机基本碰不到 5h 重置)。
#     Codex 的 5h 显隐与 Claude 相同(2026-12-12 起),但窗口开始 30 分钟内不按预测触发(已用 ≥ 80% 仍触发);已用 > CODEX_RESET_USED% 且预测 ≥ 100% 时才带距重置时长;
#     AGY 的 5h 已用 > AGY_H5_RESET_USED% 时才带距重置时长(2026-12-12 起)。
#     Fable 同样不显示 `→ 预测%`(2026-12-04 起),只剩 7d 带预测。
#   数据超过 STALE_DIM 秒没更新:整段数字变灰,提示是旧数据(2026-12-12 起)。
#   配色:Claude(深橙底)、Codex(深蓝底)、AGY(深紫底)各自使用低饱和度深色背景,文字使用高对比浅色;
#     用量/预测阈值仍保留深色层次,数字逻辑不变。
#
#   按需显示(2026-12-10 起):第 2 参数给客户端 tty 时,查这个客户端的屏宽、左侧徽标宽、全部窗口标签宽,
#     算出标签右边还剩多少格;放不下就先去掉重置时刻 / 距重置时长,还放不下整段不显示。
#     这样右侧额度永远不挤占窗口标签,两行窗口标签各自都不截断,上下对齐(见 tmux-status-extra.conf)。
#     测试钩子 TMUX_CLAUDE_AVAIL 直接给可用格数。
#   紧凑排版(2026-12-10 起):`5h25% 7d21→87% F15% 周六18:00`——标签与数字之间、星期与时刻之间不留空格,
#     有预测时已用值省掉 %(`7d21→87%`),各项之间只留一个空格,Fable 缩写为 `F`。Codex / AGY 同样排版。
#   宽松排版(2026-12-10 晚起为默认):`7d 21% → 87%  F 15%  周六 18:00`(紧凑化之前的样子,但 Fable 始终写 F)。
#     空间够就用宽松;放不下才依次退到:宽松但项间一格 → 紧凑 → 紧凑且去掉重置时刻 → 整段不显示。
#     算不出空间时也用宽松。
#
# 参数:`poll` 只触发查询、不输出;`codex` 只输出 Codex 段,`claude` 只输出 Claude 段,`agy` 只输出 AGY 段,
#   `top` 输出第 1 行右侧(Codex 两个账号),`bottom` 输出第 2 行右侧(AGY + Claude),不带参数全部输出(Codex → AGY → Claude)。
#   第二个 Codex 账号(2026-12-22 起):登录目录 ~/.codex-2(命令 codex2),存在 auth.json 才轮询,数据写 ~/.local/state/tmux-codex-quota-2/。
#     两个账号并排、不加编号:左 = codex,右 = codex2;只有一个账号的机器显示不变。
# 测试钩子:TMUX_CLAUDE_DIR / TMUX_CODEX_STATE_DIR(第二个账号用同名加 -2 的目录)/ TMUX_AGY_STATE_DIR 改数据目录、TMUX_CLAUDE_NOW 固定「现在」(设了就不触发轮询)。

export LC_ALL=C.UTF-8     # 按字符(而非字节)数宽度,见 vis_w
ONLY=$1                   # codex | claude | agy | top | bottom | 空=全部
CLIENT=$2                 # 可选:tmux 客户端 tty,给了就按窗口标签剩下的空间逐级精简(见 fit_avail)

DIR=${TMUX_CLAUDE_DIR:-$HOME/.claude}
CONF="$DIR/tmuxline.conf"
API="$DIR/tmux-claude-usage-api.dat"
OLD="$DIR/tmux-claude-usage.dat"
HIST="$DIR/tmux-claude-usage-5h.hist"
STATE="$DIR/tmux-claude-usage-5h.state"
LAST="$DIR/tmux-claude-usage-api.last"
POLL="$DIR/tmux-claude-usage-poll.sh"

CODEX_DIR=${TMUX_CODEX_STATE_DIR:-$HOME/.local/state/tmux-codex-quota}
CODEX2_HOME="$HOME/.codex-2"
CODEX2_DIR="${CODEX_DIR}-2"
CODEX_REFRESH="$HOME/.codex/tmux-codex-quota-refresh.py"

AGY_DIR=${TMUX_AGY_STATE_DIR:-$HOME/.local/state/tmux-agy-quota}
AGY_CACHE="$AGY_DIR/tmux-agy-usage.dat"
AGY_HIST="$AGY_DIR/tmux-agy-usage-5h.hist"
AGY_STATE="$AGY_DIR/tmux-agy-usage-5h.state"
AGY_REFRESH="$HOME/.gemini/tmux-agy-quota-refresh.py"

POLL_EVERY=300     # 轮询间隔(秒)
API_STALE=900      # 接口数据超过多久视为过期
OLD_STALE=86400    # 旧文件超过多久整段隐藏
WEEK=604800
EARLY_SECS=86400   # 周窗口过满 1 天才按本周平均节奏预测,之前用上周终值顶替(周初拿几小时用量推整周会严重偏高)
SAME_RESET=300     # 周桶重置相差 ≤5 分钟算同一窗口
RATE_WIN=1800      # 5h 燃速取最近 30 分钟
RATE_MIN_SPAN=600  # 至少跨 10 分钟的两个采样才算速度
H5_SHOW_PRED=90; H5_SHOW_USED=80; H5_KEEP_PRED=80; H5_KEEP_SECS=900
WEEK_PRED_SHOW=100 # 7d 预测 > 100%(到重置前会不够用)才显示 `→ 预测%`
AGY_H5_RESET_USED=50 # AGY 5h 已用 > 50% 才带距重置时长
STALE_DIM=1800     # 数据超过 30 分钟没更新:照常显示但整段变灰
CODEX_H5_QUIET=1800 # Codex 5h 窗口开始 30 分钟内不按预测触发(开头一次跳变会被外推成几百%)
CODEX_RESET_USED=50 # Codex 5h 已用 > 50% 且预测 ≥ 100% 才带距重置时长
AGY_GM_SHOW=5      # AGY 普通 Gemini 周桶已用 ≥ 5% 才常显(省横向空间)
AGY_RESET_SHOW=0   # AGY 周桶已用 ≥ 此值才显示重置时刻;0 = 一直显示(2026-12-22 起,原为 80);0% 的桶整个不显示

CLAUDE_BG="#452c20"; CLAUDE_FG="#a6c98b"; CLAUDE_DIM="#b69c89"; CLAUDE_MID="#e4b35e"; CLAUDE_HIGH="#df8896"
CODEX_BG="#293c4f"; CODEX_FG="#a6c98b"; CODEX_DIM="#9eb6cc"; CODEX_MID="#e4b35e"; CODEX_HIGH="#df8da7"
AGY_BG="#362c47";   AGY_FG="#a6c98b";   AGY_DIM="#b4a4cc";   AGY_MID="#e4b35e";   AGY_HIGH="#df8da7"
CODEX_STALE=86400
AGY_STALE=86400
WD=(_ 一 二 三 四 五 六 日)

USED_YELLOW=50; USED_RED=80 # 已用百分比到多少变黄 / 变红
SHOW_RESET=1       # 0 = 不显示重置时刻和距重置时长
ROW1="codex"; ROW2="agy claude" # 两行右侧各放哪些账号,按顺序

# --- 本机配置:只认下面列出的名字,数字项写错就用默认值;不当脚本执行 ---
CONF_TZ=UTC
if [ -r "$CONF" ]; then
  while IFS='=' read -r k v || [ -n "$k" ]; do
    v=${v%%#*}; read -r k <<< "$k"; read -r v <<< "$v"
    case $k in
      TIMEZONE) [ -n "$v" ] && CONF_TZ=$v ;;
      ROW1|ROW2) printf -v "$k" '%s' "$v" ;;
      SHOW_RESET) [[ $v = [01] ]] && SHOW_RESET=$v ;;
      POLL_EVERY) [[ $v =~ ^[1-9][0-9]{1,5}$ ]] && [ "$v" -ge 60 ] && POLL_EVERY=$v ;;
      USED_YELLOW|USED_RED|WEEK_PRED_SHOW|H5_SHOW_USED|H5_SHOW_PRED|AGY_GM_SHOW|AGY_RESET_SHOW|STALE_DIM)
        [[ $v =~ ^(0|[1-9][0-9]{0,5})$ ]] && printf -v "$k" '%s' "$v" ;;
    esac
  done < "$CONF"
  [ $((POLL_EVERY * 3)) -gt "$API_STALE" ] && API_STALE=$((POLL_EVERY * 3))   # 查得慢时别把正常数据当过期
  H5_KEEP_PRED=$((H5_SHOW_PRED > 10 ? H5_SHOW_PRED - 10 : 0))
fi
export TZ="$CONF_TZ"

if [ -n "$TMUX_CLAUDE_NOW" ]; then now=$TMUX_CLAUDE_NOW; else printf -v now '%(%s)T' -1; fi
isnum() { [[ $1 =~ ^[0-9]+$ ]]; }
# 2026-09-24:接口给的重置时刻会抖 1~2 秒,不能按字面相等认窗口(见 tmux-claude-usage-rate.sh);相差 ≤ SAME_RESET 算同一窗口
same_win() { local d=$(( $1 - $2 )); [ "${d#-}" -le "$SAME_RESET" ]; }
use_palette() {
  case "$1" in
    codex) C_BG="$CODEX_BG"; C_G="$CODEX_FG"; C_Y="$CODEX_MID"; C_R="$CODEX_HIGH"; C_DIM="$CODEX_DIM" ;;
    agy)   C_BG="$AGY_BG";   C_G="$AGY_FG";   C_Y="$AGY_MID";   C_R="$AGY_HIGH";   C_DIM="$AGY_DIM"   ;;
    *)     C_BG="$CLAUDE_BG"; C_G="$CLAUDE_FG"; C_Y="$CLAUDE_MID"; C_R="$CLAUDE_HIGH"; C_DIM="$CLAUDE_DIM" ;;
  esac
}
dim_if_stale() { # $1=数据时刻;放在 use_palette 之后
  [ $((now - $1)) -le "$STALE_DIM" ] || { C_G=$C_DIM; C_Y=$C_DIM; C_R=$C_DIM; }
}
use_palette claude

# --- 触发轮询:后台、所有 fd 脱离,否则 tmux 会等它结束才刷新状态栏 ---
last=0
[ -r "$LAST" ] && read -r last < "$LAST"
isnum "$last" || last=0
if [ "$ONLY" != --idle ] && [ -z "$TMUX_CLAUDE_NOW" ] && [ -r "$POLL" ] && [ $((now - last)) -ge "$POLL_EVERY" ]; then
  bash "$POLL" >/dev/null 2>&1 </dev/null &
  disown 2>/dev/null
fi
# 定时器只补采过去半小时没有轮询的账号。状态栏仍按 5 分钟检查。
interval=$POLL_EVERY
[ "$ONLY" = --idle ] && interval=1800
due() {
  local stamp=0
  [ -r "$1" ] && read -r stamp < "$1"
  isnum "$stamp" || stamp=0
  (( now - stamp >= interval ))
}
refresh_locked() (
  local base=$1
  shift
  mkdir -p "${base%/*}" || exit 1
  exec 9>"$base.refresh.lock" || exit 1
  flock -n 9 || exit 0
  due "$base.last" || exit 0
  printf '%s\n' "$now" > "$base.last" || exit 1
  /usr/bin/python3 "$@"
)
poll_quota() {
  local base=$1 script=$2
  [ -z "$TMUX_CLAUDE_NOW" ] && [ -r "$script" ] && due "$base.last" || return 0
  if [ "$ONLY" = --idle ]; then
    refresh_locked "$base" "$script" || failed=1
  else
    refresh_locked "$base" "$script" >/dev/null 2>&1 </dev/null &
    disown 2>/dev/null
  fi
}
failed=0
for dir in "$CODEX_DIR" "$CODEX2_DIR"; do
  home="$HOME/.codex"
  [ "$dir" = "$CODEX2_DIR" ] && home=$CODEX2_HOME
  [ -r "$home/auth.json" ] || continue
  TMUX_CODEX_STATE_DIR="$dir" CODEX_HOME="$home" poll_quota "$dir/tmux-codex-usage" "$CODEX_REFRESH"
done
TMUX_AGY_STATE_DIR="$AGY_DIR" poll_quota "$AGY_DIR/tmux-agy-usage" "$AGY_REFRESH"
[ "$ONLY" = --idle ] && exit "$failed"
[ "$ONLY" = poll ] && exit 0   # 底部额度隐藏时用:照常查额度(侧栏靠这些数据),不输出

# --- 读 Claude 数据 ---
if [ -r "$API" ] && read -r ts h5p h5r d7p d7r fbp fbr d7k d7l fbk fbl < "$API" && isnum "$ts" && [ $((now - ts)) -le "$API_STALE" ]; then
  :
elif [ -r "$OLD" ] && read -r ts h5p h5r d7p d7r < "$OLD" && isnum "$ts" && [ $((now - ts)) -le "$OLD_STALE" ]; then
  fbp=-; fbr=-; d7k=-; d7l=-; fbk=-; fbl=-
else
  ts=0; h5p=-; h5r=-; d7p=-; d7r=-; fbp=-; fbr=-; d7k=-; d7l=-; fbk=-; fbl=-
fi
for v in h5p d7p fbp d7k d7l fbk fbl; do x=${!v}; x=${x%%.*}; isnum "$x" || x=-; printf -v "$v" '%s' "$x"; done
for v in h5r d7r fbr; do x=${!v}; { isnum "$x" && [ "$x" -gt "$now" ]; } || x=-; printf -v "$v" '%s' "$x"; done

# --- 小工具(都写全局变量,不起子进程:本脚本每 2 秒跑一次) ---
pct_col()  { if [ "$1" -ge "$USED_RED" ]; then col=$C_R; elif [ "$1" -ge "$USED_YELLOW" ]; then col=$C_Y; else col=$C_G; fi; }
pred_col() { if [ "$1" -ge 120 ]; then col=$C_R; elif [ "$1" -ge 100 ]; then col=$C_Y; else col=$C_DIM; fi; }
fmt_left() { # $1=秒 → left="5d15h" / "3h0m" / "12m"
  local s=$1 d h m; [ "$s" -lt 0 ] && s=0
  d=$((s / 86400)); h=$((s % 86400 / 3600)); m=$((s % 3600 / 60))
  if   [ "$d" -gt 0 ]; then left="${d}d"; [ "$h" -gt 0 ] && left="${left}${h}h"
  elif [ "$h" -gt 0 ]; then left="${h}h${m}m"
  else                      left="${m}m"; fi
}
day_no() { # $1=epoch → dn=按 TZ 算的日序号
  local z; printf -v z '%(%z)T' "$1"   # 如 +0800
  dn=$(( ($1 + ${z:0:1}(10#${z:1:2} * 3600 + 10#${z:3:2} * 60)) / 86400 ))
}
fmt_reset() { # $1=epoch → reset_txt="周四 07:00"(按 TZ;日序号加上当时的时差再算)
  local r=$(( ($1 + 30) / 60 * 60 )) hm wd label dn_now dn_r   # 四舍五入到整分:接口报 …199 时别显示成 06:59
  day_no "$now"; dn_now=$dn; day_no "$r"; dn_r=$dn
  printf -v hm '%(%H:%M)T' "$r"; printf -v wd '%(%u)T' "$r"
  case $((dn_r - dn_now)) in
    0) label=今天 ;;
    1) label=明天 ;;
    *) case $(( (dn_r + 3) / 7 - (dn_now + 3) / 7 )) in   # 1970-01-01 是周四,+3 对齐到周一起算的自然周
         0) label="周${WD[wd]}" ;;
         1) label="周${WD[wd]}" ;;
         *) printf -v label '%(%-m/%-d)T' "$r" ;;
       esac ;;
  esac
  reset_txt="$label$G$hm"
}
week_pred() { # $1=已用% $2=重置 epoch $3=24h燃速(%/周,或 -) $4=上周终值%(或 -) → pred(算不出为空)
  pred=""
  local rem=$(( $2 - now )) el pw="" p24=""
  el=$(( WEEK - rem ))
  [ "$el" -le 0 ] && return
  if [ "$el" -ge "$EARLY_SECS" ]; then
    pw=$(( ($1 * WEEK + el / 2) / el ))               # 本周平均节奏
  elif isnum "$4"; then
    pw=$(( $1 + ($4 * rem + WEEK / 2) / WEEK ))       # 周初:拿上周终值当节奏顶上
  fi
  isnum "$3" && p24=$(( $1 + ($3 * rem + WEEK / 2) / WEEK ))   # 最近 24h 燃速外推
  pred=$pw
  [ -n "$p24" ] && { [ -z "$pred" ] || [ "$p24" -gt "$pred" ]; } && pred=$p24
  [ -n "$pred" ] || return
  [ "$pred" -gt 999 ] && pred=999
}

out=""
# 排版约定:每一项以一个空格开头;宽松排版每项再带一个结尾空格(项间两格),紧凑排版不带、整块末尾由 end_block 补一个。
# NORESET=1 时(放不下,见 fit_avail)不显示重置时刻 / 距重置时长。LOOSE=1 宽松排版,0 紧凑排版。
NORESET=$((1 - SHOW_RESET))
set_layout() { # $1=排版档 → G=标签与数字间隔 ARW=箭头 PW=有预测时已用值后缀 TL=项尾
  # 1 宽松(项间两格)/ 2 宽松但项间一格 / 0 紧凑。Fable 任何档都写作 F。
  LOOSE=$1
  case $LOOSE in
    1) G=" "; ARW=" → "; PW="%"; TL=" " ;;
    2) G=" "; ARW=" → "; PW="%"; TL=""  ;;
    *) G="";  ARW="→";   PW="";  TL=""  ;;
  esac
}
set_layout 1
wseg() { # $1=标签 $2=已用% $3=重置 $4=1 附带重置时刻 $5=24h燃速 $6=上周终值 $7=nopred 不显示预测
  pct_col "$2"; out+="#[fg=${col},bg=${C_BG}] $1$G$2"
  pred=""; [ "$7" = nopred ] || week_pred "$2" "$3" "${5:--}" "${6:--}"
  if [ -n "$pred" ] && [ "$pred" -gt "$WEEK_PRED_SHOW" ]; then pred_col "$pred"; out+="${PW}#[fg=${col}]${ARW}${pred}%"; else out+="%"; fi
  # 重置时刻前的间隔与项间距一致(宽松两格):第 1 行 `74%  周四 09:03` 与第 2 行 `F 15%  周六 18:00` 才能上下对齐
  if [ "$4" = 1 ] && [ "$NORESET" = 0 ]; then fmt_reset "$3"; out+="$TL#[fg=${C_DIM}] ${reset_txt}"; fi
  out+="$TL"
}
end_block() { [ -n "$out" ] && [ -z "$TL" ] && out+="#[bg=${C_BG}] "; }

# --- 5h:算燃速预测 + 显隐状态机(Claude / Codex / AGY 共用) ---
h5_pred_for() { # $1=历史文件 $2=重置时刻 → h5pred(算不出为空)
  local hf=$1 target_r=$2
  h5pred=""
  [ -r "$hf" ] || return
  local -a T=() P=(); local t p r i n lt lp ot op dp
  while read -r t p r; do
    isnum "$t" && isnum "$p" && isnum "$r" && same_win "$r" "$target_r" && { T+=("$t"); P+=("$p"); }
  done < "$hf"
  n=${#T[@]}; [ "$n" -ge 2 ] || return
  lt=${T[n-1]}; lp=${P[n-1]}
  for ((i = 0; i < n; i++)); do [ $(( lt - T[i] )) -le "$RATE_WIN" ] && { ot=${T[i]}; op=${P[i]}; break; }; done
  [ $(( lt - ot )) -ge "$RATE_MIN_SPAN" ] || return
  dp=$(( lp - op )); [ "$dp" -lt 0 ] && dp=0
  h5pred=$(( lp + dp * (target_r - lt) / (lt - ot) ))
  [ "$h5pred" -gt 999 ] && h5pred=999
}
h5_state_for() { # $1=状态文件 $2=5h已用% $3=5h重置 → h5show;状态文件:shown 最近触发时刻 重置
  local sf=$1 cur_p=$2 cur_r=$3
  local shown=0 lastt=0 sreset=- trig=0 nshown nlast line
  [ -r "$sf" ] && read -r shown lastt sreset < "$sf"
  isnum "$shown" || shown=0; isnum "$lastt" || lastt=0
  { isnum "$sreset" && same_win "$sreset" "$cur_r"; } || { shown=0; lastt=0; }   # 换了窗口,状态作废
  [ -n "$h5pred" ] && [ "$h5pred" -ge "$H5_SHOW_PRED" ] && trig=1
  [ "$cur_p" -ge "$H5_SHOW_USED" ] && trig=1
  nshown=$shown; nlast=$lastt
  if [ "$trig" = 1 ]; then
    nshown=1; [ $((now - lastt)) -ge 60 ] && nlast=$now   # 触发时刻最多每分钟落一次盘
  elif [ "$shown" = 1 ]; then
    if { [ -n "$h5pred" ] && [ "$h5pred" -ge "$H5_KEEP_PRED" ]; } || [ $((now - lastt)) -lt "$H5_KEEP_SECS" ]; then :
    else nshown=0; nlast=0; fi
  fi
  line="$nshown $nlast $cur_r"
  [ "$line" != "$shown $lastt $sreset" ] && printf '%s\n' "$line" > "$sf" 2>/dev/null
  h5show=$nshown
}
render_claude() { # 进入时 out 为空,只往里写 Claude 段
use_palette claude; dim_if_stale "$ts"
if [ "$h5p" != - ] && [ "$h5r" != - ]; then
  h5_pred_for "$HIST" "$h5r"; h5_state_for "$STATE" "$h5p" "$h5r"
  if [ "$h5show" = 1 ]; then
    pct_col "$h5p"; out+="#[fg=${col},bg=${C_BG}] 5h$G${h5p}%$TL"   # 只显示已用%:2026-12-04 起去掉 `→ 预测%`,2026-12-10 起去掉距重置时长
  fi
fi

# --- 7d / Fable:重置一致就合并显示一次 ---
d7ok=0; [ "$d7p" != - ] && [ "$d7r" != - ] && d7ok=1
fbok=0; [ "$fbp" != - ] && [ "$fbr" != - ] && fbok=1
same=0
if [ "$d7ok" = 1 ] && [ "$fbok" = 1 ]; then diff=$((d7r - fbr)); [ "${diff#-}" -le "$SAME_RESET" ] && same=1; fi
if [ "$same" = 1 ]; then
  wseg 7d "$d7p" "$d7r" 0 "$d7k" "$d7l"
  wseg F "$fbp" "$fbr" 0 "$fbk" "$fbl" nopred
  [ "$NORESET" = 0 ] && { fmt_reset "$d7r"; out+="#[fg=${C_DIM},bg=${C_BG}] ${reset_txt}$TL"; }
else
  [ "$d7ok" = 1 ] && wseg 7d "$d7p" "$d7r" 1 "$d7k" "$d7l"
  [ "$fbok" = 1 ] && wseg F "$fbp" "$fbr" 1 "$fbk" "$fbl" nopred
fi
end_block
}

render_codex() { # $1=数据目录;进入时 out 为空,只往里写这个账号的 Codex 段
  local CODEX_CACHE="$1/tmux-codex-usage.dat" CODEX_HIST="$1/tmux-codex-usage-5h.hist" CODEX_STATE="$1/tmux-codex-usage-5h.state"
  local cts raw_h5p raw_h5r raw_d7p raw_d7r raw_k raw_l
  [ -r "$CODEX_CACHE" ] || return
  read -r cts raw_h5p raw_h5r raw_d7p raw_d7r raw_k raw_l < "$CODEX_CACHE" || return
  isnum "$cts" || return
  [ $((now - cts)) -le "$CODEX_STALE" ] || return

  cx_h5p=$raw_h5p; cx_h5r=$raw_h5r; cx_d7p=$raw_d7p; cx_d7r=$raw_d7r; cx_k=$raw_k; cx_l=$raw_l
  for v in cx_h5p cx_d7p cx_k cx_l; do x=${!v}; x=${x%%.*}; isnum "$x" || x=-; printf -v "$v" '%s' "$x"; done
  for v in cx_h5r cx_d7r; do x=${!v}; { isnum "$x" && [ "$x" -gt "$now" ]; } || x=-; printf -v "$v" '%s' "$x"; done
  [ "$cx_h5p" != - ] || [ "$cx_d7p" != - ] || return

  use_palette codex; dim_if_stale "$cts"

  # Older refreshes guessed a missing 5h window from the only weekly window.
  # Treat an exactly duplicated 7d pair as that legacy false 5h value too, so
  # an already-written cache stops showing `5h 0% <weekly reset>` immediately.
  if [ "$cx_h5p" != - ] && [ "$cx_h5r" != - ] && \
     { [ "$cx_h5p" != "$cx_d7p" ] || [ "$cx_h5r" != "$cx_d7r" ]; }; then
    h5_pred_for "$CODEX_HIST" "$cx_h5r"
    [ $((now - (cx_h5r - 18000))) -lt "$CODEX_H5_QUIET" ] && h5pred=""
    h5_state_for "$CODEX_STATE" "$cx_h5p" "$cx_h5r"
    if [ "$h5show" = 1 ]; then
      pct_col "$cx_h5p"; out+="#[fg=${col},bg=${C_BG}] 5h$G${cx_h5p}%"
      if [ "$NORESET" = 0 ] && [ "$cx_h5p" -gt "$CODEX_RESET_USED" ] && \
         { [ "$cx_h5p" -ge 100 ] || [ "${h5pred:-0}" -ge 100 ]; }; then
        fmt_left $((cx_h5r - now)); out+="#[fg=${C_DIM}] ${left}"
      fi
      out+="$TL"
    fi
  fi

  if [ "$cx_d7p" != - ] && [ "$cx_d7r" != - ]; then
    wseg 7d "$cx_d7p" "$cx_d7r" 1 "$cx_k" "$cx_l"
  fi
  end_block
}

render_agy() { # 进入时 out 为空,只往里写 AGY 段
  local ats ag_h5p ag_h5r ag_p3p ag_p3r ag_arp ag_arr ag_gmp ag_gmr ag_p3k ag_p3l ag_ark ag_arl ag_gmk ag_gml
  [ -r "$AGY_CACHE" ] || return
  read -r ats ag_h5p ag_h5r ag_p3p ag_p3r ag_arp ag_arr ag_gmp ag_gmr ag_p3k ag_p3l ag_ark ag_arl ag_gmk ag_gml < "$AGY_CACHE" || return
  isnum "$ats" || return
  [ $((now - ats)) -le "$AGY_STALE" ] || return

  for v in ag_h5p ag_p3p ag_arp ag_gmp ag_p3k ag_p3l ag_ark ag_arl ag_gmk ag_gml; do
    x=${!v}; x=${x%%.*}; isnum "$x" || x=-; printf -v "$v" '%s' "$x"
  done
  for v in ag_h5r ag_p3r ag_arr ag_gmr; do
    x=${!v}; { isnum "$x" && [ "$x" -gt "$now" ]; } || x=-; printf -v "$v" '%s' "$x"
  done

  # 2026-11-20 起:周桶 0% 整个不显示;重置时刻在已用 ≥ AGY_RESET_SHOW 时出现(2026-12-22 起为 0,即一直显示)
  local p3ok=0 arok=0 gmok=0
  [ "$ag_p3p" != - ] && [ "$ag_p3r" != - ] && [ "$ag_p3p" -gt 0 ] && p3ok=1
  [ "$ag_arp" != - ] && [ "$ag_arr" != - ] && [ "$ag_arp" -gt 0 ] && arok=1
  if [ "$ag_gmp" != - ] && [ "$ag_gmr" != - ] && [ "$ag_gmp" -gt 0 ]; then
    if [ "$ag_gmp" -ge "$AGY_GM_SHOW" ] || { [ "$p3ok" = 0 ] && [ "$arok" = 0 ]; }; then
      gmok=1
    fi
  fi
  use_palette agy; dim_if_stale "$ats"

  # AGY 不显示 `→ 预测%` 以节省横向空间
  if [ "$ag_h5p" != - ] && [ "$ag_h5r" != - ]; then
    h5_pred_for "$AGY_HIST" "$ag_h5r"; h5_state_for "$AGY_STATE" "$ag_h5p" "$ag_h5r"
    if [ "$h5show" = 1 ]; then
      pct_col "$ag_h5p"; out+="#[fg=${col},bg=${C_BG}] 5h$G${ag_h5p}%"
      [ "$NORESET" = 0 ] && [ "$ag_h5p" -gt "$AGY_H5_RESET_USED" ] && { fmt_left $((ag_h5r - now)); out+="#[fg=${C_DIM}] ${left}"; }
      out+="$TL"
    fi
  fi

  local -a WL=() WP=() WR=()
  [ "$p3ok" = 1 ] && { WL+=("3p"); WP+=("$ag_p3p"); WR+=("$ag_p3r"); }
  [ "$arok" = 1 ] && { WL+=("Ar"); WP+=("$ag_arp"); WR+=("$ag_arr"); }
  [ "$gmok" = 1 ] && { WL+=("Gm"); WP+=("$ag_gmp"); WR+=("$ag_gmr"); }

  local wn=${#WL[@]} i show_r
  for ((i = 0; i < wn; i++)); do
    show_r=0
    if [ "$NORESET" = 0 ] && [ "${WP[i]}" -ge "$AGY_RESET_SHOW" ]; then
      show_r=1
      # 下一个桶也要显示重置且同一窗口:合并,只在后一个后面显示一次
      if [ $((i + 1)) -lt "$wn" ] && [ "${WP[i+1]}" -ge "$AGY_RESET_SHOW" ] && same_win "${WR[i]}" "${WR[i+1]}"; then
        show_r=0
      fi
    fi
    pct_col "${WP[i]}"; out+="#[fg=${col},bg=${C_BG}] ${WL[i]}$G${WP[i]}%"
    if [ "$show_r" = 1 ]; then fmt_reset "${WR[i]}"; out+="$TL#[fg=${C_DIM}] ${reset_txt}"; fi
    out+="$TL"
  done
  end_block
}

join_segs() {
  local res="" s
  for s in "$@"; do
    [ -n "$s" ] || continue
    [ -n "$res" ] && res+="#[default] "
    res+="$s"
  done
  out=$res
}

render() { # 按 ONLY 渲染,结果在 out
  local claude_out codex_out codex2_out agy_out
  out=""; render_claude; claude_out=$out
  out=""; render_codex "$CODEX_DIR";  codex_out=$out
  out=""; render_codex "$CODEX2_DIR"; codex2_out=$out
  join_segs "$codex_out" "$codex2_out"; codex_out=$out
  local want n segs=()
  out=""; render_agy;    agy_out=$out
  case $ONLY in
    codex)  out=$codex_out ;;
    claude) out=$claude_out ;;
    agy)    out=$agy_out ;;
    *)
      case $ONLY in top) want=$ROW1 ;; bottom) want=$ROW2 ;; *) want="$ROW1 $ROW2" ;; esac
      for n in $want; do
        case $n in codex) segs+=("$codex_out") ;; agy) segs+=("$agy_out") ;; claude) segs+=("$claude_out") ;; esac
      done
      join_segs "${segs[@]}" ;;
  esac
  [ -n "$out" ] && out+="#[default]"
}

vis_w() { # $1=带样式的串 → w=显示格宽(去掉 #[…];中文按 2 格,其余按 1 格)
  local t=$1 n
  while [[ $t =~ ^(.*)'#['[^]]*']'(.*)$ ]]; do t=${BASH_REMATCH[1]}${BASH_REMATCH[2]}; done
  n=${t//[一-龥]/}
  w=$(( ${#t} + ${#t} - ${#n} ))
}
fit_avail() { # → avail=窗口标签右边剩下的格数;算不出为空(不精简)
  avail=$TMUX_CLAUDE_AVAIL
  [ -n "$avail" ] && return
  [ -n "$CLIENT" ] || return
  local cw lw tw
  # 两行左侧同宽(第 2 行左块按 status-left 宽度补齐);每个标签 = @tab_max + 两侧各 1 空格,分隔符为空
  read -r cw lw tw < <(tmux display-message -c "$CLIENT" -p \
    '#{client_width} #{w:#{s/#\[[^]]*\]//:#{T:status-left}}} #{w:#{W:#{p/#{e|+|:#{E:@tab_max},2}:}}}' 2>/dev/null)
  isnum "$cw" && isnum "$lw" && isnum "$tw" || return
  avail=$(( cw - lw - tw ))
}

render
fit_avail
if [ -n "$avail" ] && [ -n "$out" ]; then
  vis_w "$out"
  # 宽松 → 宽松项间一格 → 紧凑 → 紧凑去重置时刻 → 整段不显示
  for step in 2 0 noreset hide; do
    [ "$w" -le "$avail" ] && break
    case $step in
      noreset) NORESET=1 ;;
      hide)    out=""; break ;;
      *)       set_layout "$step" ;;
    esac
    render; vis_w "$out"
  done
fi
[ -n "$out" ] && printf '%s' "$out"
exit 0
