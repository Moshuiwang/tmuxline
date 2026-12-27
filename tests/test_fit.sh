#!/bin/bash
# 侧栏放不下时的取舍(2026-12-24):只取 quota-sidebar.sh 里的 fit 来跑,不开 tmux。
ROOT=$(cd "$(dirname "$0")/.." && pwd); fail=0
eval "$(sed -n '/^fit() {/,/^}/p' "$ROOT/sidebar/quota-sidebar.sh")"
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
# 服务器 5 行(精简 2)、四个账号、9 个对话(精简 2 行):和 tz 现在一样。t 标尺 p 去掉重置时间后的那行
L=(头 ── 机1 机2 网1 网2 网3); for a in 甲 乙 丙 丁; do L+=("$a" "$a数1" "$a数2"); [ $a = 甲 ] && L+=("$a尺0"); L+=("$a尺1" "$a尺2" "$a平"); done
for i in 1 2 3 4 5 6 7 8 9; do L+=("$([ $i = 3 ] && echo 2:X:Y || echo -) 话$i"); done; L+=("6:X:Y,10:X:Y 编1" "- 编2"); nm=5; ns=2; na=9; nc=2; sizes=(6/3/2 5/3/2 5/3/2 5/3/2)
kinds() { rows=$1; fit; local o="" x p=; for x in "${V[@]}"; do x=$(sed 's/^──//; s/[0-9]//g; s/^[甲乙丙丁]\(.\)/\1/; s/^[甲乙丙丁]$/名/' <<< "$x"); [ "$x" = "$p" ] || o+="$x "; p=$x; done; echo "${#V[@]}行 $o"; }
full="名 数 尺 名 数 尺 名 数 尺 名 数 尺"
chk "$(kinds 40)" "37行 机 网 额度 $full 会话 话 " "放得下:全部显示"
chk "$(kinds 37)" "37行 机 网 额度 $full 会话 话 " "正好放满:全部显示"
chk "$(kinds 36)" "30行 机 网 额度 $full 会话 编 " "差一行:会话只剩编号"
chk "$(kinds 30)" "30行 机 网 额度 $full 会话 编 " "会话精简正好放满"
chk "$(kinds 29)" "21行 机 网 额度 名 数 名 数 名 数 名 数 会话 编 " "再矮:额度一起去掉标尺"
chk "$(kinds 20)" "17行 机 网 额度 名 平 名 平 名 平 名 平 会话 编 " "再矮:额度去掉重置时间,百分比排成一行"
chk "$(kinds 16)" "14行 机 额度 名 平 名 平 名 平 名 平 会话 编 " "再矮:服务器去掉网络"
chk "$(kinds 13)" "11行 机 额度 名 平 名 平 名 平 名 平 " "都精简完还不够:去掉会话"
chk "$(kinds 10)" "9行 机 额度 名 平 名 平 名 平 " "再矮:从最后一个账号起去掉"
chk "$(kinds 4) $(kinds 1)" "2行 机  1行 机 " "最后只剩服务器"
rows=40; fit; chk "${blink[*]}" "$((${#V[@]} - 9 + 2 + 2));2:X:Y" "闪的是哪一格"
rows=30; fit; chk "${blink[*]}" "30;6:X:Y 30;10:X:Y" "精简后闪哪几格"
na=1; nc=1; L=("${L[@]:0:7+25}" "- 话1" "- 编1"); chk "$(kinds 28)" "20行 机 网 额度 名 数 名 数 名 数 名 数 会话 话 " "只有一个会话:换成编号省不出地方,照写名字"
# 侧栏下边框:16 格,本机时间和时区,不看 TIMEZONE
eval "$(sed -n '/^foot() {/,/^}/p' "$ROOT/sidebar/quota-sidebar.sh")"
for z in "Etc/UTC|╰── H UTC ─╯" "Asia/Shanghai|╰ H UTC+8 ─╯" "Pacific/Kiritimati|╰ H UTC+14 ╯" "America/Phoenix|╰ H UTC-7 ─╯" "Asia/Kolkata|╰ H +5:30 ─╯" "不存在|╰── H UTC ─╯"; do
  QUOTA_SIDEBAR_LOCALTIME=/usr/share/zoneinfo/${z%%|*}; out=$(foot | sed 's/#\[[^]]*\]//g')
  chk "$(sed 's/[0-9][0-9]:[0-9][0-9]/H/' <<< "$out") ${#out}" "${z#*|} 16" "下边框:${z%%|*}"
done
chk "$(QUOTA_SIDEBAR_LOCALTIME=/usr/share/zoneinfo/Asia/Shanghai foot clock | sed 's/#\[[^]]*\]//g; s/[0-9][0-9]:[0-9][0-9]/H/')" " H UTC+8 " "两行时只写时间,不画边框"
exit $fail
