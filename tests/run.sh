#!/bin/bash
# 跑全部测试:bash 燃速函数 / 渲染器 / codex & agy 侧 python。任一失败退出非 0。
cd "$(dirname "$0")" || exit 1
export PYTHONDONTWRITEBYTECODE=1
rc=0
bash test_rate.sh || rc=1
bash test_render.sh || rc=1
bash test_idle.sh || rc=1
bash test_sysload.sh || rc=1
bash test_uptime.sh || rc=1
bash test_subagent.sh || rc=1
bash test_dots.sh || rc=1
bash test_fit.sh || rc=1
bash test_query.sh || rc=1
bash test_session_name.sh || rc=1
bash test_tmux_path.sh || rc=1
bash test_agy_statusline.sh || rc=1
bash test_restore.sh || rc=1
bash test_sidebar_frame.sh || rc=1
bash test_sidebar.sh || rc=1
bash test_overflow.sh || rc=1
python3 sidebar_limits.py ../sidebar/quota-sidebar-collect.py || rc=1
python3 test_codex_rate.py || rc=1
python3 test_agy_rate.py || rc=1
[ "$rc" = 0 ] && echo "ALL OK" || echo "SOME FAILED"
exit $rc
