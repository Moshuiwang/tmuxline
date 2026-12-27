#!/bin/bash
# 溢出测试:侧栏的高度取舍(各种行数)和底部一行标签(很多窗口、很长的名字)。横向每一格的检查在 sidebar_limits.py。
ROOT=$(cd "$(dirname "$0")/.." && pwd); SOCK=overflow$$; TMP=$(mktemp -d); T="env -u TMUX -u TMUX_PANE tmux -L $SOCK"; fail=0
trap '$T kill-server 2>/dev/null; rm -rf "$TMP" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$SOCK"' EXIT
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }

eval "$(sed -n '/^fit() {/,/^}/p' "$ROOT/sidebar/quota-sidebar.sh")"
bad=""; total=0
for spec in "6/3/2 5/3/2 5/3/2 5/3/2" "1/1/1" "" "5/3/2 1/1/1 13/7/2" "5/3/2 5/3/2 5/3/2 5/3/2 5/3/2 5/3/2 5/3/2 5/3/2"; do for na in 0 1 2 7 11 31; do
  sizes=($spec); nm=5; ns=2; nc=$(((na + 6) / 7)); L=(head --- m1 m2 w1 w2 w3)
  for a in "${!sizes[@]}"; do IFS=/ read -r x y z <<< "${sizes[a]}"; L+=("n$a")
    for ((i = 2; i <= x; i++)); do [ "$i" -le "$y" ] && L+=("q$a") || L+=("t$a"); done; for ((i = 2; i <= z; i++)); do L+=("p$a"); done; done
  for ((i = 1; i <= na; i++)); do L+=("- a$i"); done; for ((i = 1; i <= nc; i++)); do L+=("- c$i"); done
  prev=0
  for rows in $(seq 1 60); do
    fit; total=$((total + 1)); m=0 w=0 u=0 q=0 t=0 p=0 a=0 c=0 who=""
    for x in "${V[@]}"; do case $x in m*) m=$((m + 1)) ;; w*) w=$((w + 1)) ;; n*) u=$((u + 1)); who+=${x#n} ;; q*) q=$((q + 1)) ;; t*) t=$((t + 1)) ;; p*) p=$((p + 1)) ;; a*) a=$((a + 1)) ;; c*) c=$((c + 1)) ;; esac; done
    id="$spec|$na|高$rows"
    [ "${#V[@]}" -le "$rows" ] || bad+=" 超高:$id"
    [ "$m" = $((rows < 2 ? rows : 2)) ] || bad+=" 服务器少了:$id"
    [ "$who" = "$(seq -s '' 0 $((u - 1)) 2>/dev/null)" ] || bad+=" 先去掉的不是最后一个账号:$id"
    [ $((a + c)) = 0 ] || { [ "$u" = "${#sizes[@]}" ] && { [ "$a" = "$na" ] || [ "$c" = "$nc" ]; }; } || bad+=" 还有会话时别的却没放全:$id"
    [ $((p * (q + t))) = 0 ] || bad+=" 有的账号精简有的没有:$id"
    # 压的次序:网络没了,额度必须已压到底;额度去了标尺,会话必须已是编号(省不出地方的除外)
    [ "$w" = 3 ] || [ $((q + t)) = 0 ] || bad+=" 额度没压到底就去了网络:$id"
    [ $((p)) = 0 ] && [ "$w" = 3 ] || [ "$a" = 0 ] || [ "$nc" -ge "$na" ] || bad+=" 会话没压就压别的:$id"
    now=$((m + 10 * w + 100 * u + 1000 * (q + t) + 10000 * a + 500 * c)); [ "$now" -ge "$prev" ] || [ "$a" -gt 0 ] || bad+=" 变高反而少了:$id"; prev=$now
  done
  [ "$a" = "$na" ] || [ "$na" = 31 ] || [ "${#sizes[@]}" = 8 ] || bad+=" 够高却没放全:$id"
done; done
chk "$bad" "" "高度 1–60 行 $total 种组合:不超高,先压会话、再压额度、再压服务器,压完不够才整块去掉"

sed "s#~/.claude/tmux-claude-[a-z]*.sh#/dev/null#g; s#~/.claude/#$ROOT/claude/#g" "$ROOT/claude/tmux-status-extra.conf" > "$TMP/extra.conf"
sed "s#~/.claude/tmux-claude-[a-z]*.sh#/dev/null#g" "$ROOT/claude/tmux-status-stage-section.conf" > "$TMP/stage.conf"
printf 'set -g base-index 1\nsource-file %s\nsource-file %s\n' "$TMP/stage.conf" "$TMP/extra.conf" > "$TMP/conf"
export QUOTA_SIDEBAR_NO_MARKS=1 QUOTA_SIDEBAR_STATE=$TMP/state QUOTA_SIDEBAR_RUN=$TMP/run
echo "set -g @quota_sidebar_cmd 'bash $ROOT/sidebar/quota-sidebar.sh'" >> "$TMP/conf"
$T -f "$TMP/conf" new-session -d -s 演示 -n w -x 160 -y 40 "sleep 300"; $T set status on
$T set -w -t 演示:1 @quota_sidebar_open 1   # 只要「开着侧栏」这个标记,底部就是一行
O="env -u TMUX -u TMUX_PANE tmux -L $SOCK"
$O new-session -d -s view -x 160 -y 40 "sleep 1; env -u TMUX tmux -L $SOCK attach -t 演示"; $O set -t view status off; sleep 1.5
bar() { $T run-shell "#{@quota_sidebar_cmd} line"; sleep 0.8; $O capture-pane -p -t view | tail -n1; }
have=1
for spec in "1 ceo" "9 周报" "9 ab" "9 abcdefgh" "9 很长的中文窗口名字" "15 abcdefghijkl" "15 锦书👀接待员" "22 abcdefghijkl" "30 锦书👀接待员"; do
  read -r count name <<< "$spec"
  while [ "$have" -lt "$count" ]; do $T new-window -d -t 演示: "sleep 300"; have=$((have + 1)); done
  for w in $($T list-windows -t 演示 -F '#{window_id}'); do $T rename-window -t "$w" "$name" ';' set -p -t "$w" @claude_state wait ';' set -p -t "$w" @claude_age '#[fg=#f9e2af]115d' ';' set -p -t "$w" @claude_sub_mark ✦⁹⁺; done
  out=$(bar); echo "     $out"
  chk "$(for i in $(seq "$count"); do [[ "$out " == *" $i:"* || "$out " == *" $i "* ]] || printf '%s ' "$i"; done)" "" "$count 个窗口都叫「$name」:每个标签都看得到"
done
exit $fail
