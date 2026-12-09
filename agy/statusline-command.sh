#!/bin/bash
# Antigravity CLI (agy) statusLine
#
# 与 Claude Code 状态栏保持一致的单行格式：
#   模型 | 思考等级 | 上下文占比 | 批准模式 | user@host:路径 (git 分支)
# 账号额度不再在这里重复显示（tmux 状态条已有，见 ~/.gemini/tmux-agy-quota-refresh.py）。
#
# 字段路径按 Antigravity CLI statusLine JSON schema：
#   .model.display_name / .model.id     模型名（如 "Gemini 4 Neon (Medium)"）
#   .model.effort                       思考等级 low|medium|high|xhigh（无则省略）
#   .context_window.used_percentage     上下文已用百分比
#   .cycle_mode                         批准模式 default|accept-edits|auto|plan
#   .cwd                                当前工作目录
#
# 任何字段缺失都只是不渲染对应段，不报错、不留空壳。

STATUS_HOST=$(head -n1 "$HOME/.claude/statusline-host" 2>/dev/null)
STATUS_HOST=${STATUS_HOST:-$(hostname -s)}

input=$(cat)
get() { printf '%s' "$input" | jq -r "$1" 2>/dev/null; }

RESET=$'\033[0m'
DIM=$'\033[2m'
CYAN=$'\033[1;36m'
BLUE=$'\033[1;34m'
GREEN=$'\033[1;32m'
YELLOW=$'\033[1;33m'
RED=$'\033[1;31m'
MAGENTA=$'\033[2;35m'

# 用量百分比按水位配色：越接近用满越刺眼
pct_color() {
  local p=${1%%.*}
  if   [ "$p" -ge 80 ] 2>/dev/null; then printf '%s' "$RED"
  elif [ "$p" -ge 50 ] 2>/dev/null; then printf '%s' "$YELLOW"
  else                                   printf '%s' "$GREEN"
  fi
}

segments=()

# --- 模型与思考等级 ---
model=$(get '.model.display_name // .model.id // empty')
effort=$(get '.model.effort // empty')
# 去掉括号里的思考等级后缀（"Gemini 4 Neon (Medium)" -> "Gemini 4 Neon"），避免与后面的 effort 段重复；
# 保留 "Orchestrator (Neon)" 这类非 effort 括号。
if [ -n "$model" ] && [ -n "$effort" ]; then
  case "${model,,}" in
    *" (${effort,,})")
      model=${model:0:${#model}-${#effort}-3}
      ;;
    *" (extra)")
      [ "${effort,,}" = "xhigh" ] && model=${model:0:${#model}-8}
      ;;
  esac
fi
model=${model% (*context)}

[ -n "$model" ] && segments+=("${CYAN}${model}${RESET}")
[ -n "$effort" ] && segments+=("${MAGENTA}${effort}${RESET}")

# --- 上下文占比 ---
ctx=$(get '.context_window.used_percentage // empty')
if [ -n "$ctx" ]; then
  segments+=("$(pct_color "$ctx")ctx $(printf '%.0f' "$ctx")%${RESET}")
fi

# --- 批准模式（Shift+Tab 循环切换）---
mode=$(get '.cycle_mode // empty')
if [ -n "$mode" ]; then
  case "$mode" in
    auto)         mode_color="$GREEN" ;;
    plan)         mode_color="$YELLOW" ;;
    accept-edits) mode_color="$CYAN" ;;
    *)            mode_color="$DIM" ;;
  esac
  segments+=("${mode_color}${mode}${RESET}")
fi

# --- 位置段：与 Claude statusLine 一致（\u@\h 亮绿、\w 亮蓝），末尾接 git 分支 ---
cwd=$(get '.cwd // .workspace.current_dir // empty')
[ -z "$cwd" ] && cwd="$PWD"
loc="${GREEN}$(whoami)@${STATUS_HOST}${RESET}:${BLUE}${cwd/#$HOME/\~}${RESET}"
if git -C "$cwd" --no-optional-locks rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  branch=$(git -C "$cwd" --no-optional-locks branch --show-current 2>/dev/null)
  [ -z "$branch" ] && branch=$(git -C "$cwd" --no-optional-locks rev-parse --short HEAD 2>/dev/null)
  dirty=""
  [ -n "$(git -C "$cwd" --no-optional-locks status --porcelain 2>/dev/null)" ] && dirty="*"
  [ -n "$branch" ] && loc="${loc} ${YELLOW}(${branch}${dirty})${RESET}"
fi

segments+=("$loc")
out=""
for seg in "${segments[@]}"; do
  [ -n "$out" ] && out="${out} ${DIM}|${RESET} "
  out="${out}${seg}"
done
printf '%s\n' "$out"
