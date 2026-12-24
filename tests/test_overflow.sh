#!/bin/bash
# 溢出测试:侧栏的高度取舍(各种行数)和底部一行标签(很多窗口、很长的名字)。横向每一格的检查在 sidebar_limits.py。
ROOT=$(cd "$(dirname "$0")/.." && pwd); SOCK=overflow$$; TMP=$(mktemp -d); T="env -u TMUX -u TMUX_PANE tmux -L $SOCK"; fail=0
trap '$T kill-server 2>/dev/null; rm -rf "$TMP" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$SOCK"' EXIT
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }

eval "$(sed -n '/^fit() {/,/^}/p' "$ROOT/sidebar/quota-sidebar.sh")"
bad=""; total=0
for spec in "6/3 5/3 5/3 5/3" "1/1" "" "5/3 1/1 13/7" "5/3 5/3 5/3 5/3 5/3 5/3 5/3 5/3"; do for nw in 0 1 2; do for na in 0 1 2 7 31; do
  sizes=($spec); nm=5; L=(head ---); for i in 1 2 3 4 5; do L+=("m$i"); done
  for a in "${!sizes[@]}"; do for ((i = 1; i <= ${sizes[a]%/*}; i++)); do [ "$i" -le "${sizes[a]#*/}" ] && L+=("q$a") || L+=("t$a"); done; done
  for ((i = 1; i <= nw; i++)); do L+=("w$i"); done; for ((i = 1; i <= na; i++)); do L+=("a$i"); done
  pm=0 pq=0 pt=0 pa=0
  allq=0; allt=0; for x in $spec; do allq=$((allq + ${x#*/})); allt=$((allt + ${x%/*} - ${x#*/})); done
  for rows in $(seq 1 60); do
    fit; total=$((total + 1)); m=0 q=0 t=0 w=0 a=0 more=0 who=""
    for x in "${V[@]}"; do case $x in m*) m=$((m + 1)) ;; q*) q=$((q + 1)); [[ $who == *"$x "* ]] || who+="$x " ;; t*) t=$((t + 1)) ;; w*) w=$((w + 1)) ;; a*) a=$((a + 1)) ;; 还有*) more=${x//[^0-9]/}; [ $((${#x} + 3)) = 14 ] && [[ $x == "还有 $more 个"* ]] || bad+=" 还有几个那行不是 14 格:$x" ;; esac; done
    id="$spec|$nw|$na|高$rows"
    [ "${#V[@]}" -le "$rows" ] || bad+=" 超高:$id"
    [ "$m" = $((rows < 5 ? rows : 5)) ] || bad+=" 服务器状态少了:$id"
    [ "$t" = 0 ] || [ "$q" = "$allq" ] || bad+=" 账号没留全却还画标尺:$id"
    k=0; for x in $who; do [ "$x" = "q$k" ] || bad+=" 先去掉的不是最后一个账号:$id"; k=$((k + 1)); done
    # 标尺也是从最后一个账号起去掉:留着的应当是从第一个数起连续的
    k=0; for x in $(printf '%s\n' "${V[@]}" | grep '^t' | uniq); do while [ "t$k" != "$x" ] && [ "${sizes[k]%/*}" = "${sizes[k]#*/}" ]; do k=$((k + 1)); done; [ "$x" = "t$k" ] || bad+=" 先去掉的不是最后一条标尺:$id"; k=$((k + 1)); done
    [ $((w + a + more)) = 0 ] || { [ "$q" = "$allq" ] && [ "$t" = "$allt" ]; } || bad+=" 账号没放全却列了对话:$id"
    [ $((w + a + more)) = 0 ] || [ $((a + more)) = "$na" ] || bad+=" 还有几个数不对:$id"
    [ "$m" -ge "$pm" ] && [ "$q" -ge "$pq" ] && [ "$t" -ge "$pt" ] && [ "$a" -ge "$pa" ] || bad+=" 变高反而少了:$id"
    pm=$m pq=$q pt=$t pa=$a
  done
  { [ "$a" = "$na" ] && [ "$w" = "$nw" ]; } || [ "$na" = 31 ] || [ "${#sizes[@]}" = 8 ] || bad+=" 够高却没放全:$id"
done; done; done
chk "$bad" "" "高度 1–60 行 $total 种组合:不超高,先舍对话、再舍标尺、再舍账号,服务器状态最后"

sed "s#~/.claude/tmux-claude-[a-z]*.sh#/dev/null#g; s#~/.claude/#$ROOT/claude/#g" "$ROOT/claude/tmux-status-extra.conf" > "$TMP/extra.conf"
sed "s#~/.claude/tmux-claude-[a-z]*.sh#/dev/null#g" "$ROOT/claude/tmux-status-stage-section.conf" > "$TMP/stage.conf"
printf 'set -g base-index 1\nsource-file %s\nsource-file %s\n' "$TMP/stage.conf" "$TMP/extra.conf" > "$TMP/conf"
export QUOTA_SIDEBAR_STATE=$TMP/state QUOTA_SIDEBAR_RUN=$TMP/run
echo "set -g @quota_sidebar_cmd 'bash $ROOT/sidebar/quota-sidebar.sh'" >> "$TMP/conf"
$T -f "$TMP/conf" new-session -d -s 演示 -n w -x 160 -y 40 "sleep 300"; $T set status on
$T set -w -t 演示:1 @quota_sidebar_open 1   # 只要「开着侧栏」这个标记,底部就是一行
O="env -u TMUX -u TMUX_PANE tmux -L $SOCK"
$O new-session -d -s view -x 160 -y 40 "sleep 1; env -u TMUX tmux -L $SOCK attach -t 演示"; $O set -t view status off; sleep 1.5
bar() { $T run-shell "#{@quota_sidebar_cmd} line"; sleep 0.8; $O capture-pane -p -t view | tail -n1; }
have=1
for spec in "1 ceo" "9 周报" "9 ab" "9 abcdefgh" "9 很长的中文窗口名字" "15 abcdefghijkl" "15 锦书👀接待员" "22 abcdefghijkl"; do
  read -r count name <<< "$spec"
  while [ "$have" -lt "$count" ]; do $T new-window -d -t 演示: "sleep 300"; have=$((have + 1)); done
  for w in $($T list-windows -t 演示 -F '#{window_id}'); do $T rename-window -t "$w" "$name" ';' set -p -t "$w" @claude_state wait ';' set -p -t "$w" @claude_age '#[fg=#f9e2af]115d' ';' set -p -t "$w" @claude_sub_mark ✦⁹⁺; done
  out=$(bar); echo "     $out"
  chk "$(for i in $(seq "$count"); do [[ $out == *" $i:"* || $out == *" $i ●"* ]] || printf '%s ' "$i"; done)" "" "$count 个窗口都叫「$name」:每个标签都看得到"
  chk "$(grep -o ● <<< "$out" | wc -l)" "$count" "$count 个「$name」:圆点一个不少"
done
exit $fail
