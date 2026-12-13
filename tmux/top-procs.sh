#!/bin/bash
# top-procs:占用最高的几个进程(近 1 秒实时占用),原位刷新不闪;行数随分屏高度自动调整。Ctrl+C 退出。只读。
f=/dev/shm/top-procs.$$
printf '\e[?25l\e[2J'; trap 'rm -f "$f"; printf "\e[?25h\n"; exit' INT TERM HUP
while :; do
  rows=$(( $(tput lines) - 1 )); [ "$rows" -lt 1 ] && rows=1
  {
    printf '\e[1m %5s  %5s  %-9s %s\e[0m\n' "CPU%" "内存%" "用户" "程序"
    top -b -n 2 -d 1 -w 200 | awk -v n="$rows" '/^ *PID/{k++; next} k==2 && NF>=12 && c<n-1 {c++; printf " %5s  %5s  %-9s %s\n",$9,$10,$2,$12}'
  } > "$f"
  printf '\e[H'; sed 's/$/\x1b[K/' "$f"; printf '\e[J'
  sleep 1
done
