#!/bin/bash
# 整机运行时长(2026-12-15):宽屏会话徽标里、会话名右侧显示,如 15H / 3D / 1W / 3M / 2Y,最多 3 格。
# 由 status-left 以 #() 调用(按 status-interval 刷新)。最小单位小时,各级四舍五入,进位后满下一级就换单位:
#   < 24 小时 → H;< 7 天 → D;< 30 天 → 周 W;< 365 天 → 月 M(按 30 天);再长 → 年 Y。
# 测试钩子:TMUX_UPTIME_SECS 直接给秒数,不读 /proc/uptime。
s=${TMUX_UPTIME_SECS:-}
[ -n "$s" ] || read -r s _ < /proc/uptime 2>/dev/null
[[ $s =~ ^[0-9]+(\.[0-9]*)?$ ]] || exit 0
awk -v s="$s" 'function r(x) { return int(x + 0.5) }
BEGIN { h = r(s / 3600); d = s / 86400
  if (h < 24) print h "H"; else if (r(d) < 7) print r(d) "D"; else if (r(d) < 30) print r(d / 7) "W"
  else if (r(d) < 365) print r(d / 30) "M"; else print r(d / 365) "Y" }'
