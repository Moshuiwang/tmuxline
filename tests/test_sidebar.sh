#!/bin/bash
# 额度侧栏窗口测试:独立 tmux 服务端(-L)+ 临时目录,不碰正在用的 tmux、缓存和侧栏。
# 用法:test_sidebar.sh [look|open]  look = 侧栏里的画面、对话、接口;open = 底部一行两行、开关、改大小、断电恢复。不带参数两半都跑(互不相干,run.sh 里同时跑)。
PART=${1:-all}
if [ "$PART" = all ]; then bash "$0" look; a=$?; bash "$0" open; exit $((a | $?)); fi
ROOT=$(cd "$(dirname "$0")/.." && pwd); I=sidebartest$$; O=sidebartest$$o
TMP=$(mktemp -d)
export QUOTA_SIDEBAR_STATE=$TMP/state QUOTA_SIDEBAR_RUN=$TMP/run TMUX_CLAUDE_DIR=$TMP/c TMUX_CODEX_STATE_DIR=$TMP/x TMUX_AGY_STATE_DIR=$TMP/a
export TMUXLINE_SOCKET=$I TMUXLINE_STATE_DIR=$TMP/snap TMUXLINE_CLAUDE_SESSIONS=$TMP/none TMUXLINE_CLAUDE_CMD="echo R"
export QUOTA_SIDEBAR_SESSIONS=$TMP/sessions QUOTA_SIDEBAR_LOCALTIME=/usr/share/zoneinfo/Etc/UTC
unset TMUX TMUX_PANE QUOTA_SIDEBAR_TMUX
export QUOTA_SIDEBAR_NO_MARKS=1   # 这里手工摆圆点,后台别按真实进程改掉;那部分在 test_dots.sh、test_collector.sh
mkdir -p "$TMP/sessions"
mkdir -p "$TMP"/{state,run,c,x,x-2,a}
printf 'TIMEZONE=Asia/Shanghai\nSIDEBAR_PING=\n' > "$TMP/c/tmuxline.conf"
T="tmux -L $I"; U="tmux -L $O -f /dev/null"
trap '$T kill-server 2>/dev/null; $U kill-server 2>/dev/null; sleep 0.2; rm -rf "$TMP" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$I" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$O"' EXIT
fail=0
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }

NOW=$(date +%s)
echo "$NOW 31 $((NOW + 3000)) 85 $((NOW + 200000)) - - - - - -" > "$TMP/c/tmux-claude-usage-api.dat"
echo "$NOW 25 $((NOW + 3000)) 15 $((NOW + 500000)) 200 -" | tee "$TMP/x/tmux-codex-usage.dat" > "$TMP/x-2/tmux-codex-usage.dat"
echo "$NOW 41 $((NOW + 3000)) 0 - - - 30 $((NOW + 300000)) - - - - 273 0" > "$TMP/a/tmux-agy-usage.dat"

cat > "$TMP/conf" <<C
set -g base-index 1
setw -g pane-base-index 1
set -g @quota_sidebar_cmd "bash $ROOT/sidebar/quota-sidebar.sh"
source-file $TMP/stage.conf
source-file $TMP/extra.conf
source-file $ROOT/sidebar/quota-sidebar.conf
C
# 状态栏里查额度的脚本换成只报参数的假脚本:否则会在测试里真的去查额度接口
printf '#!/bin/bash\necho "$1" >> %s/called\n' "$TMP" > "$TMP/fake.sh"
sed "s#~/.claude/tmux-claude-usage.sh#$TMP/fake.sh#g" "$ROOT/claude/tmux-status-stage-section.conf" > "$TMP/stage.conf"   # 这份先载入,也要换,否则画到一半会真查
sed "s#~/.claude/tmux-claude-usage.sh#$TMP/fake.sh#g; s#~/.claude/#$ROOT/claude/#g" "$ROOT/claude/tmux-status-extra.conf" > "$TMP/extra.conf"
api() { bash "$ROOT/sidebar/quota-sidebar.sh" status | jq -r "$1"; }
wait_for() { for _ in $(seq 60); do [ "$(eval "$1" 2>/dev/null)" = "$2" ] && break; sleep 0.1; done; chk "$(eval "$1")" "$2" "$3"; }
visit() { local w; for w in w1 w2 w3; do $T select-window -t A:$w; sleep 0.2; done; $T select-window -t A:w1; }   # 尺寸只在切到那个窗口时才变
panes() { $T list-panes -a -F '#{window_name}:#{pane_width}' | tr '\n' ' '; }
$T -f "$TMP/conf" new-session -d -s A -n w1 -x 159 -y 41 -c "$TMP" "bash --norc"
$T new-window -d -t A: -n w2 -c "$TMP" "bash --norc"
$U new-session -d -s o -x 159 -y 41 "$T attach -t A"; $U set -g status off
sleep 0.5
chk "$(panes)" "w1:159 w2:159 " "默认不开"
key() { $U send-keys -t o C-b "$1"; }
key b; wait_for panes "w1:142 w1:16 w2:159 " "b 只开当前窗口"
W1=$($T display -p -t A:w1 '#{window_id}'); box() { $T capture-pane -p $1 -t "$W1.2"; }; side() { box | sed 's/^[│├╭╰]//; s/[│┤╮╯]$//'; }
wait_for "side | grep -c '^[•·∣f]\{14\}\$'" 8 "侧栏里有画面"
up=$(bash "$ROOT/claude/tmux-uptime.sh"); first() { box | head -n1; }
wait_for first "╭ A ─────── $up ╮" "标题嵌在上边框:会话名和开机多久"
foot() { $U capture-pane -p -t o | tail -n2 | sed 's/.*\(.\{16\}\)$/\1/' | tr '\n' '|'; }; clock() { [ "$(foot)" = "│              │|╰── $(TZ=UTC date +%H:%M) UTC ─╯|" ]; echo $?; }
wait_for clock 0 "左右边框画到最底,底部那行正好接上下边框:本机现在几点和时区(不看配置的时区)"
chk "$(box | grep -c '^├──── 额度 ────┤$') $(box | grep -c '会话 ────┤$')" "1 0" "额度有标题;没有对话时不写会话标题"
chk "$(box | sed 1d | grep -vc '^[│├].*[│┤]$')" 0 "左右边框每行都有"
$T rename-session -t A "改名"; wait_for first "╭ 改名 ──── $up ╮" "会话改名跟着变"
$T rename-session -t 改名 "名字特别长的会话abc"; wait_for first "╭ 名字特别  $up ╮" "会话名太长:截短,开机时长还在"
$T rename-session -t "名字特别长的会话abc" A; wait_for first "╭ A ─────── $up ╮" "改回来"
chk "$($T display -p -t A:w1 '#{pane_index}')" 1 "光标留在原处"
if [ "$PART" = open ]; then
# 底部一行 / 两行
st() { $T show -v -t A status; }; tab() { $T display -p -t "A:$1" "$($T show -gwv window-status-format)" | sed 's/#\[[^]]*\]//g; s/ *$//'; }
rm -f "$TMP/called"; wait_for "$U capture-pane -p -t o | tail -n2 | grep -c w1" 1 "开着侧栏:底部一行"
wait_for "grep -c poll $TMP/called | grep -vc ^0" 1 "只剩一行也照常查额度"
last() { $U capture-pane -p $1 -t o | tail -n1; }
chk "$(last | grep -c "$up")" 0 "一行时左下角不写会话名和开机时长"
$U send-keys -t o C-b; wait_for "last -e | grep -c '48;2;224;175;59'" 1 "按下 Prefix:当前标签变黄"; $U send-keys -t o Escape; wait_for "last -e | grep -c '48;2;224;175;59'" 0 "松开后变回来"
$T set -p -t A:w2.1 @claude_state wait ';' set -p -t A:w2.1 @claude_age '#[fg=#f9e2af]50m' ';' set -p -t A:w2.1 @claude_sub_mark ✦²
chk "$(tab w2)" " 2:w2" "一行时标签只写编号和窗口名"; chk "$(last | grep -c '●\|50m\|✦')" 0 "一行时没有圆点和时长"
$U resize-window -t o -x 121 -y 41; $T rename-window -t A:w2 "$(printf 'n%.0s' $(seq 130))"; wait_for "last | sed 's, *╰.*,,' | tr -s ' '" " 1:w1 2:nnnnnn…" "标签太长:截短窗口名"
$T rename-window -t A:2 w2; $U resize-window -t o -x 159 -y 41
$T select-window -t A:w2; chk "$(st)" "" "切到没开的窗口:两行"
wait_for "$U capture-pane -p -t o | tail -n1 | grep -c 50m" 1 "两行时圆点仍在第二行"
chk "$($U capture-pane -p -t o | tail -n2 | head -n1 | grep -c "A.*$up")" 1 "两行时左下角照旧"
two() { $U capture-pane -p -t o | tail -n1 | grep -cE "[^╰─] $(TZ=UTC date +%H:%M) UTC *$"; }
wait_for two 1 "没开侧栏:时间也在最右下角,不带边框"
$T select-window -t A:w1; chk "$(st)" on "切回来:一行"
$T resize-pane -Z -t A:w1; wait_for st "" "放大:两行"; wait_for two 1 "放大时:时间也在最右下角"
$T resize-pane -Z -t A:w1; wait_for st on "缩回:一行"
$T set -pu -t A:w2.1 @claude_state ';' set -pu -t A:w2.1 @claude_age ';' set -pu -t A:w2.1 @claude_sub_mark
chk "$($T display -p -t A:w1 '#{E:@tab}')" "1:w1" "标签不多出分屏数"
# 底部不显示额度,但三种情况都要照常查(侧栏的数字靠它)
asks() { : > "$TMP/called"; sleep 2.5; sort -u "$TMP/called" | tr '\n' ' '; }
chk "$(asks)" "poll " "开着侧栏:只查额度"
$T select-window -t A:w2; chk "$(asks)" "poll " "没开侧栏:只查额度"; $T select-window -t A:w1
$T resize-pane -Z -t A:w1.1; chk "$(asks)" "poll " "放大时:只查额度"; $T resize-pane -Z -t A:w1.1; wait_for st on "缩回来又是一行"
chk "$($T list-keys -T prefix | grep -c 'quota_sidebar_cmd} bar')" 0 "没有换档键了"
else
n1=$(printf '\U000f0ca0') o1=$(printf '\U000f0ca1') n2=$(printf '\U000f0ca2') o2=$(printf '\U000f0ca3') ma=$(printf '\U000f0bec')   # 圆圈 1、2,实心和空心
# 要你管的对话:用假的会话文件,进程号借测试分屏里的 shell(它的 TMUX 就是测试服务端)
ses() { # $1=窗口 $2=状态 $3=等什么 $4=几秒前
  local pid pane wid; read -r pid pane wid < <($T list-panes -t "A:$1" -F '#{pane_pid} #{pane_id} #{window_id}' | head -n1)
  printf '{"kind":"interactive","sessionId":"%s","tmux":"A:%s.%s","status":"%s","waitingFor":"%s","statusUpdatedAt":%s000,"promptedAt":1}' "$1" "$wid" "$pane" "$2" "$3" $(($(date +%s) - $4)) > "$TMP/sessions/$pid.json"
}
todo() { side | sed '1,/^──── 会话/d' | sed 's/  *$//; /^─*$/d' | tr -s ' ' | tr '\n' '|'; }
wait_for todo "" "没有对话,整块不显示"
# 弹窗提问、等批准本身就算一条待定:编号后面那一格是红色的 ¹
ses w2 waiting "input needed" 130; wait_for todo "$n2¹w2 2m|" "在问你"
chk "$(box | grep -c '^├──── 会话 ────┤$')" 1 "有对话时写会话标题"
ses w2 waiting "permission prompt" 130; wait_for todo "$n2¹w2 2m|" "等你批准"
ses w2 shell "" 130; wait_for todo "$n2 w2 2m|" "后台还在跑"
wait_for "box -e | grep -a w2 | grep -ac '38;2;137;180;250m$n2'" 1 "后台还在跑:蓝色"; sleep 2.3; chk "$(side | grep -c "^$n2 w2")" 1 "后台还在跑:不闪"
$T set -p -t A:w2.1 @claude_sub_mark ✦³; ses w2 busy "" 0; wait_for todo "$n2 w2³ 0m|" "在干活,带子代理个数"; wait_for todo "$o2 w2³ 0m|" "在干活:编号在闪"; wait_for todo "$n2 w2³ 0m|" "在干活:闪回来"
wait_for "box -e | grep -a w2 | grep -ac '38;2;137;180;250m$o2'" 1 "闪的时候仍是蓝色"
ses w2 idle "" 60; wait_for todo "$n2 w2³ 1m|" "说完了但子代理还在跑"; $T set -pu -t A:w2.1 @claude_sub_mark
sleep 1; ses w2 idle "" 0; sleep 4; wait_for todo "$n2 w2 0m|" "做完了没看"
wait_for "box -e | grep -a w2 | grep -ac '38;2;228;179;94m$n2.*94mw2'" 1 "没看过:编号和名字都是黄的"
$T select-window -t A:w2; sleep 2.5; $T select-window -t A:w1; wait_for todo "$n2 w2 0m|" "切过去看过:还列着"
wait_for "box -e | grep -a w2 | grep -ac '38;2;108;112;134m$n2.*134mw2'" 1 "看过:都变灰"
f=$(ls "$TMP"/sessions/*.json | head -n1); sed -i 's/,"promptedAt":1//' "$f"; wait_for todo "" "刚打开没提过问的不列"
$T new-session -d -s Z -n far -x 159 -y 41 -c "$TMP" "bash --norc"; sed "s/A:w2/x/;s/@[0-9]*[.]%[0-9]*/$($T display -p -t Z:far '#{window_id}.#{pane_id}')/" "$TMP"/sessions/*.json > "$TMP/z"
sed 's/idle/waiting/' "$TMP/z" > "$TMP/sessions/$($T display -p -t Z:far '#{pane_pid}').json"; wait_for "todo | grep -c '$ma¹far'" 1 "别的会话编成圆圈 a"
$U send-keys -t o C-b M-a; wait_for "$T display -p -c $($T list-clients -F '#{client_tty}') '#{client_session}'" Z "Ctrl-a Alt-a 跳过去"
$T switch-client -c "$($T list-clients -F '#{client_tty}')" -t A; $T kill-session -t Z; rm -f "$TMP"/sessions/*
# Claude 改了格式:只丢对话这块,接口说得清是没读懂
good=$(ls "$TMP"/sessions/*.json 2>/dev/null | head -n1)
json() { QUOTA_SIDEBAR_TMUX=$($T display -p '#{socket_path},#{pid}') python3 "$ROOT/sidebar/quota-sidebar-collect.py" --json "$1" 2>&1; }
mkdir -p "$TMP/old"; echo '{"since":0,"seen":{}}' > "$TMP/old/seen.json"
for age in 500 660; do ses w2 shell "" $age; json "$TMP/old" | jq -r '.windows[0]|"\(.state) \(.needs_you)"'; done > "$TMP/z"
chk "$(tr '\n' ' ' < "$TMP/z")" "background false your_turn true " "认不出后台命令时:说完满 10 分钟才算轮到你"
# 认得出后台命令:看命令自己跑了多久,不看说完多久;右下角写几条
mkdir -p "$TMP/tasks"; f=$(ls "$TMP"/sessions/*.json | head -n1); pid=$(basename "$f" .json)
$T send-keys -t A:w2.1 "sleep 300 > $TMP/tasks/a.output & sleep 300 > $TMP/tasks/b.output & sleep 300 > $TMP/other.log &" Enter
wait_for "pgrep -P $pid sleep | wc -l" 3 "起三条命令,两条是后台命令的样子"
later() { ses w2 "${2:-shell}" "" $((5 - $1)); QUOTA_SIDEBAR_TMUX=$($T display -p '#{socket_path},#{pid}') TMUX_CLAUDE_NOW=$(($(date +%s) + $1)) python3 "$ROOT/sidebar/quota-sidebar-collect.py" --json "$TMP/old" | jq -r '.windows[0]|"\(.state) \(.seconds) \(.background_commands)"'; }
chk "$(later 500)" "background 5 2" "命令跑了不到 10 分钟:还在等它"
chk "$(later 700)" "your_turn 5 2" "命令跑满 10 分钟算常驻:一说完就轮到你"
ses w2 shell "" 130; wait_for "side | grep -c '^$n2 w2₂ *2m'" 1 "右下角写几条后台命令"; ses w2 busy "" 0; wait_for "side | grep -c '^[$n2$o2] w2 '" 1 "在干活、命令刚起:分不清是不是前台的,先不写"
chk "$(later 100 busy) / $(later 130 busy)" "working 5 0 / working 5 2" "在干活:跑满 2 分钟的算后台命令"
$T send-keys -t A:w2.1 "kill %1 %2 %3" Enter; wait_for "pgrep -P $pid sleep | wc -l" 0 "收掉测试命令"
for change in '.waitingFor={"type":"permission"}|.status="waiting"' '.statusUpdatedAt=1e999' '.status=["idle"]' 'del(.tmux)' '.sessionId="a\u001bb"' 'del(.status)'; do
  ses w2 waiting "input needed" 60; f=$(ls "$TMP"/sessions/*.json | head -n1); jq -c "$change" "$f" > "$TMP/z" && mv "$TMP/z" "$f"
  chk "$(json "$TMP/run" | jq -r '[(.accounts|length),(.windows|length),.claude_sessions.files,.claude_sessions.parsed]|map(tostring)|join(" ")')" "4 0 1 0" "格式变了($change):额度照常,读懂 0 份"
done; rm -f "$TMP"/sessions/*
echo '{bad' > "$TMP/sessions/1.json"; ses w2 waiting "input needed" 0; wait_for todo "$n2¹w2 0m|" "坏文件不影响"
# 给 AI 读的接口
wait_for "api '.windows[0] | [.label,.state,.needs_you,.blocked,.window_name] | map(tostring) | join(\" \")'" "2 asking true true w2" "接口:哪个窗口在问你"
chk "$(api '[.accounts[].id] | join(" ")')" "claude codex codex2 agy" "接口:四个账号"
chk "$(api '.accounts[0].limits[1] | [.id,.used_percent,.remaining_percent,.window_seconds] | map(tostring) | join(" ")')" "7d 85 15 604800" "接口:额度数字"
chk "$(stat -c %a "$TMP/run/status.json" "$TMP/run/frame" | tr '\n' ' ')" "600 600 " "接口文件只有自己能读"
blank() { side | sed 1d | sed "/^$n2.w2/,\$d" | grep -c '^ *$'; }
chk "$(blank)" 0 "放得下:账号之间也不空行"
# 逐档变矮(这里没配 ping,服务器 3 行;四个账号都是 1+2+2 行):看每档的 标尺数、带重置时间的行数、网络行数、写名字的会话、编号
ses w1 busy "" 0; ses w2 waiting "input needed" 0
shape() { local s; s=$(side); echo "$(grep -c '^[•·∣f]\{14\}$' <<< "$s") $(grep -cE '%.*[0-9][hm]$| -$' <<< "$s") $(grep -c ' CF ' <<< "$s") $(grep -c "^[$n1$o1$n2][ ¹]w[12]" <<< "$s") $(grep -c "^[$n1$o1] $n2¹ *\$" <<< "$s") $(box | grep -vc '^[╭│├].*[╮│┤]$')"; }
at() { $U resize-window -t o -x 159 -y "$1"; wait_for shape "$2 0" "窗口高 $1:$3"; }   # 侧栏比窗口矮 1 行,再减上边框
at 41 "8 8 1 2 0" "全部显示"
at 28 "8 8 1 0 1" "会话只剩编号"
wait_for "side | grep -c '^$o1 $n2'" 1 "编号:在干活的变空心"; wait_for "side | grep -c '^$n1 $n2'" 1 "编号:又变回实心"
wait_for "box -e | grep -a $n2 | grep -ac '38;2;223;136;150m$n2'" 1 "编号:在问你的是红色"
at 26 "0 8 1 0 1" "额度去掉标尺"
at 18 "0 0 1 0 1" "额度排成一行"
chk "$(side | grep -c '^[^ ] 31%    [^ ] 85%$')" 1 "额度排成一行:两个饼图和百分比"
at 15 "0 0 0 0 1" "服务器去掉网络"
at 13 "0 0 0 0 0" "精简完还不够:去掉会话"
chk "$(side | grep -c ^󰋊) $(side | grep -c '^Claude\|^Codex\|^AGY')" "1 4" "服务器状态和四个账号都在"
$U resize-window -t o -x 159 -y 9; wait_for "side | grep -c '^Claude\|^Codex\|^AGY'" 2 "更矮:从最后一个账号起去掉"
chk "$(side | grep -c ^󰋊) $(foot | grep -cE "\|╰── [0-9:]{5} UTC ─╯")" "1 1" "更矮:服务器状态和右下角的时间还在"
$U resize-window -t o -x 159 -y 41; rm -f "$TMP"/sessions/*; wait_for todo "" "对话关了就不列"
fi
if [ "$PART" = open ]; then
key B; wait_for panes "w1:142 w1:16 w2:142 w2:16 " "B 全部打开"
chk "$(pgrep -fc "quota-sidebar-collect.py $TMP/run")" 1 "后台只有一份"
$T new-window -d -t A: -n w3 -c "$TMP" "bash --norc"; wait_for panes "w1:142 w1:16 w2:142 w2:16 w3:142 w3:16 " "新窗口自动带上"
# 从别的窗口用命令关:善后要落在被关的那个窗口
$T kill-pane -t A:w2.2; wait_for panes "w1:142 w1:16 w2:159 w3:142 w3:16 " "从别处关掉 w2 的侧栏"
wait_for "$T show -wqv -t A:w2 @quota_sidebar; $T show -wqv -t A:w2 @quota_sidebar_open" off "记成单独关掉,不留开着的标记"
$T run-shell '#{@quota_sidebar_cmd} sync'; chk "$(panes)" "w1:142 w1:16 w2:159 w3:142 w3:16 " "手动关掉的不自己冒出来"
$T run-shell "#{@quota_sidebar_cmd} toggle $($T display -p -t A:w2 '#{window_id}')"; wait_for panes "w1:142 w1:16 w2:142 w2:16 w3:142 w3:16 " "再开回来"
$T new-window -d -t A: -n w4 -c "$TMP" "bash --norc"; wait_for "$T list-panes -t A:w4 | wc -l" 2 "w4 带侧栏"
$T kill-pane -t A:w4.1; wait_for "$T list-windows -t A | grep -c w4" 0 "从别处关掉主分屏:侧栏和窗口一起关"
# 恢复期间不插手
: > "$TMP/state/pause"; $T new-window -d -t A: -n w5 -c "$TMP" "bash --norc"; sleep 0.6; chk "$($T list-panes -t A:w5 | wc -l)" 1 "恢复期间先不开"
rm -f "$TMP/state/pause"; $T kill-window -t A:w5
# 放大时开,缩回来要出现
$T select-window -t A:w3; key b; wait_for panes "w1:142 w1:16 w2:142 w2:16 w3:159 " "先关掉 w3"
$T split-window -d -h -t A:w3 -c "$TMP" "bash --norc"; $T resize-pane -Z -t A:w3.1; key b; sleep 0.5; $T resize-pane -Z -t A:w3.1
wait_for "$T list-panes -t A:w3 | wc -l" 3 "放大时开的,缩回来就出现"; $T kill-pane -t A:w3.2; $T select-window -t A:w1
wait_for panes "w1:142 w1:16 w2:142 w2:16 w3:142 w3:16 " "还原"
$T resize-pane -t A:w2.2 -x 30; wait_for panes "w1:142 w1:16 w2:142 w2:16 w3:142 w3:16 " "拖宽了自动调回"
key b; wait_for panes "w1:159 w2:142 w2:16 w3:142 w3:16 " "单独关掉一个"
$U resize-window -t o -x 60 -y 30; visit; wait_for panes "w1:60 w2:60 w3:60 " "窄屏收起"
$U resize-window -t o -x 200 -y 50; visit; wait_for panes "w1:200 w2:183 w2:16 w3:183 w3:16 " "变宽回来,单独关的不冒出来"
$U resize-window -t o -x 159 -y 41; visit; wait_for panes "w1:159 w2:142 w2:16 w3:142 w3:16 " "宽度不变"
$T split-window -d -h -t A:w2.1 -c "$TMP" "bash --norc"; wait_for "$T show -wv -t A:w2 pane-border-lines" single "有别的分屏时画细线"
chk "$($T display -p -t A:w2 '#{E:@tab}')" "2:w2 ⊞2" "标签只数自己的分屏"
$T select-window -t A:w2; $T select-pane -t A:w2.3; sleep 0.3
chk "$($T display -p -t A:w2 '#{?@quota_sidebar_pane,bar,main}')" main "光标不停在侧栏"
before=$($T list-panes -t A:w2 -F '#{pane_width}' | tr '\n' ' ')
bash "$ROOT/tmux/tmuxline-snapshot.sh"
$T send-keys -t A:w3.1 exit Enter; wait_for "$T list-windows -t A | wc -l" 2 "左边退出,侧栏和窗口一起关"

# 断电恢复
$T kill-server; sleep 0.3
$T -f "$TMP/conf" new-session -d -s keep "sleep 300"   # 让服务端用测试配置起来
bash "$ROOT/tmux/tmuxline-restore.sh" > /dev/null
$T kill-session -t keep; $T resize-window -t A:w2 -x 159 -y 39
wait_for "$T list-panes -t A:w2 -F '#{pane_width}' | tr '\n' ' '" "$before" "恢复:多分屏窗口布局和侧栏都在"
chk "$($T list-panes -t A:w1 | wc -l)" 1 "恢复:单独关掉的仍是关的"
wait_for "$T list-panes -t A:w3 -F '#{?@quota_sidebar_pane,bar,main}' | tr '\n' ' '" "main bar " "恢复:侧栏回来,没有多余的空命令行"
$T run-shell '#{@quota_sidebar_cmd} all'; wait_for "$T list-panes -a | wc -l" 4 "全部关掉"
chk "$($T show -wqv -t A:w3 pane-border-lines)" "" "关掉后窗口设置还原"
for _ in $(seq 100); do pgrep -f "quota-sidebar-collect.py $TMP/run" >/dev/null || break; sleep 0.1; done
chk "$(pgrep -fc "quota-sidebar-collect.py $TMP/run")" 0 "全关后后台退出"
touch -d "1 hour ago" "$TMP/run/status.json"; chk "$(api .schema)" 1 "侧栏全关后接口现算"
fi
chk "$(cat "$TMP/run/error.log" 2>/dev/null)" "" "后台没有报错"
chk "$(find "$TMP" -name "*.last" | wc -l)" 0 "测试没有触发额度查询"
exit $fail
