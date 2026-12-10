#!/bin/bash
# 渲染器测试:用 TMUX_CLAUDE_DIR / TMUX_CODEX_STATE_DIR / TMUX_AGY_STATE_DIR / TMUX_CLAUDE_NOW 钩子,只看去掉颜色后的文字
ROOT=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
fail=0; D=$W/cd; C=$W/cx; A=$W/ag; mkdir -p "$D" "$C" "$A"
run() { TMUX_CLAUDE_DIR=$D TMUX_CODEX_STATE_DIR=$C TMUX_AGY_STATE_DIR=$A TMUX_CLAUDE_NOW=$NOW bash "$ROOT/claude/tmux-claude-usage.sh" "$1" | sed 's/#\[[^]]*\]//g; s/  */ /g; s/^ *//; s/ *$//'; }
chk() { if [ "$1" = "$2" ]; then echo "ok   $3 → $1"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
WEEK=604800; R=1790233200   # 周四 07:00 UTC
# 1 周初 2 小时(<5%),无燃速无上周 → 不显示预测(与改前一致)
NOW=$((R-WEEK+7200)); echo "$NOW 8 $((NOW+3600)) 4 $R 3 $R - - - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 4% F 3% 周四 07:00" "周初无数据不预测"
# 2 周初 2 小时,有上周终值 90 / Fable 上周 40 → 4+90*rem/WEEK ≈ 4+88.9=93;3+40*0.9988≈43
echo "$NOW 8 $((NOW+3600)) 4 $R 3 $R - 90 - 40" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 4% → 93% F 3% 周四 07:00" "周初用上周终值顶上"
# 3 周初 2 小时,上周终值 90,但 24h 燃速 200%/周 → 4+197.6=202 更高 → 204
echo "$NOW 8 $((NOW+3600)) 4 $R 3 $R 200 90 - 40" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 4% → 202% F 3% 周四 07:00" "周初冲刺按燃速报高"
# 4 周中(过了 50%),已用 30 → 周平均 60;燃速 20%/周 → 30+10=40 更低 → 60(停一天不塌)
NOW=$((R-WEEK/2)); echo "$NOW 8 $((NOW+3600)) 30 $R 3 $R 20 90 - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 30% → 60% F 3% 周四 07:00" "周中燃速低于周平均取周平均"
# 5 周中,燃速 100%/周 → 30+50=80 高于 60 → 80
echo "$NOW 8 $((NOW+3600)) 30 $R 3 $R 100 90 - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 30% → 80% F 3% 周四 07:00" "周中燃速高于周平均取燃速"
# 6 旧七列文件仍可读
echo "$NOW 8 $((NOW+3600)) 30 $R 3 $R" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 30% → 60% F 3% 周四 07:00" "旧七列文件兼容"
# 7 codex 七列:周初 2h,已用 2,上周 70 → 2+69=71;燃速 - ;5h 缺
NOW=$((R-WEEK+7200)); echo "$NOW - - 2 $R - 70" > $C/tmux-codex-usage.dat
chk "$(run codex)" "7d 2% → 71% 周四 07:00" "codex 周初上周终值"
# 8 codex 旧五列
echo "$NOW - - 2 $R" > $C/tmux-codex-usage.dat
chk "$(run codex)" "7d 2% 周四 07:00" "codex 旧五列兼容"
# 9 上限 999
NOW=$((R-WEEK/2)); echo "$NOW 8 $((NOW+3600)) 30 $R 3 $R 5000 - - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 30% → 999% F 3% 周四 07:00" "上限 999"
# 10 5h 历史里重置时刻抖 1 秒:半小时从 50 涨到 70,离重置 1h → 预测 70+20×2=110,应显示(以前抖动样本被丢,算不出、不显示)
NOW=$((R-WEEK/2)); H5R=$((NOW+3600))
echo "$NOW 70 $H5R 30 $R 3 $R - - - -" > $D/tmux-claude-usage-api.dat
printf '%s 50 %s\n%s 70 %s\n' $((NOW-1800)) $((H5R-1)) $NOW $H5R > $D/tmux-claude-usage-5h.hist; rm -f $D/tmux-claude-usage-5h.state
chk "$(run claude)" "5h 70% 7d 30% → 60% F 3% 周四 07:00" "5h 抖动样本照算"
# 11 重置时刻抖 1 秒仍显示 07:00
echo "$NOW - - 30 $((R-1)) - - - - - -" > $D/tmux-claude-usage-api.dat
chk "$(run claude)" "7d 30% → 60% 周四 07:00" "重置时刻抖 1 秒仍显示整分"
# 12 AGY: 5h 100% 触发显示;3p/Ar 都 ≥80% 且重置相差 ≤5 分钟 → 合并显示一次;Gm=0% 隐藏
NOW=$((R-WEEK/2)); H5R=$((NOW+3600))
echo "$NOW 100 $H5R 85 $R 90 $((R+20)) 0 $((R+3600)) - - - - - -" > $A/tmux-agy-usage.dat
chk "$(run agy)" "5h 100% 1h0m 3p 85% Ar 90% 周四 07:00" "AGY: 5h 满额 + 3p/Ar ≥80% 合并重置 + Gm 0% 隐藏"
# 13 AGY: <80% 不带重置时刻;Gm>=5% 显示;5h<80% 隐藏
rm -f $A/tmux-agy-usage-5h.state
echo "$NOW 10 $H5R 50 $R 18 $R 12 $((R+3600)) - - - - - -" > $A/tmux-agy-usage.dat
chk "$(run agy)" "3p 50% Ar 18% Gm 12%" "AGY: <80% 不显示重置时刻"
# 14 top 模式拼接 AGY + Codex
echo "$NOW - - 40 $R - -" > $C/tmux-codex-usage.dat
chk "$(run top)" "3p 50% Ar 18% Gm 12% 7d 40% → 80% 周四 07:00" "top: 拼接 AGY 与 Codex"
# 15 AGY: 3p 0% 整个隐藏;只有 ≥80% 的 Ar 带重置时刻(与下一个 <80% 的 Gm 同窗口也不合并)
echo "$NOW 10 $H5R 0 $R 80 $R 12 $R - - - - - -" > $A/tmux-agy-usage.dat
chk "$(run agy)" "Ar 80% 周四 07:00 Gm 12%" "AGY: 0% 隐藏 + 仅 ≥80% 显示重置"
# 16 AGY: 全部 0% 且 5h 不触发 → 整段为空
echo "$NOW 0 $H5R 0 $R 0 $R 0 $R - - - - - -" > $A/tmux-agy-usage.dat
chk "$(run agy)" "" "AGY: 全 0% 整段不出现"
# 17 top 模式 AGY 为空时只剩 Codex,不留多余分隔
chk "$(run top)" "7d 40% → 80% 周四 07:00" "top: AGY 空时只剩 Codex"
# 17b 两行上下对齐:不折叠空格,第 1 行(Codex 单独带重置)与第 2 行(Claude 合并重置)末尾「%  周四 07:00 」间隔一致
raw() { TMUX_CLAUDE_DIR=$D TMUX_CODEX_STATE_DIR=$C TMUX_AGY_STATE_DIR=$A TMUX_CLAUDE_NOW=$NOW bash "$ROOT/claude/tmux-claude-usage.sh" "$1" | sed 's/#\[[^]]*\]//g'; }
chk "$(raw top | grep -o '% *周四 07:00 *$')|$(raw claude | grep -o '% *周四 07:00 *$')" "%  周四 07:00 |%  周四 07:00 " "两行重置时刻前同为两格,数字上下对齐"
# 18 按需显示:放得下用宽松排版;放不下改紧凑;再放不下去重置时刻;还放不下整段不显示(宽度含末尾同底色空格)
NOW=$((R-WEEK/2)); echo "$NOW 8 $((NOW+3600)) 30 $R 3 $R - - - -" > $D/tmux-claude-usage-api.dat; rm -f $D/tmux-claude-usage-5h.state $D/tmux-claude-usage-5h.hist
fit() { TMUX_CLAUDE_AVAIL=$1 run claude; }
chk "$(fit 32)" "7d 30% → 60% F 3% 周四 07:00" "按需:32 格正好放下宽松排版"
chk "$(fit 31)" "7d 30% → 60% F 3% 周四 07:00" "按需:31 格宽松项间一格"
chk "$(fit 29)" "7d30→60% F3% 周四07:00" "按需:29 格改紧凑排版"
chk "$(fit 24)" "7d30→60% F3% 周四07:00" "按需:24 格正好放下紧凑全显示"
chk "$(fit 23)" "7d30→60% F3%" "按需:23 格去掉重置时刻"
chk "$(fit 14)" "7d30→60% F3%" "按需:14 格正好放下精简版"
chk "$(fit 13)" "" "按需:13 格整段不显示"
exit $fail
