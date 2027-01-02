# 额度侧栏 quota-sidebar

在 tmux 窗口右侧开一条很窄的分屏，常驻显示机器和网络状态、各 AI 账号的额度、哪个对话在等你。

**现状：2026-12-24 起装在 tz 上用，默认不开，按 `Ctrl-a b` 开当前窗口、`Ctrl-a B` 全部打开。**

- [产品需求文档](prd.md)、[给 AI 和脚本读的接口](interface.md)
- 看现在的样子：`python3 sidebar/quota-sidebar-collect.py --once`
- 旧稿，只留作历史，**和现在的样子不符**：[设计稿 v5](design-v5.md)、`preview_v5.py`、`preview_options.py`

## 已定的事（产品负责人，2026-12-24）

- 名字 `quota-sidebar`，放在本仓库 `sidebar/`；ops 仓库只留一个链接。
- 今日 token 第一版不放；以后要放只算本机的。
- 侧栏写离重置还有多久；具体时刻用 `quota-sidebar quota` 查，按 `~/.claude/tmuxline.conf` 的 `TIMEZONE`（北京时间）写。右下角的钟用本机时区（2026-12-27 改）。
- 先看演示，再装到正在用的环境（12-24 已看过并同意部署）。

## 文件

- `quota-sidebar.sh`：开关和分屏显示；`quota-sidebar-collect.py`：后台。
- `sidebar_asks.py`：读待定单、算角标；`quota-sidebar-popup.py`：待定浮窗（`Ctrl-a y`）。说明见 [prd.md](prd.md) 的「待定」。

## 和 aiusage 的关系

aiusage 汇总所有电脑、所有账号的用量，在 Mac 菜单栏和 iPhone 上看。侧栏只在本机 tmux 里看，不连它的云端。今日 token 建议复用它装在本机的统计模块，口径才一致。

## 数据从哪来（tz 实测，2026-12-24）

| 内容 | 来源 | 开销 |
| --- | --- | --- |
| 额度、重置时间 | 状态栏每 5 分钟触发查询写好的缓存，见下 | 读文件，几乎为零 |
| CPU、内存、硬盘、温度 | `/proc/stat`、`/proc/meminfo`、`statvfs`、`/proc/pressure/io`、第二块硬盘 `/sys/dev/block/<主:次>/stat`、`/sys/class/hwmon/hwmon0/temp1_input` | 几乎为零 |
| 延迟 | 北京：ping 自己的机器；对 `1.1.1.1` 建一次连接约 7 ms，多半只测到就近节点，不代表整条国际线路。监控程序测国际网的做法见 ops 仓库 `projects/fleet-btop/tools/fleet-resource-sample` 的 `internet_ms` | 小 |
| 今日 token | `~/ai-usage-widget-releases/current/src/ai_usage_widget/` 的 `mswusage_claude`、`mswusage_codex`、`mswusage_antigravity` | 见下 |

缓存文件的列（时刻都是 epoch 秒，缺的写 `-`；列的含义以 `quota-sidebar-collect.py` 的 `accounts` 为准）：

- Claude `~/.claude/tmux-claude-usage-api.dat`：更新时刻、5h%、5h 重置、7d%、7d 重置、Fable%、Fable 重置……
- Codex 两个账号 `~/.local/state/tmux-codex-quota{,-2}/tmux-codex-usage.dat`：更新时刻、5h%、5h 重置、7d%、7d 重置……
- AGY `~/.local/state/tmux-agy-quota/tmux-agy-usage.dat`：更新时刻、5h%、5h 重置、3p%、3p 重置、Ar%、Ar 重置、Gm%、Gm 重置……

今天北京 0 点起重算一次的开销（各测 1 次，四项同时跑）：

| | 用时 | CPU | 内存峰值 |
| --- | --- | --- | --- |
| Claude | 51.7 秒 | 7.2 秒 | 117 MB |
| Codex | 4.9 秒 | 0.4 秒 | 26 MB |
| AGY | 0.5 秒 | 很小 | 22 MB |

Claude 慢在读日志文件。tz 是机械盘，读写常是瓶颈，不能随画面刷新重算，要放后台、低优先级、隔久一点，最好只读新增部分。省开销的算法和延迟测法也已查清。

## 边界

- 本仓库的脚本是链接安装的：主目录 `~/project/tmuxline` 里的改动**立刻**影响所有正在用的窗口。开发只在单独的工作树里做，不要在主目录改。
- 试 tmux 功能用独立的服务端（`tmux -L <名字>`），不动正在用的会话。
- 不另查额度接口，读现有缓存。不读、不显示令牌和对话内容。

## 调研结论

**Claude 今日 token 可以算得很省**（第一版不用，留作以后参考）。只读新增部分：

| | 用时 | 读盘 | 处理器 | 内存 |
| --- | --- | --- | --- | --- |
| 当天第一遍 | 37 秒 | 667 MB | 4.7 秒 | 18 MB |
| 之后每次 | 0.1–0.15 秒 | 不到 0.5 MB | 0.03 秒 | 18 MB |

截至 18:00 的四项数字与 aiusage 模块完全一致（测 1 次）。要记住读到哪里，重启后才不用从头读。aiusage 每 30 分钟也算一遍，但结果只上传，本机不留，没法直接拿来用。

**延迟要测一问一答，不能测建连接。** `1.1.1.1` 建连接只要 1–2 ms，ping 却全丢，说明不了问题。各网站一问一答实测：

| 网站 | 用时 | 能看出什么 |
| --- | --- | --- |
| Cloudflare | 4–8 ms | 只到附近节点 |
| Google | 9–12 ms | 只到附近节点 |
| GitHub | 137–217 ms | 走得更远 |

- 北京：ping 自己在北京的机器，主机名填在本机 `tmuxline.conf` 的 `SIDEBAR_PING`，不写进仓库。
- 另一台自己的机器：同样 ping，主机名填 `SIDEBAR_PING2`。12-24 产品负责人用它换掉了 Google。
- 国际：Cloudflare，每分钟取一次 `www.cloudflare.com/cdn-cgi/trace`，不登录。能看出外网通不通、本地出口卡不卡；远处线路变慢不一定看得出。**不访问 Claude。**

**断电恢复和现有窗口**（独立 tmux 实测）：

- 存档原来不认识侧栏，恢复后右边会留一个空命令行，已改存档和恢复脚本。
- 屏幕变窄再变宽，分屏宽度会按比例变，要靠 hook 调回原宽。

**资源占用**（审查时在独立 tmux 里实测，6 核、12 个窗口全开、60 秒；之后又做了「画面没变就不重画」，没有重测全套）：新增约一个核的 6%，内存约 30 MB。侧栏全关时为 0（2026-12-26 起，有人连着 tmux 时后台仍在，算底部圆点）。
