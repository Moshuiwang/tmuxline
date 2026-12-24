# tmuxline

tz 与 biai 两台机器共用的 tmux 状态栏:Claude Code / Codex / AGY (Antigravity CLI) 会话状态标志、状态持续时长、账号额度(5h / 7d / Fable / Codex / AGY)与到重置时的用量预测。

仓库是这套文件的唯一正本;本机通过 `install.sh` 把实际位置(`~/.claude`、`~/.codex`、`~/.gemini`、`~/.tmux.conf`)链接到仓库,改仓库即改现场,提交记录就是变更历史。

## 目录

| 仓库路径 | 安装位置 | 作用 |
| --- | --- | --- |
| `tmux.conf` | `~/.tmux.conf` | tmux 主配置;末尾 `source-file` 引入下面两份状态栏片段。开头把服务端自己所在目录放到 tmux 全局 PATH 最前面,保证状态栏任务里调用的 tmux 与服务端同版本(否则时长停在 0m、青点不闪)。新会话自动改名用的名字读 `~/.claude/tmux-session-name`(一行,不入库),缺省 `TZ-server`,如 cote 写 `Cote` |
| `claude/tmux-status-stage-section.conf` | `~/.claude/` | 两行状态栏样式(与 biai 一致的基线) |
| `claude/tmux-status-extra.conf` | `~/.claude/` | 叠加规则:响应式收缩、圆点修正、运行时长 |
| `claude/tmux-claude-usage.sh` | `~/.claude/` | 额度段渲染器(每 2 秒被状态栏调用;参数 `claude` / `codex` / `agy` / `top` 第 1 行 / `bottom` 第 2 行) |
| `claude/tmux-claude-usage-poll.sh` | `~/.claude/` | Claude 额度轮询器:拉官方用量接口,写 `*-api.dat` 与 `*-7d.hist`,算 24h 燃速 |
| `claude/tmux-claude-usage-rate.sh` | `~/.claude/` | 周燃速 / 上周终值计算函数(轮询器引用) |
| `claude/tmux-usage-compact.sh` | `~/.claude/` | 窄屏用的紧凑额度段 `C95 A50 X47`;AGY(A)与 Fable(F)只显示已用较高的一个 |
| `claude/tmux-claude-age.sh` | `~/.claude/` | 「▶ 运行时长」不计常驻监控程序及其子进程(btop、htop、top、top-procs、watch、glances,可用 `TMUXLINE_RUN_IGNORE` 覆盖);状态持续时长、闪烁开关(`●/○`、`◆/◇`、`▲/△`)、残留清理;优先用服务端自己的 tmux 可执行文件,PATH 里版本不符也照常工作 |
| `claude/tmux-sysload.sh` | `~/.claude/` | 会话徽标下面的整机 CPU / 内存占用 ` 23%  61%`(宽屏;前 CPU 后内存,不带字母,各按 100% 留 4 格右对齐,% 位置固定,共 9 格;超 80% 黄、超 90% 红) |
| `claude/tmux-uptime.sh` | `~/.claude/` | 宽屏会话徽标里会话名右侧的整机运行时长,灰字,四舍五入到 H / D / W / M / Y(如 `16H`、`3D`) |
| `claude/tmux-claude-hook.sh` | `~/.claude/` | Claude Code hooks 调用,写分屏变量 `@claude_state` |
| `claude/statusline-command.sh` | `~/.claude/` | Claude Code 自己的底部状态行(模型 / 思考深度 / 上下文占比 / 路径);显示的主机名可用 `~/.claude/statusline-host`(一行,不入库)固定,如 biai 写 `aws-ie-01` |
| `claude/settings-hooks.snippet.json` | —(参考) | `~/.claude/settings.json` 里需要的 `hooks` 与 `statusLine` 段,手工合并 |
| `codex/hooks.json` | `~/.codex/hooks.json` | Codex hooks,调用下面的钩子脚本 |
| `codex/tmux-codex-hook.sh` | `~/.codex/` | 写分屏变量 `@codex_state`(菱形 `◆/◇`) |
| `codex/tmux-codex-quota-refresh.py` | `~/.codex/` | Codex 额度刷新:用 `~/.codex/auth.json` 的令牌拉官方用量接口(失败退回 app-server 代理),写缓存与 `*-7d.hist`,同算法算燃速;只用 Python 标准库 |
| `agy/hooks.json` | `~/.gemini/config/hooks.json` | Antigravity CLI (agy) hooks,调用下面的钩子脚本 |
| `agy/tmux-agy-hook.sh` | `~/.gemini/` | 写分屏变量 `@agy_state`(三角形 `▲/△`),满足 agy stdout JSON 契约 |
| `agy/tmux-agy-quota-refresh.py` | `~/.gemini/` | AGY 额度刷新:无头调 `agy -p /usage --output-format json`(零 token 消耗),解析 `3p` / `Ar` / `Gm` 周桶与 `5h` 桶,写缓存与 `*-7d.hist`,同算法算燃速 |
| `agy/statusline-command.sh` | `~/.gemini/` | Antigravity CLI 自己的底部状态行(与 Claude 同款:模型 / 思考等级 / 上下文占比 / 批准模式 / 路径);在 `agy` 中执行 `/statusline ~/.gemini/statusline-command.sh` 启用 |
| `tmux/tmuxline-snapshot.sh` | `~/.local/bin/tmuxline-snapshot` | 断电恢复·存档:每分钟记下 tmux 会话、窗口名与顺序、分屏布局、目录,以及每个分屏里 Claude 的会话号和白名单监控程序(btop、htop、top-procs,含参数),写 `~/.local/state/tmuxline/snapshot.tsv`(上一份留作 `snapshot.prev.tsv`);tmux 没在运行时不写,断电后不会被空记录覆盖 |
| `tmux/tmuxline-restore.sh` | `~/.local/bin/tmuxline-restore` | 断电恢复·重建:按存档重建会话与窗口,原 Claude 分屏执行 `claude --resume <会话号>`(恢复后停在等待输入),原监控分屏重新启动该程序;同名会话已存在则跳过 |
| `tmux/top-procs.sh` | `~/.local/bin/top-procs` | 占用最高的几项(近 1 秒实时占用),同一程序在同一项目目录下的多个进程合并成一行(显示个数与合计),原位刷新不闪,行数随分屏高度变;配合只看 CPU 的 btop 用 |
| `systemd/tmuxline-*.service/.timer` | `~/.config/systemd/user/` | 存档定时器(开机 3 分钟后起每分钟一次)与开机恢复任务;需要用户级服务常驻(`loginctl enable-linger`),**按机器单独启用**,见下文 |
| `sidebar/quota-sidebar.conf` | `~/.claude/tmux-quota-sidebar.conf` | 额度侧栏的按键和 hook:`Ctrl-a b` 开关当前窗口,`Ctrl-a B` 全部打开 / 关掉,`Ctrl-a u` 切换底部额度(自动 / 一直显示 / 一直不显示)。说明见 [sidebar/product.md](sidebar/product.md) |
| `sidebar/quota-sidebar.sh` | `~/.local/bin/quota-sidebar` | 侧栏的开关、收起、调宽度,以及分屏里的显示程序(每个窗口一个) |
| `sidebar/quota-sidebar-collect.py` | —(由上一个拉起) | 侧栏的后台,全机一份:读现有额度缓存、机器状态,每分钟测一次延迟;侧栏全关后自己退出 |
| `tests/` | — | `tests/run.sh` 跑全部测试(bash 燃速函数 / 渲染器 / CPU 内存段 / PATH 里 tmux 与服务端版本不符 / codex & agy 侧 python),不碰真实数据 |

运行期数据(`*.dat` / `*.hist` / `*.state` / `*.last` / `*.lock`)与每台机器自己的 `~/.claude/statusline-host`、`~/.claude/tmux-session-name`、`~/.claude/tmuxline.conf` 留在原位,不入库。

额度段的时区、显示阈值、颜色分界、每行放哪些账号、查询间隔都在 `~/.claude/tmuxline.conf` 改,约 2 秒生效,不用改代码:`cp claude/tmuxline.conf.example ~/.claude/tmuxline.conf`。没有这个文件用默认值。

## 安装

```bash
git clone https://github.com/Moshuiwang/tmuxline ~/project/tmuxline
~/project/tmuxline/install.sh          # 已有的真实文件先备份到 ~/.claude/tmux-status-backup-<时刻>/ 再换成链接
~/project/tmuxline/install.sh --check  # 核对每个目标是否已链接到仓库
```

另需:
- `~/.claude/settings.json` 合并 `claude/settings-hooks.snippet.json` 的 `hooks` 与 `statusLine` 段;
- `jq`、`curl`、`flock`、Python 3.12+(`tmux-claude-age.sh` 等只用 bash);仓库外没有其他依赖(2026-09-17 起 Codex 刷新不再引用本机 `~/ai-usage-widget`)。

## 无人连接时刷新 Codex 和 AGY（可选，2026-12-23）

安装后在要启用的机器上执行以下命令。用户退出后仍需运行时，应先确认该用户已启用 linger。

```bash
systemctl --user daemon-reload
systemctl --user enable --now tmuxline-quota.timer
systemctl --user list-timers tmuxline-quota.timer
```

定时器每分钟检查本地记录。每个账号距上次尝试满 30 分钟才请求用量，实际间隔约 30–31 分钟。状态栏仍每 5 分钟触发，重新连接时满 5 分钟即可刷新。两种入口共用每个账号的锁和尝试时间。定时器不轮询 Claude，也不执行状态栏渲染。用 `systemctl --user disable --now tmuxline-quota.timer` 关闭补采，回退旧版本前先关闭。

## 断电重启后恢复 tmux 与 Claude(2026-12-13 起,cote 已启用)

启用(每台机器单独决定,`install.sh` 只建链接不启用):

```bash
loginctl show-user "$USER" -p Linger                 # 须为 yes,否则开机时用户级服务不运行
systemctl --user daemon-reload
systemctl --user enable --now tmuxline-snapshot.timer
systemctl --user enable tmuxline-restore.service      # 不要 --now:当前 tmux 在运行时它只会跳过
```

- 开机时恢复任务先跑,存档定时器 3 分钟后才开始;两者共用一把锁,恢复中不会被存档打断。
- tmux 服务端放在独立的 `tmuxline-server-*.scope` 里,恢复任务结束不会带走它。
- 恢复 Claude 与白名单监控程序(`TMUXLINE_RESTORE_PROGS`,缺省 `btop htop top-procs`);Codex、agy 和其他程序所在的分屏恢复成原目录下的 shell。最多丢最近 1 分钟内的窗口变动。
- 停用:`systemctl --user disable --now tmuxline-snapshot.timer tmuxline-restore.service`。存档在 `~/.local/state/tmuxline/`,可直接删。

## 额度预测规则(2026-09-17 起)

`7d 21% → 110%` 箭头后是「到重置时会用到多少」,取两者较高:
1. **本周平均节奏**:已用 ÷ 窗口已过比例;窗口已过不足 1 天时改用上周终值当节奏(周初不再空白);
2. **最近燃速外推**:跨周重置也连续。

2026-12-12 起:预测超过 100%(到重置前会不够用)才显示箭头,否则只显示 `7d 21%`。Codex 的 5h 与 Claude 一样平时隐藏,预测 ≥ 90%(窗口开始满 30 分钟后才看预测)或已用 ≥ 80% 才出现;已用 > 50% 且预测 ≥ 100% 时附带距重置时长。AGY 的 5h 已用 > 50% 时才附带距重置时长。Claude / Codex 的 7d 与 AGY 周桶的重置时刻一直显示。数据超过 30 分钟没更新时整段数字变灰。

取较高者的用意:停一天不会塌成「没风险」(回落到周平均),猛干一天当天就报出来。改完当天燃速要攒够最小跨度历史才出数,「上周终值」要等下一次周重置。

## 第二个 Codex 账号(2026-12-22 起,可选)

有 `~/.codex-2/auth.json`(用 `CODEX_HOME=~/.codex-2 codex login` 登录)时,额度另写到 `~/.local/state/tmux-codex-quota-2/`,第 1 行两个账号并排显示:左 `~/.codex`,右 `~/.codex-2`。没有这个目录的机器显示不变。窄屏紧凑额度只含第一个账号。

## 修改流程

1. 改仓库里的文件(现场是链接,立即生效;`tmux.conf` 改动需 `prefix + r` 重载);
2. `tests/run.sh` 全绿;真实跑一次轮询器核对数据文件;
3. 提交、推送;另一台机器 `git pull` 即同步(首次用 `install.sh`)。
