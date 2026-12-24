> 旧稿，已被 [prd.md](prd.md) 取代，只留作历史。

# 额度侧栏设计稿 v5

> 2026-12-24 从 ops 仓库搬来（原 `providers/servers/tz/tmux-quota-sidebar/`，ops #223），以后只在这里改。与 [README](README.md) 冲突时以 README 为准。

本目录保存 `tz`（`TZ-server` 如 `5:tk` 窗口）右侧极窄分屏面板的定稿视觉方案与本地预览脚本，供直接在 `tz` 上继续接入真实数据并开发。

> 当前状态：**仅完成交互样式定稿与静态预览脚本**，尚未在 `tz` 部署或接入真实采集逻辑。

## 目标规格

- **尺寸**：固定 **11 列宽 × 42 行高**（适配 44 行窗口，零滚动；左侧主工作窗格保持 ~140+ 列）。
- **终端渲染**：Ghostty（实测 1.3.1 + `Menlo 14`）原生内置 Symbols Nerd Font 兜底，无需额外安装字体；采用 24 位 TrueColor ANSI 输出。
- **对齐原则**：所有百分比与温度均采用固定 3 位右对齐（`%3d%` / `%3d°`），`100%` 与 `100°` 极端值下不换行、不错位。

## 布局与视觉规范（从上到下）

### 1. 顶部：宿主机状态 + 双路网络（5 行）

| 行 | 内容 | 图标码位与配色 | 说明 |
| --- | --- | --- | --- |
| 1 | CPU + 内存 | CPU `\uf4bc` (`#89b4fa`) / MEM `\uefc5` (`#cba6f7`) | ` 12%  58%`，100% 锁死 11 列 |
| 2 | 硬盘 + 温度 | DSK `\U000f02ca` (`#f9e2af`) / TMP `\U000f050f` (`#fab387`) | `󰋊 68% 󰔏 46°`，仅保留上角标 `°` 与 `%` 对齐 |
| 3 | 国内网络参考 | 信号塔 `\U000f08ba`/`bf`/`bc`/`bd`/`be` + `BJ` + `ms` | 以 `ali-bj` 为参考；塔格数=近期连通率，数字=实时延迟 |
| 4 | 国际网络参考 | 信号塔 + `CF` + `ms` | 以 `1.1.1.1` 等高可用国际节点为参考，区分国内链路与代理/国际出口 |
| 5 | 分隔线 | `───────────` (`#2a2e42`) | — |

### 2. 中部：4 账号额度与当日 Token（每账号 8 行，账号间空 1 行）

- **厂商仅靠主色区分**（不加彩色圆点前缀），同一厂商内 `5h` 与 `7d` 的饼图及时间轨统一使用同色：
  - Claude：`#fab387`（珊瑚橙）
  - OpenAI / Codex：`#89b4fa`（冰蓝）
  - Antigravity / Gemini：`#a6e3a1`（翠绿）
- **参考账号与套餐**（2026-12-18 读回 `aiusage-prod-db` `account_profiles` / `limit_windows` 现状）：
  - Claude：`Zhipeng` / `20x`（`max_20x`）
  - Codex：`Moshui` / `Plus`、`WZP` / `Team`
  - Antigravity：`Zhipeng` / `AGY`

每个账号的 8 行结构：

1. **账号与套餐**：左对齐账号名、右对齐套餐简称（如 `Zhipeng 20x`）。
2. **双矢量饼图 + 百分比**：左 `5h`、右 `7d`，各占 5 列、中间空 1 列（共 11 列，`100%` 不错位）。
   - 饼图图标：Nerd Font `nf-md-circle_slice_1..8`（`\U000f0a9e` ~ `\U000f0aa5`），0% 使用空心圆 `\U000f0130`。
   - 百分比文字颜色代表**配速状态**（与厂商色解耦）：亮白 `#cdd6f4`（已用 ≤ 时间进度，正常）、琥珀 `#f9e2af`（已用 > 时间进度，偏快）、亮红 `#f38ba8`（已用 ≥ 85%，告急）。
3. **5h 时间轨**：11 格纯细点轨道（无 `5` 前缀），时间已过位置用居中短竖线 **`∣`** (`U+2223`) 标记。
4. **7d 时间轨**：11 格纯细点轨道（无 `7` 前缀），同样用 **`∣`** (`U+2223`) 标记。
5. **重置时间**：左 5 列 = `5h` 重置时间（`HH:MM`），右 5 列 = `7d` 重置日期（`MM-DD`），中间 1 空格（共 11 列）。
6. **今日输入 Token**：`\U000f005d` + 右对齐数值（按本机时间当日统计）。
7. **今日输出 Token**：`\U000f0045` + 右对齐数值（略亮突出）。
8. **今日缓存 Token**：`\U000f0450` + 右对齐数值。

> 不再保留底部全机汇总 Token；Agent 运行/待批提醒行暂未定，待开发阶段按需决定是否加入。

### 3. 底部：本地时钟（2 行）

- 分隔线 + 居中 `HH:MM`（本机时间）。

## `tz` 本地已有数据源参考（2026-12-18 只读核查）

在 `tz` 开发接入真实数据时，可直接复用以下本地源（无需额外高频调上游 API）：

- **CPU / 内存 / 硬盘**：`/proc/stat`、`/proc/meminfo`、`os.statvfs("/")`（可选附带 `/dev/shm` 异常告警）。
- **温度**：`/sys/class/hwmon/hwmon0/temp1_input`（package 温度，单位毫摄氏度）或 `/sys/class/thermal/thermal_zone0/temp`。
- **本地额度缓存**：
  - Codex：`~/.local/state/tmux-codex-quota/tmux-codex-usage.dat`（每约 5 分钟更新）
  - Antigravity：`~/.local/state/tmux-agy-quota/tmux-agy-usage.dat`（每约 5 分钟更新）
  - Claude：`~/.claude/tmux-claude-usage.sh`（指向 `~/project/tmuxline/claude/`）与 `~/.local/state/ai-usage-widget/`
- **Token 当日统计**：可复用 `~/ai-usage-widget-releases/current/` 的本地采集解析逻辑，按本机时区 `Asia/Shanghai` 聚合当日各账号的输入/输出/缓存 Token。

## 预览运行

```bash
python3 sidebar/preview_v5.py
```
