#!/bin/bash
# Codex 钩子并发测试(Issue #1):同一分屏的几个钩子同时跑,「在忙」集合 @codex_busy 不能被旧快照写回。
# 独立 tmux 服务端 + 假 tmux:读 @codex_busy 之后停在屏障上,等测试放行,把交错次序钉死。不碰正在用的 tmux。
# CODEX_HOOK_ROUNDS = 每种交错跑几轮(缺省 10);CODEX_HOOK 可换成别的钩子脚本(对照旧版用)。
ROOT=$(cd "$(dirname "$0")/.." && pwd); TMP=$(mktemp -d); S=codexhooktest$$
HOOK=${CODEX_HOOK:-$ROOT/codex/tmux-codex-hook.sh}; ROUNDS=${CODEX_HOOK_ROUNDS:-10}
REAL=$(command -v tmux); T="$REAL -L $S"
trap '$T kill-server 2>/dev/null; rm -rf "$TMP" "${TMUX_TMPDIR:-/tmp}/tmux-$UID/$S"' EXIT
fail=0
chk() { if [ "$1" = "$2" ]; then echo "ok   $3"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }
unset TMUX TMUX_PANE

$T -f /dev/null new-session -d -s t -x 100 -y 20 'sleep 300'
$T split-window -d -t t 'sleep 300'
read -r P Q < <($T list-panes -t t -F '#{pane_id}' | tr '\n' ' ')
SOCK=$($T display -p '#{socket_path}'); SPID=$($T display -p '#{pid}')
mkdir -p "$TMP/bin" "$TMP/b" "$TMP/run"
# 一律 -S 测试服务端:钩子连不上时会自己改找默认服务端,绝不能落到正在用的 tmux 上
cat > "$TMP/bin/tmux" <<W
#!/bin/bash
out=\$('$REAL' -S '$SOCK' "\$@"); rc=\$?
if [ -n "\${BARRIER:-}" ] && [[ "\$*" == *'#{@codex_busy}'* ]]; then
  : > '$TMP/b'/read.\$BARRIER
  for _ in \$(seq 500); do [ -e '$TMP/b'/go.\$BARRIER ] && break; sleep 0.01; done
fi
[ -z "\$out" ] || printf '%s\n' "\$out"
exit \$rc
W
chmod +x "$TMP/bin/tmux"

hook() { # $1=状态 $2=会话号 $3=屏障名(可空) $4=分屏
  printf '{"session_id":"%s","cwd":"/x"}' "$2" |
    env HOME="$TMP" PATH="$TMP/bin:$PATH" TMUX="$SOCK,$SPID,0" TMUX_PANE="${4:-$P}" XDG_RUNTIME_DIR="$TMP/run" BARRIER="${3:-}" bash "$HOOK" "$1"
}
reset() { # $1=初始集合 $2=状态
  if [ -n "$1" ]; then $T set -p -t "$P" @codex_busy "$1"; else $T set -pu -t "$P" @codex_busy; fi
  $T set -p -t "$P" @codex_state "$2"; $T set -p -t "$P" @codex_since 111
}
now() { echo "$($T display -p -t "$P" '#{@codex_busy}' | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ *$//')/$($T display -p -t "$P" '#{@codex_state}')"; }
until_file() { local i; for i in $(seq "$2"); do [ -e "$1" ] && return 0; sleep 0.01; done; return 1; }
# 第一个读完停住 → 起第二个 → 放行第一个做完 → 放行第二个。第二个在第一个做完前读到了旧集合,记在 early
race() { # $1=状态一 $2=会话一 $3=状态二 $4=会话二
  rm -f "$TMP/b"/*
  hook "$1" "$2" 1 & local a=$!
  until_file "$TMP/b/read.1" 500
  hook "$3" "$4" 2 & local b=$!
  until_file "$TMP/b/read.2" 30 && early=$((early + 1))
  : > "$TMP/b/go.1"; wait "$a"
  until_file "$TMP/b/read.2" 500
  : > "$TMP/b/go.2"; wait "$b"
}
rounds() { # $1=初始集合 $2=初始状态 $3=期望 $4=说明,其余是 race 的参数
  local init=$1 st=$2 want=$3 what=$4 i bad=0 last=$3 got; shift 4; early=0
  for i in $(seq "$ROUNDS"); do
    reset "$init" "$st"; race "$@"; got=$(now)
    [ "$got" = "$want" ] || { bad=$((bad + 1)); last=$got; }
  done
  chk "$bad $last" "0 $want" "$what($ROUNDS 轮)"
  chk "$early" 0 "$what:第二个钩子没在第一个做完前读到旧集合"
}
rounds M busy "/wait" "主线程和派出线程同时 Stop:主线程不被写回" wait-now M wait-now C
rounds "M N" busy "/wait" "两个登记过的线程同时 Stop:集合清空" wait-now M wait-now N
rounds "" wait "A B/busy" "两个线程同时开工:两个都记住" busy A busy B
rounds "M N" busy "/wait" "Stop 和线程退出同时:集合清空" wait-now M clear N

reset M busy; hook wait-now C; hook wait-now C
chk "$(now) $($T display -p -t "$P" '#{@codex_since}')" "M/busy 111" "主线程还在忙:派出线程反复 Stop 不改状态、不重置计时"

# 不设屏障,直接并发
bad=0; for i in $(seq "$ROUNDS"); do
  reset M busy; hook wait-now M & hook wait-now C & hook wait-now D & wait; [ "$(now)" = "/wait" ] || bad=$((bad + 1))
done; chk "$bad" 0 "三个钩子直接并发($ROUNDS 轮)"

# 锁等不到(别人一直占着):最多等 2 秒,然后照样处理,Stop 不能丢(钩子总超时 3 秒)
lock() { echo "$TMP/run/tmux-codex-hook-$SPID-${1#%}.lock"; }
exec 5>>"$(lock "$P")"; flock 5
reset M busy; s=$(date +%s%N); hook wait-now M 5>&-; rc=$?; ms=$((($(date +%s%N) - s) / 1000000))
chk "$rc $(now) $((ms >= 1500 && ms < 2900))" "0 /wait 1" "锁一直被占:等约 2 秒后照样收尾,退出码 0"
s=$(date +%s%N); hook busy Z "" "$Q" 5>&-; ms=$((($(date +%s%N) - s) / 1000000))
chk "$($T display -p -t "$Q" '#{@codex_busy}') $((ms < 1500))" "Z 1" "别的分屏不受这把锁影响"
exec 5>&-
exit $fail
