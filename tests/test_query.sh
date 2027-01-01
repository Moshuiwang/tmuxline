#!/bin/bash
# 给 AI 的短查询测试(2026-12-24):喂一份写好的 status.json,看 quota / talks / host 的文字、退出码;再看 tmux 不在时不说成「没人在等」。
ROOT=$(cd "$(dirname "$0")/.." && pwd); TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT; fail=0
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
export QUOTA_SIDEBAR_RUN=$TMP
q() { local o; o=$(bash "$ROOT/sidebar/quota-sidebar.sh" "$@" 2>&1); echo "$o|$?" | tr '\n' '/' | sed 's#/$##'; }
w() { printf '{"agent":"%s","state":"%s","needs_you":%s,"seen":%s,"asked":%s,"seconds":%s,"subagents":%s,"label":"%s","window_name":"%s","pane_id":"%%%s","title":"标题%s","cwd":"/d","session_id":%s}' "$@"; }
put() { cat > "$TMP/status.json" <<J
{"accounts":[{"id":"claude","updated_at":1,"age_seconds":9000,"stale":true,"limits":[{"id":"5h","reset_passed":false,"remaining_percent":88,"resets_in_seconds":7800,"resets_at_text":"12-27 02:00 UTC+8"},{"id":"7d","reset_passed":true,"remaining_percent":null,"resets_in_seconds":null}]},
 {"id":"agy","updated_at":null,"age_seconds":null,"stale":true,"limits":[]},{"id":"codex","updated_at":1,"age_seconds":1,"stale":false,"limits":[{"id":"5h","reset_passed":false,"not_started":true,"remaining_percent":100,"resets_in_seconds":null}]}],
 "windows":$1,"claude_sessions":$2,"host":{"cpu_percent":5,"memory_percent":40,"io_wait_percent":null,"disk_percent":55,"temperature_c":null},
 "network":[{"name":"CF","ok":true,"ms":4,"success_percent":100,"via":null},{"name":"BJ","ok":false,"ms":null,"success_percent":0,"via":"tailscale_relay"}]}
J
}
put "[$(w claude your_turn true false true 840 0 7 'a b' 1 甲 '"s1"'),$(w claude working false true true 5 2 8 x 2 乙 '"s2"'),$(w claude your_turn false true false 90 0 9 y 3 丙 '"s3"'),$(w codex your_turn true null true null 0 Ma z 4 丁 null)]" '{"files":4,"parsed":3}'
chk "$(q quota)" "claude(旧数据,2h30m前): 5h 剩88% 2h10m后重置(12-27 02:00 UTC+8); 7d 过了重置时刻,用量未知/agy: 没有数据/codex: 5h 剩100% 没开始计时|0" "额度:旧数据、过了重置、没有数据都说清"
chk "$(q quota agy)" "agy: 没有数据|0" "只看一个账号"
chk "$(q quota nope)" "没有这个账号:nope|1" "账号写错:报错"
chk "$(q talks)" "7 your_turn 没看过 14m %1 a b/Ma your_turn ? %4 codex z/共4个: 等人2 在干活1 后台0/注意: 有1个对话没读懂,没列出来|0" "只列等人的,没读懂的要提醒"
chk "$(q talks all | cut -d/ -f2,3)" "8 working 5s %2 子代理2 x/9 new 1m %3 y" "全部:在干活的、刚打开的"
chk "$(q talks 7)" "7 your_turn 没看过 14m %1 a b/标题: 标题甲/目录: /d/会话: s1/注意: 有1个对话没读懂,没列出来|0" "只看一个,带标题和目录"
chk "$(q talks 99)" "没有这个对话:99|1" "编号写错:报错"
chk "$(q host)" "处理器5% 内存40% 等硬盘? 硬盘已用55% ?°C/网络: BJ 断(通0%)(中转); CF 4ms|0" "机器和网络,不知道的写 ?"
sed -i 's/"temperature_c":null/"temperature_c":50,"disk2_busy_percent":7,"disk2_percent":20/' "$TMP/status.json"; chk "$(q host | cut -d/ -f1)" "处理器5% 内存40% 等硬盘? 硬盘已用55% 第二块硬盘忙7% 已用20% 50°C" "有第二块硬盘"
put "[]" '{"files":0,"parsed":0}'; chk "$(q talks) $(q talks all)" "共0个: 等人0 在干活0 后台0|0 |0" "一个对话都没有"
put null null; chk "$(q talks)" "问不到 tmux,不知道有没有人在等|1" "问不到 tmux:报错,不说成没人在等"
echo '{bad' > "$TMP/status.json"; chk "$(q talks | grep -c '|0')$(q quota | grep -c '|0')" "00" "内容坏了:退出码不是 0"
chk "$(q --help | grep -c '|0')$(q nosuch | grep -c '|2')" "11" "帮助和写错命令的退出码"
rm "$TMP/status.json"; chk "$(TMUX=/nosuch,1,0 bash "$ROOT/sidebar/quota-sidebar.sh" status | jq -c '[.windows,.claude_sessions]')" "[null,null]" "现算时 tmux 不在:写 null"
exit $fail
