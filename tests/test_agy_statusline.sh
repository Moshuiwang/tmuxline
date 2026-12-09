#!/bin/bash
# 测试 agy/statusline-command.sh 渲染逻辑（不碰真实配置）
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="$ROOT/agy/statusline-command.sh"

strip_ansi() { sed -E $'s/\x1b\\[[0-9;]*m//g'; }

fail=0
assert_contains() {
  local name=$1 got=$2 want=$3
  if [[ "$got" == *"$want"* ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    echo "  got:  $got"
    echo "  want: $want"
    fail=1
  fi
}

assert_not_contains() {
  local name=$1 got=$2 bad=$3
  if [[ "$got" != *"$bad"* ]]; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    echo "  got: $got"
    echo "  should not contain: $bad"
    fail=1
  fi
}

# 1. 标准 Gemini 4 Neon (Medium) + effort=medium + cycle_mode=auto：应去掉重复的 (Medium) 并显示批准模式
out1=$(printf '%s' '{"cwd":"/tmp","model":{"display_name":"Gemini 4 Neon (Medium)","effort":"medium"},"context_window":{"used_percentage":14.24},"cycle_mode":"auto"}' \
  | bash "$SCRIPT" | strip_ansi)
assert_contains "strip duplicate effort suffix and show mode" "$out1" "Gemini 4 Neon | medium | ctx 14% | auto |"
assert_not_contains "no duplicate (Medium)" "$out1" "(Medium)"

# 2. Gemini 4 Neon (Extra) + effort=xhigh + cycle_mode=plan：应去掉 (Extra)
out2=$(printf '%s' '{"cwd":"/tmp","model":{"display_name":"Gemini 4 Neon (Extra)","effort":"xhigh"},"context_window":{"used_percentage":82.6},"cycle_mode":"plan"}' \
  | bash "$SCRIPT" | strip_ansi)
assert_contains "strip (Extra) for xhigh" "$out2" "Gemini 4 Neon | xhigh | ctx 83% | plan |"

# 3. Orchestrator (Neon) 无 effort：应保留 (Neon) 且不渲染空段
out3=$(printf '%s' '{"cwd":"/tmp","model":{"display_name":"Orchestrator (Neon)"},"context_window":{"used_percentage":5}}' \
  | bash "$SCRIPT" | strip_ansi)
assert_contains "keep Orchestrator (Neon)" "$out3" "Orchestrator (Neon) | ctx 5% |"

# 4. 缺失字段时不报错、不留空壳
out4=$(printf '%s' '{}' | bash "$SCRIPT" | strip_ansi)
assert_not_contains "empty json no leading pipe" "$out4" "| |"

exit $fail
