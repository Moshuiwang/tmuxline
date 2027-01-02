#!/bin/bash
# 跑全部测试,几项同时跑(默认核数的三分之二,TEST_JOBS 可改;大半时间在等画面,4 项同时跑实际用不到两个核。各项用各自的 tmux 服务端和临时目录,互不相干)。任一失败退出非 0。
cd "$(dirname "$0")" || exit 1
export PYTHONDONTWRITEBYTECODE=1
jobs=${TEST_JOBS:-$(($(nproc) * 2 / 3))}; [ "$jobs" -ge 1 ] || jobs=1
export OUT; OUT=$(mktemp -d); trap 'rm -rf "$OUT"' EXIT
# 慢的排前面
printf '%s\n' "bash test_sidebar.sh open" "bash test_sidebar.sh look" "bash test_collector.sh" "bash test_overflow.sh" "bash test_sidebar_frame.sh" \
  "python3 sidebar_limits.py ../sidebar/quota-sidebar-collect.py" "bash test_restore.sh" "bash test_dots.sh" "bash test_query.sh" \
  "bash test_subagent.sh" "bash test_rate.sh" "bash test_idle.sh" "bash test_sysload.sh" "bash test_uptime.sh" "bash test_narrow.sh" "bash test_fit.sh" "bash test_session_name.sh" \
  "bash test_tmux_path.sh" "bash test_agy_statusline.sh" "bash test_codex_hook.sh" "bash test_asks.sh" "python3 test_codex_rate.py" "python3 test_agy_rate.py" |
  xargs -P "$jobs" -d '\n' -I{} bash -c 'f=$(mktemp "$OUT/XXXXXX"); s=$SECONDS; {} > "$f" 2>&1; r=$?; { echo "== {} (${r}, $((SECONDS - s)) 秒)"; cat "$f"; } > "$f.done"; cat "$f.done"; [ $r = 0 ]'
rc=$?
[ "$rc" = 0 ] && echo "ALL OK" || echo "SOME FAILED"
exit $((rc != 0))
