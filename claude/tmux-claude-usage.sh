#!/bin/bash
# 按时查 Claude / Codex / AGY 的账号额度,结果写进缓存,给额度侧栏读。自己不显示任何东西
# (2026-12-27 起:底部状态栏不再显示额度,原来的渲染、预测和窄屏紧凑段都已去掉)。
#   poll    状态栏每 2 秒调一次:距上次尝试满 POLL_EVERY 秒的账号,后台拉起一次查询。停了它侧栏的数字也会停
#   --idle  systemd 定时器调:只补采半小时没查过的 Codex 和 AGY,等查完才退出
# 缓存(时刻为 epoch 秒,缺失写 "-"):
#   Claude  ~/.claude/tmux-claude-usage-api.dat,由 tmux-claude-usage-poll.sh 写
#   Codex   ~/.local/state/tmux-codex-quota/tmux-codex-usage.dat,由 ~/.codex/tmux-codex-quota-refresh.py 写;
#           第二个账号(登录目录 ~/.codex-2,有 auth.json 才查)写同名加 -2 的目录
#   AGY     ~/.local/state/tmux-agy-quota/tmux-agy-usage.dat,由 ~/.gemini/tmux-agy-quota-refresh.py 写
# 三边查的都是账号限额接口,不启动模型运行、不消耗 token。
# 测试钩子:TMUX_CLAUDE_DIR / TMUX_CODEX_STATE_DIR / TMUX_AGY_STATE_DIR 改数据目录、TMUX_CLAUDE_NOW 固定「现在」(设了就不触发查询)。

ONLY=$1   # poll | --idle

DIR=${TMUX_CLAUDE_DIR:-$HOME/.claude}
CONF="$DIR/tmuxline.conf"
LAST="$DIR/tmux-claude-usage-api.last"
POLL="$DIR/tmux-claude-usage-poll.sh"

CODEX_DIR=${TMUX_CODEX_STATE_DIR:-$HOME/.local/state/tmux-codex-quota}
CODEX2_HOME="$HOME/.codex-2"
CODEX2_DIR="${CODEX_DIR}-2"
CODEX_REFRESH="$HOME/.codex/tmux-codex-quota-refresh.py"

AGY_DIR=${TMUX_AGY_STATE_DIR:-$HOME/.local/state/tmux-agy-quota}
AGY_REFRESH="$HOME/.gemini/tmux-agy-quota-refresh.py"

POLL_EVERY=300     # 查询间隔(秒),可在 tmuxline.conf 改,最少 60;写错就用默认值
if [ -r "$CONF" ]; then
  while IFS='=' read -r k v || [ -n "$k" ]; do
    v=${v%%#*}; read -r k <<< "$k"; read -r v <<< "$v"
    [ "$k" = POLL_EVERY ] && [[ $v =~ ^[1-9][0-9]{1,5}$ ]] && [ "$v" -ge 60 ] && POLL_EVERY=$v
  done < "$CONF"
fi

if [ -n "$TMUX_CLAUDE_NOW" ]; then now=$TMUX_CLAUDE_NOW; else printf -v now '%(%s)T' -1; fi
isnum() { [[ $1 =~ ^[0-9]+$ ]]; }

# --- 触发轮询:后台、所有 fd 脱离,否则 tmux 会等它结束才刷新状态栏 ---
last=0
[ -r "$LAST" ] && read -r last < "$LAST"
isnum "$last" || last=0
if [ "$ONLY" != --idle ] && [ -z "$TMUX_CLAUDE_NOW" ] && [ -r "$POLL" ] && [ $((now - last)) -ge "$POLL_EVERY" ]; then
  bash "$POLL" >/dev/null 2>&1 </dev/null &
  disown 2>/dev/null
fi
# 定时器只补采过去半小时没有轮询的账号。状态栏仍按 5 分钟检查。
interval=$POLL_EVERY
[ "$ONLY" = --idle ] && interval=1800
due() {
  local stamp=0
  [ -r "$1" ] && read -r stamp < "$1"
  isnum "$stamp" || stamp=0
  (( now - stamp >= interval ))
}
refresh_locked() (
  local base=$1
  shift
  mkdir -p "${base%/*}" || exit 1
  exec 9>"$base.refresh.lock" || exit 1
  flock -n 9 || exit 0
  due "$base.last" || exit 0
  printf '%s\n' "$now" > "$base.last" || exit 1
  /usr/bin/python3 "$@"
)
poll_quota() {
  local base=$1 script=$2
  [ -z "$TMUX_CLAUDE_NOW" ] && [ -r "$script" ] && due "$base.last" || return 0
  if [ "$ONLY" = --idle ]; then
    refresh_locked "$base" "$script" || failed=1
  else
    refresh_locked "$base" "$script" >/dev/null 2>&1 </dev/null &
    disown 2>/dev/null
  fi
}
failed=0
for dir in "$CODEX_DIR" "$CODEX2_DIR"; do
  home="$HOME/.codex"
  [ "$dir" = "$CODEX2_DIR" ] && home=$CODEX2_HOME
  [ -r "$home/auth.json" ] || continue
  TMUX_CODEX_STATE_DIR="$dir" CODEX_HOME="$home" poll_quota "$dir/tmux-codex-usage" "$CODEX_REFRESH"
done
TMUX_AGY_STATE_DIR="$AGY_DIR" poll_quota "$AGY_DIR/tmux-agy-usage" "$AGY_REFRESH"
exit "$failed"
