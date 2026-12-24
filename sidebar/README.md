# 额度侧栏 quota-sidebar

在 tmux 窗口右侧开一条很窄的分屏，常驻显示各 AI 账号的额度、本机今天的 token 用量和机器状态。

**现状（2026-12-24）：只有设计稿和假数据预览，还没写正式程序。现在做调研和产品设计，不实施。**

- [产品说明（方案已定，未实施）](product.md)，几种样子：`python3 sidebar/preview_options.py`
- [设计稿 v5](design-v5.md)、[预览脚本](preview_v5.py)：`python3 sidebar/preview_v5.py`

## 已定的事（产品负责人，2026-12-24）

- 名字 `quota-sidebar`，放在本仓库 `sidebar/`；ops 仓库只留一个链接。
- 今日 token **只算本机的**，不加其他电脑。
- 时间按北京时间显示，读 `~/.claude/tmuxline.conf` 的 `TIMEZONE`。
- 先调研和产品设计，不急着实施。

## 和 aiusage 的关系

aiusage 汇总所有电脑、所有账号的用量，在 Mac 菜单栏和 iPhone 上看。侧栏只在本机 tmux 里看，不连它的云端。今日 token 建议复用它装在本机的统计模块，口径才一致。

## 数据从哪来（tz 实测，2026-12-24）

| 内容 | 来源 | 开销 |
| --- | --- | --- |
| 额度、重置时间 | 状态栏每 5 分钟写好的缓存，见下 | 读文件，几乎为零 |
| CPU、内存、硬盘、温度 | `/proc/stat`、`/proc/meminfo`、`statvfs`、`/sys/class/hwmon/hwmon0/temp1_input` | 几乎为零 |
| 延迟 | 北京 `ali-bj` ping 往返约 415 ms；对 `1.1.1.1` 建一次连接约 7 ms，多半只测到就近节点，不代表整条国际线路。监控程序测国际网的做法见 ops 仓库 `projects/fleet-btop/tools/fleet-resource-sample` 的 `internet_ms` | 小 |
| 今日 token | `~/ai-usage-widget-releases/current/src/ai_usage_widget/` 的 `mswusage_claude`、`mswusage_codex`、`mswusage_antigravity` | 见下 |

缓存文件的列（时刻都是 epoch 秒，缺的写 `-`；列的含义以 `claude/tmux-claude-usage.sh` 的读取处为准）：

- Claude `~/.claude/tmux-claude-usage-api.dat`：更新时刻、5h%、5h 重置、7d%、7d 重置、Fable%、Fable 重置……
- Codex 两个账号 `~/.local/state/tmux-codex-quota{,-2}/tmux-codex-usage.dat`：更新时刻、5h%、5h 重置、7d%、7d 重置……
- AGY `~/.local/state/tmux-agy-quota/tmux-agy-usage.dat`：更新时刻、5h%、5h 重置、3p%、3p 重置、Ar%、Ar 重置、Gm%、Gm 重置……

今天北京 0 点起重算一次的开销（各测 1 次，四项同时跑）：

| | 用时 | CPU | 内存峰值 |
| --- | --- | --- | --- |
| Claude | 51.7 秒 | 7.2 秒 | 117 MB |
| Codex | 4.9 秒 | 0.4 秒 | 26 MB |
| AGY | 0.5 秒 | 很小 | 22 MB |

Claude 慢在读日志文件。tz 是机械盘，读写常是瓶颈，不能随画面刷新重算，要放后台、低优先级、隔久一点，最好只读新增部分。第二个 Codex 账号今天读出 0 是对的，本机确实没用；省开销的算法和延迟测法也已查清，见[产品说明](product.md)。

## 设计稿要改的地方

1. **放不下**：设计按 44 行的窗口做了 42 行，但现在 tz 的窗口是 159×39。
2. **延迟两行超宽**：北京、国际延迟各 12 格，设计是 11 格，会换行。
3. **「今日输入」会误导**：Claude 今天直接输入只有约 1.4 万，写缓存约 7000 万，读缓存约 13 亿。要定写缓存算进哪一项。
4. **颜色两套标准**：设计稿 85% 变红、按「用得比时间快」变黄；状态栏是 50% 黄、80% 红，可在 `tmuxline.conf` 改。要统一。
5. **空值没设计**：Codex 的 5h 重置可能是 `-`；AGY 有 3p、Ar、Gm 三个周额度，设计稿只留了一格；数据过期怎么显示也没写。

## 产品上要先定的

- 开在哪些窗口：每个窗口都开，还是只开一个；怎么开、怎么关；占掉 11 列会不会挤到 Claude 的画面。
- 侧栏有了以后，底部状态栏的额度还留不留。
- 39 行里先放什么、舍什么。
- 会不会影响断电恢复（`tmux/tmuxline-snapshot.sh` 按分屏存档）和窗口标签上的运行时长（`TMUXLINE_RUN_IGNORE`）。

## 边界

- 本仓库的脚本是链接安装的：主目录 `~/project/tmuxline` 里的改动**立刻**影响所有正在用的窗口。开发只在单独的工作树里做，不要在主目录改。
- 试 tmux 功能用独立的服务端（`tmux -L <名字>`），不动正在用的会话。
- 不另查额度接口，读现有缓存。不读、不显示令牌和对话内容。
