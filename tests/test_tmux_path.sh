#!/bin/bash
# PATH 里的 tmux 与服务端版本不一致时的回归测试(2026-12-11)。
# 事故:tz 的服务端是 ~/.local/bin/tmux 3.8,但 tmux 全局环境 PATH 里没有 ~/.local/bin,
# #() 状态栏任务与 run-shell 里裸调的 tmux 落到 /usr/bin/tmux 3.4,连 3.8 服务端报「server exited unexpectedly」,
# 计时脚本把错误吞掉 → 时长永远停在钩子写的 0m、青点不闪;会话自动改名也同样失效。
# 做法:在独立 tmux server(-L)里,把服务端全局 PATH 的最前面放一个「版本不符」的假 tmux(只会报上面那句错),
# 用 run-shell 调脚本(与 #() 任务同一套环境:全局 PATH + 指向本服务端的 TMUX)。不碰正在用的 tmux。
ROOT=$(cd "$(dirname "$0")/.." && pwd); S=pathtest$$; TMP=$(mktemp -d)
REAL=$(readlink -f "$(command -v tmux)")   # 本测试的服务端 = 当前 PATH 里的 tmux(真实可执行文件)
T="$REAL -L $S"; T2="$REAL -L ${S}b"
trap '$T kill-server 2>/dev/null; $T2 kill-server 2>/dev/null; rm -rf "$TMP"' EXIT
fail=0
chk() { if [ "$1" = "$2" ]; then echo "ok   $3 → $1"; else echo "FAIL $3: got '$1' want '$2'"; fail=1; fi; }

mkdir -p "$TMP/fakebin"
printf '#!/bin/sh\necho "server exited unexpectedly" >&2\nexit 1\n' > "$TMP/fakebin/tmux"; chmod +x "$TMP/fakebin/tmux"
cp "$(command -v sleep)" "$TMP/claude"   # 分屏里要有名为 claude 的进程,否则计时脚本会当残留把状态清掉
BADPATH="$TMP/fakebin:/usr/bin:/bin"
printf 'Cote\n' > "$TMP/name"

# 1 tmux.conf:服务端全局 PATH 里的 tmux 必须是服务端自己(版本一致),会话自动改名才生效
export QUOTA_SIDEBAR_STATE=$TMP/sidebar QUOTA_SIDEBAR_RUN=$TMP/run   # 不读本机的侧栏开关
TMUXLINE_SESSION_NAME_FILE="$TMP/name" PATH="$BADPATH" $T -f "$ROOT/tmux.conf" new-session -d -x 200 -y 20 'sleep 60'
chk "$($T run-shell 'readlink -f "$(command -v tmux)"')" "$REAL" "加载 tmux.conf 后 run-shell / #() 里的 tmux 是服务端同一个可执行文件"
chk "$($T ls -F '#S')" "Cote" "PATH 里 tmux 版本不符时,会话自动改名仍生效"
$T source-file "$ROOT/tmux.conf" 2>/dev/null; $T source-file "$ROOT/tmux.conf" 2>/dev/null   # prefix+r 重载两次
chk "$($T show-environment -g PATH | sed "s/^PATH=//" | tr ':' '\n' | grep -c "^${REAL%/*}\$")" "1" "重载多次后 PATH 里服务端目录只出现一次"

# 2 计时脚本兜底:不加载 tmux.conf(全局 PATH 仍是版本不符的 tmux),时长也要更新、青点也要翻
NOW=1790000002   # NOW/2%2 = 1 → @blink 应写成 1
PATH="$BADPATH" $T2 -f /dev/null new-session -d -x 200 -y 20 "$TMP/claude 300"
P=$($T2 list-panes -F '#{pane_id}')
$T2 set -p -t "$P" @claude_state busy \; set -p -t "$P" @claude_since $((NOW - 300)) \; set -p -t "$P" @claude_age 0m
$T2 run-shell "TMUX_CLAUDE_NOW=$NOW bash $ROOT/claude/tmux-claude-age.sh"
chk "$($T2 display -p -t "$P" '#{@claude_age}')" "5m" "版本不符的 PATH 下,忙了 5 分钟的分屏时长从 0m 更新为 5m"
chk "$($T2 show -gv @blink 2>/dev/null)" "1" "版本不符的 PATH 下,青点闪烁开关 @blink 照常翻"
exit $fail
