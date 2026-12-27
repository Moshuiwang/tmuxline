#!/bin/bash
set -eu
tmp=$(mktemp -d)
export HOME=$tmp
trap 'rm -rf -- "$tmp"' EXIT
unset TMUX_CLAUDE_NOW TMUX_CLAUDE_DIR TMUX_CODEX_STATE_DIR TMUX_AGY_STATE_DIR
mkdir "$HOME"/{.codex,.codex-2,.gemini,.claude}
touch "$HOME"/{.codex,.codex-2}/auth.json
echo 'touch "$HOME/claude-called"' > "$HOME/.claude/tmux-claude-usage-poll.sh"
cat > "$HOME/.codex/tmux-codex-quota-refresh.py" <<'PY'
from pathlib import Path
import os
with (Path.home() / "calls").open("a") as f:
    f.write(Path(os.environ["CODEX_HOME"]).name + " " + Path(os.environ["TMUX_CODEX_STATE_DIR"]).name + "\n")
PY
echo 'from pathlib import Path; (Path.home() / "calls").open("a").write("agy\n")' > "$HOME/.gemini/tmux-agy-quota-refresh.py"
usage=../claude/tmux-claude-usage.sh
bash "$usage" --idle &
pid=$!
bash "$usage" --idle
wait "$pid"
bash "$usage" --idle
diff -u <(printf '%s\n' '.codex tmux-codex-quota' '.codex-2 tmux-codex-quota-2' agy) <(LC_ALL=C sort "$HOME/calls")
last="$HOME/.local/state/tmux-codex-quota/tmux-codex-usage.last"
echo $(($(date +%s)-1801)) > "$last"
bash "$usage" --idle
[[ $(wc -l < "$HOME/calls") = 4 && ! -e "$HOME/claude-called" ]]
echo $(($(date +%s)-301)) > "$last"
bash "$usage" --idle
[[ $(wc -l < "$HOME/calls") = 4 ]]
date +%s > "$HOME/.claude/tmux-claude-usage-api.last"
echo 'POLL_EVERY = 600  # 注释' > "$HOME/.claude/tmuxline.conf"   # 查询间隔放长:301 秒还不到时候
bash "$usage" poll; sleep .3
[[ $(wc -l < "$HOME/calls") = 4 ]]
echo 'POLL_EVERY=1' > "$HOME/.claude/tmuxline.conf"   # 写错的值按默认 300 秒
[[ -z $(bash "$usage" poll) ]]   # 只查,不输出
for i in {1..100}; do
  [[ $(wc -l < "$HOME/calls") = 5 ]] && break
  sleep .02
done
[[ $(wc -l < "$HOME/calls") = 5 ]]
echo 'idle polling OK'
