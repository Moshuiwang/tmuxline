#!/bin/bash
# top-procs:占用最高的几项(近 1 秒实时占用),原位刷新不闪;行数随分屏高度自动调整。Ctrl+C 退出。只读。
# 2026-12-14:同一程序在同一项目目录下的多个进程合并成一行(例如一组测试开的 10 个 python3),显示个数与合计占用;程序与项目分两列,不用分隔符号(宽度因终端而异会错位)。
#   项目 = 进程工作目录的末级目录名(读不到、或在 / 与家目录时不显示)。
f=/dev/shm/top-procs.$$
printf '\e[?25l\e[2J'; trap 'rm -f "$f"; printf "\e[?25h\n"; exit' INT TERM HUP
while :; do
  rows=$(( $(tput lines) - 1 )); [ "$rows" -lt 1 ] && rows=1
  {
    printf '\e[1m   CPU%%  内存%%  个数  用户      程序        项目\e[0m\n'  # 中文一字占两格,表头按显示宽度写死
    top -b -n 2 -d 1 -w 200 | awk '/^ *PID/{k++; next} k==2 && NF>=12 && ($9>0 || $10>=1) {sub(/:$/,"",$12); print $1,$9,$10,$2,$12}' |
      while read -r pid cpu mem user comm; do
        d=$(readlink "/proc/$pid/cwd" 2>/dev/null)
        case $d in ""|/|"$HOME"|/root) d="" ;; *) d=${d##*/} ;; esac
        printf '%s %s %s %s %s\n' "$cpu" "$mem" "$user" "$comm" "${d:--}"
      done |
      awk '{k=$3 SUBSEP $4 SUBSEP $5; c[k]+=$1; m[k]+=$2; n[k]++}
           END{for(k in c){split(k,a,SUBSEP); printf "%.1f\t%.1f\t%d\t%s\t%s\t%s\n",c[k],m[k],n[k],a[1],a[2],a[3]}}' |
      sort -t$'\t' -k1,1nr -k2,2nr | head -n $((rows - 1)) |
      awk -F'\t' '{p=($6=="-")?"":$6; printf " %6s  %5s  %4s  %-9s %-11s %s\n",$1,$2,$3,substr($4,1,9),substr($5,1,11),p}'
  } > "$f"
  printf '\e[H'; sed 's/$/\x1b[K/' "$f"; printf '\e[J'
  sleep 1
done
