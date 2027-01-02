#!/bin/bash
# 待定单测试:侧栏角标、浮窗(列出、跳转、恢复、划掉、点标题打开)、quota-sidebar asks。
# 独立 tmux 服务端 + 临时目录(TK_STATE_DIR),claude 和 tk-ask 都是假的,不碰正在用的 tmux 和真实状态。
# SHOW=1 时把几幅画面打印出来。
ROOT=$(cd "$(dirname "$0")/.." && pwd); I=asktest$$; O=asktest$$o
TMP=$(mktemp -d)
export QUOTA_SIDEBAR_STATE=$TMP/state QUOTA_SIDEBAR_RUN=$TMP/run TMUX_CLAUDE_DIR=$TMP/c TMUX_CODEX_STATE_DIR=$TMP/x TMUX_AGY_STATE_DIR=$TMP/a
export QUOTA_SIDEBAR_SESSIONS=$TMP/sessions QUOTA_SIDEBAR_LOCALTIME=/usr/share/zoneinfo/Etc/UTC TK_STATE_DIR=$TMP/tk
export QUOTA_SIDEBAR_NO_MARKS=1 PYTHONDONTWRITEBYTECODE=1 FAKE=$TMP
unset TMUX TMUX_PANE QUOTA_SIDEBAR_TMUX TK_ASK QUOTA_SIDEBAR_CLAUDE_BIN
# 家目录也是假的,带假登录文件:侧栏画几个账号不取决于本机登录没登录 Codex,~/.local/bin 里的命令也找不到真的
export HOME=$TMP/home; mkdir -p "$HOME"/.codex "$HOME"/.codex-2; echo '{}' | tee "$HOME/.codex/auth.json" > "$HOME/.codex-2/auth.json"
mkdir -p "$TMP"/{state,run,c,x,a,tk,sessions,bin,proj}
T="tmux -L $I"; U="tmux -L $O -f /dev/null"
trap '$T kill-server 2>/dev/null; $U kill-server 2>/dev/null; sleep 0.2; rm -rf "$TMP" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$I" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$O"' EXIT
fail=0
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
wait_for() { for _ in $(seq 80); do [ "$(eval "$1" 2>/dev/null)" = "$2" ] && break; sleep 0.1; done; chk "$(eval "$1")" "$2" "$3"; }
show() { [ -z "${SHOW:-}" ] || { echo "------ $1"; eval "$2"; echo "------"; }; }

cat > "$TMP/bin/claude" <<'F'
#!/bin/sh
printf '%s|%s\n' "$PWD" "$*" >> "$FAKE/claude.log"
echo "假 claude $*"
exec sleep 300
F
cat > "$TMP/bin/tk-ask" <<'F'
#!/bin/sh
[ "$1" = drop ] || exit 0   # recap:没有小结
printf '%s\n' "$*" >> "$FAKE/tk-ask.log"
jq --arg id "$2" '.items |= map(select(.id != $id))' "$TK_STATE_DIR/asks.json" > "$TK_STATE_DIR/asks.tmp" && mv "$TK_STATE_DIR/asks.tmp" "$TK_STATE_DIR/asks.json"
F
chmod +x "$TMP"/bin/*
conf() { printf 'TIMEZONE=Asia/Shanghai\nSIDEBAR_PING=\nSIDEBAR_CLAUDE_BIN=%s\nSIDEBAR_TK_ASK=%s\n' "$TMP/bin/claude" "${1:-$TMP/bin/tk-ask}" > "$TMP/c/tmuxline.conf"; }
conf
NOW=$(date +%s)
echo "$NOW 31 $((NOW + 3000)) 85 $((NOW + 200000)) - - - - - -" > "$TMP/c/tmux-claude-usage-api.dat"
cat > "$TMP/conf" <<C
set -g base-index 1
setw -g pane-base-index 1
set -g mouse on
set -g @quota_sidebar_cmd "bash $ROOT/sidebar/quota-sidebar.sh"
source-file $ROOT/sidebar/quota-sidebar.conf
C
PATH="$TMP/bin:$PATH" $T -f "$TMP/conf" new-session -d -s A -n w1 -x 159 -y 41 -c "$TMP" "bash --norc"
$T new-window -d -t A: -n w2 -c "$TMP" "bash --norc"
$T new-window -d -t A:12 -n w12 -c "$TMP" "bash --norc"
$U new-session -d -s o -x 159 -y 41 "$T attach -t A"; $U set -g status off
sleep 0.5
client=$($T list-clients -F '#{client_name}')
key() { $U send-keys -t o "$@"; }
key C-b b; wait_for "$T list-panes -t A:w1 | wc -l" 2 "开侧栏"
bar=$($T list-panes -t A:w1 -F '#{?@quota_sidebar_pane,#{pane_id},}' | tr -d '\n')
box() { $T capture-pane -p "$@" -t "$bar"; }; side() { box | sed 's/^[│├╭╰]//; s/[│┤╮╯]$//'; }
title() { box | grep '会话' | head -n1; }
todo() { side | sed '1,/^──── 会话/d' | sed 's/  *$//; /^─*$/d' | tr -s ' ' | tr '\n' '|'; }
ses() { # $1=窗口名 $2=状态 $3=等什么 $4=几秒前;会话号就是窗口名
  local pid pane wid; read -r pid pane wid < <($T list-panes -t "A:$1" -F '#{pane_pid} #{pane_id} #{window_id}' | head -n1)
  printf '{"kind":"interactive","sessionId":"%s","tmux":"A:%s.%s","status":"%s","waitingFor":"%s","statusUpdatedAt":%s000,"promptedAt":1}' "$1" "$wid" "$pane" "$2" "$3" $(($(date +%s) - $4)) > "$TMP/sessions/$pid.json"
}
n1=$(printf '\U000f0ca0') n2=$(printf '\U000f0ca2')
# 一条待定:编号 类别 来源 会话号 问题 [别的字段 JSON]
ask() { jq -nc --arg id "$1" --arg c "$2" --arg s "$3" --arg sid "$4" --arg q "$5" --argjson at "$((NOW - 7200))" --argjson more "${6:-{\}}" \
  '{id:$id,class:$c,source:$s,session_id:(if $sid=="" then null else $sid end),question:$q,suggest:"删",if_silent:"一直等",asked_at:$at,due_at:null,pane_id:null,label:"项目 A",cwd:null,url:null} + $more'; }
put() { printf '%s\n' "$@" | jq -sc '{schema:1,updated_at:1,items:.}' > "$TMP/tk/asks.tmp"; mv "$TMP/tk/asks.tmp" "$TMP/tk/asks.json"; }
query() { bash "$ROOT/sidebar/quota-sidebar.sh" asks 2>&1; }
plain() { echo "├──── 会话 ────┤"; }

# ---- 没有待定 ----
ses w2 idle "" 60; ses w12 idle "" 60
wait_for "side | grep -c '^$n2  w2  *1m\$'" 1 "没有 asks.json:对话照旧,编号后面是空格"
chk "$(title)" "$(plain)" "没有待定:标题照旧"
chk "$(box | grep -c '[¹²³⁴⁵⁶⁷⁸⁹⁺?!]')" 0 "没有待定:一个角标也没有"
chk "$(query | tail -n1)" "共0件" "asks:没有"
put; wait_for "cat $TMP/run/asks-title" "" "items 为空:同没有"; chk "$(title)" "$(plain)" "空单子:标题照旧"

# ---- 窗口开着 ----
put "$(ask a1 wait session w2 '旧数据删不删?')"
wait_for "side | grep -c '^$n2¹ w2 '" 1 "窗口开着:编号后面那一格是 ¹"
chk "$(box -e | grep -a 'w2' | grep -ac $'38;2;243;139;168m¹')" 1 "角标是红色"
chk "$(title)" "$(plain)" "窗口开着的不记在标题上"
put "$(ask a0 wait session w2 x)" "$(ask a1 due session w2 x '{"due_at":2000000000}')" "$(ask a2 unclear session w2 y)"; wait_for "side | grep -c '^$n2² w2 '" 1 "wait、due 两条加没说清的一条:²"
put "$(ask a1 wait session w2 x)" "$(ask a2 unclear session w2 y)"; wait_for "side | grep -c '^$n2¹ w2 '" 1 "明确的一条加没说清的一条:¹(没说清的不计数)"
put "$(ask a2 unclear session w2 y)"; wait_for "side | grep -c '^$n2? w2 '" 1 "只有没说清的:?"
chk "$(box -e | grep -a 'w2' | grep -ac $'38;2;127;132;156m?')" 1 "? 是灰色"
many=(); for i in $(seq 11); do many+=("$(ask "m$i" wait session w2 "第 $i 件")"); done
put "${many[@]}"; wait_for "side | grep -c '^$n2⁺ w2 '" 1 "10 条以上:⁺,还是一格"
chk "$(box | sed 1d | grep -vc '^[│├].*[│┤]$')" 0 "宽度不变,右边框每行都在"
put "$(ask a1 wait session w12 x)"; wait_for "side | grep -c '^12¹w12 '" 1 "两位数窗口号:角标在号后面"
chk "$(side | grep -c "^$n2  w2 ")" 1 "两位数时别的名字照样对齐"
show "窗口 2 有两条、窗口 12 一条" 'put "$(ask a1 wait session w2 x)" "$(ask a2 wait session w2 y)" "$(ask a3 wait session w12 z)" "$(ask g1 wait session gone 关了的)"; sleep 5; box'

# ---- 窗口已关、Issue、回看 ----
put "$(ask a1 wait session gone x)"; wait_for "title; side | grep -c '^$n2  w2 '" $'├──── 会话 ¹ ──┤\n1' "窗口已关:数字在标题旁,窗口编号上不带"
chk "$(box -e | grep -a '会话' | grep -ac $'38;2;243;139;168m¹')" 1 "标题旁的数字是红色"
put "$(ask a1 wait issue w2 x)" "$(ask a2 wait recheck w2 y)" "$(ask a3 wait issue '' z)" "$(ask a4 wait recheck gone z)" "$(ask a5 unclear issue '' z)"
wait_for "title; side | grep -c '^$n2² w2 '" $'├──── 会话 ² ──┤\n1' "按会话开不开着分:开着的(回看、Issue)记在编号上,没会话号和已关的记在标题上,不重复计"
put "$(ask a1 unclear session gone x)"; wait_for title "├──── 会话 ? ──┤" "标题旁只有没说清的:?"
rm "$TMP"/sessions/*; put "$(ask a1 wait session gone x)"; wait_for "title; side | grep -c '^Claude'" $'├──── 会话 ¹ ──┤\n1' "一个对话都没有:标题单独一行照样显示"
put; wait_for "box | grep -c '会话'" 0 "销掉后整块消失"
ses w2 idle "" 60; ses w12 idle "" 60

# ---- 另一种画法:编号变红、数字放名字后面 ----
put "$(ask a1 wait session w2 x)" "$(ask a2 unclear session w12 y)"; wait_for "side | grep -c '^$n2¹ w2 '" 1 "默认画法"
echo SIDEBAR_ASK_STYLE=name >> "$TMP/c/tmuxline.conf"
wait_for "side | grep -c '^$n2  w2¹  *1m\$'" 1 "name:编号后面那一格空着,数字在名字后面"
chk "$(box -e | grep -a w2 | grep -ac $'38;2;243;139;168m'"$n2") $(box -e | grep -a w2 | grep -ac $'38;2;243;139;168m¹')" "1 1" "name:编号和数字都是红的"
chk "$(side | grep -c '^12 w12? ') $(box -e | grep -a w12 | grep -ac $'38;2;243;139;168m')" "1 0" "name:只有没说清的,名字后面灰 ?,编号不变红"
chk "$(box | sed 1d | grep -vc '^[│├].*[│┤]$')" 0 "name:宽度不变"
show "name 写法" 'put "$(ask a1 wait session w2 x)" "$(ask a2 wait session w2 y)" "$(ask a3 wait session w12 z)" "$(ask g1 wait session gone q)"; sleep 5; box'
conf; wait_for "side | grep -c 'w2¹'" 0 "改回默认,几秒生效"
put "$(ask a1 wait session w2 x)"; wait_for "side | grep -c '^$n2¹ w2 '" 1 "默认画法照旧"
put; wait_for "side | grep -c '^$n2  w2 '; query | tail -n1" $'1\n共0件' "清空"

# ---- 不认识的新字段 ----
jq -n --argjson i "$(ask a1 wait session w2 x '{"asker":"x","tags":[1],"nested":{"a":null}}')" '{schema:1,updated_at:1,next_id:13,dismissed_urls:["https://e.invalid/1"],later:{a:1},items:[$i]}' > "$TMP/tk/asks.json"
wait_for "query | tail -n1; side | grep -c '^$n2¹ w2 '" $'共1件\n1' "顶层和条目里多了不认识的字段:照常"
chk "$(title)" "$(plain)" "没有当成坏文件"
put

# ---- 弹窗提问、等批准 ----
ses w2 waiting "input needed" 30; wait_for "side | grep -c '^$n2¹ w2 '" 1 "正在弹窗问:算一条"
put "$(ask a1 wait session w2 x)"; wait_for "side | grep -c '^$n2² w2 '" 1 "加上待定单里一条:²"
chk "$(query | grep -c '^- asking .* 窗口2 w2 | 在弹窗里问你')" 1 "asks 里也列着"
put; ses w2 idle "" 60

# ---- 没有 Claude 对话的窗口(Codex) ----
$T set -p -t A:w1.1 @codex_state wait ';' set -p -t A:w1.1 @codex_id cx-1
put "$(ask a1 wait session cx-1 x)"; wait_for "side | grep -c '^$n1¹ w1 '" 1 "Codex 开着的窗口:补列一行挂角标"
$T set -pu -t A:w1.1 @codex_state ';' set -pu -t A:w1.1 @codex_id; wait_for title "├──── 会话 ¹ ──┤" "Codex 不在了:记到标题"

# ---- 坏文件 ----
echo '{"schema":1,"items":[' > "$TMP/tk/asks.json"
wait_for "side | grep -c '^待定单读不出'" 1 "坏文件:侧栏红字写明,不当作空"
chk "$(title)" "├──── 会话 ! ──┤" "坏文件:标题旁 !"
chk "$(side | grep -c "^$n2  w2 ") $(side | grep -c '^Claude')" "1 1" "坏文件:别的照常"
query > "$TMP/q"; chk "$? $(tail -n1 "$TMP/q")" "1 待定单读不出,上面可能不全" "asks:坏文件退出码 1"
show "坏文件" box
echo '{"schema":2,"items":[]}' > "$TMP/tk/asks.json"; sleep 2.5; chk "$(title)" "├──── 会话 ! ──┤" "不认识的格式版本:按读不出"
put "$(ask a1 wait session w2 x)" '{"id":"-rf","class":"wait","source":"session","asked_at":1}' '7'
wait_for "side | grep -c '^待定单有坏条目'" 1 "坏条目:写明"
wait_for "side | grep -c '^$n2¹ w2 '" 1 "好的条目照常"
put; wait_for "cat $TMP/run/asks-title" "" "修好后提示消失"

# ---- 别处写来的字只当数据 ----
evil=$'甲\e[31m乙\a#{pane_id}#(touch '"$TMP"$'/pwned)##[fg=red]丙\n丁 #120'
put "$(ask a1 wait session w2 "$evil" "$(jq -nc --arg v "$evil" '{label:$v,suggest:$v,if_silent:$v}')")"
sleep 2.5
chk "$(query | head -n1 | grep -c $'\e\|\a\|#{\|#(\|#\[')" 0 "asks:控制字符和 tmux 格式符都去掉了"
chk "$(query | head -n1 | grep -c '丙 丁 #120')" 1 "asks:换行当空格,普通的 # 留着"

# ---- 浮窗:列出 ----
screen() { $U capture-pane -p "$@" -t o; }
has() { screen | grep -c -- "$1"; }
up() { wait_for "has 'q 关闭'" 1 "${1:-打开浮窗}"; }
down() { wait_for "has 'q 关闭'" 0 "${1:-浮窗关了}"; }
popup() { key C-b y; up "Ctrl-a y 打开浮窗"; }
popup
chk "$(has '甲.31m乙{pane_id}' | grep -vc '^0')" 1 "浮窗里是净化过的文字"
chk "$([ -e "$TMP/pwned" ] && echo 有 || echo 无)" 无 "文字里的 #() 没被执行"
key q; down "q 关闭"
due=$((NOW + 3600))
put "$(ask u1 unclear session w2 像在问的事)" "$(ask d1 due session gone 到点做的事 "{\"due_at\":$due}")" \
    "$(ask a2 wait session w12 十二号的事 "{\"asked_at\":$((NOW - 100))}")" "$(ask a1 wait session w2 旧数据删不删)"
popup
order() { screen | grep -oE '(a1|a2|d1|u1) ' | tr -d '\n '; }
chk "$(order)" "a1a2d1u1" "排序:wait(按提问先后)、due、unclear"
chk "$(screen | grep -c '▶ 1 a1   项目 A  旧数据删不删.*会话 · 2h')" 1 "第一行:编号、来源名、问题、来源类型、等了多久"
chk "$(screen | grep -c '建议 删 · 不答 一直等')" 4 "第二行:建议和不答会怎样"
chk "$(screen | grep -c "$(TZ=Asia/Shanghai date -d @$(((due + 30) / 60 * 60)) '+%m-%d %H:%M') UTC+8 按建议做")" 1 "到点默认写时刻"
chk "$(screen -e | grep -a '按建议做' | grep -ac '38;2;228;179;94m') $(screen -e | grep -a '建议 删' | head -n1 | grep -ac '38;2;166;201;139m')" "1 1" "到点黄色、建议绿色"
chk "$(screen | grep -c '会话(已关)') $(screen | grep -c '像在问,没说清')" "1 1" "已关、没说清写出来"
show "浮窗" screen
put "$(ask a1 wait session w2 旧数据删不删)"; wait_for "has 十二号的事" 0 "开着时跟着单子更新"
put "$(ask a1 wait session w2 旧数据删不删)" "$(ask a2 wait session w12 十二号的事 "{\"asked_at\":$((NOW - 100))}")"
wait_for "has 十二号的事" 1 "新增的也出现"

# ---- 会话小结 ----
cat > "$TMP/bin/tk-recap" <<'F'
#!/bin/sh
[ "$1" = recap ] || exit 2
echo "$2" >> "$FAKE/recap.log"
case $2 in
  r1) printf '{"text":"在改\\u001b[31m迁移脚本#{pane_id},跑到第三步","at":%s}\n' $(($(date +%s) - 300)) ;;
  r2) printf '{"text":"提问之前写的小结","at":1000}\n' ;;
  r3) exec sleep 30 ;;
  r4) echo 不是JSON ;;
esac
F
chmod +x "$TMP/bin/tk-recap"; conf "$TMP/bin/tk-recap"
key q; down
put "$(ask r1 wait session w2 一)" "$(ask r2 wait session w2 二)" "$(ask r3 wait session w2 三)" "$(ask r4 wait session w2 四)" "$(ask r5 wait session w2 五)"
popup
wait_for "has '那边在做什么(5 分钟前的小结):在改\[31m迁移脚本{pane_id}'" 1 "选中条目下面显示小结,文字同样净化"
chk "$(has '提问前')" 0 "提问之后的小结不标"
show "浮窗里的会话小结" screen
key Down; wait_for "has '小结,提问前):提问之前写的小结'" 1 "早于提问的标「提问前」"
key Down; key Down; wait_for "screen | grep -c '▶ 4 r4'" 1 "取不到(卡住的那条)不挡切换"
chk "$(has 那边在做什么)" 0 "输出认不出:不显示这一行"
key Down; wait_for "screen | grep -c '▶ 5 r5'" 1 "继续能选"; chk "$(has 那边在做什么)" 0 "没有小结:不显示"
key Up; key Up; key Up; key Up; wait_for "has '5 分钟前的小结'" 1 "选回来还在"
sleep 2.5; chk "$(sort "$TMP/recap.log" | tr '\n' ' ')" "r1 r2 r3 r4 r5 " "同一条只取一次(单子每 2 秒重读也不再取)"
key q; down; conf
put "$(ask a1 wait session w2 旧数据删不删)" "$(ask a2 wait session w12 十二号的事 "{\"asked_at\":$((NOW - 100))}")"
popup

# ---- 跳转 ----
at() { $T display -p -c "$client" '#{window_name}'; }
key Down; wait_for "screen | grep -c '▶ 2 a2'" 1 "↓ 选下一条"
key Up; wait_for "screen | grep -c '▶ 1 a1'" 1 "↑ 选上一条"
key Down; key Enter; wait_for at w12 "回车:切到那个窗口"; down
$T select-window -t A:w1; popup; key 1; wait_for at w2 "数字:打开第几条"; down
$T select-window -t A:w1

# ---- 恢复已关的会话 ----
odd="$TMP/proj/#(touch pwned2)#{pane_id} x;"; mkdir -p "$odd"
put "$(ask g1 wait session gone-1 关了的事 "$(jq -nc --arg d "$odd" '{cwd:$d}')")"
before=$($T list-windows -t A | wc -l)
popup; key Enter; down
wait_for "cat $TMP/claude.log" "$odd|--resume gone-1" "新窗口、原目录里 claude --resume <会话号>(目录名带 # 和分号也照原样)"
chk "$($T list-windows -t A | wc -l)" $((before + 1)) "开了一个新窗口"
new=$($T display -p -c "$client" '#{window_id}'); chk "$($T display -p -t "$new" '#{pane_current_path}')" "$odd" "并且切过去了"
chk "$(find "$TMP" -name 'pwned*' -type f | wc -l)" 0 "目录名里的 #() 没被执行"
$T select-window -t A:w1; popup; key Enter; down
sleep 0.5; chk "$($T list-windows -t A | wc -l) $(wc -l < "$TMP/claude.log") $($T display -p -c "$client" '#{window_id}')" "$((before + 1)) 1 $new" "再回车一次:切到刚开的,不重复恢复"
$T kill-window -t "$new"
# 别处还开着:不重复恢复
$T new-session -d -s side "sleep 300"; other=$($T display -p -t side: '#{pane_pid}')
echo "{\"sessionId\":\"gone-1\"}" > "$TMP/sessions/$other.json"
popup; key Enter; wait_for "has '不重复恢复'" 1 "别处还开着:不恢复,写明"; key q; down
rm "$TMP/sessions/$other.json"; $T kill-session -t side
put "$(ask g2 wait session gone-2 目录没了 '{"cwd":"/nonexistent/x"}')"
popup; key Enter; wait_for "has '原来的目录不在了'" 1 "目录没了:不换地方恢复,写明"; key q; down
printf 'TIMEZONE=Asia/Shanghai\nSIDEBAR_PING=\nSIDEBAR_CLAUDE_BIN=/nonexistent/claude\n' > "$TMP/c/tmuxline.conf"
put "$(ask g3 wait session gone-3 没有命令 "$(jq -nc --arg d "$TMP/proj" '{cwd:$d}')")"
popup; key Enter; wait_for "has '指定的 claude 不能执行'" 1 "claude 找不到:写明"; key q; down
chk "$(wc -l < "$TMP/claude.log")" 1 "这几种都没有启动 claude"
conf

# ---- Issue:链接,可新开会话 ----
put "$(ask i1 wait issue '' 看看这个 '{"url":"https://github.com/o/r/issues/120"}')"
popup; key Enter; wait_for "has 'https://github.com/o/r/issues/120'" 1 "Issue:显示链接"
chk "$(has 'n 新开会话')" 1 "可以新开会话"
key q; wait_for "has '↑↓ 选'" 1 "q 回到列表"
key Enter; wait_for "has 'n 新开会话'" 1 "再进去"; key n; down
wait_for "tail -n1 $TMP/claude.log" "$HOME|" "新开会话:不带参数,没给目录就在家目录"
$T kill-window -t "$($T display -p -c "$client" '#{window_id}')"; $T select-window -t A:w1

# ---- 划掉 ----
put "$(ask a1 wait session w2 第一件)" "$(ask a2 wait session w2 第二件)"
ses w12 waiting "permission prompt" 10
popup
key d; wait_for "has '再按一次 d 划掉 a1'" 1 "d 一次:只提示"
key Down; key Up; key d; wait_for "has '再按一次 d 划掉 a1'" 1 "中间按了别的键:重新数"
chk "$([ -e "$TMP/tk-ask.log" ] && echo 调过 || echo 没调)" 没调 "还没调 tk-ask"
sleep 0.3; key d; wait_for "cat $TMP/tk-ask.log" "drop a1 --reason 在浮窗里划掉" "d 两次:tk-ask drop a1,带原因(在会话环境里不带会被拒)"
wait_for "has 第一件" 0 "划掉的从列表里没了"; chk "$(has '已划掉 a1')" 1 "写明划掉了"
key Down; key d; wait_for "has '这条不能划'" 1 "等批准的会话不能划"
key Up; conf /nonexistent/tk-ask; key q; down; popup
wait_for "has '看不了小结、划不了:指定的 tk-ask 不能执行'" 1 "找不到 tk-ask:不按键就写明原因"
chk "$(has '在 ~/.local/bin 建链接,或在 tmuxline.conf 写 SIDEBAR_TK_ASK')" 1 "并写怎么办"
dd() { key d; sleep 0.3; key d; }   # 真人按两下
dd; wait_for "has '没有划掉;在 ~/.local/bin'" 1 "找不到 tk-ask:按 d d 说明没划掉"
chk "$(jq '.items|length' "$TMP/tk/asks.json") $(wc -l < "$TMP/tk-ask.log")" "1 1" "没有直接改文件"
key q; down; conf
printf '#!/bin/sh\necho 没有这个编号 >&2\nexit 3\n' > "$TMP/bin/tk-bad"; chmod +x "$TMP/bin/tk-bad"; conf "$TMP/bin/tk-bad"
popup; dd; wait_for "has '没划掉(3):没有这个编号'" 1 "tk-ask 失败:写明原因"; key q; down; conf

# ---- 划掉防连发 ----
six() { local i out=(); for i in 1 2 3 4 5 6; do out+=("$(ask "h$i" wait session w2 "连发 $i")"); done; put "${out[@]}"; }
left_items() { jq -c '[.items[].id]' "$TMP/tk/asks.json"; }
: > "$TMP/tk-ask.log"; six; popup
key d; sleep 0.5; for _ in $(seq 30); do key d; sleep 0.03; done; sleep 1   # 按住约 1.5 秒:先停半秒,再每 30 毫秒一下
chk "$(left_items) $(wc -l < "$TMP/tk-ask.log")" '["h1","h2","h3","h4","h5","h6"] 0' "按住 d 不放:一条也没划掉"
sleep 0.5; dd; wait_for left_items '["h2","h3","h4","h5","h6"]' "松开后按两次:划掉一条"
wait_for "has '已划掉 h1'" 1 "画面也跟上了"   # 划掉返回、重画之前敲的键会被丢掉,等画面出来再按
key q; down
printf '#!/bin/sh\n[ "$1" = drop ] || exit 0\nsleep 1.5\nexec %s "$@"\n' "$TMP/bin/tk-ask" > "$TMP/bin/tk-slow"; chmod +x "$TMP/bin/tk-slow"; conf "$TMP/bin/tk-slow"
: > "$TMP/tk-ask.log"; six; popup
dd; sleep 0.3; dd; sleep 0.3; dd   # 第一次划掉还在跑,人等不及又按了两轮
sleep 4; chk "$(left_items) $(wc -l < "$TMP/tk-ask.log")" '["h2","h3","h4","h5","h6"] 1' "tk-ask 慢时重按 d d:只划掉一条"
chk "$(has '已划掉 h1') $(has '再按一次 d')" "1 0" "下一条也没有被预先按过一次"
dd; wait_for left_items '["h3","h4","h5","h6"]' "重画之后照常可以接着划"
wait_for "has '已划掉 h2'" 1 "画面跟上了"
key q; down; conf

# ---- 单子在浮窗开着时变了 ----
put "$(ask a1 wait session w2 第一件)" "$(ask a2 wait session w12 第二件 "{\"asked_at\":$((NOW - 100))}")"
$T select-window -t A:w1; : > "$TMP/tk-ask.log"; popup
key d; wait_for "has '再按一次 d 划掉 a1'" 1 "对 a1 按了一次"
put "$(ask a2 wait session w12 第二件 "{\"asked_at\":$((NOW - 100))}")"; wait_for "has 第一件" 0 "a1 在别处销了"
sleep 0.3; key d; wait_for "has '再按一次 d 划掉 a2'" 1 "第二下 d 对的是另一条:重新数"
sleep 0.5; chk "$(wc -l < "$TMP/tk-ask.log")" 0 "没有划掉 a2"
key q; down
put "$(ask a1 wait session w2 第一件)" "$(ask a2 wait session w12 第二件 "{\"asked_at\":$((NOW - 100))}")"; popup
key Down; wait_for "screen | grep -c '▶ 2 a2'" 1 "选中第二条"
put "$(ask a0 wait session w2 插队的 "{\"asked_at\":$((NOW - 9000))}")" "$(ask a1 wait session w2 第一件)" "$(ask a2 wait session w12 第二件 "{\"asked_at\":$((NOW - 100))}")"
wait_for "screen | grep -c '▶ 3 a2'" 1 "前面插进一条:选中项跟着原来那条走"
sleep 2; put "$(ask a0 wait session w2 插队的)"; key Enter
wait_for "has '这条刚刚没了'" 1 "回车时选中的那条没了:只提示"
sleep 0.5; chk "$(has 'q 关闭') $(at)" "1 w1" "没有打开顶上来的那条"
key Up; wait_for "has '这条刚刚没了'" 0 "按别的键提示消失"
sleep 2; put "$(ask a1 wait session w2 第一件)"; wait_for "has 插队的" 0 "选中的又没了(单子自己刷新掉的)"; key Enter
wait_for "has '这条刚刚没了'" 1 "刚刷新掉就回车:同样只提示"; chk "$(at)" w1 "没有切走"
sleep 2; key Enter; down "过一会儿看清了再回车:照常打开"; wait_for at w2 "打开的是眼前这条"
$T select-window -t A:w1

# ---- 问不到 tmux 时不恢复 ----
put "$(ask g1 wait session gone-9 问不到 "$(jq -nc --arg d "$TMP/proj" '{cwd:$d}')")"
chk "$(QUOTA_SIDEBAR_TMUX="$TMP/nosuch,1" python3 - "$ROOT/sidebar/quota-sidebar-popup.py" <<'P'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("p", sys.argv[1]); p = importlib.util.module_from_spec(spec); spec.loader.exec_module(p)
popup = p.Popup("none"); popup.reload()
print(popup.ok, popup.resume(popup.entries[0]), popup.message)
P
)" "False False 问不到 tmux,不知道它是不是还开着,先不恢复" "问不到 tmux:不恢复,写明"

# ---- Codex 退出后只剩会话号 ----
$T set -p -t A:w1.1 @codex_id cx-2
put "$(ask a1 wait session cx-2 x)"; wait_for "title; side | grep -c '¹ w1 '" $'├──── 会话 ¹ ──┤\n0' "只剩会话号、没有 Codex 状态:不算开着,记在标题上"
$T set -pu -t A:w1.1 @codex_id

# ---- 点「会话」标题 ----
click() { key -l "$(printf '\033[<0;%s;%sM\033[<0;%s;%sm' "$1" "$2" "$1" "$2")"; }
left=$($T display -p -t "$bar" '#{pane_left}')
wait_for "$T display -p -t $bar '#{@quota_sidebar_ask_row}' | grep -c '^[0-9]'" 1 "侧栏记下标题在第几行"
row=$($T display -p -t "$bar" '#{@quota_sidebar_ask_row}')
chk "$(box | sed -n "$((row + 1))p" | grep -c 会话)" 1 "记的行号对得上"
sleep 0.6; click $((left + 7)) $((row + 1)); up "点标题打开浮窗"; key Escape; down "Esc 关闭"
sleep 0.6; click $((left + 7)) $((row + 3)); sleep 0.8; chk "$(has 'q 关闭') $($T display -p -t A:w1 '#{pane_index}')" "0 1" "点侧栏别处:不开浮窗,光标不停在侧栏"
$T split-window -d -h -t A:w1.1 "sleep 300"; sleep 0.8
p2=$($T display -p -t A:w1.2 '#{pane_left}'); click $((p2 + 3)) 5; wait_for "$T display -p -t A:w1 '#{pane_index}'" 2 "别的分屏单击照旧能选中"
$T kill-pane -t A:w1.2

# ---- 变矮:对话只剩编号时角标还在 ----
for w in w1 w2; do ses $w idle "" 60; done; ses w12 idle "" 60
put "$(ask a1 wait session w2 x)" "$(ask a2 wait session w12 y)" "$(ask g1 wait session gone z)"
$U resize-window -t o -x 159 -y 17
wait_for "side | grep -c '$n2¹12¹'" 1 "只剩编号:角标还在编号后面"
chk "$(title)" "├──── 会话 ¹ ──┤" "矮屏:标题旁的数字还在"
show "矮屏" box
for h in 16 15 14 13 12 11 10; do   # 一行行压矮,直到对话那行放不下
  $U resize-window -t o -x 159 -y $h; sleep 1.5; [ "$(side | grep -c '12¹')" = 0 ] && break
done
chk "$(side | grep -c '12¹')" 0 "再矮:对话整块去掉了"
chk "$(title)" "├──── 会话 ¹ ──┤" "对话去掉后标题和它的角标还在"
$U resize-window -t o -x 159 -y 41

# ---- 窄屏 ----
$U resize-window -t o -x 60 -y 30; wait_for "$T list-panes -t A:w1 | wc -l" 1 "窄屏:侧栏收起"
put "$(ask a1 wait session w2 "很长很长的问题很长很长的问题很长很长的问题很长很长的问题很长很长的问题结尾在这")"
popup
chk "$(has '会话 · 2h') $(has '很长.*…')" "1 1" "窄屏:问题截短,来源和时长还在"
chk "$(has '结尾在这')" 1 "选中的那条下面写全"
show "窄屏浮窗(60 列)" screen
key q; down

# ---- 排版:十来个窗口都带角标时不超宽 ----
chk "$(python3 - "$ROOT/sidebar/quota-sidebar-collect.py" <<'P'
import importlib.util, re, sys
spec = importlib.util.spec_from_file_location("q", sys.argv[1]); q = importlib.util.module_from_spec(spec); spec.loader.exec_module(q)
table = {f"@{i}": q.Window(str(i), "很长的窗口名字啊啊啊", "s", i) for i in range(1, 16)}
talks = [q.Talk("claude", str(i), f"@{i}", f"%{i}", "working", 1000, False, 0, "\u00b9", "", "", shells=2) for i in range(1, 16)]
plain = lambda s: re.sub(r"\033\[[0-9;]*m", "", s)
assert q.Attention.lines(table, talks, 2000) == q.Attention.lines(table, talks, 2000, {}, None)
for style in ("cell", "name"):
    for marked in ([], list(range(1, 16)), [7]):
        todo, small = q.Attention.lines(table, talks, 2000, {f"@{i}": ("\u00b2", False, 1000) for i in marked}, None, style)
        assert all(q.width(line) == q.W for _, line in todo), (style, marked)
        assert all(q.width(line) <= q.W for _, line in small), (style, marked)
for marked in ([], list(range(1, 16)), list(range(1, 16, 2)), [7]):
    todo, small = q.Attention.lines(table, talks, 2000, {f"@{i}": ("\u00b2", False, 1000) for i in marked}, None)
    assert all(q.width(line) == q.W for _, line in todo), marked
    assert all(q.width(line) <= q.W for _, line in small), (marked, [q.width(x) for _, x in small])
    assert sum(plain(line).count("\u00b2") for _, line in small) == len(marked), marked
    for blink, line in small:   # 要闪的那一格还对得上编号
        for cell in [x for x in blink.split(",") if x != "-"]:
            col, on, _ = cell.split(":")
            text = plain(line); at = next(i for i in range(len(text)) if q.width(text[:i]) == int(col) - 2)
            assert text[at:].startswith(plain(on)), (marked, col, text)
print("OK")
P
)" OK "带角标的精简行不超宽、闪的位置对"
chk "$(cat "$TMP/run/error.log" 2>/dev/null)" "" "后台没有报错"
exit $fail
