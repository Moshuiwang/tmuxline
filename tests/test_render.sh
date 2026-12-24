#!/bin/bash
# 渲染器测试:用 TMUX_CLAUDE_DIR / TMUX_CODEX_STATE_DIR / TMUX_AGY_STATE_DIR / TMUX_CLAUDE_NOW 钩子,只看去掉颜色后的文字
ROOT=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail=0; D=$W/cd; C=$W/cx; A=$W/ag; mkdir -p "$D" "$C" "$A"
run() { TMUX_CLAUDE_DIR=$D TMUX_CODEX_STATE_DIR=$C TMUX_AGY_STATE_DIR=$A TMUX_CLAUDE_NOW=$NOW bash "$ROOT/claude/tmux-claude-usage.sh" "$1" | sed 's/#\[[^]]*\]//g; s/  */ /g; s/^ *//; s/ *$//'; }
chk() { if [ "$1" = "$2" ]; then echo "ok   $3 → $1"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
WEEK=604800; R=1790233200   # 周四 07:00 UTC
# 1 周初 2 小时(<1 天),无燃速无上周 → 不显示预测(与改前一致)
NOW=$((R-WEEK+7200)); echo "$NOW 8 $((NOW+3600)) 4 $R 3 $R - - - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 4% F 3% 周四 07:00" "周初无数据不预测"
# 2 周初 2 小时,有上周终值 110 → 4+110*0.988≈113
echo "$NOW 8 $((NOW+3600)) 4 $R 3 $R - 110 - 40" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 4% → 113% F 3% 周四 07:00" "周初用上周终值顶上"
# 3 周初 2 小时,上周终值 90,但 24h 燃速 200%/周 → 4+197.6=202 更高 → 204
echo "$NOW 8 $((NOW+3600)) 4 $R 3 $R 200 90 - 40" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 4% → 202% F 3% 周四 07:00" "周初冲刺按燃速报高"
# 4 周中(过了 50%),已用 60 → 周平均 120;燃速 20%/周 → 60+10=70 更低 → 120(停一天不塌)
NOW=$((R-WEEK/2)); echo "$NOW 8 $((NOW+3600)) 60 $R 3 $R 20 90 - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 60% → 120% F 3% 周四 07:00" "周中燃速低于周平均取周平均"
# 5 周中,燃速 150%/周 → 60+75=135 高于 120 → 135
echo "$NOW 8 $((NOW+3600)) 60 $R 3 $R 150 90 - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 60% → 135% F 3% 周四 07:00" "周中燃速高于周平均取燃速"
# 6 旧七列文件仍可读
echo "$NOW 8 $((NOW+3600)) 60 $R 3 $R" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 60% → 120% F 3% 周四 07:00" "旧七列文件兼容"
# 6b 预测恰好 100% 不显示,101% 以上才显示
echo "$NOW 8 $((NOW+3600)) 50 $R 3 $R" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 50% F 3% 周四 07:00" "预测 100% 不显示"
echo "$NOW 8 $((NOW+3600)) 51 $R 3 $R" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 51% → 102% F 3% 周四 07:00" "预测 102% 显示"
# 7 codex 七列:周初 2h,已用 2,上周 120 → 2+119=121;燃速 - ;5h 缺
NOW=$((R-WEEK+7200)); echo "$NOW - - 2 $R - 120" > $C/tmux-codex-usage.dat
chk "$(run codex)" "7d 2% → 121% 周四 07:00" "codex 周初上周终值"
# 8 codex 旧五列
echo "$NOW - - 2 $R" > $C/tmux-codex-usage.dat
chk "$(run codex)" "7d 2% 周四 07:00" "codex 旧五列兼容"
# 8a 过满 1 天才按平均节奏预测:差 1 秒不预测,满 1 天 20×7=140
NOW=$((R-WEEK+86399)); echo "$NOW - - 20 $R - 0" > $C/tmux-codex-usage.dat
chk "$(run codex)" "7d 20% 周四 07:00" "周窗口差 1 秒满 1 天:不按平均节奏预测"
NOW=$((R-WEEK+86400)); echo "$NOW - - 20 $R - 0" > $C/tmux-codex-usage.dat
chk "$(run codex)" "7d 20% → 140% 周四 07:00" "周窗口满 1 天:按平均节奏预测"
# 8b codex 5h:平时隐藏;已用>50% 且预测≥100% 带距重置时长;预测 90~99 或已用≤50% 不带
NOW=$((R-WEEK/2)); H5R=$((NOW+3600))
cx5() { rm -f $C/tmux-codex-usage-5h.state; printf '%s %s %s\n%s %s %s\n' $((NOW-1800)) "$1" $H5R $NOW "$2" $H5R > $C/tmux-codex-usage-5h.hist
  echo "$NOW $2 $H5R 2 $R - -" > $C/tmux-codex-usage.dat; run codex; }
chk "$(cx5 60 60)" "7d 2% 周四 07:00" "codex 5h 60% 不涨:隐藏"
chk "$(cx5 50 70)" "5h 70% 1h0m 7d 2% 周四 07:00" "codex 5h 70%→110%:带重置"
chk "$(cx5 50 64)" "5h 64% 7d 2% 周四 07:00" "codex 5h 64%→92%:只显示已用"
chk "$(cx5 20 50)" "5h 50% 7d 2% 周四 07:00" "codex 5h 已用恰好 50%:不带重置"
chk "$(cx5 85 85)" "5h 85% 7d 2% 周四 07:00" "codex 5h 85% 但够用:不带重置"
chk "$(cx5 100 100)" "5h 100% 1h0m 7d 2% 周四 07:00" "codex 5h 用满:带重置"
rm -f $C/tmux-codex-usage-5h.*
# 9 上限 999
NOW=$((R-WEEK/2)); echo "$NOW 8 $((NOW+3600)) 30 $R 3 $R 5000 - - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 30% → 999% F 3% 周四 07:00" "上限 999"
# 10 5h 历史里重置时刻抖 1 秒:半小时从 50 涨到 70,离重置 1h → 预测 70+20×2=110,应显示(以前抖动样本被丢,算不出、不显示)
NOW=$((R-WEEK/2)); H5R=$((NOW+3600))
echo "$NOW 70 $H5R 30 $R 3 $R - - - -" > $D/tmux-claude-usage-api.dat
printf '%s 50 %s\n%s 70 %s\n' $((NOW-1800)) $((H5R-1)) $NOW $H5R > $D/tmux-claude-usage-5h.hist; rm -f $D/tmux-claude-usage-5h.state
chk "$(run claude)" "5h 70% 7d 30% F 3% 周四 07:00" "5h 抖动样本照算"
# 11 重置时刻抖 1 秒仍显示 07:00
echo "$NOW - - 80 $((R-1)) - - - - - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 80% → 160% 周四 07:00" "重置时刻抖 1 秒仍显示整分"
# 12 AGY: 5h 100% 触发显示;3p/Ar 都 ≥80% 且重置相差 ≤5 分钟 → 合并显示一次;Gm=0% 隐藏
NOW=$((R-WEEK/2)); H5R=$((NOW+3600))
echo "$NOW 100 $H5R 85 $R 90 $((R+20)) 0 $((R+3600)) - - - - - -" > $A/tmux-agy-usage.dat
chk "$(run agy)" "5h 100% 1h0m 3p 85% Ar 90% 周四 07:00" "AGY: 5h 满额 + 3p/Ar ≥80% 合并重置 + Gm 0% 隐藏"
# 13 AGY: 重置时刻一直显示,同一窗口只显示一次;Gm>=5% 显示;5h<80% 隐藏
rm -f $A/tmux-agy-usage-5h.state
echo "$NOW 10 $H5R 50 $R 18 $R 12 $((R+3600)) - - - - - -" > $A/tmux-agy-usage.dat
chk "$(run agy)" "3p 50% Ar 18% 周四 07:00 Gm 12% 周四 08:00" "AGY: 用量低也带重置时刻,同窗口合并"
# 14 top 只有 Codex;bottom 拼接 AGY + Claude
echo "$NOW - - 40 $R - -" > $C/tmux-codex-usage.dat
chk "$(run top)" "7d 40% 周四 07:00" "top: 单账号只有 Codex"
chk "$(run bottom)" "3p 50% Ar 18% 周四 07:00 Gm 12% 周四 08:00 7d 80% → 160% 周四 07:00" "bottom: AGY 在 Claude 前"
# 14a 第二个 Codex 账号:左右并排、不加编号,各读各的数据;第二个账号过期(>1 天)则回到单账号样式
mkdir -p $C-2; echo "$NOW - - 20 $((R+3600)) - -" > $C-2/tmux-codex-usage.dat
chk "$(run top)" "7d 40% 周四 07:00 7d 20% 周四 08:00" "top: 两个 Codex 账号"
mv $C/tmux-codex-usage.dat $C/x; chk "$(run top)" "7d 20% 周四 08:00" "top: 只有第二个账号有数据"; mv $C/x $C/tmux-codex-usage.dat
echo "$((NOW-86401)) - - 20 $R - -" > $C-2/tmux-codex-usage.dat; chk "$(run top)" "7d 40% 周四 07:00" "top: 第二个账号过期"
rm -rf $C-2
# 14b AGY 5h 因燃速触发显示:已用 ≤50% 只显示百分比,>50% 才带距重置时长
ag5() { rm -f $A/tmux-agy-usage-5h.state; printf '%s %s %s\n%s %s %s\n' $((NOW-1800)) "$1" $H5R $NOW "$2" $H5R > $A/tmux-agy-usage-5h.hist
  echo "$NOW $2 $H5R 50 $R - - - - - - - - - -" > $A/tmux-agy-usage.dat; run agy; }
chk "$(ag5 10 50)" "5h 50% 3p 50% 周四 07:00" "AGY 5h 恰好 50%:不带重置"
chk "$(ag5 11 51)" "5h 51% 1h0m 3p 50% 周四 07:00" "AGY 5h 51%:带重置"
rm -f $A/tmux-agy-usage-5h.*
# 15 AGY: 3p 0% 整个隐藏;Ar 与 Gm 同窗口,重置时刻合并显示一次
echo "$NOW 10 $H5R 0 $R 80 $R 12 $R - - - - - -" > $A/tmux-agy-usage.dat
chk "$(run agy)" "Ar 80% Gm 12% 周四 07:00" "AGY: 0% 隐藏 + 同窗口合并重置"
# 16 AGY: 全部 0% 且 5h 不触发 → 整段为空
echo "$NOW 0 $H5R 0 $R 0 $R 0 $R - - - - - -" > $A/tmux-agy-usage.dat
chk "$(run agy)" "" "AGY: 全 0% 整段不出现"
# 17 AGY 为空时 bottom 只剩 Claude,不留多余分隔
chk "$(run bottom)" "7d 80% → 160% 周四 07:00" "bottom: AGY 空时只剩 Claude"
# 17b 两行上下对齐:不折叠空格,第 1 行(Codex 单独带重置)与第 2 行(Claude 合并重置)末尾「%  周四 07:00 」间隔一致
raw() { TMUX_CLAUDE_DIR=$D TMUX_CODEX_STATE_DIR=$C TMUX_AGY_STATE_DIR=$A TMUX_CLAUDE_NOW=$NOW bash "$ROOT/claude/tmux-claude-usage.sh" "$1" | sed 's/#\[[^]]*\]//g'; }
echo "$NOW - - 60 $R - -" > $C/tmux-codex-usage.dat
chk "$(raw top | grep -o '% *周四 07:00 *$')|$(raw claude | grep -o '% *周四 07:00 *$')" "%  周四 07:00 |%  周四 07:00 " "两行重置时刻前同为两格,数字上下对齐"
# 17c 重置时刻一直显示:用量低、没有箭头也带
NOW=$((R-3600)); echo "$NOW - - 7 $R 3 $R - - - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 7% F 3% 今天 07:00" "用量低也带重置时刻"
# 17c-2 时区读配置文件:重置 = 北京周四 07:00(UTC 周三 23:00);今天/明天按该时区的日子算
R2=$((R-28800)); tz() { [ -n "$1" ] && echo "TIMEZONE=$1" > $D/tmuxline.conf; NOW=$((R2-$2)); echo "$NOW - - 7 $R2 3 $R2 - - - -" > $D/tmux-claude-usage-api.dat; run claude | grep -o "[今明]天 ..:.."; rm -f $D/tmuxline.conf; }
chk "$(tz Asia/Shanghai 28800)" "明天 07:00" "时区 北京:零点前"
chk "$(tz Asia/Shanghai 23400)" "今天 07:00" "时区 北京:零点后"
chk "$(tz America/New_York 72000)" "明天 19:00" "时区 负时差:零点前"
chk "$(tz "" 28800)" "今天 23:00" "没有配置文件:按 UTC"
# 17c-3 本机配置:每项生效;写错的值、陌生名字、命令都不起作用
conf() { printf '%b' "$1" > $D/tmuxline.conf; run "$2"; rm -f $D/tmuxline.conf; }
NOW=$((R-WEEK/2)); echo "$NOW 60 $((NOW+9000)) 60 $R 3 $R - - - -" > $D/tmux-claude-usage-api.dat; echo "$NOW - - 40 $R - -" > $C/tmux-codex-usage.dat
base=$(run claude); chk "$base" "7d 60% → 120% F 3% 周四 07:00" "配置:无文件时的基准"
chk "$(conf 'WEEK_PRED_SHOW = 130  # 注释\n' claude)" "7d 60% F 3% 周四 07:00" "配置:预测门槛(带空格和注释)"
chk "$(conf 'SHOW_RESET=0' claude)" "7d 60% → 120% F 3%" "配置:不显示重置时刻(末行无换行)"
chk "$(conf 'H5_SHOW_USED=60\n' claude)" "5h 60% 7d 60% → 120% F 3% 周四 07:00" "配置:5h 门槛"; rm -f $D/tmux-claude-usage-5h.state
chk "$(conf 'ROW1=claude codex\nROW2=\n' top)|$(conf 'ROW2=\n' bottom)" "$base 7d 40% 周四 07:00|" "配置:每行放谁"
chk "$(conf "USED_RED=abc\nWEEK_PRED_SHOW=-1\nPOLL_EVERY=1\nPATH=/x\nTIMEZONE=\nX=\$(touch $W/pwn)\n" claude)$(ls $W/pwn 2>/dev/null)" "$base" "配置:写错的值和命令不起作用"
NOW=$((NOW+1000)); chk "$(conf '' claude)|$(conf 'POLL_EVERY=600\n' claude | cut -c1-6)" "|7d 60%" "配置:查询间隔放长后数据不算过期"; NOW=$((NOW-1000))
col() { printf '%b' "$1" > $D/tmuxline.conf; TMUX_CLAUDE_DIR=$D TMUX_CLAUDE_NOW=$NOW bash "$ROOT/claude/tmux-claude-usage.sh" claude | grep -o '#[0-9a-f]\{6\},bg=[^]]*\] 7d' | cut -c1-7; rm -f $D/tmuxline.conf; }
chk "$(col '') $(col 'USED_RED=60\n') $(col 'USED_YELLOW=61\n')" "#e4b35e #df8896 #a6c98b" "配置:变黄变红的分界"
chk "$(conf "$(cat $ROOT/claude/tmuxline.conf.example)\n" claude)" "$base" "配置:样例文件等于默认值"
# 17d 数据超过 30 分钟没更新:文字不变,数字整段变灰(只剩 DIM 一种前景色)
NOW=$((R-WEEK/2)); fgs() { TMUX_CLAUDE_DIR=$D TMUX_CODEX_STATE_DIR=$C TMUX_AGY_STATE_DIR=$A TMUX_CLAUDE_NOW=$NOW bash "$ROOT/claude/tmux-claude-usage.sh" "$1" | grep -o 'fg=#[0-9a-f]*' | sort -u | tr '\n' ' '; }
echo "$((NOW-1800)) - - 60 $R - -" > $C/tmux-codex-usage.dat; chk "$(fgs codex)" "fg=#9eb6cc fg=#df8da7 fg=#e4b35e " "codex 30 分钟内正常配色"
echo "$((NOW-1801)) - - 60 $R - -" > $C/tmux-codex-usage.dat; chk "$(fgs codex)" "fg=#9eb6cc " "codex 超过 30 分钟变灰"
echo "$((NOW-1801)) - - 50 $R - - 12 $R - - - - - -" > $A/tmux-agy-usage.dat; chk "$(fgs agy)" "fg=#b4a4cc " "AGY 超过 30 分钟变灰"
rm -f $D/tmux-claude-usage-api.dat; echo "$((NOW-1801)) - - 60 $R" > $D/tmux-claude-usage.dat; chk "$(fgs claude)" "fg=#b69c89 " "Claude 退回旧文件且超过 30 分钟变灰"
rm -f $D/tmux-claude-usage.dat
# 17e codex 5h 窗口开始 30 分钟内不按预测触发;已用 ≥80% 仍触发
q5() { NOW=$((R-WEEK/2)); local r=$((NOW+18000-$1)); rm -f $C/tmux-codex-usage-5h.state
  printf '%s 0 %s\n%s %s %s\n' $((NOW-900)) $r $NOW $2 $r > $C/tmux-codex-usage-5h.hist; echo "$NOW $2 $r 2 $R - -" > $C/tmux-codex-usage.dat; run codex; }
chk "$(q5 1799 20)" "7d 2% 周四 07:00" "codex 5h 开窗不足 30 分钟:跳变不弹出"
chk "$(q5 1800 20)" "5h 20% 7d 2% 周四 07:00" "codex 5h 开窗满 30 分钟:照常预警"
chk "$(q5 1000 80)" "5h 80% 7d 2% 周四 07:00" "codex 5h 开窗不足 30 分钟但已用 80%:仍显示"
# 17f 窄屏紧凑段:A 与 F 取较高;过期 24h 的数据不显示
H=$W/home; mkdir -p $H/.claude $H/.local/state/tmux-codex-quota $H/.local/state/tmux-agy-quota; T=$(date +%s)
cmp() { echo "$T - - 90 1 $1 1 - - - -" > $H/.claude/tmux-claude-usage-api.dat; echo "$T 0 1 $2 1 - - - - - - - - - -" > $H/.local/state/tmux-agy-quota/tmux-agy-usage.dat
  echo "$3 - - 7 1 - -" > $H/.local/state/tmux-codex-quota/tmux-codex-usage.dat; HOME=$H bash "$ROOT/claude/tmux-usage-compact.sh" plain; }
chk "$(cmp 69 50 $T)" "C90 F69 X7" "窄屏:F 更高显示 F"
chk "$(cmp 40 50 $T)" "C90 A50 X7" "窄屏:A 更高显示 A"
chk "$(cmp - 50 $((T-90000)))" "C90 A50" "窄屏:无 F 显示 A;codex 过期不显示"
chk "$(cmp 0 0 $T)" "C90 F0 X7" "窄屏:AGY 为 0 时显示 F"
# 18 按需显示:放得下用宽松排版;放不下改紧凑;再放不下去重置时刻;还放不下整段不显示(宽度含末尾同底色空格)
NOW=$((R-WEEK/2)); echo "$NOW 8 $((NOW+3600)) 60 $R 3 $R - - - -" > $D/tmux-claude-usage-api.dat; rm -f $D/tmux-claude-usage-5h.state $D/tmux-claude-usage-5h.hist
fit() { TMUX_CLAUDE_AVAIL=$1 run claude; }
chk "$(fit 33)" "7d 60% → 120% F 3% 周四 07:00" "按需:33 格正好放下宽松排版"
chk "$(fit 32)" "7d 60% → 120% F 3% 周四 07:00" "按需:32 格宽松项间一格"
chk "$(fit 30)" "7d60→120% F3% 周四07:00" "按需:30 格改紧凑排版"
chk "$(fit 25)" "7d60→120% F3% 周四07:00" "按需:25 格正好放下紧凑全显示"
chk "$(fit 24)" "7d60→120% F3%" "按需:24 格去掉重置时刻"
chk "$(fit 15)" "7d60→120% F3%" "按需:15 格正好放下精简版"
chk "$(fit 14)" "" "按需:14 格整段不显示"
exit $fail
